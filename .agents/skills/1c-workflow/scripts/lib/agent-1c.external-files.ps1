# External data processors and reports: sources in the project, a file built in
# the working base and a proof that the platform opens it there. Evidence, its
# freshness and the handover stay with the component build owner.

function Test-ItlExternalFileKind {
    param([AllowEmptyString()][string]$Kind)
    return ($Kind -cin @('onec-processor', 'onec-report'))
}

function Test-ItlDependentComponentKind {
    # Meaningless without a configuration that it extends or runs in.
    param([AllowEmptyString()][string]$Kind)
    return ($Kind -ceq 'onec-extension' -or (Test-ItlExternalFileKind -Kind $Kind))
}

function Get-ItlExternalFileType {
    param([Parameter(Mandatory)][string]$Kind)
    if ($Kind -ceq 'onec-report') { return [pscustomobject]@{ kind = $Kind; extension = '.erf'; folder = 'src/erf'; scaffold = '1c-erf-scaffold'; root = 'ExternalReport' } }
    return [pscustomobject]@{ kind = $Kind; extension = '.epf'; folder = 'src/epf'; scaffold = '1c-epf-scaffold'; root = 'ExternalDataProcessor' }
}

function Get-ItlExternalFileCommands {
    # The built-in route of these kinds in the form of declared component steps.
    param([Parameter(Mandatory)][string]$ComponentId, [Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Path, [string[]]$AppliesTo = @())

    $configurations = @(if (@($AppliesTo).Count) { $AppliesTo } else { '' })
    $step = { param($Command, $Configuration) [pscustomobject][ordered]@{ command = $Command; args = @($Configuration | Where-Object { $_ }); workingDirectory = $Path; timeoutSeconds = 1800 } }
    return [pscustomobject]@{
        build = @(& $step '1c-build-external-file' $configurations[0])
        test = @(foreach ($configuration in $configurations) { & $step '1c-open-external-file' $configuration })
        artifacts = @('.agent-1c/runtime/external-files/' + $ComponentId.Replace('/', '%2F') + '/*' + (Get-ItlExternalFileType -Kind $Kind).extension)
    }
}

function Get-ItlExternalFileRoot {
    # The object is described by the only XML file in the root of its folder.
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Kind, [string]$Owner = 'the external file')

    $type = Get-ItlExternalFileType -Kind $Kind
    $files = @(if (Test-Path -LiteralPath $Directory -PathType Container) { Get-ChildItem -LiteralPath $Directory -Filter '*.xml' -File })
    if ($files.Count -ne 1) { throw "ITL_EXTERNAL_FILE_SOURCE: $Owner must have exactly one XML file in the root of '$Directory'; found $($files.Count). Restore the sources or create them with init-external-file." }
    $document = [Xml.XmlDocument]::new()
    $document.Load($files[0].FullName)
    $object = @($document.DocumentElement.ChildNodes | Where-Object { $_.NodeType -eq [Xml.XmlNodeType]::Element })[0]
    if ($null -eq $object -or $object.LocalName -cne $type.root) { throw "ITL_EXTERNAL_FILE_SOURCE: '$($files[0].Name)' of $Owner is not a $($type.root). Correct the component kind: onec-processor for .epf, onec-report for .erf." }
    $name = [string]$object.SelectSingleNode("*[local-name()='Properties']/*[local-name()='Name']").InnerText
    if ($name -notmatch '^[\p{L}_][\p{L}\p{Nd}_]*$') { throw "ITL_EXTERNAL_FILE_SOURCE: '$($files[0].Name)' of $Owner has no valid object name." }
    return [pscustomobject]@{ path = $files[0].FullName; name = $name; type = $type }
}

