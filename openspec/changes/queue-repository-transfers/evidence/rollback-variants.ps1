# Продолжение rollback-stand.ps1: в ИБ применён случай B (корень, макет, справочник), версия 3 в хранилище.
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
. (Join-Path $PSScriptRoot '..\..\add-configuration-repository-transfer\evidence\stand\stand-lib.ps1')
$bom = New-Object Text.UTF8Encoding $true
$dev = Join-Path $Root 'ИБ разработчика'; $col = Join-Path $Root 'ИБ коллеги'; $build = Join-Path $Root 'ИБ сборки stale'
$rep = Join-Path $Root 'отчёты'; $user = Repo-Args 'Разработчик'; $lock2 = Join-Path $Root 'объекты-B.xml'; $files2 = Join-Path $Root 'файлы-B.txt'; $src2 = Join-Path $Root 'ветка B'
function Run([string]$Label, [string]$Ib, [string[]]$Arguments) { Show-1C (Invoke-1C -Ib $Ib -Arguments $Arguments -Label $Label) | Out-Host }
function Show-Repo([string]$Label) {
    $path = Join-Path $rep "$Label.txt"
    Run $Label $dev ($user + @('/CompareCfg', '-FirstConfigurationType', 'ConfigurationRepository', '-FirstVersion', '3', '-SecondConfigurationType', 'MainConfiguration', '-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $path))
    $text = [IO.File]::ReadAllText($path, [Text.Encoding]::Unicode); $empty = $text -notmatch 'Конфигурация\.'
    "== $Label EMPTY=$empty"; if (-not $empty) { $text }
}
'##### L. Обратная частичная загрузка файлов версии хранилища'
$cf = Join-Path $Root 'хранилище-v3.cf'; $base = Join-Path $Root 'файлы v3'
Run 'L-dump-v3' $dev ($user + @('/ConfigurationRepositoryDumpCfg', $cf, '-v', '3'))
Run 'L-build-load' $build @('/LoadCfg', $cf)
Run 'L-build-dump' $build @('/DumpConfigToFiles', $base)
$list = @(Join-Path $base 'Configuration.xml'; Join-Path $base 'CommonTemplates\ITLДвоичныйМакетПроверки.xml'
    @(Get-ChildItem -LiteralPath (Join-Path $base 'CommonTemplates\ITLДвоичныйМакетПроверки') -Recurse -File | ForEach-Object FullName)
    Join-Path $base 'Catalogs\ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей.xml')
$listPath = Join-Path $Root 'файлы-L.txt'; [IO.File]::WriteAllLines($listPath, [string[]]$list, $bom)
Run 'L-load-back' $dev ($user + @('/LoadConfigFromFiles', $base, '-listFile', $listPath, '-partial', '-Format', 'Hierarchical'))
Show-Repo 'L основная после возврата'
Run 'L-updatedb' $dev @('/UpdateDBCfg')
Run 'L-colleague-lock' $col ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $lock2))
Run 'L-repository-update' $dev ($user + @('/ConfigurationRepositoryUpdateCfg', '-force'))
Show-Repo 'L основная после обновления из хранилища'
'##### U. Отмена захвата с потерей изменений'
Run 'U-reapply' $dev ($user + @('/LoadConfigFromFiles', $src2, '-listFile', $files2, '-partial', '-Format', 'Hierarchical'))
Run 'U-updatedb' $dev @('/UpdateDBCfg')
Show-Repo 'U применено'
Run 'U-unlock-force' $dev ($user + @('/ConfigurationRepositoryUnlock', '-Objects', $lock2, '-force'))
Show-Repo 'U основная после отмены захвата'
Run 'U-updatedb-back' $dev @('/UpdateDBCfg')
Run 'U-colleague-lock' $col ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $lock2))
Run 'U-colleague-unlock' $col ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryUnlock', '-Objects', $lock2))
