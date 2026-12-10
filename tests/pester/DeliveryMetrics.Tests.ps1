BeforeAll {
    . (Join-Path $PSScriptRoot "TestSupport.ps1")
    $context = Initialize-WorkflowPesterContext
    $RepoRoot = $context.RepoRoot
}

Describe "Delivery target report" {
    It "reports weekly targets from existing run records, counting retries of a qualified tree" {
        $runRoot = Join-Path $TestDrive "журнал прогонов с пробелом"
        New-Item -ItemType Directory -Force -Path $runRoot | Out-Null
        $records = @(
            @{ mode = "Targeted"; status = "passed"; at = "2026-11-17T08:00:00Z"; min = 5; tree = "t1" },
            @{ mode = "Targeted"; status = "passed"; at = "2026-11-17T09:00:00Z"; min = 8; tree = "t2" },
            @{ mode = "Targeted"; status = "failed"; at = "2026-11-17T10:00:00Z"; min = 60; tree = "t3"; error = "Targeted source gate exceeded its hard/no-progress budget." },
            @{ mode = "Targeted"; status = "failed"; at = "2026-11-17T11:00:00Z"; min = 4; tree = "t3"; error = "Targeted source gate failed with exit code 1." },
            @{ mode = "Develop"; status = "passed"; at = "2026-11-18T08:00:00Z"; min = 30; tree = "c1" },
            @{ mode = "Release"; status = "failed"; at = "2026-11-18T09:00:00Z"; min = 20; tree = "c1"; error = "release-e2e failed with exit code 1." },
            @{ mode = "Release"; status = "passed"; at = "2026-11-18T10:00:00Z"; min = 25; tree = "c1" },
            @{ mode = "Develop"; status = "passed"; at = "2026-11-18T12:00:00Z"; min = 20; tree = "c2" },
            @{ mode = "Release"; status = "passed"; at = "2026-11-18T12:30:00Z"; min = 15; tree = "c2" },
            @{ mode = "Develop"; status = "passed"; at = "2026-11-18T13:00:00Z"; min = 14; tree = "c3" },
            @{ mode = "Release"; status = "failed"; at = "2026-11-18T13:20:00Z"; min = 7; tree = "c3" },
            @{ mode = "Targeted"; status = "passed"; at = "2026-10-01T08:00:00Z"; min = 99; tree = "old" }
        )
        $index = 0
        foreach ($record in $records) {
            $index++
            $run = [ordered]@{ schemaVersion = 3; mode = $record.mode; status = $record.status; startedAt = $record.at; durationMs = [int64]($record.min * 60000); tree = $record.tree; error = $(if ($record.ContainsKey("error")) { $record.error } else { "" }) }
            [IO.File]::WriteAllText((Join-Path $runRoot ("run-$index.json")), ($run | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        }
        [IO.File]::WriteAllText((Join-Path $runRoot "broken.json"), "{ not json", [Text.UTF8Encoding]::new($false))

        $attemptPath = Join-Path $TestDrive 'контрольная точка.json'
        $attempt = @{
            phase = 'develop-qualified'; candidate = 'candidate-3'; startedAt = '2026-11-20T10:30:00Z'
            failures = @(
                @{stage='Release';lastFailedAt='2026-11-20T11:30:00Z'},
                @{stage='Develop';lastFailedAt='2026-11-20T11:00:00Z'}
            )
        }
        [IO.File]::WriteAllText($attemptPath, ($attempt | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
        $run = Invoke-TestPowerShellFile -FilePath (Join-Path $RepoRoot "scripts\delivery-metrics.ps1") -Arguments @("-RunRoot", $runRoot, "-AttemptPath", $attemptPath, "-Weeks", "1", "-Now", "2026-11-20T12:00:00Z")
        $run.exitCode | Should -Be 0 -Because $run.combinedText
        $report = ($run.stdout -join [Environment]::NewLine) | ConvertFrom-Json
        $report.targets.targetedP90Minutes | Should -Be 10
        @($report.weeks).Count | Should -Be 1
        $week = $report.weeks[0]
        $week.week | Should -Be "2026-11-16"
        $week.runs | Should -Be 11
        $week.targetedRuns | Should -Be 4
        $week.targetedTimeouts | Should -Be 1
        $week.targetedFailureRate | Should -Be 0.5
        $week.targetedP90Minutes | Should -Be 8
        $week.publications | Should -Be 2
        # Develop 30 + failed Release 20 + passed Release 25 on the qualified tree.
        $week.publicationP90Minutes | Should -Be 75
        $week.firstPassQualifications | Should -Be 1
        $week.firstPassQualificationP90Minutes | Should -Be 35
        $week.unqualifiedTrees | Should -Be 1
        $week.unqualifiedGateMinutes | Should -Be 21
        $report.currentAttempt.candidate | Should -Be 'candidate-3'
        $report.currentAttempt.phase | Should -Be 'develop-qualified'
        $report.currentAttempt.elapsedMinutes | Should -Be 90
        $report.currentAttempt.failedStage | Should -Be 'Release'
        $week.repeatedFailuresOnUnchangedTree | Should -Be 1
        $week.failedHours | Should -Be 1.5
        $report.latestWeek | Should -Be "missed: publicationP90Minutes, repeatedFailuresOnUnchangedTree"
    }

    It 'reports verified branch wall times across attempts and ignores recovered times' {
        $runs = Join-Path $TestDrive 'gate records'
        $operations = Join-Path $TestDrive 'журнал операций'
        [void](New-Item -ItemType Directory -Path $runs, $operations)
        $trace = @{ id = ('a' * 32); startedAt = '2026-11-15T23:50:00Z'; action = 'PromoteRelease' }
        $other = @{ id = ('c' * 32); startedAt = '2026-11-16T02:15:00Z'; action = 'ReleaseMaster' }
        $observations = @(
            @{ id = ('a' * 32); trace = $trace; channels = @{develop=@{commit=('e'*40);at='2026-11-16T00:10:00Z';recovered=$false}} },
            @{ id = ('b' * 32); trace = $trace; channels = @{master=@{commit=('f'*40);at='2026-11-16T03:00:00Z';recovered=$false}} },
            @{ id = ('d' * 32); trace = $trace; channels = @{master=@{commit=('f'*40);at='2026-11-16T01:00:00Z';recovered=$true}} },
            @{ id = ('c' * 32); trace = $other; channels = @{master=@{commit=('f'*40);at='2026-11-16T02:30:00Z';recovered=$false}} }
        )
        foreach ($observation in $observations) {
            $record = @{id=$observation.id; publication=@{trace=$observation.trace;channels=$observation.channels}}
            [IO.File]::WriteAllText((Join-Path $operations "$($observation.id).json"), ($record | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        }
        $run = Invoke-TestPowerShellFile -FilePath (Join-Path $RepoRoot 'scripts/delivery-metrics.ps1') -Arguments @(
            '-RunRoot', $runs, '-OperationRoot', $operations, '-Weeks', '1', '-Now', '2026-11-20T12:00:00Z')
        $run.exitCode | Should -Be 0 -Because $run.combinedText
        $report = ($run.stdout -join [Environment]::NewLine) | ConvertFrom-Json
        $week = $report.weeks[0]
        $week.runs | Should -Be 0
        $week.publicationP90Minutes | Should -BeNullOrEmpty
        $week.verifiedDevelopPublications | Should -Be 1
        $week.verifiedMasterPublications | Should -Be 2
        $week.developWallP90Minutes | Should -Be 20
        $week.masterWallP90Minutes | Should -Be 190
        $week.developToMasterSamples | Should -Be 1
        $week.developToMasterP90Minutes | Should -Be 170
    }
}
