Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
. (Join-Path $PSScriptRoot "lib\itl-runner-timeout.ps1")

$ProjectRoot = (Get-Location).Path
$HelperPath = ""
$PollIntervalMilliseconds = 1000
$StatusStartTimeoutSeconds = 30
$MaxWaitSeconds = $null
$KeepWindowOnFailure = $false
# The external window is for the user. An unattended caller passes -WindowStyle Hidden;
# a gate sets ITL_AGENT_WINDOW_STYLE=Hidden once for every launcher its stands start.
$WindowStyle = "Normal"
if ($env:ITL_AGENT_WINDOW_STYLE -in @("Normal", "Minimized", "Hidden")) { $WindowStyle = $env:ITL_AGENT_WINDOW_STYLE }
$AgentArgs = @()
$GitIndexLockPath = ""
$GitIndexLockPreExisted = $false

function Read-RequiredLauncherValue {
    param(
        [string[]]$Values,
        [int]$Index,
        [string]$Name
    )

    $nextIndex = $Index + 1
    if ($nextIndex -ge $Values.Count) {
        throw "Missing value for launcher parameter: $Name"
    }
    return [pscustomobject]@{
        index = $nextIndex
        value = [string]$Values[$nextIndex]
    }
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

$rawArgs = @($args)
:parseArgs for ($i = 0; $i -lt $rawArgs.Count; $i++) {
    $arg = [string]$rawArgs[$i]
    if ($arg -eq "--") {
        if (($i + 1) -lt $rawArgs.Count) {
            $AgentArgs = @($rawArgs[($i + 1)..($rawArgs.Count - 1)])
        }
        break parseArgs
    }

    switch ($arg.ToLowerInvariant()) {
        "-projectroot" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            $ProjectRoot = $value.value
            $i = $value.index
            continue
        }
        "-helperpath" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            $HelperPath = $value.value
            $i = $value.index
            continue
        }
        "-pollintervalmilliseconds" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            $PollIntervalMilliseconds = [int]$value.value
            $i = $value.index
            continue
        }
        "-statusstarttimeoutseconds" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            $StatusStartTimeoutSeconds = [int]$value.value
            $i = $value.index
            continue
        }
        "-maxwaitseconds" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            $MaxWaitSeconds = [int]$value.value
            $i = $value.index
            continue
        }
        "-keepwindowonfailure" {
            $KeepWindowOnFailure = $true
            continue
        }
        "-windowstyle" {
            $value = Read-RequiredLauncherValue -Values $rawArgs -Index $i -Name $arg
            if ($value.value -notin @("Normal", "Minimized", "Hidden")) {
                throw "Launcher -WindowStyle must be Normal, Minimized or Hidden. Actual: $($value.value)"
            }
            $WindowStyle = $value.value
            $i = $value.index
            continue
        }
        default {
            $AgentArgs = @($rawArgs[$i..($rawArgs.Count - 1)])
            break parseArgs
        }
    }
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

function ConvertTo-PowerShellLiteral {
    param([AllowNull()][string]$Value)

    if ($null -eq $Value) {
        return "''"
    }
    return "'" + ($Value -replace "'", "''") + "'"
}

function ConvertTo-PowerShellArgumentToken {
    param([AllowNull()][string]$Value)

    if ($Value -and $Value -match '^-[A-Za-z][A-Za-z0-9-]*$') {
        return $Value
    }
    return ConvertTo-PowerShellLiteral $Value
}

