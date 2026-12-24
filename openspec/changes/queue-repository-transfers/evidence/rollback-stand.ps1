# Возврат подключённой ИБ к версии хранилища после применённого, но не помещённого CF.
# Запуск: rollback-stand.ps1 -StandRoot <build/agent-artifacts/<task>/tmp/stand-id> [-Platform <1cv8.exe>]
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
$steps = Join-Path $PSScriptRoot '..\..\add-configuration-repository-transfer\evidence\stand'
. (Join-Path $steps 'stand-lib.ps1')
foreach ($step in '01-build', '02-colleague-edit', '03-branch-sources', '04-branch-cf') { & (Join-Path $steps "$step.ps1") }

$bom = New-Object Text.UTF8Encoding $true
$dev = Join-Path $Root 'ИБ разработчика'
$col = Join-Path $Root 'ИБ коллеги'
$rep = Join-Path $Root 'отчёты'
New-Item -ItemType Directory -Force -Path $rep | Out-Null
$user = Repo-Args 'Разработчик'
$formList = Join-Path $Root 'объекты-формы.xml'

function Run([string]$Label, [string]$Ib, [string[]]$Arguments) { $r = Invoke-1C -Ib $Ib -Arguments $Arguments -Label $Label; Show-1C $r | Out-Host; $r }
function Compare-Main([string]$Label, [string[]]$First) {
    $path = Join-Path $rep "$Label.txt"
    $args = @('/CompareCfg') + $First + @('-SecondConfigurationType', 'MainConfiguration', '-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $path)
    if ($First -contains 'ConfigurationRepository') { $args = $user + $args }
    Run $Label $dev $args | Out-Null
    "== $Label"; if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path, [Text.Encoding]::Unicode) } else { 'REPORT MISSING' }
}
function Show-State([string]$Case, [int]$Version) {
    Compare-Main "$Case хранилище против основной" @('-FirstConfigurationType', 'ConfigurationRepository', '-FirstVersion', "$Version")
    Compare-Main "$Case БД против основной" @('-FirstConfigurationType', 'DBConfiguration')
}

'##### A. Изменённая форма'
Run 'A-update' $dev ($user + @('/ConfigurationRepositoryUpdateCfg', '-force', '/UpdateDBCfg')) | Out-Null
Run 'A-lock' $dev ($user + @('/ConfigurationRepositoryLock', '-Objects', $formList)) | Out-Null
$src = Join-Path $Root 'ветка после refresh'
$rel = 'DataProcessors\ITLОбработкаПроверкиОбработчиковФормы\Forms\ФормаПроверкиОбработчиковСДлиннымИменем\Ext'
$files = Join-Path $Root 'файлы-A.txt'
[IO.File]::WriteAllLines($files, @((Join-Path $src "$rel\Form.xml"), (Join-Path $src "$rel\Form\Module.bsl")), $bom)
Run 'A-load' $dev @('/LoadConfigFromFiles', $src, '-listFile', $files, '-partial', '-Format', 'Hierarchical') | Out-Null
Run 'A-updatedb' $dev @('/UpdateDBCfg') | Out-Null
Show-State 'A применено' 2
Run 'A-revised' $dev ($user + @('/ConfigurationRepositoryUpdateCfg', '-revised', '-force')) | Out-Null
Show-State 'A после revised' 2
Run 'A-revised-updatedb' $dev @('/UpdateDBCfg') | Out-Null
Run 'A-colleague-lock-after-revised' $col ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $formList)) | Out-Null

