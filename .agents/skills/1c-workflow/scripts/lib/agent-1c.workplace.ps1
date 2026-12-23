# The main project folder may own one working infobase without a branch. Its
# record has the format of a branch record and stays in the same store, so port
# leases, result retention and infobase ownership see it without a second list.

function Get-ItlBaseWorkplaceName { return 'base-workplace' }

function Test-ItlBaseWorkplace {
    param([AllowNull()][object]$State)
    return ($null -ne $State -and [string](Get-StateValue -State $State -Name 'workplaceKind' -Default '') -ceq 'base')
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
    $path = Join-Path $script:ProjectRoot (".agent-1c\dev-branches\{0}.json" -f (Get-ItlBaseWorkplaceName))
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $state = Read-DevBranchStateFile -Path $path
    if (-not (Test-ItlBaseWorkplace -State $state)) {
        throw "ITL_BASE_WORKPLACE_INVALID: '$path' is not a working base record. Repeat init-project for this project; the infobase itself is not touched."
    }
    return $state
}

function Assert-ItlDirectBaseDesignerOperation {
    # Every Designer launch passes here, so no caller has to remember that the
    # user's own infobase may only receive an extension.
    param([string]$InfoBaseKind, [string]$InfoBasePath, [string[]]$DesignerArgs)

    if ($DesignerArgs -contains '-Extension') { return }
    $forbidden = @($DesignerArgs | Where-Object { $_ -in @('/LoadCfg', '/LoadConfigFromFiles', '/MergeCfg', '/UpdateCfg', '/DeleteCfg', '/RollbackCfg',
        '/UpdateDBCfg', '/RestoreIB', '/EraseData', '/ConfigurationRepositoryBindCfg', '/ConfigurationRepositoryUnbindCfg') })
    if ($forbidden.Count -eq 0) { return }
    $state = Read-ItlBaseWorkplace
    if (-not (Test-ItlDirectBaseWorkplace -State $state)) { return }
    $own = Get-OneCInfoBaseIdentity -InfoBaseKind ([string]$state.infoBaseKind) -InfoBasePath ([string]$state.devBranchInfoBasePath)
    $target = Get-OneCInfoBaseIdentity -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath
    if ([string]$own.key -cne [string]$target.key) { return }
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

function Write-ItlBaseWorkplaceStatusLines {
    $state = Read-ItlBaseWorkplace
    if ($null -eq $state) { return }
    Write-Host "Working base: $($state.devBranchInfoBasePath)"
    Write-Host "Working base mode: $(if (Test-ItlDirectBaseWorkplace -State $state) { 'the base itself; its data changes cannot be undone' } else { 'separate copy' })"
}
