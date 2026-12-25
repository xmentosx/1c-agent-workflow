BeforeAll {
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $context = Initialize-WorkflowPesterContext
    $script:ChainHelper = $context.HelperPath
    $script:ChainRegistryBefore = $env:ITL_PORT_REGISTRY_HOME
    $env:ITL_PORT_REGISTRY_HOME = Join-Path $TestDrive 'реестр цепочки'

    function Set-ChainFile {
        param([string]$Root, [string]$Path, [string]$Text)
        $full = Join-Path $Root $Path
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($full)) | Out-Null
        [IO.File]::WriteAllText($full, $Text, [Text.UTF8Encoding]::new($false))
    }

    function Invoke-ChainGit {
        param([string]$Root, [string[]]$Arguments)
        $ErrorActionPreference = 'Continue'
        $output = @(& git -C $Root -c user.name=Test -c user.email=test@example.com @Arguments 2>&1 | ForEach-Object { [string]$_ })
        if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' '): $($output -join "`n")" }
        return ($output -join "`n").Trim()
    }

    function New-ChainProject {
        # A main worktree and two branches created from the same master.
        param([string]$Name, [string[]]$Branches = @('первая', 'вторая'))
        $root = Join-Path $TestDrive "Цепочка $Name"
        $main = Join-Path $root 'main база'
        [IO.Directory]::CreateDirectory($main) | Out-Null
        Invoke-ChainGit $main @('init', '-q', '-b', 'master') | Out-Null
        Invoke-ChainGit $main @('config', 'core.autocrlf', 'false') | Out-Null
        Set-ChainFile $main '.gitignore' ".agent-1c/`n.dev.env`n"
        Set-ChainFile $main 'src/cf/ConfigDumpInfo.xml' "<Dump master='1'/>`n"
        Set-ChainFile $main 'src/cf/CommonModules/Обновление/Ext/Module.bsl' "// 1`n// 2`n// конец`n"
        Set-ChainFile $main 'src/cf/CommonModules/Свой/Ext/Module.bsl' "// свой`n"
        Set-ChainFile $main 'src/cf/CommonModules/Чужой/Ext/Module.bsl' "// чужой`n"
        Invoke-ChainGit $main @('add', '--', '.') | Out-Null
        Invoke-ChainGit $main @('commit', '-q', '-m', 'master') | Out-Null
        $project = @{ root = $root; main = $main; source = (Join-Path $root 'Подключённая ИБ'); branches = @{} }
        foreach ($branch in $Branches) {
            $path = Join-Path $root "ветка $branch"
            Invoke-ChainGit $main @('worktree', 'add', '-q', '-b', "itldev/$branch", $path) | Out-Null
            $project.branches[$branch] = $path
        }
        foreach ($path in @($main) + @($project.branches.Values)) {
            Set-ChainFile $path '.dev.env' "SOURCE_INFOBASE_PATH=$($project.source)`r`nSOURCE_USES_REPOSITORY=true`r`nREPOSITORY_PATH=$($project.root)`r`n"
        }
        return $project
    }

    function Save-ChainCommit {
        param([string]$Root, [hashtable]$Files, [string]$Message = 'change')
        foreach ($path in $Files.Keys) { Set-ChainFile $Root $path $Files[$path] }
        Invoke-ChainGit $Root @('add', '--', '.') | Out-Null
        Invoke-ChainGit $Root @('commit', '-q', '-m', $Message) | Out-Null
        return (Invoke-ChainGit $Root @('rev-parse', 'HEAD'))
    }

    $script:ChainSafeNames = & {
        . $script:ChainHelper -ProjectRoot $TestDrive -Action help *> $null
        $names = @{}
        foreach ($name in @('первая', 'вторая', 'третья')) { $names[$name] = ConvertTo-SafeName $name }
        $names
    }

    function Get-ChainStatePath {
        param([hashtable]$Project, [string]$Branch)
        Join-Path $Project.branches[$Branch] ".agent-1c/dev-branches/$($script:ChainSafeNames[$Branch]).json"
    }

    function Set-ChainState {
        # The durable branch state as the lifecycle writes it.
        param([hashtable]$Project, [string]$Branch, [hashtable]$Record = $null, [object]$RefreshChain = $null)
        $path = $Project.branches[$Branch]
        $state = [ordered]@{ devBranchName = $Branch; safeDevBranchName = $script:ChainSafeNames[$Branch]; devBranch = "itldev/$Branch"; devBranchKind = 'configuration'; worktreePath = $path; initializationStatus = 'ready'; devBranchInfoBasePath = (Join-Path $path 'ИБ'); infoBaseKind = 'file' }
        if ($null -ne $RefreshChain) { $state.refreshChain = $RefreshChain }
        if ($null -ne $Record) { $state.repositoryTransfer = $Record }
        Set-ChainFile $path ".agent-1c/dev-branches/$($script:ChainSafeNames[$Branch]).json" ($state | ConvertTo-Json -Depth 10)
    }

    function New-ChainRecord {
        param([hashtable]$Project, [string]$Branch, [string]$Stage = 'approved', [string]$Base = 'master', [datetime]$Approved = (Get-Date), [datetime]$Updated = (Get-Date), [hashtable]$Set = @{})
        $path = $Project.branches[$Branch]
        $cf = Join-Path $path 'result.cf'
        if (-not (Test-Path -LiteralPath $cf)) { Set-ChainFile $path '.agent-1c/result.cf' "CF $Branch"; $cf = Join-Path $path '.agent-1c/result.cf' }
        $record = @{
            id = "id-$Branch"; stage = $Stage; mode = 'auto'; approvedAt = $Approved.ToString('o'); updatedAt = $Updated.ToString('o')
            head = (Invoke-ChainGit $path @('rev-parse', 'HEAD')); baseCommit = (Invoke-ChainGit $path @('rev-parse', $Base))
            cfPath = $cf; cfSha256 = (Get-FileHash -LiteralPath $cf).Hash; baseVersion = 7; sourceVersion = 7; reviewId = ('a' * 32)
            objects = @('ОбщийМодуль.Обновление'); fullObjects = @(); commitFullObjects = @(); rootRequired = $false; excludedDifferences = @(); asIs = $false; applied = $null
        }
        foreach ($name in $Set.Keys) { $record[$name] = $Set[$name] }
        return $record
    }

    function Enter-Chain {
        # The real helper in the worktree of one branch.
        param([hashtable]$Project, [string]$Branch, [scriptblock]$Body, [switch]$FromQueue)
        $script:ChainBody = $Body; $script:ChainProject = $Project
        foreach ($name in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY', 'REPOSITORY_PATH')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
        & {
            . $script:ChainHelper -ProjectRoot $Project.branches[$Branch] -Action help *> $null
            $DevBranchName = $Branch
            $RefreshFromTransferQueue = $FromQueue
            $script:Failure = ''
            function Set-RunFailureContext { param($Category, $RequiredAction) $script:Failure = $RequiredAction }
            function Set-RunStage {}
            function Get-StateHere { Read-DevBranchState -Name $DevBranchName }
            $project = $script:ChainProject
            $master = Invoke-ChainGit $project.main @('rev-parse', 'master')
            . $script:ChainBody
        }
    }

    function Join-ChainPredecessor {
        # What the refresh does to the second branch: the base commit, its merge and the state.
        param([hashtable]$Project)
        Enter-Chain $Project 'вторая' -FromQueue {
            $peer = Get-RepositoryTransferChainCandidate -State (Get-StateHere)
            $script:JoinedChain = New-RepositoryTransferChain -Peer $peer -MasterCommit $master
        }
        Invoke-ChainGit $Project.branches['вторая'] @('merge', '-q', '--no-ff', '--no-edit', $script:JoinedChain.commit) | Out-Null
        Set-ChainState $Project 'вторая' -RefreshChain $script:JoinedChain
        return $script:JoinedChain
    }

    function New-ChainPair {
        # The first branch is approved; the second one changed its own module and now rests on it.
        param([string]$Name)
        $project = New-ChainProject $Name
        Save-ChainCommit $project.branches['первая'] @{
            'src/cf/CommonModules/Обновление/Ext/Module.bsl' = "// 1`n// 2`n// обработчик первой`n// конец`n"
            'src/cf/ConfigDumpInfo.xml' = "<Dump first='1'/>`n"; 'tests/features/Первая.feature' = "Функционал: первая`n"
        } | Out-Null
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая')
        Save-ChainCommit $project.branches['вторая'] @{ 'src/cf/CommonModules/Свой/Ext/Module.bsl' = "// свой второй`n" } | Out-Null
        Set-ChainState $project 'вторая'
        $project.chain = Join-ChainPredecessor $project
        # The conflict of the shared module is resolved once, in this refresh.
        Save-ChainCommit $project.branches['вторая'] @{ 'src/cf/CommonModules/Обновление/Ext/Module.bsl' = "// 1`n// 2`n// обработчик первой`n// обработчик второй`n// конец`n" } | Out-Null
        return $project
    }
}

