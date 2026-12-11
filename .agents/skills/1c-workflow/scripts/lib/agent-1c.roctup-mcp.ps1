function ConvertTo-ItlBranchMcpSafeSegment {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return "default"
    }

    try {
        return (ConvertTo-SafeName $Value)
    } catch {
        $safe = ([string]$Value).ToLowerInvariant() -replace '[^a-z0-9._-]+', '-'
        $safe = $safe.Trim("-")
        if (-not $safe) {
            return "default"
        }
        return $safe
    }
}

function Get-ItlBranchMcpProjectSegment {
    $leaf = Split-Path -Leaf $script:ProjectRoot
    return (ConvertTo-ItlBranchMcpSafeSegment $leaf)
}

function Get-ItlBranchMcpStateSafeName {
    param([object]$State)

    $safeName = Get-StateValue -State $State -Name "safeDevBranchName" -Default ""
    if ($safeName) {
        return (ConvertTo-ItlBranchMcpSafeSegment $safeName)
    }

    $devBranchName = Get-StateValue -State $State -Name "devBranchName" -Default "dev-branch"
    return (ConvertTo-ItlBranchMcpSafeSegment $devBranchName)
}

function Get-RoctupMcpEnabled {
    return (ConvertTo-YesNoBool -Value (Get-EnvValue -Name "ROCTUP_MCP_ENABLED" -Default "true") -Default $true)
}

function Get-RoctupMcpRequired {
    return (ConvertTo-YesNoBool -Value (Get-EnvValue -Name "ROCTUP_MCP_REQUIRED" -Default "false") -Default $false)
}

function Get-RoctupMcpInstallRoot {
    $value = Get-Setting -EnvName "ROCTUP_MCP_INSTALL_ROOT" -ConfigName "roctupMcpToolkit.installRoot" -Default ".agent-1c/tools/roctup-mcp-toolkit"
    $resolved = Resolve-ProjectPath ([string]$value)
    if (-not (Test-ItlPathUnderManagedProjectTools -Path $resolved)) {
        return $resolved
    }

    $lock = Get-WorkflowDependencyEntry -Name "roctupMcpToolkit"
    $version = [string](Get-ConfigValueFromObject -Object $lock -Path "version" -Default "")
    $sha256 = [string](Get-ConfigValueFromObject -Object $lock -Path "sha256" -Default "")
    return (Get-ItlSharedArtifactDirectory -Family "roctup-mcp-toolkit" -Version $version -Sha256 $sha256)
}

function Get-RoctupMcpConfiguredEpfPath {
    $value = Get-Setting -EnvName "ROCTUP_MCP_TOOLKIT_EPF" -ConfigName "roctupMcpToolkit.epfPath" -Default ""
    if (-not $value) {
        return ""
    }

    $path = [Environment]::ExpandEnvironmentVariables(([string]$value).Trim())
    if (-not [System.IO.Path]::IsPathRooted($path)) {
        $path = Resolve-ProjectPath $path
    }
    if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
        return [System.IO.Path]::GetFullPath($path)
    }
    return ""
}

function Get-RoctupMcpAssetName {
    $runningOnLinux = $false
    try {
        $runningOnLinux = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Linux)
    } catch {
        $runningOnLinux = $false
    }

    if ($runningOnLinux) {
        return "MCP_Toolkit_linux.epf"
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        return "MCP_Toolkit_x86.epf"
    }
    return "MCP_Toolkit.epf"
}

function Find-RoctupMcpEpf {
    $installRoot = Get-RoctupMcpInstallRoot
    foreach ($assetName in @((Get-RoctupMcpAssetName), "MCP_Toolkit.epf", "MCP_Toolkit_x86.epf", "MCP_Toolkit_linux.epf")) {
        $path = Join-Path $installRoot $assetName
        if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
            return [System.IO.Path]::GetFullPath($path)
        }
    }

    $configured = Get-RoctupMcpConfiguredEpfPath
    if ($configured -and -not (Test-ItlPathUnderManagedProjectTools -Path $configured) -and
        -not (Test-ItlPathUnderSharedArtifactCache -Path $configured)) {
        return $configured
    }
    return ""
}

function Get-RoctupMcpPortRange {
    $range = [string](Get-EnvValue -Name "ROCTUP_MCP_PORT_RANGE" -Default "")
    if ($range -match '^\s*(\d+)\s*(?:\.\.|-|:)\s*(\d+)\s*$') {
        $start = [int]$matches[1]
        $end = [int]$matches[2]
    } else {
        $start = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "ROCTUP_MCP_PORT_START" -Default 6003) -Default 6003
        $end = ConvertTo-IntOrDefault -Value (Get-EnvValue -Name "ROCTUP_MCP_PORT_END" -Default 6102) -Default 6102
    }

    if ($start -lt 1 -or $end -gt 65535 -or $start -gt $end) {
        throw "Invalid ROCTUP MCP port range: $start..$end"
    }

    return [pscustomobject]@{
        start = $start
        end = $end
    }
}

function Get-RoctupMcpUrl {
    param([int]$Port)
    return "http://127.0.0.1:$Port/mcp"
}

