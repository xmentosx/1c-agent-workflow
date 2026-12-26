function Get-VanessaInstallRoot {
    $currentRelative = ".agent-1c/tools/va"
    $value = Get-Setting -EnvName "VANESSA_AUTOMATION_ROOT" -ConfigName "vanessaAutomation.installRoot" -Default $currentRelative
    $resolved = Resolve-ProjectPath ([string]$value)
    if (-not (Test-ItlPathUnderManagedProjectTools -Path $resolved)) {
        return $resolved
    }

    $entry = Get-WorkflowDependencyEntry -Name "vanessaAutomation"
    $version = [string](Get-ConfigValueFromObject -Object $entry -Path "compatibilityVersion" -Default (Get-ConfigValueFromObject -Object $entry -Path "version" -Default ""))
    $downstreamRevision = [string](Get-ConfigValueFromObject -Object $entry -Path "downstreamRevision" -Default "")
    $epfSha256 = [string](Get-ConfigValueFromObject -Object $entry -Path "epfSha256" -Default "")
    if (-not $version -or -not $downstreamRevision -or -not $epfSha256) {
        throw "Vanessa Automation cache identity requires compatibilityVersion/version, downstreamRevision, and epfSha256 in .agent-1c/dependency-lock.json."
    }
    return (Get-ItlSharedArtifactDirectory -Family "vanessa-automation" -Version "$version-$downstreamRevision" -Sha256 $epfSha256)
}

function Get-VanessaConfiguredFeaturesPath {
    $value = Get-Setting -EnvName "VANESSA_FEATURES_PATH" -ConfigName "vanessaAutomation.featuresPath" -Default (Get-ConfigValue -Path "testsPath" -Default "tests/features")
    return [string]$value
}

function Get-VanessaVerificationFeaturesPath {
    if ($script:ActiveAuxiliaryVanessaContext -and $script:ActiveAuxiliaryVanessaContext.featuresPath) {
        return [string]$script:ActiveAuxiliaryVanessaContext.featuresPath
    }
    return (Get-VanessaConfiguredFeaturesPath)
}

function Get-VanessaFeaturesPath {
    if ($script:ActiveAuxiliaryVanessaContext -and $script:ActiveAuxiliaryVanessaContext.featuresPath) {
        return [string]$script:ActiveAuxiliaryVanessaContext.featuresPath
    }
    if ($VanessaFeaturePath) {
        return $VanessaFeaturePath
    }

    return (Get-VanessaConfiguredFeaturesPath)
}

function Get-VanessaReportsPath {
    if ($script:ActiveAuxiliaryVanessaContext -and $script:ActiveAuxiliaryVanessaContext.reportsPath) {
        return [string]$script:ActiveAuxiliaryVanessaContext.reportsPath
    }
    $value = Get-Setting -EnvName "VANESSA_REPORTS_PATH" -ConfigName "vanessaAutomation.reportsPath" -Default (Get-ConfigValue -Path "testResultsPath" -Default "build/test-results/vanessa")
    return [string]$value
}

function Find-VanessaAutomationEpf {
    param([string]$Root)

    if (-not $Root -or -not (Test-Path -LiteralPath $Root -ErrorAction SilentlyContinue)) {
        return ""
    }

    if (Test-Path -LiteralPath $Root -PathType Leaf -ErrorAction SilentlyContinue) {
        if ($Root -like "*.epf") {
            return [System.IO.Path]::GetFullPath($Root)
        }
        return ""
    }

    $candidates = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter "*.epf" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "vanessa|automation|single" } |
        Sort-Object @{ Expression = { if ($_.Name -match "single") { 0 } else { 1 } } }, FullName)
    if ($candidates.Count -gt 0) {
        return $candidates[0].FullName
    }

    $fallback = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter "*.epf" -ErrorAction SilentlyContinue | Sort-Object FullName)
    if ($fallback.Count -gt 0) {
        return $fallback[0].FullName
    }

    return ""
}

function Get-VanessaAutomationConfiguredEpfPath {
    param([switch]$IncludeManagedProjectTools)

    $configured = Get-Setting -EnvName "VANESSA_AUTOMATION_EPF" -ConfigName "vanessaAutomation.epfPath"
    if ($configured) {
        $path = [Environment]::ExpandEnvironmentVariables(([string]$configured).Trim())
        if (-not [System.IO.Path]::IsPathRooted($path)) {
            $path = Resolve-ProjectPath $path
        }
        $resolvedPath = Resolve-Agent1cFullPath -Path $path
        $isWorkflowManaged = (Test-ItlPathUnderManagedProjectTools -Path $resolvedPath) -or (Test-ItlPathUnderSharedArtifactCache -Path $resolvedPath)
        if (($IncludeManagedProjectTools -or -not $isWorkflowManaged) -and
            (Test-Path -LiteralPath $resolvedPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            return $resolvedPath
        }
    }

    return ""
}

function Get-VanessaAutomationEpfPath {
    $cached = Find-VanessaAutomationEpf -Root (Get-VanessaInstallRoot)
    if ($cached) {
        return $cached
    }

    $configured = Get-VanessaAutomationConfiguredEpfPath
    if ($configured) {
        return $configured
    }

    return ""
}

function Get-VanessaAutomationCacheRoot {
    return (Join-Path (Get-ItlSharedArtifactCacheRoot) "vanessa-automation")
}

function Get-VanessaAutomationCacheEntry {
    param([string]$Path)
    # Returns the shared cache entry <revision>\<epf sha256> that contains Path.
    if (-not $Path) { return "" }
    try {
        $familyRoot = (Resolve-Agent1cFullPath -Path (Get-VanessaAutomationCacheRoot)).TrimEnd("\", "/")
        $resolved = Resolve-Agent1cFullPath -Path $Path
    } catch {
        return ""
    }
    if (-not $resolved.StartsWith(($familyRoot + "\"), [StringComparison]::OrdinalIgnoreCase)) { return "" }
    $segments = $resolved.Substring($familyRoot.Length + 1).Split("\")
    if ($segments.Count -lt 2 -or $segments[0].StartsWith(".") -or $segments[1] -cnotmatch '^[a-f0-9]{64}$') { return "" }
    return (Join-Path (Join-Path $familyRoot $segments[0]) $segments[1])
}

function Invoke-VanessaAutomationCacheRetention {
    param(
        [string]$CacheRoot = (Get-VanessaAutomationCacheRoot),
        [string]$KeepRoot = "",
        [int]$UnusedDays = 30
    )

    # Projects on this machine may pin other revisions; each use refreshes the
    # entry's write time, so only revisions no project used for UnusedDays go.
    $nowUtc = [DateTime]::UtcNow
    $keep = Get-VanessaAutomationCacheEntry -Path $KeepRoot
    foreach ($revision in @(Get-ChildItem -LiteralPath $CacheRoot -Directory -Force -ErrorAction Stop)) {
        if ($revision.Name.StartsWith(".") -or ($revision.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        foreach ($entry in @(Get-ChildItem -LiteralPath $revision.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry.Name -cmatch '^\.retire-[a-f0-9]{32}$') {
                [void](Remove-ItlSharedArtifactRetiredEntry -Path $entry.FullName)
            } elseif ($entry.Name -cmatch '^[a-f0-9]{64}$' -and $entry.FullName.TrimEnd("\", "/") -ine $keep -and
                $entry.LastWriteTimeUtc -lt $nowUtc.AddDays(-$UnusedDays)) {
                [void](Remove-ItlSharedArtifactEntry -Path $entry.FullName)
            }
        }
        # An installer creates the revision directory just before publishing
        # into it, so only a revision emptied by an earlier run is removed.
        try {
            $revisionItem = Get-Item -LiteralPath $revision.FullName -Force -ErrorAction Stop
            if ($revisionItem.LastWriteTimeUtc -lt $nowUtc.AddDays(-1) -and
                @(Get-ChildItem -LiteralPath $revision.FullName -Force -ErrorAction Stop).Count -eq 0) {
                [IO.Directory]::Delete($revision.FullName, $false)
            }
        } catch { }
    }
}

function Invoke-VanessaAutomationCacheMaintenance {
    param([string]$KeepRoot)
    try { Invoke-VanessaAutomationCacheRetention -KeepRoot $KeepRoot } catch { }
}

function Ensure-VanessaAutomationReady {
    # Retention may have removed an idle revision; the pinned install restores it.
    $state = Get-VanessaAutomationState
    if ($state.ready) { return $state }
    Write-Host "Vanessa Automation EPF is missing; installing it first."
    Install-VanessaAutomation | Out-Null
    $state = Get-VanessaAutomationState
    if (-not $state.ready) { throw "Vanessa Automation is not installed: $($state.message) Run install-vanessa-automation and repeat the original operation." }
    return $state
}

function Get-VanessaAutomationState {
    $epfPath = Get-VanessaAutomationEpfPath
    $entry = Get-WorkflowDependencyEntry -Name "vanessaAutomation"
    $version = [string](Get-ConfigValueFromObject -Object $entry -Path "compatibilityVersion" -Default (Get-ConfigValueFromObject -Object $entry -Path "version" -Default ""))
    $downstreamRevision = [string](Get-ConfigValueFromObject -Object $entry -Path "downstreamRevision" -Default "")
    $archiveSha256 = ([string](Get-ConfigValueFromObject -Object $entry -Path "sha256" -Default "")).ToLowerInvariant()
    $expectedEpfSha256 = ([string](Get-ConfigValueFromObject -Object $entry -Path "epfSha256" -Default "")).ToLowerInvariant()
    if ($epfPath -and (Test-Path -LiteralPath $epfPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        $epfSha256 = (Get-FileHash -LiteralPath $epfPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($expectedEpfSha256 -and $epfSha256 -cne $expectedEpfSha256) {
            return [pscustomobject]@{
                ready = $false
                epfPath = $epfPath
                version = $version
                downstreamRevision = $downstreamRevision
                archiveSha256 = $archiveSha256
                epfSha256 = $epfSha256
                expectedEpfSha256 = $expectedEpfSha256
                message = "Vanessa Automation EPF SHA256 does not match the workflow pin."
            }
        }
        $cacheEntry = Get-VanessaAutomationCacheEntry -Path $epfPath
        if ($cacheEntry) { Set-ItlSharedArtifactLastUsed -Path $cacheEntry }
        return [pscustomobject]@{
            ready = $true
            epfPath = $epfPath
            version = $version
            downstreamRevision = $downstreamRevision
            archiveSha256 = $archiveSha256
            epfSha256 = $epfSha256
            expectedEpfSha256 = $expectedEpfSha256
            message = "Vanessa Automation EPF found."
        }
    }

    return [pscustomobject]@{
        ready = $false
        epfPath = ""
        version = $version
        downstreamRevision = $downstreamRevision
        archiveSha256 = $archiveSha256
        epfSha256 = ""
        expectedEpfSha256 = $expectedEpfSha256
        message = "Vanessa Automation EPF was not found. Run install-vanessa-automation."
    }
}

function Get-VanessaAutomationPinnedEntry {
    $entry = Get-WorkflowDependencyEntry -Name "vanessaAutomation"
    if ($null -eq $entry) {
        throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: vanessaAutomation is missing from .agent-1c/dependency-lock.json."
    }

    foreach ($field in @("compatibilityVersion", "downstreamRevision", "assetName", "url", "sha256", "epfSha256", "manifestSha256", "patchSha256", "upstreamCommit")) {
        if ([string]::IsNullOrWhiteSpace([string](Get-ConfigValueFromObject -Object $entry -Path $field -Default ""))) {
            throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: vanessaAutomation.$field is missing from .agent-1c/dependency-lock.json."
        }
    }
    foreach ($field in @("sha256", "epfSha256", "manifestSha256", "patchSha256")) {
        if ([string](Get-ConfigValueFromObject -Object $entry -Path $field -Default "") -notmatch '^[a-fA-F0-9]{64}$') {
            throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: vanessaAutomation.$field is not a SHA-256 value."
        }
    }
    if ([string](Get-ConfigValueFromObject -Object $entry -Path "upstreamCommit" -Default "") -notmatch '^[a-fA-F0-9]{40}$') {
        throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: vanessaAutomation.upstreamCommit is not a full Git commit."
    }
    $version = [string](Get-ConfigValueFromObject -Object $entry -Path "version" -Default "")
    $compatibilityVersion = [string](Get-ConfigValueFromObject -Object $entry -Path "compatibilityVersion" -Default "")
    if ($version -and $version -cne $compatibilityVersion) {
        throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: version '$version' differs from compatibilityVersion '$compatibilityVersion'."
    }
    return $entry
}

function Get-VanessaAutomationDownloadInfo {
    $entry = Get-VanessaAutomationPinnedEntry
    $sourceBuild = Get-EnvValue -Name "ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE"
    $legacyOverride = Get-EnvValue -Name "VANESSA_AUTOMATION_ARCHIVE_URL"
    $override = $(if ($sourceBuild) { [string]$sourceBuild } else { [string]$legacyOverride })
    if ($sourceBuild -and -not (Test-Path -LiteralPath (ConvertFrom-FileUri -Value $override) -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "ITL_VANESSA_SOURCE_BUILD_NOT_FOUND: $override"
    }
    return [pscustomobject]@{
        url = $(if ($override) { $override } else { [string]$entry.url })
        version = [string]$entry.compatibilityVersion
        compatibilityVersion = [string]$entry.compatibilityVersion
        downstreamRevision = [string]$entry.downstreamRevision
        assetName = [string]$entry.assetName
        expectedSha256 = ([string]$entry.sha256).ToLowerInvariant()
        expectedEpfSha256 = ([string]$entry.epfSha256).ToLowerInvariant()
        source = $(if ($sourceBuild) { "source-build override" } elseif ($legacyOverride) { "archive URL override" } else { "workflow-pinned" })
    }
}

function Assert-VanessaSourceBuildArchiveMatchesActivePin {
    $sourceBuild = Get-EnvValue -Name "ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE"
    if (-not $sourceBuild) {
        return
    }

    $downloadInfo = Get-VanessaAutomationDownloadInfo
    $sourcePath = ConvertFrom-FileUri -Value ([string]$sourceBuild)
    $actualSha256 = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -cne ([string]$downloadInfo.expectedSha256).ToLowerInvariant()) {
        throw "ITL_VANESSA_SOURCE_BUILD_SHA_MISMATCH: source-build archive does not match the active project pin. Expected $($downloadInfo.expectedSha256), got $actualSha256. Install or update the workflow lock before starting Vanessa."
    }
}

function Sync-VanessaAutomationDependencyLock {
    $entry = Get-WorkflowDependencyEntry -Name vanessaAutomation
    if ($null -eq $entry) { throw 'ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: selected vanessaAutomation is absent.' }
    Update-DependencyLockEntry -Name vanessaAutomation -Values (ConvertTo-Agent1cHashtable -Object $entry)
    return $true
}

function Get-VanessaCacheDirectory {
    return (Join-Path (Get-Agent1cTempRoot) "1c-agent-workflow\vanessa-automation")
}

function Save-VanessaAutomationArchive {
    param([object]$DownloadInfo)

    $cacheDir = Get-VanessaCacheDirectory
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $archivePath = Join-Path $cacheDir ("vanessa-automation-single-" + [guid]::NewGuid().ToString("N") + ".zip")
    $source = [string]$DownloadInfo.url
    $expected = ([string](Get-ConfigValueFromObject -Object $DownloadInfo -Path "expectedSha256" -Default "")).ToLowerInvariant()
    if ($expected -notmatch '^[a-f0-9]{64}$') {
        throw "ITL_VANESSA_WORKFLOW_PIN_INCOMPLETE: expected archive SHA256 is empty or invalid."
    }

    Write-Host "Vanessa Automation archive source: $source"
    [void](Invoke-ItlImmutableFileAcquire -Source (ConvertFrom-FileUri -Value $source) -DestinationPath $archivePath -ExpectedSha256 $expected -Label "Vanessa Automation archive")

    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $archivePath).Hash.ToLowerInvariant()
    Write-Host "Vanessa Automation archive SHA256: $hash"

    if ($hash -cne $expected) {
        throw "Vanessa Automation archive SHA256 mismatch. Expected $expected, got $hash."
    }
    Write-Host "Vanessa Automation archive hash matches the workflow pin."

    return $archivePath
}

function Expand-VanessaAutomationArchiveContents {
    param(
        [Parameter(Mandatory = $true)][string]$ArchivePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    New-Item -ItemType Directory -Force -Path $DestinationPath | Out-Null

    $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        $selected = [ordered]@{
            "vanessa-automation-single.epf" = "vanessa.epf"
            "LICENSE" = "LICENSE"
            "ITL-NOTICE.txt" = "ITL-NOTICE.txt"
            "ITL-PROVENANCE.json" = "ITL-PROVENANCE.json"
        }
        $epfPath = ""
        foreach ($sourceName in $selected.Keys) {
            $matches = @($archive.Entries | Where-Object {
                ([string]$_.FullName).Replace("\", "/").TrimStart("/") -ceq $sourceName
            })
            if ($sourceName -eq "vanessa-automation-single.epf" -and $matches.Count -ne 1) {
                throw "Downloaded Vanessa Automation archive must contain exactly one root vanessa-automation-single.epf entry."
            }
            if ($matches.Count -eq 0) {
                continue
            }
            if ($matches.Count -gt 1) {
                throw "Downloaded Vanessa Automation archive contains duplicate root entry: $sourceName"
            }

            $targetPath = Join-Path $DestinationPath ([string]$selected[$sourceName])
            $inputStream = $null
            $outputStream = $null
            try {
                $inputStream = $matches[0].Open()
                $outputStream = [System.IO.File]::Open($targetPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $inputStream.CopyTo($outputStream)
            } finally {
                if ($null -ne $outputStream) { $outputStream.Dispose() }
                if ($null -ne $inputStream) { $inputStream.Dispose() }
            }
            if ($sourceName -eq "vanessa-automation-single.epf") {
                $epfPath = $targetPath
            }
        }
        return $epfPath
    } finally {
        $archive.Dispose()
    }
}

function Expand-VanessaAutomationArchive {
    param(
        [string]$ArchivePath,
        [string]$InstallRoot,
        [Parameter(Mandatory = $true)][string]$ExpectedEpfSha256
    )

    $existingEpf = Find-VanessaAutomationEpf -Root $InstallRoot
    if ($existingEpf) {
        $existingHash = (Get-FileHash -LiteralPath $existingEpf -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($existingHash -ceq $ExpectedEpfSha256.ToLowerInvariant()) {
            Write-Host "Vanessa Automation EPF already matches the workflow pin: $existingEpf"
            return $existingEpf
        }
    }

    if (-not $existingEpf -and (Test-Path -LiteralPath $InstallRoot -ErrorAction SilentlyContinue)) {
        $children = @(Get-ChildItem -LiteralPath $InstallRoot -Force -ErrorAction SilentlyContinue)
        if ($children.Count -gt 0) {
            throw "Vanessa Automation install root already exists but does not contain an EPF: $InstallRoot"
        }
    }

    $transaction = Initialize-Agent1cProjectTransactionSlot -Kind "v" -Target $InstallRoot
    $stageRoot = $transaction.stage
    $rollbackRoot = $transaction.backup
    $movedExisting = $false
    try {
        $candidateEpf = Expand-VanessaAutomationArchiveContents -ArchivePath $ArchivePath -DestinationPath $stageRoot
        if (-not $candidateEpf) {
            throw "Downloaded Vanessa Automation archive did not contain a usable EPF."
        }
        $candidateHash = (Get-FileHash -LiteralPath $candidateEpf -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($candidateHash -cne $ExpectedEpfSha256.ToLowerInvariant()) {
            throw "Vanessa Automation EPF SHA256 mismatch. Expected $ExpectedEpfSha256, got $candidateHash."
        }
        if (Test-Path -LiteralPath $InstallRoot) {
            Move-Item -LiteralPath $InstallRoot -Destination $rollbackRoot
            $movedExisting = $true
            Write-Agent1cProjectTransactionState -Paths $transaction -Kind "v" -Phase "target-backed-up" -Target $InstallRoot
        }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $InstallRoot) | Out-Null
        Move-Item -LiteralPath $stageRoot -Destination $InstallRoot
        Write-Agent1cProjectTransactionState -Paths $transaction -Kind "v" -Phase "installed" -Target $InstallRoot
        $epfPath = Find-VanessaAutomationEpf -Root $InstallRoot
        $installedHash = $(if ($epfPath) { (Get-FileHash -LiteralPath $epfPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { "" })
        if (-not $epfPath -or $installedHash -cne $ExpectedEpfSha256.ToLowerInvariant()) {
            throw "Installed Vanessa Automation EPF did not preserve the workflow-pinned SHA256."
        }
        Complete-Agent1cProjectTransactionSlot -Paths $transaction
        $movedExisting = $false
        return $epfPath
    } catch {
        if ($movedExisting) {
            if (Test-Path -LiteralPath $InstallRoot) {
                Remove-Item -LiteralPath $InstallRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $rollbackRoot) {
                Move-Item -LiteralPath $rollbackRoot -Destination $InstallRoot
            }
        }
        Complete-Agent1cProjectTransactionSlot -Paths $transaction
        throw
    }
}

function Save-VanessaAutomationSettingsToDotEnv {
    param(
        [string]$EpfPath,
        [string]$Version = "",
        [string]$DownstreamRevision = ""
    )

    $featuresPath = Get-VanessaFeaturesPath
    $reportsPath = Get-VanessaReportsPath
    New-Item -ItemType Directory -Force -Path (Resolve-ProjectPath $featuresPath) | Out-Null
    New-Item -ItemType Directory -Force -Path (Resolve-ProjectPath $reportsPath) | Out-Null

    Set-DotEnvValues -Values @{
        VANESSA_AUTOMATION_EPF = $EpfPath
        VANESSA_AUTOMATION_VERSION = $Version
        VANESSA_AUTOMATION_DOWNSTREAM_REVISION = $DownstreamRevision
        VANESSA_FEATURES_PATH = $featuresPath
        VANESSA_REPORTS_PATH = $reportsPath
    }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    Write-Host "Vanessa Automation settings saved to .dev.env"
}

function Install-VanessaAutomation {
    Write-Section "Install Vanessa Automation"

    $downloadInfo = Get-VanessaAutomationDownloadInfo
    # One update-workflow run hashes the shared EPF once per exact pin and path.
    $pin = Get-WorkflowDependencyEntry -Name "vanessaAutomation"
    $runEntry = Get-WorkflowUpdateRunSharedEntry -Kind 'vanessa-automation-epf' -Identity ([ordered]@{
        pin = [ordered]@{ version = [string](Get-ConfigValueFromObject $pin 'version' ''); compatibilityVersion = [string](Get-ConfigValueFromObject $pin 'compatibilityVersion' '')
            downstreamRevision = [string](Get-ConfigValueFromObject $pin 'downstreamRevision' ''); sha256 = [string](Get-ConfigValueFromObject $pin 'sha256' '')
            epfSha256 = [string](Get-ConfigValueFromObject $pin 'epfSha256' '') }
        epfPath = [string](Get-VanessaAutomationEpfPath) })
    if ($null -ne $runEntry -and $runEntry.ContainsKey('readyState')) {
        $state = $runEntry['readyState']
        Write-Host "Vanessa Automation EPF verified earlier in this update run."
    } else {
        $state = Get-VanessaAutomationState
        if ($null -ne $runEntry -and $state.ready) { $runEntry['readyState'] = $state }
    }
    if ($state.ready) {
        Write-Host "Vanessa Automation is already installed: $($state.epfPath)"
        Save-VanessaAutomationSettingsToDotEnv -EpfPath $state.epfPath -Version $downloadInfo.compatibilityVersion -DownstreamRevision $downloadInfo.downstreamRevision
        Invoke-VanessaAutomationCacheMaintenance -KeepRoot $state.epfPath
        return
    }

    $installRoot = Get-VanessaInstallRoot
    $legacyEpf = Get-VanessaAutomationConfiguredEpfPath -IncludeManagedProjectTools
    if ($legacyEpf -and (Test-ItlPathUnderManagedProjectTools -Path $legacyEpf)) {
        $legacyHash = (Get-FileHash -LiteralPath $legacyEpf -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($legacyHash -ceq ([string]$downloadInfo.expectedEpfSha256).ToLowerInvariant()) {
            $cachedEpf = Join-Path $installRoot "vanessa.epf"
            [void](Invoke-ItlImmutableFileAcquire -Source $legacyEpf -DestinationPath $cachedEpf -ExpectedSha256 $legacyHash -Label "Vanessa Automation EPF")
            Save-VanessaAutomationSettingsToDotEnv -EpfPath $cachedEpf -Version $downloadInfo.compatibilityVersion -DownstreamRevision $downloadInfo.downstreamRevision
            Write-Host "Vanessa Automation EPF imported into the immutable cache: $cachedEpf"
            Invoke-VanessaAutomationCacheMaintenance -KeepRoot $cachedEpf
            return
        }
    }

    Write-Host "Vanessa Automation install root: $installRoot"
    Write-Host "Vanessa Automation download metadata source: $($downloadInfo.source)"
    # The verified download is only a transfer buffer: the immutable install
    # root keeps the extracted EPF, so a per-install archive must not pile up.
    $archivePath = Save-VanessaAutomationArchive -DownloadInfo $downloadInfo
    try {
        $epfPath = Expand-VanessaAutomationArchive -ArchivePath $archivePath -InstallRoot $installRoot -ExpectedEpfSha256 $downloadInfo.expectedEpfSha256
    } finally {
        Remove-Item -LiteralPath $archivePath -Force -ErrorAction SilentlyContinue
    }
    Save-VanessaAutomationSettingsToDotEnv -EpfPath $epfPath -Version $downloadInfo.compatibilityVersion -DownstreamRevision $downloadInfo.downstreamRevision
    Write-Host "Vanessa Automation EPF: $epfPath"
    Invoke-VanessaAutomationCacheMaintenance -KeepRoot $epfPath
}

function Ensure-VanessaAutomationForInit {
    param([object]$Answers)

    $state = Get-VanessaAutomationState
    if ($state.ready) {
        Save-VanessaAutomationSettingsToDotEnv -EpfPath $state.epfPath -Version $state.version -DownstreamRevision $state.downstreamRevision
        return
    }

    Write-Host "Vanessa Automation is required for development branch tests and branch-local Vanessa UI MCP; installing it automatically."
    Install-VanessaAutomation
}

function Get-VanessaFeatureFiles {
    param([string]$FeaturePath)

    $resolvedPath = Resolve-ProjectPath $FeaturePath
    if (Test-Path -LiteralPath $resolvedPath -PathType Leaf -ErrorAction SilentlyContinue) {
        if ($resolvedPath -notlike "*.feature") {
            throw "Vanessa feature path points to a file, but it is not a .feature file: $resolvedPath"
        }
        return @($resolvedPath)
    }

    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Container -ErrorAction SilentlyContinue)) {
        throw "Vanessa features path was not found: $resolvedPath"
    }

    return @(Get-ChildItem -LiteralPath $resolvedPath -Recurse -File -Filter "*.feature" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
}

function ConvertTo-VanessaTagFilterList {
    param([AllowNull()][string]$Value)

    $result = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($part in @([regex]::Split([string]$Value, '[,;]'))) {
        $tag = ([string]$part).Trim()
        while ($tag.StartsWith("@", [System.StringComparison]::Ordinal)) {
            $tag = $tag.Substring(1).TrimStart()
        }
        if (-not $tag) { continue }
        $key = $tag.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $result.Add($tag)
    }
    return @($result.ToArray())
}

function ConvertFrom-VanessaFeatureTableRow {
    param([string]$Line)

    $trimmed = ([string]$Line).Trim()
    if (-not ($trimmed.StartsWith("|") -and $trimmed.EndsWith("|"))) {
        return @()
    }
    $inner = $trimmed.Substring(1, $trimmed.Length - 2)
    return @($inner.Split("|") | ForEach-Object { ([string]$_).Trim().Trim("'", '"') })
}

function Get-VanessaFeatureScenarioDefinitions {
    param([string[]]$FeatureFiles, [hashtable]$SourceLines = @{})

    $scenarios = New-Object System.Collections.Generic.List[object]
    foreach ($featureFile in @($FeatureFiles)) {
        $featureName = ''
        $featureTags = @()
        $pendingTags = New-Object System.Collections.Generic.List[string]
        $backgroundSteps = New-Object System.Collections.Generic.List[string]
        $current = $null
        $inBackground = $false
        $inExamples = $false
        $exampleHeaders = @()
        $exampleIndex = 0
        $lineNumber = 0

        $lines = if ($SourceLines.ContainsKey($featureFile)) { $SourceLines[$featureFile] } else { Get-Content -LiteralPath $featureFile -Encoding UTF8 }
        foreach ($line in $lines) {
            $lineNumber++
            if ($line -match '^\s*@') {
                foreach ($token in @([regex]::Matches($line, '@(?<tag>[^\s@]+)'))) {
                    $pendingTags.Add([string]$token.Groups['tag'].Value)
                }
                continue
            }

            if ($line -match '^\s*(?:Функционал|Feature)\s*:\s*(?<featureName>.*)$') {
                $featureName = ([string]$Matches['featureName']).Trim()
                $featureTags = @($pendingTags.ToArray())
                $pendingTags.Clear()
                continue
            }

            if ($line -match '^\s*(?:Контекст|Background)\s*:') {
                $inBackground = $true
                continue
            }

            $scenarioMatch = [regex]::Match(
                $line,
                '^\s*(?<kind>Структура\s+сценария|Сценарий-шаблон|Scenario\s+Outline|Scenario\s+Template|Сценарий|Scenario)\s*:\s*(?<name>.*)$',
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
            if ($scenarioMatch.Success) {
                if ($null -ne $current) { $scenarios.Add($current) }
                $kind = [string]$scenarioMatch.Groups['kind'].Value
                $current = [pscustomobject][ordered]@{
                    source = $featureFile
                    sourceLine = $lineNumber
                    backgroundStepCount = $backgroundSteps.Count
                    featureName = $featureName
                    name = ([string]$scenarioMatch.Groups['name'].Value).Trim()
                    isOutline = ($kind -match '(?i)Структура|шаблон|Outline|Template')
                    tags = @($featureTags + @($pendingTags.ToArray()))
                    steps = (New-Object System.Collections.Generic.List[string])
                    exampleRows = (New-Object System.Collections.Generic.List[object])
                    junitNames = (New-Object System.Collections.Generic.List[string])
                }
                foreach ($backgroundStep in @($backgroundSteps.ToArray())) {
                    $current.steps.Add($backgroundStep)
                }
                $pendingTags.Clear()
                $inBackground = $false
                $inExamples = $false
                $exampleHeaders = @()
                continue
            }

            if ($null -eq $current) {
                if ($inBackground -and -not [string]::IsNullOrWhiteSpace($line)) {
                    $backgroundSteps.Add([string]$line)
                }
                continue
            }
            if ($line -match '^\s*(?:Примеры|Examples|Scenarios)\s*:') {
                $inExamples = $true
                $exampleHeaders = @()
                $exampleIndex = 0
                continue
            }
            if ($inExamples -and $line -match '^\s*\|') {
                $cells = @(ConvertFrom-VanessaFeatureTableRow -Line $line)
                if ($exampleHeaders.Count -eq 0) {
                    $exampleHeaders = @($cells)
                } elseif ($cells.Count -eq $exampleHeaders.Count) {
                    $values = @{}
                    for ($index = 0; $index -lt $exampleHeaders.Count; $index++) {
                        $values[[string]$exampleHeaders[$index]] = [string]$cells[$index]
                    }
                    $current.exampleRows.Add([pscustomobject]$values)
                    $current.junitNames.Add("$($current.name) №$exampleIndex")
                    $exampleIndex++
                }
                continue
            }
            if ($inExamples -and -not [string]::IsNullOrWhiteSpace($line)) {
                $inExamples = $false
                $exampleHeaders = @()
            }
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $current.steps.Add([string]$line)
            }
        }
        if ($null -ne $current) { $scenarios.Add($current) }
    }
    return @($scenarios.ToArray())
}

function Get-VanessaScenarioInstances {
    param([object]$Scenario)

    if (-not $Scenario.isOutline) {
        return @([pscustomobject]@{ values = @{} })
    }
    return @($Scenario.exampleRows.ToArray() | ForEach-Object { [pscustomobject]@{ values = $_ } })
}

function Resolve-VanessaScenarioValue {
    param(
        [string]$Value,
        [object]$ExampleValues
    )

    $match = [regex]::Match(([string]$Value).Trim(), '^<(?<name>[^>]+)>$')
    if (-not $match.Success) {
        return [pscustomobject]@{ resolved = $true; value = ([string]$Value).Trim(); placeholder = "" }
    }
    $placeholder = [string]$match.Groups['name'].Value
    if ($null -ne $ExampleValues) {
        $property = $ExampleValues.PSObject.Properties[$placeholder]
        if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return [pscustomobject]@{ resolved = $true; value = ([string]$property.Value).Trim(); placeholder = $placeholder }
        }
    }
    return [pscustomobject]@{ resolved = $false; value = ""; placeholder = $placeholder }
}

function Get-VanessaFeatureTestClientRequirements {
    param(
        [string[]]$FeatureFiles,
        [string]$FilterTags = ""
    )

    $requiredProfiles = @{}
    $unresolved = New-Object System.Collections.Generic.List[object]
    $maximumConcurrency = 0
    $requiresExtensionTestClient = $false
    # TESTMANAGER keeps every TestClient connected until a close step or the end of the whole run
    # (ЗакрытьTestClientПослеЗапускаСценариев), so open clients carry over between scenarios and
    # features in FeaturesToRun order; resetting per scenario undercounts and forbids a second client.
    $active = @{}
    $currentClientKey = ""
    $normalizedFilterTags = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    $wantedTags = @{}
    foreach ($filterTag in $normalizedFilterTags) { $wantedTags[$filterTag.ToLowerInvariant()] = $true }
    foreach ($scenario in @(Get-VanessaFeatureScenarioDefinitions -FeatureFiles $FeatureFiles)) {
        if ($wantedTags.Count -gt 0) {
            $selectedByTag = $false
            foreach ($scenarioTag in @($scenario.tags)) {
                if ($wantedTags.ContainsKey(([string]$scenarioTag).ToLowerInvariant())) {
                    $selectedByTag = $true
                    break
                }
            }
            if (-not $selectedByTag) { continue }
        }
        $instances = @(Get-VanessaScenarioInstances -Scenario $scenario)
        if ($scenario.isOutline -and $instances.Count -eq 0) {
            $unresolved.Add([pscustomobject][ordered]@{
                source = $scenario.source
                scenario = $scenario.name
                placeholder = "<examples>"
                reason = "scenario-outline-has-no-example-rows"
            })
            continue
        }
        foreach ($instance in $instances) {
            $awaitDirectClientTableHeader = $false
            $awaitDirectClientTableRow = $false
            foreach ($step in @($scenario.steps.ToArray())) {
                if ($step -match '(?i)\(Расширение\)') {
                    $requiresExtensionTestClient = $true
                    if (-not $currentClientKey) { $currentClientKey = '__itl_current_testclient__' }
                    if (-not $active.ContainsKey($currentClientKey)) {
                        $active[$currentClientKey] = 'extension'
                        $maximumConcurrency = [Math]::Max($maximumConcurrency, $active.Count)
                    }
                }
                if ($awaitDirectClientTableHeader) {
                    if ($step -match '(?i)^\s*\|\s*["'']?Имя подключения["'']?\s*\|\s*["'']?Логин["'']?\s*\|\s*["'']?Пароль["'']?\s*\|\s*$') {
                        $awaitDirectClientTableHeader = $false
                        $awaitDirectClientTableRow = $true
                        continue
                    }
                    $awaitDirectClientTableHeader = $false
                }
                if ($awaitDirectClientTableRow) {
                    $directTableRow = [regex]::Match($step, '^\s*\|\s*(?<name>[^|]+?)\s*\|')
                    $awaitDirectClientTableRow = $false
                    if ($directTableRow.Success) {
                        $directName = ([string]$directTableRow.Groups['name'].Value).Trim().Trim("'", '"')
                        if ($directName) {
                            $resolved = Resolve-VanessaScenarioValue -Value $directName -ExampleValues $instance.values
                            if ($resolved.resolved) {
                                $currentClientKey = $resolved.value.ToLowerInvariant()
                                $active[$currentClientKey] = $resolved.value
                                $maximumConcurrency = [Math]::Max($maximumConcurrency, $active.Count)
                            }
                        }
                        continue
                    }
                }

                if ($step -match '(?i)я\s+запускаю\s+сценарий\s+открытия\s+TestClient\s+или\s+подключаю\s+уже\s+существующий') {
                    $currentClientKey = '__itl_current_testclient__'
                    $active[$currentClientKey] = 'current'
                    $maximumConcurrency = [Math]::Max($maximumConcurrency, $active.Count)
                    continue
                }

                $connect = [regex]::Match($step, '(?i)подключаю\s+профиль\s+TestClient\s+["''](?<name>[^"'']+)["'']')
                if ($connect.Success) {
                    $resolved = Resolve-VanessaScenarioValue -Value $connect.Groups['name'].Value -ExampleValues $instance.values
                    if (-not $resolved.resolved) {
                        $unresolved.Add([pscustomobject][ordered]@{
                            source = $scenario.source
                            scenario = $scenario.name
                            placeholder = "<$($resolved.placeholder)>"
                            reason = "profile-placeholder-is-not-resolved-by-examples"
                        })
                        continue
                    }
                    $requiredProfiles[$resolved.value.ToLowerInvariant()] = $resolved.value
                    $currentClientKey = $resolved.value.ToLowerInvariant()
                    $active[$currentClientKey] = $resolved.value
                    $maximumConcurrency = [Math]::Max($maximumConcurrency, $active.Count)
                    continue
                }

                $directConnect = [regex]::Match($step, '(?i)я\s+подключаю\s+TestClient\s+["''](?<name>[^"'']+)["'']\s+логин\s+["''][^"'']*["'']\s+пароль\s+["'']')
                if ($directConnect.Success) {
                    $resolved = Resolve-VanessaScenarioValue -Value $directConnect.Groups['name'].Value -ExampleValues $instance.values
                    if ($resolved.resolved) {
                        $currentClientKey = $resolved.value.ToLowerInvariant()
                        $active[$currentClientKey] = $resolved.value
                        $maximumConcurrency = [Math]::Max($maximumConcurrency, $active.Count)
                    }
                    continue
                }

                if ($step -match '(?i)я\s+подключаю\s+клиент\s+тестирования\s+с\s+параметрами\s*:\s*$') {
                    $awaitDirectClientTableHeader = $true
                    continue
                }

                $close = [regex]::Match($step, '(?i)закрываю\s+TestClient\s+["''](?<name>[^"'']+)["'']')
                if ($close.Success) {
                    $resolved = Resolve-VanessaScenarioValue -Value $close.Groups['name'].Value -ExampleValues $instance.values
                    if (-not $resolved.resolved) {
                        $unresolved.Add([pscustomobject][ordered]@{
                            source = $scenario.source
                            scenario = $scenario.name
                            placeholder = "<$($resolved.placeholder)>"
                            reason = "profile-placeholder-is-not-resolved-by-examples"
                        })
                    } else {
                        $closedKey = $resolved.value.ToLowerInvariant()
                        [void]$active.Remove($closedKey)
                        if ($currentClientKey -eq $closedKey) { $currentClientKey = "" }
                    }
                    continue
                }
                if ($step -match '(?i)закрываю\s+сеанс\s+текущего\s+клиента\s+тестирования') {
                    if ($currentClientKey) {
                        [void]$active.Remove($currentClientKey)
                        $currentClientKey = ""
                    }
                    continue
                }
                if ($step -match '(?i)закрываю\s+все\s+(?:сеансы\s+)?TestClient') {
                    $active.Clear()
                    $currentClientKey = ""
                }
            }
        }
    }

    return [pscustomobject][ordered]@{
        requiredProfiles = @($requiredProfiles.Values | Sort-Object)
        unresolvedProfileReferences = @($unresolved.ToArray())
        maximumConcurrency = $maximumConcurrency
        requiresExtensionTestClient = $requiresExtensionTestClient
    }
}

function Get-VanessaFilteredScenarioCount {
    param(
        [string[]]$FeatureFiles,
        [string]$FilterTags
    )

    $filters = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    if ($filters.Count -eq 0) { return 0 }
    $wanted = @{}
    foreach ($filter in $filters) { $wanted[$filter.ToLowerInvariant()] = $true }

    $count = 0
    foreach ($scenario in @(Get-VanessaFeatureScenarioDefinitions -FeatureFiles $FeatureFiles)) {
        $selected = $false
        foreach ($tag in @($scenario.tags)) {
            if ($wanted.ContainsKey(([string]$tag).ToLowerInvariant())) {
                $selected = $true
                break
            }
        }
        if (-not $selected) { continue }
        if ($scenario.isOutline) {
            $count += $scenario.exampleRows.Count
        } else {
            $count++
        }
    }
    return $count
}

function Get-VanessaTestClientManifestPath {
    $value = [string](Get-Setting `
        -EnvName "VANESSA_TESTCLIENT_MANIFEST" `
        -ConfigName "vanessaAutomation.testClientManifestPath" `
        -Default "")
    if ([string]::IsNullOrWhiteSpace($value)) { return "" }
    return (Resolve-ProjectPath $value)
}

function Get-VanessaTestClientSecretValue {
    param(
        [string]$EnvironmentName,
        [string]$ProfileName
    )

    if ($EnvironmentName -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
        throw "ITL_VANESSA_TESTCLIENT_SECRET_SOURCE_INVALID: profile='$ProfileName' environment='$EnvironmentName'."
    }
    $value = [Environment]::GetEnvironmentVariable($EnvironmentName, "Process")
    if ([string]::IsNullOrEmpty($value)) {
        $value = [Environment]::GetEnvironmentVariable("AGENT_1C_$EnvironmentName", "Process")
    }
    if ([string]::IsNullOrEmpty($value)) {
        throw "ITL_VANESSA_TESTCLIENT_SECRET_MISSING: profile='$ProfileName' environment='$EnvironmentName'. Define it in ignored .dev.env or the process environment."
    }
    return $value
}

function ConvertFrom-VanessaTestClientManifestDeclaration {
    param([string]$Path, [string]$Text)

    try {
        $manifest = $Text | ConvertFrom-Json
    } catch {
        throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: '$path' is not valid JSON. $($_.Exception.Message)"
    }
    $schemaVersion = [int](Get-StateValue -State $manifest -Name "schemaVersion" -Default 0)
    if ($schemaVersion -notin @(1, 2)) {
        throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: '$path' must use schemaVersion=1 or schemaVersion=2."
    }

    $allowedRoot = @("schemaVersion", "maxConcurrency", "profiles")
    foreach ($property in @($manifest.PSObject.Properties)) {
        if ($allowedRoot -notcontains [string]$property.Name) {
            throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: unsupported root property '$($property.Name)' in '$path'."
        }
    }

    $profiles = New-Object System.Collections.Generic.List[object]
    $seenNames = @{}
    $profilesProperty = $manifest.PSObject.Properties["profiles"]
    $manifestProfiles = $(if ($null -eq $profilesProperty -or $null -eq $profilesProperty.Value) { @() } else { @($profilesProperty.Value) })
    foreach ($profile in $manifestProfiles) {
        $allowedProfile = @("name", "user", "userEnv", "passwordEnv", "synonym", "clientType")
        if ($schemaVersion -ge 2) { $allowedProfile += "contour" }
        foreach ($property in @($profile.PSObject.Properties)) {
            $propertyName = [string]$property.Name
            if ($propertyName -match '(?i)^password(?:Value)?$|secret') {
                throw "ITL_VANESSA_TESTCLIENT_MANIFEST_SECRET_FORBIDDEN: profile property '$propertyName' must be replaced with passwordEnv in '$path'."
            }
            if ($allowedProfile -notcontains $propertyName) {
                throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: unsupported profile property '$propertyName' in '$path'."
            }
        }

        $name = ([string](Get-StateValue -State $profile -Name "name" -Default "")).Trim()
        if (-not $name -or $name -match '^<[^>]+>$') {
            throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: every profile in '$path' needs a literal non-placeholder name."
        }
        $nameKey = $name.ToLowerInvariant()
        if ($seenNames.ContainsKey($nameKey)) {
            throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: duplicate profile name '$name' in '$path'."
        }
        $seenNames[$nameKey] = $true

        $user = [string](Get-StateValue -State $profile -Name "user" -Default "")
        $userEnv = [string](Get-StateValue -State $profile -Name "userEnv" -Default "")
        if ($user -and $userEnv) {
            throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: profile '$name' cannot define both user and userEnv."
        }
        $passwordEnv = [string](Get-StateValue -State $profile -Name "passwordEnv" -Default "")
        foreach ($environmentName in @($userEnv, $passwordEnv) | Where-Object { $_ }) {
            if ($environmentName -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
                throw "ITL_VANESSA_TESTCLIENT_SECRET_SOURCE_INVALID: profile='$name' environment='$environmentName'."
            }
        }
        $clientType = ([string](Get-StateValue -State $profile -Name "clientType" -Default "Thin")).Trim()
        if ($clientType -notin @("Thin", "Thick")) {
            throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: profile '$name' clientType must be Thin or Thick."
        }

        $contour = ([string](Get-StateValue -State $profile -Name "contour" -Default "primary")).Trim().ToLowerInvariant()
        if ($contour -ne "primary") {
            $contour = ConvertTo-AuxiliaryContourId -Name $contour
        }
        $profiles.Add([pscustomobject][ordered]@{
            name = $name
            user = $user
            userEnv = $userEnv
            passwordEnv = $passwordEnv
            synonym = [string](Get-StateValue -State $profile -Name "synonym" -Default "")
            clientType = $clientType
            contour = $contour
        })
    }

    $maxConcurrencyValue = Get-StateValue -State $manifest -Name "maxConcurrency" -Default $null
    if ($null -eq $maxConcurrencyValue -or [string]$maxConcurrencyValue -notmatch '^\d+$') {
        throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: '$path' must declare non-negative integer maxConcurrency."
    }
    $maxConcurrency = [int]$maxConcurrencyValue
    if ($profiles.Count -gt 0 -and $maxConcurrency -lt 1) {
        throw "ITL_VANESSA_TESTCLIENT_MANIFEST_INVALID: maxConcurrency=$maxConcurrency is incompatible with profiles=$($profiles.Count) in '$path'."
    }

    return [pscustomobject][ordered]@{
        configured = $true
        path = $path
        maxConcurrency = $maxConcurrency
        profiles = @($profiles.ToArray())
    }
}

function Read-VanessaTestClientManifest {
    $path = Get-VanessaTestClientManifestPath
    if (-not $path) { return $null }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "ITL_VANESSA_TESTCLIENT_MANIFEST_NOT_FOUND: $path"
    }
    $topology = ConvertFrom-VanessaTestClientManifestDeclaration -Path $path -Text (Read-Utf8Text -Path $path)
    $topology.profiles = @(foreach ($profile in $topology.profiles) {
        $user = if ($profile.userEnv) { Get-VanessaTestClientSecretValue -EnvironmentName $profile.userEnv -ProfileName $profile.name } else { $profile.user }
        $password = if ($profile.passwordEnv) { Get-VanessaTestClientSecretValue -EnvironmentName $profile.passwordEnv -ProfileName $profile.name } else { '' }
        if ($profile.contour -ne 'primary') { Get-AuxiliaryContour -Name $profile.contour | Out-Null }
        [pscustomobject][ordered]@{
            name = $profile.name; user = $user; password = $password
            synonym = $profile.synonym; clientType = $profile.clientType; contour = $profile.contour
        }
    })
    return $topology
}

function Get-VanessaTestClientTopology {
    param(
        [string[]]$FeatureFiles,
        [string]$FilterTags = ""
    )

    $requirements = Get-VanessaFeatureTestClientRequirements -FeatureFiles $FeatureFiles -FilterTags $FilterTags
    if (@($requirements.unresolvedProfileReferences).Count -gt 0) {
        $details = @($requirements.unresolvedProfileReferences | ForEach-Object {
            [ordered]@{
                source = ConvertTo-ProjectRelativePath $_.source
                scenario = $_.scenario
                placeholder = $_.placeholder
                reason = $_.reason
            }
        }) | ConvertTo-Json -Compress -Depth 5
        throw "ITL_VANESSA_TEST_FIXTURE_UNRESOLVED_PROFILE: references=$details"
    }

    $manifest = Read-VanessaTestClientManifest
    if ($null -eq $manifest) {
        $legacyUser = [string](Get-EnvValue -Name "IB_USER")
        $manifest = [pscustomobject][ordered]@{
            configured = $false
            path = "<legacy-default>"
            maxConcurrency = 1
            profiles = @([pscustomobject][ordered]@{
                name = $(if ($legacyUser) { $legacyUser } else { "default" })
                user = $legacyUser
                password = [string](Get-EnvValue -Name "IB_PASSWORD")
                synonym = ""
                clientType = "Thin"
                contour = "primary"
            })
        }
    }

    $configuredNames = @{}
    foreach ($profile in @($manifest.profiles)) {
        $configuredNames[([string]$profile.name).ToLowerInvariant()] = $true
    }
    $missing = @($requirements.requiredProfiles | Where-Object {
        -not $configuredNames.ContainsKey(([string]$_).ToLowerInvariant())
    } | Sort-Object)
    if ($missing.Count -gt 0) {
        $missingJson = ConvertTo-Json -InputObject @($missing) -Compress
        throw "ITL_VANESSA_TESTCLIENT_PROFILES_MISSING: profiles=$missingJson manifest='$($manifest.path)'"
    }
    if ([int]$requirements.maximumConcurrency -gt [int]$manifest.maxConcurrency) {
        throw "ITL_VANESSA_TESTCLIENT_CONCURRENCY_INSUFFICIENT: requiredTestClientSlots=$($requirements.maximumConcurrency) declaredTestClientCeiling=$($manifest.maxConcurrency) manifest='$($manifest.path)'"
    }

    return [pscustomobject][ordered]@{
        configured = $manifest.configured
        path = $manifest.path
        declaredTestClientCeiling = [int]$manifest.maxConcurrency
        profiles = @($manifest.profiles)
        requiredProfiles = @($requirements.requiredProfiles)
        requiredTestClientSlots = [int]$requirements.maximumConcurrency
        requiresExtensionTestClient = [bool]$requirements.requiresExtensionTestClient
    }
}

function Get-VanessaTestClientProfileConnection {
    param([Parameter(Mandatory = $true)][object]$Profile, [Parameter(Mandatory = $true)][object]$DefaultState,
        [switch]$ForAdmission, [string]$PrimaryContourName = '')
    $contourName = [string](Get-StateValue -State $Profile -Name "contour" -Default "primary")
    $redirectedPrimary = $false
    if ($contourName -eq 'primary' -and $PrimaryContourName) {
        $contourName = $PrimaryContourName
        $redirectedPrimary = $true
    } elseif ($contourName -eq "primary" -and $script:ActiveAuxiliaryVanessaContext -and $script:ActiveAuxiliaryVanessaContext.contour) {
        $contourName = [string]$script:ActiveAuxiliaryVanessaContext.contour.name
        $redirectedPrimary = $true
    }
    if ([string]::IsNullOrWhiteSpace($contourName) -or $contourName -eq "primary") {
        return [pscustomobject]@{
            contour = "primary"
            kind = [string](Get-StateValue -State $DefaultState -Name "infoBaseKind" -Default (Get-InfoBaseKind))
            path = [string](Get-StateValue -State $DefaultState -Name "devBranchInfoBasePath" -Default "")
            user = [string](Get-StateValue -State $Profile -Name "user" -Default "")
            password = [string](Get-StateValue -State $Profile -Name "password" -Default "")
        }
    }
    $contour = Get-AuxiliaryContour -Name $contourName
    # Admission resolves addresses before an authorized auxiliary update. The
    # runtime path still requires readiness before launching any TestClient.
    $connection = if ($ForAdmission) { Get-AuxiliaryContourConnection -Contour $contour } else {
        (Assert-AuxiliaryContourReady -Contour $contour -Operation "Vanessa TestClient profile '$([string]$Profile.name)'").connection
    }
    # A primary profile redirected to an auxiliary contour must not carry
    # credentials that belong to the primary infobase.
    $profileUser = if ($redirectedPrimary) { "" } else { [string](Get-StateValue -State $Profile -Name "user" -Default "") }
    $profilePassword = if ($redirectedPrimary) { "" } else { [string](Get-StateValue -State $Profile -Name "password" -Default "") }
    return [pscustomobject]@{
        contour = $contour.name
        kind = $connection.kind
        path = $connection.path
        user = $(if ($profileUser) { $profileUser } else { $connection.user })
        password = $(if ($profilePassword) { $profilePassword } else { $connection.password })
    }
}

function Get-VanessaTestClientDatabaseResources {
    param([Parameter(Mandatory = $true)][object]$Topology, [Parameter(Mandatory = $true)][object]$DefaultState,
        [switch]$ForAdmission, [string]$PrimaryContourName = '')
    $resources = @{}
    foreach ($profile in @($Topology.profiles)) {
        $connection = Get-VanessaTestClientProfileConnection -Profile $profile -DefaultState $DefaultState -ForAdmission:$ForAdmission -PrimaryContourName $PrimaryContourName
        $key = [string](Get-OneCInfoBaseIdentity -InfoBaseKind $connection.kind -InfoBasePath $connection.path).key
        $resources[$key] = [pscustomobject]@{kind=$connection.kind;path=$connection.path}
    }
    return @($resources.Keys | Sort-Object | ForEach-Object { $resources[$_] })
}

function Get-VanessaTestClientAdmissionTargets {
    param([Parameter(Mandatory = $true)][object]$Topology, [Parameter(Mandatory = $true)][object]$DefaultState)
    $targets = [ordered]@{}
    $profiles = @($Topology.profiles)
    $requiredSlots = [Math]::Max(0, [int](Get-StateValue -State $Topology -Name "requiredTestClientSlots" -Default 0))
    $requiredNames = @{}
    foreach ($name in @(Get-StateValue -State $Topology -Name "requiredProfiles" -Default @())) {
        $requiredNames[([string]$name).ToLowerInvariant()] = $true
    }
    $selected = [System.Collections.Generic.List[object]]::new()
    foreach ($profile in $profiles) {
        if ($requiredNames.ContainsKey(([string]$profile.name).ToLowerInvariant())) { $selected.Add($profile) }
    }
    foreach ($profile in $profiles) {
        if ($selected.Count -ge $requiredSlots) { break }
        if (-not $selected.Contains($profile)) { $selected.Add($profile) }
    }
    foreach ($profile in @($selected.ToArray())) {
        $connection = Get-VanessaTestClientProfileConnection -Profile $profile -DefaultState $DefaultState
        $key = [string](Get-OneCInfoBaseIdentity -InfoBaseKind $connection.kind -InfoBasePath $connection.path).key
        if (-not $targets.Contains($key)) {
            $targets[$key] = [ordered]@{ infoBaseKind = $connection.kind; infoBasePath = $connection.path; requiredSessions = 0; expectedChildRole = "test-client"; purpose = "vanessa-test-clients-$($connection.contour)" }
        }
        $targets[$key].requiredSessions = [int]$targets[$key].requiredSessions + 1
    }
    if ($requiredSlots -gt 0) {
        # Named profiles can occur in different sequential scenarios. Their
        # union identifies possible targets, not simultaneous sessions in one
        # database. No database can exceed the selected run's global peak.
        foreach ($target in $targets.Values) { $target.requiredSessions = [Math]::Min([int]$target.requiredSessions, $requiredSlots) }
    }
    return @($targets.Values | ForEach-Object { [pscustomobject]$_ })
}

function Get-VanessaApplicationFeatureFiles {
    param([string]$FeaturePath)

    $featuresRoot = Resolve-ProjectPath $FeaturePath
    return @(Get-VanessaFeatureFiles -FeaturePath $FeaturePath | Where-Object {
        $relative = [string]$_.Substring($featuresRoot.TrimEnd("\", "/").Length).TrimStart("\", "/")
        $relative -notmatch '^(?i)Libraries[\\/]'
    })
}

function Throw-VanessaFeatureByteSafetyError {
    param(
        [string]$Path,
        [string]$Reason,
        [long]$ByteOffset,
        [string]$Detail = ""
    )

    $relativePath = ConvertTo-ProjectRelativePath -Path $Path
    $detailSuffix = $(if ($Detail) { " $Detail" } else { "" })
    Set-RunFailureContext -Category "test-fixture" -RequiredAction "/itl-verify-fix"
    throw "ITL_VANESSA_TEST_FIXTURE_INVALID_FEATURE_BYTES: reason=$Reason path='$relativePath' byteOffset=$ByteOffset$detailSuffix"
}

function Get-VanessaInvalidUtf8ByteOffset {
    param([byte[]]$Bytes, [int]$Offset)

    for ($index = $Offset; $index -lt $Bytes.Length; ) {
        $first = [int]$Bytes[$index]
        if ($first -le 0x7F) {
            $index++
            continue
        }

        $length = 0
        $secondMinimum = 0x80
        $secondMaximum = 0xBF
        if ($first -ge 0xC2 -and $first -le 0xDF) {
            $length = 2
        } elseif ($first -eq 0xE0) {
            $length = 3
            $secondMinimum = 0xA0
        } elseif (($first -ge 0xE1 -and $first -le 0xEC) -or ($first -ge 0xEE -and $first -le 0xEF)) {
            $length = 3
        } elseif ($first -eq 0xED) {
            $length = 3
            $secondMaximum = 0x9F
        } elseif ($first -eq 0xF0) {
            $length = 4
            $secondMinimum = 0x90
        } elseif ($first -ge 0xF1 -and $first -le 0xF3) {
            $length = 4
        } elseif ($first -eq 0xF4) {
            $length = 4
            $secondMaximum = 0x8F
        } else {
            return $index
        }

        if ($index + $length -gt $Bytes.Length) { return $index }
        $second = [int]$Bytes[$index + 1]
        if ($second -lt $secondMinimum -or $second -gt $secondMaximum) { return $index }
        for ($continuation = 2; $continuation -lt $length; $continuation++) {
            $value = [int]$Bytes[$index + $continuation]
            if ($value -lt 0x80 -or $value -gt 0xBF) { return $index }
        }
        $index += $length
    }
    return -1
}

function Assert-VanessaFeatureByteSafety {
    param([Parameter(Mandatory = $true)][string[]]$FeatureFiles)

    $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
    foreach ($featureFile in @($FeatureFiles | Sort-Object)) {
        [byte[]]$bytes = [System.IO.File]::ReadAllBytes($featureFile)
        $contentOffset = $(if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 })
        try {
            $null = $strictUtf8.GetString($bytes, $contentOffset, $bytes.Length - $contentOffset)
        } catch {
            $invalidOffset = Get-VanessaInvalidUtf8ByteOffset -Bytes $bytes -Offset $contentOffset
            if ($invalidOffset -lt 0) { $invalidOffset = $contentOffset }
            Throw-VanessaFeatureByteSafetyError -Path $featureFile -Reason "invalid-utf8" -ByteOffset $invalidOffset
        }

        for ($index = $contentOffset; $index -lt $bytes.Length; $index++) {
            $value = [int]$bytes[$index]
            if ($value -eq 0) {
                Throw-VanessaFeatureByteSafetyError -Path $featureFile -Reason "nul" -ByteOffset $index
            }
            $isDisallowedC0 = (($value -ge 1 -and $value -le 0x1F) -or $value -eq 0x7F) -and $value -notin @(0x09, 0x0A, 0x0D)
            if ($isDisallowedC0) {
                Throw-VanessaFeatureByteSafetyError -Path $featureFile -Reason "control-character" -ByteOffset $index -Detail ("codePoint=U+{0:X4}" -f $value)
            }
            if ($value -eq 0xC2 -and $index + 1 -lt $bytes.Length -and $bytes[$index + 1] -ge 0x80 -and $bytes[$index + 1] -le 0x9F) {
                Throw-VanessaFeatureByteSafetyError -Path $featureFile -Reason "control-character" -ByteOffset $index -Detail ("codePoint=U+{0:X4}" -f [int]$bytes[$index + 1])
            }
        }
    }
}

function ConvertTo-ProjectRelativePath {
    param([string]$Path)

    $root = (Resolve-Agent1cFullPath -Path $script:ProjectRoot).TrimEnd("\", "/")
    $full = Resolve-Agent1cFullPath -Path $Path
    if (-not $full.StartsWith(($root + "\"), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the project root: $full"
    }
    return $full.Substring($root.Length + 1).Replace("\", "/")
}

function Get-VanessaChangedFeatureFiles {
    $featuresRoot = Resolve-ProjectPath (Get-VanessaFeaturesPath)
    if (-not (Test-Path -LiteralPath $featuresRoot -ErrorAction SilentlyContinue)) { return @() }

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $master = Get-MasterBranch
        $base = Get-ItlBaseWorkplaceBaseline
        if (-not $base) { $base = (& git -C $script:ProjectRoot merge-base HEAD $master 2>$null | Select-Object -First 1) }
        if (-not $base) { $base = "HEAD" }
        $names = @(& git -C $script:ProjectRoot -c core.quotepath=false -c core.safecrlf=false diff --name-only --diff-filter=ACMR $base -- 2>$null)
        $names += @(& git -C $script:ProjectRoot -c core.quotepath=false ls-files --others --exclude-standard 2>$null)
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $result = [System.Collections.Generic.List[string]]::new()
    foreach ($name in @($names | Sort-Object -Unique)) {
        if (-not $name -or [System.IO.Path]::GetExtension([string]$name) -ine ".feature") { continue }
        $candidate = Resolve-ProjectPath ([string]$name)
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction SilentlyContinue)) { continue }
        $normalizedRoot = (Resolve-Agent1cFullPath -Path $featuresRoot).TrimEnd("\", "/")
        $normalizedCandidate = Resolve-Agent1cFullPath -Path $candidate
        if ($normalizedCandidate.StartsWith(($normalizedRoot + "\"), [System.StringComparison]::OrdinalIgnoreCase) -or $normalizedCandidate -eq $normalizedRoot) {
            $result.Add($normalizedCandidate)
        }
    }
    return @($result)
}

function Get-VanessaChangedFeatureRecords {
    return @(Get-VanessaChangedFeatureFiles | ForEach-Object {
        [pscustomobject][ordered]@{
            path = ConvertTo-ProjectRelativePath -Path $_
        }
    } | Sort-Object path)
}

function Get-VanessaAuthoringLintWarnings {
    param(
        [Parameter(Mandatory = $true)][object[]]$FeatureRecords,
        [ValidateRange(1, 100)][int]$MaxWarnings = 20
    )

    $warnings = [System.Collections.Generic.List[object]]::new()
    $currentRowPhrase = ConvertFrom-Utf8Base64 "0Y8g0LLRi9Cx0LjRgNCw0Y4g0YLQtdC60YPRidGD0Y4g0YHRgtGA0L7QutGD"
    $positionPhrases = @(
        (ConvertFrom-Utf8Base64 "0Y8g0L/QtdGA0LXRhdC+0LbRgyDQuiDRgdGC0YDQvtC60LU="),
        (ConvertFrom-Utf8Base64 "0Y8g0YPRgdGC0LDQvdCw0LLQu9C40LLQsNGOINGC0LXQutGD0YnRg9GOINGB0YLRgNC+0LrRgw==")
    )
    $pauseKeyword = [regex]::Escape((ConvertFrom-Utf8Base64 "0J/QsNGD0LfQsA=="))
    $stepKeywords = @(
        "And", "When", "Then", "Given",
        (ConvertFrom-Utf8Base64 "0Jg="),
        (ConvertFrom-Utf8Base64 "0JrQvtCz0LTQsA=="),
        (ConvertFrom-Utf8Base64 "0KLQvtCz0LTQsA=="),
        (ConvertFrom-Utf8Base64 "0J/Rg9GB0YLRjA=="),
        (ConvertFrom-Utf8Base64 "0JTQsNC90L4=")
    )
    $scenarioKeywords = @(
        "Scenario", "Scenario Outline", "Background",
        (ConvertFrom-Utf8Base64 "0KHRhtC10L3QsNGA0LjQuQ=="),
        (ConvertFrom-Utf8Base64 "0KHRgtGA0YPQutGC0YPRgNCwINGB0YbQtdC90LDRgNC40Y8="),
        (ConvertFrom-Utf8Base64 "0J/RgNC10LTRi9GB0YLQvtGA0LjRjw==")
    )
    $stepPrefixPattern = "(?:" + (($stepKeywords | ForEach-Object { [regex]::Escape($_) }) -join "|") + "|\*)"
    $stepPattern = "^\s*$stepPrefixPattern\s+"
    $pausePattern = "$stepPattern$pauseKeyword(?:\s|$)"
    $scenarioPattern = "^\s*(?:" + (($scenarioKeywords | ForEach-Object { [regex]::Escape($_) }) -join "|") + ")\s*:"
    $quotedValuePattern = [regex]"'(?:\\'|[^']|'')*'"
    $serverCodePhrase = ConvertFrom-Utf8Base64 "0Y8g0LLRi9C/0L7Qu9C90Y/RjiDQutC+0LQg0LLRgdGC0YDQvtC10L3QvdC+0LPQviDRj9C30YvQutCwINC90LAg0YHQtdGA0LLQtdGA0LU="
    $clientCodePhrase = ConvertFrom-Utf8Base64 "0Y8g0LLRi9C/0L7Qu9C90Y/RjiDQutC+0LQg0LLRgdGC0YDQvtC10L3QvdC+0LPQviDRj9C30YvQutCwICjQoNCw0YHRiNC40YDQtdC90LjQtSk="
    $serverExtensionCodePhrase = $serverCodePhrase + " " + (ConvertFrom-Utf8Base64 "KNCg0LDRgdGI0LjRgNC10L3QuNC1KQ==")
    $unsupportedStateCalls = @(
        (ConvertFrom-Utf8Base64 "0KHQvtGF0YDQsNC90LjRgtGM0JfQvdCw0YfQtdC90LjQtQ=="),
        (ConvertFrom-Utf8Base64 "0JLQvtGB0YHRgtCw0L3QvtCy0LjRgtGM0JfQvdCw0YfQtdC90LjQtQ==")
    )
    $metadataManagers = @(
        "0KHQv9GA0LDQstC+0YfQvdC40LrQuA==",
        "0JTQvtC60YPQvNC10L3RgtGL",
        "0J/Qu9Cw0L3Ri9CS0LjQtNC+0LLQpdCw0YDQsNC60YLQtdGA0LjRgdGC0LjQug==",
        "0J/Qu9Cw0L3Ri9Ch0YfQtdGC0L7Qsg==",
        "0J/Qu9Cw0L3Ri9CS0LjQtNC+0LLQoNCw0YHRh9C10YLQsA==",
        "0KDQtdCz0LjRgdGC0YDRi9Ch0LLQtdC00LXQvdC40Lk=",
        "0KDQtdCz0LjRgdGC0YDRi9Cd0LDQutC+0L/Qu9C10L3QuNGP",
        "0KDQtdCz0LjRgdGC0YDRi9CR0YPRhdCz0LDQu9GC0LXRgNC40Lg=",
        "0KDQtdCz0LjRgdGC0YDRi9Cg0LDRgdGH0LXRgtCw",
        "0JHQuNC30L3QtdGB0J/RgNC+0YbQtdGB0YHRiw==",
        "0JfQsNC00LDRh9C4"
    ) | ForEach-Object { ConvertFrom-Utf8Base64 $_ }
    $metadataManagerPattern = "\b(?:" + (($metadataManagers | ForEach-Object { [regex]::Escape($_) }) -join "|") + ")\s*\."
    $clientModuleSuffix = ConvertFrom-Utf8Base64 "0JrQu9C40LXQvdGC"
    $clientModulePattern = "\b[\p{L}\p{Nd}_]*" + [regex]::Escape($clientModuleSuffix) + "\s*\."
    $visibleConsoleExecPattern = "(?i)\.Exec\s*\("
    $hiddenCommandRunner = ConvertFrom-Utf8Base64 "0JLQsNC90LXRgdGB0LAu0JLRi9C/0L7Qu9C90LjRgtGM0JrQvtC80LDQvdC00YPQntCh0JHQtdC30J/QvtC60LDQt9Cw0KfQtdGA0L3QvtCz0L7QntC60L3QsA=="

    foreach ($feature in @($FeatureRecords)) {
        if ($warnings.Count -ge $MaxWarnings) { break }
        $relativePath = [string](Get-StateValue -State $feature -Name "path" -Default "")
        if (-not $relativePath -or [System.IO.Path]::GetExtension($relativePath) -ine ".feature") { continue }
        $fullPath = Resolve-ProjectPath $relativePath
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf -ErrorAction SilentlyContinue)) { continue }

        $lines = @((Read-Utf8Text -Path $fullPath) -split "`r?`n")
        $insideDocString = $false
        $pendingCodeContext = ""
        $docStringCodeContext = ""
        $docStringWarnedState = $false
        $docStringWarnedContext = $false
        $docStringWarnedConsole = $false
        $positionPending = $false
        $positionTableRows = 0
        $hasReliablePosition = $false
        $previousStepCodeContext = ""

        for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($warnings.Count -ge $MaxWarnings) { break }
            $line = [string]$lines[$index]
            $trimmed = $line.Trim()
            $docStringMarkers = ([regex]::Matches($line, '"""')).Count
            if (-not $insideDocString -and $line -match $scenarioPattern) { $previousStepCodeContext = "" }
            if (-not $insideDocString -and $line -match $stepPattern) {
                $pendingCodeContext = ""
                if ($line.IndexOf($serverExtensionCodePhrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $pendingCodeContext = "server"
                } elseif ($line.IndexOf($serverCodePhrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $pendingCodeContext = "manager-server"
                } elseif ($line.IndexOf($clientCodePhrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $pendingCodeContext = "client"
                }
                # Each plain (Extension) code step is its own TestClient round trip.
                if ($pendingCodeContext -in @("client", "server") -and $pendingCodeContext -eq $previousStepCodeContext) {
                    $warnings.Add([pscustomobject][ordered]@{
                        code = "ITL_VANESSA_LINT_ADJACENT_CODE_STEPS"
                        path = $relativePath
                        line = $index + 1
                        message = "Adjacent arbitrary-code steps of one context can be one step; each step is a separate TestClient round trip."
                    })
                    if ($warnings.Count -ge $MaxWarnings) { break }
                    $previousStepCodeContext = ""
                } else {
                    $previousStepCodeContext = $pendingCodeContext
                }
            }
            if ($insideDocString) {
                # WScript.Shell.Exec cannot hide a console: on Windows 11 every call opens a
                # Windows Terminal window that takes the user's focus, whatever the code context.
                if ($docStringMarkers -eq 0 -and -not $docStringWarnedConsole -and
                    $line -match $visibleConsoleExecPattern -and -not $trimmed.StartsWith("//")) {
                    $warnings.Add([pscustomobject][ordered]@{
                        code = "ITL_VANESSA_LINT_VISIBLE_CONSOLE"
                        path = $relativePath
                        line = $index + 1
                        message = "WScript.Shell.Exec always shows a console window that takes the user's focus; run the command through $hiddenCommandRunner with output to a file."
                    })
                    $docStringWarnedConsole = $true
                    if ($warnings.Count -ge $MaxWarnings) { break }
                }
                if ($docStringMarkers -eq 0 -and $docStringCodeContext) {
                    if (-not $docStringWarnedState) {
                        foreach ($callName in $unsupportedStateCalls) {
                            if ($line.IndexOf($callName, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                                $warnings.Add([pscustomobject][ordered]@{
                                    code = "ITL_VANESSA_LINT_UNSUPPORTED_STATE"
                                    path = $relativePath
                                    line = $index + 1
                                    message = "VAExtension arbitrary code uses unsupported cross-step state; use a supported Vanessa variable or library step."
                                })
                                $docStringWarnedState = $true
                                break
                            }
                        }
                    }
                    if (-not $docStringWarnedContext -and $docStringCodeContext -eq "manager-server" -and $line -match $metadataManagerPattern) {
                        $warnings.Add([pscustomobject][ordered]@{
                            code = "ITL_VANESSA_LINT_MANAGER_METADATA"
                            path = $relativePath
                            line = $index + 1
                            message = "Plain server arbitrary-code block runs in the empty TestManager infobase; use the server (Extension) step for product metadata or data access."
                        })
                        $docStringWarnedContext = $true
                    } elseif (-not $docStringWarnedContext -and $docStringCodeContext -eq "client" -and $line -match $metadataManagerPattern) {
                        $warnings.Add([pscustomobject][ordered]@{
                            code = "ITL_VANESSA_LINT_CLIENT_METADATA"
                            path = $relativePath
                            line = $index + 1
                            message = "Client arbitrary-code block directly references a metadata manager; split server data access from client UI work."
                        })
                        $docStringWarnedContext = $true
                    } elseif (-not $docStringWarnedContext -and $docStringCodeContext -in @("manager-server", "server") -and $line -match $clientModulePattern) {
                        $warnings.Add([pscustomobject][ordered]@{
                            code = "ITL_VANESSA_LINT_SERVER_CLIENT_MODULE"
                            path = $relativePath
                            line = $index + 1
                            message = "Server arbitrary-code block references a client-only module name; split server data access from client UI work."
                        })
                        $docStringWarnedContext = $true
                    }
                }
                if (($docStringMarkers % 2) -eq 1) {
                    $insideDocString = $false
                    $pendingCodeContext = ""
                    $docStringCodeContext = ""
                }
                continue
            }
            if ($docStringMarkers -gt 0) {
                if (($docStringMarkers % 2) -eq 1) {
                    $insideDocString = $true
                    $docStringCodeContext = $pendingCodeContext
                    $docStringWarnedState = $false
                    $docStringWarnedContext = $false
                    $docStringWarnedConsole = $false
                }
                continue
            }

            if (($trimmed.StartsWith("|") -or $line -match $stepPattern) -and -not $trimmed.StartsWith("#")) {
                foreach ($quotedValue in @($quotedValuePattern.Matches($line))) {
                    if ($quotedValue.Length -le 2) { continue }
                    $innerValue = $quotedValue.Value.Substring(1, $quotedValue.Length - 2)
                    if ($innerValue.Contains("''")) {
                        $warnings.Add([pscustomobject][ordered]@{
                            code = "ITL_VANESSA_LINT_APOSTROPHE"
                            path = $relativePath
                            line = $index + 1
                            message = "Doubled apostrophe in a single-quoted Gherkin value; use \'."
                        })
                        break
                    }
                }
            }
            if ($warnings.Count -ge $MaxWarnings) { break }

            if ($line -match $scenarioPattern) {
                $positionPending = $false
                $positionTableRows = 0
                $hasReliablePosition = $false
                continue
            }
            if (-not $trimmed -or $trimmed.StartsWith("#") -or $trimmed.StartsWith("@")) { continue }

            if ($trimmed.StartsWith("|")) {
                if ($positionPending) {
                    $tableValue = ($trimmed -replace '[|''"\s]', '')
                    if ($tableValue) { $positionTableRows++ }
                    if ($positionTableRows -ge 2) { $hasReliablePosition = $true }
                }
                continue
            }

            if ($line -match $stepPattern -and $line.IndexOf($currentRowPhrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                if (-not $hasReliablePosition) {
                    $warnings.Add([pscustomobject][ordered]@{
                        code = "ITL_VANESSA_LINT_CURRENT_ROW"
                        path = $relativePath
                        line = $index + 1
                        message = "Current-row selection has no immediately preceding concrete row/key positioning."
                    })
                }
                $positionPending = $false
                $positionTableRows = 0
                $hasReliablePosition = $false
                continue
            }
            if ($warnings.Count -ge $MaxWarnings) { break }

            $isPositionStep = $false
            foreach ($phrase in $positionPhrases) {
                if ($line -match $stepPattern -and $line.IndexOf($phrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $isPositionStep = $true
                    break
                }
            }
            if ($isPositionStep) {
                $positionPending = $trimmed.EndsWith(":")
                $positionTableRows = 0
                $hasReliablePosition = -not $positionPending -and (
                    $quotedValuePattern.Matches($line).Count -gt 0 -or
                    $line -match '\$[^$]+\$|<[^>]+>'
                )
            } else {
                $positionPending = $false
                $positionTableRows = 0
                $hasReliablePosition = $false
            }

            if ($line -match $pausePattern) {
                $previousLine = $(if ($index -gt 0) { [string]$lines[$index - 1] } else { "" })
                if ($previousLine -notmatch '^\s*#\s*\S.{5,}\s*$') {
                    $warnings.Add([pscustomobject][ordered]@{
                        code = "ITL_VANESSA_LINT_BLIND_PAUSE"
                        path = $relativePath
                        line = $index + 1
                        message = "Blind pause has no immediate explanatory comment; prefer an observable-state wait."
                    })
                }
            }
        }
    }
    return @($warnings)
}

function Write-VanessaAuthoringLintWarnings {
    param([Parameter(Mandatory = $true)][object[]]$FeatureRecords)

    try {
        $warnings = @(Get-VanessaAuthoringLintWarnings -FeatureRecords $FeatureRecords -MaxWarnings 21)
    } catch {
        Write-Warning "Vanessa authoring lint [ITL_VANESSA_LINT_UNAVAILABLE]: source-only warnings could not be produced; verification continues."
        return
    }
    foreach ($warning in @($warnings | Select-Object -First 20)) {
        $safePath = ([string]$warning.path -replace '[\x00-\x1f\x7f]', "?")
        if ($safePath.Length -gt 240) { $safePath = $safePath.Substring(0, 240) }
        Write-Warning ("Vanessa authoring lint [{0}] {1}:{2}: {3}" -f $warning.code, $safePath, $warning.line, $warning.message)
    }
    if ($warnings.Count -gt 20) {
        Write-Warning "Vanessa authoring lint reached the 20-warning output limit; inspect the remaining changed .feature files locally."
    }
}

function Sync-ItlVanessaLibraries {
    $sourceRoot = Join-Path (Split-Path -Parent $script:Agent1cScriptRoot) "assets\vanessa-libraries"
    if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container -ErrorAction SilentlyContinue)) {
        throw "Managed Vanessa library assets are missing: $sourceRoot"
    }
    $featuresRoot = Resolve-ProjectPath (Get-VanessaFeaturesPath)
    $itlRoot = Join-Path $featuresRoot "Libraries\ITL"
    $projectRoot = (Resolve-Agent1cFullPath -Path $script:ProjectRoot).TrimEnd("\", "/")
    $normalizedItlRoot = Resolve-Agent1cFullPath -Path $itlRoot
    if (-not $normalizedItlRoot.StartsWith(($projectRoot + "\"), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to install managed Vanessa libraries outside the project root: $normalizedItlRoot"
    }

    New-Item -ItemType Directory -Force -Path $itlRoot | Out-Null
    $edition = Get-BaseConfigurationVersion
    $layers = @('Core')
    if ($edition) { $layers += $edition }
    foreach ($name in $layers) {
        $source = Join-Path $sourceRoot $name
        $target = Join-Path $itlRoot $name
        if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "Managed Vanessa library layer is missing: $source" }
        if (Test-Path -LiteralPath $target -ErrorAction SilentlyContinue) { Remove-Item -LiteralPath $target -Recurse -Force }
        Copy-Item -LiteralPath $source -Destination $target -Recurse -Force
    }
    foreach ($other in @('PM4','PM5')) {
        if ($other -eq $edition) { continue }
        $inactive = Join-Path $itlRoot $other
        if (Test-Path -LiteralPath $inactive -ErrorAction SilentlyContinue) { Remove-Item -LiteralPath $inactive -Recurse -Force }
    }
    Write-Host "Managed Vanessa libraries: $($layers -join ' + ') ($itlRoot)"
}

function Assert-VanessaVerificationPreflight {
    param([ValidateSet("implicit", "command", "repair", "explicit")][string]$Trigger = "command", [string[]]$ExplicitComponents = @())
    $ItlVerificationTreeRead = @{}

    $decision = Get-ItlVerificationExecutionDecision -Component "vanessa" -Trigger $Trigger -ExplicitComponents $ExplicitComponents
    if (-not $decision.run) { return }

    $featuresPath = Get-VanessaFeaturesPath
    $resolved = Resolve-ProjectPath $featuresPath
    if ((Get-VerificationModel) -eq 'change' -and -not (Test-ItlDiagnosticVerificationScope) -and @(Get-VanessaApplicationFeatureFiles -FeaturePath $featuresPath).Count -eq 0) {
        $yaxunit = Get-ItlVerificationExecutionDecision -Component 'yaxunit' -Trigger $Trigger -ExplicitComponents $ExplicitComponents
        $currentPlan = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned:$yaxunit.run
        if ($null -ne $currentPlan -and $currentPlan.mode -eq 'reuse' -and @(Get-VanessaApplicationFeatureFiles -FeaturePath $featuresPath).Count -eq 0) {
            # An observed current obligation has no saved UI runner to preflight.
            # Completion still requires its receipt, loaded target and event log.
            return
        }
    }
    if (-not (Test-Path -LiteralPath $resolved -ErrorAction SilentlyContinue)) {
        Set-RunFailureContext -Category "missing-suite" -RequiredAction "/itl-verify-fix"
        throw "missing-suite: Vanessa testsPath was not found: $resolved"
    }

    $featureFiles = @(Get-VanessaFeatureFiles -FeaturePath $featuresPath)
    Assert-VanessaFeatureByteSafety -FeatureFiles $featureFiles

    $applicationFeatures = @(Get-VanessaApplicationFeatureFiles -FeaturePath $featuresPath)
    if ($applicationFeatures.Count -eq 0) {
        Set-RunFailureContext -Category "missing-suite" -RequiredAction "/itl-verify-fix"
        throw "missing-suite: no application .feature files found under '$featuresPath'. Libraries do not count as product coverage."
    }

    $changed = @(Get-VanessaChangedFeatureRecords)
    if ($changed.Count -gt 0) {
        Write-VanessaAuthoringLintWarnings -FeatureRecords $changed
    }

    # Resolve the same execution scope as the cycle, without retaining a plan
    # across the load: preparation may change the inputs or proof identity.
    $yaxunit = Get-ItlVerificationExecutionDecision -Component 'yaxunit' -Trigger $Trigger -ExplicitComponents $ExplicitComponents
    $selectionPlan = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned:$yaxunit.run
    if ($null -ne $selectionPlan -and $selectionPlan.mode -eq 'reuse') { return }
    $selectedFeatureFiles = if ($null -ne $selectionPlan) { @($selectionPlan.selectedFeatureFiles) } else { $applicationFeatures }
    try {
        Get-VanessaTestClientTopology -FeatureFiles $selectedFeatureFiles -FilterTags $VanessaFilterTags | Out-Null
    } catch {
        Set-RunFailureContext -Category $(if ($_.Exception.Message -match '^ITL_VANESSA_TEST_FIXTURE_') { 'test-fixture' } else { 'runner' }) -RequiredAction '/itl-verify-fix'
        throw
    }
}

function New-VanessaRunDirectory {
    $reportsRoot = Resolve-ProjectPath (Get-VanessaReportsPath)
    New-Item -ItemType Directory -Force -Path $reportsRoot | Out-Null
    $runDirectory = Join-Path $reportsRoot ("run-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff"))
    New-Item -ItemType Directory -Force -Path $runDirectory | Out-Null
    return $runDirectory
}

function Get-StringSha256 {
    param([string]$Value)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = (Get-Utf8Encoding).GetBytes([string]$Value)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Read-SharedTextFile {
    param([string]$Path)

    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $buffer = New-Object byte[] $stream.Length
        $read = $stream.Read($buffer, 0, $buffer.Length)
        if ($read -lt $buffer.Length) {
            [Array]::Resize([ref]$buffer, $read)
        }
    } finally {
        $stream.Dispose()
    }

    if ($buffer.Length -ge 3 -and $buffer[0] -eq 0xEF -and $buffer[1] -eq 0xBB -and $buffer[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($buffer, 3, $buffer.Length - 3)
    }
    if ($buffer.Length -ge 2 -and $buffer[0] -eq 0xFF -and $buffer[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($buffer, 2, $buffer.Length - 2)
    }
    if ($buffer.Length -ge 2 -and $buffer[0] -eq 0xFE -and $buffer[1] -eq 0xFF) {
        return [System.Text.Encoding]::BigEndianUnicode.GetString($buffer, 2, $buffer.Length - 2)
    }
    return (Get-Utf8Encoding).GetString($buffer)
}

function Get-DevBranchEventLogDirectory {
    param([object]$State)

    $kind = Get-StateValue -State $State -Name "infoBaseKind" -Default "file"
    if ($kind -ne "file") {
        throw "Vanessa event log gate requires a local file development branch infobase. Current branch infobase kind: $kind"
    }

    $infoBasePath = Require-Value "devBranchInfoBasePath" (Get-StateValue -State $State -Name "devBranchInfoBasePath")
    $resolvedInfoBasePath = Resolve-InfoBasePath $infoBasePath
    return (Join-Path $resolvedInfoBasePath "1Cv8Log")
}

function Get-VanessaEventLogLevels {
    $raw = [string](Get-EnvValue -Name "VANESSA_EVENT_LOG_LEVELS" -Default "Error")
    $levels = @($raw -split "[,;]" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($levels.Count -eq 0) {
        $levels = @("Error")
    }
    return @($levels | ForEach-Object { Normalize-OneCEventLogLevel -Value $_ } | Where-Object { $_ } | Sort-Object -Unique)
}

function Get-VanessaEventLogClockSkewSeconds {
    $value = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_EVENT_LOG_CLOCK_SKEW_SECONDS" -Default 5) -Default 5
    if ($value -lt 0) {
        throw "Invalid VANESSA_EVENT_LOG_CLOCK_SKEW_SECONDS '$value'. Use 0 or a positive value."
    }
    return $value
}

function Get-VanessaEventLogReader {
    $reader = [string](Get-EnvValue -Name "VANESSA_EVENT_LOG_READER" -Default "auto")
    $reader = $reader.Trim().ToLowerInvariant()
    if (-not $reader) {
        $reader = "auto"
    }
    if (@("auto", "direct", "fallback") -notcontains $reader) {
        throw "Invalid VANESSA_EVENT_LOG_READER '$reader'. Use auto, direct, or fallback."
    }
    return $reader
}

function Get-VanessaTestTimeoutSeconds {
    $value = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_TIMEOUT_SECONDS" -Default 1800) -Default 1800
    if ($value -le 0) {
        throw "Invalid VANESSA_TEST_TIMEOUT_SECONDS '$value'. Use a positive number of seconds."
    }
    return $value
}

# Seconds per feature (JUnit testsuite name = the feature title) of one run.
function Get-VanessaJUnitFeatureSeconds {
    param([string]$Path)
    $features = [ordered]@{}
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $features }
    try {
        [xml]$xml = Read-Utf8Text -Path $Path
        foreach ($suite in @($xml.SelectNodes('//*[local-name()="testsuite" and not(ancestor::*[local-name()="testsuite"])]'))) {
            $name = ([string]$suite.GetAttribute('name')).Trim()
            $seconds = 0.0
            if (-not $name -or -not [double]::TryParse([string]$suite.GetAttribute('time'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds) -or $seconds -le 0) { continue }
            if ($features.Count -ge 200) { break }
            $features[$name] = [int][Math]::Ceiling([double]$features[$name] + $seconds)
        }
    } catch { }
    return $features
}

function Get-VanessaFeatureTitle {
    param([string]$Path)
    $reader = $null
    try {
        $reader = [IO.StreamReader]::new($Path, [Text.Encoding]::UTF8, $true)
        while ($null -ne ($line = $reader.ReadLine())) {
            $match = [regex]::Match($line, '^\s*(?:Функционал|Функциональность|Feature)\s*:\s*(?<title>.+?)\s*$')
            if ($match.Success) { return $match.Groups['title'].Value }
        }
    } catch { }
    finally { if ($reader) { $reader.Dispose() } }
    return ''
}

# The run budget follows recorded durations of the selected features (PM5
# itldev/branch4, 2026-11-16/17: green runs of 2700-3500 s failed the fixed
# 1800 s default). An explicit VANESSA_TEST_TIMEOUT_SECONDS always wins. The
# estimate is the startup allowance plus 1.5 x the 90th percentile of each
# selected feature's last runs, never below the default nor above 4 x it.
function Get-VanessaRunTimeoutBudget {
    param([string[]]$FeatureFiles = @(), [AllowNull()][object]$State = $null)

    $default = 1800
    if ($null -ne (Get-EnvValue -Name "VANESSA_TEST_TIMEOUT_SECONDS")) {
        return [pscustomobject]@{ seconds = Get-VanessaTestTimeoutSeconds; source = 'setting VANESSA_TEST_TIMEOUT_SECONDS' }
    }
    $history = @{}
    if (Get-Command Get-ItlCheckFeatureDurations -CommandType Function -ErrorAction SilentlyContinue) {
        $history = Get-ItlCheckFeatureDurations -State $State
    }
    $titles = @($FeatureFiles | ForEach-Object { Get-VanessaFeatureTitle -Path $_ } | Where-Object { $_ } | Select-Object -Unique)
    $estimate = 120.0
    $known = 0
    foreach ($title in $titles) {
        if (-not $history.ContainsKey($title)) { continue }
        $values = @($history[$title] | Sort-Object)
        $rank = [int][Math]::Ceiling(0.9 * $values.Count) - 1
        $estimate += 1.5 * [double]$values[[Math]::Max(0, $rank)]
        $known++
    }
    $seconds = [int][Math]::Min(4 * $default, [Math]::Max($default, [Math]::Ceiling($estimate)))
    $source = if ($seconds -gt $default) { "history of $known of $($titles.Count) selected features" } else { 'default' }
    return [pscustomobject]@{ seconds = $seconds; source = $source }
}

function Normalize-OneCEventLogLevel {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    $normalized = ([string]$Value).Trim()
    $lower = $normalized.ToLowerInvariant()
    $ruErrorStem = -join ([char[]](0x043E, 0x0448, 0x0438, 0x0431))
    $ruWarningStem = -join ([char[]](0x043F, 0x0440, 0x0435, 0x0434))
    $ruInfoStem = -join ([char[]](0x0438, 0x043D, 0x0444, 0x043E))
    $ruNoteStem = -join ([char[]](0x043F, 0x0440, 0x0438, 0x043C))

    if (@("e", "error", "4") -contains $lower -or $lower.Contains($ruErrorStem)) {
        return "Error"
    }
    if (@("w", "warning", "warn", "3") -contains $lower -or $lower.Contains($ruWarningStem)) {
        return "Warning"
    }
    if (@("i", "info", "information", "2") -contains $lower -or $lower.Contains($ruInfoStem)) {
        return "Info"
    }
    if (@("n", "note", "1") -contains $lower -or $lower.Contains($ruNoteStem)) {
        return "Info"
    }
    return ""
}

function ConvertFrom-OneCEventLogDate {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }

    $text = ([string]$Value).Trim().Trim('"')
    $styles = [System.Globalization.DateTimeStyles]::AssumeLocal
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $parsed = [datetime]::MinValue
    if ($text -match '^\d{14}$' -and [datetime]::TryParseExact($text, "yyyyMMddHHmmss", $culture, $styles, [ref]$parsed)) {
        return $parsed
    }
    if ($text -match '^\d{8}T\d{6}$' -and [datetime]::TryParseExact($text, "yyyyMMddTHHmmss", $culture, $styles, [ref]$parsed)) {
        return $parsed
    }
    if ([datetime]::TryParse($text, $culture, $styles, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Get-OneCBracketRecords {
    param([string]$Text)

    $records = New-Object System.Collections.ArrayList
    $depth = 0
    $start = -1
    $inString = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($ch -eq '"') {
                if (($i + 1) -lt $Text.Length -and $Text[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = $false
            }
            continue
        }

        if ($ch -eq '"') {
            $inString = $true
            continue
        }
        if ($ch -eq '{') {
            if ($depth -eq 0) {
                $start = $i
            }
            $depth++
            continue
        }
        if ($ch -eq '}') {
            if ($depth -gt 0) {
                $depth--
                if ($depth -eq 0 -and $start -ge 0) {
                    [void]$records.Add($Text.Substring($start, $i - $start + 1))
                    $start = -1
                }
            }
        }
    }

    return @($records)
}

function Invoke-OneCBracketRecordStream {
    param(
        [string]$Path,
        [scriptblock]$OnRecord,
        [int64]$StartOffset = 0,
        [int64]$EndOffset = -1
    )

    $reader = $null
    $sourceStream = $null
    $snapshotStream = $null
    $builder = New-Object System.Text.StringBuilder
    $depth = 0
    $inString = $false
    try {
        $sourceStream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($EndOffset -lt 0) { $EndOffset = [int64]$sourceStream.Length }
        if ($StartOffset -lt 0 -or $EndOffset -lt $StartOffset -or $EndOffset -gt [int64]$sourceStream.Length) {
            throw "EVENT_LOG_SEGMENT_RANGE_INVALID: path=$Path; start=$StartOffset; end=$EndOffset; length=$($sourceStream.Length)"
        }

        [void]$sourceStream.Seek($StartOffset, [System.IO.SeekOrigin]::Begin)
        $snapshotLength = [int64]$EndOffset - $StartOffset
        $snapshotStream = New-Object System.IO.MemoryStream
        $buffer = New-Object byte[] 65536
        $remaining = $snapshotLength
        while ($remaining -gt 0) {
            $requested = [int][Math]::Min([int64]$buffer.Length, $remaining)
            $read = $sourceStream.Read($buffer, 0, $requested)
            if ($read -le 0) {
                throw "EVENT_LOG_SEGMENT_RANGE_CHANGED: path=$Path; start=$StartOffset; end=$EndOffset; remaining=$remaining"
            }
            $snapshotStream.Write($buffer, 0, $read)
            $remaining -= $read
        }
        $snapshotStream.Position = 0
        $reader = New-Object System.IO.StreamReader($snapshotStream, [System.Text.Encoding]::UTF8, $true)
        while ($null -ne ($line = $reader.ReadLine())) {
            for ($i = 0; $i -lt $line.Length; $i++) {
                $ch = $line[$i]
                if ($depth -eq 0 -and $ch -ne '{') {
                    continue
                }

                [void]$builder.Append($ch)
                if ($inString) {
                    if ($ch -eq '"') {
                        if (($i + 1) -lt $line.Length -and $line[$i + 1] -eq '"') {
                            [void]$builder.Append($line[$i + 1])
                            $i++
                        } else {
                            $inString = $false
                        }
                    }
                    continue
                }

                if ($ch -eq '"') {
                    $inString = $true
                } elseif ($ch -eq '{') {
                    $depth++
                } elseif ($ch -eq '}') {
                    $depth--
                    if ($depth -eq 0) {
                        & $OnRecord $builder.ToString()
                        [void]$builder.Clear()
                    }
                }
            }
            if ($depth -gt 0) {
                [void]$builder.Append("`n")
            }
        }
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        elseif ($null -ne $snapshotStream) { $snapshotStream.Dispose() }
        if ($null -ne $sourceStream) { $sourceStream.Dispose() }
    }

    if ($depth -ne 0) {
        throw "Incomplete bracket record in 1C event log segment: $Path"
    }
}

function Get-OneCBracketTopLevelFields {
    param([string]$Text)

    $source = ([string]$Text).Trim()
    if ($source.Length -lt 2 -or $source[0] -ne '{' -or $source[$source.Length - 1] -ne '}') {
        throw "Invalid bracket record in 1C event log."
    }

    $rawFields = New-Object System.Collections.ArrayList
    $builder = New-Object System.Text.StringBuilder
    $nestedDepth = 0
    $inString = $false
    for ($index = 1; $index -lt ($source.Length - 1); $index++) {
        $character = $source[$index]
        if ($inString) {
            [void]$builder.Append($character)
            if ($character -eq '"') {
                if (($index + 1) -lt ($source.Length - 1) -and $source[$index + 1] -eq '"') {
                    [void]$builder.Append($source[$index + 1])
                    $index++
                } else {
                    $inString = $false
                }
            }
            continue
        }

        if ($character -eq '"') {
            $inString = $true
            [void]$builder.Append($character)
            continue
        }
        if ($character -eq '{') {
            $nestedDepth++
            [void]$builder.Append($character)
            continue
        }
        if ($character -eq '}') {
            if ($nestedDepth -le 0) {
                throw "Invalid nested bracket depth in 1C event log record."
            }
            $nestedDepth--
            [void]$builder.Append($character)
            continue
        }
        if ($character -eq ',' -and $nestedDepth -eq 0) {
            [void]$rawFields.Add($builder.ToString().Trim())
            [void]$builder.Clear()
            continue
        }
        [void]$builder.Append($character)
    }
    if ($inString -or $nestedDepth -ne 0) {
        throw "Incomplete top-level field in 1C event log record."
    }
    [void]$rawFields.Add($builder.ToString().Trim())

    return @($rawFields | ForEach-Object {
        $raw = [string]$_
        $quoted = $raw.Length -ge 2 -and $raw[0] -eq '"' -and $raw[$raw.Length - 1] -eq '"'
        [pscustomobject]@{
            raw = $raw
            quoted = $quoted
            value = $(if ($quoted) { $raw.Substring(1, $raw.Length - 2).Replace('""', '"') } else { $raw })
        }
    })
}

function Read-OneCEventLogDictionary {
    param([string]$Path)

    $eventNames = @{}
    $metadataNames = @{}
    $processRecord = {
        param($record)
        $fields = @(Get-OneCBracketTopLevelFields -Text $record)
        if ($fields.Count -eq 3 -and [string]$fields[0].value -eq "4") {
            $eventNames[[string]$fields[2].value] = [string]$fields[1].value
        } elseif ($fields.Count -eq 4 -and [string]$fields[0].value -eq "5") {
            $metadataNames[[string]$fields[3].value] = [string]$fields[2].value
        }
    }
    Invoke-OneCBracketRecordStream -Path $Path -OnRecord $processRecord
    return [pscustomobject]@{
        eventNames = $eventNames
        metadataNames = $metadataNames
    }
}

function Resolve-OneCEventLogDictionaryValue {
    param(
        [hashtable]$Values,
        [AllowNull()][string]$Key,
        [string]$FallbackPrefix
    )

    $normalizedKey = ([string]$Key).Trim()
    if (-not $normalizedKey -or $normalizedKey -eq "0") { return "" }
    if ($null -ne $Values -and $Values.ContainsKey($normalizedKey)) {
        return [string]$Values[$normalizedKey]
    }
    if ($normalizedKey -notmatch '^\d+$') { return $normalizedKey }
    return "$FallbackPrefix$normalizedKey"
}

function Normalize-EventLogSignaturePart {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    $text = ([string]$Value).ToLowerInvariant()
    $text = $text -replace '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '<guid>'
    $text = $text -replace '\b\d{4}[-./]\d{2}[-./]\d{2}[t\s]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?\b', '<datetime>'
    $text = $text -replace '\b\d{8,}\b', '<num>'
    $text = $text -replace '(?i)[a-z]:\\[^\s,;"]+', '<path>'
    $text = $text -replace '\s+', ' '
    return $text.Trim()
}

function New-EventLogErrorSignature {
    param([object]$Event)

    $parts = @(
        (Get-StateValue -State $Event -Name "level" -Default ""),
        (Get-StateValue -State $Event -Name "event" -Default ""),
        (Get-StateValue -State $Event -Name "metadata" -Default ""),
        (Get-StateValue -State $Event -Name "dataPresentation" -Default ""),
        (Get-StateValue -State $Event -Name "comment" -Default "")
    ) | ForEach-Object { Normalize-EventLogSignaturePart -Value $_ }

    $joined = ($parts -join "|")
    if (-not $joined.Trim("|")) {
        $joined = Normalize-EventLogSignaturePart -Value (Get-StateValue -State $Event -Name "raw" -Default "")
    }
    return (Get-StringSha256 -Value $joined)
}

function ConvertFrom-OneCEventLogRecord {
    param(
        [string]$RecordText,
        [object]$Dictionary = $null,
        [hashtable]$WantedLevels = $null,
        [Nullable[datetime]]$StartTime = $null,
        [Nullable[datetime]]$EndTime = $null
    )

    $fields = @(Get-OneCBracketTopLevelFields -Text $RecordText)
    if ($fields.Count -eq 0) {
        return $null
    }

    $date = ConvertFrom-OneCEventLogDate -Value ([string]$fields[0].value)
    if ($null -eq $date) {
        return $null
    }

    $sequential = $fields.Count -ge 13 -and (Normalize-OneCEventLogLevel -Value ([string]$fields[8].value))
    $level = if ($sequential) {
        Normalize-OneCEventLogLevel -Value ([string]$fields[8].value)
    } elseif ($fields.Count -ge 2) {
        Normalize-OneCEventLogLevel -Value ([string]$fields[1].value)
    } else { "" }
    if (-not $level) {
        throw "EVENT_LOG_RECORD_LEVEL_UNRESOLVED: $($RecordText.Substring(0, [Math]::Min(240, $RecordText.Length)))"
    }
    if ($null -ne $WantedLevels -and $WantedLevels.Count -gt 0 -and -not $WantedLevels.ContainsKey($level)) {
        return $null
    }
    if ($null -ne $StartTime -and $date -lt $StartTime) {
        return $null
    }
    if ($null -ne $EndTime -and $date -gt $EndTime) {
        return $null
    }

    $event = if ($sequential) {
        Resolve-OneCEventLogDictionaryValue `
            -Values $(if ($null -ne $Dictionary) { $Dictionary.eventNames } else { $null }) `
            -Key ([string]$fields[7].value) `
            -FallbackPrefix "event-id:"
    } elseif ($fields.Count -ge 3) { [string]$fields[2].value } else { "" }
    $comment = if ($sequential -and $fields.Count -ge 10) {
        [string]$fields[9].value
    } elseif ($fields.Count -ge 6) { [string]$fields[5].value } else { "" }
    $metadata = if ($sequential -and $fields.Count -ge 11) {
        Resolve-OneCEventLogDictionaryValue `
            -Values $(if ($null -ne $Dictionary) { $Dictionary.metadataNames } else { $null }) `
            -Key ([string]$fields[10].value) `
            -FallbackPrefix "metadata-id:"
    } elseif ($fields.Count -ge 4) { [string]$fields[3].value } else { "" }
    $dataPresentation = if ($sequential -and $fields.Count -ge 13) {
        [string]$fields[12].value
    } elseif ($fields.Count -ge 5) { [string]$fields[4].value } else { "" }

    $eventObject = [pscustomobject]@{
        date = $date
        level = $level
        event = $event
        metadata = $metadata
        dataPresentation = $dataPresentation
        comment = $comment
        raw = $RecordText
    }
    $eventObject | Add-Member -NotePropertyName signature -NotePropertyValue (New-EventLogErrorSignature -Event $eventObject) -Force
    return $eventObject
}

function Read-OneCEventLogDirect {
    param(
        [object]$State,
        [Nullable[datetime]]$StartTime = $null,
        [Nullable[datetime]]$EndTime = $null,
        [string[]]$Levels = (Get-VanessaEventLogLevels),
        [string[]]$SegmentPaths = @(),
        [object[]]$SegmentSelections = @()
    )

    $scanArguments = @{} + $PSBoundParameters
    Invoke-WithRunStatusHeartbeat -Body { Read-OneCEventLogDirectCore @scanArguments }
}

function Read-OneCEventLogDirectCore {
    param(
        [object]$State,
        [Nullable[datetime]]$StartTime = $null,
        [Nullable[datetime]]$EndTime = $null,
        [string[]]$Levels = (Get-VanessaEventLogLevels),
        [string[]]$SegmentPaths = @(),
        [object[]]$SegmentSelections = @()
    )

    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    if (-not (Test-Path -LiteralPath $logDirectory -PathType Container -ErrorAction SilentlyContinue)) {
        throw "1C event log directory was not found: $logDirectory"
    }

    $lgfPath = Join-Path $logDirectory "1Cv8.lgf"
    $lgpFiles = @(
        if (@($SegmentSelections).Count -gt 0) {
            $SegmentSelections | ForEach-Object { Get-Item -LiteralPath $_.path -ErrorAction Stop } | Sort-Object Name
        } elseif (@($SegmentPaths).Count -gt 0) {
            $SegmentPaths | ForEach-Object { Get-Item -LiteralPath $_ -ErrorAction Stop } | Sort-Object Name
        } else {
            Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgp" -ErrorAction SilentlyContinue | Sort-Object Name
        }
    )
    $lgdFiles = @(Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgd" -ErrorAction SilentlyContinue)
    if (-not (Test-Path -LiteralPath $lgfPath -PathType Leaf -ErrorAction SilentlyContinue) -and $lgdFiles.Count -gt 0) {
        throw "Unsupported SQLite 1C event log format (.lgd) in '$logDirectory'. ITL verify requires sequential 8.3.22+ .lgf/.lgp event logs."
    }
    if (-not (Test-Path -LiteralPath $lgfPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "1C event log header 1Cv8.lgf was not found: $lgfPath"
    }
    if ($lgpFiles.Count -eq 0) {
        return @()
    }

    $dictionary = Read-OneCEventLogDictionary -Path $lgfPath

    $wantedLevels = @{}
    foreach ($level in $Levels) {
        if ($level) {
            $wantedLevels[$level] = $true
        }
    }

    $events = New-Object System.Collections.ArrayList
    foreach ($file in $lgpFiles) {
        $startOffset = 0
        $endOffset = [int64]$file.Length
        if (@($SegmentSelections).Count -gt 0) {
            $selection = @($SegmentSelections | Where-Object { [string]$_.path -eq $file.FullName } | Select-Object -First 1)
            if ($selection.Count -gt 0) {
                $startOffset = [int64]$selection[0].startOffset
                $endOffset = [int64](Get-StateValue -State $selection[0] -Name "endOffset" -Default $endOffset)
            }
        }
        $processRecord = {
            param($record)
            $event = ConvertFrom-OneCEventLogRecord -RecordText $record -Dictionary $dictionary -WantedLevels $wantedLevels -StartTime $StartTime -EndTime $EndTime
            if ($null -eq $event) {
                return
            }
            [void]$events.Add($event)
        }
        Invoke-OneCBracketRecordStream -Path $file.FullName -OnRecord $processRecord -StartOffset $startOffset -EndOffset $endOffset
    }
    return @($events)
}

function Get-DevBranchEventLogSignatureCacheRoot {
    param([object]$State)

    # Installed-project cache path contract: .agent-1c/event-log-signature-cache/
    $mainRoot = [string](Get-StateValue -State $State -Name "mainWorktreePath" -Default "")
    if (-not $mainRoot) {
        $mainRoot = [string](Get-StateValue -State $State -Name "stateProjectRoot" -Default $script:ProjectRoot)
    }
    return (Join-Path $mainRoot ".agent-1c\event-log-signature-cache")
}

function Get-DevBranchEventLogSourceKey {
    param([object]$State)

    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    $lgfPath = Join-Path $logDirectory "1Cv8.lgf"
    if (-not (Test-Path -LiteralPath $lgfPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "1C event log header 1Cv8.lgf was not found: $lgfPath"
    }
    $header = Get-Item -LiteralPath $lgfPath -ErrorAction Stop
    $kind = [string](Get-StateValue -State $State -Name "infoBaseKind" -Default "file")
    $normalizedLogDirectory = (Resolve-Agent1cFullPath -Path $logDirectory).ToLowerInvariant()
    return (Get-StringSha256 -Value ("$kind|$normalizedLogDirectory|$($header.CreationTimeUtc.Ticks)"))
}

function Get-OneCEventLogSafeTailOffset {
    param([string]$Path)

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.Length -le 0) { return [int64]0 }
    $windowLength = [int][Math]::Min([int64](1024 * 1024), [int64]$file.Length)
    $windowStart = [int64]$file.Length - $windowLength
    $buffer = New-Object byte[] $windowLength
    $stream = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        [void]$stream.Seek($windowStart, [System.IO.SeekOrigin]::Begin)
        $read = $stream.Read($buffer, 0, $buffer.Length)
    } finally { $stream.Dispose() }
    for ($index = $read - 2; $index -ge 0; $index--) {
        if ($buffer[$index] -eq 0x0A -and $buffer[$index + 1] -eq 0x7B) {
            return [int64]($windowStart + $index + 1)
        }
    }
    return [int64]0
}

function New-DevBranchEventLogCursor {
    param(
        [object]$State,
        [string]$Path
    )

    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    $files = @(Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgp" -ErrorAction SilentlyContinue | Sort-Object Name)
    $active = $files | Select-Object -Last 1
    $segments = @()
    foreach ($file in $files) {
        $segments += [ordered]@{
            name = $file.Name
            length = [int64]$file.Length
            lastWriteTimeUtc = $file.LastWriteTimeUtc.ToString("o")
            startOffset = $(if ($null -ne $active -and $file.FullName -eq $active.FullName) { Get-OneCEventLogSafeTailOffset -Path $file.FullName } else { $null })
        }
    }
    $sourceKeyKind = "event-log-header"
    $sourceKey = try {
        Get-DevBranchEventLogSourceKey -State $State
    } catch {
        $sourceKeyKind = "provisional-path"
        $kind = [string](Get-StateValue -State $State -Name "infoBaseKind" -Default "file")
        $normalizedLogDirectory = (Resolve-Agent1cFullPath -Path $logDirectory).ToLowerInvariant()
        Get-StringSha256 -Value ("$kind|$normalizedLogDirectory|pending-event-log-header")
    }
    $cursor = [ordered]@{
        schemaVersion = 1
        sourceKey = $sourceKey
        sourceKeyKind = $sourceKeyKind
        capturedAt = (Get-Date).ToUniversalTime().ToString("o")
        activeSegment = $(if ($null -ne $active) { $active.Name } else { "" })
        segments = @($segments)
    }
    Write-Utf8TextAtomic -Path $Path -Value (($cursor | ConvertTo-Json -Depth 6) + [Environment]::NewLine)
    return $Path
}

function Get-DevBranchEventLogPendingCursorPath {
    param([object]$State)

    $safeName = [string](Get-StateValue -State $State -Name "safeDevBranchName" -Default "")
    if (-not $safeName) {
        $safeName = ConvertTo-SafeName ([string](Get-StateValue -State $State -Name "devBranchName" -Default "current"))
    }
    $stateProjectRoot = [string](Get-StateValue -State $State -Name "stateProjectRoot" -Default $script:ProjectRoot)
    return (Join-Path $stateProjectRoot ".agent-1c\event-log-cursors\$safeName.pending.json")
}

function Read-DevBranchEventLogCursorInfo {
    param([string]$Path)

    $cursor = Read-Utf8Text -Path $Path | ConvertFrom-Json
    $capturedAt = [datetime]::MinValue
    # New PowerShell JSON readers deserialize ISO timestamps automatically.
    # Keep that instant instead of stringifying it with a different culture
    # before parsing; Windows PowerShell still supplies the original string.
    if ($cursor.capturedAt -is [datetime]) {
        $capturedAt = [datetime]$cursor.capturedAt
    } elseif ($cursor.capturedAt -is [datetimeoffset]) {
        $capturedAt = ([datetimeoffset]$cursor.capturedAt).UtcDateTime
    } elseif (-not [datetime]::TryParse([string]$cursor.capturedAt,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind, [ref]$capturedAt)) {
        throw "Event log cursor capturedAt is invalid: $Path"
    }
    return [pscustomobject]@{
        path = $Path
        sourceKey = [string]$cursor.sourceKey
        capturedAt = $capturedAt
        activeSegment = [string]$cursor.activeSegment
    }
}

function Ensure-DevBranchEventLogPendingCursor {
    param(
        [object]$State,
        [string]$Reason = "workflow-operation"
    )

    $path = Get-DevBranchEventLogPendingCursorPath -State $State
    $created = -not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)
    if ($created) {
        New-DevBranchEventLogCursor -State $State -Path $path | Out-Null
        $previousCheck = [string](Get-StateValue -State $State -Name "lastVanessaEventLogCheckedUntil" -Default "")
        if ($previousCheck) {
            $baselineAtText = [string](Get-StateValue -State $State -Name "eventLogBaselineCreatedAt" -Default "")
            if (-not $baselineAtText) {
                $baselinePath = [string](Get-StateValue -State $State -Name "eventLogBaselinePath" -Default "")
                if ($baselinePath -and (Test-Path -LiteralPath $baselinePath -PathType Leaf -ErrorAction SilentlyContinue)) {
                    try { $baselineAtText = [string]((Read-Utf8Text -Path $baselinePath | ConvertFrom-Json).createdAt) } catch { $baselineAtText = "" }
                }
            }
            $baselineAt = [datetime]::MinValue
            if ($baselineAtText -and [datetime]::TryParse($baselineAtText, [ref]$baselineAt)) {
                $migrationCursor = Read-Utf8Text -Path $path | ConvertFrom-Json
                $physicalCapturedAt = [string]$migrationCursor.capturedAt
                $migrationCursor.capturedAt = $baselineAt.ToString("o")
                $migrationCursor | Add-Member -NotePropertyName fallbackRequired -NotePropertyValue $true -Force
                $migrationCursor | Add-Member -NotePropertyName boundaryKind -NotePropertyValue "baseline-migration" -Force
                $migrationCursor | Add-Member -NotePropertyName physicalCapturedAt -NotePropertyValue $physicalCapturedAt -Force
                Write-Utf8TextAtomic -Path $path -Value (($migrationCursor | ConvertTo-Json -Depth 6) + [Environment]::NewLine)
            }
        }
    }
    $info = Read-DevBranchEventLogCursorInfo -Path $path
    $result = [pscustomobject]@{
        path = $info.path
        sourceKey = $info.sourceKey
        capturedAt = $info.capturedAt
        activeSegment = $info.activeSegment
        reason = $Reason
        created = $created
    }

    $statePath = [string](Get-StateValue -State $State -Name "statePath" -Default "")
    if ($statePath -and (Test-Path -LiteralPath $statePath -PathType Leaf -ErrorAction SilentlyContinue)) {
        Update-DevBranchState -State $State -Updates @{
            eventLogPendingCursorPath = $path
            eventLogPendingCursorCreatedAt = $info.capturedAt.ToString("o")
            eventLogPendingCursorSourceKey = $info.sourceKey
            eventLogPendingCursorReason = $(if ($created) { $Reason } else { [string](Get-StateValue -State $State -Name "eventLogPendingCursorReason" -Default $Reason) })
        }
    }
    return $result
}

function Complete-DevBranchEventLogObservation {
    param(
        [object]$State,
        [ValidateSet("passed", "failed")][string]$Status,
        [string]$Fingerprint = "",
        [string]$ReportPath = ""
    )

    $path = Get-DevBranchEventLogPendingCursorPath -State $State
    $previous = $null
    if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
        try { $previous = Read-DevBranchEventLogCursorInfo -Path $path } catch { $previous = $null }
    }
    New-DevBranchEventLogCursor -State $State -Path $path | Out-Null
    $current = Read-DevBranchEventLogCursorInfo -Path $path
    $updates = @{
        eventLogPendingCursorPath = $path
        eventLogPendingCursorCreatedAt = $current.capturedAt.ToString("o")
        eventLogPendingCursorSourceKey = $current.sourceKey
        eventLogPendingCursorReason = "verification-boundary"
        lastEventLogObservationStatus = $Status
        lastEventLogObservationStartedAt = $(if ($null -ne $previous) { $previous.capturedAt.ToString("o") } else { "" })
        lastEventLogObservationCompletedAt = $current.capturedAt.ToString("o")
    }
    if ($Status -eq "failed") {
        $updates["eventLogDebtStatus"] = "failed"
        $updates["eventLogDebtFingerprint"] = $Fingerprint
        $updates["eventLogDebtReportPath"] = $ReportPath
        $updates["eventLogDebtDetectedAt"] = $current.capturedAt.ToString("o")
    }
    return $updates
}

function Resolve-DevBranchEventLogDebt {
    param(
        [object]$State,
        [object]$Verification,
        [string]$Fingerprint,
        [ValidateSet("implicit", "command", "repair", "explicit")][string]$Trigger = "command"
    )

    $updates = @{}
    $newErrorCount = [int](Get-StateValue -State $Verification -Name "newErrorCount" -Default 0)
    if ([string]$Verification.status -eq "failed" -and $newErrorCount -gt 0) {
        $updates["eventLogDebtStatus"] = "failed"
        $updates["eventLogDebtFingerprint"] = $Fingerprint
        $updates["eventLogDebtReportPath"] = [string](Get-StateValue -State $Verification -Name "reportPath" -Default "")
        $updates["eventLogDebtDetectedAt"] = (Get-Date).ToString("o")
        return [pscustomobject]@{ verification = $Verification; updates = $updates }
    }

    $debtStatus = [string](Get-StateValue -State $State -Name "eventLogDebtStatus" -Default "")
    if ([string]$Verification.status -eq "passed" -and $debtStatus -eq "failed") {
        $debtFingerprint = [string](Get-StateValue -State $State -Name "eventLogDebtFingerprint" -Default "")
        if ($Trigger -ne "repair" -and $debtFingerprint -eq $Fingerprint) {
            $reportPath = [string](Get-StateValue -State $State -Name "eventLogDebtReportPath" -Default "")
            $Verification = [pscustomobject]@{
                status = "failed"
                reason = "A previous event-log failure remains unresolved for the same verification fingerprint. Fix an error the branch causes, acknowledge one the agent provoked intentionally or one unrelated to the branch task with acknowledge-event-log-errors, or use /itl-verify-fix before accepting a clean retry. Previous evidence: $reportPath"
                reader = [string](Get-StateValue -State $Verification -Name "reader" -Default "")
                baselinePath = [string](Get-StateValue -State $Verification -Name "baselinePath" -Default "")
                reportPath = $reportPath
                newErrorCount = 0
                legacyErrorCount = [int](Get-StateValue -State $Verification -Name "legacyErrorCount" -Default 0)
                checkedUntil = Get-StateValue -State $Verification -Name "checkedUntil" -Default (Get-Date)
                scannedBytes = [int64](Get-StateValue -State $Verification -Name "scannedBytes" -Default 0)
                scanMode = [string](Get-StateValue -State $Verification -Name "scanMode" -Default "cursor")
            }
            $updates["eventLogDebtStatus"] = "failed"
            $updates["eventLogDebtFingerprint"] = $debtFingerprint
            $updates["eventLogDebtReportPath"] = $reportPath
        } else {
            $updates["eventLogDebtStatus"] = ""
            $updates["eventLogDebtFingerprint"] = ""
            $updates["eventLogDebtReportPath"] = ""
            $updates["eventLogDebtDetectedAt"] = ""
        }
    }
    return [pscustomobject]@{ verification = $Verification; updates = $updates }
}

function Get-DevBranchEventLogObjectList {
    # Get-StateValue treats an array of objects as blank (objects stringify to
    # empty text), so object lists are read from the property directly.
    param([AllowNull()][object]$Object, [string]$Name)

    if ($null -eq $Object) { return @() }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return @() }
    return @($property.Value | Where-Object { $null -ne $_ })
}

function Get-DevBranchEventLogAcknowledgements {
    # Error signatures the agent decided not to fix: provoked intentionally,
    # such as a tested business refusal, or unrelated to the branch task. They
    # live in branch state, apart from the
    # baseline file whose signature list fork restore compares byte for byte.
    param([object]$State)

    $result = @{}
    foreach ($entry in @(Get-DevBranchEventLogObjectList -Object $State -Name "eventLogAcknowledgements")) {
        if ($null -eq $entry) { continue }
        $signature = [string](Get-StateValue -State $entry -Name "signature" -Default "")
        if ($signature) { $result[$signature] = $entry }
    }
    return $result
}

function Add-DevBranchEventLogAcknowledgement {
    # The agent's own decision that new event-log errors it observed were
    # provoked on purpose or are unrelated to the branch task. It accepts only
    # signatures from the last failed report, keeps them with the report's
    # origin and relation facts for the rest of the branch and clears the
    # event-log debt once every error of the debt report is acknowledged.
    param([string[]]$Signatures = @(), [string]$Reason = "")

    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation "acknowledge-event-log-errors"
    $requested = @($Signatures | ForEach-Object { ([string]$_) -split '[,;\s]+' } |
        ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Sort-Object -Unique)
    if ($requested.Count -eq 0 -or [string]::IsNullOrWhiteSpace($Reason)) {
        throw "EVENT_LOG_ACKNOWLEDGE_INVALID: pass -EventLogSignatures with signature values from the failed event-log report and -EventLogAcknowledgeReason stating the agent's decision and evidence: provoked intentionally, or unrelated to the branch task."
    }

    $reportPaths = @(@("eventLogDebtReportPath", "lastEventLogOnlyReportPath", "lastVanessaEventLogNewErrorsPath") |
        ForEach-Object { [string](Get-StateValue -State $state -Name $_ -Default "") } | Where-Object { $_ } | Select-Object -Unique)
    $observed = @{}
    $reportSignatures = @{}
    foreach ($path in $reportPaths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)) { continue }
        $report = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop
        $signatures = @()
        foreach ($item in @(Get-DevBranchEventLogObjectList -Object $report -Name "errors")) {
            $signature = [string](Get-StateValue -State $item -Name "signature" -Default "")
            if (-not $signature) { continue }
            $signatures += $signature
            if (-not $observed.ContainsKey($signature)) { $observed[$signature] = [pscustomobject]@{ item = $item; reportPath = $path } }
        }
        $reportSignatures[$path] = @($signatures)
    }
    $unknown = @($requested | Where-Object { -not $observed.ContainsKey($_) })
    if ($unknown.Count -gt 0) {
        $searched = if ($reportPaths.Count -gt 0) { $reportPaths -join "; " } else { "<none>" }
        throw "EVENT_LOG_ACKNOWLEDGE_SIGNATURE_UNKNOWN: $($unknown -join ', ') is not a new error of the last event-log reports ($searched). Acknowledge only signatures the gate reported."
    }

    $existing = @(Get-DevBranchEventLogObjectList -Object $state -Name "eventLogAcknowledgements")
    $known = Get-DevBranchEventLogAcknowledgements -State $state
    $now = (Get-Date).ToString("o")
    $added = @()
    foreach ($signature in $requested) {
        if ($known.ContainsKey($signature)) { continue }
        $source = $observed[$signature]
        $comment = [string](Get-StateValue -State $source.item -Name "comment" -Default "")
        $message = [string](@(($comment -split "`r?`n") | Where-Object { $_.Trim() }) | Select-Object -First 1)
        $entry = [pscustomobject][ordered]@{
            signature = $signature
            reason = $Reason.Trim()
            acknowledgedAt = $now
            reportPath = $source.reportPath
            event = [string](Get-StateValue -State $source.item -Name "event" -Default "")
            message = $message.Substring(0, [Math]::Min($message.Length, 300))
            origin = [string](Get-StateValue -State $source.item -Name "origin" -Default "")
            relation = [string](Get-StateValue -State $source.item -Name "relation" -Default "")
        }
        $added += $entry
        $known[$signature] = $entry
    }

    $updates = @{ eventLogAcknowledgements = @($existing + $added) }
    $debtCleared = $false
    $remaining = @()
    if ([string](Get-StateValue -State $state -Name "eventLogDebtStatus" -Default "") -eq "failed") {
        $debtReport = [string](Get-StateValue -State $state -Name "eventLogDebtReportPath" -Default "")
        if ($debtReport -and $reportSignatures.ContainsKey($debtReport)) {
            $remaining = @($reportSignatures[$debtReport] | Where-Object { -not $known.ContainsKey($_) } | Sort-Object -Unique)
            if ($remaining.Count -eq 0) {
                $updates["eventLogDebtStatus"] = ""
                $updates["eventLogDebtFingerprint"] = ""
                $updates["eventLogDebtReportPath"] = ""
                $updates["eventLogDebtDetectedAt"] = ""
                $debtCleared = $true
            }
        }
    }
    Update-DevBranchState -State $state -Updates $updates

    $debtOpen = [string](Get-StateValue -State $state -Name "eventLogDebtStatus" -Default "") -eq "failed" -and -not $debtCleared
    Write-Host "Event-log acknowledgement: $($added.Count) new, $($requested.Count - $added.Count) already acknowledged; branch total $($known.Count). Reason: $($Reason.Trim())"
    $nextAction = if ($debtOpen -and $remaining.Count -gt 0) {
        "Fix or acknowledge the remaining new error signature(s) ($($remaining -join ', ')), then repeat the original check. A source change also starts a new verification fingerprint."
    } elseif ($debtOpen) {
        "The event-log debt report is unavailable; fix the cause and repeat the original check, or use /itl-verify-fix."
    } else {
        "Repeat the original check; acknowledged signatures no longer block this branch."
    }
    Write-Host "Next: $nextAction"
    return [pscustomobject][ordered]@{
        status = "acknowledged"
        acknowledged = @($requested)
        added = $added.Count
        branchAcknowledgedCount = $known.Count
        debtCleared = $debtCleared
        remainingSignatures = @($remaining)
        nextAction = $nextAction
    }
}

function Test-OneCEventLogSegmentMayOverlapFallbackWindow {
    param(
        [System.IO.FileInfo]$File,
        [datetime]$Threshold
    )

    if ($File.LastWriteTimeUtc -ge $Threshold) { return $true }
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($File.Name)
    if ($stem -match '^(?<date>\d{8})') {
        $segmentDate = [datetime]::MinValue
        if ([datetime]::TryParseExact(
            [string]$Matches.date,
            "yyyyMMdd",
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal,
            [ref]$segmentDate
        )) {
            return $segmentDate.Date -ge $Threshold.Date
        }
    }

    # An unfamiliar segment name is safer to scan than to silently omit. This
    # path is only used after a corrupt/mismatched cursor or truncation.
    return $true
}

function Get-DevBranchEventLogDeltaSelection {
    param(
        [object]$State,
        [string]$CursorPath,
        [datetime]$FallbackStartTime
    )

    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    $files = @(Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgp" -ErrorAction SilentlyContinue | Sort-Object Name)
    $mode = "cursor"
    $cursor = $null
    try {
        if (-not (Test-Path -LiteralPath $CursorPath -PathType Leaf)) { throw "cursor file is missing" }
        $cursor = Read-Utf8Text -Path $CursorPath | ConvertFrom-Json
        if ([int](Get-StateValue -State $cursor -Name "schemaVersion" -Default 0) -ne 1) { throw "cursor schema is invalid" }
        if ([string]$cursor.sourceKey -ne (Get-DevBranchEventLogSourceKey -State $State)) { throw "cursor source changed" }
        if ([bool](Get-StateValue -State $cursor -Name "fallbackRequired" -Default $false)) {
            Write-Host "[WARN] Event log cursor requests a one-time bounded fallback scan from its migration boundary."
            $mode = "fallback"
        }
    } catch {
        Write-Host "[WARN] Event log cursor cannot be used; scanning run-period segments: $($_.Exception.Message)"
        $mode = "fallback"
    }

    $selections = @()
    if ($mode -eq "cursor") {
        $captured = @{}
        foreach ($segment in @($cursor.segments)) { $captured[[string]$segment.name] = $segment }
        $activeName = [string]$cursor.activeSegment
        $activeFile = $files | Where-Object Name -eq $activeName | Select-Object -First 1
        if ($activeName -and (-not $captured.ContainsKey($activeName) -or $null -eq $activeFile -or [int64]$activeFile.Length -lt [int64]$captured[$activeName].length)) {
            Write-Host "[WARN] Event log active segment rotated or truncated; scanning run-period segments."
            $mode = "fallback"
        } else {
            foreach ($file in $files) {
                if (-not $captured.ContainsKey($file.Name)) {
                    $selections += [pscustomobject]@{ path = $file.FullName; startOffset = [int64]0 }
                    continue
                }
                $before = $captured[$file.Name]
                if ($file.Name -eq $activeName) {
                    $selections += [pscustomobject]@{ path = $file.FullName; startOffset = [int64]$before.startOffset }
                } elseif ([int64]$file.Length -ne [int64]$before.length -or $file.LastWriteTimeUtc.ToString("o") -ne [string]$before.lastWriteTimeUtc) {
                    $selections += [pscustomobject]@{ path = $file.FullName; startOffset = [int64]0 }
                }
            }
        }
    }

    if ($mode -eq "fallback") {
        $threshold = $FallbackStartTime.ToUniversalTime().AddMinutes(-1)
        $selections = @($files | Where-Object { Test-OneCEventLogSegmentMayOverlapFallbackWindow -File $_ -Threshold $threshold } | ForEach-Object {
            [pscustomobject]@{ path = $_.FullName; startOffset = [int64]0 }
        })
    }

    $scannedBytes = [int64]0
    foreach ($selection in $selections) {
        $item = Get-Item -LiteralPath $selection.path
        $scannedBytes += [Math]::Max([int64]0, [int64]$item.Length - [int64]$selection.startOffset)
    }
    return [pscustomobject]@{
        mode = $mode
        selections = @($selections)
        scannedBytes = $scannedBytes
    }
}

function Get-OneCEventLogFileRangeSha256 {
    param(
        [string]$Path,
        [int64]$Offset,
        [int]$Length
    )

    if ($Length -le 0) { return (Get-StringSha256 -Value "") }
    $buffer = New-Object byte[] $Length
    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $read = $stream.Read($buffer, 0, $buffer.Length)
        if ($read -ne $Length) {
            throw "EVENT_LOG_SEGMENT_RANGE_CHANGED: path=$Path; offset=$Offset; expected=$Length; actual=$read"
        }
    } finally { $stream.Dispose() }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($buffer))).Replace("-", "").ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Test-OneCEventLogCompleteBoundary {
    param(
        [string]$Path,
        [int64]$EndOffset = -1
    )

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($EndOffset -lt 0) { $EndOffset = [int64]$file.Length }
    if ($EndOffset -lt 0 -or $EndOffset -gt [int64]$file.Length) { return $false }
    if ($EndOffset -eq 0) { return $true }
    $length = [int][Math]::Min([int64]4096, $EndOffset)
    $offset = $EndOffset - $length
    $buffer = New-Object byte[] $length
    $stream = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin)
        $read = $stream.Read($buffer, 0, $buffer.Length)
    } finally { $stream.Dispose() }
    for ($index = $read - 1; $index -ge 0; $index--) {
        if ($buffer[$index] -in @(0x09, 0x0A, 0x0D, 0x20)) { continue }
        return $buffer[$index] -eq 0x7D
    }
    return $true
}

function Get-OneCEventLogSegmentProof {
    param(
        [System.IO.FileInfo]$File,
        [int64]$EndOffset = -1
    )

    if ($EndOffset -lt 0) { $EndOffset = [int64]$File.Length }
    if ($EndOffset -lt 0 -or $EndOffset -gt [int64]$File.Length) {
        throw "EVENT_LOG_SEGMENT_RANGE_INVALID: path=$($File.FullName); end=$EndOffset; length=$($File.Length)"
    }
    $probeLength = [int][Math]::Min([int64]4096, $EndOffset)
    $boundaryStart = $EndOffset - $probeLength
    return [ordered]@{
        creationTimeUtcTicks = [int64]$File.CreationTimeUtc.Ticks
        prefixLength = $probeLength
        prefixSha256 = Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset 0 -Length $probeLength
        boundaryStart = $boundaryStart
        boundaryLength = $probeLength
        boundarySha256 = Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset $boundaryStart -Length $probeLength
        completeBoundary = Test-OneCEventLogCompleteBoundary -Path $File.FullName -EndOffset $EndOffset
    }
}

function Test-OneCEventLogCapturedLastWriteMatches {
    param(
        [System.IO.FileInfo]$File,
        [object]$CapturedLastWriteTimeUtc
    )

    if ($null -eq $CapturedLastWriteTimeUtc) { return $false }
    $capturedUtc = $null
    if ($CapturedLastWriteTimeUtc -is [datetime]) {
        $capturedUtc = ([datetime]$CapturedLastWriteTimeUtc).ToUniversalTime()
    } else {
        $parsed = [System.DateTimeOffset]::MinValue
        if (-not [System.DateTimeOffset]::TryParse(
            [string]$CapturedLastWriteTimeUtc,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal,
            [ref]$parsed
        )) {
            return $false
        }
        $capturedUtc = $parsed.UtcDateTime
    }
    return [int64]$File.LastWriteTimeUtc.Ticks -eq [int64]$capturedUtc.Ticks
}

function Test-OneCEventLogCachedSnapshotIdentity {
    param(
        [System.IO.FileInfo]$File,
        [object]$Cached
    )

    if ([int64](Get-StateValue -State $Cached -Name "length" -Default -1) -ne [int64]$File.Length) { return $false }
    if (-not (Test-OneCEventLogCapturedLastWriteMatches -File $File -CapturedLastWriteTimeUtc (Get-StateValue -State $Cached -Name "lastWriteTimeUtc" -Default $null))) { return $false }
    if ([int64](Get-StateValue -State $Cached -Name "creationTimeUtcTicks" -Default -1) -ne [int64]$File.CreationTimeUtc.Ticks) { return $false }

    $prefixLength = [int](Get-StateValue -State $Cached -Name "prefixLength" -Default -1)
    $boundaryStart = [int64](Get-StateValue -State $Cached -Name "boundaryStart" -Default -1)
    $boundaryLength = [int](Get-StateValue -State $Cached -Name "boundaryLength" -Default -1)
    if ($prefixLength -lt 0 -or $boundaryStart -lt 0 -or $boundaryLength -lt 0 -or ($boundaryStart + $boundaryLength) -gt [int64]$File.Length) { return $false }
    if ((Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset 0 -Length $prefixLength) -ne [string](Get-StateValue -State $Cached -Name "prefixSha256" -Default "")) { return $false }
    if ((Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset $boundaryStart -Length $boundaryLength) -ne [string](Get-StateValue -State $Cached -Name "boundarySha256" -Default "")) { return $false }
    return $true
}

function Test-OneCEventLogAppendOnlyChange {
    param(
        [System.IO.FileInfo]$File,
        [object]$Cached
    )

    $cachedLength = [int64](Get-StateValue -State $Cached -Name "length" -Default -1)
    if ($cachedLength -lt 0 -or [int64]$File.Length -le $cachedLength) { return $false }
    if (-not [bool](Get-StateValue -State $Cached -Name "completeBoundary" -Default $false)) { return $false }
    if (-not (Test-OneCEventLogCompleteBoundary -Path $File.FullName)) { return $false }
    if ([int64](Get-StateValue -State $Cached -Name "creationTimeUtcTicks" -Default -1) -ne [int64]$File.CreationTimeUtc.Ticks) { return $false }

    $prefixLength = [int](Get-StateValue -State $Cached -Name "prefixLength" -Default -1)
    $boundaryStart = [int64](Get-StateValue -State $Cached -Name "boundaryStart" -Default -1)
    $boundaryLength = [int](Get-StateValue -State $Cached -Name "boundaryLength" -Default -1)
    if ($prefixLength -lt 0 -or $boundaryStart -lt 0 -or $boundaryLength -lt 0 -or ($boundaryStart + $boundaryLength) -gt $cachedLength) { return $false }
    if ((Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset 0 -Length $prefixLength) -ne [string](Get-StateValue -State $Cached -Name "prefixSha256" -Default "")) { return $false }
    if ((Get-OneCEventLogFileRangeSha256 -Path $File.FullName -Offset $boundaryStart -Length $boundaryLength) -ne [string](Get-StateValue -State $Cached -Name "boundarySha256" -Default "")) { return $false }
    return $true
}

function Test-OneCEventLogSegmentMayOverlapBaselineWindow {
    param(
        [System.IO.FileInfo]$File,
        [datetime]$StartTime
    )

    $stem = [System.IO.Path]::GetFileNameWithoutExtension($File.Name)
    if ($stem -match '^(?<date>\d{8})') {
        $segmentDate = [datetime]::MinValue
        if ([datetime]::TryParseExact(
            [string]$Matches.date,
            "yyyyMMdd",
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeLocal,
            [ref]$segmentDate
        )) {
            return $segmentDate.Date -ge $StartTime.Date
        }
    }

    return $File.LastWriteTime -ge $StartTime
}

function Get-OneCEventLogBoundedTailStartOffset {
    param(
        [string]$Path,
        [int64]$MaxBytes
    )

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    $length = [int64]$file.Length
    if ($length -le 0 -or $MaxBytes -le 0) { return $length }
    if ($length -le $MaxBytes) { return [int64]0 }

    $windowStart = [Math]::Max([int64]0, $length - $MaxBytes)
    $chunkSize = 65536
    $stream = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $position = $windowStart
        $previousByte = -1
        if ($position -gt 0) {
            [void]$stream.Seek($position - 1, [System.IO.SeekOrigin]::Begin)
            $previousByte = $stream.ReadByte()
        }
        while ($position -lt $length) {
            $primaryLength = [int][Math]::Min([int64]$chunkSize, $length - $position)
            $readLength = [int][Math]::Min([int64]($chunkSize + 16), $length - $position)
            $buffer = New-Object byte[] $readLength
            [void]$stream.Seek($position, [System.IO.SeekOrigin]::Begin)
            $read = $stream.Read($buffer, 0, $buffer.Length)
            if ($read -ne $readLength) {
                throw "EVENT_LOG_SEGMENT_RANGE_CHANGED: path=$($file.FullName); offset=$position; expected=$readLength; actual=$read"
            }

            for ($index = 0; $index -lt $primaryLength -and $index -le ($read - 16); $index++) {
                $byteBefore = $(if ($index -eq 0) { $previousByte } else { $buffer[$index - 1] })
                if (($position + $index) -gt 0 -and $byteBefore -ne 0x0A) { continue }
                if ($buffer[$index] -ne 0x7B -or $buffer[$index + 15] -ne 0x2C) { continue }
                $isTimestamp = $true
                for ($digit = 1; $digit -le 14; $digit++) {
                    if ($buffer[$index + $digit] -lt 0x30 -or $buffer[$index + $digit] -gt 0x39) {
                        $isTimestamp = $false
                        break
                    }
                }
                if ($isTimestamp) { return [int64]($position + $index) }
            }
            $previousByte = $buffer[$primaryLength - 1]
            $position += $primaryLength
        }
    } finally { $stream.Dispose() }
    return $length
}

function Read-SourceLatestEventLogBaselineWithCache {
    param(
        [object]$State,
        [int64]$BootstrapTailBytes = 1048576,
        [switch]$BestEffort
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    $sourceKey = Get-DevBranchEventLogSourceKey -State $State
    $cacheRoot = Get-DevBranchEventLogSignatureCacheRoot -State $State
    $cachePath = Join-Path $cacheRoot ($sourceKey + ".json")
    $latest = @(
        Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgp" -ErrorAction SilentlyContinue |
            Sort-Object Name |
            Select-Object -Last 1
    )
    if ($latest.Count -eq 0) {
        $stopwatch.Stop()
        return [pscustomobject]@{
            reader = "direct-stream"
            cacheStatus = "empty-source-log"
            cachePath = $cachePath
            sourceKey = $sourceKey
            segmentCount = 0
            errorCount = 0
            signatureCount = 0
            signatures = @()
            logDirectory = $logDirectory
            durationMs = [int64]$stopwatch.ElapsedMilliseconds
            scannedBytes = [int64]0
            scanMode = "empty"
            coverage = "empty"
            failedSegmentCount = 0
            failures = @()
        }
    }

    $file = Get-Item -LiteralPath $latest[0].FullName -ErrorAction Stop
    $cached = $null
    $cacheSchema = 0
    if (Test-Path -LiteralPath $cachePath -PathType Leaf -ErrorAction SilentlyContinue) {
        try {
            $candidate = Read-Utf8Text -Path $cachePath | ConvertFrom-Json
            $cacheSchema = [int](Get-StateValue -State $candidate -Name "schemaVersion" -Default 0)
            if ($cacheSchema -notin @(2, 3) -or
                [string](Get-StateValue -State $candidate -Name "sourceKey" -Default "") -ne $sourceKey) {
                throw "incompatible cache schema or source key"
            }
            $cached = @($candidate.segments | Where-Object { [string]$_.name -eq $file.Name } | Select-Object -Last 1)
            if ($cached.Count -gt 0) { $cached = $cached[0] } else { $cached = $null }
        } catch {
            Write-Host "[WARN] Source event log cursor cache is damaged or incompatible; using only the bounded tail of the latest segment: $cachePath"
            $cached = $null
            $cacheSchema = 0
        }
    }

    $snapshotLength = [int64]$file.Length
    $lastWrite = $file.LastWriteTimeUtc.ToString("o")
    $events = @()
    $signatures = @()
    $errorCount = 0
    $startOffset = $snapshotLength
    $coverageStartOffset = [int64]-1
    $scanMode = "tail"
    $coverage = "empty"
    $cacheStatus = "rebuilt"
    $failures = @()

    try {
        $unchanged = $null -ne $cached -and (Test-OneCEventLogCachedSnapshotIdentity -File $file -Cached $cached)
        if ($unchanged) {
            $signatures = @($cached.signatures | Where-Object { $_ } | Sort-Object -Unique)
            $errorCount = [int](Get-StateValue -State $cached -Name "errorCount" -Default $signatures.Count)
            $startOffset = $snapshotLength
            $coverageStartOffset = [int64](Get-StateValue -State $cached -Name "coverageStartOffset" -Default -1)
            $scanMode = "unchanged"
            $coverage = [string](Get-StateValue -State $cached -Name "coverage" -Default "inherited")
            $cacheStatus = $(if ($cacheSchema -eq 3) { "hit" } else { "migrated" })
        } elseif ($null -ne $cached -and (Test-OneCEventLogAppendOnlyChange -File $file -Cached $cached)) {
            $startOffset = [int64]$cached.length
            $events = @(Read-OneCEventLogDirect -State $State -Levels @("Error") -SegmentSelections @([pscustomobject]@{
                path = $file.FullName
                startOffset = $startOffset
                endOffset = $snapshotLength
            }))
            $signatures = @(
                @($cached.signatures) + @($events | ForEach-Object { $_.signature }) |
                    Where-Object { $_ } |
                    Sort-Object -Unique
            )
            $errorCount = [int](Get-StateValue -State $cached -Name "errorCount" -Default 0) + $events.Count
            $coverageStartOffset = [int64](Get-StateValue -State $cached -Name "coverageStartOffset" -Default -1)
            $scanMode = "append"
            $coverage = [string](Get-StateValue -State $cached -Name "coverage" -Default "inherited")
            $cacheStatus = "updated"
        } else {
            $startOffset = Get-OneCEventLogBoundedTailStartOffset -Path $file.FullName -MaxBytes $BootstrapTailBytes
            if ($startOffset -lt $snapshotLength) {
                $events = @(Read-OneCEventLogDirect -State $State -Levels @("Error") -SegmentSelections @([pscustomobject]@{
                    path = $file.FullName
                    startOffset = $startOffset
                    endOffset = $snapshotLength
                }))
            }
            $signatures = @($events | ForEach-Object { $_.signature } | Where-Object { $_ } | Sort-Object -Unique)
            $errorCount = $events.Count
            $coverageStartOffset = $startOffset
            $scanMode = $(if ($startOffset -ge $snapshotLength) { "empty-bootstrap" } else { "tail" })
            $coverage = $(if ($startOffset -eq 0) { "full-small-segment" } elseif ($startOffset -ge $snapshotLength) { "empty" } else { "tail" })
            $cacheStatus = "rebuilt"
        }

        $proofFile = Get-Item -LiteralPath $file.FullName -ErrorAction Stop
        $proof = Get-OneCEventLogSegmentProof -File $proofFile -EndOffset $snapshotLength
        if (-not [bool]$proof.completeBoundary) {
            throw "EVENT_LOG_SEGMENT_UNSAFE_BOUNDARY: latest source segment does not end at a complete record boundary: $($file.FullName)"
        }
        $segment = [ordered]@{
            name = $file.Name
            length = $snapshotLength
            lastWriteTimeUtc = $lastWrite
            errorCount = $errorCount
            signatureCount = $signatures.Count
            signatures = @($signatures)
            scanMode = $scanMode
            coverage = $coverage
            coverageStartOffset = $coverageStartOffset
            creationTimeUtcTicks = $proof.creationTimeUtcTicks
            prefixLength = $proof.prefixLength
            prefixSha256 = $proof.prefixSha256
            boundaryStart = $proof.boundaryStart
            boundaryLength = $proof.boundaryLength
            boundarySha256 = $proof.boundarySha256
            completeBoundary = $proof.completeBoundary
        }
        New-Item -ItemType Directory -Force -Path $cacheRoot | Out-Null
        $cachePayload = [ordered]@{
            schemaVersion = 3
            sourceKey = $sourceKey
            reader = "direct-stream"
            scope = "latest-segment"
            bootstrapTailBytes = $BootstrapTailBytes
            updatedAt = (Get-Date).ToString("o")
            segments = @($segment)
        }
        Write-Utf8Text -Path $cachePath -Value (($cachePayload | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    } catch {
        if (-not $BestEffort) { throw }
        $failure = [ordered]@{ segment = $file.FullName; error = $_.Exception.Message }
        $failures += $failure
        Write-Host "[WARN] Latest source event log tail was skipped; seed baseline remains usable: $($file.FullName). $($_.Exception.Message)"
        if ($null -ne $cached) {
            $signatures = @($cached.signatures | Where-Object { $_ } | Sort-Object -Unique)
            $errorCount = [int](Get-StateValue -State $cached -Name "errorCount" -Default $signatures.Count)
            $coverage = [string](Get-StateValue -State $cached -Name "coverage" -Default "inherited")
        } else {
            $signatures = @()
            $errorCount = 0
            $coverage = "empty"
        }
        $scanMode = "failed-tail"
        $cacheStatus = "degraded"
    }

    $stopwatch.Stop()
    return [pscustomobject]@{
        reader = "direct-stream"
        cacheStatus = $cacheStatus
        cachePath = $cachePath
        sourceKey = $sourceKey
        segmentCount = 1
        errorCount = $errorCount
        signatureCount = $signatures.Count
        signatures = @($signatures)
        logDirectory = $logDirectory
        durationMs = [int64]$stopwatch.ElapsedMilliseconds
        scannedBytes = [int64]($snapshotLength - $startOffset)
        scanMode = $scanMode
        coverage = $coverage
        failedSegmentCount = $failures.Count
        failures = @($failures)
    }
}

function Read-DevBranchEventLogBaselineWithCache {
    param(
        [object]$State,
        [Nullable[datetime]]$StartTime = $null,
        [switch]$BestEffort
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $logDirectory = Get-DevBranchEventLogDirectory -State $State
    $sourceKey = Get-DevBranchEventLogSourceKey -State $State
    $cacheRoot = Get-DevBranchEventLogSignatureCacheRoot -State $State
    $cachePath = Join-Path $cacheRoot ($sourceKey + ".json")
    $cacheWindowStart = if ($null -ne $StartTime) { ([datetime]$StartTime).ToUniversalTime().ToString("o") } else { "" }
    $files = @(
        Get-ChildItem -LiteralPath $logDirectory -File -Filter "*.lgp" -ErrorAction SilentlyContinue |
            Where-Object { $null -eq $StartTime -or (Test-OneCEventLogSegmentMayOverlapBaselineWindow -File $_ -StartTime ([datetime]$StartTime)) } |
            Sort-Object Name
    )

    $cache = $null
    $cacheStatus = "rebuilt"
    if (Test-Path -LiteralPath $cachePath -PathType Leaf -ErrorAction SilentlyContinue) {
        try {
            $candidate = Read-Utf8Text -Path $cachePath | ConvertFrom-Json
            if ([int](Get-StateValue -State $candidate -Name "schemaVersion" -Default 0) -ne 2 -or
                [string](Get-StateValue -State $candidate -Name "sourceKey" -Default "") -ne $sourceKey) {
                throw "incompatible cache schema or source key"
            }
            if ([string](Get-StateValue -State $candidate -Name "windowStart" -Default "") -ne $cacheWindowStart) {
                Write-Host "Event log signature cache window changed; rebuilding the bounded source baseline."
            } else {
                $cache = $candidate
                $cacheStatus = "hit"
            }
        } catch {
            Write-Host "[WARN] Event log signature cache is damaged or incompatible; rebuilding it: $cachePath"
            $cache = $null
            $cacheStatus = "rebuilt"
        }
    }

    $cachedByName = @{}
    if ($null -ne $cache) {
        foreach ($segment in @($cache.segments)) {
            $cachedByName[[string]$segment.name] = $segment
        }
        $currentNames = @($files | ForEach-Object { $_.Name })
        if (@($cache.segments | Where-Object { $currentNames -notcontains [string]$_.name }).Count -gt 0) {
            $cacheStatus = "updated"
        }
    }

    $segments = @()
    $scannedBytes = [int64]0
    $appendSegmentCount = 0
    $fullSegmentCount = 0
    $failures = @()
    foreach ($file in $files) {
        $cached = if ($cachedByName.ContainsKey($file.Name)) { $cachedByName[$file.Name] } else { $null }
        $appendOnly = $false
        try {
            $snapshot = Get-Item -LiteralPath $file.FullName -ErrorAction Stop
            $snapshotLength = [int64]$snapshot.Length
            $lastWrite = $snapshot.LastWriteTimeUtc.ToString("o")
            $unchanged = $null -ne $cached -and
                [int64]$cached.length -eq $snapshotLength -and
                (Test-OneCEventLogCapturedLastWriteMatches -File $snapshot -CapturedLastWriteTimeUtc $cached.lastWriteTimeUtc)
            if ($unchanged) {
                $segments += $cached
                continue
            }

            if ($cacheStatus -eq "hit") { $cacheStatus = "updated" }
            $appendOnly = $null -ne $cached -and (Test-OneCEventLogAppendOnlyChange -File $snapshot -Cached $cached)
            if ($appendOnly) {
                $startOffset = [int64]$cached.length
                $events = @(Read-OneCEventLogDirect -State $State -StartTime $StartTime -Levels @("Error") -SegmentSelections @([pscustomobject]@{
                    path = $snapshot.FullName
                    startOffset = $startOffset
                    endOffset = $snapshotLength
                }))
                $signatures = @(
                    @($cached.signatures) + @($events | ForEach-Object { $_.signature }) |
                        Where-Object { $_ } |
                        Sort-Object -Unique
                )
                $errorCount = [int]$cached.errorCount + $events.Count
                $scanMode = "append"
                $scannedBytes += $snapshotLength - $startOffset
                $appendSegmentCount++
            } else {
                $events = @(Read-OneCEventLogDirect -State $State -StartTime $StartTime -Levels @("Error") -SegmentSelections @([pscustomobject]@{
                    path = $snapshot.FullName
                    startOffset = [int64]0
                    endOffset = $snapshotLength
                }))
                $signatures = @($events | ForEach-Object { $_.signature } | Where-Object { $_ } | Sort-Object -Unique)
                $errorCount = $events.Count
                $scanMode = "full"
                $scannedBytes += $snapshotLength
                $fullSegmentCount++
            }
            $proofFile = Get-Item -LiteralPath $snapshot.FullName -ErrorAction Stop
            $proof = Get-OneCEventLogSegmentProof -File $proofFile -EndOffset $snapshotLength
            if (-not [bool]$proof.completeBoundary) {
                throw "EVENT_LOG_SEGMENT_UNSAFE_BOUNDARY: full rescan did not reach a complete record boundary: $($file.FullName)"
            }
            $segments += [ordered]@{
                name = $snapshot.Name
                length = $snapshotLength
                lastWriteTimeUtc = $lastWrite
                errorCount = $errorCount
                signatureCount = $signatures.Count
                signatures = @($signatures)
                scanMode = $scanMode
                creationTimeUtcTicks = $proof.creationTimeUtcTicks
                prefixLength = $proof.prefixLength
                prefixSha256 = $proof.prefixSha256
                boundaryStart = $proof.boundaryStart
                boundaryLength = $proof.boundaryLength
                boundarySha256 = $proof.boundarySha256
                completeBoundary = $proof.completeBoundary
            }
        } catch {
            if (-not $BestEffort) { throw }
            $failure = [ordered]@{ segment = $file.FullName; error = $_.Exception.Message }
            $failures += $failure
            Write-Host "[WARN] Source event log segment was skipped; seed baseline remains usable: $($file.FullName). $($_.Exception.Message)"
            if ($appendOnly -and $null -ne $cached) {
                $segments += $cached
            }
        }
    }

    if ($cacheStatus -ne "hit") {
        New-Item -ItemType Directory -Force -Path $cacheRoot | Out-Null
        $cachePayload = [ordered]@{
            schemaVersion = 2
            sourceKey = $sourceKey
            reader = "direct-stream"
            windowStart = $cacheWindowStart
            updatedAt = (Get-Date).ToString("o")
            segments = @($segments)
        }
        Write-Utf8Text -Path $cachePath -Value (($cachePayload | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    }

    $allSignatures = @($segments | ForEach-Object { @($_.signatures) } | Where-Object { $_ } | Sort-Object -Unique)
    $errorCount = 0
    foreach ($segment in $segments) { $errorCount += [int]$segment.errorCount }
    $stopwatch.Stop()
    return [pscustomobject]@{
        reader = "direct-stream"
        cacheStatus = $cacheStatus
        cachePath = $cachePath
        sourceKey = $sourceKey
        segmentCount = $segments.Count
        errorCount = $errorCount
        signatureCount = $allSignatures.Count
        signatures = @($allSignatures)
        logDirectory = $logDirectory
        durationMs = [int64]$stopwatch.ElapsedMilliseconds
        scannedBytes = $scannedBytes
        appendSegmentCount = $appendSegmentCount
        fullSegmentCount = $fullSegmentCount
        failedSegmentCount = $failures.Count
        failures = @($failures)
    }
}

function Read-DevBranchEventLogBaselineData {
    param([object]$State)

    $reader = Get-VanessaEventLogReader
    $directError = $null
    if ($reader -eq "auto" -or $reader -eq "direct") {
        try {
            return (Read-DevBranchEventLogBaselineWithCache -State $State)
        } catch {
            $directError = $_
            if ($reader -eq "direct" -or $_.Exception.Message -match "Unsupported SQLite") { throw }
        }
    }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $readResult = Read-DevBranchEventLogErrors -State $State
        $signatures = @($readResult.events | ForEach-Object { $_.signature } | Where-Object { $_ } | Sort-Object -Unique)
        $stopwatch.Stop()
        return [pscustomobject]@{
            reader = $readResult.reader
            readerDurationMs = $readResult.durationMs
            scannedErrorCount = $readResult.errorCount
            cacheStatus = "not-applicable"
            cachePath = ""
            sourceKey = ""
            segmentCount = 0
            errorCount = @($readResult.events).Count
            signatureCount = $signatures.Count
            signatures = @($signatures)
            logDirectory = $readResult.logDirectory
            durationMs = [int64]$stopwatch.ElapsedMilliseconds
        }
    } catch {
        if ($null -ne $directError) {
            throw "Could not build event log baseline by direct reader or fallback exporter. Direct error: $($directError.Exception.Message). Fallback error: $($_.Exception.Message)"
        }
        throw
    }
}

function Get-EventLogExporterRootFile {
    return (Join-Path $script:ProjectRoot ".agents\skills\1c-workflow\tools\event-log-exporter\EventLogExporter.xml")
}

function Get-EventLogExporterEpfPath {
    return (Resolve-ProjectPath ".agent-1c/tools/event-log-exporter/EventLogExporter.epf")
}

function Ensure-EventLogExporterEpf {
    param([object]$State)

    $sourceRoot = Get-EventLogExporterRootFile
    if (-not (Test-Path -LiteralPath $sourceRoot -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "Event log exporter source was not found: $sourceRoot"
    }

    $epfPath = Get-EventLogExporterEpfPath
    $needsBuild = -not (Test-Path -LiteralPath $epfPath -PathType Leaf -ErrorAction SilentlyContinue)
    if (-not $needsBuild) {
        $epfFile = Get-Item -LiteralPath $epfPath
        $sourceNewest = @(Get-ChildItem -LiteralPath (Split-Path -Parent $sourceRoot) -Recurse -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1)[0]
        if ($null -ne $sourceNewest -and $sourceNewest.LastWriteTime -gt $epfFile.LastWriteTime) {
            $needsBuild = $true
        }
    }

    if ($needsBuild) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $epfPath) | Out-Null
        Invoke-Designer `
            -InfoBasePath $State.devBranchInfoBasePath `
            -InfoBaseKind $State.infoBaseKind `
            -DesignerArgs @("/LoadExternalDataProcessorOrReportFromFiles", $sourceRoot, $epfPath) | Out-Null
    }

    return $epfPath
}

function Read-OneCEventLogViaFallback {
    param(
        [object]$State,
        [Nullable[datetime]]$StartTime = $null,
        [Nullable[datetime]]$EndTime = $null,
        [string[]]$Levels = (Get-VanessaEventLogLevels)
    )

    $runRoot = Resolve-ProjectPath "build/event-log"
    New-Item -ItemType Directory -Force -Path $runRoot | Out-Null
    $runDirectory = Join-Path $runRoot ("export-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff"))
    New-Item -ItemType Directory -Force -Path $runDirectory | Out-Null
    $paramsPath = Join-Path $runDirectory "EventLogExportParams.json"
    $outputPath = Join-Path $runDirectory "EventLogExport.json"

    $payload = [ordered]@{
        startTime = $(if ($null -ne $StartTime) { $StartTime.ToString("o") } else { "" })
        endTime = $(if ($null -ne $EndTime) { $EndTime.ToString("o") } else { "" })
        levels = @($Levels)
        outputPath = $outputPath
    }
    Write-Utf8Text -Path $paramsPath -Value (($payload | ConvertTo-Json -Depth 5) + [Environment]::NewLine)

    $epfPath = Ensure-EventLogExporterEpf -State $State
    $command = "EventLogExport;Params=$paramsPath"
    try {
        Invoke-Enterprise `
            -InfoBasePath $State.devBranchInfoBasePath `
            -InfoBaseKind $State.infoBaseKind `
            -EnterpriseArgs @("/Execute", $epfPath, "/C$command") `
            -TimeoutSeconds (ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_EVENT_LOG_EXPORT_TIMEOUT_SECONDS" -Default 120) -Default 120) | Out-Null
    } catch {
        if (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue) {
            $diagnostic = Read-Utf8Text -Path $outputPath | ConvertFrom-Json
            if ([string]$diagnostic.status -eq "failure") {
                throw "Event log fallback exporter failed. Output: $outputPath. Error: $($diagnostic.errorMessage). Details: $($diagnostic.errorDetails)"
            }
        }
        throw
    }

    if (-not (Test-Path -LiteralPath $outputPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "Event log fallback exporter did not create output file: $outputPath"
    }

    $raw = Read-Utf8Text -Path $outputPath | ConvertFrom-Json
    if ([string]$raw.status -eq "failure") {
        throw "Event log fallback exporter failed. Output: $outputPath. Error: $($raw.errorMessage). Details: $($raw.errorDetails)"
    }

    $events = @()
    foreach ($item in @($raw.events)) {
        $event = [pscustomobject]@{
            date = [datetime]$item.date
            level = Normalize-OneCEventLogLevel -Value ([string]$item.level)
            event = [string]$item.event
            metadata = [string]$item.metadata
            dataPresentation = [string]$item.dataPresentation
            comment = [string]$item.comment
            raw = [string]$item.raw
        }
        $event | Add-Member -NotePropertyName signature -NotePropertyValue (New-EventLogErrorSignature -Event $event) -Force
        $events += $event
    }
    return @($events)
}

function Read-DevBranchEventLogErrors {
    param(
        [object]$State,
        [Nullable[datetime]]$StartTime = $null,
        [Nullable[datetime]]$EndTime = $null,
        [string]$CursorPath = ""
    )

    $reader = Get-VanessaEventLogReader
    $levels = Get-VanessaEventLogLevels
    $lastError = $null

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $delta = $null
    if ($CursorPath) {
        $delta = Get-DevBranchEventLogDeltaSelection -State $State -CursorPath $CursorPath -FallbackStartTime ([datetime]$StartTime)
    }
    $effectiveStartTime = $StartTime
    $effectiveEndTime = $EndTime
    if ($null -ne $delta -and $delta.mode -eq "cursor") {
        # The byte cursor is authoritative for segment selection, while a
        # skew-tolerant timestamp removes the deliberately repeated safe-tail
        # record without discarding a newly appended record whose 1C clock is
        # slightly behind the workflow clock.
        $effectiveStartTime = $(if ($null -ne $StartTime) { ([datetime]$StartTime).AddSeconds(-(Get-VanessaEventLogClockSkewSeconds)) } else { $null })
        $effectiveEndTime = $null
    }
    if ($reader -eq "auto" -or $reader -eq "direct") {
        try {
            $events = if ($null -ne $delta) {
                @(Read-OneCEventLogDirect -State $State -StartTime $effectiveStartTime -EndTime $effectiveEndTime -Levels $levels -SegmentSelections $delta.selections)
            } else {
                @(Read-OneCEventLogDirect -State $State -StartTime $StartTime -EndTime $EndTime -Levels $levels)
            }
            $stopwatch.Stop()
            return [pscustomobject]@{
                reader = "direct-stream"
                events = $events
                logDirectory = (Get-DevBranchEventLogDirectory -State $State)
                errorCount = @($events).Count
                durationMs = [int64]$stopwatch.ElapsedMilliseconds
                scannedBytes = $(if ($null -ne $delta) { $delta.scannedBytes } else { -1 })
                scanMode = $(if ($null -ne $delta) { $delta.mode } else { "full" })
            }
        } catch {
            $lastError = $_
            if ($reader -eq "direct" -or $_.Exception.Message -match "Unsupported SQLite") {
                throw
            }
        }
    }

    if ($reader -eq "auto" -or $reader -eq "fallback") {
        try {
            $events = @(Read-OneCEventLogViaFallback -State $State -StartTime $StartTime -EndTime $EndTime -Levels $levels)
            $stopwatch.Stop()
            return [pscustomobject]@{
                reader = "fallback"
                events = $events
                logDirectory = (Get-DevBranchEventLogDirectory -State $State)
                errorCount = @($events).Count
                durationMs = [int64]$stopwatch.ElapsedMilliseconds
                scannedBytes = -1
                scanMode = "fallback-exporter"
            }
        } catch {
            if ($null -ne $lastError) {
                throw "Could not read 1C event log by direct reader or fallback exporter. Direct error: $($lastError.Exception.Message). Fallback error: $($_.Exception.Message)"
            }
            throw
        }
    }
}

function Get-DevBranchEventLogBaselinePath {
    param([object]$State)

    $safeName = Require-Value "safeDevBranchName" (Get-StateValue -State $State -Name "safeDevBranchName")
    $stateProjectRoot = Get-StateValue -State $State -Name "stateProjectRoot" -Default $script:ProjectRoot
    return (Join-Path $stateProjectRoot ".agent-1c\event-log-baselines\$safeName.json")
}

function Save-DevBranchEventLogBaseline {
    param(
        [object]$State,
        [string]$Reason = "created"
    )

    $readResult = Read-DevBranchEventLogBaselineData -State $State
    $signatures = @($readResult.signatures)
    $baselinePath = Get-DevBranchEventLogBaselinePath -State $State
    $createdAt = (Get-Date).ToString("o")
    $baseline = [ordered]@{
        schemaVersion = 2
        createdAt = $createdAt
        reason = $Reason
        reader = $readResult.reader
        logDirectory = $readResult.logDirectory
        errorCount = $readResult.errorCount
        signatureCount = @($signatures).Count
        signatures = @($signatures)
        durationMs = $readResult.durationMs
        cache = [ordered]@{
            status = $readResult.cacheStatus
            path = $readResult.cachePath
            sourceKey = $readResult.sourceKey
            segmentCount = $readResult.segmentCount
        }
    }
    Write-Utf8Text -Path $baselinePath -Value (($baseline | ConvertTo-Json -Depth 6) + [Environment]::NewLine)

    $hash = Get-StringSha256 -Value ((@($signatures) -join "`n"))
    $updates = @{
        eventLogBaselinePath = $baselinePath
        eventLogBaselineCreatedAt = $createdAt
        eventLogBaselineReader = $readResult.reader
        eventLogBaselineErrorCount = $readResult.errorCount
        eventLogBaselineSignatureCount = @($signatures).Count
        eventLogBaselineHash = $hash
        eventLogBaselineCacheStatus = $readResult.cacheStatus
        eventLogBaselineCachePath = $readResult.cachePath
        eventLogBaselineDurationMs = $readResult.durationMs
        eventLogBaselineSegmentCount = $readResult.segmentCount
    }
    if ($Reason -eq "backfill") {
        $updates["eventLogBaselineBackfilledAt"] = $createdAt
    }
    Update-DevBranchState -State $State -Updates $updates

    Write-Host "Event log baseline saved: $baselinePath"
    Write-Host "Event log baseline reader/cache: $($readResult.reader) / $($readResult.cacheStatus)"
    Write-Host "Event log baseline errors/signatures: $($readResult.errorCount) / $(@($signatures).Count)"
    Write-Host "Event log baseline duration: $($readResult.durationMs) ms"

    $statePath = Get-StateValue -State $State -Name "statePath" -Default ""
    if ($statePath -and (Test-Path -LiteralPath $statePath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return (Read-DevBranchStateFile -Path $statePath)
    }
    return $State
}

function Install-DevBranchEventLogSeedBaseline {
    param(
        [object]$State,
        [string]$SeedBaselinePath
    )

    if (-not (Test-Path -LiteralPath $SeedBaselinePath -PathType Leaf)) {
        throw "BRANCH_SEED_BASELINE_MISSING: $SeedBaselinePath"
    }
    $seedBaseline = Read-Utf8Text -Path $SeedBaselinePath | ConvertFrom-Json
    $signatures = @($seedBaseline.signatures | Where-Object { $_ } | Sort-Object -Unique)
    $baselinePath = Get-DevBranchEventLogBaselinePath -State $State
    $createdAt = (Get-Date).ToString("o")
    $baseline = [ordered]@{
        schemaVersion = 2
        createdAt = $createdAt
        reason = "source-seed"
        reader = [string]$seedBaseline.reader
        logDirectory = Join-Path (Resolve-InfoBasePath (Get-StateValue -State $State -Name "devBranchInfoBasePath")) "1Cv8Log"
        errorCount = [int]$seedBaseline.errorCount
        signatureCount = $signatures.Count
        signatures = $signatures
        durationMs = [int64]$seedBaseline.durationMs
        cache = [ordered]@{
            status = "seeded"
            path = [string]$seedBaseline.cache.path
            sourceKey = [string]$seedBaseline.cache.sourceKey
            segmentCount = [int]$seedBaseline.cache.segmentCount
        }
        seedBaselinePath = $SeedBaselinePath
    }
    Write-Utf8Text -Path $baselinePath -Value (($baseline | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    $hash = Get-StringSha256 -Value (($signatures -join "`n"))
    Update-DevBranchState -State $State -Updates @{
        eventLogBaselinePath = $baselinePath
        eventLogBaselineCreatedAt = $createdAt
        eventLogBaselineReader = [string]$seedBaseline.reader
        eventLogBaselineErrorCount = [int]$seedBaseline.errorCount
        eventLogBaselineSignatureCount = $signatures.Count
        eventLogBaselineHash = $hash
        eventLogBaselineCacheStatus = "seeded"
        eventLogBaselineCachePath = [string]$seedBaseline.cache.path
        eventLogBaselineDurationMs = [int64]$seedBaseline.durationMs
        eventLogBaselineSegmentCount = [int]$seedBaseline.cache.segmentCount
        eventLogSeedBaselinePath = $SeedBaselinePath
    }
    Write-Host "Event log baseline installed from branch seed: $baselinePath"
    return (Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default ""))
}

function Initialize-DevBranchEventLogBaseline {
    param(
        [object]$State,
        [string]$SeedBaselinePath = ""
    )

    Write-Section "Initialize event log baseline"
    if ($SeedBaselinePath) {
        return (Install-DevBranchEventLogSeedBaseline -State $State -SeedBaselinePath $SeedBaselinePath)
    }
    return (Save-DevBranchEventLogBaseline -State $State -Reason "created")
}

function Ensure-DevBranchEventLogBaseline {
    param([object]$State)

    $baselinePath = Get-StateValue -State $State -Name "eventLogBaselinePath" -Default ""
    if (-not $baselinePath) {
        $baselinePath = Get-DevBranchEventLogBaselinePath -State $State
    }

    if (Test-Path -LiteralPath $baselinePath -PathType Leaf -ErrorAction SilentlyContinue) {
        return $State
    }

    Write-Host "[WARN] Event log baseline is missing for this existing branch. Creating a backfill baseline before the test run."
    return (Save-DevBranchEventLogBaseline -State $State -Reason "backfill")
}

function Get-OneCEventLogNonBlockingClassification {
    param([object]$Event)

    $eventName = [string](Get-StateValue -State $Event -Name "event" -Default "")
    $comment = [string](Get-StateValue -State $Event -Name "comment" -Default "")
    $isUpdateApi = $comment -match "https://update-api\.1c\.ru/"
    $isAutomaticUpdatePing = $comment -match "https://update-api\.1c\.ru/update-platform/programs/update/ping"
    if (
        $eventName -ceq "Получение обновлений программы" -and
        $isUpdateApi -and
        $comment -match "Обращение к сервисам Интернет-поддержки запрещено"
    ) {
        return "environment-internet-support-prohibited"
    }
    if (
        $eventName -ceq "Получение обновлений программы" -and
        $isAutomaticUpdatePing -and
        $comment -match "Не удалось проверить доступность сервиса автоматического обновления программы"
    ) {
        return "environment-automatic-update-unavailable"
    }
    if (
        $eventName -ceq "Диагностика соединения" -and
        $isAutomaticUpdatePing -and
        $comment -match "Выполняется проверка доступности контрольного сервера"
    ) {
        return "environment-automatic-update-diagnostics"
    }

    return ""
}

function ConvertTo-VanessaRunWindowLocalTime {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [datetimeoffset]) { return ([datetimeoffset]$Value).LocalDateTime }
    if ($Value -is [datetime]) {
        $date = [datetime]$Value
        return $(if ($date.Kind -eq [DateTimeKind]::Utc) { $date.ToLocalTime() } else { $date })
    }
    $parsed = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed)) {
        return $parsed.LocalDateTime
    }
    return $null
}

function Get-VanessaDiagnosticRunWindows {
    param(
        [datetime]$From,
        [datetime]$To,
        [string]$ExcludeRunDirectory = ""
    )

    # The window is the run's own artifact: the runner records it in the run
    # cursor; runs written before that use the directory timestamp and the last
    # file written by the run. Only diagnostic (non-proof) runs are returned.
    $reportsRoot = Resolve-ProjectPath (Get-VanessaReportsPath)
    if (-not (Test-Path -LiteralPath $reportsRoot -PathType Container -ErrorAction SilentlyContinue)) { return @() }
    $excluded = $(if ($ExcludeRunDirectory) { (Resolve-Agent1cFullPath -Path $ExcludeRunDirectory).TrimEnd('\', '/') } else { "" })
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $windows = @()
    foreach ($directory in @(Get-ChildItem -LiteralPath $reportsRoot -Directory -Filter "run-*" -ErrorAction SilentlyContinue)) {
        if ($excluded -and [string]::Equals($directory.FullName.TrimEnd('\', '/'), $excluded, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $nameStart = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($directory.Name, "'run-'yyyyMMdd-HHmmss-fff", $culture,
            [Globalization.DateTimeStyles]::AssumeLocal, [ref]$nameStart)) { continue }
        if ($nameStart -gt $To) { continue }
        $cursorPath = Join-Path $directory.FullName "event-log-cursor.json"
        $cursor = $null
        if (Test-Path -LiteralPath $cursorPath -PathType Leaf -ErrorAction SilentlyContinue) {
            try { $cursor = Read-Utf8Text -Path $cursorPath | ConvertFrom-Json } catch { $cursor = $null }
        }
        $diagnosticProperty = $(if ($null -ne $cursor) { $cursor.PSObject.Properties["diagnosticRun"] } else { $null })
        $diagnostic = $(if ($null -ne $diagnosticProperty) { [bool]$diagnosticProperty.Value } else {
            Test-Path -LiteralPath (Join-Path $directory.FullName "diagnostic-inputs.json") -PathType Leaf })
        if (-not $diagnostic) { continue }
        $startedAt = ConvertTo-VanessaRunWindowLocalTime -Value $(if ($null -ne $cursor) { Get-StateValue -State $cursor -Name "runStartedAt" -Default $null } else { $null })
        if ($null -eq $startedAt) { $startedAt = $nameStart }
        $finishedAt = ConvertTo-VanessaRunWindowLocalTime -Value $(if ($null -ne $cursor) { Get-StateValue -State $cursor -Name "runFinishedAt" -Default $null } else { $null })
        if ($null -eq $finishedAt) {
            $lastWrite = @(Get-ChildItem -LiteralPath $directory.FullName -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notlike "event-log-*.json" } |
                Sort-Object LastWriteTime | Select-Object -Last 1)
            $finishedAt = $(if ($lastWrite.Count -gt 0) { $lastWrite[0].LastWriteTime } else { $startedAt })
        }
        if ($finishedAt -lt $From) { continue }
        $windows += [pscustomobject]@{
            runId = $directory.Name
            runDirectory = $directory.FullName
            startedAt = [datetime]$startedAt
            finishedAt = [datetime]$finishedAt
        }
    }
    return @($windows | Sort-Object startedAt)
}

function Get-VanessaEventLogDiagnosticRunAttribution {
    param(
        [object[]]$Errors = @(),
        [datetime]$From,
        [datetime]$To,
        [string]$ExcludeRunDirectory = ""
    )

    # Output-only provenance: the time window marks errors that appeared while
    # a registered diagnostic run was active. Sessions are deliberately not
    # used because background jobs started by the test run in their own ones.
    $marks = @{}
    $groups = @()
    if (@($Errors).Count -eq 0) { return [pscustomobject]@{ marks = $marks; runs = @() } }
    $skew = Get-VanessaEventLogClockSkewSeconds
    $windows = @(Get-VanessaDiagnosticRunWindows -From $From.AddSeconds(-$skew) -To $To.AddSeconds($skew) -ExcludeRunDirectory $ExcludeRunDirectory)
    if ($windows.Count -eq 0) { return [pscustomobject]@{ marks = $marks; runs = @() } }
    for ($index = 0; $index -lt @($Errors).Count; $index++) {
        $eventDate = ConvertTo-VanessaRunWindowLocalTime -Value $Errors[$index].date
        if ($null -eq $eventDate) { continue }
        foreach ($window in $windows) {
            # 1C stores whole seconds; widen by the existing clock-skew tolerance.
            if ($eventDate -ge $window.startedAt.AddSeconds(-$skew) -and $eventDate -le $window.finishedAt.AddSeconds($skew)) {
                $marks[$index] = $window
                break
            }
        }
    }
    foreach ($window in $windows) {
        $indexes = @($marks.Keys | Where-Object { $marks[$_].runId -ceq $window.runId } | Sort-Object)
        if ($indexes.Count -eq 0) { continue }
        $firstLine = (@(([string]$Errors[$indexes[0]].comment) -split '\r\n|\n|\r' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -First 1)
        $groups += [pscustomobject]@{
            runId = $window.runId
            runDirectory = $window.runDirectory
            startedAt = $window.startedAt
            finishedAt = $window.finishedAt
            errorCount = $indexes.Count
            firstLine = Protect-VanessaVerificationDiagnosticText -Text ([string]$firstLine) -MaxLength 300
        }
    }
    return [pscustomobject]@{ marks = $marks; runs = @($groups) }
}

function Get-DevBranchEventLogStackFrames {
    # 1C prints a frame as {ОбщийМодуль.Имя.Модуль(12)}; an extension frame
    # adds the extension name before it. {(1)} frames of Вычислить carry no
    # module and are skipped.
    param([AllowNull()][string]$Comment)

    $frames = @()
    foreach ($match in [regex]::Matches([string]$Comment, '\{(?:[^\s{}()]+\s+)?(?<module>[\p{L}\p{N}_]+(?:\.[\p{L}\p{N}_]+)+)\((?<line>\d+)\)\}')) {
        $module = $match.Groups['module'].Value
        $parts = $module.Split('.')
        $frames += [pscustomobject]@{ module = $module; object = "$($parts[0]).$($parts[1])"; line = [int]$match.Groups['line'].Value }
    }
    return @($frames)
}

function ConvertTo-DevBranchEventLogSourceModule {
    # The object and module names 1C prints in stack frames for a source path
    # of the configuration or an extension. A path without a module, such as
    # metadata XML, still identifies its object.
    param([string]$Path)

    $segments = @(([string]$Path).Replace('\', '/').Split('/') | Where-Object { $_ })
    for ($index = 0; $index -lt $segments.Count - 1; $index++) {
        $label = Get-ConfigRepositoryMetadataCollectionLabel -Collection $segments[$index]
        if (-not $label) { continue }
        $object = "$label.$([IO.Path]::GetFileNameWithoutExtension($segments[$index + 1]))"
        $rest = @($segments | Select-Object -Skip ($index + 2)) -join '/'
        $suffix = ''
        if ($rest -cmatch '^Ext/Module\.bsl$') { $suffix = 'Модуль' }
        elseif ($rest -cmatch '^Ext/ObjectModule\.bsl$') { $suffix = 'МодульОбъекта' }
        elseif ($rest -cmatch '^Ext/ManagerModule\.bsl$') { $suffix = 'МодульМенеджера' }
        elseif ($rest -cmatch '^Ext/RecordSetModule\.bsl$') { $suffix = 'МодульНабораЗаписей' }
        elseif ($rest -cmatch '^Ext/ValueManagerModule\.bsl$') { $suffix = 'МодульМенеджераЗначения' }
        elseif ($rest -cmatch '^Ext/CommandModule\.bsl$') { $suffix = 'МодульКоманды' }
        elseif ($rest -cmatch '^Ext/Form/Module\.bsl$') { $suffix = 'Форма' }
        elseif ($rest -cmatch '^Forms/(?<name>[^/]+)/Ext/Form/Module\.bsl$') { $suffix = "Форма.$($Matches['name']).Форма" }
        elseif ($rest -cmatch '^Commands/(?<name>[^/]+)/Ext/CommandModule\.bsl$') { $suffix = "Команда.$($Matches['name']).МодульКоманды" }
        return [pscustomobject]@{ object = $object; module = $(if ($suffix) { "$object.$suffix" } else { '' }) }
    }
    return $null
}

function Get-DevBranchEventLogChangedLines {
    # Current line numbers the branch added or replaced in one module; a pure
    # deletion marks the two lines around it.
    param([string]$Base, [string]$Path)

    $lines = [Collections.Generic.HashSet[int]]::new()
    $diff = [string](Get-GitOutput @('-c', 'core.safecrlf=false', 'diff', '--no-ext-diff', '--no-textconv', '--no-renames', '-U0', $Base, '--', ":(literal)$Path") | Out-String)
    foreach ($match in [regex]::Matches($diff, '(?m)^@@ -\d+(?:,\d+)? \+(?<start>\d+)(?:,(?<count>\d+))? @@')) {
        $start = [int]$match.Groups['start'].Value
        $count = if ($match.Groups['count'].Success) { [int]$match.Groups['count'].Value } else { 1 }
        if ($count -eq 0) { [void]$lines.Add($start); [void]$lines.Add($start + 1); continue }
        for ($line = $start; $line -lt $start + $count; $line++) { [void]$lines.Add($line) }
    }
    return , $lines
}

function Get-DevBranchEventLogErrorRelations {
    # Facts for the agent's own decision on each new error; they never change
    # the verdict. origin compares the error time with the start of this
    # check. relation compares the stack frames with the branch changes against
    # its unique accepted master ancestor, working tree included; line numbers
    # are those of the current sources.
    param([object[]]$Errors = @(), [Nullable[datetime]]$CheckStartedAt = $null)

    $skew = Get-VanessaEventLogClockSkewSeconds
    $base = Get-ItlBaseWorkplaceBaseline
    if (-not $base) { $base = Get-RepositoryTransferChainCommit }
    if (-not $base) { $base = ([string](Get-GitOutput @('merge-base', '--all', "refs/heads/$(Get-MasterBranch)", 'HEAD') | Out-String)).Trim() }
    if ($base -notmatch '^[a-f0-9]{40}$') { throw 'the branch has no unique accepted master ancestor.' }
    $roots = @((Get-ExportPath), (Get-ExtensionsPath) | ForEach-Object { ":(literal)$(([string]$_).Replace('\', '/').TrimEnd('/'))" } | Sort-Object -Unique)
    $objects = @{}
    $modules = @{}
    $newModules = @{}
    $changed = @(Get-GitPathList -Arguments (@('-c', 'core.safecrlf=false', 'diff', '--name-only', '-z', '--no-renames', '--no-ext-diff', '--no-textconv', $base, '--') + $roots))
    # Every line of a module the branch has not added to Git yet is new.
    $untracked = @(Get-GitPathList -Arguments (@('ls-files', '--others', '--exclude-standard', '-z', '--') + $roots))
    foreach ($path in @($changed + $untracked)) {
        $source = ConvertTo-DevBranchEventLogSourceModule -Path $path
        if ($null -eq $source) { continue }
        $objects[$source.object] = $true
        if ($source.module) { $modules[$source.module] = [string]$path }
        if ($source.module -and $path -cin $untracked) { $newModules[$source.module] = $true }
    }
    $changedLines = @{}
    $relations = @{}
    for ($index = 0; $index -lt @($Errors).Count; $index++) {
        $item = $Errors[$index]
        $date = ConvertTo-VanessaRunWindowLocalTime -Value $item.date
        $origin = if ($null -eq $CheckStartedAt -or $null -eq $date) { 'unknown' }
            elseif ($date -lt ([datetime]$CheckStartedAt).AddSeconds(-$skew)) { 'before-check' }
            else { 'check' }
        $frames = @(Get-DevBranchEventLogStackFrames -Comment ([string]$item.comment))
        $changedObjects = @($frames | Where-Object { $objects.ContainsKey($_.object) } | ForEach-Object { $_.object } | Select-Object -Unique)
        $changedFrames = @()
        foreach ($frame in $frames) {
            if (-not $modules.ContainsKey($frame.module)) { continue }
            if ($newModules.ContainsKey($frame.module)) { $changedFrames += "$($frame.module)($($frame.line))"; continue }
            $path = $modules[$frame.module]
            if (-not $changedLines.ContainsKey($path)) { $changedLines[$path] = Get-DevBranchEventLogChangedLines -Base $base -Path $path }
            if ($changedLines[$path].Contains([int]$frame.line)) { $changedFrames += "$($frame.module)($($frame.line))" }
        }
        $relation = if ($changedFrames.Count -gt 0) { 'changed-lines' }
            elseif ($changedObjects.Count -gt 0) { 'changed-objects' }
            elseif ($frames.Count -gt 0) { 'unchanged' }
            else { 'no-stack' }
        $relations[$index] = [pscustomobject]@{
            origin = $origin
            relation = $relation
            changedObjects = @($changedObjects)
            changedFrames = @($changedFrames | Select-Object -Unique)
        }
    }
    return [pscustomobject]@{ base = $base; relations = $relations }
}

function Complete-VanessaRunEventLogWindow {
    param([string]$CursorPath, [datetime]$FinishedAt)

    try {
        $cursor = Read-Utf8Text -Path $CursorPath | ConvertFrom-Json
        $cursor | Add-Member -NotePropertyName runFinishedAt -NotePropertyValue $FinishedAt.ToString("o") -Force
        Write-Utf8TextAtomic -Path $CursorPath -Value (($cursor | ConvertTo-Json -Depth 6) + [Environment]::NewLine)
    } catch {
        Write-Host "[WARN] Vanessa run window end was not recorded: $($_.Exception.Message). Later attribution uses the run's last written file."
    }
}

function Test-VanessaRunEventLogPreviewRequested {
    param([switch]$AuxiliaryVerification)

    # Only a named invocation that leaves event-log out of its scope gets the
    # preview; ITL_CHECK_EVENT_LOG=off remains the user's opt-out.
    if ($AuxiliaryVerification -or -not $script:ItlSkipEventLogForVerification) { return $false }
    $named = ([string]$ExplicitVerificationComponent).Trim().ToLowerInvariant()
    if (-not $named -or $named -in @('event-log', 'all')) { return $false }
    $mode = Get-ItlVerificationMode -Component 'event-log'
    return ([bool]$mode.valid -and $mode.effective -ne 'off')
}

function Write-VanessaRunEventLogPreview {
    param(
        [object]$State,
        [string]$RunDirectory,
        [string]$CursorPath,
        [datetime]$RunStartedAt,
        [datetime]$RunFinishedAt
    )

    # Diagnostic output for a named run without the event-log component: the
    # existing reader scans this run's window from the run cursor copy. It
    # writes no verification state, debt or pending-cursor movement.
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $preview = Test-DevBranchEventLogAfterVanessa -State $State -RunStartedAt $RunStartedAt -RunFinishedAt $RunFinishedAt `
            -RunDirectory $RunDirectory -CursorPath $CursorPath -BoundaryStartedAt $RunStartedAt `
            -CursorScope 'explicit-run-preview' -ReportFileName 'event-log-preview.json'
        $stopwatch.Stop()
        if ([int]$preview.newErrorCount -gt 0) {
            $first = ""
            try {
                $report = Read-Utf8Text -Path $preview.reportPath | ConvertFrom-Json
                $firstComment = [string](@($report.errors)[0].comment)
                $first = Protect-VanessaVerificationDiagnosticText -Text ((@($firstComment -split '\r\n|\n|\r' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -First 1)) -MaxLength 300
            } catch { $first = "" }
            Write-Host "[WARN] VANESSA_EVENT_LOG_PREVIEW: $($preview.newErrorCount) new 1C event-log error signature(s) during this run window, including background jobs; first: $first; report=$($preview.reportPath); durationMs=$($stopwatch.ElapsedMilliseconds). Diagnostic output only: the run result, verification evidence and event-log cursor are unchanged."
        } else {
            Write-Host "Vanessa event-log preview: no new error signatures during this run window; durationMs=$($stopwatch.ElapsedMilliseconds). Diagnostic output only."
        }
    } catch {
        if ($stopwatch.IsRunning) { $stopwatch.Stop() }
        Write-Host "[WARN] VANESSA_EVENT_LOG_PREVIEW_UNAVAILABLE: $($_.Exception.Message); durationMs=$($stopwatch.ElapsedMilliseconds). The run result is unchanged."
    }
}

function Test-DevBranchEventLogAfterVanessa {
    param(
        [object]$State,
        [datetime]$RunStartedAt,
        [datetime]$RunFinishedAt,
        [string]$RunDirectory,
        [string]$CursorPath = "",
        [Nullable[datetime]]$BoundaryStartedAt = $null,
        [string]$CursorScope = "vanessa-only",
        [ValidatePattern('^event-log-[a-z-]+\.json$')][string]$ReportFileName = "event-log-new-errors.json"
    )

    $stateWithBaseline = Ensure-DevBranchEventLogBaseline -State $State
    $baselinePath = Get-StateValue -State $stateWithBaseline -Name "eventLogBaselinePath" -Default (Get-DevBranchEventLogBaselinePath -State $stateWithBaseline)
    $baseline = Read-Utf8Text -Path $baselinePath | ConvertFrom-Json
    $known = @{}
    foreach ($signature in @($baseline.signatures)) {
        if ($signature) {
            $known[[string]$signature] = $true
        }
    }

    $skewSeconds = Get-VanessaEventLogClockSkewSeconds
    $endTime = $RunFinishedAt.AddSeconds($skewSeconds)
    $effectiveStartTime = if ($null -ne $BoundaryStartedAt) { [datetime]$BoundaryStartedAt } else { $RunStartedAt }
    $cursorInfo = $null
    if ($CursorPath) {
        try { $cursorInfo = Read-DevBranchEventLogCursorInfo -Path $CursorPath } catch { $cursorInfo = $null }
    }
    $readResult = Read-DevBranchEventLogErrors -State $stateWithBaseline -StartTime $effectiveStartTime -EndTime $endTime -CursorPath $CursorPath
    $checkedUntil = Get-Date

    $acknowledgements = Get-DevBranchEventLogAcknowledgements -State $stateWithBaseline

    $newErrors = @()
    $warnings = @()
    $acknowledged = @()
    $legacyCount = 0
    foreach ($event in @($readResult.events)) {
        if ($known.ContainsKey([string]$event.signature)) {
            $legacyCount++
        } elseif ($acknowledgements.ContainsKey([string]$event.signature)) {
            $acknowledged += [pscustomobject]@{ source = $event; entry = $acknowledgements[[string]$event.signature] }
        } else {
            $classification = Get-OneCEventLogNonBlockingClassification -Event $event
            if ($classification) {
                $warnings += [pscustomobject]@{
                    source = $event
                    classification = $classification
                }
            } else {
                $newErrors += $event
            }
        }
    }

    $attribution = [pscustomobject]@{ marks = @{}; runs = @() }
    if ($newErrors.Count -gt 0) {
        try {
            $attribution = Get-VanessaEventLogDiagnosticRunAttribution -Errors $newErrors -From $effectiveStartTime -To $checkedUntil -ExcludeRunDirectory $RunDirectory
        } catch {
            Write-Host "[WARN] Diagnostic Vanessa run attribution is unavailable: $($_.Exception.Message). Event-log evidence is unchanged."
        }
    }
    # The canonical check measures itself from its own start; without one, as in
    # a direct Vanessa run, the run itself is the check.
    $checkStartedAt = $RunStartedAt
    $checkTiming = if (Get-Command Get-ItlCheckTimingSnapshot -ErrorAction SilentlyContinue) { Get-ItlCheckTimingSnapshot } else { $null }
    if ($null -ne $checkTiming) { $checkStartedAt = (Get-Date).AddMilliseconds(-[double]$checkTiming.totalMs) }
    $relationFacts = $null
    $relationFailure = ''
    if ($newErrors.Count -gt 0) {
        try {
            $relationFacts = Get-DevBranchEventLogErrorRelations -Errors $newErrors -CheckStartedAt $checkStartedAt
        } catch {
            $relationFailure = $_.Exception.Message
            Write-Host "[WARN] Event-log error origin and branch relation are unavailable: $relationFailure Event-log evidence is unchanged."
        }
    }

    $reportPath = ""
    if ($newErrors.Count -gt 0 -or $warnings.Count -gt 0 -or $acknowledged.Count -gt 0) {
        $reportPath = Join-Path $RunDirectory $ReportFileName
        $payload = [ordered]@{
            schemaVersion = 2
            startedAt = $effectiveStartTime.ToString("o")
            finishedAt = $RunFinishedAt.ToString("o")
            checkedUntil = $checkedUntil.ToString("o")
            reader = $readResult.reader
            baselinePath = $baselinePath
            cursor = [ordered]@{
                scope = $CursorScope
                sourceKey = $(if ($null -ne $cursorInfo) { $cursorInfo.sourceKey } else { "" })
                capturedAt = $(if ($null -ne $cursorInfo) { $cursorInfo.capturedAt.ToString("o") } else { "" })
                activeSegment = $(if ($null -ne $cursorInfo) { $cursorInfo.activeSegment } else { "" })
                scanMode = $readResult.scanMode
            }
            checkStartedAt = $checkStartedAt.ToString("o")
            relationBase = $(if ($null -ne $relationFacts) { $relationFacts.base } else { "" })
            relationFailure = $relationFailure
            newErrorCount = $newErrors.Count
            warningCount = $warnings.Count
            acknowledgedErrorCount = $acknowledged.Count
            legacyErrorCount = $legacyCount
            errors = @(for ($errorIndex = 0; $errorIndex -lt $newErrors.Count; $errorIndex++) {
                $item = $newErrors[$errorIndex]
                $entry = [ordered]@{
                    date = $item.date.ToString("o")
                    level = $item.level
                    event = $item.event
                    metadata = $item.metadata
                    dataPresentation = $item.dataPresentation
                    comment = $item.comment
                    signature = $item.signature
                }
                if ($attribution.marks.ContainsKey($errorIndex)) {
                    $entry["diagnosticRunId"] = $attribution.marks[$errorIndex].runId
                    $entry["diagnosticRunDirectory"] = $attribution.marks[$errorIndex].runDirectory
                }
                if ($null -ne $relationFacts -and $relationFacts.relations.ContainsKey($errorIndex)) {
                    $fact = $relationFacts.relations[$errorIndex]
                    $entry["origin"] = $fact.origin
                    $entry["relation"] = $fact.relation
                    $entry["branchChangedObjects"] = @($fact.changedObjects)
                    $entry["branchChangedFrames"] = @($fact.changedFrames)
                }
                $entry
            })
            diagnosticRuns = @($attribution.runs | ForEach-Object {
                [ordered]@{
                    runId = $_.runId
                    runDirectory = $_.runDirectory
                    startedAt = $_.startedAt.ToString("o")
                    finishedAt = $_.finishedAt.ToString("o")
                    errorCount = $_.errorCount
                }
            })
            warnings = @($warnings | ForEach-Object {
                $source = $_.source
                [ordered]@{
                    classification = $_.classification
                    date = $source.date.ToString("o")
                    level = $source.level
                    event = $source.event
                    metadata = $source.metadata
                    dataPresentation = $source.dataPresentation
                    comment = $source.comment
                    signature = $source.signature
                }
            })
            acknowledged = @($acknowledged | ForEach-Object {
                $source = $_.source
                [ordered]@{
                    date = $source.date.ToString("o")
                    event = $source.event
                    comment = $source.comment
                    signature = $source.signature
                    reason = [string](Get-StateValue -State $_.entry -Name "reason" -Default "")
                    acknowledgedAt = [string](Get-StateValue -State $_.entry -Name "acknowledgedAt" -Default "")
                    origin = [string](Get-StateValue -State $_.entry -Name "origin" -Default "")
                    relation = [string](Get-StateValue -State $_.entry -Name "relation" -Default "")
                }
            })
        }
        Write-Utf8Text -Path $reportPath -Value (($payload | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    }

    $status = if ($newErrors.Count -gt 0) { "failed" } else { "passed" }
    $relationSummary = if ($null -ne $relationFacts) {
        $facts = @($relationFacts.relations.Values)
        "Before this check started: $(@($facts | Where-Object { $_.origin -eq 'before-check' }).Count); stack reaches lines the branch changed: $(@($facts | Where-Object { $_.relation -eq 'changed-lines' }).Count); only objects the branch changed: $(@($facts | Where-Object { $_.relation -eq 'changed-objects' }).Count) (report fields origin, relation)."
    } else {
        "Origin and branch relation are unavailable: $relationFailure"
    }
    $reason = if ($newErrors.Count -gt 0) {
        "1C event log contains $($newErrors.Count) new error signature(s) not present in the branch baseline. Non-blocking warnings: $($warnings.Count). Scope: $CursorScope; scan mode: $($readResult.scanMode). $relationSummary Decide each error yourself without waiting for the user: fix an error the branch causes; acknowledge an error you provoked on purpose, or one unrelated to the branch task, from $reportPath with -Action acknowledge-event-log-errors -EventLogSignatures <signature,...> -EventLogAcknowledgeReason <decision and evidence>, then repeat the original check (verification-result.md)."
    } elseif ($acknowledged.Count -gt 0) {
        "1C event log contains no blocking new error signatures in scope '$CursorScope' from '$($effectiveStartTime.ToString("o"))'. Acknowledged errors: $($acknowledged.Count); non-blocking warnings: $($warnings.Count); report: $reportPath. Legacy suppressed errors: $legacyCount; scan mode: $($readResult.scanMode)."
    } elseif ($warnings.Count -gt 0) {
        "1C event log contains no blocking new error signatures in scope '$CursorScope' from '$($effectiveStartTime.ToString("o"))'. Non-blocking warnings: $($warnings.Count); report: $reportPath. Legacy suppressed errors: $legacyCount; scan mode: $($readResult.scanMode)."
    } else {
        "1C event log contains no new error signatures in scope '$CursorScope' from '$($effectiveStartTime.ToString("o"))'. Legacy suppressed errors: $legacyCount; scan mode: $($readResult.scanMode)."
    }
    $diagnosticRunErrorCount = 0
    foreach ($run in @($attribution.runs)) { $diagnosticRunErrorCount += [int]$run.errorCount }
    if ($diagnosticRunErrorCount -gt 0) {
        $reason += " Of these, $diagnosticRunErrorCount occurred inside diagnostic Vanessa run window(s): " +
            ((@($attribution.runs | ForEach-Object { "$($_.runId)=$($_.errorCount)" })) -join ", ") +
            "; they remain event-log evidence and close through a fix or an acknowledgement. Report: $reportPath."
        foreach ($run in @($attribution.runs)) {
            Write-Host "Event-log errors during diagnostic Vanessa run $($run.runId): $($run.errorCount); window $($run.startedAt.ToString("o"))..$($run.finishedAt.ToString("o")); first: $($run.firstLine); run=$($run.runDirectory)"
        }
    }

    return [pscustomobject]@{
        status = $status
        reason = $reason
        diagnosticRunErrorCount = $diagnosticRunErrorCount
        diagnosticRuns = @($attribution.runs)
        reader = $readResult.reader
        baselinePath = $baselinePath
        reportPath = $reportPath
        newErrorCount = $newErrors.Count
        warningCount = $warnings.Count
        acknowledgedErrorCount = $acknowledged.Count
        legacyErrorCount = $legacyCount
        checkedUntil = $checkedUntil
        checkedFrom = $effectiveStartTime
        cursorScope = $CursorScope
        cursorSourceKey = $(if ($null -ne $cursorInfo) { $cursorInfo.sourceKey } else { "" })
        cursorCapturedAt = $(if ($null -ne $cursorInfo) { $cursorInfo.capturedAt } else { $null })
        cursorActiveSegment = $(if ($null -ne $cursorInfo) { $cursorInfo.activeSegment } else { "" })
        scannedErrorCount = $readResult.errorCount
        readerDurationMs = $readResult.durationMs
        scannedBytes = $readResult.scannedBytes
        scanMode = $readResult.scanMode
    }
}

function New-VanessaTestClientInfoBaseArg {
    param(
        [string]$InfoBaseKind,
        [string]$InfoBasePath
    )

    if ($InfoBaseKind -eq "file") {
        return (Join-NativeCommandLineArguments -Arguments @("/F", (Resolve-InfoBasePath $InfoBasePath)))
    }
    if ($InfoBaseKind -eq "server") {
        return (Join-NativeCommandLineArguments -Arguments @("/S", $InfoBasePath))
    }

    throw "Unknown infobase kind: $InfoBaseKind"
}

function New-VanessaTestClientAdditionalParams {
    param(
        [Parameter(Mandatory = $true)][string]$InfoBaseKind,
        [string]$User = (Get-EnvValue -Name "IB_USER"),
        [string]$Password = (Get-EnvValue -Name "IB_PASSWORD")
    )

    $args = @("/VL", "ru")
    if ($User) {
        $args += @("/N", $User)
    }
    $Password = ConvertFrom-OptionalPasswordAnswer $Password
    if (-not [string]::IsNullOrEmpty($Password)) {
        $args += @("/P", $Password)
    }
    $args += @("/DisableStartupMessages") + @(Get-OneCScheduledJobArguments -InfoBaseKind $InfoBaseKind)

    return (Join-NativeCommandLineArguments -Arguments $args)
}

function Add-VanessaAgentLaunchParams {
    # Single owner of the agent-launch contract that the ITL Vanessa patch reads
    # from ДополнительныеПараметры (VAParams "dopparams"). Both the run and the
    # on-demand MCP producers call it; a manual Vanessa launch never carries it.
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Params,
        [Parameter(Mandatory = $true)][string]$ClientCodeChannelRoot,
        [AllowNull()][object]$WindowGroup = $null
    )

    $agent = [ordered]@{ ITLAgentLaunch = $true }
    $root = [IO.Path]::GetFullPath($ClientCodeChannelRoot).TrimEnd('\', '/')
    # Longest name the patched channel creates below its root:
    # \itl-<uuid>\events\Pending_ITL_<uuid>.json.tmp
    $suffixLength = 1 + 40 + 1 + 6 + 1 + 12 + 36 + 9
    # The 1C file API is limited to MAX_PATH. A root that cannot hold the channel
    # keeps the agent launch and leaves the plain code steps on their form path.
    if (Test-ItlAgentChannelRootFits -Root $root -SuffixLength $suffixLength) {
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        $agent["ITLClientCodeChannelRoot"] = $root
    }
    # Only a ready helper group hides the TestClient; the group owner already applied
    # the window mode, the Vanessa capability and the same MAX_PATH check.
    if ($null -ne $WindowGroup -and [bool]$WindowGroup.ready) {
        Add-OneCDropdownPromptSettings -LaunchParameters $agent
        $agent["ITLWindowChannelRoot"] = [string]$WindowGroup.directory
        $agent["ITLUiLeaseCountdownSeconds"] = Get-OneCUiLeaseCountdownSeconds
    }
    $Params["dopparams"] = $agent
    return $agent
}

function Remove-VanessaAgentClientCodeChannel {
    # Called only after the consuming TestClient has exited. Every acknowledged
    # request is complete; an unacknowledged one is retained as recovery evidence.
    param([string]$Root)

    if (-not $Root -or -not (Test-Path -LiteralPath $Root -PathType Container)) { return $true }
    foreach ($pending in @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter "Pending_ITL_*.json" -ErrorAction Stop)) {
        $ack = Join-Path $pending.DirectoryName ("Ack_ITL_" + $pending.Name.Substring(12))
        if (-not (Test-Path -LiteralPath $ack -PathType Leaf)) { return $false }
    }
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction Stop
    return $true
}

function New-VanessaStartFeaturePlayerCommand {
    param([string]$ParamsPath)

    if ($ParamsPath -match '"') {
        throw "Vanessa params path must not contain quote characters: $ParamsPath"
    }

    # Packet StartFeaturePlayer must enable VanessaExt in this TestManager session.
    # MCP already passes the same /C levers; without them OS hotkey steps fail closed.
    return "StartFeaturePlayer;QuietInstallVanessaExt;DisableFirstRunHelper;VAParams=$ParamsPath"
}

function ConvertFrom-Utf8Base64 {
    param([string]$Value)

    return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Value))
}

function Get-VanessaServiceInfoBasePath {
    param(
        [object]$State,
        [Parameter(Mandatory = $true)][string]$Generation
    )

    $saved = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default "")
    $savedSchema = [int](Get-StateValue -State $State -Name "vanessaServiceInfoBaseSchemaVersion" -Default 0)
    $savedGeneration = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseGeneration" -Default "")
    if ($savedSchema -ge 3 -and $savedGeneration -ceq $Generation -and
        -not [string]::IsNullOrWhiteSpace($saved)) {
        $resolvedSaved = Resolve-Agent1cFullPath -Path $saved
        $expected = Resolve-ProjectPath (".agent-1c/infobases/vanessa-service-" + $Generation)
        if (-not [string]::Equals($resolvedSaved, $expected, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "ITL_VANESSA_SERVICE_INFOBASE_PATH_INVALID: saved='$resolvedSaved' expected='$expected'."
        }
        return $resolvedSaved
    }
    if ($Generation -notmatch '^[a-f0-9]{32}$') {
        throw "ITL_VANESSA_SERVICE_INFOBASE_GENERATION_INVALID: '$Generation'."
    }
    return (Resolve-ProjectPath (".agent-1c/infobases/vanessa-service-" + $Generation))
}

function Get-VanessaSelectedScenarioCount {
    param(
        [string[]]$FeatureFiles,
        [string]$FilterTags = ""
    )

    $filters = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    $wanted = @{}
    foreach ($filter in $filters) { $wanted[$filter.ToLowerInvariant()] = $true }

    $count = 0
    foreach ($scenario in @(Get-VanessaFeatureScenarioDefinitions -FeatureFiles $FeatureFiles)) {
        if ($wanted.Count -gt 0) {
            $selected = $false
            foreach ($tag in @($scenario.tags)) {
                if ($wanted.ContainsKey(([string]$tag).ToLowerInvariant())) {
                    $selected = $true
                    break
                }
            }
            if (-not $selected) { continue }
        }
        if ($scenario.isOutline) {
            $count += $scenario.exampleRows.Count
        } else {
            $count++
        }
    }
    return $count
}

function Get-VanessaServiceInfoBaseTemplate {
    $assetRoot = Resolve-Agent1cFullPath -Path (Join-Path $PSScriptRoot "..\..\assets\vanessa-service")
    $manifestPath = Join-Path $assetRoot "manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "ITL_VANESSA_SERVICE_INFOBASE_TEMPLATE_MANIFEST_MISSING: '$manifestPath'."
    }
    try {
        $manifest = Read-Utf8Text -Path $manifestPath | ConvertFrom-Json
    } catch {
        throw "ITL_VANESSA_SERVICE_INFOBASE_TEMPLATE_MANIFEST_INVALID: '$manifestPath': $($_.Exception.Message)"
    }
    $artifactName = [string](Get-StateValue -State $manifest -Name "artifact" -Default "")
    $expectedSha256 = [string](Get-StateValue -State $manifest -Name "sha256" -Default "")
    $user = [string](Get-StateValue -State $manifest -Name "serviceUser" -Default "")
    if ([int](Get-StateValue -State $manifest -Name "schemaVersion" -Default 0) -ne 1 -or
        $artifactName -cne "service-infobase.dt" -or
        $expectedSha256 -notmatch '^[a-f0-9]{64}$' -or
        [string]::IsNullOrWhiteSpace($user) -or
        [bool](Get-StateValue -State $manifest -Name "passwordRequired" -Default $true) -or
        -not [bool](Get-StateValue -State $manifest -Name "unsafeActionProtectionDisabled" -Default $false)) {
        throw "ITL_VANESSA_SERVICE_INFOBASE_TEMPLATE_MANIFEST_INVALID: '$manifestPath' does not describe the qualified service template."
    }
    $artifactPath = Join-Path $assetRoot $artifactName
    if (-not (Test-Path -LiteralPath $artifactPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "ITL_VANESSA_SERVICE_INFOBASE_TEMPLATE_MISSING: '$artifactPath'."
    }
    $actualSha256 = (Get-FileHash -LiteralPath $artifactPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -cne $expectedSha256) {
        throw "ITL_VANESSA_SERVICE_INFOBASE_TEMPLATE_HASH_MISMATCH: expected='$expectedSha256' actual='$actualSha256' path='$artifactPath'."
    }
    return [pscustomobject][ordered]@{
        path = $artifactPath
        sha256 = $actualSha256
        user = $user
        password = ""
    }
}

function Get-VanessaServiceInfoBasePlan {
    param([Parameter(Mandatory = $true)][object]$State, [string]$CandidateGeneration = '')

    if ($CandidateGeneration -and $CandidateGeneration -cnotmatch '^[a-f0-9]{32}$') {
        throw 'ITL_VANESSA_SERVICE_INFOBASE_PLAN_INVALID: candidate generation is invalid.'
    }

    $template = Get-VanessaServiceInfoBaseTemplate
    $savedSchema = [int](Get-StateValue -State $State -Name "vanessaServiceInfoBaseSchemaVersion" -Default 0)
    $savedGeneration = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseGeneration" -Default "")
    $savedTemplateSha256 = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseTemplateSha256" -Default "")
    $savedUser = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseUser" -Default "")
    $savedPath = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default "")
    $markerMatches = $false
    $savedPathIsOwned = $false
    if ($savedGeneration -match '^[a-f0-9]{32}$' -and -not [string]::IsNullOrWhiteSpace($savedPath)) {
        $expectedSavedPath = Resolve-ProjectPath (".agent-1c/infobases/vanessa-service-" + $savedGeneration)
        $savedPathIsOwned = [string]::Equals(
            (Resolve-Agent1cFullPath -Path $savedPath),
            $expectedSavedPath,
            [System.StringComparison]::OrdinalIgnoreCase
        )
    }
    if ($savedPathIsOwned) {
        $savedMarkerPath = Join-Path (Resolve-Agent1cFullPath -Path $savedPath) ".itl-service-template.json"
        if (Test-Path -LiteralPath $savedMarkerPath -PathType Leaf -ErrorAction SilentlyContinue) {
            try {
                $savedMarker = Read-Utf8Text -Path $savedMarkerPath | ConvertFrom-Json
                $markerMatches = (
                    [int](Get-StateValue -State $savedMarker -Name "schemaVersion" -Default 0) -eq 1 -and
                    [string](Get-StateValue -State $savedMarker -Name "generation" -Default "") -ceq $savedGeneration -and
                    [string](Get-StateValue -State $savedMarker -Name "templateSha256" -Default "") -ceq $template.sha256 -and
                    [string](Get-StateValue -State $savedMarker -Name "serviceUser" -Default "") -ceq $template.user
                )
            } catch {
                $markerMatches = $false
            }
        }
    }
    $canReuse = ($savedSchema -ge 3 -and $savedGeneration -match '^[a-f0-9]{32}$' -and
        $savedTemplateSha256 -ceq $template.sha256 -and $savedUser -ceq $template.user -and
        $savedPathIsOwned -and $markerMatches)
    $generation = $(if ($canReuse) { $savedGeneration } elseif ($CandidateGeneration) { $CandidateGeneration } else { [guid]::NewGuid().ToString("N") })
    $path = Get-VanessaServiceInfoBasePath -State $State -Generation $generation
    if (-not $canReuse -and (Test-Path -LiteralPath $path)) {
        throw "ITL_VANESSA_SERVICE_INFOBASE_PLAN_DESTINATION_EXISTS: new generation path '$path' is already present."
    }
    $inputs = [ordered]@{
        projectRoot = (Resolve-Agent1cFullPath -Path $script:ProjectRoot).ToLowerInvariant()
        savedSchema = $savedSchema
        savedGeneration = $savedGeneration
        savedPath = $savedPath
        savedTemplateSha256 = $savedTemplateSha256
        savedUser = $savedUser
        markerMatches = $markerMatches
        savedPathIsOwned = $savedPathIsOwned
        databaseExists = (Test-Path -LiteralPath (Join-Path $path '1Cv8.1CD') -PathType Leaf)
        templatePath = $template.path
        templateSha256 = $template.sha256
        templateUser = $template.user
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $inputSha256 = [BitConverter]::ToString($sha.ComputeHash((Get-Utf8Encoding).GetBytes(($inputs | ConvertTo-Json -Compress)))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
    return [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'file'
        path = $path
        generation = $generation
        reuse = [bool]$canReuse
        inputSha256 = $inputSha256
        template = $template
    }
}

function Ensure-VanessaServiceInfoBase {
    param([Parameter(Mandatory = $true)][object]$State, [object]$AdmissionPlan = $null)

    if ($null -ne $AdmissionPlan -and (
        [int](Get-StateValue -State $AdmissionPlan -Name 'schemaVersion' -Default 0) -ne 1 -or
        [string](Get-StateValue -State $AdmissionPlan -Name 'generation' -Default '') -cnotmatch '^[a-f0-9]{32}$' -or
        [string](Get-StateValue -State $AdmissionPlan -Name 'inputSha256' -Default '') -cnotmatch '^[a-f0-9]{64}$')) {
        throw 'ITL_VANESSA_SERVICE_INFOBASE_PLAN_INVALID: expected a pinned service-base plan.'
    }
    $candidate = $(if ($null -ne $AdmissionPlan) { [string]$AdmissionPlan.generation } else { '' })
    $plan = Get-VanessaServiceInfoBasePlan -State $State -CandidateGeneration $candidate
    if ($null -ne $AdmissionPlan -and (
        [string]$AdmissionPlan.kind -cne $plan.kind -or
        [string]$AdmissionPlan.generation -cne $plan.generation -or
        [string]$AdmissionPlan.inputSha256 -cne $plan.inputSha256 -or
        [bool]$AdmissionPlan.reuse -ne $plan.reuse -or
        -not [string]::Equals([string]$AdmissionPlan.path, $plan.path, [StringComparison]::OrdinalIgnoreCase))) {
        throw 'ITL_VANESSA_SERVICE_INFOBASE_PLAN_CHANGED: service-base inputs changed while waiting; resolve and admit the complete resource set again.'
    }
    # Only current, revalidated template data is used; never execute template
    # paths or credentials supplied by a serialized admission plan.
    $template = $plan.template
    $generation = $plan.generation
    $path = $plan.path
    $savedSchema = [int](Get-StateValue -State $State -Name "vanessaServiceInfoBaseSchemaVersion" -Default 0)
    $savedGeneration = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseGeneration" -Default "")
    $savedTemplateSha256 = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseTemplateSha256" -Default "")
    $savedUser = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseUser" -Default "")
    $savedPath = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default "")
    $databasePath = Join-Path $path "1Cv8.1CD"
    $created = $false
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $path -PathType Container -ErrorAction SilentlyContinue) {
            $unexpected = @(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop)
            if ($unexpected.Count -gt 0) {
                throw "ITL_VANESSA_SERVICE_INFOBASE_INVALID: '$path' exists without 1Cv8.1CD and is not empty. Move it aside and repeat the command."
            }
        } else {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        }

        $platformPath = Get-PlatformPath
        $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
        New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
        $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-vanessa-service-create-" -Extension ".log"
        $script:LastLogPath = $logPath
        $arguments = @(
            "CREATEINFOBASE",
            (New-FileInfoBaseConnectionString -Path $path),
            "/DisableStartupDialogs",
            "/Out", $logPath
        )
        Write-Host "Creating branch-local empty Vanessa service infobase: $path"
        Write-Host "1C command: $(ConvertTo-NativeCommandLineArgument $platformPath) $(Join-OneCCreateInfoBaseCommandLineArguments -Arguments $arguments)"
        $nativeArguments = @($arguments)
        $result = Invoke-WithOneCSessionAdmissionContext `
            -InfoBaseKind "file" `
            -InfoBasePath $path `
            -RequiredSessions 1 `
            -Purpose "vanessa-service-infobase-create" `
            -ScriptBlock {
                Invoke-NativeProcessAndWaitResult `
                    -FilePath $platformPath `
                    -Arguments $nativeArguments `
                    -OneCCreateInfoBaseSyntax `
                    -TimeoutSeconds 300
            }
        if ($result.timedOut -or $result.exitCode -ne 0 -or
            -not (Test-Path -LiteralPath $databasePath -PathType Leaf -ErrorAction SilentlyContinue)) {
            throw "ITL_VANESSA_SERVICE_INFOBASE_CREATE_FAILED: exitCode=$($result.exitCode) timedOut=$($result.timedOut) path='$path' log='$logPath'."
        }
        $created = $true
    }

    $restored = $false
    if ($created) {
        Write-Host "Restoring qualified Vanessa service infobase template: $($template.path)"
        try {
            Invoke-Designer `
                -InfoBasePath $path `
                -InfoBaseKind "file" `
                -User "" `
                -Password "" `
                -DesignerArgs @("/RestoreIB", $template.path) | Out-Null
        } catch {
            throw "ITL_VANESSA_SERVICE_INFOBASE_RESTORE_FAILED: path='$path' template='$($template.path)': $($_.Exception.Message)"
        }
        $marker = [ordered]@{
            schemaVersion = 1
            generation = $generation
            templateSha256 = $template.sha256
            serviceUser = $template.user
        }
        Write-Utf8TextAtomic `
            -Path (Join-Path $path ".itl-service-template.json") `
            -Value (($marker | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
        $restored = $true
    }

    $savedKind = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseKind" -Default "")
    if ($created -or $savedKind -cne "file" -or [string]::IsNullOrWhiteSpace($savedPath) -or
        $savedSchema -lt 3 -or [string]::IsNullOrWhiteSpace($savedGeneration) -or
        $savedTemplateSha256 -cne $template.sha256 -or $savedUser -cne $template.user -or
        -not [string]::Equals((Resolve-Agent1cFullPath -Path $savedPath), $path, [System.StringComparison]::OrdinalIgnoreCase)) {
        Update-DevBranchState -State $State -Updates @{
            vanessaServiceInfoBaseKind = "file"
            vanessaServiceInfoBasePath = $path
            vanessaServiceInfoBaseGeneration = $generation
            vanessaServiceInfoBaseSchemaVersion = 3
            vanessaServiceInfoBaseTemplateSha256 = $template.sha256
            vanessaServiceInfoBaseUser = $template.user
            vanessaServiceInfoBaseUpdatedAt = (Get-Date).ToString("o")
        }
    }
    return [pscustomobject][ordered]@{
        kind = "file"
        path = $path
        generation = $generation
        created = $created
        restored = $restored
        templateSha256 = $template.sha256
        user = $template.user
        password = $template.password
    }
}

function New-VanessaExecutionFeaturePath {
    param(
        [string]$FeaturePath,
        [string]$RunDirectory,
        [object]$TestClientTopology,
        [string[]]$SelectedFeatureFiles = @()
    )

    $resolvedFeaturePath = Resolve-ProjectPath $FeaturePath
    $allFeatureFiles = @(Get-VanessaFeatureFiles -FeaturePath $resolvedFeaturePath)
    $selectedFiles = @($SelectedFeatureFiles | ForEach-Object { Resolve-Agent1cFullPath -Path $_ } | Sort-Object -Unique)
    $stageSelection = ($selectedFiles.Count -gt 0 -and $selectedFiles.Count -lt $allFeatureFiles.Count)
    $executionFiles = if ($selectedFiles.Count -gt 0) { $selectedFiles } else { $allFeatureFiles }
    $profiles = @(if ($null -ne $TestClientTopology) { @($TestClientTopology.profiles) } else { @() })

    $genericOpenPattern = '^(?<indent>[^\S\r\n]*)(?:Дано|И|Когда|Тогда|Но)[^\S\r\n]+Я[^\S\r\n]+запускаю[^\S\r\n]+сценарий[^\S\r\n]+открытия[^\S\r\n]+TestClient[^\S\r\n]+или[^\S\r\n]+подключаю[^\S\r\n]+уже[^\S\r\n]+существующий[^\S\r\n]*$'
    $filesToNormalize = New-Object System.Collections.Generic.List[string]
    foreach ($featureFile in $executionFiles) {
        $hasGenericOpener = @([System.IO.File]::ReadAllLines($featureFile) | Where-Object {
            [regex]::IsMatch([string]$_, $genericOpenPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        }).Count -gt 0
        if ($hasGenericOpener) {
            $filesToNormalize.Add($featureFile)
        }
    }
    if (-not $stageSelection -and $filesToNormalize.Count -eq 0) {
        return $resolvedFeaturePath
    }

    $defaultProfileName = if ($profiles.Count -gt 0) { [string]$profiles[0].name } else { "" }
    if ($filesToNormalize.Count -gt 0 -and ([string]::IsNullOrWhiteSpace($defaultProfileName) -or $defaultProfileName.Contains("'"))) {
        throw "ITL_VANESSA_DEFAULT_TESTCLIENT_PROFILE_INVALID: the first TestClient profile must have a non-empty name without a single quote when a scenario uses the generic TestClient opener. Use an explicit named-profile step instead."
    }

    $stagedRoot = Join-Path $RunDirectory "execution-features"
    if (Test-Path -LiteralPath $resolvedFeaturePath -PathType Container) {
        if ($stageSelection) {
            New-Item -ItemType Directory -Force -Path $stagedRoot | Out-Null
            $librariesPath = Join-Path $resolvedFeaturePath "Libraries"
            if (Test-Path -LiteralPath $librariesPath -PathType Container) {
                Copy-Item -LiteralPath $librariesPath -Destination (Join-Path $stagedRoot "Libraries") -Recurse -Force
            }
            foreach ($selectedFile in $selectedFiles) {
                $relativePath = $selectedFile.Substring($resolvedFeaturePath.Length).TrimStart([char[]]@('\', '/'))
                $targetPath = Join-Path $stagedRoot $relativePath
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $targetPath) | Out-Null
                Copy-Item -LiteralPath $selectedFile -Destination $targetPath -Force
            }
        } else {
            Copy-Item -LiteralPath $resolvedFeaturePath -Destination $stagedRoot -Recurse -Force
        }
        $stagedFeaturePath = $stagedRoot
    } else {
        New-Item -ItemType Directory -Force -Path $stagedRoot | Out-Null
        $stagedFeaturePath = Join-Path $stagedRoot (Split-Path -Leaf $resolvedFeaturePath)
        Copy-Item -LiteralPath $resolvedFeaturePath -Destination $stagedFeaturePath -Force
    }

    $normalizedCount = 0
    foreach ($sourceFeatureFile in @($filesToNormalize.ToArray())) {
        if (Test-Path -LiteralPath $resolvedFeaturePath -PathType Container) {
            $relativePath = $sourceFeatureFile.Substring($resolvedFeaturePath.Length).TrimStart([char[]]@('\', '/'))
            $stagedFeatureFile = Join-Path $stagedRoot $relativePath
        } else {
            $stagedFeatureFile = $stagedFeaturePath
        }
        $sourceLines = @([System.IO.File]::ReadAllLines($stagedFeatureFile))
        $normalizedLines = New-Object System.Collections.Generic.List[string]
        $changed = $false
        foreach ($sourceLine in $sourceLines) {
            $match = [regex]::Match([string]$sourceLine, $genericOpenPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if ($match.Success) {
                $normalizedLines.Add($match.Groups['indent'].Value + "И в таблице клиентов тестирования я активизирую строку '$defaultProfileName'")
                $changed = $true
            }
            $normalizedLines.Add([string]$sourceLine)
        }
        if ($changed) {
            [System.IO.File]::WriteAllLines($stagedFeatureFile, $normalizedLines.ToArray(), [System.Text.UTF8Encoding]::new($false))
            $normalizedCount++
        }
    }

    if ($stageSelection) {
        Write-Host "Vanessa suite selection staged $($selectedFiles.Count) application feature file(s); Libraries were retained."
    }
    if ($normalizedCount -gt 0) {
        Write-Host "Vanessa generic TestClient opener normalized to product profile '$defaultProfileName' in $normalizedCount execution feature file(s); sources were not modified."
    }
    return $stagedFeaturePath
}

function New-VanessaParamsFile {
    param(
        [string]$FeaturePath,
        [string]$RunDirectory,
        [string]$StatusPath,
        [object]$State,
        [int]$TestPort,
        [string]$VanessaVersion = "",
        [object]$TestClientTopology = $null,
        [int[]]$TestPorts = @(),
        [string]$FilterTags = $VanessaFilterTags,
        [string[]]$SelectedFeatureFiles = @(),
        [AllowNull()][object]$WindowGroup = $null
    )

    $resolvedFeaturePath = New-VanessaExecutionFeaturePath `
        -FeaturePath $FeaturePath `
        -RunDirectory $RunDirectory `
        -TestClientTopology $TestClientTopology `
        -SelectedFeatureFiles $SelectedFeatureFiles
    $infoBaseKind = Get-StateValue -State $State -Name "infoBaseKind" -Default (Get-InfoBaseKind)
    $infoBasePath = Require-Value "devBranchInfoBasePath" (Get-StateValue -State $State -Name "devBranchInfoBasePath")
    $windowSearchTimeout = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_WINDOW_SEARCH_TIMEOUT_SECONDS" -Default 60) -Default 60
    $actionAttempts = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_ACTION_ATTEMPTS" -Default 3) -Default 3
    $clientStartupTimeout = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_CLIENT_STARTUP_TIMEOUT_SECONDS" -Default 300) -Default 300
    $vanessaTextLogPath = Join-Path $RunDirectory "vanessa.log"
    $vanessaErrorsDirectory = Join-Path $RunDirectory "errors"
    try {
        [IO.Directory]::CreateDirectory($vanessaErrorsDirectory) | Out-Null
    } catch {
        throw "ITL_VANESSA_ERRORS_DIRECTORY_UNWRITABLE: '$vanessaErrorsDirectory': $($_.Exception.Message) Restore write access to this run directory and repeat the original verification command; existing artifacts were retained."
    }

    $configuredTestClientRun = ($null -ne $TestClientTopology -and
        [int]$TestClientTopology.requiredTestClientSlots -gt 0 -and
        ([bool]$TestClientTopology.configured -or [bool](Get-StateValue -State $TestClientTopology -Name "requiresExtensionTestClient" -Default $false)))
    $scenarioSettings = [ordered]@{}
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0JLRi9C/0L7Qu9C90Y/RgtGM0KjQsNCz0LjQkNGB0YHQuNC90YXRgNC+0L3QvdC+")] = $false
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0JjQvdGC0LXRgNCy0LDQu9CS0YvQv9C+0LvQvdC10L3QuNGP0KjQsNCz0LDQl9Cw0LTQsNC90L3Ri9C50J/QvtC70YzQt9C+0LLQsNGC0LXQu9C10Lw=")] = 0.1
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0J7RgdGC0LDQvdC+0LLQutCw0J/RgNC40JLQvtC30L3QuNC60L3QvtCy0LXQvdC40LjQntGI0LjQsdC60Lg=")] = $configuredTestClientRun
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0JrQvtC70LjRh9C10YHRgtCy0L7QodC10LrRg9C90LTQn9C+0LjRgdC60LDQntC60L3QsA==")] = $windowSearchTimeout
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0JrQvtC70LjRh9C10YHRgtCy0L7Qn9C+0L/Ri9GC0L7QutCS0YvQv9C+0LvQvdC10L3QuNGP0JTQtdC50YHRgtCy0LjRjw==")] = $actionAttempts
    $scenarioSettings[(ConvertFrom-Utf8Base64 "0J/QsNGD0LfQsNCf0YDQuNCe0YLQutGA0YvRgtC40LjQntC60L3QsA==")] = 0

    if ($null -eq $TestClientTopology) {
        $user = [string](Get-EnvValue -Name "IB_USER")
        $TestClientTopology = [pscustomobject][ordered]@{
            configured = $false
            path = "<legacy-default>"
            declaredTestClientCeiling = 1
            requiredTestClientSlots = 1
            requiresExtensionTestClient = $false
            profiles = @([pscustomobject][ordered]@{
                name = $(if ($user) { $user } else { "default" })
                user = $user
                password = [string](Get-EnvValue -Name "IB_PASSWORD")
                synonym = ""
                clientType = "Thin"
            })
        }
    }
    $profiles = @($TestClientTopology.profiles)
    $assignedPorts = @($TestPorts | Where-Object { $_ -gt 0 })
    if ($assignedPorts.Count -eq 0 -and $TestPort -gt 0) { $assignedPorts = @($TestPort) }
    if ($profiles.Count -gt $assignedPorts.Count) {
        throw "ITL_VANESSA_TESTCLIENT_PORTS_INSUFFICIENT: profiles=$($profiles.Count) ports=$($assignedPorts.Count)."
    }

    $testClientRecords = New-Object System.Collections.Generic.List[object]
    for ($profileIndex = 0; $profileIndex -lt $profiles.Count; $profileIndex++) {
        $profile = $profiles[$profileIndex]
        $profileConnection = Get-VanessaTestClientProfileConnection -Profile $profile -DefaultState $State
        $testClientRecord = [ordered]@{}
        $testClientRecord[(ConvertFrom-Utf8Base64 "0JjQvNGP")] = [string]$profile.name
        $testClientRecord[(ConvertFrom-Utf8Base64 "0KHQuNC90L7QvdC40Lw=")] = [string]$profile.synonym
        $testClientRecord[(ConvertFrom-Utf8Base64 "0J/Rg9GC0YzQmtCY0L3RhNC+0LHQsNC30LU=")] = New-VanessaTestClientInfoBaseArg -InfoBaseKind $profileConnection.kind -InfoBasePath $profileConnection.path
        $testClientRecord[(ConvertFrom-Utf8Base64 "0J/QvtGA0YLQl9Cw0L/Rg9GB0LrQsNCi0LXRgdGC0JrQu9C40LXQvdGC0LA=")] = [int]$assignedPorts[$profileIndex]
        $testClientRecord[(ConvertFrom-Utf8Base64 "0JTQvtC/0J/QsNGA0LDQvNC10YLRgNGL")] = New-VanessaTestClientAdditionalParams -InfoBaseKind $profileConnection.kind -User $profileConnection.user -Password $profileConnection.password
        $testClientRecord[(ConvertFrom-Utf8Base64 "0KLQuNC/0JrQu9C40LXQvdGC0LA=")] = $(if ([string]$profile.clientType -eq "Thick") { ConvertFrom-Utf8Base64 "0KLQvtC70YHRgtGL0Lk=" } else { ConvertFrom-Utf8Base64 "0KLQvtC90LrQuNC5" })
        $testClientRecord[(ConvertFrom-Utf8Base64 "0JjQvNGP0JrQvtC80L/RjNGO0YLQtdGA0LA=")] = "localhost"
        $testClientRecord[(ConvertFrom-Utf8Base64 "UElE0JrQu9C40LXQvdGC0LDQotC10YHRgtC40YDQvtCy0LDQvdC40Y8=")] = 0
        $testClientRecords.Add($testClientRecord)
    }

    $testClientSettings = [ordered]@{}
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JfQsNC/0YPRgdC60LDRgtGM0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP0KHQnNCw0LrRgdC40LzQuNC30LjRgNC+0LLQsNC90L3Ri9C80J7QutC90L7QvA==")] = $true
    $testClientSettings[(ConvertFrom-Utf8Base64 "0KLQsNC50LzQsNGD0YLQl9Cw0L/Rg9GB0LrQsDHQoQ==")] = $clientStartupTimeout
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JfQsNC60YDRi9Cy0LDRgtGM0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP0J/RgNC40L3Rg9C00LjRgtC10LvRjNC90L4=")] = $true
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JrQsNGC0LDQu9C+0LPQpNCw0LnQu9C+0LLQktGL0LLQvtC00LDQodC70YPQttC10LHQvdGL0YXQodC+0L7QsdGJ0LXQvdC40Lk=")] = $RunDirectory
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JzQvtC00LDQu9GM0L3QvtC10J7QutC90L7Qn9GA0LjQl9Cw0L/Rg9GB0LrQtdCa0LvQuNC10L3RgtCw0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP0K3RgtC+0J7RiNC40LHQutCw")] = $true
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JfQsNC60YDRi9GC0YxUZXN0Q2xpZW500J/QvtGB0LvQtdCX0LDQv9GD0YHQutCw0KHRhtC10L3QsNGA0LjQtdCy")] = $configuredTestClientRun
    $testClientSettings[(ConvertFrom-Utf8Base64 "0JTQsNC90L3Ri9C10JrQu9C40LXQvdGC0L7QstCi0LXRgdGC0LjRgNC+0LLQsNC90LjRjw==")] = @($testClientRecords.ToArray())

    $params = [ordered]@{}
    $params["Version"] = $VanessaVersion
    $params["Lang"] = "ru"
    $params["featurepath"] = $resolvedFeaturePath
    $applicationFeatureFiles = if (Test-Path -LiteralPath $resolvedFeaturePath -PathType Container) {
        @(Get-VanessaApplicationFeatureFiles -FeaturePath $resolvedFeaturePath)
    } else {
        @($resolvedFeaturePath)
    }
    $params["FeaturesToRun"] = @($applicationFeatureFiles)
    $params["projectpath"] = $script:ProjectRoot
    $params["gherkinlanguage"] = "ru"
    $params["createlogs"] = $true
    $params["logpath"] = $StatusPath
    $params["junitcreatereport"] = $true
    $params["junitpath"] = $RunDirectory
    $params["allurecreatereport"] = $false
    $params["logtotext"] = $true
    $params["logstepstotext"] = $true
    $params["logerrorstotext"] = $true
    $params["getactiveformdataonerror"] = $true
    $params["fulllog"] = $true
    $params["textlogname"] = $vanessaTextLogPath
    $params["texterrorslogname"] = $vanessaErrorsDirectory
    $params["maskpwdinlog"] = $true
    $params["outputloginconsole"] = $false
    $params["soundnotificationwhenscriptends"] = $false
    $params["dosleepusingping"] = $false
    $params["pendingequalfailed"] = $true
    $params["stoponerror"] = $configuredTestClientRun
    $params["NumberOfAttemptsToExecuteTheScript"] = 1
    $params["updatetreewhenscenariostarts"] = $false
    $params[(ConvertFrom-Utf8Base64 "0KDQsNC30YDQtdGI0LXQvdC+0JfQsNC/0YPRgdC60LDRgtGM0KLQvtC70YzQutC+0J7QtNC40L3QmtC70LjQtdC90YLQotC10YHRgtC40YDQvtCy0LDQvdC40Y8=")] = ([int]$TestClientTopology.requiredTestClientSlots -le 1)
    $portRangeValues = @($assignedPorts)
    if ($portRangeValues.Count -eq 0 -and $TestPort -gt 0) { $portRangeValues = @($TestPort) }
    $portRangeStart = [int]($portRangeValues | Measure-Object -Minimum).Minimum
    $portRangeEnd = [int]($portRangeValues | Measure-Object -Maximum).Maximum
    $params[(ConvertFrom-Utf8Base64 "0JTQuNCw0L/QsNC30L7QvdCf0L7RgNGC0L7QslRlc3RjbGllbnQ=")] = "$portRangeStart-$portRangeEnd"
    $params[(ConvertFrom-Utf8Base64 "0JLRi9C/0L7Qu9C90LXQvdC40LXQodGG0LXQvdCw0YDQuNC10LI=")] = $scenarioSettings
    $params[(ConvertFrom-Utf8Base64 "0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP")] = $testClientSettings
    $params[(ConvertFrom-Utf8Base64 "0JLRi9Cz0YDRg9C20LDRgtGM0KHRgtCw0YLRg9GB0JLRi9C/0L7Qu9C90LXQvdC40Y/QodGG0LXQvdCw0YDQuNC10LLQktCk0LDQudC7")] = $true
    $params[(ConvertFrom-Utf8Base64 "0J/Rg9GC0YzQmtCk0LDQudC70YPQlNC70Y/QktGL0LPRgNGD0LfQutC40KHRgtCw0YLRg9GB0LDQktGL0L/QvtC70L3QtdC90LjRj9Ch0YbQtdC90LDRgNC40LXQsg==")] = $StatusPath
    $params[(ConvertFrom-Utf8Base64 "0JfQsNCy0LXRgNGI0LjRgtGM0KDQsNCx0L7RgtGD0KHQuNGB0YLQtdC80Ys=")] = $true
    $params[(ConvertFrom-Utf8Base64 "0JLRi9C/0L7Qu9C90LjRgtGM0KHRhtC10L3QsNGA0LjQuA==")] = $true
    # Native VanessaExt is per TestManager process, not an infobase install.
    # useaddin maps to ИспользоватьКомпонентуVanessaExt; QuietInstall is on /C.
    $params["useaddin"] = $true
    $params["useaddinforscreencapture"] = $true
    $params["QuitIfSilentInstallationAddinFails"] = $true
    # Channel records stay with this run's evidence.
    Add-VanessaAgentLaunchParams -Params $params -ClientCodeChannelRoot (Join-Path $RunDirectory "cc") -WindowGroup $WindowGroup | Out-Null

    $normalizedFilterTags = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    if ($normalizedFilterTags.Count -gt 0) {
        # VA 1.2.043.42 JsonParams declares filtertags as the launch-setting array.
        # Gherkin stores tag names without the feature-file @ prefix; tags is metadata, not a launch alias.
        $params["filtertags"] = @($normalizedFilterTags)
    }

    $path = Join-Path $RunDirectory "VAParams.json"
    Write-Utf8Text -Path $path -Value (($params | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    return $path
}

function Protect-VanessaVerificationDiagnosticText {
    param(
        [string]$Text,
        [ValidateRange(80, 4000)][int]$MaxLength = 1500
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }
    $safe = $Text -replace '\s+', ' '
    $safe = $safe -replace '(?i)\b(password|passwd|pwd|token|secret|authorization)\s*[:=]\s*(?:"[^"]*"|''[^'']*''|\S+)', '$1=<redacted>'
    $safe = $safe -replace '(?i)\bBearer\s+\S+', 'Bearer <redacted>'
    $safe = $safe -replace '(?i)(://)[^/\s:@]+:[^@\s/]+@', '$1<redacted>@'
    $safe = $safe -replace '(?i)([?&](?:token|access_token|password|secret)=)[^&\s]+', '$1<redacted>'
    $safe = $safe -replace '(?i)(/(?:P|Password)\s+)(?:"[^"]*"|\S+)', '$1<redacted>'
    $safe = $safe -replace '(?i)\b(configuration|connectionString|infobase)\s*[:=]\s*(?:"[^"]*"|''[^'']*''|\S+)', '$1=<redacted>'
    $safe = $safe.Trim()
    if ($safe.Length -gt $MaxLength) {
        return ($safe.Substring(0, $MaxLength - 3) + "...")
    }
    return $safe
}

function Test-ItlVanessaDiagnosticScope {
    return (-not [string]::IsNullOrWhiteSpace([string]$VanessaFeaturePath) -or
        -not [string]::IsNullOrWhiteSpace([string]$VanessaFilterTags))
}

function Test-ItlYAxUnitDiagnosticScope {
    return -not [string]::IsNullOrWhiteSpace([string](Get-Variable -Name YAxUnitModule -ValueOnly -ErrorAction SilentlyContinue))
}

function Test-ItlDiagnosticVerificationScope {
    # Any runner filter makes the whole invocation diagnostic-only.
    return ((Test-ItlVanessaDiagnosticScope) -or (Test-ItlYAxUnitDiagnosticScope))
}

function Get-VanessaDiagnosticSignature {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }
    return (Get-StringSha256 -Value (($Text -replace '\s+', ' ').Trim()))
}

function Test-VanessaTestClientConnectionFailure {
    param([string]$Diagnostic)

    if ([string]::IsNullOrWhiteSpace($Diagnostic)) {
        return $false
    }
    $connectionFailure = $Diagnostic -match '(?i)(Не получилось подключить TestClient|Не удалось подключить клиент тестирования|(?:could not|failed to) connect (?:the )?TestClient)'
    $startupEvidence = $Diagnostic -match '(?i)(Прерывание по таймауту|connection timeout|PID(?:КлиентаТестирования)?\s*[:=]\s*0)'
    return ($connectionFailure -and $startupEvidence)
}

function New-VanessaRunLivenessMonitor {
    param(
        [Parameter(Mandatory = $true)][string]$RunDirectory,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )

    $stallTimeout = [int][Math]::Min(600, [Math]::Max(30, [Math]::Floor($TimeoutSeconds / 3)))
    if ($stallTimeout -ge $TimeoutSeconds) { $stallTimeout = [int][Math]::Max(10, $TimeoutSeconds - 5) }
    $stallWarning = [int][Math]::Min(300, [Math]::Max(5, [Math]::Floor($stallTimeout / 2)))
    return [pscustomobject][ordered]@{
        logPath = Join-Path (Resolve-Agent1cFullPath -Path $RunDirectory) 'vanessa.log'
        stallWarningSeconds = $stallWarning
        stallTimeoutSeconds = $stallTimeout
        # After its own timeout the run still stops its processes, reads JUnit and
        # the event log, records the result and the check journal. The published
        # phase budget includes this time so the runner, which extends exactly to
        # it, does not kill the helper at the same instant (PM5 2026-11-17,
        # compact-20261117-013607). The 1C processes still stop at the timeout.
        ownerGraceSeconds = 180
        lastProbeAtUtc = [DateTime]::MinValue
        lastPublishedAtUtc = [DateTime]::MinValue
        lastEvidenceAtUtc = [DateTime]::UtcNow
        lastPausedMs = 0L
        lastLogLength = [int64]-1
        lastProcessSignature = ''
        lastCpuTicks = [int64]0
        lastCpuSampleAvailable = $false
        lastLiveness = ''
    }
}

function Update-VanessaRunLiveness {
    param(
        [Parameter(Mandatory = $true)][object]$Monitor,
        [Parameter(Mandatory = $true)][object]$ProbeContext,
        [Parameter(Mandatory = $true)][object]$State,
        [Parameter(Mandatory = $true)][int[]]$TestPorts,
        [Parameter(Mandatory = $true)][string]$RunParamsPath
    )

    $now = [DateTime]::UtcNow
    if ($Monitor.lastProbeAtUtc -ne [DateTime]::MinValue -and
        ($now - [DateTime]$Monitor.lastProbeAtUtc).TotalSeconds -lt 2) { return }
    $Monitor.lastProbeAtUtc = $now
    $pausedMs = [long](Get-StateValue -State $ProbeContext -Name 'pausedMs' -Default 0)
    $pauseRemainingMs = [long](Get-StateValue -State $ProbeContext -Name 'pauseRemainingMs' -Default 0)
    if ($pausedMs -gt $Monitor.lastPausedMs) {
        $Monitor.lastEvidenceAtUtc = ([DateTime]$Monitor.lastEvidenceAtUtc).AddMilliseconds($pausedMs - $Monitor.lastPausedMs)
        $Monitor.lastPausedMs = $pausedMs
    }

    $logLength = [int64]-1
    try {
        if (Test-Path -LiteralPath $Monitor.logPath -PathType Leaf -ErrorAction SilentlyContinue) {
            $logLength = [int64](Get-Item -LiteralPath $Monitor.logPath -Force -ErrorAction Stop).Length
        }
    } catch { $logLength = [int64]-1 }
    $logGrowthBytes = [int64]0
    $progressObserved = $false
    if ($logLength -ge 0) {
        if ([int64]$Monitor.lastLogLength -lt 0) {
            if ($logLength -gt 0) { $progressObserved = $true }
        } elseif ($logLength -ne [int64]$Monitor.lastLogLength) {
            $logGrowthBytes = $logLength - [int64]$Monitor.lastLogLength
            $progressObserved = $true
        }
    }

    $ownedIds = @()
    $cpuTicks = [int64]0
    $cpuSampleAvailable = $false
    $workingSetMb = 0
    try {
        $owned = @(Get-OwnVanessaTestProcesses -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath -RequireInspection)
        $ownedIds = @($owned | ForEach-Object { [int]$_.processId } | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
        foreach ($processId in $ownedIds) {
            $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
            if ($null -eq $process) { continue }
            $process.Refresh()
            $cpuTicks += [int64]$process.TotalProcessorTime.Ticks
            $workingSetMb += [int][Math]::Ceiling([double]$process.WorkingSet64 / 1MB)
            $cpuSampleAvailable = $true
        }
    } catch {
        # A transient process-inventory failure is not proof of a Vanessa stall.
        # Log/report progress can still keep the operation alive; persistent
        # absence of all evidence reaches the bounded stall timeout below.
    }
    $processSignature = ($ownedIds -join ',')
    if ($processSignature -cne [string]$Monitor.lastProcessSignature) { $progressObserved = $true }
    $cpuDeltaMilliseconds = 0
    if ($cpuSampleAvailable -and [bool]$Monitor.lastCpuSampleAvailable -and $cpuTicks -gt [int64]$Monitor.lastCpuTicks) {
        $cpuDeltaMilliseconds = [int][Math]::Floor(($cpuTicks - [int64]$Monitor.lastCpuTicks) / [TimeSpan]::TicksPerMillisecond)
        $progressObserved = $true
    }
    if ($progressObserved) { $Monitor.lastEvidenceAtUtc = $now }

    $noProgressSeconds = [int][Math]::Max(0, [Math]::Floor(($now - [DateTime]$Monitor.lastEvidenceAtUtc).TotalSeconds))
    $liveness = if ($pauseRemainingMs -gt 0) {
        'waiting-desktop-consent'
    } elseif ($noProgressSeconds -ge [int]$Monitor.stallTimeoutSeconds) {
        'stalled-timeout'
    } elseif ($noProgressSeconds -ge [int]$Monitor.stallWarningSeconds) {
        'stalled-suspected'
    } else {
        'running-active'
    }
    $stallRemaining = [int][Math]::Max(0, [int]$Monitor.stallTimeoutSeconds - $noProgressSeconds)
    $timeoutRemaining = [int](Get-StateValue -State $ProbeContext -Name 'timeoutRemainingSeconds' -Default 0)
    $script:RunProbePhase = if ($pauseRemainingMs -gt 0) { [string]$ProbeContext.pauseRequestId } else { '' }
    $script:RunLiveness = $liveness
    $script:RunNoProgressSeconds = $noProgressSeconds
    $script:RunStallTimeoutRemainingSeconds = $stallRemaining
    $script:RunTimeoutRemainingSeconds = $(if ($timeoutRemaining -gt 0) {
        $timeoutRemaining + [int][Math]::Ceiling($pauseRemainingMs / 1000) + [int](Get-StateValue -State $Monitor -Name 'ownerGraceSeconds' -Default 0)
    } else { 0 })
    $script:RunOwnedProcessIds = @($ownedIds)
    $script:RunCpuDeltaMilliseconds = $cpuDeltaMilliseconds
    $script:RunWorkingSetMb = $workingSetMb
    $script:RunLogGrowthBytes = $logGrowthBytes
    $detail = if ($pauseRemainingMs -gt 0) {
        "Vanessa is waiting for desktop consent. Use the desktop panel to continue or cancel. Pause remaining: $([int][Math]::Ceiling($pauseRemainingMs / 1000))s."
    } else {
        "liveness=$liveness; noProgress=${noProgressSeconds}s; stallTimeoutRemaining=${stallRemaining}s; ownedPids=$(if($ownedIds.Count){$ownedIds -join ','}else{'none'}); cpuDelta=${cpuDeltaMilliseconds}ms; workingSet=${workingSetMb}MB; logGrowth=${logGrowthBytes}B; timeoutRemaining=${timeoutRemaining}s; Vanessa TESTMANAGER -> TESTCLIENT is running."
    }
    $publishDue = $Monitor.lastPublishedAtUtc -eq [DateTime]::MinValue -or
        ($now - [DateTime]$Monitor.lastPublishedAtUtc).TotalSeconds -ge 10 -or
        $liveness -cne [string]$Monitor.lastLiveness
    if ($publishDue -and -not [string]::IsNullOrWhiteSpace($RunStatusPath)) {
        $script:RunStageDetail = $detail
        $Monitor.lastPublishedAtUtc = $now
        $Monitor.lastLiveness = $liveness
        Write-RunStatus -Status 'running'
    }

    $Monitor.lastLogLength = $logLength
    $Monitor.lastProcessSignature = $processSignature
    $Monitor.lastCpuTicks = $cpuTicks
    $Monitor.lastCpuSampleAvailable = $cpuSampleAvailable
    if ($liveness -eq 'stalled-timeout') {
        Set-RunFailureContext -Category 'runner'
        throw "ITL_VANESSA_STALL_TIMEOUT stallTimeoutSeconds=$($Monitor.stallTimeoutSeconds) noProgressSeconds=$noProgressSeconds log='$($Monitor.logPath)' ownedProcessIds=$($ownedIds -join ',')"
    }
}

function Get-VanessaTestClientConnectTimeoutSeconds {
    # TESTMANAGER that never launches a TestClient (for example a modal
    # platform error while it opens the EPF) cannot pass; stop it early.
    $value = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TESTCLIENT_CONNECT_TIMEOUT_SECONDS" -Default 300) -Default 300
    if ($value -lt 0) {
        throw "Invalid VANESSA_TESTCLIENT_CONNECT_TIMEOUT_SECONDS '$value'. Use a number of seconds; 0 disables the TestClient start check."
    }
    return $value
}

function New-VanessaTestClientStartupMonitor {
    param(
        [string]$RunDirectory,
        [string[]]$ProfileNames = @(),
        [ValidateRange(1, 120)][int]$ExitDetectionSeconds = 5,
        [ValidateRange(0, 86400)][int]$ConnectTimeoutSeconds = 0
    )

    return [pscustomobject][ordered]@{
        runDirectory = Resolve-Agent1cFullPath -Path $RunDirectory
        profileNames = @($ProfileNames | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        exitDetectionSeconds = $ExitDetectionSeconds
        connectTimeoutSeconds = $ConnectTimeoutSeconds
        testClientSeen = $false
        lastProbeAt = [DateTime]::MinValue
        candidates = @{}
        failure = $null
    }
}

function Test-VanessaTestClientStartupMonitor {
    param(
        [Parameter(Mandatory = $true)][object]$Monitor,
        [Parameter(Mandatory = $true)][object]$State,
        [int[]]$TestPorts = @(),
        [Parameter(Mandatory = $true)][string]$RunParamsPath,
        [int]$ElapsedSeconds = -1
    )

    if ($null -ne $Monitor.failure -or @($Monitor.profileNames).Count -eq 0) {
        return ($null -ne $Monitor.failure)
    }
    $now = Get-Date
    if ($Monitor.lastProbeAt -ne [DateTime]::MinValue -and ($now - $Monitor.lastProbeAt).TotalMilliseconds -lt 750) {
        return $false
    }
    $Monitor.lastProbeAt = $now

    foreach ($file in @(Get-ChildItem -LiteralPath $Monitor.runDirectory -File -Filter "*.txt" -ErrorAction SilentlyContinue)) {
        $profileName = @($Monitor.profileNames | Where-Object {
            $file.BaseName -match ('^' + [regex]::Escape([string]$_) + '_\d{14}$')
        } | Select-Object -First 1)
        if ($profileName.Count -ne 1 -or $Monitor.candidates.ContainsKey($file.FullName)) { continue }
        $Monitor.candidates[$file.FullName] = [pscustomobject][ordered]@{
            profileName = [string]$profileName[0]
            outputPath = $file.FullName
            createdAt = $file.CreationTime
            processObserved = $false
            processId = 0
        }
    }
    if ($Monitor.candidates.Count -eq 0) {
        $connectTimeout = [int](Get-StateValue -State $Monitor -Name "connectTimeoutSeconds" -Default 0)
        if ($connectTimeout -le 0 -or [bool]$Monitor.testClientSeen -or $ElapsedSeconds -lt $connectTimeout) { return $false }
        # A TestClient launched without a profile /Out file still counts.
        try {
            $testClients = @(Get-OneCProcessInfo -RequireSuccess | Where-Object {
                [string](Get-StateValue -State $_ -Name "commandLine" -Default "") -match '(?i)(?:^|\s)/TESTCLIENT(?:\s|$)' -and
                (Test-OneCVanessaTestProcessBelongsToRun -ProcessInfo $_ -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath)
            })
        } catch {
            return $false
        }
        if ($testClients.Count -gt 0) { $Monitor.testClientSeen = $true; return $false }
        $identity = Get-OneCInfoBaseIdentity `
            -InfoBaseKind ([string](Get-StateValue -State $State -Name "infoBaseKind" -Default "file")) `
            -InfoBasePath ([string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default ""))
        $Monitor.failure = [pscustomobject][ordered]@{
            code = "ITL_VANESSA_TESTCLIENT_NOT_STARTED"
            profileName = (@($Monitor.profileNames) -join ',')
            infoBaseKey = [string]$identity.key
            ports = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
            outputPath = ''
            processObserved = $false
            processId = 0
            detectedAt = $now
            waitedSeconds = $ElapsedSeconds
            connectTimeoutSeconds = $connectTimeout
        }
        return $true
    }
    $Monitor.testClientSeen = $true

    try {
        $processes = @(Get-OneCProcessInfo -RequireSuccess | Where-Object {
            Test-OneCVanessaTestProcessBelongsToRun -ProcessInfo $_ -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath
        })
    } catch {
        return $false
    }
    foreach ($processInfo in $processes) {
        $commandLine = [string](Get-StateValue -State $processInfo -Name "commandLine" -Default "")
        $outputPath = Get-OneCCommandLineSwitchPath -CommandLine $commandLine -SwitchNames @("Out")
        if ([string]::IsNullOrWhiteSpace($outputPath)) { continue }
        try { $outputPath = Resolve-Agent1cFullPath -Path $outputPath } catch { continue }
        foreach ($candidatePath in @($Monitor.candidates.Keys)) {
            if ([string]::Equals([string]$candidatePath, $outputPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                $candidate = $Monitor.candidates[$candidatePath]
                $candidate.processObserved = $true
                $candidate.processId = ConvertTo-IntOrDefault -Value (Get-StateValue -State $processInfo -Name "processId" -Default 0)
            }
        }
    }

    foreach ($candidate in @($Monitor.candidates.Values)) {
        if ($candidate.processObserved) { continue }
        if (($now - [DateTime]$candidate.createdAt).TotalSeconds -lt [int]$Monitor.exitDetectionSeconds) { continue }
        $identity = Get-OneCInfoBaseIdentity `
            -InfoBaseKind ([string](Get-StateValue -State $State -Name "infoBaseKind" -Default "file")) `
            -InfoBasePath ([string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default ""))
        $Monitor.failure = [pscustomobject][ordered]@{
            code = "ITL_VANESSA_TESTCLIENT_STARTUP_EXITED"
            profileName = [string]$candidate.profileName
            infoBaseKey = [string]$identity.key
            ports = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
            outputPath = [string]$candidate.outputPath
            processObserved = $false
            processId = 0
            detectedAt = $now
            waitedSeconds = [Math]::Round(($now - [DateTime]$candidate.createdAt).TotalSeconds, 3)
        }
        return $true
    }
    return $false
}

function Get-VanessaErrorDetailsFocus {
    param([string]$Text, [string]$ReportPath = "")

    # Vanessa Automation 1.2.043.42 (upstream a0ce2ee9, form module
    # УправляемаяФорма) appends the TestClient exception after its localized
    # "ДеталиОшибки:" marker (English locale: "ErrorDetails:") at the end of the
    # "Технические данные" ("Technical data") block. Lines are read before any
    # whitespace compression, so the first exception and stack lines stay exact.
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $lines = @($Text -split '\r\n|\n|\r')
    $technicalIndex = -1
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match '^\s*(?:Технические данные|Technical data)\s*:\s*$') { $technicalIndex = $index; break }
    }
    $markerIndex = -1
    for ($index = [Math]::Max(0, $technicalIndex + 1); $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match '^\s*(?:ДеталиОшибки|ErrorDetails):\s*$') { $markerIndex = $index; break }
    }
    if ($markerIndex -lt 0) { return $null }
    $exception = ""
    $stack = ""
    for ($index = $markerIndex + 1; $index -lt $lines.Count; $index++) {
        $line = $lines[$index].Trim()
        if (-not $line) { continue }
        if (-not $exception) { $exception = $line; continue }
        if ($line -match '^\{[^{}]+\}:?') { $stack = $line; break }
    }
    if (-not $exception) { return $null }
    $serviceEnd = $(if ($technicalIndex -ge 0) { $technicalIndex } else { $markerIndex })
    $service = (@($lines | Select-Object -First $serviceEnd | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join " ")
    $parts = @($exception)
    if ($stack) { $parts += $stack }
    $focus = $parts -join " "
    if ($service) { $focus += " | Vanessa: $service" }
    if ($technicalIndex -ge 0 -and $ReportPath) { $focus += " | Technical data: $ReportPath" }
    return [pscustomobject]@{ text = $focus; exception = $exception; stack = $stack }
}

function Get-VanessaJunitSummary {
    param([string]$RunDirectory, [string[]]$ReportPaths = @(), [switch]$IncludeFeatureCoverage)

    $summary = [ordered]@{
        found = $false
        tests = 0
        failures = 0
        errors = 0
        skipped = 0
        featureSuites = @()
        testCases = @()
        files = @()
    }

    if ($ReportPaths.Count -eq 0 -and -not (Test-Path -LiteralPath $RunDirectory -PathType Container -ErrorAction SilentlyContinue)) {
        return [pscustomobject]$summary
    }

    $xmlFiles = @(if ($ReportPaths.Count -gt 0) {
        $ReportPaths | Sort-Object -Unique | ForEach-Object { Get-Item -LiteralPath $_ -ErrorAction Stop }
    } else { Get-ChildItem -LiteralPath $RunDirectory -Recurse -File -Filter "*.xml" -ErrorAction SilentlyContinue })
    foreach ($file in $xmlFiles) {
        try {
            $xml = New-Object System.Xml.XmlDocument
            $xml.Load($file.FullName)
            $nodes = @($xml.SelectNodes('//*[local-name()="testsuite" and not(ancestor::*[local-name()="testsuite"])]'))
            if ($nodes.Count -eq 0 -and $xml.DocumentElement.LocalName -eq "testsuites") {
                $nodes = @($xml.DocumentElement)
            }
            foreach ($node in $nodes) {
                if ($IncludeFeatureCoverage -and $node.LocalName -eq 'testsuite' -and $node.HasAttribute('tests') -and
                    -not $node.SelectSingleNode('.//*[local-name()="testsuite"]')) {
                    $observed = @($node.SelectNodes('./*[local-name()="testcase"]'))
                    # Aggregate-only JUnit cannot tell how many cases actually ran.
                    if ($observed.Count -eq [int]$node.GetAttribute('tests')) {
                        $summary.featureSuites += [pscustomobject]@{
                            name = $node.GetAttribute('name')
                            empty = ($observed.Count -eq 0)
                            executed = @($observed | Where-Object { -not $_.SelectSingleNode('./*[local-name()="skipped"]') }).Count
                            failed = [bool]$node.SelectSingleNode('./*[local-name()="testcase"]/*[local-name()="failure" or local-name()="error"]')
                        }
                    }
                }
                if ($node.Attributes["tests"]) {
                    $summary.tests += [int]$node.Attributes["tests"].Value
                    $summary.found = $true
                }
                if ($node.Attributes["failures"]) {
                    $summary.failures += [int]$node.Attributes["failures"].Value
                    $summary.found = $true
                }
                if ($node.Attributes["errors"]) {
                    $summary.errors += [int]$node.Attributes["errors"].Value
                    $summary.found = $true
                }
            }
            foreach ($case in @($xml.SelectNodes('//*[local-name()="testcase"]'))) {
                $caseSkippedNodes = @($case.SelectNodes('./*[local-name()="skipped"]'))
                $caseFailureNodes = @($case.SelectNodes('./*[local-name()="failure"]'))
                $caseErrorNodes = @($case.SelectNodes('./*[local-name()="error"]'))
                $caseSkipped = $caseSkippedNodes.Count -gt 0
                $caseFailure = $caseFailureNodes.Count -gt 0
                $caseError = $caseErrorNodes.Count -gt 0
                if ($caseSkipped) { $summary.skipped++ }
                $diagnosticParts = @()
                foreach ($failureNode in @($caseFailureNodes + $caseErrorNodes)) {
                    if ($failureNode.Attributes["message"]) {
                        $diagnosticParts += [string]$failureNode.Attributes["message"].Value
                    }
                    if (-not [string]::IsNullOrWhiteSpace([string]$failureNode.InnerText)) {
                        $diagnosticParts += [string]$failureNode.InnerText
                    }
                }
                $junitDiagnostic = $diagnosticParts -join " "
                $primaryDiagnostic = $junitDiagnostic
                $primarySource = "junit-failure"
                $secondaryDiagnostic = ""
                if ($caseFailure -or $caseError) {
                    $suite = $case.ParentNode
                    $suiteFailedCases = @($suite.SelectNodes('./*[local-name()="testcase" and (*[local-name()="failure"] or *[local-name()="error"])]'))
                    if ($suiteFailedCases.Count -eq 1) {
                        $properties = @{}
                        foreach ($property in @($suite.SelectNodes('./*[local-name()="properties"]/*[local-name()="property"]'))) {
                            if ($property.Attributes["name"] -and $property.Attributes["value"]) {
                                $properties[[string]$property.Attributes["name"].Value] = [string]$property.Attributes["value"].Value
                            }
                        }
                        $caseName = $(if ($case.Attributes["name"]) { [string]$case.Attributes["name"].Value } else { "" })
                        $scenarioName = $(if ($properties.ContainsKey("ИмяСценария")) { [string]$properties["ИмяСценария"] } else { "" })
                        if ([string]::IsNullOrWhiteSpace($scenarioName) -or [string]::Equals($scenarioName, $caseName, [System.StringComparison]::Ordinal)) {
                            foreach ($propertyName in @("ТекстОшибки", "ТекстИсключенияПлатформыОчищенный")) {
                                if ($properties.ContainsKey($propertyName) -and -not [string]::IsNullOrWhiteSpace([string]$properties[$propertyName])) {
                                    $primaryDiagnostic = [string]$properties[$propertyName]
                                    $primarySource = "junit-property:$propertyName"
                                    break
                                }
                            }
                        }
                    }
                }
                if ($primarySource -ne "junit-failure" -and
                    (Get-VanessaDiagnosticSignature -Text $primaryDiagnostic) -ne (Get-VanessaDiagnosticSignature -Text $junitDiagnostic)) {
                    $secondaryDiagnostic = Protect-VanessaVerificationDiagnosticText -Text $junitDiagnostic
                }
                # Display focus only: signature and classification keep the
                # complete original text, so routing and repeat decisions stay.
                $classificationDiagnostic = Protect-VanessaVerificationDiagnosticText -Text $primaryDiagnostic
                $displayDiagnostic = $classificationDiagnostic
                $diagnosticFocus = ""
                if ($primarySource -eq "junit-failure") {
                    $focus = Get-VanessaErrorDetailsFocus -Text $primaryDiagnostic -ReportPath $file.FullName
                    if ($null -ne $focus) {
                        $displayDiagnostic = Protect-VanessaVerificationDiagnosticText -Text $focus.text
                        $diagnosticFocus = "vanessa-error-details"
                    }
                }
                $summary.testCases += [pscustomobject][ordered]@{
                    name = $(if ($case.Attributes["name"]) { [string]$case.Attributes["name"].Value } else { "" })
                    className = $(if ($case.Attributes["classname"]) { [string]$case.Attributes["classname"].Value } else { "" })
                    skipped = $caseSkipped
                    failure = $caseFailure
                    error = $caseError
                    diagnostic = $displayDiagnostic
                    classificationDiagnostic = $classificationDiagnostic
                    diagnosticFocus = $diagnosticFocus
                    diagnosticSignature = Get-VanessaDiagnosticSignature -Text $primaryDiagnostic
                    diagnosticSource = $primarySource
                    secondaryDiagnostic = $secondaryDiagnostic
                    source = $file.FullName
                }
            }
            $summary.files += [pscustomobject][ordered]@{
                path = $file.FullName
                sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            }
        } catch {
            Write-Host "[WARN] Could not parse Vanessa JUnit report: $($file.FullName)"
        }
    }

    return [pscustomobject]$summary
}

function Assert-VanessaTagFilterJunitEvidence {
    param(
        [string]$RunDirectory,
        [int]$ExpectedScenarioCount,
        [string]$FilterTags
    )

    $normalizedTags = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    if ($normalizedTags.Count -eq 0) { return $null }
    $junit = Get-VanessaJunitSummary -RunDirectory $RunDirectory
    if (-not $junit.found) {
        throw "ITL_VANESSA_TAG_FILTER_EVIDENCE_MISSING: filter=$($normalizedTags -join ',') expected=$ExpectedScenarioCount JUnit was not found."
    }
    if ([int]$junit.tests -ne $ExpectedScenarioCount) {
        throw "ITL_VANESSA_TAG_FILTER_COUNT_MISMATCH: filter=$($normalizedTags -join ',') expected=$ExpectedScenarioCount actual=$($junit.tests)."
    }
    return [pscustomobject][ordered]@{
        filterTags = @($normalizedTags)
        expectedScenarioCount = $ExpectedScenarioCount
        junitScenarioCount = [int]$junit.tests
        files = @($junit.files)
    }
}

function Assert-VanessaScenarioCountJunitEvidence {
    param(
        [string]$RunDirectory,
        [int]$ExpectedScenarioCount,
        [string]$FilterTags = ""
    )

    $normalizedTags = @(ConvertTo-VanessaTagFilterList -Value $FilterTags)
    $junit = Get-VanessaJunitSummary -RunDirectory $RunDirectory
    if (-not $junit.found) {
        throw "ITL_VANESSA_SCENARIO_COUNT_EVIDENCE_MISSING: filter=$($normalizedTags -join ',') expected=$ExpectedScenarioCount JUnit was not found."
    }
    if ([int]$junit.tests -ne $ExpectedScenarioCount) {
        throw "ITL_VANESSA_SCENARIO_COUNT_MISMATCH: filter=$($normalizedTags -join ',') expected=$ExpectedScenarioCount actual=$($junit.tests). Library/export scenarios must not execute as application tests."
    }
    return [pscustomobject][ordered]@{
        filterTags = @($normalizedTags)
        expectedScenarioCount = $ExpectedScenarioCount
        junitScenarioCount = [int]$junit.tests
        files = @($junit.files)
    }
}

function Merge-VanessaScenarioCountDiagnostic {
    param(
        [Parameter(Mandatory = $true)][object]$Verification,
        [Parameter(Mandatory = $true)][string]$ScenarioCountReason
    )

    if ([string](Get-StateValue -State $Verification -Name "status" -Default "") -eq "failed") {
        $primaryReason = [string](Get-StateValue -State $Verification -Name "reason" -Default "")
        $Verification.reason = "$primaryReason Secondary scenario-count diagnostic: $ScenarioCountReason"
        return $Verification
    }

    return [pscustomobject]@{
        status = "failed"
        reason = $ScenarioCountReason
    }
}

function Get-VanessaVerificationStatus {
    param(
        [string]$RunDirectory,
        [string]$StatusPath,
        [string[]]$SelectedFeatureFiles = @(),
        [string]$FilterTags = ""
    )

    $junit = Get-VanessaJunitSummary -RunDirectory $RunDirectory -IncludeFeatureCoverage:($SelectedFeatureFiles.Count -gt 0)
    if ($junit.found) {
        if (($junit.failures + $junit.errors) -gt 0) {
            $failedCases = @($junit.testCases | Where-Object { $_.failure -or $_.error })
            $diagnostic = if ($failedCases.Count -gt 0) { [string]$failedCases[0].diagnostic } else { "" }
            $classificationDiagnostic = if ($failedCases.Count -gt 0) { [string](Get-StateValue -State $failedCases[0] -Name "classificationDiagnostic" -Default $diagnostic) } else { "" }
            $failureContext = Get-WorkflowVerificationFailureContext -Message $classificationDiagnostic
            $failureCategory = [string]$failureContext.category
            $failureRequiredAction = [string]$failureContext.requiredAction
            # Empty remains the established JUnit product-failure default for existing readers.
            if ($failureCategory -eq 'product-assertion') { $failureCategory = '' }
            if ($failureContext.requiredAction -ne 'repair-dev-branch-tooling' -and $failureCategory -ne 'test-fixture' -and
                (Test-VanessaTestClientConnectionFailure -Diagnostic $classificationDiagnostic)) {
                $failureCategory = 'runner'
                $failureRequiredAction = 'inspect-testclient-startup-diagnostics-and-repeat-original-command'
            }
            $reason = "Vanessa JUnit report contains failures/errors: failures=$($junit.failures), errors=$($junit.errors)."
            if ($SelectedFeatureFiles.Count -gt 0) {
                $reason += " Выбрано файлов Vanessa: $($SelectedFeatureFiles.Count)."
                $suites = @($junit.featureSuites)
                if ($suites.Count -gt 0) {
                    $empty = @($suites | Where-Object { $_.executed -eq 0 }).Count
                    $reason += " Наборов в JUnit: $($suites.Count), без выполненных сценариев: $empty."
                    $failedSuite = @($suites | Where-Object failed)
                    if ($failedSuite.Count -eq 1) {
                        $title = $failedSuite[0].name
                        $matchingFiles = @($SelectedFeatureFiles | Where-Object { (Get-VanessaFeatureTitle -Path $_) -ceq $title })
                        if ($matchingFiles.Count -eq 1) {
                            $expected = Get-VanessaSelectedScenarioCount -FeatureFiles $matchingFiles -FilterTags $FilterTags
                            if ($expected -gt 0) { $reason += " В упавшем наборе выполнено сценариев: $($failedSuite[0].executed) из $expected." }
                        }
                    }
                }
            }
            if ($diagnostic) {
                $reason += " First failure: $diagnostic"
            }
            return [pscustomobject]@{
                status = "failed"
                reason = $reason
                failureCategory = $failureCategory
                failureRequiredAction = $failureRequiredAction
                primaryErrorSignature = $(if ($failedCases.Count -gt 0) { [string]$failedCases[0].diagnosticSignature } else { "" })
                primaryErrorSource = $(if ($failedCases.Count -gt 0) { [string]$failedCases[0].diagnosticSource } else { "" })
                secondaryDiagnostics = @($failedCases | ForEach-Object { $_.secondaryDiagnostic } | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                featureSuites = $junit.featureSuites
            }
        }
        if ($junit.tests -gt 0) {
            return [pscustomobject]@{
                status = "passed"
                reason = "Vanessa JUnit report contains $($junit.tests) tests without failures/errors."
            }
        }
    }

    if (Test-Path -LiteralPath $StatusPath -PathType Leaf -ErrorAction SilentlyContinue) {
        $statusText = Read-Utf8Text -Path $StatusPath
        $failurePattern = '(?i)("failures?"\s*:\s*[1-9]|"failed"\s*:\s*true|"errors?"\s*:\s*[1-9]|\bfailed\b|\bfailure\b|\bexception\b|провален|ошиб[а-я]*\s*:\s*(true|[1-9]))'
        if ($statusText -match $failurePattern) {
            return [pscustomobject]@{
                status = "failed"
                reason = "Vanessa status file contains failure/error markers."
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($statusText)) {
            return [pscustomobject]@{
                status = "unknown"
                reason = "Vanessa status file was created, but no JUnit report with executed tests was found."
            }
        }
    }

    return [pscustomobject]@{
        status = "unknown"
        reason = "Vanessa finished, but no reliable status or JUnit result was found."
    }
}

function Test-VanessaEventLogConfirmsPrimaryFailure {
    param(
        [Parameter(Mandatory = $true)][object]$Verification,
        [Parameter(Mandatory = $true)][object]$EventLogVerification
    )

    if ([string](Get-StateValue -State $Verification -Name "status" -Default "") -ne "failed" -or
        [string](Get-StateValue -State $EventLogVerification -Name "status" -Default "") -ne "failed") {
        return $false
    }
    $primarySignature = [string](Get-StateValue -State $Verification -Name "primaryErrorSignature" -Default "")
    $reportPath = [string](Get-StateValue -State $EventLogVerification -Name "reportPath" -Default "")
    if ([string]::IsNullOrWhiteSpace($primarySignature) -or
        [string]::IsNullOrWhiteSpace($reportPath) -or
        -not (Test-Path -LiteralPath $reportPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $false
    }

    try {
        $report = Read-Utf8Text -Path $reportPath | ConvertFrom-Json
        $errors = @($report.errors)
        if ($errors.Count -eq 0) { return $false }
        foreach ($eventError in $errors) {
            if ((Get-VanessaDiagnosticSignature -Text ([string]$eventError.comment)) -ne $primarySignature) {
                return $false
            }
        }
        return $true
    } catch {
        return $false
    }
}

# UTC windows of failed JUnit testcases; Vanessa writes local timestamps.
function Get-VanessaFailedTestcaseWindows {
    param([string]$JUnitPath)
    $windows = @()
    if ([string]::IsNullOrWhiteSpace($JUnitPath) -or -not (Test-Path -LiteralPath $JUnitPath -PathType Leaf)) { return $windows }
    try {
        [xml]$xml = Read-Utf8Text -Path $JUnitPath
        foreach ($case in @($xml.SelectNodes('//*[local-name()="testcase"][*[local-name()="failure" or local-name()="error"]]'))) {
            $start = [datetime]::MinValue
            if (-not [datetime]::TryParseExact([string]$case.GetAttribute('timestamp'), 'yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$start)) { continue }
            $seconds = 0.0
            [void][double]::TryParse([string]$case.GetAttribute('time'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds)
            $fromUtc = $start.ToUniversalTime()
            $windows += [pscustomobject]@{ fromUtc = $fromUtc; toUtc = $fromUtc.AddSeconds([Math]::Max(0, $seconds) + 5) }
        }
    } catch { }
    return $windows
}

# The first desktop-lock interval that overlaps a failed testcase, or $null.
function Find-VanessaFailureSessionLock {
    param([object[]]$FailedWindows = @(), [object[]]$LockIntervals = @())
    foreach ($failed in @($FailedWindows)) {
        foreach ($lock in @($LockIntervals)) {
            if ([datetime]$failed.fromUtc -le [datetime]$lock.toUtc -and [datetime]$lock.fromUtc -le [datetime]$failed.toUtc) { return $lock }
        }
    }
    return $null
}

function Get-VanessaVerificationFailureRoute {
    param(
        [Parameter(Mandatory = $true)][object]$Verification,
        [Parameter(Mandatory = $true)][object]$EventLogVerification,
        [bool]$EventLogConfirmsPrimaryFailure = $false,
        # The scenarios themselves passed and only the event-log check failed.
        [bool]$ScenariosPassed = $false
    )

    $verificationStatus = [string](Get-StateValue -State $Verification -Name "status" -Default "")
    $reason = [string](Get-StateValue -State $Verification -Name "reason" -Default "")
    $failureCategory = [string](Get-StateValue -State $Verification -Name "failureCategory" -Default "")
    $classification = Get-WorkflowVerificationFailureContext -Message $reason
    $eventLogFailedIndependently = ([string](Get-StateValue -State $EventLogVerification -Name "status" -Default "") -eq "failed" -and
        -not $EventLogConfirmsPrimaryFailure)

    $category = "product-assertion"
    $requiredAction = ""
    if ($verificationStatus -eq "unknown") {
        $category = "runner"
    } elseif ($eventLogFailedIndependently) {
        $category = "event-log"
    } elseif ($classification.requiredAction -eq 'repair-dev-branch-tooling') {
        $category = 'runner'
    } elseif ($failureCategory) {
        $category = $failureCategory
    } elseif ($classification.category) {
        $category = [string]$classification.category
    }

    if ($category -eq "runner") {
        if ($classification.requiredAction -in @('repair-dev-branch-tooling', 'wait-for-testclient-capacity-and-repeat-original-command',
                'keep-user-input-idle-or-agree-dropdown-prompt-and-repeat-original-command')) {
            $requiredAction = [string]$classification.requiredAction
        } elseif ($failureCategory -eq "runner") {
            # New producer results carry the specific continuation; old runner records
            # retain their established TestClient startup continuation.
            $actionProperty = $Verification.PSObject.Properties['failureRequiredAction']
            $requiredAction = if ($null -ne $actionProperty) { [string]$actionProperty.Value } else { 'inspect-testclient-startup-diagnostics-and-repeat-original-command' }
        }
        elseif (Test-ItlDiagnosticVerificationScope) {
            $requiredAction = "fix-and-repeat-original-check"
        }
    } elseif (Test-ItlDiagnosticVerificationScope) {
        $requiredAction = "fix-and-repeat-original-check"
    } elseif ($category -eq "event-log" -and $ScenariosPassed) {
        $requiredAction = "fix-or-acknowledge-event-log-errors"
    } else {
        $requiredAction = "/itl-verify-fix"
    }

    return [pscustomobject]@{
        category = $category
        requiredAction = $requiredAction
    }
}

function Get-GitObjectIdForTreePath {
    param(
        [string]$Treeish,
        [string]$RepoPath
    )

    $normalized = ($RepoPath -replace "\\", "/").Trim("/")
    if (-not $normalized) {
        return ""
    }

    # An object id names immutable content. List it once per process instead of
    # two git processes per path: a wildcard proof input over a large src/cf
    # otherwise outlasted the runner's stale-status watchdog (2026-10-27).
    if ($Treeish -match '^[0-9a-fA-F]{40}$') {
        if (-not (Get-Variable -Name GitTreePathObjectIds -Scope Script -ErrorAction SilentlyContinue)) { $script:GitTreePathObjectIds = @{} }
        $key = "$script:ProjectRoot|$($Treeish.ToLowerInvariant())"
        if (-not $script:GitTreePathObjectIds.ContainsKey($key)) {
            $objectIds = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
            try {
                foreach ($record in @(Get-GitPathList -Arguments @('ls-tree', '-r', '-t', '-z', '--full-tree', $Treeish))) {
                    $tab = $record.IndexOf("`t")
                    if ($tab -gt 0) { $objectIds[$record.Substring($tab + 1)] = $record.Substring(0, $tab).Split(' ')[2] }
                }
                $script:GitTreePathObjectIds[$key] = $objectIds
            } catch {
                # An unknown object keeps the per-path answer below.
                $objectIds = $null
            }
        }
        if ($script:GitTreePathObjectIds.ContainsKey($key)) {
            $objectIds = $script:GitTreePathObjectIds[$key]
            if ($objectIds.ContainsKey($normalized)) { return $objectIds[$normalized] }
            return "<missing>"
        }
    }

    $treePath = "{0}:{1}" -f $Treeish, $normalized
    & git -C $script:ProjectRoot rev-parse --verify --quiet $treePath *> $null
    if ($LASTEXITCODE -ne 0) {
        return "<missing>"
    }

    $output = Get-GitOutput @("rev-parse", $treePath)
    if ($output) {
        return ([string]$output).Trim()
    }
    return "<missing>"
}

function Get-VerificationFingerprintScopePaths {
    return @(@(Get-VerificationFingerprintBaseScopePaths) + @(Get-VerificationDeclaredInputScopes) | Select-Object -Unique)
}

function Get-VerificationFingerprintBaseScopePaths {
    return @(
        $(if (-not (Test-ItlWorkplaceIgnoresConfigurationSource)) { Get-ExportPath }),
        (Get-ExtensionsPath),
        (Get-VanessaVerificationFeaturesPath),
        (Get-YAxUnitTestsPath),
        ".agent-1c/dependency-lock.json",
        "tests/verification-suites.shared.json",
        "tests/verification-suites.branch.json",
        "tests/yaxunit-suites.shared.json",
        "tests/yaxunit-suites.branch.json",
        ".agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1",
        ".agents/skills/1c-workflow/scripts/lib/agent-1c.yaxunit.ps1",
        ".agents/skills/1c-workflow/scripts/lib/agent-1c.verification-selection.ps1",
        ".agents/skills/1c-workflow/scripts/lib/agent-1c.verification-change.ps1",
        ".agents/skills/1c-workflow/scripts/lib/agent-1c.verification-modes.ps1"
    )
}

function Get-VerificationRelevantDependencyLockFingerprint {
    param([Parameter(Mandatory = $true)][string]$Treeish)

    $path = '.agent-1c/dependency-lock.json'
    if ((Get-GitObjectIdForTreePath -Treeish $Treeish -RepoPath $path) -eq '<missing>') {
        return '<missing>'
    }
    try {
        $lock = (Get-GitOutput @('show', "${Treeish}:$path")) | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "VERIFICATION_DEPENDENCY_LOCK_INVALID: '$Treeish`:$path' cannot be read as JSON: $($_.Exception.Message)"
    }
    # Only actual verification components influence proof freshness. A lock
    # timestamp, unrelated package, or new workflow commit with these same
    # bytes must not invalidate an otherwise identical result.
    $fields = @(
        'dependencies.vanessaAutomation.version',
        'dependencies.vanessaAutomation.compatibilityVersion',
        'dependencies.vanessaAutomation.downstreamRevision',
        'dependencies.vanessaAutomation.sha256',
        'dependencies.vanessaAutomation.epfSha256',
        'dependencies.vanessaAutomation.manifestSha256',
        'dependencies.vanessaAutomation.patchSha256',
        'dependencies.yaxunit.version',
        'dependencies.yaxunit.sha256',
        'dependencies.itlOndemandMcp.version',
        'dependencies.itlOndemandMcp.sha256',
        'dependencies.vanessaMcp.clientMcp.version',
        'dependencies.vanessaMcp.clientMcp.sha256',
        'dependencies.vanessaMcp.vaExtension.version',
        'dependencies.vanessaMcp.vaExtension.sha256',
        'dependencies.vanessaMcp.vaExtension.protocol',
        'dependencies.roctupMcpToolkit.version',
        'dependencies.roctupMcpToolkit.sha256'
    )
    $parts = foreach ($field in $fields) {
        "$field=$(Get-ConfigValueFromObject -Object $lock -Path $field -Default '<missing>')"
    }
    return (Get-VerificationSelectionSha256 -Text ($parts -join "`n"))
}

function Get-VerificationWorkingTreeChangePaths {
    param([string[]]$PathSpec, [switch]$IncludeIgnored)

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $hasHead = Test-GitHasAnyCommit
    $clean = $false
    $untracked = @(Get-VerificationUntrackedPaths -PathSpec $PathSpec -IncludeIgnored:$IncludeIgnored -CleanStatus ([ref]$clean))
    if ($hasHead -and $clean) { return @() }
    if ($hasHead) {
        $tracked = @(Get-GitPathList -Arguments (@(
            "diff",
            "--name-only",
            "-z",
            "--no-renames",
            "--diff-filter=ACDMRTUXB",
            "HEAD",
            "--"
        ) + @($PathSpec)))
    } else {
        $tracked = @(Get-GitPathList -Arguments (@(
            "ls-files",
            "-z",
            "--cached",
            "--"
        ) + @($PathSpec)))
    }

    $pathSet = New-Object "System.Collections.Generic.HashSet[string]" ([System.StringComparer]::Ordinal)
    foreach ($repoPath in @($tracked) + @($untracked)) {
        if ([string]::IsNullOrWhiteSpace([string]$repoPath)) {
            continue
        }
        $normalized = ([string]$repoPath -replace "\\", "/").TrimStart("/")
        [void]$pathSet.Add($normalized)
    }

    [string[]]$sorted = @($pathSet)
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    return @($sorted)
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'Get-VerificationWorkingTreeChangePaths' -Timer $itlSampleClock } }
}

function New-VerificationEffectiveTree {
    param([string[]]$ChangedPaths)

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $paths = @($ChangedPaths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    $hasHead = Test-GitHasAnyCommit
    if ($hasHead -and $paths.Count -eq 0) {
        return "HEAD"
    }

    $tempDirectory = [System.IO.Path]::GetTempPath()
    $indexPath = New-TimestampedFilePath -Directory $tempDirectory -Prefix "agent-1c-verification-index-" -Extension ".idx"
    $pathspecPath = New-TimestampedFilePath -Directory $tempDirectory -Prefix "agent-1c-verification-paths-" -Extension ".bin"
    $hadGitIndexFile = Test-Path Env:GIT_INDEX_FILE
    $previousGitIndexFile = $env:GIT_INDEX_FILE
    try {
        $env:GIT_INDEX_FILE = $indexPath
        if ($hasHead) {
            Invoke-Git @("read-tree", "HEAD")
        } else {
            Invoke-Git @("read-tree", "--empty")
        }
        if ($paths.Count -gt 0) {
            $pathspecText = (@($paths) -join ([string][char]0)) + [char]0
            [System.IO.File]::WriteAllText($pathspecPath, $pathspecText, (Get-Utf8Encoding))
            Invoke-Git @(
                "--literal-pathspecs",
                "add",
                "-A",
                "--force",
                "--pathspec-from-file=$pathspecPath",
                "--pathspec-file-nul"
            )
        }
        $tree = [string](Get-GitOutput @("write-tree"))
        if ([string]::IsNullOrWhiteSpace($tree)) {
            throw "Git did not return an effective verification tree."
        }
        return $tree.Trim()
    } finally {
        if ($hadGitIndexFile) {
            $env:GIT_INDEX_FILE = $previousGitIndexFile
        } else {
            Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue
        }
        foreach ($temporaryPath in @($indexPath, "$indexPath.lock", $pathspecPath)) {
            if (Test-Path -LiteralPath $temporaryPath -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'New-VerificationEffectiveTree' -Timer $itlSampleClock } }
}

function Get-VerificationFingerprint {
    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    $paths = @(Get-VerificationFingerprintScopePaths)
    $treeish = Get-VerificationSelectionEffectiveTree -ScopePaths $paths
    $parts = @("v5")
    foreach ($path in $paths) {
        $normalized = ($path -replace "\\", "/").Trim("/")
        if ($normalized) {
            $value = if ($normalized -eq '.agent-1c/dependency-lock.json') {
                Get-VerificationRelevantDependencyLockFingerprint -Treeish $treeish
            } else {
                Get-GitObjectIdForTreePath -Treeish $treeish -RepoPath $normalized
            }
            $parts += "$normalized=$value"
        }
    }
    return ($parts -join "|")
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'Get-VerificationFingerprint' -Timer $itlSampleClock } }
}

function Get-VerificationLoadedBaseIdentity {
    param([object]$State)

    # A source tree alone does not identify the infobase that a test observed.
    # Keep timestamps and commit ids out: reloading identical bytes in the same
    # target does not invalidate a result, whereas a different target or loaded
    # configuration does.
    $fields = @(
        'stateProjectRoot',
        'infoBaseKind',
        'devBranchInfoBasePath',
        'toolingInfoBaseGeneration',
        'vanessaServiceInfoBaseGeneration',
        'lastConfigDesignerFingerprint',
        'lastExtensionDesignerFingerprint',
        'configLoadStatus',
        'extensionLoadStatus'
    )
    $parts = @('loaded-base-v2') + @($fields | ForEach-Object {
        "$_=$([string](Get-StateValue -State $State -Name $_ -Default ''))"
    })
    return (Get-VerificationSelectionSha256 -Text ($parts -join "`n"))
}

function Get-VerificationState {
    param(
        [object]$State,
        [string]$CurrentCommit = "",
        [string]$CurrentFingerprint = ""
    )

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    # Fingerprint, plan, applicability and proof assessment must describe
    # one tree. A second, independent read below fences a prospective pass.
    $ItlVerificationTreeRead = @{}
    $status = [string](Get-StateValue -State $State -Name "lastVerificationStatus" -Default "missing")
    $commit = [string](Get-StateValue -State $State -Name "lastVerifiedCommit" -Default "")
    $fingerprint = [string](Get-StateValue -State $State -Name "lastVerifiedFingerprint" -Default "")
    $verifiedLoadedBase = [string](Get-StateValue -State $State -Name 'lastVerifiedLoadedBaseIdentity' -Default '')
    $currentLoadedBase = Get-VerificationLoadedBaseIdentity -State $State
    $currentCommitValue = $CurrentCommit
    $currentFingerprintValue = $CurrentFingerprint
    $isFresh = $false
    try {
        if (-not $currentCommitValue) {
            $currentCommitValue = Get-CurrentCommit
        }
        if (-not $currentFingerprintValue) {
            $currentFingerprintValue = Get-VerificationFingerprint
        }
        if ($fingerprint) {
            $isFresh = ($status -eq "passed" -and $fingerprint -eq $currentFingerprintValue -and
                $verifiedLoadedBase -and $verifiedLoadedBase -ceq $currentLoadedBase)
        } else {
            $isFresh = $false
        }
    } catch {
        $currentCommitValue = ""
        $currentFingerprintValue = ""
        $isFresh = $false
    }

    $oneOffIssues = @()
    $assessmentIssues = @()
    $attestedSuiteIds = @()
    $hasComponentReceipts = $null -ne (Get-StateValue -State $State -Name 'lastVerificationComponentEvidence' -Default $null)
    $hasCurrentProofReceipts = $hasComponentReceipts -or @(
        Get-VerificationCatalogValue -Value (Read-VerificationSelectionProof) -Name 'suiteEvidence' -Default @()
    ).Count -gt 0
    $verificationModel = Get-VerificationModel
    $taskAccepted = $true
    $acceptanceRemaining = @()
    if ($verificationModel -eq 'change') {
        $assessment = Get-VerificationChangeAssessment -State $State -Fingerprint $currentFingerprintValue
        $oneOffIssues = @($assessment.oneOffIssues)
        $assessmentIssues = @($assessment.issues)
        $isFresh = [bool]$assessment.passed
        $attestedSuiteIds = @(Get-StateValue -State $assessment -Name 'attestedSuiteIds' -Default @())
        $taskAccepted = [bool]$assessment.taskAccepted
        $acceptanceRemaining = @($assessment.acceptanceRemaining)
        if ($isFresh) { $status = 'passed' }
    } elseif ($hasCurrentProofReceipts -and $currentFingerprintValue) {
        $assessment = Get-VerificationCurrentProofAssessment -State $State -Fingerprint $currentFingerprintValue
        $oneOffIssues = @($assessment.oneOffIssues)
        $assessmentIssues = @($assessment.issues)
        $isFresh = [bool]$assessment.passed
        $attestedSuiteIds = @(Get-StateValue -State $assessment -Name 'attestedSuiteIds' -Default @())
        if ($isFresh) { $status = 'passed' }
    } elseif ($isFresh) {
        try {
            $oneOffIssues = @(Get-VerificationOneOffObligations | ForEach-Object {
                $assessment = Get-VerificationOneOffProofAssessment -Obligation $_ -State $State
                if (-not $assessment.passed) { [string]$assessment.issue }
            })
        } catch {
            $oneOffIssues = @("VERIFICATION_ONE_OFF_ASSESSMENT_FAILED: $($_.Exception.Message)")
        }
        if ($oneOffIssues.Count -gt 0) { $isFresh = $false }
    }

    if ($verificationModel -eq 'cumulative') {
        $activeChange = Read-VerificationChange
        if ($null -ne $activeChange) {
            $task=Get-VerificationChangeTaskAssessment -Change $activeChange
            $taskAccepted = [bool]$task.accepted
            $acceptanceRemaining = @($task.remaining)
        }
    }

    if ($isFresh -and $ItlVerificationTreeRead.ContainsKey('tree')) {
        try {
            if ($ItlVerificationTreeRead.tree -cne (Get-VerificationSelectionEffectiveTree -Fresh)) {
                throw 'Verification inputs changed during assessment. Repeat the original check on stable inputs.'
            }
        } catch {
            $isFresh = $false
            $assessmentIssues += $_.Exception.Message
        }
    }
    if ((Test-ItlPendingCompilation $State) -or (Test-ItlIntermediateCheck)) {
        $isFresh = $false
        $taskAccepted = $false
        if ($status -ne 'failed') { $status = 'partial' }
        if (-not ($assessmentIssues -match 'ITL_MODULE_CHECK_PENDING')) {
            $assessmentIssues += 'Промежуточная проверка не завершает задачу. Запустите /itl-check без -Fast.'
        }
    }
    $changeFreshPassed = $isFresh
    if (-not $taskAccepted) { $isFresh = $false }

    $effectiveStatus = $status
    if ($status -eq "passed" -and -not $isFresh) {
        $effectiveStatus = $(if ($oneOffIssues.Count -gt 0 -or $assessmentIssues.Count -gt 0 -or -not $taskAccepted) { 'partial' } else { 'stale' })
    }

    return [pscustomobject]@{
        status = $status
        effectiveStatus = $effectiveStatus
        isFreshPassed = $isFresh
        changeFreshPassed = $changeFreshPassed
        verificationModel = $verificationModel
        taskAccepted = $taskAccepted
        acceptanceRemaining = $acceptanceRemaining
        verifiedCommit = $commit
        currentCommit = $currentCommitValue
        verifiedFingerprint = $fingerprint
        verifiedLoadedBaseIdentity = $verifiedLoadedBase
        currentLoadedBaseIdentity = $currentLoadedBase
        currentFingerprint = $currentFingerprintValue
        verifiedAt = [string](Get-StateValue -State $State -Name "lastVerifiedAt" -Default "")
        reportPath = [string](Get-StateValue -State $State -Name "lastVerifiedReportPath" -Default "")
        logPath = [string](Get-StateValue -State $State -Name "lastVerificationLogPath" -Default "")
        reason = ((@([string](Get-StateValue -State $State -Name "lastVerificationReason" -Default "")) + @($oneOffIssues) + @($assessmentIssues) | Where-Object { $_ }) -join '; ')
        oneOffIssues = @($oneOffIssues)
        assessmentIssues = @($assessmentIssues)
        # Retained suites counted by the user's attestation instead of a run.
        attestedSuiteIds = @($attestedSuiteIds)
        assessmentKind = $(if ($verificationModel -eq 'change') { 'current-change' } elseif ($hasCurrentProofReceipts) { 'current-obligations' } else { 'legacy-full' })
    }
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'Get-VerificationState' -Timer $itlSampleClock } }
}

function Add-VerificationStaleIfNeeded {
    param(
        [object]$State,
        [hashtable]$Updates,
        [string]$Reason,
        [string]$CurrentCommit = (Get-CurrentCommit),
        [switch]$Force
    )

    $status = [string](Get-StateValue $State 'lastVerificationStatus' 'missing')
    $stored = [string](Get-StateValue $State 'lastVerifiedFingerprint' '')
    if ($status -eq 'passed') {
        # The assessment can promote an older status, but never demotes this
        # raw status. Stale marking only compares the two fingerprints.
        try { $currentFingerprint = if (-not $Force) { Get-VerificationFingerprint } else { '' } }
        catch { $currentFingerprint = '' }
    } else {
        $verification = Get-VerificationState -State $State
        $currentFingerprint = $verification.currentFingerprint
        $status = $verification.status
    }
    if ($status -eq "passed" -and ($Force -or $stored -ne $currentFingerprint)) {
        $Updates["lastVerificationStatus"] = "stale"
        $Updates["lastVerificationStaleAt"] = (Get-Date).ToString("o")
        $Updates["lastVerificationStaleReason"] = $Reason
    }
}

function Confirm-UnverifiedProceed {
    param(
        [object]$State,
        [string]$Operation,
        [object]$VerificationState = $null,
        [switch]$Allow,
        [switch]$ProceedOnWarn
    )

    $verification = if ($null -ne $VerificationState) { $VerificationState } else { Get-VerificationState -State $State }
    $taskAccepted = [bool](Get-StateValue -State $verification -Name 'taskAccepted' -Default $true)
    if ($verification.isFreshPassed -and $taskAccepted) {
        return $false
    }
    if ($verification.isFreshPassed -and -not $taskAccepted) {
        $verification = $verification.PSObject.Copy()
        $verification.isFreshPassed = $false
        $verification.effectiveStatus = 'partial'
        $verification.reason = "VERIFICATION_TASK_ACCEPTANCE_PENDING: resolve the existing task criteria ($(@(Get-StateValue -State $verification -Name 'acceptanceRemaining' -Default @()) -join ', ')), then complete-verification-change and repeat $Operation. An accepted increment is not whole-task acceptance."
    }

    $policy = Get-VerificationPolicy
    $oneOffIssues = @(Get-StateValue -State $verification -Name 'oneOffIssues' -Default @())
    $assessmentIssues = @(Get-StateValue -State $verification -Name 'assessmentIssues' -Default @())
    if ($policy -eq "block") {
        if ($oneOffIssues.Count -gt 0) {
            throw "$Operation stopped because verificationPolicy=block and one-off proof is pending or stale: $($oneOffIssues -join '; '). Capture the named check with begin-one-off-proof and complete-one-off-proof after the current loaded-base check; repeat the original export/close action."
        }
        if ($assessmentIssues.Count -gt 0) {
            throw "$Operation stopped because verificationPolicy=block and current obligations are incomplete: $($assessmentIssues -join '; '). Preserve current receipts, satisfy only the missing obligation through its permitted named runner or existing loaded-base/classification owner, then repeat the original action. Persistent off is not overridden by this assessment."
        }
        throw "$Operation stopped because verificationPolicy=block and fresh passed full executable verification is missing. Run verify-dev-branch before exporting or closing the branch."
    }

    Write-Host "[WARN] Current development branch has no fresh complete verification."
    Write-Host "Verification status: $($verification.effectiveStatus)"
    if ($verification.reason) {
        Write-Host "Verification reason: $($verification.reason)"
    }
    if ($verification.verifiedAt) {
        Write-Host "Last verified at: $($verification.verifiedAt)"
    }
    if ($verification.verifiedCommit) {
        Write-Host "Last verified commit: $($verification.verifiedCommit)"
    }
    if ($verification.currentCommit) {
        Write-Host "Current commit: $($verification.currentCommit)"
    }
    if ($verification.reportPath) {
        Write-Host "Last verification report: $($verification.reportPath)"
    }

    if ($Allow) {
        Write-Host "Explicit unverified override accepted for $Operation."
        if ($verification.effectiveStatus -eq "partial") {
            Write-Host "Result wording is restricted to: implemented; executable verification skipped. Do not report verified/done."
        }
        return $true
    }

    if ($ProceedOnWarn) {
        Write-Host "verificationPolicy=warn permits $Operation without an explicit override."
        return $false
    }

    throw "$Operation stopped because fresh complete verification is missing. Resolve the reported pending obligation, run verify-dev-branch if needed, or use the existing explicit unverified override."
}

function Write-VanessaDiagnosticInputManifest {
    param([string]$RunDirectory, [string[]]$FeatureFiles, [object]$State)
    $files = @($FeatureFiles | Sort-VerificationIdentityStrings -Unique | ForEach-Object {
        [ordered]@{path=Get-VerificationRepoRelativePath -Path $_; sha256=(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
    $manifest = [ordered]@{schemaVersion=1; kind='vanessa-diagnostic-inputs'; features=$files; filterTags=[string]$VanessaFilterTags; loadedBaseIdentity=Get-VerificationLoadedBaseIdentity -State $State}
    $path = Join-Path $RunDirectory 'diagnostic-inputs.json'
    Write-Utf8TextAtomic -Path $path -Value (($manifest | ConvertTo-Json -Depth 6) + "`n")
    return $path
}

function Add-VanessaVerificationEvidenceUpdates {
    param(
        [hashtable]$Updates,
        [object]$State = $null,
        [string]$Status,
        [string]$Reason,
        [string]$Commit,
        [string]$Fingerprint,
        [string]$ReportPath,
        [string]$LogPath,
        [switch]$RecordFullVerificationEvidence
    )

    if ($RecordFullVerificationEvidence) {
        $Updates["lastVerificationStatus"] = $Status
        $Updates["lastVerifiedCommit"] = $Commit
        $Updates["lastVerifiedFingerprint"] = $Fingerprint
        if ($null -ne $State) {
            $Updates['lastVerifiedLoadedBaseIdentity'] = Get-VerificationLoadedBaseIdentity -State $State
        }
        $Updates["lastVerifiedAt"] = (Get-Date).ToString("o")
        $Updates["lastVerifiedReportPath"] = $ReportPath
        $Updates["lastVerificationLogPath"] = $LogPath
        $Updates["lastVerificationReason"] = $Reason
        return
    }

    if (Test-ItlIntermediateCheck) { $script:ItlIntermediateReport = $ReportPath }
    $Updates["lastDiagnosticVerificationStatus"] = $Status
    $Updates["lastDiagnosticVerificationReason"] = $Reason
    $Updates["lastDiagnosticVerificationCommit"] = $Commit
    $Updates["lastDiagnosticVerificationFingerprint"] = $Fingerprint
    $Updates["lastDiagnosticVerificationAt"] = (Get-Date).ToString("o")
    $Updates["lastDiagnosticVerificationReportPath"] = $ReportPath
    $Updates["lastDiagnosticVerificationLogPath"] = $LogPath
    $manifest = if ($ReportPath) { Join-Path $ReportPath 'diagnostic-inputs.json' } else { '' }
    if ($manifest -and (Test-Path -LiteralPath $manifest -PathType Leaf)) {
        $Updates['lastDiagnosticVerificationInputs'] = @(New-VerificationArtifactReferences -Paths @($manifest))
    }

}

function Get-VanessaVerificationRuntimeState {
    param([Parameter(Mandatory = $true)][object]$State)

    if (-not $script:ActiveAuxiliaryVanessaContext) { return $State }
    $connection = Get-AuxiliaryContourConnection -Contour $script:ActiveAuxiliaryVanessaContext.contour
    # This projection is deliberately ephemeral. It preserves the shared
    # TestManager and branch-local files, but excludes primary runtime PIDs and
    # changes the cleanup/evidence identity to the exact auxiliary infobase.
    return [pscustomobject][ordered]@{
        devBranchName = Get-StateValue -State $State -Name "devBranchName" -Default ""
        safeDevBranchName = Get-StateValue -State $State -Name "safeDevBranchName" -Default ""
        worktreePath = Get-StateValue -State $State -Name "worktreePath" -Default ""
        stateProjectRoot = Get-StateValue -State $State -Name "stateProjectRoot" -Default ""
        infoBaseKind = $connection.kind
        devBranchInfoBasePath = $connection.path
        vanessaServiceInfoBasePath = Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default ""
        vanessaTestPort = Get-StateValue -State $State -Name "vanessaTestPort" -Default 0
        vanessaTestPorts = @(Get-StateValue -State $State -Name "vanessaTestPorts" -Default @())
    }
}

function New-VanessaScenarioFailure {
    param($Verification, $FailureRoute, $EventLogVerification, $SelectionPlan, [string]$RunDirectory)

    $failure = [InvalidOperationException]::new("Vanessa verification did not pass: $($Verification.status). $($Verification.reason)")
    $failure.Data['vanessaRunDirectory'] = $RunDirectory
    # Cleanup failures replace the JUnit result and carry no feature evidence.
    if ($FailureRoute.category -eq 'product-assertion' -and $EventLogVerification.status -in @('passed','skipped') -and
        $Verification.PSObject.Properties['featureSuites'] -and $null -ne $SelectionPlan -and
        @(Get-VerificationCatalogValue $SelectionPlan 'acceptanceSuites' @() | Where-Object { (Get-VerificationCatalogValue $_ 'independentAfterFailure' $false) -and $_.id -in $SelectionPlan.selectedSuiteIds }).Count -gt 0) {
        $failure.Data['vanessaFeatureSuites'] = @($Verification.featureSuites)
    }
    return $failure
}

function Run-DevBranchTests {
    param(
        [switch]$RecordFullVerificationEvidence,
        [switch]$IndependentContinuation,
        [string]$EventLogCursorPath = "",
        [Nullable[datetime]]$EventLogBoundaryAt = $null,
        [string]$EventLogCursorScope = "vanessa-only"
    )

    $itlSampleClock = if ($env:ITL_CHECK_PROFILE -eq '1' -and (Test-Path variable:script:ItlCheckProfile) -and $script:ItlCheckProfile) { [Diagnostics.Stopwatch]::StartNew() }
    try {
    if ($VerificationTrigger -eq "repair") {
        Get-ItlMatchingVerificationRepairSession | Out-Null
    }
    if (Test-ItlDiagnosticVerificationScope) {
        $RecordFullVerificationEvidence = $false
    }
    Set-RunStage -Stage "vanessa.prepare" -Detail "Preparing Vanessa Automation verification."
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation "check-dev-branch"
    Assert-DevBranchExtensionInitialized -State $state -Operation "check-dev-branch"
    $targetProbe = $null
    if (-not $script:ActiveAuxiliaryVanessaContext) {
        # Only this Vanessa preparation can consume the additional observation.
        # An earlier YAxUnit runner never supplies a VAExtension result.
        $diagnostic = Test-ItlDiagnosticVerificationScope
        if (-not $diagnostic -and $VerificationTrigger -ne 'repair') { $targetProbe = @{} }
        $state = Ensure-ProjectTestsReady -State $state -TrustCurrentProof:$diagnostic -VanessaTargetProbe $targetProbe
    }
    $state = Assert-DevBranchApplicationReady -State $state -Operation "Vanessa verification"
    Sync-DevBranchContextToDotEnv -State $state
    $serviceInfoBase = $null
    $state = Ensure-VanessaMcpInstalled -State $state -PreparedServiceInfoBase ([ref]$serviceInfoBase) -VanessaTargetProbe $targetProbe

    Assert-VanessaSourceBuildArchiveMatchesActivePin
    $vanessa = Ensure-VanessaAutomationReady

    $featuresPath = Get-VanessaFeaturesPath
    $featureFiles = @(Get-VanessaFeatureFiles -FeaturePath $featuresPath)
    if ($featureFiles.Count -eq 0) {
        throw "No Vanessa .feature files found under '$featuresPath'. Create tests in tests/features before running dev branch tests."
    }
    $applicationFeatureFiles = @(Get-VanessaApplicationFeatureFiles -FeaturePath $featuresPath)
    $selectionPlan = $null
    if (-not $script:ActiveAuxiliaryVanessaContext -and -not (Test-ItlDiagnosticVerificationScope)) {
        $selectionPlan = if ($null -ne $script:ActiveVerificationSelectionPlan) {
            $script:ActiveVerificationSelectionPlan
        } else {
            New-VerificationSelectionPlan -ApplicationFeatureFiles $applicationFeatureFiles -RequireObservedReceipts
        }
        $applicationFeatureFiles = @($selectionPlan.selectedFeatureFiles)
        $script:ActiveVerificationSelectionPlan = $selectionPlan
        Write-Host "Vanessa verification selection: $($selectionPlan.mode); suites=$(@($selectionPlan.selectedSuiteIds) -join ','); files=$($applicationFeatureFiles.Count)."
        Write-Host "Vanessa verification selection reason: $($selectionPlan.reason)"
    }

    try {
        $testClientTopology = Get-VanessaTestClientTopology -FeatureFiles $applicationFeatureFiles -FilterTags $VanessaFilterTags
        $expectedScenarioCount = Get-VanessaSelectedScenarioCount -FeatureFiles $applicationFeatureFiles -FilterTags $VanessaFilterTags
        if ($expectedScenarioCount -le 0) {
            if (@(ConvertTo-VanessaTagFilterList -Value $VanessaFilterTags).Count -gt 0) {
                throw "ITL_VANESSA_TAG_FILTER_NO_SCENARIOS: filter='$VanessaFilterTags' selected no scenarios."
            }
            throw "ITL_VANESSA_APPLICATION_SCENARIOS_MISSING: no application scenarios were found outside the Libraries directory."
        }
    } catch {
        if ($_.Exception.Message -match '^ITL_VANESSA_TEST_FIXTURE_') {
            Set-RunFailureContext -Category "test-fixture" -RequiredAction "/itl-verify-fix"
        } else {
            Set-RunFailureContext -Category "runner"
        }
        throw
    }

    $testPortLeaseToken = [string](Get-StateValue -State $state -Name "vanessaTestPortLeaseToken" -Default "")
    if ([string]::IsNullOrWhiteSpace($testPortLeaseToken)) {
        $testPortLeaseToken = New-ItlManagedPortLeaseToken
        Update-DevBranchState -State $state -Updates @{ vanessaTestPortLeaseToken = $testPortLeaseToken }
        $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")
    }
    try {
        $testPortCount = [Math]::Max(1, @($testClientTopology.profiles).Count)
        $testPorts = @(Resolve-VanessaTestPorts -State $state -Count $testPortCount -LeaseToken $testPortLeaseToken)
        $testPort = [int]$testPorts[0]
    } catch {
        Set-RunFailureContext -Category "runner"
        throw
    }
    Update-DevBranchState -State $state -Updates @{
        vanessaTestPort = $testPort
        vanessaTestPorts = @($testPorts)
        vanessaTestPortLeaseToken = $testPortLeaseToken
        vanessaTestPortUpdatedAt = (Get-Date).ToString("o")
    }
    $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")
    Save-VanessaTestSettingsToDotEnv -Port $testPort
    $auxiliaryVerification = [bool]($script:ActiveAuxiliaryVanessaContext -and $script:ActiveAuxiliaryVanessaContext.contour)
    if (-not $auxiliaryVerification) {
        $state = Ensure-DevBranchEventLogBaseline -State $state
    }
    $runtimeState = Get-VanessaVerificationRuntimeState -State $state
    Invoke-ForeignVanessaTestProcessPolicy -State $runtimeState -TestPort $testPort
    if (-not $IndependentContinuation) {
        Invoke-DevBranchVanessaRuntimeRelease -State $runtimeState -Reason "Vanessa verification preflight" | Out-Null
    }

    $runDirectory = New-VanessaRunDirectory
    $diagnosticInputManifest = ''
    if (Test-ItlDiagnosticVerificationScope) {
        $diagnosticInputManifest = Write-VanessaDiagnosticInputManifest -RunDirectory $runDirectory -FeatureFiles $featureFiles -State $runtimeState
    }
    $statusPath = Join-Path $runDirectory "status.json"
    $runEventLogCursorPath = Join-Path $runDirectory "event-log-cursor.json"
    $skipEventLogReason = if ($auxiliaryVerification) {
        "Auxiliary event-log verification is unavailable; primary event-log evidence was not used."
    } else {
        "ITL_CHECK_EVENT_LOG=off skipped event-log verification."
    }
    if ($auxiliaryVerification) {
        $EventLogBoundaryAt = Get-Date
        $EventLogCursorScope = "auxiliary-unavailable"
        Write-Utf8TextAtomic -Path $runEventLogCursorPath -Value (([ordered]@{
            schemaVersion = 1
            capturedAt = ([datetime]$EventLogBoundaryAt).ToString("o")
            sourceKey = ""
            scope = $EventLogCursorScope
        } | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
    } elseif ($EventLogCursorPath) {
        [System.IO.File]::Copy($EventLogCursorPath, $runEventLogCursorPath, $true)
        $externalCursorInfo = Read-DevBranchEventLogCursorInfo -Path $runEventLogCursorPath
        if ($null -eq $EventLogBoundaryAt) { $EventLogBoundaryAt = $externalCursorInfo.capturedAt }
    } else {
        New-DevBranchEventLogCursor -State $state -Path $runEventLogCursorPath | Out-Null
        $localCursorInfo = Read-DevBranchEventLogCursorInfo -Path $runEventLogCursorPath
        $EventLogBoundaryAt = $localCursorInfo.capturedAt
        $EventLogCursorScope = "vanessa-only"
    }
    $runCursorEvidence = Read-Utf8Text -Path $runEventLogCursorPath | ConvertFrom-Json
    $runCursorEvidence | Add-Member -NotePropertyName scope -NotePropertyValue $EventLogCursorScope -Force
    $runCursorEvidence | Add-Member -NotePropertyName boundaryAt -NotePropertyValue ([datetime]$EventLogBoundaryAt).ToString("o") -Force
    # The run window and its diagnostic role are output provenance for later
    # event-log reports; they do not move or replace any event-log cursor.
    $runCursorEvidence | Add-Member -NotePropertyName runStartedAt -NotePropertyValue (Get-Date).ToString("o") -Force
    $runCursorEvidence | Add-Member -NotePropertyName diagnosticRun -NotePropertyValue (-not [bool]$RecordFullVerificationEvidence) -Force
    Write-Utf8TextAtomic -Path $runEventLogCursorPath -Value (($runCursorEvidence | ConvertTo-Json -Depth 6) + [Environment]::NewLine)
    $eventLogPreviewRequested = Test-VanessaRunEventLogPreviewRequested -AuxiliaryVerification:$auxiliaryVerification
    $eventLogPreviewCursorPath = ""
    if ($eventLogPreviewRequested) {
        # A run-local byte cursor taken immediately before TestManager bounds the
        # preview scan to this run's own records instead of the whole pending
        # debt range; the lifecycle cursor and its copy above stay untouched.
        try {
            $eventLogPreviewCursorPath = New-DevBranchEventLogCursor -State $state -Path (Join-Path $runDirectory "event-log-preview-cursor.json")
        } catch {
            $eventLogPreviewCursorPath = $runEventLogCursorPath
            Write-Host "[WARN] Vanessa event-log preview cursor was not captured: $($_.Exception.Message). The preview scans from the run cursor copy."
        }
    }
    # The helper group exists before TestManager so that its TestClients start hidden;
    # TestManager becomes the group root on the first monitor probe.
    $windowGroup = if ([int]$testClientTopology.requiredTestClientSlots -gt 0) {
        Start-ItlWindowHelperGroup -Directory (Join-Path $runDirectory 'wh') -Owner runner
    } else { $null }
    $windowGroupRoot = [pscustomobject]@{ adopted = $false }
    $paramsPath = New-VanessaParamsFile `
        -FeaturePath $featuresPath `
        -RunDirectory $runDirectory `
        -StatusPath $statusPath `
        -State $runtimeState `
        -TestPort $testPort `
        -VanessaVersion $vanessa.version `
        -TestClientTopology $testClientTopology `
        -TestPorts $testPorts `
        -FilterTags $VanessaFilterTags `
        -SelectedFeatureFiles $applicationFeatureFiles `
        -WindowGroup $windowGroup
    Publish-Agent1cVanessaRunEvidence `
        -State $runtimeState `
        -TestPorts $testPorts `
        -RunParamsPath $paramsPath

    Write-Host "Vanessa Automation EPF: $($vanessa.epfPath)"
    Write-Host "Vanessa features: $(Resolve-ProjectPath $featuresPath)"
    Write-Host "Vanessa report directory: $runDirectory"
    Write-Host "Vanessa params: $paramsPath"
    Write-Host "Vanessa TestManager service infobase: $($serviceInfoBase.path)"
    Write-Host "Vanessa TestClient target infobase: $($runtimeState.devBranchInfoBasePath)"
    Write-Host "Vanessa TestClient profiles: $(@($testClientTopology.profiles).Count); manifest ceiling: $($testClientTopology.declaredTestClientCeiling); required by selected scenarios: $($testClientTopology.requiredTestClientSlots); ports: $($testPorts -join ',')"
    if ($VanessaFilterTags) {
        Write-Host "Vanessa tag filter: $VanessaFilterTags"
    }
    if (-not $RecordFullVerificationEvidence) {
        Write-Host "[WARN] Diagnostic-only Vanessa run: it does not create fresh full verification proof and cannot authorize result export or complete a repair session."
    }
    Write-Host "Dev branch tests use TESTMANAGER -> TESTCLIENT and do not load configuration files. Use check-dev-branch for the normal post-change update plus test cycle."

    $command = New-VanessaStartFeaturePlayerCommand -ParamsPath $paramsPath
    $enterpriseArgs = @("/Execute", $vanessa.epfPath, "/C$command")
    $logPath = ""
    $currentCommit = Get-CurrentCommit
    $currentFingerprint = if ($script:ActiveAuxiliaryVanessaContext) { [string]$script:ActiveAuxiliaryVanessaContext.verificationFingerprint } else { Get-VerificationFingerprint }
    $timeoutBudget = Get-VanessaRunTimeoutBudget -FeatureFiles $applicationFeatureFiles -State $state
    $timeoutSeconds = [int]$timeoutBudget.seconds
    # The check journal records this run's per-feature durations for later budgets.
    Set-ItlCheckTimingValue -Name vanessaRunDirectory -Value $runDirectory
    $runLivenessMonitor = New-VanessaRunLivenessMonitor -RunDirectory $runDirectory -TimeoutSeconds $timeoutSeconds
    $runStartedAt = Get-Date
    $runFinishedAt = $null
    $eventLogVerification = $null
    $eventLogDebtUpdates = @{}
    $eventLogBoundaryUpdates = @{}
    $runnerStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $cleanupDurationMs = [int64]0
    $eventLogDurationMs = [int64]0
    $postProcessStopwatch = $null
    $testClientConnectTimeout = if ([int]$testClientTopology.requiredTestClientSlots -gt 0) {
        [Math]::Min((Get-VanessaTestClientConnectTimeoutSeconds), $timeoutSeconds)
    } else { 0 }
    $testClientStartupMonitor = New-VanessaTestClientStartupMonitor `
        -RunDirectory $runDirectory `
        -ProfileNames @($testClientTopology.profiles | ForEach-Object { [string]$_.name }) `
        -ConnectTimeoutSeconds $testClientConnectTimeout
    Write-Host "Vanessa test timeout: $timeoutSeconds seconds (source: $($timeoutBudget.source))"
    $admissionTargets = @(Get-VanessaTestClientAdmissionTargets -Topology $testClientTopology -DefaultState $state)
    $runDatabaseResources = @(Get-VanessaTestClientDatabaseResources -Topology $testClientTopology -DefaultState $state)
    $sessionWait = Get-OneCSessionWaitParameters -DefaultTimeoutSeconds ([math]::Min(300, $timeoutSeconds))
    try {
        Set-RunStage -Stage "vanessa.run" -Detail "Running TESTMANAGER and TESTCLIENT."
        # A repeated TESTMANAGER is a new process: let the window helper adopt it.
        $logPath = Invoke-OneCLaunchWithSignatureRetry -InfoBasePath ([string]$serviceInfoBase.path) -BeforeRetry { $windowGroupRoot.adopted = $false } -Launch {
            $pauseProbe = $null
            if ($null -ne $windowGroup -and $windowGroup.ready) {
                $baseline = Get-ItlWindowHelperPause -Directory $windowGroup.directory -NowUtc ([DateTime]::UtcNow)
                $baselinePausedMs = if ($null -ne $baseline) { [long]$baseline.elapsedMs } else { 0L }
                $runLivenessMonitor.lastPausedMs = 0L
                $pauseProbe = {
                    param($observedAt)
                    $snapshot = Get-ItlWindowHelperPause -Directory $windowGroup.directory -NowUtc $observedAt
                    if ($null -ne $snapshot) {
                        $snapshot.elapsedMs = [Math]::Max(0L, $snapshot.elapsedMs - $baselinePausedMs)
                        return $snapshot
                    }
                }
            }
            Invoke-Enterprise `
            -InfoBasePath $serviceInfoBase.path `
            -InfoBaseKind $serviceInfoBase.kind `
            -User $serviceInfoBase.user `
            -Password $serviceInfoBase.password `
            -EnterpriseArgs $enterpriseArgs `
            -TestClientPort $testPort `
            -ExpectedSessionCount 1 `
            -AdditionalSessionAdmissions $admissionTargets `
            -AdditionalRunResources $runDatabaseResources `
            -RunParamsPath $paramsPath `
            -OwnedProcessCleanup { param($scopes) Stop-OwnVanessaRunScopeProcesses -Scopes $scopes } `
            @sessionWait `
            -TimeoutSeconds $timeoutSeconds `
            -DeadlinePauseProbe $pauseProbe `
            -CompletionProbe {
                param($probeContext)
                if (-not $windowGroupRoot.adopted -and [int]$probeContext.processId -gt 0 -and $null -ne $windowGroup -and $windowGroup.ready) {
                    $windowGroupRoot.adopted = $true
                    Add-ItlWindowHelperRoot -Group $windowGroup -ProcessId ([int]$probeContext.processId) | Out-Null
                }
                Update-VanessaRunLiveness -Monitor $runLivenessMonitor -ProbeContext $probeContext -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath
                $probeStatus = Get-VanessaVerificationStatus -RunDirectory $runDirectory -StatusPath $statusPath
                if ($probeStatus.status -in @("passed", "failed")) { return $true }
                return (Test-VanessaTestClientStartupMonitor -Monitor $testClientStartupMonitor -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath -ElapsedSeconds ([int]$probeContext.elapsedSeconds))
            } `
            -CompletionGraceSeconds 10 `
            -OnTimeout {
                Write-Host "[WARN] Vanessa verify exceeded timeout; stopping own TESTMANAGER/TESTCLIENT processes."
                Stop-OwnHungVanessaTestClients -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath
            }
        }
        if ($null -ne $testClientStartupMonitor.failure) {
            $startupFailure = $testClientStartupMonitor.failure
            if ([string]$startupFailure.code -ceq 'ITL_VANESSA_TESTCLIENT_NOT_STARTED') {
                Set-RunFailureContext -Category 'runner'
                throw "ITL_VANESSA_TESTCLIENT_NOT_STARTED: profiles='$($startupFailure.profileName)' infoBaseKey='$($startupFailure.infoBaseKey)' ports='$(@($startupFailure.ports) -join ',')' waitedSeconds=$($startupFailure.waitedSeconds). TESTMANAGER launched no owned /TESTCLIENT process within VANESSA_TESTCLIENT_CONNECT_TIMEOUT_SECONDS=$($startupFailure.connectTimeoutSeconds); the remaining $timeoutSeconds-second test timeout was not awaited. A platform error dialog in TESTMANAGER (for example a Vanessa form that does not compile in the thin client) or a very slow infobase start causes this; read the 1C process diagnostics and event log of this run, fix the cause or raise the setting, then repeat the run."
            }
            throw "$($startupFailure.code): profile='$($startupFailure.profileName)' infoBaseKey='$($startupFailure.infoBaseKey)' ports='$(@($startupFailure.ports) -join ',')' processObserved=$($startupFailure.processObserved) pid=$($startupFailure.processId) out='$($startupFailure.outputPath)' waitedSeconds=$($startupFailure.waitedSeconds). The TestClient /Out file was created, but no matching owned /TESTCLIENT process remained; the 300-second Vanessa connection timeout was not awaited."
        }
        $runnerStopwatch.Stop()
    } catch {
        if ($runnerStopwatch.IsRunning) { $runnerStopwatch.Stop() }
        Set-RunStage -Stage "vanessa.postprocess" -Detail "Cleaning up and reading verification evidence after a failed runner."
        $postProcessStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $runFinishedAt = Get-Date
        Complete-VanessaRunEventLogWindow -CursorPath $runEventLogCursorPath -FinishedAt $runFinishedAt
        $logPath = $script:LastLogPath
        Write-OneCVanessaProcessDiagnostics -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath -Context "Vanessa verify failed; active 1C process diagnostics"
        Write-ItlWindowHelperFailureDiagnostics -Group $windowGroup
        $cleanupStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        Stop-OwnHungVanessaTestClients -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath
        $cleanupStopwatch.Stop(); $cleanupDurationMs = $cleanupStopwatch.ElapsedMilliseconds
        $eventLogReason = ""
        try {
            $eventLogStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $eventLogVerification = if ($script:ItlSkipEventLogForVerification -or $auxiliaryVerification) {
                [pscustomobject]@{ status = "skipped"; reason = $skipEventLogReason; reader = ""; baselinePath = ""; reportPath = ""; newErrorCount = 0; legacyErrorCount = 0; checkedUntil = $runFinishedAt; scannedBytes = 0; scanMode = "skipped" }
            } else {
                Test-DevBranchEventLogAfterVanessa -State $state -RunStartedAt $runStartedAt -RunFinishedAt $runFinishedAt -RunDirectory $runDirectory -CursorPath $runEventLogCursorPath -BoundaryStartedAt $EventLogBoundaryAt -CursorScope $EventLogCursorScope
            }
            $eventLogStopwatch.Stop(); $eventLogDurationMs = $eventLogStopwatch.ElapsedMilliseconds
            if ($EventLogCursorScope -eq "lifecycle-pending" -and $eventLogVerification.status -ne "skipped") {
                $debtResult = Resolve-DevBranchEventLogDebt -State $state -Verification $eventLogVerification -Fingerprint $currentFingerprint -Trigger $(if ($VerificationTrigger) { $VerificationTrigger } else { "command" })
                $eventLogVerification = $debtResult.verification
                $eventLogDebtUpdates = $debtResult.updates
            }
            if ($EventLogCursorScope -eq "lifecycle-pending" -and $eventLogVerification.scanMode -notin @("failed", "skipped")) {
                $eventLogBoundaryUpdates = Complete-DevBranchEventLogObservation -State $state -Status $eventLogVerification.status -Fingerprint $currentFingerprint -ReportPath $eventLogVerification.reportPath
            }
            $eventLogReason = $eventLogVerification.reason
        } catch {
            $eventLogReason = "1C event log check failed after Vanessa failure: $($_.Exception.Message)"
        }
        $failureReason = $_.Exception.Message
        if ($eventLogReason) {
            $failureReason = "$failureReason Event log: $eventLogReason"
        }
        if ($eventLogPreviewRequested) {
            Write-VanessaRunEventLogPreview -State $state -RunDirectory $runDirectory -CursorPath $eventLogPreviewCursorPath -RunStartedAt $runStartedAt -RunFinishedAt $runFinishedAt
        }
        $updates = @{
            lastVanessaTestAt = (Get-Date).ToString("o")
            lastVanessaStartedAt = $runStartedAt.ToString("o")
            lastVanessaFinishedAt = $runFinishedAt.ToString("o")
            lastVanessaFeaturePath = $featuresPath
            lastVanessaReportPath = $runDirectory
            lastVanessaParamsPath = $paramsPath
            lastVanessaStatusPath = $statusPath
            lastVanessaLogPath = $logPath
            lastVanessaTestPort = $testPort
            lastVanessaTestPid = $script:LastProcessId
            lastVanessaTimedOut = $script:LastProcessTimedOut
            lastVanessaTimeoutSeconds = $timeoutSeconds
        }
        if (-not $IndependentContinuation) {
            Add-VanessaVerificationEvidenceUpdates -Updates $updates -State $state -Status "failed" -Reason $failureReason -Commit $currentCommit -Fingerprint $currentFingerprint -ReportPath $runDirectory -LogPath $logPath -RecordFullVerificationEvidence:$RecordFullVerificationEvidence
        }
        if ($null -ne $eventLogVerification) {
            $updates["lastVanessaEventLogReader"] = $eventLogVerification.reader
            $updates["lastVanessaEventLogBaselinePath"] = $eventLogVerification.baselinePath
            $updates["lastVanessaEventLogNewErrorsPath"] = $eventLogVerification.reportPath
            $updates["lastVanessaEventLogNewErrorCount"] = $eventLogVerification.newErrorCount
            $updates["lastVanessaEventLogLegacyErrorCount"] = $eventLogVerification.legacyErrorCount
            $updates["lastVanessaEventLogCheckedUntil"] = $eventLogVerification.checkedUntil.ToString("o")
            $updates["lastVanessaEventLogScannedBytes"] = $eventLogVerification.scannedBytes
            $updates["lastVanessaEventLogScanMode"] = $eventLogVerification.scanMode
            $updates["lastVanessaEventLogCursorScope"] = [string](Get-StateValue -State $eventLogVerification -Name "cursorScope" -Default $EventLogCursorScope)
            $updates["lastVanessaEventLogCursorSourceKey"] = [string](Get-StateValue -State $eventLogVerification -Name "cursorSourceKey" -Default "")
            $updates["lastVanessaEventLogCursorCapturedAt"] = [string](Get-StateValue -State $eventLogVerification -Name "cursorCapturedAt" -Default $EventLogBoundaryAt)
        }
        foreach ($key in $eventLogDebtUpdates.Keys) { $updates[$key] = $eventLogDebtUpdates[$key] }
        foreach ($key in $eventLogBoundaryUpdates.Keys) { $updates[$key] = $eventLogBoundaryUpdates[$key] }
        $postProcessStopwatch.Stop()
        $updates["lastVanessaRunnerDurationMs"] = [int64]$runnerStopwatch.ElapsedMilliseconds
        $updates["lastVanessaCleanupDurationMs"] = $cleanupDurationMs
        $updates["lastVanessaEventLogDurationMs"] = $eventLogDurationMs
        $updates["lastVanessaPostProcessDurationMs"] = [int64]$postProcessStopwatch.ElapsedMilliseconds
        if ($null -ne $selectionPlan -and -not $auxiliaryVerification -and -not (Test-ItlDiagnosticVerificationScope)) {
            try { Complete-VerificationSelectionProof -Plan $selectionPlan -State $state -RunDirectory $runDirectory -Status 'failed' }
            catch { Write-Warning "Could not persist the failed retained receipt: $($_.Exception.Message). The original native failure remains primary." }
        }
        Update-ActiveVanessaVerificationState -State $state -Updates $updates
        $script:ActiveVerificationSelectionPlan = $null
        throw
    }
    Set-RunStage -Stage "vanessa.postprocess" -Detail "Cleaning up and reading JUnit and event-log evidence."
    $runFinishedAt = Get-Date
    Complete-VanessaRunEventLogWindow -CursorPath $runEventLogCursorPath -FinishedAt $runFinishedAt
    $postProcessStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $verification = Get-VanessaVerificationStatus -RunDirectory $runDirectory -StatusPath $statusPath -SelectedFeatureFiles $applicationFeatureFiles -FilterTags $VanessaFilterTags
    $tagFilterEvidence = $null
    try {
        $scenarioCountEvidence = Assert-VanessaScenarioCountJunitEvidence `
            -RunDirectory $runDirectory `
            -ExpectedScenarioCount $expectedScenarioCount `
            -FilterTags $VanessaFilterTags
        if (@(ConvertTo-VanessaTagFilterList -Value $VanessaFilterTags).Count -gt 0) {
            $tagFilterEvidence = $scenarioCountEvidence
        }
    } catch {
        $verification = Merge-VanessaScenarioCountDiagnostic `
            -Verification $verification `
            -ScenarioCountReason $_.Exception.Message
    }
    try {
        $cleanupStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        Stop-OwnVanessaTestProcessesAndAssert -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath
        Clear-Agent1cVanessaRunEvidence
        $cleanupStopwatch.Stop(); $cleanupDurationMs = $cleanupStopwatch.ElapsedMilliseconds
    } catch {
        if ($cleanupStopwatch.IsRunning) { $cleanupStopwatch.Stop() }
        $cleanupDurationMs = $cleanupStopwatch.ElapsedMilliseconds
        $verification = [pscustomobject]@{
            status = "failed"
            reason = "$($verification.reason) Vanessa process cleanup: $($_.Exception.Message)"
        }
    }
    try {
        $eventLogStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $eventLogVerification = if ($script:ItlSkipEventLogForVerification -or $auxiliaryVerification) {
            [pscustomobject]@{ status = "skipped"; reason = $skipEventLogReason; reader = ""; baselinePath = ""; reportPath = ""; newErrorCount = 0; legacyErrorCount = 0; checkedUntil = $runFinishedAt; scannedBytes = 0; scanMode = "skipped" }
        } else {
            Test-DevBranchEventLogAfterVanessa -State $state -RunStartedAt $runStartedAt -RunFinishedAt $runFinishedAt -RunDirectory $runDirectory -CursorPath $runEventLogCursorPath -BoundaryStartedAt $EventLogBoundaryAt -CursorScope $EventLogCursorScope
        }
        $eventLogStopwatch.Stop(); $eventLogDurationMs = $eventLogStopwatch.ElapsedMilliseconds
    } catch {
        if ($eventLogStopwatch.IsRunning) { $eventLogStopwatch.Stop() }
        $eventLogDurationMs = $eventLogStopwatch.ElapsedMilliseconds
        $eventLogVerification = [pscustomobject]@{
            status = "failed"
            reason = "1C event log check failed: $($_.Exception.Message)"
            reader = ""
            baselinePath = Get-StateValue -State $state -Name "eventLogBaselinePath" -Default ""
            reportPath = ""
            newErrorCount = 0
            legacyErrorCount = 0
            checkedUntil = $runFinishedAt
            scannedBytes = 0
            scanMode = "failed"
        }
    }
    if ($EventLogCursorScope -eq "lifecycle-pending" -and $eventLogVerification.status -ne "skipped" -and $eventLogVerification.scanMode -ne "failed") {
        $debtResult = Resolve-DevBranchEventLogDebt -State $state -Verification $eventLogVerification -Fingerprint $currentFingerprint -Trigger $(if ($VerificationTrigger) { $VerificationTrigger } else { "command" })
        $eventLogVerification = $debtResult.verification
        $eventLogDebtUpdates = $debtResult.updates
        $eventLogBoundaryUpdates = Complete-DevBranchEventLogObservation -State $state -Status $eventLogVerification.status -Fingerprint $currentFingerprint -ReportPath $eventLogVerification.reportPath
    }
    $eventLogConfirmsPrimaryFailure = Test-VanessaEventLogConfirmsPrimaryFailure `
        -Verification $verification `
        -EventLogVerification $eventLogVerification
    $postProcessStopwatch.Stop()
    if ($eventLogPreviewRequested) {
        # Outside the post-process timing: the preview is diagnostic output
        # with its own measured duration and never alters this verification.
        Write-VanessaRunEventLogPreview -State $state -RunDirectory $runDirectory -CursorPath $eventLogPreviewCursorPath -RunStartedAt $runStartedAt -RunFinishedAt $runFinishedAt
    }
    $scenariosPassed = [string]$verification.status -eq "passed"
    if ($eventLogVerification.status -eq "failed") {
        $verification.status = "failed"
        $verification.reason = "$($verification.reason) Event log: $($eventLogVerification.reason)"
    } elseif ($eventLogVerification.status -eq "passed" -and $verification.status -eq "passed") {
        $verification.reason = "$($verification.reason) Event log: $($eventLogVerification.reason)"
    }
    if ($diagnosticInputManifest -and -not (Test-VerificationDiagnosticInputsCurrent -ManifestPath $diagnosticInputManifest -State $runtimeState)) {
        $scenariosPassed = $false
        $verification.status = 'failed'
        $verification.reason = 'ITL_VANESSA_DIAGNOSTIC_INPUT_CHANGED: preserve this run and repeat the original diagnostic against stable feature files.'
    }
    $updates = @{
        lastVanessaTestAt = (Get-Date).ToString("o")
        lastVanessaStartedAt = $runStartedAt.ToString("o")
        lastVanessaFinishedAt = $runFinishedAt.ToString("o")
        lastVanessaFeaturePath = $featuresPath
        lastVanessaReportPath = $runDirectory
        lastVanessaParamsPath = $paramsPath
        lastVanessaStatusPath = $statusPath
        lastVanessaLogPath = $logPath
        lastVanessaTestPort = $testPort
        lastVanessaTestPorts = @($testPorts)
        lastVanessaTestClientManifestPath = $testClientTopology.path
        lastVanessaTestClientProfileCount = @($testClientTopology.profiles).Count
        lastVanessaTestClientDeclaredCeiling = $testClientTopology.declaredTestClientCeiling
        lastVanessaTestClientRequiredSlots = $testClientTopology.requiredTestClientSlots
        lastVanessaTagFilterExpectedScenarioCount = $(if (@(ConvertTo-VanessaTagFilterList -Value $VanessaFilterTags).Count -gt 0) { $expectedScenarioCount } else { 0 })
        lastVanessaTagFilterActualScenarioCount = $(if ($null -ne $tagFilterEvidence) { $tagFilterEvidence.junitScenarioCount } else { 0 })
        lastVanessaTestPid = $script:LastProcessId
        lastVanessaTimedOut = $script:LastProcessTimedOut
        lastVanessaTimeoutSeconds = $timeoutSeconds
        lastVanessaEventLogReader = $eventLogVerification.reader
        lastVanessaEventLogBaselinePath = $eventLogVerification.baselinePath
        lastVanessaEventLogNewErrorsPath = $eventLogVerification.reportPath
        lastVanessaEventLogNewErrorCount = $eventLogVerification.newErrorCount
        lastVanessaEventLogLegacyErrorCount = $eventLogVerification.legacyErrorCount
        lastVanessaEventLogCheckedUntil = $eventLogVerification.checkedUntil.ToString("o")
        lastVanessaEventLogScannedBytes = $eventLogVerification.scannedBytes
        lastVanessaEventLogScanMode = $eventLogVerification.scanMode
        lastVanessaEventLogCursorScope = [string](Get-StateValue -State $eventLogVerification -Name "cursorScope" -Default $EventLogCursorScope)
        lastVanessaEventLogCursorSourceKey = [string](Get-StateValue -State $eventLogVerification -Name "cursorSourceKey" -Default "")
        lastVanessaEventLogCursorCapturedAt = [string](Get-StateValue -State $eventLogVerification -Name "cursorCapturedAt" -Default $EventLogBoundaryAt)
        lastVanessaRunnerDurationMs = [int64]$runnerStopwatch.ElapsedMilliseconds
        lastVanessaCleanupDurationMs = $cleanupDurationMs
        lastVanessaEventLogDurationMs = $eventLogDurationMs
        lastVanessaPostProcessDurationMs = [int64]$postProcessStopwatch.ElapsedMilliseconds
        lastVanessaUiControl = $(if ($null -ne $windowGroup) { Get-ItlWindowHelperLeaseSummary -Group $windowGroup } else { $null })
    }
    foreach ($key in $eventLogDebtUpdates.Keys) { $updates[$key] = $eventLogDebtUpdates[$key] }
    foreach ($key in $eventLogBoundaryUpdates.Keys) { $updates[$key] = $eventLogBoundaryUpdates[$key] }
    if ($null -ne $selectionPlan) {
        $updates["lastVerificationSelectionMode"] = [string]$selectionPlan.mode
        $updates["lastVerificationSelectedSuites"] = @($selectionPlan.selectedSuiteIds)
        $updates["lastVerificationSelectionReason"] = [string]$selectionPlan.reason
    }
    if (-not $script:ActiveAuxiliaryVanessaContext -and -not (Test-ItlDiagnosticVerificationScope)) {
        if ($null -ne $selectionPlan) {
            Complete-VerificationSelectionProof -Plan $selectionPlan -State $state -RunDirectory $runDirectory -Status $verification.status
        }
        if ($eventLogVerification.status -ne 'skipped') {
            Add-VerificationComponentEvidenceUpdates -Updates $updates -State $state -Component 'event-log' -Status $eventLogVerification.status -EventLogObservation $eventLogVerification -RunDirectory $runDirectory
        }
    }
    if (-not $IndependentContinuation) {
        Add-VanessaVerificationEvidenceUpdates -Updates $updates -State $state -Status $verification.status -Reason $verification.reason -Commit $currentCommit -Fingerprint $currentFingerprint -ReportPath $runDirectory -LogPath $logPath -RecordFullVerificationEvidence:$RecordFullVerificationEvidence
    }
    Update-ActiveVanessaVerificationState -State $state -Updates $updates
    $script:ActiveVerificationSelectionPlan = $null

    Write-Host "Vanessa tests finished."
    Write-Host "Verification status: $($verification.status)"
    Write-Host "Verification reason: $($verification.reason)"
    Write-Host "Report directory: $runDirectory"
    Write-Host "Status file: $statusPath"
    Write-Host "1C log: $logPath"
    Write-Host "Event log verification: $($eventLogVerification.reason)"
    if ($eventLogVerification.reportPath) {
        Write-Host "Event log new errors: $($eventLogVerification.reportPath)"
    }
    if ($null -ne $updates['lastVanessaUiControl']) {
        Write-Host (Format-ItlWindowHelperLeaseSummary -Summary $updates['lastVanessaUiControl'])
    }
    if ($verification.status -ne "passed") {
        Write-ItlWindowHelperFailureDiagnostics -Group $windowGroup
        Set-RunStage -Stage "vanessa.failed" -Detail $verification.reason
        $failureRoute = Get-VanessaVerificationFailureRoute `
            -Verification $verification `
            -EventLogVerification $eventLogVerification `
            -EventLogConfirmsPrimaryFailure:$eventLogConfirmsPrimaryFailure `
            -ScenariosPassed:$scenariosPassed
        # A locked Windows session cannot activate 1C windows: a UI step failing
        # meanwhile says nothing about the product (PM5 itldev/branch4, 2026-11-17).
        if ($failureRoute.category -eq 'product-assertion') {
            $sessionLock = Find-VanessaFailureSessionLock `
                -FailedWindows @(Get-VanessaFailedTestcaseWindows -JUnitPath (Join-Path $runDirectory 'junit.xml')) `
                -LockIntervals @(Get-ItlWindowHelperDesktopLockIntervals -Group $windowGroup)
            if ($null -ne $sessionLock) {
                Write-Host "[WARN] ITL_UI_SESSION_LOCKED: the Windows session was locked from $(([datetime]$sessionLock.fromUtc).ToString('o')) to $(([datetime]$sessionLock.toUtc).ToString('o')) while a failed UI scenario ran; a locked session cannot activate 1C windows, so the product was not judged. Keep the session unlocked and repeat the original command."
                $failureRoute = [pscustomobject]@{ category = 'runner'; requiredAction = 'unlock-windows-session-and-repeat-original-command' }
            }
        }
        Set-RunFailureContext -Category $failureRoute.category -RequiredAction $failureRoute.requiredAction
        if ($verification.status -eq "unknown") {
            Write-OneCVanessaProcessDiagnostics -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath -Context "Vanessa verify produced no reliable JUnit/status; active 1C process diagnostics"
            Stop-OwnHungVanessaTestClients -State $runtimeState -TestPorts $testPorts -RunParamsPath $paramsPath
        }
        throw (New-VanessaScenarioFailure $verification $failureRoute $eventLogVerification $selectionPlan $runDirectory)
    }
    Set-RunStage -Stage "vanessa.complete" -Detail "Vanessa Automation verification passed."
    } finally { if ($itlSampleClock) { Add-ItlCheckSample -Name 'Run-DevBranchTests' -Timer $itlSampleClock } }
}

function ConvertTo-IntOrDefault {
    param(
        [AllowNull()][object]$Value,
        [int]$Default = 0
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return $Default
    }

    $parsed = 0
    if ([int]::TryParse(([string]$Value).Trim(), [ref]$parsed)) {
        return $parsed
    }

    return $Default
}

function Get-VanessaTestPortRange {
    $range = [string](Get-EnvValue -Name "VANESSA_TEST_PORT_RANGE" -Default "")
    if ($range -match '^\s*(\d+)\s*(?:\.\.|-|:)\s*(\d+)\s*$') {
        $start = [int]$matches[1]
        $end = [int]$matches[2]
    } else {
        $start = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_PORT_START" -Default 48051) -Default 48051
        $end = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_PORT_END" -Default 48150) -Default 48150
    }

    if ($start -lt 1 -or $end -gt 65535 -or $start -gt $end) {
        throw "Invalid Vanessa TestClient port range: $start..$end"
    }

    return [pscustomobject]@{
        start = $start
        end = $end
    }
}



function Test-CommandLineContainsPort {
    param(
        [AllowNull()][string]$CommandLine,
        [int]$Port
    )

    if ($Port -le 0 -or [string]::IsNullOrWhiteSpace($CommandLine)) {
        return $false
    }

    return (Get-OneCCommandLineTestPort -CommandLine $CommandLine) -eq $Port
}

function Get-OneCCommandLineMcpPort {
    param([AllowNull()][string]$CommandLine)

    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        return 0
    }

    $matches = [regex]::Matches(
        [string]$CommandLine,
        '(?i)(?:^|[;\s])mcpPort\s*=\s*(?<port>\d+)(?=;|\s|"|$)'
    )
    if ($matches.Count -ne 1) {
        return 0
    }
    $match = $matches[0]
    return (ConvertTo-IntOrDefault -Value $match.Groups["port"].Value -Default 0)
}

function Test-CommandLineContainsMcpPort {
    param(
        [AllowNull()][string]$CommandLine,
        [int]$Port
    )

    if ($Port -le 0) {
        return $false
    }
    return (Get-OneCCommandLineMcpPort -CommandLine $CommandLine) -eq $Port
}


function Test-OneCVanessaTestProcess {
    param([object]$ProcessInfo)

    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    if ([string]::IsNullOrWhiteSpace($commandLine)) {
        return $false
    }

    if ($commandLine -match '(?i)runMcp\s*;\s*mcpPort=') { return $false }
    return ($commandLine -match "(?i)(/TESTMANAGER|/TESTCLIENT|StartFeaturePlayer|VAParams=)")
}

function Test-OneCProcessBelongsToState {
    param(
        [object]$ProcessInfo,
        [object]$State,
        [int]$TestPort = 0,
        [switch]$RequireTestPort
    )

    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    if ([string]::IsNullOrWhiteSpace($commandLine)) {
        return $false
    }

    $targetInfoBasePath = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
    $serviceInfoBasePath = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default $targetInfoBasePath)
    $infoBasePath = $(if ($commandLine -match '(?i)(?:^|\s)/TESTMANAGER(?=\s|$)') { $serviceInfoBasePath } else { $targetInfoBasePath })
    if (-not (Test-OneCCommandLineInfoBasePath -CommandLine $commandLine -InfoBasePath $infoBasePath)) {
        return $false
    }

    if ($RequireTestPort) {
        if ($TestPort -le 0 -or -not (Test-CommandLineContainsPort -CommandLine $commandLine -Port $TestPort)) {
            return $false
        }
    }

    return $true
}

function Test-OneCVanessaTestProcessBelongsToRun {
    param(
        [object]$ProcessInfo,
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @(),
        [string]$RunParamsPath
    )

    if ([string]::IsNullOrWhiteSpace($RunParamsPath) -or -not (Test-OneCVanessaTestProcess -ProcessInfo $ProcessInfo)) {
        return $false
    }
    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    if (-not (Test-OneCProcessBelongsToState -ProcessInfo $ProcessInfo -State $State)) {
        return $false
    }
    if ($commandLine -match '(?i)(?:^|\s)/TESTCLIENT(?=\s|$)') {
        $effectivePorts = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
        if ($effectivePorts.Count -eq 0) {
            return $false
        }
        $processPort = Get-OneCCommandLineTestPort -CommandLine $commandLine
        return ($processPort -gt 0 -and $effectivePorts -contains $processPort -and
            (Test-OneCCommandLineOutputBelongsToRun -CommandLine $commandLine -RunParamsPath $RunParamsPath))
    }
    if ($commandLine -match '(?i)(?:^|\s)/TESTMANAGER(?=\s|$)') {
        return (Test-CommandLineContainsVaParamsPath -CommandLine $commandLine -ParamsPath $RunParamsPath)
    }
    return $false
}

function Test-OneCVanessaTestProcessBelongsToState {
    param(
        [object]$ProcessInfo,
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @()
    )

    if (-not (Test-OneCVanessaTestProcess -ProcessInfo $ProcessInfo)) {
        return $false
    }

    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    if ($commandLine -match '(?i)(?:^|\s)/TESTCLIENT(?=\s|$)') {
        $effectivePorts = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
        if ($effectivePorts.Count -eq 0) {
            $effectivePorts = @(
                @(
                    @(Get-StateValue -State $State -Name "vanessaTestPorts" -Default @())
                    (Get-StateValue -State $State -Name "vanessaTestPort" -Default 0)
                ) | ForEach-Object { ConvertTo-IntOrDefault -Value $_ -Default 0 } | Where-Object { $_ -gt 0 } | Select-Object -Unique
            )
        }
        if ($effectivePorts.Count -eq 0 -or -not (Test-OneCProcessBelongsToState -ProcessInfo $ProcessInfo -State $State)) {
            return $false
        }
        $processPort = Get-OneCCommandLineTestPort -CommandLine $commandLine
        return ($processPort -gt 0 -and $effectivePorts -contains $processPort)
    }

    return (Test-OneCProcessBelongsToState -ProcessInfo $ProcessInfo -State $State)
}

function Test-VanessaStateIdentityMatch {
    param(
        [object]$First,
        [object]$Second
    )

    foreach ($propertyName in @("stateProjectRoot", "worktreePath", "devBranchInfoBasePath")) {
        $firstPath = [string](Get-StateValue -State $First -Name $propertyName -Default "")
        $secondPath = [string](Get-StateValue -State $Second -Name $propertyName -Default "")
        if ([string]::IsNullOrWhiteSpace($firstPath) -or [string]::IsNullOrWhiteSpace($secondPath)) {
            return $false
        }
        try {
            if (-not [string]::Equals(
                (Resolve-Agent1cFullPath -Path $firstPath),
                (Resolve-Agent1cFullPath -Path $secondPath),
                [System.StringComparison]::OrdinalIgnoreCase
            )) {
                return $false
            }
        } catch {
            return $false
        }
    }
    return $true
}

function Format-OneCProcessInfo {
    param([object]$ProcessInfo)

    $pidValue = Get-StateValue -State $ProcessInfo -Name "processId" -Default ""
    $name = Get-StateValue -State $ProcessInfo -Name "name" -Default ""
    $workingSetMb = Get-StateValue -State $ProcessInfo -Name "workingSetMb" -Default ""
    $commandLine = Get-StateValue -State $ProcessInfo -Name "commandLine" -Default ""
    $commandLine = [regex]::Replace(
        [string]$commandLine,
        '(?i)(/(?:P|ConfigurationRepositoryP)\s+)(?:"(?:[^"]|"")*"|\S+)',
        '$1<hidden>'
    )
    return "PID=$pidValue NAME=$name WS=${workingSetMb}MB CMD=$commandLine"
}

function Get-ForeignVanessaTestProcesses {
    param(
        [object]$State,
        [int]$TestPort = 0,
        [switch]$RequireInspection
    )

    return @(Get-OneCProcessInfo -RequireSuccess:$RequireInspection | Where-Object {
        (Test-OneCVanessaTestProcess -ProcessInfo $_) -and
        -not (Test-OneCVanessaTestProcessBelongsToState -ProcessInfo $_ -State $State -TestPort $TestPort)
    })
}

function Test-VanessaTestPortOwnedByState {
    param(
        [object]$State,
        [int]$Port,
        [int]$ExcludeProcessId = 0
    )

    if ($Port -le 0) {
        return $false
    }

    foreach ($processInfo in Get-OneCProcessInfo -RequireSuccess) {
        if ($ExcludeProcessId -gt 0 -and
            (ConvertTo-IntOrDefault -Value (Get-StateValue -State $processInfo -Name "processId" -Default 0) -Default 0) -eq $ExcludeProcessId) {
            continue
        }
        if ((Test-OneCProcessBelongsToState -ProcessInfo $processInfo -State $State -TestPort $Port -RequireTestPort)) {
            return $true
        }
    }

    return $false
}

function Test-VanessaTestPortUsedByForeignProcess {
    param(
        [object]$State,
        [int]$Port,
        [int]$ExcludeProcessId = 0
    )

    if ($Port -le 0) {
        return $false
    }

    foreach ($processInfo in Get-OneCProcessInfo -RequireSuccess) {
        if ($ExcludeProcessId -gt 0 -and
            (ConvertTo-IntOrDefault -Value (Get-StateValue -State $processInfo -Name "processId" -Default 0) -Default 0) -eq $ExcludeProcessId) {
            continue
        }
        if ((Test-OneCVanessaTestProcess -ProcessInfo $processInfo) -and
            (Test-CommandLineContainsPort -CommandLine $processInfo.commandLine -Port $Port) -and
            -not (Test-OneCProcessBelongsToState -ProcessInfo $processInfo -State $State -TestPort $Port -RequireTestPort)) {
            return $true
        }
    }

    return $false
}

function Get-VanessaTestReservedPorts {
    param([object]$CurrentState)

    $ports = @{}
    foreach ($file in Get-DevBranchStateFiles) {
        try {
            $state = Read-DevBranchStateFile -Path $file.FullName
            if (Test-VanessaStateIdentityMatch -First $state -Second $CurrentState) {
                continue
            }
            if (Get-StateValue -State $state -Name "closedAt" -Default "") {
                continue
            }

            $statePorts = @(
                @(Get-StateValue -State $state -Name "vanessaTestPorts" -Default @())
                (Get-StateValue -State $state -Name "vanessaTestPort" -Default 0)
            ) | ForEach-Object { ConvertTo-IntOrDefault -Value $_ -Default 0 } | Where-Object { $_ -gt 0 } | Select-Object -Unique
            foreach ($port in $statePorts) {
                $ports[[int]$port] = $true
            }
        } catch {
        }
    }

    return $ports
}

function Resolve-VanessaTestPorts {
    param(
        [object]$State,
        [int]$Count = 1,
        [string]$LeaseToken = ""
    )

    if ($Count -lt 1) { throw "Vanessa TestClient port count must be positive." }
    if ([string]::IsNullOrWhiteSpace($LeaseToken)) {
        $LeaseToken = [string](Get-StateValue -State $State -Name "vanessaTestPortLeaseToken" -Default "")
    }
    if ([string]::IsNullOrWhiteSpace($LeaseToken)) {
        $LeaseToken = New-ItlManagedPortLeaseToken
    }
    $reserved = Get-VanessaTestReservedPorts -CurrentState $State
    $savedPort = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaTestPort" -Default 0)
    $range = Get-VanessaTestPortRange
    if (($range.end - $range.start + 1) -lt $Count) {
        throw "ITL_VANESSA_TESTCLIENT_PORT_RANGE_INSUFFICIENT: range=$($range.start)..$($range.end) required=$Count."
    }
    $ports = New-Object System.Collections.Generic.List[int]

    for ($index = 0; $index -lt $Count; $index++) {
        $suffix = $(if ($index -eq 0) { "" } else { "profile-$index" })
        $key = Get-ItlBranchManagedPortKey -Family "vanessa-testclient" -State $State -Suffix $suffix
        $preferred = if ($index -eq 0) { $savedPort } else { [int]$ports[0] + $index }
        if ($preferred -gt $range.end) { $preferred = 0 }
        $explicit = $(if ($index -eq 0) { $VanessaTestPort } else { 0 })
        $allocated = 0

        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $lease = Resolve-ItlManagedPortLease `
                -Family "vanessa-testclient" `
                -Key $key `
                -Start $range.start `
                -End $range.end `
                -PreferredPort $preferred `
                -ExplicitPort $explicit `
                -ReservedPorts $reserved `
                -State $State `
                -Subject "Vanessa TestClient port" `
                -LeaseToken $LeaseToken
            $allocated = [int]$lease.port

            if (-not (Test-VanessaTestPortUsedByForeignProcess -State $State -Port $allocated)) {
                break
            }

            Release-ItlManagedPortAllocation -Family "vanessa-testclient" -Key $key -LeaseToken $LeaseToken
            if ($explicit -gt 0) {
                throw "Requested Vanessa TestClient port $explicit is already used by another branch 1C test process."
            }
            $reserved[$allocated] = $true
            $allocated = 0
        }
        if ($allocated -le 0) {
            throw "No free Vanessa TestClient port found in range $($range.start)..$($range.end). Stop another branch Vanessa run or override VANESSA_TEST_PORT_RANGE."
        }
        $ports.Add($allocated)
        $reserved[$allocated] = $true
    }

    return @($ports.ToArray())
}

function Resolve-VanessaTestPort {
    param([object]$State)

    $leaseToken = [string](Get-StateValue -State $State -Name "vanessaTestPortLeaseToken" -Default "")
    $ports = @(Resolve-VanessaTestPorts -State $State -Count 1 -LeaseToken $leaseToken)
    return [int]$ports[0]
}

function Save-VanessaTestSettingsToDotEnv {
    param([int]$Port)

    Set-DotEnvValues -Values @{
        VANESSA_TEST_PORT = $(if ($Port -gt 0) { [string]$Port } else { "" })
    }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
}

function Get-VanessaTestForeignWaitMode {
    $mode = [string](Get-EnvValue -Name "VANESSA_TEST_FOREIGN_WAIT_MODE" -Default "warn")
    $mode = $mode.Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($mode)) {
        return "warn"
    }

    if ($mode -ne "warn" -and $mode -ne "wait") {
        throw "Invalid VANESSA_TEST_FOREIGN_WAIT_MODE '$mode'. Use 'warn' or 'wait'."
    }

    return $mode
}

function Write-ForeignVanessaTestProcessWarning {
    param(
        [object]$State,
        [int]$TestPort
    )

    $foreign = @(Get-ForeignVanessaTestProcesses -State $State -TestPort $TestPort)
    if ($foreign.Count -eq 0) {
        return
    }

    Write-Host "[WARN] Foreign Vanessa 1C test process(es) are active. Continuing because verify uses branch-local ports and infobases."
    Write-Host "[WARN] These processes will not be stopped by this helper unless they belong to the current branch."
    foreach ($processInfo in $foreign) {
        Write-Host "  $(Format-OneCProcessInfo -ProcessInfo $processInfo)"
    }
}

function Invoke-ForeignVanessaTestProcessPolicy {
    param(
        [object]$State,
        [int]$TestPort
    )

    $waitMode = Get-VanessaTestForeignWaitMode
    if ($waitMode -eq "wait") {
        Wait-ForeignVanessaTestQuiet -State $State -TestPort $TestPort
        return
    }

    Write-ForeignVanessaTestProcessWarning -State $State -TestPort $TestPort
}

function Wait-ForeignVanessaTestQuiet {
    param(
        [object]$State,
        [int]$TestPort
    )

    $quietSeconds = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_FOREIGN_QUIET_SECONDS" -Default 60) -Default 60
    $timeoutSeconds = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_FOREIGN_WAIT_TIMEOUT_SECONDS" -Default 600) -Default 600
    if ($quietSeconds -le 0 -or $timeoutSeconds -le 0) {
        return
    }

    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    $quietSince = $null
    $sawForeign = $false
    while ((Get-Date) -lt $deadline) {
        $foreign = @(Get-ForeignVanessaTestProcesses -State $State -TestPort $TestPort -RequireInspection)
        if ($foreign.Count -gt 0) {
            $sawForeign = $true
            $quietSince = $null
            Write-Host "Waiting for foreign Vanessa 1C process(es) to finish before verify:"
            foreach ($processInfo in $foreign) {
                Write-Host "  $(Format-OneCProcessInfo -ProcessInfo $processInfo)"
            }
            Start-Sleep -Seconds ([Math]::Min(15, [Math]::Max(1, $quietSeconds)))
            continue
        }

        if (-not $sawForeign) {
            return
        }

        if ($null -eq $quietSince) {
            $quietSince = Get-Date
        } elseif (((Get-Date) - $quietSince).TotalSeconds -ge $quietSeconds) {
            Write-Host "Foreign Vanessa 1C processes stayed quiet for $quietSeconds seconds."
            return
        }

        Start-Sleep -Seconds ([Math]::Min(15, [Math]::Max(1, $quietSeconds)))
    }

    $remaining = @(Get-ForeignVanessaTestProcesses -State $State -TestPort $TestPort -RequireInspection)
    $details = ($remaining | ForEach-Object { Format-OneCProcessInfo -ProcessInfo $_ }) -join [Environment]::NewLine
    throw "Foreign Vanessa 1C processes did not stay quiet within $timeoutSeconds seconds. Active processes:$([Environment]::NewLine)$details"
}

function Stop-OwnHungVanessaTestClients {
    param(
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @(),
        [Parameter(Mandatory = $true)][string]$RunParamsPath
    )

    $ownClients = @(Get-OneCProcessInfo -RequireSuccess | Where-Object {
        Test-OneCVanessaTestProcessBelongsToRun -ProcessInfo $_ -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath
    })

    foreach ($processInfo in $ownClients) {
        Write-Host "Stopping own hung Vanessa TESTMANAGER/TESTCLIENT process: $(Format-OneCProcessInfo -ProcessInfo $processInfo)"
        Stop-Process -Id $processInfo.processId -Force -ErrorAction SilentlyContinue
    }
}

function Write-OneCVanessaProcessDiagnostics {
    param(
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @(),
        [string]$RunParamsPath = "",
        [string]$Context = "Vanessa process diagnostics"
    )

    Write-Host "${Context}:"
    $processes = @(Get-OneCProcessInfo | Where-Object { Test-OneCVanessaTestProcess -ProcessInfo $_ })
    if ($processes.Count -eq 0) {
        Write-Host "  No active 1C TESTMANAGER/TESTCLIENT/StartFeaturePlayer processes found."
        return
    }

    foreach ($processInfo in $processes) {
        $scope = if ($RunParamsPath -and (Test-OneCVanessaTestProcessBelongsToRun -ProcessInfo $processInfo -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath)) {
            "current-run"
        } elseif (Test-OneCVanessaTestProcessBelongsToState -ProcessInfo $processInfo -State $State) {
            "own-branch"
        } else {
            "foreign"
        }
        Write-Host "  [$scope] $(Format-OneCProcessInfo -ProcessInfo $processInfo)"
    }
}

function Write-VanessaTestStatusLines {
    param(
        [object]$State,
        [string]$Indent = ""
    )

    $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaTestPort" -Default 0)
    $lastAt = Get-StateValue -State $State -Name "lastVanessaTestAt" -Default ""
    $baselinePath = Get-StateValue -State $State -Name "eventLogBaselinePath" -Default ""
    if ($port -le 0 -and -not $lastAt -and -not $baselinePath) {
        return
    }

    if ($port -gt 0) {
        Write-Host "${Indent}Vanessa TestClient port: $port"
    }
    if ($lastAt) {
        Write-Host "${Indent}Last Vanessa verify run: $lastAt"
    }
    $reportPath = Get-StateValue -State $State -Name "lastVanessaReportPath" -Default ""
    if ($reportPath) {
        Write-Host "${Indent}Last Vanessa report: $reportPath"
    }
    $logPath = Get-StateValue -State $State -Name "lastVanessaLogPath" -Default ""
    if ($logPath) {
        Write-Host "${Indent}Last Vanessa 1C log: $logPath"
    }
    if ($baselinePath) {
        Write-Host "${Indent}Event log baseline: $baselinePath"
        Write-Host "${Indent}Event log baseline reader/cache: $(Get-StateValue -State $State -Name 'eventLogBaselineReader' -Default '<unknown>') / $(Get-StateValue -State $State -Name 'eventLogBaselineCacheStatus' -Default '<unknown>')"
        Write-Host "${Indent}Event log baseline errors/signatures: $(Get-StateValue -State $State -Name 'eventLogBaselineErrorCount' -Default 0) / $(Get-StateValue -State $State -Name 'eventLogBaselineSignatureCount' -Default 0)"
        Write-Host "${Indent}Event log baseline duration: $(Get-StateValue -State $State -Name 'eventLogBaselineDurationMs' -Default 0) ms"
    }
    $newErrorCount = Get-StateValue -State $State -Name "lastVanessaEventLogNewErrorCount" -Default ""
    if ($newErrorCount -ne "") {
        Write-Host "${Indent}Last event log new errors: $newErrorCount"
    }
    $eventLogReport = Get-StateValue -State $State -Name "lastVanessaEventLogNewErrorsPath" -Default ""
    if ($eventLogReport) {
        Write-Host "${Indent}Last event log new-error report: $eventLogReport"
    }
    $pendingCursor = Get-StateValue -State $State -Name "eventLogPendingCursorPath" -Default ""
    if ($pendingCursor) {
        Write-Host "${Indent}Event log pending cursor: $pendingCursor"
        Write-Host "${Indent}Event log pending boundary/reason: $(Get-StateValue -State $State -Name 'eventLogPendingCursorCreatedAt' -Default '<unknown>') / $(Get-StateValue -State $State -Name 'eventLogPendingCursorReason' -Default '<unknown>')"
    }
    $acknowledgedCount = (Get-DevBranchEventLogAcknowledgements -State $State).Count
    if ($acknowledgedCount -gt 0) {
        Write-Host "${Indent}Event log acknowledged intentional error signatures: $acknowledgedCount"
    }
    if ([string](Get-StateValue -State $State -Name "eventLogDebtStatus" -Default "") -eq "failed") {
        Write-Host "${Indent}Event log debt: failed; fingerprint=$(Get-StateValue -State $State -Name 'eventLogDebtFingerprint' -Default '<unknown>'); evidence=$(Get-StateValue -State $State -Name 'eventLogDebtReportPath' -Default '<none>')"
    }
    $postProcessMs = Get-StateValue -State $State -Name "lastVanessaPostProcessDurationMs" -Default ""
    if ($postProcessMs -ne "") {
        Write-Host "${Indent}Last Vanessa runner/cleanup/event-log/post-process ms: $(Get-StateValue -State $State -Name 'lastVanessaRunnerDurationMs' -Default 0) / $(Get-StateValue -State $State -Name 'lastVanessaCleanupDurationMs' -Default 0) / $(Get-StateValue -State $State -Name 'lastVanessaEventLogDurationMs' -Default 0) / $postProcessMs"
        Write-Host "${Indent}Last event log scan mode/bytes: $(Get-StateValue -State $State -Name 'lastVanessaEventLogScanMode' -Default '<unknown>') / $(Get-StateValue -State $State -Name 'lastVanessaEventLogScannedBytes' -Default 0)"
        Write-Host "${Indent}Last event log cursor scope/source: $(Get-StateValue -State $State -Name 'lastVanessaEventLogCursorScope' -Default '<unknown>') / $(Get-StateValue -State $State -Name 'lastVanessaEventLogCursorSourceKey' -Default '<unknown>')"
    }
}

function Get-VanessaMcpInstallRoot {
    $value = Get-EnvValue -Name "VANESSA_MCP_INSTALL_ROOT" -Default ".agent-1c/tools/vanessa-mcp"
    return (Resolve-ProjectPath ([string]$value))
}

function Get-VanessaMcpPortRange {
    $range = [string](Get-EnvValue -Name "VANESSA_MCP_PORT_RANGE" -Default "")
    if ($range -match '^\s*(\d+)\s*(?:\.\.|-|:)\s*(\d+)\s*$') {
        $start = [int]$matches[1]
        $end = [int]$matches[2]
    } else {
        $start = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_MCP_PORT_START" -Default 9874) -Default 9874
        $end = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_MCP_PORT_END" -Default 9973) -Default 9973
    }

    if ($start -lt 1 -or $end -gt 65535 -or $start -gt $end) {
        throw "Invalid Vanessa UI MCP port range: $start..$end"
    }

    return [pscustomobject]@{
        start = $start
        end = $end
    }
}

function Get-VanessaMcpUrl {
    param([int]$Port)
    return "http://127.0.0.1:$Port/mcp"
}

function Test-TcpPortAvailable {
    param([int]$Port)

    $listener = $null
    try {
        $address = [System.Net.IPAddress]::Parse("127.0.0.1")
        $listener = New-Object System.Net.Sockets.TcpListener($address, $Port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $listener) {
            $listener.Stop()
        }
    }
}

function Test-TcpPortOpen {
    param(
        [int]$Port,
        [int]$TimeoutMilliseconds = 300
    )

    $client = $null
    $async = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMilliseconds, $false)) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $async) {
            $async.AsyncWaitHandle.Close()
        }
        if ($null -ne $client) {
            $client.Close()
        }
    }
}

function Get-ProcessByIdOrNull {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return $null
    }

    try {
        return Get-Process -Id $ProcessId -ErrorAction Stop
    } catch {
        return $null
    }
}

function Get-VanessaMcpRuntimeInfo {
    param([object]$State)

    $pidValue = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaMcpPid" -Default 0)
    $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaMcpPort" -Default 0)
    $savedStatus = [string](Get-StateValue -State $State -Name "vanessaMcpStatus" -Default "")
    $process = Get-ProcessByIdOrNull -ProcessId $pidValue
    $portOpen = $false
    if ($port -gt 0) {
        $portOpen = Test-TcpPortOpen -Port $port
    }

    $status = "stopped"
    if ($null -ne $process -and $portOpen) {
        $status = "running"
    } elseif ($null -ne $process) {
        $status = "process-running-port-closed"
    } elseif ($portOpen) {
        $status = "port-open-unknown-process"
    } elseif (@("failed", "skipped", "disabled") -contains $savedStatus) {
        $status = $savedStatus
    }

    return [pscustomobject]@{
        status = $status
        processAlive = ($null -ne $process)
        pid = $pidValue
        port = $port
        url = $(if ($port -gt 0) { Get-VanessaMcpUrl -Port $port } else { "" })
        portOpen = $portOpen
    }
}

function Test-VanessaMcpProcessBelongsToState {
    param(
        [object]$ProcessInfo,
        [object]$State
    )

    $expectedPid = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaMcpPid" -Default 0) -Default 0
    $expectedPort = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaMcpPort" -Default 0) -Default 0
    $expectedStartText = [string](Get-StateValue -State $State -Name "vanessaMcpProcessStartTime" -Default "")
    $expectedExecutable = [string](Get-StateValue -State $State -Name "vanessaMcpExecutablePath" -Default "")
    $expectedCommand = [string](Get-StateValue -State $State -Name "vanessaMcpCommandLineIdentity" -Default "")
    $expectedInfoBase = [string](Get-StateValue -State $State -Name "vanessaMcpInfoBasePath" -Default "")
    $stateInfoBase = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default (Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default ""))
    if ($expectedPid -le 0 -or $expectedPort -le 0 -or
        [string]::IsNullOrWhiteSpace($expectedStartText) -or
        [string]::IsNullOrWhiteSpace($expectedExecutable) -or
        [string]::IsNullOrWhiteSpace($expectedCommand) -or
        [string]::IsNullOrWhiteSpace($expectedInfoBase) -or
        [string]::IsNullOrWhiteSpace($stateInfoBase)) {
        return $false
    }

    $actualPid = ConvertTo-IntOrDefault -Value (Get-StateValue -State $ProcessInfo -Name "processId" -Default 0) -Default 0
    $actualStartText = [string](Get-StateValue -State $ProcessInfo -Name "processStartTime" -Default "")
    $actualExecutable = [string](Get-StateValue -State $ProcessInfo -Name "executablePath" -Default "")
    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    if ($actualPid -ne $expectedPid -or [string]::IsNullOrWhiteSpace($actualStartText) -or
        -not [string]::Equals($actualExecutable, $expectedExecutable, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    try {
        $expectedStart = [DateTimeOffset]::Parse($expectedStartText).UtcDateTime
        $actualStart = [DateTimeOffset]::Parse($actualStartText).UtcDateTime
        if ([Math]::Abs(($actualStart - $expectedStart).TotalSeconds) -ge 2) {
            return $false
        }
        if (-not [string]::Equals(
            (Resolve-Agent1cFullPath -Path $expectedInfoBase),
            (Resolve-Agent1cFullPath -Path $stateInfoBase),
            [System.StringComparison]::OrdinalIgnoreCase
        )) {
            return $false
        }
    } catch {
        return $false
    }

    $canonicalCommand = "runMcp;mcpPort=$expectedPort"
    return (
        [string]::Equals($expectedCommand, $canonicalCommand, [System.StringComparison]::Ordinal) -and
        (Test-OneCCommandLineInfoBasePath -CommandLine $commandLine -InfoBasePath $expectedInfoBase) -and
        $commandLine -match '(?i)(?:^|/C|;)runMcp(?=;|\s|"|$)' -and
        (Test-CommandLineContainsMcpPort -CommandLine $commandLine -Port $expectedPort)
    )
}

function Get-OwnVanessaTestProcesses {
    param(
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @(),
        [string]$RunParamsPath = "",
        [switch]$RequireInspection
    )

    $processes = @(Get-OneCProcessInfo -RequireSuccess:$RequireInspection)
    if (-not [string]::IsNullOrWhiteSpace($RunParamsPath)) {
        return @($processes | Where-Object {
            Test-OneCVanessaTestProcessBelongsToRun -ProcessInfo $_ -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath
        })
    }
    return @($processes | Where-Object {
        (Test-OneCVanessaTestProcess -ProcessInfo $_) -and
        (Test-OneCVanessaTestProcessBelongsToState -ProcessInfo $_ -State $State)
    })
}

function Get-VanessaTestProcessCategory {
    param([object]$ProcessInfo)

    $commandLine = [string](Get-StateValue -State $ProcessInfo -Name "commandLine" -Default "")
    return $(if ($commandLine -match '(?i)/TESTCLIENT(?:\s|$)') { "TestClient" } else { "TestManager" })
}

function Stop-OwnVanessaTestProcesses {
    param(
        [object]$State,
        [Alias("TestPort")][int[]]$TestPorts = @(),
        [string]$RunParamsPath = "",
        [switch]$BranchWide
    )

    $targetInfoBasePath = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
    $serviceInfoBasePath = [string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default $targetInfoBasePath)
    $effectivePorts = @($TestPorts | Where-Object { $_ -gt 0 } | Select-Object -Unique)
    if ($effectivePorts.Count -eq 0) {
        $effectivePorts = @(
            @(
                @(Get-StateValue -State $State -Name "vanessaTestPorts" -Default @())
                (Get-StateValue -State $State -Name "vanessaTestPort" -Default 0)
            ) | ForEach-Object { ConvertTo-IntOrDefault -Value $_ -Default 0 } | Where-Object { $_ -gt 0 } | Select-Object -Unique
        )
    }
    if ([string]::IsNullOrWhiteSpace($targetInfoBasePath) -or [string]::IsNullOrWhiteSpace($serviceInfoBasePath)) {
        return [pscustomobject]@{
            stoppedTestManager = 0
            stoppedTestClient = 0
            remaining = @()
            errors = @("ownership-unverified: Vanessa TestManager service or TestClient target infobase path is missing")
        }
    }

    if (-not $BranchWide -and [string]::IsNullOrWhiteSpace($RunParamsPath)) {
        return [pscustomobject]@{
            stoppedTestManager = 0
            stoppedTestClient = 0
            remaining = @()
            errors = @("ownership-unverified: ordinary cleanup requires the current run VAParams path")
        }
    }
    if (-not $BranchWide -and $effectivePorts.Count -eq 0) {
        return [pscustomobject]@{
            stoppedTestManager = 0
            stoppedTestClient = 0
            remaining = @()
            errors = @("ownership-unverified: ordinary cleanup requires a positive Vanessa TestClient port")
        }
    }

    $before = @(if ($BranchWide) {
        Get-OwnVanessaTestProcesses -State $State -RequireInspection
    } else {
        Get-OwnVanessaTestProcesses -State $State -TestPorts $effectivePorts -RunParamsPath $RunParamsPath -RequireInspection
    })
    $errors = @()
    foreach ($processInfo in $before) {
        $category = Get-VanessaTestProcessCategory -ProcessInfo $processInfo
        Write-Host "Stopping own Vanessa $category process: $(Format-OneCProcessInfo -ProcessInfo $processInfo)"
        try {
            Stop-Process -Id ([int]$processInfo.processId) -Force -ErrorAction Stop
        } catch {
            $errors += "$category PID=$($processInfo.processId): $($_.Exception.Message)"
        }
    }

    if ($before.Count -gt 0) {
        Start-Sleep -Milliseconds 300
    }
    $remaining = @(if ($BranchWide) {
        Get-OwnVanessaTestProcesses -State $State -RequireInspection
    } else {
        Get-OwnVanessaTestProcesses -State $State -TestPorts $effectivePorts -RunParamsPath $RunParamsPath -RequireInspection
    })
    $remainingIds = @($remaining | ForEach-Object { [int]$_.processId })
    $stopped = @($before | Where-Object { $remainingIds -notcontains [int]$_.processId })
    return [pscustomobject]@{
        stoppedTestManager = @($stopped | Where-Object { (Get-VanessaTestProcessCategory -ProcessInfo $_) -eq "TestManager" }).Count
        stoppedTestClient = @($stopped | Where-Object { (Get-VanessaTestProcessCategory -ProcessInfo $_) -eq "TestClient" }).Count
        remaining = @($remaining)
        errors = @($errors)
    }
}

function Stop-OwnVanessaRunScopeProcesses {
    param([Parameter(Mandatory = $true)][object[]]$Scopes)
    $managers = @($Scopes | Where-Object role -eq 'test-manager')
    if ($managers.Count -ne 1) { throw 'VANESSA_RUN_SCOPE_MANAGER_REQUIRED' }
    $result = [pscustomobject]@{stoppedTestManager=0;stoppedTestClient=0;remaining=@();errors=@()}
    foreach ($scope in @($Scopes | Where-Object role -eq 'test-client')) {
        if ($scope.runParamsPath -cne $managers[0].runParamsPath) { throw 'VANESSA_RUN_SCOPE_IDENTITY_MISMATCH' }
        $state = [pscustomobject]@{infoBaseKind=$scope.kind;devBranchInfoBasePath=$scope.path;vanessaServiceInfoBasePath=$managers[0].path}
        $cleanup = Stop-OwnVanessaTestProcesses -State $state -TestPorts $scope.testPorts -RunParamsPath $scope.runParamsPath
        $result.stoppedTestManager += $cleanup.stoppedTestManager
        $result.stoppedTestClient += $cleanup.stoppedTestClient
        $result.remaining += @($cleanup.remaining)
        $result.errors += @($cleanup.errors)
    }
    if ($result.remaining.Count -or $result.errors.Count) {
        throw "VANESSA_RUN_SCOPE_CLEANUP_UNCONFIRMED: remainingPids=$(@($result.remaining | ForEach-Object { $_.processId }) -join ','); errors=$($result.errors -join ' | ')"
    }
    return $result
}

function Stop-OwnVanessaTestProcessesAndAssert {
    param(
        [object]$State,
        [Parameter(Mandatory = $true)][Alias("TestPort")][int[]]$TestPorts,
        [Parameter(Mandatory = $true)][string]$RunParamsPath
    )

    $result = Stop-OwnVanessaTestProcesses -State $State -TestPorts $TestPorts -RunParamsPath $RunParamsPath
    if ($result.remaining.Count -gt 0 -or $result.errors.Count -gt 0) {
        $details = @($result.remaining | ForEach-Object { Format-OneCProcessInfo -ProcessInfo $_ })
        $details += @($result.errors)
        throw "Branch-local Vanessa TESTMANAGER/TESTCLIENT cleanup failed:$([Environment]::NewLine)$($details -join [Environment]::NewLine)"
    }

    Write-Host "Branch-local Vanessa test process cleanup passed. Stopped TestManager: $($result.stoppedTestManager); TestClient: $($result.stoppedTestClient)"
}

function Invoke-InterruptedDevBranchVanessaRunCleanup {
    if (-not $InterruptedVanessaInfoBasePath -or -not $InterruptedVanessaRunParamsPath -or
        -not $InterruptedVanessaTestPorts) {
        throw "ITL_INTERRUPTED_VANESSA_EVIDENCE_INVALID: exact infobase, VAParams path, and TestClient ports are required."
    }
    $ports = @($InterruptedVanessaTestPorts -split ',' | ForEach-Object {
        $port = ConvertTo-IntOrDefault -Value $_ -Default 0
        if ($port -le 0 -or $port -gt 65535) {
            throw "ITL_INTERRUPTED_VANESSA_EVIDENCE_INVALID: invalid TestClient port '$($_)'."
        }
        $port
    } | Select-Object -Unique)
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-CurrentProjectRootMatchesDevBranchState -State $state -Operation "cleanup-interrupted-vanessa-run"
    $expectedInfoBase = Resolve-Agent1cFullPath -Path ([string](Get-StateValue -State $state -Name "vanessaServiceInfoBasePath" -Default (Get-StateValue -State $state -Name "devBranchInfoBasePath" -Default "")))
    $evidenceInfoBase = Resolve-Agent1cFullPath -Path $InterruptedVanessaInfoBasePath
    if (-not [string]::Equals($expectedInfoBase, $evidenceInfoBase, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "ITL_INTERRUPTED_VANESSA_EVIDENCE_INVALID: TestManager service infobase does not match current branch state."
    }
    $paramsPath = Resolve-Agent1cFullPath -Path $InterruptedVanessaRunParamsPath
    $projectPrefix = $script:ProjectRoot.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    if (-not $paramsPath.StartsWith($projectPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $paramsPath -PathType Leaf)) {
        throw "ITL_INTERRUPTED_VANESSA_EVIDENCE_INVALID: VAParams path is missing or outside the current project."
    }
    $cleanupState = $state
    if (-not [string]::IsNullOrWhiteSpace($InterruptedVanessaTestClientInfoBasePath)) {
        $targetPath = Resolve-Agent1cFullPath -Path $InterruptedVanessaTestClientInfoBasePath
        $stateHash = ConvertTo-Agent1cHashtable -Object $state
        $stateHash["devBranchInfoBasePath"] = $targetPath
        $stateHash["vanessaServiceInfoBasePath"] = $expectedInfoBase
        $cleanupState = [pscustomobject]$stateHash
    }
    Stop-OwnVanessaTestProcessesAndAssert -State $cleanupState -TestPorts $ports -RunParamsPath $paramsPath
}

function Get-VanessaInteractiveProfileStatePath {
    return (Join-Path $script:ProjectRoot ".agent-1c\vanessa-interactive-profile.json")
}

function Read-VanessaInteractiveProfileOwnerState {
    $path = Join-Path $script:ProjectRoot '.agent-1c/mcp/vanessa-profile-owner/owner.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $owner = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop } catch { throw 'ITL_PROFILE_OWNER_STATE_INVALID' }
    if ([int](Get-StateValue $owner 'schemaVersion' 0) -ne 1 -or
        [string](Get-StateValue $owner 'instanceId' '') -cnotmatch '^[a-f0-9]{32}$' -or
        [string](Get-StateValue $owner 'generation' '') -cnotmatch '^[a-f0-9]{32}$' -or
        -not (Test-ItlOnDemandInfoBaseMatch -First ([string](Get-StateValue $owner 'projectRoot' '')) -Second $script:ProjectRoot)) {
        throw 'ITL_PROFILE_OWNER_STATE_INVALID'
    }
    return $owner
}

function Test-VanessaInteractiveProfileHasOwner {
    $rootVariable = Get-Variable -Name ProjectRoot -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $rootVariable -or -not $rootVariable.Value) { return $false }
    $owner = Read-VanessaInteractiveProfileOwnerState
    if ($null -eq $owner) { return $false }
    $profile = Read-VanessaInteractiveProfileState -Strict
    # A retained stopped descriptor must not change the legacy lifecycle of a
    # subsequently created profile that has never used the persistent owner.
    if ($null -ne $profile -and -not [string](Get-StateValue $profile 'ownerGeneration' '') -and
        [string](Get-StateValue $owner 'status' '') -eq 'stopped') { return $false }
    return $true
}

function Invoke-VanessaInteractiveProfileOwnerControl {
    param([ValidateSet('stop', 'status')][string]$Operation, [Parameter(Mandatory = $true)][object]$Owner)

    $executable = Get-ItlOnDemandMcpExecutablePath
    $arguments = @("vanessa-profile-$Operation", '--project-root', $script:ProjectRoot,
        '--instance-id', [string]$Owner.instanceId, '--owner-generation', [string]$Owner.generation)
    $requestedOwner = Get-Variable -Name VanessaProfileOwnerId -ValueOnly -ErrorAction SilentlyContinue
    if ($requestedOwner) { $arguments += @('--caller-id', [string]$requestedOwner) }
    $captured = Invoke-ItlNativeProcessCapture -FilePath $executable -Arguments $arguments
    if ($captured.exitCode -ne 0) {
        $diagnostic = Protect-ItlVanessaProfileDiagnosticText -Text (([string]$captured.stderr) + ' ' + [string]$captured.stdout)
        throw "ITL_PROFILE_OWNER_CONTROL_FAILED: $diagnostic"
    }
    $marker = 'ITL_VANESSA_PROFILE_OWNER_RESULT='
    $lines = @(([string]$captured.stdout -split "`r?`n") | Where-Object { $_.StartsWith($marker, [StringComparison]::Ordinal) })
    if ($lines.Count -ne 1) { throw 'ITL_PROFILE_OWNER_RESPONSE_INVALID' }
    try { $result = $lines[0].Substring($marker.Length) | ConvertFrom-Json -ErrorAction Stop } catch { throw 'ITL_PROFILE_OWNER_RESPONSE_INVALID' }
    if ([int](Get-StateValue $result 'schemaVersion' 0) -ne 1 -or [string](Get-StateValue $result 'generation' '') -cne [string]$Owner.generation) {
        throw 'ITL_PROFILE_OWNER_RESPONSE_INVALID'
    }
    return $result
}

function Stop-VanessaInteractiveProfileOwnedRuntime {
    param([object]$Owner, [object]$ProfileState)

    $instanceId = [string]$Owner.instanceId
    if ($null -ne $ProfileState -and ([string](Get-StateValue $ProfileState 'instanceId' '') -cne $instanceId -or
        ([string](Get-StateValue $ProfileState 'ownerGeneration' '') -and [string]$ProfileState.ownerGeneration -cne [string]$Owner.generation))) {
        throw 'ITL_PROFILE_OWNER_GENERATION_CHANGED'
    }
    $registered = Read-ItlOnDemandRuntimeState -Family 'vanessa-ui' -InstanceId $instanceId
    $managerCount = 0
    $clientCount = 0
    if ($null -ne $registered) {
        if (Test-ItlOnDemandOwnedProcess -RuntimeState $registered) { $managerCount = 1 }
        $clientCount = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $registered).Count
    }
    $response = Invoke-VanessaInteractiveProfileOwnerControl -Operation stop -Owner $Owner
    if ([string](Get-StateValue $response 'status' '') -cne 'stopped' -or -not [bool](Get-StateValue $response 'cleanupConfirmed' $false)) {
        throw 'ITL_PROFILE_OWNER_STOP_UNCONFIRMED'
    }
    if ($null -ne (Read-ItlOnDemandRuntimeState -Family 'vanessa-ui' -InstanceId $instanceId)) { throw 'ITL_PROFILE_OWNER_STOP_UNCONFIRMED: runtime registration remains.' }
    if ($null -ne $registered -and ((Test-ItlOnDemandOwnedProcess -RuntimeState $registered) -or
        @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $registered).Count -gt 0)) {
        throw 'ITL_PROFILE_OWNER_STOP_UNCONFIRMED: exact owned native processes remain.'
    }
    return [pscustomobject]@{schemaVersion=1;status='released';reason='stop-vanessa-profile';
        stoppedTestManager=$managerCount;stoppedTestClient=$clientCount;stoppedVanessaUiBackend=([int]($null -ne $registered));remainingOwnedRuntime=@();errors=@()}
}

function Read-VanessaInteractiveProfileState {
    param([switch]$Strict)

    $path = Get-VanessaInteractiveProfileStatePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $null
    }
    try {
        return (Read-Utf8Text -Path $path | ConvertFrom-Json)
    } catch {
        if ($Strict) {
            throw "ITL_VANESSA_PROFILE_STATE_INVALID path='$path' error='$($_.Exception.Message)'"
        }
        return $null
    }
}

function Write-VanessaInteractiveProfileState {
    param([Parameter(Mandatory = $true)][object]$ProfileState)

    $path = Get-VanessaInteractiveProfileStatePath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    $temporary = "$path.tmp-$PID"
    Write-Utf8Text -Path $temporary -Value (($ProfileState | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
    Move-Item -LiteralPath $temporary -Destination $path -Force
    return $path
}

function Get-VanessaInteractiveProfileRuntimeInstances {
    param([Parameter(Mandatory = $true)][object]$State)

    $infoBasePath = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
    return @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        [string]$_.family -eq "vanessa-ui" -and
        (Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $infoBasePath)
    })
}

function New-VanessaInteractiveProfileUserReport {
    param(
        [string]$Action,
        [string]$Status,
        [object]$State,
        [AllowNull()][object]$RuntimeState,
        [AllowNull()][object]$ProfileState,
        [AllowNull()][object]$ReleaseResult
    )

    $managerPid = ConvertTo-IntOrDefault -Value (Get-StateValue -State $RuntimeState -Name "pid" -Default 0) -Default 0
    $managerPort = ConvertTo-IntOrDefault -Value (Get-StateValue -State $RuntimeState -Name "port" -Default 0) -Default 0
    $testClientPid = ConvertTo-IntOrDefault -Value (Get-StateValue -State $RuntimeState -Name "testClientPid" -Default 0) -Default 0
    $testClientPort = ConvertTo-IntOrDefault -Value (Get-StateValue -State $RuntimeState -Name "testClientPort" -Default 0) -Default 0
    $connectionState = [string](Get-StateValue -State $ProfileState -Name "testClientState" -Default (Get-StateValue -State $RuntimeState -Name "testClientState" -Default "stopped"))
    return [pscustomobject][ordered]@{
        schemaVersion = 1
        action = $Action
        status = $Status
        managerPid = $managerPid
        managerPort = $managerPort
        testClientPid = $testClientPid
        testClientPort = $testClientPort
        infoBase = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
        feature = [string](Get-StateValue -State $ProfileState -Name "featurePath" -Default "")
        connectionState = $connectionState
        persistentUntilExplicitStop = ($Status -eq "running")
        ownerId = [string](Get-StateValue $ProfileState 'ownerId' '')
        scenarioStarted = $false
        verificationVerdictProduced = $false
        stoppedTestManager = ConvertTo-IntOrDefault -Value (Get-StateValue -State $ReleaseResult -Name "stoppedTestManager" -Default 0) -Default 0
        stoppedTestClient = ConvertTo-IntOrDefault -Value (Get-StateValue -State $ReleaseResult -Name "stoppedTestClient" -Default 0) -Default 0
        stoppedVanessaUiBackend = ConvertTo-IntOrDefault -Value (Get-StateValue -State $ReleaseResult -Name "stoppedVanessaUiBackend" -Default 0) -Default 0
    }
}

function Publish-VanessaInteractiveProfileUserReport {
    param([Parameter(Mandatory = $true)][object]$Report)

    $json = $Report | ConvertTo-Json -Compress -Depth 10
    $script:RunUserReport = $json
    Write-Host "ITL_VANESSA_PROFILE_REPORT=$json"
    return $Report
}

function Invoke-ItlNativeProcessCapture {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = $script:ProjectRoot,
        [ValidateRange(0, 86400)][int]$TimeoutSeconds = 0,
        [scriptblock]$OnTimeout = $null,
        [scriptblock]$OnWait = $null,
        [DateTime]$DeadlineUtc = [DateTime]::MaxValue,
        [scriptblock]$OnStdoutLine = $null,
        [scriptblock]$OnStderrLine = $null,
        [Collections.IDictionary]$Environment = @{}
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = Join-NativeCommandLineArguments -Arguments $Arguments
    $startInfo.WorkingDirectory = $WorkingDirectory
    foreach ($name in $Environment.Keys) { $startInfo.EnvironmentVariables[$name] = [string]$Environment[$name] }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $startInfo.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)

    if ([IO.Path]::GetFileName($FilePath) -ieq 'powershell.exe' -and [string]$PSVersionTable.PSEdition -eq 'Core') {
        . (Join-Path $script:Agent1cCoreRoot 'itl-powershell-environment.ps1')
        $startInfo.EnvironmentVariables['PSModulePath'] = Get-ItlWindowsPowerShellModulePath
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "Native process did not start: $FilePath"
        }
        $streaming = $null -ne $OnStdoutLine -or $null -ne $OnStderrLine
        $stdoutDone = $false; $stderrDone = $false
        $stdoutText = [Text.StringBuilder]::new(); $stderrText = [Text.StringBuilder]::new()
        $stdoutTask = if ($streaming) { $process.StandardOutput.ReadLineAsync() } else { $process.StandardOutput.ReadToEndAsync() }
        $stderrTask = if ($streaming) { $process.StandardError.ReadLineAsync() } else { $process.StandardError.ReadToEndAsync() }
        if ($null -ne $OnWait -or $streaming) {
            $startedAtUtc = [DateTime]::UtcNow
            $deadline = $DeadlineUtc
            if ($TimeoutSeconds -gt 0 -and $startedAtUtc.AddSeconds($TimeoutSeconds) -lt $deadline) {
                $deadline = $startedAtUtc.AddSeconds($TimeoutSeconds)
            }
            try {
                while (-not $process.HasExited -or $(if ($streaming) { -not $stdoutDone -or -not $stderrDone } else { -not $stdoutTask.IsCompleted -or -not $stderrTask.IsCompleted })) {
                    if ([DateTime]::UtcNow -ge $deadline) {
                        throw "NATIVE_PROCESS_TIMEOUT: PID $($process.Id) exceeded its original deadline or left its output pipe open. Repeat the original operation after fixing its native prerequisite."
                    }
                    if ($streaming) {
                        foreach ($stream in @('stdout','stderr')) {
                            for ($lineCount = 0; $lineCount -lt 64; $lineCount++) {
                                $task = if ($stream -eq 'stdout') { $stdoutTask } else { $stderrTask }
                                $done = if ($stream -eq 'stdout') { $stdoutDone } else { $stderrDone }
                                if ($done -or -not $task.IsCompleted) { break }
                                $line = $task.GetAwaiter().GetResult()
                                if ($null -eq $line) {
                                    if ($stream -eq 'stdout') { $stdoutDone = $true } else { $stderrDone = $true }
                                    break
                                }
                                if ($stream -eq 'stdout') {
                                    [void]$stdoutText.AppendLine($line)
                                    if ($null -ne $OnStdoutLine) { & $OnStdoutLine $line }
                                    $stdoutTask = $process.StandardOutput.ReadLineAsync()
                                } else {
                                    [void]$stderrText.AppendLine($line)
                                    if ($null -ne $OnStderrLine) { & $OnStderrLine $line | Out-Null }
                                    $stderrTask = $process.StandardError.ReadLineAsync()
                                }
                            }
                        }
                    }
                    if ($null -ne $OnWait) { & $OnWait $process $startedAtUtc $deadline $stdoutDone $stderrDone | Out-Null }
                    if (-not $process.HasExited) { $process.WaitForExit(250) | Out-Null }
                    else { Start-Sleep -Milliseconds 50 }
                }
                if ($null -ne $OnWait) { & $OnWait $process $startedAtUtc $deadline $stdoutDone $stderrDone | Out-Null }
            } catch {
                $failure = $_
                $cleanup = if ($null -ne $OnTimeout) { & $OnTimeout $process } else { Stop-NativeProcessForSafety -Process $process }
                if (-not [bool](Get-StateValue -State $cleanup -Name 'confirmed' -Default $false)) {
                    throw "$($failure.Exception.Message) Owned cleanup was not confirmed: $([string](Get-StateValue -State $cleanup -Name 'error' -Default ''))"
                }
                throw $failure
            }
        } elseif ($TimeoutSeconds -eq 0) {
            $process.WaitForExit()
        } else {
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            $exited = $process.WaitForExit($TimeoutSeconds * 1000)
            $remaining = [int][Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            $drained = $exited -and $stdoutTask.Wait($remaining)
            $remaining = [int][Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            $drained = $drained -and $stderrTask.Wait($remaining)
            if (-not $drained) {
                $cleanup = if ($null -ne $OnTimeout) { & $OnTimeout $process } else { Stop-NativeProcessForSafety -Process $process }
                $cleanupConfirmed = [bool](Get-StateValue -State $cleanup -Name 'confirmed' -Default $false)
                throw "NATIVE_PROCESS_TIMEOUT: PID $($process.Id) exceeded ${TimeoutSeconds}s or left its output pipe open; owned cleanup confirmed=$cleanupConfirmed. Repeat the original operation after fixing its native prerequisite."
            }
        }
        return [pscustomobject]@{
            exitCode = $process.ExitCode
            stdout = $(if ($streaming) { $stdoutText.ToString() } else { [string]$stdoutTask.Result })
            stderr = $(if ($streaming) { $stderrText.ToString() } else { [string]$stderrTask.Result })
        }
    } finally {
        $process.Dispose()
    }
}

function Protect-ItlVanessaProfileDiagnosticText {
    param(
        [string]$Text,
        [ValidateRange(80, 4000)][int]$MaxLength = 3000
    )

    return Protect-VanessaVerificationDiagnosticText -Text $Text -MaxLength $MaxLength
}

function Get-ItlVanessaProfileBrokerLogPath {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }
    $jsonMatch = [regex]::Match($Text, '(?i)"logPath"\s*:\s*"(?<path>(?:\\.|[^"])*)"')
    if ($jsonMatch.Success) {
        try {
            return ('"' + $jsonMatch.Groups["path"].Value + '"' | ConvertFrom-Json)
        } catch {
            return $jsonMatch.Groups["path"].Value
        }
    }
    $plainMatch = [regex]::Match($Text, '(?i)(?:brokerLog|logPath|log)\s*=\s*(?<path>.+?)\s*$')
    if ($plainMatch.Success) {
        return $plainMatch.Groups["path"].Value.Trim().Trim('"', "'")
    }
    return ""
}

function Get-ItlVanessaProfileFailureRequiredAction {
    param(
        [string]$Diagnostic,
        [string]$BrokerLogPath
    )

    if ($Diagnostic -match '(?i)(ITL_THIN_CLIENT_EXECUTABLE_MISSING|1cv8c\.exe.+not found)') {
        return "install-thin-client-and-retry-start-vanessa-profile"
    }
    if ($Diagnostic -match '(?i)license') {
        return "release-1c-license-and-retry-start-vanessa-profile"
    }
    if ($Diagnostic -match '(?i)(address already in use|port.+(?:busy|used))') {
        return "free-vanessa-port-and-retry-start-vanessa-profile"
    }
    if ($BrokerLogPath) {
        return "inspect-broker-log-and-retry-start-vanessa-profile"
    }
    return "retry-start-vanessa-profile"
}

function Read-ItlVanessaProfileSafeLogTail {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue)) {
        return ""
    }
    try {
        return Protect-ItlVanessaProfileDiagnosticText -Text ((Get-Content -LiteralPath $Path -Tail 30 -ErrorAction Stop) -join " ")
    } catch {
        return ""
    }
}

function Invoke-ItlOnDemandVanessaProfileStart {
    param(
        [Parameter(Mandatory = $true)][string]$InstanceId,
        [Parameter(Mandatory = $true)][string]$FeaturePath
    )

    $executable = Get-ItlOnDemandMcpExecutablePath
    $definition = Get-ItlOnDemandMcpFamilyDefinition -Family "vanessa-ui"
    $arguments = @(
        "vanessa-profile-start",
        "--project-root", $script:ProjectRoot,
        "--catalog", $definition.catalogPath,
        "--helper", $script:Agent1cScriptPath,
        "--instance-id", $InstanceId,
        "--feature", $FeaturePath
    )
    $requestedOwner = Get-Variable -Name VanessaProfileOwnerId -ValueOnly -ErrorAction SilentlyContinue
    if ($requestedOwner) { $arguments += @('--caller-id', [string]$requestedOwner) }
    $processResult = Invoke-ItlNativeProcessCapture -FilePath $executable -Arguments $arguments
    if ($processResult.exitCode -ne 0) {
        $combined = @($processResult.stderr, $processResult.stdout) -join " "
        $brokerLogPath = Get-ItlVanessaProfileBrokerLogPath -Text $combined
        $diagnostic = Protect-ItlVanessaProfileDiagnosticText -Text $combined
        $logTail = Read-ItlVanessaProfileSafeLogTail -Path $brokerLogPath
        if ($logTail) {
            $diagnostic = Protect-ItlVanessaProfileDiagnosticText -Text "$diagnostic brokerLogTail=$logTail"
        }
        $requiredAction = Get-ItlVanessaProfileFailureRequiredAction -Diagnostic $diagnostic -BrokerLogPath $brokerLogPath
        Set-RunFailureContext -Category "runner" -RequiredAction $requiredAction
        $safeLogPath = Protect-ItlVanessaProfileDiagnosticText -Text $brokerLogPath -MaxLength 600
        throw "ITL_VANESSA_PROFILE_START_FAILED: exitCode=$($processResult.exitCode); requiredAction=$requiredAction; retryAction=start-vanessa-profile; brokerLog=$safeLogPath; cause=$diagnostic"
    }
    $marker = "ITL_VANESSA_PROFILE_RESULT="
    $line = @(([string]$processResult.stdout -split "`r?`n") | Where-Object {
        $_.StartsWith($marker, [System.StringComparison]::Ordinal)
    } | Select-Object -Last 1)
    if ($line.Count -ne 1) {
        $diagnostic = Protect-ItlVanessaProfileDiagnosticText -Text $processResult.stderr
        throw "ITL_VANESSA_PROFILE_START_FAILED: facade did not return a structured result on stdout; stderr=$diagnostic"
    }
    try {
        return ($line[0].Substring($marker.Length) | ConvertFrom-Json)
    } catch {
        throw "ITL_VANESSA_PROFILE_START_FAILED: facade returned invalid JSON. $($_.Exception.Message)"
    }
}

function Resolve-VanessaInteractiveFeaturePath {
    if ([string]::IsNullOrWhiteSpace([string]$VanessaFeaturePath)) {
        throw "ITL_VANESSA_PROFILE_FEATURE_REQUIRED: pass -VanessaFeaturePath with one .feature file."
    }
    $path = Resolve-ProjectPath $VanessaFeaturePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or [System.IO.Path]::GetExtension($path) -cne ".feature") {
        throw "ITL_VANESSA_PROFILE_FEATURE_INVALID: expected one existing .feature file: $path"
    }
    return $path
}

function Start-DevBranchVanessaInteractiveProfile {
    $state = Read-CurrentDevBranchStateForVanessaMcp -Operation "start-vanessa-profile"
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation "start-vanessa-profile"
    $featurePath = Resolve-VanessaInteractiveFeaturePath
    $profileState = Read-VanessaInteractiveProfileState -Strict
    $runtimes = @(Get-VanessaInteractiveProfileRuntimeInstances -State $state)
    if ($runtimes.Count -gt 1) {
        throw "ITL_VANESSA_PROFILE_RUNTIME_CONFLICT: expected at most one current-branch Vanessa manager, found $($runtimes.Count). Run stop-vanessa-profile."
    }

    $instanceId = [string](Get-StateValue -State $profileState -Name "instanceId" -Default "")
    if ($runtimes.Count -eq 1) {
        $runtime = $runtimes[0]
        if (-not $instanceId) {
            throw "ITL_VANESSA_PROFILE_RUNTIME_CONFLICT: the owned manager runtime has no interactive-profile marker and may still have an independent idle owner; it was not reused or stopped."
        }
        $health = Get-ItlOnDemandBackendRuntimeHealth -RuntimeState $runtime
        if (-not $health.owned -or $health.status -ne "healthy") {
            throw "ITL_VANESSA_PROFILE_OWNERSHIP_UNVERIFIED: current-branch manager status=$($health.status); it was not reused or stopped."
        }
        if ($instanceId -and $instanceId -cne [string]$runtime.instanceId) {
            throw "ITL_VANESSA_PROFILE_RUNTIME_CONFLICT: profile marker and owned runtime instance do not match."
        }
        $instanceId = [string]$runtime.instanceId
    }
    if (-not $instanceId) {
        $instanceId = [guid]::NewGuid().ToString("N")
    }
    if ($instanceId -notmatch '^[a-f0-9]{32}$') {
        throw "ITL_VANESSA_PROFILE_STATE_INVALID: invalid instance id '$instanceId'."
    }

    $registeredPids = @($runtimes | ForEach-Object {
        ConvertTo-IntOrDefault -Value $_.pid -Default 0
        ConvertTo-IntOrDefault -Value $_.testClientPid -Default 0
    } | Where-Object { $_ -gt 0 })
    $unregistered = @(Get-OwnVanessaTestProcesses -State $state -RequireInspection | Where-Object {
        $registeredPids -notcontains (ConvertTo-IntOrDefault -Value $_.processId -Default 0)
    })
    if ($unregistered.Count -gt 0) {
        throw "ITL_VANESSA_PROFILE_OWNERSHIP_UNVERIFIED: $($unregistered.Count) current-branch test process(es) have no active ownership marker; they were not reused or stopped."
    }

    $transport = Invoke-ItlOnDemandVanessaProfileStart -InstanceId $instanceId -FeaturePath $featurePath
    if ([string]$transport.status -ne "running" -or
        [string]$transport.testClientState -ne "manager-connected" -or
        [bool]$transport.scenarioWasStarted) {
        throw "ITL_VANESSA_PROFILE_CONNECTION_STATE_UNAVAILABLE: facade did not positively prove a connected non-running interactive pair."
    }

    $runtime = Read-ItlOnDemandRuntimeState -Family "vanessa-ui" -InstanceId $instanceId
    if ($null -eq $runtime -or -not (Test-ItlOnDemandOwnedProcess -RuntimeState $runtime)) {
        throw "ITL_VANESSA_PROFILE_OWNERSHIP_UNVERIFIED: manager ownership marker was not proven after start."
    }
    $ownedTestClients = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $runtime)
    if ($ownedTestClients.Count -ne 1 -or [int]$ownedTestClients[0].process.Id -ne [int]$transport.testClientPid) {
        throw "ITL_VANESSA_PROFILE_OWNERSHIP_UNVERIFIED: exactly one owned TestClient was not proven after start."
    }
    $matchingRuntimes = @(Get-VanessaInteractiveProfileRuntimeInstances -State $state)
    if ($matchingRuntimes.Count -ne 1 -or [string]$matchingRuntimes[0].instanceId -cne $instanceId) {
        throw "ITL_VANESSA_PROFILE_RUNTIME_CONFLICT: exactly one owned manager runtime was not proven after start."
    }

    $now = (Get-Date).ToUniversalTime().ToString("o")
    $transportGeneration = [string](Get-StateValue $transport 'ownerGeneration' '')
    $sameOwner = (-not $transportGeneration) -or ($transportGeneration -ceq [string](Get-StateValue $profileState 'ownerGeneration' '') -and
        [string](Get-StateValue $transport 'ownerId' '') -ceq [string](Get-StateValue $profileState 'ownerId' ''))
    $saved = [pscustomobject][ordered]@{
        schemaVersion = 1
        status = "running"
        instanceId = $instanceId
        infoBasePath = [string]$state.devBranchInfoBasePath
        featurePath = $featurePath
        managerPid = [int]$transport.managerPid
        managerPort = [int]$transport.managerPort
        testClientPid = [int]$transport.testClientPid
        testClientPort = [int]$transport.testClientPort
        testClientState = [string]$transport.testClientState
        ownerGeneration = [string](Get-StateValue $transport 'ownerGeneration' '')
        ownerId = [string](Get-StateValue $transport 'ownerId' '')
        ownerProcess = (Get-StateValue $transport 'ownerProcess' $null)
        startedAt = $(if ($sameOwner -and $profileState -and $profileState.startedAt) { [string]$profileState.startedAt } else { $now })
        updatedAt = $now
    }
    Write-VanessaInteractiveProfileState -ProfileState $saved | Out-Null
    $action = $(if (($sameOwner -and $runtimes.Count -eq 1) -or [bool]$transport.testClientReused) { "reused" } else { "started" })
    $report = New-VanessaInteractiveProfileUserReport -Action $action -Status "running" -State $state -RuntimeState $runtime -ProfileState $saved
    Publish-VanessaInteractiveProfileUserReport -Report $report
}

function Show-DevBranchVanessaInteractiveProfile {
    $state = Read-CurrentDevBranchStateForVanessaMcp -Operation "status-vanessa-profile"
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation "status-vanessa-profile"
    $profileState = Read-VanessaInteractiveProfileState -Strict
    $runtimes = @(Get-VanessaInteractiveProfileRuntimeInstances -State $state)
    if (Test-VanessaInteractiveProfileHasOwner) {
        $owner = Read-VanessaInteractiveProfileOwnerState
        $ownerStatus = Invoke-VanessaInteractiveProfileOwnerControl -Operation status -Owner $owner
        if ([string]$ownerStatus.status -notin @('running', 'stopped')) {
            $report = New-VanessaInteractiveProfileUserReport -Action 'status' -Status ([string]$ownerStatus.status) -State $state -ProfileState $profileState
            return (Publish-VanessaInteractiveProfileUserReport -Report $report)
        }
        if ([string]$ownerStatus.status -eq 'running' -and $runtimes.Count -eq 0) {
            $report = New-VanessaInteractiveProfileUserReport -Action 'status' -Status 'runtime-state-missing' -State $state -ProfileState $profileState
            return (Publish-VanessaInteractiveProfileUserReport -Report $report)
        }
    }
    if ($runtimes.Count -gt 1) {
        $report = New-VanessaInteractiveProfileUserReport -Action "status" -Status "runtime-conflict" -State $state -ProfileState $profileState
        return (Publish-VanessaInteractiveProfileUserReport -Report $report)
    }
    if ($runtimes.Count -eq 0) {
        $status = $(if ($null -eq $profileState) { "stopped" } else { "stopped-stale-marker" })
        $report = New-VanessaInteractiveProfileUserReport -Action "status" -Status $status -State $state -ProfileState $profileState
        return (Publish-VanessaInteractiveProfileUserReport -Report $report)
    }
    $runtime = $runtimes[0]
    $health = Get-ItlOnDemandBackendRuntimeHealth -RuntimeState $runtime
    $ownedClients = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $runtime)
    $status = $(if ($health.status -eq "healthy" -and $ownedClients.Count -eq 1 -and
        [string](Get-StateValue -State $profileState -Name "testClientState" -Default "") -eq "manager-connected") {
        "running"
    } elseif (-not $health.owned) {
        "ownership-unverified"
    } else {
        "connection-unverified"
    })
    $report = New-VanessaInteractiveProfileUserReport -Action "status" -Status $status -State $state -RuntimeState $runtime -ProfileState $profileState
    Publish-VanessaInteractiveProfileUserReport -Report $report
}

function Stop-DevBranchVanessaInteractiveProfile {
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation "stop-vanessa-profile"
    $path = Get-VanessaInteractiveProfileStatePath
    $profileState = Read-VanessaInteractiveProfileState -Strict
    $persistentOwner = $(if (Test-VanessaInteractiveProfileHasOwner) { Read-VanessaInteractiveProfileOwnerState } else { $null })
    $claimedPath = ""
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Read-VanessaInteractiveProfileState -Strict | Out-Null
        $claimedPath = "$path.stopping-$([guid]::NewGuid().ToString('N'))"
        Move-Item -LiteralPath $path -Destination $claimedPath
    }
    try {
        if ($null -ne $persistentOwner) {
            $release = Stop-VanessaInteractiveProfileOwnedRuntime -Owner $persistentOwner -ProfileState $profileState
        } else {
            $release = Invoke-DevBranchVanessaRuntimeRelease -State $state -Reason "stop-vanessa-profile"
        }
        if ($claimedPath) {
            Remove-Item -LiteralPath $claimedPath -Force
        }
    } catch {
        if ($claimedPath -and (Test-Path -LiteralPath $claimedPath -PathType Leaf) -and -not (Test-Path -LiteralPath $path)) {
            Move-Item -LiteralPath $claimedPath -Destination $path
        }
        throw
    }
    $stoppedCount = [int]$release.stoppedTestManager + [int]$release.stoppedTestClient + [int]$release.stoppedVanessaUiBackend
    $action = $(if ($stoppedCount -gt 0 -or $claimedPath) { "stopped" } else { "already-stopped" })
    $report = New-VanessaInteractiveProfileUserReport -Action $action -Status "stopped" -State $state -ReleaseResult $release
    Publish-VanessaInteractiveProfileUserReport -Report $report
}

function Invoke-DevBranchVanessaRuntimeRelease {
    param(
        [Parameter(Mandatory = $true)][object]$State,
        [string]$Reason = "branch runtime cleanup"
    )

    $infoBasePath = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
    if ([string]::IsNullOrWhiteSpace($infoBasePath)) {
        throw "ITL_VANESSA_RUNTIME_RELEASE_FAILED reason='$Reason' detail='development branch infobase path is missing'"
    }

    $errors = @()
    $testResult = Stop-OwnVanessaTestProcesses -State $State -BranchWide
    $errors += @($testResult.errors)

    $onDemandBefore = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        [string]$_.family -eq "vanessa-ui" -and
        (Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $infoBasePath)
    })
    foreach ($instance in $onDemandBefore) {
        try {
            Stop-ItlOnDemandBackendInstance `
                -Family "vanessa-ui" `
                -InstanceId ([string]$instance.instanceId) `
                -StrictOwnership | Out-Null
        } catch {
            $errors += "vanessa-ui/$([string]$instance.instanceId): $($_.Exception.Message)"
        }
    }

    $legacyStopped = 0
    $legacyBefore = Get-VanessaMcpRuntimeInfo -State $State
    if ($legacyBefore.processAlive) {
        try {
            if (Stop-VanessaMcpForState -State $State -Quiet -SkipClientConfig) {
                $legacyStopped = 1
            }
        } catch {
            $errors += "legacy-vanessa-ui/PID=$($legacyBefore.pid): $($_.Exception.Message)"
        }
    }

    $remainingTests = @(Get-OwnVanessaTestProcesses -State $State -RequireInspection)
    $remainingOnDemand = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        [string]$_.family -eq "vanessa-ui" -and
        (Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $infoBasePath)
    })
    $legacyAfter = Get-VanessaMcpRuntimeInfo -State $State
    $remaining = @()
    $remaining += @($remainingTests | ForEach-Object {
        "$(Get-VanessaTestProcessCategory -ProcessInfo $_)/PID=$([int]$_.processId)"
    })
    $remaining += @($remainingOnDemand | ForEach-Object {
        "vanessa-ui/$([string]$_.instanceId)/PID=$(ConvertTo-IntOrDefault -Value $_.pid -Default 0)"
    })
    if ($legacyAfter.processAlive) {
        $remaining += "legacy-vanessa-ui/PID=$($legacyAfter.pid)"
    }

    $remainingInstanceIds = @($remainingOnDemand | ForEach-Object { [string]$_.instanceId })
    $stoppedOnDemand = @($onDemandBefore | Where-Object {
        $remainingInstanceIds -notcontains [string]$_.instanceId
    }).Count
    $result = [pscustomobject]@{
        schemaVersion = 1
        status = $(if ($remaining.Count -eq 0 -and $errors.Count -eq 0) { "released" } else { "failed" })
        reason = $Reason
        infoBasePath = $infoBasePath
        stoppedTestManager = [int]$testResult.stoppedTestManager
        stoppedTestClient = [int]$testResult.stoppedTestClient
        stoppedVanessaUiBackend = [int]($stoppedOnDemand + $legacyStopped)
        remainingOwnedRuntime = @($remaining)
        errors = @($errors)
    }

    Write-Host "Vanessa runtime cleanup stopped: TestManager=$($result.stoppedTestManager); TestClient=$($result.stoppedTestClient); Vanessa UI backend=$($result.stoppedVanessaUiBackend)."
    Write-Host "Vanessa runtime cleanup remaining owned runtime: $($result.remainingOwnedRuntime.Count)."
    foreach ($identity in $result.remainingOwnedRuntime) {
        Write-Host "  $identity"
    }
    if ($result.status -ne "released") {
        $detail = @($result.errors + $result.remainingOwnedRuntime) -join " | "
        throw "ITL_VANESSA_RUNTIME_RELEASE_FAILED reason='$Reason' stoppedTestManager=$($result.stoppedTestManager) stoppedTestClient=$($result.stoppedTestClient) stoppedVanessaUiBackend=$($result.stoppedVanessaUiBackend) remaining=$($result.remainingOwnedRuntime.Count) detail='$detail'"
    }
    return $result
}

function Get-ItlVanessaCleanupDatabasePlan {
    param([object]$State)

    $target = New-ItlOnDemandDatabaseConnection -Kind ([string](Get-StateValue $State 'infoBaseKind' '')) -Path ([string]$State.devBranchInfoBasePath)
    $bases = @($target)
    # Cleanup uses already recorded managers. It must not plan or create a new
    # service generation just to stop old clients.
    $service = [string](Get-StateValue $State 'vanessaServiceInfoBasePath' '')
    if ($service) { $bases += New-ItlOnDemandDatabaseConnection -Kind file -Path $service }
    $legacy = [string](Get-StateValue $State 'vanessaMcpInfoBasePath' '')
    if ($legacy -and -not (Test-ItlOnDemandInfoBaseMatch -First $legacy -Second $target.path) -and
        -not ($service -and (Test-ItlOnDemandInfoBaseMatch -First $legacy -Second $service))) {
        throw 'INFOBASE_ACCESS_CLEANUP_IDENTITY_REQUIRED: legacy manager differs from its recorded target and service database.'
    }
    foreach ($runtime in @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        [string]$_.family -eq 'vanessa-ui' -and (Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $target.path)
    })) {
        $bases += @(Get-ItlOnDemandRuntimeDatabaseConnections -RuntimeState $runtime -Family vanessa-ui -FallbackTarget $target)
    }
    $unique = @{}
    foreach ($base in $bases) { $unique[($base.kind + '|' + $base.path).ToLowerInvariant()] = $base }
    return [pscustomobject]@{ target=$target; bases=@($unique.Keys | Sort-Object | ForEach-Object { $unique[$_] }) }
}

function Stop-DevBranchTestClients {
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation 'stop-dev-branch-test-clients'
    if (Test-VanessaInteractiveProfileHasOwner) { Stop-DevBranchVanessaInteractiveProfile | Out-Null }
    $plan = Get-ItlVanessaCleanupDatabasePlan -State $state
    $admissions = @($plan.bases | ForEach-Object {
        [pscustomobject]@{infoBaseKind=[string]$_.kind;infoBasePath=[string]$_.path;requiredSessions=1;expectedChildRole='';purpose='stop-dev-branch-test-clients'}
    })
    Invoke-WithOneCExecutionGuard -Admissions $admissions -Purpose 'stop-dev-branch-test-clients' -ScriptBlock {
        Invoke-DevBranchVanessaRuntimeRelease -State $state -Reason 'stop-dev-branch-test-clients' | Out-Null
    }
}
function Read-CurrentDevBranchStateForVanessaMcp {
    param([string]$Operation)

    return (Read-ItlCurrentWorkplace -Operation $Operation)
}

function Get-GitHubReleaseAssetInfo {
    param([string]$Repository, [string]$AssetNameLike, [string]$OverrideEnvName,
        [string]$DefaultFileName, [int]$RetryCount = 3)
    # Compatibility entrypoint: release discovery no longer advances a
    # component independently of its workflow. Authentication helpers remain
    # available for exact-tag source/skill requests.
    $pin = Get-GitHubReleaseRateLimitFallbackInfo -Repository $Repository -AssetNameLike $AssetNameLike -DefaultFileName $DefaultFileName
    if ($null -eq $pin) {
        throw "DEPENDENCY_EXACT_RELEASE_REQUIRED: '$Repository/$AssetNameLike' has no complete workflow/hotfix pin. Configure the exact component through update-workflow -DependencySelectionFile."
    }
    $override = [string](Get-EnvValue -Name $OverrideEnvName -Default '')
    return [pscustomobject]@{
        url=$(if($override){$override}else{[string]$pin.url})
        name=[string]$pin.name
        version=[string]$pin.version
        expectedSha256=[string]$pin.expectedSha256
        source='workflow-selection'
    }
}

function Get-VanessaMcpArtifactDefinitions {
    return @(
        [pscustomobject]@{
            lockKey = "clientMcp"
            repository = "1c-neurofish/onec-client-mcp-devkit"
            assetNameLike = "client_mcp.cfe"
            overrideEnvName = "VANESSA_MCP_CLIENT_CFE_URL"
            defaultFileName = "client_mcp.cfe"
            pathEnvName = "VANESSA_MCP_CLIENT_CFE_PATH"
            versionEnvName = "VANESSA_MCP_CLIENT_CFE_VERSION"
            sha256EnvName = "VANESSA_MCP_CLIENT_CFE_SHA256"
        },
        [pscustomobject]@{
            lockKey = "vaExtension"
            repository = "Pr-Mex/vanessa-automation"
            assetNameLike = "VAExtension*.cfe"
            overrideEnvName = "VANESSA_MCP_VA_EXTENSION_CFE_URL"
            defaultFileName = "VAExtension.cfe"
            pathEnvName = "VANESSA_MCP_VA_EXTENSION_CFE_PATH"
            versionEnvName = "VANESSA_MCP_VA_EXTENSION_CFE_VERSION"
            sha256EnvName = "VANESSA_MCP_VA_EXTENSION_CFE_SHA256"
        }
    )
}

function Resolve-VanessaMcpArtifactPath {
    param([string]$Value)

    if (-not $Value) {
        return ""
    }

    $path = [Environment]::ExpandEnvironmentVariables((ConvertFrom-FileUri -Value $Value).Trim())
    if ([regex]::Matches($path, '[A-Za-z]:[\\/]').Count -gt 1) {
        throw "Vanessa UI MCP artifact path contains concatenated absolute paths."
    }
    if (-not [System.IO.Path]::IsPathRooted($path)) {
        $path = Resolve-ProjectPath $path
    }
    return (Resolve-Agent1cFullPath -Path $path)
}

function Get-VanessaMcpArtifactLockEntry {
    param([object]$Definition)

    $lock = Get-WorkflowDependencyEntry -Name "vanessaMcp"
    return Get-ConfigValueFromObject -Object $lock -Path ([string]$Definition.lockKey) -Default $null
}

function Get-VanessaMcpManagedArtifactPath {
    param(
        [object]$Definition,
        [string]$Version = "",
        [string]$Sha256 = "",
        [string]$AssetName = ""
    )

    $lockEntry = Get-VanessaMcpArtifactLockEntry -Definition $Definition
    if (-not $Version) { $Version = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "version" -Default "") }
    if (-not $Sha256) { $Sha256 = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "sha256" -Default "") }
    if (-not $AssetName) { $AssetName = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "assetName" -Default "") }

    $configuredRoot = Get-VanessaMcpInstallRoot
    if (-not (Test-ItlPathUnderManagedProjectTools -Path $configuredRoot)) {
        return (Join-Path $configuredRoot (ConvertTo-ItlArtifactCacheSegment -Value $AssetName -Name "assetName"))
    }
    return (Get-ItlSharedArtifactPath -Family "vanessa-mcp-$($Definition.lockKey)" -Version $Version -Sha256 $Sha256 -AssetName $AssetName)
}

function Find-VanessaMcpCachedArtifactPath {
    param([object]$Definition)

    $managedPath = Get-VanessaMcpManagedArtifactPath -Definition $Definition
    if (Test-Path -LiteralPath $managedPath -PathType Leaf -ErrorAction SilentlyContinue) {
        return (Resolve-Agent1cFullPath -Path $managedPath)
    }

    $pathEnvName = [string]$Definition.pathEnvName
    $configuredValue = Get-EnvValue -Name $pathEnvName -Default ""
    $configured = ""
    try {
        $configured = Resolve-VanessaMcpArtifactPath -Value $configuredValue
    } catch {
        Write-Warning "ITL_VANESSA_MCP_ARTIFACT_PATH_INVALID: ignoring the invalid cached artifact path from $pathEnvName; artifact resolution will continue from the managed install root."
    }
    if ($configured -and -not (Test-ItlPathUnderManagedProjectTools -Path $configured) -and
        -not (Test-ItlPathUnderSharedArtifactCache -Path $configured) -and
        (Test-Path -LiteralPath $configured -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $configured
    }

    return ""
}

function Get-VanessaMcpCachedArtifactInfo {
    param(
        [object]$Definition,
        [string]$Path
    )

    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue)) {
        return $null
    }

    $lockEntry = Get-VanessaMcpArtifactLockEntry -Definition $Definition
    $expectedSha256 = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "sha256" -Default "")
    if (-not $expectedSha256) { $expectedSha256 = [string](Get-EnvValue -Name ([string]$Definition.sha256EnvName) -Default "") }
    $version = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "version" -Default "")
    if (-not $version) { $version = [string](Get-EnvValue -Name ([string]$Definition.versionEnvName) -Default "") }
    $source = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "source" -Default "existing cached artifact")
    $url = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "url" -Default "")
    $assetName = [string](Get-ConfigValueFromObject -Object $lockEntry -Path "assetName" -Default (Split-Path -Leaf $Path))
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()

    if (-not $version -or -not $assetName -or -not $url -or -not $expectedSha256) {
        throw "Vanessa MCP requires the complete selected pin for vanessaMcp.$($Definition.lockKey). Run update-workflow with a compatible dependency selection."
    }
    if ($expectedSha256 -and $hash -ne $expectedSha256.ToLowerInvariant()) {
        throw "Vanessa UI MCP cached artifact SHA256 mismatch for $($Definition.lockKey). Expected $expectedSha256, got $hash. Artifact: $Path"
    }

    return [pscustomobject]@{
        key = [string]$Definition.lockKey
        path = (Resolve-Agent1cFullPath -Path $Path)
        assetName = $assetName
        version = $version
        url = $url
        sha256 = $hash
        source = $source
    }
}

function Get-VanessaMcpReleaseAssetInfo {
    param([object]$Definition)
    $plan = Get-WorkflowDependencyPlan
    $pair = Get-WorkflowDependencyEntry -Name vanessaMcp -Plan $plan
    $entry = Get-ConfigValueFromObject $pair ([string]$Definition.lockKey) $null
    $version = [string](Get-ConfigValueFromObject $entry 'version' '')
    $name = [string](Get-ConfigValueFromObject $entry 'assetName' '')
    $url = [string](Get-ConfigValueFromObject $entry 'url' '')
    $sha256 = [string](Get-ConfigValueFromObject $entry 'sha256' '')
    $compatible = Get-ItlOnDemandMcpFamilyDefinition -Family vanessa-ui -Plan $plan
    $required = if ([string]$Definition.lockKey -eq 'clientMcp') {[string]$compatible.backendVersions.clientMcp} else {[string]$compatible.backendVersions.vaExtension}
    if (-not $name -or -not $url -or $sha256 -notmatch '^[a-fA-F0-9]{64}$' -or $version -cne $required) {
        throw 'ITL_ONDEMAND_BACKEND_UNSUPPORTED: Vanessa UI requires the complete selected workflow/hotfix pin and matching catalog. Run update-workflow or supply a compatible -DependencySelectionFile.'
    }
    return [pscustomobject]@{url=$url;name=$name;version=$version;expectedSha256=$sha256;source='workflow-selection'}
}

function Save-VanessaMcpPairedSourceBuildArtifact {
    param(
        [object]$Definition,
        [object]$AssetInfo,
        [string]$TargetPath
    )

    if ([string]$Definition.lockKey -ne "vaExtension") {
        return $false
    }

    # The process-wide source-build archive belongs only to the active paired
    # VAExtension pin. Tests and explicit resolvers may supply another immutable
    # asset; in that case its own URL/source must win over the unrelated archive.
    $pairedLock = Get-VanessaMcpArtifactLockEntry -Definition $Definition
    $pairedName = [string](Get-ConfigValueFromObject -Object $pairedLock -Path "assetName" -Default "")
    $pairedVersion = [string](Get-ConfigValueFromObject -Object $pairedLock -Path "version" -Default "")
    $pairedSha256 = ([string](Get-ConfigValueFromObject -Object $pairedLock -Path "sha256" -Default "")).ToLowerInvariant()
    $requestedSha256 = ([string](Get-ConfigValueFromObject -Object $AssetInfo -Path "expectedSha256" -Default "")).ToLowerInvariant()
    if ([string]$AssetInfo.name -cne $pairedName -or [string]$AssetInfo.version -cne $pairedVersion -or
        $requestedSha256 -notmatch '^[a-f0-9]{64}$' -or $requestedSha256 -cne $pairedSha256) {
        return $false
    }

    $configuredArchive = [Environment]::GetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", "Process")
    if (-not $configuredArchive) {
        return $false
    }

    $archivePath = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables((ConvertFrom-FileUri -Value $configuredArchive).Trim()))
    if (-not (Test-Path -LiteralPath $archivePath -PathType Leaf)) {
        throw "ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE does not exist: $archivePath"
    }

    $vanessaLock = Get-WorkflowDependencyEntry -Name "vanessaAutomation"
    $expectedArchiveSha256 = ([string](Get-ConfigValueFromObject -Object $vanessaLock -Path "sha256" -Default "")).ToLowerInvariant()
    $actualArchiveSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $archivePath).Hash.ToLowerInvariant()
    if ($expectedArchiveSha256 -notmatch '^[a-f0-9]{64}$' -or $actualArchiveSha256 -cne $expectedArchiveSha256) {
        throw "ITL_VANESSA_SOURCE_BUILD_SHA_MISMATCH: source-build archive does not match the active project pin. Expected $expectedArchiveSha256, got $actualArchiveSha256."
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
    $temporaryPath = Join-Path ([IO.Path]::GetTempPath()) ("itl-va-extension-" + [guid]::NewGuid().ToString("N") + ".cfe")
    try {
        $assetName = [string]$AssetInfo.name
        $matches = @($archive.Entries | Where-Object { [string]$_.FullName -ceq $assetName -and -not [string]::IsNullOrEmpty([string]$_.Name) })
        if ($matches.Count -ne 1) {
            throw "ITL_VANESSA_SOURCE_BUILD_PAIRED_ASSET_INVALID: archive must contain exactly one root '$assetName' entry; found $($matches.Count)."
        }
        $inputStream = $matches[0].Open()
        try {
            $outputStream = [IO.File]::Open($temporaryPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { $inputStream.CopyTo($outputStream) } finally { $outputStream.Dispose() }
        } finally { $inputStream.Dispose() }

        Write-Host "Vanessa UI MCP artifact source: $archivePath::$assetName"
        [void](Invoke-ItlImmutableFileAcquire -Source $temporaryPath -DestinationPath $TargetPath -ExpectedSha256 ([string]$AssetInfo.expectedSha256) -Label "Vanessa UI MCP artifact $($Definition.lockKey)")
        return $true
    } finally {
        $archive.Dispose()
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
}

function Save-VanessaMcpClientSourceBuildArtifact {
    param([object]$Definition, [object]$AssetInfo, [string]$TargetPath)

    if ([string]$Definition.lockKey -cne 'clientMcp') { return $false }
    $lock = Get-VanessaMcpArtifactLockEntry -Definition $Definition
    $expected = ([string](Get-ConfigValueFromObject -Object $lock -Path 'sha256' -Default '')).ToLowerInvariant()
    # Only the active owned client pin can consume the scoped E2E build source.
    # Another resolver or an old upstream pin retains its own immutable URL.
    if ([string](Get-ConfigValueFromObject -Object $lock -Path 'source' -Default '') -cne 'workflow-pinned' -or
        -not [string](Get-ConfigValueFromObject -Object $lock -Path 'downstreamRevision' -Default '') -or
        [string](Get-ConfigValueFromObject -Object $lock -Path 'manifestSha256' -Default '') -cnotmatch '^[a-f0-9]{64}$' -or
        $expected -cnotmatch '^[a-f0-9]{64}$' -or
        [string]$AssetInfo.name -cne [string](Get-ConfigValueFromObject -Object $lock -Path 'assetName' -Default '') -or
        [string]$AssetInfo.version -cne [string](Get-ConfigValueFromObject -Object $lock -Path 'version' -Default '') -or
        ([string]$AssetInfo.expectedSha256).ToLowerInvariant() -cne $expected) {
        return $false
    }
    $configured = [Environment]::GetEnvironmentVariable('ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE', 'Process')
    if (-not $configured) { return $false }
    $sourcePath = Resolve-VanessaMcpArtifactPath -Value $configured
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf) -or
        (Split-Path -Leaf $sourcePath) -cne [string]$AssetInfo.name) {
        throw "ITL_CLIENT_MCP_SOURCE_BUILD_INVALID: scoped build must be an existing exact '$([string]$AssetInfo.name)' file."
    }
    Write-Host "Vanessa UI MCP artifact source: $sourcePath"
    [void](Invoke-ItlImmutableFileAcquire -Source $sourcePath -DestinationPath $TargetPath -ExpectedSha256 $expected -Label 'Vanessa UI MCP artifact clientMcp')
    return $true
}
function Save-VanessaMcpArtifact {
    param(
        [object]$Definition,
        [object]$AssetInfo
    )

    $source = [string]$AssetInfo.url
    $expected = ([string](Get-ConfigValueFromObject -Object $AssetInfo -Path "expectedSha256" -Default "")).ToLowerInvariant()
    if ($expected -notmatch '^[a-f0-9]{64}$') {
        throw "Vanessa UI MCP artifact has an invalid expected SHA256 for $($Definition.lockKey): '$expected'."
    }
    $targetPath = Get-VanessaMcpManagedArtifactPath -Definition $Definition -Version ([string]$AssetInfo.version) -Sha256 $expected -AssetName ([string]$AssetInfo.name)

    $installedFromSourceBuild = Save-VanessaMcpClientSourceBuildArtifact -Definition $Definition -AssetInfo $AssetInfo -TargetPath $targetPath
    if (-not $installedFromSourceBuild) {
        $installedFromSourceBuild = Save-VanessaMcpPairedSourceBuildArtifact -Definition $Definition -AssetInfo $AssetInfo -TargetPath $targetPath
    }
    if (-not $installedFromSourceBuild) {
        Write-Host "Vanessa UI MCP artifact source: $source"
        [void](Invoke-ItlImmutableFileAcquire -Source (ConvertFrom-FileUri -Value $source) -DestinationPath $targetPath -ExpectedSha256 $expected -Label "Vanessa UI MCP artifact $($Definition.lockKey)")
    }

    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $targetPath).Hash.ToLowerInvariant()
    Write-Host "Vanessa UI MCP artifact SHA256: $hash"
    if ($hash -cne $expected) {
        throw "Vanessa UI MCP artifact SHA256 mismatch for $($Definition.lockKey). Expected $expected, got $hash."
    }

    return [pscustomobject]@{
        key = [string]$Definition.lockKey
        path = $targetPath
        assetName = [string]$AssetInfo.name
        version = [string]$AssetInfo.version
        url = $source
        sha256 = $hash
        source = [string]$AssetInfo.source
    }
}

function Save-VanessaMcpArtifactSettingsToDotEnv {
    param([object[]]$Artifacts)

    $definitions = @{}
    foreach ($definition in Get-VanessaMcpArtifactDefinitions) {
        $definitions[[string]$definition.lockKey] = $definition
    }

    $values = @{}
    foreach ($artifact in @($Artifacts)) {
        $definition = $definitions[[string]$artifact.key]
        if ($null -eq $definition) {
            continue
        }
        $values[[string]$definition.pathEnvName] = [string]$artifact.path
        $values[[string]$definition.versionEnvName] = [string]$artifact.version
        $values[[string]$definition.sha256EnvName] = [string]$artifact.sha256
    }
    if ($values.Count -gt 0) {
        Set-DotEnvValues -Values $values
        Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
    }
}

function Update-VanessaMcpArtifactLockEntry {
    param([object]$Artifact)

    if (Test-DependencyLockRateLimitFallbackSource -Source ([string]$Artifact.source)) {
        return
    }

    $definition = @(Get-VanessaMcpArtifactDefinitions | Where-Object { [string]$_.lockKey -eq [string]$Artifact.key })[0]
    $entry = ConvertTo-Agent1cHashtable -Object (Get-VanessaMcpArtifactLockEntry -Definition $definition)
    foreach ($name in @("version", "assetName", "url", "sha256")) {
        $entry[$name] = [string]$Artifact.$name
    }
    if (-not $entry.Contains("source") -or [string]::IsNullOrWhiteSpace([string]$entry["source"])) {
        $entry["source"] = [string]$Artifact.source
    }
    $entry["updatedAt"] = (Get-Date).ToString("o")

    $values = @{}
    $values[[string]$Artifact.key] = $entry
    Update-DependencyLockEntry -Name "vanessaMcp" -Values $values
}

function Install-VanessaMcpArtifact {
    param(
        [object]$Definition,
        [switch]$ForceDownload
    )

    $asset = Get-VanessaMcpReleaseAssetInfo -Definition $Definition
    $cachedPath = Find-VanessaMcpCachedArtifactPath -Definition $Definition
    if ($cachedPath -and -not $ForceDownload) {
        return Get-VanessaMcpCachedArtifactInfo -Definition $Definition -Path $cachedPath
    }

    if (-not $ForceDownload) {
        $configuredValue = Get-EnvValue -Name ([string]$Definition.pathEnvName) -Default ""
        $legacyPath = ""
        try { $legacyPath = Resolve-VanessaMcpArtifactPath -Value $configuredValue } catch { }
        if ($legacyPath -and (Test-ItlPathUnderManagedProjectTools -Path $legacyPath) -and
            (Test-Path -LiteralPath $legacyPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            $legacyHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyPath).Hash.ToLowerInvariant()
            $expected = ([string]$asset.expectedSha256).ToLowerInvariant()
            if ($legacyHash -ceq $expected) {
                $targetPath = Get-VanessaMcpManagedArtifactPath -Definition $Definition -Version ([string]$asset.version) -Sha256 $expected -AssetName ([string]$asset.name)
                [void](Invoke-ItlImmutableFileAcquire -Source $legacyPath -DestinationPath $targetPath -ExpectedSha256 $expected -Label "Vanessa UI MCP artifact $($Definition.lockKey)")
                return Get-VanessaMcpCachedArtifactInfo -Definition $Definition -Path $targetPath
            }
        }
    }

    try {
        $artifact = Save-VanessaMcpArtifact -Definition $Definition -AssetInfo $asset
        Update-VanessaMcpArtifactLockEntry -Artifact $artifact
        return $artifact
    } catch {
        $message = $_.Exception.Message
        if ($cachedPath) {
            Write-Warning "Could not refresh Vanessa UI MCP artifact $($Definition.lockKey). Reusing verified cached artifact. $message"
            return Get-VanessaMcpCachedArtifactInfo -Definition $Definition -Path $cachedPath
        }
        throw
    }
}

function Install-VanessaMcpArtifacts {
    param([switch]$ForceDownload)

    $artifacts = @()
    foreach ($definition in Get-VanessaMcpArtifactDefinitions) {
        $artifacts += Install-VanessaMcpArtifact -Definition $definition -ForceDownload:$ForceDownload
    }
    Save-VanessaMcpArtifactSettingsToDotEnv -Artifacts $artifacts
    return @($artifacts)
}

function Update-VanessaMcpArtifacts {
    Write-Section "Update Vanessa UI MCP artifacts"

    if (-not (Test-WorkflowUpdateRunSharedInputsActive)) {
        $artifacts = Install-VanessaMcpArtifacts -ForceDownload
    } else {
        # One update-workflow run reacquires each shared CFE once per exact pin
        # and target; every worktree still records its lock entry and settings.
        $artifacts = @()
        foreach ($definition in Get-VanessaMcpArtifactDefinitions) {
            $identity = [ordered]@{ key = [string]$definition.lockKey; asset = (Get-VanessaMcpReleaseAssetInfo -Definition $definition)
                path = [string](Get-VanessaMcpManagedArtifactPath -Definition $definition) }
            $step = Invoke-WorkflowUpdateRunSharedStep -Kind 'vanessa-ui-mcp-artifact' -Identity $identity -Prepare {
                $lockBefore = ConvertTo-Json -InputObject (Get-VanessaMcpArtifactLockEntry -Definition $definition) -Depth 8 -Compress
                $acquired = Install-VanessaMcpArtifact -Definition $definition -ForceDownload
                $lockAfter = ConvertTo-Json -InputObject (Get-VanessaMcpArtifactLockEntry -Definition $definition) -Depth 8 -Compress
                [pscustomobject]@{ artifact = $acquired; lockRecorded = ($lockBefore -cne $lockAfter) }
            }
            if ($step.reused) {
                Write-Host "Vanessa UI MCP $($definition.lockKey) artifact verified earlier in this update run."
                if ($step.value.lockRecorded) { Update-VanessaMcpArtifactLockEntry -Artifact $step.value.artifact }
            }
            $artifacts += $step.value.artifact
        }
        Save-VanessaMcpArtifactSettingsToDotEnv -Artifacts $artifacts
    }
    foreach ($artifact in $artifacts) {
        Write-Host "Vanessa UI MCP $($artifact.key) CFE: $($artifact.path)"
    }
}

function Install-VanessaMcpExtensionCfe {
    param(
        [object]$State,
        [string]$CfePath,
        [string]$ExtensionName,
        [ValidateSet("file", "server")][string]$InfoBaseKind,
        [string]$InfoBasePath,
        [string]$User = "",
        [string]$Password = ""
    )

    try {
        if (-not (Test-Path -LiteralPath $CfePath -PathType Leaf)) {
            throw "ITL_VANESSA_CFE_NOT_FOUND: Vanessa UI MCP CFE was not found: $CfePath"
        }
        Write-Host "Installing 1C extension '$ExtensionName' from: $CfePath"
        $installation = Invoke-GuardedCfeExtensionApply -CheckProfile (Get-PlatformCheckProfile) `
            -InfoBasePath $InfoBasePath `
            -InfoBaseKind $InfoBaseKind `
            -User $User `
            -Password $Password `
            -CfePath $CfePath -ExtensionName $ExtensionName
        return $installation.logPath
    } catch {
        $_.Exception.Data['ItlVanessaInstallExtension'] = $ExtensionName
        throw
    }
}

function Get-VanessaDesignerAgentPortRange {
    $range = [string](Get-EnvValue -Name "VANESSA_DESIGNER_AGENT_PORT_RANGE" -Default "")
    if ($range -match '^\s*(\d+)\s*(?:\.\.|-|:)\s*(\d+)\s*$') {
        $start = [int]$matches[1]
        $end = [int]$matches[2]
    } else {
        $start = 48251
        $end = 48350
    }
    if ($start -lt 1 -or $end -gt 65535 -or $start -gt $end) {
        throw "Invalid Vanessa Designer Agent port range: $start..$end"
    }
    return [pscustomobject]@{ start = $start; end = $end }
}

function Get-VanessaDesignerAgentRuntimeRoot {
    param([object]$State)

    $safeName = [string](Get-StateValue -State $State -Name "safeDevBranchName" -Default "dev-branch")
    return (Resolve-ProjectPath (Join-Path ".agent-1c\runtime\designer-agent" (ConvertTo-SafeName $safeName)))
}

function Get-VanessaDesignerAgentHostKeyRoot {
    param([object]$State)

    $hostKeyHome = [string](Get-EnvValue -Name "VANESSA_DESIGNER_AGENT_HOST_KEY_ROOT" -Default "")
    if ([string]::IsNullOrWhiteSpace($hostKeyHome)) {
        $localAppData = [Environment]::GetFolderPath("LocalApplicationData")
        if ([string]::IsNullOrWhiteSpace($localAppData)) {
            throw "ITL_DESIGNER_AGENT_HOST_KEY_HOME_MISSING: LocalApplicationData could not be resolved. Set VANESSA_DESIGNER_AGENT_HOST_KEY_ROOT to an ASCII-only writable directory."
        }
        $hostKeyHome = Join-Path (Join-Path (Join-Path $localAppData "ITL") "1c-agent-workflow") "designer-agent-host-keys"
    } else {
        $hostKeyHome = [Environment]::ExpandEnvironmentVariables($hostKeyHome)
    }

    $stateProjectRoot = [string](Get-StateValue -State $State -Name "stateProjectRoot" -Default $script:ProjectRoot)
    $worktreePath = [string](Get-StateValue -State $State -Name "worktreePath" -Default $script:ProjectRoot)
    $safeName = ConvertTo-SafeName ([string](Get-StateValue -State $State -Name "safeDevBranchName" -Default "dev-branch"))
    $scopeHash = Get-ItlPortHashSegment "$stateProjectRoot|$worktreePath|$safeName|designer-agent-host-key"
    return [System.IO.Path]::GetFullPath((Join-Path $hostKeyHome "$safeName-$scopeHash"))
}

function Ensure-VanessaDesignerAgentHostKey {
    param([object]$State)

    $root = Get-VanessaDesignerAgentHostKeyRoot -State $State
    $privateKeyPath = Join-Path $root "host_id"
    $publicKeyPath = "$privateKeyPath.pub"
    if ($privateKeyPath -match '[^\x00-\x7F]') {
        throw "ITL_DESIGNER_AGENT_HOST_KEY_PATH_NON_ASCII: 1C Designer Agent cannot install a host key from '$privateKeyPath'. Set VANESSA_DESIGNER_AGENT_HOST_KEY_ROOT to an ASCII-only writable directory."
    }
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    if ((Test-Path -LiteralPath $privateKeyPath -PathType Leaf) -and (Test-Path -LiteralPath $publicKeyPath -PathType Leaf)) {
        return [pscustomobject]@{ privateKeyPath = $privateKeyPath; publicKeyPath = $publicKeyPath }
    }

    $sshKeygenCandidates = [System.Collections.Generic.List[string]]::new()
    $systemSshKeygen = Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue
    if ($null -ne $systemSshKeygen -and -not [string]::IsNullOrWhiteSpace([string]$systemSshKeygen.Source)) {
        $sshKeygenCandidates.Add([System.IO.Path]::GetFullPath([string]$systemSshKeygen.Source)) | Out-Null
    }

    # Windows OpenSSH can be present but unusable (for example after an OS servicing
    # regression). Git is already a required workflow dependency and Git for Windows
    # ships an equivalent trusted ssh-keygen. Keep it as a bounded fallback instead of
    # weakening the Designer Agent host-key requirement.
    $gitCommand = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($null -ne $gitCommand -and -not [string]::IsNullOrWhiteSpace([string]$gitCommand.Source)) {
        $gitRoot = Split-Path -Parent (Split-Path -Parent ([System.IO.Path]::GetFullPath([string]$gitCommand.Source)))
        foreach ($relativePath in @("usr\bin\ssh-keygen.exe", "mingw64\bin\ssh-keygen.exe")) {
            $candidate = [System.IO.Path]::GetFullPath((Join-Path $gitRoot $relativePath))
            if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and $candidate -notin $sshKeygenCandidates) {
                $sshKeygenCandidates.Add($candidate) | Out-Null
            }
        }
    }
    if ($sshKeygenCandidates.Count -eq 0) {
        throw "ITL_DESIGNER_AGENT_SSH_KEYGEN_MISSING: a usable ssh-keygen.exe from Windows OpenSSH or Git for Windows is required to create the project-owned Designer Agent host key."
    }

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($sshKeygenPath in $sshKeygenCandidates) {
        Remove-Item -LiteralPath $privateKeyPath, $publicKeyPath -Force -ErrorAction SilentlyContinue
        $arguments = @("-q", "-t", "rsa", "-b", "2048", "-m", "PEM", "-N", (ConvertTo-NativeEmptyStringArgument ""), "-f", $privateKeyPath)
        $result = Invoke-NativeProcessAndWaitResult -FilePath $sshKeygenPath -Arguments $arguments -TimeoutSeconds 30
        if ($result.ExitCode -eq 0 -and (Test-Path -LiteralPath $privateKeyPath -PathType Leaf) -and (Test-Path -LiteralPath $publicKeyPath -PathType Leaf)) {
            return [pscustomobject]@{ privateKeyPath = $privateKeyPath; publicKeyPath = $publicKeyPath }
        }
        $failures.Add("$sshKeygenPath=$($result.ExitCode)") | Out-Null
    }
    Remove-Item -LiteralPath $privateKeyPath, $publicKeyPath -Force -ErrorAction SilentlyContinue
    throw "ITL_DESIGNER_AGENT_SSH_KEYGEN_FAILED: no trusted ssh-keygen candidate created the host key. Attempts: $($failures -join '; ')."
}

function Invoke-VanessaDesignerAgentClient {
    param(
        [string]$ExecutablePath,
        [hashtable]$Request,
        [int]$TimeoutSeconds = 180
    )

    if (-not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        throw "ITL_DESIGNER_AGENT_CLIENT_MISSING: $ExecutablePath"
    }
    $json = $Request | ConvertTo-Json -Compress -Depth 20
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $ExecutablePath
    $startInfo.Arguments = "designer-agent-safe-mode"
    $startInfo.WorkingDirectory = $script:ProjectRoot
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = Get-Utf8Encoding
    $startInfo.StandardErrorEncoding = Get-Utf8Encoding
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "ITL_DESIGNER_AGENT_CLIENT_START_FAILED"
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $stdinBytes = (Get-Utf8Encoding).GetBytes($json)
        $process.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
        $process.StandardInput.BaseStream.Flush()
        $process.StandardInput.Close()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $cleanup = Stop-NativeProcessForSafety -Process $process
            throw "ITL_DESIGNER_AGENT_CLIENT_TIMEOUT: stopped=$($cleanup.confirmed) error='$($cleanup.error)'"
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "ITL_DESIGNER_AGENT_CLIENT_FAILED: exitCode=$($process.ExitCode) error='$($stderr.Trim())'"
        }
        try {
            return ($stdout | ConvertFrom-Json)
        } catch {
            throw "ITL_DESIGNER_AGENT_CLIENT_RESULT_INVALID: $($_.Exception.Message)"
        }
    } finally {
        $process.Dispose()
    }
}

function Test-VanessaDesignerAgentSafeModeResult {
    param(
        [object]$Result,
        [string]$ExtensionName,
        [switch]$RequireYAxUnitProtectionsDisabled
    )

    if ($null -eq $Result -or -not [bool](Get-StateValue -State $Result -Name "success" -Default $false)) {
        return $false
    }
    $command = "config extensions properties get --extension $ExtensionName"
    $matches = @($Result.commands | Where-Object { [string]$_.command -ceq $command })
    if ($matches.Count -ne 1) {
        return $false
    }
    $serialized = $matches[0].messages | ConvertTo-Json -Compress -Depth 20
    if ($serialized -notmatch '(?i)"safe(?:-)?mode"\s*:\s*(?:false|"no")') {
        return $false
    }
    if ($RequireYAxUnitProtectionsDisabled -and
        $serialized -notmatch '(?i)"unsafe(?:-)?action(?:-)?protection"\s*:\s*(?:false|"no")') {
        return $false
    }
    return $true
}

function Stop-VanessaDesignerAgentOwnedProcess {
    param(
        [object]$Process,
        [DateTime]$ExpectedStartTime
    )

    # A launch-time opened handle remains bound to that process even after PID
    # reuse. Never replace it with a new process merely because the PID matches.
    if ($Process -is [Diagnostics.Process]) {
        try {
            if ($Process.HasExited) { return [pscustomobject]@{ confirmed=$true; error='' } }
            if ($Process.StartTime.ToFileTimeUtc() -ne $ExpectedStartTime.ToFileTimeUtc()) {
                return [pscustomobject]@{ confirmed=$false; error="PID $($Process.Id) start time changed; refusing to stop a foreign process." }
            }
            return (Stop-NativeProcessForSafety -Process $Process -UseOpenedProcess)
        } catch {
            return [pscustomobject]@{ confirmed=$false; error="PID $($Process.Id) opened identity could not be verified: $($_.Exception.Message)" }
        }
    }
    $current = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
    if ($null -eq $current) {
        return [pscustomobject]@{ confirmed = $true; error = "" }
    }
    try {
        if ($current.StartTime.ToFileTimeUtc() -ne $ExpectedStartTime.ToFileTimeUtc()) {
            return [pscustomobject]@{ confirmed = $false; error = "PID $($Process.Id) start time changed; refusing to stop a foreign process." }
        }
    } catch {
        return [pscustomobject]@{ confirmed = $false; error = "PID $($Process.Id) identity could not be verified: $($_.Exception.Message)" }
    }
    return (Stop-NativeProcessForSafety -Process $current)
}

function Read-VanessaDesignerAgentSafeLogTail {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue)) {
        return ""
    }
    try {
        return Protect-VanessaVerificationDiagnosticText -Text ((Get-Content -LiteralPath $Path -Tail 30 -ErrorAction Stop) -join " ") -MaxLength 2000
    } catch {
        return ""
    }
}

function Wait-VanessaDesignerAgentReady {
    param(
        [Parameter(Mandatory = $true)][object]$Process,
        [Parameter(Mandatory = $true)][DateTime]$ExpectedStartTime,
        [Parameter(Mandatory = $true)][int]$Port,
        [ValidateRange(0, 300)][int]$TimeoutSeconds = 30
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $current = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
        if ($null -eq $current) {
            $exitCode = $null
            try {
                if ($Process.HasExited) { $exitCode = [int]$Process.ExitCode }
            } catch {}
            $stopwatch.Stop()
            return [pscustomobject][ordered]@{
                ready = $false
                status = "exited"
                processAlive = $false
                exitCode = $exitCode
                ownerPids = @()
                elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                detail = "Designer Agent process exited before readiness."
            }
        }

        try {
            if ($current.StartTime.ToFileTimeUtc() -ne $ExpectedStartTime.ToFileTimeUtc()) {
                $stopwatch.Stop()
                return [pscustomobject][ordered]@{
                    ready = $false
                    status = "identity-changed"
                    processAlive = $false
                    exitCode = $null
                    ownerPids = @()
                    elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                    detail = "Designer Agent PID identity changed before readiness."
                }
            }
        } catch {
            $stopwatch.Stop()
            return [pscustomobject][ordered]@{
                ready = $false
                status = "identity-inspection-failed"
                processAlive = $true
                exitCode = $null
                ownerPids = @()
                elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                detail = "Designer Agent PID identity could not be verified: $($_.Exception.Message)"
            }
        }

        # The readiness loop is the retry budget: unknown keeps polling and is
        # never accepted or reported as a foreign owner.
        $ownership = Get-ItlTcpListenerOwnership -Port $Port
        if ($ownership.status -eq 'proven') {
            $ownerPids = @($ownership.owners)
            $stopwatch.Stop()
            if ($ownerPids.Count -eq 1 -and $ownerPids[0] -eq [int]$Process.Id) {
                return [pscustomobject][ordered]@{
                    ready = $true
                    status = "ready"
                    processAlive = $true
                    exitCode = $null
                    ownerPids = @($ownerPids)
                    elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                    detail = "Designer Agent owns the expected listener."
                }
            }
            return [pscustomobject][ordered]@{
                ready = $false
                status = "owner-mismatch"
                processAlive = $true
                exitCode = $null
                ownerPids = @($ownerPids)
                elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                detail = "Expected TCP port is not owned exclusively by the Designer Agent PID. $($ownership.diagnostic)"
            }
        }
        $lastUnknownOwnership = $(if ($ownership.status -eq 'unknown') { $ownership } else { $null })

        if ((Get-Date) -ge $deadline) { break }
        Start-Sleep -Milliseconds 500
    } while ($true)

    $stopwatch.Stop()
    if ($null -ne $lastUnknownOwnership) {
        return [pscustomobject][ordered]@{
            ready = $false
            status = "listener-inspection-failed"
            processAlive = $true
            exitCode = $null
            ownerPids = @()
            elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
            detail = "TCP listener ownership could not be verified: $($lastUnknownOwnership.diagnostic)"
        }
    }
    return [pscustomobject][ordered]@{
        ready = $false
        status = "timeout"
        processAlive = $true
        exitCode = $null
        ownerPids = @()
        elapsedSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
        detail = "Designer Agent stayed alive but did not open the expected TCP listener."
    }
}

function New-ProjectTestsDesignerCapability {
    param([object]$State, [string]$InfoBaseKind, [string]$InfoBasePath, [string]$ExtensionName,
        [object]$ContentProof, [Diagnostics.Process]$Process, [int]$Port, [string]$HostPublicKey)

    if (-not (Get-YAxUnitProjectTestsSafeModeOptIn)) {
        throw 'ITL_PROJECT_TESTS_OPT_IN_REQUIRED: pass -DisableProjectTestsSafeMode for the authorized task or enable yaxunit.testsDisableSafeMode in this project.'
    }
    Assert-YAxUnitProjectTestsName -Name $ExtensionName
    if ($ExtensionName -cne (Get-YAxUnitTestsExtensionName)) { throw 'ITL_PROJECT_TESTS_EXTENSION_NAME_INVALID: registered project name changed; repeat the original tooling synchronization.' }
    $context = [string][Environment]::GetEnvironmentVariable('ITL_EXECUTION_CONTEXT','Process')
    $contextKey = [string][Environment]::GetEnvironmentVariable('ITL_EXECUTION_CONTEXT_KEY','Process')
    if (-not $context -or -not $contextKey -or
        [string](Get-StateValue $ContentProof 'executionContextSha256' '') -cne (Get-StringSha256 $context)) {
        throw 'ITL_PROJECT_TESTS_EXECUTION_CONTEXT_REQUIRED: use the existing guarded YAxUnit synchronization owner; do not call Designer directly.'
    }
    $target = Get-OneCInfoBaseIdentity -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath
    $stateTarget = Get-OneCInfoBaseIdentity -InfoBaseKind $State.infoBaseKind -InfoBasePath $State.devBranchInfoBasePath
    if ([string]$target.key -cne [string]$stateTarget.key) { throw 'ITL_PROJECT_TESTS_BASE_INVALID: capability target differs from the branch infobase.' }
    $testsPath = Get-YAxUnitTestsPath
    [xml]$metadata = Read-Utf8Text -Path (Join-Path (Resolve-ProjectPath $testsPath) 'Configuration.xml')
    $name = $metadata.SelectSingleNode("/*[local-name()='MetaDataObject']/*[local-name()='Configuration']/*[local-name()='Properties']/*[local-name()='Name']")
    $source = Get-ConfigSourceFingerprint -ExportPath $testsPath
    if ($null -eq $name -or $name.InnerText -cne $ExtensionName -or
        [string]$source.fingerprint -cne [string](Get-StateValue $ContentProof 'sourceFingerprint' '') -or
        -not [string](Get-StateValue $ContentProof 'runtimeContentHash' '') -or
        (Get-StateValue $ContentProof 'unsafeActionProtection' $null) -isnot [bool]) {
        throw 'ITL_PROJECT_TESTS_CONTENT_PROOF_INVALID: registered source/content proof changed; repeat the original guarded tooling synchronization.'
    }
    $null = $Process.Handle
    if ($Process.HasExited) { throw 'ITL_PROJECT_TESTS_DESIGNER_OWNER_CHANGED: the owned Designer exited before capability creation.' }
    $settings = Get-OneCExecutionGuardSettings
    $helperRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../../..'))
    # Content receipts retain their versioned identity. The existing EXE wire
    # contract takes its SHA-256 digest, not the receipt format prefix.
    if ([string]$source.fingerprint -cnotmatch '^v2\|git-tree-sha256\|([a-f0-9]{64})$') {
        throw 'ITL_PROJECT_TESTS_CONTENT_PROOF_INVALID: unsupported source fingerprint; repeat through the current source owner.'
    }
    $wireSourceFingerprint = $Matches[1]
    $payload = [ordered]@{
        schemaVersion=1; operation='project-tests-safe-mode'; projectRoot=[string]$script:ProjectRoot; helperRoot=$helperRoot
        registeredName=$name.InnerText; extensionName=$ExtensionName; optIn=$true
        sourceFingerprint=$wireSourceFingerprint; runtimeContentHash=[string]$ContentProof.runtimeContentHash
        unsafeActionProtection=[bool]$ContentProof.unsafeActionProtection
        base=@{kind=$InfoBaseKind;path=$InfoBasePath}
        designer=@{pid=$Process.Id;started=([uint64]$Process.StartTime.ToFileTimeUtc()).ToString('x16');executable=$Process.MainModule.FileName}
        port=$Port;hostPublicKeySha256=(Get-StringSha256 $HostPublicKey.Trim());executionContextSha256=(Get-StringSha256 $context)
        guardRoot=$settings.root;guardRuntimeRoot=(Join-Path $helperRoot '.agents/skills/itl-remote-runner/scripts');guardPython=[string]$settings.python
    }
    $bytes = (Get-Utf8Encoding).GetBytes(($payload | ConvertTo-Json -Depth 8 -Compress))
    try { $keyBytes = [Convert]::FromBase64String($contextKey.Replace('-','+').Replace('_','/')) }
    catch { throw 'ITL_PROJECT_TESTS_EXECUTION_CONTEXT_KEY_INVALID' }
    if ($keyBytes.Length -ne 32) { throw 'ITL_PROJECT_TESTS_EXECUTION_CONTEXT_KEY_INVALID' }
    $mac = [Security.Cryptography.HMACSHA256]::new($keyBytes)
    try {
        [byte[]]$signedBytes = (Get-Utf8Encoding).GetBytes(('ITL_PROJECT_TESTS_SAFE_MODE_V1'+[char]0)) + $bytes
        $signature = ([BitConverter]::ToString($mac.ComputeHash($signedBytes))).Replace('-','').ToLowerInvariant()
        return @{payloadBase64=[Convert]::ToBase64String($bytes);signature=$signature}
    } finally { $mac.Dispose(); [Array]::Clear($keyBytes,0,$keyBytes.Length) }
}

function Set-VanessaMcpExtensionUnsafeMode {
    param(
        [object]$State,
        [ValidateSet("file", "server")][string]$InfoBaseKind,
        [string]$InfoBasePath,
        [string]$ExtensionName,
        [object]$Artifact,
        [string]$User = "",
        [string]$Password = "",
        [string]$Scope = "extension",
        [switch]$ReconcileYAxUnitProtections,
        [AllowNull()][object]$ProjectTestsContentProof = $null
    )

    if ($null -ne $ProjectTestsContentProof) {
        if ($ReconcileYAxUnitProtections) { throw 'ITL_PROJECT_TESTS_PROTECTION_CHANGE_FORBIDDEN' }
        Assert-YAxUnitProjectTestsName -Name $ExtensionName
        if (-not (Get-YAxUnitProjectTestsSafeModeOptIn) -or -not $env:ITL_EXECUTION_CONTEXT -or -not $env:ITL_EXECUTION_CONTEXT_KEY) {
            throw 'ITL_PROJECT_TESTS_EXECUTION_CONTEXT_REQUIRED: use the explicitly opted-in guarded project tooling owner.'
        }
    }
    $platformPath = Get-PlatformPath
    $key = Ensure-VanessaDesignerAgentHostKey -State $State
    $range = Get-VanessaDesignerAgentPortRange
    $leaseToken = New-ItlManagedPortLeaseToken
    $portFamily = "vanessa-designer-agent"
    $portKey = "$(Get-ItlBranchManagedPortKey -Family $portFamily -State $State)|scope=$Scope"
    $lease = Resolve-ItlManagedPortLease -Family $portFamily -Key $portKey -Start $range.start -End $range.end -State $State -Subject "Vanessa Designer Agent port" -LeaseToken $leaseToken
    $agentRoot = Get-VanessaDesignerAgentRuntimeRoot -State $State
    $logPath = New-TimestampedFilePath -Directory $agentRoot -Prefix "designer-agent-$Scope-" -Extension ".log"
    $infoBaseIdentity = Get-OneCInfoBaseIdentity -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath
    $platformVersion = ""
    try { $platformVersion = [string](Get-Item -LiteralPath $platformPath).VersionInfo.FileVersion } catch {}
    $process = $null
    $nativeOperationEvidence = [pscustomobject]@{ record = $null }
    $nativeRecord = $null
    $processStartTime = [DateTime]::MinValue
    $releaseLease = $true
    $operationSucceeded = $false
    try {
        $infoBaseArgs = New-InfobaseArgs -Kind $InfoBaseKind -Path $InfoBasePath -User "" -Password ""
        $arguments = @("DESIGNER") + $infoBaseArgs + @(
            "/DisableStartupMessages",
            "/DisableStartupDialogs",
            "/Out", $logPath,
            "/AgentMode",
            "/AgentPort", [string]$lease.port,
            "/AgentListenAddress", "127.0.0.1",
            "/AgentSSHHostKey", $key.privateKeyPath,
            "/AgentBaseDir", $agentRoot
        )
        Write-Host "Starting Designer Agent for Vanessa extension property reconciliation on 127.0.0.1:$($lease.port)."
        $launchPurpose = if ($null -ne $ProjectTestsContentProof) { 'project-tests-safe-mode' } else { "vanessa-designer-agent-safe-mode-$Scope" }
        $process = Start-OneCProcessBackground -FilePath $platformPath -Arguments $arguments -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath -Purpose $launchPurpose -NativeOperationEvidence $nativeOperationEvidence
        $nativeRecord = $nativeOperationEvidence.record
        $null = $process.Handle
        $processStartTime = $process.StartTime
        Set-ItlManagedPortAllocationStatus -Family $portFamily -Key $portKey -Status "running" -ProcessId $process.Id -LeaseToken $leaseToken
        $readiness = Wait-VanessaDesignerAgentReady -Process $process -ExpectedStartTime $processStartTime -Port ([int]$lease.port) -TimeoutSeconds 30
        if (-not $readiness.ready) {
            $code = switch ([string]$readiness.status) {
                "exited" { "ITL_DESIGNER_AGENT_EXITED" }
                "identity-changed" { "ITL_DESIGNER_AGENT_IDENTITY_CHANGED" }
                "identity-inspection-failed" { "ITL_DESIGNER_AGENT_IDENTITY_INSPECTION_FAILED" }
                "owner-mismatch" { "ITL_DESIGNER_AGENT_PORT_OWNER_MISMATCH" }
                "listener-inspection-failed" { "ITL_DESIGNER_AGENT_LISTENER_INSPECTION_FAILED" }
                default { "ITL_DESIGNER_AGENT_NOT_READY" }
            }
            $exitCode = if ($null -eq $readiness.exitCode) { "unknown" } else { [string]$readiness.exitCode }
            $ownerPids = if (@($readiness.ownerPids).Count -gt 0) { @($readiness.ownerPids) -join "," } else { "none" }
            $logTail = Read-VanessaDesignerAgentSafeLogTail -Path $logPath
            throw "${code}: extension='$ExtensionName' scope='$Scope' infoBaseKind='$InfoBaseKind' infoBaseKey='$($infoBaseIdentity.key)' platformVersion='$platformVersion' pid=$($process.Id) processAlive=$($readiness.processAlive) exitCode=$exitCode port=$($lease.port) ownerPids=$ownerPids elapsedSeconds=$($readiness.elapsedSeconds) log='$logPath' detail='$($readiness.detail)' logTail='$logTail'"
        }

        $clientPath = Get-ItlOnDemandMcpExecutablePath
        $propertyCommand = "config extensions properties set --extension $ExtensionName --safe-mode no"
        if ($ReconcileYAxUnitProtections) {
            $propertyCommand += " --unsafe-action-protection no"
        }
        $commands = @(
            "common connect-ib",
            $propertyCommand,
            "config extensions properties get --extension $ExtensionName",
            "common disconnect-ib",
            "common shutdown"
        )
        $request = @{
            host = "127.0.0.1"
            port = [int]$lease.port
            username = $User
            password = $Password
            hostPublicKey = [string](Read-Utf8Text -Path $key.publicKeyPath)
            commands = $commands
            connectTimeoutSeconds = 30
            commandTimeoutSeconds = 120
        }
        if ($null -ne $ProjectTestsContentProof) {
            $request.Remove('commands')
            $request['projectTestsCapability'] = New-ProjectTestsDesignerCapability -State $State -InfoBaseKind $InfoBaseKind -InfoBasePath $InfoBasePath `
                -ExtensionName $ExtensionName -ContentProof $ProjectTestsContentProof -Process $process -Port ([int]$lease.port) -HostPublicKey ([string]$request.hostPublicKey)
        }
        $result = Invoke-VanessaDesignerAgentClient -ExecutablePath $clientPath -Request $request
        if (-not (Test-VanessaDesignerAgentSafeModeResult -Result $result -ExtensionName $ExtensionName -RequireYAxUnitProtectionsDisabled:$ReconcileYAxUnitProtections)) {
            throw "ITL_DESIGNER_AGENT_SAFE_MODE_VERIFY_FAILED: extension '$ExtensionName' runtime properties were not proven in '$InfoBasePath'."
        }
        if (-not (Wait-ItlOnDemandProcessExit -ProcessId $process.Id -TimeoutSeconds 30)) {
            throw "ITL_DESIGNER_AGENT_SHUTDOWN_FAILED: Designer Agent PID $($process.Id) did not exit after common shutdown."
        }
        $operationSucceeded = $true
        return [pscustomobject][ordered]@{
            verifiedAt = (Get-Date).ToString("o")
            extensionName = $ExtensionName
            infoBaseKind = $InfoBaseKind
            infoBasePath = $InfoBasePath
            infoBaseKey = [string]$infoBaseIdentity.key
            platformVersion = $platformVersion
            artifactSha256 = [string]$Artifact.sha256
            safeMode = $false
            unsafeActionProtection = $(if ($ReconcileYAxUnitProtections) { $false } else { $null })
            facadeSha256 = $(if ($null -ne $ProjectTestsContentProof) { (Get-FileHash -LiteralPath $clientPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' })
        }
    } finally {
        $cleanup = $null
        if ($null -ne $process) {
            $cleanup = Stop-VanessaDesignerAgentOwnedProcess -Process $process -ExpectedStartTime $processStartTime
            if (-not $cleanup.confirmed) {
                $releaseLease = $false
            }
            Confirm-OneCNativeOperationRelease -Record $nativeRecord `
                -LauncherExited ([bool]$cleanup.confirmed) `
                -OwnedProcessesReleased ([bool]$cleanup.confirmed) `
                -Evidence $(if ($cleanup.confirmed) { 'designer-agent-owned-process-release' } else { '' })
            Complete-OneCNativeOperationOutcome -Record $nativeRecord -Status $(if ($operationSucceeded -and $cleanup.confirmed) { 'succeeded' } else { 'failed' })
        }
        if ($releaseLease) {
            Release-ItlManagedPortAllocation -Family $portFamily -Key $portKey -LeaseToken $leaseToken
        } else {
            throw "ITL_DESIGNER_AGENT_CLEANUP_UNCONFIRMED: $($cleanup.error) The managed port lease was retained."
        }
    }
}

function Test-VanessaMcpSafeModeProofMatchesState {
    param([object]$State)

    $proof = Get-StateValue -State $State -Name "vanessaMcpSafeModeProof" -Default $null
    $generation = [string](Get-StateValue -State $State -Name "toolingInfoBaseGeneration" -Default "")
    if (-not $generation -or (Get-StateValue -State $proof -Name "schemaVersion" -Default 0) -ne 3 -or
        [string](Get-StateValue -State $proof -Name "targetInfoBaseGeneration" -Default "") -cne $generation) { return $false }
    if (-not [string](Get-StateValue $proof "clientRuntimeHash" "") -or -not [string](Get-StateValue $proof "vaRuntimeHash" "")) { return $false }
    $clientProof = Get-StateValue -State $proof -Name "clientMcp" -Default $null
    $vaProof = Get-StateValue -State $proof -Name "vaExtension" -Default $null
    if ($null -eq $proof -or $null -eq $clientProof -or $null -eq $vaProof -or
        [bool](Get-StateValue -State $clientProof -Name "safeMode" -Default $true) -or
        [bool](Get-StateValue -State $vaProof -Name "safeMode" -Default $true)) {
        return $false
    }
    try {
        $serviceIdentity = Get-OneCInfoBaseIdentity `
            -InfoBaseKind ([string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseKind" -Default "file")) `
            -InfoBasePath ([string](Get-StateValue -State $State -Name "vanessaServiceInfoBasePath" -Default ""))
        $targetIdentity = Get-OneCInfoBaseIdentity `
            -InfoBaseKind ([string](Get-StateValue -State $State -Name "infoBaseKind" -Default "")) `
            -InfoBasePath ([string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default ""))
    } catch {
        return $false
    }
    return (
        [string](Get-StateValue -State $proof -Name "serviceInfoBaseGeneration" -Default "") -ceq [string](Get-StateValue -State $State -Name "vanessaServiceInfoBaseGeneration" -Default "") -and
        [string](Get-StateValue -State $clientProof -Name "extensionName" -Default "") -ceq "client_mcp" -and
        [string](Get-StateValue -State $clientProof -Name "infoBaseKey" -Default "") -ceq [string]$serviceIdentity.key -and
        [string](Get-StateValue -State $clientProof -Name "artifactSha256" -Default "") -ceq [string](Get-StateValue -State $State -Name "vanessaMcpClientMcpSha256" -Default "") -and
        [string](Get-StateValue -State $vaProof -Name "extensionName" -Default "") -ceq "VAExtension" -and
        [string](Get-StateValue -State $vaProof -Name "infoBaseKey" -Default "") -ceq [string]$targetIdentity.key -and
        [string](Get-StateValue -State $vaProof -Name "artifactSha256" -Default "") -ceq [string](Get-StateValue -State $State -Name "vanessaMcpVaExtensionSha256" -Default "")
    )
}

function Install-VanessaMcp {
    param([object]$ServiceInfoBase)

    Write-Section "Install Vanessa UI MCP"

    $state = Read-CurrentDevBranchStateForVanessaMcp -Operation "install-vanessa-mcp"
    $state = Ensure-DevBranchToolingGeneration -State $state
    $runtime = Get-VanessaMcpRuntimeInfo -State $state
    if ($runtime.processAlive) {
        throw "Stop Vanessa UI MCP for this branch before reinstalling MCP extensions. PID: $($runtime.pid)"
    }
    if ($null -eq $ServiceInfoBase) { $ServiceInfoBase = Ensure-VanessaServiceInfoBase -State $state }
    $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")

    $vanessa = Ensure-VanessaAutomationReady

    $artifactsByKey = @{}
    foreach ($artifact in Install-VanessaMcpArtifacts) {
        $artifactsByKey[[string]$artifact.key] = $artifact
    }
    $clientArtifact = $artifactsByKey["clientMcp"]
    $vaExtensionArtifact = $artifactsByKey["vaExtension"]

    Stop-DevBranchRuntimeBeforeInfobaseMutation -State $state -Reason "Vanessa UI MCP extension installation"
    Update-DevBranchState -State $state -Updates @{ vanessaMcpSafeModeProof = $null }
    $clientLog = Install-VanessaMcpExtensionCfe `
        -State $state `
        -CfePath $clientArtifact.path `
        -ExtensionName "client_mcp" `
        -InfoBaseKind $serviceInfoBase.kind `
        -InfoBasePath $serviceInfoBase.path `
        -User $serviceInfoBase.user `
        -Password $serviceInfoBase.password
    $vaExtensionLog = Install-VanessaMcpExtensionCfe `
        -State $state `
        -CfePath $vaExtensionArtifact.path `
        -ExtensionName "VAExtension" `
        -InfoBaseKind ([string]$state.infoBaseKind) `
        -InfoBasePath ([string]$state.devBranchInfoBasePath) `
        -User ([string](Get-EnvValue -Name "IB_USER")) `
        -Password ([string](Get-EnvValue -Name "IB_PASSWORD"))

    $confirmExtension = 'client_mcp'
    try {
    $clientSafeModeProof = Set-VanessaMcpExtensionUnsafeMode `
        -State $state `
        -InfoBaseKind $serviceInfoBase.kind `
        -InfoBasePath $serviceInfoBase.path `
        -ExtensionName "client_mcp" `
        -Artifact $clientArtifact `
        -User $serviceInfoBase.user `
        -Password $serviceInfoBase.password `
        -Scope "service-client-mcp"
    $confirmExtension = 'VAExtension'
    $vaSafeModeProof = Set-VanessaMcpExtensionUnsafeMode `
        -State $state `
        -InfoBaseKind ([string]$state.infoBaseKind) `
        -InfoBasePath ([string]$state.devBranchInfoBasePath) `
        -ExtensionName "VAExtension" `
        -Artifact $vaExtensionArtifact `
        -User ([string](Get-EnvValue -Name "IB_USER")) `
        -Password ([string](Get-EnvValue -Name "IB_PASSWORD")) `
        -Scope "target-va-extension"
    $serviceState = [pscustomobject]@{ infoBaseKind = $serviceInfoBase.kind; devBranchInfoBasePath = $serviceInfoBase.path }
    $confirmExtension = 'client_mcp'
    $clientRuntime = @(Get-ToolingRuntimeExtensions -State $serviceState -Names @("client_mcp") -User $serviceInfoBase.user -Password $serviceInfoBase.password)[0]
    Assert-ToolingRuntimeExtensionReady -Runtime $clientRuntime -Name "client_mcp" -RequireUnsafeMode
    $confirmExtension = 'VAExtension'
    $vaRuntime = @(Get-ToolingRuntimeExtensions -State $state -Names @("VAExtension"))[0]
    Assert-ToolingRuntimeExtensionReady -Runtime $vaRuntime -Name "VAExtension" -RequireUnsafeMode
    } catch {
        $_.Exception.Data['ItlVanessaInstallExtension'] = $confirmExtension
        $_.Exception.Data['ItlCheckedLoadFailure'] = [pscustomobject]@{
            stage='confirm-cfe'; logPath=[string]$script:LastLogPath
            primaryMessage=[string]$_.Exception.Message; rollback='not-performed'
        }
        throw
    }
    $safeModeProof = [pscustomobject][ordered]@{
        schemaVersion = 3
        targetInfoBaseGeneration = [string]$state.toolingInfoBaseGeneration
        clientRuntimeHash = [string]$clientRuntime.contentHash
        vaRuntimeHash = [string]$vaRuntime.contentHash
        serviceInfoBaseGeneration = [string](Get-StateValue -State $state -Name "vanessaServiceInfoBaseGeneration" -Default "")
        clientMcpSafeMode = $false
        vaExtensionSafeMode = $false
        clientMcp = $clientSafeModeProof
        vaExtension = $vaSafeModeProof
    }

    Update-DevBranchState -State $state -Updates @{
        vanessaMcpClientMcpCfePath = $clientArtifact.path
        vanessaMcpClientMcpVersion = $clientArtifact.version
        vanessaMcpClientMcpSha256 = $clientArtifact.sha256
        vanessaMcpVaExtensionCfePath = $vaExtensionArtifact.path
        vanessaMcpVaExtensionVersion = $vaExtensionArtifact.version
        vanessaMcpVaExtensionSha256 = $vaExtensionArtifact.sha256
        vanessaMcpInstalledAt = (Get-Date).ToString("o")
        vanessaMcpClientMcpInstallLogPath = $clientLog
        vanessaMcpVaExtensionInstallLogPath = $vaExtensionLog
        vanessaMcpSafeModeProof = $safeModeProof
        toolingMutationId = [guid]::NewGuid().ToString("N")
        toolingMutationAt = (Get-Date).ToString("o")
    }

    Write-Host "client_mcp installed in Vanessa TestManager service infobase: $($serviceInfoBase.path)"
    Write-Host "VAExtension installed in TestClient target infobase: $($state.devBranchInfoBasePath)"
    Write-Host "client_mcp CFE: $($clientArtifact.path)"
    Write-Host "VAExtension CFE: $($vaExtensionArtifact.path)"
    Write-Host "Last 1C log: $script:LastLogPath"
}

function Get-VanessaTargetProbeScope {
    param([object]$State)

    # Used only within one preparation. The loaded identity binds both
    # generations, branch base and checked configuration/extension content.
    if (([string](Get-StateValue $State 'enterpriseNormalizationStatus' '') -cne 'passed' -and -not (Test-ItlDirectBaseWorkplace -State $State)) -or
        -not [string](Get-StateValue $State 'vanessaServiceInfoBaseGeneration' '') -or
        -not (Test-VanessaMcpSafeModeProofMatchesState -State $State)) { return '' }
    $scope = [ordered]@{
        loaded = Get-VerificationLoadedBaseIdentity -State $State
        branch = Get-StateValue $State 'devBranchName' ''
        mutation = Get-StateValue $State 'toolingMutationId' ''
        proof = Get-StateValue $State 'vanessaMcpSafeModeProof' $null
        user = Get-EnvValue -Name 'IB_USER'
    }
    return Get-StringSha256 -Value ($scope | ConvertTo-Json -Compress -Depth 8)
}

function Ensure-VanessaMcpInstalled {
    param([object]$State, [object]$ServiceAdmissionPlan = $null, [ref]$PreparedServiceInfoBase,
        [hashtable]$VanessaTargetProbe)

    $candidate = $null
    if ($null -ne $VanessaTargetProbe) {
        $candidate = $VanessaTargetProbe['observation']
        $VanessaTargetProbe.Clear()
    }

    $State = Ensure-DevBranchToolingGeneration -State $State
    $serviceInfoBase = Ensure-VanessaServiceInfoBase -State $State -AdmissionPlan $ServiceAdmissionPlan
    if ($null -ne $PreparedServiceInfoBase) { $PreparedServiceInfoBase.Value = $serviceInfoBase }
    $State = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")

    $pinned = @{}
    foreach ($artifact in Install-VanessaMcpArtifacts) { $pinned[[string]$artifact.key] = $artifact }
    $clientPath = Get-StateValue -State $State -Name "vanessaMcpClientMcpCfePath" -Default ""
    $vaExtensionPath = Get-StateValue -State $State -Name "vanessaMcpVaExtensionCfePath" -Default ""
    if ($clientPath -and $vaExtensionPath -and
        [string]$pinned.clientMcp.sha256 -ceq [string](Get-StateValue $State "vanessaMcpClientMcpSha256" "") -and
        [string]$pinned.vaExtension.sha256 -ceq [string](Get-StateValue $State "vanessaMcpVaExtensionSha256" "") -and
        (Test-Path -LiteralPath $clientPath -PathType Leaf -ErrorAction SilentlyContinue) -and
        (Test-Path -LiteralPath $vaExtensionPath -PathType Leaf -ErrorAction SilentlyContinue) -and
        (Test-VanessaMcpSafeModeProofMatchesState -State $State)) {
        $serviceState = [pscustomobject]@{ infoBaseKind = $serviceInfoBase.kind; devBranchInfoBasePath = $serviceInfoBase.path }
        $clientRuntime = @(Get-ToolingRuntimeExtensions -State $serviceState -Names @("client_mcp") -User $serviceInfoBase.user -Password $serviceInfoBase.password)[0]
        if ($null -ne $candidate -and $candidate.scope -and
            -not (Get-StateValue $serviceInfoBase 'created' $true) -and
            -not (Get-StateValue $serviceInfoBase 'restored' $true) -and
            [string](Get-StateValue $serviceInfoBase 'generation' '') -ceq [string](Get-StateValue $State 'vanessaServiceInfoBaseGeneration' '') -and
            $candidate.scope -ceq (Get-VanessaTargetProbeScope -State $State)) {
            $vaRuntime = $candidate.runtime
        } else {
            $vaRuntime = @(Get-ToolingRuntimeExtensions -State $State -Names @("VAExtension"))[0]
        }
        $proof = $State.vanessaMcpSafeModeProof
        if ((Test-ToolingRuntimeExtensionReady -Runtime $clientRuntime -Name "client_mcp" -ExpectedHash ([string](Get-StateValue $proof "clientRuntimeHash" "")) -RequireUnsafeMode) -and
            (Test-ToolingRuntimeExtensionReady -Runtime $vaRuntime -Name "VAExtension" -ExpectedHash ([string](Get-StateValue $proof "vaRuntimeHash" "")) -RequireUnsafeMode)) {
            return $State
        }
    }

    Write-Host "Vanessa UI MCP dependencies are not installed for this branch; installing them now."
    Install-VanessaMcp -ServiceInfoBase $serviceInfoBase
    return Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
}

function Wait-VanessaMcpPort {
    param(
        [int]$Port,
        [int]$TimeoutSeconds = 30,
        [AllowNull()][object]$FocusGuard = $null,
        # The launched backend. Once it has exited nothing can open the port,
        # so the wait ends instead of spending the rest of its budget.
        [AllowNull()][object]$Process = $null
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Invoke-OneCLaunchFocusReturn -Guard $FocusGuard | Out-Null
        if (Test-TcpPortOpen -Port $Port -TimeoutMilliseconds 250) {
            Invoke-OneCLaunchFocusReturn -Guard $FocusGuard | Out-Null
            return $true
        }
        if (Test-VanessaLaunchedProcessExited -Process $Process) { return $false }
        Start-Sleep -Milliseconds $(if ($null -ne $FocusGuard) { 200 } else { 500 })
    }

    return $false
}

# Only a confirmed exit counts; a missing or unreadable process stays "running"
# so callers keep their existing wait.
function Test-VanessaLaunchedProcessExited {
    param([AllowNull()][object]$Process)

    if ($null -eq $Process) { return $false }
    try {
        if ($Process -is [Diagnostics.Process]) { $Process.Refresh() }
        return [bool]$Process.HasExited
    } catch { return $false }
}

# 1C writes this line to /Out and exits when it cannot verify the configuration
# of the infobase it is opening, before any configuration code runs. PM5 saw it
# on 2026-11-07..18; a repeated launch usually opened the same infobase.
function Test-OneCConfigurationSignatureFailureLog {
    param([AllowEmptyString()][string]$LogPath)

    if ([string]::IsNullOrWhiteSpace($LogPath) -or -not (Test-Path -LiteralPath $LogPath -PathType Leaf)) { return $false }
    try { $text = Read-Utf8Text -Path $LogPath } catch { return $false }
    $first = @(([string]$text) -split "`r?`n" | ForEach-Object { $_.Trim().TrimStart([char]0xFEFF).Trim() } | Where-Object { $_ }) | Select-Object -First 1
    return ($null -ne $first -and $first.StartsWith('Цифровая подпись конфигурации неверна', [StringComparison]::OrdinalIgnoreCase))
}

function Get-OneCConfigurationSignatureFailureMessage {
    param([string]$InfoBasePath, [string]$LogPath, [int]$Attempts)

    return "ONEC_CONFIGURATION_SIGNATURE_INVALID: 1C could not open infobase '$InfoBasePath': the configuration digital signature is invalid (log '$LogPath'; attempts=$Attempts). Nothing ran in that infobase. If its files were copied or replaced while a 1C process held them, recreate the infobase through its owner; then repeat the original command."
}

# One automatic repeat of a 1C launch (TESTMANAGER, tooling probe) refused with an
# invalid configuration signature. The refusal precedes all configuration code, so
# the repeat cannot duplicate work; any other failure is returned unchanged.
function Invoke-OneCLaunchWithSignatureRetry {
    param(
        [Parameter(Mandatory = $true)][string]$InfoBasePath,
        [Parameter(Mandatory = $true)][scriptblock]$Launch,
        [scriptblock]$BeforeRetry = $null,
        [ValidateRange(0, 60)][int]$RetryDelaySeconds = 5
    )

    for ($attempt = 1; ; $attempt++) {
        $previousLog = [string]$script:LastLogPath
        $failure = $null
        $launchResult = $null
        try { $launchResult = & $Launch } catch { $failure = $_ }
        $attemptLog = [string]$script:LastLogPath
        $signatureFailure = $attemptLog -cne $previousLog -and (Test-OneCConfigurationSignatureFailureLog -LogPath $attemptLog)
        if (-not $signatureFailure) {
            if ($null -ne $failure) { throw $failure }
            return $launchResult
        }
        if ($attempt -ge 2) {
            Set-RunFailureContext -Category 'infobase-readiness'
            throw (Get-OneCConfigurationSignatureFailureMessage -InfoBasePath $InfoBasePath -LogPath $attemptLog -Attempts $attempt)
        }
        Write-Host "[WARN] ONEC_CONFIGURATION_SIGNATURE_INVALID: 1C refused infobase '$InfoBasePath' before running anything (log '$attemptLog'); repeating the launch once in ${RetryDelaySeconds}s."
        if ($null -ne $BeforeRetry) { & $BeforeRetry }
        if ($RetryDelaySeconds -gt 0) { Start-Sleep -Seconds $RetryDelaySeconds }
    }
}

function Write-VanessaMcpKiloConfig {
    param([object]$State)

    $safeName = Get-StateValue -State $State -Name "safeDevBranchName" -Default (ConvertTo-SafeName (Get-StateValue -State $State -Name "devBranchName" -Default "dev-branch"))
    $devBranchName = Get-StateValue -State $State -Name "devBranchName" -Default $safeName
    $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "vanessaMcpPort" -Default 0)
    $url = Get-StateValue -State $State -Name "vanessaMcpUrl" -Default $(if ($port -gt 0) { Get-VanessaMcpUrl -Port $port } else { "" })
    if (-not $url) {
        return
    }

    $path = Join-Path $script:ProjectRoot ".kilo\kilo.json"
    $config = [ordered]@{}
    if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
        $current = Read-Utf8Text -Path $path | ConvertFrom-Json
        $config = ConvertTo-Vibecoding1cMcpHashtable -Object $current
    }

    $mcp = [ordered]@{}
    if ($config.Contains("mcp")) {
        $mcp = ConvertTo-Vibecoding1cMcpHashtable -Object $config["mcp"]
    }

    foreach ($key in @($mcp.Keys)) {
        $entry = $mcp[$key]
        $managedBy = [string](Get-Vibecoding1cMcpObjectValue -Object $entry -Name "managedBy" -Default "")
        if (@("vanessa-mcp", "vanessa-ui-mcp") -contains $managedBy) {
            $mcp.Remove($key)
        }
    }

    $serverName = "VanessaUi-$safeName"
    $mcp[$serverName] = [ordered]@{
        type = "remote"
        url = $url
        enabled = $true
        timeout = 120000
        managedBy = "vanessa-ui-mcp"
        family = "vanessa-ui"
        scope = "branch"
        devBranchName = $devBranchName
        safeDevBranchName = $safeName
    }

    $config["mcp"] = $mcp
    Write-Vibecoding1cMcpJsonFile -Path $path -Value $config
    Write-Host "Kilo Vanessa UI MCP config: $path"
    Write-Host "If Kilo Code does not show this MCP server immediately, reload or restart Kilo Code so it rereads .kilo/kilo.json."
}

function Write-VanessaMcpClientConfig {
    param([object]$State)

    if (Get-Command -Name Write-ItlBranchMcpClientConfig -ErrorAction SilentlyContinue) {
        Write-ItlBranchMcpClientConfig -State $State
        return
    }

    Write-VanessaMcpKiloConfig -State $State
}

function Write-VanessaMcpStatusLines {
    param(
        [object]$State,
        [string]$Indent = ""
    )

    $runtime = Get-VanessaMcpRuntimeInfo -State $State
    $installedAt = Get-StateValue -State $State -Name "vanessaMcpInstalledAt" -Default ""
    $status = Get-StateValue -State $State -Name "vanessaMcpStatus" -Default ""
    if (-not $installedAt -and -not $status -and $runtime.port -le 0) {
        Write-Host "${Indent}Vanessa UI MCP: stopped (on-demand)"
        return
    }

    Write-Host "${Indent}Vanessa UI MCP: $($runtime.status)"
    if ($runtime.port -gt 0) {
        Write-Host "${Indent}Vanessa UI MCP port: $($runtime.port)"
        Write-Host "${Indent}Vanessa UI MCP URL: $($runtime.url)"
    }
    if ($runtime.pid -gt 0) {
        Write-Host "${Indent}Vanessa UI MCP PID: $($runtime.pid)"
    }
    $logPath = Get-StateValue -State $State -Name "vanessaMcpLogPath" -Default ""
    if ($logPath) {
        Write-Host "${Indent}Vanessa UI MCP log: $logPath"
    }
    if ($installedAt) {
        Write-Host "${Indent}Vanessa UI MCP installed: $installedAt"
    }
    $errorMessage = Get-StateValue -State $State -Name "vanessaMcpError" -Default ""
    if ($errorMessage) {
        Write-Host "${Indent}Vanessa UI MCP error: $errorMessage"
    }
}

function Stop-VanessaMcpForState {
    param(
        [object]$State,
        [switch]$Quiet,
        [switch]$SkipClientConfig
    )

    $runtime = Get-VanessaMcpRuntimeInfo -State $State
    $oneCProcesses = @(Get-OneCProcessInfo -RequireSuccess)
    $updates = @{
        vanessaMcpPid = ""
        vanessaMcpProcessStartTime = ""
        vanessaMcpExecutablePath = ""
        vanessaMcpCommandLineIdentity = ""
        vanessaMcpInfoBasePath = ""
        vanessaMcpStatus = "stopped"
        vanessaMcpStoppedAt = (Get-Date).ToString("o")
        vanessaMcpUpdatedAt = (Get-Date).ToString("o")
    }

    if ($runtime.processAlive) {
        $processInfo = @($oneCProcesses | Where-Object { [int]$_.processId -eq [int]$runtime.pid } | Select-Object -First 1)
        if ($processInfo.Count -ne 1 -or -not (Test-VanessaMcpProcessBelongsToState -ProcessInfo $processInfo[0] -State $State)) {
            throw "ITL_LEGACY_MCP_OWNERSHIP_MISMATCH: refusing to stop unverified Vanessa UI PID $($runtime.pid); PID, start time, executable, command line, infobase, and port must all match durable state."
        }
        if (-not $Quiet) {
            Write-Host "Stopping Vanessa UI MCP process: PID $($runtime.pid)"
        }
        Stop-Process -Id $runtime.pid -Force -ErrorAction Stop
        $deadline = (Get-Date).AddSeconds(5)
        do {
            Start-Sleep -Milliseconds 200
            $processStillAlive = $null -ne (Get-Process -Id $runtime.pid -ErrorAction SilentlyContinue)
            $portStillOpen = Test-TcpPortOpen -Port ([int]$runtime.port)
        } while (($processStillAlive -or $portStillOpen) -and (Get-Date) -lt $deadline)
        $postStopProcesses = @(Get-OneCProcessInfo -RequireSuccess)
        if (@($postStopProcesses | Where-Object { [int]$_.processId -eq [int]$runtime.pid }).Count -gt 0) {
            $processStillAlive = $true
        }
        if ($processStillAlive -or $portStillOpen) {
            throw "ITL_LEGACY_MCP_STOP_FAILED: Vanessa UI PID $($runtime.pid) or port $($runtime.port) is still active; state and port lease were preserved."
        }
        Set-ItlManagedPortAllocationStatus -Family "vanessa-mcp" -Key (Get-ItlBranchManagedPortKey -Family "vanessa-mcp" -State $State) -Status "stopped" -LeaseToken ([string](Get-StateValue -State $State -Name "vanessaMcpPortLeaseToken" -Default ""))
        Update-DevBranchState -State $State -Updates $updates
        $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
        if (-not $SkipClientConfig) {
            Write-VanessaMcpClientConfig -State $state
        }
        return $true
    }

    if ($runtime.portOpen) {
        throw "ITL_LEGACY_MCP_OWNERSHIP_MISMATCH: Vanessa UI state PID $($runtime.pid) is not alive, but port $($runtime.port) is open; state and port lease were preserved."
    }

    Set-ItlManagedPortAllocationStatus -Family "vanessa-mcp" -Key (Get-ItlBranchManagedPortKey -Family "vanessa-mcp" -State $State) -Status "stopped" -LeaseToken ([string](Get-StateValue -State $State -Name "vanessaMcpPortLeaseToken" -Default ""))
    Update-DevBranchState -State $State -Updates $updates
    $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
    if (-not $SkipClientConfig) {
        Write-VanessaMcpClientConfig -State $state
    }
    if (-not $Quiet) {
        Write-Host "Vanessa UI MCP is not running for this branch."
    }
    return $false
}
