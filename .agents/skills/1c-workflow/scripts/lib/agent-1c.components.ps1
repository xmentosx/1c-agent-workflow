function Get-ItlComponentPathValues {
    param([AllowNull()][object]$Component)

    $paths = @()
    $declared = Get-ConfigValueFromObject -Object $Component -Path 'paths' -Default $null
    if ($null -ne $declared) {
        foreach ($path in @($declared)) {
            if ($null -ne $path -and -not [string]::IsNullOrWhiteSpace([string]$path)) {
                $paths += [string]$path
            }
        }
    }

    $root = [string](Get-ConfigValueFromObject -Object $Component -Path 'path' -Default '')
    if ($root -and $root -notin $paths) { $paths = @($root) + $paths }
    return @($paths | Select-Object -Unique)
}

function Get-ItlComponentSourceProvider {
    param(
        [AllowNull()][object]$Component,
        [bool]$Legacy = $false
    )

    $declared = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceProvider' -Default '')
    if ($declared) {
        $normalized = $declared.Trim().ToLowerInvariant()
        if ($normalized -notin @('git', 'onec-storage', 'local')) {
            throw "ITL_COMPONENT_SOURCE_PROVIDER_INVALID: unsupported sourceProvider '$declared'. Expected git, onec-storage or local."
        }
        return $normalized
    }

    if ($Legacy -and (ConvertTo-BoolSetting -Value (Get-ConfigValueFromObject -Object $Component -Path 'sourceUsesRepository' -Default $false) -Default $false)) {
        return 'onec-storage'
    }
    return 'local'
}

function New-ItlLegacyComponent {
    $sourceUsesRepository = ConvertTo-BoolSetting -Value (Get-ConfigValue -Path 'sourceUsesRepository' -Default $false) -Default $false
    $paths = @(
        [string](Get-ConfigValue -Path 'exportPath' -Default 'src/cf'),
        [string](Get-ConfigValue -Path 'extensionsPath' -Default 'src/cfe')
    ) | Where-Object { $_ }

    return [pscustomobject][ordered]@{
        componentId = 'onec-main'
        displayName = 'Основная конфигурация 1С'
        kind = 'onec-configuration'
        sourceProvider = $(if ($sourceUsesRepository) { 'onec-storage' } else { 'local' })
        paths = @($paths | Select-Object -Unique)
        path = [string](Get-ConfigValue -Path 'exportPath' -Default 'src/cf')
        testsPath = [string](Get-ConfigValue -Path 'testsPath' -Default 'tests/features')
        artifactsPath = [string](Get-ConfigValue -Path 'artifactsPath' -Default 'build/result')
        repositoryPath = [string](Get-ConfigValue -Path 'repositoryPath' -Default '')
        repository = [string](Get-ConfigValue -Path 'repositoryPath' -Default '')
        sourceInfoBasePath = [string](Get-ConfigValue -Path 'sourceInfoBasePath' -Default '')
        infoBasePath = [string](Get-ConfigValue -Path 'sourceInfoBasePath' -Default '')
        sourceServerName = [string](Get-ConfigValue -Path 'sourceServerName' -Default '')
        sourceInfoBaseName = [string](Get-ConfigValue -Path 'sourceInfoBaseName' -Default '')
        mcpServerId = [string](Get-ConfigValue -Path 'mcpServerId' -Default '')
        dependencies = @()
        legacy = $true
    }
}

