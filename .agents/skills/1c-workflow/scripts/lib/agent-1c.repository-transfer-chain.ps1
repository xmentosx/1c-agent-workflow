# A chain of transfers: a branch may be prepared on the approved, not yet committed
# result of the branch ahead of it (openspec shorten-repository-transfer-queue).
# Git keeps the base as a commit over master that differs only by the configuration
# of the predecessor. The branch state names it in refreshChain, the transfer record
# in predecessor; the predecessor's own record stays the only source of its progress.

$script:RepositoryTransferChainCandidate = $null
$script:RepositoryTransferChainAdmitted = $false

function Test-RepositoryTransferSameSources {
    # The dump cursor differs between infobases and describes no configuration.
    param([string]$From, [string]$To)
    $export = ([string](Get-ExportPath)).Replace('\', '/').TrimEnd('/')
    return (Test-RepositoryTransferGit diff --quiet --no-ext-diff $From $To -- $export ":(exclude)$export/ConfigDumpInfo.xml")
}

function Get-RepositoryTransferChain {
    # The unpublished base under the current HEAD, or $null for an ordinary branch.
    # A later refresh, reset or fork ends the chain by the Git history itself.
    param([object]$State)
    $chain = Get-StateValue -State $State -Name 'refreshChain' -Default $null
    if ($null -eq $chain) { return $null }
    $base = Get-RepositoryTransferGitLine merge-base "refs/heads/$(Get-MasterBranch)" HEAD
    if (-not $base) { return $null }
    # An abandoned refresh leaves the chain it replaced in force.
    foreach ($candidate in @($chain, (Get-RepositoryTransferValue -Record $chain -Name 'previous'))) {
        $commit = [string](Get-RepositoryTransferValue -Record $candidate -Name 'commit' -Default '')
        if ($commit -and (Test-RepositoryTransferGit merge-base --is-ancestor $commit HEAD) -and
            (Test-RepositoryTransferGit merge-base --is-ancestor $base $commit) -and
            -not (Test-RepositoryTransferGit merge-base --is-ancestor $commit $base)) { return $candidate }
    }
    return $null
}

function Test-RepositoryTransferChainMatch {
    param([object]$Chain, [object]$Record)
    foreach ($name in @('head', 'cfSha256')) {
        $value = [string](Get-RepositoryTransferValue -Record $Record -Name $name -Default '')
        if (-not $value -or $value -cne [string](Get-RepositoryTransferValue -Record $Chain -Name $name -Default '')) { return $false }
    }
    return $true
}

function Get-RepositoryTransferPredecessor {
    # pending: the same result still waits or is being committed; delivered: it became
    # a repository version; dropped: it will not be committed as it is; unknown: its
    # branch is closed or has moved on, so only the repository itself can answer.
    param([object]$Chain, [object[]]$Peers = @(Get-RepositoryTransferPeers -OwnOnly))
    $root = Get-RepositoryTransferComparablePath ([string](Get-RepositoryTransferValue -Record $Chain -Name 'worktreePath' -Default ''))
    $peer = @($Peers | Where-Object { (Get-RepositoryTransferComparablePath $_.root) -ceq $root }) | Select-Object -First 1
    $record = $(if ($null -ne $peer) { $peer.record })
    $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default '')
    $status = 'unknown'
    if (Test-RepositoryTransferChainMatch -Chain $Chain -Record $record) {
        $status = if (Get-RepositoryTransferValue -Record $record -Name 'committedVersion') { 'delivered' }
            elseif ($stage -in @('approved', 'applying', 'applied', 'smoke-passed', 'smoke-skipped', 'smoke-unavailable', 'committing')) { 'pending' }
            else { 'dropped' }
    }
    return [pscustomobject]@{ status = $status; stage = $stage; peer = $peer; record = $record }
}