AfterAll {
    $env:ITL_PORT_REGISTRY_HOME = $script:ChainRegistryBefore
    foreach ($name in @('SOURCE_INFOBASE_PATH', 'SOURCE_USES_REPOSITORY', 'REPOSITORY_PATH')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
}

Describe 'Base of a chained branch' {
    It 'takes only the configuration of the predecessor and treats it as imported work' {
        $project = New-ChainPair 'основа'
        $commit = [string]$project.chain.commit
        $main = $project.main
        Invoke-ChainGit $main @('rev-parse', "$commit^@") | Should -BeExactly (Invoke-ChainGit $main @('rev-parse', 'master'))
        Invoke-ChainGit $main @('-c', 'core.quotepath=false', 'diff', '--name-only', 'master', $commit) | Should -BeExactly 'src/cf/CommonModules/Обновление/Ext/Module.bsl'
        Enter-Chain $project 'вторая' {
            (New-RepositoryTransferExpectedMaster -MasterCommit $master -Head ([string]$project.chain.head)) | Should -BeExactly ([string]$project.chain.commit)
            (Get-RepositoryTransferChain -State (Get-StateHere)).branch | Should -BeExactly 'itldev/первая'
            $tree = Invoke-ChainGit $project.branches['вторая'] @('rev-parse', 'HEAD^{tree}')
            $input = Get-VerificationAcceptedMasterInput -ChangedPaths @() -CurrentTree $tree
            $input.acceptedCommit | Should -BeExactly ([string]$project.chain.commit)
        }
    }

    It 'merges the delivered predecessor and foreign work without conflicts and ends the chain' {
        $project = New-ChainPair 'доставлена'
        Save-ChainCommit $project.main @{
            'src/cf/CommonModules/Обновление/Ext/Module.bsl' = "// 1`n// 2`n// обработчик первой`n// конец`n"
            'src/cf/CommonModules/Чужой/Ext/Module.bsl' = "// чужой новый`n"
        } | Out-Null
        Enter-Chain $project 'вторая' {
            $target = Get-RepositoryTransferRefreshTarget -State (Get-StateHere) -TargetCommit $master
            $target | Should -Not -BeExactly $master
            Get-RepositoryTransferRefreshSource -TargetCommit $target | Should -BeExactly $master
            $ExpectedMasterCommit = $master
            { Assert-RefreshExpectedMasterCommit -TargetCommit $target -Operation 'refresh-dev-branch' } | Should -Not -Throw
            Invoke-ChainGit $project.branches['вторая'] @('merge', '-q', '--no-ff', '--no-edit', $target) | Out-Null
            Get-RepositoryTransferChain -State (Get-StateHere) | Should -BeNullOrEmpty
            Get-RepositoryTransferRefreshTarget -State (Get-StateHere) -TargetCommit $master | Should -BeExactly $master
        }
        $second = $project.branches['вторая']
        [IO.File]::ReadAllText((Join-Path $second 'src/cf/CommonModules/Обновление/Ext/Module.bsl')) | Should -Match '(?s)первой.*второй'
        [IO.File]::ReadAllText((Join-Path $second 'src/cf/CommonModules/Чужой/Ext/Module.bsl')) | Should -Match 'новый'
    }

    It 'removes the work of a dropped predecessor and keeps the work of the branch' {
        $project = New-ChainProject 'выпала'
        Save-ChainCommit $project.branches['первая'] @{ 'src/cf/CommonModules/Чужой/Ext/Module.bsl' = "// правка первой`n"; 'src/cf/CommonModules/Новый/Ext/Module.bsl' = "// новый`n" } | Out-Null
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая')
        Save-ChainCommit $project.branches['вторая'] @{ 'src/cf/CommonModules/Свой/Ext/Module.bsl' = "// свой второй`n" } | Out-Null
        Set-ChainState $project 'вторая'
        $base = [string](Join-ChainPredecessor $project).commit
        $second = $project.branches['вторая']
        Join-Path $second 'src/cf/CommonModules/Новый/Ext/Module.bsl' | Should -Exist
        # An ordinary or lite refresh before the predecessor is decided keeps the base.
        Enter-Chain $project 'вторая' {
            Get-RepositoryTransferRefreshTarget -State (Get-StateHere) -TargetCommit $master | Should -BeExactly $base
            Get-RepositoryTransferRefreshSource -TargetCommit $base | Should -BeExactly $base
            $ExpectedMasterCommit = $master
            { Assert-RefreshExpectedMasterCommit -TargetCommit $base -Operation 'refresh-dev-branch-lite' } | Should -Not -Throw
        }
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' 'deferred')
        Enter-Chain $project 'вторая' {
            $target = Get-RepositoryTransferRefreshTarget -State (Get-StateHere) -TargetCommit $master
            Invoke-ChainGit $project.branches['вторая'] @('merge', '-q', '--no-ff', '--no-edit', $target) | Out-Null
        }
        Join-Path $second 'src/cf/CommonModules/Новый/Ext/Module.bsl' | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $second 'src/cf/CommonModules/Чужой/Ext/Module.bsl')) | Should -BeExactly "// чужой`n"
        [IO.File]::ReadAllText((Join-Path $second 'src/cf/CommonModules/Свой/Ext/Module.bsl')) | Should -BeExactly "// свой второй`n"
    }

    It 'uses only a complete approved result over the current master: <Case>' -TestCases @(
        @{ Case = 'approved'; Set = @{}; Expected = 'itldev/первая' }
        @{ Case = 'loaded'; Set = @{ stage = 'applied' }; Expected = 'itldev/первая' }
        @{ Case = 'not approved'; Set = @{ stage = 'prepared' }; Expected = '' }
        @{ Case = 'returned'; Set = @{ stage = 'deferred' }; Expected = '' }
        @{ Case = 'without checks'; Set = @{ asIs = $true }; Expected = '' }
        @{ Case = 'CF differs outside the scope'; Set = @{ excludedDifferences = @('ОбщийМодуль.Чужой') }; Expected = '' }
    ) {
        param($Case, $Set, $Expected)
        $project = New-ChainProject "выбор $Case"
        Save-ChainCommit $project.branches['первая'] @{ 'src/cf/CommonModules/Чужой/Ext/Module.bsl' = "// первая`n" } | Out-Null
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' -Set $Set)
        Set-ChainState $project 'вторая'
        Enter-Chain $project 'вторая' -FromQueue {
            $peer = Get-RepositoryTransferChainCandidate -State (Get-StateHere)
            $(if ($null -ne $peer) { $peer.branch } else { '' }) | Should -BeExactly $Expected
        }
    }

    It 'continues after the last branch of a chain and does not rest on an outdated one' {
        $project = New-ChainProject 'три ветки' @('первая', 'вторая', 'третья')
        Save-ChainCommit $project.branches['первая'] @{ 'src/cf/CommonModules/Чужой/Ext/Module.bsl' = "// первая`n" } | Out-Null
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' -Approved (Get-Date).AddMinutes(-30))
        Save-ChainCommit $project.branches['вторая'] @{ 'src/cf/CommonModules/Свой/Ext/Module.bsl' = "// вторая`n" } | Out-Null
        Set-ChainState $project 'вторая'
        $chain = Join-ChainPredecessor $project
        Set-ChainState $project 'вторая' (New-ChainRecord $project 'вторая' -Base $chain.commit -Set @{ predecessor = $chain; baseVersion = 7 }) $chain
        Set-ChainState $project 'третья'
        Enter-Chain $project 'третья' -FromQueue {
            $peer = Get-RepositoryTransferChainCandidate -State (Get-StateHere)
            $peer.branch | Should -BeExactly 'itldev/вторая'
            $next = New-RepositoryTransferChain -Peer $peer -MasterCommit $master
            $next.baseVersion | Should -Be 7
            Invoke-ChainGit $project.main @('-c', 'core.quotepath=false', 'diff', '--name-only', 'master', $next.commit) | Should -Match '(?s)Свой.*Чужой'
        }
        # master moved without the first branch: neither result contains it.
        Save-ChainCommit $project.main @{ 'src/cf/CommonModules/Обновление/Ext/Module.bsl' = "// другая`n" } | Out-Null
        Enter-Chain $project 'третья' -FromQueue { Get-RepositoryTransferChainCandidate -State (Get-StateHere) | Should -BeNullOrEmpty }
    }
}

