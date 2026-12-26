# Loaded on demand. Owner of the answer "what is already done for this task": the branch
# keeps only the Mantis issue, the result of every item lives in the main project folder,
# so a reset or deleted branch loses nothing. External systems stay the source of truth.
if (-not (Test-Path -LiteralPath 'Function:\Get-ItlTaskCompletionRules')) { . (Join-Path $PSScriptRoot 'agent-1c.task-completion.ps1') }
$script:ItlTaskBindingKey = 'taskCompletion'
$script:ItlTaskRecordSchema = 'itl-task-completion-v1'
$script:ItlTaskClosedResults = @('done', 'not-applicable', 'skipped')
$script:ItlTaskHelpCollections = @('Catalogs', 'Documents', 'Enums', 'Reports', 'DataProcessors', 'DocumentJournals', 'ChartsOfCharacteristicTypes', 'ChartsOfAccounts', 'ChartsOfCalculationTypes',
    'InformationRegisters', 'AccumulationRegisters', 'AccountingRegisters', 'CalculationRegisters', 'BusinessProcesses', 'Tasks', 'ExchangePlans', 'FilterCriteria', 'SettingsStorages',
    'CommonForms', 'CommonCommands', 'Subsystems')
$script:ItlTaskItems = [ordered]@{
    comments = [ordered]@{ label = 'Комментарии в коде'; next = 'дополните комментарии в изменённом коде, затем record -TaskItem comments' }
    help = [ordered]@{ label = 'Справка'; next = 'получите список шагом objects; сначала документ Word (help-draft, help-document), затем справка, всё до финальной проверки; затем record -TaskItem help' }
    delivery = [ordered]@{ label = 'Помещение изменений'; next = 'поместите изменения командой переноса; для Git дождитесь слияния и запишите коммит: record -TaskItem delivery -TaskText <коммит>' }
    kbUser = [ordered]@{ label = 'Пользовательская документация в БЗ'; next = 'обновите статью и оглавление, затем record -TaskItem kbUser -TaskText "<ссылка>"' }
    kbTech = [ordered]@{ label = 'Техническая документация в БЗ'; next = 'обновите статью, затем record -TaskItem kbTech -TaskText "<ссылка>"' }
    'mantis.replies' = [ordered]@{ label = 'Ответы в Mantis'; next = 'получите поручения шагом comments и ответьте на них шагом reply' }
    'mantis.documents' = [ordered]@{ label = 'Документы в Mantis'; next = 'возьмите действующие документы шагом documents, дополните их и выполните publish -TaskFile <document-set.json> -TaskText "<что изменилось>"' }
    'mantis.resolve' = [ordered]@{ label = '«Решено» в Mantis'; next = 'выполните шаг resolve: он перечитает обращение и переведёт его в «Решено»' }
}

function ConvertTo-ItlTaskTable {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value -or $Value -is [string] -or $Value -is [ValueType]) { return $Value }
    if ($Value -is [Collections.IDictionary]) {
        $table = [ordered]@{}
        foreach ($name in @($Value.Keys)) { $table[[string]$name] = ConvertTo-ItlTaskTable $Value[$name] }
        return $table
    }
    if ($Value -is [Collections.IEnumerable]) { return , @($Value | ForEach-Object { ConvertTo-ItlTaskTable $_ }) }
    $table = [ordered]@{}
    foreach ($property in $Value.PSObject.Properties) { $table[$property.Name] = ConvertTo-ItlTaskTable $property.Value }
    return $table
}

function Get-ItlTaskBinding {
    param([AllowNull()][object]$State)
    if ($null -eq $State) { return $null }
    $binding = ConvertTo-ItlTaskTable (Get-StateValue -State $State -Name $script:ItlTaskBindingKey -Default $null)
    if ($binding -isnot [Collections.IDictionary] -or -not $binding['id']) { return $null }
    return $binding
}

function New-ItlTaskBinding {
    param([string]$Issue = '', [string]$Title = '', [string]$SkipWords = '')
    return [ordered]@{ id = [guid]::NewGuid().ToString('N'); issue = $Issue; title = $Title; skipWords = $SkipWords; postponed = ''; create = $null; at = (Get-Date).ToString('o') }
}

function Save-ItlTaskBinding {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    Update-DevBranchState -State $State -Updates @{ $script:ItlTaskBindingKey = $Binding }
}

function ConvertTo-ItlTaskLine {
    # One line without straight quotes: 1C returns the comment of a version line by line,
    # and an interrupted commit is found by an exact comparison of this text.
    param([AllowEmptyString()][string]$Text)
    $line = ([string]$Text -replace '\s+', ' ').Trim()
    $open = $true
    $result = [Text.StringBuilder]::new()
    foreach ($char in $line.ToCharArray()) {
        if ($char -eq [char]'"') { [void]$result.Append($(if ($open) { [char]0x00AB } else { [char]0x00BB })); $open = -not $open }
        else { [void]$result.Append($char) }
    }
    return $result.ToString()
}

function Format-ItlTaskDeliveryText {
    param([Parameter(Mandatory)][Collections.IDictionary]$Task, [AllowEmptyString()][string]$Summary)
    $summaryLine = ConvertTo-ItlTaskLine $Summary
    if (-not $Task['issue']) { return $summaryLine }
    $title = (ConvertTo-ItlTaskLine $Task['title']).TrimEnd('.')
    # The number and the title are added here; a caller that already wrote them must not repeat them.
    $summaryLine = $summaryLine -replace "^#?0*$($Task['issue'])\s*[:.]\s*", ''
    if ($title -and $summaryLine.StartsWith($title, [StringComparison]::OrdinalIgnoreCase)) { $summaryLine = $summaryLine.Substring($title.Length).TrimStart('.', ':', ' ') }
    if (-not $summaryLine) { return '' }
    $template = if ($Task['message']) { [string]$Task['message'] } else { [string]$script:ItlCompletionDefaults.delivery.message }
    if (-not $title) { $template = $template -replace '\{title\}[.,:;]?\s*', '' }
    return (ConvertTo-ItlTaskLine $template.Replace('{issue}', $Task['issue']).Replace('{title}', $title).Replace('{summary}', $summaryLine))
}

function Get-ItlTaskRecordRoot { return (Join-Path (Get-MainWorktreePath) '.agent-1c\completion') }

function Get-ItlTaskRecordKey {
    param([Parameter(Mandatory)][Collections.IDictionary]$Binding, [AllowNull()][object]$State)
    if ($Binding['issue']) { return [string]$Binding['issue'] }
    return "$(ConvertTo-SafeName ([string](Get-StateValue -State $State -Name 'devBranchName' -Default 'project')))-$(([string]$Binding['id']).Substring(0, 8))"
}

