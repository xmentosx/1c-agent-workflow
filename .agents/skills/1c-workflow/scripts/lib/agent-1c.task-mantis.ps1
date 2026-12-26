# Loaded on demand. Owner of everything a task writes into its Mantis issue: replies inside
# comments, one set of documents and the final status. The helper talks to the Mantis MCP server
# itself, so files never pass through the context of an agent. Mantis is the source of truth;
# the local record only remembers what this project last read or wrote.
# People mark comments the same way: yellow is done by the developer; green and orange belong to
# the person who checks the result, so nothing is written here in these colours.
$script:ItlMantisMarks = [ordered]@{
    'В работе' = [ordered]@{ color = 'lightblue'; word = 'в работе' }
    'Ждёт уточнения' = [ordered]@{ color = 'pink'; word = 'нужно уточнение' }
    'Ждёт согласования' = [ordered]@{ color = 'pink'; word = 'нужно согласование' }
    'Закрыто' = [ordered]@{ color = 'yellow'; word = 'сделано' }
}
$script:ItlMantisStatuses = @($script:ItlMantisMarks.Keys)
$script:ItlMantisWords = @($script:ItlMantisMarks.Values | ForEach-Object { $_.word }) -join '|'
# An older server adds this line below every text; it is dropped on reading.
$script:ItlMantisSignature = 'через MCP, инициатор [^\n]*; операция [A-Za-z0-9_-]+:\d+'
$script:ItlTaskDocumentKinds = [ordered]@{
    technical = [ordered]@{ label = 'Техническое описание'; file = 'implementation.md' }
    user = [ordered]@{ label = 'Описание для пользователя'; file = 'user-guide.docx' }
    help = [ordered]@{ label = 'Справка'; file = 'Справка.docx' }
}
$script:ItlTaskDocumentPrefix = 'Результат - '
$script:ItlMantisSession = $null

function Get-ItlMantisEndpoint {
    # The address belongs to the MCP selection of the project; nothing is asked or guessed here.
    $url = ''
    $name = Get-Vibecoding1cMcpAiRules1cClientName -ServerId 'mantis'
    try {
        $server = Get-Vibecoding1cMcpCurrentEndpoints -IncludeGlobal | Where-Object { [string](Get-Vibecoding1cMcpObjectValue -Object $_ -Name 'id' -Default '') -ceq 'mantis' } | Select-Object -First 1
        if ($null -ne $server) { $url = [string](Get-Vibecoding1cMcpObjectValue -Object $server -Name 'url' -Default '') }
    } catch { $url = '' }
    try {
        $entry = ConvertTo-ItlTaskTable (Read-ItlClientMcpEntries)[$name]
        if ($entry -is [Collections.IDictionary]) {
            foreach ($field in 'url', 'serverUrl', 'httpUrl') { if (-not $url -and $entry[$field]) { $url = [string]$entry[$field] } }
        }
    } catch { Write-Verbose "The client settings have no Mantis entry: $($_.Exception.Message)" }
    $uri = $null
    if (-not [uri]::TryCreate($url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -cnotin @('http', 'https') -or $uri.UserInfo) {
        throw "TASK_MANTIS_UNAVAILABLE: this project has no address of the Mantis MCP server ($name). Nothing was written. Select it with vibecoding1c-mcp-select and repeat, or do the step with the Mantis tools of your client and save its proof with record."
    }
    return [pscustomobject]@{ uri = $uri }
}

function Invoke-ItlMantisRpc {
    param([Parameter(Mandatory)][Collections.IDictionary]$Message)
    $session = $script:ItlMantisSession
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post, [uri]$session.uri)
    $response = $null
    try {
        [void]$request.Headers.TryAddWithoutValidation('Accept', 'application/json, text/event-stream')
        if ($session.protocol) { $request.Headers.Add('MCP-Protocol-Version', $session.protocol) }
        if ($session.id) { $request.Headers.Add('Mcp-Session-Id', $session.id) }
        $request.Content = [Net.Http.StringContent]::new(($Message | ConvertTo-Json -Depth 12 -Compress), [Text.Encoding]::UTF8, 'application/json')
        $response = $session.http.SendAsync($request).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { throw "HTTP $([int]$response.StatusCode)" }
        $values = $null
        if ($response.Headers.TryGetValues('Mcp-Session-Id', [ref]$values)) { $session.id = @($values)[0] }
        if (-not $Message.Contains('id')) { return }
        $raw = [Text.Encoding]::UTF8.GetString($response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult())
        $reply = $null
        if ([string]$response.Content.Headers.ContentType.MediaType -ceq 'text/event-stream') {
            foreach ($part in ($raw -split '\r?\n\r?\n')) {
                $data = @($part -split '\r?\n' | Where-Object { $_ -clike 'data:*' } | ForEach-Object { $_.Substring(5).TrimStart(' ') }) -join "`n"
                if (-not $data) { continue }
                $candidate = ConvertTo-ItlTaskTable ($data | ConvertFrom-Json)
                if ([string]$candidate['id'] -ceq [string]$Message['id']) { $reply = $candidate; break }
            }
        } else { $reply = ConvertTo-ItlTaskTable ($raw | ConvertFrom-Json) }
        if ($null -eq $reply -or $reply['error'] -or $null -eq $reply['result']) { throw "the server did not accept '$($Message['method'])'$(if ($null -ne $reply -and $reply['error']) { ": $($reply['error']['message'])" })" }
        return $reply['result']
    } catch {
        $cause = $_.Exception
        while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
        throw "TASK_MANTIS_UNAVAILABLE: the Mantis MCP server did not answer: $($cause.Message). What was already confirmed is kept; repeat the same command when the server is available."
    } finally { if ($null -ne $response) { $response.Dispose() }; $request.Dispose() }
}

function Invoke-ItlMantisTool {
    param([Parameter(Mandatory)][string]$Name, [Collections.IDictionary]$Arguments = @{})
    if ($null -eq $script:ItlMantisSession) {
        Add-Type -AssemblyName System.Net.Http
        $endpoint = Get-ItlMantisEndpoint
        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $false
        $http = [Net.Http.HttpClient]::new($handler)
        $http.Timeout = [TimeSpan]::FromMinutes(5)
        $script:ItlMantisSession = [pscustomobject]@{ uri = $endpoint.uri; http = $http; id = ''; protocol = ''; next = 1 }
        try {
            $started = Invoke-ItlMantisRpc ([ordered]@{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = [ordered]@{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = [ordered]@{ name = 'itl-task-completion'; version = '1' } } })
            $script:ItlMantisSession.protocol = [string]$started['protocolVersion']
            Invoke-ItlMantisRpc ([ordered]@{ jsonrpc = '2.0'; method = 'notifications/initialized' }) | Out-Null
        } catch { $script:ItlMantisSession = $null; $http.Dispose(); throw }
    }
    $session = $script:ItlMantisSession
    $session.next++
    $result = Invoke-ItlMantisRpc ([ordered]@{ jsonrpc = '2.0'; id = $session.next; method = 'tools/call'; params = [ordered]@{ name = $Name; arguments = $Arguments } })
    $content = $result['structuredContent']
    $text = (@($result['content'] | Where-Object { $_ -is [Collections.IDictionary] -and $_['type'] -ceq 'text' } | ForEach-Object { $_['text'] }) -join ' ')
    if ($result['isError']) { throw "TASK_MANTIS_REFUSED: $Name. $text" }
    if ($content -isnot [Collections.IDictionary]) { throw "TASK_MANTIS_REFUSED: $Name returned no structured result; check the version of the Mantis MCP server." }
    if ($content.Contains('ok') -and -not $content['ok']) { throw "TASK_MANTIS_REFUSED: $Name. $($content['error'])" }
    return $content
}

