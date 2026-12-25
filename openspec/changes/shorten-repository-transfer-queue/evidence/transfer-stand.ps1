# Новый маршрут настоящими командами 1С: сценарий до загрузки, чужая версия до apply и ещё одна перед commit.
# Продолжение history-stand.ps1. Подменены только данные ветки: состав, результат проверок и хранение записи.
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path ([IO.Path]::GetFullPath($StandRoot)) 'стенд с хранилищем'
. (Join-Path $repoRoot 'openspec\changes\add-configuration-repository-transfer\evidence\stand\stand-lib.ps1')
$stand = $Root
$project = Join-Path $StandRoot 'проект перенос'
New-Item -ItemType Directory -Force -Path $project | Out-Null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
Set-StrictMode -Version Latest
$bom = [Text.UTF8Encoding]::new($true)
$script:StandDev = Join-Path $stand 'ИБ разработчика'
$script:StandRepo = Join-Path $stand 'Хранилище конфигурации'
$script:StandPlatform = $Platform
$colleague = Join-Path $stand 'ИБ коллеги'
$branch = Join-Path $stand 'исходники ветки'
$cf = Join-Path $stand 'ветка.cf'
$task = 'ОбщийМодуль.ОбновлениеИнформационнойБазы'
$taskFile = 'CommonModules\ОбновлениеИнформационнойБазы\Ext\Module.bsl'
$catalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'

function Invoke-Checked([string]$Ib, [string[]]$Arguments, [string]$Label) {
    $r = Invoke-1C -Ib $Ib -Arguments $Arguments -Label $Label
    if ($r.exit -ne 0) { throw (Show-1C $r) }
}
function Add-ColleagueVersion([string]$Object, [string]$File, [string]$Label) {
    $source = Join-Path $stand "коллега $Label"
    if (Test-Path -LiteralPath $source) { Remove-Item -LiteralPath $source -Recurse -Force }
    $list = Write-ObjectList (Join-Path $stand "коллега $Label.xml") @($Object)
    Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryUpdateCfg', '-force', '/UpdateDBCfg')) "$Label-update"
    Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $list)) "$Label-lock"
    Invoke-Checked $colleague @('/DumpConfigToFiles', $source) "$Label-dump"
    $path = Join-Path $source $File
    [IO.File]::AppendAllText($path, "`r`n// Правка коллеги $Label`r`n", $utf8)
    $files = Join-Path $stand "коллега $Label.txt"
    [IO.File]::WriteAllLines($files, @($path), $bom)
    Invoke-Checked $colleague @('/LoadConfigFromFiles', $source, '-listFile', $files, '-Format', 'Hierarchical', '/UpdateDBCfg') "$Label-load"
    Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryCommit', '-Objects', $list, '-comment', "Коллега $Label")) "$Label-commit"
}

if (Test-Path -LiteralPath $branch) { Remove-Item -LiteralPath $branch -Recurse -Force }
Invoke-Checked $script:StandDev @('/DumpConfigToFiles', $branch) 'branch-dump'
[IO.File]::AppendAllText((Join-Path $branch $taskFile), "`r`n// Правка задачи`r`n", $utf8)
$build = Join-Path $stand 'ИБ ветки'
if (Test-Path -LiteralPath $build) { Remove-Item -LiteralPath $build -Recurse -Force }
Invoke-1C -Mode 'CREATEINFOBASE' -Ib $build -Arguments @() -Label 'branch-create' | Out-Null
Invoke-Checked $build @('/LoadConfigFromFiles', $branch, '/UpdateDBCfg') 'branch-load'
Invoke-Checked $build @('/DumpCfg', $cf) 'branch-cf'

