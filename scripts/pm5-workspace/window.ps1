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
    param([Windows.Forms.Form]$Owner,[string]$Origin,[string]$RuntimeRoot,[string]$Platform,[string]$DefaultCatalog,[switch]$Smoke,[switch]$Migration)
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = if ($Migration) { 'Перенести существующую ИБ' } else { 'Развернуть локальный проект 1С' }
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
    if (-not $Origin -and $DefaultCatalog) {
        $Origin = (Get-Content -Raw -Encoding UTF8 -LiteralPath $DefaultCatalog | ConvertFrom-Json).origin
    }
    $sourceValues = if ($Migration) { @('File','Dt') } else { @('Demo','Test','File','Dt') }
    $sourceLabels = @{Demo='Демобаза проекта'; Test='Тестовый снимок'; File='Файловая ИБ'; Dt='Файл DT'}
    $fields = @(
        @{key='Name';label='Название проекта';value=''},
        @{key='Origin';label='Репозиторий GitLab';value=$Origin},
        @{key='Branch';label='Рабочая ветка';value=('dev/' + $user.ToLowerInvariant())},
        @{key='SourceKind';label='Источник данных';options=@($sourceValues | ForEach-Object { $sourceLabels[$_] })},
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
            $input.SelectedIndex = if ($DefaultCatalog -or $Migration) { 0 } else { 2 }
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
                if ($f.browse -eq 'folder' -or ($f.browse -eq 'seed' -and $sourceValues[$controls.SourceKind.SelectedIndex] -eq 'File')) {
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
    $ok = New-Pm5Button $(if ($Migration) { 'Скопировать ИБ' } else { 'Развернуть' }) ''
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
            return [pscustomobject]@{
                title=$dialog.Text; fields=[string[]]$controls.Keys; sourceTypes=@($controls.SourceKind.Items)
                projectName=$controls.Name.Text; origin=$controls.Origin.Text; branch=$controls.Branch.Text
            }
        }
        if ($dialog.ShowDialog($Owner) -ne 'OK') { return }
        $result = @{
            SourceKind=$sourceValues[$controls.SourceKind.SelectedIndex]
        }
        foreach ($field in $fields | Where-Object key -NE 'SourceKind') { $result[$field.key] = $controls[$field.key].Text.Trim() }
        $result
    } finally { $dialog.Dispose() }
}

function Start-Pm5WorkspaceChild {
    param([string]$Script,[hashtable]$Parameters,[string]$UpdatePassword)
    $parts = @("& '" + $Script.Replace("'","''") + "'")
    foreach ($key in $Parameters.Keys) {
        $parts += '-' + $key
        $parts += "'" + ([string]$Parameters[$key]).Replace("'","''") + "'"
    }
    if ($UpdatePassword) { $parts += '-ReadUpdatePassword' }
    # Write text directly so Windows PowerShell does not serialize host and warning records.
    $command = @(
        '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)'
        '$ProgressPreference = "SilentlyContinue"'
        'try {'
        (($parts -join ' ') + ' *>&1 | ForEach-Object {')
        '    if ($_ -is [Management.Automation.WarningRecord]) { [Console]::WriteLine("Предупреждение — " + $_.Message) }'
        '    else { [Console]::WriteLine([string]$_) }'
        '}'
        'exit 0'
        '} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }'
    ) -join [Environment]::NewLine
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh.exe' })
    $info.Arguments = '-NoProfile -OutputFormat Text -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = [bool]$UpdatePassword
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    if ($UpdatePassword) {
        try {
            $inputWriter = [IO.StreamWriter]::new($process.StandardInput.BaseStream,[Text.UTF8Encoding]::new($false),1024,$true)
            try { $inputWriter.WriteLine($UpdatePassword) } finally { $inputWriter.Dispose() }
        } finally { $process.StandardInput.Close() }
    }
    [pscustomobject]@{ process=$process;output=$output;errors=$errors }
}