function Read-ItlTaskRecord {
    param([Parameter(Mandatory)][string]$Key)
    $path = Join-Path (Get-ItlTaskRecordRoot) "$Key.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $record = $null
    try { $record = ConvertTo-ItlTaskTable (Read-Utf8Text -Path $path | ConvertFrom-Json) } catch { $record = $null }
    if ($record -isnot [Collections.IDictionary] -or $record['schema'] -cne $script:ItlTaskRecordSchema -or $record['key'] -cne $Key) {
        throw "TASK_RECORD_UNREADABLE: $path is damaged or belongs to another workflow version. Nothing was written. Keep the file under another name, repeat the command and restore the results from the repository history, Mantis and the knowledge base."
    }
    return $record
}

function Edit-ItlTaskRecord {
    # Two branches of one issue may finish at once, so the file is read again under its lock.
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][scriptblock]$Change)
    $root = Get-ItlTaskRecordRoot
    [void][IO.Directory]::CreateDirectory($root)
    $lock = $null
    for ($attempt = 1; $null -eq $lock; $attempt++) {
        try { $lock = [IO.FileStream]::new((Join-Path $root "$Key.lock"), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose) }
        catch {
            if ($attempt -ge 100) { throw "TASK_RECORD_BUSY: another command is writing the result of '$Key'. Repeat this command. $($_.Exception.Message)" }
            Start-Sleep -Milliseconds 100
        }
    }
    try {
        $changed = & $Change (Read-ItlTaskRecord -Key $Key)
        $changed['updatedAt'] = (Get-Date).ToString('o')
        Write-Utf8TextAtomic -Path (Join-Path $root "$Key.json") -Value (($changed | ConvertTo-Json -Depth 12) + "`n")
        return $changed
    } finally { $lock.Dispose() }
}

function Test-ItlTaskFinished {
    param([AllowNull()][object]$Record, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    if ($null -eq $Record -or $Record['status'] -cne 'completed') { return $false }
    # Naming the issue again after its completion starts the next round of work on it.
    $culture = [Globalization.CultureInfo]::InvariantCulture
    return [DateTimeOffset]::Parse([string]$Binding['at'], $culture) -le [DateTimeOffset]::Parse([string]$Record['completedAt'], $culture)
}

function New-ItlTaskRecord {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][Collections.IDictionary]$Binding, [AllowNull()][object]$State)
    return [ordered]@{
        schema = $script:ItlTaskRecordSchema; key = $Key; issue = [string]$Binding['issue']; title = [string]$Binding['title']; skipWords = [string]$Binding['skipWords']
        branch = [string](Get-StateValue -State $State -Name 'devBranch' -Default ''); status = 'active'
        startedAt = (Get-Date).ToString('o'); updatedAt = ''; completedAt = ''
        approvals = [ordered]@{}; deliveries = [ordered]@{}; results = [ordered]@{}
    }
}

function Edit-ItlTaskProgress {
    # Opens the record of the current round and closes it when no required item is left.
    param([Parameter(Mandatory)][Collections.IDictionary]$Binding, [AllowNull()][object]$State, [AllowNull()][object]$Rules, [Parameter(Mandatory)][scriptblock]$Apply)
    $recordKey = Get-ItlTaskRecordKey -Binding $Binding -State $State
    return (Edit-ItlTaskRecord -Key $recordKey -Change {
        param($current)
        if ($null -eq $current -or ($current['status'] -ceq 'completed' -and -not (Test-ItlTaskFinished $current $Binding))) {
            $previous = $current
            $current = New-ItlTaskRecord -Key $recordKey -Binding $Binding -State $State
            # The issue keeps one set of documents and its answered comments through all rounds.
            foreach ($part in 'documents', 'comments') { if ($null -ne $previous -and $null -ne $previous[$part]) { $current[$part] = $previous[$part] } }
        }
        if ($Binding['title']) { $current['title'] = [string]$Binding['title'] }
        & $Apply $current | Out-Null
        if ($null -ne $Rules) {
            $open = @(Get-ItlTaskItems -Rules $Rules -Record $current -Binding $Binding | Where-Object { $_.result -cnotin $script:ItlTaskClosedResults })
            if ($open.Count) { $current['status'] = 'active'; $current['completedAt'] = '' }
            elseif ($current['status'] -cne 'completed') { $current['status'] = 'completed'; $current['completedAt'] = (Get-Date).ToString('o') }
        }
        return $current
    })
}

function Get-ItlTaskDeliveryEvidence {
    param([Parameter(Mandatory)][Collections.IDictionary]$Delivery)
    if ($Delivery['kind'] -ceq 'git') { return "коммит $($Delivery['commit']) в ветке $($Delivery['target'])" }
    return "версия хранилища $($Delivery['version'])$(if ($Delivery['target']) { ", $($Delivery['target'])" })"
}

function Get-ItlTaskItems {
    param([Parameter(Mandatory)][object]$Rules, [AllowNull()][object]$Record, [AllowNull()][object]$Binding)
    $results = if ($null -ne $Record) { $Record['results'] } else { [ordered]@{} }
    $issue = if ($null -ne $Binding) { [string]$Binding['issue'] } else { '' }
    $skipWords = if ($null -ne $Binding) { [string]$Binding['skipWords'] } else { '' }
    $mantis = $Rules.items.mantis
    $names = @('comments', 'help', 'delivery', 'kbUser', 'kbTech') | Where-Object { $Rules.items[$_].mode -ceq 'required' }
    if ($mantis.mode -ceq 'required') { $names = @($names) + @(if ($mantis.replies) { 'mantis.replies' }) + @(if ($mantis.documents) { 'mantis.documents' }) }
    $names = @($names) + @($Rules.extra | Where-Object { $_.mode -ceq 'required' } | ForEach-Object { "extra.$($_.id)" })
    if ($mantis.mode -ceq 'required' -and $mantis.resolve) { $names += 'mantis.resolve' }
    foreach ($name in $names) {
        $saved = $results[$name]
        $item = [ordered]@{ id = $name; label = ''; result = 'pending'; evidence = ''; next = '' }
        if ($name -clike 'extra.*') {
            $item.label = [string](@($Rules.extra | Where-Object { "extra.$($_.id)" -ceq $name })[0].text)
            $item.next = "выполните пункт, затем record -TaskItem $name"
        } else { $item.label = $script:ItlTaskItems[$name].label; $item.next = $script:ItlTaskItems[$name].next }
        if ($null -ne $saved) { $item.result = [string]$saved['result']; $item.evidence = [string]$saved['evidence'] }
        if ($name -ceq 'delivery' -and $null -ne $Record -and $Record['deliveries'].Count) {
            $item.result = 'done'
            $item.evidence = @($Record['deliveries'].Values | ForEach-Object { Get-ItlTaskDeliveryEvidence $_ }) -join '; '
        }
        if ($name -clike 'mantis.*' -and -not $issue) {
            $item.result = if ($skipWords) { 'skipped' } else { 'pending' }
            $item.evidence = $skipWords
        }
        [pscustomobject]$item
    }
}

