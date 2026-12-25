Describe 'Scoped Cognee source contract (G4, no native G5)' {
    BeforeAll {
        $RepoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        foreach($leaf in @('runtime-values','core','vanessa','vibecoding1c-mcp','product-catalog','memory','memory-context','lifecycle')){
            . (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$leaf.ps1")
        }
        $savedHome=$env:VIBECODING1C_MCP_LOCAL_HOME
        $NativeMemoryHttp=${function:Invoke-ItlMemoryHttp}
        $NativeMachineGuid=${function:Get-ItlMemoryMachineGuid}
        function New-MemoryFixture {
            # -KeepBackend adds a second working copy on the same fixture server
            # and private home; -MainRoot makes it a branch copy of that main
            # copy; -LazyShared leaves its workspace/host datasets unmapped.
            param([string]$ProjectId='customer',[string]$MainRoot='',[switch]$KeepBackend,[switch]$LazyShared)
            $script:ProjectRoot=Join-Path $TestDrive ('Проект с пробелом '+[guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($script:ProjectRoot)
            if(-not $KeepBackend){$env:VIBECODING1C_MCP_LOCAL_HOME=Join-Path $TestDrive ('Личное состояние '+[guid]::NewGuid().ToString('N'))}
            $identity=Get-ItlMemoryWorkspace $script:ProjectRoot 'ordinary-user' -MainRoot $MainRoot
            $cycle=[guid]::NewGuid().ToString('N')
            $context=@{projectId=$ProjectId;productId='prof';catalogRevision='published-sha';knowledgeHash='knowledge';projectContext=@{customized=$true};knowledgeContext=@{productReadCandidates=@('corp');knowledgeAreas=@();conditionValues=@{};productVersion='5.0'}}
            $b=[ordered]@{schemaVersion=1;capability='scoped-cognee-memory-v1';mode='enabled';bindingId='b1';projectRoot=$script:ProjectRoot;cycleStatePath=(Join-Path $script:ProjectRoot 'cycle.json');appliedPath=(Join-Path $script:ProjectRoot 'applied.json');cycleId=$cycle;registryContextHash=(Get-ItlCatalogHash $context);context=$context;identity=$identity;provider=@{instanceId='fixture';organizationId='org';datasets=@()};memoryProjection=@{knowledgeAreas=@{};composition=@();snapshot=@{relations=@{relations=@()}}}}
            if(-not $KeepBackend){
                $script:Calls=[Collections.Generic.List[object]]::new();$script:Originals=@{};$script:BodyLoss=$false
                # Fixture server state: document name, dataset and change order
                # per data ID; shared dataset IDs per label; native dataset list.
                $script:Names=@{};$script:DocDatasets=@{};$script:Updated=@{};$script:Clock=0;$script:NativeDatasets=@();$script:SharedDatasetIds=@{};$script:Unindexed=@()
            }
            $private=@(Get-ItlMemoryPrivateScopes $b|Where-Object {-not $LazyShared -or $_.scopeKind -notin @('workspace','host')})
            $scopes=$private+@(@{scopeKind='product';scopeId='corp';label='itl_product_corp'},@{scopeKind='project';scopeId=$ProjectId;label=('itl_project_'+$ProjectId)},@{scopeKind='organization';scopeId='org';label='itl_org_org'})
            foreach($s in $scopes){
                # One native dataset per label, whichever copy maps it.
                if(-not $script:SharedDatasetIds.ContainsKey($s.label)){$script:SharedDatasetIds[$s.label]=[guid]::NewGuid().ToString()}
                $s.datasetId=$script:SharedDatasetIds[$s.label];$s.ownerId='ordinary-user';$s.permissions=@('read','write');$s.admitted=$true
            }
            $b.provider.datasets=$scopes
            Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current=$cycle;reserved='';workspaceId=$identity.workspaceId};mainWorktreePath=$MainRoot}|ConvertTo-Json)
            Write-Utf8TextAtomic $b.appliedPath (@{context=$context;contextHash=$b.registryContextHash}|ConvertTo-Json -Depth 20)
            $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot) {param($old) return $b}
            return $b
        }
        function Add-FixtureNote {
            # Places one stored note on the fixture server without a remember
            # call. -LegacyName stores it as a copy on the previous workflow
            # does after an update: under the constant name "memory".
            param($Dataset,[string]$NoteId,[string]$Fact,[string]$Status='verified',[string]$Title='',[string]$Area='',[switch]$Standing,[switch]$LegacyName)
            $note=[ordered]@{format='itl-memory-v1';noteId=$NoteId;fact=$Fact;scope=@{kind=$Dataset.scopeKind;id=$Dataset.scopeId};date='2026-11-11T10:00:00Z';status=$Status;origin=@{projectId='customer';workspaceId='other-copy';cycleId='other-cycle';source='';revision=''};applicability=@{};evidence=@(@{source='user';reference='chat 2026-11-11'})}
            if($Area){$note.applicability=@{knowledgeArea=$Area}}
            if($Standing){$note['standing']=$true}
            if($Title){$note['title']=$Title}
            $id=[guid]::NewGuid().ToString()
            $script:Originals[$id]=ConvertTo-Json -InputObject $note -Depth 20 -Compress
            $script:Names[$id]=if($LegacyName){'memory'}else{(Get-ItlMemoryDocumentName $note) -replace '\.txt$',''}
            $script:DocDatasets[$id]=$Dataset.datasetId;$script:Updated[$id]=(++$script:Clock)
            return $id
        }
        function Get-ScopeDataset {param($b,[string]$Kind) @($b.provider.datasets|Where-Object scopeKind -EQ $Kind)[0]}
        $MemoryFrontend=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/cognee-memory-mcp.ps1'
        function Start-MemoryServer {
            # The real stdio server of one working copy, kept open between
            # requests as a native client keeps it.
            param([string]$BindingPath)
            $psi=[Diagnostics.ProcessStartInfo]::new()
            $psi.FileName='powershell.exe';$psi.Arguments=Join-NativeCommandLineArguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$MemoryFrontend,'-BindingPath',$BindingPath,'-Client','cursor')
            $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
            $psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
            $psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false);$psi.StandardErrorEncoding=[Text.UTF8Encoding]::new($false)
            $process=[Diagnostics.Process]::new();$process.StartInfo=$psi;[void]$process.Start()
            return @{process=$process;stderr=$process.StandardError.ReadToEndAsync();id=0}
        }
        function Invoke-MemoryServerCall {
            # Returns the tool result, or the JSON-RPC error object.
            param($Server,[string]$Tool,[hashtable]$Arguments=@{},[switch]$AsEnvelope)
            $Server.id++
            $line=ConvertTo-Json -InputObject @{jsonrpc='2.0';id=$Server.id;method='tools/call';params=@{name=$Tool;arguments=$Arguments}} -Depth 8 -Compress
            $wire=[Text.Encoding]::UTF8.GetBytes($line+"`n")
            $Server.process.StandardInput.BaseStream.Write($wire,0,$wire.Length);$Server.process.StandardInput.BaseStream.Flush()
            $read=$Server.process.StandardOutput.ReadLineAsync()
            if(-not $read.Wait(30000)){throw 'memory server did not answer in 30 seconds'}
            $answer=$read.GetAwaiter().GetResult()
            if($null -eq $answer){throw ('memory server closed stdio: '+$Server.stderr.GetAwaiter().GetResult())}
            $message=$answer|ConvertFrom-Json
            if($AsEnvelope){return $message}
            if($message.PSObject.Properties['error']){return $message.error}
            return ($message.result.content[0].text|ConvertFrom-Json)
        }
        function Stop-MemoryServer {
            param($Server)
            # Returns what the server wrote to stderr: its unexpected causes.
            try{
                $Server.process.StandardInput.Close()
                if(-not $Server.process.WaitForExit(10000)){$null=Stop-NativeProcessForSafety -Process $Server.process}
                if($Server.stderr.Wait(5000)){return [string]$Server.stderr.GetAwaiter().GetResult()}
                return ''
            }finally{$Server.process.Dispose()}
        }
        function Install-MemoryPolicyFixture {
            # Installs the owner rule for each client; returns the first one.
            param([string]$Root,[string[]]$Clients=@('cursor'))
            $contract=Read-ItlMemoryJson (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
            [void][IO.Directory]::CreateDirectory((Join-Path $Root '.agent-1c'))
            $manifest=@{tools=@($Clients);files=@{}};$installed=@()
            foreach($client in $Clients){
                $relative=if($client -eq 'cursor'){'.cursor/rules/project-memory.mdc'}else{
                    if(-not (Test-Path -LiteralPath 'Function:\Get-ItlClientAdapter')){. (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.client-adapters.ps1')}
                    ([string](Get-ItlClientAdapter -Client $client).rulesPath).TrimEnd('/')+'/project-memory.md'
                }
                $policy=Join-Path $Root $relative
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $policy))
                Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/fixtures/scoped-memory/project-memory.md') -Destination $policy
                $manifest.files[$relative]=@{source='content/rules/project-memory.md';installedHash=(Get-FileHash -LiteralPath $policy -Algorithm SHA256).Hash.ToLowerInvariant();userModified=$false}
                $installed+=$policy
            }
            Write-Utf8TextAtomic (Join-Path $Root '.ai-rules.json') ($manifest|ConvertTo-Json -Depth 12)
            Write-Utf8TextAtomic (Join-Path $Root '.agent-1c/dependency-lock.json') (@{schemaVersion=1;dependencies=@{aiRules1c=@{commit=$contract.rulesCandidateCommit}}}|ConvertTo-Json -Depth 10)
            return $installed[0]
        }
        function Mock-IndexedFixtureNotes {
            Mock Invoke-ItlMemoryHttp {
                $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
                $hits=@($script:DocDatasets.Keys|Where-Object {$Body.dataset_ids -contains $script:DocDatasets[$_]}|ForEach-Object {
                    @{dataset_id=$script:DocDatasets[$_];metadata=@{data_id=$_}}
                })
                return @{status=200;body=$hits}
            } -ParameterFilter {$Path -eq '/api/v1/recall'}
        }
        function Get-ProjectDataset {param($b) @($b.provider.datasets|Where-Object scopeKind -EQ 'project')[0]}
    }
    BeforeEach {
        # A fixed machine identity: the host scope must not depend on the runner.
        Mock Get-ItlMemoryMachineGuid {'fixture-machine-guid'}
        Mock Get-ItlMemoryHostName {'FIXTURE-HOST'}
        $b=New-MemoryFixture
        # The fixture repeats the qualified Cognee 1.6.5 behaviour (evidence
        # metadata-qualification-2026-11-11): a note is one uploaded file, the
        # listed name is its file name without extension and follows every
        # update, metadata never changes, a second document of the same name is
        # 409 on creation only, POST /datasets returns the existing dataset.
        Mock Invoke-ItlMemoryHttp {
            param($Provider,$Method,$Path,$Body,$DeadlineUtc,$ContentType,$Raw)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            if($Path -eq '/api/v1/users/me'){return @{status=200;body=@{id='ordinary-user';is_superuser=$false}}}
            if($Path -eq '/api/v1/datasets' -and $Method -eq 'GET'){
                $listed=@($script:NativeDatasets)
                return @{status=200;body=$(if($Raw){ConvertTo-Json -InputObject $listed -Compress}else{,$listed})}
            }
            if($Path -eq '/api/v1/datasets' -and $Method -eq 'POST'){
                $existing=@($script:NativeDatasets|Where-Object {$_.name -ceq $Body.name})
                if(-not $existing.Count){$existing=@(@{name=$Body.name;id=[guid]::NewGuid().ToString();ownerId='ordinary-user'});$script:NativeDatasets+=$existing}
                return @{status=200;body=$existing[0]}
            }
            $file=[regex]::Match([string]$Body,'(?s)name="data"; filename="([^"]*)"\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n(.*?)\r\n--itl_')
            if($Path -eq '/api/v1/remember'){
                $ContentType | Should -Match '^multipart/form-data; boundary=itl_'
                $datasetId=[regex]::Match($Body,'name="datasetId"\r\n\r\n([^\r]*)\r\n').Groups[1].Value
                $name=$file.Groups[1].Value -replace '\.txt$',''
                $taken=@($script:Names.Keys|Where-Object {$script:Names[$_] -ceq $name -and $script:DocDatasets[$_] -ceq $datasetId})
                if($taken.Count){return @{status=409;body=@{detail='Document already exists; use the update endpoint';data_id=$taken[0]}}}
                $id=[guid]::NewGuid().ToString()
                $script:Originals[$id]=$file.Groups[2].Value;$script:Names[$id]=$name;$script:DocDatasets[$id]=$datasetId;$script:Updated[$id]=(++$script:Clock)
                if($script:BodyLoss){throw 'MEMORY_TRANSPORT_UNCONFIRMED'}
                return @{status=200;body=@{items=@(@{id=$id})}}
            }
            if($Path -match '/data/([^/]+)/raw$'){
                $id=$Matches[1];if($script:Originals.ContainsKey($id)){return @{status=200;body=$script:Originals[$id]}}
                return @{status=404;body=''}
            }
            if($Path -match '/datasets/([^/]+)/data\?limit=1000$'){
                # A document a test stored without a dataset is listed everywhere;
                # without a name it carries the previous constant name.
                $listed=$Matches[1]
                return @{status=200;body=@($script:Originals.Keys|Where-Object {-not $script:DocDatasets.ContainsKey($_) -or $script:DocDatasets[$_] -ceq $listed}|ForEach-Object {
                    @{id=$_;name=$(if($script:Names.ContainsKey($_)){$script:Names[$_]}else{'memory'});updatedAt=('2026-11-11T10:{0:00}:{1:00}' -f [Math]::Floor([int]$script:Updated[$_]/60),([int]$script:Updated[$_]%60))}
                })}
            }
            if($Method -eq 'PATCH'){
                $id=([regex]::Match($Path,'data_id=([^&]+)')).Groups[1].Value
                $script:Originals[$id]=$file.Groups[2].Value;$script:Names[$id]=$file.Groups[1].Value -replace '\.txt$','';$script:Updated[$id]=(++$script:Clock)
                return @{status=200;body=@{status='incremental'}}
            }
            if($Path -eq '/api/v1/recall'){return @{status=200;body=@()}}
            if($Path -match '/datasets/([^/]+)/processing-status$'){
                $listed=$Matches[1]
                return @{status=200;body=@{items=@($script:Originals.Keys|Where-Object {$script:DocDatasets[$_] -ceq $listed}|ForEach-Object {@{id=$_;completed=($script:Unindexed -cnotcontains $_)}})}}
            }
            if($Path -like '/api/v1/datasets/status*'){return @{status=200;body=@{}}}
            if($Path -eq '/api/v1/forget'){$script:Originals.Remove($Body.dataId);return @{status=200;body=@{}}}
            throw "unexpected fixture call $Method $Path"
        }
    }
    AfterAll {$env:VIBECODING1C_MCP_LOCAL_HOME=$savedHome}

    It 'binds the scoped memory policy to the same fork candidate as the installer pin' {
        $contract=Read-ItlMemoryJson (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
        $lock=Read-ItlMemoryJson (Join-Path $RepoRoot 'templates/dependency-lock.json')
        $contract.rulesCandidateCommit | Should -BeExactly $lock.dependencies.aiRules1c.commit
        # The new candidate cannot inherit historical G5 proof for its MO changes.
        $contract.candidateStatus | Should -Match 'MO and publication pending'
    }

    It 'resolves seven areas, rejects implicit writes and does not infer a product home' {
        # A real applied G3 record retains client compatibility/proof bytes;
        # it is larger than a memory note without enlarging the tool context.
        $applied=Read-ItlMemoryJson $b.appliedPath
        $applied.compatibilityBaseline=@{clientSettings=('ж' * 135600)}
        Write-Utf8TextAtomic $b.appliedPath ($applied|ConvertTo-Json -Depth 20)
        (Get-Item -LiteralPath $b.appliedPath).Length | Should -BeGreaterThan 262144
        $appliedHash=(Get-FileHash -LiteralPath $b.appliedPath -Algorithm SHA256).Hash
        {Read-ItlMemoryJson $b.appliedPath} | Should -Throw '*MEMORY_RECORD_TOO_LARGE: kind=record*'
        {Assert-ItlMemoryBindingCurrent $b} | Should -Not -Throw
        {Sync-ItlMemoryContext} | Should -Not -Throw
        @(Get-ItlMemoryScopes $b read).Count | Should -Be 7
        @(Get-ItlMemoryScopes $b read|ForEach-Object {$_.scopeKind}|Sort-Object) | Should -Be @('host','organization','product','project','taskCycle','workplace','workspace')
        $persisted=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)
        $local=Invoke-ItlMemoryStatus $persisted -LocalOnly
        [Text.Encoding]::UTF8.GetByteCount(($local|ConvertTo-Json -Depth 20 -Compress)) | Should -BeLessThan 8192
        (Get-FileHash -LiteralPath $b.appliedPath -Algorithm SHA256).Hash | Should -BeExactly $appliedHash
        $destinations=@($local.destinations)
        # A row names the scope kind that dataset_name accepts; the server keeps
        # the copy-specific label and IDs.
        @($destinations|Where-Object {-not $_.scopeKind -or $_.Contains('label') -or $_.Contains('scopeId')}).Count | Should -Be 0
        Resolve-ItlMemoryDatasetName $persisted project | Should -BeExactly 'itl_project_customer'
        Resolve-ItlMemoryDatasetName $persisted organization | Should -BeExactly 'itl_org_org'
        Resolve-ItlMemoryDatasetName $persisted task | Should -BeExactly ('itl_task_'+$persisted.cycleId)
        Resolve-ItlMemoryDatasetName $persisted 'itl_org_org' | Should -BeExactly 'itl_org_org'
        $products=@(Get-ItlMemoryScopes $persisted read|Where-Object scopeKind -EQ product)
        $products.Count | Should -Be 1
        Resolve-ItlMemoryDatasetName $persisted product | Should -BeExactly $products[0].label
        # recall arguments as the stdio server parses them: no list or an empty
        # one is the admitted union, several names stay separate.
        foreach($sent in @('{"query":"q"}','{"query":"q","datasets":[]}')){
            $requested=Resolve-ItlMemoryRequestedDatasets $persisted ($sent|ConvertFrom-Json)
            ,$requested | Should -BeOfType [object[]]
            $requested.Count | Should -Be 0 -Because $sent
        }
        $requested=Resolve-ItlMemoryRequestedDatasets $persisted ('{"query":"q","datasets":["project","itl_org_org"]}'|ConvertFrom-Json)
        ($requested -join '|') | Should -BeExactly 'itl_project_customer|itl_org_org'
        $requested=Resolve-ItlMemoryRequestedDatasets $persisted ('{"query":"q","datasets":["task"]}'|ConvertFrom-Json)
        ($requested -join '|') | Should -BeExactly ('itl_task_'+$persisted.cycleId)
        $local.Contains('writeGuidance') | Should -BeFalse
        {Get-ItlMemoryScopes $b write} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        {Get-ItlMemoryScopes $b write 'itl_product_corp' 'planning'} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        $b.context.knowledgeContext.knowledgeAreas=@(@{areaId='planning';status='applicable';memoryHomeProductId='corp'})
        @(Get-ItlMemoryScopes $b write 'itl_product_corp' 'planning').Count | Should -Be 1
        $b.provider.datasets[0].scopeId='old-cycle'
        @(Get-ItlMemoryScopes $b read).Count | Should -Be 6
    }
    It 'keeps workspace/workplace stable without allocating datasets' {
        $again=Get-ItlMemoryWorkspace $b.projectRoot 'ordinary-user'
        $again.workspaceId | Should -Be $b.identity.workspaceId
        $again.workplaceId | Should -Be $b.identity.workplaceId
        $copy=Get-ItlMemoryWorkspace (Join-Path $TestDrive 'Независимая копия') 'ordinary-user'
        $copy.workspaceId | Should -Not -Be $again.workspaceId
        $copy.workplaceId | Should -Be $again.workplaceId
        $copiedState=@{memoryCycle=@{current=$b.cycleId;reserved='';workspaceId=$again.workspaceId}}
        $first=Get-ItlMemoryCycleUpdates $copiedState initial $copy.workspaceId
        $first.memoryCycle.current | Should -Not -Be $b.cycleId
        $first.memoryCycle.workspaceId | Should -Be $copy.workspaceId
        (Get-ItlMemoryCycleUpdates $first initial $copy.workspaceId).memoryCycle.current | Should -Be $first.memoryCycle.current
        $script:Calls.Count | Should -Be 0
    }
    It 'retains an ambiguous destination in private pending with no backend write' {
        {Invoke-ItlMemoryRemember $b 'Проверенная особенность' ''} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        @($local.pending).Count | Should -Be 1
        $local.pending[0].fact | Should -Be 'Проверенная особенность'
        $script:Calls.Count | Should -Be 0
    }
    It 'reports native recall failure and retries only the same admitted search on the next call' {
        $dataset=Get-ProjectDataset $b
        $trace=@{}
        Mock Invoke-ItlMemoryHttp { @{status=503;body=@{}} } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $failed=Invoke-ItlMemoryRecall $b 'Расчёт прогноза' @($dataset.label) -Trace $trace
        $failed.coverage | Should -BeExactly unavailable
        $failed.httpStatus | Should -Be 503
        $trace.failureStage | Should -BeExactly search
        $failed.continuation | Should -Match 'retry recall once'
        $failed.continuation | Should -Match 'report'
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/recall'}

        Mock Invoke-ItlMemoryHttp { @{status=200;body=@()} } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $retry=Invoke-ItlMemoryRecall $b 'Расчёт прогноза' @($dataset.label)
        $retry.coverage | Should -Not -Be unavailable
        Should -Invoke Invoke-ItlMemoryHttp -Times 2 -Exactly -ParameterFilter {
            $Path -eq '/api/v1/recall' -and $Body.query -ceq 'Расчёт прогноза' -and
            @($Body.dataset_ids).Count -eq 1 -and $Body.dataset_ids[0] -ceq $dataset.datasetId
        }
    }
    It 'classifies only the nested embedding refusal in a recall error: <case>' -TestCases @(
        @{case='handoff';detail="Error code: 403 - {'success': False, 'error': 'Access denied by security policy.'} [EmbeddingCredentialsError]";expected=$true}
        @{case='ordinary 422';detail='Invalid request';expected=$false}
        @{case='different service';detail='Error code: 403 - denied [OtherCredentialsError]';expected=$false}
        @{case='different provider status';detail='Error code: 401 - denied [EmbeddingCredentialsError]';expected=$false}
        @{case='oversized';detail=('Error code: 403 '+('x'*8192)+' [EmbeddingCredentialsError]');expected=$false}
    ) {
        param($case,$detail,$expected)
        Add-Type -AssemblyName System.Net.Http
        $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,'http://localhost/api/v1/recall')
        $response=[Net.Http.HttpResponseMessage]::new([Enum]::ToObject([Net.HttpStatusCode],422))
        $response.Content=[Net.Http.StringContent]::new((@{detail=$detail;private='private-fixture-marker'} | ConvertTo-Json -Compress))
        $ready=[Threading.Tasks.TaskCompletionSource[Net.Http.HttpResponseMessage]]::new()
        $ready.SetResult($response)
        try{
            $script:nativeRecallFailure=Complete-ItlMemoryHttp @{
                request=$request;response=$null;task=$ready.Task;deadline=[DateTime]::UtcNow.AddSeconds(5);raw=$false
            }
        }finally{$response.Dispose();$request.Dispose()}
        $script:nativeRecallFailure.body | Should -BeNullOrEmpty
        Mock Invoke-ItlMemoryHttp { $script:nativeRecallFailure } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $trace=@{elapsedMs=5}
        $r=Invoke-ItlMemoryRecall $b 'Редактор планов' -Trace $trace
        Add-ItlMemoryUsage $b recall 'fixture' 'ok' $r $trace
        $entry=(Read-ItlMemoryJson (Get-ItlMemoryPath usage $b.identity.workspaceId)).entries[-1]
        foreach($item in @($r,$entry)){
            $item.httpStatus | Should -Be 422
            $item.failureStage | Should -BeExactly search
            ($item | ConvertTo-Json -Compress -Depth 8) | Should -Not -Match 'private-fixture-marker|EmbeddingCredentialsError'
            if($expected){
                $item.failureKind | Should -BeExactly embedding_access_denied
                $item.upstreamHttpStatus | Should -Be 403
            }else{
                $item.Contains('failureKind') | Should -BeFalse
                $item.Contains('upstreamHttpStatus') | Should -BeFalse
            }
        }
        $r.coverage | Should -BeExactly unavailable
        ($r.continuation -match 'VPN.*OpenRouter') | Should -Be $expected
    }
    It 'recovers a refused write under the original note ID after native access returns' {
        $script:denyMemoryWrite=$true
        Mock Invoke-ItlMemoryHttp { @{status=403;body=@{}} } -ParameterFilter {$Path -eq '/api/v1/remember' -and $script:denyMemoryWrite}
        $argsForWrite=@{Binding=$b;Data='Проверенный факт';DatasetName='itl_project_customer';NoteId='refused'}
        $r=Invoke-ItlMemoryRemember @argsForWrite
        $r.state | Should -BeExactly rejected
        $r.httpStatus | Should -Be 403
        $r.pending | Should -BeTrue
        $r.Contains('operation') | Should -BeFalse
        Add-ItlMemoryUsage $b remember 'fixture' 'ok' $r
        $entry=(Read-ItlMemoryJson (Get-ItlMemoryPath usage $b.identity.workspaceId)).entries[0]
        $entry.outcome | Should -BeExactly rejected
        $entry.httpStatus | Should -Be 403
        $entry.Contains('saved') | Should -BeFalse
        $retry=Invoke-ItlMemoryStatus $b $r.datasetName $r.noteId
        $retry.state | Should -BeExactly rejected
        $retry.httpStatus | Should -Be 403
        $retry.continuation | Should -Match 'remember'
        $script:denyMemoryWrite=$false
        $done=Invoke-ItlMemoryRemember @argsForWrite
        $done.state | Should -BeExactly durable
        $done.operation | Should -BeExactly saved
        $done.noteId | Should -BeExactly $r.noteId
        @(($script:Originals).Keys).Count | Should -Be 1
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
    }
    It 'does not confirm a rejected update against the old original and can finish updating the same data ID' {
        $argsForWrite=@{Binding=$b;Data='Исходный факт';DatasetName='itl_project_customer';NoteId='updated-note'}
        $original=Invoke-ItlMemoryRemember @argsForWrite
        $script:denyUpdate=$true
        Mock Invoke-ItlMemoryHttp { @{status=403;body=@{}} } -ParameterFilter {$Method -eq 'PATCH' -and $script:denyUpdate}
        $argsForWrite.Data='Уточнённый факт'
        $r=Invoke-ItlMemoryRemember @argsForWrite
        $r.state | Should -BeExactly rejected
        $r.dataId | Should -BeExactly $original.dataId
        (Invoke-ItlMemoryStatus $b $r.datasetName $r.noteId $r.dataId).state | Should -BeExactly rejected
        $script:denyUpdate=$false
        $confirmed=Invoke-ItlMemoryRemember @argsForWrite
        $confirmed.operation | Should -BeExactly updated
        $confirmed.dataId | Should -BeExactly $original.dataId
        (Invoke-ItlMemoryStatus $b $r.datasetName $r.noteId $r.dataId).note.fact | Should -BeExactly $argsForWrite.Data
        @($script:Originals.Keys).Count | Should -Be 1
    }
    It 'keeps an unresolved name conflict and an older rejected receipt from replaying a write' {
        Mock Invoke-ItlMemoryHttp { @{status=409;body=@{}} } -ParameterFilter {$Path -eq '/api/v1/remember'}
        $r=Invoke-ItlMemoryRemember $b 'Факт' 'itl_project_customer' 'conflict'
        $r.state | Should -BeExactly unconfirmed
        $r.httpStatus | Should -Be 409
        (Invoke-ItlMemoryRemember $b 'Факт' 'itl_project_customer' 'conflict').state | Should -BeExactly unconfirmed
        $path=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $b $r.datasetId $r.noteId)
        $null=Update-ItlMemoryJson $path {param($old) $old.state='rejected';$old.Remove('httpStatus');return $old}
        (Invoke-ItlMemoryRemember $b 'Факт' 'itl_project_customer' 'conflict').state | Should -BeExactly unconfirmed
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/remember'}
    }
    It 'reconciles accepted body loss after restart without replaying remember' {
        $script:BodyLoss=$true
        $r=Invoke-ItlMemoryRemember $b 'Непустой факт' 'itl_project_customer' 'body-loss'
        $r.state | Should -Be 'unconfirmed'
        (Invoke-ItlMemoryStatus $b -LocalOnly).pending.Count | Should -Be 1
        $r=Invoke-ItlMemoryRemember $b 'Непустой факт' 'itl_project_customer' 'body-loss'
        $r.state | Should -Be 'durable'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        (Invoke-ItlMemoryStatus $b -NoteId body-loss -LocalOnly).preservedSource.intent.data | Should -Be 'Непустой факт'
        (Invoke-ItlMemoryStatus $b -LocalOnly).receipts[0].dataId | Should -Be $r.dataId
    }
    It 'confirms a write whose indexing was refused and keeps the note when nothing was stored' {
        # PM5 2026-12-24: the embedding service refused with 422 after the
        # document was stored. Nine notes were reported as not saved.
        $script:storeRefused=$true
        Mock Invoke-ItlMemoryHttp {
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            if($script:storeRefused){
                $id=[guid]::NewGuid().ToString()
                $script:Originals[$id]=[regex]::Match([string]$Body,'(?s)charset=utf-8\r\n\r\n(.*?)\r\n--itl_').Groups[1].Value
                $script:DocDatasets[$id]=[regex]::Match($Body,'name="datasetId"\r\n\r\n([^\r]*)\r\n').Groups[1].Value
                $script:Names[$id]=[regex]::Match([string]$Body,'filename="([^"]*)\.txt"').Groups[1].Value;$script:Unindexed+=$id
            }
            return @{status=422;body=$null}
        } -ParameterFilter {$Path -eq '/api/v1/remember'}
        $stored=Invoke-ItlMemoryRemember $b 'Сохранённый факт.' 'itl_project_customer' 'stored' @{} @(@{source='test'}) verified -Title 'Факт сохранён'
        $stored.state | Should -BeExactly durable
        $stored.searchState | Should -BeExactly pending
        $stored.guidance | Should -Not -BeNullOrEmpty
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        $script:storeRefused=$false
        $lost=Invoke-ItlMemoryRemember $b 'Потерянный факт.' 'itl_project_customer' 'lost' @{} @(@{source='test'}) verified
        $lost.state | Should -BeExactly rejected
        $lost.continuation | Should -Match 'memory_status'
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        $local.pending[0].resends | Should -BeTrue
        $local.pendingAction | Should -Match 'resends=true'
    }
    It 'confirms the stored note when indexing outlasts the wait' {
        Mock Invoke-ItlMemoryHttp {
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body;deadline=$DeadlineUtc})
            $id=[guid]::NewGuid().ToString()
            $script:Originals[$id]=[regex]::Match([string]$Body,'(?s)charset=utf-8\r\n\r\n(.*?)\r\n--itl_').Groups[1].Value
            $script:DocDatasets[$id]=[regex]::Match($Body,'name="datasetId"\r\n\r\n([^\r]*)\r\n').Groups[1].Value
            $script:Names[$id]=[regex]::Match([string]$Body,'filename="([^"]*)\.txt"').Groups[1].Value;$script:Unindexed+=$id
            throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'
        } -ParameterFilter {$Path -eq '/api/v1/remember'}
        $slow=Invoke-ItlMemoryRemember $b 'Долго индексируемый факт.' 'itl_project_customer' 'slow' @{} @(@{source='test'}) verified -BudgetSeconds 20
        $slow.state | Should -BeExactly durable
        $slow.searchState | Should -BeExactly pending
        $slow.Contains('httpStatus') | Should -BeFalse
        (@($script:Calls|Where-Object path -EQ '/api/v1/remember')[0].deadline-[DateTime]::UtcNow).TotalSeconds | Should -BeLessOrEqual 10
    }
    It 'sends a kept draft later without the agent, once and after a pause' {
        $script:refuse=$true
        Mock Invoke-ItlMemoryHttp {$script:Calls.Add(@{method=$Method;path=$Path;body=$Body});@{status=422;body=$null}} -ParameterFilter {$Path -eq '/api/v1/remember' -and $script:refuse}
        $null=Invoke-ItlMemoryRemember $b 'Урок ветки.' 'itl_project_customer' 'lesson' @{} @(@{source='test'}) verified -Title 'Урок ветки'
        $script:refuse=$false
        $draft=Get-ItlMemoryPendingPath $b 'lesson';$state=@{}
        Invoke-ItlMemoryMaintenance $b $state | Should -BeNullOrEmpty
        [IO.File]::SetLastWriteTimeUtc($draft,[DateTime]::UtcNow.AddMinutes(-6))
        $done=Invoke-ItlMemoryMaintenance $b $state
        $done.state | Should -BeExactly durable
        $done.title | Should -BeExactly 'Урок ветки'
        ($script:Originals[$done.dataId]|ConvertFrom-Json).fact | Should -BeExactly 'Урок ветки.'
        Test-Path -LiteralPath $draft | Should -BeFalse
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 2
        Invoke-ItlMemoryMaintenance $b $state | Should -BeNullOrEmpty
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 2
    }
    It 'lengthens the pause of a draft that keeps failing' {
        Mock Invoke-ItlMemoryHttp {$script:Calls.Add(@{method=$Method;path=$Path;body=$Body});@{status=422;body=$null}} -ParameterFilter {$Path -eq '/api/v1/remember'}
        $null=Invoke-ItlMemoryRemember $b 'Отклоняемый факт.' 'itl_project_customer' 'failing' @{} @(@{source='test'}) verified
        $draft=Get-ItlMemoryPendingPath $b 'failing'
        [IO.File]::SetLastWriteTimeUtc($draft,[DateTime]::UtcNow.AddMinutes(-6))
        (Invoke-ItlMemoryMaintenance $b @{}).state | Should -BeExactly rejected
        [IO.File]::SetLastWriteTimeUtc($draft,[DateTime]::UtcNow.AddMinutes(-6))
        Get-ItlMemoryDueDraft $b | Should -BeNullOrEmpty
        [IO.File]::SetLastWriteTimeUtc($draft,[DateTime]::UtcNow.AddMinutes(-11))
        (Get-ItlMemoryDueDraft $b).noteId | Should -BeExactly failing
    }
    It 'sends a draft of an unreachable server but never one refused for its content or context' {
        $script:down=$true
        Mock Invoke-ItlMemoryHttp {throw 'MEMORY_TRANSPORT_UNCONFIRMED'} -ParameterFilter {$Path -eq '/api/v1/users/me' -and $script:down}
        {Invoke-ItlMemoryRemember $b 'Факт без сервера.' 'itl_project_customer' 'offline' @{} @(@{source='test'}) verified} | Should -Throw -ExpectedMessage 'MEMORY_TRANSPORT_UNCONFIRMED*note_id=offline*'
        {Invoke-ItlMemoryRemember $b ('Длинный факт. '*60) 'itl_project_customer' 'long' @{} @(@{source='test'}) verified} | Should -Throw -ExpectedMessage 'MEMORY_NOTE_TOO_LONG*'
        {Invoke-ItlMemoryRemember $b 'Факт прежней задачи.' 'itl_project_customer' 'held' @{} @(@{source='test'}) verified -ContextHold} | Should -Throw -ExpectedMessage 'MEMORY_CONTEXT_CHANGED*'
        $script:down=$false
        foreach($id in 'offline','long','held'){[IO.File]::SetLastWriteTimeUtc((Get-ItlMemoryPendingPath $b $id),[DateTime]::UtcNow.AddMinutes(-10))}
        (Invoke-ItlMemoryMaintenance $b @{}).noteId | Should -BeExactly offline
        Invoke-ItlMemoryMaintenance $b @{} | Should -BeNullOrEmpty
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending|ForEach-Object {$_.noteId}|Sort-Object) | Should -Be @('held','long')
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
    }
    It 'repeats a creation without an answer only after a complete listing proves absence' {
        $script:silent=$true
        Mock Invoke-ItlMemoryHttp {$script:Calls.Add(@{method=$Method;path=$Path;body=$Body});throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'} -ParameterFilter {$Path -eq '/api/v1/remember' -and $script:silent}
        $write={Invoke-ItlMemoryRemember $b 'Факт без ответа.' 'itl_project_customer' 'silent' @{} @(@{source='test'}) verified}
        $first=& $write
        $first.state | Should -BeExactly unconfirmed
        $script:silent=$false
        (& $write).state | Should -BeExactly unconfirmed
        $receipt=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $b $first.datasetId 'silent')
        [IO.File]::SetLastWriteTimeUtc($receipt,[DateTime]::UtcNow.AddMinutes(-6))
        # A name of the previous format may hide this note: still unknown.
        $legacy=Add-FixtureNote (Get-ProjectDataset $b) 'other' 'Старая заметка.' -LegacyName
        (& $write).state | Should -BeExactly unconfirmed
        $script:Originals.Remove($legacy)
        (& $write).state | Should -BeExactly durable
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 2
    }
    It 'names unsaved drafts of an earlier task instead of hiding them' {
        $task=Get-ScopeDataset $b taskCycle
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Решение прежней задачи.' $task.label 'old-decision' @{} @(@{source='user'}) verified -Title 'Решение задачи'
        $script:BodyLoss=$false
        Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved=''}}|ConvertTo-Json)
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        @($local.pending).Count | Should -Be 0
        $local.earlierCyclePending[0].title | Should -BeExactly 'Решение задачи'
        $local.earlierCycleAction | Should -Match 'history=true'
    }
    It 'continues only indexing that ended with an error, at most once in 30 minutes' {
        $project=Get-ProjectDataset $b;$org=Get-ScopeDataset $b organization
        $script:IndexStates=@{$project.datasetId='DATASET_PROCESSING_ERRORED';$org.datasetId='DATASET_PROCESSING_STARTED'}
        Mock Invoke-ItlMemoryHttp {$script:Calls.Add(@{method=$Method;path=$Path;body=$Body});@{status=200;body=$script:IndexStates}} -ParameterFilter {$Path -like '/api/v1/datasets/status*'}
        Mock Invoke-ItlMemoryHttp {$script:Calls.Add(@{method=$Method;path=$Path;body=$Body});@{status=200;body=@{}}} -ParameterFilter {$Path -eq '/api/v1/cognify'}
        $state=@{};$null=Invoke-ItlMemoryMaintenance $b $state;$null=Invoke-ItlMemoryMaintenance $b $state
        $started=@($script:Calls|Where-Object path -EQ '/api/v1/cognify')
        $started.Count | Should -Be 1
        @($started[0].body.datasetIds) | Should -Be @($project.datasetId)
        $started[0].body.runInBackground | Should -BeTrue
    }
    It 'answers by words when search by meaning is <case>' -TestCases @(
        @{case='refused by the embedding service';reason='embedding_access_denied'}
        @{case='too slow';reason='search_timeout'}
    ) {
        param($case,$reason)
        $project=Get-ProjectDataset $b
        $near=Add-FixtureNote $project 'words' 'Очистка контура удаляет версии плана.'
        $script:reason=$reason
        Mock Invoke-ItlMemoryHttp {
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            if($Body.search_type -ceq 'CHUNKS_LEXICAL'){return @{status=200;body=@(@{text='{"fact":"Очистка контура удаляет версии плана."}';score=0;dataset_id=$project.datasetId;metadata=@{data_id=$near}})}}
            if($script:reason -eq 'search_timeout'){throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'}
            return @{status=422;body=$null;failureKind='embedding_access_denied'}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $trace=@{elapsedMs=5}
        $r=Invoke-ItlMemoryRecall $b 'очистку контуров с версиями планов' -Trace $trace
        @($r.cards|ForEach-Object {$_.noteId}) | Should -Be @('words')
        $r.coverage | Should -BeExactly partial
        $r.searchFallback.reason | Should -BeExactly $reason
        $r.continuation | Should -Not -BeNullOrEmpty
        Add-ItlMemoryUsage $b recall 'fixture' 'ok' $r $trace
        $entry=(Read-ItlMemoryJson (Get-ItlMemoryPath usage $b.identity.workspaceId)).entries[-1]
        $entry.searchFallback | Should -BeExactly $reason
        $entry.searchType | Should -BeExactly CHUNKS_LEXICAL
        @($script:Calls|Where-Object path -EQ '/api/v1/recall').Count | Should -Be 2
    }
    It 'puts the closest fact first across datasets and a service fragment behind it' {
        $b.provider.profile='cognee-qwen4096-v1'
        $project=Get-ProjectDataset $b;$org=Get-ScopeDataset $b organization;$place=Get-ScopeDataset $b workplace
        $one=Add-FixtureNote $project 'answer' 'Ответ на вопрос.';$two=Add-FixtureNote $project 'second' 'Второй ответ.'
        $noise=Add-FixtureNote $org 'noise' 'Посторонний дефект.';$far=Add-FixtureNote $place 'far-place' 'Правило рабочего места.'
        $script:Ranked=@(
            @{text='"evidence":[]';score=0.27;dataset_id=$org.datasetId;metadata=@{data_id=$noise}}
            @{text='{"fact":"b"}';score=0.38;dataset_id=$place.datasetId;metadata=@{data_id=$far}}
            @{text='"evidence":[]';score=0.29;dataset_id=$project.datasetId;metadata=@{data_id=$one}}
            @{text='{"fact":"a"}';score=0.30;dataset_id=$project.datasetId;metadata=@{data_id=$one}}
            @{text='{"fact":"c"}';score=0.31;dataset_id=$project.datasetId;metadata=@{data_id=$two}})
        Mock Invoke-ItlMemoryHttp {@{status=200;body=@($script:Ranked)}} -ParameterFilter {$Path -eq '/api/v1/recall'}
        @((Invoke-ItlMemoryRecall $b 'вопрос').cards|ForEach-Object {$_.noteId}) | Should -Be @('answer','second','noise','far-place')
    }
    It 'names close saved notes and advises on level, incident key and title' {
        $b.provider.profile='cognee-qwen4096-v1'
        $project=Get-ProjectDataset $b
        $old=Add-FixtureNote $project 'old' 'Пояснения размещаются в подсказках.' -Title 'Пояснения в подсказках'
        $other=Add-FixtureNote $project 'other' 'Другая тема.'
        $script:Close=@(
            @{score=0.01;dataset_id=$project.datasetId;metadata=@{data_id='own'}}
            @{score=0.15;dataset_id=$project.datasetId;metadata=@{data_id=$old}}
            @{score=0.27;dataset_id=$project.datasetId;metadata=@{data_id=$other}})
        Mock Invoke-ItlMemoryHttp {@{status=200;body=@($script:Close)}} -ParameterFilter {$Path -eq '/api/v1/recall'}
        $similar=@(Get-ItlMemorySimilarNotes $b 'own' 'Подписи в подсказках' 'Пояснения к флагам размещаются в подсказках.')
        $similar.Count | Should -Be 1
        $similar[0].noteId | Should -BeExactly old
        $similar[0].title | Should -BeExactly 'Пояснения в подсказках'
        $proof=@(@{source='test'})
        $advice=(Invoke-ItlMemoryRemember $b 'Дефект ITL: загрузка падает.' 'itl_project_customer' 'defect' @{} $proof verified).guidance
        foreach($field in 'incidentKey','organization','knowledgeArea','title'){$advice | Should -Match $field}
        $keyed=Invoke-ItlMemoryRemember $b 'Повторить команду.' 'itl_org_org' 'keyed' @{incidentKey='LOAD_FAILED@config-load';incidentGeneration=0} $proof verified -Title ('Обход — Дефект ITL LOAD_FAILED@config-load')
        $keyed.Contains('guidance') | Should -BeFalse
        Get-ItlMemoryNoteTitle @{fact='PM5. План заданий хранится в отдельном регистре. Детали.'} | Should -BeExactly 'PM5. План заданий хранится в отдельном регистре.'
    }
    It 'shows the short host, workplace and task lists beside three full levels' {
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        $shape=[ordered]@{project=30;organization=30;product=20;workplace=1;host=2;taskCycle=10}
        foreach($kind in $shape.Keys){
            for($number=1;$number -le $shape[$kind];$number++){$null=Add-FixtureNote (Get-ScopeDataset $b $kind) "$kind-$number" 'Обычная заметка.' -Title "Особенность PM5 уровня ${kind}, случай ${number}: длинное условие, причина и обход" -Area $(if($kind -eq 'product'){'planning'}else{''})}
        }
        $index=@((Invoke-ItlMemoryStatus $b).index)
        foreach($kind in 'workplace','host','taskCycle'){@(@($index|Where-Object level -EQ $kind)[0].notes).Count | Should -Be $shape[$kind]}
        foreach($kind in 'project','organization','product'){@(@($index|Where-Object level -EQ $kind)[0].notes).Count | Should -BeGreaterThan 9}
        (@($index|ForEach-Object {$_.more+@($_.notes).Count})|Measure-Object -Sum).Sum | Should -Be 93
    }
    It 'finishes a refused write between two calls of a real stdio server' {
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $dataset=(Get-ScopeDataset $b project).datasetId;$dataId=[guid]::NewGuid().ToString();$ready=Join-Path $TestDrive 'draft-port.txt'
        $job=Start-Job -ArgumentList $ready,$dataset,$dataId -ScriptBlock {
            param($Ready,$Dataset,$DataId)
            $ErrorActionPreference='Stop'
            $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$original='';$name=''
            try{
                $listener.Start();[IO.File]::WriteAllText($Ready,[string]$listener.LocalEndpoint.Port)
                while($true){
                    $peer=$listener.AcceptTcpClient();$peer.ReceiveTimeout=10000
                    try{
                        $stream=$peer.GetStream();$reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$false,1024,$true)
                        $request=$reader.ReadLine();$length=0
                        if($request -ceq 'QUIT'){return}
                        while($header=$reader.ReadLine()){
                            if($header -match '^Content-Length: (\d+)$'){$length=[int]$Matches[1]}
                            if($header -match '^Expect: 100-continue$'){$ack=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n");$stream.Write($ack,0,$ack.Length)}
                        }
                        $body=[char[]]::new($length);if($length){[void]$reader.ReadBlock($body,0,$length)};$body=-join $body
                        $json=switch -Wildcard ($request){
                            'GET /api/v1/users/me *' {'{"id":"ordinary-user","is_superuser":false}'}
                            'POST /api/v1/remember *' {
                                $original=[regex]::Match($body,'(?s)\r\n\r\n(\{"format":"itl-memory-v1".*?)\r\n--itl_').Groups[1].Value
                                $name=[regex]::Match($body,'filename="([^"]*)\.txt"').Groups[1].Value
                                '{"items":[{"id":"'+$DataId+'"}]}'
                            }
                            "GET /api/v1/datasets/$Dataset/data?limit=1000 *" {if($original){ConvertTo-Json -InputObject @(@{id=$DataId;name=$name}) -Compress}else{'[]'}}
                            '*?limit=1000 *' {'[]'}
                            '*/raw *' {$original}
                            'GET /api/v1/datasets *' {'[]'}
                            default {'{}'}
                        }
                        $bytes=[Text.Encoding]::UTF8.GetBytes([string]$json)
                        $prefix=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
                        $stream.Write($prefix,0,$prefix.Length);$stream.Write($bytes,0,$bytes.Length)
                        ($request -replace ' HTTP/1.1$','')
                    }finally{$peer.Dispose()}
                }
            }finally{$listener.Stop()}
        }
        try{
            $until=[DateTime]::UtcNow.AddSeconds(10)
            while(-not (Test-Path -LiteralPath $ready) -and [DateTime]::UtcNow -lt $until){Start-Sleep -Milliseconds 25}
            Mock Invoke-ItlMemoryHttp {@{status=422;body=$null}} -ParameterFilter {$Path -eq '/api/v1/remember'}
            (Invoke-ItlMemoryRemember $b 'Fixture lesson' 'itl_project_customer' 'later' @{} @(@{source='test'}) verified -Title 'Later').state | Should -BeExactly rejected
            [IO.File]::SetLastWriteTimeUtc((Get-ItlMemoryPendingPath $b 'later'),[DateTime]::UtcNow.AddMinutes(-6))
            $b.provider.url='http://127.0.0.1:'+([IO.File]::ReadAllText($ready))+'/'
            $b.provider.credentialFile=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json'
            Write-Utf8TextAtomic $b.provider.credentialFile '{"apiKey":"fixture"}'
            $path=Get-ItlMemoryPath binding $b.projectRoot
            $null=Update-ItlMemoryJson $path {param($old) return $b}
            $server=Start-MemoryServer $path
            try{
                $start=Invoke-MemoryServerCall $server memory_status
                @($start.pending).Count | Should -Be 1
                $start.PSObject.Properties['settledDrafts'] | Should -BeNullOrEmpty
                $next=Invoke-MemoryServerCall $server memory_status @{local_only=$true}
                @($next.pending).Count | Should -Be 0
                $next.settledDrafts[0].noteId | Should -BeExactly later
                $next.settledDrafts[0].dataId | Should -BeExactly $dataId
            }finally{$serverErrors=Stop-MemoryServer $server}
            $serverErrors | Should -BeNullOrEmpty
            # A blocked accept would hold Stop-Job for two minutes.
            $quit=[Net.Sockets.TcpClient]::new('127.0.0.1',[int][IO.File]::ReadAllText($ready))
            try{$line=[Text.Encoding]::ASCII.GetBytes("QUIT`n");$quit.GetStream().Write($line,0,$line.Length);$job | Wait-Job -Timeout 10 | Should -Not -BeNullOrEmpty}finally{$quit.Dispose()}
            @(@(Receive-Job $job)|Where-Object {$_ -ceq 'POST /api/v1/remember'}).Count | Should -Be 1
        }finally{$job | Stop-Job; $job | Remove-Job -Force}
    }
    It 'updates the exact original when evidence/status change even with the same fact' {
        $r=Invoke-ItlMemoryRemember $b 'Stable fact' 'itl_project_customer' 'same-fact'
        $r.state | Should -Be 'durable'
        # A fresh ordinary reader may know the native ID without a local receipt.
        $key=Get-ItlMemoryRecordKey $b (Get-ProjectDataset $b).datasetId same-fact
        Remove-Item -LiteralPath (Get-ItlMemoryPath receipt $key)
        $r=Invoke-ItlMemoryRemember $b 'Stable fact' 'itl_project_customer' 'same-fact' @{} @(@{source='test'}) verified -DataId $r.dataId
        $r.state | Should -Be 'durable'
        ($script:Originals[$r.dataId]|ConvertFrom-Json).status | Should -Be 'verified'
        @($script:Calls|Where-Object method -EQ 'PATCH').Count | Should -Be 1
        @($script:Calls|Where-Object method -EQ 'PATCH')[0].body | Should -Match 'Content-Disposition: form-data; name="data"; filename="verified~~Stable fact~[0-9a-f]{8}\.txt"'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
    }
    It 'lists own durable candidates until the same note is verified with evidence' {
        # recall drops candidates; a 2026-11-08 pilot left a user decision as
        # an unreachable candidate. Local status is the writer's way back.
        $hypothesis=Invoke-ItlMemoryRemember $b 'Гипотеза о причине' 'itl_project_customer' 'hypothesis'
        $hypothesis.state | Should -Be 'durable'
        $legacy=Invoke-ItlMemoryRemember $b 'Старая квитанция' 'itl_project_customer' 'legacy-candidate'
        $legacyPath=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $b (Get-ProjectDataset $b).datasetId 'legacy-candidate')
        $null=Update-ItlMemoryJson $legacyPath {param($old) [ordered]@{schemaVersion=1;state=$old.state;noteId=$old.noteId;datasetId=$old.datasetId;dataId=$old.dataId;contentHash=$old.contentHash}}
        $null=Invoke-ItlMemoryRemember $b 'Checked fact' 'itl_project_customer' 'checked' @{} @(@{source='user';reference='task confirmation'}) verified
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        @($local.candidates.noteId|Sort-Object) | Should -Be @('hypothesis','legacy-candidate')
        $card=@($local.candidates|Where-Object noteId -EQ 'hypothesis')[0]
        $card.fact | Should -BeExactly 'Гипотеза о причине'
        $card.dataId | Should -Be $hypothesis.dataId
        $card.dataset | Should -BeExactly 'itl_project_customer'
        @($local.candidates|Where-Object noteId -EQ 'legacy-candidate')[0].fact | Should -BeExactly 'Старая квитанция'
        $local.candidateAction | Should -Match 'status=verified and evidence'
        @($local.receipts|Where-Object noteId -EQ 'checked')[0].status | Should -Be 'verified'
        $verified=Invoke-ItlMemoryRemember $b 'Гипотеза о причине' 'itl_project_customer' 'hypothesis' @{} @(@{source='check';reference='passed /itl-check'}) verified -DataId $hypothesis.dataId
        $verified.state | Should -Be 'durable'
        $null=Invoke-ItlMemoryRetire $b 'itl_project_customer' 'legacy-candidate'
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        @($local.candidates).Count | Should -Be 0
        $local.Contains('candidateAction') | Should -BeFalse
        @($local.receipts|Where-Object noteId -EQ 'hypothesis')[0].status | Should -Be 'verified'
    }
    It 'retains a changed unresolved pending instead of overwriting its source' {
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'First' 'itl_project_customer' 'pending'
        {Invoke-ItlMemoryRemember $b 'Second' 'itl_project_customer' 'pending'} | Should -Throw '*MEMORY_PENDING_CONFLICT*'
        {Invoke-ItlMemoryRemember $b 'First' 'itl_org_org' 'pending'} | Should -Throw '*MEMORY_DESTINATION_LOCKED*'
        (Invoke-ItlMemoryStatus $b -LocalOnly).pending[0].fact | Should -Be 'First'
        (Invoke-ItlMemoryStatus $b -LocalOnly).pending[0].sent | Should -BeTrue
        {Invoke-ItlMemoryRetire $b '' 'pending'} | Should -Throw '*MEMORY_ARGUMENT_REQUIRED*'
    }
    It 'completes or discards an unsent draft under its ID after a stale client rejection' {
        # Pilot 2026-11-08: a stale facade kept a candidate draft that could be
        # neither verified under its ID nor closed, so a second ID was needed.
        $stale=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot);$stale.bindingId='old-client'
        $fact='Клиентский режим редактора плана — легаси'
        {Invoke-ItlMemoryRemember $stale $fact '' 'draft'} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        $evidence=@(@{source='user';reference='task confirmation'})
        {Invoke-ItlMemoryRemember $stale $fact 'itl_project_customer' 'draft' @{} $evidence verified} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        $script:Calls.Count | Should -Be 0
        $draft=(Invoke-ItlMemoryStatus $b -NoteId draft -LocalOnly).pending[0]
        $draft.sent | Should -BeFalse
        $draft.status | Should -Be 'verified'
        $draft.evidence[0].reference | Should -Be 'task confirmation'
        $r=Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' 'draft' @{} $evidence verified
        $r.state | Should -Be 'durable'
        ($script:Originals[$r.dataId]|ConvertFrom-Json).status | Should -Be 'verified'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        $sourceRoot=Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $b.identity.workspaceId
        $saved=Read-ItlMemoryJson (Join-Path $sourceRoot ((Get-ItlCatalogHash 'draft')+'.json'))
        $saved.intent.status | Should -Be 'verified'
        $saved.replacedIntents[0].status | Should -Be 'candidate'
        @($saved.replacedIntents).Count | Should -Be 1
        $saved.replacedIntents[0].datasetName | Should -Be ''

        {Invoke-ItlMemoryRemember $stale 'Заменённый черновик' '' 'replaced'} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        {Invoke-ItlMemoryRetire $stale '' 'replaced'} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        $calls=$script:Calls.Count
        (Invoke-ItlMemoryRetire $b '' 'replaced').state | Should -Be 'discarded-unsent'
        $script:Calls.Count | Should -Be $calls
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        (Read-ItlMemoryJson (Join-Path $sourceRoot ((Get-ItlCatalogHash 'replaced')+'.discarded.json'))).intent.data | Should -Be 'Заменённый черновик'
        {Invoke-ItlMemoryRetire $b '' 'replaced'} | Should -Throw '*MEMORY_ARGUMENT_REQUIRED*'
        {Invoke-ItlMemoryRemember $stale 'Черновик с назначением' '' 'named'} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        (Invoke-ItlMemoryRetire $b 'itl_project_customer' 'named').state | Should -Be 'discarded-unsent'
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
    }
    It 'lets only one of two competing unsent drafts reach the backend' {
        $script:RaceBinding=$b;$script:Race=$true
        Mock Assert-ItlMemoryBindingCurrent {
            if($script:Race){$script:Race=$false;$null=Invoke-ItlMemoryRemember $script:RaceBinding 'Победитель' 'itl_project_customer' 'race' @{} @(@{source='user'}) verified}
        }
        {Invoke-ItlMemoryRemember $b 'Проигравший' 'itl_project_customer' 'race'} | Should -Throw '*MEMORY_PENDING_CONFLICT*'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
        @($script:Originals.Values|ForEach-Object {($_|ConvertFrom-Json).fact}) | Should -Be @('Победитель')
    }
    It 'reserves one cycle across repeated reset/resume and invalidates an old client' {
        $state=@{memoryCycle=@{current=$b.cycleId;reserved='';workspaceId=$b.identity.workspaceId}}
        $reserved=Get-ItlMemoryCycleUpdates $state reserve
        $state.memoryCycle=$reserved.memoryCycle
        (Get-ItlMemoryCycleUpdates $state reserve).memoryCycle.reserved | Should -Be $state.memoryCycle.reserved
        Write-Utf8TextAtomic $b.cycleStatePath ($state|ConvertTo-Json)
        {Assert-ItlMemoryBindingCurrent $b} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        $next=Get-ItlMemoryCycleUpdates $state complete
        $next.memoryCycle.current | Should -Be $state.memoryCycle.reserved
        $next.memoryCycle.reserved | Should -Be ''
    }
    It 'refuses a stale registry context before sending recall' {
        $b.registryContextHash='other'
        {Invoke-ItlMemoryRecall $b 'query'} | Should -Throw '*MEMORY_STALE_CONTEXT*'
        $script:Calls.Count | Should -Be 0
    }
    It 'returns current authorized originals instead of stale CHUNKS and caps scope' {
        $r=Invoke-ItlMemoryRemember $b 'Current fact' 'itl_project_customer' 'current' @{} @(@{source='proof'}) verified
        $dataset=Get-ProjectDataset $b
        $script:BudgetOriginalIds=@($r.dataId)
        foreach($number in 2..8){
            $other=Invoke-ItlMemoryRemember $b ('Current fact '+$number+': validate the object identifier before the fixture operation.') 'itl_project_customer' ('current-'+$number) @{} @(@{source='proof'}) verified
            $script:BudgetOriginalIds+=,$other.dataId
        }
        Mock Invoke-ItlMemoryHttp {param($Provider,$Method,$Path,$Body)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            @{status=200;body=@($script:BudgetOriginalIds|ForEach-Object {@{text='Wrong stale chunk';dataset_id=$dataset.datasetId;metadata=@{data_id=$_}}})}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $recall=Invoke-ItlMemoryRecall $b query
        $recall.cards[0].fact | Should -Be 'Current fact'
        $recall.cards.Count | Should -Be 8
        $recall.sourceLookups | Should -Be 8
        $call=@($script:Calls|Where-Object path -EQ '/api/v1/recall')
        $call.Count | Should -Be 1
        $call[0].body.dataset_ids.Count | Should -Be 7
        $call[0].body.search_type | Should -Be CHUNKS
        $call[0].body.top_k | Should -Be 24
        # D8 is 1600 actual tokens, not 1600 UTF-8 bytes. Preserve the
        # native failure: eight applicable current facts must not become two.
        $payload=ConvertTo-Json -InputObject $recall -Depth 40 -Compress
        $recall.utf8Bytes | Should -Be ([Text.Encoding]::UTF8.GetByteCount($payload))
        $recall.utf8Bytes | Should -BeGreaterThan 1600
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        $payloadTokens=Measure-ItlMemoryTokens $payload
        $payloadTokens.measurement | Should -Be 'measured-encode-ordinary'
        $payloadTokens.cl100k_base | Should -BeLessOrEqual 1600
        $payloadTokens.o200k_base | Should -BeLessOrEqual 1600

        # The native multi-dataset response can contain top_k rows per dataset.
        # Preserve the original eight authorized originals and all assertions above.
        $product=@($b.provider.datasets|Where-Object scopeKind -EQ product)[0]
        $script:GroupedRecallChunks=@()
        foreach($number in 1..24){
            $id=[guid]::NewGuid().ToString()
            $note=$script:Originals[$r.dataId]|ConvertFrom-Json
            $note.noteId='corp-only-'+$number
            $note.scope=[pscustomobject]@{kind='product';id='corp'}
            $note.applicability=[pscustomobject]@{availableIn=@('corp');knowledgeArea='planning'}
            $script:Originals[$id]=ConvertTo-Json $note -Depth 30 -Compress
            # A lexical hit contains the searched term; the term-share threshold
            # keeps every fragment of this fixture.
            $script:GroupedRecallChunks+=,@{text='Untrusted grouped fragment Object.ErrorCode';dataset_id=$product.datasetId;metadata=@{data_id=$id}}
        }
        $script:GroupedRecallChunks+=@($script:BudgetOriginalIds|ForEach-Object {@{text='Wrong stale chunk Object.ErrorCode';dataset_id=$dataset.datasetId;metadata=@{data_id=$_}}})
        Mock Invoke-ItlMemoryHttp {
            param($Provider,$Method,$Path,$Body)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            @{status=200;body=@($script:GroupedRecallChunks)}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $grouped=Invoke-ItlMemoryRecall $b query
        $grouped.cards.Count | Should -Be 8
        $grouped.cards[0].noteId | Should -Be current
        $grouped.sourceLookups | Should -BeLessOrEqual 24
        @($script:Calls|Where-Object path -EQ '/api/v1/recall').Count | Should -Be 2
        $lexical=Invoke-ItlMemoryRecall $b 'Object.ErrorCode' -SearchType CHUNKS_LEXICAL
        $lexical.cards.Count | Should -Be 8
        @($script:Calls|Where-Object path -EQ '/api/v1/recall')[-1].body.search_type | Should -BeExactly CHUNKS_LEXICAL
        $lexical.PSObject.Properties.Name | Should -Not -Contain reformulation

    }
    It 'reports native warming-up status as empty memory, not partial coverage' {
        # Exact native shape observed from the qualified deployment while every
        # admitted dataset was still empty (2026-11-06 pilot branches).
        Mock Invoke-ItlMemoryHttp {param($Provider,$Method,$Path,$Body)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            @{status=200;body=@(@{source='system';status='memory_warming_up';text='Memory is still warming up: no knowledge graph data exists yet for the requested datasets.';datapoint_count=0;threshold=1;error_class=$null;error_message=$null})}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $empty=Invoke-ItlMemoryRecall $b 'PM5 задачи пакетная выдача'
        @($empty.cards).Count | Should -Be 0
        $empty.coverage | Should -BeExactly empty
        $empty.backendStatus | Should -BeExactly memory_warming_up
        $empty.sourceLookups | Should -Be 0
        @($script:Calls|Where-Object path -Like '*/raw').Count | Should -Be 0

        # An unknown system status stays conservative.
        Mock Invoke-ItlMemoryHttp {param($Provider,$Method,$Path,$Body)
            @{status=200;body=@(@{source='system';status='something_else';datapoint_count=0})}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        (Invoke-ItlMemoryRecall $b query).coverage | Should -BeExactly partial
    }
    It 'retires one exact note without deleting the dataset' {
        $r=Invoke-ItlMemoryRemember $b 'Retire me' 'itl_project_customer' 'old'
        $key=Get-ItlMemoryRecordKey $b (Get-ProjectDataset $b).datasetId old
        Remove-Item -LiteralPath (Get-ItlMemoryPath receipt $key)
        (Invoke-ItlMemoryRetire $b 'itl_project_customer' old -DataId $r.dataId).state | Should -Be retired
        $script:Originals.ContainsKey($r.dataId) | Should -BeFalse
        @($script:Calls|Where-Object method -EQ DELETE).Count | Should -Be 0
    }
    It 'reconciles pending through status without a second write' {
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Status recovery' 'itl_project_customer' 'status'
        (Invoke-ItlMemoryStatus $b 'itl_project_customer' status).state | Should -Be durable
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
    }
    It 'settles a sent pending write of a retired note' {
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Отправленное правило' 'itl_project_customer' 'sent-retired'
        (Invoke-ItlMemoryStatus $b -LocalOnly).pending[0].sent | Should -BeTrue
        $script:BodyLoss=$false
        (Invoke-ItlMemoryRetire $b 'itl_project_customer' 'sent-retired').state | Should -Be retired
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        $sourceRoot=Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $b.identity.workspaceId
        (Read-ItlMemoryJson (Join-Path $sourceRoot ((Get-ItlCatalogHash 'sent-retired')+'.retired.json'))).intent.data | Should -Be 'Отправленное правило'
        # A copy whose earlier helper retired the note but kept the sent draft:
        # the retirement receipt settles it at the next status.
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Старый черновик' 'itl_project_customer' 'kept-draft'
        $script:BodyLoss=$false
        $receipt=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $b (Get-ProjectDataset $b).datasetId 'kept-draft')
        Write-Utf8TextAtomic $receipt (ConvertTo-Json -Compress -InputObject @{schemaVersion=1;noteId='kept-draft';datasetId=(Get-ProjectDataset $b).datasetId;dataId=[guid]::NewGuid().ToString();state='retired'})
        # That retirement also rewrote the draft file after its receipt.
        $draft=Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'pending') $b.identity.workspaceId) ((Get-ItlCatalogHash 'kept-draft')+'.json')
        [IO.File]::SetLastWriteTimeUtc($draft,[DateTime]::UtcNow.AddMinutes(1))
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        (Read-ItlMemoryJson (Join-Path $sourceRoot ((Get-ItlCatalogHash 'kept-draft')+'.retired.json'))).state | Should -Be retired
    }
    It 'does not create a duplicate private dataset after an uncertain creation' {
        $private=@(Get-ItlMemoryPrivateScopes $b)[0]
        $b.provider.datasets=@($b.provider.datasets|Where-Object scopeKind -NE taskCycle)
        $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot) {param($old) return $b}
        Mock Invoke-ItlMemoryHttp {throw 'MEMORY_TRANSPORT_UNCONFIRMED'} -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'POST'}
        {Resolve-ItlMemoryPrivateDataset $b $private.label ([DateTime]::UtcNow.AddSeconds(60))} | Should -Throw '*UNCONFIRMED*'
        Mock Invoke-ItlMemoryHttp {@{status=200;body=@(@{name=$private.label;id=[guid]::NewGuid().ToString();ownerId='foreign-owner'})}} -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'GET'}
        {Resolve-ItlMemoryPrivateDataset $b $private.label ([DateTime]::UtcNow.AddSeconds(60))} | Should -Throw '*MEMORY_DATASET_UNCONFIRMED*'
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'POST'}
    }
    It 'preserves permanent pending through reset but hides old task pending' {
        $private=@(Get-ItlMemoryPrivateScopes $b)[0]
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Task source' $private.label 'old-task'
        $null=Invoke-ItlMemoryRemember $b 'Workspace source' @((Get-ItlMemoryPrivateScopes $b)|Where-Object scopeKind -EQ workspace)[0].label 'workspace'
        Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved=''}}|ConvertTo-Json)
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        @($local.pending).Count | Should -Be 1
        $local.pending[0].fact | Should -Be 'Workspace source'
    }
    It 'binds policy to the actual approved installed clause and rejects legacy r47' {
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        (Get-ItlMemoryPolicyProof $policy $b.projectRoot).capability | Should -Be scoped-cognee-memory-v1
        Write-Utf8TextAtomic $policy 'Legacy rules without qualified route'
        {Get-ItlMemoryPolicyProof $policy $b.projectRoot} | Should -Throw '*MEMORY_POLICY_UNQUALIFIED*'
    }
    It 'uses a private credential locator and rejects ambiguous dataset identity' {
        $contract=Read-ItlMemoryJson (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
        $b.provider.profile=$contract.profile;$b.provider.qualificationResultSha256=$contract.qualificationResultSha256
        $b.provider.principalId=$b.identity.developerId;$b.provider.url='https://memory.invalid/'
        $b.provider.credentialFile=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json'
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Not -Throw
        $qwen=Get-ItlCatalogField $contract 'additionalQualifiedProfiles' @()
        @($qwen).Count | Should -Be 1
        $qwen[0].embeddingModel | Should -Be 'qwen/qwen3-embedding-8b'
        $qwen[0].embeddingDimensions | Should -Be 4096
        $nativeProofPath=Join-Path $RepoRoot $qwen[0].qualificationResultPath
        (Get-FileHash -LiteralPath $nativeProofPath -Algorithm SHA256).Hash.ToLowerInvariant() | Should -BeExactly $qwen[0].qualificationResultSha256
        $nativeProof=Read-ItlMemoryJson $nativeProofPath
        $nativeProof.nativeCompletedOriginals | Should -Be 50
        $nativeProof.embeddingDimensions | Should -Be 4096
        $nativeProof.releaseAdmission | Should -BeFalse
        $b.provider.profile=$qwen[0].profile;$b.provider.qualificationResultSha256=$qwen[0].qualificationResultSha256
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Not -Throw
        $b.provider.profile=$contract.profile
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Throw '*MEMORY_PROFILE_UNQUALIFIED*'
        $b.provider.profile=$qwen[0].profile;$b.provider.qualificationResultSha256=$contract.qualificationResultSha256
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Throw '*MEMORY_PROFILE_UNQUALIFIED*'
        $b.provider.profile='unqualified-provider';$b.provider.qualificationResultSha256=$qwen[0].qualificationResultSha256
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Throw '*MEMORY_PROFILE_UNQUALIFIED*'
        $b.provider.profile=$contract.profile;$b.provider.qualificationResultSha256=$contract.qualificationResultSha256
        $b.provider.toolPolicy='INVALID'
        {Assert-ItlMemoryPrincipal $b ([DateTime]::UtcNow.AddSeconds(2))} | Should -Throw '*MEMORY_TOOL_POLICY_INVALID*'
        $b.provider.toolPolicy='OFF'
        {Assert-ItlMemoryPrincipal $b ([DateTime]::UtcNow.AddSeconds(2))} | Should -Throw '*MEMORY_TOOL_OFF*'
        $script:Calls.Count | Should -Be 0
        $b.provider.toolPolicy='auto'
        $b.provider.datasets[0].admitted=$false
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Not -Throw
        @(Get-ItlMemoryScopes $b read).Count | Should -Be 6
        $b.provider.datasets+=@($b.provider.datasets[0])
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Throw '*MEMORY_MAPPING_AMBIGUOUS*'
        $b.provider.credentialFile=Join-Path $b.projectRoot 'secret.json'
        {Assert-ItlMemoryProvider $b.provider $b.projectRoot} | Should -Throw '*MEMORY_CREDENTIAL_PRIVATE*'
    }
    It 'counts named encodings against frozen official tokenizer vectors without Python at runtime' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        $vectors=Read-ItlMemoryJson (Join-Path $RepoRoot 'tests/fixtures/scoped-memory/token-vectors.json')
        foreach($v in $vectors.vectors){
            $m=Measure-ItlMemoryTokens $v.text
            $m.cl100k_base | Should -Be $v.cl100k_base -Because $v.text
            $m.o200k_base | Should -Be $v.o200k_base -Because $v.text
        }
        (Measure-ItlMemoryTokens ([char]0xD83D+[string][char]0xDE00)).measurement | Should -Be unknown-non-BMP
    }
    It 'uses the registry resolver for canonical home and excludes ERP-dependent facts in PROF' {
        $rule=@{availableIn=@('prof');memoryHomeProductId='corp'}
        $b.memoryProjection.knowledgeAreas=@{planning=$rule}
        $note=@{status='verified';scope=@{kind='product';id='corp'};applicability=@{knowledgeArea='planning'}}
        Test-ItlMemoryNoteApplicable $b $note | Should -BeTrue
        $note.applicability.requiresProducts=@('erp')
        Test-ItlMemoryNoteApplicable $b $note | Should -BeFalse
        $note.applicability.Remove('requiresProducts');$rule.Remove('memoryHomeProductId')
        Test-ItlMemoryNoteApplicable $b $note | Should -BeFalse
        $note.scope.kind='project';$note.scope.id='customer';$note.applicability.requiresProducts=@('erp')
        Test-ItlMemoryNoteApplicable $b $note | Should -BeFalse
        $note.applicability.Remove('requiresProducts');$note.scope.kind='taskCycle';$note.origin=@{projectId='another-project'}
        Test-ItlMemoryNoteApplicable $b $note | Should -BeFalse
        $note.origin.projectId=$b.context.projectId;$note.scope.id='prior-cycle'
        Test-ItlMemoryNoteApplicable $b $note | Should -BeFalse
        $note.scope.id=$b.cycleId
        Test-ItlMemoryNoteApplicable $b $note | Should -BeTrue
    }
    It 'contributes a qualified stdio endpoint to the existing plan and disables without deleting data' {
        foreach($leaf in @('client-adapters','client-opencode','jsonc')){. (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$leaf.ps1")}
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $script:Agent1cScriptRoot=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts'
        $script:Config=[pscustomobject]@{};$script:ItlMcpRegistryOperation=@{error=$null}
        $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot) {param($old) return $b}
        $requests=Write-Vibecoding1cMcpClientConfig -Client cursor -ReturnRequests -EndpointSet @{allEndpoints=@()}
        $memory=@($requests|Where-Object owner -EQ scoped-memory)
        $memory.Count | Should -Be 1
        $memory[0].endpoints[0].transport | Should -Be stdio
        $memory[0].endpoints[0].args | Should -Contain (Get-ItlMemoryPath binding $b.projectRoot)
        Mock Write-Vibecoding1cMcpClientConfig {}
        (Invoke-ItlMemorySetup disable -Client cursor).datasetsPreserved | Should -BeTrue
        (Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)).mode | Should -Be disabled
        Get-ItlMemoryClientEndpoint cursor | Should -BeNullOrEmpty
        (Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)).provider.datasets.Count | Should -Be 7
    }
    It 'contributes the endpoint to a client installed after memory setup without a new binding' {
        foreach($leaf in @('client-adapters','client-opencode','jsonc')){. (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$leaf.ps1")}
        # Setup ran in Cursor; Claude Code was installed in the same copy later.
        $policy=Install-MemoryPolicyFixture $b.projectRoot -Clients @('cursor','claude-code')
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot cursor)}
        $script:Agent1cScriptRoot=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts'
        $script:Config=[pscustomobject]@{};$script:ItlMcpRegistryOperation=@{error=$null}
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Update-ItlMemoryJson $path {param($old) return $b}
        # A plan shows the endpoint without recording the client.
        (Get-ItlMemoryClientEndpoint claude-code -NoEnroll).args | Should -Contain 'claude-code'
        @((Read-ItlMemoryJson $path).policyProofs.Keys) | Should -Be @('cursor')
        # The owner rewrite records the proof in place and contributes the endpoint.
        $requests=Write-Vibecoding1cMcpClientConfig -Client claude-code -ReturnRequests -EndpointSet @{allEndpoints=@()}
        $memory=@($requests|Where-Object owner -EQ scoped-memory)
        $memory.Count | Should -Be 1
        $memory[0].endpoints[0].args | Should -Contain 'claude-code'
        $after=Read-ItlMemoryJson $path
        $after.bindingId | Should -BeExactly 'b1'
        @($after.policyProofs.Keys|Sort-Object) | Should -Be @('claude-code','cursor')
        $after.policyProofs['claude-code'].path | Should -BeExactly (Join-Path $b.projectRoot '.claude/rules-1c/project-memory.md')
        # A client without the installed owner rule gets nothing.
        Get-ItlMemoryClientEndpoint kilocode | Should -BeNullOrEmpty
        (Read-ItlMemoryJson $path).policyProofs.Contains('kilocode') | Should -BeFalse
        # Explicit disable stays authoritative for every client.
        Mock Write-Vibecoding1cMcpClientConfig {}
        $null=Invoke-ItlMemorySetup disable -Client cursor
        Get-ItlMemoryClientEndpoint claude-code | Should -BeNullOrEmpty
        Get-ItlMemoryClientEndpoint codex | Should -BeNullOrEmpty
    }
    It 'blocks old package copy and accepts the same compatibility request after owned disable' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.product-project-context.ps1')
        Mock Get-ItlProductProjectBinding {$null}
        Mock Write-Vibecoding1cMcpClientConfig {}
        {Assert-ItlProductProjectPackageCompatibility -SourceRoot $b.projectRoot} | Should -Throw '*MEMORY_PACKAGE_INCOMPATIBLE*'
        $null=Invoke-ItlMemorySetup disable -Client cursor
        {Assert-ItlProductProjectPackageCompatibility -SourceRoot $b.projectRoot} | Should -Not -Throw
    }
    It 'initializes an existing branch once through its state owner and preserves IDs across disable-enable' {
        . Import-ItlProductProject
        $contract=Read-ItlMemoryJson (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
        $b.provider.profile=$contract.profile;$b.provider.qualificationResultSha256=$contract.qualificationResultSha256
        $b.provider.principalId=$b.identity.developerId;$b.provider.url='https://memory.invalid/'
        $b.provider.credentialFile=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json'
        $settings=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'provider.json'
        $rootMemory=Join-Path $b.projectRoot 'memory.md'
        Write-Utf8TextAtomic $rootMemory '# Existing strict project rules: preserve exact bytes.'
        $originalHash=(Get-FileHash -LiteralPath $rootMemory -Algorithm SHA256).Hash
        Write-Utf8TextAtomic $settings ($b.provider|ConvertTo-Json -Depth 30)
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $script:DevBranchName='fixture'
        $script:InitialState=[pscustomobject]@{statePath=$b.cycleStatePath;worktreePath=$b.projectRoot}
        # The public memory entrypoint has no pre-seeded registry operation.
        # Reuse its validated applied SHA through the registry owner, not HEAD
        # or a second refresh when constructing the memory projection.
        Remove-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue
        $b.context['registryMetadata']=@{schemaVersion=1}
        $b.registryContextHash=Get-ItlCatalogHash $b.context
        $script:MemoryAppliedSnapshot=@{catalogRevision=$b.context.catalogRevision;relations=@{relations=@();knowledgeAreas=@{}}}
        Mock Get-ItlProductProjectOperationContext {$b.context}
        Mock Read-ItlProductProjectRecord {@{configurationState='configured';catalogRevision=$b.context.catalogRevision;context=$b.context;contextHash=$b.registryContextHash}}
        Mock Get-Vibecoding1cMcpRegistryRoot {$TestDrive}
        Mock Read-ItlProductCatalogSnapshot {
            param($RepositoryRoot,$Commit)
            $Commit | Should -BeExactly $b.context.catalogRevision
            return $script:MemoryAppliedSnapshot
        }
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw 'Memory enable must not refresh the registry'}
        Mock Read-DevBranchState {$script:InitialState}
        Mock Assert-CurrentProjectRootMatchesDevBranchState {}
        Mock Update-DevBranchState {param($State,$Updates)
            $script:InitialState|Add-Member -MemberType NoteProperty -Name memoryCycle -Value $Updates.memoryCycle -Force
            Write-Utf8TextAtomic $State.statePath (@{memoryCycle=$Updates.memoryCycle}|ConvertTo-Json)
        }
        Mock Write-Vibecoding1cMcpClientConfig {}
        Write-Utf8TextAtomic (Join-Path (Get-ItlMemoryHome) 'provider.json') ($b.provider|ConvertTo-Json -Depth 30)
        Remove-Item -LiteralPath (Get-ItlMemoryPath binding $b.projectRoot)
        $first=Invoke-ItlMemorySetup auto -Client cursor
        $first.mode | Should -BeExactly configured -Because ($first|ConvertTo-Json -Compress)
        (Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)).settingsHash | Should -BeExactly (Get-ItlCatalogHash (Read-ItlMemoryJson (Join-Path (Get-ItlMemoryHome) 'provider.json')))
        $repeat=Invoke-ItlMemorySetup auto -Client cursor -SettingsPath $settings -PolicyPath $policy
        $repeat.mode | Should -BeExactly configured

        # Repeating enable with changed connection settings updates the same
        # binding in place: a running server follows it without a reload.
        $firstBinding=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)
        $firstBinding.identity.localProjectId | Should -BeExactly $firstBinding.identity.workspaceId
        $changedSettings=Read-ItlMemoryJson $settings;$changedSettings.toolPolicy='required'
        Write-Utf8TextAtomic $settings ($changedSettings|ConvertTo-Json -Depth 30)
        $null=Invoke-ItlMemorySetup enable -Client cursor -SettingsPath $settings -PolicyPath $policy
        $updatedBinding=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)
        $updatedBinding.settingsHash | Should -Not -Be $firstBinding.settingsHash
        $updatedBinding.bindingId | Should -BeExactly $firstBinding.bindingId

        $first.mode | Should -Be configured
        $null=Invoke-ItlMemorySetup disable -Client cursor
        (Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)).bindingId | Should -Not -Be $firstBinding.bindingId
        (Invoke-ItlMemorySetup auto -Client cursor -SettingsPath $settings -PolicyPath $policy).mode | Should -BeExactly disabled
        $second=Invoke-ItlMemorySetup enable -Client cursor -SettingsPath $settings -PolicyPath $policy
        $second.cycleId | Should -Be $first.cycleId
        $second.workspaceId | Should -Be $first.workspaceId
        (Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)).bindingId | Should -Not -Be $firstBinding.bindingId
        (Get-FileHash -LiteralPath $rootMemory -Algorithm SHA256).Hash | Should -Be $originalHash
        Should -Invoke Update-DevBranchState -Times 1 -Exactly
        # One pinned snapshot per enable: the first, the in-place repeat, the re-enable.
        Should -Invoke Read-ItlProductCatalogSnapshot -Times 3 -Exactly
        Should -Invoke Update-Vibecoding1cMcpRegistryCheckout -Times 0 -Exactly
        @($script:Calls|Where-Object {$_.method -ne 'GET' -or $_.path -ne '/api/v1/users/me'}).Count | Should -Be 0
    }
    It 'serializes two local sessions without losing records or misreading an active writer' {
        $path=Get-ItlMemoryPath continuation $b.identity.workspaceId
        $null=Update-ItlMemoryJson $path {param($old) return @{count=0}}
        $jobs=@()
        try {
            foreach($i in 1..2){
                $jobs+=Start-Job -ScriptBlock {
                    param($Repo,$Record)
                    $ErrorActionPreference='Stop'
                    foreach($leaf in @('core','product-catalog','memory')){. (Join-Path $Repo ".agents/skills/1c-workflow/scripts/lib/agent-1c.$leaf.ps1")}
                    foreach($n in 1..20){$null=Update-ItlMemoryJson $Record {param($old) $old.count++;return $old}}
                } -ArgumentList $RepoRoot,$path
            }
            $done=$jobs|Wait-Job -Timeout 20
            @($done).Count | Should -Be 2
            foreach($job in $jobs){$null=Receive-Job $job -ErrorAction Stop;$job.State | Should -Be Completed}
            (Read-ItlMemoryJson $path).count | Should -Be 40
        }finally{$jobs|Stop-Job;$jobs|Remove-Job -Force}
    }
    It 'uses bounded UTF-8 REST transport on PS5 against an isolated wire fixture, not Cognee' {
        $ready=Join-Path $TestDrive 'wire-ready.txt'
        $job=Start-Job -ScriptBlock {
            param($Ready)
            $ErrorActionPreference='Stop'
            $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
            try {
                $listener.Start();[IO.File]::WriteAllText($Ready,[string]$listener.LocalEndpoint.Port)
                foreach($n in 1..5){
                    if($n -eq 4){continue} # consumed together with request 3
                    $peer=$listener.AcceptTcpClient();$peer.ReceiveTimeout=10000
                    try {
                        $stream=$peer.GetStream();$header=''
                        while(-not $header.EndsWith("`r`n`r`n")){$v=$stream.ReadByte();if($v -lt 0 -or $header.Length -gt 16000){throw 'fixture header'};$header+=[char]$v}
                        $length=[int]([regex]::Match($header,'(?i)Content-Length: (\d+)')).Groups[1].Value
                        if($header -match '(?i)Expect: 100-continue'){$ack=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n");$stream.Write($ack,0,$ack.Length)}
                        $body=[byte[]]::new($length);$offset=0
                        while($offset -lt $length){$read=$stream.Read($body,$offset,$length-$offset);if(-not $read){throw 'fixture EOF'};$offset+=$read}
                        if($n -le 2){
                            $json=@{echo=[Text.Encoding]::UTF8.GetString($body);bearerPresent=($header -match '(?i)Authorization: Bearer harmless-fixture-token');authorizationPresent=($header -match '(?im)^Authorization:');apiKeyPresent=($header -match '(?im)^X-Api-Key: harmless-fixture-api-key\r?$')}|ConvertTo-Json -Compress
                            $bytes=[Text.Encoding]::UTF8.GetBytes($json)
                            $prefix=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
                            $stream.Write($prefix,0,$prefix.Length);$stream.Write($bytes,0,$bytes.Length)
                        }elseif($n -eq 3){
                            # Neither deferred GET can finish until the second is in flight.
                            $secondPeer=$listener.AcceptTcpClient();$secondPeer.ReceiveTimeout=10000
                            try{
                                $secondStream=$secondPeer.GetStream();$secondHeader=''
                                while(-not $secondHeader.EndsWith("`r`n`r`n")){$v=$secondStream.ReadByte();if($v -lt 0){throw 'second fixture EOF'};$secondHeader+=[char]$v}
                                foreach($pair in @(@{stream=$secondStream;sequence=4},@{stream=$stream;sequence=3})){
                                    $bytes=[Text.Encoding]::UTF8.GetBytes((@{sequence=$pair.sequence}|ConvertTo-Json -Compress))
                                    $prefix=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
                                    $pair.stream.Write($prefix,0,$prefix.Length);$pair.stream.Write($bytes,0,$bytes.Length)
                                }
                            }finally{$secondPeer.Dispose()}
                        }else{while($stream.ReadByte() -ge 0){};return 'bounded-peer-closed'}
                    }finally{$peer.Dispose()}
                }
            }finally{$listener.Stop()}
        } -ArgumentList $ready
        try {
            $until=[DateTime]::UtcNow.AddSeconds(10)
            while(-not (Test-Path -LiteralPath $ready) -and [DateTime]::UtcNow -lt $until){Start-Sleep -Milliseconds 25}
            Test-Path -LiteralPath $ready | Should -BeTrue
            $provider=@{url=('http://127.0.0.1:'+([IO.File]::ReadAllText($ready))+'/');credentialFile=(Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json')}
            Write-Utf8TextAtomic $provider.credentialFile '{"accessToken":"harmless-fixture-token"}'
            $result=& $NativeMemoryHttp $provider POST '/api/v1/remember' @{text='Точный UTF-8 путь с пробелом'} ([DateTime]::UtcNow.AddSeconds(5))
            $result.status | Should -Be 200
            ($result.body.echo|ConvertFrom-Json).text | Should -Be 'Точный UTF-8 путь с пробелом'
            $result.body.bearerPresent | Should -BeTrue
            $result.body.apiKeyPresent | Should -BeFalse
            Write-Utf8TextAtomic $provider.credentialFile '{"apiKey":"harmless-fixture-api-key","accessToken":"harmless-fixture-token"}'
            $keyResult=& $NativeMemoryHttp $provider POST '/api/v1/remember' @{text='Тот же путь с ключом API'} ([DateTime]::UtcNow.AddSeconds(5))
            $keyResult.status | Should -Be 200
            ($keyResult.body.echo|ConvertFrom-Json).text | Should -Be 'Тот же путь с ключом API'
            $keyResult.body.apiKeyPresent | Should -BeTrue
            $keyResult.body.authorizationPresent | Should -BeFalse
            $firstPending=& $NativeMemoryHttp $provider GET '/api/v1/raw/one' -DeadlineUtc ([DateTime]::UtcNow.AddSeconds(5)) -Raw -Defer
            $secondPending=& $NativeMemoryHttp $provider GET '/api/v1/raw/two' -DeadlineUtc ([DateTime]::UtcNow.AddSeconds(5)) -Raw -Defer
            try{
                $firstCurrent=Complete-ItlMemoryHttp $firstPending
                $secondCurrent=Complete-ItlMemoryHttp $secondPending
                ($firstCurrent.body|ConvertFrom-Json).sequence | Should -Be 3
                ($secondCurrent.body|ConvertFrom-Json).sequence | Should -Be 4
            }finally{Close-ItlMemoryHttp $firstPending;Close-ItlMemoryHttp $secondPending}
            {& $NativeMemoryHttp $provider POST '/api/v1/recall' @{query='test'} ([DateTime]::UtcNow.AddMilliseconds(250))} | Should -Throw '*MEMORY_TRANSPORT_UNCONFIRMED*'
            $null=$job|Wait-Job -Timeout 10
            $job.State | Should -Be Completed
            (Receive-Job $job -ErrorAction Stop) | Should -Be bounded-peer-closed
        }finally{$job|Stop-Job;$job|Remove-Job -Force}
    }
    It 'serves UTF-8 local status and compact tools in a real PS5 stdio process' {
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot) {param($old) return $b}
        {Invoke-ItlMemoryRemember $b 'Путь с пробелом и кириллицей' '' 'unicode'} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        $inputLines=@(
            @{jsonrpc='2.0';id=1;method='initialize'},
            @{jsonrpc='2.0';id=2;method='tools/list'},
            @{jsonrpc='2.0';id=3;method='tools/call';params=@{name='memory_status';arguments=@{local_only=$true;note_id='unicode'}}}
        )|ForEach-Object {ConvertTo-Json -InputObject $_ -Depth 8 -Compress}
        $wrapper=Join-Path $b.projectRoot 'Проверка stdio.ps1'
        $frontend=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/cognee-memory-mcp.ps1'
        $body=@'
param($InputJson,$Frontend,$Binding,$InheritedPSModulePath)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
. (Join-Path (Split-Path $Frontend) 'lib/agent-1c.core.ps1')
. (Join-Path (Split-Path $Frontend) 'lib/agent-1c.vanessa.ps1')
$psi=[Diagnostics.ProcessStartInfo]::new()
$psi.FileName='powershell.exe';$psi.Arguments=Join-NativeCommandLineArguments @('-NoProfile','-NonInteractive','-File',$Frontend,'-BindingPath',$Binding,'-Client','cursor')
$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
$psi.EnvironmentVariables['PSModulePath']=$InheritedPSModulePath
$psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
$psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false);$psi.StandardErrorEncoding=[Text.UTF8Encoding]::new($false)
$p=[Diagnostics.Process]::new();$p.StartInfo=$psi
try {
    [void]$p.Start();$err=$p.StandardError.ReadToEndAsync();$clock=[Diagnostics.Stopwatch]::StartNew()
    $bytes=[Convert]::FromBase64String($InputJson)
    # Keep stdio open between requests, as the native client does. Retain the
    # same three messages, Unicode path and ten-second child budget.
    $lines=([Text.UTF8Encoding]::new($false,$true)).GetString($bytes).TrimEnd("`r","`n") -split "`r?`n"
    $answers=[Collections.Generic.List[string]]::new()
    foreach($line in $lines){
        $wire=[Text.Encoding]::UTF8.GetBytes($line+"`n")
        $p.StandardInput.BaseStream.Write($wire,0,$wire.Length);$p.StandardInput.BaseStream.Flush()
        $read=$p.StandardOutput.ReadLineAsync()
        $remaining=[Math]::Max(1,10000-[int]$clock.ElapsedMilliseconds)
        if(-not $read.Wait($remaining)){throw 'fixture child timeout'}
        $answer=$read.GetAwaiter().GetResult();if($null -eq $answer){throw 'fixture child closed stdio'}
        $answers.Add($answer)
    }
    $p.StandardInput.Close()
    if(-not $p.WaitForExit([Math]::Max(1,10000-[int]$clock.ElapsedMilliseconds))){throw 'fixture child timeout'}
    [Console]::Write(($answers -join "`n")+"`n");[Console]::Error.Write($err.GetAwaiter().GetResult())
    exit $p.ExitCode
}finally{if(-not $p.HasExited){$null=Stop-NativeProcessForSafety -Process $p};$p.Dispose()}
'@
        [IO.File]::WriteAllText($wrapper,$body,[Text.UTF8Encoding]::new($true))
        $script:Agent1cCoreRoot=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib'
        $native=Invoke-ItlNativeProcessCapture -FilePath powershell.exe -Arguments @('-NoProfile','-NonInteractive','-File',$wrapper,'-InputJson',[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($inputLines -join "`n")+"`n")),'-Frontend',$frontend,'-Binding',(Get-ItlMemoryPath binding $b.projectRoot),'-InheritedPSModulePath',$env:PSModulePath) -WorkingDirectory $b.projectRoot -TimeoutSeconds 20
        $native.exitCode | Should -Be 0 -Because $native.stderr
        Write-Utf8TextAtomic (Join-Path $RepoRoot 'build/test-results/g4/stdio-windows.jsonl') $native.stdout
        $lines=@($native.stdout.Trim() -split "`r?`n"|ForEach-Object {$_|ConvertFrom-Json})
        $lines.Count | Should -Be 3
        $lines[1].result.tools.Count | Should -Be 4
        @($lines[1].result.tools|Where-Object name -EQ remember)[0].description | Should -Match 'status=verified.*with evidence.*candidate is only an unproven hypothesis and recall never returns it.*unsent pending draft'
        $retire=@($lines[1].result.tools|Where-Object name -EQ retire_note)[0]
        @($retire.inputSchema.required) | Should -Be @('note_id')
        $retire.description | Should -Match 'note_id alone discards an own unsent pending draft'
        ($lines[2].result.content[0].text|ConvertFrom-Json).pending[0].fact | Should -Be 'Путь с пробелом и кириллицей'
        $remember=@($lines[1].result.tools|Where-Object name -EQ remember)[0]
        @($remember.inputSchema.properties.status.enum) | Should -Be @('candidate','verified','standing')
        $remember.inputSchema.properties.title.maxLength | Should -Be 80
        $remember.description | Should -Match 'save only a reusable decision or confirmed lesson in the same turn'
        $remember.description | Should -Match 'source:"user",reference:"chat <date>",quote:"exact user words"'
        $remember.description | Should -Match 'note_id and data_id from the recall card'
        # A note is knowledge, not a work log; the project choice routes product areas.
        $remember.description | Should -Match 'One fact up to 600 characters.*Never save progress, runs, SHAs, line numbers'
        $remember.description | Should -Match 'Choose dataset_name by future audience and lifetime: project for recurring project knowledge'
        $remember.description | Should -Match 'task only for a permission or exception.*no specification or decision record yet'
        $recallTool=@($lines[1].result.tools|Where-Object name -EQ recall)[0]
        $recallTool.description | Should -Match 'Before designing or first editing a 1C topic.*already covered in this chat.*new areas/objects.*by tool/action before tests or stand setup.*by symptom before retrying'
        $remember.inputSchema.properties.title.description | Should -Not -BeNullOrEmpty
        $recallTool.description | Should -Match 'below the relevance threshold are omitted; no card is not proof of absence'
        $recallTool.description | Should -Not -Match 'next eligible turn'
        $recallTool.inputSchema.properties.project_id.type | Should -BeExactly string
        @($lines[1].result.tools|Where-Object name -EQ memory_status)[0].description | Should -Match 'once at session start and after a contextChanged notice'
        $retire.description | Should -Match 'outdated or contradicts a checked source'
        $statusTool=@($lines[1].result.tools|Where-Object name -EQ memory_status)[0]
        $statusTool.inputSchema.properties.applied_data_ids.maxItems | Should -Be 8
        $statusTool.description | Should -Match 'applied_data_ids'
        $recallTool.inputSchema.properties.query.type | Should -BeExactly string
        $lines[0].result.instructions | Should -Match 'Seven logical areas'
        $lines[0].result.instructions | Should -Match '\bmemory_status\b'
        $lines[0].result.instructions | Should -Match '\bremember\b'
        # R56 adds scope choice, readState and the retry continuation. The
        # always-loaded text grows 1,721 -> 2,205 bytes and tools/list grows
        # 2,955 -> 3,439 bytes. Keep examples and exact-read procedure on demand.
        $alwaysOn=(@($lines[1].result.tools|ForEach-Object {$_.description.Length})|Measure-Object -Sum).Sum+$lines[0].result.instructions.Length
        # improve-memory-content-quality (checkpoint 2026-11-14, at most +0.3 KB):
        # remember/recall say what not to save, the 600-character limit, project
        # routing and once-per-topic recall: 2,184 -> 2,454 bytes (+270).
        # Event-triggered recall (2026-11-20, PM5 probe: pitfalls found by topic 2
        # of 12, by symptom 12 of 12): the recall description grows 2,468 -> 2,582
        # bytes (+114, about 30 tokens per session).
        # Late connection and old Claude chat guidance add 230 characters to initialize only.
        # The descriptor explains the first-edit trigger and evidence for each status.
        # The schema adds one field hint distinguishing future reuse from agent behavior.
        $alwaysOn | Should -BeLessOrEqual 3100
        $schemaBytes=[Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $lines[1].result -Depth 20 -Compress))
        $remember.inputSchema.properties.status.description | Should -Not -BeNullOrEmpty
        $remember.inputSchema.properties.status.description | Should -Match '\b400\b'
        $remember.inputSchema.properties.dataset_name.description | Should -Match '\bproject\b'
        # PM5 week to 2026-11-27: 13 of 110 remember calls omitted dataset_name and 7
        # standing ones exceeded 400 characters, each costing a repeated call. Two
        # field hints add 105 bytes (about 30 tokens) to tools/list: 4,520 -> 4,625.
        $schemaBytes | Should -BeLessOrEqual 4650
    }

    # improve-scoped-memory-adoption
    It 'keeps memory working when lifecycle evidence outgrows a memory record' {
        $state=Read-ItlMemoryJson $b.cycleStatePath
        $state['eventLogAcknowledgements']=@(1..130|ForEach-Object {@{signature="s$_";reason=('ж'*1100)}})
        Write-Utf8TextAtomic $b.cycleStatePath ($state|ConvertTo-Json -Depth 20)
        (Get-Item -LiteralPath $b.cycleStatePath).Length | Should -BeGreaterThan 262144
        {Assert-ItlMemoryBindingCurrent $b} | Should -Not -Throw
        {Sync-ItlMemoryContext} | Should -Not -Throw
        $held=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)
        {Invoke-ItlMemoryStatus $held -LocalOnly} | Should -Not -Throw
        # A reset in the same large file still stops memory.
        $state['resetStatus']='resetting'
        Write-Utf8TextAtomic $b.cycleStatePath ($state|ConvertTo-Json -Depth 20)
        {Assert-ItlMemoryBindingCurrent $b} | Should -Throw '*MEMORY_STALE_CONTEXT*'
    }
    It 'tells a busy, an oversized and a damaged private record apart' {
        $path=Get-ItlMemoryPath continuation $b.identity.workspaceId
        $null=Update-ItlMemoryJson $path {param($old) return @{projectId=$b.context.projectId;cycleId=$b.cycleId;goal='цель задачи'}}
        # Another operation holds the record during the first attempt only.
        $script:Holder=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        Mock Start-Sleep {$script:Holder.Dispose()}
        try{(Invoke-ItlMemoryStatus $b -LocalOnly).continuation.goal | Should -Be 'цель задачи'}finally{$script:Holder.Dispose()}
        Should -Invoke Start-Sleep -Times 1 -Exactly
        # Held through every attempt: a transient code, not a damaged record.
        Mock Start-Sleep {}
        $script:Holder=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try{{Invoke-ItlMemoryStatus $b -LocalOnly} | Should -Throw '*MEMORY_RECORD_BUSY: kind=continuation*repeat the same operation*'}finally{$script:Holder.Dispose()}
        Should -Invoke Start-Sleep -Times 3 -Exactly
        (Invoke-ItlMemoryStatus $b -LocalOnly).continuation.goal | Should -Be 'цель задачи'
        [IO.File]::WriteAllText($path,'{ "goal": ')
        {Invoke-ItlMemoryStatus $b -LocalOnly} | Should -Throw '*MEMORY_RECORD_INVALID: kind=continuation*'
        [IO.File]::WriteAllText($path,('{"goal":"'+('x'*270000)+'"}'))
        {Invoke-ItlMemoryStatus $b -LocalOnly} | Should -Throw '*MEMORY_RECORD_TOO_LARGE: kind=continuation*'
        Remove-Item -LiteralPath $path
        [IO.File]::WriteAllText($b.cycleStatePath,'not json')
        {Assert-ItlMemoryBindingCurrent $b} | Should -Throw '*MEMORY_RECORD_INVALID: kind=branch-state*'
    }
    It 'keys the workspace scope by the local project and keeps the branch-copy identity' {
        $main=$b.projectRoot
        $one=New-MemoryFixture -MainRoot $main -KeepBackend -LazyShared
        $two=New-MemoryFixture -MainRoot $main -KeepBackend -LazyShared
        $otherMain=Get-ItlMemoryWorkspace (Join-Path $TestDrive ('Другая основная копия '+[guid]::NewGuid().ToString('N'))) 'ordinary-user'
        $one.identity.workspaceId | Should -Not -Be $two.identity.workspaceId
        $one.identity.localProjectId | Should -BeExactly $b.identity.workspaceId
        $two.identity.localProjectId | Should -BeExactly $b.identity.workspaceId
        $otherMain.localProjectId | Should -BeExactly $otherMain.workspaceId
        $otherMain.localProjectId | Should -Not -Be $b.identity.workspaceId
        # The main copy keeps its dataset name; its branch copies share it.
        $workspaceLabel='itl_workspace_'+$b.identity.workspaceId
        foreach($copy in @($b,$one,$two)){@(Get-ItlMemoryPrivateScopes $copy|Where-Object scopeKind -EQ workspace)[0].label | Should -BeExactly $workspaceLabel}
        # Branch state, the task scope and pending stay keyed by the copy.
        {Assert-ItlMemoryBindingCurrent $one} | Should -Not -Throw
        @(Get-ItlMemoryPrivateScopes $one|Where-Object scopeKind -EQ taskCycle)[0].workspaceId | Should -BeExactly $one.identity.workspaceId
        {Invoke-ItlMemoryRemember $one 'Черновик первой ветки' '' 'draft-one'} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        @((Invoke-ItlMemoryStatus $one -LocalOnly).pending).Count | Should -Be 1
        @((Invoke-ItlMemoryStatus $two -LocalOnly).pending).Count | Should -Be 0
        # The first workspace note creates the one dataset; the other copy adopts it.
        $evidence=@(@{source='user';reference='chat 2026-11-11'})
        $saved=Invoke-ItlMemoryRemember $one 'Стенд локального проекта общий для веток.' $workspaceLabel 'shared-stand' @{} $evidence verified
        $saved.state | Should -Be durable
        $status=Invoke-ItlMemoryStatus $two
        $status.serverCoverage | Should -Be bounded
        @($status.index|Where-Object level -EQ workspace)[0].notes | Should -Be @('Стенд локального проекта общий для веток.')
        $second=Invoke-ItlMemoryRemember $two 'Вторая ветка видит тот же стенд.' $workspaceLabel 'second-copy' @{} $evidence verified
        $second.state | Should -Be durable
        $second.datasetId | Should -BeExactly $saved.datasetId
        @($script:Calls|Where-Object {$_.method -eq 'POST' -and $_.path -eq '/api/v1/datasets'}).Count | Should -Be 1
        @($script:NativeDatasets|Where-Object {$_.name -ceq $workspaceLabel}).Count | Should -Be 1
    }
    It 'extends a binding of the previous workflow in place and rotates its ID once' {
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Invoke-ItlMemorySetup checkpoint -Checkpoint @{goal='Задача до обновления';nextStep='следующий шаг'}
        $null=Update-ItlMemoryJson $path {param($current)
            $current.identity.Remove('localProjectId');$current.identity.Remove('hostId')
            $current.provider.datasets=@($current.provider.datasets|Where-Object scopeKind -NE host)
            return $current
        }
        $legacy=Read-ItlMemoryJson $path
        # Until its owner extends it, workspace and host are unavailable and
        # every other scope keeps working.
        @(Get-ItlMemoryScopes $legacy read|ForEach-Object {$_.scopeKind}|Sort-Object) | Should -Be @('organization','product','project','taskCycle','workplace')
        @(Get-ItlMemoryPrivateScopes $legacy|ForEach-Object {$_.scopeKind}) | Should -Be @('taskCycle','workplace')
        {Assert-ItlMemoryBindingCurrent $legacy} | Should -Not -Throw
        Sync-ItlMemoryContext
        $extended=Read-ItlMemoryJson $path
        $extended.bindingId | Should -Not -Be $legacy.bindingId
        $extended.schemaVersion | Should -Be 1
        $extended.cycleId | Should -BeExactly $legacy.cycleId
        $extended.identity.workspaceId | Should -BeExactly $legacy.identity.workspaceId
        $extended.identity.localProjectId | Should -BeExactly $legacy.identity.workspaceId
        $extended.identity.hostId | Should -BeExactly (Get-ItlMemoryHostId)
        @(Get-ItlMemoryScopes $extended read|ForEach-Object {$_.scopeKind}) | Should -Contain workspace
        # The unchanged-context path does not rotate again.
        Sync-ItlMemoryContext
        (Read-ItlMemoryJson $path).bindingId | Should -BeExactly $extended.bindingId
        # The update keeps the continuation of the current task cycle.
        (Invoke-ItlMemoryStatus $extended -LocalOnly).continuation.goal | Should -Be 'Задача до обновления'
        & {
            # The reader of the previous workflow: the one refusal that makes a
            # still-running old server reload, and a rolled-back helper that
            # reads the extended record while ignoring the new fields.
            . (Join-Path $RepoRoot 'tests/fixtures/scoped-memory/previous-reader.ps1')
            {Assert-ItlMemoryBindingCurrent $legacy} | Should -Throw '*MEMORY_STALE_CONTEXT*'
            {Assert-ItlMemoryBindingCurrent $extended} | Should -Not -Throw
            @(Get-ItlMemoryScopes $extended read|ForEach-Object {$_.scopeKind}|Sort-Object) | Should -Be @('organization','product','project','taskCycle','workplace','workspace')
        }
        # A branch copy is extended with the ID of its main copy, also through
        # the owner rewrite of the client configuration that update-workflow runs.
        $branch=New-MemoryFixture -MainRoot $b.projectRoot -KeepBackend
        $branchPath=Get-ItlMemoryPath binding $branch.projectRoot
        $null=Update-ItlMemoryJson $branchPath {param($current) $current.identity.Remove('localProjectId');$current.identity.Remove('hostId');return $current}
        Get-ItlMemoryClientEndpoint cursor | Should -BeNullOrEmpty
        $extendedBranch=Read-ItlMemoryJson $branchPath
        $extendedBranch.bindingId | Should -Not -Be 'b1'
        $extendedBranch.identity.localProjectId | Should -BeExactly $b.identity.workspaceId
        $extendedBranch.identity.workspaceId | Should -BeExactly $branch.identity.workspaceId
    }
    It 'keeps the binding ID across owner updates and issues a new one for a new cycle, project or product' {
        $path=Get-ItlMemoryPath binding $b.projectRoot
        # Registry knowledge or revision of the same project and product.
        $changed=ConvertTo-ItlCatalogCanonicalValue $b.context;$changed.catalogRevision='next-published-sha'
        Sync-ItlMemoryContext -Context $changed
        $current=Read-ItlMemoryJson $path
        $current.bindingId | Should -BeExactly 'b1'
        $current.context.catalogRevision | Should -BeExactly 'next-published-sha'
        $current.registryContextHash | Should -BeExactly (Get-ItlCatalogHash $changed)
        # Branch reset: a new task cycle.
        Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved='';workspaceId=$b.identity.workspaceId};mainWorktreePath=''}|ConvertTo-Json)
        Sync-ItlMemoryContext -Context $changed
        $afterReset=Read-ItlMemoryJson $path
        $afterReset.bindingId | Should -Not -Be 'b1'
        $afterReset.cycleId | Should -BeExactly 'next-cycle'
        $project=ConvertTo-ItlCatalogCanonicalValue $changed;$project.projectId='other-customer'
        Sync-ItlMemoryContext -Context $project
        $afterProject=Read-ItlMemoryJson $path
        $afterProject.bindingId | Should -Not -Be $afterReset.bindingId
        $product=ConvertTo-ItlCatalogCanonicalValue $project;$product.productId='corp'
        Sync-ItlMemoryContext -Context $product
        $afterProduct=Read-ItlMemoryJson $path
        $afterProduct.bindingId | Should -Not -Be $afterProject.bindingId
        Sync-ItlMemoryContext -Context $product
        (Read-ItlMemoryJson $path).bindingId | Should -BeExactly $afterProduct.bindingId
    }
    It 'follows an updated binding of the same copy and refuses another copy, disabled memory and a reset' {
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $held=Read-ItlMemoryJson $path
        $rewrite={param([scriptblock]$Change) $null=Update-ItlMemoryJson $path {param($current) & $Change $current;return $current};Read-ItlMemoryJson $path}
        # Policy acknowledgement or settings changed in place: no notice, and
        # recall runs on the fresh record without a client reload.
        $live=Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['settingsHash']='changed-settings'})
        $live.contextChanged | Should -BeNullOrEmpty
        $live.holdWrites | Should -BeFalse
        $live.binding.settingsHash | Should -BeExactly 'changed-settings'
        (Invoke-ItlMemoryRecall $live.binding 'запрос после обновления').coverage | Should -BeExactly bounded
        # A re-enabled or extended binding of the same cycle is followed silently for writes.
        $next=Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['bindingId']='b2'})
        $next.contextChanged.reason | Should -BeExactly binding
        $next.holdWrites | Should -BeFalse
        $held=$next.binding
        # A reset in progress is still refused.
        Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current=$b.cycleId;reserved='next-cycle';workspaceId=$b.identity.workspaceId};resetStatus='resetting'}|ConvertTo-Json)
        {Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['bindingId']='b3'})} | Should -Throw '*MEMORY_STALE_CONTEXT*reset is in progress*'
        Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved='';workspaceId=$b.identity.workspaceId}}|ConvertTo-Json)
        $reset=Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['cycleId']='next-cycle'})
        $reset.contextChanged.reason | Should -BeExactly cycle
        $reset.contextChanged.previousCycleId | Should -BeExactly $b.cycleId
        $reset.contextChanged.cycleId | Should -BeExactly 'next-cycle'
        $reset.holdWrites | Should -BeTrue
        $held=$reset.binding
        $moved=Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['bindingId']='b4';$c.context['projectId']='other-customer'})
        $moved.contextChanged.reason | Should -BeExactly project
        $moved.holdWrites | Should -BeTrue
        $held=$moved.binding
        $product=Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['bindingId']='b5';$c.context['productId']='corp'})
        $product.contextChanged.reason | Should -BeExactly product
        $product.holdWrites | Should -BeFalse
        $held=$product.binding
        {Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['bindingId']='b6';$c.identity['workspaceId']='another-copy'})} | Should -Throw '*MEMORY_STALE_CONTEXT*another working copy*'
        {Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c.identity['workspaceId']=$b.identity.workspaceId;$c['mode']='disabled'})} | Should -Throw '*MEMORY_DISABLED*'
        {Resolve-ItlMemoryLiveBinding $held (& $rewrite {param($c) $c['mode']='enabled';$c['schemaVersion']=2})} | Should -Throw '*MEMORY_BINDING_UNSUPPORTED*reload the client*'
        {Resolve-ItlMemoryLiveBinding $held $null} | Should -Throw '*MEMORY_STALE_CONTEXT*'
    }
    It 'reports a context change and holds the first write until memory_status in a real stdio process' {
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Update-ItlMemoryJson $path {param($old) return $b}
        $server=Start-MemoryServer $path
        try{
            $opened=Invoke-MemoryServerCall $server memory_status @{local_only=$true}
            $opened.bindingState | Should -BeExactly current -Because (ConvertTo-Json -InputObject $opened -Depth 6 -Compress)
            # The owner updates the record in place: the open session follows it.
            $null=Update-ItlMemoryJson $path {param($current) $current['settingsHash']='changed-settings';return $current}
            $same=Invoke-MemoryServerCall $server memory_status @{local_only=$true}
            $same.bindingState | Should -BeExactly current
            $same.PSObject.Properties['contextChanged'] | Should -BeNullOrEmpty
            # While the branch is being reset nothing is accepted.
            Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current=$b.cycleId;reserved='next-cycle';workspaceId=$b.identity.workspaceId};resetStatus='resetting';mainWorktreePath=''}|ConvertTo-Json)
            (Invoke-MemoryServerCall $server remember @{data='Факт во время сброса';note_id='during-reset'}).message | Should -BeExactly 'MEMORY_STALE_CONTEXT'
            # The reset completes and the owner binds the new task cycle.
            Write-Utf8TextAtomic $b.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved='';workspaceId=$b.identity.workspaceId};mainWorktreePath=''}|ConvertTo-Json)
            Sync-ItlMemoryContext
            (Read-ItlMemoryJson $path).bindingId | Should -Not -Be 'b1'
            $late=Invoke-MemoryServerCall $server remember @{data='Поздний факт старого чата';note_id='late'}
            $late.message | Should -BeExactly 'MEMORY_CONTEXT_CHANGED'
            $late.data.continuation | Should -Match 'memory_status.*note_id=late'
            $late.data.contextChanged.reason | Should -BeExactly cycle
            $late.data.contextChanged.previousCycleId | Should -BeExactly $b.cycleId
            $late.data.contextChanged.cycleId | Should -BeExactly 'next-cycle'
            (Invoke-MemoryServerCall $server retire_note @{note_id='late'}).message | Should -BeExactly 'MEMORY_CONTEXT_CHANGED'
            # memory_status reports the change once, keeps the source and lifts the hold.
            $status=Invoke-MemoryServerCall $server memory_status @{local_only=$true}
            $status.contextChanged.reason | Should -BeExactly cycle
            $status.currentCycleId | Should -BeExactly 'next-cycle'
            @($status.pending|Where-Object noteId -EQ 'late').Count | Should -Be 1
            $wire=Invoke-MemoryServerCall $server remember @{data='Поздний факт старого чата';note_id='late'} -AsEnvelope
            $wire.result.isError | Should -BeTrue
            $accepted=$wire.result.content[0].text | ConvertFrom-Json
            $accepted.message | Should -BeExactly 'MEMORY_DESTINATION_REQUIRED'
            $accepted.data.continuation | Should -Match 'note_id=late.*retire_note\(note_id\)'
            $accepted.data.PSObject.Properties['contextChanged'] | Should -BeNullOrEmpty
            (Invoke-MemoryServerCall $server retire_note @{note_id='late'}).state | Should -BeExactly 'discarded-unsent'
            # The copy is bound to another project: the first write is held again.
            $other=ConvertTo-ItlCatalogCanonicalValue (Read-ItlMemoryJson $path).context;$other.projectId='other-customer'
            Write-Utf8TextAtomic $b.appliedPath (@{context=$other;contextHash=(Get-ItlCatalogHash $other)}|ConvertTo-Json -Depth 20)
            Sync-ItlMemoryContext -Context $other
            # The destination kind is resolved at the server entry: the held
            # draft keeps this copy's exact organization label.
            $moved=Invoke-MemoryServerCall $server remember @{data='Факт прежнего проекта';note_id='moved';dataset_name='organization'}
            $moved.message | Should -BeExactly 'MEMORY_CONTEXT_CHANGED'
            $moved.data.contextChanged.reason | Should -BeExactly project
            (Invoke-MemoryServerCall $server memory_status @{local_only=$true}).contextChanged.reason | Should -BeExactly project
            @((Invoke-MemoryServerCall $server memory_status @{local_only=$true;note_id='moved'}).pending)[0].datasetName | Should -BeExactly 'itl_org_org'
            $null=Update-ItlMemoryJson $path {param($current) $current['mode']='disabled';$current['bindingId']='disabled-binding';return $current}
            (Invoke-MemoryServerCall $server memory_status @{local_only=$true}).message | Should -BeExactly 'MEMORY_DISABLED'
        }finally{$serverErrors=Stop-MemoryServer $server}
        # Every refusal above is an owner code: nothing unexpected was logged.
        $serverErrors | Should -BeNullOrEmpty
        # One journal session per server process; codes only, no fact text.
        $usagePath=Get-ItlMemoryPath usage $b.identity.workspaceId
        $journal=Read-ItlMemoryJson $usagePath
        @($journal.entries).Count | Should -Be 12
        @($journal.entries|ForEach-Object {$_.session}|Select-Object -Unique).Count | Should -Be 1
        @($journal.entries|Where-Object {$_.outcome -ceq 'MEMORY_CONTEXT_CHANGED'}).Count | Should -Be 3
        @($journal.entries|Where-Object {$_.tool -ceq 'retire_note' -and (Get-ItlCatalogField $_ 'retired')}).Count | Should -Be 1
        @($journal.entries|ForEach-Object {$_.cycleId}|Select-Object -Unique) | Should -Be @($b.cycleId,'next-cycle')
        [IO.File]::ReadAllText($usagePath,[Text.Encoding]::UTF8) | Should -Not -Match 'Поздний|Факт|старого чата'
    }
    It 'names an unknown argument and the accepted ones in visible tool content' {
        # PM5 2026-11: agents sent fact, content, text or note instead of data;
        # the bare code in JSON-RPC error data did not say which key was wrong.
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Update-ItlMemoryJson $path {param($old) return $b}
        $server=Start-MemoryServer $path
        try{
            $wire=Invoke-MemoryServerCall $server remember @{fact='Путь с пробелом';dataset_name='project'} -AsEnvelope
            $wire.result.isError | Should -BeTrue
            $refusal=$wire.result.content[0].text|ConvertFrom-Json
            $refusal.message | Should -BeExactly 'MEMORY_ARGUMENT_UNKNOWN'
            $refusal.data.continuation | Should -Match '\bfact\b'
            $refusal.data.continuation | Should -Match '\bdata\b'
            $refusal.data.continuation | Should -Match '\bdataset_name\b'
            $refusal.data.continuation | Should -Not -Match 'Путь'
            $status=Invoke-MemoryServerCall $server memory_status @{local_only=$true;scope='project'} -AsEnvelope
            ($status.result.content[0].text|ConvertFrom-Json).data.continuation | Should -Match '\bscope\b'
            @((Invoke-MemoryServerCall $server memory_status @{local_only=$true}).pending).Count | Should -Be 0
        }finally{$serverErrors=Stop-MemoryServer $server}
        $serverErrors | Should -BeNullOrEmpty
    }
    It 'returns an unconfirmed remember as pending over stdio and reconciles the original once' {
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $dataset=(Get-ScopeDataset $b project).datasetId
        $dataId=[guid]::NewGuid().ToString()
        $ready=Join-Path $TestDrive 'remember-port.txt'
        $job=Start-Job -ArgumentList $ready,$dataset,$dataId -ScriptBlock {
            param($Ready,$Dataset,$DataId)
            $ErrorActionPreference='Stop'
            $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
            $original=''
            try{
                $listener.Start()
                [IO.File]::WriteAllText($Ready,[string]$listener.LocalEndpoint.Port)
                $listings=0
                foreach($expected in @('GET /api/v1/users/me','POST /api/v1/remember',"GET /api/v1/datasets/$Dataset/data?limit=1000",
                    'GET /api/v1/users/me',"GET /api/v1/datasets/$Dataset/data?limit=1000",
                    "GET /api/v1/datasets/$Dataset/data/$DataId/raw",
                    "GET /api/v1/datasets/status?dataset=$Dataset&pipeline=add_pipeline&pipeline=cognify_pipeline",
                    'GET /api/v1/users/me','POST /api/v1/remember')){
                    $peer=$listener.AcceptTcpClient()
                    $peer.ReceiveTimeout=10000
                    try{
                        $stream=$peer.GetStream()
                        $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$false,1024,$true)
                        $request=$reader.ReadLine()
                        if($request -cne "$expected HTTP/1.1"){throw "Unexpected fixture request: $request"}
                        $length=0
                        while($header=$reader.ReadLine()){
                            if($header -match '^Content-Length: (\d+)$'){$length=[int]$Matches[1]}
                            if($header -match '^Expect: 100-continue$'){
                                $ack=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
                                $stream.Write($ack,0,$ack.Length)
                            }
                        }
                        $status='200 OK'
                        $json=switch -Wildcard ($expected){
                            'GET /api/v1/users/me' {'{"id":"ordinary-user","is_superuser":false}'}
                            'POST /api/v1/remember' {
                                # The fixture sends an ASCII note, so the byte count is also the char count.
                                $body=[char[]]::new($length)
                                if($reader.ReadBlock($body,0,$length) -ne $length){throw 'Incomplete POST body'}
                                if($original){$status='403 Forbidden'}
                                else{
                                    $original=[regex]::Match((-join $body),'(?s)\r\n\r\n(\{"format":"itl-memory-v1".*?)\r\n--itl_').Groups[1].Value
                                    if(-not $original){throw 'Missing original in multipart body'}
                                    $status='503 Service Unavailable'
                                }
                                '{}'
                            }
                            '*?limit=1000' {if($listings++){ConvertTo-Json -InputObject @(@{id=$DataId;name='memory'}) -Compress}else{'[]'}}
                            '*/raw' {$original}
                            'GET /api/v1/datasets/status*' {'{}'}
                        }
                        $bytes=[Text.Encoding]::UTF8.GetBytes($json)
                        $prefix=[Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
                        $stream.Write($prefix,0,$prefix.Length)
                        $stream.Write($bytes,0,$bytes.Length)
                        $expected
                    }finally{$peer.Dispose()}
                }
            }finally{$listener.Stop()}
        }
        try{
            $until=[DateTime]::UtcNow.AddSeconds(10)
            while(-not (Test-Path -LiteralPath $ready) -and [DateTime]::UtcNow -lt $until){Start-Sleep -Milliseconds 25}
            Test-Path -LiteralPath $ready | Should -BeTrue
            $b.provider.url='http://127.0.0.1:'+([IO.File]::ReadAllText($ready))+'/'
            $b.provider.credentialFile=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json'
            Write-Utf8TextAtomic $b.provider.credentialFile '{"apiKey":"fixture"}'
            $path=Get-ItlMemoryPath binding $b.projectRoot
            $null=Update-ItlMemoryJson $path {param($old) return $b}
            $server=Start-MemoryServer $path
            try{
                $wire=Invoke-MemoryServerCall $server remember @{data='Fixture fact';dataset_name='project';note_id='no-ack'} -AsEnvelope
                $wire.result.isError | Should -BeFalse
                $pending=$wire.result.content[0].text | ConvertFrom-Json
                $pending.state | Should -BeExactly unconfirmed
                $pending.pending | Should -BeTrue
                $pending.noteId | Should -BeExactly 'no-ack'
                $pending.continuation | Should -Match 'memory_status'

                $status=Invoke-MemoryServerCall $server memory_status @{dataset_name=$pending.datasetName;note_id=$pending.noteId}
                $status.state | Should -BeExactly durable
                $status.dataId | Should -BeExactly $dataId
                $status.note.fact | Should -BeExactly 'Fixture fact'
                (Invoke-MemoryServerCall $server memory_status @{local_only=$true}).pending.Count | Should -Be 0

                $wire=Invoke-MemoryServerCall $server remember @{data='Denied fact';dataset_name='project';note_id='denied-write'} -AsEnvelope
                $wire.result.isError | Should -BeTrue
                $denied=$wire.result.content[0].text | ConvertFrom-Json
                $denied.state | Should -BeExactly rejected
                $denied.httpStatus | Should -Be 403
            }finally{$serverErrors=Stop-MemoryServer $server}
            $serverErrors | Should -BeNullOrEmpty
            $job | Wait-Job -Timeout 10 | Should -Not -BeNullOrEmpty
            $calls=@(Receive-Job $job -ErrorAction Stop)
            @($calls[0..5] | Where-Object {$_ -ceq 'POST /api/v1/remember'}).Count | Should -Be 1
        }finally{$job | Stop-Job; $job | Remove-Job -Force}
    }

    It 'extends a previous-workflow binding when the new server starts' {
        # update-workflow may leave the client configuration untouched; the
        # first server of the new workflow then extends the binding itself.
        $policy=Install-MemoryPolicyFixture $b.projectRoot
        $b.policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $b.projectRoot)}
        $b.identity.Remove('localProjectId');$b.identity.Remove('hostId')
        $b.provider.datasets=@($b.provider.datasets|Where-Object scopeKind -NE host)
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Update-ItlMemoryJson $path {param($old) return $b}
        $server=Start-MemoryServer $path
        try{
            $status=Invoke-MemoryServerCall $server memory_status @{local_only=$true}
            $status.bindingState | Should -BeExactly current -Because (ConvertTo-Json -InputObject $status -Depth 6 -Compress)
            # The local-project workspace is readable but not offered for writing.
            @($status.destinations|ForEach-Object {$_.scopeKind}) | Should -Not -Contain workspace
            @($status.destinations|ForEach-Object {$_.scopeKind}) | Should -Contain host
        }finally{$serverErrors=Stop-MemoryServer $server}
        $serverErrors | Should -BeNullOrEmpty
        $extended=Read-ItlMemoryJson $path
        $extended.bindingId | Should -Not -Be 'b1'
        $extended.schemaVersion | Should -Be 1
        $extended.identity.localProjectId | Should -BeExactly $b.identity.workspaceId
        $extended.identity.hostId | Should -Match '^[0-9a-f]{64}$'
    }
    It 'keeps continuation per branch copy and task cycle' {
        $main=$b.projectRoot
        $one=New-MemoryFixture -MainRoot $main -KeepBackend
        $null=Invoke-ItlMemorySetup checkpoint -Checkpoint @{goal='Задача первой ветки';nextStep='шаг 1'}
        $two=New-MemoryFixture -MainRoot $main -KeepBackend
        $null=Invoke-ItlMemorySetup checkpoint -Checkpoint @{goal='Задача второй ветки';nextStep='шаг 2'}
        (Invoke-ItlMemoryStatus $one -LocalOnly).continuation.goal | Should -Be 'Задача первой ветки'
        (Invoke-ItlMemoryStatus $two -LocalOnly).continuation.goal | Should -Be 'Задача второй ветки'
        Test-Path -LiteralPath (Get-ItlMemoryPath continuation $one.identity.workspaceId) | Should -BeTrue
        # Reset of the second copy: its previous continuation is not current.
        Write-Utf8TextAtomic $two.cycleStatePath (@{memoryCycle=@{current='next-cycle';reserved='';workspaceId=$two.identity.workspaceId};mainWorktreePath=$main}|ConvertTo-Json)
        Sync-ItlMemoryContext
        $afterReset=Read-ItlMemoryJson (Get-ItlMemoryPath binding $two.projectRoot)
        $afterReset.cycleId | Should -BeExactly 'next-cycle'
        (Invoke-ItlMemoryStatus $afterReset -LocalOnly).continuation | Should -BeNullOrEmpty
        (Invoke-ItlMemoryStatus $one -LocalOnly).continuation.goal | Should -Be 'Задача первой ветки'
    }
    It 'stores a standing rule as verified with a mark and moves it in place' {
        $evidence=@(@{source='user';reference='chat 2026-11-11';quote='В этом проекте никогда не меняй режим на клиенте.'})
        $fact='В этом проекте никогда не меняй режим на клиенте.'
        {Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' 'rule' @{} @() standing} | Should -Throw '*MEMORY_EVIDENCE_REQUIRED*'
        foreach($incomplete in @(@{source='user';reference='chat'},@{source='test';reference='chat';quote=$fact},@{source='user';reference=' ';quote=$fact},@{source='user';reference='chat';quote=' '})){
            {Invoke-ItlMemoryRemember $b $fact 'project' 'rule' @{} @($incomplete) standing} | Should -Throw '*MEMORY_EVIDENCE_REQUIRED*direct quote*'
        }
        $rule=Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' 'rule' @{} $evidence standing -Title 'Режим на клиенте'
        $rule.state | Should -Be durable
        $rule.operation | Should -Be saved
        $stored=$script:Originals[$rule.dataId]|ConvertFrom-Json
        $stored.status | Should -BeExactly verified
        $stored.standing | Should -BeTrue
        $stored.title | Should -BeExactly 'Режим на клиенте'
        $script:Names[$rule.dataId] | Should -Match '^standing~~Режим на клиенте~[0-9a-f]{8}$'
        & {
            # A copy on the previous workflow reads an ordinary verified note.
            . (Join-Path $RepoRoot 'tests/fixtures/scoped-memory/previous-reader.ps1')
            $seen=Get-ItlMemoryOriginal $b (Get-ProjectDataset $b) $rule.dataId ([DateTime]::UtcNow.AddSeconds(5))
            $seen.status | Should -BeExactly verified
            Test-ItlMemoryNoteApplicable $b $seen | Should -BeTrue
        }
        # verified <-> standing is an update of the same note.
        $plain=Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' 'rule' @{} $evidence verified -DataId $rule.dataId -Title 'Режим на клиенте'
        $plain.dataId | Should -BeExactly $rule.dataId
        $plain.operation | Should -Be updated
        ($script:Originals[$rule.dataId]|ConvertFrom-Json).PSObject.Properties['standing'] | Should -BeNullOrEmpty
        $script:Names[$rule.dataId] | Should -Match '^verified~~Режим на клиенте~'
        {Invoke-ItlMemoryRemember $b $fact 'project' 'rule' @{} @(@{source='user';reference='chat'}) standing -DataId $rule.dataId} | Should -Throw '*MEMORY_EVIDENCE_REQUIRED*direct quote*'
        $again=Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' 'rule' @{} $evidence standing -DataId $rule.dataId -Title 'Режим на клиенте'
        $again.state | Should -Be durable
        $script:Names[$rule.dataId] | Should -Match '^standing~~'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
        $guess=Invoke-ItlMemoryRemember $b 'Возможно, причина в индексе.' 'itl_project_customer' 'guess'
        $script:Names[$guess.dataId] | Should -Match '^candidate~~Возможно, причина в индексе\.~'
        # A long fact, the task scope and a sixth project rule are refused with
        # the way forward; the pending source is kept each time.
        {Invoke-ItlMemoryRemember $b ('я'*401) 'itl_project_customer' 'long' @{} $evidence standing} | Should -Throw '*MEMORY_STANDING_TOO_LONG*save it as verified*note_id=long*'
        (Invoke-ItlMemoryStatus $b -NoteId long -LocalOnly).pending[0].status | Should -BeExactly standing
        $taskLabel=@(Get-ItlMemoryPrivateScopes $b)[0].label
        {Invoke-ItlMemoryRemember $b 'Правило только этой задачи.' $taskLabel 'task-rule' @{} $evidence standing} | Should -Throw '*MEMORY_STANDING_SCOPE*'
        foreach($number in 2..5){(Invoke-ItlMemoryRemember $b "Правило проекта номер $number." 'itl_project_customer' "rule-$number" @{} $evidence standing).state | Should -Be durable}
        {Invoke-ItlMemoryRemember $b 'Шестое правило проекта.' 'itl_project_customer' 'rule-6' @{} $evidence standing} | Should -Throw '*MEMORY_STANDING_LIMIT*status=verified*note_id=rule-6*'
        (Invoke-ItlMemoryStatus $b -NoteId rule-6 -LocalOnly).pending[0].sent | Should -BeFalse
        # At the limit an existing standing note is still updated, and the
        # refused one is saved as verified under the same ID.
        (Invoke-ItlMemoryRemember $b ($fact+' Уточнено пользователем.') 'itl_project_customer' 'rule' @{} $evidence standing -DataId $rule.dataId).state | Should -Be durable
        (Invoke-ItlMemoryRemember $b 'Шестое правило проекта.' 'itl_project_customer' 'rule-6' @{} $evidence verified).state | Should -Be durable
        {Invoke-ItlMemoryRemember $b 'Факт' 'itl_project_customer' 'titled' @{} $evidence verified -Title ('т'*81)} | Should -Throw '*MEMORY_NOTE_INVALID*80 characters*'
    }
    It 'derives a unique bounded document name and reconciles a name conflict by exact ID' {
        $evidence=@(@{source='user';reference='chat 2026-11-11'})
        $title=('Очень длинный заголовок заметки проекта '*3).Substring(0,79)+'я'
        $one=Invoke-ItlMemoryRemember $b 'Первая заметка.' 'itl_project_customer' 'same-1' @{} $evidence verified -Title $title
        $two=Invoke-ItlMemoryRemember $b 'Вторая заметка.' 'itl_project_customer' 'same-2' @{} $evidence verified -Title $title
        $one.state | Should -Be durable
        $two.state | Should -Be durable
        $script:Names[$one.dataId] | Should -Not -Be $script:Names[$two.dataId]
        foreach($name in @($script:Names[$one.dataId],$script:Names[$two.dataId])){
            [Text.Encoding]::UTF8.GetByteCount($name+'.txt') | Should -BeLessOrEqual 200
            $name | Should -Not -Match '[/\\]'
        }
        $parsed=ConvertFrom-ItlMemoryDocumentName $script:Names[$one.dataId]
        $parsed.status | Should -BeExactly verified
        $parsed.title | Should -BeExactly $title
        $parsed.key | Should -BeExactly (Get-ItlMemoryNoteKey 'same-1')
        # A product name carries its knowledge area; a long one is cut to the bound.
        $productNote=@{noteId='area-note';status='verified';fact='Факт.';title=$title;scope=@{kind='product';id='corp'};applicability=@{knowledgeArea=('область-планирования-'*3)}}
        $productName=Get-ItlMemoryDocumentName $productNote
        [Text.Encoding]::UTF8.GetByteCount($productName) | Should -BeLessOrEqual 200
        (ConvertFrom-ItlMemoryDocumentName $productName).area | Should -BeExactly ('область-планирования-'*3)
        $productNote.title='';$productNote.applicability.knowledgeArea='planning'
        Get-ItlMemoryDocumentName $productNote | Should -Match '^verified~planning~Факт\.~[0-9a-f]{8}\.txt$'
        # Without a title: the first sentence, with path separators removed.
        $path=Invoke-ItlMemoryRemember $b 'Путь C:\База/Каталог ~ и "кавычки". Второе предложение.' 'itl_project_customer' 'path'
        $parsedPath=ConvertFrom-ItlMemoryDocumentName $script:Names[$path.dataId]
        $parsedPath.status | Should -BeExactly candidate
        $parsedPath.title | Should -BeExactly 'Путь C: База Каталог и кавычки .'
        # The name follows an update of status and title.
        $null=Invoke-ItlMemoryRemember $b 'Путь исправлен.' 'itl_project_customer' 'path' @{} $evidence verified -DataId $path.dataId -Title 'Путь к базе'
        $script:Names[$path.dataId] | Should -Match '^verified~~Путь к базе~[0-9a-f]{8}$'
        # A name of the previous format is unknown, never an error.
        ConvertFrom-ItlMemoryDocumentName 'memory' | Should -BeNullOrEmpty
        ConvertFrom-ItlMemoryDocumentName 'verified~no-key' | Should -BeNullOrEmpty
        # A lost local receipt: the server answers 409 for the taken name and
        # the same note is reconciled by its exact ID, not written twice.
        Remove-Item -LiteralPath (Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $b (Get-ProjectDataset $b).datasetId 'same-1'))
        $documents=@($script:Originals.Keys).Count
        $repeat=Invoke-ItlMemoryRemember $b 'Первая заметка.' 'itl_project_customer' 'same-1' @{} $evidence verified -Title $title
        $repeat.state | Should -Be durable
        $repeat.dataId | Should -BeExactly $one.dataId
        @($script:Originals.Keys).Count | Should -Be $documents
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
    }
    It 'completes the pending record of a fact once its destination is chosen' {
        $evidence=@(@{source='user';reference='chat 2026-11-11';quote='В этом проекте никогда не меняй режим на клиенте.'})
        $fact='Регистр заполняется документом, а не обработкой.'
        {Invoke-ItlMemoryRemember $b $fact '' '' @{} $evidence verified} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*note_id=*repeat remember*retire_note(note_id)*'
        $pending=@((Invoke-ItlMemoryStatus $b -LocalOnly).pending)
        $pending.Count | Should -Be 1
        $saved=Invoke-ItlMemoryRemember $b $fact 'itl_project_customer' '' @{} $evidence verified
        $saved.state | Should -Be durable
        $saved.noteId | Should -BeExactly $pending[0].noteId
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath (Join-Path (Join-Path (Get-ItlMemoryHome) 'pending') $b.identity.workspaceId) -File -Filter '*.json').Count | Should -Be 0
        # The messages name both ways out of a kept pending note.
        {Get-ItlMemoryScopes $b write} | Should -Throw '*remember with its note_id*retire_note(note_id)*'
        {Invoke-ItlMemoryRemember $b 'Факт без назначения' '' 'stuck'} | Should -Throw '*note_id=stuck*'
        $script:BodyLoss=$true
        $null=Invoke-ItlMemoryRemember $b 'Отправленный факт' 'itl_project_customer' 'sent'
        {Invoke-ItlMemoryRemember $b 'Изменённый факт' 'itl_project_customer' 'sent'} | Should -Throw '*MEMORY_PENDING_CONFLICT*memory_status(dataset_name, note_id)*remember with its note_id*retire_note(note_id)*'
        $script:BodyLoss=$false
        # An unsent draft changes destination and content under its ID.
        (Invoke-ItlMemoryRemember $b 'Факт с выбранным назначением' 'itl_org_org' 'stuck' @{} $evidence verified).state | Should -Be durable
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending|Where-Object noteId -EQ 'stuck').Count | Should -Be 0
    }
    It 'returns standing notes in full and an index from listings without reading ordinary originals' {
        $project=Get-ProjectDataset $b;$product=Get-ScopeDataset $b product
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        $rule=Add-FixtureNote $project 'rule' 'В этом проекте никогда не меняй режим на клиенте.' -Standing -Title 'Режим на клиенте'
        $null=Add-FixtureNote $project 'plain' 'Регистр заполняется документом.' -Title 'Заполнение регистра'
        $null=Add-FixtureNote $project 'guess' 'Возможно, причина в индексе.' -Status candidate
        $legacy=Add-FixtureNote $project 'legacy' 'Заметка, обновлённая прежней версией. Подробности.' -LegacyName
        $null=Add-FixtureNote $product 'area-ok' 'Особенность планирования.' -Area planning -Title 'Планирование'
        $null=Add-FixtureNote $product 'area-no' 'Особенность продаж.' -Area sales -Title 'Продажи'
        # A stale name: an older copy turned this note back into a plain one.
        $stale=Add-FixtureNote $project 'stale' 'Бывшее правило.' -Title 'Бывшее правило'
        $script:Names[$stale]=$script:Names[$stale] -replace '^verified','standing'
        $status=Invoke-ItlMemoryStatus $b
        $status.serverCoverage | Should -BeExactly bounded
        $status.bindingState | Should -BeExactly current
        @($status.standing).Count | Should -Be 1
        # The level names the dataset and data_id reads the original with its
        # note ID; neither repeats in the start answer.
        @($status.standing[0].Keys) | Should -Be @('level','dataId','fact')
        $status.standing[0].dataId | Should -BeExactly $rule
        $status.standing[0].level | Should -BeExactly project
        $status.standing[0].fact | Should -BeExactly 'В этом проекте никогда не меняй режим на клиенте.'
        # Verified before candidate, newest first; a candidate is marked.
        @($status.index|Where-Object level -EQ project)[0].notes | Should -Be @('Бывшее правило','Заметка, обновлённая прежней версией.','Заполнение регистра','Возможно, причина в индексе. [candidate]')
        # A product row of an inapplicable knowledge area is not listed.
        @($status.index|Where-Object level -EQ product)[0].notes | Should -Be @('Планирование')
        # Index rows carry no identifiers.
        (ConvertTo-Json -InputObject $status.index -Depth 6) | Should -Not -Match 'plain|guess|area-ok|[0-9a-f]{8}-[0-9a-f]{4}-'
        # Originals: the two names claiming standing and the one legacy name.
        $raw=@($script:Calls|Where-Object {$_.path -like '*/raw'}|ForEach-Object {$_.path})
        $raw.Count | Should -Be 3
        foreach($id in @($rule,$legacy,$stale)){($raw -join ' ') | Should -Match $id}
        # local_only stays the offline path with its previous shape.
        $calls=$script:Calls.Count
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        $script:Calls.Count | Should -Be $calls
        $local.Contains('standing') | Should -BeFalse
        # One unreadable dataset is partial coverage, named.
        $organization=Get-ScopeDataset $b organization
        Mock Invoke-ItlMemoryHttp {@{status=500;body=$null}} -ParameterFilter {$Path -eq "/api/v1/datasets/$($organization.datasetId)/data?limit=1000"}
        $partial=Invoke-ItlMemoryStatus $b
        $partial.serverCoverage | Should -Match '^partial:.*itl_org_org.*not absence of knowledge'
        @($partial.standing).Count | Should -Be 1
        # An unreachable server leaves the local part and says so.
        Mock Invoke-ItlMemoryHttp {throw 'MEMORY_TRANSPORT_UNCONFIRMED'} -ParameterFilter {$Path -eq '/api/v1/users/me'}
        $offline=Invoke-ItlMemoryStatus $b
        $offline.serverCoverage | Should -Match '^unavailable: MEMORY_TRANSPORT_UNCONFIRMED.*not absence of knowledge'
        $offline.bindingState | Should -BeExactly current
        @($offline.standing).Count | Should -Be 0
        @($offline.index).Count | Should -Be 0
    }
    It 'bounds the whole status answer at 4500 tokens with project standing notes first' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        $limits=Get-ItlMemoryLevelLimits
        @($limits.Keys) | Should -Be @('project','workspace','organization','product','host','workplace','taskCycle')
        $rule=('Постоянное правило работы с конфигурацией клиента и его стендом. '*8).Substring(0,400)
        # Every level filled to its maxima, plus five notes over each index limit.
        foreach($kind in $limits.Keys){
            $dataset=Get-ScopeDataset $b $kind;$area=if($kind -eq 'product'){'planning'}else{''}
            for($number=1;$number -le $limits[$kind].standing;$number++){$null=Add-FixtureNote $dataset "$kind-rule-$number" $rule -Standing -Title "Правило $kind $number" -Area $area}
            for($number=1;$number -le $limits[$kind].index+5;$number++){$null=Add-FixtureNote $dataset "$kind-note-$number" 'Обычная заметка.' -Title ("Заголовок обычной заметки уровня $kind номер $number с подробностями и уточнениями").PadRight(80,'я').Substring(0,80) -Area $area}
        }
        $status=Invoke-ItlMemoryStatus $b
        $tokens=Measure-ItlMemoryTokens (ConvertTo-Json -InputObject $status -Depth 30 -Compress)
        $tokens.measurement | Should -BeExactly 'measured-encode-ordinary'
        $tokens.cl100k_base | Should -BeLessOrEqual 4500
        $tokens.o200k_base | Should -BeLessOrEqual 4500
        # The bound is used, not merely respected.
        [Math]::Max($tokens.cl100k_base,$tokens.o200k_base) | Should -BeGreaterThan 4200
        # Standing notes come first and in level order, project first.
        @($status.standing).Count | Should -BeGreaterThan 0
        $status.standing[0].level | Should -BeExactly project
        $order=@($limits.Keys);$positions=@($status.standing|ForEach-Object {[Array]::IndexOf($order,$_.level)})
        ($positions -join ',') | Should -BeExactly ((@($positions|Sort-Object)) -join ',')
        # What did not fit is reported per level as more.
        foreach($kind in $limits.Keys){
            $entry=@($status.index|Where-Object level -EQ $kind)
            $entry.Count | Should -Be 1 -Because $kind
            $entry[0].more | Should -BeGreaterThan 0 -Because $kind
        }
        $shown=(@($status.index|ForEach-Object {@($_.notes).Count})|Measure-Object -Sum).Sum
        $counted=(@($status.index|ForEach-Object {$_.more})|Measure-Object -Sum).Sum
        ($shown+$counted+@($status.standing).Count) | Should -Be 176
        # Only originals of standing notes are read: at most the level maxima.
        @($script:Calls|Where-Object {$_.path -like '*/raw'}).Count | Should -Be 21
    }
    It 'keeps later-level standing rules ahead of the local receipt list in the bounded status' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        # PM5 after a batch of writes: the four newest receipts filled the local
        # part and the user's workplace rules, last in level order, fell into more.
        $rule=('Постоянное правило работы с конфигурацией клиента и его стендом. '*8).Substring(0,400)
        # The 21 rules of all level maxima fit the bound alone, not together with
        # the four receipts the local part lists.
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        foreach($kind in @('project','workspace','organization','product','host','workplace')){
            $dataset=Get-ScopeDataset $b $kind;$area=if($kind -eq 'product'){'planning'}else{''}
            for($number=1;$number -le (Get-ItlMemoryLevelLimits)[$kind].standing;$number++){$null=Add-FixtureNote $dataset "$kind-rule-$number" $rule -Standing -Title "Правило $kind $number" -Area $area}
        }
        $evidence=@(@{source='user';reference='chat 2026-11-19'})
        for($number=1;$number -le 4;$number++){$null=Invoke-ItlMemoryRemember $b ("Проверенный факт номер $number о стенде клиента и его конфигурации.") 'itl_project_customer' "fact-$number" @{} $evidence verified}
        @((Invoke-ItlMemoryStatus $b -LocalOnly).receipts).Count | Should -Be 4
        # Confirmed writes need no action at session start.
        $status=Invoke-ItlMemoryStatus $b
        @($status.receipts).Count | Should -Be 0
        $status.confirmedReceipts | Should -Match 'local_only=true'
        @($status.standing).Count | Should -Be 21
        # Writes still to reconcile are listed, but give way to the rules.
        foreach($file in @(Get-ChildItem -LiteralPath (Join-Path (Get-ItlMemoryHome) 'receipt') -File -Filter '*.json')){
            $null=Update-ItlMemoryJson $file.FullName {param($old) $old.state='unconfirmed';return $old}
        }
        $status=Invoke-ItlMemoryStatus $b
        $tokens=Measure-ItlMemoryTokens (ConvertTo-Json -InputObject $status -Depth 30 -Compress)
        [Math]::Max($tokens.cl100k_base,$tokens.o200k_base) | Should -BeLessOrEqual 4500
        @($status.standing|Where-Object level -EQ workplace).Count | Should -Be 3
        @($status.standing|Where-Object level -EQ organization).Count | Should -Be 5
        @($status.standing|Where-Object level -EQ project).Count | Should -Be 5
        @($status.standing|Where-Object level -EQ product).Count | Should -Be 3
        @($status.receipts).Count | Should -BeGreaterThan 0
        @($status.receipts).Count | Should -BeLessThan 4
        $status.localTrimmed | Should -Match 'local_only=true'
        @((Invoke-ItlMemoryStatus $b -LocalOnly).receipts).Count | Should -Be 4
    }
    It 'lists a whole PM5-sized index beside five standing rules within the bound' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        # The shape PM5 reached on 2026-11-19: five standing rules, about forty
        # other notes and a batch of confirmed writes. Start once showed three
        # titles of forty; the whole index now fits.
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        $rule=('Требование пользователя к данным редактора планов и тяжёлым формам. '*6).Substring(0,360)
        $shape=[ordered]@{project=@(2,2);product=@(1,17);organization=@(0,14);workplace=@(2,0);host=@(0,1);taskCycle=@(0,3)}
        foreach($kind in $shape.Keys){
            $dataset=Get-ScopeDataset $b $kind;$area=if($kind -eq 'product'){'planning'}else{''}
            for($number=1;$number -le $shape[$kind][0];$number++){$null=Add-FixtureNote $dataset "$kind-rule-$number" $rule -Standing -Title "Правило $kind $number" -Area $area}
            for($number=1;$number -le $shape[$kind][1];$number++){$null=Add-FixtureNote $dataset "$kind-note-$number" 'Обычная заметка.' -Title "Особенность PM5 уровня ${kind}, случай $number" -Area $area}
        }
        $evidence=@(@{source='user';reference='chat 2026-11-19'})
        for($number=1;$number -le 4;$number++){$null=Invoke-ItlMemoryRemember $b ("Проверенный факт номер $number о стенде клиента.") (Resolve-ItlMemoryDatasetName $b project) "fact-$number" @{} $evidence verified}
        $status=Invoke-ItlMemoryStatus $b
        $tokens=Measure-ItlMemoryTokens (ConvertTo-Json -InputObject $status -Depth 30 -Compress)
        [Math]::Max($tokens.cl100k_base,$tokens.o200k_base) | Should -BeLessOrEqual 4500
        @($status.standing).Count | Should -Be 5
        # A product rule keeps its dataset: the product level may hold several.
        @($status.standing|Where-Object level -EQ product)[0].dataset | Should -BeExactly (Get-ScopeDataset $b product).label
        @($status.standing|Where-Object level -NE product|Where-Object {$_.Contains('dataset')}).Count | Should -Be 0
        (@($status.index|ForEach-Object {$_.more})|Measure-Object -Sum).Sum | Should -Be 0
        (@($status.index|ForEach-Object {@($_.notes).Count})|Measure-Object -Sum).Sum | Should -Be 41
    }
    It 'shows organization and product titles beside a full project index' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.memory-tokens.ps1')
        # PM5 2026-11-27 after cleanup: 31 project notes filled the 3000-token
        # answer; 19 organization and 18 product titles were only counted in more.
        $b.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        $rule=('Требование пользователя к данным редактора планов и тяжёлым формам. '*6).Substring(0,360)
        $shape=[ordered]@{project=@(2,29);product=@(1,17);organization=@(0,19);workplace=@(2,0);host=@(0,1);taskCycle=@(0,4)}
        foreach($kind in $shape.Keys){
            $dataset=Get-ScopeDataset $b $kind;$area=if($kind -eq 'product'){'planning'}else{''}
            for($number=1;$number -le $shape[$kind][0];$number++){$null=Add-FixtureNote $dataset "$kind-rule-$number" $rule -Standing -Title "Правило $kind $number" -Area $area}
            for($number=1;$number -le $shape[$kind][1];$number++){$null=Add-FixtureNote $dataset "$kind-note-$number" 'Обычная заметка.' -Title "Особенность PM5 уровня ${kind}, случай ${number}: условие и обход" -Area $area}
        }
        $status=Invoke-ItlMemoryStatus $b
        $tokens=Measure-ItlMemoryTokens (ConvertTo-Json -InputObject $status -Depth 30 -Compress)
        [Math]::Max($tokens.cl100k_base,$tokens.o200k_base) | Should -BeLessOrEqual 4500
        @($status.standing).Count | Should -Be 5
        @(@($status.index|Where-Object level -EQ organization)[0].notes).Count | Should -Be 19
        @(@($status.index|Where-Object level -EQ product)[0].notes).Count | Should -Be 17
        (@($status.index|ForEach-Object {$_.more})|Measure-Object -Sum).Sum | Should -Be 0
    }
    It 'keeps a recalled older note in a full index and drops the oldest untouched one first' {
        # PM5 2026-11-27: about 40 notes a week; the newest change alone pushed
        # older notes that agents still recalled out of the 30 project rows.
        $dataset=Get-ScopeDataset $b project;$ids=@()
        for($number=1;$number -le 32;$number++){$ids+=Add-FixtureNote $dataset "aged-$number" 'Заметка.' -Title "Заметка проекта $number"}
        $projectTitles={@(@((Invoke-ItlMemoryStatus $b).index|Where-Object level -EQ project)[0].notes)}
        $shown=& $projectTitles
        $shown | Should -Not -Contain 'Заметка проекта 1'
        $shown | Should -Contain 'Заметка проекта 3'
        Add-ItlMemoryUsage $b recall 'session-use' 'ok' ([ordered]@{cards=@([ordered]@{noteId='aged-1';source=@{dataset=$dataset.label;dataId=$ids[0]}});coverage='bounded'})
        $shown=& $projectTitles
        $shown.Count | Should -Be 30
        $shown | Should -Contain 'Заметка проекта 1'
        $shown | Should -Not -Contain 'Заметка проекта 2'
        $shown | Should -Not -Contain 'Заметка проекта 3'
        # The journal keeps data IDs only, never a title or a fact.
        $journal=[IO.File]::ReadAllText((Get-ItlMemoryPath usage $b.identity.workspaceId))
        $journal | Should -Match $ids[0]
        $journal | Should -Not -Match 'Заметка'
    }
    It 'names organization notes for ITL defects the installed registry lists as fixed' {
        $registryPath=Join-Path $RepoRoot '.agents/skills/1c-workflow/references/known-defects.json'
        $registry=[IO.File]::ReadAllText($registryPath,[Text.UTF8Encoding]::new($false))|ConvertFrom-Json
        $fixedEntry=@($registry.entries)[0]
        $fixedKey=[string]$fixedEntry.incidentKey
        $fixedCode=($fixedKey -split '@')[0]
        # The full apply incident key leaves room for a short label in an 80-character title.
        $fixedTitle="Дефект ITL ${fixedKey}: обход"
        $organization=Get-ScopeDataset $b organization
        $null=Add-FixtureNote $organization 'fixed-defect' 'Обход исправленного дефекта.' -Title $fixedTitle
        # The same code of another owner is a different, still open defect.
        $null=Add-FixtureNote $organization 'open-defect' 'Обход открытого дефекта.' -Title "Дефект ITL ${fixedCode}@other-owner: действующий обход"
        $null=Add-FixtureNote $organization 'ordinary' 'Обычная заметка.' -Title "Платформа: $fixedCode в обычном тексте"
        $status=Invoke-ItlMemoryStatus $b
        $stale=@($status.fixedDefectNotes)
        $stale.Count | Should -Be 1
        $stale[0].level | Should -BeExactly organization
        $stale[0].title | Should -BeExactly $fixedTitle
        $stale[0].fixedIn | Should -BeExactly ([string]$fixedEntry.fixedIn)
        $status.Contains('fixedDefectUse') | Should -BeTrue
        $status.fixedDefectUse | Should -Not -Match 'retire_note'
        $titles=@(@($status.index|Where-Object level -EQ organization)[0].notes)
        $titles.Count | Should -Be 2
        $titles | Should -Not -Contain $fixedTitle
        # Without a registry, or with only legacy open entries, nothing is named.
        $temp=Join-Path ([IO.Path]::GetTempPath()) ('itl реестр '+[guid]::NewGuid().ToString('N')+'.json')
        try{
            $index=@([ordered]@{level='organization';notes=@($fixedTitle);more=0})
            $none=Get-ItlMemoryFixedDefectNotes $index (Join-Path ([IO.Path]::GetTempPath()) 'нет реестра.json')
            $none.Count | Should -Be 0
            [IO.File]::WriteAllText($temp,(@{schemaVersion=1;entries=@(@{incidentKey=$fixedKey;codes=@($fixedCode);status='open'})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
            $none=Get-ItlMemoryFixedDefectNotes $index $temp
            $none.Count | Should -Be 0
        }finally{Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}
    }
    It 'filters the same organization workarounds by the generation installed on each develop client' {
        $old = $b
        $new = New-MemoryFixture -KeepBackend
        $key = 'GENERATIONS@fixture'
        $organization = Get-ScopeDataset $old organization
        $null=Add-FixtureNote $organization 'zero' 'Initial workaround.' -Title "Дефект ITL ${key}: первоначальный обход"
        foreach ($g in 1,2,3) {
            $null=Add-FixtureNote $organization "case-$g" "Workaround for recurrence $g." -Title "Обход — Дефект ITL $key — после $g"
        }
        foreach ($copy in @($old,$new)) {
            Write-Utf8TextAtomic (Join-Path $copy.projectRoot '.agent-1c/dependency-lock.json') (@{
                dependencies=@{workflowPackage=@{ref='develop';commit=('a'*40)}}
            }|ConvertTo-Json -Depth 10)
        }
        $path = '.agents/skills/1c-workflow/references/known-defects.json'
        Write-Utf8TextAtomic (Join-Path $old.projectRoot $path) (@{entries=@(@{incidentKey=$key;fixedIn='legacy'})}|ConvertTo-Json -Depth 8)
        Write-Utf8TextAtomic (Join-Path $new.projectRoot $path) (@{entries=@(@{incidentKey=$key;generation=3;affects=@('develop');fixedIn='third'})}|ConvertTo-Json -Depth 8)

        $oldStatus = Invoke-ItlMemoryStatus $old
        $newStatus = Invoke-ItlMemoryStatus $new
        $oldTitles = @(@($oldStatus.index|Where-Object level -EQ organization)[0].notes)
        $newTitles = @(@($newStatus.index|Where-Object level -EQ organization)[0].notes)
        $oldTitles.Count | Should -Be 3
        $newTitles.Count | Should -Be 1
        $oldTitles | Should -Contain "Обход — Дефект ITL $key — после 1"
        $newTitles | Should -Contain "Обход — Дефект ITL $key — после 3"
        @($newStatus.fixedDefectNotes).Count | Should -Be 3
        $newStatus.fixedDefectUse | Should -Not -Match 'retire_note'
        @($script:DocDatasets.Values | Where-Object { $_ -eq $organization.datasetId }).Count | Should -Be 4
    }
    It 'cuts an overfull project index at its level limit and counts the rest' {
        $project=Get-ProjectDataset $b
        foreach($number in 1..45){$null=Add-FixtureNote $project "note-$number" 'Обычная заметка.' -Title "Заметка $number"}
        $status=Invoke-ItlMemoryStatus $b
        $entry=@($status.index|Where-Object level -EQ project)[0]
        @($entry.notes).Count | Should -Be 30
        $entry.more | Should -Be 15
        $entry.notes[0] | Should -BeExactly 'Заметка 45'
        $entry.notes[29] | Should -BeExactly 'Заметка 16'
        @($script:Calls|Where-Object {$_.path -like '*/raw'}).Count | Should -Be 0
        # More than six names of the previous format: six are read, the rest counted.
        foreach($number in 1..8){$null=Add-FixtureNote (Get-ScopeDataset $b organization) "old-$number" "Старая заметка $number." -LegacyName}
        $legacy=@((Invoke-ItlMemoryStatus $b).index|Where-Object level -EQ organization)[0]
        @($legacy.notes).Count | Should -Be 6
        $legacy.more | Should -Be 2
        @($script:Calls|Where-Object {$_.path -like '*/raw'}).Count | Should -Be 6
    }
    It 'offers project, organization, workplace, host and task with routed product areas on the project row' {
        $b.context.knowledgeContext.knowledgeAreas=@(1..20|ForEach-Object {@{areaId="area-$_";status='applicable';memoryHomeProductId='corp'}})
        $status=Invoke-ItlMemoryStatus $b -LocalOnly
        $destinations=@($status.destinations)
        @($destinations|Where-Object scopeKind -EQ product).Count | Should -Be 0
        $project=@($destinations|Where-Object scopeKind -EQ project)
        $project.Count | Should -Be 1
        @($project[0].knowledgeAreas).Count | Should -Be 20
        @($destinations|Group-Object {$_.scopeKind}|Where-Object Count -GT 1).Count | Should -Be 0
        @($destinations|ForEach-Object {$_.scopeKind}|Sort-Object) | Should -Be @('host','organization','project','taskCycle','workplace')
        $status.writeGuidance | Should -Match 'project destination.*applicability\.knowledgeArea.*routedTo'
        $status.writeGuidance | Should -Match 'applicability\.independentOfCustomization=true'
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly
    }
    It 'recalls verified product knowledge in a dependent project and keeps the source project note local' {
        $writer=New-MemoryFixture -ProjectId 'core-development'
        $reader=New-MemoryFixture -ProjectId 'dependent-development' -KeepBackend
        $writer.context.productId='corp'
        $writer.context.projectContext.customized=$false
        $area=@{availableIn=@('corp','prof');requiresProducts=@('corp');memoryHomeProductId='corp'}
        $relations=@{relations=@(@{type='contains';productId='prof';componentProductId='corp'})}
        foreach($binding in @($writer,$reader)){
            $snapshot=@{relations=$relations}
            $decision=Resolve-ItlCatalogArea $snapshot $binding.context.productId $area
            $decision.status | Should -BeExactly applicable
            $binding.context.knowledgeContext.knowledgeAreas=@(@{areaId='planning';status=$decision.status;memoryHomeProductId='corp'})
            $binding.memoryProjection=@{knowledgeAreas=@{planning=$area};snapshot=$snapshot;composition=@(Get-ItlCatalogComposition $relations $binding.context.productId)}
        }
        $localProject=Get-ProjectDataset $writer
        $reader.provider.datasets+=@($localProject)
        $status=Invoke-ItlMemoryStatus $writer -LocalOnly
        $status.writeGuidance | Should -Match 'project destination.*applicability\.knowledgeArea.*product home'
        $status.writeGuidance | Should -Not -Match 'independentOfCustomization'
        $projectDestination=@($status.destinations|Where-Object {$_.scopeKind -ceq 'project' -and $_.knowledgeAreas -ccontains 'planning'})
        $projectDestination.Count | Should -Be 1
        Resolve-ItlMemoryDatasetName $writer project | Should -BeExactly $localProject.label
        $evidence=@(@{source='user';reference='chat 2026-11-12'})
        # The agent names its project; base-product behaviour with one confirmed
        # home in an uncustomized project is routed to that product.
        $shared=Invoke-ItlMemoryRemember $writer 'Общее правило расчёта планов.' $localProject.label 'product-planning' @{knowledgeArea='planning'} $evidence verified
        $local=Invoke-ItlMemoryRemember $writer 'Локальное правило команды планирования.' $localProject.label 'project-planning' @{} $evidence verified
        $shared.state | Should -BeExactly durable
        $shared.routedTo | Should -BeExactly (Get-ScopeDataset $writer product).label
        $shared.routeReason | Should -BeExactly 'product-home'
        $shared.scopeKind | Should -BeExactly product
        $local.state | Should -BeExactly durable
        $local.routedTo | Should -BeExactly $localProject.label
        $local.routeReason | Should -BeExactly 'no-area'
        Mock-IndexedFixtureNotes
        $query='правила планирования'
        @((Invoke-ItlMemoryRecall $writer $query).cards|ForEach-Object {$_.source.dataId}) | Should -Contain $local.dataId
        $recalled=Invoke-ItlMemoryRecall $reader $query
        @($recalled.cards|ForEach-Object {$_.source.dataId}) | Should -Be @($shared.dataId)
        $recalled.cards[0].noteId | Should -BeExactly 'product-planning'
        $search=@($script:Calls|Where-Object path -EQ '/api/v1/recall')[-1]
        $search.body.dataset_ids | Should -Contain (Get-ScopeDataset $writer product).datasetId
        $search.body.dataset_ids | Should -Not -Contain $localProject.datasetId
    }
    It 'distinguishes an uncreated task destination from a readable project in a fresh branch' {
        Mock-IndexedFixtureNotes
        $task=Get-ScopeDataset $b taskCycle
        $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot) {param($current)
            $current.provider.datasets=@($current.provider.datasets|Where-Object scopeKind -NE taskCycle)
            return $current
        }
        $b.provider.datasets=@($b.provider.datasets|Where-Object scopeKind -NE taskCycle)
        $project=Get-ProjectDataset $b
        $id=Add-FixtureNote $project 'shared-decision' 'Подтвержденное правило проекта.'
        $local=Invoke-ItlMemoryStatus $b -LocalOnly
        ($local.destinations|Where-Object scopeKind -EQ taskCycle).readState | Should -BeExactly 'unknown'
        ($local.destinations|Where-Object scopeKind -EQ project).readState | Should -BeExactly 'admitted'
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly
        $status=Invoke-ItlMemoryStatus $b
        ($status.destinations|Where-Object scopeKind -EQ taskCycle).readState | Should -BeExactly 'not_created'
        $status.serverCoverage | Should -BeExactly 'bounded'
        $recall=Invoke-ItlMemoryRecall $b 'общий проект'
        $recall.cards[0].source.dataId | Should -BeExactly $id
        $recall.coverage | Should -BeExactly 'bounded'
        {Invoke-ItlMemoryRecall $b 'общий проект' @($project.label,$task.label)} |
            Should -Throw "*MEMORY_READ_SCOPE_DENIED*$($task.label)*does not exist*"
        {Invoke-ItlMemoryRecall $b 'общий проект' @($project.label,'itl_task_foreign')} |
            Should -Throw '*MEMORY_READ_SCOPE_DENIED*itl_task_foreign*outside the admitted read set*'
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/recall'}
        Should -Invoke Invoke-ItlMemoryHttp -Times 2 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'GET'}
    }
    It 'keeps ordinary recall local and reads an explicit admitted project as reference' {
        $writer=New-MemoryFixture -ProjectId 'source-project'
        $reader=New-MemoryFixture -ProjectId 'reader-project' -KeepBackend
        $foreign=Get-ProjectDataset $writer
        $current=Get-ProjectDataset $reader
        $reader.provider.datasets+=@($foreign)
        $script:NativeDatasets=@(@{name=$foreign.label;id=$foreign.datasetId;ownerId=$foreign.ownerId})
        $evidence=@(@{source='user';reference='project reference fixture';quote='Use this convention for future project plans.'})
        $shared=Invoke-ItlMemoryRemember $writer 'Source project plan convention.' $foreign.label 'foreign' @{projectId='source-project'} $evidence standing
        $own=Invoke-ItlMemoryRemember $reader 'Reader project plan convention.' $current.label 'own' @{} $evidence verified
        $shared.state | Should -BeExactly durable
        $own.state | Should -BeExactly durable
        Mock-IndexedFixtureNotes
        $script:Calls.Clear()

        $ordinary=Invoke-ItlMemoryRecall $reader 'plan convention'
        @($ordinary.cards|ForEach-Object {$_.source.dataId}) | Should -Be @($own.dataId)
        @($script:Calls|Where-Object path -EQ '/api/v1/datasets').Count | Should -Be 0
        @($script:Calls|Where-Object path -EQ '/api/v1/recall')[0].body.dataset_ids | Should -Not -Contain $foreign.datasetId
        {Invoke-ItlMemoryRecall $reader 'plan convention' @($foreign.label)} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'

        $explicit=Invoke-ItlMemoryRecall $reader 'plan convention' -ReferenceProjectId 'source-project'
        @($explicit.cards|ForEach-Object {$_.source.dataId}) | Should -Be @($shared.dataId)
        $explicit.cards[0].source.projectId | Should -BeExactly 'source-project'
        $explicit.cards[0].source.referenceOnly | Should -BeTrue
        $explicit.cards[0].applicability.projectId | Should -BeExactly 'source-project'
        $explicit.cards[0].Contains('standing') | Should -BeFalse
        @($script:Calls|Where-Object path -EQ '/api/v1/datasets').Count | Should -Be 1
        @($script:Calls|Where-Object path -EQ '/api/v1/recall')[-1].body.dataset_ids | Should -Be @($foreign.datasetId)
    }
    It 'requires a single admitted read mapping and current native ownership for explicit project recall' {
        $foreign=@{scopeKind='project';scopeId='source-project';label='itl_project_source';datasetId=[guid]::NewGuid().ToString();ownerId='ordinary-user';permissions=@('write');admitted=$true}
        $b.provider.datasets+=@($foreign)
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId ''} | Should -Throw '*MEMORY_ARGUMENT_INVALID*'
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId @('source-project')} | Should -Throw '*MEMORY_ARGUMENT_INVALID*'
        {Invoke-ItlMemoryRecall $b query @('itl_project_customer') -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_ARGUMENT_INVALID*'
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'missing-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
        $foreign.permissions=@('read')
        $foreign.admitted=$false
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
        $foreign.admitted=$true
        $duplicate=$foreign.Clone()
        $duplicate.datasetId=[guid]::NewGuid().ToString()
        $b.provider.datasets+=@($duplicate)
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
        $b.provider.datasets=@($b.provider.datasets|Where-Object datasetId -CNE $duplicate.datasetId)
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly

        $script:NativeDatasets=@(@{name=$foreign.label;id=$foreign.datasetId;ownerId='other-owner'})
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
        @($script:Calls|Where-Object path -EQ '/api/v1/recall').Count | Should -Be 0

        $script:NativeDatasets[0].ownerId=$foreign.ownerId
        Mock Invoke-ItlMemoryHttp { @{status=403;body=$null} } -ParameterFilter {$Path -eq '/api/v1/recall'}
        {Invoke-ItlMemoryRecall $b query -ReferenceProjectId 'source-project'} | Should -Throw '*MEMORY_READ_SCOPE_DENIED*'
    }

    It 'finds the same project original across copies and still applies machine-readable conditions' {
        Mock-IndexedFixtureNotes
        $proof=@(@{source='test';reference='checked fixture diff'})
        $b.memoryProjection.composition=@('erp')
        $project=Get-ProjectDataset $b
        $saved=Invoke-ItlMemoryRemember $b 'Исправление применимо вместе с ERP.' $project.label 'erp-fix' @{requiresProducts=@('erp')} $proof verified
        $saved.state | Should -BeExactly 'durable'
        $other=New-MemoryFixture -KeepBackend
        $other.context.knowledgeContext.productVersion | Should -BeExactly $b.context.knowledgeContext.productVersion
        (Invoke-ItlMemoryStatus $other $project.label -DataId $saved.dataId).applicable | Should -BeFalse
        @( (Invoke-ItlMemoryRecall $other 'Исправление').cards ).Count | Should -Be 0
        $other.memoryProjection.composition=@('erp')
        (Invoke-ItlMemoryRecall $other 'Исправление').cards[0].source.dataId | Should -BeExactly $saved.dataId
    }

    It 'adopts an existing workplace from a sibling branch for search and exact reads' {
        Mock-IndexedFixtureNotes
        $main=$b.projectRoot
        $one=New-MemoryFixture -KeepBackend -MainRoot $main
        $two=New-MemoryFixture -KeepBackend -MainRoot $main
        foreach($copy in @($one,$two)){
            $copy.provider.datasets=@($copy.provider.datasets|Where-Object scopeKind -NE workplace)
            $null=Update-ItlMemoryJson (Get-ItlMemoryPath binding $copy.projectRoot) {param($old) return $copy}
        }
        $label=(Get-ItlMemoryPrivateScopes $one|Where-Object scopeKind -EQ workplace).label
        $proof=@(@{source='user';reference='chat'})
        $saved=Invoke-ItlMemoryRemember $one 'Практика рабочего места.' $label 'workplace-practice' @{} $proof verified
        $saved.state | Should -BeExactly 'durable'
        $saved.scopeKind | Should -BeExactly 'workplace'
        (Invoke-ItlMemoryRecall $two 'практика').cards[0].source.dataId | Should -BeExactly $saved.dataId
        (Invoke-ItlMemoryStatus $two $label -DataId $saved.dataId).dataId | Should -BeExactly $saved.dataId
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'POST'}
    }

    It 'returns the admitted project and explains a failed discovery without a second listing' {
        Mock-IndexedFixtureNotes
        $b=New-MemoryFixture -LazyShared
        $project=Get-ProjectDataset $b
        $id=Add-FixtureNote $project 'project-coverage' 'Проектное решение.'
        $label=(Get-ItlMemoryPrivateScopes $b|Where-Object scopeKind -EQ workspace).label
        Mock Invoke-ItlMemoryHttp {@{status=503;body=$null}} -ParameterFilter {$Path -eq '/api/v1/datasets'}
        $trace=@{}
        $recall=Invoke-ItlMemoryRecall $b 'проектное решение' -Trace $trace
        $recall.cards[0].source.dataId | Should -BeExactly $id
        $recall.coverage | Should -BeExactly 'partial'
        ($recall.coverageIssues|Where-Object scopeKind -EQ workspace).reason | Should -BeExactly 'listing_unavailable'
        $trace.stageMs.Keys | Should -Be @('principal','discovery','search','originals')
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets'}
        {Invoke-ItlMemoryRecall $b 'проектное решение' @($project.label,$label)} |
            Should -Throw "*MEMORY_READ_SCOPE_DENIED*$label*could not be verified*"
        $status=Invoke-ItlMemoryStatus $b
        # The workspace is read but not offered for writing; its failed discovery stays in serverCoverage.
        @($status.destinations|ForEach-Object {$_.scopeKind}) | Should -Not -Contain workspace
        $status.serverCoverage | Should -Match '^partial: .*workspace=listing_unavailable'
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/recall'}
        Should -Invoke Invoke-ItlMemoryHttp -Times 3 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets'}
    }

    It 'keeps a verified workspace mapping when a later scope cannot be adopted' {
        Mock-IndexedFixtureNotes
        $b=New-MemoryFixture -LazyShared
        $workspace=(Get-ItlMemoryPrivateScopes $b|Where-Object scopeKind -EQ workspace)
        $workspace.datasetId=[guid]::NewGuid().ToString()
        $hostScope=Get-ItlMemoryPrivateScopes $b|Where-Object scopeKind -EQ host
        $script:NativeDatasets=@(@{name=$workspace.label;id=$workspace.datasetId;ownerId='ordinary-user'})+
            @(1..2|ForEach-Object {@{name=$hostScope.label;id=[guid]::NewGuid().ToString();ownerId='ordinary-user'}})
        $id=Add-FixtureNote $workspace 'checked-workspace' 'Факт рабочей копии.'
        $recall=Invoke-ItlMemoryRecall $b 'копия'
        $recall.cards[0].source.dataId | Should -BeExactly $id
        ($recall.coverageIssues|Where-Object scopeKind -EQ host).reason | Should -BeExactly 'dataset_unverified'
        $live=Read-ItlMemoryJson (Get-ItlMemoryPath binding $b.projectRoot)
        @(Get-ItlMemoryScopes $live read $workspace.label)[0].datasetId | Should -BeExactly $workspace.datasetId
        @(Get-ItlMemoryScopes $live read $hostScope.label).Count | Should -Be 0
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'GET'}
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'POST'}
    }

    It 'does not start search when discovery exhausts the remaining operation deadline' {
        $b=New-MemoryFixture -LazyShared
        Mock Invoke-ItlMemoryHttp {
            $remaining=($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds
            if($remaining -gt 0){Start-Sleep -Milliseconds ([int]$remaining+10)}
            throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'
        } -ParameterFilter {$Path -eq '/api/v1/datasets'}
        $trace=@{}
        {Invoke-ItlMemoryRecall $b 'query' -Trace $trace -DeadlineUtc ([DateTime]::UtcNow.AddMilliseconds(500))} |
            Should -Throw '*MEMORY_DEADLINE*'
        $trace.failureStage | Should -BeExactly 'discovery'
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly -ParameterFilter {$Path -eq '/api/v1/recall'}
    }

    It 'closes a hung native listing once per operation while recall and status still read the project' {
        Mock-IndexedFixtureNotes
        $b=New-MemoryFixture -LazyShared
        $project=Get-ProjectDataset $b
        $id=Add-FixtureNote $project 'bounded-discovery' 'Статус проектной заметки.'
        $ready=Join-Path $TestDrive 'discovery-port.txt'
        $job=Start-Job -ArgumentList $ready -ScriptBlock {
            param($Ready)
            $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
            $listener.Start()
            try{
                [IO.File]::WriteAllText($Ready,[string]$listener.LocalEndpoint.Port)
                foreach($operation in 1..2){
                    $peer=$listener.AcceptTcpClient();$peer.ReceiveTimeout=7000
                    try{
                        $stream=$peer.GetStream()
                        $header=''
                        while(-not $header.EndsWith("`r`n`r`n")){
                            $v=$stream.ReadByte()
                            if($v -lt 0 -or $header.Length -gt 8000){throw 'bad fixture request'}
                            $header+=[char]$v
                        }
                        if($header -notmatch '^GET /api/v1/datasets HTTP/'){throw 'unexpected request'}
                        if($stream.ReadByte() -ne -1){throw 'listing remained open'}
                        'closed'
                    }finally{$peer.Dispose()}
                }
                if($listener.Pending()){throw 'listing was retried'}
            }finally{$listener.Stop()}
        }
        try{
            $until=[DateTime]::UtcNow.AddSeconds(10)
            while(-not (Test-Path -LiteralPath $ready) -and [DateTime]::UtcNow -lt $until){Start-Sleep -Milliseconds 25}
            $b.provider.url='http://127.0.0.1:'+([IO.File]::ReadAllText($ready))+'/'
            $b.provider.credentialFile=Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json'
            Write-Utf8TextAtomic $b.provider.credentialFile '{"apiKey":"fixture"}'
            $script:ListingBudgets=[Collections.Generic.List[double]]::new()
            Mock Invoke-ItlMemoryHttp {
                param($Provider,$Method,$Path,$DeadlineUtc,$Raw)
                $script:ListingBudgets.Add(($DeadlineUtc-[DateTime]::UtcNow).TotalSeconds)
                & $NativeMemoryHttp $Provider $Method $Path -DeadlineUtc $DeadlineUtc -Raw:$Raw
            } -ParameterFilter {$Path -eq '/api/v1/datasets'}
            $trace=@{}
            $recall=Invoke-ItlMemoryRecall $b 'проектная заметка' -Trace $trace
            $recall.cards[0].source.dataId | Should -BeExactly $id
            $recall.coverage | Should -BeExactly 'partial'
            ($recall.coverageIssues|Where-Object scopeKind -EQ workspace).reason | Should -BeExactly 'discovery_deadline'
            $trace.stageMs.discovery | Should -BeLessThan 3000
            $watch=[Diagnostics.Stopwatch]::StartNew()
            $status=Invoke-ItlMemoryStatus $b
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 15
            @($status.destinations|ForEach-Object {$_.scopeKind}) | Should -Not -Contain workspace
            $status.serverCoverage | Should -Match '^partial: .*workspace=discovery_deadline'
            ($status.index|Where-Object level -EQ project).notes | Should -Contain 'Статус проектной заметки.'
            $null=$job|Wait-Job -Timeout 5
            @(Receive-Job $job -ErrorAction Stop) | Should -Be @('closed','closed')
            foreach($budget in $script:ListingBudgets){$budget | Should -BeLessOrEqual 2}
            Should -Invoke Invoke-ItlMemoryHttp -Times 2 -Exactly -ParameterFilter {$Path -eq '/api/v1/datasets'}
        }finally{$job|Stop-Job;$job|Remove-Job -Force}
    }

    It 'derives one host scope per machine and host name without elevation' {
        # The real unelevated read of this runner.
        & $NativeMachineGuid | Should -Match '^[0-9a-fA-F-]{36}$'
        $first=Get-ItlMemoryHostId
        $first | Should -Match '^[0-9a-f]{64}$'
        $b.identity.hostId | Should -BeExactly $first
        # Another Windows profile on the same machine has its own private home.
        $home1=$env:VIBECODING1C_MCP_LOCAL_HOME
        try{
            $env:VIBECODING1C_MCP_LOCAL_HOME=Join-Path $TestDrive ('Другой профиль '+[guid]::NewGuid().ToString('N'))
            $other=Get-ItlMemoryWorkspace (Join-Path $TestDrive 'Проект другого пользователя') 'ordinary-user'
        }finally{$env:VIBECODING1C_MCP_LOCAL_HOME=$home1}
        $other.hostId | Should -BeExactly $first
        $other.machineId | Should -Not -Be $b.identity.machineId
        $other.workplaceId | Should -Not -Be $b.identity.workplaceId
        # A cloned virtual machine keeps the GUID and differs by host name.
        Mock Get-ItlMemoryHostName {'CLONED-VM'}
        Get-ItlMemoryHostId | Should -Not -Be $first
        # No machine identifier: only the host scope is unavailable.
        Mock Get-ItlMemoryMachineGuid {''}
        Get-ItlMemoryHostId | Should -BeExactly ''
        $b.identity=Get-ItlMemoryWorkspace $b.projectRoot 'ordinary-user'
        $b.identity.hostId | Should -BeExactly ''
        @(Get-ItlMemoryPrivateScopes $b|ForEach-Object {$_.scopeKind}) | Should -Be @('taskCycle','workspace','workplace')
        @(Get-ItlMemoryScopes $b read).Count | Should -Be 6
    }
    It 'adopts an existing lazy dataset and rejects an ambiguous one without creating another' {
        $label=@(Get-ItlMemoryPrivateScopes $b|Where-Object scopeKind -EQ host)[0].label
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $unmap={
            $b.provider.datasets=@($b.provider.datasets|Where-Object label -CNE $label)
            $null=Update-ItlMemoryJson $path {param($old) $old.provider.datasets=@($old.provider.datasets|Where-Object label -CNE $label);if($old.Contains('datasetReservations')){$old.Remove('datasetReservations')};return $old}
        }
        $posts={@($script:Calls|Where-Object {$_.method -eq 'POST' -and $_.path -eq '/api/v1/datasets'}).Count}
        $deadline=[DateTime]::UtcNow.AddSeconds(60)
        # Another user of the same account created it: found by name and owner.
        & $unmap
        $script:NativeDatasets=@(@{name=$label;id=[guid]::NewGuid().ToString();ownerId='ordinary-user'},@{name=$label;id=[guid]::NewGuid().ToString();ownerId='foreign-owner'})
        (Resolve-ItlMemoryPrivateDataset $b $label $deadline).datasetId | Should -BeExactly $script:NativeDatasets[0].id
        & $posts | Should -Be 0
        @((Read-ItlMemoryJson $path).provider.datasets|Where-Object label -CEQ $label)[0].datasetId | Should -BeExactly $script:NativeDatasets[0].id
        # A reader never creates a dataset.
        & $unmap;$script:NativeDatasets=@()
        Resolve-ItlMemoryPrivateDataset $b $label $deadline -LookupOnly | Should -BeNullOrEmpty
        & $posts | Should -Be 0
        # A writer creates it once and confirms the single match.
        $created=Resolve-ItlMemoryPrivateDataset $b $label $deadline
        & $posts | Should -Be 1
        @($script:NativeDatasets).Count | Should -Be 1
        $created.datasetId | Should -BeExactly $script:NativeDatasets[0].id
        # Two matches after a creation: refused, and never created again.
        & $unmap;$script:NativeDatasets=@()
        Mock Invoke-ItlMemoryHttp {
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            $script:NativeDatasets=@(@{name=$Body.name;id=[guid]::NewGuid().ToString();ownerId='ordinary-user'},@{name=$Body.name;id=[guid]::NewGuid().ToString();ownerId='ordinary-user'})
            return @{status=200;body=$script:NativeDatasets[0]}
        } -ParameterFilter {$Path -eq '/api/v1/datasets' -and $Method -eq 'POST'}
        {Resolve-ItlMemoryPrivateDataset $b $label $deadline} | Should -Throw '*MEMORY_DATASET_AMBIGUOUS*'
        & $posts | Should -Be 2
        {Resolve-ItlMemoryPrivateDataset $b $label $deadline} | Should -Throw '*MEMORY_DATASET_AMBIGUOUS*'
        & $posts | Should -Be 2
        @((Read-ItlMemoryJson $path).provider.datasets|Where-Object label -CEQ $label).Count | Should -Be 0
    }
    It 'shows a host note to another project on the same machine' {
        $evidence=@(@{source='user';reference='chat 2026-11-11'})
        $hostDataset=Get-ScopeDataset $b host
        $script:NativeDatasets=@(@{name=$hostDataset.label;id=$hostDataset.datasetId;ownerId='ordinary-user'})
        $saved=Invoke-ItlMemoryRemember $b 'Платформа 8.3.27 установлена в D:\1cv8.' $hostDataset.label 'platform' @{} $evidence verified
        $saved.state | Should -Be durable
        $other=New-MemoryFixture -ProjectId 'other-customer' -KeepBackend -LazyShared
        $other.identity.hostId | Should -BeExactly $b.identity.hostId
        @(Get-ItlMemoryScopes $other read|ForEach-Object {$_.scopeKind}) | Should -Not -Contain host
        $status=Invoke-ItlMemoryStatus $other
        @($status.index|Where-Object level -EQ host)[0].notes | Should -Be @('Платформа 8.3.27 установлена в D: 1cv8.')
        @($status.destinations|Where-Object scopeKind -EQ host).Count | Should -Be 1
        Resolve-ItlMemoryDatasetName $other host | Should -BeExactly $hostDataset.label
        # recall of the other project reads the same host dataset.
        $fresh=New-MemoryFixture -ProjectId 'third-customer' -KeepBackend -LazyShared
        Mock Invoke-ItlMemoryHttp {
            param($Provider,$Method,$Path,$Body)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            @{status=200;body=@(@{text='fragment';dataset_id=$hostDataset.datasetId;metadata=@{data_id=$saved.dataId}})}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $recall=Invoke-ItlMemoryRecall $fresh 'платформа на этой машине'
        $recall.cards[0].noteId | Should -BeExactly platform
        @($script:Calls|Where-Object path -EQ '/api/v1/recall')[-1].body.dataset_ids | Should -Contain $hostDataset.datasetId
        @($script:Calls|Where-Object {$_.method -eq 'POST' -and $_.path -eq '/api/v1/datasets'}).Count | Should -Be 0
        (Get-ItlMemoryLevelLimits).host.standing | Should -Be 3
        (Get-ItlMemoryLevelLimits).host.index | Should -Be 10
    }
    It 'runs the session-start, write and journal paths under the strict mode of the real server' {
        # cognee-memory-mcp.ps1 sets StrictMode 2: there a missing key or a
        # member of $null throws, which ordinary in-process tests do not see.
        # The binding is the persisted record, as the server reads it.
        $evidence=@(@{source='user';reference='chat 2026-11-11';quote='Всегда применяй правило под строгим режимом.'})
        $path=Get-ItlMemoryPath binding $b.projectRoot
        $null=Update-ItlMemoryJson $path {param($current) $current.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}};return $current}
        $project=Get-ProjectDataset $b;$product=Get-ScopeDataset $b product
        $rule=Add-FixtureNote $project 'rule' 'Никогда не меняй режим на клиенте.' -Standing -Title 'Режим на клиенте'
        $null=Add-FixtureNote $project 'guess' 'Возможно, причина в индексе.' -Status candidate
        $null=Add-FixtureNote $project 'legacy' 'Заметка прежней версии.' -LegacyName
        $null=Add-FixtureNote $product 'area-ok' 'Особенность планирования.' -Area planning -Title 'Планирование'
        $null=Add-FixtureNote $product 'area-no' 'Особенность продаж.' -Area sales -Title 'Продажи'
        # A workspace dataset that another copy created, not yet adopted here.
        $workspace=Get-ScopeDataset $b workspace
        $script:NativeDatasets=@(@{name=$workspace.label;id=$workspace.datasetId;ownerId='ordinary-user'})
        $null=Update-ItlMemoryJson $path {param($current) $current.provider.datasets=@($current.provider.datasets|Where-Object scopeKind -NE workspace);return $current}
        $strict=& {
            Set-StrictMode -Version 2
            $live=Resolve-ItlMemoryLiveBinding (Read-ItlMemoryJson $path) (Read-ItlMemoryJson $path)
            $binding=$live.binding
            $status=Invoke-ItlMemoryStatus $binding
            $saved=Invoke-ItlMemoryRemember $binding 'Правило под строгим режимом.' 'itl_project_customer' 'strict-rule' @{} $evidence standing -Title 'Строгий режим'
            $moved=Invoke-ItlMemoryRemember $binding 'Правило под строгим режимом.' 'itl_project_customer' 'strict-rule' @{} $evidence verified -DataId $saved.dataId
            $draft=try{Invoke-ItlMemoryRemember $binding 'Черновик без назначения' '' 'strict-draft' -ContextHold}catch{$_.Exception.Message}
            $recall=Invoke-ItlMemoryRecall $binding 'строгий режим'
            Add-ItlMemoryUsage $binding remember 'strict-session' 'ok' $saved
            Add-ItlMemoryUsage $binding recall 'strict-session' 'MEMORY_RECORD_BUSY: kind=receipt; repeat the same operation'
            $discarded=Invoke-ItlMemoryRetire $binding '' 'strict-draft'
            $retired=Invoke-ItlMemoryRetire $binding 'itl_project_customer' 'strict-rule'
            @{status=$status;saved=$saved;moved=$moved;draft=$draft;recall=$recall;summary=(Get-ItlMemoryUsageSummary $binding);line=(Get-ItlMemoryUsageLine $binding.projectRoot);discarded=$discarded;retired=$retired;local=(Invoke-ItlMemoryStatus $binding -LocalOnly)}
        }
        $strict.status.serverCoverage | Should -BeExactly bounded
        $strict.status.standing[0].dataId | Should -BeExactly $rule
        @($strict.status.index|Where-Object level -EQ project)[0].notes | Should -Be @('Заметка прежней версии.','Возможно, причина в индексе. [candidate]')
        @($strict.status.index|Where-Object level -EQ product)[0].notes | Should -Be @('Планирование')
        # The adopted workspace of another copy is read, though not offered for writing.
        @($strict.status.destinations|ForEach-Object {$_.scopeKind}) | Should -Not -Contain workspace
        @($script:Calls|Where-Object path -EQ '/api/v1/recall')[-1].body.dataset_ids | Should -Contain $workspace.datasetId
        $strict.saved.state | Should -Be durable
        $strict.moved.operation | Should -Be updated
        $strict.draft | Should -Match '^MEMORY_CONTEXT_CHANGED'
        $strict.recall.coverage | Should -BeExactly bounded
        $strict.summary.saved | Should -Be 1
        $strict.summary.lastErrors[0] | Should -BeExactly 'MEMORY_RECORD_BUSY (receipt)'
        $strict.line | Should -Match 'recall: 1, remember: 1'
        $strict.discarded.state | Should -BeExactly 'discarded-unsent'
        $strict.retired.state | Should -BeExactly retired
        @($strict.local.destinations|ForEach-Object {$_.scopeKind}|Sort-Object) | Should -Be @('host','organization','project','taskCycle','workplace')
    }
    It 'journals each call without its text and summarizes the current cycle' {
        $evidence=@(@{source='user';reference='chat 2026-11-11'})
        $recall=Invoke-ItlMemoryRecall $b 'секретный запрос о клиенте'
        Add-ItlMemoryUsage $b recall 'session-1' 'ok' $recall
        $saved=Invoke-ItlMemoryRemember $b 'Факт для журнала.' 'itl_project_customer' 'journal' @{} $evidence verified
        Add-ItlMemoryUsage $b remember 'session-1' 'ok' $saved
        $updated=Invoke-ItlMemoryRemember $b 'Факт для журнала, уточнённый.' 'itl_project_customer' 'journal' @{} $evidence verified -DataId $saved.dataId
        $updated.operation | Should -Be updated
        Add-ItlMemoryUsage $b remember 'session-1' 'ok' $updated
        $trace=@{elapsedMs=900;stageMs=@{principal=20;discovery=30;search=800};failureStage='search';failureKind='transport'}
        Add-ItlMemoryUsage $b recall 'session-2' 'MEMORY_SOURCE_UNAVAILABLE: no current authorized original; do not use a cached fragment.' -Trace $trace
        Add-ItlMemoryUsage $b memory_status 'session-2' 'MEMORY_RECORD_INVALID: kind=pending; the record is not valid UTF-8 JSON.'
        Add-ItlMemoryUsage $b retire_note 'session-2' 'ok' (Invoke-ItlMemoryRetire $b 'itl_project_customer' 'journal')
        $path=Get-ItlMemoryPath usage $b.identity.workspaceId
        [IO.File]::ReadAllText($path,[Text.Encoding]::UTF8) | Should -Not -Match 'секретный|клиенте|Факт для журнала'
        $journal=Read-ItlMemoryJson $path
        @($journal.entries).Count | Should -Be 6
        $journal.entries[0].tool | Should -BeExactly recall
        $journal.entries[0].session | Should -BeExactly 'session-1'
        $journal.entries[0].cycleId | Should -BeExactly $b.cycleId
        $journal.entries[0].cards | Should -Be 0
        $journal.entries[1].scopeKind | Should -BeExactly project
        $journal.entries[2].scopeKind | Should -BeExactly project
        $journal.entries[0].Contains('elapsedMs') | Should -BeFalse
        $journal.entries[3].elapsedMs | Should -Be 900
        $journal.entries[3].stageMs.search | Should -Be 800
        $journal.entries[3].failureStage | Should -BeExactly search
        $journal.entries[3].readOutcome | Should -BeExactly failed
        $journal.entries[3].outcome | Should -BeExactly 'MEMORY_SOURCE_UNAVAILABLE'
        $journal.entries[4].outcome | Should -BeExactly 'MEMORY_RECORD_INVALID'
        $journal.entries[4].recordKind | Should -BeExactly pending
        $summary=Get-ItlMemoryUsageSummary $b
        $summary.recall | Should -Be 2
        $summary.remember | Should -Be 2
        $summary.saved | Should -Be 1
        $summary.updated | Should -Be 1
        $summary.retired | Should -Be 1
        $summary.errors | Should -Be 2
        $summary.sessions | Should -Be 2
        $summary.lastErrors[-1] | Should -BeExactly 'MEMORY_RECORD_INVALID (pending)'
        # vibecoding1c-mcp-status shows the same summary.
        (Invoke-ItlMemorySetup status).usage.recall | Should -Be 2
        # Another task cycle starts from zero; the journal keeps 200 entries.
        $nextCycle=ConvertTo-ItlCatalogCanonicalValue $b;$nextCycle.cycleId='next-cycle'
        $null=Update-ItlMemoryJson $path {param($old) $old.entries=@($old.entries)+@(1..197|ForEach-Object {[ordered]@{at='2026-11-11T10:00:00Z';tool='recall';session='session-3';cycleId='next-cycle';outcome='ok';cards=0}});return $old}
        foreach($number in 1..3){Add-ItlMemoryUsage $nextCycle recall 'session-3' 'ok' @{cards=@()}}
        $bounded=@((Read-ItlMemoryJson $path).entries)
        $bounded.Count | Should -Be 200
        # The oldest entries leave first: six of the first cycle, then 197+3.
        @($bounded|Where-Object {$_.cycleId -ceq $b.cycleId}).Count | Should -Be 0
        (Get-ItlMemoryUsageSummary $nextCycle).recall | Should -Be 200
        (Get-ItlMemoryUsageSummary $nextCycle).remember | Should -Be 0
        # A journal that cannot be written never changes the call.
        Remove-Item -LiteralPath $path
        [void][IO.Directory]::CreateDirectory($path)
        {Add-ItlMemoryUsage $b recall 'session-4' 'ok' $recall} | Should -Not -Throw
    }
    It 'prints an informational memory line after a check only while memory is enabled' {
        Mock Write-Host {}
        Write-DevBranchMemoryUsageNote
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter {[string]$Object -match 'recall: 0, remember: 0'}
        Should -Invoke Write-Host -Times 1 -Exactly
        # A damaged journal never fails or blocks the check.
        $usagePath=Get-ItlMemoryPath usage $b.identity.workspaceId
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $usagePath))
        [IO.File]::WriteAllText($usagePath,'{ broken')
        {Write-DevBranchMemoryUsageNote} | Should -Not -Throw
        Remove-Item -LiteralPath $usagePath
        Mock Write-Vibecoding1cMcpClientConfig {}
        $null=Invoke-ItlMemorySetup disable -Client cursor
        Write-DevBranchMemoryUsageNote
        Should -Invoke Write-Host -Times 1 -Exactly
        # The check prints it only after its own successful report.
        $lifecycle=[IO.File]::ReadAllText((Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.lifecycle.ps1'),[Text.Encoding]::UTF8)
        # The note follows the successful report directly and appears once.
        $lifecycle | Should -Match 'Write-DevBranchVerificationRunUserReport -State \$verifiedState -PlatformPreparation \$platformPreparation -Verification \$verification\r?\n\s+Write-DevBranchMemoryUsageNote\r?\n'
        ([regex]::Matches($lifecycle,'(?m)^\s+Write-DevBranchMemoryUsageNote\s*$')).Count | Should -Be 1
    }
    It 'refuses a note longer than 600 characters and keeps its source for a shortened retry' {
        $evidence=@(@{source='user';reference='chat 2026-11-15'})
        $long='Правило. '+('Подробность прогона и проверки. '*30)
        $long.Length | Should -BeGreaterThan 600
        {Invoke-ItlMemoryRemember $b $long 'itl_project_customer' 'long-note' @{} $evidence verified} | Should -Throw '*MEMORY_NOTE_TOO_LONG*note_id=long-note*'
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 0
        @((Invoke-ItlMemoryStatus $b -NoteId 'long-note' -LocalOnly).pending|ForEach-Object {$_.noteId}) | Should -Contain 'long-note'
        $short=Invoke-ItlMemoryRemember $b 'Правило: короткая формулировка с условиями.' 'itl_project_customer' 'long-note' @{} $evidence verified
        $short.state | Should -BeExactly durable
        @($script:Calls|Where-Object path -EQ '/api/v1/remember').Count | Should -Be 1
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending|Where-Object noteId -EQ 'long-note').Count | Should -Be 0
        # A note stored before the limit is still read.
        $null=Add-FixtureNote (Get-ProjectDataset $b) 'old-long' $long
        Mock-IndexedFixtureNotes
        @((Invoke-ItlMemoryRecall $b 'правило').cards|ForEach-Object {$_.noteId}) | Should -Contain 'old-long'
    }
    It 'keeps prose applicability pending and lets another copy recall the corrected incident' {
        $dataset=Get-ScopeDataset $b organization
        $code='REPOSITORY_TRANSFER_EMPTY_COMPARISON'
        $invalid=@{conditions='repository-transfer prepare, workflow develop@47493c6, платформа 8.3.27';incidentKey="$code@repository-transfer";incidentGeneration=1}
        $evidence=@(@{source='test';reference='observed repository comparison'})
        $fact="${code}: проверять кандидатов переноса при пустом сравнении."
        $noteId=Get-ItlCatalogHash @($b.identity.workspaceId,$b.context.projectId,$fact)
        {Invoke-ItlMemoryRemember $b $fact $dataset.label '' $invalid $evidence verified} |
            Should -Throw "*MEMORY_CONDITION_UNKNOWN*note_id=$noteId*"
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly
        $pending=Invoke-ItlMemoryStatus $b -NoteId $noteId -LocalOnly
        @($pending.pending|ForEach-Object {$_.noteId}) | Should -Contain $noteId

        # A legacy original passed earlier writers and still has an exact ID.
        $old=Add-FixtureNote $dataset 'legacy-incident' $fact
        $legacy=ConvertTo-ItlCatalogCanonicalValue ($script:Originals[$old]|ConvertFrom-Json)
        $legacy.applicability=$invalid
        $script:Originals[$old]=ConvertTo-Json -InputObject $legacy -Depth 20 -Compress
        $reader=New-MemoryFixture -KeepBackend
        # The reproducer reads from the installed generation that still needed
        # the workaround. An independent queued fix can advance the source registry.
        $registryPath=Join-Path $reader.projectRoot '.agents/skills/1c-workflow/references/known-defects.json'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $registryPath))
        $fixed=@{incidentKey="$code@repository-transfer";generation=1;affects=@('develop','master');fixedIn='fixture baseline'}
        Write-Utf8TextAtomic $registryPath (ConvertTo-Json -InputObject @{entries=@($fixed)} -Depth 5)
        Mock-IndexedFixtureNotes
        $trace=@{}
        $before=Invoke-ItlMemoryRecall $reader $code @($dataset.label) -Trace $trace
        @($before.cards).Count | Should -Be 0
        $before.coverage | Should -BeExactly partial
        $before.coverageIssues[0].reason | Should -BeExactly note_applicability_unresolved
        $trace.coverageIssues[0].count | Should -Be 1
        (Invoke-ItlMemoryStatus $reader -DatasetName $dataset.label -DataId $old).applicable | Should -BeFalse

        $corrected=Invoke-ItlMemoryRemember $b "${fact} Условие: prepare, платформа 8.3.27." $dataset.label $noteId @{incidentKey="$code@repository-transfer";incidentGeneration=1} $evidence verified
        $corrected.state | Should -BeExactly durable
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        $after=Invoke-ItlMemoryRecall $reader $code @($dataset.label)
        @($after.cards|ForEach-Object {$_.source.dataId}) | Should -Be @($corrected.dataId)
        Should -Invoke Invoke-ItlMemoryHttp -ParameterFilter {$Path -eq '/api/v1/remember'} -Times 1 -Exactly

        $fixed.generation=2
        Write-Utf8TextAtomic $registryPath (ConvertTo-Json -InputObject @{entries=@($fixed)} -Depth 5)
        @((Invoke-ItlMemoryRecall $reader $code @($dataset.label)).cards).Count | Should -Be 0
    }
    It 'admits recognized conditions even when the writer does not satisfy them' {
        $b.context.knowledgeContext.conditionValues=@{localCondition=$false}
        $b.memoryProjection.snapshot.relations.knowledgeAreas=@{planning=@{conditions=@('catalogCondition')}}
        $evidence=@(@{source='test';reference='condition declared for another target'})
        $organization=Get-ScopeDataset $b organization
        $saved=Invoke-ItlMemoryRemember $b 'Только при двух проверяемых условиях.' $organization.label 'conditional' @{conditions=@('localCondition','catalogCondition')} $evidence verified
        $saved.state | Should -BeExactly durable
        Mock-IndexedFixtureNotes
        $filtered=Invoke-ItlMemoryRecall $b 'проверяемые условия' @($organization.label)
        $filtered.coverageIssues[0].reason | Should -BeExactly note_inapplicable
        $b.context.knowledgeContext.conditionValues=@{localCondition=$true;catalogCondition=$true}
        (Invoke-ItlMemoryRecall $b 'проверяемые условия' @($organization.label)).cards[0].noteId | Should -BeExactly conditional
    }
    It 'keeps a project write in the project unless one confirmed product home is proven' {
        $evidence=@(@{source='user';reference='chat 2026-11-15'})
        $project=Get-ProjectDataset $b;$product=Get-ScopeDataset $b product
        $b.context.knowledgeContext.knowledgeAreas=@(
            @{areaId='planning';status='applicable';memoryHomeProductId='corp'},
            @{areaId='shared';status='applicable';memoryHomeProductId='corp'},
            @{areaId='shared';status='applicable';memoryHomeProductId='prof'},
            @{areaId='sales';status='not-applicable';memoryHomeProductId='corp'})
        # The fixture project is customized.
        (Invoke-ItlMemoryRemember $b 'Факт доработки.' $project.label 'r1' @{knowledgeArea='planning'} $evidence verified).routeReason | Should -BeExactly 'customization-unproven'
        (Invoke-ItlMemoryRemember $b 'Гипотеза о планировании.' $project.label 'r2' @{knowledgeArea='planning'} @() candidate).routeReason | Should -BeExactly 'candidate'
        (Invoke-ItlMemoryRemember $b 'Факт о продажах.' $project.label 'r3' @{knowledgeArea='sales'} $evidence verified).routeReason | Should -BeExactly 'area-not-applicable'
        (Invoke-ItlMemoryRemember $b 'Факт двух продуктов.' $project.label 'r4' @{knowledgeArea='shared'} $evidence verified).routeReason | Should -BeExactly 'ambiguous-home'
        $b.context.projectContext.customized=$false
        (Invoke-ItlMemoryRemember $b 'Проектная заметка.' $project.label 'r5' @{} $evidence verified).routeReason | Should -BeExactly 'no-area'
        # An existing project note stays where it is, even with an area.
        $again=Invoke-ItlMemoryRemember $b 'Проектная заметка, уточнённая.' $project.label 'r5' @{knowledgeArea='planning'} $evidence verified
        $again.routeReason | Should -BeExactly 'existing-note'
        $again.routedTo | Should -BeExactly $project.label
        $again.operation | Should -BeExactly updated
        $routed=Invoke-ItlMemoryRemember $b 'Поведение продукта.' $project.label 'r6' @{knowledgeArea='planning'} $evidence verified
        $routed.routeReason | Should -BeExactly 'product-home'
        $routed.routedTo | Should -BeExactly $product.label
        @($script:DocDatasets.Keys|Where-Object {$script:DocDatasets[$_] -ceq $product.datasetId}).Count | Should -Be 1
        @($script:DocDatasets.Keys|Where-Object {$script:DocDatasets[$_] -ceq $project.datasetId}).Count | Should -Be 5
        # An explicit product label keeps its own customization rule.
        $b.context.projectContext.customized=$true
        {Invoke-ItlMemoryRemember $b 'Явно в продукт.' $product.label 'r7' @{knowledgeArea='planning'} $evidence verified} | Should -Throw '*MEMORY_PROJECT_CANDIDATE*'
    }
    It 'updates and retires a routed product original by full ID from a sibling copy' {
        $reader=New-MemoryFixture -KeepBackend
        $project=Get-ProjectDataset $b
        $product=Get-ScopeDataset $b product
        foreach($copy in @($b,$reader)){
            $copy.context.projectContext.customized=$false
            $copy.context.knowledgeContext.knowledgeAreas=@(@{areaId='planning';status='applicable';memoryHomeProductId='corp'})
            $copy.memoryProjection.knowledgeAreas=@{planning=@{availableIn=@('prof');memoryHomeProductId='corp'}}
        }
        $proof=@(@{source='test';reference='PM5 closing a reused form'})
        $saved=Invoke-ItlMemoryRemember $b 'Первоначальное правило.' $project.label 'close-form' @{knowledgeArea='planning'} $proof verified
        $saved.routedTo | Should -BeExactly $product.label
        $updated=Invoke-ItlMemoryRemember $reader 'Проверенная поправка.' $project.label $saved.noteId @{} $proof verified -DataId $saved.dataId
        $updated.operation | Should -BeExactly updated
        $updated.dataId | Should -BeExactly $saved.dataId
        $updated.routedTo | Should -BeExactly $product.label
        $updated.scopeKind | Should -BeExactly product
        $script:Originals.Count | Should -Be 1
        Mock-IndexedFixtureNotes
        $found=Invoke-ItlMemoryRecall $b 'поправка'
        $found.cards[0].fact | Should -BeExactly 'Проверенная поправка.'
        $found.cards[0].applicability.knowledgeArea | Should -BeExactly planning
        $found.cards[0].source.dataset | Should -BeExactly $product.label
        {Invoke-ItlMemoryRemember $reader 'Duplicate' $project.label $saved.noteId @{} $proof verified} | Should -Throw '*MEMORY_EXACT_SOURCE_REQUIRED*'
        (Invoke-ItlMemoryRetire $reader $project.label $saved.noteId -DataId $saved.dataId).state | Should -BeExactly retired
        $script:Originals.Count | Should -Be 0
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/remember'}
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Method -eq 'PATCH'}
    }
    It 'retries a rejected exact correction through the logical alias without creating a project note' {
        $product=Get-ScopeDataset $b product
        $project=Get-ProjectDataset $b
        $b.context.projectContext.customized=$false
        $b.context.knowledgeContext.knowledgeAreas=@(@{areaId='planning';status='applicable';memoryHomeProductId='corp'})
        $id=Add-FixtureNote $product 'rejected-edit' 'Старая версия.' -Area planning
        $argsForEdit=@{Binding=$b;DatasetName=$project.label;Data='Новая версия.';NoteId='rejected-edit';DataId=$id;Status='verified';Evidence=@(@{source='test'})}
        $script:denyExact=$true
        Mock Invoke-ItlMemoryHttp { @{status=403;body=@{}} } -ParameterFilter {$Method -eq 'PATCH' -and $script:denyExact}
        (Invoke-ItlMemoryRemember @argsForEdit).state | Should -BeExactly rejected
        $pending=(Invoke-ItlMemoryStatus $b -NoteId 'rejected-edit' -LocalOnly).pending[0]
        $pending.datasetName | Should -BeExactly $product.label
        $pending.dataId | Should -BeExactly $id
        $pending.sent | Should -BeTrue
        $script:denyExact=$false
        $done=Invoke-ItlMemoryRemember @argsForEdit
        $done.operation | Should -BeExactly updated
        $done.dataId | Should -BeExactly $id
        @((Invoke-ItlMemoryStatus $b -LocalOnly).pending).Count | Should -Be 0
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly -ParameterFilter {$Path -eq '/api/v1/remember'}
    }
    It 'retains the exact target before checking the source and refuses a create on retry' {
        $dataset=Get-ProjectDataset $b
        $native=Add-FixtureNote $dataset 'long-original-id' 'Старая рекомендация.'
        $proof=@(@{source='test';reference='F9'})
        {Invoke-ItlMemoryRemember $b 'Поправка.' $dataset.label 'long' @{} $proof verified -DataId $native} | Should -Throw '*MEMORY_NOTE_ID_MISMATCH*'
        $draft=(Invoke-ItlMemoryStatus $b -NoteId 'long' -LocalOnly).pending[0]
        $draft.sent | Should -BeFalse
        $draft.dataId | Should -BeExactly $native
        {Invoke-ItlMemoryRemember $b 'Поправка.' $dataset.label 'long' @{} $proof verified} | Should -Throw '*MEMORY_EXACT_SOURCE_REQUIRED*data_id=*'
        (Invoke-ItlMemoryRetire $b '' 'long').state | Should -BeExactly 'discarded-unsent'
        $repaired=Invoke-ItlMemoryRemember $b 'Поправка.' $dataset.label 'long-original-id' @{} $proof verified -DataId $native
        $repaired.operation | Should -BeExactly updated
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly -ParameterFilter {$Path -eq '/api/v1/remember'}
    }
    It 'requires write admission and the stored knowledge area for a precise product correction' {
        $product=Get-ScopeDataset $b product
        $project=Get-ProjectDataset $b
        $b.context.knowledgeContext.knowledgeAreas=@(@{areaId='planning';status='applicable';memoryHomeProductId='corp'})
        $native=Add-FixtureNote $product 'shared-note' 'Старый факт.' -Area planning
        $proof=@(@{source='test'})
        {Invoke-ItlMemoryRemember $b 'Новый факт.' $project.label 'shared-note' @{knowledgeArea='wrong'} $proof verified -DataId $native} | Should -Throw '*MEMORY_AREA_MISMATCH*'
        {Invoke-ItlMemoryRemember $b 'Новый факт.' $project.label 'shared-note' @{} $proof verified -DataId $native} | Should -Throw '*MEMORY_PROJECT_CANDIDATE*'
        $product.permissions=@('read')
        {Invoke-ItlMemoryRetire $b $project.label 'shared-note' -DataId $native} | Should -Throw '*MEMORY_DESTINATION_REQUIRED*'
        $product.permissions=@('read','write')
        (Invoke-ItlMemoryRetire $b $product.label 'shared-note' -DataId $native).state | Should -BeExactly retired
        Should -Invoke Invoke-ItlMemoryHttp -Times 0 -Exactly -ParameterFilter {$Method -eq 'PATCH'}
        Should -Invoke Invoke-ItlMemoryHttp -Times 1 -Exactly -ParameterFilter {$Path -eq '/api/v1/forget'}
    }
    It 'uses calibrated distance within a round and budgets distinct originals' {
        $b.provider.profile='cognee-qwen4096-v1'
        $project=Get-ProjectDataset $b
        $org=Get-ScopeDataset $b organization
        $one=Add-FixtureNote $project 'first' 'Тема проекта.'
        $two=Add-FixtureNote $org 'closest' 'Самое близкое правило.'
        $third=Add-FixtureNote $project 'third' 'Дополнение.'
        $script:AuditChunks=@(@{dataset_id=$project.datasetId;score=0.36;metadata=@{data_id=$one}})*24
        $script:AuditChunks+=@(@{dataset_id=$project.datasetId;score=0.37;metadata=@{data_id=$third}},@{dataset_id=$org.datasetId;score=0.19;metadata=@{data_id=$two}})
        Mock Invoke-ItlMemoryHttp { @{status=200;body=$script:AuditChunks} } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $found=Invoke-ItlMemoryRecall $b 'проверка запроса'
        @($found.cards|ForEach-Object {$_.noteId}) | Should -Be @('closest','first','third')
        $found.sourceLookups | Should -Be 3
        $chunks=@(@{text='Обход ITL: Дефект ITL_CLIENT_CODE_COMPLETION_UNKNOWN'},@{text='Обход ITL: Дефект ITL_CLIENT_CODE_COMPLETION_UNKNOWN_EXTRA'},@{text='Дефект ITL, обход другой ошибки'})
        $filtered=Select-ItlMemoryRelevantChunks $chunks 'Обход Дефект ITL ITL_CLIENT_CODE_COMPLETION_UNKNOWN' CHUNKS_LEXICAL
        $filtered.chunks.Count | Should -Be 1
        $filtered.chunks[0].text | Should -BeExactly $chunks[0].text
        # A query with multiple incident codes has no unique code to privilege.
        $pair=Select-ItlMemoryRelevantChunks $chunks 'ITL_CLIENT_CODE_COMPLETION_UNKNOWN ITL_CLIENT_CODE_COMPLETION_UNKNOWN_EXTRA' CHUNKS_LEXICAL
        $pair.chunks.Count | Should -Be 2
    }
    It 'counts distinct agent-reported applications separately from returned cards' {
        $id=[guid]::NewGuid().ToString()
        $recent=[ordered]@{}
        $recent[$id]=$false
        {Register-ItlMemoryApplication $recent @($id,'unknown')} | Should -Throw '*MEMORY_ARGUMENT_INVALID*'
        $recent[$id] | Should -BeFalse
        $result=Register-ItlMemoryApplication $recent @($id,$id)
        $result.applied | Should -Be 1
        (Register-ItlMemoryApplication $recent @($id)).applied | Should -Be 0
        Add-ItlMemoryUsage $b memory_status fixture ok $result
        (Get-ItlMemoryUsageSummary $b).reportedApplications | Should -Be 1
        [IO.File]::ReadAllText((Get-ItlMemoryPath usage $b.identity.workspaceId)) | Should -Not -Match $id
    }
    It 'drops chunks above the calibrated distance inside each group and reports truncation apart from partial coverage' {
        $contract=Read-ItlMemoryJson (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
        $qwen=@(@($contract.additionalQualifiedProfiles)|Where-Object {$_.profile -eq 'cognee-qwen4096-v1'})[0]
        $qwen.recallRelevance.CHUNKS.max | Should -Be 0.4
        $b.provider.profile=$qwen.profile
        $project=Get-ProjectDataset $b;$organization=Get-ScopeDataset $b organization
        $near=Add-FixtureNote $project 'near' 'Сохранение версии плана.'
        $far=Add-FixtureNote $organization 'far' 'Посторонняя тема.'
        $alsoNear=Add-FixtureNote $organization 'also-near' 'Копия плана.'
        $script:ScoredChunks=@(
            @{text='a';score=0.21;dataset_id=$project.datasetId;metadata=@{data_id=$near}},
            @{text='b';score=0.62;dataset_id=$organization.datasetId;metadata=@{data_id=$far}},
            @{text='c';score=0.33;dataset_id=$organization.datasetId;metadata=@{data_id=$alsoNear}})
        Mock Invoke-ItlMemoryHttp {param($Provider,$Method,$Path,$Body)
            $script:Calls.Add(@{method=$Method;path=$Path;body=$Body})
            @{status=200;body=@($script:ScoredChunks)}
        } -ParameterFilter {$Path -eq '/api/v1/recall'}
        $recall=Invoke-ItlMemoryRecall $b 'план'
        @($recall.cards|ForEach-Object {$_.noteId}|Sort-Object) | Should -Be @('also-near','near')
        $recall.belowThreshold | Should -Be 1
        $recall.coverage | Should -BeExactly bounded
        $one=Invoke-ItlMemoryRecall $b 'план' -TopK 1
        @($one.cards).Count | Should -Be 1
        $one.coverage | Should -BeExactly bounded
        $one.truncated | Should -BeTrue
        $script:ScoredChunks=@(@{text='b';score=0.62;dataset_id=$organization.datasetId;metadata=@{data_id=$far}})
        $none=Invoke-ItlMemoryRecall $b 'план'
        @($none.cards).Count | Should -Be 0
        $none.coverage | Should -BeExactly bounded
        $none.continuation | Should -Match 'not proof of absence'
        # A profile without a calibrated distance drops nothing.
        $b.provider.profile=$contract.profile
        @((Invoke-ItlMemoryRecall $b 'план').cards).Count | Should -Be 1
        # Lexical search keeps a chunk only when enough query terms are present.
        $script:ScoredChunks=@(
            @{text='ОшибкаЗаписи в модуле РегистрСведений';score=0;dataset_id=$project.datasetId;metadata=@{data_id=$near}},
            @{text='Посторонний текст';score=0;dataset_id=$organization.datasetId;metadata=@{data_id=$far}})
        $lexical=Invoke-ItlMemoryRecall $b 'ОшибкаЗаписи РегистрСведений' -SearchType CHUNKS_LEXICAL
        @($lexical.cards|ForEach-Object {$_.noteId}) | Should -Be @('near')
        $lexical.belowThreshold | Should -Be 1
    }
    It 'lists the titles of this cycle notes in the check line from local sources only' {
        $evidence=@(@{source='user';reference='chat 2026-11-15'})
        foreach($n in 1..11){$null=Invoke-ItlMemoryRemember $b "Правило номер $n." 'itl_project_customer' "cycle-$n" @{} $evidence verified -Title "Заголовок $n"}
        $script:Calls.Clear()
        $line=Get-ItlMemoryUsageLine $b.projectRoot
        $line | Should -Match 'Notes this cycle \(review before completion\): \[project\] Заголовок'
        ([regex]::Matches($line,'\[project\]')).Count | Should -Be 8
        $line | Should -Match 'and 3 more\.$'
        $script:Calls.Count | Should -Be 0
        # A note retired in this cycle is no longer offered for review.
        (Invoke-ItlMemoryRetire $b 'itl_project_customer' 'cycle-11').state | Should -Be 'retired'
        $line=Get-ItlMemoryUsageLine $b.projectRoot
        $line | Should -Not -Match 'Заголовок 11'
        ([regex]::Matches($line,'\[project\]')).Count | Should -Be 8
        $line | Should -Match 'and 2 more\.$'
        # An unreadable source is skipped without failing the check.
        $directory=Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $b.identity.workspaceId
        [IO.File]::WriteAllText((Join-Path $directory 'broken.json'),'{ broken')
        {Get-ItlMemoryUsageLine $b.projectRoot} | Should -Not -Throw
        ([regex]::Matches((Get-ItlMemoryUsageLine $b.projectRoot),'\[project\]')).Count | Should -Be 8
    }
}
