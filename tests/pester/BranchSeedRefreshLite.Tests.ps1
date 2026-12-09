Describe "latest-only branch seed and two-level refresh" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = $context.HelperPath
    }

    It "keeps the authoritative seed fingerprint byte-exact through <Scenario> with autocrlf true" -ForEach @(
        @{ Scenario = 'first initialization'; Legacy = $false; FailDumpOnce = $false }
        @{ Scenario = 'legacy master sync'; Legacy = $true; FailDumpOnce = $false }
        @{ Scenario = 'failed master sync and same-command retry'; Legacy = $true; FailDumpOnce = $true }
    ) {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("ИТЛ seed CRLF с пробелом " + [guid]::NewGuid().ToString("N"))
        try {
            $exportRoot = Join-Path $tempRoot 'src\cf'
            $sourceRoot = Join-Path $tempRoot '.agent-1c\source база'
            New-Item -ItemType Directory -Force -Path $exportRoot, $sourceRoot | Out-Null
            $utf8 = [Text.UTF8Encoding]::new($false)
            $configurationBytes = $utf8.GetBytes("<Configuration>`r`n  <Comment>Исходная конфигурация</Comment>`r`n</Configuration>`r`n")
            $moduleBytes = $utf8.GetBytes("Процедура Проверка() Экспорт`r`nКонецПроцедуры`r`n")
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot '1Cv8.1CD'), [byte[]](1, 2, 3))
            [IO.File]::WriteAllBytes((Join-Path $exportRoot 'Configuration.xml'), $configurationBytes)
            [IO.File]::WriteAllBytes((Join-Path $exportRoot 'Модуль с пробелом.bsl'), $moduleBytes)
            [IO.File]::WriteAllText((Join-Path $exportRoot 'ConfigDumpInfo.xml'), '<ConfigDumpInfo/>', $utf8)
            [IO.File]::WriteAllText((Join-Path $tempRoot '.gitignore'), ".agent-1c/`n.dev.env`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $tempRoot '.gitattributes'), "*.md text eol=lf`n", $utf8)
            & git -C $tempRoot init --quiet -b master
            $LASTEXITCODE | Should -Be 0
            & git -C $tempRoot config user.name 'ITL seed fingerprint fixture'
            & git -C $tempRoot config user.email 'seed-tests@example.invalid'
            & git -C $tempRoot config core.autocrlf true
            if ($Legacy) {
                & git -C $tempRoot add --all
                & git -C $tempRoot commit --quiet -m 'legacy normalized configuration'
                $LASTEXITCODE | Should -Be 0
            }

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -AgentTarget kilocode -Action help *> $null
                $InitMode = 'configured'
                $Action = if ($Legacy) { 'sync-master' } else { 'init-project' }
                $RunStatusPath = ''
                $script:FixtureDumpAttempts = 0
                function Write-Section {}
                function Set-RunStage {}
                # This source/index fixture never launches 1C or exports long platform paths.
                function Assert-Agent1cInitialProjectRootPathBudget { return [pscustomobject]@{ valid=$true } }
                function Prepare-ConfiguredInitProjectSettings {}
                function Complete-InitProjectSettingsPreparation {}
                function Apply-BootstrapWorkflowPackageProvenance {}
                function Sync-WorkflowManagedDependencyLockEntries {}
                function Enter-ItlInitializationNativePhase {}
                function Initialize-SourceInfoBaseUnsafeActionProtection {}
                function Get-EnvValue { param($Name, $Default); if ($Name -eq 'VIBECODING1C_MCP_SETUP_DURING_INIT') { return $false }; return $Default }
                function Check-Tools {}
                function Remove-ItlOnDemandStaleInstances {}
                function Install-RoctupMcp {}
                function Install-VanessaMcpArtifacts {}
                function Install-ItlOnDemandMcp {}
                function Get-DevBranchInfoBaseRoot { return (Join-Path $tempRoot '.agent-1c\infobases') }
                function Ensure-GitRepository {}
                function Ensure-GitIgnore {}
                function Checkout-Master {}
                function Clear-DevBranchContext {}
                function Update-BaseFromRepository { return $false }
                function Get-SourceUsesRepository { return $false }
                function Get-SourceRepositoryUpdateMode { return 'external' }
                function Get-InfoBaseKind { return 'file' }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-MainWorktreePath { return $tempRoot }
                function Get-ExportPath { return 'src/cf' }
                function Get-ExtensionsPath { return 'src/cfe' }
                function Get-SourceConfigurationGenerationId { return ('a' * 40) }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{ schemaVersion=2; reader='fixture-empty'; signatures=@(); errorCount=0; failureEvidence='' }
                }
                function Invoke-Designer { throw 'Native Designer must not run in the source-byte regression' }
                function Dump-ConfigToFilesFromInfoBase {
                    $script:FixtureDumpAttempts++
                    if ($FailDumpOnce -and $script:FixtureDumpAttempts -eq 1) { throw 'fixture-native-dump-failed' }
                    [IO.File]::WriteAllBytes((Join-Path $exportRoot 'Configuration.xml'), $configurationBytes)
                    [IO.File]::WriteAllBytes((Join-Path $exportRoot 'Модуль с пробелом.bsl'), $moduleBytes)
                    return [pscustomobject]@{ exportPath='src/cf'; absoluteExportPath=$exportRoot }
                }
                function Install-AiRules1c { throw 'fixture-stop-after-authoritative-commit' }
                function Sync-KiloItlCommandSurface {}
                function Write-AndSetRunUserReport {}
                $firstFailure = ''
                $failedSeedStatus = ''
                $statusBeforeRetry = @()
                $attributesBefore = [IO.File]::ReadAllText((Join-Path $tempRoot '.gitattributes'))
                $attributesAfterFailure = ''
                if ($Legacy) {
                    if ($FailDumpOnce) {
                        try { Sync-Master -NoDelegate -SeedPolicy Rebuild 6>$null } catch { $firstFailure = $_.Exception.Message }
                        $failedSeedStatus = [string](Read-BranchSeedManifest).status
                        $statusBeforeRetry = @(Get-GitPathList -Arguments @('status', '--porcelain', '-z'))
                        $attributesAfterFailure = [IO.File]::ReadAllText((Join-Path $tempRoot '.gitattributes'))
                    }
                    Sync-Master -NoDelegate -SeedPolicy Rebuild 6>$null
                } else {
                    $stoppedAtOwnedBoundary = ''
                    try { Initialize-Project 6>$null } catch { $stoppedAtOwnedBoundary = $_.Exception.Message }
                    if ($stoppedAtOwnedBoundary -cne 'fixture-stop-after-authoritative-commit') { throw "Unexpected init failure: $stoppedAtOwnedBoundary" }
                }
                $seed = Read-BranchSeedManifest
                $current = Get-ConfigSourceFingerprint -ExportPath 'src/cf'
                $configurationBlob = (Get-GitOutput @('rev-parse', 'HEAD:src/cf/Configuration.xml')).Trim()
                $moduleBlob = (Get-GitOutput @('rev-parse', 'HEAD:src/cf/Модуль с пробелом.bsl')).Trim()
                $blobs = Get-GitBlobBytesBatch -Root $tempRoot -ObjectIds @($configurationBlob, $moduleBlob)
                [pscustomobject]@{
                    seed=$seed; current=$current
                    committedConfiguration=[Convert]::ToBase64String($blobs[$configurationBlob])
                    committedModule=[Convert]::ToBase64String($blobs[$moduleBlob])
                    worktreeConfiguration=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $exportRoot 'Configuration.xml')))
                    worktreeModule=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $exportRoot 'Модуль с пробелом.bsl')))
                    status=@(Get-GitPathList -Arguments @('status', '--porcelain', '-z', '--', 'src/cf', '.gitattributes'))
                    fullStatus=@(Get-GitPathList -Arguments @('status', '--porcelain', '-z'))
                    firstFailure=$firstFailure; failedSeedStatus=$failedSeedStatus; statusBeforeRetry=$statusBeforeRetry
                    attributesBefore=$attributesBefore; attributesAfterFailure=$attributesAfterFailure
                }
            }

            $result.seed.status | Should -Be 'ready'
            $result.seed.configurationFingerprint | Should -BeExactly $result.current.fingerprint
            $result.seed.configurationFileCount | Should -Be $result.current.fileCount
            $result.committedConfiguration | Should -BeExactly ([Convert]::ToBase64String($configurationBytes))
            $result.committedModule | Should -BeExactly ([Convert]::ToBase64String($moduleBytes))
            $result.worktreeConfiguration | Should -BeExactly $result.committedConfiguration
            $result.worktreeModule | Should -BeExactly $result.committedModule
            $result.status.Count | Should -Be 0
            if ($Legacy) { $result.fullStatus.Count | Should -Be 0 }
            else {
                # Init is deliberately stopped before its later workflow commit owns .gitignore.
                $result.fullStatus | Should -Be @('?? .gitignore')
            }
            if ($FailDumpOnce) {
                $result.firstFailure | Should -BeExactly 'fixture-native-dump-failed'
                $result.failedSeedStatus | Should -Be 'failed'
                $result.statusBeforeRetry.Count | Should -Be 0
                $result.attributesAfterFailure | Should -BeExactly $result.attributesBefore
            }
        } finally {
            $resolvedFixtureRoot = [IO.Path]::GetFullPath($tempRoot)
            $resolvedTempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
            if (-not $resolvedFixtureRoot.StartsWith($resolvedTempRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or
                [IO.Path]::GetFileName($resolvedFixtureRoot) -notmatch '^ИТЛ seed CRLF с пробелом [a-f0-9]{32}$') {
                throw "Seed byte fixture cleanup target is outside its owned temporary root: $resolvedFixtureRoot"
            }
            if (Test-Path -LiteralPath $resolvedFixtureRoot) { Remove-Item -LiteralPath $resolvedFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It "keeps one latest file seed with DoNotCopy marker and transfers signatures without raw 1Cv8Log" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-latest-" + [guid]::NewGuid().ToString("N"))
        try {
            $sourceRoot = Join-Path $tempRoot "source база"
            $seedRoot = Join-Path $tempRoot "общий seed"
            New-Item -ItemType Directory -Force -Path (Join-Path $sourceRoot "1Cv8Log") | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](1, 2, 3))
            Set-Content -LiteralPath (Join-Path $sourceRoot "DoNotCopy.txt") -Encoding ASCII -Value "source-marker-one"
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8Log\1Cv8.lgf"), [byte[]](9, 9))

            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:ProjectRoot = $tempRoot
                function Get-BranchSeedRoot { return $seedRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-SourceUsesRepository { return $false }
                function Get-MainWorktreePath { return $RepoRoot }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{
                        schemaVersion = 2; createdAt = (Get-Date).ToString("o"); reason = "source-seed"
                        reader = "direct-stream"; logDirectory = (Join-Path $sourceRoot "1Cv8Log")
                        errorCount = 2; signatureCount = 2; signatures = @("ошибка один", "error two")
                        durationMs = 5
                        cache = [ordered]@{ status = "hit"; path = (Join-Path $tempRoot "cache.json"); sourceKey = "cache-key"; segmentCount = 1 }
                        failureEvidence = ""
                    }
                }
                function Dump-ConfigToFilesFromInfoBase {
                    param([string]$InfoBasePath, [string]$InfoBaseKind)
                    New-Item -ItemType Directory -Force -Path (Join-Path $InfoBasePath "1Cv8Log") | Out-Null
                    [IO.File]::WriteAllBytes((Join-Path $InfoBasePath "1Cv8Log\1Cv8.lgf"), [byte[]](7, 7))
                    return [pscustomobject]@{ exportPath = "src/cf" }
                }
                function Get-ConfigSourceFingerprint {
                    return [pscustomobject]@{ fingerprint = "fingerprint"; fileCount = 7 }
                }

                $first = New-BranchSeed -ConfigurationFingerprint "" -ConfigurationFileCount 0 -DumpConfigurationFromSeed
                [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](4, 5, 6, 7))
                Set-Content -LiteralPath (Join-Path $sourceRoot "DoNotCopy.txt") -Encoding ASCII -Value "source-marker-two"
                $second = New-BranchSeed -ConfigurationFingerprint "" -ConfigurationFileCount 0 -DumpConfigurationFromSeed
                $confirmed = Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "fingerprint" -SourceGenerationId ("b" * 40)
                $branchInfoBasePath = Join-Path $tempRoot "branch base"
                Restore-DevBranchFromSeed -DevBranchName "feature" -DevBranchInfoBasePath $branchInfoBasePath | Out-Null
                [pscustomobject]@{
                    firstSyncId = [string]$first.syncId
                    secondSyncId = [string]$second.syncId
                    confirmedSyncId = [string]$confirmed.syncId
                    confirmedGenerationId = [string]$confirmed.sourceGenerationId
                    manifest = $second
                    artifacts = @(Get-ChildItem -LiteralPath $seedRoot -Recurse -File -Filter "1Cv8.1CD")
                    rawLogs = @(Get-ChildItem -LiteralPath $seedRoot -Recurse -Directory -Filter "1Cv8Log")
                    baseline = Read-Utf8Text -Path ([string]$second.baselinePath) | ConvertFrom-Json
                    artifactBytes = [IO.File]::ReadAllBytes([string]$second.artifactPath)
                    seedMarker = Get-Content -LiteralPath (Join-Path (Split-Path -Parent ([string]$second.artifactPath)) "DoNotCopy.txt") -Raw
                    branchMarker = Get-Content -LiteralPath (Join-Path $branchInfoBasePath "DoNotCopy.txt") -Raw
                }
            }

            $result.firstSyncId | Should -Not -Be $result.secondSyncId
            $result.confirmedSyncId | Should -Be $result.secondSyncId
            $result.confirmedGenerationId | Should -Be ("b" * 40)
            $result.manifest.status | Should -Be "ready"
            $result.manifest.configurationFingerprint | Should -Be "fingerprint"
            @($result.artifacts).Count | Should -Be 1
            @($result.rawLogs).Count | Should -Be 0
            $result.seedMarker.Trim() | Should -Be "source-marker-two"
            $result.branchMarker.Trim() | Should -Be "source-marker-two"
            @($result.baseline.signatures) | Should -Be @("ошибка один", "error two")
            @($result.artifactBytes) | Should -Be @([byte]4, [byte]5, [byte]6, [byte]7)
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "locally unbinds a copied repository-backed file seed before its validation dump" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-repository-unbind-" + [guid]::NewGuid().ToString("N"))
        try {
            $sourceRoot = Join-Path $tempRoot "source база"
            $seedRoot = Join-Path $tempRoot "общий seed"
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](1, 2, 3))

            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:unbindCalls = @()
                $script:unbindObservedBeforeDump = $false
                $script:ProjectRoot = $tempRoot
                function Get-BranchSeedRoot { return $seedRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-SourceUsesRepository { return $true }
                function Get-MainWorktreePath { return $RepoRoot }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{
                        schemaVersion = 2; createdAt = (Get-Date).ToString("o"); reason = "source-seed"
                        reader = "direct-stream"; logDirectory = ""; errorCount = 0; signatureCount = 0
                        signatures = @(); durationMs = 0
                        cache = [ordered]@{ status = "empty"; path = ""; sourceKey = ""; segmentCount = 0 }
                        failureEvidence = ""
                    }
                }
                function Invoke-Designer {
                    param(
                        [string]$InfoBasePath,
                        [string]$InfoBaseKind,
                        [string[]]$DesignerArgs
                    )
                    $script:unbindCalls += [pscustomobject]@{
                        infoBasePath = $InfoBasePath
                        infoBaseKind = $InfoBaseKind
                        designerArgs = @($DesignerArgs)
                    }
                }
                function Dump-ConfigToFilesFromInfoBase {
                    param([string]$InfoBasePath, [string]$InfoBaseKind)
                    $script:unbindObservedBeforeDump = $script:unbindCalls.Count -eq 1
                    return [pscustomobject]@{ exportPath = "src/cf" }
                }
                function Get-ConfigSourceFingerprint {
                    return [pscustomobject]@{ fingerprint = "detached"; fileCount = 1 }
                }

                $manifest = New-BranchSeed -ConfigurationFingerprint "" -ConfigurationFileCount 0 -DumpConfigurationFromSeed
                [pscustomobject]@{
                    manifest = $manifest
                    unbindCalls = @($script:unbindCalls)
                    unbindObservedBeforeDump = $script:unbindObservedBeforeDump
                    artifactExists = Test-Path -LiteralPath ([string]$manifest.artifactPath) -PathType Leaf
                }
            }

            $result.manifest.status | Should -Be "ready"
            $result.manifest.configurationFingerprint | Should -Be "detached"
            $result.unbindCalls.Count | Should -Be 1
            $result.unbindCalls[0].infoBasePath | Should -Be (Split-Path -Parent ([string]$result.manifest.artifactPath))
            $result.unbindCalls[0].infoBaseKind | Should -Be "file"
            @($result.unbindCalls[0].designerArgs) | Should -Be @("/ConfigurationRepositoryUnbindCfg", "-force")
            $result.unbindObservedBeforeDump | Should -BeTrue
            $result.artifactExists | Should -BeTrue
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "fails closed after replacement failure and requires explicit rebuild recovery" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-failed-" + [guid]::NewGuid().ToString("N"))
        try {
            $sourceRoot = Join-Path $tempRoot "source"
            $seedRoot = Join-Path $tempRoot "seed"
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](1))

            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:ProjectRoot = $tempRoot
                function Get-BranchSeedRoot { return $seedRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-SourceUsesRepository { return $false }
                function Get-MainWorktreePath { return $RepoRoot }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{
                        schemaVersion = 2; createdAt = (Get-Date).ToString("o"); reason = "source-seed"
                        reader = "direct-stream"; logDirectory = ""; errorCount = 0; signatureCount = 0
                        signatures = @(); durationMs = 0
                        cache = [ordered]@{ status = "empty"; path = ""; sourceKey = ""; segmentCount = 0 }
                        failureEvidence = ""
                    }
                }
                function Dump-ConfigToFilesFromInfoBase { throw "mock seed dump failure" }
                $failure = ""
                try { New-BranchSeed -ConfigurationFingerprint "x" -DumpConfigurationFromSeed | Out-Null } catch { $failure = $_.Exception.Message }
                $manifestAfterFailure = Read-BranchSeedManifest
                $ensureFailure = ""
                try { Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "x" | Out-Null } catch { $ensureFailure = $_.Exception.Message }
                $restoreFailure = ""
                try { Restore-DevBranchFromSeed -DevBranchName "one" -DevBranchInfoBasePath (Join-Path $tempRoot "branch") | Out-Null } catch { $restoreFailure = $_.Exception.Message }

                function Dump-ConfigToFilesFromInfoBase { return [pscustomobject]@{ exportPath = "src/cf" } }
                function Get-ConfigSourceFingerprint { return [pscustomobject]@{ fingerprint = "x"; fileCount = 1 } }
                $recovered = Ensure-BranchSeed -Policy Rebuild -ConfigurationFingerprint "x"
                [pscustomobject]@{
                    failure = $failure
                    failedStatus = [string]$manifestAfterFailure.status
                    ensureFailure = $ensureFailure
                    restoreFailure = $restoreFailure
                    rebuildMarkerExistsAfterFailure = Test-Path -LiteralPath (Get-BranchSeedPaths).rebuildMarkerPath
                    recoveredStatus = [string]$recovered.status
                }
            }

            $result.failure | Should -Match "mock seed dump failure"
            $result.failedStatus | Should -Be "failed"
            $result.ensureFailure | Should -Match "BRANCH_SEED_FAILED"
            $result.restoreFailure | Should -Match "BRANCH_SEED_FAILED"
            $result.rebuildMarkerExistsAfterFailure | Should -BeFalse
            $result.recoveredStatus | Should -Be "ready"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "reuses only compatible seed for EnsureCompatible and rebuilds for Rebuild" {
        & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:seedBuilds = 0
            function Read-BranchSeedManifest {
                return [pscustomobject]@{ status = "ready"; configurationFingerprint = "same"; artifactPath = "seed" }
            }
            function Test-BranchSeedArtifactReady { return $true }
            function New-BranchSeed {
                $script:seedBuilds++
                return [pscustomobject]@{ status = "ready"; configurationFingerprint = "new" }
            }

            Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "same" | Out-Null
            $script:seedBuilds | Should -Be 0
            Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "changed" | Out-Null
            $script:seedBuilds | Should -Be 1
            Ensure-BranchSeed -Policy Rebuild -ConfigurationFingerprint "changed" | Out-Null
            $script:seedBuilds | Should -Be 2
        }
    }

    It "validates a rebuilt file seed even when a source fingerprint was supplied" {
        & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            function Read-BranchSeedManifest { return $null }
            function Test-BranchSeedArtifactReady { return $false }
            function Get-InfoBaseKind { return "file" }
            function New-BranchSeed {
                param([string]$ConfigurationFingerprint, [int]$ConfigurationFileCount, [switch]$DumpConfigurationFromSeed)
                return [pscustomobject]@{
                    fingerprint = $ConfigurationFingerprint
                    fileCount = $ConfigurationFileCount
                    dumpedFromSeed = [bool]$DumpConfigurationFromSeed
                }
            }

            $refreshSeed = Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "source-fingerprint" -ConfigurationFileCount 17
            $explicitSeed = Ensure-BranchSeed -Policy Rebuild -ConfigurationFingerprint "" -ConfigurationFileCount 0

            $refreshSeed.fingerprint | Should -Be "source-fingerprint"
            $refreshSeed.fileCount | Should -Be 17
            $refreshSeed.dumpedFromSeed | Should -BeTrue
            $explicitSeed.dumpedFromSeed | Should -BeTrue

            $lifecycleText = Read-Utf8Text -Path (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1")
            $syncBody = [regex]::Match($lifecycleText, '(?s)function Sync-Master\s*\{.*?(?=\r?\nfunction )').Value
            $syncBody | Should -Not -Match 'TrustProvidedConfigurationFingerprint'
        }
    }

    It "rejects a copied seed whose configuration differs from the source export" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-mismatch-" + [guid]::NewGuid().ToString("N"))
        try {
            $sourceRoot = Join-Path $tempRoot "исходная база"
            $seedRoot = Join-Path $tempRoot "общий seed"
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](1, 2, 3))
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:ProjectRoot = $tempRoot
                function Get-BranchSeedRoot { return $seedRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-SourceUsesRepository { return $false }
                function Get-MainWorktreePath { return $RepoRoot }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{ signatures = @(); errorCount = 0; reader = "fixture"; failureEvidence = "" }
                }
                function Dump-ConfigToFilesFromInfoBase { return [pscustomobject]@{ exportPath = "src/cf" } }
                function Get-ConfigSourceFingerprint { return [pscustomobject]@{ fingerprint = "different"; fileCount = 1 } }
                $failure = ""
                try { New-BranchSeed -ConfigurationFingerprint "expected" -DumpConfigurationFromSeed | Out-Null }
                catch { $failure = $_.Exception.Message }
                [pscustomobject]@{
                    failure = $failure
                    manifest = Read-BranchSeedManifest
                    artifactExists = Test-Path -LiteralPath (Get-BranchSeedPaths).artifactPath
                }
            }
            $result.failure | Should -Match "BRANCH_SEED_CONFIGURATION_MISMATCH"
            $result.manifest.status | Should -Be "failed"
            $result.artifactExists | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "retries a full seed export when the incremental cursor is incompatible" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-fallback-" + [guid]::NewGuid().ToString("N"))
        try {
            $sourceRoot = Join-Path $tempRoot "исходная база"
            $seedRoot = Join-Path $tempRoot "общий seed"
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $sourceRoot "1Cv8.1CD"), [byte[]](1, 2, 3))
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:dumpModes = [System.Collections.Generic.List[string]]::new()
                $script:ProjectRoot = $tempRoot
                function Get-BranchSeedRoot { return $seedRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return $sourceRoot }
                function Get-SourceUsesRepository { return $false }
                function Get-MainWorktreePath { return $RepoRoot }
                function Get-SourceEventLogSeedBaseline {
                    return [ordered]@{ signatures = @(); errorCount = 0; reader = "fixture"; failureEvidence = "" }
                }
                function Dump-ConfigToFilesFromInfoBase {
                    param([string]$InfoBasePath, [string]$InfoBaseKind, [switch]$IncrementalFromCurrentExport)
                    if ($IncrementalFromCurrentExport) {
                        $script:dumpModes.Add("incremental") | Out-Null
                        throw "ConfigDumpInfo format mismatch"
                    }
                    $script:dumpModes.Add("full") | Out-Null
                    return [pscustomobject]@{ exportPath = "src/cf" }
                }
                function Get-ConfigSourceFingerprint { return [pscustomobject]@{ fingerprint = "new"; fileCount = 2 } }
                $manifest = New-BranchSeed -ConfigurationFingerprint "" -DumpConfigurationFromSeed -IncrementalFromCurrentExport 3>$null
                [pscustomobject]@{ modes=@($script:dumpModes); manifest=$manifest }
            }
            $result.modes | Should -Be @("incremental", "full")
            $result.manifest.status | Should -Be "ready"
            $result.manifest.configurationFingerprint | Should -Be "new"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "repairs <Damage> during refresh master sync before committing the dump" -ForEach @(
        @{ Damage = 'missing object'; ExpectedDiagnostic = 'CommonModules/КонвертацияВ.xml'; FailFullDump = $false }
        @{ Damage = 'wrong case'; ExpectedDiagnostic = 'CommonModules/КонвертацияВ.xml'; FailFullDump = $false }
        @{ Damage = 'missing module'; ExpectedDiagnostic = 'CommonModules/КонвертацияВ/Ext/Module.bsl'; FailFullDump = $false }
        @{ Damage = 'orphan template'; ExpectedDiagnostic = 'DESIGNER_UNREGISTERED_TEMPLATE_FILE'; FailFullDump = $false }
        @{ Damage = 'missing object in both dumps'; ExpectedDiagnostic = 'CommonModules/КонвертацияВ.xml'; FailFullDump = $true }
    ) {
        $fixtureRoot = Join-Path $TestDrive "Обновление с пробелом $Damage"
        $sourceRoot = Join-Path $fixtureRoot '.agent-1c/source'
        $export = Join-Path $fixtureRoot 'src/cf'
        $oldModule = 'Конвертацияв'
        $newModule = 'КонвертацияВ'
        $renamedModule = 'КонвертацияВСлужебный'
        $template = 'Catalogs/Настройки/Templates/Удаленный'
        New-Item -ItemType Directory -Force -Path $sourceRoot, (Join-Path $export "CommonModules/$oldModule/Ext"), (Join-Path $export "$template/Ext") | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $sourceRoot '1Cv8.1CD'), [byte[]](1, 2, 3))
        [IO.File]::WriteAllText((Join-Path $fixtureRoot '.gitignore'), ".agent-1c/`n.tx/`n")
        [IO.File]::WriteAllText((Join-Path $export 'Configuration.xml'), "<MetaDataObject><Configuration><ChildObjects><CommonModule>$oldModule</CommonModule></ChildObjects></Configuration></MetaDataObject>")
        [IO.File]::WriteAllText((Join-Path $export 'ConfigDumpInfo.xml'), "<ConfigDumpInfo><ConfigVersions><Metadata name='CommonModule.$oldModule'/><Metadata name='Catalog.Настройки.Template.Удаленный'/></ConfigVersions></ConfigDumpInfo>")
        [IO.File]::WriteAllText((Join-Path $export "CommonModules/$oldModule.xml"), '<CommonModule/>')
        [IO.File]::WriteAllText((Join-Path $export "CommonModules/$oldModule/Ext/Module.bsl"), '// old module')
        [IO.File]::WriteAllText((Join-Path $export "$template.xml"), '<Template/>')
        [IO.File]::WriteAllText((Join-Path $export "$template/Ext/Template.xml"), '<Payload/>')
        & git -C $fixtureRoot init --quiet -b master
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRoot config user.name 'ITL fixture'
        & git -C $fixtureRoot config user.email itl@example.invalid
        & git -C $fixtureRoot add --all
        $LASTEXITCODE | Should -Be 0
        & git -C $fixtureRoot commit --quiet -m 'previous authoritative dump'
        $LASTEXITCODE | Should -Be 0

        & {
            . $HelperPath -ProjectRoot $fixtureRoot -Action help *> $null
            $Action = 'sync-master'
            $script:dumpAttempts = [System.Collections.Generic.List[bool]]::new()
            $oldCommit = Get-CurrentCommit
            function Checkout-Master {}
            function Clear-DevBranchContext {}
            function Get-SourceUsesRepository { return $false }
            function Get-SourceRepositoryUpdateMode { return 'external' }
            function Get-InfoBaseKind { return 'file' }
            function Get-SourceInfoBasePath { return $sourceRoot }
            function Get-SourceConfigurationGenerationId { return ('a' * 40) }
            function Get-ExportPath { return 'src/cf' }
            function Get-ExtensionsPath { return 'src/cfe' }
            function Get-BranchSeedRoot { return (Join-Path $fixtureRoot '.agent-1c/seed') }
            function Get-SourceEventLogSeedBaseline {
                return [ordered]@{ signatures=@(); errorCount=0; reader='fixture'; failureEvidence='' }
            }
            function Sync-KiloItlCommandSurface {}
            function Write-AndSetRunUserReport {}
            # Keep the actual seed, staging, validation and commit code. Simulate only Designer output.
            function Invoke-Designer {
                param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs)
                $DesignerArgs[0] | Should -Be '/DumpConfigToFiles'
                $stage = $DesignerArgs[1]
                $incremental = $DesignerArgs -contains '-update'
                $script:dumpAttempts.Add($incremental)
                (Get-CurrentCommit) | Should -Be $oldCommit
                [IO.File]::ReadAllText((Join-Path $export "CommonModules/$oldModule/Ext/Module.bsl")) | Should -Be '// old module'
                if ($incremental) {
                    Move-Item -LiteralPath (Join-Path $stage "CommonModules/$oldModule.xml") -Destination (Join-Path $stage "CommonModules/$renamedModule.xml")
                    Move-Item -LiteralPath (Join-Path $stage "CommonModules/$oldModule") -Destination (Join-Path $stage "CommonModules/$renamedModule")
                    if ($Damage -ne 'orphan template') {
                        Remove-Item -LiteralPath (Join-Path $stage "$template.xml"), (Join-Path $stage "$template/Ext/Template.xml")
                    }
                } else {
                    @(Get-ChildItem -LiteralPath $stage -Force).Count | Should -Be 0
                    New-Item -ItemType Directory -Force -Path (Join-Path $stage "CommonModules/$renamedModule/Ext") | Out-Null
                    [IO.File]::WriteAllText((Join-Path $stage "CommonModules/$renamedModule.xml"), '<CommonModule/>')
                }
                [IO.File]::WriteAllText((Join-Path $stage 'Configuration.xml'), "<MetaDataObject><Configuration><ChildObjects><CommonModule>$newModule</CommonModule><CommonModule>$renamedModule</CommonModule></ChildObjects></Configuration></MetaDataObject>")
                [IO.File]::WriteAllText((Join-Path $stage 'ConfigDumpInfo.xml'), "<ConfigDumpInfo><ConfigVersions><Metadata name='CommonModule.$newModule'/><Metadata name='CommonModule.$newModule.Module'/><Metadata name='CommonModule.$renamedModule'/></ConfigVersions></ConfigDumpInfo>")
                if (($incremental -and $Damage -like 'missing object*') -or (-not $incremental -and $FailFullDump)) { return }
                $fileName = if ($incremental -and $Damage -eq 'wrong case') { $oldModule } else { $newModule }
                New-Item -ItemType Directory -Force -Path (Join-Path $stage "CommonModules/$fileName/Ext") | Out-Null
                [IO.File]::WriteAllText((Join-Path $stage "CommonModules/$fileName.xml"), '<CommonModule/>')
                if (-not $incremental -or $Damage -ne 'missing module') {
                    [IO.File]::WriteAllText((Join-Path $stage "CommonModules/$fileName/Ext/Module.bsl"), '// new module')
                }
            }

            if ($FailFullDump) {
                { Sync-Master -NoDelegate -SeedPolicy EnsureCompatible -SkipRepositoryUpdate 3>$null 6>$null } |
                    Should -Throw "*$ExpectedDiagnostic*"
                (Get-CurrentCommit) | Should -Be $oldCommit
                (Read-BranchSeedManifest).status | Should -Be 'failed'
                [IO.File]::ReadAllText((Join-Path $export "CommonModules/$oldModule/Ext/Module.bsl")) | Should -Be '// old module'
                Test-Path -LiteralPath (Join-Path $export "$template.xml") | Should -BeTrue
            } else {
                $warnings = @(Sync-Master -NoDelegate -SeedPolicy EnsureCompatible -SkipRepositoryUpdate 3>&1 6>$null)
                ($warnings -join "`n") | Should -Match ('BRANCH_SEED_INCREMENTAL_DUMP_FALLBACK:.*' + [regex]::Escape($ExpectedDiagnostic))
                (Get-CurrentCommit) | Should -Not -Be $oldCommit
                $seed = Read-BranchSeedManifest
                $seed.status | Should -Be 'ready'
                $committedSource = Get-ConfigSourceFingerprint -ExportPath $export
                $seed.configurationFingerprint | Should -BeExactly $committedSource.fingerprint
                $seed.configurationFileCount | Should -Be $committedSource.fileCount
                $paths = @(Get-GitPathList -Arguments @('ls-tree', '-r', '--name-only', '-z', 'HEAD', '--', 'src/cf'))
                $paths -ccontains "src/cf/CommonModules/$oldModule/Ext/Module.bsl" | Should -BeFalse
                $paths -ccontains "src/cf/CommonModules/$newModule.xml" | Should -BeTrue
                $paths -ccontains "src/cf/CommonModules/$newModule/Ext/Module.bsl" | Should -BeTrue
                $paths -ccontains "src/cf/$template.xml" | Should -BeFalse
                $paths -ccontains "src/cf/$template/Ext/Template.xml" | Should -BeFalse
            }
            @($script:dumpAttempts) | Should -Be @($true, $false)
        }
    }

    It "uses the source generation ID to skip both export and seed copy on an unchanged full refresh" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-refresh-" + [guid]::NewGuid().ToString("N"))
        try {
            $exportRoot = Join-Path $tempRoot "src\cf"
            New-Item -ItemType Directory -Force -Path $exportRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $exportRoot "Configuration.xml") -Value "<Configuration/>" -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $exportRoot "ConfigDumpInfo.xml") -Value "<ConfigDumpInfo/>" -Encoding UTF8
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:seedBuilds = 0
                $script:sourceDumps = 0
                function Assert-CleanGit {}
                function Checkout-Master {}
                function Clear-DevBranchContext {}
                function Get-SourceUsesRepository { return $false }
                function Get-SourceRepositoryUpdateMode { return "external" }
                function Update-BaseFromRepository { return $false }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceConfigurationGenerationId { return ("a" * 40) }
                function Read-BranchSeedManifest { param([switch]$AllowMissing) return [pscustomobject]@{
                    status = "ready"; sourceGenerationId = ("a" * 40); configurationFingerprint = "same"
                    artifactPath = "seed"; syncId = "existing"; artifactKind = "file-1cd"; baselineCount = 0
                } }
                function Test-BranchSeedArtifactReady { param($Manifest) return $true }
                function Get-ExportPath { return "src/cf" }
                function Assert-ExportPathInsideProject { param($ExportPath) return $exportRoot }
                function Ensure-BranchSeed { $script:seedBuilds++; throw "unexpected seed rebuild" }
                function Dump-ConfigToFiles { $script:sourceDumps++; throw "unexpected source dump" }
                function Commit-AuthoritativeExportPathIfChanged { return $false }
                function Sync-KiloItlCommandSurface {}
                function Get-CurrentCommit { return ("b" * 40) }
                function Write-AndSetRunUserReport { param($Lines) }
                Sync-Master -NoDelegate -SeedPolicy EnsureCompatible 6>$null
                [pscustomobject]@{ seedBuilds = $script:seedBuilds; sourceDumps = $script:sourceDumps }
            }
            $result.seedBuilds | Should -Be 0
            $result.sourceDumps | Should -Be 0
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "accepts a legacy seed manifest without source generation ID during full refresh" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl legacy seed путь с пробелом " + [guid]::NewGuid().ToString("N"))
        try {
            $exportRoot = Join-Path $tempRoot "src\cf"
            New-Item -ItemType Directory -Force -Path $exportRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $exportRoot "Configuration.xml") -Value "<Configuration/>" -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $exportRoot "ConfigDumpInfo.xml") -Value "<ConfigDumpInfo/>" -Encoding UTF8
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:ProjectRoot = $tempRoot
                function Assert-CleanGit {}
                function Checkout-Master {}
                function Clear-DevBranchContext {}
                function Get-SourceUsesRepository { return $false }
                function Get-SourceRepositoryUpdateMode { return "external" }
                function Update-BaseFromRepository { return $false }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceConfigurationGenerationId { return ("b" * 40) }
                function Read-BranchSeedManifest { param([switch]$AllowMissing) return [pscustomobject]@{
                    status = "ready"; configurationFingerprint = "old"; artifactPath = "seed"; syncId = "legacy"
                } }
                function Test-BranchSeedArtifactReady { param($Manifest) return $true }
                function Get-ExportPath { return "src/cf" }
                function Assert-ExportPathInsideProject { param($ExportPath) return $exportRoot }
                function Dump-ConfigToFiles { return [pscustomobject]@{ exportPath = $exportRoot } }
                function Get-ConfigSourceFingerprint { return [pscustomobject]@{ fingerprint = "current"; fileCount = 2 } }
                function Ensure-BranchSeed {
                    param($Policy, $ConfigurationFingerprint, $ConfigurationFileCount, $SourceGenerationId)
                    $script:seedPolicy = $Policy
                    $script:seedGenerationId = $SourceGenerationId
                    return [pscustomobject]@{
                        artifactPath = "seed"; syncId = "updated"; artifactKind = "file-1cd"
                        configurationFingerprint = "current"; baselineCount = 0; status = "ready"
                    }
                }
                function Commit-AuthoritativeExportPathIfChanged { return $false }
                function Sync-KiloItlCommandSurface {}
                function Get-CurrentCommit { return ("c" * 40) }
                function Write-AndSetRunUserReport { param($Lines) }
                Sync-Master -NoDelegate -SeedPolicy EnsureCompatible 6>$null
                [pscustomobject]@{ policy = $script:seedPolicy; generationId = $script:seedGenerationId }
            }
            $result.policy | Should -Be "EnsureCompatible"
            $result.generationId | Should -Be ("b" * 40)
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "records source generation ID on a compatible legacy seed" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            function Read-BranchSeedManifest { param([switch]$AllowMissing) return [pscustomobject]@{
                status = "ready"; configurationFingerprint = "current"; artifactPath = "seed"; syncId = "legacy"
            } }
            function Test-BranchSeedArtifactReady { param($Manifest) return $true }
            function Set-BranchSeedSourceGenerationId {
                param($Manifest, $SourceGenerationId)
                return [pscustomobject]@{ syncId = $Manifest.syncId; sourceGenerationId = $SourceGenerationId }
            }
            Ensure-BranchSeed -Policy EnsureCompatible -ConfigurationFingerprint "current" -SourceGenerationId ("b" * 40)
        }
        $result.syncId | Should -Be "legacy"
        $result.sourceGenerationId | Should -Be ("b" * 40)
    }

    It "rebuilds a changed seed with an incremental export based on the previous tree" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-incremental-" + [guid]::NewGuid().ToString("N"))
        try {
            $exportRoot = Join-Path $tempRoot "src\cf"
            New-Item -ItemType Directory -Force -Path $exportRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $exportRoot "Configuration.xml") -Value "<Configuration/>" -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $exportRoot "ConfigDumpInfo.xml") -Value "<ConfigDumpInfo/>" -Encoding UTF8
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $script:seedArguments = $null
                function Assert-CleanGit {}
                function Checkout-Master {}
                function Clear-DevBranchContext {}
                function Get-SourceUsesRepository { return $false }
                function Get-SourceRepositoryUpdateMode { return "external" }
                function Update-BaseFromRepository { return $false }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceConfigurationGenerationId { return ("b" * 40) }
                function Read-BranchSeedManifest { param([switch]$AllowMissing) return [pscustomobject]@{
                    status = "ready"; sourceGenerationId = ("a" * 40); configurationFingerprint = "old"
                    artifactPath = "seed"; syncId = "existing"; artifactKind = "file-1cd"; baselineCount = 0
                } }
                function Test-BranchSeedArtifactReady { param($Manifest) return $true }
                function Get-ExportPath { return "src/cf" }
                function Assert-ExportPathInsideProject { param($ExportPath) return $exportRoot }
                function Ensure-BranchSeed {
                    param($Policy, $ConfigurationFingerprint, $SourceGenerationId, [switch]$IncrementalFromCurrentExport)
                    $script:seedArguments = [pscustomobject]@{
                        policy = $Policy; sourceGenerationId = $SourceGenerationId
                        incremental = $IncrementalFromCurrentExport.IsPresent
                    }
                    return [pscustomobject]@{
                        status="ready"; artifactPath="seed"; artifactKind="file-1cd"
                        configurationFingerprint="new"; syncId="rebuilt"; baselineCount=0
                    }
                }
                function Dump-ConfigToFiles { throw "source Designer dump must not run" }
                function Commit-AuthoritativeExportPathIfChanged { return $false }
                function Sync-KiloItlCommandSurface {}
                function Get-CurrentCommit { return ("c" * 40) }
                function Write-AndSetRunUserReport { param($Lines) }
                Sync-Master -NoDelegate -SeedPolicy EnsureCompatible 6>$null
                $script:seedArguments
            }
            $result.policy | Should -Be "Rebuild"
            $result.sourceGenerationId | Should -Be ("b" * 40)
            $result.incremental | Should -BeTrue
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "waits for active seed readers before writer replacement and has no source-copy fallback" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-seed-lease-" + [guid]::NewGuid().ToString("N"))
        try {
            & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                function Get-BranchSeedRoot { return $tempRoot }
                function Get-InfoBaseKind { return "file" }
                function Get-SourceInfoBasePath { return (Join-Path $tempRoot "source") }
                $reader = Open-BranchSeedLease -Mode read
                try {
                    { Open-BranchSeedLease -Mode write -TimeoutSeconds 1 } | Should -Throw "*BRANCH_SEED_LEASE_TIMEOUT*"
                } finally {
                    $reader.Dispose()
                }
                $writer = Open-BranchSeedLease -Mode write -TimeoutSeconds 1
                $writer.Dispose()
                $paths = Get-BranchSeedPaths
                Set-Content -LiteralPath $paths.rebuildMarkerPath -Encoding ASCII -Value "{}"
                try {
                    { Open-BranchSeedLease -Mode read -TimeoutSeconds 1 } | Should -Throw "*BRANCH_SEED_LEASE_TIMEOUT*"
                } finally {
                    Remove-Item -LiteralPath $paths.rebuildMarkerPath -Force
                }

                $lifecycleText = Read-Utf8Text -Path (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1")
                $lifecycleText | Should -Not -Match ([regex]::Escape('Copy-Item -LiteralPath $source -Destination $DevBranchInfoBasePath -Recurse'))
                $lifecycleText | Should -Match "Restore-DevBranchFromSeed"
            }
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "requires server provider schema v2 restore and baseline capabilities" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl server provider путь " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $providerPath = Join-Path $tempRoot "provider.ps1"
            [IO.File]::WriteAllText($providerPath, @'
param([string]$Operation,[string]$ProjectRoot,[string]$SourceInfoBasePath,[int]$EventLogLookbackDays)
if ($Operation -eq "capabilities") {
    [pscustomobject]@{ schemaVersion = 2; capabilities = @("restore-seed","event-log-baseline","event-log-baseline-lookback") } | ConvertTo-Json -Compress
    exit 0
}
if ($Operation -eq "event-log-baseline") {
    [pscustomobject]@{ schemaVersion = 2; errorCount = 2; signatures = @("server error","ошибка сервера"); cacheStatus = "hit"; sourceKey = "server"; lookbackDays = $EventLogLookbackDays; windowStart = "bounded" } | ConvertTo-Json -Compress
    exit 0
}
exit 1
'@, [Text.UTF8Encoding]::new($true))
            & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                function Get-ConfigValue { return $providerPath }
                function Resolve-ProjectPath { return $providerPath }
                $contract = Get-BranchSeedServerProviderCapabilities
                $contract.schemaVersion | Should -Be 2
                @($contract.capabilities) | Should -Contain "restore-seed"
                @($contract.capabilities) | Should -Contain "event-log-baseline"
                function Get-InfoBaseKind { return "server" }
                function Get-SourceInfoBasePath { return "server\base" }
                function Get-SourceServerEventLogLookbackDays { return 7 }
                $baseline = Get-SourceEventLogSeedBaseline
                # The provider contract is a set; its normalized order follows
                # Sort-Object's host culture. Preserve exact Unicode membership.
                @($baseline.signatures | Sort-Object) | Should -Be @(@("server error", "ошибка сервера") | Sort-Object)
                $baseline.cache.status | Should -Be "hit"
                $baseline.lookbackDays | Should -Be 7
                $baseline.windowStart | Should -Be "bounded"
            }

            Set-Content -LiteralPath $providerPath -Encoding UTF8 -Value @'
param([string]$Operation,[string]$ProjectRoot)
[pscustomobject]@{ schemaVersion = 1; capabilities = @("copy") } | ConvertTo-Json -Compress
'@
            & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                function Get-ConfigValue { return $providerPath }
                function Resolve-ProjectPath { return $providerPath }
                { Get-BranchSeedServerProviderCapabilities } | Should -Throw "*SERVER_SEED_PROVIDER_UPGRADE_REQUIRED*"
            }
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "passes full and lite refresh modes separately and lite has branch-only lock scope" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-refresh-mode-" + [guid]::NewGuid().ToString("N"))
        $branchRoot = $tempRoot + "-branch"
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "tracked.txt") -Encoding ASCII -Value "x"
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add tracked.txt
            & git -C $tempRoot commit -m init *> $null
            & git -C $tempRoot branch -M master
            & git -C $tempRoot worktree add --quiet -b itldev/lite $branchRoot master *> $null

            & {
                . $HelperPath -ProjectRoot $branchRoot -Action help *> $null
                $script:modes = @()
                function Invoke-RefreshDevBranchCore {
                    param([switch]$SynchronizeMaster, [string]$OperationName)
                    $script:modes += [pscustomobject]@{ synchronize = [bool]$SynchronizeMaster; operation = $OperationName }
                }
                Refresh-DevBranch
                Refresh-DevBranchLite
                $script:modes.Count | Should -Be 2
                $script:modes[0].synchronize | Should -BeTrue
                $script:modes[0].operation | Should -Be "refresh-dev-branch"
                $script:modes[1].synchronize | Should -BeFalse
                $script:modes[1].operation | Should -Be "refresh-dev-branch-lite"

                @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction "refresh-dev-branch-lite") | Should -Be @([IO.Path]::GetFullPath($branchRoot))
                @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction "initialize-dev-branch-runtime") | Should -Be @([IO.Path]::GetFullPath($branchRoot))
                @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction "refresh-dev-branch").Count | Should -Be 2
                @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction "fork-dev-branch").Count | Should -Be 2
                @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction "release-e2e-config-repository-lock-roundtrip").Count | Should -Be 2
            }
        } finally {
            Remove-Item -LiteralPath $branchRoot -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "releases the main branch-creation lock and keeps runtime reporting in the same process" {
        $lifecycleText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1") -Raw -Encoding UTF8
        $runtimeSection = [regex]::Match(
            $lifecycleText,
            '(?s)function Invoke-DevBranchRuntimeAfterGitPhase \{.*?(?=\r?\nfunction New-DevBranchCore)'
        ).Value
        $runtimeSection | Should -Not -BeNullOrEmpty
        $runtimeSection | Should -Match '(?s)Complete-Agent1cLifecycleOperation.*Exit-Agent1cLifecycleOperation.*Invoke-InProjectContext.*Enter-ItlInitializationRuntimeAdmission.*Initialize-DevBranchRuntime'
        $runtimeSection | Should -Not -Match '&\s*powershell'
    }

    It "merges the exact captured master SHA and lite never calls source sync" {
        & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:LifecyclePhase = ""
            $script:syncCalls = 0
            $script:mergedCommit = ""
            $sha = "1234567890abcdef1234567890abcdef12345678"
            $state = [pscustomobject]@{
                devBranch = "itldev/lite"
                devBranchName = "lite"
                devBranchKind = "configuration"
            }
            function Read-DevBranchState { return $state }
            function Assert-DevelopmentBranchWorktreeContext {}
            function Assert-DevBranchExtensionInitialized {}
            function Save-DevBranchCheckpoint {}
            function Sync-DevBranchContextToDotEnv {}
            function Assert-CleanGit {}
            function Sync-Master { $script:syncCalls++ }
            function Get-CurrentBranch { return "itldev/lite" }
            function Get-MasterBranch { return "master" }
            function Get-GitOutput { return $sha }
            function Update-DevBranchState {}
            function Set-RunStage {}
            function Invoke-NewDevBranchLifecycleMerge {
                param([object]$State, [string]$Operation, [string]$TargetCommit, [string]$ConflictStage)
                $script:mergedCommit = $TargetCommit
                throw "STOP_AFTER_MERGE"
            }

            { Invoke-RefreshDevBranchCore -OperationName "refresh-dev-branch-lite" } | Should -Throw "*STOP_AFTER_MERGE*"
            $script:syncCalls | Should -Be 0
            $script:mergedCommit | Should -Be $sha

            $script:mergedCommit = ""
            { Invoke-RefreshDevBranchCore -SynchronizeMaster -OperationName "refresh-dev-branch" } | Should -Throw "*STOP_AFTER_MERGE*"
            $script:syncCalls | Should -Be 1
            $script:mergedCommit | Should -Be $sha
        }
    }

    It "checkpoints staged unstaged untracked and deleted paths while excluding ignored runtime" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-refresh-checkpoint-пробел " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.name "ITL Test"
            & git -C $tempRoot config user.email "itl@example.invalid"
            Set-Content -LiteralPath (Join-Path $tempRoot ".gitignore") -Encoding UTF8 -Value "ignored/"
            foreach ($name in @("staged.txt", "unstaged.txt", "deleted.txt")) {
                Set-Content -LiteralPath (Join-Path $tempRoot $name) -Encoding UTF8 -Value "base"
            }
            & git -C $tempRoot add --all
            & git -C $tempRoot commit -m "base" *> $null

            Set-Content -LiteralPath (Join-Path $tempRoot "staged.txt") -Encoding UTF8 -Value "staged"
            & git -C $tempRoot add -- "staged.txt"
            Set-Content -LiteralPath (Join-Path $tempRoot "unstaged.txt") -Encoding UTF8 -Value "unstaged"
            Remove-Item -LiteralPath (Join-Path $tempRoot "deleted.txt")
            Set-Content -LiteralPath (Join-Path $tempRoot "новый файл.txt") -Encoding UTF8 -Value "new"
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "ignored") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "ignored\runtime.log") -Encoding UTF8 -Value "runtime"

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $checkpoint = Save-DevBranchCheckpoint -Operation "refresh-dev-branch-lite"
                $headAfterCheckpoint = Get-CurrentCommit
                $second = Save-DevBranchCheckpoint -Operation "refresh-dev-branch-lite"
                $gitDir = (Get-GitOutput @("rev-parse", "--git-dir")).Trim()
                if (-not [IO.Path]::IsPathRooted($gitDir)) { $gitDir = Join-Path $tempRoot $gitDir }
                Set-Content -LiteralPath (Join-Path $gitDir "CHERRY_PICK_HEAD") -Encoding ASCII -Value $headAfterCheckpoint
                $blocked = ""
                try { Save-DevBranchCheckpoint -Operation "refresh-dev-branch-lite" | Out-Null } catch { $blocked = $_.Exception.Message }
                Remove-Item -LiteralPath (Join-Path $gitDir "CHERRY_PICK_HEAD") -Force
                [pscustomobject]@{
                    checkpoint = $checkpoint
                    headAfterCheckpoint = $headAfterCheckpoint
                    second = $second
                    blocked = $blocked
                    message = (Get-GitOutput @("log", "-1", "--pretty=%s")).Trim()
                }
            }

            $result.checkpoint | Should -Be $result.headAfterCheckpoint
            $result.second | Should -Be ""
            $result.message | Should -Be "chore: checkpoint before branch refresh"
            $result.blocked | Should -Match "CHERRY_PICK|cherry-pick"
            @(& git -C $tempRoot status --porcelain).Count | Should -Be 0
            @(& git -C $tempRoot ls-files -- "новый файл.txt").Count | Should -Be 1
            @(& git -C $tempRoot ls-files -- "ignored/runtime.log").Count | Should -Be 0
            Test-Path -LiteralPath (Join-Path $tempRoot "deleted.txt") | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "preserves an older pending refresh before recovery or post-merge work under an aggregate pin" {
        foreach ($phase in @("", "post-merge")) {
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $ExpectedMasterCommit = '77ba2ef1c135802fef6de34a92bb86307ba7f0d6'
                $LifecyclePhase = $phase
                $script:Calls = [Collections.Generic.List[string]]::new()
                $script:Pending = [pscustomobject]@{ operation = 'refresh-dev-branch-lite'; targetCommit = 'cc76c707ef7c71cfba014ae59e3e3b5e6ea77288' }
                function Read-DevBranchState { [pscustomobject]@{ devBranch = 'itldev/branch11' } }
                function Assert-DevelopmentBranchWorktreeContext {}
                function Assert-DevBranchExtensionInitialized {}
                function Get-PendingDevBranchMergeTransaction { $script:Pending }
                function Sync-DevBranchContextToDotEnv { $script:Calls.Add('sync') }
                function Complete-PendingDevBranchRefreshAfterVerifiedRecovery { $script:Calls.Add('clear'); $false }
                function Resume-DevBranchLifecycleMergeIfPresent { $script:Calls.Add('resume'); $true }
                function Assert-DevBranchLifecycleMergePostMerge { throw 'post-merge work reached' }
                $before = $script:Pending | ConvertTo-Json -Compress
                $failure = ''
                try { Invoke-RefreshDevBranchCore -OperationName 'refresh-dev-branch-lite' } catch { $failure = $_.Exception.Message }
                [pscustomobject]@{ failure = $failure; calls = @($script:Calls); before = $before; after = ($script:Pending | ConvertTo-Json -Compress); category = $script:RunErrorCategory; requiredAction = $script:RunRequiredAction }
            }
            $result.failure | Should -Match 'REFRESH_MASTER_COMMIT_CHANGED.*expected=77ba2ef1.*actual=cc76c707'
            $result.calls.Count | Should -Be 0
            $result.after | Should -BeExactly $result.before
            $result.category | Should -Be 'refresh-target'
            $result.requiredAction | Should -Match 'original ITL helper without ExpectedMasterCommit'
        }
    }

    It "allows matching pinned and standalone pending refreshes to use their original resume path" {
        foreach ($pin in @('', 'cc76c707ef7c71cfba014ae59e3e3b5e6ea77288')) {
            $resumed = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $ExpectedMasterCommit = $pin
                $script:Resumed = $false
                function Read-DevBranchState { [pscustomobject]@{ devBranch = 'itldev/branch11' } }
                function Assert-DevelopmentBranchWorktreeContext {}
                function Assert-DevBranchExtensionInitialized {}
                function Get-PendingDevBranchMergeTransaction { [pscustomobject]@{ operation = 'refresh-dev-branch-lite'; targetCommit = 'cc76c707ef7c71cfba014ae59e3e3b5e6ea77288' } }
                function Sync-DevBranchContextToDotEnv {}
                function Complete-PendingDevBranchRefreshAfterVerifiedRecovery { $false }
                function Resume-DevBranchLifecycleMergeIfPresent { $script:Resumed = $true; $true }
                Invoke-RefreshDevBranchCore -OperationName 'refresh-dev-branch-lite'
                $script:Resumed
            }
            $resumed | Should -BeTrue
        }
    }

    It "passes the parent's explicit client to every refresh-all branch process" {
        # Release E2E run from another agent: children without -AgentTarget detected
        # that agent from the environment and failed with ITL_CLIENT_NOT_ATTACHED.
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl refresh клиент " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $calls = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $script:Calls = [System.Collections.Generic.List[string]]::new()
                function Start-Process { param($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle, $RedirectStandardOutput, $RedirectStandardError, [switch]$PassThru) $script:Calls.Add([string]$ArgumentList) | Out-Null; [pscustomobject]@{ Id = 1 } }
                $target = [pscustomobject]@{ name = "одна ветка"; branch = "itldev/one"; worktreePath = $tempRoot }
                foreach ($client in @(" kilocode ", "")) {
                    $AgentTarget = $client
                    Start-RefreshAllBranchProcess -Target $target -MasterCommit ("a" * 40) -OutputRoot $tempRoot | Out-Null
                }
                @($script:Calls)
            }
            $calls.Count | Should -Be 2
            $calls[0] | Should -Match '-Action refresh-dev-branch-lite -ExpectedMasterCommit a{40} -AgentTarget kilocode$'
            $calls[1] | Should -Not -Match 'AgentTarget'
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "syncs master once limits refresh-all to two workers and aggregates isolated failures" {
        $entrypointText = Get-Content -LiteralPath $HelperPath -Raw -Encoding UTF8
        $lifecycleText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1") -Raw -Encoding UTF8
        $entrypointText | Should -Match '\[ValidateRange\(1, 2\)\]\[int\]\$MaxParallelBranches = 2'
        $entrypointText | Should -Match 'Add-Agent1cReexecArgument -Arguments \$arguments -Name "ExpectedMasterCommit"'
        $lifecycleText | Should -Match '\$runner = Join-Path \$script:Agent1cScriptRoot "run-itl-command\.ps1"'
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl refresh все ветки " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $script:SyncCalls = 0
                $script:Started = [System.Collections.Generic.List[string]]::new()
                $script:Processes = [System.Collections.Generic.List[object]]::new()
                $script:MaxObserved = 0
                function Assert-MasterWorktreeContext {}
                function Assert-CleanGit {}
                function Sync-Master { $script:SyncCalls++ }
                function Get-CurrentCommit { "1234567890abcdef1234567890abcdef12345678" }
                function Get-ActiveReadyDevBranchTargets {
                    [pscustomobject]@{ errors = @(); targets = @(
                        [pscustomobject]@{ name = "one"; branch = "itldev/one"; worktreePath = $tempRoot },
                        [pscustomobject]@{ name = "two"; branch = "itldev/two"; worktreePath = $tempRoot },
                        [pscustomobject]@{ name = "three"; branch = "itldev/three"; worktreePath = $tempRoot },
                        [pscustomobject]@{ name = "old"; branch = "itldev/old"; worktreePath = $tempRoot },
                        [pscustomobject]@{ name = "missing"; branch = "itldev/missing"; worktreePath = $tempRoot }
                    ) }
                }
                function Start-RefreshAllBranchProcess {
                    param([object]$Target, [string]$MasterCommit, [string]$OutputRoot)
                    foreach ($existing in @($script:Processes)) { $existing.process.Refresh() }
                    $active = @($script:Processes | Where-Object { -not $_.process.HasExited }).Count
                    if (($active + 1) -gt $script:MaxObserved) { $script:MaxObserved = $active + 1 }
                    $script:Started.Add([string]$Target.branch) | Out-Null
                    $stdout = Join-Path $OutputRoot ("$($Target.name).json")
                    $stderr = Join-Path $OutputRoot ("$($Target.name).log")
                    $isFailure = [string]$Target.name -eq "two"
                    $payload = [ordered]@{ status = $(if ($isFailure) { "failed" } else { "succeeded" }); error = $(if ($isFailure) { "fixture conflict" } else { "" }); userReport = "branch $($Target.name)" }
                    $payload.refreshMasterCommit = $(if ($Target.name -eq 'old') { 'cc76c707ef7c71cfba014ae59e3e3b5e6ea77288' } elseif ($Target.name -eq 'missing') { '' } else { $MasterCommit })
                    $payload.requiredAction = $(if ($isFailure) { 'agent-progressive-semantic-repair-run-git-add-repeat-same-itl-command-no-manual-commit' } elseif ($Target.name -eq 'three') { 'classify-tests-after-refresh: classify branch three' } else { '' })
                    $payload.errorCategory = $(if ($isFailure) { 'merge-conflict' } else { '' })
                    $payload.stage = $(if ($isFailure) { 'refresh.merge-conflicts' } else { 'refresh-dev-branch-lite.complete' })
                    $payload.statusPath = Join-Path $OutputRoot "$($Target.name).status.json"
                    [IO.File]::WriteAllText($payload.statusPath, ($payload | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
                    # Exercise compact omission: the full child status owns the
                    # recovery action and target proof, not a truncated summary.
                    $payload.requiredAction = ''
                    $payload.Remove('refreshMasterCommit')
                    [IO.File]::WriteAllText($stdout, (($payload | ConvertTo-Json) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
                    [IO.File]::WriteAllText($stderr, "", [Text.UTF8Encoding]::new($false))
                    # A valid compact terminal summary owns the outcome even when
                    # the parallel process observer retains a mismatched native
                    # code. A terminal failure remains failed with native exit 0.
                    $exit = if ([string]$Target.name -eq "one") { 1 } else { 0 }
                    $stdoutLock = [IO.File]::Open($stdout, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                    $process = [pscustomobject]@{ startedAt = Get-Date; exitCode = $exit; stdoutLock = $stdoutLock }
                    $process | Add-Member -MemberType ScriptProperty -Name HasExited -Value { ((Get-Date) - $this.startedAt).TotalMilliseconds -ge 700 }
                    $process | Add-Member -MemberType ScriptMethod -Name Refresh -Value {}
                    $process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
                        if ($null -ne $this.stdoutLock) { $this.stdoutLock.Dispose(); $this.stdoutLock = $null }
                    }
                    $process | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
                        if ($null -ne $this.stdoutLock) { $this.stdoutLock.Dispose(); $this.stdoutLock = $null }
                    }
                    $entry = [pscustomobject]@{ target = $Target; process = $process; stdout = $stdout; stderr = $stderr; startedAt = Get-Date }
                    $script:Processes.Add($entry) | Out-Null
                    return $entry
                }
                function Set-RunStage { param($Stage, $Detail) $script:FinalStage = $Stage; $script:FinalDetail = $Detail }
                $failure = ""
                Enter-Agent1cLifecycleOperation -RequestedAction 'refresh-all-dev-branches'
                try { Refresh-AllDevBranches 6>$null } catch { $failure = $_.Exception.Message }
                finally { Exit-Agent1cLifecycleOperation }
                foreach ($entry in @($script:Processes)) { try { $entry.process.Dispose() } catch {} }
                [pscustomobject]@{ syncCalls = $script:SyncCalls; started = @($script:Started); maxObserved = $script:MaxObserved; failure = $failure; report = $script:RunUserReport; category = $script:RunErrorCategory; requiredAction = $script:RunRequiredAction; manifest = (Get-Content -LiteralPath $script:RunResultManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json); stage = $script:FinalStage; detail = $script:FinalDetail }
            }

            $result.syncCalls | Should -Be 1
            @($result.started) | Should -Be @("itldev/one", "itldev/two", "itldev/three", "itldev/old", "itldev/missing")
            $result.maxObserved | Should -Be 2
            $result.failure | Should -Match "REFRESH_ALL_BRANCH_FAILURE"
            $result.report | Should -Match "itldev/one: succeeded"
            $result.report | Should -Match "itldev/two: failed: fixture conflict"
            $result.report | Should -Match "itldev/three: succeeded"
            $result.report | Should -Match 'itldev/old: failed: REFRESH_ALL_TARGET_UNVERIFIED'
            $result.report | Should -Match 'itldev/missing: failed: REFRESH_ALL_TARGET_UNVERIFIED'
            $result.category | Should -Be 'branch-aggregate'
            $result.requiredAction | Should -Match '^recover-refresh-all:.*results.json'
            $result.stage | Should -Be 'refresh-all.complete'
            $result.detail | Should -Match 'running=0; pending=0; complete=5; succeeded=2; failed=3'
            $conflict = $result.manifest.results | Where-Object branch -eq 'itldev/two'
            $conflict.errorCategory | Should -Be 'merge-conflict'
            $conflict.stage | Should -Be 'refresh.merge-conflicts'
            $conflict.worktreePath | Should -BeExactly $tempRoot
            $conflict.requiredAction | Should -Be 'agent-progressive-semantic-repair-run-git-add-repeat-same-itl-command-no-manual-commit'
            ($result.manifest.results | Where-Object branch -eq 'itldev/three').requiredAction | Should -Match '^classify-tests-after-refresh:'
            ($result.manifest.results | Where-Object branch -eq 'itldev/one').refreshMasterCommit | Should -Be $result.manifest.masterCommit
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
