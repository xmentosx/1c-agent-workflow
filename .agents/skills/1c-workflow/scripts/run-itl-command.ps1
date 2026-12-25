Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
. (Join-Path $PSScriptRoot "lib\itl-runner-timeout.ps1")

$windowed = $false
$helperArgs = [System.Collections.Generic.List[string]]::new()
$afterSeparator = $false
foreach ($argument in @($args)) {
    $text = [string]$argument
    if (-not $afterSeparator -and $text -eq "-Windowed") {
        $windowed = $true
        continue
    }
    if (-not $afterSeparator -and $text -eq "--") {
        $afterSeparator = $true
        continue
    }
    $helperArgs.Add($text)
}

function Get-ArgumentValue {
    param([string[]]$Arguments, [string]$Name)
    for ($index = 0; $index -lt $Arguments.Count; $index++) {
        if ([string]$Arguments[$index] -ieq $Name) {
            if (($index + 1) -ge $Arguments.Count) { throw "Missing value for $Name." }
            return [string]$Arguments[$index + 1]
        }
    }
    return ""
}

function Limit-Text {
    param([AllowNull()][object]$Value, [int]$Length)
    $text = if ($null -eq $Value) { "" } else { [string]$Value }
    if ($text.Length -le $Length) { return $text }
    return $text.Substring(0, [Math]::Max(0, $Length - 3)) + "..."
}

function Read-JsonFile {
    param([string]$Path)
    # The existence probe itself is denied while a writer replaces the file.
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch { return $null }
}

function Write-JsonFileAtomic {
    param([string]$Path, [object]$Value)
    $temporary = "$Path.tmp-$PID-$([guid]::NewGuid().ToString('N'))"
    [System.IO.File]::WriteAllText($temporary, (($Value | ConvertTo-Json -Depth 10) + [Environment]::NewLine), $utf8)
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Write-TextFileAtomic {
    param([string]$Path, [string]$Value)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        throw "Cannot write the user report because the target path is a directory: $Path"
    }
    $temporary = "$Path.tmp-$PID-$([guid]::NewGuid().ToString('N'))"
    try {
        [System.IO.File]::WriteAllText($temporary, $Value, $utf8)
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $temporary -PathType Leaf) {
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
    }
}

