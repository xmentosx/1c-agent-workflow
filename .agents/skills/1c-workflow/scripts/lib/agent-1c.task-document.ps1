# Loaded on demand. Owner of the help document of a task: one Word file that holds the full
# current help of every object the task touched, marked against the help before the task.
# Its content is written first and then moved into the configuration, never the other way round.
$script:ItlHelpWord = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
$script:ItlHelpBaselineSpace = 'urn:itl:help-baseline:1'
$script:ItlHelpDocumentName = 'Справка.docx'
$script:ItlHelpDraftName = 'help.md'

function ConvertFrom-ItlHelpHtml {
    # One line per paragraph; "- " is a list item, "## " a heading.
    param([AllowEmptyString()][AllowNull()][string]$Html)
    $text = [regex]::Replace([string]$Html, '(?is)<!--.*?-->|<(script|style|head)\b.*?</\1\s*>', ' ')
    $text = $text -replace '\s+', ' '
    $text = $text -replace '(?i)<li\b[^>]*>', "`n- "
    $text = $text -replace '(?i)<h[1-6]\b[^>]*>', "`n## "
    $text = $text -replace '(?i)</?(?:p|div|br|hr|tr|td|th|table|ul|ol|li|dl|dt|dd|h[1-6]|pre|blockquote|body|html)\b[^>]*>', "`n"
    $text = [Net.WebUtility]::HtmlDecode(($text -replace '<[^>]+>', ''))
    $prefix = ''
    foreach ($line in ($text -split "`n")) {
        $line = ($line -replace '\s+', ' ').Trim()
        if (-not $line) { continue }
        # The text of an item may sit in its own paragraph.
        if ($line -cin @('-', '##')) { $prefix = "$line "; continue }
        if ($prefix -and $line -cmatch '^(?:-|##) ') { $prefix = '' }
        "$prefix$line"
        $prefix = ''
    }
}

function Get-ItlHelpLineKey {
    # What must be equal in Word and in the configuration: words, not marks or typography.
    param([AllowEmptyString()][string]$Line)
    $key = $Line -replace '^(?:#+|[-•·–—]|\d+[.)])\s+', ''
    $key = ($key -replace '[«»“”„‟]', '"') -replace '[‐-―−]', '-'
    return ($key -replace '\s+', ' ').Trim()
}

function Compare-ItlHelpSequence {
    # Longest common subsequence; each result is one element: same, del or add.
    param([AllowEmptyCollection()][AllowNull()][string[]]$Old = @(), [AllowEmptyCollection()][AllowNull()][string[]]$New = @())
    $left = [Collections.Generic.List[string]]::new(); foreach ($value in $Old) { if ($null -ne $value) { $left.Add($value) } }
    $right = [Collections.Generic.List[string]]::new(); foreach ($value in $New) { if ($null -ne $value) { $right.Add($value) } }
    $head = 0
    while ($head -lt $left.Count -and $head -lt $right.Count -and $left[$head] -ceq $right[$head]) { $head++ }
    $tail = 0
    while ($tail -lt ($left.Count - $head) -and $tail -lt ($right.Count - $head) -and $left[$left.Count - 1 - $tail] -ceq $right[$right.Count - 1 - $tail]) { $tail++ }
    for ($i = 0; $i -lt $head; $i++) { [pscustomobject]@{ op = 'same'; text = $left[$i] } }
    $n = $left.Count - $head - $tail
    $m = $right.Count - $head - $tail
    $i = 0; $j = 0
    # A text rewritten as a whole has no useful common part and would only take time.
    if ($n -gt 0 -and $m -gt 0 -and ([long]$n * $m) -le 250000) {
        $size = New-Object 'int[,]' ($n + 1), ($m + 1)
        for ($a = $n - 1; $a -ge 0; $a--) {
            $value = $left[$head + $a]
            for ($b = $m - 1; $b -ge 0; $b--) {
                if ($value -ceq $right[$head + $b]) { $size[$a, $b] = $size[($a + 1), ($b + 1)] + 1 }
                else { $below = $size[($a + 1), $b]; $beside = $size[$a, ($b + 1)]; $size[$a, $b] = $(if ($below -ge $beside) { $below } else { $beside }) }
            }
        }
        while ($i -lt $n -and $j -lt $m) {
            if ($left[$head + $i] -ceq $right[$head + $j]) { [pscustomobject]@{ op = 'same'; text = $left[$head + $i] }; $i++; $j++ }
            elseif ($size[($i + 1), $j] -ge $size[$i, ($j + 1)]) { [pscustomobject]@{ op = 'del'; text = $left[$head + $i] }; $i++ }
            else { [pscustomobject]@{ op = 'add'; text = $right[$head + $j] }; $j++ }
        }
    }
    for (; $i -lt $n; $i++) { [pscustomobject]@{ op = 'del'; text = $left[$head + $i] } }
    for (; $j -lt $m; $j++) { [pscustomobject]@{ op = 'add'; text = $right[$head + $j] } }
    for ($i = $left.Count - $tail; $i -lt $left.Count; $i++) { [pscustomobject]@{ op = 'same'; text = $left[$i] } }
}

function Split-ItlHelpLine {
    param([AllowEmptyString()][string]$Line)
    if ($Line -cmatch '^(?<prefix>-|##) (?<body>.*)$') { return [pscustomobject]@{ prefix = "$($Matches.prefix) "; body = $Matches.body } }
    return [pscustomobject]@{ prefix = ''; body = $Line }
}

