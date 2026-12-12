[CmdletBinding(DefaultParameterSetName='Decide')]
param(
    [Parameter(Mandatory, ParameterSetName='Decide')]$Context,
    [Parameter(Mandatory, ParameterSetName='Observe')]$Decision,
    [Parameter(Mandatory, ParameterSetName='Observe')]$Observation
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-DelegationFact {
    param($Record, $Key, $Default = $null)
    if ($Record -is [Collections.IDictionary] -and $Record.Contains($Key)) { return $Record[$Key] }
    if ($Record -is [pscustomobject] -and $Record.PSObject.Properties[$Key]) { return $Record.$Key }
    return $Default
}

function Test-DelegationFact {
    param($Record, $Key)
    $value = Get-DelegationFact $Record $Key
    return $value -is [bool] -and $value
}

if ($PSCmdlet.ParameterSetName -eq 'Observe') {
    # Never echo client payloads, exception messages or arbitrary identifiers.
    $attempt = Test-DelegationFact $Observation attempted
    $launch = Test-DelegationFact $Observation launched
    $actual = Get-DelegationFact $Observation model
    $expected = Get-DelegationFact $Decision model
    $known = $launch -and $actual -is [string] -and $actual -and $actual -ne 'unknown'
    $confirmed = $known -and $expected -and (Get-DelegationFact $Decision action) -ceq 'delegate' -and
        (Get-DelegationFact $Decision boundary) -and (Get-DelegationFact $Decision effort) -and $actual -ceq $expected -and
        (Get-DelegationFact $Observation effort) -ceq (Get-DelegationFact $Decision effort) -and
        (Get-DelegationFact $Observation role) -ceq (Get-DelegationFact $Decision role) -and
        (Get-DelegationFact $Observation boundary) -ceq (Get-DelegationFact $Decision boundary) -and
        (Get-DelegationFact $Observation client) -ceq (Get-DelegationFact $Decision client)
    $state = if ($launch) { 'launched' } elseif ($attempt) { 'attempted' }
        elseif ((Get-DelegationFact $Observation attempted) -is [bool]) { 'not-attempted' } else { 'unknown' }
    $result = Get-DelegationFact $Observation result
    $meter = Get-DelegationFact $Observation meter
    [pscustomobject]@{
        state=$state
        model=$(if ($confirmed) { 'confirmed' } elseif ($known -and $expected) { 'mismatch' } elseif ($known) { 'observed' } else { 'unknown' })
        measurement=$(if ($meter -is [string] -and $meter -cin 'isolated','attributed','contaminated') { $meter } else { 'unknown' })
        result=$(if ($result -is [string] -and $result -cin 'returned','interrupted','failed') { $result } else { 'unknown' })
        continuation=$(if ($result -eq 'interrupted') { 'reconcile' } elseif ($confirmed -and $result -eq 'returned') { 'verify' } else { 'parent' })
        suppressAutomatic=(-not $confirmed -or $result -ne 'returned')
    }
    return
}

function New-DirectDecision {
    param($Reason)
    [pscustomobject]@{action='direct'; reason=$Reason}
}

function Resolve-Delegation {
    if (Test-DelegationFact $Context interrupted) {
        return [pscustomobject]@{action='reconcile'; reason='inspect-operations-and-diff'}
    }
    if ((Get-DelegationFact $Context path) -cne 'full-cycle' -or
        (Get-DelegationFact $Context work) -cnotin 'search','bsl','metadata','form') { return New-DirectDecision 'not-applicable' }
    if ((Get-DelegationFact $Context choice) -eq 'direct') { return New-DirectDecision 'user-direct' }
    if (-not (Test-DelegationFact $Context hostAllowed)) { return New-DirectDecision 'host-unavailable' }
    if (-not (Test-DelegationFact $Context eligible) -or $Context.risk -cne 'bounded') { return New-DirectDecision 'not-eligible' }
    if ($Context.work -ne 'search' -and -not (Test-DelegationFact $Context soleWriter)) {
        return [pscustomobject]@{action='reconcile'; reason='scope-conflict'}
    }
    if (-not (Get-DelegationFact $Context client)) { return New-DirectDecision 'ITL_CLIENT_AMBIGUOUS' }
    if (-not (Test-DelegationFact $Context routeConfirmed) -or
        -not (Test-ItlDelegationRoute $Context.client $Context.route)) { return New-DirectDecision 'unknown-payment' }
    if (-not (Test-DelegationFact $Context available)) { return New-DirectDecision 'unavailable' }

    $environment = Get-InitAgentExecutionEnvironment
    $markers = @(foreach ($key in $environment.Keys) {
        Resolve-InitAgentTargetFromExecutionContext -Environment @{$key=$environment[$key]}
    }) | Where-Object { $_ -in 'codex','claude-code','kilocode' } | Select-Object -Unique
    if ($markers -and (@($markers).Count -ne 1 -or $markers -ne $Context.client)) {
        return New-DirectDecision 'ITL_CLIENT_AMBIGUOUS'
    }
    $client = Get-ItlActiveClient -Client $Context.client
    if ($client -cnotin 'codex','claude-code','kilocode') { return New-DirectDecision 'unsupported-client' }
    $manifest = Get-AiRules1cProjectManifest
    $mode = 'standard'
    $envPath = Join-Path $script:ProjectRoot '.dev.env'
    if (Test-Path -LiteralPath $envPath) {
        $key = @{key='ORCHESTRATION'; preserveValueWhitespace=$true}
        $settings = @(Get-DotEnvPolicyAssignmentMatches -Text (Read-Utf8Text $envPath) -Descriptor $key)
        if ($settings.Count -gt 1) { return New-DirectDecision 'ambiguous-mode' }
        if ($settings.Count) { $mode = Get-DotEnvPolicyAssignmentValue $key $settings[0] }
    }
    if ($mode -notin '','standard','economy') { return New-DirectDecision 'unknown-mode' }
    $role = Get-ItlDelegationRole $manifest $client $Context.role
    if (($Context.work -eq 'search') -ne ($role.name -ceq '1c-explorer') -or $role.name -match '(reviewer|cold-reader)$') {
        return New-DirectDecision 'special-role'
    }
    $map = Get-ConfigValue 'aiRules.modelTiersByClient'
    if ($null -eq $map) { return New-DirectDecision 'legacy-choice' }
    $tiers = Get-ConfigValueFromObject $map $client
    $installed = Get-ConfigValueFromObject $manifest "modelTiersByClient.$client"
    if (-not $installed) { return New-DirectDecision 'unconfirmed-map' }
    foreach ($tier in 'coding','light','analysis','analysisExplicit') {
        $configured = Get-ConfigValueFromObject $tiers $tier ''
        $rendered = Get-ConfigValueFromObject $installed $tier ''
        if ($tier -ne 'analysisExplicit' -and (@($configured,$rendered) | Where-Object {
            $_ -isnot [string] -or $_ -match '[#=\s]'
        })) { return New-DirectDecision 'invalid-model-setting' }
        if ([string]$configured -cne [string]$rendered) {
            return New-DirectDecision 'map-drift'
        }
    }
    if ($role.model -match '[#=\s]') { return New-DirectDecision 'invalid-model-setting' }
    if ($Context.choice -eq 'native' -or $mode -eq 'economy' -or $role.model -or
        (Get-ConfigValueFromObject $tiers 'coding') -or (Get-ConfigValueFromObject $tiers 'analysis') -or
        (Get-ConfigValueFromObject $tiers 'light')) {
        return [pscustomobject]@{action='native'; reason='existing-choice'; client=$client; role=$role.name}
    }
    if ($Context.choice -cne 'auto' -or (Test-DelegationFact $Context suppressAutomatic)) {
        return New-DirectDecision 'automatic-disabled'
    }
    $policy = Read-Utf8Text (Join-Path $PSScriptRoot 'delegation/approved.json') | ConvertFrom-Json
    if ($policy.schema -ne 1 -or -not $policy.entries.Count) { return New-DirectDecision 'no-evidence' }
    $pin = Get-DependencyLockEntry aiRules1c
    if ($manifest.version -cne $pin.ref -or $pin.commit -cnotmatch '^[a-f0-9]{40}$') { return New-DirectDecision 'rules-version' }
    $inputs = $null
    foreach ($entry in $policy.entries) {
        $p = $entry.profile
        if ($entry.summary.reason -cne 'candidate' -or $entry.profileId -cne (Get-ItlDelegationProfileId $p) -or
            $entry.commit -cne $pin.commit -or $entry.evidence -cnotmatch '^[a-f0-9]{64}$' -or
            $entry.role.hash -cne $role.hash -or $entry.role.name -cne $role.name -or
            $entry.role.tier -cnotin 'coding','light' -or $entry.summary.variant -cnotin 'B','D-B' -or
            -not (Test-ItlDelegationThreshold $entry.summary)) { continue }
        $candidate = @{}
        foreach ($key in 'client','version','route','boundary','leader','leaderEffort','access','work','role') {
            $candidate[$key] = $Context.$key
        }
        foreach ($key in 'worker','workerEffort','launch') { $candidate[$key] = $p.$key }
        if ((Get-ItlDelegationProfileId $candidate) -cne (Get-ItlDelegationProfileId $p)) { continue }
        if ($p.launch -eq 'call' -and -not (Test-DelegationFact $Context perCall)) { continue }
        if ($p.launch -eq 'role' -and ($p.worker -cne $p.leader -or $p.workerEffort -cne $p.leaderEffort)) { continue }
        if ("$($p.worker)@$($p.workerEffort)" -cnotin $Context.offers) { continue }
        $required = @('Read','MCP') + @($Context.required)
        if ($Context.work -ne 'search') { $required += 'Edit' }
        if ($Context.work -eq 'form') { $required += 'Write' }
        if ($required | Where-Object { $_ -cnotin $entry.role.tools -or $_ -cnotin $Context.granted }) { continue }
        if ($Context.granted | Where-Object { $_ -cnotin $entry.role.tools }) { continue }
        if (-not $inputs) { $inputs = Get-ItlDelegationInputs $manifest $client }
        if ($inputs -cne $entry.inputs) { continue }
        return [pscustomobject]@{
            action='delegate'; reason='qualified'; client=$client; role=$role.name
            launch=$p.launch; model=$p.worker; effort=$p.workerEffort; boundary=$p.boundary
            evidence=$entry.evidence
        }
    }
    return New-DirectDecision 'outside-evidence'
}

try {
    $AgentTarget = ''
    $script:ProjectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../..'))
    $script:ConfigPath = Join-Path $script:ProjectRoot '.agent-1c/project.json'
    $script:DependencyLockPath = Join-Path $script:ProjectRoot '.agent-1c/dependency-lock.json'
    foreach ($module in 'core','lifecycle','client-adapters','ai-rules-migration') {
        . (Join-Path $PSScriptRoot "lib/agent-1c.$module.ps1")
    }
    . (Join-Path $PSScriptRoot 'delegation/contract.ps1')
    Read-ProjectConfig
    Resolve-Delegation
} catch {
    $code = if ($_.Exception.Message -match '^(ITL_CLIENT_(?:NOT_ATTACHED|AMBIGUOUS)|role-drift|instruction-drift|invalid-model-setting|unknown-profile|unsupported-profile|role-unavailable|incomplete-rules)\b') {
        $Matches[1]
    } else { 'unconfirmed-context' }
    New-DirectDecision $code
}
