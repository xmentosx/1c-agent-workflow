Describe 'Panel of a ready project' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath
        $LibRoot = Join-Path (Split-Path -Parent $HelperPath) 'lib'
        $Reference = Join-Path $context.RepoRoot 'docs/itl-workflow/DEV-ENV-REFERENCE.ru.md'

        function New-PanelProject {
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl панель ' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c/dev-branches'), (Join-Path $root 'docs/itl-workflow') | Out-Null
            Copy-Item -LiteralPath $Reference -Destination (Join-Path $root 'docs/itl-workflow')
            [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{"schemaVersion":1,"sourceMode":"base-only","aiRules":{"tools":["kilocode"]}}')
            [IO.File]::WriteAllText((Join-Path $root '.dev.env'), "# моя заметка`nIB_USER=Аналитик`nIB_PASSWORD=тайное слово`nMY_OWN=ключ чужой`nONEC_WINDOW_MODE=hidden`n", [Text.UTF8Encoding]::new($false))
            foreach ($arguments in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'test@example.invalid'), @('config', 'user.name', 'test'),
                @('add', '.agent-1c/project.json'), @('commit', '-q', '-m', 'start'))) { & git -C $root @arguments | Out-Null }
            return $root
        }

        # Loads the panel the way its action does.
        $LoadPanel = {
            param($Root)
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            foreach ($name in 'local-page', 'project-status', 'project-panel') { . (Join-Path $LibRoot "agent-1c.$name.ps1") }
            Read-ProjectConfig
        }

        function New-PanelState {
            param([switch]$Base)
            $branch = { param($Name, $Kind) [ordered]@{ name = $Name; kind = $Kind; root = "C:\папка проекта-$Name" } }
            return [ordered]@{ branches = @((& $branch 'one' 'configuration')); workplace = $(if ($Base) { & $branch 'base-workplace' 'base' } else { $null }) }
        }
    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    It 'turns a button into one existing command and asks twice before a loss' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $command = { param($Page, $State = (New-PanelState)) Get-ItlPanelCommand -Page ([pscustomobject]$Page) -State $State }

        foreach ($action in 'refresh-dev-branch', 'check-dev-branch', 'export-dev-branch-result') {
            $seen = & $command @{ action = $action; branch = 'one' }
            "$($seen.root)|$($seen.arguments.Count)" | Should -BeExactly 'C:\папка проекта-one|0'
        }
        foreach ($action in 'reset-dev-branch', 'delete-dev-branch') {
            { & $command @{ action = $action; branch = 'one' } } | Should -Throw '*Подтвердите*'
            { & $command @{ action = $action; branch = 'one'; confirm = 'two' } } | Should -Throw '*Подтвердите*'
        }
        (& $command @{ action = 'reset-dev-branch'; branch = 'one'; confirm = 'one' }).root | Should -BeExactly 'C:\папка проекта-one'
        $delete = & $command @{ action = 'delete-dev-branch'; branch = 'one'; confirm = 'one' }
        $delete.root | Should -BeExactly $script:ProjectRoot
        $delete.arguments | Should -Be @('-DevBranchName', 'one', '-ConfirmBranchDeletion')
        { & $command @{ action = 'refresh-dev-branch'; branch = 'none' } } | Should -Throw '*не найдена*'

        (& $command @{ action = 'new-dev-branch'; name = 'ostatki-1' }).arguments | Should -Be @('-DevBranchName', 'ostatki-1')
        foreach ($wrong in '', 'остатки', 'a b', '-a', 'One') { { & $command @{ action = 'new-dev-branch'; name = $wrong } } | Should -Throw -Because $wrong }
        (& $command @{ action = 'new-extension-dev-branch'; name = 'ext'; extension = 'МоёРасширение' }).arguments | Should -Be @('-DevBranchName', 'ext', '-ExtensionName', 'МоёРасширение', '-ExtensionInitMode', 'Empty')
        { & $command @{ action = 'new-extension-dev-branch'; name = 'ext'; extension = 'МоёРасширение'; file = 'C:\нет такого.cfe' } } | Should -Throw '*не найден*'

        (& $command @{ action = 'update-workflow'; channel = 'develop' }).environment.ITL_WORKFLOW_REF | Should -BeExactly 'develop'
        { & $command @{ action = 'update-workflow'; channel = 'other' } } | Should -Throw
        { & $command @{ action = 'close-dev-branch'; branch = 'one' } } | Should -Throw '*не умеет*'

        # The working base has no branch actions, and its copy is not dropped silently.
        $base = New-PanelState -Base
        (& $command @{ action = 'check-dev-branch'; branch = 'base-workplace' } $base).root | Should -BeExactly 'C:\папка проекта-base-workplace'
        { & $command @{ action = 'delete-dev-branch'; branch = 'base-workplace'; confirm = 'base-workplace' } $base } | Should -Throw '*только у веток*'
        { & $command @{ action = 'sync-master' } $base } | Should -Throw '*Подтвердите*'
        (& $command @{ action = 'sync-master'; confirm = 'base-workplace' } $base).action | Should -BeExactly 'sync-master'
        (& $command @{ action = 'sync-master' }).action | Should -BeExactly 'sync-master'
    }

    It 'saves settings without touching the rest of the file or showing a password' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $file = Join-Path $Root '.dev.env'
        $seen = Get-ItlPanelSettings
        $json = ConvertTo-Json -InputObject $seen -Depth 12
        $json | Should -Not -Match 'тайное слово'
        $json | Should -Not -Match 'ключ чужой'
        $password = $seen.easy | Where-Object { $_.key -ceq 'IB_PASSWORD' }
        "$($password.saved)|$($password.value)|$($password.editable)" | Should -BeExactly 'True||True'
        ($seen.easy | Where-Object { $_.key -ceq 'SOURCE_INFOBASE_PATH' }).editable | Should -BeFalse

        # Every simple setting exists in the reference and its choices have names.
        @($seen.easy).key | Should -Be @($script:ItlPanelEasySettings.key)
        foreach ($item in $seen.easy) { foreach ($choice in $item.choices) { $choice.name | Should -Match '[а-яё]' -Because "$($item.key) $($choice.value)" } }

        $save = { param($Values, $Revision = (Get-ItlPanelSettings).revision) Save-ItlPanelSettings -Page ([pscustomobject]@{ branch = ''; expected = $Revision; values = [pscustomobject]$Values }) }
        $result = & $save @{ IB_PASSWORD = ' новое слово '; ONEC_WINDOW_MODE = 'visible' }
        (ConvertTo-Json -InputObject $result -Depth 12) | Should -Not -Match 'новое слово'
        $lines = [IO.File]::ReadAllLines($file)
        foreach ($line in '# моя заметка', 'IB_USER=Аналитик', 'MY_OWN=ключ чужой', 'ONEC_WINDOW_MODE=visible') { $lines | Should -Contain $line }
        (Get-ItlPanelSettingsFile -Root $Root).values.IB_PASSWORD | Should -BeExactly ' новое слово '

        $before = [IO.File]::ReadAllText($file)
        { & $save @{ ONEC_WINDOW_MODE = 'hidden' } $seen.revision } | Should -Throw '*ITL_PANEL_SETTINGS_CHANGED*'
        { & $save @{ ONEC_WINDOW_MODE = 'any' } } | Should -Throw '*допустимо*'
        { & $save @{ IB_USER = "a`nPLATFORM_PATH=x" } } | Should -Throw '*в одну строку*'
        { & $save @{ PLATFORM_PATH = 'x' } } | Should -Throw '*не меняется*'
        { & $save @{ MY_OWN = 'x' } } | Should -Throw '*не меняется*'
        [IO.File]::ReadAllText($file) | Should -BeExactly $before
    }

    It 'runs a command apart from the page and returns its console error' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $scripts = Join-Path $Root 'команды workflow'
        New-Item -ItemType Directory -Path $scripts | Out-Null
        [IO.File]::WriteAllText((Join-Path $scripts 'run-itl-command.ps1'), @'
"args=$($args -join '|')"
"user=$env:IB_USER; style=$env:ITL_AGENT_WINDOW_STYLE; here=$((Get-Location).ProviderPath)"
[Console]::Error.WriteLine('TEST_COMMAND_REFUSED')
exit 3
'@, [Text.UTF8Encoding]::new($true))
        $script:Agent1cScriptRoot = $scripts
        $user = $env:IB_USER
        try {
            $env:IB_USER = 'Аналитик'
            $run = Start-ItlPanelProcess -Root $Root -Script 'run-itl-command.ps1' -Arguments @('--', '-Action', 'имя "в кавычках" и с пробелом') -Environment @{ ITL_AGENT_WINDOW_STYLE = 'Hidden' }
            $run.process.WaitForExit(60000) | Should -BeTrue
            $env:IB_USER | Should -BeExactly 'Аналитик'
        } finally { $env:IB_USER = $user }
        $run.process.ExitCode | Should -Be 3
        $text = Read-ItlPanelOutput -Run $run
        # The arguments arrive exactly as they were given.
        $lines = @($text -split '\r?\n')
        $lines | Should -Contain 'args=--|-Action|имя "в кавычках" и с пробелом'
        # The settings of this folder must not win over those of a branch.
        $lines | Should -Contain "user=; style=Hidden; here=$Root"
        $text | Should -Match 'TEST_COMMAND_REFUSED'
        Test-Path -LiteralPath $run.output | Should -BeFalse
    }

    It 'shows a running operation and starts no second one' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $path = Get-Agent1cLifecycleOperationStatePath -WorktreePath $Root
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        $write = { param($Status, $OwnerPid) [IO.File]::WriteAllText($path, (@{ action = 'sync-master'; branch = 'master'; status = $Status; pid = $OwnerPid; startedAt = '2026-01-01T10:00:00+03:00'; updatedAt = '2026-01-01T10:01:00+03:00'; errorMessage = 'причина' } | ConvertTo-Json)) }
        function Start-ItlPanelProcess { throw 'nothing may start' }
        function Request-ItlPanelAnswer { throw 'nothing is asked for a project without folders' }
        $panel = New-ItlPanelContext

        # A command in the queue for its base gives the folder lock away meanwhile.
        & $write 'waiting-execution' $PID
        (Get-ItlPanelState -Context $panel).running.action | Should -BeExactly 'sync-master'
        { Start-ItlPanelOperation -Context $panel -Page ([pscustomobject]@{ action = 'refresh-all-dev-branches' }) } | Should -Throw '*другая операция*'

        # Its owner is gone: nothing runs, and the interruption is visible.
        & $write 'running' 0
        $state = Get-ItlPanelState -Context $panel
        $state.running | Should -BeNullOrEmpty
        "$($state.last.status)|$($state.last.error)" | Should -BeExactly 'orphaned|причина'
        { Start-ItlPanelOperation -Context $panel -Page ([pscustomobject]@{ action = 'refresh-all-dev-branches' }) } | Should -Throw 'nothing may start'
    }

    It 'names the whole command and its file when a part of it left the record' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $path = Get-Agent1cLifecycleOperationStatePath -WorktreePath $Root
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        [IO.File]::WriteAllText($path, (@{ action = 'component-package'; branch = 'master'; status = 'succeeded'; pid = 11; startedAt = '2026-01-01T10:02:00+03:00'; updatedAt = '2026-01-01T10:03:00+03:00'; finishedAt = '2026-01-01T10:03:00+03:00' } | ConvertTo-Json))
        $run = Join-Path $Root '.agent-1c/runs/run-1'
        New-Item -ItemType Directory -Force -Path $run | Out-Null
        $write = { param($FinishedAt) [IO.File]::WriteAllText((Join-Path $run 'status.json'), (@{ action = 'export-dev-branch-result'; status = 'failed'; pid = 22; startedAt = '2026-01-01T10:01:00+03:00'; finishedAt = $FinishedAt; errorMessage = 'одна часть не готова'; resultPath = 'C:\папка\обработка.epf'; userReport = 'отчёт' } | ConvertTo-Json)) }
        & $write '2026-01-01T10:04:00+03:00'
        $seen = Get-ItlOperationSummary -Root $Root
        "$($seen.action)|$($seen.status)|$($seen.error)|$($seen.resultPath)|$($seen.report)" | Should -BeExactly 'export-dev-branch-result|failed|одна часть не готова|C:\папка\обработка.epf|отчёт'
        # An earlier command says nothing about the later record.
        & $write '2026-01-01T10:01:30+03:00'
        (Get-ItlOperationSummary -Root $Root).action | Should -BeExactly 'component-package'
    }

    It 'refuses a workflow version that cannot serve this project' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $asset = '.agents/skills/1c-workflow/assets/product-project-compatibility.json'
        $source = [pscustomobject]@{ root = (Join-Path $Root 'другая версия'); commit = 'abc' }
        { Assert-WorkflowSourceSupportsProject -Source $source } | Should -Throw '*WORKFLOW_PACKAGE_TOO_OLD*по базе*Ничего не изменено*'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $source.root $asset)) | Out-Null
        [IO.File]::WriteAllText((Join-Path $source.root $asset), '{"schemaVersion":1,"capabilities":["product-project-registry-v1"]}')
        { Assert-WorkflowSourceSupportsProject -Source $source } | Should -Throw '*WORKFLOW_PACKAGE_TOO_OLD*'
        # The package itself names everything that it may ask for.
        Copy-Item -LiteralPath (Join-Path $context.RepoRoot $asset) -Destination (Join-Path $source.root $asset) -Force
        { Assert-WorkflowSourceSupportsProject -Source $source } | Should -Not -Throw
        # An ordinary project uses nothing new, so every published version still serves it.
        [IO.File]::WriteAllText((Join-Path $Root '.agent-1c/project.json'), '{"schemaVersion":1,"aiRules":{"tools":["kilocode"]}}')
        Read-ProjectConfig
        Remove-Item -LiteralPath (Join-Path $source.root $asset)
        { Assert-WorkflowSourceSupportsProject -Source $source } | Should -Not -Throw
        # The refusal comes before the first change of the project.
        $update = (Get-Command Update-WorkflowPackage).ScriptBlock.ToString()
        $update.IndexOf('Assert-WorkflowSourceSupportsProject') | Should -BeGreaterThan 0
        $update.IndexOf('Assert-WorkflowSourceSupportsProject') | Should -BeLessThan $update.IndexOf('Copy-WorkflowPackage')
    }

    It 'puts one shortcut beside the project and keeps it out of Git' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $path = Join-Path $Root 'Панель проекта.cmd'
        # The first init of an empty folder comes here right after `git init`.
        Remove-Item -LiteralPath (Join-Path $Root '.git/info/exclude') -Force -ErrorAction SilentlyContinue
        Ensure-ItlProjectPanelShortcut
        Test-Path -LiteralPath $path | Should -BeTrue
        @(& git -C $Root -c core.quotepath=false status --porcelain -- '*.cmd').Count | Should -Be 0
        [IO.File]::WriteAllText($path, 'rem my own file')
        Ensure-ItlProjectPanelShortcut
        [IO.File]::ReadAllText($path) | Should -BeExactly 'rem my own file'
    }

    It 'counts only the changes of master that a branch does not have after a reset' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $commit = { param($Name) [IO.File]::WriteAllText((Join-Path $Root $Name), $Name); & git -C $Root add -- $Name; & git -C $Root commit -q -m $Name; (& git -C $Root rev-parse HEAD).Trim() }
        & git -C $Root branch 'itldev/one'
        [void](& $commit 'a.txt')
        $copied = & $commit 'b.txt'
        $path = Join-Path $Root '.agent-1c/dev-branches/one.json'
        $behind = { param($Values)
            $record = @{ devBranchName = 'one'; devBranch = 'itldev/one'; worktreePath = $Root } + $Values
            [IO.File]::WriteAllText($path, ($record | ConvertTo-Json))
            (Get-ItlWorkingFolderStatus -State (Read-DevBranchStateFile -Path $path)).behind
        }
        & $behind @{} | Should -Be 2
        & $behind @{ resetStatus = 'complete'; resetMasterCommit = $copied } | Should -Be 0
        & $behind @{ resetStatus = 'resetting'; resetMasterCommit = $copied } | Should -Be 2
        [void](& $commit 'c.txt')
        & $behind @{ resetStatus = 'complete'; resetMasterCommit = $copied } | Should -Be 1
        & $behind @{ resetStatus = 'complete'; resetMasterCommit = ('f' * 40) } | Should -Be 3
    }

    It 'offers only commands that the server knows' {
        $Root = New-PanelProject
        . $LoadPanel -Root $Root
        $page = Read-ItlLocalPageAsset -Name 'project-panel.html'
        $page | Should -Not -Match '\{\{(style|common|parts)\}\}'
        $page | Should -Not -Match '(?i)(src|href)\s*=\s*["'']?https?:'
        $actions = @([regex]::Matches($page, "btn\('(?:ask:)?([a-z0-9-]+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        $actions.Count | Should -BeGreaterThan 5
        foreach ($action in $actions) {
            $page = [pscustomobject]@{ action = $action; branch = 'one'; confirm = 'one' }
            { Get-ItlPanelCommand -Page $page -State (New-PanelState) } | Should -Not -Throw -Because $action
        }
        foreach ($action in 'project-panel', 'open-infobase') { Test-Agent1cActionRequiresLifecycleLock $action | Should -BeFalse }
    }
}