function Read-RunStatus {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $null
    }

    try {
        return ([System.IO.File]::ReadAllText($Path, $utf8) | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Get-RunStatusProperty {
    param(
        [AllowNull()][object]$Status,
        [string]$Name,
        [AllowNull()][object]$Default = $null
    )

    if ($null -eq $Status) {
        return $Default
    }

    $property = $Status.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $Default
    }

    if ($null -eq $property.Value) {
        return $Default
    }

    return $property.Value
}

function ConvertTo-IntOrDefault {
    param(
        [AllowNull()][object]$Value,
        [int]$Default = 0
    )

    if ($null -eq $Value) {
        return $Default
    }

    $text = ([string]$Value).Trim()
    if ($text -notmatch '^-?\d+$') {
        return $Default
    }

    try {
        return [int]$text
    } catch {
        return $Default
    }
}

function Get-AgentAction {
    for ($i = 0; $i -lt $AgentArgs.Count; $i++) {
        if ([string]$AgentArgs[$i] -ieq "-Action" -and ($i + 1) -lt $AgentArgs.Count) {
            return [string]$AgentArgs[$i + 1]
        }
    }

    return ""
}

function Get-AgentArgumentValue {
    param(
        [string]$Name,
        [string]$Default = ""
    )

    for ($i = 0; $i -lt $script:AgentArgs.Count; $i++) {
        if ([string]$script:AgentArgs[$i] -ieq "-$Name" -and ($i + 1) -lt $script:AgentArgs.Count) {
            return [string]$script:AgentArgs[$i + 1]
        }
    }
    return $Default
}

function Set-AgentArgumentValue {
    param(
        [string]$Name,
        [string]$Value
    )

    $updated = [System.Collections.Generic.List[string]]::new()
    $replaced = $false
    for ($i = 0; $i -lt $script:AgentArgs.Count; $i++) {
        $item = [string]$script:AgentArgs[$i]
        if ($item -ieq "-$Name") {
            if (-not $replaced) {
                $updated.Add("-$Name") | Out-Null
                $updated.Add($Value) | Out-Null
                $replaced = $true
            }
            if (($i + 1) -lt $script:AgentArgs.Count) {
                $i++
            }
            continue
        }
        $updated.Add($item) | Out-Null
    }
    if (-not $replaced) {
        $updated.Add("-$Name") | Out-Null
        $updated.Add($Value) | Out-Null
    }
    $script:AgentArgs = [string[]]$updated.ToArray()
}

function Test-RecordedProcessRunning {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return $false
    }
    try {
        $process = Get-Process -Id $ProcessId -ErrorAction Stop
        return ($null -ne $process -and -not $process.HasExited)
    } catch {
        return $false
    }
}

function Test-ProjectGitProcessRunning {
    try {
        $rootNeedle = $projectRootFull.Replace('/', '\').TrimEnd('\').ToLowerInvariant()
        $hasUninspectableGit = $false
        foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name = 'git.exe'" -ErrorAction Stop)) {
            $commandLine = [string]$process.CommandLine
            if ([string]::IsNullOrWhiteSpace($commandLine)) {
                $hasUninspectableGit = $true
                continue
            }
            if ($commandLine -and $commandLine.Replace('/', '\').ToLowerInvariant().Contains($rootNeedle)) {
                return $true
            }
        }
        return $hasUninspectableGit
    } catch {
        return [bool](Get-Process -Name "git" -ErrorAction SilentlyContinue | Select-Object -First 1)
    }
}

function Test-RunTimestampOrder {
    param([object]$Status)

    $started = [DateTimeOffset]::MinValue
    $updated = [DateTimeOffset]::MinValue
    $finished = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse([string](Get-RunStatusProperty -Status $Status -Name "startedAt" -Default ""), [ref]$started)) {
        return $false
    }
    if (-not [DateTimeOffset]::TryParse([string](Get-RunStatusProperty -Status $Status -Name "updatedAt" -Default ""), [ref]$updated)) {
        return $false
    }
    if (-not [DateTimeOffset]::TryParse([string](Get-RunStatusProperty -Status $Status -Name "finishedAt" -Default ""), [ref]$finished)) {
        return $false
    }
    return ($started -le $updated -and $updated -le $finished)
}

function Test-InitRunSucceededValid {
    param([object]$Status)

    if ([string](Get-RunStatusProperty -Status $Status -Name "status" -Default "") -ne "succeeded") {
        return $false
    }
    if ((ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $Status -Name "exitCode" -Default -1) -Default -1) -ne 0) {
        return $false
    }
    if ([string](Get-RunStatusProperty -Status $Status -Name "stage" -Default "") -ne "init.complete") {
        return $false
    }
    $recordedRoot = Resolve-Agent1cFullPath -Path ([string](Get-RunStatusProperty -Status $Status -Name "projectRoot" -Default ""))
    if ($recordedRoot -ne $projectRootFull) {
        return $false
    }
    return (Test-RunTimestampOrder -Status $Status)
}