Describe 'Steps of a chained branch' {
    It 'refreshes onto the queue without synchronizing master and records the base before the merge' {
        $project = New-ChainProject 'обновление'
        Save-ChainCommit $project.branches['первая'] @{ 'src/cf/CommonModules/Чужой/Ext/Module.bsl' = "// первая`n" } | Out-Null
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая')
        Set-ChainState $project 'вторая'
        Enter-Chain $project 'вторая' -FromQueue {
            $script:RefreshCalls = [Collections.Generic.List[string]]::new()
            function Assert-DevBranchExtensionInitialized {}
            function Sync-DevBranchContextToDotEnv {}
            function Save-DevBranchCheckpoint {}
            function Assert-CleanGit {}
            function Invoke-WorkflowLocalPatchStep {}
            function Sync-Master { $script:RefreshCalls.Add('sync-master') }
            function Invoke-NewDevBranchLifecycleMerge { param($State, $Operation, $TargetCommit, $ConflictStage) $script:RefreshCalls.Add($TargetCommit); throw 'MERGE_BOUNDARY' }
            { Invoke-RefreshDevBranchCore -SynchronizeMaster -OperationName 'refresh-dev-branch' } | Should -Throw '*MERGE_BOUNDARY*'
            $chain = (Get-StateHere).refreshChain
            $chain.branch | Should -BeExactly 'itldev/первая'
            $chain.masterCommit | Should -BeExactly $master
            @($script:RefreshCalls) | Should -Be @([string]$chain.commit)
            # The interrupted merge has not changed the branch, so it has no unpublished base yet.
            Get-RepositoryTransferChain -State (Get-StateHere) | Should -BeNullOrEmpty

            $script:RepositoryTransferChainCandidate = $null; $RefreshFromTransferQueue = $false; $script:RefreshCalls.Clear()
            { Invoke-RefreshDevBranchCore -SynchronizeMaster -OperationName 'refresh-dev-branch' } | Should -Throw '*MERGE_BOUNDARY*'
            @($script:RefreshCalls) | Should -Be @('sync-master', $master)
        }
    }

    It 'reports the Git outcome of master only for a refresh that synchronized it' {
        $root = Join-Path $TestDrive 'Отчёт цепочки с пробелами'
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        $reports = & {
            . $script:ChainHelper -ProjectRoot $root -Action help *> $null
            function Get-Vibecoding1cMcpStatusSummary { [pscustomobject]@{ active=@(); skipped=@(); staleServers=@(); missingConfigId=@() } }
            function Get-ItlActiveClient { 'codex' }
            function Get-KiloBrowserAutomationDisplay { $null }
            $load = [pscustomobject]@{ loaded=$true; enterpriseInvoked=$true; loadModeUsed='partial'; currentCommit='branch-sha' }
            foreach ($mode in @('queue', 'full')) {
                $state = [pscustomobject]@{ devBranch='itldev/вторая'; worktreePath=$root; mainWorktreePath=$root
                    devBranchInfoBasePath=(Join-Path $root 'База'); devBranchKind='configuration'; lastRefreshAt='2026-12-25T12:00:00'
                    lastRefreshMode=$mode; lastRefreshGitStatus='remote-unavailable'; lastRefreshMasterCommit='full-sha'
                    refreshChain=[pscustomobject]@{ branch='itldev/первая'; masterCommit='queue-sha' }
                    roctupMcpStatus='stopped'; vanessaMcpStatus='stopped' }
                Write-DevBranchRunUserReport -State $state -AdvisoryRoot $root -Operation refreshed -LoadResult $load 6>$null
                $script:RunUserReport
            }
        }
        $reports.Count | Should -Be 2
        # The status saved by an earlier synchronization says nothing about this refresh.
        $reports[0].Contains('Ревизия Git') | Should -BeFalse
        $reports[0].Contains('itldev/первая') | Should -BeTrue
        $reports[0].Contains('queue-sha') | Should -BeTrue
        $reports[1].Contains('Режим: полный, но master не обновлён') | Should -BeTrue
        $reports[1].Contains('Ревизия Git: НЕ получена') | Should -BeTrue
        $reports[1].Contains('full-sha') | Should -BeTrue
    }

    It 'reviews against the CF of the predecessor without the repository and stops when that CF changed' {
        $project = New-ChainPair 'просмотр'
        Set-ChainFile $project.branches['вторая'] '.agent-1c/result.cf' 'CF второй'
        Enter-Chain $project 'вторая' {
            $RepositoryTransferStep = 'prepare'; $RepositoryTransferMode = 'auto'; $RepositoryTransferAsIs = $false
            $script:ReviewCalls = [Collections.Generic.List[string]]::new()
            function Get-RepositoryTransferLatestVersion { throw 'the repository was read' }
            function Invoke-RepositoryTransferDesigner { throw 'the connected infobase was used' }
            function Get-RepositoryReviewModules { @() }
            function Write-AndSetRunUserReport { param($Lines) $script:ReviewReport = $Lines -join "`n" }
            function Get-RepositoryTransferCheckedResult {
                $cf = Join-Path $script:ProjectRoot '.agent-1c/result.cf'
                [pscustomobject]@{ cfPath = $cf; sha256 = (Get-FileHash -LiteralPath $cf).Hash; manifestPath = 'manifest'; head = (Get-CurrentCommit); decision = 'fresh-passed'; verification = [pscustomobject]@{ effectiveStatus = 'passed'; acceptanceRemaining = @() } }
            }
            function Get-RepositoryTransferScope {
                [ordered]@{ baseCommit = [string]$project.chain.commit; exportPath = (Join-Path $script:ProjectRoot 'src/cf'); objects = @('ОбщийМодуль.Обновление'); fullObjects = @(); rootRequired = $false; paths = @(); modulePaths = @{}
                    candidates = @([pscustomobject]@{ name = 'ОбщийМодуль.Обновление'; full = $false; relativePaths = @('CommonModules/Обновление/Ext/Module.bsl') }) }
            }
            function Invoke-RepositoryTransferCompare { param([int]$FirstVersion = 0, [string]$SecondFile = '', [int]$SecondVersion = 0, [string]$ReportPath, [string]$FirstFile, [object]$BranchState)
                $script:ReviewCalls.Add("$([IO.File]::ReadAllText($FirstFile))|$($null -ne $BranchState)")
                $report = ConvertFrom-RepositoryTransferCompareReport -Text "`t- ***Конфигурация.Тест`n`t`t- ***ОбщийМодуль.Обновление`n`t`t`t- Изменено"
                $report | Add-Member -NotePropertyName path -NotePropertyValue $ReportPath
                $report | Add-Member -NotePropertyName sha256 -NotePropertyValue 'report'
                $report
            }
            Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer' | Should -BeFalse
            Invoke-RepositoryTransfer
            $record = (Get-StateHere).repositoryTransfer
            $record.stage | Should -BeExactly 'prepared'
            $record.baseVersion | Should -Be 7
            $record.baseCommit | Should -BeExactly ([string]$project.chain.commit)
            $record.predecessor.branch | Should -BeExactly 'itldev/первая'
            @($script:ReviewCalls) | Should -Be @('CF первая|True')
            $script:ReviewReport | Should -Match ([regex]::Escape('itldev/первая'))

            Set-ChainFile $project.branches['первая'] '.agent-1c/result.cf' 'CF пересобран'
            { Invoke-RepositoryTransfer } | Should -Throw 'REPOSITORY_TRANSFER_PREDECESSOR_CHANGED*'
            $script:Failure | Should -Match 'RefreshFromTransferQueue'
        }
    }
}