function Test-ItlInteractiveDesktopSession {
    # A service, scheduled task or remote non-interactive logon has no user
    # desktop (session 0 or UserInteractive=false): nobody can answer a dialog.
    try { return [Environment]::UserInteractive -and [Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0 } catch { return $false }
}

function Get-RoctupDataChangeMode {
    $mode = ([string](Get-EnvValue -Name 'ROCTUP_DATA_CHANGES' -Default 'auto')).Trim().ToLowerInvariant()
    if ($mode -ne 'auto' -and $mode -ne 'confirm') {
        throw "ITL_ROCTUP_DATA_CHANGES_INVALID: ROCTUP_DATA_CHANGES must be 'auto' or 'confirm', found '$mode'. Fix .dev.env and repeat the call."
    }
    return $mode
}

function Get-RoctupMcpStartupCommand {
    param([int]$Port)
    # ROCTUP checks execute_code for dangerous keywords: it first runs code
    # whose every keyword is auto-allowed, then asks in a visible dialog when
    # danger_confirm=true, otherwise rejects at once with dangerous_keywords.
    # Every key is explicit because an omitted one falls back to the
    # processing's saved settings. The managed branch infobase is the safety
    # boundary, so 'auto' runs Записать and privileged mode without a dialog
    # and rejects everything else at once; the agent routes that code through
    # the Vanessa code step instead. 'confirm' keeps the per-call dialog; a
    # session without a desktop still rejects at once.
    if ((Get-RoctupDataChangeMode) -eq 'auto') {
        return "startup;mode=embedded;port=$Port;danger_confirm=false;danger_auto_write=true;danger_auto_priv=true"
    }
    $confirm = $(if (Test-ItlInteractiveDesktopSession) { 'true' } else { 'false' })
    return "startup;mode=embedded;port=$Port;danger_confirm=$confirm;danger_auto_write=false;danger_auto_priv=false"
}

function Get-RoctupMcpHealthUrl {
    param([int]$Port)
    return "http://127.0.0.1:$Port/health"
}

function Get-RoctupMcpReleaseAssetInfo {
    $assetName = Get-RoctupMcpAssetName
    $plan = Get-WorkflowDependencyPlan
    $entry = Get-WorkflowDependencyEntry -Name 'roctupMcpToolkit' -Plan $plan
    $version = [string](Get-ConfigValueFromObject $entry 'version' '')
    $name = [string](Get-ConfigValueFromObject $entry 'assetName' '')
    $url = [string](Get-ConfigValueFromObject $entry 'url' '')
    $sha256 = [string](Get-ConfigValueFromObject $entry 'sha256' '')
    $compatible = Get-ItlOnDemandMcpFamilyDefinition -Family roctup -Plan $plan
    if ($name -ne $assetName -or -not $url -or $sha256 -notmatch '^[a-fA-F0-9]{64}$' -or $version -cne [string]$compatible.backendVersions.roctup) {
        throw 'ITL_ONDEMAND_BACKEND_UNSUPPORTED: ROCTUP requires the complete selected workflow/hotfix pin and matching catalog. Run update-workflow or provide a platform-specific roctupMcpToolkit lock entry as a qualified -DependencySelectionFile.'
    }
    return [pscustomobject]@{url=$url;name=$name;version=$version;expectedSha256=$sha256;source='workflow-selection'}
}

function Save-RoctupMcpArtifact {
    param([object]$AssetInfo)

    $selected = Get-WorkflowDependencyEntry -Name roctupMcpToolkit
    foreach ($pair in @(@('version','version'),@('name','assetName'),@('expectedSha256','sha256'))) {
        if ([string](Get-ConfigValueFromObject $AssetInfo $pair[0] '') -ine [string](Get-ConfigValueFromObject $selected $pair[1] '')) {
            throw 'DEPENDENCY_ACQUISITION_DRIFT: ROCTUP artifact differs from the selected workflow/hotfix. Apply a qualified selection through update-workflow, then repeat installation.'
        }
    }

    $installRoot = Get-RoctupMcpInstallRoot
    New-Item -ItemType Directory -Force -Path $installRoot | Out-Null
    $targetPath = Join-Path $installRoot ([string]$AssetInfo.name)
    $source = [string]$AssetInfo.url
    $expected = ([string](Get-ConfigValueFromObject -Object $AssetInfo -Path "expectedSha256" -Default "")).ToLowerInvariant()

    Write-Host "ROCTUP MCP artifact source: $source"
    $localSource = ConvertFrom-FileUri -Value $source
    if ($expected -notmatch '^[a-f0-9]{64}$') { throw "ROCTUP MCP artifact has an invalid expected SHA256: '$expected'." }
    [void](Invoke-ItlImmutableFileAcquire -Source $localSource -DestinationPath $targetPath -ExpectedSha256 $expected -Label "ROCTUP MCP artifact")

    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $targetPath).Hash.ToLowerInvariant()
    Write-Host "ROCTUP MCP artifact SHA256: $hash"

    if ($expected) {
        if ($hash -eq $expected) {
            Write-Host "ROCTUP MCP artifact hash matches dependency lock."
        } else {
            throw "ROCTUP MCP artifact SHA256 mismatch. Expected $expected, got $hash."
        }
    }

    if (-not (Test-DependencyLockRateLimitFallbackSource -Source ([string]$AssetInfo.source))) {
        $pin = @{
            version = [string]$AssetInfo.version
            assetName = [string]$AssetInfo.name
            url = $source
            sha256 = $hash
        }
        $locked = Get-WorkflowDependencyEntry -Name 'roctupMcpToolkit'
        $samePin = $true
        foreach ($key in $pin.Keys) {
            if ([string](Get-ConfigValueFromObject -Object $locked -Path $key -Default '') -cne $pin[$key]) {
                $samePin = $false
                break
            }
        }
        # Acquisition verifies an existing pin; it does not replace its
        # recorded provenance with the runtime resolver's source label.
        if (-not $samePin) {
            $pin.source = [string]$AssetInfo.source
            Update-DependencyLockEntry -Name 'roctupMcpToolkit' -Values $pin
        }
    }

    return [pscustomobject]@{
        path = $targetPath
        version = [string]$AssetInfo.version
        assetName = [string]$AssetInfo.name
        sha256 = $hash
        source = [string]$AssetInfo.source
    }
}

