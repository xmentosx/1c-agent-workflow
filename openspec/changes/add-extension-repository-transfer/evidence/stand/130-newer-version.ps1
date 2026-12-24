# X10, X12: the answer of the commit is lost and a colleague has already committed a newer
# version of the same object; the second base gets its own repository user only later.
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
Edit-Task 'правка' { param($d) Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача') }
Export-Candidate 'кандидат1'
Step 'lock'
Step 'prepare' @{ RepositoryTransferMode = 'review' }
Step 'approve' @{ RepositoryTransferDecidedBy = 'human'; AsIs = $true }
Step 'apply'
Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'стенд' }
$own = List 'сервер' @('CommonModule.ПРТ_Сервер')
$newer = {
    Op 'c-update' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUpdateCfg', '-force', '-Extension', $Ext)) -Quiet
    Op 'c-lock' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $own, '-Extension', $Ext)) -Quiet
    $d = Join-Path $Root 'коллега'; Put (Module $d 'ПРТ_Сервер') (ModuleText 'коллега-поверх')
    LoadPartial 'c-load' $BaseC $d @((Module $d 'ПРТ_Сервер'))
    Op 'c-commit' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryCommit', '-Objects', $own, '-comment', 'Коллега поверх', '-Extension', $Ext)) -Quiet
    "   коллега поместил более новую версию: exit=$($script:LastOp.exit)" | Out-Host
}
$script:StandFault = @{ command = '/ConfigurationRepositoryCommit'; mode = 'after'; then = $newer }
Step 'commit' @{ RepositoryTransferComment = '3: Перенос перед коллегой' }
Step 'commit'
Expect 'помещение признано' (Record).stage 'committed'
Expect 'найдена своя версия' (Record).committedVersion 2
$dump = Join-Path $Root 'после'; Op 'a-dump' $BaseA @('/DumpConfigToFiles', $dump, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
Expect 'версия коллеги не получена в рабочую базу' ([IO.File]::ReadAllText((Module $dump 'ПРТ_Сервер')).Contains('коллега-поверх')) $false
Step 'update-master' -ShowReport
Expect 'без своего пользователя вторая база не тронута' (@((Record).otherBases | ForEach-Object status) -join ',') 'failed'
[IO.File]::AppendAllText((Join-Path $Main '.dev.env'), "COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_USER=Проверка`r`nCOMPONENT_CHECKS_FOR_SECOND_REPOSITORY_PASSWORD=$StandSecret`r`n", $utf8)
Step 'update-master'
Expect 'повтор обновил только вторую базу' (@((Record).otherBases | ForEach-Object status) -join ',') 'updated'
Step 'complete' @{ RepositoryTransferMantis = 'skipped' }
Expect 'завершено' (Record).stage 'completed'
$script:RepositoryTransferTarget = $null
RepoLog 'история' $BaseA $Dev 1
