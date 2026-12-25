# Turn order for transfers into the configuration repository through one connected
# source infobase (openspec queue-repository-transfers). The branch transfer records
# remain the only durable state: a transfer owns the source infobase from its load
# until master is updated or the infobase is returned. Waiting reuses the lifecycle
# lock wait, so nothing is held while a branch waits for its turn. Projects of one
# computer that work through the same infobase find each other in a shared folder
# beside the 1C session registry; the folder keeps no stages of its own.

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
    $script:RepositoryTransferChainAdmitted = $false
    if (-not (Test-RepositoryTransferNeedsSourceTurn -RequestedAction $RequestedAction)) { return $false }
    if ($RequestedAction -eq 'repository-transfer') {
        try { if (Select-RepositoryTransferTarget -State (Read-DevBranchState -Name $DevBranchName)) { return $true } }
        catch { return $false }
    }
    $mayRestOnQueue = if ($RequestedAction -eq 'refresh-dev-branch') { [bool](Get-Variable -Name RefreshFromTransferQueue -ValueOnly -ErrorAction SilentlyContinue) }
        else { $RequestedAction -eq 'repository-transfer' -and (Get-RepositoryTransferRequestedStep) -eq 'prepare' }
    if ($mayRestOnQueue) {
        # Without a readable state or queue the command takes the ordinary turn.
        try { if (Test-RepositoryTransferChainAdmission -RequestedAction $RequestedAction -State (Read-DevBranchState -Name $DevBranchName)) { return $false } }
        catch { Write-Host "The transfer queue is not used as a base: $($_.Exception.Message)" }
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

function Get-RepositoryTransferPathHash {
    param([string]$Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes((Get-RepositoryTransferComparablePath $Path)))).Replace('-', '').Substring(0, 24).ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-RepositoryTransferSharedRoot {
    # One folder per connected infobase, common to all projects of this computer.
    $source = Get-RepositoryTransferSourceKey
    if (-not $source) { return '' }
    return (Join-Path (Get-ItlPortRegistryHome) ('repository-transfer-queue\' + (Get-RepositoryTransferPathHash $source)))
}

function Register-RepositoryTransferMember {
    # Every worktree names itself before it can take a turn. It writes only its own
    # file, so the list needs no lock and no access to another project's repository.
    $shared = Get-RepositoryTransferSharedRoot
    if (-not $shared) { return }
    $root = Resolve-Agent1cFullPath -Path $script:ProjectRoot
    $readsSource = $false
    if (Get-SourceUsesRepository) {
        try { $readsSource = (Get-RepositoryTransferComparablePath ([string](Get-SourceInfoBasePath))) -ceq (Get-RepositoryTransferSourceKey) } catch { }
    }
    $path = Join-Path $shared "members\$(Get-RepositoryTransferPathHash $root).json"
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        Write-Utf8TextAtomic -Path $path -Value ([ordered]@{ root = $root; readsSource = $readsSource } | ConvertTo-Json)
    } catch {
        Set-RunFailureContext -Category 'execution-conflict' -RequiredAction "Восстановите запись в каталог '$shared' или задайте ITL_PORT_REGISTRY_HOME с одним и тем же доступным каталогом во всех проектах этой ИБ, затем повторите команду."
        throw "REPOSITORY_TRANSFER_SHARED_QUEUE_UNAVAILABLE: cannot register '$root' in '$shared'. $($_.Exception.Message)"
    }
}

function Stop-RepositoryTransferUnreadablePeer {
    param([string]$Root, [string]$Reason)
    Set-RunFailureContext -Category 'execution-conflict' -RequiredAction "Восстановите доступ к каталогу '$Root' и повторите ту же команду. Если проекта больше нет, удалите этот каталог полностью: тогда он выйдет из очереди сам."
    throw "REPOSITORY_TRANSFER_PEER_UNAVAILABLE: '$Root' works through the same source infobase, but its transfer state cannot be read. $Reason"
}

function Get-RepositoryTransferForeignMembers {
    # Worktrees of other projects. A deleted worktree leaves the list; a disconnected
    # drive does not, because its transfer may still hold the infobase.
    param([hashtable]$Own)
    $shared = Get-RepositoryTransferSharedRoot
    if (-not $shared) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $shared 'members') -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $member = Read-Agent1cLifecycleOperationRecord -Path $file.FullName -ExistingPublication
        if ($null -eq $member) {
            if (-not (Test-Path -LiteralPath $file.FullName)) { continue }
            Stop-RepositoryTransferUnreadablePeer -Root $file.FullName -Reason 'Its queue entry is damaged.'
        }
        $root = [string]$member['root']
        if ($Own.ContainsKey((Get-RepositoryTransferComparablePath $root))) { continue }
        if (-not [IO.Directory]::Exists($root)) {
            if ([IO.Directory]::Exists([IO.Path]::GetPathRoot($root))) { Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue; continue }
            Stop-RepositoryTransferUnreadablePeer -Root $root -Reason 'Its drive is not available.'
        }
        [pscustomobject]@{ root = $root; readsSource = [bool]$member['readsSource'] }
    }
}

