function Get-AuxiliaryContourBranchKey {
    $branch = (Get-GitOutput @("branch", "--show-current")).Trim()
    if ([string]::IsNullOrWhiteSpace($branch)) { $branch = "detached" }
    return (ConvertTo-SafeName $branch)
}

function ConvertTo-AuxiliaryContourId {
    param([Parameter(Mandatory = $true)][string]$Name)

    $value = $Name.Trim().ToLowerInvariant()
    if ($value -notmatch '^[a-z0-9][a-z0-9-]{0,47}$') {
        throw "ITL_AUXILIARY_CONTOUR_NAME_INVALID: '$Name'. Use 1-48 lowercase latin letters, digits, and hyphens."
    }
    return $value
}

function Assert-AuxiliarySetupScalar {
    param([string]$Name, [AllowEmptyString()][string]$Value)
    if ($Value -match '[\r\n]') {
        throw "ITL_AUXILIARY_SETUP_VALUE_INVALID: '$Name' must be a single line."
    }
}

function ConvertTo-AuxiliarySetupExtensions {
    param([string[]]$Values)
    $result = [System.Collections.Generic.List[object]]::new()
    foreach ($value in @($Values)) {
        $separator = $value.IndexOf('=')
        if ($separator -lt 1 -or $separator -ge ($value.Length - 1)) {
            throw "ITL_AUXILIARY_SETUP_EXTENSION_INVALID: use 'ExtensionName=project/relative/path'."
        }
        $name = $value.Substring(0, $separator).Trim()
        $path = $value.Substring($separator + 1).Trim()
        Assert-AuxiliarySetupScalar -Name "extension name" -Value $name
        Assert-AuxiliarySetupScalar -Name "extension path" -Value $path
        [void](Assert-ExportPathInsideProject -ExportPath $path)
        $result.Add([ordered]@{ name = $name; path = $path })
    }
    return @($result.ToArray())
}

function Set-AuxiliaryDotEnvValuesAtomic {
    param([Parameter(Mandatory = $true)][hashtable]$Values)
    $path = Join-Path $script:ProjectRoot ".dev.env"
    $lines = if (Test-Path -LiteralPath $path -PathType Leaf) { @(Read-Utf8Lines -Path $path) } else { @() }
    $seen = @{}
    $updated = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $lines) {
        $replacement = $line
        if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=') {
            $name = $matches[1]
            if ($Values.ContainsKey($name)) {
                $replacement = "$name=$($Values[$name])"
                $seen[$name] = $true
            }
        }
        $updated.Add($replacement)
    }
    foreach ($name in @($Values.Keys | Sort-Object)) {
        if (-not $seen.ContainsKey($name)) { $updated.Add("$name=$($Values[$name])") }
    }
    Write-Utf8TextAtomic -Path $path -Value (($updated.ToArray() -join [Environment]::NewLine) + [Environment]::NewLine)
}

