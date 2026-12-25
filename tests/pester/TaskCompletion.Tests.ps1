Describe 'Completion rules of a project and approval settings' {
    BeforeAll {
        $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot (Join-Path $TestDrive 'helper-root') -Action help *> $null
        . (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
        . Import-ItlProductProject
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-completion.ps1')
        $ApprovalKeys = @('ITL_APPROVAL_DELIVERY', 'ITL_APPROVAL_KB', 'ITL_APPROVAL_MANTIS')
        $SavedEnvironment = @{}
        foreach ($name in $ApprovalKeys + 'VIBECODING1C_MCP_REGISTRY_PATH') { $SavedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

        function New-Layer { param([string]$Source, [object]$Rules, [switch]$SkipUnknown) ConvertTo-ItlCompletionLayer -Value $Rules -Source $Source -SkipUnknown:$SkipUnknown }
        function New-CompletionCatalog {
            return [ordered]@{
                schemaVersion = 1
                products = @(
                    [ordered]@{ productId = 'pm5'; name = 'PM5'; links = @{ mantis = @{ instanceId = 'mantis'; projectIds = @(609) } }
                        completion = [ordered]@{ kbUser = @{ bookId = 26; contentsPageId = 248; rulesPageId = 695 }; kbTech = @{ bookId = 82 } } },
                    [ordered]@{ productId = 'pm4'; name = 'PM4'; links = @{ mantis = @{ instanceId = 'mantis'; projectIds = @(609) } } },
                    [ordered]@{ productId = 'plain'; name = 'Без Mantis' })
                projects = @(
                    [ordered]@{ projectId = 'pm5-dev'; productId = 'pm5'; name = 'Разработка PM5'; completion = @{ extra = @(@{ id = 'demo-base'; text = 'Обновить демобазу' }) } },
                    [ordered]@{ projectId = 'pm4-dev'; productId = 'pm4'; name = 'Разработка PM4' },
                    [ordered]@{ projectId = 'plain-dev'; productId = 'plain'; name = 'Проект без Mantis' })
                profiles = @()
                sources = @()
                instances = @([ordered]@{ instanceId = 'mantis'; type = 'mantis'; url = 'https://example.test/mantis' })
            }
        }
        function Publish-CompletionCatalog {
            param([string]$Root, [object]$Catalog)
            [void][IO.Directory]::CreateDirectory((Join-Path $Root 'catalog'))
            foreach ($pair in @(@('registry.json', @{ schemaVersion = 2; hosts = @() }), @('catalog/catalog.json', $Catalog), @('catalog/product-relations.json', @{ schemaVersion = 1; relations = @(); knowledgeAreas = @{} }))) {
                [IO.File]::WriteAllText((Join-Path $Root $pair[0]), (ConvertTo-Json -InputObject $pair[1] -Depth 100), [Text.UTF8Encoding]::new($false))
            }
            if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
                $null = Invoke-RepositoryGit $Root @('init', '-b', 'main')
                $null = Invoke-RepositoryGit $Root @('config', 'user.email', 'fixture@example.test')
                $null = Invoke-RepositoryGit $Root @('config', 'user.name', 'Fixture')
            }
            $null = Invoke-RepositoryGit $Root @('add', '.')
            $null = Invoke-RepositoryGit $Root @('commit', '-m', 'catalog')
        }
        function Set-CompletionProject {
            param([string]$ProjectId, [string]$ProductId, [string]$Completion = '')
            $config = [ordered]@{ schemaVersion = 1 }
            if ($ProjectId) { $config.productProject = [ordered]@{ schemaVersion = 1; requiredCapability = 'product-project-registry-v1'; projectId = $ProjectId; productId = $ProductId } }
            $script:Config = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            if ($Completion) { $script:Config | Add-Member -NotePropertyName completion -NotePropertyValue ($Completion | ConvertFrom-Json) }
        }
    }
    BeforeEach {
        foreach ($name in $ApprovalKeys) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
        $registry = Join-Path $TestDrive ('реестр проектов ' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        [Environment]::SetEnvironmentVariable('VIBECODING1C_MCP_REGISTRY_PATH', $registry, 'Process')
        Mock Read-ItlProductProjectSetting { @{} } -ParameterFilter { $Kind -eq 'selection' }
    }
    AfterAll {
        foreach ($name in $SavedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $SavedEnvironment[$name], 'Process') }
    }

    It 'takes the addresses of PM5 from the catalog and names the source of every value' {
        Publish-CompletionCatalog $registry (New-CompletionCatalog)
        Set-CompletionProject 'pm5-dev' 'pm5'
        $rules = Get-ItlTaskCompletionRules
        $rules.items.kbUser.mode | Should -BeExactly 'required'
        $rules.items.kbUser.bookId | Should -Be 26
        $rules.items.kbTech.bookId | Should -Be 82
        $rules.items.mantis.mode | Should -BeExactly 'required'
        $rules.items.help.mode | Should -BeExactly 'required'
        $rules.sources['kbUser.bookId'] | Should -BeExactly 'product'
        $rules.sources['kbUser.mode'] | Should -BeExactly 'product'
        $rules.sources['help.mode'] | Should -BeExactly 'workflow'
        $rules.extra.Count | Should -Be 1
        $rules.extra[0].text | Should -BeExactly 'Обновить демобазу'
        $rules.sources['extra.demo-base.text'] | Should -BeExactly 'project'
        $rules.projectId | Should -BeExactly 'pm5-dev'
        $rules.catalogRevision | Should -Match '^[0-9a-f]{40}$'
    }

    It 'requires Mantis only where the project has one and leaves the knowledge base off without a book' {
        Publish-CompletionCatalog $registry (New-CompletionCatalog)
        Set-CompletionProject 'pm4-dev' 'pm4'
        $pm4 = Get-ItlTaskCompletionRules
        $pm4.items.mantis.mode | Should -BeExactly 'required'
        $pm4.items.kbUser.mode | Should -BeExactly 'off'
        Set-CompletionProject 'plain-dev' 'plain'
        (Get-ItlTaskCompletionRules).items.mantis.mode | Should -BeExactly 'off'
        Set-CompletionProject 'plain-dev' 'plain' '{ "mantis": { "mode": "required" } }'
        (Get-ItlTaskCompletionRules).items.mantis.mode | Should -BeExactly 'required'
        Set-CompletionProject '' '' '{ "help": { "mode": "off" } }'
        $alone = Get-ItlTaskCompletionRules
        $alone.items.help.mode | Should -BeExactly 'off'
        $alone.items.comments.mode | Should -BeExactly 'required'
        $alone.items.mantis.mode | Should -BeExactly 'off'
    }

    It 'keeps a local field and receives the others when the catalog changes' {
        $catalog = New-CompletionCatalog
        Publish-CompletionCatalog $registry $catalog
        Set-CompletionProject 'pm5-dev' 'pm5' '{ "kbUser": { "bookId": 900 }, "kbTech": { "mode": "off" }, "extra": [ { "id": "demo-base", "mode": "off" }, { "id": "mail", "text": "Написать заказчику" } ] }'
        $before = Get-ItlTaskCompletionRules
        $catalog.products[0].completion.kbUser = @{ bookId = 27; contentsPageId = 300; rulesPageId = 695 }
        Publish-CompletionCatalog $registry $catalog
        $after = Get-ItlTaskCompletionRules
        $after.items.kbUser.bookId | Should -Be 900
        $after.sources['kbUser.bookId'] | Should -BeExactly 'local'
        $before.items.kbUser.contentsPageId | Should -Be 248
        $after.items.kbUser.contentsPageId | Should -Be 300
        $after.items.kbTech.mode | Should -BeExactly 'off'
        $after.rulesHash | Should -Not -BeExactly $before.rulesHash
        $book = @($after.overridden | Where-Object { $_.field -ceq 'kbUser.bookId' })
        $book.Count | Should -Be 1
        $book[0].local | Should -Be 900
        $book[0].catalog | Should -Be 27
        $book[0].catalogSource | Should -BeExactly 'product'
        @($after.overridden | ForEach-Object { $_.field }) | Should -Be @('kbUser.bookId', 'kbTech.mode', 'extra.demo-base.mode')
        ($after.extra | Where-Object { $_.id -ceq 'demo-base' }).mode | Should -BeExactly 'off'
        ($after.extra | Where-Object { $_.id -ceq 'mail' }).mode | Should -BeExactly 'required'
        Set-CompletionProject 'pm5-dev' 'pm5'
        $restored = Get-ItlTaskCompletionRules
        $restored.items.kbUser.bookId | Should -Be 27
        $restored.overridden.Count | Should -Be 0
    }

    It 'names the field and the source of a wrong rule' -ForEach @(
        @{ Json = '{ "help": { "mode": "maybe" } }'; Expected = '*local, completion.help.mode*maybe*' }
        @{ Json = '{ "kbUser": { "bookId": "26" } }'; Expected = '*local, completion.kbUser.bookId must be integer*' }
        @{ Json = '{ "kbUser": { "mode": "required" } }'; Expected = '*local, completion.kbUser.mode is required*completion.kbUser.bookId*' }
        @{ Json = '{ "delivery": { "message": "{номер}: {title}" } }'; Expected = '*completion.delivery.message has unknown placeholder {номер}*' }
        @{ Json = '{ "delivery": { "message": "one\ntwo" } }'; Expected = '*completion.delivery.message*' }
        @{ Json = '{ "halp": { "mode": "off" } }'; Expected = '*unknown field completion.halp*' }
        @{ Json = '{ "extra": [ { "id": "a", "text": "x" }, { "id": "a", "text": "y" } ] }'; Expected = "*completion.extra repeats id 'a'*" }
        @{ Json = '{ "extra": [ { "id": "a" } ] }'; Expected = "*completion.extra 'a' has no text*" }
        @{ Json = '{ "help": "off" }'; Expected = '*local, completion.help must be object*' }
        @{ Json = '"off"'; Expected = '*local, completion must be object*' }
    ) {
        Set-CompletionProject '' '' '{}'
        $script:Config.completion = ConvertFrom-Json $Json
        { Get-ItlTaskCompletionRules } | Should -Throw ('COMPLETION_RULES_INVALID:' + $Expected)
    }

    It 'does not let a wrong rule in the catalog break other work with the catalog' {
        $catalog = New-CompletionCatalog
        $catalog.products[0].completion.kbUser.bookId = 'двадцать шесть'
        Publish-CompletionCatalog $registry $catalog
        $snapshot = Read-ItlLocalProductCatalog
        (Resolve-ItlProductContext $snapshot pm5-dev).productId | Should -BeExactly 'pm5'
        Set-CompletionProject 'pm5-dev' 'pm5'
        { Get-ItlTaskCompletionRules } | Should -Throw 'COMPLETION_RULES_INVALID: product, completion.kbUser.bookId*'
        Set-CompletionProject 'pm4-dev' 'pm4'
        (Get-ItlTaskCompletionRules).items.mantis.mode | Should -BeExactly 'required'
    }

    It 'skips and reports catalog fields of a newer version but refuses to publish them' {
        $newer = @{ kbUser = @{ bookId = 26; language = 'ru' }; video = @{ mode = 'required' }; extra = @(@{ id = 'a'; text = 'x'; owner = 'y' }) }
        $rules = Resolve-ItlCompletionRules -Layers @(New-Layer 'product' $newer -SkipUnknown)
        $rules.items.kbUser.bookId | Should -Be 26
        @($rules.ignored | Sort-Object) | Should -Be @('product: completion.extra.owner', 'product: completion.kbUser.language', 'product: completion.video')
        $newer.kbUser.language | Should -BeExactly 'ru'
        { Assert-ItlCatalogRecordCompletion @{ productId = 'pm5'; completion = $newer } 'products' } | Should -Throw '*products, unknown field completion.*'
        { Assert-ItlCatalogRecordCompletion @{ productId = 'pm5' } 'products' } | Should -Not -Throw
    }

    It 'names the Mantis project for a new issue from the catalog' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-record.ps1')
        $catalog = New-CompletionCatalog
        $catalog.products[0].links.mantis.createRoutes = @{ bug = 609 }
        Publish-CompletionCatalog $registry $catalog
        Set-CompletionProject 'pm5-dev' 'pm5'
        (Get-ItlTaskMantisRoutes)['bug'] | Should -Be 609
        Set-CompletionProject 'plain-dev' 'plain'
        (Get-ItlTaskMantisRoutes).Count | Should -Be 0
        Set-CompletionProject '' ''
        (Get-ItlTaskMantisRoutes).Count | Should -Be 0
    }

    It 'stops instead of skipping items when the catalog copy is missing' {
        Set-CompletionProject 'pm5-dev' 'pm5'
        { Get-ItlTaskCompletionRules } | Should -Throw 'COMPLETION_RULES_CATALOG_UNAVAILABLE:*pm5-dev*Nothing was skipped*'
    }

    It 'does not change the identity of the MCP client settings' {
        $catalog = New-CompletionCatalog
        Publish-CompletionCatalog $registry $catalog
        $with = Resolve-ItlProductContext (Read-ItlLocalProductCatalog) pm5-dev
        $catalog.products[0].Remove('completion')
        Publish-CompletionCatalog $registry $catalog
        $without = Resolve-ItlProductContext (Read-ItlLocalProductCatalog) pm5-dev
        $with.settingsHash | Should -BeExactly $without.settingsHash
        $with.knowledgeHash | Should -BeExactly $without.knowledgeHash
    }

    It 'checks completion rules before a catalog record is saved' {
        Publish-CompletionCatalog $registry (New-CompletionCatalog)
        $head = (Invoke-RepositoryGit $registry @('rev-parse', 'HEAD')).stdout.Trim()
        $record = [ordered]@{ projectId = 'pm4-dev'; productId = 'pm4'; name = 'Разработка PM4'; completion = @{ help = @{ mode = 'sometimes' } } }
        { Save-ItlCatalogRecord -RepositoryRoot $registry -BaseCommit $head -Record $record -Branch main -RemoteUrl 'unused' } | Should -Throw '*projects, completion.help.mode*'
        (Invoke-RepositoryGit $registry @('rev-parse', 'HEAD')).stdout.Trim() | Should -BeExactly $head
    }

    It 'asks about delivery and articles by default and nothing else' {
        $modes = Get-ItlApprovalModes
        @($modes.Keys) | Should -Be @('delivery', 'kb', 'mantis')
        @($modes.Values | ForEach-Object { $_.mode }) | Should -Be @('ask', 'ask', 'auto')
        @($modes.Values | ForEach-Object { $_.source } | Sort-Object -Unique) | Should -Be @('default')
    }

    It 'accepts every combination of the three settings independently' {
        foreach ($delivery in 'ask', 'auto') { foreach ($kb in 'ask', 'auto') { foreach ($mantis in 'ask', 'auto') {
            [Environment]::SetEnvironmentVariable('ITL_APPROVAL_DELIVERY', $delivery, 'Process')
            [Environment]::SetEnvironmentVariable('ITL_APPROVAL_KB', $kb, 'Process')
            [Environment]::SetEnvironmentVariable('ITL_APPROVAL_MANTIS', $mantis, 'Process')
            @((Get-ItlApprovalModes).Values | ForEach-Object { $_.mode }) | Should -Be @($delivery, $kb, $mantis)
        } } }
    }

    It 'lets one request change one run without touching the saved settings' {
        $root = Join-Path $TestDrive 'проект с пробелом'
        [void][IO.Directory]::CreateDirectory($root)
        $file = Join-Path $root '.dev.env'
        [IO.File]::WriteAllText($file, "ITL_APPROVAL_DELIVERY=ask`r`nITL_APPROVAL_KB=auto`r`n", [Text.UTF8Encoding]::new($false))
        $before = (Get-FileHash -LiteralPath $file).Hash
        [Environment]::SetEnvironmentVariable('ITL_APPROVAL_DELIVERY', 'ask', 'Process')
        [Environment]::SetEnvironmentVariable('ITL_APPROVAL_KB', 'auto', 'Process')
        $run = Get-ItlApprovalModes -Requested @{ delivery = 'auto'; kb = 'ask' }
        $run.delivery.mode | Should -BeExactly 'auto'
        $run.delivery.source | Should -BeExactly 'request'
        $run.kb.mode | Should -BeExactly 'ask'
        $run.mantis.source | Should -BeExactly 'default'
        $next = Get-ItlApprovalModes
        $next.delivery.mode | Should -BeExactly 'ask'
        $next.delivery.source | Should -BeExactly 'setting'
        $next.kb.mode | Should -BeExactly 'auto'
        (Get-FileHash -LiteralPath $file).Hash | Should -BeExactly $before
    }

    It 'asks when a saved value has a typo and refuses an unknown request' {
        [Environment]::SetEnvironmentVariable('ITL_APPROVAL_MANTIS', 'atuo', 'Process')
        $mode = (Get-ItlApprovalModes).mantis
        $mode.mode | Should -BeExactly 'ask'
        $mode.valid | Should -BeFalse
        $mode.raw | Should -BeExactly 'atuo'
        { Get-ItlApprovalModes -Requested @{ delivery = 'off' } } | Should -Throw 'APPROVAL_MODE_INVALID:*'
        { Get-ItlApprovalModes -Requested @{ tests = 'auto' } } | Should -Throw 'APPROVAL_MODE_INVALID:*'
    }

    It 'describes the settings in the reference with the defaults of the code' {
        $reference = [IO.File]::ReadAllText((Join-Path $RepoRoot 'docs/itl-workflow/DEV-ENV-REFERENCE.ru.md'))
        $template = [IO.File]::ReadAllText((Join-Path $RepoRoot 'templates/dev.env.example'))
        foreach ($mode in (Get-ItlApprovalModes).Values) {
            $reference | Should -Match ('(?m)^\| `' + $mode.key + '` \|.*\| `ask`/`auto`, default `' + $mode.mode + '` \| user \|\r?$')
            $template | Should -Match ('(?m)^' + $mode.key + '=' + $mode.mode + '\r?$')
        }
    }
}
