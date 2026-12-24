# The page of a ready project. It shows what the owners of the workflow know and
# starts their commands. It changes no Git, infobase or lifecycle state itself.

function New-ItlPanelContext {
    return [pscustomobject]@{ operation = $null; queries = @{}; answers = @{}; installed = '' }
}

function Start-ItlPanelProcess {
    # Runs a workflow command of its own window-less process. It outlives the
    # page: nothing of the page is inherited, neither handles nor its settings.
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Script, [Parameter(Mandatory)][string[]]$Arguments, [hashtable]$Environment = @{})

    $runtime = Join-Path $script:ProjectRoot '.agent-1c/runtime/project-panel'
    New-Item -ItemType Directory -Force -Path $runtime | Out-Null
    $output = Join-Path $runtime ("{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $quote = { param($Text) "'" + ([string]$Text).Replace("'", "''") + "'" }
    # A helper takes named parameters; the runner reads its plain list after '--'.
    $line = @($Arguments | ForEach-Object { if ($Script -cne 'run-itl-command.ps1' -and $_ -cmatch '^-[A-Za-z][A-Za-z0-9]*$') { $_ } else { & $quote $_ } }) -join ' '
    $command = "`$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new(`$false); `$ProgressPreference = 'SilentlyContinue'; `$code = 1; " +
        # Commands name their failure on the error stream of a console nobody sees.
        "`$errors = [IO.StringWriter]::new(); [Console]::SetError(`$errors); `$global:LASTEXITCODE = 0; " +
        "try { & $(& $quote (Join-Path $script:Agent1cScriptRoot $Script)) $line *>&1 | ForEach-Object { `"`$_`" } | Out-File -LiteralPath $(& $quote $output) -Encoding utf8 -Width 32000; `$code = [int]`$LASTEXITCODE } " +
        "catch { `$_.Exception.Message | Out-File -LiteralPath $(& $quote $output) -Encoding utf8 -Append; `$code = 1 }; `$errors.ToString() | Out-File -LiteralPath $(& $quote $output) -Encoding utf8 -Append; exit `$code"
    # Another folder has its own .dev.env, and an imported value would win over it.
    $snapshot = [Environment]::GetEnvironmentVariables('Process')
    try {
        foreach ($entry in @(Get-ItlPanelSettingsFile -Root $script:ProjectRoot).values.GetEnumerator()) { [Environment]::SetEnvironmentVariable($entry.Key, $null, 'Process') }
        foreach ($name in $Environment.Keys) { [Environment]::SetEnvironmentVariable($name, [string]$Environment[$name], 'Process') }
        $process = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -WorkingDirectory $Root -PassThru -ArgumentList (Join-NativeCommandLineArguments -Arguments @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $command))
        # Keeps the exit code readable after the process ends.
        $null = $process.Handle
    } finally { Restore-ItlProcessEnvironment -Snapshot $snapshot }
    return [pscustomobject]@{ process = $process; output = $output; root = $Root; since = [DateTimeOffset]::Now }
}

function Read-ItlPanelOutput {
    param([Parameter(Mandatory)][object]$Run)
    $text = $(if (Test-Path -LiteralPath $Run.output -PathType Leaf) { Read-Utf8Text -Path $Run.output } else { '' })
    Remove-Item -LiteralPath $Run.output -Force -ErrorAction SilentlyContinue
    return $text.Trim()
}

function Request-ItlPanelAnswer {
    # Slow facts are asked in the background; the page shows them when they come.
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][string]$Key, [string]$Revision = '', [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string[]]$Arguments)

    if ($Context.queries.ContainsKey($Key) -or ($Context.answers.ContainsKey($Key) -and $Context.answers[$Key].revision -ceq $Revision)) { return }
    $Context.queries[$Key] = [pscustomobject]@{ revision = $Revision; root = $Root; arguments = $Arguments; run = $null }
}

