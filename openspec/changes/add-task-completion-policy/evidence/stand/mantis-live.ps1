# Walks a finished task through a real Mantis MCP server: comments, two revisions of the
# documents, removal of the replaced files, the final status and the return to work.
# Writes to ONE test issue. The operation ids are fixed by -Run, so a repeated call with the
# same value continues that issue and creates no other; -Issue takes an existing test issue.
# Not a gate test.
param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][uri]$Url,
    [Parameter(Mandatory)][int]$MantisProject,
    [Parameter(Mandatory)][int]$Category,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]{4,30}$')][string]$Run,
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$Employee,
    [int]$Issue = 0
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$stand = $PSBoundParameters
[void][IO.Directory]::CreateDirectory($Folder)
$TestDrive = $Folder
. (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot (Join-Path $Folder 'helper-root') -Action help *> $null
Set-StrictMode -Version Latest
$RepoRoot = $stand.RepoRoot
. (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
. Import-ItlProductProject
foreach ($name in 'task-record', 'task-document', 'task-mantis') { . (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$name.ps1") }
. (Join-Path $RepoRoot 'tests/pester/TaskCompletion.TestSupport.ps1')
$script:Employee = $stand.Employee
function Confirm-Fact { param([string]$Name, [bool]$Value) if (-not $Value) { throw "FAILED: $Name" }; "ok: $Name" }
function Get-Refusal { param([scriptblock]$Action) try { $null = & $Action } catch { return $_.Exception.Message }; return '' }

$project = New-TaskProject '{ "mantis": { "mode": "required" }, "comments": { "mode": "off" }, "help": { "mode": "off" }, "delivery": { "mode": "off" } }'
# The address comes from the client settings of the project, as it does for a user.
[Environment]::SetEnvironmentVariable('AGENT_TOOLS', 'claude-code', 'Process')
$adapter = Get-ItlClientAdapter -Client (Get-ItlActiveClient)
Write-FixtureFile $project.tree $adapter.mcpPath (@{ $adapter.mcpContainer = @{ 'itl-mantis-ticket-mcp' = @{ type = 'http'; url = [string]$stand.Url } } } | ConvertTo-Json -Depth 5)
Confirm-Fact 'address found in the project settings' ((Get-ItlMantisEndpoint).uri -eq $stand.Url)

if ($stand.ContainsKey('Issue')) { $issue = [string]$stand.Issue }
else {
$created = Invoke-ItlMantisWrite -OperationId "itl-stand-$Run-issue" -Step ([ordered]@{ action = 'create_issue'; project_id = $MantisProject; fields = [ordered]@{
    summary = "[MCP TEST $(Get-Date -Format 'yyyy-MM-dd')] Проверка итогов задачи"; description = 'Проверочное обращение: ответы в комментариях, замена документов и «Решено». Работы по нему не нужны.'; category = @{ id = $Category } } })
if ($created.status -cne 'succeeded') { throw "The test issue was not created: $($created.status) $($created.error)" }
$issue = [string]$created.result['issue_id']
}
"issue: $issue"
$requests = @(foreach ($pair in @(@('one', "Добавьте отбор по складу`n`nи сортировку по дате"), @('two', 'Когда будет готово?'), @('three', 'Спасибо!'))) {
    $note = Invoke-ItlMantisWrite -OperationId "itl-stand-$Run-$($pair[0])" -Step ([ordered]@{ action = 'add_comment'; issue_id = [int]$issue; fields = [ordered]@{ text = $pair[1] } })
    if ($note.status -cne 'succeeded') { throw "The comment was not added: $($note.status) $($note.error)" }
    [int]$note.result['note_id']
})
$null = Invoke-TaskStep 'link' @{ TaskIssue = $issue }
$null = Invoke-TaskStep 'start'

function Write-Reply { param([object[]]$Replies = @(), [int[]]$NotRequests = @())
    $data = Read-ItlMantisIssue -Issue $issue
    $read = @{}; foreach ($subtask in @(Get-ItlMantisSubtasks -Data $data -Saved @{})) { $read[$subtask.id] = $subtask.hash }
    foreach ($reply in $Replies) { $reply['read'] = $read[[int]$reply.comment] }
    $path = Join-Path $project.tree 'build/ответы.json'
    Write-FixtureFile $project.tree 'build/ответы.json' (@{ replies = $Replies; notRequests = @($NotRequests | ForEach-Object { @{ comment = $_; read = $read[$_] } }) } | ConvertTo-Json -Depth 5)
    return (Invoke-TaskStep 'reply' @{ TaskFile = $path })
}
function Publish-Set { param([string]$Technical, [string]$User, [string]$What)
    Write-FixtureFile $project.tree 'build/пакет/implementation.md' $Technical
    $folder = Join-Path $project.tree 'build/пакет'
    [IO.File]::WriteAllBytes((Join-Path $folder 'user-guide.docx'), (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument) -Sections @([pscustomobject]@{ name = 'user-guide'; title = 'Описание'; baseline = @(); lines = @($User) })))
    $files = @{}; foreach ($name in 'implementation.md', 'user-guide.docx') { $files[$name] = @{ sha256 = (Get-FileHash -LiteralPath (Join-Path $folder $name) -Algorithm SHA256).Hash } }
    Write-FixtureFile $project.tree 'build/пакет/document-set.json' (@{ schemaVersion = 1; files = $files } | ConvertTo-Json -Depth 4)
    return (Invoke-TaskStep 'publish' @{ TaskFile = (Join-Path $folder 'document-set.json'); TaskText = $What })
}

$null = Write-Reply @(@{ comment = $requests[0]; status = 'В работе'; answer = 'Отбор готов, сортировка делается.' }, @{ comment = $requests[1]; status = 'Ждёт уточнения'; answer = 'К какой дате нужно?' }) @($requests[2])
$data = Read-ItlMantisIssue -Issue $issue -Files
$first = ($data.notes | Where-Object { $_.id -eq $requests[0] }).text
Confirm-Fact 'the mark stands above the unchanged text and nothing technical is added' ($first -cmatch "^\[highlight=lightblue\][\d.]+ $Employee`: в работе\. Отбор готов[^\n]*\[/highlight\]\nДобавьте отбор по складу\n\nи сортировку по дате(\n— $Employee)?$")
$asked = @($data.notes | Where-Object { @(ConvertFrom-ItlMantisQuestions $_.text | Where-Object { $_.replyTo -eq $requests[1] }).Count })
Confirm-Fact 'the question stands in one new comment, its own comment names the number' ($asked.Count -eq 1 -and ($data.notes | Where-Object { $_.id -eq $requests[1] }).text -clike "*Вопрос в ~$($asked[0].id)*Когда будет готово?*")
Confirm-Fact 'a comment without a request is untouched' (($data.notes | Where-Object { $_.id -eq $requests[2] }).text -clike 'Спасибо!*')

[void][IO.Directory]::CreateDirectory((Join-Path $project.records $issue))
$help = Join-Path (Join-Path $project.records $issue) 'Справка.docx'
[IO.File]::WriteAllBytes($help, (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument) -Sections @([pscustomobject]@{ name = 'Справочник.Товары'; title = 'Товары'; baseline = @('Список товаров.'); lines = @('Список товаров и услуг.') })))
Publish-Set 'Доработка один' 'Описание один' 'Добавлен отбор'
Publish-Set 'Доработка один. Доработка два' 'Описание один и два' 'Добавлена сортировка'
$data = Read-ItlMantisIssue -Issue $issue -Files
"files: $(@($data.files | ForEach-Object { "$($_.name) ($($_.id))" }) -join '; ')"
Confirm-Fact 'one file of every document, the replaced ones are removed' (@($data.files).Count -eq 3 -and @($data.files | Where-Object { $_.name -clike '*редакция 2*' }).Count -eq 2 -and @($data.files | Where-Object { $_.name -clike 'Результат - Справка*' }).Count -eq 1)
Confirm-Fact 'one comment about the set' (@($data.notes | Where-Object { Test-ItlMantisDocumentsNote -Text $_.text -Issue $issue }).Count -eq 1)

$refusal = Get-Refusal { Invoke-TaskStep 'resolve' }
Confirm-Fact 'open requests keep the issue open' ($refusal -clike "TASK_RESOLVE_NOT_READY:*~$($requests[0])*~$($requests[1])*" -and (Read-ItlMantisIssue -Issue $issue).status -lt 80)
$null = Write-Reply @(@{ comment = $requests[0]; status = 'Закрыто'; answer = 'Отбор и сортировка добавлены.' }, @{ comment = $requests[1]; status = 'Закрыто'; answer = 'Готово.' }) @($requests[2])
$data = Read-ItlMantisIssue -Issue $issue
$first = ($data.notes | Where-Object { $_.id -eq $requests[0] }).text
Confirm-Fact 'the second answer replaces the first one, the text stays' ($first -cnotlike '*в работе*' -and $first -clike '*: сделано. Отбор и сортировка добавлены.*Добавьте отбор по складу*и сортировку по дате*')
$null = Invoke-TaskStep 'resolve'
Confirm-Fact 'resolved' ((Read-ItlMantisIssue -Issue $issue).status -eq 80)
$null = Invoke-TaskStep 'reopen'
Confirm-Fact 'returned to work' ((Read-ItlMantisIssue -Issue $issue).status -lt 80)
$null = Invoke-TaskStep 'resolve'
Confirm-Fact 'resolved again and left so' ((Read-ItlMantisIssue -Issue $issue).status -eq 80)
"--- comments as they are in Mantis"
(Read-ItlMantisIssue -Issue $issue).notes | ForEach-Object { "~$($_.id)`n$($_.text)`n" }
