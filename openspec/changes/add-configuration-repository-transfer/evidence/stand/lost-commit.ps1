# Lost answer of /ConfigurationRepositoryCommit for the main configuration.
# Disposable stand; every 1C launch goes through the package guard. The only process
# stopped here is the Designer started by this script. Repository passwords are empty.
param(
    [Parameter(Mandatory = $true)][ValidateSet('build', 'prepare', 'kill', 'lost', 'history', 'state', 'reconcile', 'unlock', 'unlock-force', 'colleague-lock', 'colleague-commit', 'again', 'owners', 'updatedb')][string]$Part,
    [string]$Tag = 'к1', [int]$DelayMs = 0, [switch]$OnWrite, [int]$Phase = 0, [switch]$Root1C, [string]$Stand = 'stand-lost1',
    [string]$Platform = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe'
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..\..'))
$utf8 = [Text.UTF8Encoding]::new($false); $bom = [Text.UTF8Encoding]::new($true)
[Console]::OutputEncoding = $utf8
$StandRoot = Join-Path $repoRoot "build\agent-artifacts\main-commit-lock\tmp\$Stand\стенд потери ответа"
$work = Join-Path $StandRoot 'работа'; $project = Join-Path $StandRoot "проект\$Part"
New-Item -ItemType Directory -Force -Path $work, $project | Out-Null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
$ErrorActionPreference = 'Stop'
$StandDev = Join-Path $StandRoot 'ИБ разработчика'; $StandCol = Join-Path $StandRoot 'ИБ коллеги'
$StandRepo = Join-Path $StandRoot 'Хранилище конфигурации'; $StandUser = 'Разработчик'
$recordPath = Join-Path $StandRoot "запись-$Tag.json"

function Get-PlatformPath { $Platform }
function Get-SourceInfoBasePath { $StandDev }
function Get-InfoBaseKind { 'file' }
function Get-RepositoryPath { $StandRepo }
function New-RepositoryConnectionArgs { @('/ConfigurationRepositoryF', $StandRepo, '/ConfigurationRepositoryN', $StandUser, '/ConfigurationRepositoryP', (ConvertTo-NativeEmptyStringArgument '')) }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) switch ($Name) { 'REPOSITORY_USER' { $StandUser } 'IB_USER' { '' } 'IB_PASSWORD' { '' } 'DESIGNER_DUMP_STABILITY_SECONDS' { '1' } default { $Default } } }
# The transfer record lives in a stand file instead of the branch state.
function Get-RepositoryTransferWorkRoot { $work }
function Read-DevBranchState { $null }
function Save-RepositoryTransferRecord { param($State, $Record) [IO.File]::WriteAllText($recordPath, ($Record | ConvertTo-Json -Depth 6), $utf8) }
function Write-RepositoryTransferReport { param([string]$Title, $Record) "    отчёт: $Title; этап $($Record['stage'])" | Out-Host }
function Set-RunStage { param([string]$Stage, [string]$Detail) }
function Set-RunFailureContext { param([string]$Category, [string]$RequiredAction) "    действие: $RequiredAction" | Out-Host }

