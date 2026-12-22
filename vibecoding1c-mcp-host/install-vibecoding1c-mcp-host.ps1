[CmdletBinding()]
param(
    [ValidateSet("setup", "start", "stop", "status", "refresh-config", "reindex", "graph-cpu-migrate-model", "bookstack-direct", "publish", "proxy", "reconcile", "beta-preflight", "beta-cutover", "stable-preflight", "stable-cutover", "watchdog-install", "watchdog-status", "watchdog-run", "watchdog-uninstall", "nightly-index-install", "nightly-index-status", "nightly-index-run", "nightly-index-uninstall", "sppr-prepare", "sppr-collector-install", "sppr-collector-uninstall", "dump-config", "storage-status", "storage-plan", "storage-run")]
    [string]$Action = "status",

    [string]$ConfigPath = ".\host.config.json",
    [string]$ConfigId = "",
    [string]$ServerId = "",
    [string]$ReleaseManifest = "",
    [switch]$ForwardOnly,
    [switch]$NativeEndpoint,
    [ValidateRange(0, 86400)][int]$IndexReadyTimeoutSeconds = 0,
    [switch]$DryRun,
    [switch]$RecreateBookStack,
    [switch]$StorageOnlineOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $script:Utf8NoBom
$OutputEncoding = $script:Utf8NoBom
$script:PythonExecutable = ""
$script:HostInstallerPath = [System.IO.Path]::GetFullPath($PSCommandPath)
if (($ForwardOnly -or $IndexReadyTimeoutSeconds) -and ($Action -ne "stable-cutover" -or -not $ReleaseManifest)) {
    throw "ForwardOnly and IndexReadyTimeoutSeconds require stable-cutover with a versioned ReleaseManifest."
}
if ($NativeEndpoint -and ($Action -notin @("stable-cutover", "stable-preflight") -or -not $ReleaseManifest -or ($Action -eq "stable-cutover" -and -not $ForwardOnly))) {
    throw "NativeEndpoint requires stable-preflight or ForwardOnly stable-cutover with a versioned ReleaseManifest."
}
$script:WatchdogDescription = "Managed by 1c-agent-workflow standalone MCP host watchdog."
$script:NightlyIndexDescription = "Managed by 1c-agent-workflow standalone MCP host nightly configuration indexing."
if ($RecreateBookStack -and ($Action -ne "start" -or $ServerId -ne "bookstack" -or $ConfigId)) {
    throw "RecreateBookStack requires -Action start -ServerId bookstack without ConfigId; it preserves the prepared cache."
}
if ($StorageOnlineOnly -and $Action -ne 'storage-run') { throw 'StorageOnlineOnly requires storage-run.' }
$script:WatchdogTaskPath = "\"

function Read-Text {
    param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, $script:Utf8NoBom)
}

function Write-Text {
    param(
        [string]$Path,
        [string]$Value
    )
    $parent = Split-Path -Parent $Path
    if ($parent) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Value, $script:Utf8NoBom)
}

function Read-JsonFile {
    param([string]$Path)
    if ((Microsoft.PowerShell.Core\Get-Command ConvertFrom-Json -CommandType Cmdlet).Parameters.ContainsKey('DateKind')) {
        return (Read-Text -Path $Path | Microsoft.PowerShell.Utility\ConvertFrom-Json -DateKind String)
    }
    return (Read-Text -Path $Path | Microsoft.PowerShell.Utility\ConvertFrom-Json)
}

function Write-JsonFile {
    param(
        [string]$Path,
        [object]$Value
    )
    Write-Text -Path $Path -Value (($Value | ConvertTo-Json -Depth 30) + [Environment]::NewLine)
}

function Get-ObjectValue {
    param(
        [AllowNull()][object]$Object,
        [string]$Name,
        [object]$Default = $null
    )
    if ($null -eq $Object) {
        return $Default
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name) -and $null -ne $Object[$Name]) {
            $value = $Object[$Name]
            if ($value -is [array] -or ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) -or $value -is [System.Collections.IDictionary]) {
                return $value
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$value)) {
                return $value
            }
        }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) {
        if ($prop.Value -is [array] -or ($prop.Value -is [System.Collections.IEnumerable] -and $prop.Value -isnot [string]) -or $prop.Value -is [System.Collections.IDictionary]) {
            return $prop.Value
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$prop.Value)) {
            return $prop.Value
        }
    }
    return $Default
}

function As-Array {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [array]) { return @($Value) }
    return @($Value)
}

function Convert-ToHash {
    param([AllowNull()][object]$Object)
    $hash = [ordered]@{}
    if ($null -eq $Object) {
        return $hash
    }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) { $hash[$key] = $Object[$key] }
        return $hash
    }
    foreach ($prop in $Object.PSObject.Properties) {
        $hash[$prop.Name] = $prop.Value
    }
    return $hash
}

function Get-FullPath {
    param([string]$Path)
    return [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
}

function ConvertTo-HostPathSegment {
    param(
        [string]$Value,
        [string]$Default = "item"
    )
    $segment = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($segment)) {
        return $Default
    }
    $segment = ($segment -replace '[<>:"/\\|?*]', "_").Trim([char[]]@(".", " "))
    if ([string]::IsNullOrWhiteSpace($segment)) {
        return $Default
    }
    return $segment
}

function Join-PathIfRelative {
    param(
        [string]$Root,
        [string]$Path
    )
    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    if ([System.IO.Path]::IsPathRooted($expanded)) {
        return [System.IO.Path]::GetFullPath($expanded)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $Root $expanded))
}

function Invoke-Git {
    param(
        [string]$Root,
        [string[]]$Arguments
    )
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & git -C $Root @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    foreach ($line in @($output)) {
        if ($null -ne $line) {
            Write-Host ([string]$line)
        }
    }
    if ($exitCode -ne 0) {
        throw "git failed in $Root with arguments: $($Arguments -join ' ')"
    }
}

function Get-GitOutput {
    param(
        [string]$Root,
        [string[]]$Arguments
    )
    $output = & git -C $Root @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git failed in $Root with arguments: $($Arguments -join ' ')"
    }
    return @($output)
}

function Ensure-GitCheckout {
    param(
        [string]$Repo,
        [string]$Path,
        [string]$Branch = ""
    )
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        Write-Host "Cloning $Repo -> $Path"
        if ($DryRun) { return }
        Invoke-Git -Root $parent -Arguments @("clone", $Repo, $Path)
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Path ".git") -PathType Container)) {
        throw "Path exists but is not a Git checkout: $Path"
    }
    if ($Branch) {
        Invoke-Git -Root $Path -Arguments @("fetch", "--prune")
        Invoke-Git -Root $Path -Arguments @("checkout", $Branch)
        Invoke-Git -Root $Path -Arguments @("pull", "--ff-only")
    } else {
        Invoke-Git -Root $Path -Arguments @("fetch", "--prune")
        try {
            $upstream = ((Get-GitOutput -Root $Path -Arguments @("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}")) -join "").Trim()
        } catch {
            $upstream = ""
        }
        if ($upstream) {
            Invoke-Git -Root $Path -Arguments @("merge", "--ff-only", $upstream)
        } else {
            Invoke-Git -Root $Path -Arguments @("pull", "--ff-only")
        }
    }
}

function Read-DotEnv {
    param([string]$Path)
    $values = [ordered]@{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $values
    }
    foreach ($line in [System.IO.File]::ReadAllLines($Path, $script:Utf8NoBom)) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }
        $idx = $trimmed.IndexOf("=")
        if ($idx -lt 1) { continue }
        $name = $trimmed.Substring(0, $idx).Trim()
        $value = $trimmed.Substring($idx + 1).Trim()
        if (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'"))) {
            $value = $value.Substring(1, $value.Length - 2)
        }
        $values[$name] = $value
    }
    return $values
}

function Write-DotEnv {
    param(
        [string]$Path,
        [System.Collections.IDictionary]$Values
    )
    $lines = @()
    foreach ($key in @($Values.Keys | Sort-Object)) {
        $lines += "$key=$($Values[$key])"
    }
    Write-Text -Path $Path -Value (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
}

function Get-Sha256Text {
    param([string]$Value)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = $script:Utf8NoBom.GetBytes($Value)
    return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
}

function Get-FileSha256OrEmpty {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ""
    }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-DirectoryFingerprint {
    param(
        [string]$Path,
        [string[]]$ExcludeRelativePaths = @()
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return "<missing>"
    }
    $root = [System.IO.Path]::GetFullPath($Path).TrimEnd("\", "/")
    $excluded = @{}
    foreach ($item in @($ExcludeRelativePaths)) {
        $normalizedItem = ([string]$item -replace "\\", "/").TrimStart("/")
        if ($normalizedItem) { $excluded[$normalizedItem.ToLowerInvariant()] = $true }
    }
    $lines = @()
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force | Sort-Object FullName)
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($root.Length).TrimStart("\", "/") -replace "\\", "/"
        if ($excluded.ContainsKey($relative.ToLowerInvariant())) { continue }
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $lines += "$relative=$hash"
    }
    return (Get-Sha256Text -Value ($lines -join "`n"))
}

function Read-HostConfig {
    $resolved = Get-FullPath $ConfigPath
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
        throw "Host config was not found: $resolved. Copy host.config.example.json to host.config.json first."
    }
    return (Read-JsonFile -Path $resolved)
}

function Get-StateRoot {
    param([object]$Config)
    return (Get-FullPath ([string](Get-ObjectValue -Object $Config -Name "stateRoot" -Default "D:/ITL/MCP")))
}

function Enter-McpHostMaintenanceLock {
    param(
        [object]$Config,
        [string]$Operation,
        [int]$WaitSeconds = 0
    )
    if ($DryRun) { return [pscustomobject]@{ acquired = $true; stream = $null; path = "<dry-run>" } }
    $stateRoot = Get-StateRoot -Config $Config
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    $lockPath = Join-Path $stateRoot "host-maintenance.lock"
    $deadline = (Get-Date).AddSeconds([Math]::Max(0, $WaitSeconds))
    do {
        try {
            $stream = New-Object System.IO.FileStream($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $payload = $script:Utf8NoBom.GetBytes(("operation={0}`npid={1}`nstartedAt={2}`n" -f $Operation, $PID, (Get-Date).ToString("o")))
            $stream.SetLength(0)
            $stream.Write($payload, 0, $payload.Length)
            $stream.Flush()
            $lease=[pscustomobject]@{ acquired = $true; stream = $stream; path = $lockPath }
            $script:McpHostMaintenanceLease=$lease
            return $lease
        } catch [System.IO.IOException] {
            if ((Get-Date) -ge $deadline) {
                return [pscustomobject]@{ acquired = $false; stream = $null; path = $lockPath }
            }
            Start-Sleep -Seconds 2
        }
    } while ($true)
}

function Exit-McpHostMaintenanceLock {
    param([AllowNull()][object]$Lease)
    if ($null -ne $Lease -and $null -ne $Lease.stream) { $Lease.stream.Dispose() }
}

function Get-McpHostNightlyPriorityLockPath {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "nightly-index.priority.lock")
}

function Enter-McpHostNightlyPriorityLock {
    param([object]$Config)
    if ($DryRun) { return [pscustomobject]@{ acquired = $true; stream = $null; path = "<dry-run>" } }
    $stateRoot = Get-StateRoot -Config $Config
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    $lockPath = Get-McpHostNightlyPriorityLockPath -Config $Config
    try {
        $stream = New-Object System.IO.FileStream($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $payload = $script:Utf8NoBom.GetBytes(("operation=nightly-index`npid={0}`nstartedAt={1}`n" -f $PID, (Get-Date).ToString("o")))
        $stream.SetLength(0)
        $stream.Write($payload, 0, $payload.Length)
        $stream.Flush()
        return [pscustomobject]@{ acquired = $true; stream = $stream; path = $lockPath }
    } catch [System.IO.IOException] {
        return [pscustomobject]@{ acquired = $false; stream = $null; path = $lockPath }
    }
}

function Test-McpHostNightlyPriorityLockActive {
    param([object]$Config)
    if ($DryRun) { return $false }
    $lockPath = Get-McpHostNightlyPriorityLockPath -Config $Config
    try {
        $stream = New-Object System.IO.FileStream($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $stream.Dispose()
        return $false
    } catch [System.IO.FileNotFoundException] {
        return $false
    } catch [System.IO.DirectoryNotFoundException] {
        return $false
    } catch [System.IO.IOException] {
        return $true
    }
}

function Exit-McpHostNightlyPriorityLock {
    param([AllowNull()][object]$Lease)
    if ($null -ne $Lease -and $null -ne $Lease.stream) { $Lease.stream.Dispose() }
}

function Get-DistributionRoot {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "distribution")
}

function Get-RegistryRoot {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "registry")
}

function Get-HostStatePath {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "host-state.json")
}

function Read-HostState {
    param([object]$Config)
    $default = [pscustomobject]@{
        schemaVersion = 1
        updatedAt = ""
        configurations = @()
        servers = @()
    }
    $path = Get-HostStatePath -Config $Config
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        return (Read-JsonFile -Path $path)
    }
    return $default
}

function Write-HostState {
    param(
        [object]$Config,
        [object]$State
    )
    $hash = Convert-ToHash -Object $State
    $hash["schemaVersion"] = 1
    $hash["updatedAt"] = (Get-Date).ToString("o")
    $path = Get-HostStatePath -Config $Config
    $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    $backup = "$path.$([guid]::NewGuid().ToString('N')).bak"
    try {
        Write-JsonFile -Path $temporary -Value $hash
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            [System.IO.File]::Replace($temporary, $path, $backup)
        } else {
            [System.IO.File]::Move($temporary, $path)
        }
    } finally {
        if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary -Force }
        if (Test-Path -LiteralPath $backup -PathType Leaf) { Remove-Item -LiteralPath $backup -Force }
    }
}

function Invoke-DockerCommand {
    param(
        [string[]]$Arguments,
        [switch]$Quiet,
        [int]$TimeoutSec = 300
    )
    $result = Invoke-ProcessWithTimeout -FilePath "docker" -Arguments $Arguments -TimeoutSec $TimeoutSec -Description "Docker command did not finish"
    if (-not $Quiet) {
        foreach ($line in @($result.lines)) {
            if ($null -ne $line) {
                Write-Host ([string]$line)
            }
        }
    }
    return [int]$result.exitCode
}

function Invoke-DockerCommandChecked {
    param(
        [string[]]$Arguments,
        [int]$TimeoutSec = 300,
        [string]$Description = "docker command"
    )
    $result = Invoke-ProcessWithTimeout -FilePath "docker" -Arguments $Arguments -TimeoutSec $TimeoutSec -Description $Description
    foreach ($line in @($result.lines)) {
        if ($null -ne $line) {
            Write-Host ([string]$line)
        }
    }
    if ($result.exitCode -ne 0) {
        $output = (($result.lines | Where-Object { $_ }) -join [Environment]::NewLine).Trim()
        if ($output) {
            throw "$Description failed with exit code $($result.exitCode). Command: docker $($Arguments -join ' '). Output: $output"
        }
        throw "$Description failed with exit code $($result.exitCode). Command: docker $($Arguments -join ' ')."
    }
}

function Invoke-DockerCommandCapture {
    param(
        [string[]]$Arguments,
        [int]$TimeoutSec = 300,
        [string]$Description = "docker command"
    )
    $result = Invoke-ProcessWithTimeout -FilePath "docker" -Arguments $Arguments -TimeoutSec $TimeoutSec -Description $Description
    if ($result.exitCode -ne 0) {
        $output = (($result.lines | Where-Object { $_ }) -join [Environment]::NewLine).Trim()
        if ($output) {
            throw "$Description failed with exit code $($result.exitCode). Command: docker $($Arguments -join ' '). Output: $output"
        }
        throw "$Description failed with exit code $($result.exitCode). Command: docker $($Arguments -join ' ')."
    }
    return @($result.lines)
}

function Get-DockerEnginePipeCandidates {
    $candidates = New-Object System.Collections.Generic.List[string]
    $dockerHost = [string][Environment]::GetEnvironmentVariable("DOCKER_HOST", "Process")
    if ($dockerHost -match '(?i)^npipe:/{4}\./pipe/([^/?#]+)$') {
        [void]$candidates.Add($Matches[1])
    }
    foreach ($candidate in @("dockerDesktopLinuxEngine", "docker_engine")) {
        if (-not $candidates.Contains($candidate)) { [void]$candidates.Add($candidate) }
    }
    return @($candidates)
}

function Invoke-DockerEngineNamedPipePing {
    param(
        [string]$PipeName,
        [int]$TimeoutSec = 5
    )

    $pipe = $null
    $writer = $null
    $reader = $null
    try {
        $pipe = [System.IO.Pipes.NamedPipeClientStream]::new(
            ".", $PipeName,
            [System.IO.Pipes.PipeDirection]::InOut,
            [System.IO.Pipes.PipeOptions]::Asynchronous
        )
        $pipe.Connect([Math]::Max(1, $TimeoutSec) * 1000)
        $writer = [System.IO.StreamWriter]::new($pipe, [Text.Encoding]::ASCII, 1024, $true)
        $writer.NewLine = "`r`n"
        $writer.Write("GET /_ping HTTP/1.1`r`nHost: docker`r`nConnection: close`r`n`r`n")
        $writer.Flush()
        $reader = [System.IO.StreamReader]::new($pipe, [Text.Encoding]::ASCII, $false, 1024, $true)
        $statusTask = $reader.ReadLineAsync()
        if (-not $statusTask.Wait([Math]::Max(1, $TimeoutSec) * 1000)) {
            return [pscustomobject]@{ available = $false; failureKind = "probe-timeout"; message = "Docker Engine pipe '$PipeName' did not answer within $TimeoutSec second(s)." }
        }
        $statusLine = [string]$statusTask.Result
        if ($statusLine -match '^HTTP/1\.[01]\s+200(?:\s|$)') {
            return [pscustomobject]@{ available = $true; failureKind = "none"; message = "Docker Engine pipe '$PipeName' answered /_ping." }
        }
        return [pscustomobject]@{ available = $false; failureKind = "daemon-unavailable"; message = "Docker Engine pipe '$PipeName' returned '$statusLine'." }
    } catch [System.TimeoutException] {
        return [pscustomobject]@{ available = $false; failureKind = "daemon-unavailable"; message = "Docker Engine pipe '$PipeName' is unavailable: $($_.Exception.Message)" }
    } catch {
        return [pscustomobject]@{ available = $false; failureKind = "daemon-unavailable"; message = "Docker Engine pipe '$PipeName' probe failed: $($_.Exception.Message)" }
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $writer) { $writer.Dispose() }
        if ($null -ne $pipe) { $pipe.Dispose() }
    }
}

function Get-DockerDaemonProbe {
    param([int]$TimeoutSec = 20)

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $messages = New-Object System.Collections.Generic.List[string]
        $perPipeTimeout = [Math]::Max(1, [Math]::Min(5, [Math]::Floor($TimeoutSec / 2)))
        foreach ($pipeName in @(Get-DockerEnginePipeCandidates)) {
            $probe = Invoke-DockerEngineNamedPipePing -PipeName $pipeName -TimeoutSec $perPipeTimeout
            if ($probe.available) { return $probe }
            [void]$messages.Add([string]$probe.message)
            if ([string]$probe.failureKind -eq "probe-timeout") {
                return [pscustomobject]@{ available = $false; failureKind = "probe-timeout"; message = ($messages -join " ") }
            }
        }
        return [pscustomobject]@{ available = $false; failureKind = "daemon-unavailable"; message = ($messages -join " ") }
    }

    try {
        $result = Invoke-ProcessWithTimeout -FilePath "docker" -Arguments @("version", "--format", "{{.Server.Version}}") -TimeoutSec $TimeoutSec -Description "Docker Engine availability probe"
        if ($result.exitCode -eq 0 -and (($result.lines | Where-Object { $_ }) -join "").Trim()) {
            return [pscustomobject]@{ available = $true; failureKind = "none"; message = "Docker Engine version is available." }
        }
        return [pscustomobject]@{ available = $false; failureKind = "daemon-unavailable"; message = (($result.lines | Where-Object { $_ }) -join [Environment]::NewLine).Trim() }
    } catch {
        $failureKind = $(if ($_.Exception.Message -match '(?i)timed out') { "probe-timeout" } else { "daemon-unavailable" })
        return [pscustomobject]@{ available = $false; failureKind = $failureKind; message = $_.Exception.Message }
    }
}

function Test-DockerDaemonAvailable {
    param([int]$TimeoutSec = 20)

    $probe = Get-DockerDaemonProbe -TimeoutSec $TimeoutSec
    if (-not $probe.available -and $probe.message) {
        Write-Host "WARNING: Docker Engine availability probe failed: $($probe.message)"
    }
    return [bool]$probe.available
}

function Test-DockerDaemonUnavailableFailure {
    param(
        [string]$Message,
        [switch]$ProbeDaemon
    )

    $normalized = [string]$Message
    if ($normalized -match '(?i)dockerDesktopLinuxEngine|failed to connect to the docker API|cannot connect to (the )?docker daemon|docker daemon is not running|docker is installed but not available|Docker Desktop .+ did not restore (?:docker info|Docker Engine availability)') {
        return $true
    }
    return ($ProbeDaemon -and -not (Test-DockerDaemonAvailable -TimeoutSec 10))
}

function Wait-DockerDaemonAvailable {
    param(
        [int]$TimeoutSec = 180,
        [int]$PollSeconds = 5
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        if (Test-DockerDaemonAvailable -TimeoutSec ([Math]::Min(20, [Math]::Max(5, $PollSeconds * 2)))) {
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            break
        }
        Start-Sleep -Seconds $PollSeconds
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Get-DockerDesktopRuntimeStatus {
    try {
        $lines = @(Invoke-DockerCommandCapture -Arguments @("desktop", "status", "--format", "json") -TimeoutSec 30 -Description "docker desktop status")
        $text = (($lines | Where-Object { $_ }) -join [Environment]::NewLine).Trim()
        if (-not $text) {
            return "unknown"
        }
        try {
            $payload = $text | ConvertFrom-Json
            $status = [string](Get-ObjectValue -Object $payload -Name "Status" -Default (Get-ObjectValue -Object $payload -Name "status" -Default ""))
            if ($status) {
                return $status.Trim().ToLowerInvariant()
            }
        } catch {
            if ($text -match '(?im)^\s*Status\s+(\S+)\s*$') {
                return $Matches[1].Trim().ToLowerInvariant()
            }
        }
    } catch {
        Write-Host "WARNING: Could not read Docker Desktop status: $($_.Exception.Message)"
    }
    return "unknown"
}

function Get-RunningMcpHostWslDistributions {
    # WSL emits UTF-16, independently of the host's UTF-8 console transport.
    $running = Invoke-ProcessWithTimeout -FilePath "wsl.exe" -Arguments @("--list", "--running", "--quiet") -NativeOutputEncoding ([Text.Encoding]::Unicode) -TimeoutSec 15 -Description "identify Docker-owned WSL backend"
    if ($running.exitCode -ne 0) { throw "Could not identify running WSL distributions; refusing VM shutdown." }
    return @($running.lines | ForEach-Object { $_.Trim([char]0, [char]32) } | Where-Object { $_ })
}

function Repair-DockerDesktopWslBackend {
    param([object]$Settings)

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return $false }
    $running = @(Get-RunningMcpHostWslDistributions)
    if ($running.Count -ne 1 -or $running[0] -ne "docker-desktop") {
        Write-Warning "WSL VM recovery requires docker-desktop to be the only running distribution; retain other WSL work and resolve it before repeating watchdog-run."
        return $false
    }
    Write-Warning "Desktop restart did not restore Engine; recovering the WSL VM used exclusively by docker-desktop."
    try {
        Invoke-DockerCommandChecked -Arguments @("desktop", "stop", "--force", "--timeout", [string]$Settings.dockerDesktopCommandTimeoutSeconds) -TimeoutSec ($Settings.dockerDesktopCommandTimeoutSeconds + 30) -Description "stop unresponsive Desktop before Docker-owned WSL recovery"
    } catch { Write-Warning "Desktop stop did not complete; Engine remains unavailable. $($_.Exception.Message)" }
    # Desktop stop may leave no running distribution. Recheck immediately before
    # shutdown so a newly observed independent distribution vetoes the reset.
    if (@(Get-RunningMcpHostWslDistributions | Where-Object { $_ -ne "docker-desktop" }).Count -gt 0) {
        throw "Another WSL distribution started before VM recovery; VM shutdown was cancelled. Retain that work and repeat watchdog-run after it finishes."
    }
    $terminated = Invoke-ProcessWithTimeout -FilePath "wsl.exe" -Arguments @("--shutdown") -NativeOutputEncoding ([Text.Encoding]::Unicode) -TimeoutSec 45 -Description "recover WSL VM used exclusively by Docker"
    if ($terminated.exitCode -ne 0) { throw "Docker-only WSL VM shutdown failed; Engine recovery is not verified." }
    try {
        Invoke-DockerCommandChecked -Arguments @("desktop", "start", "--timeout", [string]$Settings.dockerDesktopCommandTimeoutSeconds) -TimeoutSec ($Settings.dockerDesktopCommandTimeoutSeconds + 30) -Description "start Desktop after Docker-owned WSL recovery"
    } catch { Write-Warning "Desktop start did not complete; checking Engine readiness. $($_.Exception.Message)" }
    return (Wait-DockerDaemonAvailable -TimeoutSec $Settings.dockerDesktopRecoveryTimeoutSeconds -PollSeconds $Settings.dockerDesktopPollSeconds)
}

function Repair-DockerDesktopAvailability {
    param([object]$Settings)

    $initialProbe = Get-DockerDaemonProbe
    if ($initialProbe.available) {
        return "already-available"
    }
    if (-not $Settings.dockerDesktopRecoveryEnabled) {
        throw "Docker is unavailable and watchdog Docker Desktop recovery is disabled."
    }

    $desktopStatus = Get-DockerDesktopRuntimeStatus
    if ([string]$initialProbe.failureKind -eq "probe-timeout" -and $desktopStatus -eq "running") {
        Write-Warning "Docker Engine probe timed out while Docker Desktop reports running; allowing 30 seconds for transient recovery before a bounded restart. $($initialProbe.message)"
        if (Wait-DockerDaemonAvailable -TimeoutSec 30 -PollSeconds $Settings.dockerDesktopPollSeconds) {
            return "probe-recovered"
        }
        Write-Warning "Docker Engine remains unavailable after the grace period; Docker Desktop running status does not prove Engine availability."
    }
    $desktopAction = $(if ($desktopStatus -eq "stopped") { "start" } else { "restart" })
    Register-McpHostDockerRecoveryAttempt -Settings $Settings -DesktopAction $desktopAction
    Write-Host "Docker Engine is unavailable; running bounded Docker Desktop $desktopAction (reported status: $desktopStatus)."
    $commandFailure = ""
    try {
        Invoke-DockerCommandChecked -Arguments @(
            "desktop", $desktopAction, "--timeout", [string]$Settings.dockerDesktopCommandTimeoutSeconds
        ) -TimeoutSec ($Settings.dockerDesktopCommandTimeoutSeconds + 30) -Description "docker desktop $desktopAction"
    } catch {
        $commandFailure = $_.Exception.Message
        Write-Host "WARNING: Docker Desktop $desktopAction command failed; probing the daemon before declaring recovery failed. $commandFailure"
    }

    if (Wait-DockerDaemonAvailable -TimeoutSec $Settings.dockerDesktopRecoveryTimeoutSeconds -PollSeconds $Settings.dockerDesktopPollSeconds) {
        Write-Host "Docker Desktop recovery completed; Docker Engine ping is available."
        return $desktopAction
    }
    if (Repair-DockerDesktopWslBackend -Settings $Settings) {
        Write-Host "Docker Desktop recovery completed after resetting its WSL backend; Docker Engine ping is available."
        return "restart-wsl"
    }

    $logTail = ""
    try {
        $logLines = @(Invoke-DockerCommandCapture -Arguments @(
            "desktop", "logs", "--since", "10 minutes ago", "--priority", "1", "--no-color"
        ) -TimeoutSec 45 -Description "docker desktop logs")
        $logTail = ((@($logLines | Select-Object -Last 40) | Where-Object { $_ }) -join [Environment]::NewLine).Trim()
    } catch {
        $logTail = "Docker Desktop logs unavailable: $($_.Exception.Message)"
    }
    $details = @($commandFailure, $logTail) | Where-Object { $_ }
    throw "Docker Desktop $desktopAction did not restore Docker Engine availability within $($Settings.dockerDesktopRecoveryTimeoutSeconds) seconds. $($details -join [Environment]::NewLine)"
}

function Invoke-ProcessCapture {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & $FilePath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    return [pscustomobject]@{
        exitCode = [int]$exitCode
        lines = @($output | ForEach-Object { [string]$_ })
    }
}

function Join-HostProcessArguments {
    param([string[]]$Arguments)
    $escaped = @()
    foreach ($argument in @($Arguments)) {
        $text = [string]$argument
        if ($text -notmatch '[\s"]') {
            $escaped += $text
            continue
        }
        $escaped += '"' + ($text.Replace('"', '\"')) + '"'
    }
    return ($escaped -join " ")
}

function Stop-HostProcessTree {
    param([System.Diagnostics.Process]$Process)

    if ($null -eq $Process) { return }
    try { $Process.Refresh() } catch { return }
    if ($Process.HasExited) { return }

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and (Get-Command "taskkill.exe" -ErrorAction SilentlyContinue)) {
        try {
            & taskkill.exe /PID ([string]$Process.Id) /T /F 2>&1 | Out-Null
        } catch {
        }
    }
    try {
        $Process.Refresh()
        if (-not $Process.HasExited) { $Process.Kill() }
    } catch {
    }
    try { [void]$Process.WaitForExit(5000) } catch {
    }
}

function Invoke-ProcessWithTimeout {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [int]$TimeoutSec = 300,
        [string]$Description = "",
        [Text.Encoding]$NativeOutputEncoding = [Text.Encoding]::UTF8
    )
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = Join-HostProcessArguments -Arguments $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = $NativeOutputEncoding
    $startInfo.StandardErrorEncoding = $NativeOutputEncoding
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) { throw "Could not start process: $FilePath" }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSec * 1000)) {
            Stop-HostProcessTree -Process $process
            $commandText = "$FilePath $($Arguments -join ' ')"
            $descriptionText = $(if ($Description) { "$Description. " } else { "" })
            throw "${descriptionText}Command timed out after $TimeoutSec seconds: $commandText"
        }
        $lines = New-Object 'System.Collections.Generic.List[string]'
        foreach ($output in @($stdoutTask.GetAwaiter().GetResult(), $stderrTask.GetAwaiter().GetResult())) {
            $reader = [System.IO.StringReader]::new([string]$output)
            try {
                while ($null -ne ($line = $reader.ReadLine())) { $lines.Add($line) }
            } finally {
                $reader.Dispose()
            }
        }
        return [pscustomobject]@{
            exitCode = [int]$process.ExitCode
            lines = @($lines.ToArray())
        }
    } finally {
        $process.Dispose()
    }
}

function Resolve-PythonExecutable {
    param([object]$Config)
    $candidate = [string](Get-ObjectValue -Object $Config -Name "pythonPath" -Default "")
    if (-not $candidate) {
        $candidate = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_PYTHON_PATH", "Process")
    }
    if (-not $candidate) {
        $candidate = "python"
    }
    $expanded = [Environment]::ExpandEnvironmentVariables($candidate.Trim())
    $looksLikePath = [System.IO.Path]::IsPathRooted($expanded) -or $expanded.Contains("\") -or $expanded.Contains("/")
    if ($looksLikePath) {
        $fullPath = Get-FullPath $expanded
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            throw "Python executable was not found: $fullPath. Set host.config.json pythonPath to a real python.exe."
        }
        return $fullPath
    }
    $commands = @(Get-Command $expanded -CommandType Application -All -ErrorAction SilentlyContinue)
    if ($commands.Count -eq 0) {
        throw "Python executable was not found in PATH: $expanded. Install Python 3 or set host.config.json pythonPath."
    }
    $candidates = @(
        $commands |
            ForEach-Object { [string]$_.Source } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Select-Object -Unique
    )
    $diagnostics = @()
    foreach ($candidatePath in $candidates) {
        if ($candidatePath -match '(?i)[\\/]Microsoft[\\/]WindowsApps[\\/]python(?:3)?\.exe$') {
            $diagnostics += "$candidatePath (Windows Store alias skipped)"
            continue
        }
        try {
            $versionResult = Invoke-ProcessCapture -FilePath $candidatePath -Arguments @("--version")
            $versionText = (($versionResult.lines | Where-Object { $_ }) -join " ").Trim()
            if ($versionResult.exitCode -eq 0 -and $versionText -match '^Python\s+3\.') {
                return $candidatePath
            }
            $diagnostics += "$candidatePath ($versionText; exit code $($versionResult.exitCode))"
        } catch {
            $diagnostics += "$candidatePath ($($_.Exception.Message))"
        }
    }
    $candidateSummary = if ($diagnostics.Count -gt 0) { $diagnostics -join "; " } else { "<none>" }
    throw "No usable Python 3 executable was found for '$expanded'. Candidates: $candidateSummary. Set host.config.json pythonPath to a real python.exe."
}

function Ensure-PythonRuntime {
    param([object]$Config)
    if ($script:PythonExecutable) {
        return $script:PythonExecutable
    }
    $pythonPath = Resolve-PythonExecutable -Config $Config
    $versionResult = Invoke-ProcessCapture -FilePath $pythonPath -Arguments @("--version")
    $versionText = (($versionResult.lines | Where-Object { $_ }) -join " ").Trim()
    if ($versionResult.exitCode -ne 0 -or $versionText -notmatch '^Python\s+3\.') {
        throw "Python 3 runtime check failed for '$pythonPath' with exit code $($versionResult.exitCode). Output: $versionText. Install Python 3, disable the Windows Store python app execution alias, or set host.config.json pythonPath to a real python.exe."
    }
    $script:PythonExecutable = $pythonPath
    Write-Host "Python runtime: $versionText ($pythonPath)"
    return $script:PythonExecutable
}

function Ensure-HostPrerequisites {
    param([object]$Config)
    foreach ($command in @("git", "docker")) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
            throw "Required command was not found: $command"
        }
    }
    Ensure-PythonRuntime -Config $Config | Out-Null
    if (-not (Test-DockerDaemonAvailable -TimeoutSec 60)) {
        throw "Docker is installed but not available to the current user/session."
    }
}

function Test-DockerImageAvailable {
    param([string]$Image)
    return ((Invoke-DockerCommand -Arguments @("image", "inspect", $Image) -Quiet -TimeoutSec 60) -eq 0)
}

function Ensure-DockerImageAvailable {
    param([string]$Image)
    if ([string]::IsNullOrWhiteSpace($Image)) {
        throw "Docker image is not configured for a vibecoding1c MCP server."
    }
    if (Test-DockerImageAvailable -Image $Image) {
        return
    }

    Write-Host "Docker image is not available locally: $Image"
    Write-Host "Pulling Docker image: $Image"
    if ((Invoke-DockerCommand -Arguments @("pull", $Image) -TimeoutSec 900) -ne 0) {
        throw "Docker image '$Image' is not available locally and docker pull failed. Check Docker daemon health and registry access. If Docker reports 'read-only file system', restart Docker Desktop or run 'wsl --shutdown' before retrying, then pull or load the image manually if needed."
    }
}

function Test-BookStackProductDocsServer {
    param([object]$Server)
    return ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "bookstack")
}

function Test-MantisTicketServer {
    param([object]$Server)
    return ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "mantis")
}

function Test-CodeCheckerServer {
    param([object]$Server)
    return ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "codechecker")
}

function Get-CodeCheckerSourceRoot {
    return (Join-Path $PSScriptRoot "codechecker-overlay")
}

function Get-CodeCheckerBetaSourceRoot {
    return (Join-Path $PSScriptRoot "codechecker-beta-overlay")
}

function Get-BookStackProductDocsSourceRoot {
    return (Join-Path $PSScriptRoot "bookstack-product-docs-mcp")
}

function Get-MantisTicketSourceRoot {
    return (Join-Path $PSScriptRoot "mantis-ticket-mcp")
}

function Test-ModernHostServer {
    param([object]$Server)
    return ([string](Get-ObjectValue -Object $Server -Name "channel" -Default "stable") -eq "beta" -or
        -not [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $Server -Name "manifestPath" -Default "")))
}

function Ensure-ServerDockerImageAvailable {
    param(
        [object]$Server,
        [string]$Image
    )
    if ((Test-CodeCheckerServer -Server $Server) -and (Test-ModernHostServer -Server $Server)) {
        $baseImage = [string](Get-ObjectValue -Object $Server -Name "upstreamImage" -Default "")
        if ($baseImage -notmatch '^comol/1c-code-checker@sha256:[a-f0-9]{64}$') { throw "Beta CodeChecker requires a pinned upstream image." }
        $sourceRoot = Get-CodeCheckerBetaSourceRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot "Dockerfile") -PathType Leaf)) {
            throw "Beta CodeChecker overlay Dockerfile was not found: $sourceRoot"
        }
        Ensure-DockerImageAvailable -Image $baseImage
        Write-Host "Building beta CodeChecker compatibility image: $Image"
        # The host-root context allowlists only this patch and the shared telemetry owner.
        Invoke-DockerCommandChecked -Arguments @("build", "--build-arg", "BASE_IMAGE=$baseImage", "-f", (Join-Path $sourceRoot "Dockerfile"), "-t", $Image, $PSScriptRoot) -TimeoutSec 900 -Description "docker build beta CodeChecker compatibility image"
        return
    }
    if (Test-CodeCheckerServer -Server $Server) {
        $sourceRoot = Get-CodeCheckerSourceRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot "Dockerfile") -PathType Leaf)) {
            throw "Codechecker overlay Dockerfile was not found: $sourceRoot"
        }
        Write-Host "Building codechecker overlay image: $Image"
        Invoke-DockerCommandChecked -Arguments @("build", "-t", $Image, $sourceRoot) -TimeoutSec 900 -Description "docker build codechecker overlay"
        return
    }
    if ([string](Get-ObjectValue -Object $Server -Name 'id' -Default '') -eq 'sppr') {
        $sourceRoot = Join-Path $PSScriptRoot 'sppr-mcp'
        Invoke-DockerCommandChecked -Arguments @('build', '-t', $Image, $sourceRoot) -TimeoutSec 900 -Description 'docker build SPPR MCP'
        return
    }
    if ([string](Get-ObjectValue -Object $Server -Name 'id' -Default '') -eq 'document-management') {
        $sourceRoot = Join-Path $PSScriptRoot 'document-management-mcp'
        Invoke-DockerCommandChecked -Arguments @('build', '-t', $Image, $sourceRoot) -TimeoutSec 900 -Description 'docker build 1C Document Management MCP'
        return
    }
    if (Test-BookStackProductDocsServer -Server $Server) {
        $sourceRoot = Get-BookStackProductDocsSourceRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot "Dockerfile") -PathType Leaf)) {
            throw "BookStack product docs MCP Dockerfile was not found: $sourceRoot"
        }
        Write-Host "Building BookStack product docs MCP image: $Image"
        Invoke-DockerCommandChecked -Arguments @("build", "-t", $Image, $sourceRoot) -TimeoutSec 900 -Description "docker build BookStack product docs MCP"
        return
    }
    if (Test-MantisTicketServer -Server $Server) {
        $sourceRoot = Get-MantisTicketSourceRoot
        if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot "Dockerfile") -PathType Leaf)) {
            throw "Mantis ticket MCP Dockerfile was not found: $sourceRoot"
        }
        Write-Host "Building Mantis ticket MCP image: $Image"
        Invoke-DockerCommandChecked -Arguments @("build", "-t", $Image, $sourceRoot) -TimeoutSec 900 -Description "docker build Mantis ticket MCP"
        return
    }
    Ensure-DockerImageAvailable -Image $Image
}

