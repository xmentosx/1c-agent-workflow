# Turn order for transfers into the configuration repository through one connected
# source infobase (openspec queue-repository-transfers). The branch transfer records
# remain the only durable state: a transfer owns the source infobase from its load
# until master is updated or the infobase is returned. Waiting reuses the lifecycle
# lock wait, so nothing is held while a branch waits for its turn.

function Get-RepositoryTransferQueueLimits {
    $lifecycle = Get-Agent1cLockWaitTimeoutSeconds
    return [pscustomobject]@{
        # An explicit zero keeps its meaning: admission without waiting.
        turnSeconds = $(if ($lifecycle -eq 0) { 0 } else { [Math]::Max(10800, $lifecycle) })
        stalledSeconds = 3600
        pollSeconds = 5
    }
}

function Get-RepositoryTransferRequestedStep {
    $variable = Get-Variable -Name RepositoryTransferStep -ErrorAction SilentlyContinue
    if ($null -eq $variable) { return '' }
    return [string]$variable.Value
}

function Test-RepositoryTransferNeedsSourceTurn {
    # Actions that read or change the connected infobase as a whole. The steps of a
    # transfer that already owns the infobase never wait for a turn.
    param([string]$RequestedAction)
    if ($RequestedAction -in @('refresh-dev-branch', 'refresh-all-dev-branches', 'sync-master')) { return $true }
    return $RequestedAction -eq 'repository-transfer' -and (Get-RepositoryTransferRequestedStep) -in @('prepare', 'apply')
}

function Test-RepositoryTransferTurnRequired {
    # Selects the base of the command: an extension waits for the working base of its
    # component, every other action for the project source. An incomplete setup is
    # reported by the action itself before its first 1C launch.
    param([string]$RequestedAction)
    if (-not (Test-RepositoryTransferNeedsSourceTurn -RequestedAction $RequestedAction)) { return $false }
    if ($RequestedAction -eq 'repository-transfer') {
        try { if (Select-RepositoryTransferTarget -State (Read-DevBranchState -Name $DevBranchName)) { return $true } }
        catch { return $false }
    }
    return [bool](Get-SourceUsesRepository)
}

function Test-RepositoryTransferHoldsSource {
    param([object]$Record)
    $stage = [string](Get-RepositoryTransferValue -Record $Record -Name 'stage' -Default '')
    if ($stage -in @('applying', 'applied', 'smoke-passed', 'smoke-skipped', 'smoke-failed', 'smoke-unavailable', 'committing', 'committed', 'releasing')) { return $true }
    # A second attempt is reviewed while the first applied CF is still in the infobase.
    return $stage -in @('prepared', 'approved', 'returned') -and $null -ne (Get-RepositoryTransferValue -Record $Record -Name 'applied' -Default $null)
}

function Get-RepositoryTransferComparablePath {
    param([string]$Path)
    return $Path.Trim().Replace('/', '\').TrimEnd('\').ToLowerInvariant()
}

function Get-RepositoryTransferSourceKey {
    # An unconfigured source is reported by the action itself, not by its admission.
    try { return (Get-RepositoryTransferComparablePath ([string](Get-RepositoryTransferInfoBase).path)) } catch { return '' }
}

function Get-RepositoryTransferPeers {
    # One entry per worktree: its own transfer record and its live lifecycle operation.
    $source = Get-RepositoryTransferSourceKey
    $self = Get-RepositoryTransferComparablePath (Resolve-Agent1cFullPath -Path $script:ProjectRoot)
    foreach ($worktree in @(Get-GitWorktrees)) {
        if (-not $worktree.path) { continue }
        $root = [IO.Path]::GetFullPath([string]$worktree.path)
        $states = Join-Path $root '.agent-1c\dev-branches'
        $record = $null
        $branch = ''
        $elsewhere = $false
        foreach ($file in @(Get-ChildItem -LiteralPath $states -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            try { $state = Read-DevBranchStateFile -Path $file.FullName }
            catch {
                Write-Warning "REPOSITORY_TRANSFER_PEER_UNREADABLE: '$($file.FullName)' was not checked. $($_.Exception.Message)"
                continue
            }
            # A copied state describes another worktree; only its owner is current.
            $owner = [string](Get-StateValue -State $state -Name 'worktreePath' -Default $root)
            if ((Get-RepositoryTransferComparablePath $owner) -cne (Get-RepositoryTransferComparablePath $root)) { continue }
            if (Get-StateValue -State $state -Name 'closedAt' -Default '') { continue }
            $candidate = Get-RepositoryTransferRecord -State $state
            if ($null -eq $candidate) { continue }
            $target = [string](Get-RepositoryTransferValue -Record $candidate -Name 'sourceInfoBasePath' -Default '')
            if ($target -and $source -and (Get-RepositoryTransferComparablePath $target) -cne $source) { $elsewhere = $true; continue }
            $record = $candidate
            $branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default $file.BaseName)
        }
        $operation = Read-Agent1cLifecycleOperationRecord -Path (Get-Agent1cLifecycleOperationStatePath -WorktreePath $root)
        [pscustomobject]@{
            root = $root
            isSelf = ((Get-RepositoryTransferComparablePath $root) -ceq $self)
            branch = $branch
            record = $record
            elsewhere = ($elsewhere -and $null -eq $record)
            operation = $operation
            live = (Test-RepositoryTransferOperationLive -Operation $operation)
        }
    }
}

function Test-RepositoryTransferOperationLive {
    param([object]$Operation)
    if ($null -eq $Operation -or -not $Operation.Contains('pid') -or [string]$Operation['status'] -notin @('running', 'waiting-execution')) { return $false }
    $process = Get-Process -Id ([int]$Operation['pid']) -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $false }
    # A reused PID belongs to a process that started after the recorded operation.
    try { return $process.StartTime -le ([datetimeoffset]::Parse([string]$Operation['startedAt'])).LocalDateTime.AddSeconds(5) }
    catch { return $true }
}

