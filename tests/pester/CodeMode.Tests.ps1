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
            foreach ($revision in 1,2) {
                $json='{"format":1,"test":'+$revision+'}'
                $hash=Get-StringSha256 $json
                $snapshot=Join-Path $root ".agent-1c/mcp/code-mode/$hash.json"
                Write-Utf8TextAtomic $snapshot $json
                $ptr=@{sha256=$hash;binarySha256=$sha;startup=($selected -eq 'codex');map="ITL [graph]`ngraph - scope";memory=$false}
                $req=[pscustomobject]@{client=$selected;owner='itl-code-mode';endpoints=@($cmd);codeMode=$ptr}
                $plan=Write-ItlClientMcpEndpointSet @($req) -ReturnPlan -PreserveUserChanges
                $null=Write-ItlClientMcpEndpointSet @($req) -ExpectedInputStates $plan.fileStates -ExpectedOwnerState $plan.ownerState -PreserveUserChanges
                @(Get-ItlManagedMcpOwnerKeys -Client $selected -Owner itl-code-mode) | Should -Be @('itl')
                $owner=(Read-ItlManagedMcpState)
                (Get-ItlCatalogField $owner.codeMode $key).sha256 | Should -BeExactly $hash
                $keys=Read-ItlClientMcpEntries $selected
                $keys.Contains('itl') | Should -BeTrue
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
            if ($selected -eq 'codex') {
                $edited=(Read-Utf8Text $planPath).Replace('graph - scope','manual change')
                Write-Utf8TextAtomic $planPath $edited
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
