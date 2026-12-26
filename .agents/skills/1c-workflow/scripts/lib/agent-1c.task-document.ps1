# Loaded on demand. Owner of the help document of a task: one Word file that holds the full
# current help of every object the task touched, laid out as the user manual is: a table per object
# with its title, the section and the text. Changes of an existing help are marked against the help
# before the task. The content is written first and then moved into the configuration, never the
# other way round.
$script:ItlHelpWord = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
$script:ItlHelpRelations = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
$script:ItlHelpBaselineSpace = 'urn:itl:help-baseline:1'
$script:ItlHelpDocumentName = 'Справка.docx'
$script:ItlHelpDraftName = 'help.md'
$script:ItlHelpMargins = '<w:tblCellMar><w:left w:w="85" w:type="dxa"/><w:right w:w="85" w:type="dxa"/></w:tblCellMar>'

# One line of help is one paragraph: "## " section, "### " subheading, "- " and "1. " list items
# (two spaces per level), "| a | b |" table row, where "^" continues the cell above. Inside: **bold**, *italic*, [text](target).
function ConvertFrom-ItlHelpInline {
    param([AllowEmptyString()][string]$Text, [bool]$Bold = $false, [bool]$Italic = $false, [string]$Link = '')
    $pattern = '\\(?<escaped>[\\*\[\]|])|\*\*\*(?=[^\s*])(?<both>(?:\\.|[^\\*])+?)(?<=\S)\*\*\*(?!\*)|\*\*(?=[^\s*])(?<bold>(?:\\.|[^\\])+?)(?<=\S)\*\*(?!\*)|\*(?=[^\s*])(?<italic>(?:\\.|[^\\*])+?)(?<=\S)\*(?!\*)|\[(?<label>(?:\\.|[^\]\\])+)\]\((?<target>[^()\s]*)\)'
    $plain = { param($value) if ($value) { [pscustomobject]@{ text = $value; bold = $Bold; italic = $Italic; link = $Link; mark = '' } } }
    $from = 0
    foreach ($match in [regex]::Matches($Text, $pattern)) {
        & $plain $Text.Substring($from, $match.Index - $from)
        $from = $match.Index + $match.Length
        if ($match.Groups['escaped'].Success) { & $plain $match.Groups['escaped'].Value }
        elseif ($match.Groups['both'].Success) { ConvertFrom-ItlHelpInline -Text $match.Groups['both'].Value -Bold $true -Italic $true -Link $Link }
        elseif ($match.Groups['bold'].Success) { ConvertFrom-ItlHelpInline -Text $match.Groups['bold'].Value -Bold $true -Italic $Italic -Link $Link }
        elseif ($match.Groups['italic'].Success) { ConvertFrom-ItlHelpInline -Text $match.Groups['italic'].Value -Bold $Bold -Italic $true -Link $Link }
        else { ConvertFrom-ItlHelpInline -Text $match.Groups['label'].Value -Bold $Bold -Italic $Italic -Link $match.Groups['target'].Value }
    }
    & $plain $Text.Substring($from)
}

function ConvertTo-ItlHelpInline {
    # The only spelling of a formatted text, so equal texts are equal strings.
    param([AllowEmptyCollection()][AllowNull()][object[]]$Runs = @(), [switch]$NoBold)
    $around = @{ '' = ''; b = '**'; i = '*'; bi = '***' }
    $parts = [Collections.Generic.List[object]]::new()
    $space = $true
    foreach ($run in $Runs) {
        if ($null -eq $run) { continue }
        foreach ($piece in [regex]::Matches(([string]$run.text -replace '\s+', ' '), '^ | $|[^ ](?:.*[^ ])?')) {
            if ($piece.Value -ceq ' ') { if (-not $space) { $parts.Add([pscustomobject]@{ text = ' '; style = '' }); $space = $true }; continue }
            $style = "$(if ($run.bold -and -not $NoBold) { 'b' })$(if ($run.italic) { 'i' })|$($run.link)"
            $last = if ($parts.Count) { $parts[$parts.Count - 1] } else { $null }
            $before = if ($parts.Count -gt 1) { $parts[$parts.Count - 2] } else { $null }
            if ($null -ne $last -and $last.style -ceq $style) { $last.text += $piece.Value }
            elseif ($null -ne $before -and $last.text -ceq ' ' -and -not $last.style -and $before.style -ceq $style) { $before.text += " $($piece.Value)"; $parts.RemoveAt($parts.Count - 1) }
            else { $parts.Add([pscustomobject]@{ text = $piece.Value; style = $style }) }
            $space = $false
        }
    }
    for ($p = 1; $p -lt $parts.Count; $p++) {
        # Different marks cannot touch: the slant gives way to the weight.
        $marks = @($parts[$p - 1], $parts[$p] | ForEach-Object { $_.style.Split('|')[0] })
        if ($marks[0] -and $marks[1] -and $marks[0] -cne $marks[1]) { foreach ($part in $parts[$p - 1], $parts[$p]) { $part.style = $part.style -creplace '^(b?)i\|', '$1|' } }
    }
    # One pair of marks covers everything of the same weight, links included.
    $text = ''; $open = ''
    for ($p = 0; $p -lt $parts.Count; $p++) {
        $part = $parts[$p]
        $value = [regex]::Replace($part.text, '\\(?=[\\*\[\]|]|$)|[*|]|\[(?=[^\]]*\]\()', '\$0')
        $marks, $link = "$($part.style)|".Split('|')[0, 1]
        if (-not $part.style -and $open -and $p + 1 -lt $parts.Count -and $parts[$p + 1].style.Split('|')[0] -ceq $open) { $marks = $open }
        if ($link) { $value = "[$value]($link)" }
        if ($marks -cne $open) { $text += $around[$open] + $around[$marks]; $open = $marks }
        $text += $value
    }
    $text += $around[$open]
    return $text.Trim()
}

function Split-ItlHelpLine {
    param([AllowEmptyString()][string]$Line)
    if ($Line -cmatch '^\|(?<cells>.*)\|$') { return [pscustomobject]@{ prefix = '|'; cells = @([regex]::Split($Matches.cells, '(?<!\\)\|') | ForEach-Object { $_.Trim() }) } }
    if ($Line -cmatch '^(?<prefix>#{2,3} |(?:  ){0,2}(?:-|1\.) )(?<body>.*)$') { return [pscustomobject]@{ prefix = $Matches.prefix; cells = @($Matches.body) } }
    return [pscustomobject]@{ prefix = ''; cells = @($Line) }
}

function Format-ItlHelpLine {
    # '' when there is no text. A paragraph that is bold as a whole is a subheading.
    param([AllowEmptyString()][string]$Prefix, [AllowEmptyCollection()][AllowNull()][object[]]$Cells = @())
    if ($Prefix -ceq '|') {
        $texts = @($Cells | ForEach-Object { ConvertTo-ItlHelpInline $_.runs })
        if (-not (-join $texts)) { return '' }
        return "| $($texts -join ' | ') |"
    }
    $runs = @(if ($Cells.Count) { $Cells[0].runs })
    if (-not $Prefix -and $runs.Count) {
        $first = $runs | Where-Object { $_.text.Trim() } | Select-Object -First 1
        # A typed marker is a list item too.
        if ($null -ne $first -and $first.text -cmatch '^\s*(?:(?<bullet>[-•·–])|\d{1,2}[.)])(?:\s+|$)') { $Prefix = if ($Matches['bullet']) { '- ' } else { '1. ' }; $first.text = $first.text.Substring($Matches[0].Length) }
        elseif (-not @($runs | Where-Object { $_.text.Trim() -and -not $_.bold }).Count) { $Prefix = '### ' }
    }
    $text = ConvertTo-ItlHelpInline $runs -NoBold:($Prefix -clike '#*')
    return $(if ($text) { "$Prefix$text" } else { '' })
}

