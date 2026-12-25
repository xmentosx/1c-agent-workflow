Describe "1C workflow bootstrap and update checks" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $QuoteBootstrapNativeArgument = & {
            . (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
            (Get-Command ConvertTo-GitProcessArgument -CommandType Function).ScriptBlock
        }
        $HelperPath = $context.HelperPath
        $HelperModulePaths = $context.HelperModulePaths
        $LauncherPath = $context.LauncherPath
        $InstallerPath = $context.InstallerPath
        $McpHostPath = $context.McpHostPath
        $McpHostDumpPath = $context.McpHostDumpPath
        $HelperText = $context.HelperText
        $SourcePlanningPaths = @(
            '.agents/skills/grill-me', '.agents/skills/grill-with-docs',
            '.agents/skills/grilling', '.agents/skills/domain-modeling',
            '.agents/skills/openspec-explore', '.agents/skills/openspec-propose',
            '.agents/skills/openspec-apply-change', '.agents/skills/openspec-update-change',
            '.agents/skills/openspec-sync-specs', '.agents/skills/openspec-archive-change',
            'openspec', 'docs/source-planning.md', 'docs/source-planning-notices.md',
            'scripts/source-openspec.ps1'
        )
        $LauncherText = $context.LauncherText
        $McpHostText = $context.McpHostText
        $ResumeFakeHelperText = @'
param(
    [string]$ProjectRoot,
    [string]$RunStatusPath,
    [string]$RunLogPath,
    [string]$Action,
    [string]$InitMode,
    [string]$ResumeRunStatusPath,
    [string]$RecoveryReason,
    [int]$LauncherPid
)
$utf8 = New-Object System.Text.UTF8Encoding $false
$now = Get-Date
$capture = [ordered]@{
    initMode = $InitMode
    resumeRunStatusPath = $ResumeRunStatusPath
    recoveryReason = $RecoveryReason
    launcherPid = $LauncherPid
}
[System.IO.File]::WriteAllText((Join-Path $ProjectRoot "resume-capture.json"), (($capture | ConvertTo-Json) + [Environment]::NewLine), $utf8)
$status = [ordered]@{
    schemaVersion = 1
    status = "succeeded"
    action = $Action
    projectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
    pid = $PID
    launcherPid = $LauncherPid
    startedAt = $now.AddSeconds(-1).ToString("o")
    updatedAt = $now.ToString("o")
    finishedAt = $now.ToString("o")
    exitCode = 0
    lastLogPath = ""
    runLogPath = $RunLogPath
    errorMessage = ""
    stage = "init.complete"
    stageDetail = "Initialization completed"
    lastProcessId = 0
    lastProcessTimedOut = $false
    gitIndexLockPreExisted = $false
    resumedFrom = $ResumeRunStatusPath
    recoveryReason = $RecoveryReason
    userReport = "## Инициализация проекта`n- Клиент агента: kilocode`n- Kilo Browser Automation: отключена`n`n## Инструкции и рекомендации`n- Выполните /reload сейчас."
}
[System.IO.File]::WriteAllText($RunStatusPath, (($status | ConvertTo-Json -Depth 6) + [Environment]::NewLine), $utf8)
exit 0
'@
    }
    It "keeps initialization on the monitored helper wizard path" {
        $text = (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")) + [Environment]::NewLine + (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\SKILL.md"))
        $text | Should -Match "install-agent-1c-workflow\.ps1"
        $text | Should -Match "one-step bootstrap"
        $text | Should -Match ([regex]::Escape(".\.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1"))
        $text | Should -Match "-Action\s+init-project"
        $text | Should -Match "-InitMode\s+wizard"
        $text | Should -Match ([regex]::Escape(".agent-1c/runs/<run>/status.json"))
        $text | Should -Match "do not collect the (initialization )?questionnaire in chat"
        $HelperText | Should -Match 'ValidateSet\("configured", "wizard", "json", "resume", "standalone"\)'
        $HelperText | Should -Match "ResumeRunStatusPath"
        $LauncherText | Should -Match 'Get-AgentAction\) -ne "init-project"'
        $text | Should -Match 'final response must be exactly that report'
        $text | Should -Match 'convert it to a table'
        $text | Should -Match 'rename or merge fields'
    }

    It "includes optional documentation skills in the managed workflow update set" {
        $sourceRoot = Join-Path $TestDrive "workflow-source"
        New-Item -ItemType Directory -Force (Join-Path $sourceRoot ".agents\skills\itl-document-change"), (Join-Path $sourceRoot ".agents\skills\itl-publish-change-to-mantis") | Out-Null
        $paths = & {
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            Get-WorkflowPackageCopyDirectoryPaths -SourceRoot $sourceRoot
        }
        @($paths) | Should -Contain ".agents\skills\itl-document-change"
        @($paths) | Should -Contain ".agents\skills\itl-publish-change-to-mantis"
    }

    It "uses one managed path manifest for bootstrap and workflow update" {
        $result = & {
            . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.package-content.ps1')
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            $manifest = Get-WorkflowPackageManagedPathManifest
            [pscustomobject]@{
                manifestDirectories = @($manifest.directories)
                updateDirectories = @(Get-WorkflowPackageCopyDirectoryPaths)
                manifestFiles = @($manifest.files)
                updateFiles = @(Get-WorkflowPackageCopyFilePaths)
                installerUsesManifest = ((Get-Content -LiteralPath $InstallerPath -Raw -Encoding UTF8) -match 'Get-WorkflowPackageManagedPathManifest')
            }
        }
        $result.updateDirectories | Should -Be $result.manifestDirectories
        $result.updateFiles | Should -Be $result.manifestFiles
        $result.installerUsesManifest | Should -BeTrue
        $result.manifestDirectories | Should -Contain '.agents\skills\itl-document-change'
        $result.manifestDirectories | Should -Contain '.agents\skills\itl-publish-change-to-mantis'
    }

    It "enforces the initial project root budget and recommends W only inside the user profile" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $profile = "C:\Users\e.ermakov"
            $insideMessage = ""
            $outsideMessage = ""
            try {
                Assert-Agent1cInitialProjectRootPathBudget -ProjectRoot "C:\Users\e.ermakov\Documents\Very Long Project Folder" -UserProfilePath $profile | Out-Null
            } catch {
                $insideMessage = $_.Exception.Message
            }
            try {
                Assert-Agent1cInitialProjectRootPathBudget -ProjectRoot "D:\Department\Projects\Very Long Project Folder" -UserProfilePath $profile | Out-Null
            } catch {
                $outsideMessage = $_.Exception.Message
            }
            [pscustomobject]@{
                accepted = (Get-Agent1cProjectRootPathBudget -ProjectRoot "C:\Users\e.ermakov\W\PM5 КОРП-W1" -UserProfilePath $profile).valid
                insideMessage = $insideMessage
                outsideMessage = $outsideMessage
            }
        }

        $result.accepted | Should -BeTrue
        $result.insideMessage | Should -Match "MAX_PATH=260"
        $result.insideMessage | Should -Match ([regex]::Escape("C:\Users\e.ermakov\W"))
        $result.insideMessage | Should -Match "14"
        $result.outsideMessage | Should -Match "MAX_PATH=260"
        $result.outsideMessage | Should -Not -Match ([regex]::Escape("C:\Users\e.ermakov\W"))
        (Get-Content -LiteralPath $InstallerPath -Raw -Encoding UTF8) | Should -Match "Assert-BootstrapProjectRootPathBudget"
    }

    It "documents the one-step bootstrap as the normal install path" {
        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $installText | Should -Match ([regex]::Escape("install-agent-1c-workflow.ps1 -ProjectRoot <project>"))
        $installText | Should -Match "Do not expand the normal bootstrap into manual copy commands"
        $installText | Should -Match "## Manual Recovery Copy Steps"
        $installText | Should -Match "newly created unique empty temporary directory"
        $installText | Should -Match "Never probe for an existing temporary clone"
        $installText | Should -Match ([regex]::Escape("git ls-remote origin refs/heads/<workflow-ref>"))
        $installText | Should -Match ([regex]::Escape("git clone --branch <workflow-ref> --single-branch"))
        $installText | Should -Match "derive.*workflow-ref.*exact bootstrap URL"

        $installerText = Get-Content -Encoding UTF8 -Raw $InstallerPath
        $installerText | Should -Match ([regex]::Escape('$workflowProvenance.ref'))
        ([regex]::Matches($installerText, '\$ExpectedRef\s*=\s*"master"')).Count | Should -Be 1

        $normalInstallText = $installText.Substring(0, $installText.IndexOf("## Manual Recovery Copy Steps"))
        $normalInstallText | Should -Not -Match "Copy the common skills into the target project"
        $normalInstallText | Should -Not -Match ([regex]::Escape('Create `.agent-1c/project.json`'))

        foreach ($relativePath in @(
            ".agents\skills\1c-workflow\SKILL.md",
            ".agents\skills\1c-workflow\references\workflow.md",
            ".agents\skills\1c-workflow\references\init-setup.md"
        )) {
            $text = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot $relativePath)
            $text | Should -Match "install-agent-1c-workflow\.ps1"
            $text | Should -Match "manual copy"
        }
    }

    It "keeps Apache install out of helper API and auto-installs Vanessa during init" {
        $HelperText | Should -Not -Match "InstallApacheIfMissing"
        $HelperText | Should -Not -Match "install-apache"
        $HelperText | Should -Match ([regex]::Escape('$InstallVanessaIfMissing'))
        $HelperText | Should -Match "Prepare-ConfiguredInitProjectSettings"
        $HelperText | Should -Match "New-ConfiguredInitAnswers"
        $HelperText | Should -Match "InstallVanessaIfMissing"
        $HelperText | Should -Match "installing it automatically"
        $HelperText | Should -Not -Match "rerun init-project with -InitMode configured -InstallVanessaIfMissing"
        $HelperText | Should -Match "configure-web-publication"
        $HelperText | Should -Match "publish-dev-branch"

        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $installText | Should -Match "Diagnostic Tool Checks"
        $installText | Should -Match ([regex]::Escape('should not be expanded into `check-tools`, separate install actions, and a second init run'))
        $installText | Should -Match "Vanessa Automation"
        $installText | Should -Not -Match "init-project -InitMode configured -InstallVanessaIfMissing"
        $installText | Should -Not -Match "InstallApacheIfMissing"
        $installText | Should -Not -Match "install-apache"
        $installText | Should -Match "WEB_PUBLISH_BY_DEFAULT=false"
        $installText | Should -Match "empty .*INFOBASE_PUBLISH_URL.* is expected"
    }

    It "documents monitored init as a foreground command, not a background direct wizard" {
        $docPaths = @(
            "AGENT-INSTALL.md",
            ".agents\skills\1c-workflow\SKILL.md",
            ".agents\skills\1c-workflow\references\workflow.md",
            "AGENT-INSTALL.md"
        ) | ForEach-Object { Join-Path $RepoRoot $_ }

        foreach ($path in $docPaths) {
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Match ([regex]::Escape("run-agent-1c-window.ps1 -- -Action init-project -InitMode wizard"))
            $text | Should -Match "foreground"
            $text | Should -Match "background PowerShell"
            $text | Should -Match "KeepWindowOnFailure"
            $text | Should -Not -Match "(?m)^\s*powershell[^\r\n]*agent-1c\.ps1[^\r\n]*-Action\s+init-project\s+-InitMode\s+wizard"
        }

        $strictInitDocs = @(
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")),
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md"))
        ) -join [Environment]::NewLine
        $strictInitDocs | Should -Not -Match "Start-Process"
        $strictInitDocs | Should -Not -Match "-NoExit"
    }

    It "keeps advanced wrappers out of beginner command menus" {
        $advancedCommands = @(
            "/itl-init-project",
            "/itl-set-dev-branch-extension",
            "/itl-dump-dev-branch-extension",
            "/itl-vanessa-mcp",
            "/itl-update-rules",
            "/itl-vibecoding1c-mcp",
            "/itl-update-base",
            "/itl-close"
        )

        $kiloTemplateText = (Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_.FullName }) -join [Environment]::NewLine
        foreach ($command in $advancedCommands) {
            $kiloTemplateText | Should -Not -Match ([regex]::Escape($command))
        }

        $readmeText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "README.md")
        $readmeText | Should -Not -Match "Slash-"
        foreach ($command in $advancedCommands) {
            $readmeText | Should -Not -Match ([regex]::Escape($command))
        }

        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $installMenuMatch = [regex]::Match($installText, '(?s)In the `master` worktree, show only:(?<commands>.*?)Advanced/helper actions')
        $installMenuMatch.Success | Should -Be $true
        foreach ($command in $advancedCommands) {
            $installMenuMatch.Groups["commands"].Value | Should -Not -Match ([regex]::Escape($command))
        }

        $workflowText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md")
        $shortSurfaceMatch = [regex]::Match($workflowText, "(?s)master:\s*(?<commands>.*?)Render one active client")
        $shortSurfaceMatch.Success | Should -Be $true
        foreach ($command in $advancedCommands) {
            $shortSurfaceMatch.Groups["commands"].Value | Should -Not -Match ([regex]::Escape($command))
        }
    }

    It "documents the helper action catalog in advanced actions" {
        # The action list in this catalog is reconciled with the ValidateSet and every
        # other action registry by the quality catalog loader before any Pester stage
        # (ACTION_REGISTRY_MISMATCH); its regression lives in SourceQualityCatalog.
        $advancedText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")

        $advancedText | Should -Match "set-dev-branch-extension"
        $advancedText | Should -Match "dump-dev-branch-extension"
        $advancedText | Should -Match "itl-vanessa-ui"
        $advancedText | Should -Not -Match "install-vanessa-mcp"
        $advancedText | Should -Not -Match ([regex]::Escape("/itl-set-dev-branch-extension"))
        $advancedText | Should -Not -Match ([regex]::Escape("/itl-dump-dev-branch-extension"))
        $advancedText | Should -Not -Match ([regex]::Escape("/itl-vanessa-mcp"))
        $advancedText | Should -Match "beginner"
    }

    It "forbids manual init questionnaire fallback when terminal input is unavailable" {
        $docTexts = @(
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")),
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\SKILL.md")),
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md"))
        )

        foreach ($text in $docTexts) {
            $text | Should -Match "terminal input is unavailable"
            $text | Should -Match "do not collect the (initialization )?questionnaire in chat"
            $text | Should -Match "do not continue the lifecycle manually"
        }

        ($docTexts -join [Environment]::NewLine) | Should -Not -Match "recovering from helper failure"
    }

    It "keeps the ITL overlay in USER-RULES and AGENTS as a fallback bridge" {
        $templatePath = Join-Path $RepoRoot "templates\AGENTS.append.md"
        (Test-Path -LiteralPath $templatePath -PathType Leaf) | Should -Be $true

        $templateText = Get-Content -Encoding UTF8 -Raw $templatePath
        $templateText | Should -Match "## 1C Agent Workflow Bridge"
        $templateText | Should -Match "USER-RULES.md"
        $templateText | Should -Match "1c-workflow-fast"
        $templateText | Should -Match "1c-workflow/SKILL.md"

        $userRulesTemplatePath = Join-Path $RepoRoot "templates\USER-RULES.append.md"
        (Test-Path -LiteralPath $userRulesTemplatePath -PathType Leaf) | Should -Be $true
        $userRulesTemplateText = Get-Content -Encoding UTF8 -Raw $userRulesTemplatePath
        $userRulesTemplateText | Should -Match "## 1C Project Lifecycle"
        $userRulesTemplateText | Should -Match "update-ai-rules"
        $userRulesTemplateText | Should -Match "TESTMANAGER -> TESTCLIENT"
        $userRulesTemplateText | Should -Match ([regex]::Escape(".agent-1c/event-log-baselines/*.json"))
        $userRulesTemplateText | Should -Match ([regex]::Escape("/installmcp"))
        $userRulesTemplateText | Should -Match "ITL MCP helper requests"
        $userRulesTemplateText | Should -Match "product-docs/SKILL.md"
        $userRulesTemplateText | Should -Match "BookStack-product-docs-mcp"
        $userRulesTemplateText | Should -Match "before broad repository traversal"
        $userRulesTemplateText | Should -Match "same OpenSpec scope"
        $userRulesTemplateText | Should -Match "reuse current/proposal"
        $userRulesTemplateText | Should -Match ([regex]::Escape("executionPath=quick-fix|full-cycle"))
        $userRulesTemplateText | Should -Match ([regex]::Escape("planningMode=direct|OpenSpec"))
        $userRulesTemplateText | Should -Match 'Promotion triggers set only `executionPath=full-cycle`'
        $userRulesTemplateText | Should -Match 'OpenSpec explore/propose/apply/archive/update/sync read rules'
        $userRulesTemplateText | Should -Match 'Resolve a pinned OpenSpec CLI through the ITL helper; never run an unqualified global `openspec` or an arbitrary `openspec update`'
        $userRulesTemplateText | Should -Match "activate required skills"
        $userRulesTemplateText | Should -Match "sufficient non-duplicative current evidence"
        $userRulesTemplateText | Should -Match "never repeat native discovery after sufficient code/graph MCP results"
        $userRulesTemplateText | Should -Match "surface conflicts"
        $userRulesTemplateText | Should -Match 'Qualify remote `vibecoding1c` and branch-local MCP separately'
        $userRulesTemplateText | Should -Match 'deferred discovery, including Codex `ALL_TOOLS`.*`1c-workflow/references/mcp.md`'
        $userRulesTemplateText | Should -Not -Match ([regex]::Escape("/itl-vibecoding1c-mcp"))

        $mcpReferenceText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\mcp.md")
        $mcpReferenceText | Should -Match 'unavailable or unexposed remote `vibecoding1c` tools do not make.*`itl-roctup-data`.*`itl-vanessa-ui`.*unavailable'
        $mcpReferenceText | Should -Match 'deferred/lazy catalog.*Codex search `ALL_TOOLS`.*hyphenated logical name.*normalized underscore name'
        $mcpReferenceText | Should -Match 'A deferred facade counts as exposed'

        $productDocsSkillPath = Join-Path $RepoRoot ".agents\skills\product-docs\SKILL.md"
        (Test-Path -LiteralPath $productDocsSkillPath -PathType Leaf) | Should -Be $true
        $productDocsSkillText = Get-Content -Encoding UTF8 -Raw $productDocsSkillPath
        $productDocsSkillText | Should -Match "BookStack-product-docs-mcp"
        $productDocsSkillText | Should -Match "before answering, researching, planning, proposing, applying, or changing"
        $productDocsSkillText | Should -Match "OpenSpec explore/propose/apply"
        $productDocsSkillText | Should -Match "baseConfigurationVersion"
        $productDocsSkillText | Should -Match "PM4"
        $productDocsSkillText | Should -Match "search_docs"
        $productDocsSkillText | Should -Match "read_page"
        $productDocsSkillText | Should -Match "limit=3"
        $productDocsSkillText | Should -Match "next_cursor"
        $productDocsSkillText | Should -Match "max_chars=0"
        $productDocsSkillText | Should -Match "source of product context and intended behavior"
        $productDocsSkillText | Should -Match "technical or implementation architecture"
        $productDocsSkillText | Should -Match "internal subsystem design"
        $productDocsSkillText | Should -Match "before a broad repository traversal"
        $productDocsSkillText | Should -Match ([regex]::Escape('как устроена архитектура редактора планов'))
        $productDocsSkillText | Should -Match "Explicitly describe documentation/implementation differences"
        $productDocsSkillText | Should -Not -Match "source of product behavior truth"
        $productDocsSkillText | Should -Match "## Evidence Policy"
        $productDocsSkillText | Should -Match "## Verification Workflow"
        $productDocsSkillText | Should -Match "minimum sufficient non-duplicative evidence"
        $productDocsSkillText | Should -Match "BookStack is advisory"
        $productDocsSkillText | Should -Match "1c-code-metadata-mcp"
        $productDocsSkillText | Should -Match "1C-docs-mcp"
        $productDocsSkillText | Should -Match "Code/MCP evidence"
        $productDocsSkillText | Should -Match "hard delta-aware routing contract"
        $productDocsSkillText | Should -Match 'delta against local `master`'
        $productDocsSkillText | Should -Match "committed, staged, unstaged, and untracked"
        $productDocsSkillText | Should -Match "NUL-delimited Git output"
        $productDocsSkillText | Should -Match "Do not fetch, calculate a fingerprint, persist new state"
        $productDocsSkillText | Should -Match "branch-delta targets from the current worktree first"
        $productDocsSkillText | Should -Match "do not ask a remote project index to establish their existence, absence, path, or current contents"
        $productDocsSkillText | Should -Match "untouched baseline source"
        $productDocsSkillText | Should -Match "single best-fitting"
        $productDocsSkillText | Should -Match "at most one substantively changed retry for the same search intent"
        $productDocsSkillText | Should -Match "an MCP miss is not proof"
        $productDocsSkillText | Should -Match "without discovery, health, restart, or reindex loops"
        $productDocsSkillText | Should -Match "targeted read complements discovery and is not a second search"
        $productDocsSkillText | Should -Match 'Do not run `rg`'
        $productDocsSkillText | Should -Not -Match "primary discovery path"
        $productDocsSkillText | Should -Match "They are not mandatory for every explanation"
        $productDocsSkillText | Should -Not -Match ([regex]::Escape('verify the current behavior in code with `rg`, targeted file reads, tests, and available MCP tools'))
        foreach ($marker in @(
            "### OpenSpec Context Reuse",
            "### Lookup When Reuse Does Not Apply",
            "same OpenSpec change and unchanged scope",
            'do not repeat `search_docs` or `read_page`',
            "proposal.md",
            'exact `updated_at` returned by BookStack',
            "page update known or suspected",
            "unresolved product-context gap",
            'provenance, not proof of live freshness',
            "Reuse avoids only repeated BookStack lookup"
        )) {
            $productDocsSkillText | Should -Match ([regex]::Escape($marker))
        }

        $guardIndex = $productDocsSkillText.IndexOf("Evaluate the availability guard", [StringComparison]::Ordinal)
        $reuseIndex = $productDocsSkillText.IndexOf("For the same OpenSpec change", [StringComparison]::Ordinal)
        $guardIndex | Should -BeGreaterOrEqual 0
        $guardIndex | Should -BeLessThan $reuseIndex

        $productDocsOpenAiText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\product-docs\agents\openai.yaml")
        $productDocsOpenAiText | Should -Match "technical architecture through BookStack"
        $productDocsOpenAiText | Should -Match "minimum sufficient non-duplicative code/MCP evidence"
        $productDocsOpenAiText | Should -Match "answering, researching, planning, proposing, applying"

        $HelperText | Should -Match "function Update-AgentGuidanceBridge"
        $HelperText | Should -Match "function Update-UserRules"
        $HelperText | Should -Match "## 1C Agent Workflow Bridge"
        $HelperText | Should -Match "Update-AgentGuidanceBridge"
        $HelperText | Should -Match "Update-UserRules"
        $HelperText | Should -Match ([regex]::Escape("templates\USER-RULES.append.md"))
        $HelperText | Should -Match "AGENTS\.md already references USER-RULES\.md"

        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $installText | Should -Match ([regex]::Escape("<project>/templates/"))
        $installText | Should -Match "templates/USER-RULES.append.md"
        $installText | Should -Match "fallback"
        $installText | Should -Match "upstream-managed"
        $installText | Should -Match "AGENTS\.md"
        $installText | Should -Match "USER-RULES.md"
    }

    It "decides product documentation by the registry productDocs role and keeps the PM5 rule for unbound projects: <Name>" -TestCases @(
        @{ Name = 'PM5 with a disabled role'; Family = 'PM5'; Bound = $true; Resolution = 'disabled'; Expected = $false },
        @{ Name = 'PM4 with a resolved role'; Family = 'PM4'; Bound = $true; Resolution = 'resolved'; Expected = $true },
        @{ Name = 'PM5 with a deferred role'; Family = 'PM5'; Bound = $true; Resolution = 'deferred'; Expected = $true },
        @{ Name = 'PM5 bound before apply'; Family = 'PM5'; Bound = $true; Resolution = ''; Expected = $true },
        @{ Name = 'unbound PM5'; Family = 'PM5'; Bound = $false; Resolution = 'disabled'; Expected = $true },
        @{ Name = 'unbound PM4'; Family = 'PM4'; Bound = $false; Resolution = 'resolved'; Expected = $false }
    ) {
        param($Name, $Family, $Bound, $Resolution, $Expected)
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-product-docs-role " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\mcp") | Out-Null
            $project = [ordered]@{ schemaVersion = 1; baseConfigurationVersion = $Family }
            if ($Bound) { $project.productProject = [ordered]@{ schemaVersion = 1; requiredCapability = 'product-project-registry-v1'; projectId = 'demo'; productId = 'pm5-corp' } }
            [IO.File]::WriteAllText((Join-Path $tempRoot ".agent-1c\project.json"), ($project | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
            if ($Resolution) {
                # An applied record left for a binding that no longer exists is not authority.
                $applied = @{ schemaVersion = 1; projectRoot = $tempRoot; context = @{ roles = @{ productDocs = @{ resolution = $Resolution } } } }
                [IO.File]::WriteAllText((Join-Path $tempRoot ".agent-1c\mcp\product-context-applied.json"), ($applied | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
            }
            $allowed = & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; Test-ProductDocsMcpAllowed }
            $allowed | Should -Be $Expected
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "installs BookStack routing only for PM5 and keeps fresh/update overlay behavior identical" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-product-docs-routing-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "templates") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\USER-RULES.append.md") -Destination (Join-Path $tempRoot "templates\USER-RULES.append.md")

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Test-ProductDocsMcpAllowed { return $false }
                Update-UserRules
                $pm4 = Get-Content -LiteralPath (Join-Path $tempRoot "USER-RULES.md") -Raw -Encoding UTF8

                function Test-ProductDocsMcpAllowed { return $true }
                Update-UserRules
                $pm5 = Get-Content -LiteralPath (Join-Path $tempRoot "USER-RULES.md") -Raw -Encoding UTF8
                [pscustomobject]@{ pm4 = $pm4; pm5 = $pm5 }
            }

            $result.pm4 | Should -Match "This project has no product documentation MCP"
            $result.pm4 | Should -Not -Match "(?m)^For product logic"
            $result.pm4 | Should -Match "technical or implementation architecture"
            $result.pm4 | Should -Not -Match "BookStack-product-docs-mcp"
            $result.pm4 | Should -Not -Match "reuse current/proposal"
            $result.pm5 | Should -Match "BookStack-product-docs-mcp"
            $result.pm5 | Should -Match ([regex]::Escape("planningMode=direct|OpenSpec"))
            $result.pm5 | Should -Match "product-docs/SKILL.md"
            $result.pm5 | Should -Match "reuse current/proposal"
            ([regex]::Matches($result.pm5, 'ITL-WORKFLOW-USER-RULES:START')).Count | Should -Be 1
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "wires ai_rules_1c update through the helper and advanced docs" {
        $HelperText | Should -Match ([regex]::Escape('"update-ai-rules"'))
        $HelperText | Should -Match "function Update-AiRules1c"
        $HelperText | Should -Match ([regex]::Escape('Invoke-AiRules1cInstaller -Command "update"'))
        $HelperText | Should -Match ([regex]::Escape('powershell -NoProfile -ExecutionPolicy Bypass -File $installScript @installArgs'))
        $HelperText | Should -Match ([regex]::Escape('$effectiveCommand,'))
        $HelperText | Should -Match ([regex]::Escape('"-Force"'))
        $HelperText | Should -Match "Invoke-AiRules1cInstaller -Command `"update`""
        $HelperText | Should -Match "function Remove-AiRules1cManagedMcpConfig"
        $HelperText | Should -Match "function Invoke-AiRules1cManagedMcpConfigReconcile"
        $HelperText | Should -Match ([regex]::Escape('Invoke-AiRules1cManagedMcpConfigReconcile -Operation "ai_rules_1c $effectiveCommand"'))
        $HelperText | Should -Match "function Get-AiRules1cManagedMcpServerIds"
        $HelperText | Should -Match "1c-code-metadata-mcp"
        $HelperText | Should -Match "1C-docs-mcp"
        $HelperText | Should -Match "1c-data-mcp"
        $HelperText | Should -Match 'foreach \(\$skillName in @\("grill-me", "grill-with-docs"\)\)'
        $HelperText | Should -Match "does not expose the exact display_name"
        $HelperText | Should -Match ([regex]::Escape("Откройте новую задачу Codex"))

        (Test-Path -LiteralPath (Join-Path $RepoRoot ".kilo\commands\itl-update-rules.md") -PathType Leaf) | Should -Be $false
        $kiloTemplateText = (Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_.FullName }) -join [Environment]::NewLine
        $kiloTemplateText | Should -Not -Match "update-ai-rules"

        $advancedText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")
        $workflowText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md")
        foreach ($text in @($advancedText, $workflowText)) {
            $text | Should -Match "update-ai-rules"
            $text | Should -Match "USER-RULES.md"
            $text | Should -Match "MCP"
        }
    }

    It "runs ai_rules_1c installer outside helper StrictMode" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-rules-strictmode-test-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $rulesRoot = Join-Path $tempRoot "ai_rules_1c"

        try {
            New-Item -ItemType Directory -Force -Path $projectRoot, $rulesRoot, (Join-Path $rulesRoot "adapters") | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".ai-rules.json") -Encoding UTF8 -Value '{"schemaVersion":1,"tools":["codex"],"files":{}}'
            foreach ($skillName in @("grill-me", "grill-with-docs")) {
                $skillRoot = Join-Path $projectRoot ".agents\skills\$skillName"
                New-Item -ItemType Directory -Force -Path (Join-Path $skillRoot "agents") | Out-Null
                Set-Content -LiteralPath (Join-Path $skillRoot "SKILL.md") -Encoding UTF8 -Value "# $skillName"
                Set-Content -LiteralPath (Join-Path $skillRoot "agents\openai.yaml") -Encoding UTF8 -Value "display_name: $skillName"
            }
            Set-Content -LiteralPath (Join-Path $rulesRoot "adapters\codex.yaml") -Encoding ASCII -Value "tool: codex"
            Set-Content -LiteralPath (Join-Path $rulesRoot "adapters\kilocode.yaml") -Encoding ASCII -Value "tool: kilocode"
            Set-Content -LiteralPath (Join-Path $rulesRoot "install.ps1") -Encoding UTF8 -Value @'
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,
    [string]$ProjectRoot,
    [string]$Source,
    [ValidateSet("delegated")]
    [string]$McpMode,
    [switch]$AssumeYes,
    [switch]$Force
)

$optional = [pscustomobject]@{}
$null = $optional.userModified
Set-Content -LiteralPath (Join-Path $ProjectRoot "installer-ran.txt") -Encoding ASCII -Value "$Command|$ProjectRoot|$Source|$McpMode|$($AssumeYes.IsPresent)"
'@

            & {
                . $HelperPath -ProjectRoot (Join-Path $projectRoot ".") -Action help *> $null
                $script:strictInstallerPin = (New-DefaultDependencyLockManifest).dependencies.aiRules1c
                function Sync-AiRules1cCheckout {
                    return [pscustomobject]@{
                        root = (Join-Path $rulesRoot ".")
                        repo = $script:strictInstallerPin.repo
                        ref = $script:strictInstallerPin.ref
                    }
                }
                function Get-GitOutputAt {
                    return $script:strictInstallerPin.commit
                }

                Invoke-AiRules1cInstaller -Command "update"
            }

            $result = Get-Content -Encoding ASCII -Raw (Join-Path $projectRoot "installer-ran.txt")
            $result.Trim() | Should -Be ("update|{0}|{1}|delegated|True" -f (Get-Item -LiteralPath $projectRoot).FullName, (Get-Item -LiteralPath $rulesRoot).FullName)
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "does not assign to local home variables that collide with PowerShell HOME" {
        $HelperText | Should -Not -Match '(?im)^\s*\$home\s*='
    }

    It "rejects a non-installable workflow source before managed files are copied" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl update preflight путь " + [guid]::NewGuid().ToString("N"))
        $sourceRoot = Join-Path $tempRoot "workflow source"
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $sourceRoot "templates") | Out-Null
            $lockPath = Join-Path $sourceRoot "templates\dependency-lock.json"
            $lock = [ordered]@{ dependencies = [ordered]@{ aiRules1c = [ordered]@{ ref = "itl-v1-r99"; commit = ("a" * 40); compatibilityStatus = "pending" } } }
            [IO.File]::WriteAllText($lockPath, (($lock | ConvertTo-Json -Depth 6) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))

            $blocked = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                try { Assert-WorkflowSourceAiRulesInstallable -SourceRoot $sourceRoot; "not-blocked" } catch { $_.Exception.Message }
            }
            $blocked | Should -Match "blocked before managed files are copied"
            $blocked | Should -Match "compatibilityStatus=pending"

            $skipped = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help -SkipAiRules *> $null
                Assert-WorkflowSourceAiRulesInstallable -SourceRoot $sourceRoot
                "skipped"
            }
            $skipped | Should -Be "skipped"

            $lock.dependencies.aiRules1c.compatibilityStatus = "passed"
            [IO.File]::WriteAllText($lockPath, (($lock | ConvertTo-Json -Depth 6) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
            $passed = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Assert-WorkflowSourceAiRulesInstallable -SourceRoot $sourceRoot
                "passed"
            }
            $passed | Should -Be "passed"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "wires ITL workflow package update through the helper and advanced docs" {
        $agentEntrypointText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1") -Raw -Encoding UTF8
        $lifecycleText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1") -Raw -Encoding UTF8
        $HelperText | Should -Match ([regex]::Escape('"update-workflow"'))
        $HelperText | Should -Match "function Update-WorkflowPackage"
        $HelperText | Should -Match "ITL_WORKFLOW_SOURCE_PATH"
        $HelperText | Should -Match "workflowPackage"
        $HelperText | Should -Match "Update-WorkflowPackageLockEntry"
        $HelperText | Should -Match "Apply-BootstrapWorkflowPackageProvenance"
        $HelperText.IndexOf("Apply-BootstrapWorkflowPackageProvenance | Out-Null") | Should -BeLessThan $HelperText.IndexOf('Set-RunStage -Stage "init.runtime-check-tools"')
        $HelperText | Should -Match "Invoke-AiRulesBaselineMigration"
        $HelperText | Should -Match "migration remains pending"
        $HelperText | Should -Match "install-agent-1c-workflow\.ps1"
        $HelperText | Should -Match "Update-AgentGuidanceBridge"
        $HelperText | Should -Match "Update-UserRules"
        $HelperText | Should -Match "Assert-WorkflowPackageUpdateContext"
        $HelperText | Should -Match "Assert-WorkflowTrackedGitClean"
        $agentEntrypointText | Should -Match '"update-workflow"\s*\{\s*Update-WorkflowPackage\s*\}'
        $lifecycleText.IndexOf('Assert-WorkflowSourceAiRulesInstallable -SourceRoot $source.root') | Should -BeLessThan $lifecycleText.IndexOf('Set-RunStage -Stage "workflow-update.copy"')
        $lifecycleText | Should -Match "function New-WorkflowUpdateRollbackSnapshot"
        $lifecycleText | Should -Match "function Restore-WorkflowUpdateRollbackSnapshot"
        $lifecycleText | Should -Match "function Invoke-WorkflowManagedPathReplace"
        $lifecycleText.IndexOf("Install-ItlUiTools -BestEffort") | Should -BeLessThan $lifecycleText.IndexOf('$commitResult = Commit-WorkflowUpdate')
        $lifecycleText.IndexOf("Sync-ItlClientSurface") | Should -BeLessThan $lifecycleText.IndexOf('$commitResult = Commit-WorkflowUpdate')
        $lifecycleText.IndexOf('Write-WorkflowUpdateFollowUp -Source $workflowSource -CommitResult $commitResult') | Should -BeLessThan $lifecycleText.IndexOf('Set-RunStage -Stage "workflow-update.complete"')
        $lifecycleText | Should -Match 'return Invoke-WithRunStatusHeartbeat'
        $lifecycleText | Should -Match 'Creating the managed workflow update commit in master'
        $HelperText | Should -Match "function Write-PostInitClientReloadHandoff"
        $HelperText | Should -Match ([regex]::Escape("В окне Kilo Code"))
        $HelperText | Should -Match ([regex]::Escape("выполните /reload"))
        $HelperText | Should -Match ([regex]::Escape("Новое окно worktree"))
        $HelperText | Should -Match ([regex]::Escape('Invoke-AiRules1cManagedMcpConfigReconcile -Operation "$OperationName MCP reconcile"'))
        $HelperText | Should -Match "updatedAt"
        $HelperText | Should -Match "function Invoke-WithRunStatusHeartbeat"
        $seedText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.seed.ps1") -Raw -Encoding UTF8
        $seedText | Should -Match 'function New-BranchSeed[\s\S]+return Invoke-WithRunStatusHeartbeat'
        $seedText | Should -Match 'Set-RunStage -Stage "seed.prepare"'
        $HelperText | Should -Match "Remove-LegacyWorkflowManagedFiles"
        $HelperText | Should -Match "docs\\itl-workflow"

        $lockTemplate = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dependency-lock.json") | ConvertFrom-Json
        $lockTemplate.dependencies.workflowPackage.repo | Should -Be "https://github.com/xmentosx/1c-agent-workflow.git"
        $lockTemplate.dependencies.workflowPackage.ref | Should -Be "master"
        $lockTemplate.dependencies.workflowPackage.commit | Should -Be ""
        $lockTemplate.dependencies.workflowPackage.source | Should -Be "template default"
        $lockTemplate.dependencies.workflowPackage.updatedAt | Should -Be ""
        $lockTemplate.dependencies.workflowPackage.PSObject.Properties.Name | Should -Contain "updatedAt"

        $installContractText = Get-Content -LiteralPath (Join-Path $RepoRoot "AGENT-INSTALL.md") -Raw -Encoding UTF8
        $initSetupContractText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\init-setup.md") -Raw -Encoding UTF8
        foreach ($text in @($installContractText, $initSetupContractText)) {
            $text | Should -Match "source checkout origin/ref/full commit"
            $text | Should -Match "non-Git source"
            $text | Should -Match "empty commit"
        }

        $kiloTemplateText = (Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_.FullName }) -join [Environment]::NewLine
        $kiloTemplateText | Should -Match "update-workflow"
        $advancedText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")
        $advancedText | Should -Match "update-workflow"
        $advancedText | Should -Match "configured client set"
        $advancedText | Should -Match "per-root report records completed, deferred and blocked outcomes"

        $docPaths = @(
            "AGENT-INSTALL.md",
            "docs\itl-workflow\PROJECT-WORKFLOW.ru.md",
            ".agents\skills\1c-workflow\SKILL.md",
            ".agents\skills\1c-workflow-fast\SKILL.md",
            ".agents\skills\1c-workflow\references\workflow.md",
            ".agents\skills\1c-workflow\references\advanced-actions.md",
            "templates\USER-RULES.append.md"
        )
        foreach ($relativePath in $docPaths) {
            $text = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot $relativePath)
            $text | Should -Match "update-workflow"
        }

        $workflowText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md")
        $workflowText | Should -Match "references/vanessa-tests\.md"


        (Test-Path -LiteralPath (Join-Path $RepoRoot "VANESSA-TESTS-GUIDE.md")) | Should -BeFalse
        (Test-Path -LiteralPath (Join-Path $RepoRoot "VANESSA-TESTS-GUIDE.ru.md")) | Should -BeFalse
    }

    It "allows content-equivalent CRLF drift before update-workflow but blocks real tracked changes" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl workflow guard путь " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Path $tempRoot | Out-Null
            & git -C $tempRoot init --initial-branch=master *> $null
            & git -C $tempRoot config user.name "ITL Test"
            & git -C $tempRoot config user.email "itl-test@example.invalid"
            & git -C $tempRoot config core.autocrlf true
            $trackedPath = Join-Path $tempRoot "workflow file.txt"
            [IO.File]::WriteAllText($trackedPath, "first`nsecond`n", [Text.UTF8Encoding]::new($false))
            & git -C $tempRoot add -- "workflow file.txt"
            & git -C $tempRoot commit --quiet -m fixture
            [IO.File]::WriteAllText($trackedPath, "first`r`nsecond`r`n", [Text.UTF8Encoding]::new($false))
            (& git -C $tempRoot status --porcelain -- "workflow file.txt") | Should -Not -BeNullOrEmpty
            & git -C $tempRoot diff --quiet -- "workflow file.txt"
            $LASTEXITCODE | Should -Be 0

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                { Assert-WorkflowTrackedGitClean } | Should -Not -Throw
                [IO.File]::WriteAllText($trackedPath, "first`r`nchanged`r`n", [Text.UTF8Encoding]::new($false))
                { Assert-WorkflowTrackedGitClean } | Should -Throw "*Git tracked worktree is not clean*"
            }
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It "documents immutable configured ai_rules updates instead of moving upstream main" {
        $installText = Get-Content -LiteralPath (Join-Path $RepoRoot "AGENT-INSTALL.md") -Raw -Encoding UTF8
        $initSetupText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\init-setup.md") -Raw -Encoding UTF8
        $advancedText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md") -Raw -Encoding UTF8

        foreach ($text in @($installText, $initSetupText, $advancedText)) {
            $text | Should -Match "configured"
            $text | Should -Match "immutable"
            $text | Should -Match "controlled fork"
        }
        $installText | Should -Match 'upstream main does not change the bundle'
        $initSetupText | Should -Match 'Legacy `fresh`/`locked` values are aliases'
        $initSetupText | Should -Match 'legacy/custom pin requires an explicit decision'
        $installText | Should -Not -Match 'git clone https://github\.com/comol/ai_rules_1c\.git'
        $installText | Should -Not -Match 'git -C \$rulesDir pull --ff-only'
        $initSetupText | Should -Not -Match 'In `fresh`, checkout remote HEAD'
        $advancedText | Should -Not -Match 'refreshes upstream `ai_rules_1c`'
    }

    It "applies exact bootstrap workflow provenance without replacing other lock entries" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-bootstrap-provenance-" + [guid]::NewGuid().ToString("N"))
        $lockPath = Join-Path $tempRoot ".agent-1c\dependency-lock.json"
        $commit = "0123456789abcdef0123456789abcdef01234567"
        try {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
            Set-Content -LiteralPath $lockPath -Encoding UTF8 -Value '{"schemaVersion":1,"mode":"fresh","dependencies":{"workflowPackage":{"repo":"old","ref":"old","commit":"","source":"template default","updatedAt":""},"keepMe":{"value":"preserved"}}}'

            $applied = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help `
                    -BootstrapWorkflowRepo "https://example.invalid/itl-workflow.git" `
                    -BootstrapWorkflowRef "master" `
                    -BootstrapWorkflowCommit $commit `
                    -BootstrapWorkflowSource "path" *> $null
                Apply-BootstrapWorkflowPackageProvenance
            }

            $applied | Should -BeTrue
            $lock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $lock.dependencies.workflowPackage.repo | Should -Be "https://example.invalid/itl-workflow.git"
            $lock.dependencies.workflowPackage.ref | Should -Be "master"
            $lock.dependencies.workflowPackage.commit | Should -Be $commit
            $lock.dependencies.workflowPackage.source | Should -Be "path"
            $lock.dependencies.workflowPackage.updatedAt | Should -Not -BeNullOrEmpty
            $lock.dependencies.keepMe.value | Should -Be "preserved"

            $beforeRepeat = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8
            $repeatApplied = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help `
                    -BootstrapWorkflowRepo "https://example.invalid/itl-workflow.git" `
                    -BootstrapWorkflowRef "master" `
                    -BootstrapWorkflowCommit $commit `
                    -BootstrapWorkflowSource "path" *> $null
                Apply-BootstrapWorkflowPackageProvenance
            }
            $repeatApplied | Should -BeTrue
            (Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8) | Should -Be $beforeRepeat
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "selects the workflow update ref without changing installed provenance: <Name>" -TestCases @(
        @{ Name = 'legacy without lock'; Lock = $null; Override = ''; Expected = 'master' },
        @{ Name = 'legacy without dependencies'; Lock = '{}'; Override = ''; Expected = 'master' },
        @{ Name = 'legacy without workflow entry'; Lock = '{"dependencies":{}}'; Override = ''; Expected = 'master' },
        @{ Name = 'legacy without ref'; Lock = '{"dependencies":{"workflowPackage":{"commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}'; Override = ''; Expected = 'master' },
        @{ Name = 'empty saved ref'; Lock = '{"dependencies":{"workflowPackage":{"ref":""}}}'; Override = ''; Expected = 'master' },
        @{ Name = 'null saved ref'; Lock = '{"dependencies":{"workflowPackage":{"ref":null}}}'; Override = ''; Expected = 'master' },
        @{ Name = 'blank saved ref'; Lock = '{"dependencies":{"workflowPackage":{"ref":"  "}}}'; Override = ''; Expected = 'master' },
        @{ Name = 'saved develop'; Lock = '{"dependencies":{"workflowPackage":{"ref":"develop"}}}'; Override = ''; Expected = 'develop' },
        @{ Name = 'saved master'; Lock = '{"dependencies":{"workflowPackage":{"ref":"master"}}}'; Override = ''; Expected = 'master' },
        @{ Name = 'saved tag'; Lock = '{"dependencies":{"workflowPackage":{"ref":"workflow-v1"}}}'; Override = ''; Expected = 'workflow-v1' },
        @{ Name = 'saved detached ref'; Lock = '{"dependencies":{"workflowPackage":{"ref":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}'; Override = ''; Expected = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' },
        @{ Name = 'explicit override'; Lock = '{"dependencies":{"workflowPackage":{"ref":"develop"}}}'; Override = 'master'; Expected = 'master' },
        @{ Name = 'explicit legacy override'; Lock = $null; Override = 'develop'; Expected = 'develop' },
        @{ Name = 'blank override'; Lock = '{"dependencies":{"workflowPackage":{"ref":"develop"}}}'; Override = '  '; Expected = 'develop' }
    ) {
        param($Name, $Lock, $Override, $Expected)
        $tempRoot = Join-Path $TestDrive ('проект workflow ref ' + [guid]::NewGuid().ToString('N'))
        $lockPath = Join-Path $tempRoot '.agent-1c/dependency-lock.json'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
        if ($null -ne $Lock) { Set-Content -LiteralPath $lockPath -Encoding UTF8 -Value $Lock }
        $before = if ($null -ne $Lock) { Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 }
        $previousRef = $env:ITL_WORKFLOW_REF
        $previousPrefixedRef = $env:AGENT_1C_ITL_WORKFLOW_REF
        try {
            $env:ITL_WORKFLOW_REF = $Override
            $env:AGENT_1C_ITL_WORKFLOW_REF = ''
            $selected = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Get-WorkflowPackageRef
            }
            $selected | Should -Be $Expected
            if ($null -eq $Lock) {
                Test-Path -LiteralPath $lockPath | Should -BeFalse
            } else {
                (Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8) | Should -Be $before
            }
        } finally {
            $env:ITL_WORKFLOW_REF = $previousRef
            $env:AGENT_1C_ITL_WORKFLOW_REF = $previousPrefixedRef
        }
    }

    It "retains the bootstrap develop ref for a later workflow source resolution" {
        $tempRoot = Join-Path $TestDrive 'проект bootstrap develop'
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        & {
            . $HelperPath -ProjectRoot $tempRoot -Action help `
                -BootstrapWorkflowRepo 'https://github.com/xmentosx/1c-agent-workflow.git' `
                -BootstrapWorkflowRef 'develop' `
                -BootstrapWorkflowCommit ('a' * 40) `
                -BootstrapWorkflowSource 'path' *> $null
            Apply-BootstrapWorkflowPackageProvenance | Out-Null
        }
        $lockPath = Join-Path $tempRoot '.agent-1c/dependency-lock.json'
        $before = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8
        $previous = @{}
        foreach ($name in @('ITL_WORKFLOW_REF', 'AGENT_1C_ITL_WORKFLOW_REF', 'ITL_WORKFLOW_SOURCE_PATH', 'ITL_WORKFLOW_REQUIRE_CLEAN_SOURCE')) {
            $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        }
        try {
            $env:ITL_WORKFLOW_REF = ''
            $env:AGENT_1C_ITL_WORKFLOW_REF = ''
            $env:ITL_WORKFLOW_SOURCE_PATH = $RepoRoot
            $env:ITL_WORKFLOW_REQUIRE_CLEAN_SOURCE = 'false'
            $source = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Resolve-WorkflowPackageSource
            }
            $source.ref | Should -Be 'develop'
            $source.source | Should -Be 'path'
            (Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8) | Should -Be $before
        } finally {
            foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
        }
    }

    It "does not invent or overwrite bootstrap provenance when no bootstrap arguments are supplied" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-bootstrap-provenance-none-" + [guid]::NewGuid().ToString("N"))
        $lockPath = Join-Path $tempRoot ".agent-1c\dependency-lock.json"
        try {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
            Set-Content -LiteralPath $lockPath -Encoding UTF8 -Value '{"schemaVersion":1,"mode":"fresh","dependencies":{"workflowPackage":{"repo":"existing","ref":"v1","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","source":"git","updatedAt":"old"}}}'
            $before = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8

            $applied = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Apply-BootstrapWorkflowPackageProvenance
            }

            $applied | Should -BeFalse
            (Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8) | Should -Be $before
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "rejects invalid bootstrap provenance before initialization tool checks" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-bootstrap-provenance-invalid-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $errorText = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help `
                    -BootstrapWorkflowCommit "short-sha" `
                    -BootstrapWorkflowSource "path" *> $null
                try {
                    Apply-BootstrapWorkflowPackageProvenance | Out-Null
                    return ""
                } catch {
                    return $_.Exception.Message
                }
            }
            $errorText | Should -Match "full 40-character Git SHA"
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agent-1c\dependency-lock.json") -PathType Leaf) | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "does not append the AGENTS bridge when upstream AGENTS already loads USER-RULES" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-rules-bridge-test-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "templates") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\USER-RULES.append.md") -Destination (Join-Path $tempRoot "templates\USER-RULES.append.md")
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\AGENTS.append.md") -Destination (Join-Path $tempRoot "templates\AGENTS.append.md")
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENTS.md") -Encoding UTF8 -Value "# Agent Instructions`n`nRead USER-RULES.md for project-specific instructions."

            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Update-AgentGuidanceBridge *> $null
                Update-UserRules *> $null
            }

            $agentsText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "AGENTS.md")
            $agentsText | Should -Match "USER-RULES.md"
            $agentsText | Should -Not -Match "## 1C Agent Workflow Bridge"
            $userRulesText = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "USER-RULES.md")
            $userRulesText | Should -Match "## 1C Project Lifecycle"
            $userRulesText | Should -Match "ITL-WORKFLOW-USER-RULES:START"
            $userRulesText | Should -Match "ITL-WORKFLOW-USER-RULES:END"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "updates workflow package files in a temp project while preserving local runtime state" -Tag RequiredCatalogTransition {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-workflow-test-" + [guid]::NewGuid().ToString("N"))
        $projectRoot = Join-Path $tempRoot "project"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"
        $previousSourcePath = $env:ITL_WORKFLOW_SOURCE_PATH
        $previousRepo = $env:ITL_WORKFLOW_REPO
        $previousRef = $env:ITL_WORKFLOW_REF
        $previousVanessaSourceBuild = $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE
        $previousOnDemandSourceBuild = $env:ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE
        $previousArtifactCacheRoot = $env:ITL_ARTIFACT_CACHE_ROOT
        $previousMcpLocalHome = $env:VIBECODING1C_MCP_LOCAL_HOME
        $previousMcpRegistryRepo = $env:VIBECODING1C_MCP_REGISTRY_REPO
        $artifactCacheRoot = Join-Path $tempRoot "artifact cache"
        $qualifiedVanessaSourceBuild = if ([string]::IsNullOrWhiteSpace($previousVanessaSourceBuild)) {
            Join-Path $RepoRoot "build\third-party\vanessa-automation\1.2.043.42-itl-r20\vanessa-automation-single.1.2.043.42-itl-r20.zip"
        } else {
            [System.IO.Path]::GetFullPath($previousVanessaSourceBuild)
        }
        $qualifiedVanessaSourceBuildSha = (
            Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 |
                ConvertFrom-Json
        ).dependencies.vanessaAutomation.sha256
        $qualifiedOnDemandSourceBuild = & (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -SkipTests
        $qualifiedOnDemandSourceBuildSha = (
            Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 |
                ConvertFrom-Json
        ).dependencies.itlOndemandMcp.sha256

        try {
            (Test-Path -LiteralPath $qualifiedVanessaSourceBuild -PathType Leaf) | Should -BeTrue
            (Get-FileHash -LiteralPath $qualifiedVanessaSourceBuild -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $qualifiedVanessaSourceBuildSha
            $qualifiedOnDemandSourceBuild.sha256 | Should -Be $qualifiedOnDemandSourceBuildSha
            New-Item -ItemType Directory -Force -Path $projectRoot | Out-Null
            $artifactFixtureRoot = Join-Path $tempRoot "vanessa-mcp-fixtures"
            New-Item -ItemType Directory -Force -Path $artifactFixtureRoot | Out-Null
            $clientMcpFixture = Join-Path $artifactFixtureRoot "client_mcp.cfe"
            $yaxunitFixture = Join-Path $artifactFixtureRoot "YAxUnit-25.12.cfe"
            [System.IO.File]::WriteAllBytes($clientMcpFixture, [byte[]](1, 2, 3, 4, 5))
            [System.IO.File]::WriteAllBytes($yaxunitFixture, [byte[]](11, 12, 13, 14, 15))
            $sourceRoot = Join-Path $tempRoot "workflow-source"
            # Keep the complete package fixture at its real Windows TEMP path, including
            # long 1C metadata paths, independently of the user's global Git settings.
            & git -c core.longpaths=true clone --quiet --shared --config core.longpaths=true $RepoRoot $sourceRoot
            $LASTEXITCODE | Should -Be 0
            & git -C $sourceRoot checkout --quiet --detach ((& git -C $RepoRoot rev-parse HEAD).Trim())
            $LASTEXITCODE | Should -Be 0
            & git -C $sourceRoot config user.email "test@example.com"
            & git -C $sourceRoot config user.name "Test User"
            $sourceLockPath = Join-Path $sourceRoot "templates\dependency-lock.json"
            # The source clone intentionally starts at HEAD, while dependency candidates may be
            # qualified from the current source change before it is committed. Keep the fixture's
            # canonical lock aligned with that candidate instead of silently exercising the old pin.
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Destination $sourceLockPath -Force
            foreach ($module in @('agent-1c.lifecycle.ps1', 'agent-1c.vibecoding1c-mcp.ps1')) {
                Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\$module") -Destination (Join-Path $sourceRoot ".agents\skills\1c-workflow\scripts\lib\$module") -Force
            }
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\gitignore.append") -Destination (Join-Path $sourceRoot "templates\gitignore.append") -Force
            Copy-Item `
                -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json") `
                -Destination (Join-Path $sourceRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json") `
                -Force
            $compatibility = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $catalogRelativePath = Join-Path ".agents\skills\1c-workflow\assets\ondemand-mcp" ([string]$compatibility.families.'vanessa-ui'.catalog)
            Copy-Item -LiteralPath (Join-Path $RepoRoot $catalogRelativePath) -Destination (Join-Path $sourceRoot $catalogRelativePath) -Force
            $sourceLock = Get-Content -LiteralPath $sourceLockPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $sourceLock.dependencies.vanessaMcp.clientMcp.url = $clientMcpFixture
            $sourceLock.dependencies.vanessaMcp.clientMcp.sha256 = (Get-FileHash -LiteralPath $clientMcpFixture -Algorithm SHA256).Hash.ToLowerInvariant()
            $pairedVaExtensionSha256 = [string]$sourceLock.dependencies.vanessaMcp.vaExtension.sha256
            $sourceLock.dependencies.yaxunit.url = $yaxunitFixture
            $sourceLock.dependencies.yaxunit.sha256 = (Get-FileHash -LiteralPath $yaxunitFixture -Algorithm SHA256).Hash.ToLowerInvariant()
            Set-Content -LiteralPath $sourceLockPath -Encoding UTF8 -Value (($sourceLock | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
            & git -C $sourceRoot add templates/dependency-lock.json templates/gitignore.append .agents/skills/1c-workflow/assets/ondemand-mcp/compatibility.json $catalogRelativePath .agents/skills/1c-workflow/scripts/lib/agent-1c.lifecycle.ps1 .agents/skills/1c-workflow/scripts/lib/agent-1c.vibecoding1c-mcp.ps1
            & git -C $sourceRoot commit --quiet -m "test: use current local dependency candidates"
            $LASTEXITCODE | Should -Be 0
            $sourceCommit = ((& git -C $sourceRoot rev-parse HEAD).Trim())
            New-Item -ItemType Directory -Force -Path `
                (Join-Path $projectRoot ".agents\skills\1c-workflow"),
                (Join-Path $projectRoot ".agents\skills\1c-workflow-fast"),
                (Join-Path $projectRoot ".kilo\commands"),
                (Join-Path $projectRoot "templates"),
                (Join-Path $projectRoot ".agent-1c\mcp"),
                (Join-Path $projectRoot ".agent-1c\dev-branches"),
                (Join-Path $projectRoot ".codex"),
                (Join-Path $projectRoot ".kilo") | Out-Null

            Set-Content -LiteralPath (Join-Path $projectRoot ".gitignore") -Encoding UTF8 -Value @"
.dev.env
.agent-1c/mcp/
.agent-1c/dev-branches/
.agent-1c/client-surface.json
.codex/config.toml
.kilo/kilo.json
.kilo/kilo.jsonc
"@
            Set-Content -LiteralPath (Join-Path $projectRoot "README.md") -Encoding UTF8 -Value "old readme"
            Set-Content -LiteralPath (Join-Path $projectRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "old install"
            Set-Content -LiteralPath (Join-Path $projectRoot "AGENTS.md") -Encoding UTF8 -Value "# Installed project agents`r`n`r`nRead USER-RULES.md for project-specific instructions."
            $installedAgentsText = Get-Content -LiteralPath (Join-Path $projectRoot "AGENTS.md") -Raw -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $projectRoot "DEVELOPER-GUIDE.ru.md") -Encoding UTF8 -Value "old developer guide"
            Set-Content -LiteralPath (Join-Path $projectRoot "DEV-BRANCH-DEVELOPMENT.ru.md") -Encoding UTF8 -Value "old branch guide"
            Copy-Item -LiteralPath (Join-Path $RepoRoot "tests\fixtures\legacy-vanessa-guide-stub.md") -Destination (Join-Path $projectRoot "VANESSA-TESTS-GUIDE.ru.md")
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\stale.txt") -Encoding UTF8 -Value "stale"
            New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot ".agents\skills\1c-workflow\kilo-command-templates\master") | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\kilo-command-templates\master\itl-stale.md") -Encoding UTF8 -Value "stale command-shaped template"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow-fast\stale.txt") -Encoding UTF8 -Value "stale"
            Set-Content -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-old.md") -Encoding UTF8 -Value "stale command"
            Set-Content -LiteralPath (Join-Path $projectRoot ".kilo\commands\custom.md") -Encoding UTF8 -Value "custom command"
            Set-Content -LiteralPath (Join-Path $projectRoot "templates\stale.txt") -Encoding UTF8 -Value "stale template"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"custom":"keep-project","aiRules":{"tools":["kilocode"]}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".ai-rules.json") -Encoding UTF8 -Value '{"tools":["kilocode"],"files":{}}'
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\tools.json") -Encoding UTF8 -Value '{"custom":"keep-tools"}'
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Destination (Join-Path $projectRoot ".agent-1c\dependency-lock.json")
            Set-Content -LiteralPath (Join-Path $projectRoot ".dev.env") -Encoding UTF8 -Value @"
SECRET=keep
ROCTUP_MCP_ENABLED=false
"@
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\mcp\state.json") -Encoding UTF8 -Value '{"state":"keep"}'
            $mcpSelection = @{
                schemaVersion = 1
                defaultProvider = 'local'
                servers = @('docs', 'templates', 'syntax', 'codechecker', 'ssl', 'code', 'graph' | ForEach-Object { @{ id = $_; enabled = $false } })
            }
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\mcp\vibecoding1c-selection.json") -Encoding UTF8 -Value ($mcpSelection | ConvertTo-Json -Depth 8)
            Set-Content -LiteralPath (Join-Path $projectRoot ".codex\config.toml") -Encoding UTF8 -Value '[mcp_servers.custom]'
            Set-Content -LiteralPath (Join-Path $projectRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"keep"}'
            Set-Content -LiteralPath (Join-Path $projectRoot "USER-RULES.md") -Encoding UTF8 -Value @"
before

## 1C Project Lifecycle

old managed block

## Local Rules

local after
"@

            & git -C $projectRoot init *> $null
            & git -C $projectRoot config user.email "test@example.com"
            & git -C $projectRoot config user.name "Test User"
            & git -C $projectRoot add .
            & git -C $projectRoot commit -m init *> $null
            & git -C $projectRoot branch -M master
            Set-Content -LiteralPath (Join-Path $projectRoot "scratch.local") -Encoding UTF8 -Value "keep untracked"
            $legacySurfaceHash = (Get-FileHash -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-old.md") -Algorithm SHA256).Hash.ToLowerInvariant()
            Set-Content -LiteralPath (Join-Path $projectRoot ".agent-1c\client-surface.json") -Encoding UTF8 -Value (@{
                schemaVersion = 1
                clients = @{ kilocode = @{ files = @{ ".kilo/commands/itl-old.md" = $legacySurfaceHash } } }
            } | ConvertTo-Json -Depth 8)
            $commitCountBefore = ((& git -C $projectRoot rev-list --count HEAD).Trim())

            $registryPublisher = Join-Path $tempRoot 'опубликованный registry'
            $mcpLocalHome = Join-Path $tempRoot 'локальный MCP'
            New-Item -ItemType Directory -Path $registryPublisher, $mcpLocalHome -Force | Out-Null
            & git init --quiet $registryPublisher
            & git -C $registryPublisher config user.email 'test@example.com'
            & git -C $registryPublisher config user.name 'Test User'
            @{ schemaVersion = 1; configurations = @(); servers = @() } | ConvertTo-Json -Depth 8 |
                Set-Content -LiteralPath (Join-Path $registryPublisher 'registry.json') -Encoding UTF8
            & git -C $registryPublisher add registry.json
            & git -C $registryPublisher commit --quiet -m 'initial registry'
            & git clone --quiet $registryPublisher (Join-Path $mcpLocalHome 'registry')
            $spprEndpoint = @{ id = 'sppr'; scope = 'global'; family = 'vibecoding1c'; provider = 'remote'; name = 'sppr-knowledge'; hostId = 'dev-ermakov'; url = 'http://dev-ermakov:18007/mcp'; health = 'running' }
            @{ schemaVersion = 1; host = @{ hostId = 'dev-ermakov' }; configurations = @(); servers = @($spprEndpoint) } |
                ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $registryPublisher 'registry.json') -Encoding UTF8
            & git -C $registryPublisher add registry.json
            & git -C $registryPublisher commit --quiet -m 'publish SPPR'

            $env:ITL_WORKFLOW_SOURCE_PATH = $sourceRoot
            $env:ITL_WORKFLOW_REPO = ""
            $env:ITL_WORKFLOW_REF = ""
            $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE = $qualifiedVanessaSourceBuild
            $env:ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE = [string]$qualifiedOnDemandSourceBuild.path
            $env:ITL_ARTIFACT_CACHE_ROOT = $artifactCacheRoot
            $env:VIBECODING1C_MCP_LOCAL_HOME = $mcpLocalHome
            $env:VIBECODING1C_MCP_REGISTRY_REPO = $registryPublisher
            # Preserve the original unbound/v1 reproducer as the required
            # rejection, then continue that SAME project after publishing its
            # explicit business record. No inferred project or weakened guard.
            $beforeTransitionHead=(& git -C $projectRoot rev-parse HEAD).Trim()
            $rejectedTransition=& {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Invoke-ItlNativeProcessCapture -FilePath powershell.exe -Arguments @('-NoProfile','-ExecutionPolicy','Bypass','-File',$HelperPath,'-ProjectRoot',$projectRoot,'-Action','update-workflow','-SkipAiRules') -WorkingDirectory $RepoRoot -TimeoutSeconds 60
            }
            [IO.File]::WriteAllText($stdoutPath,[string]$rejectedTransition.stdout,[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($stderrPath,[string]$rejectedTransition.stderr,[Text.UTF8Encoding]::new($false))
            $rejectedTransition.exitCode | Should -Not -Be 0
            ((Get-Content -LiteralPath $stdoutPath -Raw -Encoding UTF8) + (Get-Content -LiteralPath $stderrPath -Raw -Encoding UTF8)) | Should -Match 'CATALOG_PROJECT_REQUIRED'
            (& git -C $projectRoot rev-parse HEAD).Trim() | Should -Be $beforeTransitionHead
            (Get-Content -LiteralPath (Join-Path $projectRoot 'AGENT-INSTALL.md') -Raw) | Should -Match 'old install'
            $catalogRoot=Join-Path $registryPublisher 'catalog'
            [void][IO.Directory]::CreateDirectory($catalogRoot)
            @{schemaVersion=1;products=@(@{productId='update-pm5';name='PM5';baseConfigurationVersion='PM5'});projects=@(@{projectId='update-fixture';name='Existing update fixture';productId='update-pm5'});profiles=@();sources=@();instances=@()} |
                ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $catalogRoot 'catalog.json') -Encoding UTF8
            @{schemaVersion=1;relations=@();knowledgeAreas=@{}} | ConvertTo-Json -Depth 8 |
                Set-Content -LiteralPath (Join-Path $catalogRoot 'product-relations.json') -Encoding UTF8
            @{schemaVersion=2;hosts=@(@{hostId='dev-ermakov';configurations=@();servers=@($spprEndpoint)})} |
                ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $registryPublisher 'registry.json') -Encoding UTF8
            & git -C $registryPublisher add registry.json catalog
            & git -C $registryPublisher commit --quiet -m 'publish explicit update project with the same SPPR endpoint'
            $acceptedTransition=& {
                . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
                Invoke-ItlNativeProcessCapture -FilePath powershell.exe -Arguments @('-NoProfile','-ExecutionPolicy','Bypass','-File',$HelperPath,'-ProjectRoot',$projectRoot,'-Action','update-workflow','-SkipAiRules','-CatalogProjectId','update-fixture','-CatalogDecision','keep-local') -WorkingDirectory $RepoRoot -TimeoutSeconds 300
            }
            [IO.File]::WriteAllText($stdoutPath,[string]$acceptedTransition.stdout,[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText($stderrPath,[string]$acceptedTransition.stderr,[Text.UTF8Encoding]::new($false))
            $diagnostic = ((Get-Content -LiteralPath $stdoutPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue) + [Environment]::NewLine + (Get-Content -LiteralPath $stderrPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue))
            $acceptedTransition.exitCode | Should -Be 0 -Because $diagnostic
            $acceptedTransition.stdout | Should -Match ([regex]::Escape($mcpLocalHome))
            $diagnostic | Should -Match ([regex]::Escape($mcpLocalHome))

            $stdout = Get-Content -Encoding UTF8 -Raw $stdoutPath
            $stdout | Should -Match "ITL workflow package post-copy processing completed"
            $stdout | Should -Match "Workflow обновлён"
            $stdout | Should -Match "Новый коммит создан: да"
            $stdout | Should -Not -Match ([regex]::Escape('через /itl-refresh или /itl-refresh-lite'))
            $stdout | Should -Match "Зарегистрированных рабочих веток для обновления нет"
            $stdout | Should -Match "ROCTUP MCP update skipped because ROCTUP_MCP_ENABLED=false"
            $stdout | Should -Match "Removed obsolete workflow-managed file: VANESSA-TESTS-GUIDE.ru.md"
            $operationState = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agent-1c\locks\lifecycle-operation.json") | ConvertFrom-Json
            $operationState.action | Should -Be "update-workflow"
            $operationState.status | Should -Be "succeeded"
            $operationState.phase | Should -Be "complete"
            [int]$operationState.continuationPid | Should -BeGreaterThan 0

            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\chatgpt\mcp_bridge.py") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agent-1c\chatgpt") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\assets\vanessa-reference-suites.json") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot "tests\features\Libraries\ITL\Core\NavigationLinks.feature") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot "tests\features\Libraries\ITL\PM5\README.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot "tests\features\Libraries\ITL\PM4") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\kilo-plugin\itl-completion-gate.js") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\stale.txt") -PathType Leaf) | Should -Be $false
            @(Get-ChildItem -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md" -ErrorAction SilentlyContinue).Count | Should -Be 0
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\1c-workflow-fast\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\product-docs\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-user-guides\scripts\find-user-guide.ps1") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-roctup-1c-data\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-agent\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-performance\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot "install-agent-1c-workflow.ps1") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-status.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-new-config-branch.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-new-extension-branch.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-update-workflow.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-check.md") -PathType Leaf) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\itl-old.md") -PathType Leaf) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $projectRoot ".kilo\commands\custom.md") -PathType Leaf) | Should -Be $true
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".gitignore")) | Should -Match ([regex]::Escape(".kilo/commands/itl*.md"))
            @(& git -C $projectRoot ls-files -- ".kilo/commands/itl*.md").Count | Should -Be 0
            @(& git -C $projectRoot ls-files -- ".kilo/commands/custom.md") | Should -Be @(".kilo/commands/custom.md")
            (Test-Path -LiteralPath (Join-Path $projectRoot "templates\dependency-lock.json") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $projectRoot "templates\stale.txt") -PathType Leaf) | Should -Be $false
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agents\skills\1c-workflow\references\vanessa-tests.md")) | Should -Match "Vanessa Automation"
            $featureMarker = -join ([char[]](0x0424, 0x0443, 0x043D, 0x043A, 0x0446, 0x0438, 0x043E, 0x043D, 0x0430, 0x043B, 0x003A))
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agents\skills\1c-workflow\references\vanessa-tests.md")) | Should -Match ([regex]::Escape($featureMarker))
            (Test-Path -LiteralPath (Join-Path $projectRoot "VANESSA-TESTS-GUIDE.md")) | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $projectRoot "VANESSA-TESTS-GUIDE.ru.md")) | Should -BeFalse
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "README.md")) | Should -Match "old readme"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "DEVELOPER-GUIDE.ru.md")) | Should -Match "old developer guide"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "DEV-BRANCH-DEVELOPMENT.ru.md")) | Should -Match "old branch guide"
            foreach ($name in @("PROJECT-WORKFLOW.ru.md", "FEATURE-DEVELOPMENT.ru.md", "MODES-AND-SETTINGS.ru.md", "DEV-ENV-REFERENCE.ru.md")) {
                (Test-Path -LiteralPath (Join-Path $projectRoot "docs\itl-workflow\$name") -PathType Leaf) | Should -BeTrue
            }
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "AGENTS.md")) | Should -Be $installedAgentsText

            $preservedDevEnv = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".dev.env")
            $preservedDevEnv | Should -Match "SECRET=keep"
            $preservedDevEnv | Should -Match "ROCTUP_MCP_ENABLED=false"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agent-1c\project.json")) | Should -Match "keep-project"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agent-1c\tools.json")) | Should -Match "keep-tools"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agent-1c\mcp\state.json")) | Should -Match "keep"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".codex\config.toml")) | Should -Match "custom"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".kilo\kilo.json")) | Should -Match "keep"
            $updatedKiloConfig = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".kilo\kilo.json") | ConvertFrom-Json
            $updatedKiloConfig.PSObject.Properties.Name | Should -Not -Contain "plugin"
            $updatedKiloConfig.mcp.'sppr-knowledge'.url | Should -Be 'http://dev-ermakov:18007/mcp'
            # Client MCP settings remain local even though update recovery pins their bytes.
            & git -C $projectRoot check-ignore --quiet -- '.kilo/kilo.json'
            $LASTEXITCODE | Should -Be 0
            ((Get-Content -LiteralPath (Join-Path $mcpLocalHome 'registry\registry.json') -Raw -Encoding UTF8 | ConvertFrom-Json).hosts[0].servers[0].id) | Should -Be 'sppr'
            (Get-Content -LiteralPath (Join-Path $projectRoot '.agent-1c/project.json') -Raw -Encoding UTF8 | ConvertFrom-Json).productProject.projectId | Should -Be 'update-fixture'
            (Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "scratch.local")) | Should -Match "keep untracked"

            $lock = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot ".agent-1c\dependency-lock.json") | ConvertFrom-Json
            $lock.dependencies.workflowPackage.source | Should -Be "path"
            $lock.dependencies.workflowPackage.commit | Should -Be $sourceCommit
            $lock.dependencies.workflowPackage.ref | Should -Be "master"
            $lock.dependencies.workflowPackage.updatedAt | Should -Not -BeNullOrEmpty
            $installedClientMcp = ((@($preservedDevEnv -split '\r?\n' | Where-Object { $_ -like 'VANESSA_MCP_CLIENT_CFE_PATH=*' })[0]) -replace '^[^=]+=', '')
            $installedVaExtension = ((@($preservedDevEnv -split '\r?\n' | Where-Object { $_ -like 'VANESSA_MCP_VA_EXTENSION_CFE_PATH=*' })[0]) -replace '^[^=]+=', '')
            $installedYAxUnit = Join-Path $projectRoot ".agent-1c\tools\yaxunit\YAxUnit-25.12.cfe"
            $installedClientMcp | Should -Match ("^" + [regex]::Escape([System.IO.Path]::GetFullPath($artifactCacheRoot)))
            $installedVaExtension | Should -Match ("^" + [regex]::Escape([System.IO.Path]::GetFullPath($artifactCacheRoot)))
            (Get-FileHash -LiteralPath $installedClientMcp -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be (Get-FileHash -LiteralPath $clientMcpFixture -Algorithm SHA256).Hash.ToLowerInvariant()
            (Get-FileHash -LiteralPath $installedVaExtension -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $pairedVaExtensionSha256
            (Get-FileHash -LiteralPath $installedYAxUnit -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be (Get-FileHash -LiteralPath $yaxunitFixture -Algorithm SHA256).Hash.ToLowerInvariant()

            $userRulesText = Get-Content -Encoding UTF8 -Raw (Join-Path $projectRoot "USER-RULES.md")
            $userRulesText | Should -Match "ITL-WORKFLOW-USER-RULES:START"
            $userRulesText | Should -Match "ITL-WORKFLOW-USER-RULES:END"
            $userRulesText | Should -Match "update-workflow"
            $userRulesText | Should -Not -Match "old managed block"
            $userRulesText | Should -Match "local after"

            [int]((& git -C $projectRoot rev-list --count HEAD).Trim()) | Should -Be ([int]$commitCountBefore + 1)
            ((& git -C $projectRoot log -1 --pretty=%s).Trim()) | Should -Be ("chore: update ITL workflow to master@" + $sourceCommit.Substring(0, 7))
            ((& git -C $projectRoot branch --show-current).Trim()) | Should -Be "master"
            @(& git -C $projectRoot status --short) | Should -Be @("?? scratch.local")
            @(Get-ChildItem -LiteralPath (Join-Path $projectRoot '.agent-1c/snapshots/workflow-update') -Directory -Filter 'itl-workflow-update-rollback-*' -ErrorAction SilentlyContinue).Count | Should -Be 0

            $firstUpdateHead = (& git -C $projectRoot rev-parse HEAD).Trim()
            & powershell -NoProfile -ExecutionPolicy Bypass -File $HelperPath -ProjectRoot $projectRoot -Action update-workflow -SkipAiRules > $stdoutPath 2> $stderrPath
            $LASTEXITCODE | Should -Be 0
            (& git -C $projectRoot rev-parse HEAD).Trim() | Should -Be $firstUpdateHead
            @(Get-ChildItem -LiteralPath (Join-Path $projectRoot '.agent-1c/snapshots/workflow-update') -Directory -Filter 'itl-workflow-update-rollback-*' -ErrorAction SilentlyContinue).Count | Should -Be 0
        } finally {
            $env:ITL_WORKFLOW_SOURCE_PATH = $previousSourcePath
            $env:ITL_WORKFLOW_REPO = $previousRepo
            $env:ITL_WORKFLOW_REF = $previousRef
            $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE = $previousVanessaSourceBuild
            $env:ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE = $previousOnDemandSourceBuild
            $env:ITL_ARTIFACT_CACHE_ROOT = $previousArtifactCacheRoot
            $env:VIBECODING1C_MCP_LOCAL_HOME = $previousMcpLocalHome
            $env:VIBECODING1C_MCP_REGISTRY_REPO = $previousMcpRegistryRepo
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force
            }
        }
    }

    It "commits an updated tracked Kilo config with allowlisted workflow changes and preserves unrelated untracked files" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-commit-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "old"
            Set-Content -LiteralPath (Join-Path $tempRoot "README.md") -Encoding UTF8 -Value "project docs"
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"before"}'
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add AGENT-INSTALL.md README.md .kilo/kilo.json
            & git -C $tempRoot commit -m init *> $null
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "updated"
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"updated"}'
            Set-Content -LiteralPath (Join-Path $tempRoot "scratch.local") -Encoding UTF8 -Value "keep"

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Commit-WorkflowUpdate -Source ([pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" })
            }

            $result.created | Should -BeTrue
            ((& git -C $tempRoot log -1 --pretty=%s).Trim()) | Should -Be "chore: update ITL workflow to master@1234567"
            ((& git -C $tempRoot show "HEAD:.kilo/kilo.json") -join [Environment]::NewLine) | Should -Match '"custom":"updated"'
            (Get-Content -LiteralPath (Join-Path $tempRoot "scratch.local") -Raw -Encoding UTF8) | Should -Match "keep"
            @(& git -C $tempRoot status --short) | Should -Be @("?? scratch.local")
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It "stages a large managed path set through a NUL pathspec file" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ИТЛ update large path list " + [guid]::NewGuid().ToString("N"))
        $managedRoot = Join-Path $tempRoot ".agents\skills\1c-workflow\references"
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        try {
            New-Item -ItemType Directory -Force -Path $managedRoot | Out-Null
            $paths = [System.Collections.Generic.List[string]]::new()
            for ($index = 0; $index -lt 220; $index++) {
                $relative = ".agents/skills/1c-workflow/references/managed-file-{0:D4}-with-a-long-name-for-pathspec-regression.txt" -f $index
                [IO.File]::WriteAllText((Join-Path $tempRoot ($relative -replace '/', '\\')), "before $index", $utf8)
                $paths.Add($relative)
            }
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add -- .agents/skills/1c-workflow/references
            & git -C $tempRoot commit --quiet -m init
            foreach ($relative in $paths) {
                [IO.File]::WriteAllText((Join-Path $tempRoot ($relative -replace '/', '\\')), "after $relative", $utf8)
            }

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Commit-WorkflowUpdate -Source ([pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" })
            }

            $result.created | Should -BeTrue
            ((& git -C $tempRoot rev-list --count HEAD).Trim()) | Should -Be "2"
            @(& git -C $tempRoot status --short) | Should -BeNullOrEmpty
            ((& git -C $tempRoot show --format= --name-only HEAD) -join "`n") | Should -Match "managed-file-0219"
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It "commits an updated tracked client surface after its generated directory becomes ignored" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-ignored-tracked-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"before"}'
            Set-Content -LiteralPath (Join-Path $tempRoot ".gitignore") -Encoding UTF8 -Value ".kilo/"
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add -f .kilo/kilo.json
            & git -C $tempRoot add .gitignore
            & git -C $tempRoot commit -m init *> $null
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"updated"}'

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Commit-WorkflowUpdate -Source ([pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" })
            }

            $result.created | Should -BeTrue
            ((& git -C $tempRoot show "HEAD:.kilo/kilo.json") -join [Environment]::NewLine) | Should -Match '"custom":"updated"'
            @(& git -C $tempRoot status --short) | Should -BeNullOrEmpty
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It "matches exact managed paths and descendants with a reusable path matcher" {
        $matches = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $specs = @("docs/Путь с пробелом", "single.txt", "nested/only/", "./CASE/File.ps1")
            $matcher = New-WorkflowUpdatePathMatcher -ManagedPathSpecs $specs
            foreach ($path in @(
                "docs/Путь с пробелом", "docs/Путь с пробелом/child.txt",
                "docs/Путь с пробелом-extra/child.txt", "single.txt", "single.txt/child",
                "nested/only", "nested/only/child", "case/file.PS1", "other/file.ps1"
            )) {
                [pscustomobject]@{
                    Path = $path
                    Cached = Test-WorkflowUpdatePathAllowed -Path $path -Matcher $matcher
                    Standalone = Test-WorkflowUpdatePathAllowed -Path $path -ManagedPathSpecs $specs
                }
            }
        }
        @($matches | ForEach-Object { $_.Cached }) | Should -Be @($true, $true, $false, $true, $true, $false, $true, $true, $false)
        @($matches | Where-Object { $_.Cached -ne $_.Standalone }) | Should -BeNullOrEmpty
    }

    It "refreshes equivalent managed index stat entries without changing the committed tree" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ИТЛ update с пробелом " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $managedPath = Join-Path $tempRoot "AGENT-INSTALL.md"
            [System.IO.File]::WriteAllText($managedPath, "before`n", [System.Text.UTF8Encoding]::new($false))
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot config core.autocrlf true
            & git -C $tempRoot add AGENT-INSTALL.md
            & git -C $tempRoot commit -m init *> $null

            $gitDir = ((& git -C $tempRoot rev-parse --git-dir) -join "").Trim()
            if (-not [System.IO.Path]::IsPathRooted($gitDir)) { $gitDir = Join-Path $tempRoot $gitDir }
            $hookPath = Join-Path $gitDir "hooks\post-commit"
            [System.IO.File]::WriteAllText(
                $hookPath,
                "#!/bin/sh`nprintf 'updated\r\n' > AGENT-INSTALL.md`n",
                [System.Text.UTF8Encoding]::new($false)
            )
            [System.IO.File]::WriteAllText($managedPath, "updated`n", [System.Text.UTF8Encoding]::new($false))

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Commit-WorkflowUpdate -Source ([pscustomobject]@{ ref = "develop"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" })
            }

            $result.created | Should -BeTrue
            $headTree = ((& git -C $tempRoot rev-parse "HEAD^{tree}") -join "").Trim()
            $indexTree = ((& git -C $tempRoot write-tree) -join "").Trim()
            $indexTree | Should -Be $headTree
            [System.IO.File]::ReadAllText($managedPath) | Should -Be "updated`r`n"
            $previousFreshStatusRoot = [Environment]::GetEnvironmentVariable("ITL_TEST_FRESH_STATUS_ROOT", "Process")
            try {
                [Environment]::SetEnvironmentVariable("ITL_TEST_FRESH_STATUS_ROOT", $tempRoot, "Process")
                $freshStatus = @(& powershell.exe -NoProfile -Command '& git -C $env:ITL_TEST_FRESH_STATUS_ROOT status --porcelain=v1 --untracked-files=no')
                $LASTEXITCODE | Should -Be 0
                $freshStatus | Should -BeNullOrEmpty
            } finally {
                [Environment]::SetEnvironmentVariable("ITL_TEST_FRESH_STATUS_ROOT", $previousFreshStatusRoot, "Process")
            }
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force
            }
        }
    }

    It "rejects a real managed change while restoring the committed index tree" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-real-change-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "before"
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add AGENT-INSTALL.md
            & git -C $tempRoot commit -m init *> $null
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "real change"

            {
                & {
                    . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                    Refresh-WorkflowUpdateManagedIndexStat -ManagedPathSpecs @("AGENT-INSTALL.md")
                }
            } | Should -Throw "*real managed-file change after commit*"

            ((& git -C $tempRoot write-tree) -join "").Trim() | Should -Be (((& git -C $tempRoot rev-parse "HEAD^{tree}") -join "").Trim())
            @(& git -C $tempRoot status --short --untracked-files=no) | Should -Be @(" M AGENT-INSTALL.md")
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force
            }
        }
    }

    It "does not create an update commit for a no-op" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-noop-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "current"
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add AGENT-INSTALL.md
            & git -C $tempRoot commit -m init *> $null
            $before = ((& git -C $tempRoot rev-list --count HEAD).Trim())
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".kilo") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".kilo\kilo.json") -Encoding UTF8 -Value '{"custom":"untracked"}'

            $execution = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $source = [pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" }
                $result = Commit-WorkflowUpdate -Source $source
                Write-WorkflowUpdateFollowUp -Source $source -CommitResult $result -BranchReport ([pscustomobject]@{roots=@()}) *> $null
                [pscustomobject]@{ result = $result; userReport = $script:RunUserReport }
            }

            $execution.result.created | Should -BeFalse
            $execution.userReport | Should -Match "Новый коммит создан: нет, workflow уже актуален"
            $execution.userReport | Should -Match "Push из проекта не выполнялся"
            $execution.userReport | Should -Match 'Зарегистрированных рабочих веток для обновления нет'
            ((& git -C $tempRoot rev-list --count HEAD).Trim()) | Should -Be $before
            @(& git -C $tempRoot status --short) | Should -Be @("?? .kilo/")
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It 'keeps the known-defects registry to fixed defects only' {
        $registryPath = Join-Path $RepoRoot '.agents/skills/1c-workflow/references/known-defects.json'
        $registry = [IO.File]::ReadAllText($registryPath, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -ErrorAction Stop
        $registry.schemaVersion | Should -Be 2
        $entries = @($registry.entries)
        $entries.Count | Should -BeGreaterThan 0
        @($entries.incidentKey | Sort-Object -Unique).Count | Should -Be $entries.Count
        foreach ($entry in $entries) {
            [string]$entry.incidentKey | Should -Match '^[A-Za-z0-9_.\-]+@[A-Za-z0-9_.\-]+$'
            @($entry.codes).Count | Should -BeGreaterThan 0 -Because $entry.incidentKey
            [string]$entry.symptom | Should -Not -BeNullOrEmpty -Because $entry.incidentKey
            [string]$entry.fixedIn | Should -Not -BeNullOrEmpty -Because $entry.incidentKey
            [string]$entry.regression | Should -Not -BeNullOrEmpty -Because $entry.incidentKey
            # Open defects and their workarounds live in organization memory.
            $entry.PSObject.Properties.Name | Should -Not -Contain 'workaround' -Because $entry.incidentKey
            $entry.PSObject.Properties.Name | Should -Not -Contain 'status' -Because $entry.incidentKey
        }
        $alwaysOn = [IO.File]::ReadAllText((Join-Path $RepoRoot '.agents/skills/1c-workflow/SKILL.md'), [Text.UTF8Encoding]::new($false))
        $alwaysOn | Should -Not -Match 'known-defects'
    }

    It 'reports fixed known defects that still have unclosed handoff reports without blocking the update' {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl update дефекты " + [guid]::NewGuid().ToString("N"))
        try {
            $branchRoot = Join-Path $tempRoot 'ветка 1'
            $registryDir = Join-Path $tempRoot '.agents/skills/1c-workflow/references'
            foreach ($dir in @($registryDir, (Join-Path $tempRoot 'handoffs'), (Join-Path $branchRoot 'handoffs'))) {
                New-Item -ItemType Directory -Force -Path $dir | Out-Null
            }
            $utf8 = [Text.UTF8Encoding]::new($false)
            [IO.File]::WriteAllText((Join-Path $registryDir 'known-defects.json'), (@{
                schemaVersion = 1
                entries = @(
                    @{ incidentKey = 'FIXED_ONE@owner-a'; codes = @('FIXED_ONE'); symptom = 's'; workaround = 'w'; status = 'fixed'; fixedIn = 'develop abc1234'; regression = 't' },
                    @{ incidentKey = 'FIXED_TWO@owner-b'; codes = @('FIXED_TWO'); symptom = 's'; workaround = 'w'; status = 'fixed'; fixedIn = 'develop def5678'; regression = 't' },
                    @{ incidentKey = 'STILL_OPEN@owner-c'; codes = @('STILL_OPEN'); symptom = 's'; workaround = 'w'; status = 'open'; fixedIn = $null; regression = $null }
                )
            } | ConvertTo-Json -Depth 5), $utf8)
            $openReport = Join-Path $tempRoot 'handoffs/handoff-20261119-100000-сбой.md'
            [IO.File]::WriteAllText($openReport, "# Отчёт`n`n0. incidentKey: ``FIXED_ONE@owner-a```n1. Задача`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $tempRoot 'handoffs/handoff-20261119-110000-open.md'), "- **incidentKey:** STILL_OPEN@owner-c`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $branchRoot 'handoffs/handoff-20261119-120000-two.md'), "incidentKey: FIXED_TWO@owner-b`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $branchRoot 'handoffs/handoff-20261119-130000-two-closed.md'), "incidentKey: FIXED_TWO@owner-b`nincidentClosed: FIXED_TWO@owner-b`n", $utf8)
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            [IO.File]::WriteAllText((Join-Path $tempRoot 'AGENT-INSTALL.md'), 'current', $utf8)
            & git -C $tempRoot add AGENT-INSTALL.md
            & git -C $tempRoot commit -m init *> $null

            $execution = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $source = [pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" }
                $result = [pscustomobject]@{ created = $false; commit = 'abc' }
                $branches = [pscustomobject]@{ roots = @([pscustomobject]@{ branch = 'b1'; status = 'completed'; root = $branchRoot }) }
                Write-WorkflowUpdateFollowUp -Source $source -CommitResult $result -BranchReport $branches *> $null
                $script:RunUserReport
            }

            $execution | Should -Match ([regex]::Escape('FIXED_ONE@owner-a (fixedIn: develop abc1234): ' + (Get-Item -LiteralPath $openReport).FullName))
            $execution | Should -Match 'информационно, обновление завершено'
            $execution | Should -Match 'incidentClosed: <incidentKey>'
            $execution | Should -Not -Match 'FIXED_TWO@owner-b'
            $execution | Should -Not -Match 'STILL_OPEN@owner-c'
            $execution | Should -Match 'Push из проекта не выполнялся'

            Remove-Item -LiteralPath $openReport -Force
            $quiet = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $source = [pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" }
                Write-WorkflowUpdateFollowUp -Source $source -CommitResult ([pscustomobject]@{ created = $false; commit = 'abc' }) -BranchReport ([pscustomobject]@{ roots = @() }) *> $null
                $script:RunUserReport
            }
            $quiet | Should -Not -Match 'известные дефекты'
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It 'untracks legacy execution runtime during the master workflow commit without deleting evidence' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('itl-runtime-index-' + [guid]::NewGuid().ToString('N'))
        try {
            New-Item -ItemType Directory -Force -Path $root | Out-Null
            & git -C $root init -b master *> $null
            & git -C $root config user.email 'runtime@example.invalid'
            & git -C $root config user.name 'Runtime Fixture'
            [IO.File]::WriteAllText((Join-Path $root '.gitignore'), ".agent-1c/`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root 'AGENT-INSTALL.md'), 'current', [Text.UTF8Encoding]::new($false))
            $checkpoint = Join-Path $root '.agent-1c/execution-checkpoints/legacy.json'
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $checkpoint) | Out-Null
            [IO.File]::WriteAllText($checkpoint, '{"resume":true}', [Text.UTF8Encoding]::new($false))
            & git -C $root add -- .gitignore AGENT-INSTALL.md
            & git -C $root add -f -- '.agent-1c/execution-checkpoints/legacy.json'
            & git -C $root commit --quiet -m base
            $updated = & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                Commit-WorkflowUpdate -Source ([pscustomobject]@{ref='candidate';commit=('2' * 40);source='path'})
            }
            $updated.created | Should -BeTrue
            [IO.File]::ReadAllText($checkpoint) | Should -Be '{"resume":true}'
            @(& git -C $root ls-files -- '.agent-1c/execution-checkpoints/legacy.json') | Should -BeNullOrEmpty
            @(& git -C $root status --short --untracked-files=no) | Should -BeNullOrEmpty
        } finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    It "refuses to commit tracked update changes outside the managed allowlist" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-allowlist-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "README.md") -Encoding UTF8 -Value "before"
            & git -C $tempRoot init -b master *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add README.md
            & git -C $tempRoot commit -m init *> $null
            Set-Content -LiteralPath (Join-Path $tempRoot "README.md") -Encoding UTF8 -Value "unexpected"

            $message = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                try {
                    Commit-WorkflowUpdate -Source ([pscustomobject]@{ ref = "master"; commit = "1234567890abcdef1234567890abcdef12345678"; source = "path" }) *> $null
                    ""
                } catch {
                    $_.Exception.Message
                }
            }

            $message | Should -Match "outside its managed allowlist"
            ((& git -C $tempRoot rev-list --count HEAD).Trim()) | Should -Be "1"
        } finally {
            if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
        }
    }

    It "stops before copying when Git commit identity is unavailable" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-update-no-identity-" + [guid]::NewGuid().ToString("N"))
        $environmentNames = @(
            "GIT_CONFIG_GLOBAL",
            "GIT_CONFIG_NOSYSTEM",
            "GIT_AUTHOR_NAME",
            "GIT_AUTHOR_EMAIL",
            "GIT_COMMITTER_NAME",
            "GIT_COMMITTER_EMAIL"
        )
        $previousEnvironment = @{}
        foreach ($name in $environmentNames) {
            $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
        }
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $emptyGlobalConfig = Join-Path $tempRoot "empty-gitconfig"
            Set-Content -LiteralPath $emptyGlobalConfig -Encoding ASCII -Value ""
            & git -C $tempRoot init -b master *> $null

            [Environment]::SetEnvironmentVariable("GIT_CONFIG_GLOBAL", $emptyGlobalConfig, "Process")
            [Environment]::SetEnvironmentVariable("GIT_CONFIG_NOSYSTEM", "1", "Process")
            foreach ($name in @("GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL")) {
                [Environment]::SetEnvironmentVariable($name, $null, "Process")
            }

            {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Assert-WorkflowUpdateCommitIdentity
            } | Should -Throw "*Git identity*unavailable*"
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

    It "installs bootstrap package files into a temp project without runtime state when NoInit is used" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-package-smoke-" + [guid]::NewGuid().ToString("N"))
        $stdoutPath = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-package-smoke-stdout-" + [guid]::NewGuid().ToString("N") + ".log")
        $stderrPath = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-package-smoke-stderr-" + [guid]::NewGuid().ToString("N") + ".log")

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null

            & powershell -NoProfile -ExecutionPolicy Bypass -File $InstallerPath -ProjectRoot $tempRoot -NoInit -SkipWorkflowSourceFreshnessCheck > $stdoutPath 2> $stderrPath
            $LASTEXITCODE | Should -Be 0
            (Get-Content -Encoding UTF8 -Raw $stdoutPath) | Should -Match "Initialization skipped because -NoInit was specified"

            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow-fast\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\product-docs\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-user-guides\scripts\find-user-guide.ps1") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-roctup-1c-data\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-vanessa-ui-mcp\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-remote-runner\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-remote-agent\SKILL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-performance\SKILL.md") -PathType Leaf) | Should -Be $true
            $copiedRoctupSkill = Get-Content -LiteralPath (Join-Path $tempRoot ".agents\skills\itl-roctup-1c-data\SKILL.md") -Raw -Encoding UTF8
            $copiedRoctupSkill | Should -Match '(?m)^name:\s*itl-roctup-1c-data\s*$'
            $copiedRoctupSkill | Should -Match '(?m)^description:\s*\S.+'
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\common\itl.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\common\itl-sync-master.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-refresh-lite.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\master\itl-refresh-all.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\master\itl-repository-mode.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-reset-branch.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-lock-objects.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-result.md.template") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.seed.ps1") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\tools\event-log-exporter\EventLogExporter.xml") -PathType Leaf) | Should -Be $true
            @(Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agents\skills\1c-workflow\tools\auto-update") -File -Filter "*.epf").Count | Should -Be 2
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\project.json") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\tools.json") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\dev.env.example") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\gitignore.append") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\USER-RULES.append.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "templates\AGENTS.append.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "install-agent-1c-workflow.ps1") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "AGENT-INSTALL.md") -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath (Join-Path $tempRoot "README.md") -PathType Leaf) | Should -Be $false
            foreach ($name in @("PROJECT-WORKFLOW.ru.md", "FEATURE-DEVELOPMENT.ru.md", "MODES-AND-SETTINGS.ru.md", "DEV-ENV-REFERENCE.ru.md")) {
                (Test-Path -LiteralPath (Join-Path $tempRoot "docs\itl-workflow\$name") -PathType Leaf) | Should -BeTrue
            }
            (Test-Path -LiteralPath (Join-Path $tempRoot "docs\package-architecture.md")) | Should -BeFalse
            foreach ($sourceOnlyPath in $SourcePlanningPaths) {
                (Test-Path -LiteralPath (Join-Path $RepoRoot $sourceOnlyPath)) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $tempRoot $sourceOnlyPath)) | Should -BeFalse
            }
            (Test-Path -LiteralPath (Join-Path $tempRoot "AGENTS.md") -PathType Leaf) | Should -Be $false
            (Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "templates\AGENTS.append.md")) | Should -Match "USER-RULES.md"
            (Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "templates\USER-RULES.append.md")) | Should -Match "1C Project Lifecycle"

            (Test-Path -LiteralPath (Join-Path $tempRoot ".agent-1c") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $tempRoot ".dev.env") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $tempRoot ".codex") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $tempRoot ".kilo") -ErrorAction SilentlyContinue) | Should -Be $false
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
            foreach ($path in @($stdoutPath, $stderrPath)) {
                if (Test-Path -LiteralPath $path -ErrorAction SilentlyContinue) {
                    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context "workflow package source cache" {
        BeforeAll {
            function New-WorkflowPackageCacheFixture {
                $root = Join-Path $TestDrive ('пакет кэш ' + [guid]::NewGuid().ToString('N').Substring(0, 8))
                $source = Join-Path $root 'исходник пакета'
                foreach ($relative in @(
                    'install-agent-1c-workflow.ps1', 'AGENT-INSTALL.md',
                    '.agents/skills/1c-workflow/scripts/agent-1c.ps1',
                    '.agents/skills/1c-workflow/assets/ondemand-mcp/catalogs/каталог vanessa.json',
                    '.agents/skills/1c-workflow-fast/SKILL.md', '.agents/skills/product-docs/SKILL.md',
                    '.agents/skills/itl-roctup-1c-data/SKILL.md', '.agents/skills/itl-vanessa-ui-mcp/SKILL.md',
                    '.agents/skills/itl-remote-runner/SKILL.md', '.agents/skills/itl-remote-agent/SKILL.md',
                    '.agents/skills/itl-performance/SKILL.md', '.agents/skills/itl-document-change/SKILL.md', '.agents/skills/itl-publish-change-to-mantis/SKILL.md', 'docs/itl-workflow/README.md',
                    'templates/USER-RULES.append.md', 'tracked-marker.txt'
                )) {
                    $path = Join-Path $source $relative
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
                    [IO.File]::WriteAllText($path, "original: $relative")
                }
                $remote = Join-Path $root 'удалённый repo.git'
                foreach ($arguments in @(
                    @('init', '--quiet'), @('config', 'user.email', 'test@example.invalid'), @('config', 'user.name', 'ITL Test'),
                    @('add', '.'), @('commit', '--quiet', '-m', 'workflow source'), @('branch', '-M', 'master'), @('tag', 'repair-tag')
                )) {
                    & git -C $source @arguments
                    if ($LASTEXITCODE -ne 0) { throw "fixture git $($arguments -join ' ') failed" }
                }
                & git clone --quiet --bare $source $remote
                if ($LASTEXITCODE -ne 0) { throw 'fixture bare clone failed' }
                $fixture = [pscustomobject]@{
                    root = $root; source = $source; remote = $remote
                    project = (Join-Path $root 'проект пользователя'); cache = (Join-Path $root 'кэш артефактов'); temp = (Join-Path $root 'temp каталог')
                    commit = ((& git -C $source rev-parse HEAD) -join '').Trim()
                    catalog = '.agents/skills/1c-workflow/assets/ondemand-mcp/catalogs/каталог vanessa.json'
                }
                New-Item -ItemType Directory -Force -Path $fixture.project, $fixture.temp | Out-Null
                return $fixture
            }

            function Set-WorkflowPackageFixtureAge {
                param([string]$Path, [datetime]$Time)
                foreach ($item in @(Get-ChildItem -LiteralPath $Path -Recurse -Force) + @(Get-Item -LiteralPath $Path -Force)) { $item.LastWriteTime = $Time }
            }
        }

        BeforeEach {
            $savedEnvironment = @{}
            foreach ($name in @('ITL_WORKFLOW_SOURCE_PATH', 'ITL_WORKFLOW_REPO', 'ITL_WORKFLOW_REF', 'ITL_ARTIFACT_CACHE_ROOT', 'TEMP')) {
                $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            }
            $fixture = New-WorkflowPackageCacheFixture
            [Environment]::SetEnvironmentVariable('ITL_WORKFLOW_SOURCE_PATH', $null, 'Process')
            [Environment]::SetEnvironmentVariable('ITL_WORKFLOW_REPO', $fixture.remote, 'Process')
            [Environment]::SetEnvironmentVariable('ITL_WORKFLOW_REF', 'master', 'Process')
            [Environment]::SetEnvironmentVariable('ITL_ARTIFACT_CACHE_ROOT', $fixture.cache, 'Process')
            [Environment]::SetEnvironmentVariable('TEMP', $fixture.temp, 'Process')
        }

        AfterEach {
            foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process') }
        }

        It "keeps the exact <ref> checkout outside TEMP and rebuilds tracked damage from the mirror" -ForEach @(
            @{ ref = 'master' }, @{ ref = 'repair-tag' }
        ) {
            [Environment]::SetEnvironmentVariable('ITL_WORKFLOW_REF', $ref, 'Process')
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $first = Resolve-WorkflowPackageSource
                $first.root | Should -Be (Join-Path (Get-WorkflowPackageCacheRepoRoot -Repo $fixture.remote) $fixture.commit.Substring(0, 12))
                $first.root.StartsWith((Resolve-Agent1cFullPath -Path $fixture.cache) + '\', [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
                $first.commit | Should -Be $fixture.commit
                $first.ref | Should -Be $ref
                $first.source | Should -Be 'git'
                Test-Path -LiteralPath (Join-Path $fixture.temp '1c-agent-workflow') | Should -BeFalse

                # The 2026-11-15 incident: Storage Sense deleted tracked files of the cached source.
                Remove-Item -LiteralPath (Join-Path $first.root $fixture.catalog)
                [IO.File]::WriteAllText((Join-Path $first.root 'tracked-marker.txt'), 'damaged')
                [IO.File]::WriteAllText((Join-Path $first.root 'посторонний.local'), 'keep for diagnosis')
                $captured = @(Resolve-WorkflowPackageSource 3>&1)
                $warnings = @($captured | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) -join ' '
                $second = @($captured | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                $second.root | Should -Be $first.root
                $second.commit | Should -Be $fixture.commit
                [IO.File]::ReadAllText((Join-Path $second.root $fixture.catalog)) | Should -BeExactly "original: $($fixture.catalog)"
                [IO.File]::ReadAllText((Join-Path $second.root 'tracked-marker.txt')) | Should -BeExactly 'original: tracked-marker.txt'
                @(Get-GitPathListAt -Root $second.root -Arguments @('status', '--porcelain=v1', '-z', '--untracked-files=all', '--ignored=matching')).Count | Should -Be 0
                $warnings | Should -Match 'WORKFLOW_PACKAGE_CACHE_RECOVERED.*diagnostic='
                $diagnostic = [regex]::Match($warnings, "diagnostic='([^']+)'").Groups[1].Value
                $diagnostic | Should -Match '[\\/]invalid-[0-9a-f]{12}$'
                [IO.File]::ReadAllText((Join-Path $diagnostic 'посторонний.local')) | Should -BeExactly 'keep for diagnosis'
                Test-Path -LiteralPath (Join-Path $diagnostic $fixture.catalog) | Should -BeFalse
            }
        }

        It "follows a moved branch to a new exact checkout and leaves an explicit path source user-owned" {
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $first = Resolve-WorkflowPackageSource
                [IO.File]::WriteAllText((Join-Path $fixture.source 'tracked-marker.txt'), 'second commit')
                foreach ($arguments in @(@('commit', '--quiet', '-am', 'second'), @('push', '--quiet', $fixture.remote, 'master'))) {
                    & git -C $fixture.source @arguments
                    if ($LASTEXITCODE -ne 0) { throw "fixture git $($arguments -join ' ') failed" }
                }
                $second = Resolve-WorkflowPackageSource
                $second.commit | Should -Not -Be $first.commit
                $second.root | Should -Not -Be $first.root
                [IO.File]::ReadAllText((Join-Path $second.root 'tracked-marker.txt')) | Should -BeExactly 'second commit'
                # A rollout of the previous commit keeps reading unchanged bytes.
                [IO.File]::ReadAllText((Join-Path $first.root 'tracked-marker.txt')) | Should -BeExactly 'original: tracked-marker.txt'
                (Get-ItlGitSourceCacheState -Root $first.root -Repo $fixture.remote -ExpectedCommit $first.commit).valid | Should -BeTrue

                [IO.File]::WriteAllText((Join-Path $fixture.source 'tracked-marker.txt'), 'explicit path change')
                [Environment]::SetEnvironmentVariable('ITL_WORKFLOW_SOURCE_PATH', $fixture.source, 'Process')
                $pathSource = Resolve-WorkflowPackageSource
                $pathSource.source | Should -Be 'path'
                $pathSource.root | Should -Be (Resolve-Agent1cFullPath -Path $fixture.source)
                Set-WorkflowPackageCacheUse -Root $pathSource.root
                Test-Path -LiteralPath (Join-Path $fixture.source '.git/itl-last-used') | Should -BeFalse
                [IO.File]::ReadAllText((Join-Path $fixture.source 'tracked-marker.txt')) | Should -BeExactly 'explicit path change'
            }
        }

        It "rejects an incomplete cached source before copy-complete and accepts the repeated update" {
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $source = Resolve-WorkflowPackageSource
                Remove-Item -LiteralPath (Join-Path $source.root $fixture.catalog)
                { Copy-WorkflowPackageManagedContent -Source $source } |
                    Should -Throw '*WORKFLOW_PACKAGE_SOURCE_INCOMPLETE*repeat the same update-workflow*'

                # Continuation: the repeated update re-resolves the source, which rebuilds it.
                $repeated = Resolve-WorkflowPackageSource 3> $null
                $repeated.root | Should -Be $source.root
                Copy-WorkflowPackageManagedContent -Source $repeated
                [IO.File]::ReadAllText((Join-Path $fixture.project $fixture.catalog)) | Should -BeExactly "original: $($fixture.catalog)"

                function Remove-LegacyWorkflowManagedFiles { Remove-Item -LiteralPath (Join-Path $fixture.project 'templates/USER-RULES.append.md') }
                { Copy-WorkflowPackageManagedContent -Source $repeated } |
                    Should -Throw '*WORKFLOW_PACKAGE_COPY_INCOMPLETE*missing templates/USER-RULES.append.md*'
            }
        }

        It "keeps recent exact checkouts, removes idle ones and the idle legacy TEMP checkout, and rebuilds a recorded source" {
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $current = Resolve-WorkflowPackageSource
                $repoCache = Split-Path -Parent $current.root
                foreach ($day in 2, 3, 4, 5) {
                    $entry = Join-Path $repoCache ('00000000000' + $day)
                    [void][IO.Directory]::CreateDirectory((Join-Path $entry '.git'))
                    [IO.File]::WriteAllText((Join-Path $entry '.git/itl-last-used'), '')
                    Set-WorkflowPackageFixtureAge -Path $entry -Time (Get-Date).AddDays(-$day)
                }
                $legacy = Join-Path $fixture.temp '1c-agent-workflow\workflow-package'
                foreach ($name in @('HEAD', 'index', 'FETCH_HEAD')) {
                    [void][IO.Directory]::CreateDirectory((Join-Path $legacy '.git'))
                    [IO.File]::WriteAllText((Join-Path $legacy ".git/$name"), 'x')
                }
                [IO.File]::WriteAllText((Join-Path $legacy 'tracked-marker.txt'), 'legacy bytes')

                Resolve-WorkflowPackageSource | Out-Null
                Test-Path -LiteralPath $legacy | Should -BeTrue
                @(Get-ChildItem -LiteralPath $repoCache -Directory -Force | ForEach-Object Name | Sort-Object) |
                    Should -Be @(@((Split-Path -Leaf $current.root), '000000000002', '000000000003', '000000000004', 'mirror.git') | Sort-Object)

                Set-WorkflowPackageFixtureAge -Path $legacy -Time (Get-Date).AddDays(-8)
                Resolve-WorkflowPackageSource | Out-Null
                Test-Path -LiteralPath $legacy | Should -BeFalse

                # A pending update whose recorded exact source retention removed.
                Remove-Item -LiteralPath $current.root -Recurse -Force
                Assert-WorkflowUpdateRecordedSource -Receipt ([pscustomobject]@{ sourceRoot = $current.root; sourceCommit = $current.commit; sourceRepo = $fixture.remote })
                [IO.File]::ReadAllText((Join-Path $current.root $fixture.catalog)) | Should -BeExactly "original: $($fixture.catalog)"
                Test-Path -LiteralPath (Join-Path $current.root '.git/itl-last-used') | Should -BeTrue
            }
        }

        It "rebuilds a recorded source whose removal a file holder left incomplete once the holder releases it" {
            # 2026-11-20 RegisterChange of 58206f3d: under load a scanner held a
            # tracked file while the checkout was removed, so the remnant without
            # .git kept the exact path and the update reported WORKFLOW_UPDATE_SOURCE_BUSY.
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $current = Resolve-WorkflowPackageSource
                $receipt = [pscustomobject]@{ sourceRoot = $current.root; sourceCommit = $current.commit; sourceRepo = $fixture.remote }
                $held = Join-Path $current.root $fixture.catalog
                $held | Should -Match ' '
                $held | Should -Match '[а-яё]'
                $scan = [IO.File]::Open($held, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                $release = [PowerShell]::Create()
                try {
                    Remove-Item -LiteralPath $current.root -Recurse -Force -ErrorAction SilentlyContinue
                    # The removal is still incomplete when the update recreates the exact path.
                    Test-Path -LiteralPath (Join-Path $current.root '.git') | Should -BeFalse
                    Test-Path -LiteralPath $held | Should -BeTrue

                    # A holder that outlives the bounded wait still reports a busy source.
                    $ItlGitSourceCacheReleaseWaitSeconds = 1
                    { Assert-WorkflowUpdateRecordedSource -Receipt $receipt 3> $null } | Should -Throw '*WORKFLOW_UPDATE_SOURCE_BUSY*Close that reader and repeat update-workflow*'
                    Test-Path -LiteralPath $held | Should -BeTrue
                    Remove-Variable -Name ItlGitSourceCacheReleaseWaitSeconds

                    # Continuation: the repeated update waits until the holder releases the remnant.
                    $null = $release.AddScript({ param($Stream) Start-Sleep -Milliseconds 1500; $Stream.Dispose() }).AddArgument($scan)
                    $pending = $release.BeginInvoke()
                    $captured = @(Assert-WorkflowUpdateRecordedSource -Receipt $receipt 3>&1)
                    $release.EndInvoke($pending)
                } finally {
                    $scan.Dispose()
                    $release.Dispose()
                }
                $warnings = @($captured | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) -join ' '
                [IO.File]::ReadAllText($held) | Should -BeExactly "original: $($fixture.catalog)"
                (Get-ItlGitSourceCacheState -Root $current.root -Repo $fixture.remote -ExpectedCommit $current.commit).valid | Should -BeTrue
                $diagnostic = [regex]::Match($warnings, "WORKFLOW_PACKAGE_CACHE_RECOVERED.*diagnostic='([^']+)'").Groups[1].Value
                $diagnostic | Should -Match '[\\/]invalid-[0-9a-f]{12}$'
                [IO.File]::ReadAllText((Join-Path $diagnostic $fixture.catalog)) | Should -BeExactly "original: $($fixture.catalog)"
            }
        }

        It "publishes a removed recorded source at its exact path while a scanner still holds the fresh preparation" {
            # Renaming the preparation into the freed exact path fails while any
            # file inside it is open without delete sharing.
            & {
                . $HelperPath -ProjectRoot $fixture.project -Action help *> $null
                $current = Resolve-WorkflowPackageSource
                Remove-Item -LiteralPath $current.root -Recurse -Force
                $script:ScanHolder = $null
                $script:ScanRelease = [PowerShell]::Create()
                $originalGit = (Get-Command Invoke-GitAt).ScriptBlock
                function Invoke-GitAt {
                    param([string]$Root, [string[]]$Arguments)
                    & $originalGit -Root $Root -Arguments $Arguments
                    if ($Arguments -contains 'checkout' -and $null -eq $script:ScanHolder) {
                        $script:ScanHolder = [IO.File]::Open((Join-Path $Root $fixture.catalog), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                        $null = $script:ScanRelease.AddScript({ param($Stream) Start-Sleep -Milliseconds 1500; $Stream.Dispose() }).AddArgument($script:ScanHolder)
                        $script:ScanPending = $script:ScanRelease.BeginInvoke()
                    }
                }
                try {
                    Assert-WorkflowUpdateRecordedSource -Receipt ([pscustomobject]@{ sourceRoot = $current.root; sourceCommit = $current.commit; sourceRepo = $fixture.remote })
                    $script:ScanRelease.EndInvoke($script:ScanPending)
                } finally {
                    if ($null -ne $script:ScanHolder) { $script:ScanHolder.Dispose() }
                    $script:ScanRelease.Dispose()
                }
                $script:ScanHolder | Should -Not -BeNullOrEmpty
                $script:ScanHolder.Name | Should -Match '[\\/]prepare-[0-9a-f]{12}[\\/]'
                [IO.File]::ReadAllText((Join-Path $current.root $fixture.catalog)) | Should -BeExactly "original: $($fixture.catalog)"
                (Get-ItlGitSourceCacheState -Root $current.root -Repo $fixture.remote -ExpectedCommit $current.commit).valid | Should -BeTrue
            }
        }
    }

    It "stops before copying when the canonical workflow source clone is stale" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-stale-bootstrap-source-" + [guid]::NewGuid().ToString("N"))
        $sourceRoot = Join-Path $tempRoot "source"
        $remoteRoot = Join-Path $tempRoot "remote.git"
        $updaterRoot = Join-Path $tempRoot "updater"
        $targetRoot = Join-Path $tempRoot "target"
        $freshTargetRoot = Join-Path $tempRoot "fresh-target"
        $inferredTargetRoot = Join-Path $tempRoot "inferred-target"
        $dirtyTargetRoot = Join-Path $tempRoot "dirty-target"
        $previousRepo = $env:ITL_WORKFLOW_REPO
        $previousRef = $env:ITL_WORKFLOW_REF

        try {
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents") -Destination $sourceRoot -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination $sourceRoot -Recurse -Force
            New-Item -ItemType Directory -Force -Path (Join-Path $sourceRoot "docs") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "docs\itl-workflow") -Destination (Join-Path $sourceRoot "docs\itl-workflow") -Recurse -Force
            foreach ($name in @("install-agent-1c-workflow.ps1", "AGENT-INSTALL.md")) {
                Copy-Item -LiteralPath (Join-Path $RepoRoot $name) -Destination (Join-Path $sourceRoot $name) -Force
            }

            & git -C $sourceRoot init *> $null
            & git -C $sourceRoot config user.email "test@example.invalid"
            & git -C $sourceRoot config user.name "ITL Test"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "stale source" *> $null
            & git -C $sourceRoot branch -M develop
            $localCommit = ((& git -C $sourceRoot rev-parse HEAD) -join "").Trim()

            & git clone --quiet --bare $sourceRoot $remoteRoot *> $null
            & git -C $sourceRoot remote add origin $remoteRoot
            & git clone --quiet $remoteRoot $updaterRoot *> $null
            & git -C $updaterRoot config user.email "test@example.invalid"
            & git -C $updaterRoot config user.name "ITL Test"
            Set-Content -LiteralPath (Join-Path $updaterRoot "fresh-marker.txt") -Encoding ASCII -Value "fresh"
            & git -C $updaterRoot add fresh-marker.txt
            & git -C $updaterRoot commit -m "advance remote" *> $null
            & git -C $updaterRoot push --quiet origin develop *> $null
            $remoteCommit = ((& git -C $updaterRoot rev-parse HEAD) -join "").Trim()

            $env:ITL_WORKFLOW_REPO = $remoteRoot
            $env:ITL_WORKFLOW_REF = "develop"
            $staleResult = Invoke-TestPowerShellFile -FilePath $InstallerPath -Arguments @(
                "-ProjectRoot", $targetRoot,
                "-SourceRoot", $sourceRoot,
                "-NoInit"
            )
            $exitCode = $staleResult.exitCode
            $combined = $staleResult.combinedText

            $exitCode | Should -Not -Be 0
            $combined | Should -Match "устарел"
            $combined | Should -Match ([regex]::Escape($localCommit))
            $combined | Should -Match ([regex]::Escape($remoteCommit))
            $combined | Should -Match "новый.*clone"
            (Test-Path -LiteralPath $targetRoot -ErrorAction SilentlyContinue) | Should -BeFalse

            & git -C $sourceRoot fetch --quiet origin develop *> $null
            & git -C $sourceRoot merge --ff-only origin/develop *> $null
            $freshResult = Invoke-TestPowerShellFile -FilePath $InstallerPath -Arguments @(
                "-ProjectRoot", $freshTargetRoot,
                "-SourceRoot", $sourceRoot,
                "-NoInit"
            )
            $freshResult.exitCode | Should -Be 0
            (Test-Path -LiteralPath (Join-Path $freshTargetRoot "install-agent-1c-workflow.ps1") -PathType Leaf) | Should -BeTrue

            $env:ITL_WORKFLOW_REF = ""
            $inferredResult = Invoke-TestPowerShellFile -FilePath $InstallerPath -Arguments @(
                "-ProjectRoot", $inferredTargetRoot,
                "-SourceRoot", $sourceRoot,
                "-NoInit"
            )
            $inferredResult.exitCode | Should -Be 0
            (Test-Path -LiteralPath (Join-Path $inferredTargetRoot "install-agent-1c-workflow.ps1") -PathType Leaf) | Should -BeTrue

            Add-Content -LiteralPath (Join-Path $sourceRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "tracked test change"
            $dirtyResult = Invoke-TestPowerShellFile -FilePath $InstallerPath -Arguments @(
                "-ProjectRoot", $dirtyTargetRoot,
                "-SourceRoot", $sourceRoot,
                "-NoInit"
            )
            $dirtyResult.exitCode | Should -Not -Be 0
            $dirtyResult.combinedText | Should -Match "tracked-изменения"
            (Test-Path -LiteralPath $dirtyTargetRoot -ErrorAction SilentlyContinue) | Should -BeFalse
        } finally {
            $env:ITL_WORKFLOW_REPO = $previousRepo
            $env:ITL_WORKFLOW_REF = $previousRef
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "preserves an existing project README during bootstrap" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-package-readme-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "README.md") -Encoding UTF8 -Value "# Project-owned documentation"

            & powershell -NoProfile -ExecutionPolicy Bypass -File $InstallerPath -ProjectRoot $tempRoot -NoInit -SkipWorkflowSourceFreshnessCheck *> $null
            $LASTEXITCODE | Should -Be 0
            (Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "README.md")) | Should -Match "Project-owned documentation"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "passes branch tag detached and non-Git workflow provenance through the monitored launcher" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-bootstrap-source-provenance-" + [guid]::NewGuid().ToString("N"))
        $sourceRoot = Join-Path $tempRoot "source"
        $originUrl = "https://example.invalid/itl-workflow.git"
        $shortTargets = @()

        function Invoke-ProvenanceBootstrapFixture {
            param([string]$TargetRoot)

            New-Item -ItemType Directory -Force -Path $TargetRoot | Out-Null
            & powershell -NoProfile -ExecutionPolicy Bypass -File $InstallerPath `
                -ProjectRoot $TargetRoot `
                -SourceRoot $sourceRoot `
                -InitMode configured `
                -InitMaxWaitSeconds 10 *> $null
            $LASTEXITCODE | Should -Be 0 | Out-Null
            return (Get-Content -LiteralPath (Join-Path $TargetRoot "bootstrap-args.json") -Raw -Encoding UTF8 | ConvertFrom-Json)
        }

        function Get-ProvenanceArgumentValue {
            param(
                [object[]]$Arguments,
                [string]$Name
            )

            $flatArguments = if ($Arguments.Count -eq 1 -and $Arguments[0] -is [array]) { @($Arguments[0]) } else { @($Arguments) }
            $index = [array]::IndexOf($flatArguments, $Name)
            $index | Should -BeGreaterOrEqual 0 -Because ("launcher args were: " + ($flatArguments -join " | "))
            return [string]$flatArguments[$index + 1]
        }

        try {
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents") -Destination $sourceRoot -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination $sourceRoot -Recurse -Force
            New-Item -ItemType Directory -Force -Path (Join-Path $sourceRoot "docs") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "docs\itl-workflow") -Destination (Join-Path $sourceRoot "docs\itl-workflow") -Recurse -Force
            foreach ($name in @("install-agent-1c-workflow.ps1", "AGENT-INSTALL.md")) {
                Copy-Item -LiteralPath (Join-Path $RepoRoot $name) -Destination (Join-Path $sourceRoot $name) -Force
            }
            $fakeLauncherPath = Join-Path $sourceRoot ".agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1"
            Set-Content -LiteralPath $fakeLauncherPath -Encoding UTF8 -Value @'
