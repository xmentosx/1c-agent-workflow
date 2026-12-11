BeforeAll {
    $repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    . (Join-Path $repository 'scripts/pm5-workspace/commands.ps1')
    . (Join-Path $repository 'scripts/pm5-workspace/migration.ps1')
    . (Join-Path $repository 'scripts/pm5-workspace/file-update.ps1')
    . (Join-Path $repository 'scripts/pm5-workspace/file-update-preferences.ps1')
    . (Join-Path $repository '.agents/skills/1c-workflow/scripts/lib/agent-1c.sessions.ps1')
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
        $status.migrationBaseline | Should -BeNullOrEmpty
        $status.migrationBackup | Should -BeNullOrEmpty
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

    It 'opens the project and starts a merge request through distinct GitLab URLs' {
        $workspace = [pscustomobject]@{origin='https://gitlab.example.test/1c/erp.git'; branch='dev/example'}

        Get-Pm5GitLabPage $workspace | Should -BeExactly 'https://gitlab.example.test/1c/erp'
        Get-Pm5GitLabPage $workspace -NewMergeRequest | Should -BeExactly 'https://gitlab.example.test/1c/erp/-/merge_requests/new?merge_request%5Bsource_branch%5D=dev%2Fexample'
    }

    It 'compares changed and new configuration files with local HEAD without staging them' {
        $root = Join-Path $TestDrive 'Локальные проекты'
        $id = 'aabbccddeeff'
        $path = Join-Path $root $id
        $repo = Join-Path $path 'src'
        $configuration = Join-Path $repo 'src/cf'
        [void][IO.Directory]::CreateDirectory($configuration)
        $tracked = Join-Path $configuration 'Модуль конфигурации.bsl'
        $newFile = Join-Path $configuration 'Новый объект.xml'
        [IO.File]::WriteAllText($tracked,"committed source`n")
        $workspace = [pscustomobject]@{
            schema=1; id=$id; path=$path; name='Торговля'; branch='dev/test'; phase='ready'; sourceKind='File'
            origin='https://gitlab.example.test/1c/trade.git'; workflowRoot=$repository; workflowPin=''; loadedSha=''; lastError=''
        }
        Invoke-Pm5Git $repo @('init','--initial-branch=dev/test','--quiet')
        Invoke-Pm5Git $repo @('remote','add','origin',$workspace.origin)
        Invoke-Pm5Git $repo @('add','--','src/cf')
        Invoke-Pm5Git $repo @('-c','user.name=ITL Tests','-c','user.email=tests@localhost','commit','--quiet','-m','Initial XML')
        [IO.File]::WriteAllText($tracked,"modified source`n")
        [IO.File]::WriteAllText($newFile,"<object/>`n")
        [IO.File]::WriteAllText((Join-Path $repo 'other.txt'),"outside configuration`n")
        Save-Pm5Workspace $workspace

        $diff = (Show-Pm5ConfigurationDiff $workspace) -join "`n"
        $diff | Should -Match '(?m)^-committed source$'
        $diff | Should -Match '(?m)^\+modified source$'
        $diff | Should -Match '(?m)^\+<object/>$'
        $diff | Should -Match 'Новый объект\.xml'
        $diff | Should -Not -Match 'outside configuration'
        Invoke-Pm5Git $repo @('diff','--cached','--name-only','-z') | Should -BeNullOrEmpty

        $launcher = Join-Path $repository 'scripts/pm5-workspace/PM5-Workspace.cmd'
        $output = & $launcher -WorkspaceAction UiSmoke -WorkspaceRoot $root
        $LASTEXITCODE | Should -Be 0
        $panel = ($output -join [Environment]::NewLine) | ConvertFrom-Json
        $panel.form | Should -BeExactly 'Локальные проекты 1С'
        $panel.details.'Ветка Git' | Should -BeExactly 'dev/test'
        $panel.details.'Папка ИБ' | Should -BeExactly (Join-Path $path 'ib')
        $panel.details.'Коммит Git' | Should -Match '^[a-f0-9]{40}$'
        $panel.details.'Коммит ИБ' | Should -BeNullOrEmpty
        $panel.labels | Should -Contain 'Сравнить XML с коммитом'
        $panel.labels | Should -Contain 'Проект в GitLab'
        $panel.labels | Should -Contain 'Новый merge request…'
        $panel.setup.projectName | Should -BeNullOrEmpty
        $panel.setup.origin | Should -BeNullOrEmpty
        $panel.childTransport | Should -BeTrue
        $panel.tabs | Should -Contain 'Обновление базы'
        $panel.tabs | Should -Contain 'Разработка'
        $panel.initialTab | Should -BeExactly 'Обновление базы'
        $panel.developmentGroups | Should -Contain 'Обновить рабочую базу'
        $panel.developmentGroups | Should -Contain 'Сохранить свои правки'
        $panel.fileUpdate.action | Should -BeExactly 'Обновить базу'
        $panel.fileUpdate.actionEnabled | Should -Be ([bool]$panel.fileUpdate.selectedPath)
    }


    It 'previews the legacy delta without editing Git and retries an interrupted application from its original data' {
        $path = Join-Path $TestDrive 'Перенос старой базы'
        $repo = Join-Path $path 'src'
        $target = Join-Path $repo 'src/cf'
        $legacy = Join-Path $path 'legacy-xml'
        $base = Join-Path $path 'ib'
        $backup = Join-Path $path 'legacy-backup'
        foreach ($directory in $target,$legacy,$base,$backup) { [void][IO.Directory]::CreateDirectory($directory) }
        $file = 'Мой модуль.bsl'
        [IO.File]::WriteAllText((Join-Path $target $file),'old')
        [IO.File]::WriteAllText((Join-Path $target 'Другой.xml'),'old master')
        [IO.File]::WriteAllText((Join-Path $target 'AUTHORS'),'project-owned file')
        [IO.File]::WriteAllText((Join-Path $legacy $file),'unfinished')
        [IO.File]::WriteAllText((Join-Path $legacy 'Другой.xml'),'old master')
        [IO.File]::WriteAllText((Join-Path $base '1Cv8.1CD'),'original data')
        [IO.File]::WriteAllText((Join-Path $backup '1Cv8.1CD'),'original data')
        Invoke-Pm5Git $repo @('init','--initial-branch=dev/legacy','--quiet')
        Invoke-Pm5Git $repo @('remote','add','origin','https://gitlab.example.test/pilot/corp.git')
        Invoke-Pm5Git $repo @('config','user.name','Workspace test')
        Invoke-Pm5Git $repo @('config','user.email','workspace@example.test')
        Invoke-Pm5Git $repo @('add','--','src/cf')
        Invoke-Pm5Git $repo @('commit','--quiet','-m','Storage version 7')
        $old = Invoke-Pm5Git $repo @('rev-parse','HEAD')
        [IO.File]::WriteAllText((Join-Path $target 'Другой.xml'),'new master')
        Invoke-Pm5Git $repo @('commit','--quiet','-am','Master moved independently')
        $master = Invoke-Pm5Git $repo @('rev-parse','HEAD')
        Invoke-Pm5Git $repo @('update-ref','refs/remotes/origin/master',$master)
        $workspace = [pscustomobject]@{
            schema=1; id='46a3befa4567'; path=$path; branch='dev/legacy'
            origin='https://gitlab.example.test/pilot/corp.git'; phase='migration-review'; migrationReview=$null
            pending=''; loadedSha=''; baseline=''; lastError=''; migrationBackup='legacy-backup/1Cv8.1CD'
            exportedFingerprint=''; exportedBaseline=''; updateHandler=''; deferredHandler=''
        }
        Mock Export-Pm5MigrationBaseline {
            param($Workspace,$Run,$GitTree)
            $reference = Join-Path $Run 'native-baseline'
            Copy-Item -LiteralPath $GitTree -Destination $reference -Recurse
            [IO.File]::Delete((Join-Path $reference 'AUTHORS'))
            $reference
        }

        ((Compare-Pm5LegacyConfiguration $workspace '') -join [Environment]::NewLine) | Should -Match 'Storage version 7'
        { Complete-Pm5LegacyMigration $workspace 'Reviewed migration' } | Should -Throw '*Сначала сравните*'
        $workspace.migrationReview | Should -BeNullOrEmpty
        $preview = (Compare-Pm5LegacyConfiguration $workspace $old) -join "`n"
        $preview | Should -Match '\+unfinished'
        $preview | Should -Not -Match 'new master'
        $preview | Should -Not -Match 'AUTHORS'
        Invoke-Pm5Git $repo @('status','--porcelain') | Should -BeNullOrEmpty
        Invoke-Pm5Git $repo @('rev-parse','HEAD') | Should -BeExactly $master
        Mock Invoke-Pm5Designer { throw 'injected interruption' }
        [IO.File]::WriteAllText((Join-Path $target 'Configuration.xml'),'configuration')
        Invoke-Pm5Git $repo @('add','--','src/cf/Configuration.xml')
        Invoke-Pm5Git $repo @('commit','--quiet','-m','Configuration descriptor')
        Compare-Pm5LegacyConfiguration $workspace $old | Out-Null
        { Complete-Pm5LegacyMigration $workspace 'Reviewed migration' } | Should -Throw '*injected interruption*'
        $commit = $workspace.migrationReview.commit
        $workspace.phase | Should -BeExactly 'loading'
        [IO.File]::WriteAllText((Join-Path $base '1Cv8.1CD'),'partly updated')
        Restore-Pm5Workspace $workspace
        $workspace.phase | Should -BeExactly 'migration-review'
        [IO.File]::ReadAllText((Join-Path $base '1Cv8.1CD')) | Should -BeExactly 'original data'
        Mock Invoke-Pm5Designer { }
        Mock Export-Pm5NativeTree { }
        $script:OneCNativeOperationJournal = New-OneCNativeOperationJournal
        Complete-Pm5LegacyMigration $workspace 'Reviewed migration'
        $workspace.phase | Should -BeExactly 'ready'
        $workspace.loadedSha | Should -BeExactly $commit
        Invoke-Pm5Git $repo @('rev-parse','HEAD') | Should -BeExactly $commit
        [IO.File]::ReadAllText((Join-Path $target $file)) | Should -BeExactly 'unfinished'
        [IO.File]::ReadAllText((Join-Path $target 'Другой.xml')) | Should -BeExactly 'new master'
    }


    It 'lists reachable local launcher databases and skips stale and server entries' {
        $base = Join-Path $TestDrive 'База аналитика'
        [void][IO.Directory]::CreateDirectory($base)
        [IO.File]::WriteAllText((Join-Path $base '1Cv8.1CD'),'fixture')
        $list = Join-Path $TestDrive 'ibases.v8i'
        [IO.File]::WriteAllLines($list,[string[]]@(
            '[Локальная ИБ]',('Connect=File="' + $base + '";'),
            '[Старый путь]','Connect=File="K:\Архив";',
            '[Сервер]','Connect=Srvr="host";Ref="main";'
        ),[Text.UTF8Encoding]::new($true))

        $bases = @(Get-Pm5RegisteredFileBases -LauncherPath $list)
        $bases.Count | Should -Be 1
        $bases[0].name | Should -BeExactly 'Локальная ИБ'
        $bases[0].path | Should -BeExactly $base
    }

    It 'restores the last manually chosen database and saves a changed selection' {
        Add-Type -AssemblyName System.Windows.Forms,System.Drawing
        . (Join-Path $repository 'scripts/pm5-workspace/window.ps1')
        . (Join-Path $repository 'scripts/pm5-workspace/file-update-window.ps1')
        $preferences = Join-Path $TestDrive 'Параметры панели'
        $remembered = Join-Path $TestDrive 'Последняя файловая база'
        $next = Join-Path $TestDrive 'Другая файловая база'
        foreach ($folder in $remembered,$next) {
            [void][IO.Directory]::CreateDirectory($folder)
            [IO.File]::WriteAllText((Join-Path $folder '1Cv8.1CD'),'fixture')
        }
        Mock Get-Pm5RegisteredFileBases { [pscustomobject]@{name='Другая база';path=$next} }
        $selectionFile = Join-Path $preferences 'last-file-base.txt'
        Write-Utf8TextAtomic -Path $selectionFile -Value $remembered
        $form = [Windows.Forms.Form]::new()
        try {
            $page = [Windows.Forms.TabPage]::new()
            $view = New-Pm5FileUpdatePage -Page $page -Owner $form -PreferencesRoot $preferences
            $view.selectedPath | Should -BeExactly $remembered
            $view.actionEnabled | Should -BeTrue

            $baseSelector = $page.Controls[0].GetControlFromPosition(0,1).GetControlFromPosition(1,0)
            $baseSelector.SelectedIndex = 0
            Read-Utf8Text $selectionFile | Should -BeExactly $next
            $page.Dispose()
        } finally { $form.Dispose() }
    }

    It 'stores an encrypted login per database and replaces it when cleared' {
        $preferences = Join-Path $TestDrive 'Параметры входа'
        $first = Join-Path $TestDrive 'Одинаковое имя/База'
        $second = Join-Path $TestDrive 'Другая папка/База'
        $secretText = 'Пробный пароль 42!'
        $secret = ConvertTo-SecureString $secretText -AsPlainText -Force
        try { Save-Pm5FileUpdateLogin $preferences $first 'Пользователь 1С' $secret }
        finally { $secret.Dispose() }

        $path = Get-Pm5FileUpdateLoginPath $preferences $first
        Read-Utf8Text $path | Should -Not -Match ([regex]::Escape($secretText))
        $login = Read-Pm5FileUpdateLogin $preferences ($first.ToUpperInvariant() + '\')
        try {
            $login.user | Should -BeExactly 'Пользователь 1С'
            [Net.NetworkCredential]::new('', $login.password).Password | Should -BeExactly $secretText
        } finally { $login.password.Dispose() }
        (Read-Pm5FileUpdateLogin $preferences $second).user | Should -BeNullOrEmpty
        (Read-Pm5FileUpdateLogin $preferences $second).password | Should -BeNullOrEmpty

        Save-Pm5FileUpdateLogin $preferences $first 'Пользователь без пароля' $null
        $login = Read-Pm5FileUpdateLogin $preferences $first
        $login.user | Should -BeExactly 'Пользователь без пароля'
        $login.password | Should -BeNullOrEmpty
        Save-Pm5FileUpdateLogin $preferences $first '' $null
        (Read-Pm5FileUpdateLogin $preferences $first).user | Should -BeNullOrEmpty
    }

    It 'pins a Jenkins build and rejects changed artifact bytes before applying the package' {
        $root = Join-Path $TestDrive 'Комплект обновления'
        [void][IO.Directory]::CreateDirectory($root)
        $good = Join-Path $root 'expected.bin'
        [IO.File]::WriteAllText($good,'fixture')
        $hash = (Get-FileHash -LiteralPath $good).Hash.ToLowerInvariant()
        $metadata = @{
            schemaVersion=1; kind='1c-file-base-update'; build=17; product='PM5 КОРП'; version='5.0.3.97'
            platform='8.3.27.2342'; uuid=$script:Pm5FileUpdateUuid; sourceCommit='c'*40
            files=@('configuration.cf','update-main.epf','update-deferred.epf' | ForEach-Object { @{name=$_; bytes=7; sha256=$hash} })
        } | ConvertTo-Json -Depth 5
        Mock Invoke-RestMethod { [pscustomobject]@{number=17; result='SUCCESS'} }
        Mock Invoke-WebRequest {
            param($Uri,$OutFile)
            if ($Uri -like '*/update.json') { [IO.File]::WriteAllText($OutFile,$metadata); return }
            if ($Uri -like '*/configuration.cf') { [IO.File]::WriteAllText($OutFile,'corrupt'); return }
            throw 'The verified configuration should have blocked the package.'
        }
        { Get-Pm5JenkinsFileUpdate -Destination $root } | Should -Throw '*контрольная сумма файла Jenkins configuration.cf*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Uri -like '*/17/artifact/local-update-17/configuration.cf' }
    }

    It 'rejects publication without a chosen build or with an unrelated accepted deployment' {
        $jenkinsfile = Read-Utf8Text (Join-Path $repository 'scripts/pm5-workspace/Jenkinsfile.local-update')
        $publish = [scriptblock]::Create(($jenkinsfile -split "'''")[1])
        $candidateReport = [pscustomobject]@{
            status='passed'; reportBuild=17; cfBuild=16; cfBytes=1024; node='testserv02_s1'; platform='8.3.27.2342'
            commit=('a'*40); sourceTree=('b'*40); workflowCommit=('c'*40); cfSha256=('d'*64)
        }
        $deploymentReport = [pscustomobject]@{
            status='passed'; build='19'; sourceCommit=$candidateReport.commit; sourceTree=$candidateReport.sourceTree
            appliedVersion='5.0.3.97'; platform=$candidateReport.platform; node=$candidateReport.node
            workflowCommit=$candidateReport.workflowCommit; cfSha256=('e'*64); nativeReleased=$true
            deployment=@{main='passed';deferred='passed'}; xunit=@{accepted=$true}
        }
        Mock Invoke-RestMethod {
            if ($Uri -like '*/api/json?*') { return [pscustomobject]@{building=$false;result='SUCCESS'} }
            if ($Uri -like '*/17/artifact/pm5-pilot-candidate-17.json') { return $candidateReport }
            if ($Uri -like '*/19/artifact/pilot-server-deployment-19.json') { return $deploymentReport }
            throw ('Unexpected Jenkins URL: ' + $Uri)
        }
        $priorVerified,$priorDeployment,$priorNode = $env:VERIFIED_BUILD,$env:ACCEPTED_DEPLOYMENT,$env:NODE_NAME
        try {
            $env:VERIFIED_BUILD = $null
            $env:ACCEPTED_DEPLOYMENT = $null
            { & $publish } | Should -Throw '*Enter the two completed Jenkins build numbers*'
            Should -Invoke Invoke-RestMethod -Times 0 -Exactly

            $env:VERIFIED_BUILD = '17'
            $env:ACCEPTED_DEPLOYMENT = '19'
            $env:NODE_NAME = $candidateReport.node
            { & $publish } | Should -Throw '*verified candidate and the accepted deployment differ*'
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Uri -like '*/19/artifact/pilot-server-deployment-19.json' }
        } finally {
            $env:VERIFIED_BUILD = $priorVerified
            $env:ACCEPTED_DEPLOYMENT = $priorDeployment
            $env:NODE_NAME = $priorNode
        }
    }

    It 'keeps the existing database and proceeds after its session lock has been released' {
        $base = Join-Path $TestDrive 'Занятая база аналитика'
        [void][IO.Directory]::CreateDirectory($base)
        $database = Join-Path $base '1Cv8.1CD'
        [IO.File]::WriteAllText($database,'original')
        $holder = [IO.File]::Open($database,'Open','ReadWrite','ReadWrite')
        try {
            { Invoke-Pm5FileUpdate -DatabasePath $base } | Should -Throw '*Файловая база занята*'
        } finally { $holder.Dispose() }

        [IO.File]::ReadAllText($database) | Should -BeExactly 'original'
        [IO.File]::Exists((Join-Path $base '1Cv8.itl-update.lock')) | Should -BeFalse
        @(Get-ChildItem -LiteralPath $base -Force).Count | Should -Be 1
        { Invoke-Pm5FileUpdate -DatabasePath $base -ConfigurationPath (Join-Path $base 'missing.cf') } | Should -Throw '*Выберите готовый файл конфигурации*'
        [IO.File]::ReadAllText($database) | Should -BeExactly 'original'
    }

    It 'captures Windows PowerShell host and warning output without CLIXML' {
        $root = Join-Path $TestDrive 'Проверка журнала'
        [void][IO.Directory]::CreateDirectory($root)
        $childScript = Join-Path $root 'Пробный вывод.ps1'
        $driver = Join-Path $root 'check-output.ps1'
        $childCommand = @(
            'param([switch]$ReadUpdatePassword)'
            '[Console]::InputEncoding=[Text.UTF8Encoding]::new($false)'
            'if (-not $ReadUpdatePassword -or [Console]::ReadLine() -cne ''Тест 1!'' ) { throw ''Password did not round-trip'' }'
            'Write-Host ''Команда выполнена'''
            'Write-Warning ''Проверка журнала'''
        ) -join [Environment]::NewLine
        [IO.File]::WriteAllText($childScript,$childCommand,[Text.UTF8Encoding]::new($true))
        $command = @(
            'param([string]$WindowModule,[string]$ChildScript)'
            '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)'
            '. $WindowModule'
            '$child = Start-Pm5WorkspaceChild $ChildScript @{} -UpdatePassword ''Тест 1!'''
            'try {'
            '    if (-not $child.process.WaitForExit(15000) -or $child.process.ExitCode) { throw "Child process failed" }'
            '    $encoded = ($child.process.StartInfo.Arguments -split '' '')[-1]'
            '    $launch = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded))'
            '    [pscustomobject]@{output=$child.output.GetAwaiter().GetResult();errors=$child.errors.GetAwaiter().GetResult();launch=$launch} | ConvertTo-Json -Compress'
            '} finally { $child.process.Dispose() }'
        ) -join [Environment]::NewLine
        [IO.File]::WriteAllText($driver,$command,[Text.UTF8Encoding]::new($true))
        $window = Join-Path $repository 'scripts/pm5-workspace/window.ps1'
        $native = & powershell.exe -NoProfile -File $driver -WindowModule $window -ChildScript $childScript

        $LASTEXITCODE | Should -Be 0
        $streams = ($native -join [Environment]::NewLine) | ConvertFrom-Json
        $streams.output | Should -Match 'Команда выполнена'
        ($streams.output + $streams.errors) | Should -Match 'Проверка журнала'
        ($streams.output + $streams.errors) | Should -Not -Match 'CLIXML'
        ($streams.output + $streams.errors + $streams.launch) | Should -Not -Match 'Тест 1!'
    }
}
