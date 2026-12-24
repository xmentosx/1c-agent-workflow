# Возврат подключённой ИБ шагом release через функции рабочего процесса.
# Продолжение rollback-stand.ps1 и rollback-variants.ps1: в хранилище версия 3, основная конфигурация с ней совпадает.
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$stand = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
$project = Join-Path $StandRoot 'проект release'
New-Item -ItemType Directory -Force -Path $project | Out-Null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
Set-StrictMode -Version Latest
$script:StandDev = Join-Path $stand 'ИБ разработчика'
$script:StandRepo = Join-Path $stand 'Хранилище конфигурации'
$script:StandPlatform = $Platform
$script:Saved = $null
function Get-SourceInfoBasePath { $script:StandDev }
function Get-RepositoryPath { $script:StandRepo }
function Get-InfoBaseKind { 'file' }
function Get-PlatformPath { $script:StandPlatform }
function New-RepositoryConnectionArgs { @('/ConfigurationRepositoryF', $script:StandRepo, '/ConfigurationRepositoryN', 'Разработчик', '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument '')) }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) switch ($Name) { 'REPOSITORY_USER' { 'Разработчик' } 'IB_USER' { '' } 'IB_PASSWORD' { '' } default { $Default } } }
function Save-RepositoryTransferRecord { param([object]$State, [Collections.IDictionary]$Record) $Record['updatedAt'] = (Get-Date).ToString('o'); $script:Saved = $Record }
function Write-AndSetRunUserReport { param($Lines) $script:Report = ($Lines -join "`n") }
$bom = [Text.UTF8Encoding]::new($true)
$state = [pscustomobject]@{ devBranch = 'itldev/стенд'; safeDevBranchName = 'стенд'; stateProjectRoot = $project }
$work = Get-RepositoryTransferWorkRoot -State $state
$version = Get-RepositoryTransferLatestVersion -WorkRoot $work
$results = [ordered]@{ version = $version }

function Invoke-Scenario {
    param([string]$Name, [string]$Export, [string[]]$Files, [string[]]$Objects, [string[]]$Full, [bool]$Root)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $record = [ordered]@{ mode = 'review'; stage = 'smoke-failed'; attempt = $Name; baseVersion = $version; sourceVersion = $version
        objects = $Objects; fullObjects = $Full; commitFullObjects = $Full; rootRequired = $Root; exportPath = $Export; loadPaths = $Files
        supplementalObjects = @(); excludedDifferences = @(); smoke = 'failed'; repositoryPath = $script:StandRepo; sourceInfoBasePath = $script:StandDev }
    $locks = Write-RepositoryTransferObjectList -Objects @($Objects | Where-Object { $_ -notmatch 'НовыйМодульЗадачи|ФормаЗадачиВместоПрежней' }) -FullObjects @() -IncludeRoot $Root -Path (Join-Path $work "locks-$Name.xml")
    Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryLock', '-Objects', $locks) | Out-Null
    Invoke-RepositoryTransferLoad -WorkRoot $work -Record $record
    Invoke-RepositoryTransferDesigner -DesignerArgs @('/UpdateDBCfg') | Out-Null
    $applied = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $work "applied-$Name.txt")
    $record['applied'] = [ordered]@{ baseVersion = $version; sourceVersion = $version; objects = $Objects; fullObjects = $Full; commitFullObjects = $Full; rootRequired = $Root; supplementalObjects = @() }
    $loaded = [int]$clock.Elapsed.TotalSeconds
    Invoke-RepositoryTransferRelease -State $state -Existing $record
    $after = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $work "after-$Name.txt")
    $results[$Name] = [ordered]@{ changed = @($applied.changes | ForEach-Object name); afterEmpty = $after.empty; stage = $script:Saved.stage; applied = $script:Saved.applied
        loadSeconds = $loaded; releaseSeconds = [int]$clock.Elapsed.TotalSeconds - $loaded; report = $script:Report }
}

$catalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
$b = Join-Path $stand 'ветка B'
Invoke-Scenario 'root' $b @("$b\Configuration.xml", "$b\CommonModules\ITLНовыйМодульЗадачи.xml", "$b\CommonModules\ITLНовыйМодульЗадачи\Ext\Module.bsl", "$b\Catalogs\$catalog.xml") `
    @('ОбщийМодуль.ITLНовыйМодульЗадачи', 'ОбщийМакет.ITLДвоичныйМакетПроверки', "Справочник.$catalog") @('ОбщийМодуль.ITLНовыйМодульЗадачи', 'ОбщийМакет.ITLДвоичныйМакетПроверки') $true

$processor = 'ITLОбработкаПроверкиОбработчиковФормы'
$old = 'ФормаПроверкиОбработчиковСДлиннымИменем'
$new = 'ФормаЗадачиВместоПрежней'
$c = Join-Path $StandRoot 'ветка C'
if (Test-Path -LiteralPath $c) { Remove-Item -LiteralPath $c -Recurse -Force }
$target = "$c\DataProcessors\$processor"
New-Item -ItemType Directory -Force -Path "$target\Forms" | Out-Null
$source = Join-Path $stand 'файлы v3\DataProcessors'
foreach ($file in @("$processor.xml", "$processor\Forms\$old.xml")) {
    $text = [regex]::Replace([IO.File]::ReadAllText("$source\$file").Replace($old, $new), $(if ($file -like '*Forms*') { '(<Form uuid=")[0-9a-f-]+' } else { '(?!)' }), ('${1}' + [guid]::NewGuid()))
    [IO.File]::WriteAllText("$c\DataProcessors\$($file.Replace($old, $new))", $text, $bom)
}
Copy-Item -LiteralPath "$source\$processor\Forms\$old" -Destination "$target\Forms\$new" -Recurse
$files = @(Get-ChildItem -LiteralPath $c -Recurse -File | ForEach-Object FullName)
Invoke-Scenario 'nested' $c $files @("Обработка.$processor", "Обработка.$processor.Форма.$old", "Обработка.$processor.Форма.$new") @("Обработка.$processor.Форма.$old", "Обработка.$processor.Форма.$new") $false
$results | ConvertTo-Json -Depth 5
if (@($results['root'], $results['nested'] | Where-Object { -not $_.afterEmpty -or $_.stage -ne 'deferred' }).Count) { exit 1 }