function Ensure-Distribution {
    param([object]$Config)
    $repo = [string](Get-ObjectValue -Object $Config -Name "distributionRepo" -Default "http://gitlabserv01.itland.local/root/MCP-vibecoding1c.git")
    Ensure-GitCheckout -Repo $repo -Path (Get-DistributionRoot -Config $Config)
}

function Read-DistributionManifest {
    param(
        [object]$Config,
        [ValidateSet("stable", "beta")][string]$Channel = "stable",
        [string]$ManifestPath = ""
    )
    $relativePath = $(if ($Channel -eq "beta") { "beta/vibecoding1c-mcp.manifest.json" } else { "vibecoding1c-mcp.manifest.json" })
    if ($ManifestPath) {
        if ($Channel -ne "stable" -or $ManifestPath -notmatch '^releases/[a-z0-9][a-z0-9-]*/vibecoding1c-mcp\.manifest\.json$') {
            throw "A stable release requires a versioned manifest under releases/<release>/vibecoding1c-mcp.manifest.json."
        }
        $relativePath = $ManifestPath
    }
    $path = Join-Path (Get-DistributionRoot -Config $Config) $relativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Distribution manifest was not found: $path"
    }
    $manifest = Read-JsonFile -Path $path
    if ($ManifestPath) {
        foreach ($server in As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @())) {
            if ([string](Get-ObjectValue -Object $server -Name "channel" -Default "") -ne "stable") { throw "Versioned release contains a non-stable server." }
            $server | Add-Member -NotePropertyName manifestPath -NotePropertyValue $ManifestPath -Force
        }
    }
    return (Add-HostVirtualServersToManifest -Manifest $manifest -Config $Config)
}

function Get-TrackedHostServerForIdentity {
    param(
        [object]$Config,
        [string]$ServerId,
        [string]$Scope,
        [string]$ConfigId = ""
    )
    $state = Read-HostState -Config $Config
    $matches = @(As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -eq $ServerId -and
        [string](Get-ObjectValue -Object $_ -Name "scope" -Default "") -eq $Scope -and
        [string](Get-ObjectValue -Object $_ -Name "configId" -Default "") -eq $ConfigId
    })
    if ($matches.Count -gt 1) {
        throw "Host state contains duplicate '$ServerId' runtimes for configId '$ConfigId'."
    }
    if ($matches.Count -eq 0) { return $null }
    return $matches[0]
}

function Get-SelectedHostServerDefinition {
    param(
        [object]$Config,
        [object]$StableServer,
        [string]$ConfigId = ""
    )
    $id = [string](Get-ObjectValue -Object $StableServer -Name "id" -Default "")
    $scope = Get-ServerScope -Server $StableServer
    $tracked = Get-TrackedHostServerForIdentity -Config $Config -ServerId $id -Scope $scope -ConfigId $ConfigId
    $channel = [string](Get-ObjectValue -Object $tracked -Name "channel" -Default "stable")
    $manifestPath = [string](Get-ObjectValue -Object $tracked -Name "manifestPath" -Default "")
    if ($channel -eq "stable" -and -not $manifestPath) { return $StableServer }
    if ($channel -notin @("stable", "beta")) { throw "Unknown tracked channel '$channel' for '$id'." }
    $manifest = Read-DistributionManifest -Config $Config -Channel $channel -ManifestPath $manifestPath
    $matches = @(As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -eq $id -and
        (Get-ServerScope -Server $_) -eq $scope
    })
    if ($matches.Count -ne 1) { throw "Beta distribution must define exactly one '$id' server for scope '$scope'." }
    $selected = $matches[0]
    if ([string](Get-ObjectValue -Object $selected -Name "mcpNameTemplate" -Default "") -ne [string](Get-ObjectValue -Object $StableServer -Name "mcpNameTemplate" -Default "")) {
        throw "Beta server '$id' would change the public MCP name."
    }
    $profile = Get-GlobalEmbeddingIndexSettings -Config $Config -Server $selected
    if ($null -ne $profile -and [string](Get-ObjectValue -Object $tracked -Name "indexGeneration" -Default "") -eq [string]$profile.indexGeneration) {
        $selected = Add-GlobalEmbeddingIndexProfile -Config $Config -Server $selected
    }
    return $selected
}

function Get-BookStackProductDocsServerDefinition {
    return [pscustomobject][ordered]@{
        id = "bookstack"
        title = "BookStack product documentation"
        scope = "global"
        embedding = $true
        image = "itl/bookstack-product-docs-mcp:local"
        internalPort = 8000
        mcpNameTemplate = "bookstack-product-docs"
        containerNameTemplate = "itl-bookstack-product-docs"
        env = @(
            [ordered]@{ name = "BOOKSTACK_BASE_URL"; from = "BOOKSTACK_BASE_URL"; required = $true },
            [ordered]@{ name = "BOOKSTACK_VIEWS_JSON"; from = "BOOKSTACK_VIEWS_JSON"; default = "{}"; required = $false },
            [ordered]@{ name = "BOOKSTACK_TOKEN_ID"; from = "BOOKSTACK_TOKEN_ID"; required = $true },
            [ordered]@{ name = "BOOKSTACK_TOKEN_SECRET"; from = "BOOKSTACK_TOKEN_SECRET"; required = $true },
            [ordered]@{ name = "BOOKSTACK_CACHE_PATH"; value = "/data/bookstack-cache.sqlite"; required = $false },
            [ordered]@{ name = "BOOKSTACK_TIMEOUT_SECONDS"; from = "BOOKSTACK_TIMEOUT_SECONDS"; default = "20"; required = $false },
            [ordered]@{ name = "BOOKSTACK_REINDEX_INTERVAL_HOURS"; from = "BOOKSTACK_REINDEX_INTERVAL_HOURS"; default = "24"; required = $false },
            [ordered]@{ name = "BOOKSTACK_INDEX_ON_STARTUP"; from = "BOOKSTACK_INDEX_ON_STARTUP"; default = "true"; required = $false },
            [ordered]@{ name = "BOOKSTACK_MAX_INDEX_PAGES"; from = "BOOKSTACK_MAX_INDEX_PAGES"; required = $false },
            [ordered]@{ name = "BOOKSTACK_SEMANTIC_MIN_SCORE"; from = "BOOKSTACK_SEMANTIC_MIN_SCORE"; required = $false },
            [ordered]@{ name = "BOOKSTACK_CHUNK_TOKENS"; from = "BOOKSTACK_CHUNK_TOKENS"; default = "1024"; required = $false },
            [ordered]@{ name = "BOOKSTACK_CHUNK_OVERLAP"; from = "BOOKSTACK_CHUNK_OVERLAP"; default = "64"; required = $false },
            [ordered]@{ name = "BOOKSTACK_EMBEDDING_PROVIDER_ORDER"; from = "BOOKSTACK_EMBEDDING_PROVIDER_ORDER"; required = $false },
            [ordered]@{ name = "BOOKSTACK_EMBEDDING_QUERY_CACHE_TTL_SECONDS"; from = "BOOKSTACK_EMBEDDING_QUERY_CACHE_TTL_SECONDS"; default = "86400"; required = $false },
            [ordered]@{ name = "RESET_DATABASE"; from = "BOOKSTACK_RESET_DATABASE"; default = "false"; required = $false },
            [ordered]@{ name = "BOOKSTACK_EMBEDDING_API_BASE"; embedding = "base"; required = $false },
            [ordered]@{ name = "BOOKSTACK_EMBEDDING_API_KEY"; embedding = "key"; required = $false },
            [ordered]@{ name = "BOOKSTACK_EMBEDDING_MODEL"; embedding = "model"; required = $false }
        )
    }
}

function Get-MantisTicketServerDefinition {
    param([object]$Config = $null)
    return [pscustomobject][ordered]@{
        id = "mantis"
        title = "Mantis ticket context"
        scope = "global"
        image = [string](Get-ObjectValue (Get-ObjectValue $Config 'mantisTicketServer' $null) 'image' 'itl/mantis-ticket-mcp:local')
        internalPort = 8000
        mcpNameTemplate = "itl-mantis-ticket-mcp"
        containerNameTemplate = "itl-mantis-ticket-mcp"
        env = @(
            [ordered]@{ name = "MANTIS_BASE_URL"; from = "MANTIS_BASE_URL"; required = $true },
            [ordered]@{ name = "MANTIS_API_TOKEN"; from = "MANTIS_API_TOKEN"; required = $true },
            [ordered]@{ name = "MANTIS_ATTACHMENT_CACHE_PATH"; value = "/data/attachments"; required = $false },
            [ordered]@{ name = "MANTIS_STATE_PATH"; value = "/data/mantis"; required = $false },
            [ordered]@{ name = "MANTIS_INDEX_ENABLED"; from = "MANTIS_INDEX_ENABLED"; default = "false"; required = $false },
            [ordered]@{ name = "MANTIS_SYNC_INTERVAL_SECONDS"; from = "MANTIS_SYNC_INTERVAL_SECONDS"; default = "30"; required = $false },
            [ordered]@{ name = "MANTIS_EMBEDDING_WORKERS"; from = "MANTIS_EMBEDDING_WORKERS"; default = "4"; required = $false },
            [ordered]@{ name = "MANTIS_EMBEDDING_BATCH_SIZE"; from = "MANTIS_EMBEDDING_BATCH_SIZE"; default = "32"; required = $false },
            [ordered]@{ name = "MANTIS_EMBEDDING_TIMEOUT_SECONDS"; from = "MANTIS_EMBEDDING_TIMEOUT_SECONDS"; default = "120"; required = $false },
            [ordered]@{ name = "MANTIS_SYNC_PROJECT_IDS"; from = "MANTIS_SYNC_PROJECT_IDS"; default = ""; required = $false },
            [ordered]@{ name = "MANTIS_MONTHLY_BUDGET_USD"; from = "MANTIS_MONTHLY_BUDGET_USD"; default = "5"; required = $false },
            [ordered]@{ name = "MANTIS_WRITE_ENABLED"; from = "MANTIS_WRITE_ENABLED"; default = "false"; required = $false },
            [ordered]@{ name = "MANTIS_WORKFLOW_FEEDBACK_SCOPE"; from = "MANTIS_WORKFLOW_FEEDBACK_SCOPE"; default = "disabled"; required = $false },
            [ordered]@{ name = "MANTIS_ATTACHMENT_EXTRACT_ENABLED"; from = "MANTIS_ATTACHMENT_EXTRACT_ENABLED"; default = "false"; required = $false },
            [ordered]@{ name = "MANTIS_OPENROUTER_API_KEY"; from = "MANTIS_OPENROUTER_API_KEY"; default = ""; required = $false },
            [ordered]@{ name = "MANTIS_TIMEOUT_SECONDS"; from = "MANTIS_TIMEOUT_SECONDS"; default = "20"; required = $false },
            [ordered]@{ name = "MANTIS_MAX_ATTACHMENT_BYTES"; from = "MANTIS_MAX_ATTACHMENT_BYTES"; default = "26214400"; required = $false },
            [ordered]@{ name = "MANTIS_MAX_INLINE_TEXT_CHARS"; from = "MANTIS_MAX_INLINE_TEXT_CHARS"; default = "16000"; required = $false },
            [ordered]@{ name = "MANTIS_OCR_ENABLED"; from = "MANTIS_OCR_ENABLED"; default = "true"; required = $false },
            [ordered]@{ name = "MANTIS_OCR_LANGUAGES"; from = "MANTIS_OCR_LANGUAGES"; default = "rus,eng"; required = $false }
        )
    }
}

function Add-HostVirtualServersToManifest {
    param([object]$Manifest, [object]$Config = $null)
    $manifestHash = Convert-ToHash -Object $Manifest
    $servers = @(As-Array (Get-ObjectValue -Object $manifestHash -Name "servers" -Default @()))
    $hasBookStack = $false
    $hasMantis = $false
    foreach ($server in $servers) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        if ($id -eq "bookstack") {
            $hasBookStack = $true
        }
        if ($id -eq "mantis") {
            $hasMantis = $true
            $pinnedImage=[string](Get-ObjectValue (Get-ObjectValue $Config 'mantisTicketServer' $null) 'image' '')
            if ($pinnedImage) { $server.image=$pinnedImage }
        }
    }
    if (-not $hasBookStack) {
        $servers += Get-BookStackProductDocsServerDefinition
    }
    if (-not $hasMantis) {
        $servers += Get-MantisTicketServerDefinition -Config $Config
    }
    if (@($servers | Where-Object { [string](Get-ObjectValue -Object $_ -Name 'id' -Default '') -eq 'sppr' }).Count -eq 0) {
        $servers += Get-SpprServerDefinition
    }
    if (@($servers | Where-Object { [string](Get-ObjectValue -Object $_ -Name 'id' -Default '') -eq 'document-management' }).Count -eq 0) {
        $servers += Get-DocumentManagementServerDefinition
    }
    $manifestHash["servers"] = $servers
    return [pscustomobject]$manifestHash
}

function Test-ConfigSpecificServerId {
    param([string]$Id)
    return ($Id -eq "code" -or $Id -eq "graph")
}

function Get-ServerScope {
    param([object]$Server)
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    $scope = [string](Get-ObjectValue -Object $Server -Name "scope" -Default "")
    if ((Test-ConfigSpecificServerId -Id $id) -and ((-not $scope) -or $scope -eq "global")) {
        return "project"
    }
    if ($scope) {
        return $scope
    }
    return "global"
}

function Get-EnabledServerIds {
    param(
        [object]$Config,
        [string]$Scope
    )
    $enabledServers = Get-ObjectValue -Object $Config -Name "enabledServers" -Default $null
    $enabled = @(As-Array (Get-ObjectValue -Object $enabledServers -Name $Scope -Default @()) | ForEach-Object { [string]$_ })
    if ($Scope -eq "global") {
        # Document Management is a shared global source whenever its source and
        # index locations are configured. It does not require a per-client MCP
        # token in corporate-network mode, so users should not have to maintain
        # a second enablement list just to receive the registry endpoint.
        $documentSettings = Get-ObjectValue -Object $Config -Name "documentManagementServer" -Default $null
        $documentConfigPath = [string](Get-ObjectValue -Object $documentSettings -Name "configPath" -Default "")
        $documentStatePath = [string](Get-ObjectValue -Object $documentSettings -Name "statePath" -Default "")
        if ($documentConfigPath -and $documentStatePath -and
            (Test-Path -LiteralPath $documentConfigPath -PathType Leaf) -and
            $enabled -notcontains "document-management") {
            $enabled += "document-management"
        }
        return @($enabled | Where-Object { -not (Test-ConfigSpecificServerId -Id $_) })
    }
    if ($Scope -eq "project") {
        $globalEnabled = @(As-Array (Get-ObjectValue -Object $enabledServers -Name "global" -Default @()) | ForEach-Object { [string]$_ })
        $configSpecificEnabled = @($globalEnabled | Where-Object { Test-ConfigSpecificServerId -Id $_ })
        return @($enabled + $configSpecificEnabled | Where-Object { $_ } | Select-Object -Unique)
    }
    return $enabled
}

function Select-TargetServerIds {
    param(
        [string[]]$Ids,
        [string]$TargetServerId = ""
    )
    if ([string]::IsNullOrWhiteSpace($TargetServerId)) {
        return @($Ids)
    }
    return @($Ids | Where-Object { $_ -eq $TargetServerId })
}

function Assert-TargetServerRequest {
    param(
        [object]$Manifest,
        [string]$TargetServerId = "",
        [string]$TargetConfigId = "",
        [string[]]$GlobalServerIds = @(),
        [string[]]$ProjectServerIds = @()
    )
    if ([string]::IsNullOrWhiteSpace($TargetServerId)) {
        return
    }

    $knownScopes = @()
    foreach ($server in As-Array (Get-ObjectValue -Object $Manifest -Name "servers" -Default @())) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        if ($id -eq $TargetServerId) {
            $knownScopes += (Get-ServerScope -Server $server)
        }
    }
    $knownScopes = @($knownScopes | Select-Object -Unique)
    if ($knownScopes.Count -eq 0) {
        throw "Server '$TargetServerId' was not found in the MCP distribution manifest."
    }

    $enabledScopes = @()
    if ($GlobalServerIds -contains $TargetServerId) {
        $enabledScopes += "global"
    }
    if ($ProjectServerIds -contains $TargetServerId) {
        $enabledScopes += "project"
    }
    if ($enabledScopes.Count -eq 0) {
        throw "Server '$TargetServerId' is present in the MCP distribution manifest but is not enabled in host.config.json enabledServers."
    }
    if ($enabledScopes -contains "global" -and -not [string]::IsNullOrWhiteSpace($TargetConfigId)) {
        throw "Server '$TargetServerId' is a global MCP server; do not pass -ConfigId with this -ServerId."
    }
}

function ConvertTo-HostBoolSetting {
    param(
        [AllowNull()][object]$Value,
        [bool]$Default = $false
    )
    if ($null -eq $Value) {
        return $Default
    }
    if ($Value -is [bool]) {
        return [bool]$Value
    }
    $text = ([string]$Value).Trim()
    if ($text -match '^(1|true|yes|on)$') {
        return $true
    }
    if ($text -match '^(0|false|no|off)$') {
        return $false
    }
    return $Default
}

function ConvertTo-HostEnvBool {
    param(
        [AllowNull()][object]$Value,
        [bool]$Default = $false
    )
    if (ConvertTo-HostBoolSetting -Value $Value -Default $Default) {
        return "true"
    }
    return "false"
}

function Test-HostEnabledServersNeedEmbedding {
    param(
        [object]$Manifest,
        [string[]]$GlobalServerIds,
        [string[]]$ProjectServerIds
    )
    foreach ($server in As-Array (Get-ObjectValue -Object $Manifest -Name "servers" -Default @())) {
        if (-not (ConvertTo-HostBoolSetting -Value (Get-ObjectValue -Object $server -Name "embedding" -Default $false) -Default $false)) {
            continue
        }
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        $scope = Get-ServerScope -Server $server
        if ($scope -eq "global" -and $GlobalServerIds -contains $id) {
            return $true
        }
        if ($scope -eq "project" -and $ProjectServerIds -contains $id) {
            return $true
        }
    }
    return $false
}

function Test-HostServerNeedsEmbedding {
    param([object]$Server)
    return (ConvertTo-HostBoolSetting -Value (Get-ObjectValue -Object $Server -Name "embedding" -Default $false) -Default $false)
}

function Get-HostEmbeddingSettings {
    param([object]$Config, [object]$Server = $null)
    $embedding = Get-ObjectValue -Object $Config -Name "embedding" -Default $null
    $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    $settingsKey = switch ($serverId) {
        "bookstack" { "bookStackProductDocsServer" }
        "docs" { "helpSearchServer" }
        "templates" { "templatesSearchServer" }
        "ssl" { "sslSearchServer" }
        default { "" }
    }
    $serverOverride = $null
    if ($settingsKey) {
        $serverSettings = Get-ObjectValue -Object $Config -Name $settingsKey -Default $null
        $configuredGeneration = [string](Get-ObjectValue -Object $serverSettings -Name "indexGeneration" -Default "")
        $selectedGeneration = [string](Get-ObjectValue -Object $Server -Name "indexGeneration" -Default "")
        if ($serverId -in @("docs", "templates", "ssl") -and
            $null -ne (Get-ObjectValue -Object $serverSettings -Name "embedding" -Default $null) -and -not $configuredGeneration) {
            throw "$settingsKey.indexGeneration is required with a per-server embedding override; changing the accepted index in place is forbidden."
        }
        if (-not $configuredGeneration -or $selectedGeneration -eq $configuredGeneration) {
            $serverOverride = Get-ObjectValue -Object $serverSettings -Name "embedding" -Default $null
        }
        if ($null -ne $serverOverride) { $embedding = $serverOverride }
    }
    if ($null -ne $serverOverride) {
        $credentialFile = [string](Get-ObjectValue -Object $embedding -Name "credentialFile" -Default "")
        if ($credentialFile) { $embedding = Read-JsonFile -Path $credentialFile }
    }
    $betaIndex = Get-BetaProjectIndexSettings -Config $Config -Server $Server
    if ($null -ne $betaIndex) {
        $embedding = Get-ObjectValue -Object $betaIndex -Name "embedding" -Default $null
        if ($null -eq $embedding) { throw "betaProjectIndex.embedding is required for fresh beta indexes." }
        $credentialFile = [string](Get-ObjectValue -Object $embedding -Name "credentialFile" -Default "")
        if ($credentialFile) { $embedding = Read-JsonFile -Path $credentialFile }
    }
    $apiBase = [string](Get-ObjectValue -Object $embedding -Name "apiBase" -Default "")
    $apiKey = [string](Get-ObjectValue -Object $embedding -Name "apiKey" -Default "")
    if ($null -ne $serverOverride -and $apiBase -and -not $apiKey) {
        throw "Server '$serverId' remote embedding requires its configured API key; no CPU fallback is allowed."
    }
    $mode = $(if ([string]::IsNullOrWhiteSpace($apiKey)) { "cpu" } else { "openai" })
    $model = [string](Get-ObjectValue -Object $embedding -Name "model" -Default $(if ($mode -eq "cpu") { "intfloat/multilingual-e5-base" } else { "" }))
    if ([string]::IsNullOrWhiteSpace($model)) {
        throw "Standalone vibecoding1c MCP host embedding.model is required because an enabled server needs embeddings. Set it to 'intfloat/multilingual-e5-base' unless you explicitly need another model."
    }
    if ($mode -eq "openai" -and [string]::IsNullOrWhiteSpace($apiBase)) {
        throw "Standalone vibecoding1c MCP host embedding.apiBase is required when embedding.apiKey is set."
    }
    if ($null -ne $betaIndex -and $mode -ne "openai") { throw "Fresh beta project indexes require explicit remote embedding credentials." }
    return [pscustomobject]@{
        mode = $mode
        apiBase = $apiBase.TrimEnd("/")
        apiKey = $apiKey
        model = $model
    }
}

function Get-GlobalEmbeddingIndexSettings {
    param([object]$Config, [object]$Server)
    $key = switch ([string](Get-ObjectValue -Object $Server -Name "id" -Default "")) {
        "docs" { "helpSearchServer" }
        "templates" { "templatesSearchServer" }
        "ssl" { "sslSearchServer" }
        default { "" }
    }
    if (-not $key) { return $null }
    $settings = Get-ObjectValue -Object $Config -Name $key -Default $null
    $generation = [string](Get-ObjectValue -Object $settings -Name "indexGeneration" -Default "")
    if (-not $generation) { return $null }
    if ($generation -notmatch '^[a-z0-9][a-z0-9-]{0,31}$') { throw "$key.indexGeneration must be a lowercase slug of at most 32 characters." }
    if ($null -eq (Get-ObjectValue -Object $settings -Name "embedding" -Default $null)) { throw "$key.embedding is required with indexGeneration." }
    return $settings
}

function Add-GlobalEmbeddingIndexProfile {
    param([object]$Config, [object]$Server)
    $settings = Get-GlobalEmbeddingIndexSettings -Config $Config -Server $Server
    if ($null -eq $settings) { return $Server }
    $generation = [string]$settings.indexGeneration
    $copy = Convert-ToHash -Object $Server
    $copy["indexGeneration"] = $generation
    $copy["containerNameTemplate"] = [string]$Server.containerNameTemplate + "-$generation"
    $indexPath = switch ([string]$Server.id) { docs { "/app/index" }; templates { "/app/chroma_db" }; ssl { "/app/zvec_db" } }
    $volumes = @()
    $found = 0
    foreach ($entry in As-Array (Get-ObjectValue -Object $Server -Name "volumes" -Default @())) {
        $volume = Convert-ToHash -Object $entry
        if ([string]$volume.to -eq $indexPath) {
            if ([string]$volume.from -ne "PATH_BASES" -or -not [string]$volume.subdir) { throw "Global '$($Server.id)' has no versioned index directory to migrate." }
            $volume["subdir"] = [string]$volume.subdir + "-$generation"
            $found++
        }
        $volumes += [pscustomobject]$volume
    }
    if ($found -ne 1) { throw "Global '$($Server.id)' must have exactly one index mount." }
    $copy["volumes"] = $volumes
    return [pscustomobject]$copy
}

function Get-HostEmbeddingProbeBase {
    param([string]$ApiBase)
    try {
        $uri = [System.Uri]$ApiBase
    } catch {
        throw "Standalone vibecoding1c MCP host embedding.apiBase is not a valid absolute URL: $ApiBase"
    }
    if (-not $uri.IsAbsoluteUri) {
        throw "Standalone vibecoding1c MCP host embedding.apiBase must be an absolute URL: $ApiBase"
    }
    $builder = [System.UriBuilder]::new($uri)
    $apiHost = $uri.Host.ToLowerInvariant()
    if ($apiHost -eq "host.docker.internal" -or $apiHost -eq "localhost" -or $apiHost -eq "127.0.0.1") {
        $builder.Host = "127.0.0.1"
    }
    return $builder.Uri.AbsoluteUri.TrimEnd("/")
}

function Get-HostEmbeddingModelsUri {
    param([string]$ApiBase)
    $probeBase = Get-HostEmbeddingProbeBase -ApiBase $ApiBase
    if (([uri]$probeBase).Host -eq "openrouter.ai") { return "$probeBase/embeddings/models" }
    return "$probeBase/models"
}

function Get-HostEmbeddingModelIds {
    param([AllowNull()][object]$Response)
    $ids = @()
    $items = Get-ObjectValue -Object $Response -Name "data" -Default $Response
    foreach ($item in As-Array $items) {
        if ($item -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($item)) {
                $ids += $item
            }
            continue
        }
        $id = [string](Get-ObjectValue -Object $item -Name "id" -Default "")
        if (-not [string]::IsNullOrWhiteSpace($id)) {
            $ids += $id
        }
    }
    return @($ids)
}

function Test-HostEmbeddingModelPresent {
    param(
        [AllowNull()][object]$Response,
        [string]$Model
    )
    $matches = @((Get-HostEmbeddingModelIds -Response $Response) | Where-Object { $_ -eq $Model })
    return ($matches.Count -gt 0)
}

function Test-HostEmbeddingEndpointReady {
    param(
        [string]$ApiBase,
        [string]$Model,
        [string]$ApiKey = ""
    )
    try {
        $headers = @{}
        if ($ApiKey) { $headers.Authorization = "Bearer $ApiKey" }
        $response = Invoke-RestMethod -Uri (Get-HostEmbeddingModelsUri -ApiBase $ApiBase) -Headers $headers -TimeoutSec 5
        return (Test-HostEmbeddingModelPresent -Response $response -Model $Model)
    } catch {
        return $false
    }
}

function Test-HostEmbeddingApiBaseIsLocal {
    param([string]$ApiBase)
    try {
        $uri = [System.Uri]$ApiBase
    } catch {
        return $false
    }
    $apiHost = $uri.Host.ToLowerInvariant()
    return ($apiHost -eq "host.docker.internal" -or $apiHost -eq "localhost" -or $apiHost -eq "127.0.0.1")
}

