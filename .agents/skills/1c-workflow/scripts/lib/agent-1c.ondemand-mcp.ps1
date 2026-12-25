function Get-ItlOnDemandMcpWorkflowRoot {
    $projectWorkflowRoot = Join-Path $script:ProjectRoot ".agents\skills\1c-workflow"
    $projectHelperPath = Join-Path $projectWorkflowRoot "scripts\agent-1c.ps1"
    if (Test-Path -LiteralPath $projectHelperPath -PathType Leaf) {
        return (Resolve-Agent1cFullPath -Path $projectWorkflowRoot)
    }

    $currentWorkflowRoot = Split-Path -Parent $script:Agent1cScriptRoot
    $currentHelperPath = Join-Path $currentWorkflowRoot "scripts\agent-1c.ps1"
    if (-not (Test-Path -LiteralPath $currentHelperPath -PathType Leaf)) {
        throw "ITL on-demand MCP workflow helper was not found in the project or current package. Project: $projectHelperPath. Current: $currentHelperPath"
    }
    return (Resolve-Agent1cFullPath -Path $currentWorkflowRoot)
}

function Get-ItlOnDemandMcpAssetRoot {
    return (Join-Path (Get-ItlOnDemandMcpWorkflowRoot) "assets\ondemand-mcp")
}

function Get-ItlOnDemandMcpCompatibility {
    param([AllowNull()][object]$Plan = $null)
    $path = Join-Path (Get-ItlOnDemandMcpAssetRoot) "compatibility.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "ITL on-demand MCP compatibility manifest was not found: $path"
    }
    $manifest = ConvertTo-Agent1cHashtable -Object (Read-Utf8Text -Path $path | ConvertFrom-Json)
    if ($null -eq $Plan) { $Plan = Get-WorkflowDependencyPlan }
    $hotfixes = ConvertTo-Agent1cHashtable -Object (Get-ConfigValueFromObject $plan.manifest 'hotfixes' $null)
    foreach ($id in @($hotfixes.Keys)) {
        if (@($plan.blocked | Where-Object { $_.component -eq $id }).Count -gt 0) { continue }
        $replacement = Get-ConfigValueFromObject $hotfixes[$id] 'compatibility' $null
        if ($null -ne $replacement) {
            $merged = Merge-WorkflowManagedDependencyLockValue -Current $manifest -Template $replacement
            $manifest = $merged.value
        }
    }
    return [pscustomobject]$manifest
}

function Sync-ItlOnDemandMcpDependencyLock {
    $entry = Get-WorkflowDependencyEntry -Name itlOndemandMcp
    $compatibility = Get-ItlOnDemandMcpCompatibility
    if ($null -eq $entry -or [string]$entry.version -cne [string]$compatibility.facadeVersion) {
        throw 'ITL_ONDEMAND_TEMPLATE_COMPATIBILITY_MISMATCH: the selected facade and compatibility manifest disagree. Run update-workflow with a complete compatible selection.'
    }
    Update-DependencyLockEntry -Name itlOndemandMcp -Values (ConvertTo-Agent1cHashtable -Object $entry)
    return $true
}

function Get-ItlOnDemandCatalogCanonicalSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    $text = [System.IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding $false))
    $normalized = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($normalized)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-ItlOnDemandMcpFamilyDefinition {
    param([ValidateSet("roctup", "vanessa-ui")][string]$Family, [AllowNull()][object]$Plan = $null)

    if ($null -eq $Plan) { $Plan = Get-WorkflowDependencyPlan }

    if ($Family -eq 'roctup') {
        [void](Get-WorkflowDependencyEntry -Name roctupMcpToolkit -Plan $Plan)
    } else {
        [void](Get-WorkflowDependencyEntry -Name vanessaAutomation -Plan $Plan)
        [void](Get-WorkflowDependencyEntry -Name vanessaMcp -Plan $Plan)
    }
    $manifest = Get-ItlOnDemandMcpCompatibility -Plan $Plan
    $definition = Get-ConfigValueFromObject -Object $manifest -Path "families.$Family" -Default $null
    if ($null -eq $definition) {
        throw "ITL on-demand MCP family '$Family' is absent from compatibility.json."
    }
    $hotfixCatalog = Get-WorkflowHotfixCatalog -Family $Family -Plan $Plan
    if ($null -ne $hotfixCatalog) {
        $catalogRoot = Get-ItlSharedArtifactDirectory -Family mcp-catalog -Version $Family -Sha256 ([string]$definition.catalogSha256)
        $catalogPath = Join-Path $catalogRoot 'catalog.json'
        if (-not (Test-Path -LiteralPath $catalogPath -PathType Leaf)) {
            Write-Utf8TextAtomic -Path $catalogPath -Value $hotfixCatalog.text
        }
    } else {
        $catalogPath = Join-Path (Get-ItlOnDemandMcpAssetRoot) ([string]$definition.catalog)
    }
    if (-not (Test-Path -LiteralPath $catalogPath -PathType Leaf)) {
        throw "ITL on-demand MCP catalog was not found: $catalogPath"
    }
    $actualHash = Get-ItlOnDemandCatalogCanonicalSha256 -Path $catalogPath
    if ($actualHash -cne ([string]$definition.catalogSha256).ToLowerInvariant()) {
        throw "ITL_ONDEMAND_CATALOG_HASH_MISMATCH family='$Family' expected='$($definition.catalogSha256)' actual='$actualHash' path='$catalogPath'"
    }
    return [pscustomobject]@{
        family = $Family
        facadeVersion = [string]$manifest.facadeVersion
        serverName = [string]$definition.serverName
        backendVersions = $definition.backendVersions
        catalogPath = [System.IO.Path]::GetFullPath($catalogPath)
        catalogSha256 = $actualHash
    }
}

function Get-ItlOnDemandMcpInstallRoot {
    $override = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT")
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        return (Resolve-Agent1cFullPath -Path $override)
    }
    $base = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ([string]::IsNullOrWhiteSpace($base)) {
        throw "LOCALAPPDATA is required for ITL on-demand MCP."
    }
    return (Join-Path $base "ITL\MCP\ondemand")
}

function Get-ItlOnDemandMcpFacadeContract {
    $plan = Get-WorkflowDependencyPlan
    $manifest = Get-ItlOnDemandMcpCompatibility -Plan $plan
    $facadeVersionText = [string](Get-ConfigValueFromObject -Object $manifest -Path "facadeVersion" -Default "")
    $minimumVersionText = [string](Get-ConfigValueFromObject -Object $manifest -Path "minimumFacadeVersion" -Default "")
    try {
        $facadeVersion = [version]$facadeVersionText
        $minimumVersion = [version]$minimumVersionText
    } catch {
        throw "ITL_ONDEMAND_FACADE_VERSION_INVALID: facade='$facadeVersionText' minimum='$minimumVersionText'."
    }
    if ($facadeVersion -lt $minimumVersion) {
        throw "ITL_ONDEMAND_FACADE_BELOW_MINIMUM: facade='$facadeVersionText' minimum='$minimumVersionText'."
    }

    $entry = Get-WorkflowDependencyEntry -Name "itlOndemandMcp" -Plan $plan
    if ($null -eq $entry) {
        throw "ITL_ONDEMAND_DEPENDENCY_LOCK_MISSING: .agent-1c/dependency-lock.json has no itlOndemandMcp entry."
    }
    $lockedVersion = [string](Get-ConfigValueFromObject -Object $entry -Path "version" -Default "")
    $assetName = [string](Get-ConfigValueFromObject -Object $entry -Path "assetName" -Default "")
    $sha256 = [string](Get-ConfigValueFromObject -Object $entry -Path "sha256" -Default "")
    if ($lockedVersion -cne $facadeVersionText) {
        throw "ITL_ONDEMAND_FACADE_LOCK_MISMATCH: compatibility='$facadeVersionText' dependencyLock='$lockedVersion'."
    }
    if ($assetName -cne "itl-ondemand-mcp-windows-amd64.exe") {
        throw "ITL_ONDEMAND_FACADE_ASSET_INVALID: expected='itl-ondemand-mcp-windows-amd64.exe' actual='$assetName'."
    }
    if ($sha256 -notmatch '^[a-fA-F0-9]{64}$') {
        throw "ITL_ONDEMAND_FACADE_SHA256_INVALID: dependency lock must contain a 64-character SHA256."
    }

    return [pscustomobject]@{
        manifest = $manifest
        entry = $entry
        version = $facadeVersionText
        assetName = $assetName
        sha256 = $sha256.ToLowerInvariant()
    }
}

function Get-ItlOnDemandMcpExecutablePath {
    param([switch]$AllowMissing)

    $contract = Get-ItlOnDemandMcpFacadeContract
    $override = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE")
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $resolved = Resolve-Agent1cFullPath -Path $override
        if (Test-Path -LiteralPath $resolved -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash.ToLowerInvariant() -cne $contract.sha256) {
                throw 'ITL_ONDEMAND_FACADE_OVERRIDE_SHA_MISMATCH: the explicit executable does not match the selected workflow/hotfix. Repair it or configure an explicit qualified dependency selection.'
            }
            return $resolved
        }
        if ($AllowMissing) { return $resolved }
    }
    $path = Join-Path (Join-Path (Join-Path (Get-ItlOnDemandMcpInstallRoot) $contract.version) $contract.sha256) $contract.assetName
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -cne $contract.sha256) {
            throw "ITL_ONDEMAND_FACADE_INSTALLED_SHA256_MISMATCH: expected='$($contract.sha256)' actual='$actual' path='$path'. Run update-workflow to repair the installed facade."
        }
        return $path
    }
    if ($AllowMissing) { return $path }
    throw "ITL on-demand MCP executable is not installed: $path. Run update-workflow after the matching workflow release asset is published."
}

