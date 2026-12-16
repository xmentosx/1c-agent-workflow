#Requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ForkRoot,
    [Parameter(Mandatory)][string]$OutputRoot
)
# Prepare a disposable source projection only. Neither installed checkouts nor
# the approved package lock participate in candidate compilation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'scripts/git-path-list.ps1')
$homePath=Join-Path $root 'build/agent-artifacts'
$out=[IO.Path]::GetFullPath($OutputRoot)
$relative=[IO.Path]::GetRelativePath($homePath,$out).Replace('\','/')
if ($relative -cnotmatch '^[a-zA-Z0-9_-]+/tmp/[a-zA-Z0-9_-]+$' -or (Test-Path -LiteralPath $out)) {
    throw 'Select an unused build/agent-artifacts/<task>/tmp/<name> below this checkout.'
}
$cursor=Split-Path -Parent $out
while ($cursor -and $cursor -ine $root) {
    if ((Test-Path -LiteralPath $cursor) -and ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Use an unlinked scratch directory below the source tree.'
    }
    $cursor=Split-Path -Parent $cursor
}
$pin=(Get-Content (Join-Path $PSScriptRoot '../candidate-lock.json') -Raw|ConvertFrom-Json).dependencies
$sha=$pin.itlCodeMode.sha256
$exe=Join-Path $PSScriptRoot '../build/itl-code-mode.exe'
if ($pin.aiRules1c.compatibilityStatus -cne 'pending' -or $pin.aiRules1c.compatibilityCheckedAt -or
    $pin.itlCodeMode.rulesCommit -cne $pin.aiRules1c.commit -or
    $pin.itlCodeMode.catalogVersion -ne 1 -or $sha -cnotmatch '^[0-9a-f]{64}$' -or
    (Get-FileHash -LiteralPath $exe).Hash -ine $sha) {
    throw 'Build the exact pending pair with tools/itl-code-mode/build.ps1 before staging.'
}
foreach($repo in @($ForkRoot,$root)) {
    if (@(Get-RepositoryGitPathList -RepositoryRoot $repo -Arguments @('status','--porcelain=v1','-z','--untracked-files=all')).Count) {
        throw 'Use clean committed workflow and fork trees.'
    }
}
$forkCommit=git -C $ForkRoot rev-parse --verify HEAD
if ($LASTEXITCODE -or $forkCommit -cne $pin.aiRules1c.commit) { throw 'Wrong fork commit.' }
$head=git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -or $head -cnotmatch '^[a-f0-9]{40}$') { throw 'Cannot identify the workflow revision.' }
$overlay=Join-Path $PSScriptRoot 'overlay'
$metadata=Get-Content (Join-Path $overlay 'sections.json') -Raw|ConvertFrom-Json
if ($metadata.intakeUpstreamCommit -cne $pin.aiRules1c.upstreamCommit) { throw 'Wrong upstream ledger.' }
[void][IO.Directory]::CreateDirectory($out)
function Copy-CodeModeCandidateTree {
    param([string]$Repository, [string]$Destination, [string]$Commit)
    git clone --quiet --no-checkout --no-hardlinks --no-tags -- $Repository $Destination
    if ($LASTEXITCODE) { throw 'Could not clone local sources.' }
    git -C $Destination remote remove origin
    if ($LASTEXITCODE) { throw 'Could not detach the local source remote.' }
    git -C $Destination -c core.longpaths=true checkout --quiet --detach $Commit
    if ($LASTEXITCODE) { throw 'Could not materialize the pinned source tree.' }
}
$source=Join-Path $out 'source'
$fork=Join-Path $out 'rules'
Copy-CodeModeCandidateTree $root $source $head
Copy-CodeModeCandidateTree $ForkRoot $fork $forkCommit
$templates=Join-Path $source 'templates'
foreach ($leaf in 'AGENTS.md','USER-RULES.md','root-contract.json','sections.json') {
    Copy-Item -LiteralPath (Join-Path $overlay $leaf) -Destination (Join-Path $templates "ai-rules-overlay/$leaf")
}
$policyPath=Join-Path $source '.agents/skills/1c-workflow/assets/scoped-memory-policy.json'
$policy=Get-Content $policyPath -Raw|ConvertFrom-Json
$memory=Get-Content (Join-Path $fork 'content/rules/project-memory.md') -Raw
$clause=[regex]::Match($memory,'(?s)<!-- ITL-SCOPED-MEMORY-V1 -->\s*(.*?)\s*<!-- /ITL-SCOPED-MEMORY-V1 -->')
$bytes=[Text.Encoding]::UTF8.GetBytes($clause.Groups[1].Value.Replace("`r`n","`n"))
if (!$clause.Success -or [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ine $policy.clauseSha256) {
    throw 'The scoped-memory policy clause changed. Reconcile the policy owner before staging.'
}
$policy.rulesCandidateCommit=$forkCommit
$policy|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $policyPath -Encoding utf8NoBOM
$lockPath=Join-Path $templates 'dependency-lock.json'
$lock=Get-Content -Raw $lockPath|ConvertFrom-Json -DateKind String
$lock.dependencies.aiRules1c=$pin.aiRules1c
$lock.dependencies|Add-Member -NotePropertyName itlCodeMode -NotePropertyValue $pin.itlCodeMode -Force
$lock|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $lockPath -Encoding utf8NoBOM
# Check committed result bytes against all ledger entries. Upstream intake
# verification and release qualification are independent of this projection.
$result=& (Join-Path $source 'scripts/test-ai-rules-overlay-lock.ps1') -AiRulesRoot $fork -WorkingDirectory (Join-Path $out 'lock-proof')
if ($result.status -cne 'passed' -or $result.commit -cne $forkCommit -or $result.decisions -ne $metadata.pathDecisions.Count) { throw 'Incomplete candidate verification.' }
# Exercise the real pre-copy owner on a disposable project. Never grant a
# pending pair to the installer, even in this local checkout.
$check=& {
    $project=Join-Path $out 'package probe'
    $state=Join-Path $project '.agent-1c'
    [void][IO.Directory]::CreateDirectory($state)
    [void][IO.Directory]::CreateDirectory((Join-Path $project 'templates'))
    $baseline=Join-Path $root 'templates/dependency-lock.json'
    $installed=Join-Path $state 'dependency-lock.json'
    Copy-Item -LiteralPath $baseline -Destination $installed
    Copy-Item -LiteralPath $baseline -Destination (Join-Path $project 'templates/dependency-lock.json')
    Set-Content -LiteralPath (Join-Path $state 'project.json') -Value '{"catalogMode":"local","aiRules":{"tools":["codex"]}}' -Encoding utf8NoBOM
    $scripts=Join-Path $source '.agents/skills/1c-workflow/scripts'
    . (Join-Path $scripts 'agent-1c.ps1') -ProjectRoot $project -Action help *> $null
    . Import-ItlProductProject
    . (Join-Path $scripts 'lib/agent-1c.code-mode.ps1')
    foreach ($SkipAiRules in @($false,$true)) {
        try {
            Assert-WorkflowSourceAiRulesInstallable -SourceRoot $source
            throw 'Pending pair passed update preflight.'
        } catch { if ($_.Exception.Message -notlike 'ITL_CODE_MODE_PACKAGE:*') { throw } }
        Assert-WorkflowSourceAiRulesInstallable -SourceRoot $root
    }
    $SkipAiRules=$false
    # The artifact and disposable role projections have no client registration.
    $artifact=Install-ItlCodeModeArtifact -Dependencies $pin -SourcePath $exe
    $count=Get-AiRulesCandidateInstallInventoryCore -Checkout @{root=$fork} -Tools @('codex') -InspectCandidate {
        param($candidateRoot)
        $roles=New-ItlCodexRoleMaps $artifact.codexRoleHashes 'ITL qualification' $candidateRoot
        $actual=@(Get-ChildItem -LiteralPath (Join-Path $candidateRoot '.codex/agents') -Filter '*.toml' -File | ForEach-Object { '1c-'+$_.BaseName })
        if (!$actual.Count -or (Compare-Object @($roles.Keys) $actual -CaseSensitive)) { throw 'Incomplete Codex role inventory.' }
        $inputs=@(Get-ItlCodexRoleInputs @{roleMaps=$roles} -Verify -RoleRoot $candidateRoot)
        if ($inputs.Count -ne 2*$actual.Count) { throw 'Incomplete role inputs.' }
        $actual.Count
    }
    if ((Get-FileHash $installed).Hash -cne (Get-FileHash $baseline).Hash -or (Get-ItlCodeModeDependencies) -or
        (Test-Path -LiteralPath (Get-ItlManagedMcpStatePath)) -or (Test-Path -LiteralPath (Join-Path $project '.codex/config.toml'))) {
        throw 'Preflight changed the installed baseline or the client.'
    }
    [pscustomobject]@{roles=$count;binary=$artifact.path}
}
$proof=[ordered]@{workflow=$head;fork=$forkCommit;gateway=$sha;catalogVersion=$pin.itlCodeMode.catalogVersion
    compatibilityStatus='pending';decisions=$metadata.pathDecisions.Count;source=$source;rules=$fork;binary=$check.binary
    lockSha256=(Get-FileHash $lockPath).Hash.ToLowerInvariant();roles=$check.roles;pendingRejected=$true;installed=$false}
$json=$proof | ConvertTo-Json
$json | Set-Content -LiteralPath (Join-Path $out 'candidate-proof.json') -Encoding utf8NoBOM
$json