function Invoke-ItlMantisWrite {
    # One step per operation. The same operation_id after an interruption never writes twice.
    param([Parameter(Mandatory)][string]$OperationId, [Parameter(Mandatory)][Collections.IDictionary]$Step)
    $employee = Assert-ItlEmployeeName
    for ($attempt = 1; ; $attempt++) {
        $operation = Invoke-ItlMantisTool -Name 'execute_write' -Arguments ([ordered]@{ operation_id = $OperationId; steps = @($Step); actor = $employee })
        if ([string]$operation['status'] -cne 'busy') { break }
        if ($attempt -ge 5) { throw 'TASK_MANTIS_UNAVAILABLE: the Mantis MCP server is still finishing another write. Repeat the same command.' }
        Start-Sleep -Seconds 2
    }
    $first = $operation['steps'] | Select-Object -First 1
    $status = [string]$operation['status']
    $result = if ($null -ne $first -and $first['result'] -is [Collections.IDictionary]) { $first['result'] } else { @{} }
    # A cleaned journal still names the object it created.
    if ($status -ceq 'access_removed' -and $null -ne $first -and $first['status'] -ceq 'succeeded') { $status = 'succeeded' }
    return [pscustomobject]@{ status = $status; error = $(if ($null -ne $first) { [string]$first['error'] } else { '' }); result = $result }
}

function Read-ItlMantisIssue {
    # The version is taken before the text: a change in between makes the later write a conflict.
    param([Parameter(Mandatory)][string]$Issue, [switch]$Files)
    $version = [string](Invoke-ItlMantisTool -Name 'write_operation' -Arguments ([ordered]@{ action = 'inspect'; issue_id = [int]$Issue }))['expected_version']
    $answer = Invoke-ItlMantisTool -Name 'read_ticket' -Arguments ([ordered]@{ url_or_id = $Issue; include_comments = $true; include_attachments = [bool]$Files })
    if ([string]$answer['access_check'] -cne 'fresh') { throw "TASK_MANTIS_UNAVAILABLE: the server returned a saved copy of issue $Issue instead of a fresh one. Nothing was written; repeat when Mantis is available." }
    $ticket = $answer['ticket']
    return [pscustomobject]@{
        issue = $Issue; version = $version; title = [string]$ticket['summary']; project = [int]$ticket['project']['id']
        status = [int]$ticket['status']['id']; statusName = [string]$ticket['status_name']; description = [string]$ticket['description']['raw_text']
        notes = @($ticket['notes'] | Where-Object { $null -ne $_ } | ForEach-Object {
            [pscustomobject]@{ id = [int]$_['id']; author = [string]$(if ($_['reporter']['real_name']) { $_['reporter']['real_name'] } else { $_['reporter']['name'] }); at = "$($_['created_at'])"; text = (Remove-ItlMantisSignature ([string]$_['raw_text'] -replace '\r\n?', "`n")) }
        })
        files = @($ticket['attachments'] | Where-Object { $null -ne $_ -and -not [int]$_['note_id'] } | ForEach-Object {
            [pscustomobject]@{ id = [int]$_['id']; name = [string]$_['filename']; sha256 = [string]$_['sha256']; author = [string]$(if ($_['reporter']['real_name']) { $_['reporter']['real_name'] } else { $_['reporter']['name'] }) }
        })
    }
}

function Remove-ItlMantisSignature { param([AllowEmptyString()][string]$Text) return ([regex]::Replace($Text, "\n*$script:ItlMantisSignature\s*$", '')).Trim() }

function Get-ItlMantisToday { return (Get-Date).ToString('dd.MM.yy', [Globalization.CultureInfo]::InvariantCulture) }