function Configure-AuxiliaryContour {
    if ([string]::IsNullOrWhiteSpace($AuxiliaryContourName)) {
        throw "ITL_AUXILIARY_SETUP_INCOMPLETE: contour name is required."
    }
    $id = ConvertTo-AuxiliaryContourId -Name $AuxiliaryContourName
    $baseMode = $AuxiliaryBaseMode.Trim().ToLowerInvariant()
    if ($baseMode -notin @("managed-file", "attached-readonly", "attached-disposable")) {
        throw "ITL_AUXILIARY_SETUP_INCOMPLETE: choose managed-file, attached-readonly, or attached-disposable."
    }
    $sourceMode = if ($AuxiliarySourceMode) { $AuxiliarySourceMode.Trim().ToLowerInvariant() } else { "load-only" }
    $configurationPath = if ($AuxiliaryConfigurationPath) { $AuxiliaryConfigurationPath.Trim() } else { Get-ExportPath }
    $displayName = if ($AuxiliaryDisplayName) { $AuxiliaryDisplayName.Trim() } else { $id }
    foreach ($item in @(
        @{ name = "display name"; value = $displayName },
        @{ name = "configuration path"; value = $configurationPath },
        @{ name = "infobase path"; value = $AuxiliaryInfoBasePath },
        @{ name = "infobase user"; value = $AuxiliaryInfoBaseUser },
        @{ name = "tests path"; value = $AuxiliaryTestsPath }
    )) { Assert-AuxiliarySetupScalar -Name $item.name -Value ([string]$item.value) }
    if ($baseMode -eq "attached-readonly" -and $sourceMode -ne "load-only") {
        throw "ITL_AUXILIARY_SETUP_READONLY_SOURCE_INVALID: attached-readonly requires load-only."
    }
    if ($baseMode -eq "attached-readonly" -and ([bool]$AuxiliaryIncludePrimaryTests -or $AuxiliaryTestsPath -or $AuxiliaryExtension.Count -gt 0)) {
        throw "ITL_AUXILIARY_SETUP_READONLY_AUTOMATION_INVALID: attached-readonly accepts no automated tests or extension loads."
    }
    if ($baseMode -eq "managed-file" -and ($AuxiliaryInfoBaseKind -or $AuxiliaryInfoBasePath)) {
        throw "ITL_AUXILIARY_SETUP_MANAGED_CONNECTION_INVALID: managed-file creates its own connection and accepts no external infobase kind or path."
    }
    if ($baseMode -ne "managed-file" -and ($AuxiliaryInfoBaseKind -notin @("file", "server") -or [string]::IsNullOrWhiteSpace($AuxiliaryInfoBasePath))) {
        throw "ITL_AUXILIARY_SETUP_CONNECTION_INCOMPLETE: an attached contour requires infobase kind and path."
    }
    [void](Assert-ExportPathInsideProject -ExportPath $configurationPath)
    if ($AuxiliaryTestsPath) { [void](Assert-ExportPathInsideProject -ExportPath $AuxiliaryTestsPath) }
    $extensions = @(ConvertTo-AuxiliarySetupExtensions -Values $AuxiliaryExtension)
    $connectionRef = $id.ToUpperInvariant().Replace('-', '_')
    $entry = [ordered]@{
        displayName = $displayName
        configurationPath = $configurationPath
        baseMode = $baseMode
        connectionRef = $connectionRef
        sourceMode = $sourceMode
        tests = [ordered]@{ includePrimary = [bool]$AuxiliaryIncludePrimaryTests; path = $AuxiliaryTestsPath }
        extensions = $extensions
        mcp = [ordered]@{ roctup = [bool]$AuxiliaryMcpRoctup; vanessaUi = [bool]$AuxiliaryMcpVanessaUi }
    }

    $configPath = $script:ConfigPath
    $configExisted = Test-Path -LiteralPath $configPath -PathType Leaf
    $originalConfig = if ($configExisted) { Read-Utf8Text -Path $configPath } else { "" }
    $config = if ($configExisted) { ConvertTo-Agent1cHashtable -Object ($originalConfig | ConvertFrom-Json) } else { New-DefaultProjectConfig }
    $contours = if ($config.Contains("auxiliaryContours") -and $null -ne $config["auxiliaryContours"]) { ConvertTo-Agent1cHashtable -Object $config["auxiliaryContours"] } else { [ordered]@{} }
    if (-not $AuxiliarySourceMode -and $contours.Contains($id) -and (Test-AuxiliaryExtensionsOnly $contours[$id])) {
        $entry.sourceMode = 'extensions-only'
    }
    $contours[$id] = $entry
    $config["auxiliaryContours"] = $contours

    $previousConfig = $script:Config
    try {
        $script:Config = (($config | ConvertTo-Json -Depth 12) | ConvertFrom-Json)
        [void]@(Get-AuxiliaryContourDefinitions)
    } finally { $script:Config = $previousConfig }

    $dotEnvPath = Join-Path $script:ProjectRoot ".dev.env"
    $dotEnvExisted = Test-Path -LiteralPath $dotEnvPath -PathType Leaf
    $originalDotEnv = if ($dotEnvExisted) { Read-Utf8Text -Path $dotEnvPath } else { "" }
    try {
        if ($baseMode -ne "managed-file" -or $AuxiliaryInfoBaseUser -or $AuxiliaryPasswordMode -ne "keep") {
            $prefix = "ITL_AUX_${connectionRef}_"
            $envValues = @{ ($prefix + "USER") = $AuxiliaryInfoBaseUser }
            if ($baseMode -ne "managed-file") {
                $envValues[$prefix + "INFOBASE_KIND"] = $AuxiliaryInfoBaseKind
                $envValues[$prefix + "INFOBASE_PATH"] = $AuxiliaryInfoBasePath
            }
            if ($AuxiliaryPasswordMode -eq "empty") {
                $envValues[$prefix + "PASSWORD"] = ""
            } elseif ($AuxiliaryPasswordMode -eq "clipboard") {
                if (-not (Get-Command Get-Clipboard -ErrorAction SilentlyContinue)) {
                    throw "ITL_AUXILIARY_SETUP_CLIPBOARD_UNAVAILABLE: copy the password and retry on Windows PowerShell."
                }
                $password = [string](Get-Clipboard -Raw -ErrorAction Stop)
                if ([string]::IsNullOrEmpty($password)) { throw "ITL_AUXILIARY_SETUP_CLIPBOARD_EMPTY: copy the password and retry." }
                Assert-AuxiliarySetupScalar -Name "password from clipboard" -Value $password
                $envValues[$prefix + "PASSWORD"] = $password
            }
            Set-AuxiliaryDotEnvValuesAtomic -Values $envValues
        }
        Write-Utf8TextAtomic -Path $configPath -Value (($config | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
        Read-ProjectConfig
        $configuredContour = Get-AuxiliaryContour -Name $id
    } catch {
        if ($configExisted) { Write-Utf8TextAtomic -Path $configPath -Value $originalConfig }
        elseif (Test-Path -LiteralPath $configPath -PathType Leaf) { Remove-Item -LiteralPath $configPath -Force }
        if ($dotEnvExisted) { Write-Utf8TextAtomic -Path $dotEnvPath -Value $originalDotEnv }
        elseif (Test-Path -LiteralPath $dotEnvPath -PathType Leaf) { Remove-Item -LiteralPath $dotEnvPath -Force }
        throw
    }
    Sync-AuxiliaryContourMcpClientConfig -Contour $configuredContour
    $nextAction = if ($baseMode -eq "attached-readonly") { "status or diagnostic MCP" } else { "update-auxiliary-contour" }
    Write-Host "Auxiliary contour configured: $id. Connection secrets were not written to tracked files. Next action: $nextAction."
}

function Get-AuxiliaryContourDefinitions {
    $root = Get-ConfigValue -Path "auxiliaryContours" -Default $null
    if ($null -eq $root) { return @() }
    if ($root -is [System.Collections.IDictionary]) {
        $entries = @($root.GetEnumerator() | ForEach-Object { [pscustomobject]@{ name = [string]$_.Key; value = $_.Value } })
    } else {
        $entries = @($root.PSObject.Properties | ForEach-Object { [pscustomobject]@{ name = [string]$_.Name; value = $_.Value } })
    }

    $result = [System.Collections.Generic.List[object]]::new()
    $readWriteOwners = @{}
    $primaryPath = (Resolve-ProjectPath (Get-ExportPath)).TrimEnd('\', '/')
    foreach ($entry in $entries) {
        $id = ConvertTo-AuxiliaryContourId -Name $entry.name
        $raw = $entry.value
        if ($null -eq $raw) { throw "ITL_AUXILIARY_CONTOUR_INVALID: '$id' must be an object." }
        $baseMode = ([string](Get-StateValue -State $raw -Name "baseMode" -Default "managed-file")).Trim().ToLowerInvariant()
        if ($baseMode -notin @("managed-file", "attached-readonly", "attached-disposable")) {
            throw "ITL_AUXILIARY_BASE_MODE_INVALID: contour='$id' mode='$baseMode'."
        }
        $sourceMode = ([string](Get-StateValue -State $raw -Name "sourceMode" -Default "load-only")).Trim().ToLowerInvariant()
        if ($sourceMode -notin @("load-only", "read-write", "extensions-only")) {
            throw "ITL_AUXILIARY_SOURCE_MODE_INVALID: contour='$id' mode='$sourceMode'."
        }
        $configurationPath = [string](Get-StateValue -State $raw -Name "configurationPath" -Default (Get-ExportPath))
        $absoluteConfigurationPath = Assert-ExportPathInsideProject -ExportPath $configurationPath
        if ($sourceMode -eq "read-write") {
            if ([string]::Equals($absoluteConfigurationPath.TrimEnd('\', '/'), $primaryPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "ITL_AUXILIARY_PRIMARY_SOURCE_READ_WRITE_FORBIDDEN: contour='$id' path='$configurationPath'."
            }
            $ownerKey = $absoluteConfigurationPath.ToLowerInvariant()
            if ($readWriteOwners.ContainsKey($ownerKey)) {
                throw "ITL_AUXILIARY_SOURCE_OWNER_CONFLICT: contours='$($readWriteOwners[$ownerKey]),$id' path='$configurationPath'."
            }
            $readWriteOwners[$ownerKey] = $id
        }
        $connectionRef = ([string](Get-StateValue -State $raw -Name "connectionRef" -Default $id)).Trim().ToUpperInvariant().Replace('-', '_')
        if ($connectionRef -notmatch '^[A-Z][A-Z0-9_]{0,47}$') {
            throw "ITL_AUXILIARY_CONNECTION_REF_INVALID: contour='$id' ref='$connectionRef'."
        }
        $tests = Get-StateValue -State $raw -Name "tests" -Default ([pscustomobject]@{})
        $mcp = Get-StateValue -State $raw -Name "mcp" -Default ([pscustomobject]@{})
        $extensions = @()
        $extensionProperty = $raw.PSObject.Properties["extensions"]
        $declaredExtensions = if ($null -ne $extensionProperty -and $null -ne $extensionProperty.Value) { @($extensionProperty.Value) } else { @() }
        foreach ($extension in $declaredExtensions) {
            $extensionName = [string](Get-StateValue -State $extension -Name "name" -Default "")
            $extensionPath = [string](Get-StateValue -State $extension -Name "path" -Default "")
            if (-not $extensionName -or -not $extensionPath) {
                throw "ITL_AUXILIARY_EXTENSION_INVALID: contour='$id' requires extension name and path."
            }
            [void](Assert-ExportPathInsideProject -ExportPath $extensionPath)
            $extensions += [pscustomobject]@{ name = $extensionName; path = $extensionPath }
        }
        if ($sourceMode -eq 'extensions-only' -and ($baseMode -ne 'attached-disposable' -or -not $extensions.Count)) {
            throw "ITL_AUXILIARY_EXTENSIONS_ONLY_INVALID: contour='$id' requires an attached-disposable copy and declared extensions. Repeat configure-auxiliary-contour."
        }
        $testsIncludePrimary = [bool](Get-StateValue -State $tests -Name "includePrimary" -Default $true)
        $testsPath = [string](Get-StateValue -State $tests -Name "path" -Default "")
        if ($testsIncludePrimary -and $testsPath) {
            $primaryTests = (Resolve-ProjectPath (Get-ConfigValue -Path "testsPath" -Default "tests/features")).TrimEnd('\', '/')
            $contourTests = (Assert-ExportPathInsideProject -ExportPath $testsPath).TrimEnd('\', '/')
            $primaryPrefix = $primaryTests + [IO.Path]::DirectorySeparatorChar
            $contourPrefix = $contourTests + [IO.Path]::DirectorySeparatorChar
            if ([string]::Equals($primaryTests, $contourTests, [StringComparison]::OrdinalIgnoreCase) -or
                $contourTests.StartsWith($primaryPrefix, [StringComparison]::OrdinalIgnoreCase) -or
                $primaryTests.StartsWith($contourPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                throw "ITL_AUXILIARY_TEST_PATH_OVERLAP: contour='$id' primary='$primaryTests' contourTests='$contourTests'. Use disjoint suite roots."
            }
        }
        $result.Add([pscustomobject][ordered]@{
            name = $id
            displayName = [string](Get-StateValue -State $raw -Name "displayName" -Default $id)
            baseMode = $baseMode
            connectionRef = $connectionRef
            sourceMode = $sourceMode
            configurationPath = $configurationPath
            absoluteConfigurationPath = $absoluteConfigurationPath
            extensions = @($extensions)
            testsIncludePrimary = $testsIncludePrimary
            testsPath = $testsPath
            mcpRoctup = [bool](Get-StateValue -State $mcp -Name "roctup" -Default $false)
            mcpVanessaUi = [bool](Get-StateValue -State $mcp -Name "vanessaUi" -Default $false)
        })
    }
    return @($result.ToArray())
}

function Get-AuxiliaryContour {
    param([string]$Name = $AuxiliaryContourName)
    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw "ITL_AUXILIARY_CONTOUR_REQUIRED: pass -AuxiliaryContourName."
    }
    $id = ConvertTo-AuxiliaryContourId -Name $Name
    $match = @(Get-AuxiliaryContourDefinitions | Where-Object { $_.name -ceq $id })
    if ($match.Count -ne 1) {
        throw "ITL_AUXILIARY_CONTOUR_NOT_FOUND: '$id'."
    }
    return $match[0]
}

function Get-AuxiliaryContourStatePath {
    param([Parameter(Mandatory = $true)][object]$Contour)
    $branchKey = Get-AuxiliaryContourBranchKey
    return (Join-Path $script:ProjectRoot ".agent-1c\auxiliary-contours\$branchKey\$($Contour.name).json")
}

function Read-AuxiliaryContourState {
    param([Parameter(Mandatory = $true)][object]$Contour)
    $path = Get-AuxiliaryContourStatePath -Contour $Contour
    if (-not (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue)) { return $null }
    try { return (Read-Utf8Text -Path $path | ConvertFrom-Json) }
    catch { throw "ITL_AUXILIARY_STATE_INVALID: contour='$($Contour.name)' path='$path' error='$($_.Exception.Message)'" }
}

function Save-AuxiliaryContourState {
    param(
        [Parameter(Mandatory = $true)][object]$Contour,
        [Parameter(Mandatory = $true)][hashtable]$Updates,
        [switch]$Replace
    )
    $state = [ordered]@{}
    if (-not $Replace) {
        $existing = Read-AuxiliaryContourState -Contour $Contour
        if ($existing) { foreach ($property in $existing.PSObject.Properties) { $state[$property.Name] = $property.Value } }
    }
    foreach ($key in $Updates.Keys) { $state[$key] = $Updates[$key] }
    $state["schemaVersion"] = 1
    $state["contour"] = $Contour.name
    $state["branch"] = (Get-GitOutput @("branch", "--show-current")).Trim()
    $state["updatedAt"] = (Get-Date).ToString("o")
    $path = Get-AuxiliaryContourStatePath -Contour $Contour
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    Write-Utf8TextAtomic -Path $path -Value (($state | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
    return (Read-Utf8Text -Path $path | ConvertFrom-Json)
}

function Get-AuxiliaryContourConnection {
    param([Parameter(Mandatory = $true)][object]$Contour)
    if ($Contour.baseMode -eq "managed-file") {
        $branchKey = Get-AuxiliaryContourBranchKey
        $kind = "file"
        $path = Join-Path $script:ProjectRoot ".agent-1c\infobases\auxiliary\$branchKey\$($Contour.name)"
        $prefix = "ITL_AUX_$($Contour.connectionRef)_"
        $user = [string](Get-EnvValue -Name ($prefix + "USER") -Default "")
        $password = [string](Get-EnvValue -Name ($prefix + "PASSWORD") -Default "")
    } else {
        $prefix = "ITL_AUX_$($Contour.connectionRef)_"
        $kind = ([string](Get-EnvValue -Name ($prefix + "INFOBASE_KIND") -Default "")).Trim().ToLowerInvariant()
        $path = [string](Get-EnvValue -Name ($prefix + "INFOBASE_PATH") -Default "")
        $user = [string](Get-EnvValue -Name ($prefix + "USER") -Default "")
        $password = [string](Get-EnvValue -Name ($prefix + "PASSWORD") -Default "")
        if ($kind -notin @("file", "server") -or [string]::IsNullOrWhiteSpace($path)) {
            throw "ITL_AUXILIARY_CONNECTION_MISSING: contour='$($Contour.name)' requires ${prefix}INFOBASE_KIND and ${prefix}INFOBASE_PATH in .dev.env."
        }
        if ($kind -eq "file") { $path = Resolve-Agent1cFullPath -Path $path }
    }
    $identityText = "$kind`0$path"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $identityHash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identityText)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject][ordered]@{ kind = $kind; path = $path; user = $user; password = $password; identityHash = $identityHash }
}

function Get-AuxiliaryContourUserIdentityHash {
    param([AllowEmptyString()][string]$User)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$User)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Ensure-AuxiliaryContourUnsafeActionProtection {
    param(
        [Parameter(Mandatory = $true)][object]$Contour,
        [Parameter(Mandatory = $true)][object]$Connection
    )
    if ($Contour.baseMode -ne "managed-file") { return }
    Assert-AuxiliaryContourMutationAllowed -Contour $Contour -Operation "unsafe-action protection confirmation"
    if ([string]::IsNullOrWhiteSpace([string]$Connection.user)) {
        Throw-AuxiliaryContourBootstrapUserRequired -Contour $Contour -Connection $Connection
    }

    $userIdentityHash = Get-AuxiliaryContourUserIdentityHash -User ([string]$Connection.user)
    $state = Read-AuxiliaryContourState -Contour $Contour
    $proof = Get-StateValue -State $state -Name "unsafeActionProtectionProof" -Default $null
    if ($proof -and
        [int](Get-StateValue -State $proof -Name "schemaVersion" -Default 0) -eq 1 -and
        [bool](Get-StateValue -State $proof -Name "confirmed" -Default $false) -and
        [string](Get-StateValue -State $proof -Name "connectionIdentityHash" -Default "") -ceq [string]$Connection.identityHash -and
        [string](Get-StateValue -State $proof -Name "userIdentityHash" -Default "") -ceq $userIdentityHash) {
        return
    }

    if (-not (Test-InteractiveInputAvailable)) {
        throw "ITL_AUXILIARY_UNSAFE_ACTION_PROTECTION_CONFIRMATION_REQUIRED: contour='$($Contour.name)' infoBaseKey='$($Connection.identityHash)' requiredAction=rerun-update-auxiliary-contour-interactively."
    }
    $confirmation = Confirm-DevBranchUnsafeActionProtection `
        -InfoBaseKind $Connection.kind `
        -InfoBasePath $Connection.path `
        -DevBranchName "aux-$($Contour.name)" `
        -SetupModeOverride "manual-confirm" `
        -InfoBaseUserOverride ([string]$Connection.user) `
        -InfoBasePasswordOverride ([string]$Connection.password)
    if (-not [bool](Get-StateValue -State $confirmation -Name "confirmed" -Default $false)) {
        throw "ITL_AUXILIARY_UNSAFE_ACTION_PROTECTION_CONFIRMATION_REQUIRED: contour='$($Contour.name)' infoBaseKey='$($Connection.identityHash)' requiredAction=confirm-unsafe-action-protection."
    }
    Save-AuxiliaryContourState -Contour $Contour -Updates @{
        unsafeActionProtectionProof = [pscustomobject][ordered]@{
            schemaVersion = 1
            connectionIdentityHash = [string]$Connection.identityHash
            userIdentityHash = $userIdentityHash
            confirmed = $true
            mode = [string](Get-StateValue -State $confirmation -Name "mode" -Default "manual-confirm")
            confirmedAt = [string](Get-StateValue -State $confirmation -Name "confirmedAt" -Default (Get-Date).ToString("o"))
        }
    } | Out-Null
}

function Throw-AuxiliaryContourBootstrapUserRequired {
    param(
        [Parameter(Mandatory = $true)][object]$Contour,
        [Parameter(Mandatory = $true)][object]$Connection
    )
    throw "ITL_AUXILIARY_UNSAFE_ACTION_PROTECTION_CONFIRMATION_REQUIRED: contour='$($Contour.name)' infoBase='$($Connection.path)' infoBaseKey='$($Connection.identityHash)' requiredAction=create-user-in-auxiliary-configurator-then-configure-auxiliary-contour-user-and-rerun-update-auxiliary-contour-interactively. The user list is separate from the loaded configuration; create a dedicated user with the required administrative role in this infobase, disable unsafe-action protection for that user, then configure its credentials through the contour setup action before confirming. If this base still has no configuration after an earlier blocked update, run reset-auxiliary-contour and repeat update to load the configuration first."
}

function Assert-AuxiliaryContourMutationAllowed {
    param([Parameter(Mandatory = $true)][object]$Contour, [string]$Operation)
    if ($Contour.baseMode -eq "attached-readonly") {
        throw "ITL_AUXILIARY_READONLY_MUTATION_FORBIDDEN: contour='$($Contour.name)' operation='$Operation'."
    }
}

function Ensure-AuxiliaryManagedInfoBase {
    param([Parameter(Mandatory = $true)][object]$Contour, [Parameter(Mandatory = $true)][object]$Connection)
    if ($Contour.baseMode -ne "managed-file") { Assert-InfoBaseAvailable -Kind $Connection.kind -Path $Connection.path -SettingName "auxiliary contour '$($Contour.name)'"; return }
    $databasePath = Join-Path $Connection.path "1Cv8.1CD"
    if (Test-Path -LiteralPath $databasePath -PathType Leaf -ErrorAction SilentlyContinue) { return }
    if (Test-Path -LiteralPath $Connection.path -PathType Container -ErrorAction SilentlyContinue) {
        if (@(Get-ChildItem -LiteralPath $Connection.path -Force -ErrorAction Stop).Count -gt 0) {
            throw "ITL_AUXILIARY_MANAGED_INFOBASE_INVALID: '$($Connection.path)' is non-empty without 1Cv8.1CD."
        }
    } else { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Connection.path) | Out-Null }
    $platformPath = Get-PlatformPath
    $logsPath = Resolve-ProjectPath (Get-ConfigValue -Path "logsPath" -Default "logs/1c")
    New-Item -ItemType Directory -Force -Path $logsPath | Out-Null
    $logPath = New-TimestampedFilePath -Directory $logsPath -Prefix "1c-aux-$($Contour.name)-create-" -Extension ".log"
    $arguments = @("CREATEINFOBASE", (New-FileInfoBaseConnectionString -Path $Connection.path), "/DisableStartupDialogs", "/Out", $logPath)
    $nativeArguments = @($arguments)
    $result = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind "file" -InfoBasePath $Connection.path -RequiredSessions 1 -Purpose "auxiliary-infobase-create" -ScriptBlock {
        Invoke-NativeProcessAndWaitResult -FilePath $platformPath -Arguments $nativeArguments -OneCCreateInfoBaseSyntax -TimeoutSeconds 300
    }
    if ($result.timedOut -or $result.exitCode -ne 0 -or -not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw "ITL_AUXILIARY_INFOBASE_CREATE_FAILED: contour='$($Contour.name)' exitCode=$($result.exitCode) timedOut=$($result.timedOut) log='$logPath'."
    }
}

function Get-ItlAuxiliaryDatabasePlan {
    param([object]$State,
        [ValidateSet('update-auxiliary-contour', 'check-auxiliary-contour', 'dump-auxiliary-contour', 'export-auxiliary-contour-result', 'reset-auxiliary-contour')][string]$Operation,
        [string]$ServiceGeneration = '')
    $contour = Get-AuxiliaryContour
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    $target = [pscustomobject]@{kind=$connection.kind;path=$connection.path}
    $bases = @($target)
    $servicePlan = $null; $serviceTarget = $null
    if ($Operation -eq 'check-auxiliary-contour') {
        # Run-DevBranchTests prepares the primary branch tooling and manager,
        # then maps primary TestClient profiles onto the selected auxiliary base.
        $primaryPlan = Get-ItlDevBranchMutationDatabasePlan -State $State -Operation update-dev-branch-base
        $bases += @($primaryPlan.bases)
        $serviceTarget = $primaryPlan.target
        $servicePlan = Get-VanessaServiceInfoBasePlan -State $State -CandidateGeneration $ServiceGeneration
        $bases += [pscustomobject]@{kind=$servicePlan.kind;path=$servicePlan.path}
        $manifest = Read-VanessaTestClientManifest
        if ($null -ne $manifest) {
            $bases += @(Get-VanessaTestClientDatabaseResources -Topology $manifest -DefaultState $State -ForAdmission -PrimaryContourName $contour.name)
        }
    }
    foreach ($runtime in @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $target.path
    })) {
        $bases += @(Get-ItlOnDemandRuntimeDatabaseConnections -RuntimeState $runtime -Family ([string]$runtime.family) -FallbackTarget $target)
    }
    $unique = @{}
    foreach ($base in $bases) { $unique[($base.kind + '|' + $base.path).ToLowerInvariant()] = $base }
    return [pscustomobject]@{target=$target;bases=@($unique.Keys | Sort-Object | ForEach-Object {$unique[$_]});servicePlan=$servicePlan;serviceTarget=$serviceTarget;auxiliaryContour=$contour.name}
}

function Stop-AuxiliaryContourRuntimeBeforeMutation {
    param([Parameter(Mandatory = $true)][object]$Contour, [Parameter(Mandatory = $true)][object]$Connection, [string]$Reason)
    $script:OneCExecutionDrainRequest = [pscustomobject]@{
        drainKind='auxiliary';contour=$Contour;infoBaseKind=$Connection.kind;infoBasePath=$Connection.path;reason=$Reason
    }
    Set-RunStage -Stage 'auxiliary.drain-planned' -Detail "Owned auxiliary runtime drain will run after execution guard admission for $Reason."
}

function Invoke-AuxiliaryOwnedRuntimeDrainUnderExecutionGuard {
    param([Parameter(Mandatory = $true)][object]$Request)
    Set-RunStage -Stage 'auxiliary.stop-runtime' -Detail "Stopping owned auxiliary runtime before $($Request.reason); foreign sessions are preserved."
    Stop-ItlOnDemandBackends -InfoBasePath $Request.infoBasePath -Strict
    $remainingOwned = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object {
        Test-ItlOnDemandInfoBaseMatch -First ([string]$_.infoBasePath) -Second $Request.infoBasePath
    })
    if ($remainingOwned.Count -gt 0) { throw 'ITL_AUXILIARY_RUNTIME_DRAIN_FAILED: owned backend remains after cleanup.' }
    $external = @(Get-OneCInfoBaseSessionProcesses -InfoBaseKind $Request.infoBaseKind -InfoBasePath $Request.infoBasePath)
    if ($external.Count -gt 0) {
        throw "EXECUTION_GUARD_EXTERNAL_CONFLICT: auxiliary='$($Request.contour.name)' pids='$(@($external.pid) -join ',')'"
    }
}

function Test-AuxiliaryExtensionsOnly {
    param($Contour)
    return (Get-StateValue -State $Contour -Name 'sourceMode') -eq 'extensions-only'
}

function Get-AuxiliaryContourFingerprint {
    param([Parameter(Mandatory = $true)][object]$Contour)
    $configuration = Get-ConfigSourceFingerprint -ExportPath $Contour.configurationPath
    $extensions = @()
    foreach ($extension in @($Contour.extensions)) {
        $source = Get-ConfigSourceFingerprint -ExportPath $extension.path
        $extensions += [pscustomobject]@{ name = $extension.name; path = $extension.path; fingerprint = $source.fingerprint }
    }
    $payload = @($configuration.fingerprint) + @($extensions | ForEach-Object { "$($_.name)`0$($_.fingerprint)" })
    $sha = [System.Security.Cryptography.SHA256]::Create()
    if (Test-AuxiliaryExtensionsOnly $Contour) { $payload += 'extensions-only' }
    try { $combined = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($payload -join "`n"))))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [pscustomobject]@{ combined = "v1|aux-source-sha256|$combined"; configuration = $configuration; extensions = @($extensions) }
}

function Assert-AuxiliaryContourReady {
    param([Parameter(Mandatory = $true)][object]$Contour, [string]$Operation)
    $connection = Get-AuxiliaryContourConnection -Contour $Contour
    $state = Read-AuxiliaryContourState -Contour $Contour
    $source = Get-AuxiliaryContourFingerprint -Contour $Contour
    if (-not $state -or [string](Get-StateValue -State $state -Name "readinessStatus" -Default "") -ne "ready" -or
        [string](Get-StateValue -State $state -Name "connectionIdentityHash" -Default "") -cne $connection.identityHash -or
        [string](Get-StateValue -State $state -Name "sourceFingerprint" -Default "") -cne $source.combined -or
        ($Contour.baseMode -ne "attached-readonly" -and -not (Test-DevBranchEnterpriseNormalizationProved -State $state))) {
        throw "ITL_AUXILIARY_INFOBASE_NOT_READY: contour='$($Contour.name)' operation='$Operation' requiredAction=update-auxiliary-contour."
    }
    return [pscustomobject]@{ contour = $Contour; connection = $connection; state = $state; source = $source }
}

function Import-AuxiliaryExtensionCandidate {
    # Puts a built CFE beside the unchanged configuration for one native check, without
    # the full reload. Any other use of the contour still needs update-auxiliary-contour.
    param([Parameter(Mandatory = $true)][object]$Contour, [Parameter(Mandatory = $true)][string]$ExtensionName, [Parameter(Mandatory = $true)][string]$CfePath)
    Assert-AuxiliaryContourMutationAllowed -Contour $Contour -Operation "extension-candidate"
    $connection = Get-AuxiliaryContourConnection -Contour $Contour
    $state = Read-AuxiliaryContourState -Contour $Contour
    if (-not $state -or [string](Get-StateValue -State $state -Name "readinessStatus" -Default "") -cnotin @("ready", "extension-candidate") -or
        [string](Get-StateValue -State $state -Name "connectionIdentityHash" -Default "") -cne $connection.identityHash -or
        [string](Get-StateValue -State $state -Name "configurationFingerprint" -Default "") -cne (Get-ConfigSourceFingerprint -ExportPath $Contour.configurationPath).fingerprint) {
        throw "ITL_AUXILIARY_INFOBASE_NOT_READY: contour='$($Contour.name)' operation='extension-candidate' requiredAction=update-auxiliary-contour."
    }
    Save-AuxiliaryContourState -Contour $Contour -Updates @{
        readinessStatus = "extension-candidate"; sourceFingerprint = ""; lastVerificationStatus = "stale"; lastVerificationFingerprint = ""
    } | Out-Null
    Stop-AuxiliaryContourRuntimeBeforeMutation -Contour $Contour -Connection $connection -Reason "extension candidate load"
    Invoke-Designer -InfoBasePath $connection.path -InfoBaseKind $connection.kind -User $connection.user -Password $connection.password -DesignerArgs @("/LoadCfg", $CfePath, "-Extension", $ExtensionName) | Out-Null
    return $connection
}

function Sync-AuxiliaryContourMcpClientConfig {
    param([Parameter(Mandatory = $true)][object]$Contour)
    if (-not $Contour.mcpRoctup -and -not $Contour.mcpVanessaUi) { return }
    try { Write-ItlOnDemandMcpClientConfig -Client (Get-ItlActiveClient) | Out-Null }
    catch { Write-Warning "Auxiliary contour is ready, but MCP client reconciliation is incomplete: $($_.Exception.Message)" }
}

function Assert-AuxiliaryExtensionBaseline {
    param($Contour, $Connection)
    # The supplied tree is never a dump destination. ConfigDumpInfo is a platform
    # index, excluded by Get-ConfigTreeDigest too. Compare the other files as bytes.
    $root = Resolve-ProjectPath '.agent-1c'
    $scratch = Join-Path $root ('cf-' + [guid]::NewGuid().ToString('N'))
    $reference = $Contour.absoluteConfigurationPath
    $message = "ITL_AUXILIARY_BASELINE_MISMATCH: contour='$($Contour.name)'. Use the matching disposable copy and its complete hierarchical dump, then repeat update-auxiliary-contour."
    $expected = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $actual = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if (-not (Get-DesignerDumpArtifactState -Path $reference -FilePaths $expected).ready) { throw $message }
    New-Item -ItemType Directory -Path $scratch -ErrorAction Stop | Out-Null
    try {
        Invoke-Designer -InfoBasePath $Connection.path -InfoBaseKind $Connection.kind -User $Connection.user -Password $Connection.password -DesignerArgs @('/DumpConfigToFiles', $scratch, '-Format', 'Hierarchical') | Out-Null
        if (-not (Get-DesignerDumpArtifactState -Path $scratch -FilePaths $actual).ready -or -not $expected.SetEquals($actual)) { throw $message }
        foreach ($relative in $actual) {
            if ($relative -ieq 'ConfigDumpInfo.xml') { continue }
            $original = Get-FileHash -LiteralPath (Join-Path $reference $relative) -Algorithm SHA256 -ErrorAction Stop
            $current = Get-FileHash -LiteralPath (Join-Path $scratch $relative) -Algorithm SHA256 -ErrorAction Stop
            if ($original.Hash -cne $current.Hash) { throw "$message file='$relative'" }
        }
    } finally {
        if ((Split-Path -Parent $scratch) -eq $root -and (Split-Path -Leaf $scratch) -cmatch '^cf-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Stop
        }
    }
}

function Update-AuxiliaryContour {
    $contour = Get-AuxiliaryContour
    Assert-AuxiliaryContourMutationAllowed -Contour $contour -Operation "update"
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    $newManagedInfoBase = $contour.baseMode -eq "managed-file" -and
        -not (Test-Path -LiteralPath (Join-Path $connection.path "1Cv8.1CD") -PathType Leaf -ErrorAction SilentlyContinue)
    Ensure-AuxiliaryManagedInfoBase -Contour $contour -Connection $connection
    $source = Get-AuxiliaryContourFingerprint -Contour $contour
    $state = Read-AuxiliaryContourState -Contour $contour
    if ($state -and [string](Get-StateValue -State $state -Name "enterpriseNormalizationStatus" -Default "") -eq "failed" -and
        $Action -ne "update-auxiliary-contour") {
        throw "ITL_AUXILIARY_NORMALIZATION_RETRY_REQUIRED: contour='$($contour.name)' has a failed Enterprise normalization; requiredAction=update-auxiliary-contour. No automatic Enterprise replay was started."
    }
    if ($state -and [string](Get-StateValue -State $state -Name "readinessStatus" -Default "") -eq "ready" -and
        [string](Get-StateValue -State $state -Name "connectionIdentityHash" -Default "") -ceq $connection.identityHash -and
        [string](Get-StateValue -State $state -Name "sourceFingerprint" -Default "") -ceq $source.combined -and
        -not (Test-DevBranchEnterpriseNormalizationProved -State $state) -and $Action -ne "update-auxiliary-contour") {
        throw "ITL_AUXILIARY_NORMALIZATION_PROOF_UNVERIFIED: contour='$($contour.name)' has no run result; requiredAction=update-auxiliary-contour. No automatic Enterprise replay was started."
    }
    if ($state -and [string](Get-StateValue -State $state -Name "readinessStatus" -Default "") -eq "ready" -and
        [string](Get-StateValue -State $state -Name "connectionIdentityHash" -Default "") -ceq $connection.identityHash -and
        [string](Get-StateValue -State $state -Name "sourceFingerprint" -Default "") -ceq $source.combined -and
        (Test-DevBranchEnterpriseNormalizationProved -State $state)) {
        Ensure-AuxiliaryContourUnsafeActionProtection -Contour $contour -Connection $connection
        Sync-AuxiliaryContourMcpClientConfig -Contour $contour
        Write-Host "Auxiliary contour '$($contour.name)' is already current."
        return
    }
    $normalizationStarted = $false
    try {
        if ($contour.baseMode -eq "managed-file" -and -not $newManagedInfoBase) {
            Ensure-AuxiliaryContourUnsafeActionProtection -Contour $contour -Connection $connection
        }
        Save-AuxiliaryContourState -Contour $contour -Updates @{
            readinessStatus = "pending"; connectionIdentityHash = $connection.identityHash; sourceFingerprint = ""
            lastVerificationStatus = "stale"; lastVerificationFingerprint = ""; lastError = ""
            lastLoadStatus = ""; lastLoadMode = ""; enterpriseNormalizationStatus = "not-run"
            enterpriseNormalizationProofVersion = 0; lastEnterpriseAutoUpdateResultPath = ""
        } | Out-Null
        Stop-AuxiliaryContourRuntimeBeforeMutation -Contour $contour -Connection $connection -Reason "auxiliary configuration load"
        $loadUser = if ($newManagedInfoBase) { "" } else { $connection.user }
        $loadPassword = if ($newManagedInfoBase) { "" } else { $connection.password }
        if (Test-AuxiliaryExtensionsOnly $contour) {
            $context = [pscustomobject]@{ contour=$contour; source=$source }
            $null = Get-AuxiliaryBundlePlan -Ready $context -Selection $contour.extensions.name
            Assert-AuxiliaryExtensionBaseline -Contour $contour -Connection $connection
            $configLoad = [pscustomobject]@{ configLoadStatus='unchanged'; loadModeUsed='extensions-only' }
        } else {
            $configLoad = Invoke-ConfigLoadWithFallback -CheckProfile (Get-PlatformCheckProfile) -InfoBasePath $connection.path -InfoBaseKind $connection.kind -State $null -AbsoluteExportPath $contour.absoluteConfigurationPath -ListFilePath "" -FileCount $source.configuration.fileCount -SourceFingerprint $source.configuration.fingerprint -ContentKind configuration -RequireGate6 -Mode "Full" -User $loadUser -Password $loadPassword
        }
        if ($newManagedInfoBase) {
            Save-AuxiliaryContourState -Contour $contour -Updates @{
                lastLoadStatus = $configLoad.configLoadStatus; lastLoadMode = $configLoad.loadModeUsed
            } | Out-Null
            Throw-AuxiliaryContourBootstrapUserRequired -Contour $contour -Connection $connection
        }
        foreach ($extension in @($contour.extensions)) {
            $absoluteExtensionPath = Assert-ExportPathInsideProject -ExportPath $extension.path
            $extensionSource = Get-ConfigSourceFingerprint -ExportPath $extension.path
            Invoke-ConfigLoadWithFallback -CheckProfile (Get-PlatformCheckProfile) -InfoBasePath $connection.path -InfoBaseKind $connection.kind -State $null -AbsoluteExportPath $absoluteExtensionPath -ListFilePath "" -FileCount $extensionSource.fileCount -SourceFingerprint $extensionSource.fingerprint -ContentKind extension -ExtensionName $extension.name -Mode "Full" -User $loadUser -Password $loadPassword | Out-Null
        }
        Save-AuxiliaryContourState -Contour $contour -Updates @{
            lastLoadStatus = $configLoad.configLoadStatus; lastLoadMode = $configLoad.loadModeUsed
        } | Out-Null
        Ensure-AuxiliaryContourUnsafeActionProtection -Contour $contour -Connection $connection
        $script:LastEnterpriseAutoUpdateResultPath = ''
        $normalizationStarted = $true
        $normalization = Invoke-DevBranchEnterpriseAutoUpdate -State ([pscustomobject]@{ devBranchInfoBasePath = $connection.path; infoBaseKind = $connection.kind }) -User $connection.user -Password $connection.password -RecoveryAction update-auxiliary-contour
        Save-AuxiliaryContourState -Contour $contour -Updates @{
            readinessStatus = "ready"; connectionIdentityHash = $connection.identityHash; sourceFingerprint = $source.combined
            configurationFingerprint = $source.configuration.fingerprint; extensionFingerprints = @($source.extensions)
            lastLoadStatus = $configLoad.configLoadStatus; lastLoadMode = $configLoad.loadModeUsed
            enterpriseNormalizationStatus = "passed"; enterpriseNormalizationProofVersion = 1; enterpriseNormalizedAt = $normalization.updatedAt
            lastEnterpriseAutoUpdateResultPath = $normalization.resultPath; lastLogPath = $normalization.logPath; lastUpdatedAt = (Get-Date).ToString("o"); lastError = ""
        } | Out-Null
    } catch {
        $confirmationRequired = $_.Exception.Message -match '^ITL_AUXILIARY_UNSAFE_ACTION_PROTECTION_CONFIRMATION_REQUIRED:'
        Save-AuxiliaryContourState -Contour $contour -Updates @{
            readinessStatus = if ($confirmationRequired) { "confirmation-required" } else { "failed" }
            enterpriseNormalizationStatus = if ($normalizationStarted) { "failed" } else { "not-run" }
            enterpriseNormalizationProofVersion = 0
            lastEnterpriseAutoUpdateResultPath = if ($normalizationStarted) { [string]$script:LastEnterpriseAutoUpdateResultPath } else { "" }
            lastError = $_.Exception.Message; lastLogPath = $script:LastLogPath
        } | Out-Null
        throw
    }
    Sync-AuxiliaryContourMcpClientConfig -Contour $contour
    Write-Host "Auxiliary contour updated: $($contour.name) -> $($connection.kind):$($connection.path)"
}

function Invoke-AuxiliaryConfigurationDump {
    param([object]$Contour, [object]$Connection)
    if ($Contour.sourceMode -ne "read-write") { throw "ITL_AUXILIARY_DUMP_LOAD_ONLY_FORBIDDEN: contour='$($Contour.name)'." }
    $target = $Contour.absoluteConfigurationPath
    $transaction = Initialize-Agent1cProjectTransactionSlot -Kind "c" -Target $target
    $targetExisted = Test-Path -LiteralPath $target -PathType Container -ErrorAction SilentlyContinue
    $targetMoved = $false; $installed = $false
    try {
        New-Item -ItemType Directory -Force -Path $transaction.stage | Out-Null
        Invoke-Designer -InfoBasePath $Connection.path -InfoBaseKind $Connection.kind -User $Connection.user -Password $Connection.password -DesignerArgs @("/DumpConfigToFiles", $transaction.stage, "-Format", "Hierarchical") | Out-Null
        $dumpState = Get-DesignerDumpArtifactState -Path $transaction.stage
        if (-not $dumpState.ready) { throw "Auxiliary dump did not create complete Configuration.xml and ConfigDumpInfo.xml." }
        if ($targetExisted) { Move-Item -LiteralPath $target -Destination $transaction.backup; $targetMoved = $true }
        Move-Item -LiteralPath $transaction.stage -Destination $target; $installed = $true
        Complete-Agent1cProjectTransactionSlot -Paths $transaction
    } catch {
        $original = $_.Exception.Message
        if ($installed -and (Test-Path -LiteralPath $target)) { Remove-Item -LiteralPath $target -Recurse -Force }
        if ($targetMoved -and (Test-Path -LiteralPath $transaction.backup)) { Move-Item -LiteralPath $transaction.backup -Destination $target }
        throw "ITL_AUXILIARY_DUMP_FAILED: $original staging='$($transaction.slot)'"
    }
}

function Dump-AuxiliaryContour {
    $contour = Get-AuxiliaryContour
    Assert-AuxiliaryContourMutationAllowed -Contour $contour -Operation "dump"
    if ($contour.sourceMode -ne "read-write") { throw "ITL_AUXILIARY_DUMP_LOAD_ONLY_FORBIDDEN: contour='$($contour.name)'." }
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    Stop-AuxiliaryContourRuntimeBeforeMutation -Contour $contour -Connection $connection -Reason "auxiliary configuration dump"
    Invoke-AuxiliaryConfigurationDump -Contour $contour -Connection $connection
    $source = Get-AuxiliaryContourFingerprint -Contour $contour
    Save-AuxiliaryContourState -Contour $contour -Updates @{ readinessStatus = "ready"; connectionIdentityHash = $connection.identityHash; sourceFingerprint = $source.combined; lastDumpAt = (Get-Date).ToString("o"); lastVerificationStatus = "stale"; lastVerificationFingerprint = ""; lastLogPath = $script:LastLogPath } | Out-Null
    Write-Host "Auxiliary configuration dumped transactionally: $($contour.configurationPath)"
}

function Check-AuxiliaryContour {
    $contour = Get-AuxiliaryContour
    if ($contour.baseMode -ne "attached-readonly") { Update-AuxiliaryContour }
    $ready = Assert-AuxiliaryContourReady -Contour $contour -Operation "check"
    Invoke-AuxiliaryContourVanessaTests -ReadyContext $ready -TestSet $AuxiliaryTestSet
}

function Get-AuxiliaryVerificationFingerprint {
    param([Parameter(Mandatory = $true)][object]$ReadyContext, [Parameter(Mandatory = $true)][string[]]$FeaturePaths)
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add([string]$ReadyContext.source.combined)
    foreach ($path in @($FeaturePaths)) {
        $featureSource = Get-ConfigSourceFingerprint -ExportPath $path
        $parts.Add("$path`0$($featureSource.fingerprint)")
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($parts.ToArray() -join "`n"))))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return "v1|aux-verification-sha256|$hash"
}