function Get-ItlExternalFileTarget {
    # The infobase that holds the named configuration. Without a name it is the
    # infobase this folder works with.
    param([string]$ConfigurationId = '')

    $state = Read-ItlCurrentWorkplace -Operation 'check-dev-branch'
    $configuration = $(if ($ConfigurationId) { Resolve-ItlProjectComponent -ComponentId $ConfigurationId })
    if ($null -eq $configuration -or (Test-ItlComponentOwnsPath -Component $configuration -ProjectPath (Get-ExportPath))) {
        $fields = @('infoBaseKind', 'devBranchInfoBasePath', 'infoBaseCopiedAt', 'lastConfigDesignerFingerprint', 'lastExtensionDesignerFingerprint')
        return [pscustomobject]@{
            configurationId = $ConfigurationId; state = $state
            kind = [string]$state.infoBaseKind; path = [string]$state.devBranchInfoBasePath
            user = [string](Get-EnvValue -Name 'IB_USER' -Default ''); password = [string](Get-EnvValue -Name 'IB_PASSWORD' -Default '')
            identity = (@($fields | ForEach-Object { [string](Get-StateValue -State $state -Name $_ -Default '') }) -join "`0")
        }
    }
    $contour = Get-ItlComponentContour -Component $configuration -State $state
    if ($null -eq $contour) {
        throw "ITL_EXTERNAL_FILE_BASE: configuration '$ConfigurationId' has no infobase in this folder. Connect one with configure-auxiliary-contour, where attached-readonly is enough, or remove the configuration from appliesTo."
    }
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    return [pscustomobject]@{
        configurationId = $ConfigurationId; state = $null
        kind = $connection.kind; path = $connection.path; user = $connection.user; password = $connection.password
        identity = $connection.identityHash + "`0" + [string](Get-StateValue -State (Read-AuxiliaryContourState -Contour $contour) -Name 'sourceFingerprint' -Default '')
    }
}

function Get-ItlExternalFileBaseIdentity {
    # Part of the checked inputs: another base or a configuration that the
    # workflow loaded makes the proof stale. A base that its users update
    # themselves shows this only when the file is opened again.
    param([Parameter(Mandatory)][object]$Component)
    return (@(foreach ($command in $Component.test) {
        try { (Get-ItlExternalFileTarget -ConfigurationId ([string]($command.args | Select-Object -First 1))).identity } catch { 'unavailable' }
    }) -join "`n")
}

function Invoke-ItlExternalFileDesigner {
    # Reads the base only to resolve its types, never changes it.
    param([Parameter(Mandatory)][object]$Target, [Parameter(Mandatory)][string[]]$Arguments)
    Invoke-Designer -InfoBaseKind $Target.kind -InfoBasePath $Target.path -User $Target.user -Password $Target.password -DesignerArgs $Arguments | Out-Null
}

function Build-ItlExternalFile {
    param([Parameter(Mandatory)][object]$Source, [Parameter(Mandatory)][object]$Target, [Parameter(Mandatory)][string]$Path)

    # The platform returns success without a file for unreadable sources, so an
    # earlier file must not stand in for the new one.
    Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
    Invoke-ItlExternalFileDesigner -Target $Target -Arguments @('/LoadExternalDataProcessorOrReportFromFiles', $Source.path, $Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "ITL_EXTERNAL_FILE_BUILD: the platform built no file from '$($Source.path)'. Log: $script:LastLogPath" }
}