function Format-ItlMantisReply {
    # One coloured mark above the text of the comment, as people write it by hand.
    param([Parameter(Mandatory)][string]$Status, [AllowEmptyString()][string]$Original = '', [AllowEmptyString()][string]$Answer = '', [int]$ReplyTo = 0, [Parameter(Mandatory)][string]$Employee, [string]$Date = (Get-ItlMantisToday))
    $mark = $script:ItlMantisMarks[$Status]
    return "[highlight=$($mark.color)]$Date ${Employee}: $($mark.word)$(if ($ReplyTo) { ". Ответ на ~$ReplyTo" })$(if ($Answer) { ". $Answer" })[/highlight]$(if ($Original) { "`n$Original" })"
}

function ConvertFrom-ItlMantisReply {
    # The mark written here while it is still on top; whatever a person puts above it is new text.
    param([AllowEmptyString()][string]$Text)
    $match = [regex]::Match($Text, "(?s)^\[highlight=[a-z]+\]\d{2}\.\d{2}\.\d{2} (?<name>[^\n:\[]{2,120}): (?<word>$script:ItlMantisWords)(?:\. Ответ на ~(?<note>\d+))?(?:\. (?<answer>.*?))?\[/highlight\](?:\n(?<original>.*))?$")
    if (-not $match.Success) { return $null }
    return [pscustomobject]@{
        status = ($script:ItlMantisMarks.Keys | Where-Object { $script:ItlMantisMarks[$_].word -ceq $match.Groups['word'].Value })
        replyTo = $(if ($match.Groups['note'].Success) { [int]$match.Groups['note'].Value } else { 0 })
        answer = $match.Groups['answer'].Value.Trim(); original = $match.Groups['original'].Value.Trim()
    }
}

function Get-ItlMantisPersonMark {
    # «Бутакова: решено» or «Волкова: исправлено» on top, and nothing else in that line.
    param([AllowEmptyString()][string]$Text)
    $match = [regex]::Match($Text, '^\s*\[highlight=[#\w]+\]\s*(?:\d{1,2}\.\d{1,2}\.\d{2,4}\s+)?[^:\n\[\]]{2,60}:\s*(?<word>решено|принято|исправлено|сделано|готово)[.!\s]*\[/highlight\]', 'IgnoreCase')
    if (-not $match.Success) { return '' }
    return $(if ($match.Groups['word'].Value -in @('решено', 'принято')) { 'Принято' } else { 'Закрыто' })
}

function Split-ItlMantisDocumentsNote {
    # Text of people above or below the list of files is kept apart and survives the next revision.
    param([AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$Issue)
    $match = [regex]::Match($Text, "(?s)^(?<before>.*?)(?<block>\[highlight=yellow\]\d{2}\.\d{2}\.\d{2} [^\n\[]{2,120}: документы по обращению $Issue, редакция (?<revision>\d+)\[/highlight\]\n.*\n- [^\n]*\(файл \d+\)[^\n]*)(?<after>.*)$")
    if (-not $match.Success) { return $null }
    return [pscustomobject]@{ before = $match.Groups['before'].Value.Trim(); block = $match.Groups['block'].Value; after = $match.Groups['after'].Value.Trim(); revision = [int]$match.Groups['revision'].Value }
}

function Test-ItlMantisDocumentsNote { param([AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$Issue) return ($null -ne (Split-ItlMantisDocumentsNote -Text $Text -Issue $Issue)) }

function ConvertFrom-ItlMantisQuestions {
    # Questions of one comment: the comment they belong to, the status and the text.
    param([AllowEmptyString()][string]$Text)
    $words = @($script:ItlMantisMarks.Keys | Where-Object { $_ -clike 'Ждёт*' } | ForEach-Object { $script:ItlMantisMarks[$_].word }) -join '|'
    $match = [regex]::Match($Text, "(?s)^\[highlight=pink\][^\n\[]{2,120}: нужен ответ\[/highlight\]\n(?<body>~\d+, .*)$")
    if (-not $match.Success) { return }
    foreach ($entry in [regex]::Matches($match.Groups['body'].Value, "(?s)(?:^|\n\n)~(?<note>\d+), (?<word>$words): (?<text>.*?)(?=\n\n~\d+, (?:$words): |$)")) {
        [pscustomobject]@{ replyTo = [int]$entry.Groups['note'].Value; answer = $entry.Groups['text'].Value.Trim(); original = ''
            status = ($script:ItlMantisMarks.Keys | Where-Object { $script:ItlMantisMarks[$_].word -ceq $entry.Groups['word'].Value }) }
    }
}

function Get-ItlMantisSubtasks {
    # Every comment of the issue except the ones written here, with its present state.
    param([Parameter(Mandatory)][object]$Data, [AllowNull()][object]$Saved)
    $saved = if ($Saved -is [Collections.IDictionary]) { $Saved } else { @{} }
    $replies = @{}
    $own = @{}
    foreach ($note in @($Data.notes | Sort-Object id)) {
        $documents = Split-ItlMantisDocumentsNote -Text $note.text -Issue $Data.issue
        if ($null -ne $documents -and -not $documents.before) { $own[$note.id] = $true; continue }
        $questions = @(ConvertFrom-ItlMantisQuestions $note.text)
        foreach ($question in $questions) { $own[$note.id] = $true; $replies[$question.replyTo] = [pscustomobject]@{ note = $note; parsed = $question; editable = $false } }
        if ($questions.Count) { continue }
        $parsed = ConvertFrom-ItlMantisReply $note.text
        if ($null -ne $parsed -and $parsed.replyTo) { $own[$note.id] = $true; $replies[$parsed.replyTo] = [pscustomobject]@{ note = $note; parsed = $parsed; editable = $true } }
    }
    foreach ($note in $Data.notes) {
        $hash = Get-ItlTaskHash $note.text 12
        $known = $saved["$($note.id)"]
        $isChanged = $null -ne $known -and $known['hash'] -and $known['hash'] -cne $hash
        $isOwn = $own.ContainsKey($note.id)
        # A person may answer inside a comment written here.
        if ($isOwn -and -not $isChanged) { continue }
        $parsed = if ($isOwn) { $null } else { ConvertFrom-ItlMantisReply $note.text }
        $reply = $replies[$note.id]
        $accepted = if ($isOwn -or $null -ne $parsed) { '' } else { Get-ItlMantisPersonMark $note.text }
        $original = $note.text
        $state = 'new'; $why = ''
        if ($accepted) { $state = $accepted }
        elseif ($isChanged) { $why = if ($known['state'] -ceq 'not-request') { 'изменён после разбора' } else { 'дополнен после ответа' } }
        elseif ($null -ne $parsed) { $state = $parsed.status; $original = $parsed.original }
        elseif ($note.text -cmatch "(?m)^\[highlight=[a-z]+\]\d{2}\.\d{2}\.\d{2} [^\n:\[]{2,120}: (?:$script:ItlMantisWords)\b") { $why = 'дополнен после ответа' }
        elseif ($null -ne $reply) { $state = $reply.parsed.status }
        elseif ($null -ne $known -and $known['state'] -ceq 'not-request') { $state = 'not-request' }
        [pscustomobject]@{ id = $note.id; author = $note.author; at = $note.at; hash = $hash; state = $state; why = $why; original = $original; parsed = $parsed; reply = $reply; closed = ($state -cin @('Закрыто', 'Принято', 'not-request')) }
    }
}

function Save-ItlMantisSubtasks {
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][object]$Data, [AllowEmptyCollection()][object[]]$Subtasks = @(), [AllowNull()][object]$Previous = $Context.record['comments'])
    $open = @($Subtasks | Where-Object { -not $_.closed })
    $previousNotes = if ($Previous -is [Collections.IDictionary]) { $Previous } else { @{} }
    $listed = @($Subtasks | ForEach-Object { $_.id })
    $notes = [ordered]@{}
    foreach ($note in $Data.notes) { if ($note.id -notin $listed) { $notes["$($note.id)"] = [ordered]@{ state = 'own'; hash = (Get-ItlTaskHash $note.text 12) } } }
    foreach ($subtask in $Subtasks) {
        if ($subtask.state -cne 'new') { $notes["$($subtask.id)"] = [ordered]@{ state = $(if ($subtask.state -ceq 'not-request') { 'not-request' } else { 'reply' }); hash = $subtask.hash } }
        # The text known before a change is remembered until the change is answered.
        elseif ($null -ne $previousNotes["$($subtask.id)"]) { $notes["$($subtask.id)"] = $previousNotes["$($subtask.id)"] }
    }
    return (Edit-ItlTaskProgress -Binding $Context.binding -State $Context.state -Rules $Context.rules -Apply {
        param($target)
        $target['comments'] = $notes
        if ($Context.rules.items.mantis.replies) {
            if ($open.Count) { $target['results'].Remove('mantis.replies') }
            else { $target['results']['mantis.replies'] = [ordered]@{ result = 'done'; evidence = "поручений закрыто: $(@($Subtasks | Where-Object { $_.state -cin @('Закрыто', 'Принято') }).Count), без поручения: $(@($Subtasks | Where-Object { $_.state -ceq 'not-request' }).Count)"; at = (Get-Date).ToString('o') } }
        }
    })
}

function Add-ItlMantisSubtaskLines {
    param([Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][Collections.Generic.List[string]]$Lines, [AllowEmptyCollection()][object[]]$Subtasks = @(), [int]$Length = 400)
    if (-not $Subtasks.Count) { $Lines.Add('Комментариев с поручениями нет.') }
    foreach ($subtask in $Subtasks) {
        $name = switch ($subtask.state) { 'new' { "не разобран$(if ($subtask.why) { ", $($subtask.why)" })" } 'not-request' { 'не поручение' } default { $_ } }
        $text = (($subtask.original -replace '\[/?(?:highlight|color|size|quote|b|i|u|s)(?:=[^\]\n]*)?\]', '') -replace '\s+', ' ').Trim()
        $Lines.Add("- ~$($subtask.id), $($subtask.author), $(([string]$subtask.at) -replace '[T ].*$', '') (read=$($subtask.hash)): $name. $(if ($text.Length -gt $Length) { "$($text.Substring(0, $Length))…" } else { $text })")
    }
}

function Invoke-ItlTaskComments {
    param([Parameter(Mandatory)][object]$Context)
    $data = Read-ItlMantisIssue -Issue $Context.issue
    $subtasks = @(Get-ItlMantisSubtasks -Data $data -Saved $Context.record['comments'])
    Save-ItlMantisSubtasks -Context $Context -Data $data -Subtasks $subtasks | Out-Null
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## Обращение $($data.issue): $($data.title)")
    Add-RunUserReportLine -Lines $lines -Label 'Статус' -Value $data.statusName
    $statement = ($data.description -replace '\s+', ' ').Trim()
    Add-RunUserReportLine -Lines $lines -Label 'Постановка' -Value $(if ($statement.Length -gt 600) { "$($statement.Substring(0, 600))…" } else { $statement })
    $lines.Add('')
    Add-ItlMantisSubtaskLines -Lines $lines -Subtasks $subtasks
    $open = @($subtasks | Where-Object { -not $_.closed })
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $(if ($open.Count) { 'покажите пользователю постановку и поручения раздельно; ответы и комментарии без поручения запишите шагом reply' } else { 'открытых поручений нет' })
    return $lines
}

function Read-ItlTaskFileJson {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Path, [Parameter(Mandatory)][string]$What)
    if (-not $Path) { throw "TASK_FILE_REQUIRED: pass $What in -TaskFile." }
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($script:ProjectRoot, $Path))
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "TASK_FILE_REQUIRED: '$full' does not exist. Pass $What in -TaskFile." }
    try { $value = ConvertTo-ItlTaskTable (Read-Utf8Text -Path $full | ConvertFrom-Json) } catch { throw "TASK_FILE_INVALID: '$full' is not JSON. $($_.Exception.Message)" }
    if ($value -isnot [Collections.IDictionary]) { throw "TASK_FILE_INVALID: '$full' must hold one JSON object with $What." }
    return [pscustomobject]@{ path = $full; value = $value }
}

function Test-ItlMantisEditDenied { param([AllowEmptyString()][string]$Message) return ($Message -cmatch 'bugnote_user_edit_threshold|update_bugnote_threshold') }

function Write-ItlMantisReply {
    # Returns '' on success or the reason why this one comment was not written.
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][Collections.IDictionary]$Reply, [Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Saved, [int]$Question = 0)
    $answer = if ($Question) { "Вопрос в ~$Question" } else { Get-ItlMantisAnswer $Reply }
    $employee = Assert-ItlEmployeeName
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $data = Read-ItlMantisIssue -Issue $Context.issue
        $subtask = Get-ItlMantisSubtasks -Data $data -Saved $Context.record['comments'] | Where-Object { $_.id -eq [int]$Reply['comment'] } | Select-Object -First 1
        if ($null -eq $subtask) { return 'комментария больше нет или он недоступен' }
        $present = if ($null -ne $subtask.parsed) { $subtask.parsed } elseif ($null -ne $subtask.reply -and $subtask.reply.editable) { $subtask.reply.parsed } else { $null }
        if (-not $subtask.why -and $null -ne $present -and $present.status -ceq $Reply['status'] -and $present.answer -ceq $answer) { return '' }
        if ($subtask.hash -cne [string]$Reply['read']) { return "комментарий изменился после чтения, прочитайте его заново (read=$($subtask.hash))" }
        $viaNote = $null -ne $subtask.reply -and $subtask.reply.editable -and $null -eq $subtask.parsed
        for ($route = 1; $route -le 2; $route++) {
            if ($viaNote) {
                # The question already stands in its own comment.
                if ($Question) { return '' }
                $text = Format-ItlMantisReply -Status $Reply['status'] -Original $(if ($null -ne $subtask.reply -and $subtask.reply.editable) { $subtask.reply.parsed.original }) -Answer $answer -ReplyTo $subtask.id -Employee $employee
            } else { $text = Format-ItlMantisReply -Status $Reply['status'] -Original $subtask.original -Answer $answer -Employee $employee }
            $target = if (-not $viaNote) { $subtask.id } elseif ($null -ne $subtask.reply -and $subtask.reply.editable) { $subtask.reply.note.id } else { 0 }
            $step = if (-not $target) { [ordered]@{ action = 'add_comment'; issue_id = [int]$Context.issue; fields = [ordered]@{ text = $text } } }
                else { [ordered]@{ action = 'update_comment'; issue_id = [int]$Context.issue; note_id = $target; fields = [ordered]@{ text = $text }; expected_version = $data.version } }
            $written = Invoke-ItlMantisWrite -OperationId "itl-reply-$($Context.issue)-$($subtask.id)-$(Get-ItlTaskHash "$($step['action'])`n$text`n$($data.version)" 16)" -Step $step
            if ($viaNote -or $written.status -cne 'failed' -or -not (Test-ItlMantisEditDenied $written.error)) { break }
            # Someone else's comment may be closed for editing: the answer goes next to it.
            $viaNote = $true
        }
        if ($written.status -ceq 'succeeded') {
            # The own change is no news; a change of a person that nobody has read yet still is.
            if ($target) {
                $before = $data.notes | Where-Object { $_.id -eq $target } | Select-Object -First 1
                $known = $Saved["$target"]
                if ($target -eq $subtask.id -or ($null -ne $known -and $known['hash'] -ceq (Get-ItlTaskHash $before.text 12))) { $Saved.Remove("$target") }
            }
            return ''
        }
        if ($written.status -cne 'conflict') { return "Mantis не подтвердил запись ($($written.status)): $($written.error)" }
    }
    return 'обращение меняют одновременно, повторите команду'
}

function Get-ItlMantisAnswer { param([Parameter(Mandatory)][Collections.IDictionary]$Reply) return (([string]$Reply['answer'] -replace '\r\n?', "`n") -replace '\[/?highlight[^\]\n]*\]', '').Trim() }

function Send-ItlMantisQuestions {
    # Mantis 2.28 sends no mail about an edited comment, only about a new one. The question therefore
    # stands in one new comment, and the comment it belongs to only gets a mark with its number.
    param([Parameter(Mandatory)][object]$Context, [AllowEmptyCollection()][object[]]$Replies = @())
    $found = @{}
    if (-not $Replies.Count) { return $found }
    $data = Read-ItlMantisIssue -Issue $Context.issue
    $known = @{}
    foreach ($note in @($data.notes | Sort-Object id)) { foreach ($question in @(ConvertFrom-ItlMantisQuestions $note.text)) { $known["$($question.replyTo)|$($question.status)|$($question.answer)"] = $note.id } }
    $subtasks = @(Get-ItlMantisSubtasks -Data $data -Saved $Context.record['comments'])
    $asked = @(foreach ($reply in $Replies) {
        $id = $known["$($reply['comment'])|$($reply['status'])|$(Get-ItlMantisAnswer $reply)"]
        if ($id) { $found[[int]$reply['comment']] = $id; continue }
        if (@($subtasks | Where-Object { $_.id -eq [int]$reply['comment'] -and $_.hash -ceq [string]$reply['read'] }).Count) { $reply }
    })
    if (-not $asked.Count) { return $found }
    $text = "[highlight=pink]$(Assert-ItlEmployeeName): нужен ответ[/highlight]`n" + (@($asked | ForEach-Object { "~$($_['comment']), $($script:ItlMantisMarks[[string]$_['status']].word): $(Get-ItlMantisAnswer $_)" }) -join "`n`n")
    $written = Invoke-ItlMantisWrite -OperationId "itl-ask-$($Context.issue)-$(Get-ItlTaskHash $text 24)" -Step ([ordered]@{ action = 'add_comment'; issue_id = [int]$Context.issue; fields = [ordered]@{ text = $text } })
    if ($written.status -cne 'succeeded') { throw "TASK_MANTIS_REFUSED: the question is not confirmed ($($written.status)): $($written.error). No comment was marked; correct the cause and repeat the same command." }
    foreach ($reply in $asked) { $found[[int]$reply['comment']] = [int]$written.result['note_id'] }
    return $found
}

function Invoke-ItlTaskReply {
    param([Parameter(Mandatory)][object]$Context, [AllowEmptyString()][string]$File)
    $request = Read-ItlTaskFileJson -Path $File -What 'the answers {"replies":[{"comment":1,"read":"…","status":"Закрыто","answer":"…"}],"notRequests":[{"comment":2,"read":"…"}]}'
    $replies = @($request.value['replies'] | Where-Object { $null -ne $_ })
    $notRequests = @($request.value['notRequests'] | Where-Object { $null -ne $_ })
    foreach ($entry in @($replies) + @($notRequests)) {
        if ($entry -isnot [Collections.IDictionary] -or [string]$entry['comment'] -cnotmatch '^[1-9]\d*$' -or -not $entry['read']) { throw "TASK_FILE_INVALID: every entry needs the comment number and the read value reported by the step comments. Nothing was written." }
    }
    foreach ($reply in $replies) {
        if ([string]$reply['status'] -cnotin $script:ItlMantisStatuses) { throw "TASK_FILE_INVALID: comment $($reply['comment']) has the status '$($reply['status'])'. Use one of: $($script:ItlMantisStatuses -join ', '). Nothing was written." }
        if ($reply['status'] -cne 'В работе' -and -not ([string]$reply['answer']).Trim()) { throw "TASK_FILE_INVALID: comment $($reply['comment']) with the status '$($reply['status'])' needs an answer. Nothing was written." }
    }
    $problems = [Collections.Generic.List[string]]::new()
    $saved = [ordered]@{}
    if ($Context.record['comments'] -is [Collections.IDictionary]) { foreach ($name in @($Context.record['comments'].Keys)) { $saved[$name] = $Context.record['comments'][$name] } }
    $questions = Send-ItlMantisQuestions -Context $Context -Replies @($replies | Where-Object { [string]$_['status'] -clike 'Ждёт*' })
    foreach ($reply in $replies) {
        $problem = Write-ItlMantisReply -Context $Context -Reply $reply -Saved $saved -Question ([int]$questions[[int]$reply['comment']])
        if ($problem) { $problems.Add("- ~$($reply['comment']): $problem") }
    }
    $data = Read-ItlMantisIssue -Issue $Context.issue
    foreach ($entry in $notRequests) {
        $note = $data.notes | Where-Object { $_.id -eq [int]$entry['comment'] } | Select-Object -First 1
        if ($null -eq $note -or (Get-ItlTaskHash $note.text 12) -cne [string]$entry['read']) { $problems.Add("- ~$($entry['comment']): комментарий изменился после чтения или недоступен"); continue }
        $saved["$($entry['comment'])"] = [ordered]@{ state = 'not-request'; hash = [string]$entry['read'] }
    }
    $subtasks = @(Get-ItlMantisSubtasks -Data $data -Saved $saved)
    Save-ItlMantisSubtasks -Context $Context -Data $data -Subtasks $subtasks -Previous $saved | Out-Null
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## Поручения обращения $($Context.issue)")
    Add-ItlMantisSubtaskLines -Lines $lines -Subtasks $subtasks -Length 120
    if ($problems.Count) { $lines.Add('Не записано:'); $lines.AddRange($problems) }
    $open = @($subtasks | Where-Object { -not $_.closed })
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $(if ($problems.Count) { 'прочитайте названные комментарии шагом comments и повторите reply для них' } elseif ($open.Count) { "открыты: $(@($open | ForEach-Object { "~$($_.id)" }) -join ', ')" } else { 'все поручения закрыты' })
    return $lines
}

function Get-ItlTaskDocumentState {
    # What the issue holds now for every document: the file in force, older ones and their origin.
    param([Parameter(Mandatory)][object]$Data, [AllowNull()][object]$Saved)
    $note = $Data.notes | Where-Object { Test-ItlMantisDocumentsNote -Text $_.text -Issue $Data.issue } | Sort-Object id | Select-Object -First 1
    $listed = @{}
    $revision = 0
    if ($null -ne $note) {
        $revision = (Split-ItlMantisDocumentsNote -Text $note.text -Issue $Data.issue).revision
        foreach ($match in [regex]::Matches($note.text, '(?m)^- .+ \(файл (\d+)\)$')) { $listed[[int]$match.Groups[1].Value] = $true }
    }
    $savedFiles = if ($Saved -is [Collections.IDictionary] -and $Saved['files'] -is [Collections.IDictionary]) { $Saved['files'] } else { @{} }
    foreach ($entry in @($savedFiles.Values)) { if ($entry['own']) { $listed[[int]$entry['id']] = $true } }
    $kinds = [ordered]@{}
    foreach ($kind in $script:ItlTaskDocumentKinds.Keys) {
        $label = [regex]::Escape($script:ItlTaskDocumentKinds[$kind].label)
        $files = @($Data.files | Where-Object { $_.name -match "^(?:$script:ItlTaskDocumentPrefix)?$label $($Data.issue)\b" } | Sort-Object id -Descending | ForEach-Object {
            $number = [regex]::Match($_.name, 'редакция (\d+)')
            [pscustomobject]@{ id = $_.id; name = $_.name; sha256 = $_.sha256; author = $_.author; revision = $(if ($number.Success) { [int]$number.Groups[1].Value } else { 0 }); own = $listed.ContainsKey($_.id) }
        })
        $kinds[$kind] = [pscustomobject]@{ kind = $kind; latest = ($files | Select-Object -First 1); older = @($files | Select-Object -Skip 1); base = $savedFiles[$kind] }
    }
    return [pscustomobject]@{ note = $note; revision = $revision; kinds = $kinds }
}

function Get-ItlMantisFile {
    param([Parameter(Mandatory)][string]$Issue, [Parameter(Mandatory)][int]$Id)
    $attachment = (Invoke-ItlMantisTool -Name 'get_attachment' -Arguments ([ordered]@{ issue_id = [int]$Issue; file_id = $Id; include_content = $true }))['attachment']
    $bytes = [Convert]::FromBase64String([string]$attachment['content_base64'])
    if (-not $bytes.Length -or ($attachment['sha256'] -and (Get-ItlTaskHash $bytes) -cne [string]$attachment['sha256'])) { throw "TASK_MANTIS_REFUSED: file $Id was not received completely. Repeat the command." }
    return , $bytes
}

function Save-ItlTaskDocuments {
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][Collections.IDictionary]$Files, [int]$Revision = 0, [int]$Note = 0, [string]$Evidence = '', [string]$Forget = '')
    return (Edit-ItlTaskProgress -Binding $Context.binding -State $Context.state -Rules $Context.rules -Apply {
        param($target)
        $target['documents'] = [ordered]@{ revision = $Revision; note = $Note; files = $Files }
        if ($Forget -and $target['comments'] -is [Collections.IDictionary]) { $target['comments'].Remove($Forget) }
        if ($Evidence -and $Context.rules.items.mantis.documents) { $target['results']['mantis.documents'] = [ordered]@{ result = 'done'; evidence = $Evidence; at = (Get-Date).ToString('o') } }
    })
}

