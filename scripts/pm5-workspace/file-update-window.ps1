function New-Pm5FileUpdatePage {
    param([Windows.Forms.TabPage]$Page,[Windows.Forms.Form]$Owner,[string]$EntryPoint,[string]$RuntimeRoot,[string]$Platform,
        [string]$PreferencesRoot = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'ITL/1C-Panel'))
    $state = @{ child=$null; progress=''; backup=''; restoring=$false }
    $lastBasePath = Join-Path $PreferencesRoot 'last-file-base.txt'
    $startChild = ${function:Start-Pm5WorkspaceChild}
    $showLogin = ${function:Show-Pm5FileUpdateLogin}
    $readLogin = ${function:Read-Pm5FileUpdateLogin}
    $saveLogin = ${function:Save-Pm5FileUpdateLogin}
    $saveSelection = ${function:Write-Utf8TextAtomic}
    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.Dock = 'Fill'
    $layout.Padding = [Windows.Forms.Padding]::new(26)
    $layout.ColumnCount = 1
    $layout.RowCount = 3
    $null = $layout.RowStyles.Add([Windows.Forms.RowStyle]::new('AutoSize'))
    $null = $layout.RowStyles.Add([Windows.Forms.RowStyle]::new('AutoSize'))
    $null = $layout.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
    $Page.Controls.Add($layout)

    $intro = [Windows.Forms.Label]::new()
    $intro.AutoSize = $true
    $intro.Margin = [Windows.Forms.Padding]::new(4,4,4,16)
    $intro.Text = 'Выберите существующую файловую базу и нажмите «Обновить базу». Перед обновлением закройте её в 1С.'
    $layout.Controls.Add($intro,0,0)

    $card = [Windows.Forms.TableLayoutPanel]::new()
    $card.Dock = 'Fill'
    $card.AutoSize = $true
    $card.ColumnCount = 3
    $card.Padding = [Windows.Forms.Padding]::new(12)
    $card.BackColor = [Drawing.SystemColors]::Window
    $null = $card.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',135))
    $null = $card.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $null = $card.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',135))
    $layout.Controls.Add($card,0,1)

    $base = [Windows.Forms.ComboBox]::new()
    $base.Dock = 'Fill'
    $base.DropDownStyle = 'DropDownList'
    $base.DisplayMember = 'name'
    $base.AccessibleName = 'Файловая база'
    foreach ($item in (Get-Pm5RegisteredFileBases | Sort-Object name)) { $null = $base.Items.Add($item) }
    $browseBase = New-Pm5Button 'Выбрать папку…' 'SelectBase'
    $basePath = [Windows.Forms.TextBox]::new()
    $basePath.ReadOnly = $true
    $basePath.Dock = 'Fill'
    $basePath.AccessibleName = 'Путь к базе'
    $card.Controls.Add($basePath,1,1)
    $card.SetColumnSpan($basePath,2)
    $source = [Windows.Forms.ComboBox]::new()
    $source.Dock = 'Fill'
    $source.DropDownStyle = 'DropDownList'
    $source.Items.AddRange(@('PM5 КОРП · Jenkins (пилот)','Файл CF с компьютера'))
    $source.SelectedIndex = 0
    $browseCf = New-Pm5Button 'Выбрать CF…' 'SelectConfiguration'
    $cfPath = [Windows.Forms.TextBox]::new()
    $cfPath.ReadOnly = $true
    $cfPath.Dock = 'Fill'
    $cfPath.AccessibleName = 'Путь к файлу CF'
    $cfPath.Visible = $false
    $card.Controls.Add($cfPath,1,3)
    $card.SetColumnSpan($cfPath,2)
    foreach ($field in @(@('Файловая база',$base,$browseBase,0),@('Источник',$source,$browseCf,2))) {
        $label = [Windows.Forms.Label]::new()
        $label.Text = $field[0]
        $label.TextAlign = 'MiddleLeft'
        $label.Dock = 'Fill'
        $field[1].AccessibleName = $field[0]
        $card.Controls.Add($label,0,$field[3])
        $card.Controls.Add($field[1],1,$field[3])
        $card.Controls.Add($field[2],2,$field[3])
    }
    $settings = [Windows.Forms.LinkLabel]::new()
    $settings.AutoSize = $true
    $settings.LinkColor = [Drawing.SystemColors]::HotTrack
    $settings.Text = 'Вход в базу…'
    $settings.Margin = [Windows.Forms.Padding]::new(3,8,3,3)
    $card.Controls.Add($settings,1,4)
    $update = New-Pm5Button 'Обновить базу' 'UpdateFile'
    $update.Font = [Drawing.Font]::new($Owner.Font,[Drawing.FontStyle]::Bold)
    $update.Margin = [Windows.Forms.Padding]::new(3,14,3,3)
    $card.Controls.Add($update,1,5)

    $footer = [Windows.Forms.FlowLayoutPanel]::new()
    $footer.Dock = 'Fill'
    $footer.FlowDirection = 'TopDown'
    $footer.WrapContents = $false
    $footer.Padding = [Windows.Forms.Padding]::new(4,14,4,0)
    $layout.Controls.Add($footer,0,2)
    $status = [Windows.Forms.Label]::new()
    $status.MaximumSize = [Drawing.Size]::new(720,0)
    $status.AutoSize = $true
    $status.Text = 'Выберите базу из списка 1С или укажите её папку.'
    $footer.Controls.Add($status)
    $backup = [Windows.Forms.LinkLabel]::new()
    $backup.AutoSize = $true
    $backup.Text = 'Показать резервную копию'
    $backup.Visible = $false
    $footer.Controls.Add($backup)
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 300

    $refresh = {
        $manual = $source.SelectedIndex -eq 1
        $browseCf.Visible = $manual
        $cfPath.Visible = $manual
        $update.Enabled = -not $state.child -and $base.SelectedIndex -ge 0 -and (-not $manual -or [bool]$cfPath.Text)
        $settings.Enabled = -not $state.child -and $base.SelectedIndex -ge 0
        $basePath.Text = if ($base.SelectedItem) { $base.SelectedItem.path } else { '' }
    }.GetNewClosure()
    $selectBase = {
        param([string]$Folder)
        $path = [IO.Path]::GetFullPath($Folder)
        for ($i = 0; $i -lt $base.Items.Count; $i++) {
            if ($base.Items[$i].path.TrimEnd([char[]]'\/') -ieq $path.TrimEnd([char[]]'\/')) {
                $base.SelectedIndex = $i
                return
            }
        }
        $name = Split-Path $path -Leaf
        if (-not $name) { $name = $path }
        $base.SelectedIndex = $base.Items.Add([pscustomobject]@{name=$name;path=$path})
    }.GetNewClosure()
    $base.Add_SelectedIndexChanged({
        $backup.Visible = $false
        $status.Text = if ($base.SelectedIndex -ge 0) { 'Выберите источник обновления или сразу нажмите «Обновить базу».' }
            else { 'Выберите базу из списка 1С или укажите её папку.' }
        & $refresh
        if ($base.SelectedItem -and -not $state.restoring) {
            try { & $saveSelection -Path $lastBasePath -Value $base.SelectedItem.path }
            catch { $status.Text = 'Не удалось запомнить выбранную базу. Обновление по-прежнему доступно.' }
        }
    }.GetNewClosure())
    $source.Add_SelectedIndexChanged($refresh)
    $browseBase.Add_Click({
        $dialog = [Windows.Forms.FolderBrowserDialog]::new()
        try {
            if ($dialog.ShowDialog($Owner) -ne 'OK') { return }
            if (-not [IO.File]::Exists((Join-Path $dialog.SelectedPath '1Cv8.1CD'))) {
                $status.Text = 'В этой папке нет 1Cv8.1CD. Выберите папку существующей файловой базы.'
                return
            }
            & $selectBase $dialog.SelectedPath
        } finally { $dialog.Dispose() }
    }.GetNewClosure())
    $browseCf.Add_Click({
        $dialog = [Windows.Forms.OpenFileDialog]::new()
        $dialog.Filter = 'Конфигурация 1С (*.cf)|*.cf'
        try {
            if ($dialog.ShowDialog($Owner) -eq 'OK') { $cfPath.Text = $dialog.FileName; & $refresh }
        } finally { $dialog.Dispose() }
    }.GetNewClosure())
    $settings.Add_LinkClicked({
        $selectedPath = $base.SelectedItem.path
        $saved = $null
        $login = $null
        try {
            $saved = & $readLogin $PreferencesRoot $selectedPath
            $login = & $showLogin $Owner $saved
            if ($login) {
                & $saveLogin $PreferencesRoot $selectedPath $login.user $login.password
                $status.Text = 'Данные входа для этой базы сохранены.'
            }
        } catch { $status.Text = 'Не удалось сохранить данные входа для этой базы. Откройте «Вход в базу…» и повторите.' }
        finally {
            if ($saved -and $saved.password) { $saved.password.Dispose() }
            if ($login -and $login.password) { $login.password.Dispose() }
        }
    }.GetNewClosure())
    $backup.Add_LinkClicked({
        if ($state.backup) { Start-Process explorer.exe -ArgumentList ('/select,"' + $state.backup + '"') }
    }.GetNewClosure())
    $update.Add_Click({
        $login = $null
        $state.progress = ''
        try {
            $login = & $readLogin $PreferencesRoot $base.SelectedItem.path
            if ($login.needsReset) { throw 'Сохранённые данные входа недоступны. Откройте «Вход в базу…» и сохраните их заново.' }
            $state.progress = [IO.Path]::GetTempFileName()
            $parameters = @{ WorkspaceAction='UpdateFile'; DatabasePath=$base.SelectedItem.path; InfoBaseUser=$login.user
                WorkflowRoot=$RuntimeRoot; PlatformPath=$Platform; ProgressPath=$state.progress }
            if ($source.SelectedIndex -eq 1) { $parameters.ConfigurationPath = $cfPath.Text }
            $password = if ($login.password) { [Net.NetworkCredential]::new('', $login.password).Password } else { '' }
            $state.child = & $startChild $EntryPoint $parameters -UpdatePassword $password
            foreach ($control in $base,$browseBase,$source,$browseCf,$settings,$update) { $control.Enabled = $false }
            $backup.Visible = $false
            $status.Text = 'Подготавливаю обновление…'
            $timer.Start()
        } catch {
            if ($state.progress) { [IO.File]::Delete($state.progress) }
            $status.Text = $_.Exception.Message
        } finally {
            if ($login -and $login.password) { $login.password.Dispose() }
        }
    }.GetNewClosure())
    $timer.Add_Tick({
        $child = $state.child
        if (-not $child.process.HasExited) {
            $progress = Get-Content -LiteralPath $state.progress -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($progress) { $status.Text = $progress }
            return
        }
        $timer.Stop()
        $state.child = $null
        try {
            if ($child.process.ExitCode) {
                $status.Text = $child.errors.GetAwaiter().GetResult().Trim()
                return
            }
            $output = $child.output.GetAwaiter().GetResult()
            $result = (($output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -Last 1) | ConvertFrom-Json)
            $status.Text = 'База обновлена. Версия ' + $result.previous + ' → ' + $result.version + '.'
            if ($result.build) { $status.Text += ' Сборка Jenkins №' + $result.build + '. Данные обновлены.' }
            elseif (-not $result.dataUpdated) { $status.Text += ' Откройте базу в 1С, чтобы завершить обновление данных, если приложение это предложит.' }
            $state.backup = $result.backup
            $backup.Visible = $true
        } catch { $status.Text = $_.Exception.Message }
        finally {
            $child.process.Dispose()
            [IO.File]::Delete($state.progress)
            foreach ($control in $base,$browseBase,$source,$browseCf,$settings) { $control.Enabled = $true }
            & $refresh
        }
    }.GetNewClosure())
    $Owner.Add_FormClosing({
        param($sender,$eventArgs)
        if ($state.child) { $eventArgs.Cancel = $true; $status.Text = 'Дождитесь завершения обновления перед закрытием панели.' }
    }.GetNewClosure())
    $Owner.Add_Disposed({ $timer.Dispose() }.GetNewClosure())
    if ([IO.File]::Exists($lastBasePath)) {
        try {
            $lastFolder = Read-Utf8Text $lastBasePath
            $state.restoring = $true
            if ($lastFolder -match '^[a-zA-Z]:[\\/]' -and [IO.File]::Exists((Join-Path $lastFolder '1Cv8.1CD'))) {
                & $selectBase $lastFolder
            }
        } catch { $status.Text = 'Не удалось восстановить выбор. Выберите файловую базу.' }
        finally { $state.restoring = $false }
    }
    & $refresh
    [pscustomobject]@{ sources=@($source.Items); action=$update.Text; actionEnabled=$update.Enabled
        registered=$base.Items.Count; selectedPath=$basePath.Text }
}