function Get-AuxiliaryRequiredFeaturePaths {
    param([Parameter(Mandatory = $true)][object]$Contour)
    if ($Contour.testsIncludePrimary) { Get-VanessaFeaturesPath }
    if ($Contour.testsPath) { $Contour.testsPath }
}

function Get-AuxiliaryContourVerification {
    # Reads recorded evidence only; neither 1C nor the infobase is contacted.
    param([Parameter(Mandatory = $true)][object]$Contour)
    $state = Read-AuxiliaryContourState -Contour $Contour
    if (-not $state) { return [pscustomobject]@{ status = 'not-run'; reason = "Contour '$($Contour.name)' was not loaded in this branch." } }
    $source = Get-AuxiliaryContourFingerprint -Contour $Contour
    $readiness = [string](Get-StateValue -State $state -Name 'readinessStatus' -Default '')
    if ($readiness -in @('failed', 'confirmation-required')) { return [pscustomobject]@{ status = 'failed'; reason = [string](Get-StateValue -State $state -Name 'lastError' -Default $readiness) } }
    if ($readiness -ne 'ready' -or [string](Get-StateValue -State $state -Name 'connectionIdentityHash' -Default '') -cne (Get-AuxiliaryContourConnection -Contour $Contour).identityHash -or
        [string](Get-StateValue -State $state -Name 'sourceFingerprint' -Default '') -cne $source.combined) {
        return [pscustomobject]@{ status = 'stale'; reason = "Contour '$($Contour.name)' does not hold the current source." }
    }
    $paths = @(Get-AuxiliaryRequiredFeaturePaths -Contour $Contour)
    if ($paths.Count -eq 0) { return [pscustomobject]@{ status = 'partial'; reason = "The source loads into contour '$($Contour.name)', which has no automated tests." } }
    $status = [string](Get-StateValue -State $state -Name 'lastVerificationStatus' -Default '')
    $isCurrent = [string](Get-StateValue -State $state -Name 'lastVerificationFingerprint' -Default '') -ceq (Get-AuxiliaryVerificationFingerprint -ReadyContext ([pscustomobject]@{ source = $source }) -FeaturePaths $paths)
    if ($status -in @('passed', 'failed')) {
        if (-not $isCurrent) { return [pscustomobject]@{ status = 'stale'; reason = "Tests of contour '$($Contour.name)' ran on other inputs." } }
        return [pscustomobject]@{ status = $status; reason = $(if ($status -eq 'failed') { [string](Get-StateValue -State $state -Name 'lastVerificationError' -Default '') } else { '' }) }
    }
    if ($status -eq 'diagnostic') { return [pscustomobject]@{ status = 'partial'; reason = "Only part of the test sets of contour '$($Contour.name)' was run." } }
    return [pscustomobject]@{ status = 'not-run'; reason = "Tests of contour '$($Contour.name)' were not run on the current source." }
}