function Invoke-HostLmsCommand {
    param([string[]]$Arguments)
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & lms @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    return [pscustomobject]@{
        exitCode = [int]$exitCode
        output = (@($output) | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
    }
}

function Get-HostLmsCommand {
    return (Get-Command lms -ErrorAction SilentlyContinue)
}

function Invoke-HostLmsRequiredCommand {
    param(
        [string[]]$Arguments,
        [string]$Description
    )
    $result = Invoke-HostLmsCommand -Arguments $Arguments
    if ($result.exitCode -ne 0) {
        $output = ([string]$result.output).Trim()
        if ($output) {
            throw "Standalone vibecoding1c MCP host failed to $Description. Command: lms $($Arguments -join ' '). Exit code: $($result.exitCode). Output: $output"
        }
        throw "Standalone vibecoding1c MCP host failed to $Description. Command: lms $($Arguments -join ' '). Exit code: $($result.exitCode)."
    }
}

function Ensure-HostEmbeddingModel {
    param(
        [object]$Config,
        [object]$Manifest,
        [string[]]$GlobalServerIds,
        [string[]]$ProjectServerIds,
        [object]$Server = $null
    )
    if ($null -eq $Server -and @($GlobalServerIds).Count -eq 1 -and $GlobalServerIds -contains "bookstack" -and -not $ProjectServerIds) {
        $Server = Get-BookStackProductDocsServerDefinition
    }
    if ($null -eq $Server -and -not (Test-HostEnabledServersNeedEmbedding -Manifest $Manifest -GlobalServerIds $GlobalServerIds -ProjectServerIds $ProjectServerIds)) {
        return
    }

    $settings = Get-HostEmbeddingSettings -Config $Config -Server $Server
    Write-Host "Standalone embedding mode: $($settings.mode)"
    Write-Host "Standalone embedding model: $($settings.model)"
    if ($settings.mode -eq "cpu") {
        Write-Host "Standalone embedding uses built-in CPU model; LM Studio bootstrap is skipped."
        return
    }

    $probeBase = Get-HostEmbeddingProbeBase -ApiBase $settings.apiBase
    $modelsUri = Get-HostEmbeddingModelsUri -ApiBase $settings.apiBase
    Write-Host "Standalone embedding probe: $modelsUri"

    if (Test-HostEmbeddingEndpointReady -ApiBase $settings.apiBase -Model $settings.model -ApiKey $settings.apiKey) {
        Write-Host "Standalone embedding endpoint is ready for model: $($settings.model)"
        return
    }

    if (-not (Test-HostEmbeddingApiBaseIsLocal -ApiBase $settings.apiBase)) {
        throw "Standalone embedding catalog '$modelsUri' did not confirm model '$($settings.model)'. Check endpoint credentials/model and retry before starting containers."
    }

    $lms = Get-HostLmsCommand
    if ($null -eq $lms) {
        throw "Standalone vibecoding1c MCP host needs LM Studio CLI 'lms' to load embedding model '$($settings.model)' for '$probeBase', but 'lms' was not found. Install LM Studio CLI, or start an OpenAI-compatible embedding endpoint manually before starting containers."
    }

    $uri = [System.Uri]$probeBase
    $port = $uri.Port
    if ($port -le 0) {
        $port = if ($uri.Scheme -eq "https") { 443 } else { 80 }
    }

    Invoke-HostLmsRequiredCommand -Arguments @("get", $settings.model) -Description "download embedding model '$($settings.model)'"
    Invoke-HostLmsRequiredCommand -Arguments @("load", $settings.model) -Description "load embedding model '$($settings.model)'"
    $serverStart = Invoke-HostLmsCommand -Arguments @("server", "start", "--port", ([string]$port))

    if (Test-HostEmbeddingEndpointReady -ApiBase $settings.apiBase -Model $settings.model -ApiKey $settings.apiKey) {
        Write-Host "Standalone embedding endpoint is ready for model: $($settings.model)"
        return
    }

    $serverOutput = ([string]$serverStart.output).Trim()
    if ($serverStart.exitCode -ne 0 -and $serverOutput) {
        throw "Standalone vibecoding1c MCP host could not start LM Studio server on port $port. Command: lms server start --port $port. Exit code: $($serverStart.exitCode). Output: $serverOutput"
    }
    if ($serverStart.exitCode -ne 0) {
        throw "Standalone vibecoding1c MCP host could not start LM Studio server on port $port. Command: lms server start --port $port. Exit code: $($serverStart.exitCode)."
    }
    throw "Standalone vibecoding1c MCP host loaded '$($settings.model)', but '$modelsUri' still does not list that model. Check LM Studio server state before starting containers."
}

function Get-ConfigWorkRoot {
    param(
        [object]$Config,
        [string]$ConfigId
    )
    return (Join-Path (Join-Path (Get-StateRoot -Config $Config) "configs") $ConfigId)
}

function Get-SourceRoot {
    param(
        [object]$Config,
        [string]$ConfigId
    )
    return (Join-Path (Join-Path (Get-StateRoot -Config $Config) "sources") $ConfigId)
}

function Resolve-ConfigSourcePath {
    param(
        [object]$Config,
        [object]$Configuration,
        [string]$ConfigId
    )
    $sourcePath = [string](Get-ObjectValue -Object $Configuration -Name "sourcePath" -Default "")
    if (-not $sourcePath) {
        return Get-SourceRoot -Config $Config -ConfigId $ConfigId
    }
    return Get-FullPath $sourcePath
}

function Assert-ConfigurationSourceSettings {
    param(
        [object]$Configuration,
        [string]$ConfigId
    )
    $sourceRepo = [string](Get-ObjectValue -Object $Configuration -Name "sourceRepo" -Default "")
    $sourcePath = [string](Get-ObjectValue -Object $Configuration -Name "sourcePath" -Default "")
    if ($sourceRepo -and $sourcePath) {
        throw "Configuration '$configId' must use either sourceRepo or sourcePath, not both."
    }
    if (-not $sourceRepo -and -not $sourcePath) {
        throw "Configuration '$configId' must set sourceRepo for Git dumps or sourcePath for local XML dumps."
    }
}

function Get-ConfigSubPath {
    param(
        [string]$Root,
        [string]$RelativePath
    )
    $path = if ($RelativePath) { $RelativePath } else { "." }
    if ($path -eq ".") {
        return ([System.IO.Path]::GetFullPath($Root))
    }
    return (Join-PathIfRelative -Root $Root -Path $path)
}

function New-TimestampedFilePath {
    param(
        [string]$Directory,
        [string]$Prefix,
        [string]$Extension
    )
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    $timestamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
    return (Join-Path $Directory "$Prefix$timestamp$Extension")
}

function Write-HostPhase {
    param([string]$Message)
    Write-Host ""
    Write-Host "== $Message =="
}

function Ensure-MetadataTool {
    param([object]$Config)
    $toolRoot = Join-Path (Join-Path (Get-StateRoot -Config $Config) "tools") "norkins-metadata"
    Ensure-GitCheckout -Repo "https://github.com/norkins/metadata.git" -Path $toolRoot
    return $toolRoot
}

function Invoke-PythonMetadataGenerator {
    param(
        [string]$PythonPath,
        [string]$ScriptPath,
        [string]$ConfigPath,
        [string]$LogPath
    )
    $result = Invoke-ProcessCapture -FilePath $PythonPath -Arguments @("-B", $ScriptPath, "--config", $ConfigPath)
    $lines = @($result.lines)
    Write-Text -Path $LogPath -Value (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
    foreach ($line in $lines) {
        if ($line) {
            Write-Host $line
        }
    }
    return [int]$result.exitCode
}

function Write-MetadataDiagnosticsSummary {
    param([string]$DiagnosticsRoot)
    $diagnosticsPath = Join-Path $DiagnosticsRoot "report-diagnostics.json"
    $statsPath = Join-Path $DiagnosticsRoot "report-stats.json"
    if (Test-Path -LiteralPath $statsPath -PathType Leaf) {
        try {
            $stats = Read-JsonFile -Path $statsPath
            Write-Host "norkins/metadata stats: objects=$((Get-ObjectValue -Object $stats -Name 'mainConfigurationObjects' -Default 0)) warnings=$((Get-ObjectValue -Object $stats -Name 'warnings' -Default 0)) errors=$((Get-ObjectValue -Object $stats -Name 'errors' -Default 0))"
        } catch {
            Write-Host "WARNING: failed to read norkins/metadata stats: $statsPath"
        }
    }
    if (-not (Test-Path -LiteralPath $diagnosticsPath -PathType Leaf)) {
        return
    }
    Write-Host "norkins/metadata diagnostics: $diagnosticsPath"
    try {
        $diagnostics = Read-JsonFile -Path $diagnosticsPath
        foreach ($event in @(As-Array (Get-ObjectValue -Object $diagnostics -Name "errors" -Default @())) | Select-Object -First 10) {
            $code = Get-ObjectValue -Object $event -Name "code" -Default "<unknown>"
            $message = Get-ObjectValue -Object $event -Name "message" -Default ""
            $path = Get-ObjectValue -Object $event -Name "path" -Default ""
            Write-Host "  ERROR ${code}: $message $path"
        }
        foreach ($event in @(As-Array (Get-ObjectValue -Object $diagnostics -Name "warnings" -Default @())) | Select-Object -First 10) {
            $code = Get-ObjectValue -Object $event -Name "code" -Default "<unknown>"
            $message = Get-ObjectValue -Object $event -Name "message" -Default ""
            $count = Get-ObjectValue -Object $event -Name "count" -Default ""
            $countText = $(if ($count) { " count=$count" } else { "" })
            Write-Host "  WARNING ${code}${countText}: $message"
        }
    } catch {
        Write-Host "WARNING: failed to read norkins/metadata diagnostics: $diagnosticsPath"
    }
}

function Get-XmlDirectChildText {
    param(
        [AllowNull()][object]$Node,
        [string]$LocalName
    )
    if ($null -eq $Node) {
        return ""
    }
    foreach ($child in @($Node.ChildNodes)) {
        if ($child.NodeType -eq [System.Xml.XmlNodeType]::Element -and $child.LocalName -eq $LocalName) {
            return ([string]$child.InnerText).Trim()
        }
    }
    return ""
}

function Read-ConfigurationXmlInfo {
    param(
        [string]$MainConfigRoot,
        [string]$FallbackName,
        [string]$FallbackVersion = ""
    )
    $result = [ordered]@{
        configurationName = $FallbackName
        configurationVersion = $FallbackVersion
    }
    $configurationXmlPath = Join-Path $MainConfigRoot "Configuration.xml"
    if (-not (Test-Path -LiteralPath $configurationXmlPath -PathType Leaf)) {
        return [pscustomobject]$result
    }
    try {
        [xml]$xml = Read-Text -Path $configurationXmlPath
        $propertiesNodes = $xml.SelectNodes("//*[local-name()='Configuration']/*[local-name()='Properties']")
        if ($propertiesNodes.Count -eq 0) {
            $propertiesNodes = $xml.SelectNodes("//*[local-name()='Properties']")
        }
        if ($propertiesNodes.Count -gt 0) {
            $name = Get-XmlDirectChildText -Node $propertiesNodes[0] -LocalName "Name"
            $version = Get-XmlDirectChildText -Node $propertiesNodes[0] -LocalName "Version"
            if ($name) {
                $result["configurationName"] = $name
            }
            if ($version) {
                $result["configurationVersion"] = $version
            }
        }
    } catch {
        Write-Host "WARNING: failed to read configuration metadata from $configurationXmlPath`: $($_.Exception.Message)"
    }
    return [pscustomobject]$result
}

function Get-ConfigurationState {
    param(
        [object]$Config,
        [object]$Configuration
    )
    $configId = [string](Get-ObjectValue -Object $Configuration -Name "configId" -Default "")
    if (-not $configId) {
        throw "Configuration entry has no configId."
    }
    Assert-ConfigurationSourceSettings -Configuration $Configuration -ConfigId $configId
    $sourceRoot = Resolve-ConfigSourcePath -Config $Config -Configuration $Configuration -ConfigId $configId
    $sourceRepo = [string](Get-ObjectValue -Object $Configuration -Name "sourceRepo" -Default "")
    $sourcePath = [string](Get-ObjectValue -Object $Configuration -Name "sourcePath" -Default "")
    $sourceLabel = [string](Get-ObjectValue -Object $Configuration -Name "sourceLabel" -Default "")
    $sourceBranch = [string](Get-ObjectValue -Object $Configuration -Name "sourceBranch" -Default "")
    $title = [string](Get-ObjectValue -Object $Configuration -Name "title" -Default $configId)
    if ($sourceRepo) {
        Ensure-GitCheckout -Repo $sourceRepo -Path $sourceRoot -Branch $sourceBranch
    } elseif (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
        throw "Configuration '$configId' sourcePath was not found: $sourceRoot"
    }

    $sourceCommit = ""
    $sourceStatus = ""
    $mainPath = [string](Get-ObjectValue -Object $Configuration -Name "mainConfigPath" -Default "src/cf")
    $treeHash = ""
    $contentTreeHash = ""
    $source = $sourceRepo
    if ($sourceRepo) {
        try {
            $sourceCommit = ((Get-GitOutput -Root $sourceRoot -Arguments @("rev-parse", "HEAD")) -join "").Trim()
            $sourceStatus = ((& git -C $sourceRoot status --porcelain) -join "`n")
        } catch {
            $sourceCommit = ""
            $sourceStatus = "<not-git>"
        }
        try {
            $normalized = ($mainPath -replace "\\", "/").Trim("/")
            $treeRef = if ($normalized) { "HEAD:$normalized" } else { "HEAD^{tree}" }
            $treeHash = ((Get-GitOutput -Root $sourceRoot -Arguments @("rev-parse", $treeRef)) -join "").Trim()
            $contentTreeHash = $treeHash
        } catch {
            $treeHash = "<missing>"
            $contentTreeHash = "<missing>"
        }
    } else {
        $source = $(if ($sourceLabel) { $sourceLabel } else { "local:$configId" })
        $sourceCommit = ""
        $sourceStatus = "local-source"
        $mainConfigRoot = Get-ConfigSubPath -Root $sourceRoot -RelativePath $mainPath
        $treeHash = Get-DirectoryFingerprint -Path $mainConfigRoot
        $contentTreeHash = Get-DirectoryFingerprint -Path $mainConfigRoot -ExcludeRelativePaths @("ConfigDumpInfo.xml")
    }

    $workRoot = Get-ConfigWorkRoot -Config $Config -ConfigId $configId
    $configurationInfo = Read-ConfigurationXmlInfo -MainConfigRoot (Get-ConfigSubPath -Root $sourceRoot -RelativePath $mainPath) -FallbackName $title
    $metadataRoot = Join-Path $workRoot "metadata"
    $diagnosticsRoot = Join-Path $workRoot "diagnostics"
    $logsRoot = Join-Path $workRoot "logs"
    $reportFileName = [string](Get-ObjectValue -Object $Configuration -Name "reportFileName" -Default "Report.txt")
    $reportPath = Join-Path $metadataRoot $reportFileName
    return [pscustomobject]@{
        configId = $configId
        title = $title
        configurationName = [string]$configurationInfo.configurationName
        configurationVersion = [string]$configurationInfo.configurationVersion
        source = $source
        sourceRoot = $sourceRoot
        sourceCommit = $sourceCommit
        sourceFingerprint = "commit=$sourceCommit|$mainPath=$treeHash|worktree=$(if ($sourceStatus) { $sourceStatus } else { '<clean>' })"
        sourceContentFingerprint = "commit=$sourceCommit|$mainPath=$contentTreeHash"
        mainConfigPath = $mainPath
        extensionPath = [string](Get-ObjectValue -Object $Configuration -Name "extensionPath" -Default "")
        metadataRoot = $metadataRoot
        diagnosticsRoot = $diagnosticsRoot
        logsRoot = $logsRoot
        reportPath = $reportPath
        reportHash = (Get-FileSha256OrEmpty -Path $reportPath)
        indexedAt = ""
    }
}

function Refresh-Configuration {
    param(
        [object]$Config,
        [object]$Configuration
    )
    $state = Get-ConfigurationState -Config $Config -Configuration $Configuration
    $toolRoot = Ensure-MetadataTool -Config $Config
    New-Item -ItemType Directory -Force -Path $state.metadataRoot, $state.diagnosticsRoot, $state.logsRoot | Out-Null
    $mainConfigRoot = Get-ConfigSubPath -Root $state.sourceRoot -RelativePath $state.mainConfigPath
    if (-not (Test-Path -LiteralPath $mainConfigRoot -PathType Container)) {
        throw "Configuration '$($state.configId)' mainConfigPath was not found: $mainConfigRoot. Check sourceRepo/sourcePath and mainConfigPath. For local dumps stored directly under sourcePath, set mainConfigPath to '.'."
    }
    $generatorConfigPath = Join-Path (Get-ConfigWorkRoot -Config $Config -ConfigId $state.configId) "generate-config-report.json"
    $generatorConfig = [ordered]@{
        project = $state.configId
        repoPath = $state.sourceRoot
        mainConfigPath = $state.mainConfigPath
        mainConfigRequired = $true
        extensionPath = $state.extensionPath
        extensionRequired = $false
        outputPath = $state.metadataRoot
        reportFileName = [System.IO.Path]::GetFileName($state.reportPath)
        diagnosticsPath = $state.diagnosticsRoot
        logsPath = $state.logsRoot
        encoding = "utf-8"
        warningsAsErrors = $false
        buildXmlOverrides = $true
        generatorSettingsPath = (Join-Path (Get-ConfigWorkRoot -Config $Config -ConfigId $state.configId) "settings.generated.json")
    }
    Write-JsonFile -Path $generatorConfigPath -Value $generatorConfig
    $scriptPath = Join-Path $toolRoot "generate_config_report.py"
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "norkins/metadata generator was not found: $scriptPath"
    }
    Write-HostPhase "Refreshing metadata for configId $($state.configId)"
    Write-Host "Configuration title: $($state.title)"
    if ($state.configurationName -or $state.configurationVersion) {
        Write-Host "Configuration metadata: name=$($state.configurationName) version=$($state.configurationVersion)"
    }
    Write-Host "Source root: $($state.sourceRoot)"
    Write-Host "mainConfigPath: $($state.mainConfigPath)"
    Write-Host "Resolved main config root: $mainConfigRoot"
    Write-Host "Report output: $($state.reportPath)"
    Write-Host "Diagnostics root: $($state.diagnosticsRoot)"
    Write-Host "Generator config: $generatorConfigPath"
    Write-Host "Generator script: $scriptPath"
    if (-not $DryRun) {
        $pythonPath = Ensure-PythonRuntime -Config $Config
        $pythonLogPath = New-TimestampedFilePath -Directory $state.logsRoot -Prefix "norkins-metadata-" -Extension ".log"
        Write-Host "Python runtime: $pythonPath"
        Write-Host "Python log: $pythonLogPath"
        Write-Host "Running norkins/metadata report generation..."
        $exitCode = Invoke-PythonMetadataGenerator -PythonPath $pythonPath -ScriptPath $scriptPath -ConfigPath $generatorConfigPath -LogPath $pythonLogPath
        Write-Host "norkins/metadata exit code: $exitCode"
        if ($exitCode -eq 1) {
            Write-Host "norkins/metadata completed for configId $($state.configId) with warnings."
            Write-MetadataDiagnosticsSummary -DiagnosticsRoot $state.diagnosticsRoot
        } elseif ($exitCode -ne 0) {
            Write-MetadataDiagnosticsSummary -DiagnosticsRoot $state.diagnosticsRoot
            throw "norkins/metadata failed for configId $($state.configId) with exit code $exitCode. Python: $pythonPath. Generator config: $generatorConfigPath. Python log: $pythonLogPath. Source root: $($state.sourceRoot). mainConfigPath: $($state.mainConfigPath). Resolved main config root: $mainConfigRoot."
        }
    }
    if (-not $DryRun -and -not (Test-Path -LiteralPath $state.reportPath -PathType Leaf)) {
        throw "norkins/metadata did not create Report.txt for configId $($state.configId): $($state.reportPath). Diagnostics root: $($state.diagnosticsRoot)."
    }
    $state.reportHash = Get-FileSha256OrEmpty -Path $state.reportPath
    $state.indexedAt = (Get-Date).ToString("o")
    Write-Host "Report.txt ready for configId $($state.configId): $($state.reportPath)"
    Write-Host "Report hash: $($state.reportHash)"
    Write-Host "Indexed at: $($state.indexedAt)"
    return $state
}

function Update-HostStateConfigurations {
    param(
        [object]$Config,
        [object[]]$ConfigStates
    )
    $state = Read-HostState -Config $Config
    $hash = Convert-ToHash -Object $state
    $updatedById = @{}
    foreach ($configState in @($ConfigStates)) {
        $configId = [string](Get-ObjectValue -Object $configState -Name "configId" -Default "")
        if ($configId) {
            $updatedById[$configId] = $true
        }
    }
    $configurations = @()
    foreach ($existing in As-Array (Get-ObjectValue -Object $state -Name "configurations" -Default @())) {
        $existingId = [string](Get-ObjectValue -Object $existing -Name "configId" -Default "")
        if ($existingId -and $updatedById.ContainsKey($existingId)) {
            continue
        }
        $configurations += $existing
    }
    $configurations += @($ConfigStates)
    $hash["configurations"] = $configurations
    Write-HostState -Config $Config -State $hash
}

function Get-HostServerStateKey {
    param([object]$ServerState)
    $scope = [string](Get-ObjectValue -Object $ServerState -Name "scope" -Default "")
    $configId = [string](Get-ObjectValue -Object $ServerState -Name "configId" -Default "")
    $id = [string](Get-ObjectValue -Object $ServerState -Name "id" -Default "")
    if ($scope -and $id) {
        return "$scope|$configId|$id"
    }
    $containerName = [string](Get-ObjectValue -Object $ServerState -Name "containerName" -Default "")
    if ($containerName) {
        return "container:$containerName"
    }
    $composeProject = [string](Get-ObjectValue -Object $ServerState -Name "composeProject" -Default "")
    if ($composeProject) {
        return "compose:$composeProject"
    }
    $name = [string](Get-ObjectValue -Object $ServerState -Name "name" -Default "")
    if ($name) {
        return "name:$name"
    }
    return "$scope|$configId|$id"
}

function Update-HostStateServers {
    param(
        [object]$Config,
        [object[]]$ServerStates
    )
    $state = Read-HostState -Config $Config
    $hash = Convert-ToHash -Object $state
    $updatedByKey = @{}
    foreach ($serverState in @($ServerStates)) {
        $key = Get-HostServerStateKey -ServerState $serverState
        if ($key) {
            $updatedByKey[$key] = $true
        }
    }
    $servers = @()
    foreach ($existing in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $key = Get-HostServerStateKey -ServerState $existing
        if ($key -and $updatedByKey.ContainsKey($key)) {
            continue
        }
        $servers += $existing
    }
    $servers += @($ServerStates)
    $hash["servers"] = $servers
    Write-HostState -Config $Config -State $hash
}

function Refresh-HostConfigurations {
    param(
        [object]$Config,
        [string]$TargetConfigId = ""
    )
    Ensure-Distribution -Config $Config
    $states = @()
    $matched = $false
    foreach ($configuration in As-Array (Get-ObjectValue -Object $Config -Name "configurations" -Default @())) {
        $configIdValue = [string](Get-ObjectValue -Object $configuration -Name "configId" -Default "")
        if ($TargetConfigId -and $configIdValue -ne $TargetConfigId) {
            continue
        }
        $matched = $true
        $states += Refresh-Configuration -Config $Config -Configuration $configuration
    }
    if ($TargetConfigId -and -not $matched) {
        throw "Configuration '$TargetConfigId' was not found in host config."
    }
    Update-HostStateConfigurations -Config $Config -ConfigStates $states
    return @($states)
}

function Invoke-HostConfigDumpHelper {
    param(
        [string]$ResolvedConfigPath,
        [string]$TargetConfigId = ""
    )
    $dumpScript = Join-Path $PSScriptRoot "export-1c-config-dump.ps1"
    if (-not (Test-Path -LiteralPath $dumpScript -PathType Leaf)) {
        throw "Config dump helper was not found: $dumpScript"
    }
    $args = @("-ExecutionPolicy", "Bypass", "-File", $dumpScript, "-ConfigPath", $ResolvedConfigPath)
    if ($TargetConfigId) {
        $args += @("-ConfigId", $TargetConfigId)
    }
    if ($DryRun) {
        $args += "-DryRun"
    }
    & powershell @args | ForEach-Object { Write-Host ([string]$_) }
    if ($LASTEXITCODE -ne 0) {
        throw "Config dump helper failed with exit code $LASTEXITCODE."
    }
}

function Get-HostPort {
    param(
        [object]$Config,
        [string]$Scope,
        [int]$Index,
        [int]$ConfigIndex = 0
    )
    $ranges = Get-ObjectValue -Object $Config -Name "portRanges" -Default $null
    if ($Scope -eq "global") {
        return ([int](Get-ObjectValue -Object $ranges -Name "globalStart" -Default 18000) + $Index)
    }
    return ([int](Get-ObjectValue -Object $ranges -Name "projectStart" -Default 18100) + ($ConfigIndex * 100) + $Index)
}

function Get-HostSecretValues {
    param([object]$Config)
    $distributionRoot = Get-DistributionRoot -Config $Config
    $values = Read-DotEnv -Path (Join-Path $distributionRoot "config.env")
    $configSecrets = Convert-ToHash -Object (Get-ObjectValue -Object $Config -Name "secrets" -Default $null)
    foreach ($key in @($configSecrets.Keys)) {
        $value = [string]$configSecrets[$key]
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $values[$key] = $value
        }
    }
    return $values
}

function Get-TemplatesBetaOperatorToken {
    param([object]$Config, [string]$ServerId, [string]$Channel, [switch]$Modern)
    if ($ServerId -ne "templates" -or ($Channel -ne "beta" -and -not $Modern)) { return "" }
    $settings = Get-ObjectValue -Object $Config -Name "templatesSearchServer" -Default $null
    $enabled = Get-ObjectValue -Object $settings -Name "enableWriteTools" -Default $false
    if ($enabled -isnot [bool]) { throw "templatesSearchServer.enableWriteTools must be a JSON boolean." }
    if (-not $enabled) { return "" }
    $secrets = Get-HostSecretValues -Config $Config
    $token = [string]$secrets["MCP_OPERATOR_TOKEN"]
    if ($token.Length -lt 32 -or @($token.ToCharArray() | Select-Object -Unique).Count -lt 8 -or $token -match '[\r\n]') {
        throw "Beta Templates write tools require a local MCP_OPERATOR_TOKEN with at least 32 characters and 8 distinct characters."
    }
    return $token
}

function Get-HostLocalValues {
    param(
        [object]$Config,
        [object]$ConfigState = $null,
        [switch]$ForceResetDatabase
    )
    $help = Get-ObjectValue -Object $Config -Name "helpSearchServer" -Default $null
    $ssl = Get-ObjectValue -Object $Config -Name "sslSearchServer" -Default $null
    $code = Get-ObjectValue -Object $Config -Name "codeMetadataSearchServer" -Default $null
    $graph = Get-ObjectValue -Object $Config -Name "graphMetadataSearchServer" -Default $null
    $bookstack = Get-ObjectValue -Object $Config -Name "bookStackProductDocsServer" -Default $null
    $mantis = Get-ObjectValue -Object $Config -Name "mantisTicketServer" -Default $null
    $platformBinPath = [string](Get-ObjectValue -Object $help -Name "platformBinPath" -Default "")
    $platformVersion = [string](Get-ObjectValue -Object $help -Name "platformVersion" -Default "")
    $bspVersion = [string](Get-ObjectValue -Object $ssl -Name "bspVersion" -Default "")
    $bookStackCachePath = [string](Get-ObjectValue -Object $bookstack -Name "cachePath" -Default (Join-Path (Get-StateRoot -Config $Config) "bookstack-product-docs"))
    $mantisAttachmentCachePath = [string](Get-ObjectValue -Object $mantis -Name "attachmentCachePath" -Default (Join-Path (Join-Path (Get-StateRoot -Config $Config) "mantis-ticket") "attachments"))
    $mantisStatePath = [string](Get-ObjectValue -Object $mantis -Name "statePath" -Default (Join-Path (Join-Path (Get-StateRoot -Config $Config) "mantis-ticket") "index"))
    $mantisOcr = Get-ObjectValue -Object $mantis -Name "ocr" -Default $null
    $defaultResetDatabase = "false"
    $codeResetDatabase = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $code -Name "resetDatabase" -Default $false) -Default $false)
    $graphResetDatabase = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $graph -Name "resetDatabase" -Default $false) -Default $false)
    $bookStackResetDatabase = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $bookstack -Name "resetDatabase" -Default $false) -Default $false)
    return [ordered]@{
        PATH_METADATA = $(if ($ConfigState) { $ConfigState.metadataRoot } else { "" })
        PATH_CODE = $(if ($ConfigState) { Get-ConfigSubPath -Root $ConfigState.sourceRoot -RelativePath $ConfigState.mainConfigPath } else { "" })
        PATH_BASES = (Join-Path (Get-StateRoot -Config $Config) "bases")
        PATH_MODEL_CACHE = (Join-Path (Get-StateRoot -Config $Config) "model-cache")
        PATH_BOOKSTACK_CACHE = (Get-FullPath $bookStackCachePath)
        PATH_MANTIS_ATTACHMENT_CACHE = (Get-FullPath $mantisAttachmentCachePath)
        PATH_MANTIS_STATE = (Get-FullPath $mantisStatePath)
        PATH_1C_BIN = $(if ($platformBinPath) { Get-FullPath $platformBinPath } else { "" })
        PLATFORM_VERSION = $platformVersion
        HELP_PLATFORM_VERSION = $platformVersion
        SSL_VERSION = $bspVersion
        BSP_VERSION = $bspVersion
        RESET_DATABASE = $defaultResetDatabase
        CODE_RESET_DATABASE = $codeResetDatabase
        CODE_REINDEX_INTERVAL_HOURS = [string](Get-ObjectValue -Object $code -Name "reindexIntervalHours" -Default "")
        GRAPH_RESET_DATABASE = $graphResetDatabase
        GRAPH_REINDEX_INTERVAL_HOURS = [string](Get-ObjectValue -Object $graph -Name "reindexIntervalHours" -Default "")
        GRAPH_AUTO_UPDATE_ON_STARTUP = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $graph -Name "autoUpdateOnStartup" -Default $true) -Default $true)
        BOOKSTACK_BASE_URL = [string](Get-ObjectValue -Object $bookstack -Name "baseUrl" -Default "")
        BOOKSTACK_VIEWS_JSON = (ConvertTo-Json -InputObject (Get-ObjectValue -Object $bookstack -Name 'views' -Default @{}) -Depth 20 -Compress)
        BOOKSTACK_TIMEOUT_SECONDS = [string](Get-ObjectValue -Object $bookstack -Name "timeoutSeconds" -Default "20")
        BOOKSTACK_REINDEX_INTERVAL_HOURS = [string](Get-ObjectValue -Object $bookstack -Name "reindexIntervalHours" -Default "24")
        BOOKSTACK_INDEX_ON_STARTUP = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $bookstack -Name "indexOnStartup" -Default $true) -Default $true)
        BOOKSTACK_MAX_INDEX_PAGES = [string](Get-ObjectValue -Object $bookstack -Name "maxIndexPages" -Default "")
        BOOKSTACK_SEMANTIC_MIN_SCORE = [string](Get-ObjectValue -Object $bookstack -Name "semanticMinScore" -Default "")
        BOOKSTACK_CHUNK_TOKENS = [string](Get-ObjectValue -Object $bookstack -Name "chunkTokens" -Default "1024")
        BOOKSTACK_CHUNK_OVERLAP = [string](Get-ObjectValue -Object $bookstack -Name "chunkOverlap" -Default "64")
        BOOKSTACK_EMBEDDING_PROVIDER_ORDER = ((As-Array (Get-ObjectValue -Object $bookstack -Name "embeddingProviderOrder" -Default @())) -join ",")
        BOOKSTACK_EMBEDDING_QUERY_CACHE_TTL_SECONDS = [string](Get-ObjectValue -Object $bookstack -Name "embeddingQueryCacheTtlSeconds" -Default "86400")
        BOOKSTACK_RESET_DATABASE = $bookStackResetDatabase
        MANTIS_BASE_URL = [string](Get-ObjectValue -Object $mantis -Name "baseUrl" -Default "")
        MANTIS_INDEX_ENABLED = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $mantis -Name "indexEnabled" -Default $false) -Default $false)
        MANTIS_SYNC_INTERVAL_SECONDS = [string](Get-ObjectValue -Object $mantis -Name "syncIntervalSeconds" -Default "30")
        MANTIS_EMBEDDING_WORKERS = [string](Get-ObjectValue -Object $mantis -Name "embeddingWorkers" -Default "4")
        MANTIS_EMBEDDING_BATCH_SIZE = [string](Get-ObjectValue -Object $mantis -Name "embeddingBatchSize" -Default "32")
        MANTIS_EMBEDDING_TIMEOUT_SECONDS = [string](Get-ObjectValue -Object $mantis -Name "embeddingTimeoutSeconds" -Default "120")
        MANTIS_SYNC_PROJECT_IDS = ((As-Array (Get-ObjectValue -Object $mantis -Name "syncProjectIds" -Default @())) -join ",")
        MANTIS_MONTHLY_BUDGET_USD = [string](Get-ObjectValue -Object $mantis -Name "monthlyBudgetUsd" -Default "5")
        MANTIS_WRITE_ENABLED = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $mantis -Name "writeEnabled" -Default $false) -Default $false)
        MANTIS_WORKFLOW_FEEDBACK_SCOPE = $(if ((Get-ObjectValue -Object $mantis -Name "workflowFeedbackScope" -Default "disabled") -ceq "isolated") { "isolated" } else { "disabled" })
        MANTIS_ATTACHMENT_EXTRACT_ENABLED = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $mantis -Name "attachmentExtractEnabled" -Default $false) -Default $false)
        MANTIS_TIMEOUT_SECONDS = [string](Get-ObjectValue -Object $mantis -Name "timeoutSeconds" -Default "20")
        MANTIS_MAX_ATTACHMENT_BYTES = [string](Get-ObjectValue -Object $mantis -Name "maxAttachmentBytes" -Default "26214400")
        MANTIS_MAX_INLINE_TEXT_CHARS = [string](Get-ObjectValue -Object $mantis -Name "maxInlineTextChars" -Default "16000")
        MANTIS_OCR_ENABLED = (ConvertTo-HostEnvBool -Value (Get-ObjectValue -Object $mantisOcr -Name "enabled" -Default $true) -Default $true)
        MANTIS_OCR_LANGUAGES = ((As-Array (Get-ObjectValue -Object $mantisOcr -Name "languages" -Default @("rus", "eng"))) -join ",")
        PROJECT_NAME = $(if ($ConfigState) { $ConfigState.configId } else { [string](Get-ObjectValue -Object $Config -Name "hostId" -Default "vibecoding1c-mcp-host") })
    }
}

function Resolve-HostConfigValue {
    param(
        [string]$From,
        [System.Collections.IDictionary]$SecretValues,
        [System.Collections.IDictionary]$LocalValues,
        [object]$Default = ""
    )
    if (-not $From) {
        return [string]$Default
    }
    if ($From -like "PATH_*" -and $LocalValues.Contains($From)) {
        $localValue = [string]$LocalValues[$From]
        if (-not [string]::IsNullOrWhiteSpace($localValue)) {
            return $localValue
        }
    }
    if ($SecretValues.Contains($From)) {
        $secretValue = [string]$SecretValues[$From]
        if (-not [string]::IsNullOrWhiteSpace($secretValue)) {
            return $secretValue
        }
    }
    if ($LocalValues.Contains($From)) {
        $localValue = [string]$LocalValues[$From]
        if (-not [string]::IsNullOrWhiteSpace($localValue)) {
            return $localValue
        }
    }
    return [string]$Default
}

function Set-GraphOpenAiFallbackEnv {
    param(
        [object]$Config,
        [object]$Server,
        [System.Collections.IDictionary]$Values
    )
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    if ($id -ne "graph") {
        return
    }
    if (-not (Test-HostServerNeedsEmbedding -Server $Server)) {
        return
    }
    $settings = Get-HostEmbeddingSettings -Config $Config -Server $Server
    if ($settings.mode -eq "cpu") {
        $cpuLocalApiBase = "http://127.0.0.1:65535/v1"
        $placeholderKey = "standalone-cpu-embedding-placeholder"
        $currentKey = ""
        if ($Values.Contains("OPENAI_API_KEY")) {
            $currentKey = [string]$Values["OPENAI_API_KEY"]
        }
        if ([string]::IsNullOrWhiteSpace($currentKey)) {
            $Values["OPENAI_API_KEY"] = $placeholderKey
            $Values["OPENAI_API_BASE"] = $cpuLocalApiBase
            if ($Values.Contains("OPENAI_MODEL")) {
                $Values.Remove("OPENAI_MODEL")
            }
        }
        $Values["OPENAI_EMBEDDING_API_KEY"] = $placeholderKey
        $Values["OPENAI_EMBEDDING_API_BASE"] = $cpuLocalApiBase
        $Values["OPENAI_EMBEDDING_MODEL"] = [string]$settings.model
        $Values["EMBEDDING_ALLOW_OFFLINE_FALLBACK"] = "true"
        return
    }
    if ($settings.mode -ne "openai") {
        return
    }
    # Dedicated beta embeddings must never become a chat-model credential.
    if ($null -ne (Get-BetaProjectIndexSettings -Config $Config -Server $Server)) { return }
    $embedding = $settings
    $fallbacks = @(
        [pscustomobject]@{ name = "OPENAI_API_KEY"; embeddingName = "apiKey"; default = "" },
        [pscustomobject]@{ name = "OPENAI_API_BASE"; embeddingName = "apiBase"; default = "" },
        [pscustomobject]@{ name = "OPENAI_MODEL"; embeddingName = "model"; default = "" }
    )
    foreach ($fallback in $fallbacks) {
        $current = ""
        if ($Values.Contains($fallback.name)) {
            $current = [string]$Values[$fallback.name]
        }
        if (-not [string]::IsNullOrWhiteSpace($current)) {
            continue
        }
        $value = [string](Get-ObjectValue -Object $embedding -Name $fallback.embeddingName -Default $fallback.default)
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $Values[$fallback.name] = $value
        }
    }
}

function Get-HostDefaultEnvEntries {
    param([object]$Server)
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    switch ($id) {
        "codechecker" {
            return @([ordered]@{ name = "ONEC_AI_TOKEN"; from = "ONEC_AI_TOKEN"; required = $false })
        }
        "docs" {
            return @(
                [ordered]@{ name = "PLATFORM_VERSION"; from = "PLATFORM_VERSION"; required = $false },
                [ordered]@{ name = "HELP_PLATFORM_VERSION"; from = "HELP_PLATFORM_VERSION"; required = $false }
            )
        }
        "ssl" {
            return @(
                [ordered]@{ name = "SSL_VERSION"; from = "SSL_VERSION"; required = $false },
                [ordered]@{ name = "BSP_VERSION"; from = "BSP_VERSION"; required = $false }
            )
        }
        "code" {
            return @(
                [ordered]@{ name = "RESET_DATABASE"; from = "CODE_RESET_DATABASE"; default = "false"; required = $false },
                [ordered]@{ name = "REINDEX_INTERVAL_HOURS"; from = "CODE_REINDEX_INTERVAL_HOURS"; required = $false }
            )
        }
        "graph" {
            return @(
                [ordered]@{ name = "RESET_DATABASE"; from = "GRAPH_RESET_DATABASE"; default = "false"; required = $false },
                [ordered]@{ name = "REINDEX_INTERVAL_HOURS"; from = "GRAPH_REINDEX_INTERVAL_HOURS"; required = $false },
                [ordered]@{ name = "AUTO_UPDATE_ON_STARTUP"; from = "GRAPH_AUTO_UPDATE_ON_STARTUP"; default = "true"; required = $false }
            )
        }
        default {
            return @()
        }
    }
}

function Get-HostDefaultVolumeEntries {
    param([object]$Server)
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    if ($id -eq "docs") {
        return @([ordered]@{ from = "PATH_1C_BIN"; to = "/app/1c_bin"; required = $false })
    }
    if ($id -eq "bookstack") {
        return @([ordered]@{ from = "PATH_BOOKSTACK_CACHE"; to = "/data"; required = $false })
    }
    if ($id -eq "mantis") {
        return @(
            [ordered]@{ from = "PATH_MANTIS_ATTACHMENT_CACHE"; to = "/data/attachments"; required = $false },
            [ordered]@{ from = "PATH_MANTIS_STATE"; to = "/data/mantis"; required = $false }
        )
    }
    return @()
}

function Test-HostServerSupportsDatabaseReset {
    param([object]$Server)
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    if ($id -eq "code" -or $id -eq "graph") {
        return $true
    }
    $envEntries = @(As-Array (Get-ObjectValue -Object $Server -Name "env" -Default @())) + @(Get-HostDefaultEnvEntries -Server $Server)
    foreach ($entry in $envEntries) {
        $name = [string](Get-ObjectValue -Object $entry -Name "name" -Default "")
        if ($name -eq "RESET_DATABASE") {
            return $true
        }
    }
    return $false
}

function Resolve-ServerEnv {
    param(
        [object]$Config,
        [object]$Server,
        [object]$ConfigState = $null,
        [switch]$ForceResetDatabase
    )
    $secretValues = Get-HostSecretValues -Config $Config
    $serverNeedsEmbedding = Test-HostServerNeedsEmbedding -Server $Server
    $embeddingSettings = $null
    if ($serverNeedsEmbedding) {
        $embeddingSettings = Get-HostEmbeddingSettings -Config $Config -Server $Server
    }
    $values = [ordered]@{}
    $localValues = Get-HostLocalValues -Config $Config -ConfigState $ConfigState -ForceResetDatabase:$ForceResetDatabase
    $envEntries = @(As-Array (Get-ObjectValue -Object $Server -Name "env" -Default @())) + @(Get-HostDefaultEnvEntries -Server $Server)
    foreach ($entry in $envEntries) {
        $name = [string](Get-ObjectValue -Object $entry -Name "name" -Default "")
        if (-not $name) { continue }
        $value = ""
        $skipMissingRequired = $false
        $embeddingKind = [string](Get-ObjectValue -Object $entry -Name "embedding" -Default "")
        if ($embeddingKind) {
            if ($null -eq $embeddingSettings) {
                $embeddingSettings = Get-HostEmbeddingSettings -Config $Config -Server $Server
            }
            if ($embeddingSettings.mode -eq "openai") {
                switch ($embeddingKind) {
                    "base" { $value = [string]$embeddingSettings.apiBase }
                    "key" { $value = [string]$embeddingSettings.apiKey }
                    "model" { $value = [string]$embeddingSettings.model }
                }
            } else {
                $skipMissingRequired = $true
            }
        } elseif (Get-ObjectValue -Object $entry -Name "value" -Default $null) {
            $value = [string](Get-ObjectValue -Object $entry -Name "value" -Default "")
            if ($ConfigState) { $value = $value.Replace("{projectSlug}", $ConfigState.configId) }
        } else {
            $from = [string](Get-ObjectValue -Object $entry -Name "from" -Default "")
            $value = Resolve-HostConfigValue -From $from -SecretValues $secretValues -LocalValues $localValues -Default (Get-ObjectValue -Object $entry -Name "default" -Default "")
        }
        if ([bool](Get-ObjectValue -Object $entry -Name "required" -Default $false) -and [string]::IsNullOrWhiteSpace($value)) {
            if ($skipMissingRequired) {
                continue
            }
            $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "<unknown>")
            $from = [string](Get-ObjectValue -Object $entry -Name "from" -Default "")
            $source = $(if ($from) { $from } else { $name })
            throw "Required environment value '$source' for vibecoding1c MCP server '$serverId' was not found."
        }
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $values[$name] = $value
        }
    }
    if ($serverNeedsEmbedding -and $null -ne $embeddingSettings -and $embeddingSettings.mode -eq "cpu") {
        $values["EMBEDDING_MODEL"] = [string]$embeddingSettings.model
        $values["RESET_CACHE"] = "false"
    }
    Set-GraphOpenAiFallbackEnv -Config $Config -Server $Server -Values $values
    if ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "code" -and
        (Test-ModernHostServer -Server $Server)) {
        # Beta defaults to text-only replies; keep the stable dict/list transport contract.
        $values["MCP_STRUCTURED_CONTENT"] = "true"
    }
    if ($null -ne (Get-BetaProjectIndexSettings -Config $Config -Server $Server)) {
        $values["EMBEDDING_PROVIDER"] = "remote"
        $values["EMBEDDING_API_BASE"] = [string]$embeddingSettings.apiBase
        $values["EMBEDDING_API_KEY"] = [string]$embeddingSettings.apiKey
        $values["EMBEDDING_MODEL"] = [string]$embeddingSettings.model
        $values["EMBEDDING_ALLOW_OFFLINE_FALLBACK"] = "false"
        $values["RESET_CACHE"] = "false"
        $values["RESET_DATABASE"] = "false"
        if ([string]$Server.id -eq "graph") { $values["ENABLE_ROUTINE_EMBEDDINGS"] = "true" }
    }
    if ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "templates" -and
        (Test-ModernHostServer -Server $Server)) {
        [void]$values.Remove("MCP_ENABLE_WRITE_TOOLS")
        [void]$values.Remove("MCP_OPERATOR_TOKEN")
        $operatorToken = Get-TemplatesBetaOperatorToken -Config $Config -ServerId "templates" -Channel ([string]$Server.channel) -Modern:(Test-ModernHostServer -Server $Server)
        if ($operatorToken) {
            $values["MCP_ENABLE_WRITE_TOOLS"] = "true"
            $values["MCP_OPERATOR_TOKEN"] = $operatorToken
        }
    }
    if ($ForceResetDatabase) {
        if ($values.Contains("RESET_CACHE")) {
            $values["RESET_CACHE"] = "false"
        }
        if (Test-HostServerSupportsDatabaseReset -Server $Server) {
            $values["RESET_DATABASE"] = "true"
        } elseif ($values.Contains("RESET_DATABASE")) {
            $values["RESET_DATABASE"] = "false"
        }
    }
    return $values
}

function Resolve-ServerVolumes {
    param(
        [object]$Config,
        [object]$Server,
        [object]$ConfigState = $null
    )
    if ([string](Get-ObjectValue -Object $Server -Name 'id' -Default '') -eq 'sppr') {
        return @(Get-SpprVolumes -Config $Config)
    }
    if ([string](Get-ObjectValue -Object $Server -Name 'id' -Default '') -eq 'document-management') {
        return @(Get-DocumentManagementVolumes -Config $Config)
    }
    $volumes = @()
    $localValues = Get-HostLocalValues -Config $Config -ConfigState $ConfigState
    $volumeEntries = @(As-Array (Get-ObjectValue -Object $Server -Name "volumes" -Default @())) + @(Get-HostDefaultVolumeEntries -Server $Server)
    if ((Test-HostServerNeedsEmbedding -Server $Server) -and (Get-HostEmbeddingSettings -Config $Config -Server $Server).mode -eq "cpu") {
        $volumeEntries += [ordered]@{ from = "PATH_MODEL_CACHE"; to = "/app/model_cache"; required = $false }
    }
    foreach ($entry in $volumeEntries) {
        $from = [string](Get-ObjectValue -Object $entry -Name "from" -Default "")
        $to = [string](Get-ObjectValue -Object $entry -Name "to" -Default "")
        if (-not $from -or -not $to) { continue }
        $betaVolume = @(Get-BetaProjectVolumes -Config $Config -Server $Server -ConfigState $ConfigState | Where-Object container -eq $to)
        if ($betaVolume.Count -eq 1) {
            $volumes += [pscustomobject]@{ host = $betaVolume[0].name; container = $to }
            continue
        }
        $hostPath = ""
        if ($localValues.Contains($from)) {
            $hostPath = [string]$localValues[$from]
        }
        $subdir = [string](Get-ObjectValue -Object $entry -Name "subdir" -Default "")
        if ($subdir -and $ConfigState) {
            $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "server")
            $configId = [string](Get-ObjectValue -Object $ConfigState -Name "configId" -Default "config")
            $subdir = $subdir.Replace("{projectSlug}", $configId).Replace("{configId}", $configId).Replace("{serverId}", $serverId)
        }
        if ($hostPath -and $from -eq "PATH_BASES" -and $ConfigState) {
            $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "server")
            $configId = [string](Get-ObjectValue -Object $ConfigState -Name "configId" -Default "config")
            $hostPath = Join-Path (Join-Path $hostPath (ConvertTo-HostPathSegment -Value $configId -Default "config")) (ConvertTo-HostPathSegment -Value $serverId -Default "server")
        }
        if ($hostPath -and $subdir) {
            $hostPath = Join-Path $hostPath $subdir
        }
        if ([bool](Get-ObjectValue -Object $entry -Name "required" -Default $false) -and [string]::IsNullOrWhiteSpace($hostPath)) {
            $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "<unknown>")
            throw "Required volume source '$from' for vibecoding1c MCP server '$serverId' was not found."
        }
        if ($hostPath) {
            if (-not (Test-Path -LiteralPath $hostPath -PathType Container)) {
                if ([bool](Get-ObjectValue -Object $entry -Name "required" -Default $false)) {
                    $serverId = [string](Get-ObjectValue -Object $Server -Name "id" -Default "<unknown>")
                    throw "Required volume path for '$from' on vibecoding1c MCP server '$serverId' was not found: $hostPath"
                }
                if ($from -eq "PATH_BASES" -or $from -eq "PATH_METADATA" -or $from -eq "PATH_MODEL_CACHE" -or $from -eq "PATH_MANTIS_ATTACHMENT_CACHE" -or $from -eq "PATH_MANTIS_STATE") {
                    New-Item -ItemType Directory -Force -Path $hostPath | Out-Null
                } else {
                    continue
                }
            }
            $volumes += [pscustomobject]@{ host = $hostPath; container = $to }
        }
    }
    $volumes += @(Get-QualifiedHostOwnerRepairMounts -Config $Config -Server $Server)
    return $volumes
}

