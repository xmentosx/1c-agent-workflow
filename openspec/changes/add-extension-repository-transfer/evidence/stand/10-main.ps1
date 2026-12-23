# stand-ext1: normal path of one task.
param([ValidateSet('lock', 'cfe', 'compare', 'apply', 'commit', 'after', 'root', 'root2', 'root3')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер'); $both = List 'оба' @('CommonModule.ПРТ_Сервер', 'CommonModule.ПРТ_Коллега')
$task = Join-Path $Root 'ветка-1'; $cfe = Join-Path $Root 'задача-1.cfe'
switch ($Part) {
    'lock' {
        Op 'lock-dev' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'lock-dev-again' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'lock-conflict' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $both, '-Extension', $Ext))
        Op 'unlock-foreign' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUnLock', '-Objects', $both, '-Extension', $Ext))
    }
    'cfe' {
        $d = Copy-Branch 'ветка-1'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача 1'); Build-Cfe 'задача-1' $d
    }
    'compare' {
        Op 'repo-dump-v1' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryDumpCfg', (Join-Path $Root 'хранилище-v1.cfe'), '-v', '1', '-Extension', $Ext))
        Compare1C 'cmp-repo1-ext' $BaseA ((Side First repo 1) + (Side Second ext)) $Dev
        Compare1C 'cmp-repo1-file' $BaseA ((Side First repo 1) + (Side Second file $cfe)) $Dev
        $script:LastReport
        Compare1C 'cmp-file-file' $BaseA ((Side First file (Join-Path $Root 'хранилище-v1.cfe')) + (Side Second file $cfe))
    }
    'apply' {
        LoadPartial 'apply-1' $BaseA $task @((Module $task 'ПРТ_Сервер'))
        Compare1C 'cmp-ext-file' $BaseA ((Side First ext) + (Side Second file $cfe))
        Compare1C 'cmp-db-ext' $BaseA ((Side First db) + (Side Second ext))
        Op 'check-a' $BaseA @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        Op 'updatedb-1' $BaseA @('/UpdateDBCfg', '-Extension', $Ext)
    }
    'commit' {
        Op 'commit-1' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', '0001234: Правка расширения', '-Extension', $Ext))
        RepoLog 'history-2' $BaseA $Dev 2
        Compare1C 'cmp-repo2-ext' $BaseA ((Side First repo 2) + (Side Second ext)) $Dev
        Op 'commit-1-repeat' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', '0001234: Правка расширения', '-Extension', $Ext))
        RepoLog 'history-2b' $BaseA $Dev 2
    }
    'after' {
        Op 'lock-col-after' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'unlock-col' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'col-update' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
        Compare1C 'cmp-col-repo2' $BaseC ((Side First repo 2) + (Side Second ext)) $Col
    }
    'root' {
        # New top-level object, deleted object, object property and attribute.
        $d = Join-Path $Root 'ветка-2'; Copy-Item -LiteralPath $task -Destination $d -Recurse
        $c = Join-Path $d 'Configuration.xml'; $t = [IO.File]::ReadAllText($c)
        $t = $t.Replace("`t`t`t<CommonModule>ПРТ_Коллега</CommonModule>`r`n", "`t`t`t<CommonModule>ПРТ_Новый</CommonModule>`r`n"); [IO.File]::WriteAllText($c, $t, $bom)
        $x = [IO.File]::ReadAllText((Join-Path $d 'CommonModules\ПРТ_Коллега.xml')).Replace('ПРТ_Коллега', 'ПРТ_Новый')
        $x = [regex]::Replace($x, 'uuid="[0-9a-f-]+"', 'uuid="' + [guid]::NewGuid() + '"'); Put (Join-Path $d 'CommonModules\ПРТ_Новый.xml') $x; Put (Module $d 'ПРТ_Новый') (ModuleText 'новый')
        Remove-Item -LiteralPath (Join-Path $d 'CommonModules\ПРТ_Коллега.xml'); Remove-Item -LiteralPath (Join-Path $d 'CommonModules\ПРТ_Коллега') -Recurse
        $k = Join-Path $d 'Catalogs\ПРТ_Журнал.xml'; $o = [IO.File]::ReadAllText($k); $n = $o.Replace('<DescriptionLength>150<', '<DescriptionLength>120<'); if ($n -ceq $o) { throw 'catalog unchanged' }; [IO.File]::WriteAllText($k, $n, $bom)
        Build-Cfe 'задача-2' $d
        $all = List 'корень-и-объекты' @('CommonModule.ПРТ_Коллега', 'Catalog.ПРТ_Журнал') -RootObject
        Op 'lock-root' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $all, '-Extension', $Ext))
        $files = @($c, (Join-Path $d 'CommonModules\ПРТ_Новый.xml'), (Module $d 'ПРТ_Новый'), $k)
        LoadPartial 'apply-root' $BaseA $d $files (Repo $Dev)
    }
    'root2' {
        Compare1C 'cmp-root-ext-file' $BaseA ((Side First ext) + (Side Second file (Join-Path $Root 'задача-2.cfe')))
        Op 'updatedb-root' $BaseA @('/UpdateDBCfg', '-Extension', $Ext)
        $com = List 'помещение-2' @('CommonModule.ПРТ_Коллега', 'CommonModule.ПРТ_Новый', 'Catalog.ПРТ_Журнал') -RootObject
        Op 'commit-root' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $com, '-comment', 'Задача 2: объекты', '-Extension', $Ext))
        RepoLog 'history-3' $BaseA $Dev 3
    }
    'root3' {
        Compare1C 'cmp-repo3-ext' $BaseA ((Side First repo 3) + (Side Second ext)) $Dev
        Op 'update-after-root' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
        # Unlock with a local change: what happens to the change?
        $l = List 'журнал' @('Catalog.ПРТ_Журнал')
        Op 'lock-3' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        $d = Join-Path $Root 'ветка-2'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'незаконченная')
        LoadPartial 'apply-3' $BaseA $d @((Module $d 'ПРТ_Сервер'))
        Op 'unlock-changed' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'unlock-changed-force' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-force', '-Extension', $Ext))
        Compare1C 'cmp-after-unlock' $BaseA ((Side First repo 3) + (Side Second ext)) $Dev
    }
}