function Test-RepositoryTransferChainBase {
    # The next branch may rest on this result when it is complete by itself and its
    # own base is the current master or a predecessor that is still ahead of it.
    param([object]$Record, [object[]]$Peers, [string]$Master, [int]$Depth = 0)
    if ($Depth -gt 20 -or [string](Get-RepositoryTransferValue -Record $Record -Name 'stage' -Default '') -notin
        @('approved', 'applying', 'applied', 'smoke-passed', 'committing')) { return $false }
    if ((Get-RepositoryTransferValue -Record $Record -Name 'asIs' -Default $false) -or (Get-RepositoryTransferValue -Record $Record -Name 'extensionName')) { return $false }
    if (@(Get-RepositoryTransferValue -Record $Record -Name 'excludedDifferences' -Default @()).Count) { return $false }
    $base = [string](Get-RepositoryTransferValue -Record $Record -Name 'baseCommit' -Default '')
    $head = [string](Get-RepositoryTransferValue -Record $Record -Name 'head' -Default '')
    if (-not $base -or -not $head -or -not (Test-RepositoryTransferGit cat-file -e "$head^{commit}")) { return $false }
    if (Test-RepositoryTransferSameSources -From $base -To $Master) { return $true }
    $chain = Get-RepositoryTransferValue -Record $Record -Name 'predecessor'
    if ($null -eq $chain) { return $false }
    $before = Get-RepositoryTransferPredecessor -Chain $chain -Peers $Peers
    return $before.status -ceq 'pending' -and (Test-RepositoryTransferChainBase -Record $before.record -Peers $Peers -Master $Master -Depth ($Depth + 1))
}

function Get-RepositoryTransferChainCandidate {
    # The last approved branch ahead of this one. Decided once for a command, before
    # its admission: with a candidate the refresh does not need the connected infobase.
    param([object]$State)
    if (-not $RefreshFromTransferQueue) { return $null }
    if ($null -ne $script:RepositoryTransferChainCandidate) { return $script:RepositoryTransferChainCandidate }
    if ((Get-DevBranchKind -State $State) -cne 'configuration' -or -not (Get-SourceUsesRepository)) { return $null }
    if (Test-RepositoryTransferHoldsSource (Get-RepositoryTransferRecord -State $State)) { return $null }
    $master = Get-RepositoryTransferGitLine rev-parse --verify "refs/heads/$(Get-MasterBranch)^{commit}"
    $peers = @(Get-RepositoryTransferPeers -OwnOnly | Where-Object { -not $_.isSelf -and $null -ne $_.record })
    $ordered = @($peers | Where-Object { Get-RepositoryTransferValue -Record $_.record -Name 'approvedAt' } |
        Sort-Object { ([datetimeoffset]::Parse([string]$_.record.approvedAt)).UtcTicks } -Descending)
    $script:RepositoryTransferChainCandidate = @($ordered | Where-Object { Test-RepositoryTransferChainBase -Record $_.record -Peers $peers -Master $master }) | Select-Object -First 1
    return $script:RepositoryTransferChainCandidate
}

function New-RepositoryTransferBaseCommit {
    # Fixed author and time make a repeated command return the same commit.
    param([string]$Tree, [string[]]$Parents, [string]$DateFrom, [string]$Message)
    $values = @{ GIT_AUTHOR_NAME = 'ITL'; GIT_AUTHOR_EMAIL = 'itl@localhost'; GIT_COMMITTER_NAME = 'ITL'; GIT_COMMITTER_EMAIL = 'itl@localhost' }
    $values.GIT_AUTHOR_DATE = $values.GIT_COMMITTER_DATE = ([string](Get-GitOutput @('log', '-1', '--format=%cI', $DateFrom))).Trim()
    $previous = @{}
    try {
        foreach ($name in $values.Keys) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process'); [Environment]::SetEnvironmentVariable($name, $values[$name], 'Process') }
        return ([string](Get-GitOutput (@('commit-tree', $Tree) + @($Parents | ForEach-Object { '-p'; $_ }) + @('-m', $Message)))).Trim()
    } finally { foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') } }
}

function New-RepositoryTransferExpectedMaster {
    # master as it will be after the predecessor: only its configuration is taken, so
    # its tests, plans and service files never enter another branch.
    param([string]$MasterCommit, [string]$Head)
    $export = ([string](Get-ExportPath)).Replace('\', '/').TrimEnd('/')
    $index = Join-Path (Get-Agent1cTempRoot) ('expected-master-' + [guid]::NewGuid().ToString('N'))
    $previous = [Environment]::GetEnvironmentVariable('GIT_INDEX_FILE', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('GIT_INDEX_FILE', $index, 'Process')
        Get-GitOutput @('read-tree', $MasterCommit) | Out-Null
        Get-GitOutput @('rm', '-r', '-f', '-q', '--cached', '--ignore-unmatch', '--', $export) | Out-Null
        Get-GitOutput @('read-tree', "--prefix=$export/", "${Head}:$export") | Out-Null
        Get-GitOutput @('rm', '-f', '-q', '--cached', '--ignore-unmatch', '--', "$export/ConfigDumpInfo.xml") | Out-Null
        $cursor = [string](Get-GitOutput @('ls-tree', $MasterCommit, '--', "$export/ConfigDumpInfo.xml"))
        if ($cursor -match '^(\d{6}) blob ([a-f0-9]{40,64})') {
            Get-GitOutput @('update-index', '--add', '--cacheinfo', "$($Matches[1]),$($Matches[2]),$export/ConfigDumpInfo.xml") | Out-Null
        }
        $tree = ([string](Get-GitOutput @('write-tree'))).Trim()
    } finally {
        [Environment]::SetEnvironmentVariable('GIT_INDEX_FILE', $previous, 'Process')
        foreach ($path in @($index, "$index.lock")) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force } }
    }
    return (New-RepositoryTransferBaseCommit -Tree $tree -Parents @($MasterCommit) -DateFrom $Head -Message $script:RepositoryTransferExpectedMasterSubject)
}