function Resolve-NormalizedPath {
    param([AllowNull()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Test-SamePath {
    param([string]$First, [string]$Second)
    if (-not $First -or -not $Second) { return $false }
    return [string]::Equals(
        (Resolve-NormalizedPath -Path $First),
        (Resolve-NormalizedPath -Path $Second),
        [System.StringComparison]::OrdinalIgnoreCase
    )
}

function ConvertTo-PowerShellLiteral {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '$null' }
    return "'" + $Value.Replace("'", "''") + "'"
}

function ConvertTo-PowerShellArgumentToken {
    param([AllowNull()][string]$Value)
    if ($Value -and $Value -match '^-[A-Za-z][A-Za-z0-9-]*$') { return $Value }
    return (ConvertTo-PowerShellLiteral -Value $Value)
}

function Get-ObjectValue {
    param([object]$Object, [string]$Name, [object]$Default = $null)
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function Get-ProjectSetting {
    param([string]$ProjectRoot, [string]$Name)

    $dotEnvPath = Join-Path $ProjectRoot ".dev.env"
    if (Test-Path -LiteralPath $dotEnvPath -PathType Leaf) {
        foreach ($line in @(Get-Content -LiteralPath $dotEnvPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            if ([string]$line -notmatch ("^\s*" + [regex]::Escape($Name) + "\s*=\s*(.*?)\s*$")) { continue }
            $value = [string]$Matches[1]
            if ($value.Length -ge 2 -and (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'")))) {
                $value = $value.Substring(1, $value.Length - 2)
            }
            return $value
        }
    }
    return [string]([Environment]::GetEnvironmentVariable($Name, "Process"))
}

function Resolve-ItlResponseStyle {
    param([string]$ProjectRoot)

    $mode = (Get-ProjectSetting -ProjectRoot $ProjectRoot -Name "CAVEMAN").Trim().ToLowerInvariant()
    if ($mode -notin @("on", "auto", "off")) { $mode = "auto" }
    # The upstream level is session-only; persisted CAVEMAN_LEVEL is ignored.
    $level = "full"
    $active = $mode -in @("on", "auto")
    return [ordered]@{
        mode = $mode
        level = $level
        active = $active
        profile = $(if ($active) { "caveman-$level" } else { "normal" })
        taskClass = "execution"
    }
}

function Resolve-MasterWorktreeRootFromDevBranch {
    param(
        [string]$InvocationRoot,
        [string]$Operation
    )

    if (-not (Test-Path -LiteralPath (Join-Path $InvocationRoot ".git") -ErrorAction SilentlyContinue)) { return "" }
    $branchOutput = @(& git -C $InvocationRoot branch --show-current 2>&1)
    if ($LASTEXITCODE -ne 0) { return "" }
    $currentBranch = ([string]($branchOutput -join "")).Trim()
    if ($currentBranch -notlike "itldev/*") { return "" }

    $worktreeRaw = [string]::Concat(@(& git -c core.quotepath=false -C $InvocationRoot worktree list --porcelain -z 2>&1))
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot resolve the master worktree for $Operation from development branch '$currentBranch'."
    }
    $worktreeOutput = @($worktreeRaw.Split([char[]]@([char]0), [System.StringSplitOptions]::None))

    $masterWorktrees = [System.Collections.Generic.List[string]]::new()
    $currentPath = ""
    $currentWorktreeBranch = ""
    foreach ($lineValue in @($worktreeOutput) + @("")) {
        $line = [string]$lineValue
        if (-not $line) {
            if ($currentPath -and $currentWorktreeBranch -eq "master") {
                $masterWorktrees.Add($currentPath)
            }
            $currentPath = ""
            $currentWorktreeBranch = ""
            continue
        }
        if ($line.StartsWith("worktree ", [System.StringComparison]::Ordinal)) {
            $currentPath = $line.Substring("worktree ".Length)
        } elseif ($line.StartsWith("branch refs/heads/", [System.StringComparison]::Ordinal)) {
            $currentWorktreeBranch = $line.Substring("branch refs/heads/".Length)
        }
    }

    if ($masterWorktrees.Count -ne 1) {
        throw "$Operation from development branch '$currentBranch' requires exactly one checked-out master worktree; found $($masterWorktrees.Count)."
    }
    $masterRoot = Resolve-NormalizedPath -Path $masterWorktrees[0]
    if (-not (Test-Path -LiteralPath (Join-Path $masterRoot ".git") -ErrorAction SilentlyContinue)) {
        throw "Resolved master worktree is not an initialized Git worktree: $masterRoot"
    }

    return $masterRoot
}

function Resolve-UpdateWorkflowProjectRoot {
    param(
        [string]$InvocationRoot,
        [string]$Action
    )

    if ($Action -ne "update-workflow") { return $InvocationRoot }
    $masterRoot = Resolve-MasterWorktreeRootFromDevBranch -InvocationRoot $InvocationRoot -Operation "update-workflow"
    if (-not $masterRoot) { return $InvocationRoot }
    $currentBranch = ((@(& git -C $InvocationRoot branch --show-current 2>&1) -join "")).Trim()
    [Console]::Error.WriteLine("ITL update-workflow target: branch=$currentBranch; masterWorktree=$masterRoot")
    return $masterRoot
}

function Assert-CleanTrackedMasterRefreshRuntime {
    param([string]$MasterRoot)

    $runtimePath = ".agents/skills/1c-workflow/scripts"
    $statusOutput = @(& git -C $MasterRoot status --porcelain=v1 -z --untracked-files=all -- $runtimePath 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "REFRESH_MASTER_RUNTIME_STATUS_FAILED: cannot verify the master workflow runtime at '$MasterRoot'."
    }
    if ([string]::Concat(@($statusOutput)) -ne "") {
        throw "REFRESH_MASTER_RUNTIME_DIRTY: commit or discard changes below '$runtimePath' in the master worktree before refreshing a development branch. masterWorktree='$MasterRoot'"
    }
}

function Resolve-RefreshMasterRunnerPath {
    param(
        [string]$InvocationRoot,
        [string]$Action,
        [string]$CurrentRunnerPath
    )

    if ($Action -notin @("refresh-dev-branch", "refresh-dev-branch-lite")) { return "" }
    $masterRoot = Resolve-MasterWorktreeRootFromDevBranch -InvocationRoot $InvocationRoot -Operation $Action
    if (-not $masterRoot) { return "" }
    $mainRunnerPath = Join-Path $masterRoot ".agents\skills\1c-workflow\scripts\run-itl-command.ps1"
    if (-not (Test-Path -LiteralPath $mainRunnerPath -PathType Leaf)) {
        throw "REFRESH_MASTER_RUNNER_MISSING: $mainRunnerPath"
    }
    if (Test-SamePath -First $mainRunnerPath -Second $CurrentRunnerPath) { return "" }
    Assert-CleanTrackedMasterRefreshRuntime -MasterRoot $masterRoot
    return $mainRunnerPath
}

function Set-ObjectValue {
    param(
        [object]$Object,
        [string]$Name,
        [AllowNull()][object]$Value
    )
    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Get-RunnerOwnedLifecycleRecord {
    param(
        [string]$Path,
        [int]$HelperProcessId,
        [string]$Action,
        [string]$ProjectRoot
    )
    $record = Read-JsonFile -Path $Path
    if ($null -eq $record -or [string](Get-ObjectValue -Object $record -Name "status" -Default "") -ne "running" -or
        [int](Get-ObjectValue -Object $record -Name "pid" -Default 0) -ne $HelperProcessId -or
        [string](Get-ObjectValue -Object $record -Name "action" -Default "") -ne $Action -or
        -not (Test-SamePath -First ([string](Get-ObjectValue -Object $record -Name "projectRoot" -Default "")) -Second $ProjectRoot)) {
        return $null
    }
    return $record
}

function Get-RunnerTerminalLifecycleRecord {
    param(
        [string]$Path,
        [int]$HelperProcessId,
        [string]$Action,
        [string]$ProjectRoot,
        [DateTime]$NotBeforeUtc
    )
    $record = Read-JsonFile -Path $Path
    $status = [string](Get-ObjectValue -Object $record -Name "status" -Default "")
    $operationId = [string](Get-ObjectValue -Object $record -Name "operationId" -Default "")
    [DateTimeOffset]$lifecycleStartedAt = [DateTimeOffset]::MinValue
    $startedAtText = [string](Get-ObjectValue -Object $record -Name "startedAt" -Default "")
    $startedAtValid = $startedAtText -and [DateTimeOffset]::TryParse($startedAtText, [ref]$lifecycleStartedAt)
    if ($null -eq $record -or $status -notin @("succeeded", "failed", "cancelled") -or
        $operationId -cnotmatch '^[a-f0-9]{32}$' -or -not $startedAtValid -or
        $lifecycleStartedAt.UtcDateTime -lt $NotBeforeUtc.AddSeconds(-5) -or
        [int](Get-ObjectValue -Object $record -Name "pid" -Default 0) -ne $HelperProcessId -or
        [string](Get-ObjectValue -Object $record -Name "action" -Default "") -ne $Action -or
        -not (Test-SamePath -First ([string](Get-ObjectValue -Object $record -Name "projectRoot" -Default "")) -Second $ProjectRoot)) {
        return $null
    }
    return $record
}

function Restore-RunnerStatusFromTerminalLifecycle {
    param(
        [object]$Status,
        [object]$LifecycleRecord,
        [string]$StatusPath,
        [string]$LogPath,
        [string]$Action,
        [string]$ProjectRoot,
        [DateTime]$StartedAt
    )
    if ($null -eq $LifecycleRecord) { return $Status }
    if ($null -eq $Status) {
        $Status = [pscustomobject][ordered]@{
            schemaVersion = 1
            action = $Action
            projectRoot = $ProjectRoot
            pid = [int](Get-ObjectValue -Object $LifecycleRecord -Name "pid" -Default 0)
            launcherPid = 0
            startedAt = $StartedAt.ToString("o")
            lastLogPath = ""
            runLogPath = $LogPath
        }
    }
    $lifecycleStatus = [string](Get-ObjectValue -Object $LifecycleRecord -Name "status" -Default "")
    $lifecycleExitCode = [int](Get-ObjectValue -Object $LifecycleRecord -Name "exitCode" -Default $(if ($lifecycleStatus -eq "succeeded") { 0 } else { 1 }))
    $lifecyclePhase = [string](Get-ObjectValue -Object $LifecycleRecord -Name "phase" -Default "")
    $lifecycleDetail = [string](Get-ObjectValue -Object $LifecycleRecord -Name "detail" -Default "")
    $lifecycleErrorCode = [string](Get-ObjectValue -Object $LifecycleRecord -Name "errorCode" -Default "")
    $lifecycleErrorMessage = [string](Get-ObjectValue -Object $LifecycleRecord -Name "errorMessage" -Default "")
    $finishedAt = [string](Get-ObjectValue -Object $LifecycleRecord -Name "finishedAt" -Default "")
    if (-not $finishedAt) { $finishedAt = (Get-Date).ToString("o") }

    Set-ObjectValue -Object $Status -Name "schemaVersion" -Value 1
    Set-ObjectValue -Object $Status -Name "status" -Value $lifecycleStatus
    Set-ObjectValue -Object $Status -Name "action" -Value $Action
    Set-ObjectValue -Object $Status -Name "projectRoot" -Value $ProjectRoot
    Set-ObjectValue -Object $Status -Name "updatedAt" -Value $finishedAt
    Set-ObjectValue -Object $Status -Name "finishedAt" -Value $finishedAt
    Set-ObjectValue -Object $Status -Name "exitCode" -Value $lifecycleExitCode
    Set-ObjectValue -Object $Status -Name "runLogPath" -Value $LogPath
    Set-ObjectValue -Object $Status -Name "stage" -Value $(if ($lifecyclePhase) { $lifecyclePhase } else { "complete" })
    Set-ObjectValue -Object $Status -Name "stageDetail" -Value $(if ($lifecycleDetail) { $lifecycleDetail } else { "Recovered exact terminal lifecycle state after helper reexec." })
    Set-ObjectValue -Object $Status -Name "errorCode" -Value $lifecycleErrorCode
    Set-ObjectValue -Object $Status -Name "errorMessage" -Value $lifecycleErrorMessage
    if ($lifecycleStatus -eq "succeeded") {
        Set-ObjectValue -Object $Status -Name "errorCategory" -Value ""
        Set-ObjectValue -Object $Status -Name "requiredAction" -Value ""
    }
    Write-JsonFileAtomic -Path $StatusPath -Value $Status
    return $Status
}

function Get-InterruptedVanessaRunEvidence {
    param(
        [object]$LifecycleRecord,
        [object]$RunStatus,
        [int]$HelperProcessId,
        [string]$ProjectRoot
    )
    $evidence = Get-ObjectValue -Object $LifecycleRecord -Name "activeVanessaRun" -Default $null
    if ($null -eq $evidence) { return [pscustomobject]@{ present = $false; valid = $false; reason = ""; evidence = $null } }
    $operationId = [string](Get-ObjectValue -Object $LifecycleRecord -Name "operationId" -Default "")
    $continuationPid = [int](Get-ObjectValue -Object $LifecycleRecord -Name "continuationPid" -Default 0)
    $expectedProcessId = if ($continuationPid -gt 0) { $continuationPid } else { $HelperProcessId }
    $ports = @((Get-ObjectValue -Object $evidence -Name "testPorts" -Default @()) | ForEach-Object { [int]$_ } | Select-Object -Unique)
    $paramsPath = [string](Get-ObjectValue -Object $evidence -Name "runParamsPath" -Default "")
    $projectPrefix = (Resolve-NormalizedPath -Path $ProjectRoot) + [System.IO.Path]::DirectorySeparatorChar
    $resolvedParamsPath = Resolve-NormalizedPath -Path $paramsPath
    $reason = ""
    $schemaVersion = [int](Get-ObjectValue -Object $evidence -Name "schemaVersion" -Default 0)
    if ($schemaVersion -notin @(1, 2)) {
        $reason = "unsupported lifecycle Vanessa evidence schemaVersion=$schemaVersion"
    }
    if (-not $reason -and (
        [string](Get-ObjectValue -Object $evidence -Name "operationId" -Default "") -cne $operationId -or
        [int](Get-ObjectValue -Object $evidence -Name "ownerPid" -Default 0) -ne $HelperProcessId -or
        [int](Get-ObjectValue -Object $evidence -Name "processId" -Default 0) -ne $expectedProcessId -or
        -not (Test-SamePath -First ([string](Get-ObjectValue -Object $evidence -Name "projectRoot" -Default "")) -Second $ProjectRoot) -or
        -not $resolvedParamsPath.StartsWith($projectPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $resolvedParamsPath -PathType Leaf) -or
        -not [string](Get-ObjectValue -Object $evidence -Name "infoBasePath" -Default "") -or
        ($schemaVersion -eq 2 -and -not [string](Get-ObjectValue -Object $evidence -Name "testClientInfoBasePath" -Default "")) -or
        $ports.Count -eq 0 -or @($ports | Where-Object { $_ -le 0 -or $_ -gt 65535 }).Count -gt 0
    )) {
        $reason = "exact lifecycle Vanessa evidence is incomplete or inconsistent"
    }
    $statusEvidence = Get-ObjectValue -Object $RunStatus -Name "activeVanessaRun" -Default $null
    if (-not $reason -and $null -ne $statusEvidence -and
        [string](Get-ObjectValue -Object $statusEvidence -Name "operationId" -Default "") -cne $operationId) {
        $reason = "run status and lifecycle operation identify different Vanessa runs"
    }
    return [pscustomobject]@{ present = $true; valid = -not [bool]$reason; reason = $reason; evidence = $evidence; ports = @($ports) }
}

function Invoke-InterruptedVanessaRunRecovery {
    param(
        [string]$HelperPath,
        [string]$ProjectRoot,
        [object]$EvidenceResult,
        [string]$LogPath
    )
    $evidence = $EvidenceResult.evidence
    $recoveryArguments = @(
        "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $HelperPath,
        "-ProjectRoot", $ProjectRoot,
        "-Action", "cleanup-interrupted-vanessa-run",
        "-InterruptedVanessaInfoBasePath", ([string]$evidence.infoBasePath),
        "-InterruptedVanessaTestClientInfoBasePath", ([string](Get-ObjectValue -Object $evidence -Name "testClientInfoBasePath" -Default "")),
        "-InterruptedVanessaRunParamsPath", ([string]$evidence.runParamsPath),
        "-InterruptedVanessaTestPorts", (@($EvidenceResult.ports) -join ',')
    )
    $output = @(& powershell @recoveryArguments 2>&1)
    $recoveryExitCode = if ($LASTEXITCODE -is [int]) { [int]$LASTEXITCODE } else { 1 }
    if ($output.Count -gt 0) {
        [System.IO.File]::AppendAllText(
            $LogPath,
            ([Environment]::NewLine + "[runner interrupted Vanessa cleanup]" + [Environment]::NewLine + ($output -join [Environment]::NewLine) + [Environment]::NewLine),
            $utf8
        )
    }
    return [pscustomobject]@{ succeeded = $recoveryExitCode -eq 0; exitCode = $recoveryExitCode }
}

function Complete-RunnerOwnedLifecycleRecord {
    param(
        [string]$Path,
        [object]$Record,
        [int]$ExitCode,
        [string]$Message,
        [string]$Phase = "runner.helper-exited",
        [string]$ErrorCode = "LIFECYCLE_OPERATION_HELPER_EXITED"
    )
    $now = (Get-Date).ToString("o")
    Set-ObjectValue -Object $Record -Name "status" -Value "failed"
    Set-ObjectValue -Object $Record -Name "updatedAt" -Value $now
    Set-ObjectValue -Object $Record -Name "finishedAt" -Value $now
    Set-ObjectValue -Object $Record -Name "phase" -Value $Phase
    Set-ObjectValue -Object $Record -Name "detail" -Value $Message
    Set-ObjectValue -Object $Record -Name "exitCode" -Value $ExitCode
    Set-ObjectValue -Object $Record -Name "errorCode" -Value $ErrorCode
    Set-ObjectValue -Object $Record -Name "errorMessage" -Value $Message
    Write-JsonFileAtomic -Path $Path -Value $Record
}

function Get-PositiveRunnerSetting {
    param([string]$Name, [int]$Default)

    $raw = [string][Environment]::GetEnvironmentVariable($Name, "Process")
    if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
    [int]$parsed = 0
    if (-not [int]::TryParse($raw, [ref]$parsed) -or $parsed -lt 1) {
        throw "$Name must be a positive integer; actual='$raw'."
    }
    return $parsed
}

function Get-RunnerHeartbeatAgeSeconds {
    param([string]$StatusPath, [int]$HelperProcessId, [DateTime]$NotBeforeUtc, [hashtable]$LastRead = @{})

    # LastRead belongs to one runner and one helper: it holds the timestamp of
    # the last heartbeat this runner could read and prove.
    $heartbeatPath = $StatusPath + ".heartbeat"
    try {
        # Share write/delete with the helper: a poll must not fail on, or make
        # fail, the heartbeat touch and owner removal that run concurrently.
        $stream = [IO.FileStream]::new($heartbeatPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try { $identity = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII).ReadToEnd().Trim() }
        finally { $stream.Dispose() }
        $writtenAtUtc = [IO.File]::GetLastWriteTimeUtc($heartbeatPath)
        if ($identity -cne [string]$HelperProcessId -or $writtenAtUtc -lt $NotBeforeUtc.AddSeconds(-5)) {
            $LastRead.Clear()
            return [double]::PositiveInfinity
        }
        $LastRead.writtenAtUtc = $writtenAtUtc
    } catch {
        # Only an absent sidecar withdraws liveness. A denied read says nothing
        # about the helper: keep the last proven timestamp, whose age still
        # grows to the stale limit. Without one there is no proof of activity.
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]) { $LastRead.Clear() }
        if (-not $LastRead.ContainsKey('writtenAtUtc')) { return [double]::PositiveInfinity }
    }
    return [Math]::Max([double]0, ([DateTime]::UtcNow - $LastRead.writtenAtUtc).TotalSeconds)
}

function Get-RunStatusFreshness {
    param(
        [object]$Status,
        [string]$Path,
        [DateTime]$NotBeforeUtc = [DateTime]::MinValue
    )

    $nowUtc = [DateTimeOffset]::UtcNow
    $updatedAtText = [string](Get-ObjectValue -Object $Status -Name "updatedAt" -Default "")
    [DateTimeOffset]$updatedAt = [DateTimeOffset]::MinValue
    if ($updatedAtText -and [DateTimeOffset]::TryParse($updatedAtText, [ref]$updatedAt)) {
        $age = ($nowUtc - $updatedAt.ToUniversalTime()).TotalSeconds
        if ($age -ge -5) {
            $boundedAge = [Math]::Min([double][int]::MaxValue, [Math]::Max([double]0, [double]$age))
            return [pscustomobject]@{ ageSeconds = $boundedAge; source = "updatedAt"; updatedAt = $updatedAtText }
        }
    }

    $file = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($null -ne $file) {
        # Atomic replacement can expose a transient Windows epoch timestamp.
        # A run-specific status file cannot legitimately predate this runner.
        if ($NotBeforeUtc -ne [DateTime]::MinValue -and $file.LastWriteTimeUtc -lt $NotBeforeUtc) {
            return [pscustomobject]@{ ageSeconds = 0; source = "file-last-write-invalid"; updatedAt = $updatedAtText }
        }
        $age = ([DateTime]::UtcNow - $file.LastWriteTimeUtc).TotalSeconds
        $boundedAge = [Math]::Min([double][int]::MaxValue, [Math]::Max([double]0, [double]$age))
        return [pscustomobject]@{ ageSeconds = $boundedAge; source = "file-last-write"; updatedAt = $updatedAtText }
    }
    return [pscustomobject]@{ ageSeconds = 0; source = "unavailable"; updatedAt = $updatedAtText }
}

function Get-RunnerLivenessSnapshot {
    param([string]$StatusPath, [int]$HelperProcessId, [DateTime]$NotBeforeUtc, [hashtable]$LastHeartbeatRead = @{})

    # The writer publishes main status before deleting its sidecar. Sample the
    # sidecar first: either it is fresh, or the following main read sees handoff.
    $heartbeatAge = Get-RunnerHeartbeatAgeSeconds -StatusPath $StatusPath -HelperProcessId $HelperProcessId -NotBeforeUtc $NotBeforeUtc -LastRead $LastHeartbeatRead
    $status = Read-JsonFile -Path $StatusPath
    $ownedStatus = [int](Get-ObjectValue -Object $status -Name 'pid' -Default 0) -eq $HelperProcessId
    if (-not $ownedStatus) { $heartbeatAge = [double]::PositiveInfinity }
    $freshness = Get-RunStatusFreshness -Status $status -Path $StatusPath -NotBeforeUtc $NotBeforeUtc.AddSeconds(-5)
    $statusAge = [int][Math]::Floor([double]$freshness.ageSeconds)
    return [pscustomobject]@{
        status = $status
        ownedStatus = $ownedStatus
        freshness = $freshness
        statusAgeSeconds = $statusAge
        heartbeatAgeSeconds = $heartbeatAge
        livenessAgeSeconds = [Math]::Min([double]$statusAge, $heartbeatAge)
    }
}

function Stop-RunnerOwnedProcessTree {
    param(
        [Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process,
        [IntPtr]$JobHandle = [IntPtr]::Zero
    )

    $errors = [System.Collections.Generic.List[string]]::new()
    try { $Process.Refresh() } catch {}
    if ($Process.HasExited) {
        return [pscustomobject]@{ confirmed = $true; error = "" }
    }
    if ($JobHandle -ne [IntPtr]::Zero) {
        try {
            # The existing job owns the complete tree from process creation.
            # Stop that exact tree without starting a second process-tree walker.
            [ItlCompactHelperProcessJob]::Terminate($JobHandle)
            $Process.WaitForExit(10000) | Out-Null
            $Process.Refresh()
            if ($Process.HasExited) { return [pscustomobject]@{ confirmed = $true; error = "" } }
        } catch {
            $errors.Add($_.Exception.Message) | Out-Null
        }
    }
    try {
        & taskkill.exe /PID ([string]$Process.Id) /T /F *> $null
    } catch {
        $errors.Add($_.Exception.Message) | Out-Null
    }
    try { $Process.WaitForExit(10000) | Out-Null } catch { $errors.Add($_.Exception.Message) | Out-Null }
    try { $Process.Refresh() } catch {}
    if (-not $Process.HasExited) {
        try {
            Stop-Process -Id $Process.Id -Force -ErrorAction Stop
            $Process.WaitForExit(10000) | Out-Null
        } catch {
            $errors.Add($_.Exception.Message) | Out-Null
        }
    }
    try { $Process.Refresh() } catch {}
    return [pscustomobject]@{
        confirmed = [bool]$Process.HasExited
        error = ($errors -join "; ")
    }
}

function Close-CompactHelperProcessJob {
    param([IntPtr]$JobHandle, [AllowNull()][object]$Process)

    if ($JobHandle -eq [IntPtr]::Zero -or $env:OS -ne "Windows_NT") { return }
    try {
        [ItlCompactHelperProcessJob]::Close($JobHandle)
    } catch {
        if ($null -ne $Process) { [void](Stop-RunnerOwnedProcessTree -Process $Process) }
        throw
    }
}

function Start-CompactHelperProcess {
    param(
        [string]$EncodedCommand,
        [string]$WorkingDirectory
    )

    $argumentList = "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $EncodedCommand"
    if ($env:OS -ne "Windows_NT") {
        $process = Start-Process `
            -FilePath "powershell" `
            -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $EncodedCommand) `
            -WorkingDirectory $WorkingDirectory `
            -WindowStyle Hidden `
            -PassThru
        return [pscustomobject]@{ process = $process; jobHandle = [IntPtr]::Zero }
    }

    if (-not ("ItlCompactHelperProcessJob" -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class ItlCompactHelperProcessJob
{
    private const UInt32 JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
    private const Int32 JobObjectExtendedLimitInformation = 9;
    private const UInt32 EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
    private const UInt32 CREATE_SUSPENDED = 0x00000004;
    private const UInt32 CREATE_NEW_CONSOLE = 0x00000010;
    private const UInt32 CREATE_NEW_PROCESS_GROUP = 0x00000200;
    private const UInt32 STARTF_USESHOWWINDOW = 0x00000001;
    private const UInt32 PROC_THREAD_ATTRIBUTE_JOB_LIST = 0x0002000D;

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public Int64 PerProcessUserTimeLimit;
        public Int64 PerJobUserTimeLimit;
        public UInt32 LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public UInt32 ActiveProcessLimit;
        public UIntPtr Affinity;
        public UInt32 PriorityClass;
        public UInt32 SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public UInt64 ReadOperationCount;
        public UInt64 WriteOperationCount;
        public UInt64 OtherOperationCount;
        public UInt64 ReadTransferCount;
        public UInt64 WriteTransferCount;
        public UInt64 OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFOEX
    {
        public Int32 cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public UInt32 dwX;
        public UInt32 dwY;
        public UInt32 dwXSize;
        public UInt32 dwYSize;
        public UInt32 dwXCountChars;
        public UInt32 dwYCountChars;
        public UInt32 dwFillAttribute;
        public UInt32 dwFlags;
        public UInt16 wShowWindow;
        public UInt16 cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public UInt32 dwProcessId;
        public UInt32 dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct RTL_OSVERSIONINFOEX
    {
        public UInt32 dwOSVersionInfoSize;
        public UInt32 dwMajorVersion;
        public UInt32 dwMinorVersion;
        public UInt32 dwBuildNumber;
        public UInt32 dwPlatformId;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szCSDVersion;
        public UInt16 wServicePackMajor;
        public UInt16 wServicePackMinor;
        public UInt16 wSuiteMask;
        public Byte wProductType;
        public Byte wReserved;
    }

    public sealed class StartedProcess
    {
        public Process Process;
        public IntPtr JobHandle;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateJobObject(IntPtr jobAttributes, string name);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr job, Int32 informationClass, ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION information, UInt32 informationLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateJobObject(IntPtr job, UInt32 exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr attributeList, Int32 attributeCount, UInt32 flags, ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(IntPtr attributeList, UInt32 flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previousValue, IntPtr returnSize);

    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr attributeList);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateProcess(string applicationName, StringBuilder commandLine, IntPtr processAttributes, IntPtr threadAttributes, bool inheritHandles, UInt32 creationFlags, IntPtr environment, string currentDirectory, ref STARTUPINFOEX startupInfo, out PROCESS_INFORMATION processInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern UInt32 ResumeThread(IntPtr thread);

    [DllImport("ntdll.dll", CharSet = CharSet.Unicode)]
    private static extern Int32 RtlGetVersion(ref RTL_OSVERSIONINFOEX versionInformation);

    private static void AssertAtomicJobListSupport()
    {
        RTL_OSVERSIONINFOEX version = new RTL_OSVERSIONINFOEX();
        version.dwOSVersionInfoSize = (UInt32)Marshal.SizeOf(typeof(RTL_OSVERSIONINFOEX));
        Int32 status = RtlGetVersion(ref version);
        if (status != 0)
            throw new PlatformNotSupportedException("Unable to verify Windows 10 or Windows Server 2016+ support required for compact helper process ownership (RtlGetVersion status " + status + ").");
        if (version.dwMajorVersion < 10)
            throw new PlatformNotSupportedException("Compact helper process ownership requires Windows 10 or Windows Server 2016+; detected Windows " + version.dwMajorVersion + "." + version.dwMinorVersion + " build " + version.dwBuildNumber + ".");
    }

    public static StartedProcess Start(string executable, string arguments, string workingDirectory)
    {
        AssertAtomicJobListSupport();
        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateJobObject failed.");
        IntPtr attributeList = IntPtr.Zero;
        IntPtr jobList = IntPtr.Zero;
        PROCESS_INFORMATION processInformation = new PROCESS_INFORMATION();
        try
        {
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION information = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            information.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            UInt32 length = (UInt32)Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, ref information, length))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "SetInformationJobObject failed.");

            IntPtr attributeSize = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeSize);
            attributeList = Marshal.AllocHGlobal(attributeSize);
            if (!InitializeProcThreadAttributeList(attributeList, 1, 0, ref attributeSize))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "InitializeProcThreadAttributeList failed.");

            jobList = Marshal.AllocHGlobal(IntPtr.Size);
            Marshal.WriteIntPtr(jobList, job);
            if (!UpdateProcThreadAttribute(attributeList, 0, new IntPtr(PROC_THREAD_ATTRIBUTE_JOB_LIST), jobList, new IntPtr(IntPtr.Size), IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "UpdateProcThreadAttribute for the compact helper job failed.");

            STARTUPINFOEX startupInfo = new STARTUPINFOEX();
            startupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX));
            startupInfo.dwFlags = STARTF_USESHOWWINDOW;
            startupInfo.wShowWindow = 0;
            startupInfo.lpAttributeList = attributeList;
            StringBuilder commandLine = new StringBuilder("\"" + executable + "\" " + arguments);
            UInt32 creationFlags = EXTENDED_STARTUPINFO_PRESENT | CREATE_NEW_CONSOLE | CREATE_NEW_PROCESS_GROUP | CREATE_SUSPENDED;
            if (!CreateProcess(executable, commandLine, IntPtr.Zero, IntPtr.Zero, false, creationFlags, IntPtr.Zero, workingDirectory, ref startupInfo, out processInformation))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcess for the compact helper failed.");
            StartedProcess started = new StartedProcess();
            started.Process = Process.GetProcessById((Int32)processInformation.dwProcessId);
            IntPtr ownedProcessHandle = started.Process.Handle;
            started.JobHandle = job;
            if (ResumeThread(processInformation.hThread) == UInt32.MaxValue)
                throw new Win32Exception(Marshal.GetLastWin32Error(), "ResumeThread for the compact helper failed.");
            job = IntPtr.Zero;
            return started;
        }
        finally
        {
            if (processInformation.hThread != IntPtr.Zero) CloseHandle(processInformation.hThread);
            if (processInformation.hProcess != IntPtr.Zero) CloseHandle(processInformation.hProcess);
            if (attributeList != IntPtr.Zero) { DeleteProcThreadAttributeList(attributeList); Marshal.FreeHGlobal(attributeList); }
            if (jobList != IntPtr.Zero) Marshal.FreeHGlobal(jobList);
            if (job != IntPtr.Zero) CloseHandle(job);
        }
    }

    public static void Terminate(IntPtr job)
    {
        if (!TerminateJobObject(job, 1))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "TerminateJobObject for compact helper failed.");
    }

    public static void Close(IntPtr job)
    {
        if (job != IntPtr.Zero && !CloseHandle(job))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "CloseHandle for compact helper process job failed.");
    }
}
'@
    }

    $powershellPath = (Get-Command "powershell.exe" -ErrorAction Stop).Source
    $started = [ItlCompactHelperProcessJob]::Start($powershellPath, $argumentList, $WorkingDirectory)
    try {
        $process = $started.Process
        $null = $process.Handle
        return [pscustomobject]@{ process = $process; jobHandle = [IntPtr]$started.JobHandle }
    } catch {
        try { [ItlCompactHelperProcessJob]::Close([IntPtr]$started.JobHandle) } catch {}
        throw
    }
}

function Find-LauncherRunDirectory {
    param([object[]]$Output, [datetime]$StartedAt, [string]$RunsRoot)
    foreach ($line in @($Output)) {
        if ([string]$line -match '^Run directory:\s*(.+?)\s*$') {
            $candidate = [string]$Matches[1]
            if (Test-Path -LiteralPath $candidate -PathType Container) { return $candidate }
        }
    }
    $candidate = @(Get-ChildItem -LiteralPath $RunsRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationTime -ge $StartedAt.AddSeconds(-2) } |
        Sort-Object CreationTime -Descending |
        Select-Object -First 1)
    if ($candidate.Count -gt 0) { return [string]$candidate[0].FullName }
    return ""
}

$allowedActions = @(
    "new-dev-branch", "new-extension-dev-branch", "fork-dev-branch", "sync-dev-branches", "adopt-dev-worktree", "close-dev-branch", "check-dev-branch",
    "begin-verification-repair", "extend-verification-repair", "begin-one-off-proof", "complete-one-off-proof", "begin-verification-change", "complete-verification-change", "attest-verification-suites", "acknowledge-event-log-errors", "validate-test-classification", "repair-dev-branch-tooling", "init-dev-branch-extension", "update-dev-branch-base", "verify-dev-branch",
    "refresh-dev-branch", "refresh-dev-branch-lite", "refresh-all-dev-branches", "reset-dev-branch", "lock-config-repository-objects", "repository-transfer", "task-completion", "sync-master", "export-dev-branch-result", "get-review-scope", "update-workflow", "update-workflow-branch",
    "itl-switch-client", "clean-artifacts", "delete-dev-branch", "check-components", "component-update", "export-component-result", "init-external-file"
)
$action = Get-ArgumentValue -Arguments @($helperArgs) -Name "-Action"
if ($action -notin $allowedActions) {
    throw "run-itl-command.ps1 accepts only compact ITL actions: $($allowedActions -join ', '). If '$action' is a documented non-compact helper action (references/advanced-actions.md), run it directly: powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action $action <arguments>."
}
foreach ($reserved in @("-RunStatusPath", "-RunLogPath", "-ProjectRoot")) {
    if (@($helperArgs | Where-Object { [string]$_ -ieq $reserved }).Count -gt 0) {
        throw "$reserved is owned by run-itl-command.ps1 and cannot be passed through."
    }
}
$branchActions = @("new-dev-branch", "new-extension-dev-branch", "adopt-dev-worktree", "close-dev-branch")
if ($windowed -ne ($action -in $branchActions)) {
    throw "Branch creation actions require -Windowed; other compact ITL actions must not use it."
}

$invocationRoot = [System.IO.Path]::GetFullPath((Get-Location).Path)
$refreshMasterRunnerPath = Resolve-RefreshMasterRunnerPath -InvocationRoot $invocationRoot -Action $action -CurrentRunnerPath $PSCommandPath
if ($refreshMasterRunnerPath) {
    [Console]::Error.WriteLine("ITL refresh runtime: delegating action=$action to masterRunner=$refreshMasterRunnerPath; projectRoot=$invocationRoot")
    & powershell -NoProfile -ExecutionPolicy Bypass -File $refreshMasterRunnerPath -- @($helperArgs)
    $delegateExitCode = if ($LASTEXITCODE -is [int]) { [int]$LASTEXITCODE } else { 1 }
    exit $delegateExitCode
}
$responseStyle = Resolve-ItlResponseStyle -ProjectRoot $invocationRoot
[Console]::Error.WriteLine("ITL response-style: mode=$($responseStyle.mode); level=$($responseStyle.level); active=$(([string]$responseStyle.active).ToLowerInvariant()); profile=$($responseStyle.profile); task=execution")
$projectRoot = Resolve-UpdateWorkflowProjectRoot -InvocationRoot $invocationRoot -Action $action
$operationPolicy = Resolve-ItlRunnerTimeout -ProjectRoot $projectRoot -Action $action
$runsRoot = Join-Path $projectRoot ".agent-1c\runs"
New-Item -ItemType Directory -Force -Path $runsRoot | Out-Null
$startedAt = Get-Date
$operationDeadlineUtc = $startedAt.ToUniversalTime().AddSeconds([int]$operationPolicy.seconds)
$maximumDeadlineUtc = $startedAt.ToUniversalTime().AddSeconds(86400)
$operationDeadlineSource = "$($operationPolicy.source):$($operationPolicy.setting)"
[Console]::Error.WriteLine("ITL timeout: action=$action; seconds=$($operationPolicy.seconds); source=$($operationPolicy.source); setting=$($operationPolicy.setting); deadlineUtc=$($operationDeadlineUtc.ToString('o'))")
$exitCode = 1
$runDirectory = ""
$statusPath = ""
$logPath = ""
$argumentsErrorPath = ""
$runnerFailureMessage = ""
$runnerFailureNoProgressSeconds = 0

if ($windowed) {
    $launcherPath = Join-Path $PSScriptRoot "run-agent-1c-window.ps1"
    $launcherOutput = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $launcherPath -- @($helperArgs) 2>&1)
    $exitCode = if ($LASTEXITCODE -is [int]) { [int]$LASTEXITCODE } else { 1 }
    $runDirectory = Find-LauncherRunDirectory -Output $launcherOutput -StartedAt $startedAt -RunsRoot $runsRoot
    if ($runDirectory) {
        $statusPath = Join-Path $runDirectory "status.json"
        $logPath = Join-Path $runDirectory "console.log"
    } else {
        $runDirectory = Join-Path $runsRoot ("compact-{0}-{1}" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"), ([guid]::NewGuid().ToString("N").Substring(0, 8)))
        New-Item -ItemType Directory -Force -Path $runDirectory | Out-Null
        $statusPath = Join-Path $runDirectory "status.json"
        $logPath = Join-Path $runDirectory "console.log"
        [System.IO.File]::WriteAllText($logPath, ((@($launcherOutput) -join [Environment]::NewLine) + [Environment]::NewLine), $utf8)
    }
} else {
    $runDirectory = Join-Path $runsRoot ("compact-{0}-{1}" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"), ([guid]::NewGuid().ToString("N").Substring(0, 8)))
    New-Item -ItemType Directory -Force -Path $runDirectory | Out-Null
    $statusPath = Join-Path $runDirectory "status.json"
    $logPath = Join-Path $runDirectory "console.log"
    [System.IO.File]::WriteAllText($logPath, "", $utf8)
    $helperPath = Join-Path $PSScriptRoot "agent-1c.ps1"
    $argumentsErrorPath = $statusPath + ".arguments-error"
    $monitoredArgs =@("-ProjectRoot", $projectRoot, "-RunStatusPath", $statusPath, "-RunLogPath", $logPath) + @($helperArgs)
    $helperInvocation = "& " + (ConvertTo-PowerShellLiteral -Value $helperPath) + " " + ((@($monitoredArgs) | ForEach-Object { ConvertTo-PowerShellArgumentToken -Value ([string]$_) }) -join " ")
    $commandText = @"
`$utf8 = New-Object System.Text.UTF8Encoding `$false
[Console]::InputEncoding = `$utf8
[Console]::OutputEncoding = `$utf8
`$OutputEncoding = `$utf8
`$ProgressPreference = 'SilentlyContinue'
`$ErrorActionPreference = 'Stop'
# Bind the one console API directly; compiling another C# assembly delays the
# helper's first status. The parent's kill-on-close job already owns its lifetime.
`$consoleAssembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly([Reflection.AssemblyName]::new('ItlHelperConsole'), [Reflection.Emit.AssemblyBuilderAccess]::Run)
`$consoleType = `$consoleAssembly.DefineDynamicModule('Console').DefineType('ItlHelperConsole', [Reflection.TypeAttributes]'Public, Abstract, Sealed')
`$consoleMethod = `$consoleType.DefinePInvokeMethod('SetConsoleCtrlHandler', 'kernel32.dll', [Reflection.MethodAttributes]'Public, Static, PinvokeImpl', [Reflection.CallingConventions]::Standard, [bool], [Type[]]@([IntPtr], [bool]), [Runtime.InteropServices.CallingConvention]::Winapi, [Runtime.InteropServices.CharSet]::Auto)
`$consoleMethod.SetImplementationFlags([Reflection.MethodImplAttributes]::PreserveSig)
`$consoleApi = `$consoleType.CreateType()
`$consoleApi::SetConsoleCtrlHandler([IntPtr]::Zero, `$false) | Out-Null
`$helperExitCode = 1
`$global:LASTEXITCODE = `$null
# This wrapper is the only compact run-log writer: it alone timestamps records
# and appends the stage/section duration table. Agent stdout stays unchanged.
`$itlRunLogPath = $(ConvertTo-PowerShellLiteral -Value $logPath)
`$itlRunStartedAt = [DateTime]::Now
`$itlRunTimings = [ordered]@{}
`$itlRunOpenSpans = @{}
function Write-ItlCompactRunLogRecord([string]`$Text, [DateTime]`$At) {
    [IO.File]::AppendAllText(`$itlRunLogPath, (`$At.ToString('HH:mm:ss.fff') + ' ' + `$Text + [Environment]::NewLine), `$utf8)
}
function Step-ItlCompactRunTiming([string]`$Kind, [string]`$Name, [DateTime]`$At) {
    `$open = `$itlRunOpenSpans[`$Kind]
    if (`$null -ne `$open) {
        `$key = `$Kind + [char]0 + `$open.name
        if (-not `$itlRunTimings.Contains(`$key)) { `$itlRunTimings[`$key] = [pscustomobject]@{kind=`$Kind; name=`$open.name; count=0; ticks=[int64]0} }
        `$itlRunTimings[`$key].count++
        `$itlRunTimings[`$key].ticks += (`$At - `$open.startedAt).Ticks
    }
    `$itlRunOpenSpans[`$Kind] = if (`$Name) { @{name=`$Name; startedAt=`$At} } else { `$null }
}
# Explicit 'ITL step:'/'ITL step end:' markers time one helper phase from entry
# to exit (inclusive of nested steps). A section ends at its next header, a
# stage transition or a step boundary, so it never absorbs later unmarked work.
`$itlRunOpenSteps = @{}
function Step-ItlCompactRunStep([string]`$Name, [bool]`$Begin, [DateTime]`$At) {
    Step-ItlCompactRunTiming 'section' '' `$At
    if (`$Begin) { `$itlRunOpenSteps[`$Name] = `$At; return }
    if (-not `$itlRunOpenSteps.ContainsKey(`$Name)) { return }
    `$key = 'step' + [char]0 + `$Name
    if (-not `$itlRunTimings.Contains(`$key)) { `$itlRunTimings[`$key] = [pscustomobject]@{kind='step'; name=`$Name; count=0; ticks=[int64]0} }
    `$itlRunTimings[`$key].count++
    `$itlRunTimings[`$key].ticks += (`$At - `$itlRunOpenSteps[`$Name]).Ticks
    `$itlRunOpenSteps.Remove(`$Name)
}
try {
    $helperInvocation *>&1 | ForEach-Object {
        `$itlAt = [DateTime]::Now
        `$itlText = [string]`$_
        if (`$itlText -cmatch '^ITL stage: (.+)$') { Step-ItlCompactRunTiming 'section' '' `$itlAt; Step-ItlCompactRunTiming 'stage' `$Matches[1].Trim() `$itlAt }
        elseif (`$itlText -cmatch '^ITL step end: (.+)$') { Step-ItlCompactRunStep `$Matches[1].Trim() `$false `$itlAt }
        elseif (`$itlText -cmatch '^ITL step: (.+)$') { Step-ItlCompactRunStep `$Matches[1].Trim() `$true `$itlAt }
        elseif (`$itlText -cmatch '^== (.+) ==$') { Step-ItlCompactRunTiming 'section' `$Matches[1].Trim() `$itlAt }
        Write-ItlCompactRunLogRecord `$itlText `$itlAt
    }
    `$pipelineSucceeded = `$?
    if (`$LASTEXITCODE -is [int] -and `$LASTEXITCODE -ne 0) { `$helperExitCode = [int]`$LASTEXITCODE }
    elseif (`$pipelineSucceeded) { `$helperExitCode = 0 }
    else { `$helperExitCode = 1 }
} catch {
    [Console]::Error.WriteLine(`$_.Exception.Message)
    Write-ItlCompactRunLogRecord `$_.Exception.Message ([DateTime]::Now)
    # The helper rejected its own command line before it could publish status.
    `$itlBinding = `$_.Exception -as [System.Management.Automation.ParameterBindingException]
    if (`$null -ne `$itlBinding -and `$null -ne `$itlBinding.CommandInvocation -and [string]`$itlBinding.CommandInvocation.MyCommand.Path -ieq $(ConvertTo-PowerShellLiteral -Value $helperPath)) {
        [IO.File]::WriteAllText($(ConvertTo-PowerShellLiteral -Value $argumentsErrorPath), `$itlBinding.Message, `$utf8)
    }
    `$helperExitCode = 1
} finally {
    try {
        `$itlEndedAt = [DateTime]::Now
        Step-ItlCompactRunTiming 'stage' '' `$itlEndedAt
        Step-ItlCompactRunTiming 'section' '' `$itlEndedAt
        Write-ItlCompactRunLogRecord 'ITL run timings (kind, duration, count, name):' `$itlEndedAt
        foreach (`$row in `$itlRunTimings.Values) {
            Write-ItlCompactRunLogRecord ('  {0,-7} {1} {2,4}x  {3}' -f `$row.kind, ([TimeSpan]`$row.ticks).ToString('hh\:mm\:ss\.fff'), `$row.count, `$row.name) `$itlEndedAt
        }
        Write-ItlCompactRunLogRecord ('  {0,-7} {1}        run' -f 'total', (`$itlEndedAt - `$itlRunStartedAt).ToString('hh\:mm\:ss\.fff')) `$itlEndedAt
    } catch { [Console]::Error.WriteLine("ITL run timing table skipped: `$(`$_.Exception.Message)") }
}
# Leave through the host: [Environment]::Exit on the pipeline thread races the
# console host's shutdown and can surface 0x80131029 instead of this code.
exit `$helperExitCode
"@
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($commandText))
    $staleWarningSeconds = Get-PositiveRunnerSetting -Name "ITL_RUNNER_STATUS_STALE_WARNING_SECONDS" -Default 45
    $staleTimeoutSeconds = Get-PositiveRunnerSetting -Name "ITL_RUNNER_STATUS_STALE_TIMEOUT_SECONDS" -Default 120
    if ($staleTimeoutSeconds -le $staleWarningSeconds) {
        throw "ITL_RUNNER_STATUS_STALE_TIMEOUT_SECONDS must be greater than ITL_RUNNER_STATUS_STALE_WARNING_SECONDS."
    }
    $originalPowerShellModulePath = $env:PSModulePath
    $timeoutEnvironmentNames = @("ITL_RUNNER_EFFECTIVE_TIMEOUT_SECONDS", "ITL_RUNNER_TIMEOUT_SOURCE", "ITL_RUNNER_DEADLINE_UTC")
    $previousTimeoutEnvironment = @{}
    foreach ($name in $timeoutEnvironmentNames) {
        $previousTimeoutEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
    }
    $resetModulePathForWindowsPowerShell = [string]$PSVersionTable.PSEdition -eq "Core"
    $helperJobHandle = [IntPtr]::Zero
    try {
        [Environment]::SetEnvironmentVariable("ITL_RUNNER_EFFECTIVE_TIMEOUT_SECONDS", [string]$operationPolicy.seconds, "Process")
        [Environment]::SetEnvironmentVariable("ITL_RUNNER_TIMEOUT_SOURCE", "$($operationPolicy.source):$($operationPolicy.setting)", "Process")
        [Environment]::SetEnvironmentVariable("ITL_RUNNER_DEADLINE_UTC", $operationDeadlineUtc.ToString("o"), "Process")
        # CreateProcess inherits this process environment. Remove only the Core
        # runtime module root before launching Windows PowerShell so its
        # built-in modules (including Get-FileHash) can autoload.
        if ($resetModulePathForWindowsPowerShell) {
            . (Join-Path $PSScriptRoot 'lib/itl-powershell-environment.ps1')
            $env:PSModulePath = Get-ItlWindowsPowerShellModulePath -ModulePath $originalPowerShellModulePath
        }
        $startedHelper = Start-CompactHelperProcess -EncodedCommand $encodedCommand -WorkingDirectory $projectRoot
        $helperProcess = $startedHelper.process
        $helperJobHandle = [IntPtr]$startedHelper.jobHandle
    } finally {
        foreach ($name in $timeoutEnvironmentNames) {
            [Environment]::SetEnvironmentVariable($name, $previousTimeoutEnvironment[$name], "Process")
        }
        if ($resetModulePathForWindowsPowerShell) {
            if ($null -eq $originalPowerShellModulePath) { Remove-Item Env:PSModulePath -ErrorAction SilentlyContinue }
            else { $env:PSModulePath = $originalPowerShellModulePath }
        }
    }
    if ($null -eq $helperProcess) {
        throw "Failed to start compact ITL helper: $helperPath"
    }
    $lastProgressStage = ""
    $lastProgressLiveness = ""
    $lastProgressAt = [DateTime]::MinValue
    $reservedPhaseBudgets = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $terminalExitDeadlineUtc = [DateTime]::MinValue
    $lastHeartbeatRead = @{}
    try {
        while (-not $helperProcess.HasExited) {
            $snapshot = Get-RunnerLivenessSnapshot -StatusPath $statusPath -HelperProcessId $helperProcess.Id -NotBeforeUtc $startedAt.ToUniversalTime() -LastHeartbeatRead $lastHeartbeatRead
            $currentStatus = $snapshot.status
            $terminalStatusInFlight = [string](Get-ObjectValue -Object $currentStatus -Name "status" -Default "") -in @("succeeded", "failed", "cancelled")
            if ($terminalStatusInFlight) {
                if ($helperProcess.HasExited) { continue }
                if ($terminalExitDeadlineUtc -eq [DateTime]::MinValue) {
                    # Terminal work uses the existing bounded process-cleanup
                    # grace, still capped by the global maximum deadline.
                    $cleanupDeadlineUtc = [DateTime]::UtcNow.AddSeconds(60)
                    $terminalExitDeadlineUtc = if ($cleanupDeadlineUtc -lt $maximumDeadlineUtc) { $cleanupDeadlineUtc } else { $maximumDeadlineUtc }
                }
                if ([DateTime]::UtcNow -ge $terminalExitDeadlineUtc) {
                    $runnerFailureMessage = "RUNNER_OPERATION_TIMEOUT helper PID $($helperProcess.Id) wrote terminal status but did not exit within the bounded grace period."
                    $termination = Stop-RunnerOwnedProcessTree -Process $helperProcess -JobHandle $helperJobHandle
                    if (-not $termination.confirmed) { throw "$runnerFailureMessage Owned process tree termination was not confirmed: $($termination.error)" }
                    break
                }
                $helperProcess.WaitForExit(500) | Out-Null
                continue
            }
            $currentStage = [string](Get-ObjectValue -Object $currentStatus -Name "stage" -Default "")
            $publishedLiveness = [string](Get-ObjectValue -Object $currentStatus -Name "liveness" -Default "")
            $freshness = $snapshot.freshness
            $statusAgeSeconds = $snapshot.statusAgeSeconds
            $heartbeatAgeSeconds = $snapshot.heartbeatAgeSeconds
            $livenessAgeSeconds = $snapshot.livenessAgeSeconds
            $publishedStallRemainingSeconds = [int](Get-ObjectValue -Object $currentStatus -Name "stallTimeoutRemainingSeconds" -Default 0)
            $publishedTimeoutRemainingSeconds = [int](Get-ObjectValue -Object $currentStatus -Name "timeoutRemainingSeconds" -Default 0)
            $elapsed = [int][Math]::Floor(((Get-Date) - $startedAt).TotalSeconds)
            # The helper owns the operation-specific stall budget. A generic runner
            # watchdog must not preempt a live Designer probe before that budget can
            # expire and publish its own terminal diagnosis.
            $effectiveStaleTimeoutSeconds = if ($publishedStallRemainingSeconds -gt 0) {
                [Math]::Max($staleTimeoutSeconds, $publishedStallRemainingSeconds + $staleWarningSeconds)
            } else {
                $staleTimeoutSeconds
            }
            # Reserve a reported native phase budget once for this stage. Repeated
            # remaining-time reports cannot move the deadline on every poll.
            $phaseRemainingSeconds = [Math]::Max($publishedTimeoutRemainingSeconds, $publishedStallRemainingSeconds)
            $phaseBudgetKey = "$currentStage|$publishedLiveness|$([string](Get-ObjectValue -Object $currentStatus -Name 'probePhase' -Default ''))"
            if ($currentStage -and $phaseRemainingSeconds -gt 0 -and $reservedPhaseBudgets.Add($phaseBudgetKey)) {
                # Remaining time belongs to the published snapshot. A delayed
                # reader must not grant the phase that elapsed time a second time.
                $phaseRemainingAtReadSeconds = $phaseRemainingSeconds - [double]$freshness.ageSeconds
                $phaseDeadlineUtc = [DateTime]::UtcNow.AddSeconds($phaseRemainingAtReadSeconds)
                if ($phaseDeadlineUtc -gt $operationDeadlineUtc) {
                    $operationDeadlineUtc = if ($phaseDeadlineUtc -lt $maximumDeadlineUtc) { $phaseDeadlineUtc } else { $maximumDeadlineUtc }
                    $operationDeadlineSource = "phase-budget:$phaseBudgetKey"
                    [Console]::Error.WriteLine("ITL timeout extension: source=$operationDeadlineSource; deadlineUtc=$($operationDeadlineUtc.ToString('o')); maximumUtc=$($maximumDeadlineUtc.ToString('o'))")
                }
            }
            $effectiveOperationTimeoutSeconds = [int][Math]::Ceiling(($operationDeadlineUtc - $startedAt.ToUniversalTime()).TotalSeconds)
            $staleStatus = $currentStage -and $livenessAgeSeconds -ge $staleWarningSeconds
            $displayLiveness = if ($staleStatus) { "stale-status" } elseif ($heartbeatAgeSeconds -lt $statusAgeSeconds) { "helper-heartbeat" } else { $publishedLiveness }
            $stageChanged = $currentStage -and $currentStage -ne $lastProgressStage
            $livenessChanged = $currentStage -and $displayLiveness -ne $lastProgressLiveness
            $heartbeatDue = $currentStage -and ([DateTime]::UtcNow - $lastProgressAt).TotalSeconds -ge 30
            if ($stageChanged -or $livenessChanged -or $heartbeatDue) {
                $lastProgressStage = $currentStage
                $lastProgressLiveness = $displayLiveness
                $lastProgressAt = [DateTime]::UtcNow
                $detail = Limit-Text -Value (Get-ObjectValue -Object $currentStatus -Name "stageDetail" -Default "") -Length 300
                $publishedNoProgressSeconds = [int](Get-ObjectValue -Object $currentStatus -Name "noProgressSeconds" -Default 0)
                $noProgressSeconds = if ($staleStatus) { $publishedNoProgressSeconds + $statusAgeSeconds } else { $publishedNoProgressSeconds }
                $stallRemainingSeconds = if ($staleStatus) { [Math]::Max(0, $publishedStallRemainingSeconds - $statusAgeSeconds) } else { $publishedStallRemainingSeconds }
                $timeoutRemainingSeconds = if ($staleStatus) { [Math]::Max(0, $publishedTimeoutRemainingSeconds - $statusAgeSeconds) } else { $publishedTimeoutRemainingSeconds }
                $freshnessDetail = if ($staleStatus) { "statusAge=${statusAgeSeconds}s; freshnessSource=$($freshness.source); publishedLiveness=$publishedLiveness; " } else { "" }
                [Console]::Error.WriteLine("ITL progress: stage=$currentStage; elapsed=${elapsed}s; liveness=$displayLiveness; noProgress=${noProgressSeconds}s; stallTimeoutRemaining=${stallRemainingSeconds}s; timeoutRemaining=${timeoutRemainingSeconds}s; ${freshnessDetail}detail=$detail")
            }
            if ([DateTime]::UtcNow -ge $operationDeadlineUtc -and -not $helperProcess.HasExited) {
                $runnerFailureNoProgressSeconds = [int](Get-ObjectValue -Object $currentStatus -Name "noProgressSeconds" -Default 0) + $statusAgeSeconds
                $updatedAt = [string]$freshness.updatedAt
                $runnerFailureMessage = "RUNNER_OPERATION_TIMEOUT helper PID $($helperProcess.Id) exceeded the ${effectiveOperationTimeoutSeconds}s operation limit after ${elapsed}s at stage '$currentStage' (liveness='$publishedLiveness'; updatedAt='$updatedAt'). The runner stopped only its helper process tree."
                $termination = Stop-RunnerOwnedProcessTree -Process $helperProcess -JobHandle $helperJobHandle
                if (-not $termination.confirmed) {
                    throw "$runnerFailureMessage Helper process tree termination was not confirmed: $($termination.error)"
                }
                break
            }
            if ($currentStage -and $livenessAgeSeconds -ge $effectiveStaleTimeoutSeconds -and -not $helperProcess.HasExited) {
                # Work may have completed since the progress snapshot. Recheck
                # the same owned helper before making the stale-stop decision.
                $latest = Get-RunnerLivenessSnapshot -StatusPath $statusPath -HelperProcessId $helperProcess.Id -NotBeforeUtc $startedAt.ToUniversalTime() -LastHeartbeatRead $lastHeartbeatRead
                # An unreadable main status proves nothing; decide on a later read.
                if ($helperProcess.HasExited -or $null -eq $latest.status) { continue }
                if ($latest.ownedStatus) {
                    $latestTerminal = [string](Get-ObjectValue -Object $latest.status -Name 'status' -Default '') -in @('succeeded', 'failed', 'cancelled')
                    $latestStall = [int](Get-ObjectValue -Object $latest.status -Name 'stallTimeoutRemainingSeconds' -Default 0)
                    $latestStaleLimit = if ($latestStall -gt 0) { [Math]::Max($staleTimeoutSeconds, $latestStall + $staleWarningSeconds) } else { $staleTimeoutSeconds }
                    if ($latestTerminal -or $latest.livenessAgeSeconds -lt $latestStaleLimit) { continue }
                    $currentStatus = $latest.status
                    $freshness = $latest.freshness
                    $statusAgeSeconds = $latest.statusAgeSeconds
                    $currentStage = [string](Get-ObjectValue -Object $currentStatus -Name 'stage' -Default '')
                    $publishedLiveness = [string](Get-ObjectValue -Object $currentStatus -Name 'liveness' -Default '')
                }
                $runnerFailureNoProgressSeconds = [int](Get-ObjectValue -Object $currentStatus -Name "noProgressSeconds" -Default 0) + $statusAgeSeconds
                $updatedAt = [string]$freshness.updatedAt
                $runnerFailureMessage = "RUNNER_STATUS_STALE status.json was not updated for ${statusAgeSeconds}s (effective watchdog ${effectiveStaleTimeoutSeconds}s) while helper PID $($helperProcess.Id) reported liveness '$publishedLiveness' at stage '$currentStage' (updatedAt='$updatedAt'). The runner stopped only its helper process tree."
                $termination = Stop-RunnerOwnedProcessTree -Process $helperProcess -JobHandle $helperJobHandle
                if (-not $termination.confirmed) {
                    throw "$runnerFailureMessage Helper process tree termination was not confirmed: $($termination.error)"
                }
                break
            }
            $helperProcess.WaitForExit(500) | Out-Null
        }
        $helperProcess.WaitForExit()
        $exitCode = [int]$helperProcess.ExitCode
    } finally {
        Close-CompactHelperProcessJob -JobHandle $helperJobHandle -Process $helperProcess
        Remove-Item -LiteralPath ($statusPath + ".heartbeat") -Force -ErrorAction SilentlyContinue
    }
}

$status = Read-JsonFile -Path $statusPath
$terminalStatus = [string](Get-ObjectValue -Object $status -Name "status" -Default "")
if ($runnerFailureMessage -and $terminalStatus -in @("succeeded", "failed", "cancelled")) {
    # A still-live helper at the deadline has not completed its owned cleanup.
    $terminalStatus = "running"
    Set-ObjectValue -Object $status -Name "status" -Value "running"
}
if ($terminalStatus -notin @("succeeded", "failed", "cancelled") -and -not $windowed -and -not $runnerFailureMessage) {
    $lifecyclePath = Join-Path $projectRoot ".agent-1c\locks\lifecycle-operation.json"
    $terminalLifecycle = Get-RunnerTerminalLifecycleRecord -Path $lifecyclePath -HelperProcessId $helperProcess.Id -Action $action -ProjectRoot $projectRoot -NotBeforeUtc $startedAt.ToUniversalTime()
    if ($null -ne $terminalLifecycle) {
        $status = Restore-RunnerStatusFromTerminalLifecycle -Status $status -LifecycleRecord $terminalLifecycle -StatusPath $statusPath -LogPath $logPath -Action $action -ProjectRoot $projectRoot -StartedAt $startedAt
        $terminalStatus = [string](Get-ObjectValue -Object $status -Name "status" -Default "")
    }
}
if ($terminalStatus -eq "succeeded") {
    # A valid terminal success is authoritative over a handled native probe
    # code inherited by the PowerShell helper host.
    $exitCode = 0
} elseif ($terminalStatus -in @("failed", "cancelled") -and $exitCode -eq 0) {
    $exitCode = [Math]::Max(1, [int](Get-ObjectValue -Object $status -Name "exitCode" -Default 1))
}
if ($null -eq $status -or [string](Get-ObjectValue -Object $status -Name "status" -Default "") -notin @("succeeded", "failed", "cancelled")) {
    $now = Get-Date
    $effectiveExitCode = if ($exitCode -ne 0) { $exitCode } else { 1 }
    $previousStage = [string](Get-ObjectValue -Object $status -Name "stage" -Default "")
    # A command line split by the caller's shell fails parameter binding before
    # the helper can publish status; report it as an argument error, not an exit.
    $argumentsError = ""
    if (-not $runnerFailureMessage -and $argumentsErrorPath -and (Test-Path -LiteralPath $argumentsErrorPath -PathType Leaf)) {
        $argumentsError = ([IO.File]::ReadAllText($argumentsErrorPath, $utf8)).Trim()
    }
    $argumentsRequiredAction = if ($argumentsError) { "Repeat the command with every value passed as one named argument (-Name value); quote a value that contains spaces as a single argument." } else { "" }
    $message = if ($runnerFailureMessage) { $runnerFailureMessage } elseif ($argumentsError) { "ITL_ARGUMENTS_INVALID agent-1c.ps1 rejected its arguments before starting: $argumentsError $argumentsRequiredAction Log: $logPath" } else { "ITL helper exited with code $exitCode before writing a terminal status. Log: $logPath" }
    $operationTimedOut = [string]$runnerFailureMessage -like "RUNNER_OPERATION_TIMEOUT*"
    $runnerStage = if ($operationTimedOut) { "runner.operation-timeout" } elseif ($runnerFailureMessage) { "runner.status-stale" } elseif ($argumentsError) { "runner.arguments-invalid" } else { "runner.helper-exited" }
    $runnerErrorCode = if ($operationTimedOut) { "LIFECYCLE_OPERATION_TIMEOUT" } elseif ($runnerFailureMessage) { "LIFECYCLE_OPERATION_STATUS_STALE" } elseif ($argumentsError) { "LIFECYCLE_OPERATION_ARGUMENTS_INVALID" } else { "LIFECYCLE_OPERATION_HELPER_EXITED" }
    if (-not $windowed) {
        $lifecyclePath = Join-Path $projectRoot ".agent-1c\locks\lifecycle-operation.json"
        $lifecycleRecord = Get-RunnerOwnedLifecycleRecord -Path $lifecyclePath -HelperProcessId $helperProcess.Id -Action $action -ProjectRoot $projectRoot
        if ($null -ne $lifecycleRecord) {
            $evidenceResult = Get-InterruptedVanessaRunEvidence -LifecycleRecord $lifecycleRecord -RunStatus $status -HelperProcessId $helperProcess.Id -ProjectRoot $projectRoot
            if ($evidenceResult.present -and $evidenceResult.valid) {
                $recovery = Invoke-InterruptedVanessaRunRecovery -HelperPath $helperPath -ProjectRoot $projectRoot -EvidenceResult $evidenceResult -LogPath $logPath
                $message += if ($recovery.succeeded) {
                    " Exact interrupted Vanessa process cleanup succeeded."
                } else {
                    " Exact interrupted Vanessa process cleanup failed with code $($recovery.exitCode); broad cleanup was not attempted."
                }
            } elseif ($evidenceResult.present) {
                $message += " Interrupted Vanessa cleanup was not attempted because $($evidenceResult.reason); broad cleanup was not attempted."
            }
            Complete-RunnerOwnedLifecycleRecord -Path $lifecyclePath -Record $lifecycleRecord -ExitCode $effectiveExitCode -Message $message -Phase $runnerStage -ErrorCode $runnerErrorCode
        }
    }
    $detail = if ($previousStage) { "$message Last recorded stage: $previousStage." } else { $message }
    if ($null -eq $status) {
        $status = [pscustomobject][ordered]@{
            schemaVersion = 1
            action = $action
            projectRoot = $projectRoot
            # Preserve the owned helper even if it exits before its first status.
            pid = $(if (-not $windowed) { [int]$helperProcess.Id } else { 0 })
            launcherPid = 0
            startedAt = $startedAt.ToString("o")
            lastLogPath = ""
            runLogPath = $logPath
        }
    }
    Set-ObjectValue -Object $status -Name "schemaVersion" -Value 1
    Set-ObjectValue -Object $status -Name "status" -Value "failed"
    Set-ObjectValue -Object $status -Name "operationTimeoutSeconds" -Value ([int][Math]::Ceiling(($operationDeadlineUtc - $startedAt.ToUniversalTime()).TotalSeconds))
    Set-ObjectValue -Object $status -Name "operationTimeoutSource" -Value $operationDeadlineSource
    Set-ObjectValue -Object $status -Name "operationDeadlineUtc" -Value $operationDeadlineUtc.ToString("o")
    Set-ObjectValue -Object $status -Name "action" -Value $action
    Set-ObjectValue -Object $status -Name "updatedAt" -Value $now.ToString("o")
    Set-ObjectValue -Object $status -Name "finishedAt" -Value $now.ToString("o")
    Set-ObjectValue -Object $status -Name "exitCode" -Value $effectiveExitCode
    Set-ObjectValue -Object $status -Name "runLogPath" -Value $logPath
    Set-ObjectValue -Object $status -Name "errorMessage" -Value $message
    Set-ObjectValue -Object $status -Name "errorCode" -Value $runnerErrorCode
    Set-ObjectValue -Object $status -Name "errorCategory" -Value "runner"
    Set-ObjectValue -Object $status -Name "requiredAction" -Value $argumentsRequiredAction
    Set-ObjectValue -Object $status -Name "blockerRequiresUserDecision" -Value $false
    Set-ObjectValue -Object $status -Name "blockerRetryOriginalCommand" -Value $false
    Set-ObjectValue -Object $status -Name "stage" -Value $runnerStage
    Set-ObjectValue -Object $status -Name "stageDetail" -Value $detail
    if ($runnerFailureMessage) {
        $failedLiveness = if ($operationTimedOut) { "failed-operation-timeout" } else { "failed-stale-status" }
        Set-ObjectValue -Object $status -Name "liveness" -Value $failedLiveness
        Set-ObjectValue -Object $status -Name "noProgressSeconds" -Value $runnerFailureNoProgressSeconds
        Set-ObjectValue -Object $status -Name "stallTimeoutRemainingSeconds" -Value 0
        Set-ObjectValue -Object $status -Name "timeoutRemainingSeconds" -Value 0
    }
    $exitCode = $effectiveExitCode
}
$errorText = Limit-Text -Value (Get-ObjectValue -Object $status -Name "errorMessage" -Default "") -Length 1400
$errorCategory = [string](Get-ObjectValue -Object $status -Name "errorCategory" -Default "")
$requiredAction = [string](Get-ObjectValue -Object $status -Name "requiredAction" -Default "")
$blockerClassification = [string](Get-ObjectValue -Object $status -Name "blockerClassification" -Default "")
$blockerRequiresUserDecision = [bool](Get-ObjectValue -Object $status -Name "blockerRequiresUserDecision" -Default $false)
$blockerRetryOriginalCommand = [bool](Get-ObjectValue -Object $status -Name "blockerRetryOriginalCommand" -Default $false)
$blockerAction = Get-ObjectValue -Object $status -Name "blockerAction" -Default $null
$blockerOwner = Get-ObjectValue -Object $status -Name "blockerOwner" -Default $null
$recoveryStatus = [string](Get-ObjectValue -Object $status -Name "recoveryStatus" -Default "")
$ownedProcessesStopped = @((Get-ObjectValue -Object $status -Name "ownedProcessesStopped" -Default @()))
$foreignProcessesStopped = @((Get-ObjectValue -Object $status -Name "foreignProcessesStopped" -Default @()))
$databaseReleased = [bool](Get-ObjectValue -Object $status -Name "databaseReleased" -Default $false)
$retryOriginalCommand = [bool](Get-ObjectValue -Object $status -Name "retryOriginalCommand" -Default $false)
$devBranch = [string](Get-ObjectValue -Object $status -Name "devBranch" -Default "")
$worktreePath = [string](Get-ObjectValue -Object $status -Name "worktreePath" -Default "")
$extensionInitializationStatus = [string](Get-ObjectValue -Object $status -Name "extensionInitializationStatus" -Default "")
$userReport = [string](Get-ObjectValue -Object $status -Name "userReport" -Default "")
$resultPath = [string](Get-ObjectValue -Object $status -Name "resultPath" -Default "")
$resultManifestPath = [string](Get-ObjectValue -Object $status -Name "resultManifestPath" -Default "")
$sourceIntegrityReportPath = [string](Get-ObjectValue -Object $status -Name "sourceIntegrityReportPath" -Default "")
$logTail = ""
if ($exitCode -ne 0 -and (Test-Path -LiteralPath $logPath -PathType Leaf)) {
    $logTail = ((Get-Content -LiteralPath $logPath -Tail 80 -Encoding UTF8 -ErrorAction SilentlyContinue) -join [Environment]::NewLine)
}
$confirmationRequired = $false
$nextAction = if ($exitCode -eq 0 -and $requiredAction) {
    $requiredAction
} elseif ($exitCode -eq 0) {
    "none"
} elseif ($requiredAction) {
    $requiredAction
} elseif ($errorCategory -eq "runner") {
    "Read only the last 80 lines of console.log and address the reported runner failure."
} elseif ($errorCategory) {
    "/itl-verify-fix"
} else {
    "Read only the last 80 lines of console.log and address the reported failure."
}
$artifacts = [System.Collections.Generic.List[string]]::new()
foreach ($candidate in @($resultPath, $resultManifestPath, $sourceIntegrityReportPath, (Get-ObjectValue -Object $status -Name "lastLogPath" -Default ""), $logPath, $statusPath)) {
    if ($candidate -and -not $artifacts.Contains([string]$candidate)) { $artifacts.Add([string]$candidate) }
}

$summary = [ordered]@{
    action = $action
    status = [string]$status.status
    stage = Limit-Text -Value $status.stage -Length 240
    stageDetail = Limit-Text -Value $status.stageDetail -Length 800
    confirmationRequired = $confirmationRequired
    nextAction = $nextAction
    artifacts = @($artifacts)
    error = $errorText
    errorCategory = $errorCategory
    requiredAction = $requiredAction
    blockerClassification = $blockerClassification
    blockerRequiresUserDecision = $blockerRequiresUserDecision
    blockerRetryOriginalCommand = $blockerRetryOriginalCommand
    blockerAction = $blockerAction
    blockerOwner = $blockerOwner
    recoveryStatus = $recoveryStatus
    ownedProcessesStopped = @($ownedProcessesStopped)
    foreignProcessesStopped = @($foreignProcessesStopped)
    databaseReleased = $databaseReleased
    retryOriginalCommand = $retryOriginalCommand
    refreshMasterCommit = [string](Get-ObjectValue -Object $status -Name "refreshMasterCommit" -Default "")
    devBranch = $devBranch
    worktreePath = $worktreePath
    extensionInitializationStatus = $extensionInitializationStatus
    userReport = $userReport
    resultPath = $resultPath
    resultManifestPath = $resultManifestPath
    sourceIntegrityReportPath = $sourceIntegrityReportPath
    responseStyle = $responseStyle
    liveness = [string](Get-ObjectValue -Object $status -Name "liveness" -Default "")
    noProgressSeconds = [int](Get-ObjectValue -Object $status -Name "noProgressSeconds" -Default 0)
    timeoutRemainingSeconds = [int](Get-ObjectValue -Object $status -Name "timeoutRemainingSeconds" -Default 0)
    ownedProcessIds = @((Get-ObjectValue -Object $status -Name "ownedProcessIds" -Default @()))
    cpuDeltaMilliseconds = [int](Get-ObjectValue -Object $status -Name "cpuDeltaMilliseconds" -Default 0)
    workingSetMb = [int](Get-ObjectValue -Object $status -Name "workingSetMb" -Default 0)
    logGrowthBytes = [int64](Get-ObjectValue -Object $status -Name "logGrowthBytes" -Default 0)
    logPath = $logPath
    statusPath = $statusPath
}

foreach ($property in @($summary.Keys)) {
    $status | Add-Member -NotePropertyName $property -NotePropertyValue $summary[$property] -Force
}
[System.IO.File]::WriteAllText($statusPath, (($status | ConvertTo-Json -Depth 8) + [Environment]::NewLine), $utf8)
$summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
$userReportOmitted = $false
$userReportPath = ""
$userReportSource = "inline"
$blockerActionOmitted = $false
$blockerActionPath = ""
if ($summaryText.Length -gt 4000) {
    $summary.error = Limit-Text -Value $summary.error -Length 400
    $summary.stageDetail = Limit-Text -Value $summary.stageDetail -Length 300
    if ($summary.userReport) {
        $userReportOmitted = $true
        $userReportPath = Resolve-NormalizedPath -Path (Join-Path $runDirectory "user-report.md")
        $userReportSource = "file"
        try {
            Write-TextFileAtomic -Path $userReportPath -Value $userReport
        } catch {
            # status.json already contains the complete report. Keep the helper's
            # semantic result and expose that authoritative fallback instead of
            # turning a completed operation into a transport failure.
            $userReportPath = Resolve-NormalizedPath -Path $statusPath
            $userReportSource = "status-json"
        }
        $summary.userReport = ""
        $summary["userReportOmitted"] = $true
        $summary["userReportPath"] = $userReportPath
        $summary["userReportSource"] = $userReportSource
        $summary["userReportLength"] = $userReport.Length
        $summary.artifacts = @(
            @($resultPath, $resultManifestPath, $userReportPath, $statusPath) |
                Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
                Select-Object -Unique
        )
    }
    $summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
}
if ($summaryText.Length -gt 4000) {
    $summary = [ordered]@{
        action = Limit-Text -Value $action -Length 120
        status = Limit-Text -Value $status.status -Length 40
        stage = Limit-Text -Value $status.stage -Length 160
        confirmationRequired = $confirmationRequired
        nextAction = Limit-Text -Value $nextAction -Length 400
        error = Limit-Text -Value $errorText -Length 400
        errorCategory = Limit-Text -Value $errorCategory -Length 120
        requiredAction = Limit-Text -Value $requiredAction -Length 400
        blockerClassification = Limit-Text -Value $blockerClassification -Length 120
        blockerRequiresUserDecision = $blockerRequiresUserDecision
        blockerRetryOriginalCommand = $blockerRetryOriginalCommand
        blockerAction = $blockerAction
        blockerOwner = $blockerOwner
        recoveryStatus = $recoveryStatus
        ownedProcessesStopped = @($ownedProcessesStopped)
        foreignProcessesStopped = @($foreignProcessesStopped)
        databaseReleased = $databaseReleased
        retryOriginalCommand = $retryOriginalCommand
        refreshMasterCommit = [string](Get-ObjectValue -Object $status -Name "refreshMasterCommit" -Default "")
        userReport = ""
        userReportOmitted = $userReportOmitted
        userReportPath = $userReportPath
        userReportSource = $userReportSource
        userReportLength = $userReport.Length
        resultPath = $resultPath
        resultManifestPath = $resultManifestPath
        sourceIntegrityReportPath = $sourceIntegrityReportPath
        responseStyle = $responseStyle
        logPath = $logPath
        statusPath = $statusPath
    }
    $summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
}
if ($summaryText.Length -gt 4000) {
    $summary = [ordered]@{
        action = Limit-Text -Value $action -Length 80
        status = Limit-Text -Value $status.status -Length 40
        nextAction = Limit-Text -Value $nextAction -Length 240
        error = Limit-Text -Value $errorText -Length 240
        errorCategory = Limit-Text -Value $errorCategory -Length 120
        requiredAction = Limit-Text -Value $requiredAction -Length 240
        blockerClassification = Limit-Text -Value $blockerClassification -Length 120
        blockerRequiresUserDecision = $blockerRequiresUserDecision
        blockerRetryOriginalCommand = $blockerRetryOriginalCommand
        blockerAction = $blockerAction
        recoveryStatus = $recoveryStatus
        ownedProcessesStopped = @($ownedProcessesStopped)
        foreignProcessesStopped = @($foreignProcessesStopped)
        databaseReleased = $databaseReleased
        retryOriginalCommand = $retryOriginalCommand
        userReportOmitted = $userReportOmitted
        userReportPath = $userReportPath
        userReportSource = $userReportSource
        userReportLength = $userReport.Length
        sourceIntegrityReportPath = $sourceIntegrityReportPath
        statusPath = $statusPath
    }
    $summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
    if ($summaryText.Length -gt 4000 -and $null -ne $blockerAction) {
        # A user decision may carry a complete choice list. Move it whole to a
        # file instead of letting the last level drop the blocker it belongs to.
        $blockerActionOmitted = $true
        $blockerActionPath = Resolve-NormalizedPath -Path (Join-Path $runDirectory "blocker-action.json")
        try {
            Write-JsonFileAtomic -Path $blockerActionPath -Value $blockerAction
        } catch {
            # status.json already holds the complete blockerAction property.
            $blockerActionPath = Resolve-NormalizedPath -Path $statusPath
        }
        $summary.blockerAction = $null
        $summary["blockerActionOmitted"] = $true
        $summary["blockerActionPath"] = $blockerActionPath
        $summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
    }
}
if ($summaryText.Length -gt 4000) {
    $summary = if ($userReportOmitted) {
        [ordered]@{
            status = Limit-Text -Value $status.status -Length 40
            userReportOmitted = $true
            userReportPath = $userReportPath
            userReportSource = $userReportSource
            userReportLength = $userReport.Length
        }
    } else {
        [ordered]@{
            status = Limit-Text -Value $status.status -Length 40
            statusPath = $statusPath
        }
    }
    if ($blockerClassification) {
        # The agent cannot continue a blocker it cannot see; these few fields
        # stay in every level while large content stays in its file.
        $summary["requiredAction"] = Limit-Text -Value $requiredAction -Length 240
        $summary["blockerClassification"] = Limit-Text -Value $blockerClassification -Length 120
        $summary["blockerRequiresUserDecision"] = $blockerRequiresUserDecision
        $summary["blockerActionOmitted"] = $blockerActionOmitted
        $summary["blockerActionPath"] = $blockerActionPath
        $summary["statusPath"] = $statusPath
    }
    $summaryText = $summary | ConvertTo-Json -Depth 8 -Compress
}
if ($blockerActionOmitted) {
    try {
        Set-ObjectValue -Object $status -Name "blockerActionOmitted" -Value $true
        Set-ObjectValue -Object $status -Name "blockerActionPath" -Value $blockerActionPath
        Write-JsonFileAtomic -Path $statusPath -Value $status
    } catch {
        [Console]::Error.WriteLine("ITL compact summary warning: could not add blocker action artifact metadata to status.json: $($_.Exception.Message)")
    }
}
if ($userReportOmitted) {
    try {
        Set-ObjectValue -Object $status -Name "userReportOmitted" -Value $true
        Set-ObjectValue -Object $status -Name "userReportPath" -Value $userReportPath
        Set-ObjectValue -Object $status -Name "userReportSource" -Value $userReportSource
        Set-ObjectValue -Object $status -Name "userReportLength" -Value $userReport.Length
        Write-JsonFileAtomic -Path $statusPath -Value $status
    } catch {
        [Console]::Error.WriteLine("ITL compact summary warning: could not add user report artifact metadata to status.json: $($_.Exception.Message)")
    }
}
Write-Output $summaryText
# Return through the PowerShell host so a calling script can finish its finally
# blocks. Forced CLR shutdown can also replace the intended cancellation code.
exit $exitCode