function Merge-ItlHelpLines {
    # Paragraphs of the cell: the text before the task, the current text and marked runs.
    param([AllowEmptyCollection()][AllowNull()][string[]]$Baseline = @(), [AllowEmptyCollection()][AllowNull()][string[]]$Current = @())
    $removed = [Collections.Generic.List[string]]::new()
    $added = [Collections.Generic.List[string]]::new()
    $whole = { param($old, $new, $mark)
        $parts = Split-ItlHelpLine $(if ($mark -ceq 'add') { $new } else { $old })
        [pscustomobject]@{ prefix = $parts.prefix; baseline = $old; current = $new; runs = @([pscustomobject]@{ mark = $mark; text = $parts.body }) } }
    $flush = {
        for ($k = 0; $k -lt [Math]::Max($removed.Count, $added.Count); $k++) {
            $old = if ($k -lt $removed.Count) { $removed[$k] } else { $null }
            $new = if ($k -lt $added.Count) { $added[$k] } else { $null }
            if ($null -ne $old -and $null -ne $new) {
                $left = Split-ItlHelpLine $old
                $right = Split-ItlHelpLine $new
                $words = @(Compare-ItlHelpSequence -Old @([regex]::Matches($left.body, '\s+|\w+|[^\w\s]') | ForEach-Object { $_.Value }) -New @([regex]::Matches($right.body, '\s+|\w+|[^\w\s]') | ForEach-Object { $_.Value }))
                $common = ($words | Where-Object { $_.op -ceq 'same' } | ForEach-Object { $_.text.Trim().Length } | Measure-Object -Sum).Sum
                if ($left.prefix -ceq $right.prefix -and 2 * [int]$common -ge [Math]::Max($left.body.Length, $right.body.Length) * 0.6) {
                    $runs = [Collections.Generic.List[object]]::new()
                    foreach ($word in $words) {
                        $mark = if ($word.op -ceq 'same') { '' } else { $word.op }
                        if ($runs.Count -and $runs[$runs.Count - 1].mark -ceq $mark) { $runs[$runs.Count - 1].text += $word.text }
                        else { $runs.Add([pscustomobject]@{ mark = $mark; text = $word.text }) }
                    }
                    [pscustomobject]@{ prefix = $right.prefix; baseline = $old; current = $new; runs = @($runs) }
                    continue
                }
            }
            if ($null -ne $old) { & $whole $old '' 'del' }
            if ($null -ne $new) { & $whole '' $new 'add' }
        }
        $removed.Clear(); $added.Clear()
    }
    foreach ($step in @(Compare-ItlHelpSequence -Old $Baseline -New $Current)) {
        if ($step.op -ceq 'del') { $removed.Add($step.text) }
        elseif ($step.op -ceq 'add') { $added.Add($step.text) }
        else { . $flush; & $whole $step.text $step.text '' }
    }
    . $flush
}