function Update-ActiveVanessaVerificationState {
    param([Parameter(Mandatory = $true)][object]$State, [Parameter(Mandatory = $true)][hashtable]$Updates)
    if (-not $script:ActiveAuxiliaryVanessaContext) {
        Update-DevBranchState -State $State -Updates $Updates
        return
    }
    $copy = @{}
    foreach ($key in $Updates.Keys) { $copy[$key] = $Updates[$key] }
    $copy["lastAuxiliarySuite"] = [string]$script:ActiveAuxiliaryVanessaContext.suite
    $copy["lastAuxiliarySuiteFingerprint"] = [string]$script:ActiveAuxiliaryVanessaContext.verificationFingerprint
    Save-AuxiliaryContourState -Contour $script:ActiveAuxiliaryVanessaContext.contour -Updates $copy | Out-Null
}

function Get-AuxiliaryBundlePlan {
    param($Ready, [string[]]$Selection)
    $selected = @{}
    foreach ($part in ($Selection -split ',')) {
        $key = $part.Trim()
        if (-not $key -or $selected.ContainsKey($key)) {
            throw "ITL_AUXILIARY_SELECTION_INVALID: supply each declared extension once and optionally @cf."
        }
        $selected[$key] = $true
    }
    $config = [pscustomobject]@{ path=$Ready.contour.configurationPath; name=''; fingerprint=$Ready.source.configuration.fingerprint }
    $declared = @{}
    foreach ($component in (@($config) + @($Ready.source.extensions))) {
        $isExtension = $component -ne $config
        $key = if ($isExtension) { Assert-ExtensionInitName -Name $component.name } else { '@cf' }
        if ($declared.ContainsKey($key)) {
            throw "ITL_AUXILIARY_EXTENSION_AMBIGUOUS: fix duplicate '$key' in contour '$($Ready.contour.name)' and update the contour."
        }
        $declared[$key] = $true
        if ($isExtension -and -not $selected.ContainsKey($key)) { continue }
        $directory = Assert-ExportPathInsideProject -ExportPath $component.path
        $xml = [xml]::new()
        $xml.XmlResolver = $null
        $xml.Load((Join-Path $directory 'Configuration.xml'))
        $properties = $xml.SelectSingleNode("/*[local-name()='MetaDataObject']/*[local-name()='Configuration']/*[local-name()='Properties']")
        $nameNode = if ($properties) { $properties.SelectSingleNode("*[local-name()='Name']") }
        $name = if ($nameNode) { $nameNode.InnerText }
        if (-not $name -or ($isExtension -and $name -ine $key)) {
            throw "ITL_AUXILIARY_COMPONENT_MISMATCH: check '$key' against '$($component.path)/Configuration.xml' and update the contour."
        }
        $version = $properties.SelectSingleNode("*[local-name()='Version']")
        $file = if (-not $selected.ContainsKey($key)) { '' } elseif ($isExtension) { "extension-$key.cfe" } else { 'configuration.cf' }
        [pscustomobject][ordered]@{
            kind = if ($isExtension) { 'cfe' } else { 'cf' }
            name = $name; version = if ($version) { $version.InnerText } else { '' }
            sourcePath = $component.path; sourceFingerprint = $component.fingerprint
            file = $file; sha256 = ''
        }
        $selected.Remove($key)
    }
    if ($selected.Count) {
        throw "ITL_AUXILIARY_SELECTION_UNKNOWN: '$($selected.Keys -join ',')' in '$($Ready.contour.name)'. Use declared extension names and optional @cf."
    }
}