function Invoke-ItlTaskDocuments {
    # Brings the revision in force into the project: the next one continues it, whoever wrote it.
    param([Parameter(Mandatory)][object]$Context, [switch]$TakeMantis)
    $data = Read-ItlMantisIssue -Issue $Context.issue -Files
    $documents = Get-ItlTaskDocumentState -Data $data -Saved $Context.record['documents']
    $folder = Get-ItlTaskFolder $Context.key
    $files = [ordered]@{}
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## Документы обращения $($Context.issue)")
    $conflicts = @()
    foreach ($kind in $documents.kinds.Keys) {
        $entry = $documents.kinds[$kind]
        $path = Join-Path $folder $script:ItlTaskDocumentKinds[$kind].file
        if ($null -eq $entry.latest) {
            $lines.Add("- $($script:ItlTaskDocumentKinds[$kind].label): в обращении нет$(if (Test-Path -LiteralPath $path -PathType Leaf) { ", подготовлен $path" })")
            continue
        }
        $bytes = Get-ItlMantisFile -Issue $Context.issue -Id $entry.latest.id
        $hash = Get-ItlTaskHash $bytes
        $local = if (Test-Path -LiteralPath $path -PathType Leaf) { Get-ItlTaskHash ([IO.File]::ReadAllBytes($path)) } else { '' }
        $origin = "$($entry.latest.name) (файл $($entry.latest.id)$(if (-not $entry.latest.own) { ", приложил $($entry.latest.author), не из комплекта" }))"
        $known = $null -ne $entry.base -and [int]$entry.base['id'] -eq $entry.latest.id
        if ($local -and $local -cne $hash -and $known) {
            $files[$kind] = $entry.base
            $lines.Add("- ${origin}: в проекте лежит неопубликованная правка на его основе. $path")
            continue
        }
        if ($local -and $local -cne $hash -and -not ($null -ne $entry.base -and $local -ceq [string]$entry.base['sha256'])) {
            $extension = [IO.Path]::GetExtension($path)
            $stem = $path.Substring(0, $path.Length - $extension.Length)
            if (-not $TakeMantis) {
                Write-ItlTaskFile -Path "$stem (из Mantis)$extension" -Bytes $bytes
                if ($null -ne $entry.base) { $files[$kind] = $entry.base }
                $conflicts += "$origin и неопубликованная правка $path"
                continue
            }
            Copy-Item -LiteralPath $path -Destination "$stem (локальная правка)$extension" -Force
            $lines.Add("- Локальная правка сохранена: $stem (локальная правка)$extension. Перенесите её в новую редакцию")
        }
        if ($local -cne $hash) { Write-ItlTaskFile -Path $path -Bytes $bytes }
        $files[$kind] = [ordered]@{ id = $entry.latest.id; name = $entry.latest.name; sha256 = $hash; own = $entry.latest.own }
        $lines.Add("- ${origin}: основа следующей редакции. $path")
    }
    Save-ItlTaskDocuments -Context $Context -Files $files -Revision $documents.revision -Note $(if ($null -ne $documents.note) { $documents.note.id } else { 0 }) | Out-Null
    foreach ($conflict in $conflicts) { $lines.Add("- Расхождение: $conflict. Рядом лежит файл «(из Mantis)»") }
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $(if ($conflicts.Count) { 'возьмите за основу файл из Mantis шагом documents -Force: локальная правка сохранится рядом, перенесите её в новую редакцию' } else { 'дополняйте эти файлы: новая редакция описывает все доработки обращения, а не только последнюю' })
    return $lines
}

