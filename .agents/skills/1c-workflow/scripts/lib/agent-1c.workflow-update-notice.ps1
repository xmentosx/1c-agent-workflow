function Get-ItlWorkflowUpdateNoticeContext {
    # The normal updater targets the main worktree. A deferred branch rollout
    # has its own installed SHA, but shares the project's publication notices.
    if (Get-EnvValue -Name 'ITL_WORKFLOW_SOURCE_PATH') { return }
    $main = @(Get-GitWorktrees | Select-Object -First 1)
    if (-not $main.Count -or $main[0].bare) { return }
    $lockPath = Join-Path $main[0].path '.agent-1c/dependency-lock.json'
    if (-not [IO.File]::Exists($lockPath)) { return }
    $entry = Get-ConfigValueFromObject (Read-Utf8Text -Path $lockPath | ConvertFrom-Json) 'dependencies.workflowPackage' $null
    $channel = [string](Get-ConfigValueFromObject $entry 'ref' '')
    $installed = [string](Get-ConfigValueFromObject $entry 'commit' '')
    if ($channel -cnotin @('master', 'develop') -or $installed -notmatch '^[a-f0-9]{40}$') { return }

    $normalize = { param([string]$Repo) $Repo.TrimEnd('/') -replace '\.git$', '' }
    $canonical = & $normalize (Get-WorkflowPackageDefaultRepo)
    $recordedRepo = & $normalize (Get-ConfigValueFromObject $entry 'repo' '')
    $effectiveRepo = & $normalize (Get-WorkflowPackageRepo)
    $overrideRef = Get-EnvValue -Name 'ITL_WORKFLOW_REF'
    if ($recordedRepo -ne $canonical -or $effectiveRepo -ne $canonical -or
        ($overrideRef -and $overrideRef -cne $channel)) { return }

    $common = (Get-GitOutput @('rev-parse', '--path-format=absolute', '--git-common-dir')).Trim()
    if (-not [IO.Path]::IsPathRooted($common)) { return }
    return @{ channel = $channel; installed = $installed.ToLowerInvariant(); path = (Join-Path $common "itl-workflow-update-$channel.json") }
}

function Get-ItlWorkflowPublishedUpdate {
    param([hashtable]$Context)

    $ref = "refs/heads/$($Context.channel)"
    $git = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $result = Invoke-ItlNativeProcessCapture -FilePath $git -TimeoutSeconds 3 -Arguments @(
        '-c', 'credential.interactive=false', '-c', 'credential.helper=',
        'ls-remote', '--exit-code', '--refs', (Get-WorkflowPackageDefaultRepo), $ref
    )
    if ($result.exitCode -ne 0 -or $result.stdout.TrimEnd() -cnotmatch ('^([a-f0-9]{40})\t' + [regex]::Escape($ref) + '$')) {
        throw 'Published workflow ref unavailable.'
    }
    # Both official channels advance through fast-forward publication. A
    # different tip is the revision currently offered by that channel.
    $head = $Matches[1]
    if ($head -cne $Context.installed) { return $head }
    return ''
}

function Read-ItlWorkflowUpdateNoticeState {
    param([string]$Path)

    $state = @{
        attemptedAt = 0; verified = $false; installed = ''; available = ''
        notified = ''; count = 0; shownAt = 0
    }
    if ([IO.File]::Exists($Path)) {
        try {
            $saved = Read-Utf8Text -Path $Path | ConvertFrom-Json
            return @{
                attemptedAt = [long]$saved.attemptedAt; verified = [bool]$saved.verified
                installed = [string]$saved.installed; available = [string]$saved.available
                notified = [string]$saved.notified; count = [int]$saved.count; shownAt = [long]$saved.shownAt
            }
        } catch { Write-Verbose 'Ignoring unreadable ITL workflow update notice state.' }
    }
    return $state
}

function Invoke-ItlWorkflowUpdateNoticeCheck {
    param([hashtable]$Context, [datetime]$Now = [datetime]::UtcNow)

    if (-not $Context) { return }
    try {
        $state = Read-ItlWorkflowUpdateNoticeState $Context.path
        if ($state.attemptedAt -gt $Now.AddDays(-1).Ticks) { return }
        $lock = [IO.File]::Open(($Context.path + '.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $state = Read-ItlWorkflowUpdateNoticeState $Context.path
            if ($state.attemptedAt -gt $Now.AddDays(-1).Ticks) { return }
            # Record the attempt before the request so offline or interrupted
            # checks share the same retry interval.
            $state.attemptedAt = $Now.Ticks
            $state.verified = $false
            Write-Utf8TextAtomic -Path $Context.path -Value ($state | ConvertTo-Json -Compress) -RetryCount 1
            $state.available = Get-ItlWorkflowPublishedUpdate $Context
            $state.installed = $Context.installed
            $state.verified = $true
            Write-Utf8TextAtomic -Path $Context.path -Value ($state | ConvertTo-Json -Compress) -RetryCount 1
        } finally { $lock.Dispose() }
    } catch {
        Write-Verbose 'ITL workflow update check unavailable.'
    }
}

function Get-ItlWorkflowUpdateNotice {
    param([hashtable]$Context, [switch]$StatusOnly, [datetime]$Now = [datetime]::UtcNow)

    if (-not $Context) { return }
    try {
        $lock = if (-not $StatusOnly) { [IO.File]::Open(($Context.path + '.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
        try {
            $state = Read-ItlWorkflowUpdateNoticeState $Context.path
            if ($state.installed -cne $Context.installed -or $state.available -cnotmatch '^[a-f0-9]{40}$') { return }
            $installed = $Context.installed.Substring(0, 8)
            $available = $state.available.Substring(0, 8)
            $message = "Доступно обновление ITL Workflow из канала $($Context.channel) ($installed → $available)."
            if ($StatusOnly) {
                if (-not $state.verified) { return "Последнее найденное обновление ITL Workflow в канале $($Context.channel) ($installed → $available)." }
                return "$message Команда обновления: /itl-update-workflow."
            }
            if (-not $state.verified -or $state.shownAt -gt $Now.AddDays(-1).Ticks) { return }
            if ($state.notified -cne $state.available) {
                $state.notified = $state.available
                $state.count = 0
            }
            if ($state.count -ge 3) { return }
            $state.count++
            $state.shownAt = $Now.Ticks
            Write-Utf8TextAtomic -Path $Context.path -Value ($state | ConvertTo-Json -Compress) -RetryCount 1
            return ('**{0}** Запустить `/itl-update-workflow`?' -f $message)
        } finally { if ($lock) { $lock.Dispose() } }
    } catch {
        Write-Verbose 'ITL workflow update notice unavailable.'
    }
}