function Get-RepositoryTransferTicketRoot {
    return (Join-Path (Get-MainWorktreePath) '.agent-1c\locks\repository-transfer-queue')
}

function Open-RepositoryTransferTicket {
    # The place in the queue is the approval time. Windows deletes the ticket when
    # its process ends in any way, so an abandoned branch never blocks the others.
    param([string]$RequestedAction)
    if ($RequestedAction -ne 'repository-transfer' -or (Get-RepositoryTransferRequestedStep) -ne 'apply') { return $null }
    $state = Read-DevBranchState -Name $DevBranchName
    $record = Get-RepositoryTransferRecord -State $state
    if ([string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default '') -ne 'approved' -or (Test-RepositoryTransferHoldsSource $record)) { return $null }
    $root = Get-RepositoryTransferTicketRoot
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    $id = [guid]::NewGuid().ToString('N')
    $approvedAt = [string](Get-RepositoryTransferValue -Record $record -Name 'approvedAt' -Default ([string](Get-RepositoryTransferValue -Record $record -Name 'updatedAt' -Default (Get-Date).ToString('o'))))
    $ticket = [ordered]@{
        id = $id; branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default ''); worktreePath = $script:ProjectRoot
        sourceInfoBasePath = (Get-RepositoryTransferInfoBase).path; approvedAt = $approvedAt; waitingSince = (Get-Date).ToString('o'); pid = $PID
    }
    $stream = [IO.FileStream]::new((Join-Path $root "$id.json"), [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite,
        ([IO.FileShare]::Read -bor [IO.FileShare]::Delete), 4096, [IO.FileOptions]::DeleteOnClose)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($ticket | ConvertTo-Json))
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
    return [pscustomobject]@{ id = $id; approvedAt = $approvedAt; stream = $stream }
}

function Get-RepositoryTransferTickets {
    # Ordered by approval; the id only makes equal times deterministic.
    $source = Get-RepositoryTransferSourceKey
    $tickets = @(foreach ($file in @(Get-ChildItem -LiteralPath (Get-RepositoryTransferTicketRoot) -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $stream = $null
        try {
            $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            $ticket = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false)).ReadToEnd() | ConvertFrom-Json
        } catch {
            # The owner closed its ticket between the listing and this read.
            continue
        } finally { if ($null -ne $stream) { $stream.Dispose() } }
        if ($null -eq $ticket -or (Get-RepositoryTransferComparablePath ([string]$ticket.sourceInfoBasePath)) -cne $source) { continue }
        $ticket | Add-Member -NotePropertyName order -NotePropertyValue ([datetimeoffset]::Parse([string]$ticket.approvedAt).UtcTicks) -PassThru
    })
    return @($tickets | Sort-Object order, id)
}

function Get-RepositoryTransferStalledContinuation {
    param([string]$Stage)
    switch ($Stage) {
        'committing' { return 'commit' }
        'committed' { return 'update-master' }
        default { return 'release -RepositoryTransferStalled' }
    }
}