$utf8 = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText(
    (Join-Path (Get-Location).Path "bootstrap-args.json"),
    ((@($args) | ConvertTo-Json -Depth 3) + [Environment]::NewLine),
    $utf8
)
exit 0
'@

            & git -C $sourceRoot init *> $null
            & git -C $sourceRoot config user.email "test@example.invalid"
            & git -C $sourceRoot config user.name "ITL Test"
            & git -C $sourceRoot add .
            & git -C $sourceRoot commit -m "fixture" *> $null
            & git -C $sourceRoot branch -M master
            & git -C $sourceRoot remote add origin $originUrl
            $commit = (& git -C $sourceRoot rev-parse HEAD).Trim()

            $shortTargetParent = Join-Path ([Environment]::GetFolderPath("UserProfile")) "W"
            $shortTargets = @(
                (Join-Path $shortTargetParent ("b" + [guid]::NewGuid().ToString("N").Substring(0, 6))),
                (Join-Path $shortTargetParent ("t" + [guid]::NewGuid().ToString("N").Substring(0, 6))),
                (Join-Path $shortTargetParent ("d" + [guid]::NewGuid().ToString("N").Substring(0, 6))),
                (Join-Path $shortTargetParent ("n" + [guid]::NewGuid().ToString("N").Substring(0, 6)))
            )
            $branchArgs = @(Invoke-ProvenanceBootstrapFixture -TargetRoot $shortTargets[0])
            (Get-ProvenanceArgumentValue -Arguments $branchArgs -Name "-BootstrapWorkflowRepo") | Should -Be $originUrl
            (Get-ProvenanceArgumentValue -Arguments $branchArgs -Name "-BootstrapWorkflowRef") | Should -Be "master"
            (Get-ProvenanceArgumentValue -Arguments $branchArgs -Name "-BootstrapWorkflowCommit") | Should -Be $commit
            (Get-ProvenanceArgumentValue -Arguments $branchArgs -Name "-BootstrapWorkflowSource") | Should -Be "path"

            & git -C $sourceRoot tag "workflow-v1"
            & git -C $sourceRoot checkout --detach --quiet HEAD 2>$null | Out-Null
            $LASTEXITCODE | Should -Be 0
            $tagArgs = @(Invoke-ProvenanceBootstrapFixture -TargetRoot $shortTargets[1])
            (Get-ProvenanceArgumentValue -Arguments $tagArgs -Name "-BootstrapWorkflowRef") | Should -Be "workflow-v1"
            (Get-ProvenanceArgumentValue -Arguments $tagArgs -Name "-BootstrapWorkflowCommit") | Should -Be $commit

            & git -C $sourceRoot tag -d "workflow-v1" *> $null
            $detachedArgs = @(Invoke-ProvenanceBootstrapFixture -TargetRoot $shortTargets[2])
            (Get-ProvenanceArgumentValue -Arguments $detachedArgs -Name "-BootstrapWorkflowRef") | Should -Be $commit
            (Get-ProvenanceArgumentValue -Arguments $detachedArgs -Name "-BootstrapWorkflowCommit") | Should -Be $commit

            $sourceGitPath = Join-Path $sourceRoot ".git"
            $sourceGitPath.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
            Remove-Item -LiteralPath $sourceGitPath -Recurse -Force
            $nonGitArgs = @(Invoke-ProvenanceBootstrapFixture -TargetRoot $shortTargets[3])
            $nonGitFlatArgs = if ($nonGitArgs.Count -eq 1 -and $nonGitArgs[0] -is [array]) { @($nonGitArgs[0]) } else { @($nonGitArgs) }
            $nonGitFlatArgs | Should -Not -Contain "-BootstrapWorkflowRepo"
            $nonGitFlatArgs | Should -Not -Contain "-BootstrapWorkflowRef"
            $nonGitFlatArgs | Should -Not -Contain "-BootstrapWorkflowCommit"
            (Get-ProvenanceArgumentValue -Arguments $nonGitArgs -Name "-BootstrapWorkflowSource") | Should -Be "path"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            foreach ($target in @($shortTargets)) {
                if ($target -and (Test-Path -LiteralPath $target -ErrorAction SilentlyContinue)) {
                    Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    It "closes the monitored window on failure unless debug keep-open is explicit" {
        $LauncherText | Should -Match '\$KeepWindowOnFailure\s*=\s*\$false'
        $LauncherText | Should -Match '"-keepwindowonfailure"'
        $LauncherText | Should -Match 'if \(\$KeepWindowOnFailure\)'
        $LauncherText | Should -Match '"-PauseOnFailure"'

        $defaultArgsMatch = [regex]::Match($LauncherText, '(?s)\$monitoredArgs\s*=\s*@\((?<args>.*?)\)\s*\+\s*@\(\$AgentArgs\)')
        $defaultArgsMatch.Success | Should -Be $true
        $defaultArgsMatch.Groups["args"].Value | Should -Not -Match "PauseOnFailure"
    }

    It "suppresses PowerShell progress output in helper entrypoints" {
        $HelperText | Should -Match '\$ProgressPreference\s*=\s*"SilentlyContinue"'
        $LauncherText | Should -Match '\$ProgressPreference\s*=\s*"SilentlyContinue"'
    }

    It "documents init launcher timeout and preflight guardrails" {
        $docPaths = @(
            "AGENT-INSTALL.md",
            ".agents\skills\1c-workflow\SKILL.md",
            ".agents\skills\1c-workflow\references\workflow.md"
        ) | ForEach-Object { Join-Path $RepoRoot $_ }

        foreach ($path in $docPaths) {
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Match "Test-Path"
            $text | Should -Match "CLIXML"
            $text | Should -Match "positive long timeout"
            $text | Should -Match "timeout: 0"
            $text | Should -Match "timeout_ms\s*>=\s*14700000"
            $text | Should -Match "repeat the same"
        }

        $combinedText = ($docPaths | ForEach-Object { Get-Content -Encoding UTF8 -Raw $_ }) -join [Environment]::NewLine
        $combinedText | Should -Match "launcher validates the helper path"
        $combinedText | Should -Match "MaxWaitSeconds"
        $combinedText | Should -Match "InitMaxWaitSeconds"
        $combinedText | Should -Match "14400"
        $combinedText | Should -Match "launcher\.orphaned|orphaned"
        $combinedText | Should -Match "Do not delete.*lock|Never delete.*lock"
        $combinedText | Should -Match "edit.*status"
        $combinedText | Should -Not -Match "(?i)(use|set)\s+`?timeout:\s*0"

        $sourceAgentsText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENTS.md")
        $sourceAgentsText | Should -Match "timeout_ms\s*>=\s*14700000"
        $sourceAgentsText | Should -Match "repeat the same bootstrap command"
    }

    It "splits workflow update into pre-copy reexec and post-copy new-code processing" -Tag G3PostCopyCatalog {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-workflow-reexec-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $script:copyCalls = 0
                $script:copyPaths = @()
                $script:postCalls = 0
                $script:cleanCalls = 0
                $script:reexecArgs = @()
                function Assert-WorkflowPackageUpdateContext {}
                # Cleanup of a recorded patch now precedes the same strict
                # clean check; this phase-only fixture has no Git repository.
                function Assert-WorkflowTrackedGitClean { $script:cleanCalls++ }
                function Assert-WorkflowUpdateCommitIdentity {}
                function Resolve-WorkflowPackageSource { [pscustomobject]@{ root = "C:\source"; repo = "repo"; ref = "ref"; commit = "commit"; source = "path" } }
                function Assert-WorkflowSourceOutsideProject {}
                function Assert-WorkflowSourceAiRulesInstallable {}
                # This phase-only fixture stubs source IO. Declare its selected
                # bundle while retaining the real plan validator and receipt.
                function Get-WorkflowDependencyPlan {
                    param([string]$SourceRoot)
                    $plan = New-WorkflowDependencyPlan -Template (New-DefaultDependencyLockManifest) -Manifest (Read-DependencyLockManifest)
                    $plan | Add-Member workflowTransition $true
                    $plan | Add-Member inputLockExists $false
                    $plan | Add-Member inputLockSha256 ''
                    return $plan
                }
                function Get-AgentTargets { @('kilocode') }
                function Get-AiRulesBaselineTarget { param([string]$TemplateRoot); [pscustomobject]@{isConfigured=$true;repo='repo';ref='itl-test';commit='1111111111111111111111111111111111111111'} }
                function Sync-AiRules1cCheckout { [pscustomobject]@{root='C:\fork';ref='itl-test';commit='1111111111111111111111111111111111111111'} }
                function Get-AiRulesCandidateInstallInventory { param([object]$Checkout,[string[]]$Tools); @() }
                function Get-WorkflowUpdateSnapshotRelativePaths { param([string]$SourceRoot,[string[]]$AiRulesPathsAfter); @(Get-WorkflowPackageCopyDirectoryPaths) + @(Get-WorkflowPackageCopyFilePaths) + @('.agent-1c/dependency-lock.json','.kilo/kilo.json') }
                function Copy-WorkflowManagedDirectory {
                    param($SourceRoot, $RelativePath)
                    if ($script:cleanCalls -ne 1) { throw 'copy-before-clean-check' }
                    $script:copyCalls++
                    $script:copyPaths += $RelativePath
                }
                function Copy-WorkflowManagedFile {
                    param($SourceRoot, $RelativePath)
                    if ($script:cleanCalls -ne 1) { throw 'copy-before-clean-check' }
                    $script:copyCalls++
                    $script:copyPaths += $RelativePath
                }
                function Assert-WorkflowPackageCopyComplete { param($Source) }
                function Update-WorkflowPackageLockEntry {}
                function Invoke-Agent1cFreshProcess { param([string[]]$AdditionalArguments); $script:reexecArgs = $AdditionalArguments; throw "reexec-stop" }

                $LifecyclePhase = "pre-copy"
                $preError = ""
                try { Update-WorkflowPackage *> $null } catch { $preError = $_.Exception.Message }
                $preCopyCalls = $script:copyCalls

                # Pure catalog association has no legacy MCP selection. Its
                # refresh still belongs after the real snapshot check and must
                # be captured before the post-copy commit checkpoint.
                $savedGetConfig = ${function:Get-ConfigValue}
                function Get-ConfigValue {
                    param([string]$Path,$Default)
                    if ($Path -eq 'productProject') { return @{projectId='fixture';productId='corp'} }
                    & $savedGetConfig @PSBoundParameters
                }
                function Import-ItlProductProject {}
                function Get-ItlProductProjectBinding { Get-ConfigValue -Path productProject -Default $null }
                $script:catalogCalls = 0
                $script:catalogOrder = 0
                function Initialize-ItlProductProjectContext {
                    param($Decision,[switch]$AllowPrompt,[switch]$IncludeClientSurfaces)
                    if (-not $IncludeClientSurfaces) { throw 'Catalog update omitted client surfaces' }
                    Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot)
                    $script:catalogCalls++
                    $script:postCalls++;$script:catalogOrder=$script:postCalls
                    Write-Utf8TextAtomic (Join-Path $script:ProjectRoot '.kilo/kilo.json') '{"mcp":{"catalog-code":{"url":"https://fixture.invalid/mcp"}}}'
                }
                function Assert-MasterWorktreeContext {}
                function Ensure-GitIgnore { $script:postCalls++ }
                function Update-AgentGuidanceBridge { $script:postCalls++ }
                function Update-UserRules { $script:postCalls++ }
                function Sync-WorkflowManagedDependencyLockEntries { $script:postCalls++; $script:dependencySyncOrder = $script:postCalls }
                function Install-YAxUnit { $script:postCalls++; $script:yaxunitInstallOrder = $script:postCalls }
                function Update-RoctupMcp { $script:postCalls++; $script:roctupOrder = $script:postCalls }
                function Sync-VanessaAutomationDependencyLock { $script:postCalls++; $script:vanessaSyncOrder = $script:postCalls }
                function Install-VanessaAutomation { $script:postCalls++; $script:vanessaInstallOrder = $script:postCalls }
                function Update-VanessaMcpArtifacts { $script:postCalls++; $script:vanessaArtifactsOrder = $script:postCalls }
                function Sync-ItlOnDemandMcpDependencyLock { $script:postCalls++; $script:syncOrder = $script:postCalls }
                function Install-ItlOnDemandMcp { $script:postCalls++; $script:installOrder = $script:postCalls }
                function Invoke-AiRulesBaselineMigration { [pscustomobject]@{ migrated = $true; suppressRegularUpdate = $true } }
                function Install-ItlUiTools { $script:postCalls++ }
                function Sync-ItlClientSurfaces { $script:postCalls++;$script:clientSurfaceOrder=$script:postCalls }
                function Get-ItlActiveClient { "kilocode" }
                function Sync-ItlClientUserEnvironment { param([string]$Client); $script:postCalls++ }
                function Invoke-CavemanPolicyTransition { $script:postCalls++ }
                function Invoke-UiTestingPolicyTransition { }
                function Get-AiRules1cManifestFileEntries { @() }
                function Get-GitPathList { @() }
                function Get-WorkflowUpdateTrackedChangePaths { @() }
                function Get-CurrentCommit { 'project-commit' }
                function Assert-WorkflowUpdateMasterCommitCheckpoint { [pscustomobject]@{ committed = $false } }
                function Commit-WorkflowUpdate { [pscustomobject]@{ created = $false; commit = "project-commit"; message = "" } }
                function Enable-WorkflowExecutionGuardForCurrentRoot { $script:postCalls++ }
                function Invoke-WorkflowDevelopmentBranchRollout { param([object]$Source); $script:postCalls++; [pscustomobject]@{roots=@()} }
                function Write-WorkflowUpdateFollowUp { param([object]$Source,[object]$CommitResult,[object]$BranchReport); $script:postCalls++ }
                function Read-DependencyLockManifest { @{ dependencies = @{ workflowPackage = @{ source = "path"; commit = "commit" } } } }
                $pendingPhaseFixture = Get-WorkflowUpdatePendingSnapshot
                if ($null -eq $pendingPhaseFixture) { throw "pre-copy stopped before its snapshot: $preError" }
                Save-WorkflowUpdateSnapshotReceipt -Snapshot $pendingPhaseFixture.snapshot -Source ([pscustomobject]@{root='C:\source';commit='commit'}) -Phase post-copy-running
                $postCopyReceipt = (Get-WorkflowUpdatePendingSnapshot).receipt
                $OperationContinuation = $true
                $LifecyclePhase = "post-copy"
                Update-WorkflowPackage *> $null

                [pscustomobject]@{
                    preError = $preError
                    postCopyReceipt = $postCopyReceipt
                    copyPaths = @($script:copyPaths)
                    preCopyCalls = $preCopyCalls
                    finalCopyCalls = $script:copyCalls
                    cleanCalls = $script:cleanCalls
                    reexecArgs = @($script:reexecArgs)
                    postCalls = $script:postCalls
                    catalogCalls = $script:catalogCalls
                    catalogOrder = $script:catalogOrder
                    clientSurfaceOrder = $script:clientSurfaceOrder
                    catalogConfig = $(if(Test-Path -LiteralPath (Join-Path $script:ProjectRoot '.kilo/kilo.json')){Read-Utf8Text (Join-Path $script:ProjectRoot '.kilo/kilo.json')})
                    dependencySyncOrder = $script:dependencySyncOrder
                    yaxunitInstallOrder = $script:yaxunitInstallOrder
                    roctupOrder = $script:roctupOrder
                    vanessaSyncOrder = $script:vanessaSyncOrder
                    vanessaInstallOrder = $script:vanessaInstallOrder
                    vanessaArtifactsOrder = $script:vanessaArtifactsOrder
                    syncOrder = $script:syncOrder
                    installOrder = $script:installOrder
                }
            }
            $result.preError | Should -Match 'WORKFLOW_UPDATE_POST_COPY_INCOMPLETE.*reexec-stop'
            @(Get-ChildItem -LiteralPath (Join-Path $tempRoot '.agent-1c/snapshots/workflow-update') -Directory -Filter 'itl-workflow-update-rollback-*') | Should -HaveCount 0
            $retainedRoots = @(Get-ChildItem -LiteralPath (Join-Path $tempRoot '.agent-1c/snapshots/workflow-update') -Directory -Filter 'itl-workflow-update-completed-*')
            $retainedRoots | Should -HaveCount 1
            $terminalReceipt = Get-Content (Join-Path $retainedRoots[0].FullName 'transaction.json') -Raw | ConvertFrom-Json
            $terminalReceipt.phase | Should -Be 'post-copy-complete'
            $terminalReceipt.beforePathState | Should -Not -BeNullOrEmpty
            $result.postCopyReceipt.phase | Should -Be 'post-copy-running'
            $result.postCopyReceipt.sourceRoot | Should -Be 'C:\source'
            $result.postCopyReceipt.pathState | Should -Not -BeNullOrEmpty
            foreach ($sourceOnlyPath in $SourcePlanningPaths) {
                foreach ($managedPath in $result.copyPaths) {
                    $normalized = ([string]$managedPath).Replace('\', '/').TrimEnd('/')
                    ($sourceOnlyPath -eq $normalized -or $sourceOnlyPath.StartsWith($normalized + '/', [StringComparison]::OrdinalIgnoreCase)) | Should -BeFalse
                }
            }
            $result.preCopyCalls | Should -BeGreaterThan 5
            $result.cleanCalls | Should -Be 1
            $result.finalCopyCalls | Should -Be $result.preCopyCalls
            $result.reexecArgs | Should -Be @("-LifecyclePhase", "post-copy")
            $result.postCalls | Should -BeGreaterThan 4
            $result.catalogCalls | Should -Be 1
            $result.catalogOrder | Should -BeLessThan $result.clientSurfaceOrder
            $result.catalogConfig | Should -Match 'catalog-code'
            $result.dependencySyncOrder | Should -BeLessThan $result.yaxunitInstallOrder
            $result.yaxunitInstallOrder | Should -BeLessThan $result.roctupOrder
            $result.roctupOrder | Should -BeLessThan $result.vanessaSyncOrder
            $result.vanessaSyncOrder | Should -BeLessThan $result.vanessaInstallOrder
            $result.vanessaInstallOrder | Should -BeLessThan $result.vanessaArtifactsOrder
            $result.vanessaArtifactsOrder | Should -BeLessThan $result.syncOrder
            $result.syncOrder | Should -BeLessThan $result.installOrder
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 2026-11-02: the entrypoint's startup catalog apply rewrote .kilo/kilo.json
    # before the pre-copy snapshot. Unit tests called Update-WorkflowPackage
    # directly, so only the stand Capture chain proof (the previous receipt's
    # after-state against this before-state) saw the unrecorded write.
    It "changes no managed path from the update entrypoint startup to its recorded before-state" -Tag G3UpdateTransactionClosure {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl закрытие транзакции " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot '.kilo') | Out-Null
            [IO.File]::WriteAllText((Join-Path $tempRoot '.kilo/kilo.json'), '{"mcp":{}}', [Text.UTF8Encoding]::new($false))
            $tokens = $null; $errors = $null
            $entrypoint = [Management.Automation.Language.Parser]::ParseFile($HelperPath, [ref]$tokens, [ref]$errors)
            $startup = $entrypoint.Find({ param($node) $node -is [Management.Automation.Language.IfStatementAst] -and $node.Extent.Text.StartsWith('if(-not $InternalOnDemandOperation -and -not $CatalogAction') }, $true)
            $startup | Should -Not -BeNullOrEmpty
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $savedGetConfig = ${function:Get-ConfigValue}
                function Get-ConfigValue {
                    param([string]$Path,$Default)
                    if ($Path -eq 'productProject') { return @{projectId='fixture';productId='corp'} }
                    & $savedGetConfig @PSBoundParameters
                }
                # The real startup disposition; its catalog writers are replaced below.
                . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.product-project-context.ps1')
                function Import-ItlProductProject {}
                function Assert-ItlProductProjectPackageCompatibility { param([string]$SourceRoot) }
                function Get-ItlProductProjectBinding { Get-ConfigValue -Path productProject -Default $null }
                # Any catalog/client writer in this window is outside the transaction.
                function Initialize-ItlProductProjectContext {
                    param($Decision,[switch]$AllowPrompt,[switch]$IncludeClientSurfaces)
                    Write-Utf8TextAtomic (Join-Path $script:ProjectRoot '.kilo/kilo.json') '{"mcp":{"catalog-code":{"url":"https://fixture.invalid/mcp"}}}'
                }
                function Assert-WorkflowPackageUpdateContext {}
                function Assert-WorkflowTrackedGitClean {}
                function Assert-WorkflowUpdateCommitIdentity {}
                function Resolve-WorkflowPackageSource { [pscustomobject]@{ root = "C:\source"; repo = "repo"; ref = "ref"; commit = "commit"; source = "path" } }
                function Assert-WorkflowSourceOutsideProject {}
                function Assert-WorkflowSourceAiRulesInstallable {}
                function Get-WorkflowDependencyPlan {
                    param([string]$SourceRoot)
                    $plan = New-WorkflowDependencyPlan -Template (New-DefaultDependencyLockManifest) -Manifest (Read-DependencyLockManifest)
                    $plan | Add-Member workflowTransition $true
                    $plan | Add-Member inputLockExists $false
                    $plan | Add-Member inputLockSha256 ''
                    return $plan
                }
                function Get-AgentTargets { @('kilocode') }
                function Get-AiRulesBaselineTarget { param([string]$TemplateRoot); [pscustomobject]@{isConfigured=$true;repo='repo';ref='itl-test';commit='1111111111111111111111111111111111111111'} }
                function Sync-AiRules1cCheckout { [pscustomobject]@{root='C:\fork';ref='itl-test';commit='1111111111111111111111111111111111111111'} }
                function Get-AiRulesCandidateInstallInventory { param([object]$Checkout,[string[]]$Tools); @() }
                function Get-WorkflowUpdateSnapshotRelativePaths { param([string]$SourceRoot,[string[]]$AiRulesPathsAfter); @(Get-WorkflowPackageCopyDirectoryPaths) + @(Get-WorkflowPackageCopyFilePaths) + @('.agent-1c/dependency-lock.json','.kilo/kilo.json','.dev.env') }
                function Copy-WorkflowManagedDirectory { param($SourceRoot, $RelativePath) }
                function Copy-WorkflowManagedFile { param($SourceRoot, $RelativePath) }
                function Assert-WorkflowPackageCopyComplete { param($Source) }
                function Update-WorkflowPackageLockEntry {}
                function Invoke-Agent1cFreshProcess { param([string[]]$AdditionalArguments); throw "reexec-stop" }

                $entry = [ordered]@{}
                foreach ($path in @(Get-WorkflowUpdateSnapshotRelativePaths -SourceRoot 'C:\source')) {
                    $relative = ConvertTo-WorkflowUpdateRepoPath -Path $path
                    $entry[$relative] = Get-WorkflowUpdatePathState -RelativePath $relative
                }
                # The real entrypoint startup block, then the real pre-copy, in one process.
                $Action = 'update-workflow'; $LifecyclePhase = 'pre-copy'
                $InternalOnDemandOperation = ''; $CatalogAction = ''; $WorkflowUpdateRecovery = ''; $CatalogDecision = ''
                & ([scriptblock]::Create($startup.Extent.Text))
                $preError = ''
                try { Update-WorkflowPackage *> $null } catch { $preError = $_.Exception.Message }
                $pending = Get-WorkflowUpdatePendingSnapshot
                [pscustomobject]@{ preError = $preError; entry = $entry; before = $(if ($pending) { ConvertTo-Agent1cHashtable -Object $pending.receipt.beforePathState }) }
            }
            $result.preError | Should -Match 'reexec-stop'
            $result.before | Should -Not -BeNullOrEmpty
            foreach ($path in @($result.entry.Keys)) {
                $result.before.Contains($path) | Should -BeTrue -Because "'$path' belongs to the update write set"
                [string]$result.before[$path] | Should -BeExactly ([string]$result.entry[$path]) -Because "'$path' must be unchanged between update entry and its snapshot"
            }
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps source planning outside the installed update allowlist while retaining fork ownership" {
        $projectRoot = Join-Path $TestDrive 'planning inventory путь'
        New-Item -ItemType Directory -Path $projectRoot -Force | Out-Null
        & git -C $projectRoot init --quiet
        $LASTEXITCODE | Should -Be 0
        $result = & {
            . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
            $workflowPaths = @(Get-WorkflowUpdateManagedPathSpecs)
            $forkPaths = @(Get-WorkflowUpdateManagedPathSpecs -AiRulesPathsBefore @('.agents/skills/grill-me/SKILL.md'))
            foreach ($sourceOnlyPath in $SourcePlanningPaths) {
                $candidate = if ($sourceOnlyPath.EndsWith('.md') -or $sourceOnlyPath.EndsWith('.ps1')) { $sourceOnlyPath } else { "$sourceOnlyPath/SKILL.md" }
                [pscustomobject]@{ path = $candidate; allowed = (Test-WorkflowUpdatePathAllowed -Path $candidate -ManagedPathSpecs $workflowPaths) }
            }
            [pscustomobject]@{ path = 'fork-owned'; allowed = (Test-WorkflowUpdatePathAllowed -Path '.agents/skills/grill-me/SKILL.md' -ManagedPathSpecs $forkPaths) }
        }
        @($result | Where-Object { $_.path -ne 'fork-owned' -and $_.allowed }).Count | Should -Be 0
        ($result | Where-Object path -EQ 'fork-owned').allowed | Should -BeTrue
    }

    It "replaces a managed workflow directory without deleting it first and restores the pre-copy tree after a later copy failure" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl workflow copy путь " + [guid]::NewGuid().ToString("N"))
        $lock = $null
        try {
            $projectRoot = Join-Path $tempRoot "project"
            $sourceRoot = Join-Path $tempRoot "source"
            New-Item -ItemType Directory -Force -Path @(
                (Join-Path $projectRoot ".agents\skills\itl-remote-runner\scripts"),
                (Join-Path $projectRoot ".agents\skills\itl-performance"),
                (Join-Path $sourceRoot ".agents\skills\itl-remote-runner\scripts"),
                (Join-Path $sourceRoot ".agents\skills\itl-performance")
            ) | Out-Null
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\SKILL.md") -Encoding UTF8 -Value "original-skill"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\scripts\keep.ps1") -Encoding UTF8 -Value "original-script"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-performance\SKILL.md") -Encoding UTF8 -Value "original-performance"
            Set-Content -LiteralPath (Join-Path $sourceRoot ".agents\skills\itl-remote-runner\SKILL.md") -Encoding UTF8 -Value "new-skill"
            Set-Content -LiteralPath (Join-Path $sourceRoot ".agents\skills\itl-remote-runner\scripts\keep.ps1") -Encoding UTF8 -Value "new-script"
            Set-Content -LiteralPath (Join-Path $sourceRoot ".agents\skills\itl-performance\SKILL.md") -Encoding UTF8 -Value "new-performance"

            . $HelperPath -ProjectRoot $projectRoot -Action help *> $null
            Copy-WorkflowManagedDirectory -SourceRoot $sourceRoot -RelativePath ".agents\skills\itl-remote-runner"
            (Get-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\SKILL.md") -Encoding UTF8 -Raw).Trim() | Should -Be "new-skill"
            (Get-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\scripts\keep.ps1") -Encoding UTF8 -Raw).Trim() | Should -Be "new-script"
            @(Get-ChildItem -LiteralPath (Join-Path $projectRoot ".agent-1c\tmp") -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "workflow-copy-*" }).Count | Should -Be 0

            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\SKILL.md") -Encoding UTF8 -Value "original-skill"
            Set-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-performance\SKILL.md") -Encoding UTF8 -Value "original-performance"
            $snapshot = New-WorkflowUpdateRollbackSnapshot -RelativePaths @(".agents\skills\itl-remote-runner", ".agents\skills\itl-performance")
            $copyError = ""
            try {
                $lock = [IO.File]::Open((Join-Path $projectRoot ".agents\skills\itl-performance\SKILL.md"), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
                Copy-WorkflowManagedDirectory -SourceRoot $sourceRoot -RelativePath ".agents\skills\itl-remote-runner"
                Copy-WorkflowManagedDirectory -SourceRoot $sourceRoot -RelativePath ".agents\skills\itl-performance"
            } catch {
                $copyError = $_.Exception.Message
                if ($null -ne $lock) {
                    $lock.Dispose()
                    $lock = $null
                }
                Restore-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
            } finally {
                Remove-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
            }
            $copyError | Should -Not -BeNullOrEmpty
            (Get-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-remote-runner\SKILL.md") -Encoding UTF8 -Raw).Trim() | Should -Be "original-skill"
            (Get-Content -LiteralPath (Join-Path $projectRoot ".agents\skills\itl-performance\SKILL.md") -Encoding UTF8 -Raw).Trim() | Should -Be "original-performance"
        } finally {
            if ($null -ne $lock) { $lock.Dispose() }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "documents long external shell timeout for ITL lifecycle commands" {
        $instructionPaths = @(
            ".agents\skills\1c-workflow-fast\SKILL.md",
            ".agents\skills\1c-workflow\SKILL.md"
        ) | ForEach-Object { Join-Path $RepoRoot $_ }

        # The always-on rules route to the owners instead of repeating them.
        $alwaysOnRules = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\USER-RULES.append.md")
        $alwaysOnRules | Should -Match 'Long actions follow the timeout or background rule of the generated command or `1c-workflow-fast`'
        $alwaysOnRules | Should -Not -Match 'timeout_ms'

        foreach ($path in $instructionPaths) {
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Match "timeout_ms\s*>=\s*3900000"
            $text | Should -Match 'Do not use\s+`?120000 ms'
            $text | Should -Match "1C Designer/Enterprise"
            $text | Should -Match "LoadConfigFromFiles.*UpdateDBCfg"
            $text | Should -Match "status.*help.*do not|status`/help.*do not"
        }

        foreach ($path in @(
            ".agents\skills\1c-workflow-fast\SKILL.md",
            ".agents\skills\1c-workflow\SKILL.md"
        ) | ForEach-Object { Join-Path $RepoRoot $_ }) {
            # A client whose foreground shell timeout is capped below the action
            # limit waits for its own background completion instead.
            (Get-Content -Encoding UTF8 -Raw $path) | Should -Match 'Claude Code.*run_in_background: true'
        }

        # Long command templates carry one marker; the renderer owns the
        # client-specific wording, so no template repeats a timeout rule.
        $templateRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates"
        $longTemplates = @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template" |
            Where-Object { (Get-Content -Encoding UTF8 -Raw $_.FullName) -match '<!-- ITL_LONG_RUN' })
        $longTemplateNames = [string[]]@($longTemplates.Name)
        [Array]::Sort($longTemplateNames, [StringComparer]::Ordinal)
        # The renderer's limit table owns which commands are long; derive the marker
        # set from it instead of keeping a second copy of the list here.
        $adapterTokens = $null; $adapterErrors = $null
        $adapterAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.client-adapters.ps1"), [ref]$adapterTokens, [ref]$adapterErrors)
        @($adapterErrors).Count | Should -Be 0
        $longRunLimits = & {
            foreach ($name in @('Get-ItlRoutineLongCommandNames', 'Get-ItlLongRunCommandLimits')) {
                . ([scriptblock]::Create(($adapterAst.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name }, $true)).Extent.Text))
            }
            Get-ItlLongRunCommandLimits
        }
        $templateNames = @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template" | ForEach-Object { $_.Name })
        $expectedLongTemplates = [string[]]@($longRunLimits.Keys | ForEach-Object { "$_.template" } | Where-Object { $_ -in $templateNames } | Sort-Object -Unique)
        [Array]::Sort($expectedLongTemplates, [StringComparer]::Ordinal)
        $expectedLongTemplates.Count | Should -BeGreaterThan 0
        $ownLimitTemplates = @($longTemplates | Where-Object { (Get-Content -Encoding UTF8 -Raw $_.FullName) -match '(?m)^<!-- ITL_LONG_RUN limit=[1-9]\d{0,5} -->\r?$' } | ForEach-Object Name)
        @($longTemplateNames | Where-Object { $_ -notin $ownLimitTemplates }) | Should -Be @($expectedLongTemplates)
        # An installed project is updated by its previous helper, which renders these
        # templates after the new files are in place. It throws unless the plain marker
        # appears in exactly the commands it knows (develop 98aa3176 and earlier), and the
        # finished update is then reported as failed. Never extend this list: a new
        # long command carries its own limit.
        $previousReleaseLongCommands = @('itl-check', 'itl-fork-branch', 'itl-lock-objects', 'itl-new-config-branch', 'itl-new-extension-branch',
            'itl-refresh', 'itl-refresh-all', 'itl-refresh-lite', 'itl-repository-commit-auto', 'itl-repository-commit-review', 'itl-reset-branch',
            'itl-result', 'itl-sync-branches', 'itl-sync-master', 'itl-update-workflow', 'itl-verify-fix')
        $plainMarkerCommands = @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template" |
            Where-Object { (Get-Content -Encoding UTF8 -Raw $_.FullName) -match '(?m)^<!-- ITL_LONG_RUN -->(?=\r?$)' } |
            ForEach-Object { $_.Name -replace '\.md\.template$', '' } | Sort-Object)
        $plainMarkerCommands | Should -Be $previousReleaseLongCommands -Because 'the helper of an earlier release finishes the update with these templates'
        foreach ($template in @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template")) {
            $text = Get-Content -Encoding UTF8 -Raw $template.FullName
            $text | Should -Not -Match "timeout_ms" -Because $template.Name
            ([regex]::Matches($text, '<!-- ITL_LONG_RUN')).Count | Should -BeLessOrEqual 1
        }

        $renderRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-long-run-render-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path (Join-Path $renderRoot ".agent-1c") | Out-Null
        Set-Content -LiteralPath (Join-Path $renderRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
        $rendered = & {
            . $HelperPath -ProjectRoot $renderRoot -Action help *> $null
            $result = @{}
            foreach ($client in @((Get-ItlClientAdapterRegistry).Keys)) {
                foreach ($template in $longTemplates) {
                    $name = $template.Name.Substring(0, $template.Name.Length - ".template".Length)
                    $result["$client|$name"] = Convert-ItlCommandForClient -Text (Read-Utf8Text -Path $template.FullName) -Client $client -FileName $name
                }
            }
            $result
        }
        Remove-Item -LiteralPath $renderRoot -Recurse -Force -ErrorAction SilentlyContinue
        $rendered.Count | Should -Be (12 * $longTemplates.Count)
        foreach ($key in $rendered.Keys) {
            $client, $name = $key -split '\|', 2
            $text = $rendered[$key]
            if ($client -eq "opencode" -and $name -in @("itl-new-config-branch.md", "itl-new-extension-branch.md")) {
                $text | Should -Not -Match "ITL_LONG_RUN"
                continue
            }
            $text | Should -Not -Match "ITL_LONG_RUN" -Because $key
            $text | Should -Match "1C Designer/Enterprise" -Because $key
            $text | Should -Match "LoadConfigFromFiles.*UpdateDBCfg" -Because $key
            if ($client -eq "claude-code") {
                $text | Should -Match 'run_in_background: true' -Because $key
                $text | Should -Match 'completion notification' -Because $key
                $text | Should -Not -Match 'timeout_ms' -Because $key
            } else {
                # Repository transfer commands capture the source infobase into master like sync-master.
                $minimum = if ($name -in @("itl-sync-master.md", "itl-repository-commit-review.md", "itl-repository-commit-auto.md", "itl-finish.md")) { "14700000" } else { "3900000" }
                $text | Should -Match ("timeout_ms\s*>=\s*" + $minimum) -Because $key
                $text | Should -Match 'Do not use\s+`?120000 ms' -Because $key
                $text | Should -Not -Match 'run_in_background' -Because $key
            }
        }

        $shortTemplatePaths = @(
            ".agents\skills\1c-workflow\kilo-command-templates\common\itl.md.template",
            ".agents\skills\1c-workflow\kilo-command-templates\common\itl-status.md.template"
        ) | ForEach-Object { Join-Path $RepoRoot $_ }

        foreach ($path in $shortTemplatePaths) {
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Not -Match "timeout_ms\s*>=\s*3900000"
        }

        $HelperText | Should -Match "Long lifecycle actions may run 1C Designer/Enterprise"
        $HelperText | Should -Match "agent shell timeout_ms must be >= 3900000"
    }

    It "keeps helper path validation inside the monitored launcher" {
        $LauncherText | Should -Match "Helper script was not found"
        $LauncherText | Should -Match ([regex]::Escape('Test-Path -LiteralPath $helperFull'))
        $LauncherText | Should -Match '\$MaxWaitSeconds\s*=\s*\$null'
        (Get-Content -Encoding UTF8 -Raw $InstallerPath) | Should -Match '\$InitMaxWaitSeconds\s*=\s*\$null'
    }

    It "warns clearly when source repository sync is disabled" {
        $HelperText | Should -Match "WARNING: no repository update was performed; master dump uses current source infobase state"
    }

    It "warns when the interactive init wizard is run without monitoring" {
        $HelperText | Should -Match "direct init-project wizard is not monitored"
        $HelperText | Should -Match "scripts/run-agent-1c-window.ps1"
        $HelperText | Should -Match "Use the direct wizard only for manual debugging"
    }

    It "uses Russian init wizard prompts and fixed init defaults" {
        $russianPromptBase64 = @(
            "0JjQvdC40YbQuNCw0LvQuNC30LjRgNC+0LLQsNGC0YwgMUMg0L/RgNC+0LXQutGCINCyINGN0YLQvtC5INC/0LDQv9C60LU/",
            "0JLRi9Cx0LXRgNC40YLQtSDQvdC+0LzQtdGAINC/0LvQsNGC0YTQvtGA0LzRiyDQuNC70Lgg0LLQstC10LTQuNGC0LUg0L/QvtC70L3Ri9C5INC/0YPRgtGMINC6IDFjdjguZXhl",
            "0J/QvtC70L3Ri9C5INC/0YPRgtGMINC6IDFjdjguZXhl",
            "0KLQuNC/INC40YHRhdC+0LTQvdC+0Lkg0LjQvdGE0L7RgNC80LDRhtC40L7QvdC90L7QuSDQsdCw0LfRizogZmlsZSDQuNC70Lggc2VydmVyIFtmaWxlXQ==",
            "0JjRgdGF0L7QtNC90LDRjyDQuNC90YTQvtGA0LzQsNGG0LjQvtC90L3QsNGPINCx0LDQt9CwINC/0L7QtNC60LvRjtGH0LXQvdCwINC6INGF0YDQsNC90LjQu9C40YnRgyDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggMUM/",
            "0JjQvNGPINGB0LXRgNCy0LXRgNCwIDFD",
            "0JjQvNGPINC40YHRhdC+0LTQvdC+0Lkg0LjQvdGE0L7RgNC80LDRhtC40L7QvdC90L7QuSDQsdCw0LfRiw==",
            "0JrQsNGC0LDQu9C+0LMg0LjRgdGF0L7QtNC90L7QuSDRhNCw0LnQu9C+0LLQvtC5INC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30Ys=",
            "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4sINC10YHQu9C4INC90LUg0LjRgdC/0L7Qu9GM0LfRg9C10YLRgdGPKQ==",
            "0J/QsNGA0L7Qu9GMINC40L3RhNC+0YDQvNCw0YbQuNC+0L3QvdC+0Lkg0LHQsNC30YsgKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk=",
            "0J/Rg9GC0Ywg0Log0YXRgNCw0L3QuNC70LjRidGDINC60L7QvdGE0LjQs9GD0YDQsNGG0LjQuA==",
            "0J/QvtC70YzQt9C+0LLQsNGC0LXQu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40Lg=",
            "0J/QsNGA0L7Qu9GMINGF0YDQsNC90LjQu9C40YnQsCDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggKNC/0YPRgdGC0L4g0LjQu9C4ICctJyDQtdGB0LvQuCDQvdC1INC40YHQv9C+0LvRjNC30YPQtdGC0YHRjyk=",
            "0JLRi9Cx0LXRgNC40YLQtSDQsNCz0LXQvdGC0YHQutC40LUg0LrQu9C40LXQvdGC0Ysg0LTQu9GPINC/0YDQvtC10LrRgtCwOg==",
            "0JrQu9C40LXQvdGCINCw0LPQtdC90YLQsA==",
            "0J3QtdCy0LXRgNC90YvQuSDQstGL0LHQvtGALiDQktCy0LXQtNC40YLQtSDQvdC+0LzQtdGA0LAg0LjQu9C4INC40LzQtdC90LAg0LjQtyDRgdC/0LjRgdC60LA6IA==",
            "0J/RgNC+0LTQvtC70LbQuNGC0Ywg0YEg0Y3RgtC40LzQuCDQt9C90LDRh9C10L3QuNGP0LzQuD8g0J7RgtCy0LXRgtGM0YLQtSDQvdC10YIsINGH0YLQvtCx0Ysg0LfQsNC/0L7Qu9C90LjRgtGMINC/0LDRgNCw0LzQtdGC0YDRiyDQt9Cw0L3QvtCy0L4u",
            "0JfQsNC/0L7Qu9C90LjRgtC1INC/0LDRgNCw0LzQtdGC0YDRiyDQt9Cw0L3QvtCy0L4u",
            "0J/QvtC70L3Ri9C5INC/0YPRgtGMINC6IHdlYmluc3QuZXhl",
            "0JrQsNGC0LDQu9C+0LMg0L/Rg9Cx0LvQuNC60LDRhtC40Lk=",
            "0JHQsNC30L7QstGL0LkgVVJMINC/0YPQsdC70LjQutCw0YbQuNC5",
            "0KLQuNC/IHdlYmluc3Q=",
            "0J3QtdC+0LHRj9C30LDRgtC10LvRjNC90YvQuSDQv9GD0YLRjCDQuiDQutC+0L3RhNC40LPRg9GA0LDRhtC40LggQXBhY2hlL2h0dHBkLCDQv9GD0YHRgtC+INC10YHQu9C4INC90LUg0L3Rg9C20LXQvQ=="
        )

        foreach ($promptBase64 in $russianPromptBase64) {
            [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($promptBase64)) | Should -Not -BeNullOrEmpty
            $HelperText | Should -Match ([regex]::Escape($promptBase64))
        }

        $oldPromptSnippets = @(
            'Read-InitYesNo -Prompt "Initialize the 1C project in this folder?"',
            'Read-Host "Choose platform number or enter full path to 1cv8.exe"',
            'Read-InitRequired "Full path to 1cv8.exe"',
            'Read-Host "Source infobase kind: file or server [file]"',
            'Read-InitYesNo -Prompt "Is the source infobase connected to 1C configuration repository?"',
            'Read-InitYesNo -Prompt "Configure vibecoding1c MCP now? Answer no to do it later through a normal agent request or helper action."',
            'Read-InitYesNo -Prompt "Continue with these values?"',
            'Read-WebPublicationValue -Prompt "Full path to webinst.exe"',
            'Read-WebPublicationValue -Prompt "Publication root directory"',
            'Read-WebPublicationValue -Prompt "Publication URL base"'
        )
        foreach ($snippet in $oldPromptSnippets) {
            $HelperText | Should -Not -Match ([regex]::Escape($snippet))
        }

        $HelperText | Should -Match ([regex]::Escape("IFvQlC/QvV0="))
        $HelperText | Should -Match ([regex]::Escape("IFvQtC/QnV0="))
        $HelperText | Should -Not -Match 'function Read-InitDependencyMode'
        $HelperText | Should -Not -Match 'answers\.dependencyMode\s*=\s*Read-InitDependencyMode'
        $HelperText | Should -Match 'answers\.dependencyMode\s*=\s*"workflow"'
        $HelperText | Should -Match 'vibecoding1cMcpSetupDuringInit\s*=\s*\$true'
        $HelperText | Should -Not -Match 'answers\.webPublishByDefault\s*=\s*Read-InitYesNo'
        $HelperText | Should -Match 'webPublishByDefault\s*=\s*\$false'
        $HelperText | Should -Match 'Get-EnvValue\s+-Name\s+"VIBECODING1C_MCP_SETUP_DURING_INIT"\s+-Default\s+\$true\)\s+-Default\s+\$true'

        $initBlock = [regex]::Match($HelperText, '(?ms)function Initialize-Project\s*\{.*?^function Sync-Master\s*\{').Value
        $initBlock | Should -Not -BeNullOrEmpty
        $initBlock | Should -Match '\$allowInteractiveInitPrompts\s*=\s*\$InitMode -eq "wizard" -or \(\$InitMode -eq "resume" -and -not \$interactiveQuestionsWereCompleted\)'
        $initBlock | Should -Match 'Prepare-Vibecoding1cMcpSelectionForInit\s+-AllowPrompt:\$allowInteractiveInitPrompts'
        $initBlock | Should -Match 'Setup-Vibecoding1cMcp\s+-AllowPrompt:\$false'
        $initBlock.IndexOf('Initialize-SourceInfoBaseUnsafeActionProtection') | Should -BeLessThan $initBlock.IndexOf('Prepare-Vibecoding1cMcpSelectionForInit')
        $initBlock.IndexOf('Prepare-Vibecoding1cMcpSelectionForInit') | Should -BeLessThan $initBlock.IndexOf('Install-RoctupMcp')
        $initBlock.IndexOf('0JLRgdC1INCy0L7Qv9GA0L7RgdGLINC40L3QuNGG0LjQsNC70LjQt9Cw0YbQuNC4') | Should -BeLessThan $initBlock.IndexOf('Complete-InitProjectSettingsPreparation')
        $initBlock.IndexOf('Complete-InitProjectSettingsPreparation') | Should -BeLessThan $initBlock.IndexOf('Check-Tools -StopOnMissing')
        $initBlock | Should -Match 'Set-RunStage\s+-Stage\s+"init\.runtime-check-tools"'
    }

    It "keeps legacy pre-runtime tool failures eligible for resumed MCP prompts" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            [pscustomobject]@{
                legacyCheckWasInteractive = Test-InitStageAtLeast -Stage "init.check-tools" -Expected "init.interactive-complete"
                runtimeCheckWasInteractive = Test-InitStageAtLeast -Stage "init.runtime-check-tools" -Expected "init.interactive-complete"
            }
        }

        $result.legacyCheckWasInteractive | Should -BeFalse
        $result.runtimeCheckWasInteractive | Should -BeTrue
    }

    It "passes an explicit head-agent model profile without asking or inferring it from the client" {
        $installer = Get-Content -LiteralPath $InstallerPath -Raw -Encoding UTF8
        $entrypoint = Get-Content -LiteralPath $HelperPath -Raw -Encoding UTF8
        foreach ($scriptPath in $InstallerPath,$HelperPath) {
            $modelParameter = (Get-Command -Name $scriptPath -CommandType ExternalScript).Parameters['AgentModel']
            $modelParameter.ParameterType | Should -Be ([string])
            $modelSet = @($modelParameter.Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] })
            $modelSet.Count | Should -Be 1
            @($modelSet[0].ValidValues) | Should -Be @('', 'opus5', 'sonnet5', 'fable5', 'gpt56', 'gpt6', 'off')
        }
        $installer | Should -Match '\$initArgs \+= @\("-AgentModel", \$AgentModel\)'
        $entrypoint | Should -Match 'Add-Agent1cReexecArgument -Arguments \$arguments -Name "AgentModel" -Value \$AgentModel'
        $HelperText | Should -Match 'agentModel = \$AgentModel\.Trim\(\)\.ToLowerInvariant\(\)'
        $HelperText | Should -Not -Match 'Read-Host[^\r\n]*AgentModel|Read-Init[^\r\n]*AgentModel'

        $validation = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $base = [pscustomobject]@{
                agentTarget = "codex"; platformPath = "C:\1cv8.exe"; baseConfigurationVersion = "PM5"; infoBaseKind = "file"; sourceUsesRepository = $false
                sourceInfoBasePath = "C:\base"; sourceServerName = ""; sourceInfoBaseName = ""; ibUser = ""; ibPassword = ""; repositoryPath = ""; repositoryUser = ""; repositoryPassword = ""
                webPublishByDefault = $false; webPublishAuto = $false; dependencyMode = "fresh"; sourceInfoBaseUnsafeActionProtectionMode = "confirmed"; vibecoding1cMcpSetupDuringInit = $true; installVanessaIfMissing = $false
            }
            $valid = $base | Select-Object *
            $valid | Add-Member -NotePropertyName agentModel -NotePropertyValue "gpt56"
            Assert-InitAnswers -Answers $valid
            foreach ($profile in 'opus5','sonnet5','fable5','gpt6','off','') {
                $valid.agentModel = $profile
                Assert-InitAnswers -Answers $valid
            }
            $invalid = $base | Select-Object *
            $invalid | Add-Member -NotePropertyName agentModel -NotePropertyValue "codex"
            try { Assert-InitAnswers -Answers $invalid; "unexpected" } catch { $_.Exception.Message }
        }
        $validation | Should -Match 'agentModel\(opus5\|sonnet5\|fable5\|gpt56\|gpt6\|off\|empty\)'
    }

    It "restarts init wizard answers when the summary is rejected" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null

            $script:InitWizardRootConfirmations = 0
            $script:InitWizardAnswerReads = 0
            $script:InitWizardSummaryPaths = @()
            $script:InitWizardAnswerConfirmations = 0

            function Test-InteractiveInputAvailable {
                return $true
            }

            function Confirm-InitWizardProjectRoot {
                $script:InitWizardRootConfirmations++
            }

            function Read-InitWizardAnswersOnce {
                $script:InitWizardAnswerReads++
                return [pscustomobject]@{
                    platformPath = "platform-$script:InitWizardAnswerReads"
                    baseConfigurationVersion = "PM5"
                    infoBaseKind = "file"
                    sourceUsesRepository = $false
                    sourceInfoBasePath = "C:\bases\source-$script:InitWizardAnswerReads"
                    ibUser = ""
                    ibPassword = ""
                    repositoryPath = ""
                    repositoryUser = ""
                    repositoryPassword = ""
                    webPublishByDefault = $false
                    webPublishAuto = $false
                    dependencyMode = "fresh"
                    agentTarget = "codex"
                    vibecoding1cMcpSetupDuringInit = $true
                }
            }

            function Write-InitWizardAnswersSummary {
                param([object]$Answers)

                $script:InitWizardSummaryPaths += $Answers.platformPath
            }

            function Confirm-InitWizardAnswers {
                $script:InitWizardAnswerConfirmations++
                return ($script:InitWizardAnswerConfirmations -ge 2)
            }

            $answers = Read-InitAnswersFromWizard 6>$null
            [pscustomobject]@{
                rootConfirmations = $script:InitWizardRootConfirmations
                answerReads = $script:InitWizardAnswerReads
                summaryPaths = ($script:InitWizardSummaryPaths -join "|")
                answerConfirmations = $script:InitWizardAnswerConfirmations
                platformPath = $answers.platformPath
                sourceInfoBasePath = $answers.sourceInfoBasePath
            }
        }

        $result.rootConfirmations | Should -Be 1
        $result.answerReads | Should -Be 2
        $result.summaryPaths | Should -Be "platform-1|platform-2"
        $result.answerConfirmations | Should -Be 2
        $result.platformPath | Should -Be "platform-2"
        $result.sourceInfoBasePath | Should -Be "C:\bases\source-2"
    }

    It "treats an explicit init root refusal as terminal cancellation" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-init-cancel-" + [guid]::NewGuid().ToString("N"))
        $statusPath = Join-Path $tempRoot "status.json"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $Action = "init-project"
                $RunStatusPath = $statusPath
                $script:CancelledStage = ""
                $script:CancelledDetail = ""

                function Read-InitYesNo { return $false }
                function Set-RunStage {
                    param([string]$Stage, [string]$Detail)
                    $script:CancelledStage = $Stage
                    $script:CancelledDetail = $Detail
                }

                $message = ""
                try { Confirm-InitWizardProjectRoot 6>$null } catch { $message = $_.Exception.Message }
                $script:RunStage = $script:CancelledStage
                $script:RunStageDetail = $script:CancelledDetail
                Write-RunStatus -Status "cancelled" -ExitCode 2 -ErrorMessage $message
                [pscustomobject]@{
                    marked = [bool]$script:InitCancelledByDeveloper
                    stage = $script:CancelledStage
                    message = $message
                }
            }

            $status = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $result.marked | Should -Be $true
            $result.stage | Should -Be "init.cancelled"
            $result.message | Should -Be "Init canceled by developer."
            $status.status | Should -Be "cancelled"
            [int]$status.exitCode | Should -Be 2
            $LauncherText | Should -Match '@\("succeeded", "failed", "cancelled"\)'
            $LauncherText | Should -Match "Do not restart it unless the developer explicitly requests initialization again"
            $HelperText | Should -Match 'Write-RunStatus -Status "cancelled" -ExitCode 2'
            $entrypointText = Get-Content -LiteralPath $HelperPath -Raw -Encoding UTF8
            $earlyConfirmation = $entrypointText.IndexOf('Confirm-InitWizardProjectRoot')
            $lifecycleMutation = $entrypointText.IndexOf('Enter-Agent1cLifecycleOperation')
            $earlyConfirmation | Should -BeGreaterOrEqual 0
            $earlyConfirmation | Should -BeLessThan $lifecycleMutation
            $HelperText | Should -Match 'if \(-not \$script:InitWizardProjectRootConfirmed\)'
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "stores exactly five reusable file-infobase connection values and skips covered prompts" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-source-credentials-" + [guid]::NewGuid().ToString("N"))
        $sourceRoot = Join-Path $tempRoot "source-base"

        try {
            New-Item -ItemType Directory -Force -Path $sourceRoot | Out-Null
            Set-Content -LiteralPath (Join-Path $sourceRoot "1Cv8.1CD") -Encoding ASCII -Value "fixture"

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $savedPath = Save-SourceInfoBaseConnectionSettings -InfoBasePath $sourceRoot -Answers ([pscustomobject]@{
                    sourceUsesRepository = $true
                    ibUser = "ib-user"
                    ibPassword = "ib-password"
                    repositoryPath = "tcp://repository"
                    repositoryUser = "repo-user"
                    repositoryPassword = "repo-password"
                })
                $json = Get-Content -LiteralPath $savedPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $script:ReuseRequiredPrompts = 0
                $script:ReuseOptionalPrompts = 0
                $script:ReuseYesNoPrompts = 0

                function Read-InitRequired {
                    $script:ReuseRequiredPrompts++
                    return $sourceRoot
                }
                function Read-InitOptional {
                    $script:ReuseOptionalPrompts++
                    throw "A covered optional prompt was shown."
                }
                function Read-InitYesNo {
                    $script:ReuseYesNoPrompts++
                    return $true
                }

                $reused = Read-InitWizardFileInfoBaseAnswers 6>$null
                [pscustomobject]@{
                    path = $savedPath
                    names = (@($json.PSObject.Properties.Name) -join "|")
                    requiredPrompts = $script:ReuseRequiredPrompts
                    optionalPrompts = $script:ReuseOptionalPrompts
                    yesNoPrompts = $script:ReuseYesNoPrompts
                    sourceUsesRepository = [bool]$reused.sourceUsesRepository
                    ibUser = $reused.ibUser
                    ibPassword = $reused.ibPassword
                    repositoryPath = $reused.repositoryPath
                    repositoryUser = $reused.repositoryUser
                    repositoryPassword = $reused.repositoryPassword
                    saveAgain = [bool]$reused.saveSourceConnectionSettings
                }
            }

            (Split-Path -Leaf $result.path) | Should -Be ".itl-source-credentials.json"
            $result.names | Should -Be "ibUser|ibPassword|repositoryPath|repositoryUser|repositoryPassword"
            $result.requiredPrompts | Should -Be 1
            $result.optionalPrompts | Should -Be 0
            $result.yesNoPrompts | Should -Be 1
            $result.sourceUsesRepository | Should -Be $true
            $result.ibUser | Should -Be "ib-user"
            $result.ibPassword | Should -Be "ib-password"
            $result.repositoryPath | Should -Be "tcp://repository"
            $result.repositoryUser | Should -Be "repo-user"
            $result.repositoryPassword | Should -Be "repo-password"
            $result.saveAgain | Should -Be $false
            $fileWizardBlock = [regex]::Match($HelperText, '(?ms)function Read-InitWizardFileInfoBaseAnswers\s*\{.*?^function Read-InitWizardAnswersOnce\s*\{').Value
            $fileWizardBlock | Should -Not -BeNullOrEmpty
            $fileWizardBlock | Should -Match 'saveSourceConnectionSettings\s*=\s*Read-InitYesNo[\s\S]*-Default\s+\$true'
            $fileWizardBlock | Should -Match '\$null -ne \$saved -and \(Read-InitYesNo[\s\S]*-Default\s+\$true'
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "opens the external launcher window for users and keeps every test launch hidden" {
        # Recorded 2026-11-11: each test launch of the launcher showed a Windows Terminal
        # window during Targeted, because its external window is Normal for the user.
        $LauncherText | Should -Match '(?m)^\$WindowStyle = "Normal"'
        $LauncherText | Should -Match ([regex]::Escape('if ($env:ITL_AGENT_WINDOW_STYLE -in @("Normal", "Minimized", "Hidden")) { $WindowStyle = $env:ITL_AGENT_WINDOW_STYLE }'))
        # The gate hides the launcher windows that Develop and Release stands open.
        [IO.File]::ReadAllText((Join-Path $RepoRoot 'scripts\check.ps1')) | Should -Match '(?m)^\$env:ITL_AGENT_WINDOW_STYLE = "Hidden"'
        $LauncherText | Should -Match '-WindowStyle \$WindowStyle `'
        $LauncherText | Should -Match '"Normal", "Minimized", "Hidden"'
        $launches = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $RepoRoot 'tests\pester') -Filter '*.ps1') {
            $text = [IO.File]::ReadAllText($file.FullName)
            foreach ($match in [regex]::Matches($text, '-File"?,? \$LauncherPath(?<rest>[^\r\n]{0,40})')) {
                [pscustomobject]@{ file = $file.Name; rest = $match.Groups['rest'].Value }
            }
        }
        @($launches).Count | Should -BeGreaterThan 0
        foreach ($launch in $launches) {
            $launch.rest | Should -Match '^,? "?-WindowStyle"?,? "?Hidden"?' -Because "$($launch.file) launches the external window launcher"
        }
    }

    It "passes terminal cancelled status through the monitored launcher without recovery" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-launcher-cancel-" + [guid]::NewGuid().ToString("N"))
        $fakeHelperPath = Join-Path $tempRoot "fake-cancel-helper.ps1"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath $fakeHelperPath -Encoding UTF8 -Value @'
