[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProjectRoot,
    [Parameter(Mandatory)][string]$AiRulesSource,
    [Parameter(Mandatory)][string]$FreshProjectsRoot,
    [Parameter(Mandatory)][string]$FixtureReceiptPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$Capabilities,
    [Parameter(Mandatory)][string]$QualificationContextPath,
    [Parameter(Mandatory)][string]$PrerunStopPath,
    [string]$AgentTarget = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$candidateRoot = Split-Path -Parent $PSScriptRoot

if ([IO.File]::Exists($PrerunStopPath)) {
    throw 'RELEASE_E2E_PRERUN_STOPPED: Develop failed before Release fixture preparation.'
}
& (Join-Path $PSScriptRoot 'source-e2e-fixture.ps1') -Action Prepare -Phase Release `
    -ProjectRoot $ProjectRoot -CandidateRoot $candidateRoot -AiRulesSource $AiRulesSource `
    -AgentTarget $AgentTarget -FreshProjectsRoot $FreshProjectsRoot -OutputPath $FixtureReceiptPath
$fixture = Get-Content -LiteralPath $FixtureReceiptPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$fixture.claim.status -cne 'ready') { throw 'RELEASE_E2E_PRERUN_FIXTURE_NOT_READY' }
if ([IO.File]::Exists($PrerunStopPath)) {
    throw 'RELEASE_E2E_PRERUN_STOPPED: Develop failed during Release fixture preparation. The ready copy was retained.'
}
& (Join-Path $PSScriptRoot 'invoke-release-e2e.ps1') -ProjectRoot ([string]$fixture.projectRoot) `
    -AiRulesSource $AiRulesSource -HelperPath (Join-Path $candidateRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') `
    -OutputPath $OutputPath -ResumeMode Auto -Capabilities $Capabilities `
    -QualificationContextPath $QualificationContextPath -PrerunStopPath $PrerunStopPath -AgentTarget $AgentTarget
