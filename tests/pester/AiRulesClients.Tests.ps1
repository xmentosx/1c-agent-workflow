Describe "1C workflow ai_rules_1c client checks" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = $context.HelperPath
        function Write-AiRulesFixturePackage {
            param([string]$Root,[string]$Repo,[string]$Ref,[string]$Commit)
            $lock=Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/dependency-lock.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $lock.dependencies.aiRules1c=[pscustomobject]@{repo=$Repo;ref=$Ref;commit=$Commit}
            $folder=Join-Path $Root 'templates'
            [void][IO.Directory]::CreateDirectory($folder)
            [IO.File]::WriteAllText((Join-Path $folder 'dependency-lock.json'),($lock|ConvertTo-Json -Depth 100),[Text.UTF8Encoding]::new($false))
        }
    }
    BeforeEach {
        # Rules checkouts live in the durable ITL artifact cache; each case owns one.
        $savedArtifactCache = [Environment]::GetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', 'Process')
        [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', (Join-Path $TestDrive ('артефакты кэш ' + [guid]::NewGuid().ToString('N'))), 'Process')
    }
    AfterEach {
        [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', $savedArtifactCache, 'Process')
    }

    It 'uses the shared project skill only for the precise bundled source and owner' {
        & {
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            $path = '.agents/skills/grill-me/SKILL.md'
            $entry = [pscustomobject]@{ source='content/skills/grill-me'; owners=@('codex','kimi','pi','command-code') }
            $manifest = [pscustomobject]@{files=[pscustomobject]@{$path=$entry}}
            foreach ($client in 'kimi','pi','command-code') {
                (Get-AiRules1cInstalledSkillRoot -SkillName grill-me -Client $client -Manifest $manifest) |
                    Should -Be (Join-Path $TestDrive '.agents/skills/grill-me')
            }
            $entry.owners = @('codex')
            (Get-AiRules1cInstalledSkillRoot -SkillName grill-me -Client kimi -Manifest $manifest) |
                Should -Be (Join-Path $TestDrive '.kimi-code/skills/grill-me')
            $entry.owners = @('kimi')
            $entry.source = 'content/skills/another-skill'
            (Get-AiRules1cInstalledSkillRoot -SkillName grill-me -Client kimi -Manifest $manifest) |
                Should -Be (Join-Path $TestDrive '.kimi-code/skills/grill-me')
        }
    }

    It 'keys shared installer planning by the exact project pack set' {
        & {
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            $checkout = [pscustomobject]@{ root=$TestDrive; commit=('f' * 40) }
            function Assert-AiRulesMigrationCandidateScope { param($RulesRoot) }
            function Get-AiRulesCandidateInstallInventoryCore {
                param($Checkout,$Tools)
                $selection = Get-ItlRulePackSelection
                $calls.Add($selection)
                return @("rules/$selection.md")
            }
            $calls = [Collections.Generic.List[string]]::new()
            $results = @(Invoke-WorkflowUpdateRunSharedInputs {
                foreach ($AiRulesPacks in 'zup-hr','data-exchange','zup-hr','none') {
                    Get-AiRulesCandidateInstallInventory -Checkout $checkout -Tools @('codex','kimi')
                }
            })
            @($calls) | Should -Be @('zup-hr','data-exchange','none')
            $results | Should -Be @('rules/zup-hr.md','rules/data-exchange.md','rules/zup-hr.md','rules/none.md')
        }
    }

    It 'keeps one explicit pack set across preflight, branch replay and subsequent installs' {
        & {
            $project = Join-Path $TestDrive 'pack selection'
            [void][IO.Directory]::CreateDirectory((Join-Path $project '.agent-1c'))
            . $HelperPath -ProjectRoot $project -Action help *> $null
            $script:ConfigPath = Join-Path $project '.agent-1c/project.json'
            $script:ProjectRoot = $project
            [IO.File]::WriteAllText($script:ConfigPath, '{"aiRules":{"tools":["codex","kimi"]},"foreign":"keep"}')
            function Read-ProjectConfig { $script:Config = Read-Utf8Text $script:ConfigPath | ConvertFrom-Json }
            function Get-AgentTargets { 'codex','kimi' }
            Read-ProjectConfig
            $before = (Get-FileHash $script:ConfigPath).Hash
            Get-ItlRulePackSelection | Should -Be ''
            foreach ($value in 'meeting-to-tasks','none,zup-hr','all','unknown') {
                { Get-ItlRulePackSelection -Requested $value } | Should -Throw '*ITL_RULE_PACK_UNKNOWN*'
            }
            $AiRulesPacks = 'zup-hr,1c-compatible,data-exchange,zup-hr'
            $desired = Get-ItlRulePackSelection
            $desired | Should -Be '1c-compatible,data-exchange,zup-hr'
            { Save-ItlRulePackSelection -Selection $desired } | Should -Throw '*ITL_RULE_PACK_INCOMPLETE*'
            (Get-FileHash $script:ConfigPath).Hash | Should -Be $before
            $manifestPath = Join-Path $project '.ai-rules.json'
            [IO.File]::WriteAllText($manifestPath, '{"packs":["zup-hr","data-exchange","1c-compatible"]}')
            Save-ItlRulePackSelection -Selection $desired
            $AiRulesPacks = ''
            Get-ItlRulePackSelection | Should -Be $desired
            $before = (Get-FileHash $script:ConfigPath).Hash
            Save-ItlRulePackSelection -Selection $desired
            (Get-FileHash $script:ConfigPath).Hash | Should -Be $before
            [IO.File]::WriteAllText($manifestPath, '{"packs":[]}')
            Save-ItlRulePackSelection -Selection 'none'
            Get-ItlRulePackSelection | Should -Be 'none'
            $script:Config.foreign | Should -Be 'keep'
        }
    }

    It "offers the executing client first as recommended and selects it when the wizard answer is skipped" {
        $results = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            foreach ($defaultClient in @(Get-SupportedAgentTargets)) {
                $capture = [pscustomobject]@{
                    lines = [System.Collections.Generic.List[string]]::new()
                    prompt = ""
                }
                function Write-Host {
                    param([Parameter(Position = 0)]$Object)
                    [void]$capture.lines.Add([string]$Object)
                }
                function Read-Host {
                    param([Parameter(Position = 0)]$Prompt)
                    $capture.prompt = [string]$Prompt
                    return ""
                }

                [pscustomobject]@{
                    defaultClient = $defaultClient
                    selected = Read-InitAgentTarget -DefaultClient $defaultClient
                    choices = @(Get-InitAgentTargetChoices -DefaultClient $defaultClient)
                    supportedCount = @(Get-SupportedAgentTargets).Count
                    lines = @($capture.lines)
                    prompt = $capture.prompt
                }
            }
        }

        @($results).Count | Should -Be 12
        foreach ($result in @($results)) {
            $result.selected | Should -Be $result.defaultClient
            @($result.choices)[0] | Should -Be $result.defaultClient
            @($result.choices | Select-Object -Unique).Count | Should -Be $result.supportedCount
            @($result.lines) | Should -Contain "1. [x] $($result.defaultClient) (recommended)"
            @($result.lines | Where-Object { $_ -match '^\d+\. \[ \]' }).Count | Should -Be ($result.supportedCount - 1)
            $result.prompt | Should -Match ("\[" + [regex]::Escape($result.defaultClient) + "\]$")
        }
    }

    It "adds multiple clients by number or name and deduplicates them while keeping the default" {
        $results = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            foreach ($answer in @("2, 4", "KILO cursor codex kilo", "2 cursor, 1")) {
                $inputAnswer = $answer
                function Read-Host { return $inputAnswer }
                [pscustomobject]@{ selected = @(Read-InitAgentTarget -DefaultClient codex 6>$null) }
            }
        }
        foreach ($result in @($results)) {
            @($result.selected) | Should -Be @("codex", "kilocode", "cursor")
        }
    }

    It "rejects the whole invalid selection and does not retain clients from failed input" {
        $results = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            foreach ($invalid in @("2 unknown", "4 99", "0", "-1", ",,,")) {
                $inputs = [Collections.Generic.Queue[string]]::new()
                $inputs.Enqueue($invalid)
                $inputs.Enqueue("")
                function Read-Host { return $inputs.Dequeue() }
                [pscustomobject]@{
                    selected = @(Read-InitAgentTarget -DefaultClient codex 6>$null)
                    remaining = $inputs.Count
                }
            }
        }
        foreach ($result in @($results)) {
            @($result.selected) | Should -Be @("codex")
            $result.remaining | Should -Be 0
        }
    }

    It "carries wizard selection '<inputValue>' through normalization and persistence to rules installation" -ForEach @(
        @{ inputValue = ""; expectedClients = @("codex") }
        @{ inputValue = "2 cursor"; expectedClients = @("codex", "kilocode", "cursor") }
    ) {
        $root = Join-Path $TestDrive "client selection Кириллица"
        New-Item -ItemType Directory -Path (Join-Path $root ".agent-1c") -Force | Out-Null
        $result = & {
            . $HelperPath -ProjectRoot $root -Action help *> $null
            $AgentTarget = ""
            function Get-InitAgentTargetDefault { return "codex" }
            function Read-Host { return $inputValue }
            function Read-InitPlatformPath { return "C:\platform\1cv8.exe" }
            function Import-ItlProductProjectSetup {}
            function Read-ItlProductProjectInitFamily { return "PM5" }
            function Get-ItlCatalogField { return "" }
            $script:PreparedCatalogCandidate = @{ binding = @{ projectId = "fixture" } }
            function Read-InitInfoBaseKind { return "file" }
            function Read-InitWizardFileInfoBaseAnswers {
                return [pscustomobject]@{ sourceInfoBasePath = "C:\bases\source"; sourceUsesRepository = $false }
            }
            $raw = Read-InitWizardAnswersOnce 6>$null
            # The catalog and dependency owners are outside this client-selection fixture.
            $raw.catalogMode = "legacy"
            $raw.projectId = ""
            $answers = Normalize-InitAnswers -Answers $raw
            Assert-InitAnswers -Answers $answers
            $summary = [Collections.Generic.List[string]]::new()
            function Write-Host { param([Parameter(Position=0)]$Object) [void]$summary.Add([string]$Object) }
            Write-InitWizardAnswersSummary -Answers $raw
            function Set-DotEnvValues {}
            function Set-ProjectBaseConfigurationVersion {}
            function Set-DependencyLockMode {}
            function Import-DotEnv {}
            Save-InitAnswers -Answers $answers
            Read-ProjectConfig
            # A plain terminal has no executor marker. The initial wizard choice
            # remains the session client even when several clients are attached.
            Remove-Variable -Name AgentTarget -Scope Local
            function Get-InitAgentExecutionEnvironment { return @{} }
            function Get-InitAgentExecutionProcessChain { return @() }
            # Installer consumes this same project set; session selection must not collapse it.
            [pscustomobject]@{
                rawClients = $raw.agentTargets
                normalizedClients = $answers.agentTargets
                tools = @(Get-AiRules1cTools)
                session = Get-ItlActiveClient
                summary = @($summary)
            }
        }
        @($result.rawClients) | Should -Be $expectedClients
        @($result.normalizedClients) | Should -Be $expectedClients
        @($result.tools) | Should -Be $expectedClients
        $result.session | Should -Be "codex"
        $result.summary | Should -Contain ("Agent clients: " + ($expectedClients -join ", "))
        $saved = Get-Content (Join-Path $root ".agent-1c/project.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        @($saved.aiRules.tools) | Should -Be $expectedClients
    }

    It "keeps legacy JSON client answers and validates an explicit client set before saving" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $AgentTarget = ""
            $legacy = Normalize-InitAnswers -Answers ([pscustomobject]@{
                agentTarget = "codex"; platformPath = "C:\1cv8.exe"; sourceInfoBasePath = "C:\base"; sourceUsesRepository = $false; sourceInfoBaseUnsafeActionProtectionMode = "manual-confirm"
            })
            Assert-InitAnswers -Answers $legacy
            $multiple = Normalize-InitAnswers -Answers ([pscustomobject]@{
                agentTargets = @("codex", "cursor", "codex"); platformPath = "C:\1cv8.exe"; sourceInfoBasePath = "C:\base"; sourceUsesRepository = $false; sourceInfoBaseUnsafeActionProtectionMode = "manual-confirm"
            })
            Assert-InitAnswers -Answers $multiple
            $errors = foreach ($clients in @(@("unknown"), @("cursor"), @())) {
                $invalid = $legacy | Select-Object *
                $invalid.agentTargets = $clients
                try { Assert-InitAnswers -Answers $invalid; "unexpected" } catch { $_.Exception.Message }
            }
            [pscustomobject]@{ legacy = $legacy; multiple = $multiple; errors = @($errors) }
        }
        @($result.legacy.agentTargets) | Should -Be @("codex")
        @($result.multiple.agentTargets) | Should -Be @("codex", "cursor")
        $result.multiple.agentTarget | Should -Be "codex"
        $result.errors.Count | Should -Be 3
        foreach ($errorText in $result.errors) { $errorText | Should -Match "agentTargets" }
    }

    It "detects supported agent runtimes from inherited markers and the process chain" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $environmentCases = [ordered]@{
                codex = @{ CODEX_THREAD_ID = "thread-test" }
                "claude-code" = @{ CLAUDECODE = "1" }
                kilocode = @{ KILOCODE_FEATURE = "vscode-extension" }
                cursor = @{ CURSOR_TRACE_ID = "trace-test" }
            }
            $processCases = [ordered]@{
                codex = "codex.exe"
                "claude-code" = "claude.exe"
                kilocode = "kilo.exe"
                cursor = "Cursor.exe"
                opencode = "opencode.exe"
                kimi = "kimi.exe"
                qwen = "qwen.exe"
                "command-code" = "command-code.exe"
                cline = "cline.exe"
                zcode = "zcode.exe"
                mimocode = "mimocode.exe"
                pi = "pi.exe"
            }
            [pscustomobject]@{
                environment = @($environmentCases.Keys | ForEach-Object {
                    [pscustomobject]@{
                        expected = $_
                        actual = Resolve-InitAgentTargetFromExecutionContext -Environment $environmentCases[$_] -ProcessChain @()
                    }
                })
                process = @($processCases.Keys | ForEach-Object {
                    [pscustomobject]@{
                        expected = $_
                        actual = Resolve-InitAgentTargetFromExecutionContext -Environment @{} -ProcessChain @([pscustomobject]@{ name = $processCases[$_]; executablePath = ""; commandLine = "" })
                    }
                })
                nested = Resolve-InitAgentTargetFromExecutionContext `
                    -Environment @{ CLAUDECODE = "1" } `
                    -ProcessChain @([pscustomobject]@{ name = "Cursor.exe"; executablePath = ""; commandLine = "" })
                nestedProcess = Resolve-InitAgentTargetFromExecutionContext `
                    -Environment @{} `
                    -ProcessChain @(
                        [pscustomobject]@{ name = "opencode.exe"; executablePath = ""; commandLine = "" },
                        [pscustomobject]@{ name = "Cursor.exe"; executablePath = ""; commandLine = "" }
                    )
                unknown = Resolve-InitAgentTargetFromExecutionContext -Environment @{} -ProcessChain @()
            }
        }

        foreach ($case in @($result.environment) + @($result.process)) {
            $case.actual | Should -Be $case.expected
        }
        $result.nested | Should -Be "claude-code"
        $result.nestedProcess | Should -Be "opencode"
        $result.unknown | Should -Be ""
    }

    It "does not let a Pester worker inherit the identity of the agent hosting the gate" {
        $saved = @{}
        foreach ($name in @('ITL_TEST_AGENT_HOST_ISOLATED', 'CLAUDECODE')) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        try {
            $result = & {
                . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
                $env:CLAUDECODE = '1'
                $env:ITL_TEST_AGENT_HOST_ISOLATED = $null
                $hosted = [pscustomobject]@{ environment = Get-InitAgentExecutionEnvironment; chain = @(Get-InitAgentExecutionProcessChain) }
                $env:ITL_TEST_AGENT_HOST_ISOLATED = '1'
                [pscustomobject]@{ hosted = $hosted; environment = Get-InitAgentExecutionEnvironment; chain = @(Get-InitAgentExecutionProcessChain) }
            }
            $result.hosted.environment['CLAUDECODE'] | Should -Be '1'
            @($result.hosted.chain).Count | Should -BeGreaterThan 0
            $result.environment.Count | Should -Be 0
            @($result.chain).Count | Should -Be 0
            # The worker is the boundary that grants this isolation to every fixture.
            [IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts/run-pester-shard.ps1')) | Should -Match ([regex]::Escape('$env:ITL_TEST_AGENT_HOST_ISOLATED = "1"'))
        } finally {
            foreach ($name in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
        }
    }

    It "preserves the configured client set while selecting a session client" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-targets-" + [guid]::NewGuid().ToString("N"))
        $savedAgentTools = [Environment]::GetEnvironmentVariable("AGENT_TOOLS", "Process")

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex","kilocode"]}}'

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $fromConfig = @(Get-AiRules1cTools)
                [Environment]::SetEnvironmentVariable("AGENT_TOOLS", "cursor,kilo", "Process")
                $fromEnvironment = @(Get-AiRules1cTools)
                [Environment]::SetEnvironmentVariable("AGENT_TOOLS", $null, "Process")
                $AgentTarget = "claude-code"
                $fromExplicit = @(Get-AiRules1cTools)
                $missingSession = ""
                try { Get-ItlActiveClient -Client 'claude-code' | Out-Null } catch { $missingSession = $_.Exception.Message }
                [pscustomobject]@{
                    fromConfig = $fromConfig
                    fromEnvironment = $fromEnvironment
                    fromExplicit = $fromExplicit
                    missingSession = $missingSession
                }
            }

            @($result.fromConfig) | Should -Be @("codex", "kilocode")
            @($result.fromEnvironment) | Should -Be @("codex", "kilocode")
            @($result.fromExplicit) | Should -Be @("codex", "kilocode")
            $result.missingSession | Should -Match "ITL_CLIENT_NOT_ATTACHED"
        } finally {
            [Environment]::SetEnvironmentVariable("AGENT_TOOLS", $savedAgentTools, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "selects an explicitly attached session client and rejects an absent one" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-session-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot '.agent-1c') | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot '.agent-1c\project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["codex","cursor"]}}'
            Set-Content -LiteralPath (Join-Path $tempRoot '.ai-rules.json') -Encoding UTF8 -Value '{"tools":["cursor","codex"],"files":{}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $selected = Get-ItlActiveClient -Client 'cursor'
                $missing = ''
                try { Get-ItlActiveClient -Client 'kilocode' | Out-Null } catch { $missing = $_.Exception.Message }
                [pscustomobject]@{ selected = $selected; missing = $missing }
            }
            $result.selected | Should -Be 'cursor'
            $result.missing | Should -Match 'ITL_CLIENT_NOT_ATTACHED'
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It "resolves ai_rules skills through every active client adapter" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-skill-roots-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $records = @()
                foreach ($client in @(Get-SupportedAgentTargets)) {
                    $AgentTarget = $client
                    Set-ProjectAiRulesClient -Client $client
                    Read-ProjectConfig | Out-Null
                    Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value (([ordered]@{ tools = @($client); files = [ordered]@{} } | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
                    $adapter = Get-ItlClientAdapter -Client $client
                    $expectedSkillRoot = Join-Path (Join-Path $tempRoot ([string]$adapter.skillsPath)) "1c-metadata-manage"
                    $toolRoot = Join-Path $expectedSkillRoot "tools\1c-cfe-manage\scripts"
                    New-Item -ItemType Directory -Force -Path $toolRoot | Out-Null
                    Set-Content -LiteralPath (Join-Path $toolRoot "cfe-init.ps1") -Encoding ASCII -Value "# fixture"
                    Set-Content -LiteralPath (Join-Path $toolRoot "cfe-validate.ps1") -Encoding ASCII -Value "# fixture"

                    $resolvedSkillRoot = Get-AiRules1cInstalledSkillRoot -SkillName "1c-metadata-manage"
                    $resolvedTools = Get-ExtensionLifecycleToolPaths
                    $records += [pscustomobject]@{
                        client = $client
                        expectedSkillRoot = [System.IO.Path]::GetFullPath($expectedSkillRoot)
                        resolvedSkillRoot = [System.IO.Path]::GetFullPath($resolvedSkillRoot)
                        init = [System.IO.Path]::GetFullPath([string]$resolvedTools.init)
                        validate = [System.IO.Path]::GetFullPath([string]$resolvedTools.validate)
                    }
                }

                $AgentTarget = "kilocode"
                Set-ProjectAiRulesClient -Client "kilocode"
                Read-ProjectConfig | Out-Null
                Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"tools":["kilocode"],"files":{}}'
                $kiloInit = Join-Path $tempRoot ".kilo\skills\1c-metadata-manage\tools\1c-cfe-manage\scripts\cfe-init.ps1"
                Remove-Item -LiteralPath $kiloInit -Force
                $missingError = ""
                try { Get-ExtensionLifecycleToolPaths | Out-Null } catch { $missingError = $_.Exception.Message }

                [pscustomobject]@{ records = $records; missingError = $missingError }
            }

            @($result.records).Count | Should -Be 12
            foreach ($record in @($result.records)) {
                $record.resolvedSkillRoot | Should -Be $record.expectedSkillRoot
                $record.init | Should -Be (Join-Path $record.expectedSkillRoot "tools\1c-cfe-manage\scripts\cfe-init.ps1")
                $record.validate | Should -Be (Join-Path $record.expectedSkillRoot "tools\1c-cfe-manage\scripts\cfe-validate.ps1")
            }
            $result.missingError | Should -Match "active ai_rules_1c client 'kilocode'"
            $result.missingError | Should -Match "Checked: .*cfe-init\.ps1 and .*cfe-validate\.ps1"
            $result.missingError | Should -Match "Missing: .*\.kilo.*cfe-init\.ps1"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps hardcoded shared skill paths limited to workflow-owned skills" {
        $allowed = @(
            "1c-workflow",
            "1c-workflow-fast",
            "product-docs",
            "itl-user-guides",
            "itl-roctup-1c-data",
            "itl-vanessa-ui-mcp",
            "itl-remote-runner",
            "itl-remote-agent",
            "itl-performance",
            "itl-document-change",
            "itl-publish-change-to-mantis",
            "itl",
            "itl-litemode",
            "itl-status",
            "itl-new-config-branch",
            "itl-new-extension-branch",
            "itl-switch-client",
            "itl-update-workflow",
            "itl-check",
            "itl-sync-master",
            "itl-refresh",
            "itl-refresh-lite",
            "itl-refresh-all",
            "itl-reset-branch",
            "itl-lock-objects",
            "itl-result",
            "itl-verify-fix"
        )
        $violations = @()
        $scriptsRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts"
        foreach ($file in @(Get-ChildItem -LiteralPath $scriptsRoot -Recurse -File -Filter "*.ps1")) {
            $text = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
            foreach ($match in [regex]::Matches($text, '(?i)\.agents[\\/]+skills[\\/]+(?<skill>[a-z0-9][a-z0-9-]*)')) {
                $skill = [string]$match.Groups["skill"].Value
                if ($skill -notin $allowed) {
                    $relative = $file.FullName.Substring($RepoRoot.Length + 1)
                    $violations += "${relative}:$skill"
                }
            }
        }
        @($violations).Count | Should -Be 0 -Because ($violations -join ", ")
    }

    It "<scenario>" -ForEach @(
        @{
            scenario = "initializes Claude Code and Codex through the native installer"
            command = "init"
            configuredTools = @("claude-code", "codex")
            installedTools = @()
            expectedCalls = @("init||claude-code,codex|delegated")
        }
        @{
            scenario = "adds a configured client without removing the installed client"
            command = "update"
            configuredTools = @("codex", "kilocode")
            installedTools = @("codex")
            expectedCalls = @("add|kilocode||delegated", "update|||delegated")
        }
    ) {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-add-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "проект 1С"
        $rulesRoot = Join-Path $tempRoot "правила 1С"

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot ".agent-1c"), (Join-Path $rulesRoot "adapters") | Out-Null
            $projectConfig = @{ aiRules = @{ tools = $configuredTools } } | ConvertTo-Json -Depth 4
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value $projectConfig
            if ($installedTools.Count -gt 0) {
                $manifest = @{ tools = $installedTools; files = @{} } | ConvertTo-Json
                Set-Content -LiteralPath (Join-Path $projectRoot ".ai-rules.json") -Encoding UTF8 -Value $manifest
            }
            foreach ($tool in $configuredTools) {
                Set-Content -LiteralPath (Join-Path $rulesRoot "adapters\$tool.yaml") -Encoding ASCII -Value "tool: $tool"
            }
            foreach ($skillName in @("grill-me", "grill-with-docs")) {
                foreach ($clientSkillRoot in @(".claude\skills", ".kilo\skills", ".agents\skills")) {
                    $skillRoot = Join-Path $projectRoot "$clientSkillRoot\$skillName"
                    New-Item -ItemType Directory -Force -Path $skillRoot | Out-Null
                    Set-Content -LiteralPath (Join-Path $skillRoot "SKILL.md") -Encoding UTF8 -Value "# $skillName"
                    if ($clientSkillRoot -eq '.agents\skills') {
                        New-Item -ItemType Directory -Force -Path (Join-Path $skillRoot 'agents') | Out-Null
                        Set-Content -LiteralPath (Join-Path $skillRoot 'agents\openai.yaml') -Encoding UTF8 -Value "interface:`n  display_name: `"$skillName`""
                    }
                }
            }
            Set-Content -LiteralPath (Join-Path $rulesRoot "install.ps1") -Encoding UTF8 -Value @'
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,
    [Parameter(Position = 1)]
    [string]$Tool,
    [string[]]$Tools,
    [string]$ProjectRoot,
    [string]$Source,
    [ValidateSet("delegated")]
    [string]$McpMode,
    [switch]$AssumeYes,
    [switch]$Force
)

if ($Tools -and $Tools.Count -eq 1 -and $Tools[0].Contains(',')) {
    $Tools = @($Tools[0] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
$manifestPath = Join-Path $ProjectRoot ".ai-rules.json"
$currentTools = @()
if (Test-Path -LiteralPath $manifestPath) {
    $currentTools = @((Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json).tools)
}
switch ($Command) {
    "init" { $currentTools = @($Tools) }
    "add" { $currentTools = @($currentTools) + $Tool }
    "remove" { $currentTools = @($currentTools | Where-Object { $_ -ne $Tool }) }
}
$manifest = [ordered]@{
    tools = @($currentTools | Where-Object { $_ } | Select-Object -Unique)
    files = [ordered]@{}
}
Set-Content -LiteralPath $manifestPath -Encoding UTF8 -Value (($manifest | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
Add-Content -LiteralPath (Join-Path $ProjectRoot "installer-calls.txt") -Encoding ASCII -Value "$Command|$Tool|$($Tools -join ',')|$McpMode"
'@

            $result = & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                $script:clientInstallerPin=(New-DefaultDependencyLockManifest).dependencies.aiRules1c
                function Sync-AiRules1cCheckout {
                    return [pscustomobject]@{ root = $rulesRoot; repo = $script:clientInstallerPin.repo; ref = $script:clientInstallerPin.ref }
                }
                function Get-GitOutputAt {
                    return $script:clientInstallerPin.commit
                }

                Invoke-AiRules1cInstaller -Command $command
                [pscustomobject]@{
                    calls = @(Get-Content -LiteralPath (Join-Path $projectRoot "installer-calls.txt"))
                    tools = @(Get-AiRules1cManifestToolNames)
                }
            }

            @($result.calls) | Should -Be $expectedCalls
            @($result.tools) | Should -Be $configuredTools
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "generates only ITL Kilo wrappers after Kilo is installed" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-kilo-surface-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"masterBranch":"master","aiRules":{"tools":["kilocode"]}}'
            & git -C $tempRoot init *> $null
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Sync-KiloItlCommandSurface -SourceRoot $RepoRoot
                (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo\commands") -PathType Container) | Should -BeFalse

                Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value '{"tools":["kilocode"],"files":{}}'
                Sync-KiloItlCommandSurface -SourceRoot $RepoRoot
                Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\commands\custom.md") -Encoding UTF8 -Value "custom"
                Sync-KiloItlCommandSurface -SourceRoot $RepoRoot
            }

            (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo\commands\itl.md") -PathType Leaf) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo\commands\itl-status.md") -PathType Leaf) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo\commands\custom.md") -PathType Leaf) | Should -BeTrue
            $masterKiloCommands = @(Get-ChildItem -LiteralPath (Join-Path $tempRoot ".kilo\commands") -File -Filter "itl*.md" | Select-Object -ExpandProperty Name | Sort-Object)
            $masterKiloCommands | Should -Be @(@("itl.md", "itl-clean.md", "itl-delete-branch.md", "itl-litemode.md", "itl-new-config-branch.md", "itl-new-extension-branch.md", "itl-refresh-all.md", "itl-repository-mode.md", "itl-status.md", "itl-switch-client.md", "itl-sync-master.md", "itl-update-workflow.md") | Sort-Object)
            $masterKiloCommands | Should -Not -Contain "itl-check.md"
            $masterKiloCommands | Should -Not -Contain "itl-verify-fix.md"
            $masterKiloCommands | Should -Not -Contain "itl-refresh.md"
            $masterKiloCommands | Should -Not -Contain "itl-result.md"
            $kiloConfig = Get-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $kiloConfig.snapshot | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo\agents\itl-routine.md") -PathType Leaf) | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-plugin\itl-completion-gate.js") -ErrorAction SilentlyContinue) | Should -BeFalse
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'checks exact installed memory bytes and rejects a missing scoped boundary (<Remove>)' -TestCases @(
        @{Remove='';AlterInstalled=$false},
        @{Remove='';AlterInstalled=$true},
        @{Remove='managed ITL project';AlterInstalled=$false},
        @{Remove='project-root file under all four strict criteria';AlterInstalled=$false},
        @{Remove='Do not route';AlterInstalled=$false},
        @{Remove='scoped-cognee-memory-v1';AlterInstalled=$false},
        @{Remove='private pending outside Git/reset';AlterInstalled=$false},
        @{Remove='shared cross-project knowledge';AlterInstalled=$false},
        @{Remove='Outside managed ITL projects';AlterInstalled=$false}
    ) {
        param([string]$Remove,[bool]$AlterInstalled)
        $tokens=$null; $errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/test-ai-rules-compatibility.ps1'),[ref]$tokens,[ref]$errors)
        if($errors.Count){throw 'Compatibility owner did not parse'}
        $definition=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-InstalledMemoryRoute'},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
        $rules=Join-Path $TestDrive rules; $project=Join-Path $TestDrive project
        [void][IO.Directory]::CreateDirectory($rules);[void][IO.Directory]::CreateDirectory($project)
        $memory=@'
In a managed ITL project (`.agent-1c/project.json` exists), keep this
project-root file under all four strict criteria below. Do not route
project facts to Cognee or OpenViking without a separately qualified
project-scoped integration. The optional ITL `scoped-cognee-memory-v1`
route uses private pending outside Git/reset; global templates memory is
shared cross-project knowledge. Outside managed ITL projects, use Cognee-first
'@
        $memory=$memory.Replace("`r`n","`n")
        if($Remove){$memory=$memory.Replace($Remove,'removed')}
        [IO.File]::WriteAllText((Join-Path $rules memory.md),$memory,[Text.UTF8Encoding]::new($false))
        $installed=if($AlterInstalled){$memory+' altered'}else{$memory.Replace("`n","`r`n")}
        [IO.File]::WriteAllText((Join-Path $project memory.md),$installed,[Text.UTF8Encoding]::new($false))
        if($AlterInstalled) {
            {Assert-InstalledMemoryRoute $rules $project codex}|Should -Throw '*differs from the exact fork source*'
        } elseif($Remove) {
            {Assert-InstalledMemoryRoute $rules $project codex}|Should -Throw '*does not preserve the managed ITL project boundary*'
        } else {
            {Assert-InstalledMemoryRoute $rules $project codex}|Should -Not -Throw
        }
    }

    It "keeps the fresh upstream compatibility check outside the offline Pester suite" {
        $scriptPath = Join-Path $RepoRoot "scripts\test-ai-rules-compatibility.ps1"
        $text = Get-Content -LiteralPath $scriptPath -Raw -Encoding UTF8

        (Test-Path -LiteralPath $scriptPath -PathType Leaf) | Should -BeTrue
        $text | Should -Match "codex.*kilocode.*claude-code.*cursor.*opencode.*kimi.*qwen.*command-code.*cline.*pi.*zcode.*mimocode"
        $text | Should -Match 'compatibility requires exact checkout HEAD'
        $text | Should -Match "Assert-OpenSpecBundle"
        $text | Should -Match "git clone"
        $text | Should -Match "protocol must be 1.1"
        $text | Should -Match "Compatibility check changed user-scope Codex prompt"
        $text | Should -Match 'docs/custom\.md.*Kilo shared config preservation failed'
        $text | Should -Match 'McpMode delegated'
        $text | Should -Match 'Repeated ai_rules update was not byte-idempotent'
        $text | Should -Match 'Exact-one-client manifest failed'
        $text | Should -Match 'templates\\dependency-lock\.json'
        $text | Should -Match 'Assert-WorkflowExtensionTools'
    }

    It "validates shared OpenSpec destinations independently of the winning source owner" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-shared-openspec-" + [guid]::NewGuid().ToString("N"))
        $rulesRoot = Join-Path $tempRoot "rules"
        try {
            New-Item -ItemType Directory -Force -Path `
                (Join-Path $tempRoot ".agent-1c"), `
                (Join-Path $rulesRoot "content\openspec-bundle\codex\.agents\skills\openspec-propose"), `
                (Join-Path $rulesRoot "content\openspec-bundle\kilocode\.agents\skills\openspec-propose"), `
                (Join-Path $rulesRoot "content\openspec-bundle\kilocode\.kilo\commands"), `
                (Join-Path $tempRoot ".agents\skills\openspec-propose"), `
                (Join-Path $tempRoot ".kilo\commands") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex","kilocode"]}}'
            foreach ($path in @(
                (Join-Path $rulesRoot "content\openspec-bundle\codex\.agents\skills\openspec-propose\SKILL.md"),
                (Join-Path $rulesRoot "content\openspec-bundle\kilocode\.agents\skills\openspec-propose\SKILL.md"),
                (Join-Path $tempRoot ".agents\skills\openspec-propose\SKILL.md")
            )) { Set-Content -LiteralPath $path -Encoding ASCII -Value "fixture" }
            Set-Content -LiteralPath (Join-Path $rulesRoot "content\openspec-bundle\kilocode\.kilo\commands\opsx-propose.md") -Encoding ASCII -Value "fixture"
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\commands\opsx-propose.md") -Encoding ASCII -Value "fixture"
            $manifest = [pscustomobject]@{ files = [pscustomobject]@{
                ".agents/skills/openspec-propose/SKILL.md" = [pscustomobject]@{ source = "content/openspec-bundle/kilocode/.agents/skills/openspec-propose/SKILL.md" }
                ".kilo/commands/opsx-propose.md" = [pscustomobject]@{ source = "content/openspec-bundle/kilocode/.kilo/commands/opsx-propose.md" }
            } }
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                [pscustomobject]@{
                    codex = Get-AiRules1cOpenSpecBundleValidation -RulesDir $rulesRoot -Tool "codex" -Manifest $manifest
                    kilo = Get-AiRules1cOpenSpecBundleValidation -RulesDir $rulesRoot -Tool "kilocode" -Manifest $manifest
                }
            }
            $result.codex.isValid | Should -BeTrue
            $result.kilo.isValid | Should -BeTrue
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "pins the workflow aiRules tag with the fresh legacy alias" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-pin-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $sourceRoot = Join-Path $tempRoot "source"
        $cacheRoot = Join-Path $tempRoot "cache"
        $savedTemp = $env:TEMP
        $savedSource = $env:ITL_AI_RULES_SOURCE_PATH
        try {
            Remove-Item Env:\ITL_AI_RULES_SOURCE_PATH -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot ".agent-1c"), $sourceRoot, $cacheRoot | Out-Null
            & git -C $sourceRoot init *> $null
            & git -C $sourceRoot config user.email "test@example.invalid"
            & git -C $sourceRoot config user.name "ITL Test"
            Set-Content -LiteralPath (Join-Path $sourceRoot "README.md") -Encoding ASCII -Value "tagged"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "tagged" *> $null
            & git -C $sourceRoot tag "v1.0.0"
            $tagCommit = (& git -C $sourceRoot rev-parse "v1.0.0^{commit}").Trim()
            Write-AiRulesFixturePackage -Root $projectRoot -Repo $sourceRoot -Ref 'v1.0.0' -Commit $tagCommit

            $config = [ordered]@{
                dependencyMode = "fresh"
                aiRules = [ordered]@{ repo = $sourceRoot; ref = "v1.0.0"; tools = @("kilocode") }
            }
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value ($config | ConvertTo-Json -Depth 6)
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value '{"schemaVersion":1,"mode":"fresh","dependencies":{}}'
            $env:TEMP = $cacheRoot

            $first = & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Sync-AiRules1cCheckout
            }
            $first.ref | Should -Be "v1.0.0"
            $first.commit | Should -Be $tagCommit

            Set-Content -LiteralPath (Join-Path $sourceRoot "README.md") -Encoding ASCII -Value "new main"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "new main" *> $null
            $second = & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Sync-AiRules1cCheckout
            }
            $second.commit | Should -Be $tagCommit
            $second.commit | Should -Not -Be (& git -C $sourceRoot rev-parse HEAD).Trim()
        } finally {
            $env:TEMP = $savedTemp
            $env:ITL_AI_RULES_SOURCE_PATH = $savedSource
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "uses an explicit clean local controlled-fork checkout before its pending tag is remote" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-local-source-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $sourceRoot = Join-Path $tempRoot "source"
        $cacheRoot = Join-Path $tempRoot "cache"
        $savedTemp = $env:TEMP
        $savedSource = $env:ITL_AI_RULES_SOURCE_PATH
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot ".agent-1c"), $sourceRoot, $cacheRoot | Out-Null
            & git -C $sourceRoot init *> $null
            & git -C $sourceRoot config user.email "test@example.invalid"
            & git -C $sourceRoot config user.name "ITL Test"
            Set-Content -LiteralPath (Join-Path $sourceRoot "README.md") -Encoding ASCII -Value "pending controlled fork"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "candidate" *> $null
            & git -C $sourceRoot tag -a "itl-main-test-r1" -m "candidate"
            & git -C $sourceRoot remote add origin "https://github.com/xmentosx/itl_ai_rules_1c.git"
            $tagCommit = (& git -C $sourceRoot rev-parse "itl-main-test-r1^{commit}").Trim()
            Write-AiRulesFixturePackage -Root $projectRoot -Repo 'https://github.com/xmentosx/itl_ai_rules_1c.git' -Ref 'itl-main-test-r1' -Commit $tagCommit

            $config = [ordered]@{
                dependencyMode = "fresh"
                aiRules = [ordered]@{ repo = "https://github.com/xmentosx/itl_ai_rules_1c.git"; ref = "itl-main-test-r1"; tools = @("kilocode") }
            }
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value ($config | ConvertTo-Json -Depth 6)
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value '{"schemaVersion":1,"mode":"fresh","dependencies":{}}'
            $env:TEMP = $cacheRoot
            $env:ITL_AI_RULES_SOURCE_PATH = $sourceRoot

            $result = & {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Sync-AiRules1cCheckout
            }

            $result.ref | Should -Be "itl-main-test-r1"
            $result.commit | Should -Be $tagCommit
            (& git -C $result.root remote get-url origin).Trim() | Should -Be "https://github.com/xmentosx/itl_ai_rules_1c.git"
        } finally {
            $env:TEMP = $savedTemp
            $env:ITL_AI_RULES_SOURCE_PATH = $savedSource
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "isolates real project rule checkouts while another project holds its Git index lock and preserves same-root pins" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl правила cache " + [guid]::NewGuid().ToString("N"))
        $projectA = Join-Path $tempRoot "проект один"
        $projectB = Join-Path $tempRoot "проект два"
        $sourceRoot = Join-Path $tempRoot "source правила"
        $cacheRoot = Join-Path $tempRoot "cache правила"
        $savedTemp = $env:TEMP
        $savedSource = $env:ITL_AI_RULES_SOURCE_PATH
        $indexLock = $null
        $indexLockPath = ""
        try {
            Remove-Item Env:\ITL_AI_RULES_SOURCE_PATH -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Force -Path $sourceRoot, $cacheRoot | Out-Null
            & git -C $sourceRoot init *> $null
            & git -C $sourceRoot config user.email "test@example.invalid"
            & git -C $sourceRoot config user.name "ITL Test"
            Set-Content -LiteralPath (Join-Path $sourceRoot "README.md") -Encoding ASCII -Value "first pinned tag"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "first tag" *> $null
            & git -C $sourceRoot tag "v1.0.0"
            $commitA = (& git -C $sourceRoot rev-parse HEAD).Trim()
            Set-Content -LiteralPath (Join-Path $sourceRoot "README.md") -Encoding ASCII -Value "second pinned tag"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "second tag" *> $null
            & git -C $sourceRoot tag "v2.0.0"
            $commitB = (& git -C $sourceRoot rev-parse HEAD).Trim()
            foreach ($pair in @(@($projectA, "v1.0.0"), @($projectB, "v2.0.0"))) {
                New-Item -ItemType Directory -Force -Path (Join-Path $pair[0] ".agent-1c") | Out-Null
                & git -C $pair[0] init *> $null
                & git -C $pair[0] config user.email "test@example.invalid"
                & git -C $pair[0] config user.name "ITL Test"
                $config = [ordered]@{ dependencyMode="fresh"; aiRules=[ordered]@{ repo=$sourceRoot; ref=$pair[1]; tools=@("kilocode") } }
                Set-Content -LiteralPath (Join-Path $pair[0] ".agent-1c/project.json") -Encoding UTF8 -Value ($config | ConvertTo-Json -Depth 6)
                Set-Content -LiteralPath (Join-Path $pair[0] ".agent-1c/dependency-lock.json") -Encoding UTF8 -Value '{"schemaVersion":1,"mode":"fresh","dependencies":{}}'
                Write-AiRulesFixturePackage -Root $pair[0] -Repo $sourceRoot -Ref $pair[1] -Commit $(if($pair[1] -eq 'v1.0.0'){$commitA}else{$commitB})
                & git -C $pair[0] add .
                & git -C $pair[0] commit -m "owned project baseline" *> $null
            }
            $env:TEMP = $cacheRoot
            $first = & { . $HelperPath -ProjectRoot $projectA -Action help *> $null; Sync-AiRules1cCheckout }
            $first.commit | Should -Be $commitA
            $configHashA = (Get-FileHash -LiteralPath (Join-Path $first.root ".git/config") -Algorithm SHA256).Hash
            $reuseMarker = Join-Path $first.root ".git/owned-reuse-marker"
            [IO.File]::WriteAllText($reuseMarker, "exact existing checkout owner", [Text.UTF8Encoding]::new($false))
            $sharedRoot = Join-Path $cacheRoot "ai_rules_1c"
            New-Item -ItemType Directory -Force -Path $sharedRoot | Out-Null
            $sharedSentinel = Join-Path $sharedRoot "old-shared-owner"
            [IO.File]::WriteAllText($sharedSentinel, "old shared cache stays untouched", [Text.UTF8Encoding]::new($false))
            $sharedSentinelHash = (Get-FileHash -LiteralPath $sharedSentinel -Algorithm SHA256).Hash
            $indexLockPath = Join-Path $first.root ".git/index.lock"
            $indexLock = [IO.File]::Open($indexLockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $lockBytes = [Text.Encoding]::UTF8.GetBytes("active first-project Git owner")
            $indexLock.Write($lockBytes, 0, $lockBytes.Length)
            $indexLock.Flush()
            $second = & { . $HelperPath -ProjectRoot $projectB -Action help *> $null; Sync-AiRules1cCheckout }
            $second.root | Should -Not -Be $first.root
            $second.commit | Should -Be $commitB
            (& git -C $first.root rev-parse HEAD).Trim() | Should -Be $commitA
            (Get-FileHash -LiteralPath (Join-Path $first.root ".git/config") -Algorithm SHA256).Hash | Should -Be $configHashA
            $indexLock.Length | Should -Be $lockBytes.Length
            (Get-FileHash -LiteralPath $sharedSentinel -Algorithm SHA256).Hash | Should -Be $sharedSentinelHash
            (& git -C $first.root config --local --get core.longpaths).Trim() | Should -Be "true"
            (& git -C $second.root config --local --get core.longpaths).Trim() | Should -Be "true"
            $indexLock.Dispose(); $indexLock = $null
            Remove-Item -LiteralPath $indexLockPath -Force
            $sameRoot = & { . $HelperPath -ProjectRoot ($projectA.ToUpperInvariant() + "\") -Action help *> $null; Sync-AiRules1cCheckout }
            $sameRoot.root | Should -Be $first.root
            $sameRoot.commit | Should -Be $commitA
            [IO.File]::ReadAllText($reuseMarker) | Should -Be "exact existing checkout owner"
            $badLock = [ordered]@{ schemaVersion=1; mode="fresh"; dependencies=[ordered]@{ aiRules1c=[ordered]@{ repo=$sourceRoot; ref="v1.0.0"; commit=$commitB } } }
            Set-Content -LiteralPath (Join-Path $projectA ".agent-1c/dependency-lock.json") -Encoding UTF8 -Value ($badLock | ConvertTo-Json -Depth 6)
            # Keep the original tag/commit mismatch at the authoritative pin.
            Write-AiRulesFixturePackage -Root $projectA -Repo $sourceRoot -Ref 'v1.0.0' -Commit $commitB
            { & { . $HelperPath -ProjectRoot $projectA -Action help *> $null; Sync-AiRules1cCheckout } } | Should -Throw "*tag/commit mismatch*"
            (& git -C $first.root rev-parse HEAD).Trim() | Should -Be $commitA
        } finally {
            if ($null -ne $indexLock) { $indexLock.Dispose() }
            $env:TEMP = $savedTemp
            $env:ITL_AI_RULES_SOURCE_PATH = $savedSource
            $resolvedFixture = [IO.Path]::GetFullPath($tempRoot)
            $fixtureParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
            if (-not $resolvedFixture.StartsWith($fixtureParent, [StringComparison]::OrdinalIgnoreCase)) { throw "Fixture cleanup escaped its owned temporary root" }
            Remove-Item -LiteralPath $resolvedFixture -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "uses the workflow tag without a legacy config ref and rejects an incomplete selected pin before main" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ai-rules-fork-main-" + [guid]::NewGuid().ToString("N"))
        $savedSource = $env:ITL_AI_RULES_SOURCE_PATH
        try {
            Remove-Item Env:\ITL_AI_RULES_SOURCE_PATH -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"dependencyMode":"fresh","aiRules":{"repo":"https://github.com/xmentosx/itl_ai_rules_1c.git","tools":["kilocode"]}}'
            $script:pinError = ""
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $pin=Get-WorkflowDependencyEntry -Name aiRules1c
                $pin.ref|Should -Match '^itl-'
                $pin.ref|Should -Not -Be main
                $pin.commit|Should -Be (New-DefaultDependencyLockManifest).dependencies.aiRules1c.commit
                Write-AiRulesFixturePackage -Root $tempRoot -Repo 'https://github.com/xmentosx/itl_ai_rules_1c.git' -Ref '' -Commit $pin.commit
                try { Sync-AiRules1cCheckout | Out-Null } catch { $script:pinError = $_.Exception.Message }
            }
            $script:pinError | Should -Match 'DEPENDENCY_RULES_PIN_REQUIRED'
        } finally {
            $env:ITL_AI_RULES_SOURCE_PATH = $savedSource
            Remove-Variable -Name pinError -Scope Script -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'AI rules cache integrity with disposable Unicode fixtures' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = $context.HelperPath
        function New-CacheIntegrityFixture {
            $root = Join-Path $TestDrive ('кэш правила ' + [guid]::NewGuid().ToString('N'))
            $source = Join-Path $root 'источник правил'
            $project = Join-Path $root 'проект один'
            $cache = Join-Path $root 'временный кэш'
            [void][IO.Directory]::CreateDirectory((Join-Path $source 'content/skills/grill-me/agents'))
            [void][IO.Directory]::CreateDirectory((Join-Path $project 'templates'))
            [void][IO.Directory]::CreateDirectory((Join-Path $project '.agent-1c'))
            [void][IO.Directory]::CreateDirectory($cache)
            [IO.File]::WriteAllText((Join-Path $source 'content/skills/grill-me/agents/openai.yaml'), 'exact unchanged metadata')
            [IO.File]::WriteAllText((Join-Path $source '.gitignore'), 'ignored.txt')
            [IO.File]::WriteAllText((Join-Path $source 'version.txt'), 'r49')
            [IO.File]::WriteAllText((Join-Path $source 'install.ps1'), @'
param([string]$Source,[string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
$text = [IO.File]::ReadAllText((Join-Path $Source 'content/skills/grill-me/agents/openai.yaml'))
[IO.File]::WriteAllText((Join-Path $ProjectRoot 'installed.yaml'), $text)
'@)
            & git -C $source init --quiet
            & git -C $source add --all
            & git -C $source -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m r49
            $old = (& git -C $source rev-parse HEAD).Trim()
            & git -C $source tag v49
            [IO.File]::WriteAllText((Join-Path $source 'version.txt'), 'r50')
            & git -C $source add --all
            & git -C $source -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m r50
            $next = (& git -C $source rev-parse HEAD).Trim()
            & git -C $source tag v50
            $lock = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/dependency-lock.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $lock.dependencies.aiRules1c = [pscustomobject]@{ repo=$source; ref='v49'; commit=$old }
            $lockPath = Join-Path $project 'templates/dependency-lock.json'
            $lock | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $lockPath -Encoding UTF8
            '{"aiRules":{"tools":["codex"]}}' | Set-Content -LiteralPath (Join-Path $project '.agent-1c/project.json') -Encoding UTF8
            [IO.File]::WriteAllText((Join-Path $project 'user.txt'), 'project stays intact')
            return [pscustomobject]@{root=$root;source=$source;project=$project;cache=$cache;old=$old;next=$next;lock=$lock;lockPath=$lockPath}
        }
    }
    BeforeEach {
        $savedTemp = $env:TEMP
        $savedSource = $env:ITL_AI_RULES_SOURCE_PATH
        Remove-Item Env:ITL_AI_RULES_SOURCE_PATH -ErrorAction SilentlyContinue
        $savedArtifactCache = [Environment]::GetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', 'Process')
        $fixture = New-CacheIntegrityFixture
        $env:TEMP = $fixture.cache
        [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', $fixture.cache, 'Process')
    }
    AfterEach {
        [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', $savedArtifactCache, 'Process')
        $env:TEMP = $savedTemp
        $env:ITL_AI_RULES_SOURCE_PATH = $savedSource
    }

    It 'installs complete pinned files after <damage> (advance=<advance>) and preserves diagnostics' -ForEach @(
        @{damage='deleted';advance=$false}, @{damage='deleted';advance=$true},
        @{damage='modified';advance=$false}, @{damage='staged';advance=$false},
        @{damage='untracked';advance=$false}, @{damage='ignored';advance=$false},
        @{damage='corrupt-index';advance=$false}, @{damage='corrupt-git';advance=$false},
        @{damage='wrong-origin';advance=$false}, @{damage='skip-worktree';advance=$false},
        @{damage='assume-unchanged';advance=$false}
    ) {
        & {
            . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
            $first = Sync-AiRules1cCheckout
            $relative = 'content/skills/grill-me/agents/openai.yaml'
            $yaml = Join-Path $first.root $relative
            switch ($damage) {
                deleted { Remove-Item -LiteralPath $yaml }
                modified { [IO.File]::WriteAllText($yaml, 'local changed bytes') }
                staged { [IO.File]::WriteAllText($yaml, 'staged bytes'); Invoke-GitAt -Root $first.root -Arguments @('add', '--all') }
                untracked { [IO.File]::WriteAllText((Join-Path $first.root 'посторонний файл.txt'), 'untracked bytes') }
                ignored { [IO.File]::WriteAllText((Join-Path $first.root 'ignored.txt'), 'ignored bytes') }
                corrupt-index { [IO.File]::WriteAllText((Join-Path $first.root '.git/index'), 'broken index') }
                corrupt-git { [IO.File]::WriteAllText((Join-Path $first.root '.git/HEAD'), 'broken HEAD') }
                wrong-origin { Invoke-GitAt -Root $first.root -Arguments @('remote','set-url','origin',(Join-Path $fixture.root 'foreign repository')) }
                skip-worktree { Invoke-GitAt -Root $first.root -Arguments @('update-index','--skip-worktree',$relative); Remove-Item -LiteralPath $yaml }
                assume-unchanged { Invoke-GitAt -Root $first.root -Arguments @('update-index','--assume-unchanged',$relative); Remove-Item -LiteralPath $yaml }
            }
            $receiptName = if ($damage -eq 'corrupt-git') { 'HEAD' } else { 'fixture-evidence' }
            if ($receiptName -ne 'HEAD') { [IO.File]::WriteAllText((Join-Path $first.root ('.git/' + $receiptName)), 'preserve diagnostic bytes') }
            if ($advance) {
                $fixture.lock.dependencies.aiRules1c.ref = 'v50'
                $fixture.lock.dependencies.aiRules1c.commit = $fixture.next
                $fixture.lock | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $fixture.lockPath -Encoding UTF8
                Read-ProjectConfig
            }
            $captured = @(Sync-AiRules1cCheckout 3>&1)
            $warningMessages = @($captured | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
            $second = @($captured | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]
            [IO.File]::ReadAllText((Join-Path $second.root $relative)) | Should -BeExactly 'exact unchanged metadata'
            $second.commit | Should -Be $(if ($advance) { $fixture.next } else { $fixture.old })
            @(Get-GitPathListAt -Root $second.root -Arguments @('status','--porcelain=v1','-z','--untracked-files=all')).Count | Should -Be 0
            if ($advance) {
                # Checkouts are keyed by exact commit: the new pin never reads
                # or relocates the damaged copy of the previous commit.
                $second.root | Should -Not -Be $first.root
                ($warningMessages -join ' ') | Should -Not -Match 'AI_RULES_CACHE_RECOVERED'
                $preserved = $first.root
            } else {
                ($warningMessages -join ' ') | Should -Match 'AI_RULES_CACHE_RECOVERED.*expectedCommit=.*diagnostic='
                $preserved = [regex]::Match(($warningMessages -join ' '), "diagnostic='([^']+)'").Groups[1].Value
                if ($damage -in @('wrong-origin','corrupt-git')) { $preserved | Should -Be $first.root } else { $preserved | Should -Match '[\\/]invalid-[0-9a-f]{12}$' }
            }
            [IO.File]::ReadAllText((Join-Path $preserved ('.git/' + $receiptName))) | Should -BeExactly $(if ($receiptName -eq 'HEAD') {'broken HEAD'} else {'preserve diagnostic bytes'})
            switch ($damage) {
                { $_ -in @('deleted','skip-worktree','assume-unchanged') } { Test-Path -LiteralPath (Join-Path $preserved $relative) | Should -BeFalse }
                modified { [IO.File]::ReadAllText((Join-Path $preserved $relative)) | Should -BeExactly 'local changed bytes' }
                staged { [IO.File]::ReadAllText((Join-Path $preserved $relative)) | Should -BeExactly 'staged bytes' }
                untracked { [IO.File]::ReadAllText((Join-Path $preserved 'посторонний файл.txt')) | Should -BeExactly 'untracked bytes' }
                ignored { [IO.File]::ReadAllText((Join-Path $preserved 'ignored.txt')) | Should -BeExactly 'ignored bytes' }
                corrupt-index { [IO.File]::ReadAllText((Join-Path $preserved '.git/index')) | Should -BeExactly 'broken index' }
                wrong-origin { (Get-GitOutputAt -Root $preserved -Arguments @('remote','get-url','origin')).Trim() | Should -BeExactly (Join-Path $fixture.root 'foreign repository') }
            }
            $install = Invoke-ItlNativeProcessCapture -FilePath 'powershell.exe' -Arguments @('-NoProfile','-File',(Join-Path $second.root 'install.ps1'),'-Source',$second.root,'-ProjectRoot',$fixture.project)
            $install.exitCode | Should -Be 0
            [IO.File]::ReadAllText((Join-Path $fixture.project 'installed.yaml')) | Should -BeExactly 'exact unchanged metadata'
            [IO.File]::ReadAllText((Join-Path $fixture.project 'user.txt')) | Should -BeExactly 'project stays intact'
            $third = Sync-AiRules1cCheckout
            [IO.File]::ReadAllText((Join-Path $third.root $relative)) | Should -BeExactly 'exact unchanged metadata'
        }
    }

    It 'preserves the damaged cache and project after interrupted preparation and succeeds on retry' {
        & {
            . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
            $first = Sync-AiRules1cCheckout
            Remove-Item -LiteralPath (Join-Path $first.root 'content/skills/grill-me/agents/openai.yaml')
            $originalGit = (Get-Command Invoke-GitAt).ScriptBlock
            function Invoke-GitAt {
                param([string]$Root,[string[]]$Arguments)
                if ($Arguments -contains 'clone') {
                    [void][IO.Directory]::CreateDirectory($Arguments[-1])
                    [IO.File]::WriteAllText((Join-Path $Arguments[-1] 'interrupted.txt'), 'partial preparation')
                    throw 'fixture interrupted clone'
                }
                & $originalGit -Root $Root -Arguments $Arguments
            }
            { Sync-AiRules1cCheckout } | Should -Throw '*fixture interrupted clone*repeat the original operation*'
            Test-Path -LiteralPath (Join-Path $fixture.project 'installed.yaml') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $first.root '.git') | Should -BeTrue
            Set-Item Function:Invoke-GitAt -Value $originalGit
            $retried = Sync-AiRules1cCheckout
            Test-Path -LiteralPath (Join-Path $retried.root 'content/skills/grill-me/agents/openai.yaml') | Should -BeTrue
            @(Get-ChildItem -LiteralPath $fixture.cache -Recurse -Filter interrupted.txt).Count | Should -Be 1
        }
    }

    It 'does not replace a busy damaged cache and succeeds after its Git owner releases it' {
        & {
            . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
            $first = Sync-AiRules1cCheckout
            Remove-Item -LiteralPath (Join-Path $first.root 'content/skills/grill-me/agents/openai.yaml')
            $lockPath = Join-Path $first.root '.git/index.lock'
            $handle = [IO.File]::Open($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                { Sync-AiRules1cCheckout } | Should -Throw '*AI_RULES_CACHE_BUSY*repeat the original operation*'
                Test-Path -LiteralPath $lockPath | Should -BeTrue
                @(Get-ChildItem -LiteralPath $fixture.cache -Directory -Recurse -Filter 'invalid-*').Count | Should -Be 0
            } finally { $handle.Dispose(); Remove-Item -LiteralPath $lockPath }
            $retried = Sync-AiRules1cCheckout
            Test-Path -LiteralPath (Join-Path $retried.root 'content/skills/grill-me/agents/openai.yaml') | Should -BeTrue
        }
    }

    It 'names a private preparation damaged while the exact path stays unavailable' {
        & {
            . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
            $ItlGitSourceCacheReleaseWaitSeconds = 0
            $originalEntryKind = (Get-Command Get-ItlGitSourceCacheEntryKind).ScriptBlock
            # The exact path stays delete-pending, so the private preparation
            # is returned; here it loses its .git before that.
            function Get-ItlGitSourceCacheEntryKind {
                param([string]$Path)
                foreach ($prepared in @(Get-ChildItem -LiteralPath (Split-Path -Parent $Path) -Directory -Filter 'prepare-*')) {
                    Remove-Item -LiteralPath (Join-Path $prepared.FullName '.git') -Recurse -Force -ErrorAction SilentlyContinue
                }
                return 'pending'
            }
            { Sync-AiRules1cCheckout } | Should -Throw "*AI_RULES_SOURCE_NOT_READY*prepare-*targetEntry='pending'*repeat the original operation*"
            Test-Path -LiteralPath (Join-Path $fixture.project 'installed.yaml') | Should -BeFalse
            Set-Item Function:Get-ItlGitSourceCacheEntryKind -Value $originalEntryKind
            Remove-Variable -Name ItlGitSourceCacheReleaseWaitSeconds
            $retried = Sync-AiRules1cCheckout
            $retried.commit | Should -Be $fixture.old
        }
    }

    It 'rejects a dirty user source without changing it and accepts its clean pinned version' {
        & {
            . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
            Invoke-GitAt -Root $fixture.source -Arguments @('remote','add','origin',$fixture.source)
            $env:ITL_AI_RULES_SOURCE_PATH = $fixture.source
            $path = Join-Path $fixture.source 'content/skills/grill-me/agents/openai.yaml'
            [IO.File]::WriteAllText($path, 'user bytes')
            $configHash = (Get-FileHash -LiteralPath (Join-Path $fixture.source '.git/config')).Hash
            { Sync-AiRules1cCheckout } | Should -Throw '*must be a clean controlled-fork checkout*'
            [IO.File]::ReadAllText($path) | Should -BeExactly 'user bytes'
            (Get-FileHash -LiteralPath (Join-Path $fixture.source '.git/config')).Hash | Should -Be $configHash
            Test-Path -LiteralPath (Join-Path $fixture.project 'installed.yaml') | Should -BeFalse
            Invoke-GitAt -Root $fixture.source -Arguments @('restore','--worktree','--','content/skills/grill-me/agents/openai.yaml')
            $result = Sync-AiRules1cCheckout
            $result.commit | Should -Be $fixture.old
            (Get-FileHash -LiteralPath (Join-Path $fixture.source '.git/config')).Hash | Should -Be $configHash
        }
    }

    It 'shares one durable exact-commit checkout and restores TEMP-sweeper deletions from the local mirror without the source' {
        # Windows Storage Sense removed tracked files that were not accessed
        # for seven days from project-keyed TEMP checkouts, forcing full clones.
        $sweptTemp = Join-Path $fixture.root 'очищаемый temp'
        [void][IO.Directory]::CreateDirectory($sweptTemp)
        $env:TEMP = $sweptTemp
        $projectTwo = Join-Path $fixture.root 'проект два'
        [void][IO.Directory]::CreateDirectory((Join-Path $projectTwo '.agent-1c'))
        Copy-Item -LiteralPath (Join-Path $fixture.project 'templates') -Destination $projectTwo -Recurse
        Copy-Item -LiteralPath (Join-Path $fixture.project '.agent-1c/project.json') -Destination (Join-Path $projectTwo '.agent-1c/project.json')
        $first = & { . $HelperPath -ProjectRoot $fixture.project -Action help *> $null; Sync-AiRules1cCheckout }
        $second = & { . $HelperPath -ProjectRoot $projectTwo -Action help *> $null; Sync-AiRules1cCheckout }
        $second.root | Should -Be $first.root
        $first.root.StartsWith((Join-Path $fixture.cache 'ai_rules_1c') + '\', [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        @(Get-ChildItem -LiteralPath $sweptTemp -Force).Count | Should -Be 0

        Remove-Item -LiteralPath (Join-Path $first.root 'version.txt'), (Join-Path $first.root '.gitignore')
        $offlineSource = $fixture.source + ' offline'
        Rename-Item -LiteralPath $fixture.source -NewName (Split-Path -Leaf $offlineSource)
        try {
            & {
                . $HelperPath -ProjectRoot $projectTwo -Action help *> $null
                $captured = @(Sync-AiRules1cCheckout 3>&1)
                $warnings = @($captured | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) -join ' '
                $restored = @($captured | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]
                $warnings | Should -Match 'AI_RULES_CACHE_RECOVERED'
                $restored.root | Should -Be $first.root
                $restored.commit | Should -Be $fixture.old
                [IO.File]::ReadAllText((Join-Path $restored.root 'version.txt')) | Should -BeExactly 'r49'
                @(Get-GitPathListAt -Root $restored.root -Arguments @('status','--porcelain=v1','-z','--untracked-files=all','--ignored=matching')).Count | Should -Be 0
            }
        } finally {
            Rename-Item -LiteralPath $offlineSource -NewName (Split-Path -Leaf $fixture.source)
        }
    }

    It 'removes only idle generated legacy TEMP checkouts and expired durable cache entries' {
        $legacyTemp = Join-Path $fixture.root 'старый temp'
        [void][IO.Directory]::CreateDirectory($legacyTemp)
        $env:TEMP = $legacyTemp
        $idle = (Get-Date).AddDays(-3)
        function New-AgedDirectory {
            param([string]$Path, [datetime]$Time, [switch]$Git, [string]$Marker = '')
            [void][IO.Directory]::CreateDirectory($Path)
            [IO.File]::WriteAllText((Join-Path $Path 'content.txt'), 'bytes')
            if ($Git) {
                [void][IO.Directory]::CreateDirectory((Join-Path $Path '.git'))
                foreach ($name in @('HEAD', 'index')) { [IO.File]::WriteAllText((Join-Path $Path ".git/$name"), 'x') }
                if ($Marker) { [IO.File]::WriteAllText((Join-Path $Path ".git/$Marker"), '') }
            }
            foreach ($item in @(Get-ChildItem -LiteralPath $Path -Recurse -Force) + @(Get-Item -LiteralPath $Path -Force)) { $item.LastWriteTime = $Time }
        }
        $hex64 = 'a' * 64
        New-AgedDirectory -Path (Join-Path $legacyTemp "ai_rules_1c-$hex64") -Time $idle -Git
        New-AgedDirectory -Path (Join-Path $legacyTemp ('ai_rules_1c-invalid-' + ('b' * 32))) -Time $idle -Git
        New-AgedDirectory -Path (Join-Path $legacyTemp ('ai_rules_1c-prepare-' + ('c' * 32))) -Time $idle
        New-AgedDirectory -Path (Join-Path $legacyTemp ('ai_rules_1c-' + ('d' * 64))) -Time (Get-Date) -Git
        New-AgedDirectory -Path (Join-Path $legacyTemp 'ai_rules_1c') -Time $idle -Git
        New-AgedDirectory -Path (Join-Path $legacyTemp 'ai_rules_1c-заметки пользователя') -Time $idle -Git

        $first = & { . $HelperPath -ProjectRoot $fixture.project -Action help *> $null; Sync-AiRules1cCheckout }
        $repoCache = Split-Path -Parent $first.root
        New-AgedDirectory -Path (Join-Path $repoCache '0123456789ab') -Time (Get-Date).AddDays(-40) -Git -Marker 'itl-last-used'
        New-AgedDirectory -Path (Join-Path $repoCache 'prepare-0123456789ab') -Time $idle
        New-AgedDirectory -Path (Join-Path $repoCache 'prepare-ba9876543210') -Time (Get-Date)
        foreach ($day in 3, 4, 5) { New-AgedDirectory -Path (Join-Path $repoCache ("invalid-00000000000$day")) -Time (Get-Date).AddDays(-$day) -Git }
        New-AgedDirectory -Path (Join-Path $repoCache 'notes пользователя') -Time (Get-Date).AddDays(-40)

        $again = & { . $HelperPath -ProjectRoot $fixture.project -Action help *> $null; Sync-AiRules1cCheckout }
        $again.root | Should -Be $first.root
        @(Get-ChildItem -LiteralPath $legacyTemp -Directory -Force | ForEach-Object Name | Sort-Object) |
            Should -Be @(@('ai_rules_1c', ('ai_rules_1c-' + ('d' * 64)), 'ai_rules_1c-заметки пользователя') | Sort-Object)
        @(Get-ChildItem -LiteralPath $repoCache -Directory -Force | ForEach-Object Name | Sort-Object) |
            Should -Be @(@((Split-Path -Leaf $first.root), 'invalid-000000000003', 'invalid-000000000004', 'mirror.git', 'notes пользователя', 'prepare-ba9876543210') | Sort-Object)
    }
}