function Start-DockerServer {
    param(
        [object]$Config,
        [object]$Server,
        [object]$Runtime,
        [object]$ConfigState = $null,
        [switch]$Recreate,
        [switch]$ForceResetDatabase,
        [switch]$PreparedBetaImage
    )
    $containerName = [string]$Runtime.containerName
    if ($ForceResetDatabase -and (Get-McpStorageSettings $Config).enabled -and (Get-HostContainerPublishState $containerName) -ne 'missing') {
        Assert-McpStorageAdmission -Config $Config -PeakBytes (Get-McpStorageMountedPeak -ContainerName $containerName -Copies 2)
    }
    $bookStackPrepared = $false
    if ($Recreate -and [string]$Server.id -eq "bookstack" -and -not $ForceResetDatabase) {
        $preparedEnv = Resolve-ServerEnv -Config $Config -Server $Server -ConfigState $ConfigState
        if ($preparedEnv["RESET_DATABASE"] -ne "false") {
            throw "BookStack cache-preserving replacement requires resetDatabase=false. Correct it and repeat start -ServerId bookstack -RecreateBookStack."
        }
        # Build before stopping the serving image. Other server paths are unchanged.
        Ensure-ServerDockerImageAvailable -Server $Server -Image ([string]$Runtime.image)
        $bookStackPrepared = $true
    }
    Assert-BetaProjectVolumesReady -Config $Config -Server $Server -ConfigState $ConfigState
    $existing = Invoke-DockerCommandCapture -Arguments @("ps", "-a", "--filter", "name=^/$containerName$", "--format", "{{.Names}}") -TimeoutSec 60 -Description "docker ps for $containerName"
    if ($existing -contains $containerName) {
        Assert-BetaProjectContainerMounts -Config $Config -Server $Server -ConfigState $ConfigState -Runtime $Runtime
        if (Test-ModernHostServer -Server $Server) {
            $configuredImage = @(Invoke-DockerCommandCapture -Arguments @("inspect", "-f", "{{.Config.Image}}", $containerName) -TimeoutSec 60 -Description "docker inspect image for $containerName") | Select-Object -First 1
            if ([string]$configuredImage -ne [string]$Runtime.image) {
                throw "Beta container '$containerName' uses '$configuredImage', expected pinned image '$($Runtime.image)'. Refusing implicit replacement."
            }
        }
        if ($Recreate) {
            Write-Host "Removing existing container before reindex: $containerName"
            if (-not $DryRun) {
                Invoke-DockerCommandChecked -Arguments @("rm", "-f", $containerName) -TimeoutSec 120 -Description "docker rm $containerName"
            }
        } else {
            Write-Host "Starting existing container: $containerName"
            if (-not $DryRun) {
                Invoke-DockerCommandChecked -Arguments @("update", "--restart", "unless-stopped", $containerName) -TimeoutSec 60 -Description "docker restart policy $containerName"
                Invoke-DockerCommandChecked -Arguments @("start", $containerName) -TimeoutSec 120 -Description "docker start $containerName"
            }
            Write-Host "Container ready: $containerName -> $($Runtime.url)"
            return
        }
    }
    $envValues = Resolve-ServerEnv -Config $Config -Server $Server -ConfigState $ConfigState -ForceResetDatabase:$ForceResetDatabase
    $volumes = Resolve-ServerVolumes -Config $Config -Server $Server -ConfigState $ConfigState
    $args = @("run", "-d", "--restart", "unless-stopped", "--name", $containerName, "-p", "$($Runtime.hostPort):$($Runtime.internalPort)")
    $processSecrets = @{}
    foreach ($key in @($envValues.Keys | Sort-Object)) {
        if ($key -match '(?i)(KEY|TOKEN|SECRET|PASSWORD)$') {
            $processSecrets[$key] = [string]$envValues[$key]
            $args += @("-e", $key)
        } else {
            $args += @("-e", "$key=$($envValues[$key])")
        }
    }
    foreach ($volume in $volumes) {
        $access = $(if ([bool](Get-ObjectValue -Object $volume -Name 'readOnly' -Default $false)) { ':ro' } else { '' })
        $args += @("-v", "$($volume.host):$($volume.container)$access")
    }
    $args += $Runtime.image
    Write-Host "Starting container: $containerName -> $($Runtime.url)"
    if (-not $DryRun) {
        if ($PreparedBetaImage) {
            if (-not (Test-ModernHostServer -Server $Server) -or -not (Test-DockerImageAvailable -Image ([string]$Runtime.image))) {
                throw "Prepared beta image '$($Runtime.image)' is not available for '$containerName'."
            }
        } elseif (-not $bookStackPrepared) {
            Ensure-ServerDockerImageAvailable -Server $Server -Image ([string]$Runtime.image)
        }
        $previousSecrets = @{}
        try {
            foreach ($key in $processSecrets.Keys) {
                $previousSecrets[$key] = [Environment]::GetEnvironmentVariable($key, "Process")
                [Environment]::SetEnvironmentVariable($key, $processSecrets[$key], "Process")
            }
            Invoke-DockerCommandChecked -Arguments $args -TimeoutSec 180 -Description "docker run $containerName"
        } finally {
            foreach ($key in $previousSecrets.Keys) {
                $previousValue=$previousSecrets[$key]
                if ($null -eq $previousValue) { $previousValue=[NullString]::Value }
                [Environment]::SetEnvironmentVariable($key, $previousValue, "Process")
            }
        }
    }
    if (-not $DryRun) { Assert-BetaProjectContainerMounts -Config $Config -Server $Server -ConfigState $ConfigState -Runtime $Runtime }
    Write-Host "Container ready: $containerName -> $($Runtime.url)"
}

function Get-GraphHealthcheckComposeLine {
    $urlBytes = "104,116,116,112,58,47,47,108,111,99,97,108,104,111,115,116,58,56,48,48,54,47,115,101,97,114,99,104"
    return "      test: [`"CMD-SHELL`", `"python -c 'import urllib.request;u=bytes([$urlBytes]).decode();r=urllib.request.urlopen(u,timeout=10);print(r.status)'`"]"
}

function Repair-GraphComposeHealthcheckText {
    param([string]$ComposeText)

    $brokenLine = '      test: ["CMD", "curl", "-f", "http://localhost:8006/search"]'
    if ($ComposeText.Contains($brokenLine)) {
        return $ComposeText.Replace($brokenLine, (Get-GraphHealthcheckComposeLine))
    }
    return $ComposeText
}

function Repair-GraphComposeResourceText {
    param([string]$ComposeText)

    return [regex]::Replace($ComposeText, '(?m)^([ \t]+memory):(?=\S)', '$1: ')
}

function Add-GraphCpuEmbeddingBootstrapToComposeText {
    param([string]$ComposeText)

    $servicePattern = '(?ms)(^  mcp-app:\r?\n)(?<body>.*?)(?=^  [A-Za-z0-9_.-]+:\s*\r?$|\z)'
    $match = [regex]::Match($ComposeText, $servicePattern)
    if (-not $match.Success) {
        throw "Graph compose does not contain the expected mcp-app service."
    }
    $body = $match.Groups["body"].Value
    if ($body -match '(?m)^    command:') {
        throw "Graph compose mcp-app already declares command; refusing to replace the upstream entrypoint implicitly."
    }
    $newline = $(if ($ComposeText.Contains("`r`n")) { "`r`n" } else { "`n" })
    $bootstrap = "import config; import mcp_server; config.settings.openai_api_key=''; config.settings.openai_embedding_api_key=''; config.settings.openai_embedding_api_base=''; import main; main.main()"
    $commandLine = "    command: [`"python`", `"-c`", `"$bootstrap`"]$newline"
    return ($ComposeText.Substring(0, $match.Groups["body"].Index) + $commandLine + $body + $ComposeText.Substring($match.Index + $match.Length))
}

function Set-HostFileAccessControl {
    param([string]$LiteralPath, [Security.AccessControl.FileSecurity]$AclObject)
    # Persist only the modified DACL. Windows PowerShell's Set-Acl provider can
    # request SACL access on a protected existing file, requiring SeSecurityPrivilege.
    $file = [IO.FileInfo]::new($LiteralPath)
    if ($PSVersionTable.PSEdition -eq "Core") { [IO.FileSystemAclExtensions]::SetAccessControl($file, $AclObject) }
    else { $file.SetAccessControl($AclObject) }
}

function Initialize-HostPrivateFile {
    param([string]$LiteralPath)
    # Apply the DACL before the first secret write and on every later write.
    # A failed ACL update retains existing bytes and prevents the caller's write.
    if (-not (Test-Path -LiteralPath $LiteralPath)) { Write-Text -Path $LiteralPath -Value "" }
    $acl = [Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @([Security.Principal.WindowsIdentity]::GetCurrent().User, [Security.Principal.SecurityIdentifier]::new("S-1-5-18"))) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, "FullControl", "Allow"))
    }
    Set-HostFileAccessControl -LiteralPath $LiteralPath -AclObject $acl
}

function Start-ComposeServer {
    param(
        [object]$Config,
        [object]$Server,
        [object]$Runtime,
        [object]$ConfigState,
        [switch]$Recreate,
        [switch]$ForceResetDatabase
    )
    $distributionRoot = Get-DistributionRoot -Config $Config
    if ($ForceResetDatabase -and (Get-McpStorageSettings $Config).enabled -and (Get-HostContainerPublishState $Runtime.containerName) -ne 'missing') {
        $helperImage=@(Invoke-DockerCommandCapture -Arguments @('inspect','--format','{{.Image}}',[string]$Runtime.containerName) -TimeoutSec 15 -Description 'bind current Graph allocation estimator')[0]
        $peak=Get-McpStorageMountedPeak -ContainerName ([string]$Runtime.containerName) -Copies 2
        $peak+=Get-McpStorageMountedPeak -ContainerName ([string]$Runtime.containerName+'-neo4j') -HelperImage $helperImage -Copies 2
        Assert-McpStorageAdmission -Config $Config -PeakBytes $peak
    }
    Assert-BetaProjectVolumesReady -Config $Config -Server $Server -ConfigState $ConfigState
    $sourceCompose = Join-Path $distributionRoot ([string](Get-ObjectValue -Object $Server -Name "composePath" -Default ""))
    if (-not (Test-Path -LiteralPath $sourceCompose -PathType Leaf)) {
        throw "Compose file was not found: $sourceCompose"
    }
    $channel = [string](Get-ObjectValue -Object $Server -Name "channel" -Default "stable")
    $modern = Test-ModernHostServer -Server $Server
    $runtimeIdentity = if ($modern) { [string]$Runtime.containerName } else { [string]$Runtime.name }
    $runtimeDir = Join-Path (Join-Path (Get-ConfigWorkRoot -Config $Config -ConfigId $ConfigState.configId) "runtime") $runtimeIdentity
    New-Item -ItemType Directory -Force -Path $runtimeDir | Out-Null
    $Runtime | Add-Member -NotePropertyName runtimePath -NotePropertyValue $runtimeDir -Force
    $targetCompose = Join-Path $runtimeDir "docker-compose.yml"
    $composeText = Read-Text -Path $sourceCompose
    if (-not $modern) {
        $composeText = $composeText -replace '(?m)^\s*container_name:\s*neo4j\s*$', "    container_name: $($Runtime.containerName)-neo4j"
        $composeText = $composeText -replace '(?m)^\s*container_name:\s*1c_graph_metadata\s*$', "    container_name: $($Runtime.containerName)"
        $composeText = [regex]::Replace($composeText, '(?ms)^    ports:\r?\n      - "7474:7474"\r?\n      - "7687:7687"\r?\n', '')
        $composeText = $composeText -replace '"8006:8006"', "`"$($Runtime.hostPort):$($Runtime.internalPort)`""
    }
    if ([string](Get-ObjectValue -Object $Server -Name "id" -Default "") -eq "graph") {
        $composeText = Repair-GraphComposeHealthcheckText -ComposeText $composeText
        $composeText = Repair-GraphComposeResourceText -ComposeText $composeText
        if ((Get-HostEmbeddingSettings -Config $Config -Server $Server).mode -eq "cpu") {
            $composeText = Add-GraphCpuEmbeddingBootstrapToComposeText -ComposeText $composeText
        }
    }
    $envFilePath = Join-Path $runtimeDir ".env"
    $envValues = Resolve-ServerEnv -Config $Config -Server $Server -ConfigState $ConfigState -ForceResetDatabase:$ForceResetDatabase
    if ($modern) {
        $neo4jImage = [string](Get-ObjectValue -Object $Server -Name "neo4jImage" -Default "")
        if (-not $neo4jImage -or -not ([string]$Runtime.image).Contains("@sha256:")) {
            throw "Beta Graph requires pinned MCP and Neo4j images."
        }
        $betaDataRoot = Join-Path (Join-Path (Get-StateRoot -Config $Config) "bases") (Join-Path ([string]$ConfigState.configId) "graph-beta")
        $neo4jDataPath = Join-Path $betaDataRoot "neo4j-data"
        $graphStatePath = Join-Path $betaDataRoot "mcp-state"
        $betaVolumes = @(Get-BetaProjectVolumes -Config $Config -Server $Server -ConfigState $ConfigState)
        if ($betaVolumes.Count -gt 0) {
            $neo4jVolume = @($betaVolumes | Where-Object role -eq "neo4j")[0].name
            $stateVolume = @($betaVolumes | Where-Object role -eq "state")[0].name
            $composeText = Set-BetaGraphVolumeComposeText -ComposeText $composeText -Neo4jVolume $neo4jVolume -StateVolume $stateVolume
        } elseif (-not (Test-Path -LiteralPath $neo4jDataPath -PathType Container) -or -not (Test-Path -LiteralPath $graphStatePath -PathType Container)) {
            throw "Beta Graph data snapshots are missing under $betaDataRoot. Refusing an empty-graph start."
        }
        $envValues["COMPOSE_PROJECT_NAME"] = [string]$Runtime.composeProject
        $envValues["MCP_IMAGE"] = [string]$Runtime.image
        $envValues["NEO4J_IMAGE"] = $neo4jImage
        $envValues["MCP_CONTAINER_NAME"] = [string]$Runtime.containerName
        $envValues["NEO4J_CONTAINER_NAME"] = "$($Runtime.containerName)-neo4j"
        $envValues["MCP_HOST_PORT"] = [string]$Runtime.hostPort
        $envValues["NEO4J_DATA_PATH"] = $neo4jDataPath
        $envValues["GRAPH_STATE_PATH"] = $graphStatePath
        $envValues["EMBEDDING_MODEL"] = [string]$envValues["OPENAI_EMBEDDING_MODEL"]
        $envValues["EMBEDDING_API_BASE"] = [string]$envValues["OPENAI_EMBEDDING_API_BASE"]
        $envValues["EMBEDDING_API_KEY"] = [string]$envValues["OPENAI_EMBEDDING_API_KEY"]
    }
    $composeText = Set-QualifiedHostOwnerRepairComposeText -Config $Config -Server $Server -ComposeText $composeText
    Write-Text -Path $targetCompose -Value $composeText
    if ($null -ne (Get-BetaProjectIndexSettings -Config $Config -Server $Server)) {
        Initialize-HostPrivateFile -LiteralPath $envFilePath
    }
    Write-DotEnv -Path $envFilePath -Values $envValues
    Write-Host "Starting compose project: $($Runtime.composeProject) -> $($Runtime.url)"
    if (-not $DryRun) {
        Invoke-DockerCommandChecked -Arguments @("compose", "-p", $Runtime.composeProject, "-f", $targetCompose, "--env-file", $envFilePath, "config", "--quiet") -TimeoutSec 60 -Description "docker compose config $($Runtime.composeProject)"
        if ($Recreate) {
            Write-Host "Stopping compose project before reindex: $($Runtime.composeProject)"
            Invoke-DockerCommandChecked -Arguments @("compose", "-p", $Runtime.composeProject, "-f", $targetCompose, "--env-file", $envFilePath, "down") -TimeoutSec 180 -Description "docker compose down $($Runtime.composeProject)"
        }
        Invoke-DockerCommandChecked -Arguments @("compose", "-p", $Runtime.composeProject, "-f", $targetCompose, "--env-file", $envFilePath, "up", "-d") -TimeoutSec 240 -Description "docker compose up $($Runtime.composeProject)"
    }
    if (-not $DryRun) { Assert-BetaProjectContainerMounts -Config $Config -Server $Server -ConfigState $ConfigState -Runtime $Runtime }
    Write-Host "Compose project ready: $($Runtime.composeProject) -> $($Runtime.url)"
}

function Expand-Template {
    param(
        [string]$Template,
        [string]$ConfigId,
        [string]$ServerId
    )
    return $Template.Replace("{projectSlug}", $ConfigId).Replace("{branchSlug}", "").Replace("{serverId}", $ServerId)
}

function Get-AiRules1cMcpClientName {
    param([string]$ServerId)

    switch ($ServerId) {
        "docs" { return "1C-docs-mcp" }
        "templates" { return "1c-templates-mcp" }
        "syntax" { return "1c-syntax-checker-mcp" }
        "codechecker" { return "1c-code-check-mcp" }
        "ssl" { return "1c-ssl-mcp" }
        "code" { return "1c-code-metadata-mcp" }
        "graph" { return "1c-graph-metadata-mcp" }
        "bookstack" { return "BookStack-product-docs-mcp" }
        "mantis" { return "itl-mantis-ticket-mcp" }
        "sppr" { return "sppr-knowledge" }
        "document-management" { return "itl-document-management-mcp" }
        default { return "" }
    }
}

function Get-McpClientNames {
    param([string]$ServerId)

    $aiRules1cName = Get-AiRules1cMcpClientName -ServerId $ServerId
    if (-not $aiRules1cName) {
        return [ordered]@{}
    }
    return [ordered]@{
        aiRules1c = $aiRules1cName
    }
}

function Get-HostContainerPublishState {
    param([string]$ContainerName)

    if (-not $ContainerName) {
        return "unknown"
    }

    try {
        $state = @(Invoke-DockerCommandCapture -Arguments @("inspect", "-f", "{{.State.Status}}", $ContainerName) -TimeoutSec 60 -Description "docker inspect $ContainerName")
        $value = [string]($state | Where-Object { $_ } | Select-Object -First 1)
        if (-not $value) {
            return "unknown"
        }
        return $value.Trim().ToLowerInvariant()
    } catch {
        $message = $_.Exception.Message
        if ($message -match "No such (object|container)|not found") {
            return "missing"
        }
        Write-Host "WARNING: Could not inspect Docker container '$ContainerName': $message"
        return "unknown"
    }
}

function Test-HostTcpPortOpen {
    param(
        [int]$Port,
        [int]$TimeoutMilliseconds = 500
    )

    if ($Port -le 0) {
        return $false
    }

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync("127.0.0.1", $Port)
        if (-not $task.Wait($TimeoutMilliseconds)) {
            return $false
        }
        return [bool]$client.Connected
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

function Test-ToolsListProxyReady {
    param(
        [int]$Port,
        [string]$ExpectedServerId = "",
        [string]$ExpectedUpstreamUrl = "",
        [int]$TimeoutSec = 35
    )

    if ($Port -le 0) { return $false }
    try {
        $response = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/ready" -Method Get -TimeoutSec $TimeoutSec -ErrorAction Stop
        if ([string](Get-ObjectValue -Object $response -Name "status" -Default "") -ne "ready") { return $false }
        if ($ExpectedServerId -and [string](Get-ObjectValue -Object $response -Name "serverId" -Default "") -cne $ExpectedServerId) { return $false }
        if ($ExpectedUpstreamUrl) {
            $actualUpstreamUrl = [string](Get-ObjectValue -Object $response -Name "upstream" -Default "")
            if (-not $actualUpstreamUrl) { return $false }
            $expectedUri = [Uri]$ExpectedUpstreamUrl
            $actualUri = [Uri]$actualUpstreamUrl
            if ($expectedUri.Scheme -cne $actualUri.Scheme -or
                $expectedUri.Host -cne $actualUri.Host -or
                $expectedUri.Port -ne $actualUri.Port -or
                $expectedUri.AbsolutePath.TrimEnd("/") -cne $actualUri.AbsolutePath.TrimEnd("/")) {
                return $false
            }
        }
        return $true
    } catch {
        return $false
    }
}

function Wait-ToolsListProxyReady {
    param(
        [int]$Port,
        [string]$ExpectedServerId = "",
        [string]$ExpectedUpstreamUrl = "",
        [int]$Attempts = 60,
        [int]$DelaySeconds = 1,
        [int]$ProbeTimeoutSec = 5,
        [int]$StableSuccesses = 2
    )

    if ($Port -le 0 -or $Attempts -le 0 -or $StableSuccesses -le 0) { return $false }
    $consecutiveSuccesses = 0
    for ($attempt = 0; $attempt -lt $Attempts; $attempt++) {
        if ((Test-HostTcpPortOpen -Port $Port -TimeoutMilliseconds 500) -and
            (Test-ToolsListProxyReady -Port $Port -ExpectedServerId $ExpectedServerId -ExpectedUpstreamUrl $ExpectedUpstreamUrl -TimeoutSec $ProbeTimeoutSec)) {
            $consecutiveSuccesses++
            if ($consecutiveSuccesses -ge $StableSuccesses) { return $true }
        } else {
            $consecutiveSuccesses = 0
        }
        if ($attempt -lt ($Attempts - 1)) {
            Start-Sleep -Seconds $DelaySeconds
        }
    }
    return $false
}

function Get-ToolsListProxySettings {
    param([object]$Config)

    $settings = Get-ObjectValue -Object $Config -Name "toolsListProxy" -Default $null
    $enabled = ConvertTo-HostBoolSetting -Value (Get-ObjectValue -Object $settings -Name "enabled" -Default $false) -Default $false
    $serverIds = @(As-Array (Get-ObjectValue -Object $settings -Name "serverIds" -Default @("docs", "templates", "syntax", "codechecker", "ssl", "bookstack", "mantis", "code", "graph")) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $portOffset = [int](Get-ObjectValue -Object $settings -Name "portOffset" -Default 4000)
    if ($portOffset -le 0) { throw "toolsListProxy.portOffset must be greater than zero." }
    $sourceRoot = Join-Path $PSScriptRoot "tools-list-proxy"
    $contractPath = [string](Get-ObjectValue -Object $settings -Name "contractPath" -Default (Join-Path $sourceRoot "tools-contract.json"))
    if (-not [IO.Path]::IsPathRooted($contractPath)) { $contractPath = Join-Path $PSScriptRoot $contractPath }
    return [pscustomobject]@{
        enabled = $enabled
        serverIds = $serverIds
        portOffset = $portOffset
        image = [string](Get-ObjectValue -Object $settings -Name "image" -Default "itl/mcp-tools-list-proxy:local")
        sourceRoot = $sourceRoot
        contractPath = [IO.Path]::GetFullPath($contractPath)
    }
}

function Test-ToolsListProxyTarget {
    param([object]$Config, [string]$ServerId)
    $settings = Get-ToolsListProxySettings -Config $Config
    return ($settings.enabled -and $ServerId -in @($settings.serverIds))
}

function Ensure-ToolsListProxyImage {
    param([object]$Config)
    if ((Test-Path Variable:script:ToolsListProxyImageReady) -and $script:ToolsListProxyImageReady) { return }
    $settings = Get-ToolsListProxySettings -Config $Config
    foreach ($path in @((Join-Path $settings.sourceRoot "Dockerfile"), (Join-Path $settings.sourceRoot "mcp-tools-list-proxy.js"), $settings.contractPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "MCP tools-list proxy asset is missing: $path" }
    }
    Write-Host "Building MCP tools-list proxy image: $($settings.image)"
    if (-not $DryRun) {
        Invoke-DockerCommandChecked -Arguments @("build", "-t", $settings.image, $settings.sourceRoot) -TimeoutSec 600 -Description "docker build MCP tools-list proxy"
    }
    $script:ToolsListProxyImageReady = $true
}

function Set-NativeRuntimeEndpoint {
    param([object]$Runtime, [string]$Url)
    foreach ($pair in @{
        endpointMode = "direct"; url = $Url; directUrl = $Url; toolsContractStatus = "native"
        proxyUrl = ""; proxyPort = 0; proxyContainerName = ""; proxyContractPath = ""
    }.GetEnumerator()) {
        if ($Runtime -is [System.Collections.IDictionary]) { $Runtime[$pair.Key] = $pair.Value }
        else { $Runtime | Add-Member -NotePropertyName $pair.Key -NotePropertyValue $pair.Value -Force }
    }
}

function Get-HostProxyUpstreamUrl {
    param([object]$Server)
    $directUrl = [string](Get-ObjectValue -Object $Server -Name 'directUrl' -Default '')
    if (-not $directUrl) { $directUrl = [string](Get-ObjectValue -Object $Server -Name 'url' -Default '') }
    $uri = $(if ($directUrl) { [UriBuilder]::new($directUrl) } else { [UriBuilder]::new('http://host.docker.internal/mcp') })
    $uri.Host = 'host.docker.internal'
    $uri.Port = [int](Get-ObjectValue -Object $Server -Name 'hostPort' -Default 0)
    if ($uri.Port -le 0) { throw 'ITL_HOST_MCP_PORT_INVALID: proxy upstream requires the tracked direct host port.' }
    return $uri.Uri.AbsoluteUri
}

function Resolve-HostRuntimeMcpUrl {
    param([object]$Config, [object]$Runtime)
    $direct = Convert-ToHash -Object $Runtime
    $directUrl = [string](Get-ObjectValue -Object $Runtime -Name 'directUrl' -Default '')
    if (-not $directUrl) { $directUrl = [string](Get-ObjectValue -Object $Runtime -Name 'url' -Default '') }
    $direct['url'] = $directUrl
    $proof = Get-HostDirectEndpointProof -Config $Config -Server $direct -Refresh
    $qualifiedUrl = [string](Get-ObjectValue -Object $proof -Name 'qualified_url' -Default '')
    # The shared probe qualifies identity and the exact URL independently of
    # optional tools. A tool timeout must not block publishing that proven URL.
    if ([string]$proof.status -ne 'matched' -or -not $qualifiedUrl) {
        $failure = $proof
        $details = @('endpoint identity qualification is incomplete')
        foreach ($field in @('status', 'stage', 'method', 'reason', 'originalUrl', 'httpStatus', 'location', 'timeoutSeconds')) {
            $value = Get-ObjectValue -Object $failure -Name $field -Default ''
            if ([string]$value) { $details += "${field}='$value'" }
        }
        throw "ITL_HOST_MCP_ENDPOINT_UNVERIFIED: server='$($direct.id)' originalUrl='$directUrl'; $($details -join '; '). Retain the running server and its state. Inspect this exact server through host status, resolve the reported identity/transport cause, then repeat the original host operation; do not publish a guessed URL or restart it as discovery."
    }
    return $qualifiedUrl
}

function Enable-ToolsListProxyForRuntime {
    param([object]$Config, [object]$Runtime)
    if ([string](Get-ObjectValue -Object $Runtime -Name "endpointMode" -Default "") -eq "direct") {
        Set-NativeRuntimeEndpoint -Runtime $Runtime -Url (Resolve-HostRuntimeMcpUrl -Config $Config -Runtime $Runtime)
        return
    }
    $id = [string](Get-ObjectValue -Object $Runtime -Name "id" -Default "")
    if (-not (Test-ToolsListProxyTarget -Config $Config -ServerId $id)) { return }

    $settings = Get-ToolsListProxySettings -Config $Config
    $directUrl = Resolve-HostRuntimeMcpUrl -Config $Config -Runtime $Runtime
    $proxyPort = [int]$Runtime.hostPort + [int]$settings.portOffset
    $proxyContainerName = [string](Get-ObjectValue -Object $Runtime -Name "proxyContainerName" -Default "$($Runtime.containerName)-tools-list-proxy")
    $contractPath = [string](Get-ObjectValue -Object $Runtime -Name "proxyContractPath" -Default $settings.contractPath)
    if (-not (Test-Path -LiteralPath $contractPath -PathType Leaf)) { throw "Tools-list proxy contract is missing: $contractPath" }
    $baseUrl = ([string](Get-ObjectValue -Object $Config -Name "baseUrl" -Default "http://localhost")).TrimEnd("/")
    $proxyUrl = "$baseUrl`:$proxyPort/mcp"
    $Runtime | Add-Member -NotePropertyName directUrl -NotePropertyValue $directUrl -Force
    $Runtime | Add-Member -NotePropertyName proxyUrl -NotePropertyValue $proxyUrl -Force
    $Runtime | Add-Member -NotePropertyName proxyPort -NotePropertyValue $proxyPort -Force
    $Runtime | Add-Member -NotePropertyName proxyContainerName -NotePropertyValue $proxyContainerName -Force
    $Runtime | Add-Member -NotePropertyName toolsContractStatus -NotePropertyValue "fallback-direct" -Force
    $operatorToken = Get-TemplatesBetaOperatorToken -Config $Config -ServerId $id -Channel ([string](Get-ObjectValue -Object $Runtime -Name "channel" -Default "stable")) -Modern:(Test-ModernHostServer -Server $Runtime)
    $operatorTokenPath = ""
    if ($operatorToken) {
        $operatorTokenPath = Join-Path (Join-Path (Get-StateRoot -Config $Config) "beta-proxy-secrets") "templates.operator-token"
        if (-not $DryRun) {
            Initialize-HostPrivateFile -LiteralPath $operatorTokenPath
            Write-Text -Path $operatorTokenPath -Value $operatorToken
        }
    }
    if ($DryRun) {
        Write-Host "Would qualify MCP tools-list proxy for '$id': $proxyUrl -> $directUrl"
        return
    }

    Ensure-ToolsListProxyImage -Config $Config
    $isBeta = Test-ModernHostServer -Server $Runtime
    $previousProxyState = "missing"
    $backupName = ""
    if ($isBeta) {
        $previousProxyState = Get-HostContainerPublishState -ContainerName $proxyContainerName
        if ($previousProxyState -in @("unknown")) { throw "Cannot determine previous proxy state for '$proxyContainerName'." }
        if ($previousProxyState -ne "missing") {
            $backupName = "$proxyContainerName-rollback-$([guid]::NewGuid().ToString('N'))"
            Invoke-DockerCommandChecked -Arguments @("rename", $proxyContainerName, $backupName) -TimeoutSec 60 -Description "backup tools-list proxy $proxyContainerName"
            if ($previousProxyState -eq "running") {
                Invoke-DockerCommandChecked -Arguments @("stop", $backupName) -TimeoutSec 60 -Description "stop previous tools-list proxy $backupName"
            }
        }
    } else {
        [void](Invoke-DockerCommand -Arguments @("rm", "-f", $proxyContainerName) -Quiet -TimeoutSec 60)
    }
    $contractVolume = "$contractPath`:/app/tools-contract.json:ro"
    $upstreamUrl = Get-HostProxyUpstreamUrl -Server $Runtime
    try {
        $dockerArgs = @(
            "run", "-d", "--restart", "unless-stopped", "--name", $proxyContainerName,
            "--add-host", "host.docker.internal:host-gateway",
            "-p", "$proxyPort`:8080", "-v", $contractVolume
        )
        if ($operatorTokenPath) { $dockerArgs += @("-v", "$operatorTokenPath`:/app/operator-token:ro") }
        $dockerArgs += @(
            $settings.image,
            "--listen-port", "8080", "--upstream-url", $upstreamUrl,
            "--server-id", $id, "--contract-path", "/app/tools-contract.json"
        )
        if ($operatorTokenPath) { $dockerArgs += @("--operator-token-file", "/app/operator-token") }
        Invoke-DockerCommandChecked -Arguments $dockerArgs -TimeoutSec 180 -Description "docker run $proxyContainerName"
        $ready = Wait-ToolsListProxyReady -Port $proxyPort -ExpectedServerId $id -ExpectedUpstreamUrl $upstreamUrl
        if (-not $ready) {
            $logs = @(Invoke-DockerCommandCapture -Arguments @("logs", "--tail", "40", $proxyContainerName) -TimeoutSec 60 -Description "docker logs $proxyContainerName")
            throw "proxy did not become ready. $($logs -join ' ')"
        }
        $Runtime.url = $proxyUrl
        $Runtime.toolsContractStatus = "qualified"
        if ($backupName) {
            if ($isBeta) {
                $Runtime | Add-Member -NotePropertyName proxyBackupName -NotePropertyValue $backupName -Force
            } else {
                [void](Invoke-DockerCommand -Arguments @("rm", "-f", $backupName) -Quiet -TimeoutSec 60)
            }
        }
        Write-Host "Qualified MCP tools-list proxy for '$id': $proxyUrl (direct fallback: $directUrl)"
    } catch {
        if ($isBeta) {
            [void](Invoke-DockerCommand -Arguments @("rm", "-f", $proxyContainerName) -Quiet -TimeoutSec 60)
            if ($backupName) {
                Invoke-DockerCommandChecked -Arguments @("rename", $backupName, $proxyContainerName) -TimeoutSec 60 -Description "restore tools-list proxy $proxyContainerName"
                if ($previousProxyState -eq "running") {
                    Invoke-DockerCommandChecked -Arguments @("start", $proxyContainerName) -TimeoutSec 60 -Description "restart previous tools-list proxy $proxyContainerName"
                }
            }
            throw
        }
        $Runtime.url = $directUrl
        $Runtime.toolsContractStatus = "fallback-direct"
        Write-Warning "MCP tools-list proxy for '$id' was not qualified; registry will keep the direct endpoint. $($_.Exception.Message)"
        [void](Invoke-DockerCommand -Arguments @("rm", "-f", $proxyContainerName) -Quiet -TimeoutSec 60)
    }
}

function Update-ToolsListProxyPublishEndpoint {
    param([object]$Server)
    $hash = Convert-ToHash -Object $Server
    if ([string](Get-ObjectValue -Object $hash -Name "endpointMode" -Default "") -eq "direct") {
        Set-NativeRuntimeEndpoint -Runtime $hash -Url ([string]$hash.url)
        return $hash
    }
    $directUrl = [string](Get-ObjectValue -Object $hash -Name "directUrl" -Default "")
    $proxyUrl = [string](Get-ObjectValue -Object $hash -Name "proxyUrl" -Default "")
    if (-not $directUrl -or -not $proxyUrl) { return $hash }
    $proxyContainer = [string](Get-ObjectValue -Object $hash -Name "proxyContainerName" -Default "")
    $proxyPort = [int](Get-ObjectValue -Object $hash -Name "proxyPort" -Default 0)
    $id = [string](Get-ObjectValue -Object $hash -Name "id" -Default "")
    $hostPort = [int](Get-ObjectValue -Object $hash -Name "hostPort" -Default 0)
    $expectedUpstreamUrl = $(if ($hostPort -gt 0) { Get-HostProxyUpstreamUrl -Server $hash } else { "" })
    $qualified = (Get-HostContainerPublishState -ContainerName $proxyContainer) -eq "running" -and (Test-ToolsListProxyReady -Port $proxyPort -ExpectedServerId $id -ExpectedUpstreamUrl $expectedUpstreamUrl)
    $hash["url"] = $(if ($qualified) { $proxyUrl } else { $directUrl })
    $hash["toolsContractStatus"] = $(if ($qualified) { "qualified" } else { "fallback-direct" })
    return $hash
}

function Restore-ToolsListProxyTransactions {
    param([object[]]$Transactions)
    if (@($Transactions).Count -eq 0) { return }
    foreach ($transaction in @($Transactions)[(@($Transactions).Count - 1)..0]) {
        $containerName = [string](Get-ObjectValue -Object $transaction -Name "containerName" -Default "")
        $backupName = [string](Get-ObjectValue -Object $transaction -Name "backupName" -Default "")
        if ($containerName) {
            [void](Invoke-DockerCommand -Arguments @("rm", "-f", $containerName) -Quiet -TimeoutSec 60)
        }
        if ($backupName -and (Get-HostContainerPublishState -ContainerName $backupName) -ne "missing") {
            Invoke-DockerCommandChecked -Arguments @("rename", $backupName, $containerName) -TimeoutSec 60 -Description "restore tools-list proxy $containerName"
            if ([string](Get-ObjectValue -Object $transaction -Name "previousState" -Default "") -eq "running") {
                Invoke-DockerCommandChecked -Arguments @("start", $containerName) -TimeoutSec 60 -Description "restart previous tools-list proxy $containerName"
            }
        }
    }
}

function Invoke-HostGitPreflight {
    param(
        [string]$Root,
        [string[]]$Arguments,
        [int]$TimeoutSec = 45,
        [string]$Description = "Git preflight"
    )

    $previousTerminalPrompt = [Environment]::GetEnvironmentVariable("GIT_TERMINAL_PROMPT", "Process")
    $previousCredentialInteractive = [Environment]::GetEnvironmentVariable("GCM_INTERACTIVE", "Process")
    try {
        [Environment]::SetEnvironmentVariable("GIT_TERMINAL_PROMPT", "0", "Process")
        [Environment]::SetEnvironmentVariable("GCM_INTERACTIVE", "Never", "Process")
        return (Invoke-ProcessWithTimeout -FilePath "git" -Arguments (@("-C", $Root) + $Arguments) -TimeoutSec $TimeoutSec -Description $Description)
    } finally {
        [Environment]::SetEnvironmentVariable("GIT_TERMINAL_PROMPT", $previousTerminalPrompt, "Process")
        [Environment]::SetEnvironmentVariable("GCM_INTERACTIVE", $previousCredentialInteractive, "Process")
    }
}

function Assert-HostSourceCheckoutCurrent {
    try {
        $repoRoot = ((Get-GitOutput -Root $PSScriptRoot -Arguments @("rev-parse", "--show-toplevel")) -join "").Trim()
        $upstream = ((Get-GitOutput -Root $repoRoot -Arguments @("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}")) -join "").Trim()
    } catch {
        Write-Warning "Host source freshness preflight was skipped because no tracked Git upstream could be resolved."
        return
    }
    if (-not $repoRoot -or -not $upstream) {
        Write-Warning "Host source freshness preflight was skipped because no tracked Git upstream could be resolved."
        return
    }

    $trackedChanges = @(& git -C $repoRoot status --porcelain --untracked-files=no)
    if ($LASTEXITCODE -ne 0 -or $trackedChanges.Count -gt 0) {
        throw "Host source checkout has tracked changes. Restore a clean managed checkout before proxy activation."
    }

    $fetch = Invoke-HostGitPreflight -Root $repoRoot -Arguments @("fetch", "--prune") -Description "refresh host source upstream"
    if ($fetch.exitCode -ne 0) {
        throw "Host source freshness preflight failed before proxy activation. Refresh the host checkout interactively and retry."
    }
    $head = ((Get-GitOutput -Root $repoRoot -Arguments @("rev-parse", "HEAD")) -join "").Trim()
    $upstreamHead = ((Get-GitOutput -Root $repoRoot -Arguments @("rev-parse", $upstream)) -join "").Trim()
    if ($head -eq $upstreamHead) { return }

    $containsUpstream = Invoke-HostGitPreflight -Root $repoRoot -Arguments @("merge-base", "--is-ancestor", $upstreamHead, $head) -Description "compare host source with upstream"
    if ($containsUpstream.exitCode -eq 0) { return }
    throw "Host source checkout is stale or diverged from $upstream. Update it before proxy activation."
}

function Assert-RegistryPushPreflight {
    param([object]$Config)

    $registryRoot = Get-RegistryRoot -Config $Config
    if (-not (Test-Path -LiteralPath (Join-Path $registryRoot ".git") -PathType Container)) {
        throw "Registry checkout is missing: $registryRoot. Run setup interactively before proxy activation."
    }
    $result = Invoke-HostGitPreflight -Root $registryRoot -Arguments @("push", "--dry-run", "--porcelain") -Description "verify registry push access"
    if ($result.exitCode -ne 0) {
        throw "Registry push preflight failed before proxy activation. Restore non-interactive Git credentials or run the operation interactively."
    }
}

function Enable-TrackedToolsListProxiesAndPublish {
    param(
        [object]$Config,
        [string]$TargetServerId = ""
    )

    $settings = Get-ToolsListProxySettings -Config $Config
    if (-not $settings.enabled) { throw "toolsListProxy.enabled must be true for -Action proxy." }
    if ($TargetServerId -and $TargetServerId -notin @($settings.serverIds)) {
        throw "Server '$TargetServerId' is not included in toolsListProxy.serverIds."
    }
    $statePath = Get-HostStatePath -Config $Config
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "Tracked host state was not found: $statePath. Run setup once before enabling proxies."
    }
    $stateBackup = Read-Text -Path $statePath
    $state = Read-HostState -Config $Config
    $selectedIds = $(if ($TargetServerId) { @($TargetServerId) } else { @($settings.serverIds) })
    $targets = @(As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -in $selectedIds
    })
    $trackedIds = @($targets | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "id" -Default "") } | Select-Object -Unique)
    $missingIds = @($selectedIds | Where-Object { $_ -notin $trackedIds })
    if ($missingIds.Count -gt 0) { throw "Proxy targets are missing from tracked host state: $($missingIds -join ', ')." }
    $targets = @($targets | Where-Object { [string](Get-ObjectValue -Object $_ -Name "endpointMode" -Default "") -ne "direct" })
    if ($targets.Count -eq 0) { Write-Host "Selected deployments use native public MCP endpoints; no proxy activation is required."; return }

    if ($DryRun) {
        foreach ($server in $targets) {
            $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
            $hostPort = [int](Get-ObjectValue -Object $server -Name "hostPort" -Default 0)
            Write-Host "Would qualify tracked MCP tools-list proxy for '$id' on port $($hostPort + $settings.portOffset); no server setup or indexing would run."
        }
        return
    }

    foreach ($command in @("git", "docker")) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Required command was not found: $command" }
    }
    if (-not (Test-DockerDaemonAvailable -TimeoutSec 15)) {
        throw "Docker is installed but not available to the current user/session."
    }
    Assert-HostSourceCheckoutCurrent
    Assert-RegistryPushPreflight -Config $Config
    Ensure-ToolsListProxyImage -Config $Config

    $transactions = @()
    $updatedServers = @()
    $transactionId = [guid]::NewGuid().ToString("N")
    try {
        foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
            $serverHash = Convert-ToHash -Object $server
            $id = [string](Get-ObjectValue -Object $serverHash -Name "id" -Default "")
            if ($id -notin $selectedIds -or [string](Get-ObjectValue -Object $serverHash -Name "endpointMode" -Default "") -eq "direct") {
                $updatedServers += $serverHash
                continue
            }
            $hostPort = [int](Get-ObjectValue -Object $serverHash -Name "hostPort" -Default 0)
            $containerName = [string](Get-ObjectValue -Object $serverHash -Name "containerName" -Default "")
            if ($hostPort -le 0 -or -not $containerName) { throw "Tracked runtime for '$id' has no hostPort or containerName." }
            if ((Get-HostContainerPublishState -ContainerName $containerName) -ne "running" -or -not (Test-HostTcpPortOpen -Port $hostPort)) {
                throw "Direct MCP runtime for '$id' is not running on tracked port $hostPort."
            }

            $directUrl = Resolve-HostRuntimeMcpUrl -Config $Config -Runtime $serverHash
            $serverHash['directUrl'] = $directUrl
            $proxyPort = $hostPort + [int]$settings.portOffset
            $proxyContainerName = [string](Get-ObjectValue -Object $serverHash -Name "proxyContainerName" -Default "")
            if (-not $proxyContainerName) { $proxyContainerName = "$containerName-tools-list-proxy" }
            $previousState = Get-HostContainerPublishState -ContainerName $proxyContainerName
            $backupName = $(if ($previousState -eq "missing") { "" } else { "$proxyContainerName-rollback-$transactionId" })
            $transaction = [ordered]@{ containerName = $proxyContainerName; backupName = $backupName; previousState = $previousState }
            $transactions += [pscustomobject]$transaction
            if ($backupName) {
                Invoke-DockerCommandChecked -Arguments @("rename", $proxyContainerName, $backupName) -TimeoutSec 60 -Description "backup tools-list proxy $proxyContainerName"
                if ($previousState -eq "running") {
                    Invoke-DockerCommandChecked -Arguments @("stop", $backupName) -TimeoutSec 60 -Description "stop previous tools-list proxy $backupName"
                }
            }

            $contractPath = [string](Get-ObjectValue -Object $serverHash -Name "proxyContractPath" -Default $settings.contractPath)
            if (-not (Test-Path -LiteralPath $contractPath -PathType Leaf)) { throw "Tools-list proxy contract is missing: $contractPath" }
            $contractVolume = "$contractPath`:/app/tools-contract.json:ro"
            $upstreamUrl = Get-HostProxyUpstreamUrl -Server $serverHash
            Invoke-DockerCommandChecked -Arguments @(
                "run", "-d", "--restart", "unless-stopped", "--name", $proxyContainerName,
                "--add-host", "host.docker.internal:host-gateway",
                "-p", "$proxyPort`:8080", "-v", $contractVolume,
                $settings.image,
                "--listen-port", "8080", "--upstream-url", $upstreamUrl,
                "--server-id", $id, "--contract-path", "/app/tools-contract.json"
            ) -TimeoutSec 180 -Description "docker run $proxyContainerName"
            $ready = Wait-ToolsListProxyReady -Port $proxyPort -ExpectedServerId $id -ExpectedUpstreamUrl $upstreamUrl
            if (-not $ready) {
                $logs = @(Invoke-DockerCommandCapture -Arguments @("logs", "--tail", "40", $proxyContainerName) -TimeoutSec 60 -Description "docker logs $proxyContainerName")
                throw "Proxy for '$id' did not qualify. $($logs -join ' ')"
            }
            $baseUrl = ([string](Get-ObjectValue -Object $Config -Name "baseUrl" -Default "http://localhost")).TrimEnd("/")
            $proxyUrl = "$baseUrl`:$proxyPort/mcp"
            $serverHash["directUrl"] = $directUrl
            $serverHash["proxyUrl"] = $proxyUrl
            $serverHash["proxyPort"] = $proxyPort
            $serverHash["proxyContainerName"] = $proxyContainerName
            $serverHash["toolsContractStatus"] = "qualified"
            $serverHash["url"] = $proxyUrl
            $updatedServers += $serverHash
            Write-Host "Qualified tracked MCP tools-list proxy for '$id': $proxyUrl"
        }

        $stateHash = Convert-ToHash -Object $state
        $stateHash["servers"] = $updatedServers
        Write-HostState -Config $Config -State $stateHash
        Publish-Registry -Config $Config
        foreach ($transaction in $transactions) {
            $backupName = [string](Get-ObjectValue -Object $transaction -Name "backupName" -Default "")
            if ($backupName) { [void](Invoke-DockerCommand -Arguments @("rm", "-f", $backupName) -Quiet -TimeoutSec 60) }
        }
    } catch {
        try { Restore-ToolsListProxyTransactions -Transactions $transactions } catch { Write-Warning "Proxy container rollback failed: $($_.Exception.Message)" }
        Write-Text -Path $statePath -Value $stateBackup
        throw
    }
}

