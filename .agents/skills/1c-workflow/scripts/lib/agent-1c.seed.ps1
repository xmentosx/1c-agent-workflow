function Get-BranchSeedRoot {
    $configured = Get-Setting -EnvName "BRANCH_SEED_ROOT" -ConfigName "branchSeedRoot" -Default ".agent-1c/branch-seed"
    if ([System.IO.Path]::IsPathRooted([string]$configured)) {
        return (Resolve-Agent1cFullPath -Path ([string]$configured))
    }
    # Initialization reserves the seed before creating Git. Use the future
    # project root in that phase; a real worktree still resolves its main root.
    $mainRoot = if (Test-Path -LiteralPath (Join-Path $script:ProjectRoot '.git')) { Get-MainWorktreePath } else { $script:ProjectRoot }
    return (Resolve-Agent1cFullPath -Path (Join-Path $mainRoot ([string]$configured)))
}

function Get-BranchSeedSourceKey {
    $kind = Get-InfoBaseKind
    $source = Get-SourceInfoBasePath
    $identity = if ($kind -eq "file") {
        "$kind|$((Resolve-Agent1cFullPath -Path $source).ToLowerInvariant())"
    } else {
        "$kind|$($source.Trim().ToLowerInvariant())"
    }
    return (Get-StringSha256 -Value $identity)
}

function Get-BranchSeedPaths {
    $sourceKey = Get-BranchSeedSourceKey
    $root = Join-Path (Get-BranchSeedRoot) $sourceKey
    $kind = Get-InfoBaseKind
    $artifactKind = if ($kind -eq "file") { "file-1cd" } else { "server-dt" }
    $artifactPath = if ($kind -eq "file") {
        Join-Path $root "infobase\1Cv8.1CD"
    } else {
        Join-Path $root "source.dt"
    }
    return [pscustomobject]@{
        root = $root
        sourceKey = $sourceKey
        artifactKind = $artifactKind
        artifactPath = $artifactPath
        manifestPath = Join-Path $root "manifest.json"
        baselinePath = Join-Path $root "event-log-baseline.json"
        rebuildMarkerPath = Join-Path $root "rebuild.marker.json"
        leasePath = Join-Path $root "seed.lease"
        writerIntentPath = Join-Path $root "seed.writer.lock"
    }
}