function Read-ItlTaskDocumentSet {
    # The package of itl-document-change, checked against its own manifest.
    param([Parameter(Mandatory)][string]$File)
    $manifest = Read-ItlTaskFileJson -Path $File -What 'the document-set.json of itl-document-change'
    $result = [ordered]@{}
    foreach ($kind in 'technical', 'user') {
        $name = $script:ItlTaskDocumentKinds[$kind].file
        $declared = if ($manifest.value['files'] -is [Collections.IDictionary]) { $manifest.value['files'][$name] } else { $null }
        $path = Join-Path (Split-Path -Parent $manifest.path) $name
        if ($declared -isnot [Collections.IDictionary] -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "TASK_DOCUMENTS_INVALID: '$($manifest.path)' has no $name. Prepare the package with itl-document-change again. Nothing was published." }
        $bytes = [IO.File]::ReadAllBytes($path)
        if (-not $bytes.Length -or (Get-ItlTaskHash $bytes) -cne ([string]$declared['sha256']).ToLowerInvariant()) { throw "TASK_DOCUMENTS_INVALID: $name differs from the hash in '$($manifest.path)'. Finish the document, update the manifest and repeat. Nothing was published." }
        if ($name -clike '*.docx') {
            Add-Type -AssemblyName System.IO.Compression
            try {
                $zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($bytes, $false))
                try { if ($null -eq $zip.GetEntry('word/document.xml')) { throw 'no word/document.xml' } } finally { $zip.Dispose() }
            } catch { throw "TASK_DOCUMENTS_INVALID: $name is not a readable Word document. Nothing was published. $($_.Exception.Message)" }
        }
        $result[$kind] = [pscustomobject]@{ path = $path; bytes = $bytes; sha256 = (Get-ItlTaskHash $bytes) }
    }
    return $result
}

