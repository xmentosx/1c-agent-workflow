[CmdletBinding()]
param(
    [ValidateSet('Gui','List','Status','Setup','Migrate','ReviewMigration','ApplyMigration','Receive','Load','Export','Commit','Push','Diff','Recover','Designer','UpdateFile','UiSmoke')]
    [string]$WorkspaceAction='Gui',
    [string]$WorkspaceRoot=(Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)) 'PM5'),
    [string]$WorkspaceId,
    [string]$Name,
    [string]$Origin='http://gitlabserv01.itland.local/spb_developers/pm5corp-pilot.git',
    [string]$Branch,
    [ValidateSet('Demo','Test','File','Dt')][string]$SourceKind='Demo',
    [string]$SourcePath,
    [string]$CatalogPath,
    [string]$WorkflowRoot,
    [string]$WorkflowPin,
    [string]$PlatformPath='C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe',
    [string]$InfoBaseUser='Администратор',
    [string]$Message,
    [string]$BaselineSha,
    [string]$DatabasePath,
    [string]$ConfigurationPath,
    [string]$ProgressPath,
    [switch]$ReadUpdatePassword
)
$ErrorActionPreference='Stop'
if (-not $WorkflowRoot) { $WorkflowRoot = Split-Path -Parent $PSScriptRoot }
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'pm5-workspace/commands.ps1')
. (Join-Path $PSScriptRoot 'pm5-workspace/migration.ps1')