function Read-BranchSeedManifest {
    param([switch]$AllowMissing)

    $paths = Get-BranchSeedPaths
    if (-not (Test-Path -LiteralPath $paths.manifestPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        if ($AllowMissing) { return $null }
        throw "BRANCH_SEED_MISSING: run /itl-sync-master to create the latest branch seed. Manifest: $($paths.manifestPath)"
    }
    try {
        return (Read-Utf8Text -Path $paths.manifestPath | ConvertFrom-Json)
    } catch {
        throw "BRANCH_SEED_MANIFEST_INVALID: $($paths.manifestPath). $($_.Exception.Message)"
    }
}

function Remove-BranchSeedFileRuntimeSidecars {
    param([Parameter(Mandatory)][string]$ArtifactPath)

    $infoBaseRoot = Split-Path -Parent $ArtifactPath
    $eventLogPath = Join-Path $infoBaseRoot "1Cv8Log"
    if (Test-Path -LiteralPath $eventLogPath -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $eventLogPath -Recurse -Force -ErrorAction Stop
    }
}

function Copy-BranchSeedFileDoNotCopyMarker {
    param(
        [Parameter(Mandatory)][string]$SourceInfoBasePath,
        [Parameter(Mandatory)][string]$DestinationInfoBasePath
    )

    $markerName = "DoNotCopy.txt"
    $sourceMarkerPath = Join-Path $SourceInfoBasePath $markerName
    $destinationMarkerPath = Join-Path $DestinationInfoBasePath $markerName
    if (Test-Path -LiteralPath $sourceMarkerPath -PathType Leaf -ErrorAction SilentlyContinue) {
        Copy-Item -LiteralPath $sourceMarkerPath -Destination $destinationMarkerPath -Force
    } elseif (Test-Path -LiteralPath $destinationMarkerPath -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $destinationMarkerPath -Force -ErrorAction Stop
    }
}

function Disconnect-BranchSeedFileFromRepository {
    param([Parameter(Mandatory)][string]$ArtifactPath)

    if (-not (Get-SourceUsesRepository)) {
        return
    }

    $infoBaseRoot = Split-Path -Parent $ArtifactPath
    Invoke-Designer `
        -InfoBasePath $infoBaseRoot `
        -InfoBaseKind "file" `
        -DesignerArgs @("/ConfigurationRepositoryUnbindCfg", "-force") | Out-Null
}

function Write-BranchSeedManifest {
    param([System.Collections.IDictionary]$Manifest)

    $paths = Get-BranchSeedPaths
    New-Item -ItemType Directory -Force -Path $paths.root | Out-Null
    Write-Utf8Text -Path $paths.manifestPath -Value (($Manifest | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
}

function Set-BranchSeedSourceGenerationId {
    param(
        [Parameter(Mandatory)][object]$Manifest,
        [Parameter(Mandatory)][string]$SourceGenerationId
    )

    if (-not $SourceGenerationId) { return $Manifest }
    $writerIntent = Open-BranchSeedWriterIntent
    $lease = $null
    try {
        $lease = Open-BranchSeedLease -Mode write
        $current = Read-BranchSeedManifest
        if ([string]$current.status -ne "ready" -or
            [string]$current.syncId -cne [string]$Manifest.syncId -or
            [string]$current.configurationFingerprint -cne [string]$Manifest.configurationFingerprint) {
            throw "BRANCH_SEED_GENERATION_UPDATE_STALE: the compatible seed changed before its source generation could be recorded."
        }
        $updated = [ordered]@{}
        foreach ($property in $current.PSObject.Properties) { $updated[$property.Name] = $property.Value }
        $updated["sourceGenerationId"] = $SourceGenerationId
        Write-BranchSeedManifest -Manifest $updated
        return (Read-BranchSeedManifest)
    } finally {
        if ($null -ne $lease) { $lease.Dispose() }
        $writerIntent.Dispose()
    }
}

function Open-BranchSeedLease {
    param(
        [ValidateSet("read", "write")]
        [string]$Mode,
        [int]$TimeoutSeconds = 600,
        [object]$Paths = $null
    )

    if ($null -eq $Paths) { $Paths = Get-BranchSeedPaths }
    New-Item -ItemType Directory -Force -Path $paths.root | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            if ($Mode -eq "write") {
                return [System.IO.File]::Open(
                    $paths.leasePath,
                    [System.IO.FileMode]::OpenOrCreate,
                    [System.IO.FileAccess]::ReadWrite,
                    [System.IO.FileShare]::None
                )
            }
            if (Test-Path -LiteralPath $paths.rebuildMarkerPath -PathType Leaf -ErrorAction SilentlyContinue) {
                Start-Sleep -Milliseconds 200
                continue
            }
            $reader = [System.IO.File]::Open(
                $paths.leasePath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::ReadWrite
            )
            if (Test-Path -LiteralPath $paths.rebuildMarkerPath -PathType Leaf -ErrorAction SilentlyContinue) {
                $reader.Dispose()
                Start-Sleep -Milliseconds 200
                continue
            }
            return $reader
        } catch [System.IO.IOException] {
            Start-Sleep -Milliseconds 200
        }
    }
    throw "BRANCH_SEED_LEASE_TIMEOUT: mode=$Mode; path=$($paths.leasePath); timeoutSeconds=$TimeoutSeconds"
}

function Open-BranchSeedWriterIntent {
    param([int]$TimeoutSeconds = 600, [object]$Paths = $null)

    if ($null -eq $Paths) { $Paths = Get-BranchSeedPaths }
    New-Item -ItemType Directory -Force -Path $paths.root | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            return [System.IO.File]::Open(
                $paths.writerIntentPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None
            )
        } catch [System.IO.IOException] {
            Start-Sleep -Milliseconds 200
        }
    }
    throw "BRANCH_SEED_WRITER_TIMEOUT: path=$($paths.writerIntentPath); timeoutSeconds=$TimeoutSeconds"
}

function Get-BranchSeedServerProviderCapabilities {
    $provider = Get-ConfigValue -Path "serverBaseCopyScript" -Default ""
    if (-not $provider) {
        throw "SERVER_SEED_PROVIDER_UPGRADE_REQUIRED: serverBaseCopyScript is required and must implement schema v2."
    }
    $providerPath = Resolve-ProjectPath $provider
    if (-not (Test-Path -LiteralPath $providerPath -PathType Leaf)) {
        throw "SERVER_SEED_PROVIDER_UPGRADE_REQUIRED: provider was not found: $providerPath"
    }

    $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $providerPath `
        -Operation "capabilities" `
        -ProjectRoot $script:ProjectRoot 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "SERVER_SEED_PROVIDER_UPGRADE_REQUIRED: capabilities probe failed with exit code $LASTEXITCODE. $($output -join ' ')"
    }
    try {
        $contract = (($output -join [Environment]::NewLine) | ConvertFrom-Json)
    } catch {
        throw "SERVER_SEED_PROVIDER_UPGRADE_REQUIRED: capabilities output is not schema v2 JSON. $($_.Exception.Message)"
    }
    $capabilities = @($contract.capabilities | ForEach-Object { [string]$_ })
    if ([int]$contract.schemaVersion -ne 2 -or
        $capabilities -notcontains "restore-seed" -or
        $capabilities -notcontains "event-log-baseline") {
        throw "SERVER_SEED_PROVIDER_UPGRADE_REQUIRED: schemaVersion=2 and capabilities 'restore-seed' plus 'event-log-baseline' are required."
    }
    return [pscustomobject]@{
        path = $providerPath
        schemaVersion = 2
        capabilities = $capabilities
    }
}

function Get-SourceEventLogBaselineEnabled {
    $raw = [string](Get-EnvValue -Name "SOURCE_EVENT_LOG_BASELINE_ENABLED" -Default "")
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try {
            return (ConvertTo-YesNoBool -Value $raw -Default $true)
        } catch {
            Write-Host "[WARN] Invalid SOURCE_EVENT_LOG_BASELINE_ENABLED '$raw'; using the safe default true."
            return $true
        }
    }

    $legacyRaw = [string](Get-EnvValue -Name "SOURCE_EVENT_LOG_LOOKBACK_DAYS" -Default "")
    $legacyValue = 0
    if (-not [string]::IsNullOrWhiteSpace($legacyRaw) -and
        [int]::TryParse($legacyRaw.Trim(), [ref]$legacyValue) -and
        $legacyValue -eq 0) {
        Write-Host "[WARN] SOURCE_EVENT_LOG_LOOKBACK_DAYS=0 is deprecated as a disable switch; use SOURCE_EVENT_LOG_BASELINE_ENABLED=false."
        return $false
    }
    return $true
}

function Get-SourceServerEventLogLookbackDays {
    $settingName = "SOURCE_SERVER_EVENT_LOG_LOOKBACK_DAYS"
    $raw = [string](Get-EnvValue -Name $settingName -Default "")
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $legacyRaw = [string](Get-EnvValue -Name "SOURCE_EVENT_LOG_LOOKBACK_DAYS" -Default "")
        if (-not [string]::IsNullOrWhiteSpace($legacyRaw)) {
            Write-Host "[WARN] SOURCE_EVENT_LOG_LOOKBACK_DAYS is deprecated; use SOURCE_SERVER_EVENT_LOG_LOOKBACK_DAYS for a server source."
            $settingName = "SOURCE_EVENT_LOG_LOOKBACK_DAYS"
            $raw = $legacyRaw
        } else {
            $raw = "7"
        }
    }
    $value = 0
    if (-not [int]::TryParse($raw.Trim(), [ref]$value) -or $value -lt 1) {
        Write-Host "[WARN] Invalid $settingName '$raw'; using the safe default 7. Use a positive integer."
        return 7
    }
    return $value
}

function Get-SourceEventLogBootstrapTailBytes {
    $raw = [string](Get-EnvValue -Name "SOURCE_EVENT_LOG_BOOTSTRAP_TAIL_BYTES" -Default "1048576")
    $value = [int64]0
    if (-not [int64]::TryParse($raw.Trim(), [ref]$value) -or $value -lt 0) {
        Write-Host "[WARN] Invalid SOURCE_EVENT_LOG_BOOTSTRAP_TAIL_BYTES '$raw'; using the safe default 1048576. Use zero or a positive integer."
        return [int64]1048576
    }
    return $value
}

function New-EmptySourceEventLogSeedBaseline {
    param(
        [AllowNull()][object]$LookbackDays = $null,
        [string]$WindowStart,
        [string]$CacheStatus,
        [string]$FailureEvidence = "",
        [string]$Reader = "direct-stream",
        [string]$Scope = "disabled"
    )

    $logDirectory = ""
    if ((Get-InfoBaseKind) -eq "file") {
        $logDirectory = Join-Path (Resolve-InfoBasePath (Get-SourceInfoBasePath)) "1Cv8Log"
    }
    return [ordered]@{
        schemaVersion = 2
        createdAt = (Get-Date).ToString("o")
        reason = "source-seed"
        reader = $Reader
        scope = $Scope
        logDirectory = $logDirectory
        lookbackDays = $LookbackDays
        windowStart = $WindowStart
        errorCount = 0
        signatureCount = 0
        signatures = @()
        durationMs = 0
        cache = [ordered]@{
            status = $CacheStatus
            path = ""
            sourceKey = ""
            segmentCount = 0
        }
        failureEvidence = $FailureEvidence
    }
}

function Get-SourceEventLogSeedBaseline {
    $kind = Get-InfoBaseKind
    if (-not (Get-SourceEventLogBaselineEnabled)) {
        Write-Host "Source event log baseline is disabled by configuration."
        return (New-EmptySourceEventLogSeedBaseline -WindowStart "" -CacheStatus "disabled" -Reader "disabled")
    }

    if ($kind -ne "file") {
        $lookbackDays = Get-SourceServerEventLogLookbackDays
        $windowStartText = (Get-Date).AddDays(-$lookbackDays).ToString("o")
        try {
            $provider = Get-BranchSeedServerProviderCapabilities
            if (@($provider.capabilities) -notcontains "event-log-baseline-lookback") {
                $message = "Server seed provider does not advertise event-log-baseline-lookback; source event-log signatures are skipped."
                Write-Host "[WARN] $message"
                return (New-EmptySourceEventLogSeedBaseline -LookbackDays $lookbackDays -WindowStart $windowStartText -CacheStatus "provider-lookback-unsupported" -FailureEvidence $message -Reader "server-provider" -Scope "server-lookback")
            }
            $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $provider.path `
                -Operation "event-log-baseline" `
                -ProjectRoot $script:ProjectRoot `
                -SourceInfoBasePath (Get-SourceInfoBasePath) `
                -EventLogLookbackDays $lookbackDays 2>&1)
            if ($LASTEXITCODE -ne 0) {
                throw "SERVER_SEED_BASELINE_FAILED: provider exited with code $LASTEXITCODE. $($output -join ' ')"
            }
            $providerBaseline = (($output -join [Environment]::NewLine) | ConvertFrom-Json)
            if ([int]$providerBaseline.schemaVersion -ne 2 -or
                $null -eq $providerBaseline.PSObject.Properties["signatures"] -or
                [int](Get-StateValue -State $providerBaseline -Name "lookbackDays" -Default -1) -ne $lookbackDays) {
                throw "SERVER_SEED_BASELINE_INVALID: schemaVersion=2, signatures, and matching lookbackDays are required."
            }
        } catch {
            $message = $_.Exception.Message
            Write-Host "[WARN] Source event-log baseline provider failed; seed creation will continue without source signatures. $message"
            return (New-EmptySourceEventLogSeedBaseline -LookbackDays $lookbackDays -WindowStart $windowStartText -CacheStatus "provider-failed" -FailureEvidence $message -Reader "server-provider" -Scope "server-lookback")
        }
        $signatures = @($providerBaseline.signatures | ForEach-Object { [string]$_ } | Where-Object { $_ } | Sort-Object -Unique)
        return [ordered]@{
            schemaVersion = 2
            createdAt = (Get-Date).ToString("o")
            reason = "source-seed"
            reader = "server-provider"
            scope = "server-lookback"
            logDirectory = ""
            lookbackDays = $lookbackDays
            windowStart = [string](Get-StateValue -State $providerBaseline -Name "windowStart" -Default $windowStartText)
            errorCount = [int](Get-StateValue -State $providerBaseline -Name "errorCount" -Default $signatures.Count)
            signatureCount = $signatures.Count
            signatures = $signatures
            durationMs = [int64](Get-StateValue -State $providerBaseline -Name "durationMs" -Default 0)
            cache = [ordered]@{
                status = [string](Get-StateValue -State $providerBaseline -Name "cacheStatus" -Default "provider")
                path = [string](Get-StateValue -State $providerBaseline -Name "cachePath" -Default "")
                sourceKey = [string](Get-StateValue -State $providerBaseline -Name "sourceKey" -Default "")
                segmentCount = [int](Get-StateValue -State $providerBaseline -Name "segmentCount" -Default 0)
            }
            failureEvidence = ""
        }
    }

    $legacyLookback = [string](Get-EnvValue -Name "SOURCE_EVENT_LOG_LOOKBACK_DAYS" -Default "")
    if (-not [string]::IsNullOrWhiteSpace($legacyLookback)) {
        Write-Host "[WARN] SOURCE_EVENT_LOG_LOOKBACK_DAYS is deprecated and ignored for a file source; use SOURCE_EVENT_LOG_BASELINE_ENABLED and SOURCE_EVENT_LOG_BOOTSTRAP_TAIL_BYTES."
    }

    $sourceState = [pscustomobject]@{
        infoBaseKind = "file"
        devBranchInfoBasePath = Get-SourceInfoBasePath
        mainWorktreePath = Get-MainWorktreePath
        stateProjectRoot = Get-MainWorktreePath
    }
    try {
        $readResult = Read-SourceLatestEventLogBaselineWithCache `
            -State $sourceState `
            -BootstrapTailBytes (Get-SourceEventLogBootstrapTailBytes) `
            -BestEffort
    } catch {
        $message = $_.Exception.Message
        $status = if ($message -match "1Cv8\.lgf was not found") { "empty-source-log" } else { "unavailable" }
        Write-Host "[WARN] Source event log baseline could not be read; seed creation will continue without source signatures. $message"
        return (New-EmptySourceEventLogSeedBaseline -WindowStart "" -CacheStatus $status -FailureEvidence $message -Scope "latest-segment")
    }
    $signatures = @($readResult.signatures)
    $failedSegmentCount = [int](Get-StateValue -State $readResult -Name "failedSegmentCount" -Default 0)
    return [ordered]@{
        schemaVersion = 2
        createdAt = (Get-Date).ToString("o")
        reason = "source-seed"
        reader = $readResult.reader
        scope = "latest-segment"
        logDirectory = $readResult.logDirectory
        lookbackDays = $null
        windowStart = ""
        errorCount = $readResult.errorCount
        signatureCount = $signatures.Count
        signatures = $signatures
        durationMs = $readResult.durationMs
        cache = [ordered]@{
            status = $readResult.cacheStatus
            path = $readResult.cachePath
            sourceKey = $readResult.sourceKey
            segmentCount = $readResult.segmentCount
            scanMode = [string](Get-StateValue -State $readResult -Name "scanMode" -Default "")
            scannedBytes = [int64](Get-StateValue -State $readResult -Name "scannedBytes" -Default 0)
            coverage = [string](Get-StateValue -State $readResult -Name "coverage" -Default "")
        }
        failureEvidence = $(if ($failedSegmentCount -gt 0) { "$failedSegmentCount source event-log segment(s) were skipped; see warnings." } else { "" })
    }
}