function New-RepositoryTransferChain {
    param([object]$Peer, [string]$MasterCommit)
    $record = $Peer.record
    $earlier = Get-RepositoryTransferValue -Record $record -Name 'predecessor'
    return [ordered]@{
        commit = (New-RepositoryTransferExpectedMaster -MasterCommit $MasterCommit -Head ([string]$record.head)); masterCommit = $MasterCommit
        branch = $Peer.branch; worktreePath = $Peer.root; approvedAt = [string]$record.approvedAt
        head = [string]$record.head; cfPath = [string]$record.cfPath; cfSha256 = [string]$record.cfSha256
        # The repository version under the whole chain: everything newer is checked against this branch.
        baseVersion = [int](Get-RepositoryTransferValue -Record $earlier -Name 'baseVersion' -Default $record.baseVersion)
        objects = @($record.objects); fullObjects = @($record.fullObjects); commitFullObjects = @($record.commitFullObjects)
        rootRequired = [bool]$record.rootRequired; reviewId = [string]$record.reviewId
    }
}

$script:RepositoryTransferRefreshTargetSubject = 'ITL refresh target over an unpublished base'
$script:RepositoryTransferExpectedMasterSubject = 'ITL expected master after an approved transfer'

function Get-RepositoryTransferChainCommit {
    # The base of a chained branch: its configuration is not the branch's own work.
    try { $chain = Get-RepositoryTransferChain -State (Read-DevBranchState -Name $DevBranchName) } catch { return '' }
    return [string](Get-RepositoryTransferValue -Record $chain -Name 'commit' -Default '')
}

function Get-RepositoryTransferRefreshTarget {
    # Names the unpublished base of this branch as an ancestor of the new one. Git then
    # merges against what the branch really contains: a delivered predecessor adds no
    # conflicts, and the changes of a dropped one leave the branch. While nothing has
    # changed under the chain, the branch keeps its base.
    param([object]$State, [string]$TargetCommit)
    $chain = Get-RepositoryTransferChain -State $State
    if ($null -eq $chain -or (Test-RepositoryTransferGit merge-base --is-ancestor ([string]$chain.commit) $TargetCommit)) { return $TargetCommit }
    if ((Test-RepositoryTransferGit merge-base --is-ancestor $TargetCommit ([string]$chain.commit)) -and
        (Get-RepositoryTransferPredecessor -Chain $chain).status -cne 'dropped') { return [string]$chain.commit }
    $tree = ([string](Get-GitOutput @('rev-parse', '--verify', "$TargetCommit^{tree}"))).Trim()
    return (New-RepositoryTransferBaseCommit -Tree $tree -Parents @($TargetCommit, [string]$chain.commit) -DateFrom $TargetCommit -Message $script:RepositoryTransferRefreshTargetSubject)
}

