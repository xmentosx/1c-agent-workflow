BeforeAll { . (Join-Path $PSScriptRoot "SourceDelivery.TestSupport.ps1") }

Describe "Source develop queue and delivery" {
    It 'admits only the latest passing Develop observation for the exact published candidate' {
        $definition = Get-DeliveryFunctionDefinitions -Names @('Get-PublishedDevelopRunForRelease')
        . ([scriptblock]::Create($definition.Extent.Text))
        $candidate = 'a' * 40
        $tree = 'b' * 40
        $passed = [pscustomobject]@{
            mode='Develop'; commit=$candidate; tree=$tree; status='passed'
            id=('d' * 32); exitCode=0; finishedAt='2026-12-01T10:00:00Z'
        }
        $later = [pscustomobject]@{
            mode='Develop'; commit=$candidate; tree=('e' * 40); status='failed'
            id=('f' * 32); exitCode=1; finishedAt='2026-12-01T10:01:00Z'
        }
        $journal = [pscustomobject]@{ status='ready'; index=[pscustomobject]@{entries=@($passed,$later)} }
        function Read-DeliveryRunHotIndex { $journal }
        function ConvertTo-DeliveryUtcDateTime($Value) { [datetime]$Value }

        (Get-PublishedDevelopRunForRelease -Candidate $candidate -Tree $tree).id | Should -Be $passed.id
        Get-PublishedDevelopRunForRelease -Candidate ('c' * 40) -Tree $tree | Should -BeNullOrEmpty
        $later.tree = $tree
        Get-PublishedDevelopRunForRelease -Candidate $candidate -Tree $tree | Should -BeNullOrEmpty
        $later.tree = 'e' * 40
        $journal.status = 'stale'
        Get-PublishedDevelopRunForRelease -Candidate $candidate -Tree $tree | Should -BeNullOrEmpty
    }

    It "promotes one exact qualified candidate through develop and master without repeating gates" {
            $fixture = $null
            try {
                $fixture = New-DeliveryFixture
                & git -C $fixture.root push --quiet origin "HEAD:refs/heads/master" *> $null
                New-Item -ItemType Directory -Force -Path (Join-Path $fixture.root "tests\pester") | Out-Null
                Set-Content -LiteralPath (Join-Path $fixture.root "tests\pester\ReleaseTrain.Tests.ps1") -Encoding UTF8 -Value "Describe 'release train' { It 'works' { `$true | Should -BeTrue } }"
                Set-Content -LiteralPath (Join-Path $fixture.root "behavior.ps1") -Encoding UTF8 -Value "'release-train'"
                & git -C $fixture.root add --all
                & git -C $fixture.root commit -m "feat: release train" *> $null
                $candidate = (& git -C $fixture.root rev-parse HEAD).Trim()
                Invoke-DeliveryTestPowerShell -Arguments @("-Action", "RegisterChange", "-RepositoryRoot", ('"' + $fixture.root + '"'), "-GateScript", ('"' + $fixture.gate + '"')) | Out-Null
                Remove-Item -LiteralPath $fixture.modeLog -Force -ErrorAction SilentlyContinue

                & git -C $fixture.root switch --quiet -c late-release-change
                Set-Content -LiteralPath (Join-Path $fixture.root 'late.ps1') -Encoding UTF8 -Value "'late'"
                & git -C $fixture.root add late.ps1
                & git -C $fixture.root commit --quiet -m 'late release change'
                $lateHead = (& git -C $fixture.root rev-parse HEAD).Trim()
                & git -C $fixture.root switch --quiet develop
                $localGit = (Join-Path $fixture.root '.git').Replace('\', '/').Replace("'", "'\''")
                $hook = @"
#!/bin/sh
while read old new ref; do
    if test "`$ref" = refs/heads/develop && test "`$new" = '$candidate'; then
        printf '%s\n' 'create refs/itl/develop-queue/late/base $candidate' 'create refs/itl/develop-queue/late/head $lateHead' |
            git --git-dir='$localGit' update-ref --stdin || exit 1
    fi
done
"@
                [IO.File]::WriteAllText((Join-Path $fixture.remote 'hooks/post-receive'), ($hook -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))

                $result = Invoke-DeliveryTestPowerShell -Arguments @("-Action", "PromoteRelease", "-RepositoryRoot", ('"' + $fixture.root + '"'), "-GateScript", ('"' + $fixture.gate + '"'), "-ComponentFinalizerScript", ('"' + $fixture.finalizer + '"'))
                $payload = $result.stdout | ConvertFrom-Json

                $payload.status | Should -Be "released"
                $payload.releaseTrain | Should -BeTrue
                $payload.qualificationReused | Should -BeTrue
                $payload.developPublished | Should -BeTrue
                $payload.masterReleased | Should -BeTrue
                $payload.developQualificationCommit | Should -Be $candidate
                $timing = $payload.qualificationTiming
                $timing.beforeDevelopGateMs | Should -BeGreaterOrEqual 0
                $timing.channels.develop.elapsedMs | Should -BeGreaterThan $timing.beforeDevelopGateMs
                $timing.channels.master.elapsedMs | Should -BeGreaterOrEqual $timing.channels.develop.elapsedMs
                $timing.operationDurationMs | Should -BeGreaterOrEqual $timing.channels.master.elapsedMs
                $timing.operationDurationMs | Should -BeGreaterOrEqual $timing.gateDurationMs
                @((Get-Content -LiteralPath $fixture.modeLog -Encoding UTF8)) | Should -Be @("Develop", "Release")
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim() | Should -Be $candidate
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -Be $candidate
                (& git -C $fixture.root rev-parse refs/itl/develop-queue/late/base).Trim() | Should -Be $candidate
                (& git -C $fixture.root rev-parse refs/itl/develop-queue/late/head).Trim() | Should -Be $lateHead
                @(& git -C $fixture.root for-each-ref refs/itl/develop-queue).Count | Should -Be 2
            } finally { Remove-DeliveryFixture -Fixture $fixture }
        }

    It 'releases the published tree with only exact-head deferrals and preserves the queue' {
        $fixture = $null
        try {
            $fixture = New-DeliveryFixture
            $base = $fixture.base
            & git -C $fixture.root push --quiet origin HEAD:refs/heads/master
            & git -C $fixture.root commit --quiet --allow-empty -m 'published release candidate'
            $candidate = (& git -C $fixture.root rev-parse HEAD).Trim()
            & git -C $fixture.root push --quiet origin HEAD:refs/heads/develop
            & git -C $fixture.root switch --quiet -c deferred-release-change
            New-Item -ItemType Directory -Force -Path (Join-Path $fixture.root 'tests\pester') | Out-Null
            Set-Content -LiteralPath (Join-Path $fixture.root 'tests\pester\Future.Tests.ps1') -Value "Describe 'future' { It 'works' { `$true | Should -BeTrue } }"
            & git -C $fixture.root add tests/pester/Future.Tests.ps1
            & git -C $fixture.root commit --quiet -m 'future change'
            $head = (& git -C $fixture.root rev-parse HEAD).Trim()
            $argsForDelivery = @('-RepositoryRoot', ('"'+$fixture.root+'"'), '-GateScript', ('"'+$fixture.gate+'"'), '-ComponentFinalizerScript', ('"'+$fixture.finalizer+'"'))
            Invoke-DeliveryTestPowerShell -Arguments ($argsForDelivery + @('-Action','RegisterChange','-BaseRef',$candidate,'-QueueId','future')) | Out-Null
            & git -C $fixture.root switch --quiet develop
            Invoke-DeliveryTestPowerShell -Arguments ($argsForDelivery + @('-Action','PublishDevelop','-DeferEntry','future','-DeferReason','fixture-deferred')) -AllowFailure | Out-Null
            $prefix = 'refs/itl/develop-queue/future'
            $deferral = (& git -C $fixture.root rev-parse --verify "$prefix/deferred").Trim()
            $deferral | Should -Match '^[a-f0-9]{40}$'
            $result = (Invoke-DeliveryTestPowerShell -Arguments ($argsForDelivery + @('-Action','ReleaseMaster'))).stdout | ConvertFrom-Json
            $result.masterReleased | Should -BeTrue
            (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -BeExactly $candidate
            (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim() | Should -BeExactly $candidate
            (& git -C $fixture.root rev-parse "$prefix/base").Trim() | Should -BeExactly $candidate
            (& git -C $fixture.root rev-parse "$prefix/head").Trim() | Should -BeExactly $head
            (& git -C $fixture.root rev-parse "$prefix/deferred").Trim() | Should -BeExactly $deferral
            & git -C $fixture.root update-ref "$prefix/head" $candidate
            $advanced = Invoke-DeliveryTestPowerShell -Arguments ($argsForDelivery + @('-Action','ReleaseMaster')) -AllowFailure
            $advanced.stderr | Should -Match 'DELIVERY_RELEASE_QUEUE_NOT_EMPTY'
        } finally { Remove-DeliveryFixture $fixture }
    }

    It "promotes from a detached worktree while develop stays checked out in the main checkout" {
            $fixture = $null
            try {
                $fixture = New-DeliveryFixture
                & git -C $fixture.root push --quiet origin "HEAD:refs/heads/master" *> $null
                & git -C $fixture.root switch --quiet -c feature/detached-train
                New-Item -ItemType Directory -Force -Path (Join-Path $fixture.root "tests\pester") | Out-Null
                Set-Content -LiteralPath (Join-Path $fixture.root "tests\pester\DetachedTrain.Tests.ps1") -Encoding UTF8 -Value "Describe 'detached train' { It 'works' { `$true | Should -BeTrue } }"
                Set-Content -LiteralPath (Join-Path $fixture.root "behavior.ps1") -Encoding UTF8 -Value "'detached-train'"
                & git -C $fixture.root add --all; & git -C $fixture.root commit --quiet -m "feat: detached release train" *> $null
                Invoke-DeliveryTestPowerShell -Arguments @("-Action", "RegisterChange", "-RepositoryRoot", ('"' + $fixture.root + '"'), "-GateScript", ('"' + $fixture.gate + '"')) | Out-Null
                & git -C $fixture.root switch --quiet develop
                $localDevelop = (& git -C $fixture.root rev-parse develop).Trim()
                $publisher = Join-Path ([IO.Path]::GetTempPath()) ("itl публикация worktree " + [guid]::NewGuid().ToString("N"))
                & git -C $fixture.root worktree add --quiet --detach $publisher "origin/develop" *> $null
                $LASTEXITCODE | Should -Be 0

                $result = Invoke-DeliveryTestPowerShell -Arguments @("-Action", "PromoteRelease", "-RepositoryRoot", ('"' + $publisher + '"'), "-GateScript", ('"' + (Join-Path $publisher 'fake-gate.ps1') + '"'), "-ComponentFinalizerScript", ('"' + (Join-Path $publisher 'fake-component-finalizer.ps1') + '"')) -AllowFailure
                $result.exitCode | Should -Be 0 -Because $result.stderr
                $payload = $result.stdout | ConvertFrom-Json
                $payload.status | Should -Be "released"; $payload.qualificationReused | Should -BeTrue
                $published = (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim()
                $published | Should -Not -Be $localDevelop
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -Be $published
                (& git -C $fixture.root rev-parse develop).Trim() | Should -Be $localDevelop
                @(& git -C $fixture.root status --porcelain) | Should -BeNullOrEmpty
            } finally { Remove-DeliveryFixture -Fixture $fixture }
        }

    It "keeps master unreleased when the checked-out develop holds local-only commits" {
            $fixture = $null
            try {
                $fixture = New-DeliveryFixture
                & git -C $fixture.root push --quiet origin "HEAD:refs/heads/master" *> $null
                $master = (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim()
                & git -C $fixture.root switch --quiet -c feature/local-only
                New-Item -ItemType Directory -Force -Path (Join-Path $fixture.root "tests\pester") | Out-Null
                Set-Content -LiteralPath (Join-Path $fixture.root "tests\pester\LocalOnly.Tests.ps1") -Encoding UTF8 -Value "Describe 'local only' { It 'works' { `$true | Should -BeTrue } }"
                Set-Content -LiteralPath (Join-Path $fixture.root "behavior.ps1") -Encoding UTF8 -Value "'local-only'"
                & git -C $fixture.root add --all; & git -C $fixture.root commit --quiet -m "feat: queued change" *> $null
                Invoke-DeliveryTestPowerShell -Arguments @("-Action", "RegisterChange", "-RepositoryRoot", ('"' + $fixture.root + '"'), "-GateScript", ('"' + $fixture.gate + '"')) | Out-Null
                & git -C $fixture.root switch --quiet develop
                Set-Content -LiteralPath (Join-Path $fixture.root "unpublished.txt") -Encoding UTF8 -Value "local"
                & git -C $fixture.root add unpublished.txt; & git -C $fixture.root commit --quiet -m "local-only develop commit" *> $null
                $publisher = Join-Path ([IO.Path]::GetTempPath()) ("itl публикация worktree " + [guid]::NewGuid().ToString("N"))
                & git -C $fixture.root worktree add --quiet --detach $publisher "origin/develop" *> $null

                $result = Invoke-DeliveryTestPowerShell -Arguments @("-Action", "PromoteRelease", "-RepositoryRoot", ('"' + $publisher + '"'), "-GateScript", ('"' + (Join-Path $publisher 'fake-gate.ps1') + '"'), "-ComponentFinalizerScript", ('"' + (Join-Path $publisher 'fake-component-finalizer.ps1') + '"')) -AllowFailure
                $result.exitCode | Should -Not -Be 0
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim() | Should -Not -Be $master
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -Be $master
            } finally { Remove-DeliveryFixture -Fixture $fixture }
        }

    It 'handles an interrupted release train with a newer queue and <Case>' -ForEach @(
        @{ Case = 'valid proof'; Expected = '' }
        @{ Case = 'push not yet recorded'; Expected = '' }
        @{ Case = 'protected reconciliation already landed'; Expected = '' }
        @{ Case = 'develop moved'; Expected = 'DELIVERY_FROZEN_PROMOTION_REMOTE_CHANGED' }
        @{ Case = 'master changed the tree'; Expected = 'DELIVERY_FROZEN_PROMOTION_TREE_CHANGED' }
        @{ Case = 'missing Release proof'; Expected = 'DELIVERY_FROZEN_PROMOTION_PROOF_INVALID' }
    ) {
        $fixture = New-DeliveryFixture
        try {
            & git -C $fixture.root push --quiet origin 'HEAD:refs/heads/master'
            & git -C $fixture.root switch --quiet -c feature/release-train
            Set-Content -LiteralPath (Join-Path $fixture.root 'behavior.ps1') -Encoding UTF8 -Value "'resume-train'"
            [void](New-Item -ItemType Directory -Force -Path (Join-Path $fixture.root 'tests/pester'))
            Set-Content -LiteralPath (Join-Path $fixture.root 'tests/pester/ResumeTrain.Tests.ps1') -Encoding UTF8 -Value 'Describe "resume train" { It "works" { $true | Should -BeTrue } }'
            & git -C $fixture.root add behavior.ps1 tests/pester/ResumeTrain.Tests.ps1
            & git -C $fixture.root commit --quiet -m 'queued release'
            $candidate = (& git -C $fixture.root rev-parse HEAD).Trim()
            $candidateTree = (& git -C $fixture.root rev-parse 'HEAD^{tree}').Trim()
            $arguments = @('-RepositoryRoot', ('"' + $fixture.root + '"'), '-GateScript', ('"' + $fixture.gate + '"'))
            $publishArguments = $arguments + @('-ComponentFinalizerScript', ('"' + $fixture.finalizer + '"'))
            Invoke-DeliveryTestPowerShell -Arguments ($arguments + @('-Action', 'RegisterChange', '-QueueId', 'train')) | Out-Null
            Remove-Item -LiteralPath $fixture.modeLog
            $hookPath = Join-Path $fixture.remote 'hooks/update'
            [IO.File]::WriteAllText($hookPath, "#!/bin/sh`ntest ""`$1"" != refs/heads/master`n", [Text.UTF8Encoding]::new($false))

            $interrupted = Invoke-DeliveryTestPowerShell -Arguments ($publishArguments + @('-Action', 'PromoteRelease')) -AllowFailure
            $interrupted.exitCode | Should -Not -Be 0
            $interrupted.stderr | Should -Match 'DELIVERY_ATOMIC_RELEASE_REJECTED'
            Remove-Item -LiteralPath $hookPath
            (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim() | Should -Be $candidate
            (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -Be $fixture.base
            $attemptPath = Join-Path $fixture.root '.git/itl/publication-attempts/develop.json'
            $attempt = Get-Content -LiteralPath $attemptPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $attempt.phase | Should -Be 'remote-pushed'
            $journal = Join-Path $fixture.root '.git/itl/operations'
            $first = Get-Content -LiteralPath (Join-Path $journal "$($attempt.publicationTrace.id).json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $first.publication.channels.develop.commit | Should -BeExactly $candidate
            $first.publication.channels.develop.recovered | Should -BeFalse
            $first.publication.channels.PSObject.Properties['master'] | Should -BeNullOrEmpty

            Set-Content -LiteralPath (Join-Path $fixture.root 'late.ps1') -Encoding UTF8 -Value "'late'"
            & git -C $fixture.root add late.ps1
            & git -C $fixture.root commit --quiet -m 'late registration'
            $late = (& git -C $fixture.root rev-parse HEAD).Trim()
            # Reuse the frozen ID with an advanced head and add an independent
            # entry. The new base/head pairs must survive recovery.
            foreach ($id in @('train', 'late')) {
                & git -C $fixture.root update-ref "refs/itl/develop-queue/$id/base" $candidate
                & git -C $fixture.root update-ref "refs/itl/develop-queue/$id/head" $late
            }
            $standalone = Invoke-DeliveryTestPowerShell -Arguments ($arguments + @('-Action', 'ReleaseMaster')) -AllowFailure
            $standalone.stderr | Should -Match 'DELIVERY_RELEASE_QUEUE_NOT_EMPTY'

            $beforeMaster = $fixture.base
            $beforeDevelop = $candidate
            switch ($Case) {
                'push not yet recorded' {
                    $attempt.phase = 'component-finalized'
                    [IO.File]::WriteAllText($attemptPath, ($attempt | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
                }
                'protected reconciliation already landed' {
                    $squashed = (& git -C $fixture.root commit-tree $candidateTree -p $fixture.base -m 'protected master squash').Trim()
                    $reconciled = (& git -C $fixture.root commit-tree $candidateTree -p $candidate -p $squashed -m 'reconcile protected master').Trim()
                    & git -C $fixture.root push --quiet --atomic origin "${squashed}:refs/heads/master" "${reconciled}:refs/heads/develop"
                    $LASTEXITCODE | Should -Be 0
                    $beforeMaster = $squashed
                }
                'develop moved' {
                    & git -C $fixture.root push --quiet origin "${late}:refs/heads/develop"
                    $beforeDevelop = $late
                }
                'master changed the tree' {
                    & git -C $fixture.root switch --quiet --detach $fixture.base
                    Set-Content -LiteralPath (Join-Path $fixture.root 'master.ps1') -Encoding UTF8 -Value "'master'"
                    & git -C $fixture.root add master.ps1
                    & git -C $fixture.root commit --quiet -m 'divergent master'
                    $beforeMaster = (& git -C $fixture.root rev-parse HEAD).Trim()
                    & git -C $fixture.root push --quiet origin 'HEAD:refs/heads/master'
                }
                'missing Release proof' {
                    $runRoot = Join-Path $fixture.root '.git/itl/runs'
                    $proof = Get-ChildItem -LiteralPath $runRoot -Filter '*-release-*.json'
                    @($proof).Count | Should -Be 1
                    Remove-Item -LiteralPath $proof.FullName
                }
            }

            $result = Invoke-DeliveryTestPowerShell -Arguments ($publishArguments + @('-Action', 'PromoteRelease')) -AllowFailure
            if ($Expected) {
                $result.exitCode | Should -Not -Be 0
                $result.stderr | Should -Match $Expected
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/develop).Trim() | Should -Be $beforeDevelop
                (& git --git-dir=$($fixture.remote) rev-parse refs/heads/master).Trim() | Should -Be $beforeMaster
                Test-Path -LiteralPath $attemptPath | Should -BeTrue
            } else {
                if ($result.exitCode -ne 0) { throw $result.stderr }
                $released = $result.stdout | ConvertFrom-Json
                $released.status | Should -Be 'released'
                $released.resumedReleaseTrain | Should -BeTrue
                $released.qualificationReused | Should -BeTrue
                foreach ($branch in @('develop', 'master')) {
                    (& git --git-dir=$($fixture.remote) rev-parse "refs/heads/$branch^{tree}").Trim() | Should -Be $candidateTree
                }
                Test-Path -LiteralPath $attemptPath | Should -BeFalse
            }
            $linked = @(Get-ChildItem -LiteralPath $journal -Filter '*.json' -File | ForEach-Object {
                Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            } | Where-Object { $_.publication.trace.id -ceq $attempt.publicationTrace.id })
            $linked.Count | Should -Be 2
            @($linked.publication.trace.startedAt | Select-Object -Unique).Count | Should -Be 1
            $resumeRecord = $linked | Where-Object id -ne $first.id
            if ($Expected) {
                $resumeRecord.publication.channels.PSObject.Properties['master'] | Should -BeNullOrEmpty
            } else {
                $resumeRecord.publication.channels.master.commit | Should -BeExactly $released.masterCommit
                $resumeRecord.publication.channels.master.recovered | Should -Be ($released.masterCommit -ceq $beforeMaster)
                ([datetime]$resumeRecord.publication.channels.master.at) | Should -BeGreaterOrEqual ([datetime]$first.publication.channels.develop.at)
            }
            foreach ($id in @('train', 'late')) {
                (& git -C $fixture.root rev-parse "refs/itl/develop-queue/$id/base").Trim() | Should -Be $candidate
                (& git -C $fixture.root rev-parse "refs/itl/develop-queue/$id/head").Trim() | Should -Be $late
            }
            @(Get-Content -LiteralPath $fixture.modeLog -Encoding UTF8) | Should -Be @('Develop', 'Release')
        } finally { Remove-DeliveryFixture -Fixture $fixture }
    }

    It "resumes the saved ReleaseMaster merge and rejects the plan after the remote moves" {
        $fixture = New-DeliveryFixture
        $oldFailure = $env:ITL_TEST_FAIL_DELIVERY_RELEASE
        try {
            & git -C $fixture.root switch --quiet -c master
            $frozenSupport = Join-Path $PSScriptRoot 'SourceDeliveryFrozen.TestSupport.ps1'
            if (Test-Path -LiteralPath $frozenSupport -PathType Leaf) {
                # Newer shims require a published supervisor to resume a plan.
                . $frozenSupport
                Copy-FrozenSupervisorClosure -Fixture $fixture
            }
            Set-Content -LiteralPath (Join-Path $fixture.root 'master.txt') -Value 'master'
            & git -C $fixture.root add --all
            & git -C $fixture.root commit --quiet -m 'advance master'
            & git -C $fixture.root push --quiet origin master
            & git -C $fixture.root switch --quiet develop
            Set-Content -LiteralPath (Join-Path $fixture.root 'develop.txt') -Value 'develop'
            & git -C $fixture.root add develop.txt
            & git -C $fixture.root commit --quiet -m 'advance develop'
            & git -C $fixture.root push --quiet origin develop
            $LASTEXITCODE | Should -Be 0
            New-Item -ItemType Directory -Path (Join-Path $fixture.root 'build') | Out-Null
            $arguments = @('-Action', 'ReleaseMaster', '-RepositoryRoot', ('"' + $fixture.root + '"'), '-GateScript', ('"' + $fixture.gate + '"'))
            $env:ITL_TEST_FAIL_DELIVERY_RELEASE = 'true'
            $failed = Invoke-DeliveryTestPowerShell -Arguments $arguments -AllowFailure
            $failed.exitCode | Should -Not -Be 0
            @(Get-Content -LiteralPath $fixture.modeLog -Encoding UTF8) | Should -Be @('Develop', 'Release')
            $saved = @(Get-ChildItem -LiteralPath (Join-Path $fixture.root '.git/itl/plans/v1') -Filter '*.json')
            $saved.Count | Should -Be 1
            $plan = Get-Content -LiteralPath $saved[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $env:ITL_TEST_FAIL_DELIVERY_RELEASE = 'false'
            $resumeArguments = $arguments + @('-ResumePlan', $plan.planId)
            $released = (Invoke-DeliveryTestPowerShell -Arguments $resumeArguments).stdout | ConvertFrom-Json
            $released.status | Should -Be 'released'
            $released.planId | Should -Be $plan.planId
            $released.candidateCommit | Should -Be $plan.candidate.commit
            $released.tree | Should -Be $plan.candidate.tree
            @(Get-Content -LiteralPath $fixture.candidateLog -Encoding UTF8) | Should -Be @(
                "Develop $($plan.candidate.commit)", "Release $($plan.candidate.commit)",
                "Develop $($plan.candidate.commit)", "Release $($plan.candidate.commit)"
            )

            & git -C $fixture.root pull --quiet --ff-only origin develop
            $LASTEXITCODE | Should -Be 0
            $moved = Invoke-DeliveryTestPowerShell -Arguments $resumeArguments -AllowFailure
            $moved.exitCode | Should -Not -Be 0
            $moved.stderr | Should -Match 'DELIVERY_RESUME_PLAN_MISMATCH'
            @(Get-Content -LiteralPath $fixture.candidateLog -Encoding UTF8).Count | Should -Be 4
        } finally {
            $env:ITL_TEST_FAIL_DELIVERY_RELEASE = $oldFailure
            Remove-DeliveryFixture -Fixture $fixture
        }
    }

    It "never uses force push for develop or master" {
            Get-DeliverySourceText -All | Should -Not -Match 'push[^\r\n]*(--force|-f\b|--force-with-lease)'
            $text = Get-DeliverySourceText -Name 'source-delivery-candidate.ps1'
            foreach ($marker in @('${candidate}:refs/heads/develop', 'push", "--atomic"', 'HEAD:refs/heads/master')) { $text | Should -Match ([regex]::Escape($marker)) }
        }

    It "uses a GitHub pull request for protected master and reconciles develop without force" {
            $fixture = $null
            $fakeBin = $null
            $oldPath = $env:PATH
            $oldGhScript = $env:ITL_TEST_GH_SCRIPT
            $oldGhRemote = $env:ITL_TEST_GH_REMOTE
            try {
                $fixture = New-DeliveryFixture
                & git --git-dir=$($fixture.remote) update-ref refs/heads/master $fixture.base
                Set-Content -LiteralPath (Join-Path $fixture.root "release.txt") -Encoding UTF8 -Value "qualified"
                & git -C $fixture.root add release.txt
                & git -C $fixture.root commit --quiet -m "feat: protected release" *> $null
                & git -C $fixture.root push --quiet origin develop *> $null
                $candidate = (& git -C $fixture.root rev-parse HEAD).Trim()
                $candidateTree = (& git -C $fixture.root rev-parse 'HEAD^{tree}').Trim()

                $fakeBin = Join-Path ([IO.Path]::GetTempPath()) ("fake gh путь " + [guid]::NewGuid().ToString("N"))
                New-Item -ItemType Directory -Force -Path $fakeBin | Out-Null
                $fakeGhScript = Join-Path $fakeBin "fake-gh.ps1"
                [IO.File]::WriteAllText($fakeGhScript, @'
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$CliArgs)
    if ($CliArgs[0] -eq 'repo' -and $CliArgs[1] -eq 'view') { 'fixture/repository'; exit 0 }
    if ($CliArgs[0] -eq 'pr' -and $CliArgs[1] -eq 'list') { exit 0 }
    if ($CliArgs[0] -eq 'pr' -and $CliArgs[1] -eq 'create') { 'https://github.com/fixture/repository/pull/17'; exit 0 }
    if ($CliArgs[0] -eq 'pr' -and $CliArgs[1] -eq 'view') { '17'; exit 0 }
    if ($CliArgs[0] -eq 'pr' -and $CliArgs[1] -eq 'merge') {
        if ($CliArgs -contains '--rebase') { "GraphQL: This branch can't be rebased"; exit 33 }
        if (-not ($CliArgs -contains '--squash')) { exit 34 }
        $line = @(& git --git-dir=$env:ITL_TEST_GH_REMOTE for-each-ref '--format=%(objectname) %(refname)' 'refs/heads/itl/release-master-*' | Select-Object -First 1)
        if (-not $line) { exit 31 }
        $parts = $line[0] -split ' ', 2
        $candidate = $parts[0]
        $releaseRef = $parts[1]
        $tree = (& git --git-dir=$env:ITL_TEST_GH_REMOTE rev-parse "$candidate^{tree}").Trim()
        $master = (& git --git-dir=$env:ITL_TEST_GH_REMOTE rev-parse refs/heads/master).Trim()
        $env:GIT_AUTHOR_NAME = 'GitHub Fixture'; $env:GIT_AUTHOR_EMAIL = 'fixture@example.invalid'
        $env:GIT_COMMITTER_NAME = 'GitHub Fixture'; $env:GIT_COMMITTER_EMAIL = 'fixture@example.invalid'
        $rebased = (& git --git-dir=$env:ITL_TEST_GH_REMOTE commit-tree $tree -p $master -m 'rebase protected release').Trim()
        & git --git-dir=$env:ITL_TEST_GH_REMOTE update-ref refs/heads/master $rebased $master
        if ($LASTEXITCODE -ne 0) { exit 32 }
        & git --git-dir=$env:ITL_TEST_GH_REMOTE update-ref -d $releaseRef $candidate
        'merged'; exit 0
    }
    exit 30
'@, [Text.UTF8Encoding]::new($false))
                $fakeGhCommand = @'
    @echo off
    powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%ITL_TEST_GH_SCRIPT%" %*
    exit /b %ERRORLEVEL%
'@
                [IO.File]::WriteAllText((Join-Path $fakeBin "gh.cmd"), $fakeGhCommand, [Text.Encoding]::ASCII)
                $env:ITL_TEST_GH_SCRIPT = $fakeGhScript
                $env:ITL_TEST_GH_REMOTE = $fixture.remote
                $env:PATH = $fakeBin + [IO.Path]::PathSeparator + $oldPath

                $definitions = @(Get-DeliveryFunctionDefinitions -Names @(
                    'Invoke-DeliveryGitHubCli',
                    'Get-ReleaseRemoteCommit',
                    'Complete-ReleaseDevelopReconciliation',
                    'Publish-ReleaseThroughGitHubPullRequest', 'Add-DeliveryPublicationObservation'
                ) | ForEach-Object { $_.Extent.Text })
                $payload = & {
                    param([string[]]$FunctionDefinitions, [string]$Root, [string]$Repository, [string]$Commit, [string]$Tree, [string]$ExpectedMaster)
                    . (Join-Path $RepoRoot "scripts\git-path-list.ps1")
                    function Invoke-WorktreeGit {
                        param([string]$Root, [string[]]$Arguments, [switch]$AllowFailure)
                        return Invoke-RepositoryGit -RepositoryRoot $Root -Arguments $Arguments -AllowFailure:$AllowFailure
                    }
                    foreach ($definition in $FunctionDefinitions) { Invoke-Expression $definition }
                    $script:Remote = "origin"
                    function Update-DeliveryOperation {}
                    $previous = Get-Variable -Name ActiveOperation -Scope Script -ValueOnly -ErrorAction SilentlyContinue
                    $script:ActiveOperation = [pscustomobject]@{ publication = [pscustomobject]@{ channels = [pscustomobject]@{} } }
                    try {
                        $result = Publish-ReleaseThroughGitHubPullRequest -CandidateRoot $Root -Repository $Repository -Candidate $Commit -CandidateTree $Tree -ExpectedDevelop $Commit -ExpectedMaster $ExpectedMaster
                        $script:ActiveOperation.publication.channels.master.commit | Should -BeExactly $result.masterCommit
                        $script:ActiveOperation.publication.channels.master.recovered | Should -BeFalse
                        $result
                    } finally { $script:ActiveOperation = $previous }
                } $definitions $fixture.root "fixture/repository" $candidate $candidateTree $fixture.base

                $payload.mode | Should -Be "github-pull-request"
                $payload.pullRequest | Should -Be "17"
                $payload.masterCommit | Should -Not -Be $candidate
                (& git --git-dir=$($fixture.remote) rev-parse "$($payload.masterCommit)^{tree}").Trim() | Should -Be $candidateTree
                (& git --git-dir=$($fixture.remote) rev-parse "$($payload.developCommit)^{tree}").Trim() | Should -Be $candidateTree
                & git --git-dir=$($fixture.remote) merge-base --is-ancestor $payload.masterCommit $payload.developCommit
                $LASTEXITCODE | Should -Be 0
                $releaseSource = (Get-DeliveryFunctionDefinitions -Names @('Release-DevelopToMaster')).Extent.Text
                $releaseSource | Should -Match ([regex]::Escape('Publish-ReleaseThroughGitHubPullRequest'))
            } finally {
                $env:PATH = $oldPath
                if ($null -eq $oldGhScript) { Remove-Item Env:ITL_TEST_GH_SCRIPT -ErrorAction SilentlyContinue } else { $env:ITL_TEST_GH_SCRIPT = $oldGhScript }
                if ($null -eq $oldGhRemote) { Remove-Item Env:ITL_TEST_GH_REMOTE -ErrorAction SilentlyContinue } else { $env:ITL_TEST_GH_REMOTE = $oldGhRemote }
                Remove-DeliveryFixture -Fixture $fixture
                if ($fakeBin) { Remove-Item -LiteralPath $fakeBin -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
}