function Add-AuxiliaryBundleEntry {
    param($Zip, $Part, $Connection, [string]$Path)
    $dump = "$Path.$($Part.kind)"
    $arguments = @('/DumpCfg', $dump)
    if ($Part.kind -eq 'cfe') { $arguments += @('-Extension', $Part.name) }
    try {
        Invoke-Designer -InfoBasePath $Connection.path -InfoBaseKind $Connection.kind -User $Connection.user -Password $Connection.password -DesignerArgs $arguments | Out-Null
        if (-not [IO.File]::Exists($dump) -or ([IO.FileInfo]$dump).Length -eq 0) {
            throw "ITL_AUXILIARY_DUMP_MISSING: '$($Part.file)'. Check the Designer log before repeating export."
        }
        $inputFile = [IO.File]::OpenRead($dump)
        try {
            $Part.sha256 = (Get-FileHash -InputStream $inputFile -Algorithm SHA256).Hash.ToLowerInvariant()
            $inputFile.Position = 0
            $outputFile = $Zip.CreateEntry($Part.file, [IO.Compression.CompressionLevel]::NoCompression).Open()
            try { $inputFile.CopyTo($outputFile) } finally { $outputFile.Dispose() }
        } finally { $inputFile.Dispose() }
    } finally { [IO.File]::Delete($dump) }
}

