[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RulesRoot,
    [Parameter(Mandatory)][string]$ProjectRoot,
    [Parameter(Mandatory)][ValidateSet('codex','claude-code','kilocode')][string]$Client,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Commit,
    [string]$PreviousPath,
    [string]$Conditions
)
# Use the exact source and its disposable installation from the normal upgrade proof.
# This inventory never edits a pin, migration ledger, project or approval.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$runtime = Join-Path (Split-Path -Parent $PSScriptRoot) '.agents/skills/1c-workflow/scripts'
foreach ($module in 'core','lifecycle','client-adapters','ai-rules-migration') {
    . (Join-Path $runtime "lib/agent-1c.$module.ps1")
}
. (Join-Path $runtime 'delegation/contract.ps1')
$script:ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
$manifest = Get-AiRules1cProjectManifest
if ($Client -cnotin $manifest.tools) { throw 'client-not-installed' }
$inputs = Get-ItlDelegationInputs $manifest $Client
$roles = @(foreach ($file in Get-ChildItem -LiteralPath (Join-Path $RulesRoot 'content/agents') -File -Filter '*.md' | Sort-Object Name) {
    $text = Read-Utf8Text $file.FullName
    $header = ($text -split '(?m)^---\s*$',3)[1]
    $name = [regex]::Match($header, '(?m)^name:\s*(1c-[a-z0-9-]+)\s*$').Groups[1].Value
    $tier = [regex]::Match($header, '(?m)^modelTier:\s*([a-z]+)\s*$').Groups[1].Value
    $tools = [regex]::Match($header, '(?m)^tools:\s*(\[.+\])\s*$').Groups[1].Value | ConvertFrom-Json
    if (-not $name -or -not $tier -or -not @($tools).Count -or ($tools | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '^[A-Za-z0-9_-]+$' }) -or $name -cne "1c-$($file.BaseName)") {
        throw 'unresolved-role-contract'
    }
    $rendered = Get-ItlDelegationRole $manifest $Client $name
    [pscustomobject]@{
        name=$name; tier=$tier; tools=@($tools | Sort-Object -Unique)
        sourceHash=(Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()
        hash=$rendered.hash
    }
})
if (-not $roles.Count) { throw 'empty-catalog' }
$before = if ($PreviousPath) { Read-Utf8Text (Resolve-Path -LiteralPath $PreviousPath).Path | ConvertFrom-Json }
if ($before -and $before.client -cne $Client) { throw 'client-mismatch' }
$names = @($roles.name)
if ($before) { $names += $before.roles.name }
$impact = @(foreach ($name in ($names | Sort-Object -Unique)) {
    $old = if ($before) { $before.roles | Where-Object name -CEQ $name }
    $new = $roles | Where-Object name -CEQ $name
    # Preserve structural differences even when host conditions are unknown.
    $delta = @(if ($old -and $new) {
        if ($old.sourceHash -cne $new.sourceHash) { 'source' }
        if ($old.hash -cne $new.hash) { 'render' }
        if ($old.tier -cne $new.tier) { 'tier' }
        if (($old.tools -join ',') -cne ($new.tools -join ',')) { 'permissions' }
        if ($before.inputs -cne $inputs) { 'instructions' }
    })
    $reason = if (-not $before) { 'no-baseline' }
        elseif (-not $new) { 'removed' } elseif (-not $old) { 'added' }
        elseif ($Conditions -cnotmatch '^[a-f0-9]{64}$' -or $before.conditions -cne $Conditions) { 'unknown-or-changed-conditions' }
        elseif ($before.inputs -cne $inputs) { 'shared-inputs-changed' }
        elseif ($delta.Count) { 'role-changed' }
        else { 'same-source-render-rules-and-conditions' }
    [pscustomobject]@{role=$name; changes=$delta; reason=$reason; repeat=($reason -ne 'same-source-render-rules-and-conditions')}
})
[pscustomobject]@{
    client=$Client; commit=$Commit; previous=$(if ($before) { $before.commit } else { $null })
    conditions=$(if ($Conditions -cmatch '^[a-f0-9]{64}$') { $Conditions } else { $null })
    inputs=$inputs; roles=$roles; impact=$impact
}