function Get-ItlTaskMantisRoutes {
    # Projects of the catalog where a new issue may be created, by kind of work.
    try {
        . Import-ItlProductProject
        $product = Get-ItlTaskProductContext
        if (-not $product) { return [ordered]@{} }
        return (ConvertTo-ItlTaskTable (Get-ItlCatalogField (Get-ItlCatalogField $product.context.links['mantis'] 'value') 'createRoutes' ([ordered]@{})))
    } catch { return [ordered]@{} }
}

function Get-ItlTaskIssueQuestion {
    param([AllowNull()][object]$Binding, [Parameter(Mandatory)][string]$Repeat)
    $routes = Get-ItlTaskMantisRoutes
    $lines = @(
        'Проект ведёт работу в Mantis, а обращение для этой задачи не выбрано. Найдите похожие обращения и один раз спросите пользователя:'
        '1. Привязать обращение. Затем: task-completion -TaskCompletionStep link -TaskIssue <номер> -TaskTitle "<заголовок>"'
        "2. Создать новое. Покажите заголовок, описание и проект Mantis$(if ($routes.Count) { " (по каталогу: $(@($routes.Keys | ForEach-Object { "$_ — $($routes[$_])" }) -join ', '))" } else { ' (в каталоге не задан, уточните)' }). После согласия: task-completion -TaskCompletionStep create -TaskTitle `"<заголовок>`" -TaskMantisProject <проект>"
        "3. Продолжить без Mantis. Пункты Mantis будут пропущены только для этого помещения и его завершения. Затем: повторите шаг с -TaskMantisSkipped `"<слова пользователя>`""
        "После ответа продолжите сами: $Repeat"
        'Молчание, автоматический режим, «заверши сам», «как есть» и более ранний отказ не означают ни пропуск, ни согласие создать обращение.'
    )
    if ($null -ne $Binding -and $Binding['postponed']) { $lines = @("Раньше пользователь отложил этот вопрос: «$($Binding['postponed'])». Напомните об этом.") + $lines }
    return ($lines -join "`n")
}

function Get-ItlTaskChoice {
    # What the branch already knows about its issue; a skip covers one delivery only.
    param([Parameter(Mandatory)][object]$State, [AllowNull()][object]$Transfer, [switch]$NewDelivery)
    $binding = Get-ItlTaskBinding $State
    $finished = $false
    $used = $false
    if ($null -ne $binding) {
        $finished = Test-ItlTaskFinished (Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $binding -State $State)) $binding
        $transferTask = ConvertTo-ItlTaskTable (Get-RepositoryTransferValue -Record $Transfer -Name 'task')
        $used = $NewDelivery -and $null -ne $transferTask -and $transferTask['id'] -ceq $binding['id'] -and
            [string](Get-RepositoryTransferValue -Record $Transfer -Name 'stage' -Default '') -cin @('committed', 'master-updated', 'completed', 'cancelled')
    }
    $decided = $null -ne $binding -and -not $finished -and ($binding['issue'] -or ($binding['skipWords'] -and -not $used))
    return [pscustomobject]@{ binding = $binding; finished = $finished; used = $used; decided = [bool]$decided }
}

function Get-ItlTaskQuestionForDelivery {
    # Lets the first look at a transfer show the question before any lock or check.
    param([Parameter(Mandatory)][object]$State, [AllowNull()][object]$Transfer)
    if ([string](Get-RepositoryTransferValue -Record $Transfer -Name 'stage' -Default '') -cnotin @('', 'returned', 'deferred', 'cancelled', 'completed')) { return '' }
    $choice = Get-ItlTaskChoice -State $State -Transfer $Transfer -NewDelivery
    if ($choice.decided) { return '' }
    try { $rules = Get-ItlTaskCompletionRules } catch { return "Правила завершения не прочитаны, поэтому неизвестно, нужно ли обращение Mantis. $($_.Exception.Message)" }
    if ($rules.items.mantis.mode -cne 'required') { return '' }
    return (Get-ItlTaskIssueQuestion -Binding $choice.binding -Repeat 'repository-transfer -RepositoryTransferStep prepare')
}

function Resolve-ItlTask {
    # Returns the task of this branch or stops with the question about its issue. The words
    # of a skip come only together with a delivery or completion, so an earlier refusal
    # cannot be stored as one.
    param([Parameter(Mandatory)][object]$State, [AllowNull()][object]$Transfer, [string]$SkipWords = '', [switch]$NewDelivery, [Parameter(Mandatory)][string]$Repeat)
    $choice = Get-ItlTaskChoice -State $State -Transfer $Transfer -NewDelivery:$NewDelivery
    $binding = $choice.binding
    $finished = $choice.finished
    $used = $choice.used
    if ($SkipWords.Trim()) {
        if ($null -eq $binding -or $binding['issue'] -or -not $binding['skipWords'] -or $finished -or $used) {
            $binding = New-ItlTaskBinding -SkipWords $SkipWords.Trim()
            Save-ItlTaskBinding -State $State -Binding $binding
        }
        return $binding
    }
    if ($choice.decided) { return $binding }
    $rules = Get-ItlTaskCompletionRules
    if ($rules.items.mantis.mode -ceq 'required') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction (Get-ItlTaskIssueQuestion -Binding $binding -Repeat $Repeat)
        $why = if ($finished) { "the work on the previous task$(if ($binding['issue']) { " (issue $($binding['issue']))" }) is finished" } elseif ($used) { 'the previous answer covered only the previous delivery' } else { 'this branch has no Mantis issue' }
        throw "TASK_ISSUE_REQUIRED: $why. Nothing was started and the work is kept. Ask the user as described in requiredAction, then repeat: $Repeat"
    }
    if ($null -eq $binding -or $finished -or $binding['skipWords']) {
        $binding = New-ItlTaskBinding
        Save-ItlTaskBinding -State $State -Binding $binding
    }
    return $binding
}

