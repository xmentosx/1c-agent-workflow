Describe "1C workflow parser docs and budget checks" {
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
        function Assert-DeliveryOrphanGateWaitAnchor {
            param([string]$Text)
            $Text | Should -MatchExactly '(?m)^<a id="delivery-orphan-gate-wait"></a>\r?$'
        }

        function Get-WorkflowSourceMarkdownFiles {
            param([string]$Root)
            & {
                . $HelperPath -ProjectRoot $Root -Action help *> $null
                @(Get-GitPathListAt -Root $Root -Arguments @('ls-files','-z','--cached','--others','--exclude-standard')) |
                    Where-Object { $_.EndsWith('.md',[StringComparison]::OrdinalIgnoreCase) } |
                    Select-Object -Unique | ForEach-Object {
                        $path = Join-Path $Root $_
                        if (Test-Path -LiteralPath $path -PathType Leaf) { Get-Item -LiteralPath $path }
                    }
            }
        }
    }
    It 'retains every verification reference required by the native delivery inventory' {
        $catalog=Get-Content -LiteralPath (Join-Path $RepoRoot 'tests/quality-contracts.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $references=@(($catalog.contracts | Where-Object id -eq 'verification-reference-files').paths)
        $references.Count | Should -BeGreaterThan 0
        foreach($reference in $references) {
            Test-Path -LiteralPath (Join-Path $RepoRoot $reference) -PathType Leaf | Should -BeTrue -Because "$reference is a required installed reference"
        }
    }

    It "parses the helper modules launcher and installer" {
        $parsePaths = @($HelperPath) + @($HelperModulePaths) + @($LauncherPath, $InstallerPath)
        $HelperModulePaths.Count | Should -BeGreaterThan 0
        foreach ($modulePath in $parsePaths) {
            $tokens = $null
            $errors = $null
            [System.Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$errors) | Out-Null
            @($errors).Count | Should -Be 0
        }
    }

    It "keeps Markdown files valid UTF-8 without mojibake markers" {
        $strictUtf8 = New-Object System.Text.UTF8Encoding $false, $true
        $mojibakePattern = "Р Сџ|Р С’|Р вЂ™|Р С™|Р Сљ|Р Сњ|Р С›|Р РЋ|Р Сћ|Р Р€|Р Р…Р ВµРЎвЂљ|РЎР‚|РЎРѓ|РЎвЂљ|Р В°|Р Вµ|Р С‘|Р С•"
        # Ignored snapshots and dependency clones are mutable runtime, not
        # source documentation. A real canary renamed a completed snapshot
        # during the old recursive scan; keep the exact Git source inventory.
        $markdownFiles = @(Get-WorkflowSourceMarkdownFiles -Root $RepoRoot)

        foreach ($file in $markdownFiles) {
            $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
            { $strictUtf8.GetString($bytes) | Out-Null } | Should -Not -Throw
            $text = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
            $text | Should -Not -Match $mojibakePattern
        }
    }

    It 'includes tracked and new Unicode Markdown while excluding ignored runtime from source validation' {
        $root = Join-Path $TestDrive 'Markdown исходники и runtime'
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'build/runtime') | Out-Null
        & git -C $root init --quiet
        [IO.File]::WriteAllText((Join-Path $root '.gitignore'),"build/`n",[Text.UTF8Encoding]::new($false))
        $tracked = Join-Path $root 'Правила с пробелом.md'
        [IO.File]::WriteAllText($tracked,'tracked',[Text.UTF8Encoding]::new($false))
        & git -C $root add -- .gitignore 'Правила с пробелом.md'
        $newFile = Join-Path $root 'Новая проверка.md'
        [IO.File]::WriteAllText($newFile,'new',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllBytes((Join-Path $root 'build/runtime/transient.md'),[byte[]]@(255,254,0))
        $files = @(Get-WorkflowSourceMarkdownFiles -Root $root)
        @($files.Name | Sort-Object) | Should -Be @('Новая проверка.md','Правила с пробелом.md')
        # Corrupt source still fails the original strict decoder contract.
        [IO.File]::WriteAllBytes($tracked,[byte[]]@(255,254,0))
        $strictUtf8 = [Text.UTF8Encoding]::new($false,$true)
        { $strictUtf8.GetString([IO.File]::ReadAllBytes(@(Get-WorkflowSourceMarkdownFiles -Root $root | Where-Object Name -EQ 'Правила с пробелом.md')[0].FullName)) } | Should -Throw
    }

    It "keeps stabilization current state separate from append-only narrative history" {
        $planPath = Join-Path $RepoRoot "docs\workflow-stabilization-plan.md"
        $historyPath = Join-Path $RepoRoot "docs\workflow-stabilization-history.md"
        $planText = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8
        $historyText = Get-Content -LiteralPath $historyPath -Raw -Encoding UTF8
        $current = [regex]::Match(
            $planText,
            '(?ms)^## Current state\s+(?<body>.*?)(?=^## Wave 0)'
        )
        $current.Success | Should -BeTrue
        $body = $current.Groups['body'].Value

        foreach ($field in @('Implementation', 'Registration', 'Publication', 'Installation', 'Runtime')) {
            $body | Should -Match ([regex]::Escape($field))
        }
        $body | Should -Match 'Snapshot boundary:'
        $body | Should -Match 'explicit user hold'
        $body | Should -Match ([regex]::Escape('[stabilization history](workflow-stabilization-history.md)'))
        foreach ($id in 1..8 | ForEach-Object { 'STAB-{0:d2}' -f $_ }) {
            $rows = @($body -split '\r?\n' | Where-Object { $_ -match "^\| $([regex]::Escape($id)) \|" })
            $rows.Count | Should -Be 1
            @(($rows[0].Trim('|')) -split '\|').Count | Should -Be 7
        }

        $planText | Should -Not -Match '(?m)^## Execution log\r?$'
        $historyText | Should -Match '(?m)^## Execution log\r?$'
        $historyText | Should -Match 'append-only narrative ledger'
        $historyText | Should -Match 'authoritative\s+raw registration, qualification, publication, and resource evidence'
        $records = @($historyText -split '\r?\n' | Where-Object { $_ -match '^\| \d{4}-\d{2}-\d{2} \|' })
        $records.Count | Should -BeGreaterOrEqual 1
        foreach ($marker in @('Stabilization started', 'STAB-01', 'STAB-02', 'STAB-03', 'STAB-07', 'STAB-08', 'Develop publication explicitly paused')) {
            @($records | Where-Object { $_ -match [regex]::Escape($marker) }).Count | Should -BeGreaterOrEqual 1
        }
    }

    It 'keeps the detailed skill as a compact router and routes human documentation separately' {
        $skillText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot '.agents\skills\1c-workflow\SKILL.md')
        $skillText | Should -Match 'detailed ITL workflow router'
        $skillText | Should -Match ([regex]::Escape('references/workflow.md'))
        $skillText | Should -Match 'workflow\.md` only for help, an unclear request'
        $skillText | Should -Match 'Open only the matching topic'
        $skillText | Should -Match ([regex]::Escape('references/init-setup.md'))
        $skillText | Should -Match ([regex]::Escape('references/mcp.md'))
        $skillText | Should -Match ([regex]::Escape('references/branch-lifecycle.md'))
        $skillText | Should -Match ([regex]::Escape('references/verification-result.md'))
        $skillText | Should -Match ([regex]::Escape('references/vanessa-tests.md'))
        $skillText | Should -Match ([regex]::Escape('references/dev-branch-quick-fix.md'))
        $skillText | Should -Match ([regex]::Escape('references/dev-branch-direct.md'))
        $skillText | Should -Match ([regex]::Escape('references/dev-branch-openspec.md'))
        $skillText | Should -Match 'human-facing'

        $humanDocPaths = @(
            'docs\itl-workflow\PROJECT-WORKFLOW.ru.md',
            'docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md',
            'docs\itl-workflow\MODES-AND-SETTINGS.ru.md',
            'docs\itl-workflow\DEV-ENV-REFERENCE.ru.md'
        )
        foreach ($relativePath in $humanDocPaths) {
            (Test-Path -LiteralPath (Join-Path $RepoRoot $relativePath) -PathType Leaf) | Should -BeTrue
        }
        (Test-Path -LiteralPath (Join-Path $RepoRoot 'VANESSA-TESTS-GUIDE.ru.md')) | Should -BeFalse
        (Test-Path -LiteralPath (Join-Path $RepoRoot 'DEVELOPER-GUIDE.ru.md')) | Should -BeFalse
        (Test-Path -LiteralPath (Join-Path $RepoRoot 'DEV-BRANCH-DEVELOPMENT.ru.md')) | Should -BeFalse
    }

    It "keeps installed ITL and source-only planning skills discoverable through valid frontmatter" {
        $skillRoot = Join-Path $RepoRoot ".agents\skills"
        $installedSkillIds = @(
            "1c-workflow",
            "1c-workflow-fast",
            "itl-roctup-1c-data",
            "itl-vanessa-ui-mcp",
            "itl-remote-runner",
            "itl-remote-agent",
            "itl-performance",
            "itl-document-change",
            "itl-publish-change-to-mantis",
            "product-docs",
            "itl-user-guides"
        )
        $sourcePlanningSkillIds = @(
            'grill-me', 'grill-with-docs', 'grilling', 'domain-modeling',
            'openspec-explore', 'openspec-propose', 'openspec-apply-change',
            'openspec-update-change', 'openspec-sync-specs', 'openspec-archive-change'
        )
        $expectedSkillIds = @($installedSkillIds + $sourcePlanningSkillIds | Sort-Object)
        $actualSkillIds = @(Get-ChildItem -LiteralPath $skillRoot -Directory | Select-Object -ExpandProperty Name | Sort-Object)
        $actualSkillIds | Should -Be $expectedSkillIds

        foreach ($skillId in $expectedSkillIds) {
            $skillPath = Join-Path (Join-Path $skillRoot $skillId) "SKILL.md"
            $text = Get-Content -LiteralPath $skillPath -Raw -Encoding UTF8
            $frontmatterMatch = [regex]::Match($text, '\A---\r?\n(?<yaml>.*?)\r?\n---(?:\r?\n|\z)', [System.Text.RegularExpressions.RegexOptions]::Singleline)
            $frontmatterMatch.Success | Should -BeTrue

            $yaml = $frontmatterMatch.Groups['yaml'].Value
            $nameMatch = [regex]::Match($yaml, '(?m)^name:\s*["'']?(?<value>[^\r\n"'']+)["'']?\s*$')
            $nameMatch.Success | Should -BeTrue
            $name = $nameMatch.Groups['value'].Value.Trim()
            $name | Should -Be $skillId
            $name | Should -Match '^[a-z0-9]+(?:-[a-z0-9]+)*$'
            $name.Length | Should -BeLessOrEqual 64

            $descriptionMatch = [regex]::Match(
                $yaml,
                '(?ms)^description:[ \t]*(?:(?:>|\|)[+-]?[ \t]*\r?\n(?<folded>(?:[ \t]+[^\r\n]*(?:\r?\n|\z))+)|(?<quote>["''])(?<inline>[^\r\n]+)\k<quote>[ \t]*\r?$|(?<inline>[^"''\s][^\r\n]*)[ \t]*\r?$)'
            )
            $descriptionMatch.Success | Should -BeTrue
            $description = if ($descriptionMatch.Groups['folded'].Success) {
                ($descriptionMatch.Groups['folded'].Value -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ' '
            } else {
                $descriptionMatch.Groups['inline'].Value.Trim()
            }
            $description | Should -Not -BeNullOrEmpty
            $description.Length | Should -BeLessOrEqual 1024
        }
    }

    It "keeps the change documentation and Mantis publication skills explicit and separated" {
        $documentSkill = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents\skills\itl-document-change\SKILL.md') -Raw -Encoding UTF8
        $publishSkill = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents\skills\itl-publish-change-to-mantis\SKILL.md') -Raw -Encoding UTF8
        $documentPolicy = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents\skills\itl-document-change\agents\openai.yaml') -Raw -Encoding UTF8
        $publishPolicy = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents\skills\itl-publish-change-to-mantis\agents\openai.yaml') -Raw -Encoding UTF8

        $documentPolicy.Contains('allow_implicit_invocation: false') | Should -BeTrue
        $publishPolicy.Contains('allow_implicit_invocation: false') | Should -BeTrue
        $documentSkill.Contains('get-review-scope') | Should -BeTrue
        $documentSkill.Contains('implementation.md') | Should -BeTrue
        $documentSkill.Contains('user-guide.docx') | Should -BeTrue
        $documentSkill.Contains('document-set.json') | Should -BeTrue
        $documentSkill.Contains('Do not add them to Git') | Should -BeTrue
        $publishSkill.Contains('itl-document-change') | Should -BeTrue
        # One set per issue is replaced by the helper (user decision 2026-12-25), not added as a new comment.
        $publishSkill.Contains('-TaskCompletionStep publish') | Should -BeTrue
        $publishSkill.Contains('-TaskCompletionStep documents') | Should -BeTrue
        $publishSkill.Contains('add_comment') | Should -BeFalse
        $documentSkill.Contains('-TaskCompletionStep documents') | Should -BeTrue
    }

    It "requires an explicit owned database access handoff before incompatible phases" {
        $skillTexts = @{}
        foreach ($skillId in @('itl-roctup-1c-data', 'itl-vanessa-ui-mcp', 'itl-performance', 'itl-remote-runner')) {
            $skillTexts[$skillId] = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\$skillId\SKILL.md") -Raw -Encoding UTF8
            $skillTexts[$skillId] | Should -Match '## Database Access Handoff'
            $skillTexts[$skillId] | Should -Match '(call-scoped guard|execution guard)'
            $skillTexts[$skillId] | Should -Match 'Never .*foreign holder'
            $skillTexts[$skillId] | Should -Not -Match 'finish_database_access'
        }

        $skillTexts['itl-roctup-1c-data'] | Should -Match 'Do not create or finish a retained database phase'
        $skillTexts['itl-vanessa-ui-mcp'] | Should -Match 'Do not create or finish a retained UI database phase'
        $skillTexts['itl-vanessa-ui-mcp'] | Should -Match 'fails twice without new evidence, change the route'
        $skillTexts['itl-vanessa-ui-mcp'] | Should -Match ([regex]::Escape('AGENTS.md → Completion and repeated obstacles'))
        $userRulesAppend = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'templates\USER-RULES.append.md')
        $userRulesAppend | Should -Match ([regex]::Escape('report `pending verification` only when the run is `off`, blocked or excluded by the user; a runnable `/itl-check` is the next step'))
        $overlayRoot = (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'templates\ai-rules-overlay\AGENTS.md')) -replace '\s+', ' '
        $overlayRoot | Should -Match '## Completion and repeated obstacles Authorized work ends when the deliverable and every check its task path selects have run'
        $overlayRoot | Should -Match 'For Gate 1 obtain standalone `syntaxcheck` / `syntaxcheck_file` evidence first\. ITL MCP hosts cannot validate by path \(`syntaxcheck_file`, `files`\); pass text\. The Code Checker syntax section never replaces Gate 1\.'
        foreach ($skillId in @('itl-performance', 'itl-remote-runner')) {
            $skillTexts[$skillId] | Should -Match 'bounded helper or (measurement|remote) job.*execution guard'
            $skillTexts[$skillId] | Should -Match 'without a generic recovery gate'
        }

        $userRules = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates\USER-RULES.append.md') -Raw -Encoding UTF8
        $userRules | Should -Match 'Let bounded database executions finish or cancel them through their exact owner'
        $userRules | Should -Match 'waiting-for-base.*normal serialization'
        $userRules | Should -Match 'Never stop a foreign or ambiguously identified 1C process'
        $userRules | Should -Match 'old database-access tickets as authority'
        $userRules | Should -Match 'execution-conflict.*exact external activity'
        $userRules | Should -Match 'without recovery or manual unlock'
    }

    It "documentation budgets keep review thresholds below hard limits" {
        $budgets = @(
            @{ path = "AGENTS.md"; maxWords = 1320; reviewApproxTokens = 2500; maxApproxTokens = 2550; rationale = "source-only maintainer rules retain semantic comparison and the selection/cost/reuse pointer. Publication, master/component release and frozen-repair rules move unchanged to on-demand docs/source-publication.md behind one trigger-and-route rule: 1437/2686 to 1300/2422 words/byte-4 proxy tokens (-137/-264), so maxWords decreases 1440 to 1320 and hard tokens 2800 to 2550. Review threshold and safety contracts remain" },
            @{ path = "templates\AGENTS.append.md"; maxWords = 80; reviewApproxTokens = 180; maxApproxTokens = 220; rationale = "small installed workflow bridge" },
            @{ path = ".agents\skills\1c-workflow\SKILL.md"; maxWords = 900; reviewApproxTokens = 1500; maxApproxTokens = 1850; rationale = "installed-project detailed router; the route to on-demand base-work.md changes 883/1822 to 891/1845 words/byte-4 proxy tokens, so hard tokens increase 1830 to 1850; earlier, the route to on-demand project-components.md changes 872/1797 to 883/1822 words/byte-4 proxy tokens (+11/+25), so hard tokens increase 1800 to 1830; review threshold and word limit remain" },
            @{ path = ".agents\skills\itl-user-guides\SKILL.md"; maxWords = 200; reviewApproxTokens = 350; maxApproxTokens = 375; rationale = "one new discovery description of 299 UTF-8 bytes (75 byte-4 proxy tokens); the full 1333-byte skill file is opened on demand, with zero new always-on MCP tool definitions" },
            @{ path = ".agents\skills\itl-document-change\SKILL.md"; maxWords = 650; reviewApproxTokens = 1000; maxApproxTokens = 1200; rationale = "explicit-only change documentation route keeps scope discovery, evidence boundaries, Russian Markdown/DOCX outputs and artifact handoff in one compact entrypoint" },
            @{ path = ".agents\skills\itl-publish-change-to-mantis\SKILL.md"; maxWords = 630; reviewApproxTokens = 900; maxApproxTokens = 1100; rationale = "explicit-only Mantis publication route keeps document preparation, candidate resolution, one-comment attachment, journal reconciliation and cleanup boundaries in one entrypoint" },
            @{ path = ".agents\skills\1c-workflow-fast\SKILL.md"; maxWords = 800; reviewApproxTokens = 1350; maxApproxTokens = 1630; rationale = "explicit direct CheckConfig intent adds 12 words and 28 byte-4 proxy tokens (738/1597 to 750/1625 words/tokens); hard tokens increase 1600 to 1630 for the required action/flag mapping. Review threshold, word budget and safety contracts remain; duplicated command-template guidance is removed" },
            @{ path = "templates\USER-RULES.append.md"; maxWords = 1345; reviewApproxTokens = 2300; maxApproxTokens = 2930; rationale ="ITL cadence needs an always-on USER override of generic Gate 6 and explicit production purpose, Release exception and deployment boundary. Proof and legacy details stay on demand; duplicated fast-router guidance is removed. Required routing changes 1132/2373 to 1164/2472 words/byte-4 proxy tokens (+32/+99), so maxWords 1160 to 1180 and hard tokens 2400 to 2500 preserve complete meaning; G4 qualified/private fallback and strict root eligibility remain mandatory. Remove only the duplicated no-default/only-relevant recall wording: the merged candidate keeps 1176 words (limit 1180) and 10088 raw UTF-8 bytes including CRLF and the independently queued 65-byte owner guidance. Hard proxy tokens increase 2500 to 2525 for required meaning, with measured named-encoding delta in G4 evidence; review threshold and runtime deadlines remain unchanged. Project-local artifact routing adds 10 words and 123 bytes: 1176/2522 to 1186/2553 words/byte-4 proxy tokens. Word limit increases 1180 to 1200 and hard proxy tokens 2525 to 2600; placement detail stays on demand. Required source-storage scope override adds 30 words and 83 byte-4 proxy tokens (1186/2553 to 1216/2636); raise hard limits to 1240 words/2700 tokens while retaining the review threshold and all prior rules; detailed capture and completion contracts stay on demand. R51 limits `pending verification` to an off, blocked or user-excluded run so a runnable `/itl-check` is not reported as a final state: 1232/2661 to 1251/2687 words/byte-4 proxy tokens (+19/+26); maxWords 1240 to 1255, token limits unchanged. Agents could not evaluate `explicitly qualified` scoped memory and fell back to local-only with a current binding; the deterministic `memory_status` bindingState check and Codex deferred search change 1251/2687 to 1275/2753 words/byte-4 proxy tokens (+24/+66), so maxWords 1255 to 1280 and hard tokens 2700 to 2760; review threshold unchanged. A pilot saved a user-confirmed decision as `candidate`, which recall never returns, and skipped a later standing condition; the verified-save rule and the pre-report `memory_status` candidate/capture checkpoint change 1275/2753 to 1305/2816 (+30/+63), so maxWords 1280 to 1310 and hard tokens 2760 to 2820; review threshold unchanged. A task must get its Mantis issue before work and end through one command, and an agent that never opened the reference would do neither; one paragraph with the pointer changes 1299/2807 to 1334/2889 (+35/+82), so maxWords 1310 to 1340 and hard tokens 2820 to 2900; order, approvals and phrases stay in on-demand task-completion.md. An agent read `unfiltered` as every suite and scheduled about 50 minutes for a display-only edit; stating that it means no filter arguments and that the change plan sets the scope changes 1299/2819 to 1308/2832 (+9/+13), so hard tokens 2820 to 2850; word limit and review threshold unchanged; both paragraphs together measure 1343/2902, so maxWords 1340 to 1345 and hard tokens 2900 to 2930" },
            @{ path = ".agents\skills\1c-workflow\references\workflow.md"; maxWords = 1000; reviewApproxTokens = 1600; maxApproxTokens = 1860; rationale = "on-demand command menu; the two repository transfer commands (/itl-repository-commit-review, /itl-repository-commit-auto) add 2 words and 62 CRLF bytes, 842/1795 to 844/1811 words/byte-4 proxy tokens (+2/+16), so hard tokens increase 1800 to 1830; review threshold unchanged; /itl-finish and the pointer to its reference change 844/1811 to 858/1840 (+14/+29), so hard tokens increase 1830 to 1860" },
            @{ path = ".agents\skills\1c-workflow\references\vanessa-tests.md"; maxWords = 1540; reviewApproxTokens = 2500; maxApproxTokens = 2800; rationale = "on-demand Vanessa authoring contract; conditional retained small-suite guidance changes the measured C4 guide from 1439/2618 to 1464/2656 words/byte-4 proxy tokens (+25/+38), so maxWords increases 1450 to 1475 with the same 11-word margin; review and hard token limits and runtime safety rules remain. A PM5 pilot scenario put fixture cleanup last and failed on its own leftover after an earlier failed run, so every later /itl-check failed; the rerunnable self-cleanup rule, scoped to data a rerun would find (fixed names or keys, receipts, changed settings), changes 1473/2682 to 1528/2765 (+55/+83), so maxWords increases 1475 to 1540; review and hard token limits remain" },
            @{ path = ".agents\skills\1c-workflow\references\vanessa-recipes.md"; maxWords = 1100; reviewApproxTokens = 2100; maxApproxTokens = 2400; rationale = "selective worked Vanessa recipes and runtime discovery bounds" }
        )

        foreach ($budget in $budgets) {
            $budget.reviewApproxTokens | Should -BeLessThan $budget.maxApproxTokens
            $path = Join-Path $RepoRoot $budget.path
            $text = Get-Content -Encoding UTF8 -Raw $path
            $wordCount = ([regex]::Matches($text, '\S+')).Count
            $approxTokens = [math]::Ceiling(([System.Text.Encoding]::UTF8.GetByteCount($text)) / 4)

            if ($approxTokens -gt $budget.reviewApproxTokens) {
                Write-Warning ("Documentation budget review threshold exceeded for '{0}': {1} > {2} approximate tokens ({3}). This is a review signal, not permission to remove required meaning." -f $budget.path, $approxTokens, $budget.reviewApproxTokens, $budget.rationale)
            }

            $wordCount | Should -BeLessOrEqual $budget.maxWords
            $approxTokens | Should -BeLessOrEqual $budget.maxApproxTokens
        }
    }

    It "keeps workflow-owned client context growth visible and attributable" {
        # Client attach/detach guidance adds 152 UTF-8 bytes to each master
        # surface (codex 33019 -> 33171); measured dev surfaces remain below
        # their existing limits.
        # Six OpenSpec routes add 253 UTF-8 bytes to each master surface;
        # ZCode/MiMo add two client rows. Keep the measured ceilings explicit.
        # The required itl-result production-purpose conditional adds 144 UTF-8
        # bytes (36 byte/4 proxy tokens) per dev surface: codex 50748 -> 50892.
        # USER precedence/proof rules remain separate; master is unchanged.
        $expectedRendered = @{
            "master/codex" = @{ files = 24; maxBytes = 33424 }
            "master/kilocode" = @{ files = 12; maxBytes = 32270 }
            "master/claude-code" = @{ files = 12; maxBytes = 32114 }
            "master/cursor" = @{ files = 12; maxBytes = 32114 }
            "master/opencode" = @{ files = 13; maxBytes = 43143 }
            "master/kimi" = @{ files = 12; maxBytes = 32367 }
            "master/qwen" = @{ files = 12; maxBytes = 32114 }
            "master/command-code" = @{ files = 12; maxBytes = 32114 }
            "master/cline" = @{ files = 12; maxBytes = 32367 }
            "master/zcode" = @{ files = 12; maxBytes = 32114 }
            "master/mimocode" = @{ files = 12; maxBytes = 32114 }
            "master/pi" = @{ files = 12; maxBytes = 32114 }
            "dev/codex" = @{ files = 30; maxBytes = 50892 }
            "dev/kilocode" = @{ files = 15; maxBytes = 49488 }
            "dev/claude-code" = @{ files = 15; maxBytes = 49308 }
            "dev/cursor" = @{ files = 15; maxBytes = 49308 }
            "dev/opencode" = @{ files = 16; maxBytes = 62748 }
            "dev/kimi" = @{ files = 15; maxBytes = 49605 }
            "dev/qwen" = @{ files = 15; maxBytes = 49308 }
            "dev/command-code" = @{ files = 15; maxBytes = 49308 }
            "dev/cline" = @{ files = 15; maxBytes = 49605 }
            "dev/zcode" = @{ files = 15; maxBytes = 49308 }
            "dev/mimocode" = @{ files = 15; maxBytes = 49308 }
            "dev/pi" = @{ files = 15; maxBytes = 49308 }
        }

        # Refresh continuation adds 1030 bytes across two on-demand routines:
        # preserve foreign work, recover autonomously, and give concrete
        # decision options. Keep this measured delta additive to other owners'
        # baseline changes; detailed recovery stays in branch-lifecycle.md.
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].maxBytes += 1030
        }

        # Lifecycle Git continuation adds two on-demand routes per surface:
        # +518 UTF-8 bytes (+496 for native OpenCode master). These are additive
        # to the retained refresh/result deltas above; no contract is removed.
        foreach ($key in $expectedRendered.Keys) {
            $expectedRendered[$key].maxBytes += $(if ($key -eq 'master/opencode') { 496 } else { 518 })
        }

        # The shared routine contract adds one transport sentence for an
        # externalized blockerAction: +151 UTF-8 bytes (~38 byte/4 proxy
        # tokens) per routine file, i.e. one invocation loads +151 bytes;
        # surfaces grow by 10 files (+1510) on master and 13 (+1963) on dev.
        # Without it a large user decision would be invisible to the agent.
        foreach ($key in $expectedRendered.Keys) {
            $expectedRendered[$key].maxBytes += $(if ($key -like 'master/*') { 1510 } else { 1963 })
        }

        # Additive client-membership rollout changes only itl-update-workflow:
        # 1478 -> 1930 LF UTF-8 bytes, +452 on all 24 rendered surfaces.
        # The command is loaded on demand; root instructions and file counts
        # are unchanged. Named encodings: cl100k_base 341 -> 405 (+64),
        # o200k_base 333 -> 400 (+67), not a claim about a model tokenizer.
        # The new master/codex ceiling is 34394 for 34174 measured bytes:
        # the old 220-byte headroom is retained, not increased. Grant this
        # fixed delta only when that rollout contract is actually present.
        $updateTemplate = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot '.agents/skills/1c-workflow/kilo-command-templates/common/itl-update-workflow.md.template')
        if ($updateTemplate.Contains("It adds master's attached clients")) {
            foreach ($instruction in @(
                'the helper then rolls out the package to registered development worktrees under their existing locks',
                "It adds master's attached clients to each branch's configured set, preserving additional branch clients, their settings, and unrelated staged/unstaged/untracked work",
                'Rules, skills, agents, commands and MCP are installed for the resulting set with branch-local paths',
                'Only updater-owned tracked changes are committed; it does not push or refresh a database',
                'follow its named branch continuation',
                'A pending branch transaction finishes its recorded client set before a new transaction adds missing master clients',
                'do not edit receipts or expand snapshots manually',
                'Detach is not propagated',
                'refresh is a separate operation'
            )) {
                $updateTemplate | Should -Match ([regex]::Escape($instruction))
            }
            # Catalog project selection adds one on-demand continuation:
            # 1930 -> 2346 LF UTF-8 bytes, +416 (~104 byte/4 proxy tokens) on
            # all 24 rendered surfaces. Without it an unbound update stops on
            # a required user choice the agent cannot route back to the user;
            # 137 of those bytes keep the full list out of a choice widget
            # that showed only one recommended project in a real update.
            $catalogSelectionBytes = 0
            if ($updateTemplate.Contains('blockerClassification=catalog-project-selection')) {
                $updateTemplate | Should -Match ([regex]::Escape('repeat the same command with `-CatalogProjectId <id>`; never choose one yourself'))
                $updateTemplate | Should -Match ([regex]::Escape('without shortening it for a choice widget'))
                $catalogSelectionBytes = 416
            }
            [System.Text.Encoding]::UTF8.GetByteCount($updateTemplate.Replace("`r`n", "`n")) | Should -BeLessOrEqual (1930 + $catalogSelectionBytes)
            foreach ($key in $expectedRendered.Keys) {
                $expectedRendered[$key].maxBytes += 452 + $catalogSelectionBytes
            }
        }

        # One on-demand dev command adds 177 UTF-8 bytes for the assessment,
        # diagnostic continuation and report routing (3711 -> 3888).
        # Keep detailed evidence rules in the on-demand verification reference.
        $repairTemplate = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot '.agents/skills/1c-workflow/kilo-command-templates/dev/itl-verify-fix.md.template')
        $repairTemplate | Should -Match 'fifth accounted attempt'
        $repairTemplate | Should -Match 'three unsuccessful fixes'
        [Text.Encoding]::UTF8.GetByteCount($repairTemplate.Replace("`r`n", "`n").TrimEnd("`n")) | Should -BeLessOrEqual 3888
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].maxBytes += 177
        }

        # The renderer owns the long-run rule: 14 long templates carry one
        # ITL_LONG_RUN marker instead of their own timeout_ms paragraph.
        # timeout_ms clients shrink by 206 bytes on master; dev grows by 476
        # because fork/sync-branches/verify-fix now state the complete rule
        # instead of a bare "timeout_ms >= 3900000 when supported". Claude Code
        # caps its foreground timeout at 600000 ms, so it receives the
        # background-notification rule instead: master +378, dev +1762. The
        # rule loads only with an invoked command (about +140 bytes each).
        foreach ($key in @($expectedRendered.Keys)) {
            if ($key -eq 'master/claude-code') { $expectedRendered[$key].maxBytes += 378 }
            elseif ($key -eq 'dev/claude-code') { $expectedRendered[$key].maxBytes += 1762 }
            elseif ($key -like 'dev/*') { $expectedRendered[$key].maxBytes += 476 }
        }

        # Repository transfer adds two on-demand dev commands, loaded only when
        # invoked (openspec add-configuration-repository-transfer): Codex renders
        # a skill and agents/openai.yaml per command (+4 files), other clients one
        # file each (+2); measured +8921..+9189 bytes per client.
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].files += $(if ($key -eq 'dev/codex') { 4 } else { 2 })
            $expectedRendered[$key].maxBytes += 9200
        }

        # The transfer queue adds two rules to both transfer commands: waiting for
        # another branch is normal, and a transfer that cannot continue after apply
        # is released at once (openspec queue-repository-transfers). Measured
        # +208 bytes per command, +416 per client, loaded only when invoked.
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].maxBytes += 416
        }

        # Task completion adds one on-demand dev command of 3264..3380 bytes, and
        # both transfer commands name the approval setting and the Mantis issue
        # (+237 bytes each; openspec add-task-completion-policy). Order, approvals
        # and phrases stay in references/task-completion.md.
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].files += $(if ($key -eq 'dev/codex') { 2 } else { 1 })
            $expectedRendered[$key].maxBytes += 3860
        }

        # Both transfer commands refresh onto the branch ahead of them and name the
        # section with its rules (openspec shorten-repository-transfer-queue).
        # Measured +53 bytes per command, +106 per client, loaded only when invoked.
        foreach ($key in @($expectedRendered.Keys | Where-Object { $_ -like 'dev/*' })) {
            $expectedRendered[$key].maxBytes += 106
        }

        $rendered = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            foreach ($surface in @("master", "dev")) {
                function Get-ItlCommandSurface { return $surface }
                foreach ($client in @(Get-SupportedAgentTargets)) {
                    $files = Get-ItlExpectedSurfaceFiles -Client $client -SourceRoot $RepoRoot
                    $bytes = 0
                    foreach ($relativePath in @($files.Keys)) {
                        $bytes += [System.Text.Encoding]::UTF8.GetByteCount([string]$files[$relativePath])
                    }
                    [pscustomobject]@{
                        key = "$surface/$client"
                        files = $files.Count
                        bytes = $bytes
                    }
                }
            }
        }

        @($rendered).Count | Should -Be $expectedRendered.Count
        foreach ($item in @($rendered)) {
            $expectedRendered.ContainsKey($item.key) | Should -BeTrue
            $item.files | Should -Be $expectedRendered[$item.key].files
            $item.bytes | Should -BeLessOrEqual $expectedRendered[$item.key].maxBytes
        }

        $catalogs = @(
            @{ path = ".agents\skills\1c-workflow\assets\ondemand-mcp\catalogs\roctup-v1.10.0.json"; tools = 13; maxBytes = 97511 },
            @{ path = ".agents\skills\1c-workflow\assets\ondemand-mcp\catalogs\vanessa-ui-v0.6.5-va-1.2.043.42.json"; tools = 38; maxBytes = 110132 }
        )
        foreach ($catalog in $catalogs) {
            $path = Join-Path $RepoRoot $catalog.path
            $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
            $document = $raw | ConvertFrom-Json
            @($document.tools).Count | Should -Be $catalog.tools
            [System.Text.Encoding]::UTF8.GetByteCount($raw) | Should -BeLessOrEqual $catalog.maxBytes
        }

        $runnerText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\run-itl-command.ps1") -Raw -Encoding UTF8
        $runnerText | Should -Match 'summaryText\.Length -gt 4000'
        $evidenceText = Get-Content -LiteralPath (Join-Path $RepoRoot "docs\workflow-maintainability-evidence.md") -Raw -Encoding UTF8
        $evidenceNormalized = $evidenceText -replace '\s+', ' '
        foreach ($marker in @(
            'ceil(bytes/4)',
            '2,105 bytes for ROCTUP',
            '2,117 bytes for Vanessa UI',
            'did not spend model tokens',
            'Source code changes outside these surfaces incur no new context step'
        )) {
            $evidenceNormalized | Should -Match ([regex]::Escape($marker))
        }
    }

    It 'accepts rewording of the orphan gate rule and rejects removal of its anchor' {
        $anchor = '<a id="delivery-orphan-gate-wait"></a>'
        $original = "$anchor`r`n`r`nA duplicate waits while the orphan gate is alive."
        $reworded = "$anchor`n`nThe next publication waits for the orphan gate to finish."
        { Assert-DeliveryOrphanGateWaitAnchor -Text $original } | Should -Not -Throw
        { Assert-DeliveryOrphanGateWaitAnchor -Text $reworded } | Should -Not -Throw
        { Assert-DeliveryOrphanGateWaitAnchor -Text ($reworded.Replace($anchor, '')) } |
            Should -Throw '*delivery-orphan-gate-wait*'
    }

    It "keeps root AGENTS source-only and enforces accumulated delivery defaults" {
        $agentsText = Get-Content -LiteralPath (Join-Path $RepoRoot "AGENTS.md") -Raw -Encoding UTF8
        $agentsText | Should -Match "source repository"
        $agentsText | Should -Match "not installed-project guidance"
        $agentsText | Should -Match ([regex]::Escape('Never add this root `AGENTS.md` to bootstrap or `update-workflow` managed-copy lists'))
        $qualityText = Get-Content -LiteralPath (Join-Path $RepoRoot "docs\local-quality-gate.md") -Raw -Encoding UTF8
        foreach ($marker in @('до получения plan', 'Invoke-TestPowerShellFile')) {
            $qualityText | Should -Match ([regex]::Escape($marker))
        }
        Assert-DeliveryOrphanGateWaitAnchor -Text $qualityText
        $agentsText | Should -Match "ITL owns project bootstrap and lifecycle"
        $agentsText | Should -Match ([regex]::Escape('controlled `ai_rules_1c` fork owns'))
        $agentsText | Should -Match ([regex]::Escape("scripts/source-delivery.ps1 -Action RegisterChange"))
        # Publication rules load on demand from one owner; AGENTS keeps the trigger and the route.
        $publicationText = Get-Content -LiteralPath (Join-Path $RepoRoot "docs\source-publication.md") -Raw -Encoding UTF8
        # Stable identifiers only (source-check-derivation): rewording a rule keeps these.
        $agentsText | Should -Match ([regex]::Escape('`docs/source-publication.md`'))
        foreach ($identifier in @('scripts/source-delivery.ps1 -Action PublishDevelop', 'scripts/source-delivery.ps1 -Action PromoteRelease',
            'scripts/source-delivery.ps1 -Action ReleaseMaster', '`itl-ondemand-mcp`', '`scripts/source-repair.ps1`', '`-RequireRelease`', '`server-reset`')) {
            $publicationText | Should -Match ([regex]::Escape($identifier))
        }
        # Publication-only procedures load from the publication route, not the everyday gate guide.
        $publicationText | Should -Match ([regex]::Escape('`docs/source-publication-reference.md`'))
        $qualityText | Should -Match ([regex]::Escape('(source-publication-reference.md)'))
        $agentsText | Should -Match ([regex]::Escape('follow the blocking policy in `docs/package-architecture.md`'))
        $architectureText = Get-Content -LiteralPath (Join-Path $RepoRoot "docs\package-architecture.md") -Raw -Encoding UTF8
        $architectureNormalized = $architectureText -replace '\s+', ' '
        foreach ($marker in @(
            'simplest coherent architecture',
            'behavioral invariant has one authoritative owner',
            'stateless contract',
            'Runtime authority',
            'Normal architecture work does not require a separate approval',
            'existing database-access coordinator is the authoritative owner',
            'After two repair cycles',
            'Windows Server 2019 or later',
            'standard user token',
            'Always-on installed instructions',
            'Source-only maintainer rules are measured separately'
        )) {
            $architectureNormalized | Should -Match ([regex]::Escape($marker))
        }
        $architectureText | Should -Match ([regex]::Escape('A runtime check may block only when continuing can lose data, mutate the wrong target, violate an explicit safety boundary, or produce false success or verification evidence'))
        $architectureText | Should -Match ([regex]::Escape('Every other diagnostic discrepancy is `WARN`, not `FAIL`'))
        $architectureText | Should -Match ([regex]::Escape("ITL may duplicate one only after a reproduced cross-boundary failure"))
        $architectureText | Should -Match ([regex]::Escape("Capability checks use only the minimum prerequisites needed to perform the operation"))
        $architectureText | Should -Match ([regex]::Escape("integrity does not participate in capability detection unless exact identity is itself required for execution"))
        $agentsText | Should -Match ([regex]::Escape('fresh passed `/itl-check`'))
        foreach ($relativePath in @(
            ".agents/skills/1c-workflow/SKILL.md",
            "AGENT-INSTALL.md",
            "docs/ai-rules-fork-upgrades.md",
            "docs/local-quality-gate.md",
            "docs/release-checklist.md",
            "docs/source-publication.md",
            "docs/source-publication-reference.md"
        )) {
            Test-Path -LiteralPath (Join-Path $RepoRoot $relativePath) -PathType Leaf | Should -BeTrue
        }
        $agentsText | Should -Match 'Read-only source maintenance.*does not run `Targeted`, `Smoke`, `Full`, `Develop`, or `Release`'
        $agentsText | Should -Match 'Do not run a broad gate merely because a chat is ending'
        $agentsText | Should -Match 'Batch directly owned tests following `docs/local-quality-gate.md`; avoid unchanged reruns'
        foreach ($marker in @('Group related edits before checking them', 'Repeat passed checks only when their relevant inputs changed', 'a turn or context boundary is not a delivery boundary', 'never pre-run it manually', 'Keep the required final gates and their assertions intact')) {
            ($qualityText -replace '\s+', ' ') | Should -Match ([regex]::Escape($marker))
        }
        $agentsText | Should -Match '`Fast` is a deprecated alias for `Smoke`'
        $agentsText | Should -Match 'Do not ask which gate to run'
        $agentsText | Should -Match 'Do not activate them for source-repository maintenance'
        $agentsText | Should -Match 'separate installed project whose root the user identifies'
        $agentsText | Should -Match 'targeted `rg`.*one matching contract or reference'
        $agentsText | Should -Match 'Widen one layer only for a concrete gap'
        $agentsText | Should -Match 'Browse or use MCP only when external or current state is required'
        $agentsText | Should -Match 'one invariant has one authoritative owner'
        $agentsText | Should -Match 'Shared stateless contracts.*normal within authority'
        $agentsText | Should -Match 'widening shared runtime authority.*obtain architecture checkpoint'
        $agentsText | Should -Match 'file count is not a trigger'
        $agentsText | Should -Match 'Windows 10, Windows 11, and Windows Server 2019\+'
        $agentsText | Should -Match 'without elevation in local and terminal sessions'
        $agentsText | Should -Match 'always-on instructions, tool schemas, and routine output bounded and on demand'
        $agentsText | Should -Match 'minimize tokens without weakening'
        foreach ($field in @('developPublished=true', 'dependenciesInstallable=true', 'masterReleased=false', 'masterReleased=true')) {
            $qualityText | Should -Match ([regex]::Escape($field))
        }
        $agentsText | Should -Match 'budgets protect routing and readability'
        $agentsText | Should -Match 'Never delete, weaken, or telegraphically compress safety, verification, or behavioral contracts merely to pass a budget'
        $agentsText | Should -Match 'update the explicit limit with a short rationale and measured context delta in the same change'
        $agentsText | Should -Match 'compare its trigger, required action or prohibition, exceptions, precedence, and failure outcome'
        $agentsText | Should -Match 'A review warning calls for inspection, not compression'
        $architectureNormalized | Should -Match 'Record intended semantic changes in the change description'
        $architectureNormalized | Should -Match 'Text or marker assertions protect selected anchors but do not prove semantic equivalence'

        $installText = Get-Content -LiteralPath (Join-Path $RepoRoot "AGENT-INSTALL.md") -Raw -Encoding UTF8
        $installNormalized = $installText -replace '\s+', ' '
        foreach ($marker in @(
            '## Supported Windows environments',
            'standard, non-elevated user',
            'Windows 10',
            'Windows 11',
            'Windows Server 2019',
            'local desktop sessions and terminal-server sessions',
            'Administrative host provisioning is optional and separately invoked',
            'must fail with actionable setup guidance, not silently degrade'
        )) {
            $installNormalized | Should -Match ([regex]::Escape($marker))
        }

        foreach ($skillId in @('1c-workflow', '1c-workflow-fast')) {
            $skillText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\$skillId\SKILL.md") -Raw -Encoding UTF8
            $skillText | Should -Match 'description:.*installed ITL 1C projects'
            $skillText | Should -Match 'Never use for development, review, tests, or docs of the 1c-agent-workflow source repository'
        }
    }

    It "agent guidance references stay resolvable" {
        $workflowIndexText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md")
        foreach ($topic in @("init-setup.md", "mcp.md", "branch-lifecycle.md", "verification-result.md")) {
            $workflowIndexText | Should -Match ([regex]::Escape($topic))
        }
        $workflowIndexText | Should -Match "Open only the matching topic file"
        $referenceRoot = Join-Path $RepoRoot '.agents/skills/1c-workflow/references'
        $topics = @([regex]::Matches($workflowIndexText, '(?m)^- `(?<topic>[^`\r\n]+\.md)`:'))
        $topics.Count | Should -BeGreaterThan 0
        foreach ($topic in $topics) {
            $target = $topic.Groups['topic'].Value
            (Test-Path -LiteralPath (Join-Path $referenceRoot $target) -PathType Leaf) | Should -BeTrue -Because "workflow.md references missing topic $target"
        }
        foreach ($client in @('Codex', 'Kilo Code', 'Claude Code', 'Cursor', 'OpenCode', 'Kimi Code', 'Qwen Code', 'Command Code', 'Cline', 'Pi')) {
            $workflowIndexText | Should -Match ([regex]::Escape($client))
        }
        $workflowIndexText | Should -Match 'capability registry'
        $workflowIndexText | Should -Match ('(?i)' + [regex]::Escape('never promise universal `/opsx*`'))

        $userRulesText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\USER-RULES.append.md")
        $userRulesText | Should -Match "Search hygiene"
        $userRulesText | Should -Match ([regex]::Escape(".agent-1c/runs/"))
        $userRulesText | Should -Match ([regex]::Escape("build/test-results/"))

        $installedSkillIds = @("1c-workflow", "1c-workflow-fast", "product-docs", "itl-user-guides", "itl-roctup-1c-data", "itl-vanessa-ui-mcp", "itl-remote-runner", "itl-remote-agent", "itl-performance", "itl-document-change", "itl-publish-change-to-mantis")
        $skillReferences = [regex]::Matches($userRulesText, '\.agents/skills/([^/]+)/SKILL\.md') | ForEach-Object { $_.Groups[1].Value }
        foreach ($skillId in $skillReferences) {
            $installedSkillIds | Should -Contain $skillId
        }
        foreach ($marker in @(
            'shared across projects, not project memory',
            'verified, non-confidential facts safe and useful across unrelated projects',
            # An agent cannot evaluate "explicitly qualified"; pilots fell back
            # to local-only memory with a current binding (2026-11-06).
            'Scoped `scoped-cognee-memory-v1` is qualified when `itl-scoped-cognee` `memory_status` returns `bindingState=current`',
            'search `ALL_TOOLS` for `itl_scoped_cognee`',
            'follow `project-memory.md` recall/save gates',
            'ITL private continuation/pending',
            'retain all four root `memory.md` criteria',
            'Otherwise keep the installed project-local fallback',
            # The 2026-11-08 pilot saved a user decision as an unreachable
            # candidate and never captured a later standing condition.
            'Qualified saves of user-confirmed decisions/corrections use `verified` with evidence; `recall` omits `candidate`',
            'Before a 1C change''s final report, repeat that status call: resolve its `candidates` and save uncaptured corrections/standing conditions',
            'correction capture never requires shared `remember`',
            'Shared `recall` requires relevant cross-project platform/tooling/workflow/team knowledge',
            'verify results against the current project',
            '`templatesearch` is unaffected'
        )) {
            $userRulesText | Should -Match ([regex]::Escape($marker))
        }
    }

    It "routes explicit routines before the fast and detailed workflow routers" {
        $workflowSkill = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\SKILL.md") -Raw -Encoding UTF8
        $fastSkill = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow-fast\SKILL.md") -Raw -Encoding UTF8
        $agentsTemplate = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\AGENTS.append.md") -Raw -Encoding UTF8
        $userRulesTemplate = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\USER-RULES.append.md") -Raw -Encoding UTF8

        foreach ($text in @($workflowSkill, $fastSkill, $agentsTemplate, $userRulesTemplate)) {
            $text | Should -Match 'Explicit generated `itl-\*` skills run alone'
        }
        $workflowSkill | Should -Match 'description:.*Route non-routine work.*routine status.*1c-workflow-fast.*explicit generated itl-\* skill'
        $fastSkill | Should -Match 'description:.*Route routine natural-language requests.*Explicit generated itl-\* skills run alone'
        $fastSkill | Should -Match ([regex]::Escape('explicit full `CheckConfig` request: `check-dev-branch -ResultPurpose production`'))
        $userRulesTemplate | Should -Match ([regex]::Escape('Only explicit working-infobase preparation or a direct full `CheckConfig` request uses `-ResultPurpose production`'))
        $fastSkill | Should -Match 'requiredAction=/itl-verify-fix.*explicit `itl-verify-fix` wrapper.*If that surface is unavailable.*full `1c-workflow`'
        $agentsTemplate | Should -Match 'routine natural-language lifecycle requests.*use only.*1c-workflow-fast/SKILL.md'
        $agentsTemplate | Should -Match '1c-workflow/SKILL.md` plus one matching reference only'
        $userRulesTemplate | Should -Match 'other routine requests use only `1c-workflow-fast`'
        $userRulesTemplate | Should -Match 'helper-directed recovery without an explicit wrapper'
    }

    It "requires Enterprise failure and stall diagnosis to use fresh event-log evidence before Out" {
        $rulesText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\USER-RULES.append.md")
        $lifecycleText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\branch-lifecycle.md")
        $authoringText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\vanessa-authoring.md")

        foreach ($text in @($rulesText, $lifecycleText)) {
            $text | Should -Match '(Enterprise failure|failed, timed-out, or .*Enterprise)'
            $text | Should -Match 'fresh branch `1Cv8Log` entries'
            $text | Should -Match 'process.*progress.*expected duration'
            $text | Should -Match '`/Out`.*secondary'
            $text | Should -Match '(stop waiting|do not wait only) for the hard timeout'
            $text | Should -Match 'never kill arbitrary 1C PIDs'
        }

        $authoringText | Should -Match 'status\.json.*JUnit.*error directory.*event-log.*vanessa\.log.*TestClient `/Out`'
        $authoringText | Should -Match '`/Out` as supplementary.*Enterprise may leave it empty'
    }

    It "keeps README as a compact source-repository entrypoint" {
        $readmeText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "README.md")
        ([regex]::Matches($readmeText, '\S+')).Count | Should -BeLessOrEqual 350
        $firstSection = [regex]::Match($readmeText, '(?m)^## (?<title>[^\r\n]+)\r?$')
        $firstSection.Success | Should -BeTrue
        $firstSection.Groups['title'].Value | Should -Be 'Быстрый старт'
        $readmeText | Should -Match 'обычной инициализации.*стабильного канала.*`master`'
        $readmeText | Should -Match ([regex]::Escape('https://raw.githubusercontent.com/xmentosx/1c-agent-workflow/master/AGENT-INSTALL.md'))
        $readmeText | Should -Match 'канала разработки.*`develop`.*отдельную команду'
        $readmeText | Should -Match ([regex]::Escape('https://raw.githubusercontent.com/xmentosx/1c-agent-workflow/develop/AGENT-INSTALL.md'))
        foreach ($client in @('Codex', 'Kilo Code', 'Claude Code', 'Cursor', 'OpenCode', 'Kimi Code', 'Qwen Code', 'Command Code', 'Cline', 'Pi')) {
            $readmeText | Should -Match ([regex]::Escape($client))
        }
        $readmeText | Should -Not -Match ([regex]::Escape('generic `other`'))
        $readmeText | Should -Not -Match "multi-client"
        $readmeText | Should -Not -Match "OpenSpec workspace и правила устанавливаются"
        foreach ($forbidden in @('VANESSA-TESTS-GUIDE', 'advanced-actions.md', '.agents/skills/1c-workflow/references/', '/itl-check')) {
            $readmeText | Should -Not -Match ([regex]::Escape($forbidden))
        }
        foreach ($relativePath in @(
            'docs/itl-workflow/PROJECT-WORKFLOW.ru.md',
            'docs/itl-workflow/FEATURE-DEVELOPMENT.ru.md',
            'docs/itl-workflow/MODES-AND-SETTINGS.ru.md',
            'docs/itl-workflow/DEV-ENV-REFERENCE.ru.md'
        )) {
            $readmeText | Should -Match ([regex]::Escape($relativePath))
            (Test-Path -LiteralPath (Join-Path $RepoRoot ($relativePath -replace '/', '\'))) | Should -BeTrue
        }
    }

    It "documents every active dev env key and the user-facing mode defaults" {
        $envTemplateText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'templates\dev.env.example')
        $envReferenceText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'docs\itl-workflow\DEV-ENV-REFERENCE.ru.md')
        $modesText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'docs\itl-workflow\MODES-AND-SETTINGS.ru.md')
        $keys = [regex]::Matches($envTemplateText, '(?m)^(?:#\s*)?(?<key>[A-Z][A-Z0-9_]*)=') | ForEach-Object { $_.Groups['key'].Value } | Select-Object -Unique
        foreach ($key in $keys) {
            $envReferenceText | Should -Match ([regex]::Escape("``$key``"))
        }
        $envTemplateText | Should -Match '(?m)^DEBUG_FAST_PATH=standard\r?$'
        $envTemplateText | Should -Match '(?m)^CAVEMAN=auto\r?$'
        $envTemplateText | Should -Not -Match '(?m)^CAVEMAN_LEVEL='
        $envTemplateText | Should -Match '(?m)^ITL_ROUTINE_MODE=off\r?$'
        foreach ($marker in @(
            'VERIFICATION_DEPTH=standard', 'UI_TESTING=essential', 'ORCHESTRATION=standard',
            'CAVEMAN=auto', 'DEPENDENCY_MODE=fresh', 'VERIFICATION_POLICY=warn',
            '/litemode', '/itl-litemode', '/rulesmodel', 'rtk', 'modelTiersByClient', 'ITL_ROUTINE_MODE=off',
            'AGENT_MODEL=', 'SUPPORT_GUARD=deny', 'agent-browser', 'Windows-MCP'
        )) {
            $modesText | Should -Match ([regex]::Escape($marker))
        }
    }

    It "keeps user-documentation links local and resolvable" {
        $docPaths = @(
            'README.md',
            'docs\itl-workflow\PROJECT-WORKFLOW.ru.md',
            'docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md',
            'docs\itl-workflow\MODES-AND-SETTINGS.ru.md',
            'docs\itl-workflow\DEV-ENV-REFERENCE.ru.md'
        )
        foreach ($relativePath in $docPaths) {
            $path = Join-Path $RepoRoot $relativePath
            $text = Get-Content -Encoding UTF8 -Raw $path
            $text | Should -Not -Match ([regex]::Escape('.agents/skills/'))
            foreach ($match in [regex]::Matches($text, '\[[^\]]+\]\((?<target>[^)#]+)(?:#[^)]*)?\)')) {
                $target = $match.Groups['target'].Value
                if ($target -match '^[a-z]+:' -or $target.StartsWith('#')) { continue }
                $resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $path) ($target -replace '/', '\')))
                (Test-Path -LiteralPath $resolved -PathType Leaf) | Should -BeTrue -Because "$relativePath links to $target"
            }
        }
    }

    It "keeps the Russian user guides ordered from workflow overview to reference detail" {
        $projectWorkflow = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\PROJECT-WORKFLOW.ru.md")
        $featureWorkflow = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md")
        $modes = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\MODES-AND-SETTINGS.ru.md")
        $envReference = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\DEV-ENV-REFERENCE.ru.md")

        $projectWorkflow.IndexOf("## За пять минут") | Should -BeLessThan $projectWorkflow.IndexOf("## Модель проекта")
        $projectWorkflow | Should -Match '(?s)```text.*master.*itldev/<имя-ветки>.*?/itl-check.*?/itl-result.*?```'
        $projectWorkflow | Should -Match "полные пути"
        $projectWorkflow | Should -Match "коммит только из разрешённых updater-путей"
        $featureWorkflow.IndexOf("## Процесс целиком") | Should -BeLessThan $featureWorkflow.IndexOf("## Перед началом")
        $featureWorkflow | Should -Match '(?s)```text.*quick-fix.*full-cycle.*OpenSpec.*?/itl-check.*?/itl-result.*?```'
        $modes.IndexOf("## Что использовать обычно") | Should -BeLessThan $modes.IndexOf("## Kilo Browser Automation")
        $envReference | Should -Match '(?s)```text.*нужно изменить поведение.*точному имени ключа.*?```'
    }

    It 'keeps the local gate output under ignored build test-results path' {
        $checkText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'scripts\check.ps1')
        $testScriptText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'scripts\test.ps1')
        Test-Path -LiteralPath (Join-Path $RepoRoot '.github\workflows\ci.yml') | Should -BeFalse
        $checkText | Should -Match ([regex]::Escape('build\test-results\local'))
        $checkText | Should -Match 'run-pester-shard\.ps1'
        $checkText | Should -Match 'pester-selection-plan\.json'
        $checkText | Should -Match 'pester\.xml'
        $testScriptText | Should -Match 'New-PesterConfiguration'
        $testScriptText | Should -Match 'TestResult\.OutputPath'

        $gitignoreText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot '.gitignore')
        $templateIgnoreText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot 'templates\gitignore.append')
        $gitignoreText | Should -Match '(?m)^testResults\.xml\r?$'
        $templateIgnoreText | Should -Match '(?m)^testResults\.xml\r?$'
        $templateIgnoreText | Should -Match 'build/test-results/'
    }

    It "has context-specific Kilo command templates for the public surface" {
        $templateRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates"
        $expected = @{
            common = @("itl.md.template", "itl-clean.md.template", "itl-litemode.md.template", "itl-status.md.template", "itl-sync-master.md.template", "itl-update-workflow.md.template")
            master = @("itl-delete-branch.md.template", "itl-new-config-branch.md.template", "itl-new-extension-branch.md.template", "itl-refresh-all.md.template", "itl-repository-mode.md.template", "itl-switch-client.md.template")
            dev = @("itl-check.md.template", "itl-finish.md.template", "itl-fork-branch.md.template", "itl-lock-objects.md.template", "itl-refresh.md.template", "itl-refresh-lite.md.template", "itl-repository-commit-auto.md.template", "itl-repository-commit-review.md.template", "itl-reset-branch.md.template", "itl-result.md.template", "itl-sync-branches.md.template", "itl-verify-fix.md.template")
        }

        foreach ($setName in $expected.Keys) {
            $setPath = Join-Path $templateRoot $setName
            (Test-Path -LiteralPath $setPath -PathType Container) | Should -Be $true
            $actual = @(Get-ChildItem -LiteralPath $setPath -File -Filter "itl*.md.template" | Sort-Object Name | Select-Object -ExpandProperty Name)
            $actual | Should -Be @($expected[$setName] | Sort-Object)
        }

        @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md" -ErrorAction SilentlyContinue).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "opsx*.md" -ErrorAction SilentlyContinue).Count | Should -Be 0
        @(& git -C $RepoRoot ls-files -- ".kilo/commands/itl*.md").Count | Should -Be 0
    }

    It "uses only helper actions that are declared in the Action ValidateSet" {
        $match = [regex]::Match($HelperText, '(?s)\[ValidateSet\((.*?)\)\]\s*\[string\]\$Action')
        $match.Success | Should -Be $true
        $quote = [string]([char]34)
        $actionPattern = [regex]::Escape($quote) + "(.+?)" + [regex]::Escape($quote)
        $allowedActions = @([regex]::Matches($match.Groups[1].Value, $actionPattern) | ForEach-Object { $_.Groups[1].Value })

        $wrapperFiles = Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template"
        foreach ($file in $wrapperFiles) {
            $text = Get-Content -Encoding UTF8 -Raw $file.FullName
            $actionMatch = [regex]::Match($text, "-Action\s+(\S+)")
            if ($actionMatch.Success) {
                ($allowedActions -contains $actionMatch.Groups[1].Value) | Should -Be $true
            }
        }
    }

    It "keeps ITL command descriptions Russian and agent actions English" {
        $templateRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates"
        $wrapperFiles = Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Filter "itl*.md.template"
        foreach ($file in $wrapperFiles) {
            $text = Get-Content -Encoding UTF8 -Raw $file.FullName
            $description = [regex]::Match($text, '(?m)^description:\s*(.+)$')
            $description.Success | Should -Be $true
            $description.Groups[1].Value | Should -Match '[А-Яа-яЁё]'
        }

        $itl = Get-Content -Encoding UTF8 -Raw (Join-Path $templateRoot "common\itl.md.template")
        $result = Get-Content -Encoding UTF8 -Raw (Join-Path $templateRoot "dev\itl-result.md.template")
        $update = Get-Content -Encoding UTF8 -Raw (Join-Path $templateRoot "common\itl-update-workflow.md.template")
        # Agent references are English. Russian stays only in fenced or inline
        # code (user-facing examples, Gherkin), quoted user phrases ("..." or
        # curly quotes) and single 1C identifiers; two adjacent Cyrillic words
        # outside them are prose.
        foreach ($reference in Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\references") -Filter "*.md") {
            $prose = Get-Content -Encoding UTF8 -Raw $reference.FullName
            $prose = [regex]::Replace($prose, '(?s)```.*?```', '')
            $prose = [regex]::Replace($prose, '`[^`\r\n]*`', '')
            $prose = [regex]::Replace($prose, '“[^”\r\n]*”|"[^"\r\n]*"', '')
            $prose | Should -Not -Match '[Ѐ-ӿ]+[\s,.;:—-]+[Ѐ-ӿ]+' -Because "$($reference.Name) is agent-facing"
        }

        $itl | Should -Match "Run the helper panel from the current project directory"
        $result | Should -Match "Use this command only from an active"
        $update | Should -Match 'from either the `master` worktree or an active `itldev/\*` worktree'
    }

    It "guards context-specific lifecycle actions in the helper" {
        $HelperText | Should -Match "function Assert-MasterWorktreeContext"
        $HelperText | Should -Match "function Assert-DevelopmentBranchWorktreeContext"
        $HelperText | Should -Match "(?s)function New-DevBranchCore.*Assert-MasterWorktreeContext"

        foreach ($functionName in @(
            "Update-DevBranchBase",
            "Fork-DevBranch",
            "Refresh-DevBranch",
            "Export-DevBranchResult",
            "Close-DevBranch",
            "Set-DevBranchExtension",
            "Dump-DevBranchExtension"
        )) {
            $guardPattern = '(?s)function ' + [regex]::Escape($functionName) + '.*Assert-DevelopmentBranchWorktreeContext'
            $HelperText | Should -Match $guardPattern
        }
    }

    It "shows capability-matched OpenSpec modes only in the dev ITL lifecycle panel" {
        $masterStart = $HelperText.IndexOf('if ($surface -eq "master")')
        $devStart = $HelperText.IndexOf('} elseif ($surface -eq "dev")', $masterStart)
        $unknownStart = $HelperText.IndexOf('Write-Host "  Откройте worktree master для создания веток', $devStart)
        $masterStart | Should -BeGreaterThan -1
        $devStart | Should -BeGreaterThan $masterStart
        $unknownStart | Should -BeGreaterThan $devStart

        $masterBlock = $HelperText.Substring($masterStart, $devStart - $masterStart)
        $devBlock = $HelperText.Substring($devStart, $unknownStart - $devStart)
        $devBlock | Should -Match "OpenSpec"
        $devBlock | Should -Match 'Режим: \$\(\$openSpec\.mode\)'
        $devBlock | Should -Match 'openSpec\.mode -eq "native"'
        $devBlock | Should -Match 'openSpec\.mode -eq "natural"'
        $devBlock | Should -Match "Get-ItlOpenSpecNaturalRequests"
        $devBlock | Should -Match "Исследовать задачу"
        $devBlock | Should -Match "proposal"
        $devBlock | Should -Match "независимо выберите execution path quick-fix или full-cycle"
        $devBlock | Should -Match "По умолчанию используйте direct"
        $devBlock | Should -Match "Есть проверяемые изменения"
    }

    It "keeps the Russian lifecycle panel current for master dev and unknown contexts" {
        $lifecycleText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1")
        $panelText = $lifecycleText.Substring($lifecycleText.IndexOf("function Show-Help {"))
        foreach ($label in @(
            "Жизненный цикл ITL",
            "Корень проекта:",
            "Контекст:",
            "Ветка Git:",
            "Команды ITL в этом контексте:",
            "Рекомендуемый шаг:",
            "Следующий шаг:",
            "Дополнительные действия:"
        )) {
            $lifecycleText | Should -Match ([regex]::Escape($label))
        }
        foreach ($command in @(
            "/itl-new-config-branch <name>",
            "/itl-new-extension-branch <name>",
            "/itl-update-workflow",
            "/itl-switch-client <client>",
            "/itl-repository-mode <workflow|external|status>",
            "/itl-check",
            "/itl-verify-fix",
            "/itl-finish",
            "/itl-sync-master",
            "/itl-refresh",
            "/itl-refresh-lite",
            "/itl-fork-branch <name>",
            "/itl-sync-branches <name>",
            "/itl-refresh-all",
            "/itl-reset-branch",
            "/itl-lock-objects",
            "/itl-result"
        )) {
            $panelText | Should -Match ([regex]::Escape($command))
        }
        foreach ($obsolete in @(
            "ITL lifecycle",
            "Commands in this context:",
            "Recommended next step:",
            "Additional helper actions:"
        )) {
            $panelText | Should -Not -Match ([regex]::Escape($obsolete))
        }
    }

    It "keeps additional helper actions grouped without adding visible slash commands" {
        $HelperText | Should -Match "Дополнительные действия:"
        foreach ($group in @("ROCTUP", "vibecoding1c MCP", "Vanessa UI", "Ветки расширений", "Обслуживание и recovery")) {
            $HelperText | Should -Match ([regex]::Escape($group))
        }

        foreach ($hiddenCommand in @("/itl-vibecoding1c-mcp", "/itl-vanessa-mcp", "/itl-set-extension", "/itl-close")) {
            $HelperText | Should -Not -Match ([regex]::Escape($hiddenCommand))
        }
    }

    It "keeps the common /itl wrapper as a structured helper panel" {
        $wrapperPath = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\common\itl.md.template"
        $wrapperText = Get-Content -Encoding UTF8 -Raw $wrapperPath

        $wrapperText | Should -Match "-Action\s+help"
        $wrapperText | Should -Match "entire final response"
        $wrapperText | Should -Match 'fenced `text` block'
        $wrapperText | Should -Match "nothing outside it"
        $wrapperText | Should -Match "every helper line break, blank line, and indentation"
        $wrapperText | Should -Match "Do not paraphrase"
        $wrapperText | Should -Match "On failure, report the actual error"
        $wrapperText | Should -Match "Дополнительные действия:"
        $wrapperText | Should -Match "Жизненный цикл:"
        $wrapperText | Should -Not -Match "Lifecycle-РґРµР№СЃС‚РІРёСЏ РЅРµ РІС‹РїРѕР»РЅСЏР»РёСЃСЊ"
    }

    It "keeps status and litemode responses markdown-safe" {
        $templateRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\common"
        $statusText = Get-Content -Encoding UTF8 -Raw (Join-Path $templateRoot "itl-status.md.template")
        $litemodeText = Get-Content -Encoding UTF8 -Raw (Join-Path $templateRoot "itl-litemode.md.template")

        $statusText | Should -Match "structured Russian Markdown report with no prose paragraphs"
        $statusText | Should -Match 'one `- Подпись: значение` field per line'
        $statusText | Should -Match "preserve concrete helper values"
        $statusText | Should -Match "Omit unavailable sections"
        $statusText | Should -Match "copy its Russian state/source line"
        $statusText | Should -Match "never omit, reword, or move"
        $litemodeText | Should -Match "complete helper stdout unchanged"
        $litemodeText | Should -Match 'exactly one fenced `text` code block'
        $litemodeText | Should -Match "mode-change confirmation"
        $litemodeText | Should -Match "nothing outside it"
    }

    It "requires complete user reports after init branch creation and refresh" {
        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $workflowSkill = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\SKILL.md")
        $fastSkill = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow-fast\SKILL.md")
        $advancedActions = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")
        $configBranch = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\master\itl-new-config-branch.md.template")
        $extensionBranch = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\master\itl-new-extension-branch.md.template")
        $refreshBranch = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-refresh.md.template")
        $resultBranch = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-result.md.template")

        foreach ($text in @($installText, $workflowSkill, $fastSkill, $configBranch, $extensionBranch, $refreshBranch)) {
            $text | Should -Match "userReport"
            $text | Should -Match "final response must be exactly|make the final response exactly"
            $text | Should -Match "MCP/Browser"
            $text | Should -Match "advice"
            $text | Should -Match "Do not translate it"
            $text | Should -Match "convert it to a table"
            $text | Should -Match "rename or merge fields"
            $text | Should -Match "reorder or omit lines"
            $text | Should -Match "code fence"
            $text | Should -Match "console\.log"
        }
        foreach ($text in @($installText, $advancedActions)) {
            $text | Should -Match "userReportOmitted=true"
            $text | Should -Match 'full absolute `userReportPath`'
            $text | Should -Match "userReportSource=status-json"
        }
        foreach ($text in @($workflowSkill, $fastSkill)) {
            $text | Should -Match "userReportOmitted=true"
            $text | Should -Match ([regex]::Escape(".agents/skills/1c-workflow/references/advanced-actions.md"))
        }
        $refreshBranch | Should -Match "states the successful outcome"
        $refreshBranch | Should -Match "/itl-check"
        $refreshBranch | Should -Match "errorCategory=source-integrity"
        $refreshBranch | Should -Match "errorCategory=merge-conflict"
        $refreshBranch | Should -Match "progressive semantic repair"
        $refreshBranch | Should -Match "repairPaths"
        $refreshBranch | Should -Match "Ask the user only when authoritative evidence still leaves incompatible business outcomes"
        $refreshBranch | Should -Match "never create the merge commit manually"
        $refreshLite = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-refresh-lite.md.template")
        $refreshLite | Should -Match "errorCategory=source-integrity"
        $refreshLite | Should -Match "errorCategory=merge-conflict"
        $refreshLite | Should -Match "progressive semantic repair"
        $refreshLite | Should -Match "repairPaths"
        $refreshLite | Should -Match "Ask the user only when evidence leaves incompatible business outcomes"
        $refreshLite | Should -Match "repeat this same command"
        foreach ($text in @($fastSkill, $resultBranch)) {
            $text | Should -Match '## Итог задачи'
            $text | Should -Match 'known-context|reliable context from the preceding task'
            $text | Should -Match 'else report only|stop after the verbatim `userReport`'
            $text | Should -Match 'no tools|Do not make.*tool'
        }
        $workflowSkill | Should -Match "explicit wrapper's verbatim-report plus context-only task-summary contract"
        $resultBranch | Should -Match 'verbatim as one uninterrupted block'
    }

    It "documents that itl-result stays direct for task-level response composition" {
        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")
        $modesText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\MODES-AND-SETTINGS.ru.md")
        $envReference = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\DEV-ENV-REFERENCE.ru.md")

        foreach ($text in @($installText, $modesText, $envReference)) {
            $text | Should -Match '(?s)/itl-result.*direct|/itl-result.*оста.*агент'
        }
        $installText | Should -Match 'This exception does not change the exact-only response contract of any other `/itl\*` command'
    }

    It "reports exact repository object lock conflicts without a console-log hop" {
        $lockObjects = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-lock-objects.md.template")
        $lockObjects | Should -Match "LOCK_CONFIG_REPOSITORY_OBJECT_CONFLICT"
        $lockObjects | Should -Match "exact objects and repository users"
        $lockObjects | Should -Match "requiredAction"
        $lockObjects | Should -Match 'without reading `console\.log`'
    }

    It "keeps the native /itl contract compact and consistent" {
        $rulesTemplateText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\USER-RULES.append.md")
        $installText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "AGENT-INSTALL.md")

        # The generated /itl command owns its output format; the always-on
        # rules do not repeat it next to the opposite userReport rule.
        $itlTemplateText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\common\itl.md.template")
        $itlTemplateText | Should -Match 'exactly one fenced `text` block with nothing outside it'
        $itlTemplateText | Should -Match "Preserve every helper line break, blank line, and indentation"
        $itlTemplateText | Should -Match "omit content, or merge sections"
        $rulesTemplateText | Should -Not -Match 'Native `/itl`'
        $installText | Should -Match 'exactly one fenced `text` block'
        $installText | Should -Match "preserving every line break, blank line, and indentation"
        $installText | Should -Match "actual error instead of fabricating a panel"
    }

    It "keeps planning direct when a legacy four-phase bundle lacks the pinned CLI" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-help-clean-dev-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "src\cf") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\Configuration.xml") -Value "<Configuration />" -Encoding UTF8
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add src/cf/Configuration.xml
            & git -C $tempRoot commit -m "base config" *> $null
            & git -C $tempRoot branch -M master
            $baseCommit = ((& git -C $tempRoot rev-parse HEAD) -join "").Trim()
            & git -C $tempRoot checkout -q -b itldev/branch3
            $sourceProof = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Get-ConfigSourceFingerprint -ExportPath "src/cf"
            }

            $stateDir = Join-Path $tempRoot ".agent-1c\dev-branches"
            New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            $state = [ordered]@{
                devBranchName = "branch3"
                safeDevBranchName = "branch3"
                devBranchKind = "configuration"
                devBranch = "itldev/branch3"
                devBranchInfoBasePath = (Join-Path $tempRoot ".agent-1c\infobases\dev-branches\branch3")
                mainWorktreePath = $tempRoot
                worktreePath = $tempRoot
                createdFromCommit = $baseCommit
                lastConfigDesignerFingerprint = $sourceProof.fingerprint
                lastConfigDesignerTreeObjectId = $sourceProof.treeObjectId
                configLoadStatus = "passed"
                enterpriseNormalizationStatus = "passed"
            }
            Set-Content -LiteralPath (Join-Path $stateDir "branch3.json") -Encoding UTF8 -Value (($state | ConvertTo-Json -Depth 8) + [Environment]::NewLine)

            $openSpecDir = Join-Path $tempRoot ".kilocode\workflows"
            New-Item -ItemType Directory -Force -Path $openSpecDir, (Join-Path $tempRoot "openspec/specs"), (Join-Path $tempRoot "openspec/changes"), (Join-Path $tempRoot ".kilo/rules-1c") | Out-Null
            foreach ($relativePath in @("openspec/README.md", "openspec/config.yaml", "openspec/project.md", "openspec/specs/README.md", "openspec/changes/README.md")) {
                Set-Content -LiteralPath (Join-Path $tempRoot $relativePath) -Encoding UTF8 -Value "fixture"
            }
            Set-Content -LiteralPath (Join-Path $tempRoot "USER-RULES.md") -Encoding UTF8 -Value "<!-- ITL-WORKFLOW-USER-RULES:START -->`nContext Sources; test-plan.md; fresh /itl-check`n<!-- ITL-WORKFLOW-USER-RULES:END -->"
            $integrationRulePath = Join-Path $tempRoot ".kilo/rules-1c/sdd-integrations.md"
            Set-Content -LiteralPath $integrationRulePath -Encoding UTF8 -Value "OpenSpec integration fixture"
            $openSpecFiles = [ordered]@{
                ".kilo/rules-1c/sdd-integrations.md" = [ordered]@{ source = "content/rules/sdd-integrations.md"; installedHash = (Get-FileHash -LiteralPath $integrationRulePath -Algorithm SHA256).Hash.ToLowerInvariant() }
            }
            foreach ($command in @("opsx-propose", "opsx-explore", "opsx-apply", "opsx-archive")) {
                $relativePath = ".kilocode/workflows/$command.md"
                $targetPath = Join-Path $tempRoot $relativePath
                Set-Content -LiteralPath $targetPath -Encoding UTF8 -Value $command
                $openSpecFiles[$relativePath] = [ordered]@{ source = "content/openspec-bundle/kilocode/$relativePath"; installedHash = (Get-FileHash -LiteralPath $targetPath -Algorithm SHA256).Hash.ToLowerInvariant() }
            }
            $aiRulesManifest = [ordered]@{
                tools = @("kilocode")
                files = $openSpecFiles
            }
            Set-Content -LiteralPath (Join-Path $tempRoot ".ai-rules.json") -Encoding UTF8 -Value (($aiRulesManifest | ConvertTo-Json -Depth 8) + [Environment]::NewLine)

            $legacyUserRulesHash = (Get-FileHash -LiteralPath (Join-Path $tempRoot 'USER-RULES.md')).Hash
            $legacyHelpResult = Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot', $tempRoot, '-Action', 'help', '-AgentTarget', 'kilocode')
            $legacyHelpResult.exitCode | Should -Be 0
            $legacyHelpResult.combinedText | Should -Match 'OpenSpec недоступен: USER-RULES\.md does not contain the complete ITL OpenSpec preflight\.'
            (Get-FileHash -LiteralPath (Join-Path $tempRoot 'USER-RULES.md')).Hash | Should -Be $legacyUserRulesHash
            $managedUserRules = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/USER-RULES.append.md') -Raw -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $tempRoot 'USER-RULES.md') -Encoding UTF8 -Value ("<!-- ITL-WORKFLOW-USER-RULES:START -->`n" + $managedUserRules + "`n<!-- ITL-WORKFLOW-USER-RULES:END -->")
            $helpResult = Invoke-TestPowerShellFile -FilePath $HelperPath -Arguments @('-ProjectRoot', $tempRoot, '-Action', 'help', '-AgentTarget', 'kilocode')
            $helpResult.exitCode | Should -Be 0
            $text = $helpResult.combinedText

            $text | Should -Match 'Есть проверяемые изменения: False'
            $text | Should -Match 'planning mode временно ограничен direct'
            $text | Should -Match 'Закреплённый CLI: не подготовлен'
            $text | Should -Match 'OpenSpec недоступен: OPEN_SPEC_CLI_NOT_PROVISIONED:'
            $text | Should -Not -Match 'ITL_CLIENT_NOT_ATTACHED|USER-RULES\.md does not contain the complete ITL OpenSpec preflight'
            @($openSpecFiles.Keys | Where-Object { $_ -like '.kilocode/workflows/*' }).Count | Should -Be 4
            foreach ($relativePath in $openSpecFiles.Keys) {
                (Get-FileHash -LiteralPath (Join-Path $tempRoot $relativePath)).Hash.ToLowerInvariant() | Should -Be $openSpecFiles[$relativePath].installedHash
            }
            $text | Should -Not -Match '/opsx-(propose|explore|apply|archive)'
            $text | Should -Not -Match "Рекомендуемый шаг: /itl-check"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "renders exact natural OpenSpec requests without fictitious slash commands" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-help-natural-dev-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c/project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["qwen"]}}'
            $output = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-KiloItlCommandSurface { "dev" }
                function Get-CurrentBranch { "itldev/natural" }
                function Get-AiRules1cOpenSpecStatus {
                    [pscustomobject]@{ mode = "natural"; isAvailable = $true; reason = "intentional bundleSkipped"; cliAvailable = $true; cliPath = "fixture-cli"; invocations = [pscustomobject]@{} }
                }
                function Read-DevBranchState {
                    [pscustomobject]@{ devBranchName = "natural"; devBranchKind = "configuration"; devBranchInfoBasePath = "fixture"; lastResultPath = ""; finalResultPath = "" }
                }
                function Get-VerificationState { [pscustomobject]@{ effectiveStatus = "missing"; isFreshPassed = $false; reportPath = "" } }
                function Get-DevBranchKind { "configuration" }
                function Get-DevBranchExtensionInitializationStatus { "ready" }
                function Test-DevBranchHasCheckableChanges { $false }
                function Get-ItlActiveClient { "qwen" }
                Show-Help
            } 6>&1 | Out-String -Width 10000
            $normalizedOutput = ((@($output) -join [Environment]::NewLine) -replace '\s+', ' ').Trim()
            $normalizedOutput | Should -Match "Режим: natural"
            foreach ($request in @(
                "Исследуй задачу в режиме OpenSpec, не создавая proposal и не меняя код",
                "Подготовь OpenSpec proposal для <изменение>; создай proposal, design, tasks и spec deltas; отдельный test-plan только если нужен; код не меняй",
                "Реализуй согласованный OpenSpec change <change-id> по tasks.md и согласованным артефактам с достаточной проверкой",
                "Заархивируй принятый OpenSpec change <change-id> и синхронизируй specs",
                "Обнови согласованный OpenSpec change <change-id> по текущему контексту, сохраняя принятые решения",
                "Синхронизируй spec deltas OpenSpec change <change-id> с основными specs после проверки конфликтов"
            )) { $normalizedOutput | Should -Match ([regex]::Escape($request)) }
            $normalizedOutput | Should -Match "Закреплённый CLI: fixture-cli"
            $normalizedOutput | Should -Not -Match "/opsx-propose"
            $normalizedOutput | Should -Not -Match "/opsx-apply"
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "recommends /itl-check when a dev branch has checkable changes" {
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-help-changed-dev-" + [guid]::NewGuid().ToString("N"))

        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot "src\cf") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\Configuration.xml") -Value "<Configuration />" -Encoding UTF8
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "test@example.com"
            & git -C $tempRoot config user.name "Test User"
            & git -C $tempRoot add src/cf/Configuration.xml
            & git -C $tempRoot commit -m "base config" *> $null
            & git -C $tempRoot branch -M master
            $baseCommit = ((& git -C $tempRoot rev-parse HEAD) -join "").Trim()
            & git -C $tempRoot checkout -q -b itldev/branch3

            $stateDir = Join-Path $tempRoot ".agent-1c\dev-branches"
            New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            $state = [ordered]@{
                devBranchName = "branch3"
                safeDevBranchName = "branch3"
                devBranchKind = "configuration"
                devBranch = "itldev/branch3"
                devBranchInfoBasePath = (Join-Path $tempRoot ".agent-1c\infobases\dev-branches\branch3")
                mainWorktreePath = $tempRoot
                worktreePath = $tempRoot
                createdFromCommit = $baseCommit
            }
            Set-Content -LiteralPath (Join-Path $stateDir "branch3.json") -Encoding UTF8 -Value (($state | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
            Set-Content -LiteralPath (Join-Path $tempRoot "src\cf\Configuration.xml") -Value "<Configuration changed=`"true`" />" -Encoding UTF8

            $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $HelperPath -ProjectRoot $tempRoot -Action help 2>&1
            $LASTEXITCODE | Should -Be 0
            $text = ($output | Out-String)

            $text | Should -Match "Есть проверяемые изменения: True"
            $text | Should -Match "Рекомендуемый шаг: /itl-check"
            $text | Should -Match "OpenSpec недоступен"
            $text | Should -Not -Match "  /opsx-propose  Start the normal OpenSpec flow"
        } finally {
            if (Test-Path -LiteralPath $tempRoot -ErrorAction SilentlyContinue) {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "wires the post-change check action through helper, docs, and Kilo wrapper" {
        $HelperText | Should -Match ([regex]::Escape('"check-dev-branch"'))
        $HelperText | Should -Match "function Check-DevBranch"
        $HelperText | Should -Match "function Invoke-DevBranchCheck"
        $HelperText | Should -Match "function Verify-DevBranch"
        $HelperText | Should -Match "function Run-DevBranchTests"
        $HelperText | Should -Not -Match '"run-dev-branch-tests"'
        $HelperText | Should -Match '\[string\]\$VanessaFeaturePath'
        $HelperText | Should -Match '\[string\]\$VanessaFilterTags'

        $advancedText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\advanced-actions.md")
        $advancedText | Should -Match 'Automated performance profiling repeats canonical `check-dev-branch`'
        $advancedText | Should -Match 'fingerprint preflight skips Designer'
        $advancedText | Should -Match 'canonical ownership, cleanup, event-log, and evidence preflight still add overhead'

        $wrapperPath = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-check.md.template"
        (Test-Path -LiteralPath $wrapperPath -PathType Leaf) | Should -Be $true
        $wrapperText = Get-Content -Encoding UTF8 -Raw $wrapperPath
        $wrapperText | Should -Match "-Action\s+check-dev-branch"
        $wrapperText | Should -Match ([regex]::Escape('Do not run a separate base update first'))
        $wrapperText | Should -Not -Match "three failed runs"

        $recoveryPath = Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-verify-fix.md.template"
        $recoveryText = Get-Content -Encoding UTF8 -Raw $recoveryPath
        $recoveryText | Should -Match "reuse it unchanged"
        $recoveryText | Should -Match "do not add or edit a test merely because this command was invoked"
        $recoveryText | Should -Match "-Action\s+check-dev-branch"
        $recoveryText | Should -Match 'overall limit only when explicitly configured'
        $recoveryText | Should -Match 'basis `WARN` calls for diagnosis'
        $recoveryText | Should -Match 'extend-verification-repair'

        $menuText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\workflow.md")
        $menuText | Should -Match ([regex]::Escape("/itl-check"))
        $menuText | Should -Match ([regex]::Escape("/itl-verify-fix"))
        $menuText | Should -Match "itldev/\*"

        foreach ($relativePath in @(
            "docs\itl-workflow\PROJECT-WORKFLOW.ru.md",
            "docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md",
            ".agents\skills\1c-workflow\references\workflow.md",
            ".agents\skills\1c-workflow\references\dev-branch-development.md",
            ".agents\skills\1c-workflow\references\dev-branch-quick-fix.md",
            ".agents\skills\1c-workflow\references\dev-branch-direct.md",
            ".agents\skills\1c-workflow\references\dev-branch-openspec.md",
            ".agents\skills\1c-workflow-fast\SKILL.md",
            "templates\USER-RULES.append.md"
        )) {
            $text = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot $relativePath)
            $text | Should -Match ([regex]::Escape("/itl-check"))
        }
    }

    It "requires mode-aware executable evidence without false fresh completion" {
        $userRulesText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\USER-RULES.append.md")

        foreach ($marker in @(
            "executionPath=quick-fix|full-cycle",
            "planningMode=direct|OpenSpec",
            "all four pairs are valid",
            'Promotion triggers set only `executionPath=full-cycle`',
            "QUICKFIX_MAX_LINES",
            "/itl-check",
            "OpenSpec explore/propose/apply/archive/update/sync read rules",
            "quick-fix",
            "Context Sources",
            "test-plan.md",
            "ITL_VANESSA_TESTING",
            "ITL_CHECK_EVENT_LOG",
            "auto|manual|off",
            "partial/skipped",
            "verificationPolicy=block",
            "implemented; executable verification skipped"
        )) {
            $userRulesText | Should -Match ([regex]::Escape($marker))
        }

        $userRulesText | Should -Match "skipped required obligation.*never a normal fresh pass"
        $userRulesText | Should -Match '`off` prevents automatic invocation; only an explicit named request permits that run'
        $userRulesText | Should -Match 'never `verified`, `ready`, or `done`'
        $userRulesText | Should -Match "USER-RULES.md.*above.*LLM-RULES.md"
        $userRulesText | Should -Match "rtk rewrite.*lifecycle helper.*observed rewrite.*restart"
        $userRulesText | Should -Not -Match "opsx\*\.md"
    }

    It "documents the detailed development completion gate in the agent reference" {
        $developmentPaths = @(
            ".agents\skills\1c-workflow\references\dev-branch-development.md",
            ".agents\skills\1c-workflow\references\dev-branch-quick-fix.md",
            ".agents\skills\1c-workflow\references\dev-branch-direct.md",
            ".agents\skills\1c-workflow\references\dev-branch-openspec.md"
        )
        $developmentTexts = @{}
        foreach ($relativePath in $developmentPaths) {
            $developmentTexts[$relativePath] = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot $relativePath)
        }
        $text = ($developmentTexts.Values -join [Environment]::NewLine)

        foreach ($marker in @(
            "src/cf",
            "src/cfe",
            "tests/features",
            "references/vanessa-tests.md",
            "/itl-check",
            "fresh passed",
            "/opsx-apply",
            "quick-fix",
            "hybrid cadence",
            "sufficient current proof",
            "targeted/static",
            "pending verification",
            "unfiltered",
            "test-report.md"
        )) {
            $text | Should -Match ([regex]::Escape($marker))
        }

        $text | Should -Match "quick-fix reuse sufficient existing proof"
        $text | Should -Match "retained regression test only when future changes need it"
        $text | Should -Match "OpenSpec.*hybrid cadence"
        $text | Should -Match "milestone whose runtime result decides further implementation"
        $text | Should -Match 'last verification-relevant edit an ordinary unfiltered `/itl-check`'
        $text | Should -Match 'Do not run `/itl-check` automatically after every slice'
        $text | Should -Not -Match 'after each (significant )?slice.*(must|mandatory).*`/itl-check`'
        $text | Should -Match "retained regression is useful, usually 1–2 Vanessa"
        $text | Should -Not -Match "fourth check.*justif"
        $text | Should -Match "git branch --show-current.*not a directory"
        $text | Should -Match "exportPath.*extensionsPath"
        $text | Should -Match "master.*branch-safety blocker"
        $text | Should -Match "change of an existing form or wired metadata"
        $text | Should -Match "promotion trigger.*by itself.*not require OpenSpec"
        $text | Should -Not -Match "(?m)^- (a )?change of system behavior;$"
        $text | Should -Not -Match "2-4 Vanessa"

        foreach ($relativePath in @(
            ".agents\skills\1c-workflow\references\dev-branch-quick-fix.md",
            ".agents\skills\1c-workflow\references\dev-branch-direct.md",
            ".agents\skills\1c-workflow\references\dev-branch-openspec.md"
        )) {
            $routeText = $developmentTexts[$relativePath]
            foreach ($marker in @("git branch --show-current", "exportPath", "extensionsPath", "testsPath", "references/vanessa-tests.md", "fresh passed", "/itl-check", "master", "branch-safety blocker")) {
                $routeText | Should -Match ([regex]::Escape($marker))
            }
        }

        $routerText = $developmentTexts[".agents\skills\1c-workflow\references\dev-branch-development.md"]
        foreach ($marker in @("dev-branch-quick-fix.md", "dev-branch-direct.md", "dev-branch-openspec.md", "exactly one matching reference")) {
            $routerText | Should -Match ([regex]::Escape($marker))
        }
        # Every menu line names an executable ITL command or helper action.
        $helperActions = @([regex]::Matches(([regex]::Match($HelperText, '\[ValidateSet\(([^)]*)\)\]')).Groups[1].Value, '"([a-z0-9-]+)"') | ForEach-Object { $_.Groups[1].Value })
        $commandNames = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates") -Recurse -File -Filter "itl*.md.template" | ForEach-Object { '/' + ($_.Name -replace '\.md\.template$', '') })
        $menu = [regex]::Match($routerText, '(?s)## Running actions.*?```text\r?\n(.*?)```').Groups[1].Value
        $menuNames = @($menu -split '\r?\n' | Where-Object { $_.Trim() } | ForEach-Object { ($_.Trim() -split '\s+')[0] })
        $menuNames.Count | Should -BeGreaterThan 5
        foreach ($name in $menuNames) {
            (($commandNames -contains $name) -or ($helperActions -contains $name)) | Should -BeTrue -Because "menu entry '$name' must be executable"
        }
        $routerText | Should -Not -Match "helper action\s{2,}"

        $quickText = $developmentTexts[".agents\skills\1c-workflow\references\dev-branch-quick-fix.md"]
        $quickText | Should -Match "quick-fix reuse sufficient existing proof"
        # One executable check after the last edit; no mandatory regression test.
        ([regex]::Matches($quickText, '(?m)^\d+\. .*`/itl-check`')).Count | Should -Be 1
        $quickText | Should -Not -Match "(?i)create or update (a|the) (targeted )?regression test"
        $quickText | Should -Not -Match "/opsx-(?:explore|propose|apply|archive)"

        $directText = $developmentTexts[".agents\skills\1c-workflow\references\dev-branch-direct.md"]
        $directText | Should -Match "executionPath=full-cycle"
        $directText | Should -Match "planningMode=direct"
        $directText | Should -Not -Match "/opsx-(?:explore|propose|apply|archive)"

        $openSpecText = $developmentTexts[".agents\skills\1c-workflow\references\dev-branch-openspec.md"]
        $openSpecText | Should -Match "planningMode=OpenSpec"
        $openSpecText | Should -Match "executionPath=quick-fix\|full-cycle"
        $openSpecText | Should -Match "OpenSpec.*hybrid cadence"
        $openSpecText | Should -Match "retained regression is useful, usually 1–2 Vanessa"
        $openSpecText | Should -Match "YAxUnit"
        $openSpecText | Should -Match "test-report.md"
    }

    It "keeps the human feature guide outcome-focused and complete" {
        $text = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md")
        foreach ($marker in @(
            "/itl-check", "/itl-verify-fix", "fresh passed", "quick-fix",
            "/opsx-explore", "/opsx-propose", "/opsx-apply", "/opsx-archive",
            "focused Vanessa", "pending verification", "VERIFICATION_POLICY"
        )) {
            $text | Should -Match ([regex]::Escape($marker))
        }
        foreach ($marker in @('native', 'natural', 'Исследуй задачу в режиме OpenSpec', 'Подготовь OpenSpec proposal', 'не запускает `openspec update`')) {
            $text | Should -Match ([regex]::Escape($marker))
        }
        $text | Should -Match "Сам факт исправления наблюдаемого поведения.*не меняет planning mode"
        $text | Should -Match "Direct full-cycle"
        $text | Should -Match "высокий риск проверки сами по себе не принуждают к OpenSpec"
        $text | Should -Not -Match "Используется для новой функциональности, изменения поведения, нескольких модулей"
        $text | Should -Not -Match ([regex]::Escape('.agents/skills/1c-workflow/references/'))

        $vanessaGuide = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\vanessa-tests.md")
        foreach ($marker in @(
            "single-quoted Gherkin parameters and table cells", "stable business key", "selection restores/adds values",
            "runtime-visible, available elements", "targeted graph/code evidence", "Vanessa UI MCP for dynamic state",
            "scripts/get-form-element-context.ps1", "acceptance scenarios fully automated", "Interactive profiling is separate tooling",
            "Classify every executable BSL block", "Never combine both contexts in one block", "VAExtension cross-step transport",
            "freeze it during infrastructure diagnosis"
        )) { $vanessaGuide | Should -Match ([regex]::Escape($marker)) }
        $vanessaGuide | Should -Not -Match "PM5"

        $recipeGuide = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\vanessa-recipes.md")
        foreach ($marker in @(
            "assets/vanessa-authoring-examples", "Unit-Like Logic", "Integration Or Persistence", "UI Navigation And Command",
            "Stable Table Row", "Report Output", "user_actions_recording", "execute_form_actions", "get_window_list_os",
            "get_window_screenshot_os", "reloadAndRunFromLine", '/itl-check` remains the only executable verification gate'
        )) { $recipeGuide | Should -Match ([regex]::Escape($marker)) }
        $recipeGuide | Should -Not -Match "PM5"
    }

    It "documents native examples and natural OpenSpec requests at matching development steps" {
        foreach ($relativePath in @(
            "docs\itl-workflow\FEATURE-DEVELOPMENT.ru.md",
            ".agents\skills\1c-workflow\references\dev-branch-openspec.md"
        )) {
            $text = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot $relativePath)
            foreach ($command in @("/opsx-propose", "/opsx-apply", "/opsx-archive", "/opsx-explore")) {
                $text | Should -Match ([regex]::Escape($command))
            }
            foreach ($request in @("Исследуй задачу в режиме OpenSpec", "Подготовь OpenSpec proposal", "Реализуй согласованный OpenSpec change", "Заархивируй принятый OpenSpec change")) {
                $text | Should -Match ([regex]::Escape($request))
            }
            # Russian human guide and English agent reference state the same rule.
            $text | Should -Match "не считайте.*универсальным|не универсаль|not a universal contract"
        }
        $agentText = Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".agents\skills\1c-workflow\references\dev-branch-openspec.md")
        $agentText | Should -Match "/opsx-propose.*proposal"
        $agentText | Should -Match "/opsx-explore.*optional"
        $agentText | Should -Match "(?s)### 0\..*?/opsx-explore"
        $agentText | Should -Match "(?s)### 1\..*?/opsx-propose"
        $agentText | Should -Match "(?s)### 4\..*?/opsx-apply"
        $agentText | Should -Match "(?s)### 9\..*?/opsx-archive"
    }

    It "ignores every workflow runtime surface without hiding tracked skills" {
        $requiredPath = ".agent-1c/dev-branches/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
        $HelperText | Should -Match ([regex]::Escape($requiredPath))

        $baselinePath = ".agent-1c/event-log-baselines/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($baselinePath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($baselinePath))
        $HelperText | Should -Match ([regex]::Escape($baselinePath))

        $cursorPath = ".agent-1c/event-log-cursors/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($cursorPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($cursorPath))
        $HelperText | Should -Match ([regex]::Escape($cursorPath))

        $cachePath = ".agent-1c/event-log-signature-cache/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($cachePath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($cachePath))
        $HelperText | Should -Match ([regex]::Escape($cachePath))
        $requiredPath = ".agent-1c/runs/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
        $HelperText | Should -Match ([regex]::Escape($requiredPath))
        $LauncherText | Should -Match ([regex]::Escape('Join-Path $projectRootFull ".agent-1c"'))
        $LauncherText | Should -Match ([regex]::Escape('Join-Path $agentRoot "runs"'))
        $requiredPath = ".agent-1c/locks/"
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
        (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
        $HelperText | Should -Match ([regex]::Escape($requiredPath))
        $requiredPaths = @(
            ".tx/",
            ".agent-1c/execution-guard-generation.json.*",
            ".agent-1c/execution-checkpoints/",
            ".agent-1c/branch-dumps/",
            ".agent-1c/config-dump/",
            ".agent-1c/extension-dump/",
            ".agent-1c/extension-init/",
            ".agent-1c/snapshots/",
            ".agent-1c/restoration-state/",
            ".agent-1c/release-e2e-roundtrip/",
            ".agent-1c/release-e2e-extension/",
            ".agent-1c/tmp/"
        )
        foreach ($requiredPath in $requiredPaths) {
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
            $HelperText | Should -Match ([regex]::Escape($requiredPath))
        }
        $requiredPaths = @(
            ".agent-1c/mcp/",
            ".agent-1c/tools/data-mcp/",
            ".agent-1c/tools/roctup-mcp-toolkit/",
            "build/data-mcp-tools-loader/",
            ".codex/config.toml",
            ".kilo/kilo.json",
            ".kilo/kilo.jsonc"
        )
        foreach ($requiredPath in $requiredPaths) {
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
            $HelperText | Should -Match ([regex]::Escape($requiredPath))
        }
        $generatedCodexSkillPaths = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            Get-ItlGeneratedCodexSkillIgnorePaths -SourceRoot $RepoRoot
        }
        $generatedCodexSkillPaths | Should -Contain ".agents/skills/itl-fork-branch/"
        $generatedCodexSkillPaths | Should -Contain ".agents/skills/itl-sync-branches/"
        foreach ($requiredPath in $generatedCodexSkillPaths) {
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot ".gitignore")) | Should -Match ([regex]::Escape($requiredPath))
            (Get-Content -Encoding UTF8 -Raw (Join-Path $RepoRoot "templates\gitignore.append")) | Should -Match ([regex]::Escape($requiredPath))
        }
        @(& git -C $RepoRoot ls-files -- ".agents/skills/itl/SKILL.md").Count | Should -Be 0
        @(& git -C $RepoRoot ls-files -- ".agents/skills/itl-roctup-1c-data/SKILL.md").Count | Should -Be 1
        @(& git -C $RepoRoot ls-files -- ".agents/skills/itl-vanessa-ui-mcp/SKILL.md").Count | Should -Be 1
        $HelperText | Should -Match "Test-IgnorableLocalGitStatusLine"
    }
}