# Log every native launch with its exit code, including the launches made by the transfer itself.
$packageDesigner = ${function:Invoke-DesignerAttempt}
function Invoke-DesignerAttempt {
    param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs, [string]$User, [string]$Password, [object]$NativeEffectContract = $null, [object]$RestorationDuty = $null)
    $sw = [Diagnostics.Stopwatch]::StartNew(); $exit = 0; $failure = $null
    try { $result = & $packageDesigner -InfoBasePath $InfoBasePath -InfoBaseKind $InfoBaseKind -DesignerArgs $DesignerArgs -User $User -Password $Password 6> $null }
    catch { $failure = $_; $data = $_.Exception.Data['ItlDesignerBatchResult']; $exit = if ($null -ne $data) { $data.exitCode } else { "guard: $($_.Exception.Message)" } }
    $log = if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath)) { ([IO.File]::ReadAllText($script:LastLogPath, $utf8)).Trim() } else { '<нет журнала>' }
    $command = (($DesignerArgs | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' ').Replace($StandRoot, '<стенд>')
    $command = ($command -replace '/ConfigurationRepositoryF .*? /ConfigurationRepositoryN (\S+) /ConfigurationRepositoryP \s*', '[R:$1] ').Replace($repoRoot, '<репозиторий>')
    $row = [ordered]@{ part = $Part; tag = $Tag; base = (Split-Path -Leaf $InfoBasePath); command = $command; exit = $exit; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); log = $log.Replace($StandRoot, '<стенд>') }
    $script:LastRow = [pscustomobject]$row
    [IO.File]::AppendAllText((Join-Path $StandRoot "results-$PID.jsonl"), (($row | ConvertTo-Json -Compress) + "`n"), $utf8)
    "[$($row.base)] exit=$exit t=$($row.seconds)s $command`n    " + ($row.log -replace "`r?`n", "`n    ") | Out-Host
    if ($failure) { throw $failure }
    return $result
}
function Op([string]$Base, [string[]]$A, [string]$As = 'Разработчик', [switch]$Repository) {
    $script:StandUser = $As
    try { Invoke-Designer -InfoBasePath $Base -InfoBaseKind file -DesignerArgs $(if ($Repository) { (New-RepositoryConnectionArgs) + $A } else { $A }) | Out-Null; $true } catch { $false } finally { $script:StandUser = 'Разработчик' }
}
function New-Base([string]$Path) {
    New-Item -ItemType Directory -Force -Path $Path | Out-Null
    $a = @('CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $Path), '/DisableStartupDialogs', '/Out', (Join-Path $StandRoot 'create.log'))
    $r = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind file -InfoBasePath $Path -RequiredSessions 1 -Purpose 'stand-create' -ScriptBlock {
        Invoke-NativeProcessAndWaitResult -FilePath $Platform -Arguments $a -OneCCreateInfoBaseSyntax -TimeoutSeconds 300 }
    "[create] $(Split-Path -Leaf $Path) exit=$($r.exitCode)" | Out-Host
}
function List([string]$Name, [string[]]$Objects, [switch]$IncludeRoot) {
    Write-RepositoryTransferObjectList -Objects $Objects -IncludeRoot ([bool]$IncludeRoot) -Path (Join-Path $work "$Name.xml")
}
function Read-Record { ConvertTo-RepositoryTransferHashtable ([IO.File]::ReadAllText($recordPath, $utf8) | ConvertFrom-Json) }

$task = 'ОбщийМодуль.ITLСерверныйОбщийМодуль'          # transferred object
$other = 'ОбщийМодуль.ОбновлениеИнформационнойБазы'    # captured by the author before the transfer, out of scope
$added = "ОбщийМодуль.ITLНовый_$Tag"                   # new object, needs the configuration root

function Show-Owners {
    # Try each lock as the colleague; a lock that succeeds is returned immediately.
    foreach ($pair in @(@('состав', $task), @('вне состава', $other), @('корень', ''))) {
        $list = if ($pair[1]) { List "владелец-$($pair[0])" @($pair[1]) } else { List 'владелец-корень' @() -IncludeRoot }
        $free = Op $StandCol @('/ConfigurationRepositoryLock', '-Objects', $list) -As 'Коллега' -Repository
        if ($free) { Op $StandCol @('/ConfigurationRepositoryUnLock', '-Objects', $list) -As 'Коллега' -Repository | Out-Null }
        "    ==> $($pair[0]): $(if ($free) { 'коллега захватил' } else { 'коллега НЕ захватил' })" | Out-Host
    }
}
function Show-State([switch]$HistoryOnly) {
    $versions = @(Get-RepositoryTransferVersions -From 1 -WorkRoot $work)
    foreach ($v in $versions) { "    v$($v.version) $($v.user) '$($v.comment)' +[$($v.added -join ', ')] *[$($v.changed -join ', ')]" | Out-Host }
    if ($HistoryOnly) { return }
    $latest = [int]($versions | Measure-Object version -Maximum).Maximum
    "    ==> версия $latest равна основной конфигурации: $((Invoke-RepositoryTransferCompare -FirstVersion $latest -ReportPath (Join-Path $work 'state.txt')).empty)" | Out-Host
    $db = Join-Path $work 'db-main.txt'; if (Test-Path -LiteralPath $db) { Remove-Item -LiteralPath $db }
    Op $StandDev @('/CompareCfg', '-FirstConfigurationType', 'DBConfiguration', '-SecondConfigurationType', 'MainConfiguration', '-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $db) | Out-Null
    "    ==> конфигурация БД равна основной: $((ConvertFrom-RepositoryTransferCompareReport -Text ([IO.File]::ReadAllText($db, [Text.Encoding]::Unicode))).empty)" | Out-Host
}

function Invoke-LostCommit([int]$DelayMs) {
    $record = Read-Record
    $list = Write-RepositoryTransferObjectList -Objects @($record['objects']) -FullObjects @($record['commitFullObjects']) -IncludeRoot ([bool]$record['rootRequired']) -Path (Join-Path $work 'commit-objects.xml')
    # The guard admits the launch; the watcher ends this exact Designer, matched by the unique stand path and comment.
    $watch = Start-Job -ArgumentList ([string]$record['commitComment']), $StandDev, $DelayMs, ([bool]$OnWrite), $StandRepo, $Phase -ScriptBlock {
        param($comment, $base, $delay, $onWrite, $repo, $phase)
        $db = Join-Path $repo '1cv8ddb.1CD'
        # Content digest: the file time lags behind the actual writes.
        $sha = [Security.Cryptography.SHA1]::Create(); $script:seen = ''
        $stamp = {
            try {
                $s = [IO.FileStream]::new($db, 'Open', 'Read', 'ReadWrite, Delete', 65536)
                try { $script:seen = [BitConverter]::ToString($sha.ComputeHash($s)) } finally { $s.Dispose() }
            } catch { }
            $script:seen
        }
        $before = & $stamp; $limit = (Get-Date).AddSeconds(90); 'ready'
        while ((Get-Date) -lt $limit) {
            $hit = @(Get-CimInstance Win32_Process -Filter "Name='1cv8.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($comment) -and $_.CommandLine.Contains($base) -and $_.CommandLine.Contains('/ConfigurationRepositoryCommit') })
            if ($hit.Count) {
                $process = Get-Process -Id $hit[0].ProcessId
                $changed = $false
                if ($onWrite) { while (-not $process.HasExited -and (Get-Date) -lt $limit) { if ((& $stamp) -cne $before) { $changed = $true; break } } }
                # Record later writes until the delay ends: they show which phase was interrupted.
                $clock = [Diagnostics.Stopwatch]::StartNew(); $last = & $stamp; $writes = @()
                while ($clock.ElapsedMilliseconds -lt $delay -and -not $process.HasExited) { $now = & $stamp; if ($now -cne $last) { $last = $now; $writes += $clock.ElapsedMilliseconds; if ($phase -and $writes.Count -ge $phase) { break } } }
                $age = [int]((Get-Date) - $hit[0].CreationDate).TotalMilliseconds
                try { $process.Kill(); return "killed pid=$($hit[0].ProcessId) after $age ms, repository changed=$changed, later writes (ms): $($writes -join ',')" } catch { return "already finished at $age ms, repository changed=$changed, later writes (ms): $($writes -join ',')" }
            }
            Start-Sleep -Milliseconds 30
        }
        'process not seen'
    }
    while (-not @(Receive-Job $watch -Keep).Count -and $watch.State -ne 'Failed') { Start-Sleep -Milliseconds 100 }
    Op $StandDev @('/ConfigurationRepositoryCommit', '-Objects', $list, '-comment', [string]$record['commitComment']) -Repository
    "    watcher: $(@(Receive-Job $watch -Wait -AutoRemoveJob)[-1])" | Out-Host
}

switch ($Part) {
    'build' {
        New-Base $StandDev; New-Base $StandCol
        Op $StandDev @('/LoadConfigFromFiles', (Join-Path $repoRoot 'tests\fixtures\gate-stand\cf'), '/UpdateDBCfg')
        Op $StandDev @('/ConfigurationRepositoryCreate', '-AllowConfigurationChanges', '-ChangesAllowedRule', 'ObjectIsEditableSupportEnabled', '-ChangesNotRecommendedRule', 'ObjectIsEditableSupportEnabled') -Repository
        Op $StandDev @('/ConfigurationRepositoryAddUser', '-User', 'Коллега', '-Pwd', (ConvertTo-NativeEmptyStringArgument ''), '-Rights', 'LockObjects') -Repository
        Op $StandCol @('/ConfigurationRepositoryBindCfg', '-forceBindAlreadyBindedUser', '-forceReplaceCfg', '/UpdateDBCfg') -As 'Коллега' -Repository
    }
    'prepare' {
        # The state left by the transfer after apply and smoke: loaded, database updated, not committed.
        $latest = Get-RepositoryTransferLatestVersion -WorkRoot $work
        Op $StandDev @('/ConfigurationRepositoryLock', '-Objects', (List "захват-$Tag" @($task, $other) -IncludeRoot:$Root1C)) -Repository
        $src = Join-Path $StandRoot "ветка-$Tag"
        Op $StandDev @('/DumpConfigToFiles', $src, '-Format', 'Hierarchical')
        $module = Join-Path $src 'CommonModules\ITLСерверныйОбщийМодуль\Ext\Module.bsl'
        [IO.File]::WriteAllText($module, "Функция ПроверочноеЗначение() Экспорт`r`n`r`n`tВозврат `"$Tag`";`r`n`r`nКонецФункции`r`n", $bom)
        $files = @($module); $objects = @($task); $full = @()
        if ($Root1C) {
            $cfg = Join-Path $src 'Configuration.xml'; $name = "ITLНовый_$Tag"
            $line = "`t`t`t<CommonModule>ITLСерверныйОбщийМодуль</CommonModule>`r`n"
            $text = [IO.File]::ReadAllText($cfg); if (-not $text.Contains($line)) { throw 'root list not found' }
            [IO.File]::WriteAllText($cfg, $text.Replace($line, "$line`t`t`t<CommonModule>$name</CommonModule>`r`n"), $bom)
            $xml = [IO.File]::ReadAllText((Join-Path $src 'CommonModules\ITLСерверныйОбщийМодуль.xml')).Replace('ITLСерверныйОбщийМодуль', $name)
            $xml = [regex]::Replace($xml, 'uuid="[0-9a-f-]+"', "uuid=`"$([guid]::NewGuid())`"")
            [IO.File]::WriteAllText((Join-Path $src "CommonModules\$name.xml"), $xml, $bom)
            $newModule = Join-Path $src "CommonModules\$name\Ext\Module.bsl"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $newModule) | Out-Null
            [IO.File]::WriteAllText($newModule, "Функция Новое() Экспорт`r`n`r`n`tВозврат 1;`r`n`r`nКонецФункции`r`n", $bom)
            $files += @((Join-Path $src "CommonModules\$name.xml"), $newModule, $cfg); $objects += $added; $full = @($added)
        }
        $list = Join-Path $work "файлы-$Tag.txt"; [IO.File]::WriteAllLines($list, [string[]]$files, $bom)
        Op $StandDev @('/LoadConfigFromFiles', $src, '-listFile', $list, '-partial', '-Format', 'Hierarchical') -Repository:$Root1C
        Op $StandDev @('/UpdateDBCfg')
        $cf = Join-Path $StandRoot "ветка-$Tag.cf"
        Op $StandDev @('/DumpCfg', $cf)
        Save-RepositoryTransferRecord $null ([ordered]@{ mode = 'review'; stage = 'committing'; baseVersion = $latest; sourceVersion = $latest; attempt = 1; cfCopyPath = $cf
            objects = $objects; fullObjects = $full; commitFullObjects = $full; rootRequired = [bool]$Root1C; asIs = $true; commitComment = "Потерянный ответ $Tag" })
    }
    'kill' { Invoke-LostCommit $DelayMs }
    'lost' {
        # The version appears before the captures are released, a few milliseconds apart.
        # Restore one snapshot and stop at different moments. The history report of the
        # author's infobase names captures that the repository has already released.
        $OnWrite = $true
        $parts = @('ИБ разработчика', 'Хранилище конфигурации'); $snapshot = Join-Path $StandRoot "снимок-$Tag"
        if (-not (Test-Path -LiteralPath $snapshot)) { foreach ($n in $parts) { Copy-Item -LiteralPath (Join-Path $StandRoot $n) -Destination (Join-Path $snapshot $n) -Recurse } }
        foreach ($attempt in 1..12) {
            foreach ($n in $parts) { Remove-Item -LiteralPath (Join-Path $StandRoot $n) -Recurse -Force; Copy-Item -LiteralPath (Join-Path $snapshot $n) -Destination (Join-Path $StandRoot $n) -Recurse }
            $Phase, $delay = @(@(0, 34), @(1, 2000), @(0, 40), @(0, 28), @(2, 2000), @(0, 46))[($attempt - 1) % 6]
            "  попытка $attempt, $(if ($Phase) { "обрыв после записи $($Phase + 1)" } else { "обрыв через $delay мс после первой записи" })" | Out-Host
            Invoke-LostCommit $delay | Out-Null
            if ($script:LastRow.log -match 'успешно завершено') { continue }
            $record = Read-Record
            $found = @(Find-RepositoryTransferCommittedVersion -Record $record -WorkRoot $work).Count
            if ($found -and $script:LastRow.log -notmatch 'незахваченные в хранилище') { "    ==> версия создана, помещение оборвано до снятия захватов (попытка $attempt)" | Out-Host; break }
        }
    }
    'history' { Show-State -HistoryOnly }
    'state' { Show-State }
    'owners' { Show-Owners }
    'updatedb' { Op $StandDev @('/UpdateDBCfg') }
    # The package transfer resumed at stage committing, exactly as `-RepositoryTransferStep commit` does.
    'reconcile' {
        try { Invoke-RepositoryTransferCommit -State $null -Existing (Read-Record) } catch { "    ОШИБКА: $($_.Exception.Message)" | Out-Host }
        $record = Read-Record; "    ==> этап $($record['stage']), версия $($record['committedVersion'])" | Out-Host
    }
    { $_ -in 'unlock', 'unlock-force' } {
        $record = Read-Record
        $list = Write-RepositoryTransferObjectList -Objects @($record['objects']) -FullObjects @($record['commitFullObjects']) -IncludeRoot ([bool]$record['rootRequired']) -Path (Join-Path $work 'unlock.xml')
        Op $StandDev (@('/ConfigurationRepositoryUnLock', '-Objects', $list) + @(if ($Part -eq 'unlock-force') { '-force' })) -Repository
    }
    'again' {
        $record = Read-Record
        Op $StandDev @('/ConfigurationRepositoryCommit', '-Objects', (Join-Path $work 'commit-objects.xml'), '-comment', [string]$record['commitComment']) -Repository
    }
    # A normal release followed by the colleague's own capture or newer version of the same object.
    'colleague-lock' { Op $StandCol @('/ConfigurationRepositoryLock', '-Objects', (List 'коллега' @($task))) -As 'Коллега' -Repository }
    'colleague-commit' {
        $src = Join-Path $StandRoot 'правка коллеги'; $module = Join-Path $src 'CommonModules\ITLСерверныйОбщийМодуль\Ext\Module.bsl'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $module) | Out-Null
        [IO.File]::WriteAllText($module, "Функция ПроверочноеЗначение() Экспорт`r`n`r`n`tВозврат `"коллега`";`r`n`r`nКонецФункции`r`n", $bom)
        $list = Join-Path $work 'файлы-коллеги.txt'; [IO.File]::WriteAllLines($list, [string[]]@($module), $bom)
        Op $StandCol @('/LoadConfigFromFiles', $src, '-listFile', $list, '-partial', '-Format', 'Hierarchical')
        Op $StandCol @('/ConfigurationRepositoryCommit', '-Objects', (List 'коллега' @($task)), '-comment', 'Правка коллеги') -As 'Коллега' -Repository
    }
}
