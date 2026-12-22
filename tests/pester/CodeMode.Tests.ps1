BeforeAll {
    $repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $lib = Join-Path $repo '.agents/skills/1c-workflow/scripts/lib'
    foreach ($leaf in 'runtime-values','core','vanessa','vibecoding1c-mcp','product-catalog','product-project-context','product-source-evidence','project-composition','code-mode') {
        . (Join-Path $lib "agent-1c.$leaf.ps1")
    }
}
Describe 'Project composition and owner projection' {
    It 'keeps zero, single and multiple configuration scopes distinct' {
        (Get-ItlProjectComposition @{components=@()}).components.Count | Should -Be 0
        (Get-ItlProjectComposition @{components=@(@{id='api';kind='go';root='cmd'})}).selected | Should -BeExactly api
        $primary = @{exportPath='src/cf';extensionsPath='src/cfe'}
        (Get-ItlProjectComposition $primary).selected | Should -BeExactly primary
        $second = @{name='other';configurationPath='second/cf';extensions=@(@{path='src/cfe/Add On'})}
        $links = @(@{id='shared';components=@('primary','aux-other');password='private'},@{id='local';components=@('primary')})
        $export = Get-ItlProjectComposition $primary @($second) $links -SourcePath 'src\cfe\Add On\Doc.xml'
        $export.selected | Should -BeNullOrEmpty
        $export.candidates | Should -Be @('aux-other','primary')
        $export.environments.Count | Should -Be 2
        ($export | ConvertTo-Json -Depth 9) | Should -Not -Match 'private'
        (Get-ItlProjectComposition $primary @($second) -SourcePath 'second/cf/A.xml').selected | Should -BeExactly 'aux-other'
        { Get-ItlProjectComposition $primary @($second) -Selected primary -SourcePath 'second/cf/A.xml' } | Should -Throw '*ITL_COMPONENT_SCOPE*'
        { Get-ItlProjectComposition $primary -SourcePath '..\other' } | Should -Throw '*ITL_COMPONENT_ROOT*'
        { Get-ItlProjectComposition $primary -Environments $links } | Should -Throw '*ITL_ENVIRONMENT_COMPONENT*'
    }
    It 'follows a voluntary binding and its rollback without mutating installation origin' {
        $p=@{catalogMode='local';baseConfigurationVersion=''}
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';productId='corp';projectId='dev'}
        (Get-ItlProjectComposition $p).components[0].catalogMode | Should -BeExactly local
        $p.productProject=$binding
        $bound=Get-ItlProjectComposition $p
        $bound.components[0].catalogMode | Should -BeExactly registry
        $bound.selected | Should -BeExactly 'corp'
        $p.catalogMode | Should -BeExactly local
        $p.Remove('productProject')
        (Get-ItlProjectComposition $p).components[0].catalogMode | Should -BeExactly local
        { Get-ItlProjectComposition @{components=@(@{id='prof';kind='configuration';root='src/cf';catalogMode='local';productProject=$binding})} } | Should -Throw '*ITL_COMPONENT_CATALOG_MODE*'
        { Get-ItlProjectComposition @{catalogMode='local';productProject=@{productId='corp'}} } | Should -Throw '*CATALOG_BINDING_CAPABILITY*'
    }
    It 'reads both declaration forms as one component and exports the same kinds' {
        $old=Get-ItlProjectComposition @{components=@(@{id='main';kind='configuration';root='src/cf'},@{id='ext';kind='extension';root='src/cfe/A';appliesTo=@('main')})}
        $new=Get-ItlProjectComposition @{components=@(@{componentId='main';kind='onec-configuration';path='src/cf'},@{componentId='ext';kind='onec-extension';path='src/cfe/A'})}
        ($new|ConvertTo-Json -Depth 9) | Should -BeExactly ($old|ConvertTo-Json -Depth 9)
        $parts=Get-ItlProjectComposition @{components=@(@{componentId='web/Portal';kind='web';paths=@('web','общая папка/страницы')},@{componentId='api';kind='service';repositoryPath='../api';path='app'},@{componentId='root';kind='service';path='.'})} -SourcePath 'общая папка/страницы/план.html'
        $parts.selected | Should -BeExactly 'web.Portal'
        $parts.components[1].root | Should -BeNullOrEmpty
        { Get-ItlProjectComposition @{components=@(@{componentId='a/b';kind='web';path='a'},@{componentId='A.b';kind='web';path='b'})} } | Should -Throw '*ITL_COMPONENT_ID_DUPLICATE*'
    }
    It 'gives the project product to its main configuration and never to another one by omission' {
        $pm=@{schemaVersion=1;requiredCapability='product-project-registry-v1';productId='pm5';projectId='pm5-dev'}
        $uso=@{schemaVersion=1;requiredCapability='product-project-registry-v1';productId='uso';projectId='uso-dev'}
        $second=@{componentId='uso';kind='onec-configuration';path='src/configs/uso'}
        $project=@{productProject=$pm;exportPath='src/cf';components=@(
            @{componentId='main';kind='onec-configuration';path='src/cf'},$second,
            @{componentId='page';kind='web';path='web'},
            @{componentId='own-ext';kind='onec-extension';path='src/cfe/Own'},
            @{componentId='uso-ext';kind='onec-extension';path='src/ext/uso'},
            @{componentId='shared-ext';kind='onec-extension';path='src/ext/shared';appliesTo=@('main','uso')})}
        $contour=@{name='uso';configurationPath='src/configs/uso';extensions=@(@{name='УСО';path='src/ext/uso'})}
        $find={param($out,$id) @($out.components|Where-Object {$_.id -ceq $id})[0]}
        $out=Get-ItlProjectComposition $project @($contour)
        foreach ($id in 'main','page','own-ext') { (& $find $out $id).productProject.projectId | Should -BeExactly pm5-dev -Because $id }
        foreach ($id in 'uso','uso-ext','shared-ext') { (& $find $out $id).catalogMode | Should -BeExactly local -Because $id }
        { Get-ItlProjectComposition $project } | Should -Throw '*ITL_EXTENSION_TARGET*uso-ext*appliesTo*'
        $second['productProject']=$uso
        $out=Get-ItlProjectComposition $project @($contour)
        foreach ($id in 'uso','uso-ext') { (& $find $out $id).productProject.projectId | Should -BeExactly uso-dev -Because $id }
        (& $find $out 'main').productProject.projectId | Should -BeExactly pm5-dev
        $second.Remove('productProject'); $second['catalogMode']='registry'
        (& $find (Get-ItlProjectComposition $project @($contour)) 'uso').productProject.projectId | Should -BeExactly pm5-dev
        $project.Remove('productProject')
        { Get-ItlProjectComposition $project @($contour) } | Should -Throw '*ITL_COMPONENT_CATALOG_MODE*uso*'
    }
    It 'connects every bound component to its own index and leaves an unbound one without any' {
        $sources=@();$servers=@();$products=@();$projects=@();$configurations=@()
        foreach ($name in 'pm5','uso') {
            $sources+=@{sourceId="$name-code";role='code';endpoint=@{hostId='main';serverId='code';configId=$name};binding=@{mode='dedicated'};origin=@{productId=$name}}
            $servers+=@{id='code';family='vibecoding1c';configId=$name;scope='project';url="https://example.invalid/$name"}
            $products+=@{productId=$name;name=$name;roles=@{code=@{mode='own';sourceId="$name-code"}}}
            $projects+=@{projectId="$name-dev";name=$name;productId=$name}
            $configurations+=@{id=$name}
        }
        $snap=@{catalogRevision=('b'*40);inputGitObjectIds=@{};catalog=@{schemaVersion=1;profiles=@();products=$products;projects=$projects;sources=$sources;instances=@()};relations=@{schemaVersion=1;relations=@();knowledgeAreas=@{}}
            registry=@{schemaVersion=2;hosts=@(@{hostId='main';configurations=$configurations;servers=$servers})}}
        $bind={param($name) @{schemaVersion=1;requiredCapability='product-project-registry-v1';productId=$name;projectId="$name-dev"}}
        $applied=Resolve-ItlProductProjectRuntimeContext -Snapshot $snap -Binding (& $bind pm5)
        $second=@{componentId='uso';kind='onec-configuration';path='src/configs/uso'}
        $project=@{productProject=(& $bind pm5);components=@(@{componentId='main';kind='onec-configuration';path='src/cf'},$second,@{componentId='page';kind='web';path='web'})}
        $contracts=@{code=@{server='code';policy='TOOL_CODE';read=@('search');write=@()}}
        $own={param($out) @($out.sources|Where-Object {$_.target -clike 'component/*'}|ForEach-Object {"$($_.target)=$($_.configId)"})}
        $out=Get-ItlCodeModeProjectSelection -Project $project -Snapshot $snap -AppliedContext $applied -OwnerSelection @{} -AutomaticContracts $contracts
        & $own $out | Should -Be @('component/main=pm5')
        $second['productProject']=(& $bind uso)
        $out=Get-ItlCodeModeProjectSelection -Project $project -Snapshot $snap -AppliedContext $applied -OwnerSelection @{} -AutomaticContracts $contracts
        & $own $out | Should -Be @('component/main=pm5','component/uso=uso')
        $out.guide.components.page.product | Should -BeExactly pm5
        $applied.projectId='other'
        { Get-ItlCodeModeProjectSelection -Project $project -Snapshot $snap -AppliedContext $applied -OwnerSelection @{} -AutomaticContracts $contracts } | Should -Throw '*ITL_COMPONENT_CONTEXT*'
    }
    It 'projects a dedicated index only with the approved host and catalog revision' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';productId='corp';projectId='dev'}
        $export=Get-ItlProjectComposition @{productProject=$binding}
        $url='https://example.invalid/mcp'
        $endpoint=@{id='code';family='vibecoding1c';configId='corp';scope='project';url=$url}
        $entry=@{sourceId='index';role='code';endpoint=@{hostId='main';serverId='code';configId='corp'};binding=@{mode='dedicated'}}
        $snap=@{catalogRevision=('b'*40);catalog=@{sources=@($entry)};registry=@{hosts=@(@{hostId='main';configurations=@(@{id='corp'});servers=@($endpoint)})}}
        $ctx=@{projectId='dev';productId='corp';catalogRevision=$snap.catalogRevision;endpointIntents=@{code=(Resolve-ItlProductProjectEndpointIntent $entry $snap.registry)};referenceIntents=@()}
        $grant=@{target='component/corp';sourceId='index';hostId='main';configId='corp';url=$url;domain='lab';read=@('stats')}
        $selection=New-ItlCodeModeSelection $export $snap @{corp=$ctx} @($grant)
        $selection.sources[0].read | Should -Be @('stats')
        $grant.hostId='other'
        { New-ItlCodeModeSelection $export $snap @{corp=$ctx} @($grant) } | Should -Throw '*ITL_SOURCE_CHANGED*'
        $grant.hostId='main';$grant.target='reference/corp';$grant.write=@('reindex')
        { New-ItlCodeModeSelection $export $snap @{corp=$ctx} @($grant) -OwnerSelection @{} } | Should -Throw '*ITL_REFERENCE_WRITE*'
        $snap.catalogRevision='c'*40
        { New-ItlCodeModeSelection $export $snap @{corp=$ctx} @($grant) -OwnerSelection @{} } | Should -Throw '*ITL_COMPONENT_CONTEXT*'
    }
}
Describe 'Native ITL evidence' {
    BeforeEach {
        $url='https://example.invalid/mcp'
        $context=@{endpointIntents=@{graph=@{sourceId='index';url=$url;expectedScope=@{nativeProjectId='exact';namespace='ns'}}}}
        $source=@{endpointSha256=(Get-StringSha256 $url);responseSha256=('a'*64);project='exact';namespace='ns'}
        $action=@{id='run-1';target='component/pm';provider='chosen';status='returned';operation='graph.search_code';effect='read';source=$source}
        $report=@{execution='run';session='server';revision=('b'*64);programSha256=(Get-StringSha256 'program');outcomes=@($action);result=@{status='success'}}
        $params=@{server='itl';tool='execute';threadId='thread';arguments=@{code='program'}}
        $obs=@{checkedAt='2026-12-14T00:00:00Z';transport='native-itl';endpoint=$url;actionId='run-1';responseSha256=$source.responseSha256
            client=@{serverName='itl';sessionId='thread';gatewaySession='server';requestIds=@(12);execution='run';provider='chosen';catalogSha256=$report.revision;componentId='pm';sourceId='index'}
            read=@{request=@{id=12;method='mcpServer/tool/call';params=$params};response=@{id=12;result=@{structuredContent=$report}}}}
    }
    It 'requires the selected internal action and captured native execution even when JS claims success' {
        (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly matched
        foreach ($case in @(@($params,'threadId'),@($params.arguments,'code'),@($source,'responseSha256'),@($source,'project'),@($source,'namespace'),@($report,'session'),@($report,'revision'),@($action,'target'),@($action,'provider'),@($action,'status'),@($obs.read.request,'method'))) {
            $saved=$case[0][$case[1]]
            $case[0][$case[1]]='different'
            (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly unverified
            $case[0][$case[1]]=$saved
        }
        $report.result=$action
        $report.outcomes=@()
        (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly unverified
    }
    It 'counts only an independently verified read inside a write-capable program' {
        $params.tool='execute_write'
        (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly matched
        $action.effect='write'
        (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly unverified
        $action.effect='read'
        $params.tool='other'
        (Compare-ItlProductSourceObservation $context graph $obs).clientActivation | Should -BeExactly unverified
    }
}

Describe 'Local PROFESSIONAL with an independently authorized CORPORATE reference' {
    BeforeEach {
        $export=Get-ItlProjectComposition @{components=@(@{id='prof';kind='configuration';catalogMode='local';root='src/cf'})}
        $roles=@{}
        $sources=@()
        $servers=@()
        $grants=@()
        foreach ($role in 'code','graph') {
            $roles[$role]=@{mode='own';sourceId=$role}
            $sources+=@{sourceId=$role;role=$role;endpoint=@{hostId='main';serverId=$role;configId='corp'};binding=@{mode='dedicated';nativeProjectId='exact'}}
            $servers+=@{id=$role;family='vibecoding1c';configId='corp';scope='project';url="https://example.invalid/$role"}
            $grants+=@{target='reference/corp';sourceId=$role;hostId='main';configId='corp';domain='reference';read=@($(if($role -eq 'code'){'search_function'}else{'search_code'}))}
        }
        $snap=@{catalogRevision=('b'*40);catalog=@{profiles=@();products=@(@{productId='corp';roles=$roles});sources=$sources}
            registry=@{hosts=@(@{hostId='main';configurations=@(@{id='corp'});servers=$servers})}}
    }
    It 'does not require a fictitious product, select an IB or reinstate a disabled role' {
        foreach ($choice in 'code','graph','neither','both') {
            $prefs=@{servers=@(@{id='code';enabled=($choice -in 'code','both')},@{id='graph';enabled=($choice -in 'graph','both')})}
            $result=New-ItlCodeModeSelection $export $snap @{} $grants -OwnerSelection $prefs
            $result.selected | Should -BeExactly prof
            $expected=if ($choice -eq 'neither'){0}elseif ($choice -eq 'both'){2}else{1}
            $result.sources.Count | Should -Be $expected
            @($result.targets | Where-Object {$_.kind -eq 'environment'}).Count | Should -Be 0
            foreach ($source in $result.sources) {
                if ($expected -eq 1) { $source.family | Should -BeExactly $choice }
                $source.target | Should -BeExactly 'reference/corp'
                $source.write.Count | Should -Be 0
                $source.endpoint.url | Should -BeExactly "https://example.invalid/$($source.family)"
            }
        }
        $alias=(Get-ItlProductProjectReferenceIntents $snap $null | Where-Object {$_.role -eq 'graph'}).name
        (New-ItlCodeModeSelection $export $snap @{} $grants -OwnerSelection @{} -DisabledKeys @($alias,'code')).sources.Count | Should -Be 0
    }
    It 'rejects forged endpoints, validation and a fabricated applied context' {
        $grants[0].url='https://substitute.invalid'
        { New-ItlCodeModeSelection $export $snap @{} $grants -OwnerSelection @{} } | Should -Throw '*ITL_SOURCE_CHANGED*'
        $grants[0].Remove('url')
        $grants[0].read=@('verify_xml')
        { New-ItlCodeModeSelection $export $snap @{} $grants -OwnerSelection @{} } | Should -Throw '*ITL_REFERENCE_VALIDATION*'
        { New-ItlCodeModeSelection $export $snap @{prof=@{projectId='corp'}} $grants -OwnerSelection @{} } | Should -Throw '*ITL_COMPONENT_CONTEXT*'
    }
}

Describe 'Managed client snapshot and initial instructions' {
    BeforeAll {
        $helper=Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    }
    It 'preserves a manifest-proven model hint while pinning the full original role body' {
        $root=Join-Path $TestDrive 'model role'
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c/mcp/code-mode'))
        & {
            . $helper -ProjectRoot $root -Action help *> $null
            . Import-ItlProductProject
            . (Join-Path $lib 'agent-1c.code-mode.ps1')
            $file=Join-Path $root '.codex/agents/explorer.toml'
            $original=@'
name = "1c-explorer"
description = "Read only"
developer_instructions = """
Do not write.
"""
'@
            $original=$original.Replace("`r`n","`n")
            $pins=@{'1c-explorer'=(Get-StringSha256 $original)}
            $configured=$original.Replace('developer_instructions',('model = "provider/model#high"'+[char]10+'developer_instructions'))
            $record=@{owners=@('codex');installedHash=(Get-StringSha256 $configured)}
            $manifest=@{files=@{'.codex/agents/explorer.toml'=$record}}
            Write-Utf8TextAtomic $file $configured
            { New-ItlCodexRoleMaps $pins 'ITL' } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
            Write-Utf8TextAtomic (Join-Path $root '.ai-rules.json') ($manifest|ConvertTo-Json -Depth 8)
            $maps=New-ItlCodexRoleMaps $pins 'ITL'
            $maps['1c-explorer'].source | Should -BeExactly $record.installedHash
            $path=Join-Path $root ('.agent-1c/mcp/code-mode/'+$maps['1c-explorer'].profile+'.toml')
            Read-Utf8Text $path | Should -Match 'provider/model#high'
            $checkout=$configured.Replace("`n","`r`n")
            Write-Utf8TextAtomic $file $checkout
            $projected=New-ItlCodexRoleMaps $pins 'ITL'
            $projected['1c-explorer'].source | Should -BeExactly (Get-StringSha256 $checkout)
            Read-Utf8Text $file | Should -BeExactly $checkout
            foreach ($changed in @($configured.Replace('Do not write.','Changed.'),$configured.Replace('provider/model#high','SUBAGENT_MODEL_LIGHT='))) {
                $record.installedHash=Get-StringSha256 $changed
                Write-Utf8TextAtomic $file $changed
                Write-Utf8TextAtomic (Join-Path $root '.ai-rules.json') ($manifest|ConvertTo-Json -Depth 8)
                { New-ItlCodexRoleMaps $pins 'ITL' } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
            }
        }
    }
    It 'honors a local Codex switch without accepting a change of command' {
        $root=Join-Path $TestDrive 'disabled codex gateway'
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c/mcp/code-mode'))
        & {
            . $helper -ProjectRoot $root -Action help *> $null
            . (Join-Path $lib 'agent-1c.product-catalog.ps1')
            . (Join-Path $lib 'agent-1c.code-mode.ps1')
            $cmd=Join-Path $root 'pinned.exe'
            Write-Utf8TextAtomic $cmd 'test only'
            $artifact=@{path=$cmd;sha256=(Get-FileHash $cmd).Hash.ToLowerInvariant();rulesCommit=('a'*40)}
            $path=Join-Path $root '.codex/config.toml'
            Mock Invoke-ItlNativeProcessCapture { @{exitCode=0;stdout="ITL [memory]`nmemory - scoped"} }
            $req=New-ItlCodeModePreparedRequest $artifact codex '{}'
            $null=Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges
            $enabled=Read-Utf8Text $path
            $off=$enabled.Replace('enabled = true','enabled = false')
            Write-Utf8TextAtomic $path $off
            { Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_SWITCH_CHANGED*'
            Test-ItlMcpFailurePreservesCurrentState 'ITL_CODE_MODE_SWITCH_CHANGED: disabled' | Should -BeTrue
            $req=New-ItlCodeModePreparedRequest $artifact codex '{}'
            $req.codeMode.suspended | Should -BeTrue
            $req.codeMode.memory | Should -BeFalse
            $null=Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges
            $actual=Read-Utf8Text $path
            $actual | Should -Match 'ITL is disabled'
            $actual | Should -Not -Match 'memory - scoped'
            (Read-ItlClientMcpEntries codex).itl.enabled | Should -BeFalse
            Write-Utf8TextAtomic $path ($actual.Replace('enabled = false','enabled = true'))
            $req=New-ItlCodeModePreparedRequest $artifact codex '{}'
            $null=Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges
            Read-Utf8Text $path | Should -BeExactly $enabled
            $changed=$off.Replace('pinned.exe','different.exe')
            Write-Utf8TextAtomic $path $changed
            $req=New-ItlCodeModePreparedRequest $artifact codex '{}'
            { Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
            Read-Utf8Text $path | Should -BeExactly $changed
        }
    }
    It 'publishes a single owned endpoint and retains an unchanged config on an index-only refresh for <client>' -ForEach @('codex','claude-code','kilocode','cursor','opencode','kimi','qwen','command-code','cline','zcode','mimocode','pi'|ForEach-Object {@{client=$_}}) {
        $root=Join-Path $TestDrive ("client fixture $client")
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c/mcp/code-mode'))
        & {
            param($root,$selected)
            . $helper -ProjectRoot $root -Action help *> $null
            . (Join-Path $lib 'agent-1c.product-catalog.ps1')
            . (Join-Path $lib 'agent-1c.product-project-runtime.ps1')
            $bin=Join-Path $root 'never launched.exe'
            [IO.File]::WriteAllText($bin,'test only')
            $sha=(Get-FileHash $bin).Hash.ToLowerInvariant()
            $cmd=@{name='itl';transport='stdio';command=$bin;args=@('--binary-sha256',$sha,'--managed-state',(Get-ItlManagedMcpStatePath),'--client',$selected)}
            $key="$selected/itl-code-mode"
            $planPath=Join-Path $root (Get-ItlClientAdapter $selected).mcpPath
            if ($selected -eq 'mimocode') {
                Write-Utf8TextAtomic $planPath '{"instructions":["own notes.md"],"theme":"custom"}'
            }
            if ($selected -eq 'codex') {
                $profile=Join-Path $root '.codex/agents/explorer.toml'
                $source=@'
name = "1c-explorer"
description = "Read only"
developer_instructions = """
Do not write.
"""
'@
                Write-Utf8TextAtomic $profile $source
                $pins=@{'1c-explorer'=(Get-StringSha256 $source)}
                Write-Utf8TextAtomic $planPath ("agents.max_threads = 2"+[Environment]::NewLine)
            }
            foreach ($revision in 1,2) {
                $json='{"format":1,"test":'+$revision+'}'
                $hash=Get-StringSha256 $json
                $snapshot=Join-Path $root ".agent-1c/mcp/code-mode/$hash.json"
                Write-Utf8TextAtomic $snapshot $json
                $ptr=@{sha256=$hash;binarySha256=$sha;startup=($selected -eq 'codex');map="ITL [graph]`ngraph - scope";memory=$false}
                if ($selected -eq 'codex') {
                    $ptr.roleMaps=New-ItlCodexRoleMaps $pins $ptr.map
                    $role=@(Get-ItlCodexRoleMaps $ptr)[0]
                    $generated=Join-Path $root $role.path
                }
                if ($selected -eq 'mimocode') {
                    $ptr.startupFileHash=Get-StringSha256 $ptr.map
                    $relative=Get-ItlMiMoStartupPath $ptr
                    $file=Join-Path $root $relative
                    Write-Utf8TextAtomic $file $ptr.map
                }
                $req=[pscustomobject]@{client=$selected;owner='itl-code-mode';endpoints=@($cmd);codeMode=$ptr}
                $plan=Write-ItlClientMcpEndpointSet @($req) -ReturnPlan -PreserveUserChanges
                $null=Write-ItlClientMcpEndpointSet @($req) -ExpectedInputStates $plan.fileStates -ExpectedOwnerState $plan.ownerState -PreserveUserChanges
                @(Get-ItlManagedMcpOwnerKeys -Client $selected -Owner itl-code-mode) | Should -Be @('itl')
                $owner=(Read-ItlManagedMcpState)
                (Get-ItlCatalogField $owner.codeMode $key).sha256 | Should -BeExactly $hash
                $keys=Read-ItlClientMcpEntries $selected
                $keys.Contains('itl') | Should -BeTrue
                if ($selected -eq 'codex') {
                    $plan.fileStates.ContainsKey($profile) | Should -BeTrue
                    $plan.fileStates.ContainsKey($generated) | Should -BeTrue
                    Read-Utf8Text $planPath | Should -Match 'agents\."1c-explorer"\.config_file'
                    Read-Utf8Text $planPath | Should -Match 'agents\.max_threads = 2'
                    Read-Utf8Text $generated | Should -Match 'Do not write'
                    Read-Utf8Text $generated | Should -Match 'graph - scope'
                    Read-Utf8Text $profile | Should -BeExactly $source
                }
                if ($selected -eq 'mimocode') {
                    $settings=Read-Utf8Text $planPath | ConvertFrom-Json
                    $settings.instructions | Should -Be @('own notes.md',$relative)
                    $settings.theme | Should -BeExactly 'custom'
                    $plan.fileStates.ContainsKey($file) | Should -BeTrue
                }
                if ($revision -eq 1) {
                    $initial=Get-ItlMcpFileState $planPath
                    $proof=Get-ItlProductProjectClientProof @($req)
                    $restore=@(New-ItlProductProjectRestoreRequests @($req))
                } else {
                    Get-ItlMcpFileState $planPath | Should -BeExactly $initial
                    { Assert-ItlProductProjectClientProof $proof } | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
                }
            }
            $null=Write-ItlClientMcpEndpointSet $restore
            Assert-ItlProductProjectClientProof $proof
            if ($selected -eq 'mimocode') {
                $initialText=Read-Utf8Text $planPath
                Write-Utf8TextAtomic $file 'changed after sync'
                { Assert-ItlProductProjectClientProof $proof } | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
                { Write-ItlClientMcpEndpointSet @($req) -ReturnPlan } | Should -Throw '*ITL_CODE_MODE_MAP*'
                Read-Utf8Text $planPath | Should -BeExactly $initialText
                Write-Utf8TextAtomic $file $ptr.map
                $ptr.map='ITL [code]'
                $ptr.startupFileHash=Get-StringSha256 $ptr.map
                $newRelative=Get-ItlMiMoStartupPath $ptr
                Write-Utf8TextAtomic (Join-Path $root $newRelative) $ptr.map
                $null=Write-ItlClientMcpEndpointSet @($req)
                (Read-Utf8Text $planPath | ConvertFrom-Json).instructions | Should -Be @('own notes.md',$newRelative)
                $null=Write-ItlClientMcpEndpointSet $restore
                (Read-Utf8Text $planPath | ConvertFrom-Json).instructions | Should -Be @('own notes.md',$relative)
                $edited=(Read-Utf8Text $planPath).Replace($relative,'local.md')
                Write-Utf8TextAtomic $planPath $edited
                { Assert-ItlProductProjectClientProof $proof } | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
                { Write-ItlClientMcpEndpointSet @($req) } | Should -Throw '*ITL_CODE_MODE_INSTRUCTIONS_CONFLICT*'
                Read-Utf8Text $planPath | Should -BeExactly $edited
            }
            if ($selected -eq 'codex') {
                $original=Read-Utf8Text $generated
                Write-Utf8TextAtomic $generated 'manual'
                { Assert-ItlProductProjectClientProof $proof } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
                { Write-ItlClientMcpEndpointSet @($req) -ReturnPlan } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
                Read-Utf8Text $generated | Should -BeExactly 'manual'
                Write-Utf8TextAtomic $generated $original
                $old=Get-ItlCatalogField (Read-ItlManagedMcpState).codeMode $key
                $ptr.map='ITL [code]'
                $ptr.roleMaps=New-ItlCodexRoleMaps $pins $ptr.map
                $null=Write-ItlClientMcpEndpointSet @($req)
                Read-Utf8Text $planPath | Should -Not -Match ([regex]::Escape($role.path))
                $null=Write-ItlClientMcpEndpointSet $restore
                Assert-ItlProductProjectClientProof $proof
                { Set-ItlCodeModeStartupBlock '[agents."1c-explorer"]' $null $ptr } | Should -Throw '*ITL_CODE_MODE_INSTRUCTIONS_CONFLICT*'
                Write-Utf8TextAtomic $profile 'manual'
                { New-ItlCodexRoleMaps $pins $ptr.map } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
                Write-Utf8TextAtomic $profile $source
                $req.codeMode=$old
                $edited=(Read-Utf8Text $planPath).Replace('graph - scope','manual change')
                Write-Utf8TextAtomic $planPath $edited
                { Assert-ItlProductProjectClientProof $proof } | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
                { Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_INSTRUCTIONS_CONFLICT*'
                Read-Utf8Text $planPath | Should -BeExactly $edited
            }
        } $root $client
    }
}

Describe 'Shared gateway file' {
    It 'shares one identical Claude and Command Code endpoint and refuses a different grant before any write' {
        $root=Join-Path $TestDrive 'shared clients'
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c/mcp/code-mode'))
        & {
            . (Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $root -Action help *> $null
            $bin=Join-Path $root 'never launched.exe'
            Write-Utf8TextAtomic $bin 'test only'
            $sha=(Get-FileHash $bin).Hash.ToLowerInvariant()
            $hash=Get-StringSha256 '{}'
            Write-Utf8TextAtomic (Join-Path $root ".agent-1c/mcp/code-mode/$hash.json") '{}'
            $set=@(foreach($id in 'command-code','claude-code') {
                $ep=@{name='itl';transport='stdio';command=$bin;args=@('--binary-sha256',$sha,'--managed-state',(Get-ItlManagedMcpStatePath),'--client',$id)}
                [pscustomobject]@{client=$id;owner='itl-code-mode';endpoints=@($ep);codeMode=@{sha256=$hash;binarySha256=$sha;memory=$false}}
            })
            $null=Write-ItlClientMcpEndpointSet $set -PreserveUserChanges
            $path=Join-Path $root '.mcp.json'
            $initial=Get-ItlMcpFileState $path
            $null=Write-ItlClientMcpEndpointSet $set -PreserveUserChanges
            (Read-ItlClientMcpEntries 'command-code')['itl'].args[5] | Should -BeExactly 'claude-code'
            $set[0].codeMode.sha256='b'*64
            { Write-ItlClientMcpEndpointSet $set -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
            Get-ItlMcpFileState $path | Should -BeExactly $initial
        }
    }
}

Describe 'Automatic product projection and eligibility' {
    BeforeEach {
        $base=@{kind='configuration';id='local';root='src/cf';catalogMode='local';baseProductId='bundle'}
        $p=@{components=@($base)}
        $corp=@{productId='corp';name='Suite';roles=@{code=@{mode='own';sourceId='corp-code'};graph=@{mode='own';sourceId='corp-graph'}}}
        $prof=@{productId='prof';name='Lite';roles=@{}}
        $bundle=@{productId='bundle';name='Composite';roles=@{}}
        $edges=@(@{type='contains';productId='bundle';componentProductId='prof'},@{type='derivedFrom';productId='prof';fromProductId='corp'})
        $areas=@{risk=@{title='Risk';availableIn=@('corp');memoryHomeProductId='corp'};plan=@{title='Plan';availableIn=@('corp','prof','bundle');requiresProducts=@('prof')}}
        $sources=@();$servers=@();$contracts=@{}
        foreach ($role in 'code','graph') {
            $sources+=@{sourceId="corp-$role";role=$role;endpoint=@{hostId='main';serverId=$role;configId='corp'};binding=@{mode='dedicated';nativeProjectId='exact'};origin=@{productId='corp'}}
            $servers+=@{id=$role;family='vibecoding1c';configId='corp';scope='project';url="https://invalid.example/$role"}
            $contracts[$role]=@{server=$role;policy="TOOL_$role";read=@('verify_xml','search');write=@('mutate')}
        }
        $snap=@{catalogRevision=('b'*40);catalog=@{profiles=@();products=@($corp,$prof,$bundle);sources=$sources}
            relations=@{relations=$edges;knowledgeAreas=$areas}
            registry=@{hosts=@(@{hostId='main';configurations=@(@{id='corp'});servers=$servers})}}
    }
    It 'keeps local identity separate from the reference, with the same area decisions as memory' {
        $out=Get-ItlCodeModeProjectSelection -Project $p -Snapshot $snap -OwnerSelection @{} -AutomaticContracts $contracts
        $out.sources.Count | Should -Be 2
        $out.sources[0].domain | Should -BeExactly $out.sources[1].domain
        $out.sources[0].domain | Should -BeExactly ('index-'+(Get-ItlCatalogHash @('main',$true)))
        foreach ($s in $out.sources) {
            $s.target | Should -BeExactly reference/corp
            $s.read | Should -Be @('search')
            $s.write.Count | Should -Be 0
            $s.intersect | Should -BeTrue
        }
        $out.guide.components.local.product | Should -BeExactly bundle
        $out.guide.products.prof.relations[0].type | Should -BeExactly derivedFrom
        $out.guide.areas.plan.components.local.status | Should -BeExactly applicable
        $out.guide.areas.risk.products.Contains('bundle') | Should -BeFalse
        $out.guide.areas.risk.memoryHome | Should -BeExactly corp
        ($out.guide|ConvertTo-Json -Depth 10) | Should -Not -Match 'invalid.example|hostId|nativeProjectId|grants|projectId|productReadCandidates'
    }
    It 'respects source and project opt-outs and never infers a local product from the only online reference' {
        $base.Remove('baseProductId')
        $out=Get-ItlCodeModeProjectSelection -Project $p -Snapshot $snap -OwnerSelection @{servers=@(@{id='graph';enabled=$false})} -AutomaticContracts $contracts
        $out.guide.components.Count | Should -Be 0
        $out.sources.Count | Should -Be 1
        $out.sources[0].family | Should -BeExactly code
        $off=Get-ItlCodeModeProjectSelection -Project $p -Snapshot $snap -OwnerSelection @{codeMode=@{references=$false}} -AutomaticContracts $contracts
        $off.sources.Count | Should -Be 0
        $off.Contains('guide') | Should -BeFalse
        Test-ItlCodeModeReferencesAllowed @{codeMode=@{references='false'}} | Should -BeFalse
        Test-ItlCodeModeReferencesAllowed @{codeMode=@{references=$null}} | Should -BeFalse
        $base.baseProductId='absent'
        { Get-ItlCodeModeProjectSelection -Project $p -Snapshot $snap -OwnerSelection @{} -AutomaticContracts $contracts } | Should -Throw '*ITL_COMPONENT_PRODUCT*'
    }
}

Describe 'Shared document-management gateway source' {
    It 'turns the published 1C:DO endpoint into one shared read-only grant set' {
        $contracts = @{
            'document-management' = @{ server = 'itl-document-management-mcp'; policy = ''; read = @('search_documents', 'read_document', 'document_index_status'); write = @() }
        }
        $endpoint = @{ id = 'document-management'; scope = 'global'; hostId = 'doc-host'; configId = ''; url = 'https://doc-host.example/mcp' }
        $grants = @(Get-ItlCodeModeDefaultSources @{ components = @() } @{} @{ localOnly = $false } $contracts @{} @() @($endpoint) 'codex')
        $grants.Count | Should -Be 1
        $grants[0].target | Should -BeExactly 'shared/project'
        $grants[0].sourceId | Should -BeExactly 'document-management'
        $grants[0].read | Should -Be @('search_documents', 'read_document', 'document_index_status')
        $grants[0].write | Should -BeNullOrEmpty
    }
}

Describe 'Integrated Code Mode selection and revocation' {
    BeforeEach {
        $root=Join-Path $TestDrive ('local selection '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c'))
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'),'{"catalogMode":"local","baseProductId":"prof","aiRules":{"tools":["codex"]}}',[Text.UTF8Encoding]::new($false))
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $root -Action help *> $null
        . Import-ItlProductProject
        . (Join-Path $lib 'agent-1c.code-mode.ps1')
        $script:ItlMcpRegistryOperation=@{attempted=$true;snapshot=$null;error=$null;catalogAttempted=$true;catalogSnapshot=$null;catalogError=$null}
    }
    It 'keeps selection-only preferences local and preserves the previous setup through a catalog outage' {
        Write-Utf8TextAtomic (Get-Vibecoding1cMcpSelectionPath) '{"codeMode":{"references":false}}'
        Test-ItlLocalReferenceOnly | Should -BeTrue
        $script:ItlMcpRegistryOperation.catalogError=[InvalidOperationException]::new('CATALOG_REFRESH_UNAVAILABLE: simulated failure')
        Mock Get-ItlCodeModeDependencies { @{itlCodeMode=@{}} }
        Mock Write-Vibecoding1cMcpClientConfig {throw 'No write on outage'}
        Sync-ItlClientMcpConfig -Client codex
        Should -Invoke Write-Vibecoding1cMcpClientConfig -Exactly -Times 0
        Get-ItlProductProjectBinding | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
        Write-Utf8TextAtomic (Get-Vibecoding1cMcpSelectionPath) '{"codeMode":{"references":false},"servers":[]}'
        Test-ItlLocalReferenceOnly | Should -BeFalse
    }
    It 'plans Codex against candidate profiles before replacement but never applies from that temporary directory' {
        $staged=Join-Path $TestDrive 'planned roles'
        [void][IO.Directory]::CreateDirectory((Join-Path $staged '.codex/agents'))
        $text=@'
name = "1c-explorer"
description = "Read only"
developer_instructions = """
Candidate.
"""
'@
        $pins=@{'1c-explorer'=(Get-StringSha256 $text)}
        $old=Join-Path $root '.codex/agents/explorer.toml'
        Write-Utf8TextAtomic $old 'old role'
        Write-Utf8TextAtomic (Join-Path $staged '.codex/agents/explorer.toml') $text
        $roles=New-ItlCodexRoleMaps $pins 'ITL' $staged
        $ptr=@{roleMaps=$roles}
        @(Get-ItlCodexRoleInputs $ptr -RoleRoot $staged -Verify).Count | Should -Be 2
        { Get-ItlCodexRoleInputs $ptr -Verify } | Should -Throw '*ITL_CODE_MODE_ROLE_CHANGED*'
        { Write-Vibecoding1cMcpClientConfig -Client codex -RolePreviewRoot $staged } | Should -Throw '*ITL_CODE_MODE_PREVIEW_ONLY*'
        { Write-Vibecoding1cMcpClientConfig -Client codex -PlanOnly -ReturnRequests -RolePreviewRoot $staged } | Should -Throw '*ITL_CODE_MODE_PREVIEW_ONLY*'
        { Write-ItlClientMcpEndpointSet @(@{client='codex'}) -RolePreviewRoot $staged } | Should -Throw '*ITL_CODE_MODE_PREVIEW_ONLY*'
        Read-Utf8Text $old | Should -BeExactly 'old role'
        Write-Utf8TextAtomic $old $text
        @(Get-ItlCodexRoleInputs $ptr -Verify).Count | Should -Be 2
    }
    It 'does not contact the registry or produce a false product binding on first local installation' {
        Mock Get-ItlCodeModeDependencies { @{itlCodeMode=@{}} }
        Mock Read-ItlProductProjectSnapshot {throw 'no remote discovery'}
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {throw 'no registry'}
        Mock Write-ItlOnDemandMcpClientConfig {}
        Mock Sync-ItlUiToolsMcp {}
        Mock Get-ItlCodeModeClientPlans { param($Snapshot,$Project)
            $Snapshot.localOnly | Should -BeTrue
            $Project.baseProductId | Should -BeExactly prof
        }
        Write-Vibecoding1cMcpClientConfig -Clients @('codex') -ReturnRequests
        Should -Invoke Get-ItlCodeModeClientPlans -Times 1 -Exactly
        $out=Get-ItlCodeModeProjectSelection -Project (Read-ItlProductProjectConfig) -Snapshot @{localOnly=$true;catalog=@{sources=@()}} -OwnerSelection @{} -AutomaticContracts @{code=@{}}
        $out.sources.Count | Should -Be 0
        $out.Contains('guide') | Should -BeFalse
    }
    It 'preserves disabled routes, refuses replacement grants, and requires explicit re-enrollment' {
        $intent=@{name='itl-ref-prof-code-123456789012';sourceId='index';configId='corp';role='code';hostId='main';serverId='code';namespace='first'}
        $plan=@{before=@();rows=@();legacy=@();disabled=@($intent.name);enable=''}
        $old=Register-ItlCodeModeReference $plan $intent
        $old.enabled | Should -BeFalse
        $plan.before=@($old)
        $plan.disabled=@()
        (Register-ItlCodeModeReference $plan $intent).enabled | Should -BeFalse
        $plan.enable=$intent.name
        $approved=Register-ItlCodeModeReference $plan $intent
        $approved.enabled | Should -BeTrue
        $plan.before=@($approved)
        $intent.hostId='secondary'
        $intent.name='itl-ref-prof-code-999999999999'
        (Register-ItlCodeModeReference $plan $intent).enabled | Should -BeFalse
    }
    It 'retains a disabled reference through disappearance and a changed binding' {
        $oldIntent=@{name='itl-ref-prof-code-123456789012';sourceId='index';configId='corp';role='code';hostId='main';serverId='code';namespace='first'}
        $oldPlan=@{before=@();history=@();rows=@();legacy=@();disabled=@($oldIntent.name);enable=''}
        $old=Register-ItlCodeModeReference $oldPlan $oldIntent
        $newIntent=@{name='itl-ref-prof-code-999999999999';sourceId='index';configId='corp';role='code';hostId='secondary';serverId='code';namespace='first'}
        $plan=@{before=@();history=@($old);rows=@();legacy=@();disabled=@();enable=''}
        (Register-ItlCodeModeReference $plan $newIntent).enabled | Should -BeFalse
        $plan.enable=$newIntent.name
        (Register-ItlCodeModeReference $plan $newIntent).enabled | Should -BeTrue
        @($plan.history | Where-Object identity -eq (Get-ItlProductProjectEndpointBindingHash $newIntent)).Count | Should -Be 0
    }
    It 'never treats a local override as a grant to the default remote source' {
        Mock Install-ItlCodeModeArtifact {throw 'no preparation'}
        { Get-ItlCodeModeClientPlans -EndpointSet @{roleOverrides=@{code=@{provenance='local-selection'}}} } | Should -Throw '*ITL_CODE_MODE_LOCAL_OVERRIDE*'
        Should -Invoke Install-ItlCodeModeArtifact -Times 0 -Exactly
    }
    It 'requires the selected profile, honoring project defaults without substituting a fresh context' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';productId='corp';projectId='dev'}
        $context=@{projectId='dev';productId='corp';profileId='default';catalogRevision=('b'*40);endpointIntents=@{};referenceIntents=@()}
        $snap=@{catalogRevision=$context.catalogRevision;catalog=@{sources=@()}}
        Mock Resolve-ItlProductProjectRuntimeContext {throw 'unexpected fallback'}
        (Get-ItlCodeModeProjectSelection @{productProject=$binding} $snap $context @{} @()).selected | Should -BeExactly corp
        $binding.profileId='other'
        { Get-ItlCodeModeProjectSelection @{productProject=$binding} $snap $context @{} @() } | Should -Throw '*ITL_COMPONENT_CONTEXT*'
        Should -Invoke Resolve-ItlProductProjectRuntimeContext -Times 0 -Exactly
    }
    It 'respects native exclusions and inherited client denials' {
        foreach ($client in 'claude-code','qwen'){
            $adapter=Get-ItlClientAdapter $client
            if ($client -eq 'claude-code'){
                $path=Join-Path $root $adapter.mcpApprovalPath
                $value=@{$adapter.mcpApprovalDenyKey=@('denied')}
            } else {
                $path=Join-Path $root $adapter.mcpPath
                $value=@{mcp=@{excluded=@('denied')}}
            }
            Write-Utf8TextAtomic $path ($value|ConvertTo-Json -Depth 6)
            @(Get-ItlCodeModeDeniedKeys $client) | Should -Be @('denied')
        }
        @(Get-ItlCodeModeDeniedKeys 'command-code') | Should -Be @('denied')
    }
}

Describe 'Code Mode package and client continuity' {
    BeforeEach {
        $root=Join-Path $TestDrive ('package '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c'))
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $root -Action help *> $null
        . Import-ItlProductProject
        . (Join-Path $lib 'agent-1c.code-mode.ps1')
        $entry=@{rulesCommit=('1'*40);catalogVersion=1;sha256=('2'*64);version='1.0.0';assetName='itl-code-mode.exe';os='windows';arch='amd64'}
        $rules=@{commit=('1'*40);compatibilityStatus='passed';ref='itl-fixture'}
        $lockPath=Join-Path $root '.agent-1c/dependency-lock.json'
        $entry.codexRoleHashes=@{'1c-explorer'='3'*64}
        Mock Get-WorkflowDependencyPlan { @{manifest=@{dependencies=@{itlCodeMode=$entry;aiRules1c=$rules};baselineFingerprints=@{itlCodeMode=(Get-WorkflowDependencyFingerprint $entry)}};blocked=@()} }
    }
    It 'keeps the complete executable digest within the Windows launch limit for a deep project' {
        $prefix='C:\' + [char]0x0418 + [char]0x0411 + ' '
        $suffix='\.agent-1c\mcp\code-mode\'+$entry.sha256+'\'+$entry.assetName
        $deep=$prefix + ('x' * (261-$prefix.Length-$suffix.Length))
        ($deep+$suffix).Length | Should -Be 261
        $actual=Get-ItlCodeModeExecutablePath $entry.sha256 $deep
        $actual | Should -BeExactly (Join-Path $deep ('.agent-1c/mcp/code-mode/'+$entry.sha256+'.exe'))
        $actual.Length | Should -BeLessThan 260
        { Get-ItlCodeModeExecutablePath '../other' } | Should -Throw '*ITL_CODE_MODE_PIN*'
    }
    It 'keeps unqualified, swapped and incompatible records out of the selected package' {
        $manifest=@{dependencies=@{itlCodeMode=$entry.Clone();aiRules1c=$rules.Clone()}}
        Write-Utf8TextAtomic $lockPath ($manifest | ConvertTo-Json -Depth 8)
        (Get-ItlCodeModeDependencies).itlCodeMode.sha256 | Should -BeExactly $entry.sha256
        foreach ($field in 'catalogVersion','rulesCommit','sha256') {
            $manifest.dependencies.itlCodeMode[$field]=if ($field -eq 'catalogVersion') {2} else {'f'*64}
            Write-Utf8TextAtomic $lockPath ($manifest | ConvertTo-Json -Depth 8)
            { Get-ItlCodeModeDependencies } | Should -Throw '*ITL_CODE_MODE_PACKAGE*'
            $manifest.dependencies.itlCodeMode=$entry.Clone()
        }
        $rules.compatibilityStatus='pending'
        Write-Utf8TextAtomic $lockPath ($manifest|ConvertTo-Json -Depth 8)
        { Get-ItlCodeModeDependencies } | Should -Throw '*ITL_CODE_MODE_PACKAGE*'
    }
    It 'binds each role to the selected package and retires absent roles without merging old values' {
        $baseline=@{dependencies=@{itlCodeMode=$entry;aiRules1c=$rules}}
        $old=$baseline | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $old.dependencies.itlCodeMode.codexRoleHashes | Add-Member -NotePropertyName '1c-obsolete' -NotePropertyValue ('8'*64)
        $old.dependencies.itlCodeMode | Add-Member -NotePropertyName url -NotePropertyValue 'https://old.invalid/'
        $plan=New-WorkflowDependencyPlan -Template $baseline -InstalledTemplate $old -Manifest $old
        $plan.blocked.Count | Should -Be 0
        Assert-WorkflowCodeModePair $plan $plan.manifest.dependencies
        $plan.manifest.dependencies.itlCodeMode.Contains('url') | Should -BeFalse
        $plan.manifest.dependencies.itlCodeMode.codexRoleHashes.Count | Should -Be 1
        { Assert-WorkflowCodeModePair $plan $old.dependencies } | Should -Throw '*ITL_CODE_MODE_PACKAGE*'
        $altered=$baseline | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $altered.dependencies.itlCodeMode.codexRoleHashes.'1c-explorer'='4'*64
        Write-DependencyLockManifest $altered
        { Get-ItlCodeModeDependencies } | Should -Throw '*ITL_CODE_MODE_PACKAGE*'
        Write-DependencyLockManifest $baseline
        (Get-ItlCodeModeDependencies).itlCodeMode.codexRoleHashes.'1c-explorer' | Should -BeExactly ('3'*64)
        $orphan=New-WorkflowDependencyPlan -Template @{dependencies=@{aiRules1c=$rules}} -Manifest $baseline
        { Assert-WorkflowCodeModePair $orphan $baseline.dependencies } | Should -Throw '*ITL_CODE_MODE_PACKAGE*'
    }
    It 'routes the complete multi-client sync through one writer before any direct facade write' {
        Mock Get-AgentTargets { @('codex','cursor') }
        Mock Get-ItlExpectedSurfaceFiles { @{} }
        Mock Assert-ItlClientSurfaceFinalSet {}
        Mock Get-AiRules1cProjectManifest { @{tools=@('codex','cursor')} }
        Mock Get-ItlCodeModeDependencies { @{itlCodeMode=$entry} }
        Mock Write-Vibecoding1cMcpClientConfig {}
        Mock Sync-ItlClientSurface {}
        Mock Write-ItlOnDemandMcpClientConfig {throw 'direct facade'}
        Mock Sync-ItlUiToolsMcp {throw 'direct UI'}
        Sync-ItlClientSurfaces
        Should -Invoke Write-Vibecoding1cMcpClientConfig -Times 1 -Exactly -ParameterFilter { $IncludeClientSurfaces -and $PreserveUserChanges -and $Clients.Count -eq 2 }
        Should -Invoke Sync-ItlClientSurface -Times 2 -Exactly -ParameterFilter { $SkipMcpSync }
    }
    It 'does not try to download an unpublished development artifact or use an untrusted release location' {
        Mock Invoke-ItlImmutableFileAcquire {throw 'unexpected download'}
        foreach ($url in '','https://invalid.example.invalid/itl-code-mode.exe') {
            $entry.url=$url
            $entry.releaseTag='itl-code-mode-v1.0.0'
            {Install-ItlCodeModeArtifact @{itlCodeMode=$entry;aiRules1c=$rules} -SourcePath ''} | Should -Throw '*ITL_CODE_MODE_BUILD*'
        }
        Should -Invoke Invoke-ItlImmutableFileAcquire -Times 0 -Exactly
    }
}

Describe 'Managed gateway writes after integration' {
    BeforeEach {
        $root=Join-Path $TestDrive ('stand '+[guid]::NewGuid().ToString('N'))
        $dir=Join-Path $root '.agent-1c/mcp/code-mode'
        [void][IO.Directory]::CreateDirectory($dir)
        Write-Utf8TextAtomic (Join-Path $root '.agent-1c/project.json') '{"aiRules":{"tools":["codex"]}}'
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $root -Action help *> $null
        . Import-ItlProductProject
        . (Join-Path $lib 'agent-1c.code-mode.ps1')
        $exe=Join-Path $root 'never-run.exe'
        Write-Utf8TextAtomic $exe 'fixture'
        $binHash=(Get-FileHash $exe).Hash.ToLowerInvariant()
        $versions=@(foreach($id in 1,2){
            $body='{"revision":'+$id+'}'
            $sha=Get-StringSha256 $body
            Write-Utf8TextAtomic (Join-Path $dir "$sha.json") $body
            $pointer=@{sha256=$sha;binarySha256=$binHash;map='ITL [graph]';startup=$true;memory=$false}
            $ep=@{name='itl';transport='stdio';command=$exe;args=@('--binary-sha256',$binHash,'--managed-state',(Get-ItlManagedMcpStatePath),'--client','codex')}
            [pscustomobject]@{client='codex';owner='itl-code-mode';codeMode=$pointer;endpoints=@($ep)}
        })
        $ctx=@{settingsHash='fixture';catalogRevision=('c'*40)}
    }
    It 'retires unrecorded auxiliary signatures only on exact owner reproduction, then restores them' {
        $file=Join-Path $root '.codex/config.toml'
        $names=@('itl-roctup-data','itl-roctup-aux-second')
        $direct=@(foreach($name in $names){@{name=$name;transport='stdio';command=$exe;args=@('--project-root',$root,'--server',$name)}})
        $previous=@{client='codex';owner='ondemand-facade';endpoints=$direct}
        $selection=@{sources=@();local=@{first=@{server=$names[0]};second=@{server=$names[1]}}}
        $null=Write-ItlClientMcpEndpointSet @(@{client='codex';owner='ondemand-facade';endpoints=@($direct[0])})
        $null=Write-ItlClientMcpEndpoints -Client codex -Owner ondemand-facade -Endpoints $direct
        $original=Read-Utf8Text $file
        $requests=@(New-ItlCodeModeTransition $versions[0] @($previous) $selection)
        $requests[0].reproducedFacade.names | Should -Be @($names[1])
        Read-Utf8Text $file | Should -BeExactly $original
        { Write-ItlClientMcpEndpoints -Client codex -Owner ondemand-facade -Endpoints $direct -PreviewFacadeDefaults } | Should -Throw '*ITL_CODE_MODE_PREVIEW_ONLY*'
        $header='[mcp_servers."itl-roctup-aux-second"]'
        $policy=$original.Replace($header,$header+[Environment]::NewLine+'default_tools_approval_mode = "always"')
        $policy | Should -Not -BeExactly $original
        Write-Utf8TextAtomic $file $policy
        $overridden=@(New-ItlCodeModeTransition $versions[0] @($previous) $selection)
        { Write-ItlClientMcpEndpointSet $overridden -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
        Read-Utf8Text $file | Should -BeExactly $policy
        Write-Utf8TextAtomic $file $original
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet { @{roleOverrides=@{};allEndpoints=@();referenceIntents=@()} }
        Mock Write-Vibecoding1cMcpClientConfig { $requests }
        $preview=New-ItlProductProjectPreview $ctx @('codex')
        @($preview.changes|Where-Object status -eq 'retirement').Count | Should -Be 2
        $edited=$original.Replace('never-run.exe','user-override.exe')
        Write-Utf8TextAtomic $file $edited
        { Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges } | Should -Throw '*CLIENT_MCP_PREVIEW_CHANGED*'
        $unproven=@(New-ItlCodeModeTransition $versions[0] @($previous) $selection)
        { Write-ItlClientMcpEndpointSet $unproven -PreserveUserChanges } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
        Read-Utf8Text $file | Should -BeExactly $edited
        Write-Utf8TextAtomic $file $original
        (Invoke-ItlProductProjectClientApply $ctx $requests).status | Should -BeExactly configured
        (Read-ItlClientMcpEntries codex).Keys | Should -Be @('itl')
        $gatewayState=Get-ItlMcpFileState $file
        { Write-ItlClientMcpEndpoints -Client codex -Owner ondemand-facade -Endpoints $direct } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
        { Write-ItlClientMcpEndpointSet @($previous) } | Should -Throw '*ITL_CODE_MODE_OWNER_CONFLICT*'
        Get-ItlMcpFileState $file | Should -BeExactly $gatewayState
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -BeExactly restored
        (Read-ItlClientMcpEntries codex).Keys | Sort-Object | Should -Be @($names|Sort-Object)
    }
    It 'keeps late TOML edits byte-exact across repeated gateway and direct-owner retirement writes' {
        $file=Join-Path $root '.codex/config.toml'
        $retire=[pscustomobject]@{client='codex';owner='vibecoding1c';endpoints=@()}
        $transition=@($retire,$versions[0])
        $null=Write-ItlClientMcpEndpointSet $transition -PreserveUserChanges
        $text=(Read-Utf8Text $file)+"`n# late edit`n"
        Write-Utf8TextAtomic $file $text
        $edited=Get-ItlMcpFileState $file
        $null=Write-ItlClientMcpEndpointSet $transition -PreserveUserChanges
        Get-ItlMcpFileState $file | Should -BeExactly $edited
        $suffix='[projects."C:\\work"]'+"`r`n"+'trust_level = "untrusted"'+"`r`n"
        Write-Utf8TextAtomic $file ($text+$suffix)
        $null=Write-ItlClientMcpEndpointSet @($retire,$versions[1]) -PreserveUserChanges
        (Read-Utf8Text $file).EndsWith("`n# late edit`n"+$suffix,[StringComparison]::Ordinal) | Should -BeTrue
        Assert-ItlProductProjectClientProof (Get-ItlProductProjectClientProof @($versions[1]))
    }
    It 'recognizes a grant-only revision with an identical endpoint as a client change' {
        $null=Write-ItlClientMcpEndpointSet @($versions[0]) -PreserveUserChanges
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet { @{roleOverrides=@{};allEndpoints=@();referenceIntents=@()} }
        Mock Write-Vibecoding1cMcpClientConfig { $versions[1] }
        $preview=New-ItlProductProjectPreview $ctx @('codex')
        Test-ItlProductProjectPreviewClientChanges $preview | Should -BeTrue
        $preview.changes[0].status | Should -BeExactly 'managed-change'
        $null=Write-ItlClientMcpEndpointSet $preview.requests -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState -PreserveUserChanges
        $again=New-ItlProductProjectPreview $ctx @('codex')
        Test-ItlProductProjectPreviewClientChanges $again | Should -BeFalse
    }
    It 'recovers the gateway if the client file was saved but the owner receipt was interrupted' {
        $ownerWriter=(Get-Command Write-ItlManagedMcpState).ScriptBlock
        Mock Write-ItlManagedMcpState {throw 'fixture interruption'}
        { Invoke-ItlProductProjectClientApply $ctx @($versions[0]) } | Should -Throw '*fixture interruption*'
        $op=Read-ItlProductProjectRecord operation
        $op.activeWrite.owner | Should -BeExactly 'itl-code-mode'
        Mock Write-ItlManagedMcpState { & $ownerWriter @PesterBoundParameters }
        (Invoke-ItlProductProjectClientApply -Mode resume).operationId | Should -BeExactly $op.operationId
        $file=Join-Path $root '.codex/config.toml'
        [IO.File]::AppendAllText($file,'# later user edit'+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -BeExactly restored
        (Read-ItlClientMcpEntries codex).Contains('itl') | Should -BeFalse
        Read-Utf8Text $file | Should -Match 'later user edit'
        Read-Utf8Text $file | Should -Not -Match 'ITL startup map'
    }
    It 'resolves the selected browser shim to the packaged native executable and keeps the approved worktree session' {
        $shim=Join-Path $root 'node_modules/.bin/agent-browser.cmd'
        $bin=Join-Path $root 'node_modules/agent-browser/bin/agent-browser-win32-x64.exe'
        Write-Utf8TextAtomic $shim 'fixture'
        Write-Utf8TextAtomic $bin 'fixture executable'
        Mock Get-ItlAgentBrowserExecutablePath { $shim }
        Mock Test-ItlAgentBrowserReady { $true }
        $session=Get-ItlWorktreeBrowserSession
        $ep=@{name='agent-browser';command=$shim;args=@('mcp');env=@{AGENT_BROWSER_SESSION=$session};startupTimeoutSeconds=30;toolTimeoutSeconds=120}
        $request=@{client='codex';owner='ui-tools';endpoints=@($ep)}
        $grant=@{server='agent-browser';domain='browser';read=@('agent_browser_snapshot')}
        $target=@{targets=@()}
        Add-ItlCodeModeLocalBindings $target @($request) @($grant) @{agentBrowser=@{}}
        $target.local.'agent-browser'.command | Should -BeExactly $bin
        $target.local.'agent-browser'.session | Should -BeExactly $session
        $target.local.'agent-browser'.sha256 | Should -BeExactly (Get-FileHash $bin).Hash.ToLowerInvariant()
        $ep.env.AGENT_BROWSER_SESSION='neighbor'
        { Add-ItlCodeModeLocalBindings $target @($request) @($grant) @{agentBrowser=@{}} } | Should -Throw '*ITL_AGENT_BROWSER*'
    }
}
