# The state of a project as data for `status -Mode json`, `status -Mode versions`
# and the project panel. Every value comes from its owner; nothing is stored.

function Get-ItlOperationSummary {
    # The latest recorded operation of one folder, running or finished.
    param([Parameter(Mandatory)][string]$Root)

    $operation = Get-Agent1cLifecycleOperationStatus -WorktreePath $Root
    if ($null -eq $operation) { return $null }
    $record = $operation.record
    $result = [ordered]@{
        root = $Root; action = [string]$record['action']; branch = [string]$record['branch']; status = $operation.status
        operationId = [string]$record['operationId']; startedAt = [string]$record['startedAt']; updatedAt = [string]$record['updatedAt']; finishedAt = [string]$record['finishedAt']
        phase = [string]$record['phase']; detail = [string]$record['detail']; error = [string]$record['errorMessage']; requiredAction = ''; report = ''; resultPath = ''
    }
    # An operation in the queue for its base gives the folder lock away meanwhile.
    if ($result.status -ceq 'waiting-execution') { $result.status = $(if (Test-Agent1cProcessAlive -ProcessId ([int]$record['pid'])) { 'running' } else { 'orphaned' }) }
    if ($result.status -ceq 'running') { return $result }
    # The run of the same helper process keeps what it told the user.
    foreach ($directory in @(Get-ChildItem -LiteralPath (Join-Path $Root '.agent-1c/runs') -Directory -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc -Descending | Select-Object -First 12)) {
        $path = Join-Path $directory.FullName 'status.json'
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try { $run = Read-Utf8Text -Path $path | ConvertFrom-Json } catch { continue }
        # A check or a result of several parts is one command: its parts hold the
        # lock and leave the record, and the command itself reports the outcome.
        $finished = [string](Get-StateValue $run 'finishedAt' '')
        $whole = [string](Get-StateValue $run 'action' '') -cin @('check-dev-branch', 'export-dev-branch-result', 'check-components', 'export-component-result') -and
            $finished -and $result.finishedAt -and [DateTimeOffset]::Parse($finished) -ge [DateTimeOffset]::Parse($result.finishedAt)
        if ($whole) {
            $result.action = [string]$run.action; $result.status = [string]$run.status; $result.startedAt = [string](Get-StateValue $run 'startedAt' $result.startedAt)
            $result.updatedAt = $finished; $result.finishedAt = $finished; $result.error = [string](Get-StateValue $run 'errorMessage' '')
        } elseif ([string](Get-StateValue $run 'action' '') -cne $result.action -or [int](Get-StateValue $run 'pid' 0) -ne [int]$record['pid']) { continue }
        $result.requiredAction = [string](Get-StateValue $run 'requiredAction' '')
        $result.report = [string](Get-StateValue $run 'userReport' '')
        $result.resultPath = [string](Get-StateValue $run 'resultPath' '')
        if (-not $result.resultPath) { $result.resultPath = [string](Get-StateValue $run 'resultManifestPath' '') }
        break
    }
    return $result
}

function Get-ItlWorkingFolderStatus {
    # A development branch or the working base of a project without branches.
    param([Parameter(Mandatory)][object]$State)

    $base = [string](Get-StateValue $State 'devBranchInfoBasePath' '')
    $baseKind = [string](Get-StateValue $State 'infoBaseKind' 'file')
    $file = $(if ($base -and $baseKind -ceq 'file') { Join-Path (Resolve-InfoBasePath $base) '1Cv8.1CD' })
    $isBase = Test-ItlBaseWorkplace -State $State
    $root = [string](Get-StateValue $State 'worktreePath' $State.stateProjectRoot)
    $branch = [string](Get-StateValue $State 'devBranch' '')
    $behind = 0
    if (-not $isBase) {
        # A reset copies the files of master without its commits: those are in the
        # branch already and are not news.
        $range = @("$branch..$(Get-MasterBranch)")
        $copied = [string](Get-StateValue $State 'resetMasterCommit' '')
        if ([string](Get-StateValue $State 'resetStatus' '') -ceq 'complete' -and (Test-GitCommitExists $copied)) { $range += "^$copied" }
        try { $behind = [int](Get-GitOutputAt -Root $script:ProjectRoot -Arguments (@('rev-list', '--count') + $range)).Trim() }
        catch { Write-Verbose "Branch distance is unavailable: $($_.Exception.Message)" }
    }
    return [ordered]@{
        name = [string](Get-StateValue $State 'devBranchName' ''); kind = [string](Get-DevBranchKind -State $State); branch = $branch; root = $root
        extension = [string](Get-StateValue $State 'extensionName' ''); direct = [bool](Test-ItlDirectBaseWorkplace -State $State)
        base = $base; baseKind = $baseKind; sizeBytes = $(if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) { (Get-Item -LiteralPath $file).Length } else { 0 })
        initialization = Get-DevBranchInitializationStatus -State $State; createdAt = [string](Get-StateValue $State 'createdAt' '')
        behind = $behind; resultPath = [string](Get-StateValue $State 'lastResultPath' '')
        # Changes whenever a check, a load or a commit could have changed the answer.
        revision = "$(if (Test-Path -LiteralPath $root -PathType Container) { try { (Get-GitOutputAt -Root $root -Arguments @('rev-parse', 'HEAD')).Trim() } catch { '' } })|$((Get-Item -LiteralPath $State.statePath).LastWriteTimeUtc.Ticks)"
    }
}