function Remove-ItlTaskOldDocument {
    # '' when the replaced file is gone, otherwise the reason it stays.
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][int]$Old, [Parameter(Mandatory)][int]$New)
    try {
        $removed = Invoke-ItlMantisWrite -OperationId "itl-file-delete-$($Context.issue)-$Old-$New" -Step ([ordered]@{ action = 'delete_file'; issue_id = [int]$Context.issue; file_id = $Old; replacement_file_id = $New })
    } catch {
        if ($_.Exception.Message -clike '*Unsupported write action*') { return 'сервер Mantis MCP ещё не умеет удалять файлы, его нужно обновить' }
        throw
    }
    if ($removed.status -ceq 'succeeded') { return '' }
    if ($removed.error -cmatch 'was not uploaded through this server|differs from the uploaded one') { return 'сервер не подтвердил, что файл приложен им и не менялся; удалить может человек' }
    return "Mantis не удалил файл; служебной учётной записи нужно право удалять свои вложения (allow_delete_own_attachments) или уровень delete_attachments_threshold$(if ($removed.error) { ". Ответ: $($removed.error)" })"
}

function Invoke-ItlTaskPublish {
    # New file, comparison, removal of the old one, then the comment: a break at any point leaves
    # a complete file, and repeating the command finishes the rest.
    param([Parameter(Mandatory)][object]$Context, [AllowEmptyString()][string]$File, [AllowEmptyString()][string]$Summary)
    if (-not $Summary.Trim()) { throw 'TASK_TEXT_REQUIRED: -TaskText says in one or two sentences what changed in the documents.' }
    $local = if ($File) { Read-ItlTaskDocumentSet -File $File } else { [ordered]@{} }
    $folder = Get-ItlTaskFolder $Context.key
    $helpPath = Join-Path $folder $script:ItlTaskDocumentKinds.help.file
    if (Test-Path -LiteralPath $helpPath -PathType Leaf) { $bytes = [IO.File]::ReadAllBytes($helpPath); $local['help'] = [pscustomobject]@{ path = $helpPath; bytes = $bytes; sha256 = (Get-ItlTaskHash $bytes) } }
    $data = Read-ItlMantisIssue -Issue $Context.issue -Files
    $documents = Get-ItlTaskDocumentState -Data $data -Saved $Context.record['documents']
    $missing = @('technical', 'user' | Where-Object { -not $local.Contains($_) -and $null -eq $documents.kinds[$_].latest })
    if ($missing.Count) { throw "TASK_FILE_REQUIRED: the issue has no $(@($missing | ForEach-Object { $script:ItlTaskDocumentKinds[$_].label }) -join ', '). Prepare the package with itl-document-change and pass its document-set.json in -TaskFile. Nothing was published." }
    $upload = @()
    $stale = @()
    foreach ($kind in @($local.Keys)) {
        $latest = $documents.kinds[$kind].latest
        if ($null -eq $latest) { $upload += $kind; continue }
        if (-not $latest.sha256) { $latest.sha256 = Get-ItlTaskHash (Get-ItlMantisFile -Issue $Context.issue -Id $latest.id) }
        if ($latest.sha256 -ceq $local[$kind].sha256) { continue }
        $base = $documents.kinds[$kind].base
        if ($null -eq $base -or [int]$base['id'] -ne $latest.id) { $stale += "$($latest.name) (файл $($latest.id), $($latest.author))" } else { $upload += $kind }
    }
    if ($stale.Count) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Выполните task-completion -TaskCompletionStep documents, внесите новую доработку в полученные файлы и повторите publish. Прежний текст других доработок должен остаться.'
        throw "TASK_DOCUMENTS_CHANGED: the issue holds a revision this one was not built from: $($stale -join '; '). Nothing was published, so nobody's text is lost. Follow requiredAction."
    }
    # An interrupted publication already has files of the next revision: keep its number.
    $numbers = @(foreach ($entry in $documents.kinds.Values) { @($entry.latest) + @($entry.older) | Where-Object { $null -ne $_ } | ForEach-Object { $_.revision } }) + @($documents.revision)
    $highest = [int]($numbers | Measure-Object -Maximum).Maximum
    $started = @(foreach ($kind in $local.Keys) { $latest = $documents.kinds[$kind].latest; if ($kind -cnotin $upload -and $null -ne $latest -and -not $latest.own -and $latest.revision -gt $documents.revision) { $latest.revision } })
    $revision = if ($started.Count) { [int]($started | Measure-Object -Maximum).Maximum } elseif ($upload.Count) { $highest + 1 } else { [Math]::Max(1, $documents.revision) }
    $inForce = [ordered]@{}
    $kept = [Collections.Generic.List[object]]::new()
    foreach ($kind in $documents.kinds.Keys) {
        $entry = $documents.kinds[$kind]
        $current = $entry.latest
        if ($kind -cin $upload) {
            $name = "$script:ItlTaskDocumentPrefix$($script:ItlTaskDocumentKinds[$kind].label) $($Context.issue), редакция $revision$([IO.Path]::GetExtension($local[$kind].path))"
            $written = Invoke-ItlMantisWrite -OperationId "itl-file-$($Context.issue)-$kind-$revision-$($local[$kind].sha256.Substring(0, 16))" -Step ([ordered]@{ action = 'upload_file'; issue_id = [int]$Context.issue; file = [ordered]@{ name = $name; content = [Convert]::ToBase64String($local[$kind].bytes) } })
            if ($written.status -cne 'succeeded' -or -not [int]$written.result['file_id']) { throw "TASK_MANTIS_REFUSED: '$name' is not confirmed ($($written.status)): $($written.error). The previous files are intact. Correct the cause and repeat the same command." }
            $id = [int]$written.result['file_id']
            if ((Get-ItlTaskHash (Get-ItlMantisFile -Issue $Context.issue -Id $id)) -cne $local[$kind].sha256) { throw "TASK_MANTIS_REFUSED: file $id differs from '$($local[$kind].path)'. The previous files are intact; repeat the same command." }
            if ($null -ne $current) { $entry.older = @($current) + @($entry.older) }
            $current = [pscustomobject]@{ id = $id; name = $name; sha256 = $local[$kind].sha256; author = ''; revision = $revision; own = $true }
        }
        if ($null -eq $current) { continue }
        if (-not $current.sha256) { $current.sha256 = Get-ItlTaskHash (Get-ItlMantisFile -Issue $Context.issue -Id $current.id) }
        $inForce[$kind] = $current
        foreach ($old in $entry.older) {
            $reason = if ($old.own) { Remove-ItlTaskOldDocument -Context $Context -Old $old.id -New $current.id } else { "приложил $($old.author); файл не удаляется без согласия человека" }
            if ($reason) { $kept.Add([pscustomobject]@{ name = $old.name; id = $old.id; reason = $reason; own = $old.own; author = $old.author }) }
        }
    }
    $delivery = @($Context.record['deliveries'].Values | ForEach-Object { Get-ItlTaskDeliveryEvidence $_ }) -join '; '
    $text = @(
        "[highlight=yellow]$(Get-ItlMantisToday) $(Assert-ItlEmployeeName): документы по обращению $($Context.issue), редакция $revision[/highlight]"
        "Помещение: $(if ($delivery) { $delivery } else { 'ещё не выполнено' })"
        "Что изменилось: $(ConvertTo-ItlTaskLine $Summary)", ''
        '[b]Действующие файлы[/b]'
        @($inForce.Values | ForEach-Object { "- $($_.name) (файл $($_.id))$(if ($_.author -and -not $_.own) { ", приложил $($_.author)" })" })
        $(if ($kept.Count) { @('', '[b]Устаревшие файлы, вместо них действуют названные выше[/b]') + @($kept | ForEach-Object { "- $($_.name) (файл $($_.id))$(if (-not $_.own) { ", приложил $($_.author)" })" }) })
    ) | Where-Object { $null -ne $_ }
    $block = @($text) -join "`n"
    $undated = { param($value) $value -creplace '^\[highlight=yellow\]\d{2}\.\d{2}\.\d{2} [^\n]*?: документы', 'документы' }
    $note = 0
    $forget = ''
    for ($attempt = 1; $attempt -le 3 -and -not $note; $attempt++) {
        $data = Read-ItlMantisIssue -Issue $Context.issue
        $present = $data.notes | Where-Object { Test-ItlMantisDocumentsNote -Text $_.text -Issue $Context.issue } | Sort-Object id | Select-Object -First 1
        # A repeat on another day must not touch a comment that already says everything.
        $parts = if ($null -ne $present) { Split-ItlMantisDocumentsNote -Text $present.text -Issue $Context.issue }
        if ($null -ne $parts -and (& $undated $parts.block) -ceq (& $undated $block)) { $note = $present.id; break }
        $text = if ($null -ne $parts) { @(@($parts.before, $block) | Where-Object { $_ }) -join "`n" } else { $block }
        if ($null -ne $parts -and $parts.after) { $text += "`n`n$($parts.after)" }
        $step = if ($null -eq $present) { [ordered]@{ action = 'add_comment'; issue_id = [int]$Context.issue; fields = [ordered]@{ text = $text } } }
            else { [ordered]@{ action = 'update_comment'; issue_id = [int]$Context.issue; note_id = $present.id; fields = [ordered]@{ text = $text }; expected_version = $data.version } }
        $written = Invoke-ItlMantisWrite -OperationId "itl-docs-$($Context.issue)-$(Get-ItlTaskHash "$($step['action'])`n$text`n$(if ($null -ne $present) { $data.version })" 16)" -Step $step
        if ($written.status -ceq 'succeeded') {
            $note = [int]$written.result['note_id']
            # The own change is no news; a change of a person that nobody has read yet still is.
            $comments = $Context.record['comments']
            if ($null -ne $present -and $comments -is [Collections.IDictionary] -and $null -ne $comments["$note"] -and $comments["$note"]['hash'] -ceq (Get-ItlTaskHash $present.text 12)) { $forget = "$note" }
        }
        elseif ($written.status -cne 'conflict') { throw "TASK_MANTIS_REFUSED: the files are in place, but their comment is not confirmed ($($written.status)): $($written.error). Correct the cause and repeat the same command: it finishes only the comment." }
    }
    if (-not $note) { throw 'TASK_MANTIS_REFUSED: the files are in place, but the issue is being changed at the same time. Repeat the same command: it finishes only the comment.' }
    $files = [ordered]@{}
    foreach ($kind in $inForce.Keys) { $files[$kind] = [ordered]@{ id = $inForce[$kind].id; name = $inForce[$kind].name; sha256 = $inForce[$kind].sha256; own = $inForce[$kind].own } }
    foreach ($kind in 'technical', 'user') { if ($local.Contains($kind)) { Write-ItlTaskFile -Path (Join-Path $folder $script:ItlTaskDocumentKinds[$kind].file) -Bytes $local[$kind].bytes } }
    Save-ItlTaskDocuments -Context $Context -Files $files -Revision $revision -Note $note -Forget $forget -Evidence "редакция $revision, комментарий ~$note$(if ($kept.Count) { "; остались устаревшие файлы: $(@($kept | ForEach-Object { $_.id }) -join ', ')" })" | Out-Null
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## Документы обращения $($Context.issue), редакция $revision")
    foreach ($current in $inForce.Values) { $lines.Add("- $($current.name) (файл $($current.id))") }
    foreach ($old in $kept) { $lines.Add("- Устаревший файл остался: $($old.name) (файл $($old.id)). Причина: $($old.reason)") }
    Add-RunUserReportLine -Lines $lines -Label 'Комментарий о комплекте' -Value "~$note"
    if ($kept.Count) { Add-RunUserReportLine -Lines $lines -Label 'Повтор' -Value 'когда причина устранена, повторите publish: он уберёт только устаревшие файлы' }
    return $lines
}