function Get-SourceInfoBasePath { $script:StandDev }
function Get-RepositoryPath { $script:StandRepo }
function Get-InfoBaseKind { 'file' }
function Get-PlatformPath { $script:StandPlatform }
function New-RepositoryConnectionArgs { @('/ConfigurationRepositoryF', $script:StandRepo, '/ConfigurationRepositoryN', 'Разработчик', '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument '')) }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) switch ($Name) { 'REPOSITORY_USER' { 'Разработчик' } 'IB_USER' { '' } 'IB_PASSWORD' { '' } default { $Default } } }
$script:State = [pscustomobject]@{ devBranch = 'itldev/стенд'; safeDevBranchName = 'стенд'; stateProjectRoot = $project; devBranchInfoBasePath = $build; infoBaseKind = 'file'; repositoryTransfer = $null }
function Read-DevBranchState { $script:State }
function Save-RepositoryTransferRecord { param([object]$State, [Collections.IDictionary]$Record) $Record['updatedAt'] = (Get-Date).ToString('o'); $script:State.repositoryTransfer = ($Record | ConvertTo-Json -Depth 10 | ConvertFrom-Json) }
function Write-AndSetRunUserReport { param($Lines) $script:Report = ($Lines -join "`n") }
function Assert-RepositoryTransferMasterCurrent { }
function Get-RepositoryTransferDeltaSha256 { 'стенд' }
function Get-RepositoryReviewModules { @() }
function Get-RepositoryTransferCheckedResult { [pscustomobject]@{ cfPath = $cf; sha256 = (Get-FileHash -LiteralPath $cf -Algorithm SHA256).Hash; manifestPath = 'стенд'; head = 'head'; decision = 'fresh-passed'; verification = [pscustomobject]@{ effectiveStatus = 'passed'; acceptanceRemaining = @() } } }
function Get-RepositoryTransferScope { [ordered]@{ baseCommit = 'base'; exportPath = $branch; objects = @($task); fullObjects = @(); rootRequired = $false; paths = @(); modulePaths = @{}; candidates = @([pscustomobject]@{ name = $task; full = $false; relativePaths = @($taskFile) }) } }

$RepositoryTransferMode = 'auto'; $RepositoryTransferDecidedBy = 'agent'; $RepositoryTransferAsIs = $false; $RepositoryTransferSmoke = 'passed'; $RepositoryTransferComment = 'Стенд: задача'; $DevBranchName = 'стенд'
$work = Get-RepositoryTransferWorkRoot -State $script:State
Get-ChildItem -LiteralPath $work -Filter 'repository-*-vs-*' -File | Remove-Item -Force
$results = [ordered]@{ start = (Get-RepositoryTransferLatestVersion -WorkRoot $work) }
$locks = Write-RepositoryTransferObjectList -Objects @($task) -IncludeRoot $false -Path (Join-Path $work 'locks.xml')
Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryLock', '-Objects', $locks) | Out-Null

function Invoke-Step([string]$Name, [scriptblock]$Action) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    & $Action | Out-Null
    $record = $script:State.repositoryTransfer
    $results[$Name] = [ordered]@{ stage = $record.stage; sourceVersion = $record.sourceVersion; seconds = [int]$clock.Elapsed.TotalSeconds }
}
Invoke-Step 'prepare' { Invoke-RepositoryTransferPrepare -State $script:State -Existing $null }
Invoke-Step 'smoke' { Invoke-RepositoryTransferSmoke -State $script:State -Existing $script:State.repositoryTransfer }
Invoke-Step 'approve' { Invoke-RepositoryTransferDecision -State $script:State -Existing $script:State.repositoryTransfer -Approve $true }
Add-ColleagueVersion "Catalog.$catalog" "Catalogs\$catalog\Ext\ObjectModule.bsl" 'first'
Invoke-Step 'apply' { Invoke-RepositoryTransferApply -State $script:State -Existing $script:State.repositoryTransfer }
Add-ColleagueVersion 'CommonModule.ITLСерверныйОбщийМодуль' 'CommonModules\ITLСерверныйОбщийМодуль\Ext\Module.bsl' 'second'
Invoke-Step 'commit' { Invoke-RepositoryTransferCommit -State $script:State -Existing $script:State.repositoryTransfer }
$version = [int]$script:State.repositoryTransfer.committedVersion
$results['committedVersion'] = $version
$results['proof'] = [string](Get-RepositoryTransferValue -Record $script:State.repositoryTransfer -Name 'commitProof' -Default 'сверка с сервером')
$results['infobaseEqualsVersion'] = (Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $work 'final.txt')).empty
$results['history'] = @(Get-RepositoryTransferVersions -From ($results.start + 1) -WorkRoot $work | ForEach-Object { "$($_.version) $($_.user): $(@($_.added) + @($_.changed) + @($_.deleted) -join ', ')" })
$results['versionComparisons'] = @(Get-ChildItem -LiteralPath $work -Filter 'repository-*-vs-*' -File).Count
$json = $results | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText((Join-Path $StandRoot 'transfer-result.json'), $json, [Text.UTF8Encoding]::new($false))
$json
if ($results.apply.stage -ne 'smoke-passed' -or $results.commit.stage -ne 'committed' -or $version -ne $results.start + 3 -or -not $results.infobaseEqualsVersion -or $results.versionComparisons) { exit 1 }
