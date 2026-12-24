# The package transfer itself against the stand: a real project, an extension branch
# worktree, both repositories and infobases. Replaced: the platform path, the branch
# check evidence (Get-RepositoryTransferCheckedResult) and the helper restart.
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$Main = Join-Path $Root 'm'; $Task = Join-Path $Root 't'  # Git limits the byte length of its own paths
$E2EComponents = @(
    [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' }
    [ordered]@{ componentId = 'second'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/configs/b'; sourceInfoBasePath = $BaseB }
    [ordered]@{ componentId = 'checks'; kind = 'onec-extension'; sourceProvider = 'onec-storage'; path = "src/cfe/$Ext"; repositoryPath = $RepoExt; appliesTo = @('main', 'second') }
)
function StandGit([string]$Dir) { $o = & git.exe -C $Dir @args 2>&1; if ($LASTEXITCODE) { throw "git $args : $o" }; $o }
function Save-Env([string]$Dir) {
    [IO.File]::WriteAllLines((Join-Path $Dir '.dev.env'), [string[]]@("SOURCE_INFOBASE_PATH=$BaseA", 'INFOBASE_KIND=file', 'SOURCE_USES_REPOSITORY=false', 'IB_USER=', 'IB_PASSWORD=',
        "COMPONENT_CHECKS_REPOSITORY_USER=$Dev", "COMPONENT_CHECKS_REPOSITORY_PASSWORD=$StandSecret", 'COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_USER=Проверка', "COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_PASSWORD=$StandSecret", 'DESIGNER_DUMP_STABILITY_SECONDS=1'), $utf8)
}
function New-E2EProject {
    New-Item -ItemType Directory -Force -Path (Join-Path $Main '.agent-1c') | Out-Null
    StandGit $Main init --quiet -b master | Out-Null
    StandGit $Main config user.email stand@example.com; StandGit $Main config user.name Stand; StandGit $Main config core.autocrlf false; StandGit $Main config core.longpaths true
    [IO.File]::WriteAllText((Join-Path $Main '.agent-1c\project.json'), (([ordered]@{ schemaVersion = 1; sourceUsesRepository = $false; components = $E2EComponents }) | ConvertTo-Json -Depth 8), $utf8)
    [IO.File]::WriteAllText((Join-Path $Main '.gitignore'), ".dev.env`n.agent-1c/*`n!.agent-1c/project.json`nbuild/`nlogs/`n.tx/`n*.log`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $Main '.gitattributes'), "src/cf/** -text`nsrc/cfe/** -text`n", $utf8)
    Copy-Item -LiteralPath $SrcA -Destination (Join-Path $Main 'src\cf') -Recurse
    Save-Env $Main
    StandGit $Main add --all | Out-Null; StandGit $Main commit --quiet -m 'project' | Out-Null
}
function New-E2EBranch {
    $created = [string](StandGit $Main rev-parse HEAD)
    StandGit $Main worktree add --quiet -b itldev/perenos $Task master | Out-Null
    Save-Env $Task
    New-Item -ItemType Directory -Force -Path (Join-Path $Task '.agent-1c\dev-branches') | Out-Null
    $state = [ordered]@{ devBranchName = 'perenos'; safeDevBranchName = 'perenos'; devBranch = 'itldev/perenos'; devBranchKind = 'extension'; extensionName = $Ext; safeExtensionName = $Ext
        extensionInitializationStatus = 'ready'; initializationStatus = 'ready'; createdFromCommit = $created; worktreePath = $Task; mainWorktreePath = $Main; devBranchInfoBasePath = $BaseW; infoBaseKind = 'file' }
    [IO.File]::WriteAllText((Join-Path $Task '.agent-1c\dev-branches\perenos.json'), ($state | ConvertTo-Json -Depth 6), $utf8)
}
function Get-RepositoryTransferCheckedResult { param([object]$State, [switch]$AsIs)
    [pscustomobject]@{ cfPath = $script:StandCfe; sha256 = (Get-FileHash -LiteralPath $script:StandCfe -Algorithm SHA256).Hash.ToLowerInvariant(); manifestPath = "$script:StandCfe.manifest.json"; head = (Get-CurrentCommit)
        verification = [pscustomobject]@{ effectiveStatus = 'passed'; reason = ''; acceptanceRemaining = @(); isFreshPassed = $true; verificationModel = 'cumulative' }; decision = 'fresh-passed' } }
function Get-EnvValue { param([string]$Name, [object]$Default = $null) $v = [Environment]::GetEnvironmentVariable($Name, 'Process'); if ($v) { $v } else { $Default } }
# cfe-validate.ps1 of the pinned ai_rules_1c release, extracted next to the stands.
$script:ExtensionLifecycleToolRootOverride = Join-Path $repoRoot 'build\agent-artifacts\ext-transfer\tools\content\skills\1c-metadata-manage\tools\1c-cfe-manage\scripts'
function Restart-Agent1cFromMainWorktreeIfNeeded { param([string]$MainWorktreePath) }
function Write-AndSetRunUserReport { param([object]$Lines) $script:StandReport = Hide ($Lines -join "`n") }
function Set-RunStage { param([string]$Stage, [string]$Detail) $script:StandStage = $Stage }
function Set-RunFailureContext { param([string]$Category, [string]$RequiredAction) $script:StandAction = Hide $RequiredAction }

# Native launches of the package, with exit codes. $StandFault loses one launch:
# 'before' means that it never started, 'after' that only its answer was lost.
$StandFault = $null
$packageDesigner = ${function:Invoke-DesignerAttempt}
function Invoke-DesignerAttempt {
    param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs, [string]$User, [string]$Password, [object]$NativeEffectContract = $null, [object]$RestorationDuty = $null)
    $sw = [Diagnostics.Stopwatch]::StartNew(); $ok = $false
    $fault = if ($script:StandFault -and ($DesignerArgs -join ' ').Contains($script:StandFault.command)) { $script:StandFault } else { $null }
    if ($fault) { $script:StandFault = $null }
    if ($fault -and $fault.mode -eq 'before') { [Console]::WriteLine("      ОБРЫВ до запуска: $($fault.command)"); throw 'STAND_LOST: запуск потерян' }
    try { $r = & $packageDesigner -InfoBasePath $InfoBasePath -InfoBaseKind $InfoBaseKind -DesignerArgs $DesignerArgs -User $User -Password $Password; $ok = $true; if ($fault) { if ($fault.ContainsKey('then')) { & $fault.then }; throw 'STAND_LOST: ответ потерян' }; return $r }
    finally {
        $c = (Hide (($DesignerArgs | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' ')) -replace '/ConfigurationRepositoryF .*? /ConfigurationRepositoryN (\S+) /ConfigurationRepositoryP \S+', '[R:$1]'
        [Console]::WriteLine("      [$(Split-Path -Leaf $InfoBasePath)] $(if ($ok) { 'ok' } else { 'FAIL' })$(if ($fault) { ' (ответ потерян)' }) $([math]::Round($sw.Elapsed.TotalSeconds,1))s $($c.Substring(0, [Math]::Min(230, $c.Length)))")
    }
}
function Step([string]$Name, [hashtable]$P = @{}, [switch]$ShowReport) {
    $script:ProjectRoot = $Task; $script:StandAction = ''; $script:StandReport = ''; $script:RepositoryTransferTarget = $null
    foreach ($n in 'RepositoryTransferMode', 'RepositoryTransferDecidedBy', 'RepositoryTransferComment', 'RepositoryTransferSmoke', 'RepositoryTransferMantis', 'ComponentId') { Set-Variable -Name $n -Value $(if ($P.ContainsKey($n)) { $P[$n] } else { '' }) -Scope Script }
    $script:RepositoryTransferAsIs = [bool]$P['AsIs']; if ($Name -ne 'lock') { $script:RepositoryTransferStep = $Name }; $script:DevBranchName = ''
    Set-ProjectContext -Root $Task
    $sw = [Diagnostics.Stopwatch]::StartNew(); $script:StandError = ''
    try { if ($Name -eq 'lock') { Lock-ConfigRepositoryObjects 6> $null | Out-Null } else { Invoke-RepositoryTransfer 6> $null | Out-Null } } catch { $script:StandError = Hide $_.Exception.Message; $trace = Hide $_.ScriptStackTrace }
    $r = Record
    "== $Name $([math]::Round($sw.Elapsed.TotalSeconds))s stage=$(if ($r) { $r.stage })$(if ($script:StandError) { "`n   ERROR: $script:StandError`n   ACTION: $script:StandAction`n   $(($trace -split "`n")[0..2] -join ' | ')" })" | Out-Host
    if ($ShowReport) { ($script:StandReport -replace '(?m)^', '   | ') | Out-Host }
}
function Record { $s = Read-Utf8Text -Path (Join-Path $Task '.agent-1c\dev-branches\perenos.json') | ConvertFrom-Json; if ($s.PSObject.Properties['repositoryTransfer']) { $s.repositoryTransfer } }
function Expect([string]$What, $Actual, $Expected) { "$(if ("$Actual" -ceq "$Expected") { '   PASS' } else { '   FAIL' }) $What$(if ("$Actual" -cne "$Expected") { ": получено '$Actual', ожидалось '$Expected'" })" | Out-Host }
function Export-Candidate([string]$Name) {
    # What /itl-result does: load the branch files into the branch infobase and dump CFE.
    $files = Join-Path $Task "src\cfe\$Ext"
    Op "w-load-$Name" $BaseW @('/LoadConfigFromFiles', $files, '-Extension', $Ext, '-Format', 'Hierarchical') -Quiet
    Op "w-updatedb-$Name" $BaseW @('/UpdateDBCfg', '-Extension', $Ext) -Quiet
    $script:StandCfe = Join-Path $Root "$Name.cfe"
    Op "w-dump-$Name" $BaseW @('/DumpCfg', $script:StandCfe, '-Extension', $Ext) -Quiet
}
function Edit-Task([string]$Name, [scriptblock]$Change) { & $Change (Join-Path $Task "src\cfe\$Ext"); StandGit $Task add --all | Out-Null; StandGit $Task commit --quiet -m $Name | Out-Null }