function Update-ItlPanelQueries {
    param([Parameter(Mandatory)][object]$Context)

    $running = 0
    foreach ($key in @($Context.queries.Keys)) {
        $query = $Context.queries[$key]
        if ($null -eq $query.run) { continue }
        if (-not $query.run.process.HasExited) { $running++; continue }
        $text = Read-ItlPanelOutput -Run $query.run
        $answer = [pscustomobject]@{ revision = $query.revision; value = $null; error = '' }
        $data = @($text -split '\r?\n' | Where-Object { $_.StartsWith('{') })
        if ($data.Count) { try { $answer.value = $data[-1] | ConvertFrom-Json } catch { $answer.error = 'Ответ команды не прочитан.' } }
        elseif ($query.run.process.ExitCode -ne 0) { $answer.error = $(if ($text) { @($text -split '\r?\n')[-1] } else { 'Команда завершилась без объяснения.' }) }
        $Context.answers[$key] = $answer
        $Context.queries.Remove($key)
    }
    # Two helpers at once keep the computer usable; a running command goes first.
    if ($null -ne $Context.operation) { return }
    foreach ($key in @($Context.queries.Keys | Sort-Object)) {
        if ($running -ge 2) { return }
        $query = $Context.queries[$key]
        if ($null -ne $query.run) { continue }
        $query.run = Start-ItlPanelProcess -Root $query.root -Script 'agent-1c.ps1' -Arguments $query.arguments
        $running++
    }
}

function Get-ItlPanelState {
    param([Parameter(Mandatory)][object]$Context, [switch]$Refresh)

    Read-ProjectConfig
    $state = Get-ItlProjectStatus -SkipVerification
    if (-not $Context.installed) { $Context.installed = $state.workflow.commit }
    # The page and its server belong to the replaced package.
    $state.replaced = $Context.installed -cne $state.workflow.commit
    $running = @($state.operations | Where-Object { $_.status -ceq 'running' })
    $last = @($state.operations | Where-Object { $_.status -cne 'running' } | Sort-Object { $_.updatedAt } -Descending)
    $state.running = $null
    $state.last = $null
    if ($running.Count) { $state.running = $running[0] }
    if ($last.Count) { $state.last = $last[0] }
    if ($null -ne $Context.operation) {
        $operation = $Context.operation
        if (-not $operation.process.HasExited) {
            # The command has not reached its own record yet.
            if ($null -eq $state.running) { $state.running = [ordered]@{ action = $operation.action; root = $operation.root; branch = $operation.branch; status = 'running'; startedAt = $operation.since.ToString('o'); updatedAt = ''; phase = ''; detail = '' } }
        } else {
            $text = Read-ItlPanelOutput -Run $operation
            $recorded = $null -ne $state.last -and $state.last.updatedAt -and [DateTimeOffset]::Parse($state.last.updatedAt) -ge $operation.since
            if ($operation.process.ExitCode -ne 0 -and -not ($recorded -and $state.last.status -cne 'succeeded')) {
                $state.last = [ordered]@{ action = $operation.action; root = $operation.root; branch = $operation.branch; status = 'failed'; updatedAt = [DateTimeOffset]::Now.ToString('o'); error = $(if ($text.Length -gt 1200) { $text.Substring($text.Length - 1200) } else { $text }); requiredAction = ''; report = '' }
                $Context.answers['failure'] = $state.last
            } else { $Context.answers.Remove('failure') }
            $Context.operation = $null
            $Refresh = $true
        }
    } elseif ($Context.answers.ContainsKey('failure')) {
        if ($null -eq $state.last -or $state.last.updatedAt -lt $Context.answers['failure'].updatedAt) { $state.last = $Context.answers['failure'] }
    }
    if ($Refresh) { foreach ($key in @($Context.answers.Keys | Where-Object { $_ -like 'check|*' })) { $Context.answers.Remove($key) } }
    foreach ($folder in @($state.branches) + @($state.workplace) | Where-Object { $null -ne $_ }) {
        $key = "check|$($folder.root)"
        $folder.verification = $null
        $folder.opening = $Context.queries.ContainsKey("open|$($folder.root)")
        $folder.openError = $(if ($Context.answers.ContainsKey("open|$($folder.root)")) { $Context.answers["open|$($folder.root)"].error } else { '' })
        if ($folder.initialization -cne 'ready' -or -not (Test-Path -LiteralPath $folder.root -PathType Container)) { continue }
        if ($null -eq $state.running) { Request-ItlPanelAnswer -Context $Context -Key $key -Revision $folder.revision -Root $folder.root -Arguments @('-Action', 'status', '-Mode', 'json') }
        if ($Context.answers.ContainsKey($key)) {
            $answer = $Context.answers[$key]
            $folder.verification = $(if ($answer.error -or $null -eq $answer.value) { [ordered]@{ status = 'unknown'; reason = $answer.error } } else { $answer.value.verification })
        }
    }
    $state.pending = $Context.queries.Count -gt 0
    $state.Remove('operations')
    return $state
}