Describe 'Turn of a chained branch' {
    It 'prepares beside the running transfer and applies strictly after it' {
        $project = New-ChainPair 'порядок'
        # The kept approval of the second branch is older than the one it depends on.
        $second = New-ChainRecord $project 'вторая' -Base ([string]$project.chain.commit) -Approved (Get-Date).AddHours(-5) -Set @{ predecessor = $project.chain }
        Set-ChainState $project 'вторая' $second $project.chain
        Enter-Chain $project 'вторая' {
            $RepositoryTransferStep = 'prepare'
            Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer' | Should -BeFalse
            @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction 'repository-transfer') | Should -Be @([IO.Path]::GetFullPath($project.branches['вторая']))
            $RepositoryTransferStep = 'apply'
            Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer' | Should -BeTrue
            @(Get-Agent1cLifecycleOperationLockScopes -RequestedAction 'repository-transfer').Count | Should -Be 2

            $record = ConvertTo-RepositoryTransferHashtable -Value (Get-RepositoryTransferRecord -State (Get-StateHere))
            Set-RepositoryTransferChainOrder -Record $record
            [datetimeoffset]::Parse([string]$record['approvedAt']) | Should -BeGreaterThan ([datetimeoffset]::Parse([string]$project.chain.approvedAt))
            $ticket = Open-RepositoryTransferTicket -RequestedAction 'repository-transfer'
            try { (Get-RepositoryTransferTurnBlock -RequestedAction 'repository-transfer' -Ticket $ticket).worktreePath | Should -BeExactly ([IO.Path]::GetFullPath($project.branches['первая'])) }
            finally { $ticket.stream.Dispose() }
        }
        # An interrupted apply that has confirmed the predecessor resumes without waiting again.
        $confirmed = $project.chain | ConvertTo-Json -Depth 5 | ConvertFrom-Json
        $confirmed | Add-Member -NotePropertyName confirmedAt -NotePropertyValue (Get-Date).ToString('o')
        $confirmed | Add-Member -NotePropertyName version -NotePropertyValue 8
        Enter-Chain $project 'вторая' {
            Get-RepositoryTransferChainBlock -Record ([pscustomobject]@{ predecessor = $confirmed }) -Peers @(Get-RepositoryTransferPeers -OwnOnly) | Should -BeNullOrEmpty
        }
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' 'completed' -Set @{ committedVersion = 8 })
        Enter-Chain $project 'вторая' {
            $RepositoryTransferStep = 'prepare'
            Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer' | Should -BeTrue
            $RepositoryTransferStep = 'apply'
            $ticket = Open-RepositoryTransferTicket -RequestedAction 'repository-transfer'
            try { Get-RepositoryTransferTurnBlock -RequestedAction 'repository-transfer' -Ticket $ticket | Should -BeNullOrEmpty }
            finally { $ticket.stream.Dispose() }
        }
    }

    It 'refreshes onto the queue without the turn and names a forgotten predecessor' {
        $project = New-ChainPair 'забытая'
        Enter-Chain $project 'вторая' -FromQueue { Test-RepositoryTransferTurnRequired -RequestedAction 'refresh-dev-branch' | Should -BeFalse }
        Enter-Chain $project 'вторая' { Test-RepositoryTransferTurnRequired -RequestedAction 'refresh-dev-branch' | Should -BeTrue }
        $old = (Get-Date).AddHours(-3)
        Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' -Updated $old)
        Set-ChainState $project 'вторая' (New-ChainRecord $project 'вторая' -Set @{ predecessor = $project.chain }) $project.chain
        Enter-Chain $project 'вторая' {
            $RepositoryTransferStep = 'apply'
            $ticket = Open-RepositoryTransferTicket -RequestedAction 'repository-transfer'
            try { { Get-RepositoryTransferTurnBlock -RequestedAction 'repository-transfer' -Ticket $ticket } | Should -Throw 'REPOSITORY_TRANSFER_TURN_STALLED*' }
            finally { $ticket.stream.Dispose() }
            $script:Failure | Should -Match ([regex]::Escape($project.branches['первая']))
        }
    }
}