function Test-BranchSeedArtifactReady {
    param([object]$Manifest)

    if ($null -eq $Manifest -or [string]$Manifest.status -ne "ready") { return $false }
    $paths = Get-BranchSeedPaths
    if ([string]$Manifest.sourceKey -cne $paths.sourceKey) { return $false }
    if ([string]$Manifest.artifactKind -cne $paths.artifactKind) { return $false }
    if (Test-Path -LiteralPath $paths.rebuildMarkerPath -PathType Leaf -ErrorAction SilentlyContinue) { return $false }
    if ((Resolve-Agent1cFullPath -Path ([string]$Manifest.artifactPath)) -cne (Resolve-Agent1cFullPath -Path $paths.artifactPath)) { return $false }
    if (-not (Test-Path -LiteralPath $paths.artifactPath -PathType Leaf -ErrorAction SilentlyContinue)) { return $false }
    if (-not (Test-Path -LiteralPath $paths.baselinePath -PathType Leaf -ErrorAction SilentlyContinue)) { return $false }
    return (Get-Item -LiteralPath $paths.artifactPath).Length -gt 0
}

function Assert-BranchSeedReady {
    param([string]$ExpectedConfigurationFingerprint = "")

    $manifest = Read-BranchSeedManifest
    if ([string]$manifest.status -eq "failed") {
        throw "BRANCH_SEED_FAILED: repeat /itl-sync-master after addressing the recorded failure. Manifest: $((Get-BranchSeedPaths).manifestPath). Error: $($manifest.failureEvidence)"
    }
    if (-not (Test-BranchSeedArtifactReady -Manifest $manifest)) {
        throw "BRANCH_SEED_NOT_READY: run /itl-sync-master. Manifest: $((Get-BranchSeedPaths).manifestPath)"
    }
    if ($ExpectedConfigurationFingerprint -and [string]$manifest.configurationFingerprint -cne $ExpectedConfigurationFingerprint) {
        throw "BRANCH_SEED_INCOMPATIBLE: expected configuration fingerprint $ExpectedConfigurationFingerprint, seed has $($manifest.configurationFingerprint)."
    }
    return $manifest
}

