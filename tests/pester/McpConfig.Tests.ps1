Describe "1C workflow MCP config checks" {
    It 'validates planned additional MCP keys while rejecting arbitrary extras and missing ready endpoints' {
        $root = Join-Path $TestDrive 'MCP integrity'
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        Set-Content -LiteralPath (Join-Path $root '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
        & {
            . $HelperPath -ProjectRoot $root -Action help *> $null
            function Get-AgentTargets { @('kilocode') }
            function Get-AiRules1cMcpExpectedClientKeys { @('ready') }
            function Get-ItlClientMcpEndpointKeys { @('ready','planned-mask') }
            function Get-ItlManagedMcpOwnerKeys { @('ready','planned-mask') }
            { Assert-AiRules1cMcpReconcileIntegrity -ExpectedClientNames @('ready') } | Should -Throw '*unexpectedManaged*planned-mask*'
            { Assert-AiRules1cMcpReconcileIntegrity -ExpectedClientNames @('ready') -PlannedOwnedKeys @{kilocode=@('ready','planned-mask')} } | Should -Not -Throw
            function Get-ItlManagedMcpOwnerKeys { @('ready','planned-mask','unexpected') }
            { Assert-AiRules1cMcpReconcileIntegrity -ExpectedClientNames @('ready') -PlannedOwnedKeys @{kilocode=@('ready','planned-mask')} } | Should -Throw '*unexpectedManaged*unexpected*'
            function Get-ItlClientMcpEndpointKeys { @('planned-mask') }
            function Get-ItlManagedMcpOwnerKeys { @('planned-mask') }
            { Assert-AiRules1cMcpReconcileIntegrity -ExpectedClientNames @('ready') -PlannedOwnedKeys @{kilocode=@('planned-mask')} } | Should -Throw '*missingClient*ready*missingManaged*ready*'
        }
    }

    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = $context.HelperPath
        $HelperModulePaths = $context.HelperModulePaths
        $LauncherPath = $context.LauncherPath
        $InstallerPath = $context.InstallerPath
        $McpHostPath = $context.McpHostPath
        $McpHostDumpPath = $context.McpHostDumpPath
        $HelperText = $context.HelperText
        $LauncherText = $context.LauncherText
        $McpHostText = $context.McpHostText
        function Write-McpFixturePackage {
            param([string]$Root,[object]$Lock)
            $folder=Join-Path $Root 'templates'
            [void][IO.Directory]::CreateDirectory($folder)
            [IO.File]::WriteAllText((Join-Path $folder 'dependency-lock.json'),($Lock|ConvertTo-Json -Depth 100),[Text.UTF8Encoding]::new($false))
        }

        function New-McpCfeFixturePackage {
            param([string]$ClientPath,[string]$ExtensionPath,[string]$ExtensionVersion)
            $lock=Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/dependency-lock.json') -Raw -Encoding UTF8|ConvertFrom-Json
            foreach($pair in @(@('clientMcp',$ClientPath,'v0.6.5'),@('vaExtension',$ExtensionPath,$ExtensionVersion))) {
                $entry=$lock.dependencies.vanessaMcp.($pair[0])
                $entry.version=$pair[2]
                $entry.assetName=Split-Path -Leaf $pair[1]
                $entry.sha256=(Get-FileHash -LiteralPath $pair[1] -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            # The scoped build archive must describe this fixture's paired CFE,
            # rather than the real package archive inherited from Targeted.
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archivePath=Join-Path (Split-Path -Parent (Split-Path -Parent $ExtensionPath)) 'paired-fixture.zip'
            [IO.Compression.ZipFile]::CreateFromDirectory((Split-Path -Parent $ExtensionPath),$archivePath)
            $lock.dependencies.vanessaAutomation.sha256=(Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
            $lock.dependencies.vanessaAutomation.url=([Uri]$archivePath).AbsoluteUri
            return $lock
        }
    }

    It "discovers SPPR in the host registry and writes a remote client without local provisioning" -Tag Sppr {
        $root = Join-Path $TestDrive 'СППР подключение с пробелом'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $registryRoot = Join-Path $root 'registry'
        New-Item -ItemType Directory -Path $registryRoot -Force | Out-Null
        $endpoint = @{ id = 'sppr'; scope = 'global'; family = 'vibecoding1c'; provider = 'remote'; name = 'sppr-knowledge'; hostId = 'dev-ermakov'; url = 'http://dev-ermakov:18007/mcp'; endpointMode = 'direct'; health = 'running' }
        @{ schemaVersion = 1; host = @{ hostId = 'dev-ermakov' }; configurations = @(); servers = @($endpoint) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $registryRoot 'registry.json') -Encoding UTF8
        & {
            . $HelperPath -ProjectRoot $root -Action help -McpServerId sppr -McpProvider local *> $null
            function Get-Vibecoding1cMcpRegistryRoot { return $registryRoot }
            function Test-Vibecoding1cMcpBookStackVirtualServerEnabled { return $false }
            function Test-Vibecoding1cMcpMantisTicketVirtualServerEnabled { return $false }
            function Ensure-Vibecoding1cMcpRegistry { }
            $manifest = Add-Vibecoding1cMcpVirtualServersToManifest -Manifest @{ servers = @() }
            @($manifest.servers).Count | Should -Be 1
            $server = $manifest.servers[0]
            $server.id | Should -Be 'sppr'
            $server.scope | Should -Be 'global'
            (Get-Vibecoding1cMcpSelectedProvider -Server $server -Selection @{ defaultProvider = 'local' }) | Should -Be 'remote'
            (Test-Vibecoding1cMcpServerNeedsRemoteConfig -Server $server) | Should -BeFalse
            $selection = @{ servers = @(@{ id = 'sppr'; enabled = $true; provider = 'remote'; hostId = 'dev-ermakov' }) }
            function Read-Vibecoding1cMcpSelection { return $selection }
            $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
            $runtime.url | Should -Be $endpoint.url
            $path = Join-Path $root 'config.toml'
            Set-Content -LiteralPath $path -Value @('[mcp_servers.external]', 'url = "http://external.test/mcp"') -Encoding UTF8
            Write-Vibecoding1cMcpCodexConfig -Path $path -BlockId 'fixture-sppr' -Endpoints @($runtime)
            $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8
            $text | Should -Match 'mcp_servers."sppr-knowledge"'
            $text | Should -Match 'http://dev-ermakov:18007/mcp'
            $text | Should -Not -Match ':22007/'
            $text | Should -Match 'http://external.test/mcp'
            $text | Should -Not -Match 'password|credential|collector|odata'
        }
    }

    It "discovers 1C Document Management in the host registry as a shared read-only gateway source" -Tag DocumentManagement {
        $root = Join-Path $TestDrive 'Документооборот через ITL'
        $registryRoot = Join-Path $root 'registry'
        New-Item -ItemType Directory -Path $registryRoot -Force | Out-Null
        $endpoint = @{ id = 'document-management'; scope = 'global'; family = 'vibecoding1c'; provider = 'remote'; name = 'itl-document-management-mcp'; hostId = 'doc-host'; url = 'http://doc-host:18009/mcp'; endpointMode = 'direct'; health = 'running' }
        @{ schemaVersion = 1; host = @{ hostId = 'doc-host' }; configurations = @(); servers = @($endpoint) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $registryRoot 'registry.json') -Encoding UTF8
        & {
            . $HelperPath -ProjectRoot $root -Action help -McpServerId document-management -McpProvider local *> $null
            function Get-Vibecoding1cMcpRegistryRoot { return $registryRoot }
            function Test-Vibecoding1cMcpBookStackVirtualServerEnabled { return $false }
            function Test-Vibecoding1cMcpMantisTicketVirtualServerEnabled { return $false }
            function Ensure-Vibecoding1cMcpRegistry { }
            $manifest = Add-Vibecoding1cMcpVirtualServersToManifest -Manifest @{ servers = @() }
            @($manifest.servers).Count | Should -Be 1
            $server = $manifest.servers[0]
            $server.id | Should -Be 'document-management'
            $server.scope | Should -Be 'global'
            (Get-Vibecoding1cMcpSelectedProvider -Server $server -Selection @{ defaultProvider = 'local' }) | Should -Be 'remote'
            (Test-Vibecoding1cMcpServerNeedsRemoteConfig -Server $server) | Should -BeFalse
            (Get-Vibecoding1cMcpAiRules1cClientName -ServerId 'document-management') | Should -Be 'itl-document-management-mcp'
            $selection = @{ servers = @(@{ id = 'document-management'; enabled = $true; provider = 'remote'; hostId = 'doc-host' }) }
            function Read-Vibecoding1cMcpSelection { return $selection }
            $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
            $runtime.url | Should -Be $endpoint.url
            $runtime.scope | Should -Be 'global'
        }
    }

    It "refreshes the registry before discovering a newly published SPPR during MCP setup" -Tag Sppr {
        $root = Join-Path $TestDrive 'СППР обновление с пробелом'
        $publisher = Join-Path $root 'published registry'
        $registryRoot = Join-Path $root 'local registry'
        New-Item -ItemType Directory -Path $publisher -Force | Out-Null
        & git init --quiet $publisher
        & git -C $publisher config user.email 'test@example.com'
        & git -C $publisher config user.name 'Test User'
        @{ schemaVersion = 1; configurations = @(); servers = @() } | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath (Join-Path $publisher 'registry.json') -Encoding UTF8
        & git -C $publisher add registry.json
        & git -C $publisher commit --quiet -m 'initial registry'
        & git clone --quiet $publisher $registryRoot

        $endpoint = @{ id = 'sppr'; scope = 'global'; family = 'vibecoding1c'; provider = 'remote'; name = 'sppr-knowledge'; hostId = 'dev-ermakov'; url = 'http://dev-ermakov:18007/mcp'; health = 'running' }
        @{ schemaVersion = 1; host = @{ hostId = 'dev-ermakov' }; configurations = @(); servers = @($endpoint) } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $publisher 'registry.json') -Encoding UTF8
        & git -C $publisher add registry.json
        & git -C $publisher commit --quiet -m 'publish SPPR'

        & {
            . $HelperPath -ProjectRoot $root -Action help *> $null
            function Get-Vibecoding1cMcpRegistryRoot { return $registryRoot }
            function Test-Vibecoding1cMcpRegistryPathOverride { return $false }
            function Get-Vibecoding1cMcpRegistryRepo { return $publisher }
            function Test-Vibecoding1cMcpBookStackVirtualServerEnabled { return $false }
            function Test-Vibecoding1cMcpMantisTicketVirtualServerEnabled { return $false }
            function Read-Vibecoding1cMcpManifest { return (Add-Vibecoding1cMcpVirtualServersToManifest -Manifest @{ servers = @() }) }
            function Get-Vibecoding1cMcpTargetScopes { return @('global') }
            function Get-Vibecoding1cMcpSelectionPath { return (Join-Path $root 'selection.json') }
            Set-Content -LiteralPath (Get-Vibecoding1cMcpSelectionPath) -Value '{}' -Encoding UTF8
            @(Select-Vibecoding1cMcpManifestServers | Where-Object { $_.id -eq 'sppr' }).Count | Should -Be 0
            $selection = [pscustomobject]@{ defaultProvider = 'local'; servers = @() }
            (Get-Vibecoding1cMcpSelectionCompleteness -Selection $selection -RefreshRegistry).isComplete | Should -BeTrue
            @(Select-Vibecoding1cMcpManifestServers | Where-Object { $_.id -eq 'sppr' }).Count | Should -Be 1
        }
    }

    It "recovers a managed stale URL from a fresh registry and reports the client attachment boundary" {
        $root = Join-Path $TestDrive 'Восстановление адреса MCP'
        $publisher = Join-Path $TestDrive 'Новый реестр с пробелом'
        $registryRoot = Join-Path $TestDrive 'Локальный реестр с пробелом'
        New-Item -ItemType Directory -Force -Path $publisher, (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"aiRules":{"tools":["codex","claude-code"]}}', [Text.UTF8Encoding]::new($false))
        & git init --quiet $publisher
        & git -C $publisher config user.email test@example.com
        & git -C $publisher config user.name Test
        $endpoint = @{id='docs';scope='global';family='vibecoding1c';provider='remote';name='1C-docs-mcp';hostId='chosen';url='https://old.invalid/mcp';status='running'}
        @{schemaVersion=1;host=@{hostId='chosen'};servers=@($endpoint);configurations=@()} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $publisher 'registry.json') -Encoding UTF8
        & git -C $publisher add registry.json
        & git -C $publisher commit --quiet -m old
        & git clone --quiet $publisher $registryRoot
        & {
            # Two clients are attached; the executing one must be named.
            . $HelperPath -ProjectRoot $root -Action help -AgentTarget codex *> $null
            function Get-Vibecoding1cMcpRegistryRoot { $registryRoot }
            function Test-Vibecoding1cMcpRegistryPathOverride { $false }
            function Get-Vibecoding1cMcpRegistryRepo { $publisher }
            function Read-Vibecoding1cMcpManifest { @{servers=@(@{id='docs';scope='global';name='1C-docs-mcp'})} }
            function Get-Vibecoding1cMcpTargetScopes { @('global') }
            function Get-Vibecoding1cMcpCurrentEndpoints { @() }
            function Write-ItlOnDemandMcpClientConfig { return $null }
            function Sync-ItlUiToolsMcp { return $null }
            Write-Vibecoding1cMcpSelection -Selection @{defaultProvider='remote';servers=@(@{id='docs';provider='remote';enabled=$true;hostId='chosen'})}
            Write-Vibecoding1cMcpClientConfig -Client claude-code *> $null
            (Read-ItlClientMcpEntries -Client claude-code).'1C-docs-mcp'.url | Should -Be 'https://old.invalid/mcp'
            $endpoint.url = 'https://new.invalid/mcp'
            @{schemaVersion=1;host=@{hostId='chosen'};servers=@($endpoint);configurations=@()} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $publisher 'registry.json') -Encoding UTF8
            & git -C $publisher add registry.json
            & git -C $publisher commit --quiet -m new
            $report = @(Sync-ItlClientMcpConfig -Client claude-code 6>&1) -join [Environment]::NewLine
            (Read-ItlClientMcpEntries -Client claude-code).'1C-docs-mcp'.url | Should -Be 'https://new.invalid/mcp'
            (Read-Vibecoding1cMcpSelection).servers[0].hostId | Should -Be chosen
            $report | Should -Match 'does not attach servers to an already open chat'
        }
    }

    It "treats remote endpoints without branch fingerprints as shared rather than stale" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            [pscustomobject]@{
                remote = Get-Vibecoding1cMcpEndpointFreshness -Endpoint ([pscustomobject]@{ provider = "remote"; sourceFingerprint = "" })
                local = Get-Vibecoding1cMcpEndpointFreshness -Endpoint ([pscustomobject]@{ provider = "local"; sourceFingerprint = "" })
            }
        }

        $result.remote | Should -Be "remote-shared"
        $result.local | Should -Be "unknown"
    }

    It "offers one bulk provider choice" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:Answers = @("", "each")
            function Read-Host { return $script:Answers[0] }
            $defaultMode = Read-Vibecoding1cMcpProviderSelectionMode
            $script:Answers = @("each")
            $eachMode = Read-Vibecoding1cMcpProviderSelectionMode
            [pscustomobject]@{
                defaultMode = $defaultMode
                eachMode = $eachMode
            }
        }

        $result.defaultMode | Should -Be "remote"
        $result.eachMode | Should -Be "each"
    }

    It "requires an explicit configuration choice even for one server option and allows skipping it" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:registry = [pscustomobject]@{
                configurations = @(
                    [pscustomobject]@{ configId = "only-config"; title = "Only"; configurationVersion = "5.0.2.113" },
                    [pscustomobject]@{ configId = "graph-only"; title = "Graph"; configurationVersion = "5.0.2.114" }
                )
                servers = @(
                    [pscustomobject]@{ id = "code"; scope = "project"; family = "vibecoding1c"; configId = "only-config"; hostId = "host-a"; url = "http://host-a/code"; health = "running" },
                    [pscustomobject]@{ id = "graph"; scope = "project"; family = "vibecoding1c"; configId = "graph-only"; hostId = "host-a"; url = "http://host-a/graph"; health = "running" }
                )
            }
            $script:answers = @("1", "0")
            $script:answerIndex = 0
            function Ensure-Vibecoding1cMcpRegistry {}
            function Read-Vibecoding1cMcpRegistry { return $script:registry }
            function Test-InteractiveInputAvailable { return $true }
            function Read-Host {
                $answer = $script:answers[$script:answerIndex]
                $script:answerIndex++
                return $answer
            }
            $server = [pscustomobject]@{ id = "code"; scope = "project" }
            [pscustomobject]@{
                selected = Read-Vibecoding1cMcpRemoteConfigChoice -Server $server -Selection ([pscustomobject]@{}) -AllowSkip
                skipped = Read-Vibecoding1cMcpRemoteConfigChoice -Server $server -Selection ([pscustomobject]@{}) -AllowSkip
                prompts = $script:answerIndex
            }
        }

        $result.selected | Should -Be "only-config"
        $result.skipped | Should -Be ""
        $result.prompts | Should -Be 2
    }

    It "collects an incomplete init selection before unattended work starts" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:completenessCalls = 0
            $script:setAllowPrompt = $null

            function Write-Section { param([string]$Text) }
            function Ensure-GitIgnore {}
            function Invoke-Vibecoding1cMcpSetupSelectionInheritance {}
            function Read-Vibecoding1cMcpSelection { return [pscustomobject]@{} }
            function Get-Vibecoding1cMcpSelectionCompleteness {
                param([object]$Selection, [switch]$RefreshRegistry)
                $script:completenessCalls++
                if ($script:completenessCalls -eq 1) {
                    return [pscustomobject]@{ isComplete = $false; reasons = @("selection file is missing") }
                }
                return [pscustomobject]@{ isComplete = $true; reasons = @() }
            }
            function Set-Vibecoding1cMcpSelection {
                param([bool]$AllowPrompt)
                $script:setAllowPrompt = $AllowPrompt
            }

            Prepare-Vibecoding1cMcpSelectionForInit -AllowPrompt:$true 6>$null
            [pscustomobject]@{
                completenessCalls = $script:completenessCalls
                setAllowPrompt = $script:setAllowPrompt
            }
        }

        $result.completenessCalls | Should -Be 2
        $result.setAllowPrompt | Should -BeTrue
    }

    It "refuses an incomplete saved selection instead of prompting during unattended setup" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:setCalled = $false

            function Write-Section { param([string]$Text) }
            function Ensure-GitIgnore {}
            function Invoke-Vibecoding1cMcpSetupSelectionInheritance {}
            function Read-Vibecoding1cMcpSelection { return [pscustomobject]@{} }
            function Get-Vibecoding1cMcpSelectionCompleteness {
                param([object]$Selection, [switch]$RefreshRegistry)
                return [pscustomobject]@{ isComplete = $false; reasons = @("code/project has no configId") }
            }
            function Set-Vibecoding1cMcpSelection { $script:setCalled = $true }

            try {
                Setup-Vibecoding1cMcp -AllowPrompt:$false 6>$null
                [pscustomobject]@{ error = "<none>"; setCalled = $script:setCalled }
            } catch {
                [pscustomobject]@{ error = $_.Exception.Message; setCalled = $script:setCalled }
            }
        }

        $result.error | Should -Match "VIBECODING1C_SELECTION_REQUIRED_DURING_UNATTENDED_SETUP"
        $result.setCalled | Should -BeFalse
    }

    It "passes prompt suppression through a complete unattended setup" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $script:startAllowPrompt = $null

            function Write-Section { param([string]$Text) }
            function Ensure-GitIgnore {}
            function Invoke-Vibecoding1cMcpSetupSelectionInheritance {}
            function Read-Vibecoding1cMcpSelection { return [pscustomobject]@{} }
            function Get-Vibecoding1cMcpSelectionCompleteness {
                param([object]$Selection, [switch]$RefreshRegistry)
                return [pscustomobject]@{ isComplete = $true; reasons = @() }
            }
            function Test-Vibecoding1cMcpSelectionNeedsLocalDistribution { return $false }
            function Refresh-Vibecoding1cMcpRegistry {}
            function Start-Vibecoding1cMcp {
                param([switch]$DistributionReady, [bool]$AllowPrompt)
                $script:startAllowPrompt = $AllowPrompt
            }
            function Show-Vibecoding1cMcpStatus {}

            Setup-Vibecoding1cMcp -AllowPrompt:$false 6>$null
            return $script:startAllowPrompt
        }

        $result | Should -BeFalse
    }

    It "starts ROCTUP with explicit dangerous-keyword keys: auto by default, per-call dialog only in confirm mode with a desktop" {
        $root = Join-Path $TestDrive 'ROCTUP запуск с пробелом'
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        Set-Content -LiteralPath (Join-Path $root '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
        $oldMode = [Environment]::GetEnvironmentVariable('ROCTUP_DATA_CHANGES', 'Process')
        $oldPrefixedMode = [Environment]::GetEnvironmentVariable('AGENT_1C_ROCTUP_DATA_CHANGES', 'Process')
        try {
            [Environment]::SetEnvironmentVariable('AGENT_1C_ROCTUP_DATA_CHANGES', $null, 'Process')
            $commands = & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                $state = [pscustomobject]@{ devBranchInfoBasePath = $root; infoBaseKind = 'file' }
                $artifact = Join-Path $root 'MCP_Toolkit.epf'
                $watchStarts = [Collections.Generic.List[int]]::new()
                function Test-ItlInteractiveDesktopSession { $desktop }
                function Start-EnterpriseBackground {
                    param($InfoBasePath, $InfoBaseKind, $User, $Password, $EnterpriseArgs)
                    [pscustomobject]@{ arguments = $EnterpriseArgs; windowMode = $mode; process = [Diagnostics.Process]::GetCurrentProcess() }
                }
                function Start-ItlOneCMainFrameWatch {
                    param([Diagnostics.Process]$Process)
                    $watchStarts.Add($Process.Id)
                    [Diagnostics.Process]::new()
                }
                $result = [ordered]@{}
                foreach ($dataChanges in @($null, 'confirm')) {
                    [Environment]::SetEnvironmentVariable('ROCTUP_DATA_CHANGES', $dataChanges, 'Process')
                    $key = $(if ($dataChanges) { $dataChanges } else { 'default' })
                    $desktop = $true
                    $mode = 'hidden'
                    $result["$key-interactive"] = (Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact -Port 6003).arguments
                    $mode = 'visible'
                    $result["$key-visible"] = (Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact -Port 6003).arguments
                    $desktop = $false
                    $mode = 'hidden'
                    $result["$key-service"] = (Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact -Port 6003).arguments
                }
                [Environment]::SetEnvironmentVariable('ROCTUP_DATA_CHANGES', ' AUTO ', 'Process')
                $result['explicit-auto'] = Get-RoctupMcpStartupCommand -Port 6003
                [Environment]::SetEnvironmentVariable('ROCTUP_DATA_CHANGES', 'ask', 'Process')
                $result['invalid'] = try { Get-RoctupMcpStartupCommand -Port 6003 } catch { $_.Exception.Message }
                $result['watchStarts'] = $watchStarts.ToArray()
                [pscustomobject]$result
            }
        } finally {
            [Environment]::SetEnvironmentVariable('ROCTUP_DATA_CHANGES', $oldMode, 'Process')
            [Environment]::SetEnvironmentVariable('AGENT_1C_ROCTUP_DATA_CHANGES', $oldPrefixedMode, 'Process')
        }
        # Omitted danger_* keys fall back to the processing's saved settings, so
        # every key is explicit. The default auto mode never opens a dialog:
        # Записать and privileged mode run, any other keyword is rejected at once.
        $auto = '/Cstartup;mode=embedded;port=6003;danger_confirm=false;danger_auto_write=true;danger_auto_priv=true'
        $commands.'default-interactive'[0] | Should -BeExactly '/Execute'
        $commands.'default-interactive'[1] | Should -BeExactly (Join-Path $root 'MCP_Toolkit.epf')
        $commands.'default-interactive'[2] | Should -BeExactly $auto
        $commands.'default-visible'[2] | Should -BeExactly $auto
        $commands.'default-service'[2] | Should -BeExactly $auto
        $commands.'explicit-auto' | Should -BeExactly $auto.Substring(2)
        # confirm keeps the per-call dialog only where a desktop can answer it.
        $commands.'confirm-interactive'[2] | Should -BeExactly '/Cstartup;mode=embedded;port=6003;danger_confirm=true;danger_auto_write=false;danger_auto_priv=false'
        $commands.'confirm-visible'[2] | Should -BeExactly $commands.'confirm-interactive'[2]
        $commands.'confirm-service'[2] | Should -BeExactly '/Cstartup;mode=embedded;port=6003;danger_confirm=false;danger_auto_write=false;danger_auto_priv=false'
        $commands.invalid | Should -Match '^ITL_ROCTUP_DATA_CHANGES_INVALID: .*''ask'''
        $commands.watchStarts | Should -HaveCount 2
        $commands.watchStarts | ForEach-Object { $_ | Should -Be $PID }
        $ondemandText = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents\skills\1c-workflow\scripts\lib\agent-1c.ondemand-mcp.ps1') -Raw -Encoding UTF8
        $ondemandText | Should -Match ([regex]::Escape('Start-RoctupMcpEnterprise -State $state -ArtifactPath $artifact.path -Port $port'))
        $ondemandText | Should -Not -Match 'startup;mode=embedded'
    }

    It "wires the ROCTUP on-demand facade, compatibility catalog, and token guardrails" {
        $entrypoint = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1")
        foreach ($action in @("install-roctup-mcp", "update-roctup-mcp", "start-roctup-mcp", "stop-roctup-mcp", "roctup-mcp-status")) {
            $entrypoint | Should -Not -Match ([regex]::Escape("`"$action`""))
        }

        $HelperText | Should -Match "Start-ItlOnDemandBackendInstance"
        $HelperText | Should -Match "itl-roctup-data"
        $HelperText | Should -Match "MCP_Toolkit.epf"
        $HelperText | Should -Match "MCP_Toolkit_x86.epf"
        $HelperText | Should -Match "MCP_Toolkit_linux.epf"
        $HelperText | Should -Match "ROCTUP_MCP_PORT_RANGE"
        $HelperText | Should -Match "6003"
        $HelperText | Should -Match "6102"
        $HelperText | Should -Match "startup;mode=embedded;port="
        $HelperText | Should -Match "Invoke-DevBranchDefaultMcpSetup"
        $HelperText | Should -Match "Write-ItlBranchMcpClientConfig"
        $HelperText | Should -Match "ROCTUP_MCP_REQUIRED"
        $HelperText | Should -Match "roctupMcpToolkit"
        $HelperText | Should -Match "assetName"
        $HelperText | Should -Match "Assert-DevBranchToolArtifactExportGuard"
        $HelperText | Should -Match "client_mcp"
        $HelperText | Should -Match "VAExtension"

        $devEnvTemplate = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")
        foreach ($name in @("ROCTUP_MCP_ENABLED=true", "ROCTUP_MCP_REQUIRED=false", "ROCTUP_MCP_INSTALL_ROOT=.agent-1c/tools/roctup-mcp-toolkit", "ROCTUP_MCP_PORT_RANGE=6003..6102", "ROCTUP_DATA_CHANGES=auto")) {
            $devEnvTemplate | Should -Match ([regex]::Escape($name))
        }
        # Branch MCP servers start on demand; no code reads an auto-start key.
        foreach ($name in @("ROCTUP_MCP_AUTO_START", "VANESSA_MCP_AUTO_START")) {
            $devEnvTemplate | Should -Not -Match ([regex]::Escape($name))
        }

        $dependencyLock = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dependency-lock.json") | ConvertFrom-Json
        $dependencyLock.dependencies.roctupMcpToolkit.version | Should -Be "v1.10.0"
        $dependencyLock.dependencies.roctupMcpToolkit.assetName | Should -Be "MCP_Toolkit.epf"
        $dependencyLock.dependencies.roctupMcpToolkit.url | Should -Match "/releases/download/v1.10.0/MCP_Toolkit.epf$"
        $dependencyLock.dependencies.roctupMcpToolkit.sha256 | Should -Be "03fd32f3d5bd556c98f30ee789f69ebdfbce8327205eb060af94d6752cd2ca18"
        $dependencyLock.dependencies.itlOndemandMcp.assetName | Should -Be "itl-ondemand-mcp-windows-amd64.exe"
        $dependencyLock.dependencies.itlOndemandMcp.sha256 | Should -Match '^[a-f0-9]{64}$'
        $clientComponentRoot = Join-Path $RepoRoot "third-party\client-mcp\v0.6.5-itl-r1"
        $clientManifestPath = Join-Path $clientComponentRoot "manifest.json"
        $clientManifest = Get-Content -LiteralPath $clientManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $clientPin = $dependencyLock.dependencies.vanessaMcp.clientMcp
        $clientManifest.component | Should -Be "clientMcp"
        $clientManifest.upstream.sha256 | Should -Be "d1093475a15e50a33ad48a64b61d09d1108b5a39328c73e6be17a5c914825e7f"
        $clientPin.version | Should -Be $clientManifest.compatibilityVersion
        $clientPin.assetName | Should -Be $clientManifest.artifact.fileName
        $clientPin.releaseTag | Should -Be $clientManifest.artifact.releaseTag
        $clientPin.downstreamRevision | Should -Be $clientManifest.downstreamRevision
        $clientPin.upstreamCommit | Should -Be $clientManifest.upstream.commit
        $clientPin.manifestSha256 | Should -Be (Get-FileHash -LiteralPath $clientManifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $clientPin.source | Should -Be "workflow-pinned"
        $clientPin.sha256 | Should -Match '^[a-f0-9]{64}$'
        $clientPin.sha256 | Should -Not -Be $clientManifest.upstream.sha256
        $releaseUrl = "https://github.com/xmentosx/1c-agent-workflow/releases/download/$($clientManifest.artifact.releaseTag)/"
        $clientPin.url | Should -Be ($releaseUrl + $clientManifest.artifact.fileName)
        $clientPin.correspondingSource.assetName | Should -Be $clientManifest.correspondingSource.fileName
        $clientPin.correspondingSource.releaseTag | Should -Be $clientManifest.artifact.releaseTag
        $clientPin.correspondingSource.url | Should -Be ($releaseUrl + $clientManifest.correspondingSource.fileName)
        $clientPin.correspondingSource.source | Should -Be "workflow-pinned"
        $clientPin.correspondingSource.sha256 | Should -Match '^[a-f0-9]{64}$'
        foreach ($notice in @("LICENSE.upstream", "LICENSE.GPL3", "ITL-NOTICE.txt")) {
            (Get-FileHash -LiteralPath (Join-Path $clientComponentRoot $notice) -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $clientManifest.notices.$notice
        }
        $dependencyLock.dependencies.vanessaMcp.vaExtension.assetName | Should -Be "VAExtension.1.32-itl-r20.cfe"
        $dependencyLock.dependencies.vanessaMcp.vaExtension.sha256 | Should -Be "3ea3deb6ab9b39f79c59852ca322860386fdfa46d2a890a3964af532512c239f"
        $dependencyLock.dependencies.vanessaMcp.vaExtension.protocol | Should -Be "itl-file-code-v1"

        $compatibility = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json") | ConvertFrom-Json
        $compatibility.families.roctup.serverName | Should -Be "itl-roctup-data"
        $roctupCatalog = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\catalogs\roctup-v1.10.0.json") | ConvertFrom-Json
        @($roctupCatalog.tools).Count | Should -Be 13

        $skillText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-roctup-1c-data\SKILL.md")
        $skillText | Should -Match "get_metadata"
        $skillText | Should -Match "execute_query"
        $skillText | Should -Match "50"
        $skillText | Should -Match "100"
        $skillText | Should -Match "execute_code"
        $skillText | Should -Match "restart_1c_session"
        $skillText | Should -Match "close_1c_session"
        $skillText | Should -Match "on-demand"
        $skillText | Should -Match "resolve_tool"
        $skillText | Should -Match "call_tool"
        $skillText | Should -Match "TOOL_DATA"
        $skillText | Should -Match "read access alone is not permission to load a configuration"
        # Data changes inside the branch infobase need no per-operation request;
        # a ROCTUP rejection has a dialog-free continuation in the Vanessa skill.
        $skillText | Should -Not -Match "explicitly requests that exact operation"
        $skillText | Should -Match "ROCTUP_DATA_CHANGES=auto"
        $skillText | Should -Match "ITL_ROCTUP_DANGEROUS_KEYWORDS_REJECTED"
        $vanessaSkillText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")
        $vanessaSkillText | Should -Match "ITL_ROCTUP_DANGEROUS_KEYWORDS_REJECTED"
        $vanessaSkillText | Should -Match ([regex]::Escape('(Расширение)'))
    }

    It "wires vibecoding1c MCP actions, scopes, ports, registry, selection, and client config" {
        $actions = @("vibecoding1c-mcp-setup", "vibecoding1c-mcp-update", "vibecoding1c-mcp-status", "vibecoding1c-mcp-start", "vibecoding1c-mcp-stop", "vibecoding1c-mcp-select", "vibecoding1c-mcp-refresh-registry", "vibecoding1c-mcp-rotate-keys", "vibecoding1c-mcp-ensure-model", "vibecoding1c-mcp-write-client-config", "sync-client-mcp")
        foreach ($action in $actions) {
            $HelperText | Should -Match ([regex]::Escape("`"$action`""))
        }
        foreach ($oldAction in @("mcp-setup", "mcp-update", "mcp-status", "mcp-start", "mcp-stop", "mcp-select", "mcp-refresh-registry", "mcp-rotate-keys", "mcp-ensure-model", "mcp-write-client-config")) {
            $HelperText | Should -Not -Match "(?<!vibecoding1c-)(?<!vanessa-)(?<!roctup-)$([regex]::Escape($oldAction))(?![A-Za-z0-9-])"
        }
        foreach ($parameter in @('$McpProvider', '$McpConfigId', '$McpHostId', '$McpLocalScope')) {
            $HelperText | Should -Match ([regex]::Escape($parameter))
        }

        $HelperText | Should -Match "itl-1c-docs"
        $HelperText | Should -Match "itl-1c-templates"
        $HelperText | Should -Match "itl-1c-syntax"
        $HelperText | Should -Match "itl-1c-codechecker"
        $HelperText | Should -Match "itl-{projectSlug}-code"
        $HelperText | Should -Match "itl-{projectSlug}-graph"
        $HelperText | Should -Match "bookstack-product-docs"
        $HelperText | Should -Match "BookStack-product-docs-mcp"
        $HelperText | Should -Match "itl-mantis-ticket-mcp"
        $HelperText | Should -Match "Get-Vibecoding1cMcpMantisTicketServerDefinition"
        $HelperText | Should -Match "Test-Vibecoding1cMcpMantisTicketVirtualServerEnabled"
        $HelperText | Should -Match "Add-Vibecoding1cMcpVirtualServersToManifest"
        $HelperText | Should -Match "Test-ProductDocsMcpAllowed"
        $HelperText | Should -Match "Product docs allowed for project"
        $HelperText | Should -Match "Product docs selected in MCP manifest"
        $HelperText | Should -Match "Product docs effective client config:.*activeClient"
        $HelperText | Should -Match "Product docs endpoint reachable \(bounded probe\)"
        $HelperText | Should -Match "Test-Vibecoding1cMcpLogicalServerAllowedForProject"
        $HelperText | Should -Not -Match "itl-{projectSlug}-{branchSlug}-vanessa"
        $HelperText | Should -Not -Match "localVanessa"
        foreach ($portMarker in @("18000", "18100", "18500", "19000")) {
            $HelperText | Should -Match $portMarker
        }
        foreach ($internalPort in @("8000", "8002", "8003", "8004", "8006", "8007", "8008")) {
            $HelperText | Should -Match $internalPort
        }
        $HelperText | Should -Match "host.docker.internal"
        $HelperText | Should -Match "Qwen3-Embedding-4B-GGUF"
        $HelperText | Should -Match "intfloat/multilingual-e5-small"
        $HelperText | Should -Match "lms server start --port"
        $HelperText | Should -Match "mcp_servers"
        $HelperText | Should -Match "managedBy"
        $HelperText | Should -Match "family = `"vibecoding1c`""
        $HelperText | Should -Match "managedBy = `"vibecoding1c-mcp`""
        $HelperText | Should -Match ([regex]::Escape("http://gitlabserv01.itland.local/root/MCP-vibecoding1c.git"))
        $HelperText | Should -Match ([regex]::Escape("http://gitlabserv01.itland.local/root/MCP-vibecoding1c-registry.git"))
        $HelperText | Should -Match "VIBECODING1C_MCP_DISTRIBUTION_REPO"
        $HelperText | Should -Match "VIBECODING1C_MCP_REGISTRY_REPO"
        $HelperText | Should -Match "vibecoding1c-selection.json"
        $HelperText | Should -Match "Get-Vibecoding1cMcpSelectionCompleteness"
        $HelperText | Should -Match "vibecoding1c MCP selection is missing or incomplete"
        $HelperText | Should -Match "Force was specified; running vibecoding1c MCP selection"
        $HelperText | Should -Match "remote-shared"
        $HelperText | Should -Match "Get-Vibecoding1cMcpStatusSummary"
        $HelperText | Should -Match "vibecoding1c MCP skipped servers"
        $HelperText | Should -Match "vibecoding1c MCP stale servers"
        $HelperText | Should -Match "vibecoding1c MCP missing-configId servers"
        $HelperText | Should -Not -Match ([regex]::Escape("D:\Git\MCP vibecoding1c"))
        $HelperText | Should -Not -Match "-p 8000:8000"
        $HelperText | Should -Not -Match "-p 8006:8006"
        $HelperText | Should -Not -Match "ITL_MCP_(?!RECONCILE_INTEGRITY_FAILED)"
        $HelperText | Should -Not -Match "/itl-mcp"
        # This exact receipt kind is the documented source-validation protocol,
        # not a legacy MCP command. Keep the legacy-name guard for all other text.
        $HelperText.Replace("'itl-mcp-source-validation'", "''") | Should -Not -Match "itl-mcp"
        $HelperText | Should -Not -Match "(?<![A-Za-z0-9])mcpSetupDuringInit"

        (Test-Path -LiteralPath (Join-Path $RepoRoot ".kilo\commands\itl-vibecoding1c-mcp.md") -PathType Leaf) | Should -Be $false
        (Test-Path -LiteralPath (Join-Path $RepoRoot ".kilo\commands\itl-mcp.md") -PathType Leaf) | Should -Be $false
        $kiloTemplateText = (Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_.FullName }) -join [Environment]::NewLine
        $kiloTemplateText | Should -Not -Match "/itl-vibecoding1c-mcp"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\DEV-ENV-REFERENCE.ru.md")) | Should -Match "VIBECODING1C_MCP_DISTRIBUTION_REPO"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")) | Should -Match "vibecoding1c-mcp-setup"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")) | Should -Not -Match "/itl-vibecoding1c-mcp"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VIBECODING1C_MCP_DISTRIBUTION_PATH"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VIBECODING1C_MCP_DISTRIBUTION_REPO"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VIBECODING1C_MCP_REGISTRY_PATH"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VIBECODING1C_MCP_REGISTRY_REPO"
        $projectTemplate = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\project.json")
        $projectTemplate | Should -Match "vibecoding1cMcp"
        $projectTemplate | Should -Match "providerDefault"
        $projectTemplate | Should -Match '"baseConfigurationVersion"\s*:\s*"PM5"'
        $projectTemplate | Should -Not -Match '"mcp"\s*:'
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "PATH_METADATA"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "BASE_CONFIGURATION_VERSION=PM5"
    }

    It "clones and fast-forwards the managed vibecoding1c MCP distribution checkout" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-distribution-test-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $workRepo = Join-Path $tempRoot "source"
        $remoteRepo = Join-Path $tempRoot "remote.git"
        $localHome = Join-Path $tempRoot "local-home"
        $oldRepo = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", "Process")
        $oldPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $workRepo | Out-Null
            & git -C $workRepo init *> $null
            & git -C $workRepo config user.email "test@example.com"
            & git -C $workRepo config user.name "Test User"
            & git -C $workRepo branch -M main
            Set-Content -LiteralPath (Join-Path $workRepo "config.env") -Value "LICENSE_KEY_HELP=fixture-key`n" -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $workRepo "vibecoding1c-mcp.manifest.json") -Value '{"servers":[]}' -Encoding ASCII
            & git -C $workRepo add config.env vibecoding1c-mcp.manifest.json
            & git -C $workRepo commit -m "initial distribution" *> $null
            & git init --bare $remoteRepo *> $null
            & git -C $workRepo remote add origin $remoteRepo
            & git -C $workRepo push --quiet -u origin main *> $null
            & git -C $remoteRepo symbolic-ref HEAD refs/heads/main

            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", $remoteRepo, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $null, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Ensure-Vibecoding1cMcpDistribution | Out-Null
            }

            $managedPath = Join-Path $localHome "distribution"
            (Test-Path -LiteralPath (Join-Path $managedPath ".git") -PathType Container) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $managedPath "config.env") -PathType Leaf) | Should -Be $true

            Set-Content -LiteralPath (Join-Path $workRepo "version.txt") -Value "2" -Encoding ASCII
            & git -C $workRepo add version.txt
            & git -C $workRepo commit -m "update distribution" *> $null
            & git -C $workRepo push --quiet origin main *> $null

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Ensure-Vibecoding1cMcpDistribution | Out-Null
            }

            (Get-Content -Encoding ASCII -Raw (Join-Path $managedPath "version.txt")).Trim() | Should -Be "2"
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", $oldRepo, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $oldPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "does not clone when an explicit vibecoding1c MCP distribution path is configured" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-distribution-override-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $manualDistribution = Join-Path $tempRoot "manual-distribution"
        $localHome = Join-Path $tempRoot "local-home"
        $oldRepo = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", "Process")
        $oldPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $manualDistribution | Out-Null
            Set-Content -LiteralPath (Join-Path $manualDistribution "config.env") -Value "LICENSE_KEY_HELP=manual-key`n" -Encoding ASCII
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", "bad://should-not-be-used", "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $manualDistribution, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $resolved = Ensure-Vibecoding1cMcpDistribution
                $resolved | Should -Be ([System.IO.Path]::GetFullPath($manualDistribution))
            }

            (Test-Path -LiteralPath (Join-Path $localHome "distribution") -ErrorAction SilentlyContinue) | Should -Be $false
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", $oldRepo, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $oldPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "fails clearly when the managed vibecoding1c MCP distribution path is not a Git checkout" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-distribution-invalid-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $localHome = Join-Path $tempRoot "local-home"
        $managedPath = Join-Path $localHome "distribution"
        $oldRepo = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", "Process")
        $oldPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $managedPath | Out-Null
            Set-Content -LiteralPath (Join-Path $managedPath "config.env") -Value "LICENSE_KEY_HELP=stale`n" -Encoding ASCII
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", "bad://should-not-be-used", "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $null, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            {
                & {
                    . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                    Ensure-Vibecoding1cMcpDistribution | Out-Null
                }
            } | Should -Throw "*not a Git checkout*"
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_REPO", $oldRepo, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_DISTRIBUTION_PATH", $oldPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "requires explicit remote config selection and resolves registry endpoints" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-registry-select-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $registryRoot = Join-Path $tempRoot "registry"
        $localHome = Join-Path $tempRoot "local-home"
        $oldRegistryPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $registryRoot | Out-Null
            $registry = [ordered]@{
                schemaVersion = 1
                publishedAt = "2026-07-04T00:00:00Z"
                host = [ordered]@{ hostId = "host-a"; baseUrl = "http://vibecoding1c-mcp-host" }
                configurations = @(
                    [ordered]@{
                        configId = "trade"
                        title = "Trade"
                        sourceFingerprint = "remote-fingerprint"
                        reportHash = "abc"
                        indexedAt = "2026-07-04T00:00:00Z"
                    }
                )
                servers = @(
                    [ordered]@{
                        id = "code"
                        scope = "project"
                        family = "vibecoding1c"
                        provider = "remote"
                        configId = "trade"
                        name = "itl-trade-code"
                        url = "http://vibecoding1c-mcp-host:18100/mcp"
                        health = "running"
                        sourceFingerprint = "remote-fingerprint"
                        reportHash = "abc"
                        indexedAt = "2026-07-04T00:00:00Z"
                    }
                )
            }
            Set-Content -LiteralPath (Join-Path $registryRoot "registry.json") -Value (($registry | ConvertTo-Json -Depth 10) + [Environment]::NewLine) -Encoding UTF8
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $registryRoot, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            {
                & {
                    . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                    $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                    New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection (Read-Vibecoding1cMcpSelection) | Out-Null
                }
            } | Should -Throw "*requires explicit configuration selection*"

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId code -McpProvider remote -McpConfigId trade *> $null
                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
                $runtime.url | Should -Be "http://vibecoding1c-mcp-host:18100/mcp"
                $runtime.configId | Should -Be "trade"
                (Get-Vibecoding1cMcpEndpointFreshness -Endpoint $runtime) | Should -Be "remote-shared"
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $oldRegistryPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "keeps config-specific remote choices per server during selection" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-per-server-config-select-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $registryRoot = Join-Path $tempRoot "registry"
        $localHome = Join-Path $tempRoot "local-home"
        $oldRegistryPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")
        $oldConfigId = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_CONFIG_ID", "Process")
        $oldHostId = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_HOST_ID", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $registryRoot | Out-Null
            $registry = [ordered]@{
                schemaVersion = 1
                publishedAt = "2026-07-05T00:00:00Z"
                host = [ordered]@{ hostId = "host-a"; baseUrl = "http://vibecoding1c-mcp-host" }
                configurations = @(
                    [ordered]@{ configId = "trade"; title = "Trade"; indexedAt = "2026-07-05T00:00:00Z" },
                    [ordered]@{ configId = "erp"; title = "ERP"; indexedAt = "2026-07-05T00:00:00Z" }
                )
                servers = @(
                    [ordered]@{ id = "code"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "trade"; name = "itl-trade-code"; url = "http://vibecoding1c-mcp-host:18100/mcp"; health = "running"; indexedAt = "2026-07-05T00:00:00Z" },
                    [ordered]@{ id = "code"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "erp"; name = "itl-erp-code"; url = "http://vibecoding1c-mcp-host:18101/mcp"; health = "running"; indexedAt = "2026-07-05T00:00:00Z" },
                    [ordered]@{ id = "graph"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "trade"; name = "itl-trade-graph"; url = "http://vibecoding1c-mcp-host:18106/mcp"; health = "running"; indexedAt = "2026-07-05T00:00:00Z" },
                    [ordered]@{ id = "graph"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "erp"; name = "itl-erp-graph"; url = "http://vibecoding1c-mcp-host:18107/mcp"; health = "running"; indexedAt = "2026-07-05T00:00:00Z" },
                    [ordered]@{ id = "docs"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-docs"; url = "http://vibecoding1c-mcp-host:18000/mcp"; health = "running" },
                    [ordered]@{ id = "templates"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-templates"; url = "http://vibecoding1c-mcp-host:18001/mcp"; health = "running" },
                    [ordered]@{ id = "syntax"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-syntax"; url = "http://vibecoding1c-mcp-host:18002/mcp"; health = "running" },
                    [ordered]@{ id = "codechecker"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-codechecker"; url = "http://vibecoding1c-mcp-host:18003/mcp"; health = "running" },
                    [ordered]@{ id = "ssl"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-ssl"; url = "http://vibecoding1c-mcp-host:18004/mcp"; health = "running" }
                )
            }
            Set-Content -LiteralPath (Join-Path $registryRoot "registry.json") -Encoding UTF8 -Value (($registry | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $registryRoot, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_CONFIG_ID", $null, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_HOST_ID", $null, "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $script:vibecoding1cConfigChoices = @("trade", "erp")
                $script:vibecoding1cConfigChoiceIndex = 0

                function Test-InteractiveInputAvailable {
                    return $true
                }

                function Read-Vibecoding1cMcpProviderSelectionMode { return "remote" }

                function Read-Vibecoding1cMcpRemoteConfigChoice {
                    param([object]$Server, [object]$Selection, [switch]$AllowSkip)

                    $choice = $script:vibecoding1cConfigChoices[$script:vibecoding1cConfigChoiceIndex]
                    $script:vibecoding1cConfigChoiceIndex += 1
                    return $choice
                }

                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                $script:vibecoding1cConfigChoiceIndex | Should -Be 2
                $selection.remoteConfigId | Should -Be ""

                $codeSelection = $selection.servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                $graphSelection = $selection.servers | Where-Object { $_.id -eq "graph" } | Select-Object -First 1
                $codeSelection.configId | Should -Be "trade"
                $graphSelection.configId | Should -Be "erp"

                $complete = Get-Vibecoding1cMcpSelectionCompleteness -Selection $selection -RefreshRegistry
                $complete.isComplete | Should -Be $true
            }

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpProvider remote -McpConfigId trade *> $null
                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                foreach ($serverId in @("docs", "templates", "syntax", "codechecker", "ssl")) {
                    $entry = $selection.servers | Where-Object { $_.id -eq $serverId } | Select-Object -First 1
                    $entry.configId | Should -Be "" -Because "global server '$serverId' must not inherit the project configId"
                }
                foreach ($serverId in @("code", "graph")) {
                    $entry = $selection.servers | Where-Object { $_.id -eq $serverId } | Select-Object -First 1
                    $entry.configId | Should -Be "trade"
                }
                $ready = @(Get-Vibecoding1cMcpReadyClientConfigNames)
                $ready | Should -Contain "1C-docs-mcp"
                $ready | Should -Contain "1c-templates-mcp"
                $ready | Should -Contain "1c-syntax-checker-mcp"
                $ready | Should -Contain "1c-code-check-mcp"
                $ready | Should -Contain "1c-ssl-mcp"
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $oldRegistryPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_CONFIG_ID", $oldConfigId, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_HOST_ID", $oldHostId, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "requires McpHostId for duplicate remote registry endpoints and resolves v2 host metadata" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-registry-v2-host-select-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $registryRoot = Join-Path $tempRoot "registry"
        $localHome = Join-Path $tempRoot "local-home"
        $oldRegistryPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $registryRoot | Out-Null
            $registry = [ordered]@{
                schemaVersion = 2
                publishedAt = "2026-07-05T00:00:00Z"
                hosts = @(
                    [ordered]@{
                        hostId = "host-a"
                        baseUrl = "http://host-a"
                        publishedAt = "2026-07-05T00:00:00Z"
                        configurations = @([ordered]@{ configId = "trade"; title = "Trade"; configurationName = "Trade A"; configurationVersion = "1.0" })
                        servers = @(
                            [ordered]@{
                                id = "code"
                                scope = "project"
                                family = "vibecoding1c"
                                provider = "remote"
                                configId = "trade"
                                name = "itl-trade-code"
                                url = "http://host-a:18100/mcp"
                                health = "running"
                                configurationName = "Trade A"
                                configurationVersion = "1.0"
                                embeddingMode = "cpu"
                                embeddingModel = "intfloat/multilingual-e5-base"
                                indexedAt = "2026-07-05T00:00:00Z"
                            },
                            [ordered]@{
                                id = "docs"
                                scope = "global"
                                family = "vibecoding1c"
                                provider = "remote"
                                name = "itl-1c-docs"
                                url = "http://host-a:18000/mcp"
                                health = "running"
                            }
                        )
                    },
                    [ordered]@{
                        hostId = "host-b"
                        baseUrl = "http://host-b"
                        publishedAt = "2026-07-05T00:05:00Z"
                        configurations = @([ordered]@{ configId = "trade"; title = "Trade"; configurationName = "Trade B"; configurationVersion = "2.0" })
                        servers = @(
                            [ordered]@{
                                id = "code"
                                scope = "project"
                                family = "vibecoding1c"
                                provider = "remote"
                                configId = "trade"
                                name = "itl-trade-code"
                                url = "http://host-b:18100/mcp"
                                health = "running"
                                configurationName = "Trade B"
                                configurationVersion = "2.0"
                                embeddingMode = "cpu"
                                embeddingModel = "intfloat/multilingual-e5-base"
                                indexedAt = "2026-07-05T00:05:00Z"
                            },
                            [ordered]@{
                                id = "docs"
                                scope = "global"
                                family = "vibecoding1c"
                                provider = "remote"
                                name = "itl-1c-docs"
                                url = "http://host-b:18000/mcp"
                                health = "running"
                            }
                        )
                    }
                )
                configurations = @()
                servers = @()
            }
            Set-Content -LiteralPath (Join-Path $registryRoot "registry.json") -Value (($registry | ConvertTo-Json -Depth 20) + [Environment]::NewLine) -Encoding UTF8
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $registryRoot, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            {
                & {
                    . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId code -McpProvider remote -McpConfigId trade *> $null
                    Set-Vibecoding1cMcpSelection *> $null
                    $selection = Read-Vibecoding1cMcpSelection
                    $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                    New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection | Out-Null
                }
            } | Should -Throw "*multiple matching hosts*"

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId code -McpProvider remote -McpConfigId trade -McpHostId host-b *> $null
                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                $selection.remoteConfigId | Should -Be ""
                $selection.remoteHostId | Should -Be ""
                $selectionEntry = $selection.servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                $selectionEntry.configId | Should -Be "trade"
                $selectionEntry.hostId | Should -Be "host-b"
                $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "code" } | Select-Object -First 1
                $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
                $runtime.url | Should -Be "http://host-b:18100/mcp"
                $runtime.hostId | Should -Be "host-b"
                $runtime.configurationName | Should -Be "Trade B"
                $runtime.configurationVersion | Should -Be "2.0"
                $runtime.embeddingModel | Should -Be "intfloat/multilingual-e5-base"
            }

            {
                & {
                    . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId docs -McpProvider remote *> $null
                    Set-Vibecoding1cMcpSelection *> $null
                    $selection = Read-Vibecoding1cMcpSelection
                    $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                    New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection | Out-Null
                }
            } | Should -Throw "*multiple matching hosts*"

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId docs -McpProvider remote -McpHostId host-b *> $null
                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                $selectionEntry = $selection.servers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                $selectionEntry.configId | Should -Be ""
                $selectionEntry.hostId | Should -Be "host-b"
                $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
                $runtime.url | Should -Be "http://host-b:18000/mcp"
                $runtime.hostId | Should -Be "host-b"
                $runtime.configId | Should -Be ""
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $oldRegistryPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "marks missing and incomplete vibecoding1c MCP selections before setup" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-selection-complete-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot | Out-Null
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $missing = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection)
                $missing.isComplete | Should -Be $false
                $missing.reasons | Should -Contain "selection file is missing"

                $serverIds = @("docs", "templates", "syntax", "codechecker", "ssl", "code", "graph")
                $selectionPath = Get-Vibecoding1cMcpSelectionPath
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $selectionPath) | Out-Null
                $incompleteSelection = [ordered]@{
                    schemaVersion = 1
                    family = "vibecoding1c"
                    defaultProvider = "remote"
                    remoteConfigId = ""
                    remoteHostId = ""
                    localScopeDefault = "project"
                    servers = @($serverIds | ForEach-Object {
                        [ordered]@{ id = $_; family = "vibecoding1c"; provider = "remote"; configId = ""; hostId = ""; localScope = "project" }
                    })
                }
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($incompleteSelection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

                $incomplete = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection)
                $incomplete.isComplete | Should -Be $false
                ($incomplete.reasons -join [Environment]::NewLine) | Should -Match "code/project remote provider has no configId"

                $completeSelection = [ordered]@{
                    schemaVersion = 1
                    family = "vibecoding1c"
                    defaultProvider = "remote"
                    remoteConfigId = "trade"
                    remoteHostId = "host-a"
                    localScopeDefault = "project"
                    servers = @($serverIds | ForEach-Object {
                        [ordered]@{
                            id = $_
                            family = "vibecoding1c"
                            enabled = $true
                            provider = "remote"
                            configId = $(if ($_ -eq "code" -or $_ -eq "graph") { "trade" } else { "" })
                            hostId = "host-a"
                            localScope = "project"
                        }
                    })
                }
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($completeSelection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

                $complete = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection)
                $complete.isComplete | Should -Be $true

                $disabledCode = $completeSelection["servers"] | Where-Object { $_["id"] -eq "code" } | Select-Object -First 1
                $disabledCode["enabled"] = $false
                $disabledCode["configId"] = ""
                $disabledCode["hostId"] = ""
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($completeSelection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
                $withExplicitSkip = Read-Vibecoding1cMcpSelection
                (Test-Vibecoding1cMcpServerEnabled -Server ([pscustomobject]@{ id = "code" }) -Selection $withExplicitSkip) | Should -Be $false
                (Get-Vibecoding1cMcpSelectionCompleteness -Selection $withExplicitSkip).isComplete | Should -Be $true
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "ignores legacy Vanessa entries from external vibecoding1c manifests and endpoints" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-legacy-vanessa-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $distributionRoot = Join-Path $tempRoot "distribution"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $distributionRoot | Out-Null
            $servers = @(
                [ordered]@{ id = "docs"; scope = "global" },
                [ordered]@{ id = "templates"; scope = "global" },
                [ordered]@{ id = "syntax"; scope = "global" },
                [ordered]@{ id = "codechecker"; scope = "global" },
                [ordered]@{ id = "ssl"; scope = "global" },
                [ordered]@{ id = "code"; scope = "project" },
                [ordered]@{ id = "graph"; scope = "project" },
                [ordered]@{ id = "vanessa"; scope = "branch"; title = "Branch Vanessa Automation MCP" }
            )
            $manifest = [ordered]@{ schemaVersion = 1; package = "vibecoding1c"; servers = $servers }
            Set-Content -LiteralPath (Join-Path $distributionRoot "vibecoding1c-mcp.manifest.json") -Encoding UTF8 -Value (($manifest | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpDistributionPath $distributionRoot -McpScope all *> $null

                $selectedIds = @(Select-Vibecoding1cMcpManifestServers | ForEach-Object { [string]$_.id })
                $selectedIds | Should -Not -Contain "vanessa"
                $selectedIds.Count | Should -Be 7

                $selectionPath = Get-Vibecoding1cMcpSelectionPath
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $selectionPath) | Out-Null
                $selection = [ordered]@{
                    schemaVersion = 1
                    family = "vibecoding1c"
                    defaultProvider = "local"
                    remoteConfigId = ""
                    remoteHostId = ""
                    localScopeDefault = "project"
                    servers = @($selectedIds | ForEach-Object {
                        [ordered]@{ id = $_; family = "vibecoding1c"; provider = "local"; configId = ""; hostId = ""; localScope = "project" }
                    })
                }
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($selection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

                $complete = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection)
                $complete.isComplete | Should -Be $true
                ($complete.reasons -join [Environment]::NewLine) | Should -Not -Match "vanessa/branch"

                $legacyEndpoint = [pscustomobject]@{ id = "vanessa"; scope = "branch"; family = "vibecoding1c"; provider = "remote"; name = "legacy-vanessa"; url = "http://localhost:9874/mcp"; health = "running" }
                (Test-Vibecoding1cMcpEndpointAllowedForProject -Endpoint $legacyEndpoint) | Should -Be $false
                @(Select-Vibecoding1cMcpClientConfigEndpoints -Endpoints @($legacyEndpoint)).Count | Should -Be 0
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "gates BookStack product MCP by base configuration version" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-pm-gate-" + [guid]::NewGuid().ToString("N"))
        $pm4Root = Join-Path $tempRoot "pm4"
        $pm5Root = Join-Path $tempRoot "pm5"
        $missingRoot = Join-Path $tempRoot "missing"
        $oldBookStackEnabled = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_BOOKSTACK_ENABLED", "Process")
        $oldBaseVersion = [Environment]::GetEnvironmentVariable("BASE_CONFIGURATION_VERSION", "Process")

        try {
            New-Item -ItemType Directory -Force -Path `
                (Join-Path $pm4Root ".agent-1c"),
                (Join-Path $pm5Root ".agent-1c"),
                $missingRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $pm4Root ".agent-1c\project.json") -Encoding UTF8 -Value (@{ schemaVersion = 1; baseConfigurationVersion = "PM4" } | ConvertTo-Json)
            Set-Content -LiteralPath (Join-Path $pm5Root ".agent-1c\project.json") -Encoding UTF8 -Value (@{ schemaVersion = 1; baseConfigurationVersion = "PM5" } | ConvertTo-Json)
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_BOOKSTACK_ENABLED", "true", "Process")
            [Environment]::SetEnvironmentVariable("BASE_CONFIGURATION_VERSION", $null, "Process")

            $pm4Ids = & {
                . $HelperPath -ProjectRoot $pm4Root -Action help *> $null
                @(Select-Vibecoding1cMcpManifestServers | ForEach-Object { [string]$_.id })
            }
            $pm5Ids = & {
                . $HelperPath -ProjectRoot $pm5Root -Action help *> $null
                @(Select-Vibecoding1cMcpManifestServers | ForEach-Object { [string]$_.id })
            }
            $missingIds = & {
                . $HelperPath -ProjectRoot $missingRoot -Action help *> $null
                @(Select-Vibecoding1cMcpManifestServers | ForEach-Object { [string]$_.id })
            }

            $pm4Ids | Should -Not -Contain "bookstack"
            $pm5Ids | Should -Contain "bookstack"
            $missingIds | Should -Contain "bookstack"
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_BOOKSTACK_ENABLED", $oldBookStackEnabled, "Process")
            [Environment]::SetEnvironmentVariable("BASE_CONFIGURATION_VERSION", $oldBaseVersion, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "skips incomplete inherited vibecoding1c MCP selection without failing branch setup" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-incomplete-inherit-" + [guid]::NewGuid().ToString("N"))
        $mainRoot = Join-Path $tempRoot "main"
        $branchRoot = Join-Path $tempRoot "branch"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $mainRoot ".agent-1c\mcp"), $branchRoot | Out-Null
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")

            $selection = [ordered]@{
                schemaVersion = 1
                family = "vibecoding1c"
                defaultProvider = "remote"
                remoteConfigId = ""
                remoteHostId = ""
                localScopeDefault = "project"
                servers = @(
                    [ordered]@{ id = "code"; family = "vibecoding1c"; provider = "remote"; configId = ""; hostId = ""; localScope = "project" },
                    [ordered]@{ id = "graph"; family = "vibecoding1c"; provider = "remote"; configId = ""; hostId = ""; localScope = "project" }
                )
            }
            Set-Content -LiteralPath (Join-Path $mainRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value (($selection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

            $result = & {
                . $HelperPath -ProjectRoot $branchRoot -Action help -McpScope project *> $null
                Invoke-DevBranchVibecoding1cMcpInheritance -MainProjectRoot $mainRoot *> $null
                [pscustomobject]@{
                    selectionExists = Test-Path -LiteralPath (Join-Path $branchRoot ".agent-1c\mcp\vibecoding1c-selection.json") -PathType Leaf
                    codexExists = Test-Path -LiteralPath (Join-Path $branchRoot ".codex\config.toml") -PathType Leaf
                    stateExists = Test-Path -LiteralPath (Join-Path $branchRoot ".agent-1c\mcp\state.json") -PathType Leaf
                }
            }

            $result.selectionExists | Should -BeTrue
            $result.codexExists | Should -BeFalse
            $result.stateExists | Should -BeFalse
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "requires a host selection for duplicate remote endpoints and formats host details for selection" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-selection-host-details-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $registryRoot = Join-Path $tempRoot "registry"
        $oldRegistryPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $registryRoot | Out-Null
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $registryRoot, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")

            $registry = [ordered]@{
                schemaVersion = 2
                publishedAt = "2026-07-05T00:10:00Z"
                hosts = @(
                    [ordered]@{
                        hostId = "host-a"
                        baseUrl = "http://host-a"
                        publishedAt = "2026-07-05T00:00:00Z"
                        configurations = @([ordered]@{ configId = "trade"; title = "Trade"; configurationName = "Trade A"; configurationVersion = "1.0" })
                        servers = @(
                            [ordered]@{ id = "code"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "trade"; name = "itl-trade-code"; url = "http://host-a:18100/mcp"; health = "running"; configurationName = "Trade A"; configurationVersion = "1.0"; embeddingModel = "intfloat/multilingual-e5-base"; indexedAt = "2026-07-05T00:00:00Z" },
                            [ordered]@{ id = "docs"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-docs"; url = "http://host-a:18000/mcp"; health = "running" }
                        )
                    },
                    [ordered]@{
                        hostId = "host-b"
                        baseUrl = "http://host-b"
                        publishedAt = "2026-07-05T00:05:00Z"
                        configurations = @([ordered]@{ configId = "trade"; title = "Trade"; configurationName = "Trade B"; configurationVersion = "2.0" })
                        servers = @(
                            [ordered]@{ id = "code"; scope = "project"; family = "vibecoding1c"; provider = "remote"; configId = "trade"; name = "itl-trade-code"; url = "http://host-b:18100/mcp"; health = "running"; configurationName = "Trade B"; configurationVersion = "2.0"; embeddingModel = "intfloat/multilingual-e5-base"; indexedAt = "2026-07-05T00:05:00Z" },
                            [ordered]@{ id = "docs"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-docs"; url = "http://host-b:18000/mcp"; health = "running" }
                        )
                    }
                )
                configurations = @()
                servers = @()
            }
            Set-Content -LiteralPath (Join-Path $registryRoot "registry.json") -Encoding UTF8 -Value (($registry | ConvertTo-Json -Depth 20) + [Environment]::NewLine)

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $serverIds = @("docs", "templates", "syntax", "codechecker", "ssl", "code", "graph")
                $selectionPath = Get-Vibecoding1cMcpSelectionPath
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $selectionPath) | Out-Null
                $selection = [ordered]@{
                    schemaVersion = 1
                    family = "vibecoding1c"
                    defaultProvider = "remote"
                    remoteConfigId = "trade"
                    remoteHostId = ""
                    localScopeDefault = "project"
                    servers = @($serverIds | ForEach-Object {
                        $isRemoteTestServer = ($_ -eq "code" -or $_ -eq "docs")
                        [ordered]@{
                            id = $_
                            family = "vibecoding1c"
                            provider = $(if ($isRemoteTestServer) { "remote" } else { "local" })
                            configId = $(if ($_ -eq "code") { "trade" } else { "" })
                            hostId = ""
                            localScope = "project"
                        }
                    })
                }
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($selection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

                $duplicate = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection) -RefreshRegistry
                $duplicate.isComplete | Should -Be $false
                ($duplicate.reasons -join [Environment]::NewLine) | Should -Match "code/project remote provider has multiple matching hosts and no hostId"
                ($duplicate.reasons -join [Environment]::NewLine) | Should -Match "docs/global remote provider has multiple matching hosts and no hostId"

                $endpoint = (Get-Vibecoding1cMcpRegistryServers -Registry (Read-Vibecoding1cMcpRegistry) | Where-Object { [string](Get-Vibecoding1cMcpObjectValue -Object $_ -Name "hostId" -Default "") -eq "host-b" } | Select-Object -First 1)
                $endpoint.hostPublishedAt | Should -Be "2026-07-05T00:05:00Z"
                $endpoint.indexedAt | Should -Be "2026-07-05T00:05:00Z"
                $details = Format-Vibecoding1cMcpRemoteEndpointInfo -Endpoint $endpoint
                $details | Should -Match "hostId=host-b"
                $details | Should -Match ([regex]::Escape("url=http://host-b:18100/mcp"))
                $details | Should -Match "health=running"
                $details | Should -Match "configId=trade"
                $details | Should -Match "configuration=Trade B 2.0"
                $details | Should -Match "model=intfloat/multilingual-e5-base"
                $details | Should -Match "indexedAt=2026-07-05T00:05:00Z"

                foreach ($serverSelection in $selection["servers"]) {
                    if ($serverSelection["id"] -eq "code" -or $serverSelection["id"] -eq "docs") {
                        $serverSelection["hostId"] = "host-b"
                    }
                }
                Set-Content -LiteralPath $selectionPath -Encoding UTF8 -Value (($selection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
                $complete = Get-Vibecoding1cMcpSelectionCompleteness -Selection (Read-Vibecoding1cMcpSelection) -RefreshRegistry
                $complete.isComplete | Should -Be $true

                $storedSelection = Read-Vibecoding1cMcpSelection
                $docsServer = Select-Vibecoding1cMcpManifestServers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                @(Get-Vibecoding1cMcpRemoteEndpointCandidates -Server $docsServer -Selection $storedSelection -ConfigId "").Count | Should -Be 1
                $allHosts = @(Get-Vibecoding1cMcpRemoteEndpointCandidates -Server $docsServer -Selection $storedSelection -ConfigId "" -IgnoreSelectedHost)
                $allHosts.Count | Should -Be 2
                function Test-InteractiveInputAvailable { return $true }
                function Read-Host { return "1" }
                (Read-Vibecoding1cMcpRemoteHostChoice -Candidates $allHosts -ServerId "docs" -ConfigId "") | Should -Be "host-a"
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $oldRegistryPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "keeps a single unavailable remote choice complete without claiming runtime readiness" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-global-unusable-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $registryRoot = Join-Path $tempRoot "registry"
        $oldRegistryPath = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", "Process")
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $registryRoot | Out-Null
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $registryRoot, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")

            $registry = [ordered]@{
                schemaVersion = 2
                publishedAt = "2026-07-05T00:10:00Z"
                hosts = @([ordered]@{
                    hostId = "dead-host"
                    baseUrl = "http://dead-host"
                    publishedAt = "2026-07-05T00:00:00Z"
                    configurations = @()
                    servers = @([ordered]@{ id = "docs"; scope = "global"; family = "vibecoding1c"; provider = "remote"; name = "itl-1c-docs"; url = "http://dead-host:18000/mcp"; status = "missing"; health = "missing" })
                })
                configurations = @()
                servers = @()
            }
            Set-Content -LiteralPath (Join-Path $registryRoot "registry.json") -Encoding UTF8 -Value (($registry | ConvertTo-Json -Depth 20) + [Environment]::NewLine)

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help -McpServerId docs -McpProvider remote *> $null
                Set-Vibecoding1cMcpSelection *> $null
                $selection = Read-Vibecoding1cMcpSelection
                $selectionEntry = $selection.servers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                $selectionEntry.hostId | Should -Be "dead-host"

                $complete = Get-Vibecoding1cMcpSelectionCompleteness -Selection $selection -RefreshRegistry
                $complete.isComplete | Should -BeTrue
                $complete.reasons | Should -BeNullOrEmpty

                $server = (Read-Vibecoding1cMcpManifest).servers | Where-Object { $_.id -eq "docs" } | Select-Object -First 1
                $runtime = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection
                $runtime | Should -BeNullOrEmpty
                $configured = New-Vibecoding1cMcpRemoteRuntime -Server $server -Selection $selection -ForClientConfig
                $configured.url | Should -Not -BeNullOrEmpty
                Test-Vibecoding1cMcpEndpointUsableForClientConfig -Endpoint $configured | Should -BeFalse
                function Set-Vibecoding1cMcpSelection { throw 'A unique unavailable choice must not require reselection.' }
                { Prepare-Vibecoding1cMcpSelectionForInit -AllowPrompt:$false *> $null } | Should -Not -Throw
            }
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_REGISTRY_PATH", $oldRegistryPath, "Process")
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "shows vibecoding1c MCP active, skipped, stale, and missing-configId status groups" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-status-groups-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $localHome = Join-Path $tempRoot "local-home"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path `
                $projectRoot,
                (Join-Path $projectRoot ".agent-1c\mcp"),
                (Join-Path $projectRoot ".kilo"),
                $localHome | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"mcp":{"1C-docs-mcp":{"type":"remote","url":"http://127.0.0.1:18003/mcp","enabled":true}}}'

            $selection = [ordered]@{
                schemaVersion = 1
                family = "vibecoding1c"
                defaultProvider = "remote"
                remoteConfigId = ""
                localScopeDefault = "project"
                servers = @(
                    [ordered]@{ id = "docs"; provider = "local"; localScope = "project"; configId = "" },
                    [ordered]@{ id = "templates"; provider = "remote"; localScope = "project"; configId = "" }
                )
                updatedAt = "2026-07-04T00:00:00Z"
            }
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value (($selection | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

            $state = [ordered]@{
                schemaVersion = 1
                model = [ordered]@{ modelId = "fixture-model"; ready = $true }
                staleIndexes = @("docs")
                servers = @(
                    [ordered]@{
                        id = "docs"
                        scope = "global"
                        name = "itl-1c-docs"
                        url = "http://127.0.0.1:18003/mcp"
                        status = "running"
                        family = "vibecoding1c"
                        provider = "local"
                        configId = ""
                        sourceFingerprint = "old-fingerprint"
                    },
                    [ordered]@{
                        id = "templates"
                        scope = "global"
                        name = "itl-1c-templates"
                        url = ""
                        status = "missing-settings"
                        family = "vibecoding1c"
                        provider = "remote"
                        configId = ""
                    }
                )
                updatedAt = "2026-07-04T00:00:00Z"
            }
            Set-Content -LiteralPath (Join-Path $localHome "state.json") -Encoding UTF8 -Value (($state | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            $probe = Invoke-Agent1cEntrypointProbe `
                -ProbeId 'mcp-status-groups' `
                -HelperPath $HelperPath `
                -ProjectRoot $projectRoot `
                -Action 'vibecoding1c-mcp-status'
            $probe.exitCode | Should -Be 0
            $statusText = $probe.combinedText

            $statusText | Should -Match "vibecoding1c MCP configured servers: .*itl-1c-docs/local/stale"
            $statusText | Should -Match "vibecoding1c MCP skipped servers: .*templates/global/remote/missing-settings"
            $statusText | Should -Match "vibecoding1c MCP stale servers: .*itl-1c-docs/stale"
            $statusText | Should -Match "vibecoding1c MCP missing-configId servers: .*code/project"
            $statusText | Should -Match "vibecoding1c MCP stale indexes: docs"
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "removes PM5-only managed BookStack client config for PM4 projects" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-pm4-client-config-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $localHome = Join-Path $tempRoot "local-home"
        $codexHomeConfig = Join-Path $tempRoot "codex-home\config.toml"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")
        $oldBaseVersion = [Environment]::GetEnvironmentVariable("BASE_CONFIGURATION_VERSION", "Process")

        try {
            New-Item -ItemType Directory -Force -Path `
                (Join-Path $projectRoot ".agent-1c\mcp"),
                (Join-Path $projectRoot ".codex"),
                (Join-Path $projectRoot ".kilo"),
                (Split-Path -Parent $codexHomeConfig),
                $localHome | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value (@{ schemaVersion = 1; baseConfigurationVersion = "PM4"; aiRules = @{ tools = @("kilocode") } } | ConvertTo-Json -Depth 5)
            Set-Content -LiteralPath (Join-Path $projectRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'

            $state = [ordered]@{
                schemaVersion = 1
                servers = @(
                    [ordered]@{
                        id = "docs"
                        scope = "global"
                        name = "itl-1c-docs"
                        url = "http://127.0.0.1:18003/mcp"
                        status = "running"
                        family = "vibecoding1c"
                        provider = "remote"
                        configId = ""
                    },
                    [ordered]@{
                        id = "bookstack"
                        scope = "global"
                        name = "bookstack-product-docs"
                        url = "http://127.0.0.1:18009/mcp"
                        status = "running"
                        family = "vibecoding1c"
                        provider = "remote"
                        configId = ""
                    }
                )
            }
            Set-Content -LiteralPath (Join-Path $localHome "state.json") -Encoding UTF8 -Value (($state | ConvertTo-Json -Depth 10) + [Environment]::NewLine)

            $codexText = @'
[mcp_servers."BookStack-product-docs-mcp"]
url = "http://127.0.0.1:18009/mcp"
managedBy = "vibecoding1c-mcp"
family = "vibecoding1c"

[mcp_servers."external-product-docs"]
url = "http://127.0.0.1:19999/mcp"
enabled = true
'@
            Set-Content -LiteralPath $codexHomeConfig -Encoding UTF8 -Value ($codexText + [Environment]::NewLine)

            $kiloConfig = [ordered]@{
                mcp = [ordered]@{
                    "BookStack-product-docs-mcp" = [ordered]@{
                        type = "remote"
                        url = "http://127.0.0.1:18009/mcp"
                        enabled = $true
                        managedBy = "vibecoding1c-mcp"
                        family = "vibecoding1c"
                        logicalId = "bookstack"
                    }
                    "external-product-docs" = [ordered]@{
                        type = "remote"
                        url = "http://127.0.0.1:19999/mcp"
                        enabled = $true
                    }
                }
            }
            Set-Content -LiteralPath (Join-Path $projectRoot ".kilo\kilo.json") -Encoding UTF8 -Value (($kiloConfig | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")
            [Environment]::SetEnvironmentVariable("BASE_CONFIGURATION_VERSION", $null, "Process")

            & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $script:TestCodexHomeConfigPath = $codexHomeConfig
                function Get-Vibecoding1cMcpCodexHomeConfigPath {
                    return $script:TestCodexHomeConfigPath
                }
                Write-Vibecoding1cMcpClientConfig -Client kilocode *> $null
            }

            $updatedCodex = Get-Content -Encoding UTF8 -Raw $codexHomeConfig
            $updatedKilo = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".kilo\kilo.json") | ConvertFrom-Json

            $updatedCodex | Should -Match "BookStack-product-docs-mcp"
            $updatedCodex | Should -Not -Match "1C-docs-mcp"
            $updatedCodex | Should -Match "external-product-docs"
            $updatedKilo.mcp.PSObject.Properties.Name | Should -Not -Contain "BookStack-product-docs-mcp"
            $updatedKilo.mcp.PSObject.Properties.Name | Should -Contain "1C-docs-mcp"
            $updatedKilo.mcp.PSObject.Properties.Name | Should -Contain "external-product-docs"
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            [Environment]::SetEnvironmentVariable("BASE_CONFIGURATION_VERSION", $oldBaseVersion, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "does not store concrete MCP license key values in tracked text files" {
        $tracked = @(& git -C $RepoRoot ls-files)
        $textExtensions = @(".ps1", ".md", ".json", ".jsonc", ".yml", ".yaml", ".example", ".gitignore", ".toml")
        foreach ($relativePath in $tracked) {
            if ($relativePath -match '[<>:"|?*\x00-\x1F]') {
                continue
            }
            $extension = [System.IO.Path]::GetExtension($relativePath)
            if ($textExtensions -notcontains $extension -and $relativePath -notlike "templates/*" -and $relativePath -notlike ".gitignore") {
                continue
            }
            $path = Join-Path $RepoRoot $relativePath
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                continue
            }
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Not -Match '(?m)^\s*LICENSE_KEY_[A-Z0-9_]+\s*=\s*[^#\s]+'
            $text | Should -Not -Match '(?m)^\s*ONEC_AI_TOKEN\s*=\s*(?!<)[^#\s]+'
            $text | Should -Not -Match '"ONEC_AI_TOKEN"\s*:\s*"(?!<)[^"]+"'
            $text | Should -Not -Match '(?m)^\s*BOOKSTACK_TOKEN_(ID|SECRET)\s*=\s*(?!<)[^#\s]+'
            $text | Should -Not -Match '"BOOKSTACK_TOKEN_(ID|SECRET)"\s*:\s*"(?!<)[^"]+"'
        }
    }

    It "consults the paired Vanessa source-build archive only for the exact active VAExtension pin" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vanessa-ui-mcp-paired-selection-" + [guid]::NewGuid().ToString("N"))
        $archivePath = Join-Path $tempRoot "unrelated-candidate.zip"
        $previousArchive = [Environment]::GetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", "Process")
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath $archivePath -Encoding UTF8 -Value "not a zip because it must not be consulted"
            [Environment]::SetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", $archivePath, "Process")
            $selection = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                function Get-VanessaMcpArtifactLockEntry {
                    return [pscustomobject]@{
                        assetName = "VAExtension.1.29-itl-r13.cfe"
                        version = "1.2.043.28"
                        sha256 = ("a" * 64)
                    }
                }
                $definition = [pscustomobject]@{lockKey="vaExtension"}
                return [pscustomobject]@{
                    hashMismatch = Save-VanessaMcpPairedSourceBuildArtifact -Definition $definition -AssetInfo ([pscustomobject]@{
                        name="VAExtension.1.29-itl-r13.cfe";version="1.2.043.28";expectedSha256=("b" * 64)
                    }) -TargetPath (Join-Path $tempRoot "hash-mismatch.cfe")
                    nameMismatch = Save-VanessaMcpPairedSourceBuildArtifact -Definition $definition -AssetInfo ([pscustomobject]@{
                        name="VAExtension.1.29.cfe";version="1.2.043.28";expectedSha256=("a" * 64)
                    }) -TargetPath (Join-Path $tempRoot "name-mismatch.cfe")
                }
            }
            $selection.hashMismatch | Should -BeFalse
            $selection.nameMismatch | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $tempRoot "hash-mismatch.cfe") | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $tempRoot "name-mismatch.cfe") | Should -BeFalse
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", $previousArchive, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "installs the exact local client MCP build after persisted stand settings overwrite the old runtime path" {
        $root = Join-Path $TestDrive 'Стенд CFE с пробелом'
        $names = @('DEPENDENCY_MODE', 'ITL_ARTIFACT_CACHE_ROOT', 'VANESSA_MCP_CLIENT_CFE_PATH', 'ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            $cache = Join-Path $root 'Общий кэш с пробелом'
            $candidateRoot = Join-Path $root 'Нативный кандидат с пробелом'
            New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c'), $candidateRoot | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'templates/project.json') -Destination (Join-Path $root '.agent-1c/project.json')
            $lock = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/dependency-lock.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $pin = $lock.dependencies.vanessaMcp.clientMcp
            $candidate = Join-Path $candidateRoot ([string]$pin.assetName)
            [IO.File]::WriteAllBytes($candidate, [Text.Encoding]::UTF8.GetBytes('fixture native CFE exact locked bytes'))
            $pin.sha256 = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
            $pin.url = 'https://unpublished.invalid/client-mcp/' + [string]$pin.assetName
            Write-McpFixturePackage -Root $root -Lock $lock
            [IO.File]::WriteAllText((Join-Path $root '.agent-1c/dependency-lock.json'), ($lock | ConvertTo-Json -Depth 30), [Text.UTF8Encoding]::new($false))
            $oldPath = Join-Path $cache 'vanessa-mcp-clientMcp/v0.6.5/d1093475a15e50a33ad48a64b61d09d1108b5a39328c73e6be17a5c914825e7f/client_mcp.cfe'
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $oldPath) | Out-Null
            [IO.File]::WriteAllBytes($oldPath, [Text.Encoding]::UTF8.GetBytes('old published client CFE'))
            $oldSha = (Get-FileHash -LiteralPath $oldPath -Algorithm SHA256).Hash.ToLowerInvariant()
            [IO.File]::WriteAllText((Join-Path $root '.dev.env'), "DEPENDENCY_MODE=locked`r`nITL_ARTIFACT_CACHE_ROOT=$cache`r`nVANESSA_MCP_CLIENT_CFE_PATH=$oldPath`r`n", [Text.UTF8Encoding]::new($true))
            $lockHash = (Get-FileHash -LiteralPath (Join-Path $root '.agent-1c/dependency-lock.json') -Algorithm SHA256).Hash
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                [Environment]::SetEnvironmentVariable('DEPENDENCY_MODE', 'locked', 'Process')
                [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', $cache, 'Process')
                [Environment]::SetEnvironmentVariable('VANESSA_MCP_CLIENT_CFE_PATH', $candidate, 'Process')
                [Environment]::SetEnvironmentVariable('ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE', $candidate, 'Process')
                $script:fixtureUrlRequests = 0
                function Invoke-WebRequest {
                    $script:fixtureUrlRequests++
                    throw 'Fixture immutable production URL is not published yet'
                }
                # The actual earlier post-copy caller rereads persisted stand settings.
                Save-VanessaAutomationSettingsToDotEnv -EpfPath (Join-Path $root 'fixture.epf') -Version 'fixture' *> $null
                (Get-EnvValue -Name 'VANESSA_MCP_CLIENT_CFE_PATH') | Should -BeExactly $oldPath
                $definition = @(Get-VanessaMcpArtifactDefinitions | Where-Object lockKey -eq 'clientMcp')[0]
                $target = Get-VanessaMcpManagedArtifactPath -Definition $definition
                Test-Path -LiteralPath $target | Should -BeFalse
                $artifact = Install-VanessaMcpArtifact -Definition $definition -ForceDownload
                $artifact.path | Should -BeExactly $target
                $artifact.sha256 | Should -BeExactly $pin.sha256
                $script:fixtureUrlRequests | Should -Be 0
                (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() | Should -BeExactly $pin.sha256
                (Get-FileHash -LiteralPath $oldPath -Algorithm SHA256).Hash.ToLowerInvariant() | Should -BeExactly $oldSha
                (Get-FileHash -LiteralPath (Join-Path $root '.agent-1c/dependency-lock.json') -Algorithm SHA256).Hash | Should -BeExactly $lockHash
                # A later cache edit still fails the ordinary locked-cache boundary.
                [IO.File]::WriteAllBytes($target, [Text.Encoding]::UTF8.GetBytes('changed cached CFE'))
                { Install-VanessaMcpArtifact -Definition $definition } | Should -Throw '*cached artifact SHA256 mismatch*'
                $script:fixtureUrlRequests | Should -Be 0
            }
        } finally {
            foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
        }
    }
    It "does not consume a local client MCP build for old pins or mismatched requests and rejects changed candidate bytes" {
        $root = Join-Path $TestDrive 'Кандидат CFE отрицательные границы'
        [void][IO.Directory]::CreateDirectory($root)
        $saved = [Environment]::GetEnvironmentVariable('ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE', 'Process')
        try {
            $candidate = Join-Path $root 'client_mcp.v0.6.5-itl-r1.cfe'
            [IO.File]::WriteAllBytes($candidate, [Text.Encoding]::UTF8.GetBytes('exact candidate bytes'))
            $hash = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE', $candidate, 'Process')
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                $script:fixtureActiveClientPin = [pscustomobject]@{
                    version='v0.6.5'; assetName='client_mcp.v0.6.5-itl-r1.cfe'; sha256=$hash
                    source='workflow-pinned'; downstreamRevision='itl-r1'; manifestSha256=('a' * 64)
                }
                function Get-VanessaMcpArtifactLockEntry { return $script:fixtureActiveClientPin }
                $definition = [pscustomobject]@{ lockKey='clientMcp' }
                $target = Join-Path $root 'not-admitted.cfe'
                foreach ($request in @(
                    [pscustomobject]@{name='client_mcp.cfe';version='v0.6.5';expectedSha256=$hash},
                    [pscustomobject]@{name='client_mcp.v0.6.5-itl-r1.cfe';version='old-version';expectedSha256=$hash},
                    [pscustomobject]@{name='client_mcp.v0.6.5-itl-r1.cfe';version='v0.6.5';expectedSha256=('b' * 64)}
                )) {
                    (Save-VanessaMcpClientSourceBuildArtifact -Definition $definition -AssetInfo $request -TargetPath $target) | Should -BeFalse
                    Test-Path -LiteralPath $target | Should -BeFalse
                }
                $exact = [pscustomobject]@{name='client_mcp.v0.6.5-itl-r1.cfe';version='v0.6.5';expectedSha256=$hash}
                $script:fixtureActiveClientPin.source = 'upstream release asset'
                (Save-VanessaMcpClientSourceBuildArtifact -Definition $definition -AssetInfo $exact -TargetPath $target) | Should -BeFalse
                Test-Path -LiteralPath $target | Should -BeFalse
                $script:fixtureActiveClientPin.source = 'workflow-pinned'
                [IO.File]::WriteAllBytes($candidate, [Text.Encoding]::UTF8.GetBytes('changed candidate bytes'))
                { Save-VanessaMcpClientSourceBuildArtifact -Definition $definition -AssetInfo $exact -TargetPath $target } | Should -Throw '*SHA256 mismatch*'
                Test-Path -LiteralPath $target | Should -BeFalse
                @(Get-ChildItem -LiteralPath $root -File -Filter '*.partial').Count | Should -Be 0
            }
        } finally {
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_MCP_CLIENT_SOURCE_BUILD_CFE', $saved, 'Process')
        }
    }
    It "caches Vanessa UI MCP CFE artifacts, shares them with a worktree, and verifies locked hashes" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vanessa-ui-mcp-cache-test-" + [guid]::NewGuid().ToString("N"))
        $masterRoot = Join-Path $tempRoot "master"
        $branchRoot = Join-Path $tempRoot "branch"
        $oldArtifactCacheRoot = [Environment]::GetEnvironmentVariable("ITL_ARTIFACT_CACHE_ROOT", "Process")
        $oldClientCfePath = [Environment]::GetEnvironmentVariable("VANESSA_MCP_CLIENT_CFE_PATH", "Process")
        $oldBuildArchive = [Environment]::GetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", "Process")

        try {
            [Environment]::SetEnvironmentVariable("VANESSA_MCP_CLIENT_CFE_PATH", $null, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ARTIFACT_CACHE_ROOT", (Join-Path $tempRoot "Общий кэш с пробелом"), "Process")
            New-Item -ItemType Directory -Force -Path (Join-Path $masterRoot ".agent-1c"), (Join-Path $branchRoot ".agent-1c"), (Join-Path $tempRoot "fixtures") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $masterRoot ".agent-1c\project.json")
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $branchRoot ".agent-1c\project.json")
            $clientSource = Join-Path $tempRoot "fixtures\client_mcp.cfe"
            $extensionSource = Join-Path $tempRoot "fixtures\VAExtension.1.32-itl-r1.cfe"
            Set-Content -LiteralPath $clientSource -Encoding UTF8 -Value "client fixture"
            Set-Content -LiteralPath $extensionSource -Encoding UTF8 -Value "extension fixture"
            $fixturePackage=New-McpCfeFixturePackage -ClientPath $clientSource -ExtensionPath $extensionSource -ExtensionVersion '1.2.043.42'
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE', (Join-Path $tempRoot 'paired-fixture.zip'), 'Process')
            Write-McpFixturePackage -Root $masterRoot -Lock $fixturePackage
            Write-McpFixturePackage -Root $branchRoot -Lock $fixturePackage
            Set-Content -LiteralPath (Join-Path $masterRoot ".dev.env") -Encoding UTF8 -Value @"
DEPENDENCY_MODE=fresh
"@

            $masterArtifacts = & {
                . $HelperPath -ProjectRoot $masterRoot -Action help *> $null
                function Get-VanessaMcpReleaseAssetInfo {
                    param([object]$Definition)
                    $isClient = [string]$Definition.lockKey -eq "clientMcp"
                    $fixturePath = $(if ($isClient) { $clientSource } else { $extensionSource })
                    return [pscustomobject]@{
                        url = $fixturePath
                        name = $(if ($isClient) { "client_mcp.cfe" } else { "VAExtension.1.32-itl-r1.cfe" })
                        version = $(if ($isClient) { "v0.6.5" } else { "1.2.043.42" })
                        expectedSha256 = (Get-FileHash -LiteralPath $fixturePath -Algorithm SHA256).Hash.ToLowerInvariant()
                        source = "targeted-test"
                    }
                }
                @(Install-VanessaMcpArtifacts)
            }
            $masterArtifacts.Count | Should -Be 2
            $masterClient = @($masterArtifacts | Where-Object { $_.key -eq "clientMcp" })[0]
            $masterExtension = @($masterArtifacts | Where-Object { $_.key -eq "vaExtension" })[0]
            $masterClient.path | Should -Not -BeNullOrEmpty
            $masterExtension.path | Should -Not -BeNullOrEmpty
            $masterClient.path | Should -Match ([regex]::Escape("Общий кэш с пробелом"))
            $masterClient.path | Should -Not -Match ([regex]::Escape($masterRoot))
            (Test-Path -LiteralPath $masterClient.path -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath $masterExtension.path -PathType Leaf) | Should -Be $true

            $masterLock = Get-Content -Encoding UTF8 -Raw (Join-Path $masterRoot ".agent-1c\dependency-lock.json") | ConvertFrom-Json
            $masterLock.dependencies.vanessaMcp.clientMcp.sha256 | Should -Be $masterClient.sha256
            $masterLock.dependencies.vanessaMcp.vaExtension.sha256 | Should -Be $masterExtension.sha256
            $masterLock.dependencies.vanessaMcp.clientMcp.assetName | Should -Be "client_mcp.cfe"

            & {
                . $HelperPath -ProjectRoot $masterRoot -Action help *> $null
                Copy-DotEnvToWorktree -WorktreePath $branchRoot
            }
            Copy-Item -LiteralPath (Join-Path $masterRoot ".agent-1c\dependency-lock.json") -Destination (Join-Path $branchRoot ".agent-1c\dependency-lock.json")
            $branchArtifacts = & {
                . $HelperPath -ProjectRoot $branchRoot -Action help *> $null
                @(Install-VanessaMcpArtifacts)
            }
            (@($branchArtifacts | Where-Object { $_.key -eq "clientMcp" })[0].path) | Should -Be $masterClient.path
            (@($branchArtifacts | Where-Object { $_.key -eq "vaExtension" })[0].path) | Should -Be $masterExtension.path

            $lockedManifest = Get-Content -Encoding UTF8 -Raw (Join-Path $branchRoot ".agent-1c\dependency-lock.json") | ConvertFrom-Json
            $lockedManifest.dependencies.vanessaMcp.clientMcp.version = "v0.6.5"
            $lockedManifest.dependencies.vanessaMcp.vaExtension.version = "1.2.043.42"
            Set-Content -LiteralPath (Join-Path $branchRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value (($lockedManifest | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
            Add-Content -LiteralPath (Join-Path $branchRoot ".dev.env") -Encoding UTF8 -Value "DEPENDENCY_MODE=locked"
            Set-Content -LiteralPath $masterClient.path -Encoding UTF8 -Value "corrupted fixture"

            {
                & {
                    . $HelperPath -ProjectRoot $branchRoot -Action help *> $null
                    Install-VanessaMcpArtifacts | Out-Null
                }
            } | Should -Throw "*SHA256 mismatch*"
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ARTIFACT_CACHE_ROOT", $oldArtifactCacheRoot, "Process")
            [Environment]::SetEnvironmentVariable("VANESSA_MCP_CLIENT_CFE_PATH", $oldClientCfePath, "Process")
            [Environment]::SetEnvironmentVariable("ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE", $oldBuildArchive, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "heals an invalid configured Vanessa UI MCP artifact path during forced refresh" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vanessa-ui-mcp-invalid-path-test-" + [guid]::NewGuid().ToString("N"))
        $environmentNames = @(
            "DEPENDENCY_MODE",
            "VANESSA_MCP_CLIENT_CFE_PATH",
            "VANESSA_MCP_CLIENT_CFE_VERSION",
            "VANESSA_MCP_CLIENT_CFE_SHA256",
            "VANESSA_MCP_VA_EXTENSION_CFE_PATH",
            "VANESSA_MCP_VA_EXTENSION_CFE_VERSION",
            "VANESSA_MCP_VA_EXTENSION_CFE_SHA256",
            "ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE",
            "ITL_ARTIFACT_CACHE_ROOT"
        )
        $previousEnvironment = @{}
        foreach ($name in $environmentNames) {
            $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
        }

        try {
            $artifactCacheRoot = Join-Path $tempRoot "Общий кэш с пробелом"
            [Environment]::SetEnvironmentVariable("ITL_ARTIFACT_CACHE_ROOT", $artifactCacheRoot, "Process")
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), (Join-Path $tempRoot "fixtures") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $tempRoot ".agent-1c\project.json")
            $clientSource = Join-Path $tempRoot "fixtures\client_mcp.cfe"
            $extensionSource = Join-Path $tempRoot "fixtures\VAExtension.1.29.cfe"
            Set-Content -LiteralPath $clientSource -Encoding UTF8 -Value "client fixture"
            Set-Content -LiteralPath $extensionSource -Encoding UTF8 -Value "extension fixture"
            $invalidExtensionPath = (Join-Path $tempRoot "legacy\VAExtension.1.29.cfe") + "C:\Users\other\worktree\.agent-1c\tools\vanessa-mcp\VAExtension.1.29.cfe"
            Write-McpFixturePackage -Root $tempRoot -Lock (New-McpCfeFixturePackage -ClientPath $clientSource -ExtensionPath $extensionSource -ExtensionVersion '1.2.043.28')
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE', (Join-Path $tempRoot 'paired-fixture.zip'), 'Process')
            Set-Content -LiteralPath (Join-Path $tempRoot ".dev.env") -Encoding UTF8 -Value @"
DEPENDENCY_MODE=fresh
VANESSA_MCP_VA_EXTENSION_CFE_PATH=$invalidExtensionPath
"@
            [Environment]::SetEnvironmentVariable("VANESSA_MCP_VA_EXTENSION_CFE_PATH", $invalidExtensionPath, "Process")

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $script:capturedWarnings = New-Object System.Collections.Generic.List[string]
                function Write-Warning {
                    param([string]$Message)
                    [void]$script:capturedWarnings.Add($Message)
                }
                function Get-VanessaMcpReleaseAssetInfo {
                    param([object]$Definition)

                    $isClient = [string]$Definition.lockKey -eq "clientMcp"
                    $fixturePath = $(if ($isClient) { $clientSource } else { $extensionSource })
                    return [pscustomobject]@{
                        url = $fixturePath
                        name = $(if ($isClient) { "client_mcp.cfe" } else { "VAExtension.1.29.cfe" })
                        version = $(if ($isClient) { "v0.6.5" } else { "1.2.043.28" })
                        expectedSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $fixturePath).Hash.ToLowerInvariant()
                        source = "targeted-test"
                    }
                }

                $artifacts = @(Install-VanessaMcpArtifacts -ForceDownload)
                return [pscustomobject]@{
                    artifacts = $artifacts
                    warnings = @($script:capturedWarnings)
                    dotEnv = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".dev.env")
                }
            }

            $result.artifacts.Count | Should -Be 2
            $clientArtifact = @($result.artifacts | Where-Object { $_.key -eq "clientMcp" })[0]
            $extensionArtifact = @($result.artifacts | Where-Object { $_.key -eq "vaExtension" })[0]
            (Test-Path -LiteralPath $clientArtifact.path -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath $extensionArtifact.path -PathType Leaf) | Should -Be $true
            $extensionArtifact.path | Should -Match ("^" + [regex]::Escape([System.IO.Path]::GetFullPath($artifactCacheRoot)))
            $extensionArtifact.path | Should -Not -Match ([regex]::Escape((Join-Path $tempRoot ".agent-1c\tools")))
            ($result.warnings -join [Environment]::NewLine) | Should -Match "ITL_VANESSA_MCP_ARTIFACT_PATH_INVALID"
            ($result.warnings -join [Environment]::NewLine) | Should -Match "VANESSA_MCP_VA_EXTENSION_CFE_PATH"
            ($result.warnings -join [Environment]::NewLine) | Should -Not -Match ([regex]::Escape($invalidExtensionPath))
            $result.dotEnv | Should -Match ("(?m)^VANESSA_MCP_VA_EXTENSION_CFE_PATH=" + [regex]::Escape($extensionArtifact.path) + "\r?$")
            $result.dotEnv | Should -Not -Match ([regex]::Escape($invalidExtensionPath))
        } finally {
            foreach ($name in $environmentNames) {
                if ($null -eq $previousEnvironment[$name]) {
                    Remove-Item -Path ("Env:" + $name) -ErrorAction SilentlyContinue
                } else {
                    [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], "Process")
                }
            }
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "wires Vanessa UI through the stable on-demand facade and local artifacts" {
        $entrypoint = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1")
        $actions = @("install-vanessa-mcp", "start-vanessa-mcp", "stop-vanessa-mcp", "vanessa-mcp-status")
        foreach ($action in $actions) {
            $entrypoint | Should -Not -Match ([regex]::Escape("`"$action`""))
        }

        $HelperText | Should -Match "itl-vanessa-ui"
        $HelperText | Should -Match "Get-ItlOnDemandPortKey"
        $HelperText | Should -Match "VANESSA_MCP_PORT_RANGE"
        $HelperText | Should -Match "client_mcp.cfe"
        $HelperText | Should -Match "VAExtension"
        $HelperText | Should -Match "Install-VanessaMcpArtifacts"
        $HelperText | Should -Match "Update-VanessaMcpArtifacts"
        $HelperText | Should -Match "Get-VanessaMcpArtifactLockEntry"
        $HelperText | Should -Match 'lockKey = "clientMcp"'
        $HelperText | Should -Match 'lockKey = "vaExtension"'
        $HelperText | Should -Match "VANESSA_MCP_CLIENT_CFE_PATH"
        $HelperText | Should -Match "VANESSA_MCP_VA_EXTENSION_CFE_PATH"
        $HelperText | Should -Match "runMcp;mcpPort="
        $HelperText | Should -Match 'Owner "ondemand-facade"'
        $HelperText | Should -Match "Vanessa UI MCP"
        $HelperText | Should -Match "Vanessa Automation verification"
        $HelperText | Should -Match "StartFeaturePlayer"

        $catalog = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\catalogs\vanessa-ui-v0.6.5-va-1.2.043.42.json") | ConvertFrom-Json
        @($catalog.tools).Count | Should -Be 38
        @($catalog.tools.name) | Should -Contain "search_for_steps_by_keywords"
        @($catalog.tools.name) | Should -Contain "run_scenario"

        $vanessaSkill = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")
        $vanessaSkill | Should -Match 'user_actions_recording'
        $vanessaSkill | Should -Match 'progressTokenProvided'
        $vanessaSkill | Should -Match 'progressNotificationsForwarded'
        $vanessaSkill | Should -Match 'execute_form_actions'
        $vanessaSkill | Should -Match 'get_window_list_os.*get_window_screenshot_os'
        $vanessaSkill | Should -Match 'questions_only.*one_question'
        $vanessaSkill | Should -Match 'reloadAndRunFromLine'
        $vanessaSkill | Should -Match '`callOutcome: unknown`.*`lastProgress`'
        $vanessaSkill | Should -Match 'mutating scenario times out, first run a read-only probe of the affected state, then repeat only the missing part'
        $vanessaSkill | Should -Match '`ITL_VANESSA_TESTCLIENT_NOT_CONNECTED`, call `itl_recover_connection`'

        $knowledgeTool = @($catalog.tools | Where-Object name -eq 'get_data_from_knowledge_base')[0]
        $searchType = [string]$knowledgeTool.inputSchema.properties.search_string.type
        $searchType | Should -Be 'string'
        $vanessaSkill | Should -Match '`search_string` is text'
        $screenshotTool = @($catalog.tools | Where-Object name -eq 'get_window_screenshot_os')[0]
        $screenshotTool.description | Should -Match 'get_window_list_os'
        $screenshotTool.description | Should -Not -Match 'вызвать get_window_screenshot_os'

        $mcpToolPath = ".agent-1c/tools/vanessa-mcp/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($mcpToolPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($mcpToolPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VANESSA_MCP_URL"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "VANESSA_MCP_CLIENT_CFE_PATH"
        (Test-Path -LiteralPath (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md") -PathType Leaf) | Should -Be $true
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match "Do \*\*not\*\* start Vanessa UI MCP merely because a request mentions a form"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match "resolve_tool"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match "call_tool"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match "one facade instance"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match 'status\.json.*JUnit.*error files.*event-log.*vanessa\.log.*TestClient `/Out`.*`/Out` is supplementary'
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md")) | Should -Match "Never ask the user to click through"
        (Test-Path -LiteralPath (Join-Path $RepoRoot ".kilo\commands\itl-vanessa-mcp.md") -PathType Leaf) | Should -Be $false
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")) | Should -Not -Match "start-vanessa-mcp"
        $kiloTemplateText = (Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_.FullName }) -join [Environment]::NewLine
        $kiloTemplateText | Should -Not -Match "/itl-vanessa-mcp"
    }

    It "removes default upstream ai_rules_1c MCP entries without deleting ITL or External MCP config" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-cleanup-test-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), (Join-Path $tempRoot ".codex"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".codex\config.toml") -Value @"
[mcp_servers."1c-code-metadata-mcp"]
url = "http://localhost:8000/mcp"
enabled = true

[mcp_servers."1c-ssl-mcp"]
url = "http://localhost:8007/mcp"
enabled = true
managedBy = "external-mcp"

# >>> vibecoding1c-mcp project
[mcp_servers."1c-code-metadata-mcp"]
url = "http://127.0.0.1:18100/mcp"
enabled = true
managedBy = "vibecoding1c-mcp"
family = "vibecoding1c"

[mcp_servers."1c-data-mcp"]
url = "http://127.0.0.1/published/hs/mcp"
enabled = true
managedBy = "vibecoding1c-mcp"
family = "vibecoding1c"
# <<< vibecoding1c-mcp project

[mcp_servers."custom-tool"]
url = "http://localhost:9999/mcp"
enabled = true
"@ -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "instructions": ["USER-RULES.md", "docs/custom.md"],
  "permission": { "bash": "ask" },
  "mcp": {
    "1c-code-metadata-mcp": {
      "type": "remote",
      "url": "http://localhost:8000/mcp",
      "enabled": true
    },
    "1C-docs-mcp": {
      "type": "remote",
      "url": "http://localhost:8003/mcp",
      "enabled": true,
      "managedBy": "ai_rules_1c"
    },
    "onec-syntax-checker-mcp": {
      "type": "remote",
      "url": "http://localhost:8001/mcp",
      "enabled": true,
      "managedBy": "ai_rules_1c"
    },
    "1c-ssl-mcp": {
      "type": "remote",
      "url": "http://localhost:8007/mcp",
      "enabled": true,
      "managedBy": "external-mcp",
      "family": "external"
    },
    "itl-demo-code": {
      "type": "remote",
      "url": "http://127.0.0.1:18100/mcp",
      "enabled": true,
      "managedBy": "vibecoding1c-mcp",
      "family": "vibecoding1c"
    },
    "1c-graph-metadata-mcp": {
      "type": "remote",
      "url": "http://127.0.0.1:18101/mcp",
      "enabled": true,
      "managedBy": "vibecoding1c-mcp",
      "family": "vibecoding1c"
    },
    "1c-data-mcp": {
      "type": "remote",
      "url": "http://127.0.0.1/published/hs/mcp",
      "enabled": true,
      "managedBy": "vibecoding1c-mcp",
      "family": "vibecoding1c"
    },
    "custom-tool": {
      "type": "remote",
      "url": "http://localhost:9999/mcp",
      "enabled": true,
      "managedBy": "external-mcp",
      "family": "external"
    }
  }
}
"@ -Encoding UTF8
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Remove-AiRules1cManagedMcpConfig
            }

            $codexText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".codex\config.toml")
            $codexText | Should -Not -Match "http://localhost:8000/mcp"
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1c-code-metadata-mcp"]'))
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1c-data-mcp"]'))
            $codexText | Should -Match "1c-ssl-mcp"
            $codexText | Should -Match "external-mcp"
            $codexText | Should -Match ([regex]::Escape("# >>> vibecoding1c-mcp project"))
            $codexText | Should -Match ([regex]::Escape("# <<< vibecoding1c-mcp project"))
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."custom-tool"]'))

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.PSObject.Properties["1c-code-metadata-mcp"] | Should -BeNullOrEmpty
            $kilo.mcp.PSObject.Properties["1C-docs-mcp"] | Should -BeNullOrEmpty
            $kilo.mcp.PSObject.Properties["onec-syntax-checker-mcp"] | Should -BeNullOrEmpty
            $kilo.mcp.'1c-ssl-mcp'.managedBy | Should -Be "external-mcp"
            $kilo.mcp.'itl-demo-code'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1c-graph-metadata-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1c-data-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'custom-tool'.managedBy | Should -Be "external-mcp"
            @($kilo.instructions) | Should -Be @("USER-RULES.md", "docs/custom.md")
            $kilo.permission.bash | Should -Be "ask"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "reconciles ai_rules_1c MCP entries only after ready vibecoding1c replacements are available" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-reconcile-ready-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".codex"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".codex\config.toml") -Value @"
[mcp_servers."1C-docs-mcp"]
url = "http://localhost:8003/mcp"
enabled = true

[mcp_servers."1c-code-metadata-mcp"]
url = "http://localhost:8000/mcp"
enabled = true

[mcp_servers."custom-tool"]
url = "http://localhost:9999/mcp"
enabled = true
managedBy = "external-mcp"
"@ -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "instructions": ["USER-RULES.md", "docs/custom.md"],
  "permission": { "bash": "ask" },
  "mcp": {
    "1C-docs-mcp": {
      "type": "remote",
      "url": "http://localhost:8003/mcp",
      "enabled": true
    },
    "1c-code-metadata-mcp": {
      "type": "remote",
      "url": "http://localhost:8000/mcp",
      "enabled": true,
      "managedBy": "ai_rules_1c"
    },
    "custom-tool": {
      "type": "remote",
      "url": "http://localhost:9999/mcp",
      "enabled": true,
      "managedBy": "external-mcp",
      "family": "external"
    },
    "ROCTUP MCP": {
      "type": "remote",
      "url": "http://localhost:18120/mcp",
      "enabled": true,
      "managedBy": "ondemand-facade"
    },
    "Vanessa UI MCP": {
      "type": "remote",
      "url": "http://localhost:18121/mcp",
      "enabled": true,
      "managedBy": "ondemand-facade"
    }
  }
}
"@ -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\client-managed.json") -Encoding UTF8 -Value '{"schemaVersion":1,"owners":{"kilocode/ondemand-facade":["ROCTUP MCP","Vanessa UI MCP"]}}'

            $reconcileHashes = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help -McpServerId code -McpProvider remote -McpConfigId trade *> $null

                function Get-Vibecoding1cMcpSelectionCompleteness {
                    return [pscustomobject]@{ isComplete = $true; reasons = @() }
                }
                function Get-Vibecoding1cMcpSelectedClientConfigNames {
                    return @(
                        "1C-docs-mcp",
                        "1c-templates-mcp",
                        "1c-syntax-checker-mcp",
                        "1c-code-check-mcp",
                        "1c-ssl-mcp",
                        "BookStack-product-docs-mcp",
                        "itl-mantis-ticket-mcp",
                        "1c-code-metadata-mcp",
                        "1c-graph-metadata-mcp"
                    )
                }
                function Get-Vibecoding1cMcpClientConfigEndpointSet {
                    $definitions = @(
                        @("docs", "1C-docs-mcp", "global"),
                        @("templates", "1c-templates-mcp", "global"),
                        @("syntax", "1c-syntax-checker-mcp", "global"),
                        @("codechecker", "1c-code-check-mcp", "global"),
                        @("ssl", "1c-ssl-mcp", "global"),
                        @("bookstack", "BookStack-product-docs-mcp", "global"),
                        @("mantis", "itl-mantis-ticket-mcp", "global"),
                        @("code", "1c-code-metadata-mcp", "project"),
                        @("graph", "1c-graph-metadata-mcp", "project")
                    )
                    $endpoints = @($definitions | ForEach-Object {
                        [pscustomobject]@{
                            id = $_[0]
                            name = "itl-$($_[0])"
                            url = "http://ready/$($_[0])"
                            scope = $_[2]
                            provider = "remote"
                            configId = $(if ($_[2] -eq "project") { "trade" } else { "" })
                            clientNames = [pscustomobject]@{ aiRules1c = $_[1] }
                        }
                    })
                    return [pscustomobject]@{
                        globalEndpoints = @($endpoints | Where-Object { $_.scope -eq "global" })
                        localEndpoints = @($endpoints | Where-Object { $_.scope -eq "project" })
                        allEndpoints = $endpoints
                    }
                }

                Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-ready" *> $null
                $first = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $script:ProjectRoot ".kilo\kilo.json")).Hash
                Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-ready-repeat" *> $null
                [pscustomobject]@{
                    first = $first
                    second = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $script:ProjectRoot ".kilo\kilo.json")).Hash
                }
            }
            $reconcileHashes.second | Should -Be $reconcileHashes.first

            $codexText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".codex\config.toml")
            $codexText | Should -Not -Match "http://localhost:8003/mcp"
            $codexText | Should -Not -Match "http://localhost:8000/mcp"
            $codexText | Should -Match "custom-tool"

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.'1C-docs-mcp'.url | Should -Be "http://ready/docs"
            $kilo.mcp.'1C-docs-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1C-docs-mcp'.timeout | Should -Be 300000
            $kilo.mcp.'1c-code-metadata-mcp'.url | Should -Be "http://ready/code"
            $kilo.mcp.'1c-code-metadata-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1c-code-metadata-mcp'.timeout | Should -Be 300000
            $kilo.mcp.'custom-tool'.managedBy | Should -Be "external-mcp"
            $kilo.mcp.'ROCTUP MCP'.managedBy | Should -Be "ondemand-facade"
            $kilo.mcp.'Vanessa UI MCP'.managedBy | Should -Be "ondemand-facade"
            @($kilo.instructions) | Should -Be @("USER-RULES.md", "docs/custom.md")
            $kilo.permission.bash | Should -Be "ask"
            $managed = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".agent-1c\mcp\client-managed.json") | ConvertFrom-Json
            # Kilo duplicate suppression also owns disabled OpenCode aliases.
            # Preserve all nine required endpoints and validate each extra mask;
            # a total-count assertion incorrectly rejects that valid final set.
            $readyNames = @('1C-docs-mcp','1c-templates-mcp','1c-syntax-checker-mcp','1c-code-check-mcp','1c-ssl-mcp','BookStack-product-docs-mcp','itl-mantis-ticket-mcp','1c-code-metadata-mcp','1c-graph-metadata-mcp')
            $ownedNames = @($managed.owners.'kilocode/vibecoding1c')
            foreach ($name in $readyNames) { $ownedNames | Should -Contain $name }
            @($ownedNames | Where-Object { $_ -in $readyNames }).Count | Should -Be 9
            $maskSources = @{}
            foreach ($name in $readyNames) { if ($name -match '^(?i)1c') { $maskSources['onec'+$name.Substring(2)]=$name } }
            foreach ($name in @($ownedNames | Where-Object { $_ -notin $readyNames })) {
                $maskSources.ContainsKey($name) | Should -BeTrue -Because 'only a planned disabled alias may supplement a required endpoint'
                $kilo.mcp.$name.enabled | Should -BeFalse
                $kilo.mcp.$name.managedBy | Should -Be 'vibecoding1c-mcp'
                $kilo.mcp.$name.url | Should -Be $kilo.mcp.($maskSources[$name]).url
            }
            @($managed.owners.'kilocode/ondemand-facade' | Sort-Object) | Should -Be @("ROCTUP MCP", "Vanessa UI MCP")
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "preserves all MCP entries when transactional replacement state is not ready" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-reconcile-missing-" + [guid]::NewGuid().ToString("N"))
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "instructions": ["USER-RULES.md", "docs/custom.md"],
  "mcp": {
    "1C-docs-mcp": {
      "type": "remote",
      "url": "http://localhost:8003/mcp",
      "enabled": true
    },
    "1c-data-mcp": {
      "type": "remote",
      "url": "http://localhost:8008/mcp",
      "enabled": true,
      "managedBy": "ai_rules_1c"
    },
    "custom-tool": {
      "type": "remote",
      "url": "http://localhost:9999/mcp",
      "enabled": true,
      "managedBy": "external-mcp",
      "family": "external"
    }
  }
}
"@ -Encoding UTF8

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{ isComplete = $false; reasons = @("fixture endpoint is not ready") } }
                function Get-Vibecoding1cMcpSelectedClientConfigNames { @("1C-docs-mcp", "1c-data-mcp") }
                function Get-Vibecoding1cMcpReadyClientConfigNames { @("1C-docs-mcp") }
                Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-missing" *> $null
            }

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.'1C-docs-mcp'.url | Should -Be "http://localhost:8003/mcp"
            $kilo.mcp.PSObject.Properties.Name | Should -Contain "1c-data-mcp"
            $kilo.mcp.'custom-tool'.managedBy | Should -Be "external-mcp"
            @($kilo.instructions) | Should -Be @("USER-RULES.md", "docs/custom.md")
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "preserves explicitly external Data MCP even when it uses the legacy placeholder" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-external-data-mcp-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value @'
{
  "mcp": {
    "1c-data-mcp": {
      "type": "remote",
      "url": "{INFOBASE_PUBLISH_URL}/hs/mcp",
      "enabled": true,
      "managedBy": "external-mcp",
      "family": "external"
    }
  }
}
'@
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Remove-StaleAiRules1cDataMcpConfig *> $null
            }
            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.'1c-data-mcp'.managedBy | Should -Be "external-mcp"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "restores MCP client config snapshot when replacement write fails" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-reconcile-rollback-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".codex"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".codex\config.toml") -Value @"
