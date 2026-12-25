# X9: the candidate is checked in the auxiliary contour of the second configuration
# before the commit: unsuitable, unavailable contour, then suitable.
param([ValidateSet('contour', 'update', 'run', 'finish')][string]$Part = 'run')
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
$BaseK = Join-Path $Root 'ИБ контура Б'
function Set-Contour([string]$Dir) {
    [IO.File]::AppendAllText((Join-Path $Dir '.dev.env'), "`r`nITL_AUX_CHECK_B_INFOBASE_KIND=file`r`nITL_AUX_CHECK_B_INFOBASE_PATH=$BaseK`r`nITL_AUX_CHECK_B_USER=`r`nITL_AUX_CHECK_B_PASSWORD=`r`n", $utf8)
}
function Contour { Set-ProjectContext -Root $Task; $script:ProjectRoot = $Task; Get-AuxiliaryContour -Name 'check-b' }
function Update-Contour {
    Set-ProjectContext -Root $Task; $script:ProjectRoot = $Task
    $script:Action = 'update-auxiliary-contour'; $script:AuxiliaryContourName = 'check-b'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { Update-AuxiliaryContour 6> $null | Out-Null; $problem = '' } catch { $problem = Hide $_.Exception.Message }
    "== update-auxiliary-contour $([math]::Round($sw.Elapsed.TotalSeconds))s $((Read-AuxiliaryContourState -Contour (Contour)).readinessStatus) $problem" | Out-Host
}
function Verdicts { @((Record).applicability | ForEach-Object { "$($_.componentId)=$($_.status)" }) -join ',' }
if ($Part -eq 'contour') {
    $config = [IO.File]::ReadAllText((Join-Path $Main '.agent-1c\project.json')) | ConvertFrom-Json
    $config | Add-Member -NotePropertyName auxiliaryContours -NotePropertyValue ([ordered]@{ 'check-b' = [ordered]@{ baseMode = 'attached-disposable'; configurationPath = 'src/configs/b'; extensions = @([ordered]@{ name = $Ext; path = "src/cfe/$Ext" }) } })
    [IO.File]::WriteAllText((Join-Path $Main '.agent-1c\project.json'), ($config | ConvertTo-Json -Depth 8), $utf8)
    New-Item -ItemType Directory -Force -Path (Join-Path $Main 'src\configs') | Out-Null
    Copy-Item -LiteralPath $SrcB -Destination (Join-Path $Main 'src\configs\b') -Recurse
    StandGit $Main add --all | Out-Null; StandGit $Main commit --quiet -m 'contour of the second configuration' | Out-Null
    StandGit $Task merge --quiet master | Out-Null
    Set-Contour $Main; Set-Contour $Task
    # The installed package carries this tool; the stand project does not.
    $tool = '.agents\skills\1c-workflow\tools\auto-update'
    [IO.File]::AppendAllText((Join-Path $Main '.git\info\exclude'), "/.agents/`n", $utf8)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $Task $tool)) | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot $tool) -Destination (Join-Path $Task $tool) -Recurse
    New-Base $BaseK
}
if ($Part -in @('contour', 'update')) { Update-Contour; return }
if ($Part -eq 'run') {
Edit-Task 'метод есть только в А' {
    param($d)
    $m = Module $d 'ITLСерверныйОбщийМодуль'
    Put $m ([IO.File]::ReadAllText($m).TrimEnd() + "`r`n`r`n&Вместо(`"ТолькоВА`")`r`nФункция ПРТ_ТолькоВА() Экспорт`r`n`r`n`tВозврат ПродолжитьВызов() + 1;`r`n`r`nКонецФункции`r`n")
}
Export-Candidate 'кандидат1'
Step 'lock'
Step 'prepare' @{ RepositoryTransferMode = 'review' } -ShowReport
Expect 'подходит только одной конфигурации' (Verdicts) 'main=passed,second=failed'
Expect 'метод назван' ([string](@((Record).applicability)[1].detail) -match 'ТолькоВА') $true
Expect 'контур не считается обновлённым' (Read-AuxiliaryContourState -Contour (Contour)).readinessStatus 'extension-candidate'
Step 'approve' @{ RepositoryTransferDecidedBy = 'human' }
Expect 'помещение остановлено' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_TARGETS_UNCHECKED'

Rename-Item -LiteralPath $BaseK -NewName 'ИБ контура Б недоступна'
Step 'prepare' @{ RepositoryTransferMode = 'review' }
Expect 'недоступная база не считается проверенной' (Verdicts) 'main=passed,second=unchecked'
"   причина: $(Hide (@((Record).applicability)[1].detail))"
Rename-Item -LiteralPath (Join-Path $Root 'ИБ контура Б недоступна') -NewName (Split-Path -Leaf $BaseK)

Edit-Task 'подходит обеим' {
    param($d)
    $m = Module $d 'ITLСерверныйОбщийМодуль'; Put $m ([regex]::Replace([IO.File]::ReadAllText($m), '(?s)\r?\n\r?\n&Вместо\("ТолькоВА"\).*$', "`r`n"))
    Put (Module $d 'ПРТ_Сервер') (ModuleText 'задача')
}
Export-Candidate 'кандидат2'
Step 'lock'
Step 'prepare' @{ RepositoryTransferMode = 'review' } -ShowReport
Expect 'подходит обеим конфигурациям' (Verdicts) 'main=passed,second=passed'
Step 'approve' @{ RepositoryTransferDecidedBy = 'human' }
Expect 'одобрено без принятия как есть' "$((Record).stage)$($script:StandError)" 'approved'
Step 'apply'
Step 'smoke' @{ RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'стенд' }
Step 'commit' @{ RepositoryTransferComment = '9: Проверено в двух конфигурациях' }
}
Step 'update-master' -ShowReport
Expect 'вторая база получила версию' (@((Record).otherBases | ForEach-Object { "$($_.componentId)=$($_.status)" }) -join ',') 'second=updated'
Update-Contour
Expect 'контур снова обновлён' (Read-AuxiliaryContourState -Contour (Contour)).readinessStatus 'ready'
$script:RepositoryTransferTarget = $null
RepoLog 'после-переноса' $BaseA $Dev 1
