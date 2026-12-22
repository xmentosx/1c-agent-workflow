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

    It 'routes storage commands only to onec-storage components' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'storage-part'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/storage' },
                [ordered]@{ componentId = 'git-part'; kind = 'service'; sourceProvider = 'git'; path = 'services/git'; repository = 'https://gitlab.example/git.git'; commit = 'a' * 40 },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig

        $storage = Get-ItlComponentDeliveryRoute -ComponentId 'storage-part'
        $storage.route | Should -Be 'storage'
        $storage.storageCommandsAllowed | Should -BeTrue
        (Get-ItlComponentDeliveryRoute -ComponentId 'git-part').storageCommandsAllowed | Should -BeFalse
        (Get-ItlComponentDeliveryRoute -ComponentId 'local-part').storageCommandsAllowed | Should -BeFalse
        { Get-ItlComponentDeliveryRoute } | Should -Throw '*ITL_COMPONENT_SELECTION_REQUIRED*'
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
}
