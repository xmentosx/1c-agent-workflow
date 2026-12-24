# X4, X5, X10, X12: a complete transfer of a changed module, a root property and a new object.
param([ValidateSet('setup', 'first', 'run')][string]$Part = 'run')
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
if ($Part -eq 'setup') {
    New-E2EProject
    New-Base $BaseW
    Op 'w-cf' $BaseW @('/LoadConfigFromFiles', $SrcA, '/UpdateDBCfg') -Quiet
    New-E2EBranch
    return
}
if ($Part -eq 'first') {
    Step 'lock'
    Expect 'первый захват сначала пополняет master' ($script:StandError -split ':')[0] 'LOCK_CONFIG_REPOSITORY_BRANCH_BEHIND'
    StandGit $Main log --oneline --stat | Select-Object -First 12
    StandGit $Task merge --quiet master | Out-Null
    return
}
Edit-Task 'правка' {
    param($d)
    Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
    $cfg = Join-Path $d 'Configuration.xml'; $t = [IO.File]::ReadAllText($cfg)
    $t = $t.Replace('<CommonModule>ПРТ_Коллега</CommonModule>', "<CommonModule>ПРТ_Коллега</CommonModule>`r`n`t`t`t<CommonModule>ПРТ_Новый</CommonModule>")
    [IO.File]::WriteAllText($cfg, ($t -replace '<Comment\s*/>', '<Comment>из задачи</Comment>'), $bom)
    $x = [IO.File]::ReadAllText((Join-Path $d 'CommonModules\ПРТ_Сервер.xml')).Replace('ПРТ_Сервер', 'ПРТ_Новый')
    Put (Join-Path $d 'CommonModules\ПРТ_Новый.xml') ([regex]::Replace($x, 'uuid="[0-9a-f-]+"', "uuid=`"$([guid]::NewGuid())`""))
    Put (Module $d 'ПРТ_Новый') (ModuleText 'новый')
}
Export-Candidate 'кандидат1'
Step 'lock' -ShowReport
Step 'prepare' @{ RepositoryTransferMode = 'review' } -ShowReport
$r = Record
Expect 'состав' (@($r.objects | Sort-Object) -join ',') 'ОбщийМодуль.ПРТ_Новый,ОбщийМодуль.ПРТ_Сервер'
Expect 'корень в составе' $r.rootRequired $true
Expect 'вне состава' (@($r.excludedDifferences) -join ',') ''
"   файлы: $(@($r.contentFiles | ForEach-Object { "$($_.name)[$(@($_.files.path) -join ', ')]" }) -join '; ')"
"   применимость: $(@($r.applicability | ForEach-Object { "$($_.componentId)=$($_.status) $($_.detail)" }) -join '; ')"
Step 'approve' @{ RepositoryTransferDecidedBy = 'human' }
Expect 'непроверенная конфигурация останавливает' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_TARGETS_UNCHECKED'
Step 'approve' @{ RepositoryTransferDecidedBy = 'human'; AsIs = $true }
Step 'apply' -ShowReport
if ($script:StandError) { Get-ChildItem -LiteralPath (Join-Path $Task '.agent-1c') -Recurse -Filter '*material.json' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) } }
Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'стенд' }
Step 'commit' @{ RepositoryTransferComment = '1: Перенос расширения' }
Step 'update-master' -ShowReport
Expect 'другая база' (@((Record).otherBases | ForEach-Object { "$($_.componentId)=$($_.status)" }) -join ',') 'second=updated'
Expect 'master изменил только расширение' (@(StandGit $Main -c core.quotepath=false diff --name-only 'HEAD~1' HEAD | ForEach-Object { ([string]$_ -split '/')[0..1] -join '/' } | Sort-Object -Unique) -join ',') 'src/cfe'
StandGit $Main -c core.quotepath=false diff --stat 'HEAD~1' HEAD
$against = @(StandGit $Main -c core.quotepath=false diff --name-only master itldev/perenos | Where-Object { $_ -notlike '*ConfigDumpInfo.xml' })
Expect 'master равен ветке' ($against -join ',') ''
Step 'complete' @{ RepositoryTransferMantis = 'skipped' } -ShowReport
$script:RepositoryTransferTarget = $null
RepoLog 'после-переноса' $BaseA $Dev 1
