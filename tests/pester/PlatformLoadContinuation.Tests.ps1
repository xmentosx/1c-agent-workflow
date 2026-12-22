BeforeAll {
    $repoRoot=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $helperPath=Join-Path $repoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    $lib=Join-Path $repoRoot '.agents/skills/1c-workflow/scripts/lib'
    foreach ($group in @(
        @{file='agent-1c.core.ps1';names=@('ConvertTo-NativeCommandLineArgument','Join-NativeCommandLineArguments')},
        @{file='agent-1c.vanessa.ps1';names=@('Invoke-ItlNativeProcessCapture')}
    )) {
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $lib $group.file),[ref]$tokens,[ref]$errors)
        if(@($errors).Count){throw 'Fixture native transport owner parse failed'}
        foreach($name in $group.names){
            $definition=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name},$true))
            if($definition.Count -ne 1){throw ('Fixture transport unavailable: '+$name)}
            . ([scriptblock]::Create($definition[0].Extent.Text))
        }
    }
    function Invoke-ContinuationGit {
        param([string]$Root,[string[]]$Arguments)
        $capture=Invoke-ItlNativeProcessCapture -FilePath 'git' -WorkingDirectory $Root -Arguments (@('-C',$Root,'-c','core.quotepath=false')+@($Arguments))
        if($capture.exitCode -ne 0){throw ('Fixture Git failed: '+$capture.stderr)}
        return $capture.stdout.Trim()
    }
    function Write-ContinuationJson {
        param([string]$Path,[object]$Value)
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
        [IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 18),[Text.UTF8Encoding]::new($false))
    }
    function Write-ContinuationSource {
        param([string]$Root,[string]$Path,[string]$Text)
        $full=Join-Path $Root ('src/cf/'+$Path)
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($full)) | Out-Null
        [IO.File]::WriteAllText($full,($Text -replace '\r?\n',"`r`n"),[Text.UTF8Encoding]::new($true))
    }
    function New-ContinuationProject {
        $root=Join-Path $TestDrive ('Продолжение загрузки 1С '+[guid]::NewGuid().ToString('N'))
        [IO.Directory]::CreateDirectory($root) | Out-Null
        Invoke-ContinuationGit $root @('init','--quiet') | Out-Null
        Invoke-ContinuationGit $root @('config','user.name','fixture') | Out-Null
        Invoke-ContinuationGit $root @('config','user.email','fixture@example.invalid') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.gitattributes'),"src/cf/** -text`r`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $root '.gitignore'),".agent-1c/`r`nlogs/`r`nbuild/`r`n",[Text.UTF8Encoding]::new($false))
        Write-ContinuationSource $root 'Configuration.xml' '<MetaDataObject><Configuration uuid="11111111-1111-1111-1111-111111111111"><Properties><Name>Тест</Name><Comment>исходный</Comment></Properties><ChildObjects><CommonModule>Изменённый</CommonModule><CommonModule>Прежний</CommonModule></ChildObjects></Configuration></MetaDataObject>'
        foreach($module in @(@{name='Изменённый';uuid='22222222-2222-2222-2222-222222222222'},@{name='Прежний';uuid='33333333-3333-3333-3333-333333333333'})){
            Write-ContinuationSource $root ('CommonModules/'+$module.name+'.xml') ('<MetaDataObject><CommonModule uuid="'+$module.uuid+'"><Properties><Name>'+$module.name+'</Name><Server>true</Server></Properties></CommonModule></MetaDataObject>')
            Write-ContinuationSource $root ('CommonModules/'+$module.name+'/Ext/Module.bsl') "&НаСервере`r`nФункция Значение() Экспорт`r`n    Возврат 1;`r`nКонецФункции"
        }
        Write-ContinuationSource $root 'ConfigDumpInfo.xml' '<ConfigDumpInfo>original cursor</ConfigDumpInfo>'
        Invoke-ContinuationGit $root @('add','--all') | Out-Null
        Invoke-ContinuationGit $root @('commit','--quiet','-m','original configuration') | Out-Null
        return [pscustomobject]@{root=$root;sourceRoot=(Join-Path $root 'src/cf');infoBase=(Join-Path $root '.agent-1c/infobases/База');
            database=(Join-Path $root '.agent-1c/infobases/База/fixture-database.bin');module='CommonModules/Изменённый/Ext/Module.bsl';
            evidence=(Join-Path $root '.agent-1c/proofs/coverage.json');fault='';calls=[Collections.Generic.List[object]]::new();applied=$false}
    }
    function Save-ContinuationCoverage {
        param([object]$Fixture)
        $requestPath=Join-Path $Fixture.root '.agent-1c/proofs/request.json'
        $resultPath=Join-Path $Fixture.root '.agent-1c/proofs/result.json'
        $text=[IO.File]::ReadAllText((Join-Path $Fixture.sourceRoot $Fixture.module),[Text.UTF8Encoding]::new($false,$true))
        $sha=[Security.Cryptography.SHA256]::Create()
        try{$hash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))).Replace('-','').ToLowerInvariant().Substring(0,16)}finally{$sha.Dispose()}
        $code=@{chars=$text.Length;lines=[regex]::Matches($text,'\n').Count+1;sha256=$hash}
        Write-ContinuationJson $requestPath @{name='syntaxcheck';arguments=@{code=$text;file_name='Module.bsl'}}
        Write-ContinuationJson $resultPath @{isError=$false;structuredContent=@{
            diagnostics=@();summary=@{total=0;returned=0;truncated=$false};
            filters=@{line_filter_applied=$false;severity_filter_applied=$false;suppression_applied=$false;plugins_applied=$false};
            provenance=@{tool='syntaxcheck';analyzer_version='0.2.81';file_metrics_scope='whole_file'};
            request_rewrite=@{applied=$false;requested=@{code=$code;file_name='Module.bsl'};used=@{code=$code;file_name='Module.bsl'};changed_by=@()}
        }}
        $receipt=@{schemaVersion=1;kind='itl-mcp-source-validation';taskPath='quick-fix';projectRoot=$Fixture.root;
            sourceRoot=$Fixture.sourceRoot;sourceFingerprint=$Fixture.current.fingerprint;infoBaseKind='file';infoBasePath=$Fixture.infoBase;
            entries=@(@{relativePath=$Fixture.module;inputSha256=(Get-ItlPlatformEvidenceHash (Join-Path $Fixture.sourceRoot $Fixture.module));
                checker=@{server='fixture-recorded-schema-checker';capability='syntaxcheck';versionOrId='0.2.81'};
                request=@{path='request.json';sha256=(Get-ItlPlatformEvidenceHash $requestPath)};
                result=@{path='result.json';sha256=(Get-ItlPlatformEvidenceHash $resultPath)}})}
        Write-ContinuationJson $Fixture.evidence $receipt
        $coverage = Test-ItlPlatformSourceCoverage -EvidencePath $Fixture.evidence -SourceRoot $Fixture.sourceRoot -SourceFingerprint $Fixture.current.fingerprint `
            -Files @($Fixture.module) -ProjectRoot $Fixture.root -InfoBaseKind file -InfoBasePath $Fixture.infoBase
        $coverage.covered | Should -BeTrue -Because $coverage.reason
    }
}

Describe 'Checked load continuation with development and production cadence' {
    BeforeEach {
        $script:continuationFixture=New-ContinuationProject
        $f=$script:continuationFixture
        $global:LASTEXITCODE=0
        . $helperPath -ProjectRoot $f.root -DevBranchName 'continuation' -Action help *> $null
        $script:OneCNativeOperationJournal=$null
        $script:VerificationEvidencePath=''
        $script:VerificationTrigger='command'
        $script:Fast=$false
        $script:ResultPurpose='development'
        # Each helper run is a new process: only check-dev-branch and the EDT preflight set this flag.
        Remove-Variable -Name ItlEdtPreflightPassed -Scope Script -ErrorAction SilentlyContinue
        $f | Add-Member -NotePropertyName previous -NotePropertyValue (Get-ConfigSourceFingerprint -ExportPath 'src/cf')
        [IO.Directory]::CreateDirectory($f.infoBase) | Out-Null
        [IO.File]::WriteAllBytes($f.database,[byte[]](1,2,3,4))
        # The database configuration that /RollbackCfg returns the editable object to.
        $f | Add-Member -NotePropertyName dbConfiguration -NotePropertyValue ([byte[]](1,2,3,4))
        $before=@{safeDevBranchName='continuation';devBranchName='continuation';infoBaseKind='file';devBranchInfoBasePath=$f.infoBase;
            worktreePath=$f.root;configLoadStatus='passed';lastConfigDesignerFingerprint=$f.previous.fingerprint;
            lastConfigDesignerTreeObjectId=$f.previous.treeObjectId;lastConfigDesignerLoadedAt='2026-10-04T00:00:00Z';
            loadReason='source-load';lastGate6Evidence=@{id='previous-proof'};customSetting='сохранить';enterpriseNormalizationStatus='passed'}
        $statePath=Save-DevBranchState -SafeDevBranchName 'continuation' -State $before
        $f | Add-Member -NotePropertyName statePath -NotePropertyValue $statePath
        Write-ContinuationSource $f.root $f.module "&НаСервере`r`nФункция Значение() Экспорт`r`n    Возврат 2;`r`nКонецФункции"
        Invoke-ContinuationGit $f.root @('add','--all') | Out-Null
        Invoke-ContinuationGit $f.root @('commit','--quiet','-m','candidate body change') | Out-Null
        $f | Add-Member -NotePropertyName current -NotePropertyValue (Get-ConfigSourceFingerprint -ExportPath 'src/cf')
        $f | Add-Member -NotePropertyName cursorBytes -NotePropertyValue ([IO.File]::ReadAllBytes((Join-Path $f.sourceRoot 'ConfigDumpInfo.xml')))
        # This unit qualifies the load/rollback owner, not controlled-fork
        # validator installation. Git/source/receipt/state admission stays real.
        Mock Assert-OneCConfigurationSourceIntegrity {} -ParameterFilter {$ExportPath -eq $script:continuationFixture.sourceRoot}
        function Get-PlatformPath { 'fixture-1cv8.exe' }
        function Invoke-Designer {
            param($InfoBasePath,$InfoBaseKind,$User,$Password,$NativeEffectContract,$RestorationDuty,[string[]]$DesignerArgs)
            $f=$script:continuationFixture
            $f.calls.Add([pscustomobject]@{arguments=@($DesignerArgs);kind=$InfoBaseKind;target=$InfoBasePath})
            $script:LastNativeProcessStarted=$true
            $script:LastLogPath=Join-Path $f.root ('logs/1c/native-'+$f.calls.Count+'.log')
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:LastLogPath)) | Out-Null
            $code=0;$log='Ошибок: 0; предупреждений: 0'
            switch($DesignerArgs[0]) {
                '/DumpIB' { [IO.File]::Copy($f.database,$DesignerArgs[1],$true) }
                '/LoadConfigFromFiles' {
                    [IO.File]::WriteAllBytes($f.database,[byte[]](7,8,9))
                    Write-ContinuationSource $f.root 'ConfigDumpInfo.xml' '<ConfigDumpInfo>editable cursor</ConfigDumpInfo>'
                    switch($f.fault){
                        'source changed' { [IO.File]::AppendAllText((Join-Path $f.sourceRoot $f.module),"`r`n// позднее изменение",[Text.UTF8Encoding]::new($false)) }
                        'receipt changed' { [IO.File]::AppendAllText($f.evidence,"`r`n",[Text.UTF8Encoding]::new($false)) }
                        'result changed' { [IO.File]::WriteAllText((Join-Path $f.root '.agent-1c/proofs/result.json'),'{"isError":true}',[Text.UTF8Encoding]::new($false)) }
                        {$_ -in @('partial native failure','partial then module failure')} {
                            if($DesignerArgs -contains '-partial'){$code=101;$log='Original partial native load failed before the editable boundary.'}
                        }
                        'owner drift' { Update-DevBranchState -State (Read-DevBranchStateFile $f.statePath) -Updates @{devBranchInfoBasePath=(Join-Path $f.root 'Другая база');customSetting='поздний выбор'} }
                    }
                }
                '/CheckModules' {
                    if($f.fault -in @('module failure','restore uncertain','borrowed failure','owner drift','partial then module failure')){$code=101;$log='Ошибка компиляции текущего модуля.'}
                }
                '/CheckConfig' {
                    $code=if($f.fault -eq 'zero-code findings'){0}else{101}
                    $log='ОбщийМодуль.Прежний.Модуль Возможно ошибочный метод: "ПрежнийМетод"'
                }
                '/UpdateDBCfg' {
                    if($f.fault -eq 'apply failure'){$code=1;$log='Ошибка реструктуризации базы данных.'}
                    else{$f.applied=$true;$f.dbConfiguration=[IO.File]::ReadAllBytes($f.database)}
                }
                '/RollbackCfg' {
                    if($f.fault -in @('restore uncertain','rollback refused')){throw 'fixture native rollback failed'}
                    [IO.File]::WriteAllBytes($f.database,$f.dbConfiguration)
                }
            }
            [IO.File]::WriteAllText($script:LastLogPath,$log,[Text.UTF8Encoding]::new($false))
            $index=[Array]::IndexOf($DesignerArgs,'/DumpResult')
            if($index -ge 0){[IO.File]::WriteAllText($DesignerArgs[$index+1],[string]$code,[Text.UTF8Encoding]::new($false))}
            if($code){
                $failure=[InvalidOperationException]::new('Original native '+$DesignerArgs[0]+' failed with '+$code)
                $failure.Data['ItlDesignerBatchResult']=[pscustomobject]@{exitCode=$code;logPath=$script:LastLogPath;operation=$DesignerArgs[0];
                    infoBaseKind=$InfoBaseKind;infoBasePath=$InfoBasePath;ownedProcessesReleased=$true}
                throw $failure
            }
            # Preserve the observed legacy combined-load behavior in RED.
            if(@($DesignerArgs|Where-Object{$_ -ceq '/UpdateDBCfg'}).Count -eq 1){$f.applied=$true;$f.dbConfiguration=[IO.File]::ReadAllBytes($f.database)}
        }
    }

    AfterEach {$script:OneCNativeOperationJournal=$null;$script:VerificationEvidencePath='';$script:Fast=$false}

    It 'keeps a provisional load separate until native validation after restart (<Case>)' -ForEach @(
        @{Case='same'},@{Case='second-preview'},@{Case='native-refusal'},@{Case='correction'},@{Case='release-block'},@{Case='normalization-failed'}
    ) {
        $f=$script:continuationFixture
        $script:Action='check-dev-branch'
        $script:Fast=$true
        function Get-PlatformPath { (Get-Process -Id $PID).Path }
        function Test-ItlPreviewTarget { $true }
        function Get-ItlEdtSettings { [pscustomobject]@{enabled=$true} }
        function New-ItlEdtRequest { [pscustomobject]@{payload='{}';digest='test-digest';id='test-request'} }
        function Invoke-ItlEdtMcp { [pscustomobject]@{status='observed';coverage=[pscustomobject]@{edt=$true;syntaxcheck=$false};incompleteContext=$false;count=0;findings=@()} }
        function Get-ItlEdtObservation { [pscustomobject]@{stop=$false;detail='EDT test observation'} }
        $old=Read-DevBranchStateFile $f.statePath
        $oldSource="Функция Значение() Экспорт`r`n    Возврат 1;`r`nКонецФункции"
        Write-ContinuationSource $f.root $f.module $oldSource
        $base=Get-ConfigSourceFingerprint 'src/cf'
        $seed=[pscustomobject]@{sourceFingerprint=$base.fingerprint;steps=@([pscustomobject]@{step='modules';nativePassed=$true;diagnosticOnly=$false});infoBaseKind='file';infoBasePath=$f.infoBase;extensionName=''}
        Update-DevBranchState -State $old -Updates @{lastGate6Evidence=$seed;lastConfigDesignerFingerprint=$base.fingerprint;lastConfigDesignerTreeObjectId=$base.treeObjectId;enterpriseNormalizationProofVersion=1}
        Write-ContinuationSource $f.root $f.module ($oldSource.Replace('Возврат 1','Возврат 2'))
        $load=@{InfoBasePath=$f.infoBase;InfoBaseKind='file';ExportPath='src/cf'}
        $result=Load-ConfigFromFiles @load -State (Read-DevBranchStateFile $f.statePath)
        $result.configLoadStatus | Should -BeExactly 'intermediate'
        $result.gate6Evidence.steps[0].nativePassed | Should -BeFalse
        $result.gate6Evidence.steps[0].localAnalysis.structureOnly | Should -Be 1
        $result.gate6Evidence.steps[0].localAnalysis.ContainsKey('oneScript') | Should -BeFalse
        $result.sourceFingerprint | Should -Match '^intermediate\|v2\|'
        @($f.calls|ForEach-Object {$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/UpdateDBCfg')
        $applied=Read-DevBranchStateFile $f.statePath
        $applied.configLoadStatus | Should -BeExactly 'intermediate'
        $applied.lastConfigDesignerFingerprint | Should -BeExactly $result.sourceFingerprint
        if($Case -eq 'normalization-failed'){
            function Assert-EnterpriseNormalizationTargetsBranchCopy {}
            function Stop-DevBranchRuntimeBeforeInfobaseMutation {}
            function Get-DevBranchApplicationTitle { '' }
            function Invoke-DevBranchEnterpriseAutoUpdate {
                $during=Read-DevBranchStateFile $script:continuationFixture.statePath
                $during.configLoadStatus | Should -BeExactly 'intermediate'
                $during.enterpriseNormalizationStatus | Should -BeExactly 'pending'
                throw 'TEST_NORMALIZATION_FAILED'
            }
            {Invoke-DevBranchEnterpriseAutoUpdateIfLoaded -State $old -LoadResult $result -Updates @{}} | Should -Throw '*TEST_NORMALIZATION_FAILED*'
            $failed=Read-DevBranchStateFile $f.statePath
            $failed.enterpriseNormalizationStatus | Should -BeExactly 'failed'
            $failed.lastConfigDesignerFingerprint | Should -BeExactly $result.sourceFingerprint
            $failed.lastGate6Evidence.checkProfile | Should -BeExactly 'intermediate'
            {Assert-ItlNoPendingCompilation $failed} | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
            return
        }
        # The real normalization boundary is covered on the disposable file base.
        Update-DevBranchState -State $applied -Updates @{enterpriseNormalizationStatus='passed';enterpriseNormalizationProofVersion=1}
        $pending=Read-DevBranchStateFile $f.statePath
        {Assert-ItlNoPendingCompilation $pending} | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
        $again=Load-ConfigFromFiles @load -State $pending
        $again.configLoadStatus | Should -BeExactly 'intermediate'
        $again.sourceFingerprint | Should -BeExactly $result.sourceFingerprint
        $again.sourceTreeObjectId | Should -BeExactly $result.sourceTreeObjectId
        $f.calls.Count | Should -Be 2
        if($Case -eq 'second-preview'){
            Write-ContinuationSource $f.root $f.module ($oldSource.Replace('Возврат 1','Возврат 3'))
            $next=Load-ConfigFromFiles @load -State $pending
            $next.configLoadStatus | Should -BeExactly 'intermediate'
            $next.sourceFingerprint | Should -Not -BeExactly $result.sourceFingerprint
            @($f.calls|ForEach-Object {$_.arguments[0]}) | Should -Not -Contain '/CheckModules'
            $pending=Read-DevBranchStateFile $f.statePath
        }
        $script:Fast=$false
        $offset=$f.calls.Count
        if($Case -eq 'native-refusal'){
            $f.fault='module failure'
            { Load-ConfigFromFiles @load -State $pending } | Should -Throw '*GATE6_CHECK_FAILED*modules*'
            $f.calls[-1].arguments[0] | Should -BeExactly '/CheckModules'
            (Test-ItlPendingCompilation (Read-DevBranchStateFile $f.statePath)) | Should -BeTrue
            return
        }
        if($Case -eq 'release-block'){
            function Read-DevBranchState { Read-DevBranchStateFile $script:continuationFixture.statePath }
            function Get-VerificationModel { 'change' }
            function Assert-DevelopmentBranchWorktreeContext {}
            $script:AllowUnverifiedResult=$true
            $script:AllowUnverifiedClose=$true
            { Export-DevBranchResult } | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
            { Close-DevBranch } | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
            { Complete-VerificationChange } | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
            { Export-DevBranchResultFile -State $pending -InfoBasePath $f.infoBase -InfoBaseKind file } | Should -Throw '*ITL_MODULE_CHECK_PENDING*'
            $f.calls.Count | Should -Be $offset
            return
        }
        if($Case -eq 'correction'){
            Write-ContinuationSource $f.root $f.module ($oldSource.Replace('Возврат 1','Возврат 4'))
            $corrected=Load-ConfigFromFiles @load -State $pending
            $corrected.loaded | Should -BeTrue
            @($f.calls|Select-Object -Skip $offset|ForEach-Object {$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
            return
        }
        $normal=Load-ConfigFromFiles @load -State $pending
        @($f.calls|Select-Object -Skip $offset|ForEach-Object {$_.arguments[0]}) | Should -Be @('/CheckModules')
        $normal.loaded | Should -BeFalse
        $normal.configLoadStatus | Should -BeExactly 'passed'
        $normal.gate6Evidence.steps[0].nativePassed | Should -BeTrue
        $normal.sourceFingerprint | Should -BeExactly (Get-ConfigSourceFingerprint 'src/cf').fingerprint
        Update-DevBranchState -State $pending -Updates (New-LoadStateUpdates $normal)
        (Test-ItlPendingCompilation (Read-DevBranchStateFile $f.statePath)) | Should -BeFalse
    }

    It 'does not expand the diagnostic scope on <ActionName> with purpose <Purpose>' -ForEach @(
        @{ActionName='export-dev-branch-result';Purpose='development'}
        @{ActionName='release-e2e-extension-smoke';Purpose='production'}
        @{ActionName='check-dev-branch';Purpose='production'}
        @{ActionName='refresh-dev-branch';Purpose='development'}
    ) {
        $script:Fast=$true
        $script:Action=$ActionName
        $script:ResultPurpose=$Purpose
        Test-ItlIntermediateCheck | Should -BeFalse
    }

    It 'keeps interface and directive drift native while admitting a new private helper' {
        $text="Функция Пример() Экспорт`nВозврат 1;`nКонецФункции"
        $utf=[Text.UTF8Encoding]::new($false)
        $argsPair=@{Path='CommonModules/Пример/Ext/Module.bsl';SourceRoot=$TestDrive;Before=$utf.GetBytes($text)}
        Test-ItlPreviewModuleEdit @argsPair -After $utf.GetBytes($text.Replace('1','2')) | Should -BeTrue
        $helper=$text+"`nПроцедура Новая() КонецПроцедуры"
        Test-ItlPreviewModuleEdit @argsPair -After $utf.GetBytes($helper) | Should -BeTrue
        foreach($unsafe in @($text.Replace('()','(Знач НовыйПараметр)'),$text.Replace(' Экспорт',''),$text.Replace('Пример','Другой'),
            ('&НаСервере'+[Environment]::NewLine+$text),($text+"`nПроцедура Новая() Экспорт КонецПроцедуры"),
            ("#Если Сервер Тогда`n"+$text+"`n#КонецЕсли"),("#Использовать Внешняя`n"+$text))) {
            Test-ItlPreviewModuleEdit @argsPair -After $utf.GetBytes($unsafe) | Should -BeFalse
        }
        $argsPair.Path='DataProcessors/Пример/Forms/Форма/Ext/Form/Module.bsl'
        Test-ItlPreviewModuleEdit @argsPair -After $utf.GetBytes($text.Replace('1','2')) | Should -BeFalse
    }

    It 'reports only the current intermediate observation and never reuses a previous acceptance report' {
        $script:Action='check-dev-branch'
        $script:Fast=$true
        $script:ItlIntermediateReport=''
        $s=[pscustomobject]@{configLoadStatus='intermediate';lastVerifiedReportPath='old-result.xml';devBranch='itldev/probe'}
        $v=[pscustomobject]@{isFreshPassed=$false;effectiveStatus='partial'}
        Write-DevBranchVerificationRunUserReport -State $s -Verification $v 6>$null
        $script:RunUserReport | Should -Match '/CheckModules'
        $script:RunUserReport | Should -Match '/itl-check'
        $script:RunUserReport | Should -Not -Match 'old-result\.xml|fresh passed'
        $updates=@{}
        Add-VanessaVerificationEvidenceUpdates -State $s -Updates $updates -Status passed -ReportPath 'observed.xml'
        $updates.ContainsKey('lastVerifiedReportPath') | Should -BeFalse
        Write-DevBranchVerificationRunUserReport -State $s -Verification $v 6>$null
        $script:RunUserReport | Should -Match 'observed\.xml'
        $script:RunUserReport | Should -Not -Match 'old-result\.xml|fresh passed'
    }

    It 'keeps native checking on an unexpected structural analysis failure' {
        function Assert-ItlPreviewStructure { throw 'unavailable analyzer' }
        $f=$script:continuationFixture
        $script:Action='check-dev-branch'
        $script:Fast=$true
        function Get-PlatformPath { (Get-Process -Id $PID).Path }
        function Test-ItlPreviewTarget { $true }
        $text="Функция Пример() Экспорт`nВозврат 1;`nКонецФункции"
        Write-ContinuationSource $f.root $f.module $text
        $base=Get-ConfigSourceFingerprint 'src/cf'
        $seed=[pscustomobject]@{sourceFingerprint=$base.fingerprint;steps=@([pscustomobject]@{step='modules';nativePassed=$true;diagnosticOnly=$false});infoBaseKind='file';infoBasePath=$f.infoBase;extensionName=''}
        Update-DevBranchState -State (Read-DevBranchStateFile $f.statePath) -Updates @{lastGate6Evidence=$seed;lastConfigDesignerFingerprint=$base.fingerprint;lastConfigDesignerTreeObjectId=$base.treeObjectId;enterpriseNormalizationProofVersion=1}
        Write-ContinuationSource $f.root $f.module ($text.Replace('Возврат 1','Возврат 2'))
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        $result.configLoadStatus | Should -BeExactly 'passed'
        @($f.calls|ForEach-Object {$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
    }

    It 'checks every file in a large mixed preview and rejects a bad tail or metadata wiring' {
        $f=$script:continuationFixture
        $list=Join-Path $f.root 'Список загрузки.txt'
        $form='DataProcessors/Пример/Forms/Основная/Ext/Form/Module.bsl'
        $xml='DataProcessors/Пример/Forms/Основная/Ext/Form.xml'
        $title='<Form xmlns="http://v8.1c.ru/8.3/xcf/logform" xmlns:v="http://v8.1c.ru/8.1/data/core"><Title><v:item><v:content>До</v:content></v:item></Title></Form>'
        $plain="//"+('a'*270000)+"`nФункция Пример() Экспорт`nВозврат 1;`nКонецФункции"
        $client="&НаКлиенте`nАсинх Процедура Обработка()`nРезультат = 1;`nКонецПроцедуры"
        Write-ContinuationSource $f.root $f.module $plain
        Write-ContinuationSource $f.root $form $client
        Write-ContinuationSource $f.root $xml $title
        $base=Get-ConfigSourceFingerprint 'src/cf'
        Write-ContinuationSource $f.root $f.module ($plain.Replace('1','2')+"`nПроцедура Новая() КонецПроцедуры")
        Write-ContinuationSource $f.root $form ($client.Replace('1','2'))
        Write-ContinuationSource $f.root $xml ($title.Replace('До','После'))
        [IO.File]::WriteAllLines($list,[string[]]@($xml,$form,$f.module),[Text.UTF8Encoding]::new($true))
        $pair=@{PreviousTree=$base.treeObjectId;CurrentTree=(Get-ConfigSourceFingerprint 'src/cf').treeObjectId;SourceRoot=$f.sourceRoot;ListFile=$list}
        Test-ItlEquivalentLoadDelta @pair | Should -BeFalse
        $analysis=@{}
        Test-ItlEquivalentLoadDelta @pair -Preview -Analysis $analysis | Should -BeTrue
        $analysis.structureOnly | Should -Be 2
        $analysis.ContainsKey('oneScript') | Should -BeFalse
        Write-ContinuationSource $f.root $form ($client.Replace('1',''))
        $pair.CurrentTree=(Get-ConfigSourceFingerprint 'src/cf').treeObjectId
        Test-ItlEquivalentLoadDelta @pair -Preview | Should -BeFalse
        Write-ContinuationSource $f.root $form ($client.Replace('1','2'))
        Write-ContinuationSource $f.root $xml ($title.Replace('</Form>','<Events/></Form>'))
        $pair.CurrentTree=(Get-ConfigSourceFingerprint 'src/cf').treeObjectId
        Test-ItlEquivalentLoadDelta @pair -Preview | Should -BeFalse
    }

    It 'uses the same structural checks across platform contexts without a compiler' {
        $utf=[Text.UTF8Encoding]::new($false)
        $text="Функция Пример() Экспорт`nВозврат 1;`nКонецФункции"
        $pair=@{Path='CommonModules/Пример/Ext/Module.bsl';SourceRoot=$TestDrive;Before=$utf.GetBytes($text)}
        (Get-Command Test-ItlPreviewModuleSyntax -CommandType Function -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('1',';')) | Should -BeFalse
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('1','')) | Should -BeFalse
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('Возврат 1;','Если Истина Тогда Возврат; КонецЕсли;')) | Should -BeFalse
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text+"`nПроцедура ВыходСразу() Возврат; КонецПроцедуры") | Should -BeTrue
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('1','2')) | Should -BeTrue
        $conditional="#Если Сервер Тогда`n"+$text+"`n#КонецЕсли"
        $pair.Before=$utf.GetBytes($conditional)
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($conditional.Replace('1','2')) | Should -BeTrue
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($conditional.Replace('Сервер','Клиент')) | Should -BeFalse
        $pair.Before=$utf.GetBytes($text)
        foreach($type in 'Object','Manager','RecordSet','ValueManager','Command') {
            $pair.Path=("Catalogs/Пример/Ext/"+$type+"Module.bsl")
            Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('1','"Если ("')) | Should -BeTrue
        }
        foreach($invalid in 'Если Истина Тогда','Р = (2];','Р = ;','Р = "строка;', '#Использовать Внешняя','&НаКлиенте','Иначе') {
            Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('Возврат 1;', $invalid)) | Should -BeFalse -Because $invalid
        }
        $pair.Path='Ext/ManagedApplicationModule.bsl'
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('1','2')) | Should -BeFalse
    }

    It 'ignores only balanced region markers during preview and keeps normal evidence strict' {
        $utf=[Text.UTF8Encoding]::new($false)
        $text="Функция Пример() Экспорт`nВозврат 1;`nКонецФункции"
        $pair=@{Path='CommonModules/Пример/Ext/Module.bsl';SourceRoot=$TestDrive;Before=$utf.GetBytes($text)}
        $branch="Если А = 1 Тогда`nВозврат 2;`nИначеЕсли Б Тогда`nВозврат 3;`nКонецЕсли;"
        $wrapped="#Область Внешняя // текст`n#Region Inner`n"+$text.Replace('Возврат 1;', $branch)+"`n#EndRegion`n#КонецОбласти"
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($wrapped) | Should -BeTrue
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($text.Replace('Возврат 1;', "#Область Внутри`nВозврат 2;`n#КонецОбласти")) | Should -BeTrue
        $legacy=Get-ItlPlatformImpactBslSurface -Text $text
        (Get-ItlPlatformImpactBslSurface -Text $wrapped).surface | Should -Not -BeExactly $legacy.surface
        $pair.Before=$utf.GetBytes($wrapped)
        $renamed=$wrapped.Replace('Внешняя','Другая')
        Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($renamed) | Should -BeTrue
        Test-ItlEquivalentModuleFile -Path $pair.Path -Before $pair.Before -After $utf.GetBytes($renamed) | Should -BeFalse
        foreach($unsafe in @($wrapped.Replace('#EndRegion',''),$wrapped.Replace('#Region Inner','#Region'),
            $wrapped.Replace('#Region Inner','#Region Inner ;'),$wrapped.Replace('#EndRegion','#EndRegion Объект'),
            $wrapped.Replace('А = 1 Тогда','А = 1'), $wrapped.Replace('Б Тогда','Тогда'),
            $wrapped.Replace('Пример()','Пример(Знач А)'),$wrapped.Replace('#EndRegion','#КонецЕсли'),
            ("#Если Сервер Тогда`n"+$wrapped+"`n#КонецЕсли"))) {
            Test-ItlPreviewModuleEdit @pair -After $utf.GetBytes($unsafe) | Should -BeFalse -Because $unsafe
        }
    }

    It 'checks only opted-in intermediate loads and keeps ordinary recovery after <Case>' -ForEach @(
        @{Case='confirmed'}
        @{Case='unavailable'}
        @{Case='wrong-digest'}
        @{Case='one-source'}
        @{Case='foreign-file'}
    ) {
        $f=$script:continuationFixture
        $script:Action='check-dev-branch'
        $script:Fast=$true
        $script:edtCalls=0
        $script:edtCase=$Case
        function Test-ItlPreviewTarget { $true }
        function Get-ItlEdtSettings { [pscustomobject]@{enabled=$true} }
        function Invoke-ItlEdtMcp {
            param($Settings,$Request)
            $script:edtCalls++
            if ($script:edtCase -eq 'unavailable') { throw 'service down' }
            $path=$Request.targets[0]
            if ($script:edtCase -eq 'foreign-file') { $path='CommonModules/Foreign/Ext/Module.bsl' }
            $items=@(foreach($name in 'edt','syntaxcheck'){
                [pscustomobject]@{tool=$name;line=3;path=$path;syntax=$true;confirmed=$true;message='Ожидается выражение'}
            })
            if ($script:edtCase -eq 'one-source') { $items=@($items[0]) }
            $digest=if ($script:edtCase -eq 'wrong-digest') { 'mismatch' } else { $Request.digest }
            [pscustomobject]@{protocol=1;digest=$digest;requestId=$Request.id;status='observed';nativeVerified=$false
                coverage=[pscustomobject]@{edt=$true;syntaxcheck=$true};incompleteContext=$false;count=$items.Count;findings=$items}
        }
        $load=@{InfoBasePath=$f.infoBase;InfoBaseKind='file';ExportPath='src/cf'}
        $original=Read-DevBranchStateFile $f.statePath
        if ($Case -eq 'confirmed') {
            { Load-ConfigFromFiles @load -State $original } | Should -Throw '*ITL_EDT_SYNTAX*'
            $f.calls.Count | Should -Be 0
            (Read-DevBranchStateFile $f.statePath).lastConfigDesignerFingerprint | Should -BeExactly $original.lastConfigDesignerFingerprint
            $script:Fast=$false
        }
        $result=Load-ConfigFromFiles @load -State (Read-DevBranchStateFile $f.statePath)
        $script:edtCalls | Should -Be 1
        $result.configLoadStatus | Should -BeExactly 'passed'
        @($f.calls|ForEach-Object {$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
    }

    It 'sends actual export declarations without dependency bodies and refuses stale context' {
        $f=$script:continuationFixture
        $other='CommonModules/Прежний/Ext/Module.bsl'
        $old="Функция Значение() Экспорт`nВозврат 1;`nКонецФункции"
        Write-ContinuationSource $f.root $f.module $old
        Write-ContinuationSource $f.root $other "Функция Помощник(Знач Аргумент) Экспорт`nВозврат 987654;`nКонецФункции"
        $from=Get-ConfigSourceFingerprint 'src/cf'
        Write-ContinuationSource $f.root $f.module ($old.Replace('Возврат 1','Возврат Прежний.Помощник(2)'))
        $to=Get-ConfigSourceFingerprint 'src/cf'
        $cs=[pscustomobject]@{absoluteExportPath=$f.sourceRoot;previousTreeObjectId=$from.treeObjectId;currentTreeObjectId=$to.treeObjectId;files=@($f.module)}
        $req=New-ItlEdtRequest $cs
        $data=$req.payload|ConvertFrom-Json
        $data.files[0].before | Should -Match 'Возврат 1'
        $data.files[0].after | Should -Match 'Прежний.Помощник'
        $data.context.$other | Should -Match 'Помощник\(Знач Аргумент\)'
        $req.payload | Should -Not -Match '987654'
        $reply=[pscustomobject]@{protocol=1;digest=$req.digest;requestId=$req.id;status='partial';nativeVerified=$false
            coverage=[pscustomobject]@{edt=$true;syntaxcheck=$false};incompleteContext=$true;count=0;findings=@()}
        (Get-ItlEdtObservation $req $reply).stop | Should -BeFalse
        Write-ContinuationSource $f.root $other '// изменены зависимости'
        { Get-ItlEdtObservation $req $reply } | Should -Throw '*Changed EDT input*'
        Write-ContinuationSource $f.root $f.module $old
        { New-ItlEdtRequest $cs } | Should -Throw '*EDT input drift*'
    }

    It 'requires exact list membership, source bytes and a complete immutable tree delta' {
        $f=$script:continuationFixture
        $list=Join-Path $f.root 'Список загрузки.txt'
        $other='CommonModules/Прежний/Ext/Module.bsl'
        $old=$f.current
        $plain=[IO.File]::ReadAllText((Join-Path $f.sourceRoot $f.module))
        Write-ContinuationSource $f.root $f.module ($plain+[Environment]::NewLine+'// Текст')
        $now=Get-ConfigSourceFingerprint -ExportPath 'src/cf'
        $argsPair=@{PreviousTree=$old.treeObjectId;CurrentTree=$now.treeObjectId;SourceRoot=$f.sourceRoot;ListFile=$list}
        $encoding=[Text.UTF8Encoding]::new($true)
        [IO.File]::WriteAllLines($list,[string[]]@($f.module),$encoding)
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeTrue
        [IO.File]::WriteAllLines($list,[string[]]@($other),$encoding)
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeFalse
        [IO.File]::WriteAllLines($list,[string[]]@($f.module,$f.module),$encoding)
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeFalse
        [IO.File]::WriteAllLines($list,[string[]]@($f.module.ToLowerInvariant()),$encoding)
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeFalse
        [IO.File]::WriteAllLines($list,[string[]]@($f.module),$encoding)
        Write-ContinuationSource $f.root $other 'Процедура Новая() КонецПроцедуры'
        $both=Get-ConfigSourceFingerprint -ExportPath 'src/cf'
        $argsPair.CurrentTree=$both.treeObjectId
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeFalse
        Write-ContinuationSource $f.root $f.module ($plain.Replace('Возврат 2','Возврат 4'))
        $argsPair.CurrentTree=$now.treeObjectId
        Test-ItlEquivalentLoadDelta @argsPair | Should -BeFalse
    }

    It 'requires exact prior loaded evidence and complete delta for <Case>' -ForEach @(
        @{Case='comment';Eligible=$true},@{Case='format';Eligible=$true},@{Case='literal';Eligible=$false},
        @{Case='refresh';Eligible=$false},
        @{Case='mixed';Eligible=$false},@{Case='missing-log';Eligible=$false},@{Case='foreign-tree';Eligible=$false},
        @{Case='forced';Eligible=$false},@{Case='apply-error';Eligible=$true},@{Case='partial-retry';Eligible=$false}
    ) {
        $f=$script:continuationFixture
        $script:Action='check-dev-branch'
        function Get-PlatformPath { (Get-Process -Id $PID).Path }
        $first=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' -Mode Full
        $runId=[guid]::NewGuid().ToString('N')
        $runPath=Join-Path $f.root ".agent-1c/runs/auto-update/$runId.result.json"
        Write-ContinuationJson $runPath @{schemaVersion=2;status='passed';updateResult='НеТребуется';runId=$runId}
        $updates=New-LoadStateUpdates -LoadResult $first
        $updates.enterpriseNormalizationProofVersion=1
        $updates.enterpriseNormalizationStatus='passed'
        $updates.lastEnterpriseAutoUpdateResultPath=$runPath
        $first.enterpriseInvoked=$true
        Update-DevBranchState -State (Read-DevBranchStateFile $f.statePath) -Updates $updates
        $initial=Confirm-DevBranchProductionPreparation -State (Read-DevBranchStateFile $f.statePath) -LoadResult $first -ContentKind configuration -ExportPath 'src/cf'
        $initial.status | Should -BeExactly 'not-required-development'
        $bound=Read-DevBranchStateFile $f.statePath
        $bound.lastGate6Evidence.compilationBinding | Should -Match '^[a-f0-9]{64}$'
        $native=$first.gate6Evidence.steps[0]
        $source=Join-Path $f.sourceRoot $f.module
        $before=[IO.File]::ReadAllText($source)
        $after=$before+[Environment]::NewLine+'// Новый комментарий'
        $mode='Auto'
        switch($Case){
            'refresh' { $script:Action='refresh-dev-branch'; $after=$before.Replace('Возврат 2','Возврат 3') }
            'format' { $after=$before.Replace('Возврат 2','Возврат    2') }
            'literal' { $after=$before.Replace('Возврат 2','Возврат 3') }
            'mixed' { Write-ContinuationSource $f.root 'CommonModules/Прежний/Ext/Module.bsl' 'Функция Значение() Возврат 3; КонецФункции' }
            'missing-log' { Remove-Item -LiteralPath $native.logPath -Force }
            'foreign-tree' { $bound.lastConfigDesignerTreeObjectId=$f.previous.treeObjectId }
            'forced' { $mode='Full' }
            'apply-error' { $f.fault='apply failure' }
            'partial-retry' { $f.fault='partial native failure' }
        }
        Write-ContinuationSource $f.root $f.module $after
        $start=$f.calls.Count
        $loadArgs=@{InfoBasePath=$f.infoBase;InfoBaseKind='file';State=$bound;ExportPath='src/cf';Mode=$mode}
        if($Case -eq 'apply-error'){
            {Load-ConfigFromFiles @loadArgs} | Should -Throw
            @($f.calls|Select-Object -Skip $start|ForEach-Object {$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/UpdateDBCfg','/RollbackCfg')
            return
        }
        $result=Load-ConfigFromFiles @loadArgs
        $commands=@($f.calls|Select-Object -Skip $start|ForEach-Object {$_.arguments[0]})
        $commands | Should -Contain '/LoadConfigFromFiles'
        $commands[-1] | Should -BeExactly '/UpdateDBCfg'
        $result.sourceFingerprint | Should -Not -BeExactly $first.sourceFingerprint
        $step=$result.gate6Evidence.steps[0]
        if($Eligible){
            $commands | Should -Not -Contain '/CheckModules'
            $step.logSha256 | Should -BeExactly $native.logSha256
            $step.equivalentLoad.nativeFingerprint | Should -BeExactly $first.sourceFingerprint
            $step.equivalentLoad.previousReceiptSha256 | Should -BeExactly $first.gate6Evidence.evidenceSha256
            $result.gate6Evidence.editableLoad.treeObjectId | Should -BeExactly $result.sourceTreeObjectId
            $result.gate6Evidence.cleanPassed | Should -BeFalse
        }else{
            $commands | Should -Contain '/CheckModules'
            $step.PSObject.Properties['equivalentLoad'] | Should -BeNullOrEmpty
        }
    }

    It 'retains full findings and the exact legacy refusal through rollback and original owner continuation (native <NativeCode>)' -ForEach @(
        @{NativeCode=101},@{NativeCode=0}
    ) {
        $f=$script:continuationFixture
        $script:ResultPurpose='production'
        # This fixture starts from the exact original corpus. Cadence changes
        # only when the test explicitly requests production preparation.
        $origin=Read-DevBranchStateFile $f.statePath
        $origin.loadReason='branch-copy-seed'
        $origin | Add-Member -NotePropertyName branchSeedConfigurationFingerprint -NotePropertyValue $f.previous.fingerprint
        $origin | Add-Member -NotePropertyName branchSeedSourceKey -NotePropertyValue 'original-seed'
        $origin | Add-Member -NotePropertyName branchSeedSyncId -NotePropertyValue 'original-sync'
        Update-DevBranchState -State $origin -Updates @{loadReason='branch-copy-seed';branchSeedConfigurationFingerprint=$f.previous.fingerprint;branchSeedSourceKey='original-seed';branchSeedSyncId='original-sync'}
        $descriptor='CommonModules/Изменённый.xml'
        $descriptorPath=Join-Path $f.sourceRoot $descriptor
        $original=[IO.File]::ReadAllText($descriptorPath)
        Write-ContinuationSource $f.root $descriptor ($original.Replace('<Server>true</Server>','<Server>false</Server>'))
        Invoke-ContinuationGit $f.root @('add','--all') | Out-Null
        Invoke-ContinuationGit $f.root @('commit','--quiet','-m','unsupported descriptor change') | Out-Null
        $f.current=Get-ConfigSourceFingerprint -ExportPath 'src/cf'
        if($NativeCode -eq 0){$f.fault='zero-code findings'}
        $repairPath=Join-Path $f.root '.agent-1c/verification-repair/current.json'
        Write-ContinuationJson $repairPath @{sessionId='same-repair';attempts=1;maximumAttempts=5;status='active'}
        $repairBefore=[IO.File]::ReadAllBytes($repairPath)
        $failure=try {
            Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' -Mode Full | Out-Null
            $null
        } catch {$_}
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match 'GATE6_CHECK_FAILED.*structural=1 \(1 unique\), compiler=0, unknown=0.*fullFindings='
        $failure.Exception.Message.Length | Should -BeLessThan 2500
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/CheckConfig','/RollbackCfg')
        $f.applied | Should -BeFalse
        [IO.File]::ReadAllBytes($f.database) | Should -Be ([byte[]](1,2,3,4))
        [IO.File]::ReadAllBytes((Join-Path $f.sourceRoot 'ConfigDumpInfo.xml')) | Should -Be $f.cursorBytes
        [IO.File]::ReadAllBytes($repairPath) | Should -Be $repairBefore
        $receiptPaths=@(Get-ChildItem -LiteralPath (Join-Path $f.root 'logs/1c') -Filter '1c-gate6-rejection*.json')
        $receiptPaths | Should -HaveCount 1
        $receipt=Get-Content -LiteralPath $receiptPaths[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $receipt.rollbackConfirmed | Should -BeTrue
        $receipt.mechanism | Should -BeExactly 'rollback-cfg'
        $receipt.rollbackPoint.kind | Should -BeExactly 'db-configuration'
        $receipt.rollbackPoint.baseIdentity | Should -Match '^[a-f0-9]{64}$'
        $receipt.snapshotRestored | Should -BeFalse
        $receipt.cursorRestored | Should -BeTrue
        $receipt.applyStarted | Should -BeFalse
        $receipt.legacyContextAssessment.eligible | Should -BeFalse
        $receipt.legacyContextAssessment.reason | Should -BeExactly ('EXISTING_DESCRIPTOR_OR_PAYLOAD_CHANGED:'+$descriptor)
        $receipt.legacyContextAssessment.path | Should -BeExactly $descriptor
        $receipt.legacyContextAssessment.sourceImpact.changedOwners | Should -Contain 'ОбщийМодуль.Изменённый'
        $receipt.legacyContextAssessment.sourceImpact.impactOwners | Should -Contain 'ОбщийМодуль.Прежний'
        $findings=Get-Content -LiteralPath $receipt.diagnostics.path -Raw -Encoding UTF8 | ConvertFrom-Json
        $findings.exitCode | Should -Be $NativeCode
        $findings.dumpResult | Should -Be $NativeCode
        $findings.findings.knownDiagnosticCount | Should -Be 1
        $findings.findings.knownDiagnostics[0].payload | Should -BeExactly ': "ПрежнийМетод"'
        (Get-FileHash -LiteralPath $receipt.diagnostics.path).Hash.ToLowerInvariant() | Should -BeExactly $receipt.diagnostics.sha256
        $refusal=Get-Content -LiteralPath $receipt.legacyContextAssessment.evidencePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $refusal.reason | Should -BeExactly $receipt.legacyContextAssessment.reason

        # Repair the unsupported fixture delta, then continue through the same
        # owner. No source-impact rule, finding, session or counter is bypassed.
        Write-ContinuationSource $f.root $descriptor $original
        Invoke-ContinuationGit $f.root @('add','--all') | Out-Null
        Invoke-ContinuationGit $f.root @('commit','--quiet','-m','restore descriptor contract') | Out-Null
        $f.fault='';$f.calls.Clear()
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' -Mode Full
        $f.applied | Should -BeTrue
        $result.loaded | Should -BeTrue
        $result.gate6Evidence.cleanPassed | Should -BeFalse
        [IO.File]::ReadAllBytes($repairPath) | Should -Be $repairBefore
    }

    It 'keeps full development compilation without a structural check despite matching MCP evidence' {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' -Mode Full
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        @($f.calls|Where-Object{$_.arguments[0] -eq '/LoadConfigFromFiles'})[0].arguments | Should -Not -Contain '-partial'
        $result.loadModeUsed | Should -BeExactly 'full'
        $f.applied | Should -BeTrue
        $configuration=@($result.gate6Evidence.steps|Where-Object step -eq 'configuration')[0]
        $configuration.nativePassed | Should -BeFalse
        $configuration.status | Should -BeExactly 'not-required-development'
        $configuration.exitCode | Should -BeNullOrEmpty
    }

    It 'keeps compilation and rollback through full development fallback without structural checks' {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $f.fault='partial native failure'
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/RollbackCfg','/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        $loads=@($f.calls|Where-Object{$_.arguments[0] -eq '/LoadConfigFromFiles'})
        $loads.Count | Should -Be 2
        $loads[0].arguments | Should -Contain '-partial'
        $loads[1].arguments | Should -Not -Contain '-partial'
        $loads[1].arguments | Should -Not -Contain '/UpdateDBCfg'
        $result.loadModeUsed | Should -BeExactly 'full-fallback'
        $result.configLoadStatus | Should -BeExactly 'fallback-succeeded'
        $result.partialError | Should -Match 'Original native /LoadConfigFromFiles failed with 101'
        $f.applied | Should -BeTrue
        $configuration=@($result.gate6Evidence.steps|Where-Object step -eq 'configuration')[0]
        $configuration.nativePassed | Should -BeFalse
        $configuration.status | Should -BeExactly 'not-required-development'
        $configuration.exitCode | Should -BeNullOrEmpty
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeExactly $f.current.fingerprint
        $state.customSetting | Should -BeExactly 'сохранить'
    }

    It 'refuses a full fallback module error even when the failed partial had complete MCP coverage' {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $f.fault='partial then module failure'
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw '*CheckModules*'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Contain '/CheckModules'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/UpdateDBCfg'
        @($f.calls|Where-Object{$_.arguments[0] -eq '/RollbackCfg'}).Count | Should -Be 2
        $f.applied | Should -BeFalse
        [IO.File]::ReadAllBytes($f.database) | Should -Be ([byte[]](1,2,3,4))
        [IO.File]::ReadAllBytes((Join-Path $f.sourceRoot 'ConfigDumpInfo.xml')) | Should -Be $f.cursorBytes
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeExactly $f.previous.fingerprint
        $state.lastGate6Evidence.id | Should -BeExactly 'previous-proof'
    }

    It 'does not compare a borrowed partial failure against an unconfirmed previous database baseline' {
        $script:ResultPurpose='production'
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $script:OneCNativeOperationJournal=New-OneCNativeOperationJournal
        $dt=Join-Path $f.root '.agent-1c/enclosing.dt'
        [IO.File]::Copy($f.database,$dt,$true)
        $duty=Register-OneCDatabaseRestorationDuty -State ([pscustomobject]@{infoBaseKind='file';devBranchInfoBasePath=$f.infoBase}) -SnapshotPath $dt -Policy always
        $f.fault='partial native failure'
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw '*GATE6_*'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/LoadConfigFromFiles','/CheckModules','/CheckConfig')
        $f.applied | Should -BeFalse
        $duty.payload.status | Should -BeExactly 'pending'
        (Read-DevBranchStateFile $f.statePath).lastConfigDesignerFingerprint | Should -BeNullOrEmpty
        [IO.File]::ReadAllBytes($dt) | Should -Be ([byte[]](1,2,3,4))
    }

    It 'retains native compilation even with admitted MCP proof and uses one database boundary' {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        $operations=@($f.calls|ForEach-Object{$_.arguments[0]})
        $operations | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        @($f.calls|Where-Object{$_.arguments[0] -eq '/LoadConfigFromFiles'})[0].arguments | Should -Not -Contain '/UpdateDBCfg'
        $f.applied | Should -BeTrue
        $result.loaded | Should -BeTrue
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeExactly $f.current.fingerprint
        $state.configLoadStatus | Should -BeExactly 'passed'
        $state.customSetting | Should -BeExactly 'сохранить'
    }

    It 'refuses changed current MCP inputs after editable load and restores the exact original target for <Fault>' -ForEach @(
        @{Fault='source changed'}
    ) {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $f.fault=$Fault
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw
        $f.applied | Should -BeFalse
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Contain '/RollbackCfg'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/UpdateDBCfg'
        [IO.File]::ReadAllBytes($f.database) | Should -Be ([byte[]](1,2,3,4))
        [IO.File]::ReadAllBytes((Join-Path $f.sourceRoot 'ConfigDumpInfo.xml')) | Should -Be $f.cursorBytes
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeExactly $f.previous.fingerprint
        $state.lastConfigDesignerTreeObjectId | Should -BeExactly $f.previous.treeObjectId
        $state.lastGate6Evidence.id | Should -BeExactly 'previous-proof'
        $state.customSetting | Should -BeExactly 'сохранить'
        if($Fault -eq 'source changed'){[IO.File]::ReadAllText((Join-Path $f.sourceRoot $f.module)) | Should -Match 'позднее изменение'}
    }

    It 'accepts production legacy findings only from the exact original seed corpus' {
        $f=$script:continuationFixture
        $script:ResultPurpose='production'
        $state=Read-DevBranchStateFile $f.statePath
        $state.loadReason='branch-copy-seed'
        $state | Add-Member -NotePropertyName branchSeedConfigurationFingerprint -NotePropertyValue $f.previous.fingerprint
        $state | Add-Member -NotePropertyName branchSeedSourceKey -NotePropertyValue 'original-seed'
        $state | Add-Member -NotePropertyName branchSeedSyncId -NotePropertyValue 'original-sync'
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State $state -ExportPath 'src/cf' -Mode Full
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/CheckConfig','/LoadConfigFromFiles','/CheckModules','/CheckConfig','/UpdateDBCfg')
        $result.gate6Evidence.steps[-1].assessment.status | Should -BeExactly 'accepted-with-preexisting-findings'
        $result.gate6Evidence.steps[-1].nativePassed | Should -BeFalse
        $f.applied | Should -BeTrue
    }

    It 'keeps native checking independent of an unconsumed MCP artifact for <Fault>' -ForEach @(
        @{Fault='receipt changed'},@{Fault='result changed'}
    ) {
        $f=$script:continuationFixture
        Save-ContinuationCoverage $f
        $script:VerificationEvidencePath=$f.evidence
        $f.fault=$Fault
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        $f.applied | Should -BeTrue
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        $result.gate6Evidence.steps[-1].status | Should -BeExactly 'not-required-development'
    }

    It 'retains previous loaded proof only after exact checked rollback and completes the same owner operation after repair' {
        $f=$script:continuationFixture
        $f.fault='module failure'
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw
        [IO.File]::ReadAllBytes($f.database) | Should -Be ([byte[]](1,2,3,4))
        $restored=Read-DevBranchStateFile $f.statePath
        $restored.lastConfigDesignerFingerprint | Should -BeExactly $f.previous.fingerprint
        $restored.lastConfigDesignerTreeObjectId | Should -BeExactly $f.previous.treeObjectId
        $restored.lastConfigDesignerLoadedAt | Should -BeExactly '2026-10-04T00:00:00Z'
        $restored.configLoadStatus | Should -BeExactly 'passed'
        $restored.lastGate6Evidence.id | Should -BeExactly 'previous-proof'
        $f.applied | Should -BeFalse
        $f.fault=''
        $f.calls.Clear()
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State $restored -ExportPath 'src/cf'
        $f.applied | Should -BeTrue
        $result.loaded | Should -BeTrue
        $configuration=@($result.gate6Evidence.steps|Where-Object step -eq 'configuration')[0]
        $configuration.nativePassed | Should -BeFalse
        $configuration.exitCode | Should -BeNullOrEmpty
        $configuration.status | Should -BeExactly 'not-required-development'
        $configuration.exitCode | Should -BeNullOrEmpty
        (Read-DevBranchStateFile $f.statePath).lastConfigDesignerFingerprint | Should -BeExactly $f.current.fingerprint
    }

    It 'does not restore previous proof from uncertain borrowed or changed ownership for <Fault>' -ForEach @(
        @{Fault='restore uncertain'},@{Fault='borrowed failure'},@{Fault='owner drift'}
    ) {
        $f=$script:continuationFixture
        $f.fault=$Fault
        if($Fault -eq 'borrowed failure'){
            $script:OneCNativeOperationJournal=New-OneCNativeOperationJournal
            $dt=Join-Path $f.root '.agent-1c/enclosing.dt'
            [IO.File]::Copy($f.database,$dt,$true)
            $duty=Register-OneCDatabaseRestorationDuty -State ([pscustomobject]@{infoBaseKind='file';devBranchInfoBasePath=$f.infoBase}) -SnapshotPath $dt -Policy always
        }
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeNullOrEmpty
        $state.configLoadStatus | Should -BeExactly 'pending'
        $f.applied | Should -BeFalse
        if($Fault -eq 'borrowed failure'){
            @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/RestoreIB'
            @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/RollbackCfg'
            $duty.payload.status | Should -BeExactly 'pending'
        }
        if($Fault -eq 'restore uncertain'){
            # D3a: the unconfirmed rollback clears the tree proof, so the retry is one strict full load.
            $state.lastConfigDesignerTreeObjectId | Should -BeNullOrEmpty
        }
        if($Fault -eq 'owner drift'){
            $state.devBranchInfoBasePath | Should -BeExactly (Join-Path $f.root 'Другая база')
            $state.customSetting | Should -BeExactly 'поздний выбор'
        }
    }

    It 'does not restore old loaded proof after a started database apply and retries through one full load' {
        $f=$script:continuationFixture
        $f.fault='apply failure'
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw 'Original native /UpdateDBCfg failed*'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg','/RollbackCfg')
        $f.applied | Should -BeFalse
        [IO.File]::ReadAllBytes($f.database) | Should -Be ([byte[]](1,2,3,4))
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeNullOrEmpty
        $state.lastConfigDesignerTreeObjectId | Should -BeNullOrEmpty
        $state.configLoadStatus | Should -BeExactly 'pending'
        $f.fault='';$f.calls.Clear()
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        $result.loadReason | Should -BeExactly 'designer-tree-proof-missing-full-load'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        $f.calls[0].arguments | Should -Not -Contain '-partial'
        $f.applied | Should -BeTrue
        (Read-DevBranchStateFile $f.statePath).lastConfigDesignerTreeObjectId | Should -BeExactly $f.current.treeObjectId
    }

    It 'rolls back an unfinished previous load before any check and keeps the retry partial' {
        $f=$script:continuationFixture
        # A killed run left a candidate in the editable object: the fingerprint is
        # empty while the applied tree is still recorded.
        Update-DevBranchState -State (Read-DevBranchStateFile $f.statePath) -Updates @{lastConfigDesignerFingerprint='';configLoadStatus='pending';lastGate6Evidence=$null}
        [IO.File]::WriteAllBytes($f.database,[byte[]](6,6,6))
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' 6>$null
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/RollbackCfg','/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        $f.calls[0].arguments[0..1] | Should -Be @('/RollbackCfg','/DumpResult')
        $f.calls[1].arguments | Should -Contain '-partial'
        $result.loadModeUsed | Should -BeExactly 'partial'
        $result.gate6Evidence.editableLoad.rollbackPoint.unfinishedPreviousRolledBack | Should -BeTrue
        $f.applied | Should -BeTrue
    }

    It 'keeps an ordinary load after a finished one free of an extra rollback' {
        $f=$script:continuationFixture
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/RollbackCfg'
        $result.gate6Evidence.editableLoad.rollbackPoint.unfinishedPreviousRolledBack | Should -BeFalse
    }

    It 'stops before loading when the unfinished-load rollback fails and continues through one strict full load' {
        $f=$script:continuationFixture
        Update-DevBranchState -State (Read-DevBranchStateFile $f.statePath) -Updates @{lastConfigDesignerFingerprint='';configLoadStatus='pending';lastGate6Evidence=$null}
        $f.fault='rollback refused'
        $failure=try{Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf';$null}catch{$_}
        $failure.Exception.Message | Should -Match '^GATE6_ROLLBACK_RECOVERY_FAILED: The previous load of this object did not finish; no editable load was performed\..*fixture native rollback failed.*strict full load.*reset-dev-branch'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/RollbackCfg')
        $state=Read-DevBranchStateFile $f.statePath
        $state.lastConfigDesignerFingerprint | Should -BeNullOrEmpty
        $state.lastConfigDesignerTreeObjectId | Should -BeNullOrEmpty
        # A persistent rollback failure must not repeat: the retry replaces the object from sources.
        $f.calls.Clear()
        $result=Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Be @('/LoadConfigFromFiles','/CheckModules','/UpdateDBCfg')
        $f.calls[0].arguments | Should -Not -Contain '-partial'
        $result.loadReason | Should -BeExactly 'designer-tree-proof-missing-full-load'
        $f.applied | Should -BeTrue
    }

    It 'rejects legacy finding acceptance after a failed rollback because the retry has no proven tree' {
        $f=$script:continuationFixture
        $script:ResultPurpose='production'
        $state=Read-DevBranchStateFile $f.statePath
        Update-DevBranchState -State $state -Updates @{loadReason='branch-copy-seed';branchSeedConfigurationFingerprint=$f.previous.fingerprint;branchSeedSourceKey='original-seed';branchSeedSyncId='original-sync';lastConfigDesignerFingerprint='';configLoadStatus='pending'}
        $f.fault='rollback refused'
        {Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf'} | Should -Throw '*GATE6_ROLLBACK_RECOVERY_FAILED*'
        $f.fault='';$f.calls.Clear()
        $failure=try{Load-ConfigFromFiles -InfoBasePath $f.infoBase -InfoBaseKind file -State (Read-DevBranchStateFile $f.statePath) -ExportPath 'src/cf' 6>$null;$null}catch{$_}
        $failure.Exception.Message | Should -Match 'GATE6_CHECK_FAILED: step=configuration'
        @($f.calls|ForEach-Object{$_.arguments[0]}) | Should -Not -Contain '/UpdateDBCfg'
        @($f.calls|ForEach-Object{$_.arguments[0]})[0] | Should -Be '/LoadConfigFromFiles'
    }
}

Describe 'Equivalence of native module inputs' {
    BeforeAll {
        . $helperPath -ProjectRoot $repoRoot -Action help *> $null
        function Test-Pair([string]$Old,[string]$New,[string]$Path='CommonModules/Пример/Ext/Module.bsl') {
            Test-ItlEquivalentModuleFile -Path $Path -Before ([Text.Encoding]::UTF8.GetBytes($Old)) -After ([Text.Encoding]::UTF8.GetBytes($New))
        }
    }

    It 'accepts plain comments, safe horizontal whitespace and blank lines' {
        Test-Pair 'Вернуть   = 1; // Просто пояснение' ("// Комментарий`r`n`tВернуть = 1;`r`n`r`n") | Should -BeTrue
        Test-Pair 'Сообщить("https://пример.рф");' '  Сообщить("https://пример.рф"); // ссылка' | Should -BeTrue
        Test-Pair 'Сумма = 1 / 2;' 'Сумма = 1 / 2; // дробь' | Should -BeTrue
    }
    It 'keeps compiler-significant input for <Case>' -ForEach @(
        @{Case='escaped quote';Old='С = "А""//  Б";';New='С = "А""// Б";'}
        @{Case='multiline';Old="С = `"А`n|// Б`";";New="С = `"А`n|// В`";"}
        @{Case='number';Old='З = 1;';New='З = 2; // old'}
        @{Case='separator';Old='А Б';New='АБ'}
        @{Case='directive';Old='#Если Сервер Тогда';New='#Если Клиент Тогда'}
        @{Case='annotation';Old='&НаСервере';New='&НаКлиенте'}
        @{Case='disabled diagnostic';Old='// BSLLS:Off';New='// BSLLS:On'}
        @{Case='special comment';Old='// Описание';New='// @strict-types'}
        @{Case='date literal';Old="А = '20240101';";New="А = '20240201';"}
        @{Case='invisible BOM';Old='Код';New=([char]0xFEFF+'Код')}
        @{Case='add call';Old='// Функция();';New='Функция();'}
        @{Case='physical line';Old="А`nБ";New="А Б"}
    ) {
        Test-Pair $Old $New | Should -BeFalse
    }
    It 'never treats malformed text or an arbitrary BSL path as equivalent' {
        { Test-Pair 'Код' 'Строка = "незавершенная' } | Should -Throw
        { Test-ItlEquivalentModuleFile -Path 'Ext/SessionModule.bsl' -Before ([byte[]]@(255,254)) -After ([byte[]]@(48)) } | Should -Throw
        Test-Pair 'А' '  А' 'unowned/Module.bsl' | Should -BeFalse
    }
    It 'compares only existing values under actual form controls' {
        $path='DataProcessors/Пример/Forms/Форма/Ext/Form.xml'
        $form='<Form xmlns="http://v8.1c.ru/8.3/xcf/logform" xmlns:v8="http://v8.1c.ru/8.1/data/core"><ChildItems><InputField name="Поле" id="1"><Width>10</Width><Title><v8:item><v8:lang>ru</v8:lang><v8:content>Сумма</v8:content></v8:item></Title><DataPath>Объект.Поле</DataPath><Events><Event name="OnChange">Изменение</Event></Events></InputField></ChildItems></Form>'
        $visual=$form.Replace('Сумма','Значение').Replace('>10<','>20<')
        Test-Pair $form $visual $path | Should -BeTrue
        foreach ($other in @($visual.Replace('>ru<','>en<'),$visual.Replace('name="Поле"','name="Другое"'),
            $visual.Replace('Изменение','Новое'),$visual.Replace('Объект.Поле','Объект.Иное'),
            $visual.Replace('id="1"','id="2"'),$visual.Replace('<Width>20</Width>',''),$visual.Replace('>20<','>X<'))) {
            Test-Pair $form $other $path | Should -BeFalse
        }
        Test-Pair $form $visual 'Other/Пример/Forms/Форма/Ext/Form.xml' | Should -BeFalse
        { Test-Pair $form ('<!DOCTYPE Form>'+$visual) $path } | Should -Throw
    }
    It 'permits only localized synonym text for a known object, never a new name or object identifier' {
        $path='Catalogs/Товары.xml'
        $xml='<MetaDataObject xmlns="http://v8.1c.ru/8.3/MDClasses" xmlns:v8="http://v8.1c.ru/8.1/data/core"><Catalog uuid="old"><Properties><Name>Товары</Name><Synonym><v8:item><v8:lang>ru</v8:lang><v8:content>Цены</v8:content></v8:item></Synonym></Properties></Catalog></MetaDataObject>'
        $title=$xml.Replace('Цены','Список цен')
        Test-Pair $xml $title $path | Should -BeTrue
        Test-Pair $xml ($title.Replace('Товары','Номенклатура')) $path | Should -BeFalse
        Test-Pair $xml ($title.Replace('old','new')) $path | Should -BeFalse
        Test-Pair $xml $title 'Configuration.xml' | Should -BeFalse
    }
}
