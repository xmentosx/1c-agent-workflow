BeforeAll {
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $context = Initialize-WorkflowPesterContext
    $script:QueueHelper = $context.HelperPath
    $script:QueueSupport = Join-Path $PSScriptRoot 'TestSupport.ps1'
    $script:QueueRegistryBefore = $env:ITL_PORT_REGISTRY_HOME
    $env:ITL_PORT_REGISTRY_HOME = Join-Path $TestDrive 'общий реестр'

    function New-QueueProject {
        param([string]$Name, [string[]]$Branches, [string]$Source = '')
        $root = Join-Path $TestDrive "Очередь $Name"
        $main = Join-Path $root 'main база'
        New-Item -ItemType Directory -Force -Path $main | Out-Null
        & git -C $main init --quiet
        & git -C $main -c user.name=Test -c user.email=test@example.com commit --allow-empty --quiet -m init
        $project = @{ main = $main; branches = @{} }
        foreach ($branch in $Branches) {
            $path = Join-Path $root "ветка $branch"
            & git -C $main worktree add --quiet --detach $path
            $project.branches[$branch] = $path
        }
        foreach ($path in @($main) + @($project.branches.Values)) {
            [IO.File]::WriteAllText((Join-Path $path '.dev.env'), "SOURCE_INFOBASE_PATH=$(if ($Source) { $Source } else { Join-Path $root 'Подключённая ИБ' })`r`nSOURCE_USES_REPOSITORY=true`r`n", [Text.UTF8Encoding]::new($false))
        }
        return $project
    }

    function Set-QueueRecord {
        param([hashtable]$Project, [string]$Branch, [string]$Stage, [datetime]$Updated = (Get-Date), [datetime]$Approved = (Get-Date), [switch]$Applied)
        $path = $Project.branches[$Branch]
        $states = Join-Path $path '.agent-1c/dev-branches'
        New-Item -ItemType Directory -Force -Path $states | Out-Null
        $record = [ordered]@{ stage = $Stage; mode = 'review'; updatedAt = $Updated.ToString('o'); approvedAt = $Approved.ToString('o'); applied = $(if ($Applied) { @{ baseVersion = 1 } } else { $null }) }
        $state = [ordered]@{ devBranchName = $Branch; safeDevBranchName = $Branch; devBranch = "itldev/$Branch"; worktreePath = $path; repositoryTransfer = $record }
        [IO.File]::WriteAllText((Join-Path $states "$Branch.json"), ($state | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    }

    function Start-QueueWorker {
        # Enters the real lifecycle operation, reports it and leaves by the given signal.
        param([string]$Root, [string]$Branch, [string]$RequestedAction, [string]$Step, [string]$Log, [int]$HoldMilliseconds = 0)
        $worker = Join-Path $TestDrive 'queue-worker.ps1'
        Set-Content -LiteralPath $worker -Encoding UTF8 -Value @'
param($Helper, $Root, $Branch, $RequestedAction, $Step, $Log, [int]$Hold)
. $Helper -ProjectRoot $Root -Action help *> $null
$DevBranchName = $Branch
$RepositoryTransferStep = $Step
function Get-RepositoryTransferQueueLimits { [pscustomobject]@{ turnSeconds = 40; stalledSeconds = 3600; pollSeconds = 1 } }
function Read-DevBranchState { Read-DevBranchStateFile -Path (Join-Path $Root ".agent-1c/dev-branches/$Branch.json") }
Enter-Agent1cLifecycleOperation -RequestedAction $RequestedAction
try {
    [IO.File]::AppendAllText($Log, "$Branch`n")
    Start-Sleep -Milliseconds $Hold
    Complete-Agent1cLifecycleOperation -Status succeeded -ExitCode 0
} finally { Exit-Agent1cLifecycleOperation }
'@
        Start-Job -ScriptBlock {
            param($Support, $Worker, $WorkerArguments)
            . $Support
            $env:LIFECYCLE_LOCK_TIMEOUT_SECONDS = '40'
            Invoke-TestPowerShellFile -FilePath $Worker -Arguments $WorkerArguments
        } -ArgumentList $script:QueueSupport, $worker, @('-Helper', $script:QueueHelper, '-Root', $Root, '-Branch', $Branch, '-RequestedAction', $RequestedAction, '-Step', $Step, '-Log', $Log, '-Hold', [string]$HoldMilliseconds)
    }

    function Wait-Queue {
        param([scriptblock]$Probe)
        $deadline = (Get-Date).AddSeconds(30)
        do {
            $value = & $Probe
            if ($value) { return $value }
            Start-Sleep -Milliseconds 100
        } while ((Get-Date) -lt $deadline)
        throw 'Queue fixture did not reach its handshake.'
    }

    function Get-QueueWaiter {
        param([string]$Root)
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $Root '.agent-1c/locks/lifecycle-waiters') -Filter '*.json' -ErrorAction SilentlyContinue)) {
            $record = Read-Agent1cLifecycleOperationRecord -Path $file.FullName -ExistingPublication
            if ($null -ne $record -and [string]$record['resource'] -eq 'repository-transfer-turn') { return $record }
        }
    }

    function Receive-QueueWorker {
        param($Job)
        $Job | Wait-Job -Timeout 60 | Out-Null
        $Job.State | Should -Be Completed
        $result = Receive-Job $Job
        $result.exitCode | Should -Be 0 -Because $result.combinedText
    }

    function Get-QueueBlock {
        # The admission decision as another branch sees it, without waiting.
        param([hashtable]$Project, [string]$Branch, [string]$Action = 'repository-transfer', [scriptblock]$Before = {})
        & {
            . $script:QueueHelper -ProjectRoot $Project.branches[$Branch] -Action help *> $null
            $script:Failure = ''
            function Set-RunFailureContext { param($Category, $RequiredAction) $script:Failure = $RequiredAction }
            . $Before
            try { [pscustomobject]@{ block = (Get-RepositoryTransferTurnBlock -RequestedAction $Action); error = ''; action = '' } }
            catch { [pscustomobject]@{ block = $null; error = $_.Exception.Message; action = $script:Failure } }
        }
    }
}