function Wait-HostTcpPortOpen {
    param(
        [int]$Port,
        [int]$Attempts = 18,
        [int]$DelaySeconds = 1
    )

    for ($attempt = 0; $attempt -lt $Attempts; $attempt++) {
        if (Test-HostTcpPortOpen -Port $Port -TimeoutMilliseconds 500) {
            return $true
        }
        if ($attempt -lt ($Attempts - 1)) {
            Start-Sleep -Seconds $DelaySeconds
        }
    }
    return $false
}

function Repair-TrackedMcpHostAndPublish {
    param(
        [object]$Config,
        [string]$TargetServerId = "",
        [switch]$SkipUnchangedRegistryPublish
    )

    $settings = Get-ToolsListProxySettings -Config $Config
    if (-not $settings.enabled) { throw "toolsListProxy.enabled must be true for -Action reconcile." }
    if ($TargetServerId -and $TargetServerId -notin @($settings.serverIds)) {
        throw "Server '$TargetServerId' is not included in toolsListProxy.serverIds."
    }
    $statePath = Get-HostStatePath -Config $Config
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "Tracked host state was not found: $statePath. Run setup once before reconcile."
    }
    $state = Read-HostState -Config $Config
    $selectedIds = $(if ($TargetServerId) { @($TargetServerId) } else { @($settings.serverIds) })
    $targets = @(As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -in $selectedIds
    })
    $trackedIds = @($targets | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "id" -Default "") } | Select-Object -Unique)
    $missingIds = @($selectedIds | Where-Object { $_ -notin $trackedIds })
    if ($missingIds.Count -gt 0) { throw "Reconcile targets are missing from tracked host state: $($missingIds -join ', ')." }

    if ($DryRun) {
        foreach ($server in $targets) {
            $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
            Write-Host "Would reconcile tracked MCP runtime '$id': enforce restart policy, start stopped containers, qualify its proxy, and publish only ready state."
        }
        return
    }

    foreach ($command in @("git", "docker")) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Required command was not found: $command" }
    }
    if ((Invoke-DockerCommand -Arguments @("info") -Quiet -TimeoutSec 60) -ne 0) {
        throw "Docker is installed but not available to the current user/session."
    }

    $repairIds = New-Object System.Collections.Generic.List[string]
    foreach ($server in $targets) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        $containerName = [string](Get-ObjectValue -Object $server -Name "containerName" -Default "")
        $hostPort = [int](Get-ObjectValue -Object $server -Name "hostPort" -Default 0)
        if (-not $containerName -or $hostPort -le 0) {
            throw "Tracked runtime for '$id' has no containerName or hostPort."
        }
        $containerState = Get-HostContainerPublishState -ContainerName $containerName
        if ($containerState -eq "missing" -or $containerState -eq "unknown") {
            throw "Tracked direct MCP container '$containerName' is $containerState. Run setup to recreate it."
        }
        Invoke-DockerCommandChecked -Arguments @("update", "--restart", "unless-stopped", $containerName) -TimeoutSec 60 -Description "docker restart policy $containerName"
        if ($containerState -ne "running") {
            Invoke-DockerCommandChecked -Arguments @("start", $containerName) -TimeoutSec 120 -Description "docker start $containerName"
        }
        if (-not (Wait-HostTcpPortOpen -Port $hostPort)) {
            Invoke-DockerCommandChecked -Arguments @("restart", $containerName) -TimeoutSec 180 -Description "docker restart $containerName"
            if (-not (Wait-HostTcpPortOpen -Port $hostPort)) {
                throw "Direct MCP runtime '$id' did not open tracked port $hostPort after restart."
            }
        }

        if ([string](Get-ObjectValue -Object $server -Name "endpointMode" -Default "") -eq "direct") {
            $proof = Get-HostDirectEndpointProof -Config $Config -Server $server
            if ($proof.status -eq "mismatch") {
                Write-Warning "Direct MCP '$id' serves a foreign endpoint; restarting only its qualified idle container once."
                Invoke-DockerCommandChecked -Arguments @("restart", "--time", "20", ([string]$proof.container_id)) -TimeoutSec 60 -Description "repair direct MCP identity $containerName"
                if (-not (Wait-HostTcpPortOpen -Port $hostPort)) { throw "Direct MCP '$id' port did not recover. Repeat reconcile -ServerId $id after restoring Docker availability." }
                $proof = Get-HostDirectEndpointProof -Config $Config -Server $server -Refresh
                if ($proof.status -ne "matched") { throw "Direct MCP '$id' identity did not recover after one restart. Inspect its published route, then repeat reconcile -ServerId $id. No further restart was attempted." }
            }
            if ($proof.status -ne "matched") { Write-Warning "Direct MCP '$id' identity is $($proof.status): $($proof.reason). Container retained; repeat reconcile -ServerId $id when indexing/transport is ready." }
            continue
        }

        $proxyContainerName = [string](Get-ObjectValue -Object $server -Name "proxyContainerName" -Default "$containerName-tools-list-proxy")
        $proxyPort = [int](Get-ObjectValue -Object $server -Name "proxyPort" -Default ($hostPort + [int]$settings.portOffset))
        $proxyState = Get-HostContainerPublishState -ContainerName $proxyContainerName
        if ($proxyState -ne "missing" -and $proxyState -ne "unknown") {
            Invoke-DockerCommandChecked -Arguments @("update", "--restart", "unless-stopped", $proxyContainerName) -TimeoutSec 60 -Description "docker restart policy $proxyContainerName"
            if ($proxyState -ne "running") {
                Invoke-DockerCommandChecked -Arguments @("start", $proxyContainerName) -TimeoutSec 120 -Description "docker start $proxyContainerName"
            }
        }
        $expectedUpstreamUrl = (Get-HostProxyUpstreamUrl -Server $Server)
        if ($proxyState -eq "missing" -or $proxyState -eq "unknown" -or -not (Test-ToolsListProxyReady -Port $proxyPort -ExpectedServerId $id -ExpectedUpstreamUrl $expectedUpstreamUrl)) {
            if (-not $repairIds.Contains($id)) { [void]$repairIds.Add($id) }
        }
    }

    foreach ($id in $repairIds) {
        try {
            Enable-TrackedToolsListProxiesAndPublish -Config $Config -TargetServerId $id
        } catch {
            Write-Warning "Initial MCP qualification for '$id' failed; restarting only its tracked direct runtime and retrying once. $($_.Exception.Message)"
            foreach ($server in @($targets | Where-Object { [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -eq $id -and [string](Get-ObjectValue -Object $_ -Name "endpointMode" -Default "") -ne "direct" })) {
                $containerName = [string](Get-ObjectValue -Object $server -Name "containerName" -Default "")
                $hostPort = [int](Get-ObjectValue -Object $server -Name "hostPort" -Default 0)
                Invoke-DockerCommandChecked -Arguments @("restart", $containerName) -TimeoutSec 180 -Description "docker restart $containerName"
                if (-not (Wait-HostTcpPortOpen -Port $hostPort)) {
                    throw "Direct MCP runtime '$id' did not recover on tracked port $hostPort."
                }
            }
            Enable-TrackedToolsListProxiesAndPublish -Config $Config -TargetServerId $id
        }
    }
    if ($repairIds.Count -eq 0) {
        Publish-Registry -Config $Config -SkipUnchangedHost:$SkipUnchangedRegistryPublish
    }
}

function Repair-TrackedGraphHealthchecks {
    param([object]$Config)

    $state = Read-HostState -Config $Config
    $repairCount = 0
    $shimText = @'
#!/usr/local/bin/python
import sys
import urllib.request

try:
    response = urllib.request.urlopen(sys.argv[-1], timeout=10)
    if 200 <= response.status < 400:
        print("ITL_GRAPH_HEALTH_OK")
        raise SystemExit(0)
    raise SystemExit(22)
except Exception:
    raise SystemExit(22)
'@

    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        if ([string](Get-ObjectValue -Object $server -Name "id" -Default "") -ne "graph") {
            continue
        }

        $runtimePath = [string](Get-ObjectValue -Object $server -Name "runtimePath" -Default "")
        if ($runtimePath) {
            $composePath = Join-Path $runtimePath "docker-compose.yml"
            if (Test-Path -LiteralPath $composePath -PathType Leaf) {
                $before = Read-Text -Path $composePath
                $after = Repair-GraphComposeHealthcheckText -ComposeText $before
                if ($after -cne $before) {
                    Write-Text -Path $composePath -Value $after
                    Write-Host "Updated tracked graph compose healthcheck without recreating containers: $composePath"
                    $repairCount++
                }
            }
        }

        $containerName = [string](Get-ObjectValue -Object $server -Name "containerName" -Default "")
        if (-not $containerName -or (Get-HostContainerPublishState -ContainerName $containerName) -ne "running") {
            continue
        }
        # Missing curl is an input to this repair, not a failed repair. Keep the
        # installation and final validation checked, including the success marker.
        $healthProbe = Invoke-ProcessWithTimeout -FilePath "docker" -Arguments @(
            "exec", $containerName, "curl", "-f", "http://localhost:8006/search"
        ) -TimeoutSec 20 -Description "probe graph healthcheck compatibility shim in $containerName"
        if ($healthProbe.exitCode -eq 0 -and @($healthProbe.lines | ForEach-Object { ([string]$_).Trim() }) -contains "ITL_GRAPH_HEALTH_OK") {
            continue
        }

        $shimPath = [System.IO.Path]::GetTempFileName()
        try {
            [System.IO.File]::WriteAllText($shimPath, ($shimText -replace "`r`n", "`n"), $script:Utf8NoBom)
            Invoke-DockerCommandChecked -Arguments @(
                "cp", $shimPath, "$containerName`:/usr/local/bin/curl"
            ) -TimeoutSec 30 -Description "install graph healthcheck compatibility shim in $containerName"
            Invoke-DockerCommandChecked -Arguments @(
                "exec", $containerName, "chmod", "0755", "/usr/local/bin/curl"
            ) -TimeoutSec 30 -Description "enable graph healthcheck compatibility shim in $containerName"
            $validationLines = @(Invoke-DockerCommandCapture -Arguments @(
                "exec", $containerName, "curl", "-f", "http://localhost:8006/search"
            ) -TimeoutSec 30 -Description "validate graph healthcheck compatibility shim in $containerName")
            if (@($validationLines | ForEach-Object { ([string]$_).Trim() }) -notcontains "ITL_GRAPH_HEALTH_OK") {
                $validationOutput = (($validationLines | Where-Object { $_ }) -join [Environment]::NewLine).Trim()
                throw "Graph healthcheck compatibility shim validation failed in $containerName. Output: $validationOutput"
            }
            Write-Host "Repaired running graph healthcheck without restart or indexing: $containerName"
            $repairCount++
        } finally {
            Remove-Item -LiteralPath $shimPath -Force -ErrorAction SilentlyContinue
        }
    }
    return $repairCount
}

function Set-TrackedHostRuntimeStatus {
    param(
        [object]$Config,
        [string]$Status
    )

    $state = Read-HostState -Config $Config
    $stateHash = Convert-ToHash -Object $state
    $servers = @()
    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $serverHash = Convert-ToHash -Object $server
        $serverHash["status"] = $Status
        $serverHash["health"] = $Status
        $servers += [pscustomobject]$serverHash
    }
    $stateHash["servers"] = $servers
    Write-HostState -Config $Config -State $stateHash
    Write-Host "Tracked MCP runtime status set to '$Status'."
}

function Get-McpHostWatchdogSettings {
    param([object]$Config)

    $raw = Get-ObjectValue -Object $Config -Name "watchdog" -Default $null
    $enabled = [System.Convert]::ToBoolean((Get-ObjectValue -Object $raw -Name "enabled" -Default $false))
    $intervalMinutes = [int](Get-ObjectValue -Object $raw -Name "intervalMinutes" -Default 5)
    $startupDelaySeconds = [int](Get-ObjectValue -Object $raw -Name "startupDelaySeconds" -Default 30)
    $taskName = [string](Get-ObjectValue -Object $raw -Name "taskName" -Default "ITL MCP Host Watchdog")
    $dockerDesktopRecovery = Get-ObjectValue -Object $raw -Name "dockerDesktopRecovery" -Default $null
    $dockerDesktopRecoveryEnabled = [System.Convert]::ToBoolean((Get-ObjectValue -Object $dockerDesktopRecovery -Name "enabled" -Default $true))
    $dockerDesktopRecoveryTimeoutSeconds = [int](Get-ObjectValue -Object $dockerDesktopRecovery -Name "timeoutSeconds" -Default 120)
    $dockerDesktopCommandTimeoutSeconds = [int](Get-ObjectValue -Object $dockerDesktopRecovery -Name "commandTimeoutSeconds" -Default 90)
    $dockerDesktopPollSeconds = [int](Get-ObjectValue -Object $dockerDesktopRecovery -Name "pollSeconds" -Default 5)

    if ($intervalMinutes -lt 1 -or $intervalMinutes -gt 1440) {
        throw "watchdog.intervalMinutes must be between 1 and 1440."
    }
    if ($startupDelaySeconds -lt 0 -or $startupDelaySeconds -gt 3600) {
        throw "watchdog.startupDelaySeconds must be between 0 and 3600."
    }
    if ([string]::IsNullOrWhiteSpace($taskName) -or $taskName.IndexOfAny([char[]]@("\", "/")) -ge 0) {
        throw "watchdog.taskName must be a non-empty scheduled task name without path separators."
    }
    if ($dockerDesktopRecoveryTimeoutSeconds -lt 30 -or $dockerDesktopRecoveryTimeoutSeconds -gt 900) {
        throw "watchdog.dockerDesktopRecovery.timeoutSeconds must be between 30 and 900."
    }
    if ($dockerDesktopCommandTimeoutSeconds -lt 30 -or $dockerDesktopCommandTimeoutSeconds -gt 600) {
        throw "watchdog.dockerDesktopRecovery.commandTimeoutSeconds must be between 30 and 600."
    }
    if ($dockerDesktopPollSeconds -lt 1 -or $dockerDesktopPollSeconds -gt 30) {
        throw "watchdog.dockerDesktopRecovery.pollSeconds must be between 1 and 30."
    }

    return [pscustomobject]@{
        enabled = $enabled
        intervalMinutes = $intervalMinutes
        startupDelaySeconds = $startupDelaySeconds
        taskName = $taskName
        dockerDesktopRecoveryEnabled = $dockerDesktopRecoveryEnabled
        dockerDesktopRecoveryTimeoutSeconds = $dockerDesktopRecoveryTimeoutSeconds
        dockerDesktopCommandTimeoutSeconds = $dockerDesktopCommandTimeoutSeconds
        dockerDesktopPollSeconds = $dockerDesktopPollSeconds
        dockerDesktopRecoveryStatePath = Get-McpHostWatchdogStatePath -Config $Config
    }
}

function Get-McpHostWatchdogStatePath {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "watchdog-state.json")
}

function Read-McpHostDockerRecoveryState {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-ObjectValue -Object (Read-JsonFile -Path $Path) -Name "dockerDesktopRecovery" -Default $null)
}

function Register-McpHostDockerRecoveryAttempt {
    param([object]$Settings, [string]$DesktopAction)

    # The existing locked watchdog owns both recovery and its cooldown receipt.
    # Persist before the command so interruption cannot create a restart loop.
    $path = [string](Get-ObjectValue -Object $Settings -Name "dockerDesktopRecoveryStatePath" -Default "")
    if (-not $path) { return }
    $previous = Read-McpHostDockerRecoveryState -Path $path
    $now = [DateTimeOffset]::UtcNow
    $lastAttempt = [DateTimeOffset]::MinValue
    $lastAttemptValue = Get-ObjectValue -Object $previous -Name "lastAttemptAt" -Default ""
    # PowerShell 7 may deserialize ISO timestamps as DateTime; string casting
    # would discard its UTC kind and move the cooldown by the local UTC offset.
    $hasLastAttempt = if ($lastAttemptValue -is [DateTime] -or $lastAttemptValue -is [DateTimeOffset]) {
        $lastAttempt = [DateTimeOffset]$lastAttemptValue
        $true
    } else { [DateTimeOffset]::TryParse([string]$lastAttemptValue, [ref]$lastAttempt) }
    if ($hasLastAttempt) {
        $remaining = 300 - ($now - $lastAttempt).TotalSeconds
        if ($remaining -gt 0) {
            throw "Docker Desktop recovery cooldown is active until $($lastAttempt.AddSeconds(300).ToString('o')); Engine is still unavailable. The next scheduled watchdog run will retry after the cooldown."
        }
    }
    $state = if (Test-Path -LiteralPath $path -PathType Leaf) { Read-JsonFile -Path $path } else { [pscustomobject]@{ schemaVersion = 1 } }
    $state | Add-Member -NotePropertyName dockerDesktopRecovery -NotePropertyValue ([ordered]@{
        lastAttemptAt = $now.ToString("o")
        action = $DesktopAction
        nextAttemptAt = $now.AddSeconds(300).ToString("o")
    }) -Force
    Write-JsonFile -Path $path -Value $state
}

function Write-McpHostWatchdogRunState {
    param(
        [object]$Config,
        [string]$StartedAt,
        [ValidateSet("succeeded", "failed", "disabled", "skipped")][string]$Status,
        [string]$Message = ""
    )

    $state = [ordered]@{
        schemaVersion = 1
        taskName = (Get-McpHostWatchdogSettings -Config $Config).taskName
        startedAt = $StartedAt
        completedAt = (Get-Date).ToString("o")
        status = $Status
        message = $Message
    }
    $recovery = Read-McpHostDockerRecoveryState -Path (Get-McpHostWatchdogStatePath -Config $Config)
    if ($null -ne $recovery) { $state["dockerDesktopRecovery"] = $recovery }
    $proofCache = Get-Variable -Name DirectEndpointProofCache -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $proofCache -and $null -ne $proofCache.Value) {
        $state["endpointProofs"] = @($proofCache.Value.Values)
    }
    Write-JsonFile -Path (Get-McpHostWatchdogStatePath -Config $Config) -Value $state
}

function Invoke-McpHostWatchdogRunCore {
    param([object]$Config)

    $settings = Get-McpHostWatchdogSettings -Config $Config
    $startedAt = (Get-Date).ToString("o")
    if (-not $settings.enabled) {
        Write-Host "MCP host watchdog is disabled in host config; reconcile skipped."
        Write-McpHostWatchdogRunState -Config $Config -StartedAt $startedAt -Status "disabled"
        return
    }

    $dockerRecoveryAttemptActive = $false
    try {
        $dockerRecoveryEvents = New-Object System.Collections.Generic.List[string]
        $dockerRecoveryAttemptActive = $true
        [void]$dockerRecoveryEvents.Add((Repair-DockerDesktopAvailability -Settings $settings))
        $dockerRecoveryAttemptActive = $false
        Invoke-McpHostStorageMaintenance -Config $Config
        $daemonRecoveryRetries = 0
        $graphRepairMessage = ""
        while ($true) {
            try {
                # Proofs belong only to this locked reconciliation attempt. A
                # daemon recovery begins a new attempt; owner restarts refresh.
                $script:DirectEndpointProofCache = @{}
                try {
                    $graphRepairCount = Repair-TrackedGraphHealthchecks -Config $Config
                    if ($graphRepairCount -gt 0) {
                        $graphRepairMessage = " Graph healthchecks repaired: $graphRepairCount."
                    }
                } catch {
                    $graphRepairMessage = " Graph healthcheck repair warning: $($_.Exception.Message)"
                    Write-Warning $graphRepairMessage.Trim()
                }

                Repair-TrackedMcpHostAndPublish -Config $Config -SkipUnchangedRegistryPublish
                break
            } catch {
                $reconcileFailure = $_.Exception.Message
                if ($daemonRecoveryRetries -ge 1 -or -not (Test-DockerDaemonUnavailableFailure -Message $reconcileFailure -ProbeDaemon)) {
                    throw
                }
                $daemonRecoveryRetries++
                Write-Warning "Docker daemon became unavailable during MCP reconciliation; recovering Docker Desktop and retrying the complete tracked reconciliation once. $reconcileFailure"
                $dockerRecoveryAttemptActive = $true
                [void]$dockerRecoveryEvents.Add((Repair-DockerDesktopAvailability -Settings $settings))
                $dockerRecoveryAttemptActive = $false
            }
        }

        $dockerRecovery = @($dockerRecoveryEvents) -join " -> "
        $trackedServers = @(As-Array (Get-ObjectValue -Object (Read-HostState -Config $Config) -Name "servers" -Default @()))
        $degradedServers = @($trackedServers | Where-Object {
            $badStates = @("degraded", "stopped", "missing", "unreachable", "unknown", "unavailable", "remote-disconnected")
            # Legacy records may only have health; a current protocol status is
            # authoritative when present, even if an optional capability failed.
            $availability = [string](Get-ObjectValue -Object $_ -Name "status" -Default "")
            if (-not $availability) { $availability = [string](Get-ObjectValue -Object $_ -Name "health" -Default "") }
            $availability -in $badStates
        } | ForEach-Object {
            $name = [string](Get-ObjectValue -Object $_ -Name "name" -Default (Get-ObjectValue -Object $_ -Name "id" -Default "unknown"))
            $reason = [string](Get-ObjectValue -Object $_ -Name "functionalMessage" -Default "functional qualification failed")
            "$name ($reason)"
        })
        if ($degradedServers.Count -gt 0) {
            throw "Tracked MCP reconcile left degraded endpoints: $($degradedServers -join '; ')."
        }
        foreach ($server in $trackedServers) {
            if ([string](Get-ObjectValue -Object $server -Name "functionalStatus" -Default "") -eq "degraded") {
                $name = [string](Get-ObjectValue -Object $server -Name "name" -Default (Get-ObjectValue -Object $server -Name "id" -Default "unknown"))
                $reason = [string](Get-ObjectValue -Object $server -Name "functionalMessage" -Default "functional qualification failed")
                Write-Warning "MCP '$name' is available; optional functional capability is degraded: $reason. Its dependent operation must verify the required tool."
            }
        }
        $message = "Tracked MCP runtimes, proxies, and registry reconciled. Docker availability: $dockerRecovery.$graphRepairMessage"
        Write-McpHostWatchdogRunState -Config $Config -StartedAt $startedAt -Status "succeeded" -Message $message
        Write-Host "MCP host watchdog reconcile completed."
    } catch {
        $message = $_.Exception.Message
        $dockerUnavailable = $dockerRecoveryAttemptActive -or (Test-DockerDaemonUnavailableFailure -Message $message)
        if ($dockerUnavailable) {
            try {
                Set-TrackedHostRuntimeStatus -Config $Config -Status "unavailable"
                Publish-Registry -Config $Config -SkipRuntimeRefresh
            } catch {
                Write-Warning "Could not publish unavailable MCP host state after Docker recovery failure: $($_.Exception.Message)"
            }
        } else {
            try {
                Update-HostStateForPublish -Config $Config
                Publish-Registry -Config $Config -SkipRuntimeRefresh
            } catch {
                Write-Warning "Could not publish reconciled MCP host state after watchdog failure: $($_.Exception.Message)"
            }
        }
        try {
            Write-McpHostWatchdogRunState -Config $Config -StartedAt $startedAt -Status "failed" -Message $message
        } catch {
            Write-Warning "Could not persist watchdog failure state: $($_.Exception.Message)"
        }
        throw "MCP host watchdog reconcile failed: $message"
    } finally {
        Remove-Variable -Name DirectEndpointProofCache -Scope Script -ErrorAction SilentlyContinue
    }
}

function Invoke-McpHostWatchdogRun {
    param([object]$Config)
    $startedAt = (Get-Date).ToString("o")
    if (Test-McpHostNightlyPriorityLockActive -Config $Config) {
        $message = "Nightly indexing is pending or active; watchdog reconcile skipped."
        Write-McpHostWatchdogRunState -Config $Config -StartedAt $startedAt -Status "skipped" -Message $message
        Write-Host $message
        return
    }
    $lease = Enter-McpHostMaintenanceLock -Config $Config -Operation "watchdog" -WaitSeconds 0
    if (-not $lease.acquired) {
        $message = "Host maintenance is already active; watchdog reconcile skipped."
        Write-McpHostWatchdogRunState -Config $Config -StartedAt $startedAt -Status "skipped" -Message $message
        Write-Host $message
        return
    }
    try {
        Invoke-McpHostWatchdogRunCore -Config $Config
    } finally {
        Exit-McpHostMaintenanceLock -Lease $lease
    }
}

function Assert-McpHostWatchdogTaskOwned {
    param(
        [AllowNull()][object]$Task,
        [string]$TaskName
    )

    if ($null -eq $Task) { return }
    $description = [string](Get-ObjectValue -Object $Task -Name "Description" -Default "")
    if ($description -ne $script:WatchdogDescription) {
        throw "Scheduled task '$TaskName' already exists and is not managed by this installer."
    }
}

function Get-McpHostWatchdogTask {
    param([string]$TaskName)

    if (-not (Get-Command "Get-ScheduledTask" -ErrorAction SilentlyContinue)) {
        throw "Windows ScheduledTasks module is unavailable; watchdog management requires Windows Scheduled Tasks."
    }
    return (Get-ScheduledTask -TaskName $TaskName -TaskPath $script:WatchdogTaskPath -ErrorAction SilentlyContinue)
}

function Install-McpHostWatchdog {
    param([object]$Config)

    $settings = Get-McpHostWatchdogSettings -Config $Config
    if (-not $settings.enabled) {
        throw "watchdog.enabled must be true for -Action watchdog-install."
    }
    $resolvedConfigPath = Get-FullPath $ConfigPath
    $workingDirectory = Split-Path -Parent $script:HostInstallerPath
    if ($script:HostInstallerPath.Contains('"') -or $resolvedConfigPath.Contains('"')) {
        throw "Watchdog installer and config paths must not contain double quotes."
    }
    $taskArguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Action watchdog-run -ConfigPath "{1}"' -f $script:HostInstallerPath, $resolvedConfigPath

    if ($DryRun) {
        Write-Host "Would install scheduled task '$($settings.taskName)' for the current user."
        Write-Host "Would run at user logon and every $($settings.intervalMinutes) minute(s), with a $($settings.startupDelaySeconds)-second initial delay."
        Write-Host "Task command: powershell.exe $taskArguments"
        return
    }

    foreach ($command in @("New-ScheduledTaskAction", "New-ScheduledTaskTrigger", "New-ScheduledTaskSettingsSet", "Register-ScheduledTask")) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
            throw "Windows ScheduledTasks command was not found: $command"
        }
    }
    $existingTask = Get-McpHostWatchdogTask -TaskName $settings.taskName
    Assert-McpHostWatchdogTaskOwned -Task $existingTask -TaskName $settings.taskName

    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $taskArguments -WorkingDirectory $workingDirectory
    $firstRunAt = (Get-Date).AddSeconds([Math]::Max(1, $settings.startupDelaySeconds))
    $periodicTrigger = New-ScheduledTaskTrigger -Once -At $firstRunAt -RepetitionInterval (New-TimeSpan -Minutes $settings.intervalMinutes)
    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
    if ($settings.startupDelaySeconds -gt 0 -and $logonTrigger.PSObject.Properties["Delay"]) {
        $logonTrigger.Delay = [System.Xml.XmlConvert]::ToString((New-TimeSpan -Seconds $settings.startupDelaySeconds))
    }
    $taskSettings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
    Register-ScheduledTask -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -Action $action -Trigger @($logonTrigger, $periodicTrigger) -Settings $taskSettings -Description $script:WatchdogDescription -User $currentUser -RunLevel Highest -Force | Out-Null

    Write-Host "MCP host watchdog task installed: $($settings.taskName)"
    Write-Host "Schedule: at logon and every $($settings.intervalMinutes) minute(s); overlapping runs are ignored."
    Invoke-McpHostWatchdogRun -Config $Config
}

