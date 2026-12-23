# How often does Designer report "no differences" for a pair that differs?
param([string]$Base, [string[]]$Pairs, [int]$N = 1, [string]$Tag = 'r', [switch]$WithRepo)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$b = Join-Path $Root $Base
if (-not (Test-Path -LiteralPath $b)) { Copy-Item -LiteralPath $BaseA -Destination $b -Recurse }
$Pairs = @($Pairs | ForEach-Object { $_ -split ',' })
$old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'контроль.cfe'
for ($i = 1; $i -le $N; $i++) { foreach ($p in $Pairs) {
    $sides, $user = switch ($p -replace '\+$', '') {
        'ext-file' { , ((Side First ext) + (Side Second file $old)); '' }
        'file-ext' { , ((Side First file $old) + (Side Second ext)); '' }
        'ext-db' { , ((Side First ext) + (Side Second db)); '' }
        'db-ext' { , ((Side First db) + (Side Second ext)); '' }
        'files' { , ((Side First file $old) + (Side Second file $new)); '' }
        'files-back' { , ((Side First file $new) + (Side Second file $old)); '' }
        'repo-ext' { , ((Side First repo 1) + (Side Second ext)); $Dev }
        'ext-repo' { , ((Side First ext) + (Side Second repo 1)); $Dev }
        'repo-file' { , ((Side First repo 1) + (Side Second file $new)); $Dev }
    }
    if ($WithRepo -or $p.EndsWith('+')) { $user = $(if ($Base -match 'коллеги') { $Col } else { $Dev }) }
    $id = "$Tag-$Base-$p-$i"; $f = Join-Path $Rep "$id.txt"
    $a = @('/CompareCfg') + $sides + @('-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $f); if ($user) { $a = (Repo $user) + $a }
    Op $id $b $a -Quiet
    $r = if (Test-Path -LiteralPath $f) { (ConvertFrom-RepositoryTransferCompareReport -Text ([IO.File]::ReadAllText($f, [Text.Encoding]::Unicode))).objects -join ',' } else { 'нет отчёта' }
    "{0,-12} #{1} exit={2} -> {3}" -f $p, $i, $script:LastOp.exit, $(if ($r) { $r } else { 'ПУСТО' }) | Out-Host
} }