function ConvertTo-ItlHelpXmlText { param([AllowEmptyString()][string]$Text) return [Security.SecurityElement]::Escape(($Text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')) }

function ConvertTo-ItlHelpParagraph {
    param([Parameter(Mandatory)][object]$Item)
    $heading = $Item.prefix -ceq '## '
    $runs = @($Item.runs)
    if ($Item.prefix -ceq '- ') { $runs = @([pscustomobject]@{ mark = $(if ($runs.Count -eq 1) { $runs[0].mark } else { '' }); text = "$([char]0x2022) " }) + $runs }
    $xml = foreach ($run in $runs) {
        $marks = "$(if ($heading) { '<w:b/>' })$(if ($run.mark -ceq 'del') { '<w:strike/>' })$(if ($run.mark -ceq 'add') { '<w:highlight w:val="yellow"/>' })"
        "<w:r>$(if ($marks) { "<w:rPr>$marks</w:rPr>" })<w:t xml:space=`"preserve`">$(ConvertTo-ItlHelpXmlText $run.text)</w:t></w:r>"
    }
    return "<w:p>$(if ($Item.prefix -ceq '- ') { '<w:pPr><w:ind w:left="284" w:hanging="284"/></w:pPr>' })$(-join $xml)</w:p>"
}

function New-ItlHelpDocumentParts {
    param([string]$Heading)
    $cell = { param($width, $text) "<w:tc><w:tcPr><w:tcW w:w=`"$width`" w:type=`"dxa`"/><w:shd w:val=`"clear`" w:color=`"auto`" w:fill=`"D9E2F3`"/></w:tcPr><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>$text</w:t></w:r></w:p></w:tc>" }
    $border = -join (@('top', 'left', 'bottom', 'right', 'insideH', 'insideV') | ForEach-Object { "<w:$_ w:val=`"single`" w:sz=`"4`" w:space=`"0`" w:color=`"808080`"/>" })
    $xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    $relations = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
    return [ordered]@{
        '[Content_Types].xml' = "$xml<Types xmlns=`"http://schemas.openxmlformats.org/package/2006/content-types`"><Default Extension=`"rels`" ContentType=`"application/vnd.openxmlformats-package.relationships+xml`"/><Default Extension=`"xml`" ContentType=`"application/xml`"/><Override PartName=`"/word/document.xml`" ContentType=`"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml`"/><Override PartName=`"/word/styles.xml`" ContentType=`"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml`"/></Types>"
        '_rels/.rels' = "$xml<Relationships xmlns=`"http://schemas.openxmlformats.org/package/2006/relationships`"><Relationship Id=`"rId1`" Type=`"$relations/officeDocument`" Target=`"word/document.xml`"/></Relationships>"
        'word/_rels/document.xml.rels' = "$xml<Relationships xmlns=`"http://schemas.openxmlformats.org/package/2006/relationships`"><Relationship Id=`"rId1`" Type=`"$relations/styles`" Target=`"styles.xml`"/><Relationship Id=`"rId2`" Type=`"$relations/customXml`" Target=`"../customXml/item1.xml`"/></Relationships>"
        'word/styles.xml' = "$xml<w:styles xmlns:w=`"$script:ItlHelpWord`"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=`"Calibri`" w:hAnsi=`"Calibri`" w:cs=`"Calibri`"/><w:sz w:val=`"22`"/><w:lang w:val=`"ru-RU`"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=`"80`"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type=`"paragraph`" w:default=`"1`" w:styleId=`"Normal`"><w:name w:val=`"Normal`"/></w:style></w:styles>"
        'word/document.xml' = "$xml<w:document xmlns:w=`"$script:ItlHelpWord`"><w:body><w:p><w:r><w:rPr><w:b/><w:sz w:val=`"28`"/></w:rPr><w:t xml:space=`"preserve`">$(ConvertTo-ItlHelpXmlText $Heading)</w:t></w:r></w:p><w:p><w:r><w:t xml:space=`"preserve`">Полный текст справки каждого объекта. Относительно справки до этой задачи: </w:t></w:r><w:r><w:rPr><w:highlight w:val=`"yellow`"/></w:rPr><w:t>добавлено</w:t></w:r><w:r><w:t xml:space=`"preserve`">, </w:t></w:r><w:r><w:rPr><w:strike/></w:rPr><w:t>удалено</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p>" +
            "<w:tbl><w:tblPr><w:tblW w:w=`"14570`" w:type=`"dxa`"/><w:tblBorders>$border</w:tblBorders><w:tblLayout w:type=`"fixed`"/></w:tblPr><w:tblGrid><w:gridCol w:w=`"2600`"/><w:gridCol w:w=`"3170`"/><w:gridCol w:w=`"8800`"/></w:tblGrid><w:tr><w:trPr><w:tblHeader/></w:trPr>$(& $cell 2600 'Заголовок')$(& $cell 3170 'Объект или форма')$(& $cell 8800 'Текст')</w:tr></w:tbl><w:p/><w:sectPr><w:pgSz w:w=`"16838`" w:h=`"11906`" w:orient=`"landscape`"/><w:pgMar w:top=`"1134`" w:right=`"1134`" w:bottom=`"1134`" w:left=`"1134`" w:header=`"709`" w:footer=`"709`" w:gutter=`"0`"/></w:sectPr></w:body></w:document>"
        'customXml/item1.xml' = "$xml<baseline xmlns=`"$script:ItlHelpBaselineSpace`"/>"
    }
}

function ConvertTo-ItlHelpXml {
    param([Parameter(Mandatory)][string]$Text)
    $xml = [Xml.XmlDocument]::new()
    $xml.PreserveWhitespace = $true
    $xml.XmlResolver = $null
    $xml.LoadXml($Text.TrimStart([char]0xFEFF))
    return , $xml
}

function Read-ItlHelpParagraph {
    param([Parameter(Mandatory)][Xml.XmlElement]$Element, [Parameter(Mandatory)][Xml.XmlNamespaceManager]$Names)
    $baseline = ''; $current = ''; $bold = $true
    foreach ($run in @($Element.SelectNodes('.//w:r[not(ancestor::w:del) and not(ancestor::w:moveFrom)]', $Names))) {
        $text = -join @($run.SelectNodes('w:t|w:tab|w:br|w:noBreakHyphen', $Names) | ForEach-Object { if ($_.LocalName -ceq 't') { $_.InnerText } elseif ($_.LocalName -ceq 'noBreakHyphen') { '-' } else { ' ' } })
        if (-not $text) { continue }
        $on = { param($name) $node = $run.SelectSingleNode("w:rPr/w:$name", $Names); $null -ne $node -and $node.GetAttribute('val', $script:ItlHelpWord) -cnotin @('0', 'false', 'off', 'none') }
        $shade = $run.SelectSingleNode('w:rPr/w:shd', $Names)
        $isAdded = (& $on 'highlight') -or ($null -ne $shade -and $shade.GetAttribute('fill', $script:ItlHelpWord) -ieq 'FFFF00')
        $isRemoved = (& $on 'strike') -or (& $on 'dstrike')
        if ($text.Trim() -and -not (& $on 'b')) { $bold = $false }
        if (-not $isRemoved) { $current += $text }
        if (-not $isAdded) { $baseline += $text }
    }
    $listed = $null -ne $Element.SelectSingleNode('w:pPr/w:numPr', $Names)
    $lines = foreach ($text in @($baseline, $current)) {
        $line = ($text -replace '\s+', ' ').Trim()
        if (-not $line) { ''; continue }
        if ($line -cmatch '^[•·–]\s+(?<body>.+)$') { "- $($Matches.body)" }
        elseif ($line -cmatch '^[•·–]$') { '' }
        elseif ($listed) { "- $line" } elseif ($bold) { "## $line" } else { $line }
    }
    $opaque = $null -ne $Element.SelectSingleNode('.//w:drawing|.//w:pict|.//w:object', $Names)
    return [pscustomobject]@{ element = $Element; baseline = $lines[0]; current = $lines[1]; opaque = $opaque }
}

function Read-ItlHelpDocument {
    # Rows of the help table, whoever saved the file last: this helper or a person in Word.
    param([Parameter(Mandatory)][byte[]]$Bytes, [string]$Source = $script:ItlHelpDocumentName)
    Add-Type -AssemblyName System.IO.Compression
    $parts = [ordered]@{}
    try {
        $zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($Bytes, $false), [IO.Compression.ZipArchiveMode]::Read)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName -cne 'word/document.xml' -and $entry.FullName -cnotmatch '^customXml/[^/]+\.xml$') { continue }
                $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::UTF8)
                try { $parts[$entry.FullName] = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }
        } finally { $zip.Dispose() }
        $xml = ConvertTo-ItlHelpXml $parts['word/document.xml']
    } catch { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' is not a readable Word document. Nothing was changed. Save it again as .docx or take the previous revision from the issue, then repeat. $($_.Exception.Message)" }
    $names = [Xml.XmlNamespaceManager]::new($xml.NameTable)
    $names.AddNamespace('w', $script:ItlHelpWord)
    $table = $null
    foreach ($candidate in @($xml.SelectNodes('//w:body//w:tbl', $names))) {
        $titles = @($candidate.SelectNodes('w:tr[1]/w:tc', $names) | ForEach-Object { $_.InnerText.Trim() })
        if ($titles.Count -eq 3 -and $titles[0] -ceq 'Заголовок' -and $titles[1] -clike 'Объект*' -and $titles[2] -ceq 'Текст') { $table = $candidate; break }
    }
    if ($null -eq $table) { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' has no table with the columns Заголовок, Объект или форма, Текст. Nothing was changed. Restore this table in Word or take the previous revision from the issue, then repeat." }
    $baselinePart = $parts.Keys | Where-Object { $_ -clike 'customXml/*' -and $parts[$_] -cmatch "<(?:\w+:)?baseline\b[^>]*$([regex]::Escape($script:ItlHelpBaselineSpace))" } | Select-Object -First 1
    $saved = @{}
    if ($baselinePart) {
        $baselineXml = ConvertTo-ItlHelpXml $parts[$baselinePart]
        foreach ($object in @($baselineXml.DocumentElement.ChildNodes | Where-Object { $_.LocalName -ceq 'object' })) {
            $saved[$object.GetAttribute('name')] = @($object.ChildNodes | Where-Object { $_.LocalName -ceq 'line' } | ForEach-Object { $_.InnerText })
        }
    }
    $rows = @(foreach ($row in @($table.SelectNodes('w:tr[position()>1]', $names))) {
        $cells = @($row.SelectNodes('w:tc', $names))
        if ($cells.Count -ne 3) { continue }
        $name = ($cells[1].InnerText -replace '\s+', '')
        if (-not $name) { continue }
        $paragraphs = @($cells[2].SelectNodes('w:p', $names) | ForEach-Object { Read-ItlHelpParagraph -Element $_ -Names $names })
        [pscustomobject]@{
            name = $name; title = ($cells[0].InnerText -replace '\s+', ' ').Trim(); element = $row; paragraphs = $paragraphs
            current = [string[]]@($paragraphs | ForEach-Object { $_.current } | Where-Object { $_ })
            baseline = [string[]]@($(if ($saved.ContainsKey($name)) { $saved[$name] } else { $paragraphs | ForEach-Object { $_.baseline } | Where-Object { $_ } }))
        }
    })
    $repeated = @($rows | Group-Object -Property name -CaseSensitive | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($repeated.Count) { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' has several rows of $($repeated -join ', '). Keep one row per object in Word and repeat." }
    return [pscustomobject]@{ xml = $xml; names = $names; table = $table; rows = $rows; baselinePart = $baselinePart; bytes = $Bytes }
}

function Update-ItlHelpDocument {
    # Rewrites only the changed paragraphs; the rest, including pictures and formatting, stays.
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][object[]]$Sections, [string]$Source = $script:ItlHelpDocumentName)
    $document = Read-ItlHelpDocument -Bytes $Bytes -Source $Source
    $before = $document.xml.OuterXml
    $import = { param($text) $fragment = ConvertTo-ItlHelpXml "<root xmlns:w=`"$script:ItlHelpWord`">$text</root>"; $document.xml.ImportNode($fragment.DocumentElement.FirstChild, $true) }
    $kept = [ordered]@{}
    foreach ($row in $document.rows) { $kept[$row.name] = $row.baseline }
    foreach ($section in $Sections) {
        $row = $document.rows | Where-Object { $_.name -ceq $section.name } | Select-Object -First 1
        [string[]]$baseline = @(if ($null -ne $row) { $row.baseline } else { $section.baseline })
        $kept[$section.name] = $baseline
        $items = @(Merge-ItlHelpLines -Baseline $baseline -Current ([string[]]@($section.lines)))
        $title = "<w:p><w:r><w:t xml:space=`"preserve`">$(ConvertTo-ItlHelpXmlText $section.title)</w:t></w:r></w:p>"
        if ($null -eq $row) {
            $text = -join @($items | ForEach-Object { ConvertTo-ItlHelpParagraph $_ })
            [void]$document.table.AppendChild((& $import ("<w:tr><w:tc><w:tcPr><w:tcW w:w=`"2600`" w:type=`"dxa`"/></w:tcPr>$title</w:tc><w:tc><w:tcPr><w:tcW w:w=`"3170`" w:type=`"dxa`"/></w:tcPr><w:p><w:r><w:t>$(ConvertTo-ItlHelpXmlText $section.name)</w:t></w:r></w:p></w:tc><w:tc><w:tcPr><w:tcW w:w=`"8800`" w:type=`"dxa`"/></w:tcPr>$(if ($text) { $text } else { '<w:p/>' })</w:tc></w:tr>")))
            continue
        }
        $cells = @($row.element.SelectNodes('w:tc', $document.names))
        if ($row.title -cne $section.title) {
            foreach ($old in @($cells[0].SelectNodes('w:p', $document.names))) { [void]$cells[0].RemoveChild($old) }
            [void]$cells[0].AppendChild((& $import $title))
        }
        # A picture or a nested table follows the paragraph it stood after.
        $free = [Collections.Generic.List[object]]::new()
        $anchor = $null
        foreach ($node in @($cells[2].ChildNodes)) {
            if ($node.LocalName -ceq 'tcPr') { continue }
            $paragraph = $row.paragraphs | Where-Object { [object]::ReferenceEquals($_.element, $node) } | Select-Object -First 1
            if ($null -ne $paragraph -and ($paragraph.baseline -or $paragraph.current)) { $anchor = [pscustomobject]@{ paragraph = $paragraph; after = [Collections.Generic.List[object]]::new(); used = $false }; $free.Add($anchor) }
            elseif ($null -ne $anchor) { $anchor.after.Add($node) }
            elseif ($null -eq $paragraph -or $paragraph.opaque) { $free.Insert(0, [pscustomobject]@{ paragraph = $null; after = [Collections.Generic.List[object]]::new([object[]]@($node)); used = $false }) }
            [void]$cells[2].RemoveChild($node)
        }
        $append = { param($entry) $entry.used = $true; foreach ($node in $entry.after) { [void]$cells[2].AppendChild($node) } }
        foreach ($entry in @($free | Where-Object { $null -eq $_.paragraph })) { & $append $entry }
        foreach ($item in $items) {
            $same = $free | Where-Object { -not $_.used -and $_.paragraph.baseline -ceq $item.baseline -and $_.paragraph.current -ceq $item.current } | Select-Object -First 1
            if ($null -ne $same) { [void]$cells[2].AppendChild($same.paragraph.element); & $append $same; continue }
            $element = & $import (ConvertTo-ItlHelpParagraph $item)
            $near = $free | Where-Object { -not $_.used -and $item.baseline -and ($_.paragraph.baseline -ceq $item.baseline -or $_.paragraph.current -ceq $item.baseline) } | Select-Object -First 1
            [void]$cells[2].AppendChild($element)
            if ($null -eq $near) { continue }
            foreach ($run in @($near.paragraph.element.SelectNodes('.//w:r[w:drawing or w:pict or w:object]', $document.names))) { [void]$element.AppendChild($run) }
            & $append $near
        }
        foreach ($entry in @($free | Where-Object { -not $_.used })) {
            foreach ($run in @($entry.paragraph.element.SelectNodes('.//w:r[w:drawing or w:pict or w:object]', $document.names))) { $holder = & $import '<w:p/>'; [void]$holder.AppendChild($run); [void]$cells[2].AppendChild($holder) }
            & $append $entry
        }
        # Word requires a paragraph at the end of every cell.
        if ($null -eq $cells[2].LastChild -or $cells[2].LastChild.LocalName -cne 'p') { [void]$cells[2].AppendChild((& $import '<w:p/>')) }
    }
    $objects = foreach ($name in $kept.Keys) {
        $texts = -join @($kept[$name] | ForEach-Object { '<line>' + (ConvertTo-ItlHelpXmlText $_) + '</line>' })
        '<object name="' + (ConvertTo-ItlHelpXmlText $name) + '">' + $texts + '</object>'
    }
    $baselineText = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><baseline xmlns="' + $script:ItlHelpBaselineSpace + '">' + (-join $objects) + '</baseline>'
    # An unchanged document keeps its bytes: a new revision means a new content.
    $known = @($document.rows | ForEach-Object { $_.name })
    if ($document.baselinePart -and $before -ceq $document.xml.OuterXml -and -not @($kept.Keys | Where-Object { $_ -cnotin $known }).Count) { return , $Bytes }
    $stream = [IO.MemoryStream]::new()
    $stream.Write($Bytes, 0, $Bytes.Length)
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Update, $true)
    try {
        $write = { param($name, $text)
            $old = $zip.GetEntry($name)
            if ($null -ne $old) { $old.Delete() }
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write([string]$text) } finally { $writer.Dispose() } }
        & $write 'word/document.xml' $document.xml.OuterXml
        $part = $document.baselinePart
        if (-not $part) {
            # Another editor dropped the hidden part with the earlier text: add it again.
            $part = 'customXml/itl-help-baseline.xml'
            $relations = $zip.GetEntry('word/_rels/document.xml.rels')
            $reader = [IO.StreamReader]::new($relations.Open(), [Text.Encoding]::UTF8)
            try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
            if (-not $text.Contains('itl-help-baseline.xml')) {
                & $write 'word/_rels/document.xml.rels' ($text -replace '</(\w+:)?Relationships>\s*$', '<$1Relationship Id="rIdItlHelp" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXml" Target="../customXml/itl-help-baseline.xml"/></$1Relationships>')
            }
        }
        & $write $part $baselineText
    } finally { $zip.Dispose() }
    return , $stream.ToArray()
}

