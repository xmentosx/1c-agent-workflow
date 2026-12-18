Describe 'Optional Windows native toolchain profile' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $ScriptPath = Join-Path $RepoRoot 'scripts/native-toolchain-profile.ps1'
        $FixtureLock = Join-Path $RepoRoot 'tests/fixtures/native-toolchain/sdk.lock.json'
    }

    It 'reports unavailable without installing tools or changing the project' {
        $root = Join-Path $TestDrive 'native profile'
        New-Item -ItemType Directory -Force $root | Out-Null
        $before = Get-Content -LiteralPath $FixtureLock -Raw -Encoding utf8
        $result = & pwsh -NoLogo -NoProfile -File $ScriptPath -SdkLock $FixtureLock -CMake (Join-Path $root 'missing-cmake.exe') -Cargo (Join-Path $root 'missing-cargo.exe') -MSVC (Join-Path $root 'missing-cl.exe') | ConvertFrom-Json
        $result.mode | Should -Be 'unavailable'
        $result.ready | Should -BeFalse
        @($result.prerequisites) | Should -Contain 'cmake.exe'
        @($result.prerequisites) | Should -Contain 'Native API SDK ZIP'
        (Get-Content -LiteralPath $FixtureLock -Raw -Encoding utf8) | Should -Be $before
        @(Get-ChildItem -LiteralPath $root -Force).Count | Should -Be 0
    }

    It 'reports each locked header mismatch without installing or extracting the SDK' {
        $root = Join-Path $TestDrive 'sdk'
        New-Item -ItemType Directory -Force (Join-Path $root 'include') | Out-Null
        $zipPath = Join-Path $root 'addin.zip'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::Open($zipPath, 'Create')
        try {
            foreach ($name in @('AddInDefBase.h','ComponentBase.h','IMemoryManager.h','com.h','types.h')) {
                $entry = $archive.CreateEntry("include/$name")
                $stream = $entry.Open()
                try { $bytes = [Text.Encoding]::UTF8.GetBytes("wrong-$name"); $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            }
        } finally { $archive.Dispose() }
        $result = & pwsh -NoLogo -NoProfile -File $ScriptPath -SdkLock $FixtureLock -SdkZip $zipPath -CMake (Join-Path $root 'missing-cmake.exe') -Cargo (Join-Path $root 'missing-cargo.exe') -MSVC (Join-Path $root 'missing-cl.exe') | ConvertFrom-Json
        $result.mode | Should -Be 'unavailable'
        @($result.prerequisites | Where-Object {$_ -like 'SDK header hash *'}).Count | Should -Be 5
        @($result.sdk.files).Count | Should -Be 5
        @(Get-ChildItem -LiteralPath $root -Force -Recurse -Directory | Where-Object Name -eq 'extracted').Count | Should -Be 0
    }

    It 'acquires a locked local asset only when explicitly requested' {
        $root = Join-Path $TestDrive 'acquire'
        New-Item -ItemType Directory -Force $root | Out-Null
        $source = Join-Path $root 'source.zip'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::Open($source, 'Create')
        try {
            $entry = $archive.CreateEntry('include/placeholder.h')
            $stream = $entry.Open()
            try { $bytes = [Text.Encoding]::UTF8.GetBytes('placeholder'); $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        } finally { $archive.Dispose() }
        $assetHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
        $lock = Join-Path $root 'sdk.lock.json'
        $fixture = Get-Content -LiteralPath $FixtureLock -Raw -Encoding utf8 | ConvertFrom-Json
        $fixture.asset = [pscustomobject]@{version='test';name='acquired.zip';uri=([Uri]$source).AbsoluteUri;sha256=$assetHash}
        $fixture | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $lock -Encoding utf8
        $cache = Join-Path $root 'cache'
        $result = & pwsh -NoLogo -NoProfile -File $ScriptPath -SdkLock $lock -SdkCache $cache -AcquireSdk -CMake (Join-Path $root 'missing-cmake.exe') -Cargo (Join-Path $root 'missing-cargo.exe') -MSVC (Join-Path $root 'missing-cl.exe') | ConvertFrom-Json
        $result.sdk.acquisition.status | Should -Be 'downloaded'
        $result.sdk.acquisition.route | Should -Be 'file'
        $result.sdk.path | Should -Be ([IO.Path]::GetFullPath((Join-Path $cache 'acquired.zip')))
        (Get-FileHash -LiteralPath $result.sdk.path -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $assetHash
        @(Get-ChildItem -LiteralPath $cache -Filter '*.partial' -Force).Count | Should -Be 0
    }
}