function Invoke-NewBranchSeedCore {
    param(
        [string]$ConfigurationFingerprint,
        [int]$ConfigurationFileCount = 0,
        [switch]$DumpConfigurationFromSeed,
        [string]$SourceGenerationId = "",
        [switch]$IncrementalFromCurrentExport
    )

    $paths = Get-BranchSeedPaths
    $writerIntent = Open-BranchSeedWriterIntent
    $lease = $null
    $syncId = [guid]::NewGuid().ToString("N")
    $startedAt = (Get-Date).ToString("o")
    $kind = Get-InfoBaseKind
    $provider = $null
    try {
        Set-RunStage -Stage "seed.prepare" -Detail "Preparing the branch seed rebuild"
        New-Item -ItemType Directory -Force -Path $paths.root | Out-Null
        Write-Utf8Text -Path $paths.rebuildMarkerPath -Value (([ordered]@{
            schemaVersion = 1
            status = "rebuilding"
            syncId = $syncId
            sourceKey = $paths.sourceKey
            startedAt = $startedAt
        } | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
        $lease = Open-BranchSeedLease -Mode write
        Write-BranchSeedManifest -Manifest ([ordered]@{
            schemaVersion = 1
            status = "rebuilding"
            sourceKey = $paths.sourceKey
            syncId = $syncId
            artifactKind = $paths.artifactKind
            artifactPath = $paths.artifactPath
            configurationFingerprint = $ConfigurationFingerprint
            configurationFileCount = $ConfigurationFileCount
            baselinePath = $paths.baselinePath
            baselineHash = ""
            baselineCount = 0
            startedAt = $startedAt
            completedAt = ""
            failedAt = ""
            failureEvidence = ""
        })

        if (Test-Path -LiteralPath $paths.artifactPath -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $paths.artifactPath -Force
        }
        if ($kind -eq "file") {
            Remove-BranchSeedFileRuntimeSidecars -ArtifactPath $paths.artifactPath
        }
        $artifactParent = Split-Path -Parent $paths.artifactPath
        New-Item -ItemType Directory -Force -Path $artifactParent | Out-Null

        $baseline = Get-SourceEventLogSeedBaseline
        Write-Utf8Text -Path $paths.baselinePath -Value (($baseline | ConvertTo-Json -Depth 8) + [Environment]::NewLine)

        Set-RunStage -Stage "seed.copy-artifact" -Detail "Copying the source infobase into the branch seed"
        if ($kind -eq "file") {
            $sourceInfoBasePath = Resolve-InfoBasePath (Get-SourceInfoBasePath)
            $sourceArtifact = Join-Path $sourceInfoBasePath "1Cv8.1CD"
            if (-not (Test-Path -LiteralPath $sourceArtifact -PathType Leaf)) {
                throw "BRANCH_SEED_SOURCE_ARTIFACT_MISSING: $sourceArtifact"
            }
            Copy-Item -LiteralPath $sourceArtifact -Destination $paths.artifactPath
            Copy-BranchSeedFileDoNotCopyMarker `
                -SourceInfoBasePath $sourceInfoBasePath `
                -DestinationInfoBasePath $artifactParent
        } else {
            $provider = Get-BranchSeedServerProviderCapabilities
            Invoke-Designer `
                -InfoBasePath (Get-SourceInfoBasePath) `
                -InfoBaseKind "server" `
                -DesignerArgs @("/DumpIB", $paths.artifactPath) | Out-Null
        }
        if (-not (Test-Path -LiteralPath $paths.artifactPath -PathType Leaf) -or (Get-Item -LiteralPath $paths.artifactPath).Length -le 0) {
            throw "BRANCH_SEED_ARTIFACT_EMPTY: $($paths.artifactPath)"
        }

        if ($kind -eq "file") {
            Set-RunStage -Stage "seed.disconnect-repository" -Detail "Disconnecting the branch seed copy from the 1C repository"
            Disconnect-BranchSeedFileFromRepository -ArtifactPath $paths.artifactPath
        }

        if ($DumpConfigurationFromSeed -and $kind -eq "file") {
            Set-RunStage -Stage "seed.dump-config" -Detail "Dumping the configuration from the rebuilt branch seed"
            $seedInfoBasePath = Split-Path -Parent $paths.artifactPath
            $dumpArguments = @{ InfoBasePath = $seedInfoBasePath; InfoBaseKind = "file" }
            if ($IncrementalFromCurrentExport) { $dumpArguments.IncrementalFromCurrentExport = $true }
            try {
                $dumpResult = Dump-ConfigToFilesFromInfoBase @dumpArguments
            } catch {
                $incrementalFailure = $_.Exception.Message
                $invalidContents = $_.Exception.InnerException -is [IO.InvalidDataException]
                if (-not $IncrementalFromCurrentExport -or
                    (-not $invalidContents -and $incrementalFailure -match 'TIMEOUT|STALL|cleanup|rollback')) {
                    throw
                }
                Write-Warning "BRANCH_SEED_INCREMENTAL_DUMP_FALLBACK: $incrementalFailure"
                $dumpResult = Dump-ConfigToFilesFromInfoBase -InfoBasePath $seedInfoBasePath -InfoBaseKind "file" -ValidateContentsAfterDump
            }
            Set-RunStage -Stage "seed.fingerprint" -Detail "Calculating the rebuilt branch seed fingerprint"
            # The native dump and its authoritative commit need the same Git filter.
            Ensure-OneCSourceGitAttributes | Out-Null
            $configSource = Get-ConfigSourceFingerprint -ExportPath $dumpResult.exportPath -AuthoritativeExport
            if ($ConfigurationFingerprint -and $configSource.fingerprint -cne $ConfigurationFingerprint) {
                throw "BRANCH_SEED_CONFIGURATION_MISMATCH: source fingerprint $ConfigurationFingerprint differs from the copied seed fingerprint $($configSource.fingerprint)."
            }
            $ConfigurationFingerprint = $configSource.fingerprint
            $ConfigurationFileCount = $configSource.fileCount
            Remove-BranchSeedFileRuntimeSidecars -ArtifactPath $paths.artifactPath
        }

        $baselineHash = Get-StringSha256 -Value ((@($baseline.signatures) -join "`n"))
        Set-RunStage -Stage "seed.hash-artifact" -Detail "Hashing the rebuilt branch seed artifact"
        $artifactSha256 = (Get-FileHash -LiteralPath $paths.artifactPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $artifactBytes = (Get-Item -LiteralPath $paths.artifactPath).Length
        Set-RunTimingCounter -Name "artifactBytes" -Value ([long]$artifactBytes)
        Set-RunStage -Stage "seed.finalize" -Detail "Publishing the rebuilt branch seed manifest"
        $completedAt = (Get-Date).ToString("o")
        Write-BranchSeedManifest -Manifest ([ordered]@{
            schemaVersion = 1
            status = "ready"
            sourceKey = $paths.sourceKey
            syncId = $syncId
            artifactKind = $paths.artifactKind
            artifactPath = $paths.artifactPath
            artifactSha256 = $artifactSha256
            artifactBytes = $artifactBytes
            configurationFingerprint = $ConfigurationFingerprint
            configurationFileCount = $ConfigurationFileCount
            sourceGenerationId = $SourceGenerationId
            baselinePath = $paths.baselinePath
            baselineHash = $baselineHash
            baselineCount = @($baseline.signatures).Count
            baselineErrorCount = [int]$baseline.errorCount
            baselineReader = [string]$baseline.reader
            baselineFailureEvidence = [string]$baseline.failureEvidence
            providerSchemaVersion = $(if ($provider) { 2 } else { 0 })
            providerCapabilities = $(if ($provider) { @($provider.capabilities) } else { @() })
            startedAt = $startedAt
            completedAt = $completedAt
            failedAt = ""
            failureEvidence = ""
        })
        Remove-Item -LiteralPath $paths.rebuildMarkerPath -Force -ErrorAction SilentlyContinue
        Set-RunStage -Stage "seed.complete" -Detail "Branch seed rebuild completed"
        return (Read-BranchSeedManifest)
    } catch {
        $failure = $_.Exception.Message
        if ($null -ne $lease -and (Test-Path -LiteralPath $paths.artifactPath -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $paths.artifactPath -Force -ErrorAction SilentlyContinue
        }
        if ($kind -eq "file") {
            try {
                Remove-BranchSeedFileRuntimeSidecars -ArtifactPath $paths.artifactPath
            } catch {}
        }
        Write-BranchSeedManifest -Manifest ([ordered]@{
            schemaVersion = 1
            status = "failed"
            sourceKey = $paths.sourceKey
            syncId = $syncId
            artifactKind = $paths.artifactKind
            artifactPath = $paths.artifactPath
            configurationFingerprint = $ConfigurationFingerprint
            configurationFileCount = $ConfigurationFileCount
            baselinePath = $paths.baselinePath
            baselineHash = ""
            baselineCount = 0
            startedAt = $startedAt
            completedAt = ""
            failedAt = (Get-Date).ToString("o")
            failureEvidence = $failure
        })
        Remove-Item -LiteralPath $paths.rebuildMarkerPath -Force -ErrorAction SilentlyContinue
        throw
    } finally {
        if ($null -ne $lease) { $lease.Dispose() }
        $writerIntent.Dispose()
    }
}

function New-BranchSeed {
    param(
        [string]$ConfigurationFingerprint,
        [int]$ConfigurationFileCount = 0,
        [switch]$DumpConfigurationFromSeed,
        [string]$SourceGenerationId = "",
        [switch]$IncrementalFromCurrentExport
    )

    $arguments = @{}
    foreach ($entry in $PSBoundParameters.GetEnumerator()) { $arguments[$entry.Key] = $entry.Value }
    return Invoke-WithRunStatusHeartbeat {
        Invoke-NewBranchSeedCore @arguments
    }
}

function Ensure-BranchSeed {
    param(
        [ValidateSet("EnsureCompatible", "Rebuild")]
        [string]$Policy,
        [string]$ConfigurationFingerprint,
        [int]$ConfigurationFileCount = 0,
        [string]$SourceGenerationId = "",
        [switch]$IncrementalFromCurrentExport
    )

    if ($Policy -eq "EnsureCompatible") {
        $existing = Read-BranchSeedManifest -AllowMissing
        if ($null -ne $existing -and [string]$existing.status -eq "failed") {
            throw "BRANCH_SEED_FAILED: explicit /itl-sync-master is required to recover the seed. Error: $($existing.failureEvidence)"
        }
        if ((Test-BranchSeedArtifactReady -Manifest $existing) -and [string]$existing.configurationFingerprint -ceq $ConfigurationFingerprint) {
            Write-Host "Compatible branch seed reused: $($existing.artifactPath)"
            if ($SourceGenerationId -and [string](Get-StateValue -State $existing -Name "sourceGenerationId" -Default "") -cne $SourceGenerationId) {
                return (Set-BranchSeedSourceGenerationId -Manifest $existing -SourceGenerationId $SourceGenerationId)
            }
            return $existing
        }
    }
    $buildArguments = @{
        ConfigurationFingerprint = $ConfigurationFingerprint
        ConfigurationFileCount = $ConfigurationFileCount
        DumpConfigurationFromSeed = (Get-InfoBaseKind) -eq "file"
    }
    if ($SourceGenerationId) { $buildArguments.SourceGenerationId = $SourceGenerationId }
    if ($IncrementalFromCurrentExport) { $buildArguments.IncrementalFromCurrentExport = $true }
    return (New-BranchSeed @buildArguments)
}

function Restore-DevBranchFromSeed {
    param(
        [string]$DevBranchName,
        [string]$DevBranchInfoBasePath,
        [object]$ExistingLease = $null
    )

    $lease = if ($null -ne $ExistingLease) { $ExistingLease } else { Open-BranchSeedLease -Mode read }
    $ownsLease = $null -eq $ExistingLease
    try {
        $manifest = Assert-BranchSeedReady
        if ((Get-InfoBaseKind) -eq "file") {
            if (Test-Path -LiteralPath $DevBranchInfoBasePath -ErrorAction SilentlyContinue) {
                throw "Development branch infobase path already exists: $DevBranchInfoBasePath"
            }
            New-Item -ItemType Directory -Force -Path $DevBranchInfoBasePath | Out-Null
            Copy-Item -LiteralPath ([string]$manifest.artifactPath) -Destination (Join-Path $DevBranchInfoBasePath "1Cv8.1CD")
            Copy-BranchSeedFileDoNotCopyMarker `
                -SourceInfoBasePath (Split-Path -Parent ([string]$manifest.artifactPath)) `
                -DestinationInfoBasePath $DevBranchInfoBasePath
        } else {
            $provider = Get-BranchSeedServerProviderCapabilities
            & powershell -NoProfile -ExecutionPolicy Bypass -File $provider.path `
                -Operation "restore-seed" `
                -ProjectRoot $script:ProjectRoot `
                -DevBranchName $DevBranchName `
                -SeedArtifactPath ([string]$manifest.artifactPath) `
                -DevBranchInfoBasePath $DevBranchInfoBasePath
            if ($LASTEXITCODE -ne 0) {
                throw "Server seed restore provider failed with exit code $LASTEXITCODE."
            }
        }
        return $manifest
    } finally {
        if ($ownsLease) { $lease.Dispose() }
    }
}