function New-ItlHelpDocument {
    param([string]$Heading)
    Add-Type -AssemblyName System.IO.Compression
    $stream = [IO.MemoryStream]::new()
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        $parts = New-ItlHelpDocumentParts -Heading $Heading
        foreach ($name in $parts.Keys) {
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write([string]$parts[$name]) } finally { $writer.Dispose() }
        }
    } finally { $zip.Dispose() }
    return , $stream.ToArray()
}

function Write-ItlTaskFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][byte[]]$Bytes)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        # A virus scanner or an indexer may hold a new file for a moment; Word holds it until closed.
        for ($attempt = 1; ; $attempt++) {
            try {
                if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [Management.Automation.Language.NullString]::Value) } else { [IO.File]::Move($temporary, $Path) }
                break
            } catch { if ($attempt -ge 10) { throw }; Start-Sleep -Milliseconds 200 }
        }
    } catch {
        throw "TASK_FILE_BUSY: '$Path' cannot be written. The previous file is intact. Close it in Word and repeat this command. $($_.Exception.Message)"
    } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Get-ItlTaskFolder { param([Parameter(Mandatory)][string]$Key) return (Join-Path (Get-ItlTaskRecordRoot) $Key) }

function Get-ItlTaskArtifactFolder { param([Parameter(Mandatory)][string]$Key) return (Join-Path $script:ProjectRoot "build\agent-artifacts\$Key") }