function Get-ItlPanelCommand {
    # One button is one existing command. Its own checks stay in force.
    param([Parameter(Mandatory)][object]$Page, [Parameter(Mandatory)][object]$State)

    $value = { param($Name) ([string](Get-ConfigValueFromObject -Object $Page -Path $Name -Default '')).Trim() }
    $action = & $value 'action'
    $name = & $value 'branch'
    $folder = @(@($State.branches) + @($State.workplace) | Where-Object { $name -and $null -ne $_ -and $_.name -ceq $name })
    if ($action -cin @('refresh-dev-branch', 'check-dev-branch', 'export-dev-branch-result', 'reset-dev-branch', 'delete-dev-branch')) {
        if ($folder.Count -ne 1) { throw "Ветка '$name' не найдена. Обновите страницу." }
        if ($action -cin @('reset-dev-branch', 'delete-dev-branch') -and (& $value 'confirm') -cne $name) { throw 'Подтвердите действие для этой ветки ещё раз.' }
        if ($folder[0].kind -ceq 'base' -and $action -cnotin @('check-dev-branch', 'export-dev-branch-result')) { throw 'Это действие есть только у веток.' }
    }
    $command = [pscustomobject]@{ action = $action; branch = $name; root = $script:ProjectRoot; arguments = @(); environment = @{} }
    switch -CaseSensitive ($action) {
        { $_ -cin @('new-dev-branch', 'new-extension-dev-branch') } {
            $new = & $value 'name'
            if ($new -cnotmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,49}$') { throw 'Название ветки: латинские буквы, цифры и дефис, до 50 знаков.' }
            if (@($State.branches | Where-Object { $_.name -ieq $new }).Count) { throw "Ветка '$new' уже есть." }
            $command.branch = $new
            $command.arguments = @('-DevBranchName', $new)
            if ($action -ceq 'new-extension-dev-branch') {
                $extension = & $value 'extension'
                $file = (& $value 'file').Trim('"')
                Assert-ExtensionInitName -Name $extension | Out-Null
                $command.arguments += @('-ExtensionName', $extension)
                if ($file) {
                    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or [IO.Path]::GetExtension($file) -ine '.cfe') { throw "Файл '$file' не найден или это не .cfe." }
                    $command.arguments += @('-ExtensionInitMode', 'Cfe', '-ExtensionSourcePath', $file)
                } else { $command.arguments += @('-ExtensionInitMode', 'Empty') }
            }
            # The page shows the progress, so the launcher needs no window.
            $command.environment = @{ ITL_AGENT_WINDOW_STYLE = 'Hidden' }
            break
        }
        { $_ -cin @('refresh-dev-branch', 'check-dev-branch', 'export-dev-branch-result', 'reset-dev-branch') } { $command.root = $folder[0].root; break }
        'delete-dev-branch' { $command.arguments = @('-DevBranchName', $name, '-ConfirmBranchDeletion'); break }
        'sync-master' {
            # The copy of a project without branches is taken again, with its changes lost.
            if ($null -ne $State.workplace -and (& $value 'confirm') -cne $State.workplace.name) { throw 'Подтвердите, что изменения в копии базы больше не нужны.' }
            break
        }
        'refresh-all-dev-branches' { break }
        'update-workflow' {
            $channel = & $value 'channel'
            if ($channel -cnotin @('master', 'develop')) { throw 'Выберите стабильные или предварительные версии.' }
            $command.environment = @{ ITL_WORKFLOW_REF = $channel }
            break
        }
        default { throw "Панель не умеет выполнять '$action'." }
    }
    return $command
}

