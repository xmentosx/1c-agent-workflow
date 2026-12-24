# The main project folder may own one working infobase without a branch. Its
# record has the format of a branch record and stays in the same store, so port
# leases, result retention and infobase ownership see it without a second list.

function Get-ItlBaseWorkplaceName { return 'base-workplace' }

function Test-ItlBaseWorkplace {
    param([AllowNull()][object]$State)
    return ($null -ne $State -and [string](Get-StateValue -State $State -Name 'workplaceKind' -Default '') -ceq 'base')
}

function Get-ItlBaseWorkplaceBaseline {
    # Work without a branch is compared with the commit that connected the base:
    # against master itself the main folder would never have a change.
    $state = Read-ItlBaseWorkplace
    if ($null -eq $state -or (Get-CurrentBranch) -like 'itldev/*') { return '' }
    $commit = [string](Get-StateValue -State $state -Name 'createdFromCommit' -Default '')
    if (-not (Test-GitCommitExists $commit)) { throw "ITL_BASE_WORKPLACE_BASELINE_MISSING: commit '$commit' of the working base record is absent from this repository. Restore it from the shared repository and repeat the command." }
    return $commit
}

function Test-ItlDirectBaseWorkplace {
    # The infobase itself belongs to the user: it is never loaded with a
    # configuration, reset, restored or deleted by the workflow.
    param([AllowNull()][object]$State)
    return ((Test-ItlBaseWorkplace -State $State) -and [string](Get-StateValue -State $State -Name 'infoBaseOwnership' -Default '') -cne 'copy')
}

function Read-ItlBaseWorkplace {
    # Only the record of this very folder counts: a branch worktree or another
    # project never inherits somebody else's working infobase.
    param([string]$ProjectRoot = $script:ProjectRoot)

    $path = Join-Path $ProjectRoot (".agent-1c\dev-branches\{0}.json" -f (Get-ItlBaseWorkplaceName))
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $state = Read-DevBranchStateFile -Path $path
    if (-not (Test-ItlBaseWorkplace -State $state)) {
        throw "ITL_BASE_WORKPLACE_INVALID: '$path' is not a working base record. Repeat init-project for this project; the infobase itself is not touched."
    }
    return $state
}

function Test-ItlProtectedInfoBase {
    # The user's own base of this project. Branch worktrees reach it as well: it
    # is the source base of the project, and the one meant without an address.
    param([string]$InfoBaseKind = '', [string]$InfoBasePath = '')

    $state = Read-ItlBaseWorkplace
    if ($null -eq $state) { $state = Read-ItlBaseWorkplace -ProjectRoot (Get-MainWorktreePath) }
    if (-not (Test-ItlDirectBaseWorkplace -State $state)) { return $false }
    if (-not $InfoBasePath) { $InfoBaseKind = Get-InfoBaseKind; $InfoBasePath = Get-SourceInfoBasePath }
    $own = Get-OneCInfoBaseIdentity -InfoBaseKind ([string]$state.infoBaseKind) -InfoBasePath ([string]$state.devBranchInfoBasePath)
    return ([string]$own.key -ceq [string](Get-OneCInfoBaseIdentity -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath).key)
}

function Assert-ItlSourceBaseTransferAllowed {
    # Refuses before the first lock in the 1C repository, not halfway.
    if (-not (Test-ItlProtectedInfoBase)) { return }
    throw "ITL_BASE_WORKPLACE_PROTECTED: the source base '$(Get-SourceInfoBasePath)' is the user's own working base, and a transfer to the 1C repository would replace its configuration. Nothing was started. Export the result with export-dev-branch-result and transfer it by hand, or set SOURCE_INFOBASE_PATH in .dev.env of the main folder to a separate base connected to the repository and run sync-master."
}

