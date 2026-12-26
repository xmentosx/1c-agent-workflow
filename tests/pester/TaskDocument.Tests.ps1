Describe 'Help document of a task in Word' {
    BeforeAll {
        $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
        $Helper = Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        . $Helper -ProjectRoot (Join-Path $TestDrive 'helper-root') -Action help *> $null
        . (Join-Path $RepoRoot 'scripts/git-path-list.ps1')
        . Import-ItlProductProject
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-record.ps1')
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-document.ps1')
        $MantisRules = '{ "mantis": { "mode": "off" }, "comments": { "mode": "off" } }'
        . (Join-Path $PSScriptRoot 'TaskCompletion.TestSupport.ps1')

        function New-HelpBytes { param([object[]]$Sections) return , (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument -Heading 'Справка по обращению 63075: «Товары» & <склад>') -Sections $Sections) }
        function New-Section { param([string]$Name, [string[]]$Baseline = @(), [string[]]$Lines = @(), [string]$Title = 'Заголовок') return [pscustomobject]@{ name = $Name; title = $Title; baseline = $Baseline; lines = $Lines } }
        # Rebuilds the document text as a person sees it: +added+, -removed-.
        function Get-MarkedText { param([byte[]]$Bytes, [string]$Name)
            $document = Read-ItlHelpDocument -Bytes $Bytes
            $row = $document.rows | Where-Object { $_.name -ceq $Name }
            foreach ($paragraph in $row.element.SelectNodes('w:tc[3]/w:p', $document.names)) {
                -join @(foreach ($run in $paragraph.SelectNodes('w:r', $document.names)) {
                    $mark = if ($run.SelectSingleNode('w:rPr/w:highlight', $document.names)) { '+' } elseif ($run.SelectSingleNode('w:rPr/w:strike', $document.names)) { '-' } else { '' }
                    "$mark$($run.InnerText)$mark"
                })
            }
        }
        # Edits word/document.xml the way another editor would.
        function Edit-DocumentXml { param([byte[]]$Bytes, [scriptblock]$Change, [switch]$DropBaseline)
            $stream = [IO.MemoryStream]::new(); $stream.Write($Bytes, 0, $Bytes.Length)
            $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Update, $true)
            try {
                $entry = $zip.GetEntry('word/document.xml')
                $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::UTF8); $text = $reader.ReadToEnd(); $reader.Dispose(); $entry.Delete()
                $writer = [IO.StreamWriter]::new($zip.CreateEntry('word/document.xml').Open(), [Text.UTF8Encoding]::new($false)); $writer.Write([string](& $Change $text)); $writer.Dispose()
                if ($DropBaseline) { $zip.GetEntry('customXml/item1.xml').Delete() }
            } finally { $zip.Dispose() }
            return , $stream.ToArray()
        }
        function Set-Help { param([object]$Project, [string]$Object, [string]$Html) Write-FixtureFile $Project.tree "src/cf/$Object/Ext/Help/ru.html" $Html; Write-FixtureFile $Project.tree "src/cf/$Object/Ext/Help.xml" }
        function Get-DraftPath { param([object]$Project) return (Get-ChildItem -LiteralPath (Join-Path $Project.tree 'build/agent-artifacts') -Recurse -Filter 'help.md').FullName }
        function Get-DocumentPath { param([object]$Project) return (Get-ChildItem -LiteralPath $Project.records -Recurse -Filter 'Справка.docx').FullName }
        function Edit-Draft { param([object]$Project, [string]$Old, [string]$New)
            $path = Get-DraftPath $Project; $text = [IO.File]::ReadAllText($path)
            $text.Contains($Old) | Should -BeTrue -Because $text
            [IO.File]::WriteAllText($path, $text.Replace($Old, $New), [Text.UTF8Encoding]::new($false)) }
    }

    It 'reads configuration help as paragraphs' {
        $html = "<html><head><title>Не текст</title><style>p{}</style></head><body><h1>Товары</h1>`r`n<p>Первая`r`n строка&nbsp;&laquo;А&raquo; <b>важно</b>.<br/>Вторая</p><!-- нет --><ul><li><p>пункт</p></li><li>второй</li></ul><table><tr><td>Поле</td><td></td></tr></table></body></html>"
        ConvertFrom-ItlHelpHtml $html | Should -Be @('## Товары', 'Первая строка «А» важно.', 'Вторая', '- пункт', '- второй', 'Поле')
        @(ConvertFrom-ItlHelpHtml '').Count | Should -Be 0
    }

    It 'marks additions and removals and restores both texts from the file' {
        $old = @('## Товары', 'Список товаров организации.', '- вид товара', 'Старый абзац.')
        $new = @('## Товары', 'Список товаров и услуг организации.', '- вид товара', '- артикул & код <2>', 'Совсем другой текст.')
        $bytes = New-HelpBytes @(New-Section 'Справочник.Товары' $old $new)
        Get-MarkedText $bytes 'Справочник.Товары' | Should -Be @('Товары', 'Список товаров +и услуг +организации.', "$([char]0x2022) вид товара", '-Старый абзац.-', "+$([char]0x2022) ++артикул & код <2>+", '+Совсем другой текст.+')
        $row = (Read-ItlHelpDocument -Bytes $bytes).rows
        $row.current | Should -Be $new
        $row.baseline | Should -Be $old
        # The earlier text survives an editor that drops the hidden part.
        (Read-ItlHelpDocument -Bytes (Edit-DocumentXml $bytes { param($text) $text } -DropBaseline)).rows.baseline | Should -Be $old
    }

    It 'keeps the bytes of an unchanged document and the other rows, pictures and formatting of a changed one' {
        $bytes = New-HelpBytes @((New-Section 'Справочник.Товары' @('Один', 'Два') @('Один', 'Два', 'Три')), (New-Section 'Документ.Заказ' @() @('Новая справка')))
        $picture = '<w:p><w:r><w:drawing><w:docPr w:id="7"/></w:drawing></w:r></w:p>'
        $bytes = Edit-DocumentXml $bytes { param($text) $text.Replace('<w:p><w:r><w:t xml:space="preserve">Два</w:t></w:r></w:p>', '<w:p><w:r><w:rPr><w:i/></w:rPr><w:t>Два</w:t></w:r></w:p>' + $picture) }
        $same = Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @() @('Один', 'Два', 'Три'))
        [Convert]::ToBase64String($same) | Should -BeExactly ([Convert]::ToBase64String($bytes))
        $next = Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @('подмена основы') @('Один новый', 'Два', 'Три'))
        Get-MarkedText $next 'Справочник.Товары' | Should -Be @('Один+ новый+', 'Два', '', '+Три+')
        Get-MarkedText $next 'Документ.Заказ' | Should -Be @('+Новая справка+')
        $xml = (Read-ItlHelpDocument -Bytes $next).xml.OuterXml
        $xml | Should -Match '<w:i ?/></w:rPr><w:t>Два'
        $xml | Should -Match 'Два</w:t></w:r></w:p><w:p><w:r><w:drawing>'
        # The paragraph before the picture disappears, the picture does not.
        (Read-ItlHelpDocument -Bytes (Update-ItlHelpDocument -Bytes $next -Sections @(New-Section 'Справочник.Товары' @() @('Три')))).xml.OuterXml | Should -Match '<w:drawing>'
    }

    It 'takes the text a person typed in Word without a mark and marks it in the next revision' {
        $bytes = New-HelpBytes @(New-Section 'Справочник.Товары' @('Один') @('Один'))
        $bytes = Edit-DocumentXml $bytes { param($text) $text.Replace('Один</w:t></w:r></w:p>', 'Один</w:t></w:r></w:p><w:p><w:ins><w:r><w:t>Правка </w:t></w:r></w:ins><w:del><w:r><w:delText>нет</w:delText></w:r></w:del><w:r><w:t>аналитика</w:t></w:r></w:p>') }
        $row = (Read-ItlHelpDocument -Bytes $bytes).rows
        $row.current | Should -Be @('Один', 'Правка аналитика')
        Get-MarkedText (Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @() $row.current)) 'Справочник.Товары' | Should -Be @('Один', '+Правка аналитика+')
    }

    It 'names a damaged document: <Case>' -TestCases @(
        @{ Case = 'not a Word file'; Change = $null; Expected = 'TASK_HELP_DOCUMENT_UNREADABLE:*not a readable*' }
        @{ Case = 'the table was renamed'; Change = { param($text) $text.Replace('>Заголовок<', '>Название<') }; Expected = 'TASK_HELP_DOCUMENT_UNREADABLE:*no table*' }
    ) {
        $bytes = if ($null -eq $Change) { [byte[]](1..40) } else { Edit-DocumentXml (New-HelpBytes @(New-Section 'Справочник.Товары' @() @('x'))) $Change }
        { Read-ItlHelpDocument -Bytes $bytes } | Should -Throw $Expected
    }

    It 'writes the document first, moves it into the help and only then accepts the result' {
        $project = New-TaskProject
        Set-Help $project 'Catalogs/Товары' '<html><body><p>Список товаров.</p></body></html>'
        foreach ($arguments in @(@('add', '.'), @('commit', '-m', 'help'))) { $null = Invoke-RepositoryGit $project.tree $arguments }
        $base = (Invoke-RepositoryGit $project.tree @('rev-parse', 'HEAD')).stdout.Trim()
        Mock Get-ConfigRepositoryTransferPlan { [pscustomobject]@{ exportPath = 'src/cf'; baseCommit = $base; items = @(
            [pscustomobject]@{ name = 'Справочник.Товары'; paths = @('src/cf/Catalogs/Товары/Ext/ObjectModule.bsl') + @(if ([IO.File]::ReadAllText((Join-Path $project.tree 'src/cf/Catalogs/Товары/Ext/Help/ru.html')) -notlike '*<p>Список товаров.</p></body>*') { 'src/cf/Catalogs/Товары/Ext/Help/ru.html' }) }
            [pscustomobject]@{ name = 'Документ.Заказ'; paths = @('src/cf/Documents/Заказ/Ext/ObjectModule.bsl') }) } }
        $null = Invoke-TaskStep 'start'
        $report = Invoke-TaskStep 'help-draft'
        $report | Should -Match 'Справки ещё нет: Документ\.Заказ'
        Edit-Draft $project 'Список товаров.' "Список товаров и услуг.`r`n- отбор по складу"
        Edit-Draft $project '- отбор по складу' "- отбор по складу`r`n`r`n# Документ.Заказ`r`nЗаголовок: Заказ`r`n`r`nНовая справка заказа."
        Invoke-TaskStep 'help-document' | Should -Match 'Справочник\.Товары: .*«Список товаров и услуг\.»'
        Get-MarkedText ([IO.File]::ReadAllBytes((Get-DocumentPath $project))) 'Справочник.Товары' | Should -Be @('Список товаров+ и услуг+.', "+$([char]0x2022) ++отбор по складу+")
        { Complete-Item 'help' } | Should -Throw 'TASK_HELP_DOCUMENT_MISMATCH:*Документ.Заказ*'
        $script:RunRequiredAction | Should -Match 'help-document'
        Set-Help $project 'Catalogs/Товары' '<html><body><p>Список товаров и <b>услуг</b>.</p><ul><li>отбор по складу</li></ul></body></html>'
        Set-Help $project 'Documents/Заказ' '<html><body><p>Новая справка заказа.</p></body></html>'
        Invoke-TaskStep 'help-document' | Should -Match 'Документ\.Заказ: справка совпадает с документом'
        $null = Complete-Item 'help'
        Get-TaskItem 'help' | Should -Match '^done\|'
        (Invoke-RepositoryGit $project.main @('status', '--porcelain')).stdout | Should -BeNullOrEmpty

        # A direct edit of the help is shown and not overwritten.
        Set-Help $project 'Catalogs/Товары' '<html><body><p>Список товаров и услуг.</p><ul><li>отбор по складу</li></ul><p>Правка мимо документа.</p></body></html>'
        { Complete-Item 'help' } | Should -Throw 'TASK_HELP_DOCUMENT_MISMATCH:*'
        Invoke-TaskStep 'help-draft' | Should -Match '«Правка мимо документа\.»'
        Edit-Draft $project '- отбор по складу' "- отбор по складу`r`nПравка мимо документа."
        Invoke-TaskStep 'help-document' | Should -Not -Match 'есть только'

        # The next round after a reset still knows the text before the issue.
        Remove-Item -LiteralPath (Join-Path $project.tree 'build') -Recurse -Force
        $base = $project.commit
        $null = Invoke-TaskStep 'help-draft'
        Edit-Draft $project 'Правка мимо документа.' 'Вторая доработка.'
        $null = Invoke-TaskStep 'help-document'
        Get-MarkedText ([IO.File]::ReadAllBytes((Get-DocumentPath $project))) 'Справочник.Товары' | Should -Be @('Список товаров+ и услуг+.', "+$([char]0x2022) ++отбор по складу+", '+Вторая доработка.+')
    }

    It 'waits out a short hold of the file and keeps the previous one while Word has it open' {
        $path = Join-Path $TestDrive 'Папка с пробелом/Справка.docx'
        Write-ItlTaskFile -Path $path -Bytes ([byte[]](1, 2))
        $script:Hold = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            Mock Start-Sleep { }
            { Write-ItlTaskFile -Path $path -Bytes ([byte[]](3)) } | Should -Throw 'TASK_FILE_BUSY:*'
            [IO.File]::ReadAllBytes($path) | Should -Be @(1, 2)
            Mock Start-Sleep { $script:Hold.Dispose() }
            Write-ItlTaskFile -Path $path -Bytes ([byte[]](3))
        } finally { $script:Hold.Dispose() }
        [IO.File]::ReadAllBytes($path) | Should -Be @(3)
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $path)).Count | Should -Be 1
    }

    It 'asks for no document when <Case>' -TestCases @(
        @{ Case = 'the project switched it off'; Rules = '{ "help": { "document": false } }'; Changed = $true }
        @{ Case = 'no help was changed'; Rules = '{}'; Changed = $false }
        @{ Case = 'the branch has no 1C configuration'; Rules = '{}'; Changed = $null }
    ) {
        $null = New-TaskProject $Rules
        Mock Get-ItlTaskHelpObjects { if ($null -eq $Changed) { throw 'TASK_OBJECTS_UNAVAILABLE: no configuration' }
            [pscustomobject]@{ exportPath = 'src/cf'; baseCommit = ''; objects = @([pscustomobject]@{ name = 'Справочник.Товары'; deleted = $false; help = $true; helpChanged = $Changed; path = 'src/cf/Catalogs/Товары' }); without = @() } }
        $null = Invoke-TaskStep 'start'
        $null = Complete-Item 'help'
        Get-TaskItem 'help' | Should -Match '^done\|'
    }
}