function ConvertTo-ItlProjectComponent {
    param([AllowNull()][object]$Component)

    $componentId = [string](Get-ConfigValueFromObject -Object $Component -Path 'componentId' -Default '')
    if (-not $componentId) { $componentId = [string](Get-ConfigValueFromObject -Object $Component -Path 'id' -Default '') }
    if (-not $componentId -or $componentId -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]*$') {
        throw "ITL_COMPONENT_ID_INVALID: componentId must contain letters, digits, '.', '_' , '/' or '-'."
    }

    $paths = @(Get-ItlComponentPathValues -Component $Component)
    if ($paths.Count -eq 0) {
        throw "ITL_COMPONENT_PATHS_REQUIRED: component '$componentId' must declare path or paths."
    }

    $kind = [string](Get-ConfigValueFromObject -Object $Component -Path 'kind' -Default 'service')
    $dependencies = @()
    foreach ($dependency in @(Get-ConfigValueFromObject -Object $Component -Path 'dependencies' -Default @())) {
        if ($null -ne $dependency -and -not [string]::IsNullOrWhiteSpace([string]$dependency)) {
            $dependencies += [string]$dependency
        }
    }

    return [pscustomobject][ordered]@{
        componentId = $componentId
        displayName = [string](Get-ConfigValueFromObject -Object $Component -Path 'displayName' -Default $componentId)
        kind = $kind
        sourceProvider = Get-ItlComponentSourceProvider -Component $Component
        paths = @($paths | Select-Object -Unique)
        path = $paths[0]
        testsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'testsPath' -Default '')
        artifactsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'artifactsPath' -Default '')
        repository = [string](Get-ConfigValueFromObject -Object $Component -Path 'repository' -Default '')
        repositoryPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'repositoryPath' -Default '')
        ref = [string](Get-ConfigValueFromObject -Object $Component -Path 'ref' -Default '')
        commit = [string](Get-ConfigValueFromObject -Object $Component -Path 'commit' -Default '')
        infoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'infoBasePath' -Default '')
        sourceInfoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBasePath' -Default '')
        sourceServerName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceServerName' -Default '')
        sourceInfoBaseName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBaseName' -Default '')
        transferScope = [string](Get-ConfigValueFromObject -Object $Component -Path 'transferScope' -Default '')
        mcpServerId = [string](Get-ConfigValueFromObject -Object $Component -Path 'mcpServerId' -Default '')
        dependencies = @($dependencies | Select-Object -Unique)
        legacy = $false
    }
}

function Get-ItlComponentSourceBinding {
    param([Parameter(Mandatory)][object]$Component)

    $provider = [string]$Component.sourceProvider
    switch ($provider) {
        'git' {
            return [pscustomobject][ordered]@{
                provider = 'git'
                repository = [string]$Component.repository
                repositoryPath = [string]$Component.repositoryPath
                path = [string]$Component.path
                ref = [string]$Component.ref
                commit = [string]$Component.commit
                storageTransferAllowed = $false
                localOnly = $false
            }
        }
        'onec-storage' {
            return [pscustomobject][ordered]@{
                provider = 'onec-storage'
                repositoryPath = $(if ($Component.repositoryPath) { [string]$Component.repositoryPath } else { [string]$Component.repository })
                sourceInfoBasePath = $(if ($Component.sourceInfoBasePath) { [string]$Component.sourceInfoBasePath } else { [string]$Component.infoBasePath })
                sourceServerName = [string]$Component.sourceServerName
                sourceInfoBaseName = [string]$Component.sourceInfoBaseName
                transferScope = [string](Get-ConfigValueFromObject -Object $Component -Path 'transferScope' -Default '')
                storageTransferAllowed = $true
                localOnly = $false
            }
        }
        'local' {
            return [pscustomobject][ordered]@{
                provider = 'local'
                path = [string]$Component.path
                storageTransferAllowed = $false
                localOnly = $true
            }
        }
        default { throw "ITL_COMPONENT_SOURCE_PROVIDER_INVALID: cannot build a binding for '$provider'." }
    }
}

function Get-ItlComponentGitLocation {
    param([Parameter(Mandatory)][object]$Component)

    # A Git component without repository fields lives in the project repository.
    # A declared remote never falls back to the project repository: its HEAD
    # would be recorded as the identity of unrelated source.
    $binding = Get-ItlComponentSourceBinding -Component $Component
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $root = $projectRoot
    if ($binding.repositoryPath) {
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$binding.repositoryPath)).TrimEnd('\', '/')
    } elseif ($binding.repository) {
        $root = ''
        if (Test-Path -LiteralPath $binding.repository -PathType Container -ErrorAction SilentlyContinue) {
            $root = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$binding.repository)).TrimEnd('\', '/')
        }
    }

    $scopePaths = @()
    if ($root) {
        foreach ($path in @($Component.paths)) {
            # Component paths are project-relative. When they lie outside the
            # component repository, they are relative to that repository.
            $full = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$path)).TrimEnd('\', '/')
            $relative = [string]$path
            if ($full -ieq $root) {
                $relative = '.'
            } elseif ($full.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                $relative = $full.Substring($root.Length + 1)
            }
            $relative = $relative.Replace('\', '/')
            while ($relative.StartsWith('./')) { $relative = $relative.Substring(2) }
            $relative = $relative.TrimEnd('/')
            $scopePaths += $(if ($relative) { $relative } else { '.' })
        }
    }
    [pscustomobject][ordered]@{
        root = $root
        owner = $(if ($root -and $root -ieq $projectRoot) { 'project' } else { 'external' })
        scopePaths = @($scopePaths | Select-Object -Unique)
        available = [bool]($root -and (Test-Path -LiteralPath (Join-Path $root '.git')))
    }
}