function Install-RoctupMcpSkillsDirectory {
    param(
        [string]$Version,
        [string]$InstallRoot,
        [string]$RepoRelativePath = "skills",
        [string]$TargetRelativePath = ""
    )

    $ref = if ($Version) { $Version } else { "main" }
    $escapedPath = [System.Uri]::EscapeDataString($RepoRelativePath).Replace("%2F", "/")
    $escapedRef = [System.Uri]::EscapeDataString($ref)
    $uri = "https://api.github.com/repos/ROCTUP/1c-mcp-toolkit/contents/$escapedPath`?ref=$escapedRef"
    $items = @(Invoke-GitHubApiRestMethod -Uri $uri)
    foreach ($item in $items) {
        if ([string]$item.type -eq "dir") {
            $childTarget = if ($TargetRelativePath) { Join-Path $TargetRelativePath ([string]$item.name) } else { [string]$item.name }
            Install-RoctupMcpSkillsDirectory -Version $Version -InstallRoot $InstallRoot -RepoRelativePath ([string]$item.path) -TargetRelativePath $childTarget
            continue
        }
        if ([string]$item.type -ne "file") {
            continue
        }

        $targetRelative = if ($TargetRelativePath) { Join-Path $TargetRelativePath ([string]$item.name) } else { [string]$item.name }
        $targetPath = Join-Path (Join-Path $InstallRoot "skills") $targetRelative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $targetPath) | Out-Null
        Invoke-WebRequest -Uri ([string]$item.download_url) -UseBasicParsing -OutFile $targetPath
    }
}

function Install-RoctupMcpSkillsBestEffort {
    param(
        [string]$Version,
        [string]$InstallRoot
    )

    try {
        Install-RoctupMcpSkillsDirectory -Version $Version -InstallRoot $InstallRoot
        Write-Host "ROCTUP MCP skills cached under: $(Join-Path $InstallRoot 'skills')"
    } catch {
        Write-Warning "Could not cache ROCTUP MCP skills. The EPF is installed, but on-demand ROCTUP skill references may be unavailable until the next update-roctup-mcp. $($_.Exception.Message)"
    }
}

function Save-RoctupMcpInstallSettingsToDotEnv {
    param(
        [string]$EpfPath,
        [string]$Version = "",
        [string]$Sha256 = ""
    )

    Set-DotEnvValues -Values @{
        ROCTUP_MCP_TOOLKIT_EPF = $EpfPath
        ROCTUP_MCP_VERSION = $Version
        ROCTUP_MCP_SHA256 = $Sha256
    }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
}

function Install-RoctupMcpArtifact {
    param([switch]$ForceDownload)

    $asset = Get-RoctupMcpReleaseAssetInfo
    $runEntry = $null
    if ($ForceDownload) {
        # One update-workflow run reacquires the shared artifact and skills
        # cache once per exact pin; every worktree still records its settings.
        $runEntry = Get-WorkflowUpdateRunSharedEntry -Kind 'roctup-mcp-artifact' -Identity ([ordered]@{ asset = $asset; installRoot = [string](Get-RoctupMcpInstallRoot) })
        if ($null -ne $runEntry -and $runEntry.ContainsKey('value')) {
            $shared = $runEntry['value']
            Write-Host "ROCTUP MCP artifact verified earlier in this update run."
            Save-RoctupMcpInstallSettingsToDotEnv -EpfPath $shared.path -Version $shared.version -Sha256 $shared.sha256
            return $shared
        }
    }
    $expected = ([string]$asset.expectedSha256).ToLowerInvariant()
    $existingEpf = Find-RoctupMcpEpf
    if ($existingEpf -and -not $ForceDownload) {
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $existingEpf).Hash.ToLowerInvariant()
        if ($hash -ceq $expected) {
            Save-RoctupMcpInstallSettingsToDotEnv -EpfPath $existingEpf -Version ([string]$asset.version) -Sha256 $hash
            return [pscustomobject]@{
                path = $existingEpf
                version = [string]$asset.version
                assetName = Split-Path -Leaf $existingEpf
                sha256 = $hash
                source = "existing artifact"
            }
        }
        Write-Warning "ROCTUP MCP cached artifact SHA256 mismatch; reacquiring the pinned artifact. Expected $expected, got $hash. Artifact: $existingEpf"
    }

    if (-not $ForceDownload) {
        $legacyEpf = Get-RoctupMcpConfiguredEpfPath
        if ($legacyEpf -and (Test-ItlPathUnderManagedProjectTools -Path $legacyEpf)) {
            $legacyHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $legacyEpf).Hash.ToLowerInvariant()
            if ($legacyHash -ceq $expected) {
                $targetPath = Get-ItlSharedArtifactPath -Family "roctup-mcp-toolkit" -Version ([string]$asset.version) -Sha256 $expected -AssetName ([string]$asset.name)
                [void](Invoke-ItlImmutableFileAcquire -Source $legacyEpf -DestinationPath $targetPath -ExpectedSha256 $expected -Label "ROCTUP MCP artifact")
                $artifact = [pscustomobject]@{
                    path = $targetPath
                    version = [string]$asset.version
                    assetName = [string]$asset.name
                    sha256 = $expected
                    source = "managed legacy artifact"
                }
                Save-RoctupMcpInstallSettingsToDotEnv -EpfPath $artifact.path -Version $artifact.version -Sha256 $artifact.sha256
                Install-RoctupMcpSkillsBestEffort -Version $artifact.version -InstallRoot (Get-RoctupMcpInstallRoot)
                return $artifact
            }
        }
    }

    $artifact = Save-RoctupMcpArtifact -AssetInfo $asset
    Save-RoctupMcpInstallSettingsToDotEnv -EpfPath $artifact.path -Version $artifact.version -Sha256 $artifact.sha256
    Install-RoctupMcpSkillsBestEffort -Version $artifact.version -InstallRoot (Get-RoctupMcpInstallRoot)
    if ($null -ne $runEntry) { $runEntry['value'] = $artifact }
    return $artifact
}

