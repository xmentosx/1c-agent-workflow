Describe "controlled ai_rules_1c release overlay" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $BuilderPath = Join-Path $RepoRoot "scripts\build-ai-rules-release.ps1"
        $Utf8NoBom = New-Object Text.UTF8Encoding $false

        function Get-NormalizedTextSha256 {
            param([string]$Text)
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $bytes = $Utf8NoBom.GetBytes($Text.Replace("`r`n", "`n"))
                return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
            }
            finally {
                $sha.Dispose()
            }
        }
    }

    It "prepares unaffected downstream paths and verifies every upstream path decision" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ai-overlay-" + [guid]::NewGuid().ToString("N"))
        $forkRoot = Join-Path $tempRoot "fork"
        $overlayRoot = Join-Path $tempRoot "overlay"
        try {
            New-Item -ItemType Directory -Force -Path $forkRoot, $overlayRoot, (Join-Path $forkRoot "content") | Out-Null
            & git -C $forkRoot init *> $null
            & git -C $forkRoot config user.email "tests@example.invalid"
            & git -C $forkRoot config user.name "ITL Tests"
            [IO.File]::WriteAllText((Join-Path $forkRoot "AGENTS.md"), "# Root`nupstream`n## Upstream behavior`nrequired behavior`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $forkRoot "USER-RULES.md"), "# User rules`nupstream`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $forkRoot "base.txt"), "old upstream`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $forkRoot "content\owner.md"), "owner`n", $Utf8NoBom)
            & git -C $forkRoot add .
            & git -C $forkRoot commit -m upstream *> $null
            $oldUpstream = (& git -C $forkRoot rev-parse HEAD).Trim()

            & git -C $forkRoot switch -q -c baseline-release *> $null
            [IO.File]::WriteAllText((Join-Path $forkRoot "USER-RULES.md"), "# User rules`nold downstream routing`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $forkRoot "base.txt"), "old downstream`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $forkRoot "content\new-owner.md"), "new owner`n", $Utf8NoBom)
            & git -C $forkRoot add .
            & git -C $forkRoot commit -m downstream *> $null
            $baselineRelease = (& git -C $forkRoot rev-parse HEAD).Trim()

            & git -C $forkRoot switch -q -c new-upstream $oldUpstream *> $null
            [IO.File]::WriteAllText((Join-Path $forkRoot "base.txt"), "new upstream`n", $Utf8NoBom)
            & git -C $forkRoot add base.txt
            & git -C $forkRoot commit -m upstream-change *> $null
            $newUpstream = (& git -C $forkRoot rev-parse HEAD).Trim()
            & git -C $forkRoot switch -q -c release/test $newUpstream *> $null

            $manifest = [ordered]@{
                schemaVersion = 3
                baselineUpstreamCommit = $oldUpstream
                baselineReleaseCommit = $baselineRelease
                intakeUpstreamCommit = $newUpstream
                targetPath = "AGENTS.md"
                maximumTargetCharacters = 20000
                additionalTargets = @(
                    [ordered]@{
                        path = "USER-RULES.md"
                        template = "USER-RULES.md"
                        maximumCharacters = 1000
                        requiredAnchors = @("direct full-cycle")
                    }
                )
                requiredUpstreamAnchors = @("upstream")
                requiredTargetAnchors = @("completion gate")
                pathDecisions = @(
                    [ordered]@{
                        path = "AGENTS.md"
                        requirementId = "ITL-CONTEXT-001"
                        disposition = "resolved"
                        reason = "Install the compact managed root contract."
                        upstreamSha256 = Get-NormalizedTextSha256 "# Root`nupstream`n## Upstream behavior`nrequired behavior`n"
                        baselineSha256 = Get-NormalizedTextSha256 "# Root`nupstream`n## Upstream behavior`nrequired behavior`n"
                        resultSha256 = Get-NormalizedTextSha256 "# Root`ncompact completion gate`n"
                    }
                    [ordered]@{
                        path = "USER-RULES.md"
                        requirementId = "ITL-CONTEXT-001"
                        disposition = "resolved"
                        reason = "Install the managed project hard gates."
                        upstreamSha256 = Get-NormalizedTextSha256 "# User rules`nupstream`n"
                        baselineSha256 = Get-NormalizedTextSha256 "# User rules`nold downstream routing`n"
                        resultSha256 = Get-NormalizedTextSha256 "# User rules`ndirect full-cycle`n"
                    }
                    [ordered]@{
                        path = "base.txt"
                        requirementId = "ITL-BASE-001"
                        disposition = "resolved"
                        reason = "Merge the upstream change with the downstream behavior."
                        upstreamSha256 = Get-NormalizedTextSha256 "new upstream`n"
                        baselineSha256 = Get-NormalizedTextSha256 "old downstream`n"
                        resultSha256 = Get-NormalizedTextSha256 "resolved`n"
                    }
                    [ordered]@{
                        path = "content/new-owner.md"
                        requirementId = "ITL-OWNER-001"
                        disposition = "carry-forward"
                        reason = "Carry the unchanged downstream-owned path exactly."
                        upstreamSha256 = "<absent>"
                        baselineSha256 = Get-NormalizedTextSha256 "new owner`n"
                        resultSha256 = Get-NormalizedTextSha256 "new owner`n"
                    }
                )
            }
            [IO.File]::WriteAllText((Join-Path $overlayRoot "sections.json"), (($manifest | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $overlayRoot "AGENTS.md"), "# Root`ncompact completion gate`n", $Utf8NoBom)
            [IO.File]::WriteAllText((Join-Path $overlayRoot "USER-RULES.md"), "# User rules`ndirect full-cycle`n", $Utf8NoBom)
            $rootContract = [ordered]@{
                schemaVersion = 1
                upstreamPath = "AGENTS.md"
                mappings = @(
                    [ordered]@{
                        upstreamAnchor = "## Upstream behavior"
                        destination = "AGENTS.md"
                        destinationAnchor = "completion gate"
                        disposition = "compact-root"
                    }
                )
            }
            [IO.File]::WriteAllText((Join-Path $overlayRoot "root-contract.json"), (($rootContract | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            $reportPath = Join-Path $tempRoot "report.json"

            & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $newUpstream -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Prepare
            (Test-Path -LiteralPath (Join-Path $forkRoot "content\new-owner.md") -PathType Leaf) | Should -BeTrue
            (Get-Content -LiteralPath (Join-Path $forkRoot "base.txt") -Raw -Encoding UTF8) | Should -Be "new upstream`n"
            (Get-Content -LiteralPath (Join-Path $forkRoot "AGENTS.md") -Raw -Encoding UTF8) | Should -Match "completion gate"
            (Get-Content -LiteralPath (Join-Path $forkRoot "USER-RULES.md") -Raw -Encoding UTF8) | Should -Match "direct full-cycle"
            (Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).pendingResolvedPaths | Should -Contain "base.txt"

            [IO.File]::WriteAllText((Join-Path $forkRoot "base.txt"), "resolved`n", $Utf8NoBom)
            & git -C $forkRoot add .
            & git -C $forkRoot commit -m resolved *> $null
            & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $newUpstream -OverlayRoot $overlayRoot -ReportPath $reportPath -CheckOnly
            (Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).status | Should -Be "verified"
            $headBefore = (& git -C $forkRoot rev-parse HEAD).Trim()
            & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $newUpstream -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Verify
            (& git -C $forkRoot rev-parse HEAD).Trim() | Should -Be $headBefore
            (& git -C $forkRoot status --porcelain) | Should -BeNullOrEmpty

            $manifest.pathDecisions = @()
            [IO.File]::WriteAllText((Join-Path $overlayRoot "sections.json"), (($manifest | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            { & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $newUpstream -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Verify } |
                Should -Throw "*Unclassified release path:*"

            $manifest.pathDecisions = @(
                [ordered]@{
                    path = "AGENTS.md"; requirementId = "ITL-CONTEXT-001"; disposition = "resolved"; reason = "Install the compact managed root contract."
                    upstreamSha256 = Get-NormalizedTextSha256 "# Root`nupstream`n## Upstream behavior`nrequired behavior`n"; baselineSha256 = Get-NormalizedTextSha256 "# Root`nupstream`n## Upstream behavior`nrequired behavior`n"; resultSha256 = Get-NormalizedTextSha256 "# Root`ncompact completion gate`n"
                }
                [ordered]@{
                    path = "USER-RULES.md"; requirementId = "ITL-CONTEXT-001"; disposition = "resolved"; reason = "Install the managed project hard gates."
                    upstreamSha256 = Get-NormalizedTextSha256 "# User rules`nupstream`n"; baselineSha256 = Get-NormalizedTextSha256 "# User rules`nold downstream routing`n"; resultSha256 = Get-NormalizedTextSha256 "# User rules`ndirect full-cycle`n"
                }
                [ordered]@{
                    path = "base.txt"; requirementId = "ITL-BASE-001"; disposition = "resolved"; reason = "Merge the upstream change with the downstream behavior."
                    upstreamSha256 = Get-NormalizedTextSha256 "new upstream`n"; baselineSha256 = Get-NormalizedTextSha256 "old downstream`n"; resultSha256 = Get-NormalizedTextSha256 "wrong result`n"
                }
                [ordered]@{
                    path = "content/new-owner.md"; requirementId = "ITL-OWNER-001"; disposition = "carry-forward"; reason = "Carry the unchanged downstream-owned path exactly."
                    upstreamSha256 = "<absent>"; baselineSha256 = Get-NormalizedTextSha256 "new owner`n"; resultSha256 = Get-NormalizedTextSha256 "new owner`n"
                }
            )
            [IO.File]::WriteAllText((Join-Path $overlayRoot "sections.json"), (($manifest | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            { & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $newUpstream -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Verify } |
                Should -Throw "*Result SHA-256 mismatch for 'base.txt'*"
        }
        finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps the exact new upstream root before the ITL appendix" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ai-root-" + [guid]::NewGuid().ToString('N'))
        $forkRoot = Join-Path $tempRoot 'fork'
        $overlayRoot = Join-Path $tempRoot 'overlay'
        try {
            New-Item -ItemType Directory -Force -Path $forkRoot, $overlayRoot | Out-Null
            & git -C $forkRoot init --quiet
            & git -C $forkRoot config user.email tests@example.invalid
            & git -C $forkRoot config user.name 'ITL Tests'
            $upstreamRoot = "# Rules`n## New verification`nconditional gate`n"
            $appendix = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates\ai-rules-overlay\ITL-ROOT.md'), $Utf8NoBom).Replace("`r`n", "`n")
            $expectedRoot = $upstreamRoot + "`n" + $appendix
            [IO.File]::WriteAllText((Join-Path $forkRoot 'AGENTS.md'), $upstreamRoot, $Utf8NoBom)
            & git -C $forkRoot add AGENTS.md
            & git -C $forkRoot commit --quiet -m upstream
            $upstreamCommit = (& git -C $forkRoot rev-parse HEAD).Trim()
            & git -C $forkRoot switch -q -c release/test
            [IO.File]::WriteAllText((Join-Path $overlayRoot 'ITL-ROOT.md'), $appendix, $Utf8NoBom)
            $manifest = [ordered]@{
                schemaVersion = 3
                baselineUpstreamCommit = $upstreamCommit
                baselineReleaseCommit = $upstreamCommit
                intakeUpstreamCommit = $upstreamCommit
                targetPath = 'AGENTS.md'
                targetTemplate = 'ITL-ROOT.md'
                targetComposition = 'append-upstream'
                maximumTargetCharacters = 22000
                requiredUpstreamAnchors = @('## New verification')
                requiredTargetAnchors = @('## New verification', '## ITL managed-project ownership', 'executionPath=quick-fix|full-cycle')
                additionalTargets = @()
                pathDecisions = @(
                    [ordered]@{
                        path = 'AGENTS.md'; requirementId = 'ITL-ROOT-001'; disposition = 'resolved'; reason = 'Preserve upstream and append ITL ownership.'
                        upstreamSha256 = Get-NormalizedTextSha256 $upstreamRoot
                        baselineSha256 = Get-NormalizedTextSha256 $upstreamRoot
                        resultSha256 = Get-NormalizedTextSha256 $expectedRoot
                    }
                )
            }
            [IO.File]::WriteAllText((Join-Path $overlayRoot 'sections.json'), (($manifest | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            $rootContract = [ordered]@{
                schemaVersion = 1; upstreamPath = 'AGENTS.md'
                mappings = @([ordered]@{ upstreamAnchor = '## New verification'; destination = 'AGENTS.md'; destinationAnchor = '## New verification'; disposition = 'upstream-root' })
            }
            [IO.File]::WriteAllText((Join-Path $overlayRoot 'root-contract.json'), (($rootContract | ConvertTo-Json -Depth 8) + "`n"), $Utf8NoBom)
            $reportPath = Join-Path $tempRoot 'report.json'

            & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $upstreamCommit -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Prepare
            [IO.File]::ReadAllText((Join-Path $forkRoot 'AGENTS.md'), $Utf8NoBom) | Should -BeExactly $expectedRoot
            & git -C $forkRoot add AGENTS.md
            & git -C $forkRoot commit --quiet -m downstream-root
            & $BuilderPath -AiRulesRoot $forkRoot -UpstreamCommit $upstreamCommit -OverlayRoot $overlayRoot -ReportPath $reportPath -Mode Verify
            (Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).status | Should -Be 'verified'
        }
        finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "routes structural Form.xml edits through the specialized tool" {
        $agentsText = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\ai-rules-overlay\AGENTS.md") -Raw -Encoding UTF8
        $agentsText | Should -Match 'Read the matching on-demand ITL rule before changing a\s+managed form'
        $agentsText | Should -Match ([regex]::Escape('content/rules/itl-managed-form-context.md'))
        # Tool semantics belong to the exact fork's metadata skill/domain rule
        # and R8Policy regression; the source appendix owns their routing.
        $ledger = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/ai-rules-overlay/sections.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($path in @('content/skills/1c-metadata-manage/SKILL.md', 'content/rules/forms-add.md',
                'content/skills/1c-metadata-manage/docs/form-manage.md', 'tests/R8Policy.Tests.ps1')) {
            $entry = @($ledger.pathDecisions | Where-Object path -eq $path)
            $entry.Count | Should -Be 1
            $entry[0].disposition | Should -Not -Be 'delete'
            $entry[0].resultSha256 | Should -Match '^[0-9a-f]{64}$'
        }
    }

    It "overrides generic repository activation only for ready unbound branch development" {
        $rules = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/USER-RULES.append.md') -Raw -Encoding UTF8
        $lifecycle = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents/skills/1c-workflow/references/branch-lifecycle.md') -Raw -Encoding UTF8
        $rules | Should -Match 'Source `REPOSITORY_PATH` never requires source lock/commit for local edits or verification in ready unbound branch copies'
        $rules | Should -Match 'overrides generic repository activation'
        $rules | Should -Match 'Explicit source operations retain repository discipline'
        $lifecycle | Should -Match 'even while source Designer is open'
        $lifecycle | Should -Match 'never an automatic prerequisite of branch development, verification, export or merge'
        $lifecycle | Should -Match 'do not clear repository settings or unbind source'
        $lifecycle | Should -Match "never bypass another owner's capture"
    }

    It "keeps eligible local BSL fixes on quick-fix without weakening completion" {
        $agentsText = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\ai-rules-overlay\AGENTS.md") -Raw -Encoding UTF8
        $userRules = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/USER-RULES.append.md') -Raw -Encoding UTF8
        $agentsText | Should -Match ([regex]::Escape('executionPath=quick-fix|full-cycle'))
        $agentsText | Should -Match 'helper-owned evidence assessment'
        $agentsText | Should -Match 'verification-policy\.md'
        $providers = [regex]::Matches($agentsText, '`(check_1c_[a-z]+)`') | ForEach-Object { $_.Groups[1].Value }
        $providers | Should -Be @('check_1c_logic', 'check_1c_code')
        $userRules | Should -Match ([regex]::Escape('Quick-fix obeys `QUICKFIX_MAX_LINES`'))
        $userRules | Should -Match 'sufficient current evidence'
        $userRules | Should -Match 'retaining a regression and its cadence are separate risk-based decisions'
        # A template offering the intermediate -Fast route must explicitly
        # exclude it from the fresh final check. Keep the legacy contract too.
        $finalCheck = if ($userRules.Contains('-Fast')) {
            'Run fresh unfiltered `/itl-check` without `-Fast` after the last relevant edit'
        } else {
            'Run fresh unfiltered `/itl-check` after the last relevant edit'
        }
        $userRules | Should -Match ([regex]::Escape($finalCheck))
        $userRules | Should -Match 'fragment-only proof remains partial'
        $userRules | Should -Match ([regex]::Escape('Execution `off` does not prohibit authoring needed tests'))
        $userRules | Should -Not -Match 'Do not author an `off` test layer'
    }

    It "keeps full-cycle execution separate from OpenSpec planning" {
        $agentsText = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\ai-rules-overlay\AGENTS.md") -Raw -Encoding UTF8
        $forkUserRulesText = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\ai-rules-overlay\USER-RULES.md") -Raw -Encoding UTF8
        $projectUserRulesText = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\USER-RULES.append.md") -Raw -Encoding UTF8
        $agentsText | Should -Match 'Full-cycle does not by itself\s+start OpenSpec'
        foreach ($text in @($forkUserRulesText, $projectUserRulesText)) {
            $text | Should -Match ([regex]::Escape('executionPath=quick-fix|full-cycle'))
            $text | Should -Match ([regex]::Escape('planningMode=direct|OpenSpec'))
        }
        $forkUserRulesText | Should -Match 'Promotion triggers.*never change.*planningMode'
        $projectUserRulesText | Should -Match 'Promotion triggers set only `executionPath=full-cycle`'
        $projectUserRulesText | Should -Not -Match 'classify each code/metadata edit as quick-fix or OpenSpec'
    }

    It "keeps the conditional scoped-memory core in the always-loaded root appendix" {
        $agentsText = (Get-Content -LiteralPath (Join-Path $RepoRoot "templates\ai-rules-overlay\AGENTS.md") -Raw -Encoding UTF8).Replace("`r`n", "`n")
        $core = [regex]::Match($agentsText, '(?s)## Scoped project memory\n.*?(?=\n## |\z)')
        $core.Success | Should -BeTrue
        # It binds nothing in a project where the memory server is not registered.
        $core.Value | Should -Match 'Applies only when the `memory_status` tool is available'
        $core.Value | Should -Match 'Call `memory_status` once at session start and after a `contextChanged`'
        $core.Value | Should -Match 'Task progress goes to its `checkpoint`, not notes'
        $core.Value | Should -Match 'Before designing or first editing a 1C topic'
        $core.Value | Should -Match 'only a reusable\s+decision or confirmed lesson'
        # The note is knowledge, not a work log (improve-memory-content-quality D1).
        $core.Value | Should -Match 'Never save what code, OpenSpec, evidence, Git or test results hold:\s+progress, runs, SHAs, line numbers, statuses'
        $core.Value | Should -Match 'One fact, at most 600 characters'
        $core.Value | Should -Not -Match 'non-obvious finding'
        $core.Value | Should -Match 'future obligation in the chosen scope; cite the user'
        $core.Value | Should -Match 'a prediction needs a check to become a fact'
        $core.Value | Should -Match 'in\s+place \(`note_id` \+ `data_id`\) or `retire_note` it in the same turn, never\s+under a new ID'
        $core.Value | Should -Match 'never client/project/configuration data'
        $core.Value | Should -Match 'organizational `standing` needs explicit user direction'
        $core.Value | Should -Match "another project's organization note only after the user\s+confirms"
        $core.Value | Should -Match 'lasting personal practices; host for verified machine facts'
        # One project choice routes base-product behaviour to its home (D3/D4).
        $core.Value | Should -Match '`applicability.knowledgeArea` routes base-product behavior to\s+its proven home'
        $core.Value | Should -Match 'Memory: recall N, saved N, updated N, retired N'
        # The memory line this core absorbed keeps its trigger, action,
        # exception and prohibition.
        $core.Value | Should -Match 'Project corrections stay in project memory'
        $core.Value | Should -Match 'Shared `1c-templates-mcp`\s+`remember` is only for verified cross-project knowledge'
        $core.Value | Should -Match '`templatesearch`\s+remains available for code templates'
        $core.Value | Should -Match 'Do not turn on a new shared-memory\s+provider implicitly'
        # Provider routing, recovery, budgets and the note format stay on demand.
        $core.Value | Should -Match '`project-memory`\s+holds the details on demand'
        $core.Value | Should -Not -Match 'OpenViking|CHUNKS|dataset ID|pending source'
        $core.Value | Should -Match 'Verify current branch code and test as needed'
        # Recall is once per topic, not repeated in every turn (D7).
        $core.Value | Should -Not -Match 'next eligible turn'
        # R56 adds 497 UTF-8 bytes: core 1,578 -> 2,075 and appendix 4,718 -> 5,215.
        # improve-memory-content-quality rewrites the core without growth: 2,075 -> 2,058.
        # Examples and read recovery details stay on demand.
        # Event-triggered recall (2026-11-20): pitfalls are found by tool, action or
        # symptom, not by task topic (PM5 probe: topic 2 of 12, symptom 12 of 12).
        # +116 bytes, about 30 tokens per session: core 2,058 -> 2,174, appendix
        # 5,198 -> 5,314.
        # Remote code/graph MCP answer from an hours-old master snapshot, which agents
        # took for their branch (2026-11-20, accepted limitation): +162 bytes, about
        # 40 tokens per session outside the memory core: appendix 5,314 -> 5,476.
        # First-edit recall and decision/expectation boundaries add 157 root bytes.
        [Text.Encoding]::UTF8.GetByteCount($core.Value.TrimEnd("`n")) | Should -BeLessOrEqual 2337
        [Text.Encoding]::UTF8.GetByteCount($agentsText) | Should -BeLessOrEqual 5637
        $userRules = Get-Content -LiteralPath (Join-Path $RepoRoot 'templates/USER-RULES.append.md') -Raw -Encoding UTF8
        # One qualification call for both rules: the session-start status.
        $userRules | Should -Match ([regex]::Escape('`itl-scoped-cognee` `memory_status` returns `bindingState=current`'))
        $userRules | Should -Not -Match ([regex]::Escape('memory_status(local_only=true)'))
    }

    It "blocks a workflow lock whose exact fork bytes do not match the overlay result ledger" {
        $cyrillicSuffix = -join @([char]0x041a, [char]0x0438, [char]0x0440, [char]0x0438, [char]0x043b, [char]0x043b, [char]0x0438, [char]0x0446, [char]0x0430)
        $cyrillicFile = -join @([char]0x041f, [char]0x0440, [char]0x0430, [char]0x0432, [char]0x0438, [char]0x043b, [char]0x0430, ' ', [char]0x0441, ' ', [char]0x043f, [char]0x0440, [char]0x043e, [char]0x0431, [char]0x0435, [char]0x043b, [char]0x043e, [char]0x043c)
        $rulesRoot = Join-Path $TestDrive ("rules repo with " + $cyrillicSuffix)
        $overlayPath = Join-Path $TestDrive "sections.json"
        $trackedRelative = "content/$cyrillicFile.md"
        $trackedPath = Join-Path $rulesRoot $trackedRelative.Replace('/', '\')
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $trackedPath) | Out-Null
        [IO.File]::WriteAllText((Join-Path $rulesRoot '.gitattributes'), "* -text`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($trackedPath, "exact fork bytes`n", [Text.UTF8Encoding]::new($false))
        $asset = "content/$cyrillicFile.png"
        $assetPath = Join-Path $rulesRoot $asset
        [IO.File]::WriteAllBytes($assetPath, [byte[]](137,80,78,71,13,10,26,10,0,254,128))
        & git -C $rulesRoot init --quiet
        & git -C $rulesRoot config user.email tests@example.com
        & git -C $rulesRoot config user.name Tests
        & git -C $rulesRoot add -- .gitattributes $trackedRelative $asset
        & git -C $rulesRoot commit --quiet -m fixture
        $expected = Get-NormalizedTextSha256 ([IO.File]::ReadAllText($trackedPath, [Text.UTF8Encoding]::new($false)))
        $ledger = [ordered]@{
            schemaVersion = 3
            pathDecisions = @(
                [ordered]@{ path = $trackedRelative; requirementId = "ITL-LOCK-001"; disposition = "resolved"; reason = "fixture"; resultSha256 = $expected },
                [ordered]@{ path = $asset; hashMode = 'raw'; resultSha256 = (Get-FileHash -LiteralPath $assetPath).Hash.ToLowerInvariant() },
                [ordered]@{ path = "content/absent.md"; requirementId = "ITL-LOCK-001"; disposition = "downstream-only"; reason = "fixture"; resultSha256 = "<absent>" }
            )
        }
        [IO.File]::WriteAllText($overlayPath, (($ledger | ConvertTo-Json -Depth 8) + "`n"), [Text.UTF8Encoding]::new($false))
        $check = Join-Path $RepoRoot "scripts\test-ai-rules-overlay-lock.ps1"
        $result = & $check -AiRulesRoot $rulesRoot -OverlayPath $overlayPath
        $result.status | Should -Be "passed"
        $result.decisions | Should -Be 3

        # Two invalid UTF-8 bytes can decode to the same replacement character.
        [IO.File]::WriteAllBytes($assetPath, [byte[]](137,80,78,71,13,10,26,10,0,255,128))
        & git -C $rulesRoot add -- $asset
        & git -C $rulesRoot commit --quiet -m binary
        { & $check -AiRulesRoot $rulesRoot -OverlayPath $overlayPath } | Should -Throw "*does not match overlay result for $asset*"
        $ledger.pathDecisions[1].resultSha256 = (Get-FileHash -LiteralPath $assetPath).Hash.ToLowerInvariant()

        $ledger.pathDecisions[0].resultSha256 = "0" * 64
        [IO.File]::WriteAllText($overlayPath, (($ledger | ConvertTo-Json -Depth 8) + "`n"), [Text.UTF8Encoding]::new($false))
        { & $check -AiRulesRoot $rulesRoot -OverlayPath $overlayPath } | Should -Throw "*does not match overlay result*"
    }
}