'##### B. Новый модуль, удалённый макет, свойство справочника'
$src2 = Join-Path $Root 'ветка B'
Run 'B-dump' $dev @('/DumpConfigToFiles', $src2) | Out-Null
$cfgXml = Join-Path $src2 'Configuration.xml'
$c = [IO.File]::ReadAllText($cfgXml)
$c = $c.Replace("`t`t`t<CommonTemplate>ITLДвоичныйМакетПроверки</CommonTemplate>`r`n", '')
$c = $c.Replace("`t`t`t<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n", "`t`t`t<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n`t`t`t<CommonModule>ITLНовыйМодульЗадачи</CommonModule>`r`n")
[IO.File]::WriteAllText($cfgXml, $c, $bom)
Remove-Item -LiteralPath (Join-Path $src2 'CommonTemplates\ITLДвоичныйМакетПроверки.xml') -Force
Remove-Item -LiteralPath (Join-Path $src2 'CommonTemplates\ITLДвоичныйМакетПроверки') -Recurse -Force
$newMod = Join-Path $src2 'CommonModules\ITLНовыйМодульЗадачи.xml'
$t = [IO.File]::ReadAllText((Join-Path $src2 'CommonModules\ITLСерверныйОбщийМодуль.xml')).Replace('ITLСерверныйОбщийМодуль', 'ITLНовыйМодульЗадачи')
[IO.File]::WriteAllText($newMod, [regex]::Replace($t, 'uuid="[0-9a-f-]+"', 'uuid="' + [guid]::NewGuid() + '"'), $bom)
$newBsl = Join-Path $src2 'CommonModules\ITLНовыйМодульЗадачи\Ext\Module.bsl'
New-Item -ItemType Directory -Force -Path (Split-Path $newBsl) | Out-Null
[IO.File]::WriteAllText($newBsl, "Функция НовоеЗначение() Экспорт`r`n`tВозврат 42;`r`nКонецФункции`r`n", $bom)
$cat = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
$catXml = Join-Path $src2 "Catalogs\$cat.xml"
$k = [IO.File]::ReadAllText($catXml); $k2 = $k.Replace('<DescriptionLength>150</DescriptionLength>', '<DescriptionLength>120</DescriptionLength>')
if ($k2 -eq $k) { throw 'catalog not changed' }
[IO.File]::WriteAllText($catXml, $k2, $bom)
$lock2 = Join-Path $Root 'объекты-B.xml'
[IO.File]::WriteAllText($lock2, "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<Objects xmlns=`"http://v8.1c.ru/8.3/config/objects`" version=`"1.0`">`r`n  <Configuration includeChildObjects=`"false`"/>`r`n  <Object fullName=`"CommonTemplate.ITLДвоичныйМакетПроверки`" includeChildObjects=`"false`"/>`r`n  <Object fullName=`"Catalog.$cat`" includeChildObjects=`"false`"/>`r`n</Objects>`r`n", (New-Object Text.UTF8Encoding $false))
$files2 = Join-Path $Root 'файлы-B.txt'
[IO.File]::WriteAllLines($files2, @($cfgXml, $newMod, $newBsl, $catXml), $bom)
Run 'B-lock' $dev ($user + @('/ConfigurationRepositoryLock', '-Objects', $lock2)) | Out-Null
Run 'B-load' $dev ($user + @('/LoadConfigFromFiles', $src2, '-listFile', $files2, '-partial', '-Format', 'Hierarchical')) | Out-Null
Run 'B-updatedb' $dev @('/UpdateDBCfg') | Out-Null
Show-State 'B применено' 2
Run 'B-revised' $dev ($user + @('/ConfigurationRepositoryUpdateCfg', '-revised', '-force')) | Out-Null
Run 'B-revised-updatedb' $dev @('/UpdateDBCfg') | Out-Null
Show-State 'B после revised' 2
Run 'B-colleague-lock-after-revised' $col ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $lock2)) | Out-Null

'##### C. Следующая ветка помещается после возврата, отложенная затем повторяется'
Run 'C-load' $dev @('/LoadConfigFromFiles', $src, '-listFile', $files, '-partial', '-Format', 'Hierarchical') | Out-Null
Run 'C-updatedb' $dev @('/UpdateDBCfg') | Out-Null
Run 'C-commit' $dev ($user + @('/ConfigurationRepositoryCommit', '-Objects', $formList, '-comment', 'Следующая ветка')) | Out-Null
Show-State 'C после помещения' 3