function Install-ItlOnDemandMcp {
    param([switch]$ForceDownload)

    if (-not [Environment]::Is64BitOperatingSystem -or -not [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
        throw "ITL_ONDEMAND_UNSUPPORTED_PLATFORM: v1 supports Windows x64 only."
    }
    $contract = Get-ItlOnDemandMcpFacadeContract
    $runEntry = $null
    if (-not $ForceDownload) {
        # One update-workflow run proves the shared executable once per exact
        # facade pin and install root, not once per development worktree.
        $runEntry = Get-WorkflowUpdateRunSharedEntry -Kind 'itl-ondemand-mcp' -Identity ([ordered]@{ entry = $contract.entry
            root = [string](Get-ItlOnDemandMcpInstallRoot); sourceBuild = [string][Environment]::GetEnvironmentVariable('ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE', 'Process') })
        if ($null -ne $runEntry -and $runEntry.ContainsKey('value')) {
            Write-Host "ITL on-demand MCP executable verified earlier in this update run: $($runEntry['value'].path)"
            return $runEntry['value']
        }
    }
    $entry = $contract.entry
    $version = $contract.version
    $url = [string](Get-ConfigValueFromObject -Object $entry -Path "url" -Default "")
    $sha256 = $contract.sha256
    $assetName = $contract.assetName
    $targetDirectory = Join-Path (Join-Path (Get-ItlOnDemandMcpInstallRoot) $version) ([string]$contract.sha256)
    $targetPath = Join-Path $targetDirectory $assetName

    # Source-repository development may use a locally built, SHA-verified artifact.
    $sourceRepositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $script:Agent1cScriptRoot "..\..\..\.."))
    # Publication candidates are exported without Git metadata. Treat the
    # canonical source-build location as usable only when its bytes match the
    # dependency lock, so candidates can qualify a not-yet-published release
    # without trusting an arbitrary local executable.
    $sourceBuildOverride = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE", "Process")
    if (-not [string]::IsNullOrWhiteSpace($sourceBuildOverride)) {
        try { $sourceBuild = [System.IO.Path]::GetFullPath($sourceBuildOverride) } catch {
            throw "ITL_ONDEMAND_SOURCE_BUILD_PATH_INVALID: '$sourceBuildOverride'."
        }
        if (-not (Test-Path -LiteralPath $sourceBuild -PathType Leaf)) {
            throw "ITL_ONDEMAND_SOURCE_BUILD_MISSING: $sourceBuild"
        }
    } else {
        $sourceBuild = Join-Path $sourceRepositoryRoot "tools\itl-ondemand-mcp\build\itl-ondemand-mcp-windows-amd64.exe"
    }
    if ($sourceBuild -and (Test-Path -LiteralPath $sourceBuild -PathType Leaf) -and $sha256) {
        $sourceHash = (Get-FileHash -LiteralPath $sourceBuild -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sourceHash -cne $sha256.ToLowerInvariant()) {
            if (-not [string]::IsNullOrWhiteSpace($sourceBuildOverride)) {
                throw "ITL_ONDEMAND_SOURCE_BUILD_SHA256_MISMATCH: expected='$($sha256.ToLowerInvariant())' actual='$sourceHash' path='$sourceBuild'."
            }
            $sourceBuild = ""
        }
    }
    if (-not $ForceDownload -and (-not $sourceBuild -or -not (Test-Path -LiteralPath $sourceBuild -PathType Leaf))) {
        $legacyPath = Join-Path (Join-Path (Get-ItlOnDemandMcpInstallRoot) $version) $assetName
        if ((Test-Path -LiteralPath $legacyPath -PathType Leaf) -and
            (Get-FileHash -LiteralPath $legacyPath -Algorithm SHA256).Hash -ieq $sha256) {
            $sourceBuild = $legacyPath
            $sourceHash = $sha256
        }
    }
    if ($sourceBuild -and (Test-Path -LiteralPath $sourceBuild -PathType Leaf) -and (-not $url -or $ForceDownload -eq $false)) {
        $copySourceBuild = $true
        if (Test-Path -LiteralPath $targetPath -PathType Leaf) {
            if (-not $sourceHash) {
                $sourceHash = (Get-FileHash -LiteralPath $sourceBuild -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            $targetHash = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $copySourceBuild = $sourceHash -cne $targetHash
        }
        if ($copySourceBuild) {
            New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null
            Copy-Item -LiteralPath $sourceBuild -Destination $targetPath -Force
        }
    } else {
        $needsDownload = $ForceDownload -or -not (Test-Path -LiteralPath $targetPath -PathType Leaf)
        if (-not $needsDownload -and $sha256) {
            $cachedHash = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $needsDownload = $cachedHash -cne $sha256.ToLowerInvariant()
        }
        if ($needsDownload) {
            if (-not $url -or -not $sha256) {
                throw "itlOndemandMcp.url and sha256 are required in .agent-1c/dependency-lock.json for installed projects."
            }
            New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null
            [void](Invoke-ItlImmutableFileAcquire -Source $url -DestinationPath $targetPath -ExpectedSha256 $sha256.ToLowerInvariant() -Label "ITL on-demand MCP executable")
        }
    }
    $actual = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($sha256 -and $actual -cne $sha256.ToLowerInvariant()) {
        throw "ITL on-demand MCP SHA256 mismatch. Expected '$sha256', actual '$actual'."
    }
    Write-Host "ITL on-demand MCP executable: $targetPath"
    Write-Host "ITL on-demand MCP SHA256: $actual"
    $installed = [pscustomobject]@{ path = $targetPath; version = $version; sha256 = $actual }
    if ($null -ne $runEntry) { $runEntry['value'] = $installed }
    # The relay is the client command of every facade entry; a failed relay
    # install fails this step, so no second (direct) configuration mode exists.
    [void](Install-ItlOnDemandRelay)
    return $installed
}

function Get-ItlOnDemandRelayContract {
    # The relay mode starts when the selected dependency lock pins the relay.
    $entry = Get-WorkflowDependencyEntry -Name "itlOndemandRelay"
    if ($null -eq $entry) { return $null }
    $version = [string](Get-ConfigValueFromObject -Object $entry -Path "version" -Default "")
    $assetName = [string](Get-ConfigValueFromObject -Object $entry -Path "assetName" -Default "")
    $sha256 = [string](Get-ConfigValueFromObject -Object $entry -Path "sha256" -Default "")
    if ($version -notmatch '^(\d+)\.\d+\.\d+$') { throw "ITL_ONDEMAND_RELAY_VERSION_INVALID: '$version'." }
    $major = $Matches[1]
    if ($assetName -cne "itl-ondemand-relay-windows-amd64.exe") {
        throw "ITL_ONDEMAND_RELAY_ASSET_INVALID: expected='itl-ondemand-relay-windows-amd64.exe' actual='$assetName'."
    }
    if ($sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw "ITL_ONDEMAND_RELAY_SHA256_INVALID: dependency lock must contain a 64-character SHA256." }
    $sha256 = $sha256.ToLowerInvariant()
    # The major segment changes only with an incompatible relay; the SHA
    # segment with any relay release (a rare, accepted client reconnect).
    $root = Join-Path (Split-Path -Parent (Get-ItlOnDemandMcpInstallRoot)) "relay"
    $path = Join-Path (Join-Path (Join-Path $root "v$major") $sha256) $assetName
    return [pscustomobject]@{
        entry = $entry; version = $version; assetName = $assetName; sha256 = $sha256; path = $path
        url = [string](Get-ConfigValueFromObject -Object $entry -Path "url" -Default "")
    }
}

function Install-ItlOnDemandRelay {
    $contract = Get-ItlOnDemandRelayContract
    if ($null -eq $contract) { return $null }
    $runEntry = Get-WorkflowUpdateRunSharedEntry -Kind 'itl-ondemand-relay' -Identity ([ordered]@{ entry = $contract.entry; path = $contract.path
        sourceBuild = [string][Environment]::GetEnvironmentVariable('ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE', 'Process') })
    if ($null -ne $runEntry -and $runEntry.ContainsKey('value')) { return $runEntry['value'] }
    $target = $contract.path
    $hasPinnedBytes = { param($Path) (Test-Path -LiteralPath $Path -PathType Leaf) -and (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $contract.sha256 }
    if (-not (& $hasPinnedBytes $target)) {
        # Source development and unpublished candidates may use an exact local
        # build; any other bytes are acquired from the pinned immutable URL.
        $sourceBuild = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE", "Process")
        if ([string]::IsNullOrWhiteSpace($sourceBuild)) {
            $sourceBuild = Join-Path ([System.IO.Path]::GetFullPath((Join-Path $script:Agent1cScriptRoot "..\..\..\.."))) "tools\itl-ondemand-mcp\build\$($contract.assetName)"
        }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
        if (& $hasPinnedBytes $sourceBuild) {
            Copy-Item -LiteralPath $sourceBuild -Destination $target -Force
        } else {
            if (-not $contract.url) { throw "ITL_ONDEMAND_RELAY_URL_MISSING: itlOndemandRelay.url is required in .agent-1c/dependency-lock.json." }
            [void](Invoke-ItlImmutableFileAcquire -Source $contract.url -DestinationPath $target -ExpectedSha256 $contract.sha256 -Label "ITL on-demand MCP relay")
        }
        if (-not (& $hasPinnedBytes $target)) { throw "ITL_ONDEMAND_RELAY_SHA256_MISMATCH: expected='$($contract.sha256)' path='$target'. Repeat update-workflow." }
    }
    Write-Host "ITL on-demand MCP relay: $target"
    $installed = [pscustomobject]@{ path = $target; version = $contract.version; sha256 = $contract.sha256 }
    if ($null -ne $runEntry) { $runEntry['value'] = $installed }
    return $installed
}

function Get-ItlOnDemandLaunchDescriptorPath {
    param([Parameter(Mandatory = $true)][string]$Server)
    return (Join-Path (Join-Path (Get-ItlOnDemandRuntimeRoot) "launch") "$Server.json")
}

function Write-ItlOnDemandLaunchDescriptor {
    # The relay serves exactly this resolved selection; it never resolves
    # facades, hotfix catalogs or overrides itself. Content without timestamps
    # keeps an unchanged selection from looking like a replacement.
    param([Parameter(Mandatory = $true)][object]$Endpoint, [Parameter(Mandatory = $true)][string]$Family, [Parameter(Mandatory = $true)][object]$Facade)
    $descriptor = [ordered]@{
        schemaVersion = 1; server = [string]$Endpoint.name; family = $Family
        facadePath = [string]$Endpoint.command; facadeSha256 = [string]$Facade.sha256; facadeVersion = [string]$Facade.version
        args = @($Endpoint.args | ForEach-Object { [string]$_ })
    }
    $path = Get-ItlOnDemandLaunchDescriptorPath -Server ([string]$Endpoint.name)
    $text = ($descriptor | ConvertTo-Json -Depth 4) + [Environment]::NewLine
    if ((Test-Path -LiteralPath $path -PathType Leaf) -and (Read-Utf8Text -Path $path) -ceq $text) { return $path }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    Write-Utf8TextAtomic -Path $path -Value $text
    return $path
}

function Get-ItlOnDemandMcpTransportTimeoutSeconds {
    param([string]$Family)
    # The facade still applies its ordinary budget while the consent clock is running.
    if ($Family -eq 'vanessa-ui') { return 11400 }
    return 600
}

function Get-ItlOnDemandMcpEndpointDescriptors {
    param([switch]$PreserveExistingAuxiliaryWrappers)
    $executable = Get-ItlOnDemandMcpExecutablePath
    $workflowRoot = Get-ItlOnDemandMcpWorkflowRoot
    $helper = Resolve-Agent1cFullPath -Path (Join-Path $workflowRoot "scripts\agent-1c.ps1")
    $root = Resolve-Agent1cFullPath -Path $script:ProjectRoot
    $endpoints = @()
    foreach ($family in @("roctup", "vanessa-ui")) {
        $definition = Get-ItlOnDemandMcpFamilyDefinition -Family $family
        $endpoints += [pscustomobject]@{
            name = $definition.serverName
            transport = "stdio"
            command = $executable
            args = @("serve", "--family", $family, "--project-root", $root, "--catalog", $definition.catalogPath, "--helper", $helper, "--surface", "gateway", "--idle-timeout", "10m")
            startupTimeoutSeconds = 20
            toolTimeoutSeconds = Get-ItlOnDemandMcpTransportTimeoutSeconds -Family $family
        }
    }
    foreach ($contour in @(Get-AuxiliaryContourDefinitions)) {
        if (-not $contour.mcpRoctup -and -not $contour.mcpVanessaUi) { continue }
        $contourHelper = Join-Path $root ".agent-1c/mcp/ondemand/helpers/$($contour.name).ps1"
        if (-not $PreserveExistingAuxiliaryWrappers -or -not (Test-Path -LiteralPath $contourHelper)) {
            $contourHelper = Write-ItlOnDemandAuxiliaryHelperWrapper -Contour $contour
        }
        foreach ($family in @("roctup", "vanessa-ui")) {
            if (($family -eq "roctup" -and -not $contour.mcpRoctup) -or ($family -eq "vanessa-ui" -and -not $contour.mcpVanessaUi)) { continue }
            $endpoints += New-ItlOnDemandAuxiliaryEndpointDescriptor -Family $family -Name $contour.name -Executable $executable -Wrapper $contourHelper
        }
    }
    return @(ConvertTo-ItlOnDemandRelayEndpoints -Endpoints $endpoints)
}

function ConvertTo-ItlOnDemandRelayEndpoints {
    # With a pinned relay the client entry names only the relay, the project
    # and the server; the resolved facade launch moves to the descriptor, so a
    # facade, catalog or hotfix change no longer changes the client entry.
    param([object[]]$Endpoints)
    $relay = Get-ItlOnDemandRelayContract
    if ($null -eq $relay) { return @($Endpoints) }
    $facade = Get-ItlOnDemandMcpFacadeContract
    $root = Resolve-Agent1cFullPath -Path $script:ProjectRoot
    foreach ($endpoint in $Endpoints) {
        $arguments = @($endpoint.args)
        $family = [string]$arguments[[array]::IndexOf($arguments, "--family") + 1]
        [void](Write-ItlOnDemandLaunchDescriptor -Endpoint $endpoint -Family $family -Facade $facade)
        # Keep every other endpoint property (timeouts, env, enablement).
        $relayed = $endpoint.PSObject.Copy()
        $relayed.command = $relay.path
        $relayed.args = @("--project-root", $root, "--server", [string]$endpoint.name)
        $relayed
    }
}

function Write-ItlOnDemandAuxiliaryHelperWrapper {
    param([Parameter(Mandatory = $true)][object]$Contour)
    $directory = Join-Path $script:ProjectRoot ".agent-1c\mcp\ondemand\helpers"
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $path = Join-Path $directory "$($Contour.name).ps1"
    Write-Utf8TextAtomic -Path $path -Value (Get-ItlOnDemandAuxiliaryHelperContent -Name $Contour.name)
    return $path
}

function Get-ItlOnDemandAuxiliaryHelperContent {
    param([string]$Name)
    $content = @'
[CmdletBinding()]
param(
    [string]$ProjectRoot,
    [string]$InternalOnDemandOperation,
    [string]$InternalOnDemandFamily,
    [string]$InternalOnDemandInstanceId,
    [string]$InternalOnDemandCatalogSha256,
    [string]$InternalOnDemandReplacementInstanceId = "",
    [int]$InternalOnDemandExpectedPid = 0,
    [int]$InternalOnDemandExpectedPort = 0
)
$helper = Join-Path $ProjectRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"
$forward = @{}
foreach ($entry in $PSBoundParameters.GetEnumerator()) { $forward[$entry.Key] = $entry.Value }
$forward["InternalOnDemandAuxiliaryContour"] = "__ITL_AUXILIARY_CONTOUR__"
& $helper @forward
exit $LASTEXITCODE
'@.Replace("__ITL_AUXILIARY_CONTOUR__", $Name)
    return ($content + [Environment]::NewLine)
}

function New-ItlOnDemandAuxiliaryEndpointDescriptor {
    param([string]$Family, [string]$Name, [string]$Executable, [string]$Wrapper)
    $definition = Get-ItlOnDemandMcpFamilyDefinition -Family $Family
    return [pscustomobject]@{
        name = "itl-$Family-aux-$Name"
        transport = 'stdio'
        command = $Executable
        args = @('serve', '--family', $Family, '--project-root', (Resolve-Agent1cFullPath $script:ProjectRoot), '--catalog', $definition.catalogPath, '--helper', $Wrapper, '--surface', 'gateway', '--idle-timeout', '10m')
        env = [ordered]@{}
        enabled = $true
        startupTimeoutSeconds = 20
        toolTimeoutSeconds = Get-ItlOnDemandMcpTransportTimeoutSeconds -Family $Family
    }
}

function Test-ItlOnDemandLegacyAuxiliaryEntry {
    param([string]$Client, [string]$Name, [string]$Family, [System.Collections.IDictionary]$Entries)
    $key = ConvertTo-ItlClientMcpKey -Name "itl-$Family-aux-$Name" -Client $Client
    if (-not $Entries.Contains($key)) { return $false }
    try { $exe = Get-ItlOnDemandMcpExecutablePath -AllowMissing } catch { return $false }
    $wrapper = Join-Path $script:ProjectRoot ".agent-1c/mcp/ondemand/helpers/$Name.ps1"
    $endpoint = New-ItlOnDemandAuxiliaryEndpointDescriptor -Family $Family -Name $Name -Executable $exe -Wrapper $wrapper
    if ((Get-ItlClientAdapter -Client $Client).mcpFormat -eq 'toml') {
        $expected = [ordered]@{command=$endpoint.command; args=$endpoint.args; enabled=$true; startup_timeout_sec=20; tool_timeout_sec=600}
    } else {
        $expected = ConvertTo-ItlClientMcpEntry -Endpoint $endpoint -Owner 'ondemand-facade' -Client $Client
    }
    $projection = @{}; $projection[$key] = $expected
    return (Get-ItlMcpOwnedSemanticSignature -Container $Entries -Names @($key)) -ceq
        (Get-ItlMcpOwnedSemanticSignature -Container $projection -Names @($key))
}


function Remove-ItlOnDemandAuxiliaryClientEntries {
    param([object]$Plan, [scriptblock]$SaveProgress)
    $retirementJournal = $Plan
    $names = @($retirementJournal.entries.name)
    $owner = 'ondemand-facade'
    $clients = @((Get-ItlClientAdapterRegistry).Keys)
    if (-not (Test-AuxiliaryRetirementLocalPath (Get-ItlManagedMcpStatePath))) {
        throw 'ITL_AUXILIARY_RETIREMENT_MCP_UNSAFE: restore the local MCP ownership file and repeat the original command.'
    }
    if ($null -ne $retirementJournal.mcpIntent) {
        $confirmed = Confirm-ItlClientMcpPreparedWrite -Intent $retirementJournal.mcpIntent
        $beforeFiles = ConvertTo-Vibecoding1cMcpHashtable $retirementJournal.mcpIntent.beforeFiles
        $afterFiles = ConvertTo-Vibecoding1cMcpHashtable $retirementJournal.mcpIntent.plan.afterFiles
        if (@($confirmed.writtenPaths | Where-Object { $afterFiles.Contains($_) -and $afterFiles[$_] -cne $beforeFiles[$_] }).Count -gt 0) {
            $retirementJournal.mcpChangedClients = @(@($retirementJournal.mcpChangedClients) + $confirmed.client | Sort-Object -Unique)
        }
        $retirementJournal.mcpIntent = $null
        & $SaveProgress
    }

    $ownership = Read-ItlManagedMcpState
    $baselines = ConvertTo-Vibecoding1cMcpHashtable (Get-Vibecoding1cMcpObjectValue $ownership 'lastWritten' @{})
    $requests = @()
    $preserved = @()
    $wrapperScanComplete = $true
    foreach ($client in $clients) {
        $paths = @(Get-ItlClientMcpConfigPaths -Client $client)
        if (@($paths | Where-Object { -not (Test-AuxiliaryRetirementLocalPath $_) }).Count -gt 0) {
            $preserved += "$client (unsafe configuration path)"
            $wrapperScanComplete = $false
            continue
        }
        $retiredKeys = @(foreach ($name in $names) {
            foreach ($family in @('roctup','vanessa-ui')) {
                ConvertTo-ItlClientMcpKey -Name "itl-$family-aux-$name" -Client $client
            }
        })
        try {
            $entries = Read-ItlClientMcpEntries -Client $client
            $owned = @(Get-ItlManagedMcpOwnerKeys -Client $client -Owner $owner)
        } catch {
            $preserved += "$client (configuration ownership could not be read)"
            $wrapperScanComplete = $false
            continue
        }
        foreach ($key in $retiredKeys) {
            if ($entries.Contains($key) -and $key -notin $owned) { $preserved += "$client/$key (unowned)" }
        }
        if (@($owned | Where-Object { $_ -in $retiredKeys }).Count -gt 0) {
            $baseline = ConvertTo-Vibecoding1cMcpHashtable $baselines["$client/$owner"]
            $openCodeView = if ($client -eq 'opencode') { Get-ItlOpenCodeMcpView }
            $legacyProved = @()
            $ambiguous = @()
            foreach ($name in $names) {
                foreach ($family in @('roctup','vanessa-ui')) {
                    $key = ConvertTo-ItlClientMcpKey -Name "itl-$family-aux-$name" -Client $client
                    if ($key -notin $owned) { continue }
                    if ($openCodeView -and @($openCodeView.provenance[$key] | Where-Object { $_ }).Count -gt 1) {
                        $ambiguous += $key
                        continue
                    }
                    if (-not $baseline.Contains($key) -and (Test-ItlOnDemandLegacyAuxiliaryEntry -Client $client -Name $name -Family $family -Entries $entries)) {
                        $legacyProved += $key
                    }
                }
            }
            $requests += [pscustomobject]@{
                client=$client; owner=$owner; endpoints=@()
                preserveOwnedKeys=@($owned | Where-Object { $_ -notin $retiredKeys -or $_ -in $ambiguous }); acceptedOwnedKeys=$legacyProved
            }
        }
    }

    if ($requests.Count -gt 0) {
        # Store only the owning writer's hashes and bindings. Its expanded
        # projection may contain launch arguments from arbitrary user entries.
        Write-ItlClientMcpEndpointSet -Requests $requests -PreserveUserChanges -OnBeforeWrite {
            param($intent)
            $retirementJournal.mcpIntent = [pscustomobject]@{
                client=$intent.client; owner=$intent.owner
                plan=[pscustomobject]@{ path=$intent.plan.path; afterFiles=$intent.plan.afterFiles; afterOwnership=$intent.plan.afterOwnership }
                beforeOwnership=$intent.beforeOwnership; beforeFiles=$intent.beforeFiles
            }
            & $SaveProgress
        } -OnReceipt {
            param($receipt)
            $retirementJournal.mcpIntent = $null
            if (Get-ItlClientMcpSemanticChanges -Owner $owner | Where-Object client -EQ $receipt.client) {
                $retirementJournal.mcpChangedClients = @(@($retirementJournal.mcpChangedClients) + $receipt.client | Sort-Object -Unique)
            }
            & $SaveProgress
        } | Out-Null
    }

    $remainingEntries = @()
    foreach ($client in $clients) {
        $paths = @(Get-ItlClientMcpConfigPaths -Client $client)
        if (@($paths | Where-Object { -not (Test-AuxiliaryRetirementLocalPath $_) }).Count -gt 0) { continue }
        try { $entries = Read-ItlClientMcpEntries -Client $client } catch { $wrapperScanComplete = $false; continue }
        $remainingEntries += $entries
        foreach ($name in $names) {
            foreach ($family in @('roctup','vanessa-ui')) {
                $key = ConvertTo-ItlClientMcpKey -Name "itl-$family-aux-$name" -Client $client
                if ($entries.Contains($key) -and "$client/$key (unowned)" -notin $preserved) {
                    $preserved += "$client/$key (ownership or user change conflict)"
                }
            }
        }
    }
    $wrappersPreserved = @(foreach ($name in $names) {
        $relative = ".agent-1c/mcp/ondemand/helpers/$name.ps1"
        $path = Join-Path $script:ProjectRoot $relative
        if (-not (Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue)) { continue }
        $safe = Test-AuxiliaryRetirementLocalPath $path
        $references = $remainingEntries | Where-Object {
            (($_ | ConvertTo-Json -Depth 64 -Compress).Replace('\\','/').Replace('\','/')) -match [regex]::Escape($relative)
        }
        if ($wrapperScanComplete -and $safe -and -not $references -and (Read-Utf8Text -Path $path) -ceq (Get-ItlOnDemandAuxiliaryHelperContent -Name $name)) {
            [IO.File]::Delete($path)
        } else { $path }
    })
    return [pscustomobject]@{
        preserved=@($preserved); wrappersPreserved=$wrappersPreserved; reloadClients=@($retirementJournal.mcpChangedClients)
    }
}


function Write-ItlOnDemandMcpClientConfig {
    param([string]$Client = "", [switch]$PlanOnly, [switch]$PreserveUserChanges)
    if (!$PlanOnly -and (Get-ItlCodeModeDependencies)) {
        return (Write-Vibecoding1cMcpClientConfig -Client $Client -IncludeClientSurfaces -PreserveUserChanges)
    }
    $executable = Get-ItlOnDemandMcpExecutablePath -AllowMissing
    $relay = Get-ItlOnDemandRelayContract
    if ($null -ne $relay -and -not (Test-Path -LiteralPath $relay.path -PathType Leaf)) {
        # Never fall back to direct facade entries: one configuration mode.
        if ($PlanOnly) { return }
        Write-Warning "ITL on-demand MCP relay is missing; client facade entries were not written: $($relay.path). Repeat update-workflow."
        return ""
    }
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        if ($PlanOnly) { return }
        Write-Warning "ITL on-demand MCP executable is missing; client facade entries were not written: $executable"
        return ""
    }
    $endpoints = Get-ItlOnDemandMcpEndpointDescriptors -PreserveExistingAuxiliaryWrappers:$PreserveUserChanges
    if ($PlanOnly) {
        if (-not $Client) { $Client = Get-ItlActiveClient }
        return [pscustomobject]@{client=$Client;owner='ondemand-facade';endpoints=@($endpoints)}
    }
    if ($PreserveUserChanges) {
        if (-not $Client) { $Client = Get-ItlActiveClient }
        $request = [pscustomobject]@{client=$Client;owner='ondemand-facade';endpoints=@($endpoints)}
        return (Write-ItlClientMcpEndpointSet -Requests @($request) -PreserveUserChanges)
    }
    return (Write-ItlClientMcpEndpoints -Endpoints $endpoints -Owner "ondemand-facade" -Client $Client)
}

function Get-ItlOnDemandRuntimeRoot {
    return (Join-Path $script:ProjectRoot ".agent-1c\mcp\ondemand")
}

function Get-ItlOnDemandVanessaWindowGroupRoot {
    # The helper group of one vanessa-ui session; the short name leaves MAX_PATH room.
    param([string]$InstanceId)
    return (Join-Path (Join-Path $script:ProjectRoot ".agent-1c\mcp\vwh") $InstanceId)
}

function Get-ItlOnDemandVanessaClientCodeRoot {
    # Kept outside the runtime root: its JSON files are channel records, not runtime
    # records. The short name leaves MAX_PATH room for the channel's own layout.
    param([string]$InstanceId)
    return (Join-Path (Join-Path $script:ProjectRoot ".agent-1c\mcp\vcc") $InstanceId)
}

function Get-ItlOnDemandRuntimePath {
    param([string]$Family, [string]$InstanceId)
    return (Join-Path (Join-Path (Get-ItlOnDemandRuntimeRoot) $Family) "$InstanceId.json")
}

function Get-ItlOnDemandPortFamily {
    param([string]$Family)
    return $(if ($Family -eq "roctup") { "roctup-mcp" } else { "vanessa-mcp" })
}

function Get-ItlOnDemandPortKey {
    param([string]$Family, [object]$State, [string]$InstanceId)
    $base = Get-ItlBranchManagedPortKey -Family (Get-ItlOnDemandPortFamily -Family $Family) -State $State
    return "$base|instance=$InstanceId"
}

function Get-ItlOnDemandVanessaTestClientPortRange {
    $range = [string](Get-EnvValue -Name "VANESSA_MCP_TESTCLIENT_PORT_RANGE" -Default "")
    if ($range -match '^\s*(\d+)\s*(?:\.\.|-|:)\s*(\d+)\s*$') {
        $start = [int]$matches[1]
        $end = [int]$matches[2]
    } else {
        $start = 48151
        $end = 48250
    }
    if ($start -lt 1 -or $end -gt 65535 -or $start -gt $end) {
        throw "Invalid VANESSA_MCP_TESTCLIENT_PORT_RANGE: $start..$end"
    }
    return [pscustomobject]@{ start = $start; end = $end }
}

function Get-ItlOnDemandVanessaTestClientPortKey {
    param([object]$State, [string]$InstanceId)
    $base = Get-ItlBranchManagedPortKey -Family "vanessa-mcp-testclient" -State $State
    return "$base|instance=$InstanceId"
}

function New-ItlOnDemandVanessaParamsFile {
    param([object]$State, [string]$InstanceId, [int]$TestClientPort, [string]$VanessaVersion, [string]$User = (Get-EnvValue -Name "IB_USER"), [string]$Password = (Get-EnvValue -Name "IB_PASSWORD"), [AllowNull()][object]$WindowGroup = $null)

    $directory = Split-Path -Parent (Get-ItlOnDemandRuntimePath -Family "vanessa-ui" -InstanceId $InstanceId)
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $path = Join-Path $directory "$InstanceId.VAParams.json"
    $infoBaseKind = [string](Get-StateValue -State $State -Name "infoBaseKind" -Default (Get-InfoBaseKind))
    $infoBasePath = [string](Get-StateValue -State $State -Name "devBranchInfoBasePath" -Default "")
    $profile = [ordered]@{}
    $profile[(ConvertFrom-Utf8Base64 "0JjQvNGP")] = "itl-ondemand"
    $profile[(ConvertFrom-Utf8Base64 "0KHQuNC90L7QvdC40Lw=")] = "ITL on-demand TestClient"
    $profile[(ConvertFrom-Utf8Base64 "0J/Rg9GC0YzQmtCY0L3RhNC+0LHQsNC30LU=")] = New-VanessaTestClientInfoBaseArg -InfoBaseKind $infoBaseKind -InfoBasePath $infoBasePath
    $profile[(ConvertFrom-Utf8Base64 "0J/QvtGA0YLQl9Cw0L/Rg9GB0LrQsNCi0LXRgdGC0JrQu9C40LXQvdGC0LA=")] = $TestClientPort
    $profile[(ConvertFrom-Utf8Base64 "0JTQvtC/0J/QsNGA0LDQvNC10YLRgNGL")] = New-VanessaTestClientAdditionalParams -InfoBaseKind $infoBaseKind -User $User -Password $Password
    $profile[(ConvertFrom-Utf8Base64 "0KLQuNC/0JrQu9C40LXQvdGC0LA=")] = ConvertFrom-Utf8Base64 "0KLQvtC90LrQuNC5"
    $profile[(ConvertFrom-Utf8Base64 "0JjQvNGP0JrQvtC80L/RjNGO0YLQtdGA0LA=")] = "localhost"
    $profile[(ConvertFrom-Utf8Base64 "UElE0JrQu9C40LXQvdGC0LDQotC10YHRgtC40YDQvtCy0LDQvdC40Y8=")] = 0

    $testClients = [ordered]@{}
    $testClients[(ConvertFrom-Utf8Base64 "0JfQsNC/0YPRgdC60LDRgtGM0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP0KHQnNCw0LrRgdC40LzQuNC30LjRgNC+0LLQsNC90L3Ri9C80J7QutC90L7QvA==")] = $true
    $testClients[(ConvertFrom-Utf8Base64 "0KLQsNC50LzQsNGD0YLQl9Cw0L/Rg9GB0LrQsDHQoQ==")] = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "VANESSA_TEST_CLIENT_STARTUP_TIMEOUT_SECONDS" -Default 300) -Default 300
    $testClients[(ConvertFrom-Utf8Base64 "0JfQsNC60YDRi9Cy0LDRgtGM0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP0J/RgNC40L3Rg9C00LjRgtC10LvRjNC90L4=")] = $true
    $testClients[(ConvertFrom-Utf8Base64 "0JTQsNC90L3Ri9C10JrQu9C40LXQvdGC0L7QstCi0LXRgdGC0LjRgNC+0LLQsNC90LjRjw==")] = @($profile)

    $params = [ordered]@{
        Version = $VanessaVersion
        Lang = "ru"
        projectpath = (Get-FullPathNormalized $script:ProjectRoot)
        UseEditor = $true
        usevanessaeditor = $true
        useaddin = $true
        useaddinforscreencapture = $true
        QuitIfSilentInstallationAddinFails = $true
        DisableLoadTestClientsTable = $true
        soundnotificationwhenscriptends = $false
        dosleepusingping = $false
    }
    $params[(ConvertFrom-Utf8Base64 "0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP")] = $testClients
    Add-VanessaAgentLaunchParams -Params $params -ClientCodeChannelRoot (Get-ItlOnDemandVanessaClientCodeRoot -InstanceId $InstanceId) -WindowGroup $WindowGroup | Out-Null
    Write-Utf8Text -Path $path -Value (($params | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
    return $path
}

function Convert-ItlOnDemandRecordedStartTime {
    param([object]$Value)
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    return [DateTimeOffset]::Parse([string]$Value,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime
}

function Get-ItlOnDemandOwnedTestClientProcesses {
    param([object]$RuntimeState, [switch]$ExactStart, [switch]$RegisteredOnly)
    $port = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $RuntimeState -Path "testClientPort" -Default 0) -Default 0
    $infoBase = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "infoBasePath" -Default "")
    if ($port -le 0 -or -not $infoBase) { return @() }
    $ownedPid = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $RuntimeState -Path "testClientPid" -Default 0) -Default 0
    if ($ownedPid -gt 0) {
        try {
            $process = Get-Process -Id $ownedPid -ErrorAction Stop
            if ($ExactStart -and $process -is [Diagnostics.Process]) { $null=$process.Handle }
            $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$ownedPid" -ErrorAction Stop
            $expected = Convert-ItlOnDemandRecordedStartTime $RuntimeState.testClientProcessStartTime
            $expectedExecutable = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "testClientExecutablePath" -Default "")
            if ($ExactStart) {
                if ($process.StartTime.ToFileTimeUtc() -ne $expected.ToFileTimeUtc()) { return @() }
            } elseif ([Math]::Abs(($process.StartTime.ToUniversalTime() - $expected).TotalSeconds) -ge 2) { return @() }
            if (-not $expectedExecutable -or -not [string]::Equals([string]$native.ExecutablePath, $expectedExecutable, [System.StringComparison]::OrdinalIgnoreCase)) { return @() }
            $commandLine = [string]$native.CommandLine
            foreach ($marker in @($RuntimeState.testClientOwnershipMarkers)) {
                if (-not $marker -or $commandLine.IndexOf([string]$marker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { return @() }
            }
            return @([pscustomobject]@{ process = $process; native = $native })
        } catch {
            return @()
        }
    }
    if ($RegisteredOnly) { return @() }
    try { $startedAt = [DateTimeOffset]::Parse([string]$RuntimeState.processStartTime).UtcDateTime } catch { return @() }
    $expectedExecutable = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "executablePath" -Default "")
    $result = @()
    foreach ($native in @(Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue)) {
        $commandLine = [string]$native.CommandLine
        if ($commandLine -notmatch '(?i)/TESTCLIENT' -or $commandLine -notmatch ("(?i)-TPort\s+" + [regex]::Escape([string]$port) + "(?:\s|$)")) { continue }
        if ($commandLine.IndexOf($infoBase, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        if ($expectedExecutable -and -not [string]::Equals([string]$native.ExecutablePath, $expectedExecutable, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $process = Get-Process -Id ([int]$native.ProcessId) -ErrorAction SilentlyContinue
        if ($null -eq $process -or $process.StartTime.ToUniversalTime() -lt $startedAt.AddSeconds(-2)) { continue }
        $result += [pscustomobject]@{ process = $process; native = $native }
    }
    return @($result)
}

function Wait-ItlOnDemandTestClientPortReady {
    param([System.Diagnostics.Process]$Process, [int]$Port, [int]$TimeoutSeconds = 120)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $Process.Refresh()
        if ($Process.HasExited) { return $false }
        if (Test-TcpPortOpen -Port $Port -TimeoutMilliseconds 500) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Wait-ItlOnDemandProcessExit {
    param(
        [int]$ProcessId,
        [int]$TimeoutSeconds = 15,
        [int]$PollMilliseconds = 100
    )
    if ($ProcessId -le 0) { return $true }
    $deadline = (Get-Date).AddSeconds([Math]::Max(0, $TimeoutSeconds))
    do {
        if ($null -eq (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Milliseconds ([Math]::Max(1, $PollMilliseconds))
    } while ($true)
}

function Get-ItlOnDemandMutationOwners {
    if ($null -eq (Get-Variable -Name ItlOnDemandMutationHandles -Scope Script -ErrorAction SilentlyContinue)) { Set-Variable -Name ItlOnDemandMutationHandles -Scope Script -Value @{} }
    return (Get-Variable -Name ItlOnDemandMutationHandles -Scope Script).Value
}

function Get-ItlOnDemandDevBranchRuntimeIdentities {
    # A backend start may prepare the branch infobase (load an extension, run the
    # application update), and that preparation stops every on-demand runtime of
    # the same infobase, whatever its family. These are the instances it may stop.
    param([string]$InfoBasePath)
    if (-not $InfoBasePath) { return @() }
    # Unreadable registrations are reported by the strict drain itself; reading
    # them here must not stop a start that needs no drain.
    return @(Get-ItlOnDemandRuntimeInstances | Where-Object {
        [string](Get-StateValue $_ 'family' '') -in @('roctup','vanessa-ui') -and
        [string](Get-StateValue $_ 'instanceId' '') -cmatch '^[a-f0-9]{32}$' -and
        (Test-ItlOnDemandInfoBaseMatch -First ([string](Get-StateValue $_ 'infoBasePath' '')) -Second $InfoBasePath)
    } | ForEach-Object { [pscustomobject]@{family=[string]$_.family;instanceId=[string]$_.instanceId} })
}

function Invoke-WithItlOnDemandRuntimeMutation {
    param([string]$Family, [string[]]$InstanceIds, [string]$OwnerFunction, [System.Collections.IDictionary]$OwnerArguments, [switch]$ReserveDevBranchRuntimes)
    if ($Family -notin @('roctup','vanessa-ui')) { throw 'ITL_ONDEMAND_MUTATION_SCOPE_INVALID' }
    $ids=@($InstanceIds | Sort-Object -Unique)
    if ($ids.Count -eq 0 -or @($ids | Where-Object { $_ -cnotmatch '^[a-f0-9]{32}$' }).Count) { throw 'ITL_ONDEMAND_MUTATION_SCOPE_INVALID' }
    $owners=Get-ItlOnDemandMutationOwners
    $keys=@($ids | ForEach-Object { "$script:ProjectRoot|$Family|$_" })
    $missing=@($keys | Where-Object { -not $owners.ContainsKey($_) })
    if ($missing.Count -eq 0) { return (& $OwnerFunction @OwnerArguments) }
    if ($missing.Count -ne $keys.Count -or $owners.Count -gt 0) {
        throw ("ITL_ONDEMAND_MUTATION_RESOURCE_EXPANSION: $Family instance(s) $($ids -join ',') were not reserved before the current runtime operation started; " +
            "it holds $(@($owners.Keys | ForEach-Object { ($_ -split '\|')[-2..-1] -join '/' } | Sort-Object) -join ','). Nothing was stopped for them. Run repair-dev-branch-tooling, then repeat the original command.")
    }
    $directory=Join-Path $script:ProjectRoot '.agent-1c/locks'
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $devBranchInfoBasePath=''
    if ($ReserveDevBranchRuntimes) {
        # Without a readable branch state the owner itself reports the failure.
        try { $devBranchInfoBasePath=[string](Get-StateValue (Read-CurrentDevBranchStateForRoctupMcp -Operation 'ITL on-demand MCP') 'devBranchInfoBasePath' '') } catch { $devBranchInfoBasePath='' }
    }
    $reservedLocks=@{}
    # The whole set is taken at once or not at all, and re-read on every attempt,
    # so a runtime that stops or registers while waiting is counted correctly.
    $lease=Wait-Agent1cLockSet -RequestedAction "ondemand-$Family-runtime-mutation" -GetRequests {
        $reservedLocks.Clear()
        foreach ($id in $ids) { $reservedLocks["ondemand-$Family-$id.lock"]="$script:ProjectRoot|$Family|$id" }
        foreach ($runtime in @(Get-ItlOnDemandDevBranchRuntimeIdentities -InfoBasePath $devBranchInfoBasePath)) {
            $reservedLocks["ondemand-$($runtime.family)-$($runtime.instanceId).lock"]="$script:ProjectRoot|$($runtime.family)|$($runtime.instanceId)"
        }
        foreach ($name in @($reservedLocks.Keys | Sort-Object)) {
            [pscustomobject]@{kind='ondemand-instance';worktreePath=$script:ProjectRoot;lockPath=(Join-Path $directory $name);share=[IO.FileShare]::None}
        }
    }
    $reservedKeys=@($reservedLocks.Values)
    try {
        foreach ($key in $reservedKeys) { $owners[$key]=$lease }
        & $OwnerFunction @OwnerArguments
    } finally {
        foreach ($key in $reservedKeys) { $owners.Remove($key) }
        foreach ($handle in @($lease.handles)) { $handle.stream.Dispose() }
    }
}

function Assert-ItlOnDemandRuntimeMutation {
    param([string]$Family,[string]$InstanceId)
    $key="$script:ProjectRoot|$Family|$InstanceId"
    $owners=Get-ItlOnDemandMutationOwners
    if (-not $owners.ContainsKey($key)) {
        throw 'ITL_ONDEMAND_MUTATION_OWNER_REQUIRED: read and write the runtime through its whole-operation instance owner; stale snapshots cannot recreate a registration.'
    }
}

function Assert-ItlOnDemandCleanupIdentity {
    param([object]$Actual,[object]$Expected)
    foreach ($field in @('family','instanceId','pid','port','processStartTime','executablePath','ownershipMarkers','infoBaseKind','infoBasePath','managerInfoBaseKind','managerInfoBasePath','auxiliaryContour','catalogSha256','portFamily','portKey','portLeaseToken','testClientPid','testClientPort','testClientProcessStartTime','testClientExecutablePath','testClientOwnershipMarkers','testClientPortFamily','testClientPortKey','testClientPortLeaseToken','vanessaParamsPath')) {
        $actualValue=Get-StateValue $Actual $field $null
        $expectedValue=Get-StateValue $Expected $field $null
        if (($actualValue | ConvertTo-Json -Compress -Depth 8) -cne ($expectedValue | ConvertTo-Json -Compress -Depth 8)) {
            throw "ITL_ONDEMAND_STOP_IDENTITY_CHANGED: original '$field' changed; preserve the replacement and continue through its owner."
        }
    }
    # Legacy guarded drain may remove an unchanged expired, never-started record.
    # Process-only callers require current launch schema before reaching here.
    if ([int](Get-StateValue $Expected 'schemaVersion' 0) -lt 4) { return }
    if ([int]$Expected.pid -le 0 -or [int]$Expected.port -le 0 -or -not [string]$Expected.processStartTime -or -not [string]$Expected.executablePath) {
        throw 'ITL_ONDEMAND_STOP_PROOF_REQUIRED: exact original process identity is incomplete.'
    }
    $specs=@([pscustomobject]@{family=$Actual.portFamily;key=$Actual.portKey;token=$Actual.portLeaseToken;port=$Actual.port;pid=$Actual.pid})
    if ([string]$Actual.family -eq 'vanessa-ui') { $specs+= [pscustomobject]@{family=$Actual.testClientPortFamily;key=$Actual.testClientPortKey;token=$Actual.testClientPortLeaseToken;port=$Actual.testClientPort;pid=$Actual.testClientPid} }
    foreach ($spec in $specs) {
        if (-not $spec.family -or -not $spec.key -or -not $spec.token -or [int]$spec.port -le 0) { throw 'ITL_ONDEMAND_STOP_PROOF_REQUIRED: immutable port identity is incomplete.' }
        $matches=@(Get-ItlOnDemandManagedPortLeaseMatches -Family $spec.family -Key $spec.key -LeaseToken $spec.token)
        if ($matches.Count -ne 1 -or [int](Get-ItlPortObjectValue $matches[0] port 0) -ne [int]$spec.port -or ([int]$spec.pid -gt 0 -and [int](Get-ItlPortObjectValue $matches[0] pid 0) -ne [int]$spec.pid)) { throw 'ITL_ONDEMAND_STOP_LEASE_CHANGED: preserve the replacement lease and continue through its owner.' }
    }
    $params=[string](Get-StateValue $Actual 'vanessaParamsPath' '')
    if ($params) {
        $expectedPath=Join-Path (Split-Path -Parent (Get-ItlOnDemandRuntimePath -Family $Actual.family -InstanceId $Actual.instanceId)) "$($Actual.instanceId).VAParams.json"
        if (-not [string]::Equals([IO.Path]::GetFullPath($params),[IO.Path]::GetFullPath($expectedPath),[StringComparison]::OrdinalIgnoreCase) -or
            ((Test-Path -LiteralPath $params) -and ((Get-Item -LiteralPath $params).Attributes -band [IO.FileAttributes]::ReparsePoint))) { throw 'ITL_ONDEMAND_STOP_PARAMETERS_CHANGED: preserve the non-owned path.' }
    }
}

function Assert-ItlOnDemandIdleChildAbsent {
    param([object]$RuntimeState)
    if ([string]$RuntimeState.family -ne 'vanessa-ui') { return }
    $childPid=[int](Get-StateValue $RuntimeState 'testClientPid' 0)
    if (($childPid -gt 0 -and $null -ne (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) -or
        (Test-TcpPortOpen -Port ([int]$RuntimeState.testClientPort))) {
        throw 'ITL_ONDEMAND_IDLE_CHILD_ACTIVE: registered TestClient has not exited; use the original guarded stop.'
    }
}

function Complete-ItlOnDemandTestClientClose {
    param([string]$InstanceId,[object]$ExpectedRuntimeState)
    Invoke-WithItlOnDemandRuntimeMutation -Family vanessa-ui -InstanceIds @($InstanceId) -OwnerFunction Complete-ItlOnDemandTestClientCloseCore -OwnerArguments $PSBoundParameters
}

function Complete-ItlOnDemandTestClientCloseCore {
    param([string]$InstanceId,[object]$ExpectedRuntimeState)
    Assert-ItlOnDemandRuntimeMutation -Family 'vanessa-ui' -InstanceId $InstanceId
    if (-not $env:ITL_EXECUTION_CONTEXT -or -not $env:ITL_EXECUTION_CONTEXT_KEY) { throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_REQUIRED' }
    $state=Read-ItlOnDemandRuntimeState -Family vanessa-ui -InstanceId $InstanceId
    if ($null -eq $state) { throw 'ITL_ONDEMAND_RUNTIME_STATE_MISSING: retain the exact close owner.' }
    Assert-ItlOnDemandCleanupIdentity -Actual $state -Expected $ExpectedRuntimeState
    $bases=@(Get-ItlOnDemandRuntimeDatabaseConnections -RuntimeState $state -Family vanessa-ui -FallbackTarget ([pscustomobject]@{kind=$state.infoBaseKind;path=$state.infoBasePath}))
    $admissions=@($bases|ForEach-Object{[pscustomobject]@{infoBaseKind=$_.kind;infoBasePath=$_.path}})
    # Validate the live inherited subset only; an unsigned call cannot acquire.
    Invoke-WithOneCExecutionGuard -Admissions $admissions -Purpose 'ondemand-vanessa-ui-complete-test-client-close' -ScriptBlock { $true } | Out-Null
    $childPid=[int](Get-StateValue $state 'testClientPid' 0)
    $children=@(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $state -ExactStart -RegisteredOnly)
    if ($childPid -gt 0 -and $null -ne (Get-Process -Id $childPid -ErrorAction SilentlyContinue) -and $children.Count -ne 1) { throw 'ITL_ONDEMAND_OWNERSHIP_MISMATCH: original TestClient identity changed; no process was stopped.' }
    if ((Test-TcpPortOpen -Port ([int]$state.testClientPort)) -and ($children.Count -ne 1 -or -not (Test-ItlOnDemandPortOwnedByProcess -Port ([int]$state.testClientPort) -ProcessId $childPid -TestClient))) { throw 'ITL_ONDEMAND_OWNERSHIP_MISMATCH: original TestClient listener is foreign.' }
    foreach ($child in $children) {
        if ($child.process -is [Diagnostics.Process]) {
            $null=$child.process.Handle
            $termination=Stop-NativeProcessForSafety -Process $child.process -UseOpenedProcess
            if (-not $termination.confirmed) { throw 'ITL_VANESSA_TESTCLIENT_CLOSE_UNCONFIRMED: retain the original execution for owned cleanup.' }
        } else { Stop-Process -Id $child.process.Id -Force -ErrorAction Stop }
    }
    if (($childPid -gt 0 -and -not (Wait-ItlOnDemandProcessExit -ProcessId $childPid -TimeoutSeconds 15)) -or (Test-TcpPortOpen -Port ([int]$state.testClientPort))) { throw 'ITL_VANESSA_TESTCLIENT_CLOSE_UNCONFIRMED: original process/listener remains; retain its guard.' }
    # Last registered identity and lease remain available for exact recovery.
    $state=Set-ItlOnDemandRuntimeStateValues -RuntimeState $state -Values @{testClientState='exited'}
    Write-ItlOnDemandRuntimeState -RuntimeState $state | Out-Null
    return [pscustomobject]@{schemaVersion=1;status='test-client-closed';family='vanessa-ui';instanceId=$InstanceId;pid=$state.pid;testClientPid=$childPid;testClientExitConfirmed=$true}
}

function Read-ItlOnDemandRuntimeState {
    param([string]$Family, [string]$InstanceId)
    $path = Get-ItlOnDemandRuntimePath -Family $Family -InstanceId $InstanceId
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { return (Read-Utf8Text -Path $path | ConvertFrom-Json) } catch {
        $key="$script:ProjectRoot|$Family|$InstanceId"
        $owners=Get-ItlOnDemandMutationOwners
        if ($owners.ContainsKey($key)) {
            throw "ITL_ONDEMAND_RUNTIME_STATE_INVALID: preserve '$path' and continue through its instance owner."
        }
        return $null
    }
}

function Write-ItlOnDemandRuntimeState {
    param([object]$RuntimeState)
    Assert-ItlOnDemandRuntimeMutation -Family ([string]$RuntimeState.family) -InstanceId ([string]$RuntimeState.instanceId)
    $path = Get-ItlOnDemandRuntimePath -Family ([string]$RuntimeState.family) -InstanceId ([string]$RuntimeState.instanceId)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    $temporary = "$path.tmp-$PID"
    Write-Utf8Text -Path $temporary -Value (($RuntimeState | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
    Move-Item -LiteralPath $temporary -Destination $path -Force
    return $path
}

function Get-ItlOnDemandProcessOwnershipProof {
    param([object]$RuntimeState, [switch]$ExactStart)
    $processId = ConvertTo-IntOrDefault -Value $RuntimeState.pid -Default 0
    if ($processId -le 0) { return [pscustomobject]@{ owned = $false; failedPredicate = "pid"; expected = ">0"; actual = $processId } }
    $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return [pscustomobject]@{ owned = $false; failedPredicate = "process-present"; expected = "running"; actual = "missing" } }
    try {
        $recordedStart = $RuntimeState.processStartTime
        $expected = if ($recordedStart -is [datetime]) {
            $recordedStart.ToUniversalTime()
        } else {
            [DateTimeOffset]::Parse([string]$recordedStart, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        }
        $actualStart = $process.StartTime.ToUniversalTime()
        if (($ExactStart -and $actualStart.ToFileTimeUtc() -ne $expected.ToFileTimeUtc()) -or
            (-not $ExactStart -and [Math]::Abs(($actualStart - $expected).TotalSeconds) -ge 2)) {
            return [pscustomobject]@{ owned = $false; failedPredicate = "processStartTime"; expected = $expected.ToString("o"); actual = $actualStart.ToString("o") }
        }
        $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$processId" -ErrorAction Stop
        $expectedExecutable = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "executablePath" -Default "")
        if (-not $expectedExecutable) { return [pscustomobject]@{ owned = $false; failedPredicate = "executablePath-recorded"; expected = "non-empty"; actual = "missing" } }
        if (-not [string]::Equals([string]$native.ExecutablePath, $expectedExecutable, [System.StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ owned = $false; failedPredicate = "executablePath"; expected = $expectedExecutable; actual = [string]$native.ExecutablePath }
        }
        $commandLine = [string]$native.CommandLine
        foreach ($marker in @($RuntimeState.ownershipMarkers)) {
            if (-not $marker) { return [pscustomobject]@{ owned = $false; failedPredicate = "ownershipMarker-recorded"; expected = "non-empty"; actual = "missing" } }
            if ($commandLine.IndexOf([string]$marker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
                return [pscustomobject]@{ owned = $false; failedPredicate = "ownershipMarker"; expected = [string]$marker; actual = "absent" }
            }
        }
        return [pscustomobject]@{ owned = $true; failedPredicate = ""; expected = ""; actual = "" }
    } catch {
        return [pscustomobject]@{ owned = $false; failedPredicate = "process-inspection"; expected = "available"; actual = $_.Exception.Message }
    }
}

function Test-ItlOnDemandOwnedProcess {
    param([object]$RuntimeState)
    return [bool](Get-ItlOnDemandProcessOwnershipProof -RuntimeState $RuntimeState).owned
}

function Test-ItlOnDemandRegisteredProcessGone {
    param([object]$Proof)
    # The registered process has exited: its PID is absent or now names a
    # process with another start time. Nothing of that launch remains to
    # protect, so its port owner never decides whether the instance can retire.
    return (-not [bool]$Proof.owned) -and ([string]$Proof.failedPredicate -in @('process-present', 'processStartTime'))
}

function Get-ItlOnDemandRestartedBackendProcesses {
    param([object]$RuntimeState, [int[]]$ProcessIds)
    # A backend that restarted its own 1C session keeps the registered
    # executable and ownership markers (infobase, port=N of this exact lease) on
    # a new PID. It is this instance's runtime, so its owned stop retires it.
    $expectedExecutable = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path 'executablePath' -Default '')
    $markers = @(@($RuntimeState.ownershipMarkers) | Where-Object { [string]$_ })
    if (-not $expectedExecutable -or $markers.Count -eq 0) { return @() }
    $result = @()
    foreach ($processId in @($ProcessIds | Where-Object { $_ -gt 0 } | Sort-Object -Unique)) {
        try {
            $process = Get-Process -Id $processId -ErrorAction Stop
            if ($process -is [Diagnostics.Process]) { $null = $process.Handle }
            $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$processId" -ErrorAction Stop
        } catch { continue }
        # The process can exit between the two reads; the query is then empty.
        if ($null -eq $native) { continue }
        if (-not [string]::Equals([string]$native.ExecutablePath, $expectedExecutable, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $commandLine = [string]$native.CommandLine
        # A marker matches as a whole token: port=6003 never matches port=60031.
        if (@($markers | Where-Object { $commandLine -notmatch ([regex]::Escape([string]$_) + '(?!\w)') }).Count -gt 0) { continue }
        $result += [pscustomobject]@{ process = $process; native = $native }
    }
    return @($result)
}

function Get-ItlOnDemandPortOwnership {
    param(
        [int]$Port,
        [int]$ProcessId,
        [AllowNull()][Nullable[datetime]]$RetryUntil = $null,
        [switch]$TestClient
    )
    # owned: exactly the expected PID; foreign: another proven owner set;
    # absent: no listener; unknown: never owned and never "not owned".
    $source = $(if ($TestClient) { 'legacy-state0' } else { 'connection' })
    try { $observation = Get-ItlTcpListenerOwnership -Port $Port -RetryUntil $RetryUntil -FallbackSource $source }
    catch { $observation = [pscustomobject]@{ status = 'unknown'; owners = @(); diagnostic = "status=unknown error=$($_.Exception.Message)" } }
    $owners = @($observation.owners)
    $decision = switch ([string]$observation.status) {
        'proven' { if ($ProcessId -gt 0 -and $owners.Count -eq 1 -and $owners[0] -eq $ProcessId) { 'owned' } else { 'foreign' } }
        'absent' { 'absent' }
        default { 'unknown' }
    }
    return [pscustomobject]@{ decision = $decision; status = [string]$observation.status; owners = $owners
        diagnostic = "decision=$decision expectedPid=$ProcessId $($observation.diagnostic)" }
}

function Test-ItlOnDemandPortOwnedByProcess {
    param(
        [int]$Port,
        [int]$ProcessId,
        [AllowNull()][Nullable[datetime]]$RetryUntil = $null,
        [switch]$TestClient
    )
    if ($Port -le 0 -or $ProcessId -le 0) { return $false }
    return (Get-ItlOnDemandPortOwnership -Port $Port -ProcessId $ProcessId -RetryUntil $RetryUntil -TestClient:$TestClient).decision -eq 'owned'
}

$script:ItlOnDemandPortOwnerContinuation = 'Continue: call itl_recover_connection again; each attempt re-proves the listener owner and completes the exact owned stop and restart. If the owner still cannot be proven, run the branch runtime lifecycle owner (agent-1c.ps1 -Action refresh-dev-branch-lite), whose strict drain repeats the same stop; never stop the PID manually.'

function Set-ItlOnDemandStartUnconfirmed {
    param([object]$RuntimeState)
    # Positive launch-failure marker under the caller's mutation owner. Health
    # reports it as stale so owned recovery can restart the instance.
    try {
        $marked = Set-ItlOnDemandRuntimeStateValues -RuntimeState $RuntimeState -Values ([ordered]@{ status = 'start-unconfirmed' })
        Write-ItlOnDemandRuntimeState -RuntimeState $marked | Out-Null
        return 'the instance is marked start-unconfirmed for owned recovery'
    } catch {
        return "start-unconfirmed could not be recorded: $($_.Exception.Message)"
    }
}

function New-ItlOnDemandStopPortOwnerUnverifiedMessage {
    param([string]$Listener, [int]$Port, [int]$ProcessId, [object]$Ownership, [string]$Marker = '')
    $text = "ITL_ONDEMAND_STOP_PORT_OWNER_UNVERIFIED: $Listener port $Port owner could not be proven for PID $ProcessId; no process was stopped and state and leases were retained"
    if ($Marker) { $text += "; $Marker" }
    return "$text. $script:ItlOnDemandPortOwnerContinuation Port evidence: $($Ownership.diagnostic)"
}

function Get-ItlOnDemandManagedPortLeaseMatches {
    param(
        [string]$Family,
        [string]$Key,
        [string]$LeaseToken = "",
        [switch]$AnyLeaseToken
    )
    return @(Invoke-ItlPortRegistryLock -ScriptBlock {
        $registry = Read-ItlPortRegistry
        $allocations = @(ConvertTo-ItlPortAllocationArray (Get-ItlPortObjectValue -Object $registry -Name "allocations" -Default @()))
        return @($allocations | Where-Object {
            $allocationFamily = [string](Get-ItlPortObjectValue -Object $_ -Name "family" -Default "")
            $allocationKey = [string](Get-ItlPortObjectValue -Object $_ -Name "key" -Default "")
            $allocationToken = [string](Get-ItlPortObjectValue -Object $_ -Name "leaseToken" -Default "")
            $allocationFamily -eq $Family -and $allocationKey -eq $Key -and
                ($AnyLeaseToken -or $(if ($LeaseToken) { $allocationToken -eq $LeaseToken } else { -not $allocationToken }))
        })
    })
}

function Set-ItlOnDemandManagedPortLeaseStatus {
    param(
        [string]$Family,
        [string]$Key,
        [string]$LeaseToken,
        [string]$Status,
        [int]$ProcessId = 0
    )
    if (@(Get-ItlOnDemandManagedPortLeaseMatches -Family $Family -Key $Key -LeaseToken $LeaseToken).Count -ne 1) {
        throw "ITL_ONDEMAND_PORT_LEASE_MISMATCH: cannot update $Family/$Key with its recorded immutable lease token."
    }
    Set-ItlManagedPortAllocationStatus -Family $Family -Key $Key -Status $Status -ProcessId $ProcessId -LeaseToken $LeaseToken
    $updated = @(Get-ItlOnDemandManagedPortLeaseMatches -Family $Family -Key $Key -LeaseToken $LeaseToken)
    if ($updated.Count -ne 1 -or [string](Get-ItlPortObjectValue -Object $updated[0] -Name "status" -Default "") -ne $Status) {
        throw "ITL_ONDEMAND_PORT_LEASE_UPDATE_FAILED: status '$Status' was not persisted for $Family/$Key; runtime state and leases were retained."
    }
}

function Release-ItlOnDemandManagedPortLease {
    param(
        [string]$Family,
        [string]$Key,
        [string]$LeaseToken = ""
    )
    $matches = @(Get-ItlOnDemandManagedPortLeaseMatches -Family $Family -Key $Key -LeaseToken $LeaseToken)
    if ($matches.Count -eq 0) {
        $sameKey = @(Invoke-ItlPortRegistryLock -ScriptBlock {
            $registry = Read-ItlPortRegistry
            return @(ConvertTo-ItlPortAllocationArray (Get-ItlPortObjectValue -Object $registry -Name "allocations" -Default @()) | Where-Object {
                [string](Get-ItlPortObjectValue -Object $_ -Name "family" -Default "") -eq $Family -and
                    [string](Get-ItlPortObjectValue -Object $_ -Name "key" -Default "") -eq $Key
            })
        })
        if ($sameKey.Count -gt 0) {
            throw "ITL_ONDEMAND_PORT_LEASE_MISMATCH: refusing to release replacement or foreign lease for $Family/$Key."
        }
        return
    }
    if ($matches.Count -ne 1) {
        throw "ITL_ONDEMAND_PORT_LEASE_AMBIGUOUS: expected one owned lease for $Family/$Key, found $($matches.Count)."
    }
    Release-ItlManagedPortAllocation -Family $Family -Key $Key -LeaseToken $LeaseToken
    if (@(Get-ItlOnDemandManagedPortLeaseMatches -Family $Family -Key $Key -LeaseToken $LeaseToken).Count -gt 0) {
        throw "ITL_ONDEMAND_PORT_LEASE_RELEASE_FAILED: owned lease for $Family/$Key remains registered."
    }
}

function Remove-ItlOnDemandOrphanPortLeases {
    param([string]$Family, [string]$InstanceId)

    $state = Read-CurrentDevBranchStateForRoctupMcp -Operation 'ITL on-demand orphan recovery'
    $targets = @([pscustomobject]@{ family=(Get-ItlOnDemandPortFamily -Family $Family); key=(Get-ItlOnDemandPortKey -Family $Family -State $state -InstanceId $InstanceId) })
    if ($Family -eq 'vanessa-ui') {
        $targets += [pscustomobject]@{ family='vanessa-mcp-testclient'; key=(Get-ItlOnDemandVanessaTestClientPortKey -State $state -InstanceId $InstanceId) }
    }
    $released = @()
    foreach ($target in $targets) {
        $matches = @(Invoke-ItlPortRegistryLock -ScriptBlock {
            $registry = Read-ItlPortRegistry
            return @(ConvertTo-ItlPortAllocationArray (Get-ItlPortObjectValue -Object $registry -Name 'allocations' -Default @()) | Where-Object {
                [string](Get-ItlPortObjectValue -Object $_ -Name 'family' -Default '') -eq $target.family -and
                [string](Get-ItlPortObjectValue -Object $_ -Name 'key' -Default '') -eq $target.key
            })
        })
        if ($matches.Count -eq 0) { continue }
        if ($matches.Count -ne 1) { throw "ITL_ONDEMAND_ORPHAN_PORT_LEASE_AMBIGUOUS: $($target.family)/$($target.key)" }
        $allocation = $matches[0]
        if (-not (Test-ItlPortAllocationMatchesStateIdentity -Allocation $allocation -State $state)) {
            throw "ITL_ONDEMAND_ORPHAN_PORT_LEASE_FOREIGN: $($target.family)/$($target.key)"
        }
        if (Test-ItlPortAllocationOwnerIdentityPresent -Allocation $allocation) {
            throw "ITL_ONDEMAND_ORPHAN_PORT_LEASE_OWNER_LIVE: $($target.family)/$($target.key)"
        }
        $port = ConvertTo-ItlPortInt -Value (Get-ItlPortObjectValue -Object $allocation -Name 'port' -Default 0)
        if ($port -le 0 -or -not (Test-ItlTcpPortAvailable -Port $port)) {
            throw "ITL_ONDEMAND_ORPHAN_PORT_STILL_IN_USE: $($target.family)/$($target.key) port=$port"
        }
        $token = [string](Get-ItlPortObjectValue -Object $allocation -Name 'leaseToken' -Default '')
        if (-not $token) { throw "ITL_ONDEMAND_ORPHAN_PORT_LEASE_TOKEN_MISSING: $($target.family)/$($target.key)" }
        Release-ItlOnDemandManagedPortLease -Family $target.family -Key $target.key -LeaseToken $token
        $released += [pscustomobject]@{family=$target.family;key=$target.key;port=$port;ownership='dead-exact-allocation';portAvailable=$true}
    }
    return @($released)
}

function Stop-ItlOnDemandBackendInstance {
    param([string]$Family, [string]$InstanceId, [switch]$StrictOwnership = $true, [object]$LaunchProof = $null, [object]$ExpectedRuntimeState = $null, [switch]$ManagerOnly)
    Invoke-WithItlOnDemandRuntimeMutation -Family $Family -InstanceIds @($InstanceId) -OwnerFunction 'Stop-ItlOnDemandBackendInstanceCore' -OwnerArguments $PSBoundParameters
}

function Get-ItlOnDemandCallerLaunchProof {
    param([object]$ExpectedBackend, [string]$Family, [string]$InstanceId, [int]$ExpectedPid, [int]$ExpectedPort)
    # The calling facade's in-memory launch snapshot of this exact instance, or
    # $null when it has none. It names what that facade started; it is never a
    # precondition for the caller to continue.
    $proof = Get-StateValue $ExpectedBackend 'nativeLaunchProof' $null
    if ($null -eq $proof -or $ExpectedPid -le 0 -or
        [string](Get-StateValue $proof 'family' '') -cne $Family -or [string](Get-StateValue $proof 'instanceId' '') -cne $InstanceId -or
        [int](Get-StateValue $proof 'pid' 0) -ne $ExpectedPid -or [int](Get-StateValue $proof 'port' 0) -ne $ExpectedPort) { return $null }
    return $proof
}

function Stop-ItlOnDemandLaunchedProcesses {
    param([string]$Family, [string]$InstanceId, [object]$LaunchProof)
    # Only a confirmed stop removes a registration, so a missing one means its
    # owner already retired the instance. The caller's own launch snapshot lets
    # it stop at most the processes it started: exact PID, start time and EXE.
    # A reused PID, a peer on the same port, a replaced lease or an unidentified
    # session is left untouched and never blocks the caller's replacement.
    if ([string](Get-StateValue $LaunchProof 'family' '') -cne $Family -or [string](Get-StateValue $LaunchProof 'instanceId' '') -cne $InstanceId) {
        throw 'ITL_ONDEMAND_STOP_IDENTITY_CHANGED: the launch snapshot belongs to another instance.'
    }
    $targets = @(
        [pscustomobject]@{ label='TestClient'; pid=[int](Get-StateValue $LaunchProof 'testClientPid' 0); started=Get-StateValue $LaunchProof 'testClientProcessStartTime' ''; exe=[string](Get-StateValue $LaunchProof 'testClientExecutablePath' '') },
        [pscustomobject]@{ label='backend'; pid=[int](Get-StateValue $LaunchProof 'pid' 0); started=Get-StateValue $LaunchProof 'processStartTime' ''; exe=[string](Get-StateValue $LaunchProof 'executablePath' '') }
    )
    $stopped = @()
    foreach ($target in $targets) {
        if ($target.pid -le 0 -or -not [string]$target.started -or -not $target.exe) { continue }
        $process = Get-Process -Id $target.pid -ErrorAction SilentlyContinue
        if ($null -eq $process) { continue }
        try {
            $null = $process.Handle
            if ($process.StartTime.ToFileTimeUtc() -ne (Convert-ItlOnDemandRecordedStartTime $target.started).ToFileTimeUtc()) { continue }
            $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$($target.pid)" -ErrorAction Stop
            if (-not [string]::Equals([string]$native.ExecutablePath, $target.exe, [StringComparison]::OrdinalIgnoreCase)) { continue }
        } catch { continue }
        $cleanup = Stop-NativeProcessForSafety -Process $process -UseOpenedProcess
        if (-not $cleanup.confirmed) { throw "ITL_ONDEMAND_STOP_FAILED: launched $($target.label) PID $($target.pid) cleanup is unconfirmed: $($cleanup.error)" }
        if (-not (Wait-ItlOnDemandProcessExit -ProcessId $target.pid -TimeoutSeconds 15)) { throw "ITL_ONDEMAND_STOP_FAILED: launched $($target.label) PID $($target.pid) is still running." }
        $stopped += $target.label
    }
    foreach ($lease in @(@('portFamily','portKey','portLeaseToken'), @('testClientPortFamily','testClientPortKey','testClientPortLeaseToken'))) {
        $leaseFamily = [string](Get-StateValue $LaunchProof $lease[0] '')
        $leaseKey = [string](Get-StateValue $LaunchProof $lease[1] '')
        $leaseToken = [string](Get-StateValue $LaunchProof $lease[2] '')
        # Release only this instance's exact lease; a replacement is not ours.
        if ($leaseFamily -and $leaseKey -and $leaseToken -and @(Get-ItlOnDemandManagedPortLeaseMatches -Family $leaseFamily -Key $leaseKey -LeaseToken $leaseToken).Count -eq 1) {
            Release-ItlOnDemandManagedPortLease -Family $leaseFamily -Key $leaseKey -LeaseToken $leaseToken
        }
    }
    $paramsPath = [string](Get-StateValue $LaunchProof 'vanessaParamsPath' '')
    $expectedParamsPath = Join-Path (Split-Path -Parent (Get-ItlOnDemandRuntimePath -Family $Family -InstanceId $InstanceId)) "$InstanceId.VAParams.json"
    if ($paramsPath -and [string]::Equals([IO.Path]::GetFullPath($paramsPath), [IO.Path]::GetFullPath($expectedParamsPath), [StringComparison]::OrdinalIgnoreCase) -and
        (Test-Path -LiteralPath $paramsPath -PathType Leaf)) { Remove-Item -LiteralPath $paramsPath -Force }
    if ($Family -eq 'vanessa-ui') { [void](Remove-VanessaAgentClientCodeChannel -Root (Get-ItlOnDemandVanessaClientCodeRoot -InstanceId $InstanceId)) }
    return [pscustomobject]@{ schemaVersion=2; status='stopped'; family=$Family; instanceId=$InstanceId; pid=0; port=0; testClientPort=0; url=''
        cleanupEvidence = $(if ($stopped.Count -gt 0) { 'registration-absent;launched-processes-stopped=' + ($stopped -join ',') } else { 'registration-absent;launched-processes-gone' }) }
}

function Stop-ItlOnDemandBackendInstanceCore {
    param(
        [string]$Family,
        [string]$InstanceId,
        [switch]$StrictOwnership = $true,
        [AllowNull()][object]$LaunchProof = $null,
        [object]$ExpectedRuntimeState = $null,
        [switch]$ManagerOnly
    )
    Assert-ItlOnDemandRuntimeMutation -Family $Family -InstanceId $InstanceId
    $path = Get-ItlOnDemandRuntimePath -Family $Family -InstanceId $InstanceId
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        if ($null -ne $LaunchProof) { return (Stop-ItlOnDemandLaunchedProcesses -Family $Family -InstanceId $InstanceId -LaunchProof $LaunchProof) }
        $legacy=@(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter ((Split-Path -Leaf $path)+'.removing-*') -ErrorAction SilentlyContinue)
        if ($null -ne $ExpectedRuntimeState -or $ManagerOnly -or $legacy.Count -gt 0) { throw 'ITL_ONDEMAND_STOP_UNCONFIRMED: original registration is missing or has a pending removal claim; continue through the guarded stop of its launching facade.' }
        return [pscustomobject]@{ status = "stopped"; family = $Family; instanceId = $InstanceId }
    }
    $claimedPath = $path
    try {
        try { $runtimeState = Read-Utf8Text -Path $claimedPath | ConvertFrom-Json } catch {
            throw "ITL_ONDEMAND_RUNTIME_STATE_INVALID path='$path': $($_.Exception.Message)"
        }
        if ($null -ne $ExpectedRuntimeState) { Assert-ItlOnDemandCleanupIdentity -Actual $runtimeState -Expected $ExpectedRuntimeState }
        if ($ManagerOnly) { Assert-ItlOnDemandIdleChildAbsent -RuntimeState $runtimeState }
        $ownedChildren = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $runtimeState -ExactStart -RegisteredOnly)
        $managerPid = ConvertTo-IntOrDefault -Value $runtimeState.pid -Default 0
        $managerProcess = $(if ($managerPid -gt 0) { Get-Process -Id $managerPid -ErrorAction SilentlyContinue } else { $null })
        if ($managerProcess -is [Diagnostics.Process]) { $null=$managerProcess.Handle }
        $testClientPid = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPid" -Default 0) -Default 0
        $testClientProcess = $(if ($testClientPid -gt 0) { Get-Process -Id $testClientPid -ErrorAction SilentlyContinue } else { $null })
        if ($ownedChildren.Count -eq 0 -and $testClientPid -le 0) {
            # A TestClient the manager started before its PID was recorded carries
            # /TESTCLIENT, this instance's leased -TPort and infobase, and started
            # after this manager: it is this instance's runtime, not a foreign one.
            $ownedChildren = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $runtimeState)
        }
        $clientOwnerPid = $(if ($ownedChildren.Count -eq 1) { [int]$ownedChildren[0].process.Id } else { $testClientPid })
        $managerOwnership = Get-ItlOnDemandProcessOwnershipProof -RuntimeState $runtimeState -ExactStart
        $ownedManager = [bool]$managerOwnership.owned
        # A registered process that has exited (or whose PID now names another
        # start) leaves nothing to protect: its port never blocks retirement and
        # a listener left there is only named. A missing PID (startup) is not gone.
        $managerGone = $managerPid -gt 0 -and (Test-ItlOnDemandRegisteredProcessGone -Proof $managerOwnership)
        if ($managerGone) { $managerProcess = $null }
        $testClientGone = $false
        if ($testClientPid -gt 0 -and $ownedChildren.Count -eq 0) {
            if ($null -eq $testClientProcess) { $testClientGone = $true } else {
                try { $testClientGone = $testClientProcess.StartTime.ToUniversalTime().ToFileTimeUtc() -ne (Convert-ItlOnDemandRecordedStartTime $runtimeState.testClientProcessStartTime).ToFileTimeUtc() } catch { $testClientGone = $false }
            }
        }
        if ($testClientGone) { $testClientProcess = $null }
        if ($null -ne $managerProcess -and -not $ownedManager) {
            throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=$($managerOwnership.failedPredicate) expected='$($managerOwnership.expected)' actual='$($managerOwnership.actual)' pid=$managerPid family=$Family instanceId=$InstanceId."
        }
        if ($null -ne $testClientProcess -and $ownedChildren.Count -eq 0) {
            throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=testClientOwnership expected='registered exact child' actual='unverified' pid=$testClientPid family=$Family instanceId=$InstanceId."
        }
        # One owner-proof retry budget for every port of this stop.
        $portDeadline = New-ItlPortOwnershipDeadline
        $restartedManagers = @()
        $managerPort = ConvertTo-IntOrDefault -Value $runtimeState.port -Default 0
        if ($managerGone -and $managerPort -gt 0) {
            # The registered backend has exited. A listener on its leased port
            # that carries this instance's executable and markers is the same
            # backend restarted under a new PID; anything else is left running.
            $managerPortOwnership = Get-ItlOnDemandPortOwnership -Port $managerPort -ProcessId $managerPid -RetryUntil $portDeadline
            if ($managerPortOwnership.status -eq 'proven') {
                $restartedManagers = @(Get-ItlOnDemandRestartedBackendProcesses -RuntimeState $runtimeState -ProcessIds @($managerPortOwnership.owners))
            }
        } elseif ($null -ne $ExpectedRuntimeState) {
            $managerPortOwnership = Get-ItlOnDemandPortOwnership -Port $managerPort -ProcessId $managerPid -RetryUntil $portDeadline
            if ($managerPortOwnership.decision -eq 'foreign') { throw "ITL_ONDEMAND_STOP_PORT_OWNER_CHANGED: preserve the foreign manager listener. Port evidence: $($managerPortOwnership.diagnostic)" }
            if ($managerPortOwnership.decision -eq 'unknown') {
                # Our live process could not be tied to its port: keep it and mark the failed launch.
                $marker = $(if ($claimedPath -and $ownedManager) { Set-ItlOnDemandStartUnconfirmed -RuntimeState $runtimeState } else { '' })
                throw (New-ItlOnDemandStopPortOwnerUnverifiedMessage -Listener backend -Port $managerPort -ProcessId $managerPid -Ownership $managerPortOwnership -Marker $marker)
            }
        }
        if ($null -ne $ExpectedRuntimeState -and -not $testClientGone) {
            $ownedClientPort = [int]$runtimeState.testClientPort
            if ($ownedClientPort -gt 0) {
                $clientPortOwnership = Get-ItlOnDemandPortOwnership -Port $ownedClientPort -ProcessId $clientOwnerPid -RetryUntil $portDeadline -TestClient
                if ($clientPortOwnership.decision -eq 'unknown') {
                    $marker = $(if ($claimedPath -and $ownedManager) { Set-ItlOnDemandStartUnconfirmed -RuntimeState $runtimeState } else { '' })
                    throw (New-ItlOnDemandStopPortOwnerUnverifiedMessage -Listener TestClient -Port $ownedClientPort -ProcessId $clientOwnerPid -Ownership $clientPortOwnership -Marker $marker)
                }
                if ($clientPortOwnership.decision -ne 'absent' -and ($ownedChildren.Count -ne 1 -or $clientPortOwnership.decision -ne 'owned')) { throw "ITL_ONDEMAND_STOP_PORT_OWNER_CHANGED: preserve the foreign TestClient listener. Port evidence: $($clientPortOwnership.diagnostic)" }
            }
        }
        foreach ($child in $ownedChildren) {
            if ($child.process -is [Diagnostics.Process]) {
                $null=$child.process.Handle
                $cleanup=Stop-NativeProcessForSafety -Process $child.process -UseOpenedProcess
                if (-not $cleanup.confirmed) { throw "ITL_ONDEMAND_STOP_FAILED: owned TestClient cleanup is unconfirmed: $($cleanup.error)" }
            } else { Stop-Process -Id $child.process.Id -Force -ErrorAction SilentlyContinue }
        }
        if ($ownedManager) {
            if ($managerProcess -is [Diagnostics.Process]) {
                $null=$managerProcess.Handle
                $recordedStart=Convert-ItlOnDemandRecordedStartTime $runtimeState.processStartTime
                if ($managerProcess.StartTime.ToFileTimeUtc() -ne $recordedStart.ToFileTimeUtc()) { throw 'ITL_ONDEMAND_OWNERSHIP_MISMATCH: opened manager identity changed before cleanup.' }
                $cleanup=Stop-NativeProcessForSafety -Process $managerProcess -UseOpenedProcess
                if (-not $cleanup.confirmed) { throw "ITL_ONDEMAND_STOP_FAILED: owned backend cleanup is unconfirmed: $($cleanup.error)" }
            } else { Stop-Process -Id ([int]$runtimeState.pid) -Force -ErrorAction SilentlyContinue }
        }
        foreach ($restarted in $restartedManagers) {
            if ($restarted.process -is [Diagnostics.Process]) {
                $cleanup=Stop-NativeProcessForSafety -Process $restarted.process -UseOpenedProcess
                if (-not $cleanup.confirmed) { throw "ITL_ONDEMAND_STOP_FAILED: restarted backend PID $($restarted.process.Id) cleanup is unconfirmed: $($cleanup.error)" }
            } else { Stop-Process -Id $restarted.process.Id -Force -ErrorAction SilentlyContinue }
        }
        foreach ($child in $ownedChildren) {
            if (-not (Wait-ItlOnDemandProcessExit -ProcessId $child.process.Id -TimeoutSeconds 15)) {
                throw "ITL_ONDEMAND_STOP_FAILED: owned TestClient PID $($child.process.Id) is still running; leases were retained."
            }
        }
        if ($ownedManager -and -not (Wait-ItlOnDemandProcessExit -ProcessId ([int]$runtimeState.pid) -TimeoutSeconds 15)) {
            throw "ITL_ONDEMAND_STOP_FAILED: owned backend PID $($runtimeState.pid) is still running; leases were retained."
        }
        foreach ($restarted in $restartedManagers) {
            if (-not (Wait-ItlOnDemandProcessExit -ProcessId $restarted.process.Id -TimeoutSeconds 15)) {
                throw "ITL_ONDEMAND_STOP_FAILED: restarted backend PID $($restarted.process.Id) is still running; leases were retained."
            }
        }
        # A port is verified closed only behind a process this stop ended. After
        # an exited owner, a remaining listener is not ours; the port allocator
        # skips a port that cannot be bound, so the lease is released anyway.
        $backendPort = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "port" -Default 0) -Default 0
        if ($backendPort -gt 0 -and (-not $managerGone -or $restartedManagers.Count -gt 0) -and (Test-TcpPortOpen -Port $backendPort)) {
            throw "ITL_ONDEMAND_STOP_FAILED: backend port $backendPort is still open for $Family/$InstanceId; leases were retained."
        }
        $ownedTestClientPort = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPort" -Default 0) -Default 0
        if ($ownedTestClientPort -gt 0 -and -not $testClientGone -and (Test-TcpPortOpen -Port $ownedTestClientPort)) {
            throw "ITL_ONDEMAND_STOP_FAILED: TestClient port $ownedTestClientPort is still open for $Family/$InstanceId; leases were retained."
        }
        $portFamily = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "portFamily" -Default (Get-ItlOnDemandPortFamily -Family $Family))
        $key = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "portKey" -Default "")
        if (-not $key) {
            throw "ITL_ONDEMAND_OWNERSHIP_MISSING: runtime state has no port ownership key: $Family/$InstanceId"
        }
        $portLeaseToken = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "portLeaseToken" -Default "")
        Release-ItlOnDemandManagedPortLease -Family $portFamily -Key $key -LeaseToken $portLeaseToken
        $testClientPortFamily = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortFamily" -Default "")
        $testClientPortKey = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortKey" -Default "")
        $testClientPortLeaseToken = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortLeaseToken" -Default "")
        if ($testClientPortFamily -and $testClientPortKey) {
            Release-ItlOnDemandManagedPortLease -Family $testClientPortFamily -Key $testClientPortKey -LeaseToken $testClientPortLeaseToken
        }
        $paramsPath = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "vanessaParamsPath" -Default "")
        if ($paramsPath -and (Test-Path -LiteralPath $paramsPath -PathType Leaf)) { Remove-Item -LiteralPath $paramsPath -Force }
        if ($Family -eq "vanessa-ui") {
            # The owned TestClient (the channel consumer) has exited above.
            [void](Remove-VanessaAgentClientCodeChannel -Root (Get-ItlOnDemandVanessaClientCodeRoot -InstanceId $InstanceId))
        }
        if ($claimedPath) { Remove-Item -LiteralPath $claimedPath -Force }
        return [pscustomobject]@{ schemaVersion = 2; status = "stopped"; family = $Family; instanceId = $InstanceId; pid = 0; port = 0; testClientPort = 0; url = "" }
    } catch {
        # Keep the visible registration for its exact owner continuation.
        throw
    }
}

function Get-ItlOnDemandBackendRuntimeHealth {
    param([Parameter(Mandatory = $true)][object]$RuntimeState)

    $processId = ConvertTo-IntOrDefault -Value $RuntimeState.pid -Default 0
    $port = ConvertTo-IntOrDefault -Value $RuntimeState.port -Default 0
    if ($port -le 0) {
        return [pscustomobject]@{ stale = $false; status = "invalid-registration"; pidAlive = $false; portOpen = $false; owned = $false }
    }
    $portOwnership = Get-ItlOnDemandPortOwnership -Port $port -ProcessId $processId -RetryUntil (New-ItlPortOwnershipDeadline)
    # unknown is neither open nor closed and never makes an instance stale.
    $portOpen = $portOwnership.status -eq 'proven'
    $portClosed = $portOwnership.status -eq 'absent'
    $portDiagnostic = [string]$portOwnership.diagnostic
    if ($processId -le 0) {
        $runtimeStatus = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "status" -Default "")
        $startingAtText = [string](Get-ConfigValueFromObject -Object $RuntimeState -Path "startingAt" -Default "")
        $startingAt = [datetime]::MinValue
        $startingAtKnown = [datetime]::TryParse($startingAtText, [ref]$startingAt)
        $startingRegistrationUnexpired = $runtimeStatus -eq "starting" -and
            (-not $startingAtKnown -or ((Get-Date).ToUniversalTime() - $startingAt.ToUniversalTime()).TotalSeconds -lt 300)
        return [pscustomobject]@{
            stale = $portClosed -and -not $startingRegistrationUnexpired
            status = $(if ($portOpen) { "startup-port-open-ownership-unverified" } elseif ($startingRegistrationUnexpired) { "startup-registration-unexpired" } elseif (-not $portClosed) { "startup-port-unverified" } else { "startup-no-process-port-closed" })
            pidAlive = $false; portOpen = $portOpen; owned = $false; portDiagnostic = $portDiagnostic
        }
    }
    $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
    $pidAlive = $null -ne $process
    if (-not $pidAlive) {
        # An exited backend is stale whatever still listens on its port: the
        # owned stop retires it without a port owner proof.
        return [pscustomobject]@{
            stale = $true
            status = $(if ($portOpen) { "pid-dead-port-open" } elseif (-not $portClosed) { "pid-dead-port-unverified" } else { "pid-dead" })
            pidAlive = $false; portOpen = $portOpen; owned = $false; portDiagnostic = $portDiagnostic
        }
    }
    $owned = Test-ItlOnDemandOwnedProcess -RuntimeState $RuntimeState
    if (-not $owned -and (Test-ItlOnDemandRegisteredProcessGone -Proof (Get-ItlOnDemandProcessOwnershipProof -RuntimeState $RuntimeState))) {
        # The PID now names a process with another start time.
        return [pscustomobject]@{ stale = $true; status = "pid-reused"; pidAlive = $false; portOpen = $portOpen; owned = $false; portDiagnostic = $portDiagnostic }
    }
    if (-not $owned) {
        return [pscustomobject]@{ stale = $false; status = "ownership-unverified"; pidAlive = $true; portOpen = $portOpen; owned = $false; portDiagnostic = $portDiagnostic }
    }
    # Positive launch-failure marker only; a long readiness alone is never stale.
    if ([string](Get-StateValue $RuntimeState 'status' '') -ceq 'start-unconfirmed') {
        return [pscustomobject]@{ stale = $true; status = "owned-start-unconfirmed"; pidAlive = $true; portOpen = $portOpen; owned = $true; portDiagnostic = $portDiagnostic }
    }
    if ($portClosed) {
        return [pscustomobject]@{ stale = $true; status = "owned-pid-port-unavailable"; pidAlive = $true; portOpen = $false; owned = $true; portDiagnostic = $portDiagnostic }
    }
    if (-not $portOpen) {
        return [pscustomobject]@{ stale = $false; status = "owned-pid-port-unverified"; pidAlive = $true; portOpen = $false; owned = $true; portDiagnostic = $portDiagnostic }
    }
    return [pscustomobject]@{ stale = $false; status = "healthy"; pidAlive = $true; portOpen = $true; owned = $true; portDiagnostic = $portDiagnostic }
}

function Recover-ItlOnDemandBackendInstance {
    param(
        [string]$Family,
        [string]$InstanceId,
        [string]$ReplacementInstanceId,
        [int]$ExpectedPid,
        [int]$ExpectedPort,
        [string]$CatalogSha256,
        [string]$AuxiliaryContour = "",
        [object]$ServiceAdmissionPlan = $null,
        [AllowNull()][object]$Invocation = $null,
        [AllowNull()][object]$ExpectedBackend = $null
    )
    Invoke-WithItlOnDemandRuntimeMutation -Family $Family -InstanceIds @($InstanceId,$ReplacementInstanceId) -OwnerFunction 'Recover-ItlOnDemandBackendInstanceCore' -OwnerArguments $PSBoundParameters -ReserveDevBranchRuntimes:($Family -eq 'vanessa-ui' -or -not $AuxiliaryContour)
}

function Recover-ItlOnDemandBackendInstanceCore {
    param(
        [string]$Family,
        [string]$InstanceId,
        [string]$ReplacementInstanceId,
        [int]$ExpectedPid,
        [int]$ExpectedPort,
        [string]$CatalogSha256,
        [string]$AuxiliaryContour = "",
        [object]$ServiceAdmissionPlan = $null,
        [AllowNull()][object]$Invocation = $null,
        [AllowNull()][object]$ExpectedBackend = $null
    )
    Assert-ItlOnDemandRuntimeMutation -Family $Family -InstanceId $InstanceId
    Assert-ItlOnDemandRuntimeMutation -Family $Family -InstanceId $ReplacementInstanceId

    $runtimeState = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
    if ($null -eq $runtimeState) {
        $launchProof = Get-ItlOnDemandCallerLaunchProof -ExpectedBackend $ExpectedBackend -Family $Family -InstanceId $InstanceId -ExpectedPid $ExpectedPid -ExpectedPort $ExpectedPort
        Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership -LaunchProof $launchProof | Out-Null
        return (Start-ItlOnDemandBackendInstance -Family $Family -InstanceId $ReplacementInstanceId -CatalogSha256 $CatalogSha256 -AuxiliaryContour $AuxiliaryContour -ServiceAdmissionPlan $ServiceAdmissionPlan)
    }
    if ([int]$runtimeState.pid -ne $ExpectedPid -or [int]$runtimeState.port -ne $ExpectedPort) {
        throw "ITL_ONDEMAND_RECOVERY_IDENTITY_CHANGED: registered PID/port no longer match $Family/$InstanceId."
    }
    $health = Get-ItlOnDemandBackendRuntimeHealth -RuntimeState $runtimeState
    if (-not $health.stale) {
        throw "ITL_ONDEMAND_RECOVERY_NOT_STALE: status=$($health.status) pidAlive=$($health.pidAlive) portOpen=$($health.portOpen) owned=$($health.owned). Port evidence: $($health.portDiagnostic)"
    }
    Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership | Out-Null
    return (Start-ItlOnDemandBackendInstance -Family $Family -InstanceId $ReplacementInstanceId -CatalogSha256 $CatalogSha256 -AuxiliaryContour $AuxiliaryContour -ServiceAdmissionPlan $ServiceAdmissionPlan)
}

function Confirm-ItlOnDemandBackendRunning {
    param([string]$Family, [string]$InstanceId, [int]$ExpectedPid, [int]$ExpectedPort, [string]$CatalogSha256)
    Invoke-WithItlOnDemandRuntimeMutation -Family $Family -InstanceIds @($InstanceId) -OwnerFunction 'Confirm-ItlOnDemandBackendRunningCore' -OwnerArguments $PSBoundParameters
}

function Confirm-ItlOnDemandBackendRunningCore {
    param(
        [string]$Family,
        [string]$InstanceId,
        [int]$ExpectedPid,
        [int]$ExpectedPort,
        [string]$CatalogSha256
    )
    Assert-ItlOnDemandRuntimeMutation -Family $Family -InstanceId $InstanceId
    $runtimeState = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
    if ($null -eq $runtimeState) {
        throw "ITL_ONDEMAND_READINESS_STATE_MISSING: no registered runtime for $Family/$InstanceId."
    }
    if ([int]$runtimeState.pid -ne $ExpectedPid -or [int]$runtimeState.port -ne $ExpectedPort -or [string]$runtimeState.catalogSha256 -ne $CatalogSha256) {
        throw "ITL_ONDEMAND_READINESS_IDENTITY_CHANGED: registered PID/port/catalog no longer match $Family/$InstanceId."
    }
    $ownership = Get-ItlOnDemandProcessOwnershipProof -RuntimeState $runtimeState
    if (-not [bool]$ownership.owned) {
        throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=$($ownership.failedPredicate) expected='$($ownership.expected)' actual='$($ownership.actual)' pid=$ExpectedPid family=$Family instanceId=$InstanceId; state and leases were retained."
    }
    $portOwnership = Get-ItlOnDemandPortOwnership -Port $ExpectedPort -ProcessId $ExpectedPid -RetryUntil (New-ItlPortOwnershipDeadline)
    if ($portOwnership.decision -ne 'owned') {
        # The process is ours but the launch is unconfirmed: record the positive
        # marker before failing so health and owned recovery can restart it.
        $marker = Set-ItlOnDemandStartUnconfirmed -RuntimeState $runtimeState
        throw "ITL_ONDEMAND_READINESS_IDENTITY_UNVERIFIED: port $ExpectedPort is not proven to be owned by backend PID $ExpectedPid; state and leases were retained; $marker. Port evidence: $($portOwnership.diagnostic)"
    }
    $runningState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values ([ordered]@{
        status = "running"
        readiness = "mcp-handshake-catalog-verified"
        runningAt = (Get-Date).ToUniversalTime().ToString("o")
        portOwnerPidVerified = $true
    })
    Set-ItlOnDemandManagedPortLeaseStatus `
        -Family ([string](Get-ConfigValueFromObject -Object $runningState -Path "portFamily" -Default "")) `
        -Key ([string](Get-ConfigValueFromObject -Object $runningState -Path "portKey" -Default "")) `
        -LeaseToken ([string](Get-ConfigValueFromObject -Object $runningState -Path "portLeaseToken" -Default "")) `
        -Status "running" `
        -ProcessId $ExpectedPid
    Write-ItlOnDemandRuntimeState -RuntimeState $runningState | Out-Null
    return $runningState
}

function Set-ItlOnDemandRuntimeStateValues {
    param([object]$RuntimeState, [System.Collections.IDictionary]$Values)
    $stateHash = ConvertTo-Agent1cHashtable -Object $RuntimeState
    foreach ($entry in $Values.GetEnumerator()) {
        $stateHash[[string]$entry.Key] = $entry.Value
    }
    return [pscustomobject]$stateHash
}

function Test-ItlOnDemandVanessaPlatformLicenseUnavailableLog {
    param([AllowNull()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $text = Read-Utf8Text -Path $Path
        $licenseCompositionMarker = ConvertFrom-Utf8Base64 "0YLQtdC60YPRidC40Lwg0YHQvtGB0YLQsNCy0L7QvCDQu9C40YbQtdC90LfQuNC5"
        return $text.IndexOf($licenseCompositionMarker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $text -match '(?i)(license\s+(?:limit|is not available)|HTTP:\s*Forbidden)'
    } catch {
        return $false
    }
}

function Get-ItlPerformanceTestClientContext {
    param([object]$State)
    if (-not $env:ITL_PERFORMANCE_CONTEXT) { return $null }
    $path = [IO.Path]::GetFullPath($env:ITL_PERFORMANCE_CONTEXT)
    $context = Read-Utf8Text -Path $path | ConvertFrom-Json
    if ([string]$context.jobId -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}$' -or
        'measure' -notin @($context.operations)) {
        throw 'ITL_PERFORMANCE_JOB_INVALID'
    }
    if ([IO.Path]::GetFullPath([string]$context.target.workspace) -ne [IO.Path]::GetFullPath($script:ProjectRoot) -or
        [string]$context.target.infoBase.kind -ne [string]$State.infoBaseKind -or
        [string]$context.target.infoBase.path -ne [string]$State.devBranchInfoBasePath) {
        throw 'ITL_PERFORMANCE_TARGET_MISMATCH'
    }
    $debuggerUrl = [string](Get-ConfigValueFromObject -Object $context -Path 'rdbg.url' -Default '')
    if ($debuggerUrl) {
        $uri = $null
        if (-not [Uri]::TryCreate($debuggerUrl, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -notin @('http','https') -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            $uri.AbsolutePath -ne '/' -or ($State.infoBaseKind -eq 'file' -and -not $uri.IsLoopback)) {
            throw 'ITL_PERFORMANCE_DEBUGGER_URL_INVALID'
        }
    }
    return [pscustomobject]@{ jobId=[string]$context.jobId; runDirectory=(Split-Path -Parent $path); debuggerUrl=$debuggerUrl }
}

function Write-ItlPerformanceTestClientLaunch {
    param([object]$Context, [object]$RuntimeState, [object]$State, [object]$Process)
    if ($null -eq $Context) { return }
    $record = [ordered]@{
        jobId=$Context.jobId
        pid=$Process.Id
        startedAt=$Process.StartTime.ToUniversalTime().ToString('o')
        infoBase=@{ kind=[string]$State.infoBaseKind; path=[string]$State.devBranchInfoBasePath }
        ownershipKind='itl-broker'
        instanceId=[string]$RuntimeState.instanceId
        debuggerUrl=$Context.debuggerUrl
    }
    $path = Join-Path $Context.runDirectory ('onec-process-' + $Process.Id + '.json')
    Write-Utf8TextAtomic -Path $path -Value ($record | ConvertTo-Json -Depth 8)
}

function Ensure-ItlOnDemandVanessaTestClient {
    param([string]$InstanceId)
    Invoke-WithItlOnDemandRuntimeMutation -Family 'vanessa-ui' -InstanceIds @($InstanceId) -OwnerFunction 'Ensure-ItlOnDemandVanessaTestClientCore' -OwnerArguments $PSBoundParameters
}

function Ensure-ItlOnDemandVanessaTestClientCore {
    param([string]$InstanceId)
    Assert-ItlOnDemandRuntimeMutation -Family 'vanessa-ui' -InstanceId $InstanceId

    $runtimeState = Read-ItlOnDemandRuntimeState -Family "vanessa-ui" -InstanceId $InstanceId
    if ($null -eq $runtimeState) {
        throw "ITL_ONDEMAND_RUNTIME_STATE_MISSING: no registered runtime for vanessa-ui/$InstanceId."
    }
    $managerOwnership = Get-ItlOnDemandProcessOwnershipProof -RuntimeState $runtimeState
    if (-not [bool]$managerOwnership.owned) {
        throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=$($managerOwnership.failedPredicate) expected='$($managerOwnership.expected)' actual='$($managerOwnership.actual)' pid=$($runtimeState.pid) family=vanessa-ui instanceId=$InstanceId."
    }
    if (-not (Test-TcpPortOpen -Port ([int]$runtimeState.port))) {
        throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=backendPort expected='open' actual='closed' pid=$($runtimeState.pid) family=vanessa-ui instanceId=$InstanceId."
    }

    $state = Read-CurrentDevBranchStateForRoctupMcp -Operation "ITL on-demand Vanessa TestClient"
    $targetUser = [string](Get-EnvValue -Name "IB_USER")
    $targetPassword = [string](Get-EnvValue -Name "IB_PASSWORD")
    $runtimeContour = [string](Get-StateValue -State $runtimeState -Name "auxiliaryContour" -Default "")
    if ($runtimeContour) {
        $contour = Get-AuxiliaryContour -Name $runtimeContour
        $connection = Get-AuxiliaryContourConnection -Contour $contour
        $stateHash = ConvertTo-Agent1cHashtable -Object $state
        $stateHash["devBranchInfoBasePath"] = $connection.path
        $stateHash["infoBaseKind"] = $connection.kind
        $stateHash["auxiliaryContour"] = $contour.name
        $state = [pscustomobject]$stateHash
        $targetUser = $connection.user
        $targetPassword = $connection.password
    } else {
        $state = Assert-DevBranchApplicationReady -State $state -Operation "ITL on-demand Vanessa TestClient start"
    }
    $performanceContext = Get-ItlPerformanceTestClientContext -State $state
    $performanceJobId = [string](Get-ConfigValueFromObject -Object $runtimeState -Path 'performanceJobId' -Default '')
    if ($performanceJobId -and ($null -eq $performanceContext -or $performanceContext.jobId -cne $performanceJobId)) {
        throw 'ITL_PERFORMANCE_RUNTIME_OWNER_MISMATCH'
    }
    if ($performanceJobId -and [string](Get-ConfigValueFromObject -Object $runtimeState -Path 'performanceDebuggerUrl' -Default '') -cne $performanceContext.debuggerUrl) {
        throw 'ITL_PERFORMANCE_DEBUGGER_CHANGED'
    }
    $testClientPort = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPort" -Default 0) -Default 0
    $recordedPid = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPid" -Default 0) -Default 0
    $previousPid = 0
    $previousState = ""
    if ($testClientPort -le 0) {
        throw "ITL_ONDEMAND_OWNERSHIP_MISSING: runtime state has no Vanessa TestClient port."
    }

    if ($recordedPid -gt 0) {
        if ($null -ne $performanceContext -and $performanceContext.jobId -cne $performanceJobId) {
            throw 'ITL_PERFORMANCE_EXISTING_CLIENT_NOT_ADOPTED'
        }
        $recordedProcess = Get-Process -Id $recordedPid -ErrorAction SilentlyContinue
        $owned = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $runtimeState)
        if ($null -ne $recordedProcess -and $owned.Count -eq 0) {
            throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=testClientOwnership expected='registered exact child' actual='unverified' pid=$recordedPid family=vanessa-ui instanceId=$InstanceId."
        }
        if ($owned.Count -eq 1 -and (Test-TcpPortOpen -Port $testClientPort)) {
            Write-ItlPerformanceTestClientLaunch -Context $performanceContext -RuntimeState $runtimeState -State $state -Process $owned[0].process
            $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
                schemaVersion = 4
                testClientState = "port-ready"
                testClientReused = $true
                previousTestClientPid = 0
                previousTestClientState = ""
            }
            Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
            return $runtimeState
        }
        if ($owned.Count -eq 1) {
            Stop-Process -Id $recordedPid -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
            if ($null -ne (Get-Process -Id $recordedPid -ErrorAction SilentlyContinue)) {
                throw "ITL_ONDEMAND_STOP_FAILED: owned TestClient PID $recordedPid is still running."
            }
        }
        $previousPid = $recordedPid
        $previousState = "exited"
        $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
            schemaVersion = 4
            testClientState = "exited"
            testClientPid = 0
            testClientProcessStartTime = ""
            testClientExecutablePath = ""
            testClientOwnershipMarkers = @()
            testClientLogPath = ""
        }
        Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
    }

    $managerPid = ConvertTo-IntOrDefault -Value (Get-ConfigValueFromObject -Object $runtimeState -Path "pid" -Default 0) -Default 0
    if ((Test-VanessaTestPortOwnedByState -State $state -Port $testClientPort -ExcludeProcessId $managerPid) -or
        (Test-VanessaTestPortUsedByForeignProcess -State $state -Port $testClientPort -ExcludeProcessId $managerPid)) {
        throw "ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=testClientPortOwnership expected='free or registered exact child' actual='unregistered owner' port=$testClientPort family=vanessa-ui instanceId=$InstanceId."
    }
    $testClientResult = $null
    $performanceArgs = @()
    if ($null -ne $performanceContext -and $performanceContext.debuggerUrl) {
        $performanceArgs = @('/DEBUG', '-http', '/DEBUGGERURL', $performanceContext.debuggerUrl)
    }
    $sessionWait = Get-OneCSessionWaitParameters
    # Only a backend whose Vanessa received the window channel can serve a hidden
    # client; the group must be ready before the client starts.
    $windowGroupDirectory = [string](Get-ConfigValueFromObject -Object $runtimeState -Path "windowGroupDirectory" -Default "")
    $windowGroup = if ($windowGroupDirectory) { Start-ItlWindowHelperGroup -Directory $windowGroupDirectory -Owner vanessa-ui } else { $null }
    $hiddenTestClient = $null -ne $windowGroup -and [bool]$windowGroup.ready
    try {
        $testClientResult = Start-EnterpriseBackground `
            -InfoBasePath $state.devBranchInfoBasePath `
            -InfoBaseKind $state.infoBaseKind `
            -User $targetUser `
            -Password $targetPassword `
            -UseTestClient `
            -HiddenTestClient:$hiddenTestClient `
            -TestClientPort $testClientPort `
            @sessionWait `
            -EnterpriseArgs $performanceArgs
        if ($hiddenTestClient) { Add-ItlWindowHelperRoot -Group $windowGroup -ProcessId ([int]$testClientResult.process.Id) | Out-Null }
        $process = Get-Process -Id $testClientResult.process.Id -ErrorAction Stop
        $platformPath = Resolve-Agent1cFullPath -Path $testClientResult.executablePath
        $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
            schemaVersion = 4
            testClientState = "process-started"
            testClientPid = $process.Id
            testClientProcessStartTime = $process.StartTime.ToUniversalTime().ToString("o")
            testClientExecutablePath = $platformPath
            testClientOwnershipMarkers = @([string]$state.devBranchInfoBasePath, "/TESTCLIENT", "-TPort $testClientPort")
            testClientLogPath = $testClientResult.logPath
            testClientReused = $false
            previousTestClientPid = $previousPid
            previousTestClientState = $previousState
            testClientWindowMode = $(if ($hiddenTestClient) { "hidden" } else { "visible" })
            windowHelperWarning = $(if ($null -ne $windowGroup) { [string]$windowGroup.warning } else { "" })
        }
        if ($null -ne $performanceContext) {
            $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
                performanceJobId=$performanceContext.jobId
                performanceDebuggerUrl=$performanceContext.debuggerUrl
            }
        }
        Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
        if (-not (Wait-ItlOnDemandTestClientPortReady -Process $process -Port $testClientPort -TimeoutSeconds 120)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
                testClientState = "exited"
            }
            Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
            if (Test-ItlOnDemandVanessaPlatformLicenseUnavailableLog -Path $testClientResult.logPath) {
                throw "ITL_VANESSA_PLATFORM_LICENSE_UNAVAILABLE: TestClient exited during startup and its safe log markers report an unavailable platform license."
            }
            throw "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED: owned TestClient process did not open port $testClientPort. Log: $($testClientResult.logPath)"
        }
        Set-ItlOnDemandManagedPortLeaseStatus `
            -Family ([string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortFamily" -Default "")) `
            -Key ([string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortKey" -Default "")) `
            -LeaseToken ([string](Get-ConfigValueFromObject -Object $runtimeState -Path "testClientPortLeaseToken" -Default "")) `
            -Status "running" `
            -ProcessId $process.Id
        $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values @{
            testClientState = "port-ready"
        }
        Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
        Write-ItlPerformanceTestClientLaunch -Context $performanceContext -RuntimeState $runtimeState -State $state -Process $process
        return $runtimeState
    } catch {
        if ($null -ne $testClientResult -and $null -ne $testClientResult.process) {
            Stop-Process -Id $testClientResult.process.Id -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function New-ItlOnDemandDatabaseConnection {
    param([string]$Kind, [string]$Path)

    if ($Kind -notin @('file', 'server') -or [string]::IsNullOrWhiteSpace($Path)) {
        throw 'ITL_ONDEMAND_DATABASE_IDENTITY_REQUIRED: database kind and path must be known before execution.'
    }
    if ($Kind -eq 'file') { $Path = Resolve-ProjectPath $Path }
    return [pscustomobject]@{ kind = $Kind; path = $Path }
}

function Get-ItlOnDemandRuntimeDatabaseConnections {
    param([object]$RuntimeState, [string]$Family, [object]$FallbackTarget)

    $oldTarget = [string](Get-StateValue $RuntimeState 'infoBasePath' '')
    $oldKind = [string](Get-StateValue $RuntimeState 'infoBaseKind' '')
    $managerPath = [string](Get-StateValue $RuntimeState 'managerInfoBasePath' '')
    $managerKind = [string](Get-StateValue $RuntimeState 'managerInfoBaseKind' '')
    if ($Family -eq 'vanessa-ui' -and -not $managerPath) {
        throw 'ITL_ONDEMAND_DATABASE_IDENTITY_REQUIRED: existing Vanessa manager connection is missing.'
    }
    if (-not $oldKind -and (Test-ItlOnDemandInfoBaseMatch -First $oldTarget -Second $FallbackTarget.path)) {
        $oldKind = $FallbackTarget.kind
    }
    if (-not $oldKind -and $Family -eq 'roctup' -and (Test-ItlOnDemandInfoBaseMatch -First $oldTarget -Second $managerPath)) {
        $oldKind = $managerKind
    }
    New-ItlOnDemandDatabaseConnection -Kind $oldKind -Path $oldTarget
    if ($managerPath) { New-ItlOnDemandDatabaseConnection -Kind $managerKind -Path $managerPath }
}

function Get-ItlExecutionGuardSettings {
    $root = [string](Get-Setting -EnvName 'ITL_EXECUTION_GUARD_ROOT' -ConfigName 'executionGuard.root' -Default '')
    if (-not $root) {
        $root = [string][Environment]::GetEnvironmentVariable('ITL_TEST_EXECUTION_GUARD_FALLBACK_ROOT', 'Process')
        if (-not $root) { $root = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'ITL\execution-guards-v2' }
    }
    $timeout = 0.0
    $timeoutText = [string](Get-Setting -EnvName 'ITL_EXECUTION_GUARD_WAIT_TIMEOUT_SECONDS' -ConfigName 'executionGuard.waitTimeoutSeconds' -Default '3600')
    if (-not [double]::TryParse($timeoutText, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$timeout) -or
        [double]::IsNaN($timeout) -or [double]::IsInfinity($timeout) -or $timeout -lt 0 -or $timeout -gt 86400) {
        throw 'EXECUTION_GUARD_WAIT_TIMEOUT_INVALID'
    }
    return [pscustomobject]@{ root=(Resolve-ProjectPath $root); waitTimeoutSeconds=$timeout
        python=[string](Get-Setting -EnvName 'ITL_EXECUTION_GUARD_PYTHON' -ConfigName 'executionGuard.python' -Default '') }
}

function Get-ItlOnDemandExecutionPlan {
    param([ValidateSet('roctup', 'vanessa-ui')][string]$Family, [string]$InstanceId,
        [string]$AuxiliaryContour = '', [object]$PreviousServicePlan = $null)

    $primary = Read-CurrentDevBranchStateForRoctupMcp -Operation 'ITL execution planning'
    $primaryBase = $null
    if ($Family -eq 'vanessa-ui' -or -not $AuxiliaryContour) {
        $primaryBase = New-ItlOnDemandDatabaseConnection -Kind $primary.infoBaseKind -Path $primary.devBranchInfoBasePath
    }
    $target = $primaryBase
    if ($AuxiliaryContour) {
        $contour = Get-AuxiliaryContour -Name $AuxiliaryContour
        $connection = Get-AuxiliaryContourConnection -Contour $contour
        $target = New-ItlOnDemandDatabaseConnection -Kind $connection.kind -Path $connection.path
    }
    $bases = @($target)
    $servicePlan = $null
    if ($Family -eq 'vanessa-ui') {
        # Vanessa preparation owns primary tooling even for an auxiliary UI target.
        $bases += $primaryBase
        $candidate = $(if ($null -ne $PreviousServicePlan) { [string]$PreviousServicePlan.generation } else { '' })
        $servicePlan = Get-VanessaServiceInfoBasePlan -State $primary -CandidateGeneration $candidate
        $bases += New-ItlOnDemandDatabaseConnection -Kind $servicePlan.kind -Path $servicePlan.path
    }
    $existing = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
    if ($null -ne $existing) {
        # Replacement/cleanup must also reserve the old runtime's resources.
        # Unknown legacy kinds are not inferred from connection-string syntax.
        $bases += @(Get-ItlOnDemandRuntimeDatabaseConnections -RuntimeState $existing -Family $Family -FallbackTarget $target)
    }
    $guard = Get-ItlExecutionGuardSettings
    $unique = @{}
    foreach ($base in $bases) { $unique[($base.kind + '|' + $base.path).ToLowerInvariant()] = $base }
    return [pscustomobject][ordered]@{
        schemaVersion = 2; family = $Family; projectRoot = $script:ProjectRoot; instanceId = $InstanceId
        guardRoot = $guard.root; executionHost = [Environment]::MachineName.ToLowerInvariant()
        waitTimeoutSeconds = $guard.waitTimeoutSeconds; python = $guard.python
        bases = @($unique.Keys | Sort-Object | ForEach-Object { $unique[$_] })
        primaryBase = $primaryBase; targetBase = $target; servicePlan = $servicePlan; auxiliaryContour = $AuxiliaryContour
        runtimePresent = ($null -ne $existing)
    }
}

function Read-ItlOnDemandExecutionInvocation {
    param([string]$Family, [string]$AuxiliaryContour, [string]$Operation = '')

    $raw = [Environment]::GetEnvironmentVariable('ITL_EXECUTION_INVOCATION', 'Process')
    if (-not $raw) { return $null }
    try { $context = $raw | ConvertFrom-Json -ErrorAction Stop } catch { throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_INVALID' }
    if ([int](Get-StateValue $context 'schemaVersion' 0) -eq 3) {
        if ($Operation -cne 'stop' -or [string]$context.kind -cne 'owned-idle-stop' -or [string]$context.family -cne $Family -or
            -not [string]::Equals([string]$context.projectRoot,$script:ProjectRoot,[StringComparison]::OrdinalIgnoreCase) -or
            $env:ITL_EXECUTION_CONTEXT -or $env:ITL_EXECUTION_CONTEXT_KEY -or $null -eq $context.expectedBackend) {
            throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_INVALID: process-only proof authorizes only exact idle stop.'
        }
        return $context
    }
    $plan = Get-StateValue $context 'plan' $null
    if ([int](Get-StateValue $context 'schemaVersion' 0) -ne 2 -or $null -eq (Get-StateValue $context 'context' $null) -or
        [int](Get-StateValue $plan 'schemaVersion' 0) -ne 2 -or
        [string](Get-StateValue $plan 'family' '') -cne $Family -or [string](Get-StateValue $plan 'auxiliaryContour' '') -cne $AuxiliaryContour -or
        -not [string]::Equals([string](Get-StateValue $plan 'projectRoot' ''), $script:ProjectRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_INVALID'
    }
    return $context
}

function Confirm-ItlOnDemandExecutionInvocation {
    param([object]$Invocation, [string]$Operation, [string]$Family, [string]$InstanceId,
        [string]$AuxiliaryContour = '')

    if ($Operation -eq 'stop-all') { throw 'ITL_ONDEMAND_DATABASE_SCOPE_INVALID: single-instance ownership cannot authorize stop-all.' }
    $plan = $Invocation.plan
    $fresh = $null
    if ($Operation -in @('ensure', 'recover')) {
        $fresh = Get-ItlOnDemandExecutionPlan -Family $Family -InstanceId $InstanceId -AuxiliaryContour $AuxiliaryContour -PreviousServicePlan $plan.servicePlan
        foreach ($name in @('primaryBase', 'targetBase')) {
            $before = Get-StateValue $plan $name $null
            $after = Get-StateValue $fresh $name $null
            if (($null -eq $before) -ne ($null -eq $after) -or
                ($null -ne $before -and ([string]$before.kind -cne [string]$after.kind -or
                    -not (Test-ItlOnDemandInfoBaseMatch -First $before.path -Second $after.path)))) {
                throw 'ITL_ONDEMAND_DATABASE_PLAN_CHANGED: target identity changed after planning.'
            }
        }
        if ($null -ne $plan.servicePlan) {
            $before = $plan.servicePlan
            $after = $fresh.servicePlan
            if ($null -eq $after -or [string]$before.generation -cne [string]$after.generation -or
                -not (Test-ItlOnDemandInfoBaseMatch -First $before.path -Second $after.path) -or
                [string]$before.template.sha256 -cne [string]$after.template.sha256 -or
                [string]$before.template.user -cne [string]$after.template.user) {
                throw 'ITL_ONDEMAND_DATABASE_PLAN_CHANGED: manager identity or template changed after planning.'
            }
            # The same reserved manager may become a qualified reusable base
            # after our first ensure. Pass the freshly verified generation.
        }
        $bases = @($fresh.bases)
    } else {
        $state = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
        # Without a registration the guarded resources stay the planned ones;
        # the stop itself only touches what the calling facade launched.
        $bases = @($plan.bases)
        if ($null -ne $state) {
            $bases = @(Get-ItlOnDemandRuntimeDatabaseConnections -RuntimeState $state -Family $Family -FallbackTarget $plan.targetBase)
        }
    }
    $planned = @($plan.bases | ForEach-Object { ([string]$_.kind + '|' + [string]$_.path).ToLowerInvariant().TrimEnd('/','\') })
    foreach ($base in $bases) {
        $key = ([string]$base.kind + '|' + [string]$base.path).ToLowerInvariant().TrimEnd('/','\')
        if ($planned -notcontains $key) { throw 'ITL_ONDEMAND_EXECUTION_RESOURCE_EXPANSION_FORBIDDEN' }
    }
    return $fresh
}

# Observation of a failed backend launch, written before cleanup. ROCTUP records
# every failed start; Vanessa records each launch whose backend exited early.
function Write-ItlOnDemandStartupFailureDiagnostic {
    param([string]$InstanceId, [object]$State, [object]$RuntimeState, [object]$LaunchResult,
        [int]$Port, [string]$BackendVersion, [string]$Stage, [datetime]$StartedAt,
        [long]$ElapsedMilliseconds, [string]$StartupMessage, [string]$Password,
        [ValidateSet('roctup', 'vanessa-ui')][string]$Family = 'roctup', [int]$Attempt = 1)

    # Observation only: this file is never an ownership or recovery proof.
    $redact = { param([string]$Text, [int]$Limit)
        if ($Password) { $Text = $Text.Replace($Password, '[redacted]') }
        if ($Text.Length -gt $Limit) { $Text = $Text.Substring(0, $Limit) }
        return $Text
    }
    $observation = [ordered]@{ pid = $null; processStartTime = $null; executablePath = $null; state = 'unknown'; exitCode = $null }
    $logPath = ''; $logStatus = 'unknown'; $logBytes = $null; $logExcerpt = ''; $logTruncated = $false
    if ($null -ne $LaunchResult) {
        $logPath = [string](Get-StateValue $LaunchResult 'logPath' '')
        $observation.executablePath = Get-StateValue $LaunchResult 'executablePath' $null
        # Do not use the string-oriented state reader for a Process: ToString()
        # itself throws after exit, precisely when startup evidence is needed.
        $processProperty = $LaunchResult.PSObject.Properties['process']
        $launchedProcess = if ($null -ne $processProperty) { $processProperty.Value } else { $null }
        if ($null -ne $launchedProcess) {
            try { $observation.pid = $launchedProcess.Id } catch { }
            try { $observation.processStartTime = $launchedProcess.StartTime.ToUniversalTime().ToString('o') } catch { }
            try {
                $launchedProcess.Refresh()
                if ($launchedProcess.HasExited) {
                    $observation.state = 'exited'
                    try { $observation.exitCode = $launchedProcess.ExitCode } catch { }
                } else { $observation.state = 'running' }
            } catch { }
        }
    }
    # StartTime can become unavailable after exit; retain the original saved launch identity.
    if ($null -eq $observation.processStartTime) {
        $savedStart = [string](Get-StateValue $RuntimeState 'processStartTime' '')
        if ($savedStart) { $observation.processStartTime = $savedStart }
    }
    if ($logPath) {
        $reader = $null
        try {
            if (-not [IO.File]::Exists($logPath)) { $logStatus = 'missing' }
            else {
                $logBytes = ([IO.FileInfo]$logPath).Length
                $stream = [IO.FileStream]::new($logPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true), $true)
                $buffer = New-Object char[] 4096
                $count = $reader.ReadBlock($buffer, 0, $buffer.Length)
                $logExcerpt = & $redact ([string]::new($buffer, 0, $count)) 4096
                $logTruncated = $reader.Peek() -ge 0
                $logStatus = if ($logBytes -eq 0) { 'empty' } else { 'read' }
            }
        } catch { $logStatus = 'unreadable' }
        finally { if ($null -ne $reader) { $reader.Dispose() } }
    }
    $portState = 'unknown'
    if ($Port -gt 0) {
        try { $portState = if (Test-TcpPortOpen -Port $Port) { 'listening' } else { 'closed' } } catch { }
    }
    $infoBaseKind = [string](Get-StateValue $State 'infoBaseKind' '')
    $infoBasePath = [string](Get-StateValue $State 'devBranchInfoBasePath' '')
    if ($Family -eq 'vanessa-ui') {
        # The Vanessa backend opens its service infobase, not the branch infobase.
        $infoBaseKind = [string](Get-StateValue $RuntimeState 'managerInfoBaseKind' '')
        $infoBasePath = [string](Get-StateValue $RuntimeState 'managerInfoBasePath' '')
    }
    $eventLogPath = ''
    if ($infoBaseKind -eq 'file' -and $infoBasePath) {
        $candidate = Join-Path $infoBasePath '1Cv8Log'
        if (Test-Path -LiteralPath $candidate -PathType Container) { $eventLogPath = $candidate }
    }
    # Crash dumps 1C wrote to the user's default dump folders since this launch.
    $dumps = @()
    foreach ($profileRoot in @($env:LOCALAPPDATA, $env:APPDATA)) {
        if (-not $profileRoot) { continue }
        try {
            $dumpRoot = Join-Path $profileRoot '1C\1cv8\dumps'
            if (-not (Test-Path -LiteralPath $dumpRoot -PathType Container)) { continue }
            $dumps += @(Get-ChildItem -LiteralPath $dumpRoot -File -ErrorAction Stop |
                Where-Object { $_.Extension -in @('.mdmp', '.dmp') -and $_.LastWriteTimeUtc -ge $StartedAt.ToUniversalTime() } |
                Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 5 | ForEach-Object { $_.FullName })
        } catch { }
    }
    $record = [ordered]@{
        schemaVersion = 1; kind = "$Family-startup-failure-observation"; instanceId = $InstanceId; attempt = $Attempt
        capturedAt = (Get-Date).ToUniversalTime().ToString('o'); capturedBeforeCleanup = $true
        startedAt = $StartedAt.ToUniversalTime().ToString('o'); elapsedMilliseconds = $ElapsedMilliseconds; stage = $Stage
        infoBaseKind = $infoBaseKind; infoBasePath = $infoBasePath; eventLogPath = $eventLogPath; dumps = @($dumps)
        backendVersion = $BackendVersion; port = $Port; portState = $portState; process = $observation
        startupMessage = (& $redact $StartupMessage 1024)
        log = [ordered]@{ path = $logPath; status = $logStatus; bytes = $logBytes; excerpt = $logExcerpt; truncated = $logTruncated }
    }
    $label = if ($Family -eq 'roctup') { 'ROCTUP' } else { 'Vanessa' }
    $summary = "$label startup observation: stage=$Stage; process=$($observation.state); exitCode=$($observation.exitCode); port=$portState; log=$logStatus; dumps=$(@($dumps).Count)."
    try {
        $path = Join-Path (Join-Path $script:ProjectRoot 'logs/1c') ("$Family-startup-failure-" + [guid]::NewGuid().ToString('N') + '.json')
        Write-Utf8TextAtomic -Path $path -Value ($record | ConvertTo-Json -Depth 5) -RetryCount 1
        return "$summary Diagnostic: $path"
    } catch {
        return "$summary Diagnostic could not be saved: $(& $redact $_.Exception.Message 256)"
    }
}

# A Vanessa backend that exited before opening its port is named as such, with
# its exit code and the 1C refusal it logged, instead of a generic port timeout.
# ROCTUP keeps its message; its startup observation already records the exit.
function Get-ItlOnDemandBackendNotReadyMessage {
    param(
        [string]$Family,
        [int]$Port,
        [AllowNull()][object]$Process,
        [AllowEmptyString()][string]$LogPath,
        [AllowEmptyString()][string]$InfoBasePath
    )

    $exited = $Family -eq 'vanessa-ui' -and (Test-VanessaLaunchedProcessExited -Process $Process)
    if (-not $exited) { return "$Family on-demand MCP did not open port $Port. Log: $LogPath" }
    $exitCode = 'unknown'
    try { $exitCode = [string]$Process.ExitCode } catch { }
    $message = "ITL_ONDEMAND_BACKEND_EXITED: $Family backend PID $($Process.Id) exited with code $exitCode before opening port $Port. Log: $LogPath"
    if (Test-OneCConfigurationSignatureFailureLog -LogPath $LogPath) {
        $message += ' ' + (Get-OneCConfigurationSignatureFailureMessage -InfoBasePath $InfoBasePath -LogPath $LogPath -Attempts 1)
    }
    return $message
}

function Start-ItlOnDemandBackendInstance {
    param([string]$Family, [string]$InstanceId, [string]$CatalogSha256, [string]$AuxiliaryContour = "", [object]$ServiceAdmissionPlan = $null)
    Invoke-WithItlOnDemandRuntimeMutation -Family $Family -InstanceIds @($InstanceId) -OwnerFunction 'Start-ItlOnDemandBackendInstanceCore' -OwnerArguments $PSBoundParameters -ReserveDevBranchRuntimes:($Family -eq 'vanessa-ui' -or -not $AuxiliaryContour)
}

function Start-ItlOnDemandBackendInstanceCore {
    param([string]$Family, [string]$InstanceId, [string]$CatalogSha256, [string]$AuxiliaryContour = "", [object]$ServiceAdmissionPlan = $null)
    Assert-ItlOnDemandRuntimeMutation -Family $Family -InstanceId $InstanceId

    $primaryState = Read-CurrentDevBranchStateForRoctupMcp -Operation "ITL on-demand MCP"
    $state = $primaryState
    $targetUser = [string](Get-EnvValue -Name "IB_USER")
    $targetPassword = [string](Get-EnvValue -Name "IB_PASSWORD")
    if ($AuxiliaryContour) {
        $contour = Get-AuxiliaryContour -Name $AuxiliaryContour
        $connection = Get-AuxiliaryContourConnection -Contour $contour
        Assert-InfoBaseAvailable -Kind $connection.kind -Path $connection.path -SettingName "auxiliary contour '$($contour.name)'"
        if ($contour.baseMode -ne "attached-readonly") { Assert-AuxiliaryContourReady -Contour $contour -Operation "ITL on-demand $Family backend start" | Out-Null }
        $stateHash = ConvertTo-Agent1cHashtable -Object $state
        $stateHash["devBranchInfoBasePath"] = $connection.path
        $stateHash["infoBaseKind"] = $connection.kind
        $stateHash["auxiliaryContour"] = $contour.name
        $state = [pscustomobject]$stateHash
        $targetUser = $connection.user
        $targetPassword = $connection.password
    } else {
        $state = Assert-DevBranchApplicationReady -State $state -Operation "ITL on-demand $Family backend start"
    }
    $existing = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
    $existingOwnership = $null
    if ($null -ne $existing -and [string](Get-StateValue $existing 'status' '') -cne 'start-unconfirmed' -and (Test-ItlOnDemandOwnedProcess -RuntimeState $existing)) {
        $existingOwnership = Get-ItlOnDemandPortOwnership -Port ([int]$existing.port) -ProcessId ([int]$existing.pid) -RetryUntil (New-ItlPortOwnershipDeadline)
    }
    if ($null -ne $existingOwnership -and $existingOwnership.decision -ne 'absent') {
        if ($existingOwnership.decision -ne 'owned') {
            throw "ITL_ONDEMAND_READINESS_IDENTITY_UNVERIFIED: registered backend port is not owned by its PID; state and leases were retained. Port evidence: $($existingOwnership.diagnostic)"
        }
        if ([string]$existing.status -ne "running") {
            $existing = Set-ItlOnDemandRuntimeStateValues -RuntimeState $existing -Values ([ordered]@{
                status = "readiness"
                readiness = "tcp-port-owner-verified"
                readinessAt = (Get-Date).ToUniversalTime().ToString("o")
                portOwnerPidVerified = $true
            })
            Write-ItlOnDemandRuntimeState -RuntimeState $existing | Out-Null
        }
        return $existing
    }
    if ($null -ne $existing) { Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership | Out-Null }
    $portFamily = Get-ItlOnDemandPortFamily -Family $Family
    $key = Get-ItlOnDemandPortKey -Family $Family -State $state -InstanceId $InstanceId
    $port = 0
    $testClientPort = 0
    $testClientPortFamily = ""
    $testClientPortKey = ""
    $portLeaseToken = New-ItlManagedPortLeaseToken
    $testClientPortLeaseToken = ""
    $vanessaParamsPath = ""
    $version = ""
    $url = ""
    $runtimeState = $null
    $runtimeStatePersisted = $false
    $result = $null
    $startupStage = 'artifact'
    $startupStartedAt = (Get-Date).ToUniversalTime()
    $startupWatch = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($Family -eq "roctup") {
            $artifact = Install-RoctupMcpArtifact
            $version = [string]$artifact.version
            $startupStage = 'port-lease'
            $range = Get-RoctupMcpPortRange
            $portLease = Resolve-ItlManagedPortLease -Family $portFamily -Key $key -Start $range.start -End $range.end -State $state -Subject "ROCTUP on-demand MCP port" -LeaseToken $portLeaseToken
            $port = [int]$portLease.port
            $portLeaseToken = [string]$portLease.leaseToken
            $url = Get-RoctupMcpUrl -Port $port
            $version = [string]$artifact.version
        } else {
            if (-not [bool](Get-StateValue -State $primaryState -Name "unsafeActionProtectionConfirmed" -Default $false)) {
                throw "ITL_VANESSA_UNSAFE_ACTION_PROTECTION_UNCONFIRMED: run configure-dev-branch-unsafe-action-protection for this worktree."
            }
            $serviceInfoBase = $null
            $serviceState = Ensure-VanessaMcpInstalled -State $primaryState -ServiceAdmissionPlan $ServiceAdmissionPlan -PreparedServiceInfoBase ([ref]$serviceInfoBase)
            # Project test readiness can update the primary base only. Launch
            # the manager in the same service generation the installer verified.
            if (-not $AuxiliaryContour) { $serviceState = Ensure-ProjectTestsReady -State $serviceState -TrustCurrentProof }
            $vanessa = Ensure-VanessaAutomationReady
            $range = Get-VanessaMcpPortRange
            $portLease = Resolve-ItlManagedPortLease -Family $portFamily -Key $key -Start $range.start -End $range.end -State $state -Subject "Vanessa on-demand MCP port" -LeaseToken $portLeaseToken
            $port = [int]$portLease.port
            $portLeaseToken = [string]$portLease.leaseToken
            $testClientPortFamily = "vanessa-mcp-testclient"
            $testClientPortKey = Get-ItlOnDemandVanessaTestClientPortKey -State $state -InstanceId $InstanceId
            $testClientPortLeaseToken = New-ItlManagedPortLeaseToken
            $testRange = Get-ItlOnDemandVanessaTestClientPortRange
            $testClientPortLease = Resolve-ItlManagedPortLease -Family $testClientPortFamily -Key $testClientPortKey -Start $testRange.start -End $testRange.end -State $state -Subject "Vanessa on-demand TestClient port" -LeaseToken $testClientPortLeaseToken
            $testClientPort = [int]$testClientPortLease.port
            $testClientPortLeaseToken = [string]$testClientPortLease.leaseToken
            # The session's helper group decides once whether this backend's TestClients
            # start hidden; the TestClient launch re-ensures the same group.
            $windowGroup = Start-ItlWindowHelperGroup -Directory (Get-ItlOnDemandVanessaWindowGroupRoot -InstanceId $InstanceId) -Owner vanessa-ui
            $vanessaParamsPath = New-ItlOnDemandVanessaParamsFile -State $state -InstanceId $InstanceId -TestClientPort $testClientPort -VanessaVersion ([string]$vanessa.version) -User $targetUser -Password $targetPassword -WindowGroup $windowGroup
            $url = Get-VanessaMcpUrl -Port $port
            $command = "runMcp;mcpPort=$port;VAParams=$vanessaParamsPath;QuietInstallVanessaExt;DisableFirstRunHelper;UseEditor=true;usevanessaeditor=true"
            $clientVersion = [string](Get-StateValue -State $serviceState -Name "vanessaMcpClientMcpVersion" -Default "")
            $vaVersion = [string](Get-StateValue -State $serviceState -Name "vanessaMcpVaExtensionVersion" -Default "")
            $definition = Get-ItlOnDemandMcpFamilyDefinition -Family "vanessa-ui"
            $automationVersion = [string](Get-ConfigValueFromObject -Object $definition.backendVersions -Path "vanessaAutomation" -Default $vanessa.version)
            $extVersion = [string](Get-ConfigValueFromObject -Object $definition.backendVersions -Path "vanessaExt" -Default "")
            $version = "clientMcp=$clientVersion;vaExtension=$vaVersion;vanessaAutomation=$automationVersion;vanessaExt=$extVersion"
            $vanessaSafeModeProof = Get-StateValue -State $serviceState -Name "vanessaMcpSafeModeProof" -Default $null
        }
        $runtimeState = [pscustomobject][ordered]@{
            schemaVersion = 4; status = "starting"; family = $Family; instanceId = $InstanceId
            pid = 0; processStartTime = ""; executablePath = ""
            ownershipMarkers = @($(if ($Family -eq "vanessa-ui") { [string]$serviceInfoBase.path } else { [string]$state.devBranchInfoBasePath }), "port=$port")
            portFamily = $portFamily; portKey = $key; portLeaseToken = $portLeaseToken
            port = $port; url = $url; backendVersion = $version; catalogSha256 = $CatalogSha256
            readiness = "not-started"; readinessAt = ""; runningAt = ""; portOwnerPidVerified = $false
            vanessaAutomationCompatibilityVersion = $(if ($Family -eq "vanessa-ui") { [string]$vanessa.version } else { "" })
            vanessaAutomationDownstreamRevision = $(if ($Family -eq "vanessa-ui") { [string]$vanessa.downstreamRevision } else { "" })
            vanessaAutomationArchiveSha256 = $(if ($Family -eq "vanessa-ui") { [string]$vanessa.archiveSha256 } else { "" })
            vanessaAutomationEpfSha256 = $(if ($Family -eq "vanessa-ui") { [string]$vanessa.epfSha256 } else { "" })
            clientMcpSafeMode = $(if ($Family -eq "vanessa-ui") { [bool](Get-StateValue -State $vanessaSafeModeProof -Name "clientMcpSafeMode" -Default $true) } else { $null })
            vaExtensionSafeMode = $(if ($Family -eq "vanessa-ui") { [bool](Get-StateValue -State $vanessaSafeModeProof -Name "vaExtensionSafeMode" -Default $true) } else { $null })
            infoBasePath = [string]$state.devBranchInfoBasePath
            infoBaseKind = [string]$state.infoBaseKind
            auxiliaryContour = $AuxiliaryContour
            managerInfoBaseKind = $(if ($Family -eq "vanessa-ui") { [string]$serviceInfoBase.kind } else { [string]$state.infoBaseKind })
            managerInfoBasePath = $(if ($Family -eq "vanessa-ui") { [string]$serviceInfoBase.path } else { [string]$state.devBranchInfoBasePath })
            testClientProfile = $(if ($Family -eq "vanessa-ui") { "itl-ondemand" } else { "" })
            testClientPortFamily = $testClientPortFamily; testClientPortKey = $testClientPortKey; testClientPortLeaseToken = $testClientPortLeaseToken; testClientPort = $testClientPort
            testClientState = $(if ($Family -eq "vanessa-ui") { "not-started" } else { "" })
            testClientPid = 0; testClientProcessStartTime = ""; testClientExecutablePath = ""
            testClientOwnershipMarkers = @(); testClientLogPath = ""; vanessaParamsPath = $vanessaParamsPath
            windowGroupDirectory = $(if ($Family -eq "vanessa-ui" -and $null -ne $windowGroup -and $windowGroup.ready) { [string]$windowGroup.directory } else { "" })
            windowMode = $(if ($Family -eq "vanessa-ui" -and $null -ne $windowGroup) { [string]$windowGroup.mode } else { "" })
            windowHelperWarning = $(if ($Family -eq "vanessa-ui" -and $null -ne $windowGroup) { [string]$windowGroup.warning } else { "" })
            logPath = ""; startingAt = (Get-Date).ToUniversalTime().ToString("o"); startedAt = ""
        }
        $startupStage = 'runtime-state'
        Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
        $runtimeStatePersisted = $true
        $sessionWait = Get-OneCSessionWaitParameters
        # PM5 2026-11-08: the Vanessa service backend sometimes exited about a
        # second after start; the cause is unproven and a repeated launch worked.
        # An exit before the port opens is recorded and the launch repeated once.
        $earlyExit = ''
        for ($launchAttempt = 1; $true; $launchAttempt++) {
            $launchStartedAt = (Get-Date).ToUniversalTime()
            $launchWatch = [Diagnostics.Stopwatch]::StartNew()
            $startupStage = 'launch'
            if ($Family -eq "roctup") {
                $result = Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact.path -Port $port `
                    -User $targetUser -Password $targetPassword -SessionWait $sessionWait
            } else {
                $result = Start-EnterpriseBackground `
                    -InfoBasePath $serviceInfoBase.path `
                    -InfoBaseKind $serviceInfoBase.kind `
                    -UseTestManager `
                    -TestClientPort $testClientPort `
                    @sessionWait `
                    -User $serviceInfoBase.user `
                    -Password $serviceInfoBase.password `
                    -EnterpriseArgs @("/Execute", $vanessa.epfPath, "/C$command")
            }
            $startupStage = 'process-identity'
            $ready = $false
            $process = $null
            try { $process = Get-Process -Id $result.process.Id -ErrorAction Stop }
            catch { if ($Family -ne 'vanessa-ui' -or -not (Test-VanessaLaunchedProcessExited -Process $result.process)) { throw } }
            if ($null -ne $process) {
                $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values ([ordered]@{
                    status = "process-started"
                    pid = $result.process.Id
                    processStartTime = $process.StartTime.ToUniversalTime().ToString("o")
                    executablePath = (Resolve-Agent1cFullPath -Path $result.executablePath)
                    logPath = $result.logPath
                    startedAt = (Get-Date).ToUniversalTime().ToString("o")
                })
                Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
                Set-ItlOnDemandManagedPortLeaseStatus -Family $portFamily -Key $key -LeaseToken $portLeaseToken -Status "process-started" -ProcessId $result.process.Id
                $startupStage = 'port-readiness'
                $ready = $(if ($Family -eq "roctup") { Wait-RoctupMcpPort -Port $port -TimeoutSeconds 30 -FocusGuard (Get-StateValue -State $result -Name 'focusGuard' -Default $null) } else { Wait-VanessaMcpPort -Port $port -TimeoutSeconds 120 -FocusGuard (Get-StateValue -State $result -Name 'focusGuard' -Default $null) -Process $result.process })
            }
            if ($ready) { break }
            $notReady = Get-ItlOnDemandBackendNotReadyMessage -Family $Family -Port $port -Process $result.process -LogPath ([string]$result.logPath) -InfoBasePath ([string]$runtimeState.managerInfoBasePath)
            $exited = $Family -eq 'vanessa-ui' -and (Test-VanessaLaunchedProcessExited -Process $result.process)
            if ($exited) {
                $observation = Write-ItlOnDemandStartupFailureDiagnostic -Family $Family -Attempt $launchAttempt -InstanceId $InstanceId -State $state -RuntimeState $runtimeState -LaunchResult $result -Port $port -BackendVersion $version -Stage $startupStage -StartedAt $launchStartedAt -ElapsedMilliseconds $launchWatch.ElapsedMilliseconds -StartupMessage $notReady -Password $serviceInfoBase.password
                if ($launchAttempt -eq 1) {
                    # The saved observation is the record of this repeat.
                    $earlyExit = $observation
                    continue
                }
                $notReady += " $observation"
            }
            if ($earlyExit) { $notReady += " The launch was repeated once; first launch: $earlyExit" }
            throw $notReady
        }
        $startupStage = 'port-owner'
        $portOwnership = Get-ItlOnDemandPortOwnership -Port $port -ProcessId $result.process.Id -RetryUntil (New-ItlPortOwnershipDeadline)
        if ($portOwnership.decision -ne 'owned') {
            throw "ITL_ONDEMAND_READINESS_IDENTITY_UNVERIFIED: port $port is not proven to be owned by backend PID $($result.process.Id). Port evidence: $($portOwnership.diagnostic)"
        }
        $runtimeState = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtimeState -Values ([ordered]@{
            status = "readiness"
            readiness = "tcp-port-owner-verified"
            readinessAt = (Get-Date).ToUniversalTime().ToString("o")
            portOwnerPidVerified = $true
        })
        Write-ItlOnDemandRuntimeState -RuntimeState $runtimeState | Out-Null
        return $runtimeState
    } catch {
        $startupError = $_
        $startupDiagnostic = ''
        if ($Family -eq 'roctup') {
            try {
                $startupDiagnostic = ' ' + (Write-ItlOnDemandStartupFailureDiagnostic -InstanceId $InstanceId -State $state -RuntimeState $runtimeState -LaunchResult $result -Port $port -BackendVersion $version -Stage $startupStage -StartedAt $startupStartedAt -ElapsedMilliseconds $startupWatch.ElapsedMilliseconds -StartupMessage $startupError.Exception.Message -Password $targetPassword)
            } catch {
                $diagnosticError = $_.Exception.Message
                if ($targetPassword) { $diagnosticError = $diagnosticError.Replace($targetPassword, '[redacted]') }
                if ($diagnosticError.Length -gt 256) { $diagnosticError = $diagnosticError.Substring(0, 256) }
                $startupDiagnostic = " ROCTUP startup observation unavailable: $diagnosticError"
            }
        }
        $canFinalizeCleanup = $true
        if ($null -ne $result -and $null -ne $result.process) {
            Stop-Process -Id $result.process.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
            if ($null -ne (Get-Process -Id $result.process.Id -ErrorAction SilentlyContinue)) { $canFinalizeCleanup = $false }
        }
        if ($port -gt 0 -and (Test-TcpPortOpen -Port $port)) { $canFinalizeCleanup = $false }
        if ($testClientPort -gt 0 -and (Test-TcpPortOpen -Port $testClientPort)) { $canFinalizeCleanup = $false }
        if ($runtimeStatePersisted -and $canFinalizeCleanup) {
            try {
                Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership | Out-Null
            } catch {
                throw "$($startupError.Exception.Message)$startupDiagnostic Cleanup could not prove strict stop; runtime state and leases were retained: $($_.Exception.Message)"
            }
        } elseif (-not $runtimeStatePersisted -and $canFinalizeCleanup) {
            if ($port -gt 0) { Release-ItlOnDemandManagedPortLease -Family $portFamily -Key $key -LeaseToken $portLeaseToken }
            if ($testClientPortFamily -and $testClientPortKey) { Release-ItlOnDemandManagedPortLease -Family $testClientPortFamily -Key $testClientPortKey -LeaseToken $testClientPortLeaseToken }
            if ($vanessaParamsPath -and (Test-Path -LiteralPath $vanessaParamsPath -PathType Leaf)) {
                Remove-Item -LiteralPath $vanessaParamsPath -Force -ErrorAction SilentlyContinue
                try { [void](Remove-VanessaAgentClientCodeChannel -Root (Get-ItlOnDemandVanessaClientCodeRoot -InstanceId $InstanceId)) } catch { }
            }
        }
        if (-not $canFinalizeCleanup) {
            throw "$($startupError.Exception.Message)$startupDiagnostic Cleanup could not prove process exit and closed ports; runtime state and leases were retained."
        }
        if ($startupDiagnostic) { throw "$($startupError.Exception.Message)$startupDiagnostic" }
        throw $startupError
    }
}


function Invoke-ItlOnDemandBackendBroker {
    param(
        [ValidateSet("execution-plan", "ensure", "ensure-test-client", "mark-running", "recover", "complete-test-client-close", "stop", "stop-all")][string]$Operation,
        [ValidateSet("roctup", "vanessa-ui")][string]$Family,
        [string]$InstanceId,
        [string]$CatalogSha256,
        [string]$ReplacementInstanceId,
        [int]$ExpectedPid,
        [int]$ExpectedPort,
        [string]$AuxiliaryContour = ""
    )
    $invocation = Read-ItlOnDemandExecutionInvocation -Family $Family -AuxiliaryContour $AuxiliaryContour -Operation $Operation
    if ([string](Get-StateValue $invocation 'kind' '') -eq 'owned-idle-stop') {
        if ($InstanceId -cne [string]$invocation.instanceId -or $CatalogSha256 -cne [string]$invocation.catalogSha256) { throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_INVALID' }
        $expected=$invocation.expectedBackend.nativeLaunchProof
        if ($null -eq $expected -or [int]$expected.schemaVersion -ne 4) { throw 'ITL_ONDEMAND_IDLE_PROOF_REQUIRED: original launch proof is missing; use its lifecycle owner.' }
        if ([string]$expected.family -cne $Family -or [string]$expected.instanceId -cne $InstanceId -or
            [int]$expected.pid -ne [int]$invocation.expectedBackend.pid -or [int]$expected.port -ne [int]$invocation.expectedBackend.port -or
            [string]$expected.catalogSha256 -cne $CatalogSha256) { throw 'ITL_ONDEMAND_IDLE_PROOF_REQUIRED: conflicting original launch identity; preserve the runtime for its owner.' }
        $result=Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership -ExpectedRuntimeState $expected -ManagerOnly
        Write-Output ('ITL_ONDEMAND_RESULT='+($result|ConvertTo-Json -Compress -Depth 20))
        return
    }
    $serviceAdmissionPlan = $null
    $startHandle = $null
    try {
    if ($null -ne $invocation -and $Operation -ne 'execution-plan') {
        $freshPlan = Confirm-ItlOnDemandExecutionInvocation -Invocation $invocation -Operation $Operation -Family $Family -InstanceId $InstanceId -AuxiliaryContour $AuxiliaryContour
        if ($null -ne $freshPlan) { $serviceAdmissionPlan = $freshPlan.servicePlan }
    }
    if ($Operation -eq "ensure" -or $Operation -eq "ensure-test-client" -or $Operation -eq "mark-running" -or $Operation -eq "recover") {
        $startLockPath = Join-Path $script:ProjectRoot ".agent-1c\locks\ondemand-start.lock"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $startLockPath) | Out-Null
        $startHandle = [System.IO.File]::Open($startLockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    }
    if ($Operation -eq "stop-all") {
        Stop-ItlOnDemandBackends -Family $Family
        $result = [pscustomobject]@{ schemaVersion = 1; status = "stopped"; family = $Family; instanceId = "*" }
    } elseif ($InstanceId -notmatch '^[a-f0-9]{32}$') {
        throw "Invalid on-demand MCP instance id."
    } elseif ($Operation -eq "execution-plan") {
        $previousServicePlan = $(if ($null -ne $invocation) { $invocation.plan.servicePlan } else { $null })
        $executionPlan = Get-ItlOnDemandExecutionPlan -Family $Family -InstanceId $InstanceId -AuxiliaryContour $AuxiliaryContour -PreviousServicePlan $previousServicePlan
        if ($null -eq $invocation) {
            . (Join-Path $PSScriptRoot '../../../itl-remote-runner/scripts/PythonRuntime.ps1')
            $executionPlan.python = Resolve-ItlPythonExecutable -Python $executionPlan.python
        } else {
            # The caller already started the guard with this interpreter.
            # Re-read database resources without resolving a new launcher.
            $executionPlan.python = [string]$invocation.plan.python
        }
        $result = [pscustomobject]@{ schemaVersion = 1; status = 'planned'; family = $Family; instanceId = $InstanceId
            executionGuard = $executionPlan }
    } elseif ($Operation -eq "ensure") {
        $result = Start-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -CatalogSha256 $CatalogSha256 -AuxiliaryContour $AuxiliaryContour -ServiceAdmissionPlan $serviceAdmissionPlan
    } elseif ($Operation -eq "ensure-test-client") {
        if ($Family -ne "vanessa-ui") {
            throw "ITL_ONDEMAND_ARGUMENTS_INVALID: ensure-test-client is available only for vanessa-ui."
        }
        $result = Ensure-ItlOnDemandVanessaTestClient -InstanceId $InstanceId
    } elseif ($Operation -eq 'complete-test-client-close') {
        if ($Family -cne 'vanessa-ui' -or $null -eq $invocation -or $null -eq $invocation.expectedBackend.nativeLaunchProof) { throw 'ITL_ONDEMAND_EXECUTION_CONTEXT_REQUIRED' }
        $closeProof=$invocation.expectedBackend.nativeLaunchProof
        if ([string]$closeProof.family -cne $Family -or [string]$closeProof.instanceId -cne $InstanceId -or
            [int]$closeProof.pid -ne $ExpectedPid -or [int]$closeProof.port -ne $ExpectedPort -or
            [string]$closeProof.catalogSha256 -cne $CatalogSha256) { throw 'ITL_ONDEMAND_STOP_IDENTITY_CHANGED: close caller and original launch proof conflict.' }
        $result=Complete-ItlOnDemandTestClientClose -InstanceId $InstanceId -ExpectedRuntimeState $invocation.expectedBackend.nativeLaunchProof
    } elseif ($Operation -eq "mark-running") {
        if ($ExpectedPid -le 0 -or $ExpectedPort -le 0) {
            throw "Invalid on-demand MCP readiness identity."
        }
        $result = Confirm-ItlOnDemandBackendRunning -Family $Family -InstanceId $InstanceId -ExpectedPid $ExpectedPid -ExpectedPort $ExpectedPort -CatalogSha256 $CatalogSha256
    } elseif ($Operation -eq "recover") {
        if ($ReplacementInstanceId -notmatch '^[a-f0-9]{32}$' -or $ReplacementInstanceId -eq $InstanceId -or $ExpectedPid -le 0 -or $ExpectedPort -le 0) {
            throw "Invalid on-demand MCP recovery identity."
        }
        $result = Recover-ItlOnDemandBackendInstance `
            -Family $Family `
            -InstanceId $InstanceId `
            -ReplacementInstanceId $ReplacementInstanceId `
            -ExpectedPid $ExpectedPid `
            -ExpectedPort $ExpectedPort `
            -CatalogSha256 $CatalogSha256 `
            -AuxiliaryContour $AuxiliaryContour `
            -ServiceAdmissionPlan $serviceAdmissionPlan `
            -Invocation $invocation -ExpectedBackend (Get-StateValue $invocation 'expectedBackend' $null)
    } else {
        $registered = $null
        $result = $null
        if ($null -ne $invocation) {
            $registered = Read-ItlOnDemandRuntimeState -Family $Family -InstanceId $InstanceId
            # ExpectedPid<=0: the facade never received launch evidence for this
            # instance (a recovery replacement candidate). Its launch evidence is
            # this worktree's own registration: start registers before launching,
            # so an absent record means nothing was started under this id.
            $callerEvidence = $ExpectedPid -gt 0
            if ($null -eq $registered -and -not $callerEvidence) {
                [void](Remove-ItlOnDemandOrphanPortLeases -Family $Family -InstanceId $InstanceId)
                $result=Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership
            } elseif ($null -eq $registered) {
                # The owner already retired the registration; stop only what the
                # calling facade itself launched under this id.
                $launchProof = Get-ItlOnDemandCallerLaunchProof -ExpectedBackend (Get-StateValue $invocation 'expectedBackend' $null) `
                    -Family $Family -InstanceId $InstanceId -ExpectedPid $ExpectedPid -ExpectedPort $ExpectedPort
                $result=Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership -LaunchProof $launchProof
            } elseif ([int](Get-StateValue $registered 'pid' 0) -le 0) {
                throw 'ITL_ONDEMAND_STOP_UNCONFIRMED: native launch or cleanup cannot be proven from missing/incomplete runtime state.'
            }
            if ($null -ne $registered -and $ExpectedPid -gt 0 -and ([int]$registered.pid -ne $ExpectedPid -or [int]$registered.port -ne $ExpectedPort)) {
                throw 'ITL_ONDEMAND_STOP_IDENTITY_CHANGED: registered runtime no longer matches the caller evidence.'
            }
            if ($null -ne $registered -and $ExpectedPid -gt 0) {
                $expectedBackend = Get-StateValue $invocation 'expectedBackend' $null
                $expectedStart = [string](Get-StateValue $expectedBackend 'processStartTime' '')
                if (-not $expectedStart -or [string](Get-StateValue $expectedBackend 'instanceId' '') -cne $InstanceId -or
                    $expectedStart -cne [string](Get-StateValue $registered 'processStartTime' '')) {
                    throw 'ITL_ONDEMAND_STOP_IDENTITY_CHANGED: caller process start time is missing or differs from registered runtime.'
                }
            }
        }
        if ($null -eq $result) { $result = Stop-ItlOnDemandBackendInstance -Family $Family -InstanceId $InstanceId -StrictOwnership -ExpectedRuntimeState $(if ($null -ne $invocation -and $ExpectedPid -gt 0) { $invocation.expectedBackend.nativeLaunchProof } else { $null }) }
    }
    } catch {
        $extension = [string]$_.Exception.Data['ItlVanessaInstallExtension']
        if ($extension) {
            $loadFailure = $_.Exception.Data['ItlCheckedLoadFailure']
            $message = [string](Get-StateValue $loadFailure 'primaryMessage' $_.Exception.Message)
            $code = if ($message -match '^([A-Z][A-Z0-9_]+):') { $Matches[1] } else { '' }
            $failure = [ordered]@{
                extension=$extension; stage=[string](Get-StateValue $loadFailure 'stage' 'prepare')
                code=$code; message=(Protect-VanessaVerificationDiagnosticText -Text $message -MaxLength 750)
                rollback=[string](Get-StateValue $loadFailure 'rollback' 'not-performed')
            }
            $result = [ordered]@{
                schemaVersion=1; status='failed'; family=$Family; instanceId=$InstanceId
                logPath=[string](Get-StateValue $loadFailure 'logPath' ''); failure=$failure
            }
            $json = $result | ConvertTo-Json -Compress -Depth 5
            # The result must survive Windows PowerShell's redirected console encoding.
            $ascii = [regex]::Replace($json, '[^\x00-\x7f]', { param($match) ('\u{0:x4}' -f [int][char]$match.Value) })
            Write-Output "ITL_ONDEMAND_RESULT=$ascii"
        }
        throw
    } finally {
        if ($null -ne $startHandle) { $startHandle.Dispose() }
    }
    if ($Operation -in @('ensure','ensure-test-client','mark-running','recover')) {
        # Transient return evidence only: no new durable registry or restoration
        # of the disappeared JSON. The facade retains this exact owner snapshot.
        $launchProof=($result | ConvertTo-Json -Depth 20) | ConvertFrom-Json
        $result | Add-Member -NotePropertyName nativeLaunchProof -NotePropertyValue $launchProof -Force
    }
    $json = $result | ConvertTo-Json -Compress -Depth 20
    Write-Output "ITL_ONDEMAND_RESULT=$json"
}

function Get-ItlOnDemandRuntimeInstances {
    param([switch]$Strict)
    $root = Get-ItlOnDemandRuntimeRoot
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return @() }
    $items = @()
    foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Filter "*.json*" -ErrorAction SilentlyContinue) {
        if ($Strict -and $file.Name -match '^[a-f0-9]{32}\.json\.removing-') { throw "ITL_ONDEMAND_CLEANUP_CLAIM_INCOMPLETE: preserve '$($file.FullName)' and finish its original owner cleanup before reporting a clean drain." }
        if ($file.Name -notmatch '^[a-f0-9]{32}\.json$') { continue }
        try {
            $items += (Read-Utf8Text -Path $file.FullName | ConvertFrom-Json)
        } catch {
            if ($Strict) {
                throw "ITL_ONDEMAND_RUNTIME_STATE_INVALID path='$($file.FullName)' error='$($_.Exception.Message)'"
            }
        }
    }
    return @($items)
}

function Stop-ItlOnDemandBackends {
    param(
        [string]$Family = "",
        [string]$InfoBasePath = "",
        [switch]$Strict
    )
    foreach ($item in @(Get-ItlOnDemandRuntimeInstances -Strict)) {
        if ($Family -and [string]$item.family -ne $Family) { continue }
        if ($InfoBasePath -and -not (Test-ItlOnDemandInfoBaseMatch -First ([string]$item.infoBasePath) -Second $InfoBasePath)) { continue }
        Stop-ItlOnDemandBackendInstance -Family ([string]$item.family) -InstanceId ([string]$item.instanceId) -StrictOwnership -ExpectedRuntimeState $item | Out-Null
    }
    $remaining = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        (-not $Family -or [string]$_.family -eq $Family) -and
        (-not $InfoBasePath -or (Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $InfoBasePath))
    })
    if ($remaining.Count -gt 0) {
        $identities = @($remaining | ForEach-Object { "$([string]$_.family)/$([string]$_.instanceId)" })
        throw "ITL_ONDEMAND_DRAIN_FAILED remaining='$($identities -join ',')' infoBasePath='$InfoBasePath'"
    }
}

function Remove-ItlOnDemandStaleInstances {
    $removed = 0
    foreach ($item in @(Get-ItlOnDemandRuntimeInstances -Strict)) {
        $health = Get-ItlOnDemandBackendRuntimeHealth -RuntimeState $item
        if (-not $health.stale) { continue }
        Stop-ItlOnDemandBackendInstance -Family ([string]$item.family) -InstanceId ([string]$item.instanceId) -StrictOwnership -ExpectedRuntimeState $item | Out-Null
        $removed++
    }
    return $removed
}

function Invoke-ItlOnDemandStaleCleanupForStatus {
    $lifecycleHandle = $null
    try {
        $lifecyclePath = Get-Agent1cLifecycleLockPath -WorktreePath $script:ProjectRoot
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lifecyclePath) | Out-Null
        # Status remains observable during another lifecycle operation. Cleanup
        # is best-effort and exact-process scoped; no global runtime writer exists.
        $lifecycleHandle = [System.IO.File]::Open($lifecyclePath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        return (Remove-ItlOnDemandStaleInstances)
    } catch [System.IO.IOException] {
        return 0
    } finally {
        if ($null -ne $lifecycleHandle) { $lifecycleHandle.Dispose() }
    }
}

function Write-ItlOnDemandMcpStatusLines {
    param([string]$Indent = "")
    try {
        $executable = Get-ItlOnDemandMcpExecutablePath -AllowMissing
    } catch {
        Write-Host "${Indent}ITL on-demand MCP facade: warning"
        Write-Host "${Indent}ITL on-demand MCP diagnostic: $($_.Exception.Message)"
        return
    }
    $installed = Test-Path -LiteralPath $executable -PathType Leaf
    Write-Host "${Indent}ITL on-demand MCP facade: $(if ($installed) { 'ready' } else { 'missing' })"
    Write-Host "${Indent}ITL on-demand MCP executable: $executable"
    # Status is observational. A stale registration may be the only retained
    # exact PID/port/TestClient ownership evidence needed by crash recovery.
    # Cleanup belongs to the owning facade or the trusted recovery adapter.
    $instances = @(Get-ItlOnDemandRuntimeInstances)
    Write-Host "${Indent}ITL on-demand MCP backend instances: $($instances.Count)"
    foreach ($item in $instances) {
        $alive = Test-ItlOnDemandOwnedProcess -RuntimeState $item
        $children = @(Get-ItlOnDemandOwnedTestClientProcesses -RuntimeState $item)
        $testClientText = $(if ([int]$item.testClientPort -gt 0) { " testClientPid=$(if ($children.Count -gt 0) { $children[0].process.Id } else { 0 }) testClientPort=$($item.testClientPort)" } else { "" })
        Write-Host "${Indent}  $($item.family)/$($item.instanceId): $(if ($alive) { 'running' } else { 'stale' }) pid=$($item.pid) port=$($item.port)$testClientText log=$($item.logPath)"
    }
}
