Describe 'Pinned catalog apply uses the common MCP writer and its physical proofs' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $RepoRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $HelperPath=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        $RuntimePath=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.product-project-runtime.ps1'
        function Remove-RecordChecksum {
            # The format written before the whole-record checksum existed.
            param([string]$Kind)
            $path=Get-ItlProductProjectPath $Kind
            $text=[regex]::Replace((Read-Utf8Text $path),'\A\{\s*"recordHash":\s*"[a-f0-9]{64}",','{')
            $text|Should -Not -Match 'recordHash'
            Write-Utf8TextAtomic $path $text
        }
        function New-StartupCatalogFixture {
            return @{catalogRevision=('a'*40);inputGitObjectIds=@{};catalog=@{schemaVersion=1;products=@(@{productId='corp';name='Corp';baseConfigurationVersion='PM5';roles=@{code=@{mode='own';sourceId='corp-code'}}});projects=@(@{projectId='fixture';productId='corp';name='Fixture'});profiles=@();sources=@(@{sourceId='corp-code';role='code';namespace='native-code';endpoint=@{hostId='a';serverId='code';configId='corp'}});instances=@()};relations=@{schemaVersion=1;relations=@();knowledgeAreas=@{}};registry=@{schemaVersion=2;hosts=@(@{hostId='a';configurations=@(@{id='corp'});servers=@(@{id='code';scope='project';family='vibecoding1c';configId='corp';url='https://source.invalid/mcp'})})}}
        }
    }
    BeforeEach {
        $caseClient=if(Get-Variable Client -ErrorAction SilentlyContinue){$Client}else{''}
        $root=Join-Path $TestDrive ('Локальный проект '+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c'))
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'),'{"aiRules":{"tools":["codex","claude-code"]}}',[Text.UTF8Encoding]::new($false))
        . $HelperPath -ProjectRoot $root -Action help *> $null
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.product-catalog.ps1')
        . $RuntimePath
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.product-project-context.ps1')
        $Client=$caseClient
        $context=@{projectId='fixture';productId='corp';catalogRevision=('a'*40);settingsHash='settings-a';knowledgeHash='knowledge-a'}
        $requests=@(
            @{client='codex';owner='vibecoding1c';endpoints=@(@{name='code';url='https://new.invalid'})},
            @{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://new.invalid'})})
        $LowLevelWriter=${function:Write-ItlClientMcpEndpoints}
        $AtomicWriter=${function:Write-Utf8TextAtomic}
        $OwnerWriter=${function:Write-ItlManagedMcpState}
    }
    It 'applies and restores remote and Unicode stdio endpoints through <Client>' -ForEach @(
        @{Client='codex'},@{Client='claude-code'},@{Client='opencode'},@{Client='kilocode'},@{Client='cursor'},@{Client='kimi'},@{Client='qwen'},@{Client='command-code'},@{Client='cline'},@{Client='zcode'},@{Client='mimocode'},@{Client='pi'}) {
        $old=@(@{client=$Client;owner='vibecoding1c';endpoints=@(@{name='retired';transport='stdio';command='C:\Инструменты с пробелом\tool.exe';args=@('Аргумент с пробелом');env=@{TEXT='Кириллица'};toolTimeoutSeconds=35},@{name='code';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        $before=Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries $Client) @('code','retired')
        $result=Invoke-ItlProductProjectClientApply $context @(@{client=$Client;owner='vibecoding1c';endpoints=@(@{name='code';url='https://new.invalid'},@{name='added';url='https://added.invalid'})})
        $result.status | Should -Be configured
        $result.activeClientContext | Should -Be unverified
        (Read-ItlProductProjectRecord applied).catalogRevision | Should -Be ('a'*40)
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be restored
        (Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries $Client) @('code','retired')) | Should -BeExactly $before
        (Read-ItlClientMcpEntries $Client).Contains('added') | Should -BeFalse
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
    }
    It 'creates the native optional MCP configuration for <Client>' -ForEach @(
        @{Client='codex';Field='enabled';Expected=$false},@{Client='kilocode';Field='enabled';Expected=$false},
        @{Client='opencode';Field='enabled';Expected=$false},@{Client='mimocode';Field='enabled';Expected=$false},
        @{Client='kimi';Field='enabled';Expected=$false},@{Client='zcode';Field='enabled';Expected=$false},
        @{Client='command-code';Field='enabled';Expected=$false},@{Client='cline';Field='disabled';Expected=$true},
        @{Client='pi';Field='lifecycle';Expected='lazy'},@{Client='qwen';Field='httpUrl';Expected='https://comparison.invalid/mcp'},
        @{Client='claude-code';Field='url';Expected='https://comparison.invalid/mcp'},@{Client='cursor';Field='url';Expected='https://comparison.invalid/mcp'}) {
        $name = 'itl-ref-pm4-corp-code-0123456789ab'
        $endpoints = @{allEndpoints=@(@{name='code';url='https://project.invalid/mcp'});referenceIntents=@(@{name=$name;url='https://comparison.invalid/mcp'})}
        $requests = @(Write-Vibecoding1cMcpClientConfig -Clients @($Client) -EndpointSet $endpoints -ReturnRequests -UsePinnedCatalog)
        $null = Invoke-ItlProductProjectClientApply $context $requests
        $entries = Read-ItlClientMcpEntries $Client
        $entries[$name][$Field] | Should -Be $Expected
        $entries.Contains('code') | Should -BeTrue
        if ($Client -eq 'claude-code') {
            $settings = Read-Utf8Text (Join-Path $root '.claude/settings.local.json') | ConvertFrom-Json
            $settings.disabledMcpjsonServers | Should -Contain $name
            $settings.enabledMcpjsonServers | Should -Not -Contain $name
            $settings.enabledMcpjsonServers | Should -Contain 'code'
        }
        if ($Client -eq 'qwen') {
            $settings = Read-Utf8Text (Join-Path $root '.qwen/settings.json') | ConvertFrom-Json
            $settings.mcp.excluded | Should -Contain $name
            $settings.mcp.excluded | Should -Not -Contain 'code'
        }
    }
    It 'keeps an enabled optional Codex entry while updating its registry address and leaves colliding user entries alone' {
        $name = 'itl-ref-pm4-corp-code-0123456789ab'
        $collision = 'itl-ref-unf-code-123456789abc'
        $path = Join-Path $root '.codex/config.toml'
        Write-Utf8TextAtomic $path "[mcp_servers.$collision]`nurl = 'https://user.invalid/mcp'`nenabled = true`n"
        $endpoint = @{name=$name;url='https://original.invalid/mcp';enabled=$false}
        $requests = @(@{client='codex';owner='vibecoding1c';endpoints=@($endpoint,@{name=$collision;url='https://comparison.invalid/mcp';enabled=$false})})
        $null = Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('enabled = false','enabled = true'))
        $endpoint.url = 'https://updated.invalid/mcp'
        $null = Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges
        $entries = Read-ItlClientMcpEntries codex
        $entries[$name].url | Should -BeExactly 'https://updated.invalid/mcp'
        $entries[$name].enabled | Should -BeTrue
        $entries[$collision].url | Should -BeExactly 'https://user.invalid/mcp'
    }
    It 'renames an owned binding and retains its inline switch through <Client>' -ForEach @(
        @{Client='codex';Field='enabled';Before='enabled = false';After='enabled = true';Expected=$true},
        @{Client='opencode';Field='enabled';Before='"enabled":\s*false';After='"enabled": true';Expected=$true},
        @{Client='cline';Field='disabled';Before='"disabled":\s*true';After='"disabled": false';Expected=$false}) {
        $old = 'itl-ref-erppm4-code-5d0570e00cf6'
        $new = 'itl-ref-pm4-corp-code-5d0570e00cf6'
        $newBinding = 'itl-ref-pm4-corp-code-abcde1234567'
        $initial = @(@{client=$Client;owner='vibecoding1c';endpoints=@(@{name=$old;url='https://old.invalid/mcp';enabled=$false})})
        $path = @(Write-ItlClientMcpEndpointSet $initial)[0]
        $text = Read-Utf8Text $path
        $text | Should -Match $Before
        $text = $text -replace $Before,$After
        if ($Client -eq 'codex') {
            $text = $text.Replace('# <<< vibecoding1c-mcp vibecoding1c', "[mcp_servers.`"$old`".http_headers]`nUserHeader = `"retained`"`n# <<< vibecoding1c-mcp vibecoding1c")
        }
        Write-Utf8TextAtomic $path $text
        $requests = @(@{client=$Client;owner='vibecoding1c';endpoints=@(
            @{name=$new;url='https://moved.invalid/mcp';enabled=$false},
            @{name=$newBinding;url='https://different.invalid/mcp';enabled=$false}
        )})
        if ($Client -eq 'codex') {
            # The additional native header is a separate user edit. The rename
            # may carry it only after the existing owner review accepted it.
            $requests[0].acceptedOwnedKeys = @($old)
        }
        $result = Invoke-ItlProductProjectClientApply $context $requests
        $result.status | Should -Be 'configured'
        $entries = Read-ItlClientMcpEntries $Client
        $entries.Contains($old) | Should -BeFalse
        $entries[$new][$Field] | Should -Be $Expected
        $entries[$new].url | Should -BeExactly 'https://moved.invalid/mcp'
        $entries[$newBinding][$Field] | Should -Be (-not $Expected)
        if ($Client -eq 'codex') {
            $actual = Read-Utf8Text $path
            $actual | Should -Match ([regex]::Escape("[mcp_servers.`"$new`".http_headers]"))
            $actual | Should -Match 'UserHeader = "retained"'
        }
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be 'restored'
        (Read-ItlClientMcpEntries $Client)[$old][$Field] | Should -Be $Expected
    }
    It 'preserves a manual canonical key and its already owned legacy counterpart' {
        $old = 'itl-ref-erppm4-code-5d0570e00cf6'
        $new = 'itl-ref-pm4-corp-code-5d0570e00cf6'
        $initial = @(@{client='codex';owner='vibecoding1c';endpoints=@(@{name=$old;url='https://old.invalid/mcp';enabled=$false})})
        $path = @(Write-ItlClientMcpEndpointSet $initial)[0]
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path) + "`n[mcp_servers.`"$new`"]`nurl = 'https://manual.invalid/mcp'`nenabled = true`n")
        $request = @(@{client='codex';owner='vibecoding1c';endpoints=@(@{name=$new;url='https://old.invalid/mcp';enabled=$false})})
        $null = Write-ItlClientMcpEndpointSet $request -PreserveUserChanges
        $entries = Read-ItlClientMcpEntries codex
        $entries[$old].url | Should -BeExactly 'https://old.invalid/mcp'
        $entries[$new].url | Should -BeExactly 'https://manual.invalid/mcp'
        @(Get-ItlManagedMcpOwnerKeys -Client codex -Owner vibecoding1c) | Should -Contain $old
        @(Get-ItlManagedMcpOwnerKeys -Client codex -Owner vibecoding1c) | Should -Not -Contain $new
    }
    It 'keeps Qwen exclusions and Claude approvals for the same binding through <Client>' -ForEach @(
        @{Client='qwen'},@{Client='claude-code'}) {
        $oldCode = 'itl-ref-erppm4-code-5d0570e00cf6'
        $oldGraph = 'itl-ref-erppm4-graph-74a09d9899ab'
        $newCode = $oldCode.Replace('erppm4','pm4-corp')
        $newGraph = $oldGraph.Replace('erppm4','pm4-corp')
        $endpoints = @(@{name=$oldCode;url='https://code.invalid/mcp';enabled=$false},@{name=$oldGraph;url='https://graph.invalid/mcp';enabled=$false})
        $request = @(@{client=$Client;owner='vibecoding1c';endpoints=$endpoints})
        $null = Write-ItlClientMcpEndpointSet $request
        if ($Client -eq 'qwen') {
            $path = Join-Path $root '.qwen/settings.json'
            $settings = Read-Utf8Text $path | ConvertFrom-Json
            $settings.mcp.excluded = @($oldGraph,'user-denied')
        } else {
            $path = Join-Path $root '.claude/settings.local.json'
            $settings = [pscustomobject]@{enabledMcpjsonServers=@($oldCode,'user-approved');disabledMcpjsonServers=@($oldGraph,'user-denied')}
        }
        Write-Utf8TextAtomic $path ($settings | ConvertTo-Json -Depth 12)
        $endpoints[0].name = $newCode
        $endpoints[1].name = $newGraph
        $null = Invoke-ItlProductProjectClientApply $context $request
        $settings = Read-Utf8Text $path | ConvertFrom-Json
        $entries = Read-ItlClientMcpEntries $Client
        $entries.Contains($oldCode) | Should -BeFalse
        $entries.Contains($newCode) | Should -BeTrue
        if ($Client -eq 'qwen') {
            $settings.mcp.excluded | Should -Not -Contain $newCode
            $settings.mcp.excluded | Should -Contain $newGraph
            $settings.mcp.excluded | Should -Contain 'user-denied'
        } else {
            $settings.enabledMcpjsonServers | Should -Contain $newCode
            $settings.disabledMcpjsonServers | Should -Contain $newGraph
            $settings.disabledMcpjsonServers | Should -Contain 'user-denied'
            $settings.enabledMcpjsonServers | Should -Contain 'user-approved'
        }
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be 'restored'
        $settings = Read-Utf8Text $path | ConvertFrom-Json
        if ($Client -eq 'qwen') {
            $settings.mcp.excluded | Should -Not -Contain $oldCode
            $settings.mcp.excluded | Should -Contain $oldGraph
        } else {
            $settings.enabledMcpjsonServers | Should -Contain $oldCode
            $settings.disabledMcpjsonServers | Should -Contain $oldGraph
        }
    }
    It 'applies the shared MCP entry with independent Claude and Command Code switches' {
        $name = 'itl-ref-erppm4-code-0123456789ab'
        $path = Join-Path $root '.claude/settings.local.json'
        Write-Utf8TextAtomic $path '{"enableAllProjectMcpServers":true,"disabledMcpjsonServers":["user-denied"]}'
        $endpoints = @{allEndpoints=@(@{name='code';url='https://project.invalid/mcp'});referenceIntents=@(@{name=$name;url='https://comparison.invalid/mcp'})}
        $requests = @(Write-Vibecoding1cMcpClientConfig -Clients @('command-code','claude-code') -EndpointSet $endpoints -ReturnRequests -UsePinnedCatalog)
        $requests[0].client | Should -BeExactly 'claude-code'
        $null = Invoke-ItlProductProjectClientApply $context $requests
        (Read-ItlClientMcpEntries 'command-code')[$name].enabled | Should -BeFalse
        $settings = Read-Utf8Text $path | ConvertFrom-Json
        $settings.disabledMcpjsonServers | Should -Contain $name
        $settings.disabledMcpjsonServers = @('user-denied')
        $settings.enabledMcpjsonServers += $name
        Write-Utf8TextAtomic $path ($settings | ConvertTo-Json)
        $null = Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges
        $settings = Read-Utf8Text $path | ConvertFrom-Json
        $settings.disabledMcpjsonServers | Should -Not -Contain $name
        $settings.disabledMcpjsonServers | Should -Contain 'user-denied'
        $settings.enabledMcpjsonServers | Should -Contain $name
        (Read-ItlClientMcpEntries 'command-code')[$name].enabled | Should -BeFalse

        $new = $name.Replace('erppm4','pm4-corp')
        $endpoints.referenceIntents[0].name = $new
        $singleClient = @(Write-Vibecoding1cMcpClientConfig -Clients @('claude-code') -EndpointSet $endpoints -ReturnRequests -UsePinnedCatalog)
        $null = Write-ItlClientMcpEndpointSet $singleClient -PreserveUserChanges
        $entries = Read-ItlClientMcpEntries 'claude-code'
        $entries.Contains($name) | Should -BeTrue
        $entries.Contains($new) | Should -BeFalse

        $bothClients = @(Write-Vibecoding1cMcpClientConfig -Clients @('command-code','claude-code') -EndpointSet $endpoints -ReturnRequests -UsePinnedCatalog)
        $null = Write-ItlClientMcpEndpointSet $bothClients -PreserveUserChanges
        $entries = Read-ItlClientMcpEntries 'command-code'
        $entries.Contains($name) | Should -BeFalse
        $entries[$new].enabled | Should -BeFalse
        $settings = Read-Utf8Text $path | ConvertFrom-Json
        $settings.enabledMcpjsonServers | Should -Contain $new
    }
    It 'restores Kilo alias masks and the exact prior native entries for <AlreadyMasked>' -ForEach @(@{AlreadyMasked=$false},@{AlreadyMasked=$true}) {
        $old=@(@{name='1c-code-metadata-mcp';url='https://old.invalid/mcp'})
        if($AlreadyMasked){Write-ItlClientMcpEndpointSet @(@{client='kilocode';owner='vibecoding1c';endpoints=$old}) *> $null}
        else {Write-ItlClientMcpEndpoints -Client kilocode -Owner vibecoding1c -Endpoints $old *> $null}
        $before=Read-Utf8Text (Join-Path $root '.kilo/kilo.json')
        $null=Invoke-ItlProductProjectClientApply $context @(@{client='kilocode';owner='vibecoding1c';endpoints=@(@{name='1c-code-metadata-mcp';url='https://new.invalid/mcp'},@{name='1c-graph-metadata-mcp';url='https://graph.invalid/mcp/'})})
        (Read-ItlClientMcpEntries kilocode)['onec-code-metadata-mcp'].enabled|Should -BeFalse
        (Read-ItlClientMcpEntries kilocode)['onec-graph-metadata-mcp'].enabled|Should -BeFalse
        (Invoke-ItlProductProjectClientApply -Mode restore).status|Should -Be restored
        # JSON member ordering is not part of the native settings contract.
        # Compare every native field, including the disabled masks, not only URLs.
        (Get-ItlCatalogHash (Read-Utf8Text (Join-Path $root '.kilo/kilo.json')|ConvertFrom-Json))|Should -BeExactly (Get-ItlCatalogHash ($before|ConvertFrom-Json))
    }
    It 'keeps JSONC comments and unrelated later edits through restore' {
        $path=Join-Path $root 'opencode.jsonc'
        Write-Utf8TextAtomic $path "{`n // Авторский комментарий`n `"theme`": `"old`",`n `"mcp`": {}`n}`n"
        $requests=@(@{client='opencode';owner='vibecoding1c';endpoints=@(@{name='code';url='https://new.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $requests
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('"old"','"new-theme"'))
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-Utf8Text $path) | Should -Match 'Авторский комментарий'
        (Read-Utf8Text $path) | Should -Match 'new-theme'
        (Read-ItlClientMcpEntries opencode).Contains('code') | Should -BeFalse
    }
    It 'does not bless an edit of a later client after the first receipt and resumes the same SHA' {
        Write-ItlClientMcpEndpointSet @(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})}) *> $null
        $later=Join-Path $root '.mcp.json';$laterBefore=Read-Utf8Text $later
        Mock Write-ItlClientMcpEndpoints {
            $value=& $LowLevelWriter @PesterBoundParameters
            if($Client -eq 'codex' -and $ReturnReceipt){Write-Utf8TextAtomic $later ((Read-Utf8Text $later).Replace('https://old.invalid','https://manual.invalid'))}
            return $value
        }
        {Invoke-ItlProductProjectClientApply $context $requests} | Should -Throw '*CLIENT_MCP_FINAL_SET_CHANGED*'
        $operation=Read-ItlProductProjectRecord operation
        $operation.status | Should -Be partial
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied) | Should -BeFalse
        (Invoke-ItlProductProjectClientApply -Mode cancel).status | Should -Be needs-recovery
        {Invoke-ItlProductProjectClientApply -Mode resume} | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
        (Read-Utf8Text $later) | Should -Match 'manual.invalid'
        Write-Utf8TextAtomic $later $laterBefore
        Mock Write-ItlClientMcpEndpoints { & $LowLevelWriter @PesterBoundParameters }
        $latest=@{catalogRevision=('b'*40)}
        $result=Invoke-ItlProductProjectClientApply -Context $latest -Mode resume
        $result.operationId | Should -Be $operation.operationId
        $result.catalogRevision | Should -Be ('a'*40)
        (Read-Utf8Text $later) | Should -Match 'new.invalid'
    }
    It 'recovers the gap after a physical config write and before ownership save for <Client>' -ForEach @(@{Client='codex'},@{Client='claude-code'},@{Client='opencode'}) {
        $requests=@(@{client=$Client;owner='vibecoding1c';endpoints=@(@{name='new-code';url='https://new.invalid'})})
        Mock Write-ItlManagedMcpState { throw 'injected ownership interruption' }
        {Invoke-ItlProductProjectClientApply $context $requests} | Should -Throw '*injected ownership*'
        $operation=Read-ItlProductProjectRecord operation
        $operation.activeWrite | Should -Not -BeNullOrEmpty
        (Read-ItlClientMcpEntries $Client).Contains('new-code') | Should -BeTrue
        Mock Write-ItlManagedMcpState { & $OwnerWriter @PesterBoundParameters }
        $result=Invoke-ItlProductProjectClientApply -Mode resume
        $result.status | Should -Be configured
        $result.operationId | Should -Be $operation.operationId
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be restored
        (Read-ItlClientMcpEntries $Client).Contains('new-code') | Should -BeFalse
    }
    It 'refuses a changed owned key on restore and leaves the applied marker intact' {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $path=Join-Path $root '.mcp.json'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('https://new.invalid','https://manual.invalid'))
        {Invoke-ItlProductProjectClientApply -Mode restore} | Should -Throw '*CATALOG_CLIENT_CONFLICT*'
        (Read-ItlProductProjectRecord applied).catalogRevision | Should -Be ('a'*40)
        (Read-Utf8Text $path) | Should -Match 'manual.invalid'
    }
    It 'preserves preexisting custom/disabled entries and never adopts them as owned baseline' {
        Write-Utf8TextAtomic (Join-Path $root '.mcp.json') '{"mcpServers":{"code":{"url":"https://custom.invalid","disabled":true,"headers":{"token":"harmless-fixture"}}},"custom":"keep"}'
        $null=Invoke-ItlProductProjectClientApply $context $requests
        (Read-ItlClientMcpEntries claude-code).code.disabled | Should -BeTrue
        (Read-ItlClientMcpEntries claude-code).code.url | Should -Be 'https://custom.invalid'
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-ItlClientMcpEntries claude-code).code.headers.token | Should -Be harmless-fixture
        (Get-ItlManagedMcpOwnerKeys -Client claude-code -Owner vibecoding1c) | Should -Not -Contain code
    }
    It 'preserves exact surrounding JSON bytes and planned output through <Client>' -Tag G3ForeignBytes -ForEach @(@{Client='cursor'},@{Client='kilocode'},@{Client='zcode'}) {
        $old=@(@{client=$Client;owner='vibecoding1c';endpoints=@(@{name='owned';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        $adapter=Get-ItlClientAdapter $Client;$path=Join-Path $root $adapter.mcpPath
        $open=(@($adapter.mcpContainer.Split('.')|ForEach-Object {'"'+$_+'": {'}) -join '')
        $close='}'*$adapter.mcpContainer.Split('.').Count
        $prefix=[string][char]0xfeff+"{`r`n"+' "otherRoot": {"escaped":"\u0410","number":1.00},'+"`n"+$open+"`r`n"+' "z-foreign": { "args": ["Путь с пробелом"], "url":"https://user/a,}" },'+"`n"+' "owned": '
        $suffix=","+"`r`n"+' "a-external": {"z":true, "a":false}'+"`n"+$close+","+"`r`n"+' "permission": {"*":"ask"}'+"`r`n}`r`n"
        $entry=(Read-ItlClientMcpEntries $Client).owned|ConvertTo-Json -Depth 20 -Compress
        $utf8=[Text.UTF8Encoding]::new($false,$true)
        [IO.File]::WriteAllBytes($path,$utf8.GetBytes($prefix+$entry+$suffix))
        $before=Get-ItlMcpFileState $path;$ticks=[IO.File]::GetLastWriteTimeUtc($path).Ticks
        $new=@{Client=$Client;Owner='vibecoding1c';Endpoints=@(@{name='owned';url='https://new.invalid'})}
        $plan=Write-ItlClientMcpEndpoints @new -PlanOnly
        (Get-ItlMcpFileState $path)|Should -BeExactly $before
        [IO.File]::GetLastWriteTimeUtc($path).Ticks|Should -Be $ticks
        $receipt=Write-ItlClientMcpEndpoints @new -ReturnReceipt
        $actual=$utf8.GetString([IO.File]::ReadAllBytes($path))
        $actual.StartsWith($prefix,[StringComparison]::Ordinal)|Should -BeTrue
        $actual.EndsWith($suffix,[StringComparison]::Ordinal)|Should -BeTrue
        (Read-ItlClientMcpEntries $Client).owned.url|Should -BeExactly 'https://new.invalid'
        (Get-ItlMcpFileState $path)|Should -BeExactly $plan.afterFiles[$path]
        $receipt.fileState|Should -BeExactly $plan.afterFiles[$path]
        $before=Get-ItlMcpFileState $path;$ticks=[IO.File]::GetLastWriteTimeUtc($path).Ticks
        Write-ItlClientMcpEndpoints @new *> $null
        (Get-ItlMcpFileState $path)|Should -BeExactly $before
        [IO.File]::GetLastWriteTimeUtc($path).Ticks|Should -Be $ticks
    }
    It 'keeps an external append in place after partial <Recovery>' -Tag G3ForeignBytes -ForEach @(@{Recovery='resume'},@{Recovery='restore'}) {
        $old=@(foreach($client in @('kilocode','cursor')){@{client=$client;owner='vibecoding1c';endpoints=@(@{name='1c-graph-metadata-mcp';url='https://old.invalid'})}})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $path=Join-Path $root '.kilo/kilo.json';$utf8=[Text.UTF8Encoding]::new($false,$true)
        $text=$utf8.GetString([IO.File]::ReadAllBytes($path));$doc=Read-ItlJsoncDocument $text;$node=@($doc.Root.Members|Where-Object Name -CEQ 'mcp')[0].Value
        $anchor='"z-user": { "path":"C:\\Путь с пробелом", "z":1.00 }'
        [IO.File]::WriteAllBytes($path,$utf8.GetBytes($text.Insert($node.End-1,','+$anchor)))
        $next=$context.Clone();$next.catalogRevision='b'*40
        $desired=@(foreach($client in @('kilocode','cursor')){@{client=$client;owner='vibecoding1c';endpoints=@(@{name='1c-graph-metadata-mcp';url='https://new.invalid'})}})
        Mock Write-ItlClientMcpEndpoints {if($Client -eq 'cursor' -and -not $PlanOnly){throw 'controlled fault before B write'};& $LowLevelWriter @PesterBoundParameters}
        {Invoke-ItlProductProjectClientApply $next $desired}|Should -Throw '*controlled fault before B*'
        $op=Read-ItlProductProjectRecord operation;$op.activeWrite.client|Should -Be cursor
        $text=$utf8.GetString([IO.File]::ReadAllBytes($path));$doc=Read-ItlJsoncDocument $text;$node=@($doc.Root.Members|Where-Object Name -CEQ 'mcp')[0].Value
        $foreign='"g3-race-foreign-'+$Recovery+'": { "url":"https://external.invalid", "enabled":false }'
        [IO.File]::WriteAllBytes($path,$utf8.GetBytes($text.Insert($node.End-1,','+$foreign)))
        Mock Write-ItlClientMcpEndpoints {& $LowLevelWriter @PesterBoundParameters}
        $result=Invoke-ItlProductProjectClientApply -Mode $Recovery
        $result.status|Should -Be $(if($Recovery -eq 'resume'){'configured'}else{'restored'})
        $after=$utf8.GetString([IO.File]::ReadAllBytes($path))
        $after.Contains($foreign)|Should -BeTrue
        $after.IndexOf('"z-user"')|Should -BeLessThan $after.IndexOf('"g3-race-foreign-')
        (Read-ItlProductProjectRecord operation).operationId|Should -BeExactly $op.operationId
        (Read-ItlProductProjectRecord operation).context.catalogRevision|Should -BeExactly ('b'*40)
        (Read-ItlClientMcpEntries kilocode).'1c-graph-metadata-mcp'.url|Should -BeExactly $(if($Recovery -eq 'resume'){'https://new.invalid'}else{'https://old.invalid'})
    }
    It 'retains exact policy fields on a retired key restored after removal' {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='retired';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        $path=Join-Path $root '.mcp.json'
        $value=ConvertTo-ItlCatalogCanonicalValue (Read-Utf8Text $path|ConvertFrom-Json)
        $value.mcpServers.retired['disabled']=$true;$value.mcpServers.retired['headers']=@{token='fixture-local'}
        Write-Utf8TextAtomic $path ($value|ConvertTo-Json -Depth 30)
        # Existing owner deliberately adopts that policy through its explicit sync.
        Write-ItlClientMcpEndpointSet $old *> $null
        $before=Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries claude-code) @('retired')
        $null=Invoke-ItlProductProjectClientApply $context @(@{client='claude-code';owner='vibecoding1c';endpoints=@()})
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Get-ItlMcpOwnedSemanticSignature (Read-ItlClientMcpEntries claude-code) @('retired')) | Should -BeExactly $before
    }
    It 'applies a knowledge-only marker without client or memory calls' {
        Mock Write-ItlClientMcpEndpointSet {throw 'unexpected client write'}
        (Invoke-ItlProductProjectClientApply $context @()).status | Should -Be configured
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be restored
    }
    It 'recovers a partial OpenCode write across physical JSONC layers' {
        $first=Join-Path $root 'opencode.jsonc';$second=Join-Path $root '.opencode/opencode.jsonc'
        Write-Utf8TextAtomic $first '{/* первый слой */ "mcp":{}}'
        Write-ItlClientMcpEndpointSet @(@{client='opencode';owner='vibecoding1c';endpoints=@(@{name='one';url='https://old.invalid'})}) *> $null
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $second))
        Write-Utf8TextAtomic $second '{/* второй слой */ "mcp":{}}'
        $old=@(@{client='opencode';owner='vibecoding1c';endpoints=@(@{name='one';url='https://old.invalid'},@{name='two';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        $requests=@(@{client='opencode';owner='vibecoding1c';endpoints=@(@{name='one';url='https://new.invalid'},@{name='two';url='https://new.invalid'})})
        Mock Write-Utf8TextAtomic {
            & $AtomicWriter @PesterBoundParameters
            if($Path -eq $first -and $Value -match 'new.invalid'){throw 'injected between physical layers'}
        }
        {Invoke-ItlProductProjectClientApply $context $requests} | Should -Throw '*between physical layers*'
        (Read-Utf8Text $first) | Should -Match 'new.invalid'
        (Read-Utf8Text $second) | Should -Match 'old.invalid'
        Mock Write-Utf8TextAtomic { & $AtomicWriter @PesterBoundParameters }
        (Invoke-ItlProductProjectClientApply -Mode resume).status | Should -Be configured
        (Read-Utf8Text $second) | Should -Match 'new.invalid'
        (Invoke-ItlProductProjectClientApply -Mode restore).status | Should -Be restored
        (Read-Utf8Text $first) | Should -Match 'первый слой'
        (Read-Utf8Text $second) | Should -Match 'второй слой'
        (Read-ItlClientMcpEntries opencode).one.url | Should -Be 'https://old.invalid'
        (Read-ItlClientMcpEntries opencode).two.url | Should -Be 'https://old.invalid'
    }
    It 'cooperatively cancels between client writes and exposes actual CLI status/resume/restore' {
        Mock Write-ItlClientMcpEndpoints {
            $value=& $LowLevelWriter @PesterBoundParameters
            if($Client -eq 'codex' -and $ReturnReceipt){(Invoke-ItlProductProjectRecovery cancel).status | Should -Be cancel-requested}
            return $value
        }
        {Invoke-ItlProductProjectClientApply $context $requests} | Should -Throw '*CATALOG_CANCEL_REQUESTED*'
        (Read-ItlClientMcpEntries claude-code).Contains('code') | Should -BeFalse
        $operation=Read-ItlProductProjectRecord operation
        $operation.status | Should -Be partial
        $status=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','vibecoding1c-mcp-status','-CatalogAction','status')
        $status.ExitCode | Should -Be 0
        $status.combinedText | Should -Match $operation.operationId
        $resume=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','vibecoding1c-mcp-select','-CatalogAction','resume')
        $resume.ExitCode | Should -Be 0
        (Read-ItlProductProjectRecord applied).operationId | Should -Be $operation.operationId
        $restore=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','vibecoding1c-mcp-select','-CatalogAction','restore')
        $restore.ExitCode | Should -Be 0
        (Read-ItlProductProjectRecord operation).status | Should -Be restored
    }
    It 'keeps pipeline-wrapped scalar values in exact signatures instead of hashing their lengths' {
        $one=@('aaaa')|ForEach-Object {$_};$two=@('bbbb')|ForEach-Object {$_}
        (Get-ItlCatalogHash @{args=@($one)}) | Should -Not -Be (Get-ItlCatalogHash @{args=@($two)})
        (Get-ItlMcpOwnedSemanticSignature @{entry=@{args=@($one)}} @('entry')) | Should -Not -Be (Get-ItlMcpOwnedSemanticSignature @{entry=@{args=@($two)}} @('entry'))
        (Get-ItlCatalogHash @{args=@($one)}) | Should -Be (Get-ItlCatalogHash @{args=@('aaaa')})
        $record=ConvertTo-ItlCatalogCanonicalValue ('{"args":["aaaa"],"nullable":null,"empty":[]}'|ConvertFrom-Json)
        $record.args[0] | Should -Be 'aaaa'
        $record.empty.Count | Should -Be 0
        $record.nullable | Should -BeNullOrEmpty
    }
    It 'retains restoration proof when resuming a failure before preflight completed' {
        $old=@(@{client='codex';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        Write-ItlClientMcpEndpointSet $old *> $null
        Mock Write-ItlClientMcpEndpoints {throw 'injected preflight failure'}
        {Invoke-ItlProductProjectClientApply $context $requests} | Should -Throw '*preflight failure*'
        $id=(Read-ItlProductProjectRecord operation).operationId
        Mock Write-ItlClientMcpEndpoints { & $LowLevelWriter @PesterBoundParameters }
        (Invoke-ItlProductProjectClientApply -Mode resume).operationId | Should -Be $id
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-ItlClientMcpEntries codex).code.url | Should -Be 'https://old.invalid'
    }
    It 'writes tracked binding before the applied marker and restores only that property' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context $requests -BindProject -DesiredBinding $binding
        (Read-Utf8Text $script:ConfigPath|ConvertFrom-Json).productProject.projectId|Should -Be fixture
        $config=Read-ItlProductProjectConfig;$config['userField']='keep this'
        Write-Utf8TextAtomic $script:ConfigPath ($config|ConvertTo-Json -Depth 20)
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-ItlProductProjectConfig).Contains('productProject')|Should -BeFalse
        (Read-ItlProductProjectConfig).userField|Should -Be 'keep this'
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied)|Should -BeFalse
    }
    It 'restores noncanonical descriptor bytes and private later through <Recovery> with BOM=<Bom>' -ForEach @(
        @{Recovery='restore';Bom=$false;Newline="`r`n"},@{Recovery='restore-compatible';Bom=$true;Newline="`n"}) {
        $text=('{'+$Newline+'  "z": {"вложенный": "productProject", "a": 1},'+$Newline+' "aiRules" : { "tools": ["codex", "claude-code"] }'+$Newline+'}')
        [IO.File]::WriteAllText($script:ConfigPath,$text,[Text.UTF8Encoding]::new($Bom))
        $before=Get-ItlMcpFileState $script:ConfigPath
        Set-ItlProductProjectSetting selection @{associationOffer='later'} $null
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        (Get-ItlMcpFileState $script:ConfigPath)|Should -Not -Be $before
        if($Recovery -eq 'restore-compatible'){
            # A later knowledge-only operation must retain the original file receipt.
            $null=Invoke-ItlProductProjectClientApply $context @()
        }
        (Invoke-ItlProductProjectRecovery -Mode $Recovery).status|Should -Be $(if($Recovery -eq 'restore'){'restored'}else{'compatible-restored'})
        (Get-ItlMcpFileState $script:ConfigPath)|Should -BeExactly $before
        (Read-ItlProductProjectSetting selection).associationOffer|Should -Be later
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
    }
    It 'refuses a later owned binding edit instead of replacing it with saved descriptor bytes' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Write-Utf8TextAtomic $script:ConfigPath ((Read-Utf8Text $script:ConfigPath).Replace('fixture','manual'))
        $changed=Get-ItlMcpFileState $script:ConfigPath
        {Invoke-ItlProductProjectClientApply -Mode restore}|Should -Throw '*CATALOG_SETTING_CONFLICT*'
        (Get-ItlMcpFileState $script:ConfigPath)|Should -BeExactly $changed
        (Read-ItlProductProjectRecord applied).operationId|Should -Not -BeNullOrEmpty
    }
    It 'recovers the saved bytes after a restore write before its receipt' {
        Write-Utf8TextAtomic $script:ConfigPath '{ "z": "исходный", "aiRules": {"tools":["codex"]} }'
        $before=Get-ItlMcpFileState $script:ConfigPath
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        $id=(Read-ItlProductProjectRecord operation).operationId
        Mock Write-Utf8TextAtomic {
            & $AtomicWriter @PesterBoundParameters
            if($Path -eq $script:ConfigPath){throw 'injected restore receipt gap'}
        }
        {Invoke-ItlProductProjectClientApply -Mode restore}|Should -Throw '*restore receipt gap*'
        (Get-ItlMcpFileState $script:ConfigPath)|Should -BeExactly $before
        Mock Write-Utf8TextAtomic { & $AtomicWriter @PesterBoundParameters }
        (Invoke-ItlProductProjectClientApply -Mode resume).operationId|Should -Be $id
        (Read-ItlProductProjectRecord operation).status|Should -Be restored
        (Get-ItlMcpFileState $script:ConfigPath)|Should -BeExactly $before
    }
    It 'keeps semantic owned recovery available for historical receipts without saved bytes' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        $old=Read-ItlProductProjectRecord operation;$old.binding.Remove('fileReceipt')
        Write-ItlProductProjectRecord operation $old
        (Invoke-ItlProductProjectClientApply -Mode restore).status|Should -Be restored
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
    }
    It 'resumes the exact binding intent after config write before its receipt or marker' {
        Write-Utf8TextAtomic $script:ConfigPath '{ "z": 1, "aiRules": {"tools":["codex"]} }'
        $before=Get-ItlMcpFileState $script:ConfigPath
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        Mock Write-Utf8TextAtomic {
            & $AtomicWriter @PesterBoundParameters
            if($Path -eq $script:ConfigPath -and $Value -match 'productProject'){throw 'injected binding receipt gap'}
        }
        {Invoke-ItlProductProjectClientApply $context $requests -BindProject -DesiredBinding $binding}|Should -Throw '*binding receipt gap*'
        (Read-ItlProductProjectRecord operation).binding.active|Should -BeTrue
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied)|Should -BeFalse
        $id=(Read-ItlProductProjectRecord operation).operationId
        Mock Write-Utf8TextAtomic { & $AtomicWriter @PesterBoundParameters }
        (Invoke-ItlProductProjectClientApply -Mode resume).operationId|Should -Be $id
        (Read-ItlProductProjectRecord applied).operationId|Should -Be $id
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-ItlProductProjectConfig).Contains('productProject')|Should -BeFalse
        (Get-ItlMcpFileState $script:ConfigPath)|Should -BeExactly $before
    }
    It 'validates binding capability before any client writes' {
        Mock Write-ItlClientMcpEndpointSet {throw 'unexpected client writer'}
        {Invoke-ItlProductProjectClientApply $context $requests -BindProject -DesiredBinding @{schemaVersion=2}}|Should -Throw '*CATALOG_BINDING_CAPABILITY*'
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
    }
    It 'retains the last proven clients and initial compatibility baseline on a knowledge-only update' {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $previous=Read-ItlProductProjectRecord applied
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.knowledgeHash='knowledge-b'
        Mock Write-ItlClientMcpEndpointSet {throw 'unexpected client writer'}
        $null=Invoke-ItlProductProjectClientApply $changed @()
        $actual=Read-ItlProductProjectRecord applied
        (Get-ItlCatalogHash $actual.proof)|Should -Be (Get-ItlCatalogHash $previous.proof)
        (Get-ItlCatalogHash $actual.compatibilityBaseline)|Should -Be (Get-ItlCatalogHash $previous.compatibilityBaseline)
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('a'*40)
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
    }
    It 'includes local preferences and tracked binding in the same plan and restores each owned field' {
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $preferences=@{memoryOptIn=$false;clientOverrides=@{codex=@('code')}}
        $null=Invoke-ItlProductProjectClientApply $context $requests -BindProject -DesiredBinding $binding -SavePrivateSelection -PrivateSelection $preferences
        (Read-ItlProductProjectSetting selection).clientOverrides.codex[0]|Should -Be code
        (Get-ItlProductProjectBinding).projectId|Should -Be fixture
        $selection=ConvertTo-ItlCatalogCanonicalValue (Read-Vibecoding1cMcpSelection);$selection['personalField']='preserve'
        Write-Vibecoding1cMcpSelection $selection
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        (Read-Vibecoding1cMcpSelection).personalField|Should -Be preserve
    }
    It 'recovers a private-preference receipt gap through the same pinned operation' {
        $selectionPath=Get-Vibecoding1cMcpSelectionPath
        Mock Write-Utf8TextAtomic {
            & $AtomicWriter @PesterBoundParameters
            if($Path -eq $selectionPath -and $Value -match 'memoryOptIn'){throw 'injected preference receipt gap'}
        }
        {Invoke-ItlProductProjectClientApply $context $requests -SavePrivateSelection -PrivateSelection @{memoryOptIn=$false}}|Should -Throw '*preference receipt gap*'
        (Read-ItlProductProjectRecord operation).privateSelection.active|Should -BeTrue
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied)|Should -BeFalse
        Mock Write-Utf8TextAtomic { & $AtomicWriter @PesterBoundParameters }
        $null=Invoke-ItlProductProjectClientApply -Mode resume
        (Read-ItlProductProjectSetting selection).memoryOptIn|Should -BeFalse
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        Read-ItlProductProjectSetting selection|Should -BeNullOrEmpty
    }
    It 'previews through the real writer, rejects a post-decision race and accepts only explicitly owned keys' {
        Write-ItlClientMcpEndpointSet @(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})}) *> $null
        $path=Join-Path $root '.mcp.json'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('https://old.invalid','https://manual.invalid'))
        $desired=@(@{client='claude-code';owner='vibecoding1c';acceptedOwnedKeys=@('code');endpoints=@(@{name='code';url='https://new.invalid'})})
        $plan=Write-ItlClientMcpEndpointSet $desired -PreserveUserChanges -ReturnPlan
        $plan.projections[0].entries.code.url|Should -Be 'https://new.invalid'
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://manual.invalid'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('manual.invalid','later.invalid'))
        {Invoke-ItlProductProjectClientApply $context $desired -ExpectedInputStates $plan.fileStates -ExpectedOwnerState $plan.ownerState}|Should -Throw '*CLIENT_MCP_PREVIEW_CHANGED*'
        Test-Path -LiteralPath (Get-ItlProductProjectPath operation)|Should -BeFalse
        $plan=Write-ItlClientMcpEndpointSet $desired -PreserveUserChanges -ReturnPlan
        $null=Invoke-ItlProductProjectClientApply $context $desired -ExpectedInputStates $plan.fileStates -ExpectedOwnerState $plan.ownerState
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://new.invalid'
        {Write-ItlClientMcpEndpointSet @(@{client='claude-code';owner='vibecoding1c';acceptedOwnedKeys=@('unowned');endpoints=@(@{name='unowned';url='https://invalid.invalid'})}) -ReturnPlan}|Should -Throw '*cannot take ownership*'
    }
    It 'requires a decision before writes for a real three-way conflict' {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $path=Join-Path $root '.mcp.json'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('old.invalid','manual.invalid'))
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-source';name='code';url='https://new.invalid'})}}
        $before=Get-ItlMcpFileState $path
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        $preview.changes[0].status|Should -Be conflict
        {Resolve-ItlProductProjectPreviewDecision $preview}|Should -Throw '*CATALOG_CONFLICT_NEEDS_USER_ACTION*'
        (Get-ItlMcpFileState $path)|Should -Be $before
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('a'*40)
    }
    It 'treats an owned entry rewritten by another ITL writer after the applied proof as a managed change' {
        # The E2E stand case: facade entries moved 0.4.26 -> 0.4.27 by a direct
        # managed writer (no catalog proof); the 0.4.28 update must not ask the user.
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        Write-ItlClientMcpEndpointSet @(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://itl-written.invalid'})}) *> $null
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://itl-written.invalid'
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-source';name='code';url='https://new.invalid'})}}
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        @($preview.changes|Select-Object -ExpandProperty status)|Should -Be @('managed-change')
        $decision=Resolve-ItlProductProjectPreviewDecision $preview
        $null=Invoke-ItlProductProjectClientApply $decision.context $decision.requests -SavePrivateSelection -PrivateSelection $decision.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://new.invalid'
    }
    It 'persists keep-local and does not ask again on the next update' {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $path=Join-Path $root '.mcp.json';Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('old.invalid','manual.invalid'))
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-source';name='code';url='https://new.invalid'})}}
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        $decision=Resolve-ItlProductProjectPreviewDecision $preview keep-local
        $null=Invoke-ItlProductProjectClientApply $decision.context $decision.requests -SavePrivateSelection -PrivateSelection $decision.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://manual.invalid'
        $next=New-ItlProductProjectPreview $changed @('claude-code')
        @($next.changes|Where-Object status -eq conflict).Count|Should -Be 0
        {Resolve-ItlProductProjectPreviewDecision $next}|Should -Not -Throw
    }
    It 'accepts catalog settings only for the approved conflicted owner keys' {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $path=Join-Path $root '.mcp.json';Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('old.invalid','manual.invalid'))
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-source';name='code';url='https://new.invalid'})}}
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        $decision=Resolve-ItlProductProjectPreviewDecision $preview registry
        $null=Invoke-ItlProductProjectClientApply $decision.context $decision.requests -SavePrivateSelection -PrivateSelection $decision.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
        (Read-ItlClientMcpEntries claude-code).code.url|Should -Be 'https://new.invalid'
    }
    It 'defers all changes on the old revision without reverting the current manual edit' {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $path=Join-Path $root '.mcp.json';Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('old.invalid','manual.invalid'))
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-source';name='code';url='https://new.invalid'})}}
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        $decision=Resolve-ItlProductProjectPreviewDecision $preview defer
        $before=Get-ItlMcpFileState $path
        $null=Invoke-ItlProductProjectClientApply $decision.context $decision.requests -ProofRequests $decision.proofRequests -SavePrivateSelection -PrivateSelection $decision.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
        (Get-ItlMcpFileState $path)|Should -Be $before
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('a'*40)
        (Read-ItlProductProjectSetting selection).defer.settingsIntentHash|Should -Be $preview.settingsIntentHash
        $decision.deferred|Should -BeTrue
    }
    It 'recovers a zero-client-write defer through <Recovery> while preserving <Damage>' -Tag G3DeferRestore -ForEach @(
        @{Recovery='restore';Damage='none'},
        @{Recovery='resume';Damage='none'},
        @{Recovery='restore';Damage='selection'},
        @{Recovery='restore';Damage='owned-client-entry'}
    ) {
        $old=@(@{client='claude-code';owner='vibecoding1c';endpoints=@(@{name='code';url='https://old.invalid'},@{name='stable';url='https://stable.invalid'})})
        $null=Invoke-ItlProductProjectClientApply $context $old
        $prior=Get-ItlCatalogHash (Read-ItlProductProjectRecord applied)
        $path=Join-Path $root '.mcp.json'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('old.invalid','manual.invalid'))
        Mock Get-Vibecoding1cMcpClientConfigEndpointSet {return @{allEndpoints=@(@{id='fixture-code';name='code';url='https://new.invalid'},@{id='fixture-stable';name='stable';url='https://stable.invalid'})}}
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.catalogRevision=('b'*40);$changed.settingsHash='settings-b'
        $preview=New-ItlProductProjectPreview $changed @('claude-code')
        $decision=Resolve-ItlProductProjectPreviewDecision $preview defer
        @($decision.requests).Count|Should -Be 0
        $null=Invoke-ItlProductProjectClientApply $decision.context $decision.requests -ProofRequests $decision.proofRequests -SavePrivateSelection -PrivateSelection $decision.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
        $operation=Read-ItlProductProjectRecord operation
        $operation.status|Should -Be completed
        $operation.prepared|Should -BeFalse
        if($Recovery -eq 'resume'){
            # Legacy receipts can retain the failed first restore transition.
            $operation.status='partial';$operation.direction='restore'
            Write-ItlProductProjectRecord operation $operation
        }
        if($Damage -eq 'selection'){
            $selection=ConvertTo-ItlCatalogCanonicalValue (Read-ItlProductProjectSetting selection)
            $changedSelection=ConvertTo-ItlCatalogCanonicalValue $selection
            $changedSelection['conditionValues']=@{userFlag=$true}
            Set-ItlProductProjectSetting selection $changedSelection $selection
        }elseif($Damage -eq 'owned-client-entry'){
            Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('stable.invalid','external.invalid'))
        }
        $clientBefore=Get-ItlMcpFileState $path
        $selectionBefore=Get-ItlMcpFileState (Get-Vibecoding1cMcpSelectionPath)
        if($Damage -ne 'none'){
            $errorCode=if($Damage -eq 'selection'){'*CATALOG_SETTING_CONFLICT*'}else{'*CATALOG_CLIENT_CONFLICT*'}
            {Invoke-ItlProductProjectRecovery $Recovery}|Should -Throw $errorCode
            (Get-ItlMcpFileState (Get-Vibecoding1cMcpSelectionPath))|Should -BeExactly $selectionBefore
        }else{
            (Invoke-ItlProductProjectRecovery $Recovery).status|Should -Be restored
            (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly $prior
            (Read-ItlProductProjectSetting selection)|Should -BeNullOrEmpty
        }
        (Get-ItlMcpFileState $path)|Should -BeExactly $clientBefore
    }
    It 'preserves defer through the ordinary MCP writer on the pinned applied context until an explicit registry decision' -Tag 'G3PinnedDefer' {
        $snapshot=New-StartupCatalogFixture
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $path=Join-Path $root '.codex/config.toml'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('source.invalid','manual.invalid'))
        $snapshot.catalogRevision=('b'*40)
        $snapshot.registry.hosts[0].servers[0].url='https://changed.invalid/mcp'
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext -Decision defer}
        $preferences=Get-ItlCatalogHash (Read-ItlProductProjectSetting selection)
        $codeKey=ConvertTo-ItlClientMcpKey '1c-code-metadata-mcp' codex
        $protected=@($path,$script:ConfigPath,(Get-ItlProductProjectPath applied),(Get-ItlProductProjectPath operation),(Get-ItlManagedMcpStatePath),(Get-Vibecoding1cMcpSelectionPath))
        $before=@{};foreach($file in $protected){$before[$file]=@{state=(Get-ItlMcpFileState $file);ticks=(Get-Item -LiteralPath $file).LastWriteTimeUtc.Ticks}}
        1..2|ForEach-Object {
            Invoke-Vibecoding1cMcpRegistryOperation {
                Initialize-ItlProductProjectContext
                Write-Vibecoding1cMcpClientConfig -Client codex
            }
            (Get-ItlCatalogHash (Read-ItlProductProjectSetting selection))|Should -BeExactly $preferences
            (Read-ItlProductProjectSetting selection).defer.catalogRevision|Should -Be ('a'*40)
            (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('a'*40)
            (Read-ItlClientMcpEntries codex)[$codeKey].url|Should -Be 'https://manual.invalid/mcp'
            foreach($file in $protected){
                (Get-ItlMcpFileState $file)|Should -BeExactly $before[$file].state
                (Get-Item -LiteralPath $file).LastWriteTimeUtc.Ticks|Should -Be $before[$file].ticks
            }
        }
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext -Decision registry}
        (ConvertTo-Vibecoding1cMcpHashtable (Read-ItlProductProjectSetting selection)).Contains('defer')|Should -BeFalse
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('b'*40)
        (Read-ItlClientMcpEntries codex)[$codeKey].url|Should -Be 'https://changed.invalid/mcp'
    }
    It 'distinguishes arrays from scalar policy values in native proof' {
        (Get-ItlMcpOwnedSemanticSignature @{entry=@{args=@('one')}} @('entry'))|Should -Not -Be (Get-ItlMcpOwnedSemanticSignature @{entry=@{args='one'}} @('entry'))
        (Get-ItlMcpOwnedSemanticSignature @{entry=@{args=@()}} @('entry'))|Should -Not -Be (Get-ItlMcpOwnedSemanticSignature @{entry=@{args=$null}} @('entry'))
    }
    It 'adopts publisher-only through the existing journal without preview and restores the exact prior context' -Tag G3PublisherOnlyCost {
        $snapshot=New-StartupCatalogFixture
        $snapshot.inputGitObjectIds=@{'registry.json'= ('3'*40);'catalog/catalog.json'= ('1'*40);'catalog/product-relations.json'= ('2'*40)}
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $before=Read-ItlProductProjectRecord applied
        $protected=@(Get-ItlClientMcpConfigPaths codex)+@(Get-ItlClientMcpConfigPaths claude-code)
        $states=@{};foreach($path in $protected){if(Test-Path -LiteralPath $path){$states[$path]=@{hash=Get-ItlMcpFileState $path;ticks=(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks}}}
        $snapshot['checkedNoOpInputs']=Get-ItlProductProjectNoOpInputs $before.proof
        $snapshot.catalogRevision=('b'*40);$snapshot.inputGitObjectIds['registry.json']=('4'*40);$snapshot.registry['publishedAt']='publisher-only'
        Mock New-ItlProductProjectPreview {throw 'publisher-only must not rebuild the client preview'}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $after=Read-ItlProductProjectRecord applied
        $after.catalogRevision|Should -Be ('b'*40)
        $after.context.inputGitObjectIds['registry.json']|Should -Be ('4'*40)
        $after.context.catalogPublication.baseRevision|Should -Be ('b'*40)
        $after.context.registryMetadata.publishedAt|Should -Be publisher-only
        $after.contextHash|Should -BeExactly (Get-ItlCatalogHash $after.context)
        $after.operationId|Should -Not -Be $before.operationId
        (Read-ItlProductProjectSetting selection).catalogRevision|Should -Be ('b'*40)
        (Read-ItlProductProjectRecord operation).status|Should -Be completed
        (Invoke-ItlProductProjectClientApply -Mode resume).status|Should -Be configured
        (Invoke-ItlProductProjectClientApply -Mode restore).status|Should -Be restored
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $before)
        foreach($path in $states.Keys){(Get-ItlMcpFileState $path)|Should -BeExactly $states[$path].hash;(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks|Should -Be $states[$path].ticks}
        Should -Invoke New-ItlProductProjectPreview -Times 0 -Exactly
    }
    It 'keeps publisher-only file races outside the freshness fallback' -Tag G3PublisherOnlyCost {
        $snapshot=New-StartupCatalogFixture
        $snapshot.inputGitObjectIds=@{'registry.json'= ('3'*40);'catalog/catalog.json'= ('1'*40);'catalog/product-relations.json'= ('2'*40)}
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $prior=Read-ItlProductProjectRecord applied
        $snapshot['checkedNoOpInputs']=Get-ItlProductProjectNoOpInputs $prior.proof
        $snapshot.catalogRevision=('b'*40);$snapshot.registry['publishedAt']='publisher-only'
        $path=Join-Path $root '.codex/config.toml'
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('source.invalid','external.invalid'))
        $foreign=Get-ItlMcpFileState $path
        Invoke-Vibecoding1cMcpRegistryOperation {{Initialize-ItlProductProjectContext}|Should -Throw '*CLIENT_MCP_PREVIEW_CHANGED*'}
        (Get-ItlMcpFileState $path)|Should -BeExactly $foreign
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $prior)
    }
    It 'uses the already validated pinned snapshot offline without resolve or a second Git decode' -Tag G3PublisherOnlyCost {
        $snapshot=New-StartupCatalogFixture
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $prior=Read-ItlProductProjectRecord applied
        $snapshot['stale']=$true
        Mock Read-ItlProductProjectSnapshot { $state=(Get-Variable ItlMcpRegistryOperation -Scope Script).Value;$state['catalogSnapshot']=$snapshot;return $snapshot }
        Mock Resolve-ItlProductProjectRuntimeContext {throw 'offline must not resolve again'}
        Mock Read-ItlProductCatalogSnapshot {throw 'offline must not decode the same snapshot again'}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $prior)
        Should -Invoke Resolve-ItlProductProjectRuntimeContext -Times 0 -Exactly
        Should -Invoke Read-ItlProductCatalogSnapshot -Times 0 -Exactly
    }
    It 'runs one startup resolve/apply then performs no client writes on no-op and publisher-only changes' {
        $snapshot=New-StartupCatalogFixture
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw 'unexpected network refresh'}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $key=ConvertTo-ItlClientMcpKey '1c-code-metadata-mcp' codex
        (Read-ItlClientMcpEntries codex)[$key].url|Should -Be 'https://source.invalid/mcp'
        $first=Read-ItlProductProjectRecord applied
        Mock Write-ItlClientMcpEndpoints {if(-not $PlanOnly){throw 'unexpected no-op client write'};& $LowLevelWriter @PesterBoundParameters}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        (Read-ItlProductProjectRecord applied).operationId|Should -Be $first.operationId
        $snapshot.catalogRevision=('b'*40);$snapshot.registry['publishedAt']='publisher-only'
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('b'*40)
        Should -Invoke Read-ItlProductProjectSnapshot -Times 3 -Exactly
        Should -Invoke Update-Vibecoding1cMcpRegistryCheckout -Times 0 -Exactly
    }
    It 'lets the post-copy MCP writer reuse the catalog verification only while every proven entry is unchanged' {
        Mock Write-RunStepMarker {}
        $snapshot=New-StartupCatalogFixture
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Should -Invoke Write-RunStepMarker -Times 0 -Exactly
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Mock Update-Vibecoding1cMcpRegistryCheckout {throw 'unexpected network refresh'}
        $previews=[Collections.Generic.List[string]]::new()
        $realPreview=${function:New-ItlProductProjectPreview}
        Mock New-ItlProductProjectPreview {$previews.Add('preview');& $realPreview @PesterBoundParameters}
        $key=ConvertTo-ItlClientMcpKey '1c-code-metadata-mcp' codex
        $script:ItlWorkflowPostCopyDefersClientSurfaces=$true
        try {
            # Same post-copy: one full catalog preview/apply, then the legacy
            # writer reuses it without a second identical preview.
            Invoke-Vibecoding1cMcpRegistryOperation {
                Initialize-ItlProductProjectContext
                (Read-ItlClientMcpEntries codex)[$key].url|Should -Be 'https://source.invalid/mcp'
                Write-Vibecoding1cMcpClientConfig -Clients @('codex','claude-code') *> $null
            }
            $previews.Count|Should -Be 1
            foreach ($step in @('resolve-catalog', 'resolve-endpoints', 'build-client-plan', 'compare-client-entries',
                    'apply-client-files', 'verify-applied-entries', 'fingerprint-inputs', 'verify-reuse')) {
                $expectedMarker = "workflow-update.mcp.$step"
                Should -Invoke Write-RunStepMarker -Times 1 -Exactly -ParameterFilter { $Name -ceq $expectedMarker -and -not $End }
                Should -Invoke Write-RunStepMarker -Times 1 -Exactly -ParameterFilter { $Name -ceq $expectedMarker -and $End }
            }
            # A writer between verification and the legacy writer changed a
            # catalog-owned entry: the full preview runs again.
            Invoke-Vibecoding1cMcpRegistryOperation {
                Initialize-ItlProductProjectContext
                Write-ItlClientMcpEndpointSet @(@{client='codex';owner='vibecoding1c';endpoints=@(@{name='1c-code-metadata-mcp';url='https://другой.invalid/mcp'})}) *> $null
                try{Write-Vibecoding1cMcpClientConfig -Clients @('codex','claude-code') *> $null}catch{}
            }
            $previews.Count|Should -BeGreaterThan 1
        } finally { Remove-Variable ItlWorkflowPostCopyDefersClientSurfaces,ItlProductProjectPostCopyVerification -Scope Script -ErrorAction SilentlyContinue }
        # Outside update-workflow post-copy nothing is reused.
        $before=$previews.Count
        Invoke-Vibecoding1cMcpRegistryOperation {
            Initialize-ItlProductProjectContext
            try{Write-Vibecoding1cMcpClientConfig -Clients @('codex','claude-code') *> $null}catch{}
        }
        $previews.Count|Should -BeGreaterThan $before
    }
    It 'continues offline with a validated applied context and blocks no-cache without guessing IDs' {
        $snapshot=New-StartupCatalogFixture
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $previous=Read-ItlProductProjectRecord applied
        Mock Read-ItlProductProjectSnapshot {throw 'fixture offline'}
        Mock Read-ItlProductCatalogSnapshot {return $snapshot}
        Mock Write-ItlClientMcpEndpointSet {throw 'unexpected offline writer'}
        Invoke-Vibecoding1cMcpRegistryOperation {
            {Initialize-ItlProductProjectContext}|Should -Not -Throw
            (Get-ItlProductProjectOperationContext).catalogRevision|Should -Be $previous.catalogRevision
        }
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
        # A separate new local root has no applied baseline; the same offline
        # condition must not manufacture a project, product or fresh binding.
        $next=Join-Path $TestDrive 'No baseline'
        [void][IO.Directory]::CreateDirectory((Join-Path $next '.agent-1c'))
        $script:ProjectRoot=$next;$script:ConfigPath=Join-Path $next '.agent-1c/project.json'
        Write-Utf8TextAtomic $script:ConfigPath (@{productProject=$binding;aiRules=@{tools=@('codex')}}|ConvertTo-Json -Depth 10)
        Read-ProjectConfig
        Invoke-Vibecoding1cMcpRegistryOperation {{Initialize-ItlProductProjectContext}|Should -Throw '*fixture offline*'}
        Test-Path -LiteralPath (Get-ItlProductProjectPath applied)|Should -BeFalse
    }
    It 'blocks an unfinished initial association before main even without a tracked binding' {
        Mock Write-ItlClientMcpEndpoints {
            $value=& $LowLevelWriter @PesterBoundParameters
            if($ReturnReceipt -and $Client -eq 'codex'){throw 'injected initial interruption'}
            return $value
        }
        {Invoke-ItlProductProjectClientApply $context $requests}|Should -Throw '*initial interruption*'
        Get-ItlProductProjectBinding|Should -BeNullOrEmpty
        Mock Read-ItlProductProjectSnapshot {throw 'unexpected pending refresh'}
        Invoke-Vibecoding1cMcpRegistryOperation {{Initialize-ItlProductProjectContext}|Should -Throw '*CATALOG_OPERATION_PENDING*'}
        Should -Invoke Read-ItlProductProjectSnapshot -Times 0 -Exactly
        $probe=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','sync-client-mcp','-Client','codex')
        $probe.exitCode|Should -Be 1
        $probe.combinedText|Should -Match 'CATALOG_OPERATION_PENDING'
        $diagnostic=Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot',$root,'-Action','vibecoding1c-mcp-status','-CatalogAction','status')
        $diagnostic.exitCode|Should -Be 0
    }
    It 'resumes a valid completed operation without writes or another registry read' -Tag G3CompletedResume {
        $result=Invoke-ItlProductProjectClientApply $context $requests
        $paths=@((Get-ItlProductProjectPath applied),(Get-ItlProductProjectPath operation))+@(Get-ItlClientMcpConfigPaths codex)+@(Get-ItlClientMcpConfigPaths claude-code)
        $before=@(foreach($path in $paths){@{path=$path;state=(Get-ItlMcpFileState $path);ticks=(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks}})
        Mock Write-ItlProductProjectRecord {throw 'unexpected completed receipt write'}
        Mock Write-ItlClientMcpEndpointSet {throw 'unexpected completed client write'}
        Mock Read-ItlProductProjectSnapshot {throw 'unexpected completed registry read'}
        $resumed=Invoke-ItlProductProjectRecovery resume
        $resumed.status|Should -Be configured
        $resumed.operationId|Should -BeExactly $result.operationId
        $after=@(foreach($path in $paths){@{path=$path;state=(Get-ItlMcpFileState $path);ticks=(Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks}})
        (Get-ItlCatalogHash $after)|Should -BeExactly (Get-ItlCatalogHash $before)
        Should -Invoke Write-ItlProductProjectRecord -Times 0 -Exactly
        Should -Invoke Write-ItlClientMcpEndpointSet -Times 0 -Exactly
        Should -Invoke Read-ItlProductProjectSnapshot -Times 0 -Exactly
    }
    It 'rejects a completed resume with <Damage> applied state and restores the durable prior context' -Tag G3CompletedResume -ForEach @(
        @{Damage='hash'},@{Damage='missing'},@{Damage='operation'},@{Damage='revision'},@{Damage='context'}) {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $previous=Read-ItlProductProjectRecord applied
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.knowledgeHash='knowledge-next'
        $result=Invoke-ItlProductProjectClientApply $changed @()
        $path=Get-ItlProductProjectPath applied
        $applied=Read-ItlProductProjectRecord applied
        switch($Damage){
            hash {$applied.contextHash=('0'*64)}
            operation {$applied.operationId='another-completed-operation'}
            revision {$applied.catalogRevision=('b'*40);$applied.context.catalogRevision=('b'*40);$applied.contextHash=Get-ItlCatalogHash $applied.context}
            context {$applied.context.knowledgeHash='another-valid-context';$applied.contextHash=Get-ItlCatalogHash $applied.context}
        }
        if($Damage -eq 'missing'){Remove-Item -LiteralPath $path}else{Write-ItlProductProjectRecord applied $applied}
        $paths=@($path,(Get-ItlProductProjectPath operation))+@(Get-ItlClientMcpConfigPaths codex)+@(Get-ItlClientMcpConfigPaths claude-code)
        $before=@(foreach($p in $paths){@{path=$p;state=(Get-ItlMcpFileState $p);ticks=$(if(Test-Path -LiteralPath $p){(Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks}else{$null})}})
        {Invoke-ItlProductProjectRecovery resume}|Should -Throw '*CATALOG_COMPLETED_RESUME_NEEDS_RESTORE*CatalogAction restore*'
        $after=@(foreach($p in $paths){@{path=$p;state=(Get-ItlMcpFileState $p);ticks=$(if(Test-Path -LiteralPath $p){(Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks}else{$null})}})
        (Get-ItlCatalogHash $after)|Should -BeExactly (Get-ItlCatalogHash $before)
        (Read-ItlProductProjectRecord operation).operationId|Should -BeExactly $result.operationId
        (Invoke-ItlProductProjectRecovery status).operationId|Should -BeExactly $result.operationId
        (Invoke-ItlProductProjectRecovery restore).status|Should -Be restored
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $previous)
    }
    It 'validates the expected original marker when resuming completed compatibility restore with <OriginalMarker>' -Tag G3CompletedResume -ForEach @(
        @{OriginalMarker=$false},@{OriginalMarker=$true}) {
        if($OriginalMarker){
            $null=Invoke-ItlProductProjectClientApply $context $requests
            # A valid pre-association marker without an earlier compatibility
            # baseline becomes the actual original marker of the next apply.
            $original=Read-ItlProductProjectRecord applied;$original.Remove('compatibilityBaseline')
            Write-ItlProductProjectRecord applied $original
        }
        $next=ConvertTo-ItlCatalogCanonicalValue $context;$next.knowledgeHash='knowledge-next'
        $null=Invoke-ItlProductProjectClientApply $next $requests
        (Invoke-ItlProductProjectRecovery restore-compatible).status|Should -Be compatible-restored
        $before=Get-ItlMcpFileState (Get-ItlProductProjectPath applied)
        (Invoke-ItlProductProjectRecovery resume).status|Should -Be compatible-restored
        (Get-ItlMcpFileState (Get-ItlProductProjectPath applied))|Should -BeExactly $before
        if($OriginalMarker){
            $record=Read-ItlProductProjectRecord applied;$record.contextHash=('0'*64)
            Write-ItlProductProjectRecord applied $record
        }else{
            $operation=Read-ItlProductProjectRecord operation
            Write-ItlProductProjectRecord applied @{schemaVersion=1;projectRoot=$root;operationId='unexpected';catalogRevision=$operation.context.catalogRevision;context=$operation.context;contextHash=(Get-ItlCatalogHash $operation.context)}
        }
        {Invoke-ItlProductProjectRecovery resume}|Should -Throw '*CATALOG_COMPLETED_RESUME_NEEDS_RESTORE*'
    }
    It 'keeps diagnostics available for a damaged applied record in the <Format> format without deleting state' -ForEach @(
        @{Format='current';Code='CATALOG_LOCAL_RECORD_DAMAGED'},@{Format='previous';Code='CATALOG_LOCAL_RECORD_INVALID'}) {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $path=Get-ItlProductProjectPath applied
        if($Format -eq 'previous'){Remove-RecordChecksum applied}
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('settings-a','tampered'))
        {Read-ItlProductProjectRecord applied}|Should -Throw "*$Code*"
        $status=Invoke-ItlProductProjectRecovery status
        $status.status|Should -Be invalid-applied
        $status.recordProblems[0]|Should -Match $Code
        $status.continuation|Should -Match '-CatalogAction restore'
        Test-Path -LiteralPath $path|Should -BeTrue
        $null=Invoke-ItlProductProjectClientApply -Mode restore
        Test-Path -LiteralPath $path|Should -BeFalse
    }
    It 'reads a record without a checksum and rejects damage anywhere in a record that has one' -Tag CatalogRecordDamage {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $path=Get-ItlProductProjectPath applied
        $written=Read-Utf8Text $path
        $original=Read-ItlProductProjectRecord applied
        $original.Contains('recordHash')|Should -BeFalse
        # A byte-order mark, line endings and a final newline are not content.
        [IO.File]::WriteAllText($path,$written.Replace("`r`n","`n")+"`n",[Text.UTF8Encoding]::new($true))
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $original)
        Remove-RecordChecksum applied
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly (Get-ItlCatalogHash $original)
        # The previous helper reads the record sorted and writes it back with the
        # stale checksum inside: its legitimate change is not damage.
        $sorted=ConvertTo-ItlCatalogCanonicalValue ($written|ConvertFrom-Json);$sorted.activeClientContext='changed-by-previous-helper'
        Write-Utf8TextAtomic $path (ConvertTo-Json -InputObject $sorted -Depth 100)
        (Read-ItlProductProjectRecord applied).activeClientContext|Should -Be 'changed-by-previous-helper'
        # The proof is outside context: this damage used to look like a user edit.
        Write-Utf8TextAtomic $path $written.Replace('new.invalid','new.РёРЅРІР°Р»РёРґ')
        $message='';try{$null=Read-ItlProductProjectRecord applied}catch{$message=$_.Exception.Message}
        $message|Should -Match '^CATALOG_LOCAL_RECORD_DAMAGED: applied .*checksum'
        $message|Should -Match '-CatalogAction restore'
        Write-Utf8TextAtomic $path $written.Substring(0,200)
        {Read-ItlProductProjectRecord applied}|Should -Throw 'CATALOG_LOCAL_RECORD_DAMAGED:*'
        Remove-RecordChecksum applied
        $message='';try{$null=Read-ItlProductProjectRecord applied}catch{$message=$_.Exception.Message}
        $message|Should -Match '^CATALOG_LOCAL_RECORD_DAMAGED: applied .*JSON'
        $message.Length|Should -BeLessThan 1000
    }
    It 'does not report a busy record as damaged or invalid' -Tag CatalogRecordDamage {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $held=[IO.File]::Open((Get-ItlProductProjectPath applied),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try{
            $message='';try{$null=Read-ItlProductProjectRecord applied}catch{$message=$_.Exception.Message}
            $message|Should -Not -BeNullOrEmpty
            $message|Should -Not -Match 'CATALOG_LOCAL_RECORD'
        }finally{$held.Dispose()}
        (Read-ItlProductProjectRecord applied).catalogRevision|Should -Be ('a'*40)
    }
    It 'keeps one hash and signature in Windows PowerShell and PowerShell 7' -Tag CatalogRecordDamage {
        # PM5 1-branch6: 32 apostrophes in the registry text made the same
        # record valid in Windows PowerShell and invalid in PowerShell 7.
        $probe=Join-Path $root 'Проверка редакции.ps1'
        Write-Utf8Text $probe (@'
param([string]$Library,[string]$InputPath)
Set-StrictMode -Version Latest
function Get-Utf8Encoding { [Text.UTF8Encoding]::new($false) }
. (Join-Path $Library 'agent-1c.product-catalog.ps1')
. (Join-Path $Library 'agent-1c.client-adapters.ps1')
$value=ConvertTo-ItlCatalogCanonicalValue ([IO.File]::ReadAllText($InputPath,(Get-Utf8Encoding))|ConvertFrom-Json)
$signature=Get-ItlMcpOwnedSemanticSignature -Container ([ordered]@{code=$value}) -Names @('code')
'hash='+(Get-ItlCatalogHash $value)
'signature='+(Get-ItlCatalogHash ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($signature))))
'@)
        $data=Join-Path $root 'Значение каталога.json'
        Write-Utf8Text $data '{"text":"Модуль \u0027Общий\u0027 <не найден> & \u0085\u2028","url":"https://source.invalid/mcp?a=1&b=2","list":["\u0027"],"empty":[],"none":null,"count":3}'
        $library=Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib'
        $windows=Invoke-TestPowerShellFile -FilePath $probe -Arguments @('-Library',$library,'-InputPath',$data)
        $windows.ExitCode|Should -Be 0 -Because $windows.combinedText
        # Value written by the released Windows PowerShell helpers.
        $windows.combinedText|Should -Match 'hash=0ae96412d5b4c09cbfaf454af097ac99b385904e1fa6eb51ea012f13cd916057'
        $core=Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1
        if(-not $core){Set-ItResult -Skipped -Because 'PowerShell 7 is unavailable';return}
        $other=@(& $core.Source -NoLogo -NoProfile -NonInteractive -File $probe -Library $library -InputPath $data)
        $LASTEXITCODE|Should -Be 0
        ($other -join "`n")|Should -BeExactly ((@($windows.combinedText -split '\r?\n'|Where-Object {$_ -match '^(hash|signature)='})) -join "`n")
    }
    It 'returns a damaged applied record after a <Status> operation without touching client files' -Tag CatalogRecordDamage -ForEach @(
        @{Status='cancelled'},@{Status='restored'}) {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $expected=Get-ItlCatalogHash (Read-ItlProductProjectRecord applied)
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.knowledgeHash='knowledge-next'
        if($Status -eq 'restored'){
            $null=Invoke-ItlProductProjectClientApply $changed @()
            $null=Invoke-ItlProductProjectRecovery restore
        }else{
            Mock Write-ItlClientMcpEndpoints {throw 'injected preflight failure'}
            {Invoke-ItlProductProjectClientApply $changed $requests}|Should -Throw '*preflight failure*'
            (Invoke-ItlProductProjectRecovery cancel).status|Should -Be cancelled
            Mock Write-ItlClientMcpEndpoints { & $LowLevelWriter @PesterBoundParameters }
        }
        (Read-ItlProductProjectRecord operation).status|Should -Be $Status
        $path=Get-ItlProductProjectPath applied
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('new.invalid','new.damaged'))
        $damagedBytes=Get-ItlMcpFileState $path
        $clients=@((Join-Path $root '.codex/config.toml'),(Join-Path $root '.mcp.json'));$before=@($clients|ForEach-Object {Get-ItlMcpFileState $_})
        {Invoke-ItlProductProjectClientApply $changed @()}|Should -Throw '*CATALOG_LOCAL_RECORD_DAMAGED: applied*'
        $restored=Invoke-ItlProductProjectRecovery restore
        $restored.status|Should -Be restored
        (Get-ItlMcpFileState $restored.retainedRecord)|Should -BeExactly $damagedBytes
        (Get-ItlCatalogHash (Read-ItlProductProjectRecord applied))|Should -BeExactly $expected
        @($clients|ForEach-Object {Get-ItlMcpFileState $_})|Should -Be $before
        (Invoke-ItlProductProjectClientApply $changed @()).status|Should -Be configured
    }
    It 'sets a damaged operation record aside on explicit cancel and then completes the original apply' -Tag CatalogRecordDamage {
        $null=Invoke-ItlProductProjectClientApply $context $requests
        $path=Get-ItlProductProjectPath operation
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('new.invalid','new.damaged'))
        $bytes=Get-ItlMcpFileState $path
        $changed=ConvertTo-ItlCatalogCanonicalValue $context;$changed.knowledgeHash='knowledge-next'
        {Invoke-ItlProductProjectClientApply $changed @()}|Should -Throw '*CATALOG_LOCAL_RECORD_DAMAGED: operation*-CatalogAction cancel*'
        $status=Invoke-ItlProductProjectRecovery status
        $status.status|Should -Be invalid-operation
        $status.continuation|Should -Match '-CatalogAction cancel'
        # Another running operation keeps its record.
        $lock=Get-Agent1cLifecycleLockPath -WorktreePath $root
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $lock))
        $held=[IO.File]::Open($lock,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
        try{{Invoke-ItlProductProjectRecovery cancel}|Should -Throw '*CATALOG_OPERATION_BUSY*'}finally{$held.Dispose()}
        (Get-ItlMcpFileState $path)|Should -BeExactly $bytes
        $cancel=Invoke-ItlProductProjectRecovery cancel
        $cancel.status|Should -Be record-set-aside
        (Get-ItlMcpFileState $cancel.retainedRecord)|Should -BeExactly $bytes
        (Read-ItlClientMcpEntries codex).code.url|Should -Be 'https://new.invalid'
        (Invoke-ItlProductProjectClientApply $changed @()).status|Should -Be configured
    }
    It 'leaves only a request when cancel meets a running operation that has written nothing' -Tag CatalogRecordDamage {
        Mock Write-ItlClientMcpEndpoints {throw 'injected preflight failure'}
        {Invoke-ItlProductProjectClientApply $context $requests}|Should -Throw '*preflight failure*'
        $lock=Get-Agent1cLifecycleLockPath -WorktreePath $root
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $lock))
        $held=[IO.File]::Open($lock,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
        try{(Invoke-ItlProductProjectRecovery cancel).status|Should -Be cancel-requested}finally{$held.Dispose()}
        (Read-ItlProductProjectRecord operation).status|Should -Be prepared
        (Read-ItlProductProjectRecord cancel).operationId|Should -Be (Read-ItlProductProjectRecord operation).operationId
        (Invoke-ItlProductProjectRecovery cancel).status|Should -Be cancelled
    }
    It 'continues the original startup after a record without a checksum was damaged outside its context' -Tag CatalogRecordDamage {
        # 2026-12-23 PM5 1-branch6: re-encoded signatures raised a client
        # conflict, and resume, restore and cancel all returned to it.
        $snapshot=New-StartupCatalogFixture
        $snapshot.inputGitObjectIds=@{'registry.json'= ('3'*40);'catalog/catalog.json'= ('1'*40);'catalog/product-relations.json'= ('2'*40)}
        $binding=@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId='fixture';productId='corp'}
        $null=Invoke-ItlProductProjectClientApply $context @() -BindProject -DesiredBinding $binding
        Mock Read-ItlProductProjectSnapshot {return $snapshot}
        Mock Read-Vibecoding1cMcpRegistry {return $snapshot.registry}
        Mock Get-Vibecoding1cMcpCurrentEndpoints {return @()}
        Mock Select-Vibecoding1cMcpManifestServers {return @()}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        $prior=Read-ItlProductProjectRecord applied
        $path=Get-ItlProductProjectPath applied
        Remove-RecordChecksum applied
        Write-Utf8TextAtomic $path ((Read-Utf8Text $path).Replace('\"https://source.invalid/mcp\"','\"https://source.РёРЅРІР°Р»РёРґ/mcp\"'))
        $clients=@(@(Get-ItlClientMcpConfigPaths codex)+@(Get-ItlClientMcpConfigPaths claude-code)|Where-Object {Test-Path -LiteralPath $_});$before=@($clients|ForEach-Object {Get-ItlMcpFileState $_})
        $snapshot['checkedNoOpInputs']=Get-ItlProductProjectNoOpInputs $prior.proof
        $snapshot.catalogRevision=('b'*40);$snapshot.inputGitObjectIds['registry.json']=('4'*40);$snapshot.registry['publishedAt']='publisher-only'
        Invoke-Vibecoding1cMcpRegistryOperation {{Initialize-ItlProductProjectContext}|Should -Throw '*CATALOG_CLIENT_CONFLICT*'}
        $operation=Read-ItlProductProjectRecord operation
        $operation.status|Should -Be prepared
        {Invoke-ItlProductProjectRecovery resume}|Should -Throw '*CATALOG_CLIENT_CONFLICT*'
        {Invoke-ItlProductProjectRecovery restore}|Should -Throw '*CATALOG_CLIENT_CONFLICT*'
        (Invoke-ItlProductProjectRecovery status).continuation|Should -Match '-CatalogAction resume, or cancel'
        $cancel=Invoke-ItlProductProjectRecovery cancel
        $cancel.status|Should -Be cancelled
        $cancel.operationId|Should -Be $operation.operationId
        $cancel.continuation|Should -Match '-CatalogAction sync'
        $cancel.continuation|Should -Match '-CatalogDecision keep-local'
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext -Decision keep-local}
        Invoke-Vibecoding1cMcpRegistryOperation {Initialize-ItlProductProjectContext}
        (Read-ItlProductProjectRecord operation).status|Should -Be completed
        $after=Read-ItlProductProjectRecord applied
        $after.catalogRevision|Should -Be ('b'*40)
        (Get-ItlCatalogHash $after.proof)|Should -BeExactly (Get-ItlCatalogHash $prior.proof)
        @($clients|ForEach-Object {Get-ItlMcpFileState $_})|Should -Be $before
    }
}
