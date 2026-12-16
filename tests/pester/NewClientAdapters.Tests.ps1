Describe 'ZCode and MiMo Code project adapters' {
    BeforeAll {
        $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $helperPath = Join-Path $repoRoot '.agents\skills\1c-workflow\scripts\agent-1c.ps1'
    }

    It 'reports twelve concrete clients without claiming a configured file proves runtime callability' {
        $root = Join-Path $TestDrive ('Capability project ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"aiRules":{"tools":["zcode","mimocode","cline"]}}', [Text.UTF8Encoding]::new($false))
        $reports = & {
            . $helperPath -ProjectRoot $root -Action help *> $null
            [pscustomobject]@{
                count = @(Get-SupportedAgentTargets).Count
                zcode = Get-ItlClientCapabilityReport -Client zcode
                mimo = Get-ItlClientCapabilityReport -Client mimocode
                cline = Get-ItlClientCapabilityReport -Client cline
            }
        }
        $reports.count | Should -Be 12
        $reports.zcode.mcp | Should -Match 'mcp.servers'
        $reports.mimo.mcp | Should -Match '\.mimocode/mimocode.json'
        $reports.cline.runtimeVariant | Should -Match 'CLI.*editor'
        $reports.zcode.evidence | Should -Match 'static'
        $reports.mimo.model | Should -Match 'unverified'
    }

    It 'restores <client> settings and ownership after an interrupted gateway transition and preserves a late edit on retry' -ForEach @(
        @{client='zcode'},@{client='mimocode'}
    ) {
        $root=Join-Path $TestDrive ('Проверка отката '+$client)
        [void][IO.Directory]::CreateDirectory((Join-Path $root '.agent-1c/mcp/code-mode'))
        & {
            param($selected)
            git init --quiet -- $root
            if ($LASTEXITCODE) { throw 'Cannot prepare snapshot repository.' }
            . $helperPath -ProjectRoot $root -Action help *> $null
            $config=Join-Path $root (Get-ItlClientAdapter $selected).mcpPath
            Write-Utf8TextAtomic $config '{"user":"original"}'
            $direct=@{name='owned';transport='remote';url='https://owner.invalid/mcp'}
            $null=Write-ItlClientMcpEndpointSet @(@{client=$selected;owner='vibecoding1c';endpoints=@($direct)})
            $owner=Get-ItlManagedMcpStatePath
            $initial=@(Get-ItlMcpFileState $config;Get-ItlMcpFileState $owner)
            $bin=Join-Path $root 'never launched.exe'
            Write-Utf8TextAtomic $bin 'fixture'
            $sha=(Get-FileHash $bin).Hash.ToLowerInvariant()
            $hash=Get-StringSha256 '{}'
            Write-Utf8TextAtomic (Join-Path $root ".agent-1c/mcp/code-mode/$hash.json") '{}'
            $ptr=@{sha256=$hash;binarySha256=$sha;memory=$false;map='ITL [graph]'}
            if ($selected -eq 'mimocode') {
                $ptr.startupFileHash=Get-StringSha256 $ptr.map
                Write-Utf8TextAtomic (Join-Path $root (Get-ItlMiMoStartupPath $ptr)) $ptr.map
            }
            $ep=@{name='itl';transport='stdio';command=$bin;args=@('--binary-sha256',$sha,'--managed-state',$owner,'--client',$selected)}
            $requests=@(
                [pscustomobject]@{client=$selected;owner='vibecoding1c';endpoints=@()}
                [pscustomobject]@{client=$selected;owner='itl-code-mode';endpoints=@($ep);codeMode=$ptr}
            )
            $paths=@(Get-WorkflowUpdateSnapshotRelativePaths -SourceRoot $repoRoot -Clients @($selected))
            $inputs=@((Get-ItlClientAdapter $selected).mcpPath,'.agent-1c/mcp/client-managed.json')
            foreach ($path in $inputs) { $paths | Should -Contain $path }
            $snapshot=New-WorkflowUpdateRollbackSnapshot -RelativePaths $inputs -SnapshotParent (Join-Path $root '.agent-1c/snapshots/workflow-update')
            $stop={param($intent) if ($intent.owner -eq 'itl-code-mode') {throw 'fixture interruption'} }
            { Write-ItlClientMcpEndpointSet $requests -OnBeforeWrite $stop -PreserveUserChanges } | Should -Throw '*fixture interruption*'
            (Read-ItlClientMcpEntries $selected).Contains('owned') | Should -BeFalse
            Restore-WorkflowUpdateRollbackSnapshot $snapshot
            @(Get-ItlMcpFileState $config;Get-ItlMcpFileState $owner) | Should -Be $initial
            $plan=Write-ItlClientMcpEndpointSet $requests -ReturnPlan -PreserveUserChanges
            Write-Utf8TextAtomic $config ((Read-Utf8Text $config).Replace('original','late edit'))
            $edited=Get-ItlMcpFileState $config
            { Write-ItlClientMcpEndpointSet $requests -ExpectedInputStates $plan.fileStates -ExpectedOwnerState $plan.ownerState -PreserveUserChanges } | Should -Throw '*CLIENT_MCP_PREVIEW_CHANGED*'
            Test-ItlMcpFailurePreservesCurrentState 'CLIENT_MCP_PREVIEW_CHANGED: input changed' | Should -BeTrue
            Get-ItlMcpFileState $config | Should -BeExactly $edited
            Get-ItlMcpFileState $owner | Should -BeExactly $initial[1]
            # After the durable intent the same edit has a different owner error.
            $editAfterIntent={param($intent) if ($intent.step -eq 0) {
                Write-Utf8TextAtomic $config ((Read-Utf8Text $config).Replace('late edit','later edit'))
            }}
            { Write-ItlClientMcpEndpointSet $requests -OnBeforeWrite $editAfterIntent -PreserveUserChanges } | Should -Throw '*CLIENT_MCP_FINAL_SET_CHANGED*'
            (Read-Utf8Text $config | ConvertFrom-Json).user | Should -BeExactly 'later edit'
            Get-ItlMcpFileState $owner | Should -BeExactly $initial[1]
            $null=Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges
            $after=Get-ItlMcpFileState $config
            $null=Write-ItlClientMcpEndpointSet $requests -PreserveUserChanges
            Get-ItlMcpFileState $config | Should -BeExactly $after
            (Read-Utf8Text $config | ConvertFrom-Json).user | Should -BeExactly 'later edit'
            @((Read-ItlClientMcpEntries $selected).Keys) | Should -Be @('itl')
            @(Get-ItlManagedMcpOwnerKeys -Client $selected -Owner itl-code-mode) | Should -Be @('itl')
        } $client
    }

    It 'keeps user JSON while rendering the native nested ZCode MCP schema' {
        $root = Join-Path $TestDrive ('ZCode проект ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"aiRules":{"tools":["zcode"]}}', [Text.UTF8Encoding]::new($false))
        $configPath = Join-Path $root '.zcode/config.json'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $configPath) | Out-Null
        [IO.File]::WriteAllText($configPath, '{"keep":"user","mcp":{"keep":"nested","servers":{"custom":{"type":"http","url":"https://custom.invalid"}}}}', [Text.UTF8Encoding]::new($false))
        $result = & {
            . $helperPath -ProjectRoot $root -Action help *> $null
            $endpoints = @(
                [pscustomobject]@{ name='itl-local'; command='C:\Путь с пробелами\mcp.exe'; args=@('--safe'); transport='stdio' },
                [pscustomobject]@{ name='itl-remote'; url='https://itl.invalid/mcp'; transport='remote' }
            )
            Write-ItlClientMcpEndpoints -Client zcode -Owner test -Endpoints $endpoints | Out-Null
            $firstText = Read-Utf8Text -Path $configPath
            Write-ItlClientMcpEndpoints -Client zcode -Owner test -Endpoints $endpoints | Out-Null
            [pscustomobject]@{ entries = Read-ItlClientMcpEntries -Client zcode; firstText = $firstText; secondText = (Read-Utf8Text -Path $configPath) }
        }
        $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $config.keep | Should -Be 'user'
        $config.mcp.keep | Should -Be 'nested'
        $config.mcp.servers.custom.url | Should -Be 'https://custom.invalid'
        $config.mcp.servers.'itl-local'.type | Should -Be 'stdio'
        $config.mcp.servers.'itl-local'.command | Should -Be 'C:\Путь с пробелами\mcp.exe'
        $config.mcp.servers.'itl-remote'.type | Should -Be 'http'
        @($result.entries.Keys) | Should -Contain 'custom'
        $result.secondText | Should -BeExactly $result.firstText
    }

    It 'uses MiMo project configuration and preserves user settings and MCP servers' {
        $root = Join-Path $TestDrive ('MiMo проект ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"aiRules":{"tools":["mimocode"]}}', [Text.UTF8Encoding]::new($false))
        $configPath = Join-Path $root '.mimocode/mimocode.json'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $configPath) | Out-Null
        [IO.File]::WriteAllText($configPath, '{"model":"user-model","mcp":{"custom":{"type":"remote","url":"https://custom.invalid"}}}', [Text.UTF8Encoding]::new($false))
        & {
            . $helperPath -ProjectRoot $root -Action help *> $null
            Write-ItlClientMcpEndpoints -Client mimocode -Owner test -Endpoints @([pscustomobject]@{ name='itl-remote'; url='https://itl.invalid/mcp'; transport='remote' }) | Out-Null
        }
        $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $config.model | Should -Be 'user-model'
        $config.mcp.custom.url | Should -Be 'https://custom.invalid'
        $config.mcp.'itl-remote'.type | Should -Be 'remote'
        $config.mcp.'itl-remote'.enabled | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $root 'mimocode.json') | Should -BeFalse
    }

    It 'preserves an existing MiMo JSONC config instead of writing a competing JSON file' {
        $root = Join-Path $TestDrive ('MiMo JSONC ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c'),(Join-Path $root '.mimocode') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"aiRules":{"tools":["mimocode"]}}', [Text.UTF8Encoding]::new($false))
        $jsoncPath = Join-Path $root '.mimocode/mimocode.jsonc'
        [IO.File]::WriteAllText($jsoncPath, "{ // user comment`n  `"model`": `"custom`"`n}", [Text.UTF8Encoding]::new($false))
        $before = (Get-FileHash -LiteralPath $jsoncPath -Algorithm SHA256).Hash
        $message = & {
            . $helperPath -ProjectRoot $root -Action help *> $null
            try { Write-ItlClientMcpEndpoints -Client mimocode -Owner test -Endpoints @([pscustomobject]@{ name='itl'; url='https://itl.invalid'; transport='remote' }) | Out-Null }
            catch { $_.Exception.Message }
        }
        $message | Should -Match 'MIMOCODE_CONFIG_COLLISION'
        (Get-FileHash -LiteralPath $jsoncPath -Algorithm SHA256).Hash | Should -Be $before
        Test-Path -LiteralPath (Join-Path $root '.mimocode/mimocode.json') | Should -BeFalse
    }
}