function Test-ItlExternalFileOpens {
    # A build accepts modules that do not compile; only opening proves them.
    param([Parameter(Mandatory)][object]$Target, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Kind)

    $probeState = [pscustomobject]@{ infoBaseKind = $Target.kind; devBranchInfoBasePath = $Target.path }
    $checker = Ensure-ToolingProbeEpf -State $probeState -User $Target.user -Password $Target.password -Tool 'external-file-check/ExternalFileCheck'
    $run = Resolve-ProjectPath ('build/test-results/external-files/' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $run | Out-Null
    $request = Join-Path $run 'request.json'
    $output = Join-Path $run 'result.json'
    $nonce = [guid]::NewGuid().ToString('N')
    Write-Utf8Text -Path $request -Value (@{ path = $Path; report = ($Kind -ceq 'onec-report'); nonce = $nonce; outputPath = $output } | ConvertTo-Json)
    $denied = [pscustomobject]@{ value = $false }
    $options = @{}
    $watch = $(if ($null -ne $Target.state) { New-AutoUpdateSecurityWatch -State $Target.state -EpfPath $checker -ResultPath $output })
    if ($watch) {
        $options.CompletionGraceSeconds = 0
        $options.CompletionProbe = {
            param($sample)
            if (Test-AutoUpdateSecurityDenial -Watch $watch -Probe $sample) { $denied.value = $true; throw 'ITL_EXTERNAL_FILE_SECURITY' }
            return $true
        }
    }
    $native = ''
    try {
        Invoke-OneCLaunchWithSignatureRetry -InfoBasePath $Target.path -Launch {
            Invoke-Enterprise -InfoBaseKind $Target.kind -InfoBasePath $Target.path -User $Target.user -Password $Target.password `
                -EnterpriseArgs @('/Execute', $checker, "/CExternalFileCheck;Params=$request") -RequireOwnedProcessRelease -TimeoutSeconds 180 @options
        } | Out-Null
    } catch { $native = $_.Exception.Message }
    if ($denied.value) {
        throw "ITL_EXTERNAL_FILE_SECURITY: the platform asks this user of the base to allow every external file, and nobody can answer in a hidden session. Allow it once with -Action configure-dev-branch-unsafe-action-protection, then repeat the check."
    }
    $result = $(if (Test-Path -LiteralPath $output -PathType Leaf) { Read-Utf8Text -Path $output | ConvertFrom-Json })
    if ($null -eq $result -or [string]$result.nonce -cne $nonce) {
        # A module error can end the session before it writes a report.
        $tail = Read-VanessaDesignerAgentSafeLogTail -Path $script:LastLogPath
        throw "ITL_EXTERNAL_FILE_NO_REPORT: the session of '$($Target.path)' ended without a report. $native Log: $script:LastLogPath. $tail"
    }
    if ([string]$result.status -cne 'passed') { throw "ITL_EXTERNAL_FILE_NOT_OPENED: $($result.stage): $(([string]$result.error).Trim())" }
    return $result
}

function Invoke-ItlExternalFileCommand {
    # The counterpart of Invoke-ItlComponentCommand for the built-in steps.
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][object]$Command, [Parameter(Mandatory)][string]$LogPath)

    $configurationId = [string]($Command.args | Select-Object -First 1)
    $result = [ordered]@{ step = $Step; command = $Command.command; args = @($Command.args); exitCode = $null; durationSeconds = 0.0; status = 'failed'; notOpenedForms = @() }
    $problem = ''
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $source = Get-ItlExternalFileRoot -Directory @(Get-ItlComponentAbsolutePaths -Component $Component)[0] -Kind $Component.kind -Owner "component '$($Component.componentId)'"
        $target = Get-ItlExternalFileTarget -ConfigurationId $configurationId
        $directory = Join-Path $script:ProjectRoot (Split-Path -Parent @($Component.artifacts)[0])
        $file = Join-Path $directory ($source.name + $source.type.extension)
        if ($Step -ceq 'build') {
            # A renamed object must not leave its former file among the artifacts.
            if (Test-Path -LiteralPath $directory -PathType Container) { Get-ChildItem -LiteralPath $directory -File -Filter ('*' + $source.type.extension) | Remove-Item -Force }
            Build-ItlExternalFile -Source $source -Target $target -Path $file
        } else {
            $opened = Test-ItlExternalFileOpens -Target $target -Path $file -Kind $Component.kind
            $result.notOpenedForms = @($opened.notOpenedForms | Where-Object { $_ })
        }
        $result.exitCode = 0
        $result.status = 'passed'
    } catch {
        $problem = $_.Exception.Message
        if ($configurationId -and $Step -ceq 'test') { $problem = "Configuration '$configurationId': $problem" }
    }
    $result.durationSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
    Add-Utf8Text -Path $LogPath -Value ("=== ${Step}: $($Command.command) $configurationId`r`n--- $($result.status); seconds: $($result.durationSeconds) $problem`r`n")
    return [pscustomobject]@{ record = [pscustomobject]$result; problem = $problem }
}

function Get-ItlExternalFileScaffold {
    param([Parameter(Mandatory)][object]$Type)
    $path = Join-Path (Get-AiRules1cInstalledSkillRoot -SkillName '1c-metadata-manage' -Client (Get-ItlActiveClient)) "tools\$($Type.scaffold)\scripts\init.ps1"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "ITL_EXTERNAL_FILE_TOOL: '$path' is missing. Restore the agent rules with update-ai-rules, then repeat init-external-file." }
    return $path
}

function Initialize-ItlExternalFile {
    # One command from nothing, or from a ready file, to sources and a component.
    param([string]$ComponentId, [string]$Kind = '', [string]$Name = '', [string]$FilePath = '', [string[]]$AppliesTo = @())

    if (-not $ComponentId) { throw 'ITL_EXTERNAL_FILE_INPUT: pass -ComponentId, a short Latin id of the new processor or report, for example debt-report.' }
    $file = ''
    if ($FilePath) {
        $file = Resolve-ProjectPath $FilePath
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "ITL_EXTERNAL_FILE_INPUT: file '$file' was not found." }
        $byExtension = @{ '.epf' = 'processor'; '.erf' = 'report' }[[IO.Path]::GetExtension($file).ToLowerInvariant()]
        if (-not $byExtension -or ($Kind -and $Kind -cne $byExtension)) { throw "ITL_EXTERNAL_FILE_INPUT: '$file' is not a $(if ($Kind -ceq 'report') { 'report (.erf)' } elseif ($Kind) { 'processor (.epf)' } else { 'processor (.epf) or a report (.erf)' })." }
        $Kind = $byExtension
    } elseif ($Name -notmatch '^[\p{L}_][\p{L}\p{Nd}_]*$' -or $Kind -cnotin @('processor', 'report')) {
        throw 'ITL_EXTERNAL_FILE_INPUT: pass -ExternalFilePath with a ready .epf or .erf, or -ExternalFileKind processor|report with -ExternalFileName, a 1C identifier such as ОтчетПоДолгам.'
    }
    $type = Get-ItlExternalFileType -Kind "onec-$Kind"
    $relative = "$($type.folder)/$ComponentId"
    $destination = Join-Path $script:ProjectRoot $relative
    if (Test-Path -LiteralPath $destination) {
        if (@(Get-ItlProjectComponents | Where-Object { $_.componentId -ceq $ComponentId }).Count -eq 0) { throw "ITL_EXTERNAL_FILE_UNDECLARED: '$relative' exists, but no component describes it, for example after an interrupted run. Nothing was changed. Keep these sources by adding a component with this id, kind $($type.kind) and this path with component-set, or move the folder away and repeat the command." }
        throw "ITL_EXTERNAL_FILE_EXISTS: '$relative' already exists. Choose another -ComponentId, or edit these sources; nothing was changed."
    }
    $target = Get-ItlExternalFileTarget -ConfigurationId ''
    $targets = @(@($AppliesTo) | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($targets.Count -eq 0) {
        $primary = $(if (Test-ItlDeclaredComponents) { Get-ItlPrimaryComponent })
        $targets = @($(if ($null -ne $primary) { $primary.componentId } else { 'onec-main' }))
    }

    $work = Join-Path $script:ProjectRoot ('.agent-1c/tmp/external-file/' + [guid]::NewGuid().ToString('N'))
    $staging = Join-Path $work 'src'
    New-Item -ItemType Directory -Force -Path $staging | Out-Null
    $moved = $false
    try {
        $request = Join-Path $work 'component.json'
        Write-Utf8Text -Path $request -Value (@{ components = @([ordered]@{ componentId = $ComponentId; kind = $type.kind; sourceProvider = 'local'; path = $relative; appliesTo = $targets }) } | ConvertTo-Json -Depth 6)
        # Every refusal comes before the first new file.
        Set-ItlProjectComponentDeclarations -Path $request -Preview | Out-Null
        if ($file) {
            Set-RunStage -Stage 'external-file.unpack' -Detail "Unpacking $file"
            $copy = Join-Path $work ('source' + $type.extension)
            Copy-Item -LiteralPath $file -Destination $copy
            Invoke-ItlExternalFileDesigner -Target $target -Arguments @('/DumpExternalDataProcessorOrReportToFiles', $staging, $copy, '-Format', 'Hierarchical')
        } else {
            Set-RunStage -Stage 'external-file.create' -Detail "Creating $Name"
            $scaffold = Invoke-ItlNativeProcessCapture -FilePath 'powershell.exe' -WorkingDirectory $script:ProjectRoot -Arguments @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Get-ItlExternalFileScaffold -Type $type), '-Name', $Name, '-SrcDir', $staging)
            if ($scaffold.exitCode -ne 0) { throw "ITL_EXTERNAL_FILE_CREATE: the template was not created: $($scaffold.stdout) $($scaffold.stderr)" }
        }
        $source = Get-ItlExternalFileRoot -Directory $staging -Kind $type.kind -Owner "'$ComponentId'"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Move-Item -LiteralPath $staging -Destination $destination
        $moved = $true
        $declared = Set-ItlProjectComponentDeclarations -Path $request
    } catch {
        if ($moved) { Remove-Item -LiteralPath $destination -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    $report = [Collections.Generic.List[string]]::new()
    $report.Add($(if ($type.kind -ceq 'onec-report') { '## Внешний отчёт добавлен' } else { '## Внешняя обработка добавлена' }))
    Add-RunUserReportLine -Lines $report -Label 'Имя' -Value $source.name
    Add-RunUserReportLine -Lines $report -Label 'Исходники' -Value $relative
    Add-RunUserReportLine -Lines $report -Label 'Для конфигурации' -Value ($targets -join ', ')
    Add-RunUserReportLine -Lines $report -Label 'Дальше' -Value '`/itl-check` соберёт файл и откроет его в базе, `/itl-result` отдаст готовый файл'
    Write-AndSetRunUserReport -Lines $report
    return [pscustomobject][ordered]@{ schemaVersion = 1; kind = 'itl-external-file'; componentId = $ComponentId; componentKind = $type.kind; name = $source.name; path = $relative; appliesTo = $targets; changes = $declared.changes }
}