function Get-LatestInitRunRecord {
    foreach ($directory in @(Get-ChildItem -LiteralPath $runsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
        $candidatePath = Join-Path $directory.FullName "status.json"
        $candidate = Read-RunStatus -Path $candidatePath
        if ($null -ne $candidate -and [string](Get-RunStatusProperty -Status $candidate -Name "action" -Default "") -eq "init-project") {
            return [pscustomobject]@{
                path = $candidatePath
                status = $candidate
            }
        }
    }
    return $null
}

function Set-ObjectProperty {
    param(
        [object]$Object,
        [string]$Name,
        [AllowNull()][object]$Value
    )

    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Invoke-OrphanedRunGitIndexLockCleanup {
    param([object]$Status)

    $lockPath = Get-GitIndexLockPath
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return ""
    }
    $preExistingProperty = $Status.PSObject.Properties["gitIndexLockPreExisted"]
    if ($null -eq $preExistingProperty) {
        return "Git index lock ownership is unknown for the interrupted run and it was left in place: $lockPath"
    }
    if ([bool]$preExistingProperty.Value) {
        return "Git index lock existed before the interrupted run and it was left in place: $lockPath"
    }
    $helperPid = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $Status -Name "pid" -Default 0) -Default 0
    $lastProcessId = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $Status -Name "lastProcessId" -Default 0) -Default 0
    if ((Test-RecordedProcessRunning -ProcessId $helperPid) -or (Test-RecordedProcessRunning -ProcessId $lastProcessId) -or (Test-ProjectGitProcessRunning)) {
        return "Git index lock remains because a process related to the interrupted run may still be active: $lockPath"
    }
    try {
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
        return "Removed Git index lock owned by the interrupted initialization run: $lockPath"
    } catch {
        return "Git index lock cleanup failed for '$lockPath': $($_.Exception.Message)"
    }
}

function Close-InitRunAsOrphaned {
    param(
        [string]$Path,
        [object]$Status,
        [string]$Reason
    )

    $now = Get-Date
    $resumeStage = [string](Get-RunStatusProperty -Status $Status -Name "resumeStage" -Default (Get-RunStatusProperty -Status $Status -Name "stage" -Default "init.prepare"))
    $cleanupMessage = Invoke-OrphanedRunGitIndexLockCleanup -Status $Status
    $message = $Reason
    if ($cleanupMessage) {
        $message = "$message $cleanupMessage"
    }
    Set-ObjectProperty -Object $Status -Name "schemaVersion" -Value 1
    Set-ObjectProperty -Object $Status -Name "status" -Value "failed"
    Set-ObjectProperty -Object $Status -Name "projectRoot" -Value $projectRootFull
    Set-ObjectProperty -Object $Status -Name "launcherPid" -Value $PID
    Set-ObjectProperty -Object $Status -Name "updatedAt" -Value $now.ToString("o")
    Set-ObjectProperty -Object $Status -Name "finishedAt" -Value $now.ToString("o")
    Set-ObjectProperty -Object $Status -Name "exitCode" -Value 125
    Set-ObjectProperty -Object $Status -Name "errorMessage" -Value $message
    Set-ObjectProperty -Object $Status -Name "stage" -Value "launcher.orphaned"
    Set-ObjectProperty -Object $Status -Name "stageDetail" -Value $Reason
    Set-ObjectProperty -Object $Status -Name "resumeStage" -Value $resumeStage
    Set-ObjectProperty -Object $Status -Name "recoveryReason" -Value $Reason
    [System.IO.File]::WriteAllText($Path, (($Status | ConvertTo-Json -Depth 8) + [Environment]::NewLine), $utf8)
    return $message
}

