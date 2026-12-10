# Candidate worktrees, qualification recovery, and develop/master delivery orchestration.
. (Join-Path $PSScriptRoot 'source-delivery-integrity.ps1')
. (Join-Path $PSScriptRoot 'source-proof-json.ps1')

function New-DeliveryWorktree {
    param([string]$StartPoint, [string]$Purpose)
    $id = [guid]::NewGuid().ToString("N")
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-source-$Purpose-$id")
    $branch = "itl/$Purpose-$id"
    [void](Invoke-DeliveryGit -Arguments @("worktree", "add", "--quiet", "-b", $branch, $path, $StartPoint))
    return [pscustomobject]@{ path = $path; branch = $branch }
}

function Remove-DeliveryWorktree {
    param([object]$Worktree)
    if (-not $Worktree) { return }
    $resolved = [System.IO.Path]::GetFullPath([string]$Worktree.path)
    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $resolved.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase) -or (Split-Path -Leaf $resolved) -notlike "itl-source-*") {
        throw "Refusing to remove unexpected delivery worktree path: $resolved"
    }
    [void](Invoke-DeliveryGit -Arguments @("worktree", "remove", "--force", $resolved) -AllowFailure)
    [void](Invoke-DeliveryGit -Arguments @("branch", "-D", [string]$Worktree.branch) -AllowFailure)
}

function Add-QueuedRangesToCandidate {
    param([string]$CandidateRoot, [object[]]$Entries, [string]$PublishedDevelop = '')
    if ($PublishedDevelop) { $Entries = @([pscustomobject]@{ id='published-develop'; head=$PublishedDevelop }) + @($Entries) }
    foreach ($entry in @($Entries)) {
        $already = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge-base", "--is-ancestor", [string]$entry.head, "HEAD") -AllowFailure
        if ($already.exitCode -eq 0) { continue }
        $message = "Merge registered develop queue '$([string]$entry.id)' at $([string]$entry.head)"
        $result = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--no-commit", "-m", $message, [string]$entry.head) -AllowFailure
        if ($result.exitCode -ne 0) {
            [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--abort") -AllowFailure)
            throw "Queued range '$($entry.id)' conflicts with the develop candidate at $($entry.head). Resolve it in its source task and register again."
        }

        $mergeHead = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "--verify", "MERGE_HEAD") -AllowFailure
        if ($mergeHead.exitCode -ne 0) { continue }

        $commitDate = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("show", "-s", "--format=%cI", [string]$entry.head)).stdout.Trim()
        $previousAuthorDate = [Environment]::GetEnvironmentVariable("GIT_AUTHOR_DATE", "Process")
        $previousCommitterDate = [Environment]::GetEnvironmentVariable("GIT_COMMITTER_DATE", "Process")
        try {
            $env:GIT_AUTHOR_DATE = $commitDate
            $env:GIT_COMMITTER_DATE = $commitDate
            $commit = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("commit", "--no-edit") -AllowFailure
        } finally {
            if ($null -eq $previousAuthorDate) { Remove-Item Env:GIT_AUTHOR_DATE -ErrorAction SilentlyContinue } else { $env:GIT_AUTHOR_DATE = $previousAuthorDate }
            if ($null -eq $previousCommitterDate) { Remove-Item Env:GIT_COMMITTER_DATE -ErrorAction SilentlyContinue } else { $env:GIT_COMMITTER_DATE = $previousCommitterDate }
        }
        if ($commit.exitCode -ne 0) {
            [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--abort") -AllowFailure)
            throw "Queued range '$($entry.id)' could not be committed into the deterministic develop candidate at $($entry.head)."
        }
    }
}

function Sync-LocalDevelopAfterPublish {
    $branch = Get-GitValue -Arguments @("branch", "--show-current")
    if ($branch -ne "develop") { return }
    Assert-CleanDeliveryWorktree
    [void](Invoke-DeliveryGit -Arguments @("fetch", $script:Remote, "develop"))
    $ff = Invoke-DeliveryGit -Arguments @("merge", "--ff-only", "$script:Remote/develop") -AllowFailure
    if ($ff.exitCode -ne 0) { throw "Remote develop was published, but local develop could not fast-forward. Inspect local-only commits before continuing." }
}

function Get-DevelopPublicationAttemptPath {
    return Join-Path (Get-DeliveryCommonGitDirectory) "itl\publication-attempts\develop.json"
}

function Assert-DevelopSourceControllerCompatibility {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot)
    $supervisor = Join-Path $CandidateRoot 'scripts/source-delivery-supervisor.ps1'
    if ($script:DeliveryCustomGateBoundary -and -not (Test-Path -LiteralPath $supervisor)) { return }
    $queuePath = Join-Path $CandidateRoot 'scripts/source-delivery-queue.ps1'
    $tokens=$null; $errors=$null
    if (-not (Test-Path -LiteralPath $queuePath)) { throw 'DELIVERY_CONTROLLER_PROTOCOL_INCOMPATIBLE: candidate has no source queue decoder. Preserve the published controller protocol while rolling back functional changes, register that repair and repeat PublishDevelop.' }
    $ast=[Management.Automation.Language.Parser]::ParseFile($queuePath,[ref]$tokens,[ref]$errors)
    $functions=@($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true))
    $cleanup=@($functions | Where-Object Name -eq 'Clear-PublishedQueueEntries')
    $compatible=$errors.Count -eq 0 -and @($functions | Where-Object Name -eq 'Get-SourceRegistrationSnapshot').Count -eq 1 -and
        @($functions | Where-Object Name -eq 'Try-AcceptSourceRegistration').Count -eq 1 -and $cleanup.Count -eq 1 -and
        @($cleanup[0].Body.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Entries' }).Count -eq 1
    if (-not $compatible) { throw "DELIVERY_CONTROLLER_PROTOCOL_INCOMPATIBLE: '$queuePath' cannot read and atomically update accepted candidates or clean only frozen entries. Keep the compatible published queue module in the functional rollback, register the repair, then repeat PublishDevelop. Candidate, registrations and existing proof were preserved." }
}

function Get-DeliveryTextSha256 {
    param([Parameter(Mandatory = $true)][string]$Text)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($algorithm.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace("-", "").ToLowerInvariant()
    } finally { $algorithm.Dispose() }
}

function Get-DeliveryFileIdentity {
    param([AllowEmptyString()][string]$Path)
    if (-not $Path) { return "none" }
    $resolved = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { return "$resolved|missing" }
    return "$resolved|$(Get-DeliveryFileSha256 -Path $resolved)"
}

function Get-DevelopPublicationEnvironmentIdentity {
    if (-not $E2EProjectRoot) { return "none" }
    $projectRoot = [IO.Path]::GetFullPath($E2EProjectRoot)
    if (-not (Test-Path -LiteralPath $projectRoot -PathType Container)) { return "$projectRoot|missing" }
    $standConfigPath = Join-Path $projectRoot ".agent-1c\release-e2e.json"
    $developRoot = ""
    if (Test-Path -LiteralPath $standConfigPath -PathType Leaf) {
        try {
            $standConfig = Get-Content -LiteralPath $standConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$standConfig.developWorktreePath) { $developRoot = [IO.Path]::GetFullPath([string]$standConfig.developWorktreePath) }
        } catch { $developRoot = "invalid" }
    }
    $repositories = @()
    foreach ($entry in @(
        [pscustomobject]@{ role = "master"; root = $projectRoot },
        [pscustomobject]@{ role = "develop"; root = $developRoot }
    )) {
        $head = "unavailable"; $trackedStatus = "unavailable"
        if ([string]$entry.root -and [string]$entry.root -ne "invalid" -and (Test-Path -LiteralPath ([string]$entry.root) -PathType Container)) {
            $headResult = Invoke-RepositoryGit -RepositoryRoot ([string]$entry.root) -Arguments @("rev-parse", "HEAD") -AllowFailure
            $statusResult = Invoke-RepositoryGit -RepositoryRoot ([string]$entry.root) -Arguments @("status", "--porcelain", "--untracked-files=no") -AllowFailure
            if ($headResult.exitCode -eq 0) { $head = $headResult.stdout.Trim() }
            if ($statusResult.exitCode -eq 0) {
                $trackedStatusText = [string]$statusResult.stdout
                $trackedStatus = if ($trackedStatusText.Length -eq 0) { "clean" } else { Get-DeliveryTextSha256 -Text $trackedStatusText }
            }
        }
        $repositories += [ordered]@{ role = [string]$entry.role; root = ([string]$entry.root).ToLowerInvariant(); head = $head; trackedStatusSha256 = $trackedStatus }
    }
    $identity = [ordered]@{
        schemaVersion = 1
        projectRoot = $projectRoot.ToLowerInvariant()
        clientSelection = Get-SourceE2EClientIdentity -ProjectRoot $projectRoot -AgentTarget ([string](Get-Variable -Name AgentTarget -ValueOnly -ErrorAction SilentlyContinue))
        projectConfig = Get-DeliveryFileIdentity -Path (Join-Path $projectRoot ".agent-1c\project.json")
        standConfig = Get-DeliveryFileIdentity -Path $standConfigPath
        devEnv = $(if (Test-Path -LiteralPath (Join-Path $projectRoot ".dev.env") -PathType Leaf) { Get-DeliveryStableDotEnvSha256 -Path (Join-Path $projectRoot ".dev.env") } else { "missing" })
        repositories = $repositories
    }
    return Get-DeliveryTextSha256 -Text ($identity | ConvertTo-Json -Depth 8 -Compress)
}

function Get-DeliveryComponentFinalizerIdentity {
    $path = if ($script:ComponentFinalizerScript) { $script:ComponentFinalizerScript } else { Join-Path $script:Root "scripts\source-delivery-component.ps1" }
    $identity = Get-DeliveryFileIdentity -Path $path
    if ($script:ComponentFinalizerScript) { return $identity }
    return Get-DeliveryCanonicalJsonSha256 -Value ([ordered]@{ component=$identity; statelessBuildContract=(Get-DeliveryFileIdentity -Path (Join-Path $script:Root 'scripts/client-mcp-build.ps1')); vanessaArchiveLookup=(Get-DeliveryFileIdentity -Path (Join-Path $script:Root 'scripts/vanessa-source-build-archive.ps1')) })
}

function Get-DeliveryCompatibilityPromoterIdentity {
    return Get-DeliveryFileIdentity -Path $script:CompatibilityPromoterScript
}

function Get-DependencyLockInstallability {
    param([AllowNull()][object]$Lock)

    if (-not $Lock) { return [pscustomobject]@{ installable = $true; aiRulesStatus = "not-applicable"; aiRulesRef = ""; blockers = @() } }
    $lock = $Lock
    $dependencies = $lock.dependencies
    if (-not $dependencies) { throw "Candidate dependency lock does not contain dependencies." }
    $blockers = @()
    foreach ($property in @($dependencies.PSObject.Properties)) {
        $statusProperty = $property.Value.PSObject.Properties["compatibilityStatus"]
        if (-not $statusProperty) { continue }
        $status = [string]$statusProperty.Value
        if ($status -cne "passed") {
            $blockers += [pscustomobject]@{ name = [string]$property.Name; status = $status }
        }
    }
    $aiRulesProperty = $dependencies.PSObject.Properties["aiRules1c"]
    $aiRules = if ($aiRulesProperty) { $aiRulesProperty.Value } else { $null }
    if ($aiRules -and -not $aiRules.PSObject.Properties["compatibilityStatus"]) {
        $blockers += [pscustomobject]@{ name = "aiRules1c"; status = "missing" }
    }
    $aiRulesStatus = if (-not $aiRules) { "not-applicable" } elseif ($aiRules.PSObject.Properties["compatibilityStatus"]) { [string]$aiRules.compatibilityStatus } else { "missing" }
    $aiRulesRef = if ($aiRules -and $aiRules.PSObject.Properties["ref"]) { [string]$aiRules.ref } else { "" }
    return [pscustomobject]@{
        installable = ($blockers.Count -eq 0)
        aiRulesStatus = $aiRulesStatus
        aiRulesRef = $aiRulesRef
        blockers = $blockers
    }
}

function Get-DevelopCandidateInstallability {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot)

    $lockPath = Join-Path $CandidateRoot "templates\dependency-lock.json"
    if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) { return Get-DependencyLockInstallability -Lock $null }
    return Get-DependencyLockInstallability -Lock (Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-DevelopCommitInstallability {
    param([Parameter(Mandatory = $true)][string]$Commit)

    $result = Invoke-DeliveryGit -Arguments @("show", "${Commit}:templates/dependency-lock.json") -AllowFailure
    if ($result.exitCode -ne 0) { return Get-DependencyLockInstallability -Lock $null }
    return Get-DependencyLockInstallability -Lock ($result.stdout | ConvertFrom-Json)
}

function Assert-DevelopCandidateInstallable {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot)

    $state = Get-DevelopCandidateInstallability -CandidateRoot $CandidateRoot
    if (-not [bool]$state.installable) {
        $detail = @($state.blockers | ForEach-Object { "$([string]$_.name)=$([string]$_.status)" }) -join ", "
        throw "Develop candidate is not installable because required dependency compatibility is not passed: $detail. Nothing may be pushed."
    }
    return $state
}

function Get-DevelopPromotionRef {
    param([Parameter(Mandatory = $true)][string]$Identity)
    return "refs/itl/develop-promotions/$Identity"
}

function Remove-DevelopPromotionRef {
    param([AllowEmptyString()][string]$Ref)
    if ($Ref) { [void](Invoke-DeliveryGit -Arguments @("update-ref", "-d", $Ref) -AllowFailure) }
}

function Get-DevelopCompatibilityQualificationPath {
    param([Parameter(Mandatory = $true)][string]$Tree)
    if ($Tree -notmatch '^[a-f0-9]{40}$') { throw "Invalid candidate tree for compatibility qualification: $Tree" }
    return Join-Path (Get-DeliveryCommonGitDirectory) ("itl\compatibility-qualifications\$Tree\full.json")
}

function Save-DevelopCompatibilityQualification {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot, [Parameter(Mandatory = $true)][string]$Tree, [string]$EnvironmentIdentity = "")
    $source = Join-Path $CandidateRoot "build\test-results\qualification\full.json"
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Full gate did not create reusable qualification file 'full.json'." }
    $target = Get-DevelopCompatibilityQualificationPath -Tree $Tree
    $environmentPath = Join-Path (Split-Path -Parent $target) "environment.txt"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
    $staging = "$target.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        # A stale environment binding must never outlive the record it describes.
        Remove-Item -LiteralPath $environmentPath -Force -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $source -Destination $staging -Force
        Move-Item -LiteralPath $staging -Destination $target -Force
        if ($EnvironmentIdentity) { [IO.File]::WriteAllText($environmentPath, $EnvironmentIdentity, [Text.UTF8Encoding]::new($false)) }
    } finally {
        Remove-Item -LiteralPath $staging -Force -ErrorAction SilentlyContinue
    }
    return $target
}