function Assert-ItlDirectBaseDesignerOperation {
    # Every Designer launch passes here, so no caller has to remember that the
    # user's own infobase may only receive an extension.
    param([string]$InfoBaseKind, [string]$InfoBasePath, [string[]]$DesignerArgs)

    if ($DesignerArgs -contains '-Extension') { return }
    $forbidden = @($DesignerArgs | Where-Object { $_ -in @('/LoadCfg', '/LoadConfigFromFiles', '/MergeCfg', '/UpdateCfg', '/DeleteCfg', '/RollbackCfg',
        '/UpdateDBCfg', '/RestoreIB', '/EraseData', '/ConfigurationRepositoryUpdateCfg', '/ConfigurationRepositoryBindCfg', '/ConfigurationRepositoryUnbindCfg') })
    if ($forbidden.Count -eq 0) { return }
    if (-not (Test-ItlProtectedInfoBase -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath)) { return }
    throw "ITL_BASE_WORKPLACE_PROTECTED: '$($forbidden[0])' would replace the configuration or data of the user's own base. Nothing was started. Change the configuration in a branch: -Action new-dev-branch -DevBranchName <name>."
}

function Assert-ItlBaseWorkplaceNameAvailable {
    param([string]$SafeName)
    if ($SafeName -eq (Get-ItlBaseWorkplaceName)) {
        throw "ITL_BASE_WORKPLACE_NAME_RESERVED: '$SafeName' names the working base of the main project folder. Choose another branch name."
    }
}

function Assert-ItlBaseWorkplaceOperation {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Operation)

    # An operation is listed here only when it neither merges, resets nor
    # transfers anything. A new branch operation is therefore refused by default.
    $supported = @(
        'doctor', 'get-review-scope',
        'start-roctup-mcp', 'stop-roctup-mcp', 'roctup-mcp-status', 'install-vanessa-mcp',
        'ITL on-demand orphan recovery', 'ITL on-demand Vanessa TestClient', 'ITL execution planning', 'ITL on-demand MCP',
        'start-vanessa-profile', 'status-vanessa-profile', 'stop-vanessa-profile', 'stop-dev-branch-test-clients',
        'repair-dev-branch-tooling', 'acknowledge-event-log-errors', 'configure-dev-branch-unsafe-action-protection',
        'check-dev-branch', 'update-dev-branch-base', 'export-dev-branch-result',
        'init-dev-branch-extension', 'set-dev-branch-extension', 'dump-dev-branch-extension',
        'begin-verification-repair', 'extend-verification-repair', 'begin-verification-change', 'complete-verification-change',
        'attest-verification-suites', 'begin-one-off-proof', 'complete-one-off-proof'
    )
    if ($Operation -notin $supported) {
        throw "ITL_BASE_WORKPLACE_BRANCH_REQUIRED: '$Operation' needs a development branch, and this folder works with a base without one. Nothing was changed. Create a branch with -Action new-dev-branch -DevBranchName <name> and repeat the operation in its folder."
    }
    if ((Get-FullPathNormalized $script:ProjectRoot) -ne (Get-FullPathNormalized ([string]$State.stateProjectRoot))) {
        throw "$Operation must be run from the project folder that owns the working base: $($State.stateProjectRoot)."
    }
}

function Read-ItlCurrentWorkplace {
    # The single answer to "which infobase does this folder work with".
    param([Parameter(Mandatory)][string]$Operation)

    $currentBranch = Get-CurrentBranch
    if ($currentBranch -like 'itldev/*') {
        $state = Read-DevBranchState -Name ($currentBranch.Substring('itldev/'.Length))
        Assert-CurrentProjectRootMatchesDevBranchState -State $state -Operation $Operation
        return $state
    }
    $state = Read-ItlBaseWorkplace
    if ($null -eq $state) {
        throw "$Operation must be run from an active itldev/* development branch worktree. Current branch: $(if ($currentBranch) { $currentBranch } else { '<none>' })"
    }
    Assert-ItlBaseWorkplaceOperation -State $state -Operation $Operation
    return $state
}