function Test-ItlExactGitCommitId {
    param([string]$Commit)
    return [bool]($Commit -match '^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})$')
}

function Get-ItlComponentDeliveryPlan {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $context = Get-ItlProjectComponentContext -ComponentId $ComponentId -Path $Path
    $component = $context.component
    $binding = Get-ItlComponentSourceBinding -Component $component
    $plan = [ordered]@{
        schemaVersion = 1
        componentId = [string]$component.componentId
        provider = [string]$binding.provider
        sourcePath = [string]$component.path
        storageTransferAllowed = [bool]$binding.storageTransferAllowed
        status = 'ready'
        sourceIdentityStatus = 'not-required'
        commit = ''
        repositoryPath = ''
        repositoryOwner = ''
        scopePaths = @()
        pinnedCommit = ''
        pinStatus = 'not-applicable'
    }

    if ($binding.provider -eq 'git') {
        $location = Get-ItlComponentGitLocation -Component $component
        $plan.repositoryPath = [string]$location.root
        $plan.repositoryOwner = [string]$location.owner
        $plan.scopePaths = @($location.scopePaths)
        $plan.pinnedCommit = [string]$binding.commit
        if (-not $location.available) {
            $plan.status = 'unavailable'
            $plan.sourceIdentityStatus = 'repository-not-local'
        } else {
            $plan.commit = ([string](Get-GitOutputAt -Root $location.root -Arguments @('rev-parse', '--verify', 'HEAD'))).Trim()
            $plan.sourceIdentityStatus = 'exact'
            foreach ($scopePath in $location.scopePaths) {
                if ($scopePath -ne '.' -and @(Get-GitPathListAt -Root $location.root -Arguments @('ls-tree', '-z', '--name-only', $plan.commit, '--', $scopePath)).Count -eq 0) {
                    $plan.sourceIdentityStatus = 'path-not-in-commit'
                }
            }
            if ($plan.sourceIdentityStatus -eq 'exact') {
                $pathSpecs = @($location.scopePaths | ForEach-Object { ':(literal)' + $_ })
                $changes = @(Get-GitPathListAt -Root $location.root -CheckFileScan -Arguments (@('status', '--porcelain=v1', '-z', '--untracked-files=all', '--') + $pathSpecs))
                if ($changes.Count -gt 0) { $plan.sourceIdentityStatus = 'modified' }
            }
            if ($plan.sourceIdentityStatus -ne 'exact') { $plan.status = 'blocked' }
        }

        if ($location.owner -eq 'project') {
            # The project commit already fixes this source. A pin stored inside
            # the same commit could never equal it.
            $plan.pinStatus = $(if ($binding.commit) { 'unsupported' } else { 'project-commit' })
        } elseif (-not $binding.commit) {
            $plan.pinStatus = 'unpinned'
        } elseif (-not (Test-ItlExactGitCommitId -Commit $binding.commit)) {
            $plan.pinStatus = 'invalid'
        } elseif (-not $plan.commit) {
            $plan.pinStatus = 'unverified'
        } else {
            $plan.pinStatus = $(if ($binding.commit -ieq $plan.commit) { 'matched' } else { 'mismatch' })
        }
    } elseif ($binding.provider -eq 'onec-storage') {
        $plan.sourceIdentityStatus = 'storage-context'
    } elseif ($binding.provider -eq 'local') {
        $plan.sourceIdentityStatus = 'local-unpinned'
    }

    [pscustomobject]$plan
}

