[CmdletBinding()]
param(
    [ValidateSet('windows-native-x64')]
    [string]$Profile = 'windows-native-x64',
    [string]$SdkZip = '',
    [string]$SdkLock = '',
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
$sdk = [ordered]@{ path=$sdkPath; sha256=''; lock=$sdkLockPath; lockMatched=$false; files=@() }
if (-not $sdkLockPath) { $prerequisites.Add('SDK lock file') }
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
