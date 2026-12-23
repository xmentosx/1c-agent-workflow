# stand-ext2: the repository changes between the review and the commit.
param([ValidateSet('disjoint', 'disjoint2', 'disjoint3', 'stale', 'stale2')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер'); $kol = List 'коллега' @('CommonModule.ПРТ_Коллега')
function ColleagueCommit([string]$Id, [string]$Module, [string]$Value, [string]$ListPath) {
    Op "$Id-lock" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $ListPath, '-revised', '-Extension', $Ext)) -Quiet
    $d = Join-Path $Root "коллега-$Id"; Copy-Item -LiteralPath $Branch -Destination $d -Recurse; Put (Module $d $Module) (ModuleText $Value)
    LoadPartial "$Id-load" $BaseC $d @((Module $d $Module))
    Op "$Id-commit" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryCommit', '-Objects', $ListPath, '-comment', "Коллега: $Value", '-Extension', $Ext))
}
$task = Join-Path $Root 'ветка-1'
switch ($Part) {
    'disjoint' {
        # Task captured and applied against v1; a colleague commits another object meanwhile.
        $d = Copy-Branch 'ветка-1'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
        Op 'dev-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        LoadPartial 'dev-apply' $BaseA $d @((Module $d 'ПРТ_Сервер'))
        ColleagueCommit 'к2' 'ПРТ_Коллега' 'коллега v2' $kol
    }
    'disjoint2' {
        Compare1C 'repo2-ext' $BaseA ((Side First repo 2) + (Side Second ext)) $Dev
        Compare1C 'repo1-repo2' $BaseA ((Side First repo 1) + (Side Second repo 2)) $Dev
        # Commit without receiving v2 first.
        Op 'dev-commit-behind' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', 'Задача поверх чужой версии', '-Extension', $Ext))
        RepoLog 'history' $BaseA $Dev 2
        Compare1C 'repo2-repo3' $BaseA ((Side First repo 2) + (Side Second repo 3)) $Dev
    }
    'disjoint3' {
        # Now a locked local change plus a new colleague version, received with -force.
        Op 'dev-lock-2' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Put (Module $task 'ПРТ_Сервер') (ModuleText 'задача-2'); LoadPartial 'dev-apply-2' $BaseA $task @((Module $task 'ПРТ_Сервер'))
        Op 'dev-receive' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
        Compare1C 'repo3-ext' $BaseA ((Side First repo 3) + (Side Second ext)) $Dev
        Op 'dev-commit-2' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', 'Задача 2', '-Extension', $Ext))
    }
    'stale' {
        # A colleague changes the same object before the task locks it.
        ColleagueCommit 'к5' 'ПРТ_Сервер' 'коллега первым' $srv
        Op 'dev-lock-stale' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
    }
    'stale2' {
        Compare1C 'repo5-ext' $BaseA ((Side First repo 5) + (Side Second ext)) $Dev
        Op 'dev-lock-revised' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-revised', '-Extension', $Ext))
        Compare1C 'repo5-ext-revised' $BaseA ((Side First repo 5) + (Side Second ext)) $Dev
        RepoLog 'history-all' $BaseA $Dev 1
    }
}
