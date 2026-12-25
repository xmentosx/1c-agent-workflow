Describe 'Issue and result of a finished task' {
    BeforeAll {
        $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $Helper = Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        . $Helper -ProjectRoot (Join-Path $TestDrive 'helper-root') -Action help *> $null
        . (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
        . Import-ItlProductProject
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-record.ps1')
        $ApprovalKeys = @('ITL_APPROVAL_DELIVERY', 'ITL_APPROVAL_KB', 'ITL_APPROVAL_MANTIS')
        $SavedEnvironment = @{}
        foreach ($name in $ApprovalKeys) { $SavedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        $MantisRules = '{ "mantis": { "mode": "required" } }'

        function Write-FixtureFile { param([string]$Root, [string]$Path, [string]$Text = 'x')
            $full = Join-Path $Root $Path
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $full))
            [IO.File]::WriteAllText($full, $Text, [Text.UTF8Encoding]::new($false))
        }
        # A main folder and one development branch in real worktrees whose paths hold a space and Cyrillic.
        function New-TaskProject {
            param([string]$Completion = $MantisRules)
            $base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 6))
            $main = Join-Path $base 'Проект с пробелом'
            $tree = Join-Path $base 'Ветка задачи'
            Write-FixtureFile $main '.agent-1c/project.json' "{ `"schemaVersion`": 1, `"completion`": $Completion }"
            Write-FixtureFile $main '.gitignore' ".agent-1c/completion/`n.agent-1c/dev-branches/`n.agent-1c/locks/`n.dev.env`n"
            foreach ($file in 'Catalogs/Товары.xml', 'Catalogs/Товары/Ext/Help.xml', 'Catalogs/Товары/Ext/Help/ru.html', 'Documents/Заказ.xml', 'Documents/Заказ/Ext/ObjectModule.bsl', 'CommonModules/Общий/Ext/Module.bsl') { Write-FixtureFile $main "src/cf/$file" }
            foreach ($arguments in @(@('init', '-b', 'master'), @('config', 'user.email', 'fixture@example.test'), @('config', 'user.name', 'Fixture'), @('add', '.'), @('commit', '-m', 'base'), @('worktree', 'add', '-b', 'itldev/задача', $tree))) { $null = Invoke-RepositoryGit $main $arguments }
            $script:ProjectRoot = $tree
            $script:Config = "{ `"schemaVersion`": 1, `"completion`": $Completion }" | ConvertFrom-Json
            $commit = (Invoke-RepositoryGit $main @('rev-parse', 'HEAD')).stdout.Trim()
            $null = Save-DevBranchState -SafeDevBranchName (ConvertTo-SafeName 'задача') -ProjectRootOverride $tree -State @{ devBranchName = 'задача'; safeDevBranchName = (ConvertTo-SafeName 'задача'); devBranch = 'itldev/задача'; worktreePath = $tree; createdWithWorktree = $true; initializationStatus = 'ready' }
            return [pscustomobject]@{ main = $main; tree = $tree; commit = $commit; records = (Join-Path $main '.agent-1c/completion') }
        }
        function Invoke-TaskStep {
            param([string]$Step = '', [hashtable]$With = @{})
            $DevBranchName = ''; $ComponentId = ''; $Force = $false
            $TaskCompletionStep = $Step
            foreach ($name in 'TaskIssue', 'TaskTitle', 'TaskText', 'TaskMantisSkipped', 'TaskItem', 'TaskResult', 'ApprovalDelivery', 'ApprovalKb', 'ApprovalMantis') { Set-Variable -Name $name -Value ([string]$With[$name]) }
            $TaskMantisProject = [int]$With['TaskMantisProject']
            if ($With.ContainsKey('Force')) { $Force = $With.Force }
            if ($With.ContainsKey('ComponentId')) { $ComponentId = $With.ComponentId }
            $script:RunUserReport = ''; $script:RunRequiredAction = ''
            Invoke-ItlTaskCompletion 6> $null | Out-Null
            return $script:RunUserReport
        }
        # What the branch or, without it, the issue has recorded for one item: "result|evidence".
        function Get-TaskItem { param([string]$Id, [string]$Issue = '')
            $state = $null
            $binding = if ($Issue) { New-ItlTaskBinding -Issue $Issue } else { $state = Read-DevBranchState -Name 'задача'; Get-ItlTaskBinding $state }
            $record = Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $binding -State $state)
            $item = @(Get-ItlTaskItems -Rules (Get-ItlTaskCompletionRules) -Record $record -Binding $binding | Where-Object { $_.id -ceq $Id })[0]
            return "$($item.result)|$($item.evidence)"
        }
        function Get-Approval { param([string]$Name)
            $state = Read-DevBranchState -Name 'задача'
            $approval = (Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding (Get-ItlTaskBinding $state) -State $state))['approvals'][$Name]
            return "$($approval['mode'])/$($approval['source'])"
        }
        function Complete-Item { param([string]$Item, [string]$Result = 'done', [string]$Text = 'доказательство') Invoke-TaskStep 'record' @{ TaskItem = $Item; TaskResult = $Result; TaskText = $Text } }
        # The record that a transfer leaves in the branch after its version was created.
        function Set-TransferVersion { param([int]$Version, [string]$Stage = 'committed')
            $state = Read-DevBranchState -Name 'задача'
            Update-DevBranchState -State $state -Updates @{ repositoryTransfer = [ordered]@{ stage = $Stage; committedVersion = $Version; commitComment = 'текст'; task = (New-ItlTransferTask -Binding (Get-ItlTaskBinding $state)) } }
            $state = Read-DevBranchState -Name 'задача'
            Save-ItlTransferDelivery -State $state -Transfer (Get-RepositoryTransferRecord -State $state)
        }
        function Resolve-ForDelivery { param([string]$SkipWords = '')
            $state = Read-DevBranchState -Name 'задача'
            Resolve-ItlTask -State $state -Transfer (Get-RepositoryTransferRecord -State $state) -SkipWords $SkipWords -NewDelivery -Repeat 'prepare'
        }
    }
    BeforeEach { foreach ($name in $ApprovalKeys) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') } }
    AfterAll { foreach ($name in $SavedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $SavedEnvironment[$name], 'Process') } }

    It 'stops a delivery and a completion without an issue even when everything is automatic and continues after the link' {
        $project = New-TaskProject
        foreach ($name in $ApprovalKeys) { [Environment]::SetEnvironmentVariable($name, 'auto', 'Process') }
        { Resolve-ForDelivery } | Should -Throw 'TASK_ISSUE_REQUIRED:*'
        $script:RunRequiredAction | Should -Match '-TaskCompletionStep link'
        $script:RunRequiredAction | Should -Match '-TaskCompletionStep create'
        $script:RunRequiredAction | Should -Match '-TaskMantisSkipped'
        { Invoke-TaskStep 'start' } | Should -Throw 'TASK_ISSUE_REQUIRED:*'
        Test-Path -LiteralPath $project.records | Should -BeFalse
        $null = Invoke-TaskStep 'link' @{ TaskIssue = 'https://support.example.test/view.php?id=63075'; TaskTitle = 'Ошибка в «Заказе»' }
        (Resolve-ForDelivery).issue | Should -BeExactly '63075'
        Invoke-TaskStep 'start' | Should -Match '63075: Ошибка в «Заказе»'
        Test-Path -LiteralPath (Join-Path $project.records '63075.json') | Should -BeTrue
    }

    It 'treats an early refusal as a postponement and reminds about it at delivery' {
        $null = New-TaskProject
        Invoke-TaskStep 'postpone' @{ TaskText = 'Mantis не нужен' } | Should -Match '«Mantis не нужен»'
        { Resolve-ForDelivery } | Should -Throw 'TASK_ISSUE_REQUIRED:*'
        $script:RunRequiredAction | Should -Match '«Mantis не нужен»'
        { Invoke-TaskStep 'start' } | Should -Throw 'TASK_ISSUE_REQUIRED:*'
    }

    It 'uses a skip for one delivery and its completion and asks again for the next one' {
        $null = New-TaskProject
        (Resolve-ForDelivery 'помести без Mantis').skipWords | Should -BeExactly 'помести без Mantis'
        (Resolve-ForDelivery).skipWords | Should -BeExactly 'помести без Mantis' -Because 'a repeated preparation belongs to the same delivery'
        Set-TransferVersion 8
        Invoke-TaskStep 'start' | Should -Match 'помести без Mantis'
        Get-TaskItem 'mantis.resolve' | Should -BeExactly 'skipped|помести без Mantis'
        Get-TaskItem 'delivery' | Should -Match '^done\|.*\b8$'
        { Resolve-ForDelivery } | Should -Throw 'TASK_ISSUE_REQUIRED:*'
        (Resolve-ForDelivery 'и эту без Mantis').skipWords | Should -BeExactly 'и эту без Mantis'
    }

    It 'returns the Mantis items and keeps the collected results when the issue is named after a skip' {
        $project = New-TaskProject
        $null = Resolve-ForDelivery 'без Mantis'
        $null = Complete-Item 'help' 'not-applicable' 'изменён внутренний модуль'
        Set-TransferVersion 8
        $report = Invoke-TaskStep 'link' @{ TaskIssue = '700'; TaskTitle = 'Заголовок' }
        $report | Should -Match '700: Заголовок'
        Get-TaskItem 'mantis.replies' | Should -BeExactly 'pending|'
        Get-TaskItem 'help' | Should -BeExactly 'not-applicable|изменён внутренний модуль'
        Get-TaskItem 'delivery' | Should -Match '^done\|.*\b8$'
        @(Get-ChildItem -LiteralPath $project.records -Filter '*.json').Name | Should -Be @('700.json')
    }

    It 'does not ask about Mantis in a project without it' {
        $null = New-TaskProject '{}'
        $first = Resolve-ForDelivery
        $first.issue | Should -BeExactly ''
        (Resolve-ForDelivery).id | Should -BeExactly $first.id
        Invoke-TaskStep 'start' | Should -Not -Match 'mantis\.'
    }

    It 'names the broken rule only while the issue is undecided' {
        $null = New-TaskProject '{ "help": { "mode": "sometimes" } }'
        { Resolve-ForDelivery } | Should -Throw 'COMPLETION_RULES_INVALID:*help.mode*'
        Save-ItlTaskBinding -State (Read-DevBranchState -Name 'задача') -Binding (New-ItlTaskBinding -Issue '5' -Title 'Задача')
        $binding = Resolve-ForDelivery
        $binding.issue | Should -BeExactly '5'
        (Format-ItlTaskDeliveryText -Task (New-ItlTransferTask -Binding $binding) -Summary 'Итог') | Should -BeExactly '5: Задача. Итог'
    }

    It 'returns one operation for a creation repeated after a lost answer' {
        $null = New-TaskProject
        { Invoke-TaskStep 'create' @{ TaskTitle = 'Новая задача' } } | Should -Throw 'TASK_ISSUE_DRAFT_REQUIRED:*'
        $first = Invoke-TaskStep 'create' @{ TaskTitle = 'Новая задача'; TaskMantisProject = 609 }
        $operation = [regex]::Match($first, 'itl-task-[0-9a-f]{32}').Value
        $operation | Should -Not -BeNullOrEmpty
        $again = Invoke-TaskStep 'create' @{ TaskTitle = 'Новая задача'; TaskMantisProject = 609 }
        $again | Should -Match $operation
        $again | Should -Match 'write_operation\(action="status"\)'
        $null = Invoke-TaskStep 'postpone' @{ TaskText = 'позже' }
        Invoke-TaskStep 'create' | Should -Match $operation
        Invoke-TaskStep 'create' @{ TaskTitle = 'Другая'; TaskMantisProject = 609; Force = $true } | Should -Not -Match $operation
    }

    It 'keeps the choice of one run until the completion ends and leaves the settings to the next one' {
        $null = New-TaskProject '{ "comments": { "mode": "off" }, "help": { "mode": "off" }, "mantis": { "mode": "required", "documents": false, "replies": false } }'
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '10'; TaskTitle = 'Первая' }
        $null = Invoke-TaskStep 'start' @{ ApprovalDelivery = 'auto' }
        Get-Approval 'delivery' | Should -BeExactly 'auto/request'
        Get-Approval 'kb' | Should -BeExactly 'ask/default'
        $state = Read-DevBranchState -Name 'задача'
        Get-ItlTaskDeliveryMode -Binding (Get-ItlTaskBinding $state) -State $state | Should -BeExactly 'auto'
        $null = Invoke-TaskStep 'start'
        Get-Approval 'delivery' | Should -BeExactly 'auto/request' -Because 'an interrupted completion keeps the choice'
        Set-TransferVersion 3
        Complete-Item 'mantis.resolve' | Should -Match 'Задача завершена'
        { Resolve-ForDelivery } | Should -Throw 'TASK_ISSUE_REQUIRED:*issue 10*finished*'
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '11'; TaskTitle = 'Вторая' }
        $null = Invoke-TaskStep 'start'
        Get-Approval 'delivery' | Should -BeExactly 'ask/default'
        $state = Read-DevBranchState -Name 'задача'
        Get-ItlTaskDeliveryMode -Binding (Get-ItlTaskBinding $state) -State $state | Should -BeExactly 'review'
    }

    It 'closes the issue only after every other required item and accepts only a proved delivery' {
        $null = New-TaskProject '{ "mantis": { "mode": "required" }, "kbTech": { "mode": "required", "bookId": 82 }, "extra": [ { "id": "demo", "text": "Обновить демобазу" } ] }'
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '20'; TaskTitle = 'Задача' }
        $null = Invoke-TaskStep 'start'
        { Complete-Item 'mantis.resolve' } | Should -Throw 'TASK_RESOLVE_NOT_READY:*comments, help, delivery, kbTech, mantis.replies, mantis.documents, extra.demo*'
        { Complete-Item 'kbUser' } | Should -Throw 'TASK_ITEM_UNKNOWN:*'
        { Complete-Item 'help' 'not-applicable' '' } | Should -Throw 'TASK_TEXT_REQUIRED:*'
        foreach ($item in 'comments', 'help', 'kbTech', 'mantis.replies', 'mantis.documents', 'extra.demo') { $null = Complete-Item $item }
        Mock Get-SourceUsesRepository { $true }
        { Complete-Item 'delivery' } | Should -Throw 'TASK_DELIVERY_COMMIT_REQUIRED:*'
        { Complete-Item 'delivery' 'done' ('a' * 40) } | Should -Throw 'TASK_DELIVERY_BY_TRANSFER:*'
        { Complete-Item 'mantis.resolve' } | Should -Throw 'TASK_RESOLVE_NOT_READY: finish first: delivery.*'
        Set-TransferVersion 4
        Complete-Item 'mantis.resolve' | Should -Match 'Задача завершена'
        $null = Invoke-TaskStep 'record' @{ TaskItem = 'mantis.replies'; TaskResult = 'pending' }
        Get-TaskItem 'mantis.replies' | Should -Match '^pending\|'
    }

    It 'asks to check the documents again after a newer version and keeps the help written for it' {
        $null = New-TaskProject
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '30'; TaskTitle = 'Задача' }
        $null = Complete-Item 'comments'
        Set-TransferVersion 5
        $null = Complete-Item 'mantis.documents'
        Set-TransferVersion 5 'master-updated'
        Get-TaskItem 'mantis.documents' | Should -Match '^done\|' -Because 'the same version is recorded once'
        $null = Complete-Item 'help'
        Set-TransferVersion 6
        Get-TaskItem 'mantis.documents' | Should -Match '^pending\|'
        Get-TaskItem 'comments' | Should -Match '^pending\|'
        Get-TaskItem 'help' | Should -Match '^done\|'
        Get-TaskItem 'delivery' | Should -Match '^done\|.*\b6$'
        Invoke-TaskStep 'status' | Should -Match '\(delivery\).*\b6\b'
    }

    It 'continues by the number from the main folder after the branch is gone' {
        $project = New-TaskProject
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '63075'; TaskTitle = 'Задача' }
        Set-TransferVersion 5
        $null = Invoke-RepositoryGit $project.main @('worktree', 'remove', '--force', $project.tree)
        $script:ProjectRoot = $project.main
        Invoke-TaskStep 'status' | Should -Match '63075: Задача'
        $report = Invoke-TaskStep 'record' @{ TaskIssue = '63075'; TaskItem = 'mantis.replies'; TaskResult = 'done'; TaskText = 'комментарий 17' }
        $report | Should -Match 'комментарий 17'
        Get-TaskItem 'delivery' '63075' | Should -Match '^done\|.*\b5$'
        { Invoke-TaskStep 'start' @{ TaskIssue = '63075' } } | Should -Throw 'TASK_BRANCH_REQUIRED:*development branch*'
        { Invoke-TaskStep 'status' @{ TaskIssue = '99' } } | Should -Throw 'TASK_RECORD_NOT_FOUND:*'
    }

    It 'waits until the commit is in the main branch and then accepts it' {
        $project = New-TaskProject
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '40'; TaskTitle = 'Задача' }
        Mock Get-SourceUsesRepository { $false }
        $null = Invoke-RepositoryGit $project.tree @('commit', '--allow-empty', '-m', 'task')
        $commit = (Invoke-RepositoryGit $project.tree @('rev-parse', 'HEAD')).stdout.Trim()
        { Complete-Item 'delivery' 'done' $commit } | Should -Throw 'TASK_DELIVERY_NOT_MERGED:*'
        Get-TaskItem 'delivery' | Should -Match '^pending\|'
        $null = Invoke-RepositoryGit $project.main @('merge', '--ff-only', 'itldev/задача')
        Complete-Item 'delivery' 'done' $commit | Should -Match "delivery\): готово\. коммит $commit в ветке master"
    }

    It 'preserves a damaged record and names the way out' {
        $project = New-TaskProject
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '50'; TaskTitle = 'Задача' }
        Write-FixtureFile $project.records '50.json' '{ "schema": '
        { Invoke-TaskStep 'start' } | Should -Throw 'TASK_RECORD_UNREADABLE:*'
        [IO.File]::ReadAllText((Join-Path $project.records '50.json')) | Should -BeExactly '{ "schema": '
        Get-ChildItem -LiteralPath $project.records -Filter '*.lock' | Should -BeNullOrEmpty
    }

    It 'lists the changed objects that can have help' {
        $project = New-TaskProject
        Mock Get-DevBranchKind { 'configuration' }
        Mock Get-DevBranchTransferScopeBaseline { [pscustomobject]@{ commit = $project.commit; provenance = 'fixture' } }
        Write-FixtureFile $project.tree 'src/cf/Catalogs/Товары/Ext/Help/ru.html' 'новый текст'
        Write-FixtureFile $project.tree 'src/cf/Catalogs/Товары/Templates/Макет/Ext/Template.xml'
        Write-FixtureFile $project.tree 'src/cf/Documents/Заказ/Ext/ObjectModule.bsl' 'изменено'
        Write-FixtureFile $project.tree 'src/cf/Documents/Заказ/Forms/Форма.xml'
        Write-FixtureFile $project.tree 'src/cf/Documents/Заказ/Forms/Форма/Ext/Form/Module.bsl'
        Write-FixtureFile $project.tree 'src/cf/CommonModules/Общий/Ext/Module.bsl' 'изменено'
        $help = Get-ItlTaskHelpObjects -State (Read-DevBranchState -Name 'задача')
        @($help.objects.name) | Should -Be @('Документ.Заказ', 'Документ.Заказ.Форма.Форма', 'Справочник.Товары')
        @($help.objects | ForEach-Object { "$($_.help)/$($_.helpChanged)" }) | Should -Be @('False/False', 'False/False', 'True/True')
        $help.without | Should -Be @('ОбщийМодуль.Общий')
        Invoke-TaskStep 'objects' | Should -Match 'Документ\.Заказ: справки нет'
    }

    It 'builds one line of the version text: <Case>' -TestCases @(
        @{ Case = 'number, title and summary'; Title = 'Ошибка отчёта'; Summary = "Исправлен отбор`r`n по складу"; Expected = '63075: Ошибка отчёта. Исправлен отбор по складу' }
        @{ Case = 'straight quotes'; Title = 'Отчёт "Продажи".'; Summary = 'Добавлен "Склад"'; Expected = '63075: Отчёт «Продажи». Добавлен «Склад»' }
        @{ Case = 'the caller already wrote them'; Title = 'Ошибка отчёта'; Summary = '63075: Ошибка отчёта. Исправлен отбор'; Expected = '63075: Ошибка отчёта. Исправлен отбор' }
        @{ Case = 'unchecked issue'; Title = ''; Summary = 'Исправлен отбор'; Expected = '63075: Исправлен отбор' }
        @{ Case = 'nothing to describe'; Title = 'Ошибка отчёта'; Summary = '63075: Ошибка отчёта'; Expected = '' }
    ) {
        Format-ItlTaskDeliveryText -Task ([ordered]@{ issue = '63075'; title = $Title; message = '' }) -Summary $Summary | Should -BeExactly $Expected
    }

    It 'runs as a helper action and keeps the Russian title and quotes of its arguments' {
        $project = New-TaskProject
        $shell = (Get-Command powershell.exe -CommandType Application | Select-Object -First 1).Source
        $common = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Helper, '-ProjectRoot', $project.tree, '-Action', 'task-completion', '-TaskCompletionStep')
        $run = Invoke-ItlNativeProcessCapture -FilePath $shell -Arguments ($common + @('link', '-TaskIssue', '63075', '-TaskTitle', 'Отчёт "Продажи" не строится')) -WorkingDirectory $project.tree -TimeoutSeconds 120
        $run.exitCode | Should -Be 0 -Because ($run.stdout + $run.stderr)
        (Get-ItlTaskBinding (Read-DevBranchState -Name 'задача')).title | Should -BeExactly 'Отчёт "Продажи" не строится'
        (Invoke-RepositoryGit $project.main @('status', '--porcelain')).stdout | Should -BeNullOrEmpty
    }

    It 'takes the project lock only for steps that write' {
        foreach ($pair in @(@('', $false), @('status', $false), @('objects', $false), @('link', $true), @('record', $true))) {
            $TaskCompletionStep = $pair[0]
            Test-Agent1cActionRequiresLifecycleLock 'task-completion' | Should -Be $pair[1]
        }
    }
}