function Start-ItlPanelOperation {
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][object]$Page)

    $state = Get-ItlPanelState -Context $Context
    if ($null -ne $state.running) { throw 'Сейчас уже идёт другая операция. Дождитесь её окончания.' }
    $command = Get-ItlPanelCommand -Page $Page -State $state
    $arguments = @(if ($command.action -cin @('new-dev-branch', 'new-extension-dev-branch')) { '-Windowed' }) + @('--', '-Action', $command.action) + $command.arguments
    # A person started it, so no running client can be detected from the process.
    $clients = @(Get-AgentTargets)
    if ($clients.Count) { $arguments += @('-AgentTarget', [string]$clients[0]) }
    $Context.answers.Remove('failure')
    $Context.operation = Start-ItlPanelProcess -Root $command.root -Script 'run-itl-command.ps1' -Arguments $arguments -Environment $command.environment
    $Context.operation | Add-Member -NotePropertyMembers @{ action = $command.action; branch = $command.branch }
    return [ordered]@{ started = $true }
}

# Settings in the words of a person; every other key is described by the reference.
$script:ItlPanelEasySettings = @(
    @{ group = 'База 1С'; key = 'IB_USER'; title = 'Пользователь'; hint = '' }
    @{ group = 'База 1С'; key = 'IB_PASSWORD'; title = 'Пароль'; hint = 'Пусто, если пароля нет' }
    @{ group = 'База 1С'; key = 'SOURCE_INFOBASE_PATH'; title = 'Исходная база'; hint = 'Меняется через мастер: для неё нужна новая копия' }
    @{ group = 'Проверки'; key = 'ITL_VANESSA_TESTING'; title = 'Тесты Vanessa'; hint = 'Проверяют работу в окнах 1С'; names = @{ auto = 'Запускать при проверке'; manual = 'Только по просьбе'; off = 'Не запускать' } }
    @{ group = 'Проверки'; key = 'ITL_YAXUNIT_TESTING'; title = 'Тесты YAxUnit'; hint = 'Проверяют код без окон'; names = @{ auto = 'Запускать при проверке'; manual = 'Только по просьбе'; off = 'Не запускать' } }
    @{ group = 'Проверки'; key = 'VERIFICATION_POLICY'; title = 'Результат без проверки'; hint = ''; names = @{ warn = 'Отдавать с предупреждением'; block = 'Не отдавать' } }
    @{ group = 'Окна и нагрузка'; key = 'ONEC_WINDOW_MODE'; title = 'Окна 1С при проверке'; hint = ''; names = @{ hidden = 'Скрывать'; visible = 'Показывать' } }
    @{ group = 'Окна и нагрузка'; key = 'ONEC_MAX_CONCURRENT_SESSIONS'; title = 'Сеансов 1С на одну базу'; hint = '0 снимает ограничение' }
    @{ group = 'Место на диске'; key = 'DEV_BRANCH_INFOBASE_ROOT'; title = 'Папка для копий баз'; hint = 'Действует для новых веток' }
    @{ group = 'Место на диске'; key = 'ITL_RESULT_ARTIFACT_KEEP_COUNT'; title = 'Сколько результатов хранить'; hint = 'На каждую ветку' }
)

function Get-ItlPanelSettingsFile {
    param([Parameter(Mandatory)][string]$Root)

    $path = Join-Path $Root '.dev.env'
    $values = [ordered]@{}
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return [pscustomobject]@{ path = $path; revision = ''; values = $values } }
    $revision = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    foreach ($line in @(Read-Utf8Lines -Path $path)) {
        if ($line -cnotmatch '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { continue }
        $name = $Matches[1]
        $value = $Matches[2].Trim()
        if ($value.Length -ge 2 -and $value[0] -ceq $value[-1] -and $value[0] -in @([char]'"', [char]"'")) { $value = $value.Substring(1, $value.Length - 2) }
        $values[$name] = $value
    }
    return [pscustomobject]@{ path = $path; revision = $revision; values = $values }
}