function Assert-ItlComponentGitPlanExact {
    param([Parameter(Mandatory)][object]$Plan)

    $id = [string]$Plan.componentId
    switch ([string]$Plan.sourceIdentityStatus) {
        'exact' { return }
        'modified' { throw "ITL_COMPONENT_GIT_SOURCE_MODIFIED: component '$id' has uncommitted changes in '$($Plan.repositoryPath)' under: $(@($Plan.scopePaths) -join ', '). Commit them in that repository, then repeat the action." }
        'path-not-in-commit' { throw "ITL_COMPONENT_GIT_PATH_NOT_COMMITTED: commit '$($Plan.commit)' in '$($Plan.repositoryPath)' does not contain every path of component '$id': $(@($Plan.scopePaths) -join ', '). Commit the source or correct the component paths, then repeat the action." }
        default { throw "ITL_COMPONENT_GIT_SOURCE_UNAVAILABLE: no local Git repository is available for component '$id'. Clone it and set its repositoryPath in .agent-1c/project.json, then repeat the action." }
    }
}

function Get-ItlComponentReceiptPath {
    param([Parameter(Mandatory)][string]$ComponentId)
    # Installed projects already ignore .agent-1c/runtime/. Only '/' of the
    # allowed id characters is unsafe in a file name; the mapping stays unique.
    return (Join-Path $script:ProjectRoot ('.agent-1c/runtime/component-delivery/' + $ComponentId.Replace('/', '%2F') + '.json'))
}

function New-ItlComponentGitDeliveryReceipt {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $Path
    if ($plan.provider -ne 'git') {
        throw "ITL_COMPONENT_DELIVERY_PROVIDER: receipt preparation is only available for git components. Provider '$($plan.provider)' remains on its existing route."
    }
    Assert-ItlComponentGitPlanExact -Plan $plan

    $receiptPath = Get-ItlComponentReceiptPath -ComponentId $plan.componentId
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $receiptPath) | Out-Null
    $receipt = [ordered]@{
        schemaVersion = 1
        kind = 'itl-component-git-delivery'
        componentId = [string]$plan.componentId
        provider = 'git'
        repositoryPath = [string]$plan.repositoryPath
        repositoryOwner = [string]$plan.repositoryOwner
        sourcePath = [string]$plan.sourcePath
        scopePaths = @($plan.scopePaths)
        commit = [string]$plan.commit
        sourceIdentityStatus = 'exact'
        pinStatus = [string]$plan.pinStatus
        storageTransferAllowed = $false
        status = 'prepared'
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
    }
    $json = $receipt | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($receiptPath, $json + "`n", [Text.UTF8Encoding]::new($false))
    $receiptSha256 = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $receipt.receiptPath = $receiptPath
    $receipt.receiptSha256 = $receiptSha256
    [pscustomobject]$receipt
}

function Test-ItlDeclaredComponents {
    return (@(Get-ConfigValue -Path 'components' -Default @()).Count -gt 0)
}