function Get-ItlTaskDeliveryMode {
    # The explicit command wins, then the choice fixed for this completion, then the setting.
    param([AllowNull()][object]$Binding, [AllowNull()][object]$State)
    $record = if ($null -ne $Binding) { Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $Binding -State $State) } else { $null }
    $mode = ''
    if ($null -ne $record -and $record['status'] -ceq 'active' -and $null -ne $record['approvals']['delivery']) { $mode = [string]$record['approvals']['delivery']['mode'] }
    if (-not $mode) { $mode = (Get-ItlApprovalModes).delivery.mode }
    return $(if ($mode -ceq 'auto') { 'auto' } else { 'review' })
}

function New-ItlTransferTask {
    # A copy for the transfer record: a rule that breaks later must not stop a commit.
    param([Parameter(Mandatory)][Collections.IDictionary]$Binding)
    $message = ''
    if ($Binding['issue']) { try { $message = [string](Get-ItlTaskCompletionRules).items.delivery.message } catch { $message = '' } }
    return [ordered]@{ id = $Binding['id']; issue = $Binding['issue']; title = $Binding['title']; skipWords = $Binding['skipWords']; at = $Binding['at']; message = $message }
}

function Set-ItlTaskDelivery {
    param([Parameter(Mandatory)][Collections.IDictionary]$Record, [Parameter(Mandatory)][string]$Component, [Parameter(Mandatory)][Collections.IDictionary]$Delivery)
    $previous = $Record['deliveries'][$Component]
    if ($null -ne $previous -and [string]$previous['version'] -ceq [string]$Delivery['version'] -and [string]$previous['commit'] -ceq [string]$Delivery['commit']) { return }
    if ($Record['deliveries'].Count) {
        # Documents, answers and own items describe the earlier result and are checked again.
        # Comments and help stay when they were recorded for the new changes.
        $culture = [Globalization.CultureInfo]::InvariantCulture
        foreach ($name in @($Record['results'].Keys)) {
            $keep = $name -cin @('comments', 'help') -and ($null -eq $previous -or
                [DateTimeOffset]::Parse([string]$Record['results'][$name]['at'], $culture) -gt [DateTimeOffset]::Parse([string]$previous['at'], $culture))
            if (-not $keep) { $Record['results'].Remove($name) }
        }
    }
    $Delivery['at'] = (Get-Date).ToString('o')
    $Record['deliveries'][$Component] = $Delivery
}

function Save-ItlTransferDelivery {
    # Repeating it for the same version changes nothing.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Transfer)
    $task = ConvertTo-ItlTaskTable (Get-RepositoryTransferValue -Record $Transfer -Name 'task')
    $version = [string](Get-RepositoryTransferValue -Record $Transfer -Name 'committedVersion' -Default '')
    if ($null -eq $task -or -not $version) { return }
    $component = [string](Get-RepositoryTransferValue -Record $Transfer -Name 'componentId' -Default 'configuration')
    # The number may be named after the preparation; the current choice of the branch wins.
    $binding = Get-ItlTaskBinding $State
    if ($null -eq $binding -or ($binding['id'] -cne $task['id'] -and -not $binding['issue'])) { $binding = $task }
    $saved = Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $binding -State $State)
    if ($null -ne $saved -and $null -ne $saved['deliveries'][$component] -and [string]$saved['deliveries'][$component]['version'] -ceq $version) { return }
    if (Test-ItlTaskFinished $saved $binding) { return }
    $rules = $null
    try { $rules = Get-ItlTaskCompletionRules } catch { $rules = $null }
    Edit-ItlTaskProgress -Binding $binding -State $State -Rules $rules -Apply {
        param($target)
        Set-ItlTaskDelivery -Record $target -Component $component -Delivery ([ordered]@{
            kind = 'repository'; version = $version; commit = ''; target = [string](Get-RepositoryTransferValue -Record $Transfer -Name 'extensionName' -Default '')
            text = [string](Get-RepositoryTransferValue -Record $Transfer -Name 'commitComment' -Default ''); branch = [string](Get-StateValue -State $State -Name 'devBranch' -Default '')
        })
    } | Out-Null
}

function Get-ItlTaskMergedCommit {
    # Delivered to Git means accepted into the main branch of the component, not pushed.
    param([Parameter(Mandatory)][string]$Commit, [string]$Component = '')
    if ($Commit -cnotmatch '^[0-9a-f]{40,64}$') { throw 'TASK_DELIVERY_COMMIT_REQUIRED: pass the full commit accepted into the main branch in -TaskText.' }
    $root = $script:ProjectRoot
    $ref = Get-MasterBranch
    if ($Component) {
        $plan = Get-ItlComponentDeliveryPlan -ComponentId $Component
        if ($plan.provider -cne 'git') { throw "TASK_DELIVERY_BY_TRANSFER: component '$Component' is delivered to a 1C repository. Run its transfer command; the version is recorded by itself. If it was delivered by hand, use -TaskResult skipped with the user's words." }
        $root = [string]$plan.repositoryPath
        $declared = [string](Resolve-ItlProjectComponent -ComponentId $Component).ref
        if ($declared) { $ref = $declared }
    } elseif (Get-SourceUsesRepository) {
        throw "TASK_DELIVERY_BY_TRANSFER: the configuration is delivered to a 1C repository. Run the transfer command; the version is recorded by itself. For a Git component add -ComponentId. If the change was delivered by hand, use -TaskResult skipped with the user's words."
    }
    $target = "refs/heads/$ref"
    if (@(Get-GitOutputAt -Root $root -Arguments @('remote')) -ccontains 'origin') {
        $fetch = Invoke-ItlComponentGitNetwork -Root $root -Arguments @('fetch', '--no-tags', 'origin', "refs/heads/$ref")
        if ($fetch.exitCode -ne 0) { throw "TASK_DELIVERY_UNVERIFIED: branch '$ref' could not be read: $((Protect-ItlGitRemoteText -Text $fetch.stderr).Trim()). Nothing was recorded; restore access and repeat the command." }
        $target = 'FETCH_HEAD'
    }
    if (-not (Test-ItlComponentGitCheck -Root $root -Arguments @('merge-base', '--is-ancestor', $Commit, $target))) {
        throw "TASK_DELIVERY_NOT_MERGED: commit '$Commit' is not in '$ref' yet. The completion waits: accept the merge request or name who can, then repeat. After a squash merge pass the commit created in '$ref'."
    }
    return $ref
}