function Format-ItlHelpDraft {
    param([Parameter(Mandatory)][object[]]$Sections, [string]$Heading)
    $lines = @(
        "<!-- $Heading. Правьте текст здесь, затем шаг help-document. -->"
        '<!-- Одна строка — один абзац. "- " пункт списка, "## " подзаголовок. Раздел начинается с "# " и имени объекта. -->'
    )
    foreach ($section in $Sections) { $lines += @('', "# $($section.name)", "Заголовок: $($section.title)", '') + @($section.lines) }
    return (($lines -join "`r`n") + "`r`n")
}

function Read-ItlHelpDraft {
    param([Parameter(Mandatory)][string]$Path)
    $sections = [ordered]@{}
    $section = $null
    foreach ($raw in ((([regex]::Replace((Read-Utf8Text -Path $Path), '(?s)<!--.*?-->', ''))) -split '\r?\n')) {
        $line = ($raw -replace '\s+', ' ').Trim()
        if (-not $line) { continue }
        if ($line -cmatch '^# (?<name>.+)$') {
            $name = $Matches.name -replace '\s+', ''
            if ($sections.Contains($name)) { throw "TASK_HELP_DRAFT_INVALID: '$Path' describes $name twice. Join the sections and repeat." }
            $section = [pscustomobject]@{ name = $name; title = ''; lines = [Collections.Generic.List[string]]::new(); baseline = [string[]]@() }
            $sections[$name] = $section
            continue
        }
        if ($null -eq $section) { throw "TASK_HELP_DRAFT_INVALID: '$Path' has text before the first line '# <object>'. Move it into a section and repeat." }
        if (-not $section.title -and -not $section.lines.Count -and $line -cmatch '^Заголовок:\s*(?<title>.+)$') { $section.title = $Matches.title; continue }
        $section.lines.Add(($line -replace '^#{2,}\s+', '## ' -replace '^[*•]\s+', '- '))
    }
    if (-not $sections.Count) { throw "TASK_HELP_DRAFT_INVALID: '$Path' has no section '# <object>'. Run help-draft again." }
    foreach ($item in $sections.Values) { if (-not $item.title) { $item.title = @($item.name -split '\.')[-1] } }
    return @($sections.Values)
}

