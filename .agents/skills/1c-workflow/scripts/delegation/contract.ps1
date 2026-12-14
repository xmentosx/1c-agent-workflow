# Read-only contracts shared by the installed decision and the source qualification.
function Get-ItlDelegationDigest {
    param([string[]]$Parts)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Parts -join [char]0))
        return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Test-ItlDelegationRoute {
    param($Client,$Route)
    $routes = @{codex='omega-pool'; 'claude-code'='claude-subscription'; kilocode='kilo-confirmed'}
    return $Client -is [string] -and $Route -is [string] -and $Client -cin $routes.Keys -and $routes[$Client] -ceq $Route
}

function Test-ItlDelegationLabel {
    param($Value)
    return $Value -is [string] -and $Value -cmatch '^[a-zA-Z0-9][a-zA-Z0-9_./:+-]{0,119}\z' -and
        $Value -notin 'unknown','unset','inherit','unverified'
}

function Get-ItlDelegationProfileId {
    param($Profile)
    if (-not (Test-ItlDelegationRoute $Profile.client $Profile.route) -or
        $Profile.work -cnotin @('search','bsl','metadata','form') -or
        $Profile.launch -cnotin @('call','role') -or $Profile.role -cnotmatch '^1c-[a-z0-9-]+$' -or
        ($Profile.work -ceq 'search') -ne ($Profile.role -ceq '1c-explorer') -or
        $Profile.role -match '(reviewer|cold-reader|planner)$') { throw 'unsupported-profile' }
    $parts = foreach ($key in 'client','version','route','boundary','leader','leaderEffort','worker','workerEffort','access','launch','work','role') {
        $value = $Profile.$key
        if (-not (Test-ItlDelegationLabel $value)) { throw 'unknown-profile' }
        $value
    }
    # Keep historical profiles readable, but never let their IDs attest a clean start.
    $hasHistory = if ($Profile -is [Collections.IDictionary]) { $Profile.Contains('history') }
        else { $null -ne $Profile.PSObject.Properties['history'] }
    if ($hasHistory) {
        if ($Profile.history -isnot [string] -or $Profile.history -cne 'fresh') { throw 'unknown-profile' }
        $parts += 'history=fresh'
    }
    return Get-ItlDelegationDigest $parts
}

function Get-ItlDelegationRole {
    param($Manifest, [string]$Client, [string]$Role)
    $adapter = Get-ItlClientAdapter -Client $Client
    if (-not $adapter.nativeAgents -or $Role -cnotmatch '^1c-([a-z0-9-]+)$') { throw 'role-unavailable' }
    $stem = $Matches[1]
    $extension = if ($Client -eq 'codex') { 'toml' } else { 'md' }
    $target = "$($adapter.agentsPath)/$stem.$extension"
    if (-not $Manifest.files.PSObject.Properties[$target]) { throw 'role-unavailable' }
    $entry = $Manifest.files.$target
    $path = Join-Path $script:ProjectRoot $target
    if ($entry.source -cne "content/agents/$stem.md" -or $Client -cnotin $entry.owners -or
        -not (Test-AiRulesFileMatchesInstalledHash -Path $path -InstalledHash $entry.installedHash)) { throw 'role-drift' }
    $text = Read-Utf8Text $path
    $header = if ($extension -eq 'toml') { ($text -split '(?m)^developer_instructions\s*=',2)[0] }
        else { ($text -split '(?m)^---\s*$',3)[1] }
    $name = [regex]::Match($header, '(?m)^name\s*[:=]\s*"?([a-z0-9-]+)"?\s*$').Groups[1].Value
    if ($name -cne $Role) { throw 'role-drift' }
    $model = [regex]::Match($header, '(?m)^model\s*[:=]\s*"?([^"\s]+)"?\s*$').Groups[1].Value
    if (-not $model -and $header -match '(?m)^model\s*[:=]') { throw 'invalid-model-setting' }
    return [pscustomobject]@{name=$name; hash=$entry.installedHash; model=$model; source=$entry.source}
}

function Get-ItlDelegationInputs {
    param($Manifest, [string]$Client)
    # Shared AGENTS.md uses the active adapter's copy by name, even when a
    # multi-client install renders its examples with another vendor's prefix.
    $adapter = Get-ItlClientAdapter -Client $Client
    $roots = @('AGENTS.md','LLM-RULES.md','USER-RULES.md')
    if ($Client -eq 'claude-code') { $roots += 'CLAUDE.md' }
    $parts = foreach ($property in @($Manifest.files.PSObject.Properties | Sort-Object Name)) {
        $name = $property.Name
        $item = $property.Value
        if ($name -notin $roots) {
            if ($item.source -notmatch '^content/(rules|skills)/') { continue }
            $owners = @(Get-ConfigValueFromObject $item 'owners' @())
            if ($owners.Count -and $Client -notin $owners) { continue }
        } elseif (Test-AiRulesPlacedOnceProjectTemplate -Path $name -ManifestEntry $item) {
            # Hash actual project overrides below. The installer hash covers only
            # the original template before Update-UserRules and user edits.
            continue
        }
        if ($name -match '(^|/)\.\.(/|$)|[:\\]|^/' -or
            -not (Test-AiRulesFileMatchesInstalledHash -Path (Join-Path $script:ProjectRoot $name) -InstalledHash $item.installedHash)) {
            throw 'instruction-drift'
        }
        "$name=$($item.installedHash)"
    }
    foreach ($required in 'AGENTS.md=',"$($adapter.rulesPath)/subagents.md=","$($adapter.rulesPath)/subagent-core.md=") {
        if (-not ($parts | Where-Object { $_.StartsWith($required) })) { throw 'incomplete-rules' }
    }
    foreach ($root in $roots) {
        $file = Join-Path $script:ProjectRoot $root
        if (Test-Path -LiteralPath $file -PathType Leaf) { $parts += "$root=$((Get-FileHash -LiteralPath $file).Hash)" }
    }
    foreach ($file in 'contract.ps1','../adaptive-delegation.ps1','../../references/adaptive-delegation.md') {
        $parts += (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file)).Hash
    }
    return Get-ItlDelegationDigest $parts
}

function Test-ItlDelegationThreshold {
    param($Summary)
    return ($Summary.pairs -is [int] -or $Summary.pairs -is [long]) -and $Summary.pairs -ge 2 -and
        $Summary.accepted -eq $Summary.pairs -and $Summary.equivalent -is [bool] -and $Summary.equivalent -and
        $Summary.reliable -is [bool] -and $Summary.reliable -and $Summary.baseLower -gt 0 -and
        $null -ne $Summary.upper -and $Summary.upper -ge 0 -and
        ([decimal]$Summary.upper * 5 -le [decimal]$Summary.baseLower * 4) -and
        $Summary.median -gt 0 -and $Summary.median -le $Summary.baseMedian
}
