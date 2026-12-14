# Source-only opt-in 1C integration test. Never takes an existing IB or worktree as a target.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PlatformPath,
    [switch]$WithNative,
    [switch]$WithService
)
$ErrorActionPreference = 'Stop'
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$srcRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$fixturePath = $PSScriptRoot
$plt = (Resolve-Path -LiteralPath $PlatformPath).Path
$caseId = [guid]::NewGuid().ToString('N')
# MSVC resolves a drive alias to the physical checkout before opening Rust
# archives. Keep the per-run artifact prefix short even on a nested checkout.
$work = Join-Path $srcRoot ('build/agent-artifacts/План ' + $caseId.Substring(0,8) + '/tmp')
if ($work.Contains(';')) { throw 'The test protocol requires a root without semicolons.' }
if (Test-Path -LiteralPath $work) { throw 'Refusing to reuse a test root.' }
[void][IO.Directory]::CreateDirectory($work)
$testIB = Join-Path $work 'base'
$source = Join-Path $work 'cf'
$assets = [ordered]@{}
$inputsByTemplate = @{}
$compare = Join-Path $srcRoot '.agents/skills/1c-workflow/scripts/test-embedded-template.ps1'
. (Join-Path $srcRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $work -Action help *> $null
$node = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
& $node (Join-Path $fixturePath 'web/build.mjs') --check
if ($LASTEXITCODE) { throw 'Run npm run build in web/, then repeat this pilot.' }

if ($WithNative) {
    $cargo = (Get-Command cargo.exe -CommandType Application | Select-Object -First 1).Source
    $target = Join-Path $work 'rust'
    & $cargo build --locked --release --target-dir $target --manifest-path (Join-Path $fixturePath 'native/Cargo.toml')
    if ($LASTEXITCODE) { throw 'Native build failed.' }
    $pythonPath = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
    $package = Join-Path $target 'release/itl_plan.zip'
    $build = Invoke-ItlNativeProcessCapture -FilePath $pythonPath -TimeoutSeconds 30 -Arguments @(
        '-X','utf8','-B',(Join-Path $fixturePath 'native/package.py'),(Join-Path $target 'release/itl_plan.dll')
    )
    if ($build.exitCode -ne 0) { throw "Native API package validation failed. $($build.stderr)" }
    if (-not $build.stdout.Contains("package $package ")) { throw 'The UTF-8 package path did not round-trip.' }
    Write-Host $build.stdout
}

# The same controlled test user, platform guard and Designer as the gate-stand fixture.
$env:PLATFORM_PATH = $plt
$env:ONEC_WINDOW_MODE = 'hidden'
. (Join-Path $srcRoot 'scripts/vanessa-build-runtime.ps1')
$script:OneCNativeOperationJournal = New-OneCNativeOperationJournal
$template = Get-VanessaServiceInfoBaseTemplate
$user1c = $template.user
function Invoke-DemoDesigner ([string[]]$Params1c) {
    Invoke-Designer -InfoBaseKind file -InfoBasePath $testIB -User $user1c -Password '' -DesignerArgs $Params1c | Out-Null
}
[void](Invoke-VanessaBuildOwnedNative -FilePath $plt -Arguments @(
    'CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $testIB), '/DisableStartupDialogs', '/Out', (Join-Path $work 'create.log')
) -Bases @([pscustomobject]@{kind='file';path=$testIB}) -Purpose 'mixed-1c-project-fixture' -CreateInfoBase -TimeoutSeconds 160)
Invoke-Designer -InfoBaseKind file -InfoBasePath $testIB -User '' -Password '' -DesignerArgs @('/RestoreIB', $template.path) | Out-Null
Copy-Item -LiteralPath (Join-Path $srcRoot 'tests/fixtures/gate-stand/cf') -Destination $source -Recurse
$cfg=Join-Path $source 'Configuration.xml'
$meta=Join-Path $source 'CommonTemplates\ITLДвоичныйМакетПроверки.xml'
$utf8bom=[Text.UTF8Encoding]::new($true)
function New-FixtureTemplate([string]$name,[string]$uuid,[string]$file){
  $master=[IO.File]::ReadAllText($cfg)
  $target=Join-Path $source "CommonTemplates\$name"
  if(-not $master.Contains("<CommonTemplate>$name</CommonTemplate>")){
    [void][IO.Directory]::CreateDirectory((Join-Path $target 'Ext'))
    $key='<CommonTemplate>ITLДвоичныйМакетПроверки</CommonTemplate>'
    if(-not $master.Contains($key)){throw 'unexpected fixture'}
    [IO.File]::WriteAllText($cfg,$master.Replace($key,($key+[Environment]::NewLine+'           '+"<CommonTemplate>$name</CommonTemplate>")),$utf8bom)
    $text=[IO.File]::ReadAllText($meta).Replace('ITLДвоичныйМакетПроверки',$name).Replace('ITL двоичный макет проверки',$name).Replace('f3a9483b-94d2-417a-bc18-8d31c09227c9',$uuid)
    [IO.File]::WriteAllText("$target.xml",$text,$utf8bom)
  }
  $out=Join-Path $target 'Ext/Template.bin'
  if (Test-Path -LiteralPath $out) { throw "Refusing to replace an existing template in the fixture: $name" }
  Copy-Item -LiteralPath $file -Destination $out
  $inputsByTemplate[$name]=$file
  $assets[$name]=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
  $null = & $compare -AssetPath $file -TemplatePath $out -BuildSha256 $assets[$name]
}
New-FixtureTemplate 'ИТЛПланСтраница' '179ba6af-95e8-422a-8573-43c865591712' (Join-Path $fixturePath 'web/dist/page.html')
if ($WithNative) { New-FixtureTemplate 'ИТЛПланДаты' 'b0d802f0-d547-467c-8d75-89ff639bdec1' $package }
$epfDir=Join-Path $work 'probe'
$meta=Join-Path $srcRoot '.agents/skills/1c-workflow/tools/tooling-probe'
$epfRoot=Join-Path $epfDir 'MixedPlan.xml'
$epfFile=Join-Path $epfDir 'MixedPlan.epf'
$moduleName='MixedPlan\Forms\Форма\Ext\Form\Module.bsl'
function Set-ProbeFile([string]$relative,[string]$text){
  $file=Join-Path $epfDir $relative
  [void][IO.Directory]::CreateDirectory((Split-Path -Parent $file))
  [IO.File]::WriteAllText($file,$text,[Text.UTF8Encoding]::new($true))
}
foreach($entry in 'ToolingProbe.xml','ToolingProbe\Forms\Форма.xml','ToolingProbe\Forms\Форма\Ext\Form.xml'){
 $text=[IO.File]::ReadAllText((Join-Path $meta $entry)).Replace('ToolingProbe','MixedPlan').Replace('Tooling readiness probe','План проекта')
 Set-ProbeFile $entry.Replace('ToolingProbe','MixedPlan') $text
}
Set-ProbeFile $moduleName ([IO.File]::ReadAllText((Join-Path $fixturePath 'one-c/Probe.bsl'), [Text.Encoding]::UTF8))
# Add a real configuration form. The probe below opens it as an external
# observer. It does not call the persistence routine or the save handler.
$objectDir = Join-Path $source 'DataProcessors/ИТЛПлан'
[void][IO.Directory]::CreateDirectory((Join-Path $objectDir 'Forms/Форма/Ext/Form'))
$originalName = 'ITLОбработкаПроверкиОбработчиковФормы'
$outer = [IO.File]::ReadAllText($cfg)
$key = "<DataProcessor>$originalName</DataProcessor>"
if (-not $outer.Contains($key)) { throw 'Expected the original gate stand' }
[IO.File]::WriteAllText($cfg,$outer.Replace($key,($key+[Environment]::NewLine+'           <DataProcessor>ИТЛПлан</DataProcessor>')),$utf8bom)
$descriptor = [IO.File]::ReadAllText((Join-Path $source "DataProcessors/$originalName.xml"))
$descriptor = $descriptor.Replace($originalName,'ИТЛПлан').Replace('ФормаПроверкиОбработчиковСДлиннымИменем','Форма')
$descriptor = $descriptor -replace '<v8:content>[^<]+</v8:content>','<v8:content>План проекта</v8:content>'
# Stable fixture-specific UUIDs for the new object and its generated types.
$ids = @('d474bb77-34ee-4d02-921d-d5416254e7d2','1f7b19ff-bb4d-4193-9377-987c80482639',
    'c466cc9e-660e-42a8-9172-673218b5ee3b','e7609003-0e91-421c-b3bf-ddbbaab7b4ad','32853533-59a6-4274-9c60-7add3c3a86d3')
$originalIds = [regex]::Matches($descriptor,'[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}')
if ($originalIds.Count -ne $ids.Count) { throw 'Unexpected DataProcessor metadata' }
for($i=0;$i -lt $ids.Count;$i++){ $descriptor = $descriptor.Replace($originalIds[$i].Value,$ids[$i]) }
[IO.File]::WriteAllText("$objectDir.xml",$descriptor,$utf8bom)
$formMeta=[IO.File]::ReadAllText((Join-Path $meta 'ToolingProbe\Forms\Форма.xml')).Replace('fa7544e5-f286-4169-9a7f-17f30b4abb90','ca2754dc-5a08-4497-a5ae-4a783456e982')
[IO.File]::WriteAllText((Join-Path $objectDir 'Forms/Форма.xml'),$formMeta,$utf8bom)
$form=[IO.File]::ReadAllText((Join-Path $meta 'ToolingProbe\Forms\Форма\Ext\Form.xml')).Replace('ExternalDataProcessorObject.ToolingProbe','DataProcessorObject.ИТЛПлан')
$form=$form.Replace('<Attributes>','<ChildItems>
        <HTMLDocumentField name="Полотно" id="1">
            <DataPath>Полотно</DataPath>
            <TitleLocation>None</TitleLocation>
            <Width>120</Width>
            <Height>30</Height>
            <HorizontalStretch>true</HorizontalStretch>
            <VerticalStretch>true</VerticalStretch>
            <ContextMenu name="ПолотноМеню" id="2"/>
            <ExtendedTooltip name="ПолотноПодсказка" id="3"/>
        </HTMLDocumentField>
    </ChildItems>
    <Attributes>
        <Attribute name="Полотно" id="2">
            <Type><v8:Type>xs:string</v8:Type><v8:StringQualifiers><v8:Length>0</v8:Length><v8:AllowedLength>Variable</v8:AllowedLength></v8:StringQualifiers></Type>
        </Attribute>')
[IO.File]::WriteAllText((Join-Path $objectDir 'Forms/Форма/Ext/Form.xml'),$form,$utf8bom)
[IO.File]::WriteAllText((Join-Path $objectDir 'Forms/Форма/Ext/Form/Module.bsl'),[IO.File]::ReadAllText((Join-Path $fixturePath 'one-c/Module.bsl')),$utf8bom)
Invoke-DemoDesigner @('/LoadConfigFromFiles',$source,'/UpdateDBCfg')
Invoke-DemoDesigner @('/LoadExternalDataProcessorOrReportFromFiles',$epfRoot,$epfFile)
$dump = Join-Path $work 'readback'
[void][IO.Directory]::CreateDirectory($dump)
Invoke-DemoDesigner @('/DumpConfigToFiles',$dump,'-Format','Hierarchical')
foreach ($entry in $assets.GetEnumerator()) {
    $bin = Join-Path $dump "CommonTemplates/$($entry.Key)/Ext/Template.bin"
    $embedded = Join-Path $source "CommonTemplates/$($entry.Key)/Ext/Template.bin"
    $null = & $compare -AssetPath $inputsByTemplate[$entry.Key] -TemplatePath $embedded -BuildSha256 $entry.Value -ReadBackPath $bin
}

$job = $null
$port = 0
$engine = if ($WithNative) { 'native' } else { 'none' }
try {
    if ($WithService) {
        $serviceDir = Join-Path $work 'service'
        $py = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
        $serviceSource = Join-Path $fixturePath 'service/plan_api.py'
        $argsLine = Join-NativeCommandLineArguments -Arguments @('-X','utf8','-B',$serviceSource,'--directory',$serviceDir,'--instance',$caseId)
        $job = Start-Process -FilePath $py -ArgumentList $argsLine -WindowStyle Hidden -PassThru -RedirectStandardError "$serviceDir.log"
        $ready = Join-Path $serviceDir 'ready.json'
        $deadline = [DateTime]::UtcNow.AddSeconds(12)
        while (-not (Test-Path -LiteralPath $ready)) {
            if ($job.HasExited -or [DateTime]::UtcNow -gt $deadline) { throw "No service readiness; see $serviceDir.log" }
            Start-Sleep -Milliseconds 100
        }
        $act = Get-Content -Encoding UTF8 $ready -Raw | ConvertFrom-Json
        if ($act.instance -cne $caseId -or $act.version -cne '1.0') { throw 'Unexpected service' }
        $port = [int]$act.port
    }
    foreach ($step in @('write','read')) {
        $outputPath = Join-Path $work "$step.json"
        $argument = "/CMixedPlan;$step;$caseId;$outputPath;$port;$engine"
        Invoke-Enterprise -InfoBasePath $testIB -InfoBaseKind file -User $user1c -Password '' -EnterpriseArgs @('/Execute',$epfFile,$argument) -RequireOwnedProcessRelease -TimeoutSeconds 90 | Out-Null
        $res = Get-Content $outputPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($res.PSObject.Properties['error']) { throw $res.error }
        if ($res.start -cne '2026-12-11' -or $res.days -ne '5' -or $res.revision -ne 1 -or
            $res.periods[2][0] -ne 11 -or $res.periods[2][1] -ne 5) { throw "Wrong result in $outputPath" }
        if ($WithNative -and ($res.engine.version -cne '0.1.0' -or $res.engine.title -cne 'План № 7 — Ёжик / Санкт-Петербург' -or
            $res.engine.before -ne 2 -or $res.engine.after -ne 0 -or $res.engine.closed -ne 0)) { throw "Native mismatch at $step" }
        if ($WithService -and ($res.service.lateDays -ne 0 -or $res.service.instance -cne $caseId -or
            $res.service.replayed -ne ($step -eq 'read'))) { throw "Service mismatch at $step" }
    }
} finally {
    if ($job) {
        if (-not $job.HasExited) { $job.Kill(); if (-not $job.WaitForExit(5000)) { throw "Owned service pid=$($job.Id) has not exited" } }
        $job.Dispose()
    }
}
$report = [ordered]@{
    result='passed'; version=(Get-Item -LiteralPath $plt).VersionInfo.FileVersion; caseId=$caseId
    assets=$assets; service=$WithService.IsPresent; native=$WithNative.IsPresent
    start=$res.start; days=$res.days; revision=$res.revision; evidence=$work
}
Write-Utf8TextAtomic -Path (Join-Path $work 'result.json') -Value ($report|ConvertTo-Json -Depth 5)
$report|ConvertTo-Json -Depth 5
