# Local review correspondence only. No repository operation or branch-state change.
[CmdletBinding(DefaultParameterSetName='Read')]
param(
    [string]$ReportPath,
    [Parameter(Mandatory,ParameterSetName='Answer')][ValidatePattern('^[0-9a-f]{64}$')][string]$Token,
    [Parameter(Mandatory,ParameterSetName='Answer')][ValidateSet('discussion','fixed')][string]$Status,
    [Parameter(Mandatory,ParameterSetName='Answer')][ValidateNotNullOrEmpty()][string]$Reply
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Set-StrictMode -Version Latest
$script:ProjectRoot = (Get-Location).Path
. (Join-Path $PSScriptRoot 'lib/agent-1c.core.ps1')
. (Join-Path $PSScriptRoot 'lib/agent-1c.lifecycle.ps1')
. (Join-Path $PSScriptRoot 'lib/agent-1c.repository-transfer.ps1')
if ($Token) {
    if ([string]::IsNullOrWhiteSpace($Reply)) { throw 'REVIEW_COMMENTS_REPLY_REQUIRED: supply an answer.' }
}
Invoke-RepositoryReviewFeedback -ReportPath $ReportPath -Token $Token -Reply $Reply -Status $Status.ToLowerInvariant() | ConvertTo-Json -Depth 24
