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
$source=Join-Path $out 'source'
git clone --quiet --no-checkout --no-hardlinks -- $root $source
if ($LASTEXITCODE) { throw 'Could not clone local sources.' }
git -C $source remote remove origin
if ($LASTEXITCODE) { throw 'Could not detach the local source remote.' }
git -C $source -c core.longpaths=true checkout --quiet --detach $head
if ($LASTEXITCODE) { throw 'Could not materialize the pinned source tree.' }
$templates=Join-Path $source 'templates'
foreach ($leaf in 'AGENTS.md','USER-RULES.md','root-contract.json','sections.json') {
    Copy-Item -LiteralPath (Join-Path $overlay $leaf) -Destination (Join-Path $templates "ai-rules-overlay/$leaf")
}
$policyPath=Join-Path $source '.agents/skills/1c-workflow/assets/scoped-memory-policy.json'
$policy=Get-Content $policyPath -Raw|ConvertFrom-Json
$memory=Get-Content (Join-Path $ForkRoot 'content/rules/project-memory.md') -Raw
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
$result=& (Join-Path $source 'scripts/test-ai-rules-overlay-lock.ps1') -AiRulesRoot $ForkRoot -WorkingDirectory (Join-Path $out 'lock-proof')
if ($result.status -cne 'passed' -or $result.commit -cne $forkCommit -or $result.decisions -ne $metadata.pathDecisions.Count) { throw 'Incomplete candidate verification.' }
[ordered]@{workflow=$head;fork=$forkCommit;gateway=$sha;catalogVersion=$pin.itlCodeMode.catalogVersion;compatibilityStatus='pending';decisions=$metadata.pathDecisions.Count;source=$source} | ConvertTo-Json