function Show-Pm5WorkspaceWindow {
    param([string]$Root,[string]$EntryPoint,[string]$DefaultOrigin,[string]$RuntimeRoot,[string]$DefaultPlatform,[string]$DefaultCatalog,[switch]$Smoke)
    Add-Type -AssemblyName System.Windows.Forms,System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = [Windows.Forms.Form]::new()
    $form.Text = 'Локальные проекты 1С'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = [Drawing.Size]::new(980,690)
    $form.MinimumSize = [Drawing.Size]::new(860,640)
    $form.Font = [Drawing.Font]::new('Segoe UI',10)
    . (Join-Path $PSScriptRoot 'file-update-preferences.ps1')
    . (Join-Path $PSScriptRoot 'file-update-window.ps1')
    $tabs = [Windows.Forms.TabControl]::new()
    $tabs.Dock = 'Fill'
    $updatePage = [Windows.Forms.TabPage]::new('Обновление базы')
    $development = [Windows.Forms.TabPage]::new('Разработка')
    $tabs.TabPages.AddRange(@($updatePage,$development))
    $form.Controls.Add($tabs)
    $tabs.SelectedIndex = 0
    $fileUpdate = New-Pm5FileUpdatePage $updatePage $form $EntryPoint $RuntimeRoot $DefaultPlatform
    $grid = [Windows.Forms.TableLayoutPanel]::new()
    $grid.Dock = 'Fill'
    $grid.Padding = [Windows.Forms.Padding]::new(18)
    $grid.ColumnCount = 1
    $grid.RowCount = 6
    foreach ($height in @(44,236,36,144,42)) { $null = $grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',$height)) }
    $null = $grid.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',100))
    $development.Controls.Add($grid)
    $selector = [Windows.Forms.TableLayoutPanel]::new()
    $selector.Dock = 'Fill'
    $selector.ColumnCount = 5
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',84))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',115))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',140))
    $null = $selector.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',156))
    $list = [Windows.Forms.ComboBox]::new()
    $list.Dock = 'Top'
    $list.DropDownStyle = 'DropDownList'
    $list.AccessibleName = 'Локальные проекты 1С'
    $selectorLabel = [Windows.Forms.Label]::new()
    $selectorLabel.Text = 'Проект'
    $selectorLabel.Dock = 'Fill'
    $selectorLabel.TextAlign = 'MiddleLeft'
    $selector.Controls.Add($selectorLabel,0,0)
    $selector.Controls.Add($list,1,0)
    $refresh = New-Pm5Button 'Обновить' 'List'
    $create = New-Pm5Button 'Развернуть…' 'Setup'
    $migrate = New-Pm5Button 'Перенести ИБ…' 'Migrate'
    $selector.Controls.Add($refresh,2,0)
    $selector.Controls.Add($create,3,0)
    $selector.Controls.Add($migrate,4,0)
    $grid.Controls.Add($selector,0,0)

    $details = [Windows.Forms.TableLayoutPanel]::new()
    $details.Dock = 'Fill'
    $details.Padding = [Windows.Forms.Padding]::new(8,4,8,2)
    $details.BackColor = [Drawing.SystemColors]::Window
    $details.ColumnCount = 2
    $null = $details.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',200))
    $null = $details.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
    $fieldLabels = [ordered]@{
        state='Состояние'; branch='Ветка Git'; infobase='Папка ИБ'; git='Коммит Git'; database='Коммит ИБ'
        workflow='Установленный ITL'; pinned='Закреплённый ITL'; source='Исходные данные'
    }
    $values = [ordered]@{}
    $row = 0
    foreach ($key in $fieldLabels.Keys) {
        $null = $details.RowStyles.Add([Windows.Forms.RowStyle]::new('Absolute',28))
        $label = [Windows.Forms.Label]::new()
        $label.Text = $fieldLabels[$key]
        $label.TextAlign = 'MiddleLeft'
        $label.Dock = 'Fill'
        $details.Controls.Add($label,0,$row)
        $value = [Windows.Forms.TextBox]::new()
        $value.Dock = 'Fill'
        $value.Margin = [Windows.Forms.Padding]::new(3,4,3,0)
        $value.ReadOnly = $true
        $value.BorderStyle = 'None'
        $value.BackColor = $details.BackColor
        $value.AccessibleName = $label.Text
        $details.Controls.Add($value,1,$row)
        $values[$key] = $value
        $row++
    }
    $grid.Controls.Add($details,0,1)
    $guidance = [Windows.Forms.Label]::new()
    $guidance.TextAlign = 'MiddleLeft'
    $guidance.Dock = 'Fill'
    $guidance.AccessibleName = 'Следующее действие'
    $grid.Controls.Add($guidance,0,2)
    $groups = [Windows.Forms.TableLayoutPanel]::new()
    $groups.Dock = 'Fill'
    $groups.RowCount = 1
    $groups.ColumnCount = 3
    foreach ($width in @(27,45,28)) {
        $null = $groups.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',$width))
    }
    $grid.Controls.Add($groups,0,3)
    $special = [Windows.Forms.FlowLayoutPanel]::new()
    $special.Dock = 'Fill'
    $grid.Controls.Add($special,0,4)
    $buttons = @($refresh,$create,$migrate)
    $tips = [Windows.Forms.ToolTip]::new()
    $diffDescription = 'Файлы конфигурации в src/cf сравниваются с последним локальным коммитом (HEAD). Правки в ИБ появятся здесь после выгрузки XML.'
    $actionDescriptions = @{
        List='Обновляет список проектов и сведения о выбранном проекте.'
        Setup='Создаёт рабочую ветку и отдельную базу из выбранного источника данных.'
        Migrate='Готовит копию существующей базы с незавершёнными правками для переноса из хранилища.'
        Diff=$diffDescription
        Push='Отправляет локальные коммиты в выбранную рабочую ветку GitLab.'
        GitLab='Открывает страницу проекта GitLab.'
        MergeRequest='Открывает в GitLab форму запроса на слияние выбранной ветки. Слияние выполняется в GitLab.'
        ReviewMigration='Сравнивает выгрузку старой ИБ с выбранным базовым коммитом и показывает предлагаемые правки.'
        ApplyMigration='Создаёт локальный коммит из проверенных правок и загружает его в копию ИБ.'
        Receive='Получает новые коммиты в рабочую ветку. База обновляется отдельной кнопкой.'
        Load='Применяет текущий коммит Git к рабочей базе.'
        Designer='Открывает Конфигуратор именно для выбранной рабочей базы.'
        Export='Выгружает правки из Конфигуратора в файлы текущей ветки.'
        Commit='Сохраняет выгруженные правки локальным коммитом.'
        Folder='Открывает папку файлов выбранного проекта.'
        Recover='Восстанавливает локальный проект после прерванной загрузки или выгрузки.'
    }
    $sections = @(
        @{ label='Обновить рабочую базу'; hint='Получите коммиты, затем примените их к базе.'
           actions=@(@('Получить из GitLab','Receive'),@('Загрузить в ИБ','Load')) },
        @{ label='Сохранить свои правки'; hint='Выгрузите правки из Конфигуратора, проверьте и отправьте коммит.'
           actions=@(@('Конфигуратор','Designer'),@('Выгрузить XML','Export'),@('Сравнить XML с коммитом','Diff'),@('Коммит…','Commit'),@('Отправить ветку','Push')) },
        @{ label='GitLab и файлы'; hint='После отправки ветки создайте запрос на слияние.'
           actions=@(@('Проект в GitLab','GitLab'),@('Новый merge request…','MergeRequest'),@('Открыть папку','Folder')) }
    )
    foreach ($button in $buttons) { $tips.SetToolTip($button,$actionDescriptions[$button.Tag]) }
    for ($index=0; $index -lt $sections.Count; $index++) {
        $section = $sections[$index]
        $box = [Windows.Forms.GroupBox]::new()
        $box.Text = $section.label
        $box.Dock = 'Fill'
        $box.Padding = [Windows.Forms.Padding]::new(6)
        $groups.Controls.Add($box,$index,0)
        $description = [Windows.Forms.Label]::new()
        $description.Text = $section.hint
        $description.Dock = 'Top'
        $description.Height = 36
        $layout = [Windows.Forms.FlowLayoutPanel]::new()
        $layout.Dock = 'Fill'
        $layout.AutoScroll = $true
        $box.Controls.Add($layout)
        $box.Controls.Add($description)
        foreach ($action in $section.actions) {
            $button = New-Pm5Button $action[0] $action[1]
            $tips.SetToolTip($button,$actionDescriptions[$action[1]])
            $layout.Controls.Add($button)
            $buttons += $button
        }
    }
    foreach ($action in @(@('Сверить старую ИБ…','ReviewMigration'),@('Применить перенос…','ApplyMigration'),@('Восстановить','Recover'))) {
        $button = New-Pm5Button $action[0] $action[1]
        $tips.SetToolTip($button,$actionDescriptions[$action[1]])
        $special.Controls.Add($button)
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
    $grid.Controls.Add($log,0,5)
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 250
    $state = @{ child=$null; installed=@(); timer=$timer; started=[datetime]::MinValue; operation='' }
    $operationNames = @{
        Setup='Развёртывание';Receive='Получение обновлений';Load='Загрузка в ИБ';Designer='Конфигуратор'
        Export='Выгрузка XML';Diff='Сравнение XML с последним локальным коммитом';Commit='Коммит';Push='Отправка ветки';Recover='Восстановление'
        Migrate='Копирование старой ИБ';ReviewMigration='Сверка старой ИБ';ApplyMigration='Применение переноса'
    }

    function Update-Pm5WindowState {
        $selectedIndex = $list.SelectedIndex
        $installed = $state.installed
        $item = if ($selectedIndex -ge 0 -and $selectedIndex -lt $installed.Count) { $installed[$selectedIndex] }
        $review = Get-StateValue $item 'migrationReview'
        $status = if ($item) { Get-Pm5WorkspaceStatus $item }
        foreach ($value in $values.Values) { $value.Text = '' }
        if ($status) {
            $values.state.Text = if ($status.busy) { 'Выполняется операция' } else {
                @{ready='Готово';preparing='Развёртывание прервано';loading='Незавершённая загрузка';exporting='Незавершённая выгрузка';'migration-review'='Старая ИБ скопирована · требуется сверка и применение'}[$status.phase]
            }
            if ($status.dirty) { $values.state.Text += ' · Есть незакоммиченные правки' }
            $values.branch.Text = $status.branch
            $values.infobase.Text = $status.infobase
            $values.git.Text = $status.head
            $values.database.Text = $status.loadedSha
            $values.workflow.Text = $status.installedWorkflow
            $values.pinned.Text = $status.pinnedWorkflow
            $values.source.Text = @{File='Файловая ИБ';Dt='Файл DT';Demo='Демобаза';Test='Тестовый снимок'}[[string]$item.sourceKind]
            if ($item.seedVersion) { $values.source.Text += ' · ' + $item.seedVersion + ', ' + $item.seedDate }
        } else { $values.state.Text = 'Нет развёрнутых проектов' }
        $guidance.Text = if (-not $item) { 'Выберите проект или нажмите «Развернуть…».' }
            elseif ($state.child -or $status.busy) { 'Дождитесь завершения операции над проектом.' }
            elseif ($item.pending) { 'Нажмите «Восстановить», чтобы вернуться к состоянию перед прерванной операцией.' }
            elseif ($item.phase -eq 'migration-review' -and (Get-StateValue $review 'commit')) { 'Проверьте разницу с опорным коммитом и нажмите «Применить перенос…».' }
            elseif ($item.phase -eq 'migration-review') { 'Нажмите «Сверить старую ИБ…» и выберите опорный коммит.' }
            elseif ($status.dirty) { 'Нажмите «Сравнить XML с коммитом», затем «Коммит…» и «Отправить ветку».' }
            elseif ($status.head -and $status.loadedSha -and $status.head -cne $status.loadedSha) { 'Коммит Git отличается от коммита базы. Для применения нажмите «Загрузить в ИБ».' }
            else { 'Чтобы начать правку, откройте «Конфигуратор». Для обновления сначала получите коммиты из GitLab.' }
        foreach ($button in $buttons) {
            if ($button.Tag -in @('ReviewMigration','ApplyMigration','Recover')) {
                $button.Visible = $item -and (($item.phase -eq 'migration-review' -and $button.Tag -ne 'Recover') -or ($item.pending -and $button.Tag -eq 'Recover'))
            }
            $button.Enabled = -not $state.child -and (
                $button.Tag -in @('List','Setup','Migrate') -or
                ($item -and (($button.Tag -in @('Folder','GitLab','MergeRequest')) -or
                ($button.Tag -eq 'Recover' -and $item.pending) -or
                ($item.phase -eq 'migration-review' -and
                    (($button.Tag -eq 'ReviewMigration' -and -not (Get-StateValue $review 'commit')) -or
                     ($button.Tag -in @('ApplyMigration','Diff') -and $review))) -or
                ($button.Tag -notin @('Recover','ReviewMigration','ApplyMigration') -and $item.phase -eq 'ready')))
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
                if ($operation -in @('Setup','Migrate')) {
                    $settings = Show-Pm5SetupDialog $form $DefaultOrigin $RuntimeRoot $DefaultPlatform $DefaultCatalog -Migration:($operation -eq 'Migrate')
                    if (-not $settings) { return }
                    foreach ($key in $settings.Keys) { $input[$key]=$settings[$key] }
                } else {
                    if ($list.SelectedIndex -lt 0) { return }
                    $selected = $state.installed[$list.SelectedIndex]
                    if ($operation -eq 'Folder') { [Diagnostics.Process]::Start('explorer.exe',('"' + (Join-Path $selected.path 'src') + '"')) | Out-Null; return }
                    if ($operation -in @('GitLab','MergeRequest')) {
                        Start-Process (Get-Pm5GitLabPage -Workspace $selected -NewMergeRequest:($operation -eq 'MergeRequest'))
                        return
                    }
                    $input.WorkspaceId=$selected.id
                    if ($operation -eq 'ReviewMigration') {
                        Add-Type -AssemblyName Microsoft.VisualBasic
                        $input.BaselineSha = [Microsoft.VisualBasic.Interaction]::InputBox(
                            'Укажите полный SHA коммита, соответствующего старой версии хранилища. Оставьте поле пустым, чтобы увидеть варианты из истории Git.',
                            'Сверка старой ИБ', (Get-StateValue (Get-StateValue $selected 'migrationReview') 'baseline' -Default '')).Trim()
                    }
                    if ($operation -in @('Commit','ApplyMigration')) {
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
            $output = $child.output.GetAwaiter().GetResult()
            $errors = $child.errors.GetAwaiter().GetResult()
            if ($state.operation -eq 'Diff' -and $list.SelectedIndex -ge 0 -and $state.installed[$list.SelectedIndex].phase -eq 'ready') {
                $status = $diffDescription
                if ($child.process.ExitCode) { $status += [Environment]::NewLine + 'Ошибка сравнения' }
                elseif (-not $output.Trim()) { $output = 'Незакоммиченных изменений в src/cf нет.' }
            }
            $log.Text = @($status,$output,$errors) -join [Environment]::NewLine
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
        if ($Smoke) { Update-Pm5WorkspaceList }
        $tabs.Add_SelectedIndexChanged({
            if ($tabs.SelectedTab -eq $development) {
                try { Update-Pm5WorkspaceList } catch { $log.Text = $_.Exception.Message }
            }
        })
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
                    if ($reply.id -cne $selected.id -or $reply.directory -cne $selected.path) { throw 'Команда панели изменила путь проекта.' }
                    $childTransport = $true
                } finally { $probe.process.Dispose() }
            }
            $fields = [ordered]@{}
            foreach ($key in $fieldLabels.Keys) { $fields[$fieldLabels[$key]] = $values[$key].Text }
            [pscustomobject]@{
                form=$form.Text; workspaces=$list.Items.Count
                selection=($fields.GetEnumerator() | ForEach-Object { $_.Key + ' ' + $_.Value }) -join [Environment]::NewLine
                details=$fields; setup=$setup; childTransport=$childTransport; buttons=@($buttons | ForEach-Object Tag)
                labels=@($buttons | ForEach-Object Text); diffDescription=$diffDescription
                tabs=@($tabs.TabPages | ForEach-Object Text); initialTab=$tabs.SelectedTab.Text
                developmentGroups=@($sections | ForEach-Object label); fileUpdate=$fileUpdate
            } | ConvertTo-Json -Depth 5
        } else { $null = $form.ShowDialog() }
    } finally { $timer.Dispose(); $tips.Dispose(); $form.Dispose() }
}
