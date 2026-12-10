BeforeAll { . (Join-Path $PSScriptRoot 'SourceDeliveryFrozen.TestSupport.ps1') }
Describe 'Pre-push remote movement recovery' {
    It 'preserves the original checkpoint and explicitly qualifies the new remote combination' {
        $fixture=$null; $prior=$env:ITL_TEST_FAIL_COMPONENT_FINALIZER
        try {
            $fixture=New-FrozenFixture
            $alpha=Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            $env:ITL_TEST_FAIL_COMPONENT_FINALIZER='true'
            (Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure).exitCode | Should -Not -Be 0
            $attempt=Read-FrozenAttempt $fixture
            $oldPlan=[string]$attempt.planId
            $checkpointPath=Join-Path $fixture.root '.git/itl/publication-attempts/develop.json'
            $checkpoint=[IO.File]::ReadAllText($checkpointPath)
            & git -C $fixture.root switch --quiet -c foreign $fixture.base
            $foreign=Add-FrozenTask $fixture foreign
            & git -C $fixture.root push --quiet origin HEAD:develop
            $LASTEXITCODE | Should -Be 0
            $env:ITL_TEST_FAIL_COMPONENT_FINALIZER=$null
            $refused=Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure
            $refused.exitCode | Should -Not -Be 0
            $refused.stderr | Should -Match 'DELIVERY_REMOTE_MOVED'
            $unwrapped=$refused.stderr.Replace("`r",'').Replace("`n",'')
            $unwrapped | Should -Match $fixture.base
            $unwrapped | Should -Match $foreign
            [IO.File]::ReadAllText($checkpointPath) | Should -BeExactly $checkpoint
            @((Get-Content -LiteralPath $fixture.modeLog)|Where-Object {$_ -eq 'Develop'}).Count | Should -Be 1
            $planned=(Invoke-FrozenDelivery $fixture Plan).stdout | ConvertFrom-Json
            & git -C $fixture.root merge-base --is-ancestor $foreign $planned.candidate.commit
            $LASTEXITCODE | Should -Be 0
            [IO.File]::ReadAllText($checkpointPath) | Should -BeExactly $checkpoint
            $published=(Invoke-FrozenDelivery $fixture PublishDevelop @('-Replan',$oldPlan)).stdout | ConvertFrom-Json
            $published.commit | Should -BeExactly $planned.candidate.commit
            $published.planId | Should -Not -Be $oldPlan
            foreach($head in @($alpha,$foreign)){ & git -C $fixture.root merge-base --is-ancestor $head $published.commit; $LASTEXITCODE | Should -Be 0 }
            @((Get-Content -LiteralPath $fixture.modeLog)|Where-Object {$_ -eq 'Develop'}).Count | Should -Be 2
            @(& git -C $fixture.root for-each-ref refs/itl/develop-queue).Count | Should -Be 0
            @(& git -C $fixture.root status --porcelain).Count | Should -Be 0
        } finally { $env:ITL_TEST_FAIL_COMPONENT_FINALIZER=$prior; Remove-DeliveryFixture $fixture }
    }
    It 'rebuilds a checkpoint that failed before pinning its plan from the re-registered fix' {
        $fixture=$null; $prior=$env:ITL_TEST_FAIL_DELIVERY_FULL
        try {
            $fixture=New-FrozenFixture
            Set-DeliveryAiRulesLock -Fixture $fixture -CompatibilityStatus 'pending'
            $broken=Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            $promoter=@('-CompatibilityPromoterScript',('"'+$fixture.promoter+'"'))
            $env:ITL_TEST_FAIL_DELIVERY_FULL='true'
            (Invoke-FrozenDelivery $fixture PublishDevelop $promoter -AllowFailure).exitCode | Should -Not -Be 0
            $attempt=Read-FrozenAttempt $fixture
            [string]$(if($attempt.PSObject.Properties['planId']){$attempt.planId}) | Should -BeNullOrEmpty
            @($attempt.queue.head) | Should -Be @($broken)
            $env:ITL_TEST_FAIL_DELIVERY_FULL=$null
            $fixed=Add-FrozenTask $fixture fix
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            $published=(Invoke-FrozenDelivery $fixture PublishDevelop $promoter).stdout | ConvertFrom-Json
            & git -C $fixture.root merge-base --is-ancestor $fixed $published.commit
            $LASTEXITCODE | Should -Be 0
            @(Get-ChildItem -LiteralPath (Join-Path $fixture.root '.git/itl/publication-attempts/replaced/unplanned') -Filter '*.json').Count | Should -Be 1
            @((Get-Content -LiteralPath $fixture.modeLog)|Where-Object {$_ -eq 'Full'}).Count | Should -Be 2
            @(& git -C $fixture.root for-each-ref refs/itl/develop-queue).Count | Should -Be 0
        } finally { $env:ITL_TEST_FAIL_DELIVERY_FULL=$prior; Remove-DeliveryFixture $fixture }
    }
    It 'stops a pinned plan whose entry was re-registered before any gate and names the replan' {
        # 2026-11-11: plan f68824bc froze head 2ff47734; the re-registered fix 210cdfd5 was
        # accepted, yet a plain PublishDevelop rebuilt the stale candidate for an hour.
        $fixture=$null; $prior=$env:ITL_TEST_FAIL_DELIVERY_DEVELOP
        try {
            $fixture=New-FrozenFixture
            # This fixture's gate can fail inside Develop, after the plan is pinned.
            $gateText=[IO.File]::ReadAllText($fixture.gate)
            $seam='if ($Mode -eq ''Develop'') {'
            $gateText.Contains($seam) | Should -BeTrue
            $gateText=$gateText.Replace($seam,('if ($Mode -eq ''Develop'' -and $env:ITL_TEST_FAIL_DELIVERY_DEVELOP -eq ''true'') { exit 18 }'+"`r`n"+$seam))
            [IO.File]::WriteAllText($fixture.gate,$gateText,[Text.UTF8Encoding]::new($true))
            & git -C $fixture.root add --all; & git -C $fixture.root commit --quiet -m 'test: Develop gate failure seam'; & git -C $fixture.root push --quiet origin HEAD:develop
            $fixture.base=(& git -C $fixture.root rev-parse HEAD).Trim()
            $alpha=Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            # The pinned plan fails inside its Develop gate, as plan f68824bc did.
            $env:ITL_TEST_FAIL_DELIVERY_DEVELOP='true'
            (Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure).exitCode | Should -Not -Be 0
            $oldPlan=[string](Read-FrozenAttempt $fixture).planId
            $oldPlan | Should -Not -BeNullOrEmpty
            $checkpointPath=Join-Path $fixture.root '.git/itl/publication-attempts/develop.json'
            $checkpoint=[IO.File]::ReadAllText($checkpointPath)
            $env:ITL_TEST_FAIL_DELIVERY_DEVELOP=$null
            $fixed=Add-FrozenTask $fixture fix
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            $developRuns=@((Get-Content -LiteralPath $fixture.modeLog)|Where-Object {$_ -eq 'Develop'}).Count
            $refused=Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure
            $refused.exitCode | Should -Not -Be 0
            $unwrapped=$refused.stderr.Replace("`r",'').Replace("`n",'')
            $unwrapped | Should -Match 'DELIVERY_QUEUE_ADVANCED'
            $unwrapped | Should -Match "'alpha' frozen $alpha accepted $fixed"
            $unwrapped | Should -Match ([regex]::Escape("-Replan '$oldPlan'"))
            [IO.File]::ReadAllText($checkpointPath) | Should -BeExactly $checkpoint
            @((Get-Content -LiteralPath $fixture.modeLog)|Where-Object {$_ -eq 'Develop'}).Count | Should -Be $developRuns
            $published=(Invoke-FrozenDelivery $fixture PublishDevelop @('-Replan',$oldPlan)).stdout | ConvertFrom-Json
            & git -C $fixture.root merge-base --is-ancestor $fixed $published.commit
            $LASTEXITCODE | Should -Be 0
        } finally { $env:ITL_TEST_FAIL_DELIVERY_DEVELOP=$prior; Remove-DeliveryFixture $fixture }
    }
}
Describe 'Failing registered range deferral' {
    It 'preserves the candidate after a Develop E2E failure with a speculative Pester report' {
        $fixture = $null
        $prior = $env:ITL_TEST_SPECULATIVE_PESTER_WITH_DEVELOP_FAILURE
        try {
            $fixture = New-FrozenFixture
            Set-Content -LiteralPath (Join-Path $fixture.root 'scripts/test.ps1') -Encoding UTF8 -Value "param([string[]]`$Path) if (Test-Path -LiteralPath (Join-Path `$PSScriptRoot '..\broken.marker')) { exit 1 }; exit 0"
            & git -C $fixture.root add --all
            & git -C $fixture.root commit --quiet -m 'test: focused runner'
            & git -C $fixture.root push --quiet origin HEAD:develop
            $fixture.base = (& git -C $fixture.root rev-parse HEAD).Trim()
            $alpha = Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            & git -C $fixture.root switch --quiet -c beta $fixture.base
            Set-Content -LiteralPath (Join-Path $fixture.root 'broken.marker') -Encoding UTF8 -Value 'tests/pester/beta.Tests.ps1'
            $beta = Add-FrozenTask $fixture beta
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','beta') | Out-Null

            $env:ITL_TEST_SPECULATIVE_PESTER_WITH_DEVELOP_FAILURE = 'true'
            $run = Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure
            $run.exitCode | Should -Not -Be 0
            $status = (Invoke-FrozenDelivery $fixture Status @('-StatusDetail','Full')).stdout | ConvertFrom-Json
            $status.runHistory.lastRuns[0].failure.stage | Should -BeExactly 'develop-e2e-upgrade-prerun'
            $status.deferredQueue | Should -BeNullOrEmpty
            @($status.queue.head | Sort-Object) | Should -Be @(@($alpha,$beta) | Sort-Object)
            $status.deferralHistory.total | Should -Be 0
            (& git -C $fixture.root ls-remote origin refs/heads/develop).Split("`t")[0] | Should -BeExactly $fixture.base
        } finally {
            $env:ITL_TEST_SPECULATIVE_PESTER_WITH_DEVELOP_FAILURE = $prior
            Remove-DeliveryFixture $fixture
        }
    }

    It 'defers the one range that alone fails, publishes the rest in the same operation, and re-registration lifts it' {
        $fixture=$null
        try {
            $fixture=New-FrozenFixture
            Set-DeliveryAiRulesLock -Fixture $fixture -CompatibilityStatus 'pending'
            # Attribution reruns only the failing files through the candidate's own runner.
            Set-Content -LiteralPath (Join-Path $fixture.root 'scripts/test.ps1') -Encoding UTF8 -Value "param([string[]]`$Path) if (Test-Path -LiteralPath (Join-Path `$PSScriptRoot '..\broken.marker')) { exit 1 }; exit 0"
            & git -C $fixture.root add --all; & git -C $fixture.root commit --quiet -m 'test: focused runner'; & git -C $fixture.root push --quiet origin HEAD:develop
            $fixture.base=(& git -C $fixture.root rev-parse HEAD).Trim()
            $alpha=Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            & git -C $fixture.root switch --quiet -c beta $fixture.base
            Set-Content -LiteralPath (Join-Path $fixture.root 'broken.marker') -Encoding UTF8 -Value 'tests/pester/beta.Tests.ps1'
            $beta=Add-FrozenTask $fixture beta
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','beta') | Out-Null
            $promoter=@('-CompatibilityPromoterScript',('"'+$fixture.promoter+'"'))
            $attributionLogs={ @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Force -Filter 'itl-source-attribution-*' | ForEach-Object FullName) }
            $logsBefore=& $attributionLogs

            $run=Invoke-FrozenDelivery $fixture PublishDevelop $promoter
            $published=$run.stdout | ConvertFrom-Json
            # Attribution without a preserved candidate owns its temp log root.
            @(& $attributionLogs | Where-Object { $_ -notin $logsBefore }) | Should -BeNullOrEmpty
            & git -C $fixture.root merge-base --is-ancestor $alpha $published.commit; $LASTEXITCODE | Should -Be 0
            & git -C $fixture.root merge-base --is-ancestor $beta $published.commit; $LASTEXITCODE | Should -Not -Be 0
            @($published.deferredEntries.id) | Should -Be @('beta')
            $published.deferredEntries[0].reason | Should -Match 'tests/pester/beta\.Tests\.ps1'
            $status=(Invoke-FrozenDelivery $fixture Status).stdout | ConvertFrom-Json
            @($status.queue.id) | Should -Be @('beta')
            @($status.deferredQueue.id) | Should -Be @('beta')
            $status.deferredQueue[0].head | Should -Be $beta

            & git -C $fixture.root rm --quiet broken.marker
            Add-Content -LiteralPath (Join-Path $fixture.root 'tests/pester/beta.Tests.ps1') -Value '# fixed' -Encoding UTF8
            & git -C $fixture.root add --all; & git -C $fixture.root commit --quiet -m 'fix: beta'
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','beta') | Out-Null
            @(& git -C $fixture.root for-each-ref refs/itl/develop-queue/beta/deferred).Count | Should -Be 0
            # The lifted deferral stays countable after its ref is gone.
            $history=(Invoke-FrozenDelivery $fixture Status @('-StatusDetail','Full')).stdout | ConvertFrom-Json
            $history.deferredQueue | Should -BeNullOrEmpty
            $history.deferralHistory.total | Should -Be 1
            $history.deferralHistory.recent[0].id | Should -BeExactly 'beta'
            $history.deferralHistory.recent[0].head | Should -Be $beta
            $history.deferralHistory.recent[0].reason | Should -Match 'tests/pester/beta\.Tests\.ps1'
        } finally { Remove-DeliveryFixture $fixture }
    }
    It 'defers an agent-diagnosed range with its dependents and replaces the pinned plan in one command' {
        $fixture=$null; $prior=$env:ITL_TEST_FAIL_COMPONENT_FINALIZER
        try {
            $fixture=New-FrozenFixture
            $alpha=Add-FrozenTask $fixture alpha
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','alpha') | Out-Null
            & git -C $fixture.root switch --quiet -c beta $fixture.base
            $beta=Add-FrozenTask $fixture beta
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','beta') | Out-Null
            # gamma is stacked on beta: its range cannot reach develop without beta.
            $gamma=Add-FrozenTask $fixture gamma
            Invoke-FrozenDelivery $fixture RegisterChange @('-QueueId','gamma') | Out-Null
            $env:ITL_TEST_FAIL_COMPONENT_FINALIZER='true'
            (Invoke-FrozenDelivery $fixture PublishDevelop -AllowFailure).exitCode | Should -Not -Be 0
            $env:ITL_TEST_FAIL_COMPONENT_FINALIZER=$null
            $oldPlan=[string](Read-FrozenAttempt $fixture).planId
            $oldPlan | Should -Match '^[a-f0-9]{64}$'
            $checkpointPath=Join-Path $fixture.root '.git/itl/publication-attempts/develop.json'
            $checkpoint=[IO.File]::ReadAllText($checkpointPath)
            $reason=@('-DeferReason','"Develop E2E upgrade fails on beta"')

            $refused=Invoke-FrozenDelivery $fixture PublishDevelop (@('-DeferEntry','beta')+$reason) -AllowFailure
            $refused.exitCode | Should -Not -Be 0
            $unwrapped=$refused.stderr.Replace("`r",'').Replace("`n",'')
            $unwrapped | Should -Match 'DELIVERY_DEFER_DEPENDENT_ENTRIES'
            $unwrapped | Should -Match "-DeferEntry 'beta,gamma'"
            @(& git -C $fixture.root for-each-ref refs/itl/develop-queue/beta/deferred).Count | Should -Be 0
            [IO.File]::ReadAllText($checkpointPath) | Should -BeExactly $checkpoint

            $published=(Invoke-FrozenDelivery $fixture PublishDevelop (@('-DeferEntry','beta,gamma')+$reason)).stdout | ConvertFrom-Json
            $published.planId | Should -Not -Be $oldPlan
            & git -C $fixture.root merge-base --is-ancestor $alpha $published.commit; $LASTEXITCODE | Should -Be 0
            foreach($head in @($beta,$gamma)){ & git -C $fixture.root merge-base --is-ancestor $head $published.commit; $LASTEXITCODE | Should -Not -Be 0 }
            @($published.deferredEntries.id) | Should -Be @('beta','gamma')
            $published.deferredEntries[0].reason | Should -BeExactly 'Develop E2E upgrade fails on beta'
            $status=(Invoke-FrozenDelivery $fixture Status).stdout | ConvertFrom-Json
            @($status.queue.id) | Should -Be @('beta','gamma')
            @($status.deferredQueue.id) | Should -Be @('beta','gamma')
            @($status.deferredQueue.head) | Should -Be @($beta,$gamma)
            $history=(Invoke-FrozenDelivery $fixture Status @('-StatusDetail','Full')).stdout | ConvertFrom-Json
            $history.deferralHistory.total | Should -Be 2
            @($history.deferralHistory.recent.id | Sort-Object) | Should -Be @('beta','gamma')
            @($history.deferralHistory.recent.stage | Sort-Object -Unique) | Should -Be @('requested')
            Test-Path -LiteralPath (Join-Path $fixture.root ".git/itl/publication-attempts/replaced/$oldPlan") | Should -BeTrue
        } finally { $env:ITL_TEST_FAIL_COMPONENT_FINALIZER=$prior; Remove-DeliveryFixture $fixture }
    }
}