function Get-ItlPanelSettingRules {
    # The reference names the owner and the allowed values of every key.
    $path = Join-Path $script:ProjectRoot 'docs/itl-workflow/DEV-ENV-REFERENCE.ru.md'
    # These answer for the base, the client rules or the first setup and change only through their commands.
    $fixed = @('PLATFORM_PATH', 'INFOBASE_KIND', 'WORK_BASE', 'WORK_BASE_PATH', 'SOURCE_USES_REPOSITORY', 'SOURCE_INFOBASE_PATH', 'SOURCE_SERVER_NAME', 'SOURCE_INFOBASE_NAME',
        'SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE', 'AGENT_MODEL', 'BASE_CONFIGURATION_VERSION')
    $rules = [ordered]@{}
    foreach ($line in @(Read-Utf8Lines -Path $path)) {
        if (-not $line.StartsWith('| `')) { continue }
        $cells = @($line.Trim().Trim('|') -split ' \| ' | ForEach-Object { $_.Trim() })
        if ($cells.Count -lt 4) { continue }
        $names = @([regex]::Matches($cells[0], '`([A-Z][A-Z0-9_]*)`') | ForEach-Object { $_.Groups[1].Value })
        foreach ($name in $names) {
            $rule = [ordered]@{ key = $name; hint = ($cells[1] -replace '`', ''); allowed = ($cells[2] -replace '`', ''); type = 'text'; choices = @(); min = 0; max = 0; default = $(if ($cells[2] -cmatch 'default `([^`]+)`') { $Matches[1] } else { '' })
                editable = $cells[-1] -cmatch '\buser\b' -and $name -cnotin $fixed; secret = $name -cmatch 'PASSWORD|TOKEN|SECRET|PRIVATE|(^|_)KEY(_|$)' -or $cells[-1] -cmatch '\buser/secret\b' -and $name -cnotmatch 'USER$' }
            if ($names.Count -eq 1) {
                if ($cells[2] -cmatch '^((?:`[a-z][a-z0-9-]*`/)+`[a-z][a-z0-9-]*`)') { $rule.type = 'choice'; $rule.choices = @($Matches[1] -replace '`', '' -split '/') }
                elseif ($cells[2] -cmatch '^bool\b|default `(?:true|false)`') { $rule.type = 'choice'; $rule.choices = @('true', 'false') }
                elseif ($cells[2] -cmatch '(?:^|\s)`?(\d+)(?:\.\.|–)(\d+)`?' -and $name -cnotmatch 'PORT_RANGE$') { $rule.type = 'number'; $rule.min = [int]$Matches[1]; $rule.max = [int]$Matches[2] }
            }
            $rules[$name] = $rule
        }
    }
    return $rules
}

function Resolve-ItlPanelSettingsRoot {
    param([AllowEmptyString()][string]$Branch)

    if (-not $Branch) { return $script:ProjectRoot }
    $state = Read-DevBranchState -Name $Branch
    return [string](Get-StateValue $state 'worktreePath' $state.stateProjectRoot)
}