[mcp_servers."1C-docs-mcp"]
url = "http://localhost:8003/mcp"
enabled = true
"@ -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "mcp": {
    "1C-docs-mcp": {
      "type": "remote",
      "url": "http://localhost:8003/mcp",
      "enabled": true
    }

  }
}
"@ -Encoding UTF8
            $managedPath = Join-Path $tempRoot ".agent-1c\mcp\client-managed.json"
            [System.IO.File]::WriteAllText(
                $managedPath,
                '{"schemaVersion":1,"owners":{"kilocode/vibecoding1c":["1C-docs-mcp"]}}',
                [System.Text.UTF8Encoding]::new($false)
            )
            $managedBefore = (Get-FileHash -Algorithm SHA256 -LiteralPath $managedPath).Hash

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null

                function Get-Vibecoding1cMcpSelectionCompleteness {
                    return [pscustomobject]@{ isComplete = $true; reasons = @() }
                }
                function Get-Vibecoding1cMcpReadyClientConfigNames {
                    return @("1C-docs-mcp")
                }
                function Get-Vibecoding1cMcpSelectedClientConfigNames {
                    return @("1C-docs-mcp")
                }
                function Write-Vibecoding1cMcpClientConfig {
                    Set-Content -LiteralPath (Join-Path $script:ProjectRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"mcp":{}}'
                    Write-ItlManagedMcpState -State ([ordered]@{
                        schemaVersion = 1
                        owners = [ordered]@{ "kilocode/vibecoding1c" = @("changed") }
                    })
                    throw "simulated write failure"
                }

                { Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-rollback" *> $null } | Should -Throw "*rolled back*"
            }

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.'1C-docs-mcp'.url | Should -Be "http://localhost:8003/mcp"
            (Get-FileHash -Algorithm SHA256 -LiteralPath $managedPath).Hash | Should -Be $managedBefore
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "restores every client config byte when stale pruning fails inside the transaction" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-prune-rollback-" + [guid]::NewGuid().ToString("N"))
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")
        try {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", (Join-Path $tempRoot "local-home"), "Process")
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".codex"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            $codexPath = Join-Path $tempRoot ".codex\config.toml"
            $kiloPath = Join-Path $tempRoot ".kilo\kilo.json"
            [System.IO.File]::WriteAllBytes($codexPath, [byte[]](0xEF, 0xBB, 0xBF, 0x23, 0x20, 0x78, 0x0D, 0x0A))
            [System.IO.File]::WriteAllBytes($kiloPath, [System.Text.Encoding]::UTF8.GetBytes('{"mcp":{"custom":{"url":"http://custom"}}}'))
            $codexBefore = (Get-FileHash -Algorithm SHA256 -LiteralPath $codexPath).Hash
            $kiloBefore = (Get-FileHash -Algorithm SHA256 -LiteralPath $kiloPath).Hash

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{ isComplete = $true; reasons = @() } }
                function Get-Vibecoding1cMcpReadyClientConfigNames { @("1C-docs-mcp") }
                function Get-Vibecoding1cMcpSelectedClientConfigNames { @("1C-docs-mcp") }
                function Write-Vibecoding1cMcpClientConfig { Set-Content -LiteralPath $kiloPath -Encoding UTF8 -Value '{"mcp":{}}' }
                function Remove-AiRules1cManagedMcpConfig { @() }
                function Remove-StaleAiRules1cDataMcpConfig {
                    Set-Content -LiteralPath $kiloPath -Encoding UTF8 -Value "changed"
                    throw "simulated stale prune failure"
                }
                { Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-prune-rollback" *> $null } | Should -Throw "*rolled back*"
            }

            (Get-FileHash -Algorithm SHA256 -LiteralPath $kiloPath).Hash | Should -Be $kiloBefore
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps endpoint state for identical remote names in separate worktree contexts" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-state-context-" + [guid]::NewGuid().ToString("N"))
        $localHome = Join-Path $tempRoot "local-home"
        $oldHome = [Environment]::GetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), $localHome | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $localHome, "Process")

            $servers = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $base = [ordered]@{
                    id = "code"
                    scope = "project"
                    name = "itl-pm5corp-code"
                    url = "http://host:18100/mcp"
                    provider = "remote"
                    hostId = "host"
                    configId = "pm5corp"
                    health = "running"
                    projectSlug = "shared"
                    branchSlug = "shared"
                    gitBranch = "itldev/shared"
                }
                $first = [pscustomobject](ConvertTo-Vibecoding1cMcpHashtable -Object $base)
                $first | Add-Member -NotePropertyName projectRoot -NotePropertyValue (Join-Path $tempRoot "worktree-a") -Force
                $second = [pscustomobject](ConvertTo-Vibecoding1cMcpHashtable -Object $base)
                $second | Add-Member -NotePropertyName projectRoot -NotePropertyValue (Join-Path $tempRoot "worktree-b") -Force
                Set-Vibecoding1cMcpEndpointState -Runtime $first -Status "running"
                Set-Vibecoding1cMcpEndpointState -Runtime $second -Status "running"
                @((Read-Vibecoding1cMcpState).servers | Where-Object { $_.name -eq "itl-pm5corp-code" })
            }

            @($servers).Count | Should -Be 2
            @($servers.projectRoot | Sort-Object) | Should -Be @((Join-Path $tempRoot "worktree-a"), (Join-Path $tempRoot "worktree-b"))
        } finally {
            [Environment]::SetEnvironmentVariable("VIBECODING1C_MCP_LOCAL_HOME", $oldHome, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "preserves a complete client config when only part of the selected replacement set is ready" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-partial-ready-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            $kiloPath = Join-Path $tempRoot ".kilo\kilo.json"
            [System.IO.File]::WriteAllText($kiloPath, '{"mcp":{"1C-docs-mcp":{"url":"http://old/docs"},"1c-code-metadata-mcp":{"url":"http://old/code"},"custom":{"url":"http://custom"}}}', [System.Text.UTF8Encoding]::new($false))
            $before = (Get-FileHash -Algorithm SHA256 -LiteralPath $kiloPath).Hash

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{ isComplete = $true; reasons = @() } }
                function Get-Vibecoding1cMcpSelectedClientConfigNames { @("1C-docs-mcp", "1c-code-metadata-mcp") }
                function Get-Vibecoding1cMcpReadyClientConfigNames { @("1C-docs-mcp") }
                Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-partial-ready" 6>$null
            }

            $result.preserved | Should -BeTrue
            (Get-FileHash -Algorithm SHA256 -LiteralPath $kiloPath).Hash | Should -Be $before

            [System.IO.File]::WriteAllText($kiloPath, '{"mcp":{"1C-docs-mcp":{"url":"http://old/docs"},"custom":{"url":"http://custom"}}}', [System.Text.UTF8Encoding]::new($false))
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{ isComplete = $true; reasons = @() } }
                function Get-Vibecoding1cMcpSelectedClientConfigNames { @("1C-docs-mcp", "1c-code-metadata-mcp") }
                function Get-Vibecoding1cMcpReadyClientConfigNames { @("1C-docs-mcp") }
                { Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-partial-ready-incomplete" *> $null } |
                    Should -Throw "*ITL_MCP_RECONCILE_INTEGRITY_FAILED*"
            }
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "removes only the vibecoding1c owner set after explicit deselection" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-mcp-explicit-deselect-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value '{"schemaVersion":1,"family":"vibecoding1c","servers":[]}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value @'
{
  "mcp": {
    "1C-docs-mcp": { "type": "remote", "url": "http://old/docs", "enabled": true, "managedBy": "vibecoding1c-mcp", "family": "vibecoding1c" },
    "ROCTUP MCP": { "type": "remote", "url": "http://localhost:18120/mcp", "enabled": true, "managedBy": "ondemand-facade" },
    "Vanessa UI MCP": { "type": "remote", "url": "http://localhost:18121/mcp", "enabled": true, "managedBy": "ondemand-facade" },
    "custom": { "type": "remote", "url": "http://custom", "enabled": true, "managedBy": "external-mcp" }
  }
}
'@
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\client-managed.json") -Encoding UTF8 -Value @'
{"schemaVersion":1,"owners":{"kilocode/vibecoding1c":["1C-docs-mcp"],"kilocode/ondemand-facade":["ROCTUP MCP","Vanessa UI MCP"]}}
'@

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-Vibecoding1cMcpSelectionCompleteness { [pscustomobject]@{ isComplete = $true; reasons = @() } }
                function Get-Vibecoding1cMcpSelectedClientConfigNames { @() }
                function Get-Vibecoding1cMcpClientConfigEndpointSet { [pscustomobject]@{ globalEndpoints = @(); localEndpoints = @(); allEndpoints = @() } }
                Invoke-AiRules1cManagedMcpConfigReconcile -Operation "test-explicit-deselect" *> $null
            }

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.PSObject.Properties.Name | Should -Not -Contain "1C-docs-mcp"
            $kilo.mcp.'ROCTUP MCP'.managedBy | Should -Be "ondemand-facade"
            $kilo.mcp.'Vanessa UI MCP'.managedBy | Should -Be "ondemand-facade"
            $kilo.mcp.custom.managedBy | Should -Be "external-mcp"
            $managed = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".agent-1c\mcp\client-managed.json") | ConvertFrom-Json
            @($managed.owners.'kilocode/vibecoding1c').Count | Should -Be 0
            @($managed.owners.'kilocode/ondemand-facade').Count | Should -Be 2
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "inspects configured MCP status without changing an unattached or ambiguous invocation client (<Case>)" -TestCases @(
        @{ Case = 'single-unattached'; Clients = @('kilocode'); InvocationClient = ''; IdentifiedClient = 'codex'; ExpectedActive = @('itl-1c-docs/remote/stale'); ExpectedInvocation = ''; ExpectedStatus = 'ITL_CLIENT_NOT_ATTACHED' },
        @{ Case = 'multi-unattached'; Clients = @('kilocode', 'cursor'); InvocationClient = ''; IdentifiedClient = 'codex'; ExpectedActive = @('itl-1c-docs/remote/stale', 'itl-1c-templates/remote/stale'); ExpectedInvocation = ''; ExpectedStatus = 'ITL_CLIENT_NOT_ATTACHED' },
        @{ Case = 'multi-ambiguous'; Clients = @('kilocode', 'cursor'); InvocationClient = ''; IdentifiedClient = ''; ExpectedActive = @('itl-1c-docs/remote/stale', 'itl-1c-templates/remote/stale'); ExpectedInvocation = ''; ExpectedStatus = 'ITL_CLIENT_AMBIGUOUS' },
        @{ Case = 'attached-self-only'; Clients = @('kilocode', 'cursor'); InvocationClient = 'kilocode'; IdentifiedClient = 'codex'; ExpectedActive = @('itl-1c-docs/remote/stale'); ExpectedInvocation = 'kilocode'; ExpectedStatus = 'available' }
    ) {
        param($Case, $Clients, $InvocationClient, $IdentifiedClient, $ExpectedActive, $ExpectedInvocation, $ExpectedStatus)
        $root = Join-Path $TestDrive ('Статус MCP с пробелом ' + $Case)
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c'), (Join-Path $root '.kilo'), (Join-Path $root '.cursor') | Out-Null
        $configPath = Join-Path $root '.agent-1c/project.json'
        $manifestPath = Join-Path $root '.ai-rules.json'
        Set-Content -LiteralPath $configPath -Encoding UTF8 -Value (@{ aiRules = @{ tools = $Clients } } | ConvertTo-Json -Depth 5)
        Set-Content -LiteralPath $manifestPath -Encoding UTF8 -Value (@{ tools = $Clients; files = @{} } | ConvertTo-Json -Depth 5)
        Set-Content -LiteralPath (Join-Path $root '.kilo/kilo.json') -Encoding UTF8 -Value '{"mcp":{"1C-docs-mcp":{"type":"remote","url":"http://fixture/docs"}}}'
        Set-Content -LiteralPath (Join-Path $root '.cursor/mcp.json') -Encoding UTF8 -Value '{"mcpServers":{"Templates":{"type":"remote","url":"http://fixture/templates"}}}'
        $paths = @($configPath, $manifestPath, (Join-Path $root '.kilo/kilo.json'), (Join-Path $root '.cursor/mcp.json'))
        $before = @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
        & {
            . $HelperPath -ProjectRoot $root -Action help *> $null
            $AgentTarget = $InvocationClient
            function Get-InitAgentExecutionEnvironment { if ($IdentifiedClient) { return @{ CODEX_THREAD_ID = 'verified-test-executor' } }; return @{} }
            function Get-InitAgentExecutionProcessChain { return @() }
            $endpoints = @(
                [pscustomobject]@{ id = 'docs'; scope = 'global'; name = 'itl-1c-docs'; url = 'http://fixture/docs'; provider = 'remote'; family = 'vibecoding1c'; clientNames = [pscustomobject]@{ aiRules1c = '1C-docs-mcp' } },
                [pscustomobject]@{ id = 'templates'; scope = 'global'; name = 'itl-1c-templates'; url = 'http://fixture/templates'; provider = 'remote'; family = 'vibecoding1c'; clientNames = [pscustomobject]@{ aiRules1c = 'Templates' } }
            )
            function Get-Vibecoding1cMcpClientConfigEndpointSet { [pscustomobject]@{ allEndpoints = $endpoints } }
            function Get-Vibecoding1cMcpCurrentStateServers { @() }
            function Select-Vibecoding1cMcpManifestServers { $endpoints }
            function Test-Vibecoding1cMcpServerEnabled { return $true }
            function Get-Vibecoding1cMcpSelectedProvider { return 'remote' }
            function Test-Vibecoding1cMcpServerNeedsRemoteConfig { return $false }
            function Get-Vibecoding1cMcpSelectedHostId { return '' }
            function Get-Vibecoding1cMcpEndpointFreshness { return 'stale' }
            $summary = Get-Vibecoding1cMcpStatusSummary
            @($summary.active | Sort-Object) | Should -Be @($ExpectedActive | Sort-Object)
            $summary.invocationClient | Should -BeExactly $ExpectedInvocation
            $summary.clientSelectionStatus | Should -BeExactly $ExpectedStatus
            if ($ExpectedInvocation) { @($summary.inspectionClients) | Should -Be @($ExpectedInvocation) }
            else {
                @($summary.inspectionClients) | Should -Be $Clients
                if ($ExpectedStatus -eq 'ITL_CLIENT_NOT_ATTACHED') { { Get-ItlActiveClient } | Should -Throw '*ITL_CLIENT_NOT_ATTACHED*' }
                else { { Get-ItlActiveClient } | Should -Throw '*ITL_CLIENT_AMBIGUOUS*' }
                $summaryText = Write-Vibecoding1cMcpSummaryLines -Summary $summary 6>&1 | Out-String
                $summaryText | Should -Match 'read-only; invocation client unavailable'
                $summaryText | Should -Match 'membership unchanged'
            }
            $AgentTarget | Should -BeExactly $InvocationClient
            @(Get-AgentTargets) | Should -Be $Clients
        }
        @($paths | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash }) | Should -Be $before
    }

    It "does not inspect MCP config when installed membership disagrees with configured membership" {
        $root = Join-Path $TestDrive 'Несогласованный MCP с пробелом'
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c'), (Join-Path $root '.kilo') | Out-Null
        Set-Content -LiteralPath (Join-Path $root '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
        Set-Content -LiteralPath (Join-Path $root '.ai-rules.json') -Encoding UTF8 -Value '{"tools":["codex"],"files":{}}'
        & {
            . $HelperPath -ProjectRoot $root -Action help *> $null
            $AgentTarget = 'kilocode'
            $script:inspectionCalls = 0
            function Get-ItlClientMcpEndpointKeys { $script:inspectionCalls++; throw 'Invalid manifest must not reach config inspection' }
            function Get-Vibecoding1cMcpClientConfigEndpointSet { [pscustomobject]@{ allEndpoints = @() } }
            function Get-Vibecoding1cMcpCurrentStateServers { @() }
            function Select-Vibecoding1cMcpManifestServers { @() }
            $summary = Get-Vibecoding1cMcpStatusSummary
            $summary.clientSelectionError | Should -Match 'Configured and installed ai_rules_1c clients disagree'
            $summary.clientSelectionStatus | Should -BeExactly 'unavailable'
            @($summary.inspectionClients).Count | Should -Be 0
            $script:inspectionCalls | Should -Be 0
            { Get-ItlActiveClient -Client kilocode } | Should -Throw '*Configured and installed ai_rules_1c clients disagree*'
        }
    }

    It "does not report a ready endpoint as active when it is missing from the active client config" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-client-truth-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"mcp":{"custom":{"url":"http://custom"}}}'

            $summary = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $endpoint = [pscustomobject]@{
                    id = "docs"
                    scope = "global"
                    name = "itl-1c-docs"
                    url = "http://host/docs"
                    provider = "remote"
                    hostId = "host"
                    family = "vibecoding1c"
                    status = "running"
                    health = "running"
                    clientNames = [pscustomobject]@{ aiRules1c = "1C-docs-mcp" }
                }
                function Get-Vibecoding1cMcpClientConfigEndpointSet { [pscustomobject]@{ globalEndpoints = @($endpoint); localEndpoints = @(); allEndpoints = @($endpoint) } }
                function Get-Vibecoding1cMcpCurrentStateServers { @() }
                function Select-Vibecoding1cMcpManifestServers { @($endpoint) }
                function Test-Vibecoding1cMcpServerEnabled { return $true }
                function Get-Vibecoding1cMcpSelectedProvider { return "remote" }
                function Get-Vibecoding1cMcpSelectedHostId { return "host" }
                function Get-Vibecoding1cMcpServerNeedsRemoteConfig { return $false }
                Get-Vibecoding1cMcpStatusSummary
            }

            @($summary.active).Count | Should -Be 0
            ($summary.skipped -join [Environment]::NewLine) | Should -Match "docs/global/remote/client-config-missing"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "allocates on-demand Vanessa MCP ports per client instance" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-port-test-" + [guid]::NewGuid().ToString("N"))
        $oldRange = [Environment]::GetEnvironmentVariable("VANESSA_MCP_PORT_RANGE", "Process")
        $oldRegistryHome = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", "Process")
        $oldRegistryScope = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", "Process")

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            & git -C $tempRoot init *> $null
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", (Join-Path $tempRoot "port-registry"), "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $null, "Process")

            $basePort = 0
            for ($candidate = 41000; $candidate -lt 55000; $candidate += 10) {
                $probe1 = $null
                $probe2 = $null
                try {
                    $address = [System.Net.IPAddress]::Parse("127.0.0.1")
                    $probe1 = New-Object System.Net.Sockets.TcpListener($address, $candidate)
                    $probe2 = New-Object System.Net.Sockets.TcpListener($address, ($candidate + 1))
                    $probe1.Start()
                    $probe2.Start()
                    $basePort = $candidate
                    break
                } catch {
                } finally {
                    if ($null -ne $probe1) { $probe1.Stop() }
                    if ($null -ne $probe2) { $probe2.Stop() }
                }
            }
            $basePort | Should -BeGreaterThan 0

            [Environment]::SetEnvironmentVariable("VANESSA_MCP_PORT_RANGE", "$basePort..$($basePort + 1)", "Process")
            $ports = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $state = [pscustomobject]@{
                    devBranchName = "Current Branch"
                    safeDevBranchName = "current-branch"
                    devBranch = "itldev/current-branch"
                    stateProjectRoot = $tempRoot
                    worktreePath = $tempRoot
                }
                $family = Get-ItlOnDemandPortFamily -Family "vanessa-ui"
                $range = Get-VanessaMcpPortRange
                $firstKey = Get-ItlOnDemandPortKey -Family "vanessa-ui" -State $state -InstanceId ("a" * 32)
                $secondKey = Get-ItlOnDemandPortKey -Family "vanessa-ui" -State $state -InstanceId ("b" * 32)
                [pscustomobject]@{
                    first = Resolve-ItlManagedPort -Family $family -Key $firstKey -Start $range.start -End $range.end -State $state -Subject "Vanessa on-demand MCP port"
                    second = Resolve-ItlManagedPort -Family $family -Key $secondKey -Start $range.start -End $range.end -State $state -Subject "Vanessa on-demand MCP port"
                }
            }
            $ports.first | Should -Be $basePort
            $ports.second | Should -Be ($basePort + 1)
        } finally {
            [Environment]::SetEnvironmentVariable("VANESSA_MCP_PORT_RANGE", $oldRange, "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", $oldRegistryHome, "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $oldRegistryScope, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "allocates helper-managed ports through one shared registry across projects" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-shared-port-registry-test-" + [guid]::NewGuid().ToString("N"))
        $oldRegistryHome = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", "Process")
        $oldRegistryScope = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", "Process")
        $oldVanessaTestRange = [Environment]::GetEnvironmentVariable("VANESSA_TEST_PORT_RANGE", "Process")
        $oldRoctupRange = [Environment]::GetEnvironmentVariable("ROCTUP_MCP_PORT_RANGE", "Process")

        try {
            $projectA = Join-Path $tempRoot "project-a"
            $projectB = Join-Path $tempRoot "project-b"
            New-Item -ItemType Directory -Force -Path $projectA, $projectB | Out-Null
            & git -C $projectA init *> $null
            & git -C $projectB init *> $null

            $basePort = 0
            for ($candidate = 43000; $candidate -lt 55000; $candidate += 20) {
                $probes = @()
                try {
                    $ok = $true
                    $address = [System.Net.IPAddress]::Parse("127.0.0.1")
                    for ($offset = 0; $offset -lt 8; $offset++) {
                        $probe = New-Object System.Net.Sockets.TcpListener($address, ($candidate + $offset))
                        $probe.Start()
                        $probes += $probe
                    }
                    if ($ok) {
                        $basePort = $candidate
                        break
                    }
                } catch {
                } finally {
                    foreach ($probe in $probes) {
                        $probe.Stop()
                    }
                }
            }
            $basePort | Should -BeGreaterThan 0

            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", (Join-Path $tempRoot "port-registry"), "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $null, "Process")
            [Environment]::SetEnvironmentVariable("VANESSA_TEST_PORT_RANGE", "$basePort..$($basePort + 1)", "Process")
            [Environment]::SetEnvironmentVariable("ROCTUP_MCP_PORT_RANGE", "$($basePort + 4)..$($basePort + 5)", "Process")

            $vanessaTestA = & {
                . $HelperPath -ProjectRoot $projectA -Action help *> $null
                $state = [pscustomobject]@{ devBranchName = "Feature"; safeDevBranchName = "feature"; devBranch = "itldev/feature"; stateProjectRoot = $projectA; worktreePath = $projectA }
                Resolve-VanessaTestPort -State $state
            }
            $vanessaTestB = & {
                . $HelperPath -ProjectRoot $projectB -Action help *> $null
                $state = [pscustomobject]@{ devBranchName = "Feature"; safeDevBranchName = "feature"; devBranch = "itldev/feature"; stateProjectRoot = $projectB; worktreePath = $projectB }
                Resolve-VanessaTestPort -State $state
            }
            $vanessaTestA | Should -Not -Be $vanessaTestB

            $roctupA = & {
                . $HelperPath -ProjectRoot $projectA -Action help *> $null
                $state = [pscustomobject]@{ devBranchName = "Feature"; safeDevBranchName = "feature"; devBranch = "itldev/feature"; stateProjectRoot = $projectA; worktreePath = $projectA }
                Resolve-RoctupMcpPort -State $state
            }
            $roctupB = & {
                . $HelperPath -ProjectRoot $projectB -Action help *> $null
                $state = [pscustomobject]@{ devBranchName = "Feature"; safeDevBranchName = "feature"; devBranch = "itldev/feature"; stateProjectRoot = $projectB; worktreePath = $projectB }
                Resolve-RoctupMcpPort -State $state
            }
            $roctupA | Should -Not -Be $roctupB

            $vibecodingA = & {
                . $HelperPath -ProjectRoot $projectA -Action help *> $null
                function Get-Vibecoding1cMcpPortRange {
                    param([string]$Scope)
                    return [pscustomobject]@{ start = ($basePort + 6); end = ($basePort + 7) }
                }
                Resolve-Vibecoding1cMcpPort -Scope "project" -Key "project:itl-project-a-code" -ServerId "code" -ContainerName "itl-project-a-code"
            }
            $vibecodingB = & {
                . $HelperPath -ProjectRoot $projectB -Action help *> $null
                function Get-Vibecoding1cMcpPortRange {
                    param([string]$Scope)
                    return [pscustomobject]@{ start = ($basePort + 6); end = ($basePort + 7) }
                }
                Resolve-Vibecoding1cMcpPort -Scope "project" -Key "project:itl-project-b-code" -ServerId "code" -ContainerName "itl-project-b-code"
            }
            $vibecodingA | Should -Not -Be $vibecodingB
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", $oldRegistryHome, "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $oldRegistryScope, "Process")
            [Environment]::SetEnvironmentVariable("VANESSA_TEST_PORT_RANGE", $oldVanessaTestRange, "Process")
            [Environment]::SetEnvironmentVariable("ROCTUP_MCP_PORT_RANGE", $oldRoctupRange, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "rejects explicit managed port conflicts and reuses released allocations" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-managed-port-explicit-test-" + [guid]::NewGuid().ToString("N"))
        $oldRegistryHome = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", "Process")
        $oldRegistryScope = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", "Process")
        $listener = $null

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", (Join-Path $tempRoot "port-registry"), "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $null, "Process")

            $basePort = 0
            for ($candidate = 44000; $candidate -lt 55000; $candidate += 10) {
                $probe1 = $null
                $probe2 = $null
                try {
                    $address = [System.Net.IPAddress]::Parse("127.0.0.1")
                    $probe1 = New-Object System.Net.Sockets.TcpListener($address, $candidate)
                    $probe2 = New-Object System.Net.Sockets.TcpListener($address, ($candidate + 1))
                    $probe1.Start()
                    $probe2.Start()
                    $basePort = $candidate
                    break
                } catch {
                } finally {
                    if ($null -ne $probe1) { $probe1.Stop() }
                    if ($null -ne $probe2) { $probe2.Stop() }
                }
            }
            $basePort | Should -BeGreaterThan 0

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Resolve-ItlManagedPort -Family "test-family" -Key "one" -Start $basePort -End ($basePort + 1) -ExplicitPort $basePort -Subject "test port"
            } | Should -Be $basePort

            {
                & {
                    . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                    Resolve-ItlManagedPort -Family "test-family" -Key "two" -Start $basePort -End ($basePort + 1) -ExplicitPort $basePort -Subject "test port"
                }
            } | Should -Throw "*already reserved*"

            $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Parse("127.0.0.1"), ($basePort + 1))
            $listener.Start()
            {
                & {
                    . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                    Resolve-ItlManagedPort -Family "test-family" -Key "two" -Start $basePort -End ($basePort + 1) -ExplicitPort ($basePort + 1) -Subject "test port"
                }
            } | Should -Throw "*occupied*"
            $listener.Stop()
            $listener = $null

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Release-ItlManagedPortAllocation -Family "test-family" -Key "one"
                Resolve-ItlManagedPort -Family "test-family" -Key "two" -Start $basePort -End ($basePort + 1) -ExplicitPort $basePort -Subject "test port"
            } | Should -Be $basePort
        } finally {
            if ($null -ne $listener) {
                $listener.Stop()
            }
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", $oldRegistryHome, "Process")
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_SCOPE", $oldRegistryScope, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "selects vibecoding1c MCP embedding models from mocked hardware" {
        $results = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            [pscustomobject]@{
                Gpu6 = (Select-Vibecoding1cMcpEmbeddingModel -GpuMemoryMb 6144 -RamGb 32).modelId
                Gpu4 = (Select-Vibecoding1cMcpEmbeddingModel -GpuMemoryMb 4096 -RamGb 32).modelId
                Gpu3 = (Select-Vibecoding1cMcpEmbeddingModel -GpuMemoryMb 3072 -RamGb 32).modelId
                CpuLarge = (Select-Vibecoding1cMcpEmbeddingModel -GpuMemoryMb 0 -RamGb 32).modelId
                CpuSmall = (Select-Vibecoding1cMcpEmbeddingModel -GpuMemoryMb 0 -RamGb 8).modelId
            }
        }

        $results.Gpu6 | Should -Be "Qwen3-Embedding-4B-GGUF:Q8_0"
        $results.Gpu4 | Should -Be "Qwen3-Embedding-4B-GGUF:Q6_K"
        $results.Gpu3 | Should -Be "Qwen3-Embedding-4B-GGUF:Q4_K_M"
        $results.CpuLarge | Should -Be "intfloat/multilingual-e5-base"
        $results.CpuSmall | Should -Be "intfloat/multilingual-e5-small"
    }

    It "patches Data MCP tools XML from vcvalidatequery to validatequery" {
        $patched = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $catalogName = Get-DataMcpToolsCatalogLocalName
            $xml = @"
<DataExchange>
  <$catalogName>
    <Description>vcvalidatequery</Description>
  </$catalogName>
</DataExchange>
"@
            Convert-DataMcpToolsXmlText -Text $xml
        }

        $patched | Should -Match "<Description>validatequery</Description>"
        $patched | Should -Not -Match "vcvalidatequery"
    }

    It "patches a publication default.vrd with the Data MCP HTTP service" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("data-mcp-vrd-test-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "default.vrd") -Encoding UTF8 -Value @"
<?xml version="1.0" encoding="UTF-8"?>
<point xmlns="http://v8.1c.ru/8.2/virtual-resource-system"
       base="/published"
       ib="File='C:\base';Usr='Admin';Pwd=''"
       enable="false">
  <httpServices publishByDefault="false"/>
</point>
"@

            & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                Enable-DataMcpHttpService -PublicationDir $tempRoot *> $null
            }

            $vrdText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "default.vrd")
            $vrdText | Should -Match 'name="APA_MCP"'
            $vrdText | Should -Match 'rootUrl="mcp"'
            $vrdText | Should -Match 'enable="true"'
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "merges managed Codex TOML and Kilo MCP JSON without deleting unrelated entries" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vibecoding1c-mcp-config-test-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".codex"), (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".codex\config.toml") -Value @"
[mcp_servers.unrelated]
url = "http://localhost:9999/mcp"
"@ -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "mcp": {
    "unrelated": {
      "type": "remote",
      "url": "http://localhost:9999/mcp"
    },
    "external-tool": {
      "type": "remote",
      "url": "http://localhost:9998/mcp",
      "managedBy": "external-mcp",
      "family": "external"
    },
    "itl-old": {
      "type": "remote",
      "url": "http://localhost:1/mcp",
      "managedBy": "vibecoding1c-mcp",
      "family": "vibecoding1c"
    },
    "VanessaAutomation-demo": {
      "type": "remote",
      "url": "http://localhost:9874/mcp",
      "managedBy": "vanessa-mcp",
      "family": "vanessa",
      "scope": "branch"
    }
  }
}
"@ -Encoding UTF8

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help -McpServerId code -McpProvider remote -McpConfigId trade *> $null
                $endpoints = @(
                    [pscustomobject]@{ id = "docs"; name = "itl-1c-docs"; url = "http://127.0.0.1:18000/mcp"; scope = "global"; provider = "remote" },
                    [pscustomobject]@{ id = "code"; name = "itl-dead-code"; url = "http://127.0.0.1:18102/mcp"; scope = "project"; provider = "remote"; configId = "trade"; status = "stopped"; clientNames = [pscustomobject]@{ aiRules1c = "1c-code-metadata-mcp" } },
                    [pscustomobject]@{ id = "code"; name = "itl-trade-code"; url = "http://127.0.0.1:18100/mcp"; scope = "project"; provider = "remote"; configId = "trade"; clientNames = [pscustomobject]@{ aiRules1c = "1c-code-metadata-mcp" } },
                    [pscustomobject]@{ id = "code"; name = "itl-erp-code"; url = "http://127.0.0.1:18101/mcp"; scope = "project"; provider = "remote"; configId = "erp"; clientNames = [pscustomobject]@{ aiRules1c = "1c-code-metadata-mcp" } },
                    [pscustomobject]@{ id = "data"; name = "itl-current-data"; url = "http://localhost/current/hs/mcp"; scope = "branch"; provider = "local"; clientNames = [pscustomobject]@{ aiRules1c = "1c-data-mcp" } }
                )
                Write-Vibecoding1cMcpCodexConfig -Path (Join-Path $tempRoot ".codex\config.toml") -BlockId "project" -Endpoints $endpoints
                Write-Vibecoding1cMcpCodexConfig -Path (Join-Path $tempRoot ".codex\config.toml") -BlockId "project" -Endpoints $endpoints
                Write-Vibecoding1cMcpKiloConfig -Endpoints $endpoints
            }

            $codexText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".codex\config.toml")
            $codexText | Should -Match "mcp_servers.unrelated"
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1C-docs-mcp"]'))
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1c-code-metadata-mcp"]'))
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1c-data-mcp"]'))
            $codexText | Should -Match "http://127.0.0.1:18100/mcp"
            $codexText | Should -Match "http://localhost/current/hs/mcp"
            @([regex]::Matches($codexText, "tool_timeout_sec = 300")).Count | Should -Be 3
            $codexText | Should -Not -Match "http://127.0.0.1:18101/mcp"
            $codexText | Should -Not -Match "http://127.0.0.1:18102/mcp"
            @([regex]::Matches($codexText, [regex]::Escape("# >>> vibecoding1c-mcp project"))).Count | Should -Be 1

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.unrelated.url | Should -Be "http://localhost:9999/mcp"
            $kilo.mcp.'external-tool'.url | Should -Be "http://localhost:9998/mcp"
            $kilo.mcp.'external-tool'.family | Should -Be "external"
            $kilo.mcp.'VanessaAutomation-demo'.url | Should -Be "http://localhost:9874/mcp"
            $kilo.mcp.'VanessaAutomation-demo'.managedBy | Should -Be "vanessa-mcp"
            $kilo.mcp.'VanessaAutomation-demo'.family | Should -Be "vanessa"
            $kilo.mcp.PSObject.Properties["itl-old"] | Should -BeNullOrEmpty
            $kilo.mcp.'1c-code-metadata-mcp'.url | Should -Be "http://127.0.0.1:18100/mcp"
            $kilo.mcp.'1c-code-metadata-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1c-code-metadata-mcp'.family | Should -Be "vibecoding1c"
            $kilo.mcp.'1c-code-metadata-mcp'.logicalId | Should -Be "code"
            $kilo.mcp.'1c-code-metadata-mcp'.registryName | Should -Be "itl-trade-code"
            $kilo.mcp.'1c-code-metadata-mcp'.timeout | Should -Be 300000
            $kilo.mcp.'1c-data-mcp'.url | Should -Be "http://localhost/current/hs/mcp"
            $kilo.mcp.'1c-data-mcp'.timeout | Should -Be 300000
            $kilo.mcp.'1c-data-mcp'.managedBy | Should -Be "vibecoding1c-mcp"
            $kilo.mcp.'1c-data-mcp'.logicalId | Should -Be "data"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "writes branch-local Vanessa UI MCP into Kilo config without deleting custom entries" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("vanessa-mcp-kilo-config-test-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Value @"
{
  "mcp": {
    "custom-tool": {
      "type": "remote",
      "url": "http://localhost:9999/mcp",
      "managedBy": "external-mcp",
      "family": "external"
    },
    "VanessaAutomation-demo": {
      "type": "remote",
      "url": "http://localhost:9874/mcp",
      "managedBy": "vanessa-mcp",
      "family": "vanessa",
      "scope": "branch",
      "devBranchName": "demo",
      "safeDevBranchName": "demo"
    }
  }
}
"@ -Encoding UTF8

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $state = [pscustomobject]@{
                    devBranchName = "feature/demo"
                    safeDevBranchName = "feature-demo"
                    vanessaMcpPort = 9888
                    vanessaMcpUrl = "http://localhost:9888/mcp"
                }
                Write-VanessaMcpKiloConfig -State $state *> $null
            }

            $kilo = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".kilo\kilo.json") | ConvertFrom-Json
            $kilo.mcp.'custom-tool'.url | Should -Be "http://localhost:9999/mcp"
            $kilo.mcp.'custom-tool'.managedBy | Should -Be "external-mcp"
            $kilo.mcp.PSObject.Properties['VanessaAutomation-demo'] | Should -BeNullOrEmpty
            $kilo.mcp.'VanessaUi-feature-demo'.type | Should -Be "remote"
            $kilo.mcp.'VanessaUi-feature-demo'.url | Should -Be "http://localhost:9888/mcp"
            $kilo.mcp.'VanessaUi-feature-demo'.enabled | Should -Be $true
            $kilo.mcp.'VanessaUi-feature-demo'.timeout | Should -Be 120000
            $kilo.mcp.'VanessaUi-feature-demo'.managedBy | Should -Be "vanessa-ui-mcp"
            $kilo.mcp.'VanessaUi-feature-demo'.family | Should -Be "vanessa-ui"
            $kilo.mcp.'VanessaUi-feature-demo'.scope | Should -Be "branch"
            $kilo.mcp.'VanessaUi-feature-demo'.devBranchName | Should -Be "feature/demo"
            $kilo.mcp.'VanessaUi-feature-demo'.safeDevBranchName | Should -Be "feature-demo"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "connects Data MCP for a published branch with stubbed 1C calls" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("data-mcp-success-test-" + [guid]::NewGuid().ToString("N"))
        $publicationDir = Join-Path $tempRoot "publication"

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), $publicationDir | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $tempRoot ".agent-1c\project.json")
            Set-Content -LiteralPath (Join-Path $publicationDir "default.vrd") -Encoding UTF8 -Value @"
