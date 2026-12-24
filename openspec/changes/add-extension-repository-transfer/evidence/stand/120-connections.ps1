# X5, X14: wrong connections stop before any write and name the setting to correct.
param([ValidateSet('setup', 'run')][string]$Part = 'run')
. (Join-Path $PSScriptRoot 'e2e-lib.ps1')
$RepoOther = Join-Path $Root 'Другое хранилище'
if ($Part -eq 'setup') {
    # The colleague's infobase connects the same extension to another repository.
    Op 'c-load' $BaseC @('/LoadConfigFromFiles', $SrcE, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
    Op 'c-repo' $BaseC ((Repo $Dev $RepoOther) + @('/ConfigurationRepositoryCreate', '-Extension', $Ext)) -Quiet
    "другое хранилище: exit=$($script:LastOp.exit)"
    return
}
function Set-Project([scriptblock]$Change) {
    foreach ($d in $Main, $Task) {
        $p = Join-Path $d '.agent-1c\project.json'; $j = [IO.File]::ReadAllText($p) | ConvertFrom-Json
        & $Change (@($j.components | Where-Object componentId -eq 'checks')[0])
        [IO.File]::WriteAllText($p, ($j | ConvertTo-Json -Depth 8), $utf8)
    }
}
function Set-Setting([string]$Name, [string]$Value) {
    foreach ($d in $Main, $Task) { $p = Join-Path $d '.dev.env'; [IO.File]::WriteAllLines($p, [string[]]@(@([IO.File]::ReadAllLines($p) | Where-Object { -not $_.StartsWith("$Name=") }) + "$Name=$Value"), $utf8) }
}
Edit-Task 'правка' { param($d) Put (Module $d 'ПРТ_Сервер') (ModuleText 'подключения') }
Set-Setting 'COMPONENT_CHECKS_REPOSITORY_PASSWORD' 'неверный-пароль-стенда'
Step 'lock'
Expect 'неверный пароль' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_LOGIN_REJECTED'
Set-Setting 'COMPONENT_CHECKS_REPOSITORY_PASSWORD' $StandSecret
Set-Project { param($c) $c | Add-Member -NotePropertyName sourceInfoBasePath -NotePropertyValue $BaseC -Force }
Step 'lock'
Expect 'другое хранилище' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_STORAGE_MISMATCH'
Set-Project { param($c) $c | Add-Member -NotePropertyName sourceInfoBasePath -NotePropertyValue $BaseW -Force }
Step 'lock'
Expect 'расширения нет в базе' ($script:StandError -split ':')[0] 'REPOSITORY_TRANSFER_EXTENSION_MISSING'
Set-Project { param($c) $c.PSObject.Properties.Remove('sourceInfoBasePath') }
Step 'lock' -ShowReport
Expect 'та же команда продолжает работу' $script:StandError ''
$places = @(Get-ChildItem -LiteralPath $Main, $Task -Recurse -File -Force | Where-Object { $_.Name -ne '.dev.env' })
$leaks = @($places | Where-Object { $t = [IO.File]::ReadAllText($_.FullName); $t.Contains($StandSecret) -or $t.Contains('неверный-пароль-стенда') })
Expect "паролей нет в $($places.Count) файлах проекта" (@($leaks | ForEach-Object FullName) -join ',') ''
$runs = @(Get-ChildItem -LiteralPath $env:TEMP -File -Filter '1c-*.log' -ErrorAction SilentlyContinue | Where-Object { [IO.File]::ReadAllText($_.FullName).Contains($StandSecret) })
Expect 'паролей нет во временных журналах' $runs.Count 0
