# Windows Forms surface for the same commands used by the CLI.
function New-Pm5Button {
    param([string]$Text,[string]$Operation)
    $button = [Windows.Forms.Button]::new()
    $button.Text = $Text
    $button.Tag = $Operation
    $button.AutoSize = $true
    $button.Height = 34
    $button.Margin = [Windows.Forms.Padding]::new(0,0,8,7)
    $button
}

function Show-Pm5SetupDialog {
    param([Windows.Forms.Form]$Owner,[string]$Origin,[string]$RuntimeRoot,[string]$Platform,[string]$DefaultCatalog,[switch]$Smoke)
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = 'Развернуть рабочее место PM5'
    $dialog.StartPosition = 'CenterParent'
    $dialog.ClientSize = [Drawing.Size]::new(720,455)
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $grid = [Windows.Forms.TableLayoutPanel]::new()
    $grid.Dock = 'Fill'
    $grid.Padding = [Windows.Forms.Padding]::new(14)
    $grid.ColumnCount = 3
    $null = $grid.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',170))
    $null = $grid.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $null = $grid.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',96))
    $dialog.Controls.Add($grid)
    $user = [Environment]::UserName -replace '[^a-zA-Z0-9._-]','-'
    $pin = ''
    try { $pin = Invoke-Pm5Git $RuntimeRoot @('rev-parse','HEAD') } catch { }
    $fields = @(
        @{key='Name';label='Рабочее место';value='PM5 КОРП'},
        @{key='Origin';label='Репозиторий GitLab';value=$Origin},
        @{key='Branch';label='Рабочая ветка';value=('codex/pm5-' + $user.ToLowerInvariant())},
        @{key='SourceKind';label='Источник данных';options=@('Демобаза проекта','Тестовый снимок','Файловая ИБ','Файл DT')},
        @{key='SourcePath';label='Папка ИБ или DT';value='';browse='seed'},
        @{key='CatalogPath';label='Каталог снимков JSON';value=$DefaultCatalog;browse='file'},
        @{key='WorkflowRoot';label='Каталог ITL Workflow';value=$RuntimeRoot;browse='folder'},
        @{key='WorkflowPin';label='Закреплённый SHA ITL';value=$pin},
        @{key='PlatformPath';label='Конфигуратор 1С';value=$Platform;browse='file'},
        @{key='InfoBaseUser';label='Пользователь базы';value='Администратор'}
    )
    $controls = @{}
    for ($i=0; $i -lt $fields.Count; $i++) {
        $field = $fields[$i]
        $null = $grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',38))
        $label = [Windows.Forms.Label]::new()
        $label.Text = $field.label
        $label.TextAlign = 'MiddleLeft'
        $label.Dock = 'Fill'
        $grid.Controls.Add($label,0,$i)
        if ($field.options) {
            $input = [Windows.Forms.ComboBox]::new()
            $input.DropDownStyle = 'DropDownList'
            $input.Items.AddRange($field.options)
            $input.SelectedIndex = 0
        } else {
            $input = [Windows.Forms.TextBox]::new()
            $input.Text = $field.value
        }
        $input.AccessibleName = $field.label
        $input.Dock = 'Fill'
        $controls[$field.key] = $input
        $grid.Controls.Add($input,1,$i)
        if ($field.browse) {
            $button = New-Pm5Button 'Обзор…' $field.browse
            $button.Tag = $field
            $button.Add_Click({
                param($sender,$eventArgs)
                $f = $sender.Tag
                if ($f.browse -eq 'folder' -or ($f.browse -eq 'seed' -and $controls.SourceKind.SelectedIndex -eq 2)) {
                    $picker = [Windows.Forms.FolderBrowserDialog]::new()
                    try {
                        if ($picker.ShowDialog($dialog) -eq 'OK') { $controls[$f.key].Text = $picker.SelectedPath }
                    } finally { $picker.Dispose() }
                } else {
                    $picker = [Windows.Forms.OpenFileDialog]::new()
                    $picker.Filter = if ($f.key -eq 'SourcePath') { 'Выгрузка 1С (*.dt)|*.dt' } elseif ($f.key -eq 'CatalogPath') { 'Каталог JSON (*.json)|*.json' } else { 'Конфигуратор 1С (1cv8.exe)|1cv8.exe' }
                    try {
                        if ($picker.ShowDialog($dialog) -eq 'OK') { $controls[$f.key].Text = $picker.FileName }
                    } finally { $picker.Dispose() }
                }
            })
            $grid.Controls.Add($button,2,$i)
        }
    }
    $actions = [Windows.Forms.FlowLayoutPanel]::new()
    $actions.Dock = 'Fill'
    $actions.Padding = [Windows.Forms.Padding]::new(0,8,0,0)
    $ok = New-Pm5Button 'Развернуть' ''
    $ok.DialogResult = 'OK'
    $cancel = New-Pm5Button 'Отмена' ''
    $cancel.DialogResult = 'Cancel'
    $actions.Controls.AddRange(@($ok,$cancel))
    $grid.Controls.Add($actions,1,$fields.Count)
    $grid.SetColumnSpan($actions,2)
    $dialog.AcceptButton = $ok
    $dialog.CancelButton = $cancel
    try {
        if ($Smoke) {
            $dialog.CreateControl()
            return [pscustomobject]@{title=$dialog.Text;fields=[string[]]$controls.Keys;sourceTypes=@($controls.SourceKind.Items)}
        }
        if ($dialog.ShowDialog($Owner) -ne 'OK') { return }
        $result = @{
            SourceKind=@('Demo','Test','File','Dt')[$controls.SourceKind.SelectedIndex]
        }
        foreach ($field in $fields | Where-Object key -NE 'SourceKind') { $result[$field.key] = $controls[$field.key].Text.Trim() }
        $result
    } finally { $dialog.Dispose() }
}

