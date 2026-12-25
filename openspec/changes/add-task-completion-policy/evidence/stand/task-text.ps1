# Version text of a task and changed help on a real 1C platform. Builds a disposable
# stand from tests/fixtures/gate-stand; no user infobase is touched. About a minute.
param([string]$Platform = 'C:\Program Files\1cv8\8.3.27.2130\bin\1cv8.exe', [string]$Id = 'stand-text1')
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..\..'))
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path $repoRoot "build\agent-artifacts\task-completion\tmp\$Id\стенд с пробелом"
if (Test-Path -LiteralPath $env:ITL_REPOSITORY_TRANSFER_STAND) { throw 'The stand exists. Pass another -Id.' }
. (Join-Path $repoRoot 'openspec\changes\add-configuration-repository-transfer\evidence\stand\stand-lib.ps1')
$standRoot = $Root; $standPlatform = $Platform
$dev = Join-Path $standRoot 'ИБ разработчика'
$sources = Join-Path $standRoot 'исходники'
$catalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
function Step($Result) { if ($Result.exit -ne 0) { throw (Show-1C $Result) }; Write-Host ('{0}: {1} с' -f $Result.label, $Result.seconds) }
Copy-Item -LiteralPath (Join-Path $repoRoot 'tests\fixtures\gate-stand\cf') -Destination $sources -Recurse
Step (Invoke-1C -Mode 'CREATEINFOBASE' -Ib $dev -Arguments @() -Label 'create')
Step (Invoke-1C -Ib $dev -Arguments @('/LoadConfigFromFiles', $sources, '/UpdateDBCfg') -Label 'load')
Step (Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryCreate', '-AllowConfigurationChanges', '-ChangesAllowedRule', 'ObjectIsEditableSupportEnabled', '-ChangesNotRecommendedRule', 'ObjectIsEditableSupportEnabled')) -Label 'repo-create')
$list = Write-ObjectList (Join-Path $standRoot 'объекты.xml') @("Catalog.$catalog")
Step (Invoke-1C -Ib $dev -Arguments ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryLock', '-Objects', $list)) -Label 'lock')

# The help of the changed object goes into the sources before the check, as the reference requires.
$ext = Join-Path $sources "Catalogs\$catalog\Ext"
[void][IO.Directory]::CreateDirectory((Join-Path $ext 'Help'))
$bom = [Text.UTF8Encoding]::new($true)
[IO.File]::WriteAllText((Join-Path $ext 'Help.xml'), "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<Help xmlns=`"http://v8.1c.ru/8.3/xcf/extrnprops`" xmlns:xs=`"http://www.w3.org/2001/XMLSchema`" xmlns:xsi=`"http://www.w3.org/2001/XMLSchema-instance`" version=`"2.20`">`r`n`t<Page>ru</Page>`r`n</Help>", $bom)
[IO.File]::WriteAllText((Join-Path $ext 'Help\ru.html'), '<!DOCTYPE html><html><head><meta content="text/html; charset=utf-8" http-equiv="Content-Type"></head><body><h1>Проверка «справки»</h1><p>Отбор по складу учитывает подразделение.</p></body></html>', $bom)
$files = Join-Path $standRoot 'файлы.txt'
[IO.File]::WriteAllLines($files, [string[]]@((Join-Path $ext 'Help.xml'), (Join-Path $ext 'Help\ru.html')), $bom)
Step (Invoke-1C -Ib $dev -Arguments @('/LoadConfigFromFiles', $sources, '-listFile', $files, '-Format', 'Hierarchical', '/UpdateDBCfg') -Label 'load-help')
$dump = Join-Path $standRoot 'выгрузка'
Step (Invoke-1C -Ib $dev -Arguments @('/DumpConfigToFiles', $dump, '-Format', 'Hierarchical') -Label 'dump')

$project = Join-Path $standRoot 'проект'
[void][IO.Directory]::CreateDirectory($project)
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\lib\agent-1c.task-record.ps1')
function Get-SourceInfoBasePath { $dev }
function Get-InfoBaseKind { 'file' }
function Get-PlatformPath { $standPlatform }
function New-RepositoryConnectionArgs { @('/ConfigurationRepositoryF', (Join-Path $standRoot 'Хранилище конфигурации'), '/ConfigurationRepositoryN', 'Разработчик', '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument '')) }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) switch ($Name) { 'REPOSITORY_USER' { 'Разработчик' } 'IB_USER' { '' } 'IB_PASSWORD' { '' } default { $Default } } }
$work = Join-Path $standRoot 'работа'
[void][IO.Directory]::CreateDirectory($work)
$text = Format-ItlTaskDeliveryText -Task ([ordered]@{ issue = '63075'; title = 'Отчёт "Продажи" не строится'; message = '' }) -Summary "Исправлен отбор по складу;`r`nсправка дополнена – ёлка"
$record = [ordered]@{ baseVersion = 1; objects = @("Справочник.$catalog"); commitComment = $text }
$objects = Write-RepositoryTransferObjectList -Objects $record.objects -IncludeRoot $false -Path (Join-Path $work 'commit.xml')
Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryCommit', '-Objects', $objects, '-comment', $text) | Out-Null
# The answer is treated as lost: the version is found only by the history of the repository.
$found = @(Find-RepositoryTransferCommittedVersion -Record $record -WorkRoot $work)
$history = @(Get-RepositoryTransferVersions -From 1 -WorkRoot $work)
$html = Join-Path $dump "Catalogs\$catalog\Ext\Help\ru.html"
$result = [ordered]@{
    platform = $Platform; text = $text; versions = @($found | ForEach-Object { $_.version })
    historyComment = [string](@($history | Where-Object { $_.version -eq 2 })[0].comment)
    helpInInfobase = (Test-Path -LiteralPath $html) -and [IO.File]::ReadAllText($html).Contains('Отбор по складу учитывает подразделение.')
}
$result['passed'] = @($result.versions).Count -eq 1 -and $result.historyComment -ceq $text -and $result.helpInInfobase
[IO.File]::WriteAllText((Join-Path $standRoot 'result.json'), ($result | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
$result | ConvertTo-Json
if (-not $result.passed) { exit 1 }
