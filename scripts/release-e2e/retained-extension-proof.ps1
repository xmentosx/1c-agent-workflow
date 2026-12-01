# Source delivery owns retained proof files. The Release runner only reads them.
function Get-RetainedExtensionDigest {
    param([object]$Value)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-DeliveryProofJson -InputObject $Value -Depth 20 -Compress))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Read-RetainedExtensionJson {
    param([string]$Path)
    return ConvertFrom-DeliveryProofJson -Json (Get-Content -LiteralPath $Path -Raw -Encoding UTF8)
}

function Get-RetainedExtensionArtifactIdentity {
    param([object]$Context)
    $archive = Get-E2EAdmissionValue (Get-E2EAdmissionValue $Context 'artifacts') 'vanessaAutomation'
    $package = Get-E2EAdmissionValue $Context 'managedPackage'
    $identity = [ordered]@{
        vanessaSha256 = [string](Get-E2EAdmissionValue $archive 'sha256')
        packageSha256 = [string](Get-E2EAdmissionValue $package 'sha256')
    }
    foreach ($hash in $identity.Values) { if ($hash -cnotmatch '^[a-f0-9]{64}$') { return $null } }
    return $identity
}

function Get-RetainedExtensionWorkload {
    param([object]$StageContext, [object]$Claim, [object]$Checkpoint, [object]$Readiness, [string]$PlatformPath)
    $copyRoot = [string]$Claim.copyRoot
    $artifacts = Get-RetainedExtensionArtifactIdentity $Readiness
    if (-not $artifacts -or -not [IO.Path]::IsPathRooted($PlatformPath) -or -not (Test-Path -LiteralPath $PlatformPath -PathType Leaf)) {
        throw 'Exact extension artifact or platform identity is missing.'
    }
    $platform = [ordered]@{
        path=[IO.Path]::GetFullPath($PlatformPath).ToLowerInvariant()
        executable=(Get-E2EAdmissionFileSha256 $PlatformPath)
        os=[Environment]::OSVersion.VersionString
    }
    $thinClient = Join-Path (Split-Path -Parent $PlatformPath) '1cv8c.exe'
    if (-not (Test-Path -LiteralPath $thinClient -PathType Leaf)) { throw 'Exact thin-client identity is missing.' }
    $platform['thinClient'] = Get-E2EAdmissionFileSha256 $thinClient

    $snapshot = $Checkpoint.snapshots.postConfig
    $state = $Checkpoint.stateFiles.postConfig
    $snapshotSha = [string]$snapshot.sha256
    if ($snapshotSha -cnotmatch '^[a-f0-9]{64}$') { throw 'Exact post-configuration snapshot identity is missing.' }
    Assert-E2EAdmissionFile -Path ([string]$state.stateCopyPath) -Sha256 ([string]$state.stateSha256) -Label 'post-configuration state'
    Assert-E2EAdmissionFile -Path ([string]$state.envCopyPath) -Sha256 ([string]$state.envSha256) -Label 'post-configuration environment'
    $mapping = @(@{from=$copyRoot; to='<fixture>'})
    $client = ConvertTo-QualificationFixtureContextValue (ConvertFrom-DeliveryProofJson -Json $StageContext.clientSelection) $mapping
    $stateIdentity = ConvertTo-QualificationFixtureContextValue (Read-RetainedExtensionJson $state.stateCopyPath) $mapping
    $envIdentity = @(foreach ($line in Get-Content -LiteralPath $state.envCopyPath -Encoding UTF8) {
        if ($line -match '^(?<key>[A-Za-z0-9_]+)=(?<value>.*)$') {
            $Matches.key + '=' + (ConvertTo-QualificationFixtureContextValue $Matches.value $mapping)
        } else { $line }
    })
    $stage = [ordered]@{}
    foreach ($name in $StageContext.Keys) { $stage[$name] = $StageContext[$name] }
    $stage.clientSelection = ConvertTo-DeliveryProofJson -InputObject $client -Depth 12 -Compress
    return [ordered]@{
        capsuleSha256 = [string]$Claim.capsuleSha256
        snapshotSha256 = $snapshotSha
        stageFingerprint = Get-E2EAdmissionStageFingerprint -Context $stage -Name 'extension-smoke'
        runnerSha256 = [string]$StageContext.runnerSha256
        admissionSha256 = Get-E2EAdmissionCanonicalTextSha256 -Path $PSCommandPath
        platform = $platform
        artifacts = $artifacts
        stateSha256 = Get-RetainedExtensionDigest $stateIdentity
        envSha256 = Get-RetainedExtensionDigest $envIdentity
    }
}