function Enable-InterruptedInitRecovery {
    if ((Get-AgentAction) -ne "init-project") {
        return
    }
    # A standalone init is repeatable as is; resume belongs to the 1C stages.
    if ((Get-AgentArgumentValue -Name "InitMode") -eq "standalone") {
        return
    }

    $latest = Get-LatestInitRunRecord
    if ($null -eq $latest -or (Test-InitRunSucceededValid -Status $latest.status)) {
        return
    }

    $statusName = [string](Get-RunStatusProperty -Status $latest.status -Name "status" -Default "")
    $stage = [string](Get-RunStatusProperty -Status $latest.status -Name "stage" -Default "")
    $recoverable = $statusName -eq "running" -or $statusName -eq "succeeded" -or ($statusName -eq "failed" -and ($stage -like "init.*" -or $stage -like "launcher.*"))
    if (-not $recoverable) {
        return
    }
    if (-not (Test-Path -LiteralPath (Join-Path $projectRootFull ".agent-1c\project.json") -PathType Leaf) -or -not (Test-Path -LiteralPath (Join-Path $projectRootFull ".dev.env") -PathType Leaf)) {
        Write-Host "Interrupted init has no complete saved settings; the wizard will start again."
        return
    }
    if ($statusName -eq "running") {
        $helperPid = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $latest.status -Name "pid" -Default 0) -Default 0
        $lastProcessId = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $latest.status -Name "lastProcessId" -Default 0) -Default 0
        if ((Test-RecordedProcessRunning -ProcessId $helperPid) -or (Test-RecordedProcessRunning -ProcessId $lastProcessId)) {
            throw "Initialization is already running for '$projectRootFull'. Wait for the active helper before starting another bootstrap."
        }
    }

    $reason = "The previous monitored initialization did not produce a valid terminal success and was marked orphaned."
    $message = Close-InitRunAsOrphaned -Path $latest.path -Status $latest.status -Reason $reason
    Write-Host $message
    Set-AgentArgumentValue -Name "InitMode" -Value "resume"
    Set-AgentArgumentValue -Name "ResumeRunStatusPath" -Value $latest.path
    Set-AgentArgumentValue -Name "RecoveryReason" -Value $reason
}