function Set-ItlMantisStatus {
    param([Parameter(Mandatory)][object]$Context, [Parameter(Mandatory)][object]$Data, [Parameter(Mandatory)][int]$Status, [Parameter(Mandatory)][int]$Resolution)
    return (Invoke-ItlMantisWrite -OperationId "itl-status-$($Context.issue)-$Status-$(Get-ItlTaskHash $Data.version 16)" -Step ([ordered]@{
        action = 'update_issue'; issue_id = [int]$Context.issue; fields = [ordered]@{ status = [ordered]@{ id = $Status }; resolution = [ordered]@{ id = $Resolution } }; expected_version = $Data.version }))
}

function Get-ItlMantisResolvedStatus {
    param([Parameter(Mandatory)][int]$Project)
    $config = (Invoke-ItlMantisTool -Name 'mantis_metadata' -Arguments ([ordered]@{ project_id = $Project }))['config']
    if ($config -is [Collections.IDictionary] -and [string]$config['bug_resolved_status_threshold'] -cmatch '^\d+$') { return [int]$config['bug_resolved_status_threshold'] }
    return 80
}

function Invoke-ItlTaskResolve {
    param([Parameter(Mandatory)][object]$Context)
    if (-not $Context.rules.items.mantis.resolve) { throw 'TASK_ITEM_UNKNOWN: the rules of this project do not change the status of the issue.' }
    $written = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        # A request that appeared a minute ago must keep the issue open.
        $data = Read-ItlMantisIssue -Issue $Context.issue
        $record = $Context.record
        if ($Context.rules.items.mantis.replies) {
            $subtasks = @(Get-ItlMantisSubtasks -Data $data -Saved $record['comments'])
            $record = Save-ItlMantisSubtasks -Context $Context -Data $data -Subtasks $subtasks
            $waiting = @($subtasks | Where-Object { -not $_.closed })
            if ($waiting.Count) { throw "TASK_RESOLVE_NOT_READY: the issue stays open, these comments are not closed: $(@($waiting | ForEach-Object { "~$($_.id) ($(if ($_.state -ceq 'new') { "не разобран$(if ($_.why) { ", $($_.why)" })" } else { $_.state }))" }) -join ', '). Read them with the step comments and answer with reply." }
        }
        $open = @(Get-ItlTaskItems -Rules $Context.rules -Record $record -Binding $Context.binding | Where-Object { $_.id -cne 'mantis.resolve' -and $_.result -cnotin $script:ItlTaskClosedResults })
        if ($open.Count) { throw "TASK_RESOLVE_NOT_READY: finish first: $(@($open.id) -join ', '). An item may also be not-applicable with a reason or skipped by the user's decision." }
        $resolved = Get-ItlMantisResolvedStatus -Project $data.project
        if ($data.status -ge $resolved) { $written = [pscustomobject]@{ status = 'succeeded'; error = '' }; break }
        $written = Set-ItlMantisStatus -Context $Context -Data $data -Status $resolved -Resolution 20
        if ($written.status -cne 'conflict') { break }
    }
    if ($written.status -cne 'succeeded') { throw "TASK_MANTIS_REFUSED: the status is not confirmed ($($written.status)): $($written.error). The issue keeps its status; the results are saved. If a right or a workflow step is missing, name it to the user and repeat resolve later, or ask a person to resolve the issue and repeat: the helper then only confirms it." }
    return (Edit-ItlTaskProgress -Binding $Context.binding -State $Context.state -Rules $Context.rules -Apply { param($target) $target['results']['mantis.resolve'] = [ordered]@{ result = 'done'; evidence = "«Решено» подтверждено чтением обращения $($Context.issue)"; at = (Get-Date).ToString('o') } })
}