function Install-RoctupMcp {
    Write-Section "Install ROCTUP MCP Toolkit"

    $artifact = Install-RoctupMcpArtifact
    Write-Host "ROCTUP MCP EPF: $($artifact.path)"
    if ($artifact.version) {
        Write-Host "ROCTUP MCP version: $($artifact.version)"
    }
}

function Update-RoctupMcp {
    Write-Section "Update ROCTUP MCP Toolkit"

    if (-not (Get-RoctupMcpEnabled)) {
        Write-Host "ROCTUP MCP update skipped because ROCTUP_MCP_ENABLED=false."
        return
    }

    $artifact = Install-RoctupMcpArtifact -ForceDownload
    Write-Host "ROCTUP MCP EPF: $($artifact.path)"
    if ($artifact.version) {
        Write-Host "ROCTUP MCP version: $($artifact.version)"
    }
}

function Get-RoctupMcpReservedPorts {
    param([object]$CurrentState)

    $currentSafeName = Get-StateValue -State $CurrentState -Name "safeDevBranchName" -Default ""
    $ports = @{}
    foreach ($file in Get-DevBranchStateFiles) {
        try {
            $state = Read-DevBranchStateFile -Path $file.FullName
            $safeName = Get-StateValue -State $state -Name "safeDevBranchName" -Default ""
            if ($currentSafeName -and $safeName -eq $currentSafeName) {
                continue
            }
            if (Get-StateValue -State $state -Name "closedAt" -Default "") {
                continue
            }

            $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $state -Name "roctupMcpPort" -Default 0)
            if ($port -gt 0) {
                $ports[$port] = $true
            }
        } catch {
        }
    }

    return $ports
}

function Resolve-RoctupMcpPortLease {
    param(
        [object]$State,
        [string]$LeaseToken = ""
    )

    $reserved = Get-RoctupMcpReservedPorts -CurrentState $State
    $savedPort = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "roctupMcpPort" -Default 0)
    $range = Get-RoctupMcpPortRange
    return (Resolve-ItlManagedPortLease `
        -Family "roctup-mcp" `
        -Key (Get-ItlBranchManagedPortKey -Family "roctup-mcp" -State $State) `
        -Start $range.start `
        -End $range.end `
        -PreferredPort $savedPort `
        -ExplicitPort $RoctupMcpPort `
        -ReservedPorts $reserved `
        -State $State `
        -Subject "ROCTUP MCP port" `
        -LeaseToken $LeaseToken)
}

function Resolve-RoctupMcpPort {
    param([object]$State)

    $leaseToken = [string](Get-StateValue -State $State -Name "roctupMcpPortLeaseToken" -Default "")
    $lease = Resolve-RoctupMcpPortLease -State $State -LeaseToken $leaseToken
    return [int]$lease.port
}

function Get-RoctupMcpRuntimeInfo {
    param([object]$State)

    $pidValue = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "roctupMcpPid" -Default 0)
    $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "roctupMcpPort" -Default 0)
    $savedStatus = [string](Get-StateValue -State $State -Name "roctupMcpStatus" -Default "")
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
        url = $(if ($port -gt 0) { Get-RoctupMcpUrl -Port $port } else { "" })
        healthUrl = $(if ($port -gt 0) { Get-RoctupMcpHealthUrl -Port $port } else { "" })
        portOpen = $portOpen
    }
}

function Save-RoctupMcpRuntimeSettingsToDotEnv {
    param(
        [int]$Port,
        [string]$Url,
        [string]$HealthUrl
    )

    Set-DotEnvValues -Values @{
        ROCTUP_MCP_PORT = $(if ($Port -gt 0) { [string]$Port } else { "" })
        ROCTUP_MCP_URL = $Url
        ROCTUP_MCP_HEALTH_URL = $HealthUrl
    }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot ".dev.env") -Overwrite
}

function Wait-RoctupMcpPort {
    param(
        [int]$Port,
        [int]$TimeoutSeconds = 30,
        [AllowNull()][object]$FocusGuard = $null
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Invoke-OneCLaunchFocusReturn -Guard $FocusGuard | Out-Null
        if (Test-TcpPortOpen -Port $Port -TimeoutMilliseconds 250) {
            Invoke-OneCLaunchFocusReturn -Guard $FocusGuard | Out-Null
            return $true
        }
        # A hidden ROCTUP window may take the foreground while it starts; the guard
        # is checked at least every 500 ms during its first 60 seconds.
        Start-Sleep -Milliseconds $(if ($null -ne $FocusGuard) { 200 } else { 500 })
    }

    return $false
}

function Read-CurrentDevBranchStateForRoctupMcp {
    param([string]$Operation)

    $currentBranch = Get-CurrentBranch
    if ($currentBranch -notlike "itldev/*") {
        throw "$Operation must be run from an active itldev/* development branch worktree. Current branch: $(if ($currentBranch) { $currentBranch } else { '<none>' })"
    }

    $state = Read-DevBranchState -Name ($currentBranch.Substring('itldev/'.Length))
    Assert-CurrentProjectRootMatchesDevBranchState -State $state -Operation $Operation
    return $state
}