function Show-McpHostWatchdogStatus {
    param([object]$Config)

    $settings = Get-McpHostWatchdogSettings -Config $Config
    Write-Host "Watchdog config: enabled=$($settings.enabled) intervalMinutes=$($settings.intervalMinutes) startupDelaySeconds=$($settings.startupDelaySeconds)"
    Write-Host "Scheduled task: $($settings.taskName)"
    $task = Get-McpHostWatchdogTask -TaskName $settings.taskName
    if ($null -eq $task) {
        Write-Host "Task state: not-installed"
    } else {
        Assert-McpHostWatchdogTaskOwned -Task $task -TaskName $settings.taskName
        Write-Host "Task state: $(Get-ObjectValue -Object $task -Name 'State' -Default 'unknown')"
        if (Get-Command "Get-ScheduledTaskInfo" -ErrorAction SilentlyContinue) {
            $taskInfo = Get-ScheduledTaskInfo -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -ErrorAction SilentlyContinue
            if ($null -ne $taskInfo) {
                Write-Host "Last task result: $(Get-ObjectValue -Object $taskInfo -Name 'LastTaskResult' -Default 'unknown')"
                Write-Host "Last run time: $(Get-ObjectValue -Object $taskInfo -Name 'LastRunTime' -Default 'unknown')"
                Write-Host "Next run time: $(Get-ObjectValue -Object $taskInfo -Name 'NextRunTime' -Default 'unknown')"
            }
        }
    }

    $runStatePath = Get-McpHostWatchdogStatePath -Config $Config
    if (Test-Path -LiteralPath $runStatePath -PathType Leaf) {
        $runState = Read-JsonFile -Path $runStatePath
        Write-Host "Last reconcile: status=$(Get-ObjectValue -Object $runState -Name 'status' -Default 'unknown') startedAt=$(Get-ObjectValue -Object $runState -Name 'startedAt' -Default '') completedAt=$(Get-ObjectValue -Object $runState -Name 'completedAt' -Default '')"
        $message = [string](Get-ObjectValue -Object $runState -Name "message" -Default "")
        if ($message) { Write-Host "Last reconcile message: $message" }
    } else {
        Write-Host "Last reconcile: no persisted watchdog run state"
    }
}

function Uninstall-McpHostWatchdog {
    param([object]$Config)

    $settings = Get-McpHostWatchdogSettings -Config $Config
    $task = Get-McpHostWatchdogTask -TaskName $settings.taskName
    if ($null -eq $task) {
        Write-Host "MCP host watchdog task is not installed: $($settings.taskName)"
        return
    }
    Assert-McpHostWatchdogTaskOwned -Task $task -TaskName $settings.taskName
    if ($DryRun) {
        Write-Host "Would uninstall managed scheduled task '$($settings.taskName)'."
        return
    }
    if (-not (Get-Command "Unregister-ScheduledTask" -ErrorAction SilentlyContinue)) {
        throw "Windows ScheduledTasks command was not found: Unregister-ScheduledTask"
    }
    Unregister-ScheduledTask -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -Confirm:$false
    Write-Host "MCP host watchdog task uninstalled: $($settings.taskName)"
}

function Get-McpHostNightlyIndexSettings {
    param([object]$Config)

    $raw = Get-ObjectValue -Object $Config -Name "nightlyIndex" -Default $null
    $enabled = [System.Convert]::ToBoolean((Get-ObjectValue -Object $raw -Name "enabled" -Default $false))
    $at = [string](Get-ObjectValue -Object $raw -Name "at" -Default "02:00")
    $taskName = [string](Get-ObjectValue -Object $raw -Name "taskName" -Default "ITL MCP Host Nightly Index")
    $timeoutMinutes = [int](Get-ObjectValue -Object $raw -Name "timeoutMinutes" -Default 480)
    $pollSeconds = [int](Get-ObjectValue -Object $raw -Name "pollSeconds" -Default 15)
    $configIds = @(As-Array (Get-ObjectValue -Object $raw -Name "configIds" -Default @()) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Select-Object -Unique)
    $aiGatewayRestart = [System.Convert]::ToBoolean((Get-ObjectValue -Object $raw -Name "aiGatewayRestart" -Default $false))
    if ($at -notmatch '^(?<hour>[01][0-9]|2[0-3]):(?<minute>[0-5][0-9])$') {
        throw "nightlyIndex.at must use 24-hour HH:mm format."
    }
    $hour = [int]$Matches.hour
    $minute = [int]$Matches.minute
    if ([string]::IsNullOrWhiteSpace($taskName) -or $taskName.IndexOfAny([char[]]@("\", "/")) -ge 0) {
        throw "nightlyIndex.taskName must be a non-empty scheduled task name without path separators."
    }
    if ($timeoutMinutes -lt 30 -or $timeoutMinutes -gt 1440) {
        throw "nightlyIndex.timeoutMinutes must be between 30 and 1440."
    }
    if ($pollSeconds -lt 5 -or $pollSeconds -gt 300) {
        throw "nightlyIndex.pollSeconds must be between 5 and 300."
    }
    return [pscustomobject]@{
        enabled = $enabled
        at = $at
        hour = $hour
        minute = $minute
        taskName = $taskName
        timeoutMinutes = $timeoutMinutes
        pollSeconds = $pollSeconds
        configIds = $configIds
        aiGatewayRestart = $aiGatewayRestart
    }
}

function Invoke-McpHostAiGatewayMaintenance {
    param([string]$HelperPath = (Join-Path $PSScriptRoot "ai-gateway-maintenance.ps1"), [string[]]$HelperArguments = @())
    # Indexing embeds through the host AI Gateway, whose running engine keeps the
    # server set it started with. Refresh and restart it first; never block indexing.
    if ($DryRun) {
        Write-Host "Would refresh and restart the AI Gateway Client before nightly indexing."
        return [pscustomobject]@{ status = "dry-run" }
    }
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $powershell = Join-Path $PSHOME "powershell.exe"
        $lines = @(& $powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $HelperPath @HelperArguments 2>&1 | ForEach-Object { [string]$_ })
        $line = @($lines | Where-Object { $_.TrimStart().StartsWith("{") } | Select-Object -Last 1)
        $result = if ($line.Count -eq 1) { $line[0] | ConvertFrom-Json } else { [pscustomobject]@{ status = "failed"; message = "AI Gateway maintenance returned no result line (exit code $LASTEXITCODE)." } }
    } catch {
        $result = [pscustomobject]@{ status = "failed"; message = $_.Exception.Message }
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ([string]$result.status -in @("restarted", "skipped")) {
        Write-Host "AI Gateway before nightly indexing: $($result.status)."
    } else {
        Write-Warning "AI Gateway before nightly indexing: $($result.status). $([string](Get-ObjectValue -Object $result -Name 'message' -Default '')) Indexing continues."
    }
    return $result
}

function Get-McpHostNightlyIndexStatePath {
    param([object]$Config)
    return (Join-Path (Get-StateRoot -Config $Config) "nightly-index-state.json")
}

function ConvertFrom-HostMcpResponse {
    param([string]$Text)
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line.StartsWith("data:")) { return ($line.Substring(5).Trim() | ConvertFrom-Json) }
    }
    return ($Text | ConvertFrom-Json)
}

function Get-HostMcpResponseUtf8Text {
    param([object]$Response)
    # MCP JSON/SSE is UTF-8 even when the server omits a charset. PS 5.1's
    # Content property may already have decoded the bytes with another encoding.
    $stream = Get-ObjectValue -Object $Response -Name "RawContentStream" -Default $null
    if ($null -eq $stream) { throw "MCP HTTP response has no raw UTF-8 stream." }
    return ([Text.UTF8Encoding]::new($false, $true).GetString($stream.ToArray()))
}

function Invoke-HostMcpHttpRequest {
    param([string]$Url, [string]$Method, [object]$Headers, [AllowNull()][object]$Body = $null,
        [string]$ContentType = 'application/json', [int]$TimeoutSec = 60, [switch]$ExactEndpoint)

    $requestArguments = @{ UseBasicParsing=$true; Uri=$Url; Method=$Method; Headers=$Headers; TimeoutSec=$TimeoutSec; ErrorAction='Stop' }
    if ($null -ne $Body) { $requestArguments.Body=$Body; $requestArguments.ContentType=$ContentType }
    if ($ExactEndpoint) { $requestArguments.MaximumRedirection=0 }
    $response = $null
    $requestFailure = $null
    try {
        $response = Invoke-WebRequest @requestArguments
    } catch {
        $requestFailure = $_
        $response = Get-ObjectValue -Object $_.Exception -Name 'Response' -Default $null
    }
    $statusCode = [int](Get-ObjectValue -Object $response -Name 'StatusCode' -Default 0)
    if ($ExactEndpoint -and $statusCode -ge 300 -and $statusCode -lt 400) {
        # Keep the raw header object: returning HttpResponseHeaders through the
        # generic getter enumerates it into key/value pairs in PowerShell.
        $responseHeaders = $response.Headers
        # HttpResponseHeaders exposes Location as a property in pwsh; Windows
        # PowerShell's WebHeaderCollection uses its string indexer instead.
        $locationProperty = $responseHeaders.PSObject.Properties['Location']
        $location = $(if ($null -ne $locationProperty) { [string]$locationProperty.Value } else { '' })
        if (-not $location -and $null -ne $responseHeaders) { $location = [string]$responseHeaders['Location'] }
        throw "ITL_MCP_ENDPOINT_REDIRECT: originalUrl='$Url' httpStatus=$statusCode location='$location'. Reconcile the canonical endpoint through the original host setup/proxy/cutover owner, then repeat the original qualification; do not edit registry URLs directly."
    }
    if ($null -ne $requestFailure) { throw $requestFailure }
    return $response
}

function Close-HostMcpConnection {
    param([AllowNull()][object]$Connection)

    # Only Open-HostMcpConnection can grant ownership; never infer it from headers.
    $sessionId = [string](Get-ObjectValue -Object $Connection -Name "ownedSessionId" -Default "")
    if ([string]::IsNullOrWhiteSpace($sessionId)) { return }
    $Connection.ownedSessionId = ""
    $url = [string]$Connection.url
    try {
        $headers = @{}
        foreach ($key in $Connection.headers.Keys) { $headers[$key] = $Connection.headers[$key] }
        $headers["mcp-session-id"] = $sessionId
        Invoke-HostMcpHttpRequest -Url $url -Method Delete -Headers $headers -TimeoutSec 10 -ExactEndpoint:([bool](Get-ObjectValue -Object $Connection -Name 'exactEndpoint' -Default $false)) | Out-Null
    } catch {
        # Cleanup must not replace a tool/initialization failure or fail a valid result.
        Write-Warning "Could not close the owned MCP session at '$url'; server expiry remains responsible. $($_.Exception.Message)" -WarningAction Continue
    }
}

function Open-HostMcpConnection {
    param(
        [string]$Url,
        [int]$TimeoutSec = 60,
        [switch]$ExactEndpoint
    )
    $headers = @{ Accept = "application/json, text/event-stream" }
    $body = [ordered]@{
        jsonrpc = "2.0"
        id = 1
        method = "initialize"
        params = [ordered]@{
            protocolVersion = "2025-03-26"
            capabilities = [ordered]@{}
            clientInfo = [ordered]@{ name = "itl-nightly-index"; version = "1" }
        }
    } | ConvertTo-Json -Depth 8 -Compress
    $response = Invoke-HostMcpHttpRequest -Url $Url -Method Post -ContentType "application/json" -Headers $headers -Body $body -TimeoutSec $TimeoutSec -ExactEndpoint:$ExactEndpoint
    $sessionId = [string]$response.Headers["mcp-session-id"]
    if ($sessionId) { $headers["mcp-session-id"] = $sessionId }
    $connection = [pscustomobject]@{ url = $Url; headers = $headers; nextId = 2; ownedSessionId = $sessionId; exactEndpoint = [bool]$ExactEndpoint }
    try {
        $baseResponse = Get-ObjectValue -Object $response -Name "BaseResponse" -Default $null
        $responseUri = Get-ObjectValue -Object $baseResponse -Name "ResponseUri" -Default $null
        $effectiveUrl = [string](Get-ObjectValue -Object $responseUri -Name "AbsoluteUri" -Default "")
        if ([string]::IsNullOrWhiteSpace($effectiveUrl)) {
            $request = Get-ObjectValue -Object $baseResponse -Name "RequestMessage" -Default $null
            $responseUri = Get-ObjectValue -Object $request -Name "RequestUri" -Default $null
            $effectiveUrl = [string](Get-ObjectValue -Object $responseUri -Name "AbsoluteUri" -Default "")
        }
        # Windows PowerShell and pwsh expose different effective-URI properties.
        # Keep the known initial URL if neither response shape supplies one.
        if (-not [string]::IsNullOrWhiteSpace($effectiveUrl)) {
            if ($ExactEndpoint -and -not ([Uri]$effectiveUrl).Equals([Uri]$Url)) { throw "ITL_MCP_ENDPOINT_CHANGED: originalUrl='$Url' effectiveUrl='$effectiveUrl'. Reconcile through the host owner before qualification." }
            $connection.url = $effectiveUrl
        }
        Invoke-HostMcpHttpRequest -Url $connection.url -Method Post -ContentType "application/json" -Headers $headers -Body '{"jsonrpc":"2.0","method":"notifications/initialized"}' -TimeoutSec $TimeoutSec -ExactEndpoint:$ExactEndpoint | Out-Null
        return $connection
    } catch {
        Close-HostMcpConnection -Connection $connection
        throw
    }
}

function Wait-HostMcpReadyConnection {
    param(
        [string]$Url,
        [string]$ServerId,
        [string]$ConfigId,
        [int]$TimeoutSeconds = 300,
        [int]$RetrySeconds = 2
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $lastError = ""
    do {
        try {
            return Open-HostMcpConnection -Url $Url
        } catch {
            $lastError = $_.Exception.Message
            if ((Get-Date) -ge $deadline) { break }
            Write-Host "MCP readiness pending: server=$ServerId configId=$ConfigId error=$lastError"
            Start-Sleep -Seconds $RetrySeconds
        }
    } while ((Get-Date) -lt $deadline)
    throw "MCP server '$ServerId' for configId '$ConfigId' did not become ready within $TimeoutSeconds second(s). Last error: $lastError"
}

function Invoke-HostMcpTool {
    param(
        [object]$Connection,
        [string]$Name,
        [object]$Arguments = $null,
        [int]$TimeoutSec = 120
    )
    if ($null -eq $Arguments) { $Arguments = [ordered]@{} }
    $payload = [ordered]@{
        jsonrpc = "2.0"
        id = [int]$Connection.nextId
        method = "tools/call"
        params = [ordered]@{ name = $Name; arguments = $Arguments }
    }
    $Connection.nextId = [int]$Connection.nextId + 1
    $response = Invoke-HostMcpHttpRequest -Url $Connection.url -Method Post -ContentType "application/json; charset=utf-8" -Headers $Connection.headers -Body ([Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 20 -Compress))) -TimeoutSec $TimeoutSec -ExactEndpoint:([bool](Get-ObjectValue -Object $Connection -Name 'exactEndpoint' -Default $false))
    $result = ConvertFrom-HostMcpResponse -Text (Get-HostMcpResponseUtf8Text -Response $response)
    if ($null -ne $result.PSObject.Properties["error"]) {
        throw "MCP tool '$Name' returned a JSON-RPC error: $($result.error | ConvertTo-Json -Depth 10 -Compress)"
    }
    $toolResult = Get-ObjectValue -Object $result -Name "result" -Default $null
    if ($null -eq $toolResult) { throw "MCP tool '$Name' returned no result." }
    if ([System.Convert]::ToBoolean((Get-ObjectValue -Object $toolResult -Name "isError" -Default $false))) {
        throw "MCP tool '$Name' reported an error: $($toolResult | ConvertTo-Json -Depth 10 -Compress)"
    }
    return $toolResult
}

function Get-HostMcpToolResultText {
    param([AllowNull()][object]$Result)
    if ($null -eq $Result) { return "" }
    $parts = New-Object System.Collections.Generic.List[string]
    $structured = Get-ObjectValue -Object $Result -Name "structuredContent" -Default $null
    if ($null -ne $structured) { [void]$parts.Add(($structured | ConvertTo-Json -Depth 20 -Compress)) }
    foreach ($item in As-Array (Get-ObjectValue -Object $Result -Name "content" -Default @())) {
        $text = [string](Get-ObjectValue -Object $item -Name "text" -Default "")
        if ($text) { [void]$parts.Add($text) }
    }
    if ($parts.Count -eq 0) { [void]$parts.Add(($Result | ConvertTo-Json -Depth 20 -Compress)) }
    return (@($parts) -join [Environment]::NewLine)
}

function Get-HostMcpIndexState {
    param([string]$Text)
    $value = $Text.Trim()
    if (-not $value) { return "unknown" }
    if ($value -match '(?i)("(?:status|state)"\s*:\s*"(?:failed|error)"|"failed"\s*:\s*(?:true|[1-9][0-9]*)|\bindex(?:ing)?[_ -]?failed\b|ошибк[аи].{0,40}индексац)') {
        return "failed"
    }
    if ($value -match '(?i)("(?:is_)?indexing"\s*:\s*true|"(?:pending|running)"\s*:\s*[1-9][0-9]*|"(?:status|state)"\s*:\s*"(?:pending|running|indexing|in_progress|processing)")') {
        return "running"
    }
    if ($value -match '(?i)("(?:is_)?indexing"\s*:\s*false|"(?:pending|running|failed)"\s*:\s*0|"(?:status|state)"\s*:\s*"(?:completed|complete|succeeded|idle|skipped)"|индексац.{0,40}заверш)') {
        return "succeeded"
    }
    if ($value -match '(?i)\b(?:pending|in[_ -]?progress|processing|indexing)\b') { return "running" }
    if ($value -match '(?i)\b(?:completed|succeeded|idle|skipped)\b') { return "succeeded" }
    return "unknown"
}

function Wait-HostMcpIndexCompletion {
    param(
        [object]$Connection,
        [string]$StatusTool,
        [string]$ServerId,
        [string]$ConfigId,
        [int]$TimeoutMinutes,
        [int]$PollSeconds
    )
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $successfulPolls = 0
    $lastText = ""
    $lastProbeError = ""
    # The caller owns the initial connection; this wait owns any replacements.
    $initialConnection = $Connection
    try {
        while ((Get-Date) -lt $deadline) {
            try {
                $result = Invoke-HostMcpTool -Connection $Connection -Name $StatusTool -TimeoutSec 300
                $lastProbeError = ""
            } catch {
                $lastProbeError = $_.Exception.Message
                $successfulPolls = 0
                Write-Warning "Index status probe failed transiently: server=$ServerId configId=$ConfigId error=$lastProbeError"
                if ((Get-Date) -ge $deadline) { break }
                Start-Sleep -Seconds $PollSeconds
                try {
                    $reconnectUrl = [string]$Connection.url
                    Close-HostMcpConnection -Connection $Connection
                    $Connection = Open-HostMcpConnection -Url $reconnectUrl -TimeoutSec 60
                } catch {
                    $lastProbeError = $_.Exception.Message
                    Write-Warning "Index status reconnect pending: server=$ServerId configId=$ConfigId error=$lastProbeError"
                }
                continue
            }
            $lastText = Get-HostMcpToolResultText -Result $result
            $state = Get-HostMcpIndexState -Text $lastText
            Write-Host "Index status: server=$ServerId configId=$ConfigId state=$state"
            if ($state -eq "failed") {
                throw "Incremental indexing failed for '$ServerId' configId '$ConfigId': $lastText"
            }
            if ($state -eq "succeeded") {
                $successfulPolls++
                if ($successfulPolls -ge 2) { return }
            } else {
                $successfulPolls = 0
            }
            Start-Sleep -Seconds $PollSeconds
        }
        throw "Incremental indexing did not reach a stable successful status for '$ServerId' configId '$ConfigId' within $TimeoutMinutes minute(s). Last status: $lastText. Last probe error: $lastProbeError"
    } finally {
        if (-not [object]::ReferenceEquals($Connection, $initialConnection)) { Close-HostMcpConnection -Connection $Connection }
    }
}

function Get-TrackedProjectServerForConfig {
    param(
        [object]$Config,
        [string]$ConfigId,
        [string]$ServerId
    )
    $state = Read-HostState -Config $Config
    $matches = @(As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "scope" -Default "") -eq "project" -and
        [string](Get-ObjectValue -Object $_ -Name "configId" -Default "") -eq $ConfigId -and
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -eq $ServerId
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one tracked '$ServerId' project server for configId '$ConfigId', found $($matches.Count). Run setup before installing nightly indexing."
    }
    return $matches[0]
}

function Get-TrackedServerControlUrl {
    param([object]$Server)
    $hostPort = [int](Get-ObjectValue -Object $Server -Name "hostPort" -Default 0)
    if ($hostPort -le 0) { throw "Tracked MCP server has no valid hostPort." }
    return "http://127.0.0.1:$hostPort/mcp"
}

function Invoke-CodeIncrementalIndex {
    param(
        [object]$Server,
        [string]$ConfigId,
        [object]$Settings
    )
    $url = Get-TrackedServerControlUrl -Server $Server
    Write-Host "Starting incremental code indexing for configId '$ConfigId' through $url"
    if ($DryRun) { return }
    $connection = Open-HostMcpConnection -Url $url
    try {
        $accepted = Invoke-HostMcpTool -Connection $connection -Name "reindex" -Arguments ([ordered]@{ force = $false })
        Write-Host "Code incremental indexing accepted: $(Get-HostMcpToolResultText -Result $accepted)"
        Start-Sleep -Seconds $Settings.pollSeconds
        Wait-HostMcpIndexCompletion -Connection $connection -StatusTool "stats" -ServerId "code" -ConfigId $ConfigId -TimeoutMinutes $Settings.timeoutMinutes -PollSeconds $Settings.pollSeconds
    } finally {
        Close-HostMcpConnection -Connection $connection
    }
}

function Restart-GraphForIncrementalIndex {
    param(
        [object]$Config,
        [object]$Server,
        [string]$ConfigId
    )
    $runtimePath = [string](Get-ObjectValue -Object $Server -Name "runtimePath" -Default "")
    $composeProject = [string](Get-ObjectValue -Object $Server -Name "composeProject" -Default "")
    if (-not $runtimePath -or -not $composeProject) {
        throw "Tracked graph server for configId '$ConfigId' has no compose runtime state. Run setup before nightly indexing."
    }
    $composePath = Join-Path $runtimePath "docker-compose.yml"
    $envPath = Join-Path $runtimePath ".env"
    if (-not (Test-Path -LiteralPath $composePath -PathType Leaf) -or -not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
        throw "Tracked graph runtime files are missing for configId '$ConfigId': $runtimePath"
    }
    $envText = Read-Text -Path $envPath
    if ($envText -notmatch '(?m)^RESET_DATABASE=false\s*$') {
        throw "Graph incremental indexing refuses to restart configId '$ConfigId' because runtime .env does not prove RESET_DATABASE=false."
    }
    if ($envText -notmatch '(?m)^AUTO_UPDATE_ON_STARTUP=true\s*$') {
        throw "Graph incremental indexing refuses to restart configId '$ConfigId' because runtime .env does not prove AUTO_UPDATE_ON_STARTUP=true."
    }
    $graphSettings = Get-ObjectValue -Object $Config -Name "graphMetadataSearchServer" -Default $null
    $service = [string](Get-ObjectValue -Object $graphSettings -Name "composeService" -Default "mcp-app")
    if ($service -notmatch '^[A-Za-z0-9_.-]+$') { throw "graphMetadataSearchServer.composeService contains unsupported characters." }
    Write-Host "Restarting only graph MCP service '$service' for incremental indexing of configId '$ConfigId'; Neo4j is preserved."
    if ($DryRun) { return }
    Invoke-DockerCommandChecked -Arguments @("compose", "-p", $composeProject, "-f", $composePath, "--env-file", $envPath, "restart", $service) -TimeoutSec 240 -Description "docker compose restart graph MCP service for $ConfigId"
    $hostPort = [int](Get-ObjectValue -Object $Server -Name "hostPort" -Default 0)
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        if (Test-HostTcpPortOpen -Port $hostPort -TimeoutMilliseconds 1000) { return }
        Start-Sleep -Seconds 2
    }
    throw "Graph MCP service for configId '$ConfigId' did not reopen port $hostPort after incremental restart."
}

function Invoke-GraphIncrementalIndex {
    param(
        [object]$Config,
        [object]$Server,
        [string]$ConfigId,
        [object]$Settings
    )
    Restart-GraphForIncrementalIndex -Config $Config -Server $Server -ConfigId $ConfigId
    if ($DryRun) { return }
    $connection = Wait-HostMcpReadyConnection -Url (Get-TrackedServerControlUrl -Server $Server) -ServerId "graph" -ConfigId $ConfigId
    try {
        Wait-HostMcpIndexCompletion -Connection $connection -StatusTool "get_indexing_status" -ServerId "graph" -ConfigId $ConfigId -TimeoutMinutes $Settings.timeoutMinutes -PollSeconds $Settings.pollSeconds
    } finally {
        Close-HostMcpConnection -Connection $connection
    }
}

function Get-TrackedConfigurationStateForId {
    param([object]$Config, [string]$ConfigId)
    $state = Read-HostState -Config $Config
    return @(As-Array (Get-ObjectValue -Object $state -Name "configurations" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "configId" -Default "") -eq $ConfigId
    } | Select-Object -First 1)
}

function Set-NightlyConfigurationState {
    param(
        [object]$Config,
        [object]$ConfigurationState,
        [AllowNull()][object]$PreviousState,
        [string]$DumpedAt,
        [string]$ReportGeneratedAt,
        [ValidateSet("running", "unchanged", "succeeded", "failed")][string]$Status,
        [string]$Message = "",
        [string]$IndexedAt = "",
        [string]$IndexInputFingerprint = ""
    )
    if ($DryRun) {
        Write-Host "Would persist nightly index state for configId '$([string]$ConfigurationState.configId)': status=$Status"
        return
    }
    $configHash = Convert-ToHash -Object $ConfigurationState
    $previousIndexedAt = [string](Get-ObjectValue -Object $PreviousState -Name "indexedAt" -Default "")
    $configHash["dumpedAt"] = $DumpedAt
    $configHash["reportGeneratedAt"] = $ReportGeneratedAt
    $configHash["nightlyIndexStatus"] = $Status
    $configHash["nightlyIndexMessage"] = $Message
    $configHash["indexedAt"] = $(if ($IndexedAt) { $IndexedAt } else { $previousIndexedAt })
    if ($IndexInputFingerprint -and $Status -in @("succeeded", "unchanged")) {
        $configHash["indexInputFingerprint"] = $IndexInputFingerprint
    } else {
        $previousInputFingerprint = [string](Get-ObjectValue -Object $PreviousState -Name "indexInputFingerprint" -Default "")
        if ($previousInputFingerprint) { $configHash["indexInputFingerprint"] = $previousInputFingerprint }
    }
    Update-HostStateConfigurations -Config $Config -ConfigStates @([pscustomobject]$configHash)

    if ($Status -notin @("succeeded", "unchanged")) { return }
    $effectiveIndexedAt = [string]$configHash["indexedAt"]
    $effectiveInputFingerprint = [string]$configHash["indexInputFingerprint"]
    $state = Read-HostState -Config $Config
    $stateHash = Convert-ToHash -Object $state
    $servers = @()
    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $serverHash = Convert-ToHash -Object $server
        if ([string](Get-ObjectValue -Object $server -Name "scope" -Default "") -eq "project" -and
            [string](Get-ObjectValue -Object $server -Name "configId" -Default "") -eq [string]$ConfigurationState.configId -and
            [string](Get-ObjectValue -Object $server -Name "id" -Default "") -in @("code", "graph")) {
            $serverHash["configurationName"] = [string](Get-ObjectValue -Object $ConfigurationState -Name "configurationName" -Default "")
            $serverHash["configurationVersion"] = [string](Get-ObjectValue -Object $ConfigurationState -Name "configurationVersion" -Default "")
            $serverHash["sourceCommit"] = [string](Get-ObjectValue -Object $ConfigurationState -Name "sourceCommit" -Default "")
            $serverHash["sourceFingerprint"] = [string]$ConfigurationState.sourceFingerprint
            $serverHash["sourceContentFingerprint"] = [string]$ConfigurationState.sourceContentFingerprint
            $serverHash["reportHash"] = [string]$ConfigurationState.reportHash
            $serverHash["indexInputFingerprint"] = $effectiveInputFingerprint
            $serverHash["indexedAt"] = $effectiveIndexedAt
        }
        $servers += [pscustomobject]$serverHash
    }
    $stateHash["servers"] = $servers
    Write-HostState -Config $Config -State $stateHash
}

function Invoke-NightlyConfigurationIndex {
    param(
        [object]$Config,
        [object]$Configuration,
        [object]$Settings
    )
    $configId = [string](Get-ObjectValue -Object $Configuration -Name "configId" -Default "")
    $dump = Get-ObjectValue -Object $Configuration -Name "dump" -Default $null
    if ($null -eq $dump) {
        throw "Nightly indexing requires configuration.dump settings for configId '$configId' so the index cannot be refreshed from a stale source folder."
    }
    $previousState = Get-TrackedConfigurationStateForId -Config $Config -ConfigId $configId
    Write-HostPhase "Nightly configuration refresh for configId $configId"
    Invoke-HostConfigDumpHelper -ResolvedConfigPath (Get-FullPath $ConfigPath) -TargetConfigId $configId
    $dumpedAt = (Get-Date).ToString("o")
    $configurationState = Refresh-Configuration -Config $Config -Configuration $Configuration
    $reportGeneratedAt = (Get-Date).ToString("o")
    $inputFingerprint = Get-Sha256Text -Value ("source={0}|report={1}" -f [string]$configurationState.sourceContentFingerprint, [string]$configurationState.reportHash)
    $previousInputFingerprint = [string](Get-ObjectValue -Object $previousState -Name "indexInputFingerprint" -Default "")
    $previousNightlyStatus = [string](Get-ObjectValue -Object $previousState -Name "nightlyIndexStatus" -Default "")
    $previousIndexedAt = [string](Get-ObjectValue -Object $previousState -Name "indexedAt" -Default "")
    if (-not $previousInputFingerprint -and $null -ne $previousState -and $previousIndexedAt -and $previousNightlyStatus -notin @("running", "failed")) {
        $previousInputFingerprint = Get-Sha256Text -Value ("source={0}|report={1}" -f [string](Get-ObjectValue -Object $previousState -Name "sourceContentFingerprint" -Default ""), [string](Get-ObjectValue -Object $previousState -Name "reportHash" -Default ""))
    }
    if ($previousInputFingerprint -and $previousInputFingerprint -eq $inputFingerprint) {
        Set-NightlyConfigurationState -Config $Config -ConfigurationState $configurationState -PreviousState $previousState -DumpedAt $dumpedAt -ReportGeneratedAt $reportGeneratedAt -Status "unchanged" -Message "Fresh dump and report match the indexed input." -IndexInputFingerprint $inputFingerprint
        Write-Host "Nightly indexing skipped for configId '$configId': fresh dump and report are unchanged."
        return [pscustomobject]@{ configId = $configId; status = "unchanged"; inputFingerprint = $inputFingerprint }
    }

    Set-NightlyConfigurationState -Config $Config -ConfigurationState $configurationState -PreviousState $previousState -DumpedAt $dumpedAt -ReportGeneratedAt $reportGeneratedAt -Status "running" -Message "Incremental code and graph indexing is running." -IndexInputFingerprint $inputFingerprint
    try {
        $codeServer = Get-TrackedProjectServerForConfig -Config $Config -ConfigId $configId -ServerId "code"
        $graphServer = Get-TrackedProjectServerForConfig -Config $Config -ConfigId $configId -ServerId "graph"
        Invoke-CodeIncrementalIndex -Server $codeServer -ConfigId $configId -Settings $Settings
        Invoke-GraphIncrementalIndex -Config $Config -Server $graphServer -ConfigId $configId -Settings $Settings
        $indexedAt = (Get-Date).ToString("o")
        Set-NightlyConfigurationState -Config $Config -ConfigurationState $configurationState -PreviousState $previousState -DumpedAt $dumpedAt -ReportGeneratedAt $reportGeneratedAt -Status "succeeded" -Message "Fresh dump and report were incrementally indexed by code and graph." -IndexedAt $indexedAt -IndexInputFingerprint $inputFingerprint
        return [pscustomobject]@{ configId = $configId; status = "succeeded"; inputFingerprint = $inputFingerprint; indexedAt = $indexedAt }
    } catch {
        $message = $_.Exception.Message
        Set-NightlyConfigurationState -Config $Config -ConfigurationState $configurationState -PreviousState $previousState -DumpedAt $dumpedAt -ReportGeneratedAt $reportGeneratedAt -Status "failed" -Message $message -IndexInputFingerprint $inputFingerprint
        throw
    }
}

function Invoke-McpHostNightlyIndexRunCore {
    param([object]$Config)
    $settings = Get-McpHostNightlyIndexSettings -Config $Config
    $startedAt = (Get-Date).ToString("o")
    if (-not $settings.enabled) {
        $disabled = [ordered]@{ schemaVersion = 1; taskName = $settings.taskName; startedAt = $startedAt; completedAt = (Get-Date).ToString("o"); status = "disabled"; configurations = @(); message = "nightlyIndex.enabled is false" }
        if (-not $DryRun) { Write-JsonFile -Path (Get-McpHostNightlyIndexStatePath -Config $Config) -Value $disabled }
        Write-Host "MCP host nightly indexing is disabled in host config."
        return
    }
    $selected = @()
    foreach ($configuration in As-Array (Get-ObjectValue -Object $Config -Name "configurations" -Default @())) {
        $id = [string](Get-ObjectValue -Object $configuration -Name "configId" -Default "")
        if ($settings.configIds.Count -gt 0 -and $settings.configIds -notcontains $id) { continue }
        $selected += $configuration
    }
    if ($selected.Count -eq 0) { throw "No configurations matched nightlyIndex.configIds." }
    Assert-McpStorageAdmission -Config $Config
    if ($settings.configIds.Count -gt 0) {
        $selectedIds = @($selected | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "configId" -Default "") })
        $missing = @($settings.configIds | Where-Object { $selectedIds -notcontains $_ })
        if ($missing.Count -gt 0) { throw "nightlyIndex.configIds contains unknown configuration(s): $($missing -join ', ')" }
    }
    $aiGateway = if ($settings.aiGatewayRestart) { Invoke-McpHostAiGatewayMaintenance } else { $null }
    $results = @()
    try {
        foreach ($configuration in $selected) {
            $result = Invoke-NightlyConfigurationIndex -Config $Config -Configuration $configuration -Settings $settings
            $results += $result
            if (-not $DryRun) { Publish-Registry -Config $Config }
        }
        $state = [ordered]@{ schemaVersion = 1; taskName = $settings.taskName; startedAt = $startedAt; completedAt = (Get-Date).ToString("o"); status = "succeeded"; configurations = $results; aiGateway = $aiGateway; message = "Fresh configuration dumps, reports, and incremental indexes completed." }
        if (-not $DryRun) { Write-JsonFile -Path (Get-McpHostNightlyIndexStatePath -Config $Config) -Value $state }
        Write-Host "MCP host nightly indexing completed."
    } catch {
        $message = $_.Exception.Message
        $state = [ordered]@{ schemaVersion = 1; taskName = $settings.taskName; startedAt = $startedAt; completedAt = (Get-Date).ToString("o"); status = "failed"; configurations = $results; aiGateway = $aiGateway; message = $message }
        if (-not $DryRun) {
            try { Write-JsonFile -Path (Get-McpHostNightlyIndexStatePath -Config $Config) -Value $state } catch { Write-Warning "Could not persist nightly indexing failure state: $($_.Exception.Message)" }
        }
        throw "MCP host nightly indexing failed: $message"
    }
}

function Invoke-McpHostNightlyIndexRun {
    param([object]$Config)
    $priorityLease = Enter-McpHostNightlyPriorityLock -Config $Config
    if (-not $priorityLease.acquired) { throw "MCP host nightly indexing is already pending or active." }
    $lease = $null
    try {
        $lease = Enter-McpHostMaintenanceLock -Config $Config -Operation "nightly-index" -WaitSeconds 1800
        if (-not $lease.acquired) {
            throw "MCP host nightly indexing could not acquire the host maintenance lock within 30 minutes."
        }
        Invoke-McpHostNightlyIndexRunCore -Config $Config
    } finally {
        Exit-McpHostMaintenanceLock -Lease $lease
        Exit-McpHostNightlyPriorityLock -Lease $priorityLease
    }
}

function Assert-McpHostNightlyIndexTaskOwned {
    param([AllowNull()][object]$Task, [string]$TaskName)
    if ($null -eq $Task) { return }
    if ([string](Get-ObjectValue -Object $Task -Name "Description" -Default "") -ne $script:NightlyIndexDescription) {
        throw "Scheduled task '$TaskName' already exists and is not managed by this installer."
    }
}

function Get-McpHostNightlyIndexTask {
    param([string]$TaskName)
    if (-not (Get-Command "Get-ScheduledTask" -ErrorAction SilentlyContinue)) {
        throw "Windows ScheduledTasks module is unavailable; nightly index management requires Windows Scheduled Tasks."
    }
    return (Get-ScheduledTask -TaskName $TaskName -TaskPath $script:WatchdogTaskPath -ErrorAction SilentlyContinue)
}

function Install-McpHostNightlyIndex {
    param([object]$Config)
    $settings = Get-McpHostNightlyIndexSettings -Config $Config
    if (-not $settings.enabled) { throw "nightlyIndex.enabled must be true for -Action nightly-index-install." }
    $resolvedConfigPath = Get-FullPath $ConfigPath
    $workingDirectory = Split-Path -Parent $script:HostInstallerPath
    if ($script:HostInstallerPath.Contains('"') -or $resolvedConfigPath.Contains('"')) { throw "Nightly index installer and config paths must not contain double quotes." }
    $taskArguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Action nightly-index-run -ConfigPath "{1}"' -f $script:HostInstallerPath, $resolvedConfigPath
    if ($DryRun) {
        Write-Host "Would install scheduled task '$($settings.taskName)' for the current user."
        Write-Host "Would run daily at $($settings.at), timeout $($settings.timeoutMinutes) minute(s); overlapping runs would be ignored."
        Write-Host "Task command: powershell.exe $taskArguments"
        return
    }
    foreach ($command in @("New-ScheduledTaskAction", "New-ScheduledTaskTrigger", "New-ScheduledTaskSettingsSet", "Register-ScheduledTask")) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Windows ScheduledTasks command was not found: $command" }
    }
    $existingTask = Get-McpHostNightlyIndexTask -TaskName $settings.taskName
    Assert-McpHostNightlyIndexTaskOwned -Task $existingTask -TaskName $settings.taskName
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $taskArguments -WorkingDirectory $workingDirectory
    $runAt = (Get-Date).Date.AddHours($settings.hour).AddMinutes($settings.minute)
    $trigger = New-ScheduledTaskTrigger -Daily -At $runAt
    $taskSettings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes ($settings.timeoutMinutes + 30))
    Register-ScheduledTask -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -Action $action -Trigger $trigger -Settings $taskSettings -Description $script:NightlyIndexDescription -User $currentUser -RunLevel Highest -Force | Out-Null
    Write-Host "MCP host nightly index task installed: $($settings.taskName)"
    Write-Host "Schedule: daily at $($settings.at); overlapping runs are ignored."
}