function Get-RepositoryTransferPeers {
    # One entry per worktree of this project and of the other projects of the infobase.
    param([switch]$OwnOnly)
    $own = @{}
    foreach ($worktree in @(Get-GitWorktrees)) {
        if (-not $worktree.path) { continue }
        $root = [IO.Path]::GetFullPath([string]$worktree.path)
        $own[(Get-RepositoryTransferComparablePath $root)] = $true
        Read-RepositoryTransferPeer -Root $root
    }
    if ($OwnOnly) { return }
    $own[(Get-RepositoryTransferComparablePath (Resolve-Agent1cFullPath -Path $script:ProjectRoot))] = $true
    foreach ($member in @(Get-RepositoryTransferForeignMembers -Own $own)) {
        Read-RepositoryTransferPeer -Root $member.root -Foreign -ReadsSource $member.readsSource
    }
}

function Read-RepositoryTransferPeer {
    # The transfer record of one worktree and its live lifecycle operation.
    param([string]$Root, [switch]$Foreign, [bool]$ReadsSource = $true)
    $source = Get-RepositoryTransferSourceKey
    $self = Get-RepositoryTransferComparablePath (Resolve-Agent1cFullPath -Path $script:ProjectRoot)
    $files = try { [IO.Directory]::GetFiles((Join-Path $Root '.agent-1c\dev-branches'), '*.json') } catch {
        if ($Foreign -and $_.Exception.GetBaseException() -isnot [IO.DirectoryNotFoundException]) { Stop-RepositoryTransferUnreadablePeer -Root $Root -Reason $_.Exception.GetBaseException().Message }
    }
    $record = $null
    $branch = ''
    $elsewhere = $false
    foreach ($path in @($files | Where-Object { $_ })) {
        $state = $null
        for ($attempt = 1; $null -eq $state; $attempt++) {
            try { $state = Read-DevBranchStateFile -Path $path }
            catch {
                # The owner may be replacing the file at this moment.
                if ($Foreign -and $attempt -lt 5) { Start-Sleep -Milliseconds 200; continue }
                if ($Foreign) { Stop-RepositoryTransferUnreadablePeer -Root $Root -Reason "'$path': $($_.Exception.Message)" }
                Write-Warning "REPOSITORY_TRANSFER_PEER_UNREADABLE: '$path' was not checked. $($_.Exception.Message)"
                break
            }
        }
        if ($null -eq $state) { continue }
        # A copied state describes another worktree; only its owner is current.
        $owner = [string](Get-StateValue -State $state -Name 'worktreePath' -Default $Root)
        if ((Get-RepositoryTransferComparablePath $owner) -cne (Get-RepositoryTransferComparablePath $Root)) { continue }
        if (Get-StateValue -State $state -Name 'closedAt' -Default '') { continue }
        $candidate = Get-RepositoryTransferRecord -State $state
        if ($null -eq $candidate) { continue }
        $target = [string](Get-RepositoryTransferValue -Record $candidate -Name 'sourceInfoBasePath' -Default '')
        if ($target -and $source -and (Get-RepositoryTransferComparablePath $target) -cne $source) { $elsewhere = $true; continue }
        $record = $candidate
        $branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default ([IO.Path]::GetFileNameWithoutExtension($path)))
    }
    $operation = Read-Agent1cLifecycleOperationRecord -Path (Get-Agent1cLifecycleOperationStatePath -WorktreePath $Root)
    [pscustomobject]@{
        root = $Root
        isSelf = ((Get-RepositoryTransferComparablePath $Root) -ceq $self)
        isForeign = [bool]$Foreign
        readsSource = $ReadsSource
        branch = $branch
        record = $record
        elsewhere = ($elsewhere -and $null -eq $record)
        operation = $operation
        live = (Test-RepositoryTransferOperationLive -Operation $operation)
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
    $shared = Get-RepositoryTransferSharedRoot
    return $(if ($shared) { Join-Path $shared 'tickets' } else { '' })
}