function ConvertTo-ItlHelpLine {
    # One line of the draft in the canonical spelling.
    param([AllowEmptyString()][string]$Raw)
    $line = $Raw.TrimEnd()
    if ($line -cmatch '^\s*\|(?<cells>.*)\|$') {
        if ($Matches.cells -cmatch '^[\s|:-]*-[\s|:-]*$') { return '' }
        return Format-ItlHelpLine '|' @([regex]::Split($Matches.cells, '(?<!\\)\|') | ForEach-Object { [pscustomobject]@{ runs = @(ConvertFrom-ItlHelpInline $_.Trim()) } })
    }
    $null = $line -cmatch '^(?<indent>\s*)(?:(?<heading>#{2,6})\s+|(?<number>\d{1,2}[.)])\s+|(?<bullet>[-*•·–])\s+)?(?<body>.*)$'
    $body = $Matches.body
    $level = '  ' * [Math]::Min(2, [int][Math]::Floor($Matches.indent.Replace("`t", '  ').Length / 2))
    $prefix = if ($Matches['heading']) { if ($Matches.heading.Length -eq 2) { '## ' } else { '### ' } } elseif ($Matches['number']) { "${level}1. " } elseif ($Matches['bullet']) { "$level- " } else { '' }
    return Format-ItlHelpLine $prefix @([pscustomobject]@{ runs = @(ConvertFrom-ItlHelpInline $body) })
}

function Get-ItlHelpPlainText {
    param([AllowEmptyString()][string]$Line)
    return (@((Split-ItlHelpLine $Line).cells | Where-Object { $_ -cne '^' } | ForEach-Object { -join @(ConvertFrom-ItlHelpInline $_ | ForEach-Object { $_.text }) }) -join ' ')
}

function ConvertFrom-ItlHelpHtml {
    # Lines of the configuration help; the title comes first as "# ".
    param([AllowEmptyString()][AllowNull()][string]$Html)
    $text = [regex]::Replace([string]$Html, '(?is)<!--.*?-->|<(script|style|head)\b.*?</\1\s*>', ' ')
    $lines = [Collections.Generic.List[string]]::new()
    $s = @{ prefix = ''; runs = [Collections.Generic.List[object]]::new(); bold = 0; italic = 0; link = ''; title = $false; cells = $null; spans = @{}; span = 0 }
    $lists = [Collections.Generic.Stack[string]]::new()
    $rows = [Collections.Generic.Stack[object]]::new()
    $flush = {
        $line = Format-ItlHelpLine $s.prefix @([pscustomobject]@{ runs = $s.runs.ToArray() })
        $s.runs.Clear()
        # The text of an item may sit in its own paragraph.
        if ($line) { $lines.Add($line); $s.prefix = '' } elseif ($s.prefix -clike '#*') { $s.prefix = '' }
    }
    $cell = { if ($null -ne $s.cells) { $s.spans[$s.cells.Count] = $s.span; $s.span = 0; $s.cells.Add([pscustomobject]@{ runs = $s.runs.ToArray() }); $s.runs.Clear() } }
    $above = { while ($s.spans.ContainsKey($s.cells.Count) -and $s.spans[$s.cells.Count] -gt 0) { $s.spans[$s.cells.Count]--; $s.cells.Add([pscustomobject]@{ runs = @([pscustomobject]@{ text = '^'; bold = $false; italic = $false; link = ''; mark = '' }) }) } }
    foreach ($token in [regex]::Matches($text, '<(?<close>/?)(?<tag>[A-Za-z][\w:]*)(?<rest>[^>]*)>|<[^>]*>|[^<]+')) {
        $tag = $token.Groups['tag'].Value.ToLowerInvariant()
        if (-not $tag) {
            if ($token.Value[0] -cne '<') { $s.runs.Add([pscustomobject]@{ text = [Net.WebUtility]::HtmlDecode($token.Value); bold = $s.bold -gt 0; italic = $s.italic -gt 0; link = $s.link; mark = '' }) }
            continue
        }
        $close = $token.Groups['close'].Value -ceq '/'
        $inCell = $null -ne $s.cells
        if ($tag -cin @('b', 'strong')) { $s.bold = [Math]::Max(0, $s.bold + $(if ($close) { -1 } else { 1 })) }
        elseif ($tag -cin @('i', 'em')) { $s.italic = [Math]::Max(0, $s.italic + $(if ($close) { -1 } else { 1 })) }
        elseif ($tag -ceq 'a') { $s.link = if (-not $close -and $token.Groups['rest'].Value -match 'href\s*=\s*["'']?(?<href>[^"''\s>]+)') { Format-ItlHelpLink ([Net.WebUtility]::HtmlDecode($Matches.href)) } else { '' } }
        elseif ($tag -ceq 'table') {
            if ($close) { if ($rows.Count) { $s.cells, $s.spans = $rows.Pop() } }
            else { . $flush; $rows.Push(@($s.cells, $s.spans)); $s.cells = $null; $s.spans = @{} }
        }
        elseif ($tag -ceq 'tr') {
            if ($inCell) {
                if (-join @($s.runs | ForEach-Object { $_.text.Trim() })) { & $cell }
                & $above
                $line = Format-ItlHelpLine '|' $s.cells.ToArray()
                if ($line) { $lines.Add($line) }
            } else { . $flush }
            $s.cells = if ($close) { $null } else { , [Collections.Generic.List[object]]::new() }
        }
        elseif ($tag -cin @('td', 'th')) { if ($close) { & $cell } else { $s.runs.Clear(); if ($inCell) { & $above }; $s.span = if ($token.Groups['rest'].Value -match 'rowspan\s*=\s*["'']?(?<rows>\d{1,3})') { [int]$Matches.rows - 1 } else { 0 } }; if ($tag -ceq 'th') { $s.bold = if ($close) { 0 } else { 1 } } }
        elseif ($inCell) { if ($tag -cin @('p', 'div', 'br', 'li', 'ul', 'ol', 'menu')) { $s.runs.Add([pscustomobject]@{ text = ' '; bold = $false; italic = $false; link = ''; mark = '' }) } }
        elseif ($tag -cmatch '^h[1-6]$') {
            . $flush
            if ($close) { continue }
            $s.prefix = if ($tag -ceq 'h1' -and -not $s.title) { '# ' } elseif ($tag -cin @('h1', 'h2')) { '## ' } else { '### ' }
            if ($tag -ceq 'h1') { $s.title = $true }
        }
        elseif ($tag -cin @('ul', 'ol', 'menu', 'dir')) { . $flush; $s.prefix = ''; if (-not $close) { $lists.Push($tag) } elseif ($lists.Count) { [void]$lists.Pop() } }
        elseif ($tag -ceq 'li') {
            . $flush
            $s.prefix = if ($close) { '' } else { "$('  ' * [Math]::Min(2, [Math]::Max(0, $lists.Count - 1)))$(if ($lists.Count -and $lists.Peek() -ceq 'ol') { '1. ' } else { '- ' })" }
        }
        elseif ($tag -cin @('p', 'div', 'br', 'hr', 'dl', 'dt', 'dd', 'pre', 'blockquote', 'body', 'html', 'address')) { . $flush }
    }
    . $flush
    return $lines.ToArray()
}