function Restore-DevelopCompatibilityQualification {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot, [Parameter(Mandatory = $true)][string]$Tree, [string]$EnvironmentIdentity = "")
    $source = Get-DevelopCompatibilityQualificationPath -Tree $Tree
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { return $false }
    if ($EnvironmentIdentity) {
        $environmentPath = Join-Path (Split-Path -Parent $source) "environment.txt"
        if (-not (Test-Path -LiteralPath $environmentPath -PathType Leaf)) { return $false }
        if ([IO.File]::ReadAllText($environmentPath, [Text.UTF8Encoding]::new($false)) -cne $EnvironmentIdentity) { return $false }
    }
    try {
        $qualification = Get-Content -LiteralPath $source -Raw -Encoding UTF8 | ConvertFrom-Json
        $head = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        if (-not (Test-WorkflowFullQualificationRecord $qualification) -or [string]$qualification.repository.commit -cne $head -or
            [string]$qualification.repository.tree -cne $Tree -or -not [bool]$qualification.repository.worktreeClean -or
            [int]$qualification.result.failed -ne 0 -or [int]$qualification.result.skipped -ne 0) { return $false }
    } catch { return $false }
    $targetRoot = Join-Path $CandidateRoot "build\test-results\qualification"
    New-Item -ItemType Directory -Force -Path $targetRoot | Out-Null
    Copy-Item -LiteralPath $source -Destination (Join-Path $targetRoot "full.json") -Force
    return $true
}

function Get-DevelopCompatibilityCheckedAt {
    # The promotion is a pure function of the queued candidate and its Full
    # evidence: the lock timestamp and the commit dates come from that evidence,
    # rounded up to the whole second the lock records, never from the clock.
    param([Parameter(Mandatory = $true)][string]$QualificationPath)
    $value = (Get-Content -LiteralPath $QualificationPath -Raw -Encoding UTF8 | ConvertFrom-Json).finishedAt
    if ($value -is [DateTime]) { $finished = ([DateTime]$value).ToUniversalTime() }
    elseif ($value -is [string] -and -not [string]::IsNullOrWhiteSpace($value)) {
        $finished = [DateTimeOffset]::Parse($value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).UtcDateTime
    } else { throw "Full qualification has no finishedAt; ai_rules compatibility cannot be promoted from it." }
    $whole = $finished.AddTicks(-($finished.Ticks % [TimeSpan]::TicksPerSecond))
    if ($whole -lt $finished) { $whole = $whole.AddSeconds(1) }
    return $whole.ToString("yyyy-MM-ddTHH:mm:ssZ", [Globalization.CultureInfo]::InvariantCulture)
}

function Restore-DevelopCompatibilityPromotion {
    param(
        [Parameter(Mandatory = $true)][string]$CandidateRoot,
        [Parameter(Mandatory = $true)][object]$Attempt,
        [Parameter(Mandatory = $true)][string]$QueuedCandidate
    )
    if (-not ($Attempt.PSObject.Properties.Name -contains "promotionCommit") -or -not [string]$Attempt.promotionCommit) { return $false }
    $promotionCommit = [string]$Attempt.promotionCommit
    $promotionRef = [string]$Attempt.promotionRef
    if ($promotionCommit -notmatch '^[a-f0-9]{40}$' -or -not $promotionRef) { throw "Recorded ai_rules compatibility promotion is invalid." }
    $refCommit = (Invoke-DeliveryGit -Arguments @("rev-parse", "--verify", $promotionRef) -AllowFailure)
    if ($refCommit.exitCode -ne 0 -or $refCommit.stdout.Trim() -cne $promotionCommit) { throw "Recorded ai_rules compatibility promotion ref is missing or changed: $promotionRef" }
    if ((Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge-base", "--is-ancestor", $QueuedCandidate, $promotionCommit) -AllowFailure).exitCode -ne 0) {
        throw "Recorded ai_rules compatibility promotion is not a descendant of the exact queued candidate."
    }
    $merge = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--ff-only", $promotionCommit) -AllowFailure
    if ($merge.exitCode -ne 0) { throw "Unable to restore the recorded ai_rules compatibility promotion." }
    return $true
}

function Invoke-DevelopCompatibilityPromotion {
    param(
        [Parameter(Mandatory = $true)][string]$CandidateRoot,
        [Parameter(Mandatory = $true)][object]$Attempt,
        [Parameter(Mandatory = $true)][string]$QueuedCandidate,
        [Parameter(Mandatory = $true)][string]$QueuedTree,
        [Parameter(Mandatory = $true)][string]$RemoteBefore
    )
    $state = Get-DevelopCandidateInstallability -CandidateRoot $CandidateRoot
    if ([bool]$state.installable) { return $false }
    $unsupported = @($state.blockers | Where-Object { [string]$_.name -cne "aiRules1c" -or [string]$_.status -cne "pending" })
    if ($unsupported.Count -gt 0 -or [string]$state.aiRulesStatus -cne "pending") {
        [void](Assert-DevelopCandidateInstallable -CandidateRoot $CandidateRoot)
    }
    if (-not (Test-Path -LiteralPath $script:CompatibilityPromoterScript -PathType Leaf)) {
        throw "ai_rules compatibility promoter is missing: $script:CompatibilityPromoterScript"
    }

    # The tree-keyed record bound to its environment owns reuse, so a replaced
    # attempt neither repeats Full nor changes the promotion inputs.
    $environmentIdentity = Get-DevelopPublicationEnvironmentIdentity
    $compatibilityQualificationRestored = Restore-DevelopCompatibilityQualification -CandidateRoot $CandidateRoot -Tree $QueuedTree -EnvironmentIdentity $environmentIdentity
    if (-not $compatibilityQualificationRestored) {
        Assert-DevelopPublicationStageMayRun -Attempt $Attempt -Stage "compatibility-qualification"
        try {
            Invoke-SourceGate -Mode "Full" -WorkingRoot $CandidateRoot -TargetBaseRef $RemoteBefore
            [void](Save-DevelopCompatibilityQualification -CandidateRoot $CandidateRoot -Tree $QueuedTree -EnvironmentIdentity $environmentIdentity)
            Clear-DevelopPublicationStageFailure -Attempt $Attempt -Stage "compatibility-qualification"
            Write-DevelopPublicationAttempt -Attempt $Attempt
        } catch {
            Register-DevelopPublicationStageFailure -Attempt $Attempt -Stage "compatibility-qualification" -Message $_.Exception.Message
            throw
        }
    }

    Assert-DevelopPublicationStageMayRun -Attempt $Attempt -Stage "compatibility-promotion"
    try {
        $qualificationPath = Join-Path $CandidateRoot "build\test-results\qualification\full.json"
        $checkedAt = Get-DevelopCompatibilityCheckedAt -QualificationPath $qualificationPath
        $promotionOutput = @(& $script:CompatibilityPromoterScript -RepositoryRoot $CandidateRoot -QualificationPath $qualificationPath -CheckedAt $checkedAt 6>&1)
        $status = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("status", "--porcelain", "--untracked-files=no")
        $unexpected = @($status.stdout -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '^ M templates/dependency-lock\.json$' })
        if ($unexpected.Count -gt 0) { throw "ai_rules compatibility promotion changed unexpected tracked paths: $($unexpected -join ', ')" }
        [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("add", "--", "templates/dependency-lock.json"))
        $revision = [int]((Get-Content -LiteralPath (Join-Path $CandidateRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json).dependencies.aiRules1c.downstreamRevision)
        $previousAuthorDate = [Environment]::GetEnvironmentVariable("GIT_AUTHOR_DATE", "Process")
        $previousCommitterDate = [Environment]::GetEnvironmentVariable("GIT_COMMITTER_DATE", "Process")
        try {
            $env:GIT_AUTHOR_DATE = $checkedAt
            $env:GIT_COMMITTER_DATE = $checkedAt
            $commit = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("commit", "-m", "chore: promote ai rules r$revision compatibility") -AllowFailure
        } finally {
            if ($null -eq $previousAuthorDate) { Remove-Item Env:GIT_AUTHOR_DATE -ErrorAction SilentlyContinue } else { $env:GIT_AUTHOR_DATE = $previousAuthorDate }
            if ($null -eq $previousCommitterDate) { Remove-Item Env:GIT_COMMITTER_DATE -ErrorAction SilentlyContinue } else { $env:GIT_COMMITTER_DATE = $previousCommitterDate }
        }
        if ($commit.exitCode -ne 0) { throw "Unable to commit the ai_rules compatibility promotion." }
        $promotionCommit = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        $promotionTree = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
        $promotionRef = Get-DevelopPromotionRef -Identity ([string]$Attempt.identity)
        [void](Invoke-DeliveryGit -Arguments @("update-ref", $promotionRef, $promotionCommit))
        $Attempt | Add-Member -NotePropertyName promotionSourceCandidate -NotePropertyValue $QueuedCandidate -Force
        $Attempt | Add-Member -NotePropertyName promotionCommit -NotePropertyValue $promotionCommit -Force
        $Attempt | Add-Member -NotePropertyName promotionRef -NotePropertyValue $promotionRef -Force
        $Attempt | Add-Member -NotePropertyName compatibilityPromoterIdentity -NotePropertyValue (Get-DeliveryCompatibilityPromoterIdentity) -Force
        $Attempt.candidate = $promotionCommit
        $Attempt.tree = $promotionTree
        $Attempt.phase = "candidate-built"
        Clear-DevelopPublicationStageFailure -Attempt $Attempt -Stage "compatibility-promotion"
        Write-DevelopPublicationAttempt -Attempt $Attempt
        [void](Assert-DevelopCandidateInstallable -CandidateRoot $CandidateRoot)
        return $true
    } catch {
        Register-DevelopPublicationStageFailure -Attempt $Attempt -Stage "compatibility-promotion" -Message $_.Exception.Message
        throw
    }
}

function Get-DevelopPublicationIdentity {
    param(
        [Parameter(Mandatory = $true)][string]$RemoteBefore,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Entries,
        [Parameter(Mandatory = $true)][string]$Candidate,
        [Parameter(Mandatory = $true)][string]$Tree
    )
    $queue = @($Entries | ForEach-Object { "$([string]$_.id)|$([string]$_.base)|$([string]$_.head)" }) -join "`n"
    $gateIdentity = Get-DeliveryFileIdentity -Path $script:GateScript
    $promoterIdentity = Get-DeliveryCompatibilityPromoterIdentity
    return Get-DeliveryTextSha256 -Text (@(
        "remote=$($script:Remote)", "remoteBefore=$RemoteBefore", "candidate=$Candidate", "tree=$Tree",
        "requireRelease=$([bool]$RequireRelease)", "gate=$gateIdentity", "promoter=$promoterIdentity", "queue=$queue"
    ) -join "`n")
}

function Read-DevelopPublicationAttempt {
    $path = Get-DevelopPublicationAttemptPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $attempt = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([int]$attempt.schemaVersion -ne 1) { return $null }
        return $attempt
    } catch { return $null }
}