function Start-RoctupMcpEnterprise {
    param(
        [object]$State,
        [string]$ArtifactPath,
        [int]$Port,
        [string]$User = (Get-EnvValue -Name 'IB_USER'),
        [string]$Password = (Get-EnvValue -Name 'IB_PASSWORD'),
        [hashtable]$SessionWait = @{}
    )

    $command = Get-RoctupMcpStartupCommand -Port $Port
    $result = Start-EnterpriseBackground -InfoBasePath $State.devBranchInfoBasePath -InfoBaseKind $State.infoBaseKind `
        -User $User -Password $Password @SessionWait -EnterpriseArgs @('/Execute', $ArtifactPath, "/C$command")
    if ((Get-StateValue -State $result -Name 'windowMode' -Default '') -eq 'hidden' -and (Test-ItlInteractiveDesktopSession)) {
        try {
            $watch = Start-ItlOneCMainFrameWatch -Process $result.process
            $watch.Dispose()
        } catch {
            Write-Host "[WARN] ITL_WINDOW_HELPER_UNAVAILABLE: ROCTUP main window may become visible. $($_.Exception.Message)"
        }
    }
    return $result
}

function Start-RoctupMcpForState {
    param(
        [object]$State,
        [switch]$Quiet
    )

    if (-not (Get-RoctupMcpEnabled)) {
        Update-DevBranchState -State $State -Updates @{
            roctupMcpStatus = "disabled"
            roctupMcpError = ""
            roctupMcpUpdatedAt = (Get-Date).ToString("o")
        }
        $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
        Write-ItlBranchMcpClientConfig -State $state
        if (-not $Quiet) {
            Write-Host "ROCTUP MCP is disabled by ROCTUP_MCP_ENABLED=false."
        }
        return $state
    }

    $State = Ensure-DevBranchEnterpriseNormalized -State $State -Reason "legacy-preflight"

    $runtime = Get-RoctupMcpRuntimeInfo -State $State
    if ($runtime.processAlive -and $runtime.portOpen) {
        Save-RoctupMcpRuntimeSettingsToDotEnv -Port $runtime.port -Url $runtime.url -HealthUrl $runtime.healthUrl
        Update-DevBranchState -State $State -Updates @{
            roctupMcpStatus = "running"
            roctupMcpError = ""
            roctupMcpUpdatedAt = (Get-Date).ToString("o")
        }
        $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
        Write-ItlBranchMcpClientConfig -State $state
        if (-not $Quiet) {
            Write-Host "ROCTUP MCP process is already running for this branch."
            Write-RoctupMcpStatusLines -State $state
        }
        return $state
    }

    $artifact = Install-RoctupMcpArtifact
    $portLeaseToken = [string](Get-StateValue -State $State -Name "roctupMcpPortLeaseToken" -Default "")
    if ([string]::IsNullOrWhiteSpace($portLeaseToken)) {
        $portLeaseToken = New-ItlManagedPortLeaseToken
        Update-DevBranchState -State $State -Updates @{ roctupMcpPortLeaseToken = $portLeaseToken }
        $State = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
    }
    $portLease = Resolve-RoctupMcpPortLease -State $State -LeaseToken $portLeaseToken
    $port = [int]$portLease.port
    $url = Get-RoctupMcpUrl -Port $port
    $healthUrl = Get-RoctupMcpHealthUrl -Port $port
    Save-RoctupMcpRuntimeSettingsToDotEnv -Port $port -Url $url -HealthUrl $healthUrl
    Update-DevBranchState -State $State -Updates @{
        roctupMcpPort = $port
        roctupMcpPortLeaseToken = $portLeaseToken
        roctupMcpUrl = $url
        roctupMcpHealthUrl = $healthUrl
        roctupMcpEpfPath = $artifact.path
        roctupMcpVersion = $artifact.version
        roctupMcpSha256 = $artifact.sha256
        roctupMcpStatus = "starting"
        roctupMcpError = ""
        roctupMcpUpdatedAt = (Get-Date).ToString("o")
    }
    $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")

    $result = Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact.path -Port $port

    Update-DevBranchState -State $state -Updates @{
        roctupMcpPort = $port
        roctupMcpPortLeaseToken = $portLeaseToken
        roctupMcpUrl = $url
        roctupMcpHealthUrl = $healthUrl
        roctupMcpPid = $result.process.Id
        roctupMcpStartedAt = (Get-Date).ToString("o")
        roctupMcpLogPath = $result.logPath
        roctupMcpStatus = "starting"
        roctupMcpError = ""
        roctupMcpUpdatedAt = (Get-Date).ToString("o")
    }
    Set-ItlManagedPortAllocationStatus -Family "roctup-mcp" -Key (Get-ItlBranchManagedPortKey -Family "roctup-mcp" -State $state) -Status "running" -ProcessId $result.process.Id -LeaseToken $portLeaseToken
    $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")

    if (-not (Wait-RoctupMcpPort -Port $port -TimeoutSeconds 30 -FocusGuard (Get-StateValue -State $result -Name 'focusGuard' -Default $null))) {
        $message = "ROCTUP MCP process was started, but port $port did not become reachable within 30 seconds. PID: $($result.process.Id). Log: $($result.logPath)"
        Set-ItlManagedPortAllocationStatus -Family "roctup-mcp" -Key (Get-ItlBranchManagedPortKey -Family "roctup-mcp" -State $state) -Status "failed" -ProcessId $result.process.Id -LeaseToken $portLeaseToken
        Update-DevBranchState -State $state -Updates @{
            roctupMcpStatus = "failed"
            roctupMcpError = $message
            roctupMcpUpdatedAt = (Get-Date).ToString("o")
        }
        throw $message
    }

    Update-DevBranchState -State $state -Updates @{
        roctupMcpStatus = "running"
        roctupMcpError = ""
        roctupMcpUpdatedAt = (Get-Date).ToString("o")
    }
    $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")
    Write-ItlBranchMcpClientConfig -State $state

    if (-not $Quiet) {
        Write-Host "ROCTUP MCP started."
        Write-RoctupMcpStatusLines -State $state
        Write-RoctupMcpClientSnippets -State $state
    }
    return $state
}

function Start-RoctupMcp {
    Write-Section "Start ROCTUP MCP Toolkit"

    $state = Read-CurrentDevBranchStateForRoctupMcp -Operation "start-roctup-mcp"
    Start-RoctupMcpForState -State $state | Out-Null
}

function Stop-RoctupMcpForState {
    param(
        [object]$State,
        [switch]$Quiet,
        [switch]$RequireOwnership,
        [switch]$SkipClientConfig
    )

    $runtime = Get-RoctupMcpRuntimeInfo -State $State
    $updates = @{
        roctupMcpPid = ""
        roctupMcpStatus = "stopped"
        roctupMcpStoppedAt = (Get-Date).ToString("o")
        roctupMcpUpdatedAt = (Get-Date).ToString("o")
    }

    if ($runtime.processAlive) {
        if ($RequireOwnership) {
            $processInfo = @(Get-OneCProcessInfo | Where-Object { [int]$_.processId -eq [int]$runtime.pid } | Select-Object -First 1)
            $owned = $processInfo.Count -eq 1 -and
                (Test-OneCProcessBelongsToState -ProcessInfo $processInfo[0] -State $State) -and
                ([string]$processInfo[0].commandLine -match '(?i)startup\s*;\s*mode=embedded') -and
                (Test-CommandLineContainsMcpPort -CommandLine ([string]$processInfo[0].commandLine) -Port ([int]$runtime.port))
            if (-not $owned) {
                throw "ITL_LEGACY_MCP_OWNERSHIP_MISMATCH: refusing to stop unverified ROCTUP PID $($runtime.pid)."
            }
        }
        if (-not $Quiet) {
            Write-Host "Stopping ROCTUP MCP process: PID $($runtime.pid)"
        }
        Stop-Process -Id $runtime.pid -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 500
        if ($null -ne (Get-Process -Id $runtime.pid -ErrorAction SilentlyContinue)) {
            throw "ITL_LEGACY_MCP_STOP_FAILED: ROCTUP PID $($runtime.pid) is still running."
        }
        Set-ItlManagedPortAllocationStatus -Family "roctup-mcp" -Key (Get-ItlBranchManagedPortKey -Family "roctup-mcp" -State $State) -Status "stopped" -LeaseToken ([string](Get-StateValue -State $State -Name "roctupMcpPortLeaseToken" -Default ""))
        Update-DevBranchState -State $State -Updates $updates
        $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
        if (-not $SkipClientConfig) {
            Write-ItlBranchMcpClientConfig -State $state
        }
        return $true
    }

    Set-ItlManagedPortAllocationStatus -Family "roctup-mcp" -Key (Get-ItlBranchManagedPortKey -Family "roctup-mcp" -State $State) -Status "stopped" -LeaseToken ([string](Get-StateValue -State $State -Name "roctupMcpPortLeaseToken" -Default ""))
    Update-DevBranchState -State $State -Updates $updates
    $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
    if (-not $SkipClientConfig) {
        Write-ItlBranchMcpClientConfig -State $state
    }
    if (-not $Quiet) {
        Write-Host "ROCTUP MCP is not running for this branch."
    }
    return $false
}

function Stop-RoctupMcp {
    Write-Section "Stop ROCTUP MCP Toolkit"

    $state = Read-CurrentDevBranchStateForRoctupMcp -Operation "stop-roctup-mcp"
    Stop-RoctupMcpForState -State $state | Out-Null
}

function Write-RoctupMcpClientSnippets {
    param([object]$State)

    $safeName = Get-ItlBranchMcpStateSafeName -State $State
    $project = Get-ItlBranchMcpProjectSegment
    $port = ConvertTo-IntOrDefault -Value (Get-StateValue -State $State -Name "roctupMcpPort" -Default 0)
    $url = Get-StateValue -State $State -Name "roctupMcpUrl" -Default $(if ($port -gt 0) { Get-RoctupMcpUrl -Port $port } else { "" })
    if (-not $url) {
        return
    }

    $serverName = "itl-$project-$safeName-roctup"
    Write-Host "MCP server name: $serverName"
    Write-Host "MCP streamable-http URL: $url"
}

function Write-RoctupMcpStatusLines {
    param(
        [object]$State,
        [string]$Indent = ""
    )

    $runtime = Get-RoctupMcpRuntimeInfo -State $State
    $status = Get-StateValue -State $State -Name "roctupMcpStatus" -Default ""
    if (-not $status -and $runtime.port -le 0) {
        Write-Host "${Indent}ROCTUP MCP: not configured"
        return
    }

    Write-Host "${Indent}ROCTUP MCP: $($runtime.status)"
    if ($runtime.port -gt 0) {
        Write-Host "${Indent}ROCTUP MCP port: $($runtime.port)"
        Write-Host "${Indent}ROCTUP MCP URL: $($runtime.url)"
    }
    if ($runtime.pid -gt 0) {
        Write-Host "${Indent}ROCTUP MCP PID: $($runtime.pid)"
    }
    $logPath = Get-StateValue -State $State -Name "roctupMcpLogPath" -Default ""
    if ($logPath) {
        Write-Host "${Indent}ROCTUP MCP log: $logPath"
    }
    $errorMessage = Get-StateValue -State $State -Name "roctupMcpError" -Default ""
    if ($errorMessage) {
        Write-Host "${Indent}ROCTUP MCP error: $errorMessage"
    }
}

function Show-RoctupMcpStatus {
    Write-Section "ROCTUP MCP Toolkit status"

    $state = Read-CurrentDevBranchStateForRoctupMcp -Operation "roctup-mcp-status"
    Write-RoctupMcpStatusLines -State $state
    Write-RoctupMcpClientSnippets -State $state
}

function Get-ItlBranchMcpEndpointEntries {
    param([object]$State)

    $entries = @()
    $safeName = Get-ItlBranchMcpStateSafeName -State $State
    $project = Get-ItlBranchMcpProjectSegment
    $devBranchName = Get-StateValue -State $State -Name "devBranchName" -Default $safeName

    $roctupRuntime = Get-RoctupMcpRuntimeInfo -State $State
    if ($roctupRuntime.status -eq "running" -and $roctupRuntime.url) {
        $entries += [pscustomobject]@{
            name = "itl-$project-$safeName-roctup"
            family = "roctup"
            url = $roctupRuntime.url
            timeout = 120000
            devBranchName = $devBranchName
            safeDevBranchName = $safeName
        }
    }

    $vanessaRuntime = Get-VanessaMcpRuntimeInfo -State $State
    if ($vanessaRuntime.status -eq "running" -and $vanessaRuntime.url) {
        $entries += [pscustomobject]@{
            name = "VanessaUi-$safeName"
            family = "vanessa-ui"
            url = $vanessaRuntime.url
            timeout = 120000
            devBranchName = $devBranchName
            safeDevBranchName = $safeName
        }
    }

    return @($entries)
}

function Set-ItlBranchMcpManagedTextBlock {
    param(
        [string]$Path,
        [string]$Body
    )

    $start = "# >>> itl-branch-mcp"
    $end = "# <<< itl-branch-mcp"
    $text = ""
    if (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue) {
        $text = Read-Utf8Text -Path $Path
    }
    $pattern = "(?ms)^" + [regex]::Escape($start) + ".*?^" + [regex]::Escape($end) + "\r?\n?"
    $text = [regex]::Replace($text, $pattern, "")
    $block = $start + [Environment]::NewLine + $Body.TrimEnd() + [Environment]::NewLine + $end + [Environment]::NewLine
    if ($text -and -not $text.EndsWith([Environment]::NewLine)) {
        $text += [Environment]::NewLine
    }
    Write-Utf8Text -Path $Path -Value ($text + $block)
}

function Write-ItlBranchMcpCodexConfig {
    param([object[]]$Endpoints)

    $path = Join-Path $script:ProjectRoot ".codex\config.toml"
    $lines = New-Object System.Collections.ArrayList
    foreach ($endpoint in @($Endpoints | Sort-Object @{ Expression = { [string]$_.name } })) {
        if (-not $endpoint.name -or -not $endpoint.url) {
            continue
        }
        [void]$lines.Add("[mcp_servers.$(ConvertTo-Vibecoding1cMcpTomlString ([string]$endpoint.name))]")
        [void]$lines.Add("url = $(ConvertTo-Vibecoding1cMcpTomlString ([string]$endpoint.url))")
        [void]$lines.Add("enabled = true")
        [void]$lines.Add("startup_timeout_sec = 20")
        [void]$lines.Add("tool_timeout_sec = 120")
        [void]$lines.Add("")
    }

    Set-ItlBranchMcpManagedTextBlock -Path $path -Body ((@($lines) -join [Environment]::NewLine).TrimEnd())
    return $path
}

function Write-ItlBranchMcpKiloConfig {
    param([object[]]$Endpoints)

    $path = Get-Vibecoding1cMcpKiloConfigPath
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
        if (@("itl-branch-mcp", "vanessa-mcp", "vanessa-ui-mcp") -contains $managedBy) {
            $mcp.Remove($key)
        }
    }

    foreach ($endpoint in @($Endpoints | Sort-Object @{ Expression = { [string]$_.name } })) {
        if (-not $endpoint.name -or -not $endpoint.url) {
            continue
        }
        $mcp[[string]$endpoint.name] = [ordered]@{
            type = "remote"
            url = [string]$endpoint.url
            enabled = $true
            timeout = [int]$endpoint.timeout
            managedBy = "itl-branch-mcp"
            family = [string]$endpoint.family
            scope = "branch"
            devBranchName = [string]$endpoint.devBranchName
            safeDevBranchName = [string]$endpoint.safeDevBranchName
        }
    }

    $config["mcp"] = $mcp
    Write-Vibecoding1cMcpJsonFile -Path $path -Value $config
    return $path
}

function Write-ItlBranchMcpClientConfig {
    param([object]$State, [switch]$PreserveAuxiliaryResources)

    Ensure-GitIgnore
    # Remove only legacy ITL-owned remote entries, then materialize the two
    # stable stdio facades. Backend ports never enter client configuration.
    Remove-ItlLegacyBranchMcpEntries
    $path = Write-ItlOnDemandMcpClientConfig -PreserveUserChanges:$PreserveAuxiliaryResources
    if ($path) { Write-Host "ITL on-demand MCP client config: $path" }
}

function Invoke-DevBranchDefaultMcpSetup {
    param([object]$State, [switch]$PreserveAuxiliaryResources)

    $state = $State
    Write-Section "Prepare branch-local MCP"
    if ($PreserveAuxiliaryResources) { Stop-ItlOnDemandBackends -InfoBasePath $State.devBranchInfoBasePath }
    else { Stop-ItlOnDemandBackends }
    $roctupRuntime = Get-RoctupMcpRuntimeInfo -State $state
    if ($roctupRuntime.processAlive) {
        try {
            Stop-RoctupMcpForState -State $state -Quiet | Out-Null
            $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")
        } catch {
            Write-Warning "Could not stop existing ROCTUP MCP during branch preparation. $($_.Exception.Message)"
        }
    }
    $vanessaRuntime = Get-VanessaMcpRuntimeInfo -State $state
    if ($vanessaRuntime.processAlive) {
        try {
            Stop-VanessaMcpForState -State $state -Quiet | Out-Null
            $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")
        } catch {
            Write-Warning "Could not stop existing Vanessa UI MCP during branch preparation. $($_.Exception.Message)"
        }
    }
    Update-DevBranchState -State $state -Updates @{
        roctupMcpPort = 0
        roctupMcpUrl = ""
        roctupMcpHealthUrl = ""
        roctupMcpPid = ""
        roctupMcpStatus = "stopped"
        roctupMcpError = ""
        roctupMcpUpdatedAt = (Get-Date).ToString("o")
        vanessaMcpPort = 0
        vanessaMcpUrl = ""
        vanessaMcpPid = ""
        vanessaMcpStatus = "stopped"
        vanessaMcpError = ""
        vanessaMcpUpdatedAt = (Get-Date).ToString("o")
    }
    $state = Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default "")

    Write-ItlBranchMcpClientConfig -State $state -PreserveAuxiliaryResources:$PreserveAuxiliaryResources
    Write-Host "ROCTUP tools are available through itl-roctup-data resolve_tool/call_tool; each inner call has its own execution guard."
    Write-Host "Vanessa UI tools are available through itl-vanessa-ui resolve_tool/call_tool; each inner call has its own execution guard."
    return (Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default ""))
}

function Invoke-DevBranchMcpRestartAfterInfobaseLoad {
    param(
        [object]$State,
        [object]$LoadResult,
        [string]$Reason = "infobase load"
    )

    if (-not $LoadResult.loaded) {
        return (Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default ""))
    }

    $loadedTarget = [string](Get-StateValue $LoadResult 'infoBasePath' '')
    $loadedKind = [string](Get-StateValue $LoadResult 'infoBaseKind' '')
    if ([string]::IsNullOrWhiteSpace($loadedTarget) -or $loadedKind -notin @('file','server')) {
        throw 'ITL_ONDEMAND_LOAD_TARGET_REQUIRED: the loaded infobase must be identified before backend cleanup.'
    }
    $state = Read-DevBranchState -Name (Get-StateValue -State $State -Name "devBranchName" -Default "")
    $currentTarget = [string](Get-StateValue $state 'devBranchInfoBasePath' '')
    if (-not (Test-ItlOnDemandInfoBaseMatch -First $loadedTarget -Second $currentTarget) -or
        $loadedKind -cne [string](Get-StateValue $state 'infoBaseKind' '')) {
        throw 'ITL_ONDEMAND_LOAD_TARGET_CHANGED: branch database changed after load; no backend was stopped.'
    }
    Write-Host "Stopping on-demand MCP backends for the loaded infobase after $Reason; the next tool call starts fresh instances."
    Stop-ItlOnDemandBackends -InfoBasePath $loadedTarget -Strict
    Write-ItlBranchMcpClientConfig -State $state
    return (Read-DevBranchState -Name (Get-StateValue -State $state -Name "devBranchName" -Default ""))
}

function Test-ItlPathUnderDirectory {
    param(
        [string]$Path,
        [string]$Directory
    )

    if (-not $Path -or -not $Directory) {
        return $false
    }

    $resolvedPath = Get-FullPathNormalized $Path
    $resolvedDir = Get-FullPathNormalized $Directory
    if (-not $resolvedPath -or -not $resolvedDir) {
        return $false
    }
    return ($resolvedPath -eq $resolvedDir -or $resolvedPath.StartsWith($resolvedDir + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -or $resolvedPath.StartsWith($resolvedDir + "/", [System.StringComparison]::OrdinalIgnoreCase))
}

function Assert-DevBranchToolArtifactExportGuard {
    param(
        [object]$State,
        [ValidateSet("configuration", "extension")]
        [string]$ContentKind,
        [string]$ResultPath = ""
    )

    $toolsRoot = Resolve-ProjectPath ".agent-1c/tools"
    $forbiddenNames = @("client_mcp", "VAExtension")
    if ($ContentKind -eq "extension") {
        $extensionName = Require-DevBranchExtensionName -State $State
        if ($forbiddenNames -contains $extensionName) {
            throw "Refusing to export tool extension '$extensionName'. Vanessa UI MCP extensions client_mcp and VAExtension are runtime tooling, not product artifacts."
        }
    }

    $pathsToCheck = @()
    if ($ResultPath) {
        $pathsToCheck += $ResultPath
    }
    $extensionExportPath = Get-StateValue -State $State -Name "extensionDumpPath" -Default (Get-StateValue -State $State -Name "extensionExportPath" -Default "")
    if ($extensionExportPath) {
        $pathsToCheck += (Resolve-ProjectPath $extensionExportPath)
    }
    foreach ($path in $pathsToCheck) {
        if (Test-ItlPathUnderDirectory -Path $path -Directory $toolsRoot) {
            throw "Refusing to export result under runtime tools directory: $path"
        }
    }

    $roctupEpf = Get-StateValue -State $State -Name "roctupMcpEpfPath" -Default ""
    if ($ResultPath -and $roctupEpf -and ((Get-FullPathNormalized $ResultPath) -eq (Get-FullPathNormalized $roctupEpf))) {
        throw "Refusing to export ROCTUP MCP EPF as a product artifact: $ResultPath"
    }
}
