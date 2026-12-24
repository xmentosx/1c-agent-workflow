[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateSet('Prepare','Plan','Confirm','Pending')][string]$Action,
    [string]$ProjectRoot = (Get-Location).Path,
    [string]$ReportPath,
    [string]$DataPath,
    [switch]$Cancel,
    [ValidateSet('','once','always','never')][string]$Permission = '',
    [ValidatePattern('^[a-f0-9]{32}$')][string]$ReceiptId
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Off
$script:ProjectRoot = [IO.Path]::GetFullPath($ProjectRoot)
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
foreach ($leaf in @('core','vanessa','lifecycle','incidents','feedback')) {
    . (Join-Path $PSScriptRoot "lib/agent-1c.$leaf.ps1")
}
try {
    $context = Get-ItlFeedbackContext
    $result = Invoke-ItlFeedback -Context $context -Action $Action -ReportPath $ReportPath -DataPath $DataPath -ReceiptId $ReceiptId -Cancel:$Cancel -Permission $Permission
} catch {
    $message = [string]$_.Exception.Message
    $reason = if ($message -cmatch '^feedback:[a-zA-Z0-9.-]+$') { $message.Substring(9) } else { 'local-input-or-storage-error' }
    $result = @{ status = 'local-only'; reason = $reason; receipt = $ReceiptId; reportPath = $ReportPath }
    if ($reason -eq 'handoff-generation-required') {
        $result.continuation = 'Add incidentGeneration to the itl-feedback JSON block using the installed known-defects.json generation, then repeat Prepare.'
    }
}
ConvertTo-Json -InputObject $result -Depth 30
