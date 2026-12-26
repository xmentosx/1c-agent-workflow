Describe 'Mantis issue of a finished task' {
    BeforeAll {
        $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $Helper = Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        . $Helper -ProjectRoot (Join-Path $TestDrive 'helper-root') -Action help *> $null
        . (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
        . Import-ItlProductProject
        foreach ($name in 'task-record', 'task-document', 'task-mantis') { . (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$name.ps1") }
        $MantisRules = '{ "mantis": { "mode": "required" }, "comments": { "mode": "off" }, "help": { "mode": "off" }, "delivery": { "mode": "off" } }'
        . (Join-Path $PSScriptRoot 'TaskCompletion.TestSupport.ps1')

        # The server behaviour that the helper relies on: versions, journal, rights.
        function New-FakeMantis {
            $script:Mantis = @{ version = 1; status = 50; resolution = 10; title = 'Заголовок'; next = 100; notes = [Collections.Generic.List[object]]::new(); files = [Collections.Generic.List[object]]::new()
                journal = @{}; uploads = @{}; sent = [Collections.Generic.List[string]]::new(); breakAt = ''; before = $null; deleteSupported = $true; deleteRight = $true; editRight = $true; resolveRight = $true; access = 'fresh' }
        }
        function Add-Note { param([string]$Text, [string]$Author = 'Анна Аналитик') $script:Mantis.next++; $script:Mantis.version++; $script:Mantis.notes.Add([pscustomobject]@{ id = $script:Mantis.next; text = $Text; author = $Author }); return $script:Mantis.next }
        function Add-PersonFile { param([string]$Name, [byte[]]$Bytes) $script:Mantis.next++; $script:Mantis.version++; $script:Mantis.files.Add([pscustomobject]@{ id = $script:Mantis.next; name = $Name; bytes = $Bytes; author = 'Анна Аналитик' }); return $script:Mantis.next }
        function Get-Note { param([int]$Id) return ($script:Mantis.notes | Where-Object { $_.id -eq $Id }) }
        function Invoke-FakeStep { param([Collections.IDictionary]$Step)
            $m = $script:Mantis
            if ($Step['action'] -cin @('update_comment', 'update_issue') -and $Step['expected_version'] -cne "v$($m.version)") { return @{ status = 'conflict'; error = 'Issue changed' } }
            switch ($Step['action']) {
                'add_comment' { return @{ status = 'succeeded'; result = @{ note_id = (Add-Note $Step['fields']['text'] 'Служебная') } } }
                'update_comment' {
                    $note = Get-Note $Step['note_id']
                    if (-not $m.editRight -and $note.author -cne 'Служебная') { return @{ status = 'failed'; error = 'Service account project level 25 does not satisfy update_bugnote_threshold=70' } }
                    $note.text = $Step['fields']['text']; $m.version++
                    return @{ status = 'succeeded'; result = @{ note_id = $note.id } }
                }
                'upload_file' { $id = Add-PersonFile $Step['file']['name'] ([Convert]::FromBase64String($Step['file']['content'])); ($m.files | Where-Object { $_.id -eq $id }).author = 'Служебная'; $m.uploads[$id] = $true; return @{ status = 'succeeded'; result = @{ file_id = $id } } }
                'delete_file' {
                    if (-not $m.deleteRight) { return @{ status = 'failed'; error = 'Service account project level 25 does not satisfy delete_attachments_threshold=70' } }
                    foreach ($id in $Step['file_id'], $Step['replacement_file_id']) { if (-not $m.uploads[[int]$id]) { return @{ status = 'failed'; error = "File $id was not uploaded through this server; only its author may remove it" } } }
                    [void]$m.files.RemoveAll([Predicate[object]] { param($file) $file.id -eq [int]$Step['file_id'] }); $m.version++
                    return @{ status = 'succeeded'; result = @{ file_id = $Step['file_id'] } }
                }
                'update_issue' {
                    if (-not $m.resolveRight) { return @{ status = 'failed'; error = 'Requested status transition is not confirmed by project workflow' } }
                    $m.status = $Step['fields']['status']['id']; $m.resolution = $Step['fields']['resolution']['id']; $m.version++
                    return @{ status = 'succeeded'; result = @{ issue_id = 63075 } }
                }
            }
        }
        function Invoke-FakeMantis { param([string]$Name, [Collections.IDictionary]$Arguments)
            $m = $script:Mantis
            switch ($Name) {
                'write_operation' { return [ordered]@{ expected_version = "v$($m.version)" } }
                'mantis_metadata' { return [ordered]@{ config = [ordered]@{ bug_resolved_status_threshold = '80' } } }
                'get_attachment' { $file = $m.files | Where-Object { $_.id -eq $Arguments['file_id'] }; return [ordered]@{ ok = $true; attachment = [ordered]@{ id = $file.id; content_base64 = [Convert]::ToBase64String($file.bytes); sha256 = (Get-ItlTaskHash $file.bytes) } } }
                'read_ticket' {
                    if ($m.before) { $change = $m.before; $m.before = $null; & $change }
                    return [ordered]@{ ok = $true; access_check = $m.access; ticket = [ordered]@{
                        summary = $m.title; project = @{ id = 7 }; status = @{ id = $m.status }; status_name = "статус $($m.status)"; description = @{ raw_text = "Первоначальная`r`nпостановка" }
                        notes = @($m.notes | ForEach-Object { [ordered]@{ id = $_.id; reporter = @{ name = 'login'; real_name = $_.author }; created_at = '2026-12-25T10:00:00+03:00'; raw_text = $_.text.Replace("`n", "`r`n") } })
                        attachments = @(if ($Arguments['include_attachments']) { $m.files | ForEach-Object { [ordered]@{ id = $_.id; filename = $_.name; note_id = 0; sha256 = (Get-ItlTaskHash $_.bytes); reporter = @{ name = 'login'; real_name = $_.author } } } }) } }
                }
                'execute_write' {
                    $id = $Arguments['operation_id']; $id | Should -Match '^[A-Za-z0-9_-]{8,100}$'
                    $Arguments['actor'] | Should -BeExactly 'Иванова Анна'
                    $step = $Arguments['steps'][0]
                    if ($step['action'] -ceq 'delete_file' -and -not $m.deleteSupported) { throw 'TASK_MANTIS_REFUSED: execute_write. Unsupported write action; call mantis_metadata' }
                    if (-not $m.journal.ContainsKey($id) -or $m.journal[$id].status -ceq 'failed') {
                        if ($m.breakAt -ceq "before $($step['action'])") { $m.breakAt = ''; throw 'TASK_MANTIS_UNAVAILABLE: connection lost' }
                        $m.sent.Add($step['action'])
                        $m.journal[$id] = Invoke-FakeStep $step
                    }
                    if ($m.breakAt -ceq "after $($step['action'])") { $m.breakAt = ''; throw 'TASK_MANTIS_UNAVAILABLE: connection lost' }
                    return [ordered]@{ status = $m.journal[$id].status; steps = @($m.journal[$id]) }
                }
            }
        }
        function Write-Answers { param([object]$Project, [object[]]$Replies = @(), [object[]]$NotRequests = @())
            $path = Join-Path $Project.tree 'build/ответы.json'; [void][IO.Directory]::CreateDirectory((Split-Path $path))
            [IO.File]::WriteAllText($path, (@{ replies = $Replies; notRequests = $NotRequests } | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false)); return $path }
        function Get-Read { param([int]$Id) return (Get-ItlTaskHash (Get-Note $Id).text 12) }
        function Write-Package { param([object]$Project, [string]$Technical, [string]$User)
            $folder = Join-Path $Project.tree 'build/agent-artifacts/пакет документов'; [void][IO.Directory]::CreateDirectory($folder)
            [IO.File]::WriteAllText((Join-Path $folder 'implementation.md'), $Technical)
            [IO.File]::WriteAllBytes((Join-Path $folder 'user-guide.docx'), (New-WordBytes $User))
            $files = @{}; foreach ($name in 'implementation.md', 'user-guide.docx') { $files[$name] = @{ sha256 = (Get-FileHash -LiteralPath (Join-Path $folder $name) -Algorithm SHA256).Hash } }
            $path = Join-Path $folder 'document-set.json'; [IO.File]::WriteAllText($path, (@{ schemaVersion = 1; files = $files } | ConvertTo-Json -Depth 4)); return $path }
        function New-WordBytes { param([string]$Text) return , (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument) -Sections @([pscustomobject]@{ name = 'Справочник.Товары'; title = 'Товары'; baseline = @(); lines = @($Text) })) }
        function Publish-Package { param([string]$File, [string]$Text = 'Описана доработка') return (Invoke-TaskStep 'publish' @{ TaskFile = $File; TaskText = $Text }) }
        function Get-FileNames { return @($script:Mantis.files | ForEach-Object { $_.name } | Sort-Object) }
        function Get-SetNote { return @($script:Mantis.notes | Where-Object { $_.text -clike '*: документы по обращению *' }) }
    }
    BeforeEach {
        New-FakeMantis
        $Project = New-TaskProject
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '63075'; TaskTitle = 'Заголовок' }
        $null = Invoke-TaskStep 'start'
        Mock Invoke-ItlMantisTool { Invoke-FakeMantis -Name $Name -Arguments $Arguments }
    }

    It 'shows the request and the comments apart and answers inside the comment without changing its text' {
        $request = Add-Note "Добавьте отбор`n`nи сортировку"
        $talk = Add-Note 'Спасибо!'
        $report = Invoke-TaskStep 'comments'
        $report | Should -Match 'Постановка: Первоначальная постановка'
        $report | Should -Match "~$request, Анна Аналитик, 2026-12-25 \(read=$(Get-Read $request)\): не разобран"
        Get-TaskItem 'mantis.replies' | Should -BeExactly 'pending|'
        $file = Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = "Отбор добавлен.`r`nСортировка тоже." }) @(@{ comment = $talk; read = (Get-Read $talk) })
        $null = Invoke-TaskStep 'reply' @{ TaskFile = $file }
        $today = (Get-Date).ToString('dd.MM.yy')
        (Get-Note $request).text | Should -BeExactly "[highlight=yellow]$today Иванова Анна: сделано. Отбор добавлен.`nСортировка тоже.[/highlight]`nДобавьте отбор`n`nи сортировку"
        (Get-Note $talk).text | Should -BeExactly 'Спасибо!'
        Get-TaskItem 'mantis.replies' | Should -BeExactly 'done|поручений закрыто: 1, без поручения: 1'
        # Repeating the same file writes nothing.
        $sent = $script:Mantis.sent.Count
        $null = Invoke-TaskStep 'reply' @{ TaskFile = $file }
        $script:Mantis.sent.Count | Should -Be $sent
    }

    It 'does not write over a comment changed after reading and keeps the new text' {
        $request = Add-Note 'Добавьте отбор'
        $file = Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово' })
        (Get-Note $request).text = 'Добавьте отбор и печать'; $script:Mantis.version++
        Invoke-TaskStep 'reply' @{ TaskFile = $file } | Should -Match "~${request}: комментарий изменился после чтения"
        (Get-Note $request).text | Should -BeExactly 'Добавьте отбор и печать'
        # Another change of the issue between reading and writing only repeats the reading.
        $file = Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Ждёт уточнения'; answer = 'Какая печать?' })
        $script:Mantis.before = { $script:Mantis.version++ }
        Invoke-TaskStep 'reply' @{ TaskFile = $file } | Should -Not -Match 'Не записано'
        (Get-Note $request).text | Should -BeLike '*нужно уточнение. Вопрос в ~*Добавьте отбор и печать'
    }

    It 'reopens a comment that <Case>' -TestCases @(
        @{ Case = 'got a line above the answer'; Change = { param($text) "[highlight=orange]27.12.26 Анна: не решено, нужен итог[/highlight]`n$text" }; Kept = '*не решено, нужен итог*сделано. Готово[[]/highlight]*Добавьте отбор' }
        @{ Case = 'got a line below'; Change = { param($text) "$text`nЕщё добавьте итог" }; Kept = '*Добавьте отбор*Ещё добавьте итог' }
        @{ Case = 'was edited inside'; Change = { param($text) $text.Replace('Добавьте отбор', 'Добавьте отбор и итог') }; Kept = '*Добавьте отбор и итог' }
    ) {
        $request = Add-Note 'Добавьте отбор'
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово' })) }
        $note = Get-Note $request; $note.text = & $Change $note.text; $script:Mantis.version++
        # The change stays open until it is answered, however often the issue is read.
        foreach ($again in 1..2) { Invoke-TaskStep 'comments' | Should -Match 'дополнен после ответа' }
        Get-TaskItem 'mantis.replies' | Should -BeExactly 'pending|'
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово и итог' })) }
        (Get-Note $request).text | Should -BeLike "[[]highlight=yellow]*Иванова Анна: сделано. Готово и итог[[]/highlight]`n$Kept"
        Get-TaskItem 'mantis.replies' | Should -Match '^done\|'
    }

    It 'replaces its own mark and reads the marks of people: <Mark>' -TestCases @(
        @{ Mark = '[highlight=green]30.11.26 Бутакова: решено[/highlight]'; State = 'Принято' }
        @{ Mark = '[highlight=yellow]Волкова: исправлено[/highlight]'; State = 'Закрыто' }
        @{ Mark = '[highlight=orange]Бутакова: не решено, ошибка осталась[/highlight]'; State = 'не разобран' }
        @{ Mark = '[highlight=green]Бутакова: решено, но нужна печать[/highlight]'; State = 'не разобран' }
    ) {
        $request = Add-Note 'Добавьте отбор'
        foreach ($status in 'В работе', 'Закрыто') { $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = $status; answer = 'Отбор' })) } }
        (Get-Note $request).text | Should -Not -Match 'в работе'
        $other = Add-Note "$Mark`n1. Ошибка при нажатии"
        (Get-Note $request).text = "$Mark`n$((Get-Note $request).text)"; $script:Mantis.version++
        $report = Invoke-TaskStep 'comments'
        foreach ($id in $request, $other) { $report | Should -Match "~$id, [^:]*: $State" }
        $report | Should -Not -Match 'highlight'
    }

    It 'answers next to a comment it may not edit and later updates that answer' {
        $script:Mantis.editRight = $false
        $request = Add-Note 'Добавьте отбор'
        foreach ($pair in @(@('В работе', ''), @('Закрыто', 'Готово'))) { $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = $pair[0]; answer = $pair[1] })) } }
        (Get-Note $request).text | Should -BeExactly 'Добавьте отбор'
        $script:Mantis.notes.Count | Should -Be 2
        $script:Mantis.notes[1].text | Should -BeLike "*: сделано. Ответ на ~$request. Готово[[]/highlight]"
        Get-TaskItem 'mantis.replies' | Should -Match '^done\|поручений закрыто: 1'
        # A question needs no second comment either: it already is one.
        $other = Add-Note 'Добавьте печать'
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $other; read = (Get-Read $other); status = 'Ждёт уточнения'; answer = 'Какую?' })) }
        $script:Mantis.notes.Count | Should -Be 4
        Invoke-TaskStep 'comments' | Should -Match "~$other, [^:]*: Ждёт уточнения"
    }

    It 'asks in one new comment and only marks the comment it asks about' {
        $first = Add-Note 'Добавьте отбор'
        $second = Add-Note 'Добавьте печать'
        $file = Write-Answers $Project @(@{ comment = $first; read = (Get-Read $first); status = 'Ждёт уточнения'; answer = 'По какому складу?' }, @{ comment = $second; read = (Get-Read $second); status = 'Закрыто'; answer = 'Готово' })
        $script:Mantis.breakAt = 'after add_comment'
        { Invoke-TaskStep 'reply' @{ TaskFile = $file } } | Should -Throw 'TASK_MANTIS_UNAVAILABLE:*'
        foreach ($again in 1..2) { $null = Invoke-TaskStep 'reply' @{ TaskFile = $file } }
        $script:Mantis.notes.Count | Should -Be 3
        $question = $script:Mantis.notes[2]
        $question.text | Should -BeExactly "[highlight=pink]Иванова Анна: нужен ответ[/highlight]`n~$first, нужно уточнение: По какому складу?"
        (Get-Note $first).text | Should -BeLike "*нужно уточнение. Вопрос в ~$($question.id)[[]/highlight]`nДобавьте отбор"
        # The question is not a request itself until a person writes into it.
        Invoke-TaskStep 'comments' | Should -Not -Match "- ~$($question.id)"
        $question.text += "`nПо основному"; $script:Mantis.version++
        foreach ($again in 1..2) { Invoke-TaskStep 'comments' | Should -Match "- ~$($question.id)" }
        # Another question to the same comment is sent again.
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $first; read = (Get-Read $first); status = 'Ждёт согласования'; answer = 'Согласны?' })) }
        $script:Mantis.notes.Count | Should -Be 4
    }

    It 'refuses answers without a status, a text or a reading before writing any of them: <Case>' -TestCases @(
        @{ Case = 'status'; Reply = @{ read = 'x'; status = 'Готово'; answer = 'а' }; Expected = 'TASK_FILE_INVALID:*Ждёт уточнения*' }
        @{ Case = 'text'; Reply = @{ read = 'x'; status = 'Закрыто'; answer = '' }; Expected = 'TASK_FILE_INVALID:*needs an answer*' }
        @{ Case = 'reading'; Reply = @{ status = 'Закрыто'; answer = 'а' }; Expected = 'TASK_FILE_INVALID:*read value*' }
    ) {
        $request = Add-Note 'Добавьте отбор'
        $good = @{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово' }
        { Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @($good, ($Reply + @{ comment = $request }))) } } | Should -Throw $Expected
        $script:Mantis.sent.Count | Should -Be 0
    }

    It 'keeps one file of every document and one comment through several rounds' {
        [IO.Directory]::CreateDirectory((Join-Path $Project.records '63075')) | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $Project.records '63075/Справка.docx'), (New-WordBytes 'Справка'))
        $package = Write-Package $Project 'Доработка один' 'Описание один'
        Publish-Package $package | Should -Match 'редакция 1'
        Get-FileNames | Should -Be @('Результат - Описание для пользователя 63075, редакция 1.docx', 'Результат - Справка 63075, редакция 1.docx', 'Результат - Техническое описание 63075, редакция 1.md')
        Get-TaskItem 'mantis.documents' | Should -Match '^done\|редакция 1, комментарий ~\d+$'
        $sent = $script:Mantis.sent.Count
        $null = Publish-Package $package
        $script:Mantis.sent.Count | Should -Be $sent -Because 'nothing changed'
        # The branch was reset: only the technical description changes in the second round.
        $null = Invoke-TaskStep 'documents'
        [IO.File]::ReadAllText((Join-Path $Project.records '63075/implementation.md')) | Should -BeExactly 'Доработка один'
        $folder = Split-Path -Parent $package
        [IO.File]::WriteAllText((Join-Path $folder 'implementation.md'), 'Доработка один. Доработка два')
        $manifest = [IO.File]::ReadAllText($package) | ConvertFrom-Json
        $manifest.files.'implementation.md'.sha256 = (Get-FileHash -LiteralPath (Join-Path $folder 'implementation.md') -Algorithm SHA256).Hash
        [IO.File]::WriteAllText($package, ($manifest | ConvertTo-Json -Depth 4))
        $null = Publish-Package $package 'Добавлена вторая доработка'
        Get-FileNames | Should -Be @('Результат - Описание для пользователя 63075, редакция 1.docx', 'Результат - Справка 63075, редакция 1.docx', 'Результат - Техническое описание 63075, редакция 2.md')
        @(Get-SetNote).Count | Should -Be 1
        (Get-SetNote)[0].text | Should -BeLike '[[]highlight=yellow]* Иванова Анна: документы по обращению 63075, редакция 2[[]/highlight]*Что изменилось: Добавлена вторая доработка*редакция 2.md (файл *'
        (Get-SetNote)[0].text | Should -Not -Match 'Устаревшие'
        # What people write around the list stays and is reported once more after the next revision.
        $null = Invoke-TaskStep 'comments'
        (Get-SetNote)[0].text = "Анна: посмотрела`n$((Get-SetNote)[0].text)`n`nНет раздела о печати"; $script:Mantis.version++
        [IO.File]::WriteAllText((Join-Path $folder 'implementation.md'), 'Доработки один, два и печать')
        $manifest.files.'implementation.md'.sha256 = (Get-FileHash -LiteralPath (Join-Path $folder 'implementation.md') -Algorithm SHA256).Hash
        [IO.File]::WriteAllText($package, ($manifest | ConvertTo-Json -Depth 4))
        $null = Publish-Package $package 'Добавлена печать'
        (Get-SetNote)[0].text | Should -BeLike 'Анна: посмотрела*редакция 3[[]/highlight]*редакция 3.md (файл *Нет раздела о печати'
        Invoke-TaskStep 'comments' | Should -Match "- ~$((Get-SetNote)[0].id), .*дополнен после ответа"
        $set = (Get-SetNote)[0].id
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @() @(@{ comment = $set; read = (Get-Read $set) })) }
        # The set of documents and the answered comments belong to the issue, not to one round.
        $null = Invoke-TaskStep 'record' @{ TaskItem = 'mantis.replies'; TaskResult = 'done'; TaskText = 'нет' }
        $null = Invoke-TaskStep 'resolve'
        $null = Invoke-TaskStep 'link' @{ TaskIssue = '63075' }
        $null = Invoke-TaskStep 'start'
        (Read-ItlTaskRecord -Key '63075')['documents']['revision'] | Should -Be 3
        Get-TaskItem 'mantis.documents' | Should -BeExactly 'pending|'
    }

    It 'finishes a replacement interrupted <Point> without a loss or a duplicate' -TestCases @(
        @{ Point = 'before upload_file' }, @{ Point = 'after upload_file' }, @{ Point = 'before delete_file' }, @{ Point = 'after delete_file' }, @{ Point = 'before update_comment' }, @{ Point = 'after update_comment' }
    ) {
        $null = Publish-Package (Write-Package $Project 'один' 'Один')
        $package = Write-Package $Project 'два' 'Два'
        $script:Mantis.breakAt = $Point
        { Publish-Package $package } | Should -Throw 'TASK_MANTIS_UNAVAILABLE:*'
        foreach ($label in 'Техническое описание', 'Описание для пользователя') { @(Get-FileNames | Where-Object { $_ -clike "*- $label*" }).Count | Should -BeGreaterThan 0 }
        $null = Publish-Package $package
        Get-FileNames | Should -Be @('Результат - Описание для пользователя 63075, редакция 2.docx', 'Результат - Техническое описание 63075, редакция 2.md')
        @(Get-SetNote).Count | Should -Be 1
        (Get-SetNote)[0].text | Should -BeLike '*редакция 2*'
        [Text.Encoding]::UTF8.GetString(($script:Mantis.files | Where-Object { $_.name -clike '*.md' }).bytes) | Should -BeExactly 'два'
    }

    It 'continues the revision a person attached and never deletes it' {
        $null = Publish-Package (Write-Package $Project 'один' 'Один')
        $edited = Add-PersonFile 'Техническое описание 63075, редакция 1 (правка).md' ([Text.Encoding]::UTF8.GetBytes('один и правка'))
        $package = Write-Package $Project 'два' 'Один'
        { Publish-Package $package } | Should -Throw 'TASK_DOCUMENTS_CHANGED:*(правка)*Анна Аналитик*'
        $script:RunRequiredAction | Should -Match 'documents'
        Invoke-TaskStep 'documents' | Should -Match 'Анна Аналитик'
        [IO.File]::ReadAllText((Join-Path $Project.records '63075/implementation.md')) | Should -BeExactly 'один и правка'
        $report = Publish-Package (Write-Package $Project 'один, правка и два' 'Два')
        $report | Should -Match "Устаревший файл остался: .*\(файл $edited\)\. Причина: приложил Анна Аналитик"
        @($script:Mantis.files | Where-Object { $_.id -eq $edited }).Count | Should -Be 1
        @(Get-FileNames | Where-Object { $_ -clike '*Техническое*' }).Count | Should -Be 2
        (Get-SetNote)[0].text | Should -Match "(?s)Устаревшие файлы.*\(файл $edited\), приложил Анна Аналитик"
    }

    It 'publishes and explains when the old file cannot be removed: <Case>, then removes it' -TestCases @(
        @{ Case = 'no right'; Setting = 'deleteRight'; Expected = 'delete_attachments_threshold' }
        @{ Case = 'old server'; Setting = 'deleteSupported'; Expected = 'нужно обновить' }
    ) {
        $null = Publish-Package (Write-Package $Project 'один' 'Один')
        $script:Mantis[$Setting] = $false
        $package = Write-Package $Project 'два' 'Два'
        Publish-Package $package | Should -Match $Expected
        $script:Mantis.files.Count | Should -Be 4
        # The comment lists the files in force before the ones that stayed.
        $listed = @([regex]::Matches((Get-SetNote)[0].text, '\(файл (\d+)\)') | ForEach-Object { [int]$_.Groups[1].Value })
        $listed.Count | Should -Be 4
        foreach ($place in 0..3) { ($script:Mantis.files | Where-Object { $_.id -eq $listed[$place] }).name | Should -BeLike "*редакция $(if ($place -lt 2) { 2 } else { 1 }).*" }
        Get-TaskItem 'mantis.documents' | Should -Match 'остались устаревшие файлы'
        $script:Mantis[$Setting] = $true
        $null = Publish-Package $package
        Get-FileNames | Should -Be @('Результат - Описание для пользователя 63075, редакция 2.docx', 'Результат - Техническое описание 63075, редакция 2.md')
        (Get-SetNote)[0].text | Should -Not -Match 'Устаревшие'
    }

    It 'keeps an unpublished local revision when Mantis has another one' {
        $null = Publish-Package (Write-Package $Project 'один' 'Один')
        $local = Join-Path $Project.records '63075/implementation.md'
        [IO.File]::WriteAllText($local, 'локальная правка')
        Invoke-TaskStep 'documents' | Should -Match 'неопубликованная правка'
        $null = Add-PersonFile 'Результат - Техническое описание 63075, редакция 1 (правка).md' ([Text.Encoding]::UTF8.GetBytes('правка человека'))
        Invoke-TaskStep 'documents' | Should -Match 'Расхождение'
        [IO.File]::ReadAllText($local) | Should -BeExactly 'локальная правка'
        $null = Invoke-TaskStep 'documents' @{ Force = $true }
        [IO.File]::ReadAllText($local) | Should -BeExactly 'правка человека'
        [IO.File]::ReadAllText((Join-Path $Project.records '63075/implementation (локальная правка).md')) | Should -BeExactly 'локальная правка'
    }

    It 'publishes nothing from a damaged package or without the required documents' {
        $package = Write-Package $Project 'один' 'Один'
        [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $package) 'implementation.md'), 'подмена')
        { Publish-Package $package } | Should -Throw 'TASK_DOCUMENTS_INVALID:*implementation.md*'
        { Publish-Package '' } | Should -Throw 'TASK_FILE_REQUIRED:*'
        $script:Mantis.sent.Count | Should -Be 0
    }

    It 'resolves the issue only when every comment and item is closed at that moment' {
        $request = Add-Note 'Добавьте отбор'
        $null = Publish-Package (Write-Package $Project 'один' 'Один')
        { Invoke-TaskStep 'resolve' } | Should -Throw "TASK_RESOLVE_NOT_READY:*~$request (не разобран)*"
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Ждёт уточнения'; answer = 'Какой?' })) }
        { Invoke-TaskStep 'resolve' } | Should -Throw "TASK_RESOLVE_NOT_READY:*~$request (Ждёт уточнения)*"
        $script:Mantis.status | Should -Be 50
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово' })) }
        # A request that appears between the check and the write keeps the issue open.
        $script:Mantis.before = { $null = Add-Note 'И ещё печать' }
        { Invoke-TaskStep 'resolve' } | Should -Throw 'TASK_RESOLVE_NOT_READY:*не разобран*'
        $last = $script:Mantis.notes[$script:Mantis.notes.Count - 1].id
        $null = Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @() @(@{ comment = $last; read = (Get-Read $last) })) }
        $script:Mantis.resolveRight = $false
        { Invoke-TaskStep 'resolve' } | Should -Throw 'TASK_MANTIS_REFUSED:*workflow*'
        Get-TaskItem 'mantis.resolve' | Should -BeExactly 'pending|'
        $script:Mantis.resolveRight = $true
        Invoke-TaskStep 'resolve' | Should -Match 'Задача завершена'
        "$($script:Mantis.status)/$($script:Mantis.resolution)" | Should -BeExactly '80/20'
        $null = Invoke-TaskStep 'reopen'
        $script:Mantis.status | Should -Be 50
        Get-TaskItem 'mantis.resolve' | Should -BeExactly 'pending|'
    }

    It 'writes nothing from a saved copy of the issue' {
        $request = Add-Note 'Добавьте отбор'
        $script:Mantis.access = 'cached'
        { Invoke-TaskStep 'reply' @{ TaskFile = (Write-Answers $Project @(@{ comment = $request; read = (Get-Read $request); status = 'Закрыто'; answer = 'Готово' })) } } | Should -Throw 'TASK_MANTIS_UNAVAILABLE:*'
        $script:Mantis.sent.Count | Should -Be 0
    }
}