function Get-ItlHelpFolderText {
    param([Parameter(Mandatory)][string]$Folder)
    foreach ($file in @(@(Join-Path $Folder 'ru.html') + @(if (Test-Path -LiteralPath $Folder -PathType Container) { (Get-ChildItem -LiteralPath $Folder -Filter '*.html' -File | Sort-Object Name).FullName }))) {
        if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) { return [string[]]@(ConvertFrom-ItlHelpHtml (Read-Utf8Text -Path $file)) }
    }
    return $null
}

function Get-ItlHelpBaselineText {
    # The help before this branch changed it.
    param([string]$Commit, [Parameter(Mandatory)][string]$ObjectPath)
    if (-not $Commit) { return [string[]]@() }
    $folder = "$ObjectPath/Ext/Help/"
    $files = @(Get-GitPathListAt -Root $script:ProjectRoot -Arguments @('ls-tree', '-z', '--name-only', $Commit, '--', $folder) | Where-Object { $_ -clike '*.html' } | Sort-Object { $_ -cnotlike '*/ru.html' }, { $_ })
    if (-not $files.Count) { return [string[]]@() }
    $text = (Invoke-ItlNativeProcessCapture -FilePath 'git.exe' -Arguments @('-C', $script:ProjectRoot, 'show', "${Commit}:$($files[0])") -WorkingDirectory $script:ProjectRoot).stdout
    return [string[]]@(ConvertFrom-ItlHelpHtml $text.TrimStart([char]0xFEFF))
}

function Get-ItlHelpObjectPath {
    param([Parameter(Mandatory)][string]$Name)
    $parts = @($Name -split '\.')
    if ($parts.Count -lt 2 -or $parts.Count % 2) { return '' }
    $segments = for ($i = 0; $i -lt $parts.Count; $i += 2) {
        $collection = @($script:ItlTaskHelpCollections) + @('Forms') | Where-Object { (Get-ConfigRepositoryMetadataCollectionLabel -Collection $_) -ceq $parts[$i] } | Select-Object -First 1
        if (-not $collection -or $parts[$i + 1] -cmatch '[\\/:*?"<>|]') { return '' }
        "$collection/$($parts[$i + 1])"
    }
    return ($segments -join '/')
}