function Get-ItlPrimaryComponent {
    # Storage, seed and refresh commands work with one 1C contour: src/cf and
    # the project-level infobase and repository settings.
    $primaryPath = [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot (Get-ExportPath))).TrimEnd('\', '/')
    $matches = @(Get-ItlProjectComponents | Where-Object {
        $owns = $false
        foreach ($root in @(Get-ItlComponentAbsolutePaths -Component $_)) {
            $root = $root.TrimEnd('\', '/')
            if ($primaryPath -ieq $root -or $primaryPath.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { $owns = $true }
        }
        $owns
    })
    if ($matches.Count -gt 1) {
        throw "ITL_COMPONENT_AMBIGUOUS: '$(Get-ExportPath)' belongs to multiple components: $(@($matches | ForEach-Object { $_.componentId }) -join ', '). Give each component separate paths in .agent-1c/project.json."
    }
    if ($matches.Count -eq 0) { return $null }
    return $matches[0]
}

function Get-ItlStorageRouteProblem {
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    if ($Component.sourceProvider -ne 'onec-storage') {
        return "ITL_COMPONENT_STORAGE_PROVIDER: component '$id' uses provider '$($Component.sourceProvider)'; storage commands are allowed only for onec-storage components. See component-delivery-report -ComponentId $id for its own route."
    }
    $primary = Get-ItlPrimaryComponent
    if ($null -eq $primary -or $primary.componentId -cne $id) {
        return "ITL_COMPONENT_STORAGE_CONTOUR: storage commands use '$(Get-ExportPath)' and the project repository, which do not belong to component '$id'. Deliver this component in Designer against its own repository; the other components keep their routes."
    }
    $configured = [string](Get-Setting -EnvName 'REPOSITORY_PATH' -ConfigName 'repositoryPath' -Default '')
    $declared = [string]$Component.repositoryPath
    if ($configured -and $declared -and $configured.Replace('/', '\').TrimEnd('\') -ine $declared.Replace('/', '\').TrimEnd('\')) {
        return "ITL_COMPONENT_STORAGE_REPOSITORY_MISMATCH: component '$id' declares repository '$declared', but the project is connected to '$configured'. Correct the component repositoryPath or REPOSITORY_PATH, then repeat the action."
    }
    return ''
}

function Assert-ItlStorageComponentRoute {
    param([string]$ComponentId = '')

    # Projects without declared components keep the project-level setting.
    if (-not (Test-ItlDeclaredComponents)) {
        if ($ComponentId) { Resolve-ItlProjectComponent -ComponentId $ComponentId | Out-Null }
        return
    }
    $component = $(if ($ComponentId) { Resolve-ItlProjectComponent -ComponentId $ComponentId } else { Get-ItlPrimaryComponent })
    if ($null -eq $component) {
        throw "ITL_COMPONENT_STORAGE_CONTOUR: no declared component owns '$(Get-ExportPath)', the only source path of storage commands. See component-delivery-report for the available routes."
    }
    $problem = Get-ItlStorageRouteProblem -Component $component
    if ($problem) { throw $problem }
}

function Get-ItlGitComponentDeliveryReport {
    param([Parameter(Mandatory)][object]$Component)

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $Component.componentId
    $id = [string]$plan.componentId
    $receiptPath = Get-ItlComponentReceiptPath -ComponentId $id
    $preparedCommit = ''
    if (Test-Path -LiteralPath $receiptPath -PathType Leaf) {
        $preparedCommit = [string](Get-ConfigValueFromObject -Object (Read-Utf8Text -Path $receiptPath | ConvertFrom-Json) -Path 'commit' -Default '')
    }
    $status = 'prepared'
    $nextAction = ''
    if ($plan.status -eq 'unavailable') {
        $status = 'unavailable'
        $nextAction = 'Clone the repository and set repositoryPath of the component.'
    } elseif ($plan.status -eq 'blocked') {
        $status = 'blocked'
        $nextAction = "Commit the component source in '$($plan.repositoryPath)', then run component-delivery-prepare -ComponentId $id."
    } elseif ($preparedCommit -ine $plan.commit) {
        $status = $(if ($preparedCommit) { 'stale' } else { 'not-prepared' })
        $nextAction = "Run component-delivery-prepare -ComponentId $id."
    } elseif ($plan.pinStatus -in @('unpinned', 'invalid', 'mismatch')) {
        $nextAction = "Run component-pin -ComponentId $id."
    } elseif ($plan.pinStatus -eq 'unsupported') {
        $nextAction = 'Remove the commit field of the component; the project commit identifies it.'
    }
    return [ordered]@{
        status = $status
        nextAction = $nextAction
        git = [ordered]@{
            repository = [string]$Component.repository
            repositoryPath = [string]$plan.repositoryPath
            repositoryOwner = [string]$plan.repositoryOwner
            scopePaths = @($plan.scopePaths)
            commit = [string]$plan.commit
            sourceIdentityStatus = [string]$plan.sourceIdentityStatus
            preparedCommit = $preparedCommit
            pinnedCommit = [string]$plan.pinnedCommit
            pinStatus = [string]$plan.pinStatus
            # No remote is contacted here, so publication is not claimed.
            publication = 'not-checked'
        }
    }
}

function Get-ItlStorageComponentDeliveryReport {
    param([Parameter(Mandatory)][object]$Component)

    if (-not $Component.legacy) {
        $problem = Get-ItlStorageRouteProblem -Component $Component
        if ($problem) { return [ordered]@{ status = 'blocked'; nextAction = $problem } }
    }
    $state = Read-DevBranchState -Name $DevBranchName
    if ((Get-DevBranchKind -State $state) -ne 'configuration') {
        return [ordered]@{ status = 'manual'; nextAction = 'Extension branches use the manual storage route.' }
    }
    # The transfer record of the branch remains the only owner of this state.
    $record = Get-RepositoryTransferRecord -State $state
    $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default 'not-started')
    $transfer = [ordered]@{ branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default ''); stage = $stage }
    foreach ($name in @('mode', 'baseVersion', 'committedVersion', 'masterCommit', 'cfSha256', 'lastError')) {
        $transfer[$name] = Get-RepositoryTransferValue -Record $record -Name $name -Default ''
    }
    $transfer['objects'] = @(Get-RepositoryTransferValue -Record $record -Name 'objects' -Default @())
    $transferHead = [string](Get-RepositoryTransferValue -Record $record -Name 'head' -Default '')
    $transfer['sourceCommit'] = $transferHead
    $transfer['sourceIsCurrentHead'] = [bool]($transferHead -and $transferHead -ieq (Get-CurrentCommit))
    $nextAction = [string](Get-RepositoryTransferValue -Record $record -Name 'nextAction' -Default '')
    if ($stage -in @('not-started', 'cancelled')) {
        $nextAction = 'After a current check and result export, run repository-transfer -RepositoryTransferStep prepare.'
    }
    return [ordered]@{ status = $stage; nextAction = $nextAction; storage = $transfer }
}

function Get-ItlComponentDeliveryReport {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $components = $(if ($ComponentId -or $Path) { @(Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path) } else { @(Get-ItlProjectComponents) })
    $reports = @(foreach ($component in $components) {
        $report = [ordered]@{
            componentId = [string]$component.componentId
            kind = [string]$component.kind
            provider = [string]$component.sourceProvider
            paths = @($component.paths)
        }
        # One unreadable component must not hide the state of the others.
        try {
            $details = switch ([string]$component.sourceProvider) {
                'git' { Get-ItlGitComponentDeliveryReport -Component $component }
                'onec-storage' { Get-ItlStorageComponentDeliveryReport -Component $component }
                default { [ordered]@{ status = 'no-delivery-route'; nextAction = 'A local source has no delivery target. Set sourceProvider to git or onec-storage before a release.' } }
            }
        } catch {
            $details = [ordered]@{ status = 'unavailable'; nextAction = $_.Exception.Message }
        }
        foreach ($name in $details.Keys) { $report[$name] = $details[$name] }
        [pscustomobject]$report
    })
    [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-component-delivery-report'
        projectRoot = $script:ProjectRoot
        components = $reports
    }
}

function Set-ItlComponentCommitPin {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $Path
    if ($plan.provider -ne 'git') {
        throw "ITL_COMPONENT_PIN_PROVIDER: only git components record a commit. Component '$($plan.componentId)' uses provider '$($plan.provider)'."
    }
    if ($plan.repositoryOwner -eq 'project') {
        throw "ITL_COMPONENT_PIN_PROJECT_OWNED: component '$($plan.componentId)' lives in the project repository; the project commit is its exact identity. No pin is needed; remove any declared commit."
    }
    Assert-ItlComponentGitPlanExact -Plan $plan

    $changed = ([string]$plan.pinnedCommit -cne [string]$plan.commit)
    if ($changed) {
        $config = Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json
        $entries = @(@($config.components) | Where-Object { (ConvertTo-ItlProjectComponent -Component $_).componentId -ceq $plan.componentId })
        if ($entries.Count -ne 1) {
            throw "ITL_COMPONENT_NOT_FOUND: component '$($plan.componentId)' changed in project.json while its commit was being recorded. Repeat the action."
        }
        $entries[0] | Add-Member -NotePropertyName 'commit' -NotePropertyValue ([string]$plan.commit) -Force
        Write-Utf8TextAtomic -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 64) + [Environment]::NewLine)
        Read-ProjectConfig
    }
    [pscustomobject][ordered]@{
        schemaVersion = 1
        componentId = [string]$plan.componentId
        repositoryPath = [string]$plan.repositoryPath
        previousCommit = [string]$plan.pinnedCommit
        commit = [string]$plan.commit
        changed = $changed
        configPath = [string]$script:ConfigPath
    }
}