function Show-McpHostNightlyIndexStatus {
    param([object]$Config)
    $settings = Get-McpHostNightlyIndexSettings -Config $Config
    Write-Host "Nightly index config: enabled=$($settings.enabled) at=$($settings.at) timeoutMinutes=$($settings.timeoutMinutes) pollSeconds=$($settings.pollSeconds) configIds=$(if ($settings.configIds.Count -gt 0) { $settings.configIds -join ',' } else { '<all>' })"
    Write-Host "Scheduled task: $($settings.taskName)"
    $task = Get-McpHostNightlyIndexTask -TaskName $settings.taskName
    if ($null -eq $task) {
        Write-Host "Task state: not-installed"
    } else {
        Assert-McpHostNightlyIndexTaskOwned -Task $task -TaskName $settings.taskName
        Write-Host "Task state: $(Get-ObjectValue -Object $task -Name 'State' -Default 'unknown')"
        if (Get-Command "Get-ScheduledTaskInfo" -ErrorAction SilentlyContinue) {
            $info = Get-ScheduledTaskInfo -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -ErrorAction SilentlyContinue
            if ($null -ne $info) {
                Write-Host "Last task result: $(Get-ObjectValue -Object $info -Name 'LastTaskResult' -Default 'unknown')"
                Write-Host "Last run time: $(Get-ObjectValue -Object $info -Name 'LastRunTime' -Default 'unknown')"
                Write-Host "Next run time: $(Get-ObjectValue -Object $info -Name 'NextRunTime' -Default 'unknown')"
            }
        }
    }
    $statePath = Get-McpHostNightlyIndexStatePath -Config $Config
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        $state = Read-JsonFile -Path $statePath
        Write-Host "Last nightly index: status=$(Get-ObjectValue -Object $state -Name 'status' -Default 'unknown') startedAt=$(Get-ObjectValue -Object $state -Name 'startedAt' -Default '') completedAt=$(Get-ObjectValue -Object $state -Name 'completedAt' -Default '')"
        $message = [string](Get-ObjectValue -Object $state -Name "message" -Default "")
        if ($message) { Write-Host "Last nightly index message: $message" }
    } else {
        Write-Host "Last nightly index: no persisted run state"
    }
}

function Uninstall-McpHostNightlyIndex {
    param([object]$Config)
    $settings = Get-McpHostNightlyIndexSettings -Config $Config
    $task = Get-McpHostNightlyIndexTask -TaskName $settings.taskName
    if ($null -eq $task) { Write-Host "MCP host nightly index task is not installed: $($settings.taskName)"; return }
    Assert-McpHostNightlyIndexTaskOwned -Task $task -TaskName $settings.taskName
    if ($DryRun) { Write-Host "Would uninstall managed scheduled task '$($settings.taskName)'."; return }
    if (-not (Get-Command "Unregister-ScheduledTask" -ErrorAction SilentlyContinue)) { throw "Windows ScheduledTasks command was not found: Unregister-ScheduledTask" }
    Unregister-ScheduledTask -TaskName $settings.taskName -TaskPath $script:WatchdogTaskPath -Confirm:$false
    Write-Host "MCP host nightly index task uninstalled: $($settings.taskName)"
}

function Get-HostServerSafeHealthTool {
    param([string]$ServerId, [switch]$IncludeUpstream)

    switch ($ServerId) {
        "syntax" { return "syntaxcheck" }
        "ssl" { return "vector_store_state" }
        "templates" { return "list_templates" }
        "codechecker" { if ($IncludeUpstream) { return "fetch_its" }; return "" }
        "bookstack" { return "index_status" }
        "mantis" { return "health" }
        "sppr" { return "sppr_index_status" }
        "document-management" { return "health" }
        "code" { return "stats" }
        "graph" { return "get_indexing_status" }
        default { return "" }
    }
}

function Get-HostServerSafeHealthArguments {
    param([string]$ServerId)

    if ($ServerId -eq "codechecker") { return [ordered]@{ id = "root" } }
    if ($ServerId -eq "syntax") { return [ordered]@{ code = "Procedure HealthCheck()`nEndProcedure"; file_name = "HealthCheck.bsl" } }
    return $null
}

function ConvertFrom-GraphIndexStatus {
    param([AllowNull()][object]$Result)
    # One stateless decoder owns legacy and v2 status semantics for health and
    # cutover. TextContent contains JSON, not a human status string to match.
    if ($null -eq $Result) { throw "Graph get_indexing_status returned no result." }
    if (Get-ObjectValue -Object $Result -Name "isError" -Default $false) { throw "Graph get_indexing_status reported an MCP tool error." }
    $payload = Get-ObjectValue -Object $Result -Name "structuredContent" -Default $null
    if ($null -eq $payload) {
        $content = Get-ObjectValue -Object $Result -Name "content" -Default $null
        if ($null -ne $content) {
            $parts = @(As-Array $content | Where-Object { [string](Get-ObjectValue -Object $_ -Name "type" -Default "") -eq "text" })
            if ($parts.Count -ne 1) { throw "Graph status requires exactly one JSON TextContent block." }
            $payload = [string](Get-ObjectValue -Object $parts[0] -Name "text" -Default "")
        } else { $payload = $Result }
    }
    if ($payload -is [string]) { $payload = ConvertFrom-Json -InputObject $payload -ErrorAction Stop }
    $nested = Get-ObjectValue -Object $payload -Name "result" -Default $null
    if ($nested -is [string]) { $payload = ConvertFrom-Json -InputObject $nested -ErrorAction Stop }
    $envelopeError = Get-ObjectValue -Object $payload -Name "error" -Default $null
    if ($null -ne $envelopeError) {
        $code = [string](Get-ObjectValue -Object $envelopeError -Name "code" -Default "unknown")
        throw "Graph get_indexing_status returned a typed error ($code)."
    }
    $version = Get-ObjectValue -Object $payload -Name "contract_version" -Default $null
    if ($null -ne $version) {
        $context = Get-ObjectValue -Object $payload -Name "context" -Default $null
        if ([string]$version -ne "2.0" -or [string](Get-ObjectValue -Object $context -Name "tool" -Default "") -ne "get_indexing_status") {
            throw "Graph status has an unsupported version or a different tool context."
        }
        $payload = Get-ObjectValue -Object $payload -Name "data" -Default $null
    }
    $tasks = Get-ObjectValue -Object $payload -Name "background_tasks" -Default $null
    if ($null -eq $tasks -or $tasks -is [string] -or $tasks -is [array]) { throw "Graph get_indexing_status did not expose a background_tasks object." }
    $entries = @((Convert-ToHash -Object $tasks).GetEnumerator())
    if ($entries.Count -eq 0) { throw "Graph get_indexing_status exposed no background tasks." }
    $anyRunning = Get-ObjectValue -Object $payload -Name "any_running" -Default $null
    if ($null -ne $anyRunning -and $anyRunning -isnot [bool]) { throw "Graph any_running must be a boolean." }
    $running = $anyRunning -eq $true
    foreach ($task in $entries) {
        $status = [string](Get-ObjectValue -Object $task.Value -Name "status" -Default "")
        $errorText = [string](Get-ObjectValue -Object $task.Value -Name "error" -Default "")
        if ($status -match '^(?i:failed|error)$' -or ($errorText -and $status -ne "skipped")) { throw "Graph background task '$($task.Key)' failed: $errorText" }
        if ($status -match '^(?i:running|pending|in_progress|processing)$') { $running = $true }
        elseif ($status -notmatch '^(?i:completed|complete|succeeded|idle|skipped)$') { throw "Graph background task '$($task.Key)' has unknown status '$status'." }
    }
    return [pscustomobject]@{ running = $running; phase = "background_tasks"; collections = $null; backgroundTasks = $tasks }
}

function Get-GraphFunctionalHealth {
    param(
        [object]$Server,
        [AllowNull()][object]$StatusValue
    )

    try {
        $activity = ConvertFrom-GraphIndexStatus -Result $StatusValue
        $tasks = @((Convert-ToHash -Object $activity.backgroundTasks).GetEnumerator())
        $runningVectorTasks = @($tasks | Where-Object {
            $_.Name -in @("vector_indexing", "routine_embedding_indexing") -and
            [string](Get-ObjectValue -Object $_.Value -Name "status" -Default "") -match '^(?i:running|pending|in_progress)$'
        })
        if ($runningVectorTasks.Count -gt 0) {
            $containerName = [string](Get-ObjectValue -Object $Server -Name "containerName" -Default "")
            if ($containerName) {
                $logs = @(Invoke-DockerCommandCapture -Arguments @("logs", "--tail", "2000", $containerName) -TimeoutSec 45 -Description "inspect Graph functional health in $containerName")
                $logText = $logs -join [Environment]::NewLine
                if ($logText -match '(?i)EMBEDDING MODEL MISMATCH DETECTED|Exiting process due to embedding model mismatch') {
                    return [pscustomobject]@{ status = "degraded"; message = "Graph vector indexing is blocked by an embedding model mismatch; an explicit reset/reindex is required." }
                }
            }
        }
    } catch {
        return [pscustomobject]@{ status = "degraded"; message = "Graph functional status could not be evaluated: $($_.Exception.Message)" }
    }
    return [pscustomobject]@{ status = "qualified"; message = "Graph get_indexing_status passed." }
}

function Get-HostServerFunctionalHealth {
    param([object]$Server, [switch]$IncludeUpstream)

    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    if ($id -eq "codechecker" -and -not $IncludeUpstream) {
        return [pscustomobject]@{ status = "not-probed"; message = "Upstream CodeChecker tools are not periodic MCP health probes. Verify the required tool in its dependent operation; identity/catalog qualification does not prove upstream readiness." }
    }
    if ($id -eq "docs" -and (Test-ModernHostServer -Server $Server)) {
        try {
            $direct = [string](Get-ObjectValue -Object $Server -Name "directUrl" -Default (Get-ObjectValue -Object $Server -Name "url" -Default ""))
            $ready = Invoke-RestMethod -Uri ($direct -replace '/mcp/?$', '/ready') -TimeoutSec 15
            $activity = ConvertFrom-DocsReadyState -Value $ready
            if ($activity.running) { return [pscustomobject]@{ status = "indexing"; message = "Docs native index phase: $($activity.phase); serving an older generation is not completed acceptance." } }
            $nativeDocs = [string](Get-ObjectValue -Object $Server -Name "channel" -Default "stable") -eq "stable" -and
                -not [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $Server -Name "manifestPath" -Default ""))
            Assert-BetaDocsFunctionalCall -Url $direct -NativeResponse:$nativeDocs -ExpectedGeneration ([string](Get-ObjectValue -Object $ready -Name "generation" -Default "")) -ExactEndpoint
            return [pscustomobject]@{ status = "qualified"; message = "Docs native index ready and safe MCP lookup passed." }
        } catch { return [pscustomobject]@{ status = "degraded"; message = "Docs functional qualification failed: $($_.Exception.Message)" } }
    }
    $toolName = Get-HostServerSafeHealthTool -ServerId $id -IncludeUpstream:$IncludeUpstream
    if (-not $toolName) {
        return [pscustomobject]@{ status = "not-probed"; message = "No server-specific safe health tool is configured." }
    }
    $url = [string](Get-ObjectValue -Object $Server -Name "url" -Default "")
    if (-not $url) {
        return [pscustomobject]@{ status = "degraded"; message = "Tracked MCP server '$id' has no URL for functional qualification." }
    }
    $connection = $null
    try {
        $connection = Open-HostMcpConnection -Url $url -TimeoutSec 10 -ExactEndpoint
        $arguments = Get-HostServerSafeHealthArguments -ServerId $id
        $result = Invoke-HostMcpTool -Connection $connection -Name $toolName -Arguments $arguments -TimeoutSec 15
        if ($id -eq "graph") {
            return (Get-GraphFunctionalHealth -Server $Server -StatusValue $result)
        }
        return [pscustomobject]@{ status = "qualified"; message = "MCP safe health tool '$toolName' passed." }
    } catch {
        return [pscustomobject]@{ status = "degraded"; message = "MCP safe health tool '$toolName' failed: $($_.Exception.Message)" }
    } finally {
        Close-HostMcpConnection -Connection $connection
    }
}

function Get-HostDirectEndpointProof {
    param([object]$Config, [object]$Server, [switch]$Refresh)
    $cacheVariable = Get-Variable -Name DirectEndpointProofCache -Scope Script -ErrorAction SilentlyContinue
    $cache = $(if ($null -ne $cacheVariable) { $cacheVariable.Value } else { $null })
    $key = "{0}|{1}|{2}|{3}" -f $Server.id, $Server.containerName, $Server.url, $Server.hostPort
    if ($null -ne $cache -and -not $Refresh -and $cache.ContainsKey($key)) {
        $cached = $cache[$key].proof
        if ($cached.status -ne "matched") { return $cached }
        try {
            $binding = @(Invoke-DockerCommandCapture -Arguments @("inspect", "-f", "{{.Id}} {{.State.Status}}", ([string]$Server.containerName)) -TimeoutSec 10 -Description "validate cached direct MCP identity") -join ""
            if ($binding.Trim() -eq "$($cached.container_id) running") { return $cached }
        } catch { }
        $cache.Remove($key)
    }
    try {
        $python = Ensure-PythonRuntime -Config $Config
        $probe = Join-Path $PSScriptRoot "../mcp-host/endpoint_identity.py"
        $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
        $arguments = @("-B", "-X", "utf8", $probe, "--qualify-url", "--container", ([string]$Server.containerName), "--url", ([string]$Server.url),
            "--host-port", ([string]$Server.hostPort), "--timeout", "5")
        $tool = Get-HostServerSafeHealthTool -ServerId $id
        if ($tool) {
            $arguments += @("--health-tool", $tool)
            $healthArguments = Get-HostServerSafeHealthArguments -ServerId $id
            if ($null -ne $healthArguments) {
                # Base64 avoids native Windows escaping of serialized Unicode JSON.
                $encoded = [Convert]::ToBase64String($script:Utf8NoBom.GetBytes(($healthArguments | ConvertTo-Json -Compress)))
                $arguments += @("--health-arguments-base64", $encoded)
            }
        }
        # Includes bounded internal/public protocol calls, two 30s safe calls,
        # session cleanup and Docker transport. Typical live proof took 4-15s.
        $result = Invoke-ProcessWithTimeout -FilePath $python -Arguments $arguments -TimeoutSec 180 -Description "read-only direct MCP identity $id"
        if ($result.exitCode -ne 0) { throw "Endpoint identity probe failed." }
        $proof = (($result.lines -join "`n") | ConvertFrom-Json)
    } catch {
        $proof = [pscustomobject]@{ status = "unverified"; reason = $_.Exception.GetType().Name; stage = "probe process" }
    }
    if ($null -ne $cache) { $cache[$key] = @{ serverId = [string]$Server.id; containerName = [string]$Server.containerName; proof = $proof } }
    return $proof
}

function Get-HostServerPublishStatus {
    param([object]$Server, [object]$Config)

    $proxyUrl = [string](Get-ObjectValue -Object $Server -Name "proxyUrl" -Default "")
    if ($proxyUrl -and [string](Get-ObjectValue -Object $Server -Name "endpointMode" -Default "") -ne "direct") {
        $proxyContainerName = [string](Get-ObjectValue -Object $Server -Name "proxyContainerName" -Default "")
        $proxyState = Get-HostContainerPublishState -ContainerName $proxyContainerName
        if ($proxyState -eq "missing" -or $proxyState -eq "unknown") {
            return $proxyState
        }
        if ($proxyState -ne "running") {
            return "stopped"
        }
        $proxyPort = [int](Get-ObjectValue -Object $Server -Name "proxyPort" -Default 0)
        $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
        $hostPort = [int](Get-ObjectValue -Object $Server -Name "hostPort" -Default 0)
        $expectedUpstreamUrl = $(if ($hostPort -gt 0) { (Get-HostProxyUpstreamUrl -Server $Server) } else { "" })
        $toolsContractStatus = [string](Get-ObjectValue -Object $Server -Name "toolsContractStatus" -Default "")
        if ($toolsContractStatus -eq "qualified" -and (Test-ToolsListProxyReady -Port $proxyPort -ExpectedServerId $id -ExpectedUpstreamUrl $expectedUpstreamUrl)) {
            return "running"
        }
        return "unreachable"
    }

    $containerName = [string](Get-ObjectValue -Object $Server -Name "containerName" -Default "")
    $containerState = Get-HostContainerPublishState -ContainerName $containerName
    if ($containerState -eq "missing" -or $containerState -eq "unknown") {
        return $containerState
    }
    if ($containerState -ne "running") {
        return "stopped"
    }

    $hostPort = [int](Get-ObjectValue -Object $Server -Name "hostPort" -Default 0)
    if (Test-HostTcpPortOpen -Port $hostPort) {
        if ([string](Get-ObjectValue -Object $Server -Name "endpointMode" -Default "") -eq "direct") {
            try {
                $proof = Get-HostDirectEndpointProof -Config $Config -Server $Server
                if ($proof.status -eq "mismatch") { return "unreachable" }
                if ($proof.status -ne "matched") { return "unknown" }
            } catch { return "unknown" }
        }
        return "running"
    }
    return "unreachable"
}

function Update-HostStateForPublish {
    param([object]$Config)

    $state = Read-HostState -Config $Config
    $stateHash = Convert-ToHash -Object $state
    $servers = @()
    $changed = $false

    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $serverHash = Update-ToolsListProxyPublishEndpoint -Server $server
        $id = [string](Get-ObjectValue -Object $serverHash -Name "id" -Default "")
        $expectedNames = Get-McpClientNames -ServerId $id
        $expectedAiRules1cName = [string](Get-ObjectValue -Object $expectedNames -Name "aiRules1c" -Default "")
        if ($expectedAiRules1cName) {
            $clientNames = Convert-ToHash -Object (Get-ObjectValue -Object $serverHash -Name "clientNames" -Default ([ordered]@{}))
            $currentAiRules1cName = [string](Get-ObjectValue -Object $clientNames -Name "aiRules1c" -Default "")
            if ($currentAiRules1cName -ne $expectedAiRules1cName) {
                $clientNames["aiRules1c"] = $expectedAiRules1cName
                $serverHash["clientNames"] = $clientNames
                $changed = $true
            }
        }

        $publishStatus = Get-HostServerPublishStatus -Server $serverHash -Config $Config
        $currentStatus = [string](Get-ObjectValue -Object $serverHash -Name "status" -Default "")
        if ($currentStatus -ne $publishStatus) {
            $serverHash["status"] = $publishStatus
            $changed = $true
        }
        $directProof = $null
        if ([string](Get-ObjectValue -Object $serverHash -Name "endpointMode" -Default "") -eq "direct" -and $publishStatus -in @("running", "unknown")) {
            $directProof = Get-HostDirectEndpointProof -Config $Config -Server $serverHash
        }
        if ($null -ne $directProof -and [string]$directProof.status -eq 'matched') {
            $qualifiedUrl = [string](Get-ObjectValue -Object $directProof -Name 'qualified_url' -Default '')
            if ($qualifiedUrl -and [string]$serverHash.url -cne $qualifiedUrl) {
                Set-NativeRuntimeEndpoint -Runtime $serverHash -Url $qualifiedUrl
                $changed = $true
            }
        }
        if ($null -ne $directProof -and $directProof.status -ne "matched") {
            $details = @("Direct MCP qualification is $($directProof.status)")
            foreach ($field in @("stage", "method", "reason", "timeoutSeconds")) {
                $value = Get-ObjectValue -Object $directProof -Name $field -Default ""
                if ([string]$value) { $details += "${field}=$value" }
            }
            $functionalHealth = [pscustomobject]@{ status = "degraded"; message = ($details -join "; ") }
        } elseif ($null -ne $directProof -and $null -ne (Get-ObjectValue -Object $directProof -Name "health_error" -Default $null)) {
            $healthError = Get-ObjectValue -Object $directProof -Name "health_error" -Default $null
            $functionalHealth = [pscustomobject]@{ status = "degraded"; message = "MCP identity matched; safe tool health failed; method=$($healthError.method); reason=$($healthError.reason); timeoutSeconds=$($healthError.timeoutSeconds)." }
        } else {
            $functionalHealth = $(if ($publishStatus -eq "running") { Get-HostServerFunctionalHealth -Server $serverHash } else { [pscustomobject]@{ status = "not-probed"; message = "Transport status is $publishStatus." } })
        }
        # Availability has one owner: the container-bound MCP protocol proof.
        # Functional diagnostics stay visible without reclassifying the server.
        $effectiveHealth = $publishStatus
        $currentHealth = [string](Get-ObjectValue -Object $serverHash -Name "health" -Default "")
        if ($currentHealth -ne $effectiveHealth) {
            $serverHash["health"] = $effectiveHealth
            $changed = $true
        }
        foreach ($field in @("functionalStatus", "functionalMessage")) {
            $expectedValue = $(if ($field -eq "functionalStatus") { [string]$functionalHealth.status } else { [string]$functionalHealth.message })
            if ([string](Get-ObjectValue -Object $serverHash -Name $field -Default "") -ne $expectedValue) {
                $serverHash[$field] = $expectedValue
                $changed = $true
            }
        }
        $servers += $serverHash
    }

    if ($changed) {
        $stateHash["servers"] = $servers
        Write-HostState -Config $Config -State $stateHash
        Write-Host "Host state refreshed for registry publish."
    }
}

function New-ServerRuntime {
    param(
        [object]$Config,
        [object]$Server,
        [int]$Index,
        [object]$ConfigState = $null,
        [int]$ConfigIndex = 0
    )
    $scope = Get-ServerScope -Server $Server
    $id = [string](Get-ObjectValue -Object $Server -Name "id" -Default "")
    $configId = $(if ($ConfigState) { $ConfigState.configId } else { "" })
    $hostId = [string](Get-ObjectValue -Object $Config -Name "hostId" -Default "vibecoding1c-mcp-host")
    $nameTemplate = [string](Get-ObjectValue -Object $Server -Name "mcpNameTemplate" -Default "itl-$id")
    $containerTemplate = [string](Get-ObjectValue -Object $Server -Name "containerNameTemplate" -Default $nameTemplate)
    $name = if ($scope -eq "global") { Expand-Template -Template $nameTemplate -ConfigId $hostId -ServerId $id } else { Expand-Template -Template $nameTemplate -ConfigId $configId -ServerId $id }
    $containerName = if ($scope -eq "global") { Expand-Template -Template $containerTemplate -ConfigId $hostId -ServerId $id } else { Expand-Template -Template $containerTemplate -ConfigId $configId -ServerId $id }
    $internalPort = [int](Get-ObjectValue -Object $Server -Name "internalPort" -Default 0)
    $hostPort = Get-HostPort -Config $Config -Scope $scope -Index $Index -ConfigIndex $ConfigIndex
    $baseUrl = ([string](Get-ObjectValue -Object $Config -Name "baseUrl" -Default "http://localhost")).TrimEnd("/")
    $imageTag = [string](Get-ObjectValue -Object $Config -Name "imageTag" -Default "latest")
    $image = ([string](Get-ObjectValue -Object $Server -Name "image" -Default "")).Replace("{imageTag}", $imageTag)
    $composeProjectTemplate = [string](Get-ObjectValue -Object $Server -Name "composeProjectTemplate" -Default $name)
    $embeddingSettings = $null
    if (Test-HostServerNeedsEmbedding -Server $Server) {
        $embeddingSettings = Get-HostEmbeddingSettings -Config $Config -Server $Server
    }
    $localValues = Get-HostLocalValues -Config $Config -ConfigState $ConfigState
    $tracked = Get-TrackedHostServerForIdentity -Config $Config -ServerId $id -Scope $scope -ConfigId $configId
    $endpointMode = [string](Get-ObjectValue -Object $tracked -Name "endpointMode" -Default "proxy")
    $reuseNative = $endpointMode -eq "direct"
    if ($id -in @("bookstack", "sppr", "document-management")) { $endpointMode = "direct" }
    $indexGeneration = [string](Get-ObjectValue -Object $Server -Name "indexGeneration" -Default "")
    if ($reuseNative) {
        $hostPort = [int]$tracked.hostPort
        if (-not $indexGeneration -and [string]$tracked.image -ceq $image) { $containerName = [string]$tracked.containerName }
    }
    return [pscustomobject]@{
        id = $id
        endpointMode = $endpointMode
        channel = [string](Get-ObjectValue -Object $Server -Name "channel" -Default "stable")
        manifestPath = [string](Get-ObjectValue -Object $Server -Name "manifestPath" -Default "")
        scope = $scope
        family = "vibecoding1c"
        provider = "remote"
        hostId = $hostId
        configId = $configId
        name = $name
        clientNames = (Get-McpClientNames -ServerId $id)
        containerName = $containerName
        proxyContainerName = $(if ($endpointMode -eq "direct") { "" } else { [string](Get-ObjectValue -Object $tracked -Name "proxyContainerName" -Default "") })
        proxyContractPath = $(if ($endpointMode -eq "direct") { "" } else { [string](Get-ObjectValue -Object $tracked -Name "proxyContractPath" -Default "") })
        composeProject = $(if ($reuseNative -and [string]$tracked.image -ceq $image) { [string](Get-ObjectValue -Object $tracked -Name "composeProject" -Default $containerName) } else { Expand-Template -Template $composeProjectTemplate -ConfigId $configId -ServerId $id })
        image = $image
        internalPort = $internalPort
        hostPort = $hostPort
        url = $(if ($reuseNative) { [string]$tracked.url } else { "$baseUrl`:$hostPort/mcp" })
        health = "unknown"
        platformVersion = $(if ($id -eq "docs") { [string]$localValues["HELP_PLATFORM_VERSION"] } else { "" })
        bspVersion = $(if ($id -eq "ssl") { [string]$localValues["BSP_VERSION"] } else { "" })
        configurationName = $(if ($ConfigState) { [string](Get-ObjectValue -Object $ConfigState -Name "configurationName" -Default "") } else { "" })
        configurationVersion = $(if ($ConfigState) { [string](Get-ObjectValue -Object $ConfigState -Name "configurationVersion" -Default "") } else { "" })
        embeddingMode = $(if ($null -ne $embeddingSettings) { [string]$embeddingSettings.mode } else { "" })
        embeddingModel = $(if ($null -ne $embeddingSettings) { [string]$embeddingSettings.model } else { "" })
        indexGeneration = $indexGeneration
        sourceCommit = $(if ($ConfigState) { $ConfigState.sourceCommit } else { "" })
        sourceFingerprint = $(if ($ConfigState) { $ConfigState.sourceFingerprint } else { "" })
        reportHash = $(if ($ConfigState) { $ConfigState.reportHash } else { "" })
        indexedAt = $(if ($ConfigState) { $ConfigState.indexedAt } else { "" })
    }
}

function Enable-BookStackDirectEndpoint {
    param([object]$Config)
    $lease = Enter-McpHostMaintenanceLock -Config $Config -Operation "bookstack-direct" -WaitSeconds 0
    if (-not $lease.acquired) {
        throw "Host maintenance is active. Wait for its completion, then repeat bookstack-direct; the current BookStack remains available."
    }
    try {
        $tracked = Get-TrackedHostServerForIdentity -Config $Config -ServerId "bookstack" -Scope "global"
        if ($null -eq $tracked) { throw "No tracked BookStack runtime. Run setup -ServerId bookstack first." }
        $native = Convert-ToHash -Object $tracked
        $containerName = [string](Get-ObjectValue -Object $tracked -Name "containerName" -Default "")
        $hostPort = [int](Get-ObjectValue -Object $tracked -Name "hostPort" -Default 0)
        if (-not $containerName -or $hostPort -le 0) { throw "Tracked BookStack has no direct container/port; repair its host state through setup -ServerId bookstack." }
        $proxyName = [string](Get-ObjectValue -Object $tracked -Name "proxyContainerName" -Default "$containerName-tools-list-proxy")
        if ($proxyName -eq $containerName) { throw "BookStack proxy and direct container identities must differ." }
        $baseUrl = ([string](Get-ObjectValue -Object $Config -Name "baseUrl" -Default "http://localhost")).TrimEnd("/")
        $url = [string](Get-ObjectValue -Object $tracked -Name "directUrl" -Default "$baseUrl`:$hostPort/mcp")
        Set-NativeRuntimeEndpoint -Runtime $native -Url $url
        if ($DryRun) {
            Write-Host "DRY-RUN: qualify and publish BookStack at $url, then remove $proxyName. The direct container and index are retained."
            return
        }
        if ((Get-HostServerPublishStatus -Server $native -Config $Config) -ne "running") {
            throw "BookStack direct MCP is not ready at $url. Restore its availability and repeat bookstack-direct; the proxy is retained."
        }
        $health = Get-HostServerFunctionalHealth -Server $native
        if ($health.status -ne "qualified") {
            throw "BookStack direct qualification failed: $($health.message). Restore its availability and repeat bookstack-direct; the proxy is retained."
        }
        # Retain the cleanup target until removal succeeds; direct mode ignores proxy routing.
        $native["proxyContainerName"] = $proxyName
        Update-HostStateServers -Config $Config -ServerStates @($native)
        try {
            Publish-Registry -Config $Config
        } catch {
            Update-HostStateServers -Config $Config -ServerStates @($tracked)
            throw "BookStack registry publication failed; prior host state and proxy are retained. Resolve publication and repeat bookstack-direct. $($_.Exception.Message)"
        }
        $proxyState = Get-HostContainerPublishState -ContainerName $proxyName
        if ($proxyState -eq "unknown") {
            throw "BookStack is published directly, but proxy inspection failed. Restore Docker access and repeat bookstack-direct to finish removal."
        }
        if ($proxyState -ne "missing") {
            try {
                Invoke-DockerCommandChecked -Arguments @("rm", "-f", $proxyName)
            } catch {
                throw "BookStack is published directly, but proxy removal failed. Restore Docker access and repeat bookstack-direct. $($_.Exception.Message)"
            }
        }
        Set-NativeRuntimeEndpoint -Runtime $native -Url $url
        Update-HostStateServers -Config $Config -ServerStates @($native)
        Write-Host "BookStack is published directly at $url; its tools-list proxy is removed."
    } finally {
        Exit-McpHostMaintenanceLock -Lease $lease
    }
}

function Invoke-BookStackReplacement {
    param([object]$Config)
    $lease = Enter-McpHostMaintenanceLock -Config $Config -Operation "bookstack-replace" -WaitSeconds 0
    if (-not $lease.acquired) {
        throw "Host maintenance is active. Wait for its completion, then repeat start -ServerId bookstack -RecreateBookStack; the current BookStack remains running."
    }
    try {
        Start-HostServers -Config $Config -TargetServerId "bookstack" -RecreateBookStack
    } finally {
        Exit-McpHostMaintenanceLock -Lease $lease
    }
}

function Start-HostServers {
    param(
        [object]$Config,
        [string]$TargetServerId = "",
        [string]$TargetConfigId = "",
        [switch]$RecreateBookStack
    )
    Ensure-HostPrerequisites -Config $Config
    Ensure-Distribution -Config $Config
    $manifest = Read-DistributionManifest -Config $Config
    $allGlobalIds = Get-EnabledServerIds -Config $Config -Scope "global"
    $allProjectIds = Get-EnabledServerIds -Config $Config -Scope "project"
    Assert-TargetServerRequest -Manifest $manifest -TargetServerId $TargetServerId -TargetConfigId $TargetConfigId -GlobalServerIds $allGlobalIds -ProjectServerIds $allProjectIds
    $globalIds = Select-TargetServerIds -Ids $allGlobalIds -TargetServerId $TargetServerId
    $projectIds = Select-TargetServerIds -Ids $allProjectIds -TargetServerId $TargetServerId
    Ensure-HostEmbeddingModel -Config $Config -Manifest $manifest -GlobalServerIds $globalIds -ProjectServerIds $projectIds
    $configStates = @()
    $serverStates = @()

    Write-HostPhase "Starting global MCP servers"
    Write-Host "Enabled global servers: $(if (@($globalIds).Count -gt 0) { @($globalIds) -join ', ' } else { '<none>' })"
    $globalIndex = 0
    $startedGlobal = 0
    foreach ($server in As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @())) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        $scope = Get-ServerScope -Server $server
        if ($scope -ne "global" -or $allGlobalIds -notcontains $id) { continue }
        $runtimeIndex = $globalIndex
        $globalIndex++
        if ($globalIds -notcontains $id) { continue }
        $selectedServer = Get-SelectedHostServerDefinition -Config $Config -StableServer $server
        $runtime = New-ServerRuntime -Config $Config -Server $selectedServer -Index $runtimeIndex
        Write-Host "Global server '$id': container=$($runtime.containerName) image=$($runtime.image) url=$($runtime.url)"
        if ($id -eq "bookstack" -and $TargetServerId -ne "bookstack") {
            Ensure-HostEmbeddingModel -Config $Config -Manifest $manifest -GlobalServerIds $globalIds -ProjectServerIds $projectIds -Server $selectedServer
        }
        Start-DockerServer -Config $Config -Server $selectedServer -Runtime $runtime -Recreate:($RecreateBookStack -and $id -eq "bookstack")
        Enable-ToolsListProxyForRuntime -Config $Config -Runtime $runtime
        $runtime.health = "running"
        $serverStates += $runtime
        $startedGlobal++
    }
    Write-Host "Global MCP servers started: $startedGlobal"

    $processConfigurations = ([string]::IsNullOrWhiteSpace($TargetServerId) -or @($projectIds).Count -gt 0)
    if ($processConfigurations) {
        Write-HostPhase "Refreshing configurations and starting project MCP servers"
        Write-Host "Enabled project servers: $(if (@($projectIds).Count -gt 0) { @($projectIds) -join ', ' } else { '<none>' })"
        $configIndex = 0
        foreach ($configuration in As-Array (Get-ObjectValue -Object $Config -Name "configurations" -Default @())) {
            $configurationId = [string](Get-ObjectValue -Object $configuration -Name "configId" -Default "")
            if ($TargetConfigId -and $configurationId -ne $TargetConfigId) {
                continue
            }
            Write-Host "Processing configuration '$configurationId'..."
            $configState = Refresh-Configuration -Config $Config -Configuration $configuration
            $configStates += $configState
            $projectIndex = 0
            $startedProject = 0
            foreach ($server in As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @())) {
                $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
                $scope = Get-ServerScope -Server $server
                if ($scope -ne "project" -or $allProjectIds -notcontains $id) { continue }
                $runtimeIndex = $projectIndex
                $projectIndex++
                if ($projectIds -notcontains $id) { continue }
                $selectedServer = Get-SelectedHostServerDefinition -Config $Config -StableServer $server -ConfigId $configurationId
                $runtime = New-ServerRuntime -Config $Config -Server $selectedServer -Index $runtimeIndex -ConfigState $configState -ConfigIndex $configIndex
                Write-Host "Project server '$id' for configId $($configState.configId): container=$($runtime.containerName) image=$($runtime.image) url=$($runtime.url)"
                if ([bool](Get-ObjectValue -Object $selectedServer -Name "compose" -Default $false)) {
                    Start-ComposeServer -Config $Config -Server $selectedServer -Runtime $runtime -ConfigState $configState
                } else {
                    Start-DockerServer -Config $Config -Server $selectedServer -Runtime $runtime -ConfigState $configState
                }
                Enable-ToolsListProxyForRuntime -Config $Config -Runtime $runtime
                $runtime.health = "running"
                $serverStates += $runtime
                $startedProject++
            }
            Write-Host "Configuration '$($configState.configId)' project MCP servers started: $startedProject"
            $configIndex++
        }
    } else {
        Write-Host "Skipping configuration refresh because targeted server '$TargetServerId' is global."
    }

    if ([string]::IsNullOrWhiteSpace($TargetServerId)) {
        $state = [ordered]@{
            schemaVersion = 1
            updatedAt = (Get-Date).ToString("o")
            configurations = $configStates
            servers = $serverStates
        }
        Write-HostState -Config $Config -State $state
    } else {
        if ($configStates.Count -gt 0) {
            Update-HostStateConfigurations -Config $Config -ConfigStates $configStates
        }
        if ($serverStates.Count -gt 0) {
            Update-HostStateServers -Config $Config -ServerStates $serverStates
        }
    }
}

function Invoke-GraphCpuEmbeddingModelMigration {
    param([object]$Config, [string]$TargetConfigId)
    if (-not (Get-McpStorageSettings $Config).enabled -or (Test-McpStorageLeaseHeld $Config)) {
        Invoke-GraphCpuEmbeddingModelMigrationCore -Config $Config -TargetConfigId $TargetConfigId
        return
    }
    $lease=Enter-McpHostMaintenanceLock -Config $Config -Operation 'graph-cpu-migrate-model' -WaitSeconds 0
    if (-not $lease.acquired) { throw 'Host maintenance is active; repeat graph-cpu-migrate-model after it completes.' }
    try { Invoke-GraphCpuEmbeddingModelMigrationCore -Config $Config -TargetConfigId $TargetConfigId }
    finally { Exit-McpHostMaintenanceLock $lease }
}

function Invoke-GraphCpuEmbeddingModelMigrationCore {
    param(
        [object]$Config,
        [string]$TargetConfigId
    )
    if ([string]::IsNullOrWhiteSpace($TargetConfigId)) {
        throw "graph-cpu-migrate-model requires an explicit -ConfigId."
    }
    $settings = Get-HostEmbeddingSettings -Config $Config
    if ($settings.mode -ne "cpu") {
        throw "graph-cpu-migrate-model is available only in standalone CPU embedding mode."
    }
    $expectedDimension = switch ([string]$settings.model) {
        "intfloat/multilingual-e5-small" { 384 }
        "intfloat/multilingual-e5-base" { 768 }
        "intfloat/multilingual-e5-large" { 1024 }
        default { throw "graph-cpu-migrate-model has no safe dimension contract for embedding model '$($settings.model)'." }
    }
    $state = Read-HostState -Config $Config
    $matches = @(As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @()) | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "id" -Default "") -eq "graph" -and
        [string](Get-ObjectValue -Object $_ -Name "configId" -Default "") -eq $TargetConfigId
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one tracked Graph server for configId '$TargetConfigId', found $($matches.Count)."
    }
    $containerName = [string](Get-ObjectValue -Object $matches[0] -Name "containerName" -Default "")
    if (-not $containerName -or (Get-HostContainerPublishState -ContainerName $containerName) -ne "running") {
        throw "Tracked Graph container for configId '$TargetConfigId' is not running: $containerName"
    }
    $targetModelId = "offline:$($settings.model)"
    $legacyModelIds = @("openai:text-embedding-ada-002", "openai:$($settings.model)")
    if ($DryRun) {
        Write-Host "Would validate $expectedDimension-dimensional Graph vectors and migrate configId '$TargetConfigId' to model id '$targetModelId' in container '$containerName'."
        return
    }

    if ((Get-McpStorageSettings $Config).enabled) {
        $helperImage=@(Invoke-DockerCommandCapture -Arguments @('inspect','--format','{{.Image}}',$containerName) -TimeoutSec 15 -Description 'bind migration capacity estimator')[0]
        Assert-McpStorageAdmission -Config $Config -PeakBytes (Get-McpStorageMountedPeak -ContainerName ($containerName+'-neo4j') -HelperImage $helperImage)
    }
    $migrationScript = @'