<?xml version="1.0" encoding="UTF-8"?>
<point xmlns="http://v8.1c.ru/8.2/virtual-resource-system" base="/published" ib="File='C:\base';Usr='Admin';Pwd=''" enable="false"/>
"@

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null

                function Ensure-DataMcpPackage {
                    return [pscustomobject]@{
                        cfePath = "C:\fake\OneMCP.cfe"
                        toolsXmlPath = "C:\fake\tools.xml"
                    }
                }
                function Ensure-DevBranchEnterpriseNormalized {
                    param([object]$State, [string]$Reason)
                    return $State
                }
                function Install-DataMcpExtension {
                    param([object]$State, [string]$CfePath)
                    $script:DataMcpCfePath = $CfePath
                    return "designer.log"
                }
                function Invoke-DataMcpToolsLoader {
                    param([object]$State, [string]$ToolsXmlPath)
                    $script:DataMcpToolsXmlPath = $ToolsXmlPath
                    return "tools-loader.json"
                }
                function Test-DataMcpEndpointReachable {
                    param([string]$Url)
                    return $true
                }
                function Write-Vibecoding1cMcpClientConfig {
                    $localEndpoints = @(Get-Vibecoding1cMcpCurrentEndpoints | Where-Object { [string](Get-Vibecoding1cMcpObjectValue -Object $_ -Name "scope" -Default "") -ne "global" })
                    Write-Vibecoding1cMcpCodexConfig -Path (Join-Path $script:ProjectRoot ".codex\config.toml") -BlockId "project" -Endpoints $localEndpoints
                    Write-Vibecoding1cMcpKiloConfig -Endpoints $localEndpoints
                }

                $state = [pscustomobject]@{
                    devBranchInfoBasePath = "C:\base"
                    infoBaseKind = "file"
                    publicationUrl = "http://localhost/published"
                }
                $updates = Install-DevBranchDataMcpBestEffort -State $state -PublicationUrl "http://localhost/published" -PublicationDir $publicationDir
                $updates.dataMcpStatus | Should -Be "running"
                $updates.dataMcpEndpointUrl | Should -Be "http://localhost/published/hs/mcp"
                $script:DataMcpCfePath | Should -Be "C:\fake\OneMCP.cfe"
                $script:DataMcpToolsXmlPath | Should -Be "C:\fake\tools.xml"
            }

            $codexText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot ".codex\config.toml")
            $codexText | Should -Match ([regex]::Escape('[mcp_servers."1c-data-mcp"]'))
            $codexText | Should -Match "http://localhost/published/hs/mcp"
            $vrdText = Get-Content -Encoding UTF8 -Raw (Join-Path $publicationDir "default.vrd")
            $vrdText | Should -Match 'name="APA_MCP"'
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "keeps published branch creation non-blocking when Data MCP package is missing" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("data-mcp-failure-test-" + [guid]::NewGuid().ToString("N"))
        $publicationDir = Join-Path $tempRoot "publication"

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), $publicationDir | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $tempRoot ".agent-1c\project.json")
            Set-Content -LiteralPath (Join-Path $publicationDir "default.vrd") -Encoding UTF8 -Value @"
