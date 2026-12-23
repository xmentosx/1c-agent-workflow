# The extension files as proof in the infobase that created the repository, where comparisons without a repository side may be falsely empty.
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'контроль.cfe'
function Hashes([string]$Id, [string]$Base) {
    $d = Join-Path $Root "файлы-$Id"
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    Op $Id $Base @('/DumpConfigToFiles', $d, '-Extension', $Ext, '-Format', 'Hierarchical')
    $h = @{}
    foreach ($f in Get-ChildItem -LiteralPath $d -Recurse -File) { if ($f.Name -ne 'ConfigDumpInfo.xml') { $h[$f.FullName.Substring($d.Length + 1)] = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash } }
    $h
}
function CompareFiles([string]$Label, $L, $R) {
    $x = @(@($L.Keys) + @($R.Keys) | Sort-Object -Unique | Where-Object { $L[$_] -ne $R[$_] })
    "    $Label`: файлов $($L.Count) и $($R.Count), отличаются: [$($x -join ', ')]" | Out-Host
}
$list = List 'h-list' @('ОбщийМодуль.ПРТ_Сервер')
$d = Join-Path $Root "ветка-h-$PID"; Copy-Item -LiteralPath $SrcE -Destination $d -Recurse
$BaseW = Join-Path $Root 'ИБ сборки'; New-Base $BaseW
Op 'h-w-cf' $BaseW @('/LoadConfigFromFiles', $SrcA, '-Format', 'Hierarchical')
Op 'h-col-unlock' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUnLock', '-Objects', $list, '-force', '-Extension', $Ext)); Put (Module $d 'ПРТ_Сервер') (ModuleText 'файлы-h')
Op 'h-w-load' $BaseW @('/LoadConfigFromFiles', $d, '-Extension', $Ext, '-Format', 'Hierarchical')
$cfe = Join-Path $Root "h-$PID.cfe"; Op 'h-w-dump' $BaseW @('/DumpCfg', $cfe, '-Extension', $Ext)
$branchFiles = Hashes 'h-files-w' $BaseW
Op 'h-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $list, '-Extension', $Ext))
$before = Hashes 'h-files-a-before' $BaseA
CompareFiles 'ИБ А до загрузки и результат ветки' $before $branchFiles
LoadPartial 'h-load' $BaseA $d @((Module $d 'ПРТ_Сервер'))
$after = Hashes 'h-files-a-after' $BaseA
CompareFiles 'ИБ А после загрузки и результат ветки' $after $branchFiles
CompareFiles 'ИБ А до и после загрузки' $before $after
Compare1C 'h-repo1-ext' $BaseA ((Side First repo 1) + (Side Second ext)) $Dev; $one = $script:LastReport
Compare1C 'h-repo1-file' $BaseA ((Side First repo 1) + (Side Second file $cfe)) $Dev; $two = $script:LastReport
Compare1C 'h-ext-file' $BaseA ((Side First ext) + (Side Second file $old))
Compare1C 'h-ext-file-same' $BaseA ((Side First ext) + (Side Second file $cfe))
$body = { param($t) (($t -split "`r?`n") | Where-Object { $_ -match '^\t' }) -join "`n" }
"    отчёты версия-расширение и версия-файл совпали: $((& $body $one) -ceq (& $body $two)); длина $((& $body $one).Length)" | Out-Host
Op 'h-unlock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $list, '-force', '-Extension', $Ext))
