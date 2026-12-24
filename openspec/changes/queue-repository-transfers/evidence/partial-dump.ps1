param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
. (Join-Path $PSScriptRoot '..\..\add-configuration-repository-transfer\evidence\stand\stand-lib.ps1')
# Какие имена принимает выборочная выгрузка и какие файлы она пишет.
$build = Join-Path $Root 'ИБ сборки stale'
$cases = [ordered]@{
    'корень с именем' = @('Конфигурация.ITLМинимальнаяКонфигурацияСтендаГейтов')
    'корень без имени' = @('Конфигурация')
    'обработка' = @('Обработка.ITLОбработкаПроверкиОбработчиковФормы')
    'форма, макет, справочник' = @('Обработка.ITLОбработкаПроверкиОбработчиковФормы.Форма.ФормаПроверкиОбработчиковСДлиннымИменем', 'ОбщийМакет.ITLДвоичныйМакетПроверки', 'Справочник.ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей')
}
foreach ($case in $cases.Keys) {
    $out = Join-Path $Root "выборка $case"; if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Recurse -Force }
    $list = "$out.txt"; [IO.File]::WriteAllLines($list, [string[]]$cases[$case], (New-Object Text.UTF8Encoding $true))
    "== $case"
    Show-1C (Invoke-1C -Ib $build -Arguments @('/DumpConfigToFiles', $out, '-Format', 'Hierarchical', '-listFile', $list, '/L', 'ru', '/VL', 'ru_RU') -Label 'partial-dump')
    if (Test-Path -LiteralPath $out) { Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object { $_.FullName.Substring($out.Length + 1) } }
}
