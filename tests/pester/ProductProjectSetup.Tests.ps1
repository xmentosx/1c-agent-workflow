Describe 'Explicit catalog setup and bootstrap keep one selected context' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot '../../scripts/git-path-list.ps1')
        $RepoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $HelperPath=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        function New-SetupCatalogFixture {
            return @{catalogRevision=('a'*40);inputGitObjectIds=@{};registry=@{schemaVersion=2;hosts=@()};relations=@{schemaVersion=1;relations=@();knowledgeAreas=@{}};catalog=@{schemaVersion=1;products=@(@{productId='pm4';name='PM4';baseConfigurationVersion='PM4'},@{productId='pm5';name='PM5';baseConfigurationVersion='PM5'});projects=@(@{projectId='four';name='Four';productId='pm4'},@{projectId='five';name='Five';productId='pm5'});sources=@();instances=@();profiles=@()}}
        }
    }
    BeforeEach {
        $root=Join-Path $TestDrive ('Local project данные '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c'))
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'),'{"aiRules":{"tools":["codex"]}}',[Text.UTF8Encoding]::new($false))
        . $HelperPath -ProjectRoot $root -Action help *> $null
        . Import-ItlProductProjectSetup
        $CatalogProjectId='';$CatalogProfileId='';$CatalogDecision=''
        $script:LifecycleOperationIsContinuation=$false
        $snapshot=New-SetupCatalogFixture
        $script:ItlMcpRegistryOperation=@{attempted=$true;snapshot=$snapshot.registry;error=$null;catalogAttempted=$true;catalogSnapshot=$snapshot;catalogError=$null}
        . Import-ItlMemory
        Mock Get-ItlMemoryHome {Join-Path $TestDrive 'No common Cognee configured'}
        Mock Read-InitRequired {throw 'Unexpected additional local question'}
        Mock Read-InitBaseConfigurationVersion {throw 'Unexpected PM4/PM5 question'}
    }
    AfterEach {Remove-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue}
    It 'prepares a local <AnswerMode> target before any registry, remote MCP or native work' -ForEach @(
        @{AnswerMode='wizard'}
        @{AnswerMode='json'}
    ) {
        $InitMode=$AnswerMode
        $AgentTarget='codex'
        $basePath=Join-Path $root 'Нетиповая база'
        $platform='C:\Программы 1С\bin\1cv8.exe'
        Mock Read-ItlProductProjectSnapshot {throw 'Network on local initialization'}
        Mock Read-InitPlatformPath {return $platform}
        Mock Read-InitYesNo {return $true}
        Mock Read-InitInfoBaseKind {return 'file'}
        Mock Read-InitWizardFileInfoBaseAnswers {[pscustomobject]@{sourceInfoBasePath=$basePath; sourceUsesRepository=$false}}
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Confirm-InitWizardAnswers {return $true}
        if($AnswerMode -eq 'json'){
            $InitAnswersPath=Join-Path $root 'Ответы мастера.json'
            $raw=@{catalogMode='local';agentTarget='codex';platformPath=$platform;infoBaseKind='file';sourceInfoBasePath=$basePath;sourceUsesRepository=$false;sourceInfoBaseUnsafeActionProtectionMode='manual-confirm'}
            [IO.File]::WriteAllText($InitAnswersPath, ($raw | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        }
        Prepare-InitProjectSettings
        $script:PreparedInitProjectAnswers.catalogMode | Should -BeExactly 'local'
        $script:PreparedInitProjectAnswers.vibecoding1cMcpSetupDuringInit | Should -BeFalse
        $script:PreparedInitProjectAnswers.sourceInfoBasePath | Should -BeExactly $basePath
        Read-ProjectConfig
        Test-ItlLocalProject | Should -BeTrue
        Get-BaseConfigurationVersion | Should -BeNullOrEmpty
        Test-ProductDocsMcpAllowed | Should -BeFalse
        Get-ItlProductProjectBinding | Should -BeNullOrEmpty
        Get-ItlProductProjectTransitionSelection | Should -BeNullOrEmpty
        (Invoke-ItlProductProjectCommand context).status | Should -BeExactly 'local'
        Mock Get-Vibecoding1cMcpStatusSummary { throw 'Unexpected registry status' }
        Write-Vibecoding1cMcpStatusLines
        Should -Invoke Get-Vibecoding1cMcpStatusSummary -Times 0
        Prepare-ConfiguredInitProjectSettings
        Test-ItlLocalProject | Should -BeTrue
        Get-SourceInfoBasePath | Should -BeExactly $basePath
        Sync-ItlVanessaLibraries
        $libs=Join-Path $root 'tests\features\Libraries\ITL'
        Test-Path -LiteralPath (Join-Path $libs 'Core') | Should -BeTrue
        foreach($family in 'PM4','PM5'){Test-Path -LiteralPath (Join-Path $libs $family) | Should -BeFalse}
        Should -Invoke Read-ItlProductProjectSnapshot -Times 0
    }
    It 'does not let local answers erase an explicit catalog choice or binding' {
        foreach($key in 'projectId','catalogProfileId'){
            $answers=@{catalogMode='local'}
            $answers[$key]='five'
            {Resolve-ItlProductProjectInitAnswers ([pscustomobject]$answers)}|Should -Throw '*CATALOG_INIT_MODE_CONFLICT*'
        }
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate five)
        {Resolve-ItlProductProjectInitAnswers ([pscustomobject]@{catalogMode='local'})}|Should -Throw '*CATALOG_INIT_MODE_CONFLICT*'
        (Get-ItlProductProjectBinding).projectId | Should -BeExactly 'five'
    }
    It 'resolves a voluntary later catalog binding while retaining the local project and the configured target' {
        Set-ProjectBaseConfigurationVersion -Version '' -LocalProject
        $target=Join-Path $root 'Нетиповая ИБ'
        $config=Read-ItlProductProjectConfig
        $config['sourceInfoBasePath']=$target
        Write-Utf8Text $script:ConfigPath ($config | ConvertTo-Json -Depth 10)
        Read-ProjectConfig
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate four)
        Read-ProjectConfig
        Test-ItlLocalProject | Should -BeFalse
        Get-BaseConfigurationVersion | Should -BeExactly 'PM4'
        (Get-ItlProductProjectBinding).projectId | Should -BeExactly 'four'
        Get-ConfigValue -Path sourceInfoBasePath | Should -BeExactly $target
    }
    It 'discovers disabled references for an unregistered local target without changing its identity' {
        Set-ProjectBaseConfigurationVersion -Version '' -LocalProject
        $snapshot.registry.hosts=@(@{hostId='source';configurations=@(@{id='corp';configurationName='PM5 CORP'});servers=@(@{id='code';scope='project';configId='corp';family='vibecoding1c';url='http://source.invalid:22100/mcp'})})
        $snapshot.catalog.sources=@(@{sourceId='corp-code';role='code';endpoint=@{hostId='source';serverId='code';configId='corp'};origin=@{productId='pm5'}})
        $snapshot.catalog.products[1].roles=@{code=@{mode='own';sourceId='corp-code'}}
        Mock Write-ItlOnDemandMcpClientConfig {}
        Mock Sync-ItlUiToolsMcp {}
        Mock Refresh-Vibecoding1cMcpRegistry {throw 'Must reuse pinned operation'}
        Sync-ItlClientMcpConfig -Client codex
        $names=@((Invoke-ItlCodexReferenceMcpSwitch reference-list).servers)
        $names.Count | Should -Be 1
        $names[0].name | Should -Match '^itl-ref-pm5-code-'
        $names[0].enabled | Should -BeFalse
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-enable $names[0].name
        $script:ItlMcpRegistryOperation.error=[InvalidOperationException]::new('registry offline')
        $script:ItlMcpRegistryOperation.catalogError=[InvalidOperationException]::new('CATALOG_REFRESH_UNAVAILABLE: offline')
        Sync-ItlClientMcpConfig -Client codex
        (Invoke-ItlCodexReferenceMcpSwitch reference-list).servers[0].enabled | Should -BeTrue
        Get-ItlProductProjectBinding | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
        Test-ProductDocsMcpAllowed | Should -BeFalse
    }
    It 'keeps local Code and Graph choices separate across catalog loss, recovery and a replacement index' {
        Set-ProjectBaseConfigurationVersion -Version '' -LocalProject
        $projectFile=Join-Path $root '.agent-1c/project.json'
        $before=(Get-FileHash -LiteralPath $projectFile).Hash
        $corp=@{id='corp';configurationName='ПМ КОРП';configurationVersion='5.0.3.90'}
        $provider=@{hostId='source';configurations=@($corp);servers=@()}
        $snapshot.registry.hosts=@($provider)
        $product=$snapshot.catalog.products[1]
        $product.roles=@{}
        foreach($role in 'code','graph'){
            $provider.servers+=@{id=$role;scope='project';configId='corp';family='vibecoding1c';url="http://source.invalid/$role"}
            $snapshot.catalog.sources+=@{sourceId="corp-$role";role=$role;origin=@{productId='pm5'};endpoint=@{hostId='source';serverId=$role;configId='corp'}}
            $product.roles[$role]=@{mode='own';sourceId="corp-$role"}
        }
        Mock Write-ItlOnDemandMcpClientConfig {}
        Mock Sync-ItlUiToolsMcp {}
        Mock Refresh-Vibecoding1cMcpRegistry {throw 'Unexpected second registry refresh'}
        Sync-ItlClientMcpConfig -Client codex
        $refs=(Invoke-ItlCodexReferenceMcpSwitch reference-list).servers
        $refs.Count | Should -Be 2
        @($refs | Where-Object enabled).Count | Should -Be 0
        $code=($refs | Where-Object name -Like 'itl-ref-pm5-code-*').name
        $graph=($refs | Where-Object name -Like 'itl-ref-pm5-graph-*').name
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-enable $code
        ((Invoke-ItlCodexReferenceMcpSwitch reference-list).servers | Where-Object enabled).name | Should -BeExactly $code
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-disable $code
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-enable $graph
        $snapshot.stale=$true
        $script:ItlMcpRegistryOperation.error=[TimeoutException]::new('registry offline')
        Sync-ItlClientMcpConfig -Client codex
        ((Invoke-ItlCodexReferenceMcpSwitch reference-list).servers | Where-Object enabled).name | Should -BeExactly $graph
        $snapshot.stale=$false
        $script:ItlMcpRegistryOperation.error=$null
        $corp.configurationVersion='5.0.3.94'
        $report=Sync-ItlClientMcpConfig -Client codex 6>&1
        ($report -join ' ') | Should -Match 'ПМ КОРП 5\.0\.3\.94'
        ((Invoke-ItlCodexReferenceMcpSwitch reference-list).servers | Where-Object enabled).name | Should -BeExactly $graph
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-disable $graph
        Sync-ItlClientMcpConfig -Client codex
        @((Invoke-ItlCodexReferenceMcpSwitch reference-list).servers | Where-Object enabled).Count | Should -Be 0
        $null=Invoke-ItlCodexReferenceMcpSwitch reference-enable $graph
        $snapshot.catalog.sources[1].namespace='replacement'
        Sync-ItlClientMcpConfig -Client codex
        $after=(Invoke-ItlCodexReferenceMcpSwitch reference-list).servers
        $after.Count | Should -Be 2
        $after.name | Should -Contain $code
        $after.name | Should -Not -Contain $graph
        @($after | Where-Object enabled).Count | Should -Be 0
        { Invoke-ItlCodexReferenceMcpSwitch reference-enable $graph } | Should -Throw '*CATALOG_REFERENCE_UNKNOWN*'
        (Get-FileHash -LiteralPath $projectFile).Hash | Should -BeExactly $before
        (Invoke-ItlProductProjectCommand context).sourceAuthority | Should -BeExactly 'target-configuration'
        Get-ItlProductProjectBinding | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
    }
    It 'continues a bound checkout without private cache only on offline local startup' {
        $candidate=Select-ItlProductProjectCandidate five
        Set-ItlProductProjectBinding -Binding $candidate.binding -Expected $null
        Read-ProjectConfig
        $script:ItlMcpRegistryOperation.catalogError=[InvalidOperationException]::new('CATALOG_REFRESH_UNAVAILABLE: no snapshot')
        $script:ItlMcpRegistryOperation.catalogSnapshot=$null
        $script:ItlMcpRegistryOperation.snapshot=$null
        {Initialize-ItlProductProjectContext -StartupAction check-dev-branch}|Should -Throw '*CATALOG_REFRESH_UNAVAILABLE*'
        $script:ItlMcpRegistryOperation.catalogRefreshError=[TimeoutException]::new('fixture offline')
        foreach($localAction in @('new-dev-branch','check-dev-branch','export-dev-branch-result')){
            $observed=@(Initialize-ItlProductProjectContext -StartupAction $localAction 3>&1)
            ($observed -join '') | Should -Match 'Catalog offline'
        }
        {Initialize-ItlProductProjectContext}|Should -Throw '*CATALOG_REFRESH_UNAVAILABLE*'
        {Initialize-ItlProductProjectContext -StartupAction sync-client-mcp}|Should -Throw '*CATALOG_REFRESH_UNAVAILABLE*'
        (Get-ItlProductProjectBinding).projectId | Should -BeExactly 'five'
        Get-ItlProductProjectOperationContext | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
    }
    It 'continues locally without reusing a different <Changed> during a catalog outage' -ForEach @(
        @{Changed='projectId';Value='other'}
        @{Changed='profileId';Value='special'}
    ) {
        $candidate=Select-ItlProductProjectCandidate five
        $context=$candidate.context
        Write-ItlProductProjectRecord applied @{
            schemaVersion=1;projectRoot=$root;catalogRevision=$snapshot.catalogRevision
            context=$context;contextHash=(Get-ItlCatalogHash $context);configurationState='configured'
        }
        $next=@{}+$candidate.binding
        $next[$Changed]=$Value
        Set-ItlProductProjectBinding -Binding $next -Expected $null
        $saved=(Get-FileHash -LiteralPath (Get-ItlProductProjectPath applied)).Hash
        Mock Write-ItlClientMcpEndpointSet {throw 'No client writes on an offline startup'}
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw [TimeoutException]::new('registry timeout')}
        Mock Read-ItlProductCatalogSnapshot {if(!$cached){throw 'no cache'};return [pscustomobject]$snapshot}
        foreach($cached in $true,$false){
            $script:ItlMcpRegistryOperation=@{attempted=$false;snapshot=$null;error=$null;catalogPinnedRevision=$snapshot.catalogRevision}
            foreach($actionName in 'check-dev-branch','export-dev-branch-result'){
                $messages=@(Initialize-ItlProductProjectContext -StartupAction $actionName 3>&1)
                ($messages -join ' ') | Should -Match 'Catalog offline'
                Get-ItlProductProjectOperationContext | Should -BeNullOrEmpty
            }
            {Initialize-ItlProductProjectContext -StartupAction sync-client-mcp} | Should -Throw '*CATALOG_REFRESH_UNAVAILABLE*'
            {Get-ItlProductProjectSetupContext} | Should -Throw '*CATALOG_BINDING_CONFLICT*'
            $report=Invoke-ItlProductProjectCommand context -AsJson | ConvertFrom-Json
            $report.status | Should -BeExactly 'binding-mismatch'
            $report.sourceAuthority | Should -BeExactly 'target-configuration'
            foreach($key in 'projectId','sources','roles','links','integrationDefaults'){
                $report.PSObject.Properties.Name | Should -Not -Contain $key
            }
            if($cached -and $Changed -eq 'profileId'){
                (Get-Vibecoding1cMcpStatusSummary).catalogProject | Should -BeExactly 'five/special'
            }
            (Get-ItlProductProjectBinding)[$Changed] | Should -BeExactly $Value
            (Get-FileHash -LiteralPath (Get-ItlProductProjectPath applied)).Hash | Should -BeExactly $saved
        }
        Should -Invoke Update-Vibecoding1cMcpRegistryCheckout -Times 2 -Exactly
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
        # A new operation can resolve the selected identity when access returns.
        $snapshot.catalog.projects+=@{projectId='other';name='Other';productId='pm5'}
        $snapshot.catalog.profiles=@(@{profileId='special';productId='pm5';name='Special'})
        $script:ItlMcpRegistryOperation=@{attempted=$true;snapshot=$snapshot.registry;error=$null;catalogAttempted=$true;catalogSnapshot=$snapshot;catalogError=$null}
        (Get-ItlProductProjectOperationContext)[$Changed] | Should -BeExactly $Value
    }
    It 'reports Mantis and SPPR of the component being worked on' {
        $snapshot.catalog.instances=@(@{instanceId='tracker';type='mantis';url='https://example.invalid/mantis'})
        $snapshot.catalog.projects[1].links=@{mantis=@{instanceId='tracker';projectIds=@(5);searchProjectIds=@(5)}}
        $snapshot.catalog.projects[0].links=@{mantis=@{instanceId='tracker';projectIds=@(4);searchProjectIds=@(4)}}
        $fourth=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId=$snapshot.catalog.projects[0].projectId;productId='pm4'}
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate five)
        $config=Read-Utf8Text $script:ConfigPath | ConvertFrom-Json
        $config | Add-Member components @(
            @{componentId='main';kind='onec-configuration';path='src/cf'}
            @{componentId='four';kind='onec-configuration';path='src/конфигурация четыре';productProject=$fourth}
            @{componentId='alone';kind='onec-configuration';path='src/alone'})
        Write-Utf8TextAtomic $script:ConfigPath ($config|ConvertTo-Json -Depth 20)
        Read-ProjectConfig
        $published=[pscustomobject]$snapshot
        Mock Read-ItlProductProjectSnapshot {throw 'Context must not refresh registry'}
        Mock Read-ItlLocalProductCatalog {$published}
        $all=Invoke-ItlProductProjectCommand context
        @($all.components|ForEach-Object {"$($_.componentId)=$($_.productId)"}) | Should -Be @('main=pm5','four=pm4','alone=')
        (Invoke-ItlProductProjectCommand context -ComponentId main).integrationDefaults.mantisSearch.filters.project_ids | Should -Be @(5)
        $report=Invoke-ItlProductProjectCommand context -ComponentPath 'src/конфигурация четыре/Модуль.bsl'
        $report.componentId | Should -BeExactly four
        $report.integrationDefaults.mantisSearch.filters.project_ids | Should -Be @(4)
        $alone=Invoke-ItlProductProjectCommand context -ComponentId alone
        $alone.status | Should -BeExactly local
        $alone.PSObject.Properties.Name | Should -Not -Contain links
        Mock Read-ItlLocalProductCatalog {$null}
        $offline=Invoke-ItlProductProjectCommand context -ComponentId four
        $offline.status | Should -BeExactly registry-unavailable
        $offline.PSObject.Properties.Name | Should -Not -Contain links
        (Invoke-ItlProductProjectCommand context -ComponentId main).projectId | Should -BeExactly five
    }
    It 'exposes applied project and registry source differences without network or state writes' {
        $snapshot.registry.hosts=@(@{hostId='source';configurations=@(@{id='typical';configurationName='PM5 CORP';configurationVersion='5.0.3.59';indexedAt='2026-10-21T00:00:00Z';nightlyIndexStatus='succeeded'});servers=@(@{id='code';scope='project';configId='typical';family='vibecoding1c';url='http://source.invalid:22100/mcp'})})
        $snapshot.catalog.sources=@(@{sourceId='typical-code';role='code';endpoint=@{hostId='source';serverId='code';configId='typical'};origin=@{productId='pm5'}})
        $snapshot.catalog.products[1].roles=@{code=@{mode='own';sourceId='typical-code'}}
        $snapshot.catalog.projects[1].customized=$true
        $snapshot.catalog.projects[1].customizations=@{summary='Расчёт заказчика';references=@('https://docs.invalid/customer')}
        $snapshot.catalog.projects[1].roles=@{code=@{mode='inherit';usage='base-product';limitations=@{summary='Типовой MCP не содержит доработок'}}}
        $candidate=Select-ItlProductProjectCandidate five
        $null=Invoke-ItlProductProjectAssociation $candidate
        $protected=@($script:ConfigPath,(Get-ItlProductProjectPath applied),(Get-ItlProductProjectPath operation),(Get-ItlManagedMcpStatePath),(Get-Vibecoding1cMcpSelectionPath))+@(Get-ItlClientMcpConfigPaths codex)
        $before=@{};foreach($path in $protected){$before[$path]=Get-ItlMcpFileState $path}
        Mock Read-ItlProductProjectSnapshot {throw 'Context must not refresh registry'}
        $report=Invoke-ItlProductProjectCommand context
        $report.projectId|Should -Be five
        $report.productId|Should -Be pm5
        $report.projectDifferences.customizations.summary|Should -Be 'Расчёт заказчика'
        $report.sources[0].usage|Should -Be base-product
        $report.sources[0].registry.configurationVersion|Should -Be '5.0.3.59'
        $report.sources[0].registry.provenance|Should -Be registry
        $report.sources[0].origin.productId|Should -Be pm5
        $report.sources[0].nativeReadiness|Should -Be unverified
        $path=Join-Path $root 'наблюдение MCP с пробелом.json'
        $ctx=$candidate.context
        $read=@{request=@{id=2;method='tools/call';params=@{name='get_module_structure';arguments=@{module_path='CommonModules/Модуль/Ext/Module.bsl'}}};response=@{id=2;result=@{structuredContent=@{status='success';data=@{name='Модуль'}}}}}
        @{schemaVersion=1;catalogRevision=$ctx.catalogRevision;settingsHash=$ctx.settingsHash;roles=@{code=@{endpoint=$ctx.endpointIntents.code.url;checkedAt='2026-10-21T00:00:00Z';transport='external-probe';read=$read}}}|ConvertTo-Json -Depth 20|Set-Content -LiteralPath $path -Encoding UTF8
        $proof=Invoke-ItlProductProjectCommand context -RecordPath $path
        $proof.sourceObservations.roles.code.binding|Should -Be matched
        $proof.sourceObservations.roles.code.clientActivation|Should -Be unverified
        foreach($file in $protected){(Get-ItlMcpFileState $file)|Should -BeExactly $before[$file]}
        Should -Invoke Read-ItlProductProjectSnapshot -Times 0
    }
    It 'prints nested <Scenario> context as UTF-8 JSON through the actual <EntryAction> child CLI' -ForEach @(
        @{Scenario='custom';EntryAction='vibecoding1c-mcp-status'},
        @{Scenario='prof';EntryAction='vibecoding1c-mcp-status'},
        @{Scenario='custom';EntryAction='vibecoding1c-mcp-select'},
        @{Scenario='prof';EntryAction='vibecoding1c-mcp-select'}
    ) {
        $snapshot.catalog.products[1].name='PM5 КОРП'
        $snapshot.registry.hosts=@(@{hostId='typical';configurations=@(@{id='corp';configurationName='УправлениеПроектамиКОРП';configurationVersion='5.0.3.59';indexedAt='2026-10-21T00:00:00Z';nightlyIndexStatus='succeeded'});servers=@(
            @{id='code';scope='project';configId='corp';family='vibecoding1c';url='http://source.invalid:22100/mcp'},
            @{id='graph';scope='project';configId='corp';family='vibecoding1c';url='http://source.invalid:22101/mcp/'}
        )})
        $snapshot.catalog.sources=@('code','graph'|ForEach-Object {@{sourceId=('typical-'+$_);role=$_;endpoint=@{hostId='typical';serverId=$_;configId='corp'};origin=@{productId='pm5'}}})
        $usage=if($Scenario -eq 'custom'){'base-product'}else{'reference-product'}
        $limitations=if($Scenario -eq 'custom'){'Типовой MCP не содержит доработок'}else{'Проверять исключённые функции по карте ПРОФ'}
        $snapshot.catalog.projects[1].roles=@{code=@{mode='own';sourceId='typical-code';usage=$usage;limitations=@{summary=$limitations}};graph=@{mode='own';sourceId='typical-graph';usage=$usage;limitations=@{summary=$limitations}}}
        $snapshot.catalog.projects[1].name='Проект с пробелом '+$Scenario
        $snapshot.catalog.projects[1].customized=($Scenario -eq 'custom')
        if($Scenario -eq 'custom'){$snapshot.catalog.projects[1].customizations=@{summary='Расчёт заказчика';references=@('https://docs.invalid/customer')}}
        else {$snapshot.catalog.products+=@{productId='prof';name='PM5 ПРОФ';baseConfigurationVersion='PM5'};$snapshot.catalog.projects[1].productId='prof'}
        $snapshot.catalog.projects[0].name='UNSELECTED_PROJECT_MUST_NOT_LEAK'
        $candidate=Select-ItlProductProjectCandidate five
        $null=Invoke-ItlProductProjectAssociation $candidate
        $ctx=$candidate.context
        $read=@{request=@{id=2;method='tools/call';params=@{name='get_module_structure';arguments=@{module_path='CommonModules/Модуль/Ext/Module.bsl'}}};response=@{id=2;result=@{structuredContent=@{status='success';data=@{name='Модуль'}}}}}
        $recordPath=Join-Path $root 'наблюдение MCP с пробелом.json'
        Write-Utf8TextAtomic $recordPath (@{schemaVersion=1;catalogRevision=$ctx.catalogRevision;settingsHash=$ctx.settingsHash;roles=@{code=@{endpoint=$ctx.endpointIntents.code.url;checkedAt='2026-10-21T00:00:00Z';transport='external-probe';read=$read}}}|ConvertTo-Json -Depth 20)
        $protected=@($script:ConfigPath,(Get-ItlProductProjectPath applied),(Get-ItlProductProjectPath operation),(Get-ItlManagedMcpStatePath),(Get-Vibecoding1cMcpSelectionPath))
        $before=@{};foreach($path in $protected){$before[$path]=@{sha=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash;mtime=(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks}}
        $probe=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action',$EntryAction,'-CatalogAction','context','-CatalogRecordPath',$recordPath)
        $probe.exitCode|Should -Be 0 -Because $probe.combinedText
        $text=$probe.stdout -join [Environment]::NewLine
        $text|Should -Not -Match 'System.Collections|UNSELECTED_PROJECT_MUST_NOT_LEAK'
        $report=$text|ConvertFrom-Json -ErrorAction Stop
        $report.project|Should -BeExactly ('Проект с пробелом '+$Scenario)
        $report.productId|Should -BeExactly $candidate.binding.productId
        $report.projectDifferences.customized|Should -Be ($Scenario -eq 'custom')
        if($Scenario -eq 'custom'){$report.projectDifferences.customizations.summary|Should -BeExactly 'Расчёт заказчика';$report.projectDifferences.customizations.references|Should -Be @('https://docs.invalid/customer')}
        @($report.sources).Count|Should -Be 2
        foreach($source in $report.sources){
            $source.origin.productId|Should -BeExactly pm5
            $source.origin.productName|Should -BeExactly 'PM5 КОРП'
            $source.usage|Should -BeExactly $usage
            $source.limitations.summary|Should -BeExactly $limitations
            $source.registry.configurationName|Should -BeExactly 'УправлениеПроектамиКОРП'
            $source.registry.configurationVersion|Should -BeExactly '5.0.3.59'
            $source.registry.indexedAt|Should -BeExactly '2026-10-21T00:00:00Z'
            $source.registry.provenance|Should -BeExactly registry
            $source.nativeReadiness|Should -BeExactly unverified
        }
        $report.sourceObservations.roles.code.binding|Should -BeExactly matched
        $report.sourceObservations.roles.code.clientActivation|Should -BeExactly unverified
        $report.activeClientContext|Should -BeExactly unverified
        foreach($path in $protected){(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash|Should -BeExactly $before[$path].sha;(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks|Should -Be $before[$path].mtime}
    }
    It 'prints unbound context as JSON without creating an association' {
        $probe=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','vibecoding1c-mcp-status','-CatalogAction','context')
        $probe.exitCode|Should -Be 0 -Because $probe.combinedText
        $report=($probe.stdout -join [Environment]::NewLine)|ConvertFrom-Json -ErrorAction Stop
        $report.status|Should -BeExactly unbound
        $report.continuation|Should -BeExactly 'Use catalog select/preview explicitly.'
        Read-ItlProductProjectRecord applied|Should -BeNullOrEmpty
        (Read-Utf8Text $script:ConfigPath)|Should -Not -Match 'productProject'
    }
    It 'previews the imported alias masks as additions to an otherwise unchanged legacy Kilo receipt' {
        $snapshot.registry.hosts=@(@{hostId='source';configurations=@(@{id='typical'});servers=@(@{id='code';scope='project';configId='typical';family='vibecoding1c';url='http://source.invalid:22100/mcp'})})
        $snapshot.catalog.sources=@(@{sourceId='typical-code';role='code';endpoint=@{hostId='source';serverId='code';configId='typical'}})
        $snapshot.catalog.products[1].roles=@{code=@{mode='own';sourceId='typical-code'}}
        $script:Config.aiRules.tools=@('kilocode')
        Write-Utf8TextAtomic $script:ConfigPath ($script:Config|ConvertTo-Json -Depth 10)
        $candidate=Select-ItlProductProjectCandidate five
        $null=Invoke-ItlProductProjectAssociation $candidate
        $endpoints=@((New-ItlProductProjectPreview $candidate.context @('kilocode')).requests[0].endpoints)
        # Model the old writer/receipt, without changing the selected context.
        Write-ItlClientMcpEndpoints -Client kilocode -Owner vibecoding1c -Endpoints $endpoints *> $null
        $statePath=Get-ItlManagedMcpStatePath
        $legacyState=Read-Utf8Text $statePath|ConvertFrom-Json
        $legacyState.lastWritten.'kilocode/vibecoding1c'.PSObject.Properties.Remove('onec-code-metadata-mcp')
        Write-Utf8TextAtomic $statePath ($legacyState|ConvertTo-Json -Depth 20)
        $applied=Read-ItlProductProjectRecord applied
        $applied.proof=Get-ItlProductProjectClientProof @(@{client='kilocode';owner='vibecoding1c';endpoints=$endpoints})
        Write-ItlProductProjectRecord applied $applied
        $preview=New-ItlProductProjectPreview $candidate.context @('kilocode')
        $additions=@($preview.changes|Where-Object name -eq 'onec-code-metadata-mcp')
        $additions.Count|Should -Be 1 -Because ($preview.changes|ConvertTo-Json -Depth 4 -Compress)
        $additions[0].status|Should -BeExactly addition
        Test-ItlProductProjectPreviewClientChanges $preview|Should -BeTrue
    }
    It 'keeps select restore later and pending catalog records out of legacy MCP enrollment' -Tag CatalogLegacyEnrollment {
        $path=Get-Vibecoding1cMcpSelectionPath
        Mock Get-Vibecoding1cMcpSelectionCompleteness {throw 'Catalog preferences triggered legacy readiness'}
        $candidate=Select-ItlProductProjectCandidate five
        $null=Invoke-ItlProductProjectAssociation $candidate
        @((Read-Utf8Text $path|ConvertFrom-Json).PSObject.Properties.Name)|Should -Be @('productProject')
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'catalog association').preserved|Should -BeTrue
        $null=Invoke-ItlProductProjectRecovery restore
        Test-Path -LiteralPath $path|Should -BeFalse
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'restored association').preserved|Should -BeTrue
        # Historical preference remains readable but no longer bypasses the
        # mandatory transition. This test owns only legacy enrollment isolation.
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'explicit later').preserved|Should -BeTrue
        $before=Read-ItlProductProjectSetting selection
        $desired=ConvertTo-ItlCatalogCanonicalValue $before
        $desired['pendingCatalogRecords']=@(@{collection='projects';record=@{projectId='pending';productId='pm5';name='Pending'};status='unsubmitted'})
        Set-ItlProductProjectSetting selection $desired $before
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'retained draft').preserved|Should -BeTrue
        (Read-ItlProductProjectSetting selection).associationOffer|Should -Be later
        Should -Invoke Get-Vibecoding1cMcpSelectionCompleteness -Times 0
    }
    It 'preserves the native legacy body and its integrity failure across catalog apply and restore' -Tag CatalogLegacyEnrollment {
        $path=Get-Vibecoding1cMcpSelectionPath
        $legacy=@{schemaVersion=1;servers=@(@{id='code';enabled=$true;provider='remote';configId='original'});updatedAt='unchanged-native-time';custom=@{keep='exact'}}
        Write-Vibecoding1cMcpJsonFile $path $legacy
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        $raw=ConvertTo-ItlCatalogCanonicalValue (Read-Utf8Text $path|ConvertFrom-Json)
        $raw.Remove('productProject')
        (Get-ItlCatalogHash $raw)|Should -Be (Get-ItlCatalogHash $legacy)
        Set-ItlProductProjectSetting selection $null @{associationOffer='later'}
        (Get-ItlCatalogHash (Read-Utf8Text $path|ConvertFrom-Json))|Should -Be (Get-ItlCatalogHash $legacy)
        Mock Get-Vibecoding1cMcpSelectionCompleteness {return [pscustomobject]@{isComplete=$false;reasons=@('configured endpoint unavailable')}}
        Mock Get-Vibecoding1cMcpSelectedClientConfigNames {return @('1c-code-metadata-mcp')}
        Mock Get-Vibecoding1cMcpReadyClientConfigNames {return @()}
        {Invoke-AiRules1cManagedMcpConfigReconcile}|Should -Throw '*ITL_MCP_RECONCILE_INTEGRITY_FAILED*'
        Should -Invoke Get-Vibecoding1cMcpSelectionCompleteness -Times 1
    }
    It 'reconciles a catalog-bound Codex project with legacy selection and reference MCPs' -Tag CatalogMcpReconcile {
        git -C $root init --quiet
        $legacy = @{schemaVersion=1;servers=@(@{id='code';enabled=$true;provider='remote';configId='five'})}
        Write-Vibecoding1cMcpJsonFile (Get-Vibecoding1cMcpSelectionPath) $legacy
        $candidate = Select-ItlProductProjectCandidate five
        Set-ItlProductProjectSetting binding $candidate.binding $null
        Set-ItlProductProjectOperationContext $candidate.context
        $required = '1c-code-metadata-mcp'
        $references = @(
            'itl-ref-erppm5-lts-code-23b7d7a290ac','itl-ref-erppm5-lts-graph-b29e9b43d886',
            'itl-ref-pm4-corp-code-5d0570e00cf6','itl-ref-pm4-corp-graph-74a09d9899ab',
            'itl-ref-unfpm5-code-3163983bcb4e','itl-ref-unfpm5-graph-34c0d3f19cb7'
        )
        Mock Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{isComplete=$true;reasons=@()} }
        Mock Get-Vibecoding1cMcpReadyClientConfigNames { @($required) }
        Mock Get-Vibecoding1cMcpSelectedClientConfigNames { @($required) }
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {
            @{
                allEndpoints=@(@{name=$required;url='https://project.invalid/mcp'})
                referenceIntents=@($references | ForEach-Object { @{name=$_;url="https://reference.invalid/$_"} })
            }
        }

        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'catalog apply').reconciled | Should -BeTrue
        $path = Join-Path $root '.codex/config.toml'
        $ownerPath = Get-ItlManagedMcpStatePath
        $appliedPath = Get-ItlProductProjectPath applied
        $before = Get-ItlMcpFileState $path
        $beforeApplied = Get-ItlMcpFileState $appliedPath
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'catalog no-op').reconciled | Should -BeTrue
        (Get-ItlMcpFileState $path) | Should -BeExactly $before
        (Get-ItlMcpFileState $appliedPath) | Should -BeExactly $beforeApplied

        $script:ItlWorkflowPostCopyDefersClientSurfaces = $true
        try {
            Register-ItlProductProjectPostCopyVerification
            Should -Invoke Get-Vibecoding1cMcpClientConfigEndpointSet -Times 2 -Exactly
            (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'catalog post-copy reuse').reconciled | Should -BeTrue
            Should -Invoke Get-Vibecoding1cMcpClientConfigEndpointSet -Times 2 -Exactly
        } finally {
            Remove-Variable ItlWorkflowPostCopyDefersClientSurfaces,ItlProductProjectPostCopyVerification -Scope Script -ErrorAction SilentlyContinue
        }

        $toggle = $references[2]
        $ownerBeforeToggle = Get-ItlMcpFileState $ownerPath
        $list = & $HelperPath -ProjectRoot $root -Action vibecoding1c-mcp-status -CatalogAction reference-list
        $list.configPath | Should -BeExactly $path
        @($list.servers.name | Sort-Object) | Should -Be @($references | Sort-Object)
        @($list.servers | Where-Object enabled).Count | Should -Be 0
        $enabled = & $HelperPath -ProjectRoot $root -Action vibecoding1c-mcp-select -CatalogAction reference-enable -McpServerId $toggle
        $enabled.changed | Should -BeTrue
        $enabled.clientActivation | Should -BeExactly 'unverified'
        (Get-ItlMcpFileState $ownerPath) | Should -BeExactly $ownerBeforeToggle
        (Get-ItlMcpFileState $appliedPath) | Should -BeExactly $beforeApplied
        (Read-ItlClientMcpEntries codex)[$toggle].enabled | Should -BeTrue
        $enabledAgain = & $HelperPath -ProjectRoot $root -Action vibecoding1c-mcp-select -CatalogAction reference-enable -McpServerId $toggle
        $enabledAgain.changed | Should -BeFalse
        $beforeInvalid = Get-ItlMcpFileState $path
        & $HelperPath -ProjectRoot $root -Action vibecoding1c-mcp-select -CatalogAction reference-disable -McpServerId $required | Out-Null
        $LASTEXITCODE | Should -Be 1
        (Get-ItlMcpFileState $path) | Should -BeExactly $beforeInvalid
        $preview = New-ItlProductProjectPreview $candidate.context @('codex')
        @($preview.changes | Where-Object name -CEQ $toggle).Count | Should -Be 0
        Remove-ItlLegacyBranchMcpEntries -Client codex
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'workflow update after reference switch').reconciled | Should -BeTrue
        (Read-ItlClientMcpEntries codex)[$toggle].enabled | Should -BeTrue
        (Read-ItlClientMcpEntries codex)[$references[3]].enabled | Should -BeFalse
        $disabled = & $HelperPath -ProjectRoot $root -Action vibecoding1c-mcp-select -CatalogAction reference-disable -McpServerId $toggle
        $disabled.changed | Should -BeTrue
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'workflow update after disabling reference').reconciled | Should -BeTrue
        (Read-ItlClientMcpEntries codex)[$toggle].enabled | Should -BeFalse

        $retained = $references[0]
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace("https://reference.invalid/$retained",'https://local.invalid/mcp'))
        (Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'catalog local override').reconciled | Should -BeTrue
        (Read-ItlClientMcpEntries codex)[$retained].url | Should -BeExactly 'https://local.invalid/mcp'
        (Read-ItlClientMcpEntries codex)[$references[1]].enabled | Should -BeFalse
        @(Get-ItlManagedMcpOwnerKeys -Client codex -Owner vibecoding1c | Sort-Object) | Should -Be (@($required) + @($references | Sort-Object))

        $before = Get-ItlMcpFileState $path
        $beforeOwner = Get-ItlMcpFileState $ownerPath
        Mock Remove-AiRules1cManagedMcpConfig {
            $state = ConvertTo-Vibecoding1cMcpHashtable (Read-ItlManagedMcpState)
            $owners = ConvertTo-Vibecoding1cMcpHashtable $state.owners
            $owners['codex/vibecoding1c'] = @($owners['codex/vibecoding1c']) + 'itl-ref-unplanned'
            $state['owners'] = $owners
            Write-ItlManagedMcpState $state
        }
        { Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'unexpected late ownership' } |
            Should -Throw '*rolled back*unexpectedManaged=*itl-ref-unplanned*'
        (Get-ItlMcpFileState $ownerPath) | Should -BeExactly $beforeOwner
        Mock Remove-AiRules1cManagedMcpConfig {
            Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace($required,'renamed-after-plan'))
        }
        { Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'required endpoint missing' } |
            Should -Throw "*rolled back*missingClient=*$required*"
        (Get-ItlMcpFileState $path) | Should -BeExactly $before
    }
    It 'attaches Codex to a catalog-bound Claude project whose catalog roles have no native readiness' -Tag CatalogMcpReconcile {
        # Field defect: attach rejected the three catalog roles as not ready and
        # rolled back, although Claude already used them and the servers answered.
        git -C $root init --quiet
        $snapshot.registry.hosts=@(@{hostId='source';configurations=@(@{id='corp';configurationName='PM5 CORP';configurationVersion='5.0.3.59'});servers=@(
            @{id='code';scope='project';configId='corp';family='vibecoding1c';url='http://source.invalid:22100/mcp'},
            @{id='graph';scope='project';configId='corp';family='vibecoding1c';url='http://source.invalid:22101/mcp'})})
        $snapshot.catalog.sources=@('code','graph'|ForEach-Object {@{sourceId=('corp-'+$_);role=$_;endpoint=@{hostId='source';serverId=$_;configId='corp'};origin=@{productId='pm5'}}})
        $snapshot.catalog.products[1].roles=@{code=@{mode='own';sourceId='corp-code'};graph=@{mode='own';sourceId='corp-graph'}}
        # The pre-catalog selection still names a host that the catalog replaced.
        $legacy=@{schemaVersion=1;servers=@(Select-Vibecoding1cMcpManifestServers|ForEach-Object {@{id=$_.id;enabled=($_.id -in @('code','graph'));provider='remote';configId='retired';hostId='retired-host'}})}
        Write-Vibecoding1cMcpJsonFile (Get-Vibecoding1cMcpSelectionPath) $legacy
        $script:Config.aiRules.tools=@('claude-code')
        Write-Utf8TextAtomic $script:ConfigPath ($script:Config|ConvertTo-Json -Depth 10)
        $candidate=Select-ItlProductProjectCandidate five
        $null=Invoke-ItlProductProjectAssociation $candidate
        $required=@('1c-code-metadata-mcp','1c-graph-metadata-mcp')
        foreach($name in $required){(Read-ItlClientMcpEntries claude-code).Contains($name)|Should -BeTrue -Because 'association configures the existing client'}
        $claudePath=@(Get-ItlClientMcpConfigPaths claude-code)[0]
        $claudeBefore=Get-ItlMcpFileState $claudePath
        foreach($guard in @('Assert-MasterWorktreeContext','Assert-WorkflowTrackedGitClean','Sync-ItlClientUserEnvironment','Sync-ItlClientSurfaces','Sync-ItlClientRequiredPackage')){Mock $guard {}}
        Mock Test-AiRulesManifestHasUserChanges {$false}
        # The installer runs the same preflight and final reconcile around its copy.
        Mock Update-AiRules1c {
            Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'ai_rules_1c update preflight' -PlanOnly|Out-Null
            Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'ai_rules_1c update'|Out-Null
        }
        # itl-switch-client is a standalone command without a caller's registry operation.
        Remove-Variable ItlMcpRegistryOperation -Scope Script
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw 'attach must reuse the applied catalog revision'}

        Switch-ItlClient -Client codex -Mode attach *> $null

        @(Get-AgentTargets)|Should -Be @('claude-code','codex')
        $codex=Read-ItlClientMcpEntries codex
        $codex['1c-code-metadata-mcp'].url|Should -BeExactly $candidate.context.endpointIntents.code.url
        $codex['1c-graph-metadata-mcp'].url|Should -BeExactly $candidate.context.endpointIntents.graph.url
        (Get-ItlMcpFileState $claudePath)|Should -BeExactly $claudeBefore
        Should -Invoke Update-Vibecoding1cMcpRegistryCheckout -Times 0
    }
    It 'retains legacy presence for an existing empty native selection file' -Tag CatalogLegacyEnrollment {
        $path=Get-Vibecoding1cMcpSelectionPath
        Write-Vibecoding1cMcpJsonFile $path @{}
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        Test-Vibecoding1cMcpLegacySelectionPresent|Should -BeTrue
        Set-ItlProductProjectSetting selection $null @{associationOffer='later'}
        Test-Path -LiteralPath $path|Should -BeTrue
        Test-Vibecoding1cMcpLegacySelectionPresent|Should -BeTrue
    }
    It 'does not suppress corrupt native selection as catalog-only' -Tag CatalogLegacyEnrollment {
        $path=Get-Vibecoding1cMcpSelectionPath
        Write-Utf8TextAtomic $path '{broken'
        {Invoke-AiRules1cManagedMcpConfigReconcile}|Should -Throw
    }
    It 'inherits only catalog preferences without probing or starting legacy MCP in an unbound branch' -Tag CatalogLegacyEnrollment {
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        $sourceBytes=Read-Utf8Text (Get-Vibecoding1cMcpSelectionPath)
        $branch=Join-Path $TestDrive ('Catalog-only branch '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $branch '.agent-1c'))
        [IO.File]::WriteAllText((Join-Path $branch '.agent-1c/project.json'),'{"aiRules":{"tools":["codex"]}}',[Text.UTF8Encoding]::new($false))
        $script:ProjectRoot=$branch;$script:ConfigPath=Join-Path $branch '.agent-1c/project.json'
        Read-ProjectConfig
        Mock Get-Vibecoding1cMcpSelectionCompleteness {throw 'Unexpected legacy inheritance probe'}
        Mock Start-Vibecoding1cMcp {throw 'Unexpected legacy MCP start'}
        Invoke-DevBranchVibecoding1cMcpInheritance -MainProjectRoot $root
        (Read-Utf8Text (Get-Vibecoding1cMcpSelectionPath))|Should -BeExactly $sourceBytes
        (Read-Utf8Text (Join-Path $root '.agent-1c/mcp/vibecoding1c-selection.json'))|Should -BeExactly $sourceBytes
        Test-Vibecoding1cMcpLegacySelectionPresent|Should -BeFalse
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        Should -Invoke Get-Vibecoding1cMcpSelectionCompleteness -Times 0
        Should -Invoke Start-Vibecoding1cMcp -Times 0
    }
    It 'selects <Project> and derives <Family> without repeating MCP or family questions' -ForEach @(@{Project='four';Family='PM4'},@{Project='five';Family='PM5'}) {
        $candidate=Select-ItlProductProjectCandidate -ProjectId $Project -AllowPrompt:$true
        $candidate.context.baseConfigurationVersion|Should -Be $Family
        $candidate.binding.requiredCapability|Should -Be product-project-registry-v1
        @($candidate.binding.Keys).Count|Should -Be 4
        Should -Invoke Read-InitRequired -Times 0
        Should -Invoke Read-InitBaseConfigurationVersion -Times 0
    }
    It 'requires explicit association and does not treat unattended or no answer as consent' {
        {Select-ItlProductProjectCandidate -AllowPrompt:$false}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
        $InitMode='json'
        Mock Read-InitAnswersFromJson {return @{baseConfigurationVersion='PM5';sourceUsesRepository=$false}}
        Mock Save-InitAnswers {throw 'Initialization must not save legacy-only answers'}
        {Prepare-InitProjectSettings}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
        Should -Invoke Save-InitAnswers -Times 0
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        Test-Path (Get-ItlProductProjectPath applied)|Should -BeFalse
    }
    It 'prepares complete <AnswerMode> answers after resolving the catalog project' -ForEach @(
        @{AnswerMode='wizard'}
        @{AnswerMode='json'}
    ) {
        $InitMode = $AnswerMode
        $rawAnswers = [pscustomobject]@{
            projectId = 'four'
            agentTarget = 'claude-code'
            agentTargets = @('claude-code','codex')
            platformPath = 'C:\Program Files\1cv8\8.3.27.2342\bin\1cv8.exe'
            infoBaseKind = 'file'
            sourceInfoBasePath = Join-Path $root 'Исходная ИБ'
            sourceUsesRepository = $false
            sourceInfoBaseUnsafeActionProtectionMode = 'manual-confirm'
        }
        if ($AnswerMode -eq 'wizard') {
            Mock Read-InitAnswersFromWizard {return $rawAnswers}
        } else {
            $InitAnswersPath = Join-Path $root 'Ответы мастера.json'
            [IO.File]::WriteAllText($InitAnswersPath, ($rawAnswers | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        }
        Mock Save-InitAnswers {}

        Prepare-InitProjectSettings

        Should -Invoke Save-InitAnswers -Exactly -Times 1
        $prepared = $script:PreparedInitProjectAnswers
        $prepared.catalogMode | Should -BeExactly 'catalog'
        $prepared.projectId | Should -BeExactly 'four'
        $prepared.baseConfigurationVersion | Should -BeExactly 'PM4'
        $prepared.agentTarget | Should -BeExactly $rawAnswers.agentTarget
        $prepared.agentTargets | Should -Be $rawAnswers.agentTargets
        $prepared.platformPath | Should -BeExactly $rawAnswers.platformPath
        $prepared.sourceInfoBasePath | Should -BeExactly $rawAnswers.sourceInfoBasePath
        $prepared.sourceUsesRepository | Should -BeFalse
        $prepared.sourceInfoBaseUnsafeActionProtectionMode | Should -BeExactly 'manual-confirm'
    }

    It 'returns every published project, installed family first, as a user decision when it cannot prompt' {
        [IO.File]::WriteAllText($script:ConfigPath,'{"aiRules":{"tools":["codex"]},"baseConfigurationVersion":"PM5"}',[Text.UTF8Encoding]::new($false))
        Read-ProjectConfig
        $snapshot.catalog.products+=@{productId='pm5-prof';name='PM5 ПРОФ';baseConfigurationVersion='PM5'}
        $snapshot.catalog.projects+=@{projectId='five-prof';name='Пять ПРОФ';productId='pm5-prof'}
        {Select-ItlProductProjectCandidate -AllowPrompt:$false}|Should -Throw '*CATALOG_PROJECT_REQUIRED: choose*'
        $script:RunBlockerClassification|Should -BeExactly 'catalog-project-selection'
        $script:RunBlockerRequiresUserDecision|Should -BeTrue
        $script:RunBlockerRetryOriginal|Should -BeFalse
        $script:RunRequiredAction|Should -Match ([regex]::Escape('-CatalogProjectId <id>'))
        $script:RunRequiredAction|Should -Match 'never choose, infer or shorten the list'
        $blocker=$script:RunBlockerAction
        $blocker.configurationFamily|Should -BeExactly PM5
        $blocker.choicesUnavailable|Should -BeNullOrEmpty
        @($blocker.Keys)|Should -Not -Contain truncated
        @($blocker.choices|ForEach-Object {$_.id})|Should -Be @('five','five-prof','four')
        @($blocker.choices|ForEach-Object {$_.familyMatch})|Should -Be @($true,$true,$false)
        $blocker.choices[0].productName|Should -BeExactly PM5
        $blocker.choices[2].family|Should -BeExactly PM4
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        Should -Invoke Read-InitRequired -Times 0
    }
    It 'requires selection before package copy and admits the same published choice on retry' {
        $LifecyclePhase='';$WorkflowUpdateRecovery='';$DependencySelectionFile='';$WorkflowUpdateBranchRootsFile=''
        Mock Assert-WorkflowPackageUpdateContext {}
        Mock Get-WorkflowUpdateRootRuntimeBusyReason {return ''}
        Mock Get-WorkflowUpdatePendingSnapshot {return $null}
        Mock Resolve-WorkflowPackageSource {return [pscustomobject]@{root=$RepoRoot;commit=('c'*40)}}
        Mock Resolve-WorkflowUpdateRolloutScope {return $null}
        Mock Assert-WorkflowSourceOutsideProject {}
        Mock Resolve-WorkflowUpdateLegacyExecutor {throw 'Published selection admitted before copy'}
        Mock Copy-WorkflowManagedDirectory {throw 'Unexpected managed copy'}
        Mock Test-InteractiveInputAvailable {return $false}
        {Update-WorkflowPackage}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
        Should -Invoke Resolve-WorkflowUpdateLegacyExecutor -Times 0
        $CatalogProjectId='five'
        {Update-WorkflowPackage}|Should -Throw '*Published selection admitted before copy*'
        $script:PreparedCatalogCandidate.binding.projectId|Should -Be five
        Should -Invoke Copy-WorkflowManagedDirectory -Times 0
        (Get-ItlMcpFileState $script:ConfigPath)|Should -Not -Be absent
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
    }
    # The owner decided on 2026-11-01 that a selection list is never cut: the
    # former 10-choice limit hid published projects from the person choosing.
    It 'lists every published record with stable IDs and its product, without internal fields' {
        $snapshot.catalog.projects[1].roles=@{code=@{mode='own'}}
        $snapshot.catalog.projects+=@(1..11|ForEach-Object {@{projectId=('extra-{0:d2}' -f $_);name=('Extra {0}' -f $_);productId='pm5'}})
        $choices=@(Get-ItlProductProjectChoices $snapshot projects)
        $choices.Count|Should -Be 13
        $choices[0].id|Should -Be extra-01
        ($choices|Where-Object id -eq five).productName|Should -BeExactly PM5
        ($choices|Where-Object id -eq four).family|Should -BeExactly PM4
        $choices[0].PSObject.Properties.Name|Should -Not -Contain familyMatch
        foreach($choice in $choices){$choice.PSObject.Properties.Name|Should -Not -Contain roles}
        $marked=@(Get-ItlProductProjectChoices $snapshot projects -Family PM4)
        $marked[0].id|Should -Be four
        @($marked|Where-Object familyMatch).Count|Should -Be 1
        $products=@(Get-ItlProductProjectChoices $snapshot products)
        @($products|ForEach-Object {$_.id})|Should -Be @('pm4','pm5')
        $products[1].family|Should -BeExactly PM5
    }
    It 'keeps legacy answer decoding but requires registry selection before initialization' {
        $AgentTarget='codex';$AgentModel=''
        $legacy=Normalize-InitAnswers ([pscustomobject]@{baseConfigurationVersion='PM4';sourceUsesRepository=$false})
        $legacy.catalogMode|Should -Be legacy
        $legacy.baseConfigurationVersion|Should -Be PM4
        {Resolve-ItlProductProjectInitAnswers ([pscustomobject]@{baseConfigurationVersion='PM4';sourceUsesRepository=$false})}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
        {Resolve-ItlProductProjectInitAnswers ([pscustomobject]@{projectId='five';catalogMode='legacy'})}|Should -Throw '*CATALOG_INIT_MODE_CONFLICT*'
        {Resolve-ItlProductProjectInitAnswers ([pscustomobject]@{catalogMode='catalog'})}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
    }
    It 'does not infer a missing product family during read-only preview' {
        $snapshot.catalog.products[1].Remove('baseConfigurationVersion')
        {Select-ItlProductProjectCandidate five -ReadOnly -AllowPrompt:$true}|Should -Throw '*CATALOG_PRODUCT_FAMILY_REQUIRED*'
        Should -Invoke Read-InitBaseConfigurationVersion -Times 0
        {Select-ItlProductProjectCandidate new -ReadOnly -AllowPrompt:$true}|Should -Throw '*CATALOG_PREVIEW_READ_ONLY*'
    }
    It 'retains a denied publication for review but refuses to bind its local draft' {
        Mock Save-ItlCatalogRecord {return @{status='unsubmitted';outcome='permission-denied'}}
        $record=@{projectId='new-project';name='New project';productId='pm5'}
        $saved=Save-ItlProductProjectDraft $snapshot projects $record
        $saved.status|Should -Be unsubmitted
        $again=New-ItlProductProjectDraft $snapshot
        $again.recordId|Should -Be new-project
        {Select-ItlProductProjectCandidate new-project}|Should -Throw '*CATALOG_PROJECT_NOT_PUBLISHED*'
        $candidate=Select-ItlProductProjectCandidate new-project -ReadOnly
        $candidate.context.catalogPublication.state|Should -Be local-pending
        $candidate.binding.projectId|Should -Be new-project
        Should -Invoke Save-ItlCatalogRecord -Times 2 -Exactly -ParameterFilter {$BaseCommit -ceq ('a'*40)}
    }
    It 'uses exact publication read-back without refreshing or changing a retained project ID' {
        $record=@{projectId='new-project';name='New project';productId='pm5'}
        $verified=ConvertTo-ItlCatalogCanonicalValue $snapshot
        $verified.catalog=Set-ItlCatalogRecord $snapshot.catalog projects $record
        $verified.catalogRevision='b'*40
        Mock Save-ItlCatalogRecord {return @{status='saved';outcome='published';catalogRevision=('b'*40);verifiedSnapshot=$verified}}
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw 'Unexpected second network check'}
        $null=Save-ItlProductProjectDraft $snapshot projects $record
        $candidate=Select-ItlProductProjectCandidate new-project
        $candidate.context.catalogRevision|Should -Be ('b'*40)
        $candidate.context.catalogPublication.state|Should -Be published
        $candidate.binding.projectId|Should -Be new-project
        Should -Invoke Update-Vibecoding1cMcpRegistryCheckout -Times 0
    }
    It 'rejects an independently changed public record instead of silently applying a pending draft' {
        $preferences=@{pendingCatalogRecords=@(@{collection='projects';record=@{projectId='five';name='Local';productId='pm5'};baseRecordHash=(Get-ItlCatalogHash $snapshot.catalog.projects[1]);status='unsubmitted'})}
        $snapshot.catalog.projects[1].name='Foreign change'
        {Get-ItlProductProjectEffectiveSnapshot $snapshot $preferences}|Should -Throw '*CATALOG_PENDING_RECORD_CONFLICT*'
    }
    It 'saves catalog bootstrap binding without a false memory opt-out or early memory activation' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        (Get-ItlProductProjectBinding).projectId|Should -Be five
        (Read-ItlProductProjectRecord applied).configurationState|Should -Be binding-only
        @(Get-ItlCatalogKeys (Read-ItlProductProjectSetting selection)) | Should -Not -Contain memoryOptIn
        Mock Get-Vibecoding1cMcpSelectionCompleteness {throw 'Legacy MCP questionnaire must not run'}
        Mock Set-Vibecoding1cMcpSelection {throw 'Unexpected per-MCP question'}
        Prepare-Vibecoding1cMcpSelectionForInit -AllowPrompt:$false
        Should -Invoke Set-Vibecoding1cMcpSelection -Times 0
    }
    It 'materializes the pinned bootstrap through the same writer without catalog-role legacy lookup' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        Mock Select-Vibecoding1cMcpManifestServers {return @(@{id='code';scope='project'},@{id='graph';scope='project'},@{id='bookstack';scope='global'})}
        Mock New-Vibecoding1cMcpRemoteRuntime {throw 'Legacy configuration-ID question must not run'}
        Mock Ensure-Vibecoding1cMcpDistribution {throw 'Unexpected distribution clone'}
        Mock Get-Vibecoding1cMcpConfigContext {return @{}}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Write-ItlOnDemandMcpClientConfig {return $null}
        Mock Sync-ItlUiToolsMcp {return $null}
        Start-Vibecoding1cMcp -AllowPrompt:$false
        (Read-ItlProductProjectRecord applied).configurationState|Should -Be configured
        (Get-ItlProductProjectOperationContext).catalogRevision|Should -Be ('a'*40)
        Should -Invoke New-Vibecoding1cMcpRemoteRuntime -Times 0
        Should -Invoke Ensure-Vibecoding1cMcpDistribution -Times 0
    }
    It 'reports catalog roles and reapplies the complete selection after each explicit select in both clients' {
        $catalogRegistry = Join-Path $TestDrive 'Реестр с пробелом'
        [void][IO.Directory]::CreateDirectory((Join-Path $catalogRegistry 'catalog'))
        $null = Invoke-RepositoryGit $catalogRegistry @('init','-b','main')
        $null = Invoke-RepositoryGit $catalogRegistry @('config','user.name','Fixture')
        $null = Invoke-RepositoryGit $catalogRegistry @('config','user.email','fixture@example.test')

        $catalogRoles = @{}
        foreach ($role in @('code','graph')) {
            $port = if ($role -eq 'code') { 22200 } else { 22201 }
            $hostId = "host-$role"
            $configId = "index-$role"
            $sourceId = "five-lts-$role"
            $catalogRoles[$role] = @{mode='own';sourceId=$sourceId}
            $snapshot.catalog.sources += @{sourceId=$sourceId;role=$role;endpoint=@{hostId=$hostId;serverId=$role;configId=$configId}}
            $snapshot.registry.hosts += @{
                hostId=$hostId
                configurations=@(@{id=$configId},@{id="manual-$role"})
                servers=@(
                    @{id=$role;scope='project';family='vibecoding1c';configId=$configId;url="http://catalog.invalid:${port}/mcp"},
                    @{id=$role;scope='project';family='vibecoding1c';configId="manual-$role";url="http://manual.invalid:${port}/mcp"})
            }
        }
        $snapshot.catalog.profiles = @(@{profileId='five-lts';productId='pm5';name='LTS';roles=$catalogRoles})
        foreach ($file in @('registry.json','catalog/catalog.json','catalog/product-relations.json')) {
            $value = switch ($file) {
                'registry.json' { $snapshot.registry }
                'catalog/catalog.json' { $snapshot.catalog }
                'catalog/product-relations.json' { $snapshot.relations }
            }
            Write-Utf8TextAtomic (Join-Path $catalogRegistry $file) ($value | ConvertTo-Json -Depth 20)
        }
        $null = Invoke-RepositoryGit $catalogRegistry @('add','.')
        $null = Invoke-RepositoryGit $catalogRegistry @('commit','-m','Fixture catalog')
        $snapshot.catalogRevision = (Invoke-RepositoryGit $catalogRegistry @('rev-parse','HEAD')).stdout.Trim()

        $savedRegistry = $env:VIBECODING1C_MCP_REGISTRY_PATH
        $savedLocalHome = $env:VIBECODING1C_MCP_LOCAL_HOME
        try {
            $env:VIBECODING1C_MCP_REGISTRY_PATH = $catalogRegistry
            $env:VIBECODING1C_MCP_LOCAL_HOME = Join-Path $TestDrive 'Частное состояние MCP'
            $AgentTarget = 'claude-code'
            $script:Config.aiRules.tools = @('claude-code','codex')
            Write-Utf8TextAtomic $script:ConfigPath ($script:Config | ConvertTo-Json -Depth 10)
            $script:PreparedCatalogCandidate = Select-ItlProductProjectCandidate five five-lts
            Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
            $warnings = @(Invoke-AiRules1cManagedMcpConfigReconcile -Operation 'ai_rules_1c install' 3>&1 |
                Where-Object { $_ -is [Management.Automation.WarningRecord] })
            $warnings.Count | Should -Be 0
            Start-Vibecoding1cMcp -AllowPrompt:$false

            $summary = Get-Vibecoding1cMcpStatusSummary
            $summary.missingConfigId | Should -BeNullOrEmpty
            $summary.active | Should -Contain '1c-code-metadata-mcp/remote/remote-shared'
            $summary.active | Should -Contain '1c-graph-metadata-mcp/remote/remote-shared'
            $summary.catalogProject | Should -BeExactly 'five/five-lts'
            $expectedSources = @('code=five-lts-code','graph=five-lts-graph')

            Write-InitRunUserReport -VibecodingDeferred:$false 6>$null
            $reportLines = $script:RunUserReport -split '\r?\n'
            $clientsLine = @($reportLines | Where-Object { $_.Contains('claude-code') -and $_.Contains('codex') })
            $clientsLine.Count | Should -Be 1
            $clients = ($clientsLine[0] -split ': ',2)[1] -split ', '
            $clients | Should -Be @('claude-code (текущий)','codex')
            $reportCatalogLine = @($reportLines | Where-Object { $_.Contains($summary.catalogProject) })
            $reportCatalogLine.Count | Should -Be 1
            $script:RunUserReport | Should -Not -Match 'без configId|Выбор vibecoding1c MCP не завершён'

            $status = Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @(
                '-ProjectRoot',$root,'-AgentTarget','claude-code','-Action','vibecoding1c-mcp-status')
            $status.exitCode | Should -Be 0 -Because $status.combinedText
            $statusCatalogLine = @($status.stdout | Where-Object { $_.Contains('catalog-managed') -and $_.Contains($summary.catalogProject) })
            $statusCatalogLine.Count | Should -Be 1
            foreach ($binding in $expectedSources) {
                $reportCatalogLine[0].Contains($binding) | Should -BeTrue
                $statusCatalogLine[0].Contains($binding) | Should -BeTrue
            }
            $status.combinedText | Should -Not -Match 'missing-configId servers: [^\r\n]*(code|graph)/project|remote configId: <not selected>'

            foreach ($role in @('code','graph')) {
                $select = Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @(
                    '-ProjectRoot',$root,'-AgentTarget','claude-code','-Action','vibecoding1c-mcp-select',
                    '-McpServerId',$role,'-McpScope','project','-McpProvider','remote','-McpHostId',"host-$role",'-McpConfigId',"manual-$role")
                $select.exitCode | Should -Be 0 -Because $select.combinedText
                foreach ($client in @('claude-code','codex')) {
                    $entries = Read-ItlClientMcpEntries $client
                    $codeKey = ConvertTo-ItlClientMcpKey '1c-code-metadata-mcp' $client
                    $graphKey = ConvertTo-ItlClientMcpKey '1c-graph-metadata-mcp' $client
                    $entries[$codeKey].url | Should -BeExactly 'http://manual.invalid:22200/mcp'
                    $expectedGraphHost = if ($role -eq 'code') { 'catalog' } else { 'manual' }
                    $entries[$graphKey].url | Should -BeExactly "http://$expectedGraphHost.invalid:22201/mcp"
                }
            }
            $selection = Read-Vibecoding1cMcpSelection
            foreach ($id in @('code','graph')) {
                $entry = Get-Vibecoding1cMcpSelectionEntry -Selection $selection -ServerId $id
                $entry.catalogOverride | Should -BeTrue
                $entry.configId | Should -BeExactly "manual-$id"
            }
        } finally {
            $env:VIBECODING1C_MCP_REGISTRY_PATH = $savedRegistry
            $env:VIBECODING1C_MCP_LOCAL_HOME = $savedLocalHome
        }
    }
    It 'retains explicit local and catalog overrides while recognizing inherited roles' {
        Test-ItlProductProjectCatalogRole code @{servers=@()}|Should -BeTrue
        Test-ItlProductProjectCatalogRole syntax @{servers=@()}|Should -BeFalse
        Test-ItlProductProjectCatalogRole code @{servers=@(@{id='code';provider='local'})}|Should -BeFalse
        Test-ItlProductProjectCatalogRole graph @{servers=@(@{id='graph';provider='remote';catalogOverride=$true})}|Should -BeFalse
    }
    It 'stops incompatible package replacement and permits the descriptor of the current source' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        {Assert-ItlProductProjectPackageCompatibility (Join-Path $TestDrive 'Old source')}|Should -Throw '*CATALOG_PACKAGE_INCOMPATIBLE*restore-compatible*'
        {Assert-ItlProductProjectPackageCompatibility $RepoRoot}|Should -Not -Throw
        (Get-ItlProductProjectBinding).projectId|Should -Be five
    }
    It 'restores the original owned MCP and binding baseline after multiple catalog applies' {
        $old=@(@{client='codex';owner='vibecoding1c';endpoints=@(@{name='old';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        $before=Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries codex) @('old')
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        $context=ConvertTo-ItlCatalogCanonicalValue $script:PreparedCatalogCandidate.context
        $context.Remove('configurationStage')
        $null=Invoke-ItlProductProjectClientApply $context @(@{client='codex';owner='vibecoding1c';endpoints=@(@{name='new';url='https://new.invalid'})})
        (Invoke-ItlProductProjectRecovery restore-compatible).status|Should -Be compatible-restored
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
        Read-ItlProductProjectRecord applied|Should -BeNullOrEmpty
        (Read-ItlClientMcpEntries codex).Contains('new')|Should -BeFalse
        (Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries codex) @('old'))|Should -BeExactly $before
        {Assert-ItlProductProjectPackageCompatibility (Join-Path $TestDrive 'Old source')}|Should -Not -Throw
    }
    It 'does not replace a manually changed owned key during compatibility restore' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        $null=Invoke-ItlProductProjectClientApply $script:PreparedCatalogCandidate.context @(@{client='codex';owner='vibecoding1c';endpoints=@(@{name='code';url='https://new.invalid'})})
        $path=Join-Path $root '.codex/config.toml'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('https://new.invalid','https://manual.invalid'))
        {Invoke-ItlProductProjectRecovery restore-compatible}|Should -Throw '*CATALOG_CLIENT_CONFLICT*'
        (Get-ItlProductProjectBinding).projectId|Should -Be five
        (Read-Utf8Text $path)|Should -Match 'manual.invalid'
    }
    It 'ignores historical later and requires a published selection before completion' {
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Read-InitRequired {return 'five'}
        Invoke-ItlProductProjectPostUpdateOffer
        Invoke-ItlProductProjectPostUpdateOffer
        Should -Invoke Read-InitRequired -Times 1 -Exactly
        (Get-ItlProductProjectBinding).projectId|Should -Be five
        (Read-ItlProductProjectRecord applied).context.catalogIncludesClientSurfaces|Should -BeTrue
    }
    It 'rejects unattended and absent choices without binding, creation or writes' {
        $before=Get-ItlMcpFileState $script:ConfigPath
        Mock Test-InteractiveInputAvailable {return $false}
        Mock Read-InitOptional {throw 'Unexpected unattended question'}
        {Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*CATALOG_PROJECT_REQUIRED*'
        Should -Invoke Read-InitOptional -Times 0
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Read-InitRequired {throw 'Input cancelled'}
        {Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*Input cancelled*'
        Mock Read-InitRequired {return 'later'}
        {Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*CATALOG_PROJECT_UNKNOWN*'
        {Select-ItlProductProjectCandidate new -AllowPrompt:$true}|Should -Throw '*CATALOG_PROJECT_CREATE_SEPARATE*'
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        (Get-ItlMcpFileState $script:ConfigPath)|Should -Be $before
    }
    It 'never reads from an unvalidated continuation even if its hidden console reports input available' {
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Read-InitOptional {throw 'Hidden continuation cannot receive foreground input'}
        $script:LifecycleOperationIsContinuation=$true
        try {{Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*CATALOG_CALLER_INPUT_UNAVAILABLE*'} finally {$script:LifecycleOperationIsContinuation=$false}
        Should -Invoke Read-InitOptional -Times 0
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
    }
    It 'verifies the exact child terminal and retained snapshot without a second parent offer' {
        $script:CatalogPendingRead=0
        Mock Get-WorkflowUpdatePendingSnapshot {
            $script:CatalogPendingRead++
            if($script:CatalogPendingRead -eq 1){return @{snapshot=@{root='itl-workflow-update-rollback-catalog'};receipt=@{phase='master-committed'}}}
            return $null
        }
        Mock Invoke-Agent1cFreshProcess {return @{exitCode=0}}
        Mock Get-WorkflowUpdateCompletedSnapshot {return @{receipt=@{sourceCommit='exact-source';sourceRoot='exact-root'}}}
        Mock Assert-WorkflowDevelopmentBranchRolloutComplete {return $true}
        Mock Invoke-ItlProductProjectPostUpdateOffer {throw 'The child owns the first-upgrade offer'}
        Complete-WorkflowUpdatePostCopyFromSnapshot -Snapshot @{root='itl-workflow-update-rollback-catalog'} -Source @{commit='exact-source';root='exact-root'}
        Should -Invoke Assert-WorkflowDevelopmentBranchRolloutComplete -Times 1 -Exactly
        Should -Invoke Invoke-ItlProductProjectPostUpdateOffer -Times 0 -Exactly
    }
    It 'does not accept a legacy terminal flag as proof of completed association' {
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Read-InitOptional {throw 'Duplicate parent offer'}
        $script:LifecycleOperationTerminalWrittenByContinuation=$true
        try {{Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*Unexpected additional local question*'} finally {$script:LifecycleOperationTerminalWrittenByContinuation=$false}
        Should -Invoke Read-InitOptional -Times 0
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
    }
    It 'propagates association failure and retains exact selection for the same update' {
        Mock Test-InteractiveInputAvailable {return $true}
        Mock Read-InitRequired {return 'five'}
        Mock Invoke-ItlProductProjectAssociation {throw 'Fixture association failure'}
        $selected=Get-ItlProductProjectTransitionSelection
        $selected.catalogRevision|Should -Be ('a'*40)
        $selected.settingsHash|Should -Not -BeNullOrEmpty
        $null=Get-ItlProductProjectTransitionSelection -RecordedSelection $selected
        $script:ItlMcpRegistryOperation.catalogPinnedRevision|Should -Be ('a'*40)
        $wrongRevision=ConvertTo-ItlCatalogCanonicalValue $selected;$wrongRevision.catalogRevision='b'*40
        {Get-ItlProductProjectTransitionSelection -RecordedSelection $wrongRevision}|Should -Throw '*CATALOG_TRANSITION_SELECTION_CHANGED*'
        $changed=ConvertTo-ItlCatalogCanonicalValue $selected;$changed.settingsHash='changed'
        {Get-ItlProductProjectTransitionSelection -RecordedSelection $changed}|Should -Throw '*CATALOG_TRANSITION_SELECTION_CHANGED*'
        {Invoke-ItlProductProjectPostUpdateOffer}|Should -Throw '*Fixture association failure*'
        Should -Invoke Invoke-ItlProductProjectAssociation -Times 1 -Exactly
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        (Test-ItlProductProjectTransitionSource $RepoRoot)|Should -BeTrue
        (Test-ItlProductProjectTransitionSource '')|Should -BeFalse
    }
    It 'keeps both catalog receipts byte-identical on the first unchanged single-client sync' -Tag StartupReceiptNoOp {
        Write-Utf8TextAtomic $script:ConfigPath '{"aiRules":{"tools":["codex","claude-code"]}}'
        Read-ProjectConfig
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate five)
        $marker=Get-ItlProductProjectPath applied;$operation=Get-ItlProductProjectPath operation
        $beforeMarker=Read-Utf8Text $marker;$beforeOperation=Read-Utf8Text $operation
        $beforeApplied=Read-ItlProductProjectRecord applied
        # The first requested subset differs from the configured project client
        # set, while every requested physical entry is already proven current.
        Write-Vibecoding1cMcpClientConfig -Client codex
        (Read-Utf8Text $marker)|Should -BeExactly $beforeMarker
        (Read-Utf8Text $operation)|Should -BeExactly $beforeOperation
        (Read-ItlProductProjectRecord applied).proof.Contains('claude-code/vibecoding1c')|Should -BeTrue
        (Read-ItlProductProjectRecord applied).context.settingsIntentHash|Should -BeExactly $beforeApplied.context.settingsIntentHash
    }
    It 'still adopts a newly requested client and detects a later manual change after single-client sync' -Tag StartupReceiptNoOp {
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate five)
        $before=(Read-ItlProductProjectRecord applied).operationId
        Write-Vibecoding1cMcpClientConfig -Client claude-code
        $after=Read-ItlProductProjectRecord applied
        $after.operationId|Should -Not -Be $before
        $after.proof.Contains('claude-code/vibecoding1c')|Should -BeTrue
        Mock New-ItlProductProjectPreview {throw 'Manual client change reached full preview'}
        Write-Utf8TextAtomic (Join-Path $root '.mcp.json') '{"mcpServers":{},"manual":"сохранить"}'
        {Initialize-ItlProductProjectContext}|Should -Throw '*Manual client change reached full preview*'
    }
    It 'invalidates early reuse when the catalog schema changes without changing catalog HEAD' -Tag StartupReceiptNoOp {
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        $null=Invoke-ItlProductProjectAssociation (Select-ItlProductProjectCandidate five)
        Remove-Variable ItlMcpRegistryOperation -Scope Script
        Mock Update-Vibecoding1cMcpRegistryCheckout {return 'unused-root'}
        Mock Get-GitOutputAt {return ('a'*40)}
        Mock Read-ItlProductCatalogSnapshot {return $snapshot}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        Should -Invoke Read-ItlProductCatalogSnapshot -Times 0
        Mock Get-ItlMcpFileState {return 'fixture-schema-changed'} -ParameterFilter {$Path -like '*/templates/product-project-registry/schemas/catalog.schema.json' -or $Path -like '*\templates\product-project-registry\schemas\catalog.schema.json'}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        Should -Invoke Read-ItlProductCatalogSnapshot -Times 1 -Exactly
    }
    It 'uses the same apply owner for ordinary sync and retains proofs of unaffected clients' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        $context=$script:PreparedCatalogCandidate.context
        $null=Invoke-ItlProductProjectClientApply $context @(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='retained';url='https://retained.invalid'})})
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Mock Write-ItlOnDemandMcpClientConfig {return $null}
        Mock Sync-ItlUiToolsMcp {return $null}
        Mock Refresh-Vibecoding1cMcpRegistry {throw 'Unexpected repeated registry refresh'}
        Sync-ItlClientMcpConfig -Client codex
        $applied=Read-ItlProductProjectRecord applied
        $applied.proof.Contains('claude-code/vibecoding1c')|Should -BeTrue
        (Read-ItlClientMcpEntries claude-code).retained.url|Should -Be 'https://retained.invalid'
        Should -Invoke Refresh-Vibecoding1cMcpRegistry -Times 0
    }
    It 'rematerializes a new branch root from the same revision without writing the main root' {
        $script:PreparedCatalogCandidate=Select-ItlProductProjectCandidate five
        Save-ItlProductProjectInitBinding ([pscustomobject]@{catalogMode='catalog'})
        $mainConfig=Read-Utf8Text $script:ConfigPath
        $mainSelection=Read-Utf8Text (Get-Vibecoding1cMcpSelectionPath)
        $branch=Join-Path $TestDrive ('Branch '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $branch '.agent-1c'))
        [IO.File]::WriteAllText((Join-Path $branch '.agent-1c/project.json'),$mainConfig,[Text.UTF8Encoding]::new($false))
        $script:ProjectRoot=$branch;$script:ConfigPath=Join-Path $branch '.agent-1c/project.json'
        Read-ProjectConfig
        Copy-Vibecoding1cMcpSelectionFromMainWorktree $root|Should -BeTrue
        $context=Get-ItlProductProjectOperationContext
        $context.catalogRevision|Should -Be ('a'*40)
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Initialize-ItlProductProjectContext
        (Read-ItlProductProjectRecord applied).projectRoot|Should -Be $branch
        (Read-Utf8Text (Join-Path $root '.agent-1c/project.json'))|Should -BeExactly $mainConfig
        (Read-Utf8Text (Join-Path $root '.agent-1c/mcp/vibecoding1c-selection.json'))|Should -BeExactly $mainSelection
    }
    It 'skips full preview only while resolved context and physical inputs remain unchanged' {
        $candidate=Select-ItlProductProjectCandidate five
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        $null=Invoke-ItlProductProjectAssociation $candidate
        $marker=Get-ItlMcpFileState (Get-ItlProductProjectPath applied)
        Mock New-ItlProductProjectPreview {throw 'Fixture full preview reached'}
        {Initialize-ItlProductProjectContext}|Should -Not -Throw
        Should -Invoke New-ItlProductProjectPreview -Times 0
        (Get-ItlMcpFileState (Get-ItlProductProjectPath applied))|Should -BeExactly $marker
        # Even an unrelated edit invalidates this optimization, so manual MCP
        # edits cannot be hidden by a matching catalog SHA.
        $path=Join-Path $root '.codex/config.toml'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path)+"`n# User edit`n")
        {Initialize-ItlProductProjectContext}|Should -Throw '*Fixture full preview reached*'
        Should -Invoke New-ItlProductProjectPreview -Times 1 -Exactly
    }
}