function Get-ItlTaskHelpContext {
    # What this branch changed and what the document says; both are needed by every help step.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    $key = Get-ItlTaskRecordKey -Binding $Binding -State $State
    $path = Join-Path (Get-ItlTaskFolder $key) $script:ItlHelpDocumentName
    $help = Get-ItlTaskHelpObjects -State $State
    $document = if (Test-Path -LiteralPath $path -PathType Leaf) { Read-ItlHelpDocument -Bytes ([IO.File]::ReadAllBytes($path)) -Source $path } else { $null }
    return [pscustomobject]@{
        key = $key; path = $path; document = $document; objects = @($help.objects); exportPath = $help.exportPath; baseCommit = $help.baseCommit
        draft = (Join-Path (Get-ItlTaskArtifactFolder $key) $script:ItlHelpDraftName)
        heading = "Справка по обращению $key$(if ($Binding['title']) { ": $($Binding['title'])" })"
    }
}

function Get-ItlTaskHelpDifferences {
    # The document is the source: every difference is either not moved yet or a direct edit.
    param([Parameter(Mandatory)][object]$Context)
    $rows = @(if ($null -ne $Context.document) { $Context.document.rows })
    foreach ($row in $rows) {
        $object = Get-ItlHelpObjectPath -Name $row.name
        $root = Join-Path $script:ProjectRoot "$($Context.exportPath)/$object"
        $difference = [ordered]@{ name = $row.name; reason = ''; path = $(if ($object) { "$($Context.exportPath)/$object" } else { '' }); move = @(); extra = @() }
        if (-not $object -or -not (Test-Path -LiteralPath "$root.xml" -PathType Leaf)) { $difference.reason = 'no-object' }
        else {
            $help = Get-ItlHelpFolderText -Folder "$root/Ext/Help"
            if ($null -eq $help) { if ($row.current.Count) { $difference.reason = 'no-help'; $difference.move = $row.current } }
            else {
                $steps = @(Compare-ItlHelpSequence -Old @($help | ForEach-Object { Get-ItlHelpLineKey $_ } | Where-Object { $_ }) -New @($row.current | ForEach-Object { Get-ItlHelpLineKey $_ } | Where-Object { $_ }))
                $difference.move = @($steps | Where-Object { $_.op -ceq 'add' } | ForEach-Object { $_.text })
                $difference.extra = @($steps | Where-Object { $_.op -ceq 'del' } | ForEach-Object { $_.text })
                if ($difference.move.Count -or $difference.extra.Count) { $difference.reason = 'text' }
            }
        }
        if ($difference.reason) { [pscustomobject]$difference }
    }
    foreach ($object in @($Context.objects | Where-Object { $_.helpChanged -and -not $_.deleted -and $_.name -cnotin @($rows | ForEach-Object { $_.name }) })) {
        [pscustomobject][ordered]@{ name = $object.name; reason = 'no-row'; path = $object.path; move = @(); extra = @() }
    }
}

function Format-ItlTaskHelpDifference {
    param([Parameter(Mandatory)][object]$Difference)
    $quote = { param($values) (@($values | Select-Object -First 3 | ForEach-Object { "«$(if ($_.Length -gt 120) { "$($_.Substring(0, 120))…" } else { $_ })»" }) -join '; ') + $(if (@($values).Count -gt 3) { " и ещё $(@($values).Count - 3)" }) }
    switch ($Difference.reason) {
        'no-object' { return "- $($Difference.name): объекта нет в этой ветке, строка документа не сверена" }
        'no-help' { return "- $($Difference.name): справки ещё нет, перенесите её из документа. $($Difference.path)" }
        'no-row' { return "- $($Difference.name): справка изменена прямо в конфигурации, в документе её нет. Добавьте объект в черновик. $($Difference.path)" }
        default { return "- $($Difference.name):$(if ($Difference.move.Count) { " есть только в документе: $(& $quote $Difference.move)." })$(if ($Difference.extra.Count) { " есть только в справке: $(& $quote $Difference.extra)." }) $($Difference.path)" }
    }
}

