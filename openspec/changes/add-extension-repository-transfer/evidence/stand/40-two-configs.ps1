# stand-ext4: one repository and one commit, two configurations.
param([ValidateSet('candidate', 'checkb', 'checka', 'commit', 'receiveb')][string]$Part)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$ad = List 'заимствованный' @('CommonModule.ITLСерверныйОбщийМодуль')
$d = Join-Path $Root 'ветка-аб'; $cfe = Join-Path $Root 'аб.cfe'
switch ($Part) {
    'candidate' {
        # Valid for А only: the extended method is absent in Б.
        Copy-Branch 'ветка-аб' | Out-Null
        Put (Module $d 'ITLСерверныйОбщийМодуль') ([IO.File]::ReadAllText((Module $d 'ITLСерверныйОбщийМодуль')).TrimEnd() + "`r`n`r`n&Вместо(`"ТолькоВА`")`r`nФункция ПРТ_ТолькоВА() Экспорт`r`n`r`n`tВозврат ПродолжитьВызов() + 1;`r`n`r`nКонецФункции`r`n")
        Build-Cfe 'аб' $d
        Op 'check-w' $BaseW @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        Op 'modules-w' $BaseW @('/CheckModules', '-Server', '-Extension', $Ext)
    }
    'checkb' {
        # Separate, never bound check infobase with configuration Б.
        $p = Join-Path $Root 'ИБ проверки Б'; New-Base $p
        Op 'p-load' $p @('/LoadConfigFromFiles', $SrcB, '/UpdateDBCfg') -Quiet
        Op 'p-cfe' $p @('/LoadCfg', $cfe, '-Extension', $Ext)
        Op 'p-check' $p @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        Op 'p-modules' $p @('/CheckModules', '-Server', '-Extension', $Ext)
        Op 'p-updatedb' $p @('/UpdateDBCfg', '-Extension', $Ext)
    }
    'commit' {
        Op 'ab-lock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $ad, '-Extension', $Ext))
        LoadPartial 'ab-apply' $BaseA $d @((Module $d 'ITLСерверныйОбщийМодуль'))
        Op 'ab-check-a' $BaseA @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        Op 'ab-commit' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $ad, '-comment', 'Работает только в А', '-Extension', $Ext))
    }
    'receiveb' {
        Op 'b-receive' $BaseB ((Repo 'Проверка') + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext))
        Compare1C 'b-repo2-ext' $BaseB ((Side First repo 2) + (Side Second ext)) 'Проверка'
        Op 'b-check' $BaseB @('/CheckCanApplyConfigurationExtensions', '-Extension', $Ext)
        Op 'b-updatedb' $BaseB @('/UpdateDBCfg', '-Extension', $Ext)
        Compare1C 'b-db-ext' $BaseB ((Side First db) + (Side Second ext))
    }
}
