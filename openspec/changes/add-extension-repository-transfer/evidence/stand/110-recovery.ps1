# X7, X8, X10, X11, X13: a colleague works in the same repository and every write of the
# transfer loses its launch or its answer once.
param([ValidateSet('colleague', 'run')][string]$Part = 'run')
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
if ($Part -eq 'colleague') {
    $first = Join-Path $Root 'исходное.cfe'
    Op 'dump-cfe' $BaseA @('/DumpCfg', $first, '-Extension', $Ext) -Quiet
    Op 'c-load' $BaseC @('/LoadCfg', $first, '-Extension', $Ext) -Quiet
    Op 'c-bind' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryBindCfg', '-Extension', $Ext, '-forceBindAlreadyBindedUser', '-forceReplaceCfg')) -Quiet
    Op 'c-update' $BaseC @('/UpdateDBCfg', '-Extension', $Ext) -Quiet
    return
}
$other = List 'коллега' @('CommonModule.ПРТ_Коллега')
function Invoke-Colleague([string]$Value) {
    $d = Join-Path $Root 'коллега'; Put (Module $d 'ПРТ_Коллега') (ModuleText $Value)
    Op "c-lock-$Value" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $other, '-Extension', $Ext)) -Quiet
    LoadPartial "c-load-$Value" $BaseC $d @((Module $d 'ПРТ_Коллега'))
    Op "c-commit-$Value" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryCommit', '-Objects', $other, '-comment', "Коллега $Value", '-Extension', $Ext)) -Quiet
    "   коллега поместил '$Value': exit=$($script:LastOp.exit)" | Out-Host
}
Edit-Task 'правка и удаление' {
    param($d)
    Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
    $cfg = Join-Path $d 'Configuration.xml'; $t = [IO.File]::ReadAllText($cfg)
    [IO.File]::WriteAllText($cfg, [regex]::Replace($t, '\s*<Catalog>ПРТ_Журнал</Catalog>', ''), $bom)
    Remove-Item -LiteralPath (Join-Path $d 'Catalogs') -Recurse -Force
}
Step 'lock' -ShowReport
Invoke-Colleague 'коллега1'
Export-Candidate 'кандидат1'
Step 'prepare' @{ RepositoryTransferMode = 'review' }
Expect 'отставший master получен, ветка просит обновления' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_BRANCH_BEHIND_REPOSITORY'
Expect 'версия коллеги в master' ([IO.File]::ReadAllText((Module (Join-Path $Main "src\cfe\$Ext") 'ПРТ_Коллега')).Contains('коллега1')) $true
StandGit $Task merge --quiet --no-edit master | Out-Null
# A change that the task does not own reaches only the CFE.
$foreign = Module (Join-Path $Task "src\cfe\$Ext") 'ITLСерверныйОбщийМодуль'; $kept = [IO.File]::ReadAllBytes($foreign)
[IO.File]::WriteAllText($foreign, [IO.File]::ReadAllText($foreign).TrimEnd() + "`r`n// посторонняя правка`r`n", $bom)
Export-Candidate 'кандидат2'
[IO.File]::WriteAllBytes($foreign, $kept)
Step 'prepare' @{ RepositoryTransferMode = 'review' } -ShowReport
$r = Record
Expect 'состав' (@($r.objects | Sort-Object) -join ',') 'ОбщийМодуль.ПРТ_Сервер,Справочник.ПРТ_Журнал'
Expect 'постороннее отличие показано' (@($r.excludedDifferences) -join ',') 'ОбщийМодуль.ITLСерверныйОбщийМодуль'
Step 'approve' @{ RepositoryTransferDecidedBy = 'human'; AsIs = $true }
$script:StandFault = @{ command = '/LoadConfigFromFiles'; mode = 'after' }
Step 'apply'
$script:StandFault = @{ command = '/UpdateDBCfg'; mode = 'before' }
Step 'apply'
Step 'apply'
Expect 'обрывы загрузки и обновления базы пройдены' (Record).stage 'applied'
Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'стенд' }
Invoke-Colleague 'коллега2'
Step 'commit' @{ RepositoryTransferComment = '2: Перенос с обрывом' }
if ((Record).stage -eq 'applied') { Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'повтор после версии коллеги' } }
# The version is created, the answer is lost and the author's captures stay.
$relock = { Op 'relock' $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', (Join-Path $Task '.agent-1c\dev-branches\perenos-repository-transfer\commit-objects.xml'), '-Extension', $Ext)) -Quiet; "   захваты автора оставлены: exit=$($script:LastOp.exit)" | Out-Host }
$script:StandFault = @{ command = '/ConfigurationRepositoryCommit'; mode = 'after'; then = $relock }
Step 'commit' @{ RepositoryTransferComment = '2: Перенос с обрывом' }
Step 'commit'
Expect 'помещение восстановлено' (Record).stage 'committed'
$script:StandFault = @{ command = '/DumpConfigToFiles'; mode = 'before' }
Step 'update-master'
Step 'update-master' -ShowReport
Expect 'master обновлён' (Record).stage 'master-updated'
Expect 'правка коллеги сохранена в master' ([IO.File]::ReadAllText((Module (Join-Path $Main "src\cfe\$Ext") 'ПРТ_Коллега')).Contains('коллега2')) $true
Expect 'посторонняя правка не попала в master' ([IO.File]::ReadAllText((Module (Join-Path $Main "src\cfe\$Ext") 'ITLСерверныйОбщийМодуль')).Contains('посторонняя')) $false
Expect 'удалённый справочник удалён' (Test-Path -LiteralPath (Join-Path $Main "src\cfe\$Ext\Catalogs")) $false
$own = List 'сервер' @('CommonModule.ПРТ_Сервер')
Op 'c-lock-own' $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $own, '-Extension', $Ext)) -Quiet
Expect 'объект задачи свободен для коллеги' $script:LastOp.exit 0
RepoLog 'история' $BaseA $Dev 1
