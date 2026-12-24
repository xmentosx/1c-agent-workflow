# X17: the applied extension is returned after a failed smoke, a neighbour commits its
# version, and the same approved changes are transferred again without a new review.
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
function Get-ExtensionFiles([string]$Name) {
    $d = Join-Path $Root $Name; Op "a-dump-$Name" $BaseA @('/DumpConfigToFiles', $d, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
    @(Get-ChildItem -LiteralPath $d -Recurse -File | Where-Object Name -ne 'ConfigDumpInfo.xml' | ForEach-Object { "$($_.FullName.Substring($d.Length + 1))=$((Get-FileHash -LiteralPath $_.FullName).Hash)" } | Sort-Object) -join "`n"
}
Edit-Task 'правка, новый модуль, удаление и свойство' {
    param($d)
    Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
    $cfg = Join-Path $d 'Configuration.xml'; $t = [IO.File]::ReadAllText($cfg)
    $t = $t.Replace('<CommonModule>ПРТ_Коллега</CommonModule>', "<CommonModule>ПРТ_Коллега</CommonModule>`r`n`t`t`t<CommonModule>ПРТ_Новый</CommonModule>")
    $t = [regex]::Replace($t, '\s*<Catalog>ПРТ_Журнал</Catalog>', '')
    [IO.File]::WriteAllText($cfg, ($t -replace '<Comment\s*/>', '<Comment>из задачи</Comment>'), $bom)
    $x = [IO.File]::ReadAllText((Join-Path $d 'CommonModules\ПРТ_Сервер.xml')).Replace('ПРТ_Сервер', 'ПРТ_Новый')
    Put (Join-Path $d 'CommonModules\ПРТ_Новый.xml') ([regex]::Replace($x, 'uuid="[0-9a-f-]+"', "uuid=`"$([guid]::NewGuid())`""))
    Put (Module $d 'ПРТ_Новый') (ModuleText 'новый')
    Remove-Item -LiteralPath (Join-Path $d 'Catalogs') -Recurse -Force
}
Export-Candidate 'кандидат1'
Step 'lock'
Step 'prepare' @{ RepositoryTransferMode = 'review' }
Step 'approve' @{ RepositoryTransferDecidedBy = 'human'; AsIs = $true }
$approvedAt = (Record).approvedAt
$before = Get-ExtensionFiles 'до'
Step 'apply'
Expect 'применение изменило базу' ((Get-ExtensionFiles 'применено') -ceq $before) $false
Step 'smoke' @{ RepositoryTransferSmoke = 'failed'; RepositoryTransferComment = 'стенд' } -ShowReport

# Somebody else edits another object of the extension in the same base.
$foreign = List 'чужое' @('CommonModule.ПРТ_Коллега')
Op 'a-lock-foreign' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $foreign, '-Extension', $Ext)) -Quiet
$d = Join-Path $Root 'чужая правка'; Put (Module $d 'ПРТ_Коллега') (ModuleText 'чужая')
LoadPartial 'a-load-foreign' $BaseA $d @((Module $d 'ПРТ_Коллега'))
Step 'release'
Expect 'чужая правка останавливает возврат' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_FOREIGN_CHANGES'
Expect 'этап прежний' (Record).stage 'smoke-failed'
Op 'a-unlock-foreign' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $foreign, '-force', '-Extension', $Ext)) -Quiet

$script:StandFault = @{ command = '/LoadConfigFromFiles'; mode = 'after' }
Step 'release' @{ RepositoryTransferComment = 'сценарий упал' }
Expect 'обрыв возврата держит базу' (Record).stage 'releasing'
$script:StandFault = @{ command = '/UpdateDBCfg'; mode = 'before' }
Step 'release' @{ RepositoryTransferComment = 'сценарий упал' }
Expect 'обрыв обновления базы держит её' (Record).stage 'releasing'
Step 'release' @{ RepositoryTransferComment = 'сценарий упал' } -ShowReport
Expect 'возврат завершён' (Record).stage 'deferred'
Expect 'файлы расширения равны исходным' ((Get-ExtensionFiles 'возвращено') -ceq $before) $true
$script:RepositoryTransferTarget = $null
Compare1C 'после-возврата' $BaseA (@((Side First repo 1) + (Side Second db))) $Dev
$own = List 'сервер' @('CommonModule.ПРТ_Сервер')
Op 'c-lock-own' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $own, '-Extension', $Ext)) -Quiet
Expect 'захват ветки сохранён' ($script:LastOp.log -match 'другим пользователем: ОбщийМодуль\.ПРТ_Сервер \(Разработчик\)') $true
"   ответ коллеге: $($script:LastOp.log)" | Out-Host

$other = List 'коллега' @('CommonModule.ПРТ_Коллега'); $d = Join-Path $Root 'коллега'; Put (Module $d 'ПРТ_Коллега') (ModuleText 'коллега1')
Op 'c-lock' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $other, '-Extension', $Ext)) -Quiet
LoadPartial 'c-load' $BaseC $d @((Module $d 'ПРТ_Коллега'))
Op 'c-commit' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryCommit', '-Objects', $other, '-comment', 'Соседний перенос', '-Extension', $Ext)) -Quiet
Step 'prepare' @{ RepositoryTransferMode = 'review' }
Expect 'ветка просит обновления' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_BRANCH_BEHIND_REPOSITORY'
StandGit $Task merge --quiet --no-edit master | Out-Null
Export-Candidate 'кандидат2'
Step 'prepare' @{ RepositoryTransferMode = 'review' } -ShowReport
Expect 'одобрение сохранено' (Record).stage 'approved'
Expect 'место в очереди прежнее' (Record).approvedAt $approvedAt
Step 'apply'
Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'стенд' }
Step 'commit' @{ RepositoryTransferComment = '4: Перенос после возврата' }
Step 'update-master' -ShowReport
$against = @(StandGit $Main -c core.quotepath=false diff --name-only master itldev/perenos | Where-Object { $_ -notlike '*ConfigDumpInfo.xml' })
Expect 'master равен ветке' ($against -join ',') ''
Step 'complete' @{ RepositoryTransferMantis = 'skipped' }
Expect 'завершено' (Record).stage 'completed'
Expect 'версия одна' (Record).committedVersion 3
$script:RepositoryTransferTarget = $null
RepoLog 'история' $BaseA $Dev 1