function Start-Pm5WorkspaceChild {
    param([string]$Script,[hashtable]$Parameters)
    $parts = @("& '" + $Script.Replace("'","''") + "'")
    foreach ($key in $Parameters.Keys) {
        $parts += '-' + $key
        $parts += "'" + ([string]$Parameters[$key]).Replace("'","''") + "'"
    }
    $command = '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); try {' +
        ($parts -join ' ') + '; exit 0 } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }'
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh.exe' })
    $info.Arguments = '-NoProfile -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($info)
    [pscustomobject]@{ process=$process;output=$process.StandardOutput.ReadToEndAsync();errors=$process.StandardError.ReadToEndAsync() }
}

function Show-Pm5WorkspaceWindow {
    param([string]$Root,[string]$EntryPoint,[string]$DefaultOrigin,[string]$RuntimeRoot,[string]$DefaultPlatform,[string]$DefaultCatalog,[switch]$Smoke)
    Add-Type -AssemblyName System.Windows.Forms,System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = [Windows.Forms.Form]::new()
    $form.Text = 'Рабочие места PM5'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = [Drawing.Size]::new(980,650)
    $form.MinimumSize = [Drawing.Size]::new(860,610)
    $form.Font = [Drawing.Font]::new('Segoe UI',10)
    $grid = [Windows.Forms.TableLayoutPanel]::new()
    $grid.Dock = 'Fill'
    $grid.Padding = [Windows.Forms.Padding]::new(18)
    $grid.ColumnCount = 1
    $grid.RowCount = 5
    foreach ($height in @(44,46,99,93)) { $null = $grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$height)) }
    $null = $grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
    $form.Controls.Add($grid)
    $title = [Windows.Forms.Label]::new()
    $title.Text = 'Рабочие места PM5'
    $title.Font = [Drawing.Font]::new('Segoe UI Semibold',18)
    $title.AutoSize = $true
    $grid.Controls.Add($title,0,0)
    $selector = [Windows.Forms.TableLayoutPanel]::new()
    $selector.Dock = 'Fill'
    $selector.ColumnCount = 3
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',115))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',140))
    $list = [Windows.Forms.ComboBox]::new()
    $list.Dock = 'Top'
    $list.DropDownStyle = 'DropDownList'
    $list.AccessibleName = 'Зарегистрированные рабочие места'
    $selector.Controls.Add($list,0,0)
    $refresh = New-Pm5Button 'Обновить список' 'List'
    $create = New-Pm5Button 'Развернуть…' 'Setup'
    $selector.Controls.Add($refresh,1,0)
    $selector.Controls.Add($create,2,0)
    $grid.Controls.Add($selector,0,1)
    $summary = [Windows.Forms.Label]::new()
    $summary.Dock = 'Fill'
    $summary.AutoEllipsis = $true
    $summary.AccessibleName = 'Состояние и версии рабочего места'
    $grid.Controls.Add($summary,0,2)
    $operations = [Windows.Forms.FlowLayoutPanel]::new()
    $operations.Dock = 'Fill'
    $grid.Controls.Add($operations,0,3)
    $buttons = @($refresh,$create)
    foreach ($item in @(
        @('Получить из GitLab','Receive'),@('Загрузить в ИБ','Load'),@('Конфигуратор','Designer'),
        @('Выгрузить XML','Export'),@('Посмотреть diff','Diff'),@('Коммит…','Commit'),@('Отправить ветку','Push'),
        @('Открыть GitLab','GitLab'),@('Открыть папку','Folder'),@('Восстановить','Recover')
    )) {
        $button = New-Pm5Button $item[0] $item[1]
        $operations.Controls.Add($button)
        $buttons += $button
    }
    $log = [Windows.Forms.TextBox]::new()
    $log.Dock = 'Fill'
    $log.Multiline = $true
    $log.ReadOnly = $true
    $log.ScrollBars = 'Both'
    $log.WordWrap = $false
    $log.Font = [Drawing.Font]::new('Consolas',10)
    $log.AccessibleName = 'Журнал операций'
    $grid.Controls.Add($log,0,4)
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 250
    $state = @{ child=$null; installed=@(); timer=$timer; started=[datetime]::MinValue; operation='' }
    $operationNames = @{
        Setup='Развёртывание';Receive='Получение обновлений';Load='Загрузка в ИБ';Designer='Конфигуратор'
        Export='Выгрузка XML';Diff='Разница XML';Commit='Коммит';Push='Отправка ветки';Recover='Восстановление'
    }

    function Update-Pm5WindowState {
        $selectedIndex = $list.SelectedIndex
        $installed = $state.installed
        $item = if ($selectedIndex -ge 0 -and $selectedIndex -lt $installed.Count) { $installed[$selectedIndex] }
        $status = if ($item) { Get-Pm5WorkspaceStatus $item }
        $summary.Text = if ($status) {
            $phase = if ($status.busy) { 'Выполняется операция' } else {
                @{ready='Готово';preparing='Развёртывание прервано';loading='Незавершённая загрузка';exporting='Незавершённая выгрузка'}[$status.phase]
            }
            @('Ветка ' + $status.branch + '   |   ' + $phase + $(if($status.dirty){'   |   Есть изменения Git'}),
              'Git ' + $status.head + '   |   ИБ ' + $status.loadedSha,
              'ITL ' + $status.installedWorkflow + '   |   Закрепление ' + $status.pinnedWorkflow,
              'ИБ ' + $status.infobase + $(if($item.seedVersion){'   |   Снимок ' + $item.seedVersion + ', ' + $item.seedDate})) -join [Environment]::NewLine
        } else { 'Разверните проект из демобазы, тестового снимка, файловой ИБ или DT.' }
        foreach ($button in $buttons) {
            $button.Enabled = -not $state.child -and (
                $button.Tag -in @('List','Setup') -or
                ($item -and (($button.Tag -in @('Folder','GitLab')) -or
                ($button.Tag -eq 'Recover' -and $item.pending) -or
                ($button.Tag -ne 'Recover' -and $item.phase -eq 'ready')))
            )
        }
    }

    function Update-Pm5WorkspaceList {
        $selected = if ($list.SelectedIndex -ge 0 -and $list.SelectedIndex -lt $state.installed.Count) { $state.installed[$list.SelectedIndex].id }
        $state.installed = @(Get-Pm5Workspaces $Root | Sort-Object name,branch)
        $list.Items.Clear()
        $newIndex = 0
        foreach ($item in $state.installed) {
            $i = $list.Items.Add($item.name + '  |  ' + $item.branch)
            if ($item.id -ceq $selected) { $newIndex = $i }
        }
        if ($list.Items.Count) { $list.SelectedIndex = $newIndex }
        Update-Pm5WindowState
    }
    $list.Add_SelectedIndexChanged({
        Update-Pm5WindowState
        if ($list.SelectedIndex -ge 0 -and -not $state.child) {
            $selected = $state.installed[$list.SelectedIndex]
            if ($selected.lastError) { $log.Text = $selected.lastError }
        }
    })
    foreach ($button in $buttons) {
        $button.Add_Click({
            param($sender,$eventArgs)
            $operation = [string]$sender.Tag
            try {
                if ($operation -eq 'List') { Update-Pm5WorkspaceList; return }
                if ($state.child) { return }
                $input = @{WorkspaceAction=$operation;WorkspaceRoot=$Root}
                if ($operation -eq 'Setup') {
                    $settings = Show-Pm5SetupDialog $form $DefaultOrigin $RuntimeRoot $DefaultPlatform $DefaultCatalog
                    if (-not $settings) { return }
                    foreach ($key in $settings.Keys) { $input[$key]=$settings[$key] }
                } else {
                    if ($list.SelectedIndex -lt 0) { return }
                    $selected = $state.installed[$list.SelectedIndex]
                    if ($operation -eq 'Folder') { [Diagnostics.Process]::Start('explorer.exe',('"' + (Join-Path $selected.path 'src') + '"')) | Out-Null; return }
                    if ($operation -eq 'GitLab') {
                        $project = (Get-Pm5RepositoryUrl $selected.origin) -replace '\.git$',''
                        $url = $project + '/-/merge_requests/new?merge_request%5Bsource_branch%5D=' + [Uri]::EscapeDataString($selected.branch)
                        Start-Process $url
                        return
                    }
                    $input.WorkspaceId=$selected.id
                    if ($operation -eq 'Commit') {
                        Add-Type -AssemblyName Microsoft.VisualBasic
                        $message = [Microsoft.VisualBasic.Interaction]::InputBox('Сообщение коммита','Коммит XML','')
                        if (-not $message.Trim()) { return }
                        $input.Message=$message
                    }
                }
                $log.Text = $operationNames[$operation] + '…'
                $state.child = Start-Pm5WorkspaceChild $EntryPoint $input
                $state.started = Get-Date
                $state.operation = $operation
                Update-Pm5WindowState
                $timer.Start()
            } catch { $log.Text = $_.Exception.Message }
        })
    }
    $timer.Add_Tick({
        if (-not $state.child.process.HasExited) {
            $elapsed = [int]((Get-Date) - $state.started).TotalSeconds
            $log.Text = $operationNames[$state.operation] + '… ' + $elapsed + ' с'
            return
        }
        $timer.Stop()
        $child = $state.child
        $state.child = $null
        try {
            $status = if ($child.process.ExitCode) { 'Ошибка операции' } else { 'Операция завершена' }
            $log.Text = @($status,$child.output.GetAwaiter().GetResult(),$child.errors.GetAwaiter().GetResult()) -join [Environment]::NewLine
        } finally { $child.process.Dispose() }
        Update-Pm5WorkspaceList
    })
    $form.Add_FormClosing({
        param($sender,$e)
        if ($state.child) {
            $e.Cancel = $true
            $log.AppendText([Environment]::NewLine + 'Дождитесь окончания операции перед закрытием панели.')
        }
    })
    try {
        Update-Pm5WorkspaceList
        if ($Smoke) {
            $form.CreateControl()
            $setup = Show-Pm5SetupDialog $form $DefaultOrigin $RuntimeRoot $DefaultPlatform $DefaultCatalog -Smoke
            $childTransport = $null
            if ($list.SelectedIndex -ge 0) {
                $selected = $state.installed[$list.SelectedIndex]
                $probe = Start-Pm5WorkspaceChild $EntryPoint @{WorkspaceAction='Status';WorkspaceRoot=$Root;WorkspaceId=$selected.id}
                try {
                    if (-not $probe.process.WaitForExit(15000) -or $probe.process.ExitCode) { throw 'Проверка запуска команды панели не завершилась успешно.' }
                    $reply = $probe.output.GetAwaiter().GetResult() | ConvertFrom-Json
                    if ($reply.id -cne $selected.id -or $reply.directory -cne $selected.path) { throw 'Команда панели изменила путь рабочего места.' }
                    $childTransport = $true
                } finally { $probe.process.Dispose() }
            }
            [pscustomobject]@{form=$form.Text;workspaces=$list.Items.Count;selection=$summary.Text;setup=$setup;childTransport=$childTransport;buttons=@($buttons | ForEach-Object Tag)} | ConvertTo-Json -Depth 5
        } else { $null = $form.ShowDialog() }
    } finally { $timer.Dispose(); $form.Dispose() }
}
