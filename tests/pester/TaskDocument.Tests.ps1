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

        function New-HelpBytes { param([object[]]$Sections) return , (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument) -Sections $Sections) }
        function New-Section { param([string]$Name, [string[]]$Baseline = @(), [string[]]$Lines = @(), [string]$Title = 'Заголовок') return [pscustomobject]@{ name = $Name; title = $Title; baseline = $Baseline; lines = $Lines } }
        # Rebuilds the document text as a person sees it: +added+, -removed-.
        function Get-MarkedText { param([byte[]]$Bytes, [string]$Name)
            $document = Read-ItlHelpDocument -Bytes $Bytes
            $object = $document.objects | Where-Object { $_.name -ceq $Name }
            foreach ($paragraph in $object.element.SelectNodes('w:tr/w:tc[position()>1]//w:p[not(.//w:drawing)][.//w:t]', $document.names)) {
                -join @(foreach ($run in $paragraph.SelectNodes('.//w:r', $document.names)) {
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

    It 'reads the title, sections, lists, links and tables of the configuration help' {
        $html = "<html><head><title>Не текст</title><style>p{}</style></head><body><h1>Товары</h1>`r`n<h2>Назначение</h2><p>Первая`r`n строка&nbsp;&laquo;А&raquo; <b>важно</b><b> очень</b>.<br/>2 * 3</p><!-- нет -->" +
            '<h2>Форма объекта</h2><p><strong>Порядок</strong></p><ul><li><p><em>пункт</em></p><ul><li>вложенный</li></ul></li></ul><ol><li>один</li></ol><p>См. <strong>(<a href="Catalog.Товары/Help">Товары</a>)</strong></p>' +
            '<table><tr><td><table><tr><th>Поле</th><td rowspan="2">Общее</td></tr><tr><td>Код | вид</td></tr></table></td></tr></table></body></html>'
        ConvertFrom-ItlHelpHtml $html | Should -Be @('# Товары', '## Назначение', 'Первая строка «А» **важно очень**.', '2 \* 3', '## Форма объекта', '### Порядок', '- *пункт*', '  - вложенный', '1. один',
            'См. **([Товары](Catalog.Товары/Help))**', '| **Поле** | Общее |', '| Код \| вид | ^ |')
        @(ConvertFrom-ItlHelpHtml '').Count | Should -Be 0
    }

    It 'lays the help out as title, section and text and reads the same lines back' {
        $lines = @('## Назначение', '**Важно!** Список *товаров* в [справочнике](Catalog.Товары/Help).', '## Форма объекта', '### Порядок', '- **Код** — номер & <знак>', '  - вложенный', '1. один', '1. два', 'Текст', '1. снова один',
            '| **Поле** | **Тип** |', '| Код | ^ |', '| **Группа** |')
        $bytes = New-HelpBytes @(New-Section 'Справочник.Товары' @() $lines 'Справочник "Товары"')
        $document = Read-ItlHelpDocument -Bytes $bytes
        $document.objects[0].current | Should -Be $lines
        $document.objects[0].title | Should -BeExactly 'Справочник "Товары"'
        $xml = $document.xml; $names = $document.names
        $xml.SelectNodes('/w:document/w:body/w:tbl/w:tr', $names).Count | Should -Be 2
        $xml.SelectNodes('/w:document/w:body/w:tbl/w:tr/w:tc[1]/w:tcPr/w:vMerge', $names).Count | Should -Be 2
        $xml.SelectNodes('//w:highlight|//w:strike', $names).Count | Should -Be 0 -Because 'a new help has nothing to compare with'
        # A second numbered list starts from one again.
        @($xml.SelectNodes('//w:numId/@w:val', $names) | ForEach-Object { $_.Value } | Select-Object -Unique).Count | Should -Be 3
        $document.links.Values | Should -Be @('Catalog.Товары/Help')
        # Word turns a relative link into an absolute one.
        Format-ItlHelpLink 'file:///C:\Users\u\Temp\Catalog.%D0%A2%D0%BE%D0%B2%D0%B0%D1%80%D1%8B/Help' | Should -BeExactly 'Catalog.Товары/Help'
    }

    It 'marks additions and removals and restores both texts from the file' {
        $old = @('## Назначение', 'Список товаров организации.', '- вид товара', 'Старый абзац.', '| Код | Число |')
        $new = @('## Назначение', 'Список **товаров** и услуг организации.', '- вид товара', '- артикул & код <2>', 'Совсем другой текст.', '| Код | Строка |')
        $bytes = New-HelpBytes @(New-Section 'Справочник.Товары' $old $new)
        Get-MarkedText $bytes 'Справочник.Товары' | Should -Be @('Назначение', 'Список товаров +и услуг +организации.', 'вид товара', '-Старый абзац.-', '+артикул & код <2>+', '+Совсем другой текст.+', 'Код', '-Число-+Строка+')
        $object = (Read-ItlHelpDocument -Bytes $bytes).objects[0]
        $object.current | Should -Be $new
        $object.baseline | Should -Be $old
        # The earlier words survive an editor that drops the hidden part.
        @((Read-ItlHelpDocument -Bytes (Edit-DocumentXml $bytes { param($text) $text } -DropBaseline)).objects[0].baseline | ForEach-Object { Get-ItlHelpLineKey $_ }) | Should -Be @($old | ForEach-Object { Get-ItlHelpLineKey $_ })
    }

    It 'keeps the bytes of an unchanged document and the other tables, pictures and formatting of a changed one' {
        $bytes = New-HelpBytes @((New-Section 'Справочник.Товары' @('Один', 'Два') @('Один', 'Два', 'Три')), (New-Section 'Документ.Заказ' @() @('Новая справка')))
        $picture = '<w:p><w:r><w:drawing><w:docPr w:id="7"/></w:drawing></w:r></w:p>'
        $bytes = Edit-DocumentXml $bytes { param($text) $text.Replace('<w:p><w:r><w:t xml:space="preserve">Два</w:t></w:r></w:p>', '<w:p><w:r><w:rPr><w:color w:val="00B050"/></w:rPr><w:t>Два</w:t></w:r></w:p>' + $picture) }
        $same = Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @() @('Один', 'Два', 'Три'))
        [Convert]::ToBase64String($same) | Should -BeExactly ([Convert]::ToBase64String($bytes))
        $next = Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @('подмена основы') @('Один новый', 'Два', 'Три'))
        Get-MarkedText $next 'Справочник.Товары' | Should -Be @('Один+ новый+', 'Два', '+Три+')
        Get-MarkedText $next 'Документ.Заказ' | Should -Be @('Новая справка')
        $xml = (Read-ItlHelpDocument -Bytes $next).xml.OuterXml
        $xml | Should -Match '<w:color w:val="00B050" ?/></w:rPr><w:t>Два</w:t></w:r></w:p><w:p><w:r><w:drawing>'
        # The paragraph before the picture disappears, the picture does not.
        (Read-ItlHelpDocument -Bytes (Update-ItlHelpDocument -Bytes $next -Sections @(New-Section 'Справочник.Товары' @() @('Три')))).xml.OuterXml | Should -Match '<w:drawing>'
    }

    It 'takes the text a person typed in Word without a mark and marks it in the next revision' {
        $bytes = New-HelpBytes @(New-Section 'Справочник.Товары' @('Один') @('Один'))
        $bytes = Edit-DocumentXml $bytes { param($text) $text.Replace('Один</w:t></w:r></w:p>', 'Один</w:t></w:r></w:p><w:p><w:ins><w:r><w:t>Правка </w:t></w:r></w:ins><w:del><w:r><w:delText>нет</w:delText></w:r></w:del><w:r><w:t>аналитика</w:t></w:r></w:p>') }
        $object = (Read-ItlHelpDocument -Bytes $bytes).objects[0]
        $object.current | Should -Be @('Один', 'Правка аналитика')
        Get-MarkedText (Update-ItlHelpDocument -Bytes $bytes -Sections @(New-Section 'Справочник.Товары' @() $object.current)) 'Справочник.Товары' | Should -Be @('Один', '+Правка аналитика+')
    }

    It 'names a damaged document: <Case>' -TestCases @(
        @{ Case = 'not a Word file'; Change = $null; Expected = 'TASK_HELP_DOCUMENT_UNREADABLE:*not a readable*' }
        @{ Case = 'the table lost its object'; Change = { param($text) $text -replace '<w:tblDescription [^>]*/>', '' }; Expected = 'TASK_HELP_DOCUMENT_UNREADABLE:*«Заголовок»*' }
        @{ Case = 'the table is gone'; Change = { param($text) $text -replace '(?s)<w:tbl>.*</w:tbl>', '<w:p/>' }; Expected = 'TASK_HELP_DOCUMENT_UNREADABLE:*no help table*' }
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
        Get-MarkedText ([IO.File]::ReadAllBytes((Get-DocumentPath $project))) 'Справочник.Товары' | Should -Be @('Список товаров+ и услуг+.', '+отбор по складу+')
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
        Get-MarkedText ([IO.File]::ReadAllBytes((Get-DocumentPath $project))) 'Справочник.Товары' | Should -Be @('Список товаров+ и услуг+.', '+отбор по складу+', '+Вторая доработка.+')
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