function Show-Pm5FileUpdateLogin {
    param([Windows.Forms.Form]$Owner,[hashtable]$Login)
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = 'Вход в файловую базу'
    $dialog.StartPosition = 'CenterParent'
    $dialog.ClientSize = [Drawing.Size]::new(450,202)
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $dialog.Font = $Owner.Font
    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.Dock = 'Fill'
    $layout.Padding = [Windows.Forms.Padding]::new(14)
    $layout.ColumnCount = 2
    $null = $layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',135))
    $null = $layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $dialog.Controls.Add($layout)
    $hint = [Windows.Forms.Label]::new()
    $hint.Text = 'Данные сохраняются для выбранной базы. Очистите поля для штатного входа 1С.'
    $hint.AutoSize = $true
    $hint.MaximumSize = [Drawing.Size]::new(410,0)
    $hint.Margin = [Windows.Forms.Padding]::new(3,3,3,12)
    $layout.Controls.Add($hint,0,0)
    $layout.SetColumnSpan($hint,2)
    $name = [Windows.Forms.TextBox]::new()
    $name.Text = $Login.user
    $password = [Windows.Forms.TextBox]::new()
    $password.UseSystemPasswordChar = $true
    if ($Login.password) { $password.Text = [Net.NetworkCredential]::new('', $Login.password).Password }
    foreach ($field in @(@('Пользователь 1С',$name,1),@('Пароль',$password,2))) {
        $label = [Windows.Forms.Label]::new()
        $label.AutoSize = $true
        $label.Text = $field[0]
        $layout.Controls.Add($label,0,$field[2])
        $field[1].AccessibleName = $field[0]
        $field[1].Dock = 'Top'
        $layout.Controls.Add($field[1],1,$field[2])
    }
    $buttons = [Windows.Forms.FlowLayoutPanel]::new()
    $buttons.Dock = 'Fill'
    $buttons.FlowDirection = 'RightToLeft'
    $layout.Controls.Add($buttons,0,3)
    $layout.SetColumnSpan($buttons,2)
    $cancel = New-Pm5Button 'Отмена' ''
    $cancel.DialogResult = 'Cancel'
    $ok = New-Pm5Button 'Сохранить' ''
    $ok.DialogResult = 'OK'
    $buttons.Controls.AddRange(@($cancel,$ok))
    $dialog.AcceptButton = $ok
    $dialog.CancelButton = $cancel
    try {
        if ($dialog.ShowDialog($Owner) -eq 'OK') {
            $secret = if ($password.TextLength) { ConvertTo-SecureString $password.Text -AsPlainText -Force }
            @{user=$name.Text.Trim();password=$secret}
        }
    } finally { $dialog.Dispose() }
}