function Format-ItlHelpLink {
    # Word makes a relative help link absolute when it saves the file.
    param([AllowEmptyString()][AllowNull()][string]$Target)
    $value = [Uri]::UnescapeDataString([string]$Target)
    if ($value -cmatch '(?<help>[A-Za-z]+\.[^/\\]+(?:[/\\][A-Za-z]+\.[^/\\]+)*[/\\]Help(?:#.*)?)$') { $value = $Matches.help.Replace('\', '/') }
    return ($value -replace '[\s()]', '')
}

function Split-ItlHelpTitle {
    param([AllowEmptyCollection()][AllowNull()][string[]]$Lines = @())
    $title = $Lines | Where-Object { $_ -clike '# *' } | Select-Object -First 1
    return [pscustomobject]@{ title = $(if ($title) { Get-ItlHelpPlainText $title.Substring(2) } else { '' }); lines = [string[]]@($Lines | Where-Object { $_ -and $_ -cnotlike '# *' }) }
}

function Get-ItlHelpLineKey {
    # What must be equal in Word and in the configuration: words, not marks or typography.
    param([AllowEmptyString()][string]$Line)
    $key = ((Get-ItlHelpPlainText $Line) -replace '[«»“”„‟]', '"') -replace '[‐-―−]', '-'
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

function Split-ItlHelpWords {
    param([AllowEmptyString()][string]$Text)
    foreach ($run in @(ConvertFrom-ItlHelpInline $Text)) {
        foreach ($word in [regex]::Matches($run.text, '\s+|\w+|[^\w\s]')) { [pscustomobject]@{ text = $word.Value; bold = $run.bold; italic = $run.italic; link = $run.link; mark = '' } }
    }
}

function Join-ItlHelpWords {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Words = @())
    $runs = [Collections.Generic.List[object]]::new()
    foreach ($word in $Words) {
        if ($null -eq $word) { continue }
        $last = if ($runs.Count) { $runs[$runs.Count - 1] } else { $null }
        if ($null -ne $last -and $last.mark -ceq $word.mark -and $last.bold -eq $word.bold -and $last.italic -eq $word.italic -and $last.link -ceq $word.link) { $last.text += $word.text }
        else { $runs.Add([pscustomobject]@{ text = $word.text; bold = $word.bold; italic = $word.italic; link = $word.link; mark = $word.mark }) }
    }
    return $runs.ToArray()
}

function Merge-ItlHelpLines {
    # Paragraphs of the document: the text before the task, the current text and marked runs.
    # A help that did not exist before is new as a whole and has nothing to mark.
    param([AllowEmptyCollection()][AllowNull()][string[]]$Baseline = @(), [AllowEmptyCollection()][AllowNull()][string[]]$Current = @())
    $Baseline = @($Baseline | Where-Object { $_ }); $Current = @($Current | Where-Object { $_ })
    $isNew = -not $Baseline.Count
    $removed = [Collections.Generic.List[string]]::new()
    $added = [Collections.Generic.List[string]]::new()
    $whole = { param($old, $new, $mark)
        $parts = Split-ItlHelpLine $(if ($mark -ceq 'del') { $old } else { $new })
        [pscustomobject]@{ prefix = $parts.prefix; baseline = $old; current = $new; cells = @(foreach ($text in $parts.cells) { [pscustomobject]@{ runs = @(ConvertFrom-ItlHelpInline $text | ForEach-Object { $_.mark = $mark; $_ }) } }) } }
    $pair = { param($old, $new, $share)
        $left = Split-ItlHelpLine $old; $right = Split-ItlHelpLine $new
        if ($left.cells.Count -ne $right.cells.Count -or ($left.prefix -ceq '## ') -ne ($right.prefix -ceq '## ')) { return }
        $common = 0; $longest = [Math]::Max((Get-ItlHelpPlainText $old).Length, (Get-ItlHelpPlainText $new).Length)
        $cells = for ($c = 0; $c -lt $right.cells.Count; $c++) {
            $before = @(Split-ItlHelpWords $left.cells[$c]); $after = @(Split-ItlHelpWords $right.cells[$c])
            $o = 0; $n = 0
            $words = foreach ($step in @(Compare-ItlHelpSequence -Old @($before | ForEach-Object { $_.text }) -New @($after | ForEach-Object { $_.text }))) {
                if ($step.op -ceq 'del') { $word = $before[$o]; $o++; $word.mark = 'del'; $word; continue }
                $word = $after[$n]; $n++
                if ($step.op -ceq 'same') { $o++; $common += $word.text.Trim().Length } else { $word.mark = 'add' }
                $word
            }
            [pscustomobject]@{ runs = @(Join-ItlHelpWords $words) }
        }
        # A table row with the same first cell is the same row.
        if ($common -ge $longest * $share -or ($right.cells.Count -gt 1 -and $left.cells[0] -ceq $right.cells[0])) { [pscustomobject]@{ prefix = $right.prefix; baseline = $old; current = $new; cells = @($cells) } }
    }
    $flush = {
        $next = 0
        foreach ($old in $removed) {
            # The changed line is the nearest similar one; lines may have been inserted before it.
            $joined = $null
            for ($k = $next; $k -lt [Math]::Min($added.Count, $next + 8) -and $null -eq $joined; $k++) { $joined = & $pair $old $added[$k] $(if ($k -eq $next) { 0.3 } else { 0.5 }) }
            if ($null -eq $joined) { & $whole $old '' 'del'; continue }
            for (; $next -lt $k - 1; $next++) { & $whole '' $added[$next] 'add' }
            $joined; $next = $k
        }
        for (; $next -lt $added.Count; $next++) { & $whole '' $added[$next] $(if ($isNew) { '' } else { 'add' }) }
        $removed.Clear(); $added.Clear()
    }
    $o = 0; $n = 0
    foreach ($step in @(Compare-ItlHelpSequence -Old @($Baseline | ForEach-Object { Get-ItlHelpLineKey $_ }) -New @($Current | ForEach-Object { Get-ItlHelpLineKey $_ }))) {
        if ($step.op -ceq 'del') { $removed.Add($Baseline[$o]); $o++ }
        elseif ($step.op -ceq 'add') { $added.Add($Current[$n]); $n++ }
        else { . $flush; & $whole $Baseline[$o] $Current[$n] ''; $o++; $n++ }
    }
    . $flush
}

function ConvertTo-ItlHelpXmlText { param([AllowEmptyString()][string]$Text) return [Security.SecurityElement]::Escape(($Text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')) }

function ConvertTo-ItlHelpRuns {
    # Links collects the targets the package has to declare.
    param([AllowEmptyCollection()][AllowNull()][object[]]$Runs = @(), [switch]$Bold, [Collections.IDictionary]$Links = @{})
    $first = $true
    $xml = foreach ($run in $Runs) {
        if ($null -eq $run) { continue }
        $isBold = $Bold -or $run.bold
        $alert = $first -and $isBold -and $run.text -cmatch '^\s*(?:Важно|Внимание)\s*[!:]'
        if ($run.text.Trim()) { $first = $false }
        $format = "$(if ($isBold) { '<w:b/>' })$(if ($run.italic) { '<w:i/>' })$(if ($run.mark -ceq 'del') { '<w:strike/>' })$(if ($run.link) { '<w:color w:val="0000FF"/>' } elseif ($alert) { '<w:color w:val="FF0000"/>' })$(if ($run.mark -ceq 'add') { '<w:highlight w:val="yellow"/>' })$(if ($run.link) { '<w:u w:val="single"/>' })"
        $text = "<w:r>$(if ($format) { "<w:rPr>$format</w:rPr>" })<w:t xml:space=`"preserve`">$(ConvertTo-ItlHelpXmlText $run.text)</w:t></w:r>"
        if (-not $run.link) { $text; continue }
        $id = "rIdHelp$(Get-ItlTaskHash $run.link 12)"
        $Links[$id] = $run.link
        "<w:hyperlink r:id=`"$id`" w:history=`"1`">$text</w:hyperlink>"
    }
    return (-join @($xml))
}

function ConvertTo-ItlHelpParagraph {
    param([Parameter(Mandatory)][object]$Item, [Collections.IDictionary]$Links = @{}, [int]$BulletId = 1)
    $format = if ($Item.prefix -ceq '### ') { '<w:keepNext/><w:spacing w:before="80"/>' }
        elseif ($Item.prefix -cmatch '^(?<indent> *)(?<kind>-|1\.) $') { "<w:numPr><w:ilvl w:val=`"$($Matches.indent.Length / 2)`"/><w:numId w:val=`"$(if ($Matches.kind -ceq '-') { $BulletId } else { 0 })`"/></w:numPr><w:spacing w:after=`"40`"/>" }
    return "<w:p>$(if ($format) { "<w:pPr>$format</w:pPr>" })$(ConvertTo-ItlHelpRuns $Item.cells[0].runs -Bold:($Item.prefix -ceq '### ') -Links $Links)</w:p>"
}

function Get-ItlHelpBorders { return (-join (@('top', 'left', 'bottom', 'right', 'insideH', 'insideV') | ForEach-Object { "<w:$_ w:val=`"single`" w:sz=`"4`" w:space=`"0`" w:color=`"auto`"/>" })) }

function ConvertTo-ItlHelpInnerTable {
    # A table inside the text; a short row spans the rest, as a group heading does.
    param([Parameter(Mandatory)][object[]]$Items, [Parameter(Mandatory)][int]$Width, [Collections.IDictionary]$Links = @{})
    $columns = [int]($Items | ForEach-Object { $_.cells.Count } | Measure-Object -Maximum).Maximum
    $size = [int][Math]::Floor($Width / $columns)
    $continues = { param($row, $column) $row -lt $Items.Count -and $column -lt $Items[$row].cells.Count -and (-join @($Items[$row].cells[$column].runs | ForEach-Object { $_.text })) -ceq '^' }
    $rows = for ($r = 0; $r -lt $Items.Count; $r++) {
        $item = $Items[$r]
        $cells = for ($c = 0; $c -lt $item.cells.Count; $c++) {
            $span = if ($c -eq $item.cells.Count - 1) { $columns - $c } else { 1 }
            $spanXml = if ($span -gt 1) { "<w:gridSpan w:val=`"$span`"/>" } else { '' }
            $joined = & $continues $r $c
            $spanXml += $(if ($joined) { '<w:vMerge/>' } elseif (& $continues ($r + 1) $c) { '<w:vMerge w:val="restart"/>' })
            "<w:tc><w:tcPr><w:tcW w:w=`"$($size * $span)`" w:type=`"dxa`"/>$spanXml<w:vAlign w:val=`"center`"/></w:tcPr><w:p><w:pPr><w:spacing w:after=`"0`"/></w:pPr>$(if (-not $joined) { ConvertTo-ItlHelpRuns $item.cells[$c].runs -Links $Links })</w:p></w:tc>"
        }
        "<w:tr><w:trPr><w:cantSplit/></w:trPr>$(-join $cells)</w:tr>"
    }
    $grid = "<w:gridCol w:w=`"$size`"/>" * $columns
    return "<w:tbl><w:tblPr><w:tblW w:w=`"$($size * $columns)`" w:type=`"dxa`"/><w:tblBorders>$(Get-ItlHelpBorders)</w:tblBorders><w:tblLayout w:type=`"autofit`"/>$script:ItlHelpMargins</w:tblPr><w:tblGrid>$grid</w:tblGrid>$(-join $rows)</w:tbl>"
}

function Get-ItlHelpNumberingXml {
    $level = { param($index, $format, $text) "<w:lvl w:ilvl=`"$index`"><w:start w:val=`"1`"/><w:numFmt w:val=`"$format`"/><w:lvlText w:val=`"$text`"/><w:lvlJc w:val=`"left`"/><w:pPr><w:ind w:left=`"$(454 + 340 * $index)`" w:hanging=`"284`"/></w:pPr></w:lvl>" }
    $bullets = -join @(0..2 | ForEach-Object { & $level $_ 'bullet' $(if ($_ -eq 1) { '–' } else { '•' }) })
    $numbers = -join @(0..2 | ForEach-Object { & $level $_ 'decimal' "%$($_ + 1)." })
    return "<?xml version=`"1.0`" encoding=`"UTF-8`" standalone=`"yes`"?><w:numbering xmlns:w=`"$script:ItlHelpWord`"><w:abstractNum w:abstractNumId=`"1`"><w:multiLevelType w:val=`"hybridMultilevel`"/>$bullets</w:abstractNum><w:abstractNum w:abstractNumId=`"2`"><w:multiLevelType w:val=`"hybridMultilevel`"/>$numbers</w:abstractNum><w:num w:numId=`"1`"><w:abstractNumId w:val=`"1`"/></w:num><w:num w:numId=`"2`"><w:abstractNumId w:val=`"2`"/></w:num></w:numbering>"
}

function New-ItlHelpDocumentParts {
    param([switch]$Wide)
    $xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    $main = 'application/vnd.openxmlformats-officedocument.wordprocessingml'
    $overrides = -join @(@('document', 'document.main'), @('styles', 'styles'), @('numbering', 'numbering'), @('settings', 'settings') | ForEach-Object { "<Override PartName=`"/word/$($_[0]).xml`" ContentType=`"$main.$($_[1])+xml`"/>" })
    $page = if ($Wide) { '<w:pgSz w:w="16838" w:h="11906" w:orient="landscape"/>' } else { '<w:pgSz w:w="11906" w:h="16838"/>' }
    return [ordered]@{
        '[Content_Types].xml' = "$xml<Types xmlns=`"http://schemas.openxmlformats.org/package/2006/content-types`"><Default Extension=`"rels`" ContentType=`"application/vnd.openxmlformats-package.relationships+xml`"/><Default Extension=`"xml`" ContentType=`"application/xml`"/>$overrides</Types>"
        '_rels/.rels' = "$xml<Relationships xmlns=`"http://schemas.openxmlformats.org/package/2006/relationships`"><Relationship Id=`"rId1`" Type=`"$script:ItlHelpRelations/officeDocument`" Target=`"word/document.xml`"/></Relationships>"
        'word/_rels/document.xml.rels' = "$xml<Relationships xmlns=`"http://schemas.openxmlformats.org/package/2006/relationships`"><Relationship Id=`"rId1`" Type=`"$script:ItlHelpRelations/styles`" Target=`"styles.xml`"/><Relationship Id=`"rId2`" Type=`"$script:ItlHelpRelations/customXml`" Target=`"../customXml/item1.xml`"/><Relationship Id=`"rId3`" Type=`"$script:ItlHelpRelations/numbering`" Target=`"numbering.xml`"/><Relationship Id=`"rId4`" Type=`"$script:ItlHelpRelations/settings`" Target=`"settings.xml`"/></Relationships>"
        'word/styles.xml' = "$xml<w:styles xmlns:w=`"$script:ItlHelpWord`"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=`"Calibri`" w:hAnsi=`"Calibri`" w:cs=`"Calibri`"/><w:sz w:val=`"22`"/><w:szCs w:val=`"22`"/><w:lang w:val=`"ru-RU`"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after=`"80`"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type=`"paragraph`" w:default=`"1`" w:styleId=`"Normal`"><w:name w:val=`"Normal`"/></w:style></w:styles>"
        'word/numbering.xml' = (Get-ItlHelpNumberingXml)
        'word/settings.xml' = "$xml<w:settings xmlns:w=`"$script:ItlHelpWord`"><w:compat><w:compatSetting w:name=`"compatibilityMode`" w:uri=`"http://schemas.microsoft.com/office/word`" w:val=`"15`"/></w:compat></w:settings>"
        'word/document.xml' = "$xml<w:document xmlns:w=`"$script:ItlHelpWord`" xmlns:r=`"$script:ItlHelpRelations`"><w:body><w:sectPr>$page<w:pgMar w:top=`"567`" w:right=`"567`" w:bottom=`"567`" w:left=`"567`" w:header=`"283`" w:footer=`"283`" w:gutter=`"0`"/></w:sectPr></w:body></w:document>"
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
    param([Parameter(Mandatory)][Xml.XmlElement]$Element, [Parameter(Mandatory)][object]$Document)
    $names = $Document.names
    $runs = foreach ($run in @($Element.SelectNodes('.//w:r[not(ancestor::w:del) and not(ancestor::w:moveFrom)]', $names))) {
        $text = -join @($run.SelectNodes('w:t|w:tab|w:br|w:noBreakHyphen', $names) | ForEach-Object { if ($_.LocalName -ceq 't') { $_.InnerText } elseif ($_.LocalName -ceq 'noBreakHyphen') { '-' } else { ' ' } })
        if (-not $text) { continue }
        $style = $run.SelectSingleNode('w:rPr/w:rStyle/@w:val', $names)
        $on = { param($name) $node = $run.SelectSingleNode("w:rPr/w:$name", $names)
            if ($null -ne $node) { $node.GetAttribute('val', $script:ItlHelpWord) -cnotin @('0', 'false', 'off', 'none') } else { $null -ne $style -and $Document.styles.ContainsKey("$($style.Value)/$name") } }
        $shade = $run.SelectSingleNode('w:rPr/w:shd', $names)
        $isAdded = (& $on 'highlight') -or ($null -ne $shade -and $shade.GetAttribute('fill', $script:ItlHelpWord) -ieq 'FFFF00')
        $isRemoved = (& $on 'strike') -or (& $on 'dstrike')
        $link = $run.SelectSingleNode('ancestor::w:hyperlink[1]', $names)
        $target = if ($null -ne $link) { $id = $link.GetAttribute('id', $script:ItlHelpRelations); if ($id -and $Document.links.ContainsKey($id)) { Format-ItlHelpLink $Document.links[$id] } } else { '' }
        [pscustomobject]@{ text = $text; bold = (& $on 'b'); italic = (& $on 'i'); link = [string]$target; mark = $(if ($isRemoved) { 'del' } elseif ($isAdded) { 'add' } else { '' }) }
    }
    $prefix = ''
    $number = $Element.SelectSingleNode('w:pPr/w:numPr/w:numId/@w:val', $names)
    if ($null -ne $number -and $number.Value -cne '0') {
        $level = $Element.SelectSingleNode('w:pPr/w:numPr/w:ilvl/@w:val', $names)
        $level = if ($null -ne $level) { [int]$level.Value } else { 0 }
        $prefix = "$('  ' * [Math]::Min(2, $level))$(if ($Document.numbers["$($number.Value)/$level"] -cin @($null, 'bullet', 'none')) { '- ' } else { '1. ' })"
    }
    $sides = foreach ($other in 'add', 'del') { Format-ItlHelpLine $prefix @([pscustomobject]@{ runs = @($runs | Where-Object { $null -ne $_ -and $_.mark -cne $other } | ForEach-Object { $_.PSObject.Copy() }) }) }
    return [pscustomobject]@{ element = $Element; baseline = $sides[0]; current = $sides[1]; runs = @($runs); opaque = ($null -ne $Element.SelectSingleNode('.//w:drawing|.//w:pict|.//w:object', $names)) }
}

function Read-ItlHelpCell {
    # Blocks of a cell: a paragraph, or an inner table with one line per row.
    param([Parameter(Mandatory)][Xml.XmlElement]$Cell, [Parameter(Mandatory)][object]$Document)
    foreach ($node in @($Cell.ChildNodes)) {
        if ($node.LocalName -ceq 'tcPr') { continue }
        $block = [pscustomobject]@{ element = $node; baseline = [string[]]@(); current = [string[]]@(); opaque = $true }
        if ($node.LocalName -ceq 'p') {
            $paragraph = Read-ItlHelpParagraph -Element $node -Document $Document
            $block.baseline = [string[]]@($paragraph.baseline | Where-Object { $_ }); $block.current = [string[]]@($paragraph.current | Where-Object { $_ }); $block.opaque = $paragraph.opaque
        } elseif ($node.LocalName -ceq 'tbl') {
            $rows = @(foreach ($row in @($node.SelectNodes('w:tr', $Document.names))) {
                $cells = @(foreach ($inner in @($row.SelectNodes('w:tc', $Document.names))) {
                    $merge = $inner.SelectSingleNode('w:tcPr/w:vMerge', $Document.names)
                    if ($null -ne $merge -and $merge.GetAttribute('val', $script:ItlHelpWord) -cne 'restart') { [pscustomobject]@{ runs = @([pscustomobject]@{ text = '^'; bold = $false; italic = $false; link = ''; mark = '' }) }; continue }
                    [pscustomobject]@{ runs = @(foreach ($part in @($inner.SelectNodes('.//w:p', $Document.names))) { (Read-ItlHelpParagraph -Element $part -Document $Document).runs; [pscustomobject]@{ text = ' '; bold = $false; italic = $false; link = ''; mark = '' } }) } })
                $side = { param($other) Format-ItlHelpLine '|' @($cells | ForEach-Object { [pscustomobject]@{ runs = @($_.runs | Where-Object { $null -ne $_ -and $_.mark -cne $other }) } }) }
                [pscustomobject]@{ baseline = (& $side 'add'); current = (& $side 'del') }
            })
            $block.baseline = [string[]]@($rows | ForEach-Object { $_.baseline } | Where-Object { $_ }); $block.current = [string[]]@($rows | ForEach-Object { $_.current } | Where-Object { $_ }); $block.opaque = $false
        }
        $block
    }
}

function Read-ItlHelpDocument {
    # Help tables, whoever saved the file last: this helper or a person in Word. The object is
    # named in the description of its table, which Word keeps and the manual does not show.
    param([Parameter(Mandatory)][byte[]]$Bytes, [string]$Source = $script:ItlHelpDocumentName)
    Add-Type -AssemblyName System.IO.Compression
    $parts = [ordered]@{}
    $document = [pscustomobject]@{ xml = $null; names = $null; objects = @(); baselinePart = ''; bytes = $Bytes; parts = $parts; links = @{}; numbers = @{}; styles = @{} }
    try {
        $zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($Bytes, $false), [IO.Compression.ZipArchiveMode]::Read)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName -cnotin @('word/document.xml', 'word/_rels/document.xml.rels', 'word/numbering.xml', 'word/styles.xml', '[Content_Types].xml') -and $entry.FullName -cnotmatch '^customXml/[^/]+\.xml$') { continue }
                $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::UTF8)
                try { $parts[$entry.FullName] = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }
        } finally { $zip.Dispose() }
        $document.xml = ConvertTo-ItlHelpXml $parts['word/document.xml']
        $names = $document.names = [Xml.XmlNamespaceManager]::new($document.xml.NameTable)
        $names.AddNamespace('w', $script:ItlHelpWord)
        if ($parts.Contains('word/_rels/document.xml.rels')) { foreach ($relation in @((ConvertTo-ItlHelpXml $parts['word/_rels/document.xml.rels']).DocumentElement.ChildNodes | Where-Object { $_.LocalName -ceq 'Relationship' })) { if ($relation.GetAttribute('Type') -clike '*/hyperlink') { $document.links[$relation.GetAttribute('Id')] = $relation.GetAttribute('Target') } } }
        if ($parts.Contains('word/numbering.xml')) {
            $numbering = ConvertTo-ItlHelpXml $parts['word/numbering.xml']
            $space = [Xml.XmlNamespaceManager]::new($numbering.NameTable); $space.AddNamespace('w', $script:ItlHelpWord)
            foreach ($number in @($numbering.SelectNodes('/w:numbering/w:num', $space))) {
                foreach ($level in @($numbering.SelectNodes("/w:numbering/w:abstractNum[@w:abstractNumId='$($number.SelectSingleNode('w:abstractNumId/@w:val', $space).Value)']/w:lvl", $space))) {
                    $format = $level.SelectSingleNode('w:numFmt/@w:val', $space)
                    if ($null -ne $format) { $document.numbers["$($number.GetAttribute('numId', $script:ItlHelpWord))/$($level.GetAttribute('ilvl', $script:ItlHelpWord))"] = $format.Value }
                }
            }
        }
        if ($parts.Contains('word/styles.xml')) {
            $styles = ConvertTo-ItlHelpXml $parts['word/styles.xml']
            $space = [Xml.XmlNamespaceManager]::new($styles.NameTable); $space.AddNamespace('w', $script:ItlHelpWord)
            foreach ($name in 'b', 'i') { foreach ($style in @($styles.SelectNodes("/w:styles/w:style[@w:type='character' and w:rPr/w:${name}[not(@w:val='0' or @w:val='false')]]", $space))) { $document.styles["$($style.GetAttribute('styleId', $script:ItlHelpWord))/$name"] = $true } }
        }
    } catch { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' is not a readable Word document. Nothing was changed. Save it again as .docx or take the previous revision from the issue, then repeat. $($_.Exception.Message)" }
    $document.baselinePart = [string]($parts.Keys | Where-Object { $_ -clike 'customXml/*' -and $parts[$_] -cmatch "<(?:\w+:)?baseline\b[^>]*$([regex]::Escape($script:ItlHelpBaselineSpace))" } | Select-Object -First 1)
    $saved = @{}
    if ($document.baselinePart) {
        foreach ($object in @((ConvertTo-ItlHelpXml $parts[$document.baselinePart]).DocumentElement.ChildNodes | Where-Object { $_.LocalName -ceq 'object' })) {
            $saved[$object.GetAttribute('name')] = @($object.ChildNodes | Where-Object { $_.LocalName -ceq 'line' } | ForEach-Object { $_.InnerText })
        }
    }
    $unnamed = @()
    $document.objects = @(foreach ($table in @($document.xml.SelectNodes('/w:document/w:body/w:tbl', $names))) {
        $rows = @(foreach ($row in @($table.SelectNodes('w:tr', $names))) {
            $cells = @($row.SelectNodes('w:tc', $names))
            if ($cells.Count -ne 3) { continue }
            $heads = @($cells[1].SelectNodes('w:p', $names) | ForEach-Object { Read-ItlHelpParagraph -Element $_ -Document $document })
            $head = foreach ($other in 'add', 'del') { $line = Format-ItlHelpLine '## ' @([pscustomobject]@{ runs = @($heads | ForEach-Object { $_.runs; [pscustomobject]@{ text = ' '; bold = $false; italic = $false; link = ''; mark = '' } } | Where-Object { $null -ne $_ -and $_.mark -cne $other }) }); $line }
            [pscustomobject]@{ element = $row; cells = $cells; baseline = $head[0]; current = $head[1]; blocks = @(Read-ItlHelpCell -Cell $cells[2] -Document $document) }
        })
        if (-not $rows.Count) { continue }
        $title = (@($rows | ForEach-Object { $_.cells[0].SelectNodes('w:p', $names) } | ForEach-Object { $_.InnerText }) -join ' ' -replace '\s+', ' ').Trim()
        $description = $table.SelectSingleNode('w:tblPr/w:tblDescription/@w:val', $names)
        $name = if ($null -ne $description) { $description.Value -replace '\s+', '' } else { '' }
        if (-not $name) { $unnamed += "«$title»"; continue }
        $lines = { param($side) foreach ($row in $rows) { @($row.$side) + @($row.blocks | ForEach-Object { $_.$side }) | Where-Object { $_ } } }
        $marked = [string[]]@(& $lines 'baseline')
        [pscustomobject]@{
            name = $name; title = $title; element = $table; rows = $rows; marked = $marked; current = [string[]]@(& $lines 'current')
            baseline = [string[]]@($(if ($saved.ContainsKey($name)) { $saved[$name] } else { $marked }))
        }
    })
    if ($unnamed.Count) { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' has a help table without its object: $($unnamed -join ', '). Nothing was changed. In Word open the properties of this table, tab «Замещающий текст», and put the object name into the description, for example Справочник.Товары; or move its text into the draft and delete the table. Then repeat." }
    if (-not $document.objects.Count -and $document.xml.SelectSingleNode('/w:document/w:body/*[not(self::w:sectPr)]', $names)) { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' has no help table of three columns: title, section, text. Nothing was changed. Restore the table in Word or take the previous revision from the issue, then repeat." }
    $repeated = @($document.objects | Group-Object -Property name -CaseSensitive | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($repeated.Count) { throw "TASK_HELP_DOCUMENT_UNREADABLE: '$Source' has several tables of $($repeated -join ', '). Keep one table per object in Word and repeat." }
    return $document
}

function Update-ItlHelpDocument {
    # Rewrites only the changed paragraphs; the rest, including pictures and formatting, stays.
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][object[]]$Sections, [string]$Source = $script:ItlHelpDocumentName)
    $document = Read-ItlHelpDocument -Bytes $Bytes -Source $Source
    $names = $document.names
    $links = @{}
    $import = { param($text) $fragment = ConvertTo-ItlHelpXml "<root xmlns:w=`"$script:ItlHelpWord`" xmlns:r=`"$script:ItlHelpRelations`">$text</root>"; $document.xml.ImportNode($fragment.DocumentElement.FirstChild, $true) }
    $keys = { param($values) @($values | ForEach-Object { Get-ItlHelpLineKey $_ }) -join "`n" }
    $page = $document.xml.SelectSingleNode('/w:document/w:body/w:sectPr', $names)
    $width = [int]$page.SelectSingleNode('w:pgSz/@w:w', $names).Value - [int]$page.SelectSingleNode('w:pgMar/@w:left', $names).Value - [int]$page.SelectSingleNode('w:pgMar/@w:right', $names).Value
    $side = [int][Math]::Min(2000, [Math]::Floor($width * 0.18))
    $widths = @($side, $side, ($width - 2 * $side))
    if (-not $document.parts.Contains('word/numbering.xml')) { $document.numbers['1/0'] = 'bullet' }
    $bullet = $document.numbers.Keys | Where-Object { $_ -clike '*/0' -and $document.numbers[$_] -ceq 'bullet' } | ForEach-Object { [int]($_ -split '/')[0] } | Sort-Object | Select-Object -First 1
    $numbering = ConvertTo-ItlHelpXml $(if ($document.parts.Contains('word/numbering.xml')) { $document.parts['word/numbering.xml'] } else { Get-ItlHelpNumberingXml })
    $numbers = [Xml.XmlNamespaceManager]::new($numbering.NameTable); $numbers.AddNamespace('w', $script:ItlHelpWord)
    $newList = { param($kind)
        # Every numbered list starts from one; another editor may have dropped our definitions.
        $own = ConvertTo-ItlHelpXml (Get-ItlHelpNumberingXml)
        $abstract = $own.DocumentElement.ChildNodes[$(if ($kind -ceq 'bullet') { 0 } else { 1 })]
        $free = { param($path) 1 + [int](@(0) + @($numbering.SelectNodes($path, $numbers) | ForEach-Object { [int]$_.Value }) | Measure-Object -Maximum).Maximum }
        $abstractId = & $free '/w:numbering/w:abstractNum/@w:abstractNumId'
        $id = & $free '/w:numbering/w:num/@w:numId'
        $node = $numbering.ImportNode($abstract, $true); $node.SetAttribute('abstractNumId', $script:ItlHelpWord, [string]$abstractId) | Out-Null
        $firstNumber = $numbering.SelectSingleNode('/w:numbering/w:num', $numbers)
        if ($null -ne $firstNumber) { [void]$numbering.DocumentElement.InsertBefore($node, $firstNumber) } else { [void]$numbering.DocumentElement.AppendChild($node) }
        $number = ConvertTo-ItlHelpXml "<w:num xmlns:w=`"$script:ItlHelpWord`" w:numId=`"$id`"><w:abstractNumId w:val=`"$abstractId`"/></w:num>"
        $last = $numbering.SelectSingleNode('/w:numbering/w:num[last()]', $numbers)
        if ($null -ne $last) { [void]$numbering.DocumentElement.InsertAfter($numbering.ImportNode($number.DocumentElement, $true), $last) } else { [void]$numbering.DocumentElement.AppendChild($numbering.ImportNode($number.DocumentElement, $true)) }
        return $id
    }
    if (-not $bullet) { $bullet = & $newList 'bullet' }
    $pictures = { param($element) @($element.SelectNodes('.//w:r[w:drawing or w:pict or w:object]', $names)) }
    $kept = [ordered]@{}
    foreach ($object in $document.objects) { $kept[$object.name] = $object.baseline }
    $changed = $false
    foreach ($section in $Sections) {
        $object = $document.objects | Where-Object { $_.name -ceq $section.name } | Select-Object -First 1
        [string[]]$baseline = @(if ($null -ne $object) { $object.baseline } else { $section.baseline })
        [string[]]$current = @($section.lines)
        $kept[$section.name] = $baseline
        if ($null -ne $object -and $object.title -ceq $section.title -and ($object.current -join "`n") -ceq ($current -join "`n") -and (-not $baseline.Count -or (& $keys $object.marked) -ceq (& $keys $baseline))) { continue }
        $changed = $true
        $pool = [Collections.Generic.List[object]]::new()
        $heads = [Collections.Generic.List[object]]::new()
        if ($null -ne $object) {
            # What carries no text follows the paragraph it stood after.
            foreach ($row in $object.rows) {
                $heads.Add([pscustomobject]@{ row = $row; used = $false })
                $anchor = $null
                foreach ($block in $row.blocks) {
                    [void]$row.cells[2].RemoveChild($block.element)
                    if ($block.baseline.Count -or $block.current.Count) { $anchor = [pscustomobject]@{ block = $block; after = [Collections.Generic.List[object]]::new(); used = $false }; $pool.Add($anchor) }
                    elseif ($null -ne $anchor) { $anchor.after.Add($block.element) }
                    elseif ($block.opaque) { $pool.Add([pscustomobject]@{ block = $null; after = [Collections.Generic.List[object]]::new([object[]]@($block.element)); used = $false }) }
                }
                [void]$object.element.RemoveChild($row.element)
            }
        }
        $grid = -join @($widths | ForEach-Object { "<w:gridCol w:w=`"$_`"/>" })
        $table = if ($null -ne $object) { $object.element } else {
            & $import ("<w:tbl><w:tblPr><w:tblW w:w=`"$width`" w:type=`"dxa`"/><w:tblBorders>$(Get-ItlHelpBorders)</w:tblBorders><w:tblLayout w:type=`"fixed`"/>$script:ItlHelpMargins<w:tblDescription w:val=`"$(ConvertTo-ItlHelpXmlText $section.name)`"/></w:tblPr><w:tblGrid>$grid</w:tblGrid></w:tbl>")
        }
        $items = @(Merge-ItlHelpLines -Baseline $baseline -Current $current)
        $groups = [Collections.Generic.List[object]]::new()
        foreach ($item in $items) {
            if ($item.prefix -ceq '## ' -or -not $groups.Count) { $groups.Add([pscustomobject]@{ head = $(if ($item.prefix -ceq '## ') { $item }); items = [Collections.Generic.List[object]]::new() }) }
            if ($item.prefix -cne '## ') { $groups[$groups.Count - 1].items.Add($item) }
        }
        if (-not $groups.Count) { $groups.Add([pscustomobject]@{ head = $null; items = [Collections.Generic.List[object]]::new() }) }
        for ($g = 0; $g -lt $groups.Count; $g++) {
            $group = $groups[$g]
            $oldHead = if ($null -ne $group.head) { $group.head.baseline } else { '' }
            $newHead = if ($null -ne $group.head) { $group.head.current } else { '' }
            # The marks of a new help are none, so the same section may differ only in the earlier text.
            $same = $heads | Where-Object { -not $_.used -and $_.row.current -ceq $newHead -and ($_.row.baseline -ceq $oldHead -or -not $baseline.Count) } | Select-Object -First 1
            if ($null -ne $same) { $same.used = $true; $row = $same.row.element }
            else {
                $cell = { param($index, $merge, $content) "<w:tc><w:tcPr><w:tcW w:w=`"$($widths[$index])`" w:type=`"dxa`"/>$merge$(if ($index -lt 2) { '<w:vAlign w:val="center"/>' })</w:tcPr>$content</w:tc>" }
                $center = '<w:pPr><w:spacing w:after="0"/><w:jc w:val="center"/></w:pPr>'
                $row = & $import "<w:tr>$(& $cell 0 '<w:vMerge/>' '<w:p/>')$(& $cell 1 '' "<w:p>$center$(if ($null -ne $group.head) { ConvertTo-ItlHelpRuns $group.head.cells[0].runs -Links $links })</w:p>")$(& $cell 2 '' '')</w:tr>"
            }
            [void]$table.AppendChild($row)
            $cells = @($row.SelectNodes('w:tc', $names))
            # The title stands once and covers all sections.
            $merge = $cells[0].SelectSingleNode('w:tcPr/w:vMerge', $names)
            if ($null -eq $merge) { $merge = $cells[0].SelectSingleNode('w:tcPr', $names).InsertAfter((& $import '<w:vMerge/>'), $cells[0].SelectSingleNode('w:tcPr/w:tcW', $names)) }
            if ($g -eq 0) { $merge.SetAttribute('val', $script:ItlHelpWord, 'restart') | Out-Null } else { $merge.RemoveAttribute('val', $script:ItlHelpWord) }
            $wanted = if ($g -eq 0) { $section.title } else { '' }
            if (($cells[0].InnerText -replace '\s+', ' ').Trim() -cne $wanted) {
                foreach ($old in @($cells[0].SelectNodes('w:p', $names))) { [void]$cells[0].RemoveChild($old) }
                [void]$cells[0].AppendChild((& $import $(if ($wanted) { "<w:p><w:pPr><w:spacing w:after=`"0`"/><w:jc w:val=`"center`"/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t xml:space=`"preserve`">$(ConvertTo-ItlHelpXmlText $wanted)</w:t></w:r></w:p>" } else { '<w:p/>' })))
            }
            $target = $cells[2]
            $append = { param($entry) $entry.used = $true; foreach ($node in $entry.after) { [void]$target.AppendChild($node) } }
            if ($g -eq 0) { foreach ($entry in @($pool | Where-Object { $null -eq $_.block })) { & $append $entry } }
            $list = [Collections.Generic.List[object]]::new()
            $closeList = {
                if ($list.Count) {
                    $ids = @($list | ForEach-Object { $_.SelectSingleNode('w:pPr/w:numPr/w:numId', $names) })
                    $id = $ids | ForEach-Object { $_.GetAttribute('val', $script:ItlHelpWord) } | Where-Object { $_ -cne '0' } | Select-Object -First 1
                    if (-not $id) { $id = [string](& $newList 'decimal') }
                    foreach ($node in $ids) { if ($node.GetAttribute('val', $script:ItlHelpWord) -cne $id) { $node.SetAttribute('val', $script:ItlHelpWord, $id) | Out-Null } }
                    $list.Clear()
                }
            }
            for ($i = 0; $i -lt $group.items.Count; $i++) {
                $item = $group.items[$i]
                $block = @($item)
                if ($item.prefix -ceq '|') { while ($i + 1 -lt $group.items.Count -and $group.items[$i + 1].prefix -ceq '|') { $i++; $block += $group.items[$i] } }
                $old = @($block | ForEach-Object { $_.baseline } | Where-Object { $_ }) -join "`n"
                $new = @($block | ForEach-Object { $_.current } | Where-Object { $_ }) -join "`n"
                $same = $pool | Where-Object { -not $_.used -and $null -ne $_.block -and ($_.block.current -join "`n") -ceq $new -and (-not $baseline.Count -or (& $keys $_.block.baseline) -ceq (& $keys ($old -split "`n"))) } | Select-Object -First 1
                $element = if ($null -ne $same) { $same.block.element } elseif ($item.prefix -ceq '|') { & $import (ConvertTo-ItlHelpInnerTable -Items $block -Width ($widths[2] - 340) -Links $links) } else { & $import (ConvertTo-ItlHelpParagraph $item -Links $links -BulletId $bullet) }
                if ($item.prefix -clike '*1. ' -and $null -ne $element.SelectSingleNode('w:pPr/w:numPr/w:numId', $names)) { $list.Add($element) } elseif ($item.prefix -cnotlike '*- ') { . $closeList }
                [void]$target.AppendChild($element)
                if ($null -ne $same) { & $append $same; continue }
                $near = $pool | Where-Object { -not $_.used -and $null -ne $_.block -and $old -and (($_.block.baseline -join "`n") -ceq $old -or ($_.block.current -join "`n") -ceq $old) } | Select-Object -First 1
                if ($null -eq $near) { continue }
                if ($element.LocalName -ceq 'p') { foreach ($run in (& $pictures $near.block.element)) { [void]$element.AppendChild($run) } }
                & $append $near
            }
            . $closeList
            if ($g -eq $groups.Count - 1) {
                foreach ($entry in @($pool | Where-Object { -not $_.used })) {
                    foreach ($run in (& $pictures $entry.block.element)) { $holder = & $import '<w:p/>'; [void]$holder.AppendChild($run); [void]$target.AppendChild($holder) }
                    & $append $entry
                }
            }
            # Word requires a paragraph at the end of every cell.
            if ($null -eq $target.LastChild -or $target.LastChild.LocalName -cne 'p') { [void]$target.AppendChild((& $import '<w:p><w:pPr><w:spacing w:after="0"/></w:pPr></w:p>')) }
        }
        if ($null -eq $object) { foreach ($node in @($table, (& $import '<w:p/>'))) { [void]$page.ParentNode.InsertBefore($node, $page) } }
    }
    # An unchanged document keeps its bytes: a new revision means a new content.
    if (-not $changed -and $document.baselinePart) { return , $Bytes }
    $objects = foreach ($name in $kept.Keys) {
        $texts = -join @($kept[$name] | ForEach-Object { '<line>' + (ConvertTo-ItlHelpXmlText $_) + '</line>' })
        '<object name="' + (ConvertTo-ItlHelpXmlText $name) + '">' + $texts + '</object>'
    }
    $relations = $document.parts['word/_rels/document.xml.rels']
    $relate = { param($id, $type, $target, $mode) if ($relations -cnotmatch "Id=`"$id`"") { $relations -creplace '</(\w+:)?Relationships>\s*$', "<`$1Relationship Id=`"$id`" Type=`"$script:ItlHelpRelations/$type`" Target=`"$([Security.SecurityElement]::Escape($target).Replace('$', '$$'))`"$mode/></`$1Relationships>" } else { $relations } }
    foreach ($id in @($links.Keys | Sort-Object)) { $relations = & $relate $id 'hyperlink' $links[$id] ' TargetMode="External"' }
    $write = [ordered]@{ 'word/document.xml' = $document.xml.OuterXml; 'word/numbering.xml' = $numbering.OuterXml }
    if (-not $document.parts.Contains('word/numbering.xml')) {
        $relations = & $relate 'rIdItlNumbering' 'numbering' 'numbering.xml' ''
        $write['[Content_Types].xml'] = $document.parts['[Content_Types].xml'] -creplace '</(\w+:)?Types>\s*$', '<$1Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/></$1Types>'
    }
    $part = $document.baselinePart
    if (-not $part) {
        # Another editor dropped the hidden part with the earlier text: add it again.
        $part = 'customXml/itl-help-baseline.xml'
        $relations = & $relate 'rIdItlHelp' 'customXml' '../customXml/itl-help-baseline.xml' ''
    }
    $write[$part] = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><baseline xmlns="' + $script:ItlHelpBaselineSpace + '">' + (-join $objects) + '</baseline>'
    $write['word/_rels/document.xml.rels'] = $relations
    $stream = [IO.MemoryStream]::new()
    $stream.Write($Bytes, 0, $Bytes.Length)
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Update, $true)
    try {
        foreach ($name in $write.Keys) {
            $old = $zip.GetEntry($name)
            if ($null -ne $old) { $old.Delete() }
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open(), [Text.UTF8Encoding]::new($false))
            try { $writer.Write([string]$write[$name]) } finally { $writer.Dispose() }
        }
    } finally { $zip.Dispose() }
    return , $stream.ToArray()
}

function New-ItlHelpDocument {
    # Wide tables inside the text need a landscape page.
    param([switch]$Wide)
    Add-Type -AssemblyName System.IO.Compression
    $stream = [IO.MemoryStream]::new()
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        $parts = New-ItlHelpDocumentParts -Wide:$Wide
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
        '<!-- Одна строка — один абзац. "# " и имя объекта, "Заголовок:" — левая колонка. "## " раздел справки (Назначение, Форма объекта, Форма списка) — средняя колонка. -->'
        '<!-- Внутри раздела: "### " подзаголовок, "- " и "1. " списки, "| а | б |" строка таблицы ("^" — ячейка объединена с верхней), **жирный**, *курсив*, [Проекты](Catalog.Проекты/Help) ссылка, **Важно!** в начале абзаца станет красным. -->'
    )
    foreach ($section in $Sections) { $lines += @('', "# $($section.name)", "Заголовок: $($section.title)", '') + @($section.lines) }
    return (($lines -join "`r`n") + "`r`n")
}

function Read-ItlHelpDraft {
    param([Parameter(Mandatory)][string]$Path)
    $sections = [ordered]@{}
    $section = $null
    foreach ($raw in ((([regex]::Replace((Read-Utf8Text -Path $Path), '(?s)<!--.*?-->', ''))) -split '\r?\n')) {
        $line = $raw.Trim()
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
        $line = ConvertTo-ItlHelpLine $raw
        if ($line) { $section.lines.Add($line) }
    }
    if (-not $sections.Count) { throw "TASK_HELP_DRAFT_INVALID: '$Path' has no section '# <object>'. Run help-draft again." }
    foreach ($item in $sections.Values) { if (-not $item.title) { $item.title = @($item.name -split '\.')[-1] } }
    return @($sections.Values)
}

function Get-ItlHelpFolderText {
    param([Parameter(Mandatory)][string]$Folder)
    foreach ($file in @(@(Join-Path $Folder 'ru.html') + @(if (Test-Path -LiteralPath $Folder -PathType Container) { (Get-ChildItem -LiteralPath $Folder -Filter '*.html' -File | Sort-Object Name).FullName }))) {
        if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) { return (Split-ItlHelpTitle (ConvertFrom-ItlHelpHtml (Read-Utf8Text -Path $file))) }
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
    return (Split-ItlHelpTitle (ConvertFrom-ItlHelpHtml $text.TrimStart([char]0xFEFF))).lines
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
    $rows = @(if ($null -ne $Context.document) { $Context.document.objects })
    foreach ($row in $rows) {
        $object = Get-ItlHelpObjectPath -Name $row.name
        $root = Join-Path $script:ProjectRoot "$($Context.exportPath)/$object"
        $difference = [ordered]@{ name = $row.name; reason = ''; path = $(if ($object) { "$($Context.exportPath)/$object" } else { '' }); move = @(); extra = @() }
        if (-not $object -or -not (Test-Path -LiteralPath "$root.xml" -PathType Leaf)) { $difference.reason = 'no-object' }
        else {
            $help = Get-ItlHelpFolderText -Folder "$root/Ext/Help"
            if ($null -eq $help) { if ($row.current.Count) { $difference.reason = 'no-help'; $difference.move = $row.current } }
            else {
                # The help of a form often has no title of its own.
                $steps = @(Compare-ItlHelpSequence -Old @(@($help.title) + $help.lines | ForEach-Object { Get-ItlHelpLineKey $_ } | Where-Object { $_ }) -New @(@(if ($help.title) { $row.title }) + $row.current | ForEach-Object { Get-ItlHelpLineKey $_ } | Where-Object { $_ }))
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
    if ($null -ne $context.document) { foreach ($row in $context.document.objects) { $sections.Add([pscustomobject]@{ name = $row.name; title = $row.title; lines = $row.current }) } }
    $known = @($sections | ForEach-Object { $_.name })
    $without = @()
    foreach ($object in @($context.objects | Where-Object { -not $_.deleted -and $_.name -cnotin $known })) {
        $help = Get-ItlHelpFolderText -Folder (Join-Path $script:ProjectRoot "$($object.path)/Ext/Help")
        if ($null -eq $help) { $without += $object.name; continue }
        $sections.Add([pscustomobject]@{ name = $object.name; title = $(if ($help.title) { $help.title } else { @($object.name -split '\.')[-1] }); lines = $help.lines })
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
    if ($without.Count) { $lines.Add("Справки ещё нет: $($without -join ', '). Если изменение видит пользователь, добавьте раздел `"# <объект>`" со строкой `"Заголовок: `" и разделами `"## Назначение`", `"## Форма объекта`".") }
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
        $bytes = if ($null -ne $context.document) { $context.document.bytes } else { New-ItlHelpDocument -Wide:(@($sections | ForEach-Object { $_.lines } | Where-Object { $_ -clike '|*' -and (Split-ItlHelpLine $_).cells.Count -ge 4 }).Count -gt 0) }
        $updated = Update-ItlHelpDocument -Bytes $bytes -Sections $sections -Source $context.path
        $changed = -not [object]::ReferenceEquals($updated, $bytes) -and ($null -eq $context.document -or [Convert]::ToBase64String($updated) -cne [Convert]::ToBase64String($bytes))
        if ($changed) { Write-ItlTaskFile -Path $context.path -Bytes $updated }
        $context.document = Read-ItlHelpDocument -Bytes $updated -Source $context.path
        $left = @($context.document.objects | Where-Object { $_.name -cnotin @($sections | ForEach-Object { $_.name }) } | ForEach-Object { $_.name })
    }
    $differences = @(Get-ItlTaskHelpDifferences -Context $context)
    $open = @($differences | Where-Object { $_.reason -cne 'no-object' })
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('## Документ справки')
    Add-RunUserReportLine -Lines $lines -Label 'Файл Word' -Value "$($context.path)$(if ($hasDraft) { if ($changed) { ' (обновлён)' } else { ' (без изменений)' } })"
    foreach ($row in $context.document.objects) { if ($row.name -cnotin @($differences | ForEach-Object { $_.name })) { $lines.Add("- $($row.name): справка совпадает с документом") } }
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