function Write-DevelopPublicationAttempt {
    param([Parameter(Mandatory = $true)][object]$Attempt)
    $target = Get-DevelopPublicationAttemptPath
    $parent = Split-Path -Parent $target
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $Attempt.updatedAt = [DateTime]::UtcNow.ToString("o")
    $temp = Join-Path $parent ("develop." + [guid]::NewGuid().ToString("N") + ".tmp")
    [IO.File]::WriteAllText($temp, (($Attempt | ConvertTo-Json -Depth 12) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temp -Destination $target -Force
}

function Remove-DevelopPublicationAttempt {
    Remove-Item -LiteralPath (Get-DevelopPublicationAttemptPath) -Force -ErrorAction SilentlyContinue
}

function Get-DevelopPublicationPhaseRank {
    param([AllowEmptyString()][string]$Phase)
    switch ($Phase) {
        "candidate-built" { return 0 }
        "develop-qualified" { return 1 }
        "release-qualified" { return 2 }
        "component-finalized" { return 3 }
        "remote-pushed" { return 4 }
        default { return -1 }
    }
}

function Set-DevelopPublicationPhase {
    param([Parameter(Mandatory = $true)][object]$Attempt, [Parameter(Mandatory = $true)][string]$Phase)
    $Attempt.phase = $Phase
    Write-DevelopPublicationAttempt -Attempt $Attempt
}

function Clear-DevelopPublicationStageFailure {
    param([Parameter(Mandatory = $true)][object]$Attempt, [Parameter(Mandatory = $true)][string]$Stage)
    $Attempt.failures = @($Attempt.failures | Where-Object { [string]$_.stage -ne $Stage })
    Write-DevelopPublicationAttempt -Attempt $Attempt
}

function Register-DevelopPublicationStageFailure {
    param(
        [Parameter(Mandatory = $true)][object]$Attempt,
        [Parameter(Mandatory = $true)][string]$Stage,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$FailureIdentity = "",
        [string]$FailureClass = ""
    )
    # Candidate worktree names are intentionally random on every retry. Remove
    # that run-local token so the same owning failure opens the circuit breaker.
    $normalizedMessage = $Message.Trim() -replace '(?i)itl-source-publish-develop-[a-f0-9]{32}', 'itl-source-publish-develop-<attempt>'
    if (-not [string]::IsNullOrWhiteSpace($FailureIdentity)) { $normalizedMessage = $FailureIdentity }
    $signature = Get-DeliveryTextSha256 -Text $normalizedMessage
    $class = if ($FailureClass) { $FailureClass } else { Get-DeliveryFailureClass -Message $Message -Stage $Stage }
    $failures = @($Attempt.failures)
    $existing = $failures | Where-Object { [string]$_.stage -eq $Stage -and [string]$_.signature -eq $signature } | Select-Object -First 1
    if ($existing) {
        $existing.count = [int]$existing.count + 1
        $existing.lastFailedAt = [DateTime]::UtcNow.ToString("o")
        $existing.message = $Message
        $existing | Add-Member -NotePropertyName failureClass -NotePropertyValue $class -Force
    } else {
        $failures += [pscustomobject]@{ stage = $Stage; failureClass = $class; signature = $signature; count = 1; lastFailedAt = [DateTime]::UtcNow.ToString("o"); message = $Message }
    }
    $Attempt.failures = $failures
    Write-DevelopPublicationAttempt -Attempt $Attempt
}

function Register-DevelopPublicationGateFailure {
    # Develop and Release gates fail with the same "exit code 1, see <log>"
    # message; the run record of that gate supplies identity and class.
    param([Parameter(Mandatory = $true)][object]$Attempt, [Parameter(Mandatory = $true)][string]$Stage, [Parameter(Mandatory = $true)][string]$Message)
    $gate = Get-Variable -Name DeliveryLastRunFailure -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($gate -and [string]$gate.mode -eq $Stage) {
        Register-DevelopPublicationStageFailure -Attempt $Attempt -Stage $Stage -Message $Message -FailureIdentity ([string]$gate.identity) -FailureClass ([string]$gate.failureClass)
    } else {
        Register-DevelopPublicationStageFailure -Attempt $Attempt -Stage $Stage -Message $Message
    }
}

function Assert-DevelopPublicationStageMayRun {
    param([Parameter(Mandatory = $true)][object]$Attempt, [Parameter(Mandatory = $true)][string]$Stage)
    # A machine-side failure (budget spent waiting for memory, busy port) says
    # nothing about the candidate; only repeated owner failures block a retry.
    $blocked = @($Attempt.failures | Where-Object { [string]$_.stage -eq $Stage -and [int]$_.count -ge 2 -and [string]$_.failureClass -ne 'environment' } | Sort-Object lastFailedAt -Descending | Select-Object -First 1)
    if ($blocked.Count -eq 0) { return }
    if ($RetryBlockedStage) {
        Clear-DevelopPublicationStageFailure -Attempt $Attempt -Stage $Stage
        return
    }
    # The circuit breaker is unchanged for nondeterministic failures; the
    # diagnosis it asks for is the unstable test or its environment instead.
    $diagnosis = if ([string]$blocked[0].failureClass -ceq 'nondeterministic') { ' The last failure passed alone in an isolated rerun: diagnose and fix the unstable test or its environment, not the product, before the supervised retry.' } else { '' }
    throw "Publication stage '$Stage' produced the same failure twice for this exact candidate. Automatic retry is blocked. Fix or inspect the owner first; pass -RetryBlockedStage only for an explicit supervised retry.$diagnosis Last error: $([string]$blocked[0].message)"
}

function New-DevelopPublicationAttempt {
    param(
        [Parameter(Mandatory = $true)][string]$Identity,
        [Parameter(Mandatory = $true)][string]$RemoteBefore,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Entries,
        [Parameter(Mandatory = $true)][string]$Candidate,
        [Parameter(Mandatory = $true)][string]$Tree,
        [AllowNull()][object]$ComponentPlan
    )
    $now = [DateTime]::UtcNow.ToString("o")
    $attempt = [pscustomobject]@{
        schemaVersion = 1; sourceRegistrationProtocol = 1; identity = $Identity; remote = $script:Remote; remoteBefore = $RemoteBefore
        candidate = $Candidate; tree = $Tree; requireRelease = [bool]$RequireRelease; phase = "candidate-built"
        gateIdentity = (Get-DeliveryFileIdentity -Path $script:GateScript)
        componentFinalizerIdentity = (Get-DeliveryComponentFinalizerIdentity)
        compatibilityPromoterIdentity = (Get-DeliveryCompatibilityPromoterIdentity)
        queue = @($Entries | ForEach-Object { [pscustomobject]@{ id = [string]$_.id; base = [string]$_.base; head = [string]$_.head } })
        componentPlan = $ComponentPlan; componentPublication = $null; failures = @(); startedAt = $now; updatedAt = $now
    }
    $operation = Get-Variable -Name ActiveOperation -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($operation -and $operation.PSObject.Properties['publication']) {
        $attempt | Add-Member -NotePropertyName publicationTrace -NotePropertyValue $operation.publication.trace
    }
    Write-DevelopPublicationAttempt -Attempt $attempt
    return $attempt
}

function Restore-PriorDevelopPublicationQualification {
    param(
        [Parameter(Mandatory = $true)][string]$CandidateRoot,
        [AllowNull()][object]$PriorAttempt,
        [Parameter(Mandatory = $true)][string]$Candidate,
        [Parameter(Mandatory = $true)][string]$Tree
    )
    if (-not $PriorAttempt -or (Get-DevelopPublicationPhaseRank -Phase ([string]$PriorAttempt.phase)) -lt 1) { return $false }
    $qualifiedCommit = [string]$PriorAttempt.candidate
    $qualifiedTree = [string]$PriorAttempt.tree
    if ($qualifiedCommit -notmatch '^[a-f0-9]{40}$' -or $qualifiedTree -notmatch '^[a-f0-9]{40}$') { return $false }
    try {
        $continuation = Get-WorkflowContinuationProof -RepositoryRoot $CandidateRoot -QualifiedCommit $qualifiedCommit -CurrentCommit $Candidate -CurrentTree $Tree
        if (-not $continuation -or @($continuation.scopes) -contains "develop") { return $false }
        return Restore-DeliveryQualification -CandidateRoot $CandidateRoot -Tree $qualifiedTree
    } catch { return $false }
}

function Test-ExactPassedDeliveryRun {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("Develop", "Release")][string]$Mode,
        [Parameter(Mandatory = $true)][string]$Candidate,
        [Parameter(Mandatory = $true)][string]$Tree,
        [Parameter(Mandatory = $true)][DateTime]$NotBefore,
        [string[]]$ReleaseCapability = @(), [switch]$Latest
    )
    $runRoot = Join-Path (Get-DeliveryCommonGitDirectory) "itl\runs"
    if (-not (Test-Path -LiteralPath $runRoot -PathType Container)) { return $false }
    foreach ($file in @(Get-ChildItem -LiteralPath $runRoot -File -Filter "*.json" | Sort-Object Name -Descending)) {
        try {
            $run = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$run.mode -cne $Mode) { continue }
            if ([string]$run.commit -cne $Candidate -or [string]$run.tree -cne $Tree) { continue }
            if ((ConvertTo-DeliveryUtcDateTime -Value $run.startedAt) -lt $NotBefore.ToUniversalTime()) { continue }
            if ([string]$run.status -cne "passed" -or [int]$run.exitCode -ne 0) {
                if ($Latest) { return $false }
                continue
            }
            if ($Mode -eq "Release" -and @($ReleaseCapability).Count -gt 0) {
                $qualifiedCapabilities = @($run.releaseCapabilities | ForEach-Object { [string]$_ })
                if (@($ReleaseCapability | Where-Object { $qualifiedCapabilities -cnotcontains [string]$_ }).Count -gt 0) {
                    if ($Latest) { return $false }
                    continue
                }
            }
            return $true
        } catch { continue }
    }
    return $false
}

function Get-PublishedDevelopRunForRelease {
    param([string]$Candidate, [string]$Tree)
    $history = Read-DeliveryRunHotIndex
    if ([string]$history.status -cne 'ready') { return $null }
    try {
        $latest = $history.index.entries | Where-Object { $_.mode -ceq 'Develop' -and $_.tree -ceq $Tree } |
            Sort-Object { ConvertTo-DeliveryUtcDateTime -Value $_.finishedAt } -Descending | Select-Object -First 1
        if (-not $latest -or [string]$latest.id -cnotmatch '^[a-f0-9]{32}$' -or
            [string]$latest.commit -cne $Candidate -or [string]$latest.status -cne 'passed' -or [int]$latest.exitCode -ne 0) { return $null }
        return $latest
    } catch { return $null }
}

function Complete-InterruptedDevelopPublication {
    param([Parameter(Mandatory = $true)][string]$RemoteBefore)
    $attempt = Read-DevelopPublicationAttempt
    if (-not $attempt -or (Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 3) { return $null }
    $publishedCommit = [string]$attempt.candidate
    if ($publishedCommit -cne $RemoteBefore -and
        (Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',$publishedCommit,$RemoteBefore) -AllowFailure).exitCode -ne 0) { return $null }
    foreach ($entry in @($attempt.queue)) {
        if ((Invoke-DeliveryGit -Arguments @("merge-base", "--is-ancestor", [string]$entry.head, $RemoteBefore) -AllowFailure).exitCode -ne 0) { return $null }
    }
    $publishedTree = Get-GitValue -Arguments @("rev-parse", "$publishedCommit^{tree}")
    if ($publishedTree -ne [string]$attempt.tree) { return $null }
    $installability = Get-DevelopCommitInstallability -Commit $publishedCommit
    if (-not [bool]$installability.installable) { throw "Published develop is not installable; recovery will not report success." }
    if (-not $script:ComponentFinalizerScript) {
        [void](Assert-DeliveryOwnedAssetsPublished -CandidateRoot $script:Root -CandidateCommit $publishedCommit)
    }
    Use-DeliveryPublicationTrace -Attempt $attempt
    if ($publishedCommit -ceq $RemoteBefore) {
        Add-DeliveryPublicationObservation -Channel develop -Commit $publishedCommit -Recovered
    }
    Clear-PublishedQueueEntries -PublishedCommit $RemoteBefore -Entries @($attempt.queue)
    Sync-LocalDevelopAfterPublish
    $retainAttempt = (Get-Variable -Name RetainDevelopPublicationAttempt -Scope Script -ErrorAction SilentlyContinue) -and $script:RetainDevelopPublicationAttempt
    if (-not $retainAttempt) {
        if ($attempt.PSObject.Properties.Name -contains "promotionRef") { Remove-DevelopPromotionRef -Ref ([string]$attempt.promotionRef) }
        Remove-DevelopPublicationAttempt
    }
    return [pscustomobject]@{
        status = "published"; branch = "develop"; commit = $publishedCommit; tree = $publishedTree; remoteHead = $RemoteBefore
        developPublished = $true; dependenciesInstallable = $true; masterReleased = $false
        aiRulesCompatibility = [string]$installability.aiRulesStatus
        releaseQualified = [bool]$attempt.requireRelease
        releaseCapabilities = $(if ($attempt.PSObject.Properties.Name -contains "releaseCapabilities") { @($attempt.releaseCapabilities) } else { @() })
        fullReleaseQualified = $(if ($attempt.PSObject.Properties.Name -contains "fullReleaseRequested") { [bool]$attempt.fullReleaseRequested } else { $false })
        componentPublication = $attempt.componentPublication; recovered = $true
        qualificationStartedAt = [string]$attempt.startedAt
        qualificationTiming = Get-DeliveryQualificationTimingSummary -Tree $publishedTree -NotBefore (ConvertTo-DeliveryUtcDateTime -Value $attempt.startedAt)
    }
}

function Resolve-DeliveryFrozenRepairs {
    param([object]$Attempt,[string[]]$Selectors,[switch]$Continuation)
    $selected=@();$ids=@()
    $snapshot=if(-not $Continuation){Get-SourceRegistrationSnapshot}else{$null}
    foreach($selector in $Selectors){
        if($selector -cnotmatch '^([a-z0-9][a-z0-9._-]*)@([a-f0-9]{40})$'){throw 'DELIVERY_FROZEN_REPAIR_INVALID: pin each registered repair as queue-id@40-character-head.'}
        $id=$Matches[1];$head=$Matches[2]
        if($id -cin $ids){throw 'DELIVERY_FROZEN_REPAIR_DUPLICATE'}
        $ids+=@($id)
        if($Continuation){
            if(@($Attempt.queue|Where-Object{[string]$_.id -ceq $id -and [string]$_.head -ceq $head}).Count -ne 1){throw 'DELIVERY_FROZEN_REPAIR_SCOPE_CHANGED: continue the exact accepted replacement plan.'}
            continue
        }
        if($id -cin @($Attempt.queue.id)){throw 'DELIVERY_FROZEN_REPAIR_REPLACES_MEMBER: original frozen base/head pairs cannot be replaced.'}
        $entry=@($snapshot.entries|Where-Object{[string]$_.id -ceq $id -and [string]$_.head -ceq $head})
        if($entry.Count -ne 1 -or [string]$entry[0].base -cne [string]$Attempt.candidate){throw 'DELIVERY_FROZEN_REPAIR_NOT_REGISTERED: the exact repair must be registered against the original frozen candidate.'}
        $selected+=@($entry[0])
    }
    if(-not $Continuation){
        foreach($entry in $selected){
            if((Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$Attempt.candidate,[string]$entry.head) -AllowFailure).exitCode -ne 0){throw 'DELIVERY_FROZEN_REPAIR_BASE_CHANGED'}
            foreach($other in @($snapshot.entries|Where-Object{[string]$_.id -cnotin $ids})){
                if((Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$other.head,[string]$entry.head) -AllowFailure).exitCode -eq 0 -and
                    (Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$other.head,[string]$Attempt.candidate) -AllowFailure).exitCode -ne 0){
                    throw 'DELIVERY_FROZEN_REPAIR_CONTAINS_LATER_QUEUE: the repair carries an unselected later registration.'
                }
            }
        }
    }
    return $selected
}