<?xml version="1.0" encoding="UTF-8"?>
<point xmlns="http://v8.1c.ru/8.2/virtual-resource-system" base="/published" ib="File='C:\base';Usr='Admin';Pwd=''" enable="false"/>
"@

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null

                function Ensure-DataMcpPackage {
                    throw "MCP_1C_Distr.zip was not found"
                }
                function Ensure-DevBranchEnterpriseNormalized {
                    param([object]$State, [string]$Reason)
                    return $State
                }
                function Write-Vibecoding1cMcpClientConfig {
                    $localEndpoints = @(Get-Vibecoding1cMcpCurrentEndpoints | Where-Object { [string](Get-Vibecoding1cMcpObjectValue -Object $_ -Name "scope" -Default "") -ne "global" })
                    Write-Vibecoding1cMcpCodexConfig -Path (Join-Path $script:ProjectRoot ".codex\config.toml") -BlockId "project" -Endpoints $localEndpoints
                    Write-Vibecoding1cMcpKiloConfig -Endpoints $localEndpoints
                }

                $state = [pscustomobject]@{
                    devBranchInfoBasePath = "C:\base"
                    infoBaseKind = "file"
                    publicationUrl = "http://localhost/published"
                }
                $updates = Install-DevBranchDataMcpBestEffort -State $state -PublicationUrl "http://localhost/published" -PublicationDir $publicationDir 3>$null
                $updates.dataMcpStatus | Should -Be "failed"
                $updates.dataMcpError | Should -Match "MCP_1C_Distr.zip"
            }

            $codexPath = Join-Path $tempRoot ".codex\config.toml"
            if (Test-Path -LiteralPath $codexPath -PathType Leaf -ErrorAction SilentlyContinue) {
                (Get-Content -Encoding UTF8 -Raw $codexPath) | Should -Not -Match "1c-data-mcp"
            }
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "syncs Cursor MCP for an active Codex project without switching the client" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-sync-client-mcp-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $ondemandExe = Join-Path $tempRoot "itl-ondemand-mcp.exe"
        $oldOndemand = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", "Process")
        $oldInstallRoot = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", "Process")

        try {
            New-Item -ItemType Directory -Force -Path `
                (Join-Path $projectRoot ".agent-1c"),
                (Join-Path $projectRoot ".codex"),
                (Join-Path $projectRoot ".cursor\skills"),
                (Join-Path $projectRoot ".agents\skills\itl") | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["codex"],"files":{}}'
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Destination (Join-Path $projectRoot ".agent-1c\dependency-lock.json")
            Set-Content -LiteralPath (Join-Path $projectRoot ".codex\config.toml") -Encoding UTF8 -Value "model = `"codex-marker`"`n"
            Set-Content -LiteralPath (Join-Path $projectRoot ".cursor\mcp.json") -Encoding UTF8 -Value '{"mcpServers":{"external-keep":{"command":"keep-me"}}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".cursor\skills\keep-me.md") -Encoding UTF8 -Value "cursor-skill-marker"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl\SKILL.md") -Encoding UTF8 -Value "codex-skill-marker"
            Set-Content -LiteralPath $ondemandExe -Encoding UTF8 -Value "dummy-ondemand"
            $fixtureLock=Get-Content -LiteralPath (Join-Path $projectRoot '.agent-1c/dependency-lock.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $fixtureLock.dependencies.itlOndemandMcp.sha256=(Get-FileHash -LiteralPath $ondemandExe -Algorithm SHA256).Hash.ToLowerInvariant()
            # The pinned relay is the client command; an installed relay lets the entries be written.
            $relayBytes = [Text.Encoding]::UTF8.GetBytes("dummy-relay")
            $relaySha = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($relayBytes))).Replace("-", "").ToLowerInvariant()
            $fixtureLock.dependencies.itlOndemandRelay.sha256 = $relaySha
            $relayPath = Join-Path $tempRoot "relay\v1\$relaySha\itl-ondemand-relay-windows-amd64.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $relayPath) | Out-Null
            [IO.File]::WriteAllBytes($relayPath, $relayBytes)
            [IO.File]::WriteAllText((Join-Path $projectRoot '.agent-1c/dependency-lock.json'),($fixtureLock|ConvertTo-Json -Depth 100),[Text.UTF8Encoding]::new($false))
            Write-McpFixturePackage -Root $projectRoot -Lock $fixtureLock
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $ondemandExe, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", (Join-Path $tempRoot "ondemand"), "Process")

            $probe = Invoke-Agent1cEntrypointProbe `
                -ProbeId 'sync-client-mcp-cursor-codex' `
                -HelperPath $HelperPath `
                -ProjectRoot $projectRoot `
                -Action 'sync-client-mcp' `
                -Arguments @{ 'Client' = 'cursor'; 'AgentTarget' = 'codex' }
            # The child would otherwise detect whichever agent hosts this run.
            $probe.exitCode | Should -Be 0
            $probe.combinedText | Should -Match "Active client is unchanged: codex"
            $probe.combinedText | Should -Match "ai_rules_1c, skills, and generated command surfaces were not modified"
            $probe.combinedText | Should -Match "Перезагрузите окно Cursor"
            $probe.combinedText | Should -Match ([regex]::Escape("+ → MCP Servers"))
            $probe.combinedText | Should -Match "новый Agent-чат"
            $probe.combinedText | Should -Match "does not attach servers to an already open chat"

            $project = Get-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            @($project.aiRules.tools) | Should -Be @("codex")
            (Get-Content -LiteralPath (Join-Path $projectRoot ".codex\config.toml") -Raw -Encoding UTF8) | Should -Match "codex-marker"
            (Get-Content -LiteralPath (Join-Path $projectRoot ".cursor\skills\keep-me.md") -Raw -Encoding UTF8) | Should -Match "cursor-skill-marker"
            (Get-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl\SKILL.md") -Raw -Encoding UTF8) | Should -Match "codex-skill-marker"

            $cursorConfig = Get-Content -LiteralPath (Join-Path $projectRoot ".cursor\mcp.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $cursorConfig.mcpServers.'external-keep'.command | Should -Be "keep-me"
            @($cursorConfig.mcpServers.PSObject.Properties.Name) | Should -Contain "itl-roctup-data"
            @($cursorConfig.mcpServers.PSObject.Properties.Name) | Should -Contain "itl-vanessa-ui"
            $cursorConfig.mcpServers.'itl-vanessa-ui'.command | Should -Be $relayPath

            $firstJson = Get-Content -LiteralPath (Join-Path $projectRoot ".cursor\mcp.json") -Raw -Encoding UTF8
            $second = Invoke-Agent1cEntrypointProbe `
                -ProbeId 'sync-client-mcp-cursor-codex-idempotent' `
                -HelperPath $HelperPath `
                -ProjectRoot $projectRoot `
                -Action 'sync-client-mcp' `
                -Arguments @{ 'Client' = 'cursor'; 'AgentTarget' = 'codex' }
            $second.exitCode | Should -Be 0
            (Get-Content -LiteralPath (Join-Path $projectRoot ".cursor\mcp.json") -Raw -Encoding UTF8) | Should -BeExactly $firstJson
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $oldOndemand, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $oldInstallRoot, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
