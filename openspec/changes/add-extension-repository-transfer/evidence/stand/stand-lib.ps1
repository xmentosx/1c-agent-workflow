# Disposable stand for an extension with its own 1C repository. Every 1C launch goes
# through the package guard (Invoke-Designer / Invoke-WithOneCSessionAdmissionContext).
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..\..'))
$utf8 = [Text.UTF8Encoding]::new($false); $bom = [Text.UTF8Encoding]::new($true)
[Console]::OutputEncoding = $utf8
$StandId = if ($env:ITL_EXT_STAND_ID) { $env:ITL_EXT_STAND_ID } else { 'stand-ext1' }
$Root = Join-Path $repoRoot "build\agent-artifacts\ext-transfer\tmp\$StandId\стенд расширения"
$StandPlatform = if ($env:ITL_EXT_STAND_PLATFORM) { $env:ITL_EXT_STAND_PLATFORM } else { '8.3.27.2342' }
$StandExe = "C:\Program Files\1cv8\$StandPlatform\bin\1cv8.exe"
$Ext = 'ПроверкаПереноса'
$RepoExt = Join-Path $Root 'Хранилище расширения'
$RepoCf = Join-Path $Root 'Хранилище конфигурации'
$BaseA = Join-Path $Root 'ИБ А'; $BaseC = Join-Path $Root 'ИБ коллеги'; $BaseB = Join-Path $Root 'ИБ Б'
$SrcA = Join-Path $Root 'cf А'; $SrcB = Join-Path $Root 'cf Б'; $SrcE = Join-Path $Root 'cfe'
$BaseW = Join-Path $Root 'ИБ ветки'; $Branch = Join-Path $Root 'ветка'
$Rep = Join-Path $Root 'отчёты'
$project = Join-Path $Root 'проект'
New-Item -ItemType Directory -Force -Path $project, $Rep | Out-Null
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
$ErrorActionPreference = 'Stop'
$env:DESIGNER_DUMP_STABILITY_SECONDS = '1'
function Get-PlatformPath { $StandExe }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) switch ($Name) { 'IB_USER' { '' } 'IB_PASSWORD' { '' } 'DESIGNER_DUMP_STABILITY_SECONDS' { '1' } default { $Default } } }

# Throwaway repository password: ignored stand file only, never printed.
$secretPath = Join-Path $Root 'secret.txt'
if (-not (Test-Path -LiteralPath $secretPath)) { [IO.File]::WriteAllText($secretPath, [guid]::NewGuid().ToString('N')) }
$StandSecret = [IO.File]::ReadAllText($secretPath)
$Dev = 'Разработчик'; $Col = 'Коллега'
function Repo([string]$User, [string]$Path = $RepoExt) { @('/ConfigurationRepositoryF', $Path, '/ConfigurationRepositoryN', $User, '/ConfigurationRepositoryP', $StandSecret) }
function Hide([string]$Text) { if ($null -eq $Text) { '' } else { $Text.Replace($StandSecret, '<пароль>').Replace($Root, '<стенд>') } }

