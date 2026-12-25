# История хранилища против полного сравнения соседних версий: корень, добавление, удаление, реквизит, вложенная форма.
# Файлы для чтения отчётов берутся из функций рабочего процесса.
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
$library = Join-Path $repoRoot 'openspec\changes\add-configuration-repository-transfer\evidence\stand'
. (Join-Path $library 'stand-lib.ps1')
if (-not (Test-Path -LiteralPath (Join-Path $Root 'ИБ коллеги'))) { & (Join-Path $library '01-build.ps1') }
$dev = Join-Path $Root 'ИБ разработчика'
$source = Join-Path $Root 'правки истории'
$bom = [Text.UTF8Encoding]::new($true)
if (Test-Path -LiteralPath $source) { Remove-Item -LiteralPath $source -Recurse -Force }
Show-1C (Invoke-1C -Ib $dev -Arguments @('/DumpConfigToFiles', $source) -Label 'history-dump')
$catalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
$processor = 'ITLОбработкаПроверкиОбработчиковФормы'
$form = 'ФормаПроверкиОбработчиковСДлиннымИменем'
$module = 'ITLМодульИстории'

function Edit-File([string]$Relative, [scriptblock]$Change) {
    $path = Join-Path $source $Relative
    $before = [IO.File]::ReadAllText($path)
    $after = & $Change $before
    if ($after -ceq $before) { throw "not changed: $Relative" }
    [IO.File]::WriteAllText($path, $after, $bom)
    $script:Changed += $path
}

function Publish-Step([string]$Name) {
    # Захват всей конфигурации: проверяется содержание истории, а не состав захватов.
    $r = @(Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryLock')) -Label "$Name-lock")
    # Подключённая к хранилищу база принимает только частичную загрузку.
    $list = Join-Path $Root "файлы $Name.txt"
    [IO.File]::WriteAllLines($list, [string[]]$script:Changed, $bom)
    $r += Invoke-1C -Ib $dev -Arguments @('/LoadConfigFromFiles', $source, '-listFile', $list, '-Format', 'Hierarchical', '/UpdateDBCfg') -Label "$Name-load"
    $r += Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryCommit', '-comment', $Name)) -Label "$Name-commit"
    if (@($r | Where-Object exit -ne 0).Count) { throw (($r | ForEach-Object { Show-1C $_ }) -join "`n") }
}

$steps = [ordered]@{
    'корень' = { Edit-File 'Configuration.xml' { param($t) $t.Replace('<Version>1.0.0.1</Version>', '<Version>1.0.0.2</Version>') } }
    'добавление' = {
        Edit-File 'Configuration.xml' { param($t) $t.Replace('<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>', "<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n`t`t`t<CommonModule>$module</CommonModule>") }
        $text = [IO.File]::ReadAllText((Join-Path $source 'CommonModules\ITLСерверныйОбщийМодуль.xml')).Replace('ITLСерверныйОбщийМодуль', $module)
        [IO.File]::WriteAllText((Join-Path $source "CommonModules\$module.xml"), [regex]::Replace($text, 'uuid="[0-9a-f-]+"', 'uuid="' + [guid]::NewGuid() + '"'), $bom)
        New-Item -ItemType Directory -Force -Path (Join-Path $source "CommonModules\$module\Ext") | Out-Null
        [IO.File]::WriteAllText((Join-Path $source "CommonModules\$module\Ext\Module.bsl"), "Функция Значение() Экспорт`r`n`tВозврат 1;`r`nКонецФункции`r`n", $bom)
        $script:Changed += @((Join-Path $source "CommonModules\$module.xml"), (Join-Path $source "CommonModules\$module\Ext\Module.bsl"))
    }
    'модуль' = { Edit-File "CommonModules\$module\Ext\Module.bsl" { param($t) $t.Replace('Возврат 1;', 'Возврат 2;') } }
    'реквизит' = { Edit-File "Catalogs\$catalog.xml" { param($t) $t.Replace('<DescriptionLength>150</DescriptionLength>', '<DescriptionLength>120</DescriptionLength>') } }
    'форма' = { Edit-File "DataProcessors\$processor\Forms\$form\Ext\Form\Module.bsl" { param($t) $t.Replace('Коллега: исходно', 'Коллега: изменено') } }
    'удаление' = {
        Edit-File 'Configuration.xml' { param($t) $t.Replace("`t`t`t<CommonModule>$module</CommonModule>`r`n", '') }
        Remove-Item -LiteralPath (Join-Path $source "CommonModules\$module.xml") -Force
        Remove-Item -LiteralPath (Join-Path $source "CommonModules\$module") -Recurse -Force
    }
}
foreach ($name in $steps.Keys) { $script:Changed = @(); & $steps[$name]; Publish-Step $name }

$history = Join-Path $Root 'история.mxl'
Show-1C (Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryReport', $history, '-NBegin', '1', '/L', 'ru', '/VL', 'ru_RU')) -Label 'history-report')
$last = 1 + $steps.Count
foreach ($version in 2..$last) {
    Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/CompareCfg', '-FirstConfigurationType', 'ConfigurationRepository', '-FirstVersion', "$($version - 1)", '-SecondConfigurationType', 'ConfigurationRepository', '-SecondVersion', "$version",
        '-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', (Join-Path $Root "сравнение-$version.txt"))) -Label "compare-$version" | Out-Null
}
$rootPath = $Root
$project = Join-Path $StandRoot 'проект история'
New-Item -ItemType Directory -Force -Path $project | Out-Null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
$result = foreach ($version in @(ConvertFrom-RepositoryTransferHistoryReport -Bytes ([IO.File]::ReadAllBytes($history)))) {
    $report = Join-Path $rootPath "сравнение-$($version.version).txt"
    $compare = if (Test-Path -LiteralPath $report) { ConvertFrom-RepositoryTransferCompareReport -Text ([IO.File]::ReadAllText($report, [Text.Encoding]::Unicode)) }
    [ordered]@{ version = $version.version; comment = $version.comment; added = @($version.added); changed = @($version.changed); deleted = @($version.deleted)
        compare = @(if ($compare) { $compare.changes | ForEach-Object name | Sort-Object -Unique }) }
}
$json = ConvertTo-Json -InputObject @($result) -Depth 5
[IO.File]::WriteAllText((Join-Path $StandRoot 'history-result.json'), $json, [Text.UTF8Encoding]::new($false))
$json