function Assert-ItlComponentManifestPin {
    param([Parameter(Mandatory)][object]$Plan)

    $id = [string]$Plan.componentId
    switch ([string]$Plan.pinStatus) {
        'unpinned' { throw "ITL_COMPONENT_MANIFEST_UNPINNED: Git component '$id' must declare a pinned commit before result or release. Run component-pin -ComponentId $id." }
        'invalid' { throw "ITL_COMPONENT_MANIFEST_MOVING_REF: Git component '$id' declares '$($Plan.pinnedCommit)', which is not a full commit id. Run component-pin -ComponentId $id, or record the full commit id when the repository is not available locally." }
        'mismatch' { throw "ITL_COMPONENT_GIT_COMMIT_MISMATCH: component '$id' records '$($Plan.pinnedCommit)' but repository HEAD is '$($Plan.commit)'. Run component-pin -ComponentId $id to accept HEAD, or check out the recorded commit in '$($Plan.repositoryPath)'." }
        'unsupported' { throw "ITL_COMPONENT_PROJECT_COMMIT_DECLARED: component '$id' lives in the project repository, so its declared commit cannot match the commit that contains it. Remove the commit field; the project commit is recorded instead." }
    }
}

function Get-ItlProjectComponentManifest {
    param([switch]$RequirePinnedGit)

    $entries = @()
    foreach ($component in @(Get-ItlProjectComponents)) {
        $plan = Get-ItlComponentDeliveryPlan -ComponentId $component.componentId
        $commit = ''
        $identityStatus = 'not-required'
        if ($plan.provider -eq 'git') {
            if ($RequirePinnedGit) { Assert-ItlComponentManifestPin -Plan $plan }
            $commit = [string]$plan.commit
            $identityStatus = [string]$plan.sourceIdentityStatus
            if ($plan.pinStatus -eq 'unverified') {
                # A remote repository may be unavailable. The declared commit
                # remains a usable immutable input pending local revalidation.
                $commit = [string]$plan.pinnedCommit
                $identityStatus = 'pinned-unverified'
            }
            if ($identityStatus -ne 'exact') {
                Write-Warning "Component '$($component.componentId)' source identity is '$identityStatus'; the manifest does not claim that its working files match commit '$commit'."
            }
        }
        $entries += [pscustomobject][ordered]@{
            componentId = [string]$component.componentId
            kind = [string]$component.kind
            provider = [string]$plan.provider
            repository = $(if ($plan.provider -eq 'git') { [string]$component.repository } else { '' })
            paths = @($component.paths)
            commit = $commit
            sourceIdentityStatus = $identityStatus
            dependencies = @($component.dependencies)
        }
    }
    [pscustomobject][ordered]@{
        schemaVersion = 1
        projectRoot = $script:ProjectRoot
        components = @($entries)
    }
}