function ConvertTo-ItlWorkBaseMode {
    param([AllowEmptyString()][string]$Value)
    $mode = $Value.Trim().ToLowerInvariant()
    if ($mode -in @('', 'branches')) { return '' }
    if ($mode -notin @('direct', 'copy')) {
        throw "ITL_WORK_BASE_INVALID: workBase '$Value' is unknown. Use direct (work in the base itself), copy (one separate copy) or branches."
    }
    return $mode
}

function Test-ItlBaseOnlyProject { return ((Get-ItlConfigurationSourceMode) -ceq 'base-only') }

function Get-ItlWorkBaseMode {
    $mode = ConvertTo-ItlWorkBaseMode -Value ([string](Get-EnvValue -Name 'WORK_BASE' -Default ''))
    if (-not $mode) {
        throw "ITL_WORK_BASE_REQUIRED: this project works with a base without its sources. Set WORK_BASE in .dev.env to direct (the base itself; its data changes cannot be undone) or copy (one separate copy) and repeat init-project."
    }
    return $mode
}

function Get-ItlWorkBaseTarget {
    # Where the work happens: the chosen base or the place of its only copy.
    $kind = Get-InfoBaseKind
    $source = $(if ($kind -eq 'file') { Resolve-InfoBasePath (Get-SourceInfoBasePath) } else { Get-SourceInfoBasePath })
    $mode = Get-ItlWorkBaseMode
    $path = $source
    if ($mode -ceq 'copy') {
        # Nothing proves that a server address is free, so a server base is never overwritten here.
        if ($kind -ne 'file') { throw 'ITL_WORK_BASE_COPY_SERVER: a separate copy is made only of a file base. Prepare a copy of the server base with its own tools, give the address of that copy as the base and set WORK_BASE=direct, or work directly in the chosen base. Then repeat init-project.' }
        $path = [string](Get-EnvValue -Name 'WORK_BASE_PATH' -Default '')
        $path = Resolve-ProjectPath $(if ($path) { $path } else { Join-Path (Get-DevBranchInfoBaseRoot) (Get-ItlBaseWorkplaceName) })
        $sourceIdentity = Get-OneCInfoBaseIdentity -InfoBaseKind $kind -InfoBasePath $source
        if ([string]$sourceIdentity.key -ceq [string](Get-OneCInfoBaseIdentity -InfoBaseKind $kind -InfoBasePath $path).key) {
            throw "ITL_WORK_BASE_COPY_IS_SOURCE: '$path' is the source base itself. Choose another WORK_BASE_PATH, or WORK_BASE=direct to work in this base."
        }
    }
    return [pscustomobject]@{ mode = $mode; kind = $kind; source = $source; path = $path }
}

function Assert-ItlWorkBaseReady {
    # Fails before the long part of the setup, not after it.
    $target = Get-ItlWorkBaseTarget
    if ($target.kind -ne 'file') { return }
    $file = Join-Path $target.source '1Cv8.1CD'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "ITL_WORK_BASE_MISSING: '$($target.source)' has no file infobase (1Cv8.1CD). Correct SOURCE_INFOBASE_PATH and repeat init-project."
    }
    if ($target.mode -cne 'copy') { return }
    $copied = Test-Path -LiteralPath (Join-Path $target.path '1Cv8.1CD') -PathType Leaf
    $workplace = Read-ItlBaseWorkplace
    # A base that was connected as the user's own stays the user's own.
    if ($copied -and ($null -eq $workplace -or [string]$workplace.infoBaseOwnership -cne 'copy' -or (Get-FullPathNormalized ([string]$workplace.devBranchInfoBasePath)) -ne (Get-FullPathNormalized $target.path))) {
        throw "ITL_WORK_BASE_COPY_OCCUPIED: '$($target.path)' already holds a base that this project did not create. It is not changed. Choose an empty folder in WORK_BASE_PATH and repeat init-project."
    }
    if (-not $copied) {
        $size = (Get-Item -LiteralPath $file).Length
        $drive = [IO.Path]::GetPathRoot($target.path)
        if ($drive -match '^[A-Za-z]:') {
            $free = [IO.DriveInfo]::new($drive).AvailableFreeSpace
            if ($free -lt $size + 256MB) {
                throw "ITL_WORK_BASE_DISK_SPACE: the copy needs $([math]::Ceiling($size / 1MB)) MB, and $drive has $([math]::Floor($free / 1MB)) MB free. Set WORK_BASE_PATH to another drive, or WORK_BASE=direct to work without a copy, and repeat init-project."
            }
        }
    }
}