AfterAll {
    $env:ITL_PORT_REGISTRY_HOME = $script:QueueRegistryBefore
    foreach ($name in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
}

Describe 'Repository transfer queue between projects' {
    # The helper keeps the first .dev.env of a process; every test uses its own infobase.
    BeforeEach { foreach ($name in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') } }

    BeforeAll {
        function Register-QueueMember {
            param([hashtable]$Project, [string]$Branch)
            & {
                . $script:QueueHelper -ProjectRoot $Project.branches[$Branch] -Action help *> $null
                Register-RepositoryTransferMember
            }
        }
    }

    It 'gives one infobase to one project at a time and orders the waiting branches of both' {
        $source = Join-Path $TestDrive 'Общая ИБ двух проектов'
        $first = New-QueueProject 'проект один' @('one', 'two') $source
        $second = New-QueueProject 'проект два' @('one', 'three') $source.Replace('\', '/').ToUpperInvariant()
        $log = Join-Path $TestDrive 'order-projects.txt'
        Set-QueueRecord $first 'one' 'smoke-passed' -Applied
        Register-QueueMember $first 'one'
        Set-QueueRecord $first 'two' 'approved' -Approved (Get-Date).AddMinutes(-5)
        Set-QueueRecord $second 'three' 'approved' -Approved (Get-Date).AddMinutes(-50)
        . $script:QueueHelper -ProjectRoot $second.main -Action help *> $null
        $jobs = @(
            Start-QueueWorker $first.branches['two'] 'two' 'repository-transfer' 'apply' $log -HoldMilliseconds 1500
            Start-QueueWorker $second.branches['three'] 'three' 'repository-transfer' 'apply' $log -HoldMilliseconds 1500
        )
        try {
            (Wait-Queue { Get-QueueWaiter $first.branches['two'] })['owner'] | Should -Match 'itldev/one'
            (Wait-Queue { Get-QueueWaiter $second.branches['three'] })['owner'] | Should -Match ([regex]::Escape($first.branches['one']))
            $lines = [Collections.Generic.List[string]]::new()
            Add-RepositoryTransferQueueLines -Lines $lines
            $text = $lines -join "`n"
            $text | Should -Match ('Сейчас: itldev/one, другой проект: ' + [regex]::Escape($first.branches['one']))
            $text | Should -Match 'место 1: itldev/three\n'
            $text | Should -Match ('место 2: itldev/two.*' + [regex]::Escape($first.branches['two']))
            Test-Path -LiteralPath $log | Should -BeFalse
            Set-QueueRecord $first 'one' 'master-updated'
            $jobs | ForEach-Object { Receive-QueueWorker $_ }
            @(Get-Content -LiteralPath $log) | Should -Be @('three', 'two')
        } finally { $jobs | Stop-Job; $jobs | Remove-Job -Force }
    }

    It 'admits one of two projects that enter together and lets the other continue after it' {
        $source = Join-Path $TestDrive 'Одновременный вход'
        $first = New-QueueProject 'вход один' @('one') $source
        $second = New-QueueProject 'вход два' @('two') $source
        $log = Join-Path $TestDrive 'enter-together.txt'
        # A refresh has no ticket, so only the shared admission separates the two.
        $jobs = @(
            Start-QueueWorker $first.branches['one'] 'one' 'refresh-dev-branch' 'status' "$log.one" -HoldMilliseconds 6000
            Start-QueueWorker $second.branches['two'] 'two' 'refresh-dev-branch' 'status' "$log.two" -HoldMilliseconds 6000
        )
        try {
            Wait-Queue { (Test-Path -LiteralPath "$log.one") -or (Test-Path -LiteralPath "$log.two") } | Out-Null
            Start-Sleep -Milliseconds 2500
            @("$log.one", "$log.two" | Where-Object { Test-Path -LiteralPath $_ }).Count | Should -Be 1
            $jobs | ForEach-Object { Receive-QueueWorker $_ }
            @("$log.one", "$log.two" | Where-Object { Test-Path -LiteralPath $_ }).Count | Should -Be 2
        } finally { $jobs | Stop-Job; $jobs | Remove-Job -Force }
    }

    It 'waits for a refresh of another project only while it reads the infobase' {
        $source = Join-Path $TestDrive 'Чтение другим проектом'
        $first = New-QueueProject 'читает' @('one') $source
        $second = New-QueueProject 'ждёт' @('two') $source
        Register-QueueMember $first 'one'
        $path = Join-Path $first.branches['one'] '.agent-1c/locks/lifecycle-operation.json'
        foreach ($case in @(@{ released = ''; waits = $true }, @{ released = (Get-Date).ToString('o'); waits = $false })) {
            & {
                . $script:QueueHelper -ProjectRoot $first.main -Action help *> $null
                Write-Agent1cLifecycleOperationRecord -Path $path -Record ([ordered]@{ status = 'running'; action = 'refresh-dev-branch'; pid = $PID; startedAt = (Get-Date).ToString('o'); sourceReleasedAt = $case.released })
            }
            $seen = Get-QueueBlock $second 'two'
            $seen.error | Should -BeNullOrEmpty
            ($null -ne $seen.block) | Should -Be $case.waits
        }
    }

    It 'names an unreadable project, continues after its repair and forgets a deleted one' {
        $source = Join-Path $TestDrive 'Нечитаемый проект'
        $first = New-QueueProject 'повреждён' @('one') $source
        $second = New-QueueProject 'исправен' @('two') $source
        Set-QueueRecord $first 'one' 'applied' -Applied
        Register-QueueMember $first 'one'
        $file = Join-Path $first.branches['one'] '.agent-1c/dev-branches/one.json'
        $saved = [IO.File]::ReadAllText($file)
        [IO.File]::WriteAllText($file, '{ "devBranch": ')
        $seen = Get-QueueBlock $second 'two'
        $seen.error | Should -Match '^REPOSITORY_TRANSFER_PEER_UNAVAILABLE'
        $seen.action | Should -Match ([regex]::Escape($first.branches['one']))
        [IO.File]::WriteAllText($file, $saved)
        (Get-QueueBlock $second 'two').block.message | Should -Match 'itldev/one'
        Remove-Item -LiteralPath $first.branches['one'] -Recurse -Force
        (Get-QueueBlock $second 'two').block | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $env:ITL_PORT_REGISTRY_HOME -Recurse -Filter '*.json' | Where-Object { (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8) -match 'повреждён' }).Count | Should -Be 0
    }
}

Describe 'Repository transfer queue' {
    # The helper keeps the first .dev.env of a process; every test uses its own infobase.
    BeforeEach { foreach ($name in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') } }

    It 'waits for the infobase window without holding locks and continues by itself in approval order' {
        $project = New-QueueProject 'порядок' @('one', 'two', 'three')
        $log = Join-Path $project.main 'order.txt'
        Set-QueueRecord $project 'one' 'smoke-passed' -Applied
        Set-QueueRecord $project 'two' 'approved' -Approved (Get-Date).AddMinutes(-5)
        Set-QueueRecord $project 'three' 'approved' -Approved (Get-Date).AddMinutes(-50)
        . $script:QueueHelper -ProjectRoot $project.main -Action help *> $null
        $jobs = @(
            Start-QueueWorker $project.branches['two'] 'two' 'repository-transfer' 'apply' $log -HoldMilliseconds 1500
            Start-QueueWorker $project.branches['three'] 'three' 'repository-transfer' 'apply' $log -HoldMilliseconds 1500
        )
        try {
            foreach ($branch in @('two', 'three')) {
                $waiter = Wait-Queue { Get-QueueWaiter $project.branches[$branch] }
                $waiter['owner'] | Should -Match 'itldev/one'
            }
            $status = [Collections.Generic.List[string]]::new()
            Add-RepositoryTransferQueueLines -Lines $status
            # The holder comes first, then the waiting branches in approval order.
            @([regex]::Matches(($status -join "`n"), 'itldev/\w+') | ForEach-Object { $_.Value }) | Should -Be @('itldev/one', 'itldev/three', 'itldev/two')
            ($status -join "`n") | Should -Match 'smoke-passed'
            Test-Path -LiteralPath $log | Should -BeFalse
            Set-QueueRecord $project 'one' 'master-updated'
            $jobs | ForEach-Object { Receive-QueueWorker $_ }
            @(Get-Content -LiteralPath $log) | Should -Be @('three', 'two')
            @(Get-RepositoryTransferTickets).Count | Should -Be 0
        } finally { $jobs | Stop-Job; $jobs | Remove-Job -Force }
    }

    It 'holds a refresh back while the infobase contains an uncommitted transfer' {
        $project = New-QueueProject 'обновление' @('one', 'two')
        $log = Join-Path $project.main 'order.txt'
        Set-QueueRecord $project 'one' 'applied' -Applied
        Set-QueueRecord $project 'two' 'prepared'
        . $script:QueueHelper -ProjectRoot $project.main -Action help *> $null
        $job = Start-QueueWorker $project.branches['two'] 'two' 'refresh-dev-branch' 'status' $log
        try {
            (Wait-Queue { Get-QueueWaiter $project.branches['two'] })['owner'] | Should -Match 'itldev/one'
            Test-Path -LiteralPath $log | Should -BeFalse
            Set-QueueRecord $project 'one' 'deferred'
            Receive-QueueWorker $job
            @(Get-Content -LiteralPath $log) | Should -Be @('two')
        } finally { $job | Stop-Job; $job | Remove-Job -Force }
    }

    It 'closes the turn exactly while a transfer has unfinished work in the infobase' {
        $project = New-QueueProject 'этапы' @('one', 'two')
        Set-QueueRecord $project 'two' 'approved'
        foreach ($case in @(
            @{ stage = 'prepared'; applied = $false; holds = $false }, @{ stage = 'approved'; applied = $false; holds = $false }
            @{ stage = 'approved'; applied = $true; holds = $true }, @{ stage = 'applying'; applied = $false; holds = $true }
            @{ stage = 'smoke-failed'; applied = $true; holds = $true }, @{ stage = 'committed'; applied = $false; holds = $true }
            @{ stage = 'releasing'; applied = $true; holds = $true }, @{ stage = 'deferred'; applied = $false; holds = $false }
            @{ stage = 'master-updated'; applied = $false; holds = $false }, @{ stage = 'cancelled'; applied = $true; holds = $false }
        )) {
            Set-QueueRecord $project 'one' $case.stage -Applied:$case.applied
            $seen = Get-QueueBlock $project 'two'
            $seen.error | Should -BeNullOrEmpty
            ($null -ne $seen.block) | Should -Be $case.holds -Because "$($case.stage), applied=$($case.applied)"
        }
        # The holder itself never waits for its own window.
        Set-QueueRecord $project 'one' 'applied' -Applied
        Set-QueueRecord $project 'two' 'applied' -Applied
        (Get-QueueBlock $project 'one').block | Should -BeNullOrEmpty
    }

    It 'names the exact continuation for a holder at <Stage> that stopped' -TestCases @(
        @{ Stage = 'smoke-failed'; Next = 'release -RepositoryTransferStalled' }
        @{ Stage = 'committing'; Next = 'commit' }
        @{ Stage = 'committed'; Next = 'update-master' }
    ) {
        param($Stage, $Next)
        $project = New-QueueProject "остановка $Stage" @('one', 'two')
        Set-QueueRecord $project 'one' $Stage -Updated (Get-Date).AddHours(-2) -Applied
        $seen = Get-QueueBlock $project 'two'
        $seen.error | Should -Match '^REPOSITORY_TRANSFER_TURN_STALLED'
        $seen.action | Should -Match ([regex]::Escape("-RepositoryTransferStep $Next,"))
        $seen.action | Should -Match ([regex]::Escape($project.branches['one']))
    }

    It 'waits for another operation between its native phases and ignores a dead or unrelated one' {
        $project = New-QueueProject 'фазы 1С' @('one', 'two')
        $owner = Get-Process -Id $PID
        $write = { param([hashtable]$Change)
            $record = [ordered]@{ status = 'waiting-execution'; action = 'refresh-dev-branch'; pid = $PID; startedAt = $owner.StartTime.AddSeconds(1).ToString('o') }
            foreach ($key in $Change.Keys) { $record[$key] = $Change[$key] }
            . $script:QueueHelper -ProjectRoot $project.main -Action help *> $null
            Write-Agent1cLifecycleOperationRecord -Path (Get-Agent1cLifecycleOperationStatePath $project.branches['one']) -Record $record
        }
        & $write @{}
        (Get-QueueBlock $project 'two').block.message | Should -Match 'refresh-dev-branch'
        foreach ($change in @(@{ action = 'check-dev-branch' }, @{ status = 'succeeded' }, @{ startedAt = $owner.StartTime.AddDays(-1).ToString('o') })) {
            & $write $change
            (Get-QueueBlock $project 'two').block | Should -BeNullOrEmpty
        }
    }

    It 'ignores a transfer into another infobase and projects without a repository' {
        $project = New-QueueProject 'другая ИБ' @('one', 'two')
        Set-QueueRecord $project 'one' 'applied' -Applied
        $file = Join-Path $project.branches['one'] '.agent-1c/dev-branches/one.json'
        $state = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        $state.repositoryTransfer | Add-Member -NotePropertyName sourceInfoBasePath -NotePropertyValue 'D:\Другая база'
        (Get-QueueBlock $project 'two' -Before { function Get-SourceUsesRepository { $false } }).block | Should -BeNullOrEmpty
        [IO.File]::WriteAllText($file, ($state | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        (Get-QueueBlock $project 'two').block | Should -BeNullOrEmpty
    }

    It 'keeps the transfer status readable without a lifecycle lock' {
        & {
            . $script:QueueHelper -ProjectRoot $TestDrive -Action help *> $null
            $RepositoryTransferStep = 'status'
            Test-Agent1cActionRequiresLifecycleLock -RequestedAction 'repository-transfer' | Should -BeFalse
            $RepositoryTransferStep = 'apply'
            Test-Agent1cActionRequiresLifecycleLock -RequestedAction 'repository-transfer' | Should -BeTrue
        }
    }
}
