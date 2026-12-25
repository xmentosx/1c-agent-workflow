# Disposable stand: real 1C accepts templates written by component-embed and returns the same bytes.
#   powershell -ExecutionPolicy Bypass -File native-stand.ps1 -PageSource <built or dumped page> -AddInSource <component package>
param([Parameter(Mandatory)][string]$PageSource, [Parameter(Mandatory)][string]$AddInSource, [string]$Platform = '8.3.27.2342')
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
$Root = Join-Path $repoRoot 'build\agent-artifacts\embedding\tmp\стенд макетов'
if (Test-Path -LiteralPath $Root) { throw "Стенд уже есть: $Root" }
$project = Join-Path $Root 'п'; $base = Join-Path $Root 'ИБ'; $utf8 = [Text.UTF8Encoding]::new($false); $bom = [Text.UTF8Encoding]::new($true)
$clock = [Diagnostics.Stopwatch]::StartNew()
trap { "СТОП: $($_.Exception.Message)`n$($_.ScriptStackTrace)"; exit 1 }
function Put([string]$Path, [string]$Text, $Encoding = $utf8) { [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path)); [IO.File]::WriteAllText($Path, $Text, $Encoding) }
function Expect([string]$What, $Actual, $Expected) { "$(if ("$Actual" -ceq "$Expected") { 'PASS' } else { "FAIL (получено '$Actual', ожидалось '$Expected')" }) $What [$([int]$clock.Elapsed.TotalSeconds) с]" }
function Same([string]$A, [string]$B) { (Get-FileHash -LiteralPath $A).Hash -ceq (Get-FileHash -LiteralPath $B).Hash }

