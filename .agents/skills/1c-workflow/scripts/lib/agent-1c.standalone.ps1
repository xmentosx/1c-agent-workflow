function Test-ItlStandaloneProject {
    if ([string](Get-ConfigValue -Path 'projectKind' -Default '') -ine 'standalone') { return $false }
    # A 1C component added later brings the 1C actions back.
    return (@(Get-ConfigValue -Path 'components' -Default @() | Where-Object {
        [string](Get-ConfigValueFromObject -Object $_ -Path 'kind' -Default '') -like 'onec-*'
    }).Count -eq 0)
}

function Assert-ItlActionAvailableForProjectKind {
    param([Parameter(Mandatory)][string]$Action)

    # check-dev-branch and export-dev-branch-result are absent on purpose: in a
    # standalone project they lead to the component check and result.
    $alternatives = [ordered]@{
        'Create, switch, update and close ordinary Git branches with git; a standalone branch needs no infobase.' = @(
            'sync-master', 'new-dev-branch', 'new-extension-dev-branch', 'fork-dev-branch', 'sync-dev-branches', 'refresh-dev-branch', 'refresh-dev-branch-lite',
            'refresh-all-dev-branches', 'reset-dev-branch', 'close-dev-branch', 'delete-dev-branch', 'switch-master', 'switch-dev-branch', 'activate-dev-branch-context', 'update-dev-branch-base',
            'initialize-dev-branch-runtime', 'adopt-dev-worktree', 'get-dev-workspace-plan', 'init-dev-branch-extension', 'set-dev-branch-extension', 'dump-dev-branch-extension', 'configure-dev-branch-unsafe-action-protection'
        )
        'Check components with component-build -ComponentId <id> or check-components.' = @(
            'validate', 'check-tools', 'verify-dev-branch', 'deploy-and-test', 'install-vanessa-automation', 'install-yaxunit', 'repair-dev-branch-tooling', 'start-vanessa-profile',
            'begin-verification-repair', 'extend-verification-repair', 'begin-verification-change', 'complete-verification-change', 'attest-verification-suites',
            'begin-one-off-proof', 'complete-one-off-proof', 'acknowledge-event-log-errors'
        )
        'Hand over components with component-package -ComponentId <id> or export-component-result.' = @('publish-dev-branch', 'configure-web-publication', 'export-auxiliary-contour-result')
        'Deliver component sources with git; component-delivery-report shows the state.' = @('lock-config-repository-objects', 'repository-transfer', 'itl-repository-mode')
        'There is no 1C configuration to load or dump; edit the component sources directly.' = @(
            'update1cbase', 'loadfrom1cbase', 'getconfigfiles', 'configure-auxiliary-contour', 'update-auxiliary-contour', 'dump-auxiliary-contour', 'check-auxiliary-contour', 'reset-auxiliary-contour'
        )
        'Update the package by running install-agent-1c-workflow.ps1 -InitMode standalone from a fresh clone; it keeps project.json and the sources.' = @('update-workflow', 'update-workflow-branch', 'update-ai-rules')
    }
    foreach ($alternative in $alternatives.Keys) {
        if ($Action -in $alternatives[$alternative] -and (Test-ItlStandaloneProject)) {
            throw "ITL_STANDALONE_ACTION_UNAVAILABLE: '$Action' works with a 1C infobase, and this standalone project has none. $alternative"
        }
    }
}

function Get-ItlStandaloneOneCMarkers {
    foreach ($name in @('sourceInfoBasePath', 'sourceServerName', 'sourceInfoBaseName', 'repositoryPath')) {
        if (Get-ConfigValue -Path $name -Default '') { "$name in .agent-1c/project.json" }
    }
    # Read the file itself: process variables can come from another project.
    $envPath = Join-Path $script:ProjectRoot '.dev.env'
    if (Test-Path -LiteralPath $envPath -PathType Leaf) {
        foreach ($line in @(Read-Utf8Lines -Path $envPath)) {
            if ($line -match '^\s*(SOURCE_INFOBASE_PATH|SOURCE_SERVER_NAME|SOURCE_INFOBASE_NAME)\s*=\s*["'']?[^\s"'']') { "$($Matches[1]) in .dev.env" }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $script:ProjectRoot ((Get-ExportPath) + '/Configuration.xml')) -PathType Leaf) { "$(Get-ExportPath)/Configuration.xml" }
}

function Get-ItlStandaloneRequestedComponents {
    param([string]$Path)

    if (-not $Path) { return }
    $full = Resolve-ProjectPath $Path
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "ITL_STANDALONE_COMPONENTS_FILE: '$full' was not found. Pass -ProjectComponentsPath with an existing JSON file." }
    try { $document = Read-Utf8Text -Path $full | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "ITL_STANDALONE_COMPONENTS_FILE: '$full' is not valid JSON: $($_.Exception.Message)" }
    $components = @(Get-ConfigValueFromObject -Object $document -Path 'components' -Default @())
    if ($components.Count -eq 0) { throw "ITL_STANDALONE_COMPONENTS_FILE: '$full' must be an object with a non-empty 'components' array. See references/standalone-projects.md." }
    return $components
}