function Get-RetainedExtensionManifestPath {
    param([string]$CommonGit, [string]$Key)
    if ($Key -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid retained extension proof key.' }
    return Resolve-QualificationFixtureChild -Root $CommonGit -RelativePath "itl/evidence/v1/release.retained-extension-smoke/$Key/evidence.json"
}

function Read-RetainedExtensionEvidence {
    param([string]$CommonGit, [object]$InputIdentity, [object]$Observation)
    if ($null -eq $Observation) { return @{ reason='no previous Release observation' } }
    if ([string](Get-E2EAdmissionValue $Observation 'status') -cne 'passed') { return @{ reason='newer Release did not pass' } }
    $key = [string](Get-E2EAdmissionValue (Get-E2EAdmissionValue $Observation 'releaseE2E') 'retainedExtensionKey')
    if (-not $key) { return @{ reason='previous Release has no retained extension proof' } }
    try {
        $manifestPath = Get-RetainedExtensionManifestPath $CommonGit $key
        $manifest = Read-RetainedExtensionJson $manifestPath
        $producer = Get-E2EAdmissionValue $manifest 'candidate'
        $commit = [string](Get-E2EAdmissionValue $producer 'commit')
        $tree = [string](Get-E2EAdmissionValue $producer 'tree')
        if ($commit -cnotmatch '^[a-f0-9]{40}$' -or $tree -cnotmatch '^[a-f0-9]{40}$' -or
            [int]$manifest.schemaVersion -ne 1 -or [string]$manifest.kind -cne 'itl-delivery-stage-evidence' -or [string]$manifest.stageId -cne 'release.retained-extension-smoke' -or
            [string]$manifest.inputFingerprint -cne $key -or [string]$manifest.status -cne 'passed') { throw 'Invalid retained extension manifest.' }
        $qualification = $manifest.retainedExtension
        if ((Get-RetainedExtensionDigest $qualification.inputs) -cne (Get-RetainedExtensionDigest $InputIdentity)) {
            foreach ($name in $InputIdentity.Keys) {
                if ((Get-RetainedExtensionDigest (Get-E2EAdmissionValue $qualification.inputs $name)) -cne (Get-RetainedExtensionDigest $InputIdentity[$name])) {
                    return @{ reason="retained extension workload differs: $name" }
                }
            }
            return @{ reason='retained extension workload contract differs' }
        }
        if ((Get-RetainedExtensionDigest $qualification) -cne $key -or [string]$qualification.sourceCommit -cne $commit -or
            [string]$qualification.sourceTree -cne $tree) { throw 'Invalid retained extension qualification.' }
        $proof = Resolve-QualificationFixtureChild -Root (Split-Path -Parent $manifestPath) -RelativePath 'proof.json'
        $junit = Resolve-QualificationFixtureChild -Root (Split-Path -Parent $manifestPath) -RelativePath 'junit.xml'
        Assert-E2EAdmissionFile -Path $proof -Sha256 ([string]$qualification.evidenceSha256) -Label 'retained extension report'
        Assert-E2EAdmissionFile -Path $junit -Sha256 ([string]$qualification.junitSha256) -Label 'retained extension JUnit'
        if ([string]$manifest.proof.sha256 -cne [string]$qualification.evidenceSha256) { throw 'Retained extension hashes disagree.' }
        $capsule = [string]$InputIdentity.capsuleSha256
        if ($capsule -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid capsule identity.' }
        $claimPath = Resolve-QualificationFixtureChild -Root $CommonGit -RelativePath (
            'itl/evidence/fixture-cleanup/release-' + $capsule.Substring(0,12) + '-' + $commit.Substring(0,12) + '/qualification-fixture.json')
        $old = Read-RetainedExtensionJson $claimPath
        if ([int]$old.schemaVersion -ne 2 -or [string]$old.kind -cne 'itl-qualification-fixture-target' -or
            [string]$old.status -cne 'disposed' -or [string]$old.phase -cne 'Release' -or [string]$old.workflowCommonGit -ine $CommonGit -or
            [string]$old.candidateCommit -cne $commit -or [string]$old.capsuleSha256 -cne $capsule) {
            return @{ reason='producer fixture disposal is unproven' }
        }
        return @{ reason='matching retained extension workload'; path=$proof; junit=$junit; sourceCommit=$commit; sourceTree=$tree; key=$key; qualification=$qualification; copyRoot=[string]$old.copyRoot }
    } catch { return @{ reason='retained extension evidence is unavailable or invalid' } }
}

function Get-RetainedExtensionObservation {
    param([string]$CommonGit)
    $index = Read-DeliveryRunHotIndex -CommonGitDirectory $CommonGit
    if ([string]$index.status -cne 'ready') { return $null }
    # A failed or unclassified newer Release can hide an applicable stage
    # failure. Use the latest Release only, in the ledger's terminal order.
    return $index.index.entries | Where-Object mode -eq 'Release' |
        Sort-Object { ConvertTo-DeliveryUtcDateTime -Value $_.finishedAt } -Descending | Select-Object -First 1
}

function Get-E2ERetainedExtensionContext {
    if (-not $QualificationContextPath -or $ResumeMode -ne 'Auto') { return $null }
    $readiness = Read-RetainedExtensionJson $QualificationContextPath
    if ([string]$readiness.kind -cne 'itl-release-context' -or [string]$readiness.status -cne 'passed' -or
        [string]$readiness.repository.commit -cne $workflowCommit -or [string]$readiness.repository.tree -cne $workflowTree -or
        -not [bool]$readiness.repository.worktreeClean) { throw 'Current exact-candidate readiness is unproven.' }
    $common = Get-RepositoryCommonGitDirectory -RepositoryRoot $workflowRoot
    $claim = Read-RetainedExtensionJson (Get-QualificationFixtureClaimPath $ProjectRoot)
    $copyRoot = Split-Path -Parent $ProjectRoot
    if ([int]$claim.schemaVersion -ne 2 -or [string]$claim.kind -cne 'itl-qualification-fixture-target' -or
        [string]$claim.status -cne 'ready' -or [string]$claim.phase -cne 'Release' -or
        [string]$claim.workflowCommonGit -ine $common -or [string]$claim.candidateCommit -cne $workflowCommit -or
        [string]$claim.copyRoot -ine $copyRoot -or [string]$claim.projectRoot -ine $ProjectRoot -or
        [string]$claim.branchRoot -ine $worktreePath -or
        (Resolve-QualificationFixtureChild -Root $copyRoot -RelativePath 'branch') -ine $worktreePath) {
        throw 'Current Release copy ownership is unproven.'
    }
    Assert-E2EAdmissionFile -Path ([string]$claim.capsulePath) -Sha256 ([string]$claim.capsuleSha256) -Label 'Release capsule'
    $stage = Get-E2EStageAdmissionContext
    $stage['runnerSha256'] = $runnerSha256
    $platformSetting = @(Get-Content -LiteralPath $checkpoint.stateFiles.postConfig.envCopyPath -Encoding UTF8 | Where-Object { $_ -match '^PLATFORM_PATH=' })
    if ($platformSetting.Count -ne 1) { throw 'Explicit fixture platform path is unproven.' }
    $platform = ($platformSetting[0] -replace '^PLATFORM_PATH=', '').Trim().Trim('"')
    $inputs = Get-RetainedExtensionWorkload $stage $claim $checkpoint $readiness $platform
    return @{ common=$common; claim=$claim; inputs=$inputs }
}

function Find-E2ERetainedExtension {
    param([object]$Context)
    $record = Read-RetainedExtensionEvidence -CommonGit $Context.common -InputIdentity $Context.inputs `
        -Observation (Get-RetainedExtensionObservation $Context.common)
    if (-not $record['path']) { return $record }
    if ($record.copyRoot -ieq [string]$Context.claim.copyRoot) { return @{reason='retained copy is the current fixture'} }
    $sourceTree = (Invoke-RepositoryGit -RepositoryRoot $workflowRoot -Arguments @('rev-parse', "$($record.sourceCommit)^{tree}") -AllowFailure).stdout.Trim()
    if ($record.sourceTree -cne $sourceTree -or ($record.sourceCommit -cne $workflowCommit -and
        -not (Get-WorkflowContinuationProof -RepositoryRoot $workflowRoot -QualifiedCommit $record.sourceCommit -CurrentCommit $workflowCommit -CurrentTree $workflowTree))) {
        return @{reason='source continuation is unproven'}
    }
    Assert-E2EAdmissionFile -Path ([string]$checkpoint.snapshots.postConfig.path) -Sha256 $Context.inputs.snapshotSha256 -Label 'current post-configuration snapshot'
    return $record
}

function Add-E2ERetainedExtensionProducer {
    param([object]$Context, [object]$Evidence)
    if (-not $Context) { return }
    $report = [IO.Path]::GetFullPath([string]$Evidence.extensionUiReportPath)
    $prefix = $worktreePath.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    if (-not $report.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Extension JUnit is outside the owned branch.' }
    $relativePath = Join-Path $report.Substring($prefix.Length) 'junit.xml'
    $junit = Resolve-QualificationFixtureChild -Root $worktreePath -RelativePath $relativePath
    $sealed = Save-E2ECheckpointStageEvidence -Name 'retained-extension-junit' -SourcePath $junit
    $record = $checkpoint.stages.'extension-smoke'
    $producer = [ordered]@{
        sourceCommit=$workflowCommit; sourceTree=$workflowTree; inputs=$Context.inputs
        proofFinishedAt=[string]$record.proofFinishedAt; proofDurationMs=[int64]$record.proofDurationMs
        evidenceSha256=[string]$record.evidenceSha256; junitSha256=[string]$sealed.sha256
    }
    $record['retainedExtensionKey'] = Get-RetainedExtensionDigest $producer
    $record['retainedExtensionProducer'] = $producer
    $record['retainedExtensionJUnitPath'] = $sealed.path
    Write-E2ECheckpoint
}

function Import-E2ERetainedExtension {
    param([object]$Evidence)
    $report = Save-E2ECheckpointStageEvidence -Name 'extension-smoke' -SourcePath $Evidence.path
    $junit = Save-E2ECheckpointStageEvidence -Name 'retained-extension-junit' -SourcePath $Evidence.junit
    if ($report.sha256 -cne [string]$Evidence.qualification.evidenceSha256 -or
        $junit.sha256 -cne [string]$Evidence.qualification.junitSha256) { throw 'Retained extension proof changed during import.' }
    $checkpoint.stages['extension-smoke'] = [ordered]@{
        status='passed'; fingerprint=(Get-E2EStageFingerprint -Name 'extension-smoke')
        evidencePath=$report.path; evidenceSha256=$report.sha256; attempts=@(); error=''
        proofFinishedAt=[string]$Evidence.qualification.proofFinishedAt; proofDurationMs=[int64]$Evidence.qualification.proofDurationMs
        retainedExtensionKey=$Evidence.key; retainedExtensionSourceCommit=$Evidence.sourceCommit; retainedExtensionJUnitPath=$junit.path
    }
}