function Set-ItlTaskIssue {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Issue, [string]$Title = '')
    if ($Issue.Trim() -notmatch '^(?:#?0*(?<id>[1-9][0-9]{0,9})|https?://\S+[?&]id=0*(?<id>[1-9][0-9]{0,9})(?:[&#]\S*)?)$') { throw 'TASK_ISSUE_INVALID: pass the Mantis issue number or its view.php link in -TaskIssue.' }
    $number = $Matches.id
    $null = Assert-ItlEmployeeName
    $previous = Get-ItlTaskBinding $State
    $binding = New-ItlTaskBinding -Issue $number -Title $Title.Trim()
    $existing = Read-ItlTaskRecord -Key $number
    if (-not $binding['title']) {
        if ($null -ne $previous -and $previous['issue'] -ceq $number) { $binding['title'] = [string]$previous['title'] }
        elseif ($null -ne $existing) { $binding['title'] = [string]$existing['title'] }
    }
    # An issue named after a skip or late takes the results already collected for this task.
    $carried = if ($null -ne $previous -and -not $previous['issue']) { Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $previous -State $State) } else { $null }
    if ($null -ne $carried -or ($null -ne $existing -and $existing['status'] -ceq 'active')) {
        Edit-ItlTaskProgress -Binding $binding -State $State -Rules $null -Apply {
            param($target)
            if ($null -eq $carried) { return }
            foreach ($part in @('approvals', 'deliveries', 'results')) {
                foreach ($name in @($carried[$part].Keys)) { if (-not $target[$part].Contains($name)) { $target[$part][$name] = $carried[$part][$name] } }
            }
        } | Out-Null
        if ($null -ne $carried) {
            # The help document prepared without an issue now belongs to it.
            $from = Join-Path (Get-ItlTaskRecordRoot) ([string]$carried['key'])
            $to = Join-Path (Get-ItlTaskRecordRoot) $number
            if ((Test-Path -LiteralPath $from -PathType Container) -and -not (Test-Path -LiteralPath $to)) { [IO.Directory]::Move($from, $to) }
            Remove-Item -LiteralPath (Join-Path (Get-ItlTaskRecordRoot) "$($carried['key']).json") -Force
        }
    }
    Save-ItlTaskBinding -State $State -Binding $binding
    return $binding
}

# The person who answers in Mantis. A user variable of Windows is the one place that every project,
# branch and agent client of this person shares; asked once, at the first link to an issue.
function Get-ItlEmployeeName {
    # The user variable comes first: a client that was already open keeps the earlier value in its own.
    foreach ($scope in 'User', 'Process') { $name = ([string][Environment]::GetEnvironmentVariable('ITL_EMPLOYEE_NAME', $scope)).Trim(); if ($name) { return $name } }
    return ''
}