function Publish-AccumulatedDevelop {
    # A deferral round continues the original operation and its budget.
    $continuedFrom = Get-Variable -Name DeliveryOperationStartedAt -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $operationStartedAt = if ($continuedFrom) { [DateTime]$continuedFrom } else { [DateTime]::UtcNow }
    $script:DeliveryPreservedCandidate = $null
    $script:DeliveryFailedPesterFiles = @()
    $fullReleaseRequested = [bool]$RequireRelease
    Assert-CleanDeliveryWorktree
    [void](Invoke-DeliveryGit -Arguments @("fetch", $script:Remote, "develop"))
    $remoteBefore = Get-GitValue -Arguments @("rev-parse", "$script:Remote/develop")
    $entries = @(Get-QueueEntries)
    $acceptedEntries = @($entries)
    $interrupted = Complete-InterruptedDevelopPublication -RemoteBefore $remoteBefore
    if ($interrupted) { return $interrupted }
    $frozenAttempt = Read-DevelopPublicationAttempt
    $timedAttempt = $frozenAttempt
    # Only a pinned plan freezes queue membership. A checkpoint that failed
    # before pinning one holds no qualification, so a re-registered fix must
    # reach the next candidate; an unchanged queue still resumes its circuit.
    if ($frozenAttempt -and -not $Replan -and -not $ResumePlan -and
        -not ($frozenAttempt.PSObject.Properties['planId'] -and [string]$frozenAttempt.planId) -and
        (Get-DevelopPublicationPhaseRank -Phase ([string]$frozenAttempt.phase)) -eq 0) {
        $unplannedPath = Get-DevelopPublicationAttemptPath
        $unplannedArchive = Join-Path (Split-Path -Parent $unplannedPath) 'replaced/unplanned'
        New-Item -ItemType Directory -Force -Path $unplannedArchive | Out-Null
        $unplannedArchive = Join-Path $unplannedArchive ((Get-DeliveryFileSha256 -Path $unplannedPath)+'.json')
        if (-not (Test-Path -LiteralPath $unplannedArchive)) { Copy-Item -LiteralPath $unplannedPath -Destination $unplannedArchive }
        $frozenAttempt = $null
    }
    $frozenPlan = $null
    $replacementOriginal = $null
    $replacementArchive = ''
    $replacementAccepted = $false
    $repairEntries=@()
    $originalAttemptBytes = if ($frozenAttempt) { [IO.File]::ReadAllBytes((Get-DevelopPublicationAttemptPath)) } else { $null }
    if ($Replan) {
        if ($Replan -notmatch '^[a-f0-9]{64}$' -or -not $frozenAttempt) { throw 'DELIVERY_REPLAN_INVALID: name the active plan shown by Status; its checkpoint and queue were preserved.' }
        $replacementPlanPath = Join-Path (Get-DeliveryPlanRoot) "$Replan.json"
        $replacementPlan = Get-Content -LiteralPath $replacementPlanPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ((Get-DeliveryCanonicalJsonSha256 -Value (Get-DeliveryPlanIdentity -Plan $replacementPlan)) -cne $Replan) { throw "DELIVERY_REPLAN_INVALID: original immutable plan identity is invalid at '$replacementPlanPath'; checkpoint and proof were preserved." }
        if ($ReplanQueueScope -eq 'Frozen') {
            if ([string]$frozenAttempt.planId -ceq $Replan) {
                if ($ReplanCheckpointSha256 -notmatch '^[a-f0-9]{64}$' -or
                    (Get-DeliveryFileSha256 -Path (Get-DevelopPublicationAttemptPath)) -cne $ReplanCheckpointSha256) {
                    throw 'DELIVERY_REPLAN_CHECKPOINT_CHANGED: original checkpoint changed during supervisor transfer; repeat the same Frozen Replan after inspecting Status.'
                }
                foreach ($trustedCommit in @([string]$replacementPlan.supervisor.commit, [string]$script:DeliverySupervisorCommit)) {
                    if ((Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',$trustedCommit,$remoteBefore) -AllowFailure).exitCode -ne 0) {
                        throw 'DELIVERY_RESUME_SUPERVISOR_UNTRUSTED: frozen recovery authority is not an ancestor of freshly fetched published develop; original checkpoint and queue were preserved.'
                    }
                }
                if (-not $replacementPlan.PSObject.Properties['queue']) { throw 'DELIVERY_FROZEN_REPLAN_IDENTITY: Frozen requires immutable queue membership; the historical plan and checkpoint were preserved.' }
                $expectedQueue = @($replacementPlan.queue | Sort-Object id | ForEach-Object { "$($_.id)|$($_.base)|$($_.head)" }) -join "`n"
                $actualQueue = @($frozenAttempt.queue | Sort-Object id | ForEach-Object { "$($_.id)|$($_.base)|$($_.head)" }) -join "`n"
                if (-not $replacementPlan.PSObject.Properties['queue'] -or $expectedQueue -cne $actualQueue -or
                    [string]$replacementPlan.candidate.commit -cne [string]$frozenAttempt.candidate -or
                    [string]$replacementPlan.candidate.tree -cne [string]$frozenAttempt.tree -or
                    (Get-GitValue -Arguments @('rev-parse', "$($frozenAttempt.candidate)^{tree}")) -cne [string]$frozenAttempt.tree) {
                    throw 'DELIVERY_FROZEN_REPLAN_IDENTITY: original checkpoint does not match its immutable plan; checkpoint and queue were preserved.'
                }
                foreach ($entry in @($frozenAttempt.queue)) {
                    if ((Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$entry.head,[string]$frozenAttempt.candidate) -AllowFailure).exitCode -ne 0) {
                        throw 'DELIVERY_FROZEN_REPLAN_IDENTITY: original candidate does not contain every frozen queue head.'
                    }
                }
            } elseif (-not $frozenAttempt.PSObject.Properties['replanQueueScope'] -or [string]$frozenAttempt.replanQueueScope -cne 'Frozen') {
                throw 'DELIVERY_REPLAN_CHECKPOINT_CHANGED: replacement queue scope differs; continue the active plan shown by Status.'
            }
        } elseif ($frozenAttempt.PSObject.Properties['replanQueueScope'] -and [string]$frozenAttempt.replanQueueScope -ceq 'Frozen' -and
            (-not $frozenAttempt.PSObject.Properties['planId'] -or [string]$frozenAttempt.planId -cne $Replan)) {
            throw 'DELIVERY_REPLAN_SCOPE_CHANGED: repeat this replacement with -ReplanQueueScope Frozen.'
        }
        if($FrozenRepair.Count){
            $repairEntries=@(Resolve-DeliveryFrozenRepairs -Attempt $frozenAttempt -Selectors $FrozenRepair -Continuation:([string]$frozenAttempt.planId -cne $Replan))
        }
        if ($frozenAttempt.PSObject.Properties['planId'] -and [string]$frozenAttempt.planId -ceq $Replan) {
            $replacementOriginal = $frozenAttempt
            $attemptPath = Get-DevelopPublicationAttemptPath
            $archiveRoot = Join-Path (Split-Path -Parent $attemptPath) "replaced/$Replan"
            New-Item -ItemType Directory -Force -Path $archiveRoot | Out-Null
            $replacementArchive = Join-Path $archiveRoot ((Get-DeliveryFileSha256 -Path $attemptPath)+'.json')
            if (-not (Test-Path -LiteralPath $replacementArchive)) { Copy-Item -LiteralPath $attemptPath -Destination $replacementArchive }
            $frozenAttempt = $null
        } elseif (-not $frozenAttempt.PSObject.Properties['replacesPlanId'] -or [string]$frozenAttempt.replacesPlanId -cne $Replan) {
            throw "DELIVERY_REPLAN_CHECKPOINT_CHANGED: active plan differs from '$Replan'; continue the active plan shown by Status."
        }
    }
    if ($ResumePlan) {
        $frozenPlan = Get-Content -LiteralPath (Join-Path (Get-DeliveryPlanRoot) "$ResumePlan.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        if ((Get-DeliveryCanonicalJsonSha256 -Value (Get-DeliveryPlanIdentity -Plan $frozenPlan)) -cne $ResumePlan) { throw "Saved delivery plan identity is invalid. The queue and checkpoint were preserved; inspect source-delivery Status before resuming the original plan." }
        if ($Action -eq 'PublishDevelop' -and -not $frozenAttempt -and
            (Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$frozenPlan.candidate.commit,$remoteBefore) -AllowFailure).exitCode -eq 0) {
            return [pscustomobject]@{
                status='already-reachable'; branch='develop'; commit=[string]$frozenPlan.candidate.commit
                tree=[string]$frozenPlan.candidate.tree; remoteHead=$remoteBefore; planId=$ResumePlan
                developPublished=$true; masterReleased=$false; qualificationStatus='not-revalidated'
            }
        }
        if ($frozenPlan.PSObject.Properties['queue']) { $entries = @($frozenPlan.queue) }
        else { $entries = @($entries | Where-Object { (Invoke-DeliveryGit -Arguments @('merge-base','--is-ancestor',[string]$_.head,[string]$frozenPlan.candidate.commit) -AllowFailure).exitCode -eq 0 }) }
        if ($frozenAttempt -and $frozenAttempt.PSObject.Properties['planId'] -and [string]$frozenAttempt.planId -cne $ResumePlan) {
            throw "A different publication checkpoint is active. Finish its plan '$([string]$frozenAttempt.planId)' with the same publication action before starting plan '$ResumePlan'; both plans and all registrations were preserved."
        }
    } elseif ($frozenAttempt) { $entries = @($frozenAttempt.queue) }
    if ($Action -eq 'PublishDevelop' -and $frozenAttempt -and [string]$frozenAttempt.remoteBefore -cne $remoteBefore) {
        throw "DELIVERY_REMOTE_MOVED: frozen base '$([string]$frozenAttempt.remoteBefore)', current origin/develop '$remoteBefore'. The original checkpoint and proof were preserved. Review remote movement, then repeat the same PublishDevelop options with -Replan '$([string]$frozenAttempt.planId)'."
    }
    if ($entries.Count -eq 0 -and -not $frozenPlan) { throw "There are no registered develop changes to publish." }
    Use-DeliveryPublicationTrace -Attempt $timedAttempt

    $worktree = $null
    $deliverySucceeded = $false
    $deliveryPlan = $null
    $candidateResourceId = ""
    try {
        $startPoint = $remoteBefore
        if ($frozenAttempt -and [string]$frozenAttempt.remoteBefore -ceq $remoteBefore) {
            $startPoint = if ($frozenAttempt.PSObject.Properties['queuedCandidate']) { [string]$frozenAttempt.queuedCandidate } elseif ($frozenAttempt.PSObject.Properties['promotionSourceCandidate']) { [string]$frozenAttempt.promotionSourceCandidate } else { [string]$frozenAttempt.candidate }
        } elseif ($frozenPlan) { $startPoint = [string]$frozenPlan.candidate.commit }
        elseif ($replacementOriginal -and $ReplanQueueScope -eq 'Frozen') {
            $entries = @($replacementOriginal.queue)+@($repairEntries)
            # The exact validated original candidate also retains its owned
            # compatibility promotion; later accepted candidates are excluded.
            $startPoint = [string]$replacementOriginal.candidate
        } elseif (-not $frozenAttempt) {
            $snapshot = Get-SourceRegistrationSnapshot
            $entries = @(Get-PublishableQueueEntries -Entries @($snapshot.entries))
            # The accumulated registration candidate contains deferred ranges;
            # without them the candidate is rebuilt from published develop.
            $startPoint = if ($entries.Count -lt @($snapshot.entries).Count) { [string]$snapshot.remoteBefore } else { Get-SourceRegistrationStartPoint -Snapshot $snapshot }
            if ($entries.Count -eq 0) { throw "DELIVERY_QUEUE_ALL_DEFERRED: every registered change is deferred; Status names each reason and its re-registration continuation." }
        }
        $worktree = New-DeliveryWorktree -StartPoint $startPoint -Purpose "publish-develop"
        Add-QueuedRangesToCandidate -CandidateRoot $worktree.path -Entries $entries -PublishedDevelop $remoteBefore
        $queuedTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
        $queuedCandidate = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        $attemptIdentity = Get-DevelopPublicationIdentity -RemoteBefore $remoteBefore -Entries $entries -Candidate $queuedCandidate -Tree $queuedTree
        $attempt = Read-DevelopPublicationAttempt
        $priorAttempt = $attempt
        if ($replacementOriginal) { $attempt = $null }
        if ($attempt -and -not $ResumePlan -and -not $Replan -and [string]$attempt.identity -ne $attemptIdentity -and $attempt.PSObject.Properties.Name -contains "promotionRef") {
            Remove-DevelopPromotionRef -Ref ([string]$attempt.promotionRef)
        }
        $promotionRestored = $false
        if ($attempt -and [string]$attempt.identity -eq $attemptIdentity) {
            $promotionRestored = Restore-DevelopCompatibilityPromotion -CandidateRoot $worktree.path -Attempt $attempt -QueuedCandidate $queuedCandidate
        }
        $candidateTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
        $candidate = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        Assert-DevelopSourceControllerCompatibility -CandidateRoot $worktree.path
        $componentPlan = Get-OwnedComponentPublicationPlan -CandidateRoot $worktree.path -CandidateCommit $candidate
        $componentReleaseCapabilities = @(Get-DeliveryPublicationReleaseCapabilities -CandidateRoot $worktree.path -BaseCommit $remoteBefore -QueuedCommit $queuedCandidate -ComponentPlan $componentPlan)
        if ($componentReleaseCapabilities.Count -gt 0 -and -not $fullReleaseRequested) {
            Write-Verbose "Owned components and the queued changes require exact-candidate Release capabilities '$($componentReleaseCapabilities -join ',')'; PublishDevelop added only those capabilities to the plan."
        }
        $RequireRelease = [bool]($fullReleaseRequested -or $componentReleaseCapabilities.Count -gt 0)
        [void](Assert-ComponentPublicationFinalizerPreflight -CandidateRoot $worktree.path -CandidateCommit $candidate -Plan $componentPlan)
        if (-not $attempt -or [string]$attempt.identity -ne $attemptIdentity) {
            $attempt = New-DevelopPublicationAttempt -Identity $attemptIdentity -RemoteBefore $remoteBefore -Entries $entries -Candidate $candidate -Tree $candidateTree -ComponentPlan $componentPlan
        } elseif ($attempt.PSObject.Properties.Name -contains "componentPlan") {
            $attempt.componentPlan = $componentPlan
        } else {
            $attempt | Add-Member -NotePropertyName componentPlan -NotePropertyValue $componentPlan
        }
        $attempt | Add-Member -NotePropertyName queuedCandidate -NotePropertyValue $queuedCandidate -Force
        if ($Replan) { $attempt | Add-Member -NotePropertyName replacesPlanId -NotePropertyValue $Replan -Force }
        if ($ReplanQueueScope -eq 'Frozen') { $attempt | Add-Member -NotePropertyName replanQueueScope -NotePropertyValue 'Frozen' -Force }
        $attempt.candidate = $candidate
        $attempt.tree = $candidateTree
        $preCleanup = Get-Variable -Name DeliveryPreOperationCleanup -ValueOnly -ErrorAction SilentlyContinue
        if ($preCleanup -and [string]$preCleanup.status -ceq 'completed') {
            $attempt | Add-Member -NotePropertyName preOperationCleanup -NotePropertyValue $preCleanup -Force
        }
        Write-DevelopPublicationAttempt -Attempt $attempt

        $prePromotionInstallability = Get-DevelopCandidateInstallability -CandidateRoot $worktree.path
        if (-not $promotionRestored -and [string]$prePromotionInstallability.aiRulesStatus -eq "pending") {
            [void](Invoke-DevelopCompatibilityPromotion -CandidateRoot $worktree.path -Attempt $attempt -QueuedCandidate $queuedCandidate -QueuedTree $queuedTree -RemoteBefore $remoteBefore)
            $candidateTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
            $candidate = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD")).stdout.Trim()
            $componentPlan = Get-OwnedComponentPublicationPlan -CandidateRoot $worktree.path -CandidateCommit $candidate
            $componentReleaseCapabilities = @(Get-DeliveryPublicationReleaseCapabilities -CandidateRoot $worktree.path -BaseCommit $remoteBefore -QueuedCommit $queuedCandidate -ComponentPlan $componentPlan)
            $RequireRelease = [bool]($fullReleaseRequested -or $componentReleaseCapabilities.Count -gt 0)
            [void](Assert-ComponentPublicationFinalizerPreflight -CandidateRoot $worktree.path -CandidateCommit $candidate -Plan $componentPlan)
            $attempt.componentPlan = $componentPlan
            $attempt.candidate = $candidate
            $attempt.tree = $candidateTree
            Write-DevelopPublicationAttempt -Attempt $attempt
        }
        [void](Resolve-DeliveryPlanAiRulesSource -CandidateRoot $worktree.path)
        $standReadyBeforePlan = $false
        # Once a plan is frozen, do not repair drift before comparing its inputs.
        # An unplanned checkpoint always prepares. A pinned earlier plan (a Replan
        # that built a new candidate) prepares only when the stand owner finds a
        # root without this candidate's workflow package; gate-moved branch heads
        # alone are not re-admitted here.
        if (-not $frozenPlan) {
            $preparation = Get-DeliveryStandPreparation -CandidateRoot $worktree.path -BaseCommit $remoteBefore -RequireRelease:$RequireRelease
            $priorPlanPinned = $priorAttempt -and $priorAttempt.PSObject.Properties['planId'] -and [string]$priorAttempt.planId
            if (-not $priorPlanPinned -or ($preparation -and $preparation.requiresWorkflowUpdate)) {
                if (-not $Replan) { $replacementAccepted = $true }
                Invoke-DeliveryStandPreparation -CandidateRoot $worktree.path -Preparation $preparation -Attempt $attempt -RequireRelease:$RequireRelease
                if ($RequireRelease) { Assert-DeliveryReleaseStandReady -CandidateRoot $worktree.path }
                $standReadyBeforePlan = $true
            }
        }
        $customGate = [bool]$script:DeliveryCustomGateBoundary
        $deliveryPlan = Invoke-DeliveryCandidatePlanCalculation -CandidateRoot $worktree.path -BaseCommit $remoteBefore -CandidateCommit $candidate -CandidateTree $candidateTree -RequireRelease:$fullReleaseRequested -ReleaseCapability $componentReleaseCapabilities -AllowCustomGateFixture:$customGate
        $completedPreparation = if ($attempt.PSObject.Properties['standPreparation']) { $attempt.standPreparation } else { $null }
        Add-DeliveryPreparationEstimate -Plan $deliveryPlan -CompletedPreparation $completedPreparation
        if (-not $frozenPlan -or $frozenPlan.PSObject.Properties['queue']) { Set-DeliveryPlanQueue -Plan $deliveryPlan -Entries $entries }
        $invalidEvidence = @(if ($Action -eq 'PublishDevelop') { Get-DeliveryPlanInvalidEvidence -Plan $deliveryPlan })
        if ($replacementOriginal -and $invalidEvidence.Count -eq 0) {
            $priorIdentity = Get-DeliveryPlanIdentity -Plan $replacementPlan
            $nextIdentity = Get-DeliveryPlanIdentity -Plan $deliveryPlan
            $priorIdentity.Remove('replacesPlanId'); $nextIdentity.Remove('replacesPlanId')
            $priorIdentity.Remove('replanQueueScope'); $nextIdentity.Remove('replanQueueScope')
            if ((Get-DeliveryCanonicalJsonSha256 -Value $priorIdentity) -ceq (Get-DeliveryCanonicalJsonSha256 -Value $nextIdentity)) {
                throw "DELIVERY_REPLAN_INPUTS_UNCHANGED: plan '$Replan' still has the same candidate, owner inputs and valid evidence. Continue its original publication; after diagnosing a repeated stage failure use -RetryBlockedStage, rather than replacing its circuit breaker."
            }
        }
        if ($attempt.PSObject.Properties['replacesPlanId']) {
            $deliveryPlan | Add-Member -NotePropertyName replacesPlanId -NotePropertyValue ([string]$attempt.replacesPlanId) -Force
            if ($attempt.PSObject.Properties['replanQueueScope']) { $deliveryPlan | Add-Member -NotePropertyName replanQueueScope -NotePropertyValue ([string]$attempt.replanQueueScope) -Force }
            $deliveryPlan.planId = Get-DeliveryCanonicalJsonSha256 -Value (Get-DeliveryPlanIdentity -Plan $deliveryPlan)
        }
        $deliveryPlanPath = Save-DeliveryQualityPlan -Plan $deliveryPlan
        $candidateResourceId = Register-DeliveryResource -PlanId ([string]$deliveryPlan.planId) -Kind "candidate-worktree" -Owner "source-delivery" -Identity ([ordered]@{ path=$worktree.path; branch=$worktree.branch; candidate=$candidate }) -State "active"
        # Pin a first plan even when its long-budget approval is still pending.
        # A mismatched existing plan keeps its original checkpoint bytes.
        if ($Action -eq 'PublishDevelop' -and (-not $priorAttempt -or -not $priorAttempt.PSObject.Properties['planId'] -or -not [string]$priorAttempt.planId)) {
            $attempt | Add-Member -NotePropertyName planId -NotePropertyValue ([string]$deliveryPlan.planId) -Force
            $attempt | Add-Member -NotePropertyName planPath -NotePropertyValue $deliveryPlanPath -Force
            Write-DevelopPublicationAttempt -Attempt $attempt
            $replacementAccepted = $true
        }
        Assert-DeliveryQualityPlanMayRun -Plan $deliveryPlan
        # The resumed plan is unchanged, but it froze queue heads. Without any
        # qualified phase, resuming only reruns the gate that failed; when an entry
        # was re-registered since, that repeats an already fixed failure: stop before
        # any gate and name the replan. A plan with qualified phases continues them
        # and leaves later registrations to the next publication. Changed inputs were
        # reported above; a Frozen-scope replacement keeps its own contract.
        if ($Action -eq 'PublishDevelop' -and -not $Replan -and $frozenAttempt -and $frozenAttempt.PSObject.Properties['planId'] -and [string]$frozenAttempt.planId -and
            (Get-DevelopPublicationPhaseRank -Phase ([string]$frozenAttempt.phase)) -eq 0 -and
            -not ($frozenAttempt.PSObject.Properties['replanQueueScope'] -and [string]$frozenAttempt.replanQueueScope -ceq 'Frozen')) {
            $acceptedHeads = @{}
            foreach ($accepted in @($acceptedEntries)) { $acceptedHeads[[string]$accepted.id] = [string]$accepted.head }
            $advanced = @(foreach ($frozen in @($frozenAttempt.queue)) {
                $id = [string]$frozen.id
                if ($acceptedHeads.ContainsKey($id) -and $acceptedHeads[$id] -cne [string]$frozen.head) { "'$id' frozen $([string]$frozen.head) accepted $($acceptedHeads[$id])" }
            })
            if ($advanced.Count) {
                throw "DELIVERY_QUEUE_ADVANCED: plan '$([string]$frozenAttempt.planId)' froze older heads than the accepted queue: $($advanced -join '; '). The original checkpoint and proof were preserved; no gate ran. Publish the accepted heads with the same PublishDevelop options and -Replan '$([string]$frozenAttempt.planId)'."
            }
        }
        if ($invalidEvidence.Count -gt 0) {
            if (-not $Replan) {
                if (-not $priorAttempt -or -not $priorAttempt.PSObject.Properties['planId'] -or -not [string]$priorAttempt.planId) {
                    $attempt | Add-Member -NotePropertyName planId -NotePropertyValue ([string]$deliveryPlan.planId) -Force
                    $attempt | Add-Member -NotePropertyName planPath -NotePropertyValue $deliveryPlanPath -Force
                    Write-DevelopPublicationAttempt -Attempt $attempt
                    $replacementAccepted = $true
                }
                throw "DELIVERY_STAGE_EVIDENCE_CORRUPT: $(@($invalidEvidence.reason) -join '; '). Original evidence was preserved. Repeat the same PublishDevelop options with -Replan '$([string]$deliveryPlan.planId)' to archive the rejected proof and qualify these inputs again."
            }
            $retainDevelop = @($invalidEvidence | Where-Object mode -eq 'Develop').Count -eq 0 -and $priorAttempt -and
                [string]$priorAttempt.candidate -ceq $candidate -and [string]$priorAttempt.tree -ceq $candidateTree -and
                (Get-DevelopPublicationPhaseRank -Phase ([string]$priorAttempt.phase)) -ge 1 -and $priorAttempt.PSObject.Properties['developEnvironmentIdentity']
            $attempt.phase = if ($retainDevelop) { 'develop-qualified' } else { 'candidate-built' }
            if ($retainDevelop) { $attempt | Add-Member -NotePropertyName developEnvironmentIdentity -NotePropertyValue ([string]$priorAttempt.developEnvironmentIdentity) -Force }
            $attempt.componentPublication = $null
            $attempt | Add-Member -NotePropertyName planId -NotePropertyValue ([string]$deliveryPlan.planId) -Force
            $attempt | Add-Member -NotePropertyName planPath -NotePropertyValue $deliveryPlanPath -Force
            Write-DevelopPublicationAttempt -Attempt $attempt
            $replacementAccepted = $true
            $rejected = @(Move-DeliveryRejectedEvidence -Evidence $invalidEvidence)
            $attempt | Add-Member -NotePropertyName rejectedEvidence -NotePropertyValue $rejected -Force
        }
        $replacementAccepted = $true
        $attempt | Add-Member -NotePropertyName planId -NotePropertyValue ([string]$deliveryPlan.planId) -Force
        $attempt | Add-Member -NotePropertyName planPath -NotePropertyValue $deliveryPlanPath -Force
        $attempt | Add-Member -NotePropertyName releaseCapabilities -NotePropertyValue @($deliveryPlan.releaseCapabilities) -Force
        $attempt | Add-Member -NotePropertyName fullReleaseRequested -NotePropertyValue $fullReleaseRequested -Force
        $attempt.PSObject.Properties.Remove('planApproval')
        Write-DevelopPublicationAttempt -Attempt $attempt
        [void](Assert-DevelopCandidateInstallable -CandidateRoot $worktree.path)
        $developEnvironmentIdentity = Get-DevelopPublicationEnvironmentIdentity
        $exactDevelopQualificationRestored = Restore-DeliveryQualification -CandidateRoot $worktree.path -Tree $candidateTree
        if (-not $exactDevelopQualificationRestored) {
            $exactDevelopQualificationRestored = Restore-DeliveryPlanQualification -Plan $deliveryPlan -CandidateRoot $worktree.path
        }
        if (-not $exactDevelopQualificationRestored) {
            $priorQualificationRestored = Restore-PriorDevelopPublicationQualification -CandidateRoot $worktree.path -PriorAttempt $priorAttempt -Candidate $candidate -Tree $candidateTree
            if (-not $priorQualificationRestored) {
                $baselineTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "$remoteBefore^{tree}")).stdout.Trim()
                [void](Restore-DeliveryQualification -CandidateRoot $worktree.path -Tree $baselineTree)
            }
        }
        if ((Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -ge 1 -and -not $exactDevelopQualificationRestored) {
            Set-DevelopPublicationPhase -Attempt $attempt -Phase "candidate-built"
        }
        if ($RequireRelease -and (Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 2 -and
            $exactDevelopQualificationRestored -and
            (Test-ExactPassedDeliveryRun -Mode "Release" -Candidate $candidate -Tree $candidateTree -NotBefore (ConvertTo-DeliveryUtcDateTime -Value $attempt.startedAt) -ReleaseCapability @($deliveryPlan.releaseCapabilities))) {
            Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "Release"
            Set-DevelopPublicationPhase -Attempt $attempt -Phase "release-qualified"
        }
        $recordedDevelopEnvironmentIdentity = if ($attempt.PSObject.Properties.Name -contains "developEnvironmentIdentity") { [string]$attempt.developEnvironmentIdentity } else { "" }
        if ((Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -eq 1 -and $recordedDevelopEnvironmentIdentity -ne $developEnvironmentIdentity) {
            Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "Release"
            Set-DevelopPublicationPhase -Attempt $attempt -Phase "candidate-built"
        }
        if ($RequireRelease -and -not $standReadyBeforePlan -and (Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 2) {
            Invoke-DeliveryReleaseStandRecovery -CandidateRoot $worktree.path
            Assert-DeliveryReleaseStandReady -CandidateRoot $worktree.path
        }
        if ((Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 1) {
            Assert-DevelopPublicationStageMayRun -Attempt $attempt -Stage "Develop"
            try {
                $prerunCapability = @(if ($RequireRelease) { $deliveryPlan.releaseCapabilities })
                Invoke-SourceGate -Mode "Develop" -WorkingRoot $worktree.path -TargetBaseRef $remoteBefore -HardBudgetSeconds (Get-DeliveryPlanGateBudgetSeconds -Plan $deliveryPlan -Mode "Develop") -PrerunReleaseCapability $prerunCapability
                [void](Save-DeliveryQualification -CandidateRoot $worktree.path -Tree $candidateTree)
                Save-DeliveryPlanGateEvidence -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Develop"
                [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Develop")
                $attempt | Add-Member -NotePropertyName developEnvironmentIdentity -NotePropertyValue (Get-DevelopPublicationEnvironmentIdentity) -Force
                Write-DevelopPublicationAttempt -Attempt $attempt
                Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "Develop"
                Set-DevelopPublicationPhase -Attempt $attempt -Phase "develop-qualified"
            } catch {
                $gateFailure = $_
                [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Develop" -Failed)
                Register-DevelopPublicationGateFailure -Attempt $attempt -Stage "Develop" -Message $gateFailure.Exception.Message
                throw $gateFailure
            }
        }
        if ($RequireRelease -and (Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 2) {
            Assert-DevelopPublicationStageMayRun -Attempt $attempt -Stage "Release"
            try {
                Invoke-SourceGate -Mode "Release" -WorkingRoot $worktree.path -HardBudgetSeconds (Get-DeliveryPlanGateBudgetSeconds -Plan $deliveryPlan -Mode "Release") -ReleaseCapability @($deliveryPlan.releaseCapabilities)
                [void](Save-DeliveryQualification -CandidateRoot $worktree.path -Tree $candidateTree)
                Save-DeliveryPlanGateEvidence -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Release"
                [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Release")
                Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "Release"
                Set-DevelopPublicationPhase -Attempt $attempt -Phase "release-qualified"
            } catch {
                $gateFailure = $_
                [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Release" -Failed)
                Register-DevelopPublicationGateFailure -Attempt $attempt -Stage "Release" -Message $gateFailure.Exception.Message
                throw $gateFailure
            }
        }

        Assert-DevelopPublicationCandidateIntegrity -CandidateRoot $worktree.path -Attempt $attempt
        $currentFinalizerIdentity = Get-DeliveryComponentFinalizerIdentity
        if ((Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -ge 3 -and [string]$attempt.componentFinalizerIdentity -ne $currentFinalizerIdentity) {
            $attempt.componentFinalizerIdentity = $currentFinalizerIdentity
            $attempt.componentPublication = $null
            Set-DevelopPublicationPhase -Attempt $attempt -Phase $(if ($RequireRelease) { "release-qualified" } else { "develop-qualified" })
        }
        if (-not $script:ComponentFinalizerScript -and (Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -ge 3) {
            try { [void](Assert-DeliveryOwnedAssetsPublished -CandidateRoot $worktree.path) }
            catch {
                if ($_.Exception.Message -notlike 'Required owned asset*') { throw }
                $attempt.componentPublication = $null
                Set-DevelopPublicationPhase -Attempt $attempt -Phase $(if ($RequireRelease) { "release-qualified" } else { "develop-qualified" })
            }
        }
        $componentPublication = $attempt.componentPublication
        if ((Get-DevelopPublicationPhaseRank -Phase ([string]$attempt.phase)) -lt 3) {
            Assert-DevelopPublicationStageMayRun -Attempt $attempt -Stage "component-finalizer"
            try {
                $componentPublication = Invoke-ComponentPublicationFinalizer -CandidateRoot $worktree.path -CandidateCommit $candidate
                $attempt.componentPublication = $componentPublication
                Set-DevelopPublicationPhase -Attempt $attempt -Phase "component-finalized"
            } catch {
                Register-DevelopPublicationStageFailure -Attempt $attempt -Stage "component-finalizer" -Message $_.Exception.Message
                throw
            }
        }
        Assert-DevelopPublicationCandidateIntegrity -CandidateRoot $worktree.path -Attempt $attempt
        Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "component-finalizer"
        $installability = Assert-DevelopCandidateInstallable -CandidateRoot $worktree.path
        if (-not $script:ComponentFinalizerScript) {
            [void](Assert-DeliveryOwnedAssetsPublished -CandidateRoot $worktree.path)
        }
        Assert-DevelopPublicationStageMayRun -Attempt $attempt -Stage "push"
        try {
            $push = Invoke-WorktreeGit -Root $worktree.path -Arguments @("push", $script:Remote, "${candidate}:refs/heads/develop") -AllowFailure
            if ($push.exitCode -ne 0) { throw "origin/develop changed or rejected the fast-forward push. The queue is preserved; rebuild the candidate from the new remote head." }
            Clear-DevelopPublicationStageFailure -Attempt $attempt -Stage "push"
            Set-DevelopPublicationPhase -Attempt $attempt -Phase "remote-pushed"
        } catch {
            Register-DevelopPublicationStageFailure -Attempt $attempt -Stage "push" -Message $_.Exception.Message
            throw
        }
        $remoteAfter = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("ls-remote", $script:Remote, "refs/heads/develop")).stdout.Split([char]9)[0].Trim()
        if ($remoteAfter -ne $candidate) { throw "Published develop verification failed: expected $candidate, remote reports $remoteAfter." }
        Add-DeliveryPublicationObservation -Channel develop -Commit $candidate
        Clear-PublishedQueueEntries -PublishedCommit $candidate -Entries @($attempt.queue)
        Sync-LocalDevelopAfterPublish
        $retainAttempt = (Get-Variable -Name RetainDevelopPublicationAttempt -Scope Script -ErrorAction SilentlyContinue) -and $script:RetainDevelopPublicationAttempt
        if (-not $retainAttempt) {
            if ($attempt.PSObject.Properties.Name -contains "promotionRef") { Remove-DevelopPromotionRef -Ref ([string]$attempt.promotionRef) }
            Remove-DevelopPublicationAttempt
        }
        $deliverySucceeded = $true
        return [pscustomobject]@{
            status = "published"; branch = "develop"; commit = $candidate; tree = $candidateTree
            developPublished = $true; dependenciesInstallable = [bool]$installability.installable; masterReleased = $false
            aiRulesCompatibility = [string]$installability.aiRulesStatus
            releaseQualified = [bool]$RequireRelease; releaseCapabilities = @($deliveryPlan.releaseCapabilities); fullReleaseQualified = [bool]$fullReleaseRequested; componentPublication = $componentPublication
            planId = [string]$deliveryPlan.planId; planPath = $deliveryPlanPath
            qualificationStartedAt = [string]$attempt.startedAt
            qualificationTiming = Get-DeliveryQualificationTimingSummary -Tree $candidateTree -NotBefore (ConvertTo-DeliveryUtcDateTime -Value $attempt.startedAt) -OperationStartedAt $operationStartedAt
        }
    } catch {
        if ($originalAttemptBytes -and -not $replacementAccepted) {
            $attemptPath = Get-DevelopPublicationAttemptPath
            $restorePath = "$attemptPath.$([guid]::NewGuid().ToString('N')).tmp"
            [IO.File]::WriteAllBytes($restorePath, $originalAttemptBytes)
            Move-Item -LiteralPath $restorePath -Destination $attemptPath -Force
        }
        throw
    } finally {
        if (-not $deliverySucceeded -and $deliveryPlan -and $worktree) {
            foreach ($mode in @("Develop", "Release")) {
                try { [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode $mode -Failed) }
                catch { Write-Warning "Could not journal failed $mode resources: $($_.Exception.Message)" }
            }
        }
        $customGate = [bool]$script:DeliveryCustomGateBoundary
        if (-not $deliverySucceeded -and $worktree) {
            try { $script:DeliveryFailedPesterFiles = @(Get-DeliveryFailedPesterFiles -CandidateRoot $worktree.path) } catch { $script:DeliveryFailedPesterFiles = @() }
        }
        if ($deliverySucceeded -or $customGate) {
            Remove-DeliveryWorktree -Worktree $worktree
            if ($candidateResourceId) { [void](Set-DeliveryResourceState -ResourceId $candidateResourceId -State "removed") }
        } elseif ($worktree) {
            if ($candidateResourceId) { [void](Set-DeliveryResourceState -ResourceId $candidateResourceId -State "retained") }
            $script:DeliveryPreservedCandidate = $worktree
            # stderr keeps stdout a single JSON result when a deferral round follows.
            [Console]::Error.WriteLine("WARNING: Develop candidate was preserved for diagnosis and retry: $($worktree.path) (branch $($worktree.branch)). The queue is unchanged.")
        }
    }
}

function Get-DeliveryFailedPesterFiles {
    param([Parameter(Mandatory = $true)][string]$CandidateRoot)
    $root = [IO.Path]::GetFullPath($CandidateRoot).TrimEnd('\') + '\'
    $files = foreach ($report in @(Get-ChildItem -LiteralPath (Join-Path $CandidateRoot 'build/test-results') -Recurse -File -Filter 'worker-*.xml' -ErrorAction SilentlyContinue)) {
        try { $xml = [xml][IO.File]::ReadAllText($report.FullName) } catch { continue }
        foreach ($suite in @($xml.SelectNodes('//testsuite'))) {
            if (([int]$suite.GetAttribute('failures') + [int]$suite.GetAttribute('errors')) -le 0) { continue }
            $full = [IO.Path]::GetFullPath([string]$suite.GetAttribute('name'))
            if ($full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $full.Substring($root.Length).Replace('\', '/') }
        }
    }
    return @($files | Sort-Object -Unique)
}

function Test-DeliveryPesterFilesAt {
    # Returns passed, failed or inconclusive for the failing files on
    # published develop plus the given ranges; the probe worktree is disposable.
    param([string]$StartPoint, [object[]]$Entries, [string[]]$Files, [string]$LogRoot, [string]$Name)
    $probe = New-DeliveryWorktree -StartPoint $StartPoint -Purpose 'attribute'
    try {
        try { Add-QueuedRangesToCandidate -CandidateRoot $probe.path -Entries @($Entries) } catch { return 'inconclusive' }
        $present = @($Files | Where-Object { Test-Path -LiteralPath (Join-Path $probe.path $_) -PathType Leaf })
        if ($present.Count -eq 0) { return 'passed' }
        $quoted = @($present | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ','
        $command = "& '" + (Join-Path $probe.path 'scripts\test.ps1').Replace("'", "''") + "' -Path @($quoted); exit `$LASTEXITCODE"
        try { [void](Invoke-DeliveryStandOwner -CandidateRoot $LogRoot -Name $Name -BudgetSeconds 900 -Arguments @('-Command', $command)) }
        catch { if ($_.Exception.Message -match 'TIMEOUT') { return 'inconclusive' }; return 'failed' }
        return 'passed'
    } finally { Remove-DeliveryWorktree -Worktree $probe }
}

function Resolve-DevelopFailingEntryDeferral {
    # A product Pester failure is attributed only when its files pass on
    # published develop and fail with exactly one queued range merged alone.
    # Integration-only, environment, stand or E2E failures stay a normal stop.
    $attempt = Read-DevelopPublicationAttempt
    $files = @(Get-Variable -Name DeliveryFailedPesterFiles -Scope Script -ValueOnly -ErrorAction SilentlyContinue | ForEach-Object { [string]$_ } | Where-Object { $_ })
    if (-not $attempt -or $files.Count -eq 0) { return $null }
    $latest = @($attempt.failures | Sort-Object { [string]$_.lastFailedAt } -Descending | Select-Object -First 1)
    if ($latest.Count -eq 0 -or [string]$latest[0].failureClass -cne 'product') { return $null }
    $entries = @($attempt.queue)
    if ($entries.Count -lt 2) { return $null }
    $preserved = Get-Variable -Name DeliveryPreservedCandidate -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    # Without a preserved candidate the probe logs have no owner after this
    # attribution: its result carries the evidence, so the log root goes too.
    $ownedLogRoot = if ($preserved) { '' } else { Join-Path ([IO.Path]::GetTempPath()) ('itl-source-attribution-' + [guid]::NewGuid().ToString('N')) }
    $logRoot = if ($preserved) { [string]$preserved.path } else { $ownedLogRoot }
    $remoteBefore = [string]$attempt.remoteBefore
    $failing = @()
    try {
        if ((Test-DeliveryPesterFilesAt -StartPoint $remoteBefore -Entries @() -Files $files -LogRoot $logRoot -Name 'attribution-baseline') -cne 'passed') { return $null }
        foreach ($entry in $entries) {
            $name = 'attribution-' + ([string]$entry.id -replace '[^A-Za-z0-9._-]', '-')
            $outcome = Test-DeliveryPesterFilesAt -StartPoint $remoteBefore -Entries @($entry) -Files $files -LogRoot $logRoot -Name $name
            if ($outcome -ceq 'inconclusive') { return $null }
            if ($outcome -ceq 'failed') { $failing += $entry }
        }
    } finally {
        if ($ownedLogRoot -and (Test-Path -LiteralPath $ownedLogRoot -PathType Container)) { Remove-Item -LiteralPath $ownedLogRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($failing.Count -ne 1) { return $null }
    $planId = if ($attempt.PSObject.Properties['planId']) { [string]$attempt.planId } else { '' }
    return [pscustomobject]@{ entry=$failing[0]; stage=[string]$latest[0].stage; files=$files; planId=$planId
        reason="Pester files fail with only this range merged on published develop $remoteBefore and pass without it: $($files -join ', ')" }
}

function Publish-DevelopDeferringFailingEntries {
    # One operation and deadline: an attributed failure before plan pinning
    # defers its range and continues with the rest, at most twice. A pinned plan
    # keeps its immutable membership, so the deferral only names the Replan.
    $script:DeliveryOperationStartedAt = [DateTime]::UtcNow
    $deferred = @()
    try {
        for (;;) {
            try { $published = Publish-AccumulatedDevelop; break }
            catch {
                $failure = $_
                $deferral = $null
                try { $deferral = Resolve-DevelopFailingEntryDeferral }
                catch { [Console]::Error.WriteLine("WARNING: Failing-entry attribution was inconclusive: $($_.Exception.Message)") }
                if (-not $deferral -or -not (Add-QueueDeferral -Entry $deferral.entry -Stage $deferral.stage -Reason $deferral.reason -Evidence $deferral.files)) { throw $failure }
                $deferred += $deferral
                $id = [string]$deferral.entry.id
                if ($deferral.planId) {
                    throw "DELIVERY_ENTRY_DEFERRED: '$id' alone fails $($deferral.files -join ', ') and was deferred. Repeat the same PublishDevelop with -Replan '$($deferral.planId)' to qualify the remaining queue; re-registering '$id' removes its deferral."
                }
                if ($deferred.Count -ge 2) {
                    throw "DELIVERY_ENTRY_DEFERRED: deferred $(@($deferred | ForEach-Object { "'$($_.entry.id)'" }) -join ', '). Repeat the same PublishDevelop to continue with the remaining queue."
                }
                [Console]::Error.WriteLine("WARNING: Deferred '$id': $($deferral.reason). Continuing this publication with the remaining registered changes.")
            }
        }
    } finally { Remove-Variable -Name DeliveryOperationStartedAt -Scope Script -ErrorAction SilentlyContinue }
    if ($deferred.Count) {
        $published | Add-Member -NotePropertyName deferredEntries -NotePropertyValue @($deferred | ForEach-Object {
            [ordered]@{ id=[string]$_.entry.id; head=[string]$_.entry.head; reason=[string]$_.reason } }) -Force
    }
    return $published
}

function Publish-ReleaseVersion {
    param([string]$Commit)
    if (-not $Version) { return }
    if ($Version -notmatch '^itl-workflow-v\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$') { throw "Version must look like itl-workflow-v1.2.3." }
    [void](Invoke-DeliveryGit -Arguments @("tag", "-a", $Version, $Commit, "-m", "ITL workflow $Version"))
    [void](Invoke-DeliveryGit -Arguments @("push", $script:Remote, "refs/tags/$Version"))
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if (-not $gh) { throw "Tag $Version was published, but GitHub CLI is unavailable; create the GitHub Release explicitly." }
    & $gh.Source release create $Version --verify-tag --title $Version --generate-notes
    if ($LASTEXITCODE -ne 0) { throw "Tag $Version was published, but GitHub Release creation failed." }
}

function Assert-ReleaseVersionRequest {
    if (-not $Version) { return }
    if ($Version -notmatch '^itl-workflow-v\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$') { throw "Version must look like itl-workflow-v1.2.3." }
    if ((Invoke-DeliveryGit -Arguments @("rev-parse", "--verify", "refs/tags/$Version") -AllowFailure).exitCode -eq 0) { throw "Local tag already exists: $Version" }
    if ((Invoke-DeliveryGit -Arguments @("ls-remote", "--exit-code", "--tags", $script:Remote, "refs/tags/$Version") -AllowFailure).exitCode -eq 0) { throw "Remote tag already exists: $Version" }
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw "GitHub CLI is required before a versioned master release can start." }
}

function Get-ReleaseRemoteCommit {
    param([string]$CandidateRoot, [string]$Branch)
    $remote = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("ls-remote", $script:Remote, "refs/heads/$Branch")
    $line = @($remote.stdout -split "`r?`n" | Where-Object { $_ })
    if ($line.Count -ne 1) { throw "Remote branch '$Branch' could not be resolved uniquely during release publication." }
    return ($line[0] -split "`t")[0].Trim()
}

function Get-ReleaseGitHubRepository {
    param([string]$CandidateRoot)
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return "" }
    $remoteUrl = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("remote", "get-url", $script:Remote) -AllowFailure
    if ($remoteUrl.exitCode -ne 0 -or -not $remoteUrl.stdout.Trim()) { return "" }
    $repository = Invoke-DeliveryGitHubCli -Arguments @("repo", "view", $remoteUrl.stdout.Trim(), "--json", "nameWithOwner", "--jq", ".nameWithOwner") -AllowFailure
    if ($repository.exitCode -ne 0) { return "" }
    return $repository.text.Trim()
}

function Complete-ReleaseDevelopReconciliation {
    param(
        [string]$CandidateRoot,
        [string]$CandidateTree,
        [string]$ExpectedDevelop,
        [string]$MasterCommit
    )
    $currentDevelop = Get-ReleaseRemoteCommit -CandidateRoot $CandidateRoot -Branch "develop"
    if ($currentDevelop -ne $ExpectedDevelop) {
        throw "origin/develop moved during protected master publication. Master may already be released; rerun ReleaseMaster after inspecting the remote refs."
    }
    $masterAncestor = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge-base", "--is-ancestor", $MasterCommit, "HEAD") -AllowFailure
    if ($masterAncestor.exitCode -ne 0) {
        $merge = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--no-ff", "--no-edit", $MasterCommit) -AllowFailure
        if ($merge.exitCode -ne 0) {
            [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge", "--abort") -AllowFailure)
            throw "Master was released at $MasterCommit, but develop could not reconcile that protected-branch commit. Rerun ReleaseMaster after diagnosis."
        }
    }
    $developCommit = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "HEAD")).stdout.Trim()
    $developTree = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
    if ($developTree -ne $CandidateTree) {
        throw "Protected master publication changed the qualified tree while reconciling develop. Nothing further was published."
    }
    $push = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("push", $script:Remote, "HEAD:refs/heads/develop") -AllowFailure
    if ($push.exitCode -ne 0) {
        throw "Master was released at $MasterCommit, but the develop reconciliation push was rejected. Rerun ReleaseMaster; no force push is permitted."
    }
    if ((Get-ReleaseRemoteCommit -CandidateRoot $CandidateRoot -Branch "develop") -ne $developCommit) {
        throw "Remote develop verification failed after protected master publication."
    }
    return $developCommit
}

function Publish-ReleaseThroughGitHubPullRequest {
    param(
        [string]$CandidateRoot,
        [string]$Repository,
        [string]$Candidate,
        [string]$CandidateTree,
        [string]$ExpectedDevelop,
        [string]$ExpectedMaster
    )
    [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("fetch", $script:Remote, "develop", "master"))
    if ((Get-ReleaseRemoteCommit -CandidateRoot $CandidateRoot -Branch "develop") -ne $ExpectedDevelop -or
        (Get-ReleaseRemoteCommit -CandidateRoot $CandidateRoot -Branch "master") -ne $ExpectedMaster) {
        throw "Remote develop or master moved before protected master publication. Nothing was published."
    }

    $masterCommit = $ExpectedMaster
    $masterTree = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "$masterCommit^{tree}")).stdout.Trim()
    $pullRequest = $null
    if ($masterTree -ne $CandidateTree) {
        $releaseBranch = "itl/release-master-" + $Candidate.Substring(0, 12)
        $remoteRelease = Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("ls-remote", $script:Remote, "refs/heads/$releaseBranch") -AllowFailure
        $remoteReleaseCommit = if ($remoteRelease.stdout.Trim()) { (($remoteRelease.stdout.Trim() -split "`t")[0]).Trim() } else { "" }
        if ($remoteReleaseCommit -and $remoteReleaseCommit -ne $Candidate) {
            throw "Remote release branch '$releaseBranch' points to an unexpected commit. Nothing was published."
        }
        if (-not $remoteReleaseCommit) {
            [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("push", $script:Remote, "$Candidate`:refs/heads/$releaseBranch"))
        }

        $existing = Invoke-DeliveryGitHubCli -Arguments @("pr", "list", "--repo", $Repository, "--state", "open", "--base", "master", "--head", $releaseBranch, "--json", "number", "--jq", ".[0].number")
        $pullRequest = $existing.text.Trim()
        if (-not $pullRequest) {
            [void](Invoke-DeliveryGitHubCli -Arguments @("pr", "create", "--repo", $Repository, "--base", "master", "--head", $releaseBranch, "--title", "Release develop to master", "--body", "Automated ReleaseMaster promotion of qualified develop tree $CandidateTree."))
            $pullRequest = (Invoke-DeliveryGitHubCli -Arguments @("pr", "view", $releaseBranch, "--repo", $Repository, "--json", "number", "--jq", ".number")).text.Trim()
        }
        if (-not $pullRequest) { throw "GitHub did not return a pull request number for the protected master release." }
        $rebased = Invoke-DeliveryGitHubCli -Arguments @("pr", "merge", $pullRequest, "--repo", $Repository, "--rebase", "--delete-branch") -AllowFailure
        if ($rebased.exitCode -ne 0) {
            $squashed = Invoke-DeliveryGitHubCli -Arguments @("pr", "merge", $pullRequest, "--repo", $Repository, "--squash", "--delete-branch") -AllowFailure
            if ($squashed.exitCode -ne 0) {
                throw "Qualified release PR #$pullRequest could not be merged by rebase or squash. Rebase: $($rebased.text) Squash: $($squashed.text)"
            }
        }
        [void](Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("fetch", $script:Remote, "develop", "master"))
        $masterCommit = Get-ReleaseRemoteCommit -CandidateRoot $CandidateRoot -Branch "master"
        if ((Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("merge-base", "--is-ancestor", $ExpectedMaster, $masterCommit) -AllowFailure).exitCode -ne 0) {
            throw "Protected master publication did not fast-forward from the fetched master."
        }
        $masterTree = (Invoke-WorktreeGit -Root $CandidateRoot -Arguments @("rev-parse", "$masterCommit^{tree}")).stdout.Trim()
        if ($masterTree -ne $CandidateTree) {
            throw "Protected master publication produced a tree that differs from the qualified release candidate."
        }
    }

    Add-DeliveryPublicationObservation -Channel master -Commit $masterCommit -Recovered:(-not $pullRequest)
    $developCommit = Complete-ReleaseDevelopReconciliation -CandidateRoot $CandidateRoot -CandidateTree $CandidateTree -ExpectedDevelop $ExpectedDevelop -MasterCommit $masterCommit
    return [pscustomobject]@{
        mode = $(if ($pullRequest) { "github-pull-request" } else { "github-pull-request-recovery" })
        pullRequest = $pullRequest
        masterCommit = $masterCommit
        developCommit = $developCommit
    }
}

function Restore-ReleaseMasterCandidate {
    param([string]$Root, [string]$PlanId, [string]$Develop, [string]$Master, [string]$MergeTree)

    $invalid = "DELIVERY_RESUME_PLAN_MISMATCH: saved plan '$PlanId' does not match the current master reconciliation. Run ReleaseMaster without -ResumePlan to obtain a new plan."
    if ($PlanId -cnotmatch '^[a-f0-9]{64}$') { throw $invalid }
    $path = Join-Path (Get-DeliveryPlanRoot) "$PlanId.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw $invalid }
    try {
        $plan = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $candidate = [string]$plan.candidate.commit
        if ($plan.schemaVersion -ne 1 -or $plan.kind -cne 'itl-delivery-plan' -or
            $plan.status -cne 'ready' -or -not $plan.requireRelease -or $plan.planId -cne $PlanId -or
            $plan.supervisor.commit -cne $script:DeliverySupervisorCommit -or
            $plan.candidate.baseCommit -cne $Master -or $plan.candidate.tree -cne $MergeTree -or
            $candidate -cnotmatch '^[a-f0-9]{40}$' -or
            (Get-DeliveryCanonicalJsonSha256 -Value (Get-DeliveryPlanIdentity -Plan $plan)) -cne $PlanId) {
            throw $invalid
        }
    } catch { throw $invalid }
    $identity = Invoke-WorktreeGit -Root $Root -Arguments @('show', '-s', '--format=%H %T %P', $candidate) -AllowFailure
    if ($identity.exitCode -ne 0 -or $identity.stdout.Trim() -cne "$candidate $MergeTree $Develop $Master") {
        throw $invalid
    }
    [void](Invoke-WorktreeGit -Root $Root -Arguments @('merge', '--ff-only', $candidate))
}

function Get-FrozenPromotionPlan {
    param([string]$CandidateRoot, [object]$Attempt)

    $planId = if ($Attempt.PSObject.Properties['planId']) { [string]$Attempt.planId } else { '' }
    $recovery = "The checkpoint and queue were preserved. Inspect Status and the saved evidence for '$($Attempt.candidate)', restore the verified original inputs, then repeat PromoteRelease."
    if ($planId -cnotmatch '^[a-f0-9]{64}$') {
        throw "DELIVERY_FROZEN_PROMOTION_PROOF_INVALID: the saved attempt has no valid plan ID. $recovery"
    }
    $planPath = Join-Path (Get-DeliveryPlanRoot) "$planId.json"
    try {
        $plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$plan.planId -cne $planId -or
            (Get-DeliveryCanonicalJsonSha256 -Value (Get-DeliveryPlanIdentity -Plan $plan)) -cne $planId -or
            [string]$plan.candidate.commit -cne [string]$Attempt.candidate -or [string]$plan.candidate.tree -cne [string]$Attempt.tree -or
            [string]$plan.candidate.baseCommit -cne [string]$Attempt.remoteBefore -or
            -not $plan.requireRelease -or -not $plan.PSObject.Properties['queue']) {
            throw 'The frozen plan does not match the saved candidate, queued ranges and required Release.'
        }
        $savedQueue = @($Attempt.queue | Sort-Object id | ForEach-Object { "$($_.id):$($_.base):$($_.head)" }) -join ','
        $plannedQueue = @($plan.queue | Sort-Object id | ForEach-Object { "$($_.id):$($_.base):$($_.head)" }) -join ','
        if ($savedQueue -cne $plannedQueue) { throw 'The checkpoint queue differs from the immutable plan.' }
        $capabilities = @(if ($script:DeliveryCustomGateBoundary -and -not (Test-Path -LiteralPath (Join-Path $CandidateRoot 'scripts/release-e2e/stages.json') -PathType Leaf)) {
            'custom-gate'
        } else {
            Resolve-DeliveryRequiredReleaseCapabilities -Catalog (Get-DeliveryReleaseStageCatalog -CandidateRoot $CandidateRoot) -RequireRelease
        })
        if (($capabilities -join ',') -cne (@($plan.releaseCapabilities) -join ',')) {
            throw 'The saved plan does not cover the full Release catalog.'
        }
        $invalidEvidence = @(Get-DeliveryPlanInvalidEvidence -Plan $plan)
        if ($invalidEvidence.Count) { throw ($invalidEvidence.reason -join '; ') }
        $proof = @{
            Candidate = [string]$Attempt.candidate; Tree = [string]$Attempt.tree
            NotBefore = ConvertTo-DeliveryUtcDateTime -Value $Attempt.startedAt
            Latest = $true
        }
        if (-not (Test-ExactPassedDeliveryRun -Mode Develop @proof)) { throw 'No applicable passed Develop run for the frozen attempt.' }
        if (-not (Test-ExactPassedDeliveryRun -Mode Release -ReleaseCapability $capabilities @proof)) {
            throw 'No applicable passed full Release run for the frozen attempt.'
        }
    } catch {
        throw "DELIVERY_FROZEN_PROMOTION_PROOF_INVALID: '$planPath': $($_.Exception.Message) $recovery"
    }
    return $plan
}

function Release-DevelopToMaster {
    param([object]$FrozenAttempt, [switch]$RecoverFrozenDevelop)
    $operationStartedAt = [DateTime]::UtcNow
    Assert-ReleaseVersionRequest
    Assert-CleanDeliveryWorktree
    if ($FrozenAttempt -and [string]$FrozenAttempt.remote -cne $script:Remote) {
        throw "DELIVERY_FROZEN_PROMOTION_REMOTE_CHANGED: saved remote '$($FrozenAttempt.remote)' differs from '$script:Remote'. The checkpoint and queue were preserved. Retry PromoteRelease with the original remote."
    }
    if (-not $FrozenAttempt -and @(Get-QueueEntries).Count -gt 0) { throw "DELIVERY_RELEASE_QUEUE_NOT_EMPTY: ReleaseMaster requires an empty develop queue. Publish accumulated develop changes first." }
    Use-DeliveryPublicationTrace -Attempt $FrozenAttempt
    [void](Invoke-DeliveryGit -Arguments @("fetch", $script:Remote, "develop", "master"))
    $localDevelop = Get-GitValue -Arguments @("rev-parse", "develop")
    $remoteDevelop = Get-GitValue -Arguments @("rev-parse", "$script:Remote/develop")
    $remoteMaster = Get-GitValue -Arguments @("rev-parse", "$script:Remote/master")
    $masterTree = if ($FrozenAttempt) { Get-GitValue -Arguments @('rev-parse', "$remoteMaster^{tree}") }
    if ($FrozenAttempt -and $remoteDevelop -cne [string]$FrozenAttempt.candidate) {
        # The protected finalizer may already have pushed its reconciliation
        # merge before the process could clear the attempt. Accept that exact
        # merge only after verifying both parents and both published trees.
        $parents = (Get-GitValue -Arguments @('rev-list', '--parents', '-n', '1', $remoteDevelop)).Split(' ')
        if ($parents.Count -ne 3 -or $parents[1] -cne [string]$FrozenAttempt.candidate -or $parents[2] -cne $remoteMaster -or
            $masterTree -cne [string]$FrozenAttempt.tree -or
            (Get-GitValue -Arguments @('rev-parse', "$remoteDevelop^{tree}")) -cne [string]$FrozenAttempt.tree) {
            throw "DELIVERY_FROZEN_PROMOTION_REMOTE_CHANGED: origin/develop is '$remoteDevelop'; expected '$($FrozenAttempt.candidate)'. The checkpoint and queue were preserved. Inspect Status and reconcile the original publication before retrying PromoteRelease."
        }
    }
    if ($localDevelop -ne $remoteDevelop) {
        # The release train published develop itself; a detached publication root
        # leaves the checked-out develop behind, which is safe while it holds no local-only commits.
        $behindOnly = $FrozenAttempt -and (Invoke-DeliveryGit -Arguments @("merge-base", "--is-ancestor", $localDevelop, $remoteDevelop) -AllowFailure).exitCode -eq 0
        if (-not $behindOnly) { throw "Local develop must equal origin/develop before ReleaseMaster." }
    }

    $worktree = $null
    $deliverySucceeded = $false
    $deliveryPlan = $null
    $candidateResourceId = ""
    try {
        $worktree = New-DeliveryWorktree -StartPoint $remoteDevelop -Purpose "release-master"
        $masterAncestor = Invoke-WorktreeGit -Root $worktree.path -Arguments @("merge-base", "--is-ancestor", $remoteMaster, "HEAD") -AllowFailure
        if ($masterAncestor.exitCode -ne 0) {
            if ($FrozenAttempt -and $masterTree -cne [string]$FrozenAttempt.tree) {
                throw "DELIVERY_FROZEN_PROMOTION_TREE_CHANGED: origin/master '$remoteMaster' is outside the frozen candidate and has a different tree. The checkpoint and queue were preserved. Inspect the divergent master before retrying PromoteRelease."
            }
            $mergeMode = if ($ResumePlan -and -not $FrozenAttempt) { "--no-commit" } else { "--no-edit" }
            $merge = Invoke-WorktreeGit -Root $worktree.path -Arguments @("merge", "--no-ff", $mergeMode, $remoteMaster) -AllowFailure
            if ($merge.exitCode -ne 0) {
                [void](Invoke-WorktreeGit -Root $worktree.path -Arguments @("merge", "--abort") -AllowFailure)
                throw "origin/master conflicts with develop. Resolve the release reconciliation on develop and publish it first."
            }
            if ($ResumePlan -and -not $FrozenAttempt) {
                try {
                    $mergeTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @('write-tree')).stdout.Trim()
                } finally {
                    [void](Invoke-WorktreeGit -Root $worktree.path -Arguments @('merge', '--abort'))
                }
                Restore-ReleaseMasterCandidate -Root $worktree.path -PlanId $ResumePlan -Develop $remoteDevelop -Master $remoteMaster -MergeTree $mergeTree
            }
        }
        $candidateBeforeGate = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        $candidateTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD^{tree}")).stdout.Trim()
        $customGate = [bool]$script:DeliveryCustomGateBoundary
        $publishedDevelopRunId = ''
        $publishedDevelopValidationMs = $null
        if ($FrozenAttempt) {
            if ($candidateTree -cne [string]$FrozenAttempt.tree) {
                throw 'DELIVERY_FROZEN_PROMOTION_TREE_CHANGED: the release tree differs from the saved qualification. The checkpoint and queue were preserved. Inspect Status before retrying PromoteRelease.'
            }
            $deliveryPlan = Get-FrozenPromotionPlan -CandidateRoot $worktree.path -Attempt $FrozenAttempt
            $deliveryPlanPath = Join-Path (Get-DeliveryPlanRoot) "$($deliveryPlan.planId).json"
        } else {
            $deliveryPlan = Invoke-DeliveryCandidatePlanCalculation -CandidateRoot $worktree.path -BaseCommit $remoteMaster -CandidateCommit $candidateBeforeGate -CandidateTree $candidateTree -RequireRelease -AllowCustomGateFixture:$customGate
            $deliveryPlanPath = Save-DeliveryQualityPlan -Plan $deliveryPlan
        }
        $candidateResourceId = Register-DeliveryResource -PlanId ([string]$deliveryPlan.planId) -Kind "candidate-worktree" -Owner "source-delivery" -Identity ([ordered]@{ path=$worktree.path; branch=$worktree.branch; candidate=$candidateBeforeGate }) -State "active"
        Assert-DeliveryQualityPlanMayRun -Plan $deliveryPlan
        $installability = Assert-DevelopCandidateInstallable -CandidateRoot $worktree.path
        if ($FrozenAttempt) {
            if ($RecoverFrozenDevelop -and -not (Complete-InterruptedDevelopPublication -RemoteBefore $remoteDevelop)) {
                throw 'The frozen develop publication could not be verified. Inspect Status and retry PromoteRelease.'
            }
            Write-Verbose "Release train reuses exact-candidate Develop and Release qualification; no runtime gate is repeated."
        }
        if (-not $FrozenAttempt) {
            [void](Restore-DeliveryQualification -CandidateRoot $worktree.path -Tree $candidateTree)
            [void](Restore-DeliveryPlanQualification -Plan $deliveryPlan -CandidateRoot $worktree.path)
            Invoke-DeliveryReleaseStandRecovery -CandidateRoot $worktree.path
            $readinessPath = Assert-DeliveryReleaseStandReady -CandidateRoot $worktree.path -PassThru
            if (-not $customGate -and $candidateBeforeGate -ceq $remoteDevelop) {
                $priorDevelop = Get-PublishedDevelopRunForRelease -Candidate $candidateBeforeGate -Tree $candidateTree
                $requiredJourneys = @($deliveryPlan.stages | Where-Object id -in @('develop.upgrade','develop.fresh') |
                    ForEach-Object { ([string]$_.id).Substring('develop.'.Length) })
                if ($priorDevelop) {
                    $reuseWatch = [Diagnostics.Stopwatch]::StartNew()
                    if (Test-DeliveryPublishedDevelopQualification -CandidateRoot $worktree.path -ContextPath $readinessPath -RequiredJourneys $requiredJourneys) {
                        $stillCurrent = Get-PublishedDevelopRunForRelease -Candidate $candidateBeforeGate -Tree $candidateTree
                        if ($stillCurrent -and $stillCurrent.id -ceq $priorDevelop.id) { $publishedDevelopRunId = [string]$priorDevelop.id }
                    }
                    $publishedDevelopValidationMs = $reuseWatch.ElapsedMilliseconds
                }
            }
            if ($publishedDevelopRunId) {
                Write-Verbose "ReleaseMaster reuses published Develop run $publishedDevelopRunId."
            } else {
                Invoke-SourceGate -Mode "Develop" -WorkingRoot $worktree.path -TargetBaseRef $remoteDevelop -HardBudgetSeconds (Get-DeliveryPlanGateBudgetSeconds -Plan $deliveryPlan -Mode "Develop")
                [void](Save-DeliveryQualification -CandidateRoot $worktree.path -Tree $candidateTree)
                Save-DeliveryPlanGateEvidence -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Develop"
                [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Develop")
            }
            Invoke-SourceGate -Mode "Release" -WorkingRoot $worktree.path -HardBudgetSeconds (Get-DeliveryPlanGateBudgetSeconds -Plan $deliveryPlan -Mode "Release")
            Save-DeliveryPlanGateEvidence -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Release"
            [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode "Release")
        }
        $candidate = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "HEAD")).stdout.Trim()
        foreach ($oldHead in @($remoteDevelop, $remoteMaster)) {
            if ((Invoke-WorktreeGit -Root $worktree.path -Arguments @("merge-base", "--is-ancestor", $oldHead, $candidate) -AllowFailure).exitCode -ne 0) {
                throw "Release candidate does not contain both fetched remote branch histories. Nothing was published."
            }
        }
        $githubRepository = Get-ReleaseGitHubRepository -CandidateRoot $worktree.path
        if ($githubRepository) {
            $publication = Publish-ReleaseThroughGitHubPullRequest -CandidateRoot $worktree.path -Repository $githubRepository -Candidate $candidate -CandidateTree $candidateTree -ExpectedDevelop $remoteDevelop -ExpectedMaster $remoteMaster
        } else {
            if ($FrozenAttempt -and ((Get-ReleaseRemoteCommit -CandidateRoot $worktree.path -Branch 'develop') -cne $remoteDevelop -or
                (Get-ReleaseRemoteCommit -CandidateRoot $worktree.path -Branch 'master') -cne $remoteMaster)) {
                throw 'DELIVERY_FROZEN_PROMOTION_REMOTE_CHANGED: remote refs moved before the atomic push. Inspect Status and reconcile the original publication before retrying PromoteRelease.'
            }
            $push = Invoke-WorktreeGit -Root $worktree.path -Arguments @("push", "--atomic", $script:Remote, "HEAD:refs/heads/develop", "HEAD:refs/heads/master") -AllowFailure
            if ($push.exitCode -ne 0) { throw "DELIVERY_ATOMIC_RELEASE_REJECTED: Release candidate passed, but the atomic develop/master fast-forward push was rejected. Neither branch was published and no force push was attempted." }
            $publication = [pscustomobject]@{ mode = "atomic-git"; pullRequest = $null; masterCommit = $candidate; developCommit = $candidate }
        }
        foreach ($branch in @("develop", "master")) {
            $remoteCommit = Get-ReleaseRemoteCommit -CandidateRoot $worktree.path -Branch $branch
            $expectedCommit = if ($branch -eq "develop") { $publication.developCommit } else { $publication.masterCommit }
            if ($remoteCommit -ne $expectedCommit) { throw "Remote $branch commit verification failed after release." }
            $remoteTree = (Invoke-WorktreeGit -Root $worktree.path -Arguments @("rev-parse", "$remoteCommit^{tree}")).stdout.Trim()
            if ($remoteTree -ne $candidateTree) { throw "Remote $branch tree verification failed after release." }
        }
        if ($publication.mode -eq 'atomic-git') {
            Add-DeliveryPublicationObservation -Channel master -Commit $publication.masterCommit -Recovered:($publication.masterCommit -ceq $remoteMaster)
        }
        Publish-ReleaseVersion -Commit $publication.masterCommit
        Sync-LocalDevelopAfterPublish
        $deliverySucceeded = $true
        return [pscustomobject]@{
            status = "released"; commit = $publication.masterCommit; candidateCommit = $candidate; tree = $candidateTree; version = $Version
            publicationMode = $publication.mode; pullRequest = $publication.pullRequest
            developCommit = $publication.developCommit; masterCommit = $publication.masterCommit
            developPublished = $true; dependenciesInstallable = [bool]$installability.installable; masterReleased = $true
            aiRulesCompatibility = [string]$installability.aiRulesStatus
            qualificationReused = [bool]$FrozenAttempt
            publishedDevelopRunId = $publishedDevelopRunId; publishedDevelopValidationMs = $publishedDevelopValidationMs
            planId = [string]$deliveryPlan.planId; planPath = $deliveryPlanPath
            qualificationTiming = Get-DeliveryQualificationTimingSummary -Tree $candidateTree -NotBefore $(if ($FrozenAttempt) { ConvertTo-DeliveryUtcDateTime -Value $FrozenAttempt.startedAt } else { $operationStartedAt }) -OperationStartedAt $operationStartedAt
        }
    } finally {
        if (-not $FrozenAttempt -and -not $deliverySucceeded -and $deliveryPlan -and $worktree) {
            foreach ($mode in @("Develop", "Release")) {
                try { [void](Register-DeliveryGateResources -Plan $deliveryPlan -CandidateRoot $worktree.path -Mode $mode -Failed) }
                catch { Write-Warning "Could not journal failed $mode resources: $($_.Exception.Message)" }
            }
        }
        $customGate = $script:GateScript -ne (Join-Path $script:Root "scripts\check.ps1")
        if ($deliverySucceeded -or $customGate -or ($FrozenAttempt -and -not $candidateResourceId)) {
            Remove-DeliveryWorktree -Worktree $worktree
            if ($candidateResourceId) { [void](Set-DeliveryResourceState -ResourceId $candidateResourceId -State "removed") }
        } elseif ($worktree) {
            if ($candidateResourceId) { [void](Set-DeliveryResourceState -ResourceId $candidateResourceId -State "retained") }
            Write-Warning "Release candidate was preserved for diagnosis and retry: $($worktree.path) (branch $($worktree.branch)). No force push was attempted."
        }
    }
}

function Promote-AccumulatedDevelopToMaster {
    param([switch]$WithChannelCleanup)

    Assert-CleanDeliveryWorktree
    $attempt = Read-DevelopPublicationAttempt
    if (-not $attempt -and (Test-Path -LiteralPath (Get-DevelopPublicationAttemptPath) -PathType Leaf)) {
        throw 'DELIVERY_FROZEN_PROMOTION_PROOF_INVALID: the saved publication checkpoint could not be read. Inspect Status and restore the original checkpoint before retrying PromoteRelease. The queue was preserved.'
    }
    $resume = $false
    if ($attempt -and $attempt.requireRelease -and
        (-not $attempt.PSObject.Properties['fullReleaseRequested'] -or $attempt.fullReleaseRequested)) {
        if ([string]$attempt.phase -ceq 'remote-pushed') {
            $resume = $true
        } elseif ([string]$attempt.phase -ceq 'component-finalized') {
            # The push may have landed before the phase update reached disk.
            [void](Invoke-DeliveryGit -Arguments @('fetch', $script:Remote, 'develop'))
            $observed = Get-GitValue -Arguments @('rev-parse', "$script:Remote/develop")
            $resume = (Invoke-DeliveryGit -Arguments @('merge-base', '--is-ancestor', [string]$attempt.candidate, $observed) -AllowFailure).exitCode -eq 0
        }
    }
    $published = $null
    $script:RetainDevelopPublicationAttempt = $true
    if (-not $resume) {
        if (@(Get-QueueEntries).Count -eq 0) {
            Write-Verbose "PromoteRelease found no resumable train; using the ordinary ReleaseMaster qualification path."
            return $(if ($WithChannelCleanup) { Invoke-ReleaseMasterWithCleanup } else { Release-DevelopToMaster })
        }
        $script:RequireRelease = $true
        $published = if ($WithChannelCleanup) { Invoke-PublishDevelopWithCleanup } else { Publish-AccumulatedDevelop }
        $attempt = Read-DevelopPublicationAttempt
        if (-not $published.developPublished -or -not $published.releaseQualified -or -not $attempt -or
            [string]$attempt.candidate -cne [string]$published.commit -or [string]$attempt.tree -cne [string]$published.tree) {
            throw 'PromoteRelease requires an exact saved candidate published to develop with full Release qualification. Inspect Status and continue the saved publication.'
        }
    }

    $releaseArguments = @{ FrozenAttempt = $attempt; RecoverFrozenDevelop = ($resume -or [bool]($published.PSObject.Properties['recovered'] -and $published.recovered)) }
    $released = if ($WithChannelCleanup) { Invoke-ReleaseMasterWithCleanup @releaseArguments } else { Release-DevelopToMaster @releaseArguments }
    if ($attempt.PSObject.Properties['promotionRef']) { Remove-DevelopPromotionRef -Ref ([string]$attempt.promotionRef) }
    Remove-DevelopPublicationAttempt
    $released | Add-Member -NotePropertyName releaseTrain -NotePropertyValue $true -Force
    if ($resume) {
        $released | Add-Member -NotePropertyName resumedReleaseTrain -NotePropertyValue $true -Force
    } else {
        $released | Add-Member -NotePropertyName developQualificationCommit -NotePropertyValue ([string]$attempt.candidate) -Force
        if ($WithChannelCleanup) {
            [void](Add-DeliveryCleanupResults -Result $released -Runs @(@($published.cleanupRuns) + @($released.cleanupRuns)))
        }
    }
    return $released
}
