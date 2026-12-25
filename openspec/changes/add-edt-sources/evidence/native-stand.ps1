# Disposable stand: a real EDT project goes through component-edt-export into a real 1C infobase.
#   powershell -ExecutionPolicy Bypass -File native-stand.ps1 [-Platform 8.3.27.2342]
param([string]$Platform = '8.3.27.2342')
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$Root = Join-Path $repoRoot 'build\agent-artifacts\edt\tmp\стенд EDT'
if (Test-Path -LiteralPath $Root) { throw "Стенд уже есть: $Root" }
$clock = [Diagnostics.Stopwatch]::StartNew()
trap { "СТОП: $($_.Exception.Message)`n$($_.ScriptStackTrace)"; exit 1 }
$project = Join-Path $Root 'п'; $base = Join-Path $Root 'ИБ'; $utf8 = [Text.UTF8Encoding]::new($false); $bom = [Text.UTF8Encoding]::new($true)
$cf = Join-Path $project 'src\cf'; $edt = Join-Path $project 'edt\Main'
function Put([string]$Path, [string]$Text, $Encoding = $utf8) { [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path)); [IO.File]::WriteAllText($Path, $Text, $Encoding) }
function Expect([string]$What, $Actual, $Expected) { "$(if ("$Actual" -ceq "$Expected") { 'PASS' } else { "FAIL (получено '$Actual', ожидалось '$Expected')" }) $What [$([int]$clock.Elapsed.TotalSeconds) с]" }
function Commit { foreach ($a in @(@('add', '--all'), @('commit', '-qm', 'stand'))) { $o = & git.exe -C $project @a 2>&1; if ($LASTEXITCODE) { throw "git $a : $o" } } }

[void][IO.Directory]::CreateDirectory((Split-Path -Parent $cf)); [void][IO.Directory]::CreateDirectory($base)
Copy-Item -LiteralPath (Join-Path $repoRoot 'tests\fixtures\gate-stand\cf') -Destination $cf -Recurse
Put (Join-Path $project '.agent-1c\project.json') ([ordered]@{ schemaVersion = 1; sourceUsesRepository = $false; components = @([ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf'; edtProject = 'edt/Main' }) } | ConvertTo-Json -Depth 9)
Put (Join-Path $project '.gitignore') ".agent-1c/*`n!.agent-1c/project.json`n/logs/`n"
Put (Join-Path $project '.gitattributes') "src/cf/** -text`n"
foreach ($a in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'stand@example.com'), @('config', 'user.name', 'Stand'), @('config', 'core.autocrlf', 'false'), @('config', 'core.longpaths', 'true'))) { & git.exe -C $project @a }
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
$ErrorActionPreference = 'Stop'; Read-ProjectConfig
$exe = "C:\Program Files\1cv8\$Platform\bin\1cv8.exe"
function Get-PlatformPath { $exe }
$env:DESIGNER_DUMP_STABILITY_SECONDS = '1'
$run = Invoke-ItlEdtCli -Workspace (Join-Path $Root 'импорт') -LogPath (Join-Path $Root 'import.log') -Command @('import', '--version', '8.3.27', '--configuration-files', $cf, '--project', $edt)
if ($run.exitCode) { throw "Проект EDT не создан: $($run.message)" }
Commit; & git.exe -C $project switch -q -c itldev/edt
$created = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind file -InfoBasePath $base -RequiredSessions 1 -Purpose 'stand-create' -ScriptBlock {
    Invoke-NativeProcessAndWaitResult -FilePath $exe -Arguments @('CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $base), '/DisableStartupDialogs', '/Out', (Join-Path $Root 'create.log')) -OneCCreateInfoBaseSyntax -TimeoutSeconds 300 }
if ($created.exitCode) { throw "База не создана: $($created.exitCode)" }
function Load([string[]]$Files) {
    $list = ''; $count = 0
    if ($Files) { $count = $Files.Length; $list = Join-Path $Root 'files.txt'; [IO.File]::WriteAllLines($list, $Files, $bom) }
    $source = Get-ConfigSourceFingerprint -ExportPath 'src/cf'
    $r = Invoke-ConfigLoadWithFallback -SourceFingerprint $source.fingerprint -SourceTreeObjectId $source.treeObjectId -SourceCommit (Get-CurrentCommit) -ExportPath 'src/cf' -CheckProfile development -InfoBasePath $base -InfoBaseKind file -State $null -AbsoluteExportPath $cf -ListFilePath $list -FileCount $count -User '' -Password '' -Mode $(if ($Files) { 'Partial' } else { 'Full' }) 6> $null
    "   загрузка: $($r.loadModeUsed), $($r.configLoadStatus) [$([int]$clock.Elapsed.TotalSeconds) с]"
}

$first = Invoke-ItlEdtExport -ComponentId main
Expect 'только что созданный проект EDT не меняет исходники' $first.changeCount 0
Load; Commit
$tree = [string](& git.exe -C $project rev-parse 'HEAD:src/cf')
$module = 'CommonModules/ITLСерверныйОбщийМодуль'
Put (Join-Path $edt "src/$module/Module.bsl") ([IO.File]::ReadAllText((Join-Path $edt "src/$module/Module.bsl")).TrimEnd() + "`r`n`r`nФункция ИзEDT() Экспорт`r`n`r`n`tВозврат 1;`r`n`r`nКонецФункции`r`n") $bom
Expect 'правка в EDT видна без запуска EDT' (Get-ItlEdtState -Component (Resolve-ItlProjectComponent -ComponentId main)).state 'outdated'
$second = Invoke-ItlEdtExport -ComponentId main
Expect 'в исходниках изменён один модуль' (@($second.changes | ForEach-Object { "$($_.change) $($_.path)" }) -join '; ') "updated $module/Ext/Module.bsl"
$changes = Get-ConfigLoadChangeSet -State ([pscustomobject]@{ (Get-DesignerTreeObjectIdFieldName -ContentKind configuration) = $tree })
Expect 'загрузка остаётся частичной' "$($changes.requiresFullLoad) $($changes.files -join ', ')" "False $module/Ext/Module.bsl"
Load $changes.files
Expect 'загрузка в базу не считается правкой мимо EDT' (Get-ItlEdtState -Component (Resolve-ItlProjectComponent -ComponentId main)).state 'current'
$dump = Join-Path $Root 'выгрузка'; [void][IO.Directory]::CreateDirectory($dump)
Invoke-Designer -InfoBasePath $base -InfoBaseKind file -User '' -Password '' -DesignerArgs @('/DumpConfigToFiles', $dump, '-Format', 'Hierarchical') *> $null
Expect 'код из EDT дошёл до базы' ([IO.File]::ReadAllText((Join-Path $dump "$module/Ext/Module.bsl")).Contains('Функция ИзEDT()')) True
Expect 'выгрузка базы не отличается от исходников' (@(Get-ItlEdtDifference -Current $cf -Exported $dump | ForEach-Object { "$($_.change) $($_.path)" }) -join '; ') ''
Expect 'EDT не изменила свой проект' (@(& git.exe -C $project -c core.quotepath=false status --porcelain -- edt) -join '; ') " M edt/Main/src/$module/Module.bsl"
"готово за $([int]$clock.Elapsed.TotalSeconds) с"