function Copy-ItlWorkBase {
    param([Parameter(Mandatory)][object]$Target)

    # An interrupted copy never looks finished: the base gets its name last.
    New-Item -ItemType Directory -Force -Path $Target.path | Out-Null
    $partial = Join-Path $Target.path '1Cv8.1CD.partial'
    $final = Join-Path $Target.path '1Cv8.1CD'
    try {
        Copy-Item -LiteralPath (Join-Path $Target.source '1Cv8.1CD') -Destination $partial -Force
    } catch {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        throw "ITL_WORK_BASE_COPY_FAILED: '$($Target.source)' could not be copied: $($_.Exception.Message) If somebody holds the base exclusively, close that session and repeat the same command."
    }
    if (Test-Path -LiteralPath $final) { Remove-Item -LiteralPath $final -Force }
    Remove-BranchSeedFileRuntimeSidecars -ArtifactPath $final
    Move-Item -LiteralPath $partial -Destination $final
    Copy-BranchSeedFileDoNotCopyMarker -SourceInfoBasePath $Target.source -DestinationInfoBasePath $Target.path
}

function Save-ItlBaseWorkplaceStep {
    param([hashtable]$State, [string]$Status)
    [void](Save-DevBranchInitializationState -SafeDevBranchName (Get-ItlBaseWorkplaceName) -State $State -Status $Status)
}