function Assert-ItlStandaloneGitRoot {
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'ITL_STANDALONE_GIT_REQUIRED: git was not found on PATH. Install Git for the current user, open a new terminal and repeat the same command.'
    }
    $owner = Get-ItlGitTopLevel -Path $script:ProjectRoot
    if ($owner -and $owner -ine $script:ProjectRoot.TrimEnd('\')) {
        throw "ITL_STANDALONE_NESTED_REPOSITORY: '$script:ProjectRoot' belongs to the Git repository '$owner'. A second repository inside it would hide these files from the first one. Repeat with -ProjectRoot `"$owner`", or run git init in this directory first if it must be a separate repository."
    }
}

function Initialize-ItlStandaloneProject {
    Write-Section 'Initialize standalone project'
    Set-RunStage -Stage 'standalone-init.validate' -Detail 'Validating the project and its components'

    $kind = [string](Get-ConfigValue -Path 'projectKind' -Default '')
    if ($kind -ine 'standalone') {
        $markers = @(if ($kind) { "projectKind '$kind' in .agent-1c/project.json" } else { Get-ItlStandaloneOneCMarkers })
        if ($markers.Count -gt 0) {
            throw "ITL_STANDALONE_INIT_ONEC_PROJECT: this is already another kind of project: $($markers -join ', '). Nothing was changed. To add a web or service part, keep the project and declare every component, including the 1C configuration, in 'components' of .agent-1c/project.json; component-build then works without a new initialization. If 1C is no longer needed here, set `"projectKind`": `"standalone`" in .agent-1c/project.json and repeat this command."
        }
    }

    Assert-ItlStandaloneGitRoot

    $config = $script:Config
    $components = @(Get-ConfigValue -Path 'components' -Default @())
    $changed = $kind -cne 'standalone'
    $knownIds = @($components | ForEach-Object { (ConvertTo-ItlProjectComponent -Component $_).componentId })
    foreach ($requested in @(Get-ItlStandaloneRequestedComponents -Path $ProjectComponentsPath)) {
        $id = (ConvertTo-ItlProjectComponent -Component $requested).componentId
        if ($id -cin $knownIds) {
            # project.json owns a component after the first initialization.
            Write-Host "Component '$id' is already declared in .agent-1c/project.json and stays unchanged. Edit it there."
            continue
        }
        $components += $requested
        $changed = $true
    }
    if ($components.Count -eq 0) {
        throw 'ITL_STANDALONE_COMPONENTS_REQUIRED: declare at least one component. Create a JSON file such as { "components": [ { "componentId": "web", "kind": "web", "sourceProvider": "git", "path": "web", "test": [ { "command": "npm", "args": ["test"] } ] } ] } and repeat the command with -ProjectComponentsPath <file>, or put "components" into .agent-1c/project.json.'
    }
    if ($changed) {
        if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) { $config | Add-Member -NotePropertyName 'schemaVersion' -NotePropertyValue 1 -Force }
        $config | Add-Member -NotePropertyName 'projectKind' -NotePropertyValue 'standalone' -Force
        $config | Add-Member -NotePropertyName 'components' -NotePropertyValue ([object[]]$components) -Force
    }
    $script:Config = $config
    $normalized = @(Get-ItlProjectComponents)
    foreach ($component in $normalized) {
        if ($component.kind -like 'onec-*' -or $component.sourceProvider -eq 'onec-storage') {
            throw "ITL_STANDALONE_ONEC_COMPONENT: component '$($component.componentId)' needs 1C, which this mode does not set up. Remove it from the list, or initialize the project with the ordinary 1C wizard (-InitMode wizard)."
        }
        Get-ItlProjectComponentContext -ComponentId $component.componentId | Out-Null
    }

    Set-RunStage -Stage 'standalone-init.write' -Detail 'Preparing Git and project settings'
    Ensure-GitRepository
    Ensure-GitIgnore
    Ensure-ItlPinnedOpenSpecGitAttributes | Out-Null
    if ($changed) {
        Write-Utf8TextAtomic -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 64) + [Environment]::NewLine)
        Read-ProjectConfig
    }
    Apply-BootstrapWorkflowPackageProvenance | Out-Null

    Write-ItlStandaloneInitReport -Components $normalized
    Set-RunStage -Stage 'init.complete' -Detail 'Standalone initialization completed'
}

function Write-ItlStandaloneInitReport {
    param([Parameter(Mandatory)][object[]]$Components)

    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('## Инициализация самостоятельного проекта')
    Add-RunUserReportLine -Lines $lines -Label 'Корень проекта' -Value $script:ProjectRoot
    Add-RunUserReportLine -Lines $lines -Label '1С' -Value 'не используется; платформа и информационная база не требуются'
    foreach ($component in $Components) {
        $notes = @(
            if (@($component.paths | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:ProjectRoot $_)) }).Count -gt 0) { 'исходники ещё не созданы' }
            if (@($component.test).Count -eq 0) { 'тесты не объявлены, результат останется частично проверенным' }
        )
        Add-RunUserReportLine -Lines $lines -Label "Компонент $($component.componentId)" -Value ("$($component.kind), $(@($component.paths) -join ', ')" + $(if ($notes) { '; ' + ($notes -join '; ') }))
    }
    $lines.Add('')
    $lines.Add('Следующие шаги')
    $lines.Add('')
    $lines.Add('- Проверьте изменения через `git status` и создайте коммит. Инициализация коммитов не создаёт.')
    $lines.Add("- Соберите и проверьте компонент действием ``component-build -ComponentId $($Components[0].componentId)``.")
    $lines.Add("- Подготовьте передачу действием ``component-package -ComponentId $($Components[0].componentId)``.")
    Write-AndSetRunUserReport -Lines $lines
}
