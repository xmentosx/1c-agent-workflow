$script:Agent1cCoreRoot = $PSScriptRoot

$script:RunStatusHeartbeatDepth = 0
$script:RunTimingRecords = @()
$script:RunTimingStage = ""
$script:RunTimingStartedAtUtc = [DateTime]::MinValue
$script:RunTimingCounters = [ordered]@{}
$script:RunTimingWriteFailed = $false
$script:RunTimingImplementationSha256 = ""

function Write-Section {
    param([string]$Text)
    Write-Host ""
    Write-Host "== $Text =="
}

function Get-Utf8Encoding {
    return New-Object System.Text.UTF8Encoding $false
}

function Get-Utf8BomEncoding {
    return New-Object System.Text.UTF8Encoding $true
}

function Read-Utf8Text {
    param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, (Get-Utf8Encoding))
}

function Read-Utf8Lines {
    param([string]$Path)
    return [System.IO.File]::ReadAllLines($Path, (Get-Utf8Encoding))
}

function Write-Utf8Text {
    param(
        [string]$Path,
        [string]$Value
    )
    $directory = Split-Path -Parent $Path
    if ($directory) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Value, (Get-Utf8Encoding))
}

function Write-Utf8TextAtomic {
    param(
        [string]$Path,
        [string]$Value,
        [int]$RetryCount = 40,
        [int]$RetryDelayMilliseconds = 50
    )

    $directory = Split-Path -Parent $Path
    if ($directory) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    } else {
        $directory = (Get-Location).Path
    }
    $temporaryPath = Join-Path $directory (".{0}.{1}.{2}.tmp" -f (Split-Path -Leaf $Path), $PID, ([guid]::NewGuid().ToString("N")))
    $backupPath = $temporaryPath + ".bak"
    [System.IO.File]::WriteAllText($temporaryPath, $Value, (Get-Utf8Encoding))
    try {
        for ($attempt = 1; $attempt -le $RetryCount; $attempt++) {
            try {
                if (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue) {
                    [System.IO.File]::Replace($temporaryPath, $Path, $backupPath, $true)
                } else {
                    [System.IO.File]::Move($temporaryPath, $Path)
                }
                return
            } catch [System.IO.IOException] {
                if ($attempt -ge $RetryCount) { throw }
                Start-Sleep -Milliseconds $RetryDelayMilliseconds
            } catch [System.UnauthorizedAccessException] {
                if ($attempt -ge $RetryCount) { throw }
                Start-Sleep -Milliseconds $RetryDelayMilliseconds
            }
        }
    } finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $backupPath -PathType Leaf -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Write-Utf8TextIfChanged {
    param(
        [string]$Path,
        [string]$Value
    )

    if ((Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue) -and
        [string]::Equals((Read-Utf8Text -Path $Path), $Value, [StringComparison]::Ordinal)) {
        return $false
    }
    Write-Utf8Text -Path $Path -Value $Value
    return $true
}

function Add-Utf8Text {
    param(
        [string]$Path,
        [string]$Value
    )
    $directory = Split-Path -Parent $Path
    if ($directory) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    [System.IO.File]::AppendAllText($Path, $Value, (Get-Utf8Encoding))
}

function New-TimestampedFilePath {
    param(
        [string]$Directory,
        [string]$Prefix,
        [string]$Extension
    )

    $suffix = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $name = "{0}{1}-{2}-{3}{4}" -f $Prefix, (Get-Date -Format "yyyyMMdd-HHmmss-fff"), $PID, $suffix, $Extension
    return Join-Path $Directory $name
}

function Normalize-Agent1cFullPathText {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) {
        return $Path
    }

    $root = [System.IO.Path]::GetPathRoot($Path)
    $trimmed = $Path.TrimEnd("\", "/")
    if ([string]::IsNullOrEmpty($trimmed)) {
        return $Path
    }

    if ($root -and $trimmed -eq $root.TrimEnd("\", "/")) {
        return $root
    }
    return $trimmed
}

function Resolve-Agent1cFullPath {
    param([AllowNull()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ""
    }

    $full = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
    if (Test-Path -LiteralPath $full -ErrorAction SilentlyContinue) {
        try {
            return (Normalize-Agent1cFullPathText -Path (Get-Item -LiteralPath $full -ErrorAction Stop).FullName)
        } catch {
        }
    }

    $segments = [System.Collections.Generic.List[string]]::new()
    $current = $full
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if (Test-Path -LiteralPath $current -ErrorAction SilentlyContinue) {
            try {
                $resolved = (Get-Item -LiteralPath $current -ErrorAction Stop).FullName
                for ($i = $segments.Count - 1; $i -ge 0; $i--) {
                    $resolved = Join-Path $resolved $segments[$i]
                }
                return (Normalize-Agent1cFullPathText -Path $resolved)
            } catch {
            }
        }

        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }

        $leaf = Split-Path -Leaf $current
        if (-not [string]::IsNullOrEmpty($leaf)) {
            $segments.Add($leaf) | Out-Null
        }
        $current = $parent
    }

    return (Normalize-Agent1cFullPathText -Path $full)
}

function Test-Agent1cWritableDirectory {
    param([AllowNull()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $resolved = Resolve-Agent1cFullPath -Path $Path
    if (-not (Test-Path -LiteralPath $resolved -PathType Container -ErrorAction SilentlyContinue)) {
        return $false
    }

    $probePath = Join-Path $resolved (".itl-temp-probe-" + [guid]::NewGuid().ToString("N") + ".tmp")
    try {
        $stream = [System.IO.File]::Open($probePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stream.Dispose()
        return $true
    } catch {
        return $false
    } finally {
        Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue
    }
}

function Get-Agent1cTempRoot {
    $userTemp = ""
    $userTmp = ""
    try {
        $userTemp = [Environment]::GetEnvironmentVariable("TEMP", [EnvironmentVariableTarget]::User)
        $userTmp = [Environment]::GetEnvironmentVariable("TMP", [EnvironmentVariableTarget]::User)
    } catch {
    }

    $localAppData = [string]$env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        try {
            $localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        } catch {
        }
    }

    $candidates = @(
        [string]$env:TEMP,
        [string]$env:TMP,
        [string]$userTemp,
        [string]$userTmp,
        $(if ([string]::IsNullOrWhiteSpace($localAppData)) { "" } else { Join-Path $localAppData "Temp" }),
        $(if ([string]::IsNullOrWhiteSpace([string]$env:USERPROFILE)) { "" } else { Join-Path ([string]$env:USERPROFILE) "AppData\Local\Temp" })
    )

    foreach ($candidate in $candidates) {
        if (Test-Agent1cWritableDirectory -Path $candidate) {
            return (Resolve-Agent1cFullPath -Path $candidate)
        }
    }

    $fallback = Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot ".agent-1c\tmp")
    try {
        New-Item -ItemType Directory -Force -Path $fallback -ErrorAction Stop | Out-Null
    } catch {
        throw "Could not create the project-local temporary directory: $fallback"
    }
    if (-not (Test-Agent1cWritableDirectory -Path $fallback)) {
        throw "No writable temporary directory is available. Checked TEMP, TMP, user profile, and project-local fallback '$fallback'."
    }
    return $fallback
}

function Resolve-RunFilePath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ""
    }
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return (Resolve-Agent1cFullPath -Path $Path)
    }
    return (Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot $Path))
}

function Write-RunPhaseTimings {
    if ($script:RunTimingWriteFailed -or [string]::IsNullOrWhiteSpace($RunStatusPath)) { return }
    try {
        $statusPath = Resolve-RunFilePath -Path $RunStatusPath
        $path = Join-Path (Split-Path -Parent $statusPath) "phase-timings.json"
        if (-not $script:RunTimingImplementationSha256) {
            $implementationParts = @(
                foreach ($leaf in @('agent-1c.core.ps1', 'agent-1c.lifecycle.ps1', 'agent-1c.seed.ps1', 'agent-1c.sessions.ps1')) {
                    $modulePath = Join-Path $script:Agent1cCoreRoot $leaf
                    "$leaf=$((Get-FileHash -LiteralPath $modulePath -Algorithm SHA256).Hash.ToLowerInvariant())"
                }
            )
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $digest = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($implementationParts -join "`n")))
                $script:RunTimingImplementationSha256 = ([BitConverter]::ToString($digest)).Replace('-', '').ToLowerInvariant()
            } finally {
                $sha.Dispose()
            }
        }
        $payload = [ordered]@{
            schemaVersion = 1
            runId = Split-Path -Leaf (Split-Path -Parent $statusPath)
            action = [string]$Action
            implementationSha256 = $script:RunTimingImplementationSha256
            completedPhases = @($script:RunTimingRecords)
            truncated = ($script:RunTimingRecords.Count -ge 200)
        }
        Write-Utf8TextAtomic -Path $path -Value (($payload | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    } catch {
        $script:RunTimingWriteFailed = $true
        Write-Warning "ITL_PHASE_TIMING_WRITE_FAILED: $($_.Exception.Message)"
    }
}

function Complete-RunPhaseTiming {
    param([string]$Outcome = "completed")
    if (-not $script:RunTimingStage -or $script:RunTimingRecords.Count -ge 200) { return }
    $endedAtUtc = [DateTime]::UtcNow
    $script:RunTimingRecords += [ordered]@{
        phaseId = ($script:RunTimingRecords.Count + 1)
        phase = $script:RunTimingStage
        startedAtUtc = $script:RunTimingStartedAtUtc.ToString("o")
        endedAtUtc = $endedAtUtc.ToString("o")
        durationMilliseconds = [int64][Math]::Max(0, ($endedAtUtc - $script:RunTimingStartedAtUtc).TotalMilliseconds)
        outcome = $Outcome
        counters = $script:RunTimingCounters
    }
    $script:RunTimingStage = ""
    $script:RunTimingCounters = [ordered]@{}
    Write-RunPhaseTimings
}

function Set-RunTimingCounter {
    param([string]$Name, [long]$Value)
    if ($script:RunTimingStage -and $Name -match '^[a-zA-Z][a-zA-Z0-9]*$' -and $Value -ge 0) {
        $script:RunTimingCounters[$Name] = $Value
    }
}

function Start-RunPhaseTiming {
    param([string]$Stage)
    if ($Action -notin @("init-project", "sync-master") -or [string]::IsNullOrWhiteSpace($RunStatusPath)) { return }
    if ($Stage -eq $script:RunTimingStage) { return }
    Complete-RunPhaseTiming
    if ($script:RunTimingRecords.Count -ge 200) { return }
    $script:RunTimingStage = $Stage
    $script:RunTimingStartedAtUtc = [DateTime]::UtcNow
    $script:RunTimingCounters = [ordered]@{}
}

function Write-RunStatus {
    param(
        [ValidateSet("running", "succeeded", "failed", "cancelled")]
        [string]$Status,
        [object]$ExitCode = $null,
        [string]$ErrorMessage = ""
    )

    if ([string]::IsNullOrWhiteSpace($RunStatusPath)) {
        return
    }
    if ($Status -eq "succeeded" -and $Action -eq "init-project") {
        if ($script:RunStage -ne "init.complete" -or $null -eq $ExitCode -or [int]$ExitCode -ne 0) {
            throw "init-project success status requires stage init.complete and exitCode 0."
        }
    }
    if ($Status -ne "running") { Complete-RunPhaseTiming -Outcome $Status }

    $script:ResolvedRunStatusPath = Resolve-RunFilePath -Path $RunStatusPath
    if ($RunLogPath) {
        $script:ResolvedRunLogPath = Resolve-RunFilePath -Path $RunLogPath
    }

    $now = Get-Date
    $finishedAt = $null
    if ($Status -ne "running") {
        $finishedAt = $now.ToString("o")
    }

    $payload = [ordered]@{
        schemaVersion = 1
        status = $Status
        action = $Action
        projectRoot = $script:ProjectRoot
        pid = $PID
        launcherPid = $script:LauncherPid
        startedAt = $script:RunStartedAt.ToString("o")
        updatedAt = $now.ToString("o")
        operationTimeoutSeconds = [int]([Environment]::GetEnvironmentVariable("ITL_RUNNER_EFFECTIVE_TIMEOUT_SECONDS", "Process"))
        operationTimeoutSource = [string]([Environment]::GetEnvironmentVariable("ITL_RUNNER_TIMEOUT_SOURCE", "Process"))
        operationDeadlineUtc = [string]([Environment]::GetEnvironmentVariable("ITL_RUNNER_DEADLINE_UTC", "Process"))
        finishedAt = $finishedAt
        exitCode = $ExitCode
        lastLogPath = $(if ($script:LastLogPath) { [string]$script:LastLogPath } else { "" })
        runLogPath = $script:ResolvedRunLogPath
        errorMessage = $ErrorMessage
        stage = $(if ($script:RunStage) { [string]$script:RunStage } else { "" })
        stageDetail = $(if ($script:RunStageDetail) { [string]$script:RunStageDetail } else { "" })
        lastProcessId = $script:LastProcessId
        lastProcessTimedOut = $script:LastProcessTimedOut
        lastProcessMemoryLimitExceeded = [bool]$script:LastProcessMemoryLimitExceeded
        lastProcessPeakWorkingSetMb = [int]$script:LastProcessPeakWorkingSetMb
        lastProcessWorkingSetLimitMb = [int]$script:LastProcessWorkingSetLimitMb
        liveness = $(if ($script:RunLiveness) { [string]$script:RunLiveness } else { "" })
        noProgressSeconds = [int]$script:RunNoProgressSeconds
        stallTimeoutRemainingSeconds = [int]$script:RunStallTimeoutRemainingSeconds
        timeoutRemainingSeconds = [int]$script:RunTimeoutRemainingSeconds
        ownedProcessIds = @($script:RunOwnedProcessIds)
        probePhase = $(if ($script:RunProbePhase) { [string]$script:RunProbePhase } else { "" })
        probeStartedAt = $(if ($script:RunProbeStartedAt) { [string]$script:RunProbeStartedAt } else { "" })
        probeAgeSeconds = [int]$script:RunProbeAgeSeconds
        probeLastCompletedAt = $(if ($script:RunProbeLastCompletedAt) { [string]$script:RunProbeLastCompletedAt } else { "" })
        cpuDeltaMilliseconds = [int]$script:RunCpuDeltaMilliseconds
        workingSetMb = [int]$script:RunWorkingSetMb
        logGrowthBytes = [int64]$script:RunLogGrowthBytes
        gitIndexLockPreExisted = [bool]$script:GitIndexLockPreExisted
        resumedFrom = $script:ResumedFrom
        recoveryReason = $script:RecoveryReason
        errorCategory = $(if ($script:RunErrorCategory) { [string]$script:RunErrorCategory } else { "" })
        requiredAction = $(if ($script:RunRequiredAction) { [string]$script:RunRequiredAction } else { "" })
        blockerClassification = $(if ($script:RunBlockerClassification) { [string]$script:RunBlockerClassification } else { "" })
        blockerRequiresUserDecision = [bool]$script:RunBlockerRequiresUserDecision
        blockerRetryOriginalCommand = [bool]$script:RunBlockerRetryOriginal
        blockerAction = $script:RunBlockerAction
        blockerOwner = $script:RunBlockerOwner
        refreshMasterCommit = [string]$script:RunRefreshMasterCommit
        devBranch = $(if ($script:RunDevBranch) { [string]$script:RunDevBranch } else { "" })
        worktreePath = $(if ($script:RunWorktreePath) { [string]$script:RunWorktreePath } else { "" })
        extensionInitializationStatus = $(if ($script:RunExtensionInitializationStatus) { [string]$script:RunExtensionInitializationStatus } else { "" })
        userReport = $(if ($script:RunUserReport) { [string]$script:RunUserReport } else { "" })
        resultPath = $(if ($script:RunResultPath) { [string]$script:RunResultPath } else { "" })
        resultManifestPath = $(if ($script:RunResultManifestPath) { [string]$script:RunResultManifestPath } else { "" })
        sourceIntegrityReportPath = $(if ($script:RunSourceIntegrityReportPath) { [string]$script:RunSourceIntegrityReportPath } else { "" })
        activeVanessaRun = $script:ActiveVanessaRunEvidence
    }

    Write-Utf8TextAtomic -Path $script:ResolvedRunStatusPath -Value (($payload | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
}

function Invoke-WithRunStatusHeartbeat {
    param(
        [Parameter(Mandatory = $true)]
        [Alias('Action')][scriptblock]$Body,
        [ValidateRange(1, 60)][int]$IntervalSeconds = 15
    )

    $runStatusVariable = Get-Variable -Name RunStatusPath -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $runStatusVariable -or [string]::IsNullOrWhiteSpace([string]$runStatusVariable.Value)) {
        return & $Body
    }
    if ([int]$script:RunStatusHeartbeatDepth -gt 0) {
        $script:RunStatusHeartbeatDepth++
        try { return & $Body }
        finally { $script:RunStatusHeartbeatDepth-- }
    }

    $stopPath = Join-Path ([IO.Path]::GetTempPath()) ("itl-run-status-hb-" + [guid]::NewGuid().ToString("N"))
    $heartbeatPath = (Resolve-RunFilePath -Path $RunStatusPath) + ".heartbeat"
    [IO.File]::WriteAllText($heartbeatPath, [string]$PID, [Text.Encoding]::ASCII)
    $job = $null
    try {
        $job = Start-Job -ScriptBlock {
        param($HeartbeatPath, $StopPath, $IntervalSeconds)
        $delaySeconds = $IntervalSeconds
        while (-not (Test-Path -LiteralPath $StopPath)) {
            Start-Sleep -Seconds $delaySeconds
            if (Test-Path -LiteralPath $StopPath) { break }
            try {
                [IO.File]::SetLastWriteTimeUtc($HeartbeatPath, [DateTime]::UtcNow)
                $delaySeconds = $IntervalSeconds
            } catch {
                # Only a withdrawn sidecar ends liveness. A reader or scanner
                # holding it is transient: retry soon instead of going silent
                # for the rest of the body while the owner is still working.
                # An existence probe would be denied by the same holder.
                $cause = $_.Exception.GetBaseException()
                if ($cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]) { break }
                $delaySeconds = 1
            }
        }
        } -ArgumentList $heartbeatPath, $stopPath, $IntervalSeconds
        $script:RunStatusHeartbeatDepth = 1
        return & $Body
    } finally {
        $script:RunStatusHeartbeatDepth = 0
        if ($null -ne $job) {
            New-Item -ItemType File -Path $stopPath -Force | Out-Null
            Wait-Job -Job $job -Timeout 1 | Out-Null
            Stop-Job -Job $job -ErrorAction SilentlyContinue
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $stopPath -Force -ErrorAction SilentlyContinue
        # Publish main-file liveness before removing its temporary sidecar. Keep
        # the original status/exit/error evidence, including terminal failures.
        try {
            if (Test-Path -LiteralPath (Resolve-RunFilePath -Path $RunStatusPath) -PathType Leaf) {
                $statusPath = Resolve-RunFilePath -Path $RunStatusPath
                $record = Read-Utf8Text -Path $statusPath | ConvertFrom-Json
                $owner = $record.PSObject.Properties['pid']
                if ($null -ne $owner -and [string]$owner.Value -ceq [string]$PID) {
                    $record | Add-Member -NotePropertyName updatedAt -NotePropertyValue ([DateTimeOffset]::Now.ToString('o')) -Force
                    Write-Utf8TextAtomic -Path $statusPath -Value (($record | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
                }
            }
        } catch {
            Write-Warning "Run-status heartbeat handoff could not be published: $($_.Exception.Message)" -WarningAction Continue
        }
        Remove-Item -LiteralPath $heartbeatPath -Force -ErrorAction SilentlyContinue
    }
}

# One update-workflow process applies master and every development worktree in
# sequence. Machine-scoped inputs (verified shared artifacts, the registry
# snapshot, isolated rules preflight, user-scope UI tool preparation) are
# prepared once per process and reused while the branch pins are identical.
# The state is in memory only and disappears with the operation.
function Test-WorkflowUpdateRunSharedInputsActive {
    $run = Get-Variable -Name ItlWorkflowUpdateRunInputs -Scope Script -ErrorAction SilentlyContinue
    return ($null -ne $run -and $null -ne $run.Value)
}

function Invoke-WorkflowUpdateRunSharedInputs {
    param([Parameter(Mandatory = $true)][scriptblock]$Body)
    if (Test-WorkflowUpdateRunSharedInputsActive) { return (& $Body) }
    $script:ItlWorkflowUpdateRunInputs = @{}
    # Snapshot path-state hashes of this operation, keyed by file metadata;
    # see Get-WorkflowUpdateFileSha256 for its invalidation points.
    $script:ItlWorkflowUpdatePathHashCache = @{}
    $script:ItlWorkflowUpdateRealDirectoryCache = @{}
    try { & $Body } finally {
        Remove-Variable -Name ItlWorkflowUpdateRunInputs -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name ItlWorkflowUpdatePathHashCache -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name ItlWorkflowUpdateRealDirectoryCache -Scope Script -ErrorAction SilentlyContinue
    }
}

function Get-WorkflowUpdateRunSharedEntry {
    param([Parameter(Mandatory = $true)][string]$Kind, [AllowNull()][object]$Identity)
    if (-not (Test-WorkflowUpdateRunSharedInputsActive)) { return $null }
    $key = $Kind + '|' + (ConvertTo-Json -InputObject $Identity -Depth 12 -Compress)
    if (-not $script:ItlWorkflowUpdateRunInputs.ContainsKey($key)) { $script:ItlWorkflowUpdateRunInputs[$key] = @{} }
    return $script:ItlWorkflowUpdateRunInputs[$key]
}

function Invoke-WorkflowUpdateRunSharedStep {
    param([Parameter(Mandatory = $true)][string]$Kind, [AllowNull()][object]$Identity,
        [Parameter(Mandatory = $true)][scriptblock]$Prepare)
    $entry = Get-WorkflowUpdateRunSharedEntry -Kind $Kind -Identity $Identity
    if ($null -ne $entry -and $entry.ContainsKey('value')) {
        return [pscustomobject]@{ reused = $true; value = $entry['value'] }
    }
    $value = & $Prepare
    if ($null -ne $entry) { $entry['value'] = $value }
    return [pscustomobject]@{ reused = $false; value = $value }
}

# Parallel branch helpers of the same update run receive these verified inputs
# as data. Only completed results travel: a step value, a ready state, a UI tool
# outcome, and a successful registry refresh pinned to its exact catalog
# revision. Anything missing or unreadable is simply prepared again.
function Export-WorkflowUpdateRunSharedInputs {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$SourceCommit)
    $entries = [System.Collections.Generic.List[object]]::new()
    if (Test-WorkflowUpdateRunSharedInputsActive) {
        foreach ($key in @($script:ItlWorkflowUpdateRunInputs.Keys)) {
            $entry = $script:ItlWorkflowUpdateRunInputs[$key]
            $data = [ordered]@{}
            if ([string]$key -like 'vibecoding1c-mcp-registry|*') {
                if (-not $entry.ContainsKey('attempted') -or -not $entry['attempted'] -or $null -ne $entry['error']) { continue }
                $data['attempted'] = $true
                if ($entry.ContainsKey('catalogRefreshAttempted') -and $entry['catalogRefreshAttempted']) {
                    if ($null -ne $entry['catalogRefreshError']) { continue }
                    $revision = if ($entry.ContainsKey('catalogPinnedRevision') -and $entry['catalogPinnedRevision']) { [string]$entry['catalogPinnedRevision'] }
                        elseif ($entry.ContainsKey('catalogSnapshot') -and $null -ne $entry['catalogSnapshot']) { [string](Get-ConfigValueFromObject $entry['catalogSnapshot'] 'catalogRevision' '') } else { '' }
                    if ($revision -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$') { continue }
                    $data['catalogRefreshAttempted'] = $true
                    $data['catalogPinnedRevision'] = $revision
                    if ($entry.ContainsKey('catalogPinnedRoot') -and $entry['catalogPinnedRoot']) { $data['catalogPinnedRoot'] = [string]$entry['catalogPinnedRoot'] }
                }
            } else {
                foreach ($name in @('value', 'readyState', 'outcome')) { if ($entry.ContainsKey($name)) { $data[$name] = $entry[$name] } }
            }
            if ($data.Count -gt 0) { $entries.Add([ordered]@{ key = [string]$key; data = $data }) | Out-Null }
        }
    }
    $payload = [ordered]@{ schemaVersion = 1; sourceCommit = $SourceCommit; entries = @($entries.ToArray()) }
    Write-Utf8TextAtomic -Path $Path -Value (($payload | ConvertTo-Json -Depth 32) + [Environment]::NewLine)
}

function Import-WorkflowUpdateRunSharedInputs {
    param([string]$Path, [Parameter(Mandatory = $true)][string]$SourceCommit)
    if (-not (Test-WorkflowUpdateRunSharedInputsActive) -or [string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 0 }
    try { $saved = Read-Utf8Text -Path $Path | ConvertFrom-Json -ErrorAction Stop }
    catch { Write-Warning "Shared update inputs were not reused and will be prepared again: $($_.Exception.Message)"; return 0 }
    if ([int](Get-ConfigValueFromObject $saved 'schemaVersion' 0) -ne 1 -or [string](Get-ConfigValueFromObject $saved 'sourceCommit' '') -cne $SourceCommit) { return 0 }
    $count = 0
    foreach ($item in @($saved.entries)) {
        $key = [string]$item.key
        $entry = @{}
        foreach ($property in @($item.data.PSObject.Properties)) { $entry[$property.Name] = $property.Value }
        if ($key -like 'vibecoding1c-mcp-registry|*') {
            # The local checkout already holds the refreshed publication; read
            # it without another fetch, and the catalog at the pinned revision.
            try { $entry['snapshot'] = Read-Vibecoding1cMcpRegistryFile } catch { continue }
            $entry['error'] = $null
            if ($entry.ContainsKey('catalogRefreshAttempted')) { $entry['catalogRefreshError'] = $null }
        }
        $script:ItlWorkflowUpdateRunInputs[$key] = $entry
        $count++
    }
    return $count
}

function Set-RunUserReport {
    param([AllowEmptyString()][string]$Report)

    $script:RunUserReport = $Report.Trim()
}

function Set-RunResultArtifacts {
    param(
        [string]$ResultPath,
        [string]$ResultManifestPath
    )

    $script:RunResultPath = $(if ($ResultPath) { Resolve-Agent1cFullPath -Path $ResultPath } else { "" })
    $script:RunResultManifestPath = $(if ($ResultManifestPath) { Resolve-Agent1cFullPath -Path $ResultManifestPath } else { "" })
}

function Set-RunFailureContext {
    param(
        [ValidateSet("", "missing-suite", "test-fixture", "unsupported-step", "scenario-context", "product-assertion", "product-update", "runner", "event-log", "session-capacity", "infobase-readiness", "execution-conflict", "ai-rules-migration-blocked", "merge-conflict", "source-integrity", "config-load-failed", "refresh-target", "branch-aggregate")]
        [string]$Category = "",
        [string]$RequiredAction = ""
    )

    if ($Category) { $script:RunErrorCategory = $Category }
    if ($RequiredAction) { $script:RunRequiredAction = $RequiredAction }
}

function Get-WorkflowVerificationFailureContext {
    param([AllowEmptyString()][string]$Message)

    $category = ''
    $requiredAction = ''
    $messageText = ([string]$Message).TrimStart()
    $fixtureFrame = '\{ВнешняяОбработка\.VanessaAutomation(?:single)?\.Форма\.Тест_ВстроенныйЯзык\.Форма\([0-9]+\)\}:\s*'
    $fixtureCompilation = '^(?:' + $fixtureFrame + 'При выполнении кода возникла ошибка\s*<)?' + $fixtureFrame +
        'Ошибка компиляции при вычислении выражения или выполнении фрагмента кода:\s*\{<Неизвестный модуль>'
    if ($messageText -match '^ITL_PROJECT_TESTS_NOT_APPLICABLE\b') {
        # The continuation is a test-source correction, not tooling repair.
        $category = 'test-fixture'
    } elseif ($messageText -match '^ITL_(?:TOOLING_|DESIGNER_AGENT_|PROJECT_TESTS_)') {
        $category = 'runner'
        $requiredAction = 'repair-dev-branch-tooling'
    } elseif ($messageText -cmatch '(?<![A-Z0-9_])ITL_TESTCLIENT_[A-Z0-9_]+') {
        # Raised by the patched Vanessa allocator inside a scenario step, so the
        # code is wrapped by VA frames. It is TestClient capacity, not product.
        $category = 'runner'
        $requiredAction = 'wait-for-testclient-capacity-and-repeat-original-command'
    } elseif ($messageText -cmatch '(?<![A-Z0-9_])ITL_(?:DROPDOWN_FOCUS_LOST|WINDOW_ACTIVATION_FAILED)\b') {
        # The window helper of a hidden TestClient: another window took the foreground
        # during the agent's input (PM5 branch4, 2026-11-25). Not a product or test defect.
        $category = 'runner'
        $requiredAction = 'keep-user-input-idle-or-agree-dropdown-prompt-and-repeat-original-command'
    } elseif ($messageText -match '^ITL_YAXUNIT_TIMEOUT\b') {
        # Project setting, not a product or test defect.
        $category = 'runner'
        $requiredAction = 'set-yaxunit-test-timeout-in-dev-env-and-repeat-original-command'
    } elseif ($messageText -match '^ITL_YAXUNIT_ZERO_TESTS') {
        $category = 'missing-suite'
    } elseif ($messageText -match '^ITL_YAXUNIT_TESTS_FAILED') {
        $category = 'product-assertion'
    } elseif ($messageText -match '^ITL_VANESSA_TEST_FIXTURE_' -or $messageText -match $fixtureCompilation) {
        # Only compilation at Vanessa's direct dynamic-body call site is fixture-owned.
        # A nested product module frame or unknown source does not establish that provenance.
        $category = 'test-fixture'
    } elseif ($messageText -match '(?i)(No Vanessa .*feature|features path was not found|missing-suite)') {
        $category = 'missing-suite'
    } elseif ($messageText -match '(?i)(undefined step|step.+not found|unsupported-step)') {
        $category = 'unsupported-step'
    } elseif ($messageText -match '(?i)(scenario context|scenario-context)') {
        $category = 'scenario-context'
    } elseif ($messageText -match '^ITL_VANESSA_TAG_FILTER_') {
        $category = 'runner'
    } elseif ($messageText -match '(?i)(event.?log)') {
        $category = 'event-log'
    } elseif ($messageText -match '(?i)(\bassert(?:ion)?\b|\bexpected\b|verification failed)') {
        $category = 'product-assertion'
    }
    if ($category -and $category -ne 'runner') { $requiredAction = '/itl-verify-fix' }
    return [pscustomobject]@{ category=$category; requiredAction=$requiredAction }
}

function Set-RunFailureContextFromMessage {
    param(
        [string]$Message,
        [AllowNull()][string]$RequestedAction = $null
    )

    if ($script:RunErrorCategory -or [string]::IsNullOrWhiteSpace($Message)) { return }
    $category = "runner"
    $requiredAction = ""
    if ($Message -match '^(?i:REFRESH_TRACKED_STATE_UNEXPECTED)\b') {
        Set-RunFailureContext -Category $category
        return
    }
    if ($Message -match '^(?i:ITL_(?:ONEC_SESSION_LIMIT|VANESSA_LICENSE_LIMIT))\b') {
        Set-RunFailureContext -Category "session-capacity" -RequiredAction "finish-or-close-owned-sessions-before-retry"
        return
    }
    if ($Message -match '^(?i:ITL_INFOBASE_APPLICATION_NOT_READY)\b') {
        Set-RunFailureContext -Category "infobase-readiness" -RequiredAction "update-dev-branch-base"
        return
    }
    if ($Message -match '^ITL_AUTO_UPDATE_SECURITY_DENIED:') {
        Set-RunFailureContext -Category "infobase-readiness" -RequiredAction "configure-dev-branch-unsafe-action-protection"
        return
    }
    if ($Message -match '^(?i:ITL_ENTERPRISE_AUTO_UPDATE_FAILED)\b') {
        $recovery = if ($RequestedAction -like "*auxiliary-contour*") {
            "fix-update-handler-then-run-update-auxiliary-contour"
        } else {
            "fix-update-handler-then-run-update-dev-branch-base"
        }
        Set-RunFailureContext -Category "product-update" -RequiredAction $recovery
        return
    }
    if ($Message -match '^(?i:ITL_ENTERPRISE_AUTO_UPDATE_(?:PROOF_MISSING|NATIVE_FAILED))\b') {
        Set-RunFailureContext -Category "runner" -RequiredAction "inspect-auto-update-result"
        return
    }
    if ($Message -match '^(?i:ITL_ENTERPRISE_NORMALIZATION_(?:PROOF_UNVERIFIED|RETRY_REQUIRED))\b') {
        Set-RunFailureContext -Category "infobase-readiness" -RequiredAction "update-dev-branch-base"
        return
    }
    if ($Message -match '^(?i:ITL_AUXILIARY_(?:NORMALIZATION_(?:PROOF_UNVERIFIED|RETRY_REQUIRED)|INFOBASE_NOT_READY))\b') {
        Set-RunFailureContext -Category "infobase-readiness" -RequiredAction "update-auxiliary-contour"
        return
    }
    if ($RequestedAction -eq 'repair-dev-branch-tooling' -and
        $Message -match '^(?i:EXECUTION_GUARD_HOLDER_INVENTORY_TIMEOUT)\b') {
        Set-RunFailureContext -Category 'runner' -RequiredAction 'report-workflow-incident'
        return
    }
    if ($Message -match '^(?i:EXECUTION_GUARD_BRANCH_HOLDER_RETAINED)\b') {
        # The holder is this worktree's own workflow; its single release owner
        # is the tooling repair, never a manual kill or a fresh chat.
        Set-RunFailureContext -Category 'execution-conflict' -RequiredAction 'repair-dev-branch-tooling'
        return
    }
    if ($Message -match '^(?i:DESIGNER_INFOBASE_RELEASE_BLOCKED)\b') {
        # The named holder is outside this operation; product and test fixes cannot release it.
        Set-RunFailureContext -Category 'execution-conflict' -RequiredAction 'release-the-named-infobase-holder-then-repeat-original-command'
        $script:RunBlockerClassification = 'infobase-holder'
        $script:RunBlockerRequiresUserDecision = $false
        $script:RunBlockerRetryOriginal = $true
        return
    }
    if ($Message -match '^(?i:EXECUTION_GUARD_(?:EXTERNAL_CONFLICT|WAIT_TIMEOUT))\b') {
        Set-RunFailureContext -Category 'execution-conflict' -RequiredAction 'wait-for-exact-base-activity-or-cancel-the-current-operation'
        return
    }

    $verificationActions = @("check-dev-branch", "verify-dev-branch", "deploy-and-test")
    if ($Message -match '^(?i:ITL_CONFIG_LOAD_FAILED)\b' -and
        $PSBoundParameters.ContainsKey("RequestedAction") -and
        $RequestedAction -in $verificationActions) {
        Set-RunFailureContext -Category "config-load-failed" -RequiredAction "/itl-verify-fix"
        return
    }
    if ($PSBoundParameters.ContainsKey("RequestedAction") -and $RequestedAction -notin $verificationActions) {
        Set-RunFailureContext -Category $category
        return
    }

    $classification = Get-WorkflowVerificationFailureContext -Message $Message
    if ($classification.category) {
        $category = [string]$classification.category
        $requiredAction = [string]$classification.requiredAction
    }
    Set-RunFailureContext -Category $category -RequiredAction $requiredAction
}

function Clear-RunLivenessEvidence {
    $script:RunLiveness = ""
    $script:RunNoProgressSeconds = 0
    $script:RunStallTimeoutRemainingSeconds = 0
    $script:RunTimeoutRemainingSeconds = 0
    $script:RunOwnedProcessIds = @()
    $script:RunProbePhase = ""
    $script:RunProbeStartedAt = ""
    $script:RunProbeAgeSeconds = 0
    $script:RunProbeLastCompletedAt = ""
    $script:RunCpuDeltaMilliseconds = 0
    $script:RunWorkingSetMb = 0
    $script:RunLogGrowthBytes = 0
}

function Set-RunStage {
    param(
        [string]$Stage,
        [string]$Detail = ""
    )

    $designerMonitorStage = $Stage -match '(^|\.)designer-(running|wait|stalled-suspected|stalled-timeout)$'
    if (-not $designerMonitorStage) { Clear-RunLivenessEvidence }
    $stageLogPath = [string](Get-Variable -Name RunLogPath -ValueOnly -ErrorAction SilentlyContinue)
    $previousStage = [string](Get-Variable -Name RunStage -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
    if (-not [string]::IsNullOrWhiteSpace($stageLogPath) -and $Stage -cne $previousStage) {
        # Captured helper output flows only into the run log. Its single writer
        # turns these transitions into the per-stage duration table.
        Write-Host "ITL stage: $Stage"
    }
    Start-RunPhaseTiming -Stage $Stage
    $script:RunStage = $Stage
    $script:RunStageDetail = $Detail
    if (-not [string]::IsNullOrWhiteSpace($RunStatusPath)) {
        Write-RunStatus -Status "running"
    }
    Update-Agent1cLifecycleOperationStage -Stage $Stage -Detail $Detail
}

function Write-RunStepMarker {
    param([Parameter(Mandatory = $true)][string]$Name, [switch]$End)
    # Only a captured run log receives step markers; its single writer adds the
    # entry-to-exit duration to the run timing table. Callers pair them with
    # try/finally so the marked code keeps its own scope.
    if ([string]::IsNullOrWhiteSpace([string](Get-Variable -Name RunLogPath -ValueOnly -ErrorAction SilentlyContinue))) { return }
    if ($End) { Write-Host "ITL step end: $Name" } else { Write-Host "ITL step: $Name" }
}

function Test-Agent1cActionRequiresLifecycleLock {
    param([string]$RequestedAction)

    if ($RequestedAction -eq 'stop-vanessa-profile' -and
        (Get-Command Test-VanessaInteractiveProfileHasOwner -CommandType Function -ErrorAction SilentlyContinue) -and
        (Test-VanessaInteractiveProfileHasOwner)) {
        # The persistent owner performs an exact strict stop itself.
        return $false
    }

    $readOnlyActions = @(
        "help",
        "doctor",
        "status",
        "status-auxiliary-contours",
        "context-benchmark",
        "list-dev-branches",
        "get-dev-workspace-plan",
        "get-dev-workspace-close-plan",
        "validate",
        "check-tools",
        "list-platforms",
        "detect-web-publication",
        "detect-apache",
        "openspec-context",
        "vibecoding1c-mcp-status",
        "status-vanessa-profile",
        "list-components",
        # These wait for a person; every command they start takes the lock itself.
        "component-page",
        "project-panel",
        # A session of the person, admitted by the session limit of the base.
        "open-infobase",
        "component-delivery-plan",
        "component-delivery-report",
        "component-status",
        "component-inputs",
        # These run every component as a helper process that takes the lock itself.
        "check-components",
        "component-update",
        "export-component-result"
    )
    # These actions are nested under the call-scoped execution guard owned by
    # the facade. They must not acquire a lifecycle lock while the call runs.
    $facadeExecutionActions = @(
        "start-vanessa-profile",
        "internal-ondemand-execution-plan",
        "internal-ondemand-ensure",
        "internal-ondemand-ensure-test-client",
        "internal-ondemand-mark-running",
        "internal-ondemand-recover",
        "internal-ondemand-complete-test-client-close",
        "internal-ondemand-stop"
    )
    # Review scope only reads branch state and Git; a review in another chat on
    # the same worktree must not wait for the author's check or publication.
    $branchScopeReadActions = @("get-review-scope")
    # Window helpers are disposable per group under their own helper.lock; status,
    # stop and restart must reach a hung helper while a run holds the lifecycle lock.
    $windowHelperActions = @("window-helper-status", "window-helper-stop", "window-helper-restart", "window-show", "window-hide")
    # A parallel update-workflow child takes its branch lease itself with the
    # same zero wait as the in-process rollout, so a busy branch is deferred.
    $workflowBranchChildActions = @("update-workflow-branch")
    if ($readOnlyActions -contains $RequestedAction) { return $false }
    # The transfer status only reads branch records; it must answer while another
    # branch is loading or committing.
    if ($RequestedAction -eq 'repository-transfer' -and
        (Get-Command Get-RepositoryTransferRequestedStep -CommandType Function -ErrorAction SilentlyContinue) -and
        (Get-RepositoryTransferRequestedStep) -eq 'status') { return $false }
    if ($RequestedAction -eq 'task-completion' -and
        [string](Get-Variable -Name TaskCompletionStep -ValueOnly -ErrorAction SilentlyContinue) -in @('', 'status', 'objects', 'comments')) { return $false }
    if ($workflowBranchChildActions -contains $RequestedAction) { return $false }
    if ($branchScopeReadActions -contains $RequestedAction) { return $false }
    if ($windowHelperActions -contains $RequestedAction) { return $false }
    if ($facadeExecutionActions -contains $RequestedAction) { return $false }
    # These writes are admitted by the selected store's scoped file leases;
    # a project lifecycle lock would serialize unrelated external changes.
    return $true
}

function Get-Agent1cLifecycleLockPath {
    param([string]$WorktreePath)
    return (Join-Path (Resolve-Agent1cFullPath -Path $WorktreePath) ".agent-1c\locks\lifecycle.lock")
}

function Get-Agent1cLifecycleOperationStatePath {
    param([string]$WorktreePath)
    return (Join-Path (Resolve-Agent1cFullPath -Path $WorktreePath) ".agent-1c\locks\lifecycle-operation.json")
}

$script:ItlProjectPanelShortcut = 'Панель проекта.cmd'

function Ensure-Agent1cLifecycleLocksIgnored {
    param([string]$WorktreePath)

    $resolvedWorktree = Resolve-Agent1cFullPath -Path $WorktreePath
    if (-not (Test-Path -LiteralPath (Join-Path $resolvedWorktree ".git") -ErrorAction SilentlyContinue)) {
        return
    }

    $commonGitDirectoryText = ""
    try {
        $commonGitDirectoryText = ([string](Get-GitOutputAt -Root $resolvedWorktree -Arguments @("rev-parse", "--git-common-dir"))).Trim()
    } catch {
        return
    }
    if ([string]::IsNullOrWhiteSpace($commonGitDirectoryText)) {
        return
    }

    $commonGitDirectory = if ([System.IO.Path]::IsPathRooted($commonGitDirectoryText)) {
        Resolve-Agent1cFullPath -Path $commonGitDirectoryText
    } else {
        Resolve-Agent1cFullPath -Path (Join-Path $resolvedWorktree $commonGitDirectoryText)
    }
    $excludePath = Join-Path $commonGitDirectory "info\exclude"
    $ignoreLines = @(
        ".agent-1c/locks/",
        ".agent-1c/runtime/",
        ".agent-1c/event-log-cursors/",
        ".agent-1c/execution-checkpoints/",
        ".agent-1c/execution-guard-generation.json",
        ".agent-1c/tools/openspec-cli/",
        ".agent-1c/snapshots/dependency-selection.json",
        ".agent-1c/snapshots/dependency-selection.json.*",
        ".agent-1c/execution-guard-generation.json.*",
        "/$script:ItlProjectPanelShortcut"
    )
    # Admission prepares this shared file before acquiring the lifecycle lock.
    # Hold its writer handle across read/append so concurrent helpers neither
    # fail on a sharing race nor append duplicate entries from a stale read.
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $excludePath))
    $stream = $null
    try {
        for ($attempt = 1; $attempt -le 40; $attempt++) {
            try {
                $stream = [IO.File]::Open($excludePath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
                break
            } catch [IO.IOException] {
                $cause = $_.Exception
                while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
                if (($cause.HResult -band 0xffff) -notin @(32, 33) -or $attempt -eq 40) { throw }
                Start-Sleep -Milliseconds 50
            }
        }
        $reader = [IO.StreamReader]::new($stream, (Get-Utf8Encoding), $true, 1024, $true)
        try { $existingText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $existingLines = @($existingText -split '\r?\n' | ForEach-Object { $_.Trim() })
        $missing = @($ignoreLines | Where-Object { $existingLines -notcontains $_ })
        if ($missing.Count -gt 0) {
            $prefix = if ($existingText.Length -gt 0 -and -not $existingText.EndsWith("`n")) { [Environment]::NewLine } else { "" }
            $bytes = (Get-Utf8Encoding).GetBytes($prefix + ($missing -join [Environment]::NewLine) + [Environment]::NewLine)
            [void]$stream.Seek(0, [IO.SeekOrigin]::End)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
    } catch {
        throw "ITL_LIFECYCLE_IGNORE_WRITE_FAILED path='$excludePath': $($_.Exception.Message) Release the writer or restore access to this Git exclude file, then repeat the original ITL command."
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Read-Agent1cLifecycleOperationRecord {
    param([string]$Path, [switch]$ExistingPublication)

    for ($attempt = 1; $attempt -le 40; $attempt++) {
        $stream = $null
        $reader = $null
        try {
            # Read one complete file generation, including an already opened old
            # generation during replacement. Windows ReplaceFile can briefly
            # hold the replacement exclusively; retry only that transport race.
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            $reader = [IO.StreamReader]::new($stream, (Get-Utf8Encoding), $true)
            return (ConvertTo-Agent1cHashtable -Object ($reader.ReadToEnd() | ConvertFrom-Json))
        } catch [IO.IOException] {
            $cause = $_.Exception
            while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
            $code = $cause.HResult -band 0xffff
            $publicationRace = $code -in @(32, 33) -or ($ExistingPublication -and $code -eq 2)
            if (-not $publicationRace -or $attempt -eq 40) { return $null }
        } catch {
            return $null
        } finally {
            if ($null -ne $reader) { $reader.Dispose() }
            elseif ($null -ne $stream) { $stream.Dispose() }
        }
        Start-Sleep -Milliseconds 50
    }
}

function Write-Agent1cLifecycleOperationRecord {
    param(
        [string]$Path,
        [System.Collections.IDictionary]$Record
    )

    Write-Utf8TextAtomic -Path $Path -Value (($Record | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
}

function Archive-StaleAgent1cLifecycleOperation {
    param([string]$Path)

    $record = Read-Agent1cLifecycleOperationRecord -Path $Path
    if ($null -eq $record -or [string]$record["status"] -cne "running") {
        return $null
    }

    $now = (Get-Date).ToString("o")
    $operationId = [string]$record["operationId"]
    if ([string]::IsNullOrWhiteSpace($operationId) -or $operationId -notmatch '^[a-fA-F0-9]{32}$') {
        $operationId = [guid]::NewGuid().ToString("N")
    }
    $record["status"] = "failed"
    $record["phase"] = "orphaned"
    $record["detail"] = "A later lifecycle operation acquired the lock after the previous owner disappeared."
    $record["updatedAt"] = $now
    $record["finishedAt"] = $now
    $record["exitCode"] = -1
    $record["errorCode"] = "LIFECYCLE_OPERATION_ORPHANED"
    $record["errorMessage"] = "The previous lifecycle owner no longer holds the lifecycle lock."

    $archivePath = Join-Path (Split-Path -Parent $Path) ("lifecycle-operation-orphaned-{0}.json" -f $operationId)
    Write-Agent1cLifecycleOperationRecord -Path $archivePath -Record $record
    return [pscustomobject]@{
        operationId = $operationId
        action = [string]$record["action"]
        phase = [string]$record["phase"]
        archivePath = $archivePath
    }
}

function Get-Agent1cLifecycleOperationLockScopes {
    param([string]$RequestedAction)

    $candidatePaths = @($script:ProjectRoot)
    if ($RequestedAction -eq "sync-dev-branches") {
        $requestVariable = Get-Variable -Name BranchSyncRequestPath -ErrorAction SilentlyContinue
        if ($null -ne $requestVariable -and $requestVariable.Value) {
            $currentScope = Get-BranchSourceSyncScope -State (Read-DevBranchState -Name $DevBranchName)
            $frozenVariable = Get-Variable -Name BranchSourceSyncFrozenScope -Scope Script -ErrorAction SilentlyContinue
            if ($null -ne $frozenVariable -and $null -ne $frozenVariable.Value) {
                if (-not (Test-BranchSourceSyncScopeEquivalent -First $frozenVariable.Value -Second $currentScope)) {
                    throw 'DEV_BRANCH_SOURCE_SYNC_REQUEST_CHANGED: repeat the original request without changing its inputs.'
                }
                $scope = $frozenVariable.Value
            } else { $scope = $currentScope }
            $candidatePaths = @($scope.states.worktreePath)
        } elseif (-not $PeerDevBranchName) {
            throw "sync-dev-branches requires -PeerDevBranchName."
        } else {
            $peerName = [string]$PeerDevBranchName
            if ($peerName.StartsWith("itldev/", [StringComparison]::OrdinalIgnoreCase)) {
                $peerName = $peerName.Substring("itldev/".Length)
            }
            $peerState = Read-DevBranchState -Name $peerName
            $candidatePaths += Get-StateValue -State $peerState -Name "worktreePath" -Default (Get-StateValue -State $peerState -Name "stateProjectRoot" -Default "")
        }
    }
    if ($RequestedAction -in @("fork-dev-branch", "refresh-dev-branch", "refresh-all-dev-branches", "lock-config-repository-objects", "repository-transfer", "release-e2e-config-repository-lock-roundtrip", "close-dev-branch", "sync-master")) {
        # A step on an approved predecessor reads neither the connected infobase nor
        # the main worktree, so it does not wait for the transfer that uses them.
        $chained = Get-Variable -Name RepositoryTransferChainAdmitted -Scope Script -ErrorAction SilentlyContinue
        if ($null -eq $chained -or -not $chained.Value) { $candidatePaths += Get-MainWorktreePath }
    }

    $seen = @{}
    $scopes = @()
    foreach ($candidatePath in $candidatePaths) {
        $resolved = Resolve-Agent1cFullPath -Path $candidatePath
        $key = $resolved.ToLowerInvariant()
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $scopes += $resolved
        }
    }
    return @($scopes | Sort-Object { $_.ToLowerInvariant() })
}

function Test-Agent1cProcessAlive {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return $false
    }
    return $null -ne (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
}

function Test-Agent1cLifecycleLockHeld {
    param([string]$WorktreePath)

    $lockPath = Get-Agent1cLifecycleLockPath -WorktreePath $WorktreePath
    $directory = Split-Path -Parent $lockPath
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $probe = $null
    try {
        $probe = [System.IO.File]::Open(
            $lockPath,
            [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::Read
        )
        return $false
    } catch [System.IO.IOException] {
        return $true
    } finally {
        if ($null -ne $probe) {
            $probe.Dispose()
        }
    }
}

function Get-Agent1cLifecycleConflictRecord {
    param([string]$WorktreePath)

    $statePath = Get-Agent1cLifecycleOperationStatePath -WorktreePath $WorktreePath
    $record = Read-Agent1cLifecycleOperationRecord -Path $statePath
    $readersPath = Join-Path (Split-Path -Parent $statePath) "lifecycle-readers"
    foreach ($readerFile in @(Get-ChildItem -LiteralPath $readersPath -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
        $reader = Read-Agent1cLifecycleOperationRecord -Path $readerFile.FullName
        if ($null -ne $reader -and (Test-Agent1cProcessAlive -ProcessId ([int]$reader["ownerPid"]))) {
            $record = $reader
            $statePath = $readerFile.FullName
            break
        }
    }
    if ($null -ne $record -and $record.Contains("ownerStatePath") -and -not [string]::IsNullOrWhiteSpace([string]$record["ownerStatePath"])) {
        $ownerStatePath = Resolve-Agent1cFullPath -Path ([string]$record["ownerStatePath"])
        $ownerRecord = Read-Agent1cLifecycleOperationRecord -Path $ownerStatePath
        if ($null -ne $ownerRecord -and [string]$ownerRecord["operationId"] -ceq [string]$record["operationId"]) {
            return [pscustomobject]@{ record = $ownerRecord; statePath = $ownerStatePath }
        }
    }
    return [pscustomobject]@{ record = $record; statePath = $statePath }
}

function Invoke-Agent1cMainWorktreeReadScope {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [int]$TimeoutSeconds = -1
    )

    Assert-Agent1cLifecycleContinuationOwner
    $mainRoot = Get-MainWorktreePath
    $lockPath = Get-Agent1cLifecycleLockPath -WorktreePath $mainRoot
    Ensure-Agent1cLifecycleLocksIgnored -WorktreePath $mainRoot
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
    $reader = $null
    $readerPath = ""
    try {
        $lease = Wait-Agent1cLockSet -RequestedAction "reset-dev-branch" -TimeoutSeconds $TimeoutSeconds -GetRequests {
            [pscustomobject]@{ worktreePath = $mainRoot; lockPath = $lockPath; share = [IO.FileShare]::ReadWrite; kind = "lifecycle" }
        }
        $reader = $lease.handles[0].stream
        Assert-Agent1cLifecycleContinuationOwner
        $readerPath = Join-Path (Split-Path -Parent $lockPath) ("lifecycle-readers/{0}.json" -f [guid]::NewGuid().ToString("N"))
        Write-Agent1cLifecycleOperationRecord -Path $readerPath -Record ([ordered]@{
            schemaVersion = 1; status = "running"; action = "reset-dev-branch"
            operationId = $script:LifecycleOperationId; ownerPid = $PID
            ownerStatePath = $script:LifecycleOperationStatePath; worktreePath = $mainRoot
        })
        & $ScriptBlock
    } finally {
        if ($readerPath) { Remove-Item -LiteralPath $readerPath -Force -ErrorAction SilentlyContinue }
        if ($null -ne $reader) { $reader.Dispose() }
    }
}

function New-Agent1cLifecycleConflictMessage {
    param(
        [string]$RequestedAction,
        [string]$WorktreePath
    )

    $conflict = Get-Agent1cLifecycleConflictRecord -WorktreePath $WorktreePath
    $record = $conflict.record
    $activeAction = if ($null -ne $record -and $record.Contains("action")) { [string]$record["action"] } else { "<unknown>" }
    $branch = if ($null -ne $record -and $record.Contains("branch")) { [string]$record["branch"] } else { "<unknown>" }
    $ownerPid = if ($null -ne $record -and $record.Contains("pid")) { [string]$record["pid"] } elseif ($null -ne $record -and $record.Contains("ownerPid")) { [string]$record["ownerPid"] } else { "<unknown>" }
    $phase = if ($null -ne $record -and $record.Contains("phase")) { [string]$record["phase"] } else { "<unknown>" }
    $startedAt = if ($null -ne $record -and $record.Contains("startedAt")) { [string]$record["startedAt"] } else { "<unknown>" }
    return "LIFECYCLE_OPERATION_CONFLICT requestedAction='$RequestedAction' activeAction='$activeAction' worktree='$WorktreePath' branch='$branch' pid='$ownerPid' phase='$phase' startedAt='$startedAt' statePath='$($conflict.statePath)'"
}

function Get-Agent1cLockWaitTimeoutSeconds {
    $raw = [string](Get-Setting -EnvName "LIFECYCLE_LOCK_TIMEOUT_SECONDS" -ConfigName "lifecycleLockTimeoutSeconds" -Default 3600)
    $value = 0
    if ($raw -notmatch '^\d+$' -or -not [int]::TryParse($raw, [ref]$value) -or $value -gt 86400) {
        throw "LIFECYCLE_LOCK_TIMEOUT_SECONDS or lifecycleLockTimeoutSeconds must be an integer between 0 and 86400."
    }
    return $value
}

function Enter-Agent1cMainReadPhase {
    # refresh-all has finished mutating master. Keep its snapshot stable while
    # branch workers run, but let a reset holding a branch finish its main reads.
    $record = $script:LifecycleOperationRecord
    $statePath = $script:LifecycleOperationStatePath
    if ($null -eq $record -or $record.action -ne 'refresh-all-dev-branches' -or
        $script:LifecycleOperationIsContinuation -or @($record.lockScopes).Count -ne 1 -or
        [string]$record.lockScopes[0] -cne $script:ProjectRoot) {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='main read phase requires the main refresh-all owner'"
    }
    Exit-Agent1cLifecycleOperation
    # A writer may enter during the handover. Until shared admission succeeds,
    # failure handling must not publish over that writer's operation record.
    $script:LifecycleOperationRecord = $null
    $script:LifecycleOperationStatePath = ''
    $lease = Wait-Agent1cLockSet -RequestedAction 'refresh-all-dev-branches' -GetRequests {
        [pscustomobject]@{ worktreePath=$script:ProjectRoot; lockPath=(Get-Agent1cLifecycleLockPath $script:ProjectRoot); share=[IO.FileShare]::ReadWrite; kind='lifecycle' }
    }
    $script:LifecycleOperationHandles = @($lease.handles)
    $script:LifecycleOperationRecord = $record
    $script:LifecycleOperationStatePath = $statePath
    $record['phase'] = 'refresh-all.read-snapshot'
    $record['detail'] = 'Shared master snapshot lease; branch resets may finish source reads.'
    Write-Agent1cLifecycleOperationRecord -Path $statePath -Record $record
}

function Wait-Agent1cLockSet {
    param(
        [string]$RequestedAction,
        [Parameter(Mandatory = $true)][scriptblock]$GetRequests,
        [int]$TimeoutSeconds = -1,
        # Optional admission evaluated while every requested lock is held. It returns
        # $null or { worktreePath, message }; a refusal releases the locks.
        [scriptblock]$Admit,
        [int]$AdmitPollSeconds = 5
    )

    if ($TimeoutSeconds -lt 0) { $TimeoutSeconds = Get-Agent1cLockWaitTimeoutSeconds }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $waitPath = Join-Path $script:ProjectRoot (".agent-1c/locks/lifecycle-waiters/{0}.json" -f [guid]::NewGuid().ToString("N"))
    $cancelPath = $waitPath + ".cancel"
    $handles = @()
    $transferred = $false
    $nextPublish = 0
    $previousStage = $script:RunStage
    $previousDetail = $script:RunStageDetail
    $previousLiveness = $script:RunLiveness
    try {
        while ($true) {
            if (Test-Path -LiteralPath $cancelPath) {
                $script:LifecycleWaitCancelled = $true
                throw "LIFECYCLE_LOCK_WAIT_CANCELLED requestedAction='$RequestedAction' waitPath='$waitPath'"
            }
            Assert-Agent1cLifecycleContinuationOwner
            # Re-resolve topology on every attempt. No partial acquisition survives
            # a failed attempt, including a runtime lease that still has MCP readers.
            $requests = @(& $GetRequests)
            $blocked = $null
            foreach ($request in $requests) {
                try {
                    $stream = [IO.File]::Open($request.lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, $request.share)
                    $handles += [pscustomobject]@{ worktreePath = $request.worktreePath; lockPath = $request.lockPath; stream = $stream }
                } catch [IO.IOException] {
                    # Only Windows sharing/lock violations mean another operation
                    # is busy. Disk, path and access failures must retain their error.
                    if (($_.Exception.HResult -band 0xffff) -notin @(32, 33)) { throw }
                    $blocked = $request
                    break
                }
            }
            $turn = if ($null -eq $blocked -and $Admit) { & $Admit } else { $null }
            if ($null -ne $turn) {
                $blocked = [pscustomobject]@{ worktreePath = $turn.worktreePath; lockPath = ''; kind = 'repository-transfer-turn' }
            }
            if ($null -eq $blocked) {
                if (Test-Path -LiteralPath $cancelPath) {
                    $script:LifecycleWaitCancelled = $true
                    throw "LIFECYCLE_LOCK_WAIT_CANCELLED requestedAction='$RequestedAction' waitPath='$waitPath'"
                }
                if (Test-Path -LiteralPath $waitPath) {
                    $script:RunStage = $previousStage
                    $script:RunStageDetail = $previousDetail
                    $script:RunLiveness = $previousLiveness
                    $script:RunTimeoutRemainingSeconds = 0
                    Write-RunStatus -Status running
                }
                $transferred = $true
                return [pscustomobject]@{ handles = @($handles); waited = (Test-Path -LiteralPath $waitPath) }
            }
            for ($index = $handles.Count - 1; $index -ge 0; $index--) { $handles[$index].stream.Dispose() }
            $handles = @()
            $conflict = if ($null -ne $turn) { [string]$turn.message }
            elseif ($blocked.kind -ceq 'repository-transfer-admission') { "another operation is entering the queue of the source infobase; lock='$($blocked.lockPath)'" }
            else { New-Agent1cLifecycleConflictMessage -RequestedAction $RequestedAction -WorktreePath $blocked.worktreePath }
            if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                if ($null -ne $turn) {
                    Set-RunFailureContext -Category 'execution-conflict' -RequiredAction 'Повторите ту же команду. Место в очереди помещения сохраняется.'
                    throw "REPOSITORY_TRANSFER_TURN_TIMEOUT timeoutSeconds='$TimeoutSeconds' $conflict"
                }
                throw "LIFECYCLE_LOCK_WAIT_TIMEOUT timeoutSeconds='$TimeoutSeconds' resource='$($blocked.kind)' $conflict"
            }
            if ($timer.ElapsedMilliseconds -ge $nextPublish) {
                $elapsed = [int][Math]::Floor($timer.Elapsed.TotalSeconds)
                $wait = [ordered]@{
                    status = "waiting"; pid = $PID; action = $RequestedAction
                    updatedAt = (Get-Date).ToString("o"); elapsedSeconds = $elapsed
                    timeoutSeconds = $TimeoutSeconds; resource = $blocked.kind
                    worktreePath = $blocked.worktreePath; lockPath = $blocked.lockPath
                    owner = $conflict; cancelPath = $cancelPath
                }
                Write-Agent1cLifecycleOperationRecord -Path $waitPath -Record $wait
                # Publish only this invocation's run status, never the holder's
                # lifecycle-operation.json (also true while waiting before entry).
                $script:RunStage = "lifecycle.waiting-lock"
                $script:RunStageDetail = "resource=$($blocked.kind); waited=${elapsed}s; $conflict; cancelPath='$cancelPath'"
                $script:RunLiveness = "waiting-lock"
                $script:RunNoProgressSeconds = 0
                $script:RunTimeoutRemainingSeconds = [Math]::Max(0, $TimeoutSeconds - $elapsed)
                Write-RunStatus -Status running
                if ($nextPublish -eq 0) { [Console]::Error.WriteLine("ITL waiting: $($script:RunStageDetail)") }
                $nextPublish = $timer.ElapsedMilliseconds + 1000
            }
            Start-Sleep -Milliseconds 200
            if ($null -ne $turn) {
                # A turn changes in minutes. Polling it as often as a file lock would
                # keep taking the locks its owner needs.
                $pause = [Math]::Min($timer.Elapsed.TotalSeconds + $AdmitPollSeconds, $TimeoutSeconds)
                while ($timer.Elapsed.TotalSeconds -lt $pause -and -not (Test-Path -LiteralPath $cancelPath)) { Start-Sleep -Milliseconds 200 }
            }
        }
    } finally {
        if (-not $transferred) {
            for ($index = $handles.Count - 1; $index -ge 0; $index--) { $handles[$index].stream.Dispose() }
        }
        Remove-Item -LiteralPath $waitPath, $cancelPath -Force -ErrorAction SilentlyContinue
        $timer.Stop()
    }
}

function Assert-Agent1cLifecycleContinuationOwner {
    if (-not $script:LifecycleOperationIsContinuation -or $null -eq $script:LifecycleOperationRecord) {
        return
    }
    if (-not (Test-Agent1cProcessAlive -ProcessId $script:LifecycleOperationOwnerPid)) {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='owner process is not running' operationId='$($script:LifecycleOperationId)' ownerPid='$($script:LifecycleOperationOwnerPid)'"
    }
    foreach ($scope in @($script:LifecycleOperationRecord["lockScopes"])) {
        if (-not (Test-Agent1cLifecycleLockHeld -WorktreePath ([string]$scope))) {
            throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='owner lock is not held' operationId='$($script:LifecycleOperationId)' ownerPid='$($script:LifecycleOperationOwnerPid)' worktree='$scope'"
        }
    }
}

function Enter-Agent1cLifecycleOperation {
    param(
        [string]$RequestedAction,
        [string]$RequestedOperationId = "",
        [int]$RequestedOwnerPid = 0,
        [switch]$Continuation
    )

    if (-not (Test-Agent1cActionRequiresLifecycleLock -RequestedAction $RequestedAction)) {
        if ($Continuation) {
            throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='read-only action cannot continue a mutating operation' action='$RequestedAction'"
        }
        return
    }

    $primaryStatePath = Get-Agent1cLifecycleOperationStatePath -WorktreePath $script:ProjectRoot
    if ($Continuation) {
        $record = Read-Agent1cLifecycleOperationRecord -Path $primaryStatePath
        if ($null -eq $record -or
            [string]::IsNullOrWhiteSpace($RequestedOperationId) -or
            [string]$record["operationId"] -cne $RequestedOperationId -or
            [string]$record["action"] -cne $RequestedAction -or
            [string]$record["status"] -cne "running" -or
            [int]$record["pid"] -ne $RequestedOwnerPid -or
            (Resolve-Agent1cFullPath -Path ([string]$record["projectRoot"])) -cne $script:ProjectRoot) {
            throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='operation record does not match' action='$RequestedAction' operationId='$RequestedOperationId' ownerPid='$RequestedOwnerPid' statePath='$primaryStatePath'"
        }

        $script:LifecycleOperationRecord = $record
        $script:LifecycleOperationStatePath = $primaryStatePath
        $script:LifecycleOperationId = $RequestedOperationId
        $script:LifecycleOperationOwnerPid = $RequestedOwnerPid
        $script:LifecycleOperationIsContinuation = $true
        Assert-Agent1cLifecycleContinuationOwner
        $script:LastProcessId = if ($record.Contains("lastProcessId")) { [int]$record["lastProcessId"] } else { 0 }
        $script:LastLogPath = if ($record.Contains("lastLogPath")) { [string]$record["lastLogPath"] } else { "" }
        $script:LastProcessMemoryLimitExceeded = $record.Contains("lastProcessMemoryLimitExceeded") -and [bool]$record["lastProcessMemoryLimitExceeded"]
        $script:LastProcessPeakWorkingSetMb = if ($record.Contains("lastProcessPeakWorkingSetMb")) { [int]$record["lastProcessPeakWorkingSetMb"] } else { 0 }
        $script:LastProcessWorkingSetLimitMb = if ($record.Contains("lastProcessWorkingSetLimitMb")) { [int]$record["lastProcessWorkingSetLimitMb"] } else { 0 }
        $record["continuationPid"] = $PID
        $record["updatedAt"] = (Get-Date).ToString("o")
        $record["phase"] = "continuation"
        $record["detail"] = "Fresh helper process continued the active operation."
        Write-Agent1cLifecycleOperationRecord -Path $primaryStatePath -Record $record
        return
    }

    if (-not [string]::IsNullOrWhiteSpace($RequestedOperationId) -or $RequestedOwnerPid -gt 0) {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='continuation arguments require OperationContinuation' action='$RequestedAction' operationId='$RequestedOperationId' ownerPid='$RequestedOwnerPid'"
    }

    $preparedScopes = @{}
    $turnWait = @{}
    $transferTicket = $null
    $admissionLock = $null
    if ((Get-Command Test-RepositoryTransferTurnRequired -CommandType Function -ErrorAction SilentlyContinue) -and
        (Test-RepositoryTransferTurnRequired -RequestedAction $RequestedAction)) {
        Register-RepositoryTransferMember
        $admissionLock = Get-RepositoryTransferAdmissionLock
        $transferTicket = Open-RepositoryTransferTicket -RequestedAction $RequestedAction
        $limits = Get-RepositoryTransferQueueLimits
        $turnWait = @{ Admit = { Get-RepositoryTransferTurnBlock -RequestedAction $RequestedAction -Ticket $transferTicket }; AdmitPollSeconds = $limits.pollSeconds }
        if ($RequestedAction -eq 'repository-transfer') { $turnWait.TimeoutSeconds = $limits.turnSeconds }
    }
    try {
        $lease = Wait-Agent1cLockSet @turnWait -RequestedAction $RequestedAction -GetRequests {
            $scopes = @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction $RequestedAction)
            foreach ($scope in $scopes) {
                $lockPath = Get-Agent1cLifecycleLockPath -WorktreePath $scope
                if (-not $preparedScopes.ContainsKey($scope)) {
                    Ensure-Agent1cLifecycleLocksIgnored -WorktreePath $scope
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
                    $preparedScopes[$scope] = $true
                }
                [pscustomobject]@{ worktreePath = $scope; lockPath = $lockPath; share = [IO.FileShare]::Read; kind = "lifecycle" }
            }
            if ($null -ne $admissionLock) { $admissionLock }
        }
    } finally {
        # The admitted operation is visible through its locks and lifecycle record.
        if ($null -ne $transferTicket) { $transferTicket.stream.Dispose() }
    }
    $handles = @($lease.handles)
    $scopes = @($handles | ForEach-Object { $_.worktreePath } | Select-Object -Unique)
    $script:LifecycleOperationHandles = $handles

    $recoveredOperation = Archive-StaleAgent1cLifecycleOperation -Path $primaryStatePath
    $now = (Get-Date).ToString("o")
    $branch = ""
    if (Test-Path -LiteralPath (Join-Path $script:ProjectRoot ".git") -ErrorAction SilentlyContinue) {
        try { $branch = Get-CurrentBranch } catch { $branch = "" }
    }
    $operationIdValue = [guid]::NewGuid().ToString("N")
    $record = [ordered]@{
        schemaVersion = 1
        status = "running"
        operationId = $operationIdValue
        action = $RequestedAction
        projectRoot = $script:ProjectRoot
        worktreePath = $script:ProjectRoot
        branch = $branch
        lockScopes = @($scopes)
        pid = $PID
        launcherPid = $script:LauncherPid
        continuationPid = 0
        startedAt = $now
        updatedAt = $now
        finishedAt = $null
        phase = "acquired"
        detail = "Lifecycle operation locks acquired."
        lastProcessId = 0
        lastLogPath = ""
        lastProcessMemoryLimitExceeded = $false
        lastProcessPeakWorkingSetMb = 0
        lastProcessWorkingSetLimitMb = 0
        exitCode = $null
        errorCode = ""
        errorMessage = ""
        activeVanessaRun = $null
        recoveredOperationId = $(if ($null -ne $recoveredOperation) { [string]$recoveredOperation.operationId } else { "" })
        recoveredOperationArchivePath = $(if ($null -ne $recoveredOperation) { [string]$recoveredOperation.archivePath } else { "" })
    }

    $script:LifecycleOperationHandles = @($handles)
    $script:LifecycleOperationRecord = $record
    $script:LifecycleOperationStatePath = $primaryStatePath
    $script:LifecycleOperationId = $operationIdValue
    $script:LifecycleOperationOwnerPid = $PID
    Write-Agent1cLifecycleOperationRecord -Path $primaryStatePath -Record $record
    if ($null -ne $admissionLock) {
        @($handles | Where-Object { $_.lockPath -ceq $admissionLock.lockPath }) | ForEach-Object { $_.stream.Dispose() }
        $handles = @($handles | Where-Object { $_.lockPath -cne $admissionLock.lockPath })
        $script:LifecycleOperationHandles = $handles
    }
    foreach ($scope in $scopes) {
        if ($scope -ceq $script:ProjectRoot) {
            continue
        }
        $holder = [ordered]@{
            schemaVersion = 1
            status = "running"
            role = "holder"
            operationId = $operationIdValue
            action = $RequestedAction
            projectRoot = $script:ProjectRoot
            worktreePath = $scope
            branch = $branch
            lockScopes = @($scopes)
            ownerPid = $PID
            ownerStatePath = $primaryStatePath
            startedAt = $now
            updatedAt = $now
            finishedAt = $null
            phase = "acquired"
            detail = "Secondary lifecycle operation lock held."
        }
        Write-Agent1cLifecycleOperationRecord -Path (Get-Agent1cLifecycleOperationStatePath -WorktreePath $scope) -Record $holder
    }
}

function Update-Agent1cLifecycleOperationStage {
    param(
        [string]$Stage,
        [string]$Detail = ""
    )

    if ($null -eq $script:LifecycleOperationRecord -or [string]::IsNullOrWhiteSpace($script:LifecycleOperationStatePath)) {
        return
    }
    Assert-Agent1cLifecycleContinuationOwner
    $record = Read-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath
    if ($null -eq $record -or [string]$record["operationId"] -cne $script:LifecycleOperationId) {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='operation record disappeared or changed' operationId='$($script:LifecycleOperationId)' statePath='$($script:LifecycleOperationStatePath)'"
    }
    $record["phase"] = $Stage
    $record["detail"] = $Detail
    $record["updatedAt"] = (Get-Date).ToString("o")
    $record["lastProcessId"] = $script:LastProcessId
    $record["lastLogPath"] = $(if ($script:LastLogPath) { [string]$script:LastLogPath } else { "" })
    $record["lastProcessMemoryLimitExceeded"] = [bool]$script:LastProcessMemoryLimitExceeded
    $record["lastProcessPeakWorkingSetMb"] = [int]$script:LastProcessPeakWorkingSetMb
    $record["lastProcessWorkingSetLimitMb"] = [int]$script:LastProcessWorkingSetLimitMb
    if ($script:LifecycleOperationIsContinuation) {
        $record["continuationPid"] = $PID
    }
    $script:LifecycleOperationRecord = $record
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
}

function Publish-Agent1cLifecycleOperationProcessEvidence {
    if ($null -eq $script:LifecycleOperationRecord -or [string]::IsNullOrWhiteSpace($script:LifecycleOperationStatePath)) {
        return
    }
    Assert-Agent1cLifecycleContinuationOwner
    $record = Read-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath
    if ($null -eq $record -or [string]$record["operationId"] -cne $script:LifecycleOperationId) {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='operation record disappeared or changed' operationId='$($script:LifecycleOperationId)' statePath='$($script:LifecycleOperationStatePath)'"
    }
    $record["updatedAt"] = (Get-Date).ToString("o")
    $record["lastProcessId"] = $script:LastProcessId
    $record["lastLogPath"] = $(if ($script:LastLogPath) { [string]$script:LastLogPath } else { "" })
    $record["lastProcessMemoryLimitExceeded"] = [bool]$script:LastProcessMemoryLimitExceeded
    $record["lastProcessPeakWorkingSetMb"] = [int]$script:LastProcessPeakWorkingSetMb
    $record["lastProcessWorkingSetLimitMb"] = [int]$script:LastProcessWorkingSetLimitMb
    if ($script:LifecycleOperationIsContinuation) {
        $record["continuationPid"] = $PID
    }
    $script:LifecycleOperationRecord = $record
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
}

function Complete-Agent1cLifecycleOperation {
    param(
        [ValidateSet("succeeded", "failed", "cancelled")]
        [string]$Status,
        [int]$ExitCode,
        [string]$ErrorMessage = ""
    )

    if ($script:LifecycleOperationTerminalWrittenByContinuation -or
        $null -eq $script:LifecycleOperationRecord -or
        [string]::IsNullOrWhiteSpace($script:LifecycleOperationStatePath)) {
        return
    }
    $record = Read-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath
    if ($null -eq $record -or [string]$record["operationId"] -cne $script:LifecycleOperationId) {
        return
    }
    $now = (Get-Date).ToString("o")
    $record["status"] = $Status
    $record["updatedAt"] = $now
    $record["finishedAt"] = $now
    $record["phase"] = $(if ($Status -eq "succeeded") { "complete" } elseif ($Status -eq "cancelled") { "cancelled" } else { "failed" })
    $record["detail"] = $(if ($Status -eq "succeeded") { "Lifecycle operation completed." } elseif ($Status -eq "cancelled") { "Lifecycle operation cancelled by developer." } else { $ErrorMessage })
    $record["lastProcessId"] = $script:LastProcessId
    $record["lastLogPath"] = $(if ($script:LastLogPath) { [string]$script:LastLogPath } else { "" })
    $record["lastProcessMemoryLimitExceeded"] = [bool]$script:LastProcessMemoryLimitExceeded
    $record["lastProcessPeakWorkingSetMb"] = [int]$script:LastProcessPeakWorkingSetMb
    $record["lastProcessWorkingSetLimitMb"] = [int]$script:LastProcessWorkingSetLimitMb
    $record["exitCode"] = $ExitCode
    $record["errorCode"] = $(
        if ($Status -ne "failed") {
            ""
        } elseif ($ErrorMessage -match '^(DESIGNER_MEMORY_LIMIT_EXCEEDED|DESIGNER_MEMORY_MONITOR_FAILED)\b') {
            $Matches[1]
        } else {
            "LIFECYCLE_OPERATION_FAILED"
        }
    )
    $record["errorMessage"] = $ErrorMessage
    if ($script:LifecycleOperationIsContinuation) {
        $record["continuationPid"] = $PID
    }
    $script:LifecycleOperationRecord = $record
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record

    foreach ($scope in @($record["lockScopes"])) {
        $scopePath = Resolve-Agent1cFullPath -Path ([string]$scope)
        if ($scopePath -ceq $script:ProjectRoot) {
            continue
        }
        $holderPath = Get-Agent1cLifecycleOperationStatePath -WorktreePath $scopePath
        $holder = Read-Agent1cLifecycleOperationRecord -Path $holderPath
        if ($null -ne $holder -and [string]$holder["operationId"] -ceq $script:LifecycleOperationId) {
            $holder["status"] = $Status
            $holder["updatedAt"] = $now
            $holder["finishedAt"] = $now
            $holder["phase"] = $record["phase"]
            $holder["detail"] = $record["detail"]
            Write-Agent1cLifecycleOperationRecord -Path $holderPath -Record $holder
        }
    }
}

function Publish-Agent1cVanessaRunEvidence {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][Alias("TestPort")][int[]]$TestPorts,
        [Parameter(Mandatory = $true)][string]$RunParamsPath
    )

    $targetInfoBasePath = Resolve-Agent1cFullPath -Path ([string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default ""))
    $managerInfoBasePath = Resolve-Agent1cFullPath -Path ([string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default $targetInfoBasePath))
    $paramsPath = Resolve-Agent1cFullPath -Path $RunParamsPath
    $ports = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
    if (-not $managerInfoBasePath -or -not $targetInfoBasePath -or -not $paramsPath -or $ports.Count -eq 0 -or
        $null -eq $script:LifecycleOperationRecord -or [string]::IsNullOrWhiteSpace($script:LifecycleOperationId)) {
        throw "ITL_VANESSA_RUN_EVIDENCE_INVALID: exact lifecycle operation, infobase, VAParams path, and positive TestClient ports are required."
    }
    $evidence = [pscustomobject][ordered]@{
        schemaVersion = 2
        operationId = $script:LifecycleOperationId
        ownerPid = $script:LifecycleOperationOwnerPid
        processId = $PID
        projectRoot = $script:ProjectRoot
        infoBasePath = $managerInfoBasePath
        testClientInfoBasePath = $targetInfoBasePath
        runParamsPath = $paramsPath
        testPorts = @($ports)
        publishedAt = (Get-Date).ToString("o")
    }
    $record = Read-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath
    if ($null -eq $record -or [string]$record["operationId"] -cne $script:LifecycleOperationId -or
        [string]$record["status"] -cne "running") {
        throw "LIFECYCLE_OPERATION_CONTINUATION_INVALID reason='cannot publish Vanessa run evidence' operationId='$($script:LifecycleOperationId)'"
    }
    $record["activeVanessaRun"] = $evidence
    $record["updatedAt"] = (Get-Date).ToString("o")
    $script:LifecycleOperationRecord = $record
    $script:ActiveVanessaRunEvidence = $evidence
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
    if (-not [string]::IsNullOrWhiteSpace($RunStatusPath)) {
        Write-RunStatus -Status "running"
    }
}

function Clear-Agent1cVanessaRunEvidence {
    if ($null -eq $script:ActiveVanessaRunEvidence) { return }
    $record = Read-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath
    if ($null -ne $record -and [string]$record["operationId"] -ceq $script:LifecycleOperationId -and
        [string]$record["status"] -ceq "running") {
        $record["activeVanessaRun"] = $null
        $record["updatedAt"] = (Get-Date).ToString("o")
        $script:LifecycleOperationRecord = $record
        Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
    }
    $script:ActiveVanessaRunEvidence = $null
    if (-not [string]::IsNullOrWhiteSpace($RunStatusPath)) {
        Write-RunStatus -Status "running"
    }
}

function Exit-Agent1cLifecycleOperation {
    for ($index = $script:LifecycleOperationHandles.Count - 1; $index -ge 0; $index--) {
        try { $script:LifecycleOperationHandles[$index].stream.Dispose() } catch {}
    }
    $script:LifecycleOperationHandles = @()
}

function Get-Agent1cExecutionInputFingerprint {
    param([Parameter(Mandatory = $true)][object[]]$Admissions)

    $head = ''
    if (Test-Path -LiteralPath (Join-Path $script:ProjectRoot '.git') -ErrorAction SilentlyContinue) {
        # Fresh initialization creates the repository before its first source
        # dump commit. Its unborn branch is a valid, stable execution input;
        # retain the symbolic branch so a concurrent branch change is detected.
        if (Test-GitHasAnyCommit) {
            $head = Get-CurrentCommit
        } else {
            $headBranch = Get-GitHeadBranch
            if (-not $headBranch) { throw 'EXECUTION_PHASE_HEAD_UNAVAILABLE' }
            $head = 'unborn:' + $headBranch
        }
    }
    $environmentPath = Join-Path $script:ProjectRoot '.dev.env'
    $environmentHash = $(if (Test-Path -LiteralPath $environmentPath -PathType Leaf) {
        (Get-FileHash -LiteralPath $environmentPath -Algorithm SHA256).Hash.ToLowerInvariant()
    } else { 'missing' })
    $targets = @($Admissions | ForEach-Object {
        $kind = [string](Get-StateValue -State $_ -Name 'infoBaseKind' -Default '')
        $path = [string](Get-StateValue -State $_ -Name 'infoBasePath' -Default '')
        if ($kind -eq 'file') { $path = Resolve-Agent1cFullPath -Path $path }
        ($kind.ToLowerInvariant() + '|' + $path.Trim().TrimEnd('/','\').ToLowerInvariant())
    } | Sort-Object -Unique)
    $text = ([ordered]@{schemaVersion=1;projectRoot=$script:ProjectRoot;head=$head;environmentSha256=$environmentHash;targets=$targets} | ConvertTo-Json -Depth 5 -Compress)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject]@{digest=$digest;head=$head;environmentSha256=$environmentHash;targets=$targets}
}

function Suspend-Agent1cLifecycleOperationForExecutionWait {
    param([Parameter(Mandatory = $true)][object[]]$Admissions, [Parameter(Mandatory = $true)][string]$Purpose)

    $continuationVariable = Get-Variable -Name LifecycleOperationIsContinuation -Scope Script -ErrorAction SilentlyContinue
    $handlesVariable = Get-Variable -Name LifecycleOperationHandles -Scope Script -ErrorAction SilentlyContinue
    $recordVariable = Get-Variable -Name LifecycleOperationRecord -Scope Script -ErrorAction SilentlyContinue
    $isContinuation = $null -ne $continuationVariable -and [bool]$continuationVariable.Value
    $handles = @($(if ($null -ne $handlesVariable) { $handlesVariable.Value }))
    $recordValue = $(if ($null -ne $recordVariable) { $recordVariable.Value } else { $null })
    if ($isContinuation -or $handles.Count -eq 0 -or $null -eq $recordValue) {
        return [pscustomobject]@{suspended=$false;fingerprint=$null}
    }
    $record = $recordValue
    $scopes = @($record.lockScopes)
    $fingerprint = Get-Agent1cExecutionInputFingerprint -Admissions $Admissions
    $checkpointId = [guid]::NewGuid().ToString('N')
    $checkpointPath = Join-Path $script:ProjectRoot ('.agent-1c/execution-checkpoints/' + $checkpointId + '.json')
    $checkpoint = [ordered]@{
        schemaVersion=1;checkpointId=$checkpointId;operationId=$script:LifecycleOperationId
        action=[string]$record.action;purpose=$Purpose;projectRoot=$script:ProjectRoot
        lockScopes=$scopes;fingerprint=$fingerprint;status='waiting-for-base'
        createdAt=[DateTime]::UtcNow.ToString('o');updatedAt=[DateTime]::UtcNow.ToString('o')
    }
    Write-Agent1cLifecycleOperationRecord -Path $checkpointPath -Record $checkpoint
    $record['status'] = 'waiting-execution'
    $record['phase'] = 'execution.waiting-for-base'
    $record['detail'] = "purpose='$Purpose' checkpoint='$checkpointPath'"
    $record['updatedAt'] = (Get-Date).ToString('o')
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
    Exit-Agent1cLifecycleOperation
    return [pscustomobject]@{suspended=$true;record=$record;statePath=$script:LifecycleOperationStatePath
        scopes=$scopes;fingerprint=$fingerprint;checkpoint=$checkpoint;checkpointPath=$checkpointPath}
}

function Resume-Agent1cLifecycleOperationAfterExecutionWait {
    param([Parameter(Mandatory = $true)][object]$Checkpoint, [Parameter(Mandatory = $true)][object[]]$Admissions)

    if (-not [bool]$Checkpoint.suspended) { return }
    $lease = Wait-Agent1cLockSet -RequestedAction ([string]$Checkpoint.record.action) -GetRequests {
        foreach ($scope in @($Checkpoint.scopes)) {
            $lockPath = Get-Agent1cLifecycleLockPath -WorktreePath ([string]$scope)
            Ensure-Agent1cLifecycleLocksIgnored -WorktreePath ([string]$scope)
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
            [pscustomobject]@{worktreePath=[string]$scope;lockPath=$lockPath;share=[IO.FileShare]::Read;kind='lifecycle'}
        }
    }
    $script:LifecycleOperationHandles = @($lease.handles)
    $fresh = Get-Agent1cExecutionInputFingerprint -Admissions $Admissions
    if ([string]$fresh.digest -cne [string]$Checkpoint.fingerprint.digest) {
        Exit-Agent1cLifecycleOperation
        $Checkpoint.checkpoint['status'] = 'input-changed'
        $Checkpoint.checkpoint['updatedAt'] = [DateTime]::UtcNow.ToString('o')
        $Checkpoint.checkpoint['freshFingerprint'] = $fresh
        Write-Agent1cLifecycleOperationRecord -Path $Checkpoint.checkpointPath -Record $Checkpoint.checkpoint
        throw "EXECUTION_PHASE_INPUT_CHANGED checkpoint='$($Checkpoint.checkpointPath)'"
    }
    $record = $Checkpoint.record
    $record['status'] = 'running'
    $record['phase'] = 'execution.running'
    $record['detail'] = "purpose='$($Checkpoint.checkpoint.purpose)' checkpoint='$($Checkpoint.checkpointPath)'"
    $record['updatedAt'] = (Get-Date).ToString('o')
    $script:LifecycleOperationRecord = $record
    $script:LifecycleOperationStatePath = [string]$Checkpoint.statePath
    Write-Agent1cLifecycleOperationRecord -Path $script:LifecycleOperationStatePath -Record $record
    $Checkpoint.checkpoint['status'] = 'resumed'
    $Checkpoint.checkpoint['updatedAt'] = [DateTime]::UtcNow.ToString('o')
    Write-Agent1cLifecycleOperationRecord -Path $Checkpoint.checkpointPath -Record $Checkpoint.checkpoint
}

function Get-Agent1cLifecycleOperationStatus {
    # The recorded operation of one folder and whether its owner still holds the lock.
    param([Parameter(Mandatory)][string]$WorktreePath)

    $statePath = Get-Agent1cLifecycleOperationStatePath -WorktreePath $WorktreePath
    $record = Read-Agent1cLifecycleOperationRecord -Path $statePath
    if ($null -eq $record) { return $null }
    if ($record.Contains("ownerStatePath") -and -not [string]::IsNullOrWhiteSpace([string]$record["ownerStatePath"])) {
        $ownerStatePath = Resolve-Agent1cFullPath -Path ([string]$record["ownerStatePath"])
        $ownerRecord = Read-Agent1cLifecycleOperationRecord -Path $ownerStatePath
        if ($null -ne $ownerRecord -and [string]$ownerRecord["operationId"] -ceq [string]$record["operationId"]) {
            $record = $ownerRecord
            $statePath = $ownerStatePath
        }
    }
    $status = [string]$record["status"]
    if ($status -eq "running") {
        $activeScope = if ($record.Contains("worktreePath")) { [string]$record["worktreePath"] } else { $WorktreePath }
        if (-not (Test-Agent1cLifecycleLockHeld -WorktreePath $activeScope)) { $status = "orphaned" }
    }
    return [pscustomobject]@{ status = $status; record = $record; statePath = $statePath }
}

function Write-Agent1cLifecycleOperationStatusLines {
    $waitersRoot = Join-Path $script:ProjectRoot ".agent-1c/locks/lifecycle-waiters"
    foreach ($file in @(Get-ChildItem -LiteralPath $waitersRoot -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
        $waiter = Read-Agent1cLifecycleOperationRecord -Path $file.FullName
        if ($null -ne $waiter -and (Test-Agent1cProcessAlive -ProcessId ([int]$waiter["pid"]))) {
            Write-Host "Lifecycle waiter: action=$($waiter.action), pid=$($waiter.pid), waited=$($waiter.elapsedSeconds)s, resource=$($waiter.resource), owner=$($waiter.owner), cancelPath=$($waiter.cancelPath)"
        }
    }
    $operation = Get-Agent1cLifecycleOperationStatus -WorktreePath $script:ProjectRoot
    if ($null -eq $operation) {
        Write-Host "Lifecycle operation: none"
        return
    }
    $record = $operation.record
    $status = $operation.status
    $activeAction = if ($record.Contains("action")) { [string]$record["action"] } else { "<unknown>" }
    $ownerPid = if ($record.Contains("pid")) { [string]$record["pid"] } elseif ($record.Contains("ownerPid")) { [string]$record["ownerPid"] } else { "<unknown>" }
    $phase = if ($record.Contains("phase")) { [string]$record["phase"] } else { "<unknown>" }
    Write-Host "Lifecycle operation: $status (action=$activeAction, pid=$ownerPid, phase=$phase)"
    Write-Host "Lifecycle operation state: $($operation.statePath)"
}

function Import-DotEnv {
    param(
        [string]$Path,
        [switch]$Overwrite
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    foreach ($line in Read-Utf8Lines -Path $Path) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) {
            continue
        }
        $idx = $trimmed.IndexOf("=")
        if ($idx -lt 1) {
            continue
        }

        $name = $trimmed.Substring(0, $idx).Trim()
        $value = $trimmed.Substring($idx + 1).Trim()
        if (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'"))) {
            $value = $value.Substring(1, $value.Length - 2)
        }

        if ($Overwrite -or -not [Environment]::GetEnvironmentVariable($name, "Process")) {
            [Environment]::SetEnvironmentVariable($name, $value, "Process")
        }
    }
}

function Read-ProjectConfig {
    if (Test-Path -LiteralPath $script:ConfigPath) {
        $script:Config = Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json
    } else {
        $script:Config = [pscustomobject]@{}
    }
}

function Get-ConfigValue {
    param(
        [string]$Path,
        [object]$Default = $null
    )

    $node = $script:Config
    foreach ($part in $Path.Split(".")) {
        if ($null -eq $node) {
            return $Default
        }

        $prop = $node.PSObject.Properties[$part]
        if ($null -eq $prop) {
            return $Default
        }

        $node = $prop.Value
    }

    if ($null -eq $node) {
        return $Default
    }
    if ($node -is [string] -and $node -eq "") {
        return $Default
    }

    return $node
}

function Get-EnvValue {
    param(
        [string]$Name,
        [object]$Default = $null
    )

    $value = [Environment]::GetEnvironmentVariable($Name, "Process")
    if ($value) {
        return $value
    }

    $prefixedName = "AGENT_1C_$Name"
    $value = [Environment]::GetEnvironmentVariable($prefixedName, "Process")
    if ($value) {
        return $value
    }

    return $Default
}

function Get-ItlOwnPatchSha256 {
    # Identity of the edits between two commits or trees, without line positions:
    # it stays the same when only other content around the edits changes.
    param([Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To, [Parameter(Mandatory)][string[]]$PathSpec, [Parameter(Mandatory)][string]$WorkRoot)
    $git = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    New-Item -ItemType Directory -Force -Path $WorkRoot | Out-Null
    $path = Join-Path $WorkRoot ('delta-' + [guid]::NewGuid().ToString('N') + '.patch')
    try {
        $diff = Invoke-ItlNativeProcessCapture -FilePath $git -Arguments (@(
            '-C', $script:ProjectRoot, '-c', 'core.quotepath=false', 'diff', '--no-ext-diff', '--no-textconv', '--no-color', '--no-renames',
            '--unified=0', '--binary', "--output=$path", $From, $To, '--'
        ) + $PathSpec) -TimeoutSeconds 120
        if ($diff.exitCode -ne 0 -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "OWN_CHANGES_UNREADABLE: Git could not list the branch changes since $From. $($diff.stderr)"
        }
        # Latin-1 keeps every source byte distinct; content lines never start with these headers.
        $latin = [Text.Encoding]::GetEncoding(28591)
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            foreach ($line in [IO.File]::ReadLines($path, $latin)) {
                if ($line.StartsWith('index ', [StringComparison]::Ordinal) -or $line.StartsWith('@@ ', [StringComparison]::Ordinal)) { continue }
                $bytes = $latin.GetBytes($line + "`n")
                [void]$sha.TransformBlock($bytes, 0, $bytes.Length, $null, 0)
            }
            [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
            return [BitConverter]::ToString($sha.Hash).Replace('-', '').ToLowerInvariant()
        } finally { $sha.Dispose() }
    } finally {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
}

function Get-Setting {
    param(
        [string]$EnvName,
        [string]$ConfigName,
        [object]$Default = $null
    )

    $value = Get-EnvValue -Name $EnvName
    if ($value) {
        return $value
    }

    return Get-ConfigValue -Path $ConfigName -Default $Default
}

function Get-DesignerMaxWorkingSetMb {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_MAX_WORKING_SET_MB" `
        -ConfigName "designerMaxWorkingSetMb" `
        -Default 10240
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 0 -or
        $parsed -gt 1048576) {
        throw "DESIGNER_MAX_WORKING_SET_MB or project.designerMaxWorkingSetMb must be an integer between 0 and 1048576. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerOperationTimeoutSeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_OPERATION_TIMEOUT_SECONDS" `
        -ConfigName "designerOperationTimeoutSeconds" `
        -Default 3600
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 1 -or
        $parsed -gt 86400) {
        throw "DESIGNER_OPERATION_TIMEOUT_SECONDS or project.designerOperationTimeoutSeconds must be an integer between 1 and 86400. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerCompletionProbeTimeoutSeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_COMPLETION_PROBE_TIMEOUT_SECONDS" `
        -ConfigName "designerCompletionProbeTimeoutSeconds" `
        -Default 30
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 5 -or
        $parsed -gt 300) {
        throw "DESIGNER_COMPLETION_PROBE_TIMEOUT_SECONDS or project.designerCompletionProbeTimeoutSeconds must be an integer between 5 and 300. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerDumpArtifactScanTimeoutSeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_DUMP_ARTIFACT_SCAN_TIMEOUT_SECONDS" `
        -ConfigName "designerDumpArtifactScanTimeoutSeconds" `
        -Default 600
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 5 -or
        $parsed -gt 3600) {
        throw "DESIGNER_DUMP_ARTIFACT_SCAN_TIMEOUT_SECONDS or project.designerDumpArtifactScanTimeoutSeconds must be an integer between 5 and 3600. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerStallWarningSeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_STALL_WARNING_SECONDS" `
        -ConfigName "designerStallWarningSeconds" `
        -Default 300
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 30 -or
        $parsed -gt 86400) {
        throw "DESIGNER_STALL_WARNING_SECONDS or project.designerStallWarningSeconds must be an integer between 30 and 86400. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerStallTimeoutSeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_STALL_TIMEOUT_SECONDS" `
        -ConfigName "designerStallTimeoutSeconds" `
        -Default 600
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 60 -or
        $parsed -gt 86400) {
        throw "DESIGNER_STALL_TIMEOUT_SECONDS or project.designerStallTimeoutSeconds must be an integer between 60 and 86400. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-DesignerDumpStabilitySeconds {
    $rawValue = Get-Setting `
        -EnvName "DESIGNER_DUMP_STABILITY_SECONDS" `
        -ConfigName "designerDumpStabilitySeconds" `
        -Default 5
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ($text -notmatch '^\d+$' -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 0 -or
        $parsed -gt 300) {
        throw "DESIGNER_DUMP_STABILITY_SECONDS or project.designerDumpStabilitySeconds must be an integer between 0 and 300. Actual: '$rawValue'."
    }
    return $parsed
}

function Get-CompletionPostExitTimeoutSeconds {
    $rawValue = Get-Setting `
        -EnvName "COMPLETION_POST_EXIT_TIMEOUT_SECONDS" `
        -ConfigName "completionPostExitTimeoutSeconds" `
        -Default 60
    $text = ([string]$rawValue).Trim()
    $parsed = 0
    if ([string]::IsNullOrWhiteSpace($text) -or
        -not [int]::TryParse($text, [ref]$parsed) -or
        $parsed -lt 1 -or
        $parsed -gt 300) {
        throw "COMPLETION_POST_EXIT_TIMEOUT_SECONDS or project.completionPostExitTimeoutSeconds must be an integer between 1 and 300. Actual: '$rawValue'."
    }
    return $parsed
}

function Write-DesignerMemoryLimitStatusLine {
    $limitMb = Get-DesignerMaxWorkingSetMb
    if ($limitMb -eq 0) {
        Write-Host "Designer memory limit: disabled"
        return
    }
    Write-Host "Designer memory limit: $limitMb MB per automated process"
}

function ConvertTo-BoolSetting {
    param(
        [AllowNull()][object]$Value,
        [bool]$Default = $false
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return $Default
    }

    if ($Value -is [bool]) {
        return [bool]$Value
    }

    $text = ([string]$Value).Trim().ToLowerInvariant()
    $yesMarker = -join ([char[]](0x0434, 0x0430))
    $noMarker = -join ([char[]](0x043D, 0x0435, 0x0442))
    if (@("1", "true", "yes", "y", "on", $yesMarker) -contains $text) {
        return $true
    }
    if (@("0", "false", "no", "n", "off", $noMarker) -contains $text) {
        return $false
    }

    throw "Invalid boolean setting value: $Value"
}

function ConvertTo-DependencyMode {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return "workflow"
    }

    $text = ([string]$Value).Trim().ToLowerInvariant()
    if ($text -in @('workflow','fresh','latest','locked','pinned')) { return 'workflow' }
    throw "Invalid dependency policy: $Value. Use workflow; legacy fresh/locked inputs are migration aliases."
}

function ConvertTo-BaseConfigurationVersion {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return "PM5"
    }

    $text = ([string]$Value).Trim().ToUpperInvariant()
    if ($text -eq "PM4" -or $text -eq "PM5") {
        return $text
    }

    throw "Invalid base configuration version: $Value. Use PM4 or PM5."
}

function ConvertTo-Agent1cHashtable {
    param([AllowNull()][object]$Object)

    $hash = [ordered]@{}
    if ($null -eq $Object) {
        return $hash
    }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) {
            $hash[$key] = $Object[$key]
        }
        return $hash
    }
    foreach ($property in $Object.PSObject.Properties) {
        $hash[$property.Name] = $property.Value
    }
    return $hash
}

function Require-Value {
    param(
        [string]$Name,
        [object]$Value
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        throw "Required value is missing: $Name"
    }

    return $Value
}

function Resolve-ProjectPath {
    param([string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return (Resolve-Agent1cFullPath -Path $Path)
    }
    return (Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot $Path))
}

function Get-ItlSharedArtifactCacheRoot {
    $override = [Environment]::GetEnvironmentVariable("ITL_ARTIFACT_CACHE_ROOT")
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        return (Resolve-Agent1cFullPath -Path ([Environment]::ExpandEnvironmentVariables($override.Trim())))
    }

    $localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        throw "LOCALAPPDATA is required for the ITL immutable artifact cache."
    }
    return (Join-Path $localAppData "ITL\artifacts")
}

function ConvertTo-ItlArtifactCacheSegment {
    param(
        [Parameter(Mandatory = $true)][string]$Value,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $segment = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($segment) -or $segment -in @(".", "..") -or
        $segment.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
        $segment.Contains("\") -or $segment.Contains("/")) {
        throw "ITL_ARTIFACT_CACHE_SEGMENT_INVALID: $Name='$Value'."
    }
    return $segment
}

function Get-ItlSharedArtifactDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Family,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$Sha256
    )

    $familySegment = ConvertTo-ItlArtifactCacheSegment -Value $Family -Name "family"
    $versionSegment = ConvertTo-ItlArtifactCacheSegment -Value $Version -Name "version"
    $hash = $Sha256.Trim().ToLowerInvariant()
    if ($hash -notmatch '^[a-f0-9]{64}$') {
        throw "ITL_ARTIFACT_CACHE_SHA256_INVALID: family='$Family' version='$Version' sha256='$Sha256'."
    }
    return (Join-Path (Join-Path (Join-Path (Get-ItlSharedArtifactCacheRoot) $familySegment) $versionSegment) $hash)
}

function Get-ItlSharedArtifactPath {
    param(
        [Parameter(Mandatory = $true)][string]$Family,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$Sha256,
        [Parameter(Mandatory = $true)][string]$AssetName
    )

    $assetSegment = ConvertTo-ItlArtifactCacheSegment -Value $AssetName -Name "assetName"
    return (Join-Path (Get-ItlSharedArtifactDirectory -Family $Family -Version $Version -Sha256 $Sha256) $assetSegment)
}

function Test-ItlPathUnderSharedArtifactCache {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        $resolvedPath = Resolve-Agent1cFullPath -Path $Path
        $cacheRoot = (Resolve-Agent1cFullPath -Path (Get-ItlSharedArtifactCacheRoot)).TrimEnd("\", "/")
    } catch {
        return $false
    }
    return [string]::Equals($resolvedPath, $cacheRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
        $resolvedPath.StartsWith(($cacheRoot + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-ItlSharedArtifactPhysicalDirectory {
    param([string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        return ($item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))
    } catch {
        return $false
    }
}

function Test-ItlSharedArtifactEntryPath {
    param([string]$Path)
    if (-not (Test-ItlPathUnderSharedArtifactCache -Path $Path)) { return $false }
    try {
        $cacheRoot = (Resolve-Agent1cFullPath -Path (Get-ItlSharedArtifactCacheRoot)).TrimEnd("\", "/")
        return -not [string]::Equals((Resolve-Agent1cFullPath -Path $Path).TrimEnd("\", "/"), $cacheRoot, [StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Set-ItlSharedArtifactLastUsed {
    param([string]$Path)
    # The entry directory's own write time is the usage signal for owner
    # retention; it adds no file to an immutable payload.
    try {
        if ((Test-ItlSharedArtifactEntryPath -Path $Path) -and (Test-ItlSharedArtifactPhysicalDirectory -Path $Path)) {
            [IO.Directory]::SetLastWriteTimeUtc($Path, [DateTime]::UtcNow)
        }
    } catch {
        # Usage time only steers retention; a concurrent writer may own the entry.
    }
}

function Remove-ItlSharedArtifactEntry {
    param([Parameter(Mandatory = $true)][string]$Path)

    # Owners decide eligibility; this only removes safely. The atomic rename is
    # the in-use probe: Windows refuses it while any process holds a handle,
    # an image or a working directory inside the entry. Links are never followed.
    if (-not (Test-ItlSharedArtifactEntryPath -Path $Path) -or -not (Test-ItlSharedArtifactPhysicalDirectory -Path $Path)) { return $false }
    $retired = Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath($Path))) ('.retire-' + [guid]::NewGuid().ToString('N'))
    try { [IO.Directory]::Move($Path, $retired) } catch { return $false }
    return (Remove-ItlSharedArtifactRetiredEntry -Path $retired)
}

function Remove-ItlSharedArtifactRetiredEntry {
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        if (-not (Test-ItlSharedArtifactEntryPath -Path $Path) -or -not (Test-ItlSharedArtifactPhysicalDirectory -Path $Path) -or
            [IO.Path]::GetFileName($Path) -cnotmatch '^\.retire-[a-f0-9]{32}$') { return $false }
        $pending = [Collections.Generic.Stack[string]]::new()
        $pending.Push($Path)
        while ($pending.Count -gt 0) {
            foreach ($item in @(Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop)) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
                if ($item.PSIsContainer) { $pending.Push($item.FullName) }
            }
        }
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        return $true
    } catch {
        # Nothing references a retired name; a later owner run retries it.
        return $false
    }
}

function Test-ItlPathUnderManagedProjectTools {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try { $resolvedPath = Resolve-Agent1cFullPath -Path $Path } catch { return $false }

    $projectRoots = [System.Collections.Generic.List[string]]::new()
    if ($script:ProjectRoot) { $projectRoots.Add((Resolve-Agent1cFullPath -Path $script:ProjectRoot)) }
    if ($script:ProjectRoot -and (Test-Path -LiteralPath (Join-Path $script:ProjectRoot ".git") -ErrorAction SilentlyContinue)) {
        try {
            $mainRoot = Get-MainWorktreePath
            if ($mainRoot) { $projectRoots.Add((Resolve-Agent1cFullPath -Path $mainRoot)) }
        } catch {
        }
    }

    foreach ($projectRoot in @($projectRoots | Select-Object -Unique)) {
        $toolsRoot = (Resolve-Agent1cFullPath -Path (Join-Path $projectRoot ".agent-1c\tools")).TrimEnd("\", "/")
        if ([string]::Equals($resolvedPath, $toolsRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
            $resolvedPath.StartsWith(($toolsRoot + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    if ($resolvedPath -match '[\\/]\.agent-1c[\\/]tools(?:[\\/]|$)') { return $true }
    return $false
}

function Get-Agent1cProjectRootPathBudget {
    param(
        [Parameter(Mandatory = $true)][string]$ProjectRoot,
        [int]$MaximumLength = 35,
        [string]$UserProfilePath = ""
    )

    $resolvedRoot = Resolve-Agent1cFullPath -Path $ProjectRoot
    $profileRoot = $UserProfilePath
    if ([string]::IsNullOrWhiteSpace($profileRoot)) {
        $profileRoot = [Environment]::GetFolderPath("UserProfile")
    }
    if (-not [string]::IsNullOrWhiteSpace($profileRoot)) {
        $profileRoot = Resolve-Agent1cFullPath -Path $profileRoot
    }

    $recommendedParent = ""
    $recommendedProjectNameLength = 0
    if ($profileRoot) {
        $profilePrefix = $profileRoot.TrimEnd("\", "/") + "\"
        if ($resolvedRoot.StartsWith($profilePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $recommendedParent = Join-Path $profileRoot "W"
            $recommendedProjectNameLength = $MaximumLength - $recommendedParent.Length - 1
            if ($recommendedProjectNameLength -lt 1) {
                $recommendedParent = ""
                $recommendedProjectNameLength = 0
            }
        }
    }

    return [pscustomobject]@{
        path = $resolvedRoot
        length = $resolvedRoot.Length
        maximumLength = $MaximumLength
        valid = ($resolvedRoot.Length -le $MaximumLength)
        recommendedParent = $recommendedParent
        recommendedProjectNameLength = $recommendedProjectNameLength
    }
}

function Assert-Agent1cInitialProjectRootPathBudget {
    param(
        [string]$ProjectRoot = $script:ProjectRoot,
        [string]$UserProfilePath = ""
    )

    $budget = Get-Agent1cProjectRootPathBudget -ProjectRoot $ProjectRoot -MaximumLength 35 -UserProfilePath $UserProfilePath
    if ($budget.valid) {
        return $budget
    }

    $lines = @(
        ((Get-Agent1cUtf8Text "0J3QtdCy0L7Qt9C80L7QttC90L4g0LjQvdC40YbQuNCw0LvQuNC30LjRgNC+0LLQsNGC0Ywg0L/RgNC+0LXQutGCOiDQv9C+0LvQvdGL0Lkg0L/Rg9GC0Ywg0YHQvtC00LXRgNC20LjRgiB7MH0g0YHQuNC80LLQvtC70L7Qsiwg0LHQtdC30L7Qv9Cw0YHQvdGL0Lkg0LzQsNC60YHQuNC80YPQvCDigJQgezF9Lg==") -f $budget.length, $budget.maximumLength),
        ((Get-Agent1cUtf8Text "0J/Rg9GC0Yw6IHswfQ==") -f $budget.path),
        (Get-Agent1cUtf8Text "0J7Qs9GA0LDQvdC40YfQtdC90LjQtSDRgdCy0Y/Qt9Cw0L3QviDRgSBNQVhfUEFUSD0yNjAg0Lgg0LTQu9C40L3QvdGL0LzQuCDQuNC80LXQvdCw0LzQuCDRhNCw0LnQu9C+0LIg0LjRgdGF0L7QtNC90LjQutC+0LIg0LrQvtC90YTQuNCz0YPRgNCw0YbQuNC5INC4INGA0LDRgdGI0LjRgNC10L3QuNC5IDHQoS4=")
    )
    if ($budget.recommendedParent) {
        $lines += @(
            (Get-Agent1cUtf8Text "0JTQu9GPINC/0YDQvtC10LrRgtCwINCyINC/0YDQvtGE0LjQu9C1INC/0L7Qu9GM0LfQvtCy0LDRgtC10LvRjyDRgNC10LrQvtC80LXQvdC00YPQtdGC0YHRjyDRgdC+0LfQtNCw0YLRjCDQutC+0YDQvtGC0LrQuNC5INGA0LDQsdC+0YfQuNC5INC60LDRgtCw0LvQvtCzOg=="),
            $budget.recommendedParent,
            ((Get-Agent1cUtf8Text "0JIg0L3RkdC8INC40LzRjyDQv9Cw0L/QutC4INC/0YDQvtC10LrRgtCwINC80L7QttC10YIg0YHQvtC00LXRgNC20LDRgtGMINC90LUg0LHQvtC70LXQtSB7MH0g0YHQuNC80LLQvtC70L7Qsi4=") -f $budget.recommendedProjectNameLength)
        )
    }
    throw ($lines -join [Environment]::NewLine)
}

function Get-Agent1cProjectTransactionPaths {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("c", "e", "v")]
        [string]$Kind
    )

    $root = Resolve-ProjectPath ".tx"
    $slot = Join-Path $root $Kind
    return [pscustomobject]@{
        root = $root
        slot = $slot
        stage = Join-Path $slot "s"
        backup = Join-Path $slot "b"
        state = Join-Path $slot "j"
    }
}

function Write-Agent1cProjectTransactionState {
    param(
        [Parameter(Mandatory = $true)][object]$Paths,
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)][string]$Phase,
        [Parameter(Mandatory = $true)][string]$Target
    )

    New-Item -ItemType Directory -Force -Path $Paths.root | Out-Null
    $record = [ordered]@{
        schemaVersion = 1
        kind = $Kind
        phase = $Phase
        target = $Target
        updatedAt = (Get-Date).ToString("o")
    }
    Write-Utf8Text -Path $Paths.state -Value (($record | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
}

function Remove-Agent1cProjectTree {
    param([Parameter(Mandatory = $true)][string]$Path)

    $absolutePath = [IO.Path]::GetFullPath($Path)
    $allowed = @(
        foreach ($kind in @("c", "e", "v")) {
            $paths = Get-Agent1cProjectTransactionPaths -Kind $kind
            $paths.slot; $paths.stage; $paths.backup
        }
    )
    if (-not @($allowed | Where-Object { [string]::Equals($_, $absolutePath, [StringComparison]::OrdinalIgnoreCase) }).Count) {
        throw "Refusing to remove a path outside a project transaction slot: $absolutePath"
    }
    $transactionRoot = (Get-Agent1cProjectTransactionPaths -Kind "c").root
    if ((Test-Path -LiteralPath $transactionRoot -ErrorAction SilentlyContinue) -and
        (([IO.File]::GetAttributes($transactionRoot) -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw "Refusing to traverse a linked project transaction root: $transactionRoot"
    }

    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if (-not (Test-Path -LiteralPath $absolutePath -ErrorAction SilentlyContinue)) { return }
        try {
            $files = [System.Collections.Generic.List[string]]::new()
            $directories = [System.Collections.Generic.List[string]]::new()
            $pending = [System.Collections.Generic.Stack[string]]::new()
            $pending.Push($absolutePath)
            while ($pending.Count -gt 0) {
                $directory = $pending.Pop()
                $directories.Add($directory)
                $attributes = [IO.File]::GetAttributes($directory)
                if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($directory)) {
                    $childAttributes = [IO.File]::GetAttributes($child)
                    if (($childAttributes -band [IO.FileAttributes]::Directory) -ne 0) {
                        $pending.Push($child)
                    } else {
                        $files.Add($child)
                    }
                }
            }
            foreach ($file in $files) {
                Remove-Item -LiteralPath $file -Force -ErrorAction Stop
            }
            foreach ($directory in @($directories | Sort-Object Length -Descending)) {
                Remove-Item -LiteralPath $directory -Force -ErrorAction Stop
            }
            if (Test-Path -LiteralPath $absolutePath -ErrorAction SilentlyContinue) {
                throw "Directory still exists after cleanup: $absolutePath"
            }
            return
        } catch {
            if (-not (Test-Path -LiteralPath $absolutePath -ErrorAction SilentlyContinue)) { return }
            if ($attempt -eq 5) {
                throw "PROJECT_TRANSACTION_CLEANUP_FAILED path='$absolutePath' attempts=$attempt error='$($_.Exception.Message)'"
            }
            Start-Sleep -Milliseconds (100 * $attempt)
        }
    }
}

function Initialize-Agent1cProjectTransactionSlot {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("c", "e", "v")]
        [string]$Kind,
        [Parameter(Mandatory = $true)][string]$Target
    )

    $paths = Get-Agent1cProjectTransactionPaths -Kind $Kind
    $state = $null
    if (Test-Path -LiteralPath $paths.state -PathType Leaf -ErrorAction SilentlyContinue) {
        try { $state = Read-Utf8Text -Path $paths.state | ConvertFrom-Json -ErrorAction Stop }
        catch { throw "Project transaction state cannot be read: $($paths.state). $($_.Exception.Message)" }
        if ([int]$state.schemaVersion -ne 1 -or [string]$state.kind -cne $Kind -or
            -not [string]::Equals([IO.Path]::GetFullPath([string]$state.target), [IO.Path]::GetFullPath($Target), [StringComparison]::OrdinalIgnoreCase) -or
            [string]$state.phase -notin @("staging", "target-backed-up", "installed")) {
            throw "Project transaction state does not match the requested target: $($paths.state)"
        }
    }
    $targetExists = Test-Path -LiteralPath $Target -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $paths.backup -PathType Container -ErrorAction SilentlyContinue) {
        if ($state -and $state.phase -eq "installed" -and $targetExists) {
            Remove-Agent1cProjectTree -Path $paths.backup
        } elseif ($state -and $state.phase -in @("staging", "target-backed-up") -and -not $targetExists) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Target) | Out-Null
            Move-Item -LiteralPath $paths.backup -Destination $Target -ErrorAction Stop
        } else {
            throw "Project transaction has an ambiguous backup; preserving it for diagnosis: $($paths.backup)"
        }
    } elseif ($state -and $state.phase -eq "installed" -and -not $targetExists) {
        throw "Installed project transaction target is missing: $Target"
    } elseif ($state -and $state.phase -eq "target-backed-up" -and -not $targetExists) {
        throw "Project transaction backup and target are both missing: $($paths.slot)"
    }
    if (Test-Path -LiteralPath $paths.stage -ErrorAction SilentlyContinue) {
        Remove-Agent1cProjectTree -Path $paths.stage
    }
    if (Test-Path -LiteralPath $paths.slot -ErrorAction SilentlyContinue) {
        Remove-Agent1cProjectTree -Path $paths.slot
    }

    New-Item -ItemType Directory -Force -Path $paths.stage | Out-Null
    Write-Agent1cProjectTransactionState -Paths $paths -Kind $Kind -Phase "staging" -Target $Target
    return $paths
}

function Complete-Agent1cProjectTransactionSlot {
    param([Parameter(Mandatory = $true)][object]$Paths)

    if (Test-Path -LiteralPath $Paths.backup -ErrorAction SilentlyContinue) {
        Remove-Agent1cProjectTree -Path $Paths.backup
    }
    if (Test-Path -LiteralPath $Paths.stage -ErrorAction SilentlyContinue) {
        Remove-Agent1cProjectTree -Path $Paths.stage
    }
    if (Test-Path -LiteralPath $Paths.state -PathType Leaf -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $Paths.state -Force -ErrorAction Stop
    }
    if (Test-Path -LiteralPath $Paths.slot -ErrorAction SilentlyContinue) {
        Remove-Agent1cProjectTree -Path $Paths.slot
    }
    if (Test-Path -LiteralPath $Paths.root -PathType Container -ErrorAction SilentlyContinue) {
        $children = @(Get-ChildItem -LiteralPath $Paths.root -Force -ErrorAction Stop)
        if ($children.Count -eq 0) {
            Remove-Item -LiteralPath $Paths.root -Force -ErrorAction Stop
        }
    }
}

function Set-ProjectContext {
    param([string]$Root)

    $resolvedRoot = Resolve-Agent1cFullPath -Path $Root
    $script:ProjectRoot = $resolvedRoot
    $script:ConfigPath = Resolve-Agent1cFullPath -Path (Join-Path $resolvedRoot ".agent-1c\project.json")
    $script:DependencyLockPath = Join-Path $resolvedRoot ".agent-1c\dependency-lock.json"
    Import-DotEnv -Path (Join-Path $resolvedRoot ".dev.env") -Overwrite
    Read-ProjectConfig
}

function Invoke-InProjectContext {
    param(
        [string]$Root,
        [scriptblock]$ScriptBlock
    )

    $previousRoot = $script:ProjectRoot
    $previousConfigPath = $script:ConfigPath
    $previousDependencyLockPath = $script:DependencyLockPath
    $previousConfig = $script:Config
    $previousBranchEnvironment = @{}
    try {
        $branchEnvPath = Join-Path (Resolve-Agent1cFullPath -Path $Root) '.dev.env'
        if (Test-Path -LiteralPath $branchEnvPath -PathType Leaf) {
            foreach ($line in @(Read-Utf8Lines -Path $branchEnvPath)) {
                $trimmed = ([string]$line).Trim()
                if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
                $separator = $trimmed.IndexOf('=')
                if ($separator -lt 1) { continue }
                $name = $trimmed.Substring(0, $separator).Trim()
                if (-not $previousBranchEnvironment.ContainsKey($name)) {
                    $previousBranchEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
                }
            }
        }
        Set-ProjectContext -Root $Root
        & $ScriptBlock
    } finally {
        $script:ProjectRoot = $previousRoot
        $script:ConfigPath = $previousConfigPath
        $script:DependencyLockPath = $previousDependencyLockPath
        $script:Config = $previousConfig
        foreach ($name in @($previousBranchEnvironment.Keys)) {
            [Environment]::SetEnvironmentVariable([string]$name, $previousBranchEnvironment[$name], 'Process')
        }
        Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    }
}

function Test-DirectoryExists {
    param([string]$Path)
    if (-not $Path) {
        return $false
    }

    try {
        return [System.IO.Directory]::Exists($Path)
    } catch {
        return $false
    }
}

function Get-ChildDirectoriesSafe {
    param([string]$Path)
    if (-not (Test-DirectoryExists -Path $Path)) {
        return @()
    }

    try {
        return @(Get-ChildItem -LiteralPath $Path -Directory -ErrorAction Stop)
    } catch {
        return @()
    }
}

function Resolve-InfoBasePath {
    param([string]$Path)
    if (-not $Path) {
        return $Path
    }
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return (Resolve-Agent1cFullPath -Path $Path)
    }
    return Resolve-ProjectPath $Path
}

function ConvertTo-SafeName {
    param([string]$Name)
    $safe = ($Name.Trim() -replace "[^a-zA-Z0-9_.-]+", "-").Trim("-").ToLowerInvariant()
    if (-not $safe) {
        # Every caller derives the name again, so it must depend on the input only.
        # It stays short because it is part of the budgeted worktree path.
        $identity = $Name.Trim().Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant()
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity)))
        } finally {
            $sha.Dispose()
        }
        $safe = "dev-" + $hash.Replace("-", "").Substring(0, 8).ToLowerInvariant()
    }
    return $safe
}

function Get-GitIndexLockPath {
    param([string]$Root = $script:ProjectRoot)

    $gitPath = Join-Path $Root ".git"
    if (Test-Path -LiteralPath $gitPath -PathType Leaf -ErrorAction SilentlyContinue) {
        try {
            $firstLine = [System.IO.File]::ReadLines($gitPath) | Select-Object -First 1
            if ($firstLine -match '^gitdir:\s*(.+)$') {
                $gitDir = $matches[1].Trim()
                if (-not [System.IO.Path]::IsPathRooted($gitDir)) {
                    $gitDir = Resolve-Agent1cFullPath -Path (Join-Path $Root $gitDir)
                }
                return (Join-Path $gitDir "index.lock")
            }
        } catch {
        }
    }

    return (Join-Path $gitPath "index.lock")
}

function Initialize-GitIndexLockTracking {
    $script:GitIndexLockPath = Get-GitIndexLockPath
    $script:GitIndexLockPreExisted = Test-Path -LiteralPath $script:GitIndexLockPath -PathType Leaf -ErrorAction SilentlyContinue
}

function Test-GitProcessRunning {
    return [bool](Get-Process -Name "git" -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Invoke-GitIndexLockCleanupOnFailure {
    $lockPath = if ($script:GitIndexLockPath) { $script:GitIndexLockPath } else { Get-GitIndexLockPath }
    if (-not $lockPath -or -not (Test-Path -LiteralPath $lockPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return ""
    }

    if ($script:GitIndexLockPreExisted) {
        return "Git index lock was present before this helper run and was left in place: $lockPath. Close active Git processes and remove it manually only if it is stale."
    }

    if (Test-GitProcessRunning) {
        return "Git index lock remains because git.exe is still running: $lockPath. Wait for Git to finish, then remove it manually only if it is stale."
    }

    try {
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
        return "Removed Git index lock created during this failed helper run: $lockPath"
    } catch {
        return "Git index lock cleanup failed for '$lockPath': $($_.Exception.Message). Close active Git processes and remove it manually only if it is stale."
    }
}

function Test-GitIndexLockErrorOutput {
    param([string[]]$Output = @())

    foreach ($line in @($Output)) {
        if ([string]$line -match '(?i)(index\.lock|Unable to create.*lock file)') {
            return $true
        }
    }

    return $false
}

function Get-GitIndexLockRecoveryHint {
    param([string]$Root = $script:ProjectRoot)

    $lockPath = Get-GitIndexLockPath -Root $Root
    return "Git index lock blocks this command: $lockPath. Close active Git processes and remove it manually only if it is stale."
}

function Invoke-GitCommand {
    param(
        [string]$Root,
        [string[]]$Arguments,
        [switch]$PassThru
    )

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $resolvedRoot = Resolve-Agent1cFullPath -Path $Root
    $gitArgs = @("-C", $resolvedRoot) + @($Arguments)
    $exitCode = 1
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $rawOutput = & git @gitArgs 2>&1
        if ($LASTEXITCODE -is [int]) {
            $exitCode = $LASTEXITCODE
        }
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    $standardOutput = @()
    $errorOutput = @()
    $displayOutput = @()
    foreach ($item in @($rawOutput)) {
        if ($null -eq $item) {
            continue
        }

        $text = [string]$item
        $displayOutput += $text
        if (-not ($item -is [System.Management.Automation.ErrorRecord])) {
            $standardOutput += $text
        } else {
            $errorOutput += $text
        }
    }

    $outputToLog = if ($exitCode -ne 0 -or (-not $PassThru)) { $displayOutput } else { $errorOutput }
    if ($exitCode -eq 0) {
        $outputToLog = @($outputToLog | Where-Object { -not (Test-GitBenignSuccessfulOutputLine -Line ([string]$_)) })
    }
    foreach ($line in $outputToLog) {
        if ($line) {
            Write-Host $line
        }
    }

    if ($exitCode -ne 0) {
        $message = "Git failed: git -C `"$resolvedRoot`" $($Arguments -join ' ')"
        if (Test-GitIndexLockErrorOutput -Output $displayOutput) {
            $message = "$message. $(Get-GitIndexLockRecoveryHint -Root $resolvedRoot)"
        }
        throw $message
    }

    if ($PassThru) {
        return $standardOutput
    }
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name (Get-ItlGitSampleName -Verb $Arguments[0]) -Timer $itlSampleClock } }
}

function Test-GitBenignSuccessfulOutputLine {
    param([string]$Line)

    if (-not $Line) {
        return $false
    }

    return ($Line -match "LF will be replaced by CRLF" -or $Line -match "CRLF will be replaced by LF")
}

function Invoke-Git {
    param([string[]]$Arguments)
    Invoke-GitCommand -Root $script:ProjectRoot -Arguments $Arguments
}

function Invoke-GitAt {
    param(
        [string]$Root,
        [string[]]$Arguments
    )

    Invoke-GitCommand -Root $Root -Arguments $Arguments
}

function Get-GitOutput {
    param([string[]]$Arguments)
    return (Invoke-GitCommand -Root $script:ProjectRoot -Arguments $Arguments -PassThru)
}

function Get-GitOutputAt {
    param(
        [string]$Root,
        [string[]]$Arguments
    )

    return (Invoke-GitCommand -Root $Root -Arguments $Arguments -PassThru)
}

function Get-CurrentBranch {
    return (Get-GitOutput @("branch", "--show-current")).Trim()
}

function Get-CurrentCommit {
    return (Get-GitOutput @("rev-parse", "HEAD")).Trim()
}

function Test-GitCommitExists {
    param([string]$Commit)
    if (-not $Commit) {
        return $false
    }

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & git -C $script:ProjectRoot cat-file -e "$Commit^{commit}" *> $null
        return ($LASTEXITCODE -eq 0)
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

function Test-GitHasAnyCommit {
    & git -C $script:ProjectRoot rev-parse --verify --quiet HEAD *> $null
    return ($LASTEXITCODE -eq 0)
}

function Test-GitBranchExists {
    param([string]$Branch)

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & git -C $script:ProjectRoot show-ref --verify --quiet "refs/heads/$Branch"
        return ($LASTEXITCODE -eq 0)
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

function Get-GitHeadBranch {
    $branch = & git -C $script:ProjectRoot symbolic-ref --quiet --short HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $branch) {
        return ([string]$branch).Trim()
    }
    return ""
}

function Set-GitHeadBranch {
    param([string]$Branch)
    & git -C $script:ProjectRoot symbolic-ref HEAD "refs/heads/$Branch"
    if ($LASTEXITCODE -ne 0) {
        throw "Git failed: git -C `"$script:ProjectRoot`" symbolic-ref HEAD refs/heads/$Branch"
    }
}

function Test-GitHasRemote {
    $remote = & git -C $script:ProjectRoot remote
    if ($LASTEXITCODE -ne 0) {
        return $false
    }
    return [bool]($remote | Select-Object -First 1)
}

function Test-GitHasUpstream {
    & git -C $script:ProjectRoot rev-parse --abbrev-ref --symbolic-full-name "@{u}" *> $null
    return ($LASTEXITCODE -eq 0)
}

function Test-IgnorableLocalGitStatusLine {
    param([string]$Line)

    if (-not $Line -or -not $Line.StartsWith("?? ")) {
        return $false
    }

    $path = $Line.Substring(3).Trim()
    $normalizedPath = $path -replace "\\", "/"
    if ($normalizedPath -eq ".kilo/kilo.json" -or $normalizedPath -eq ".kilo/kilo.jsonc" -or $normalizedPath -eq ".codex/config.toml") {
        return $true
    }

    if ($normalizedPath -in @(".agent-1c/mcp/", ".agent-1c/locks/", ".agent-1c/runtime/", ".agent-1c/source-exports/")) {
        return $true
    }

    if ($normalizedPath -eq ".kilo/" -or $normalizedPath -eq ".codex/") {
        $localDirName = $(if ($normalizedPath -eq ".kilo/") { ".kilo" } else { ".codex" })
        $allowedFiles = $(if ($normalizedPath -eq ".kilo/") { @(".kilo/kilo.json", ".kilo/kilo.jsonc") } else { @(".codex/config.toml") })
        $localDir = Join-Path $script:ProjectRoot $localDirName
        if (-not (Test-Path -LiteralPath $localDir -PathType Container -ErrorAction SilentlyContinue)) {
            return $false
        }

        $files = @(Get-ChildItem -LiteralPath $localDir -Recurse -File -Force -ErrorAction SilentlyContinue)
        if ($files.Count -lt 1) {
            return $false
        }

        $rootPath = [System.IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd("\", "/") + "\"
        foreach ($file in $files) {
            $filePath = [System.IO.Path]::GetFullPath($file.FullName)
            if (-not $filePath.StartsWith($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $false
            }

            $relativePath = $filePath.Substring($rootPath.Length) -replace "\\", "/"
            if ($allowedFiles -notcontains $relativePath) {
                return $false
            }
        }

        return $true
    }

    return $false
}

function Test-GitHasChanges {
    $status = & git -C $script:ProjectRoot status --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot read Git status"
    }
    return [bool]((Get-EffectiveGitStatusLines -StatusLines $status) | Select-Object -First 1)
}

function Get-EffectiveGitStatusLines {
    param([string[]]$StatusLines = @())

    return @($StatusLines | Where-Object {
        $line = [string]$_
        $line -and -not (Test-IgnorableLocalGitStatusLine -Line $line)
    })
}

function Get-LifecycleGitChanges {
    # Porcelain -z stores the destination first and a second record for the
    # source of a rename/copy. Both endpoints participate in admission.
    $records = @(Get-GitPathList -Arguments @('status', '--porcelain=v1', '-z', '--untracked-files=all'))
    for ($i = 0; $i -lt $records.Count; $i++) {
        $record = [string]$records[$i]
        if ($record.Length -lt 4 -or $record[2] -ne ' ') { throw 'LIFECYCLE_GIT_STATUS_INVALID: preserve the worktree and inspect Git output.' }
        $status = $record.Substring(0, 2)
        $path = $record.Substring(3)
        if (-not (Test-IgnorableLocalGitStatusLine -Line $record)) {
            [pscustomobject]@{ path = $path; status = $status }
        }
        if ($status -match '[RC]') {
            $i++
            if ($i -ge $records.Count) { throw 'LIFECYCLE_GIT_STATUS_INVALID: missing rename source.' }
            [pscustomobject]@{ path = [string]$records[$i]; status = $status }
        }
    }
}

function Get-LifecycleGitPathDisposition {
    param([string[]]$Paths, [string[]]$InputScopes, [string[]]$IndependentScopes)

    foreach ($path in $Paths) {
        $normalized = $path -replace '\\', '/'
        $kind = 'unknown'
        foreach ($group in @(
            @{ kind = 'input'; scopes = $InputScopes },
            @{ kind = 'independent'; scopes = $IndependentScopes }
        )) {
            foreach ($scope in $group.scopes) {
                $scope = (([string]$scope -replace '\\', '/') -replace '^(\./)+', '').TrimEnd('/')
                if ($scope -and ($scope -eq '.' -or $normalized -ieq $scope -or $normalized.StartsWith($scope + '/', [StringComparison]::OrdinalIgnoreCase) -or
                    ($scope -match '[*?\[]' -and $normalized -like $scope))) {
                    $kind = $group.kind
                    break
                }
            }
            if ($kind -ne 'unknown') { break }
        }
        [pscustomobject]@{ path = $path; kind = $kind }
    }
}

function Set-LifecycleGitContinuation {
    param([string]$Operation, [string]$Phase, [string[]]$Paths)

    Set-RunFailureContext -Category runner -RequiredAction "prepare-lifecycle-git: inspect the exact paths in blockerOwner for $Operation phase=$Phase; preserve other owners' index and worktree changes. Commit only reviewed task-owned paths when a clean tree is required, or repair changed phase inputs through the original lifecycle owner; then repeat the same wrapper. Do not commit an unfinished merge manually. Ask only for an unresolved incompatible choice; do not repeat an unchanged failure."
    $script:RunBlockerClassification = 'lifecycle-git'
    $script:RunBlockerRequiresUserDecision = $false
    $script:RunBlockerRetryOriginal = $true
    $script:RunBlockerOwner = [ordered]@{ type = 'agent'; operation = $Operation; phase = $Phase; paths = @($Paths) }
}

function Assert-CleanGit {
    param([string]$Operation = '')

    if ($Operation -in @('new-dev-branch', 'new-extension-dev-branch')) {
        $changes = @(Get-LifecycleGitChanges)
        if ($changes.Count -gt 0) {
            Set-LifecycleGitContinuation -Operation $Operation -Phase preflight -Paths @($changes.path)
            throw "Git worktree is not clean. Follow requiredAction and repeat the same wrapper. Remaining Git paths: $($changes.path -join '; ')"
        }
        return
    }
    $status = & git -C $script:ProjectRoot status --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot read Git status"
    }
    $effectiveStatus = @(Get-EffectiveGitStatusLines -StatusLines $status)
    if ($effectiveStatus.Count -gt 0) {
        throw "Git worktree is not clean. Commit, stash, or discard changes before this action. Remaining Git status: $($effectiveStatus -join '; ')"
    }
}

function Get-FullPathNormalized {
    param([string]$Path)

    return (Resolve-Agent1cFullPath -Path $Path)
}

function Get-GitWorktrees {
    try { $output = @(Get-GitPathList -Arguments @('worktree', 'list', '--porcelain', '-z')) }
    catch { return @() }

    $items = @()
    $current = $null
    foreach ($line in @($output)) {
        if ($line -like "worktree *") {
            if ($null -ne $current) {
                $items += [pscustomobject]$current
            }
            $current = [ordered]@{
                path = $line.Substring("worktree ".Length)
                head = ""
                branch = ""
                bare = $false
                detached = $false
                locked = $false
            }
            continue
        }

        if ($null -eq $current) {
            continue
        }

        if ($line -like "HEAD *") {
            $current.head = $line.Substring("HEAD ".Length)
        } elseif ($line -like "branch *") {
            $branch = $line.Substring("branch ".Length)
            $current.branch = ($branch -replace "^refs/heads/", "")
        } elseif ($line -eq "bare") {
            $current.bare = $true
        } elseif ($line -eq "detached") {
            $current.detached = $true
        } elseif ($line -eq "locked" -or $line -like "locked *") {
            $current.locked = $true
        }
    }

    if ($null -ne $current) {
        $items += [pscustomobject]$current
    }
    return @($items)
}

function Find-GitWorktreeByBranch {
    param([string]$Branch)

    foreach ($worktree in Get-GitWorktrees) {
        if ($worktree.branch -eq $Branch) {
            return $worktree
        }
    }
    return $null
}

function Get-MainWorktreePath {
    $worktrees = @(Get-GitWorktrees)
    if ($worktrees.Count -gt 0) {
        return [System.IO.Path]::GetFullPath($worktrees[0].path)
    }
    return $script:ProjectRoot
}

function Ensure-GitRepository {
    if (-not (Test-Path -LiteralPath (Join-Path $script:ProjectRoot ".git"))) {
        Invoke-Git @("init")
    }
}

function Get-MasterBranch {
    return "master"
}

function Get-ExportPath {
    return "src/cf"
}

function Get-ExtensionsPath {
    return (Get-ConfigValue -Path "extensionsPath" -Default "src/cfe")
}

function Checkout-Master {
    # A Git source updates master itself: this pull would stop without a remote.
    param([switch]$NoPull)

    $masterBranch = Get-MasterBranch
    Ensure-GitRepository

    if (-not (Test-GitHasAnyCommit)) {
        $currentBranch = Get-GitHeadBranch
        if ($currentBranch -ne $masterBranch) {
            Set-GitHeadBranch -Branch $masterBranch
        }
        Write-Host "Using empty Git repository on branch: $masterBranch"
        return
    }

    & git -C $script:ProjectRoot rev-parse --verify --quiet $masterBranch *> $null
    if ($LASTEXITCODE -eq 0) {
        Invoke-Git @("checkout", $masterBranch)
    } else {
        Invoke-Git @("checkout", "-b", $masterBranch)
    }

    if (-not $NoPull -and (Test-GitHasRemote) -and (Test-GitHasUpstream)) {
        Invoke-Git @("pull", "--ff-only")
    }
}

function Test-GitHasStagedChanges {
    param([string[]]$PathSpec = @("."))

    $arguments = @("diff", "--cached", "--quiet", "--") + @($PathSpec)
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & git -C $script:ProjectRoot @arguments
        if ($LASTEXITCODE -eq 0) {
            return $false
        }
        if ($LASTEXITCODE -eq 1) {
            return $true
        }
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    throw "Cannot read staged Git changes for: $($PathSpec -join ', ')"
}

function Test-GitHeadContainsPath {
    param([string]$RepoPath)

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & git -C $script:ProjectRoot cat-file -e "HEAD:$RepoPath" *> $null
        return ($LASTEXITCODE -eq 0)
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

function Get-GitStatusForPathSpec {
    param([string[]]$PathSpec = @("."))

    $arguments = @("status", "--short", "--") + @($PathSpec)
    $output = & git -C $script:ProjectRoot @arguments 2>$null
    if ($LASTEXITCODE -ne 0) {
        return "<cannot read git status>"
    }
    if (-not $output) {
        return "<empty>"
    }
    return ($output -join [Environment]::NewLine)
}

function Commit-IfChanged {
    param(
        [string]$Message,
        [string[]]$PathSpec = @("."),
        [switch]$RequireChanges,
        [switch]$ForceAdd
    )

    $addArgs = @("add", "--all")
    if ($ForceAdd) {
        $addArgs += "--force"
    }
    $addArgs += "--"
    $addArgs += @($PathSpec)
    Invoke-Git $addArgs
    if (Test-GitHasStagedChanges -PathSpec $PathSpec) {
        $commitArgs = @("commit", "--quiet", "-m", $Message, "--") + @($PathSpec)
        Invoke-Git $commitArgs
        Write-Host "Committed: $Message"
        return $true
    } elseif ($RequireChanges) {
        $status = Get-GitStatusForPathSpec -PathSpec $PathSpec
        throw "No Git changes to commit for: $($PathSpec -join ', '). Expected files from the 1C configuration dump. Git status for this path: $status"
    } else {
        Write-Host "No Git changes to commit for: $($PathSpec -join ', ')"
        return $false
    }
}

function Assert-BaselineDumpCommitted {
    param([string]$ExportPath)

    $normalizedExportPath = (($ExportPath -replace "\\", "/").TrimEnd("/"))
    $dumpInfoRepoPath = "$normalizedExportPath/ConfigDumpInfo.xml"
    if (Test-GitHeadContainsPath -RepoPath $dumpInfoRepoPath) {
        return
    }

    $status = Get-GitStatusForPathSpec -PathSpec @($ExportPath)
    throw "Baseline configuration dump was not committed to HEAD: $dumpInfoRepoPath. Git status for $($ExportPath): $status. Check .gitignore and make sure '$normalizedExportPath' is tracked."
}

function Get-ItlGeneratedCodexSkillIgnorePaths {
    param([string]$SourceRoot = $script:ProjectRoot)

    $templateRoot = Join-Path $SourceRoot ".agents\skills\1c-workflow\kilo-command-templates"
    if (-not (Test-Path -LiteralPath $templateRoot -PathType Container -ErrorAction SilentlyContinue)) {
        return @()
    }

    return @(
        Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template" -ErrorAction Stop |
            ForEach-Object {
                $skillName = $_.Name.Substring(0, $_.Name.Length - ".md.template".Length)
                ".agents/skills/$skillName/"
            } |
            Sort-Object -Unique
    )
}

function Ensure-ItlProjectPanelShortcut {
    # A local file of the main folder: the Git exclude list of this clone keeps
    # it out of commits, and a moved project keeps working.
    if ((Get-MainWorktreePath) -ine $script:ProjectRoot) { return }
    # The first init of an empty folder takes its lock before Git exists, so the
    # exclude list is written here and not only at admission.
    Ensure-Agent1cLifecycleLocksIgnored -WorktreePath $script:ProjectRoot
    $path = Join-Path $script:ProjectRoot $script:ItlProjectPanelShortcut
    $text = @(
        '@echo off'
        'rem ITL project panel'
        'if not exist "%~dp0.agents\skills\1c-workflow\scripts\open-project-panel.ps1" (echo This workflow version has no project panel. & pause & exit /b 1)'
        'start "" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0.agents\skills\1c-workflow\scripts\open-project-panel.ps1"'
        ''
    ) -join "`r`n"
    if (Test-Path -LiteralPath $path) {
        $current = [IO.File]::ReadAllText($path)
        if ($current -ceq $text -or $current -cnotmatch '(?m)^rem ITL project panel\r?$') { return }
    }
    [IO.File]::WriteAllText($path, $text, [Text.Encoding]::ASCII)
}

function Ensure-GitIgnore {
    $gitignorePath = Join-Path $script:ProjectRoot ".gitignore"
    $fallbackRequired = @(
        ".dev.env",
        "/handoffs/",
        "build/result/",
        "build/event-log/",
        "testResults.xml",
        "*.cf",
        "*.cfe",
        "*.dt",
        "*.mdmp",
        "__pycache__/",
        "*.pyc",
        "*.log",
        "logs/",
        ".tx/",
        ".agent-1c/dev-branches/",
        ".agent-1c/event-log-baselines/",
        ".agent-1c/event-log-cursors/",
        ".agent-1c/event-log-checks/",
        ".agent-1c/runs/",
        ".agent-1c/execution-guard-generation.json",
        ".agent-1c/execution-guard-generation.json.*",
        ".agent-1c/execution-checkpoints/",
        ".agent-1c/vanessa-authoring/",
        ".agent-1c/verification-repair/",
        ".agent-1c/verification-selection/",
        ".agent-1c/locks/",
        ".agent-1c/runtime/",
        ".agent-1c/branch-dumps/",
        ".agent-1c/branch-archives/",
        ".agent-1c/branch-deletions/",
        ".agent-1c/auxiliary-archives/",
        ".agent-1c/config-dump/",
        ".agent-1c/extension-dump/",
        ".agent-1c/extension-init/",
        ".agent-1c/snapshots/",
        ".agent-1c/migrations/",
        ".agent-1c/restoration-state/",
        ".agent-1c/release-e2e-roundtrip/",
        ".agent-1c/release-e2e-extension/",
        ".agent-1c/tmp/",
        ".agent-1c/infobases/",
        ".agent-1c/tools/event-log-exporter/",
        ".agent-1c/tools/tooling-probe/",
        ".agent-1c/tools/auto-update/",
        ".agent-1c/tools/data-mcp/",
        ".agent-1c/tools/va/",
        ".agent-1c/tools/vanessa-automation/",
        ".agent-1c/tools/vanessa-mcp/",
        ".agent-1c/tools/roctup-mcp-toolkit/",
        ".agent-1c/tools/openspec-cli/",
        ".agent-1c/mcp/",
        "build/data-mcp-tools-loader/",
        "build/test-results/",
        "build/tooling-probe/",
        ".codex/config.toml",
        ".kilo/commands/itl*.md",
        ".kilo/kilo.json",
        ".kilo/kilo.jsonc",
        ".kilo/agents/itl-routine.md",
        ".claude/commands/itl*.md",
        ".claude/settings.local.json",
        ".cursor/commands/itl*.md",
        ".opencode/command/itl*.md",
        ".opencode/agent/itl-routine.md",
        ".opencode/plugins/itl-workspace.js",
        ".mcp.json",
        ".cursor/mcp.json",
        "opencode.json",
        "opencode.jsonc",
        ".opencode/opencode.json",
        ".opencode/opencode.jsonc"
    )

    $templatePath = Join-Path $script:ProjectRoot "templates\gitignore.append"
    if (Test-Path -LiteralPath $templatePath -PathType Leaf -ErrorAction SilentlyContinue) {
        $required = @(Read-Utf8Lines -Path $templatePath | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    } else {
        $required = $fallbackRequired
    }
    # A refreshed master helper can checkpoint a branch before it receives the
    # updated template. Include both task outputs and their retention receipts.
    $mandatory = @(
        "/handoffs/", "*.mdmp", "__pycache__/", "*.pyc", ".agent-1c/tools/tooling-probe/",
        ".agent-1c/tools/openspec-cli/", "build/tooling-probe/", "build/agent-artifacts/",
        ((Get-ItlDiagnosticArtifactReceiptRoot) + '/')
    )
    $required = @($required + $mandatory + @(Get-ItlGeneratedCodexSkillIgnorePaths) | Select-Object -Unique)

    if (Test-Path -LiteralPath $gitignorePath) {
        $current = Read-Utf8Lines -Path $gitignorePath
    } else {
        $current = @()
    }

    $linesToAdd = @()
    foreach ($line in $required) {
        if ($current -notcontains $line) {
            $linesToAdd += $line
        }
    }

    if ($linesToAdd.Count -gt 0) {
        $existingText = if (Test-Path -LiteralPath $gitignorePath -PathType Leaf) { Read-Utf8Text -Path $gitignorePath } else { '' }
        $separator = if ($existingText -and -not $existingText.EndsWith("`n")) { [Environment]::NewLine } else { '' }
        Add-Utf8Text -Path $gitignorePath -Value ($separator + ($linesToAdd -join [Environment]::NewLine) + [Environment]::NewLine)
    }
}

function Ensure-ItlPinnedOpenSpecGitAttributes {
    $relative = '.agents/skills/1c-workflow/resources/openspec-cli/package-lock.json'
    $required = "$relative -text"
    $path = Join-Path $script:ProjectRoot '.gitattributes'
    $text = if (Test-Path -LiteralPath $path -PathType Leaf) { Read-Utf8Text -Path $path } else { '' }
    $lines = @($text -split "`r?`n")
    $present = @($lines | Where-Object { $_ -ceq $required })
    if ($present.Count -gt 1) {
        throw "OPEN_SPEC_CLI_GIT_ATTRIBUTES_CONFLICT: '$path' repeats the pinned package-lock attribute. Keep one exact '$required' line and repeat the operation."
    }
    $explicitPattern = '^' + [regex]::Escape($relative) + '\s+'
    $conflicts = @($lines | Where-Object { $_ -match $explicitPattern -and $_ -cne $required })
    if ($conflicts.Count -gt 0) {
        throw "OPEN_SPEC_CLI_GIT_ATTRIBUTES_CONFLICT: '$path' has another attribute for the pinned package lock. Reconcile it to '$required' and repeat the operation."
    }
    if ($present.Count -eq 1) { return $false }

    # The 1C transport contract keeps its managed block at EOF. Insert this
    # independent byte-preservation rule before that block, preserving all
    # existing user text and its line-ending style.
    $newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $marker = '# BEGIN ITL MANAGED: preserve 1C source bytes'
    $markerAt = $text.IndexOf($marker, [StringComparison]::Ordinal)
    if ($markerAt -ge 0) {
        if ($markerAt -gt 0 -and $text[$markerAt - 1] -ne "`n") {
            throw "OPEN_SPEC_CLI_GIT_ATTRIBUTES_CONFLICT: the 1C managed block in '$path' is not at a line boundary. Reconcile it and repeat the operation."
        }
        $updated = $text.Insert($markerAt, ($required + $newline))
    } else {
        $separator = if (-not $text -or $text.EndsWith("`n")) { '' } else { $newline }
        $updated = $text + $separator + $required + $newline
    }
    Write-Utf8TextAtomic -Path $path -Value $updated
    return $true
}

function Get-OneCSourceGitAttributesManagedLines {
    return @(
        "# BEGIN ITL MANAGED: preserve 1C source bytes",
        "src/cf/** -text",
        "src/cfe/** -text",
        "src/configs/** -text",
        "# END ITL MANAGED: preserve 1C source bytes"
    )
}

function Get-LegacyOneCSourceGitAttributesManagedLines {
    return @(
        "# BEGIN ITL MANAGED: preserve 1C source bytes",
        "src/cf/** -text",
        "src/cfe/** -text",
        "# END ITL MANAGED: preserve 1C source bytes"
    )
}

function Test-OneCSourceGitAttributesContractText {
    param(
        [object]$Text,
        [string[]]$RequiredLines = @()
    )

    $required = if (@($RequiredLines).Count -gt 0) { @($RequiredLines) } else { @(Get-OneCSourceGitAttributesManagedLines) }
    $textValue = if ($Text -is [System.Array]) { @($Text) -join "`n" } else { [string]$Text }
    $lines = @($textValue -split "`r?`n")
    $startIndexes = @(
        for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -ceq $required[0]) { $index }
        }
    )
    $endIndexes = @(
        for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -ceq $required[$required.Count - 1]) { $index }
        }
    )
    if ($startIndexes.Count -ne 1 -or $endIndexes.Count -ne 1) {
        return $false
    }
    $start = [int]$startIndexes[0]
    $end = [int]$endIndexes[0]
    if (($end - $start + 1) -ne $required.Count) {
        return $false
    }
    for ($offset = 0; $offset -lt $required.Count; $offset++) {
        if ($lines[$start + $offset] -cne $required[$offset]) {
            return $false
        }
    }
    for ($index = $end + 1; $index -lt $lines.Count; $index++) {
        if (-not [string]::IsNullOrWhiteSpace([string]$lines[$index])) {
            return $false
        }
    }
    return $true
}

function Ensure-OneCSourceGitAttributes {
    $path = Join-Path $script:ProjectRoot ".gitattributes"
    $required = @(Get-OneCSourceGitAttributesManagedLines)
    $text = if (Test-Path -LiteralPath $path -PathType Leaf) { Read-Utf8Text -Path $path } else { "" }
    if (Test-OneCSourceGitAttributesContractText -Text $text) {
        return $false
    }

    $legacy = @(Get-LegacyOneCSourceGitAttributesManagedLines)
    if (Test-OneCSourceGitAttributesContractText -Text $text -RequiredLines $legacy) {
        $lines = @($text -split "`r?`n")
        $legacyStart = [Array]::IndexOf([object[]]$lines, $legacy[0])
        $updatedLines = @($lines | Select-Object -First $legacyStart) + $required
        Write-Utf8TextAtomic -Path $path -Value (($updatedLines -join [Environment]::NewLine) + [Environment]::NewLine)
        return $true
    }

    $hasStart = $text.Contains($required[0])
    $hasEnd = $text.Contains($required[$required.Count - 1])
    if ($hasStart -or $hasEnd) {
        throw "ITL_GIT_ATTRIBUTES_MANAGED_BLOCK_INVALID: the managed 1C source byte-preservation block in '$path' is incomplete or modified. Restore the $($required.Count) managed lines exactly before continuing."
    }

    $prefix = ""
    if ($text.Length -gt 0 -and -not ($text.EndsWith("`r") -or $text.EndsWith("`n"))) {
        $prefix = [Environment]::NewLine
    }
    Add-Utf8Text -Path $path -Value ($prefix + ($required -join [Environment]::NewLine) + [Environment]::NewLine)
    return $true
}

function Test-OneCSourceGitAttributesAtCommit {
    param([string]$Commit)

    if (-not $Commit) {
        return $false
    }
    $blobSpec = "${Commit}:.gitattributes"
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & git -C $script:ProjectRoot cat-file -e $blobSpec 2>$null
        $exists = $LASTEXITCODE -eq 0
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if (-not $exists) {
        return $false
    }
    $text = Get-GitOutput @("show", $blobSpec)
    return (Test-OneCSourceGitAttributesContractText -Text $text)
}

function Rebuild-OneCSourceGitIndex {
    param([string[]]$SourcePaths = @((Get-ExportPath), (Get-ExtensionsPath)))

    $processed = [System.Collections.Generic.List[string]]::new()
    foreach ($sourcePath in @($SourcePaths | Where-Object { $_ } | Sort-Object -Unique)) {
        $repoPath = ([string]$sourcePath).Replace("\", "/").Trim("/")
        if (-not $repoPath) {
            continue
        }
        $projectRoot = (Resolve-Agent1cFullPath -Path $script:ProjectRoot).TrimEnd("\", "/")
        $absolutePath = Resolve-Agent1cFullPath -Path (Join-Path $projectRoot ($repoPath.Replace("/", "\")))
        if (-not $absolutePath.StartsWith($projectRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "ITL_GIT_SOURCE_REINDEX_PATH_OUTSIDE_PROJECT: $repoPath"
        }
        $tracked = @(Get-GitPathList -Arguments @("ls-files", "-z", "--", $repoPath)).Count -gt 0
        $present = Test-Path -LiteralPath $absolutePath -PathType Container
        if (-not $tracked -and -not $present) {
            continue
        }

        Invoke-Git @("rm", "-r", "--cached", "--ignore-unmatch", "--quiet", "--", $repoPath)
        if ($present) {
            Invoke-Git @("add", "--all", "--force", "--", $repoPath)
        }
        $processed.Add($repoPath) | Out-Null
    }
    return @($processed)
}

function Test-OneCSourceRepoPath {
    param([string]$RepoPath)

    $normalizedPath = ([string]$RepoPath).Replace("\", "/").TrimStart("/")
    $exportPrefix = ((Get-ExportPath).Replace("\", "/").Trim("/")) + "/"
    $extensionsPrefix = ((Get-ExtensionsPath).Replace("\", "/").Trim("/")) + "/"
    $auxiliaryConfigurationsPrefix = "src/configs/"
    return ($normalizedPath.StartsWith($exportPrefix, [System.StringComparison]::Ordinal) -or
        $normalizedPath.StartsWith($extensionsPrefix, [System.StringComparison]::Ordinal) -or
        $normalizedPath.StartsWith($auxiliaryConfigurationsPrefix, [System.StringComparison]::Ordinal))
}

function Update-OneCSourceGitIndexFromWorktreePaths {
    param([string[]]$RepoPaths)

    foreach ($rawPath in @($RepoPaths | Where-Object { $_ } | Sort-Object -Unique)) {
        $repoPath = ([string]$rawPath).Replace("\", "/").TrimStart("/")
        if (-not (Test-OneCSourceRepoPath -RepoPath $repoPath)) {
            throw "ITL_GIT_SOURCE_REINDEX_PATH_OUTSIDE_CONTRACT: $repoPath"
        }

        $absolutePath = Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot ($repoPath.Replace("/", "\")))
        if (-not $absolutePath.StartsWith($script:ProjectRoot.TrimEnd("\", "/") + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "ITL_GIT_SOURCE_REINDEX_PATH_OUTSIDE_PROJECT: $repoPath"
        }
        if (-not (Test-Path -LiteralPath $absolutePath -PathType Leaf)) {
            Invoke-Git @("update-index", "--force-remove", "--", $repoPath)
            continue
        }

        $mode = "100644"
        $stageRecords = @(Get-GitPathList -Arguments @("ls-files", "--stage", "-z", "--", $repoPath))
        if ($stageRecords.Count -gt 0 -and [string]$stageRecords[0] -match '^(?<mode>[0-9]{6})\s') {
            $mode = $Matches["mode"]
        }
        $blob = (Get-GitOutput @("hash-object", "-w", "--no-filters", "--", $repoPath)).Trim()
        if ($blob -notmatch '^[a-f0-9]{40,64}$') {
            throw "ITL_GIT_SOURCE_REINDEX_BLOB_INVALID: path='$repoPath' blob='$blob'"
        }
        Invoke-Git @("update-index", "--add", "--cacheinfo", "$mode,$blob,$repoPath")
    }
}

function Resolve-PlatformExecutablePath {
    param([string]$Path)

    if (-not $Path) {
        return $Path
    }

    $resolvedPath = [Environment]::ExpandEnvironmentVariables($Path.Trim())
    if (Test-DirectoryExists -Path $resolvedPath) {
        return (Join-Path $resolvedPath "1cv8.exe")
    }

    return $resolvedPath
}

function Get-PlatformPath {
    $value = Require-Value "PLATFORM_PATH or project.platformPath" (Get-Setting -EnvName "PLATFORM_PATH" -ConfigName "platformPath")
    return Resolve-PlatformExecutablePath -Path $value
}

function Resolve-EnterpriseClientExecutablePath {
    param(
        [ValidateSet("Thin", "Thick")]
        [string]$ClientType = "Thin"
    )

    $platformPath = Get-PlatformPath
    $executablePath = if ($ClientType -eq "Thin") {
        $extension = [System.IO.Path]::GetExtension($platformPath)
        if (-not $extension) { $extension = ".exe" }
        Join-Path (Split-Path -Parent $platformPath) "1cv8c$extension"
    } else {
        $platformPath
    }
    if (-not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
        $errorCode = if ($ClientType -eq "Thin") {
            "ITL_THIN_CLIENT_EXECUTABLE_MISSING"
        } else {
            "ITL_THICK_CLIENT_EXECUTABLE_MISSING"
        }
        throw "${errorCode}: $executablePath"
    }
    return $executablePath
}

function Get-SourceUsesRepository {
    # The provider of the component that owns the primary 1C contour decides for
    # every storage consumer. Projects without components keep their setting.
    if (@(Get-ConfigValue -Path 'components' -Default @()).Count -gt 0) {
        $primary = Get-ItlPrimaryComponent
        if ($null -ne $primary) { return ($primary.sourceProvider -eq 'onec-storage') }
    }
    $value = Get-Setting -EnvName "SOURCE_USES_REPOSITORY" -ConfigName "sourceUsesRepository" -Default $true
    return ConvertTo-BoolSetting -Value $value -Default $true
}

function Get-SourceRepositoryUpdateModeState {
    $raw = [string](Get-Setting `
        -EnvName "SOURCE_REPOSITORY_UPDATE_MODE" `
        -ConfigName "sourceRepositoryUpdateMode" `
        -Default "workflow")
    $normalized = $raw.Trim().ToLowerInvariant()
    if (-not $normalized) {
        $normalized = "workflow"
    }
    return [pscustomobject]@{
        raw = $raw
        effective = $normalized
        valid = $normalized -in @("workflow", "external")
    }
}

function Get-SourceRepositoryUpdateMode {
    $state = Get-SourceRepositoryUpdateModeState
    if (-not $state.valid) {
        throw "SOURCE_REPOSITORY_UPDATE_MODE_INVALID: '$($state.raw)'. Use workflow or external."
    }
    return [string]$state.effective
}

function Get-WebPublishByDefault {
    $envValue = Get-EnvValue -Name "WEB_PUBLISH_BY_DEFAULT"
    if ($null -ne $envValue -and -not [string]::IsNullOrWhiteSpace([string]$envValue)) {
        return ConvertTo-BoolSetting -Value $envValue -Default $false
    }

    return ConvertTo-BoolSetting -Value (Get-ConfigValue -Path "web.publishByDefault" -Default $false) -Default $false
}

function Get-WebPublishAuto {
    $envValue = Get-EnvValue -Name "WEB_PUBLISH_AUTO"
    if ($null -ne $envValue -and -not [string]::IsNullOrWhiteSpace([string]$envValue)) {
        return ConvertTo-BoolSetting -Value $envValue -Default $false
    }

    return ConvertTo-BoolSetting -Value (Get-ConfigValue -Path "web.publishAuto" -Default $false) -Default $false
}

function Get-DefaultWebInstPath {
    $rawPlatformPath = Get-Setting -EnvName "PLATFORM_PATH" -ConfigName "platformPath"
    if (-not $rawPlatformPath) {
        return ""
    }

    $platformPath = Resolve-PlatformExecutablePath -Path $rawPlatformPath
    if (-not $platformPath) {
        return ""
    }

    $platformDirectory = Split-Path -Parent $platformPath
    if (-not $platformDirectory) {
        return ""
    }

    $candidate = Join-Path $platformDirectory "webinst.exe"
    if (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction SilentlyContinue) {
        return $candidate
    }

    return ""
}

function Get-WebInstPath {
    $configured = Get-Setting -EnvName "WEBINST_PATH" -ConfigName "web.webInstPath"
    if ($configured) {
        return [Environment]::ExpandEnvironmentVariables(([string]$configured).Trim())
    }

    return Get-DefaultWebInstPath
}

function Remove-ApacheInlineComment {
    param([string]$Line)

    $inQuote = $false
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $ch = $Line[$i]
        if ($ch -eq '"') {
            $inQuote = -not $inQuote
        } elseif ($ch -eq '#' -and -not $inQuote) {
            return $Line.Substring(0, $i)
        }
    }

    return $Line
}

function ConvertFrom-ApacheConfigToken {
    param([AllowNull()][string]$Value)

    if ($null -eq $Value) {
        return ""
    }

    $text = $Value.Trim()
    if (($text.StartsWith('"') -and $text.EndsWith('"')) -or ($text.StartsWith("'") -and $text.EndsWith("'"))) {
        $text = $text.Substring(1, $text.Length - 2)
    }
    return $text
}

function Resolve-ApacheConfigPathValue {
    param(
        [AllowNull()][string]$Value,
        [hashtable]$Variables,
        [string]$BasePath
    )

    $text = ConvertFrom-ApacheConfigToken -Value $Value
    if (-not $text) {
        return ""
    }

    foreach ($key in @($Variables.Keys)) {
        $text = $text.Replace(('${' + $key + '}'), [string]$Variables[$key])
    }
    $text = [Environment]::ExpandEnvironmentVariables($text)

    if (-not [System.IO.Path]::IsPathRooted($text) -and $BasePath) {
        $text = Join-Path $BasePath $text
    }

    try {
        return [System.IO.Path]::GetFullPath($text)
    } catch {
        return $text
    }
}

function Get-ApacheListenPort {
    param([string]$Value)

    $token = ConvertFrom-ApacheConfigToken -Value (($Value.Trim() -split "\s+")[0])
    if ($token -match '^\d+$') {
        return [int]$token
    }
    if ($token -match ':(\d+)$') {
        return [int]$matches[1]
    }
    if ($token -match '\]:(\d+)$') {
        return [int]$matches[1]
    }
    return 80
}

function Read-ApacheHttpdConfig {
    param([string]$Path)

    $fullPath = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
    $confDirectory = Split-Path -Parent $fullPath
    $defaultServerRoot = Split-Path -Parent $confDirectory
    $variables = @{}
    $serverRoot = $defaultServerRoot
    $documentRoot = ""
    $listenPort = 80

    foreach ($rawLine in Read-Utf8Lines -Path $fullPath) {
        $line = (Remove-ApacheInlineComment -Line $rawLine).Trim()
        if (-not $line) {
            continue
        }

        if ($line -match '^\s*Define\s+([^\s]+)\s+(.+)$') {
            $name = $matches[1]
            $value = Resolve-ApacheConfigPathValue -Value $matches[2] -Variables $variables -BasePath $serverRoot
            $variables[$name] = $value
            continue
        }

        if ($line -match '^\s*ServerRoot\s+(.+)$') {
            $serverRoot = Resolve-ApacheConfigPathValue -Value $matches[1] -Variables $variables -BasePath $serverRoot
            continue
        }

        if (-not $documentRoot -and $line -match '^\s*DocumentRoot\s+(.+)$') {
            $documentRoot = Resolve-ApacheConfigPathValue -Value $matches[1] -Variables $variables -BasePath $serverRoot
            continue
        }

        if ($line -match '^\s*Listen\s+(.+)$') {
            $listenPort = Get-ApacheListenPort -Value $matches[1]
            continue
        }
    }

    if (-not $documentRoot) {
        throw "DocumentRoot was not found in Apache config: $fullPath"
    }

    $urlBase = if ($listenPort -eq 80) { "http://localhost" } else { "http://localhost:$listenPort" }
    return [pscustomobject]@{
        found = $true
        httpdConfPath = $fullPath
        documentRoot = $documentRoot
        listenPort = $listenPort
        publicationRoot = (Join-Path $documentRoot "1c")
        publicationUrlBase = $urlBase
    }
}

function Get-ExecutablePathFromCommandLine {
    param([AllowNull()][string]$CommandLine)

    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        return ""
    }

    $text = $CommandLine.Trim()
    if ($text.StartsWith('"')) {
        $endQuote = $text.IndexOf('"', 1)
        if ($endQuote -gt 1) {
            return $text.Substring(1, $endQuote - 1)
        }
    }

    if ($text -match '^(.*?\.exe)(\s|$)') {
        return $matches[1]
    }

    return ""
}

function Get-CommandLineSwitchValue {
    param(
        [AllowNull()][string]$CommandLine,
        [string]$Switch
    )

    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        return ""
    }

    $pattern = '(?i)(?:^|\s)' + [regex]::Escape($Switch) + '\s+(?:"([^"]+)"|(\S+))'
    if ($CommandLine -match $pattern) {
        if ($matches[1]) {
            return $matches[1]
        }
        return $matches[2]
    }

    return ""
}

function New-ApacheConfigCandidate {
    param(
        [string]$Path,
        [string]$Source
    )

    if (-not $Path) {
        return $null
    }

    $resolved = [Environment]::ExpandEnvironmentVariables($Path)
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $null
    }

    return [pscustomobject]@{
        path = [System.IO.Path]::GetFullPath($resolved)
        source = $Source
    }
}

function Get-ApacheConfigCandidates {
    $candidates = New-Object System.Collections.ArrayList
    $seen = @{}

    $addCandidate = {
        param([string]$Path, [string]$Source)
        $candidate = New-ApacheConfigCandidate -Path $Path -Source $Source
        if ($candidate -and -not $seen.ContainsKey($candidate.path.ToLowerInvariant())) {
            $seen[$candidate.path.ToLowerInvariant()] = $true
            [void]$candidates.Add($candidate)
        }
    }

    $configuredConf = Get-Setting -EnvName "APACHE_HTTPD_CONF_PATH" -ConfigName "web.apacheHttpdConfPath"
    if ($configuredConf) {
        & $addCandidate $configuredConf "APACHE_HTTPD_CONF_PATH"
    }

    & $addCandidate (Join-Path (Get-ApacheInstallRoot) "conf\httpd.conf") "APACHE_INSTALL_ROOT"

    try {
        $services = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object {
            ($_.PathName -match 'httpd\.exe') -or ($_.Name -match 'apache|httpd') -or ($_.DisplayName -match 'apache|httpd')
        })
        foreach ($service in $services) {
            $serviceRoot = Get-CommandLineSwitchValue -CommandLine $service.PathName -Switch "-d"
            $serviceConf = Get-CommandLineSwitchValue -CommandLine $service.PathName -Switch "-f"
            if ($serviceConf) {
                if (-not [System.IO.Path]::IsPathRooted($serviceConf) -and $serviceRoot) {
                    $serviceConf = Join-Path $serviceRoot $serviceConf
                }
                & $addCandidate $serviceConf "Windows service $($service.Name)"
            }

            $serviceExe = Get-ExecutablePathFromCommandLine -CommandLine $service.PathName
            if ($serviceExe) {
                $exeRoot = Split-Path -Parent (Split-Path -Parent $serviceExe)
                & $addCandidate (Join-Path $exeRoot "conf\httpd.conf") "Windows service $($service.Name)"
            }
        }
    } catch {
        # Service discovery is best-effort; continue with PATH and standard folders.
    }

    $httpdCommand = Get-Command httpd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($httpdCommand -and $httpdCommand.Source) {
        $httpdRoot = Split-Path -Parent (Split-Path -Parent $httpdCommand.Source)
        & $addCandidate (Join-Path $httpdRoot "conf\httpd.conf") "PATH httpd.exe"
    }

    $standardRoots = @(
        "C:\Apache24",
        "C:\Apache2.4",
        "C:\Apache",
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Apache24"),
        (Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Apache Software Foundation\Apache2.4")
    )
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)", "Process")
    if ($programFilesX86) {
        $standardRoots += (Join-Path $programFilesX86 "Apache Software Foundation\Apache2.4")
    }

    foreach ($root in @($standardRoots | Where-Object { $_ } | Select-Object -Unique)) {
        & $addCandidate (Join-Path $root "conf\httpd.conf") "standard path"
    }

    return @($candidates)
}

function Find-ApacheConfig {
    $errors = @()
    foreach ($candidate in Get-ApacheConfigCandidates) {
        try {
            $parsed = Read-ApacheHttpdConfig -Path $candidate.path
            $parsed | Add-Member -NotePropertyName source -NotePropertyValue $candidate.source -Force
            return $parsed
        } catch {
            $errors += "$($candidate.path): $($_.Exception.Message)"
        }
    }

    $message = "Apache/httpd config was not found. Prepare the web server outside ITL workflow, or set APACHE_HTTPD_CONF_PATH/WEB_PUBLICATION_ROOT/WEB_PUBLICATION_URL_BASE, then rerun detect-web-publication or check-tools."
    if ($errors.Count -gt 0) {
        $message += " Checked candidates: $($errors -join '; ')"
    }

    return [pscustomobject]@{
        found = $false
        httpdConfPath = ""
        documentRoot = ""
        listenPort = $null
        publicationRoot = ""
        publicationUrlBase = ""
        source = ""
        message = $message
    }
}

function Get-ConfigUrlBaseOverride {
    $envValue = Get-EnvValue -Name "WEB_PUBLICATION_URL_BASE"
    if ($envValue) {
        return $envValue
    }

    $configValue = Get-ConfigValue -Path "web.publicationUrlBase"
    if ($configValue -and $configValue -ne "http://localhost") {
        return $configValue
    }

    return ""
}

function Get-EffectiveApacheSettings {
    $detected = Find-ApacheConfig
    $webInstPath = Get-WebInstPath
    $publicationRootOverride = Get-Setting -EnvName "WEB_PUBLICATION_ROOT" -ConfigName "web.publicationRoot"
    $publicationUrlOverride = Get-ConfigUrlBaseOverride
    $apacheKind = Get-Setting -EnvName "APACHE_KIND" -ConfigName "web.apacheKind" -Default "apache24"

    $publicationRoot = $publicationRootOverride
    if (-not $publicationRoot -and $detected.found) {
        $publicationRoot = $detected.publicationRoot
    }

    $publicationUrlBase = $publicationUrlOverride
    if (-not $publicationUrlBase -and $detected.found) {
        $publicationUrlBase = $detected.publicationUrlBase
    }
    if (-not $publicationUrlBase) {
        $publicationUrlBase = "http://localhost"
    }

    $httpdConfPath = ""
    if ($detected.found) {
        $httpdConfPath = $detected.httpdConfPath
    }

    $hasManualPublicationRoot = -not [string]::IsNullOrWhiteSpace([string]$publicationRootOverride)
    $webInstOk = ($webInstPath -and (Test-Path -LiteralPath $webInstPath -PathType Leaf -ErrorAction SilentlyContinue))
    $ready = ([bool]$webInstOk -and -not [string]::IsNullOrWhiteSpace([string]$publicationRoot) -and ($detected.found -or $hasManualPublicationRoot))

    return [pscustomobject]@{
        ready = $ready
        webInstPath = $webInstPath
        webInstOk = [bool]$webInstOk
        apacheKind = $apacheKind
        apacheFound = [bool]$detected.found
        apacheSource = $detected.source
        message = $(if ($detected.found) { "Apache detected from $($detected.source)" } else { $detected.message })
        httpdConfPath = $httpdConfPath
        documentRoot = $detected.documentRoot
        listenPort = $detected.listenPort
        publicationRoot = $publicationRoot
        publicationUrlBase = $publicationUrlBase
        manualPublicationRoot = $hasManualPublicationRoot
    }
}

function Set-DotEnvValues {
    param([hashtable]$Values)

    $protectedKeys = Get-Variable -Name ItlWorkflowPreservedDotEnvKeys -Scope Script -ErrorAction SilentlyContinue
    if ($protectedKeys -and $protectedKeys.Value.Count) {
        $Values = $Values.Clone()
        foreach ($key in $protectedKeys.Value) { $Values.Remove($key) }
        if (-not $Values.Count) { return }
    }
    $path = Join-Path $script:ProjectRoot ".dev.env"
    $text = ""
    $hasUtf8Bom = $false
    if (Test-Path -LiteralPath $path) {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $hasUtf8Bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $text = (Get-Utf8Encoding).GetString($bytes)
        if ($hasUtf8Bom) { $text = $text.Substring(1) }
    }

    $updated = Update-DotEnvAssignments -Text $text -Values $Values
    if ($updated -ceq $text) { return }
    # The shared atomic writer emits no preamble; a target-only prefix preserves the existing BOM.
    if ($hasUtf8Bom) { $updated = [string][char]0xFEFF + $updated }
    Write-Utf8TextAtomic -Path $path -Value $updated
}

function Update-DotEnvAssignments {
    param([string]$Text, [hashtable]$Values)

    # Replace only owned value spans; retain every other character and original line separator.
    $updated = $Text
    $seen = @{}
    $assignments = [regex]::Matches($text, '(?:\A|(?<=[\r\n]))[^\S\r\n]*([A-Za-z_][A-Za-z0-9_]*)=([^\r\n]*)')
    for ($index = $assignments.Count - 1; $index -ge 0; $index--) {
        $assignment = $assignments[$index]
        $name = $assignment.Groups[1].Value
        if ($Values.ContainsKey($name)) {
            $value = $assignment.Groups[2]
            $updated = $updated.Substring(0, $value.Index) + [string]$Values[$name] + $updated.Substring($value.Index + $value.Length)
            $seen[$name] = $true
        }
    }

    [string[]]$missingNames = @($Values.Keys | Where-Object { -not $seen.ContainsKey($_) })
    [Array]::Sort($missingNames, [StringComparer]::Ordinal)
    if ($missingNames.Count -gt 0) {
        $newLine = [regex]::Match($text, '\r\n|\n|\r').Value
        if (-not $newLine) { $newLine = [Environment]::NewLine }
        if ($updated -and -not $updated.EndsWith("`n") -and -not $updated.EndsWith("`r")) { $updated += $newLine }
        foreach ($name in $missingNames) { $updated += "$name=$($Values[$name])$newLine" }
    }

    return $updated
}

function Get-WorkflowTemplatePath {
    param([Parameter(Mandatory = $true)][string]$Name)

    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add((Join-Path $script:ProjectRoot "templates\$Name"))
    if ($script:Agent1cCoreRoot) {
        $packageRoot = [IO.Path]::GetFullPath((Join-Path $script:Agent1cCoreRoot "..\..\..\..\.."))
        $candidates.Add((Join-Path $packageRoot "templates\$Name"))
    }
    foreach ($candidate in @($candidates | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction SilentlyContinue) { return $candidate }
    }
    throw "Workflow package is missing canonical template '$Name'. Checked: $($candidates -join ', ')"
}

function New-DefaultProjectConfig {
    $templatePath = Get-WorkflowTemplatePath -Name "project.json"
    return ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $templatePath | ConvertFrom-Json)
}

function Get-EffectiveWebPublicationSettings {
    return Get-EffectiveApacheSettings
}

function New-DefaultDependencyLockManifest {
    $templatePath = Get-WorkflowTemplatePath -Name "dependency-lock.json"
    return ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $templatePath | ConvertFrom-Json)
}

function Get-DependencyLockPath {
    if (-not $script:DependencyLockPath) {
        $script:DependencyLockPath = Join-Path $script:ProjectRoot ".agent-1c\dependency-lock.json"
    }
    return $script:DependencyLockPath
}

function Read-DependencyLockManifest {
    $path = Get-DependencyLockPath
    if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
        return Read-Utf8Text -Path $path | ConvertFrom-Json
    }
    return [pscustomobject](New-DefaultDependencyLockManifest)
}

function Write-DependencyLockManifest {
    param([object]$Manifest)

    Write-Utf8TextAtomic -Path (Get-DependencyLockPath) -Value (($Manifest | ConvertTo-Json -Depth 100) + [Environment]::NewLine)
}

function Ensure-DependencyLockManifest {
    $path = Get-DependencyLockPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)) {
        Write-DependencyLockManifest -Manifest (New-DefaultDependencyLockManifest)
    }
}

function Get-DependencyMode {
    return 'workflow'
}

function Test-ItlLocalProject {
    return ((Get-ConfigValue -Path catalogMode -Default '') -eq 'local' -and
        -not (Get-ConfigValue -Path productProject -Default $null))
}

function Get-BaseConfigurationVersion {
    # Only explicit local initialization opts out of the historical PM5 default.
    # A later catalog binding still owns its family, including after a restart.
    if ((Get-ConfigValue -Path catalogMode -Default '') -eq 'local') {
        $family = [string](Get-ConfigValue -Path baseConfigurationVersion -Default '')
        if (-not $family) {
            $binding = Get-ConfigValue -Path productProject -Default $null
            if (-not $binding) { return '' }
            . Import-ItlProductProject
            $applied = Read-ItlProductProjectRecord applied
            if (-not $applied -or $applied.context.projectId -cne $binding.projectId -or
                $applied.context.productId -cne $binding.productId) { return '' }
            $family = [string](Get-ItlCatalogField $applied.context 'baseConfigurationVersion' '')
            if (-not $family) { return '' }
        }
        return ConvertTo-BaseConfigurationVersion -Value $family
    }
    $value = Get-Setting -EnvName "BASE_CONFIGURATION_VERSION" -ConfigName "baseConfigurationVersion" -Default "PM5"
    return ConvertTo-BaseConfigurationVersion -Value $value
}

function Test-ProductDocsMcpAllowed {
    # A project bound to the product registry follows the productDocs role of
    # its applied context. An unbound (legacy) project, or one whose role is
    # not resolved yet, keeps the previous PM5 family rule.
    $resolution = Get-ProductDocsRegistryResolution
    if ($resolution -eq "resolved") { return $true }
    if ($resolution -eq "disabled") { return $false }
    return ((Get-BaseConfigurationVersion) -eq "PM5")
}

function Get-ProductDocsRegistryResolution {
    try {
        if ($null -eq (Get-ConfigValue -Path "productProject" -Default $null)) { return "" }
        $path = Join-Path $script:ProjectRoot ".agent-1c\mcp\product-context-applied.json"
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return "" }
        $record = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop
        if ([IO.Path]::GetFullPath([string]$record.projectRoot).TrimEnd('\') -ine [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\')) { return "" }
        $role = $record.context.roles.PSObject.Properties["productDocs"]
        if ($null -eq $role) { return "" }
        return [string]$role.Value.resolution
    } catch {
        return ""
    }
}

function Set-ProjectBaseConfigurationVersion {
    param([string]$Version, [switch]$LocalProject)

    $normalizedVersion = if ($LocalProject -and -not $Version) { '' } else { ConvertTo-BaseConfigurationVersion -Value $Version }
    $config = if (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf -ErrorAction SilentlyContinue) {
        ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json)
    } else {
        New-DefaultProjectConfig
    }
    if ($LocalProject) { $config['catalogMode'] = 'local' }
    $config["baseConfigurationVersion"] = $normalizedVersion
    Write-Utf8Text -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    Read-ProjectConfig
}

function Get-ConfigValueFromObject {
    param(
        [AllowNull()][object]$Object,
        [string]$Path,
        [object]$Default = $null
    )

    $node = $Object
    foreach ($part in $Path.Split(".")) {
        if ($null -eq $node) {
            return $Default
        }
        if ($node -is [System.Collections.IDictionary]) {
            if (-not $node.Contains($part)) {
                return $Default
            }
            $node = $node[$part]
            continue
        }
        $prop = $node.PSObject.Properties[$part]
        if ($null -eq $prop) {
            return $Default
        }
        $node = $prop.Value
    }
    if ($null -eq $node) {
        return $Default
    }
    if ($node -is [string] -and $node -eq "") {
        return $Default
    }
    return $node
}

function Set-DependencyLockMode {
    param([string]$Mode)

    $normalizedMode = ConvertTo-DependencyMode -Value $Mode
    Ensure-DependencyLockManifest
    $manifest = ConvertTo-Agent1cHashtable -Object (Read-DependencyLockManifest)
    $manifest["mode"] = $normalizedMode
    Write-DependencyLockManifest -Manifest $manifest

    $config = if (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf -ErrorAction SilentlyContinue) {
        ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json)
    } else {
        New-DefaultProjectConfig
    }
    $config["dependencyMode"] = $normalizedMode
    Write-Utf8Text -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    Read-ProjectConfig
}

function Get-DependencyLockEntry {
    param([string]$Name)

    $manifest = Read-DependencyLockManifest
    return Get-ConfigValueFromObject -Object $manifest -Path "dependencies.$Name" -Default $null
}

function Get-GitHubApiHeaders {
    $headers = @{
        "User-Agent" = "1c-agent-workflow"
        "Accept" = "application/vnd.github+json"
    }

    $token = [string](Get-EnvValue -Name "GITHUB_TOKEN" -Default "")
    if (-not $token) {
        $token = [string](Get-EnvValue -Name "GH_TOKEN" -Default "")
    }
    if ($token) {
        $headers["Authorization"] = "Bearer $token"
    }

    return $headers
}

function Invoke-GitHubApiRestMethod {
    param([string]$Uri)

    return Invoke-RestMethod -Uri $Uri -Headers (Get-GitHubApiHeaders)
}

function Get-GitHubApiResponseHeader {
    param(
        [AllowNull()][object]$Headers,
        [string]$Name
    )

    if ($null -eq $Headers) {
        return ""
    }
    try {
        $value = $Headers[$Name]
        if ($value) {
            return ([string]$value).Trim()
        }
    } catch {
    }
    return ""
}

function Get-GitHubApiFailureInfo {
    param([AllowNull()][object]$ErrorRecord)

    $exception = if ($null -ne $ErrorRecord) { $ErrorRecord.Exception } else { $null }
    $response = if ($null -ne $exception -and $null -ne $exception.PSObject.Properties["Response"]) { $exception.Response } else { $null }
    $statusCode = 0
    $headers = $null
    try {
        if ($null -ne $response) {
            $statusCode = [int]$response.StatusCode
            $headers = $response.Headers
        }
    } catch {
    }
    if ($statusCode -eq 0 -and $null -ne $exception) {
        try {
            $statusCode = [int]$exception.Data["StatusCode"]
        } catch {
        }
    }

    $message = if ($null -ne $exception) { [string]$exception.Message } else { "" }
    $remaining = Get-GitHubApiResponseHeader -Headers $headers -Name "X-RateLimit-Remaining"
    $reset = Get-GitHubApiResponseHeader -Headers $headers -Name "X-RateLimit-Reset"
    $rateLimited = ($statusCode -eq 429 -or ($statusCode -eq 403 -and ($remaining -eq "0" -or $message -match '(?i)rate limit')))

    return [pscustomobject]@{
        statusCode = $statusCode
        remaining = $remaining
        reset = $reset
        rateLimited = $rateLimited
        message = $message
    }
}

function Get-DependencyLockRateLimitFallbackInfo {
    param(
        [string]$LockPath,
        [string]$AssetNameLike = "",
        [string]$DefaultFileName = ""
    )

    $parts = $LockPath -split '\.', 2
    $entry = Get-WorkflowDependencyEntry -Name $parts[0]
    if ($parts.Count -eq 2) { $entry = Get-ConfigValueFromObject $entry $parts[1] $null }
    $version = [string](Get-ConfigValueFromObject -Object $entry -Path "version" -Default "")
    $url = [string](Get-ConfigValueFromObject -Object $entry -Path "url" -Default "")
    $sha256 = [string](Get-ConfigValueFromObject -Object $entry -Path "sha256" -Default "")
    $name = [string](Get-ConfigValueFromObject -Object $entry -Path "assetName" -Default "")
    if (-not $name -and $url) {
        $name = Split-Path -Leaf $url
    }
    if (-not $name) {
        $name = $DefaultFileName
    }
    if (-not $version -or -not $url -or -not $sha256 -or ($AssetNameLike -and (-not $name -or $name -notlike $AssetNameLike))) {
        return $null
    }

    return [pscustomobject]@{
        url = $url
        name = $name
        version = $version
        expectedSha256 = $sha256
        source = "dependency-lock rate-limit fallback"
    }
}

function Get-GitHubReleaseRateLimitFallbackInfo {
    param(
        [string]$Repository,
        [string]$AssetNameLike,
        [string]$DefaultFileName
    )

    $lockPath = switch ("$Repository|$AssetNameLike") {
        "ROCTUP/1c-mcp-toolkit|MCP_Toolkit.epf" { "roctupMcpToolkit"; break }
        "1c-neurofish/onec-client-mcp-devkit|client_mcp.cfe" { "vanessaMcp.clientMcp"; break }
        "Pr-Mex/vanessa-automation|VAExtension*.cfe" { "vanessaMcp.vaExtension"; break }
        default { "" }
    }
    if (-not $lockPath) {
        return $null
    }
    return Get-DependencyLockRateLimitFallbackInfo -LockPath $lockPath -AssetNameLike $AssetNameLike -DefaultFileName $DefaultFileName
}

function Test-DependencyLockRateLimitFallbackSource {
    param([string]$Source)
    return $Source -eq "dependency-lock rate-limit fallback"
}

function Get-GitHubRateLimitRecoveryMessage {
    param(
        [string]$Operation,
        [object]$FailureInfo
    )

    $resetSuffix = ""
    $reset = [string](Get-ConfigValueFromObject -Object $FailureInfo -Path "reset" -Default "")
    if ($reset) {
        try {
            $resetAt = [DateTimeOffset]::FromUnixTimeSeconds([int64]$reset).ToLocalTime().ToString("u")
            $resetSuffix = " GitHub reports the limit resets at $resetAt."
        } catch {
        }
    }
    return "GitHub API rate limit reached while $Operation. Set GITHUB_TOKEN (or GH_TOKEN) in the process environment or .dev.env, or provide a complete compatible dependency lock.$resetSuffix"
}

function ConvertTo-DependencyLockComparableValue {
    param([object]$Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
        $normalized = [ordered]@{}
        foreach ($key in @($Value.Keys | Sort-Object)) {
            if ([string]$key -eq "updatedAt") { continue }
            $normalized[[string]$key] = ConvertTo-DependencyLockComparableValue -Value $Value[$key]
        }
        return [pscustomobject]$normalized
    }
    if ($Value -is [pscustomobject]) {
        $normalized = [ordered]@{}
        foreach ($property in @($Value.PSObject.Properties | Sort-Object Name)) {
            if ([string]$property.Name -eq "updatedAt") { continue }
            $normalized[[string]$property.Name] = ConvertTo-DependencyLockComparableValue -Value $property.Value
        }
        return [pscustomobject]$normalized
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        # A foreach statement keeps string items unwrapped; ForEach-Object wraps them in
        # PSObject, which Windows PowerShell serializes as {"Length":N}.
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($item in $Value) { $items.Add((ConvertTo-DependencyLockComparableValue -Value $item)) }
        return ,$items.ToArray()
    }
    return $Value
}

function Get-WorkflowManagedDependencyLockEntryNames {
    param([object]$TemplateManifest = $null)

    if ($null -eq $TemplateManifest) {
        $TemplateManifest = New-DefaultDependencyLockManifest
    }
    $templateDependenciesValue = Get-ConfigValueFromObject -Object $TemplateManifest -Path "dependencies" -Default $null
    if ($null -eq $templateDependenciesValue) {
        throw "WORKFLOW_MANAGED_DEPENDENCY_TEMPLATE_INVALID: templates/dependency-lock.json has no dependencies object."
    }
    $templateDependencies = ConvertTo-Agent1cHashtable -Object $templateDependenciesValue
    $names = @($templateDependencies.Keys | Where-Object { [string]$_ -ne "workflowPackage" } | Sort-Object)
    if ($names.Count -eq 0) {
        throw "WORKFLOW_MANAGED_DEPENDENCY_TEMPLATE_INVALID: templates/dependency-lock.json has no workflow-managed dependency entries."
    }
    return @($names)
}

function Get-MissingDependencyLockValuePaths {
    param(
        [AllowNull()][object]$Current,
        [AllowNull()][object]$Template,
        [string]$Prefix
    )

    $templateIsMap = $Template -is [System.Collections.IDictionary] -or $Template -is [pscustomobject]
    if ($templateIsMap) {
        $currentIsMap = $Current -is [System.Collections.IDictionary] -or $Current -is [pscustomobject]
        if (-not $currentIsMap) {
            return @($Prefix)
        }
        $templateMap = ConvertTo-Agent1cHashtable -Object $Template
        $currentMap = ConvertTo-Agent1cHashtable -Object $Current
        $missing = [System.Collections.Generic.List[string]]::new()
        foreach ($key in @($templateMap.Keys | Sort-Object)) {
            if ([string]$key -eq "updatedAt") { continue }
            $path = "$Prefix.$key"
            if (-not $currentMap.Contains($key)) {
                $missing.Add($path) | Out-Null
                continue
            }
            foreach ($nestedPath in @(Get-MissingDependencyLockValuePaths -Current $currentMap[$key] -Template $templateMap[$key] -Prefix $path)) {
                $missing.Add([string]$nestedPath) | Out-Null
            }
        }
        return @($missing)
    }

    $templateRequiresValue = $null -ne $Template -and (-not ($Template -is [string]) -or -not [string]::IsNullOrWhiteSpace([string]$Template))
    if ($templateRequiresValue -and ($null -eq $Current -or ($Current -is [string] -and [string]::IsNullOrWhiteSpace([string]$Current)))) {
        return @($Prefix)
    }
    return @()
}

function Merge-WorkflowManagedDependencyLockValue {
    param(
        [AllowNull()][object]$Current,
        [AllowNull()][object]$Template
    )

    $templateIsMap = $Template -is [System.Collections.IDictionary] -or $Template -is [pscustomobject]
    if (-not $templateIsMap) {
        $before = ConvertTo-Json -InputObject (ConvertTo-DependencyLockComparableValue -Value $Current) -Depth 100 -Compress
        $after = ConvertTo-Json -InputObject (ConvertTo-DependencyLockComparableValue -Value $Template) -Depth 100 -Compress
        $changed = $before -cne $after
        # Assign without a subexpression: $(...) would unroll a one-item array into its item.
        $value = $Current
        if ($changed) { $value = $Template }
        return [pscustomobject]@{ value = $value; changed = [bool]$changed }
    }

    $currentIsMap = $Current -is [System.Collections.IDictionary] -or $Current -is [pscustomobject]
    $currentMap = if ($currentIsMap) { ConvertTo-Agent1cHashtable -Object $Current } else { [ordered]@{} }
    $templateMap = ConvertTo-Agent1cHashtable -Object $Template
    $changed = -not $currentIsMap
    foreach ($key in @($templateMap.Keys)) {
        if ([string]$key -eq "updatedAt") { continue }
        $hasCurrent = $currentMap.Contains($key)
        if ([string]$key -eq "source" -and [string]$templateMap[$key] -eq "template baseline" -and
            $hasCurrent -and -not [string]::IsNullOrWhiteSpace([string]$currentMap[$key])) {
            continue
        }
        $merged = Merge-WorkflowManagedDependencyLockValue `
            -Current $(if ($hasCurrent) { $currentMap[$key] } else { $null }) `
            -Template $templateMap[$key]
        if ($merged.changed -or -not $hasCurrent) {
            $currentMap[$key] = $merged.value
            $changed = $true
        }
    }
    if ($changed -and ($templateMap.Contains("updatedAt") -or $currentMap.Contains("updatedAt"))) {
        $currentMap["updatedAt"] = (Get-Date).ToString("o")
    }
    return [pscustomobject]@{ value = $currentMap; changed = [bool]$changed }
}

function Sync-WorkflowManagedDependencyLockEntries {
    $plan = Get-WorkflowDependencyPlan
    Assert-WorkflowDependencyPlan -Plan $plan
    $pending = Get-WorkflowUpdatePendingSnapshot
    if ($null -ne $pending -and $null -eq (Get-ConfigValueFromObject $pending.receipt 'dependencyPlan' $null)) {
        $source = [pscustomobject]@{root=[string]$pending.receipt.sourceRoot;commit=[string]$pending.receipt.sourceCommit}
        Save-WorkflowUpdateSnapshotReceipt -Snapshot $pending.snapshot -Source $source -Phase ([string]$pending.receipt.phase) -Details @{dependencyPlan=$plan}
    }
    $before = ConvertTo-Agent1cHashtable -Object (Read-DependencyLockManifest)
    $manifest = Get-WorkflowDependencySyncManifest -Plan $plan -Before $before
    $persistedMode = [string]$manifest.mode
    $changed = (ConvertTo-Json (ConvertTo-DependencyLockComparableValue $before) -Depth 100 -Compress) -cne
        (ConvertTo-Json (ConvertTo-DependencyLockComparableValue $manifest) -Depth 100 -Compress)
    if ($changed) {
        Write-DependencyLockManifest -Manifest $manifest
        Write-Host 'Dependency selection synchronized to the installed workflow and explicit hotfixes.'
    }
    $config = Get-Variable -Name ConfigPath -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $config -and $config.Value -and (Test-Path -LiteralPath ([string]$config.Value))) {
        $project = Read-Utf8Text -Path ([string]$config.Value) | ConvertFrom-Json
        if ([string](Get-ConfigValueFromObject $project 'dependencyMode' '') -ne $persistedMode) {
            $project | Add-Member -NotePropertyName dependencyMode -NotePropertyValue $persistedMode -Force
            Write-Utf8TextAtomic -Path ([string]$config.Value) -Value (($project | ConvertTo-Json -Depth 100) + [Environment]::NewLine)
            Read-ProjectConfig
        }
    }
    if (Test-Path -LiteralPath (Join-Path $script:ProjectRoot '.dev.env')) {
        if ([string](Get-EnvValue -Name DEPENDENCY_MODE -Default '') -ne $persistedMode) {
            Set-DotEnvValues -Values @{ DEPENDENCY_MODE = $persistedMode }
        }
    }
    return [pscustomobject]@{ mode=$persistedMode; changed=$changed; entries=@(Get-WorkflowManagedDependencyLockEntryNames) }
}

function Update-DependencyLockEntry {
    param(
        [string]$Name,
        [hashtable]$Values
    )

    Ensure-DependencyLockManifest
    $manifest = ConvertTo-Agent1cHashtable -Object (Read-DependencyLockManifest)
    $dependencies = ConvertTo-Agent1cHashtable -Object $manifest["dependencies"]
    $entry = ConvertTo-Agent1cHashtable -Object $dependencies[$Name]
    $selected = if (@(Get-WorkflowManagedDependencyLockEntryNames) -contains $Name) { Get-WorkflowDependencyEntry -Name $Name } else { $null }
    if ($null -ne $selected) {
        $observed = Merge-WorkflowManagedDependencyLockValue -Current $selected -Template $Values
        if ((Get-WorkflowDependencyFingerprint $observed.value) -cne (Get-WorkflowDependencyFingerprint $selected)) {
            throw "DEPENDENCY_ACQUISITION_DRIFT: '$Name' returned bytes or identity outside the selected workflow/hotfix. Repair the selected artifact or use update-workflow -DependencySelectionFile."
        }
    }
    $changed = $false
    foreach ($key in @($Values.Keys)) {
        if (-not $entry.Contains($key)) {
            $changed = $true
        } else {
            $before = ConvertTo-Json -InputObject (ConvertTo-DependencyLockComparableValue -Value $entry[$key]) -Depth 100 -Compress
            $after = ConvertTo-Json -InputObject (ConvertTo-DependencyLockComparableValue -Value $Values[$key]) -Depth 100 -Compress
            if ($before -cne $after) { $changed = $true }
        }
        $entry[$key] = $Values[$key]
    }
    if (-not $changed) { return }
    $entry["updatedAt"] = (Get-Date).ToString("o")
    $dependencies[$Name] = $entry
    $manifest["dependencies"] = $dependencies
    $wire = Get-WorkflowDependencyWireFormat
    $manifest["schemaVersion"] = $wire.schemaVersion
    $manifest["mode"] = $wire.mode
    Write-DependencyLockManifest -Manifest $manifest
}

function Get-VerificationPolicy {
    $value = Get-EnvValue -Name "VERIFICATION_POLICY"
    if (-not $value) {
        $value = Get-ConfigValue -Path "verificationPolicy" -Default "warn"
    }
    $policy = ([string]$value).Trim().ToLowerInvariant()
    if (-not $policy) {
        return "warn"
    }
    if ($policy -ne "warn" -and $policy -ne "block") {
        throw "Invalid verificationPolicy: $value. Use warn or block."
    }
    return $policy
}

function New-DefaultToolsManifest {
    return [ordered]@{
        schemaVersion = 1
        tools = @(
            [ordered]@{
                id = "git"
                name = "Git"
                required = $true
                install = [ordered]@{
                    policy = "offer"
                    commands = @("winget install --id Git.Git -e")
                }
            },
            [ordered]@{
                id = "1c-platform"
                name = "1C platform"
                required = $true
                install = [ordered]@{
                    policy = "manual"
                    commands = @("Choose an installed 1C version from C:\Program Files\1cv8\*\bin\1cv8.exe or C:\Program Files (x86)\1cv8\*\bin\1cv8.exe, then set PLATFORM_PATH in .dev.env. If no version is found, install 1C:Enterprise platform manually.")
                }
            },
            [ordered]@{
                id = "apache-webinst"
                name = "Web publication"
                requiredWhenWebPublication = $true
                install = [ordered]@{
                    policy = "manual"
                    commands = @(
                        "Prepare the web server and 1C web publication tooling outside ITL workflow.",
                        "Then run: powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action configure-web-publication"
                    )
                }
            },
            [ordered]@{
                id = "vanessa-automation"
                name = "Vanessa Automation"
                required = $true
                install = [ordered]@{
                    policy = "auto"
                    commands = @(
                        "The ITL helper installs Vanessa Automation automatically during init. Manual recovery: powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action install-vanessa-automation"
                    )
                }
            }
        )
    }
}

function Ensure-WorkflowProjectFiles {
    $agentDir = Join-Path $script:ProjectRoot ".agent-1c"
    New-Item -ItemType Directory -Force -Path $agentDir | Out-Null

    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) {
        Write-Utf8Text -Path $script:ConfigPath -Value (((New-DefaultProjectConfig) | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    }

    Ensure-DependencyLockManifest

    $toolsPath = Join-Path $agentDir "tools.json"
    if (-not (Test-Path -LiteralPath $toolsPath -PathType Leaf)) {
        Write-Utf8Text -Path $toolsPath -Value (((New-DefaultToolsManifest) | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
        $script:ToolsManifestLoaded = $false
        $script:ToolsManifest = $null
    }

    Ensure-GitIgnore
}

function Get-ApacheInstallRoot {
    $value = Get-Setting -EnvName "APACHE_INSTALL_ROOT" -ConfigName "web.apacheInstallRoot" -Default "C:\Apache24"
    return [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables(([string]$value).Trim()))
}

function Test-TcpPortAvailable {
    param([int]$Port)

    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Any), $Port
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) {
            $listener.Stop()
        }
    }
}

function ConvertFrom-FileUri {
    param([string]$Value)

    if ($Value -match '^file:') {
        return ([System.Uri]$Value).LocalPath
    }

    return $Value
}

function Save-WebPublicationDetectedSettingsToDotEnv {
    param(
        [bool]$PublishByDefault = $true,
        [bool]$Auto = $true
    )

    $settings = Get-EffectiveApacheSettings
    $values = @{
        WEB_PUBLISH_BY_DEFAULT = $(if ($PublishByDefault) { "true" } else { "false" })
        WEB_PUBLISH_AUTO = $(if ($Auto) { "true" } else { "false" })
        APACHE_KIND = $settings.apacheKind
    }

    if ($settings.webInstPath) {
        $values["WEBINST_PATH"] = $settings.webInstPath
    }
    if ($settings.httpdConfPath) {
        $values["APACHE_HTTPD_CONF_PATH"] = $settings.httpdConfPath
    }
    if ($settings.publicationRoot) {
        $values["WEB_PUBLICATION_ROOT"] = $settings.publicationRoot
    }
    if ($settings.publicationUrlBase) {
        $values["WEB_PUBLICATION_URL_BASE"] = $settings.publicationUrlBase
    }

    Set-DotEnvValues -Values $values
    Write-Host "Web publication settings saved to .dev.env"
    return $settings
}

function Set-WebPublicationPolicy {
    param(
        [bool]$PublishByDefault,
        [bool]$Auto
    )

    Set-DotEnvValues -Values @{
        WEB_PUBLISH_BY_DEFAULT = $(if ($PublishByDefault) { "true" } else { "false" })
        WEB_PUBLISH_AUTO = $(if ($Auto) { "true" } else { "false" })
    }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
}

function Get-Agent1cUtf8Text {
    param([Parameter(Mandatory = $true)][string]$Value)

    return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Value))
}

function Read-WebPublicationValue {
    param(
        [string]$Prompt,
        [string]$Default = "",
        [switch]$Required
    )

    while ($true) {
        $suffix = if ($Default) { " [$Default]" } else { "" }
        $value = Read-Host ($Prompt + $suffix)
        if ([string]::IsNullOrWhiteSpace($value)) {
            $value = $Default
        }
        $value = [string]$value
        if (-not $Required -or -not [string]::IsNullOrWhiteSpace($value)) {
            return $value.Trim()
        }
        Write-Host (Get-Agent1cUtf8Text "0JfQvdCw0YfQtdC90LjQtSDQvtCx0Y/Qt9Cw0YLQtdC70YzQvdC+Lg==")
    }
}

function Read-WebPublicationSettingsInteractively {
    param(
        [bool]$PublishByDefault = $true,
        [bool]$Auto = $true
    )

    $settings = Get-EffectiveWebPublicationSettings
    Write-Host (Get-Agent1cUtf8Text "0JDQstGC0L7QvNCw0YLQuNGH0LXRgdC60LDRjyDQstC10LEt0L/Rg9Cx0LvQuNC60LDRhtC40Y8g0LjRgdC/0L7Qu9GM0LfRg9C10YIg0YHRg9GJ0LXRgdGC0LLRg9GO0YnQuNC5IHdlYmluc3Qt0YHQvtCy0LzQtdGB0YLQuNC80YvQuSDQstC10LEt0YHQtdGA0LLQtdGAIDFDLiBJVEwgd29ya2Zsb3cg0L3QtSDRg9GB0YLQsNC90LDQstC70LjQstCw0LXRgiDQuCDQvdC1INC90LDRgdGC0YDQsNC40LLQsNC10YIg0LLQtdCxLdGB0LXRgNCy0LXRgC4=")

    $webInstPath = Read-WebPublicationValue -Prompt (Get-Agent1cUtf8Text "0J/QvtC70L3Ri9C5INC/0YPRgtGMINC6IHdlYmluc3QuZXhl") -Default $settings.webInstPath -Required
    $publicationRoot = Read-WebPublicationValue -Prompt (Get-Agent1cUtf8Text "0JrQsNGC0LDQu9C+0LMg0L/Rg9Cx0LvQuNC60LDRhtC40Lk=") -Default $settings.publicationRoot -Required
    $publicationUrlBase = Read-WebPublicationValue -Prompt (Get-Agent1cUtf8Text "0JHQsNC30L7QstGL0LkgVVJMINC/0YPQsdC70LjQutCw0YbQuNC5") -Default $settings.publicationUrlBase -Required
    $apacheKind = Read-WebPublicationValue -Prompt (Get-Agent1cUtf8Text "0KLQuNC/IHdlYmluc3Q=") -Default $settings.apacheKind -Required
    $httpdConfPath = Read-WebPublicationValue -Prompt (Get-Agent1cUtf8Text "0J3QtdC+0LHRj9C30LDRgtC10LvRjNC90YvQuSDQv9GD0YLRjCDQuiDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggQXBhY2hlL2h0dHBkLCDQv9GD0YHRgtC+INC10YHQu9C4INC90LUg0L3Rg9C20LXQvQ==") -Default $settings.httpdConfPath

    $values = @{
        WEB_PUBLISH_BY_DEFAULT = $(if ($PublishByDefault) { "true" } else { "false" })
        WEB_PUBLISH_AUTO = $(if ($Auto) { "true" } else { "false" })
        WEBINST_PATH = $webInstPath
        WEB_PUBLICATION_ROOT = $publicationRoot
        WEB_PUBLICATION_URL_BASE = $publicationUrlBase
        APACHE_KIND = $apacheKind
        APACHE_HTTPD_CONF_PATH = $httpdConfPath
    }
    Set-DotEnvValues -Values $values
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    return Get-EffectiveWebPublicationSettings
}

function Ensure-WebPublicationForInit {
    param([object]$Answers)

    if (-not $Answers.webPublishByDefault) {
        Set-WebPublicationPolicy -PublishByDefault $false -Auto $false
        return
    }

    if (-not $Answers.webPublishAuto) {
        Set-WebPublicationPolicy -PublishByDefault $true -Auto $false
        return
    }

    $settings = Get-EffectiveWebPublicationSettings
    if ($settings.ready) {
        Save-WebPublicationDetectedSettingsToDotEnv -PublishByDefault $true -Auto $true | Out-Null
        Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
        return
    }

    Write-Host "Automatic web publication was requested, but the existing web publication tooling is not ready: $($settings.message)"
    if (Test-InteractiveInputAvailable) {
        try {
            $settings = Read-WebPublicationSettingsInteractively -PublishByDefault $true -Auto $true
            if ($settings.ready) {
                Write-Host "Automatic web publication is configured."
                return
            }
            Write-Warning "Web publication settings are incomplete. Automatic publication will be disabled; manual branch publication remains available."
        } catch {
            Write-Warning "Could not collect web publication settings. Automatic publication will be disabled; manual branch publication remains available. $($_.Exception.Message)"
        }
    } else {
        Write-Warning "Interactive input is unavailable. Automatic publication will be disabled; manual branch publication remains available."
    }

    Set-WebPublicationPolicy -PublishByDefault $true -Auto $false
}

function Configure-WebPublication {
    if (-not (Test-InteractiveInputAvailable)) {
        throw "configure-web-publication needs terminal input. Run it from an interactive terminal."
    }

    Write-Section "Configure web publication"
    $publishByDefault = Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0J/Rg9Cx0LvQuNC60L7QstCw0YLRjCDQuNC90YTQvtGA0LzQsNGG0LjQvtC90L3Ri9C1INCx0LDQt9GLINCy0LXRgtC+0Log0YDQsNC30YDQsNCx0L7RgtC60Lgg0L3QsCDQstC10LEt0YHQtdGA0LLQtdGA0LUg0L/QviDRg9C80L7Qu9GH0LDQvdC40Y4/") -Default (Get-WebPublishByDefault)
    if (-not $publishByDefault) {
        Set-WebPublicationPolicy -PublishByDefault $false -Auto $false
        Write-Host "Web publication disabled for new development branches."
        return
    }

    $auto = Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0J/Ri9GC0LDRgtGM0YHRjyDQsNCy0YLQvtC80LDRgtC40YfQtdGB0LrQuCDQv9GD0LHQu9C40LrQvtCy0LDRgtGMINCx0LDQt9GDINC/0YDQuCDRgdC+0LfQtNCw0L3QuNC4INCy0LXRgtC60Lgg0YDQsNC30YDQsNCx0L7RgtC60Lg/") -Default (Get-WebPublishAuto)
    if (-not $auto) {
        Set-WebPublicationPolicy -PublishByDefault $true -Auto $false
        Write-Host "Web publication enabled; branch publication will be manual."
        return
    }

    $settings = Get-EffectiveWebPublicationSettings
    if ($settings.ready) {
        Write-Host "Detected usable web publication settings."
        if (Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0JjRgdC/0L7Qu9GM0LfQvtCy0LDRgtGMINC90LDQudC00LXQvdC90YvQtSDQvdCw0YHRgtGA0L7QudC60Lgg0LTQu9GPINCw0LLRgtC+0LzQsNGC0LjRh9C10YHQutC+0Lkg0L/Rg9Cx0LvQuNC60LDRhtC40Lg/") -Default $true) {
            Save-WebPublicationDetectedSettingsToDotEnv -PublishByDefault $true -Auto $true | Out-Null
            Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
            return
        }
    }

    $settings = Read-WebPublicationSettingsInteractively -PublishByDefault $true -Auto $true
    if ($settings.ready) {
        Write-Host "Automatic web publication is configured."
        return
    }

    Set-WebPublicationPolicy -PublishByDefault $true -Auto $false
    Write-Warning "Web publication settings are incomplete. Publication remains enabled, but automatic publication is disabled."
}

function Find-Installed1CPlatforms {
    $roots = @()

    $programFiles = [Environment]::GetFolderPath("ProgramFiles")
    if ($programFiles) {
        $roots += (Join-Path $programFiles "1cv8")
    }

    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)", "Process")
    if (-not $programFilesX86) {
        $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)", "Machine")
    }
    if ($programFilesX86) {
        $roots += (Join-Path $programFilesX86 "1cv8")
    }

    $roots += @("C:\Program Files\1cv8", "C:\Program Files (x86)\1cv8")
    $roots = @($roots | Where-Object { $_ } | Select-Object -Unique)

    $items = @()
    $seen = @{}
    foreach ($root in $roots) {
        foreach ($dir in Get-ChildDirectoriesSafe -Path $root) {
            $exePath = Join-Path $dir.FullName "bin\1cv8.exe"
            if (-not (Test-Path -LiteralPath $exePath -PathType Leaf -ErrorAction SilentlyContinue)) {
                continue
            }

            $key = $exePath.ToLowerInvariant()
            if ($seen.ContainsKey($key)) {
                continue
            }
            $seen[$key] = $true

            $parsedVersion = $null
            $versionOk = [System.Version]::TryParse($dir.Name, [ref]$parsedVersion)
            $items += [pscustomobject]@{
                version = $dir.Name
                parsedVersion = $(if ($versionOk) { $parsedVersion } else { [System.Version]"0.0" })
                binPath = (Split-Path -Parent $exePath)
                exePath = $exePath
                root = $root
            }
        }
    }

    return @($items | Sort-Object @{ Expression = { $_.parsedVersion }; Descending = $true }, @{ Expression = { $_.exePath }; Descending = $false })
}

function Format-Installed1CPlatformOptions {
    param([object[]]$Platforms)

    $items = @($Platforms)
    if ($items.Count -eq 0) {
        return "No installed 1C platform versions were found under C:\Program Files\1cv8 or C:\Program Files (x86)\1cv8."
    }

    $lines = @("Installed 1C platform versions detected:")
    $index = 1
    foreach ($item in $items) {
        $lines += "$index. $($item.version) - $($item.exePath)"
        $index++
    }
    $lines += "Choose one of these 1cv8.exe paths for PLATFORM_PATH, or enter a custom full path."
    return ($lines -join "`n")
}

function Test-InteractiveInputAvailable {
    try {
        # The compact runner owns a hidden console, not a user input channel.
        # Its original log path survives legacy-runner post-copy reexec too.
        $runLog = Get-Variable -Name RunLogPath -ValueOnly -ErrorAction SilentlyContinue
        if ($runLog -and [IO.Path]::GetFileName([IO.Path]::GetDirectoryName([string]$runLog)).StartsWith('compact-', [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
        return (-not [Console]::IsInputRedirected)
    } catch {
        return $false
    }
}

function ConvertTo-YesNoBool {
    param(
        [AllowNull()][object]$Value,
        [bool]$Default = $false
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return $Default
    }

    if ($Value -is [bool]) {
        return [bool]$Value
    }

    $text = ([string]$Value).Trim().ToLowerInvariant()
    $yesMarker = -join ([char[]](0x0434, 0x0430))
    $noMarker = -join ([char[]](0x043D, 0x0435, 0x0442))
    if (@("1", "true", "yes", "y", "on", $yesMarker) -contains $text) {
        return $true
    }
    if (@("0", "false", "no", "n", "off", $noMarker, "-") -contains $text) {
        return $false
    }

    throw "Expected yes/no value, got: $Value"
}

function Read-InitRequired {
    param([string]$Prompt)

    while ($true) {
        $value = Read-Host $Prompt
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            return $value
        }
        Write-Host (Get-Agent1cUtf8Text "0JfQvdCw0YfQtdC90LjQtSDQvtCx0Y/Qt9Cw0YLQtdC70YzQvdC+Lg==")
    }
}

function Read-InitOptional {
    param([string]$Prompt)
    return (Read-Host $Prompt)
}

function Read-InitYesNo {
    param(
        [string]$Prompt,
        [bool]$Default = $false
    )

    $suffix = if ($Default) { Get-Agent1cUtf8Text "IFvQlC/QvV0=" } else { Get-Agent1cUtf8Text "IFvQtC/QnV0=" }
    while ($true) {
        $answer = Read-Host ($Prompt + $suffix)
        try {
            return ConvertTo-YesNoBool -Value $answer -Default $Default
        } catch {
            Write-Host (Get-Agent1cUtf8Text "0J7RgtCy0LXRgtGM0YLQtSDQtNCwINC40LvQuCDQvdC10YIu")
        }
    }
}

function Read-InitInfoBaseKind {
    while ($true) {
        $answer = (Read-Host (Get-Agent1cUtf8Text "0KLQuNC/INC40YHRhdC+0LTQvdC+0Lkg0LjQvdGE0L7RgNC80LDRhtC40L7QvdC90L7QuSDQsdCw0LfRizogZmlsZSDQuNC70Lggc2VydmVyIFtmaWxlXQ==")).Trim().ToLowerInvariant()
        if (-not $answer) {
            return "file"
        }
        if ($answer -eq "file" -or $answer -eq "server") {
            return $answer
        }
        Write-Host (Get-Agent1cUtf8Text "0JLQstC10LTQuNGC0LUgJ2ZpbGUnINC40LvQuCAnc2VydmVyJy4=")
    }
}

function Read-InitBaseConfigurationVersion {
    while ($true) {
        $answer = (Read-Host "Base configuration version: PM4 or PM5 [PM5]").Trim()
        try {
            return ConvertTo-BaseConfigurationVersion -Value $answer
        } catch {
            Write-Host "Enter PM4 or PM5."
        }
    }
}

function Read-InitPlatformPath {
    $platforms = @(Find-Installed1CPlatforms)
    if ($platforms.Count -gt 0) {
        Write-Host (Get-Agent1cUtf8Text "0J3QsNC50LTQtdC90L3Ri9C1INCy0LXRgNGB0LjQuCDQv9C70LDRgtGE0L7RgNC80YsgMUM6")
        for ($i = 0; $i -lt $platforms.Count; $i++) {
            Write-Host ("{0}. {1} - {2}" -f ($i + 1), $platforms[$i].version, $platforms[$i].exePath)
        }

        while ($true) {
            $answer = Read-Host (Get-Agent1cUtf8Text "0JLRi9Cx0LXRgNC40YLQtSDQvdC+0LzQtdGAINC/0LvQsNGC0YTQvtGA0LzRiyDQuNC70Lgg0LLQstC10LTQuNGC0LUg0L/QvtC70L3Ri9C5INC/0YPRgtGMINC6IDFjdjguZXhl")
            $index = 0
            if ([int]::TryParse($answer, [ref]$index) -and $index -ge 1 -and $index -le $platforms.Count) {
                return $platforms[$index - 1].exePath
            }
            if (-not [string]::IsNullOrWhiteSpace($answer)) {
                return $answer
            }
        }
    }

    return Read-InitRequired (Get-Agent1cUtf8Text "0J/QvtC70L3Ri9C5INC/0YPRgtGMINC6IDFjdjguZXhl")
}

function Get-AnswerValue {
    param(
        [object]$Answers,
        [string[]]$Names,
        [object]$Default = $null
    )

    foreach ($name in $Names) {
        $prop = $Answers.PSObject.Properties[$name]
        if ($null -ne $prop) {
            return $prop.Value
        }
    }
    return $Default
}

function Read-InitAnswersFromJson {
    $path = Require-Value "InitAnswersPath" $InitAnswersPath
    $resolvedPath = Resolve-ProjectPath $path
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "Init answers JSON was not found: $resolvedPath"
    }
    return Read-Utf8Text -Path $resolvedPath | ConvertFrom-Json
}

function ConvertTo-SourceInfoBaseUnsafeActionProtectionMode {
    param([object]$Value)

    $mode = ([string]$Value).Trim().ToLowerInvariant()
    if (-not $mode) {
        return ""
    }
    if ($mode -notin @("manual-confirm", "defer", "confirmed")) {
        throw "Unsupported sourceInfoBaseUnsafeActionProtectionMode value: $mode. Use manual-confirm, defer, or confirmed."
    }
    return $mode
}

function Import-ItlSetupWizard {
    if (-not (Test-Path -LiteralPath 'Function:\Invoke-ItlLocalPage')) { . (Join-Path $script:Agent1cCoreRoot 'agent-1c.local-page.ps1') }
    if (-not (Test-Path -LiteralPath 'Function:\Read-ItlSetupPageAnswers')) { . (Join-Path $script:Agent1cCoreRoot 'agent-1c.setup-wizard.ps1') }
}

function Start-ItlSetupPage {
    # The questions move to the browser. The console wizard stays for a session
    # without one and for a person who prefers it.
    if (-not (Test-InteractiveInputAvailable)) { return $false }
    . Import-ItlSetupWizard
    $script:InitPageAnswers = Read-ItlSetupPageAnswers
    $script:InitWizardProjectRootConfirmed = $null -ne $script:InitPageAnswers
    return $script:InitWizardProjectRootConfirmed
}

function Save-InitSourceConnectionSettings {
    param([Parameter(Mandatory = $true)][object]$Answers)

    $requested = ConvertTo-YesNoBool -Value (Get-AnswerValue -Answers $Answers -Names @("saveSourceConnectionSettings") -Default $false) -Default $false
    if ($Answers.infoBaseKind -ne "file" -or -not $requested) { return }
    try {
        $savedPath = Save-SourceInfoBaseConnectionSettings -InfoBasePath $Answers.sourceInfoBasePath -Answers $Answers
        Write-Host ((Get-Agent1cUtf8Text "0J/QsNGA0LDQvNC10YLRgNGLINC/0L7QtNC60LvRjtGH0LXQvdC40Y8g0YHQvtGF0YDQsNC90LXQvdGLINCyINC+0YLQutGA0YvRgtC+0Lwg0LLQuNC00LU6IA==") + $savedPath)
    } catch {
        Write-Warning ((Get-Agent1cUtf8Text "0J3QtSDRg9C00LDQu9C+0YHRjCDRgdC+0YXRgNCw0L3QuNGC0Ywg0L/QsNGA0LDQvNC10YLRgNGLINC/0L7QtNC60LvRjtGH0LXQvdC40Y87INC40L3QuNGG0LjQsNC70LjQt9Cw0YbQuNGPINC/0YDQvtC00L7Qu9C20LjRgtGB0Y8g0LHQtdC3INC+0LHRidC10LPQviDRhNCw0LnQu9CwLg==") + " $($_.Exception.Message)")
    }
}

function Confirm-InitWizardProjectRoot {
    Write-Section (Get-Agent1cUtf8Text "0JzQsNGB0YLQtdGAINC40L3QuNGG0LjQsNC70LjQt9Cw0YbQuNC4")
    Write-Host ((Get-Agent1cUtf8Text "0JrQvtGA0LXQvdGMINC/0YDQvtC10LrRgtCwOiA=") + $script:ProjectRoot)
    if (-not (Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0JjQvdC40YbQuNCw0LvQuNC30LjRgNC+0LLQsNGC0YwgMUMg0L/RgNC+0LXQutGCINCyINGN0YLQvtC5INC/0LDQv9C60LU/") -Default $true)) {
        $script:InitCancelledByDeveloper = $true
        Set-RunStage -Stage "init.cancelled" -Detail "Initialization cancelled by developer at project-root confirmation."
        throw "Init canceled by developer."
    }
    $script:InitWizardProjectRootConfirmed = $true
}

function Get-SourceInfoBaseConnectionSettingsPath {
    param([Parameter(Mandatory = $true)][string]$InfoBasePath)

    $resolvedInfoBasePath = Resolve-InfoBasePath -Path $InfoBasePath
    if ([string]::IsNullOrWhiteSpace($resolvedInfoBasePath)) {
        return ""
    }
    return (Join-Path $resolvedInfoBasePath ".itl-source-credentials.json")
}

function Read-SourceInfoBaseConnectionSettings {
    param([Parameter(Mandatory = $true)][string]$InfoBasePath)

    $path = Get-SourceInfoBaseConnectionSettingsPath -InfoBasePath $InfoBasePath
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $null
    }

    try {
        $saved = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop
        $expectedNames = @("ibUser", "ibPassword", "repositoryPath", "repositoryUser", "repositoryPassword")
        $actualNames = @($saved.PSObject.Properties.Name)
        if ($actualNames.Count -ne $expectedNames.Count -or @($expectedNames | Where-Object { $actualNames -notcontains $_ }).Count -gt 0) {
            throw "The saved connection file must contain exactly: $($expectedNames -join ', ')."
        }
        foreach ($name in $expectedNames) {
            $value = $saved.PSObject.Properties[$name].Value
            if ($null -ne $value -and $value -isnot [string]) {
                throw "Saved connection value '$name' must be a JSON string or null."
            }
        }

        $result = [pscustomobject][ordered]@{
            ibUser = [string]$saved.ibUser
            ibPassword = [string]$saved.ibPassword
            repositoryPath = [string]$saved.repositoryPath
            repositoryUser = [string]$saved.repositoryUser
            repositoryPassword = [string]$saved.repositoryPassword
        }
        if ([string]::IsNullOrWhiteSpace($result.repositoryPath) -and
            (-not [string]::IsNullOrWhiteSpace($result.repositoryUser) -or -not [string]::IsNullOrWhiteSpace($result.repositoryPassword))) {
            throw "Saved repository credentials require a repositoryPath value."
        }
        if (-not [string]::IsNullOrWhiteSpace($result.repositoryPath) -and [string]::IsNullOrWhiteSpace($result.repositoryUser)) {
            throw "Saved repositoryPath requires a repositoryUser value."
        }
        return $result
    } catch {
        Write-Warning ((Get-Agent1cUtf8Text "0J3QtSDRg9C00LDQu9C+0YHRjCDQv9GA0L7Rh9C40YLQsNGC0Ywg0YHQvtGF0YDQsNC90LXQvdC90YvQtSDQv9Cw0YDQsNC80LXRgtGA0Ysg0L/QvtC00LrQu9GO0YfQtdC90LjRjzsg0LzQsNGB0YLQtdGAINC30LDQv9GA0L7RgdC40YIg0LjRhSDQt9Cw0L3QvtCy0L4u") + " $($_.Exception.Message) File: $path")
        return $null
    }
}

function Save-SourceInfoBaseConnectionSettings {
    param(
        [Parameter(Mandatory = $true)][string]$InfoBasePath,
        [Parameter(Mandatory = $true)][object]$Answers
    )

    Assert-InfoBaseAvailable -Kind "file" -Path $InfoBasePath -SettingName "source infobase"
    $path = Get-SourceInfoBaseConnectionSettingsPath -InfoBasePath $InfoBasePath
    $payload = [ordered]@{
        ibUser = [string]$Answers.ibUser
        ibPassword = [string]$Answers.ibPassword
        repositoryPath = $(if ($Answers.sourceUsesRepository) { [string]$Answers.repositoryPath } else { "" })
        repositoryUser = $(if ($Answers.sourceUsesRepository) { [string]$Answers.repositoryUser } else { "" })
        repositoryPassword = $(if ($Answers.sourceUsesRepository) { [string]$Answers.repositoryPassword } else { "" })
    }
    Write-Utf8Text -Path $path -Value (($payload | ConvertTo-Json) + [Environment]::NewLine)
    return $path
}

function Read-InitWizardFileInfoBaseAnswers {
    $sourceInfoBasePath = Read-InitRequired (Get-Agent1cUtf8Text "0JrQsNGC0LDQu9C+0LMg0LjRgdGF0L7QtNC90L7QuSDRhNCw0LnQu9C+0LLQvtC5INC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30Ys=")
    $settingsPath = Get-SourceInfoBaseConnectionSettingsPath -InfoBasePath $sourceInfoBasePath
    $saved = Read-SourceInfoBaseConnectionSettings -InfoBasePath $sourceInfoBasePath
    if ($null -ne $saved -and (Read-InitYesNo -Prompt ((Get-Agent1cUtf8Text "0JjRgdC/0L7Qu9GM0LfQvtCy0LDRgtGMINGB0L7RhdGA0LDQvdC10L3QvdGL0LUg0L/QsNGA0LDQvNC10YLRgNGLINC/0L7QtNC60LvRjtGH0LXQvdC40Y8g0Log0YTQsNC50LvQvtCy0L7QuSDQsdCw0LfQtT8g0KTQsNC50Ls6IA==") + $settingsPath) -Default $true)) {
        Write-Host (Get-Agent1cUtf8Text "0KHQvtGF0YDQsNC90LXQvdC90YvQtSDQv9Cw0YDQsNC80LXRgtGA0Ysg0L/QvtC00LrQu9GO0YfQtdC90LjRjyDQt9Cw0LPRgNGD0LbQtdC90Ys7INCy0L7Qv9GA0L7RgdGLINC+INC/0L7Qu9GM0LfQvtCy0LDRgtC10LvRj9GFLCDQv9Cw0YDQvtC70Y/RhSDQuCDRhdGA0LDQvdC40LvQuNGJ0LUg0L/RgNC+0L/Rg9GJ0LXQvdGLLg==")
        return [pscustomobject]@{
            sourceInfoBasePath = $sourceInfoBasePath
            sourceUsesRepository = -not [string]::IsNullOrWhiteSpace($saved.repositoryPath)
            ibUser = $saved.ibUser
            ibPassword = $saved.ibPassword
            repositoryPath = $saved.repositoryPath
            repositoryUser = $saved.repositoryUser
            repositoryPassword = $saved.repositoryPassword
            saveSourceConnectionSettings = $false
        }
    }

    $sourceUsesRepository = Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90LDRjyDQuNC90YTQvtGA0LzQsNGG0LjQvtC90L3QsNGPINCx0LDQt9CwINC/0L7QtNC60LvRjtGH0LXQvdCwINC6INGF0YDQsNC90LjQu9C40YnRgyDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggMUM/") -Default $true
    $result = [ordered]@{
        sourceInfoBasePath = $sourceInfoBasePath
        sourceUsesRepository = $sourceUsesRepository
        ibUser = Read-InitOptional (Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4sINC10YHQu9C4INC90LUg0LjRgdC/0L7Qu9GM0LfRg9C10YLRgdGPKQ==")
        ibPassword = ConvertFrom-OptionalPasswordAnswer (Read-InitOptional (Get-Agent1cUtf8Text "0J/QsNGA0L7Qu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk="))
        repositoryPath = ""
        repositoryUser = ""
        repositoryPassword = ""
        saveSourceConnectionSettings = $false
    }
    if ($sourceUsesRepository) {
        $result.repositoryPath = Read-InitRequired (Get-Agent1cUtf8Text "0J/Rg9GC0Ywg0Log0YXRgNCw0L3QuNC70LjRidGDINC60L7QvdGE0LjQs9GD0YDQsNGG0LjQuA==")
        $result.repositoryUser = Read-InitRequired (Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40Lg=")
        $result.repositoryPassword = ConvertFrom-OptionalPasswordAnswer (Read-InitOptional (Get-Agent1cUtf8Text "0J/QsNGA0L7Qu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk="))
    }
    $result.saveSourceConnectionSettings = Read-InitYesNo -Prompt ((Get-Agent1cUtf8Text "0KHQvtGF0YDQsNC90LjRgtGMINC/0LDRgNCw0LzQtdGC0YDRiyDQv9C+0LTQutC70Y7Rh9C10L3QuNGPINGA0Y/QtNC+0Lwg0YEg0YTQsNC50LvQvtCy0L7QuSDQsdCw0LfQvtC5INCyINC+0YLQutGA0YvRgtC+0LwgSlNPTi3RhNCw0LnQu9C1PyDQpNCw0LnQuzog") + $settingsPath) -Default $true
    return [pscustomobject]$result
}

function Read-InitWizardAnswersOnce {
    $agentTargets = @($(if ([string]::IsNullOrWhiteSpace($AgentTarget)) { Read-InitAgentTarget } else { $AgentTarget.Trim().ToLowerInvariant() }))
    $platformPath = Read-InitPlatformPath
    . Import-ItlProductProjectSetup
    $baseConfigurationVersion = Read-ItlProductProjectInitFamily
    $localProject = -not $baseConfigurationVersion
    $infoBaseKind = Read-InitInfoBaseKind

    $answers = [ordered]@{
        agentTarget = $agentTargets[0]
        agentTargets = $agentTargets
        agentModel = $AgentModel.Trim().ToLowerInvariant()
        platformPath = $platformPath
        baseConfigurationVersion = $baseConfigurationVersion
        catalogMode = $(if ($localProject) { 'local' } else { 'catalog' })
        projectId = $(if ($localProject) { '' } else { $script:PreparedCatalogCandidate.binding.projectId })
        catalogProfileId = $(if ($localProject) { '' } else { Get-ItlCatalogField $script:PreparedCatalogCandidate.binding 'profileId' '' })
        infoBaseKind = $infoBaseKind
        sourceUsesRepository = $false
        sourceInfoBasePath = ""
        sourceServerName = ""
        sourceInfoBaseName = ""
        ibUser = ""
        ibPassword = ""
        repositoryPath = ""
        repositoryUser = ""
        repositoryPassword = ""
        saveSourceConnectionSettings = $false
        webPublishByDefault = $false
        webPublishAuto = $false
        sourceInfoBaseUnsafeActionProtectionMode = "manual-confirm"
    }

    if ($infoBaseKind -eq "server") {
        $answers.sourceUsesRepository = Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90LDRjyDQuNC90YTQvtGA0LzQsNGG0LjQvtC90L3QsNGPINCx0LDQt9CwINC/0L7QtNC60LvRjtGH0LXQvdCwINC6INGF0YDQsNC90LjQu9C40YnRgyDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggMUM/") -Default $true
        $answers.sourceServerName = Read-InitRequired (Get-Agent1cUtf8Text "0JjQvNGPINGB0LXRgNCy0LXRgNCwIDFD")
        $answers.sourceInfoBaseName = Read-InitRequired (Get-Agent1cUtf8Text "0JjQvNGPINC40YHRhdC+0LTQvdC+0Lkg0LjQvdGE0L7RgNC80LDRhtC40L7QvdC90L7QuSDQsdCw0LfRiw==")
        $answers.ibUser = Read-InitOptional (Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4sINC10YHQu9C4INC90LUg0LjRgdC/0L7Qu9GM0LfRg9C10YLRgdGPKQ==")
        $answers.ibPassword = ConvertFrom-OptionalPasswordAnswer (Read-InitOptional (Get-Agent1cUtf8Text "0J/QsNGA0L7Qu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk="))
        if ($answers.sourceUsesRepository) {
            $answers.repositoryPath = Read-InitRequired (Get-Agent1cUtf8Text "0J/Rg9GC0Ywg0Log0YXRgNCw0L3QuNC70LjRidGDINC60L7QvdGE0LjQs9GD0YDQsNGG0LjQuA==")
            $answers.repositoryUser = Read-InitRequired (Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40Lg=")
            $answers.repositoryPassword = ConvertFrom-OptionalPasswordAnswer (Read-InitOptional (Get-Agent1cUtf8Text "0J/QsNGA0L7Qu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk="))
        }
    } else {
        $fileAnswers = Read-InitWizardFileInfoBaseAnswers
        foreach ($property in $fileAnswers.PSObject.Properties) {
            $answers[$property.Name] = $property.Value
        }
    }

    $answers.dependencyMode = "workflow"
    if ($localProject) { $answers.vibecoding1cMcpSetupDuringInit = $false }
    else { $answers.vibecoding1cMcpSetupDuringInit = $true }

    return [pscustomobject]$answers
}

function Write-InitWizardAnswersSummary {
    param([object]$Answers)

    $answers = [pscustomobject]$Answers
    Write-Section (Get-Agent1cUtf8Text "0KHQstC+0LTQutCwINC40L3QuNGG0LjQsNC70LjQt9Cw0YbQuNC4")
    Write-Host ((Get-Agent1cUtf8Text "0JrQvtGA0LXQvdGMINC/0YDQvtC10LrRgtCwOiA=") + $script:ProjectRoot)
    Write-Host ("Agent clients: " + (@(Get-AnswerValue -Answers $answers -Names @("agentTargets", "agentTarget")) -join ", "))
    Write-Host ("Agent model profile: " + $(if ($answers.agentModel) { $answers.agentModel } else { "auto" }))
    Write-Host ((Get-Agent1cUtf8Text "0J/Qu9Cw0YLRhNC+0YDQvNCwOiA=") + $answers.platformPath)
    if ((Get-AnswerValue -Answers $answers -Names @('catalogMode')) -eq 'local') {
        Write-Host 'Local project, no catalog binding or remote MCP setup.'
    } else { Write-Host ("Base configuration version: " + $answers.baseConfigurationVersion) }
    Write-Host ((Get-Agent1cUtf8Text "0KLQuNC/INC40YHRhdC+0LTQvdC+0Lkg0LHQsNC30Ys6IA==") + $answers.infoBaseKind)
    if ($answers.infoBaseKind -eq "server") {
        Write-Host ((Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90YvQuSDRgdC10YDQstC10YA6IA==") + $answers.sourceServerName)
        Write-Host ((Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90LDRjyDQsdCw0LfQsDog") + $answers.sourceInfoBaseName)
    } else {
        Write-Host ((Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90LDRjyDQsdCw0LfQsDog") + $answers.sourceInfoBasePath)
    }
    Write-Host ((Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINCx0LDQt9GLOiA=") + $answers.ibUser)
    Write-Host ((Get-Agent1cUtf8Text "0JjRgdGF0L7QtNC90LDRjyDQsdCw0LfQsCDQuNGB0L/QvtC70YzQt9GD0LXRgiDRhdGA0LDQvdC40LvQuNGJ0LU6IA==") + $answers.sourceUsesRepository)
    if ($answers.sourceUsesRepository) {
        Write-Host ((Get-Agent1cUtf8Text "0J/Rg9GC0Ywg0Log0YXRgNCw0L3QuNC70LjRidGDOiA=") + $answers.repositoryPath)
        Write-Host ((Get-Agent1cUtf8Text "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINGF0YDQsNC90LjQu9C40YnQsDog") + $answers.repositoryUser)
    }
    Write-Host ((Get-Agent1cUtf8Text "0KDQtdC20LjQvCDQt9Cw0LLQuNGB0LjQvNC+0YHRgtC10Lk6IA==") + $answers.dependencyMode)
    Write-Host (Get-Agent1cUtf8Text "0J/QsNGA0L7Qu9C4OiDRgdC60YDRi9GC0Ys=")
}

function Confirm-InitWizardAnswers {
    return (Read-InitYesNo -Prompt (Get-Agent1cUtf8Text "0J/RgNC+0LTQvtC70LbQuNGC0Ywg0YEg0Y3RgtC40LzQuCDQt9C90LDRh9C10L3QuNGP0LzQuD8g0J7RgtCy0LXRgtGM0YLQtSDQvdC10YIsINGH0YLQvtCx0Ysg0LfQsNC/0L7Qu9C90LjRgtGMINC/0LDRgNCw0LzQtdGC0YDRiyDQt9Cw0L3QvtCy0L4u") -Default $true)
}

function Read-InitAnswersFromWizard {
    if ($null -ne $script:InitPageAnswers) {
        Save-InitSourceConnectionSettings -Answers $script:InitPageAnswers
        return $script:InitPageAnswers
    }
    if (-not (Test-InteractiveInputAvailable)) {
        throw "Interactive init wizard needs terminal input. Run this command from an interactive terminal or pass -InitMode json -InitAnswersPath <file>."
    }

    if (-not $script:InitWizardProjectRootConfirmed) {
        Confirm-InitWizardProjectRoot
    }

    while ($true) {
        $answers = Read-InitWizardAnswersOnce
        Write-InitWizardAnswersSummary -Answers $answers
        if (Confirm-InitWizardAnswers) {
            Save-InitSourceConnectionSettings -Answers $answers
            return [pscustomobject]$answers
        }

        Write-Host (Get-Agent1cUtf8Text "0JfQsNC/0L7Qu9C90LjRgtC1INC/0LDRgNCw0LzQtdGC0YDRiyDQt9Cw0L3QvtCy0L4u")
    }
}

function Normalize-InitAnswers {
    param([object]$Answers)

    $family = [string](Get-AnswerValue -Answers $Answers -Names @('baseConfigurationVersion','BASE_CONFIGURATION_VERSION') -Default '')
    $localProject = (Get-AnswerValue -Answers $Answers -Names @('catalogMode') -Default '') -eq 'local'
    $baseConfigurationVersion = if ($localProject -and -not $family.Trim()) { '' } else { ConvertTo-BaseConfigurationVersion -Value $family }
    $catalogMode='legacy';$catalogProjectId='';$catalogProfileId=''
    if($localProject -or (Get-AnswerValue -Answers $Answers -Names @('projectId','catalogProjectId') -Default '') -or (Get-AnswerValue -Answers $Answers -Names @('catalogMode') -Default '') -eq 'catalog'){
        . Import-ItlProductProjectSetup
        $candidate=Resolve-ItlProductProjectInitAnswers $Answers
        if($localProject){$catalogMode='local'}
        if($candidate){$baseConfigurationVersion=$candidate.context.baseConfigurationVersion;$catalogMode='catalog';$catalogProjectId=$candidate.binding.projectId;$catalogProfileId=[string](Get-ItlCatalogField $candidate.binding 'profileId' '')}
    }
    # A working base needs no storage: a copy is disconnected without its password.
    $workBase = ConvertTo-ItlWorkBaseMode -Value ([string](Get-AnswerValue -Answers $Answers -Names @("workBase", "WORK_BASE") -Default ""))
    $sourceUsesRepository = -not $workBase -and (ConvertTo-YesNoBool -Value (Get-AnswerValue -Answers $Answers -Names @("sourceUsesRepository", "SOURCE_USES_REPOSITORY") -Default $true) -Default $true)
    $dependencyModeValue = Get-AnswerValue -Answers $Answers -Names @("dependencyMode", "DEPENDENCY_MODE") -Default ""
    if (-not $dependencyModeValue) {
        $useLatestDependencies = ConvertTo-YesNoBool -Value (Get-AnswerValue -Answers $Answers -Names @("useLatestDependencies", "USE_LATEST_DEPENDENCIES") -Default $true) -Default $true
        $dependencyModeValue = $(if ($useLatestDependencies) { "fresh" } else { "locked" })
    }

    $initialClient = ([string](Get-AnswerValue -Answers $Answers -Names @("agentTarget", "AGENT_TARGET") -Default $AgentTarget)).Trim().ToLowerInvariant()
    $clients = @(ConvertTo-AgentToolList -Value (Get-AnswerValue -Answers $Answers -Names @("agentTargets", "AGENT_TARGETS") -Default @($initialClient)))
    if (-not $initialClient -and $clients.Count -gt 0) { $initialClient = $clients[0] }

    return [pscustomobject]@{
        agentTarget = $initialClient
        agentTargets = $clients
        agentModel = ([string](Get-AnswerValue -Answers $Answers -Names @("agentModel", "AGENT_MODEL") -Default $AgentModel)).Trim().ToLowerInvariant()
        platformPath = [string](Get-AnswerValue -Answers $Answers -Names @("platformPath", "PLATFORM_PATH"))
        baseConfigurationVersion = $baseConfigurationVersion
        catalogMode=$catalogMode
        projectId=$catalogProjectId
        catalogProfileId=$catalogProfileId
        infoBaseKind = ([string](Get-AnswerValue -Answers $Answers -Names @("infoBaseKind", "INFOBASE_KIND") -Default "file")).Trim().ToLowerInvariant()
        sourceUsesRepository = $sourceUsesRepository
        workBase = $workBase
        workBasePath = [string](Get-AnswerValue -Answers $Answers -Names @("workBasePath", "WORK_BASE_PATH") -Default "")
        sourceInfoBasePath = [string](Get-AnswerValue -Answers $Answers -Names @("sourceInfoBasePath", "SOURCE_INFOBASE_PATH") -Default "")
        sourceServerName = [string](Get-AnswerValue -Answers $Answers -Names @("sourceServerName", "SOURCE_SERVER_NAME") -Default "")
        sourceInfoBaseName = [string](Get-AnswerValue -Answers $Answers -Names @("sourceInfoBaseName", "SOURCE_INFOBASE_NAME") -Default "")
        ibUser = [string](Get-AnswerValue -Answers $Answers -Names @("ibUser", "IB_USER") -Default "")
        ibPassword = ConvertFrom-OptionalPasswordAnswer ([string](Get-AnswerValue -Answers $Answers -Names @("ibPassword", "IB_PASSWORD") -Default ""))
        repositoryPath = [string](Get-AnswerValue -Answers $Answers -Names @("repositoryPath", "REPOSITORY_PATH") -Default "")
        repositoryUser = [string](Get-AnswerValue -Answers $Answers -Names @("repositoryUser", "REPOSITORY_USER") -Default "")
        repositoryPassword = ConvertFrom-OptionalPasswordAnswer ([string](Get-AnswerValue -Answers $Answers -Names @("repositoryPassword", "REPOSITORY_PASSWORD") -Default ""))
        webPublishByDefault = $false
        webPublishAuto = $false
        dependencyMode = ConvertTo-DependencyMode -Value $dependencyModeValue
        sourceInfoBaseUnsafeActionProtectionMode = ConvertTo-SourceInfoBaseUnsafeActionProtectionMode (Get-AnswerValue -Answers $Answers -Names @("sourceInfoBaseUnsafeActionProtectionMode", "SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE") -Default "")
        vibecoding1cMcpSetupDuringInit = -not $localProject
        installVanessaIfMissing = (ConvertTo-YesNoBool -Value (Get-AnswerValue -Answers $Answers -Names @("installVanessaIfMissing", "INSTALL_VANESSA_IF_MISSING") -Default $false) -Default $false)
        firstWork = Get-AnswerValue -Answers $Answers -Names @("firstWork") -Default $null
        componentRepositories = @(@(Get-AnswerValue -Answers $Answers -Names @("componentRepositories") -Default @()) | Where-Object { $_ })
        components = @(@(Get-AnswerValue -Answers $Answers -Names @("components") -Default @()) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    }
}

function Assert-InitAnswers {
    param([object]$Answers)

    $missing = @()
    $agentTargetContract = "agentTarget(" + ((Get-SupportedAgentTargets) -join "|") + ")"
    if (-not $Answers.agentTarget) { $missing += $agentTargetContract }
    if ($Answers.agentTarget -and $Answers.agentTarget -notin (Get-SupportedAgentTargets)) { $missing += $agentTargetContract }
    $clients = @(Get-AnswerValue -Answers $Answers -Names @("agentTargets", "agentTarget"))
    if ($clients.Count -eq 0 -or @($clients | Where-Object { $_ -notin (Get-SupportedAgentTargets) }).Count -gt 0 -or $Answers.agentTarget -notin $clients) {
        $missing += "agentTargets(non-empty supported client set containing agentTarget)"
    }
    if ($Answers.agentModel -and $Answers.agentModel -notin @("opus5", "sonnet5", "fable5", "gpt56", "gpt6", "off")) { $missing += "agentModel(opus5|sonnet5|fable5|gpt56|gpt6|off|empty)" }
    if (-not $Answers.platformPath) { $missing += "platformPath" }
    if ($Answers.infoBaseKind -ne "file" -and $Answers.infoBaseKind -ne "server") { $missing += "infoBaseKind(file|server)" }
    if ($Answers.infoBaseKind -eq "server") {
        if (-not $Answers.sourceServerName) { $missing += "sourceServerName" }
        if (-not $Answers.sourceInfoBaseName) { $missing += "sourceInfoBaseName" }
    } else {
        if (-not $Answers.sourceInfoBasePath) { $missing += "sourceInfoBasePath" }
    }
    if ($Answers.sourceUsesRepository) {
        if (-not $Answers.repositoryPath) { $missing += "repositoryPath" }
        if (-not $Answers.repositoryUser) { $missing += "repositoryUser" }
    }
    if (-not $Answers.sourceInfoBaseUnsafeActionProtectionMode) { $missing += "sourceInfoBaseUnsafeActionProtectionMode(manual-confirm|defer|confirmed)" }

    if ($missing.Count -gt 0) {
        throw "Init answers are incomplete. Missing: $($missing -join ', ')"
    }
}

function Save-InitAnswers {
    param([object]$Answers)

    $values = @{
        PLATFORM_PATH = $Answers.platformPath
        AGENT_MODEL = $Answers.agentModel
        INFOBASE_KIND = $Answers.infoBaseKind
        SOURCE_USES_REPOSITORY = $(if ($Answers.sourceUsesRepository) { "true" } else { "false" })
        WORK_BASE = [string](Get-AnswerValue -Answers $Answers -Names @("workBase") -Default "")
        WORK_BASE_PATH = [string](Get-AnswerValue -Answers $Answers -Names @("workBasePath") -Default "")
        SOURCE_INFOBASE_PATH = $(if ($Answers.infoBaseKind -eq "file") { $Answers.sourceInfoBasePath } else { "" })
        SOURCE_SERVER_NAME = $(if ($Answers.infoBaseKind -eq "server") { $Answers.sourceServerName } else { "" })
        SOURCE_INFOBASE_NAME = $(if ($Answers.infoBaseKind -eq "server") { $Answers.sourceInfoBaseName } else { "" })
        IB_USER = $Answers.ibUser
        IB_PASSWORD = $Answers.ibPassword
        REPOSITORY_PATH = $(if ($Answers.sourceUsesRepository) { $Answers.repositoryPath } else { "" })
        REPOSITORY_USER = $(if ($Answers.sourceUsesRepository) { $Answers.repositoryUser } else { "" })
        REPOSITORY_PASSWORD = $(if ($Answers.sourceUsesRepository) { $Answers.repositoryPassword } else { "" })
        WEB_PUBLISH_BY_DEFAULT = $(if ($Answers.webPublishByDefault) { "true" } else { "false" })
        WEB_PUBLISH_AUTO = $(if ($Answers.webPublishAuto) { "true" } else { "false" })
        DEPENDENCY_MODE = $Answers.dependencyMode
        SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE = $Answers.sourceInfoBaseUnsafeActionProtectionMode
        VIBECODING1C_MCP_SETUP_DURING_INIT = $(if ($Answers.vibecoding1cMcpSetupDuringInit) { "true" } else { "false" })
    }

    Set-DotEnvValues -Values $values
    Set-ProjectAiRulesClients -Clients @(Get-AnswerValue -Answers $Answers -Names @("agentTargets", "agentTarget"))
    # Keep the selected initial client for this invocation, including a manual
    # terminal where executor detection has no client marker.
    $script:AgentTarget = $Answers.agentTarget
    Set-ProjectBaseConfigurationVersion -Version $Answers.baseConfigurationVersion -LocalProject:((Get-AnswerValue -Answers $Answers -Names @('catalogMode')) -eq 'local')
    # Sources that were already dumped for branches stay in development.
    $sourcesDumped = Test-Path -LiteralPath (Join-Path (Resolve-ProjectPath (Get-ExportPath)) 'Configuration.xml') -PathType Leaf
    Set-ItlConfigurationSourceMode -Mode $(if (-not $sourcesDumped -and (Get-AnswerValue -Answers $Answers -Names @("workBase") -Default "")) { 'base-only' }
        elseif ((Get-ItlConfigurationSourceMode) -ceq 'base-only') { 'edit' } else { Get-ItlConfigurationSourceMode })
    Set-DependencyLockMode -Mode $Answers.dependencyMode
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    $script:InitVibecoding1cMcpSetupRequested = [bool]$Answers.vibecoding1cMcpSetupDuringInit
    if((Get-AnswerValue -Answers $Answers -Names @('catalogMode') -Default 'legacy') -eq 'catalog'){. Import-ItlProductProjectSetup;Save-ItlProductProjectInitBinding $Answers}
}

function New-ConfiguredInitAnswers {
    $unsafeActionProtectionMode = ConvertTo-SourceInfoBaseUnsafeActionProtectionMode (Require-Value "SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE or project.sourceInfoBaseUnsafeActionProtectionMode" (Get-Setting -EnvName "SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE" -ConfigName "sourceInfoBaseUnsafeActionProtectionMode"))
    return [pscustomobject]@{
        agentModel = $AgentModel.Trim().ToLowerInvariant()
        webPublishByDefault = (Get-WebPublishByDefault)
        webPublishAuto = (Get-WebPublishAuto)
        installVanessaIfMissing = [bool]$InstallVanessaIfMissing
        sourceInfoBaseUnsafeActionProtectionMode = $unsafeActionProtectionMode
    }
}

function Prepare-InitProjectSettings {
    Ensure-WorkflowProjectFiles
    Read-ProjectConfig

    $rawAnswers = if ($InitMode -eq "json") {
        Read-InitAnswersFromJson
    } elseif ($InitMode -eq "wizard") {
        Read-InitAnswersFromWizard
    } else {
        return
    }

    . Import-ItlProductProjectSetup
    $candidate=Resolve-ItlProductProjectInitAnswers $rawAnswers
    $rawAnswers=ConvertTo-Agent1cHashtable $rawAnswers
    if ($candidate) {
        $rawAnswers['projectId']=$candidate.binding.projectId
        $rawAnswers['catalogProfileId']=[string](Get-ItlCatalogField $candidate.binding 'profileId' '')
        $rawAnswers['catalogMode']='catalog'
    }
    $answers = Normalize-InitAnswers -Answers ([pscustomobject]$rawAnswers)
    Assert-InitAnswers -Answers $answers
    if ($answers.firstWork) {
        . Import-ItlSetupWizard
        if (-not $answers.workBase) { throw 'ITL_FIRST_WORK_INVALID: firstWork needs a project that works with a base; set workBase to direct or copy.' }
        Assert-ItlFirstWork -Work $answers.firstWork
    }
    $componentRequest = $null
    if ($answers.components.Count -or $answers.componentRepositories.Count) {
        . Import-ItlSetupWizard
        if ($answers.components.Count) { $componentRequest = Get-ItlInitComponentsRequest -Answers $answers }
        Assert-ItlInitRepositories -Answers $answers -Request $componentRequest
    }
    Save-InitAnswers -Answers $answers
    if ($componentRequest) { Set-ItlInitComponents -Request $componentRequest -WithRepository @($answers.componentRepositories | ForEach-Object { [string]$_.componentId }) }
    if ($answers.componentRepositories.Count) { Save-ItlInitRepositories -Answers $answers }
    if ($answers.firstWork) { Save-ItlFirstWork -Work $answers.firstWork }
    $script:PreparedInitProjectAnswers = $answers
}

function Prepare-ConfiguredInitProjectSettings {
    Ensure-WorkflowProjectFiles
    Read-ProjectConfig

    . Import-ItlProductProjectSetup
    if(-not (Get-ItlProductProjectBinding) -and (-not (Test-ItlLocalProject) -or $CatalogProjectId)){
        $null=Get-ItlProductProjectTransitionSelection
        $family=Get-ConfigValue -Path baseConfigurationVersion -Default ''
        if($family -and $family -cne $script:PreparedCatalogCandidate.context.baseConfigurationVersion){throw 'CATALOG_PRODUCT_FAMILY_CHANGED: select the matching published project; initialization cannot change the configured family.'}
        if(-not $family){Set-ProjectBaseConfigurationVersion -Version $script:PreparedCatalogCandidate.context.baseConfigurationVersion}
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
    }

    if (-not [string]::IsNullOrWhiteSpace($AgentTarget)) {
        Set-ProjectAiRulesClient -Client $AgentTarget
        Read-ProjectConfig
    }
    if (-not [string]::IsNullOrWhiteSpace($AgentModel)) {
        Set-DotEnvValues -Values @{ AGENT_MODEL = $AgentModel.Trim().ToLowerInvariant() }
        Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    }
    Get-AgentTargets | Out-Null

    $script:PreparedInitProjectAnswers = New-ConfiguredInitAnswers
}

function Complete-InitProjectSettingsPreparation {
    $preparedAnswersVariable = Get-Variable -Name "PreparedInitProjectAnswers" -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $preparedAnswersVariable -or $null -eq $preparedAnswersVariable.Value) {
        throw "Initialization settings were not prepared before runtime setup."
    }
    $preparedAnswers = $preparedAnswersVariable.Value

    Ensure-WebPublicationForInit -Answers $preparedAnswers
    Ensure-VanessaAutomationForInit -Answers $preparedAnswers
    Ensure-YAxUnitForInit | Out-Null
    Read-ProjectConfig
}

function Get-InfoBaseKind {
    return (Get-Setting -EnvName "INFOBASE_KIND" -ConfigName "infoBaseKind" -Default "file")
}

function Get-SourceInfoBasePath {
    $kind = Get-InfoBaseKind
    if ($kind -eq "server") {
        $legacyValue = Get-Setting -EnvName "SOURCE_INFOBASE_PATH" -ConfigName "sourceInfoBasePath"
        if ($legacyValue) {
            return $legacyValue
        }

        $serverName = Require-Value "SOURCE_SERVER_NAME or project.sourceServerName" (Get-Setting -EnvName "SOURCE_SERVER_NAME" -ConfigName "sourceServerName")
        $infoBaseName = Require-Value "SOURCE_INFOBASE_NAME or project.sourceInfoBaseName" (Get-Setting -EnvName "SOURCE_INFOBASE_NAME" -ConfigName "sourceInfoBaseName")
        return "Srvr=`"$serverName`";Ref=`"$infoBaseName`";"
    }

    $value = Get-Setting -EnvName "SOURCE_INFOBASE_PATH" -ConfigName "sourceInfoBasePath"
    if (-not $value) {
        $value = Get-EnvValue -Name "INFOBASE_PATH"
    }
    return Require-Value "SOURCE_INFOBASE_PATH or project.sourceInfoBasePath" $value
}

function Get-RepositoryPath {
    return Require-Value "REPOSITORY_PATH or project.repositoryPath" (Get-Setting -EnvName "REPOSITORY_PATH" -ConfigName "repositoryPath")
}

function Get-DevBranchInfoBaseRoot {
    return Get-Setting -EnvName "DEV_BRANCH_INFOBASE_ROOT" -ConfigName "devBranchInfoBaseRoot" -Default ".agent-1c/infobases/dev-branches"
}

function Get-DefaultDevBranchWorktreeRoot {
    $mainWorktreePath = Get-MainWorktreePath
    return [System.IO.Path]::GetFullPath((Split-Path -Parent $mainWorktreePath))
}

function Get-DevBranchWorktreeRoot {
    $value = Get-Setting -EnvName "DEV_BRANCH_WORKTREE_ROOT" -ConfigName "devBranchWorktreeRoot" -Default ""
    if ($value) {
        if ([System.IO.Path]::IsPathRooted([string]$value)) {
            return [System.IO.Path]::GetFullPath([string]$value)
        }
        return [System.IO.Path]::GetFullPath((Join-Path $script:ProjectRoot ([string]$value)))
    }
    return Get-DefaultDevBranchWorktreeRoot
}

function Resolve-DevBranchWorktreePath {
    param([string]$SafeDevBranchName)

    if ($DevBranchWorktreePath) {
        if ([System.IO.Path]::IsPathRooted($DevBranchWorktreePath)) {
            return [System.IO.Path]::GetFullPath($DevBranchWorktreePath)
        }
        return [System.IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $DevBranchWorktreePath))
    }

    $mainWorktreePath = Get-MainWorktreePath
    $projectFolderName = Split-Path -Leaf $mainWorktreePath
    $worktreeFolderName = "$projectFolderName-$SafeDevBranchName"
    return [System.IO.Path]::GetFullPath((Join-Path (Get-DevBranchWorktreeRoot) $worktreeFolderName))
}

function Assert-DevBranchWorktreePathBudget {
    param(
        [Parameter(Mandatory = $true)][string]$WorktreePath,
        [Parameter(Mandatory = $true)][string]$SafeDevBranchName,
        [int]$MaximumLength = 50
    )

    $resolvedPath = Resolve-Agent1cFullPath -Path $WorktreePath
    if ($resolvedPath.Length -le $MaximumLength) {
        return
    }

    $mainWorktreePath = Get-MainWorktreePath
    $projectFolderName = Split-Path -Leaf $mainWorktreePath
    $worktreeParent = Get-DevBranchWorktreeRoot
    $fixedPrefix = Join-Path $worktreeParent ($projectFolderName + "-")
    $maximumBranchNameLength = $MaximumLength - $fixedPrefix.Length
    if ($maximumBranchNameLength -lt 0) {
        $maximumBranchNameLength = 0
    }
    $requiredReduction = [Math]::Max(0, $SafeDevBranchName.Length - $maximumBranchNameLength)

    throw (@(
        ((Get-Agent1cUtf8Text "0J3QtdCy0L7Qt9C80L7QttC90L4g0YHQvtC30LTQsNGC0Ywg0LLQtdGC0LrRgyDRgNCw0LfRgNCw0LHQvtGC0LrQuDog0LTQu9C40L3QsCDQvdC+0YDQvNCw0LvQuNC30L7QstCw0L3QvdC+0LPQviDQuNC80LXQvdC4INC/0L7RgdC70LUgJ2l0bGRldi8nINCyINGB0LjQvNCy0L7Qu9Cw0YUg4oCUINGB0LXQudGH0LDRgSB7MH0sINC00L7Qv9GD0YHRgtC40LzQviDQvdC1INCx0L7Qu9C10LUgezF9LCDQvdGD0LbQvdC+INGD0LHRgNCw0YLRjCDQvNC40L3QuNC80YPQvCB7Mn0u") -f $SafeDevBranchName.Length, $maximumBranchNameLength, $requiredReduction),
        ((Get-Agent1cUtf8Text "0J/RgNC10LTQv9C+0LvQsNCz0LDQtdC80YvQuSDQutCw0YLQsNC70L7QszogezB9ICh7MX0g0YHQuNC80LLQvtC70L7Qsjsg0LzQsNC60YHQuNC80YPQvCB7Mn0pLg==") -f $resolvedPath, $resolvedPath.Length, $MaximumLength),
        (Get-Agent1cUtf8Text "0J7Qs9GA0LDQvdC40YfQtdC90LjQtSDRgdCy0Y/Qt9Cw0L3QviDRgSBNQVhfUEFUSD0yNjAg0Lgg0LTQu9C40L3QvdGL0LzQuCDQuNC80LXQvdCw0LzQuCDRhNCw0LnQu9C+0LIg0LjRgdGF0L7QtNC90LjQutC+0LIg0LrQvtC90YTQuNCz0YPRgNCw0YbQuNC5INC4INGA0LDRgdGI0LjRgNC10L3QuNC5IDHQoS4=")
    ) -join [Environment]::NewLine)
}

function ConvertTo-AgentToolList {
    param([AllowNull()][object]$Value)

    $values = @()
    if ($null -ne $Value) {
        if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
            $values = @($Value)
        } else {
            $values = @($Value)
        }
    }

    $items = @()
    foreach ($value in $values) {
        foreach ($part in ([string]$value).Split(",")) {
            $normalized = $part.Trim().ToLowerInvariant()
            if (-not $normalized) {
                continue
            }
            switch ($normalized) {
                "both" { $items += @("codex", "kilocode") }
                "kilo" { $items += "kilocode" }
                default { $items += $normalized }
            }
        }
    }

    return @($items | Select-Object -Unique)
}

function Get-SupportedAgentTargets {
    return @("codex", "kilocode", "claude-code", "cursor", "opencode", "kimi", "qwen", "command-code", "cline", "zcode", "mimocode", "pi")
}

function Test-InitAgentHostIsolated {
    # A Pester worker (run-pester-shard.ps1) is not the agent that launched the
    # gate; its fixtures must not inherit that agent's identity.
    return [Environment]::GetEnvironmentVariable('ITL_TEST_AGENT_HOST_ISOLATED', 'Process') -eq '1'
}

function Get-InitAgentExecutionEnvironment {
    if (Test-InitAgentHostIsolated) { return @{} }
    $names = @(
        "CODEX_THREAD_ID",
        "CODEX_INTERNAL_ORIGINATOR_OVERRIDE",
        "CLAUDECODE",
        "CLAUDE_CODE_SSE_PORT",
        "KILOCODE_FEATURE",
        "KILO_APP_NAME",
        "CURSOR_AGENT",
        "CURSOR_TRACE_ID"
    )
    $result = @{}
    foreach ($name in $names) {
        $value = [Environment]::GetEnvironmentVariable($name, "Process")
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $result[$name] = $value
        }
    }
    return $result
}

function Get-InitAgentExecutionProcessChain {
    param([int]$StartProcessId = $PID)

    if (Test-InitAgentHostIsolated) { return @() }
    $result = [System.Collections.Generic.List[object]]::new()
    $visited = @{}
    $currentProcessId = $StartProcessId
    for ($depth = 0; $depth -lt 16 -and $currentProcessId -gt 0; $depth++) {
        if ($visited.ContainsKey($currentProcessId)) {
            break
        }
        $visited[$currentProcessId] = $true
        try {
            $process = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$currentProcessId" -ErrorAction Stop
        } catch {
            break
        }
        if ($null -eq $process) {
            break
        }
        $result.Add([pscustomobject]@{
            name = [string]$process.Name
            executablePath = [string]$process.ExecutablePath
            commandLine = [string]$process.CommandLine
        }) | Out-Null
        $currentProcessId = [int]$process.ParentProcessId
    }
    return @($result)
}

function Resolve-InitAgentTargetFromExecutionContext {
    param(
        [System.Collections.IDictionary]$Environment = @{},
        [object[]]$ProcessChain = @()
    )

    function Test-InitAgentEnvironmentValue {
        param([string]$Name)
        return $Environment.Contains($Name) -and -not [string]::IsNullOrWhiteSpace([string]$Environment[$Name])
    }

    # Runtime-owned environment markers win over a containing IDE. This keeps,
    # for example, Codex or Claude launched from a Cursor terminal identifiable
    # as the client that is actually executing the initialization.
    if ((Test-InitAgentEnvironmentValue "CODEX_THREAD_ID") -or (Test-InitAgentEnvironmentValue "CODEX_INTERNAL_ORIGINATOR_OVERRIDE")) {
        return "codex"
    }
    if ((Test-InitAgentEnvironmentValue "CLAUDECODE") -or (Test-InitAgentEnvironmentValue "CLAUDE_CODE_SSE_PORT")) {
        return "claude-code"
    }
    if ((Test-InitAgentEnvironmentValue "KILOCODE_FEATURE") -or ((Test-InitAgentEnvironmentValue "KILO_APP_NAME") -and ([string]$Environment["KILO_APP_NAME"] -eq "kilo-code"))) {
        return "kilocode"
    }
    if ((Test-InitAgentEnvironmentValue "CURSOR_AGENT") -or (Test-InitAgentEnvironmentValue "CURSOR_TRACE_ID")) {
        return "cursor"
    }

    $nameMap = [ordered]@{
        codex = @("codex")
        "claude-code" = @("claude", "claude-code")
        kilocode = @("kilo", "kilocode", "kilo-code")
        opencode = @("opencode")
        cursor = @("cursor")
        kimi = @("kimi", "kimi-code")
        qwen = @("qwen", "qwen-code")
        "command-code" = @("command-code", "commandcode")
        cline = @("cline")
        zcode = @("zcode")
        mimocode = @("mimocode")
        pi = @("pi")
    }
    $commandMarkers = [ordered]@{
        codex = @("@openai/codex", "@openai\\codex")
        "claude-code" = @("@anthropic-ai/claude-code", "@anthropic-ai\\claude-code")
        kilocode = @("@kilocode/cli", "@kilocode\\cli", "kilo-org/kilocode")
        opencode = @("anomalyco/opencode", "opencode-ai")
        kimi = @("kimi-cli", "kimi-code")
        qwen = @("@qwen-code/qwen-code", "@qwen-code\\qwen-code")
        "command-code" = @("command-code", "commandcode")
        cline = @("cline.bot", "cline-cli")
        zcode = @("zcode")
        mimocode = @("mimocode", "@mimo/code")
        pi = @("@mariozechner/pi-coding-agent", "pi-coding-agent")
    }

    # Walk from the helper process outwards. The nearest recognized runtime is
    # the executor; a containing IDE farther up the chain must not replace it.
    foreach ($process in @($ProcessChain)) {
        $processNames = @([string]$process.name, [string]$process.executablePath) | ForEach-Object {
            if (-not [string]::IsNullOrWhiteSpace($_)) {
                [System.IO.Path]::GetFileNameWithoutExtension($_).ToLowerInvariant()
            }
        }
        foreach ($client in $nameMap.Keys) {
            if (@($processNames | Where-Object { $_ -in $nameMap[$client] }).Count -gt 0) {
                return [string]$client
            }
        }
        $commandText = ([string]$process.commandLine).ToLowerInvariant()
        foreach ($client in $commandMarkers.Keys) {
            foreach ($marker in $commandMarkers[$client]) {
                if ($commandText.Contains($marker)) {
                    return [string]$client
                }
            }
        }
    }
    return ""
}

function Get-InitAgentTargetDefault {
    $detected = Resolve-InitAgentTargetFromExecutionContext `
        -Environment (Get-InitAgentExecutionEnvironment) `
        -ProcessChain @(Get-InitAgentExecutionProcessChain)
    if ($detected -in (Get-SupportedAgentTargets)) {
        return $detected
    }
    return "kilocode"
}

function Get-InitAgentTargetChoices {
    param([string]$DefaultClient = (Get-InitAgentTargetDefault))

    $supported = @(Get-SupportedAgentTargets)
    if ($DefaultClient -notin $supported) {
        $DefaultClient = "kilocode"
    }
    return @($DefaultClient) + @($supported | Where-Object { $_ -ne $DefaultClient })
}

function Read-InitAgentTarget {
    param([string]$DefaultClient = (Get-InitAgentTargetDefault))

    if ($DefaultClient -notin (Get-SupportedAgentTargets)) {
        $DefaultClient = "kilocode"
    }
    Write-Host (Get-Agent1cUtf8Text "0JLRi9Cx0LXRgNC40YLQtSDQsNCz0LXQvdGC0YHQutC40LUg0LrQu9C40LXQvdGC0Ysg0LTQu9GPINC/0YDQvtC10LrRgtCwOg==")
    $supported = @(Get-InitAgentTargetChoices -DefaultClient $DefaultClient)
    for ($index = 0; $index -lt $supported.Count; $index++) {
        $label = if ($supported[$index] -eq $DefaultClient) { "[x] $DefaultClient (recommended)" } else { "[ ] $($supported[$index])" }
        Write-Host ("{0}. {1}" -f ($index + 1), $label)
    }
    Write-Host (Get-Agent1cUtf8Text "RW50ZXIg4oCUINGC0L7Qu9GM0LrQviDQvtGC0LzQtdGH0LXQvdC90YvQuSDQutC70LjQtdC90YIuINCn0YLQvtCx0Ysg0LTQvtCx0LDQstC40YLRjCDQtNGA0YPQs9C40LUsINCy0LLQtdC00LjRgtC1INC90L7QvNC10YDQsCDQuNC70Lgg0LjQvNC10L3QsCDRh9C10YDQtdC3INC30LDQv9GP0YLRg9GOINC40LvQuCDQv9GA0L7QsdC10Lsu")
    while ($true) {
        $answer = (Read-Host ((Get-Agent1cUtf8Text "0JrQu9C40LXQvdGCINCw0LPQtdC90YLQsA==") + " [$DefaultClient]")).Trim().ToLowerInvariant()
        if (-not $answer) {
            return $DefaultClient
        }
        $selected = @($DefaultClient)
        $invalid = $false
        foreach ($token in @($answer -split '[,\s]+' | Where-Object { $_ })) {
            $number = 0
            $client = $token
            if ([int]::TryParse($token, [ref]$number) -and $number -ge 1 -and $number -le $supported.Count) {
                $client = $supported[$number - 1]
            }
            if ($client -eq "kilo") { $client = "kilocode" }
            if ($client -notin $supported) { $invalid = $true; break }
            if ($client -notin $selected) { $selected += $client }
        }
        if (-not $invalid -and $answer -match '[^,\s]') { return $selected }
        Write-Host ((Get-Agent1cUtf8Text "0J3QtdCy0LXRgNC90YvQuSDQstGL0LHQvtGALiDQktCy0LXQtNC40YLQtSDQvdC+0LzQtdGA0LAg0LjQu9C4INC40LzQtdC90LAg0LjQtyDRgdC/0LjRgdC60LA6IA==") + "$($supported -join ', ').")
    }
}

function Set-ProjectAiRulesClient {
    param([Parameter(Mandatory = $true)][string]$Client)

    Set-ProjectAiRulesClients -Clients @($Client)
}

function Set-ProjectAiRulesClients {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$Clients)

    $normalized = @(ConvertTo-AgentToolList -Value $Clients)
    if (@($normalized | Where-Object { $_ -notin (Get-SupportedAgentTargets) }).Count -gt 0) {
        throw "Unsupported agent client; choose from: $((Get-SupportedAgentTargets) -join ', ')."
    }
    $config = if (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf -ErrorAction SilentlyContinue) {
        ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json)
    } else {
        New-DefaultProjectConfig
    }
    $aiRules = if ($config.Contains("aiRules") -and $null -ne $config["aiRules"]) {
        ConvertTo-Agent1cHashtable -Object $config["aiRules"]
    } else {
        [ordered]@{}
    }
    $aiRules["tools"] = @($normalized)
    $config["aiRules"] = $aiRules
    Write-Utf8Text -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
}

function Initialize-ItlClientModelTiers {
    param([switch]$RepairCodeModeLegacyMap)
    # Bind legacy project-wide model ids to the sole original client before
    # an attach changes the desired set. The fork renderer reads this map and
    # never applies those ids to another client's agent files.
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) { return $false }
    $config = ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json)
    if (-not $config.Contains('aiRules')) { return $false }
    $aiRules = ConvertTo-Agent1cHashtable -Object $config['aiRules']
    $hasMap=$aiRules.Contains('modelTiersByClient')
    if ($hasMap -and !$RepairCodeModeLegacyMap) { return $false }
    $clients = @(ConvertTo-AgentToolList -Value $aiRules['tools'])
    $models = [ordered]@{ coding = ''; analysis = ''; light = '' }
    $envPath = Join-Path $script:ProjectRoot '.dev.env'
    if ($hasMap) {
        # A previous installer parsed blank assignments across lines. Only
        # repair a complete, reproducible three-line signature. An explicit
        # choice, a different owner or missing evidence must remain intact.
        $existing=ConvertTo-Agent1cHashtable $aiRules['modelTiersByClient']
        if ($clients.Count -ne 1 -or $existing.Count -ne 1 -or !$existing.Contains($clients[0]) -or
            !(Test-Path -LiteralPath $envPath -PathType Leaf)) { return $false }
        $old=ConvertTo-Agent1cHashtable $existing[$clients[0]]
        if ($old.Count -ne 3 -or !$old.Contains('coding') -or !$old.Contains('analysis') -or !$old.Contains('light')) { return $false }
        $envText=Read-Utf8Text $envPath
        $broken=[regex]::Match($envText,'(?m)^[ \t]*SUBAGENT_MODEL_CODING[ \t]*=[ \t]*\r?\n[ \t]*(SUBAGENT_MODEL_ANALYSIS[ \t]*=[ \t]*)\r?\n[ \t]*(SUBAGENT_MODEL_LIGHT[ \t]*=[ \t]*)\r?\n[ \t]*(#[^\r\n]*)')
        if (!$broken.Success -or $old.coding -cne $broken.Groups[1].Value.Trim() -or
            $old.analysis -cne $broken.Groups[2].Value.Trim() -or $old.light -cne $broken.Groups[3].Value.Trim() -or
            [regex]::Matches($envText,'(?m)^[ \t]*SUBAGENT_MODEL_(?:CODING|ANALYSIS|LIGHT)[ \t]*=').Count -ne 3) { return $false }
    }
    if (Test-Path -LiteralPath $envPath -PathType Leaf) {
        $envText = Read-Utf8Text -Path $envPath
        # A blank assignment selects inheritance. Never consume a newline
        # (or the next setting) as whitespace after the equals sign.
        $analysisAssigned = $false
        foreach ($tier in @($models.Keys)) {
            $key = 'SUBAGENT_MODEL_' + $tier.ToUpperInvariant()
            $match = [regex]::Match($envText, '(?m)^[ \t]*' + [regex]::Escape($key) + '[ \t]*=([^\r\n]*)')
            if ($match.Success) { $models[$tier] = $match.Groups[1].Value.Trim() }
            if ($tier -eq 'analysis') { $analysisAssigned = $match.Success }
        }
        if ($models['coding'] -and -not $analysisAssigned) {
            $models['analysis'] = $models['coding']
            $models['analysisExplicit'] = $false
        }
    }
    $hasLegacyValues = @($models.Values | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count -gt 0
    if ($clients.Count -ne 1) {
        $priorOwners = @(Get-AiRules1cManifestToolNames)
        $originalClient = if ($priorOwners.Count -eq 1 -and $priorOwners[0] -in $clients) { [string]$priorOwners[0] } else { '' }
        if ($hasLegacyValues -and -not $originalClient) {
            throw "ITL_CLIENT_MODEL_AMBIGUOUS: legacy SUBAGENT_MODEL_* values cannot be assigned across $($clients.Count) clients without a sole installed owner. Set aiRules.modelTiersByClient explicitly."
        }
        $modelMap = [ordered]@{}
        if ($hasLegacyValues) { $modelMap[$originalClient] = $models }
        $aiRules['modelTiersByClient'] = $modelMap
    } else {
        $modelMap = [ordered]@{}
        $modelMap[[string]$clients[0]] = $models
        $aiRules['modelTiersByClient'] = $modelMap
    }
    $config['aiRules'] = $aiRules
    Write-Utf8TextAtomic -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
    Read-ProjectConfig
    return $true
}

function Get-AgentTargets {
    param([switch]$AllowUnconfigured)
    # The configured set belongs to the project; -AgentTarget selects the
    # executing client and must not silently replace the desired installation.
    $target = Get-ConfigValue -Path "aiRules.tools" -Default @()
    $hasExplicitSet = $null -ne $script:Config -and
        $null -ne $script:Config.PSObject.Properties['aiRules'] -and
        $null -ne $script:Config.aiRules -and
        $null -ne $script:Config.aiRules.PSObject.Properties['tools']
    if (-not $hasExplicitSet -and @(ConvertTo-AgentToolList -Value $target).Count -eq 0) {
        $target = [Environment]::GetEnvironmentVariable("AGENT_TOOLS", "Process")
    }
    if (-not $hasExplicitSet -and @(ConvertTo-AgentToolList -Value $target).Count -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$AgentTarget)) {
        $target = $AgentTarget
    }

    $items = @(ConvertTo-AgentToolList -Value $target)
    if ($items.Count -eq 0) {
        if ($hasExplicitSet -or $AllowUnconfigured) { return @() }
        throw "No agent client is configured. Choose at least one of: $((Get-SupportedAgentTargets) -join ', ')."
    }
    $unsupported = @($items | Where-Object { $_ -notin (Get-SupportedAgentTargets) })
    if ($unsupported.Count -gt 0) {
        throw "Unsupported agent client(s) '$($unsupported -join ', ')'. Supported clients: $((Get-SupportedAgentTargets) -join ', ')."
    }

    return $items
}

function Read-ToolsManifest {
    if ($script:ToolsManifestLoaded) {
        return $script:ToolsManifest
    }

    $script:ToolsManifestLoaded = $true
    $path = Join-Path $script:ProjectRoot ".agent-1c\tools.json"
    if (Test-Path -LiteralPath $path) {
        $script:ToolsManifest = Read-Utf8Text -Path $path | ConvertFrom-Json
    }
    return $script:ToolsManifest
}

function Get-ToolOffer {
    param(
        [string]$Id,
        [string]$Fallback
    )

    $manifest = Read-ToolsManifest
    if ($manifest -and $manifest.PSObject.Properties["tools"]) {
        foreach ($tool in @($manifest.tools)) {
            if ($tool.id -eq $Id -and $tool.PSObject.Properties["install"] -and $tool.install.PSObject.Properties["commands"]) {
                return (@($tool.install.commands) -join "`n")
            }
        }
    }
    return $Fallback
}

function Invoke-ToolVersionCheck {
    param(
        [string]$Command,
        [string[]]$Arguments
    )

    try {
        $output = & $Command @Arguments 2>&1
        $exitCode = $LASTEXITCODE
        return [pscustomobject]@{
            ok = ($exitCode -eq 0)
            detail = (($output | Out-String).Trim())
        }
    } catch {
        $detail = $_.Exception.Message
        $atIndex = $detail.IndexOf("At ")
        if ($atIndex -gt 0) {
            $detail = $detail.Substring(0, $atIndex).Trim()
        }
        return [pscustomobject]@{
            ok = $false
            detail = $detail
        }
    }
}

function New-ToolResult {
    param(
        [string]$Id,
        [string]$Name,
        [bool]$Required,
        [bool]$Ok,
        [string]$Detail,
        [string]$Offer
    )

    return [pscustomobject]@{
        id = $Id
        name = $Name
        required = $Required
        ok = $Ok
        detail = $Detail
        offer = $Offer
    }
}

function Check-Tools {
    param([switch]$StopOnMissing)

    Write-Section "Check tools"
    $results = @()

    $gitCommand = Get-Command git -ErrorAction SilentlyContinue
    $gitCheck = if ($gitCommand) { Invoke-ToolVersionCheck -Command "git" -Arguments @("--version") } else { $null }
    $results += New-ToolResult `
        -Id "git" `
        -Name "Git" `
        -Required $true `
        -Ok ([bool]$gitCommand -and [bool]$gitCheck.ok) `
        -Detail $(if ($gitCommand) { $gitCheck.detail } else { "git command not found" }) `
        -Offer (Get-ToolOffer -Id "git" -Fallback "winget install --id Git.Git -e")

    $rawPlatformPath = Get-Setting -EnvName "PLATFORM_PATH" -ConfigName "platformPath"
    $platformPath = Resolve-PlatformExecutablePath -Path $rawPlatformPath
    $platformOk = ($platformPath -and (Test-Path -LiteralPath $platformPath))
    $platformOffer = Get-ToolOffer -Id "1c-platform" -Fallback "Install 1C:Enterprise platform manually, then set PLATFORM_PATH in .dev.env."
    if (-not $platformOk) {
        $foundPlatforms = @(Find-Installed1CPlatforms)
        if ($foundPlatforms.Count -gt 0) {
            $platformOffer = Format-Installed1CPlatformOptions -Platforms $foundPlatforms
        }
    }
    $results += New-ToolResult `
        -Id "1c-platform" `
        -Name "1C platform" `
        -Required $true `
        -Ok ([bool]$platformOk) `
        -Detail $(if ($platformOk) { $platformPath } elseif ($rawPlatformPath) { "Configured path does not exist: $platformPath" } else { "PLATFORM_PATH/project.platformPath is missing" }) `
        -Offer $platformOffer

    $vanessa = Get-VanessaAutomationState
    $vanessaDetail = if ($vanessa.ready) {
        if ($vanessa.version) { "{0} ({1})" -f $vanessa.epfPath, $vanessa.version } else { $vanessa.epfPath }
    } else {
        $vanessa.message
    }
    $results += New-ToolResult `
        -Id "vanessa-automation" `
        -Name "Vanessa Automation" `
        -Required $true `
        -Ok ([bool]$vanessa.ready) `
        -Detail $vanessaDetail `
        -Offer (Get-ToolOffer -Id "vanessa-automation" -Fallback "ITL installs Vanessa Automation automatically during init. Manual recovery: run helper action install-vanessa-automation.")

    $publishDefault = Get-WebPublishByDefault
    $publishAuto = Get-WebPublishAuto
    if ($PublishToWeb -or ($publishDefault -and $publishAuto)) {
        $apacheSettings = Get-EffectiveApacheSettings
        $webInstDetail = if ($apacheSettings.webInstPath) { $apacheSettings.webInstPath } else { "webinst.exe was not found next to PLATFORM_PATH and WEBINST_PATH is not set" }
        $results += New-ToolResult `
            -Id "apache-webinst" `
            -Name "Web publication webinst" `
            -Required $true `
            -Ok ([bool]$apacheSettings.webInstOk) `
            -Detail $webInstDetail `
            -Offer (Get-ToolOffer -Id "apache-webinst" -Fallback "Use the 1C webinst.exe located next to the selected 1cv8.exe, or set WEBINST_PATH only for a nonstandard 1C platform layout.")

        $apacheDetail = if ($apacheSettings.apacheFound) {
            "Config: $($apacheSettings.httpdConfPath); DocumentRoot: $($apacheSettings.documentRoot); URL base: $($apacheSettings.publicationUrlBase)"
        } elseif ($apacheSettings.manualPublicationRoot) {
            "Manual publication root: $($apacheSettings.publicationRoot); URL base: $($apacheSettings.publicationUrlBase)"
        } else {
            $apacheSettings.message
        }
        $results += New-ToolResult `
            -Id "apache-httpd" `
            -Name "Web server config" `
            -Required $true `
            -Ok ([bool]($apacheSettings.apacheFound -or $apacheSettings.manualPublicationRoot)) `
            -Detail $apacheDetail `
            -Offer (Get-ToolOffer -Id "apache-webinst" -Fallback "Prepare the web server outside ITL workflow, then run configure-web-publication or detect-web-publication.")

        $publicationDetail = if ($apacheSettings.publicationRoot) {
            "$($apacheSettings.publicationRoot) -> $($apacheSettings.publicationUrlBase)"
        } else {
            "Publication root could not be derived from the current web server settings."
        }
        $results += New-ToolResult `
            -Id "web-publication" `
            -Name "Web publication target" `
            -Required $true `
            -Ok (-not [string]::IsNullOrWhiteSpace([string]$apacheSettings.publicationRoot)) `
            -Detail $publicationDetail `
            -Offer "Set WEB_PUBLICATION_ROOT and WEB_PUBLICATION_URL_BASE, or run configure-web-publication."
    }

    $missingRequired = @()
    foreach ($result in $results) {
        if ($result.ok) {
            Write-Host "[OK] $($result.name): $($result.detail)"
        } else {
            $level = if ($result.required) { "MISSING" } else { "OPTIONAL" }
            Write-Host "[$level] $($result.name): $($result.detail)"
            if ($result.offer) {
                Write-Host "Suggested install/setup:"
                Write-Host $result.offer
            }
            if ($result.required) {
                $missingRequired += $result
            }
        }
    }

    if ($StopOnMissing -and $missingRequired.Count -gt 0) {
        throw "Required tools are missing. Install or configure them, then rerun this action."
    }
}

function List-Platforms {
    Write-Section "Installed 1C platforms"
    $platforms = @(Find-Installed1CPlatforms)
    if ($platforms.Count -eq 0) {
        Write-Host "No installed 1C platform versions were found under C:\Program Files\1cv8 or C:\Program Files (x86)\1cv8."
        Write-Host "Install 1C:Enterprise platform manually or enter the full path to bin\1cv8.exe."
        return
    }

    $index = 1
    foreach ($platform in $platforms) {
        Write-Host "$index. Version: $($platform.version)"
        Write-Host "   bin: $($platform.binPath)"
        Write-Host "   1cv8.exe: $($platform.exePath)"
        $index++
    }
}

function Assert-InfoBaseAvailable {
    param(
        [string]$Kind,
        [string]$Path,
        [string]$SettingName = "infobase path"
    )

    if ($Kind -eq "file") {
        $resolvedPath = Resolve-InfoBasePath $Path
        if (-not $resolvedPath) {
            throw "File infobase path is empty: $SettingName"
        }
        if (-not (Test-Path -LiteralPath $resolvedPath -PathType Container)) {
            throw "File infobase directory was not found: $resolvedPath. Check $SettingName before running 1C Designer."
        }

        $dbFile = Join-Path $resolvedPath "1Cv8.1CD"
        if (-not (Test-Path -LiteralPath $dbFile -PathType Leaf)) {
            throw "File infobase database file was not found: $dbFile. Check $SettingName; the helper will not let 1C create a new empty infobase during this workflow."
        }
    } elseif ($Kind -eq "server") {
        Require-Value $SettingName $Path | Out-Null
    } else {
        throw "Unknown infobase kind: $Kind"
    }
}

function New-FileInfoBaseConnectionString {
    param([Parameter(Mandatory = $true)][string]$Path)

    $resolvedPath = Resolve-InfoBasePath $Path
    if ([string]::IsNullOrWhiteSpace($resolvedPath)) {
        throw "File infobase path is empty."
    }

    return 'File="' + $resolvedPath + '";'
}

function New-InfobaseArgs {
    param(
        [string]$Kind,
        [string]$Path,
        [string]$User,
        [string]$Password
    )

    $args = @()
    if ($Kind -eq "file") {
        $args += @("/F", (Resolve-InfoBasePath $Path))
    } elseif ($Kind -eq "server") {
        $args += @("/S", $Path)
    } else {
        throw "Unknown infobase kind: $Kind"
    }

    $Password = ConvertFrom-OptionalPasswordAnswer $Password
    if ($User) {
        $args += @("/N", $User)
    }
    if (-not [string]::IsNullOrEmpty($Password)) {
        $args += @("/P", $Password)
    }

    return $args
}

function ConvertFrom-OptionalPasswordAnswer {
    param([AllowNull()][string]$Value)

    if ($null -eq $Value) {
        return ""
    }

    $trimmed = $Value.Trim()
    $noMarker = -join ([char[]](0x043D, 0x0435, 0x0442))
    if ($trimmed -eq "-" -or [string]::Equals($trimmed, $noMarker, [System.StringComparison]::OrdinalIgnoreCase)) {
        return ""
    }

    return $Value
}

function ConvertTo-NativeEmptyStringArgument {
    param([AllowNull()][string]$Value)

    if ($null -eq $Value) {
        return ""
    }

    return $Value
}

function ConvertTo-NativeCommandLineArgument {
    param([AllowNull()][string]$Argument)

    if ($null -eq $Argument -or $Argument.Length -eq 0) {
        return '""'
    }

    if ($Argument -notmatch '[\s"]') {
        return $Argument
    }

    $escaped = $Argument -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Join-NativeCommandLineArguments {
    param([string[]]$Arguments)

    $quoted = @()
    foreach ($arg in $Arguments) {
        $quoted += ConvertTo-NativeCommandLineArgument $arg
    }

    return ($quoted -join " ")
}

function Join-OneCCreateInfoBaseCommandLineArguments {
    param([string[]]$Arguments)

    if ($Arguments.Count -lt 2 -or $Arguments[0] -cne "CREATEINFOBASE") {
        throw "CREATEINFOBASE native arguments must start with CREATEINFOBASE and a file connection string."
    }
    $connectionString = [string]$Arguments[1]
    if ($connectionString -notmatch '^File="[^"\r\n]+";?$') {
        throw "CREATEINFOBASE file connection string is invalid: $connectionString"
    }

    # 1C parses CREATEINFOBASE from the raw Windows command line rather than
    # through the usual CommandLineToArgvW rules. Keep the connection-string
    # quotes literal; backslash-escaping them makes 1C reject the connection.
    $parts = @((ConvertTo-NativeCommandLineArgument $Arguments[0]), $connectionString)
    for ($index = 2; $index -lt $Arguments.Count; $index++) {
        $parts += ConvertTo-NativeCommandLineArgument $Arguments[$index]
    }
    return ($parts -join " ")
}

function Format-SafeCommandLine {
    param(
        [string]$Command,
        [string[]]$Arguments
    )

    $secretKeys = @("/P", "/ConfigurationRepositoryP")
    $parts = @((ConvertTo-NativeCommandLineArgument $Command))
    $maskNext = $false
    foreach ($arg in $Arguments) {
        if ($maskNext) {
            $parts += "<hidden>"
            $maskNext = $false
            continue
        }

        $parts += ConvertTo-NativeCommandLineArgument $arg
        if ($secretKeys -contains $arg) {
            $maskNext = $true
        }
    }

    return ($parts -join " ")
}

function Get-DesignerLogTerminalState {
    param(
        [string]$LogPath,
        [string]$SuccessPattern
    )

    if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{ state = "pending"; detail = "" }
    }

    try {
        $text = Get-Content -LiteralPath $LogPath -Raw -Encoding UTF8 -ErrorAction Stop
    } catch {
        return [pscustomobject]@{ state = "pending"; detail = "" }
    }
    if ([string]::IsNullOrWhiteSpace([string]$text)) {
        return [pscustomobject]@{ state = "pending"; detail = "" }
    }

    $lockErrorText = -join ([char[]](1086, 1096, 1080, 1073, 1082, 1072, 32, 1073, 1083, 1086, 1082, 1080, 1088, 1086, 1074, 1082, 1080, 32, 1080, 1085, 1092, 1086, 1088, 1084, 1072, 1094, 1080, 1086, 1085, 1085, 1086, 1081, 32, 1073, 1072, 1079, 1099))
    $couldNotText = -join ([char[]](1085, 1077, 32, 1091, 1076, 1072, 1083, 1086, 1089, 1100))
    $impossibleText = -join ([char[]](1085, 1077, 1074, 1086, 1079, 1084, 1086, 1078, 1085, 1086))
    $errorText = -join ([char[]](1086, 1096, 1080, 1073, 1082, 1072))
    $errorsText = -join ([char[]](1086, 1096, 1080, 1073, 1082, 1080))
    $failurePattern = '(?im)^.*(?:(?<![\p{{L}}\p{{N}}_])(?:{0}|{1}|{2}|{3}|{4})(?![\p{{L}}\p{{N}}_])|\berrors?\b|\bfailed\b).*$' -f `
        [regex]::Escape($lockErrorText),
        [regex]::Escape($couldNotText),
        [regex]::Escape($impossibleText),
        [regex]::Escape($errorText),
        [regex]::Escape($errorsText)
    $noFailurePattern = '(?i)(?:\u043e\u0448\u0438\u0431\u043a\u0438\s+\u043e\u0442\u0441\u0443\u0442\u0441\u0442\u0432\u0443\u044e\u0442|\u043e\u0448\u0438\u0431\u043e\u043a\s+\u043d\u0435\s+\u043e\u0431\u043d\u0430\u0440\u0443\u0436\u0435\u043d\u043e|\u0431\u0435\u0437\s+\u043e\u0448\u0438\u0431\u043e\u043a|\b0\s+errors?\b|\berrors?\s*[:=]\s*0\b|\bno\s+errors?\b)'
    foreach ($line in @([string]$text -split '[\r\n]+')) {
        $failureCandidate = [string]$line
        $pathField = [regex]::Match($failureCandidate, '^(?<label>\s*[^:]+:)\s*(?:[A-Za-z]:[\\/]|\\\\)')
        if ($pathField.Success) {
            # Designer reports source and target paths as labelled fields. A
            # project-controlled directory such as "review-calendar-error"
            # is data, not a terminal failure marker. Keep the label so an
            # actual "Error: C:\..." or "Ошибка: C:\..." line still fails.
            $failureCandidate = [string]$pathField.Groups['label'].Value
        }
        if ([regex]::IsMatch($failureCandidate, $noFailurePattern)) {
            continue
        }
        $failureMatch = [regex]::Match($failureCandidate, $failurePattern)
        if ($failureMatch.Success) {
            return [pscustomobject]@{
                state = "failure"
                detail = (($failureMatch.Value -replace '[\r\n]+', ' ').Trim())
            }
        }
    }

    if ($SuccessPattern -and [regex]::IsMatch([string]$text, $SuccessPattern)) {
        return [pscustomobject]@{ state = "success"; detail = "" }
    }

    return [pscustomobject]@{ state = "pending"; detail = "" }
}

function Get-DesignerConfigurationUpdateSuccessText {
    return (-join ([char[]](
        1054, 1073, 1085, 1086, 1074, 1083, 1077, 1085, 1080, 1077, 32,
        1082, 1086, 1085, 1092, 1080, 1075, 1091, 1088, 1072, 1094, 1080, 1080,
        32, 1091, 1089, 1087, 1077, 1096, 1085, 1086, 32, 1079, 1072, 1074, 1077,
        1088, 1096, 1077, 1085, 1086
    )))
}

function Get-DesignerConfigurationUpdateSuccessPattern {
    $successText = Get-DesignerConfigurationUpdateSuccessText
    return ("(?im)^\s*" + [regex]::Escape($successText) + "\s*$")
}

function Get-DesignerDumpArtifactState {
    param(
        [string]$Path,
        [System.Collections.Generic.HashSet[string]]$FilePaths,
        [string]$ProgressPath
    )

    try {
        $configurationPath = Join-Path $Path "Configuration.xml"
        $dumpInfoPath = Join-Path $Path "ConfigDumpInfo.xml"
        if (-not (Test-Path -LiteralPath $configurationPath -PathType Leaf -ErrorAction Stop) -or
            -not (Test-Path -LiteralPath $dumpInfoPath -PathType Leaf -ErrorAction Stop)) {
            return [pscustomobject]@{
                ready = $false
                signature = ""
                fileCount = 0
                totalBytes = [int64]0
                latestWriteTimeUtcTicks = [int64]0
            }
        }

        $root = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
        $fileCount = 0
        [int64]$totalBytes = 0
        [int64]$latestWriteTimeUtcTicks = 0
        $progressClock = if ($ProgressPath) { [Diagnostics.Stopwatch]::StartNew() } else { $null }
        $directories = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
        $directories.Push([IO.DirectoryInfo]::new($root))
        while ($directories.Count -gt 0) {
            foreach ($entry in $directories.Pop().EnumerateFileSystemInfos()) {
                if ($null -ne $progressClock -and $progressClock.ElapsedMilliseconds -ge 1000) {
                    # The parent samples this file's write time until the worker
                    # exits, then reads the completed JSON from the same path.
                    [IO.File]::WriteAllText($ProgressPath, '')
                    $progressClock.Restart()
                }
                if ($entry -is [IO.DirectoryInfo]) {
                    # Match Get-ChildItem -Recurse and stay in the dump tree.
                    if (-not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        $directories.Push($entry)
                    }
                    continue
                }
                if ($null -ne $FilePaths) {
                    [void]$FilePaths.Add($entry.FullName.Substring($root.Length + 1).Replace('\', '/'))
                }
                $fileCount++
                $totalBytes += [int64]$entry.Length
                $latestWriteTimeUtcTicks = [Math]::Max($latestWriteTimeUtcTicks, $entry.LastWriteTimeUtc.Ticks)
            }
        }
        if ($fileCount -lt 2) {
            return [pscustomobject]@{
                ready = $false
                signature = ""
                fileCount = $fileCount
                totalBytes = $totalBytes
                latestWriteTimeUtcTicks = $latestWriteTimeUtcTicks
            }
        }

        $configuration = Get-Item -LiteralPath $configurationPath -Force -ErrorAction Stop
        $dumpInfo = Get-Item -LiteralPath $dumpInfoPath -Force -ErrorAction Stop
        $signature = "{0}|{1}|{2}|{3}|{4}|{5}|{6}" -f `
            $fileCount,
            $totalBytes,
            $latestWriteTimeUtcTicks,
            $configuration.Length,
            $configuration.LastWriteTimeUtc.Ticks,
            $dumpInfo.Length,
            $dumpInfo.LastWriteTimeUtc.Ticks
        return [pscustomobject]@{
            ready = $true
            signature = $signature
            fileCount = $fileCount
            totalBytes = $totalBytes
            latestWriteTimeUtcTicks = $latestWriteTimeUtcTicks
        }
    } catch {
        if ($ProgressPath) { throw }
        return [pscustomobject]@{
            ready = $false
            signature = ""
            fileCount = 0
            totalBytes = [int64]0
            latestWriteTimeUtcTicks = [int64]0
        }
    }
}

function Start-DesignerDumpArtifactScan {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [Parameter(Mandatory = $true)][string]$Path
    )

    if ($null -ne $ProbeState.scanProcess) {
        throw "Designer dump artifact scan is already running."
    }

    $outputPath = Join-Path (Get-Agent1cTempRoot) ("designer-dump-probe-{0}-{1}.json" -f $PID, ([guid]::NewGuid().ToString("N")))
    $inputPayload = [ordered]@{
        path = [System.IO.Path]::GetFullPath($Path)
        outputPath = $outputPath
    } | ConvertTo-Json -Compress
    $inputBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($inputPayload))
    $scanBody = ${function:Get-DesignerDumpArtifactState}.ToString()
    $commandText = @"
`$ErrorActionPreference = 'Stop'
`$inputPayload = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$inputBase64')) | ConvertFrom-Json
`$outputPath = [string]`$inputPayload.outputPath
function Get-DesignerDumpArtifactState {
$scanBody
}
try {
    `$state = Get-DesignerDumpArtifactState -Path ([string]`$inputPayload.path) -ProgressPath `$outputPath
    `$payload = @{ status='completed'; state=`$state }
} catch {
    `$payload = @{ status='failed'; error=((`$_.Exception.Message -replace '[\r\n]+',' ').Trim()) }
}
[System.IO.File]::WriteAllText(`$outputPath, ((`$payload | ConvertTo-Json -Compress) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding `$false))
if (`$payload.status -eq 'failed') { exit 1 }
exit 0
"@
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($commandText))
    $process = Start-Process `
        -FilePath "powershell" `
        -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encodedCommand) `
        -WorkingDirectory $script:ProjectRoot `
        -WindowStyle Hidden `
        -PassThru
    if ($null -eq $process) {
        throw "Could not start the bounded Designer dump artifact scan."
    }
    $ProbeState.scanProcess = $process
    $ProbeState.scanOutputPath = $outputPath
    $ProbeState.scanStartedAtUtc = [DateTime]::UtcNow
}

function Stop-DesignerDumpArtifactScan {
    param([Parameter(Mandatory = $true)][object]$ProbeState)

    $termination = [pscustomobject]@{ confirmed = $true; error = "" }
    if ($null -ne $ProbeState.scanProcess) {
        try {
            $ProbeState.scanProcess.Refresh()
            if (-not $ProbeState.scanProcess.HasExited) {
                $termination = Stop-NativeProcessForSafety -Process $ProbeState.scanProcess
            }
        } catch {
            $termination = [pscustomobject]@{ confirmed = $false; error = (($_.Exception.Message -replace '[\r\n]+', ' ').Trim()) }
        }
    }
    if ($ProbeState.scanOutputPath -and (Test-Path -LiteralPath $ProbeState.scanOutputPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $ProbeState.scanOutputPath -Force -ErrorAction SilentlyContinue
    }
    $ProbeState.scanProcess = $null
    $ProbeState.scanOutputPath = ""
    $ProbeState.scanStartedAtUtc = $null
    return $termination
}

function Publish-DesignerCompletionProbeStatus {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [Parameter(Mandatory = $true)][string]$Phase,
        [Parameter(Mandatory = $true)][DateTime]$StartedAtUtc,
        [AllowNull()][object]$LastCompletedAtUtc = $null
    )

    $now = [DateTime]::UtcNow
    $phaseChanged = [string]$script:RunProbePhase -ne $Phase
    $ageSeconds = [int][Math]::Max(0, [Math]::Floor(($now - $StartedAtUtc).TotalSeconds))
    $script:RunProbePhase = $Phase
    $script:RunProbeStartedAt = $StartedAtUtc.ToString("o")
    $script:RunProbeAgeSeconds = $ageSeconds
    $script:RunProbeLastCompletedAt = if ($null -ne $LastCompletedAtUtc) { ([DateTime]$LastCompletedAtUtc).ToString("o") } else { "" }
    $script:RunLiveness = "probe-running"
    $detail = "liveness=probe-running; probePhase=$Phase; probeAge=${ageSeconds}s"
    if (-not [string]::IsNullOrWhiteSpace($RunStatusPath) -and
        ($phaseChanged -or
         $ProbeState.probeLastStatusPublishedAtUtc -eq [DateTime]::MinValue -or
         ($now - [DateTime]$ProbeState.probeLastStatusPublishedAtUtc).TotalSeconds -ge 1)) {
        $ProbeState.probeLastStatusPublishedAtUtc = $now
        $script:RunStageDetail = $detail
        Write-RunStatus -Status "running"
    }
}

function Receive-DesignerDumpArtifactScan {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$PublishStatus
    )

    if ($null -eq $ProbeState.scanProcess) {
        Start-DesignerDumpArtifactScan -ProbeState $ProbeState -Path $Path
    }
    $now = [DateTime]::UtcNow
    if ($PublishStatus) {
        Publish-DesignerCompletionProbeStatus `
            -ProbeState $ProbeState `
            -Phase "dump-artifact-scan" `
            -StartedAtUtc ([DateTime]$ProbeState.scanStartedAtUtc) `
            -LastCompletedAtUtc $ProbeState.scanLastCompletedAtUtc
    }
    $ProbeState.scanProcess.Refresh()
    if (-not $ProbeState.scanProcess.HasExited) {
        $startedAtUtc = [DateTime]$ProbeState.scanStartedAtUtc
        $lastProgressAtUtc = [IO.File]::GetLastWriteTimeUtc($ProbeState.scanOutputPath)
        if ($lastProgressAtUtc -lt $startedAtUtc) { $lastProgressAtUtc = $startedAtUtc }
        $timeoutSeconds = $ProbeState.scanTimeoutSeconds
        $timeoutKind = if (($now - $startedAtUtc).TotalSeconds -ge $timeoutSeconds) {
            'total'
        } elseif (($now - $lastProgressAtUtc).TotalSeconds -ge $ProbeState.subProbeTimeoutSeconds) {
            $timeoutSeconds = $ProbeState.subProbeTimeoutSeconds
            'no-progress'
        }
        if ($timeoutKind) {
            $termination = Stop-DesignerDumpArtifactScan -ProbeState $ProbeState
            $setting = if ($timeoutKind -eq 'total') { 'DESIGNER_DUMP_ARTIFACT_SCAN_TIMEOUT_SECONDS' } else { 'DESIGNER_COMPLETION_PROBE_TIMEOUT_SECONDS' }
            throw "DESIGNER_COMPLETION_PROBE_TIMEOUT phase=dump-artifact-scan timeoutKind=$timeoutKind timeoutSeconds=$timeoutSeconds terminationConfirmed=$($termination.confirmed) terminationError='$($termination.error)'. For a slow filesystem, increase $setting in .dev.env and repeat the original command."
        }
        return [pscustomobject]@{ status = "pending"; value = $null }
    }

    $ProbeState.scanProcess.WaitForExit()
    $exitCode = [int]$ProbeState.scanProcess.ExitCode
    $outputPath = [string]$ProbeState.scanOutputPath
    $payload = $null
    try {
        if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            throw "Bounded Designer dump artifact scan did not create its result."
        }
        $payload = Get-Content -LiteralPath $outputPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } finally {
        if (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $outputPath -Force -ErrorAction SilentlyContinue
        }
        $ProbeState.scanProcess = $null
        $ProbeState.scanOutputPath = ""
        $ProbeState.scanStartedAtUtc = $null
    }
    if ($exitCode -ne 0 -or $null -eq $payload -or [string]$payload.status -ne "completed") {
        $errorText = if ($null -ne $payload) { [string]$payload.error } else { "unknown worker failure" }
        throw "Designer dump artifact scan failed: $errorText"
    }
    $ProbeState.scanLastCompletedAtUtc = [DateTime]::UtcNow
    return [pscustomobject]@{
        status = "completed"
        value = $payload.state
    }
}

function Invoke-BoundedDesignerDumpArtifactState {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateRange(5, 300)][int]$TimeoutSeconds = (Get-DesignerCompletionProbeTimeoutSeconds),
        [int]$ScanTimeoutSeconds = (Get-DesignerDumpArtifactScanTimeoutSeconds)
    )

    $state = New-DesignerArtifactProbeState -SubProbeTimeoutSeconds $TimeoutSeconds -ScanTimeoutSeconds $ScanTimeoutSeconds
    try {
        while ($true) {
            $result = Receive-DesignerDumpArtifactScan -ProbeState $state -Path $Path
            if ($result.status -eq "completed") { return $result.value }
            [System.Threading.Thread]::Sleep(100)
        }
    } finally {
        if ($null -ne $state.scanProcess) {
            [void](Stop-DesignerDumpArtifactScan -ProbeState $state)
        }
    }
}

function Get-DesignerFileArtifactState {
    param(
        [string]$Path,
        [switch]$AllowEmpty
    )

    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop)) {
            return [pscustomobject]@{ ready = $false; signature = ""; length = [int64]0; latestWriteTimeUtcTicks = [int64]0 }
        }
        $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (-not $AllowEmpty -and $file.Length -le 0) {
            return [pscustomobject]@{
                ready = $false
                signature = ""
                length = [int64]$file.Length
                latestWriteTimeUtcTicks = [int64]$file.LastWriteTimeUtc.Ticks
            }
        }
        return [pscustomobject]@{
            ready = $true
            signature = ("{0}|{1}" -f $file.Length, $file.LastWriteTimeUtc.Ticks)
            length = [int64]$file.Length
            latestWriteTimeUtcTicks = [int64]$file.LastWriteTimeUtc.Ticks
        }
    } catch {
        return [pscustomobject]@{ ready = $false; signature = ""; length = [int64]0; latestWriteTimeUtcTicks = [int64]0 }
    }
}

function New-DesignerArtifactProbeState {
    param(
        [ValidateRange(5, 300)][int]$SubProbeTimeoutSeconds = 30,
        [int]$ScanTimeoutSeconds
    )

    return [pscustomobject]@{
        lastSignature = ""
        stableSinceUtc = $null
        nextCheckAtUtc = [DateTime]::MinValue
        confirmedState = $null
        subProbeTimeoutSeconds = $SubProbeTimeoutSeconds
        scanTimeoutSeconds = $ScanTimeoutSeconds
        scanProcess = $null
        scanOutputPath = ""
        scanStartedAtUtc = $null
        scanLastCompletedAtUtc = $null
        probeLastStatusPublishedAtUtc = [DateTime]::MinValue
    }
}

function Test-DesignerArtifactStability {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [Parameter(Mandatory = $true)][object]$ArtifactState,
        [string]$InitialSignature,
        [ValidateRange(0, 300)][int]$StabilitySeconds,
        [DateTime]$ObservedAtUtc = [DateTime]::UtcNow
    )

    if (-not $ArtifactState.ready -or [string]$ArtifactState.signature -eq $InitialSignature) {
        $ProbeState.lastSignature = ""
        $ProbeState.stableSinceUtc = $null
        $ProbeState.nextCheckAtUtc = $ObservedAtUtc.AddSeconds(1)
        $ProbeState.confirmedState = $null
        return $false
    }

    $signature = [string]$ArtifactState.signature
    if ($signature -ne [string]$ProbeState.lastSignature) {
        $ProbeState.lastSignature = $signature
        [int64]$lastWriteTicks = 0
        if ($ArtifactState.PSObject.Properties.Name -contains "latestWriteTimeUtcTicks") {
            $lastWriteTicks = [int64]$ArtifactState.latestWriteTimeUtcTicks
        }
        $ProbeState.stableSinceUtc = if ($lastWriteTicks -gt 0) {
            [DateTime]::new($lastWriteTicks, [DateTimeKind]::Utc)
        } else {
            $ObservedAtUtc
        }
    }

    $stableAtUtc = ([DateTime]$ProbeState.stableSinceUtc).AddSeconds($StabilitySeconds)
    if ($StabilitySeconds -eq 0 -or $ObservedAtUtc -ge $stableAtUtc) {
        $ProbeState.nextCheckAtUtc = [DateTime]::MaxValue
        $ProbeState.confirmedState = $ArtifactState
        return $true
    }

    $ProbeState.nextCheckAtUtc = $stableAtUtc
    return $false
}

function Test-DesignerInfoBaseReleased {
    param(
        [string]$InfoBaseKind,
        [string]$InfoBasePath
    )

    if ($InfoBaseKind -ne "file") {
        return $true
    }

    try {
        $databasePath = Join-Path (Resolve-InfoBasePath $InfoBasePath) "1Cv8.1CD"
        if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf -ErrorAction Stop)) {
            return $false
        }
        $stream = [System.IO.File]::Open(
            $databasePath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::None
        )
        $stream.Dispose()
        return $true
    } catch {
        return $false
    }
}

function ConvertTo-DesignerIdentityTimeUtc {
    param([AllowNull()][object]$CreationTime)
    $start = [DateTimeOffset]::MinValue
    if ($CreationTime -is [datetime]) { $start = [DateTimeOffset]$CreationTime.ToUniversalTime() }
    elseif (-not [DateTimeOffset]::TryParse([string]$CreationTime, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None, [ref]$start)) { throw 'DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: process creation time is required.' }
    # Identity and its invocation lower bound use the same UTC CIM precision.
    $ticks = $start.UtcDateTime.Ticks - ($start.UtcDateTime.Ticks % 10)
    return [datetime]::new($ticks,[DateTimeKind]::Utc)
}

function Get-NativeLauncherProcessIdentity {
    param([Parameter(Mandatory = $true)][object]$ProcessInfo)
    $name = [string](Get-StateValue -State $ProcessInfo -Name 'Name' -Default '')
    if (-not $name) { $name = [string](Get-StateValue -State $ProcessInfo -Name 'ProcessName' -Default '') }
    if ($name -and -not $name.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { $name += '.exe' }
    $creation = Get-StateValue -State $ProcessInfo -Name 'CreationDate' -Default $null
    if ($null -eq $creation) { $creation = Get-StateValue -State $ProcessInfo -Name 'processStartTime' -Default $null }
    if ($null -eq $creation) { $creation = Get-StateValue -State $ProcessInfo -Name 'StartTime' -Default $null }
    $start = ConvertTo-DesignerIdentityTimeUtc -CreationTime $creation
    if (-not $name -or [IO.Path]::GetFileName($name) -cne $name) { throw 'DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: launcher executable name is required.' }
    return [pscustomobject]@{ name=$name.ToLowerInvariant(); startTimeUtc=$start.ToString('o') }
}

function Get-DesignerProcessIdentity {
    param([Parameter(Mandatory = $true)][object]$ProcessInfo)
    $identity = Get-NativeLauncherProcessIdentity -ProcessInfo $ProcessInfo
    if ($identity.name -notin @('1cv8.exe', '1cv8c.exe')) { throw 'DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: native 1C process name is required.' }
    return $identity
}

function Set-DesignerNativeLaunchIdentity {
    param([AllowNull()][object]$Record, [object]$Process, [string]$FilePath)
    if ($null -eq $Record -or [IO.Path]::GetFileName($FilePath) -notin @('1cv8.exe','1cv8c.exe')) { return }
    try {
        # The original launch owns this name and held process birth. ProcessName
        # may no longer be available after the real launcher exits/Refresh runs.
        $identity = Get-DesignerProcessIdentity -ProcessInfo ([pscustomobject]@{
            Name=[IO.Path]::GetFileName($FilePath); StartTime=$Process.StartTime })
        $identity | Add-Member NoteProperty processId ([int]$Process.Id)
        $Record | Add-Member NoteProperty processIdentity $identity -Force
    } catch { }
}

function Set-DesignerInvocationLauncherIdentity {
    param([object]$ProbeState, [object]$ProbeContext)
    $scopes = @(if ($null -ne $ProbeContext -and $ProbeContext.PSObject.Properties['nativeOperationScopes']) { $ProbeContext.nativeOperationScopes })
    if ($scopes.Count -gt 0) { $ProbeState.ownedProcessScopes = $scopes }
    $id = [int](Get-StateValue -State $ProbeContext -Name 'processId' -Default 0)
    $birth = [string](Get-StateValue -State $ProbeContext -Name 'processStartTimeUtc' -Default '')
    $notBefore = [string](Get-StateValue -State $ProbeContext -Name 'invocationStartedAtUtc' -Default '')
    if ($notBefore) { $ProbeState.invocationStartedAtUtc = $notBefore }
    if ($id -gt 0) {
        $ProbeState.trackedProcessIds.Add($id) | Out-Null
        if ($birth -and -not $ProbeState.trackedProcessIdentities.ContainsKey($id)) {
            # The held launcher can be OneScript; discovered descendants remain
            # strictly 1C. Both identities retain exact name and captured birth.
            $ProbeState.trackedProcessIdentities[$id] = Get-NativeLauncherProcessIdentity -ProcessInfo ([pscustomobject]@{
                Name=([string](Get-StateValue -State $ProbeContext -Name 'processName' -Default '1cv8.exe')); processStartTime=$birth })
        }
        $exitTime = [string](Get-StateValue -State $ProbeContext -Name 'processExitTimeUtc' -Default '')
        if ($exitTime -and $ProbeState.trackedProcessIdentities.ContainsKey($id)) {
            $ProbeState.trackedProcessIdentities[$id] | Add-Member NoteProperty exitTimeUtc $exitTime -Force
        }
    }
}

function Get-DesignerOwnedProcessInventory {
    param([object[]]$Inventory, [System.Collections.IDictionary]$Identities, [int[]]$TrackedProcessIds,
        [string]$LogPath, [datetime]$InvocationStartedAtUtc, [object[]]$Scopes = @())
    $InvocationStartedAtUtc = ConvertTo-DesignerIdentityTimeUtc -CreationTime $InvocationStartedAtUtc
    foreach ($id in $TrackedProcessIds) {
        if (-not $Identities.Contains($id)) { throw "DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: launcher PID $id has no captured birth identity." }
    }
    $selected = @{}
    $parentObservations = @{}
    do {
        $changed = $false
        foreach ($candidate in $Inventory) {
            $id = [int]$candidate.ProcessId
            if ($selected.ContainsKey($id)) { continue }
            $parentId = [int]$candidate.ParentProcessId
            $matchesLog = $Scopes.Count -eq 0 -and $LogPath -and
                (Test-OneCCommandLineExactOutputPath -CommandLine ([string]$candidate.CommandLine) -ExpectedLogPath $LogPath)
            $matchedScopes = @($Scopes | Where-Object { Test-OneCNativeProcessInRunScopes -ProcessInfo $candidate -Scopes @($_) })
            $matchesScope = $matchedScopes.Count -gt 0
            if (-not ($Identities.Contains($id) -or $matchesScope -or ($Scopes.Count -eq 0 -and $matchesLog) -or $Identities.Contains($parentId))) { continue }
            $identity = Get-DesignerProcessIdentity -ProcessInfo $candidate
            $birth = ConvertTo-DesignerIdentityTimeUtc -CreationTime $identity.startTimeUtc
            if ($Identities.Contains($id)) {
                $expected = $Identities[$id]
                if (($identity.name -cne $expected.name -or $identity.startTimeUtc -cne $expected.startTimeUtc) -and -not $matchesScope) { continue }
            } elseif (-not $matchesScope) {
                $matchesLog = $Scopes.Count -eq 0 -and $matchesLog
                $matchesParent = -not $matchesLog -and $Identities.Contains($parentId) -and $birth -ge ([DateTimeOffset]$Identities[$parentId].startTimeUtc).UtcDateTime
                $liveParent = @($Inventory | Where-Object { [int]$_.ProcessId -eq $parentId })
                $parentExit = if ($matchesParent) { [string](Get-StateValue -State $Identities[$parentId] -Name 'exitTimeUtc' -Default '') } else { '' }
                if ($matchesParent -and $parentExit) {
                    # A child born during the original parent's captured lifetime
                    # remains ours even after that parent's numeric PID is reused.
                    $matchesParent = $birth -le ([DateTimeOffset]$parentExit).UtcDateTime
                } elseif ($matchesParent -and $liveParent.Count -gt 0) {
                    $currentParent = Get-NativeLauncherProcessIdentity -ProcessInfo $liveParent[0]
                    $matchesParent = $currentParent.startTimeUtc -ceq $Identities[$parentId].startTimeUtc -and $currentParent.name -ceq $Identities[$parentId].name
                } elseif ($matchesParent) {
                    if (-not $parentObservations.ContainsKey($parentId)) {
                        $parentObservations[$parentId] = @(Get-CimInstance Win32_Process -Filter "ProcessId=$parentId" -OperationTimeoutSec 2 -ErrorAction Stop)
                    }
                    $currentParents = @($parentObservations[$parentId])
                    if ($currentParents.Count -gt 0) {
                        $currentParent = Get-NativeLauncherProcessIdentity -ProcessInfo $currentParents[0]
                        $matchesParent = $currentParent.startTimeUtc -ceq $Identities[$parentId].startTimeUtc -and $currentParent.name -ceq $Identities[$parentId].name
                    } else {
                        $parentExit = [string](Get-StateValue -State $Identities[$parentId] -Name 'exitTimeUtc' -Default '')
                        if (-not $parentExit) { throw "DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: parent PID $parentId has no live or captured exit identity." }
                        $matchesParent = $birth -le ([DateTimeOffset]$parentExit).UtcDateTime
                    }
                }
                if ($birth -lt $InvocationStartedAtUtc -or -not ($matchesLog -or $matchesParent)) { continue }
            }
            if ($Identities.Contains($id) -and $identity.startTimeUtc -ceq $Identities[$id].startTimeUtc) {
                $priorExit = [string](Get-StateValue -State $Identities[$id] -Name 'exitTimeUtc' -Default '')
                if ($priorExit) { $identity | Add-Member NoteProperty exitTimeUtc $priorExit }
            }
            $Identities[$id] = $identity
            $selected[$id] = [pscustomobject]@{
                OwnedByInvocation=$true; Name=$identity.name; ProcessId=$id; ParentProcessId=$parentId
                processStartTime=$identity.startTimeUtc
                matchedScopes=$matchedScopes
                KernelModeTime=[int64](Get-StateValue -State $candidate -Name 'KernelModeTime' -Default 0)
                UserModeTime=[int64](Get-StateValue -State $candidate -Name 'UserModeTime' -Default 0)
                WorkingSetSize=[int64](Get-StateValue -State $candidate -Name 'WorkingSetSize' -Default 0)
            }
            $changed = $true
        }
    } while ($changed)
    return @($selected.Values | Sort-Object ProcessId)
}

function New-DesignerInvocationProbeState {
    param(
        [int]$LauncherProcessId,
        [int]$StallWarningSeconds = -1,
        [int]$StallTimeoutSeconds = -1,
        [int]$SubProbeTimeoutSeconds = -1,
        [object[]]$OwnedProcessScopes = @()
    )

    $trackedProcessIds = [System.Collections.Generic.HashSet[int]]::new()
    $identities = @{}
    if ($LauncherProcessId -gt 0) {
        $trackedProcessIds.Add($LauncherProcessId) | Out-Null
        try { $identities[$LauncherProcessId] = Get-DesignerProcessIdentity -ProcessInfo (Get-Process -Id $LauncherProcessId -ErrorAction Stop) } catch { }
    }
    if ($StallWarningSeconds -lt 0) {
        $StallWarningSeconds = Get-DesignerStallWarningSeconds
    }
    if ($StallTimeoutSeconds -lt 0) {
        $StallTimeoutSeconds = Get-DesignerStallTimeoutSeconds
    }
    if ($SubProbeTimeoutSeconds -lt 0) {
        $SubProbeTimeoutSeconds = Get-DesignerCompletionProbeTimeoutSeconds
    }
    if ($StallTimeoutSeconds -le $StallWarningSeconds) {
        throw "DESIGNER_STALL_TIMEOUT_SECONDS ($StallTimeoutSeconds) must be greater than DESIGNER_STALL_WARNING_SECONDS ($StallWarningSeconds)."
    }
    return [pscustomobject]@{
        trackedProcessIds = $trackedProcessIds
        trackedProcessIdentities = $identities
        invocationStartedAtUtc = $(if ($identities.ContainsKey($LauncherProcessId)) { $identities[$LauncherProcessId].startTimeUtc } else { [DateTime]::UtcNow.ToString('o') })
        ownedProcessScopes = @($OwnedProcessScopes)
        lastDiagnosticSecond = -1
        nextProcessCheckAtUtc = [DateTime]::MinValue
        lastProcessState = $null
        processesReleasedSinceUtc = $null
        processesReleaseConfirmed = $false
        stallWarningSeconds = $StallWarningSeconds
        stallTimeoutSeconds = $StallTimeoutSeconds
        stallTimeoutExceeded = $false
        stallTimeoutExceededAtUtc = $null
        stallConfirmationSeconds = 30
        stallTermination = $null
        stallCleanup = $null
        startedAtUtc = [DateTime]::UtcNow
        lastObservedAtUtc = $null
        lastEvidenceAtUtc = $null
        lastProcessSignature = ""
        lastCpuTime100ns = [int64]0
        lastCpuSampleAvailable = $false
        lastLogSignature = ""
        lastLogLength = [int64]0
        lastPublishedAtUtc = [DateTime]::MinValue
        lastPublishedLiveness = ""
        stagePrefix = ""
        lastObservation = $null
        subProbeTimeoutSeconds = $SubProbeTimeoutSeconds
        processProbeStartedAtUtc = $null
        processProbeFailureStartedAtUtc = $null
        processProbeLastCompletedAtUtc = $null
        processScanProcess = $null
        processScanOutputPath = ""
        processScanInputPath = ""
        processScanStartedAtUtc = $null
        infoBaseReleaseDatabasePath = ""
        probeLastStatusPublishedAtUtc = [DateTime]::MinValue
    }
}

function Start-DesignerProcessEnumeration {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [string]$LogPath
    )

    if ($null -ne $ProbeState.processScanProcess) {
        throw "Designer process enumeration is already running."
    }

    $outputPath = Join-Path (Get-Agent1cTempRoot) ("designer-process-probe-{0}-{1}.json" -f $PID, ([guid]::NewGuid().ToString("N")))
    $inputPath = [IO.Path]::ChangeExtension($outputPath, 'input.json')
    $inputPayload = @{
        outputPath = $outputPath
        operationTimeoutSeconds = [int][Math]::Max(1, [Math]::Min(10, [int]$ProbeState.subProbeTimeoutSeconds))
        trackedProcessIds = @($ProbeState.trackedProcessIds)
        trackedProcessIdentities = @($ProbeState.trackedProcessIdentities.GetEnumerator() | ForEach-Object { @{ processId=[int]$_.Key; name=$_.Value.name; startTimeUtc=$_.Value.startTimeUtc; exitTimeUtc=(Get-StateValue -State $_.Value -Name 'exitTimeUtc' -Default '') } })
        invocationStartedAtUtc = $ProbeState.invocationStartedAtUtc
        ownedProcessScopes = @(if ($ProbeState.PSObject.Properties['ownedProcessScopes']) { $ProbeState.ownedProcessScopes })
        helperLibraryPath = $script:Agent1cCoreRoot
        logPath = $(if ($LogPath) { [System.IO.Path]::GetFullPath($LogPath) } else { "" })
        databasePath = [string]$ProbeState.infoBaseReleaseDatabasePath
    } | ConvertTo-Json -Compress -Depth 10
    # Ownership evidence grows with a long native build. Keep the complete
    # payload in an owned UTF-8 file; only its path enters the bounded command.
    $inputPathBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($inputPath))
    $commandText = @"
`$ErrorActionPreference = 'Stop'
`$inputPath = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$inputPathBase64'))
`$inputPayload = [IO.File]::ReadAllText(`$inputPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
`$payload = `$null
try {
    `$scopes = @(`$inputPayload.ownedProcessScopes)
    foreach (`$module in @('agent-1c.core.ps1','agent-1c.runtime-values.ps1','agent-1c.sessions.ps1')) { . (Join-Path ([string]`$inputPayload.helperLibraryPath) `$module) }
    `$inventory = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='1cv8.exe' OR Name='1cv8c.exe'" -OperationTimeoutSec ([uint32]`$inputPayload.operationTimeoutSeconds) -ErrorAction Stop)
    `$identities = @{}
    foreach (`$identity in @(`$inputPayload.trackedProcessIdentities)) { `$identities[[int]`$identity.processId] = `$identity }
    `$processes = @(Get-DesignerOwnedProcessInventory -Inventory `$inventory -Identities `$identities -TrackedProcessIds @(`$inputPayload.trackedProcessIds) -LogPath ([string]`$inputPayload.logPath) -InvocationStartedAtUtc ([datetime]`$inputPayload.invocationStartedAtUtc) -Scopes `$scopes)
    `$infoBaseReleaseChecked = `$false
    `$infoBaseReleased = `$false
    if (`$inputPayload.databasePath -and `$processes.Count -eq 0) {
        `$infoBaseReleaseChecked = `$true
        if (Test-Path -LiteralPath ([string]`$inputPayload.databasePath) -PathType Leaf -ErrorAction Stop) {
            try {
                `$stream = [System.IO.File]::Open(
                    [string]`$inputPayload.databasePath,
                    [System.IO.FileMode]::Open,
                    [System.IO.FileAccess]::Read,
                    [System.IO.FileShare]::None
                )
                `$stream.Dispose()
                `$infoBaseReleased = `$true
            } catch {
                `$infoBaseReleased = `$false
            }
        }
    }
    `$payload = [ordered]@{
        status='completed'
        processes=`$processes
        infoBaseReleaseChecked=`$infoBaseReleaseChecked
        infoBaseReleased=`$infoBaseReleased
        error=''
    }
} catch {
    `$payload = [ordered]@{ status='failed'; processes=@(); infoBaseReleaseChecked=`$false; infoBaseReleased=`$false; error=((`$_.Exception.Message -replace '[\r\n]+',' ').Trim()) }
}
[System.IO.File]::WriteAllText([string]`$inputPayload.outputPath, ((`$payload | ConvertTo-Json -Compress -Depth 4) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding `$false))
if (`$payload.status -eq 'failed') { exit 1 }
exit 0
"@
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($commandText))
    $inputCreated = $false
    try {
        # This unique private file is consumed only after Start-Process. Close
        # it before launch; an atomic rename adds a sharing failure boundary
        # without protecting any concurrent reader. Never overwrite a collision.
        $inputStream = [IO.File]::Open($inputPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $inputCreated = $true
        try {
            $inputBytes = (Get-Utf8Encoding).GetBytes($inputPayload)
            $inputStream.Write($inputBytes, 0, $inputBytes.Length)
        } finally {
            $inputStream.Dispose()
        }
        $process = Start-Process `
            -FilePath "powershell" `
            -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encodedCommand) `
            -WorkingDirectory $script:ProjectRoot `
            -WindowStyle Hidden `
            -PassThru
        if ($null -eq $process) {
            throw "Could not start the bounded Designer process enumeration."
        }
    } catch {
        if ($inputCreated) { Remove-Item -LiteralPath $inputPath -Force -ErrorAction SilentlyContinue }
        throw
    }
    $ProbeState.processScanProcess = $process
    $ProbeState.processScanOutputPath = $outputPath
    $ProbeState.processScanInputPath = $inputPath
    $ProbeState.processScanStartedAtUtc = [DateTime]::UtcNow
    $ProbeState.processProbeStartedAtUtc = $ProbeState.processScanStartedAtUtc
}

function Stop-DesignerProcessEnumeration {
    param([Parameter(Mandatory = $true)][object]$ProbeState)

    $termination = [pscustomobject]@{ confirmed = $true; error = "" }
    if ($null -ne $ProbeState.processScanProcess) {
        try {
            $ProbeState.processScanProcess.Refresh()
            if (-not $ProbeState.processScanProcess.HasExited) {
                $termination = Stop-NativeProcessForSafety -Process $ProbeState.processScanProcess
            }
        } catch {
            $termination = [pscustomobject]@{ confirmed = $false; error = (($_.Exception.Message -replace '[\r\n]+', ' ').Trim()) }
        }
    }
    if ($ProbeState.processScanOutputPath -and (Test-Path -LiteralPath $ProbeState.processScanOutputPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $ProbeState.processScanOutputPath -Force -ErrorAction SilentlyContinue
    }
    $inputPath = [string](Get-StateValue -State $ProbeState -Name 'processScanInputPath' -Default '')
    if ($termination.confirmed -and $inputPath) {
        Remove-Item -LiteralPath $inputPath -Force -ErrorAction SilentlyContinue
        $ProbeState.processScanInputPath = ''
    }
    $ProbeState.processScanProcess = $null
    $ProbeState.processScanOutputPath = ""
    $ProbeState.processScanStartedAtUtc = $null
    return $termination
}

function Receive-DesignerProcessEnumeration {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [string]$LogPath
    )

    if ($null -eq $ProbeState.processScanProcess) {
        Start-DesignerProcessEnumeration -ProbeState $ProbeState -LogPath $LogPath
    }
    $now = [DateTime]::UtcNow
    $probePhase = if ($ProbeState.infoBaseReleaseDatabasePath) { "infobase-release-check" } else { "owned-process-enumeration" }
    Publish-DesignerCompletionProbeStatus `
        -ProbeState $ProbeState `
        -Phase $probePhase `
        -StartedAtUtc ([DateTime]$ProbeState.processScanStartedAtUtc) `
        -LastCompletedAtUtc $ProbeState.processProbeLastCompletedAtUtc
    $ProbeState.processScanProcess.Refresh()
    if (-not $ProbeState.processScanProcess.HasExited) {
        $ageSeconds = [int][Math]::Floor(($now - [DateTime]$ProbeState.processScanStartedAtUtc).TotalSeconds)
        if ($ageSeconds -ge [int]$ProbeState.subProbeTimeoutSeconds) {
            $termination = Stop-DesignerProcessEnumeration -ProbeState $ProbeState
            throw "DESIGNER_COMPLETION_PROBE_TIMEOUT phase=$probePhase timeoutSeconds=$($ProbeState.subProbeTimeoutSeconds) terminationConfirmed=$($termination.confirmed) terminationError='$($termination.error)'"
        }
        return [pscustomobject]@{ status = "pending"; processes = @() }
    }

    $ProbeState.processScanProcess.WaitForExit()
    $exitCode = [int]$ProbeState.processScanProcess.ExitCode
    $outputPath = [string]$ProbeState.processScanOutputPath
    $payload = $null
    try {
        if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            throw "Bounded Designer process enumeration did not create its result."
        }
        $payload = Get-Content -LiteralPath $outputPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } finally {
        if (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $outputPath -Force -ErrorAction SilentlyContinue
        }
        $ProbeState.processScanProcess = $null
        $ProbeState.processScanOutputPath = ""
        $ProbeState.processScanStartedAtUtc = $null
    }
    if ($exitCode -ne 0 -or $null -eq $payload -or [string]$payload.status -ne "completed") {
        $errorText = if ($null -ne $payload) { [string]$payload.error } else { "unknown worker failure" }
        throw "Designer process enumeration failed: $errorText"
    }
    $ProbeState.processProbeLastCompletedAtUtc = [DateTime]::UtcNow
    return [pscustomobject]@{
        status = "completed"
        processes = @($payload.processes)
        infoBaseReleaseChecked = [bool](Get-StateValue -State $payload -Name "infoBaseReleaseChecked" -Default $false)
        infoBaseReleased = [bool](Get-StateValue -State $payload -Name "infoBaseReleased" -Default $false)
    }
}

function Get-DesignerInvocationProcessState {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [string]$LogPath
    )

    $observedAtUtc = [DateTime]::UtcNow
    if ($null -ne $ProbeState.lastProcessState -and $observedAtUtc -lt [DateTime]$ProbeState.nextProcessCheckAtUtc) {
        return $ProbeState.lastProcessState
    }

    try {
        $enumeration = Receive-DesignerProcessEnumeration -ProbeState $ProbeState -LogPath $LogPath
        if ($enumeration.status -ne "completed") {
            $state = [pscustomobject]@{
                observationStatus = 'pending'
                querySucceeded = $false
                active = $true
                processIds = @()
                cpuSampleAvailable = $false
                cpuTime100ns = [int64]0
                workingSetSampleAvailable = $false
                workingSetMb = 0
                infoBaseReleaseChecked = $false
                infoBaseReleased = $false
                detail = "owned process enumeration is pending"
            }
            $ProbeState.lastProcessState = $state
            $ProbeState.nextProcessCheckAtUtc = $observedAtUtc.AddMilliseconds(100)
            return $state
        }
        $designerProcesses = @($enumeration.processes)
        $workerFiltered = $designerProcesses.Count -eq 0 -or
            @($designerProcesses | Where-Object { $_.PSObject.Properties.Name -contains "OwnedByInvocation" -and [bool]$_.OwnedByInvocation }).Count -eq $designerProcesses.Count
        if ($workerFiltered) {
            # A complete empty worker result still requires captured tracked identities.
            $null = @(Get-DesignerOwnedProcessInventory -Inventory @() -Identities $ProbeState.trackedProcessIdentities -TrackedProcessIds @($ProbeState.trackedProcessIds) -LogPath $(if ($LogPath) { [IO.Path]::GetFullPath($LogPath) } else { '' }) -InvocationStartedAtUtc ([datetime]$ProbeState.invocationStartedAtUtc) -Scopes @($ProbeState.ownedProcessScopes))
            $validated = @($designerProcesses | ForEach-Object {
                $identity = Get-DesignerProcessIdentity -ProcessInfo $_
                $id = [int]$_.ProcessId
                if ($ProbeState.trackedProcessIdentities.ContainsKey($id)) {
                    $expected = $ProbeState.trackedProcessIdentities[$id]
                    if ($identity.name -cne $expected.name -or $identity.startTimeUtc -cne $expected.startTimeUtc) {
                        # The owned worker may independently prove a new native invocation
                        # with this recycled PID. Its matched scope must be ours exactly.
                        $scopeMatched = $false
                        foreach ($matched in @(if ($_.PSObject.Properties['matchedScopes']) { $_.matchedScopes })) {
                            $matchedJson = [string]($matched | ConvertTo-Json -Depth 10 -Compress)
                            foreach ($scope in @($ProbeState.ownedProcessScopes)) {
                                if ($matchedJson -ceq [string]($scope | ConvertTo-Json -Depth 10 -Compress)) { $scopeMatched = $true; break }
                            }
                            if ($scopeMatched) { break }
                        }
                        if (-not $scopeMatched) { return }
                    } else {
                        $priorExit = [string](Get-StateValue -State $expected -Name 'exitTimeUtc' -Default '')
                        if ($priorExit) { $identity | Add-Member NoteProperty exitTimeUtc $priorExit }
                    }
                }
                $ProbeState.trackedProcessIdentities[$id] = $identity
                $ProbeState.trackedProcessIds.Add($id) | Out-Null
                $_
            })
            $activeProcesses = $validated
        } else {
            $activeProcesses = @(Get-DesignerOwnedProcessInventory -Inventory $designerProcesses -Identities $ProbeState.trackedProcessIdentities -TrackedProcessIds @($ProbeState.trackedProcessIds) -LogPath $(if ($LogPath) { [IO.Path]::GetFullPath($LogPath) } else { '' }) -InvocationStartedAtUtc ([datetime]$ProbeState.invocationStartedAtUtc) -Scopes @($ProbeState.ownedProcessScopes))
            foreach ($candidate in $activeProcesses) { $ProbeState.trackedProcessIds.Add([int]$candidate.ProcessId) | Out-Null }
        }
        $activeProcessIds = @($activeProcesses | ForEach-Object { [int]$_.ProcessId } | Sort-Object)
        [int64]$cpuTime100ns = 0
        [int64]$workingSetBytes = 0
        $cpuSampleAvailable = $false
        $workingSetSampleAvailable = $false
        foreach ($activeProcess in $activeProcesses) {
            foreach ($cpuProperty in @("KernelModeTime", "UserModeTime")) {
                if ($activeProcess.PSObject.Properties.Name -contains $cpuProperty) {
                    $cpuSampleAvailable = $true
                    $cpuTime100ns += [int64](Get-StateValue -State $activeProcess -Name $cpuProperty -Default 0)
                }
            }
            if ($activeProcess.PSObject.Properties.Name -contains "WorkingSetSize") {
                $workingSetSampleAvailable = $true
                $workingSetBytes += [int64](Get-StateValue -State $activeProcess -Name "WorkingSetSize" -Default 0)
            }
        }
        $state = [pscustomobject]@{
            querySucceeded = $true
            observationStatus = 'completed'
            active = ($activeProcessIds.Count -gt 0)
            processIds = $activeProcessIds
            cpuSampleAvailable = $cpuSampleAvailable
            cpuTime100ns = $cpuTime100ns
            workingSetSampleAvailable = $workingSetSampleAvailable
            workingSetMb = $(if ($workingSetSampleAvailable) { [int][Math]::Ceiling([double]$workingSetBytes / 1MB) } else { 0 })
            infoBaseReleaseChecked = [bool](Get-StateValue -State $enumeration -Name "infoBaseReleaseChecked" -Default $false)
            infoBaseReleased = [bool](Get-StateValue -State $enumeration -Name "infoBaseReleased" -Default $false)
            detail = ""
        }
        $ProbeState.processProbeFailureStartedAtUtc = $null
    } catch {
        if ($_.Exception.Message -match '^DESIGNER_COMPLETION_PROBE_TIMEOUT\b') {
            throw
        }
        if ($null -eq $ProbeState.processProbeFailureStartedAtUtc) {
            $ProbeState.processProbeFailureStartedAtUtc = [DateTime]::UtcNow
        }
        $failureAgeSeconds = [int][Math]::Floor(([DateTime]::UtcNow - [DateTime]$ProbeState.processProbeFailureStartedAtUtc).TotalSeconds)
        if ($failureAgeSeconds -ge [int]$ProbeState.subProbeTimeoutSeconds) {
            throw "DESIGNER_COMPLETION_PROBE_TIMEOUT phase=owned-process-enumeration timeoutSeconds=$($ProbeState.subProbeTimeoutSeconds) detail='$((($_.Exception.Message -replace '[\r\n]+', ' ').Trim()))'"
        }
        $state = [pscustomobject]@{
            querySucceeded = $false
            active = $true
            processIds = @()
            cpuSampleAvailable = $false
            cpuTime100ns = [int64]0
            workingSetSampleAvailable = $false
            workingSetMb = 0
            infoBaseReleaseChecked = $false
            infoBaseReleased = $false
            detail = (($_.Exception.Message -replace '[\r\n]+', ' ').Trim())
        }
    }
    $ProbeState.lastProcessState = $state
    $ProbeState.nextProcessCheckAtUtc = $observedAtUtc.AddSeconds(2)
    return $state
}

function Update-DesignerInvocationLiveness {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [Parameter(Mandatory = $true)][object]$ProcessState,
        [AllowNull()][object]$ProbeContext,
        [string]$LogPath,
        [string]$WaitingDetail
    )

    $observedAtUtc = [DateTime](Get-StateValue -State $ProbeContext -Name "observedAtUtc" -Default ([DateTime]::UtcNow))
    $logState = Get-DesignerFileArtifactState -Path $LogPath -AllowEmpty
    $logSignature = [string](Get-StateValue -State $logState -Name "signature" -Default "")
    [int64]$logLength = [int64](Get-StateValue -State $logState -Name "length" -Default 0)
    $processSignature = (@($ProcessState.processIds) -join ",")
    $cpuSampleAvailable = [bool](Get-StateValue -State $ProcessState -Name "cpuSampleAvailable" -Default $false)
    [int64]$cpuTime100ns = [int64](Get-StateValue -State $ProcessState -Name "cpuTime100ns" -Default 0)
    [int]$cpuDeltaMilliseconds = 0
    [int64]$logGrowthBytes = 0
    $evidence = [System.Collections.Generic.List[string]]::new()

    if ($null -eq $ProbeState.lastObservedAtUtc) {
        $ProbeState.lastEvidenceAtUtc = $observedAtUtc
        $evidence.Add("baseline") | Out-Null
    } else {
        if ($processSignature -ne [string]$ProbeState.lastProcessSignature) {
            $evidence.Add("process-set") | Out-Null
        }
        if ($cpuSampleAvailable -and [bool]$ProbeState.lastCpuSampleAvailable -and
            $cpuTime100ns -gt [int64]$ProbeState.lastCpuTime100ns) {
            $cpuDeltaMilliseconds = [int][Math]::Floor(($cpuTime100ns - [int64]$ProbeState.lastCpuTime100ns) / 10000)
            $evidence.Add("cpu") | Out-Null
        }
        if ($logSignature -ne [string]$ProbeState.lastLogSignature) {
            $logGrowthBytes = $logLength - [int64]$ProbeState.lastLogLength
            $evidence.Add("log") | Out-Null
        }
        if ($evidence.Count -gt 0) {
            $ProbeState.lastEvidenceAtUtc = $observedAtUtc
        }
    }

    if ($null -eq $ProbeState.lastEvidenceAtUtc) {
        $ProbeState.lastEvidenceAtUtc = $observedAtUtc
    }
    $noProgressSeconds = [int][Math]::Max(0, [Math]::Floor(($observedAtUtc - [DateTime]$ProbeState.lastEvidenceAtUtc).TotalSeconds))
    $launcherExited = [bool](Get-StateValue -State $ProbeContext -Name "launcherExited" -Default $false)
    $liveness = if ($noProgressSeconds -ge [int]$ProbeState.stallTimeoutSeconds) {
        "stalled-timeout"
    } elseif ($noProgressSeconds -ge [int]$ProbeState.stallWarningSeconds) {
        "stalled-suspected"
    } elseif ($launcherExited) {
        "running-waiting-release"
    } else {
        "running-active"
    }
    $timeoutRemainingSeconds = [int](Get-StateValue -State $ProbeContext -Name "timeoutRemainingSeconds" -Default 0)
    $stallTimeoutRemainingSeconds = [int][Math]::Max(0, [int]$ProbeState.stallTimeoutSeconds - $noProgressSeconds)
    $workingSetMb = [int](Get-StateValue -State $ProcessState -Name "workingSetMb" -Default 0)

    if (-not $ProbeState.stagePrefix) {
        $ProbeState.stagePrefix = $(if ([string]$script:RunStage -like "config-load.*") { "config-load" } else { "designer" })
    }
    $stageSuffix = if ($liveness -eq "stalled-timeout") {
        "designer-stalled-timeout"
    } elseif ($liveness -eq "stalled-suspected") {
        "designer-stalled-suspected"
    } elseif ($launcherExited) {
        "designer-wait"
    } else {
        "designer-running"
    }
    $stage = if ($ProbeState.stagePrefix -eq "config-load") { "config-load.$stageSuffix" } else { $stageSuffix }
    $ownedProcessText = if (@($ProcessState.processIds).Count -gt 0) { @($ProcessState.processIds) -join "," } else { "none" }
    $detail = "liveness=$liveness; noProgress=${noProgressSeconds}s; stallTimeoutRemaining=${stallTimeoutRemainingSeconds}s; ownedPids=$ownedProcessText; cpuDelta=${cpuDeltaMilliseconds}ms; workingSet=${workingSetMb}MB; logGrowth=${logGrowthBytes}B; timeoutRemaining=${timeoutRemainingSeconds}s; $WaitingDetail"

    $script:RunLiveness = $liveness
    $script:RunNoProgressSeconds = $noProgressSeconds
    $script:RunStallTimeoutRemainingSeconds = $stallTimeoutRemainingSeconds
    $script:RunTimeoutRemainingSeconds = $timeoutRemainingSeconds
    $script:RunOwnedProcessIds = @($ProcessState.processIds)
    $script:RunCpuDeltaMilliseconds = $cpuDeltaMilliseconds
    $script:RunWorkingSetMb = $workingSetMb
    $script:RunLogGrowthBytes = $logGrowthBytes

    $publishDue = $ProbeState.lastPublishedAtUtc -eq [DateTime]::MinValue -or
        ($observedAtUtc - [DateTime]$ProbeState.lastPublishedAtUtc).TotalSeconds -ge 10 -or
        $liveness -ne [string]$ProbeState.lastPublishedLiveness -or
        [string]$script:RunStage -ne $stage
    if ($publishDue) {
        $ProbeState.lastPublishedAtUtc = $observedAtUtc
        $ProbeState.lastPublishedLiveness = $liveness
        Set-RunStage -Stage $stage -Detail $detail
    }

    $ProbeState.lastObservedAtUtc = $observedAtUtc
    $ProbeState.lastProcessSignature = $processSignature
    $ProbeState.lastCpuTime100ns = $cpuTime100ns
    $ProbeState.lastCpuSampleAvailable = $cpuSampleAvailable
    $ProbeState.lastLogSignature = $logSignature
    $ProbeState.lastLogLength = $logLength
    $observation = [pscustomobject]@{
        liveness = $liveness
        noProgressSeconds = $noProgressSeconds
        stallTimeoutRemainingSeconds = $stallTimeoutRemainingSeconds
        timeoutRemainingSeconds = $timeoutRemainingSeconds
        processIds = @($ProcessState.processIds)
        cpuDeltaMilliseconds = $cpuDeltaMilliseconds
        workingSetMb = $workingSetMb
        logGrowthBytes = $logGrowthBytes
        evidence = @($evidence)
        stage = $stage
        detail = $detail
    }
    $ProbeState.lastObservation = $observation
    return $observation
}

function Get-DesignerInfoBaseHolderSummary {
    # Diagnostic only: names live 1C processes of the exact file base and marks
    # a registered on-demand backend. It never stops or admits anything.
    param([string]$InfoBaseKind, [string]$InfoBasePath)

    try {
        $ondemand = @{}
        if (Get-Command Get-ItlOnDemandRuntimeInstances -CommandType Function -ErrorAction SilentlyContinue) {
            foreach ($item in @(Get-ItlOnDemandRuntimeInstances)) {
                if (-not (Test-ItlOnDemandInfoBaseMatch -First ([string]$item.infoBasePath) -Second $InfoBasePath)) { continue }
                foreach ($field in @("pid", "testClientPid")) {
                    $holderPid = ConvertTo-IntOrDefault -Value (Get-StateValue -State $item -Name $field -Default 0) -Default 0
                    if ($holderPid -gt 0) { $ondemand[$holderPid] = "ondemand-$([string]$item.family) instance=$([string]$item.instanceId)" }
                }
            }
        }
        $holders = @(Get-OneCInfoBaseSessionProcesses -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath | ForEach-Object {
            $text = "pid=$($_.pid) role=$($_.role)"
            if ($ondemand.ContainsKey([int]$_.pid)) { $text += " owner=$($ondemand[[int]$_.pid])" }
            $text
        })
        if ($holders.Count -eq 0) { return "none identified by command line" }
        return ($holders -join " | ")
    } catch {
        return "holder inspection failed: $(([string]$_.Exception.Message) -replace '[\r\n]+', ' ')"
    }
}

function Test-DesignerInvocationReleased {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [AllowNull()][object]$ProbeContext,
        [string]$LogPath,
        [string]$InfoBaseKind,
        [string]$InfoBasePath,
        [string]$OperationKind,
        [bool]$RequireInfoBaseRelease = $true
    )

    if ($null -eq $ProbeContext) {
        return $false
    }

    # A failed launch must release its own processes, not an unrelated holder
    # of the same file base. Success keeps the operation's release contract.
    if ($ProbeContext.launcherExited -and (
        [int](Get-StateValue -State $ProbeContext -Name 'launcherExitCode' -Default 0) -ne 0 -or
        (Get-DesignerLogTerminalState -LogPath $LogPath -SuccessPattern '').state -eq 'failure'
    )) {
        $RequireInfoBaseRelease = $false
    }

    Set-DesignerInvocationLauncherIdentity -ProbeState $ProbeState -ProbeContext $ProbeContext
    $ProbeState.infoBaseReleaseDatabasePath = if ($RequireInfoBaseRelease -and $InfoBaseKind -eq "file" -and $ProbeState.processesReleaseConfirmed) {
        Join-Path (Resolve-InfoBasePath $InfoBasePath) "1Cv8.1CD"
    } else {
        ""
    }
    $previousObservation = $ProbeState.lastProcessState
    $processState = Get-DesignerInvocationProcessState -ProbeState $ProbeState -LogPath $LogPath
    $freshObservation = -not [object]::ReferenceEquals($previousObservation, $processState)
    if ((Get-StateValue -State $processState -Name "observationStatus" -Default "") -eq "pending") {
        # Retain the first empty observation while a bounded scan is in flight,
        # but require a fresh completed scan before confirming process release.
        $ProbeState.processesReleaseConfirmed = $false
    } elseif (-not $processState.querySucceeded -or $processState.active) {
        $ProbeState.processesReleasedSinceUtc = $null
        $ProbeState.processesReleaseConfirmed = $false
    } elseif (-not $ProbeState.processesReleaseConfirmed) {
        if ($null -eq $ProbeState.processesReleasedSinceUtc) {
            $ProbeState.processesReleasedSinceUtc = [DateTime]::UtcNow
        } elseif ($freshObservation -and ([DateTime]::UtcNow - [DateTime]$ProbeState.processesReleasedSinceUtc).TotalSeconds -ge 1) {
            $ProbeState.processesReleaseConfirmed = $true
        }
    }
    $infoBaseRelease = if (-not $RequireInfoBaseRelease -or $InfoBaseKind -ne "file") {
        [pscustomobject]@{ status = "completed"; released = $true }
    } elseif (-not $processState.querySucceeded -or $processState.active -or -not $ProbeState.processesReleaseConfirmed) {
        # An infobase cannot be fully released while its owned process is still
        # present. Avoid a redundant exclusive file-open that can block inside
        # Windows filesystem filters; perform it only after process release is
        # independently confirmed.
        [pscustomobject]@{ status = "deferred"; released = $false }
    } elseif ([bool](Get-StateValue -State $processState -Name "infoBaseReleaseChecked" -Default $false)) {
        [pscustomobject]@{
            status = "completed"
            released = [bool](Get-StateValue -State $processState -Name "infoBaseReleased" -Default $false)
        }
    } else {
        [pscustomobject]@{ status = "pending"; released = $false }
    }
    $infoBaseReleased = $infoBaseRelease.status -eq "completed" -and [bool]$infoBaseRelease.released
    $releaseProbeCompletedAtUtc = [DateTime]::UtcNow
    Publish-DesignerCompletionProbeStatus `
        -ProbeState $ProbeState `
        -Phase "invocation-release-confirmation" `
        -StartedAtUtc $releaseProbeCompletedAtUtc `
        -LastCompletedAtUtc $releaseProbeCompletedAtUtc
    $elapsed = ConvertTo-IntOrDefault -Value (Get-StateValue -State $ProbeContext -Name "postExitElapsedSeconds" -Default 0) -Default 0
    $launcherExited = [bool](Get-StateValue -State $ProbeContext -Name "launcherExited" -Default $false)
    $waitingDetail = if (-not $launcherExited) {
        "Designer launcher is active"
    } elseif (-not $processState.querySucceeded) {
        "cannot enumerate owned 1C processes: $($processState.detail)"
    } elseif ($processState.active) {
        "owned 1C process IDs are still active: $(@($processState.processIds) -join ', ')"
    } elseif (-not $ProbeState.processesReleaseConfirmed) {
        "confirming that no delayed owned 1C process appears"
    } elseif ($infoBaseRelease.status -eq "pending") {
        "checking whether the file infobase is released"
    } elseif (-not $infoBaseReleased) {
        "the file infobase is still locked"
    } else {
        ""
    }

    $livenessObservation = Update-DesignerInvocationLiveness `
        -ProbeState $ProbeState `
        -ProcessState $processState `
        -ProbeContext $ProbeContext `
        -LogPath $LogPath `
        -WaitingDetail $waitingDetail

    if ($livenessObservation.liveness -eq "stalled-timeout" -and -not [bool]$ProbeState.stallTimeoutExceeded) {
        $ProbeState.stallTimeoutExceeded = $true
        $ProbeState.stallTimeoutExceededAtUtc = [DateTime]::UtcNow
        $ProbeState.stallCleanup = Stop-DesignerInvocationOwnedProcesses -ProbeState $ProbeState -LogPath $LogPath
    } elseif ([bool]$ProbeState.stallTimeoutExceeded -and $null -ne $ProbeState.stallCleanup -and
        -not [bool]$ProbeState.stallCleanup.attempted -and $processState.querySucceeded) {
        # The first cleanup met a pending scan; repeat it on a completed one.
        $ProbeState.stallCleanup = Stop-DesignerInvocationOwnedProcesses -ProbeState $ProbeState -LogPath $LogPath
    }

    # After the stall timeout only a short confirmation window remains. Waiting
    # for the operation timeout cannot change an unrelated holder of the base.
    if ([bool]$ProbeState.stallTimeoutExceeded -and $waitingDetail) {
        $infoBaseHeld = $launcherExited -and $processState.querySucceeded -and -not $processState.active -and
            [bool]$ProbeState.processesReleaseConfirmed -and $infoBaseRelease.status -eq "completed" -and -not $infoBaseReleased
        $windowElapsed = ([DateTime]::UtcNow - [DateTime]$ProbeState.stallTimeoutExceededAtUtc).TotalSeconds -ge [int]$ProbeState.stallConfirmationSeconds
        if ($infoBaseHeld -or $windowElapsed) {
            $ProbeState.stallTermination = [pscustomobject]@{
                reason = $(if ($infoBaseHeld) { "infobase-held" } else { "release-unconfirmed" })
                waitingDetail = $waitingDetail
                holders = $(if ($infoBaseHeld) { Get-DesignerInfoBaseHolderSummary -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath } else { "" })
            }
            throw "DESIGNER_STALL_TERMINATED"
        }
    }

    if (-not $launcherExited) {
        return $false
    }

    if ($waitingDetail) {
        if ($elapsed -eq 0 -or ($elapsed % 10 -eq 0 -and $elapsed -ne $ProbeState.lastDiagnosticSecond)) {
            $ProbeState.lastDiagnosticSecond = $elapsed
            Write-Host "Designer PID $($ProbeContext.processId) launcher exited; $OperationKind is not released yet (${elapsed}s): $waitingDetail."
        }
        return $false
    }

    return $true
}

function Stop-DesignerInvocationOwnedProcesses {
    param(
        [Parameter(Mandatory = $true)][object]$ProbeState,
        [string]$LogPath,
        [switch]$UseTrackedOnly
    )

    $state = if ($UseTrackedOnly) {
        [pscustomobject]@{
            querySucceeded = $true
            processIds = @($ProbeState.trackedProcessIds | Sort-Object)
            detail = ""
        }
    } else {
        Get-DesignerInvocationProcessState -ProbeState $ProbeState -LogPath $LogPath
    }
    if (-not $state.querySucceeded) {
        return [pscustomobject]@{
            attempted = $false
            confirmed = $false
            processIds = @()
            error = "Could not enumerate owned Designer processes: $($state.detail)"
        }
    }

    $errors = [System.Collections.Generic.List[string]]::new()
    $stopped = [System.Collections.Generic.List[int]]::new()
    $confirmed = $true
    foreach ($processId in @($state.processIds)) {
        $ownedProcess = $null
        try {
            $ownedProcess = Get-Process -Id ([int]$processId) -ErrorAction SilentlyContinue
            if ($null -eq $ownedProcess) { continue }
            if (-not $ProbeState.trackedProcessIdentities.ContainsKey([int]$processId)) { throw 'DESIGNER_PROCESS_IDENTITY_UNAVAILABLE: cleanup requires a captured identity.' }
            # Hold the OS process object before checking birth; never kill a freshly resolved PID.
            $null = $ownedProcess.Handle
            $actual = Get-DesignerProcessIdentity -ProcessInfo $ownedProcess
            $expected = $ProbeState.trackedProcessIdentities[[int]$processId]
            if ($actual.name -cne $expected.name -or $actual.startTimeUtc -cne $expected.startTimeUtc) { continue }
            $stopped.Add([int]$processId) | Out-Null
            $termination = Stop-NativeProcessForSafety -Process $ownedProcess -UseOpenedProcess
            if (-not [bool]$termination.confirmed) { $confirmed = $false }
            if ($termination.error) { $errors.Add("PID ${processId}: $($termination.error)") | Out-Null }
        } catch {
            $confirmed = $false
            $errors.Add("PID ${processId}: $($_.Exception.Message)") | Out-Null
        } finally {
            if ($ownedProcess -is [Diagnostics.Process]) { $ownedProcess.Dispose() }
        }
    }
    return [pscustomobject]@{ attempted=($stopped.Count -gt 0); confirmed=$confirmed; processIds=@($stopped); error=($errors -join ' ') }
}

function Stop-NativeProcessForSafety {
    param([Parameter(Mandatory = $true)][object]$Process, [switch]$UseOpenedProcess)

    $errors = New-Object System.Collections.Generic.List[string]
    $confirmed = $false
    try {
        if ($Process.HasExited) {
            return [pscustomobject]@{ confirmed = $true; error = "" }
        }
    } catch {
        $errors.Add($_.Exception.Message)
    }

    try {
        if ($UseOpenedProcess) { $Process.Kill() }
        else { Stop-Process -Id $Process.Id -Force -ErrorAction Stop }
    } catch {
        $errors.Add($_.Exception.Message)
        try {
            if (-not $Process.HasExited) {
                $Process.Kill()
            }
        } catch {
            $errors.Add($_.Exception.Message)
        }
    }

    try {
        $confirmed = [bool]$Process.WaitForExit(10000)
    } catch {
        $errors.Add($_.Exception.Message)
        try { $confirmed = [bool]$Process.HasExited } catch { $confirmed = $false }
    }
    if (-not $confirmed -and $errors.Count -eq 0) {
        $errors.Add("Process PID $($Process.Id) did not exit within 10 seconds after forced termination.")
    }

    return [pscustomobject]@{
        confirmed = $confirmed
        error = ($errors -join " ")
    }
}

function New-NativeWaitRunStatusMonitor {
    param([string[]]$LogPaths = @(), [ValidateRange(1, 60)][int]$HeartbeatSeconds = 10)

    $lengths = @{}
    foreach ($path in @($LogPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)) {
        $lengths[[string]$path] = [int64]-1
    }
    return [pscustomobject]@{
        heartbeatSeconds = $HeartbeatSeconds
        lastPublishedAtUtc = [DateTime]::MinValue
        lastEvidenceAtUtc = [DateTime]::UtcNow
        lastCpuTicks = [int64]0
        lastCpuSampleAvailable = $false
        lastLogLengths = $lengths
    }
}

function Publish-NativeWaitRunStatus {
    param(
        [Parameter(Mandatory = $true)][object]$Process,
        [Parameter(Mandatory = $true)][object]$Monitor,
        [Parameter(Mandatory = $true)][DateTime]$StartedAtUtc,
        [Parameter(Mandatory = $true)][DateTime]$DeadlineUtc
    )

    if ([string]::IsNullOrWhiteSpace($RunStatusPath)) { return }
    $now = [DateTime]::UtcNow
    if ($Monitor.lastPublishedAtUtc -ne [DateTime]::MinValue -and
        ($now - [DateTime]$Monitor.lastPublishedAtUtc).TotalSeconds -lt [int]$Monitor.heartbeatSeconds) { return }

    # A richer operation-specific monitor (Designer/Vanessa) owns its own stall
    # budget and evidence. The generic native heartbeat must refresh the helper
    # status without overwriting that diagnosis.
    if ([int]$script:RunStallTimeoutRemainingSeconds -gt 0 -or
        [string]$script:RunLiveness -in @('stalled-suspected','stalled-timeout','probe-running','waiting-desktop-consent')) {
        $Monitor.lastPublishedAtUtc = $now
        Write-RunStatus -Status 'running'
        return
    }

    $cpuTicks = [int64]0
    $cpuSampleAvailable = $false
    $workingSetMb = 0
    try {
        $Process.Refresh()
        if (-not [bool]$Process.HasExited) {
            $cpuTicks = [int64]$Process.TotalProcessorTime.Ticks
            $workingSetMb = [int][Math]::Ceiling([double]$Process.WorkingSet64 / 1MB)
            $cpuSampleAvailable = $true
        }
    } catch {}

    $cpuDeltaMilliseconds = 0
    $progressObserved = $false
    if ($cpuSampleAvailable -and [bool]$Monitor.lastCpuSampleAvailable -and $cpuTicks -gt [int64]$Monitor.lastCpuTicks) {
        $cpuDeltaMilliseconds = [int][Math]::Floor(($cpuTicks - [int64]$Monitor.lastCpuTicks) / [TimeSpan]::TicksPerMillisecond)
        $progressObserved = $true
    }

    $logGrowthBytes = [int64]0
    foreach ($path in @($Monitor.lastLogLengths.Keys)) {
        $length = [int64]-1
        try {
            if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
                $length = [int64](Get-Item -LiteralPath $path -Force -ErrorAction Stop).Length
            }
        } catch { $length = [int64]-1 }
        $previous = [int64]$Monitor.lastLogLengths[$path]
        if ($previous -ge 0 -and $length -ge 0 -and $length -ne $previous) {
            $logGrowthBytes += ($length - $previous)
            $progressObserved = $true
        }
        $Monitor.lastLogLengths[$path] = $length
    }

    if ($progressObserved) { $Monitor.lastEvidenceAtUtc = $now }
    $noProgressSeconds = [int][Math]::Max(0, [Math]::Floor(($now - [DateTime]$Monitor.lastEvidenceAtUtc).TotalSeconds))
    $timeoutRemainingSeconds = if ($DeadlineUtc -eq [DateTime]::MaxValue) { 0 } else {
        [int][Math]::Max(0, [Math]::Ceiling(($DeadlineUtc - $now).TotalSeconds))
    }
    $script:RunLiveness = $(if ($progressObserved) { 'running-active' } else { 'running-waiting' })
    $script:RunNoProgressSeconds = $noProgressSeconds
    $script:RunStallTimeoutRemainingSeconds = 0
    $script:RunTimeoutRemainingSeconds = $timeoutRemainingSeconds
    $script:RunOwnedProcessIds = @([int]$Process.Id)
    $script:RunCpuDeltaMilliseconds = $cpuDeltaMilliseconds
    $script:RunWorkingSetMb = $workingSetMb
    $script:RunLogGrowthBytes = $logGrowthBytes
    $Monitor.lastPublishedAtUtc = $now
    $Monitor.lastCpuTicks = $cpuTicks
    $Monitor.lastCpuSampleAvailable = $cpuSampleAvailable
    Write-RunStatus -Status 'running'
}

function Complete-NativeRedirectedOutput {
    param([string[]]$Paths, [ValidateRange(1,10)][int]$TimeoutSeconds=10)
    # A timed process wait does not finish Start-Process asynchronous file output.
    # Return only after its writers release both captures; keep this owner wait bounded.
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $released=$true
        foreach($path in $Paths) {
            try {
                $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
                $stream.Dispose()
            } catch [IO.IOException] {
                if(($_.Exception.HResult -band 0xffff) -notin @(32,33)){throw}
                $released=$false
            }
        }
        if($released){return}
        [Threading.Thread]::Sleep(25)
    } while($clock.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw "NATIVE_PROCESS_OUTPUT_NOT_RELEASED: retain captures $($Paths -join ', '); diagnose the owned writer and repeat the original operation. No output proof was accepted."
}

function Invoke-NativeProcessAndWaitResult {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [switch]$OneCCreateInfoBaseSyntax,
        [switch]$HideOneCMainFrame,
        [int]$TimeoutSeconds = 0,
        [scriptblock]$OnTimeout = $null,
        [scriptblock]$CompletionProbe = $null,
        [ValidateRange(0, 300)][int]$CompletionGraceSeconds = 10,
        [ValidateRange(0, 86400)][int]$PostExitProbeSeconds = 0,
        [ValidateRange(0, 300)][int]$FailurePostExitProbeSeconds = 0,
        [switch]$RequirePostExitProbeOnFailure,
        [ValidateRange(0, 1048576)][int]$MaxWorkingSetMb = 0,
        [string]$StdoutPath = '',
        [string]$StderrPath = '',
        [scriptblock]$DeadlinePauseProbe = $null
    )

    if ([bool]$StdoutPath -ne [bool]$StderrPath) { throw 'NATIVE_PROCESS_OUTPUT_PATH_PAIR_REQUIRED' }
    if ($StdoutPath) {
        $StdoutPath = [IO.Path]::GetFullPath($StdoutPath)
        $StderrPath = [IO.Path]::GetFullPath($StderrPath)
        if ([string]::Equals($StdoutPath, $StderrPath, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'NATIVE_PROCESS_OUTPUT_PATHS_COLLIDE'
        }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($StdoutPath))
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($StderrPath))
    }

    # Compile/verify before launching 1C, so a cold helper cache cannot leave
    # the client's early main window visible for the whole build duration.
    $mainFrameWatchExecutable = ''
    if ($HideOneCMainFrame) {
        try { $mainFrameWatchExecutable = Get-ItlWindowHelperExecutable }
        catch { Write-Host "[WARN] ITL_WINDOW_HELPER_UNAVAILABLE: Enterprise main window may become visible. $($_.Exception.Message)" }
    }
    $script:LastNativeProcessStarted = $false
    Add-OneCNativeInvocationScope -FilePath $FilePath -Arguments $Arguments
    $argumentLine = if ($OneCCreateInfoBaseSyntax) {
        Join-OneCCreateInfoBaseCommandLineArguments -Arguments $Arguments
    } else {
        Join-NativeCommandLineArguments -Arguments $Arguments
    }
    $nativeOperationRecord = Get-StateValue -State $script:OneCSessionLaunchContext -Name 'nativeOperationRecord' -Default $null
    $nativeOperationScopes = @(if ($null -ne $nativeOperationRecord -and $nativeOperationRecord.PSObject.Properties['ownedProcessScopes']) { $nativeOperationRecord.ownedProcessScopes })
    $createNativeRecord = if ($OneCCreateInfoBaseSyntax) { $nativeOperationRecord } else { $null }
    $nativeStartNotBeforeUtc = [DateTime]::UtcNow.ToString('o')
    $process = Invoke-OneCSessionProcessStart -StartProcess {
        $startParameters = @{
            FilePath = $FilePath
            ArgumentList = $argumentLine
            WorkingDirectory = $script:ProjectRoot
            WindowStyle = 'Hidden'
            PassThru = $true
        }
        if ($StdoutPath) {
            $startParameters.RedirectStandardOutput = $StdoutPath
            $startParameters.RedirectStandardError = $StderrPath
        }
        Start-Process @startParameters
    }

    if ($null -eq $process) {
        throw "Failed to start process: $FilePath"
    }

    # Windows PowerShell Start-Process can lose the exit status after the child
    # exits unless its native handle is retained before monitoring begins.
    # In that case [int]$process.ExitCode would silently turn null into success.
    $null = $process.Handle

    if ($mainFrameWatchExecutable) {
        try {
            if (-not $process.HasExited) {
                $watch = Start-ItlOneCMainFrameWatch -Process $process -Executable $mainFrameWatchExecutable
                # Releasing our handle does not stop the watcher. It validates
                # PID + creation time and exits with this exact client, including
                # timeout/cancellation, without a group or an input lease.
                $watch.Dispose()
            }
        } catch {
            if (-not $process.HasExited) {
                Write-Host "[WARN] ITL_WINDOW_HELPER_UNAVAILABLE: Enterprise PID $($process.Id) main window may become visible. $($_.Exception.Message)"
            }
        }
    }

    $nativeProcessStartedAtUtc = ''
    try { $nativeProcessStartedAtUtc = $process.StartTime.ToUniversalTime().ToString('o') } catch { }
    Set-DesignerNativeLaunchIdentity -Record $nativeOperationRecord -Process $process -FilePath $FilePath
    $script:LastNativeProcessStarted = $true
    $script:LastProcessId = $process.Id
    $script:LastProcessTimedOut = $false
    $script:LastProcessMemoryLimitExceeded = $false
    $script:LastProcessPeakWorkingSetMb = 0
    $script:LastProcessWorkingSetLimitMb = $MaxWorkingSetMb
    try {
        Publish-Agent1cLifecycleOperationProcessEvidence
    } catch {
        Stop-NativeProcessForSafety -Process $process | Out-Null
        throw
    }
    $completedByProbe = $false
    $launcherExited = $false
    $launcherExitCode = $null
    $launcherExitedAtUtc = $null
    $effectivePostExitSeconds = $PostExitProbeSeconds
    $postExitProbeTimedOut = $false
    $completionProbeFailed = $false
    $completionProbeErrorType = ""
    $completionProbeErrorMessage = ""
    $memoryMonitorFailed = $false
    $memoryMonitorError = ""
    $terminationConfirmed = $true
    $terminationError = ""
    $monitorStartedAtUtc = [DateTime]::UtcNow
    $deadline = if ($TimeoutSeconds -gt 0) { $monitorStartedAtUtc.AddSeconds($TimeoutSeconds) } else { [DateTime]::MaxValue }
    $originalDeadline = $deadline
    $pausedMs = 0L
    $heartbeatLogs = @()
    if ($script:LastLogPath) { $heartbeatLogs += [string]$script:LastLogPath }
    $runStatusMonitor = New-NativeWaitRunStatusMonitor -LogPaths $heartbeatLogs
    if ($TimeoutSeconds -gt 0 -or $MaxWorkingSetMb -gt 0 -or $null -ne $CompletionProbe) {
        $postExitProbeDeadlineUtc = $null
        $probeObservedAt = $null
        $finished = $false
        while (-not $finished) {
            $observedAt = [DateTime]::UtcNow
            $pause = $null
            if ($null -ne $DeadlinePauseProbe -and $TimeoutSeconds -gt 0) {
                $pause = & $DeadlinePauseProbe $observedAt
                if ($null -ne $pause) { $pausedMs = [Math]::Max($pausedMs, [long]$pause.elapsedMs) }
                $deadline = $originalDeadline.AddMilliseconds($pausedMs)
            }
            if ($observedAt -ge $deadline) { break }
            try {
                $launcherExited = [bool]$process.HasExited
                if ($launcherExited -and $null -eq $launcherExitCode) {
                    $process.Refresh()
                    $launcherExitCode = [int]$process.ExitCode
                    $launcherExitedAtUtc = [DateTime]::UtcNow
                    if ($PostExitProbeSeconds -gt 0) {
                        if ($launcherExitCode -ne 0 -and $FailurePostExitProbeSeconds -gt 0) {
                            $effectivePostExitSeconds = [Math]::Min($effectivePostExitSeconds, $FailurePostExitProbeSeconds)
                        }
                        $postExitProbeDeadlineUtc = $launcherExitedAtUtc.AddSeconds($effectivePostExitSeconds)
                    }
                }
            } catch {
                $launcherExited = $false
            }

            if ($MaxWorkingSetMb -gt 0 -and -not $launcherExited) {
                $workingSetMb = 0
                $sampleError = $null
                try {
                    $process.Refresh()
                    $workingSetMb = [int][Math]::Ceiling([double]$process.WorkingSet64 / 1MB)
                } catch {
                    $sampleError = $_
                }

                if ($null -ne $sampleError) {
                    $exitedAfterSampleError = $false
                    try { $exitedAfterSampleError = [bool]$process.HasExited } catch { $exitedAfterSampleError = $false }
                    if ($exitedAfterSampleError) {
                        $finished = $true
                        break
                    }

                    $memoryMonitorFailed = $true
                    $memoryMonitorError = $sampleError.Exception.Message
                    $termination = Stop-NativeProcessForSafety -Process $process
                    $terminationConfirmed = [bool]$termination.confirmed
                    $terminationError = [string]$termination.error
                    $finished = $true
                    break
                }

                if ($workingSetMb -gt $script:LastProcessPeakWorkingSetMb) {
                    $script:LastProcessPeakWorkingSetMb = $workingSetMb
                }
                if ($workingSetMb -gt $MaxWorkingSetMb) {
                    $script:LastProcessMemoryLimitExceeded = $true
                    Write-Warning "Process PID $($process.Id) exceeded memory limit: ${workingSetMb} MB > ${MaxWorkingSetMb} MB. Stopping it to protect the workstation."
                    $termination = Stop-NativeProcessForSafety -Process $process
                    $terminationConfirmed = [bool]$termination.confirmed
                    $terminationError = [string]$termination.error
                    $finished = $true
                    break
                }
            }

            if ($null -ne $CompletionProbe) {
                $probeComplete = $false
                try {
                    $probeObservedAtUtc = [DateTime]::UtcNow
                    $probeContext = [pscustomobject]@{
                        launcherExited = $launcherExited
                        launcherExitCode = $launcherExitCode
                        processId = $process.Id
                        processStartTimeUtc = $nativeProcessStartedAtUtc
                        nativeOperationScopes = $nativeOperationScopes
                        invocationStartedAtUtc = $nativeStartNotBeforeUtc
                        processName = [IO.Path]::GetFileName($FilePath)
                        processExitTimeUtc = $(if ($launcherExited) { try { $process.ExitTime.ToUniversalTime().ToString('o') } catch { '' } } else { '' })
                        observedAtUtc = $probeObservedAtUtc
                        elapsedSeconds = [int][Math]::Floor(($probeObservedAtUtc - $monitorStartedAtUtc).TotalSeconds)
                        timeoutSeconds = $TimeoutSeconds
                        pausedMs = $pausedMs
                        pauseRemainingMs = $(if ($null -ne $pause) { [long]$pause.remainingMs } else { 0L })
                        pauseRequestId = $(if ($null -ne $pause) { [string]$pause.requestId } else { '' })
                        timeoutRemainingSeconds = $(if ($TimeoutSeconds -gt 0) {
                            [int][Math]::Max(0, [Math]::Ceiling(($deadline - $probeObservedAtUtc).TotalSeconds))
                        } else {
                            0
                        })
                        launcherExitedAtUtc = $launcherExitedAtUtc
                        postExitProbeDeadlineUtc = $postExitProbeDeadlineUtc
                        postExitElapsedSeconds = $(
                            if ($null -ne $launcherExitedAtUtc) {
                                [int][Math]::Floor(([DateTime]::UtcNow - [DateTime]$launcherExitedAtUtc).TotalSeconds)
                            } else {
                                0
                            }
                        )
                    }
                    $probeComplete = [bool](& $CompletionProbe $probeContext)
                } catch {
                    $completionProbeFailed = $true
                    $completionProbeErrorType = $_.Exception.GetType().FullName
                    $completionProbeErrorMessage = (($_.Exception.Message -replace '[\r\n]+', ' ').Trim())
                    if ($null -ne $OnTimeout) {
                        try {
                            & $OnTimeout
                        } catch {
                            $cleanupError = (($_.Exception.Message -replace '[\r\n]+', ' ').Trim())
                            if ($cleanupError) {
                                $completionProbeErrorMessage = ($completionProbeErrorMessage + " Cleanup failed: " + $cleanupError).Trim()
                            }
                        }
                    }
                    $termination = Stop-NativeProcessForSafety -Process $process
                    $terminationConfirmed = [bool]$termination.confirmed
                    $terminationError = [string]$termination.error
                    $finished = $true
                    break
                }
                if ($probeComplete) {
                    if ($null -eq $probeObservedAt) {
                        $probeObservedAt = [DateTime]::UtcNow
                    }
                    if (([DateTime]::UtcNow - $probeObservedAt).TotalSeconds -ge $CompletionGraceSeconds) {
                        $completedByProbe = $true
                        if (-not $launcherExited) {
                            Write-Host "Process result artifacts are complete; stopping lingering process PID $($process.Id)."
                        }
                        try {
                            if (-not $process.HasExited) {
                                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                            }
                        } catch {
                        }
                        try {
                            $process.WaitForExit(10000) | Out-Null
                        } catch {
                        }
                        $finished = $true
                        break
                    }
                } else {
                    $probeObservedAt = $null
                }
                if ($launcherExited -and $null -ne $launcherExitCode) {
                    $postExitProbeExpired = $PostExitProbeSeconds -le 0 -or
                        $null -eq $postExitProbeDeadlineUtc -or
                        [DateTime]::UtcNow -ge [DateTime]$postExitProbeDeadlineUtc
                    if (($launcherExitCode -ne 0 -and -not $RequirePostExitProbeOnFailure) -or $postExitProbeExpired) {
                        if (($launcherExitCode -eq 0 -or $RequirePostExitProbeOnFailure) -and $postExitProbeExpired -and -not $completedByProbe) {
                            $postExitProbeTimedOut = $true
                        }
                        $finished = $true
                        break
                    }
                }
            } elseif ($launcherExited) {
                $finished = $true
                break
            }

            Publish-NativeWaitRunStatus -Process $process -Monitor $runStatusMonitor -StartedAtUtc $monitorStartedAtUtc -DeadlineUtc $deadline
            if (-not $launcherExited) {
                $process.WaitForExit(250) | Out-Null
            } else {
                [System.Threading.Thread]::Sleep(250)
            }
        }
        if (-not $finished -and $launcherExited -and $null -ne $launcherExitCode) {
            $finished = $true
        }
        if (-not $finished -and $TimeoutSeconds -gt 0) {
            $script:LastProcessTimedOut = $true
            if ($null -ne $OnTimeout) {
                & $OnTimeout
            }
            try {
                if (-not $process.HasExited) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                }
            } catch {
            }
            try {
                $process.WaitForExit(10000) | Out-Null
            } catch {
            }
        }
    } else {
        while (-not $process.HasExited) {
            Publish-NativeWaitRunStatus -Process $process -Monitor $runStatusMonitor -StartedAtUtc $monitorStartedAtUtc -DeadlineUtc $deadline
            $process.WaitForExit(250) | Out-Null
        }
    }

    try {
        $process.Refresh()
        $launcherExited = [bool]$process.HasExited
        if ($launcherExited) {
            $launcherExitCode = [int]$process.ExitCode
        }
    } catch {}
    if($launcherExited -and $StdoutPath){Complete-NativeRedirectedOutput -Paths @($StdoutPath,$StderrPath)}
    $nativeResult = [pscustomobject]@{
        processId = $process.Id
        exitCode = $(
            if ($script:LastProcessMemoryLimitExceeded) { -2 }
            elseif ($memoryMonitorFailed) { -3 }
            elseif ($script:LastProcessTimedOut) { -1 }
            elseif ($completedByProbe -and $RequirePostExitProbeOnFailure -and $null -ne $launcherExitCode -and $launcherExitCode -ne 0) { $launcherExitCode }
            elseif ($completedByProbe) { 0 }
            elseif ($null -ne $launcherExitCode) { $launcherExitCode }
            else { $process.ExitCode }
        )
        timedOut = $script:LastProcessTimedOut
        memoryLimitExceeded = [bool]$script:LastProcessMemoryLimitExceeded
        memoryMonitorFailed = $memoryMonitorFailed
        memoryMonitorError = $memoryMonitorError
        peakWorkingSetMb = [int]$script:LastProcessPeakWorkingSetMb
        workingSetLimitMb = $MaxWorkingSetMb
        terminationConfirmed = $terminationConfirmed
        terminationError = $terminationError
        completedByProbe = $completedByProbe
        completionProbeFailed = $completionProbeFailed
        completionProbeErrorType = $completionProbeErrorType
        completionProbeErrorMessage = $completionProbeErrorMessage
        postExitProbeTimedOut = $postExitProbeTimedOut
        postExitProbeSeconds = $effectivePostExitSeconds
        launcherExited = $launcherExited
        launcherExitCode = $launcherExitCode
    }
    if ($OneCCreateInfoBaseSyntax) {
        # CREATEINFOBASE may detach its launcher just like Designer. A native
        # exit/file alone cannot release ownership or authorize RestoreIB.
        if ($completedByProbe -and $null -ne $launcherExitCode -and $launcherExitCode -ne 0) {
            $nativeResult.exitCode = $launcherExitCode
        }
        $releaseSeconds = if ($PostExitProbeSeconds -gt 0) { $PostExitProbeSeconds } else { Get-CompletionPostExitTimeoutSeconds }
        $released = Confirm-OneCCreateInfoBaseProcessRelease -Record $createNativeRecord -ProcessId $process.Id `
            -LauncherExited $launcherExited -TimeoutSeconds $releaseSeconds `
            -ProcessStartTimeUtc $nativeProcessStartedAtUtc -InvocationStartedAtUtc $nativeStartNotBeforeUtc `
            -ProcessExitTimeUtc $(try { $process.ExitTime.ToUniversalTime().ToString('o') } catch { '' })
        $nativeResult | Add-Member NoteProperty ownedProcessesReleased $released
        if (-not $released) {
            if ($nativeResult.exitCode -eq 0) { $nativeResult.exitCode = -4 }
            $nativeResult.terminationConfirmed = $false
            $nativeResult.terminationError = 'CREATEINFOBASE_OWNED_PROCESS_RELEASE_UNCONFIRMED'
        }
    }
    return $nativeResult
}

function Confirm-OneCCreateInfoBaseProcessRelease {
    param([AllowNull()][object]$Record, [int]$ProcessId, [bool]$LauncherExited,
        [ValidateRange(1, 86400)][int]$TimeoutSeconds, [string]$ProcessStartTimeUtc,
        [string]$InvocationStartedAtUtc, [string]$ProcessExitTimeUtc)
    $released = $false
    $probe = $null
    try {
        if (-not $LauncherExited -or $ProcessId -le 0) { return $false }
        $probe = New-DesignerInvocationProbeState -LauncherProcessId 0
        $context = [pscustomobject]@{processId=$ProcessId;launcherExited=$LauncherExited
            processStartTimeUtc=$ProcessStartTimeUtc; invocationStartedAtUtc=$InvocationStartedAtUtc; processExitTimeUtc=$ProcessExitTimeUtc
            nativeOperationScopes=@(if ($null -ne $Record -and $Record.PSObject.Properties['ownedProcessScopes']) { $Record.ownedProcessScopes })}
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            if (Test-OneCNativeInvocationReleased -ProbeState $probe -ProbeContext $context -LogPath '') { $released = $true; break }
            Start-Sleep -Milliseconds 100
        } while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    } finally {
        if ($null -ne $probe -and $null -ne $probe.processScanProcess) {
            $released = [bool](Stop-DesignerProcessEnumeration -ProbeState $probe).confirmed -and $released
        }
        Confirm-OneCNativeOperationRelease -Record $Record -LauncherExited $LauncherExited `
            -OwnedProcessesReleased $released -Evidence 'create-infobase-owned-process-release'
    }
    return $released
}

function Invoke-NativeProcessAndWait {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )

    $result = Invoke-NativeProcessAndWaitResult -FilePath $FilePath -Arguments $Arguments
    return $result.exitCode
}

function Invoke-VisibleNativeProcessAndWait {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )

    Add-OneCNativeInvocationScope -FilePath $FilePath -Arguments $Arguments
    $nativeOperationRecord = Get-StateValue -State $script:OneCSessionLaunchContext -Name 'nativeOperationRecord' -Default $null
    $argumentLine = Join-NativeCommandLineArguments -Arguments $Arguments
    $process = Invoke-OneCSessionProcessStart -StartProcess {
        Start-Process `
            -FilePath $FilePath `
            -ArgumentList $argumentLine `
            -WorkingDirectory $script:ProjectRoot `
            -PassThru
    }

    if ($null -eq $process) {
        throw "Failed to start process: $FilePath"
    }

    Set-DesignerNativeLaunchIdentity -Record $nativeOperationRecord -Process $process -FilePath $FilePath

    $script:LastProcessId = $process.Id
    $script:LastProcessTimedOut = $false
    $script:LastProcessMemoryLimitExceeded = $false
    $script:LastProcessPeakWorkingSetMb = 0
    $script:LastProcessWorkingSetLimitMb = 0
    try {
        Publish-Agent1cLifecycleOperationProcessEvidence
    } catch {
        Stop-NativeProcessForSafety -Process $process | Out-Null
        throw
    }
    $process.WaitForExit()
    $process.Refresh()
    return $process.ExitCode
}

function Start-NativeProcessBackground {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [switch]$Visible
    )

    Add-OneCNativeInvocationScope -FilePath $FilePath -Arguments $Arguments
    $nativeOperationRecord = Get-StateValue -State $script:OneCSessionLaunchContext -Name 'nativeOperationRecord' -Default $null
    $argumentLine = Join-NativeCommandLineArguments -Arguments $Arguments
    $startParameters = @{
        FilePath = $FilePath
        ArgumentList = $argumentLine
        WorkingDirectory = $script:ProjectRoot
        PassThru = $true
    }
    if (-not $Visible) {
        $startParameters["WindowStyle"] = "Hidden"
    }
    $process = Invoke-OneCSessionProcessStart -StartProcess {
        Start-Process @startParameters
    }

    if ($null -eq $process) {
        throw "Failed to start process: $FilePath"
    }

    Set-DesignerNativeLaunchIdentity -Record $nativeOperationRecord -Process $process -FilePath $FilePath

    return $process
}

function Read-DesignerBatchStrictUtf8Text {
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = ([Text.UTF8Encoding]::new($false, $true)).GetString([IO.File]::ReadAllBytes($Path))
    return $text.TrimStart([char]0xFEFF)
}

function Get-DesignerBatchCheckVerdict {
    param(
        [Parameter(Mandatory = $true)][int]$ExitCode,
        [Parameter(Mandatory = $true)][string]$ResultPath,
        [Parameter(Mandatory = $true)][string]$LogPath
    )

    $resultCode = $null
    $reasons = [System.Collections.Generic.List[string]]::new()
    if ($ExitCode -ne 0) { $reasons.Add("process exit=$ExitCode") }
    if (-not (Test-Path -LiteralPath $ResultPath -PathType Leaf)) {
        $reasons.Add('/DumpResult was not written')
    } else {
        try {
            $rawResult = (Read-DesignerBatchStrictUtf8Text -Path $ResultPath).Trim()
            if ($rawResult -notmatch '^-?[0-9]+$') { throw 'expected one numeric result' }
            $resultCode = [int]::Parse($rawResult, [Globalization.CultureInfo]::InvariantCulture)
            if ($resultCode -ne 0) { $reasons.Add("/DumpResult=$resultCode") }
        } catch { $reasons.Add("/DumpResult is invalid: $($_.Exception.Message)") }
    }

    $diagnostics = [System.Collections.Generic.List[string]]::new()
    $parsedDiagnostics = $null
    $diagnosticSummary = $null
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        $reasons.Add('/Out log was not written')
    } else {
        try {
            $parsedDiagnostics = Get-ItlPlatformStructuralDiagnostics -LogPath $LogPath
            $diagnosticSummary = Get-ItlPlatformDiagnosticSummary -Diagnostics $parsedDiagnostics
            foreach ($finding in @($parsedDiagnostics.knownDiagnostics) + @($parsedDiagnostics.compilerDiagnostics)) {
                for ($occurrence=0; $occurrence -lt $finding.count; $occurrence++) { $diagnostics.Add($finding.line) }
            }
            foreach ($finding in $parsedDiagnostics.unresolvedDiagnostics) { $diagnostics.Add($finding.line) }
            if ($diagnostics.Count -gt 0) {
                $reasons.Add("/Out has $($diagnostics.Count) diagnostic occurrence(s): structural=$($diagnosticSummary.structuralOccurrences), unique=$($diagnosticSummary.structuralUnique), compiler=$($diagnosticSummary.compilerOccurrences), unknown=$($diagnosticSummary.unknownLines)")
            }
        } catch { $reasons.Add("/Out cannot be decoded: $($_.Exception.Message)") }
    }
    return [pscustomobject]@{
        passed = ($reasons.Count -eq 0)
        exitCode = $ExitCode
        resultCode = $resultCode
        resultPath = $ResultPath
        logPath = $LogPath
        diagnostics = @($diagnostics.ToArray())
        parsedDiagnostics = $parsedDiagnostics
        diagnosticSummary = $diagnosticSummary
        diagnosticsEvidence = $null
        reasons = @($reasons.ToArray())
    }
}

function Get-DesignerLicenseRetryPolicy {
    # Bounded: at most two minutes of pauses for one Designer command.
    return [pscustomobject]@{ maxRetries = 8; delaySeconds = 15 }
}

function Test-DesignerLicenseRefusal {
    # 1C refuses a license before it opens the infobase: the failed invocation
    # released its processes and its /Out log holds only the platform message.
    # Bursts of Designer launches meet such refusals with no other 1C running.
    param([AllowNull()][object]$ErrorRecord)
    $exception = if ($ErrorRecord -is [Management.Automation.ErrorRecord]) { $ErrorRecord.Exception } else { $ErrorRecord }
    if ($null -eq $exception -or $null -eq $exception.Data -or -not $exception.Data.Contains('ItlDesignerBatchResult')) { return $false }
    $batch = $exception.Data['ItlDesignerBatchResult']
    if ([int]$batch.exitCode -eq 0 -or -not [bool]$batch.ownedProcessesReleased) { return $false }
    $logPath = [string]$batch.logPath
    if (-not $logPath -or -not (Test-Path -LiteralPath $logPath -PathType Leaf -ErrorAction SilentlyContinue)) { return $false }
    try { $text = [IO.File]::ReadAllText($logPath, [Text.UTF8Encoding]::new($false)) } catch { return $false }
    $lines = @(($text.TrimStart([char]0xFEFF) -split '\r?\n') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -eq 0) { return $false }
    $russian = -join ([char[]](1053, 1077, 32, 1085, 1072, 1081, 1076, 1077, 1085, 1072, 32, 1083, 1080, 1094, 1077, 1085, 1079, 1080, 1103))
    foreach ($line in $lines) {
        if ($line -ceq 'Не обнаружено свободной лицензии!') { continue }
        if (-not ($line.StartsWith($russian, [StringComparison]::Ordinal) -or $line.StartsWith('License not found', [StringComparison]::OrdinalIgnoreCase))) { return $false }
    }
    return $true
}

function Test-DesignerReadOnlyBatchCheck {
    # A standalone batch check reads the configuration and reports through
    # /DumpResult. Like a standalone CF/CFE export, its own Designer must
    # finish, but an unrelated Enterprise/ROCTUP session of the same file base
    # may stay open. Combined or unknown commands keep the release requirement.
    param([AllowEmptyCollection()][string[]]$DesignerArgs)

    $values = @($DesignerArgs)
    if ($values.Count -eq 0 -or [string]$values[0] -cnotin @('/CheckCanApplyConfigurationExtensions', '/CheckModules', '/CheckConfig')) {
        return $false
    }
    for ($index = 1; $index -lt $values.Count; $index++) {
        $value = [string]$values[$index]
        if ($value -ceq '/DumpResult') {
            if (($index + 1) -ge $values.Count -or [string]::IsNullOrWhiteSpace([string]$values[$index + 1])) { return $false }
            $index++
        } elseif ($value.StartsWith('/', [StringComparison]::Ordinal)) {
            return $false
        }
    }
    return $true
}

function Invoke-Designer {
    param(
        [string]$InfoBasePath,
        [string]$InfoBaseKind,
        [string[]]$DesignerArgs,
        [string]$User = (Get-EnvValue -Name "IB_USER"),
        [string]$Password = (Get-EnvValue -Name "IB_PASSWORD"),
        [AllowNull()][object]$NativeEffectContract = $null,
        [object]$RestorationDuty = $null
    )

    # Only a license refusal repeats the same command: it never reached the
    # infobase. Every other failure, and the last refusal, propagate unchanged.
    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $policy = Get-DesignerLicenseRetryPolicy
    for ($retry = 0; ; $retry++) {
        try {
            return Invoke-DesignerAttempt -InfoBasePath $InfoBasePath -InfoBaseKind $InfoBaseKind -DesignerArgs $DesignerArgs `
                -User $User -Password $Password -NativeEffectContract $NativeEffectContract -RestorationDuty $RestorationDuty
        } catch {
            if ($retry -ge [int]$policy.maxRetries -or -not (Test-DesignerLicenseRefusal -ErrorRecord $_)) { throw }
            Write-Host "1C refused its license before the Designer opened the infobase; the same command repeats in $($policy.delaySeconds) s (retry $($retry + 1) of $($policy.maxRetries)). Log: $($_.Exception.Data['ItlDesignerBatchResult'].logPath)"
            Start-Sleep -Seconds ([int]$policy.delaySeconds)
        }
    }
    } finally { if ($itlSampleClock) { Add-ItlDesignerCheckSample -Arguments $DesignerArgs -Timer $itlSampleClock } }
}

function Invoke-DesignerAttempt {
    param(
        [string]$InfoBasePath,
        [string]$InfoBaseKind,
        [string[]]$DesignerArgs,
        [string]$User,
        [string]$Password,
        [AllowNull()][object]$NativeEffectContract = $null,
        [object]$RestorationDuty = $null
    )

    if ($null -ne $RestorationDuty) {
        Assert-OneCDatabaseRestoreRequest -Duty $RestorationDuty -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath -DesignerArgs $DesignerArgs
    }
    Assert-ItlDirectBaseDesignerOperation -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath -DesignerArgs $DesignerArgs
    $platformPath = Get-PlatformPath
    if (-not (Test-Path -LiteralPath $platformPath)) {
        throw "1cv8.exe was not found: $platformPath"
    }

    Assert-InfoBaseAvailable -Kind $InfoBaseKind -Path $InfoBasePath -SettingName "infobase path"

    $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
    New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
    $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-" -Extension ".log"
    $script:LastLogPath = $logPath

    $ibArgs = New-InfobaseArgs -Kind $InfoBaseKind -Path $InfoBasePath -User $User -Password $Password
    $updateDbIndex = [Array]::IndexOf($DesignerArgs, "/UpdateDBCfg")
    $args = @("DESIGNER") + $ibArgs + @("/DisableStartupMessages", "/DisableStartupDialogs", "/Out", $logPath) + $DesignerArgs
    if ($updateDbIndex -ge 0) {
        $args += @(Get-OneCScheduledJobArguments -InfoBaseKind $InfoBaseKind -CallerArguments $DesignerArgs)
    }

    Write-Host "1C command: $(Format-SafeCommandLine -Command $platformPath -Arguments $args)"
    Write-Host "1C log: $logPath"

    $operationKind = "process"
    $operationTarget = ""
    $completionProbe = $null
    $completionTimeoutSeconds = 0
    $completionGraceSeconds = 0
    $artifactProbeState = $null
    $invocationProbeState = $null
    $repositoryUpdateIndex = [Array]::IndexOf($DesignerArgs, "/ConfigurationRepositoryUpdateCfg")
    $dumpIndex = [Array]::IndexOf($DesignerArgs, "/DumpConfigToFiles")
    $selectedDump = $dumpIndex -ge 0 -and $DesignerArgs -contains "-listFile" -and
        $DesignerArgs -notcontains "-update" -and $DesignerArgs -notcontains "-updateConfigDumpInfo"
    $dumpCfgIndex = [Array]::IndexOf($DesignerArgs, "/DumpCfg")
    $dumpIbIndex = [Array]::IndexOf($DesignerArgs, "/DumpIB")
    $externalProcessorIndex = [Array]::IndexOf($DesignerArgs, "/LoadExternalDataProcessorOrReportFromFiles")
    if ($repositoryUpdateIndex -ge 0) {
        $operationKind = $(if ($updateDbIndex -ge 0) { "repository-update-with-db-update" } else { "repository-update" })
        $completionTimeoutSeconds = Get-DesignerOperationTimeoutSeconds
        $stabilitySeconds = Get-DesignerDumpStabilitySeconds
        $initialLogState = Get-DesignerFileArtifactState -Path $logPath
        $initialSignature = [string]$initialLogState.signature
        $artifactProbeState = New-DesignerArtifactProbeState
        $invocationProbeState = New-DesignerInvocationProbeState -LauncherProcessId 0
        $completionProbe = {
            param($probeContext)
            if (-not $invocationProbeState.trackedProcessIds.Contains([int]$probeContext.processId)) {
                $invocationProbeState.trackedProcessIds.Add([int]$probeContext.processId) | Out-Null
            }
            if (-not (Test-DesignerInvocationReleased `
                -ProbeState $invocationProbeState `
                -ProbeContext $probeContext `
                -LogPath $logPath `
                -InfoBaseKind $InfoBaseKind `
                -InfoBasePath $InfoBasePath `
                -OperationKind $operationKind)) {
                return $false
            }
            # A failed invocation needs release evidence, not a successful artifact.
            if ($probeContext.launcherExited -and [int](Get-StateValue -State $probeContext -Name 'launcherExitCode' -Default 0) -ne 0) { return $true }
            $observedAtUtc = [DateTime]::UtcNow
            if ($observedAtUtc -lt [DateTime]$artifactProbeState.nextCheckAtUtc) {
                return $false
            }
            $logState = Get-DesignerFileArtifactState -Path $logPath
            return (Test-DesignerArtifactStability `
                -ProbeState $artifactProbeState `
                -ArtifactState $logState `
                -InitialSignature $initialSignature `
                -StabilitySeconds $stabilitySeconds `
                -ObservedAtUtc $observedAtUtc)
        }
    } elseif ($dumpIndex -ge 0 -and ($dumpIndex + 1) -lt $DesignerArgs.Count) {
        $operationKind = "dump-config-to-files"
        $operationTarget = [string]$DesignerArgs[$dumpIndex + 1]
        $completionTimeoutSeconds = Get-DesignerOperationTimeoutSeconds
        $subProbeTimeoutSeconds = Get-DesignerCompletionProbeTimeoutSeconds
        if (-not $selectedDump) {
            $scanTimeoutSeconds = Get-DesignerDumpArtifactScanTimeoutSeconds
            $stabilitySeconds = Get-DesignerDumpStabilitySeconds
            $initialDumpState = Invoke-BoundedDesignerDumpArtifactState -Path $operationTarget -TimeoutSeconds $subProbeTimeoutSeconds -ScanTimeoutSeconds $scanTimeoutSeconds
            # An incremental dump may legitimately leave every file unchanged.
            # The owned invocation must still finish before the copied tree counts as complete.
            $initialSignature = if ($DesignerArgs -contains "-update") { "" } else { [string]$initialDumpState.signature }
            $artifactProbeState = New-DesignerArtifactProbeState -SubProbeTimeoutSeconds $subProbeTimeoutSeconds -ScanTimeoutSeconds $scanTimeoutSeconds
        }
        $invocationProbeState = New-DesignerInvocationProbeState -LauncherProcessId 0 -SubProbeTimeoutSeconds $subProbeTimeoutSeconds
        $completionProbe = {
            param($probeContext)
            if (-not $invocationProbeState.trackedProcessIds.Contains([int]$probeContext.processId)) {
                $invocationProbeState.trackedProcessIds.Add([int]$probeContext.processId) | Out-Null
            }
            if (-not (Test-DesignerInvocationReleased `
                -ProbeState $invocationProbeState `
                -ProbeContext $probeContext `
                -LogPath $logPath `
                -InfoBaseKind $InfoBaseKind `
                -InfoBasePath $InfoBasePath `
                -OperationKind $operationKind `
                -RequireInfoBaseRelease:$false)) {
                return $false
            }
            # A failed invocation needs release evidence, not a successful artifact.
            if ($probeContext.launcherExited -and [int](Get-StateValue -State $probeContext -Name 'launcherExitCode' -Default 0) -ne 0) { return $true }
            # A selected dump produces only object files. Its caller verifies
            # the requested files after the owned Designer releases them.
            if ($selectedDump) { return $true }
            $observedAtUtc = [DateTime]::UtcNow
            if ($observedAtUtc -lt [DateTime]$artifactProbeState.nextCheckAtUtc) {
                return $false
            }
            $scan = Receive-DesignerDumpArtifactScan -ProbeState $artifactProbeState -Path $operationTarget -PublishStatus
            if ($scan.status -ne "completed") {
                return $false
            }
            $dumpState = $scan.value
            $stabilityStartedAtUtc = [DateTime]::UtcNow
            $stabilityResult = Test-DesignerArtifactStability `
                -ProbeState $artifactProbeState `
                -ArtifactState $dumpState `
                -InitialSignature $initialSignature `
                -StabilitySeconds $stabilitySeconds `
                -ObservedAtUtc $stabilityStartedAtUtc
            Publish-DesignerCompletionProbeStatus `
                -ProbeState $artifactProbeState `
                -Phase "dump-artifact-stability" `
                -StartedAtUtc $stabilityStartedAtUtc `
                -LastCompletedAtUtc ([DateTime]::UtcNow)
            return $stabilityResult
        }
    } elseif (($dumpCfgIndex -ge 0 -and ($dumpCfgIndex + 1) -lt $DesignerArgs.Count) -or
              ($dumpIbIndex -ge 0 -and ($dumpIbIndex + 1) -lt $DesignerArgs.Count) -or
              ($externalProcessorIndex -ge 0 -and ($externalProcessorIndex + 2) -lt $DesignerArgs.Count)) {
        $operationKind = if ($dumpCfgIndex -ge 0) { "dump-cfg" } elseif ($dumpIbIndex -ge 0) { "dump-ib" } else { "build-external-processor" }
        # A standalone CF/CFE export reads the configuration. Its own Designer
        # must finish, but an unrelated Enterprise/ROCTUP session may stay open.
        # Unknown or combined commands retain the existing release requirement.
        $readOnlyCfgDump = $dumpCfgIndex -eq 0 -and (
            $DesignerArgs.Count -eq 2 -or (
                $DesignerArgs.Count -eq 4 -and $DesignerArgs[2] -eq "-Extension" -and
                -not [string]::IsNullOrWhiteSpace([string]$DesignerArgs[3])
            )
        ) -or ($externalProcessorIndex -eq 0 -and $DesignerArgs.Count -eq 3)
        $targetIndex = if ($dumpCfgIndex -ge 0) { $dumpCfgIndex + 1 } elseif ($dumpIbIndex -ge 0) { $dumpIbIndex + 1 } else { $externalProcessorIndex + 2 }
        $operationTarget = [string]$DesignerArgs[$targetIndex]
        $completionTimeoutSeconds = Get-DesignerOperationTimeoutSeconds
        $stabilitySeconds = Get-DesignerDumpStabilitySeconds
        $initialFileState = Get-DesignerFileArtifactState -Path $operationTarget
        $initialSignature = [string]$initialFileState.signature
        $artifactProbeState = New-DesignerArtifactProbeState
        $invocationProbeState = New-DesignerInvocationProbeState -LauncherProcessId 0
        $completionProbe = {
            param($probeContext)
            if (-not $invocationProbeState.trackedProcessIds.Contains([int]$probeContext.processId)) {
                $invocationProbeState.trackedProcessIds.Add([int]$probeContext.processId) | Out-Null
            }
            if (-not (Test-DesignerInvocationReleased `
                -ProbeState $invocationProbeState `
                -ProbeContext $probeContext `
                -LogPath $logPath `
                -InfoBaseKind $InfoBaseKind `
                -InfoBasePath $InfoBasePath `
                -OperationKind $operationKind `
                -RequireInfoBaseRelease:(-not $readOnlyCfgDump))) {
                return $false
            }
            # A failed invocation needs release evidence, not a successful artifact.
            if ($probeContext.launcherExited -and [int](Get-StateValue -State $probeContext -Name 'launcherExitCode' -Default 0) -ne 0) { return $true }
            $observedAtUtc = [DateTime]::UtcNow
            if ($observedAtUtc -lt [DateTime]$artifactProbeState.nextCheckAtUtc) {
                return $false
            }
            $fileState = Get-DesignerFileArtifactState -Path $operationTarget
            return (Test-DesignerArtifactStability `
                -ProbeState $artifactProbeState `
                -ArtifactState $fileState `
                -InitialSignature $initialSignature `
                -StabilitySeconds $stabilitySeconds `
                -ObservedAtUtc ([DateTime]::UtcNow))
        }
    } else {
        $operationKind = $(if ($updateDbIndex -ge 0) { "configuration-update" } else { "designer-command" })
        $readOnlyBatchCheck = Test-DesignerReadOnlyBatchCheck -DesignerArgs $DesignerArgs
        $completionTimeoutSeconds = Get-DesignerOperationTimeoutSeconds
        $stabilitySeconds = Get-DesignerDumpStabilitySeconds
        $initialLogState = Get-DesignerFileArtifactState -Path $logPath -AllowEmpty
        $initialSignature = [string]$initialLogState.signature
        $artifactProbeState = New-DesignerArtifactProbeState
        $invocationProbeState = New-DesignerInvocationProbeState -LauncherProcessId 0
        $completionProbe = {
            param($probeContext)
            if (-not $invocationProbeState.trackedProcessIds.Contains([int]$probeContext.processId)) {
                $invocationProbeState.trackedProcessIds.Add([int]$probeContext.processId) | Out-Null
            }
            if (-not (Test-DesignerInvocationReleased `
                -ProbeState $invocationProbeState `
                -ProbeContext $probeContext `
                -LogPath $logPath `
                -InfoBaseKind $InfoBaseKind `
                -InfoBasePath $InfoBasePath `
                -OperationKind $operationKind `
                -RequireInfoBaseRelease:(-not $readOnlyBatchCheck))) {
                return $false
            }
            # A failed invocation needs release evidence, not a successful artifact.
            if ($probeContext.launcherExited -and [int](Get-StateValue -State $probeContext -Name 'launcherExitCode' -Default 0) -ne 0) { return $true }
            $observedAtUtc = [DateTime]::UtcNow
            if ($observedAtUtc -lt [DateTime]$artifactProbeState.nextCheckAtUtc) {
                return $false
            }
            $logState = if ($operationKind -eq "configuration-update") {
                Get-DesignerFileArtifactState -Path $logPath -AllowEmpty
            } else {
                Get-DesignerFileArtifactState -Path $logPath
            }
            return (Test-DesignerArtifactStability `
                -ProbeState $artifactProbeState `
                -ArtifactState $logState `
                -InitialSignature $initialSignature `
                -StabilitySeconds $stabilitySeconds `
                -ObservedAtUtc ([DateTime]::UtcNow))
        }
    }

    $maxWorkingSetMb = Get-DesignerMaxWorkingSetMb
    $postExitProbeSeconds = $completionTimeoutSeconds
    $timeoutCleanupState = [pscustomobject]@{
        attempted = $false
        confirmed = $true
        processIds = @()
        error = ""
    }
    $timeoutCleanup = {
        if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.scanProcess) {
            $artifactTermination = Stop-DesignerDumpArtifactScan -ProbeState $artifactProbeState
            if (-not $artifactTermination.confirmed -and $artifactTermination.error) {
                $timeoutCleanupState.error = [string]$artifactTermination.error
            }
        }
        if ($null -eq $invocationProbeState) {
            return
        }
        if ($null -ne $invocationProbeState.processScanProcess) {
            $processProbeTermination = Stop-DesignerProcessEnumeration -ProbeState $invocationProbeState
            if (-not $processProbeTermination.confirmed -and $processProbeTermination.error) {
                $timeoutCleanupState.error = (([string]$timeoutCleanupState.error + " " + [string]$processProbeTermination.error).Trim())
            }
        }
        $cleanup = Stop-DesignerInvocationOwnedProcesses -ProbeState $invocationProbeState -LogPath $logPath -UseTrackedOnly
        $timeoutCleanupState.attempted = [bool]$cleanup.attempted
        $timeoutCleanupState.confirmed = [bool]$cleanup.confirmed
        $timeoutCleanupState.processIds = @($cleanup.processIds)
        if ($cleanup.error) {
            $timeoutCleanupState.error = (([string]$timeoutCleanupState.error + " " + [string]$cleanup.error).Trim())
        }
    }
    $nativeArguments = @($args)
    $result = $null
    $invocationError = $null
    $nativeOperationEvidence = [pscustomobject]@{ record = $null }
    try {
        $result = Invoke-WithOneCSessionAdmissionContext `
            -InfoBaseKind $InfoBaseKind `
            -InfoBasePath $InfoBasePath `
            -RequiredSessions 1 `
            -Purpose $(if ($null -ne $RestorationDuty) { 'designer-restore-snapshot-' + $RestorationDuty.payload.id } else { "designer-$operationKind" }) `
            -NativeEffectContract $NativeEffectContract `
            -ScriptBlock {
                $nativeOperationEvidence.record = Get-StateValue -State $script:OneCSessionLaunchContext -Name 'nativeOperationRecord' -Default $null
                Invoke-NativeProcessAndWaitResult `
                    -FilePath $platformPath `
                    -Arguments $nativeArguments `
                    -TimeoutSeconds $completionTimeoutSeconds `
                    -OnTimeout $timeoutCleanup `
                    -CompletionProbe $completionProbe `
                    -CompletionGraceSeconds $completionGraceSeconds `
                    -PostExitProbeSeconds $postExitProbeSeconds `
                    -FailurePostExitProbeSeconds (Get-CompletionPostExitTimeoutSeconds) `
                    -RequirePostExitProbeOnFailure `
                    -MaxWorkingSetMb $maxWorkingSetMb
            }
    } catch {
        $invocationError = $_
    } finally {
        if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.scanProcess) {
            $artifactTermination = Stop-DesignerDumpArtifactScan -ProbeState $artifactProbeState
            if (-not $artifactTermination.confirmed -and $artifactTermination.error) {
                $timeoutCleanupState.error = (([string]$timeoutCleanupState.error + " " + [string]$artifactTermination.error).Trim())
            }
        }
        if ($null -ne $invocationProbeState -and $null -ne $invocationProbeState.processScanProcess) {
            $processProbeTermination = Stop-DesignerProcessEnumeration -ProbeState $invocationProbeState
            if (-not $processProbeTermination.confirmed -and $processProbeTermination.error) {
                $timeoutCleanupState.error = (([string]$timeoutCleanupState.error + " " + [string]$processProbeTermination.error).Trim())
            }
        }
        $ownedReleaseConfirmed = $null -ne $invocationProbeState -and
            [bool]$invocationProbeState.processesReleaseConfirmed -and -not $timeoutCleanupState.error
        Confirm-OneCNativeOperationRelease -Record $nativeOperationEvidence.record `
            -LauncherExited ([bool](Get-StateValue -State $result -Name 'launcherExited' -Default $false)) `
            -OwnedProcessesReleased $ownedReleaseConfirmed -Evidence 'designer-owned-process-release'
    }
    if ($null -ne $invocationError) {
        Complete-OneCNativeOperationOutcome -Record $nativeOperationEvidence.record -Status failed
        throw $invocationError
    }
    try {
    if ($timeoutCleanupState.error) {
        throw "DESIGNER_COMPLETION_PROBE_CLEANUP_FAILED operation=$operationKind log=$logPath detail='$(([string]$timeoutCleanupState.error) -replace '[\r\n]+', ' ')'"
    }
    if ($result.memoryMonitorFailed) {
        $detail = (([string]$result.memoryMonitorError + " " + [string]$result.terminationError).Trim() -replace '[\r\n]+', ' ')
        throw "DESIGNER_MEMORY_MONITOR_FAILED pid=$($result.processId) limitMb=$maxWorkingSetMb peakWorkingSetMb=$($result.peakWorkingSetMb) terminationConfirmed=$($result.terminationConfirmed) log=$logPath detail='$detail'"
    }
    if ($result.memoryLimitExceeded) {
        $terminationDetail = if ($result.terminationError) { " terminationError='$(([string]$result.terminationError) -replace '[\r\n]+', ' ')'" } else { "" }
        throw "DESIGNER_MEMORY_LIMIT_EXCEEDED pid=$($result.processId) limitMb=$maxWorkingSetMb peakWorkingSetMb=$($result.peakWorkingSetMb) terminationConfirmed=$($result.terminationConfirmed) log=$logPath$terminationDetail"
    }
    $stallTerminated = $null -ne $invocationProbeState -and [bool]$invocationProbeState.stallTimeoutExceeded -and
        $null -ne $invocationProbeState.stallTermination -and
        [string](Get-StateValue -State $result -Name "completionProbeErrorMessage" -Default "") -match '^DESIGNER_STALL_TERMINATED\b'
    if ([bool](Get-StateValue -State $result -Name "completionProbeFailed" -Default $false) -and -not $stallTerminated) {
        $probeErrorType = [string](Get-StateValue -State $result -Name "completionProbeErrorType" -Default "")
        $probeErrorMessage = [string](Get-StateValue -State $result -Name "completionProbeErrorMessage" -Default "")
        $cleanupError = if ($timeoutCleanupState.error) { " cleanupError='$(([string]$timeoutCleanupState.error) -replace '[\r\n]+', ' ')'" } else { "" }
        $terminationError = if ($result.terminationError) { " terminationError='$(([string]$result.terminationError) -replace '[\r\n]+', ' ')'" } else { "" }
        if ($probeErrorMessage -match '^DESIGNER_COMPLETION_PROBE_TIMEOUT\b') {
            throw "DESIGNER_COMPLETION_PROBE_TIMEOUT operation=$operationKind pid=$($result.processId) log=$logPath detail='$probeErrorMessage' ownedCleanupAttempted=$($timeoutCleanupState.attempted) ownedCleanupConfirmed=$($timeoutCleanupState.confirmed) ownedProcessIds=$(@($timeoutCleanupState.processIds) -join ',') terminationConfirmed=$($result.terminationConfirmed)$cleanupError$terminationError"
        }
        throw "DESIGNER_COMPLETION_PROBE_FAILED operation=$operationKind pid=$($result.processId) log=$logPath errorType='$probeErrorType' detail='$probeErrorMessage' ownedCleanupAttempted=$($timeoutCleanupState.attempted) ownedCleanupConfirmed=$($timeoutCleanupState.confirmed) ownedProcessIds=$(@($timeoutCleanupState.processIds) -join ',') terminationConfirmed=$($result.terminationConfirmed)$cleanupError$terminationError"
    }
    if ($null -ne $invocationProbeState -and [bool]$invocationProbeState.stallTimeoutExceeded) {
        $targetDetail = if ($operationTarget) { " target='$operationTarget'" } else { "" }
        $stallCleanup = $invocationProbeState.stallCleanup
        $cleanupError = if ($null -ne $stallCleanup -and $stallCleanup.error) { " cleanupError='$(([string]$stallCleanup.error) -replace '[\r\n]+', ' ')'" } else { "" }
        $cleanupAttempted = $null -ne $stallCleanup -and [bool]$stallCleanup.attempted
        $cleanupConfirmed = $null -ne $stallCleanup -and [bool]$stallCleanup.confirmed
        $cleanupProcessIds = if ($null -ne $stallCleanup) { @($stallCleanup.processIds) -join "," } else { "" }
        $termination = $invocationProbeState.stallTermination
        if ($null -ne $termination -and [string]$termination.reason -eq "infobase-held") {
            throw "DESIGNER_INFOBASE_RELEASE_BLOCKED operation=$operationKind stallTimeoutSeconds=$($invocationProbeState.stallTimeoutSeconds) pid=$($result.processId) log=$logPath$targetDetail ownedProcessesReleased=True holders='$($termination.holders)'. The Designer's own processes exited, but another 1C session keeps the file infobase open. Release that holder (for this project's on-demand ROCTUP session call close_1c_session through the facade), then repeat the original command; no foreign process was stopped."
        }
        $confirmationDetail = if ($null -ne $termination) { " releaseConfirmationSeconds=$($invocationProbeState.stallConfirmationSeconds) waiting='$(([string]$termination.waitingDetail) -replace '[\r\n]+', ' ')'" } else { "" }
        throw "DESIGNER_STALL_TIMEOUT operation=$operationKind stallTimeoutSeconds=$($invocationProbeState.stallTimeoutSeconds) noProgressSeconds=$($script:RunNoProgressSeconds) pid=$($result.processId) log=$logPath$targetDetail ownedCleanupAttempted=$cleanupAttempted ownedCleanupConfirmed=$cleanupConfirmed ownedProcessIds=$cleanupProcessIds$cleanupError$confirmationDetail"
    }
    if ($result.timedOut) {
        $targetDetail = if ($operationTarget) { " target='$operationTarget'" } else { "" }
        $livenessDetail = " liveness=$($script:RunLiveness) noProgressSeconds=$($script:RunNoProgressSeconds) timeoutRemainingSeconds=$($script:RunTimeoutRemainingSeconds)"
        $cleanupError = if ($timeoutCleanupState.error) { " cleanupError='$(([string]$timeoutCleanupState.error) -replace '[\r\n]+', ' ')'" } else { "" }
        throw "DESIGNER_OPERATION_TIMEOUT operation=$operationKind timeoutSeconds=$completionTimeoutSeconds pid=$($result.processId) log=$logPath$targetDetail$livenessDetail ownedCleanupAttempted=$($timeoutCleanupState.attempted) ownedCleanupConfirmed=$($timeoutCleanupState.confirmed) ownedProcessIds=$(@($timeoutCleanupState.processIds) -join ',')$cleanupError"
    }
    if ([bool](Get-StateValue -State $result -Name "postExitProbeTimedOut" -Default $false)) {
        $releaseTimeoutSeconds = Get-StateValue -State $result -Name 'postExitProbeSeconds' -Default $postExitProbeSeconds
        $failedLauncherExitCode = Get-StateValue -State $result -Name 'launcherExitCode' -Default $result.exitCode
        $nativeLogState = Get-DesignerLogTerminalState -LogPath $logPath -SuccessPattern ''
        $nativeDetail = if ($nativeLogState.state -eq 'failure') { " nativeError='$($nativeLogState.detail)'" } else { '' }
        throw "DESIGNER_POST_EXIT_PROBE_TIMEOUT operation=$operationKind timeoutSeconds=$releaseTimeoutSeconds pid=$($result.processId) log=$logPath launcherExitCode=$failedLauncherExitCode$nativeDetail; owned process release is unconfirmed; finish the named owned activity and repeat the original command."
    }
    $stableArtifactRecovered = $false
    if ($result.exitCode -ne 0 -and
        $operationKind -eq "build-external-processor") {
        $recoveredArtifactState = if ($operationKind -eq "dump-config-to-files") {
            if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.confirmedState) {
                $artifactProbeState.confirmedState
            } else {
                Invoke-BoundedDesignerDumpArtifactState -Path $operationTarget -TimeoutSeconds (Get-DesignerCompletionProbeTimeoutSeconds)
            }
        } else {
            if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.confirmedState) {
                $artifactProbeState.confirmedState
            } else {
                Get-DesignerFileArtifactState -Path $operationTarget
            }
        }
        $stableArtifactRecovered = [bool]$recoveredArtifactState.ready
    }
    if ($result.exitCode -ne 0 -and -not $stableArtifactRecovered) {
        $nativeLogState = Get-DesignerLogTerminalState -LogPath $logPath -SuccessPattern ''
        $nativeDetail = if ($nativeLogState.state -eq 'failure') { " Native error: $($nativeLogState.detail)." } else {
            # A refused login has no word that marks an error, only its reason.
            $lastLine = [string]$(if (Test-Path -LiteralPath $logPath -PathType Leaf) { @((Read-Utf8Text -Path $logPath).TrimStart([char]0xFEFF) -split '[\r\n]+' | Where-Object { $_.Trim() }) | Select-Object -Last 1 })
            if ($lastLine) { " 1C reported: $($lastLine.Trim().Substring(0, [Math]::Min(300, $lastLine.Trim().Length)))." } else { '' }
        }
        $nativeFailure = [InvalidOperationException]::new("1C Designer failed with exit code $($result.exitCode).$nativeDetail Log: $logPath")
        # Preserve the failed native verdict. Only the checked-load owner may
        # assess a completed CheckConfig diagnostic result against its baseline.
        $nativeFailure.Data['ItlDesignerBatchResult'] = [pscustomobject]@{
            exitCode = [int]$result.exitCode
            logPath = $logPath
            operation = [string]$DesignerArgs[0]
            infoBaseKind = $InfoBaseKind
            infoBasePath = $InfoBasePath
            ownedProcessesReleased = [bool]$ownedReleaseConfirmed
        }
        throw $nativeFailure
    }

    $operationLogState = Get-DesignerLogTerminalState -LogPath $logPath -SuccessPattern ""
    if ($operationLogState.state -eq "failure") {
        $failureLabel = if ($operationKind -like "repository-update*") { "repository update" } else { $operationKind }
        $nativeFailure = [InvalidOperationException]::new("1C Designer $failureLabel failed: $($operationLogState.detail). Log: $logPath")
        $nativeFailure.Data['ItlDesignerBatchResult'] = [pscustomobject]@{
            exitCode = [int]$result.exitCode; logPath = $logPath; operation = [string]$DesignerArgs[0]
            infoBaseKind = $InfoBaseKind; infoBasePath = $InfoBasePath; ownedProcessesReleased = [bool]$ownedReleaseConfirmed
        }
        throw $nativeFailure
    }

    if ($operationKind -eq "dump-config-to-files" -and -not $selectedDump) {
        $dumpState = if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.confirmedState) {
            $artifactProbeState.confirmedState
        } else {
            Invoke-BoundedDesignerDumpArtifactState -Path $operationTarget -TimeoutSeconds $subProbeTimeoutSeconds -ScanTimeoutSeconds $scanTimeoutSeconds
        }
        if (-not $dumpState.ready) {
            throw "1C Designer dump ended without complete artifacts in '$operationTarget'. Log: $logPath"
        }
    } elseif ($operationKind -in @("dump-cfg", "dump-ib", "build-external-processor")) {
        $fileState = if ($null -ne $artifactProbeState -and $null -ne $artifactProbeState.confirmedState) {
            $artifactProbeState.confirmedState
        } else {
            Get-DesignerFileArtifactState -Path $operationTarget
        }
        if (-not $fileState.ready) {
            throw "1C Designer $operationKind ended without a complete output file '$operationTarget'. Log: $logPath"
        }
    }
    } catch {
        Complete-OneCNativeOperationOutcome -Record $nativeOperationEvidence.record -Status failed
        throw
    }

    Complete-OneCNativeOperationOutcome -Record $nativeOperationEvidence.record -Status succeeded
    if ($null -ne $RestorationDuty) { Set-OneCDatabaseRestoreEvidence -Duty $RestorationDuty -NativeRecord $nativeOperationEvidence.record }
    return $logPath
}

function Invoke-DesignerInteractive {
    param(
        [string]$InfoBasePath,
        [string]$InfoBaseKind,
        [string]$User = (Get-EnvValue -Name "IB_USER"),
        [string]$Password = (Get-EnvValue -Name "IB_PASSWORD")
    )

    $platformPath = Get-PlatformPath
    if (-not (Test-Path -LiteralPath $platformPath)) {
        throw "1cv8.exe was not found: $platformPath"
    }

    Assert-InfoBaseAvailable -Kind $InfoBaseKind -Path $InfoBasePath -SettingName "infobase path"

    $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
    New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
    $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-designer-interactive-" -Extension ".log"
    $script:LastLogPath = $logPath

    $ibArgs = New-InfobaseArgs -Kind $InfoBaseKind -Path $InfoBasePath -User $User -Password $Password
    $args = @("DESIGNER") + $ibArgs + @("/DisableStartupMessages", "/Out", $logPath)

    Write-Host "1C command: $(Format-SafeCommandLine -Command $platformPath -Arguments $args)"
    Write-Host "1C log: $logPath"

    $nativeArguments = @($args)
    $exitCode = Invoke-WithOneCSessionAdmissionContext `
        -InfoBaseKind $InfoBaseKind `
        -InfoBasePath $InfoBasePath `
        -RequiredSessions 1 `
        -Purpose "designer-interactive" `
        -ScriptBlock {
            Invoke-VisibleNativeProcessAndWait -FilePath $platformPath -Arguments $nativeArguments
        }
    if ($exitCode -ne 0) {
        throw "1C Designer failed with exit code $exitCode. Log: $logPath"
    }

    return $logPath
}

function Get-OneCScheduledJobArguments {
    # Any client of a file infobase can run its scheduled jobs, so every client
    # that ITL starts must leave them off: they take locks that tests and
    # infobase updates need. Background jobs started by code still run. A server
    # infobase schedules its jobs in the cluster and ignores this parameter.
    param(
        [Parameter(Mandatory = $true)][string]$InfoBaseKind,
        [AllowEmptyCollection()][AllowNull()][string[]]$CallerArguments = @()
    )

    if ($InfoBaseKind -ne "file" -or @($CallerArguments) -contains "/AllowExecuteScheduledJobs") { return @() }
    return @("/AllowExecuteScheduledJobs", "-Off")
}

function Start-EnterpriseBackground {
    param(
        [string]$InfoBasePath,
        [string]$InfoBaseKind,
        [string[]]$EnterpriseArgs,
        [ValidateSet("Thin", "Thick")]
        [string]$ClientType = "Thin",
        [switch]$UseTestManager,
        [switch]$UseTestClient,
        [int]$TestClientPort = 0,
        [scriptblock]$SessionLimitRecovery = $null,
        [ValidateRange(0, 86400)][double]$SessionWaitTimeoutSeconds = 0,
        [string]$SessionCancelPath = '',
        [long]$SessionDeadlineMonotonicNs = 0,
        [string]$User = (Get-EnvValue -Name "IB_USER"),
        [string]$Password = (Get-EnvValue -Name "IB_PASSWORD"),
        [switch]$HiddenTestClient
    )

    if ($UseTestManager -and $UseTestClient) {
        throw "A background 1C process cannot be both TESTMANAGER and TESTCLIENT."
    }
    $windowMode = Get-OneCWindowMode
    if ($UseTestClient -and $TestClientPort -le 0) {
        throw "TestClientPort must be positive when UseTestClient is set."
    }

    $platformPath = Resolve-EnterpriseClientExecutablePath -ClientType $ClientType

    Assert-InfoBaseAvailable -Kind $InfoBaseKind -Path $InfoBasePath -SettingName "infobase path"

    $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
    New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
    $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-enterprise-mcp-" -Extension ".log"
    $script:LastLogPath = $logPath

    $ibArgs = New-InfobaseArgs -Kind $InfoBaseKind -Path $InfoBasePath -User $User -Password $Password
    $args = @("ENTERPRISE")
    if ($UseTestManager) {
        $args += "/TESTMANAGER"
        if ($TestClientPort -gt 0) {
            $args += @("-TPort", [string]$TestClientPort)
        }
    }
    if ($UseTestClient) {
        $args += @("/TESTCLIENT", "-TPort", [string]$TestClientPort)
    }
    $args += $ibArgs + @("/DisableStartupMessages") + @(Get-OneCScheduledJobArguments -InfoBaseKind $InfoBaseKind -CallerArguments $EnterpriseArgs)
    if (-not $UseTestClient) {
        $args += "/DisableStartupDialogs"
    }
    if ($windowMode -eq 'hidden') {
        $args += "/DisableSplash"
    }
    $args += @("/Out", $logPath) + $EnterpriseArgs

    Write-Host "1C command: $(Format-SafeCommandLine -Command $platformPath -Arguments $args)"
    Write-Host "1C log: $logPath"

    # A visible TestClient is the UI under test: VanessaExt finds it and lists or captures
    # windows only while its main window is visible. A hidden TestClient is served by a
    # ready window helper group, which shows it only for a capture or a user-approved lease.
    # TESTMANAGER and other background sessions stay hidden.
    $visible = $UseTestClient -and -not ($HiddenTestClient -and $windowMode -eq 'hidden')
    $userWindow = if ($windowMode -eq 'hidden') { Get-OneCLaunchUserWindow } else { [int64]0 }
    $process = Start-OneCProcessBackground `
        -Visible:$visible `
        -FilePath $platformPath `
        -Arguments $args `
        -InfoBaseKind $InfoBaseKind `
        -InfoBasePath $InfoBasePath `
        -RequiredSessions 1 `
        -Purpose $(if ($UseTestManager) { "test-manager" } elseif ($UseTestClient) { "test-client" } else { "enterprise-background" }) `
        -SessionLimitRecovery $SessionLimitRecovery `
        -SessionWaitTimeoutSeconds $SessionWaitTimeoutSeconds `
        -SessionCancelPath $SessionCancelPath `
        -SessionDeadlineMonotonicNs $SessionDeadlineMonotonicNs
    return [pscustomobject]@{
        process = $process
        logPath = $logPath
        executablePath = $platformPath
        windowMode = $windowMode
        visible = [bool]$visible
        focusGuard = $(if ($userWindow -ne 0 -and $null -ne $process) { New-OneCLaunchFocusGuard -UserWindow $userWindow -ProcessId ([int]$process.Id) } else { $null })
    }
}

function Test-OneCNativeInvocationReleased {
    param([object]$ProbeState, [object]$ProbeContext, [string]$LogPath)
    Set-DesignerInvocationLauncherIdentity -ProbeState $ProbeState -ProbeContext $ProbeContext
    $previousObservation = $ProbeState.lastProcessState
    $processState = Get-DesignerInvocationProcessState -ProbeState $ProbeState -LogPath $LogPath
    $freshObservation = -not [object]::ReferenceEquals($previousObservation, $processState)
    if ((Get-StateValue -State $processState -Name 'observationStatus' -Default '') -eq 'pending') {
        # An in-flight bounded scan is not an observation of a surviving child.
        # Retain the first empty observation but require a fresh completed scan
        # before confirming release; the cached empty result cannot suffice.
        $ProbeState.processesReleaseConfirmed = $false
        return $false
    }
    if (-not $processState.querySucceeded -or $processState.active) {
        $ProbeState.processesReleasedSinceUtc = $null
        $ProbeState.processesReleaseConfirmed = $false
    } elseif (-not $ProbeState.processesReleaseConfirmed) {
        if ($null -eq $ProbeState.processesReleasedSinceUtc) {
            $ProbeState.processesReleasedSinceUtc = [DateTime]::UtcNow
        } elseif ($freshObservation -and ([DateTime]::UtcNow - [DateTime]$ProbeState.processesReleasedSinceUtc).TotalSeconds -ge 1) {
            $ProbeState.processesReleaseConfirmed = $true
        }
    }
    return ([bool](Get-StateValue -State $ProbeContext -Name 'launcherExited' -Default $false) -and
        [bool]$ProbeState.processesReleaseConfirmed)
}

function Confirm-OneCNativeRunProcessRelease {
    param([Parameter(Mandatory = $true)][object]$Record, [ValidateRange(1, 60)][int]$TimeoutSeconds = 10)
    if (-not $Record.launcherExited -or @($Record.ownedProcessScopes).Count -eq 0) { return $false }
    $probe = New-DesignerInvocationProbeState -LauncherProcessId 0 -OwnedProcessScopes $Record.ownedProcessScopes
    $birth = ''; $exitTime = ''; $name = ''
    # The journal holds the original launched Process object. A late numeric PID
    # lookup can instead open an unrelated process that reused the launcher's ID.
    if ($null -ne $Record.process) {
        try {
            $identity = if ($Record.PSObject.Properties['processIdentity']) { $Record.processIdentity }
                else { Get-DesignerProcessIdentity -ProcessInfo $Record.process }
            $heldIdentity = Get-DesignerProcessIdentity -ProcessInfo ([pscustomobject]@{
                Name=$identity.name; StartTime=$Record.process.StartTime })
            if ([int]$Record.process.Id -eq [int]$Record.processId -and
                $heldIdentity.startTimeUtc -ceq $identity.startTimeUtc) {
                $birth = $identity.startTimeUtc; $name = $identity.name
                $exitTime = $Record.process.ExitTime.ToUniversalTime().ToString('o')
            }
        } catch { }
    }
    $context = [pscustomobject]@{processId=$Record.processId;launcherExited=$true
        processStartTimeUtc=$birth;processName=$name;processExitTimeUtc=$exitTime;invocationStartedAtUtc=$birth
        nativeOperationScopes=@($Record.ownedProcessScopes)}
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $released = $false
    try {
        if (-not $birth) { return $false }
        do {
            if (Test-OneCNativeInvocationReleased -ProbeState $probe -ProbeContext $context -LogPath '') { $released = $true; break }
            Start-Sleep -Milliseconds 100
        } while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    } finally {
        if ($null -ne $probe.processScanProcess) { $released = [bool](Stop-DesignerProcessEnumeration -ProbeState $probe).confirmed -and $released }
        Confirm-OneCNativeOperationRelease -Record $Record -LauncherExited $true -OwnedProcessesReleased $released -Evidence 'native-run-scoped-process-release'
    }
    return $released
}

function Invoke-Enterprise {
    param(
        [string]$InfoBasePath,
        [string]$InfoBaseKind,
        [string[]]$EnterpriseArgs,
        [ValidateSet("Thin", "Thick")]
        [string]$ClientType = "Thin",
        [int]$TestClientPort = 0,
        [int]$VanessaTestPort = 0,
        [int]$TimeoutSeconds = 0,
        [scriptblock]$OnTimeout = $null,
        [scriptblock]$CompletionProbe = $null,
        [scriptblock]$DeadlinePauseProbe = $null,
        [switch]$RequireOwnedProcessRelease,
        [ValidateRange(0, 300)][int]$CompletionGraceSeconds = 10,
        [ValidateRange(0, 64)][int]$ExpectedSessionCount = 0,
        [object[]]$AdditionalSessionAdmissions = @(),
        [scriptblock]$SessionLimitRecovery = $null,
        [ValidateRange(0, 86400)][double]$SessionWaitTimeoutSeconds = 0,
        [string]$SessionCancelPath = '',
        [long]$SessionDeadlineMonotonicNs = 0,
        [string]$User = (Get-EnvValue -Name "IB_USER"),
        [string]$Password = (Get-EnvValue -Name "IB_PASSWORD"),
        [string]$RunParamsPath = '',
        [object[]]$AdditionalRunResources = @(),
        [scriptblock]$OwnedProcessCleanup = $null
    )

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $platformPath = Resolve-EnterpriseClientExecutablePath -ClientType $ClientType

    Assert-InfoBaseAvailable -Kind $InfoBaseKind -Path $InfoBasePath -SettingName "infobase path"

    $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
    New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
    $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-enterprise-" -Extension ".log"
    $script:LastLogPath = $logPath

    $ibArgs = New-InfobaseArgs -Kind $InfoBaseKind -Path $InfoBasePath -User $User -Password $Password
    $args = @("ENTERPRISE") + $ibArgs + @("/DisableStartupMessages", "/DisableStartupDialogs") + @(Get-OneCScheduledJobArguments -InfoBaseKind $InfoBaseKind -CallerArguments $EnterpriseArgs)
    $effectiveTestClientPort = 0
    if ($TestClientPort -gt 0) {
        $effectiveTestClientPort = $TestClientPort
    } elseif ($VanessaTestPort -gt 0) {
        $effectiveTestClientPort = $VanessaTestPort
    }
    $launchFocusGuard = $null
    $hiddenEnterprise = (Get-OneCWindowMode) -eq 'hidden'
    if ($hiddenEnterprise) { $args += '/DisableSplash' }
    if ($effectiveTestClientPort -gt 0) {
        $args += "/TESTMANAGER"
        if ($hiddenEnterprise) {
            $launchFocusGuard = New-OneCLaunchFocusGuard -UserWindow (Get-OneCLaunchUserWindow)
        }
    }
    $args += @("/Out", $logPath) + $EnterpriseArgs

    $runScopes = @()
    if ($RunParamsPath) {
        if ($effectiveTestClientPort -le 0 -or -not (Test-CommandLineContainsVaParamsPath -CommandLine ($EnterpriseArgs -join ' ') -ParamsPath $RunParamsPath)) {
            throw 'ENTERPRISE_NATIVE_RUN_ARGUMENT_MISMATCH'
        }
        $runResources = @([pscustomobject]@{kind=$InfoBaseKind;path=$InfoBasePath}) + @($AdditionalSessionAdmissions | ForEach-Object {
            [pscustomobject]@{kind=$_.infoBaseKind;path=$_.infoBasePath}
        }) + @($AdditionalRunResources)
        $runScopes = @(Get-OneCNativeRunProcessScopes -RunParamsPath $RunParamsPath -Resources $runResources)
    }
    if ($null -ne $OwnedProcessCleanup -and $runScopes.Count -eq 0) { throw 'ENTERPRISE_NATIVE_RUN_SCOPE_REQUIRED' }

    Write-Host "1C command: $(Format-SafeCommandLine -Command $platformPath -Arguments $args)"
    Write-Host "1C log: $logPath"

    $nativeOperationEvidence = [pscustomobject]@{ record = $null }
    $ownedProcessProbe = $null
    $requestedEnterpriseCompletionProbe = $CompletionProbe
    $enterpriseApplicationEvidence = [pscustomobject]@{ since = $null; graceSeconds = $CompletionGraceSeconds }
    $effectiveCompletionProbe = $CompletionProbe
    if ($RequireOwnedProcessRelease) {
        $ownedProcessProbe = New-DesignerInvocationProbeState -LauncherProcessId 0 -OwnedProcessScopes $runScopes
        $effectiveCompletionProbe = {
            param($probeContext)
            $released = Test-OneCNativeInvocationReleased -ProbeState $ownedProcessProbe -ProbeContext $probeContext -LogPath $logPath
            $applicationCompleted = $null -eq $requestedEnterpriseCompletionProbe -or [bool](& $requestedEnterpriseCompletionProbe $probeContext)
            if (-not $applicationCompleted) { $enterpriseApplicationEvidence.since = $null }
            elseif ($null -eq $enterpriseApplicationEvidence.since) { $enterpriseApplicationEvidence.since = [DateTime]::UtcNow }
            $applicationStable = $applicationCompleted -and ($null -eq $requestedEnterpriseCompletionProbe -or
                ([DateTime]::UtcNow - [DateTime]$enterpriseApplicationEvidence.since).TotalSeconds -ge $enterpriseApplicationEvidence.graceSeconds)
            return ($released -and $applicationStable)
        }
    }
    if ($null -ne $launchFocusGuard -and $null -ne $effectiveCompletionProbe) {
        # The hidden TestManager can take the foreground while it starts. The existing
        # monitor loop (about 250 ms) gives it back during the first 60 seconds.
        $focusedCompletionProbe = $effectiveCompletionProbe
        $effectiveCompletionProbe = {
            param($probeContext)
            Invoke-OneCLaunchFocusReturn -Guard $launchFocusGuard -ProcessId ([int]$probeContext.processId) | Out-Null
            try { return (& $focusedCompletionProbe $probeContext) }
            finally { Invoke-OneCLaunchFocusReturn -Guard $launchFocusGuard -ProcessId ([int]$probeContext.processId) | Out-Null }
        }
    }
    $postExitProbeSeconds = if ($null -ne $effectiveCompletionProbe) { Get-CompletionPostExitTimeoutSeconds } else { 0 }
    $nativeCompletionGraceSeconds = if ($RequireOwnedProcessRelease) { 0 } else { $CompletionGraceSeconds }
    $requiredSessions = if ($ExpectedSessionCount -gt 0) {
        $ExpectedSessionCount
    } elseif ($effectiveTestClientPort -gt 0) {
        2
    } else {
        1
    }
    $nativeArguments = @($args)
    $result = $null
    try {
        $result = Invoke-WithOneCSessionAdmissionContext `
            -InfoBaseKind $InfoBaseKind `
            -InfoBasePath $InfoBasePath `
            -RequiredSessions $requiredSessions `
            -ExpectedChildRole $(if ($effectiveTestClientPort -gt 0) { "test-client" } else { "" }) `
            -Purpose $(if ($effectiveTestClientPort -gt 0) { "test-manager-run" } else { "enterprise-run" }) `
            -AdditionalAdmissions $AdditionalSessionAdmissions `
            -SessionLimitRecovery $SessionLimitRecovery `
            -SessionWaitTimeoutSeconds $SessionWaitTimeoutSeconds `
            -SessionCancelPath $SessionCancelPath `
            -SessionDeadlineMonotonicNs $SessionDeadlineMonotonicNs `
            -ScriptBlock {
                $nativeOperationEvidence.record = Get-StateValue -State $script:OneCSessionLaunchContext -Name 'nativeOperationRecord' -Default $null
                if ($runScopes.Count -gt 0) {
                    if ($null -eq $nativeOperationEvidence.record) {
                        $nativeOperationEvidence.record = Add-OneCNativeOperationRecord -Journal (New-OneCNativeOperationJournal) -Admissions $script:OneCSessionLaunchContext.admissions -Purpose 'test-manager-run'
                        $script:OneCSessionLaunchContext.nativeOperationRecord = $nativeOperationEvidence.record
                    }
                    $nativeOperationEvidence.record.ownedProcessScopes = $runScopes
                }
                Invoke-NativeProcessAndWaitResult `
                    -FilePath $platformPath `
                    -Arguments $nativeArguments `
                    -HideOneCMainFrame:($hiddenEnterprise -and $effectiveTestClientPort -le 0) `
                    -TimeoutSeconds $TimeoutSeconds `
                    -OnTimeout $OnTimeout `
                    -CompletionProbe $effectiveCompletionProbe `
                    -DeadlinePauseProbe $DeadlinePauseProbe `
                    -CompletionGraceSeconds $nativeCompletionGraceSeconds `
                    -PostExitProbeSeconds $postExitProbeSeconds `
                    -RequirePostExitProbeOnFailure:$RequireOwnedProcessRelease
            }
        } finally {
        $probeCleanupConfirmed = $true
        if ($null -ne $ownedProcessProbe -and $null -ne $ownedProcessProbe.processScanProcess) {
            $cleanup = Stop-DesignerProcessEnumeration -ProbeState $ownedProcessProbe
            $probeCleanupConfirmed = [bool]$cleanup.confirmed
        }
        $ownedReleaseConfirmed = $null -ne $ownedProcessProbe -and $probeCleanupConfirmed -and
            [bool]$ownedProcessProbe.processesReleaseConfirmed -and $null -eq $OwnedProcessCleanup
        Confirm-OneCNativeOperationRelease -Record $nativeOperationEvidence.record `
            -LauncherExited ([bool](Get-StateValue -State $result -Name 'launcherExited' -Default $false)) `
            -OwnedProcessesReleased $ownedReleaseConfirmed -Evidence 'enterprise-owned-process-release'
        if ($runScopes.Count -gt 0 -and $null -ne $nativeOperationEvidence.record -and $nativeOperationEvidence.record.startAttempted -and $null -ne $OwnedProcessCleanup) {
            # The aggregate database owner still holds the journal here. Cleanup
            # uses the captured run binding, including every TestClient target.
            & $OwnedProcessCleanup $runScopes | Out-Null
            $record = $nativeOperationEvidence.record
            if ($null -ne $record.process) {
                $record.process.Refresh()
                $record.launcherExited = [bool]$record.process.HasExited
            }
            $ownedReleaseConfirmed = Confirm-OneCNativeRunProcessRelease -Record $record
            if (-not $ownedReleaseConfirmed) { throw 'ENTERPRISE_NATIVE_RUN_CLEANUP_UNCONFIRMED' }
        }
        if (-not $probeCleanupConfirmed) {
            Confirm-OneCNativeOperationRelease -Record $nativeOperationEvidence.record -LauncherExited $false -OwnedProcessesReleased $false -Evidence ''
            throw 'ENTERPRISE_OWNED_PROCESS_PROBE_CLEANUP_FAILED'
        }
    }
    if ($RequireOwnedProcessRelease -and [bool](Get-StateValue -State $result -Name 'postExitProbeTimedOut' -Default $false)) {
        throw "ENTERPRISE_OWNED_PROCESS_RELEASE_TIMEOUT pid=$($result.processId) log=$logPath"
    }
    if ([bool](Get-StateValue -State $result -Name "completionProbeFailed" -Default $false)) {
        $probeErrorType = [string](Get-StateValue -State $result -Name "completionProbeErrorType" -Default "")
        $probeErrorMessage = [string](Get-StateValue -State $result -Name "completionProbeErrorMessage" -Default "")
        $terminationError = if ($result.terminationError) { " terminationError='$(([string]$result.terminationError) -replace '[\r\n]+', ' ')'" } else { "" }
        throw "ENTERPRISE_COMPLETION_PROBE_FAILED pid=$($result.processId) log=$logPath errorType='$probeErrorType' detail='$probeErrorMessage' terminationConfirmed=$($result.terminationConfirmed)$terminationError"
    }
    if ($result.timedOut) {
        throw "1C Enterprise timed out after $TimeoutSeconds seconds. PID: $($result.processId). Log: $logPath"
    }
    $enterpriseExitCode = if ($RequireOwnedProcessRelease -and [bool](Get-StateValue -State $result -Name 'launcherExited' -Default $false)) {
        Get-StateValue -State $result -Name 'launcherExitCode' -Default $result.exitCode
    } else { $result.exitCode }
    if ($enterpriseExitCode -ne 0) {
        throw "1C Enterprise failed with exit code $enterpriseExitCode. PID: $($result.processId). Log: $logPath"
    }
    if ($RequireOwnedProcessRelease -and -not $ownedReleaseConfirmed) {
        throw "ENTERPRISE_OWNED_PROCESS_RELEASE_UNCONFIRMED pid=$($result.processId) log=$logPath"
    }

    return $logPath
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'Invoke-Enterprise' -Timer $itlSampleClock } }
}
