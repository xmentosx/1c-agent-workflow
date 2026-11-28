[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateSet('Ready','Reconcile')][string]$Action,
    [string]$RepositoryRoot = (Split-Path -Parent $PSScriptRoot),
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$Remote = 'origin',
    [ValidateRange(0,2147483647)][int]$IssueId,
    [ValidatePattern('^[a-f0-9]{40}$')][string]$Commit,
    [switch]$Partial,
    [string]$DataPath
)

$ErrorActionPreference = 'Stop'
$script:Root = [IO.Path]::GetFullPath($RepositoryRoot)
$script:Remote = $Remote
$script:QueueRoot = 'refs/itl/develop-queue'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

foreach ($leaf in @('git-path-list','source-delivery-process','source-delivery-resources','source-delivery-queue','source-feedback-lib')) {
    . (Join-Path $PSScriptRoot "$leaf.ps1")
}
foreach ($leaf in @('core','incidents','feedback')) {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) ".agents/skills/1c-workflow/scripts/lib/agent-1c.$leaf.ps1")
}
function Invoke-DeliveryGit {
    param([string[]]$Arguments,[switch]$AllowFailure)
    Invoke-RepositoryGit -RepositoryRoot $script:Root -Arguments $Arguments -AllowFailure:$AllowFailure
}

# External MCP responses have optional fields. Admission verifies the fields
# used as proof before planning any write.
Set-StrictMode -Off
try {
    $data = if ($DataPath) { Read-ItlFeedbackJson $DataPath }
    if ($Action -eq 'Ready') {
        if (-not $IssueId -or -not $Commit) { throw 'feedback:ready-requires-issue-and-registered-head' }
    } elseif ($Partial -or $Commit) { throw 'feedback:commit-and-partial-are-ready-only' }
    $result = if (-not $data.configuration) {
        @{ status='read-configuration'; read=(Get-ItlFeedbackCall 'workflow_feedback' @{action='configuration'}) }
    } else {
        $configuration = Get-SourceFeedbackConfiguration $data.configuration
        if ($Action -eq 'Ready') { New-SourceFeedbackReady $configuration $data $IssueId $Commit -Partial:$Partial }
        else { New-SourceFeedbackReconcile $configuration $data $IssueId }
    }
} catch {
    $message = [string]$_.Exception.Message
    $reason = if ($message -cmatch '^feedback:[a-zA-Z0-9.-]+$') { $message.Substring(9) } else { 'local-input-or-git-error' }
    $result = @{ status='pending'; reason=$reason }
}
ConvertTo-Json -InputObject $result -Depth 30