if ($WorkspaceAction -in @('Gui','UiSmoke','UpdateFile')) {
    . (Join-Path $PSScriptRoot 'pm5-workspace/file-update.ps1')
}
if ($WorkspaceAction -eq 'UpdateFile') {
    $user = if ($PSBoundParameters.ContainsKey('InfoBaseUser')) { $InfoBaseUser } else { '' }
    $password = if ($ReadUpdatePassword) {
        [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
        [Console]::ReadLine()
    } else { '' }
    Invoke-Pm5FileUpdate $DatabasePath $ConfigurationPath $WorkflowRoot $PlatformPath $user $ProgressPath -Password $password |
        ConvertTo-Json -Compress
    return
}

if ($WorkspaceAction -in @('Gui','UiSmoke')) {
    . (Join-Path $PSScriptRoot 'pm5-workspace/window.ps1')
    $defaultOrigin = if ($PSBoundParameters.ContainsKey('Origin')) { $Origin }
    Show-Pm5WorkspaceWindow -Root $WorkspaceRoot -EntryPoint $PSCommandPath -DefaultOrigin $defaultOrigin -RuntimeRoot $WorkflowRoot -DefaultPlatform $PlatformPath -DefaultCatalog $CatalogPath -Smoke:($WorkspaceAction -eq 'UiSmoke')
    return
}

if ($WorkspaceAction -eq 'List') {
    ConvertTo-Json -InputObject @(Get-Pm5Workspaces $WorkspaceRoot | ForEach-Object { Get-Pm5WorkspaceStatus $_ }) -Depth 7
    return
}
$initialize = $WorkspaceAction -in @('Setup','Migrate')
if ($initialize) {
    if ($WorkspaceAction -eq 'Migrate' -and $SourceKind -notin @('File','Dt')) {
        throw 'Для переноса старой ИБ укажите её папку или резервный DT.'
    }
    $request = [pscustomobject]@{
        root=$WorkspaceRoot; name=$Name; origin=$Origin; branch=$Branch; sourceKind=$SourceKind; source=$SourcePath
        catalog=$CatalogPath; workflow=$WorkflowRoot; pin=$WorkflowPin; platform=$PlatformPath; userName=$InfoBaseUser
    }
    $workspace = New-Pm5WorkspaceRecord $request
    Save-Pm5Workspace $workspace
    Write-Host ('Локальный проект ' + $workspace.id + ' — ' + $workspace.path)
} else {
    $workspace = Get-Pm5Workspaces $WorkspaceRoot | Where-Object id -CEQ $WorkspaceId | Select-Object -First 1
    if ($null -eq $workspace) { throw 'Выберите зарегистрированный локальный проект.' }
}
if ($WorkspaceAction -eq 'Status') { Get-Pm5WorkspaceStatus $workspace | ConvertTo-Json -Depth 7; return }

$exclusive = $null
try {
    try { $exclusive = [IO.File]::Open((Join-Path $workspace.path 'operation.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::Write,[IO.FileShare]::None) }
    catch [IO.IOException] { throw 'На этом локальном проекте уже выполняется операция. Дождитесь её завершения и обновите список.' }
    if (-not $initialize) {
        $workspace = Get-Pm5Workspaces $WorkspaceRoot | Where-Object id -CEQ $WorkspaceId | Select-Object -First 1
        $migrationReview = $workspace.phase -ceq 'migration-review'
        if ($WorkspaceAction -in @('ReviewMigration','ApplyMigration') -and -not $migrationReview) {
            throw 'Выберите проект, ожидающий сверки старой ИБ.'
        }
        if ($WorkspaceAction -ne 'Recover' -and $workspace.phase -cne 'ready' -and
            -not ($migrationReview -and $WorkspaceAction -in @('ReviewMigration','ApplyMigration','Diff'))) {
            throw 'Локальный проект не готов. Обновите список и восстановите незавершённую операцию.'
        }
    }
    if ($WorkspaceAction -in @('Setup','Migrate','ApplyMigration','Load','Export','Designer') -or
        ($WorkspaceAction -eq 'ReviewMigration' -and $BaselineSha)) {
        $revision = Invoke-Pm5Git $workspace.workflowRoot @('rev-parse','HEAD')
        if ($revision -cne $workspace.workflowPin) { throw 'Текущая версия ITL отличается от закрепления проекта.' }
        $env:PLATFORM_PATH=$workspace.platform
        . (Join-Path $workspace.workflowRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $workspace.path -Action help *> $null
        . (Join-Path $workspace.workflowRoot 'scripts/vanessa-build-runtime.ps1')
        $script:OneCNativeOperationJournal = New-OneCNativeOperationJournal -Resources @([pscustomobject]@{kind='file';path=(Join-Path $workspace.path 'ib')})
    }
    switch ($WorkspaceAction) {
        'Setup'   { Initialize-Pm5Workspace $workspace }
        'Migrate' { Initialize-Pm5Workspace $workspace -Migration }
        'ReviewMigration' { Compare-Pm5LegacyConfiguration $workspace $BaselineSha }
        'ApplyMigration'  { Complete-Pm5LegacyMigration $workspace $Message }
        'Receive' { Receive-Pm5Workspace $workspace }
        'Load'    { Invoke-Pm5ConfigurationLoad $workspace }
        'Export'  { Publish-Pm5NativeChanges $workspace }
        'Recover' { Restore-Pm5Workspace $workspace }
        'Designer' {
            Invoke-DesignerInteractive -InfoBasePath (Join-Path $workspace.path 'ib') -InfoBaseKind file -User $workspace.userName -Password ''
        }
        'Commit'  { Commit-Pm5Workspace $workspace $Message }
        'Diff'    {
            if ($migrationReview) { Show-Pm5MigrationDiff $workspace }
            else { Show-Pm5ConfigurationDiff $workspace }
        }
        'Push'    {
            $repo=Assert-Pm5Repository $workspace -Clean
            Invoke-Pm5Git $repo @('push','--set-upstream','origin',('HEAD:refs/heads/' + $workspace.branch))
        }
    }
    if ($WorkspaceAction -ne 'Diff' -and $workspace.phase -ceq 'ready' -and $workspace.lastError) {
        $workspace.lastError=''
        Save-Pm5Workspace $workspace
    }
} catch {
    if ($exclusive -and $workspace) {
        $workspace.lastError=$_.Exception.Message
        try { Save-Pm5Workspace $workspace } catch { Write-Warning $_.Exception.Message }
    }
    throw
} finally {
    if ($exclusive) { $exclusive.Dispose() }
}