Describe 'Confirmation of the predecessor in the repository' {
    BeforeAll {
        function Invoke-ChainConfirmation {
            param([string]$Name, [hashtable]$First, [object[]]$History, [string[]]$Difference = @())
            $project = New-ChainPair $Name
            if ($null -ne $First) { Set-ChainState $project 'первая' (New-ChainRecord $project 'первая' -Set $First) }
            else { Remove-Item -LiteralPath (Get-ChainStatePath $project 'первая') }
            Set-ChainState $project 'вторая' (New-ChainRecord $project 'вторая' -Base ([string]$project.chain.commit) -Set @{ predecessor = $project.chain; objects = @('ОбщийМодуль.Обновление', 'ОбщийМодуль.Свой') }) $project.chain
            $script:ChainCase = @{ history = $History; difference = $Difference; compares = 0; record = $null; error = ''; failure = '' }
            Enter-Chain $project 'вторая' {
                function Get-RepositoryTransferVersions { $script:ChainCase.history }
                function Assert-RepositoryTransferReviewBaseline { 'baseline.cf' }
                function Invoke-RepositoryTransferCompare {
                    $script:ChainCase.compares++
                    [pscustomobject]@{ path = 'report.txt'; changes = @($script:ChainCase.difference | ForEach-Object { [pscustomobject]@{ name = $_; start = 0; lines = @("`t`t- ***$_") } }) }
                }
                $state = Get-StateHere
                $record = ConvertTo-RepositoryTransferHashtable -Value (Get-RepositoryTransferRecord -State $state)
                try { Confirm-RepositoryTransferPredecessor -State $state -Record $record -WorkRoot $project.root } catch { $script:ChainCase.error = $_.Exception.Message }
                $script:ChainCase.failure = $script:Failure
                $script:ChainCase.record = Get-RepositoryTransferRecord -State (Get-StateHere)
            }
            return $script:ChainCase
        }
        function New-ChainVersion { param([int]$Version, [string[]]$Changed) [pscustomobject]@{ version = $Version; added = @(); deleted = @(); changed = $Changed } }
    }

    It 'accepts the version of the predecessor and unrelated versions around it from one history report' {
        $case = Invoke-ChainConfirmation 'подтверждена' @{ stage = 'completed'; committedVersion = 9 } @(
            (New-ChainVersion 7 @('ОбщийМодуль.Обновление')), (New-ChainVersion 8 @('ОбщийМодуль.Чужой')), (New-ChainVersion 9 @('ОбщийМодуль.Обновление')), (New-ChainVersion 10 @('Справочник.Чужой')))
        $case.error | Should -BeNullOrEmpty
        $case.compares | Should -Be 0
        $case.record.baseVersion | Should -Be 9
        $case.record.sourceVersion | Should -Be 9
        $case.record.predecessor.versions | Should -Be @(9)
        $case.record.predecessor.confirmedAt | Should -Not -BeNullOrEmpty
    }

    It 'compares with the repository when the predecessor has moved on or its branch is closed' {
        $case = Invoke-ChainConfirmation 'закрыта' $null @((New-ChainVersion 8 @('ОбщийМодуль.Обновление'))) @('ОбщийМодуль.Чужой')
        $case.error | Should -BeNullOrEmpty
        $case.compares | Should -Be 1
        $case.record.baseVersion | Should -Be 8
    }

    It 'returns the branch to a refresh: <Case>' -TestCases @(
        @{ Case = 'dropped'; First = @{ stage = 'deferred' }; History = @(8); Difference = @(); Compares = 0 }
        @{ Case = 'foreign change of the shared object'; First = @{ stage = 'completed'; committedVersion = 9 }; History = @(8, 9); Difference = @('ОбщийМодуль.Обновление'); Compares = 1 }
        @{ Case = 'the predecessor was not committed as it was'; First = @{ stage = 'approved'; head = 'другой' }; History = @(8); Difference = @('ОбщийМодуль.Обновление'); Compares = 1 }
    ) {
        param($Case, $First, $History, $Difference, $Compares)
        $case = Invoke-ChainConfirmation "возврат $Case" $First @($History | ForEach-Object { New-ChainVersion $_ @('ОбщийМодуль.Обновление') }) $Difference
        $case.error | Should -Match '^REPOSITORY_TRANSFER_PREDECESSOR_CHANGED'
        $case.failure | Should -Match 'RefreshFromTransferQueue'
        $case.compares | Should -Be $Compares
        $case.record.stage | Should -BeExactly 'deferred'
        $case.record.baseVersion | Should -Be 7
    }
}