function Get-ItlProjectComponents {
    $declared = Get-ConfigValue -Path 'components' -Default $null
    if ($null -ne $declared -and @($declared).Count -gt 0) {
        $result = @()
        $seen = @{}
        foreach ($component in @($declared)) {
            $normalized = ConvertTo-ItlProjectComponent -Component $component
            if ($seen.ContainsKey($normalized.componentId)) {
                throw "ITL_COMPONENT_ID_DUPLICATE: componentId '$($normalized.componentId)' is declared more than once."
            }
            $seen[$normalized.componentId] = $true
            $result += $normalized
        }
        return @($result)
    }

    return @(New-ItlLegacyComponent)
}

function Get-ItlComponentAbsolutePaths {
    param([Parameter(Mandatory)][object]$Component)

    $result = @()
    foreach ($relative in @(Get-ConfigValueFromObject -Object $Component -Path 'paths' -Default @())) {
        $text = ([string]$relative).Trim()
        if (-not $text) { continue }
        $result += [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $text))
    }
    return @($result | Select-Object -Unique)
}

function Resolve-ItlProjectComponent {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = '',
        [switch]$AllowSingleDefault
    )

    $components = @(Get-ItlProjectComponents)
    if ($ComponentId) {
        $match = @($components | Where-Object { $_.componentId -ceq $ComponentId })
        if ($match.Count -eq 0) { throw "ITL_COMPONENT_NOT_FOUND: component '$ComponentId' is not declared in this project." }
        if ($match.Count -gt 1) { throw "ITL_COMPONENT_ID_DUPLICATE: componentId '$ComponentId' resolves to multiple components." }
        return $match[0]
    }

    if ($Path) {
        $candidate = [IO.Path]::GetFullPath($Path)
        $matches = @()
        foreach ($component in $components) {
            foreach ($root in @(Get-ItlComponentAbsolutePaths -Component $component)) {
                $prefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                if ($candidate -ieq $root -or $candidate.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                    $matches += $component
                    break
                }
            }
        }
        $matches = @($matches | Sort-Object componentId -Unique)
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($matches.Count -gt 1) {
            $ids = ($matches | ForEach-Object { $_.componentId }) -join ', '
            throw "ITL_COMPONENT_AMBIGUOUS: path '$Path' belongs to multiple components: $ids. Specify -ComponentId."
        }
        throw "ITL_COMPONENT_PATH_NOT_OWNED: path '$Path' is not owned by a declared project component."
    }

    if ($Repository -or $InfoBasePath -or $McpServerId) {
        $matches = @($components | Where-Object {
            $repositoryMatches = (-not $Repository) -or [string]::Equals(([string]$_.repository).TrimEnd('/', '\'), $Repository.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)
            $infoBaseMatches = (-not $InfoBasePath) -or [string]::Equals(([string]$_.infoBasePath).TrimEnd('/', '\'), $InfoBasePath.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)
            $mcpMatches = (-not $McpServerId) -or [string]::Equals([string]$_.mcpServerId, $McpServerId, [StringComparison]::OrdinalIgnoreCase)
            $repositoryMatches -and $infoBaseMatches -and $mcpMatches
        })
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($matches.Count -gt 1) {
            $ids = ($matches | ForEach-Object { $_.componentId }) -join ', '
            throw "ITL_COMPONENT_AMBIGUOUS: ownership target matches multiple components: $ids. Specify -ComponentId."
        }
        throw "ITL_COMPONENT_OWNERSHIP_NOT_FOUND: no component owns the requested repository, infobase or MCP target."
    }

    if ($components.Count -eq 1 -or $AllowSingleDefault) { return $components[0] }
    $ids = ($components | ForEach-Object { $_.componentId }) -join ', '
    throw "ITL_COMPONENT_SELECTION_REQUIRED: specify a component. Available components: $ids."
}

function Get-ItlProjectComponentContext {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path -Repository $Repository -InfoBasePath $InfoBasePath -McpServerId $McpServerId
    $dependencies = @($component.dependencies)
    $resolvedDependencies = @()
    foreach ($dependencyId in $dependencies) {
        $resolvedDependencies += @(Resolve-ItlProjectComponent -ComponentId $dependencyId)
    }
    return [pscustomobject][ordered]@{
        projectRoot = $script:ProjectRoot
        component = $component
        dependencies = @($resolvedDependencies)
        componentCount = @(Get-ItlProjectComponents).Count
    }
}

function Assert-ItlComponentOwnership {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path
    $mismatches = @()
    if ($Repository -and -not [string]::Equals(([string]$component.repository).TrimEnd('/', '\'), $Repository.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "repository '$Repository'"
    }
    if ($InfoBasePath -and -not [string]::Equals(([string]$component.infoBasePath).TrimEnd('/', '\'), $InfoBasePath.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "infobase '$InfoBasePath'"
    }
    if ($McpServerId -and -not [string]::Equals([string]$component.mcpServerId, $McpServerId, [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "MCP '$McpServerId'"
    }
    if ($mismatches.Count -gt 0) {
        throw "ITL_COMPONENT_OWNERSHIP_MISMATCH: component '$($component.componentId)' does not own $($mismatches -join ', ')."
    }
    return $component
}

function Show-ItlProjectComponents {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    if ($ComponentId -or $Path -or $Repository -or $InfoBasePath -or $McpServerId) {
        Get-ItlProjectComponentContext -ComponentId $ComponentId -Path $Path -Repository $Repository -InfoBasePath $InfoBasePath -McpServerId $McpServerId | ConvertTo-Json -Depth 12
        return
    }
    [pscustomobject][ordered]@{
        projectRoot = $script:ProjectRoot
        legacyNormalized = (@(Get-ItlProjectComponents | Where-Object { $_.legacy }).Count -gt 0)
        components = @(Get-ItlProjectComponents)
    } | ConvertTo-Json -Depth 12
}
