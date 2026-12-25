Describe "Vanessa test development and verification" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"

        function Invoke-VanessaFeatureBytePreflightFixture {
            param([byte[]]$FeatureBytes, [string]$WorkflowHelperPath)

            $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-feature-bytes-" + [guid]::NewGuid().ToString("N"))
            try {
                $featureRoot = Join-Path $tempRoot "tests\features"
                New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), $featureRoot | Out-Null
                $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
                [IO.File]::WriteAllText((Join-Path $tempRoot ".agent-1c\project.json"), '{"schemaVersion":1,"baseConfigurationVersion":"PM5","testsPath":"tests/features"}', $utf8NoBom)
                $featurePath = Join-Path $featureRoot "input.feature"
                [IO.File]::WriteAllBytes($featurePath, $FeatureBytes)
                $beforeBytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($featurePath))

                $result = & {
                    . $WorkflowHelperPath -ProjectRoot $tempRoot -Action help *> $null
                    $script:RunErrorCategory = ""
                    $script:RunRequiredAction = ""
                    # This fixture owns byte safety. Selection/proof has its own
                    # integration coverage; retain the real topology parser.
                    function Get-ItlVanessaVerificationSelectionPlan { $null }
                    try {
                        Assert-VanessaVerificationPreflight -Trigger command
                        [pscustomobject]@{ message = "passed"; category = $script:RunErrorCategory; requiredAction = $script:RunRequiredAction }
                    } catch {
                        [pscustomobject]@{ message = $_.Exception.Message; category = $script:RunErrorCategory; requiredAction = $script:RunRequiredAction }
                    }
                }
                $result | Add-Member -NotePropertyName bytesUnchanged -NotePropertyValue ([Convert]::ToBase64String([IO.File]::ReadAllBytes($featurePath)) -eq $beforeBytes)
                return $result
            } finally {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It "uses one verification preflight without a mandatory authoring action or state" {
        $lifecycle = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.lifecycle.ps1") -Raw -Encoding UTF8
        $check = [regex]::Match($lifecycle, '(?s)function Invoke-DevBranchCheck \{(?<body>.*?)\n\}')
        $check.Success | Should -BeTrue
        $check.Groups['body'].Value.IndexOf('Assert-ItlVerificationRepairScope') | Should -BeLessThan $check.Groups['body'].Value.IndexOf('Invoke-DevBranchVanessaRuntimeRelease')
        $check.Groups['body'].Value.IndexOf('Assert-VanessaVerificationPreflight') | Should -BeLessThan $check.Groups['body'].Value.IndexOf('Update-DevBranchBase')
        $check.Groups['body'].Value.IndexOf('Ensure-DevBranchEventLogPendingCursor') | Should -BeLessThan $check.Groups['body'].Value.IndexOf('Update-DevBranchBase')
        $check.Groups['body'].Value | Should -Match '(?s)Invoke-ItlVerificationCycle.+EventLogCursorPath'
        $check.Groups['body'].Value | Should -Match '(?s)catch \{.+Complete-ItlVerificationRepairFailure.+throw'
        $check.Groups['body'].Value | Should -Match 'Invoke-DevBranchVanessaRuntimeRelease'
        $check.Groups['body'].Value | Should -Not -Match 'Authoring'

        $helper = Get-Content -LiteralPath $HelperPath -Raw -Encoding UTF8
        $vanessa = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.vanessa.ps1") -Raw -Encoding UTF8
        $core = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.core.ps1") -Raw -Encoding UTF8
        $compact = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\run-itl-command.ps1") -Raw -Encoding UTF8
        $helper | Should -Not -Match 'prepare-vanessa-authoring|complete-vanessa-authoring|release-e2e-approve-vanessa-fixture|AuthoringResult'
        $vanessa | Should -Not -Match 'AuthoringState|AuthoringVerificationFallback|runner-fallback-pending'
        $core | Should -Not -Match 'authoringStatus|authoringStatePath'
        $compact | Should -Not -Match 'authoringStatus|authoringStatePath'
        Test-Path -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\kilo-command-templates\dev\itl-vanessa-author.md.template") | Should -BeFalse

    }

    It "ships five bounded recipes with a portable example and safe template contracts" {
        $exampleRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\vanessa-authoring-examples"
        $expected = @(
            'integration-persistence.feature',
            'report-output.feature',
            'table-row.feature',
            'ui-navigation.feature',
            'unit-like.feature'
        )
        $features = @(Get-ChildItem -LiteralPath $exampleRoot -File -Filter '*.feature' | Sort-Object Name)
        @($features.Name) | Should -Be $expected

        $portable = Get-Content -LiteralPath (Join-Path $exampleRoot 'unit-like.feature') -Raw -Encoding UTF8
        $portable | Should -Not -Match '@template|<\.\.\.>|<[^>]+>'
        $portable | Should -Match 'Если Результат <> 42 Тогда'

        foreach ($templateName in @($expected | Where-Object { $_ -ne 'unit-like.feature' })) {
            $template = Get-Content -LiteralPath (Join-Path $exampleRoot $templateName) -Raw -Encoding UTF8
            $template | Should -Match '@template'
            $template | Should -Match '<[^>]+>'
        }

        $uiTemplate = Get-Content -LiteralPath (Join-Path $exampleRoot 'ui-navigation.feature') -Raw -Encoding UTF8
        $uiTemplate | Should -Match 'сохраняю навигационную ссылку текущего окна в переменную "Ссылка"'
        $uiTemplate | Should -Match ([regex]::Escape('открываю навигационную ссылку "$Ссылка$"'))
        $uiTemplate | Should -Not -Match ([regex]::Escape('$НавигационнаяСсылка$'))

        $integrationTemplate = Get-Content -LiteralPath (Join-Path $exampleRoot 'integration-persistence.feature') -Raw -Encoding UTF8
        $integrationTemplate | Should -Match 'РегистрНакопления\.<ИмяРегистра>'
        $integrationTemplate | Should -Match '<ОжидаемоеКоличествоДвижений>'

        $warnings = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            Get-VanessaAuthoringLintWarnings -FeatureRecords @($features | ForEach-Object {
                $relativePath = $_.FullName.Substring($RepoRoot.TrimEnd([char]'\').Length).TrimStart([char]'\').Replace('\', '/')
                [pscustomobject]@{ path = $relativePath }
            })
        }
        @($warnings).Count | Should -Be 0
    }

    It "does not classify runMcp as a final Vanessa test process" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            [pscustomobject]@{
                mcp = Test-OneCVanessaTestProcess -ProcessInfo ([pscustomobject]@{ commandLine = '1cv8.exe /TESTMANAGER /CrunMcp;mcpPort=48123' })
                runner = Test-OneCVanessaTestProcess -ProcessInfo ([pscustomobject]@{ commandLine = '1cv8.exe /TESTMANAGER /CStartFeaturePlayer;VAParams=x' })
            }
        }
        $result.mcp | Should -BeFalse
        $result.runner | Should -BeTrue
    }

    It "accepts canonical Russian UTF-8 with optional leading BOM: <withBom>" -TestCases @(
        @{ withBom = $false }
        @{ withBom = $true }
    ) {
        param([bool]$withBom)

        $utf8NoBom = New-Object System.Text.UTF8Encoding($false, $true)
        [byte[]]$content = $utf8NoBom.GetBytes("#language: ru`r`nФункционал: Проверка`r`n`tСценарий: Работает`r`n")
        if ($withBom) {
            [byte[]]$content = @([byte[]](0xEF, 0xBB, 0xBF) + $content)
        }

        $result = Invoke-VanessaFeatureBytePreflightFixture -FeatureBytes $content -WorkflowHelperPath $HelperPath
        $result.message | Should -Be "passed"
        $result.category | Should -Be ""
        $result.bytesUnchanged | Should -BeTrue
    }

    It "rejects invalid UTF-8 with a stable fixture code and byte offset" {
        [byte[]]$prefix = [Text.Encoding]::ASCII.GetBytes("Feature: invalid`n")
        [byte[]]$content = @($prefix + [byte[]](0xC3, 0x28))

        $result = Invoke-VanessaFeatureBytePreflightFixture -FeatureBytes $content -WorkflowHelperPath $HelperPath
        $result.message | Should -Be "ITL_VANESSA_TEST_FIXTURE_INVALID_FEATURE_BYTES: reason=invalid-utf8 path='tests/features/input.feature' byteOffset=$($prefix.Length)"
        $result.category | Should -Be "test-fixture"
        $result.requiredAction | Should -Be "/itl-verify-fix"
    }

    It "rejects NUL and disallowed C0/C1 controls: <name>" -TestCases @(
        @{ name = "nul"; suffix = [byte[]](0x00); reason = "nul"; detail = "" }
        @{ name = "c0"; suffix = [byte[]](0x01); reason = "control-character"; detail = " codePoint=U+0001" }
        @{ name = "c1"; suffix = [byte[]](0xC2, 0x85); reason = "control-character"; detail = " codePoint=U+0085" }
    ) {
        param([string]$name, [byte[]]$suffix, [string]$reason, [string]$detail)

        [byte[]]$prefix = [Text.Encoding]::ASCII.GetBytes("Feature: control`n")
        [byte[]]$content = @($prefix + $suffix)
        $result = Invoke-VanessaFeatureBytePreflightFixture -FeatureBytes $content -WorkflowHelperPath $HelperPath

        $result.message | Should -Be "ITL_VANESSA_TEST_FIXTURE_INVALID_FEATURE_BYTES: reason=$reason path='tests/features/input.feature' byteOffset=$($prefix.Length)$detail"
        $result.category | Should -Be "test-fixture"
        $result.requiredAction | Should -Be "/itl-verify-fix"
    }

    It "installs only Core and the selected edition while preserving Product" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-vanessa-libraries-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), (Join-Path $tempRoot "tests\features\Libraries\Product") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM4","testsPath":"tests/features"}'
            Set-Content -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\Product\keep.feature") -Encoding UTF8 -Value '#language: ru'
            & git -C $tempRoot init *> $null
            & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; Sync-ItlVanessaLibraries }
            $navigationLibrary = Join-Path $tempRoot "tests\features\Libraries\ITL\Core\NavigationLinks.feature"
            Test-Path -LiteralPath $navigationLibrary | Should -BeTrue
            $waitLibrary = Join-Path (Split-Path -Parent $navigationLibrary) 'WaitForClientValue.feature'
            (Get-FileHash -LiteralPath $waitLibrary).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $RepoRoot '.agents/skills/1c-workflow/assets/vanessa-libraries/Core/WaitForClientValue.feature')).Hash
            $navigationText = Get-Content -LiteralPath $navigationLibrary -Raw -Encoding UTF8
            $navigationText | Should -Match 'TestClient'
            ($navigationText -cmatch '(?m)^@ExportScenarios\s*$') | Should -BeTrue
            ($navigationText -cmatch '(?m)^@exportscenarios\s*$') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\ITL\PM4\README.md") | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\ITL\PM5") | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\Product\keep.feature") | Should -BeTrue
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","testsPath":"tests/features"}'
            & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; Sync-ItlVanessaLibraries }
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\ITL\PM4") | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\ITL\PM5\README.md") | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tempRoot "tests\features\Libraries\Product\keep.feature") | Should -BeTrue
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "keeps latest-master reference suites edition-safe and unpinned" {
        $registry = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\vanessa-reference-suites.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $registry.refreshPolicy | Should -Be "latest-master"
        $registry.suites.PM4.branch | Should -Be "master"
        $registry.suites.PM5.branch | Should -Be "master"
        ($registry | ConvertTo-Json -Depth 6) | Should -Not -Match '(?i)commit|[0-9a-f]{40}'
    }

    It "detects a feature committed on the development branch for cheap lint preflight" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-feature-preflight-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c"), (Join-Path $tempRoot "tests\features") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","masterBranch":"master","testsPath":"tests/features"}'
            & git -C $tempRoot init *> $null
            & git -C $tempRoot branch -M master
            & git -C $tempRoot config core.autocrlf false
            & git -C $tempRoot config core.safecrlf false
            & git -C $tempRoot config user.email "tests@example.invalid"
            & git -C $tempRoot config user.name "ITL Tests"
            & git -C $tempRoot add .
            & git -C $tempRoot commit -m baseline *> $null
            & git -C $tempRoot switch -q -c itldev/demo
            Set-Content -LiteralPath (Join-Path $tempRoot "tests\features\committed.feature") -Encoding UTF8 -Value "Feature: Committed`nScenario: Works`n"
            & git -C $tempRoot add tests/features/committed.feature
            & git -C $tempRoot commit -m feature *> $null
            $records = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                @(Get-VanessaChangedFeatureRecords)
            }
            @($records).Count | Should -Be 1
            $records[0].path | Should -Be 'tests/features/committed.feature'
            @($records[0].PSObject.Properties.Name) | Should -Be @('path')
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "continues past five helper-owned attempts and honors a bounded environment override" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-repair-budget-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\dev-branches") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","testsPath":"tests/features"}'
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "tests@example.invalid"
            & git -C $tempRoot config user.name "ITL Tests"
            & git -C $tempRoot commit --allow-empty -m baseline *> $null
            & git -C $tempRoot switch -q -c itldev/demo *> $null
            $state = [ordered]@{ devBranchName='demo'; safeDevBranchName='demo'; devBranch='itldev/demo'; worktreePath=$tempRoot; devBranchInfoBasePath=(Join-Path $tempRoot '.agent-1c\infobases\demo') }
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dev-branches\demo.json") -Encoding UTF8 -Value ($state | ConvertTo-Json)
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $savedLimit = $env:ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS
                $savedPrefixedLimit = $env:AGENT_1C_ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS
                try {
                    $env:ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = $null
                    $env:AGENT_1C_ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = $null
                    $VerificationTrigger = 'repair'
                    Start-ItlVerificationRepairSession *> $null
                    $record = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $missingIdError = try { Use-ItlVerificationRepairAttempt *> $null; 'not-blocked' } catch { $_.Exception.Message }
                    $RepairSessionId = 'wrong-session'
                    $mismatchError = try { Use-ItlVerificationRepairAttempt *> $null; 'not-blocked' } catch { $_.Exception.Message }
                    $RepairSessionId = [string]$record.sessionId
                    foreach ($attempt in 1..5) {
                        $ticket = Use-ItlVerificationRepairAttempt
                        Complete-ItlVerificationRepairFailure -AttemptTicket $ticket
                    }
                    Start-ItlVerificationRepairSession *> $null
                    $checkpointReport = $script:RunUserReport
                    $previous = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $sixth = Use-ItlVerificationRepairAttempt 3>$null
                    Complete-ItlVerificationRepairSession -AttemptTicket $sixth
                    $defaultTerminal = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json

                    $env:ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = '2'
                    Start-ItlVerificationRepairSession *> $null
                    $overrideRecord = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $RepairSessionId = [string]$overrideRecord.sessionId
                    Use-ItlVerificationRepairAttempt *> $null
                    Complete-ItlVerificationRepairFailure
                    $overrideFirstFailureRecord = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    Use-ItlVerificationRepairAttempt *> $null
                    Complete-ItlVerificationRepairFailure
                    $overrideTerminalRecord = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $script:RunRequiredAction = ''
                    $overrideExhaustedError = try { Get-ItlMatchingVerificationRepairSession *> $null; 'not-blocked' } catch { $_.Exception.Message }
                    $overrideExhaustedAction = $script:RunRequiredAction

                    $recoveredState = Read-DevBranchState -Name 'demo'
                    Update-DevBranchState -State $recoveredState -Updates @{ toolingRecoveryId='recovery-for-passed-case'; toolingRecoveredAt=(Get-Date).ToString('o'); toolingRecoveredMutationAt=(Get-Date).ToString('o') }
                    Start-ItlVerificationRepairSession *> $null
                    $passedRecord = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $RepairSessionId = [string]$passedRecord.sessionId
                    foreach ($attempt in 1..2) { Use-ItlVerificationRepairAttempt *> $null }
                    Complete-ItlVerificationRepairSession
                    $passedTerminalRecord = Get-Content -LiteralPath (Get-ItlVerificationRepairStatePath) -Raw -Encoding UTF8 | ConvertFrom-Json
                    $script:RunRequiredAction = ''
                    $passedReuseError = try { Get-ItlMatchingVerificationRepairSession *> $null; 'not-blocked' } catch { $_.Exception.Message }
                    $passedReuseAction = $script:RunRequiredAction

                    $env:ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = '0'
                    $invalidLimitError = try { Start-ItlVerificationRepairSession *> $null; 'not-blocked' } catch { $_.Exception.Message }
                    [pscustomobject]@{
                        defaultMaximum = $record.maximumAttempts
                        overrideMaximum = [int]$overrideRecord.maximumAttempts
                        missingIdError = $missingIdError
                        mismatchError = $mismatchError
                        checkpointReport = $checkpointReport
                        sameSession = $defaultTerminal.sessionId -ceq $record.sessionId
                        fifthAttempt = $previous.attempts
                        sixthAttempt = $defaultTerminal.attempts
                        sixthBasis = $defaultTerminal.runs[-1].basis.status
                        sixthOutcome = $defaultTerminal.runs[-1].outcome
                        overrideExhaustedError = $overrideExhaustedError
                        overrideFirstFailureStatus = [string]$overrideFirstFailureRecord.status
                        overrideTerminalStatus = [string]$overrideTerminalRecord.status
                        overrideExhaustedAction = $overrideExhaustedAction
                        passedTerminalStatus = [string]$passedTerminalRecord.status
                        passedReuseError = $passedReuseError
                        passedReuseAction = $passedReuseAction
                        invalidLimitError = $invalidLimitError
                    }
                } finally {
                    $env:ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = $savedLimit
                    $env:AGENT_1C_ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS = $savedPrefixedLimit
                }
            }
            $result.defaultMaximum | Should -BeNullOrEmpty
            $result.overrideMaximum | Should -Be 2
            $result.missingIdError | Should -Match 'requires RepairSessionId'
            $result.mismatchError | Should -Match 'Repair session mismatch'
            $result.checkpointReport | Should -Match 'Assessment required before the next full run'
            $result.sameSession | Should -BeTrue
            $result.fifthAttempt | Should -Be 5
            $result.sixthAttempt | Should -Be 6
            $result.sixthBasis | Should -BeExactly 'missing'
            $result.sixthOutcome | Should -BeExactly 'completed'
            $result.overrideFirstFailureStatus | Should -Be 'active'
            $result.overrideTerminalStatus | Should -Be 'exhausted'
            $result.overrideExhaustedError | Should -Match 'terminal \(status=exhausted\)'
            $result.overrideExhaustedAction | Should -Be 'report-blocker'
            $result.passedTerminalStatus | Should -Be 'passed'
            $result.passedReuseError | Should -Match 'already passed'
            $result.passedReuseError | Should -Not -Match 'Begin a new /itl-verify-fix'
            $result.passedReuseAction | Should -Be 'stop-repair-and-resume-original-task'
            $result.invalidLimitError | Should -Match 'ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS must be an integer between 1 and 100'
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "keeps direct and filtered Vanessa runs diagnostic-only" {
        $result = & {
            . $HelperPath -ProjectRoot $RepoRoot -Action help *> $null
            $directUpdates = @{}
            Add-VanessaVerificationEvidenceUpdates -Updates $directUpdates -Status 'passed' -Reason 'focused scenario passed' -Commit 'abc' -Fingerprint 'fingerprint' -ReportPath 'report' -LogPath 'log'
            $failedDiagnosticUpdates = @{}
            Add-VanessaVerificationEvidenceUpdates -Updates $failedDiagnosticUpdates -Status 'failed' -Reason 'focused scenario failed' -Commit 'abc' -Fingerprint 'fingerprint' -ReportPath 'report' -LogPath 'log'
            $fullUpdates = @{}
            Add-VanessaVerificationEvidenceUpdates -Updates $fullUpdates -Status 'passed' -Reason 'full suite passed' -Commit 'abc' -Fingerprint 'fingerprint' -ReportPath 'report' -LogPath 'log' -RecordFullVerificationEvidence
            $VanessaFilterTags = '@focused'
            $filteredEligible = Test-ItlFullVerificationProofEligible -Trigger command
            $script:RunErrorCategory = ''
            $script:RunRequiredAction = ''
            $filteredRepairError = try { Assert-ItlVerificationRepairScope -Trigger repair; 'not-blocked' } catch { $_.Exception.Message }
            $filteredRepairCategory = $script:RunErrorCategory
            $filteredRepairAction = $script:RunRequiredAction
            $VanessaFilterTags = ''
            $VanessaFeaturePath = 'tests/features/focused.feature'
            [pscustomobject]@{
                direct = [pscustomobject]$directUpdates
                failedDiagnostic = [pscustomobject]$failedDiagnosticUpdates
                full = [pscustomobject]$fullUpdates
                filteredEligible = $filteredEligible
                featureEligible = Test-ItlFullVerificationProofEligible -Trigger command
                filteredRepairError = $filteredRepairError
                filteredRepairCategory = $filteredRepairCategory
                filteredRepairAction = $filteredRepairAction
            }
        }

        @($result.direct.PSObject.Properties.Name) | Should -Not -Contain 'lastVerificationStatus'
        $result.direct.lastDiagnosticVerificationStatus | Should -Be 'passed'
        @($result.direct.PSObject.Properties.Name) | Should -Not -Contain 'lastVerifiedFingerprint'
        @($result.failedDiagnostic.PSObject.Properties.Name) | Should -Not -Contain 'lastVerificationStatus'
        $result.failedDiagnostic.lastDiagnosticVerificationStatus | Should -Be 'failed'
        @($result.failedDiagnostic.PSObject.Properties.Name) | Should -Not -Contain 'lastVerifiedFingerprint'
        $result.full.lastVerificationStatus | Should -Be 'passed'
        $result.full.lastVerifiedFingerprint | Should -Be 'fingerprint'
        $result.filteredEligible | Should -BeFalse
        $result.featureEligible | Should -BeFalse
        $result.filteredRepairError | Should -Match 'cannot be combined with VanessaFeaturePath or VanessaFilterTags'
        $result.filteredRepairCategory | Should -Be 'runner'
        $result.filteredRepairAction | Should -Be 'repeat-original-diagnostic-without-repair-session'
    }

    It "bypasses missing suite when Vanessa mode is off" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-verification-off-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","testsPath":"missing/features"}'
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "tests@example.invalid"
            & git -C $tempRoot config user.name "ITL Tests"
            & git -C $tempRoot commit --allow-empty -m baseline *> $null
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_TESTING','off','Process')
            $result = & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; try { Assert-VanessaVerificationPreflight -Trigger command; 'passed' } catch { $_.Exception.Message } }
            $result | Should -Be 'passed'
        } finally {
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_TESTING',$null,'Process')
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "reports missing-suite before any infobase update through status JSON (<Model>)" -TestCases @(
        @{ Model='cumulative'; RequiredAction='/itl-verify-fix' },
        @{ Model='default'; RequiredAction='prepare-current-change-plan-and-repeat-original-itl-command' }
    ) {
        param($Model,$RequiredAction)
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-verification-status-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\dev-branches") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","masterBranch":"master","testsPath":"missing/features"}'
            if ($Model -eq 'cumulative') { Set-Content -LiteralPath (Join-Path $tempRoot '.dev.env') -Encoding UTF8 -Value 'ITL_VERIFICATION_MODEL=cumulative' }
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "tests@example.invalid"
            & git -C $tempRoot config user.name "ITL Tests"
            & git -C $tempRoot commit --allow-empty -m baseline *> $null
            & git -C $tempRoot switch -q -c itldev/demo
            $state = [ordered]@{ devBranchName='demo'; safeDevBranchName='demo'; devBranch='itldev/demo'; devBranchKind='configuration'; worktreePath=$tempRoot; devBranchInfoBasePath=(Join-Path $tempRoot '.agent-1c\infobases\demo') }
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dev-branches\demo.json") -Encoding UTF8 -Value ($state | ConvertTo-Json)
            $statusPath = Join-Path $tempRoot ".agent-1c\runs\status.json"
            $logPath = Join-Path $tempRoot ".agent-1c\runs\console.log"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $statusPath) | Out-Null
            $processInfo = New-Object System.Diagnostics.ProcessStartInfo
            $processInfo.FileName = (Get-Command powershell).Source
            $processInfo.UseShellExecute = $false
            $processInfo.CreateNoWindow = $true
            $processInfo.RedirectStandardOutput = $true
            $processInfo.RedirectStandardError = $true
            $processInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$HelperPath`" -ProjectRoot `"$tempRoot`" -Action check-dev-branch -RunStatusPath `"$statusPath`" -RunLogPath `"$logPath`""
            $process = [System.Diagnostics.Process]::Start($processInfo)
            $null = $process.StandardOutput.ReadToEnd()
            $null = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            $process.ExitCode | Should -Be 1
            $status = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $status.stage | Should -Not -Match 'update|designer'
            $status.errorCategory | Should -Be 'missing-suite'
            $status.requiredAction | Should -Be $RequiredAction
            @($status.PSObject.Properties.Name) | Should -Not -Contain 'authoringStatus'
            @($status.PSObject.Properties.Name) | Should -Not -Contain 'authoringStatePath'
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "prints an explicit failed completion route for a legacy direct helper call" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-verification-direct-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c\dev-branches") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"schemaVersion":1,"baseConfigurationVersion":"PM5","masterBranch":"master","testsPath":"missing/features"}'
            Set-Content -LiteralPath (Join-Path $tempRoot '.dev.env') -Encoding UTF8 -Value 'ITL_VERIFICATION_MODEL=cumulative'
            & git -C $tempRoot init *> $null
            & git -C $tempRoot config user.email "tests@example.invalid"
            & git -C $tempRoot config user.name "ITL Tests"
            & git -C $tempRoot commit --allow-empty -m baseline *> $null
            & git -C $tempRoot switch -q -c itldev/demo
            $state = [ordered]@{ devBranchName='demo'; safeDevBranchName='demo'; devBranch='itldev/demo'; devBranchKind='configuration'; worktreePath=$tempRoot; devBranchInfoBasePath=(Join-Path $tempRoot '.agent-1c\infobases\demo') }
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dev-branches\demo.json") -Encoding UTF8 -Value ($state | ConvertTo-Json)
            $processInfo = New-Object System.Diagnostics.ProcessStartInfo
            $processInfo.FileName = (Get-Command powershell).Source
            $processInfo.UseShellExecute = $false
            $processInfo.CreateNoWindow = $true
            $processInfo.RedirectStandardOutput = $true
            $processInfo.RedirectStandardError = $true
            $processInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$HelperPath`" -ProjectRoot `"$tempRoot`" -Action check-dev-branch"
            $process = [System.Diagnostics.Process]::Start($processInfo)
            $null = $process.StandardOutput.ReadToEnd()
            $stderr = $process.StandardError.ReadToEnd()
            $process.WaitForExit()

            $process.ExitCode | Should -Be 1
            $stderr | Should -Match "ITL failure: status=failed"
            $stderr | Should -Match "errorCategory=missing-suite"
            $stderr | Should -Match "requiredAction=/itl-verify-fix"
            $stderr | Should -Match "completion=pending-verification"
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Diagnostic selector input boundary' {
    BeforeAll { $helper=Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/agent-1c.ps1' }
    It 'keeps canonical scope and retained catalog separate from execution, including custom and auxiliary roots' {
        & {
            . $helper -ProjectRoot $TestDrive -Action help *> $null
            function Get-VanessaConfiguredFeaturesPath { 'custom/Сценарии' }
            function Get-VerificationDeclaredInputScopes { @() }
            $script:ActiveAuxiliaryVanessaContext=$null
            $VanessaFeaturePath=''
            $normal=@(Get-VerificationFingerprintScopePaths)
            $VanessaFeaturePath='build/diagnostic.feature'
            (@(Get-VerificationFingerprintScopePaths) -join '|') | Should -BeExactly ($normal -join '|')
            Get-VanessaFeaturesPath | Should -BeExactly 'build/diagnostic.feature'
            function Get-VanessaApplicationFeatureFiles {param($FeaturePath) $FeaturePath | Should -BeExactly 'custom/Сценарии';@()}
            function Read-VerificationSuiteCatalog {param($ApplicationFeatureFiles) [pscustomobject]@{valid=$true;obligations=@([pscustomobject]@{id='coverage';suiteId='retained';retention='retained';inputPaths=@('src/cf/**')});suites=@([pscustomobject]@{id='retained';purpose='acceptance'})}}
            function Read-YAxUnitSuiteCatalog {param($ModuleFiles) [pscustomobject]@{groups=@()}}
            function Get-YAxUnitModuleFiles { @() }
            @(Get-VerificationChangeChecks -Plan ([pscustomobject]@{checks=@([pscustomobject]@{suiteId='retained';reason='The edit changes this result.'})}))[0].id | Should -BeExactly coverage
            $script:ActiveAuxiliaryVanessaContext=[pscustomobject]@{featuresPath='aux/Сценарии'}
            Get-VanessaVerificationFeaturesPath | Should -BeExactly 'aux/Сценарии'
        }
    }
    It 'records and checks exact diagnostic feature bytes without granting full acceptance' {
        & {
            . $helper -ProjectRoot $TestDrive -Action help *> $null
            $feature=Join-Path $TestDrive 'Временный сценарий.feature'
            [IO.File]::WriteAllText($feature,'Функционал: Наблюдение',[Text.UTF8Encoding]::new($false))
            function Get-VerificationLoadedBaseIdentity {param($State) 'target'}
            $VanessaFilterTags='@focused'
            $manifest=Write-VanessaDiagnosticInputManifest -RunDirectory $TestDrive -FeatureFiles @($feature) -State ([pscustomobject]@{})
            Test-VerificationDiagnosticInputsCurrent $manifest | Should -BeTrue
            $updates=@{}
            Add-VanessaVerificationEvidenceUpdates -Updates $updates -Status passed -ReportPath $TestDrive
            @($updates.lastDiagnosticVerificationInputs).Count | Should -Be 1
            $updates.ContainsKey('lastVerifiedFingerprint') | Should -BeFalse
            [IO.File]::AppendAllText($feature,' изменён')
            Test-VerificationDiagnosticInputsCurrent $manifest | Should -BeFalse
        }
    }
}