function Get-RepositoryTransferRefreshSource {
    # The base that a refresh target stands for, or with -Master the master under it.
    param([string]$TargetCommit, [switch]$Master)
    $subjects = @($script:RepositoryTransferRefreshTargetSubject) + @(if ($Master) { $script:RepositoryTransferExpectedMasterSubject })
    if ((Get-RepositoryTransferGitLine log -1 --format=%s $TargetCommit) -cnotin $subjects) { return $TargetCommit }
    return (Get-RepositoryTransferGitLine rev-parse --verify "$TargetCommit^1")
}

function Test-RepositoryTransferChainAdmission {
    # A refresh onto the queue and the review of a chained result work in the branch
    # infobase, so they take neither a turn nor the lock of the main worktree.
    param([string]$RequestedAction, [object]$State)
    $script:RepositoryTransferChainAdmitted = $false
    if ($RequestedAction -eq 'refresh-dev-branch') {
        $script:RepositoryTransferChainAdmitted = $null -ne (Get-RepositoryTransferChainCandidate -State $State)
    } elseif ($RequestedAction -eq 'repository-transfer' -and (Get-RepositoryTransferRequestedStep) -eq 'prepare' -and
        -not (Test-RepositoryTransferHoldsSource (Get-RepositoryTransferRecord -State $State))) {
        $chain = Get-RepositoryTransferChain -State $State
        $script:RepositoryTransferChainAdmitted = $null -ne $chain -and (Get-RepositoryTransferPredecessor -Chain $chain).status -ceq 'pending'
    }
    return $script:RepositoryTransferChainAdmitted
}

function Set-RepositoryTransferChainOrder {
    # A kept approval may be older than the one it now depends on.
    param([Collections.IDictionary]$Record)
    $chain = Get-RepositoryTransferValue -Record $Record -Name 'predecessor'
    $after = [string](Get-RepositoryTransferValue -Record $chain -Name 'approvedAt' -Default '')
    if (-not $after -or -not $Record['approvedAt']) { return }
    $earliest = [datetimeoffset]::Parse($after).AddMilliseconds(1)
    if ([datetimeoffset]::Parse([string]$Record['approvedAt']) -lt $earliest) { $Record['approvedAt'] = $earliest.ToString('o') }
}

function Get-RepositoryTransferChainBlock {
    # The turn of a branch comes after the version of its predecessor exists.
    param([object]$Record, [object[]]$Peers)
    $chain = Get-RepositoryTransferValue -Record $Record -Name 'predecessor'
    if ($null -eq $chain -or (Get-RepositoryTransferValue -Record $chain -Name 'confirmedAt')) { return $null }
    $before = Get-RepositoryTransferPredecessor -Chain $chain -Peers $Peers
    if ($before.status -cne 'pending') { return $null }
    $updated = [string](Get-RepositoryTransferValue -Record $before.record -Name 'updatedAt' -Default '')
    if ($before.stage -ceq 'approved' -and $updated -and -not $before.peer.live -and
        ([datetimeoffset]::Now - [datetimeoffset]::Parse($updated)).TotalSeconds -ge (Get-RepositoryTransferQueueLimits).stalledSeconds) {
        Set-RunFailureContext -Category 'execution-conflict' -RequiredAction "Продолжите перенос ветки '$($before.peer.branch)' в каталоге '$($before.peer.root)' (repository-transfer -RepositoryTransferStep apply) и повторите команду здесь. Если та ветка помещаться не будет, отмените её перенос (cancel) и обновите эту ветку: refresh-dev-branch -RefreshFromTransferQueue, проверки, экспорт, prepare."
        throw "REPOSITORY_TRANSFER_TURN_STALLED: this result rests on the transfer of '$($before.peer.branch)', which has been approved without activity since $updated."
    }
    return [pscustomobject]@{ worktreePath = $before.peer.root; message = "this result rests on the transfer of '$($before.peer.branch)' at stage '$($before.stage)'" }
}

