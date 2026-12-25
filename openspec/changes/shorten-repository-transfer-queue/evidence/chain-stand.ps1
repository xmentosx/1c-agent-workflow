# Два переноса подряд настоящими командами 1С и Git: вторая ветка собрана на одобренном, ещё не помещённом результате первой.
# Обе меняют один общий модуль и корень конфигурации и добавляют по модулю. Подменены результат проверок ветки,
# слияние командой refresh-dev-branch (выполняется git merge той же цели) и Sync-Master (выгрузка подключённой ИБ и коммит).
param([Parameter(Mandatory = $true)][string]$StandRoot, [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe')
$ErrorActionPreference = 'Stop'
$StandRoot = [IO.Path]::GetFullPath($StandRoot)
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$env:ITL_REPOSITORY_TRANSFER_PLATFORM = $Platform
$env:ITL_REPOSITORY_TRANSFER_STAND = Join-Path $StandRoot 'стенд с хранилищем'
$env:ITL_PORT_REGISTRY_HOME = Join-Path $StandRoot 'реестр'
$library = Join-Path $repoRoot 'openspec\changes\add-configuration-repository-transfer\evidence\stand'
. (Join-Path $library 'stand-lib.ps1')
if (-not (Test-Path -LiteralPath (Join-Path $Root 'ИБ коллеги'))) { & (Join-Path $library '01-build.ps1') }
$stand = $Root
$dev = Join-Path $stand 'ИБ разработчика'
$colleague = Join-Path $stand 'ИБ коллеги'
$bom = [Text.UTF8Encoding]::new($true)
$helper = Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1'
$project = Join-Path $StandRoot 'цепь'
$main = Join-Path $project 'main'
$roots = @{ 'one' = (Join-Path $project 'в 1'); 'two' = (Join-Path $project 'в 2') }
$shared = 'src\cf\CommonModules\ITLСерверныйОбщийМодуль\Ext\Module.bsl'
$catalog = 'ITLСправочникСДлиннымКириллическимИменемДляПроверкиБюджетаПутей'
$log = [ordered]@{}

function Invoke-Checked([string]$Ib, [string[]]$Arguments, [string]$Label) {
    $r = Invoke-1C -Ib $Ib -Arguments $Arguments -Label $Label
    if ($r.exit -ne 0) { throw (Show-1C $r) }
}
function Invoke-StandGit([string]$Path, [string[]]$Arguments, [switch]$AllowConflict) {
    $ErrorActionPreference = 'Continue'
    $output = @(& git.exe -C $Path -c core.quotepath=false -c user.name=Stand -c user.email=stand@example.com @Arguments 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0 -and -not $AllowConflict) { throw "git $($Arguments -join ' '): $($output -join "`n")" }
    return ($output -join "`n").Trim()
}
function Edit([string]$Path, [scriptblock]$Change) {
    $before = [IO.File]::ReadAllText($Path)
    $after = & $Change $before
    if ($after -ceq $before) { throw "not changed: $Path" }
    [IO.File]::WriteAllText($Path, $after, $bom)
}
function Add-Module([string]$Path, [string]$Name) {
    $cf = Join-Path $Path 'src\cf'
    $text = [IO.File]::ReadAllText((Join-Path $cf 'CommonModules\ITLСерверныйОбщийМодуль.xml')).Replace('ITLСерверныйОбщийМодуль', $Name)
    [IO.File]::WriteAllText((Join-Path $cf "CommonModules\$Name.xml"), [regex]::Replace($text, 'uuid="[0-9a-f-]+"', 'uuid="' + [guid]::NewGuid() + '"'), $bom)
    New-Item -ItemType Directory -Force -Path (Join-Path $cf "CommonModules\$Name\Ext") | Out-Null
    [IO.File]::WriteAllText((Join-Path $cf "CommonModules\$Name\Ext\Module.bsl"), "// $Name`r`n", $bom)
    Edit (Join-Path $cf 'Configuration.xml') { param($t) $t.Replace("<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n", "<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n`t`t`t<CommonModule>$Name</CommonModule>`r`n") }
}
function Build-Branch([string]$Name) {
    $ib = Join-Path $roots[$Name] '.agent-1c\ib'
    if (Test-Path -LiteralPath $ib) { Remove-Item -LiteralPath $ib -Recurse -Force }
    Invoke-1C -Mode 'CREATEINFOBASE' -Ib $ib -Arguments @() -Label "$Name-create" | Out-Null
    Invoke-Checked $ib @('/LoadConfigFromFiles', (Join-Path $roots[$Name] 'src\cf'), '/UpdateDBCfg') "$Name-load"
    Invoke-Checked $ib @('/DumpCfg', (Join-Path $roots[$Name] '.agent-1c\result.cf')) "$Name-cf"
}
function Save-State([string]$Name, [hashtable]$Values) {
    $path = Join-Path $roots[$Name] ".agent-1c\dev-branches\$Name.json"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [IO.File]::WriteAllText($path, ($Values | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}

function Invoke-Branch([string]$Name, [scriptblock]$Body) {
    # Настоящий помощник в каталоге одной ветки.
    foreach ($key in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY', 'REPOSITORY_PATH', 'REPOSITORY_USER', 'PLATFORM_PATH')) { [Environment]::SetEnvironmentVariable($key, $null, 'Process') }
    & {
        . $helper -ProjectRoot $roots[$Name] -Action help *> $null
        Set-StrictMode -Version Latest
        $DevBranchName = $Name; $RepositoryTransferMode = 'auto'; $RepositoryTransferDecidedBy = 'agent'; $RepositoryTransferAsIs = $false
        $RepositoryTransferSmoke = 'passed'; $RepositoryTransferComment = "Стенд: $Name"; $RefreshFromTransferQueue = $false
        function Get-InfoBaseKind { 'file' }
        function New-RepositoryConnectionArgs { @('/ConfigurationRepositoryF', (Join-Path $stand 'Хранилище конфигурации'), '/ConfigurationRepositoryN', 'Разработчик', '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument '')) }
        function Get-RepositoryReviewModules { @() }
        function Assert-RepositoryTransferMasterCurrent { }
        function Write-AndSetRunUserReport { param($Lines) $script:Report = ($Lines -join "`n") }
        function Get-RepositoryTransferCheckedResult {
            $cf = Join-Path $script:ProjectRoot '.agent-1c\result.cf'
            [pscustomobject]@{ cfPath = $cf; sha256 = (Get-FileHash -LiteralPath $cf -Algorithm SHA256).Hash; manifestPath = 'стенд'; head = (Get-CurrentCommit); decision = 'fresh-passed'; verification = [pscustomobject]@{ effectiveStatus = 'passed'; acceptanceRemaining = @() } }
        }
        function Sync-Master {
            Invoke-Checked $dev @('/DumpConfigToFiles', (Join-Path $main 'src\cf'), '-update', '-force') 'master-dump'
            Invoke-StandGit $main @('add', '-A', '--', 'src/cf') | Out-Null
            Invoke-StandGit $main @('commit', '-q', '-m', 'Sync master') | Out-Null
        }
        . $Body
    }
}
function Step([string]$Branch, [string]$Step) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $log["$Branch $Step"] = Invoke-Branch $Branch {
        $RepositoryTransferStep = $Step
        $turn = Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer'
        Invoke-RepositoryTransfer | Out-Null
        $record = (Read-DevBranchState -Name $DevBranchName).repositoryTransfer
        [ordered]@{ stage = $record.stage; turn = $turn; baseVersion = $record.baseVersion; sourceVersion = $record.sourceVersion; committedVersion = (Get-RepositoryTransferValue -Record $record -Name 'committedVersion'); seconds = [int]$clock.Elapsed.TotalSeconds }
    }
}

# Проект: master равен последней версии хранилища, две ветки от одного коммита.
if (Test-Path -LiteralPath $project) { throw "Удалите каталог прошлого прогона: $project" }
New-Item -ItemType Directory -Force -Path $main | Out-Null
Invoke-StandGit $main @('init', '-q', '-b', 'master') | Out-Null
Invoke-StandGit $main @('config', 'core.longpaths', 'true') | Out-Null
[IO.File]::WriteAllText((Join-Path $main '.gitattributes'), "src/cf/** -text`n")
[IO.File]::WriteAllText((Join-Path $main '.gitignore'), ".agent-1c/`n.dev.env`n")
Invoke-Checked $dev ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryUpdateCfg', '-force', '/UpdateDBCfg')) 'dev-update'
Invoke-Checked $dev @('/DumpConfigToFiles', (Join-Path $main 'src\cf')) 'main-dump'
Invoke-StandGit $main @('add', '--', '.') | Out-Null
Invoke-StandGit $main @('commit', '-q', '-m', 'master') | Out-Null
$settings = "SOURCE_INFOBASE_PATH=$dev`r`nSOURCE_USES_REPOSITORY=true`r`nREPOSITORY_PATH=$(Join-Path $stand 'Хранилище конфигурации')`r`nREPOSITORY_USER=Разработчик`r`nPLATFORM_PATH=$Platform`r`n"
[IO.File]::WriteAllText((Join-Path $main '.dev.env'), $settings, $bom)
$states = @{}
foreach ($name in 'one', 'two') {
    Invoke-StandGit $main @('worktree', 'add', '-q', '-b', "itldev/$name", $roots[$name]) | Out-Null
    [IO.File]::WriteAllText((Join-Path $roots[$name] '.dev.env'), $settings, $bom)
    $states[$name] = @{ devBranchName = $name; safeDevBranchName = $name; devBranch = "itldev/$name"; devBranchKind = 'configuration'; worktreePath = $roots[$name]; initializationStatus = 'ready'; infoBaseKind = 'file'; devBranchInfoBasePath = (Join-Path $roots[$name] '.agent-1c\ib') }
    Save-State $name $states[$name]
    # Обе ветки меняют конец одного модуля и корень.
    Edit (Join-Path $roots[$name] $shared) { param($t) $t.TrimEnd() + "`r`n`r`n// Обработчик $name`r`n" }
    Add-Module $roots[$name] "ITLМодуль_$name"
    Edit (Join-Path $roots[$name] 'src\cf\Configuration.xml') { param($t) [regex]::Replace($t, '<Version>[^<]*</Version>', '<Version>1.0.0.12</Version>') }
    Invoke-StandGit $roots[$name] @('add', '--', '.') | Out-Null
    Invoke-StandGit $roots[$name] @('commit', '-q', '-m', $name) | Out-Null
}

Build-Branch 'one'
Step 'one' 'prepare'; Step 'one' 'approve'; Step 'one' 'smoke'

# Обновление второй ветки на результат первой: цель и правила настоящие.
$chain = Invoke-Branch 'two' {
    $RefreshFromTransferQueue = $true
    if (Test-RepositoryTransferTurnRequired -RequestedAction 'refresh-dev-branch') { throw 'the refresh would wait for the connected infobase' }
    New-RepositoryTransferChain -Peer (Get-RepositoryTransferChainCandidate -State (Read-DevBranchState -Name 'two')) -MasterCommit (Get-RepositoryTransferGitLine rev-parse master)
}
Invoke-StandGit $roots['two'] @('merge', '--no-ff', '--no-edit', $chain.commit) -AllowConflict | Out-Null
$log['conflicts'] = Invoke-StandGit $roots['two'] @('diff', '--name-only', '--diff-filter=U')
Invoke-Branch 'two' { Resolve-ConfigurationRootMergeConflicts }
$log['conflictsAfterRoot'] = Invoke-StandGit $roots['two'] @('diff', '--name-only', '--diff-filter=U')
# Решение агента: оба обработчика, следующий номер версии после основы.
Invoke-StandGit $roots['two'] @('checkout', '--theirs', '--', $shared.Replace('\', '/')) | Out-Null
Edit (Join-Path $roots['two'] $shared) { param($t) $t.TrimEnd() + "`r`n`r`n// Обработчик two`r`n" }
Edit (Join-Path $roots['two'] 'src\cf\Configuration.xml') { param($t) $t.Replace('<Version>1.0.0.12</Version>', '<Version>1.0.0.13</Version>') }
Invoke-StandGit $roots['two'] @('add', '--', '.') | Out-Null
Invoke-StandGit $roots['two'] @('commit', '-q', '-m', 'refresh onto one') | Out-Null
Invoke-Branch 'two' {
    $state = Read-DevBranchState -Name 'two'
    $at = (Get-Date).ToString('o')
    Update-DevBranchState -State $state -Updates @{ refreshChain = $chain; lastRefreshAt = $at; lastRefreshMasterCommit = $chain.commit; resultTransferBaseline = (New-DevBranchResultTransferBaseline -State $state -Operation 'refresh-dev-branch' -BaseCommit $chain.commit -CompletedAt $at) }
}
Build-Branch 'two'

# Первая ветка занимает подключённую ИБ; вторая в это время проходит сравнение, одобрение и сценарий.
$locks = Write-ObjectList (Join-Path $stand 'захват первой.xml') @('CommonModule.ITLСерверныйОбщийМодуль')
Invoke-Checked $dev ((Repo-Args 'Разработчик') + @('/ConfigurationRepositoryLock', '-Objects', $locks)) 'one-lock'
Step 'one' 'apply'
Step 'two' 'prepare'; Step 'two' 'approve'; Step 'two' 'smoke'
$log['twoScope'] = @((Get-Content -LiteralPath (Join-Path $roots['two'] '.agent-1c\dev-branches\two.json') -Raw -Encoding utf8 | ConvertFrom-Json).repositoryTransfer.objects)
Step 'one' 'commit'; Step 'one' 'update-master'

# Чужая непересекающаяся версия между двумя переносами.
$foreign = Join-Path $stand 'правка коллеги'
if (Test-Path -LiteralPath $foreign) { Remove-Item -LiteralPath $foreign -Recurse -Force }
$list = Write-ObjectList (Join-Path $stand 'захват коллеги.xml') @("Catalog.$catalog")
Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryUpdateCfg', '-force', '/UpdateDBCfg')) 'foreign-update'
Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryLock', '-Objects', $list)) 'foreign-lock'
Invoke-Checked $colleague @('/DumpConfigToFiles', $foreign) 'foreign-dump'
$file = Join-Path $foreign "Catalogs\$catalog\Ext\ObjectModule.bsl"
[IO.File]::AppendAllText($file, "`r`n// Правка коллеги $(Get-Date -Format o)`r`n", $utf8)
[IO.File]::WriteAllLines((Join-Path $stand 'файлы коллеги.txt'), @($file), $bom)
Invoke-Checked $colleague @('/LoadConfigFromFiles', $foreign, '-listFile', (Join-Path $stand 'файлы коллеги.txt'), '-Format', 'Hierarchical', '/UpdateDBCfg') 'foreign-load'
Invoke-Checked $colleague ((Repo-Args 'Коллега') + @('/ConfigurationRepositoryCommit', '-Objects', $list, '-comment', 'Коллега')) 'foreign-commit'

Step 'two' 'apply'; Step 'two' 'commit'; Step 'two' 'update-master'

$log['result'] = Invoke-Branch 'two' {
    $state = Read-DevBranchState -Name 'two'
    $work = Get-RepositoryTransferWorkRoot -State $state
    $record = $state.repositoryTransfer
    $master = Get-RepositoryTransferGitLine rev-parse master
    $target = Get-RepositoryTransferRefreshTarget -State $state -TargetCommit $master
    Invoke-StandGit $roots['two'] @('merge', '-q', '--no-ff', '--no-edit', $target) | Out-Null
    [ordered]@{
        history = @(Get-RepositoryTransferVersions -From ([int]$chain.baseVersion + 1) -WorkRoot $work | ForEach-Object { "$($_.version) $($_.user): $(@($_.added) + @($_.changed) + @($_.deleted) -join ', ')" })
        predecessorVersions = @(Get-RepositoryTransferValue -Record $record.predecessor -Name 'versions' -Default @())
        predecessorComparisons = @(Get-ChildItem -LiteralPath $work -Filter 'predecessor-vs-*' -File).Count
        versionComparisons = @(Get-ChildItem -LiteralPath $work -Filter 'repository-*-vs-*' -File).Count
        versionAgainstCf = @((Invoke-RepositoryTransferCompare -FirstVersion ([int]$record.committedVersion) -SecondFile ([string]$record.cfPath) -ReportPath (Join-Path $work 'final-cf.txt')).changes | ForEach-Object { $_.name })
        nextRefreshEqualsMaster = (Test-RepositoryTransferSameSources -From $master -To HEAD)
        chainEnded = ($null -eq (Get-RepositoryTransferChain -State $state))
    }
}
$json = $log | ConvertTo-Json -Depth 6
[IO.File]::WriteAllText((Join-Path $StandRoot 'chain-result.json'), $json, [Text.UTF8Encoding]::new($false))
$json
$result = $log['result']
if ($log['two prepare'].turn -or $log['two commit'].stage -ne 'committed' -or $log['two commit'].committedVersion -ne [int]$chain.baseVersion + 3 -or $result.predecessorComparisons -or -not $result.nextRefreshEqualsMaster -or -not $result.chainEnded -or
    @($result.versionAgainstCf | Where-Object { $_ -notlike "Справочник.$catalog*" }).Count) { exit 1 }