function Get-RepositoryTransferTurnBlock {
    # Evaluated while the caller holds the lifecycle locks; returns $null when the
    # connected infobase is free for the requested action.
    param([string]$RequestedAction, [object]$Ticket)
    $isExtension = Test-RepositoryTransferExtensionTarget
    if (-not $isExtension -and -not (Get-SourceUsesRepository)) { return $null }
    # Refreshes read the project source; an extension may work in another base.
    $ownBase = $isExtension -and (Get-RepositoryTransferSourceKey) -cne (Get-RepositoryTransferComparablePath ([string](Get-SourceInfoBasePath)))
    $peers = @(Get-RepositoryTransferPeers)
    if (@($peers | Where-Object { $_.isSelf -and (Test-RepositoryTransferHoldsSource $_.record) }).Count) { return $null }
    foreach ($peer in @($peers | Where-Object { -not $_.isSelf })) {
        # A native phase drops the lifecycle locks while its operation continues.
        if ($peer.live -and [string]$peer.operation['status'] -eq 'waiting-execution' -and
            (([string]$peer.operation['action'] -eq 'repository-transfer' -and -not $peer.elsewhere) -or
            (-not $ownBase -and [string]$peer.operation['action'] -in @('refresh-dev-branch', 'refresh-all-dev-branches', 'sync-master')))) {
            return [pscustomobject]@{ worktreePath = $peer.root; message = "the source infobase is used by '$($peer.operation['action'])' in '$($peer.root)'" }
        }
        if (-not (Test-RepositoryTransferHoldsSource $peer.record)) { continue }
        $stage = [string](Get-RepositoryTransferValue -Record $peer.record -Name 'stage')
        $updated = [string](Get-RepositoryTransferValue -Record $peer.record -Name 'updatedAt' -Default '')
        $limits = Get-RepositoryTransferQueueLimits
        if ($updated -and -not $peer.live -and ([datetimeoffset]::Now - [datetimeoffset]::Parse($updated)).TotalSeconds -ge $limits.stalledSeconds) {
            $next = Get-RepositoryTransferStalledContinuation -Stage $stage
            Set-RunFailureContext -Category 'execution-conflict' -RequiredAction "В каталоге '$($peer.root)' выполните repository-transfer -RepositoryTransferStep $next, затем повторите исходную команду здесь. Если этот шаг потребует решения человека, сообщите о нём и не повторяйте."
            throw "REPOSITORY_TRANSFER_TURN_STALLED: branch '$($peer.branch)' holds the source infobase at stage '$stage' without activity since $updated."
        }
        return [pscustomobject]@{ worktreePath = $peer.root; message = "the source infobase is held by the transfer of '$($peer.branch)' at stage '$stage'" }
    }
    if ($null -ne $Ticket) {
        $first = @(Get-RepositoryTransferTickets) | Select-Object -First 1
        if ($null -ne $first -and [string]$first.id -cne $Ticket.id) {
            return [pscustomobject]@{ worktreePath = [string]$first.worktreePath; message = "the transfer of '$($first.branch)' was approved earlier and goes first" }
        }
    }
    return $null
}

function Add-RepositoryTransferQueueLines {
    param([System.Collections.Generic.List[string]]$Lines)
    $peers = @(Get-RepositoryTransferPeers)
    $holder = @($peers | Where-Object { Test-RepositoryTransferHoldsSource $_.record }) | Select-Object -First 1
    $tickets = @(Get-RepositoryTransferTickets)
    $deferred = @($peers | Where-Object { [string](Get-RepositoryTransferValue -Record $_.record -Name 'stage' -Default '') -eq 'deferred' })
    if ($null -eq $holder -and -not $tickets.Count -and -not $deferred.Count) { return }
    $Lines.Add('')
    $Lines.Add('Очередь помещения')
    if ($null -ne $holder) { $Lines.Add("- Сейчас: $($holder.branch), этап $($holder.record.stage)") }
    $position = 0
    foreach ($ticket in $tickets) { $position++; $Lines.Add("- Ждёт, место ${position}: $($ticket.branch)") }
    foreach ($peer in $deferred) {
        $reason = [string](Get-RepositoryTransferValue -Record $peer.record -Name 'lastError' -Default '')
        $Lines.Add("- Отложена: $($peer.branch)$(if ($reason) { ". $reason" })")
    }
}