Describe 'Catalog lazy import uses only visible functions' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $RepoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.vibecoding1c-mcp.ps1')
    }
    It 'loads missing catalog functions without command or module discovery and keeps them on repeated import' -Tag G3CatalogImport {
        $names=@('Resolve-ItlProductContext','Save-ItlCatalogRecord','Invoke-ItlProductProjectClientApply','Read-ItlProductProjectSnapshot','Invoke-ItlProductProjectCommand')
        foreach($name in $names){Remove-Item -LiteralPath ('Function:\'+$name) -ErrorAction SilentlyContinue}
        # A missing function queried through Get-Command scans PATH and modules.
        # This assertion tests the lookup contract, not a machine-specific time.
        Mock Get-Command {throw 'Unexpected command discovery in catalog lazy import'}
        . Import-ItlProductProject
        foreach($name in $names[0..3]){Test-Path -LiteralPath ('Function:\'+$name)|Should -BeTrue}
        Test-Path -LiteralPath 'Function:\Invoke-ItlProductProjectCommand'|Should -BeFalse
        . Import-ItlProductProjectSetup
        Test-Path -LiteralPath 'Function:\Invoke-ItlProductProjectCommand'|Should -BeTrue
        $before=@{};foreach($name in $names){$before[$name]=(Get-Item -LiteralPath ('Function:\'+$name)).ScriptBlock}
        . Import-ItlProductProjectSetup
        foreach($name in $names){[object]::ReferenceEquals($before[$name],(Get-Item -LiteralPath ('Function:\'+$name)).ScriptBlock)|Should -BeTrue}
        Should -Invoke Get-Command -Times 0 -Exactly
    }
}
