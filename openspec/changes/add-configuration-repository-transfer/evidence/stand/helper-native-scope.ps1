# Run after stand steps 01 through 04. Uses the real configuration repository
# and Designer, with the production Git/verification inputs supplied by the stand.
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$standRoot = $Root
$standPlatform = $Platform
$project = Join-Path $standRoot 'проект выборочного переноса'
New-Item -ItemType Directory -Force -Path $project | Out-Null
. (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $project -Action help *> $null

$script:StandDev = Join-Path $standRoot 'ИБ разработчика'
$script:StandRepo = Join-Path $standRoot 'Хранилище конфигурации'
$script:StandPlatform = $standPlatform
$work = Join-Path $standRoot 'работа выборочного переноса'
$source = Join-Path $standRoot 'ветка после refresh'
$cf = Join-Path $standRoot 'CF с посторонними отличиями.cf'
$modules = @('ITLСерверныйОбщийМодуль', 'ОбновлениеИнформационнойБазыСлужебный')
$objects = @($modules | ForEach-Object { "ОбщийМодуль.$_" })
$paths = @($modules | ForEach-Object { Join-Path $source "CommonModules/$_/Ext/Module.bsl" })
$excluded = 'Обработка.ITLОбработкаПроверкиОбработчиковФормы.Форма.ФормаПроверкиОбработчиковСДлиннымИменем'
New-Item -ItemType Directory -Force -Path $work | Out-Null

function Get-SourceInfoBasePath { $script:StandDev }
function Get-RepositoryPath { $script:StandRepo }
function Get-InfoBaseKind { 'file' }
function Get-PlatformPath { $script:StandPlatform }
function New-RepositoryConnectionArgs {
    @('/ConfigurationRepositoryF', $script:StandRepo, '/ConfigurationRepositoryN', 'Разработчик', '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument ''))
}
function Get-EnvValue {
    param([string]$Name, [object]$Default = $null)
    if ($Name -eq 'REPOSITORY_USER') { 'Разработчик' } elseif ($Name -in @('IB_USER', 'IB_PASSWORD')) { '' } else { $Default }
}
function Get-RepositoryTransferWorkRoot { $work }
function Get-RepositoryTransferCheckedResult {
    param($State, [switch]$AsIs)
    @{
        cfPath = $cf; sha256 = (Get-FileHash -LiteralPath $cf -Algorithm SHA256).Hash; head = 'stand'
        decision = 'fresh-passed'; manifestPath = ''
        verification = @{ effectiveStatus = 'passed'; acceptanceRemaining = @() }
    }
}
function Get-RepositoryTransferScope {
    $candidates = @(foreach ($module in $modules) {
        [pscustomobject]@{ name = "ОбщийМодуль.$module"; full = $false; relativePaths = @("CommonModules/$module/Ext/Module.bsl") }
    })
    @{ objects = $objects; fullObjects = @(); rootRequired = $false; exportPath = $source; candidates = $candidates; modulePaths = @{}; baseCommit = '' }
}
function Assert-RepositoryTransferMasterCurrent {}
function Save-RepositoryTransferRecord { param($State, $Record) $script:TransferRecord = $Record }
function Write-AndSetRunUserReport { param($Lines) $script:TransferReport = $Lines -join "`n" }

Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryUpdateCfg', '-force', '/UpdateDBCfg') | Out-Null
$lockList = Write-RepositoryTransferObjectList -Objects $objects -IncludeRoot $false -Path (Join-Path $work 'захваты.xml')
Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryLock', '-Objects', $lockList) | Out-Null
foreach ($path in $paths) { [IO.File]::AppendAllText($path, "`r`n// Правка задачи`r`n", [Text.UTF8Encoding]::new($true)) }
$build = Join-Path $standRoot 'ИБ сборки fresh'
foreach ($step in @(@('/LoadConfigFromFiles', $source), @('/DumpCfg', $cf))) {
    $result = Invoke-1C -Ib $build -Arguments $step -Label 'scoped-branch-cf'
    if ($result.exit -ne 0) { throw (Show-1C $result) }
}

$RepositoryTransferMode = 'review'
$RepositoryTransferAsIs = $true
Invoke-RepositoryTransferPrepare -State $null -Existing $null
if ($script:TransferRecord.excludedDifferences.Count -ne 1 -or $script:TransferRecord.excludedDifferences[0] -ne $excluded -or $script:TransferReport -notmatch 'Игнорировать отличия') {
    throw "Expected an actionable exclusion for $excluded.`n$script:TransferReport"
}
$expectedReport = Get-Content -LiteralPath $script:TransferRecord.totalReportPath -Raw
if ($expectedReport -notmatch 'Правка задачи' -or $expectedReport.Contains($excluded)) { throw $expectedReport }
$script:TransferReport

$RepositoryTransferDecidedBy = 'human'
Invoke-RepositoryTransferDecision -State $null -Existing $script:TransferRecord -Approve $true
Invoke-RepositoryTransferApply -State $null -Existing $script:TransferRecord
$RepositoryTransferComment = 'Стенд: выборочный перенос двух модулей'
Invoke-RepositoryTransferCommit -State $null -Existing $script:TransferRecord
if ($script:TransferRecord.stage -ne 'committed') { throw $script:TransferReport }
$version = [int]$script:TransferRecord.committedVersion
$history = @(Get-RepositoryTransferVersions -From $version -To $version -WorkRoot $work)
if ($history.Count -ne 1 -or $history[0].added -or $history[0].deleted -or (Compare-Object $objects $history[0].changed)) {
    throw "Unexpected repository version: $($history | ConvertTo-Json -Depth 4 -Compress)"
}
$preserved = Invoke-RepositoryTransferCompare -FirstVersion $script:TransferRecord.baseVersion -ReportPath (Join-Path $work 'изменения к исходной версии.txt')
if ((Split-RepositoryTransferCompare -Report $preserved -Scope $script:TransferRecord).excluded.Count) {
    throw "Unrelated configuration changed. See $($preserved.path)"
}
# A collateral change that makes the connected infobase equal to the full CF
# still fails the check against the repository outside the task.
$formList = Join-Path $standRoot 'объекты-формы.xml'
Invoke-RepositoryTransferDesigner -Repository -DesignerArgs @('/ConfigurationRepositoryLock', '-Objects', $formList) | Out-Null
$form = Join-Path $source 'DataProcessors/ITLОбработкаПроверкиОбработчиковФормы/Forms/ФормаПроверкиОбработчиковСДлиннымИменем/Ext'
$fileList = Join-Path $work 'побочная правка.txt'
[IO.File]::WriteAllLines($fileList, [string[]]@((Join-Path $form 'Form.xml'), (Join-Path $form 'Form/Module.bsl')), [Text.UTF8Encoding]::new($true))
Invoke-RepositoryTransferDesigner -DesignerArgs @('/LoadConfigFromFiles', $source, '-listFile', $fileList, '-Format', 'Hierarchical') | Out-Null
$collateral = Test-RepositoryTransferAppliedResult -Record $script:TransferRecord -ReportPath (Join-Path $work 'побочный эффект.txt')
if ($collateral.matches -or $excluded -notin $collateral.differences) { throw "Collateral change was not detected: $($collateral.path)" }

[ordered]@{
    base = $script:TransferRecord.baseVersion; committed = $version; changed = $history[0].changed
    excluded = $excluded; collateralBlocked = -not $collateral.matches
} | ConvertTo-Json