function Get-ItlProjectStatus {
    param([switch]$SkipVerification)

    $states = @(foreach ($file in @(Get-DevBranchStateFiles)) {
        try { $state = Read-DevBranchStateFile -Path $file.FullName } catch { continue }
        if (-not (Get-StateValue $state 'closedAt') -and -not (Test-ItlBaseWorkplace -State $state)) { $state }
    })
    $workplace = Read-ItlBaseWorkplace
    $base = $null
    if ($null -ne $workplace) { $base = Get-ItlWorkingFolderStatus -State $workplace }
    $package = Get-DependencyLockEntry -Name 'workflowPackage'
    $branches = @($states | ForEach-Object { Get-ItlWorkingFolderStatus -State $_ } | Sort-Object { $_.createdAt }, { $_.name })
    $verification = $null
    if (-not $SkipVerification) {
        $current = $(if ((Get-CurrentBranch) -like 'itldev/*') { Read-DevBranchState -Name '' } else { $workplace })
        if ($null -ne $current) {
            $checked = Get-VerificationState -State $current
            $verification = [ordered]@{ status = [string]$checked.effectiveStatus; passed = [bool]$checked.isFreshPassed; verifiedAt = [string]$checked.verifiedAt; reason = [string]$checked.reason; reportPath = [string]$checked.reportPath }
        }
    }
    return [ordered]@{
        schemaVersion = 1; projectRoot = $script:ProjectRoot; name = Split-Path -Leaf $script:ProjectRoot; sourceMode = Get-ItlConfigurationSourceMode
        workflow = [ordered]@{ commit = [string](Get-ConfigValueFromObject $package 'commit' ''); ref = [string](Get-ConfigValueFromObject $package 'ref' ''); updatedAt = [string](Get-ConfigValueFromObject $package 'updatedAt' '') }
        workplace = $base; branches = $branches; verification = $verification
        operations = @(@($script:ProjectRoot) + @($branches | ForEach-Object { $_.root }) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | ForEach-Object { Get-ItlOperationSummary -Root $_ } | Where-Object { $null -ne $_ })
    }
}

function Get-ItlWorkflowVersions {
    # Published versions come from the package mirror that update-workflow uses.
    # Without a network the mirror still answers with what it saw last.
    $entry = Get-DependencyLockEntry -Name 'workflowPackage'
    $installed = [string](Get-ConfigValueFromObject $entry 'commit' '')
    $result = [ordered]@{
        installed = [ordered]@{ commit = $installed; channel = [string](Get-ConfigValueFromObject $entry 'ref' ''); date = '' }
        fixed = @('ITL_WORKFLOW_SOURCE_PATH', 'ITL_WORKFLOW_REF' | Where-Object { Get-EnvValue -Name $_ }); channels = [ordered]@{}; checkedAt = ''; offline = $false; message = ''
    }
    $repo = Get-WorkflowPackageRepo
    try {
        $mirror = Get-WorkflowPackageMirror -Repo $repo
        try { Update-WorkflowPackageMirror -Mirror $mirror -Repo $repo } catch { $result.offline = $true; $result.message = $_.Exception.Message }
        $seen = @('FETCH_HEAD', 'HEAD' | ForEach-Object { Join-Path $mirror $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
        if ($seen.Count) { $result.checkedAt = (Get-Item -LiteralPath $seen[0]).LastWriteTime.ToString('o') }
    } catch {
        $result.offline = $true
        $result.message = $_.Exception.Message
        return $result
    }
    $git = { param([string[]]$Arguments) try { (Get-GitOutputAt -Root $mirror -Arguments $Arguments).Trim() } catch { '' } }
    if ($installed) { $result.installed.date = & $git @('log', '-1', '--format=%cI', $installed) }
    foreach ($channel in @('master', 'develop')) {
        $commit = & $git @('rev-parse', '--verify', '--quiet', "refs/heads/$channel")
        if (-not $commit) { continue }
        $counts = @((& $git @('rev-list', '--left-right', '--count', "$installed...$commit")) -split '\s+')
        $result.channels[$channel] = [ordered]@{
            commit = $commit; date = & $git @('log', '-1', '--format=%cI', $commit)
            relation = $(if ($commit -ceq $installed) { 'same' } elseif ($counts.Count -ne 2) { 'unknown' } elseif ($counts[0] -ceq '0') { 'newer' } elseif ($counts[1] -ceq '0') { 'older' } else { 'different' })
            missing = @(Get-ItlWorkflowPackageProjectGaps -Descriptor (& $git @('show', "${commit}:.agents/skills/1c-workflow/assets/product-project-compatibility.json")))
        }
    }
    return $result
}