Describe 'Connection to the Mantis MCP server' {
    BeforeAll {
        $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        foreach ($name in 'core', 'task-record', 'task-mantis') { . (Join-Path $RepoRoot ".agents/skills/1c-workflow/scripts/lib/agent-1c.$name.ps1") }
        # A minimal HTTP server: answers the handshake and echoes the arguments of a tool.
        $server = [powershell]::Create()
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $listener.Start()
        $log = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
        [void]$server.AddScript({ param($listener, $log)
            while ($true) {
                try { $client = $listener.AcceptTcpClient() } catch { return }
                $stream = $client.GetStream()
                while ($true) {
                    $head = [Text.StringBuilder]::new()
                    while (-not $head.ToString().EndsWith("`r`n`r`n")) { $byte = $stream.ReadByte(); if ($byte -lt 0) { break }; [void]$head.Append([char]$byte) }
                    if (-not $head.Length) { break }
                    if ($head.ToString() -match 'Expect: 100-continue') { $ok = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n"); $stream.Write($ok, 0, $ok.Length) }
                    $length = [int]([regex]::Match($head.ToString(), 'Content-Length: (\d+)').Groups[1].Value)
                    $body = [byte[]]::new($length); $read = 0
                    while ($read -lt $length) { $read += $stream.Read($body, $read, $length - $read) }
                    $message = [Text.Encoding]::UTF8.GetString($body) | ConvertFrom-Json
                    [void]$log.Add("$($message.method)|$([regex]::Match($head.ToString(), 'Mcp-Session-Id: (\S+)').Groups[1].Value)")
                    $status = '200 OK'; $type = 'application/json'; $text = ''
                    if ($message.method -eq 'initialize') { $text = '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-03-26"}}' }
                    elseif ($message.method -eq 'tools/call') {
                        $type = 'text/event-stream'
                        $answer = switch ($message.params.name) {
                            'echo' { @{ structuredContent = @{ ok = $true; text = $message.params.arguments.text } } }
                            'refuse' { @{ isError = $true; content = @(@{ type = 'text'; text = 'Unsupported write action; call mantis_metadata' }) } }
                            'failed' { @{ structuredContent = @{ ok = $false; error = 'нет доступа' } } }
                            default { $status = '503 Busy'; @{} }
                        }
                        $text = "event: message`r`ndata: $(@{ jsonrpc = '2.0'; id = $message.id; result = $answer } | ConvertTo-Json -Depth 6 -Compress)`r`n`r`n"
                    } else { $status = '202 Accepted' }
                    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
                    $header = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nMcp-Session-Id: s1`r`nContent-Length: $($bytes.Length)`r`n`r`n")
                    $stream.Write($header, 0, $header.Length); $stream.Write($bytes, 0, $bytes.Length)
                }
                $client.Dispose()
            }
        }).AddArgument($listener).AddArgument($log)
        $running = $server.BeginInvoke()
    }
    AfterAll {
        if ($script:ItlMantisSession) { $script:ItlMantisSession.http.Dispose(); $script:ItlMantisSession = $null }
        $listener.Stop(); $server.Stop(); $server.Dispose()
    }

    It 'keeps the session, large Russian content and the reason of a refusal' {
        $port = $listener.LocalEndpoint.Port
        Mock Get-ItlMantisEndpoint { [pscustomobject]@{ uri = [uri]"http://127.0.0.1:$port/mcp" } }
        $text = 'Справка «Товары» ' * 200000
        (Invoke-ItlMantisTool -Name 'echo' -Arguments @{ text = $text })['text'] | Should -BeExactly $text
        { Invoke-ItlMantisTool -Name 'refuse' } | Should -Throw 'TASK_MANTIS_REFUSED:*Unsupported write action*'
        { Invoke-ItlMantisTool -Name 'failed' } | Should -Throw 'TASK_MANTIS_REFUSED:*нет доступа*'
        { Invoke-ItlMantisTool -Name 'down' } | Should -Throw 'TASK_MANTIS_UNAVAILABLE:*503*'
        @($log)[0..2] | Should -Be @('initialize|', 'notifications/initialized|s1', 'tools/call|s1')
    }
}