$cf = Join-Path $project 'src\cf'
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cf) | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot 'tests\fixtures\gate-stand\cf') -Destination $cf -Recurse
$sample = [IO.File]::ReadAllText((Join-Path $cf 'CommonTemplates\ITLДвоичныйМакетПроверки.xml'))
$listed = "`t`t`t<CommonTemplate>ITLДвоичныйМакетПроверки</CommonTemplate>`r`n"
foreach ($item in @(@('тест_Страница', 'TextDocument', 'Страница'), @('тест_Движок_0_6_11_0', 'AddIn', 'Движок 0.6.11'))) {
    $xml = [regex]::Replace($sample, 'uuid="[^"]+"', "uuid=`"$([guid]::NewGuid())`"")
    $xml = [regex]::Replace($xml, '<Name>[^<]*</Name>', "<Name>$($item[0])</Name>")
    $xml = [regex]::Replace($xml, '<v8:content>[^<]*</v8:content>', "<v8:content>$($item[2])</v8:content>")
    $xml = [regex]::Replace($xml, '<TemplateType>\w+</TemplateType>', "<TemplateType>$($item[1])</TemplateType>")
    Put (Join-Path $cf "CommonTemplates\$($item[0]).xml") $xml $bom
}
$text = [IO.File]::ReadAllText((Join-Path $cf 'Configuration.xml'))
if (-not $text.Contains($listed)) { throw 'В конфигурации стенда нет ожидаемого макета.' }
Put (Join-Path $cf 'Configuration.xml') $text.Replace($listed, $listed + "`t`t`t<CommonTemplate>тест_Движок_0_6_11_0</CommonTemplate>`r`n`t`t`t<CommonTemplate>тест_Страница</CommonTemplate>`r`n") $bom
Remove-Item -LiteralPath (Join-Path $cf 'ConfigDumpInfo.xml')
Put (Join-Path $cf 'CommonTemplates\тест_Страница\Ext\Template.txt') "<html>`r`nпервая`r`n</html>`r`n" $bom
[void][IO.Directory]::CreateDirectory((Join-Path $cf 'CommonTemplates\тест_Движок_0_6_11_0\Ext'))
[IO.File]::Copy($AddInSource, (Join-Path $cf 'CommonTemplates\тест_Движок_0_6_11_0\Ext\Template.bin'))
# The editor as its own repository, built by an ordinary command.
$editor = Join-Path $project 'editor'
[void][IO.Directory]::CreateDirectory((Join-Path $editor 'engine'))
[IO.File]::Copy($AddInSource, (Join-Path $editor 'engine\source.zip'))
Put (Join-Path $editor 'engine\VERSION') "0.6.11`n"
Put (Join-Path $editor 'page\source.html') ([IO.File]::ReadAllText($PageSource).Replace("`r`n", "`n"))
Put (Join-Path $editor '.gitignore') "dist/`n"
$copy = { param($From, $To) [ordered]@{ command = 'cmd.exe'; args = @('/d', '/c', "(if not exist dist md dist) & copy /b /y $From dist\$To") } }
$config = [ordered]@{ schemaVersion = 1; sourceUsesRepository = $false; components = @(
    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf'; dependencies = @('page', 'engine') }
    [ordered]@{ componentId = 'page'; kind = 'html'; sourceProvider = 'git'; repositoryPath = 'editor'; path = 'editor/page'; build = @((& $copy 'source.html' 'page.html')); artifacts = @('editor/page/dist/page.html')
        embed = @([ordered]@{ artifact = 'editor/page/dist/page.html'; template = 'src/cf/CommonTemplates/тест_Страница' }) }
    [ordered]@{ componentId = 'engine'; kind = 'native'; sourceProvider = 'git'; repositoryPath = 'editor'; path = 'editor/engine'; build = @((& $copy 'source.zip' 'engine.zip')); artifacts = @('editor/engine/dist/engine.zip')
        embed = @([ordered]@{ artifact = 'editor/engine/dist/engine.zip'; template = 'src/cf/CommonTemplates/тест_Движок_{version}'; versionFile = 'editor/engine/VERSION' }) }
) }
Put (Join-Path $project '.agent-1c\project.json') ($config | ConvertTo-Json -Depth 9)
Put (Join-Path $project '.gitignore') ".agent-1c/*`n!.agent-1c/project.json`n/editor/`n/build/`n/logs/`n"
Put (Join-Path $project '.gitattributes') "src/cf/** -text`n"
foreach ($dir in $editor, $project) {
    foreach ($a in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'stand@example.com'), @('config', 'user.name', 'Stand'), @('config', 'core.autocrlf', 'false'), @('config', 'core.longpaths', 'true'), @('add', '--all'), @('commit', '-qm', 'stand'))) {
        $o = & git.exe -C $dir @a 2>&1; if ($LASTEXITCODE) { throw "git $a : $o" }
    }
}
& git.exe -C $project switch -q -c itldev/maket
. (Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1') -ProjectRoot $project -Action help *> $null
$ErrorActionPreference = 'Stop'
Read-ProjectConfig
$exe = "C:\Program Files\1cv8\$Platform\bin\1cv8.exe"
function Get-PlatformPath { $exe }
$env:DESIGNER_DUMP_STABILITY_SECONDS = '1'
[void][IO.Directory]::CreateDirectory($base)
$created = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind file -InfoBasePath $base -RequiredSessions 1 -Purpose 'stand-create' -ScriptBlock {
    Invoke-NativeProcessAndWaitResult -FilePath $exe -Arguments @('CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $base), '/DisableStartupDialogs', '/Out', (Join-Path $Root 'create.log')) -OneCCreateInfoBaseSyntax -TimeoutSeconds 300 }
if ($created.exitCode) { throw "База не создана: $($created.exitCode)" }
# The loader of a development branch: a list of changed files, or everything when a file is gone.
function Load([string[]]$Files) {
    $list = ''; $count = 0
    if ($Files) { $count = $Files.Length; $list = Join-Path $Root 'files.txt'; [IO.File]::WriteAllLines($list, $Files, $bom) }
    $source = Get-ConfigSourceFingerprint -ExportPath 'src/cf'
    $r = Invoke-ConfigLoadWithFallback -SourceFingerprint $source.fingerprint -SourceTreeObjectId $source.treeObjectId -SourceCommit (Get-CurrentCommit) -ExportPath 'src/cf' -CheckProfile development -InfoBasePath $base -InfoBaseKind file -State $null -AbsoluteExportPath $cf -ListFilePath $list -FileCount $count -User '' -Password '' -Mode $(if ($Files) { 'Partial' } else { 'Full' }) 6> $null
    "   загрузка: $($r.loadModeUsed), $($r.configLoadStatus) [$([int]$clock.Elapsed.TotalSeconds) с]"
}
function Dump([string]$Name) {
    $to = Join-Path $Root $Name; [void][IO.Directory]::CreateDirectory($to)
    Invoke-Designer -InfoBasePath $base -InfoBaseKind file -User '' -Password '' -DesignerArgs @('/DumpConfigToFiles', $to, '-Format', 'Hierarchical') *> $null
    return $to
}
function Build([string]$Id) { $e = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId $Id); if ($e.status -cnotin 'passed', 'partial') { throw $e.error } }

Load
Build page; Build engine
Expect 'та же компонента узнана без вопроса' (Invoke-ItlComponentEmbedding -ComponentId engine).templates[0].change 'current'
Expect 'чужое содержимое страницы не заменено молча' (Invoke-ItlComponentEmbedding -ComponentId page -Preview).templates[0].change 'conflict'
$r = Invoke-ItlComponentEmbedding -ComponentId page -ReplaceChanged
Expect 'страница записана' $r.templates[0].change 'conflict'
Load @('CommonTemplates\тест_Страница\Ext\Template.txt')
$page = 'CommonTemplates\тест_Страница\Ext\Template.txt'
$dump = Dump 'выгрузка 1'
Expect 'страница после 1С совпала побайтно' (Same (Join-Path $cf $page) (Join-Path $dump $page)) True

Put (Join-Path $editor 'engine\VERSION') "0.7.0`n"
$bytes = [IO.File]::ReadAllBytes($AddInSource); [IO.File]::WriteAllBytes((Join-Path $editor 'engine\source.zip'), $bytes)
Build engine
$r = Invoke-ItlComponentEmbedding -ComponentId engine
Expect 'макет компоненты переименован' "$($r.templates[0].previousName)>$($r.templates[0].template)" 'тест_Движок_0_6_11_0>src/cf/CommonTemplates/тест_Движок_0_7_0_0'
$state = [pscustomobject]@{ (Get-DesignerTreeObjectIdFieldName -ContentKind configuration) = [string](& git.exe -C $project rev-parse 'HEAD:src/cf') }
$changes = Get-ConfigLoadChangeSet -State $state
# Same content under another name is a rename for Git, so the changed list is enough.
Expect 'загрузчик ветки обходится списком файлов' "$($changes.requiresFullLoad)" False
Load $changes.files
$dump = Dump 'выгрузка 2'
foreach ($file in 'CommonTemplates\тест_Движок_0_7_0_0.xml', 'CommonTemplates\тест_Движок_0_7_0_0\Ext\Template.bin', $page, 'Configuration.xml') { Expect "$file совпал побайтно" (Same (Join-Path $cf $file) (Join-Path $dump $file)) True }
Expect 'прежнего макета в базе нет' (Test-Path -LiteralPath (Join-Path $dump 'CommonTemplates\тест_Движок_0_6_11_0.xml')) False
Expect 'индекс выгрузки знает новое имя' ([IO.File]::ReadAllText((Join-Path $cf 'ConfigDumpInfo.xml')).Contains('CommonTemplate.тест_Движок_0_7_0_0"')) True
[IO.File]::WriteAllText((Join-Path $dump $page), 'x')
$status = @((Get-ItlComponentStatusReport).components | Where-Object { $_.componentId -ceq 'page' })[0].embedding
Expect 'статус называет записанную сборку' "$($status.templates[0].state) $($status.commit)" "recorded $([string](& git.exe -C $editor rev-parse HEAD))"
"готово за $([int]$clock.Elapsed.TotalSeconds) с"