param(
    [string]$ProjectRoot,
    [string]$RunStatusPath,
    [string]$RunLogPath,
    [string]$Action,
    [string]$InitMode,
    [int]$LauncherPid
)
$now = (Get-Date).ToString("o")
$status = [ordered]@{
    schemaVersion = 1
    status = "cancelled"
    action = $Action
    projectRoot = $ProjectRoot
    pid = $PID
    launcherPid = $LauncherPid
    startedAt = $now
    updatedAt = $now
    finishedAt = $now
    exitCode = 2
    errorMessage = "Init canceled by developer."
    stage = "init.cancelled"
}
[IO.File]::WriteAllText($RunStatusPath, (($status | ConvertTo-Json) + [Environment]::NewLine), (New-Object Text.UTF8Encoding $false))
exit 2
'@

            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot, "-HelperPath", $fakeHelperPath,
                "-PollIntervalMilliseconds", "50", "-MaxWaitSeconds", "10", "--",
                "-Action", "init-project", "-InitMode", "wizard"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru

            $process.ExitCode | Should -Be 2
            (Test-Path -LiteralPath (Join-Path $tempRoot ".agent-1c") -ErrorAction SilentlyContinue) | Should -Be $false
            $launcherOutput = Get-Content -LiteralPath $stdoutPath -Raw -Encoding UTF8
            $launcherOutput | Should -Match "Do not restart it unless the developer explicitly requests initialization again"
            $launcherOutput | Should -Match "Removed artifacts from the cancelled monitored run"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "restores pre-bootstrap managed paths when wizard initialization is cancelled" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-bootstrap-cancel-rollback-" + [guid]::NewGuid().ToString("N"))
        $sourceRoot = Join-Path $tempRoot "source"
        $targetParent = Join-Path ([Environment]::GetFolderPath("UserProfile")) "W"
        $targetRoot = Join-Path $targetParent ("c" + [guid]::NewGuid().ToString("N").Substring(0, 6))

        try {
            New-Item -ItemType Directory -Force -Path $sourceRoot, (Join-Path $targetRoot ".agents\skills\1c-workflow") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents") -Destination $sourceRoot -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination $sourceRoot -Recurse -Force
            New-Item -ItemType Directory -Force -Path (Join-Path $sourceRoot "docs") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "docs\itl-workflow") -Destination (Join-Path $sourceRoot "docs\itl-workflow") -Recurse -Force
            foreach ($name in @("install-agent-1c-workflow.ps1", "AGENT-INSTALL.md")) {
                Copy-Item -LiteralPath (Join-Path $RepoRoot $name) -Destination (Join-Path $sourceRoot $name) -Force
            }
            Set-Content -LiteralPath (Join-Path $sourceRoot ".agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1") -Encoding UTF8 -Value "exit 2"

            Set-Content -LiteralPath (Join-Path $targetRoot "README.md") -Encoding UTF8 -Value "project-owned"
            Set-Content -LiteralPath (Join-Path $targetRoot "AGENT-INSTALL.md") -Encoding UTF8 -Value "original managed file"
            Set-Content -LiteralPath (Join-Path $targetRoot ".agents\skills\1c-workflow\user-sentinel.txt") -Encoding UTF8 -Value "original managed directory"

            & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sourceRoot "install-agent-1c-workflow.ps1") `
                -ProjectRoot $targetRoot `
                -SourceRoot $sourceRoot `
                -InitMode wizard `
                -InitMaxWaitSeconds 10 `
                -SkipWorkflowSourceFreshnessCheck *> $null

            $LASTEXITCODE | Should -Be 2
            (Get-Content -LiteralPath (Join-Path $targetRoot "README.md") -Raw -Encoding UTF8).Trim() | Should -Be "project-owned"
            (Get-Content -LiteralPath (Join-Path $targetRoot "AGENT-INSTALL.md") -Raw -Encoding UTF8).Trim() | Should -Be "original managed file"
            (Get-Content -LiteralPath (Join-Path $targetRoot ".agents\skills\1c-workflow\user-sentinel.txt") -Raw -Encoding UTF8).Trim() | Should -Be "original managed directory"
            (Test-Path -LiteralPath (Join-Path $targetRoot ".agents\skills\1c-workflow\SKILL.md") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $targetRoot ".agents\skills\product-docs") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $targetRoot "templates") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $targetRoot "docs") -ErrorAction SilentlyContinue) | Should -Be $false
            (Test-Path -LiteralPath (Join-Path $targetRoot "install-agent-1c-workflow.ps1") -ErrorAction SilentlyContinue) | Should -Be $false
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $targetRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "uses fixed init defaults and accepts explicit locked as the workflow alias" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null

            $baseAnswers = [pscustomobject]@{
                platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                infoBaseKind = "file"
                sourceUsesRepository = $false
                sourceInfoBasePath = "C:\bases\source"
            }
            $defaulted = Normalize-InitAnswers -Answers $baseAnswers

            $explicitAnswers = [pscustomobject]@{
                platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                infoBaseKind = "file"
                sourceUsesRepository = $false
                sourceInfoBasePath = "C:\bases\source"
                dependencyMode = "locked"
                VIBECODING1C_MCP_SETUP_DURING_INIT = "false"
                WEB_PUBLISH_BY_DEFAULT = "true"
                WEB_PUBLISH_AUTO = "true"
            }
            $explicit = Normalize-InitAnswers -Answers $explicitAnswers

            [pscustomobject]@{
                defaulted = [bool]$defaulted.vibecoding1cMcpSetupDuringInit
                explicit = [bool]$explicit.vibecoding1cMcpSetupDuringInit
                defaultDependencyMode = [string]$defaulted.dependencyMode
                explicitDependencyMode = [string]$explicit.dependencyMode
                webPublishByDefault = [bool]$explicit.webPublishByDefault
                webPublishAuto = [bool]$explicit.webPublishAuto
            }
        }

        $result.defaulted | Should -BeTrue
        $result.explicit | Should -BeTrue
        $result.defaultDependencyMode | Should -Be "workflow"
        $result.explicitDependencyMode | Should -Be "workflow"
        $result.webPublishByDefault | Should -BeFalse
        $result.webPublishAuto | Should -BeFalse
    }

    It "requires and normalizes the source unsafe action protection init mode" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null

            $base = [pscustomobject]@{
                agentTarget = "codex"
                platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                infoBaseKind = "file"
                sourceUsesRepository = $false
                sourceInfoBasePath = "C:\bases\source"
                dependencyMode = "fresh"
            }
            $missing = Normalize-InitAnswers -Answers $base
            $missingMessage = ""
            try { Assert-InitAnswers -Answers $missing } catch { $missingMessage = $_.Exception.Message }

            $manual = Normalize-InitAnswers -Answers ([pscustomobject]@{
                agentTarget = "codex"
                platformPath = $base.platformPath
                infoBaseKind = "file"
                sourceUsesRepository = $false
                sourceInfoBasePath = $base.sourceInfoBasePath
                dependencyMode = "fresh"
                sourceInfoBaseUnsafeActionProtectionMode = "MANUAL-CONFIRM"
            })
            $invalidMessage = ""
            try { ConvertTo-SourceInfoBaseUnsafeActionProtectionMode "automatic" | Out-Null } catch { $invalidMessage = $_.Exception.Message }

            [pscustomobject]@{
                missingMessage = $missingMessage
                manual = $manual.sourceInfoBaseUnsafeActionProtectionMode
                invalidMessage = $invalidMessage
            }
        }

        $result.missingMessage | Should -Match "sourceInfoBaseUnsafeActionProtectionMode"
        $result.manual | Should -Be "manual-confirm"
        $result.invalidMessage | Should -Match "manual-confirm, defer, or confirmed"
        $HelperText | Should -Match 'sourceInfoBaseUnsafeActionProtectionMode\s*=\s*"manual-confirm"'
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\project.json")) | Should -Match '"sourceInfoBaseUnsafeActionProtectionMode"\s*:\s*"manual-confirm"'
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\dev.env.example")) | Should -Match "SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE=manual-confirm"
    }

    It "gives the configured source protection environment setting precedence over project json" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-source-protection-config-" + [guid]::NewGuid().ToString("N"))
        $oldMode = [Environment]::GetEnvironmentVariable("SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\project.json") -Destination (Join-Path $tempRoot ".agent-1c\project.json")
            [Environment]::SetEnvironmentVariable("SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE", "defer", "Process")
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $fromEnvironment = (New-ConfiguredInitAnswers).sourceInfoBaseUnsafeActionProtectionMode
                [Environment]::SetEnvironmentVariable("SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE", $null, "Process")
                $fromProject = (New-ConfiguredInitAnswers).sourceInfoBaseUnsafeActionProtectionMode
                [pscustomobject]@{ fromEnvironment = $fromEnvironment; fromProject = $fromProject }
            }
            $result.fromEnvironment | Should -Be "defer"
            $result.fromProject | Should -Be "manual-confirm"
        } finally {
            [Environment]::SetEnvironmentVariable("SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE", $oldMode, "Process")
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "normalizes and persists base configuration version init answers" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-base-configuration-version-" + [guid]::NewGuid().ToString("N"))
        $envNames = @(
            "PLATFORM_PATH",
            "INFOBASE_KIND",
            "SOURCE_USES_REPOSITORY",
            "SOURCE_INFOBASE_PATH",
            "SOURCE_SERVER_NAME",
            "SOURCE_INFOBASE_NAME",
            "IB_USER",
            "IB_PASSWORD",
            "REPOSITORY_PATH",
            "REPOSITORY_USER",
            "REPOSITORY_PASSWORD",
            "WEB_PUBLISH_BY_DEFAULT",
            "WEB_PUBLISH_AUTO",
            "DEPENDENCY_MODE",
            "VIBECODING1C_MCP_SETUP_DURING_INIT"
        )
        $savedEnv = @{}
        foreach ($name in $envNames) {
            $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, "Process")
        }

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null

                $baseAnswers = [pscustomobject]@{
                    platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                    infoBaseKind = "file"
                    sourceUsesRepository = $false
                    sourceInfoBasePath = "C:\bases\source"
                    dependencyMode = "fresh"
                    agentTarget = "codex"
                }
                $defaulted = Normalize-InitAnswers -Answers $baseAnswers

                $pm4Answers = [pscustomobject]@{
                    platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                    baseConfigurationVersion = "pm4"
                    infoBaseKind = "file"
                    sourceUsesRepository = $false
                    sourceInfoBasePath = "C:\bases\source"
                    dependencyMode = "fresh"
                    agentTarget = "codex"
                }
                $pm4 = Normalize-InitAnswers -Answers $pm4Answers

                $pm5Answers = [pscustomobject]@{
                    platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                    BASE_CONFIGURATION_VERSION = "PM5"
                    infoBaseKind = "file"
                    sourceUsesRepository = $false
                    sourceInfoBasePath = "C:\bases\source"
                    dependencyMode = "fresh"
                }
                $pm5 = Normalize-InitAnswers -Answers $pm5Answers

                $invalidMessage = ""
                try {
                    Normalize-InitAnswers -Answers ([pscustomobject]@{
                        platformPath = "C:\Program Files\1cv8\8.3.99.1\bin\1cv8.exe"
                        baseConfigurationVersion = "PM6"
                        infoBaseKind = "file"
                        sourceUsesRepository = $false
                        sourceInfoBasePath = "C:\bases\source"
                        dependencyMode = "fresh"
                        agentTarget = "codex"
                    }) | Out-Null
                } catch {
                    $invalidMessage = $_.Exception.Message
                }

                Save-InitAnswers -Answers $pm4
                Read-ProjectConfig

                [pscustomobject]@{
                    defaulted = $defaulted.baseConfigurationVersion
                    pm4 = $pm4.baseConfigurationVersion
                    pm5 = $pm5.baseConfigurationVersion
                    invalidMessage = $invalidMessage
                    persisted = [string](Get-ConfigValue -Path "baseConfigurationVersion" -Default "")
                    dotenvText = Read-Utf8Text -Path (Join-Path $script:ProjectRoot ".dev.env")
                }
            }

            $result.defaulted | Should -Be "PM5"
            $result.pm4 | Should -Be "PM4"
            $result.pm5 | Should -Be "PM5"
            $result.invalidMessage | Should -Match "Use PM4 or PM5"
            $result.persisted | Should -Be "PM4"
            $result.dotenvText | Should -Not -Match "BASE_CONFIGURATION_VERSION"
        } finally {
            foreach ($name in $envNames) {
                [Environment]::SetEnvironmentVariable($name, $savedEnv[$name], "Process")
            }
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "atomically writes run status on successful helper completion and transient reader contention" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-status-success-" + [guid]::NewGuid().ToString("N")); $statusPath = Join-Path $tempRoot "status.json"; $logPath = Join-Path $tempRoot "console.log"
        $markerPath = Join-Path $tempRoot "reader.locked"; $job = $null
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            & powershell -NoProfile -ExecutionPolicy Bypass -File $HelperPath -ProjectRoot $tempRoot -Action help -RunStatusPath $statusPath -RunLogPath $logPath *> $null
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $statusPath -PathType Leaf) | Should -Be $true
            $status = Get-Content -Encoding UTF8 -Raw $statusPath | ConvertFrom-Json
            $status.status | Should -Be "succeeded"
            $status.action | Should -Be "help"
            $status.projectRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRoot))
            [int]$status.exitCode | Should -Be 0
            $status.runLogPath | Should -Be ([System.IO.Path]::GetFullPath($logPath))
            $status.errorMessage | Should -Be ""
            $status.stage | Should -Not -BeNullOrEmpty
            [int]$status.lastProcessId | Should -Be 0
            [bool]$status.lastProcessTimedOut | Should -Be $false
            [int]$status.launcherPid | Should -Be 0
            [bool]$status.gitIndexLockPreExisted | Should -Be $false
            [string]$status.resumedFrom | Should -Be ""
            [string]$status.recoveryReason | Should -Be ""
            [string]$status.userReport | Should -Be ""
            $bytes = [System.IO.File]::ReadAllBytes($statusPath); ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) | Should -Be $false
            $job = Start-Job -ArgumentList $statusPath, $markerPath -ScriptBlock {
                param($Path, $Marker)
                $stream = [System.IO.File]::Open($Path, "Open", "Read", "None"); [System.IO.File]::WriteAllText($Marker, "locked")
                Start-Sleep -Milliseconds 350; $stream.Dispose()
            }
            $deadline = (Get-Date).AddSeconds(10); while (-not (Test-Path -LiteralPath $markerPath) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 25 }
            & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; Write-Utf8TextAtomic -Path $statusPath -Value '{"status":"succeeded"}' }
            (Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json).status | Should -Be "succeeded"
            @(Get-ChildItem -LiteralPath $tempRoot -File -Filter ".status.json.*.tmp*").Count | Should -Be 0
        } finally {
            if ($job) { Wait-Job -Job $job -Timeout 5 | Out-Null; Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "retries only the idempotent ai_rules fetch boundary" {
        (& { . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null; $script:fetchAttempts=0; function Invoke-GitAt { $script:fetchAttempts++; if($script:fetchAttempts -lt 3){throw 'transient'} }; function Start-Sleep {}; Invoke-ItlGitFetchWithRetry -Root $RepoRoot; $script:fetchAttempts }) | Should -Be 3
    }

    It "builds a safe initialization user report without reading secret settings" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            function Get-ItlActiveClient { return "kilocode" }
            function Get-PlatformPath { return "C:\fixture\1cv8.exe" }
            function Get-BaseConfigurationVersion { return "PM5" }
            function Get-InfoBaseKind { return "file" }
            function Get-SourceInfoBasePath { return "C:\fixture\source" }
            function Get-SourceUsesRepository { return $true }
            function Get-RepositoryPath { return "C:\fixture\repository" }
            function Get-DependencyMode { return "locked" }
            function Get-WebPublishByDefault { return $true }
            function Get-WebPublishAuto { return $false }
            function Get-ItlOnDemandMcpExecutablePath { return $PSCommandPath }
            function Get-Vibecoding1cMcpStatusSummary {
                return [pscustomobject]@{ active = @("docs/remote"); skipped = @(); staleServers = @(); missingConfigId = @() }
            }
            function Format-Vibecoding1cMcpStatusList { param([object[]]$Items); if (@($Items).Count -eq 0) { return "<none>" }; return (@($Items) -join ", ") }
            function Get-KiloBrowserAutomationDisplay {
                return [pscustomobject]@{ statusLine = "Kilo Browser Automation: состояние не определено (источник: fixture)."; adviceLine = "Проверьте Kilo Settings -> Browser." }
            }
            function Get-EnvValue {
                param([string]$Name, [object]$Default = $null)
                if ($Name -match "PASSWORD|TOKEN|KEY") { throw "secret setting was read: $Name" }
                if ($Name -eq "IB_USER") { return "ib-user" }
                if ($Name -eq "REPOSITORY_USER") { return "repo-user" }
                return $Default
            }
            $script:RunRequiredAction = "Выполните /reload сейчас."
            Write-InitRunUserReport -VibecodingDeferred $true 6>$null
            [pscustomobject]@{ report = $script:RunUserReport }
        }

        $result.report | Should -Match "## Инициализация проекта"
        $result.report | Should -Match "Клиент агента: kilocode"
        $result.report | Should -Match "Тип исходной информационной базы: файловая"
        $result.report | Should -Match "Исходная информационная база: C:\\fixture\\source"
        $result.report | Should -Match "Режим зависимостей: locked"
        $result.report | Should -Match "Web-публикация веток: ручная"
        $result.report | Should -Match "Настроены в клиенте vibecoding1c: docs/remote"
        $result.report | Should -Match "Пропущенные vibecoding1c: <нет>"
        $result.report | Should -Match "Kilo Browser Automation: состояние не определено"
        $result.report | Should -Match "Настройка vibecoding1c MCP отложена"
        $result.report | Should -Match "Выполните /reload сейчас"
        $result.report | Should -Not -Match "## Initialization|Agent client:|Source infobase:|Instructions and advice"
        $result.report | Should -Not -Match "PASSWORD|TOKEN|SECRET"
    }

    It "rejects init success before the completion stage" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-status-incomplete-success-" + [guid]::NewGuid().ToString("N"))
        $statusPath = Join-Path $tempRoot "status.json"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            {
                & {
                    . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                    $Action = "init-project"
                    $RunStatusPath = $statusPath
                    $script:RunStage = "init.commit-dump"
                    Write-RunStatus -Status "succeeded" -ExitCode 0
                }
            } | Should -Throw "*requires stage init.complete and exitCode 0*"
            (Test-Path -LiteralPath $statusPath -PathType Leaf) | Should -Be $false
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "preserves Cyrillic projectRoot in helper status JSON" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-status-РљРћР Рџ-" + [guid]::NewGuid().ToString("N"))
        $statusPath = Join-Path $tempRoot "status.json"
        $logPath = Join-Path $tempRoot "console.log"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            & powershell -NoProfile -ExecutionPolicy Bypass -File $HelperPath -ProjectRoot $tempRoot -Action help -RunStatusPath $statusPath -RunLogPath $logPath *> $null
            $LASTEXITCODE | Should -Be 0

            $status = Get-Content -Encoding UTF8 -Raw $statusPath | ConvertFrom-Json
            $status.status | Should -Be "succeeded"
            $status.projectRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRoot))
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "writes run status on failed helper completion" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-status-failure-" + [guid]::NewGuid().ToString("N"))
        $statusPath = Join-Path $tempRoot "status.json"
        $logPath = Join-Path $tempRoot "console.log"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile",
                "-ExecutionPolicy", "Bypass",
                "-File", $HelperPath,
                "-ProjectRoot", $tempRoot,
                "-Action", "validate",
                "-RunStatusPath", $statusPath,
                "-RunLogPath", $logPath
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru
            $process.ExitCode | Should -Be 1

            (Test-Path -LiteralPath $statusPath -PathType Leaf) | Should -Be $true
            $status = Get-Content -Encoding UTF8 -Raw $statusPath | ConvertFrom-Json
            $status.status | Should -Be "failed"
            $status.action | Should -Be "validate"
            $status.projectRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRoot))
            [int]$status.exitCode | Should -Be 1
            $status.runLogPath | Should -Be ([System.IO.Path]::GetFullPath($logPath))
            $status.errorMessage | Should -Not -BeNullOrEmpty
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "writes failed launcher status when helper exits without terminal status" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-launcher-РљРћР Рџ-" + [guid]::NewGuid().ToString("N"))
        $fakeHelperPath = Join-Path $tempRoot "fake-helper.ps1"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath $fakeHelperPath -Encoding UTF8 -Value @'
param(
    [string]$ProjectRoot,
    [string]$RunStatusPath,
    [string]$RunLogPath,
    [string]$Action,
    [string]$InitMode
)
Write-Host "fake helper exits without status"
exit 7
'@

            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile",
                "-ExecutionPolicy", "Bypass",
                "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot,
                "-HelperPath", $fakeHelperPath,
                "-PollIntervalMilliseconds", "50",
                "-StatusStartTimeoutSeconds", "1",
                "-MaxWaitSeconds", "10",
                "--",
                "-Action", "init-project",
                "-InitMode", "configured"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru

            $process.ExitCode | Should -Be 7
            $runDir = Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agent-1c\runs") -Directory | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $status = Get-Content -Encoding UTF8 -Raw (Join-Path $runDir.FullName "status.json") | ConvertFrom-Json
            $status.status | Should -Be "failed"
            $status.projectRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRoot))
            [int]$status.exitCode | Should -Be 7
            $status.stage | Should -Be "launcher.helper-exited"
            $status.errorMessage | Should -Match "before writing a terminal status"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "writes an argument-error launcher status when a caller-split value reaches the real helper" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl лаунчер разбитый аргумент " + [guid]::NewGuid().ToString("N"))
        $helperCopyPath = Join-Path $tempRoot "помощник ITL\agent-1c.ps1"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"

        try {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $helperCopyPath) | Out-Null
            # The real entrypoint: binding fails before it loads any library.
            Copy-Item -LiteralPath $HelperPath -Destination $helperCopyPath
            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile",
                "-ExecutionPolicy", "Bypass",
                "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot,
                "-HelperPath", $helperCopyPath,
                "-PollIntervalMilliseconds", "50",
                "-StatusStartTimeoutSeconds", "1",
                "-MaxWaitSeconds", "60",
                "--",
                "-Action", "extend-verification-repair",
                "-RepairSessionId", "native-session",
                "-VerificationRepairGrantSource", "fixture:", "продлить"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru

            $process.ExitCode | Should -Not -Be 0
            $runDir = Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agent-1c\runs") -Directory | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $status = Get-Content -Encoding UTF8 -Raw (Join-Path $runDir.FullName "status.json") | ConvertFrom-Json
            $status.status | Should -Be "failed"
            $status.stage | Should -Be "launcher.arguments-invalid"
            $status.errorCode | Should -Be "LIFECYCLE_OPERATION_ARGUMENTS_INVALID"
            $status.requiredAction | Should -Match "one named argument"
            $status.errorMessage | Should -Match "ITL_ARGUMENTS_INVALID agent-1c.ps1 rejected its arguments before starting: .*продлить"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "times out launcher, writes failed status, and removes current-run Git index lock" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-launcher-timeout-" + [guid]::NewGuid().ToString("N"))
        $fakeHelperPath = Join-Path $tempRoot "fake-helper.ps1"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"
        $lockPath = Join-Path $tempRoot ".git\index.lock"

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            Set-Content -LiteralPath $fakeHelperPath -Encoding UTF8 -Value @'
param(
    [string]$ProjectRoot,
    [string]$RunStatusPath,
    [string]$RunLogPath,
    [string]$Action
)
& git -C $ProjectRoot init *> $null
Set-Content -LiteralPath (Join-Path $ProjectRoot ".git\index.lock") -Encoding ASCII -Value "created-by-timeout-test"
Start-Sleep -Seconds 20
'@

            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile",
                "-ExecutionPolicy", "Bypass",
                "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot,
                "-HelperPath", $fakeHelperPath,
                "-PollIntervalMilliseconds", "50",
                "-StatusStartTimeoutSeconds", "1",
                "-MaxWaitSeconds", "5",
                "--",
                "-Action", "init-project"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru

            $process.ExitCode | Should -Be 124
            $runDir = Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agent-1c\runs") -Directory | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $status = Get-Content -Encoding UTF8 -Raw (Join-Path $runDir.FullName "status.json") | ConvertFrom-Json
            $status.status | Should -Be "failed"
            [int]$status.exitCode | Should -Be 124
            $status.stage | Should -Be "launcher.timeout"
            $status.errorMessage | Should -Match "timed out after 5 seconds"
            if ($status.errorMessage -match "Removed Git index lock") {
                (Test-Path -LiteralPath $lockPath -PathType Leaf) | Should -Be $false
            } else {
                $status.errorMessage | Should -Match "git.exe is still running"
                (Test-Path -LiteralPath $lockPath -PathType Leaf) | Should -Be $true
            }
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "marks an invalid init success orphaned and automatically resumes it" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-resume-КОРП-" + [guid]::NewGuid().ToString("N"))
        $fakeHelperPath = Join-Path $tempRoot "fake-resume-helper.ps1"
        $oldRunDir = Join-Path $tempRoot ".agent-1c\runs\20260101-000000-old"
        $oldStatusPath = Join-Path $oldRunDir "status.json"
        $lockPath = Join-Path $tempRoot ".git\index.lock"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"

        try {
            New-Item -ItemType Directory -Force -Path $oldRunDir | Out-Null
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value "{}"
            Set-Content -LiteralPath (Join-Path $tempRoot ".dev.env") -Encoding UTF8 -Value "VIBECODING1C_MCP_SETUP_DURING_INIT=false"
            # Windows PowerShell 5.1 decodes a UTF-8 script without BOM as ANSI.
            [IO.File]::WriteAllText($fakeHelperPath, $ResumeFakeHelperText, [Text.UTF8Encoding]::new($true))
            Set-Content -LiteralPath $lockPath -Encoding ASCII -Value "interrupted-run"
            $now = Get-Date
            $oldStatus = [ordered]@{
                schemaVersion = 1
                status = "succeeded"
                action = "init-project"
                projectRoot = [System.IO.Path]::GetFullPath($tempRoot)
                pid = 999999
                launcherPid = 999998
                startedAt = $now.AddMinutes(-2).ToString("o")
                updatedAt = $now.AddMinutes(-1).ToString("o")
                finishedAt = $now.ToString("o")
                exitCode = $null
                stage = "init.commit-dump"
                stageDetail = "Committing baseline 1C configuration dump"
                lastProcessId = 0
                lastProcessTimedOut = $false
                gitIndexLockPreExisted = $false
            }
            [System.IO.File]::WriteAllText($oldStatusPath, (($oldStatus | ConvertTo-Json) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding $false))

            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot, "-HelperPath", $fakeHelperPath,
                "-PollIntervalMilliseconds", "50", "-MaxWaitSeconds", "10", "--",
                "-Action", "init-project", "-InitMode", "wizard"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru

            $process.ExitCode | Should -Be 0
            $oldFinal = Get-Content -Encoding UTF8 -Raw $oldStatusPath | ConvertFrom-Json
            $oldFinal.status | Should -Be "failed"
            $oldFinal.stage | Should -Be "launcher.orphaned"
            $oldFinal.resumeStage | Should -Be "init.commit-dump"
            [int]$oldFinal.exitCode | Should -Be 125
            if (Test-Path -LiteralPath $lockPath -PathType Leaf) {
                # Other shards may legitimately have a Git process alive. The
                # production guard must then preserve the lock instead of
                # deleting it while process ownership is uncertain.
                $oldFinal.errorMessage | Should -Match "process related to the interrupted run may still be active"
            } else {
                $oldFinal.errorMessage | Should -Match "Removed Git index lock owned by the interrupted initialization run"
            }

            $capture = Get-Content -Encoding UTF8 -Raw (Join-Path $tempRoot "resume-capture.json") | ConvertFrom-Json
            $capture.initMode | Should -Be "resume"
            $capture.resumeRunStatusPath | Should -Be ([System.IO.Path]::GetFullPath($oldStatusPath))
            $capture.recoveryReason | Should -Match "marked orphaned"
            [int]$capture.launcherPid | Should -BeGreaterThan 0

            $newRun = Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agent-1c\runs") -Directory | Where-Object { $_.FullName -ne $oldRunDir } | Select-Object -First 1
            $newStatus = Get-Content -Encoding UTF8 -Raw (Join-Path $newRun.FullName "status.json") | ConvertFrom-Json
            $newStatus.status | Should -Be "succeeded"
            $newStatus.stage | Should -Be "init.complete"
            [int]$newStatus.exitCode | Should -Be 0
            $newStatus.projectRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRoot))
            $newStatus.userReport | Should -Be "## Инициализация проекта`n- Клиент агента: kilocode`n- Kilo Browser Automation: отключена`n`n## Инструкции и рекомендации`n- Выполните /reload сейчас."
            $launcherOutput = Get-Content -Encoding UTF8 -Raw $stdoutPath
            $launcherOutput | Should -Match "Agent user report:"
            $launcherOutput | Should -Match "Выполните /reload сейчас"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "preserves an orphan lock when old status has no ownership field" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-resume-old-status-" + [guid]::NewGuid().ToString("N"))
        $fakeHelperPath = Join-Path $tempRoot "fake-resume-helper.ps1"
        $oldRunDir = Join-Path $tempRoot ".agent-1c\runs\20260101-000000-old"
        $oldStatusPath = Join-Path $oldRunDir "status.json"
        $lockPath = Join-Path $tempRoot ".git\index.lock"

        try {
            New-Item -ItemType Directory -Force -Path $oldRunDir | Out-Null
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $lockPath) | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value "{}"
            Set-Content -LiteralPath (Join-Path $tempRoot ".dev.env") -Encoding UTF8 -Value "VIBECODING1C_MCP_SETUP_DURING_INIT=false"
            Set-Content -LiteralPath $fakeHelperPath -Encoding UTF8 -Value $ResumeFakeHelperText
            Set-Content -LiteralPath $lockPath -Encoding ASCII -Value "unknown-owner"
            $now = Get-Date
            $oldStatus = [ordered]@{
                schemaVersion = 1
                status = "running"
                action = "init-project"
                projectRoot = [System.IO.Path]::GetFullPath($tempRoot)
                pid = 999999
                startedAt = $now.AddMinutes(-2).ToString("o")
                updatedAt = $now.AddMinutes(-1).ToString("o")
                finishedAt = $null
                exitCode = $null
                stage = "init.commit-dump"
                lastProcessId = 0
            }
            Set-Content -LiteralPath $oldStatusPath -Encoding UTF8 -Value ($oldStatus | ConvertTo-Json)

            & powershell -NoProfile -ExecutionPolicy Bypass -File $LauncherPath -WindowStyle Hidden -ProjectRoot $tempRoot -HelperPath $fakeHelperPath -PollIntervalMilliseconds 50 -MaxWaitSeconds 10 -- -Action init-project -InitMode wizard *> $null
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $lockPath -PathType Leaf) | Should -Be $true
            $oldFinal = Get-Content -Encoding UTF8 -Raw $oldStatusPath | ConvertFrom-Json
            $oldFinal.errorMessage | Should -Match "ownership is unknown"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "refuses automatic recovery while the recorded helper is still alive" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-resume-live-helper-" + [guid]::NewGuid().ToString("N"))
        $oldRunDir = Join-Path $tempRoot ".agent-1c\runs\20260101-000000-old"
        $oldStatusPath = Join-Path $oldRunDir "status.json"
        $stdoutPath = Join-Path $tempRoot "stdout.log"
        $stderrPath = Join-Path $tempRoot "stderr.log"
        $sleeper = $null

        try {
            New-Item -ItemType Directory -Force -Path $oldRunDir | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value "{}"
            Set-Content -LiteralPath (Join-Path $tempRoot ".dev.env") -Encoding UTF8 -Value "VIBECODING1C_MCP_SETUP_DURING_INIT=false"
            $sleeper = Start-Process -FilePath "powershell" -ArgumentList @("-NoProfile", "-Command", "Start-Sleep -Seconds 30") -PassThru -WindowStyle Hidden
            $now = Get-Date
            $oldStatus = [ordered]@{
                schemaVersion = 1
                status = "running"
                action = "init-project"
                projectRoot = [System.IO.Path]::GetFullPath($tempRoot)
                pid = $sleeper.Id
                startedAt = $now.AddSeconds(-5).ToString("o")
                updatedAt = $now.ToString("o")
                finishedAt = $null
                exitCode = $null
                stage = "init.dump-config"
                lastProcessId = 0
                gitIndexLockPreExisted = $false
            }
            Set-Content -LiteralPath $oldStatusPath -Encoding UTF8 -Value ($oldStatus | ConvertTo-Json)

            $process = Start-Process -FilePath "powershell" -ArgumentList (@(
                "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $LauncherPath, "-WindowStyle", "Hidden",
                "-ProjectRoot", $tempRoot, "-MaxWaitSeconds", "10", "--",
                "-Action", "init-project", "-InitMode", "wizard"
            ) | ForEach-Object { & $QuoteBootstrapNativeArgument -Value ([string]$_) }) -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -NoNewWindow -Wait -PassThru
            $process.ExitCode | Should -Not -Be 0
            (Get-Content -LiteralPath $stderrPath -Raw) | Should -Match "already running"
            @(Get-ChildItem -LiteralPath (Join-Path $tempRoot ".agent-1c\runs") -Directory).Count | Should -Be 1
            (Get-Content -Encoding UTF8 -Raw $oldStatusPath | ConvertFrom-Json).status | Should -Be "running"
        } finally {
            if ($null -ne $sleeper) {
                Stop-Process -Id $sleeper.Id -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "resumes init stages and preserves file and server export routes" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-resume-stage-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "src\cf") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\ConfigDumpInfo.xml") -Encoding UTF8 -Value "<dump />"

            $results = @{}
            $cases = @(
                @{ name = "init.check-tools"; stage = "init.check-tools"; kind = "file" },
                @{ name = "init.dump-config"; stage = "init.dump-config"; kind = "file" },
                @{ name = "init.commit-dump"; stage = "init.commit-dump"; kind = "file" },
                @{ name = "server"; stage = "init.dump-config"; kind = "server" }
            )
            foreach ($case in $cases) {
                $resumeStage = $case.stage
                $statusPath = Join-Path $tempRoot ("$($case.name.Replace('.', '-')).json")
                $status = [ordered]@{
                    schemaVersion = 1
                    status = "failed"
                    action = "init-project"
                    projectRoot = [System.IO.Path]::GetFullPath($tempRoot)
                    stage = "launcher.orphaned"
                    resumeStage = $resumeStage
                }
                Set-Content -LiteralPath $statusPath -Encoding UTF8 -Value ($status | ConvertTo-Json)

                $results[$case.name] = & {
                    param($Helper, $Root, $ResumeStatus, $SourceKind)
                    . $Helper -ProjectRoot $Root -Action help *> $null
                    $InitMode = "resume"
                    $ResumeRunStatusPath = $ResumeStatus
                    $RunStatusPath = ""
                    $calls = [System.Collections.Generic.List[string]]::new()
                    $script:FixtureResumeHasSeed = $ResumeStatus -like '*init-commit-dump.json'

                    function Write-Section { param([string]$Text) }
                    function Set-RunStage { param([string]$Stage, [string]$Detail = "") }
                    function Prepare-ConfiguredInitProjectSettings { $calls.Add("prepare") | Out-Null }
                    function Complete-InitProjectSettingsPreparation { $calls.Add("complete-settings") | Out-Null }
                    function Enter-ItlInitializationNativePhase { param([string]$Operation); $calls.Add("native-phase:$Operation") | Out-Null }
                    function Apply-BootstrapWorkflowPackageProvenance { return $null }
                    function Initialize-SourceInfoBaseUnsafeActionProtection { $calls.Add("unsafe-action-protection") | Out-Null }
                    function Prepare-Vibecoding1cMcpSelectionForInit {
                        param([bool]$AllowPrompt)
                        $calls.Add("mcp-selection:$AllowPrompt") | Out-Null
                    }
                    function Check-Tools { param([switch]$StopOnMissing); $calls.Add("check-tools") | Out-Null }
                    function Install-RoctupMcp { $calls.Add("install-roctup") | Out-Null }
                    function Install-VanessaMcpArtifacts { $calls.Add("cache-vanessa") | Out-Null; return $null }
                    function Install-ItlOnDemandMcp { $calls.Add("install-ondemand") | Out-Null; return $null }
                    function Get-DevBranchInfoBaseRoot { return ".agent-1c/infobases/dev-branches" }
                    function Get-InfoBaseKind { return $SourceKind }
                    function Ensure-GitRepository { $calls.Add("ensure-git") | Out-Null }
                    function Ensure-GitIgnore { }
                    function Checkout-Master { }
                    function Get-SourceUsesRepository { return $true }
                    function Update-BaseFromRepository { $calls.Add("repository-update") | Out-Null }
                    function Get-SourceConfigurationGenerationId {
                        if ($SourceKind -eq "server") { throw "Server initialization must not request a file generation ID" }
                        return ("a" * 40)
                    }
                    function Dump-ConfigToFiles {
                        if ($SourceKind -ne "server") { throw "The file source infobase must not be exported during initialization" }
                        $calls.Add("source-dump") | Out-Null
                        return [pscustomobject]@{exportPath="src/cf"}
                    }
                    function Get-ConfigSourceFingerprint { return [pscustomobject]@{fingerprint="server"; fileCount=1} }
                    function Ensure-BranchSeed {
                        $calls.Add($(if ($SourceKind -eq "server") { "server-seed" } else { "seed-dump" })) | Out-Null
                        return [pscustomobject]@{ status = "ready"; syncId = "fixture" }
                    }
                    function Read-BranchSeedManifest {
                        if ($script:FixtureResumeHasSeed) { return [pscustomobject]@{status='ready'; syncId='existing'} }
                        return $null
                    }
                    function Test-BranchSeedArtifactReady { param($Manifest); return $null -ne $Manifest }
                    function Commit-AuthoritativeExportPathIfChanged { param([string]$Message, [string]$ExportPath); $calls.Add("commit-dump") | Out-Null; return $false }
                    function Assert-BaselineDumpCommitted { param([string]$ExportPath) }
                    function Test-InitAiRulesReady { return $true }
                    function Install-AiRules1c { $calls.Add("install-ai-rules") | Out-Null }
                    function Update-AgentGuidanceBridge { }
                    function Update-UserRules { }
                    function Invoke-CavemanPolicyTransition { param([switch]$NewScope); $calls.Add("caveman-policy:$NewScope") | Out-Null }
                    function Test-AiRulesUiTestingPolicySupport { $true }
                    function Invoke-UiTestingPolicyTransition { param([switch]$NewScope); $calls.Add("ui-policy:$NewScope") | Out-Null }
                    function Sync-KiloItlCommandSurface { }
                    function Commit-IfChanged { param([string]$Message); return $false }
                    function Get-EnvValue {
                        param([string]$Name, [object]$Default)
                        if ($Name -eq "VIBECODING1C_MCP_SETUP_DURING_INIT") { return $true }
                        return $Default
                    }
                    function ConvertTo-YesNoBool { param([object]$Value, [bool]$Default); return [bool]$Value }
                    function Setup-Vibecoding1cMcp { param([bool]$AllowPrompt); $calls.Add("setup-vibecoding:$AllowPrompt") | Out-Null }
                    function Assert-InitGitClean { $calls.Add("git-clean") | Out-Null }
                    function Get-ItlActiveClient { return "kilocode" }
                    function Assert-Agent1cInitialProjectRootPathBudget { return [pscustomobject]@{ valid = $true } }

                    Initialize-Project
                    return @($calls)
                } $HelperPath $tempRoot $statusPath $case.kind
            }

            $legacyCalls = $results["init.check-tools"]
            $legacyCalls | Should -Contain "unsafe-action-protection"
            $legacyCalls | Should -Contain "mcp-selection:True"
            $legacyCalls.IndexOf("unsafe-action-protection") | Should -BeLessThan $legacyCalls.IndexOf("mcp-selection:True")
            $legacyCalls.IndexOf("mcp-selection:True") | Should -BeLessThan $legacyCalls.IndexOf("complete-settings")
            $legacyCalls.IndexOf("prepare") | Should -BeLessThan $legacyCalls.IndexOf("native-phase:init-project")
            $legacyCalls.IndexOf("native-phase:init-project") | Should -BeLessThan $legacyCalls.IndexOf("unsafe-action-protection")
            $legacyCalls.IndexOf("complete-settings") | Should -BeLessThan $legacyCalls.IndexOf("check-tools")
            $results["init.dump-config"] | Should -Contain "check-tools"
            $results["init.dump-config"] | Should -Contain "mcp-selection:False"
            $results["init.dump-config"] | Should -Contain "repository-update"
            $results["init.dump-config"] | Should -Contain "seed-dump"
            $results["init.commit-dump"] | Should -Not -Contain "check-tools"
            $results["init.commit-dump"] | Should -Not -Contain "repository-update"
            $results["init.commit-dump"] | Should -Not -Contain "seed-dump"
            $results["init.commit-dump"] | Should -Contain "commit-dump"
            $results["init.commit-dump"] | Should -Not -Contain "install-ai-rules"
            $results["init.commit-dump"] | Should -Contain "git-clean"
            $results["server"] | Should -Contain "source-dump"
            $results["server"] | Should -Contain "server-seed"
            $results["server"] | Should -Not -Contain "seed-dump"
            foreach ($callsForCase in $results.Values) {
                $callsForCase | Should -Contain 'ui-policy:True'
            }
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "skips init baseline dump commit when the dump is already committed" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-baseline-dump-skip-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "src\cf") | Out-Null
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\ConfigDumpInfo.xml") -Encoding UTF8 -Value "<dump />"
            & git -C $tempRoot add src/cf/ConfigDumpInfo.xml
            & git -C $tempRoot commit -m "baseline dump" *> $null

            $commitBefore = ((& git -C $tempRoot rev-parse HEAD).Trim())
            $committed = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Commit-BaselineDumpIfNeeded -Message "sync: export 1C configuration from source infobase" -ExportPath "src/cf"
            }

            $committed | Should -Be $false
            ((& git -C $tempRoot rev-parse HEAD).Trim()) | Should -Be $commitBefore
            ((& git -C $tempRoot diff --cached --name-only) -join [Environment]::NewLine) | Should -Be ""
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "fails init baseline dump commit when no baseline dump is committed" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-baseline-dump-missing-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "src\cf") | Out-Null
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\Other.xml") -Encoding UTF8 -Value "<other />"
            & git -C $tempRoot add src/cf/Other.xml
            & git -C $tempRoot commit -m "other dump file" *> $null

            {
                & {
                    . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                    Commit-BaselineDumpIfNeeded -Message "sync: export 1C configuration from source infobase" -ExportPath "src/cf"
                }
            } | Should -Throw "*Expected files from the 1C configuration dump*"

            ((& git -C $tempRoot rev-list --count HEAD).Trim()) | Should -Be "1"
            ((& git -C $tempRoot diff --cached --name-only) -join [Environment]::NewLine) | Should -Be ""
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "accepts empty 1C dump log when dump artifacts exist" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-empty-dump-log-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null

                function Get-ExportPath {
                    return "src/cf"
                }

                function Get-SourceUsesRepository {
                    return $false
                }

                function Get-SourceInfoBasePath {
                    return (Join-Path $script:ProjectRoot "source-base")
                }

                function Get-InfoBaseKind {
                    return "file"
                }

                function Invoke-Designer {
                    param(
                        [string]$InfoBasePath,
                        [string]$InfoBaseKind,
                        [string[]]$DesignerArgs
                    )

                    $dumpIndex = [Array]::IndexOf($DesignerArgs, "/DumpConfigToFiles")
                    if ($dumpIndex -lt 0 -or ($dumpIndex + 1) -ge $DesignerArgs.Count) {
                        throw "Dump path was not passed to Invoke-Designer."
                    }
                    $dumpPath = [string]$DesignerArgs[$dumpIndex + 1]
                    New-Item -ItemType Directory -Force -Path $dumpPath | Out-Null
                    Write-Utf8Text -Path (Join-Path $dumpPath "ConfigDumpInfo.xml") -Value "<dump />`n"
                    Write-Utf8Text -Path (Join-Path $dumpPath "Configuration.xml") -Value "<configuration />`n"
                    $script:LastLogPath = Join-Path $script:ProjectRoot "empty-1c.log"
                    Write-Utf8Text -Path $script:LastLogPath -Value ""
                    return $script:LastLogPath
                }

                Dump-ConfigToFiles
            }

            $result.exportPath | Should -Be "src/cf"
            (Get-Item -LiteralPath $result.logPath).Length | Should -Be 0
            (Test-Path -LiteralPath (Join-Path $tempRoot "src\cf\ConfigDumpInfo.xml") -PathType Leaf) | Should -Be $true
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Managed package Python runtime cache boundary' -Tag 'PackageContent' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $repoRoot = $context.RepoRoot
        $helperPath = $context.HelperPath
        $installerPath = $context.InstallerPath
        function New-PackageCacheFixture {
            param([string]$Root)
            $relative = '.agents/skills/itl-remote-runner'
            $source = Join-Path $Root 'Исходный пакет'
            $target = Join-Path $Root 'Установленный проект'
            foreach ($base in @($source,$target)) {
                New-Item -ItemType Directory -Force -Path (Join-Path $base ($relative + '/scripts/__pycache__')) | Out-Null
                [IO.File]::WriteAllBytes((Join-Path $base ($relative + '/scripts/module.py')), [byte[]]@(35,32,208,175,13,10))
                [IO.File]::WriteAllBytes((Join-Path $base ($relative + '/scripts/__pycache__/module.cpython-313.pyc')), [byte[]]@(0,13,255,10,33))
                [IO.File]::WriteAllBytes((Join-Path $base ($relative + '/scripts/legacy.pyc')), [byte[]]@(0,255,45))
                [IO.File]::WriteAllText((Join-Path $base ($relative + '/scripts/not__pycache__.txt')), 'keep', [Text.UTF8Encoding]::new($false))
                New-Item -ItemType Directory -Force -Path (Join-Path $base ($relative + '/scripts/Пустая папка')) | Out-Null
                $dotfile=Join-Path $base ($relative + '/scripts/.settings')
                [IO.File]::WriteAllBytes($dotfile,[byte[]]@(0,255,13,10))
                (Get-Item -LiteralPath $dotfile -Force).Attributes=[IO.FileAttributes]::Hidden
            }
            [pscustomobject]@{source=$source;target=$target;relative=$relative}
        }
    }

    It 'bootstrap copies source bytes while excluding ignored Python runtime cache' {
        $fixture = New-PackageCacheFixture -Root (Join-Path $TestDrive 'Bootstrap копия с пробелом')
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($installerPath,[ref]$tokens,[ref]$errors)
        foreach($name in @('Normalize-Agent1cFullPathText','Resolve-Agent1cFullPath','Get-FullPathNormalized','Assert-ManagedTargetPath','Copy-ManagedDirectory')) {
            $definition=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
            . ([scriptblock]::Create($definition.Extent.Text))
        }
        $module=Join-Path $repoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.package-content.ps1'
        if(Test-Path -LiteralPath $module){. $module}
        Copy-ManagedDirectory -SourceRoot $fixture.source -TargetRoot $fixture.target -RelativePath $fixture.relative
        $scripts=Join-Path $fixture.target ($fixture.relative+'/scripts')
        (Test-Path -LiteralPath (Join-Path $scripts '__pycache__')) | Should -BeFalse
        (Test-Path -LiteralPath (Join-Path $scripts 'legacy.pyc')) | Should -BeFalse
        (Get-FileHash -LiteralPath (Join-Path $scripts 'module.py')).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $fixture.source ($fixture.relative+'/scripts/module.py'))).Hash
        [IO.File]::ReadAllText((Join-Path $scripts 'not__pycache__.txt')) | Should -BeExactly 'keep'
        (Test-Path -LiteralPath (Join-Path $scripts 'Пустая папка') -PathType Container) | Should -BeTrue
        (Get-FileHash -LiteralPath (Join-Path $scripts '.settings')).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $fixture.source ($fixture.relative+'/scripts/.settings'))).Hash
        ((Get-Item -LiteralPath (Join-Path $scripts '.settings') -Force).Attributes -band [IO.FileAttributes]::Hidden) | Should -Not -Be 0
        (Test-Path -LiteralPath (Join-Path $fixture.source ($fixture.relative+'/scripts/__pycache__/module.cpython-313.pyc'))) | Should -BeTrue
    }

    It 'master commits removal of historical tracked cache and ignores regenerated cache without hiding Python source' {
        $fixture=New-PackageCacheFixture -Root (Join-Path $TestDrive 'Master пакет с пробелом')
        & git -C $fixture.target init -q -b master; $LASTEXITCODE | Should -Be 0
        & git -C $fixture.target config user.name 'Package content test'; $LASTEXITCODE | Should -Be 0
        & git -C $fixture.target config user.email 'package@example.invalid'; $LASTEXITCODE | Should -Be 0
        & git -C $fixture.target add --all; $LASTEXITCODE | Should -Be 0
        & git -C $fixture.target commit -qm baseline; $LASTEXITCODE | Should -Be 0
        . $helperPath -ProjectRoot $fixture.target -Action help *> $null
        # Use the delivered template as well as the fallback exercised by the
        # branch regression; neither policy silently untracks old cache files.
        New-Item -ItemType Directory -Force -Path (Join-Path $fixture.target 'templates') | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'templates/gitignore.append') -Destination (Join-Path $fixture.target 'templates/gitignore.append')
        Ensure-GitIgnore
        $cache=$fixture.relative+'/scripts/__pycache__/module.cpython-313.pyc'
        @(Get-GitPathList -Arguments @('ls-files','-z','--',$cache)) | Should -Contain $cache
        Copy-WorkflowManagedDirectory -SourceRoot $fixture.source -RelativePath $fixture.relative
        $source=[pscustomobject]@{root=$repoRoot;commit=('c'*40);ref='master';repo='fixture';source='path'}
        $result=Commit-WorkflowUpdate -Source $source
        $result.created | Should -BeTrue
        @(Get-GitPathList -Arguments @('ls-tree','-r','--name-only','-z','HEAD','--',$cache)) | Should -HaveCount 0
        @(Get-GitPathList -Arguments @('status','--porcelain=v1','-z')) | Should -HaveCount 0
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $fixture.target $cache)) | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $fixture.target $cache),[byte[]]@(128,0,255))
        @(Get-GitPathList -Arguments @('ls-files','--others','--exclude-standard','-z','--',$cache)) | Should -HaveCount 0
        [IO.File]::WriteAllText((Join-Path $fixture.target ($fixture.relative+'/scripts/module.py')), '# user source change',[Text.UTF8Encoding]::new($false))
        @(Get-GitPathList -Arguments @('diff','--name-only','-z','--',($fixture.relative+'/scripts/module.py'))) | Should -Contain ($fixture.relative+'/scripts/module.py')
    }

    It 'ignores Python runtime output with a legacy delivered gitignore template' {
        $fixture=New-PackageCacheFixture -Root (Join-Path $TestDrive 'Старый шаблон Git с пробелом')
        & git -C $fixture.target init -q; $LASTEXITCODE | Should -Be 0
        New-Item -ItemType Directory -Force -Path (Join-Path $fixture.target 'templates') | Out-Null
        [IO.File]::WriteAllText((Join-Path $fixture.target 'templates/gitignore.append'), ".dev.env`n", [Text.UTF8Encoding]::new($false))
        . $helperPath -ProjectRoot $fixture.target -Action help *> $null
        Ensure-GitIgnore
        $scripts=$fixture.relative+'/scripts'
        @(Get-GitPathList -Arguments @('ls-files','--others','--exclude-standard','-z','--',($scripts+'/__pycache__'),($scripts+'/legacy.pyc'))) | Should -HaveCount 0
        @(Get-GitPathList -Arguments @('ls-files','--others','--exclude-standard','-z','--',($scripts+'/module.py'))) | Should -Contain ($scripts+'/module.py')
        (Test-Path -LiteralPath (Join-Path $fixture.target ($scripts+'/legacy.pyc'))) | Should -BeTrue
    }

    It 'runtime package filtering leaves raw snapshots and raw replacement byte-exact' {
        $fixture=New-PackageCacheFixture -Root (Join-Path $TestDrive 'Rollback копия с пробелом')
        . $helperPath -ProjectRoot $fixture.target -Action help *> $null
        $before=Get-WorkflowUpdatePathState -RelativePath $fixture.relative
        $snapshot=New-WorkflowUpdateRollbackSnapshot -RelativePaths @($fixture.relative)
        try {
            Copy-WorkflowManagedDirectory -SourceRoot $fixture.source -RelativePath $fixture.relative
            (Test-Path -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/__pycache__'))) | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/legacy.pyc'))) | Should -BeFalse
            (Get-FileHash -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/module.py'))).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $fixture.source ($fixture.relative+'/scripts/module.py'))).Hash
            (Test-Path -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/Пустая папка')) -PathType Container) | Should -BeTrue
            (Get-FileHash -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/.settings'))).Hash | Should -BeExactly (Get-FileHash -LiteralPath (Join-Path $fixture.source ($fixture.relative+'/scripts/.settings'))).Hash
            ((Get-Item -LiteralPath (Join-Path $fixture.target ($fixture.relative+'/scripts/.settings')) -Force).Attributes -band [IO.FileAttributes]::Hidden) | Should -Not -Be 0
            Restore-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
            (Get-WorkflowUpdatePathState -RelativePath $fixture.relative) | Should -BeExactly $before
            Invoke-WorkflowManagedPathReplace -SourcePath (Join-Path $fixture.source $fixture.relative) -TargetPath (Join-Path $fixture.target $fixture.relative) -Directory
            (Get-WorkflowUpdatePathState -RelativePath $fixture.relative) | Should -BeExactly $before
        } finally { Remove-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot }
    }

    It 'leaves a package directory held as a live working directory intact through copy and rollback' {
        $fixture=New-PackageCacheFixture -Root (Join-Path $TestDrive 'Занятый каталог пакета с пробелом')
        $other='.agents/skills/itl-remote-agent'
        foreach ($base in @($fixture.source,$fixture.target)) {
            New-Item -ItemType Directory -Force -Path (Join-Path $base $other) | Out-Null
            [IO.File]::WriteAllText((Join-Path $base ($other+'/SKILL.md')), $(if ($base -eq $fixture.source) {'new agent'} else {'old agent'}), [Text.UTF8Encoding]::new($false))
        }
        [IO.File]::WriteAllBytes((Join-Path $fixture.source ($fixture.relative+'/scripts/module.py')), [byte[]]@(35,32,110,101,119))
        . $helperPath -ProjectRoot $fixture.target -Action help *> $null
        $beforeRunner=Get-WorkflowUpdatePathState -RelativePath $fixture.relative
        $beforeOther=Get-WorkflowUpdatePathState -RelativePath $other
        $snapshot=New-WorkflowUpdateRollbackSnapshot -RelativePaths @($other,$fixture.relative)
        $start=[Diagnostics.ProcessStartInfo]::new('powershell.exe','-NoProfile -NonInteractive -Command Start-Sleep -Seconds 120')
        $start.WorkingDirectory=Join-Path $fixture.target ($fixture.relative+'/scripts')
        $start.UseShellExecute=$false; $start.CreateNoWindow=$true
        $holder=[Diagnostics.Process]::Start($start)
        try {
            Copy-WorkflowManagedDirectory -SourceRoot $fixture.source -RelativePath $other *> $null
            Get-WorkflowUpdatePathState -RelativePath $other | Should -Not -BeExactly $beforeOther
            $copyError=$null
            try { Copy-WorkflowManagedDirectory -SourceRoot $fixture.source -RelativePath $fixture.relative *> $null } catch { $copyError=$_.Exception }
            $copyError | Should -Not -BeNullOrEmpty
            Test-WorkflowUpdatePathInUseError -Exception $copyError | Should -BeTrue
            Get-WorkflowUpdatePathState -RelativePath $fixture.relative | Should -BeExactly $beforeRunner
            Restore-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
            Get-WorkflowUpdatePathState -RelativePath $fixture.relative | Should -BeExactly $beforeRunner
            Get-WorkflowUpdatePathState -RelativePath $other | Should -BeExactly $beforeOther
            @(Get-ChildItem -LiteralPath (Join-Path $fixture.target '.agent-1c/tmp') -Force) | Should -HaveCount 0
        } finally {
            $holder.Kill(); $holder.WaitForExit()
            Remove-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
        }
    }
}
