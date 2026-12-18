[CmdletBinding()]
param(
    [ValidateSet('windows-native-x64')]
    [string]$Profile = 'windows-native-x64',
    [string]$SdkZip = '',
    [string]$SdkLock = '',
    [string]$SdkCache = '',
    [switch]$AcquireSdk,
    [switch]$AllowInsecureHttp,
    [ValidateRange(1, 300)][int]$DownloadTimeoutSeconds = 300,
    [string]$CMake = '',
    [string]$MSVC = '',
    [string]$Cargo = ''
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
function Resolve-Executable([string]$Explicit, [string[]]$Names) {
    if ($Explicit) {
        $path = [Environment]::ExpandEnvironmentVariables($Explicit)
        if (Test-Path -LiteralPath $path -PathType Leaf) { return [IO.Path]::GetFullPath($path) }
        return $null
    }
    foreach ($name in $Names) {
        $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) { return [IO.Path]::GetFullPath($command.Source) }
    }
    return $null
}
if (-not $SdkLock) { $SdkLock = Join-Path $PSScriptRoot '..\tests\fixtures\native-toolchain\sdk.lock.json' }
$sdkLockPath = if (Test-Path -LiteralPath $SdkLock -PathType Leaf) { [IO.Path]::GetFullPath($SdkLock) } else { '' }
$sdkPath = if ($SdkZip -and (Test-Path -LiteralPath $SdkZip -PathType Leaf)) { [IO.Path]::GetFullPath($SdkZip) } else { '' }
$cmakePath = Resolve-Executable $CMake @('cmake.exe')
$cargoPath = Resolve-Executable $Cargo @('cargo.exe')
$msvcPath = Resolve-Executable $MSVC @('cl.exe')
$prerequisites = [Collections.Generic.List[string]]::new()
if (-not $cmakePath) { $prerequisites.Add('cmake.exe') }
if (-not $cargoPath) { $prerequisites.Add('cargo.exe') }
if (-not $msvcPath) { $prerequisites.Add('MSVC cl.exe') }
$sdk = [ordered]@{ path=$sdkPath; sha256=''; lock=$sdkLockPath; lockMatched=$false; asset=$null; acquisition=$null; files=@() }
if (-not $sdkLockPath) { $prerequisites.Add('SDK lock file') }
if ($sdkLockPath) {
    $manifest = Get-Content -LiteralPath $sdkLockPath -Raw -Encoding utf8 | ConvertFrom-Json
    if ($manifest.PSObject.Properties.Name -contains 'asset') {
        $sdk.asset = [ordered]@{
            version = [string]$manifest.asset.version
            name = [string]$manifest.asset.name
            uri = [string]$manifest.asset.uri
            sha256 = ([string]$manifest.asset.sha256).ToLowerInvariant()
        }
    }
    if ($AcquireSdk -and -not $sdkPath -and $sdk.asset -and $sdk.asset.uri -and $sdk.asset.sha256) {
        if (-not $SdkCache) { $SdkCache = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'ITL\native-sdk' }
        $cachePath = Join-Path $SdkCache $sdk.asset.name
        $parsed = $null
        [void][Uri]::TryCreate($sdk.asset.uri, [UriKind]::Absolute, [ref]$parsed)
        $isHttp = $null -ne $parsed -and $parsed.Scheme -ceq 'http'
        if ($isHttp -and -not $AllowInsecureHttp) {
            $prerequisites.Add('Native API SDK ZIP (HTTP source requires -AllowInsecureHttp)')
        } else {
            $downloadRoot = Split-Path -Parent $cachePath
            New-Item -ItemType Directory -Force -Path $downloadRoot | Out-Null
            $partial = Join-Path $downloadRoot ('.' + (Split-Path -Leaf $cachePath) + '.' + [guid]::NewGuid().ToString('N') + '.partial')
            try {
                $existing = if (Test-Path -LiteralPath $cachePath -PathType Leaf) { (Get-FileHash -LiteralPath $cachePath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
                if ($existing -ceq $sdk.asset.sha256) {
                    $sdkPath = [IO.Path]::GetFullPath($cachePath)
                    $sdk.path = $sdkPath
                    $sdk.acquisition = [ordered]@{ status='reused'; source=$sdk.asset.uri; destination=$sdkPath; sha256=$existing }
                } else {
                    if ($parsed -and $parsed.Scheme -ceq 'file') {
                        Copy-Item -LiteralPath $parsed.LocalPath -Destination $partial -Force
                        $route = 'file'
                    } elseif ($isHttp -and $AllowInsecureHttp) {
                        Invoke-WebRequest -UseBasicParsing -Uri $sdk.asset.uri -OutFile $partial -TimeoutSec $DownloadTimeoutSeconds
                        $route = 'http-internal'
                    } elseif ($parsed -and $parsed.Scheme -ceq 'https') {
                        . (Join-Path $PSScriptRoot '..\.agents\skills\1c-workflow\scripts\lib\agent-1c.immutable-download.ps1')
                        $acquired = Invoke-ItlImmutableFileDownload -Uri $sdk.asset.uri -DestinationPath $cachePath -ExpectedSha256 $sdk.asset.sha256 -Label 'Native API SDK' -TimeoutSeconds $DownloadTimeoutSeconds
                        $sdkPath = [IO.Path]::GetFullPath($cachePath)
                        $sdk.path = $sdkPath
                        $sdk.acquisition = [ordered]@{ status=$(if($acquired.published){'downloaded'}else{'reused'}); source=$sdk.asset.uri; destination=$sdkPath; sha256=$acquired.sha256; route=$acquired.route; attempts=$acquired.attempts }
                    } else {
                        throw 'SDK asset URI must be file, https, or explicitly allowed internal http.'
                    }
                    if (-not $sdkPath) {
                        $actual = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash.ToLowerInvariant()
                        if ($actual -cne $sdk.asset.sha256) { throw "Native API SDK SHA256 mismatch. expected='$($sdk.asset.sha256)'; actual='$actual'." }
                        if (Test-Path -LiteralPath $cachePath -PathType Leaf) { [IO.File]::Replace($partial, $cachePath, $null) } else { [IO.File]::Move($partial, $cachePath) }
                        $sdkPath = [IO.Path]::GetFullPath($cachePath)
                        $sdk.path = $sdkPath
                        $sdk.acquisition = [ordered]@{ status='downloaded'; source=$sdk.asset.uri; destination=$sdkPath; sha256=$actual; route=$route }
                    }
                }
            } catch {
                $prerequisites.Add("Native API SDK download: $($_.Exception.Message)")
            } finally { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
        }
    }
}
if (-not $sdkPath) { $prerequisites.Add('Native API SDK ZIP') }
if ($sdkPath -and $sdkLockPath) {
    $manifest = Get-Content -LiteralPath $sdkLockPath -Raw -Encoding utf8 | ConvertFrom-Json
    $sdk.sha256 = (Get-FileHash -LiteralPath $sdkPath -Algorithm SHA256).Hash.ToLowerInvariant()
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($sdkPath)
    try {
        foreach ($file in @($manifest.files.PSObject.Properties)) {
            $entry = $archive.Entries | Where-Object FullName -ceq "$($manifest.directory)/$($file.Name)" | Select-Object -First 1
            if (-not $entry) { $prerequisites.Add("SDK header $($file.Name)"); continue }
            $stream = $entry.Open()
            try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant() } finally { $stream.Dispose() }
            $expected = ([string]$file.Value).ToLowerInvariant()
            $sdk.files += [ordered]@{name=$file.Name;expected=$expected;actual=$hash;matched=$hash -ceq $expected}
            if ($hash -cne $expected) { $prerequisites.Add("SDK header hash $($file.Name)") }
        }
    } finally { $archive.Dispose() }
    $sdk.lockMatched = @($prerequisites | Where-Object {$_ -like 'SDK *'}).Count -eq 0
}
[ordered]@{
    schemaVersion=1; profile=$Profile; mode=$(if($prerequisites.Count){'unavailable'}else{'ready'})
    ready=($prerequisites.Count -eq 0); prerequisites=@($prerequisites)
    tools=[ordered]@{cmake=$cmakePath;cargo=$cargoPath;msvc=$msvcPath}; sdk=$sdk
    observedAt=(Get-Date).ToString('o')
} | ConvertTo-Json -Depth 8
