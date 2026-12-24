Describe 'ITL component project model' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath

        function New-ComponentProjectFixture {
            param([hashtable]$Config)
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl component модель ' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
            $json = $Config | ConvertTo-Json -Depth 20
            [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), $json + "`n", [Text.UTF8Encoding]::new($false))
            return $root
        }

        function Save-ComponentGitCommit {
            param([string]$Path)
            foreach ($arguments in @(@('add', '--all'), @('commit', '--quiet', '-m', 'fixture'))) {
                $output = & git -C $Path @arguments 2>&1
                if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
            }
            return ([string](& git -C $Path rev-parse HEAD)).Trim()
        }

        function New-ComponentGitRepository {
            param([string]$Path, [string[]]$Files)
            New-Item -ItemType Directory -Force -Path $Path | Out-Null
            & git -C $Path init --quiet
            & git -C $Path config user.email test@example.com
            & git -C $Path config user.name Fixture
            & git -C $Path config core.autocrlf false
            foreach ($file in $Files) {
                $target = Join-Path $Path $file
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
                [IO.File]::WriteAllText($target, 'first')
            }
            return (Save-ComponentGitCommit -Path $Path)
        }

    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) {
            Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
        }
        $Root = $null
    }

    It 'normalizes a legacy project to onec-main without changing project.json' {
        $config = [ordered]@{
            schemaVersion = 1
            exportPath = 'src/cf'
            extensionsPath = 'src/cfe'
            testsPath = 'tests/features'
            artifactsPath = 'build/result'
            sourceUsesRepository = $true
            sourceInfoBasePath = 'C:\bases\source'
            repositoryPath = 'C:\repo'
            aiRules = [ordered]@{ tools = @('codex') }
        }
        $Root = New-ComponentProjectFixture -Config $config
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $before = [IO.File]::ReadAllBytes($configPath)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $components = @(Get-ItlProjectComponents)
        $components.Count | Should -Be 1
        $components[0].componentId | Should -Be 'onec-main'
        $components[0].kind | Should -Be 'onec-configuration'
        $components[0].sourceProvider | Should -Be 'onec-storage'
        $components[0].paths | Should -Contain 'src/cf'
        $components[0].paths | Should -Contain 'src/cfe'
        [IO.File]::ReadAllBytes($configPath) | Should -Be $before
    }

    It 'resolves an explicit component by id and owned path' {
        $config = [ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'pm5-main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/pm5'; repository = 'http://gitlab/pm5.git'; commit = 'a' * 40 },
                [ordered]@{ componentId = 'planner-ui'; kind = 'web'; sourceProvider = 'git'; path = 'web/planner'; dependencies = @('pm5-main') }
            )
            aiRules = [ordered]@{ tools = @('codex') }
        }
        $Root = New-ComponentProjectFixture -Config $config
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'src/pm5'), (Join-Path $Root 'web/planner') | Out-Null
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $byId = Resolve-ItlProjectComponent -ComponentId 'planner-ui'
        $byId.sourceProvider | Should -Be 'git'
        $byPath = Resolve-ItlProjectComponent -Path (Join-Path $Root 'web/planner/app.js')
        $byPath.componentId | Should -Be 'planner-ui'
        $context = Get-ItlProjectComponentContext -ComponentId 'planner-ui'
        @($context.dependencies).Count | Should -Be 1
        $context.dependencies[0].componentId | Should -Be 'pm5-main'
    }

    It 'requires explicit selection for a multi-component project and rejects an unowned path' {
        $config = [ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'one'; kind = 'onec-configuration'; path = 'src/one' },
                [ordered]@{ componentId = 'two'; kind = 'service'; path = 'services/two' }
            )
        }
        $Root = New-ComponentProjectFixture -Config $config
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        { Resolve-ItlProjectComponent } | Should -Throw '*ITL_COMPONENT_SELECTION_REQUIRED*'
        { Resolve-ItlProjectComponent -Path (Join-Path $Root 'outside/file.txt') } | Should -Throw '*ITL_COMPONENT_PATH_NOT_OWNED*'
    }

    It 'resolves and guards repository, infobase and MCP ownership before a mutation' {
        $config = [ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'one'; kind = 'onec-configuration'; path = 'src/one'; repository = 'http://gitlab/one.git'; infoBasePath = 'C:\bases\one'; mcpServerId = 'pm5-one' },
                [ordered]@{ componentId = 'two'; kind = 'service'; path = 'services/two'; repository = 'http://gitlab/two.git'; mcpServerId = 'service-two' }
            )
        }
        $Root = New-ComponentProjectFixture -Config $config
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $resolved = Resolve-ItlProjectComponent -Repository 'http://gitlab/one.git'
        $resolved.componentId | Should -Be 'one'
        (Assert-ItlComponentOwnership -ComponentId 'one' -Repository 'http://gitlab/one.git' -InfoBasePath 'C:\bases\one' -McpServerId 'pm5-one').componentId | Should -Be 'one'
        { Assert-ItlComponentOwnership -ComponentId 'one' -Repository 'http://gitlab/two.git' } | Should -Throw '*ITL_COMPONENT_OWNERSHIP_MISMATCH*'
        { Resolve-ItlProjectComponent -Repository 'http://gitlab/unknown.git' } | Should -Throw '*ITL_COMPONENT_OWNERSHIP_NOT_FOUND*'
    }

    It 'builds provider-specific source bindings without mutating the project' {
        $config = [ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'git-part'; kind = 'service'; sourceProvider = 'git'; path = 'services/git'; repository = 'http://gitlab/git.git'; ref = 'main'; commit = 'b' * 40 },
                [ordered]@{ componentId = 'storage-part'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/storage'; repositoryPath = 'C:\repo'; sourceInfoBasePath = 'C:\bases\source'; transferScope = 'configuration' },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        }
        $Root = New-ComponentProjectFixture -Config $config
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $before = [IO.File]::ReadAllBytes($configPath)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $components = @(Get-ItlProjectComponents)
        (Get-ItlComponentSourceBinding -Component $components[0]).storageTransferAllowed | Should -BeFalse
        (Get-ItlComponentSourceBinding -Component $components[1]).storageTransferAllowed | Should -BeTrue
        (Get-ItlComponentSourceBinding -Component $components[1]).sourceInfoBasePath | Should -Be 'C:\bases\source'
        (Get-ItlComponentSourceBinding -Component $components[2]).localOnly | Should -BeTrue
        [IO.File]::ReadAllBytes($configPath) | Should -Be $before
    }

    Context 'provider-specific delivery' {
        BeforeEach {
            $savedEnvironment = @{}
            foreach ($name in @('SOURCE_USES_REPOSITORY', 'REPOSITORY_PATH')) {
                $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
                [Environment]::SetEnvironmentVariable($name, $null, 'Process')
            }
        }
        AfterEach {
            foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process') }
        }

        It 'routes storage commands only to the storage component of the primary contour' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{
                schemaVersion = 1
                repositoryPath = 'C:\Хранилище проекта'
                components = @(
                    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/cf'; repositoryPath = 'c:/хранилище проекта/' },
                    [ordered]@{ componentId = 'second'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/second'; repositoryPath = 'C:\Другое хранилище' },
                    [ordered]@{ componentId = 'git-part'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/git' },
                    [ordered]@{ componentId = 'service'; kind = 'service'; sourceProvider = 'local'; path = 'services/one' }
                )
            })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            $script:NativeCalls = 0
            function Read-DevBranchState { [pscustomobject]@{ devBranch = 'itldev/mixed'; devBranchKind = 'configuration' } }
            function Assert-DevelopmentBranchWorktreeContext {}
            function Get-DevBranchInitializationStatus { 'ready' }
            function Invoke-Designer { $script:NativeCalls++ }
            function Repair-OneCSourceLineEndings { throw 'LOCK_ROUTE_REACHED' }

            Get-SourceUsesRepository | Should -BeTrue
            # One storage target needs no selection, although the project has several components.
            $ComponentId = ''
            (Assert-RepositoryTransferBranch).devBranch | Should -Be 'itldev/mixed'
            { Lock-ConfigRepositoryObjects } | Should -Throw 'LOCK_ROUTE_REACHED'
            $ComponentId = 'main'
            (Assert-RepositoryTransferBranch).devBranch | Should -Be 'itldev/mixed'
            foreach ($case in @(@('git-part', 'PROVIDER'), @('service', 'PROVIDER'), @('second', 'CONTOUR'))) {
                $ComponentId = $case[0]
                { Assert-RepositoryTransferBranch } | Should -Throw "ITL_COMPONENT_STORAGE_$($case[1])*"
                { Lock-ConfigRepositoryObjects } | Should -Throw "ITL_COMPONENT_STORAGE_$($case[1])*"
            }
            $env:REPOSITORY_PATH = 'C:\Чужое хранилище'
            $ComponentId = ''
            { Assert-RepositoryTransferBranch } | Should -Throw 'ITL_COMPONENT_STORAGE_REPOSITORY_MISMATCH*'
            $script:NativeCalls | Should -Be 0
        }

        It 'does not connect a primary Git configuration to storage even when the legacy setting asks for it' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{
                schemaVersion = 1
                sourceUsesRepository = $true
                components = @(
                    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; paths = @('src/cf', 'src/cfe') },
                    [ordered]@{ componentId = 'service'; kind = 'service'; sourceProvider = 'local'; path = 'services/one' }
                )
            })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            Get-SourceUsesRepository | Should -BeFalse
            Update-BaseFromRepository 6>$null | Should -BeFalse
            { Assert-ItlStorageComponentRoute } | Should -Throw 'ITL_COMPONENT_STORAGE_PROVIDER*'
        }

        It 'keeps the project setting for a legacy project: <Setting>' -ForEach @(@{ Setting = $true }, @{ Setting = $false }) {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; sourceUsesRepository = $Setting })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            Get-SourceUsesRepository | Should -Be $Setting
            { Assert-ItlStorageComponentRoute } | Should -Not -Throw
        }

        It 'produces separate Git, storage and local delivery reports for a mixed project' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{
                schemaVersion = 1
                components = @(
                    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/cf' },
                    [ordered]@{ componentId = 'team/ui'; kind = 'onec-extension'; sourceProvider = 'git'; path = 'src/расширение'; repositoryPath = 'внешний репозиторий' },
                    [ordered]@{ componentId = 'broken'; kind = 'service'; sourceProvider = 'git'; path = 'services/broken'; repositoryPath = 'пустой репозиторий' },
                    [ordered]@{ componentId = 'service'; kind = 'service'; sourceProvider = 'local'; path = 'services/one' }
                )
            })
            $repo = Join-Path $Root 'внешний репозиторий'
            $gitHead = New-ComponentGitRepository -Path $repo -Files @('src/расширение/Configuration.xml')
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'пустой репозиторий') | Out-Null
            & git -C (Join-Path $Root 'пустой репозиторий') init --quiet
            [IO.File]::WriteAllText((Join-Path $Root '.gitignore'), "внешний репозиторий/`nпустой репозиторий/`n.agent-1c/dev-branches/`n.agent-1c/runtime/`n", [Text.UTF8Encoding]::new($false))
            $projectHead = New-ComponentGitRepository -Path $Root -Files @('src/cf/Configuration.xml')
            & git -C $Root checkout --quiet -b itldev/mixed

            function ConvertFrom-ReportProbe {
                param([object]$Result)
                $Result.exitCode | Should -Be 0 -Because $Result.combinedText
                $text = [string]$Result.combinedText
                return ($text.Substring($text.IndexOf('{'), $text.LastIndexOf('}') - $text.IndexOf('{') + 1) | ConvertFrom-Json)
            }

            # No branch state yet: only the storage part is unavailable.
            $report = ConvertFrom-ReportProbe (Invoke-Agent1cEntrypointProbe -ProbeId 'component-delivery-report-without-state' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-delivery-report')
            @($report.components.componentId) | Should -Be @('main', 'team/ui', 'broken', 'service')
            @($report.components.status) | Should -Be @('unavailable', 'not-prepared', 'unavailable', 'no-delivery-route')

            New-Item -ItemType Directory -Force -Path (Join-Path $Root '.agent-1c/dev-branches') | Out-Null
            $state = [ordered]@{
                devBranchName = 'mixed'; devBranch = 'itldev/mixed'; devBranchKind = 'configuration'
                repositoryTransfer = [ordered]@{ stage = 'committed'; mode = 'review'; baseVersion = 6; committedVersion = 7; head = $projectHead; objects = @('Справочник.Товары'); nextAction = 'update-master' }
            }
            [IO.File]::WriteAllText((Join-Path $Root '.agent-1c/dev-branches/mixed.json'), ($state | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            (New-ItlComponentGitDeliveryReceipt -ComponentId 'team/ui').receiptPath | Should -BeLike '*team%2Fui.json'

            $report = ConvertFrom-ReportProbe (Invoke-Agent1cEntrypointProbe -ProbeId 'component-delivery-report' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-delivery-report')
            $storage = $report.components[0]
            $storage.status | Should -Be 'committed'
            $storage.nextAction | Should -Be 'update-master'
            $storage.storage.committedVersion | Should -Be 7
            $storage.storage.sourceIsCurrentHead | Should -BeTrue
            @($storage.storage.objects) | Should -Be @('Справочник.Товары')
            $storage.PSObject.Properties['git'] | Should -BeNullOrEmpty
            $git = $report.components[1]
            $git.status | Should -Be 'prepared'
            $git.git.preparedCommit | Should -Be $gitHead
            $git.git.publication.status | Should -Be 'not-published'
            $git.nextAction | Should -BeLike '*component-pin -ComponentId team/ui*'
            $git.PSObject.Properties['storage'] | Should -BeNullOrEmpty

            Set-ItlComponentCommitPin -ComponentId 'team/ui' | Out-Null
            $single = ConvertFrom-ReportProbe (Invoke-Agent1cEntrypointProbe -ProbeId 'component-delivery-report-single' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-delivery-report' -Arguments @{ ComponentId = 'team/ui' })
            @($single.components).Count | Should -Be 1
            $single.components[0].nextAction | Should -BeNullOrEmpty
            [IO.File]::WriteAllText((Join-Path $repo 'src/расширение/Configuration.xml'), 'second')
            (Get-ItlComponentDeliveryReport -ComponentId 'team/ui').components[0].status | Should -Be 'blocked'
            Save-ComponentGitCommit -Path $repo | Out-Null
            (Get-ItlComponentDeliveryReport -ComponentId 'team/ui').components[0].status | Should -Be 'stale'
        }

        It 'reports a legacy project without declared components' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; sourceUsesRepository = $true })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            function Read-DevBranchState { [pscustomobject]@{ devBranch = 'itldev/old'; devBranchKind = 'configuration' } }
            function Get-CurrentCommit { 'a' * 40 }
            $report = Get-ItlComponentDeliveryReport
            @($report.components).Count | Should -Be 1
            $report.components[0].componentId | Should -Be 'onec-main'
            $report.components[0].status | Should -Be 'not-started'
            $report.components[0].storage.sourceIsCurrentHead | Should -BeFalse
        }

        It 'reads component state without waiting for the lifecycle lock' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1 })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            foreach ($action in @('list-components', 'component-delivery-plan', 'component-delivery-report')) {
                Test-Agent1cActionRequiresLifecycleLock -RequestedAction $action | Should -BeFalse
            }
            foreach ($action in @('component-delivery-prepare', 'component-pin')) {
                Test-Agent1cActionRequiresLifecycleLock -RequestedAction $action | Should -BeTrue
            }
        }
    }

    It 'prepares a scoped delivery plan without entering a storage command' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'git-part'; kind = 'service'; sourceProvider = 'git'; path = 'services/git'; repository = 'http://gitlab/git.git' },
                [ordered]@{ componentId = 'storage-part'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/storage'; repositoryPath = 'C:\repo'; sourceInfoBasePath = 'C:\bases\source' },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $gitPlan = Get-ItlComponentDeliveryPlan -ComponentId 'git-part'
        $gitPlan.status | Should -Be 'unavailable'
        $gitPlan.sourceIdentityStatus | Should -Be 'repository-not-local'
        $gitPlan.storageTransferAllowed | Should -BeFalse
        (Get-ItlComponentDeliveryPlan -ComponentId 'local-part').sourceIdentityStatus | Should -Be 'local-unpinned'
        (Get-ItlComponentDeliveryPlan -ComponentId 'storage-part').sourceIdentityStatus | Should -Be 'storage-context'
    }

    It 'exposes the delivery plan as a read-only CLI action' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            exportPath = 'src/cf'
            sourceUsesRepository = $false
        })
        $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-delivery-plan' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-delivery-plan'
        $probe.exitCode | Should -Be 0
        $probe.combinedText | Should -Match 'local-unpinned'
    }

    It 'writes an exact Git delivery receipt only for committed component source' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{ componentId = 'git-part'; kind = 'service'; sourceProvider = 'git'; path = 'services/сервис один'; repositoryPath = 'внешний репозиторий' })
        })
        $repo = Join-Path $Root 'внешний репозиторий'
        $head = New-ComponentGitRepository -Path $repo -Files @('services/сервис один/app.py', 'other/readme.txt')
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        # Changes outside the component do not affect its identity.
        [IO.File]::WriteAllText((Join-Path $repo 'other/readme.txt'), 'changed')
        $receipt = New-ItlComponentGitDeliveryReceipt -ComponentId 'git-part'
        $receipt.commit | Should -Be $head
        $receipt.sourceIdentityStatus | Should -Be 'exact'
        $receipt.repositoryOwner | Should -Be 'external'
        $receipt.pinStatus | Should -Be 'unpinned'
        $receipt.storageTransferAllowed | Should -BeFalse
        $receipt.receiptSha256 | Should -Match '^[0-9a-f]{64}$'
        $receipt.receiptPath | Should -BeLike '*\.agent-1c\runtime\component-delivery\git-part.json'
        ([IO.File]::ReadAllText($receipt.receiptPath) | ConvertFrom-Json).scopePaths | Should -Be @('services/сервис один')

        $untracked = Join-Path $repo 'services/сервис один/новый.py'
        [IO.File]::WriteAllText($untracked, 'new')
        { New-ItlComponentGitDeliveryReceipt -ComponentId 'git-part' } | Should -Throw '*ITL_COMPONENT_GIT_SOURCE_MODIFIED*'
        { Set-ItlComponentCommitPin -ComponentId 'git-part' } | Should -Throw '*ITL_COMPONENT_GIT_SOURCE_MODIFIED*'

        # The reported continuation completes the original task.
        $next = Save-ComponentGitCommit -Path $repo
        (New-ItlComponentGitDeliveryReceipt -ComponentId 'git-part').commit | Should -Be $next
    }

    It 'never uses the project commit for a remote-only component' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{ componentId = 'remote'; kind = 'service'; sourceProvider = 'git'; path = 'service'; repository = 'https://gitlab.example/remote.git'; commit = 'c' * 40 })
        })
        $null = New-ComponentGitRepository -Path $Root -Files @('service/app.py')
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        (Get-ItlComponentDeliveryPlan -ComponentId 'remote').commit | Should -BeNullOrEmpty
        { New-ItlComponentGitDeliveryReceipt -ComponentId 'remote' } | Should -Throw '*ITL_COMPONENT_GIT_SOURCE_UNAVAILABLE*'
        $entry = @((Get-ItlProjectComponentManifest -RequirePinnedGit 3>$null).components)[0]
        $entry.commit | Should -Be ('c' * 40)
        $entry.sourceIdentityStatus | Should -Be 'pinned-unverified'
        $entry.repository | Should -Be 'https://gitlab.example/remote.git'
    }

    It 'rejects a moving ref or short commit id even when the repository is unavailable: <Ref>' -ForEach @(
        @{ Ref = 'main' }, @{ Ref = 'v1.0' }, @{ Ref = 'abcdef1' }
    ) {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{ componentId = 'remote'; kind = 'service'; sourceProvider = 'git'; path = 'service'; repository = 'https://gitlab.example/remote.git'; commit = $Ref })
        })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectComponentManifest -RequirePinnedGit } | Should -Throw '*ITL_COMPONENT_MANIFEST_MOVING_REF*'
    }

    It 'records the exact external commit through component-pin and preserves the rest of project.json' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            exportPath = 'src/cf'
            nested = [ordered]@{ a = [ordered]@{ b = [ordered]@{ c = [ordered]@{ d = [ordered]@{ e = [ordered]@{ f = [ordered]@{ g = @('один') } } } } } } }
            components = @(
                [ordered]@{ componentId = 'git-part'; displayName = 'Сервис'; kind = 'service'; sourceProvider = 'git'; path = 'services/git'; repositoryPath = 'внешний репозиторий'; custom = @('x') },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        })
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $repo = Join-Path $Root 'внешний репозиторий'
        $first = New-ComponentGitRepository -Path $repo -Files @('services/git/app.py')
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectComponentManifest -RequirePinnedGit } | Should -Throw '*ITL_COMPONENT_MANIFEST_UNPINNED*component-pin*'

        $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-pin' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-pin' -Arguments @{ ComponentId = 'git-part' }
        $probe.exitCode | Should -Be 0 -Because $probe.combinedText
        $saved = [IO.File]::ReadAllText($configPath) | ConvertFrom-Json
        $saved.components[0].commit | Should -Be $first
        $saved.components[0].displayName | Should -Be 'Сервис'
        @($saved.components[0].custom) | Should -Be @('x')
        $saved.components[1].PSObject.Properties['commit'] | Should -BeNullOrEmpty
        @($saved.nested.a.b.c.d.e.f.g) | Should -Be @('один')
        $saved.exportPath | Should -Be 'src/cf'

        Read-ProjectConfig
        $manifest = Get-ItlProjectComponentManifest -RequirePinnedGit
        @($manifest.components).Count | Should -Be 2
        $manifest.components[0].commit | Should -Be $first
        $manifest.components[0].sourceIdentityStatus | Should -Be 'exact'
        $manifest.components[1].sourceIdentityStatus | Should -Be 'not-required'

        $before = [IO.File]::ReadAllBytes($configPath)
        (Set-ItlComponentCommitPin -ComponentId 'git-part').changed | Should -BeFalse
        [IO.File]::ReadAllBytes($configPath) | Should -Be $before

        [IO.File]::WriteAllText((Join-Path $repo 'services/git/app.py'), 'second')
        $modified = @((Get-ItlProjectComponentManifest -RequirePinnedGit 3>$null).components)[0]
        $modified.commit | Should -Be $first
        $modified.sourceIdentityStatus | Should -Be 'modified'
        $second = Save-ComponentGitCommit -Path $repo
        { Get-ItlProjectComponentManifest -RequirePinnedGit } | Should -Throw '*ITL_COMPONENT_GIT_COMMIT_MISMATCH*component-pin*'
        $pin = Set-ItlComponentCommitPin -ComponentId 'git-part'
        $pin.previousCommit | Should -Be $first
        $pin.commit | Should -Be $second
        (Get-ItlProjectComponentManifest -RequirePinnedGit).components[0].commit | Should -Be $second
    }

    It 'identifies a component inside the project repository by the project commit' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'mono'; kind = 'web'; sourceProvider = 'git'; path = 'web/planner' },
                [ordered]@{ componentId = 'missing'; kind = 'web'; sourceProvider = 'git'; path = 'web/missing' },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        })
        $head = New-ComponentGitRepository -Path $Root -Files @('web/planner/app.js')
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $manifest = Get-ItlProjectComponentManifest -RequirePinnedGit 3>$null
        $manifest.components[0].commit | Should -Be $head
        $manifest.components[0].sourceIdentityStatus | Should -Be 'exact'
        $manifest.components[1].sourceIdentityStatus | Should -Be 'path-not-in-commit'
        { New-ItlComponentGitDeliveryReceipt -ComponentId 'missing' } | Should -Throw '*ITL_COMPONENT_GIT_PATH_NOT_COMMITTED*'
        { Set-ItlComponentCommitPin -ComponentId 'mono' } | Should -Throw '*ITL_COMPONENT_PIN_PROJECT_OWNED*'
        { Set-ItlComponentCommitPin -ComponentId 'local-part' } | Should -Throw '*ITL_COMPONENT_PIN_PROVIDER*'
    }

    Context 'explicit push and merge request' {
        BeforeEach {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{
                schemaVersion = 1
                components = @(
                    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'local'; path = 'src/cf' },
                    [ordered]@{ componentId = 'service'; kind = 'service'; sourceProvider = 'git'; path = 'src'; repositoryPath = 'внешний репозиторий' }
                )
            })
            $repo = Join-Path $Root 'внешний репозиторий'
            $bare = Join-Path $Root 'удалённый сервер.git'
            $first = New-ComponentGitRepository -Path $repo -Files @('src/app.txt')
            & git init --quiet --bare $bare
            & git -C $repo remote add origin $bare
            & git -C $repo push --quiet origin "${first}:refs/heads/master" 2>&1 | Out-Null
            & git -C $repo checkout --quiet -b 'feature/задача-1'
            [IO.File]::WriteAllText((Join-Path $repo 'src/app.txt'), 'second')
            $commit = Save-ComponentGitCommit -Path $repo
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            function Get-RemoteHead { param([string]$Branch) ([string](& git -C $bare for-each-ref "--format=%(objectname)" "refs/heads/$Branch" | Out-String)).Trim() }
        }

        It 'prepares and previews without a network and pushes only after consent' {
            { Publish-ItlComponentGitCommit -ComponentId service } | Should -Throw 'ITL_COMPONENT_NOT_PREPARED*component-delivery-prepare*'
            Rename-Item -LiteralPath $bare -NewName 'недоступен.git'
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            $preview = Publish-ItlComponentGitCommit -ComponentId service
            $preview.status | Should -Be 'authorization-required'
            $preview.commit | Should -Be $commit
            $preview.branch | Should -Be 'feature/задача-1'
            { Publish-ItlComponentGitCommit -ComponentId service -Confirmed } | Should -Throw 'ITL_COMPONENT_REMOTE_UNAVAILABLE*'
            (Get-ItlComponentDeliveryReport -ComponentId service).components[0].git.preparedCommit | Should -Be $commit

            Rename-Item -LiteralPath (Join-Path $Root 'недоступен.git') -NewName 'удалённый сервер.git'
            Get-RemoteHead 'feature/задача-1' | Should -BeNullOrEmpty
            $done = Publish-ItlComponentGitCommit -ComponentId service -Confirmed
            $done.pushed | Should -BeTrue
            Get-RemoteHead 'feature/задача-1' | Should -Be $commit
            $reported = (Get-ItlComponentDeliveryReport -ComponentId service).components[0].git.publication
            $reported.status | Should -Be 'published'
            $reported.commit | Should -Be $commit
            # Preparing the same commit again keeps the proof; a new commit does not inherit it.
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            (Get-ItlComponentDeliveryReport -ComponentId service).components[0].git.publication.status | Should -Be 'published'
            [IO.File]::WriteAllText((Join-Path $repo 'src/app.txt'), 'third')
            Save-ComponentGitCommit -Path $repo | Out-Null
            (Get-ItlComponentDeliveryReport -ComponentId service).components[0].git.publication.status | Should -Be 'not-published'
        }

        It 'continues an interrupted push without another push or commit' {
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            # The remote received the commit, but the caller never saw the answer.
            & git -C $repo push --quiet origin "${commit}:refs/heads/feature/задача-1" 2>&1 | Out-Null
            $before = ([string](& git -C $repo rev-list --count --all)).Trim()
            $again = Publish-ItlComponentGitCommit -ComponentId service -Confirmed
            $again.status | Should -Be 'published'
            $again.pushed | Should -BeFalse
            ([string](& git -C $repo rev-list --count --all)).Trim() | Should -Be $before
            Get-RemoteHead 'feature/задача-1' | Should -Be $commit
        }

        It 'preserves foreign remote commits and continues after a merge' {
            $other = Join-Path $Root 'чужая копия'
            & git clone --quiet --branch master $bare $other 2>&1 | Out-Null
            & git -C $other config user.email other@example.com
            & git -C $other config user.name Other
            [IO.File]::WriteAllText((Join-Path $other 'other.txt'), 'other')
            $foreign = Save-ComponentGitCommit -Path $other
            & git -C $other push --quiet origin 'HEAD:refs/heads/feature/задача-1' 2>&1 | Out-Null
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            { Publish-ItlComponentGitCommit -ComponentId service -Confirmed } | Should -Throw 'ITL_COMPONENT_PUSH_DIVERGED*'
            Get-RemoteHead 'feature/задача-1' | Should -Be $foreign

            & git -C $repo merge --quiet --no-edit $foreign 2>&1 | Out-Null
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            $done = Publish-ItlComponentGitCommit -ComponentId service -Confirmed
            $done.pushed | Should -BeTrue
            Get-RemoteHead 'feature/задача-1' | Should -Be $done.commit
        }

        It 'requires an explicit target on the main branch and reports a rejected push' {
            & git -C $repo checkout --quiet -B master 2>&1 | Out-Null
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            { Publish-ItlComponentGitCommit -ComponentId service } | Should -Throw 'ITL_COMPONENT_REMOTE_BRANCH_REQUIRED*-ComponentRemoteBranch*'
            { Publish-ItlComponentGitCommit -ComponentId service -Remote 'http://foreign/repo.git' -RemoteBranch task } | Should -Throw 'ITL_COMPONENT_REMOTE_NOT_CONFIGURED*'
            { Publish-ItlComponentGitCommit -ComponentId service -RemoteBranch 'bad..name' } | Should -Throw 'ITL_COMPONENT_REMOTE_BRANCH_INVALID*'
            { Publish-ItlComponentGitCommit -ComponentId main } | Should -Throw 'ITL_COMPONENT_DELIVERY_PROVIDER*'
            $hook = Join-Path $bare 'hooks/pre-receive'
            [IO.File]::WriteAllText($hook, "#!/bin/sh`necho 'rejected by policy' >&2`nexit 1`n")
            { Publish-ItlComponentGitCommit -ComponentId service -RemoteBranch task -Confirmed } | Should -Throw 'ITL_COMPONENT_PUSH_FAILED*rejected by policy*repeat the same command*'
            Remove-Item -LiteralPath $hook
            (Publish-ItlComponentGitCommit -ComponentId service -RemoteBranch task -Confirmed).pushed | Should -BeTrue
            Get-RemoteHead 'master' | Should -Be $first
        }

        It 'requests a merge request with the push and names the manual route when the server cannot create it' {
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            $manual = Publish-ItlComponentGitCommit -ComponentId service -MergeRequestTarget master -Confirmed
            $manual.pushed | Should -BeTrue
            $manual.mergeRequest.status | Should -Be 'manual'
            $manual.nextAction | Should -BeLike '*published*create it*'

            & git -C $bare config receive.advertisePushOptions true
            $hook = Join-Path $bare 'hooks/post-receive'
            [IO.File]::WriteAllText($hook, "#!/bin/sh`necho `"`$GIT_PUSH_OPTION_0 `$GIT_PUSH_OPTION_1`" > push-options`necho 'View merge request: https://gitlab.example/team/app/-/merge_requests/7' >&2`n")
            $open = Publish-ItlComponentGitCommit -ComponentId service -RemoteBranch second -MergeRequestTarget master -Confirmed
            $open.mergeRequest.status | Should -Be 'open'
            $open.mergeRequest.url | Should -Be 'https://gitlab.example/team/app/-/merge_requests/7'
            ([IO.File]::ReadAllText((Join-Path $bare 'push-options'))).Trim() | Should -Be 'merge_request.create merge_request.target=master'
            # Repeating the command keeps the known merge request.
            $repeat = Publish-ItlComponentGitCommit -ComponentId service -RemoteBranch second -MergeRequestTarget master -Confirmed
            $repeat.pushed | Should -BeFalse
            $repeat.mergeRequest.url | Should -Be $open.mergeRequest.url
        }

        It 'never exposes credentials and builds the merge request address: <Url>' -ForEach @(
            @{ Url = 'https://user:secret@gitlab.example/team/app.git'; Expected = 'https://gitlab.example/team/app/-/merge_requests/new?*' }
            @{ Url = 'git@gitlab.example:team/app.git'; Expected = 'https://gitlab.example/team/app/-/merge_requests/new?*' }
            @{ Url = 'ssh://git@gitlab.example:2222/team/app.git'; Expected = 'https://gitlab.example/team/app/-/merge_requests/new?*' }
            @{ Url = 'C:\repo\app.git'; Expected = '' }
        ) {
            $address = Get-ItlComponentMergeRequestUrl -RemoteUrl $Url -SourceBranch 'feature/один' -TargetBranch master
            $address | Should -BeLike $Expected
            $address | Should -Not -Match 'secret'
            & git -C $repo remote set-url origin $Url
            New-ItlComponentGitDeliveryReceipt -ComponentId service | Out-Null
            (Publish-ItlComponentGitCommit -ComponentId service | ConvertTo-Json -Depth 8) | Should -Not -Match 'secret'
        }
    }

    It 'builds a legacy manifest without a Git requirement or a project change' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; exportPath = 'src/cf'; sourceUsesRepository = $true })
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $before = [IO.File]::ReadAllBytes($configPath)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $manifest = Get-ItlProjectComponentManifest -RequirePinnedGit
        @($manifest.components).Count | Should -Be 1
        $manifest.components[0].componentId | Should -Be 'onec-main'
        $manifest.components[0].sourceIdentityStatus | Should -Be 'not-required'
        { Set-ItlComponentCommitPin } | Should -Throw '*ITL_COMPONENT_PIN_PROVIDER*'
        [IO.File]::ReadAllBytes($configPath) | Should -Be $before
    }

    It 'exposes the normalized inventory through the read-only list-components action' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            exportPath = 'src/cf'
            sourceUsesRepository = $false
        })
        $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-list' -HelperPath $HelperPath -ProjectRoot $Root -Action 'list-components'
        $probe.exitCode | Should -Be 0
        $probe.combinedText | Should -Match 'onec-main'
        $probe.combinedText | Should -Match 'legacyNormalized'
    }

    Context 'component-set' {
        BeforeAll {
            function Set-ComponentRequest {
                param([string]$Json, [switch]$Preview)
                [IO.File]::WriteAllText((Join-Path $Root 'запрос компонентов.json'), $Json, [Text.UTF8Encoding]::new($false))
                return Set-ItlProjectComponentDeclarations -Path 'запрос компонентов.json' -Preview:$Preview
            }
        }

        It 'keeps the existing configuration when the first component is added' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; exportPath = 'src/cf'; extensionsPath = 'src/cfe'; sourceUsesRepository = $true; custom = 'Значение' })
            foreach ($folder in @('src/cf', 'src/cfe/Общее', 'src/cfe/Обмен')) { New-Item -ItemType Directory -Force -Path (Join-Path $Root $folder) | Out-Null }
            $configPath = Join-Path $Root '.agent-1c/project.json'
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            . Import-ItlProductProject
            Mock Read-ItlLocalProductCatalog { $null }
            $before = [IO.File]::ReadAllBytes($configPath)
            $json = '{ "components": [ { "componentId": "exchange", "kind": "onec-extension", "path": "src/cfe/Обмен" }, { "componentId": "api", "kind": "service", "path": "службы/api", "test": [ { "command": "python" } ] } ] }'

            $preview = Set-ComponentRequest -Json $json -Preview
            $preview.changed | Should -BeTrue
            $preview.written | Should -BeFalse
            @($preview.preparation | ForEach-Object { "$($_.componentId):$($_.code)" }) | Should -Be @('exchange:infobase-missing', 'api:sources-missing')
            [IO.File]::ReadAllBytes($configPath) | Should -Be $before
            @(Get-ItlProjectComponents)[0].legacy | Should -BeTrue

            (Set-ComponentRequest -Json $json).written | Should -BeTrue
            $components = @(Get-ItlProjectComponents)
            $components.componentId | Should -Be @('onec-main', 'exchange', 'api')
            $components[0].paths | Should -Be @('src/cf', 'src/cfe/Общее')
            $components[0].sourceProvider | Should -Be 'onec-storage'
            Get-SourceUsesRepository | Should -BeTrue
            ([IO.File]::ReadAllText($configPath) | ConvertFrom-Json).custom | Should -Be 'Значение'

            $saved = [IO.File]::ReadAllBytes($configPath)
            (Set-ComponentRequest -Json $json).changed | Should -BeFalse
            [IO.File]::ReadAllBytes($configPath) | Should -Be $saved
        }

        It 'removes only the description of a component nobody needs' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; components = @(
                [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }
                [ordered]@{ componentId = 'core'; kind = 'service'; path = 'ядро' }
                [ordered]@{ componentId = 'page'; kind = 'web'; path = 'web'; dependencies = @('core') }) })
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'ядро') | Out-Null
            $configPath = Join-Path $Root '.agent-1c/project.json'
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            . Import-ItlProductProject
            Mock Read-ItlLocalProductCatalog { $null }
            $before = [IO.File]::ReadAllBytes($configPath)
            foreach ($wrong in @(@('["core"]', 'ITL_COMPONENT_IN_USE*page'), @('["main"]', 'ITL_COMPONENT_REMOVE_MAIN'), @('["none"]', 'ITL_COMPONENT_NOT_FOUND'))) {
                { Set-ComponentRequest -Json "{ `"remove`": $($wrong[0]) }" } | Should -Throw "*$($wrong[1])*" -Because $wrong[0]
            }
            { Set-ComponentRequest -Json '{ "components": [ { "componentId": "page", "version": "2" } ], "remove": ["page"] }' } | Should -Throw '*ITL_COMPONENT_REMOVE_CONFLICT*'
            @((Set-ComponentRequest -Json '{ "remove": ["page"] }' -Preview).changes | ForEach-Object { "$($_.componentId):$($_.change)" }) | Should -Be @('page:removed')
            [IO.File]::ReadAllBytes($configPath) | Should -Be $before

            (Set-ComponentRequest -Json '{ "components": [ { "componentId": "main", "version": "5" } ], "remove": ["page", "core"] }').written | Should -BeTrue
            @(Get-ItlProjectComponents).componentId | Should -Be @('main')
            Join-Path $Root 'ядро' | Should -Exist
        }

        It 'changes only the named fields and removes a field given as null' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; components = @(
                [ordered]@{ id = 'main'; kind = 'configuration'; root = 'src/cf' }
                [ordered]@{ componentId = 'page'; kind = 'web'; path = 'web'; displayName = 'Страница'; version = '1' }) })
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            . Import-ItlProductProject
            Mock Read-ItlLocalProductCatalog { [pscustomobject]@{ catalog = @{ projects = @(@{ projectId = 'five'; productId = 'pm5' }) } } }
            $result = Set-ComponentRequest -Json '{ "components": [ { "componentId": "page", "path": "страницы", "version": null, "catalogMode": "local" }, { "componentId": "main", "productProject": { "projectId": "five" } } ] }'
            $result.registryCheck | Should -Be 'verified'
            @($result.products | ForEach-Object { "$($_.componentId)=$($_.productId)" }) | Should -Be @('main=pm5', 'page=')
            $page = Resolve-ItlProjectComponent -ComponentId 'page'
            $page.paths | Should -Be @('страницы')
            $page.displayName | Should -Be 'Страница'
            $page.version | Should -BeNullOrEmpty
            { Set-ComponentRequest -Json '{ "components": [ { "componentId": "main", "productProject": { "projectId": "five", "productId": "pm4" } } ] }' } | Should -Throw '*ITL_COMPONENT_PRODUCT*pm5*'
        }

        It 'rejects <Case> before writing' -ForEach @(
            @{ Case = 'overlapping sources'; Json = '{ "components": [ { "componentId": "part", "kind": "web", "path": "web/part" } ] }'; Expected = 'ITL_COMPONENT_AMBIGUOUS' }
            @{ Case = 'an unknown field'; Json = '{ "components": [ { "componentId": "page", "password": "x" } ] }'; Expected = 'ITL_COMPONENT_FIELD_UNKNOWN' }
            @{ Case = 'a missing dependency'; Json = '{ "components": [ { "componentId": "page", "dependencies": ["нет"] } ] }'; Expected = 'ITL_COMPONENT_NOT_FOUND' }
            @{ Case = 'a dependency cycle'; Json = '{ "components": [ { "componentId": "page", "dependencies": ["main"] }, { "componentId": "main", "dependencies": ["page"] } ] }'; Expected = 'ITL_COMPONENT_DEPENDENCY_CYCLE' }
            @{ Case = 'a direct provider change'; Json = '{ "components": [ { "componentId": "page", "sourceProvider": "git" } ] }'; Expected = 'ITL_COMPONENT_FIELD_OWNED*component-provider-transition' }
            @{ Case = 'a path outside the project'; Json = '{ "components": [ { "componentId": "out", "kind": "web", "path": "../web" } ] }'; Expected = 'ITL_COMPONENT_ROOT' }
            @{ Case = 'an unpublished registry project'; Json = '{ "components": [ { "componentId": "page", "productProject": { "projectId": "none" } } ] }'; Expected = 'ITL_COMPONENT_PRODUCT*CatalogAction list' }
        ) {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; components = @(
                [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }
                [ordered]@{ componentId = 'page'; kind = 'web'; path = 'web' }) })
            $configPath = Join-Path $Root '.agent-1c/project.json'
            $before = [IO.File]::ReadAllBytes($configPath)
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            . Import-ItlProductProject
            Mock Read-ItlLocalProductCatalog { [pscustomobject]@{ catalog = @{ projects = @() } } }
            { Set-ComponentRequest -Json $Json } | Should -Throw "*$Expected*"
            [IO.File]::ReadAllBytes($configPath) | Should -Be $before
            @(Get-ItlProjectComponents).Count | Should -Be 2
        }

        It 'works through the public action with a path that has spaces and Cyrillic letters' {
            $Root = New-ComponentProjectFixture -Config ([ordered]@{ schemaVersion = 1; exportPath = 'src/cf'; productProject = [ordered]@{ schemaVersion = 1; requiredCapability = 'product-project-registry-v1'; projectId = 'five'; productId = 'pm5' } })
            $request = Join-Path $Root 'новый компонент.json'
            [IO.File]::WriteAllText($request, '{ "components": [ { "componentId": "page", "kind": "web", "path": "веб страница" } ] }', [Text.UTF8Encoding]::new($false))
            $probe = Invoke-Agent1cEntrypointProbe -ProbeId 'component-set' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-set' -Arguments @{ ProjectComponentsPath = $request }
            $probe.exitCode | Should -Be 0 -Because $probe.combinedText
            $saved = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | ConvertFrom-Json
            $saved.components.componentId | Should -Be @('onec-main', 'page')
            $saved.components[1].path | Should -Be 'веб страница'
        }
    }
}