function Set-ItlEmployeeName {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    $value = ($Name -replace '\s+', ' ').Trim()
    if ($value -cnotmatch "^\p{L}[\p{L} .'-]{1,58}[\p{L}.]$") { throw "TASK_EMPLOYEE_INVALID: '$value' is not a name. Pass the surname and first name of the user in -TaskEmployee, for example `"Иванова Анна`"." }
    [Environment]::SetEnvironmentVariable('ITL_EMPLOYEE_NAME', $value, 'User')
    if ((Get-ItlEmployeeName) -cne $value) { throw 'TASK_EMPLOYEE_NOT_SAVED: Windows did not keep the user variable ITL_EMPLOYEE_NAME. Set it in the environment variables of the user and repeat.' }
}

function Assert-ItlEmployeeName {
    $name = Get-ItlEmployeeName
    if ($name) { return $name }
    Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Спросите у пользователя: «Как вас подписывать в Mantis? Напишите фамилию и имя». Повторите эту же команду, добавив -TaskEmployee "<Фамилия Имя>". Имя запомнится для пользователя Windows, в других проектах и ветках вопроса не будет. Не придумывайте имя и не берите его из git, логина или названия агента.'
    throw 'TASK_EMPLOYEE_REQUIRED: Mantis texts are signed by the employee, and no name is saved for this Windows user. Nothing was written. Follow requiredAction.'
}

function Get-ItlTaskHash {
    param([Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()][object]$Value, [int]$Length = 64)
    $bytes = if ($Value -is [byte[]]) { $Value } else { [Text.Encoding]::UTF8.GetBytes([string]$Value) }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([byte[]]$bytes)) -replace '-', '').ToLowerInvariant().Substring(0, $Length) } finally { $sha.Dispose() }
}

function Get-ItlTaskHelpObjects {
    # Which changed objects can have help and whether it exists; the agent decides if it is needed.
    param([Parameter(Mandatory)][object]$State)
    $exportPath = if ((Get-DevBranchKind -State $State) -ceq 'extension') { Get-DevBranchExtensionExportPath -State $State } else { Get-ExportPath }
    $plan = Get-ConfigRepositoryTransferPlan -ExportPath $exportPath -State $State -ForReport
    if ([string](Get-StateValue -State $plan -Name 'unavailableReason' -Default '')) { throw "TASK_OBJECTS_UNAVAILABLE: $($plan.unavailableReason) $($plan.unavailableContinuation)" }
    $prefix = ([string]$plan.exportPath).TrimEnd('/') + '/'
    $owners = [ordered]@{}
    $without = [Collections.Generic.List[string]]::new()
    foreach ($item in @($plan.items)) {
        foreach ($path in @($item.paths)) {
            $relative = ([string]$path).Substring($prefix.Length)
            $segments = @($relative -split '/')
            if ($segments.Count -lt 2 -or $segments[0] -cnotin $script:ItlTaskHelpCollections) { if ([string]$item.name -notin $without) { $without.Add([string]$item.name) }; continue }
            $owner = "$($segments[0])/$($segments[1] -replace '\.xml$', '')"
            $index = 2
            # Only forms and nested subsystems have help of their own; other parts belong to the object.
            while ($index + 1 -lt $segments.Count -and $segments[$index] -cin @('Forms', 'Subsystems')) {
                $owner += "/$($segments[$index])/$($segments[$index + 1] -replace '\.xml$', '')"
                $index += 2
            }
            if (-not $owners.Contains($owner)) { $owners[$owner] = [Collections.Generic.List[string]]::new() }
            $owners[$owner].Add($relative)
        }
    }
    $root = Join-Path $script:ProjectRoot ([string]$plan.exportPath)
    $objects = @(foreach ($owner in $owners.Keys) {
        $exists = Test-Path -LiteralPath (Join-Path $root "$owner.xml") -PathType Leaf
        [pscustomobject][ordered]@{
            name = [string](ConvertTo-ConfigRepositoryTransferPath -RelativePath "$owner.xml").objectName
            deleted = -not $exists
            help = (Test-Path -LiteralPath (Join-Path $root "$owner/Ext/Help.xml") -PathType Leaf)
            helpChanged = (@($owners[$owner] | Where-Object { $_ -ceq "$owner/Ext/Help.xml" -or $_.StartsWith("$owner/Ext/Help/", [StringComparison]::Ordinal) }).Count -gt 0)
            path = "$prefix$owner"
        }
    })
    return [pscustomobject]@{ objects = @($objects | Sort-Object name); without = @($without | Sort-Object); exportPath = ([string]$plan.exportPath).TrimEnd('/'); baseCommit = [string](Get-StateValue -State $plan -Name 'baseCommit' -Default '') }
}

function Get-ItlTaskNextAction {
    param([object[]]$Items, [AllowNull()][object]$Binding, [Parameter(Mandatory)][object]$Rules)
    $decided = $null -ne $Binding -and ($Binding['issue'] -or $Binding['skipWords'])
    if ($Rules.items.mantis.mode -ceq 'required' -and -not $decided) { return 'выберите обращение Mantis: до этого помещение и завершение не начинаются' }
    $open = @($Items | Where-Object { $_.result -cnotin $script:ItlTaskClosedResults })
    if ($open.Count) { return $open[0].next }
    return 'всё выполнено'
}

function Write-ItlTaskReport {
    param([Parameter(Mandatory)][string]$Title, [AllowNull()][object]$Binding, [AllowNull()][object]$Record, [Parameter(Mandatory)][object]$Rules, [string[]]$Notes = @())
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## $Title")
    $sources = @{ request = 'ваша просьба'; setting = 'настройка'; default = 'по умолчанию'; 'invalid-setting' = 'в настройке ошибка, поэтому спрашиваю' }
    $approvals = if ($null -ne $Record -and $Record['approvals'].Count) { $Record['approvals'] } else { ConvertTo-ItlTaskTable (Get-ItlApprovalModes) }
    $labels = [ordered]@{ delivery = 'помещение'; kb = 'статьи БЗ'; mantis = 'Mantis' }
    Add-RunUserReportLine -Lines $lines -Label 'Утверждаете вы (ask) или агент (auto)' -Value (@($labels.Keys | Where-Object { $null -ne $approvals[$_] } | ForEach-Object { "$($labels[$_]) — $($approvals[$_]['mode']), $($sources[[string]$approvals[$_]['source']])" }) -join '; ')
    $issue = if ($null -eq $Binding) { '' } else { [string]$Binding['issue'] }
    $mantis = if ($issue) { "$issue$(if ($Binding['title']) { ": $($Binding['title'])" } else { ' (не проверено: прочитайте обращение и повторите link с заголовком)' })" }
        elseif ($null -ne $Binding -and $Binding['skipWords']) { "пропущено по вашему решению: «$($Binding['skipWords'])»" }
        elseif ($Rules.items.mantis.mode -ceq 'required') { "не выбрано$(if ($null -ne $Binding -and $Binding['postponed']) { ", вопрос отложен: «$($Binding['postponed'])»" })" }
        else { 'не требуется правилами проекта' }
    Add-RunUserReportLine -Lines $lines -Label 'Обращение Mantis' -Value $mantis
    if ($issue) { Add-RunUserReportLine -Lines $lines -Label 'Подпись в Mantis' -Value $(if (Get-ItlEmployeeName) { Get-ItlEmployeeName } else { 'не задана: спросите фамилию и имя пользователя и выполните employee -TaskEmployee' }) }
    if ($issue) { Add-RunUserReportLine -Lines $lines -Label 'Текст версии или коммита' -Value (Format-ItlTaskDeliveryText -Task ([ordered]@{ issue = $issue; title = $Binding['title']; message = $Rules.items.delivery.message }) -Summary '<краткое описание>') }
    $items = @(Get-ItlTaskItems -Rules $Rules -Record $Record -Binding $Binding)
    $names = @{ done = 'готово'; 'not-applicable' = 'не требуется'; skipped = 'пропущено пользователем'; pending = 'осталось' }
    $lines.Add('')
    foreach ($item in $items) { $lines.Add("- $($item.label) ($($item.id)): $($names[$item.result])$(if ($item.evidence) { ". $($item.evidence)" })") }
    foreach ($name in @('kbUser', 'kbTech')) {
        $rule = $Rules.items[$name]
        if ($rule.mode -cne 'required') { continue }
        Add-RunUserReportLine -Lines $lines -Label "Адрес $name" -Value (@($rule.Keys | Where-Object { $_ -cne 'mode' } | ForEach-Object { "$_=$($rule[$_])" }) -join ', ')
    }
    foreach ($entry in @($Rules.overridden)) { $lines.Add("- Локальное правило $($entry.field): $($entry.local), в каталоге $($entry.catalog)") }
    if (@($Rules.ignored).Count) { Add-RunUserReportLine -Lines $lines -Label 'Правила более новой версии workflow не применены' -Value (@($Rules.ignored) -join ', ') }
    foreach ($note in $Notes) { $lines.Add($note) }
    $next = Get-ItlTaskNextAction -Items $items -Binding $Binding -Rules $Rules
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $next
    $open = @($items | Where-Object { $_.result -cnotin $script:ItlTaskClosedResults })
    Set-RunStage -Stage "task-completion.$(if ($open.Count) { 'active' } else { 'completed' })" -Detail $next
    Write-AndSetRunUserReport -Lines $lines
}

function Get-ItlUnfinishedTasks {
    param([string]$Except = '')
    $root = Get-ItlTaskRecordRoot
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter '*.json' -File | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($file.BaseName -ceq $Except) { continue }
        try { $record = Read-ItlTaskRecord -Key $file.BaseName } catch { continue }
        if ($record['status'] -ceq 'active') { "$($record['key'])$(if ($record['title']) { ": $($record['title'])" })" }
    }
}

function Invoke-ItlTaskCompletion {
    if ($TaskEmployee) { Set-ItlEmployeeName $TaskEmployee }
    if ($TaskCompletionStep -ceq 'employee') {
        $lines = [Collections.Generic.List[string]]::new()
        $lines.Add('## Подпись в Mantis')
        Add-RunUserReportLine -Lines $lines -Label 'Сотрудник' -Value (Assert-ItlEmployeeName)
        Add-RunUserReportLine -Lines $lines -Label 'Сменить' -Value 'employee -TaskEmployee "<Фамилия Имя>"; действует во всех проектах этого пользователя Windows'
        Set-RunStage -Stage 'task-completion.employee' -Detail 'The name signs every Mantis text of this Windows user.'
        Write-AndSetRunUserReport -Lines $lines
        return
    }
    $state = $null
    $stateError = ''
    try { $state = Read-DevBranchState -Name $DevBranchName } catch {
        $stateError = $_.Exception.Message
        if ($DevBranchName -or (-not $TaskIssue -and $TaskCompletionStep -notin @('', 'status', 'link'))) { throw }
    }
    $binding = Get-ItlTaskBinding $state
    if ($TaskIssue -and $TaskCompletionStep -ne 'link' -and ($null -eq $binding -or $binding['issue'] -cne $TaskIssue)) {
        # The branch may be reset or deleted: the rest of the work is found by its number.
        if ($TaskIssue -cnotmatch '^[1-9][0-9]{0,9}$') { throw 'TASK_ISSUE_INVALID: pass the Mantis issue number in -TaskIssue.' }
        $found = Read-ItlTaskRecord -Key $TaskIssue
        if ($null -eq $found) { throw "TASK_RECORD_NOT_FOUND: no completion of issue $TaskIssue is recorded in this project. In its branch run task-completion -TaskCompletionStep link -TaskIssue $TaskIssue -TaskTitle `"<title>`"." }
        $state = $null
        $binding = New-ItlTaskBinding -Issue $TaskIssue -Title ([string]$found['title'])
        $binding['at'] = [string]$found['startedAt']
    }
    if ($null -eq $state -and $TaskCompletionStep -in @('link', 'create', 'postpone', 'start', 'objects', 'help-draft', 'help-document')) { throw "TASK_BRANCH_REQUIRED: '$TaskCompletionStep' works in the folder of a development branch. The recorded results are available from any folder with -TaskIssue <number>. $stateError" }
    $rules = Get-ItlTaskCompletionRules
    $transfer = if ($null -ne $state) { Get-RepositoryTransferRecord -State $state } else { $null }
    $readRecord = { if ($null -eq $binding) { $null } else { Read-ItlTaskRecord -Key (Get-ItlTaskRecordKey -Binding $binding -State $state) } }
    switch ($TaskCompletionStep) {
        { $_ -in @('', 'status') } {
            $notes = @()
            $others = @(Get-ItlUnfinishedTasks -Except $(if ($null -ne $binding) { Get-ItlTaskRecordKey -Binding $binding -State $state } else { '' }) | Select-Object -First 10)
            if ($others.Count) { $notes += "- Другие незавершённые задачи проекта: $($others -join '; '). Продолжить: -TaskIssue <номер>" }
            Write-ItlTaskReport -Title 'Завершение задачи: состояние' -Binding $binding -Record (& $readRecord) -Rules $rules -Notes $notes
        }
        'objects' {
            $help = Get-ItlTaskHelpObjects -State $state
            $lines = [Collections.Generic.List[string]]::new()
            $lines.Add('## Справка изменённых объектов')
            foreach ($object in $help.objects) { $lines.Add("- $($object.name): $(if ($object.deleted) { 'удалён' } elseif ($object.helpChanged) { 'справка изменена в этой задаче' } elseif ($object.help) { 'справка есть, в этой задаче не менялась' } else { 'справки нет' }). $($object.path)") }
            if (-not $help.objects.Count) { $lines.Add('Объектов со своей справкой среди изменений нет.') }
            if ($help.without.Count) { $lines.Add("Без своей справки: $($help.without -join ', ')") }
            Set-RunStage -Stage 'task-completion.objects' -Detail 'Update help where the user can see the change, before the final check.'
            Write-AndSetRunUserReport -Lines $lines
        }
        'link' {
            $binding = Set-ItlTaskIssue -State $state -Issue $TaskIssue -Title $TaskTitle
            Write-ItlTaskReport -Title "Обращение $($binding['issue']) привязано к ветке" -Binding $binding -Record (& $readRecord) -Rules $rules
        }
        'postpone' {
            if (-not $TaskText.Trim()) { throw 'TASK_TEXT_REQUIRED: pass the words of the user in -TaskText.' }
            if ($null -ne $binding -and $binding['issue']) { throw "TASK_ISSUE_LINKED: the branch already works on issue $($binding['issue']); there is nothing to postpone." }
            if ($null -eq $binding -or $binding['skipWords']) { $binding = New-ItlTaskBinding }
            $binding['postponed'] = $TaskText.Trim()
            Save-ItlTaskBinding -State $state -Binding $binding
            Write-ItlTaskReport -Title 'Вопрос об обращении отложен до помещения' -Binding $binding -Record $null -Rules $rules
        }
        'create' {
            $employee = Assert-ItlEmployeeName
            if ($null -ne $binding -and $binding['issue'] -and -not (Test-ItlTaskFinished (& $readRecord) $binding)) { throw "TASK_ISSUE_LINKED: the branch already works on issue $($binding['issue']). Nothing was reserved." }
            if ($null -eq $binding -or $binding['issue'] -or $binding['skipWords']) { $binding = New-ItlTaskBinding }
            $repeated = $null -ne $binding['create'] -and -not $Force
            if (-not $repeated) {
                if (-not $TaskTitle.Trim() -or $TaskMantisProject -le 0) { throw 'TASK_ISSUE_DRAFT_REQUIRED: pass -TaskTitle and -TaskMantisProject agreed with the user. Do not guess the project.' }
                $binding['create'] = [ordered]@{ operationId = "itl-task-$([guid]::NewGuid().ToString('N'))"; title = $TaskTitle.Trim(); projectId = $TaskMantisProject; at = (Get-Date).ToString('o') }
                Save-ItlTaskBinding -State $state -Binding $binding
            }
            $draft = $binding['create']
            $lines = [Collections.Generic.List[string]]::new()
            $lines.Add('## Создание обращения Mantis')
            Add-RunUserReportLine -Lines $lines -Label 'Заголовок' -Value ([string]$draft['title'])
            Add-RunUserReportLine -Lines $lines -Label 'Проект Mantis' -Value ([string]$draft['projectId'])
            Add-RunUserReportLine -Lines $lines -Label 'operation_id' -Value ([string]$draft['operationId'])
            Add-RunUserReportLine -Lines $lines -Label 'actor' -Value $employee
            $next = if ($repeated) {
                'это создание уже начиналось. Сначала write_operation(action="status") с этим operation_id: если обращение создано, выполните link; если нет, повторите execute_write с тем же operation_id и actor. Новое создание вместо этого: create -Force, только когда доказано, что прежнее не выполнено'
            } else { 'execute_write с действием create_issue, этим operation_id и actor, затем link с полученным номером' }
            Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $next
            Set-RunStage -Stage 'task-completion.create' -Detail "operation_id=$($draft['operationId']); project=$($draft['projectId']); repeated=$repeated"
            Write-AndSetRunUserReport -Lines $lines
        }
        'start' {
            $binding = Resolve-ItlTask -State $state -Transfer $transfer -SkipWords $TaskMantisSkipped -Repeat 'task-completion -TaskCompletionStep start'
            $requested = @{}
            foreach ($pair in @(@('delivery', $ApprovalDelivery), @('kb', $ApprovalKb), @('mantis', $ApprovalMantis))) { if ($pair[1]) { $requested[$pair[0]] = $pair[1] } }
            $modes = Get-ItlApprovalModes -Requested $requested
            $record = Edit-ItlTaskProgress -Binding $binding -State $state -Rules $rules -Apply {
                param($target)
                foreach ($name in $modes.Keys) {
                    # A continued completion keeps what was fixed at its start.
                    if ($null -eq $target['approvals'][$name] -or $requested.ContainsKey($name)) { $target['approvals'][$name] = [ordered]@{ mode = $modes[$name].mode; source = $modes[$name].source } }
                }
            }
            Write-ItlTaskReport -Title 'Завершение задачи' -Binding $binding -Record $record -Rules $rules
        }
        'record' {
            if ($null -eq $binding) { throw 'TASK_NOT_STARTED: run task-completion -TaskCompletionStep start first.' }
            $items = @(Get-ItlTaskItems -Rules $rules -Record (& $readRecord) -Binding $binding)
            if ($TaskItem -cnotin @($items.id)) { throw "TASK_ITEM_UNKNOWN: the rules of this project require: $(@($items.id) -join ', ')." }
            if (-not $TaskResult) { throw 'TASK_RESULT_REQUIRED: pass -TaskResult done, not-applicable, skipped or pending.' }
            $evidence = $TaskText.Trim()
            if ($TaskResult -cne 'pending' -and -not $evidence) { throw 'TASK_TEXT_REQUIRED: -TaskText names the proof of done, the reason of not-applicable or the words of the user for skipped.' }
            if ($TaskItem -clike 'mantis.*' -and -not $binding['issue']) { throw 'TASK_ISSUE_REQUIRED: a Mantis item needs a linked issue. Run task-completion -TaskCompletionStep link first.' }
            if ($TaskItem -ceq 'mantis.resolve' -and $TaskResult -ceq 'done') {
                $open = @($items | Where-Object { $_.id -cne 'mantis.resolve' -and $_.result -cnotin $script:ItlTaskClosedResults })
                if ($open.Count) { throw "TASK_RESOLVE_NOT_READY: finish first: $(@($open.id) -join ', '). An item may also be not-applicable with a reason or skipped by the user's decision." }
            }
            if ($TaskItem -ceq 'help' -and $TaskResult -ceq 'done' -and $null -ne $state -and -not $ComponentId -and $rules.items.help['document']) {
                . (Join-Path $PSScriptRoot 'agent-1c.task-document.ps1')
                Assert-ItlTaskHelpDocument -State $state -Binding $binding
            }
            $mergedInto = if ($TaskItem -ceq 'delivery' -and $TaskResult -ceq 'done') { Get-ItlTaskMergedCommit -Commit $evidence -Component $ComponentId } else { '' }
            $record = Edit-ItlTaskProgress -Binding $binding -State $state -Rules $rules -Apply {
                param($target)
                if ($mergedInto) {
                    Set-ItlTaskDelivery -Record $target -Component $(if ($ComponentId) { $ComponentId } else { 'configuration' }) -Delivery ([ordered]@{
                        kind = 'git'; version = ''; commit = $evidence; target = $mergedInto; text = ''; branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default '')
                    })
                } elseif ($TaskResult -ceq 'pending') { $target['results'].Remove($TaskItem) }
                else { $target['results'][$TaskItem] = [ordered]@{ result = $TaskResult; evidence = $evidence; at = (Get-Date).ToString('o') } }
            }
            Write-ItlTaskReport -Title $(if ($record['status'] -ceq 'completed') { 'Задача завершена' } else { 'Завершение задачи: итог записан' }) -Binding $binding -Record $record -Rules $rules
        }
        { $_ -in @('help-draft', 'help-document') } {
            if ($null -eq $binding) { throw 'TASK_NOT_STARTED: link the issue first (link), or run task-completion -TaskCompletionStep start in a project without Mantis.' }
            . (Join-Path $PSScriptRoot 'agent-1c.task-document.ps1')
            $lines = if ($_ -ceq 'help-draft') { Invoke-ItlTaskHelpDraft -State $state -Binding $binding } else { Invoke-ItlTaskHelpDocument -State $state -Binding $binding }
            Set-RunStage -Stage "task-completion.$_" -Detail 'The Word document is written first and then moved into the configuration help.'
            Write-AndSetRunUserReport -Lines $lines
        }
        { $_ -in @('comments', 'reply', 'documents', 'publish', 'resolve', 'reopen') } {
            if ($rules.items.mantis.mode -cne 'required') { throw 'TASK_ITEM_UNKNOWN: the rules of this project do not use Mantis.' }
            if ($null -eq $binding -or -not $binding['issue']) { throw 'TASK_ISSUE_REQUIRED: this step needs a linked issue. Run task-completion -TaskCompletionStep link first.' }
            . (Join-Path $PSScriptRoot 'agent-1c.task-document.ps1')
            . (Join-Path $PSScriptRoot 'agent-1c.task-mantis.ps1')
            $record = & $readRecord
            if ($null -eq $record) { $record = New-ItlTaskRecord -Key ([string]$binding['issue']) -Binding $binding -State $state }
            $context = [pscustomobject]@{ issue = [string]$binding['issue']; key = [string]$binding['issue']; binding = $binding; state = $state; rules = $rules; record = $record }
            if ($_ -ceq 'resolve') {
                $record = Invoke-ItlTaskResolve -Context $context
                Write-ItlTaskReport -Title $(if ($record['status'] -ceq 'completed') { 'Задача завершена' } else { 'Обращение решено' }) -Binding $binding -Record $record -Rules $rules
                break
            }
            $step = $_
            $lines = switch ($step) {
                'comments' { Invoke-ItlTaskComments -Context $context }
                'reply' { Invoke-ItlTaskReply -Context $context -File $TaskFile }
                'documents' { Invoke-ItlTaskDocuments -Context $context -TakeMantis:$Force }
                'publish' { Invoke-ItlTaskPublish -Context $context -File $TaskFile -Summary $TaskText }
                'reopen' { Invoke-ItlTaskReopen -Context $context }
            }
            Set-RunStage -Stage "task-completion.$step" -Detail "Mantis issue $($context.issue)"
            Write-AndSetRunUserReport -Lines $lines
        }
    }
}