function Write-AuxiliaryBundle {
    param($Ready, [object[]]$Components, [string]$Path, [string[]]$FeaturePaths, [string]$VerificationFingerprint)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $archive = "$Path.partial"
    $connection = $Ready.connection
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create, [Text.Encoding]::UTF8)
    try {
        try {
            foreach ($part in $Components) {
                if (-not $part.file) { continue }
                Add-AuxiliaryBundleEntry -Zip $zip -Part $part -Connection $connection -Path $Path
            }
        } finally { $zip.Dispose() }
        $current = Assert-AuxiliaryContourReady -Contour $Ready.contour -Operation 'bundle export'
        if ($current.source.combined -cne $Ready.source.combined -or $current.connection.identityHash -cne $connection.identityHash -or
            ($FeaturePaths.Count -and (Get-AuxiliaryVerificationFingerprint -ReadyContext $current -FeaturePaths $FeaturePaths) -cne $VerificationFingerprint)) {
            throw 'ITL_AUXILIARY_BUNDLE_CHANGED: update and check the same contour before exporting again.'
        }
        [IO.File]::Move($archive, $Path)
    } finally { [IO.File]::Delete($archive) }
}

function Export-AuxiliaryContourResult {
    $contour = Get-AuxiliaryContour
    $bundle = $AuxiliaryExtension.Count -gt 0
    $extensionsOnly = Test-AuxiliaryExtensionsOnly $contour
    if ($extensionsOnly -and -not $bundle) {
        throw "ITL_AUXILIARY_EXTENSIONS_ONLY_SELECTION: repeat export-auxiliary-contour-result with -AuxiliaryExtension and declared names only."
    }
    if ($bundle -and $contour.baseMode -eq 'attached-readonly') {
        throw 'ITL_AUXILIARY_BUNDLE_REQUIRES_LOAD: use a managed-file or attached-disposable contour with the selected sources.'
    }
    if ($contour.baseMode -eq "attached-readonly") {
        $connection = Get-AuxiliaryContourConnection -Contour $contour
        Assert-InfoBaseAvailable -Kind $connection.kind -Path $connection.path -SettingName "auxiliary contour '$($contour.name)'"
        $ready = [pscustomobject]@{ contour = $contour; connection = $connection; state = Read-AuxiliaryContourState -Contour $contour; source = Get-AuxiliaryContourFingerprint -Contour $contour }
    } else {
        $ready = Assert-AuxiliaryContourReady -Contour $contour -Operation "CF export"
    }
    $verificationStatus = [string](Get-StateValue -State $ready.state -Name "lastVerificationStatus" -Default "")
    $verificationFingerprint = [string](Get-StateValue -State $ready.state -Name "lastVerificationFingerprint" -Default "")
    $requiredFeaturePaths = @(Get-AuxiliaryRequiredFeaturePaths -Contour $contour)
    $currentVerificationFingerprint = if ($requiredFeaturePaths.Count -gt 0) { Get-AuxiliaryVerificationFingerprint -ReadyContext $ready -FeaturePaths $requiredFeaturePaths } else { "" }
    $verified = $verificationStatus -eq 'passed' -and [bool]$currentVerificationFingerprint -and $verificationFingerprint -ceq $currentVerificationFingerprint
    if (-not $verified -and -not $AllowUnverifiedResult) {
        throw "ITL_AUXILIARY_RESULT_UNVERIFIED: contour='$($contour.name)' requiredAction=check-auxiliary-contour or pass -AllowUnverifiedResult."
    }
    if ($bundle) {
        $parts = @(Get-AuxiliaryBundlePlan -Ready $ready -Selection $AuxiliaryExtension)
        if ($extensionsOnly) {
            if ($parts[0].file) {
                throw "ITL_AUXILIARY_EXTENSIONS_ONLY_SELECTION: remove @cf and repeat export-auxiliary-contour-result."
            }
            Assert-AuxiliaryExtensionBaseline -Contour $contour -Connection $ready.connection
        }
        if (-not $verified -and $verificationStatus -eq 'passed') { $verificationStatus = 'stale' }
    }
    $preparation = [ordered]@{purpose='development';status='not-required-development';components=@()}
    if ((Get-PlatformCheckProfile) -eq 'production') {
        $prepared = Assert-AuxiliaryContourReady -Contour $contour -Operation 'production preparation'
        if ($prepared.source.combined -cne $ready.source.combined -or $prepared.connection.identityHash -cne $ready.connection.identityHash) {
            throw 'PRODUCTION_PLATFORM_SOURCE_CHANGED: repeat preparation for the current contour.'
        }
        $components = @([pscustomobject]@{path=$contour.configurationPath;fingerprint=$ready.source.configuration.fingerprint;name=''}) + @($ready.source.extensions)
        $proofs = @(foreach ($component in $components) {
            $proof = Confirm-ProductionPlatformCheck -ExportPath $component.path -SourceFingerprint $component.fingerprint `
                -InfoBaseKind $ready.connection.kind -InfoBasePath $ready.connection.path -ExtensionName $component.name `
                -LoadedBaseIdentity ($ready.source.combined + '|' + $ready.connection.identityHash) -User $ready.connection.user -Password $ready.connection.password
            $proof | Select-Object purpose,status,receiptPath,receiptSha256
        })
        $preparation = [ordered]@{purpose='production';status='passed';components=$proofs}
    }
    $artifactDir = Resolve-ProjectPath ((Get-ConfigValue -Path "artifactsPath" -Default "build/result") + "/auxiliary/$($contour.name)")
    New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null
    $kind = 'auxiliary-cf'
    if ($bundle) {
        $kind = 'auxiliary-bundle'
        $resultPath = Join-Path $artifactDir ("$($contour.name)-" + [guid]::NewGuid().ToString('N') + '.zip')
        Write-AuxiliaryBundle -Ready $ready -Components $parts -Path $resultPath -FeaturePaths $requiredFeaturePaths -VerificationFingerprint $currentVerificationFingerprint
    } else {
        $resultPath = Join-Path $artifactDir ("$($contour.name)-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".cf")
        Invoke-Designer -InfoBasePath $ready.connection.path -InfoBaseKind $ready.connection.kind -User $ready.connection.user -Password $ready.connection.password -DesignerArgs @("/DumpCfg", $resultPath) | Out-Null
    }
    if (-not $bundle -and $preparation.purpose -eq 'production' -and (Get-AuxiliaryContourFingerprint -Contour $contour).combined -cne $ready.source.combined) {
        throw 'PRODUCTION_PLATFORM_SOURCE_CHANGED: auxiliary preparation stopped; repeat for the current candidate.'
    }
    $manifestPath = $resultPath + ".manifest.json"
    $manifest = [ordered]@{ schemaVersion = 1; kind = $kind; contour = $contour.name; resultPath = $resultPath; sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $resultPath).Hash.ToLowerInvariant(); sourceFingerprint = $ready.source.combined; connectionIdentityHash = $ready.connection.identityHash; verificationStatus = $verificationStatus; verificationFingerprint = $verificationFingerprint; currentVerificationFingerprint = $currentVerificationFingerprint; unverifiedOverride = [bool]$AllowUnverifiedResult; commit = Get-CurrentCommit; createdAt = (Get-Date).ToString("o") }
    if ($bundle) {
        $manifest.components = $parts
        $manifest.verificationFresh = $verified
    }
    $manifest.platformPreparation = $preparation
    Write-Utf8TextAtomic -Path $manifestPath -Value (($manifest | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    Save-AuxiliaryContourState -Contour $contour -Updates @{ lastResultPath = $resultPath; lastResultManifestPath = $manifestPath; lastResultAt = (Get-Date).ToString("o"); lastLogPath = $script:LastLogPath } | Out-Null
    Set-RunResultArtifacts -ResultPath $resultPath -ResultManifestPath $manifestPath
    if ($bundle -and -not $verified) { Write-Warning "ITL_AUXILIARY_RESULT_UNVERIFIED: '$($contour.name)' requires check-auxiliary-contour." }
    $label = if ($bundle) { 'bundle' } else { 'CF' }
    Write-Host "Auxiliary $label saved: $resultPath"
    Write-Host "Auxiliary $label manifest: $manifestPath"
    Write-Host "Result purpose: $($preparation.purpose); CheckConfig: $($preparation.status)"
}

function Write-AuxiliaryContourArchiveMarker {
    param([string]$Path, [string]$Name)
    $manifest = [ordered]@{
        schemaVersion = 1; kind = 'auxiliary-reset'; status = 'ready'
        branchKey = (Get-AuxiliaryContourBranchKey); contour = $Name; archivedAt = (Get-Date).ToString('o')
    }
    Write-Utf8TextAtomic -Path (Join-Path $Path 'itl-archive.json') -Value (($manifest | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
}

function Reset-AuxiliaryContour {
    $contour = Get-AuxiliaryContour
    if ($contour.baseMode -ne "managed-file") { throw "ITL_AUXILIARY_RESET_MANAGED_ONLY: contour='$($contour.name)'." }
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    Stop-AuxiliaryContourRuntimeBeforeMutation -Contour $contour -Connection $connection -Reason "auxiliary contour reset"
    $expectedRoot = Resolve-ProjectPath (".agent-1c/infobases/auxiliary/" + (Get-AuxiliaryContourBranchKey))
    $resolved = Resolve-Agent1cFullPath -Path $connection.path
    $prefix = $expectedRoot.TrimEnd('\') + '\'
    if (-not $resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw "ITL_AUXILIARY_RESET_SCOPE_INVALID: '$resolved'." }
    $archivePath = ""
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        $archiveRoot = Resolve-ProjectPath (".agent-1c/auxiliary-archives/" + (Get-AuxiliaryContourBranchKey))
        New-Item -ItemType Directory -Force -Path $archiveRoot | Out-Null
        $archivePath = Join-Path $archiveRoot ("$($contour.name)-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff"))
        Move-Item -LiteralPath $resolved -Destination $archivePath
        try { Write-AuxiliaryContourArchiveMarker -Path $archivePath -Name $contour.name }
        catch { Write-Warning "Auxiliary archive retention marker unavailable; archive will be retained: $archivePath. $($_.Exception.Message)" }
    }
    $statePath = Get-AuxiliaryContourStatePath -Contour $contour
    if (Test-Path -LiteralPath $statePath -PathType Leaf) { Remove-Item -LiteralPath $statePath -Force }
    Write-Host "Managed auxiliary contour reset: $($contour.name). Archived infobase: $(if ($archivePath) { $archivePath } else { '<base was absent>' }). Run update-auxiliary-contour to recreate it."
}

function Show-AuxiliaryContoursStatus {
    $definitions = @(Get-AuxiliaryContourDefinitions)
    if ($definitions.Count -eq 0) { Write-Host "Auxiliary contours: not configured."; return }
    Write-Host "Auxiliary contours: $($definitions.Count)"
    foreach ($contour in $definitions) {
        $state = Read-AuxiliaryContourState -Contour $contour
        $status = [string](Get-StateValue -State $state -Name "readinessStatus" -Default "not-updated")
        if ($status -eq "ready" -and $contour.baseMode -ne "attached-readonly" -and
            -not (Test-DevBranchEnterpriseNormalizationProved -State $state)) {
            $status = "unverified"
        }
        $verification = [string](Get-StateValue -State $state -Name "lastVerificationStatus" -Default "not-run")
        $connectionText = "unresolved"
        try { $connection = Get-AuxiliaryContourConnection -Contour $contour; $connectionText = "$($connection.kind):$($connection.path)" }
        catch { $connectionText = "WARN: $($_.Exception.Message)" }
        Write-Host "  $($contour.name): base=$($contour.baseMode) source=$($contour.sourceMode) ready=$status tests=$verification mcp(roctup=$($contour.mcpRoctup),vanessa=$($contour.mcpVanessaUi))"
        Write-Host "    connection=$connectionText source=$($contour.configurationPath)"
    }
}

function Ensure-AuxiliaryContourVanessaExtension {
    param([Parameter(Mandatory = $true)][object]$ReadyContext)
    $contour = $ReadyContext.contour
    $connection = $ReadyContext.connection
    Assert-AuxiliaryContourMutationAllowed -Contour $contour -Operation "Vanessa tooling preparation"

    $runtimeState = [pscustomobject][ordered]@{
        safeDevBranchName = "aux-$($contour.name)"
        worktreePath = $script:ProjectRoot
        stateProjectRoot = $script:ProjectRoot
        infoBaseKind = $connection.kind
        devBranchInfoBasePath = $connection.path
    }
    $artifact = @(Install-VanessaMcpArtifacts | Where-Object { [string]$_.key -ceq "vaExtension" })[0]
    if ($null -eq $artifact) { throw "ITL_AUXILIARY_VA_EXTENSION_ARTIFACT_MISSING: contour='$($contour.name)'." }

    $state = Read-AuxiliaryContourState -Contour $contour
    $proof = Get-StateValue -State $state -Name "vanessaExtensionProof" -Default $null
    $runtime = @(Get-ToolingRuntimeExtensions -State $runtimeState -Names @("VAExtension") -User $connection.user -Password $connection.password)[0]
    if ($proof -and
        [int](Get-StateValue -State $proof -Name "schemaVersion" -Default 0) -eq 1 -and
        [string](Get-StateValue -State $proof -Name "connectionIdentityHash" -Default "") -ceq [string]$connection.identityHash -and
        [string](Get-StateValue -State $proof -Name "artifactSha256" -Default "") -ceq [string]$artifact.sha256 -and
        (Test-ToolingRuntimeExtensionReady -Runtime $runtime -Name "VAExtension" -ExpectedHash ([string](Get-StateValue -State $proof -Name "runtimeHash" -Default "")) -RequireUnsafeMode)) {
        return
    }

    Stop-AuxiliaryContourRuntimeBeforeMutation -Contour $contour -Connection $connection -Reason "auxiliary Vanessa extension installation"
    Install-VanessaMcpExtensionCfe `
        -State $runtimeState `
        -CfePath $artifact.path `
        -ExtensionName "VAExtension" `
        -InfoBaseKind $connection.kind `
        -InfoBasePath $connection.path `
        -User $connection.user `
        -Password $connection.password | Out-Null
    $safeModeProof = Set-VanessaMcpExtensionUnsafeMode `
        -State $runtimeState `
        -InfoBaseKind $connection.kind `
        -InfoBasePath $connection.path `
        -ExtensionName "VAExtension" `
        -Artifact $artifact `
        -User $connection.user `
        -Password $connection.password `
        -Scope "aux-$($contour.name)"
    $runtime = @(Get-ToolingRuntimeExtensions -State $runtimeState -Names @("VAExtension") -User $connection.user -Password $connection.password)[0]
    Assert-ToolingRuntimeExtensionReady -Runtime $runtime -Name "VAExtension" -RequireUnsafeMode
    Save-AuxiliaryContourState -Contour $contour -Updates @{
        vanessaExtensionProof = [pscustomobject][ordered]@{
            schemaVersion = 1
            connectionIdentityHash = [string]$connection.identityHash
            artifactSha256 = [string]$artifact.sha256
            runtimeHash = [string]$runtime.contentHash
            safeMode = $safeModeProof
            verifiedAt = (Get-Date).ToString("o")
        }
    } | Out-Null
}

function Invoke-AuxiliaryContourVanessaTests {
    param([Parameter(Mandatory = $true)][object]$ReadyContext, [string]$TestSet = "")
    $normalizedSet = if ([string]::IsNullOrWhiteSpace($TestSet)) { "all" } else { $TestSet.Trim().ToLowerInvariant() }
    $suites = [System.Collections.Generic.List[object]]::new()
    $primaryPath = Get-VanessaFeaturesPath
    if ($ReadyContext.contour.testsIncludePrimary -and $normalizedSet -in @("primary", "all")) {
        $suites.Add([pscustomobject]@{ name = "primary"; path = $primaryPath })
    }
    if ($ReadyContext.contour.testsPath -and $normalizedSet -in @("contour", "all")) {
        $suites.Add([pscustomobject]@{ name = "contour"; path = $ReadyContext.contour.testsPath })
    }
    if ($suites.Count -eq 0) {
        throw "ITL_AUXILIARY_TEST_SET_EMPTY: contour='$($ReadyContext.contour.name)' set='$normalizedSet'."
    }
    Ensure-AuxiliaryContourVanessaExtension -ReadyContext $ReadyContext
    $requiredSuites = @()
    if ($ReadyContext.contour.testsIncludePrimary) { $requiredSuites += "primary" }
    if ($ReadyContext.contour.testsPath) { $requiredSuites += "contour" }
    $selectedSuiteNames = @($suites.ToArray() | ForEach-Object { [string]$_.name })
    $canonical = (($requiredSuites.Count -eq $selectedSuiteNames.Count) -and @($requiredSuites | Where-Object { $selectedSuiteNames -notcontains $_ }).Count -eq 0)
    $featurePaths = @($suites.ToArray() | ForEach-Object { [string]$_.path })
    $verificationFingerprint = Get-AuxiliaryVerificationFingerprint -ReadyContext $ReadyContext -FeaturePaths $featurePaths
    $previousContext = $script:ActiveAuxiliaryVanessaContext
    $previousSkipEventLog = $script:ItlSkipEventLogForVerification
    try {
        $script:ItlSkipEventLogForVerification = $true
        foreach ($suite in $suites.ToArray()) {
            $reportsPath = (Get-ConfigValue -Path "testResultsPath" -Default "build/test-results/vanessa") + "/auxiliary/$($ReadyContext.contour.name)/$($suite.name)"
            $script:ActiveAuxiliaryVanessaContext = [pscustomobject]@{
                contour = $ReadyContext.contour
                suite = $suite.name
                featuresPath = $suite.path
                reportsPath = $reportsPath
                verificationFingerprint = $verificationFingerprint
            }
            Run-DevBranchTests
        }
    } catch {
        Save-AuxiliaryContourState -Contour $ReadyContext.contour -Updates @{ lastVerificationStatus = "failed"; lastVerificationFingerprint = $verificationFingerprint; lastVerificationError = $_.Exception.Message; lastVerificationAt = (Get-Date).ToString("o") } | Out-Null
        throw
    } finally {
        $script:ActiveAuxiliaryVanessaContext = $previousContext
        $script:ItlSkipEventLogForVerification = $previousSkipEventLog
    }
    $proofStatus = if ($canonical) { "passed" } else { "diagnostic" }
    Save-AuxiliaryContourState -Contour $ReadyContext.contour -Updates @{ lastVerificationStatus = $proofStatus; lastVerificationFingerprint = $(if ($canonical) { $verificationFingerprint } else { "" }); lastVerificationCompositeFingerprint = $verificationFingerprint; lastVerificationSuites = $selectedSuiteNames; lastVerificationRequiredSuites = $requiredSuites; lastVerificationAt = (Get-Date).ToString("o"); lastVerificationError = "" } | Out-Null
    Write-Host "Auxiliary Vanessa verification finished: contour=$($ReadyContext.contour.name) suites=$($selectedSuiteNames -join ',') proof=$proofStatus."
}