function Get-ItlPanelSettings {
    param([AllowEmptyString()][string]$Branch = '')

    $file = Get-ItlPanelSettingsFile -Root (Resolve-ItlPanelSettingsRoot -Branch $Branch)
    $rules = Get-ItlPanelSettingRules
    $easy = @{}
    foreach ($item in $script:ItlPanelEasySettings) { $easy[$item.key] = $item }
    $describe = {
        param($Rule)
        $value = [string]$file.values[$Rule.key]
        $item = [ordered]@{ key = $Rule.key; title = $Rule.key; hint = $Rule.hint; allowed = $Rule.allowed; type = $Rule.type; choices = @($Rule.choices | ForEach-Object { [ordered]@{ value = $_; name = $_ } }); min = $Rule.min; max = $Rule.max; default = $Rule.default
            editable = [bool]$Rule.editable; secret = [bool]$Rule.secret; saved = [bool]$value; value = $(if ($Rule.secret) { '' } else { $value }); group = '' }
        if ($easy.ContainsKey($Rule.key)) {
            $known = $easy[$Rule.key]
            $item.title = $known.title; $item.hint = $known.hint; $item.group = $known.group
            if ($known.ContainsKey('names')) { $item.choices = @($Rule.choices | ForEach-Object { [ordered]@{ value = $_; name = [string]$known.names[$_] } }) }
        }
        $item
    }
    return [ordered]@{
        branch = $Branch; path = $file.path; revision = $file.revision
        easy = @($script:ItlPanelEasySettings | Where-Object { $rules.Contains($_.key) } | ForEach-Object { & $describe $rules[$_.key] })
        other = @($rules.Values | Where-Object { $_.editable -and -not $easy.ContainsKey($_.key) } | ForEach-Object { & $describe $_ })
        # A key without a description may hold anything, so only its presence is told.
        service = @($file.values.Keys | Where-Object { -not $easy.ContainsKey($_) -and -not ($rules.Contains($_) -and $rules[$_].editable) } | ForEach-Object {
            [ordered]@{ key = $_; value = $(if (-not $file.values[$_]) { '' } elseif ($rules.Contains($_) -and -not $rules[$_].secret -and $file.values[$_] -cnotmatch '://[^/@]*:[^/@]*@') { $file.values[$_] } else { 'задано' }) } })
    }
}

function Save-ItlPanelSettings {
    param([Parameter(Mandatory)][object]$Page)

    $branch = [string](Get-ConfigValueFromObject $Page 'branch' '')
    $root = Resolve-ItlPanelSettingsRoot -Branch $branch
    if (Test-Agent1cLifecycleLockHeld -WorktreePath $root) { throw 'Сейчас идёт операция, которая читает эти настройки. Сохраните их после её окончания.' }
    $rules = Get-ItlPanelSettingRules
    $values = @{}
    foreach ($property in @($Page.values.PSObject.Properties)) {
        $key = $property.Name
        $value = [string]$property.Value
        if (-not $rules.Contains($key) -or -not $rules[$key].editable) { throw "Параметр $key здесь не меняется." }
        $rule = $rules[$key]
        if ($value -match '[\r\n\x00]') { throw "${key}: значение должно быть в одну строку." }
        if (-not $rule.secret) { $value = $value.Trim() }
        # An empty value returns the default of the workflow.
        if ($value) {
            if ($rule.type -ceq 'choice' -and $value -cnotin $rule.choices) { throw "${key}: допустимо $($rule.choices -join ', ')." }
            $number = 0
            if ($rule.type -ceq 'number' -and (-not [int]::TryParse($value, [ref]$number) -or $number -lt $rule.min -or $number -gt $rule.max)) { throw "${key}: нужно целое число от $($rule.min) до $($rule.max)." }
            # The reader trims the value and takes one pair of quotes away.
            if ($value -cne $value.Trim() -or ($value.Length -ge 2 -and $value[0] -ceq $value[-1] -and $value[0] -in @([char]'"', [char]"'"))) { $value = '"' + $value + '"' }
        }
        $values[$key] = $value
    }
    if ((Get-ItlPanelSettingsFile -Root $root).revision -cne [string](Get-ConfigValueFromObject $Page 'expected' '')) { throw 'ITL_PANEL_SETTINGS_CHANGED: файл .dev.env изменился, пока страница была открыта. Ничего не записано.' }
    if ($values.Count) { Invoke-InProjectContext -Root $root -ScriptBlock { Set-DotEnvValues -Values $values } }
    return (Get-ItlPanelSettings -Branch $branch)
}