Describe 'Shared object list of the configuration root' {
    BeforeAll {
        function New-ChainRoot { param([string[]]$Objects, [string]$Version = '1.0', [string]$Comment = 'c') "$([char]0xFEFF)<Configuration>`r`n`t<Version>$Version</Version>`r`n`t<A/>`r`n`t<B/>`r`n`t<Comment>$Comment</Comment>`r`n`t<ChildObjects>`r`n" + (@($Objects | ForEach-Object { "`t`t$_`r`n" }) -join '') + "`t</ChildObjects>`r`n</Configuration>`r`n" }
        function Invoke-ChainRootMerge {
            param([string]$Name, [string]$Base, [string]$Branch, [string]$Target, [string]$Edited = '')
            $project = New-ChainProject $Name @('первая')
            $root = $project.branches['первая']
            Save-ChainCommit $project.main @{ '.gitattributes' = "src/cf/** -text`n"; 'src/cf/Configuration.xml' = $Base } | Out-Null
            Invoke-ChainGit $root @('merge', '-q', '--ff-only', 'master') | Out-Null
            Save-ChainCommit $root @{ 'src/cf/Configuration.xml' = $Branch } | Out-Null
            Save-ChainCommit $project.main @{ 'src/cf/Configuration.xml' = $Target } | Out-Null
            { Invoke-ChainGit $root @('merge', '-q', '--no-commit', 'master') } | Should -Throw
            if ($Edited) { Set-ChainFile $root 'src/cf/Configuration.xml' $Edited }
            Set-ChainState $project 'первая'
            Enter-Chain $project 'первая' { Resolve-ConfigurationRootMergeConflicts }
            return [pscustomobject]@{ text = [IO.File]::ReadAllText((Join-Path $root 'src/cf/Configuration.xml')); unmerged = (Invoke-ChainGit $root @('diff', '--name-only', '--diff-filter=U')) }
        }
    }

    It 'unites parallel additions and removals, the repository first' {
        $merged = Invoke-ChainRootMerge 'корень' (New-ChainRoot '<Module>A</Module>', '<Module>B</Module>', '<Catalog>K</Catalog>') `
            (New-ChainRoot '<Module>B</Module>', '<Module>Branch1</Module>', '<Module>Branch2</Module>', '<Catalog>K</Catalog>', '<Catalog>L</Catalog>') `
            (New-ChainRoot '<Module>A</Module>', '<Module>B</Module>', '<Module>Target</Module>', '<Catalog>K</Catalog>', '<Catalog>M</Catalog>' '1.0' 'new')
        $merged.unmerged | Should -BeNullOrEmpty
        $expected = New-ChainRoot '<Module>B</Module>', '<Module>Target</Module>', '<Module>Branch1</Module>', '<Module>Branch2</Module>', '<Catalog>K</Catalog>', '<Catalog>M</Catalog>', '<Catalog>L</Catalog>' '1.0' 'new'
        $merged.text | Should -BeExactly $expected.TrimStart([char]0xFEFF)
    }

    It 'leaves only the version to the agent and never touches its edits' {
        $base = New-ChainRoot '<Module>A</Module>'
        $branch = New-ChainRoot '<Module>A</Module>', '<Module>Branch</Module>' '1.1'
        $target = New-ChainRoot '<Module>A</Module>', '<Module>Target</Module>' '1.2'
        $merged = Invoke-ChainRootMerge 'версия' $base $branch $target
        $merged.unmerged | Should -BeExactly 'src/cf/Configuration.xml'
        [regex]::Matches($merged.text, '(?m)^<{7}').Count | Should -Be 1
        $merged.text | Should -Match '(?s)<Module>Target</Module>\s*<Module>Branch</Module>'
        (Invoke-ChainRootMerge 'правка агента' $base $branch $target 'решение агента').text | Should -BeExactly 'решение агента'
    }

    It 'does not guess when a side changed the order' {
        Enter-Chain (New-ChainProject 'порядок объектов' @('первая')) 'первая' {
            Merge-ConfigurationRootObjectList -Base @('a', 'b') -Branch @('b', 'a', 'c') -Target @('a', 'b', 'd') | Should -BeNullOrEmpty
        }
    }
}
