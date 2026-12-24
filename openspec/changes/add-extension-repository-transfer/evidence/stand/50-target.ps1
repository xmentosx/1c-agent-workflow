# stand-ext5: commands sent to a wrong target.
param([ValidateSet('noext', 'cross', 'cross2', 'replace', 'merge')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер'); $base = List 'основной' @('CommonModule.ITLСерверныйОбщийМодуль')
switch ($Part) {
    'noext' {
        # The project command of today: no -Extension, extension repository.
        Op 'noext-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $base))
        Op 'noext-commit' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $base, '-comment', 'не должно пройти'))
        Op 'noext-update' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUpdateCfg', '-force'))
        RepoLog 'noext-history' $BaseA $Dev 1 @()
        Compare1C 'noext-main-src' $BaseA @('-FirstConfigurationType', 'MainConfiguration', '-SecondConfigurationType', 'DBConfiguration')
    }
    'cross' {
        # Main configuration of the same infobase gets its own repository.
        Op 'cf-create' $BaseA ((Repo $Dev $RepoCf) + @('/ConfigurationRepositoryCreate'))
        Op 'cf-lock' $BaseA ((Repo $Dev $RepoCf) + @('/ConfigurationRepositoryLock', '-Objects', $base))
        Op 'ext-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'cross-ext-to-cf' $BaseA ((Repo $Dev $RepoCf) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        Op 'cross-cf-to-ext' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $base))
    }
    'cross2' {
        # The same adopted name is locked in the main repository; the extension repository is separate.
        Op 'ext-lock-same-name' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $base, '-Extension', $Ext))
        Op 'cross-update-ext-from-cf' $BaseA ((Repo $Dev $RepoCf) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
        RepoLog 'history-cf' $BaseA $Dev 1 @() $RepoCf
        RepoLog 'history-ext' $BaseA $Dev 1
        Compare1C 'cross-repo1-ext' $BaseA ((Side First repo 1) + (Side Second ext)) $Dev
    }
    'replace' {
        # In the bound infobase of a colleague nothing is locked.
        $d = Copy-Branch 'ветка-чужая'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'без захвата')
        LoadPartial 'load-unlocked' $BaseC $d @((Module $d 'ПРТ_Сервер'))
        Compare1C 'cmp-unlocked' $BaseC ((Side First repo 1) + (Side Second ext)) $Col
        Op 'loadcfg-unlocked' $BaseC @('/LoadCfg', (Join-Path $Root 'исходное.cfe'), '-Extension', $Ext)
        Op 'bound-after-loadcfg' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
    }
    'merge' {
        Op 'mergecfg-ext' $BaseW @('/MergeCfg', (Join-Path $Root 'исходное.cfe'), '-Extension', $Ext, '-force')
        Op 'updatedb-missing' $BaseW @('/UpdateDBCfg', '-Extension', 'НетТакого')
        Op 'check-missing' $BaseW @('/CheckCanApplyConfigurationExtensions', '-Extension', 'НетТакого')
        Op 'version-missing' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryDumpCfg', (Join-Path $Root 'нет.cfe'), '-v', '99', '-Extension', $Ext))
    }
}