function Invoke-ItlTaskReopen {
    param([Parameter(Mandatory)][object]$Context)
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("## Обращение $($Context.issue)")
    $data = Read-ItlMantisIssue -Issue $Context.issue
    $resolved = Get-ItlMantisResolvedStatus -Project $data.project
    if ($data.status -lt $resolved) { $lines.Add("- Уже в работе: $($data.statusName)"); return $lines }
    # «Назначена» means work; «нужен отклик» is the standard way back where the workflow allows nothing else.
    foreach ($status in 50, 20) {
        $data = Read-ItlMantisIssue -Issue $Context.issue
        $written = Set-ItlMantisStatus -Context $Context -Data $data -Status $status -Resolution 30
        if ($written.status -ceq 'succeeded') { break }
        if ($written.status -cne 'failed') { break }
    }
    if ($written.status -cne 'succeeded') { throw "TASK_MANTIS_REFUSED: the issue was not returned to work ($($written.status)): $($written.error). Nothing else was changed. Ask a person with the right to reopen it, then continue." }
    if ($Context.record['results'].Contains('mantis.resolve')) { Edit-ItlTaskProgress -Binding $Context.binding -State $Context.state -Rules $Context.rules -Apply { param($target) $target['results'].Remove('mantis.resolve') } | Out-Null }
    $lines.Add('- Возвращено в работу. Комплект документов остаётся прежним и будет дополнен')
    return $lines
}
