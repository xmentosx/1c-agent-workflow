BeforeAll {
    $repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    . (Join-Path $repository 'scripts/pm5-workspace/commands.ps1')
}

Describe 'PM5 GitLab workspace' {
    It 'updates an existing per-workspace receipt with Cyrillic and spaces in the path' {
        $root = Join-Path $TestDrive 'Рабочие места'
        $id = '0123456789ab'
        $path = Join-Path $root $id
        [void][IO.Directory]::CreateDirectory($path)
        $workspace = [pscustomobject]@{schema=1; id=$id; path=$path; phase='preparing'; lastError=''}
        Save-Pm5Workspace $workspace
        $workspace.phase = 'ready'
        Save-Pm5Workspace $workspace

        $saved = Get-Pm5Workspaces $root
        $saved.phase | Should -BeExactly 'ready'
        $saved.path | Should -BeExactly $path
        @(Get-ChildItem -LiteralPath $path -File).Count | Should -Be 1
    }

    It 'lists an empty workspace through the Windows launcher with default runtime' {
        $root = Join-Path $TestDrive 'Чистый профиль'
        [void][IO.Directory]::CreateDirectory($root)
        $launcher = Join-Path $repository 'scripts/pm5-workspace/PM5-Workspace.cmd'

        $output = & $launcher -WorkspaceAction List -WorkspaceRoot $root

        $LASTEXITCODE | Should -Be 0
        (($output -join '') -replace '\s','') | Should -BeExactly '[]'
    }

    It 'lists a registered setup interrupted before Git has a first commit' {
        $root = Join-Path $TestDrive 'Прерванное развёртывание'
        $id = 'fedcba654321'
        $workspacePath = Join-Path $root $id
        $project = Join-Path $workspacePath 'src'
        [void][IO.Directory]::CreateDirectory($project)
        Invoke-Pm5Git $project @('init','--quiet')
        $record = [pscustomobject]@{
            schema=1; id=$id; path=$workspacePath; name='Пилот'; branch='codex/pilot'; phase='preparing'
            workflowRoot=$repository; workflowPin=''; loadedSha=''; lastError='Не удалось получить исходники'
        }
        Save-Pm5Workspace $record

        $status = Get-Pm5WorkspaceStatus (Get-Pm5Workspaces $root)
        $status.branch | Should -BeExactly 'codex/pilot'
        $status.phase | Should -BeExactly 'preparing'
        $status.head | Should -BeNullOrEmpty
        $status.lastError | Should -BeExactly $record.lastError
        $status.busy | Should -BeFalse

        $lockPath = Join-Path $workspacePath 'operation.lock'
        $lock = [IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { (Get-Pm5WorkspaceStatus (Get-Pm5Workspaces $root)).busy | Should -BeTrue }
        finally { $lock.Dispose() }
        (Get-Pm5WorkspaceStatus (Get-Pm5Workspaces $root)).busy | Should -BeFalse
    }

    It 'isolates a native changed module and deletion while ignoring cursor-only changes' {
        $before = Join-Path $TestDrive 'Исходная выгрузка'
        $after = Join-Path $TestDrive 'Повторная выгрузка'
        foreach ($tree in @($before,$after)) {
            [void][IO.Directory]::CreateDirectory($tree)
            [IO.File]::WriteAllText((Join-Path $tree 'Без изменений.xml'),'same')
        }
        [IO.File]::WriteAllText((Join-Path $before 'Новый модуль.bsl'),'before')
        [IO.File]::WriteAllText((Join-Path $after 'Новый модуль.bsl'),'after')
        [IO.File]::WriteAllText((Join-Path $before 'Удаляемый объект.xml'),'removed')
        [IO.File]::WriteAllText((Join-Path $before 'ConfigDumpInfo.xml'),'first cursor')
        [IO.File]::WriteAllText((Join-Path $after 'ConfigDumpInfo.xml'),'second cursor')
        $delta = @(Get-Pm5ChangedFiles (Get-Pm5NativeTree $before) (Get-Pm5NativeTree $after))

        $delta.Count | Should -Be 2
        $delta | Should -Contain 'Новый модуль.bsl'
        $delta | Should -Contain 'Удаляемый объект.xml'
    }

    It 'restores the original XML when interrupted after putting the staged tree in place' {
        $root = Join-Path $TestDrive 'Восстановление XML'
        $id = 'abcdef123456'
        $workspacePath = Join-Path $root $id
        $pending = 'export-' + '0'*32
        $backup = Join-Path $workspacePath ($pending + '/backup-src')
        $target = Join-Path $workspacePath 'src/src/cf'
        [void][IO.Directory]::CreateDirectory($backup)
        [void][IO.Directory]::CreateDirectory($target)
        [IO.File]::WriteAllText((Join-Path $backup 'Модуль.bsl'),'original')
        [IO.File]::WriteAllText((Join-Path $target 'Модуль.bsl'),'staged')
        $workspace = [pscustomobject]@{schema=1; id=$id; path=$workspacePath; phase='exporting'; pending=$pending; lastError='interrupted'}

        Restore-Pm5Workspace $workspace

        [IO.File]::ReadAllText((Join-Path $target 'Модуль.bsl')) | Should -BeExactly 'original'
        $saved = Get-Pm5Workspaces $root
        $saved.phase | Should -BeExactly 'ready'
        $saved.pending | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath (Join-Path $workspacePath $pending) -Directory -Filter 'interrupted-*').Count | Should -Be 1
    }
}