function Stop-RepositoryTransferChangedPredecessor {
    # The connected infobase holds nothing of this transfer yet. The kept approval
    # returns after the refresh when the branch's own changes stay the same.
    param([object]$State, [Collections.IDictionary]$Record, [string]$Reason)
    $branch = [string]$Record['predecessor'].branch
    $Record['lastError'] = "результат ветки $branch, на котором собран этот CF, не подтверждён в хранилище: $Reason"
    Set-RepositoryTransferStage -State $State -Record $Record -Stage 'deferred'
    Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Обновите ветку: refresh-dev-branch -RefreshFromTransferQueue. Затем проверки, экспорт и prepare; неизменившиеся проверки и одобрение сохранятся.'
    throw "REPOSITORY_TRANSFER_PREDECESSOR_CHANGED: the result of '$branch' under this CF is not confirmed in the repository: $Reason"
}

function Confirm-RepositoryTransferPredecessor {
    # Runs in the turn of this branch, before its first change of the connected
    # infobase. Afterwards the record is an ordinary one: its base version contains
    # the predecessor, and every other newer version is proved not to touch the scope.
    param([object]$State, [Collections.IDictionary]$Record, [string]$WorkRoot)
    $chain = ConvertTo-RepositoryTransferHashtable -Value $Record['predecessor']
    $before = Get-RepositoryTransferPredecessor -Chain $chain
    if ($before.status -ceq 'pending') { throw "REPOSITORY_TRANSFER_PREDECESSOR_PENDING: repeat apply after the transfer of '$($chain.branch)' is finished." }
    if ($before.status -ceq 'dropped') { Stop-RepositoryTransferChangedPredecessor -State $State -Record $Record -Reason "этап $($before.stage)" }
    $first = [int]$chain.baseVersion
    $latest = Get-RepositoryTransferLatestVersion -Hint $first -WorkRoot $WorkRoot
    $version = 0
    if ($before.status -ceq 'delivered') {
        $version = [int]$before.record.committedVersion
        $versions = @(@(Get-RepositoryTransferValue -Record (Get-RepositoryTransferValue -Record $before.record -Name 'predecessor') -Name 'versions' -Default @()) + $version)
        if ($version -le $latest -and (Test-RepositoryTransferHistoryDisjoint -Scope $Record -Before $first -After $latest -WorkRoot $WorkRoot -Except $versions)) {
            Write-Host "Repository version $version holds the predecessor; the other versions after $first do not touch the reviewed scope."
            $chain['versions'] = $versions
            $Record['sourceVersion'] = [Math]::Max($version, (Get-RepositoryTransferSourceVersion $before.record))
        } else { $version = 0 }
    }
    if (-not $version) {
        # The history did not answer: compare the reviewed base with the repository itself.
        $baseline = Assert-RepositoryTransferReviewBaseline -Record $Record -WorkRoot $WorkRoot
        $difference = Invoke-RepositoryTransferCompare -FirstVersion $latest -SecondFile $baseline -ReportPath (Join-Path $WorkRoot "predecessor-vs-$latest.txt")
        $touched = @(foreach ($scope in @($Record, $chain)) { Get-RepositoryTransferTouchedNames -Changes $difference.changes -Scope $scope }) | Sort-Object -Unique
        if (@($touched).Count) { Stop-RepositoryTransferChangedPredecessor -State $State -Record $Record -Reason "$(@($touched) -join ', '); отчёт: $($difference.path)" }
        $version = $latest
        $Record['sourceVersion'] = $latest
    }
    $chain['confirmedAt'] = (Get-Date).ToString('o')
    $chain['version'] = $version
    $Record['predecessor'] = $chain
    $Record['baseVersion'] = $version
    Save-RepositoryTransferRecord -State $State -Record $Record
}

function Lock-RepositoryTransferChainObjects {
    # The commit of the predecessor released the objects that both branches change.
    param([Collections.IDictionary]$Record, [string]$WorkRoot)
    $list = Write-RepositoryTransferObjectList -Objects @($Record['objects']) -FullObjects @($Record['commitFullObjects']) -IncludeRoot $false -Path (Join-Path $WorkRoot 'chain-locks.xml')
    try { Invoke-ConfigRepositoryObjectOperation -Operation '/ConfigurationRepositoryLock' -ObjectListPath $list }
    catch {
        $conflict = Get-ConfigRepositoryLockConflictSummary -LogPath ([string]$script:LastLogPath)
        if (-not $conflict) { throw }
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Согласуйте освобождение перечисленных объектов с их владельцами и повторите apply. Подключённая ИБ не изменена.'
        throw $conflict
    }
}
