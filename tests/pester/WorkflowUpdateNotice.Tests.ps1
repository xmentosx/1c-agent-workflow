BeforeAll {
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $context = Initialize-WorkflowPesterContext
    $helper = Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    $lib = Join-Path (Split-Path $helper -Parent) 'lib'
    . (Join-Path $lib 'agent-1c.core.ps1')
    . (Join-Path $lib 'agent-1c.lifecycle.ps1')
    . (Join-Path $lib 'agent-1c.vanessa.ps1')
    . (Join-Path $lib 'agent-1c.workflow-update-notice.ps1')
    $installed = 'a' * 40
    $first = 'b' * 40
    $second = 'c' * 40
    $now = [datetime]::Parse('2026-11-29T09:00:00Z').ToUniversalTime()
}

Describe 'Installed workflow update notices' {
    BeforeEach {
        $noticeContext = @{ channel = 'develop'; installed = $installed; path = (Join-Path $TestDrive ('состояние проекта ' + [guid]::NewGuid() + '.json')) }
    }

    It 'reads the exact published ref and treats the installed tip as current' {
        Mock Invoke-ItlNativeProcessCapture {
            param($FilePath, $Arguments, $TimeoutSeconds)
            $TimeoutSeconds | Should -Be 3
            $Arguments[-2] | Should -Be (Get-WorkflowPackageDefaultRepo)
            return @{ exitCode = 0; stdout = "$first`t$($Arguments[-1])`n" }
        }
        foreach ($channel in 'master', 'develop') {
            $noticeContext.channel = $channel
            Get-ItlWorkflowPublishedUpdate $noticeContext | Should -BeExactly $first
        }
        Should -Invoke Invoke-ItlNativeProcessCapture -Exactly 1 -ParameterFilter { $Arguments[-1] -ceq 'refs/heads/master' }
        Should -Invoke Invoke-ItlNativeProcessCapture -Exactly 1 -ParameterFilter { $Arguments[-1] -ceq 'refs/heads/develop' }

        $noticeContext.installed = $first
        Get-ItlWorkflowPublishedUpdate $noticeContext | Should -BeNullOrEmpty

        Mock Invoke-ItlNativeProcessCapture { @{ exitCode = 0; stdout = "$first`trefs/heads/master`n" } }
        { Get-ItlWorkflowPublishedUpdate $noticeContext } | Should -Throw
    }

    It 'checks on demand and shows three spaced notices for each published version' {
        Mock Get-ItlWorkflowPublishedUpdate { $first }
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now
        Get-ItlWorkflowUpdateNotice $noticeContext -StatusOnly -Now $now | Should -Match 'bbbbbbbb'
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now | Should -Match '\*\*.*develop.*bbbbbbbb.*itl-update-workflow'
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddHours(23)
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now.AddHours(23) | Should -BeNullOrEmpty
        Should -Invoke Get-ItlWorkflowPublishedUpdate -Exactly 1

        foreach ($day in 1, 2) {
            Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddDays($day)
            Get-ItlWorkflowUpdateNotice $noticeContext -Now $now.AddDays($day) | Should -Match 'bbbbbbbb'
        }
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddDays(9)
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now.AddDays(9) | Should -BeNullOrEmpty
        Get-ItlWorkflowUpdateNotice $noticeContext -StatusOnly -Now $now.AddDays(9) | Should -Match 'bbbbbbbb'

        Mock Get-ItlWorkflowPublishedUpdate { $second }
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddDays(10)
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now.AddDays(10) | Should -Match 'cccccccc'
        $noticeContext.installed = $second
        Get-ItlWorkflowUpdateNotice $noticeContext -StatusOnly | Should -BeNullOrEmpty
    }

    It 'does not wait for a concurrent worktree and respects a failed check interval' {
        Mock Get-ItlWorkflowPublishedUpdate { throw 'offline' }
        $lock = [IO.File]::Open(($noticeContext.path + '.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now
            Get-ItlWorkflowUpdateNotice $noticeContext -Now $now | Should -BeNullOrEmpty
            Should -Invoke Get-ItlWorkflowPublishedUpdate -Exactly 0
        } finally { $lock.Dispose() }

        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddHours(2)
        Should -Invoke Get-ItlWorkflowPublishedUpdate -Exactly 1
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now | Should -BeNullOrEmpty
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now.AddDays(1)
        Should -Invoke Get-ItlWorkflowPublishedUpdate -Exactly 2
    }

    It 'rebuilds disposable state after unreadable JSON' {
        Write-Utf8TextAtomic -Path $noticeContext.path -Value '{'
        Mock Get-ItlWorkflowPublishedUpdate { $first }
        Invoke-ItlWorkflowUpdateNoticeCheck $noticeContext -Now $now
        Get-ItlWorkflowUpdateNotice $noticeContext -Now $now | Should -Match 'bbbbbbbb'
    }

    It 'uses the main installation channel and one state path for linked worktrees' -TestCases @(
        @{ channel = 'master' }, @{ channel = 'develop' }
    ) {
        param($channel)
        $main = Join-Path $TestDrive ('основной проект ' + $channel)
        $linked = Join-Path $TestDrive ('рабочая копия ' + $channel)
        $null = git init --quiet --initial-branch=master $main
        $null = git -C $main -c user.name=ITL -c user.email=tests@example.invalid commit --allow-empty --quiet -m fixture
        $null = git -C $main worktree add --quiet -b itldev/testing $linked
        $mainLock = Join-Path $main '.agent-1c/dependency-lock.json'
        Write-Utf8TextAtomic -Path $mainLock -Value (@{
            dependencies = @{ workflowPackage = @{ repo = (Get-WorkflowPackageDefaultRepo); ref = $channel; commit = $installed } }
        } | ConvertTo-Json -Depth 5)
        Mock Get-EnvValue {
            param($Name, $Default)
            return $Default
        }
        $script:ProjectRoot = $main
        $fromMain = Get-ItlWorkflowUpdateNoticeContext
        $script:ProjectRoot = $linked
        $fromLinked = Get-ItlWorkflowUpdateNoticeContext
        $fromLinked.channel | Should -BeExactly $channel
        $fromLinked.installed | Should -Be $installed
        $fromLinked.path | Should -Be $fromMain.path

        Mock Get-ItlWorkflowPublishedUpdate { $first }
        Invoke-ItlWorkflowUpdateNoticeCheck $fromMain -Now ([datetime]::UtcNow)
        Get-ItlWorkflowUpdateNotice $fromLinked | Should -Match 'bbbbbbbb'
        Get-ItlWorkflowUpdateNotice $fromMain | Should -BeNullOrEmpty

        $status = Invoke-TestPowerShellFile -FilePath $helper -Arguments @('-ProjectRoot', $main, '-Action', 'status')
        $status.exitCode | Should -Be 0 -Because (($status.stderr + $status.stdout) -join "`n")
        ($status.stdout -join "`n") | Should -Match ("$channel.*bbbbbbbb.*itl-update-workflow")
        (Read-ItlWorkflowUpdateNoticeState $fromMain.path).count | Should -Be 1

        Mock Get-EnvValue { 'master' } -ParameterFilter { $Name -eq 'ITL_WORKFLOW_REF' }
        if ($channel -eq 'develop') { Get-ItlWorkflowUpdateNoticeContext | Should -BeNullOrEmpty }
    }
}
