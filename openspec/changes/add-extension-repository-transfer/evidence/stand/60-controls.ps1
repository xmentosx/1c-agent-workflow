# Negative controls on stand-ext3: the extension in ИБ А holds a loaded, not yet updated change; every pair below is known to differ.
param([ValidateSet('ext-file', 'files', 'files-cf', 'db')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'контроль.cfe'
switch ($Part) {
    'db' {
        Compare1C 'ctl-ext-file' $BaseA ((Side First ext) + (Side Second file $old)); $script:LastReport
        Compare1C 'ctl-db-ext' $BaseA ((Side First db) + (Side Second ext)); $script:LastReport
        Compare1C 'ctl-ext-db' $BaseA ((Side First ext) + (Side Second db))
    }
    'files' {
        $d = Copy-Branch 'ветка-контроль'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'контроль'); Build-Cfe 'контроль' $d
        Compare1C 'ctl-files-w' $BaseW ((Side First file $old) + (Side Second file $new)); $script:LastReport
        Compare1C 'ctl-files-ext' $BaseW ((Side First file $old) + (Side Second file $new) + @('-Extension', $Ext)); $script:LastReport
    }
    'files-cf' {
        # Same command for ordinary .cf files, and the original repository version against the file.
        $x = Join-Path $Root 'cf А2'; Copy-Item -LiteralPath $SrcA -Destination $x -Recurse; Put (Module $x 'ITLСерверныйОбщийМодуль') ([IO.File]::ReadAllText((Module $x 'ITLСерверныйОбщийМодуль')).Replace('"ITL"', '"ITL2"'))
        $a = Join-Path $Root 'а.cf'; $b = Join-Path $Root 'а2.cf'
        Op 'ctl-cf1' $BaseC @('/DumpCfg', $a) -Quiet; Op 'ctl-cf-load' $BaseC @('/LoadConfigFromFiles', $x) -Quiet; Op 'ctl-cf2' $BaseC @('/DumpCfg', $b) -Quiet
        Compare1C 'ctl-files-cf' $BaseC ((Side First file $a) + (Side Second file $b)); $script:LastReport
    }
}
