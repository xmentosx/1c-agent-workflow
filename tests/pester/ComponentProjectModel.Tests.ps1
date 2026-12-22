Describe 'ITL component project model' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath

        function New-ComponentProjectFixture {
            param([hashtable]$Config)
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl-component-model-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
            $json = $Config | ConvertTo-Json -Depth 20
            [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), $json + "`n", [Text.UTF8Encoding]::new($false))
            return $root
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

    It 'writes an exact Git delivery receipt only for a locally identified Git component' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{
                componentId = 'git-part'
                kind = 'service'
                sourceProvider = 'git'
                path = 'services/git'
                repositoryPath = 'repo'
                commit = 'a' * 40
            })
        })
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'repo/.git') | Out-Null
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        Mock Get-GitOutputAt { return ('a' * 40) }

        $receipt = New-ItlComponentGitDeliveryReceipt -ComponentId 'git-part'
        $receipt.status | Should -Be 'prepared'
        $receipt.sourceIdentityStatus | Should -Be 'exact'
        $receipt.storageTransferAllowed | Should -BeFalse
        Test-Path -LiteralPath $receipt.receiptPath | Should -BeTrue
        $receipt.receiptSha256 | Should -Match '^[0-9a-f]{64}$'
    }

    It 'builds a project manifest from exact component commits and rejects an unpinned Git ref' {
        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @(
                [ordered]@{ componentId = 'git-part'; kind = 'service'; sourceProvider = 'git'; path = 'services/git'; repositoryPath = 'repo'; commit = 'a' * 40 },
                [ordered]@{ componentId = 'local-part'; kind = 'web'; sourceProvider = 'local'; path = 'web/local' }
            )
        })
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'repo/.git') | Out-Null
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        Mock Get-GitOutputAt { return ('a' * 40) }

        $manifest = Get-ItlProjectComponentManifest -RequirePinnedGit
        @($manifest.components).Count | Should -Be 2
        $manifest.components[0].commit | Should -Be ('a' * 40)
        $manifest.components[0].sourceIdentityStatus | Should -Be 'exact'
        $manifest.components[1].provider | Should -Be 'local'

        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{ componentId = 'moving'; kind = 'service'; sourceProvider = 'git'; path = 'service'; repositoryPath = 'repo' })
        })
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'repo/.git') | Out-Null
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        Mock Get-GitOutputAt { return ('b' * 40) }
        { Get-ItlProjectComponentManifest -RequirePinnedGit } | Should -Throw '*ITL_COMPONENT_MANIFEST_UNPINNED*'

        $Root = New-ComponentProjectFixture -Config ([ordered]@{
            schemaVersion = 1
            components = @([ordered]@{ componentId = 'remote'; kind = 'service'; sourceProvider = 'git'; path = 'service'; repository = 'https://gitlab.example/remote.git'; commit = 'c' * 40 })
        })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $remoteManifest = Get-ItlProjectComponentManifest -RequirePinnedGit
        $remoteManifest.components[0].commit | Should -Be ('c' * 40)
        $remoteManifest.components[0].sourceIdentityStatus | Should -Be 'pinned-unverified'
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