$ResultLog = Join-Path $Root "results-$PID.jsonl"
function Op([string]$Id, [string]$Base, [string[]]$A, [switch]$Quiet) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $exit = 0; $guard = ''
    $script:LastLogPath = ''
    try { Invoke-Designer -InfoBasePath $Base -InfoBaseKind file -DesignerArgs $A *> $null }
    catch {
        $data = $_.Exception.Data['ItlDesignerBatchResult']
        $exit = if ($null -ne $data) { $data.exitCode } else { -999 }
        $guard = Hide $_.Exception.Message
    }
    $log = if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath)) { (Hide ([IO.File]::ReadAllText($script:LastLogPath, $utf8))).Trim() } else { '<нет журнала>' }
    $row = [ordered]@{ id = $Id; platform = $StandPlatform; base = (Split-Path -Leaf $Base); command = (Hide (($A | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' ')); exit = $exit; guardFailed = [bool]$guard; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); log = $log }
    [IO.File]::AppendAllText($ResultLog, (($row | ConvertTo-Json -Compress) + "`n"), $utf8)
    if (-not $Quiet) { "[$Id] $($row.base) exit=$exit guard=$([bool]$guard) t=$($row.seconds)s`n  > $($row.command)`n  " + ($log -replace "`r?`n", "`n  ") | Out-Host }
    if ($exit -eq -999) { "  GUARD: $guard" | Out-Host }
    $script:LastOp = [pscustomobject]$row
}
function New-Base([string]$Path) {
    New-Item -ItemType Directory -Force -Path $Path | Out-Null
    $log = Join-Path $Root 'create.log'
    $a = @('CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $Path), '/DisableStartupDialogs', '/Out', $log)
    $r = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind file -InfoBasePath $Path -RequiredSessions 1 -Purpose 'stand-create' -ScriptBlock {
        Invoke-NativeProcessAndWaitResult -FilePath $StandExe -Arguments $a -OneCCreateInfoBaseSyntax -TimeoutSeconds 300 }
    "[create] $(Split-Path -Leaf $Path) exit=$($r.exitCode)" | Out-Host
}
function List([string]$Name, [string[]]$Objects, [switch]$RootObject, [switch]$Children) {
    $x = "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<Objects xmlns=`"http://v8.1c.ru/8.3/config/objects`" version=`"1.0`">`r`n"
    if ($RootObject) { $x += "  <Configuration includeChildObjects=`"false`"/>`r`n" }
    foreach ($n in $Objects) { $x += "  <Object fullName=`"$n`" includeChildObjects=`"$("$([bool]$Children)".ToLower())`"/>`r`n" }
    $p = Join-Path $Root "$Name.xml"; [IO.File]::WriteAllText($p, $x + "</Objects>`r`n", $utf8); $p
}
function RepoLog([string]$Id, [string]$Base, [string]$User, [int]$From, [string[]]$Extra = @('-Extension', $Ext), [string]$Repository = $RepoExt) {
    $p = Join-Path $Rep "$Id.mxl"
    Op $Id $Base ((Repo $User $Repository) + @('/ConfigurationRepositoryReport', $p, '-NBegin', "$From") + $Extra + @('/L', 'ru', '/VL', 'ru_RU'))
    if (Test-Path -LiteralPath $p) { ConvertFrom-RepositoryTransferHistoryReport -Bytes ([IO.File]::ReadAllBytes($p)) | ForEach-Object { "    v$($_.version) $($_.user) '$($_.comment)' +[$($_.added -join ', ')] *[$($_.changed -join ', ')] -[$($_.deleted -join ', ')]" | Out-Host } }
}
function Compare1C([string]$Id, [string]$Base, [string[]]$Sides, [string]$User = '') {
    $p = Join-Path $Rep "$Id.txt"
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p }
    $a = @('/CompareCfg') + $Sides + @('-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $p)
    if ($User) { $a = (Repo $User) + $a }
    Op $Id $Base $a
    if (Test-Path -LiteralPath $p) {
        $t = [IO.File]::ReadAllText($p, [Text.Encoding]::Unicode); $c = ConvertFrom-RepositoryTransferCompareReport -Text $t
        "    отчёт: empty=$($c.empty) objects=[$($c.objects -join ', ')] root=[$($c.rootProperties -join '; ')]" | Out-Host; $script:LastCompare = $c; $script:LastReport = $t
    } else { '    отчёт не создан' | Out-Host; $script:LastCompare = $null }
}
function Module([string]$Dir, [string]$Name) { Join-Path $Dir "CommonModules\$Name\Ext\Module.bsl" }
function Put([string]$Path, [string]$Text) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null; [IO.File]::WriteAllText($Path, $Text, $bom) }
function LoadPartial([string]$Id, [string]$Base, [string]$Dir, [string[]]$Files, [string[]]$Pre = @()) {
    $l = Join-Path $Root "$Id-files.txt"; [IO.File]::WriteAllLines($l, [string[]]$Files, $bom)
    Op $Id $Base ($Pre + @('/LoadConfigFromFiles', $Dir, '-Extension', $Ext, '-listFile', $l, '-partial', '-Format', 'Hierarchical'))
}

# A copy of the branch sources and its CFE, built in the separate branch infobase.
function Build-Cfe([string]$Id, [string]$Dir, [string]$Base = $BaseW) {
    Op "$Id-load" $Base @('/LoadConfigFromFiles', $Dir, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
    $cfe = Join-Path $Root "$Id.cfe"
    Op "$Id-dump" $Base @('/DumpCfg', $cfe, '-Extension', $Ext) -Quiet
    "[$Id] cfe $((Get-Item -LiteralPath $cfe).Length) байт" | Out-Host
    $script:LastCfe = $cfe
}
function Copy-Branch([string]$Name) { $d = Join-Path $Root $Name; Copy-Item -LiteralPath $Branch -Destination $d -Recurse; $d }
function Side([string]$N, [string]$Kind, [string]$V = '') {
    switch ($Kind) {
        'ext' { @("-${N}ConfigurationType", 'ExtensionConfiguration', "-${N}Name", $Ext) }
        'db' { @("-${N}ConfigurationType", 'ExtensionDBConfiguration', "-${N}Name", $Ext) }
        'repo' { @("-${N}ConfigurationType", 'ExtensionConfigurationRepository', "-${N}Name", $Ext, "-${N}Version", $V) }
        'file' { @("-${N}ConfigurationType", 'File', "-${N}File", $V) }
    }
}
function ModuleText([string]$V) { "Функция Значение() Экспорт`r`n`r`n`tВозврат `"$V`";`r`n`r`nКонецФункции`r`n" }