function Get-GitIndexLockPath {
    $gitPath = Join-Path $projectRootFull ".git"
    if (Test-Path -LiteralPath $gitPath -PathType Leaf -ErrorAction SilentlyContinue) {
        try {
            $firstLine = [System.IO.File]::ReadLines($gitPath) | Select-Object -First 1
            if ($firstLine -match '^gitdir:\s*(.+)$') {
                $gitDir = $matches[1].Trim()
                if (-not [System.IO.Path]::IsPathRooted($gitDir)) {
                    $gitDir = Resolve-Agent1cFullPath -Path (Join-Path $projectRootFull $gitDir)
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

function Remove-CancelledRunArtifacts {
    $resolvedRunDirectory = Resolve-Agent1cFullPath -Path $runDir
    $resolvedRunsRoot = Resolve-Agent1cFullPath -Path $runsRoot
    $expectedPrefix = $resolvedRunsRoot.TrimEnd('\') + "\"
    if (-not $resolvedRunDirectory.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to remove cancelled run artifacts outside the current runs root: $resolvedRunDirectory"
    }

    if (Test-Path -LiteralPath $resolvedRunDirectory -PathType Container -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $resolvedRunDirectory -Recurse -Force -ErrorAction Stop
    }
    if (-not $script:RunsRootPreExisted -and
        (Test-Path -LiteralPath $resolvedRunsRoot -PathType Container -ErrorAction SilentlyContinue) -and
        @(Get-ChildItem -LiteralPath $resolvedRunsRoot -Force -ErrorAction Stop).Count -eq 0) {
        Remove-Item -LiteralPath $resolvedRunsRoot -Force -ErrorAction Stop
    }
    $agentRoot = Split-Path -Parent $resolvedRunsRoot
    if (-not $script:AgentRootPreExisted -and
        (Test-Path -LiteralPath $agentRoot -PathType Container -ErrorAction SilentlyContinue) -and
        @(Get-ChildItem -LiteralPath $agentRoot -Force -ErrorAction Stop).Count -eq 0) {
        Remove-Item -LiteralPath $agentRoot -Force -ErrorAction Stop
    }
}

function Test-GitProcessRunning {
    return [bool](Get-Process -Name "git" -ErrorAction SilentlyContinue | Select-Object -First 1)
}

function Invoke-LauncherGitIndexLockCleanup {
    $lockPath = Get-GitIndexLockPath
    if (-not $lockPath -or -not (Test-Path -LiteralPath $lockPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return ""
    }

    if ($script:GitIndexLockPreExisted) {
        return "Git index lock was present before this launcher run and was left in place: $lockPath. Close active Git processes and remove it manually only if it is stale."
    }

    if (Test-GitProcessRunning) {
        return "Git index lock remains because git.exe is still running: $lockPath. Wait for Git to finish, then remove it manually only if it is stale."
    }

    try {
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
        return "Removed Git index lock created during this failed launcher run: $lockPath"
    } catch {
        return "Git index lock cleanup failed for '$lockPath': $($_.Exception.Message). Close active Git processes and remove it manually only if it is stale."
    }
}

function Write-LauncherRunStatus {
    param(
        [ValidateSet("succeeded", "failed")]
        [string]$Status,
        [int]$ExitCode,
        [string]$ErrorMessage,
        [string]$Stage,
        [string]$StageDetail,
        [AllowNull()][object]$ExistingStatus = $null,
        [int]$HelperProcessId = 0,
        [string]$ErrorCode = "",
        [string]$RequiredAction = ""
    )

    $now = Get-Date
    $startedAtText = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "startedAt" -Default $startedAt.ToString("o"))
    $action = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "action" -Default (Get-AgentAction))
    $lastLogPath = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "lastLogPath" -Default "")
    $lastProcessId = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $ExistingStatus -Name "lastProcessId" -Default 0) -Default 0
    $lastProcessTimedOut = [bool](Get-RunStatusProperty -Status $ExistingStatus -Name "lastProcessTimedOut" -Default $false)
    $resumeStage = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "resumeStage" -Default (Get-RunStatusProperty -Status $ExistingStatus -Name "stage" -Default ""))
    $resumedFrom = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "resumedFrom" -Default (Get-AgentArgumentValue -Name "ResumeRunStatusPath"))
    $recoveryReason = [string](Get-RunStatusProperty -Status $ExistingStatus -Name "recoveryReason" -Default (Get-AgentArgumentValue -Name "RecoveryReason"))
    $gitIndexLockPreExisted = [bool](Get-RunStatusProperty -Status $ExistingStatus -Name "gitIndexLockPreExisted" -Default $script:GitIndexLockPreExisted)

    $pidValue = ConvertTo-IntOrDefault -Value (Get-RunStatusProperty -Status $ExistingStatus -Name "pid" -Default $HelperProcessId) -Default $HelperProcessId
    if ($pidValue -eq 0) {
        $pidValue = $PID
    }

    $payload = [ordered]@{
        schemaVersion = 1
        status = $Status
        action = $action
        projectRoot = $projectRootFull
        pid = $pidValue
        launcherPid = $PID
        startedAt = $startedAtText
        updatedAt = $now.ToString("o")
        operationTimeoutSeconds = $MaxWaitSeconds
        operationTimeoutSource = "$($operationPolicy.source):$($operationPolicy.setting)"
        operationDeadlineUtc = $(if ($null -ne $operationDeadlineUtc) { $operationDeadlineUtc.ToString("o") } else { "" })
        finishedAt = $now.ToString("o")
        exitCode = $ExitCode
        lastLogPath = $lastLogPath
        runLogPath = $logPath
        errorMessage = $ErrorMessage
        stage = $Stage
        stageDetail = $StageDetail
        lastProcessId = $lastProcessId
        lastProcessTimedOut = $lastProcessTimedOut
        gitIndexLockPreExisted = $gitIndexLockPreExisted
        resumedFrom = $resumedFrom
        recoveryReason = $recoveryReason
        resumeStage = $resumeStage
    }
    if ($ErrorCode) {
        $payload.errorCode = $ErrorCode
        $payload.errorCategory = "runner"
        $payload.requiredAction = $RequiredAction
    }

    [System.IO.File]::WriteAllText($statusPath, (($payload | ConvertTo-Json -Depth 6) + [Environment]::NewLine), $utf8)
}

function Stop-LauncherOwnedProcessTree {
    param([Parameter(Mandatory = $true)][Diagnostics.Process]$Process)

    if ($Process.HasExited) { return $true }
    try { $expectedStartUtc = $Process.StartTime.ToUniversalTime() }
    catch { return [bool]$Process.HasExited }
    $current = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
    if ($null -eq $current) { return [bool]$Process.HasExited }
    try { $currentStartUtc = $current.StartTime.ToUniversalTime() }
    catch { return [bool]$Process.HasExited }
    if ($currentStartUtc -ne $expectedStartUtc) {
        return $false
    }
    & taskkill.exe /PID ([string]$Process.Id) /T /F *> $null
    $Process.WaitForExit(10000) | Out-Null
    return [bool]$Process.HasExited
}

function Fail-Launcher {
    param(
        [int]$ExitCode,
        [string]$Message,
        [string]$Stage,
        [string]$StageDetail,
        [AllowNull()][object]$ExistingStatus = $null,
        [int]$HelperProcessId = 0,
        [string]$ErrorCode = "",
        [string]$RequiredAction = ""
    )

    $cleanupMessage = Invoke-LauncherGitIndexLockCleanup
    $fullMessage = $Message
    if ($cleanupMessage) {
        Write-Host $cleanupMessage
        $fullMessage = "$fullMessage $cleanupMessage"
    }

    $effectiveExitCode = if ($ExitCode -ne 0) { $ExitCode } else { 1 }
    Remove-Item -LiteralPath ($statusPath + ".heartbeat") -Force -ErrorAction SilentlyContinue
    Write-LauncherRunStatus `
        -Status "failed" `
        -ExitCode $effectiveExitCode `
        -ErrorMessage $fullMessage `
        -Stage $Stage `
        -StageDetail $StageDetail `
        -ExistingStatus $ExistingStatus `
        -HelperProcessId $HelperProcessId `
        -ErrorCode $ErrorCode `
        -RequiredAction $RequiredAction
    [Console]::Error.WriteLine($fullMessage)
    exit $effectiveExitCode
}

if ($AgentArgs.Count -gt 0 -and $AgentArgs[0] -eq "--") {
    if ($AgentArgs.Count -eq 1) {
        $AgentArgs = @()
    } else {
        $AgentArgs = @($AgentArgs[1..($AgentArgs.Count - 1)])
    }
}

$projectRootFull = Resolve-Agent1cFullPath -Path $ProjectRoot
$operationPolicy = Resolve-ItlRunnerTimeout -ProjectRoot $projectRootFull -Action (Get-AgentAction) -ExplicitSeconds $MaxWaitSeconds
$MaxWaitSeconds = [int]$operationPolicy.seconds
if (-not $HelperPath) {
    $HelperPath = Join-Path $PSScriptRoot "agent-1c.ps1"
}
$helperFull = Resolve-Agent1cFullPath -Path $HelperPath
if (-not (Test-Path -LiteralPath $helperFull -PathType Leaf)) {
    throw "Helper script was not found: $helperFull"
}

$agentRoot = Join-Path $projectRootFull ".agent-1c"
$runsRoot = Join-Path $agentRoot "runs"
$script:AgentRootPreExisted = Test-Path -LiteralPath $agentRoot -PathType Container -ErrorAction SilentlyContinue
$script:RunsRootPreExisted = Test-Path -LiteralPath $runsRoot -PathType Container -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $runsRoot | Out-Null
Enable-InterruptedInitRecovery
Set-AgentArgumentValue -Name "LauncherPid" -Value ([string]$PID)
$runId = "{0}-{1}-{2}" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"), $PID, ([guid]::NewGuid().ToString("N").Substring(0, 8))
$runDir = Join-Path $runsRoot $runId
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
$statusPath = Join-Path $runDir "status.json"
$logPath = Join-Path $runDir "console.log"
$argumentsErrorPath = $statusPath + ".arguments-error"
Initialize-GitIndexLockTracking

$powershell = (Get-Command powershell -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $powershell) {
    throw "powershell.exe was not found."
}

$monitoredArgs = @(
    "-ProjectRoot", $projectRootFull,
    "-RunStatusPath", $statusPath,
    "-RunLogPath", $logPath
) + @($AgentArgs)
if ($KeepWindowOnFailure) {
    $monitoredArgs += "-PauseOnFailure"
}

$helperInvocation = "& " + (ConvertTo-PowerShellLiteral $helperFull) + " " + ((@($monitoredArgs) | ForEach-Object { ConvertTo-PowerShellArgumentToken $_ }) -join " ")
$commandText = @"
`$utf8 = New-Object System.Text.UTF8Encoding `$false
[Console]::InputEncoding = `$utf8
[Console]::OutputEncoding = `$utf8
`$OutputEncoding = `$utf8
`$ProgressPreference = 'SilentlyContinue'
`$ErrorActionPreference = 'Stop'
`$agent1cExitCode = 1
try {
    $helperInvocation *>&1 | Tee-Object -FilePath $(ConvertTo-PowerShellLiteral $logPath)
    `$agent1cPipelineSucceeded = `$?
    if (`$LASTEXITCODE -is [int]) {
        `$agent1cExitCode = [int]`$LASTEXITCODE
    } elseif (`$agent1cPipelineSucceeded) {
        `$agent1cExitCode = 0
    } else {
        `$agent1cExitCode = 1
    }
} catch {
    [Console]::Error.WriteLine(`$_.Exception.Message)
    # The helper rejected its own command line before it could publish status.
    `$agent1cBinding = `$_.Exception -as [System.Management.Automation.ParameterBindingException]
    if (`$null -ne `$agent1cBinding -and `$null -ne `$agent1cBinding.CommandInvocation -and [string]`$agent1cBinding.CommandInvocation.MyCommand.Path -ieq $(ConvertTo-PowerShellLiteral $helperFull)) {
        [IO.File]::WriteAllText($(ConvertTo-PowerShellLiteral $argumentsErrorPath), `$agent1cBinding.Message, `$utf8)
    }
    `$agent1cExitCode = 1
}
# Leave through the host: [Environment]::Exit on the pipeline thread races the
# console host's shutdown and can surface 0x80131029 instead of this code.
exit `$agent1cExitCode
"@

$argumentLine = Join-NativeCommandLineArguments @("-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", $commandText)

Write-Host "Starting ITL helper in external PowerShell window."
Write-Host "Run directory: $runDir"
Write-Host "Status file: $statusPath"
Write-Host "Console log: $logPath"

$startedAt = Get-Date
$operationDeadlineUtc = if ($MaxWaitSeconds -gt 0) { $startedAt.ToUniversalTime().AddSeconds($MaxWaitSeconds) } else { $null }
Write-Host "ITL timeout: action=$(Get-AgentAction); seconds=$MaxWaitSeconds; source=$($operationPolicy.source); setting=$($operationPolicy.setting); deadlineUtc=$(if ($null -ne $operationDeadlineUtc) { $operationDeadlineUtc.ToString('o') } else { 'explicitly-disabled' })"
$timeoutEnvironmentNames = @("ITL_RUNNER_EFFECTIVE_TIMEOUT_SECONDS", "ITL_RUNNER_TIMEOUT_SOURCE", "ITL_RUNNER_DEADLINE_UTC")
$previousTimeoutEnvironment = @{}
foreach ($name in $timeoutEnvironmentNames) { $previousTimeoutEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process") }
try {
    [Environment]::SetEnvironmentVariable("ITL_RUNNER_EFFECTIVE_TIMEOUT_SECONDS", [string]$MaxWaitSeconds, "Process")
    [Environment]::SetEnvironmentVariable("ITL_RUNNER_TIMEOUT_SOURCE", "$($operationPolicy.source):$($operationPolicy.setting)", "Process")
    [Environment]::SetEnvironmentVariable("ITL_RUNNER_DEADLINE_UTC", $(if ($null -ne $operationDeadlineUtc) { $operationDeadlineUtc.ToString("o") } else { "" }), "Process")
    $process = Start-Process `
        -FilePath $powershell `
        -ArgumentList $argumentLine `
        -WorkingDirectory $projectRootFull `
        -WindowStyle $WindowStyle `
        -PassThru
} finally {
    foreach ($name in $timeoutEnvironmentNames) {
        [Environment]::SetEnvironmentVariable($name, $previousTimeoutEnvironment[$name], "Process")
    }
}

if ($null -eq $process) {
    throw "Failed to start external PowerShell window."
}

$reportedMissingStatus = $false
while ($true) {
    $status = Read-RunStatus -Path $statusPath
    if ($null -ne $status -and @("succeeded", "failed", "cancelled") -contains ([string]$status.status)) {
        Write-Host "ITL helper finished: $($status.status)"
        Write-Host "Status file: $statusPath"
        Write-Host "Console log: $logPath"
        if ([string]$status.status -eq "failed") {
            if ($status.errorMessage) {
                [Console]::Error.WriteLine([string]$status.errorMessage)
            }
            $exitCode = 1
            if ($null -ne $status.exitCode) {
                $exitCode = [int]$status.exitCode
            }
            exit $exitCode
        }
        if ([string]$status.status -eq "cancelled") {
            Write-Host "Initialization was cancelled by the developer. Do not restart it unless the developer explicitly requests initialization again."
            $exitCode = ConvertTo-IntOrDefault -Value $status.exitCode -Default 2
            Remove-CancelledRunArtifacts
            Write-Host "Removed artifacts from the cancelled monitored run."
            exit $exitCode
        }
        $userReport = [string](Get-RunStatusProperty -Status $status -Name "userReport" -Default "")
        if (-not [string]::IsNullOrWhiteSpace($userReport)) {
            Write-Host ""
            Write-Host "Agent user report:"
            Write-Host $userReport
        }
        exit 0
    }

    $elapsedSeconds = ((Get-Date) - $startedAt).TotalSeconds
    if ($null -ne $operationDeadlineUtc -and [DateTime]::UtcNow -ge $operationDeadlineUtc) {
        $stopped = Stop-LauncherOwnedProcessTree -Process $process
        $message = "External ITL helper timed out after $MaxWaitSeconds seconds before writing a terminal status. Owned helper tree stop confirmed=$stopped. Log: $logPath"
        Fail-Launcher `
            -ExitCode 124 `
            -Message $message `
            -Stage "launcher.timeout" `
            -StageDetail $message `
            -ExistingStatus $status `
            -HelperProcessId $process.Id
    }

    if ($process.HasExited) {
        Start-Sleep -Milliseconds 200
        $status = Read-RunStatus -Path $statusPath
        if ($null -ne $status -and @("succeeded", "failed", "cancelled") -contains ([string]$status.status)) {
            continue
        }
        $exitCode = ConvertTo-IntOrDefault -Value $process.ExitCode -Default 1
        if (Test-Path -LiteralPath $argumentsErrorPath -PathType Leaf) {
            # A command line split by the caller's shell fails parameter binding
            # before the helper can publish status; report it as an argument error.
            $argumentsError = ([IO.File]::ReadAllText($argumentsErrorPath, $utf8)).Trim()
            $requiredAction = "Repeat the command with every value passed as one named argument (-Name value); quote a value that contains spaces as a single argument."
            $message = "ITL_ARGUMENTS_INVALID agent-1c.ps1 rejected its arguments before starting: $argumentsError $requiredAction Log: $logPath"
            Fail-Launcher `
                -ExitCode $exitCode `
                -Message $message `
                -Stage "launcher.arguments-invalid" `
                -StageDetail $message `
                -ExistingStatus $status `
                -HelperProcessId $process.Id `
                -ErrorCode "LIFECYCLE_OPERATION_ARGUMENTS_INVALID" `
                -RequiredAction $requiredAction
        }
        $message = "External ITL helper exited with code $($process.ExitCode) before writing a terminal status. Log: $logPath"
        Fail-Launcher `
            -ExitCode $exitCode `
            -Message $message `
            -Stage "launcher.helper-exited" `
            -StageDetail $message `
            -ExistingStatus $status `
            -HelperProcessId $process.Id
    }

    if (-not $reportedMissingStatus -and $elapsedSeconds -ge $StatusStartTimeoutSeconds) {
        Write-Host "Waiting for helper status file: $statusPath"
        $reportedMissingStatus = $true
    }

    Start-Sleep -Milliseconds $PollIntervalMilliseconds
}