function Show-ItlProjectPanel {
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) { throw "Проект в папке '$($script:ProjectRoot)' ещё не создан." }
    $main = Get-MainWorktreePath
    if ($main -ine $script:ProjectRoot) { Set-ProjectContext -Root $main }
    . Import-ItlSetupWizard
    . (Join-Path $script:Agent1cCoreRoot 'agent-1c.project-status.ps1')
    . (Join-Path $script:Agent1cCoreRoot 'agent-1c.components-page.ps1')
    # A helper of a closed panel may have left its answer here.
    Get-ChildItem -LiteralPath (Join-Path $script:ProjectRoot '.agent-1c/runtime/project-panel') -Filter '*.txt' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddDays(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue
    $context = New-ItlPanelContext
    $routes = @{
        '/api/state' = { param($Body, $Session) Get-ItlPanelState -Context $context -Refresh:([bool](Get-ConfigValueFromObject $Body 'refresh' $false)) }
        '/api/run' = { param($Body, $Session) Start-ItlPanelOperation -Context $context -Page $Body }
        '/api/open' = { param($Body, $Session)
            $root = Resolve-ItlPanelSettingsRoot -Branch $(if ($Body.kind -ceq 'base') { '' } else { [string]$Body.branch })
            $context.answers.Remove("open|$root")
            Request-ItlPanelAnswer -Context $context -Key "open|$root" -Root $root -Arguments @('-Action', 'open-infobase')
            [ordered]@{ started = $true } }
        '/api/reveal' = { param($Body, $Session)
            # Only a file that the workflow itself recorded as the result.
            $file = [string]$Body.file
            $status = Get-ItlProjectStatus -SkipVerification
            $known = @(@($status.branches) + @($status.workplace) + @($status.operations) | Where-Object { $null -ne $_ -and $_.resultPath } | ForEach-Object { $_.resultPath })
            if ($known -cnotcontains $file -or -not (Test-Path -LiteralPath $file)) { throw 'Файла результата уже нет. Получите результат ещё раз.' }
            Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$file`""
            [ordered]@{ ok = $true } }
        '/api/versions' = { param($Body, $Session)
            if ([bool](Get-ConfigValueFromObject $Body 'refresh' $false)) { $context.answers.Remove('versions') }
            Request-ItlPanelAnswer -Context $context -Key 'versions' -Root $script:ProjectRoot -Arguments @('-Action', 'status', '-Mode', 'versions')
            if ($context.answers.ContainsKey('versions')) { [ordered]@{ ready = $true; value = $context.answers['versions'].value; error = $context.answers['versions'].error } } else { [ordered]@{ ready = $false } } }
        '/api/settings' = { param($Body, $Session) Get-ItlPanelSettings -Branch ([string](Get-ConfigValueFromObject $Body 'branch' '')) }
        '/api/settings/save' = { param($Body, $Session) Save-ItlPanelSettings -Page $Body }
        '/api/parts/state' = { param($Body, $Session) Read-ProjectConfig; Get-ItlComponentsPageState }
        '/api/parts/preview' = { param($Body, $Session) Invoke-ItlComponentsPageRequest -Page $Body -Preview }
        '/api/parts/save' = { param($Body, $Session) Invoke-ItlComponentsPageRequest -Page $Body }
        '/api/restart' = { param($Body, $Session) $Session.outcome = 'restart'; [ordered]@{ ok = $true } }
    }
    $result = Invoke-ItlLocalPage -Html (Read-ItlLocalPageAsset -Name 'project-panel.html') -Routes $routes -Open {
        param($Url)
        Write-Host "Панель проекта открывается в браузере. Если страница не появилась, откройте ссылку: $Url"
        Start-Process -FilePath $Url
    } -OnWait { param($Session) Update-ItlPanelQueries -Context $context }
    if ($result.outcome -ceq 'restart') { Start-ItlPanelProcess -Root $script:ProjectRoot -Script 'agent-1c.ps1' -Arguments @('-Action', 'project-panel') | Out-Null }
    Write-Host 'Панель закрыта. Начатая операция продолжается сама.'
}
