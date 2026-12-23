# stand-ext9: the same core path on another platform build.
param([ValidateSet('connect', 'apply', 'commit')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер'); $old = Join-Path $Root 'исходное.cfe'; $new = Join-Path $Root 'новое.cfe'; $d = Join-Path $Root 'ветка-1'
switch ($Part) {
    'connect' {
        Op 'p-dump' $BaseA @('/DumpCfg', $old, '-Extension', $Ext) -Quiet
        Op 'p-files' $BaseA @('/DumpConfigToFiles', $Branch, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
        Op 'p-create' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCreate', '-Extension', $Ext))
        Op 'p-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Copy-Branch 'ветка-1' | Out-Null; Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
        LoadPartial 'p-apply' $BaseA $d @((Module $d 'ПРТ_Сервер'))
    }
    'apply' {
        Op 'p-dump-new' $BaseA @('/DumpCfg', $new, '-Extension', $Ext) -Quiet
        Compare1C 'p-repo1-ext' $BaseA ((Side First repo 1) + (Side Second ext)) $Dev
        1..2 | ForEach-Object { Compare1C "p-files-creator-$_" $BaseA ((Side First file $old) + (Side Second file $new)) }
    }
    'commit' {
        Op 'p-commit' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', 'Задача на 8.5', '-Extension', $Ext))
        RepoLog 'p-history' $BaseA $Dev 1
        Op 'p-commit-repeat' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', 'Задача на 8.5', '-Extension', $Ext))
        Compare1C 'p-repo2-ext' $BaseA ((Side First repo 2) + (Side Second ext)) $Dev
    }
}
