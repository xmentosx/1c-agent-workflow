# Opens a generated help document in installed Microsoft Word, edits and saves it there,
# then reads it back. Not a gate test: it needs Word on the computer.
param([Parameter(Mandatory)][string]$RepoRoot, [string]$Folder = (Join-Path ([IO.Path]::GetTempPath()) 'ITL справка Word'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.task-document.ps1')
[void][IO.Directory]::CreateDirectory($Folder)
$path = Join-Path $Folder 'Справка 63075, редакция 1.docx'
$sections = @(
    [pscustomobject]@{ name = 'Справочник.Товары'; title = 'Товары'; baseline = @('## Товары', 'Список товаров организации.', 'Старый абзац.'); lines = @('## Товары', 'Список товаров и услуг организации.', '- отбор по складу') }
    [pscustomobject]@{ name = 'Документ.Заказ'; title = 'Заказ'; baseline = @(); lines = @('Новая справка') }
)
[IO.File]::WriteAllBytes($path, (Update-ItlHelpDocument -Bytes (New-ItlHelpDocument -Heading 'Справка по обращению 63075: «Товары» & <склад>') -Sections $sections))
$word = New-Object -ComObject Word.Application
try {
    $word.Visible = $false
    $word.DisplayAlerts = 0
    $document = $word.Documents.Open($path, $false, $false)
    $table = $document.Tables.Item(1)
    if ($table.Rows.Count -ne 3) { throw "Word sees $($table.Rows.Count) rows" }
    $document.SaveAs2([ref]($path -replace '\.docx$', '.pdf'), [ref]17)
    $table.Cell(3, 3).Range.InsertAfter(' Дописано в Word.')
    $document.Save()
    $document.Close([ref]0)
} finally { $word.Quit([ref]0); [void][Runtime.InteropServices.Marshal]::ReleaseComObject($word) }
$rows = (Read-ItlHelpDocument -Bytes ([IO.File]::ReadAllBytes($path))).rows
if (($rows[0].current -join '|') -cne ($sections[0].lines -join '|')) { throw "current: $($rows[0].current -join '|')" }
if (($rows[0].baseline -join '|') -cne ($sections[0].baseline -join '|')) { throw "baseline: $($rows[0].baseline -join '|')" }
if (($rows[1].current -join '|') -cne 'Новая справка Дописано в Word.') { throw "edited: $($rows[1].current -join '|')" }
"Word document confirmed: $path"
