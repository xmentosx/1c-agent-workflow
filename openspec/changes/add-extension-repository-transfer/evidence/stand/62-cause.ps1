# Which condition makes Designer report an empty comparison?
param([ValidateSet('lock-colleague', 'fresh-build', 'fresh-repo', 'fresh-locked', 'rebind', 'cache', 'unbind', 'create-w', 'create-cf')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер')
$old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'контроль.cfe'
$d = Join-Path $Root 'ветка-контроль'
switch ($Part) {
    'lock-colleague' {
        Compare1C 'x-files-unlocked' $BaseC ((Side First file $old) + (Side Second file $new))
        Op 'x-lock' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Compare1C 'x-files-locked' $BaseC ((Side First file $old) + (Side Second file $new))
        LoadPartial 'x-load' $BaseC $d @((Module $d 'ПРТ_Сервер'))
        Compare1C 'x-ext-file' $BaseC ((Side First ext) + (Side Second file $old))
    }
    'fresh-repo' {
        Op 'f-dump' $BaseA @('/DumpCfg', $old, '-Extension', $Ext) -Quiet
        Compare1C 'f-files-before' $BaseA ((Side First file $old) + (Side Second file $new))
        Op 'f-create' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCreate', '-Extension', $Ext))
        Compare1C 'f-files-after-create' $BaseA ((Side First file $old) + (Side Second file $new))
    }
    'fresh-locked' {
        Op 'f-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Compare1C 'f-files-locked' $BaseA ((Side First file $old) + (Side Second file $new))
        LoadPartial 'f-load' $BaseA $d @((Module $d 'ПРТ_Сервер'))
        Compare1C 'f-ext-file' $BaseA ((Side First ext) + (Side Second file $old))
        Compare1C 'f-db-ext' $BaseA ((Side First db) + (Side Second ext))
    }
    'rebind' {
        Op 'r-bind' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryBindCfg', '-Extension', $Ext, '-forceBindAlreadyBindedUser', '-forceReplaceCfg'))
        1..3 | ForEach-Object { Compare1C "r-files-$_" $BaseA ((Side First file $old) + (Side Second file $new)) }
    }
    'cache' {
        Op 'c-clear' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryClearLocalCache', '-Extension', $Ext))
        1..3 | ForEach-Object { Compare1C "c-files-$_" $BaseA ((Side First file $old) + (Side Second file $new)) }
    }
    'unbind' {
        Op 'u-unbind' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnbindCfg', '-force', '-Extension', $Ext))
        1..3 | ForEach-Object { Compare1C "u-files-$_" $BaseA ((Side First file $old) + (Side Second file $new)) }
    }
    'create-w' {
        $pair = (Side First file $old) + (Side Second file $new)
        1..2 | ForEach-Object { Compare1C "cw-before-$_" $BaseW $pair }
        Op 'cw-create' $BaseW ((Repo $Dev (Join-Path $Root 'Хранилище из ветки')) + @('/ConfigurationRepositoryCreate', '-Extension', $Ext))
        1..2 | ForEach-Object { Compare1C "cw-after-$_" $BaseW $pair }
    }
    'create-cf' {
        $pair = (Side First file (Join-Path $Root 'а.cf')) + (Side Second file (Join-Path $Root 'а2.cf'))
        Compare1C 'cc-before' $BaseW $pair
        Op 'cc-create' $BaseW ((Repo $Dev (Join-Path $Root 'Хранилище cf из ветки')) + @('/ConfigurationRepositoryCreate'))
        1..3 | ForEach-Object { Compare1C "cc-after-$_" $BaseW $pair }
    }
}
