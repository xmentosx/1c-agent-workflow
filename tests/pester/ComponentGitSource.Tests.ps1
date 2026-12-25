Describe 'ITL Git component source' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath
        $PreviousEnvironment = @{}
        foreach ($name in @('SOURCE_USES_REPOSITORY', 'REPOSITORY_PATH', 'INFOBASE_KIND', 'SOURCE_INFOBASE_PATH', 'DEV_BRANCH_INFOBASE_ROOT')) {
            $PreviousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, $null, 'Process')
        }

        function Invoke-FixtureGit {
            param([string]$Path, [string[]]$Arguments)
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { $output = & git -c core.quotepath=false -C $Path @Arguments 2>&1 } finally { $ErrorActionPreference = $previous }
            if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $output" }
            return (@($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
        }

        function Set-FixtureIdentity {
            param([string]$Path)
            Invoke-FixtureGit $Path @('config', 'user.email', 'test@example.com') | Out-Null
            Invoke-FixtureGit $Path @('config', 'user.name', 'Fixture') | Out-Null
            # The worst Windows default: only .gitattributes may protect the source.
            Invoke-FixtureGit $Path @('config', 'core.autocrlf', 'true') | Out-Null
        }

        function Save-FixtureText {
            param([string]$Path, [string]$Text)
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
            [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
        }

        function Save-FixtureCommit {
            param([string]$Path, [string]$Message = 'fixture')
            Invoke-FixtureGit $Path @('add', '--all') | Out-Null
            Invoke-FixtureGit $Path @('commit', '--quiet', '-m', $Message) | Out-Null
            return (Invoke-FixtureGit $Path @('rev-parse', 'HEAD'))
        }

        function Save-FixtureConfig {
            param([string]$Path, [object[]]$Components, [hashtable]$Settings = @{})
            $config = [ordered]@{ schemaVersion = 1; infoBaseKind = 'file'; sourceUsesRepository = $false }
            foreach ($key in $Settings.Keys) { $config[$key] = $Settings[$key] }
            if ($Components) { $config['components'] = @($Components) }
            Save-FixtureText (Join-Path $Path '.agent-1c/project.json') (($config | ConvertTo-Json -Depth 20) + "`n")
        }

        $GitPrimary = @([ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' })
        $AttributeLines = @(& { . $HelperPath -ProjectRoot $TestDrive -Action help *> $null; Get-OneCSourceGitAttributesManagedLines })

        # A bare "GitLab" repository, an author's clone and a user's clone.
        function New-GitSourceFixture {
            param([AllowNull()][object[]]$Components = $GitPrimary, [hashtable]$Settings = @{})
            $base = Join-Path ([IO.Path]::GetTempPath()) ('itl git источник ' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            $fixture = [pscustomobject]@{ base = $base; remote = (Join-Path $base 'GitLab сервер.git'); author = (Join-Path $base 'автор проекта'); project = (Join-Path $base 'мой проект'); first = ''; bytes = $null }
            New-Item -ItemType Directory -Force -Path $fixture.author | Out-Null
            Invoke-FixtureGit $base @('init', '--quiet', '--bare', '-b', 'master', $fixture.remote) | Out-Null
            Invoke-FixtureGit $fixture.author @('init', '--quiet', '-b', 'master') | Out-Null
            Set-FixtureIdentity $fixture.author
            Save-FixtureText (Join-Path $fixture.author '.gitattributes') (($AttributeLines -join "`n") + "`n")
            Save-FixtureText (Join-Path $fixture.author '.gitignore') ".agent-1c/*`n!.agent-1c/project.json`n.dev.env`n/внешние/`n"
            Save-FixtureText (Join-Path $fixture.author 'src/cf/Configuration.xml') '<Configuration/>'
            Save-FixtureText (Join-Path $fixture.author 'src/cf/ConfigDumpInfo.xml') "<ConfigDumpInfo/>`r`n"
            $fixture.bytes = [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes("<Имя>`r`nСтрока`nсмешанная`r`n</Имя>`r`n")
            [IO.File]::WriteAllBytes((Join-Path $fixture.author 'src/cf/Объект.xml'), $fixture.bytes)
            Save-FixtureConfig -Path $fixture.author -Components $Components -Settings $Settings
            $fixture.first = Save-FixtureCommit $fixture.author 'first'
            Invoke-FixtureGit $fixture.author @('remote', 'add', 'origin', $fixture.remote) | Out-Null
            Invoke-FixtureGit $fixture.author @('push', '--quiet', 'origin', 'master') | Out-Null
            Invoke-FixtureGit $base @('clone', '--quiet', '-c', 'core.autocrlf=true', $fixture.remote, $fixture.project) | Out-Null
            Set-FixtureIdentity $fixture.project
            return $fixture
        }

        function Add-RemoteCommit {
            param([object]$Fixture, [string]$Name = 'src/cf/Новый модуль.bsl')
            Save-FixtureText (Join-Path $Fixture.author $Name) "Процедура Новая()`r`nКонецПроцедуры`r`n"
            $commit = Save-FixtureCommit $Fixture.author "remote $Name"
            Invoke-FixtureGit $Fixture.author @('push', '--quiet', 'origin', 'master') | Out-Null
            return $commit
        }

        # An external component repository with two versions.
        function New-ExternalRemote {
            param([string]$Base, [string]$Name)
            $work = Join-Path $Base "рабочая $Name"
            $bare = Join-Path $Base "$Name сервер.git"
            New-Item -ItemType Directory -Force -Path $work | Out-Null
            Invoke-FixtureGit $Base @('init', '--quiet', '--bare', '-b', 'master', $bare) | Out-Null
            Invoke-FixtureGit $work @('init', '--quiet', '-b', 'master') | Out-Null
            Set-FixtureIdentity $work
            Save-FixtureText (Join-Path $work 'исходник.txt') 'one'
            $first = Save-FixtureCommit $work 'one'
            Save-FixtureText (Join-Path $work 'исходник.txt') 'two'
            $second = Save-FixtureCommit $work 'two'
            Invoke-FixtureGit $work @('remote', 'add', 'origin', $bare) | Out-Null
            Invoke-FixtureGit $work @('push', '--quiet', 'origin', 'master') | Out-Null
            return [pscustomobject]@{ bare = $bare; work = $work; first = $first; second = $second }
        }

        function New-ExternalComponent {
            param([string]$Id, [object]$Remote, [string]$Commit)
            return [ordered]@{ componentId = $Id; sourceProvider = 'git'; path = "внешние/$Id"; repository = $Remote.bare; repositoryPath = "внешние/$Id"; commit = $Commit }
        }

        # Every way to start 1C or to write a dump is recorded, none is executed.
        $NativeStubs = {
            $script:NativeCalls = [Collections.Generic.List[string]]::new()
            function Invoke-Designer { $script:NativeCalls.Add('designer') }
            function Start-OneCProcess { $script:NativeCalls.Add('1c-process'); throw 'UNEXPECTED_1C_START' }
            function Dump-ConfigToFiles { $script:NativeCalls.Add('dump'); throw 'UNEXPECTED_DUMP' }
            function Dump-ConfigToFilesFromInfoBase { $script:NativeCalls.Add('dump-seed'); throw 'UNEXPECTED_DUMP' }
            function Ensure-BranchSeed { $script:NativeCalls.Add('compatible-seed'); throw 'UNEXPECTED_SEED' }
            function Commit-AuthoritativeExportPathIfChanged { $script:NativeCalls.Add('commit-dump'); throw 'UNEXPECTED_COMMIT' }
            function Sync-KiloItlCommandSurface {}
        }

        function Invoke-GitMasterSync {
            param([string]$Root)
            & {
                . $HelperPath -ProjectRoot $Root -Action help *> $null
                Set-StrictMode -Version Latest
                . $NativeStubs
                $script:CapturedReport = ''
                function Write-AndSetRunUserReport { param($Lines) $script:CapturedReport = @($Lines) -join "`n" }
                $message = ''
                $warnings = @()
                try { $warnings = @(Sync-Master 3>&1 6>$null | Where-Object { $_ -is [Management.Automation.WarningRecord] }) } catch { $message = $_.Exception.Message }
                [pscustomobject]@{ error = $message; output = (@($warnings) -join "`n"); report = $script:CapturedReport; calls = @($script:NativeCalls); head = (Get-CurrentCommit) }
            }
        }

        function Invoke-Restore {
            param([string]$Root, [string]$RestoreId = '')
            & {
                . $HelperPath -ProjectRoot $Root -Action help *> $null
                Set-StrictMode -Version Latest
                . $NativeStubs
                $report = Restore-ItlExternalComponents -ComponentId $RestoreId 3>$null
                if ($script:NativeCalls.Count) { throw 'component-restore started 1C' }
                $report
            }
        }
    }

    AfterAll {
        foreach ($name in $PreviousEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $PreviousEnvironment[$name], 'Process') }
    }

    BeforeEach { $Fixture = $null }

    AfterEach {
        if ($Fixture -and (Test-Path -LiteralPath $Fixture.base)) { Remove-Item -LiteralPath $Fixture.base -Recurse -Force -ErrorAction SilentlyContinue }
        $Fixture = $null
    }

    Context 'sync-master with a Git configuration' {
        It 'fast-forwards to the exact remote commit without 1C and keeps source bytes' {
            $Fixture = New-GitSourceFixture
            $expected = Add-RemoteCommit $Fixture
            $sync = Invoke-GitMasterSync $Fixture.project

            $sync.error | Should -BeNullOrEmpty
            $sync.calls.Count | Should -Be 0
            $sync.head | Should -BeExactly $expected
            $sync.report | Should -Match ([regex]::Escape("Коммит удалённой ветки: $expected"))
            $sync.report | Should -Match ([regex]::Escape("Коммит master: $expected"))
            $sync.report | Should -Match 'Файлы исходников: готовы'
            $sync.report | Should -Match 'Рабочая база: не изменялась'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $Fixture.project 'src/cf/Объект.xml'))) | Should -BeExactly ([Convert]::ToBase64String($Fixture.bytes))
            Invoke-FixtureGit $Fixture.project @('status', '--porcelain') | Should -BeNullOrEmpty

            $again = Invoke-GitMasterSync $Fixture.project
            $again.head | Should -BeExactly $expected
            $again.report | Should -Match 'уже на этом коммите'
        }

        It 'follows the declared remote and branch' {
            $components = @([ordered]@{ componentId = 'main'; sourceProvider = 'git'; path = 'src/cf'; remote = 'gitlab'; ref = 'стабильная' })
            $Fixture = New-GitSourceFixture -Components $components
            Invoke-FixtureGit $Fixture.project @('remote', 'rename', 'origin', 'gitlab') | Out-Null
            Save-FixtureText (Join-Path $Fixture.author 'стабильная.txt') 'x'
            $expected = Save-FixtureCommit $Fixture.author 'stable'
            Invoke-FixtureGit $Fixture.author @('push', '--quiet', 'origin', 'master:refs/heads/стабильная') | Out-Null
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeNullOrEmpty
            $sync.head | Should -BeExactly $expected
        }

        It 'refuses the ref <Ref>, which is not a branch' -ForEach @(@{ Ref = ('a' * 40) }, @{ Ref = 'refs/tags/v1' }, @{ Ref = '--upload-pack=x' }) {
            $Fixture = New-GitSourceFixture -Components @([ordered]@{ componentId = 'main'; sourceProvider = 'git'; path = 'src/cf'; ref = $Ref })
            (Invoke-GitMasterSync $Fixture.project).error | Should -BeLike 'ITL_COMPONENT_GIT_REF_INVALID*'
        }

        It 'stops on diverged history with nothing lost, and its printed commands work' {
            $Fixture = New-GitSourceFixture
            $remoteCommit = Add-RemoteCommit $Fixture
            Save-FixtureText (Join-Path $Fixture.project 'локально.txt') 'mine'
            $local = Save-FixtureCommit $Fixture.project 'local'
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeLike 'ITL_COMPONENT_GIT_MASTER_DIVERGED*'
            $sync.head | Should -BeExactly $local
            $sync.calls.Count | Should -Be 0

            $sync.error -match 'git (branch \S+ [0-9a-f]{40})\.' | Should -BeTrue
            Invoke-FixtureGit $Fixture.project @($Matches[1] -split ' ') | Out-Null
            $sync.error -match 'git (reset --keep [0-9a-f]{40}),' | Should -BeTrue
            Invoke-FixtureGit $Fixture.project @($Matches[1] -split ' ') | Out-Null
            $repeat = Invoke-GitMasterSync $Fixture.project
            $repeat.error | Should -BeNullOrEmpty
            $repeat.head | Should -BeExactly $remoteCommit
            Invoke-FixtureGit $Fixture.project @('rev-parse', "local-master-$($local.Substring(0, 12))") | Should -BeExactly $local
        }

        It 'stops on uncommitted work before contacting the remote' {
            $Fixture = New-GitSourceFixture
            Add-RemoteCommit $Fixture | Out-Null
            Save-FixtureText (Join-Path $Fixture.project 'src/cf/Configuration.xml') '<Mine/>'
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeLike '*not clean*'
            $sync.head | Should -BeExactly $Fixture.first
            [IO.File]::ReadAllText((Join-Path $Fixture.project 'src/cf/Configuration.xml')) | Should -BeExactly '<Mine/>'
            Invoke-FixtureGit $Fixture.project @('rev-parse', 'origin/master') | Should -BeExactly $Fixture.first
        }

        It 'keeps local commits that the remote does not have yet' {
            $Fixture = New-GitSourceFixture
            Save-FixtureText (Join-Path $Fixture.project 'локально.txt') 'mine'
            $local = Save-FixtureCommit $Fixture.project 'local'
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeNullOrEmpty
            $sync.head | Should -BeExactly $local
            $sync.output | Should -Match 'ITL_COMPONENT_GIT_MASTER_AHEAD'
            $sync.report | Should -Match ([regex]::Escape("Коммит удалённой ветки: $($Fixture.first)"))
        }

        It 'says that master was not refreshed when the remote is <Case>' -ForEach @(
            @{ Case = 'unavailable'; Status = 'remote-unavailable' }, @{ Case = 'absent'; Status = 'no-remote' }, @{ Case = 'without the branch'; Status = 'remote-branch-missing' }
        ) {
            $Fixture = New-GitSourceFixture
            Add-RemoteCommit $Fixture | Out-Null
            switch ($Case) {
                'unavailable' { Rename-Item -LiteralPath $Fixture.remote -NewName 'выключен.git' }
                'absent' { Invoke-FixtureGit $Fixture.project @('remote', 'remove', 'origin') | Out-Null }
                default {
                    Invoke-FixtureGit $Fixture.remote @('branch', 'other', 'master') | Out-Null
                    Invoke-FixtureGit $Fixture.remote @('symbolic-ref', 'HEAD', 'refs/heads/other') | Out-Null
                    Invoke-FixtureGit $Fixture.remote @('branch', '-D', 'master') | Out-Null
                }
            }
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeNullOrEmpty
            $sync.head | Should -BeExactly $Fixture.first
            $sync.output | Should -Match ([regex]::Escape("ITL_COMPONENT_GIT_MASTER_NOT_REFRESHED ($Status)"))
            $sync.output | Should -Match $Fixture.first
            $sync.report | Should -Match 'НЕ получена'
            $sync.calls.Count | Should -Be 0
        }

        It 'refuses a configuration that lives in another repository instead of dumping over it' {
            $Fixture = New-GitSourceFixture -Components @([ordered]@{ componentId = 'main'; sourceProvider = 'git'; path = 'src/cf'; repository = 'https://example.invalid/a.git' })
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeLike 'ITL_COMPONENT_GIT_MASTER_EXTERNAL*'
            $sync.calls.Count | Should -Be 0
        }

        It 'keeps the existing route for <Case>' -ForEach @(
            @{ Case = 'a project without components'; Provider = ''; Uses = $true }
            @{ Case = 'a storage component'; Provider = 'onec-storage'; Uses = $true }
            @{ Case = 'a local component'; Provider = 'local'; Uses = $false }
        ) {
            $components = $(if ($Provider) { , ([ordered]@{ componentId = 'main'; sourceProvider = $Provider; path = 'src/cf' }) } else { $null })
            $Fixture = New-GitSourceFixture -Components $components -Settings @{ sourceUsesRepository = $Uses }
            $result = & {
                . $HelperPath -ProjectRoot $Fixture.project -Action help *> $null
                Set-StrictMode -Version Latest
                . $NativeStubs
                $script:PulledDefault = $false
                function Checkout-Master { param([switch]$NoPull) $script:PulledDefault = -not $NoPull }
                function Update-BaseFromRepository { $script:NativeCalls.Add("storage:$(Get-SourceUsesRepository)"); $false }
                function Get-SourceConfigurationGenerationId { '' }
                $message = ''
                try { Sync-Master *> $null } catch { $message = $_.Exception.Message }
                [pscustomobject]@{ error = $message; calls = @($script:NativeCalls); pulled = $script:PulledDefault }
            }
            $result.error | Should -BeExactly 'UNEXPECTED_SEED'
            $result.calls | Should -Be @("storage:$Uses", 'compatible-seed')
            $result.pulled | Should -BeTrue
        }

        It 'never updates storage for a Git configuration, whatever the project settings say' {
            $Fixture = New-GitSourceFixture -Settings @{ sourceUsesRepository = $true; repositoryPath = 'C:\хранилище 1С' }
            & {
                . $HelperPath -ProjectRoot $Fixture.project -Action help *> $null
                Set-StrictMode -Version Latest
                . $NativeStubs
                $env:SOURCE_USES_REPOSITORY = 'true'
                try {
                    Get-SourceUsesRepository | Should -BeFalse
                    Update-BaseFromRepository 6>$null | Should -BeFalse
                    { Assert-ItlStorageComponentRoute } | Should -Throw '*ITL_COMPONENT_STORAGE_PROVIDER*'
                    @(Get-ItlComponentProviderConflicts).Count | Should -Be 0
                } finally { $env:SOURCE_USES_REPOSITORY = $null }
                $script:NativeCalls.Count | Should -Be 0
            }
        }
    }

    Context 'development branch of a Git configuration' {
        BeforeAll {
            # Only the shell around the infobase is replaced; seed, state and the
            # load owner are real, and the Designer call itself is recorded.
            $BranchStubs = {
                $script:Loads = [Collections.Generic.List[object]]::new()
                $script:NormalizedAfterLoads = -1
                $script:FailLoad = $false
                function Assert-DevBranchUnsafeActionProtectionPromptAvailable {}
                function Assert-DevBranchWorktreePathBudget {}
                function Complete-Agent1cLifecycleOperation {}
                function Exit-Agent1cLifecycleOperation {}
                function Enter-ItlInitializationRuntimeAdmission {}
                function Get-SourceEventLogSeedBaseline { [ordered]@{ signatures = @(); errorCount = 0; reader = 'fixture'; failureEvidence = '' } }
                function Resolve-DevBranchUnsafeActionProtectionState { param($State) $State }
                function Register-DevBranchInLauncher { [pscustomobject]@{ registered = $false; name = ''; folder = ''; id = ''; listPath = '' } }
                function Sync-DevBranchContextToDotEnv {}
                function Invoke-DevBranchDefaultMcpSetup { param($State) $State }
                function Invoke-DevBranchVibecoding1cMcpInheritance {}
                function Invoke-DevBranchPublicationCycle { param($State) $State }
                function Initialize-DevBranchEventLogBaseline { param($State) $State }
                function Ensure-DevBranchEventLogPendingCursor {}
                function Ensure-DevBranchEnterpriseNormalized { $script:NormalizedAfterLoads = $script:Loads.Count }
                function Stop-DevBranchRuntimeBeforeInfobaseMutation {}
                function Assert-OneCConfigurationSourceIntegrity {}
                function Write-DevBranchWorktreeOpenMessage {}
                function Open-AgentWorktreeBestEffort {}
                function Invoke-ConfigLoadWithFallback {
                    param($InfoBasePath, $AbsoluteExportPath, $SourceCommit, $Mode)
                    $script:Loads.Add([pscustomobject]@{ infoBase = $InfoBasePath; exportPath = $AbsoluteExportPath; commit = $SourceCommit; mode = $Mode })
                    # Designer rewrites its cursor file during a load.
                    [IO.File]::WriteAllText((Join-Path $AbsoluteExportPath 'ConfigDumpInfo.xml'), 'designer wrote this')
                    if ($script:FailLoad) { throw 'DESIGNER_FAILED' }
                    [pscustomobject]@{ configLoadStatus = 'passed'; loadModeUsed = 'full'; lastLogPath = ''; partialLogPath = ''; fullFallbackLogPath = ''; partialError = ''; fullFallbackError = '' }
                }
            }
        }

        It 'initializes a clone offline without exporting an infobase over the Git source' {
            $Fixture = New-GitSourceFixture
            $source = Join-Path $Fixture.base 'исходная база'
            New-Item -ItemType Directory -Force -Path $source | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $source '1Cv8.1CD'), [byte[]](1, 2, 3))
            Rename-Item -LiteralPath $Fixture.remote -NewName 'выключен.git'
            $module = Join-Path $Fixture.project 'src/cf/Объект.xml'
            Add-Content -LiteralPath $module -Value 'local'
            $env:SOURCE_INFOBASE_PATH = $source
            try {
                $result = & {
                    . $HelperPath -ProjectRoot $Fixture.project -Action help -InitMode configured *> $null
                    Set-StrictMode -Version Latest
                    . $NativeStubs
                    . $BranchStubs
                    foreach ($name in 'Assert-Agent1cInitialProjectRootPathBudget', 'Prepare-ConfiguredInitProjectSettings', 'Complete-InitProjectSettingsPreparation', 'Apply-BootstrapWorkflowPackageProvenance',
                        'Sync-WorkflowManagedDependencyLockEntries', 'Enter-ItlInitializationNativePhase', 'Initialize-SourceInfoBaseUnsafeActionProtection', 'Prepare-Vibecoding1cMcpSelectionForInit', 'Check-Tools',
                        'Remove-ItlOnDemandStaleInstances', 'Install-RoctupMcp', 'Install-VanessaMcpArtifacts', 'Install-ItlOnDemandMcp') { Set-Item -Path "function:$name" -Value {} }
                    foreach ($name in 'Update-BaseFromRepository', 'Dump-ConfigToFiles', 'Dump-ConfigToFilesFromInfoBase', 'Commit-AuthoritativeExportPathIfChanged') { Set-Item -Path "function:$name" -Value { throw 'the Git source was overwritten' } }
                    function Install-AiRules1c { throw 'fixture-stop-after-source' }
                    $dirty = ''; $stopped = ''
                    try { Initialize-ProjectCore *> $null } catch { $dirty = $_.Exception.Message }
                    # The printed continuation: restore the committed source and repeat.
                    Invoke-FixtureGit $Fixture.project @('checkout', '--', 'src/cf') | Out-Null
                    try { Initialize-ProjectCore *> $null } catch { $stopped = $_.Exception.Message }
                    Write-InitRunUserReport -VibecodingDeferred $false 6>$null
                    [pscustomobject]@{ dirty = $dirty; stopped = $stopped; seed = (Read-BranchSeedManifest); calls = @($script:NativeCalls); report = $script:RunUserReport }
                }
            } finally { $env:SOURCE_INFOBASE_PATH = $null }
            $result.dirty | Should -BeLike 'ITL_COMPONENT_GIT_INIT_SOURCE_NOT_READY (modified)*repeat init-project*'
            $result.stopped | Should -BeExactly 'fixture-stop-after-source'
            $result.seed.configurationFingerprint | Should -Be 'git-source-data-only'
            $result.calls.Count | Should -Be 0
            # The report names the source that was really used.
            $result.report | Should -Match ([regex]::Escape("Исходники master взяты из Git, коммит $($Fixture.first)"))
            $result.report | Should -Not -Match 'выгрузка master использует'
            Invoke-FixtureGit $Fixture.project @('rev-parse', 'HEAD') | Should -BeExactly $Fixture.first
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($module)) | Should -BeExactly ([Convert]::ToBase64String($Fixture.bytes))
        }

        It 'creates the branch from the exact local commit without a remote and loads that tree into its infobase' {
            $Fixture = New-GitSourceFixture
            $source = Join-Path $Fixture.base 'исходная база'
            New-Item -ItemType Directory -Force -Path $source | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $source '1Cv8.1CD'), [byte[]](1, 2, 3))
            Add-RemoteCommit $Fixture | Out-Null
            Rename-Item -LiteralPath $Fixture.remote -NewName 'выключен.git'
            $env:SOURCE_INFOBASE_PATH = $source
            try {
                $result = & {
                    . $HelperPath -ProjectRoot $Fixture.project -Action help -DevBranchName task *> $null
                    Set-StrictMode -Version Latest
                    . $NativeStubs
                    . $BranchStubs
                    $script:FailLoad = $true
                    $failure = ''
                    try { New-DevBranchCore *> $null } catch { $failure = $_.Exception.Message }
                    $failed = Read-DevBranchState -Name task
                    # The same command continues the interrupted load.
                    $script:FailLoad = $false
                    New-DevBranchCore *> $null
                    $state = Read-DevBranchState -Name task
                    $lines = [Collections.Generic.List[string]]::new()
                    Add-ItlGitSourceRunUserReportLines -Lines $lines -State $state
                    [pscustomobject]@{ failure = $failure; failed = $failed; state = $state; loads = @($script:Loads); normalizedAfter = $script:NormalizedAfterLoads; calls = @($script:NativeCalls); seed = (Read-BranchSeedManifest); report = $lines -join "`n" }
                }
            } finally { $env:SOURCE_INFOBASE_PATH = $null }

            $result.failure | Should -BeLike '*DESIGNER_FAILED*'
            $result.failed.configLoadStatus | Should -Be 'pending'
            $result.failed.lastConfigDesignerFingerprint | Should -BeNullOrEmpty
            $result.failed.initializationStatus | Should -Be 'launcher-registered'

            $result.loads.Count | Should -Be 2
            $result.loads[1].mode | Should -Be 'Full'
            $result.loads[1].commit | Should -BeExactly $Fixture.first
            $result.loads[1].infoBase | Should -BeExactly $result.state.devBranchInfoBasePath
            $result.normalizedAfter | Should -Be 2
            $result.calls.Count | Should -Be 0
            $result.seed.configurationFingerprint | Should -Be 'git-source-data-only'
            $result.state.initializationStatus | Should -Be 'ready'
            $result.state.createdFromCommit | Should -BeExactly $Fixture.first
            $result.state.configLoadStatus | Should -Be 'passed'
            $result.state.lastConfigDesignerFingerprint | Should -Not -BeNullOrEmpty
            $result.report | Should -Match ([regex]::Escape("соответствует коммиту $($Fixture.first)"))
            Invoke-FixtureGit $result.state.worktreePath @('status', '--porcelain') | Should -BeNullOrEmpty
            [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $result.state.worktreePath 'src/cf/Объект.xml'))) | Should -BeExactly ([Convert]::ToBase64String($Fixture.bytes))
        }

        It 'skips the load only when the seed is proved to hold the same configuration' {
            & {
                . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
                Set-StrictMode -Version Latest
                $same = @{ configLoadStatus = 'passed'; lastConfigDesignerFingerprint = 'x' }
                Set-ItlGitSourceLoadPending -State $same -SeedFingerprint 'x' -SourceFingerprint 'x'
                $same.configLoadStatus | Should -Be 'passed'
                foreach ($seed in @('y', '', 'git-source-data-only')) {
                    $other = @{ configLoadStatus = 'passed'; lastConfigDesignerFingerprint = 'x' }
                    Set-ItlGitSourceLoadPending -State $other -SeedFingerprint $seed -SourceFingerprint 'x'
                    $other.configLoadStatus | Should -Be 'pending'
                    $other.lastConfigDesignerFingerprint | Should -BeNullOrEmpty
                }
            }
        }

        It 'resets a branch to the Git commit and loads that tree over the data seed' {
            $Fixture = New-GitSourceFixture
            $source = Join-Path $Fixture.base 'исходная база'
            $branchBase = Join-Path $Fixture.base 'база ветки'
            New-Item -ItemType Directory -Force -Path $source, $branchBase | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $source '1Cv8.1CD'), [byte[]](1, 2, 3))
            Invoke-FixtureGit $Fixture.project @('switch', '--quiet', '-c', 'itldev/task') | Out-Null
            Save-FixtureText (Join-Path $Fixture.project 'src/cf/Configuration.xml') '<Mine/>'
            Save-FixtureCommit $Fixture.project 'task' | Out-Null
            $state = [ordered]@{
                devBranchName = 'task'; safeDevBranchName = 'task'; devBranch = 'itldev/task'; devBranchKind = 'configuration'; initializationStatus = 'ready'
                worktreePath = $Fixture.project; infoBaseKind = 'file'; devBranchInfoBasePath = $branchBase; configLoadStatus = 'passed'; lastConfigDesignerFingerprint = 'old'
            }
            Save-FixtureText (Join-Path $Fixture.project '.agent-1c/dev-branches/task.json') ($state | ConvertTo-Json -Depth 10)
            $tree = Invoke-FixtureGit $Fixture.project @('rev-parse', 'master^{tree}')
            $env:SOURCE_INFOBASE_PATH = $source
            try {
                $result = & {
                    . $HelperPath -ProjectRoot $Fixture.project -Action help -DevBranchName task *> $null
                    Set-StrictMode -Version Latest
                    . $NativeStubs
                    . $BranchStubs
                    function Assert-DevelopmentBranchWorktreeContext {}
                    function Invoke-Agent1cMainWorktreeReadScope { param($ScriptBlock) & $ScriptBlock }
                    function Invoke-DevBranchDefaultMcpSetup { param($State, [switch]$PreserveAuxiliaryResources) $State }
                    function Invoke-AiRules1cManagedMcpConfigReconcile {}
                    function Reset-DevBranchToolingProof {}
                    function Archive-VerificationChangeForReset {}
                    function Archive-VerificationSelectionEvidenceForReset {}
                    function Invoke-ItlBranchResetLeftoverCleanup { $null }
                    function New-DevBranchResultTransferBaseline { $null }
                    function Get-DevBranchResetMasterSource { [pscustomobject]@{ commit = $Fixture.first; tree = $tree; fingerprint = 'master-fingerprint'; configTreeObjectId = 'fixture-tree' } }
                    Reset-DevBranch *> $null
                    [pscustomobject]@{ state = (Read-DevBranchState -Name task); loads = @($script:Loads); normalizedAfter = $script:NormalizedAfterLoads; calls = @($script:NativeCalls) }
                }
            } finally { $env:SOURCE_INFOBASE_PATH = $null }
            $result.state.resetStatus | Should -Be 'complete'
            $result.calls.Count | Should -Be 0
            $result.loads.Count | Should -Be 1
            $result.loads[0].mode | Should -Be 'Full'
            $result.loads[0].infoBase | Should -BeExactly $branchBase
            $result.normalizedAfter | Should -Be 1
            $result.state.configLoadStatus | Should -Be 'passed'
            $result.state.lastConfigDesignerFingerprint | Should -Match '^v2\|git-tree-sha256\|[0-9a-f]{64}$'
            [IO.File]::ReadAllBytes((Join-Path $branchBase '1Cv8.1CD')) | Should -Be @(1, 2, 3)
            [IO.File]::ReadAllText((Join-Path $Fixture.project 'src/cf/Configuration.xml')) | Should -BeExactly '<Configuration/>'
            Invoke-FixtureGit $Fixture.project @('status', '--porcelain') | Should -BeNullOrEmpty
        }

        It 'accepts the data seed for a reset only when the target commit has a Git configuration' {
            $Fixture = New-GitSourceFixture
            Save-FixtureConfig -Path $Fixture.project -Components @([ordered]@{ componentId = 'main'; sourceProvider = 'onec-storage'; path = 'src/cf' })
            $storage = Save-FixtureCommit $Fixture.project 'storage'
            & {
                . $HelperPath -ProjectRoot $Fixture.project -Action help *> $null
                Set-StrictMode -Version Latest
                function Invoke-Agent1cMainWorktreeReadScope { param($ScriptBlock) & $ScriptBlock }
                function Open-BranchSeedLease { [IO.MemoryStream]::new() }
                function Test-BranchSeedArtifactReady { $true }
                function Read-BranchSeedManifest { [pscustomobject]@{ status = 'ready'; configurationFingerprint = 'git-source-data-only' } }
                function Get-DevBranchResetSeedIdentity { 'identity' }
                $gitInput = Open-DevBranchResetSourceInputs -State $null -MasterSource ([pscustomobject]@{ commit = $Fixture.first; fingerprint = 'f' })
                $gitInput.seedIdentity | Should -Be 'identity'
                { Open-DevBranchResetSourceInputs -State $null -MasterSource ([pscustomobject]@{ commit = $storage; fingerprint = 'f' }) } | Should -Throw '*BRANCH_SEED_INCOMPATIBLE*'
            }
        }

        Context 'refresh of an active branch' {
            BeforeAll {
                # The branch is created by its real owner; refresh then runs in its
                # worktree. Merge, master sync, load planning and reports are real.
                function New-GitSourceBranchFixture {
                    $fixture = New-GitSourceFixture
                    $source = Join-Path $fixture.base 'исходная база'
                    New-Item -ItemType Directory -Force -Path $source | Out-Null
                    [IO.File]::WriteAllBytes((Join-Path $source '1Cv8.1CD'), [byte[]](1, 2, 3))
                    $env:SOURCE_INFOBASE_PATH = $source
                    $state = & {
                        . $HelperPath -ProjectRoot $fixture.project -Action help -DevBranchName task *> $null
                        Set-StrictMode -Version Latest
                        . $NativeStubs
                        . $BranchStubs
                        New-DevBranchCore *> $null
                        Read-DevBranchState -Name task
                    }
                    Set-FixtureIdentity $state.worktreePath
                    Save-FixtureText (Join-Path $state.worktreePath 'src/cf/Моя правка.bsl') "Процедура Моя()`r`nКонецПроцедуры`r`n"
                    Save-FixtureCommit $state.worktreePath 'task work' | Out-Null
                    $fixture | Add-Member -NotePropertyName branch -NotePropertyValue $state.worktreePath
                    $fixture | Add-Member -NotePropertyName infoBase -NotePropertyValue $state.devBranchInfoBasePath
                    return $fixture
                }

                function Invoke-BranchRefresh {
                    param([object]$Fixture)
                    & {
                        . $HelperPath -ProjectRoot $Fixture.branch -Action help -DevBranchName task *> $null
                        Set-StrictMode -Version Latest
                        . $NativeStubs
                        . $BranchStubs
                        foreach ($name in 'Restart-Agent1cFromMainWorktreeIfNeeded', 'Restart-Agent1cAfterDevBranchMerge', 'Sync-AiRules1cManagedIgnoredFilesFromMain', 'Sync-WorkflowManagedDependencyLockEntries',
                            'Install-VanessaAutomation', 'Install-VanessaMcpArtifacts', 'Install-ItlOnDemandMcp', 'Invoke-AiRules1cManagedMcpConfigReconcile', 'Set-ItlOnDemandMcpSemanticReloadRequiredAction') { Set-Item -Path "function:$name" -Value {} }
                        function Get-RoctupMcpEnabled { $false }
                        function Update-VerificationSuiteInventory { [pscustomobject]@{ yaxunit = @{ legacyBaseline = $false }; classificationComplete = $true; classificationIssues = @() } }
                        function Invoke-DevBranchMcpRestartAfterInfobaseLoad { param($State) $State }
                        $failure = ''
                        $script:RunUserReport = ''
                        try { Refresh-DevBranch *> $null } catch { $failure = $_.Exception.Message }
                        [pscustomobject]@{ failure = $failure; state = (Read-DevBranchState -Name task); loads = @($script:Loads); calls = @($script:NativeCalls); report = [string]$script:RunUserReport; received = (Get-ItlGitMasterStatusText -Status 'fast-forwarded'); unavailable = (Get-ItlGitMasterStatusText -Status 'remote-unavailable') }
                    }
                }
            }

            AfterEach { $env:SOURCE_INFOBASE_PATH = $null }

            It 'merges the exact remote commit and loads the result into the branch infobase' {
                $Fixture = New-GitSourceBranchFixture
                $remote = Add-RemoteCommit $Fixture
                $result = Invoke-BranchRefresh $Fixture

                $result.failure | Should -BeNullOrEmpty
                $result.calls.Count | Should -Be 0
                Invoke-FixtureGit $Fixture.project @('rev-parse', 'master') | Should -BeExactly $remote
                $result.state.lastRefreshMasterCommit | Should -BeExactly $remote
                Invoke-FixtureGit $Fixture.branch @('merge-base', 'HEAD', 'master') | Should -BeExactly $remote
                foreach ($name in 'Новый модуль.bsl', 'Моя правка.bsl') { Test-Path -LiteralPath (Join-Path $Fixture.branch "src/cf/$name") | Should -BeTrue }
                $result.loads.Count | Should -Be 1
                $result.loads[0].infoBase | Should -BeExactly $Fixture.infoBase
                $result.state.configLoadStatus | Should -Be 'passed'
                $result.report | Should -Match ([regex]::Escape($remote))
                $result.state.lastRefreshGitStatus | Should -BeExactly 'fast-forwarded'
                $result.report.Contains($result.received) | Should -BeTrue
                [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $Fixture.branch 'src/cf/Объект.xml'))) | Should -BeExactly ([Convert]::ToBase64String($Fixture.bytes))
            }

            It 'reports that the shared branch was not received when the remote is unavailable' {
                $Fixture = New-GitSourceBranchFixture
                Add-RemoteCommit $Fixture | Out-Null
                Rename-Item -LiteralPath $Fixture.remote -NewName 'выключен.git'
                $result = Invoke-BranchRefresh $Fixture

                $result.failure | Should -BeNullOrEmpty
                $result.state.lastRefreshMasterCommit | Should -BeExactly $Fixture.first
                $result.state.lastRefreshGitStatus | Should -BeExactly 'remote-unavailable'
                $result.report.Contains($result.unavailable) | Should -BeTrue
                $result.report | Should -Not -Match 'полный, с синхронизацией master'
            }

            It 'stops before the branch changes when local master diverged' {
                $Fixture = New-GitSourceBranchFixture
                Add-RemoteCommit $Fixture | Out-Null
                Save-FixtureText (Join-Path $Fixture.project 'local.txt') 'local'
                Save-FixtureCommit $Fixture.project 'local master commit' | Out-Null
                $head = Invoke-FixtureGit $Fixture.branch @('rev-parse', 'HEAD')
                $result = Invoke-BranchRefresh $Fixture

                $result.failure | Should -BeLike '*ITL_COMPONENT_GIT_MASTER_DIVERGED*'
                $result.loads.Count | Should -Be 0
                # Only the regular checkpoint of managed ignore rules may precede the stop.
                Invoke-FixtureGit $Fixture.branch @('diff', '--name-only', $head, 'HEAD') | Should -BeExactly '.gitignore'
                Invoke-FixtureGit $Fixture.branch @('merge-base', 'HEAD', 'master') | Should -BeExactly $Fixture.first
                $result.state.PSObject.Properties.Name | Should -Not -Contain 'pendingMergeOperation'
                Invoke-FixtureGit $Fixture.branch @('status', '--porcelain') | Should -BeNullOrEmpty
            }
        }
    }

    Context 'component-restore' {
        BeforeEach {
            $Fixture = New-GitSourceFixture
            $ui = New-ExternalRemote $Fixture.base 'интерфейс'
            $service = New-ExternalRemote $Fixture.base 'служба'
        }

        It 'reproduces the same components in two clones of one project commit' {
            Save-FixtureConfig -Path $Fixture.author -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.first), (New-ExternalComponent service $service $service.second)))
            Save-FixtureCommit $Fixture.author 'components' | Out-Null
            Invoke-FixtureGit $Fixture.author @('push', '--quiet', 'origin', 'master') | Out-Null
            foreach ($name in @('копия один', 'копия два')) {
                $clone = Join-Path $Fixture.base $name
                Invoke-FixtureGit $Fixture.base @('clone', '--quiet', $Fixture.remote, $clone) | Out-Null
                $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-restore' -HelperPath $HelperPath -ProjectRoot $clone -Action 'component-restore'
                $probe.exitCode | Should -Be 0 -Because $probe.combinedText
                $probe.combinedText | Should -Match '"status":\s+"complete"'
                Invoke-FixtureGit (Join-Path $clone 'внешние/ui') @('rev-parse', 'HEAD') | Should -BeExactly $ui.first
                [IO.File]::ReadAllText((Join-Path $clone 'внешние/ui/исходник.txt')) | Should -BeExactly 'one'
                Invoke-FixtureGit (Join-Path $clone 'внешние/service') @('rev-parse', 'HEAD') | Should -BeExactly $service.second
                [IO.File]::ReadAllText((Join-Path $clone 'внешние/service/исходник.txt')) | Should -BeExactly 'two'
                Invoke-FixtureGit $clone @('status', '--porcelain') | Should -BeNullOrEmpty
            }
        }

        It 'needs no network at the recorded commit and fetches only a missing one' {
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.first)))
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'restored'
            $folder = Join-Path $Fixture.project 'внешние/ui'
            Save-FixtureText (Join-Path $ui.work 'исходник.txt') 'three'
            $third = Save-FixtureCommit $ui.work 'three'
            Save-FixtureText (Join-Path $ui.work 'исходник.txt') 'four'
            Save-FixtureCommit $ui.work 'four' | Out-Null
            Invoke-FixtureGit $ui.work @('push', '--quiet', 'origin', 'master') | Out-Null
            # The old protocol refuses a direct request for a commit that is not a tip.
            Invoke-FixtureGit $folder @('config', 'protocol.version', '0') | Out-Null

            Rename-Item -LiteralPath $ui.bare -NewName 'выключен.git'
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'current'
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.second)))
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'restored'
            Invoke-FixtureGit $folder @('rev-parse', 'HEAD') | Should -BeExactly $ui.second

            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $third)))
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'unavailable'
            Invoke-FixtureGit $folder @('rev-parse', 'HEAD') | Should -BeExactly $ui.second
            Rename-Item -LiteralPath (Join-Path $Fixture.base 'выключен.git') -NewName (Split-Path -Leaf $ui.bare)
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'restored'
            Invoke-FixtureGit $folder @('rev-parse', 'HEAD') | Should -BeExactly $third
        }

        It 'reports an unavailable component, restores the others and fails the command' {
            $broken = New-ExternalComponent broken $ui $ui.first
            $broken.repository = Join-Path $Fixture.base 'нет такого.git'
            $lost = New-ExternalComponent lost $ui ('b' * 40)
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @($broken, $lost, (New-ExternalComponent service $service $service.first)))
            $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-restore-partial' -HelperPath $HelperPath -ProjectRoot $Fixture.project -Action 'component-restore'
            $probe.exitCode | Should -Not -Be 0
            $probe.combinedText | Should -Match 'ITL_COMPONENT_RESTORE_INCOMPLETE'
            $probe.combinedText | Should -Match '"status":\s+"unavailable"'
            $probe.combinedText | Should -Match '"commit-not-found"'
            Invoke-FixtureGit (Join-Path $Fixture.project 'внешние/service') @('rev-parse', 'HEAD') | Should -BeExactly $service.first
            # A failed clone leaves neither a target nor a temporary folder.
            @(Get-ChildItem -LiteralPath (Join-Path $Fixture.project 'внешние') -Force | ForEach-Object { $_.Name }) | Should -Be @('service')
            (Invoke-Agent1cEntrypointProbe -ProbeId 'component-restore-one' -HelperPath $HelperPath -ProjectRoot $Fixture.project -Action 'component-restore' -Arguments @{ ComponentId = 'service' }).exitCode | Should -Be 0
        }

        It 'recovers after an interrupted clone' {
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.first)))
            $leftover = Join-Path $Fixture.project ('внешние/.ui.itl-restore-' + ('0' * 32))
            Save-FixtureText (Join-Path $leftover '.git/HEAD') 'broken'
            New-Item -ItemType Directory -Force -Path (Join-Path $Fixture.project 'внешние/ui') | Out-Null
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'restored'
            Test-Path -LiteralPath $leftover | Should -BeFalse
        }

        It 'preserves local work and its printed continuation works for <Case>' -ForEach @(
            @{ Case = 'uncommitted changes' }, @{ Case = 'a checked out branch' }, @{ Case = 'a commit without a branch' }
        ) {
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.first)))
            $folder = Join-Path $Fixture.project 'внешние/ui'
            $file = Join-Path $folder 'исходник.txt'
            Invoke-FixtureGit $Fixture.base @('clone', '--quiet', $ui.bare, $folder) | Out-Null
            Set-FixtureIdentity $folder
            if ($Case -ne 'a checked out branch') { Invoke-FixtureGit $folder @('switch', '--quiet', '--detach') | Out-Null }
            Save-FixtureText $file 'мое'
            if ($Case -ne 'uncommitted changes') { Save-FixtureCommit $folder 'mine' | Out-Null }
            $head = Invoke-FixtureGit $folder @('rev-parse', 'HEAD')

            $entry = (Invoke-Restore $Fixture.project).components[0]
            $entry.status | Should -Be 'blocked'
            Invoke-FixtureGit $folder @('rev-parse', 'HEAD') | Should -BeExactly $head
            [IO.File]::ReadAllText($file) | Should -BeExactly 'мое'

            switch ($Case) {
                'uncommitted changes' {
                    $entry.nextAction | Should -Match '--include-untracked'
                    Invoke-FixtureGit $folder @('stash', 'push', '--include-untracked') | Out-Null
                }
                'a checked out branch' {
                    $entry.nextAction | Should -Match 'git switch --detach'
                    Invoke-FixtureGit $folder @('switch', '--quiet', '--detach') | Out-Null
                }
                default {
                    $entry.nextAction | Should -Match "git branch <name> $head"
                    Invoke-FixtureGit $folder @('branch', 'saved', $head) | Out-Null
                }
            }
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'restored'
            Invoke-FixtureGit $folder @('rev-parse', 'HEAD') | Should -BeExactly $ui.first
            $kept = $(if ($Case -eq 'uncommitted changes') { 'stash@{0}' } else { $head })
            Invoke-FixtureGit $folder @('show', '--no-textconv', "${kept}:исходник.txt") | Should -Not -BeExactly 'one'
        }

        It 'accepts uncommitted work on top of the recorded commit' {
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @((New-ExternalComponent ui $ui $ui.first)))
            Invoke-Restore $Fixture.project | Out-Null
            $file = Join-Path $Fixture.project 'внешние/ui/исходник.txt'
            Save-FixtureText $file 'мое'
            (Invoke-Restore $Fixture.project).components[0].status | Should -Be 'current'
            [IO.File]::ReadAllText($file) | Should -BeExactly 'мое'
        }

        It 'refuses moving references, foreign folders and components without their own repository' {
            $moving = New-ExternalComponent moving $ui 'master'
            $short = New-ExternalComponent short $ui $ui.first.Substring(0, 12)
            $unpinned = New-ExternalComponent unpinned $ui ''
            $foreign = New-ExternalComponent foreign $ui $ui.first
            $outer = New-ExternalComponent outer $ui $ui.first
            $outer.repositoryPath = '..'
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @($moving, $short, $unpinned, $foreign, $outer))
            Save-FixtureText (Join-Path $Fixture.project 'внешние/foreign/мои данные.txt') 'keep'
            # A damaged .git must not resolve to the project repository above it.
            New-Item -ItemType Directory -Force -Path (Join-Path $Fixture.project 'внешние/foreign/.git') | Out-Null
            $report = Invoke-Restore $Fixture.project
            $report.status | Should -Be 'incomplete'
            @($report.components | ForEach-Object { $_.status }) | Should -Be @('moving-ref', 'moving-ref', 'unpinned', 'blocked', 'blocked')
            @($report.components | Where-Object { -not $_.nextAction }).Count | Should -Be 0
            [IO.File]::ReadAllText((Join-Path $Fixture.project 'внешние/foreign/мои данные.txt')) | Should -BeExactly 'keep'
            { Invoke-Restore $Fixture.project 'main' } | Should -Throw '*ITL_COMPONENT_RESTORE_PROJECT_OWNED*'
        }

        It 'never prints repository credentials' {
            $secret = New-ExternalComponent secret $ui $ui.first
            $secret.repository = 'https://user:p%40ss@localhost:1/group/x.git'
            Save-FixtureConfig -Path $Fixture.project -Components ($GitPrimary + @($secret))
            $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-restore-secret' -HelperPath $HelperPath -ProjectRoot $Fixture.project -Action 'component-restore'
            $probe.exitCode | Should -Not -Be 0
            $probe.combinedText | Should -Match 'https://localhost:1/group/x.git'
            $probe.combinedText | Should -Not -Match 'p%40ss'
        }
    }

    Context 'component-provider-transition' {
        BeforeAll {
            function Invoke-Transition {
                param([string]$Root, [string]$Provider, [string]$TransitionId = 'main')
                & {
                    . $HelperPath -ProjectRoot $Root -Action help *> $null
                    Set-StrictMode -Version Latest
                    try { Set-ItlComponentSourceProvider -ComponentId $TransitionId -Provider $Provider 3>$null } catch { [pscustomobject]@{ error = $_.Exception.Message; changed = $false } }
                }
            }
            function Save-TransferState {
                param([string]$Root, [string]$Stage)
                $state = [ordered]@{
                    devBranchName = 'task'; safeDevBranchName = 'task'; devBranch = 'itldev/task'; devBranchKind = 'configuration'; initializationStatus = 'ready'
                    worktreePath = $Root; repositoryTransfer = [ordered]@{ stage = $Stage; mode = 'auto' }
                }
                Save-FixtureText (Join-Path $Root '.agent-1c/dev-branches/task.json') ($state | ConvertTo-Json -Depth 10)
            }
            $StoragePrimary = @([ordered]@{ componentId = 'main'; sourceProvider = 'onec-storage'; path = 'src/cf' })
            $StorageSettings = @{ sourceUsesRepository = $true; repositoryPath = 'C:\хранилище 1С' }
        }

        It 'changes one value, is idempotent and returns to storage' {
            $Fixture = New-GitSourceFixture -Components $StoragePrimary -Settings $StorageSettings
            $path = Join-Path $Fixture.project '.agent-1c/project.json'
            $before = [IO.File]::ReadAllText($path)
            $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-provider-transition' -HelperPath $HelperPath -ProjectRoot $Fixture.project -Action 'component-provider-transition' -Arguments @{ ComponentId = 'main'; ComponentSourceProvider = 'git' }
            $probe.exitCode | Should -Be 0 -Because $probe.combinedText
            [IO.File]::ReadAllText($path) | Should -BeExactly ($before -creplace '"onec-storage"', '"git"')
            Save-FixtureCommit $Fixture.project 'provider' | Out-Null

            $bytes = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
            (Invoke-Transition $Fixture.project 'git').changed | Should -BeFalse
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) | Should -BeExactly $bytes

            $back = Invoke-Transition $Fixture.project 'onec-storage'
            $back.changed | Should -BeTrue
            $back.nextAction | Should -Match 'sync-master'
            [IO.File]::ReadAllText($path) | Should -BeExactly $before
        }

        It 'refuses uncommitted source until it is committed' {
            $Fixture = New-GitSourceFixture -Components $StoragePrimary
            Save-FixtureText (Join-Path $Fixture.project 'src/cf/Configuration.xml') '<Mine/>'
            foreach ($provider in @('git', 'local')) { (Invoke-Transition $Fixture.project $provider).error | Should -BeLike 'ITL_COMPONENT_GIT_SOURCE_MODIFIED*' }
            Save-FixtureCommit $Fixture.project 'mine' | Out-Null
            (Invoke-Transition $Fixture.project 'git').changed | Should -BeTrue
        }

        It 'checks the requirements of storage and names a working continuation' {
            $Fixture = New-GitSourceFixture -Components ($GitPrimary + @([ordered]@{ componentId = 'docs'; sourceProvider = 'git'; path = 'src/cfe/docs' }))
            (Invoke-Transition $Fixture.project 'onec-storage' 'docs').error | Should -BeLike 'ITL_COMPONENT_STORAGE_CONTOUR*'
            (Invoke-Transition $Fixture.project 'git' 'missing').error | Should -BeLike 'ITL_COMPONENT_NOT_FOUND*'
            (Invoke-Transition $Fixture.project 'onec-storage').error | Should -BeLike 'ITL_COMPONENT_TRANSITION_STORAGE_UNCONFIGURED*REPOSITORY_PATH*'
            $env:REPOSITORY_PATH = 'C:\хранилище 1С'
            try { (Invoke-Transition $Fixture.project 'onec-storage').changed | Should -BeTrue } finally { $env:REPOSITORY_PATH = $null }
        }

        It 'refuses a Git configuration that still points to the storage folder' {
            $Fixture = New-GitSourceFixture -Components @([ordered]@{ componentId = 'main'; sourceProvider = 'onec-storage'; path = 'src/cf'; repositoryPath = 'C:\хранилище 1С' })
            (Invoke-Transition $Fixture.project 'git').error | Should -BeLike 'ITL_COMPONENT_GIT_MASTER_EXTERNAL*repositoryPath*'
            Save-FixtureConfig -Path $Fixture.project -Components $StoragePrimary
            (Invoke-Transition $Fixture.project 'git').changed | Should -BeTrue
        }

        It 'waits for an unfinished storage transfer and reports a provider edited by hand' {
            $Fixture = New-GitSourceFixture -Components $StoragePrimary -Settings $StorageSettings
            Save-TransferState $Fixture.project 'approved'
            (Invoke-Transition $Fixture.project 'git').error | Should -BeLike 'ITL_COMPONENT_TRANSITION_TRANSFER_UNFINISHED*itldev/task*approved*'

            Save-FixtureConfig -Path $Fixture.project -Components $GitPrimary -Settings $StorageSettings
            Save-FixtureCommit $Fixture.project 'by hand' | Out-Null
            $sync = Invoke-GitMasterSync $Fixture.project
            $sync.error | Should -BeNullOrEmpty
            $sync.output | Should -Match 'ITL_COMPONENT_TRANSFER_UNFINISHED'
            (Invoke-Transition $Fixture.project 'local').error | Should -BeLike '*first run component-provider-transition -ComponentId main -ComponentSourceProvider onec-storage*'

            # The named continuation: return, cancel through the transfer owner, repeat.
            (Invoke-Transition $Fixture.project 'onec-storage').changed | Should -BeTrue
            Save-FixtureCommit $Fixture.project 'return' | Out-Null
            Invoke-FixtureGit $Fixture.project @('switch', '--quiet', '-c', 'itldev/task') | Out-Null
            & {
                . $HelperPath -ProjectRoot $Fixture.project -Action help -DevBranchName task -RepositoryTransferStep cancel *> $null
                Set-StrictMode -Version Latest
                Invoke-RepositoryTransfer *> $null
                (Get-RepositoryTransferRecord -State (Read-DevBranchState -Name task)).stage | Should -Be 'cancelled'
            }
            (Invoke-Transition $Fixture.project 'git').changed | Should -BeTrue
        }
    }
}
