param([ValidateSet('create', 'history', 'colleague', 'second')][string]$Part = 'create')
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
switch ($Part) {
    'create' {
        Op 'repo-create' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCreate', '-Extension', $Ext))
        foreach ($u in $Col, 'Проверка') {
            Op "repo-user-$u" $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryAddUser', '-User', $u, '-Pwd', $StandSecret, '-Rights', 'LockObjects', '-Extension', $Ext))
        }
    }
    'history' { RepoLog 'history-1' $BaseA $Dev 1 }
    'colleague' {
        # No extension in the infobase yet: does binding create it?
        Op 'bind-c-absent' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryBindCfg', '-Extension', $Ext, '-forceBindAlreadyBindedUser', '-forceReplaceCfg'))
        Op 'bind-c-updatedb' $BaseC @('/UpdateDBCfg', '-Extension', $Ext)
        Compare1C 'bind-c-compare' $BaseC @('-FirstConfigurationType', 'ExtensionConfigurationRepository', '-FirstName', $Ext, '-FirstVersion', '1', '-SecondConfigurationType', 'ExtensionConfiguration', '-SecondName', $Ext) $Col
    }
    'second' {
        # Second configuration: extension loaded from files first, then bound.
        Op 'b-load-ext' $BaseB @('/LoadConfigFromFiles', $SrcE, '-Extension', $Ext, '-Format', 'Hierarchical')
        Op 'bind-b' $BaseB ((Repo 'Проверка') + @('/ConfigurationRepositoryBindCfg', '-Extension', $Ext, '-forceBindAlreadyBindedUser', '-forceReplaceCfg'))
        Op 'bind-b-updatedb' $BaseB @('/UpdateDBCfg', '-Extension', $Ext)
    }
}