function Invoke-ItlTaskHelpDraft {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    $context = Get-ItlTaskHelpContext -State $State -Binding $Binding
    $sections = [Collections.Generic.List[object]]::new()
    if ($null -ne $context.document) { foreach ($row in $context.document.rows) { $sections.Add([pscustomobject]@{ name = $row.name; title = $row.title; lines = $row.current }) } }
    $known = @($sections | ForEach-Object { $_.name })
    $without = @()
    foreach ($object in @($context.objects | Where-Object { -not $_.deleted -and $_.name -cnotin $known })) {
        $lines = Get-ItlHelpFolderText -Folder (Join-Path $script:ProjectRoot "$($object.path)/Ext/Help")
        if ($null -eq $lines) { $without += $object.name; continue }
        $first = $lines | Where-Object { $_ -clike '## *' } | Select-Object -First 1
        $sections.Add([pscustomobject]@{ name = $object.name; title = $(if ($first) { $first.Substring(3) } else { @($object.name -split '\.')[-1] }); lines = $lines })
    }
    $text = Format-ItlHelpDraft -Sections @($sections) -Heading $context.heading
    $previous = ''
    if ((Test-Path -LiteralPath $context.draft -PathType Leaf) -and (Read-Utf8Text -Path $context.draft) -cne $text) {
        $previous = Join-Path (Split-Path -Parent $context.draft) 'help.previous.md'
        Copy-Item -LiteralPath $context.draft -Destination $previous -Force
    }
    Write-Utf8TextAtomic -Path $context.draft -Value $text
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('## Черновик документа справки')
    Add-RunUserReportLine -Lines $lines -Label 'Файл' -Value $context.draft
    if ($previous) { Add-RunUserReportLine -Lines $lines -Label 'Прежний черновик сохранён' -Value $previous }
    foreach ($section in $sections) { $lines.Add("- $($section.name): $(if ($section.name -cin $known) { 'из документа Word' } else { 'из справки конфигурации' })") }
    if ($without.Count) { $lines.Add("Справки ещё нет: $($without -join ', '). Если изменение видит пользователь, добавьте раздел `"# <объект>`".") }
    $differences = @(Get-ItlTaskHelpDifferences -Context $context | Where-Object { $_.reason -cne 'no-row' })
    if ($differences.Count) { $lines.Add('Расхождения документа и справки. Нужную правку справки внесите в черновик, иначе она пропадёт:'); foreach ($item in $differences) { $lines.Add((Format-ItlTaskHelpDifference $item)) } }
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value 'удалите разделы, справка которых не меняется, внесите полный новый текст и выполните help-document'
    return $lines
}

function Invoke-ItlTaskHelpDocument {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    $context = Get-ItlTaskHelpContext -State $State -Binding $Binding
    $hasDraft = Test-Path -LiteralPath $context.draft -PathType Leaf
    if (-not $hasDraft -and $null -eq $context.document) { throw 'TASK_HELP_DRAFT_REQUIRED: there is no draft and no document yet. Run task-completion -TaskCompletionStep help-draft, edit the reported file and repeat.' }
    $changed = $false
    $left = @()
    if ($hasDraft) {
        $sections = @(Read-ItlHelpDraft -Path $context.draft)
        foreach ($section in $sections) {
            $object = Get-ItlHelpObjectPath -Name $section.name
            if (-not $object) { throw "TASK_HELP_DRAFT_INVALID: '$($section.name)' is not an object that can have help. Use a name reported by the step objects, for example Справочник.Товары or Документ.Заказ.Форма.ФормаДокумента." }
            $section.baseline = Get-ItlHelpBaselineText -Commit $context.baseCommit -ObjectPath "$($context.exportPath)/$object"
        }
        $bytes = if ($null -ne $context.document) { $context.document.bytes } else { New-ItlHelpDocument -Heading $context.heading }
        $updated = Update-ItlHelpDocument -Bytes $bytes -Sections $sections -Source $context.path
        $changed = -not [object]::ReferenceEquals($updated, $bytes) -and ($null -eq $context.document -or [Convert]::ToBase64String($updated) -cne [Convert]::ToBase64String($bytes))
        if ($changed) { Write-ItlTaskFile -Path $context.path -Bytes $updated }
        $context.document = Read-ItlHelpDocument -Bytes $updated -Source $context.path
        $left = @($context.document.rows | Where-Object { $_.name -cnotin @($sections | ForEach-Object { $_.name }) } | ForEach-Object { $_.name })
    }
    $differences = @(Get-ItlTaskHelpDifferences -Context $context)
    $open = @($differences | Where-Object { $_.reason -cne 'no-object' })
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('## Документ справки')
    Add-RunUserReportLine -Lines $lines -Label 'Файл Word' -Value "$($context.path)$(if ($hasDraft) { if ($changed) { ' (обновлён)' } else { ' (без изменений)' } })"
    foreach ($row in $context.document.rows) { if ($row.name -cnotin @($differences | ForEach-Object { $_.name })) { $lines.Add("- $($row.name): справка совпадает с документом") } }
    foreach ($item in $differences) { $lines.Add((Format-ItlTaskHelpDifference $item)) }
    if ($left.Count) { $lines.Add("В черновике нет этих строк документа, они сохранены: $($left -join ', ')") }
    Add-RunUserReportLine -Lines $lines -Label 'Дальше' -Value $(if ($open.Count) { 'перенесите текст документа в справку конфигурации, а правку, сделанную прямо в справке, внесите в черновик; затем повторите help-document' } else { 'record -TaskItem help -TaskResult done -TaskText "<что изменено>"' })
    return $lines
}

function Assert-ItlTaskHelpDocument {
    # Help is done when the document and the configuration say the same.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][Collections.IDictionary]$Binding)
    try { $context = Get-ItlTaskHelpContext -State $State -Binding $Binding } catch {
        # A branch without a 1C configuration has nothing to compare.
        if ($_.Exception.Message -clike 'TASK_OBJECTS_UNAVAILABLE:*') { return }
        throw
    }
    $open = @(Get-ItlTaskHelpDifferences -Context $context | Where-Object { $_.reason -cne 'no-object' })
    if (-not $open.Count) { return }
    Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((@('Приведите к одному тексту документ справки и справку конфигурации: help-draft, правка черновика, help-document, перенос в справку, help-document. Затем повторите record.') + @($open | ForEach-Object { Format-ItlTaskHelpDifference $_ })) -join "`n")
    throw "TASK_HELP_DOCUMENT_MISMATCH: the help document and the configuration differ in: $(@($open | ForEach-Object { $_.name }) -join ', '). Nothing was recorded. Follow requiredAction; when no user sees the change, record not-applicable with the reason."
}