import json
import os
import sys
from neo4j import GraphDatabase

target_model_id = sys.argv[1]
expected_dimension = int(sys.argv[2])
allowed_model_ids = set(sys.argv[3].split("|")) | {target_model_id}
driver = GraphDatabase.driver(
    os.environ["NEO4J_URI"],
    auth=(os.environ["NEO4J_USERNAME"], os.environ["NEO4J_PASSWORD"]),
)
database = os.environ.get("NEO4J_DATABASE", "neo4j")
try:
    rows = driver.execute_query(
        "MATCH (n:SystemMeta) RETURN n.embedding_model_id AS model_id",
        database_=database,
    ).records
    if len(rows) != 1:
        raise RuntimeError(f"expected exactly one SystemMeta node, found {len(rows)}")
    current_model_id = rows[0]["model_id"]
    if current_model_id not in allowed_model_ids:
        raise RuntimeError(f"refusing unexpected stored embedding model id: {current_model_id!r}")

    vector_properties = (
        ("MetadataObject", "description_embedding"),
        ("Routine", "routine_embedding"),
        ("DescriptionChunk", "embedding"),
    )
    property_counts = {}
    populated_vectors = 0
    for label, prop in vector_properties:
        query = (
            f"MATCH (n:{label}) WHERE n.{prop} IS NOT NULL "
            f"RETURN collect(DISTINCT size(n.{prop})) AS dimensions, count(n) AS count"
        )
        record = driver.execute_query(query, database_=database).records[0]
        dimensions = sorted(int(value) for value in record["dimensions"])
        count = int(record["count"])
        if dimensions and dimensions != [expected_dimension]:
            raise RuntimeError(f"refusing {label}.{prop} dimensions {dimensions}; expected [{expected_dimension}]")
        property_counts[f"{label}.{prop}"] = count
        populated_vectors += count
    if populated_vectors == 0:
        raise RuntimeError("refusing model-id migration because the database contains no populated vectors")

    indexes = driver.execute_query(
        "SHOW INDEXES YIELD name, type, state, options "
        "WHERE type = 'VECTOR' RETURN name, state, options ORDER BY name",
        database_=database,
    ).records
    if not indexes:
        raise RuntimeError("refusing model-id migration because the database contains no vector indexes")
    index_names = []
    for record in indexes:
        name = str(record["name"])
        state = str(record["state"])
        dimension = int(record["options"]["indexConfig"]["vector.dimensions"])
        if state != "ONLINE" or dimension != expected_dimension:
            raise RuntimeError(
                f"refusing vector index {name!r}: state={state!r}, dimension={dimension}, expected={expected_dimension}"
            )
        index_names.append(name)

    if current_model_id != target_model_id:
        driver.execute_query(
            "MATCH (n:SystemMeta) SET n.embedding_model_id = $target_model_id",
            target_model_id=target_model_id,
            database_=database,
        )
    print(json.dumps({
        "status": "unchanged" if current_model_id == target_model_id else "migrated",
        "previousModelId": current_model_id,
        "modelId": target_model_id,
        "dimension": expected_dimension,
        "propertyCounts": property_counts,
        "vectorIndexes": index_names,
    }, separators=(",", ":")))
finally:
    driver.close()
'@
    $output = @(Invoke-DockerCommandCapture -Arguments @(
        "exec", $containerName, "python", "-c", $migrationScript,
        $targetModelId, [string]$expectedDimension, ($legacyModelIds -join "|")
    ) -TimeoutSec 120 -Description "migrate Graph CPU embedding model id for $TargetConfigId")
    $jsonLine = @($output | Where-Object { ([string]$_).TrimStart().StartsWith("{") } | Select-Object -Last 1)
    if ($jsonLine.Count -ne 1) {
        throw "Graph CPU embedding model migration for configId '$TargetConfigId' returned no JSON result."
    }
    $result = ([string]$jsonLine[0]) | ConvertFrom-Json
    Write-Host "Graph CPU embedding model $($result.status): configId=$TargetConfigId previous=$($result.previousModelId) current=$($result.modelId) dimension=$($result.dimension) vectors=$((@($result.propertyCounts.PSObject.Properties | ForEach-Object { [int]$_.Value }) | Measure-Object -Sum).Sum)"
}

function Invoke-HostReindex {
    param([object]$Config, [string]$TargetConfigId = '', [string]$TargetServerId = '')
    if (-not (Get-McpStorageSettings $Config).enabled -or (Test-McpStorageLeaseHeld $Config)) {
        Invoke-HostReindexCore -Config $Config -TargetConfigId $TargetConfigId -TargetServerId $TargetServerId
        return
    }
    $lease=Enter-McpHostMaintenanceLock -Config $Config -Operation 'reindex' -WaitSeconds 0
    if (-not $lease.acquired) { throw 'Host maintenance is active; repeat reindex after it completes. Serving runtimes remain unchanged.' }
    try { Invoke-HostReindexCore -Config $Config -TargetConfigId $TargetConfigId -TargetServerId $TargetServerId }
    finally { Exit-McpHostMaintenanceLock $lease }
}

function Invoke-HostReindexCore {
    param(
        [object]$Config,
        [string]$TargetConfigId = "",
        [string]$TargetServerId = ""
    )
    Ensure-HostPrerequisites -Config $Config
    Ensure-Distribution -Config $Config
    $manifest = Read-DistributionManifest -Config $Config
    $allGlobalIds = Get-EnabledServerIds -Config $Config -Scope "global"
    $allProjectIds = Get-EnabledServerIds -Config $Config -Scope "project"
    Assert-TargetServerRequest -Manifest $manifest -TargetServerId $TargetServerId -TargetConfigId $TargetConfigId -GlobalServerIds $allGlobalIds -ProjectServerIds $allProjectIds
    $globalIds = Select-TargetServerIds -Ids $allGlobalIds -TargetServerId $TargetServerId
    $projectIds = Select-TargetServerIds -Ids $allProjectIds -TargetServerId $TargetServerId
    Ensure-HostEmbeddingModel -Config $Config -Manifest $manifest -GlobalServerIds $globalIds -ProjectServerIds $projectIds

    $configStates = @()
    $serverStates = @()
    $reindexed = 0

    Write-HostPhase "Reindexing database-backed MCP servers"
    Write-Host "Enabled global servers: $(if (@($globalIds).Count -gt 0) { @($globalIds) -join ', ' } else { '<none>' })"
    Write-Host "Enabled project servers: $(if (@($projectIds).Count -gt 0) { @($projectIds) -join ', ' } else { '<none>' })"
    if ($TargetConfigId) {
        Write-Host "Target configId: $TargetConfigId"
    }
    if ($TargetServerId) {
        Write-Host "Target serverId: $TargetServerId"
    }

    $globalIndex = 0
    if (-not $TargetConfigId) {
        foreach ($server in As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @())) {
            $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
            $scope = Get-ServerScope -Server $server
            if ($scope -ne "global" -or $allGlobalIds -notcontains $id) { continue }
            $runtimeIndex = $globalIndex
            $globalIndex++
            if ($globalIds -notcontains $id) { continue }
            $selectedServer = Get-SelectedHostServerDefinition -Config $Config -StableServer $server
            if (Test-HostServerSupportsDatabaseReset -Server $selectedServer) {
                $runtime = New-ServerRuntime -Config $Config -Server $selectedServer -Index $runtimeIndex
                Write-Host "Reindexing global server '$id': container=$($runtime.containerName) image=$($runtime.image) url=$($runtime.url)"
                Start-DockerServer -Config $Config -Server $selectedServer -Runtime $runtime -Recreate -ForceResetDatabase
                $runtime.health = "running"
                $serverStates += $runtime
                $reindexed++
            }
        }
    } else {
        Write-Host "Skipping global embedding servers because a specific configId was requested."
    }

    $matched = $false
    $configIndex = 0
    $processConfigurations = ([string]::IsNullOrWhiteSpace($TargetServerId) -or @($projectIds).Count -gt 0)
    if ($processConfigurations) {
        foreach ($configuration in As-Array (Get-ObjectValue -Object $Config -Name "configurations" -Default @())) {
            $configurationId = [string](Get-ObjectValue -Object $configuration -Name "configId" -Default "")
            if ($TargetConfigId -and $configurationId -ne $TargetConfigId) {
                continue
            }
            $matched = $true
            Write-Host "Refreshing configuration before reindex: '$configurationId'"
            $configState = Refresh-Configuration -Config $Config -Configuration $configuration
            $configStates += $configState
            $projectIndex = 0
            foreach ($server in As-Array (Get-ObjectValue -Object $manifest -Name "servers" -Default @())) {
                $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
                $scope = Get-ServerScope -Server $server
                if ($scope -ne "project" -or $allProjectIds -notcontains $id) { continue }
                $runtimeIndex = $projectIndex
                $projectIndex++
                if ($projectIds -notcontains $id) { continue }
                $selectedServer = Get-SelectedHostServerDefinition -Config $Config -StableServer $server -ConfigId $configurationId
                if (Test-HostServerSupportsDatabaseReset -Server $selectedServer) {
                    $runtime = New-ServerRuntime -Config $Config -Server $selectedServer -Index $runtimeIndex -ConfigState $configState -ConfigIndex $configIndex
                    Write-Host "Reindexing project server '$id' for configId $($configState.configId): container=$($runtime.containerName) image=$($runtime.image) url=$($runtime.url)"
                    if ([bool](Get-ObjectValue -Object $selectedServer -Name "compose" -Default $false)) {
                        Start-ComposeServer -Config $Config -Server $selectedServer -Runtime $runtime -ConfigState $configState -Recreate -ForceResetDatabase
                    } else {
                        Start-DockerServer -Config $Config -Server $selectedServer -Runtime $runtime -ConfigState $configState -Recreate -ForceResetDatabase
                    }
                    $runtime.health = "running"
                    $serverStates += $runtime
                    $reindexed++
                }
            }
            $configIndex++
        }
    } else {
        Write-Host "Skipping configuration refresh because targeted server '$TargetServerId' is global."
    }

    if ($processConfigurations -and $TargetConfigId -and -not $matched) {
        throw "Configuration '$TargetConfigId' was not found in host config."
    }
    if ($configStates.Count -gt 0) {
        Update-HostStateConfigurations -Config $Config -ConfigStates $configStates
    }
    if ($serverStates.Count -gt 0) {
        Update-HostStateServers -Config $Config -ServerStates $serverStates
    }
    if ($reindexed -eq 0) {
        Write-Host "No enabled database-backed MCP servers were found to reindex."
    } else {
        Write-Host "Reindex command started for database-backed MCP servers: $reindexed"
        Write-Host "Run -Action publish after reindex if the remote registry should expose the new indexedAt/reportHash values."
    }
}

function Stop-HostServers {
    param(
        [object]$Config,
        [string]$TargetServerId = ""
    )
    $state = Read-HostState -Config $Config
    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        if ($TargetServerId -and $id -ne $TargetServerId) {
            continue
        }
        $composeProject = [string](Get-ObjectValue -Object $server -Name "composeProject" -Default "")
        $runtimePath = [string](Get-ObjectValue -Object $server -Name "runtimePath" -Default "")
        $containerName = [string](Get-ObjectValue -Object $server -Name "containerName" -Default "")
        $proxyContainerName = [string](Get-ObjectValue -Object $server -Name "proxyContainerName" -Default "")
        if ($proxyContainerName) {
            Write-Host "Stopping tools-list proxy container: $proxyContainerName"
            if (-not $DryRun) { [void](Invoke-DockerCommand -Arguments @("rm", "-f", $proxyContainerName) -Quiet -TimeoutSec 120) }
        }
        if ($composeProject -and $runtimePath -and (Test-Path -LiteralPath (Join-Path $runtimePath "docker-compose.yml") -PathType Leaf)) {
            Write-Host "Stopping compose project: $composeProject"
            if (-not $DryRun) {
                Invoke-DockerCommandChecked -Arguments @("compose", "-p", $composeProject, "-f", (Join-Path $runtimePath "docker-compose.yml"), "--env-file", (Join-Path $runtimePath ".env"), "down") -TimeoutSec 180 -Description "docker compose down $composeProject"
            }
        } elseif ($containerName) {
            Write-Host "Stopping container: $containerName"
            if (-not $DryRun) {
                Invoke-DockerCommandChecked -Arguments @("stop", $containerName) -TimeoutSec 120 -Description "docker stop $containerName"
            }
        }
    }
}

function Get-HostId {
    param([object]$Config)
    $hostId = [string](Get-ObjectValue -Object $Config -Name "hostId" -Default "")
    if ([string]::IsNullOrWhiteSpace($hostId)) {
        return "vibecoding1c-mcp-host"
    }
    return $hostId
}

function ConvertTo-RegistryConfigurations {
    param(
        [object]$State,
        [string]$HostId,
        [string]$PublishedAt
    )
    $configurations = @()
    foreach ($configuration in As-Array (Get-ObjectValue -Object $State -Name "configurations" -Default @())) {
        $configurations += [ordered]@{
            hostId = $HostId
            hostPublishedAt = $PublishedAt
            publishedAt = $PublishedAt
            configId = [string](Get-ObjectValue -Object $configuration -Name "configId" -Default "")
            title = [string](Get-ObjectValue -Object $configuration -Name "title" -Default "")
            configurationName = [string](Get-ObjectValue -Object $configuration -Name "configurationName" -Default "")
            configurationVersion = [string](Get-ObjectValue -Object $configuration -Name "configurationVersion" -Default "")
            source = [string](Get-ObjectValue -Object $configuration -Name "source" -Default "")
            sourceCommit = [string](Get-ObjectValue -Object $configuration -Name "sourceCommit" -Default "")
            sourceFingerprint = [string](Get-ObjectValue -Object $configuration -Name "sourceFingerprint" -Default "")
            sourceContentFingerprint = [string](Get-ObjectValue -Object $configuration -Name "sourceContentFingerprint" -Default "")
            reportHash = [string](Get-ObjectValue -Object $configuration -Name "reportHash" -Default "")
            indexedAt = [string](Get-ObjectValue -Object $configuration -Name "indexedAt" -Default "")
            dumpedAt = [string](Get-ObjectValue -Object $configuration -Name "dumpedAt" -Default "")
            reportGeneratedAt = [string](Get-ObjectValue -Object $configuration -Name "reportGeneratedAt" -Default "")
            nightlyIndexStatus = [string](Get-ObjectValue -Object $configuration -Name "nightlyIndexStatus" -Default "")
            nightlyIndexMessage = [string](Get-ObjectValue -Object $configuration -Name "nightlyIndexMessage" -Default "")
        }
    }
    return @($configurations)
}

function ConvertTo-RegistryServers {
    param(
        [object]$State,
        [string]$HostId,
        [string]$PublishedAt
    )
    $servers = @()
    foreach ($server in As-Array (Get-ObjectValue -Object $State -Name "servers" -Default @())) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        $clientNames = Get-ObjectValue -Object $server -Name "clientNames" -Default $null
        if ($null -eq $clientNames) {
            $clientNames = Get-McpClientNames -ServerId $id
        }
        $servers += [ordered]@{
            hostId = $HostId
            hostPublishedAt = $PublishedAt
            publishedAt = $PublishedAt
            id = $id
            scope = [string](Get-ObjectValue -Object $server -Name "scope" -Default "")
            family = "vibecoding1c"
            provider = "remote"
            configId = [string](Get-ObjectValue -Object $server -Name "configId" -Default "")
            name = [string](Get-ObjectValue -Object $server -Name "name" -Default "")
            clientNames = $clientNames
            url = [string](Get-ObjectValue -Object $server -Name "url" -Default "")
            directUrl = [string](Get-ObjectValue -Object $server -Name "directUrl" -Default "")
            proxyUrl = [string](Get-ObjectValue -Object $server -Name "proxyUrl" -Default "")
            toolsContractStatus = [string](Get-ObjectValue -Object $server -Name "toolsContractStatus" -Default "")
            status = [string](Get-ObjectValue -Object $server -Name "status" -Default "unknown")
            health = [string](Get-ObjectValue -Object $server -Name "health" -Default "unknown")
            functionalStatus = [string](Get-ObjectValue -Object $server -Name "functionalStatus" -Default "")
            functionalMessage = [string](Get-ObjectValue -Object $server -Name "functionalMessage" -Default "")
            image = [string](Get-ObjectValue -Object $server -Name "image" -Default "")
            platformVersion = [string](Get-ObjectValue -Object $server -Name "platformVersion" -Default "")
            bspVersion = [string](Get-ObjectValue -Object $server -Name "bspVersion" -Default "")
            configurationName = [string](Get-ObjectValue -Object $server -Name "configurationName" -Default "")
            configurationVersion = [string](Get-ObjectValue -Object $server -Name "configurationVersion" -Default "")
            embeddingMode = [string](Get-ObjectValue -Object $server -Name "embeddingMode" -Default "")
            embeddingModel = [string](Get-ObjectValue -Object $server -Name "embeddingModel" -Default "")
            sourceCommit = [string](Get-ObjectValue -Object $server -Name "sourceCommit" -Default "")
            sourceFingerprint = [string](Get-ObjectValue -Object $server -Name "sourceFingerprint" -Default "")
            sourceContentFingerprint = [string](Get-ObjectValue -Object $server -Name "sourceContentFingerprint" -Default "")
            reportHash = [string](Get-ObjectValue -Object $server -Name "reportHash" -Default "")
            indexedAt = [string](Get-ObjectValue -Object $server -Name "indexedAt" -Default "")
            indexInputFingerprint = [string](Get-ObjectValue -Object $server -Name "indexInputFingerprint" -Default "")
            sourceIdentity = [ordered]@{
                hostId = $HostId
                serverId = $id
                configId = [string](Get-ObjectValue -Object $server -Name 'configId' -Default '')
                nativeProjectId = $(if ($id -eq 'graph') { [string](Get-ObjectValue -Object $server -Name 'configId' -Default '') } else { $null })
                observedGeneration = $null
                observedAt = $null
                declaredSourceFingerprint = [string](Get-ObjectValue -Object $server -Name 'sourceFingerprint' -Default '')
                declaredConfigurationVersion = [string](Get-ObjectValue -Object $server -Name 'configurationVersion' -Default '')
                provenance = 'host-working-source; active index identity/version and client activation are separate observations'
            }
        }
    }
    return @($servers)
}

function New-CurrentHostRegistryEntry {
    param(
        [object]$Config,
        [object]$State,
        [string]$PublishedAt
    )
    $hostId = Get-HostId -Config $Config
    $servers = @(ConvertTo-RegistryServers -State $State -HostId $hostId -PublishedAt $PublishedAt)
    $views = Get-ObjectValue -Object (Get-ObjectValue -Object $Config -Name 'bookStackProductDocsServer' -Default @{}) -Name 'views' -Default @{}
    foreach ($server in $servers) {
        if ($server.id -ne 'bookstack' -or -not $server.url) { continue }
        $bindings = @()
        $viewIds = if ($views -is [System.Collections.IDictionary]) { @($views.Keys) } else { @($views.PSObject.Properties.Name) }
        foreach ($viewId in $viewIds) {
            if ($viewId -notmatch '^[a-z0-9][a-z0-9._-]*$') { throw 'Invalid BookStack view ID in host configuration' }
            $separator = if ($server.url.Contains('?')) { '&' } else { '?' }
            $bindings += [ordered]@{viewId=$viewId;url=($server.url+$separator+'view='+$viewId);selectors=(Get-ObjectValue -Object $views -Name $viewId);capability='product-docs-view-v1';readiness='unverified'}
        }
        $server['viewBindings']=$bindings
    }
    return [ordered]@{
        hostId = $hostId
        baseUrl = [string](Get-ObjectValue -Object $Config -Name "baseUrl" -Default "")
        publishedAt = $PublishedAt
        configurations = (ConvertTo-RegistryConfigurations -State $State -HostId $hostId -PublishedAt $PublishedAt)
        servers = $servers
    }
}

function Read-RegistryPayload {
    param([string]$RegistryPath)
    if (Test-Path -LiteralPath $RegistryPath -PathType Leaf) {
        return (Read-JsonFile -Path $RegistryPath)
    }
    return [pscustomobject]@{
        schemaVersion = 2
        publishedAt = ""
        hosts = @()
        configurations = @()
        servers = @()
    }
}

function Get-RegistryHostEntries {
    param([object]$Payload)
    $hosts = @(As-Array (Get-ObjectValue -Object $Payload -Name "hosts" -Default @()))
    if ($hosts.Count -gt 0) {
        return @($hosts)
    }

    $hostInfo = Get-ObjectValue -Object $Payload -Name "host" -Default $null
    $publishedAt = [string](Get-ObjectValue -Object $Payload -Name "publishedAt" -Default "")
    $hostId = [string](Get-ObjectValue -Object $hostInfo -Name "hostId" -Default "legacy-host")
    $baseUrl = [string](Get-ObjectValue -Object $hostInfo -Name "baseUrl" -Default "")
    $configurations = @(As-Array (Get-ObjectValue -Object $Payload -Name "configurations" -Default @()))
    $servers = @(As-Array (Get-ObjectValue -Object $Payload -Name "servers" -Default @()))
    if ($configurations.Count -eq 0 -and $servers.Count -eq 0 -and -not $baseUrl) {
        return @()
    }
    return @([pscustomobject]@{
        hostId = $hostId
        baseUrl = $baseUrl
        publishedAt = $publishedAt
        configurations = $configurations
        servers = $servers
    })
}

function Copy-RegistryChildWithHostMetadata {
    param(
        [object]$Child,
        [object]$HostEntry
    )
    $hash = Convert-ToHash -Object $Child
    $hostId = [string](Get-ObjectValue -Object $HostEntry -Name "hostId" -Default "")
    $publishedAt = [string](Get-ObjectValue -Object $HostEntry -Name "publishedAt" -Default "")
    $baseUrl = [string](Get-ObjectValue -Object $HostEntry -Name "baseUrl" -Default "")
    if (-not $hash.Contains("hostId") -or -not $hash["hostId"]) { $hash["hostId"] = $hostId }
    if (-not $hash.Contains("hostPublishedAt") -or -not $hash["hostPublishedAt"]) { $hash["hostPublishedAt"] = $publishedAt }
    if (-not $hash.Contains("publishedAt") -or -not $hash["publishedAt"]) { $hash["publishedAt"] = $publishedAt }
    if (-not $hash.Contains("hostBaseUrl") -or -not $hash["hostBaseUrl"]) { $hash["hostBaseUrl"] = $baseUrl }
    return [pscustomobject]$hash
}

function New-RegistryPayload {
    param(
        [object[]]$Hosts,
        [string]$PublishedAt
    )
    $normalizedHosts = @()
    $configurations = @()
    $servers = @()
    foreach ($hostEntry in @($Hosts)) {
        $hostHash = Convert-ToHash -Object $hostEntry
        if (-not $hostHash.Contains("configurations")) { $hostHash["configurations"] = @() }
        if (-not $hostHash.Contains("servers")) { $hostHash["servers"] = @() }
        $normalizedHosts += [pscustomobject]$hostHash
        foreach ($configuration in As-Array $hostHash["configurations"]) {
            $configurations += Copy-RegistryChildWithHostMetadata -Child $configuration -HostEntry $hostHash
        }
        foreach ($server in As-Array $hostHash["servers"]) {
            $servers += Copy-RegistryChildWithHostMetadata -Child $server -HostEntry $hostHash
        }
    }
    return [ordered]@{
        schemaVersion = 2
        publishedAt = $PublishedAt
        hosts = $normalizedHosts
        configurations = $configurations
        servers = $servers
    }
}

function Write-MergedRegistryPayload {
    param(
        [object]$Config,
        [string]$RegistryPath,
        [string]$PublishedAt,
        [switch]$SkipRuntimeRefresh
    )
    if (-not $SkipRuntimeRefresh) {
        Update-HostStateForPublish -Config $Config
    }
    $state = Read-HostState -Config $Config
    $hostId = Get-HostId -Config $Config
    $currentPayload = Read-RegistryPayload -RegistryPath $RegistryPath
    $hosts = @()
    foreach ($hostEntry in Get-RegistryHostEntries -Payload $currentPayload) {
        $entryHostId = [string](Get-ObjectValue -Object $hostEntry -Name "hostId" -Default "")
        if ($entryHostId -and $entryHostId -ne $hostId) {
            $hosts += $hostEntry
        }
    }
    $hosts += (New-CurrentHostRegistryEntry -Config $Config -State $state -PublishedAt $PublishedAt)
    Write-JsonFile -Path $RegistryPath -Value (New-RegistryPayload -Hosts $hosts -PublishedAt $PublishedAt)
}

function Test-RegistryCurrentHostMatchesState {
    param(
        [object]$Config,
        [string]$RegistryPath,
        [switch]$SkipRuntimeRefresh
    )

    if (-not $SkipRuntimeRefresh) {
        Update-HostStateForPublish -Config $Config
    }
    $state = Read-HostState -Config $Config
    $hostId = Get-HostId -Config $Config
    $currentPayload = Read-RegistryPayload -RegistryPath $RegistryPath
    $existingHost = @(Get-RegistryHostEntries -Payload $currentPayload | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "hostId" -Default "") -eq $hostId
    } | Select-Object -First 1)
    if ($existingHost.Count -eq 0) {
        return $false
    }
    $existingPublishedAt = [string](Get-ObjectValue -Object $existingHost[0] -Name "publishedAt" -Default "")
    if (-not $existingPublishedAt) {
        return $false
    }
    $candidate = New-CurrentHostRegistryEntry -Config $Config -State $state -PublishedAt $existingPublishedAt
    $existingJson = $existingHost[0] | ConvertTo-Json -Depth 30 -Compress
    $candidateJson = $candidate | ConvertTo-Json -Depth 30 -Compress
    return ($existingJson -ceq $candidateJson)
}

function Assert-RegistryPublicationWorktree {
    param([string]$Root)
    # Boolean Git predicate: no path-list parsing (in particular no newline split).
    foreach ($scope in @('working', 'cached')) {
        $arguments = @('-C', $Root, 'diff', '--quiet')
        if ($scope -eq 'cached') { $arguments += '--cached' }
        $arguments += @('--', '.', ':(exclude)registry.json')
        $result = Invoke-ProcessWithTimeout -FilePath 'git' -Arguments $arguments -TimeoutSec 30 -Description 'Check foreign registry changes'
        if ($result.exitCode -eq 1) {
            throw "REGISTRY_FOREIGN_CHANGES: preserve and commit or move your catalog/other tracked changes outside this publication, then repeat publish. No foreign files were staged or committed: $Root"
        }
        if ($result.exitCode -ne 0) { throw "REGISTRY_STATUS_UNVERIFIED: cannot check $Root; diagnose Git, then repeat publish. No publication attempted." }
    }
}

function Publish-Registry {
    param(
        [object]$Config,
        [switch]$SkipUnchangedHost,
        [switch]$SkipRuntimeRefresh
    )
    $registryRepo = [string](Get-ObjectValue -Object $Config -Name "registryRepo" -Default "http://gitlabserv01.itland.local/root/MCP-vibecoding1c-registry.git")
    $registryRoot = Get-RegistryRoot -Config $Config
    Ensure-GitCheckout -Repo $registryRepo -Path $registryRoot
    $registryPath = Join-Path $registryRoot "registry.json"
    $hostUnchanged = $SkipUnchangedHost -and (Test-RegistryCurrentHostMatchesState -Config $Config -RegistryPath $registryPath -SkipRuntimeRefresh:$SkipRuntimeRefresh)
    if ($hostUnchanged) {
        $pending = Invoke-ProcessWithTimeout -FilePath "git" -Arguments @("-C", $registryRoot, "rev-list", "--count", "@{upstream}..HEAD") -TimeoutSec 30 -Description "Check pending registry publication"
        $pendingCount = 0
        if ($pending.exitCode -ne 0 -or -not [int]::TryParse(($pending.lines -join "").Trim(), [ref]$pendingCount)) {
            throw "Could not determine pending registry commits in $registryRoot; publication is unverified."
        }
        if ($pendingCount -eq 0) {
            Write-Host "Registry already matches the qualified host state and upstream; publish skipped."
            return
        }
        Write-Host "Registry payload unchanged; retrying delivery of $pendingCount pending commit(s)."
    }
    $publishedAt = (Get-Date).ToString("o")
    for ($attempt = 0; $attempt -le 1; $attempt++) {
        Assert-RegistryPublicationWorktree -Root $registryRoot
        if (-not $hostUnchanged) {
            Write-MergedRegistryPayload -Config $Config -RegistryPath $registryPath -PublishedAt $publishedAt -SkipRuntimeRefresh:$SkipRuntimeRefresh
            Write-Host "Registry written: $registryPath"
        }
        if ($DryRun) {
            return
        }
        if (-not $hostUnchanged) {
            Invoke-Git -Root $registryRoot -Arguments @("add", "registry.json")
            $diff = Invoke-ProcessWithTimeout -FilePath 'git' -Arguments @('-C', $registryRoot, 'diff', '--cached', '--quiet', '--', 'registry.json') -TimeoutSec 30 -Description 'Check endpoint publication diff'
            if ($diff.exitCode -eq 1) {
                Invoke-Git -Root $registryRoot -Arguments @("commit", "--only", "-m", "publish vibecoding1c MCP registry", "--", "registry.json")
            } elseif ($diff.exitCode -ne 0) {
                throw 'REGISTRY_STATUS_UNVERIFIED: cannot check staged endpoint diff; repeat publish after Git diagnosis.'
            } else {
                Write-Host "Registry unchanged."
            }
        }
        try {
            Invoke-Git -Root $registryRoot -Arguments @("push")
            return
        } catch {
            if ($attempt -ge 1) {
                throw
            }
            Write-Host "Registry push failed; rebasing once and retrying publish."
            Invoke-Git -Root $registryRoot -Arguments @("pull", "--rebase")
            $hostUnchanged = $SkipUnchangedHost -and (Test-RegistryCurrentHostMatchesState -Config $Config -RegistryPath $registryPath -SkipRuntimeRefresh:$SkipRuntimeRefresh)
        }
    }
}

function Show-HostStatus {
    param(
        [object]$Config,
        [string]$TargetServerId = ""
    )
    $state = Read-HostState -Config $Config
    Write-Host "Host: $(Get-ObjectValue -Object $Config -Name 'hostId' -Default '<unknown>')"
    Write-Host "Base URL: $(Get-ObjectValue -Object $Config -Name 'baseUrl' -Default '<unknown>')"
    Write-Host "State root: $(Get-StateRoot -Config $Config)"
    Write-Host "Configurations: $(@(As-Array (Get-ObjectValue -Object $state -Name 'configurations' -Default @())).Count)"
    Write-Host "Servers:"
    $shown = 0
    foreach ($server in As-Array (Get-ObjectValue -Object $state -Name "servers" -Default @())) {
        $id = [string](Get-ObjectValue -Object $server -Name "id" -Default "")
        if ($TargetServerId -and $id -ne $TargetServerId) {
            continue
        }
        Write-Host "  $(Get-ObjectValue -Object $server -Name 'name' -Default '<unknown>') [$(Get-ObjectValue -Object $server -Name 'scope' -Default '')] $(Get-ObjectValue -Object $server -Name 'url' -Default '') health=$(Get-ObjectValue -Object $server -Name 'health' -Default 'unknown') functional=$(Get-ObjectValue -Object $server -Name 'functionalStatus' -Default 'not-probed') toolsContract=$(Get-ObjectValue -Object $server -Name 'toolsContractStatus' -Default 'direct') configId=$(Get-ObjectValue -Object $server -Name 'configId' -Default '') indexedAt=$(Get-ObjectValue -Object $server -Name 'indexedAt' -Default '')"
        $shown++
    }
    if ($TargetServerId -and $shown -eq 0) {
        Write-Host "  <no tracked state for serverId $TargetServerId>"
    }
}

. (Join-Path $PSScriptRoot "owner-repair.ps1")
. (Join-Path $PSScriptRoot "beta-cutover.ps1")
. (Join-Path $PSScriptRoot "sppr-host.ps1")
. (Join-Path $PSScriptRoot "document-management-host.ps1")
. (Join-Path $PSScriptRoot "storage-retention.ps1")
$config = Read-HostConfig
switch ($Action) {
    "storage-status" {
        $record=Get-McpStorageRecord $config
        @{settings=(Get-McpStorageSettings $config);record=$record;freeBytes=(Get-McpStorageFreeBytes $config);protectedLegacyCount=@(Get-McpStorageLegacySnapshots $config $record).Count}|ConvertTo-Json -Depth 12
    }
    "storage-plan" {
        $settings=Get-McpStorageSettings $config
        $record=Get-McpStorageRecord $config
        $legacy=@(Get-McpStorageLegacySnapshots $config $record)
        @{freeBytes=(Get-McpStorageFreeBytes $config);cache=@(Get-McpStorageCachePlan $settings);retirement=@(Get-McpStorageRetirementPlan $config $settings $record);containers=@(Get-McpStorageContainerRetirementPlan $config $settings $record);volumes=@(Get-McpStorageVolumeRetirementPlan $config $settings $record);images=@(Get-McpStorageImageRetirementPlan $config $settings $record);protectedLegacyCount=$legacy.Count;protectedLegacy=@($legacy|Select-Object -First 256)}|ConvertTo-Json -Depth 12
    }
    "storage-run" {
        if(Test-McpHostNightlyPriorityLockActive $config){throw 'Nightly indexing is active; repeat storage-run after it completes'}
        $lease=Enter-McpHostMaintenanceLock -Config $config -Operation 'storage-retention' -WaitSeconds 0
        if(-not $lease.acquired){throw 'Host maintenance is active; repeat storage-run after it completes'}
        try{Invoke-McpHostStorageMaintenance -Config $config -OnlineOnly:$StorageOnlineOnly -Force}finally{Exit-McpHostMaintenanceLock $lease}
    }
    "bookstack-direct" {
        if ($ConfigId -or ($ServerId -and $ServerId -ne "bookstack")) { throw "bookstack-direct accepts only global BookStack." }
        Enable-BookStackDirectEndpoint -Config $config
        Show-HostStatus -Config $config -TargetServerId "bookstack"
    }
    "stable-preflight" {
        if (-not $ReleaseManifest) { throw "stable-preflight requires -ReleaseManifest." }
        Invoke-BetaPreflight -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId -ReleaseManifest $ReleaseManifest -NativeEndpoint:$NativeEndpoint
    }
    "stable-cutover" {
        if (-not $ReleaseManifest) { throw "stable-cutover requires -ReleaseManifest." }
        Invoke-BetaCutover -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId -ReleaseManifest $ReleaseManifest -ForwardOnly:$ForwardOnly -NativeEndpoint:$NativeEndpoint -IndexReadyTimeoutSeconds $IndexReadyTimeoutSeconds
    }
    "beta-preflight" {
        Invoke-BetaPreflight -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId
    }
    "beta-cutover" {
        Invoke-BetaCutover -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId
    }
    "setup" {
        if ($ServerId -eq 'sppr') { Initialize-SpprRuntime -Config $config }
        Start-HostServers -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId
        Publish-Registry -Config $config
        Show-HostStatus -Config $config -TargetServerId $ServerId
    }
    "start" {
        if ($RecreateBookStack) { Invoke-BookStackReplacement -Config $config }
        else { Start-HostServers -Config $config -TargetServerId $ServerId -TargetConfigId $ConfigId }
        Show-HostStatus -Config $config -TargetServerId $ServerId
    }
    "stop" {
        Stop-HostServers -Config $config -TargetServerId $ServerId
    }
    "status" {
        Show-HostStatus -Config $config -TargetServerId $ServerId
    }
    "refresh-config" {
        Refresh-HostConfigurations -Config $config -TargetConfigId $ConfigId | Out-Null
    }
    "reindex" {
        Invoke-HostReindex -Config $config -TargetConfigId $ConfigId -TargetServerId $ServerId
    }
    "graph-cpu-migrate-model" {
        if ($ServerId -and $ServerId -ne "graph") {
            throw "graph-cpu-migrate-model accepts only -ServerId graph."
        }
        Invoke-GraphCpuEmbeddingModelMigration -Config $config -TargetConfigId $ConfigId
    }
    "publish" {
        Publish-Registry -Config $config
    }
    "proxy" {
        Enable-TrackedToolsListProxiesAndPublish -Config $config -TargetServerId $ServerId
        Show-HostStatus -Config $config -TargetServerId $ServerId
    }
    "reconcile" {
        $lease = Enter-McpHostMaintenanceLock -Config $config -Operation "reconcile" -WaitSeconds 0
        if (-not $lease.acquired) { throw "Host maintenance is active. Repeat reconcile after it completes; no runtime was changed." }
        try { Repair-TrackedMcpHostAndPublish -Config $config -TargetServerId $ServerId }
        finally { Exit-McpHostMaintenanceLock -Lease $lease }
        Show-HostStatus -Config $config -TargetServerId $ServerId
    }
    "watchdog-install" {
        Install-McpHostWatchdog -Config $config
    }
    "watchdog-status" {
        Show-McpHostWatchdogStatus -Config $config
    }
    "watchdog-run" {
        Invoke-McpHostWatchdogRun -Config $config
    }
    "watchdog-uninstall" {
        Uninstall-McpHostWatchdog -Config $config
    }
    "nightly-index-install" {
        Install-McpHostNightlyIndex -Config $config
    }
    "nightly-index-status" {
        Show-McpHostNightlyIndexStatus -Config $config
    }
    "nightly-index-run" {
        Invoke-McpHostNightlyIndexRun -Config $config
    }
    "nightly-index-uninstall" {
        Uninstall-McpHostNightlyIndex -Config $config
    }
    "dump-config" {
        Invoke-HostConfigDumpHelper -ResolvedConfigPath $ConfigPath -TargetConfigId $ConfigId
        Refresh-HostConfigurations -Config $config -TargetConfigId $ConfigId | Out-Null
    }
    "sppr-prepare" { Initialize-SpprRuntime -Config $config }
    "sppr-collector-install" { Install-SpprCollector -Config $config }
    "sppr-collector-uninstall" { Uninstall-SpprCollector -Config $config }
}