function Get-RepositoryTransferAdmissionLock {
    # Projects hold different lifecycle locks. This one covers only the admission
    # itself, until the admitted operation is visible in its lifecycle record.
    $shared = Get-RepositoryTransferSharedRoot
    if (-not $shared) { return $null }
    return [pscustomobject]@{ worktreePath = $script:ProjectRoot; lockPath = (Join-Path $shared 'admission.lock'); share = [IO.FileShare]::Read; kind = 'repository-transfer-admission' }
}

function Set-RepositoryTransferSourceReleased {
    # The rest of a refresh works with the branch infobase and the captured master.
    $variable = Get-Variable -Name LifecycleOperationRecord -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $variable -or $null -eq $variable.Value) { return }
    $variable.Value['sourceReleasedAt'] = (Get-Date).ToString('o')
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $variable.Value
}

function Test-RepositoryTransferPeerUsesSource {
    # A native phase drops the lifecycle locks while its operation continues, and
    # an operation of another project never shares them.
    param([object]$Peer, [bool]$OwnBase)
    if (-not $Peer.live -or ($Peer.operation.Contains('sourceReleasedAt') -and $Peer.operation['sourceReleasedAt'])) { return $false }
    if (-not $Peer.isForeign -and [string]$Peer.operation['status'] -ne 'waiting-execution') { return $false }
    if ([string]$Peer.operation['action'] -eq 'repository-transfer') { return -not $Peer.elsewhere }
    $readsSource = $(if ($Peer.isForeign) { $Peer.readsSource } else { -not $OwnBase })
    return $readsSource -and [string]$Peer.operation['action'] -in @('refresh-dev-branch', 'refresh-all-dev-branches', 'sync-master')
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
    if (-not $root) { return $null }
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
    $root = Get-RepositoryTransferTicketRoot
    if (-not $root) { return @() }
    $tickets = @(foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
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
        if (Test-RepositoryTransferPeerUsesSource -Peer $peer -OwnBase $ownBase) {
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
        return [pscustomobject]@{ worktreePath = $peer.root; message = "the source infobase is held by the transfer of '$($peer.branch)' at stage '$stage'$(if ($peer.isForeign) { " in another project '$($peer.root)'" })" }
    }
    if ($null -ne $Ticket) {
        $waiting = Get-RepositoryTransferChainBlock -Record (@($peers | Where-Object isSelf) | Select-Object -First 1).record -Peers $peers
        if ($null -ne $waiting) { return $waiting }
        $first = @(Get-RepositoryTransferTickets) | Select-Object -First 1
        if ($null -ne $first -and [string]$first.id -cne $Ticket.id) {
            return [pscustomobject]@{ worktreePath = [string]$first.worktreePath; message = "the transfer of '$($first.branch)' was approved earlier and goes first" }
        }
    }
    return $null
}

function Add-RepositoryTransferQueueLines {
    param([System.Collections.Generic.List[string]]$Lines)
    try { $peers = @(Get-RepositoryTransferPeers) }
    catch {
        $Lines.Add('')
        $Lines.Add("Очередь помещения не прочитана: $($_.Exception.Message)")
        return
    }
    # Branch names repeat between projects, so another project's branch names its folder.
    $own = @($peers | Where-Object { -not $_.isForeign } | ForEach-Object { Get-RepositoryTransferComparablePath $_.root })
    $title = { param([string]$Branch, [string]$Root) $(if ((Get-RepositoryTransferComparablePath $Root) -in $own) { $Branch } else { "$Branch, другой проект: $Root" }) }
    $holder = @($peers | Where-Object { Test-RepositoryTransferHoldsSource $_.record }) | Select-Object -First 1
    $tickets = @(Get-RepositoryTransferTickets)
    $deferred = @($peers | Where-Object { [string](Get-RepositoryTransferValue -Record $_.record -Name 'stage' -Default '') -eq 'deferred' })
    if ($null -eq $holder -and -not $tickets.Count -and -not $deferred.Count) { return }
    $Lines.Add('')
    $Lines.Add('Очередь помещения')
    if ($null -ne $holder) { $Lines.Add("- Сейчас: $(& $title $holder.branch $holder.root), этап $($holder.record.stage)") }
    $position = 0
    foreach ($ticket in $tickets) { $position++; $Lines.Add("- Ждёт, место ${position}: $(& $title $ticket.branch $ticket.worktreePath)") }
    foreach ($peer in $deferred) {
        $reason = [string](Get-RepositoryTransferValue -Record $peer.record -Name 'lastError' -Default '')
        $Lines.Add("- Отложена: $(& $title $peer.branch $peer.root)$(if ($reason) { ". $reason" })")
    }
}
