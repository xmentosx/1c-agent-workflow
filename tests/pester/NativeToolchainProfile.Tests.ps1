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
}