function Initialize-ItlBaseWorkplace {
    # Repeating the command continues from the last finished step.
    param([switch]$RenewCopy)

    Assert-ItlWorkBaseReady
    $target = Get-ItlWorkBaseTarget
    $name = Get-ItlBaseWorkplaceName
    $existing = Read-ItlBaseWorkplace
    $ownership = $(if ($target.mode -ceq 'copy') { 'copy' } else { 'direct' })
    $sameBase = $false
    if ($null -ne $existing) {
        $before = Get-OneCInfoBaseIdentity -InfoBaseKind ([string]$existing.infoBaseKind) -InfoBasePath ([string]$existing.devBranchInfoBasePath)
        $after = Get-OneCInfoBaseIdentity -InfoBaseKind $target.kind -InfoBasePath $target.path
        $sameBase = [string]$before.key -ceq [string]$after.key -and [string]$existing.infoBaseOwnership -ceq $ownership
        if (-not $sameBase -or $RenewCopy) { Stop-DevBranchRuntimeBeforeInfobaseMutation -State $existing -Reason 'working base change' }
    }
    $state = @{}
    if ($null -ne $existing) {
        $saved = ConvertTo-Agent1cHashtable $existing
        foreach ($key in $saved.Keys) { if ($key -notin @('statePath', 'stateProjectRoot')) { $state[$key] = $saved[$key] } }
    }
    $status = $(if ($sameBase -and -not $RenewCopy) { Get-DevBranchInitializationStatus -State $existing } else { 'initializing' })
    $commit = Get-CurrentCommit
    $now = (Get-Date).ToString('o')
    $state['workplaceKind'] = 'base'
    $state['infoBaseOwnership'] = $ownership
    $state['devBranchName'] = $name
    $state['safeDevBranchName'] = $name
    $state['devBranch'] = Get-MasterBranch
    if (-not $state.ContainsKey('devBranchKind')) { $state['devBranchKind'] = 'base' }
    $state['createdWithWorktree'] = $false
    $state['worktreePath'] = $script:ProjectRoot
    $state['mainWorktreePath'] = $script:ProjectRoot
    $state['infoBaseKind'] = $target.kind
    $state['devBranchInfoBasePath'] = $target.path
    $state['sourceUsesRepository'] = $false
    if (-not $state.ContainsKey('memoryCycle')) { $state['memoryCycle'] = @{ current = [guid]::NewGuid().ToString('N'); reserved = '' } }
    if (-not $state.ContainsKey('createdFromCommit')) {
        $state['createdFromCommit'] = $commit
        $state['lastConfigBaseUpdatedCommit'] = $commit
        $state['yaxunitApplicabilityBaseline'] = [ordered]@{ schemaVersion = 1; commit = $commit; legacy = $false; recordedAt = $now }
    }
    Set-DevBranchStateDefaults -State $state -DevBranchKind ([string]$state['devBranchKind']) -PublicationStatus 'disabled' -PublicationMode 'none' -Now $now
    if ($status -ceq 'initializing') {
        # Another or renewed base holds nothing that was loaded or proved before.
        foreach ($field in @('lastExtensionDesignerFingerprint', 'lastExtensionDesignerTreeObjectId', 'lastExtensionDesignerLoadedAt', 'configLoadStatus',
            'unsafeActionProtectionResolution', 'eventLogBaselinePath', 'enterpriseNormalizedAt')) { $state[$field] = '' }
        $state['enterpriseNormalizationStatus'] = 'pending'
        $state['enterpriseNormalizationProofVersion'] = 0
        $state['repositoryUnbound'] = $false
        $state['toolingInfoBaseGeneration'] = [guid]::NewGuid().ToString('N')
        if ([string](Get-StateValue -State $existing -Name 'lastVerificationStatus' -Default '') -ceq 'passed') {
            $state['lastVerificationStatus'] = 'stale'
            $state['lastVerificationStaleAt'] = $now
            $state['lastVerificationStaleReason'] = 'The working base was replaced.'
        }
        # The record precedes the copy: an interrupted copy is recognized as ours.
        Save-ItlBaseWorkplaceStep -State $state -Status 'initializing'
        if ($ownership -ceq 'copy') {
            Write-Host "Copying the base: $($target.source) -> $($target.path)"
            Copy-ItlWorkBase -Target $target
            $state['infoBaseCopiedAt'] = (Get-Date).ToString('o')
        }
        $status = 'infobase-copied'
        Save-ItlBaseWorkplaceStep -State $state -Status $status
    }
    if ($status -ceq 'infobase-copied') {
        if ($ownership -ceq 'copy') {
            # Harmless for a base without storage, so nobody has to know about it.
            Invoke-Designer -InfoBasePath $target.path -InfoBaseKind $target.kind -DesignerArgs @('/ConfigurationRepositoryUnbindCfg', '-force') | Out-Null
            $state['repositoryUnbound'] = $true
            $launcher = Register-DevBranchInLauncher -InfoBaseKind $target.kind -InfoBasePath $target.path -SafeDevBranchName $name -ExistingLauncherId ([string]$state['launcherInfoBaseId'])
            $state['launcherRegistered'] = $launcher.registered
            $state['launcherInfoBaseName'] = $launcher.name
            $state['launcherFolder'] = $launcher.folder
            $state['launcherInfoBaseId'] = $launcher.id
            $state['launcherListPath'] = $launcher.listPath
        }
        # The setup has already asked about this very base; a deferred answer
        # stays deferred instead of becoming a second question.
        if ($null -eq (Get-ValidSourceInfoBaseUnsafeActionProtectionConfirmation)) { $state['unsafeActionProtectionResolution'] = 'skip' }
        else { $state = Resolve-DevBranchUnsafeActionProtectionState -State $state -InfoBaseKind $target.kind -InfoBasePath $target.path -BranchName $name -MainProjectRoot $script:ProjectRoot }
        $status = 'launcher-registered'
        Save-ItlBaseWorkplaceStep -State $state -Status $status
    }
    $record = Invoke-DevBranchDefaultMcpSetup -State (Read-ItlBaseWorkplace)
    if ($status -cne 'ready') {
        $baseline = Join-Path $script:ProjectRoot '.agent-1c\event-log-baselines\base-workplace-source.json'
        Write-Utf8Text -Path $baseline -Value ((Get-SourceEventLogSeedBaseline | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
        $record = Initialize-DevBranchEventLogBaseline -State $record -SeedBaselinePath $baseline
        Ensure-DevBranchEventLogPendingCursor -State $record -Reason 'branch-copy' | Out-Null
        # A copied base asks about its new place at the first start. The base
        # itself has already been started by its users.
        if ($ownership -ceq 'copy') { Ensure-DevBranchEnterpriseNormalized -State (Read-ItlBaseWorkplace) -Reason 'branch-copy' | Out-Null }
        Update-DevBranchState -State (Read-ItlBaseWorkplace) -Updates @{ initializationStatus = 'ready'; initializationError = ''; initializationUpdatedAt = (Get-Date).ToString('o') }
    }
    $record = Read-ItlBaseWorkplace
    Sync-DevBranchContextToDotEnv -State $record
    Sync-KiloItlCommandSurface
    Write-ItlBaseWorkplaceStatusLines
    return $record
}

function Sync-ItlBaseWorkplace {
    # The base-only counterpart of a master refresh: there are no sources to dump.
    Write-Section 'Refresh the working base'
    $target = Get-ItlWorkBaseTarget
    if ($target.mode -ceq 'copy') { $record = Initialize-ItlBaseWorkplace -RenewCopy }
    else { $record = Initialize-ItlBaseWorkplace }
    $report = [Collections.Generic.List[string]]::new()
    $report.Add('## Обновление рабочей базы')
    Add-RunUserReportLine -Lines $report -Label 'Рабочая база' -Value ([string]$record.devBranchInfoBasePath)
    Add-RunUserReportLine -Lines $report -Label 'Результат' -Value $(if ($target.mode -ceq 'copy') { 'копия снята заново; расширение загрузит следующая проверка' } else { 'работа идёт прямо в базе, обновлять нечего' })
    Write-AndSetRunUserReport -Lines $report
}

function Export-ItlConfigurationRoot {
    # An extension scaffold needs only the root and the main language of its
    # configuration. Both come from the base itself, without a full dump.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$OutputPath)

    New-Item -ItemType Directory -Force -Path $OutputPath | Out-Null
    $listPath = Join-Path (Split-Path -Parent $OutputPath) ((Split-Path -Leaf $OutputPath) + '-objects.txt')
    $dump = {
        param([string]$ObjectName)
        [IO.File]::WriteAllText($listPath, $ObjectName + [Environment]::NewLine, [Text.UTF8Encoding]::new($true))
        Invoke-Designer -InfoBasePath $State.devBranchInfoBasePath -InfoBaseKind $State.infoBaseKind -DesignerArgs @(
            '/DumpConfigToFiles', $OutputPath, '-listFile', $listPath, '-Format', 'Hierarchical') | Out-Null
    }
    & $dump 'Configuration'
    $rootPath = Join-Path $OutputPath 'Configuration.xml'
    if (-not (Test-Path -LiteralPath $rootPath -PathType Leaf)) {
        throw "ITL_CONFIGURATION_ROOT_MISSING: 1C did not export the configuration root of '$($State.devBranchInfoBasePath)'. See $($script:LastLogPath) and repeat the same command."
    }
    $language = [regex]::Match((Read-Utf8Text -Path $rootPath), '<DefaultLanguage>(Language\.[^<]+)</DefaultLanguage>').Groups[1].Value
    if ($language) { & $dump $language }
    return $OutputPath
}

function Test-ItlWorkplaceIgnoresConfigurationSource {
    # The working base brings its own configuration and never loads src/cf. The
    # sources dumped for branches are no work done in the main folder.
    return [bool](Get-ItlBaseWorkplaceBaseline)
}

function Start-ItlConfigurationDevelopment {
    # The first branch of a project without configuration sources asks for them.
    # Everything made so far is committed in master, so the branch receives it.
    # An interrupted dump is continued by Resume-ItlConfigurationDevelopment.
    Write-Host 'The first development branch: the configuration sources are dumped now and stay in the project.'
    Set-ItlConfigurationSourceMode -Mode 'edit'
    $relative = ConvertTo-ProjectRelativePath -Path $script:ConfigPath
    Invoke-Git @('add', '--', $relative)
    Invoke-Git @('commit', '-m', 'chore: develop the configuration in branches', '--', $relative)
    $script:ItlConfigurationDevelopmentStarted = $true
}

function Resume-ItlConfigurationDevelopment {
    # Repeating the first branch command finishes a dump that did not end. An
    # ordinary project has no working base record and keeps its own refusal.
    param([AllowNull()][object]$SeedManifest)

    if ($null -eq (Read-ItlBaseWorkplace) -or $null -eq $SeedManifest -or (Test-BranchSeedArtifactReady -Manifest $SeedManifest)) { return $false }
    Write-Host 'The previous dump of the configuration sources did not finish. Repeating it.'
    $script:ItlConfigurationDevelopmentStarted = $true
    Sync-Master -NoDelegate -SeedPolicy 'Rebuild'
    return $true
}

function Write-ItlConfigurationDevelopmentNotice {
    if (-not (Get-Variable -Name ItlConfigurationDevelopmentStarted -Scope Script -ValueOnly -ErrorAction SilentlyContinue)) { return }
    $line = '- Конфигурация теперь дорабатывается в ветках: её исходники выгружены в проект.'
    $line += $(if (Test-ItlDirectBaseWorkplace -State (Read-ItlBaseWorkplace)) {
        ' Рабочую базу workflow не меняет, поэтому в хранилище 1С результат переносится вручную. Чтобы переносил workflow, укажите в `.dev.env` основного каталога отдельную базу, подключённую к хранилищу: SOURCE_INFOBASE_PATH, SOURCE_USES_REPOSITORY=true и REPOSITORY_*.'
    } else {
        ' Если она хранится в хранилище 1С, укажите в `.dev.env` основного каталога SOURCE_USES_REPOSITORY=true и данные REPOSITORY_*, иначе перенос в хранилище останется ручным.'
    })
    Write-Host $line
    if ($script:RunUserReport) { Set-RunUserReport -Report "$script:RunUserReport`n$line" }
}

function Open-ItlInfoBase {
    # A visible client for the person, on the base of this folder and with its
    # saved login. The session limit counts it like any other session.
    $state = Read-DevBranchState -Name $DevBranchName
    if ((Get-DevBranchInitializationStatus -State $state) -cne 'ready') { throw 'Рабочая база ещё не готова. Дождитесь окончания подготовки.' }
    $kind = [string](Get-StateValue -State $state -Name 'infoBaseKind' -Default (Get-InfoBaseKind))
    $path = [string]$state.devBranchInfoBasePath
    Assert-InfoBaseAvailable -Kind $kind -Path $path -SettingName 'infobase path'
    $arguments = @('ENTERPRISE') + @(New-InfobaseArgs -Kind $kind -Path $path -User (Get-EnvValue -Name 'IB_USER') -Password (Get-EnvValue -Name 'IB_PASSWORD'))
    $process = Start-OneCProcessBackground -FilePath (Resolve-EnterpriseClientExecutablePath -ClientType Thin) -Arguments $arguments -InfoBaseKind $kind -InfoBasePath $path -Purpose 'user-session' -Visible
    Write-Host "1C opened: PID $($process.Id), infobase $path"
}

function Write-ItlBaseWorkplaceStatusLines {
    $state = Read-ItlBaseWorkplace
    if ($null -eq $state) { return }
    Write-Host "Working base: $($state.devBranchInfoBasePath)"
    Write-Host "Working base mode: $(if (Test-ItlDirectBaseWorkplace -State $state) { 'the base itself; its data changes cannot be undone' } else { 'separate copy' })"
}
