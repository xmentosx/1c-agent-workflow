# Started by the shortcut of the project folder. There is no console to read, so
# a failure is shown in a message box.
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$errors = [IO.StringWriter]::new()
[Console]::SetError($errors)
$global:LASTEXITCODE = 0
try {
    Set-Location -LiteralPath $projectRoot
    & (Join-Path $PSScriptRoot 'agent-1c.ps1') -Action project-panel -ProjectRoot $projectRoot
    if ($LASTEXITCODE -ne 0 -and $errors.ToString()) { throw @($errors.ToString().Trim() -split '\r?\n')[-1] }
} catch {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show("Панель не открылась.`n`n$($_.Exception.Message)`n`nПопросите агента проверить проект: $projectRoot", 'Панель проекта', 'OK', 'Error')
    exit 1
}
