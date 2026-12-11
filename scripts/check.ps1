[CmdletBinding()]
param(
    [ValidateSet("Targeted", "Smoke", "Fast", "Full", "Develop", "Release")]
    [string]$Mode = "Smoke",
    [string]$BaseRef = "",
    [string[]]$ChangedPath = @(),
    [string[]]$CoverageContract = @(),
    [string]$AiRulesSource = "",
    [switch]$Offline,
    [string]$E2EProjectRoot = "",
    [string]$AgentTarget = "",
    [string]$FreshProjectsRoot = "C:\itlj",
    [string]$OutputDirectory = "build\test-results\local",
    [string]$QualificationPath = "build\test-results\qualification\full.json",
    [string]$DevelopQualificationPath = "build\test-results\qualification\develop.json",
    [ValidateRange(1, 8)]
    [int]$PesterWorkers = 3,
    [ValidateSet("Auto", "Restart")]
    [string]$ReleaseResumeMode = "Auto",
    [string]$ReleaseCapabilities = "",
    [string]$PrerunReleaseCapabilities = "",
    [string]$PublishedDevelopReuseContextPath = "",
    [string]$PublishedDevelopRequiredJourneys = ""
)

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$script:ExplicitAiRulesSource = $PSBoundParameters.ContainsKey("AiRulesSource") -and -not [string]::IsNullOrWhiteSpace($AiRulesSource)
$pesterWorkersExplicit = $PSBoundParameters.ContainsKey("PesterWorkers")
$effectiveMode = $(if ($Mode -eq "Fast") { "Smoke" } else { $Mode })
if ($Mode -eq "Fast") { Write-Warning "Mode Fast is deprecated and now aliases Smoke. Use Targeted for a change or Smoke for a short source sanity check." }

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
# Unattended gate: stand actions started through the external window launcher
# (init-project, new-dev-branch, close-dev-branch) run without a visible terminal.
$env:ITL_AGENT_WINDOW_STYLE = "Hidden"
$CoverageContract = @($CoverageContract | ForEach-Object { @(([string]$_) -split ',') } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

function Resolve-RepositoryPath {
    param([string]$Path, [string]$Root)
    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    return [System.IO.Path]::GetFullPath((Join-Path $Root $Path))
}

function Get-RelativeRepositoryPath {
    param([string]$Path, [string]$Root)
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    if (-not $fullPath.StartsWith($fullRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $fullPath.Replace('\', '/')
    }
    return $fullPath.Substring($fullRoot.Length).TrimStart([char[]]'\/').Replace('\', '/')
}

function New-InventoryEntry {
    param([string]$Path, [string]$Root)
    return [ordered]@{
        path = Get-RelativeRepositoryPath -Path $Path -Root $Root
        sha256 = Get-CanonicalTextSha256 -Path $Path
    }
}

function Get-CanonicalTextSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    $text = [System.IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding $false))
    $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($text.Replace("`r`n", "`n").Replace("`r", "`n"))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$script:sourceE2EArtifactBinding = $null
$script:sourceE2EArtifactBindingPath = ''
. (Join-Path $PSScriptRoot "release-qualification.ps1")
. (Join-Path $PSScriptRoot "quality-contracts.ps1")
. (Join-Path $PSScriptRoot "develop-static-qualification.ps1")
. (Join-Path $PSScriptRoot "develop-e2e-qualification.ps1")
. (Join-Path $PSScriptRoot "stand-env-identity.ps1")
$qualityCatalog = Get-QualityContractCatalog -RepositoryRoot $repoRoot
# Make a configured pwsh visible to every gate child; the complete inventory
# requires it at its Pester stage.
[void](Resolve-WorkflowGatePwsh -RepositoryRoot $repoRoot)
$effectivePesterWorkers = Resolve-PesterWorkerCount -Mode $effectiveMode -RequestedWorkerCount $PesterWorkers -Explicit $pesterWorkersExplicit -Catalog $qualityCatalog
$budgetPrefix = $effectiveMode.Substring(0, 1).ToLowerInvariant() + $effectiveMode.Substring(1)
$modeTargetBudgetSeconds = [int]$qualityCatalog.budgets.("${budgetPrefix}TargetSeconds")
$modeHardBudgetSeconds = [int]$qualityCatalog.budgets.("${budgetPrefix}HardSeconds")
$selectedReleaseCapabilities = @($ReleaseCapabilities -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
$releaseE2EHardBudgetSeconds = 0
if ($effectiveMode -eq "Release") {
    $releaseCatalog = Get-QualityReleaseStageCatalog -RepositoryRoot $repoRoot
    $releaseBudget = Get-ReleaseE2EBudgetProjection -StageCatalog $releaseCatalog -QualityCatalog $qualityCatalog -RequireRelease:($selectedReleaseCapabilities.Count -eq 0) -ReleaseCapability $selectedReleaseCapabilities
    $modeHardBudgetSeconds = [int]$releaseBudget.gateHardSeconds
    $releaseE2EHardBudgetSeconds = [int]$releaseBudget.e2eHardSeconds
}
if ($modeTargetBudgetSeconds -le 0 -or $modeHardBudgetSeconds -lt $modeTargetBudgetSeconds) { throw "Invalid $effectiveMode target/hard budget in the quality contract catalog." }
$pesterHardBudgetSeconds = [int]$qualityCatalog.budgets.fullHardSeconds
if ($pesterHardBudgetSeconds -le 0) { throw "Invalid Full Pester hard budget in the quality contract catalog." }
$outputRoot = Resolve-RepositoryPath -Path $OutputDirectory -Root $repoRoot
$qualificationFullPath = Resolve-RepositoryPath -Path $QualificationPath -Root $repoRoot
$developQualificationFullPath = Resolve-RepositoryPath -Path $DevelopQualificationPath -Root $repoRoot
$summaryPath = Join-Path $outputRoot "check-summary.json"
$junitPath = Join-Path $outputRoot "pester.xml"
$startedAt = [DateTime]::UtcNow
$overallStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$stages = New-Object System.Collections.Generic.List[object]
$pesterResult = $null
$qualifiedResult = $null
$pesterVersion = ""
$pesterShardSummary = $null
$pesterInputIdentity = $null
$pesterInputIdentityObserved = $false
$failure = $null
$aiRulesRelease = $null
$forkSourceRoot = ""
$forkQualificationPath = ""
$forkQualificationSha256 = ""
$e2eReportPath = ""
$developE2EReportPath = ""
$developPlan = $null
$script:developAncestorRoutes = @{}
$script:developScenarioExecution = @{}
$script:developCurrentStaticProof = $null
$script:developJourneyInputs = @{}
$developScript = ""
$developRulesSource = ""
$developQualificationRoot = ""
$reuseQualification = $false
$qualificationReuseKind = ""
$existingQualification = $null
$parallelCompatibility = $null
$releaseContextPath = ""
$releaseContext = $null
$releaseDevelopProof = $null
$releaseFullProof = $null
$continuationProof = $null

function Add-StageResult {
    param(
        [string]$Name,
        [string]$Status,
        [ValidateSet("executed", "reused", "skipped", "infrastructure-retried-once", "speculative")][string]$Execution,
        [string]$Reason,
        [string]$Detail,
        [datetime]$StartedAt,
        [int64]$DurationMs
    )
    $script:stages.Add([ordered]@{
        name = $Name
        status = $Status
        execution = $Execution
        reason = $Reason
        detail = $Detail
        startedAt = $StartedAt.ToString("o")
        finishedAt = [DateTime]::UtcNow.ToString("o")
        durationMs = $DurationMs
    }) | Out-Null
}

# The one owner of the shard runner's inputs. The Pester stage and its
# diagnostic isolated rerun both start workers through invoke-pester-shards.ps1
# with these arguments, so a rerun sees the same environment (AI rules source,
# Vanessa source-build archive, declared external inputs, module path).
function Get-PesterShardRunnerArguments {
    param([string]$ShardOutputRoot, [string]$ShardJunitPath, [string]$ShardSelectionPath = "", [switch]$IsolatedRerun)
    $arguments = @("-RepositoryRoot", $repoRoot, "-OutputRoot", $ShardOutputRoot, "-JunitPath", $ShardJunitPath)
    if ($IsolatedRerun) { $arguments += @("-WorkerCount", "1", "-IsolatedRerun") }
    else {
        $arguments += @("-WorkerCount", [string]$effectivePesterWorkers, "-RequestedWorkerCount", [string]$PesterWorkers)
        if (-not $pesterWorkersExplicit) { $arguments += "-WorkerCountDefaulted" }
    }
    if ($ShardSelectionPath) { $arguments += @("-SelectionPath", $ShardSelectionPath) }
    if ($effectiveMode -notin @("Targeted", "Smoke") -and $resolvedAiRulesSource) { $arguments += @("-AiRulesSource", $resolvedAiRulesSource) }
    return $arguments
}

# Diagnostic only: after a Pester failure, rerun the failed files once, serially
# and alone, to tell a nondeterministic failure from a reproducible one. The gate
# still fails either way; no proof, cache entry or registration comes from it.
# A file reproduces only when one of its originally failed tests fails again;
# a different test failing alone is not a reproduction.
function Invoke-PesterIsolatedRerun {
    $reportPath = Join-Path $outputRoot "pester-isolated-rerun.json"
    $report = [ordered]@{ schemaVersion = 1; status = "skipped"; reason = ""; files = @() }
    try {
        $root = $repoRoot.TrimEnd('\') + '\'
        function Get-PesterFailedCasesByFile([Xml.XmlDocument]$Document) {
            $cases = @{}
            foreach ($case in @($Document.SelectNodes('//testcase[failure or error]'))) {
                $file = [string]$case.GetAttribute('classname')
                if (-not $file) { $file = [string]$case.ParentNode.GetAttribute('name') }
                if ($file -and [IO.Path]::IsPathRooted($file)) { $file = [IO.Path]::GetFullPath($file) }
                if (-not $file.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $file = $file.Substring($root.Length).Replace('\', '/')
                if ($file -notlike 'tests/pester/*.Tests.ps1') { continue }
                if (-not $cases.ContainsKey($file)) { $cases[$file] = New-Object System.Collections.Generic.List[string] }
                $cases[$file].Add([string]$case.GetAttribute('name')) | Out-Null
            }
            return $cases
        }
        $failedCases = @{}
        $observed = @{}
        if (Test-Path -LiteralPath $junitPath -PathType Leaf) {
            $document = New-Object Xml.XmlDocument; $document.XmlResolver = $null; $document.Load($junitPath)
            # Tracked timings only order admission; the failed file's own time in
            # this run is the evidence of how long its isolated rerun needs.
            foreach ($suite in @($document.SelectNodes('//testsuite[@name and @time]'))) {
                $file = [string]$suite.GetAttribute('name')
                $seconds = 0.0
                if ([IO.Path]::IsPathRooted($file) -and [double]::TryParse([string]$suite.GetAttribute('time'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds)) {
                    $observed[(Split-Path -Leaf $file)] = $seconds
                }
            }
            $failedCases = Get-PesterFailedCasesByFile $document
        }
        $failed = @($failedCases.Keys | Sort-Object -Unique)
        if ($failed.Count -eq 0) { $report.reason = "no failed Pester file was reported" }
        elseif ($failed.Count -gt 5) { $report.reason = "$($failed.Count) failed files suggest a systematic failure" }
        else {
            $timings = (Get-Content -LiteralPath (Join-Path $repoRoot "scripts\pester-timings.json") -Raw -Encoding UTF8 | ConvertFrom-Json).files
            $estimate = 60
            foreach ($file in $failed) {
                $leaf = Split-Path -Leaf $file
                $seconds = [Math]::Max($(if ($timings.PSObject.Properties[$leaf]) { [double]$timings.$leaf } else { 60 }), $(if ($observed.ContainsKey($leaf)) { [double]$observed[$leaf] } else { 0 }))
                $estimate += [int][Math]::Ceiling(2 * $seconds)
            }
            $remaining = $modeHardBudgetSeconds - [int][Math]::Ceiling($overallStopwatch.Elapsed.TotalSeconds)
            if ($remaining -lt $estimate) { $report.reason = "remaining budget ${remaining}s is below the ${estimate}s estimate" }
            else {
                $rerunRoot = Join-Path $outputRoot "pester-isolated-rerun"
                New-Item -ItemType Directory -Force -Path $rerunRoot | Out-Null
                $report.files = @(foreach ($file in $failed) {
                    $name = [IO.Path]::GetFileNameWithoutExtension($file)
                    $fileRoot = Join-Path $rerunRoot $name
                    if (Test-Path -LiteralPath $fileRoot) { Remove-Item -LiteralPath $fileRoot -Recurse -Force }
                    New-Item -ItemType Directory -Force -Path $fileRoot | Out-Null
                    $selectionPath = Join-Path $fileRoot "selection.json"; $rerunJunitPath = Join-Path $fileRoot "pester.xml"
                    [IO.File]::WriteAllText($selectionPath, (([ordered]@{ schemaVersion = 1; tests = @($file) } | ConvertTo-Json -Depth 4) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
                    try {
                        Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot "scripts\invoke-pester-shards.ps1") -Arguments @(Get-PesterShardRunnerArguments -ShardOutputRoot $fileRoot -ShardJunitPath $rerunJunitPath -ShardSelectionPath $selectionPath -IsolatedRerun) -TimeoutSeconds $estimate -NoProgressSeconds $estimate -LogName "pester-isolated-$name"
                    } catch { }
                    # Only a worker result is a verdict. A rerun stopped before its
                    # result (deadline, crash) reproduced nothing: it stays skipped.
                    $outcome = "skipped"
                    $originalFailures = @($failedCases[$file] | Sort-Object -Unique)
                    $isolatedFailures = @()
                    $summaryPath = Join-Path $fileRoot "pester-shards\summary.json"
                    if (Test-Path -LiteralPath $summaryPath -PathType Leaf) {
                        try {
                            $summary = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
                            if (@($summary.workers).Count -eq 1) {
                                if ([string]$summary.status -eq "passed") { $outcome = "passed" }
                                else {
                                    if (Test-Path -LiteralPath $rerunJunitPath -PathType Leaf) {
                                        $rerunDocument = New-Object Xml.XmlDocument; $rerunDocument.XmlResolver = $null; $rerunDocument.Load($rerunJunitPath)
                                        $rerunCases = Get-PesterFailedCasesByFile $rerunDocument
                                        if ($rerunCases.ContainsKey($file)) { $isolatedFailures = @($rerunCases[$file] | Sort-Object -Unique) }
                                    }
                                    $outcome = if (@($isolatedFailures | Where-Object { $_ -cin $originalFailures }).Count) { "failed" } else { "not-reproduced" }
                                }
                            }
                        } catch { $outcome = "skipped" }
                    }
                    [pscustomobject][ordered]@{ path = $file; isolatedRerun = $outcome; originalFailures = $originalFailures; isolatedFailures = $isolatedFailures }
                })
                $report.status = if (@($report.files | Where-Object { $_.isolatedRerun -eq "passed" }).Count) { "passed-in-isolation" } elseif (@($report.files | Where-Object { $_.isolatedRerun -eq "failed" }).Count) { "reproduced" } else { "inconclusive" }
            }
        }
    } catch { $report.status = "skipped"; $report.reason = "isolated rerun was not possible: $($_.Exception.Message)" }
    [IO.File]::WriteAllText($reportPath, (($report | ConvertTo-Json -Depth 5) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    $passed = @($report.files | Where-Object { $_.isolatedRerun -eq "passed" } | ForEach-Object { $_.path })
    $reproduced = @($report.files | Where-Object { $_.isolatedRerun -eq "failed" } | ForEach-Object { $_.path })
    $different = @($report.files | Where-Object { $_.isolatedRerun -eq "not-reproduced" })
    $unfinished = @($report.files | Where-Object { $_.isolatedRerun -eq "skipped" } | ForEach-Object { $_.path })
    if ($report.status -eq "skipped") { return " Isolated rerun skipped: $($report.reason)." }
    $text = ""
    if ($passed.Count) { $text += " Isolated rerun: $($passed -join ', ') passed alone (nondeterministic; diagnose the unstable test, not the product)." }
    if ($reproduced.Count) { $text += " Isolated rerun: $($reproduced -join ', ') failed again." }
    # A different failure alone neither reproduces nor excuses the original one.
    foreach ($entry in $different) {
        $others = if (@($entry.isolatedFailures).Count) { @($entry.isolatedFailures) -join '; ' } else { 'no failed test case reported' }
        $text += " Isolated rerun inconclusive: $($entry.path) did not repeat its failed tests; other tests failed alone ($others); see its pester-isolated log."
    }
    if ($unfinished.Count) { $text += " Isolated rerun inconclusive: $($unfinished -join ', ') ended without a worker result; see its pester-isolated log." }
    return $text
}

function Invoke-GateStage {
    param(
        [string]$Name,
        [string]$Reason,
        [scriptblock]$Body,
        [string]$Detail = ""
    )
    $stageStartedAt = [DateTime]::UtcNow
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $attempt = 0
    do {
        $attempt++
        try {
            $result = & $Body
            $stopwatch.Stop()
            $execution = if ($attempt -eq 1) { "executed" } else { "infrastructure-retried-once" }
            Add-StageResult -Name $Name -Status "passed" -Execution $execution -Reason $Reason -Detail $Detail -StartedAt $stageStartedAt -DurationMs $stopwatch.ElapsedMilliseconds
            return $result
        } catch {
            $message = $_.Exception.Message
            $infrastructure = $message -match '(?i)(connection (?:reset|aborted)|temporarily unavailable|timed out waiting for|429\b|ECONNRESET|RPC server is unavailable|process could not be started|cannot access the file because it is being used by another process)'
            $retrySafeLeaf = $Name -in @("fork-check", "ai-rules-compatibility")
            if ($attempt -eq 1 -and $infrastructure -and $retrySafeLeaf) {
                Write-Warning "Infrastructure failure in retry-safe leaf '$Name'; retrying this leaf once: $message"
                continue
            }
            $stopwatch.Stop()
            $failureClass = if ($infrastructure) { "infrastructure" } else { "owner" }
            Add-StageResult -Name $Name -Status "failed" -Execution "executed" -Reason "$Reason; failureClass=$failureClass; attempts=$attempt" -Detail $message -StartedAt $stageStartedAt -DurationMs $stopwatch.ElapsedMilliseconds
            throw
        }
    } while ($attempt -lt 2)
}

function Add-ReusedStage {
    param([string]$Name, [string]$Reason, [string]$Detail = "")
    Add-StageResult -Name $Name -Status "passed" -Execution "reused" -Reason $Reason -Detail $Detail -StartedAt ([DateTime]::UtcNow) -DurationMs 0
}

function Add-SkippedStage {
    param([string]$Name, [string]$Reason, [string]$Detail = "")
    Add-StageResult -Name $Name -Status "skipped" -Execution "skipped" -Reason $Reason -Detail $Detail -StartedAt ([DateTime]::UtcNow) -DurationMs 0
}

function Set-StageMetrics {
    param([string]$Name, [object]$Metrics)
    if (-not $Metrics) { return }
    $stage = @($script:stages | Where-Object { [string]$_['name'] -eq $Name } | Select-Object -Last 1)
    if ($stage.Count -eq 0) { return }
    $stage[0]['metrics'] = $Metrics
}

function Ensure-DevelopE2ERoute {
    param(
        [Parameter(Mandatory = $true)][string]$Journey,
        [Parameter(Mandatory = $true)][object]$Plan,
        [string]$Reason = "owner-selected public journey",
        [switch]$DeferForStatic
    )
    if($qualityCatalog.developJourneys.PSObject.Properties['scenarios']) {
        return Invoke-DevelopScenarioJourney -Journey $Journey -Plan $Plan -DeferForStatic:$DeferForStatic
    }
    $routePath = Join-Path $script:developQualificationRoot ("develop-e2e-$Journey.json")
    $identitySha256 = Get-DevelopE2EIdentitySha256 -ReleaseContext $script:releaseContext -ForkIdentity $script:aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
    $standStateSha256 = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
    if (Restore-DevelopE2EQualification -RepositoryRoot $repoRoot -OutputPath $routePath -Tree $tree -Journey $Journey -IdentitySha256 $identitySha256 -StandStateSha256 $standStateSha256) {
        if (@($script:stages | Where-Object { [string]$_['name'] -eq "develop-e2e-$Journey" }).Count -eq 0) {
            Add-ReusedStage -Name "develop-e2e-$Journey" -Reason "exact-tree SHA-verified journey checkpoint" -Detail $routePath
        }
        return $routePath
    }

    $reuseDiagnostics=[Collections.Generic.List[object]]::new()
    $inputIdentity = Get-DevelopE2EInputIdentity -RepositoryRoot $repoRoot -Journey $Journey -Catalog $qualityCatalog -ProjectRoot $E2EProjectRoot -AiRulesSource $script:developRulesSource -AgentTarget $AgentTarget -ArtifactBinding $script:sourceE2EArtifactBinding -Diagnostics $reuseDiagnostics -FreshProjectsRoot ([string](Get-Variable -Name FreshProjectsRoot -ValueOnly -ErrorAction SilentlyContinue))
    if(-not $inputIdentity) { Add-DevelopReuseDiagnostic -Diagnostics $reuseDiagnostics -Code 'COMPLETE_BINDING_UNAVAILABLE' }
    $ancestor = Get-DevelopE2EAncestorQualification -RepositoryRoot $repoRoot -Tree $tree -Journey $Journey -IdentitySha256 $identitySha256 -StandStateSha256 $standStateSha256 -InputIdentity $inputIdentity -StaticProof $script:developCurrentStaticProof -AllowPendingStatic:$DeferForStatic -Diagnostics $reuseDiagnostics
    if ($ancestor -and [string]$ancestor.continuation.proofKind -eq 'pending-current-static') {
        Write-Host "Develop E2E ${Journey}: matching SHA-verified journey inputs; waiting for the current candidate's complete static proof."
        return $null
    }
    if ($ancestor) {
        # Preserve the historical report bytes and execution identity. The current
        # combined qualification owns the checked continuation, not a new execution.
        Copy-Item -LiteralPath $ancestor.reportPath -Destination $routePath -Force
        if (-not (Test-Path -LiteralPath $routePath -PathType Leaf) -or (Get-FileHash -LiteralPath $routePath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ancestor.sha256) { throw 'DEVELOP_E2E_CONTINUATION_CORRUPT' }
        $script:developAncestorRoutes[$Journey] = $ancestor
        Add-ReusedStage -Name "develop-e2e-$Journey" -Reason 'SHA-verified ancestor journey with complete matching inputs and exact candidate static continuation' -Detail $routePath
        return $routePath
    }

    if($reuseDiagnostics.Count) {
        $Reason += '; reuse rejected: ' + (@($reuseDiagnostics | ForEach-Object {
            $_.code + $(if($_.inputs.Count){' ['+($_.inputs -join ', ')+']'})
        }) -join '; ')
        Write-Host "Develop E2E ${Journey}: $Reason"
    }
    $rawPath = Join-Path $outputRoot ("develop-e2e-$Journey-raw.json")
    Invoke-GateStage -Name "develop-e2e-$Journey" -Reason $Reason -Detail $rawPath -Body {
        $beforeInputs = Get-DevelopE2EInputIdentity -RepositoryRoot $repoRoot -Journey $Journey -Catalog $qualityCatalog -ProjectRoot $E2EProjectRoot -AiRulesSource $script:developRulesSource -AgentTarget $AgentTarget -ArtifactBinding $script:sourceE2EArtifactBinding -FreshProjectsRoot ([string](Get-Variable -Name FreshProjectsRoot -ValueOnly -ErrorAction SilentlyContinue))
        $script:developJourneyInputs[$Journey] = $beforeInputs
        $journeyHardSeconds = Get-DevelopE2EJourneyHardBudgetSeconds -Catalog $qualityCatalog -Journey $Journey
        $developArguments = @("-CandidateRoot", $repoRoot, "-ProjectRoot", ([IO.Path]::GetFullPath($E2EProjectRoot)), "-AiRulesSource", $script:developRulesSource, "-OutputPath", $rawPath, "-Journey", $Journey, "-FreshProjectsRoot", $FreshProjectsRoot)
        if (-not [string]::IsNullOrWhiteSpace($AgentTarget)) { $developArguments += @("-AgentTarget", $AgentTarget) }
        if ($script:sourceE2EArtifactBindingPath) { $developArguments += @('-ArtifactBindingPath', $script:sourceE2EArtifactBindingPath) }
        Invoke-PowerShellChild -ScriptPath $script:developScript -Arguments $developArguments -TimeoutSeconds $journeyHardSeconds -NoProgressSeconds 900 -LogName "develop-e2e-$Journey"
        if (-not (Test-Path -LiteralPath $rawPath -PathType Leaf)) { throw "Develop E2E $Journey summary was not created." }
        $raw = Get-Content -LiteralPath $rawPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $result = @($raw.journeys | Where-Object { [string]$_.name -eq $Journey }) | Select-Object -First 1
        if ([int]$raw.schemaVersion -ne 2 -or [string]$raw.kind -ne "itl-develop-e2e" -or [string]$raw.status -ne "passed" -or
            [string]$raw.candidate.tree -ne $tree -or @($raw.requestedJourneys).Count -ne 1 -or [string]$raw.requestedJourneys[0] -ne $Journey -or [string]$result.status -ne "passed") {
            throw "Develop E2E $Journey did not qualify the exact candidate tree: $([string]$raw.error)"
        }
        $identitySha256 = Get-DevelopE2EIdentitySha256 -ReleaseContext $script:releaseContext -ForkIdentity $script:aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
        $standStateSha256 = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
        $routeReport = New-DevelopE2ERouteReport -RepositoryRoot $repoRoot -Plan $Plan -Journey $Journey -IdentitySha256 $identitySha256 -StandStateSha256 $standStateSha256 -JourneyResult $result
        [IO.File]::WriteAllText($routePath, (($routeReport | ConvertTo-Json -Depth 16) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
        $inputIdentity = Get-DevelopE2EInputIdentity -RepositoryRoot $repoRoot -Journey $Journey -Catalog $qualityCatalog -ProjectRoot $E2EProjectRoot -AiRulesSource $script:developRulesSource -AgentTarget $AgentTarget -ArtifactBinding $script:sourceE2EArtifactBinding -FreshProjectsRoot ([string](Get-Variable -Name FreshProjectsRoot -ValueOnly -ErrorAction SilentlyContinue))
        # Binding is cache eligibility, not a barrier to the actual passed run.
        if (-not $beforeInputs -or -not $inputIdentity -or [string]$beforeInputs.fingerprint -cne [string]$inputIdentity.fingerprint) { $inputIdentity = $null }
        [void](Save-DevelopE2EQualification -RepositoryRoot $repoRoot -ReportPath $routePath -Tree $tree -Journey $Journey -IdentitySha256 $identitySha256 -StandStateSha256 $standStateSha256 -InputIdentity $inputIdentity)
    } | Out-Null
    return $routePath
}

function ConvertTo-NativeArgument {
    param([string]$Value)
    if ($null -eq $Value) { return '""' }
    return '"' + $Value.Replace('"', '\"') + '"'
}

function Start-PowerShellChildProcess {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [string]$LogName = "child"
    )
    $stdoutPath = Join-Path $outputRoot ($LogName + ".stdout.log")
    $stderrPath = Join-Path $outputRoot ($LogName + ".stderr.log")
    $argumentParts = @("-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (ConvertTo-NativeArgument $ScriptPath))
    foreach ($argument in @($Arguments)) { $argumentParts += (ConvertTo-NativeArgument ([string]$argument)) }
    $originalPowerShellModulePath = $env:PSModulePath
    $resetModulePathForWindowsPowerShell = [string]$PSVersionTable.PSEdition -eq "Core"
    try {
        # Start-Process does not apply PowerShell Core's native-command PSModulePath
        # normalization. Remove the Core-only home while preserving shared roots.
        if ($resetModulePathForWindowsPowerShell) {
            $coreModuleRoot = [IO.Path]::GetFullPath((Join-Path $PSHOME "Modules")).TrimEnd('\')
            $compatibleModuleRoots = @($originalPowerShellModulePath -split ';' | Where-Object {
                if ([string]::IsNullOrWhiteSpace($_)) { return $false }
                try { return -not [string]::Equals([IO.Path]::GetFullPath($_).TrimEnd('\'), $coreModuleRoot, [StringComparison]::OrdinalIgnoreCase) }
                catch { return $true }
            })
            $env:PSModulePath = $compatibleModuleRoots -join ';'
        }
        $process = Start-Process -FilePath "powershell.exe" -ArgumentList ($argumentParts -join " ") -WorkingDirectory $repoRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
    } finally {
        if ($resetModulePathForWindowsPowerShell) {
            if ($null -eq $originalPowerShellModulePath) { Remove-Item Env:PSModulePath -ErrorAction SilentlyContinue }
            else { $env:PSModulePath = $originalPowerShellModulePath }
        }
    }
    $null = $process.Handle
    return [pscustomobject]@{ process = $process; stdoutPath = $stdoutPath; stderrPath = $stderrPath; logName = $LogName; startedAt = [DateTime]::UtcNow }
}

function Stop-GateChildProcessTree {
    param([object]$Process)
    if (-not $Process -or $Process.HasExited) { return }
    $processId = [int]$Process.Id
    if ($env:OS -eq "Windows_NT") {
        # Windows PowerShell raises redirected native stderr as a terminating
        # error under Stop. A descendant that exits during the kill makes
        # taskkill report "could not be terminated", which replaced the
        # caller's timeout reason and skipped the wait below (2026-11 runs).
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try { & taskkill.exe /PID $processId /T /F *> $null } finally { $ErrorActionPreference = $previousPreference }
    } else { Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue }
    try { $Process.WaitForExit() } catch {}
}

function Wait-PowerShellChildProcess {
    param(
        [Parameter(Mandatory = $true)][object]$Child,
        [int]$TimeoutSeconds = 300,
        [int]$NoProgressSeconds = 600,
        [string[]]$ProgressPaths = @()
    )
    $process = $Child.process
    $started = [DateTime]::UtcNow
    $lastProgress = $started
    $lastHeartbeat = $started
    $remainingOverallSeconds = [Math]::Max(1, $modeHardBudgetSeconds - [int][Math]::Ceiling($overallStopwatch.Elapsed.TotalSeconds))
    $effectiveTimeoutSeconds = [Math]::Min($TimeoutSeconds, $remainingOverallSeconds)
    $lastLength = -1L
    $lastWriteTicks = -1L
    while (-not $process.WaitForExit(5000)) {
        $now = [DateTime]::UtcNow
        $length = 0L
        $latestWriteTicks = 0L
        $progress = @($ProgressPaths)
        if ($Child.PSObject.Properties['getProgressPaths']) { $progress += @(& $Child.getProgressPaths) }
        foreach ($path in @($Child.stdoutPath, $Child.stderrPath) + $progress) {
            if (Test-Path -LiteralPath $path -PathType Leaf -ErrorAction SilentlyContinue) {
                $item = Get-Item -LiteralPath $path
                $length += $item.Length
                $latestWriteTicks = [Math]::Max($latestWriteTicks, $item.LastWriteTimeUtc.Ticks)
            }
            elseif (Test-Path -LiteralPath $path -PathType Container -ErrorAction SilentlyContinue) {
                foreach ($item in @(Get-ChildItem -LiteralPath $path -File -Recurse -ErrorAction SilentlyContinue)) {
                    $length += $item.Length
                    $latestWriteTicks = [Math]::Max($latestWriteTicks, $item.LastWriteTimeUtc.Ticks)
                }
            }
        }
        if ($length -ne $lastLength -or $latestWriteTicks -ne $lastWriteTicks) {
            $lastLength = $length
            $lastWriteTicks = $latestWriteTicks
            $lastProgress = $now
        }
        $elapsedSeconds = [int]($now - $started).TotalSeconds
        $idleSeconds = [int]($now - $lastProgress).TotalSeconds
        if ($elapsedSeconds -ge $effectiveTimeoutSeconds -or ($NoProgressSeconds -gt 0 -and $idleSeconds -ge $NoProgressSeconds)) {
            Stop-GateChildProcessTree -Process $process
            $reason = if ($elapsedSeconds -ge $effectiveTimeoutSeconds) { "remaining mode budget $effectiveTimeoutSeconds seconds" } else { "no progress for $NoProgressSeconds seconds" }
            throw "$($Child.logName) stopped after $reason. See $($Child.stdoutPath) and $($Child.stderrPath)"
        }
        if (($now - $lastHeartbeat).TotalSeconds -ge 30) {
            Write-Host "ITL gate stage '$($Child.logName)': elapsed=${elapsedSeconds}s; noProgress=${idleSeconds}s; hardRemaining=$($effectiveTimeoutSeconds - $elapsedSeconds)s."
            Update-GateMemoryTelemetry
            $lastHeartbeat = $now
        }
    }
    $process.WaitForExit(); $process.Refresh()
    if ([int]$process.ExitCode -ne 0) { throw "$($Child.logName) failed with exit code $($process.ExitCode). See $($Child.stdoutPath) and $($Child.stderrPath)" }
}

function Invoke-PowerShellChild {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [int]$TimeoutSeconds = 300,
        [int]$NoProgressSeconds = 600,
        [string[]]$ProgressPaths = @(),
        [string]$LogName = "child"
    )
    $child = Start-PowerShellChildProcess -ScriptPath $ScriptPath -Arguments $Arguments -LogName $LogName
    Wait-PowerShellChildProcess -Child $child -TimeoutSeconds $TimeoutSeconds -NoProgressSeconds $NoProgressSeconds -ProgressPaths $ProgressPaths
}

function Complete-ParallelGateStage {
    param([string]$Name, [string]$Reason, [string]$Detail, [object]$Child, [int]$TimeoutSeconds, [int]$NoProgressSeconds = 600, [string[]]$ProgressPaths = @())
    try {
        Wait-PowerShellChildProcess -Child $Child -TimeoutSeconds $TimeoutSeconds -NoProgressSeconds $NoProgressSeconds -ProgressPaths $ProgressPaths
        Add-StageResult -Name $Name -Status "passed" -Execution "executed" -Reason $Reason -Detail $Detail -StartedAt $Child.startedAt -DurationMs ([int64]([DateTime]::UtcNow - $Child.startedAt).TotalMilliseconds)
        # Collection can occur long after this parallel child exits. Retain the
        # enclosing interval and record actual execution separately for ETA.
        try {
            $exitAt=$Child.process.ExitTime.ToUniversalTime()
            $startAt=$Child.process.StartTime.ToUniversalTime()
            if($exitAt -ge $startAt) {
                Set-StageMetrics -Name $Name -Metrics ([ordered]@{
                    timingKind='process-exit';processDurationMs=[int64]($exitAt-$startAt).TotalMilliseconds;
                    collectionDelayMs=[int64][math]::Max(0,([DateTime]::UtcNow-$exitAt).TotalMilliseconds)
                })
            }
        } catch { } # Unavailable telemetry cannot reject a successful check.
    } catch {
        Add-StageResult -Name $Name -Status "failed" -Execution "executed" -Reason $Reason -Detail $_.Exception.Message -StartedAt $Child.startedAt -DurationMs ([int64]([DateTime]::UtcNow - $Child.startedAt).TotalMilliseconds)
        throw
    }
}

# A concurrent stand stage starts only with this reservation per running
# stage: available memory plus host commit headroom below the same 90% line
# the Pester runner keeps. Otherwise the stage stays in the sequential path.
$script:parallelStageAvailableBytes = 2GB
$script:parallelStageCommitBytes = 4GB
$script:gateMemoryTelemetry = [ordered]@{ samples = 0; minAvailableBytes = -1L; maxCommittedBytes = 0L; commitLimitBytes = 0L }
$script:stagePreruns = [ordered]@{}

function Get-GateMemorySnapshot {
    try {
        $memory = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -OperationTimeoutSec 2 -ErrorAction Stop
        return [pscustomobject]@{ availableBytes = [long]$memory.AvailableBytes; committedBytes = [long]$memory.CommittedBytes; commitLimitBytes = [long]$memory.CommitLimit }
    } catch { return $null }
}

function Update-GateMemoryTelemetry {
    $telemetry = Get-Variable -Name gateMemoryTelemetry -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($null -eq $telemetry) { return }
    $snapshot = Get-GateMemorySnapshot
    if (-not $snapshot) { return } # Unavailable telemetry cannot reject a check.
    $telemetry.samples++
    if ($telemetry.minAvailableBytes -lt 0 -or $snapshot.availableBytes -lt $telemetry.minAvailableBytes) { $telemetry.minAvailableBytes = $snapshot.availableBytes }
    if ($snapshot.committedBytes -gt $telemetry.maxCommittedBytes) { $telemetry.maxCommittedBytes = $snapshot.committedBytes }
    $telemetry.commitLimitBytes = $snapshot.commitLimitBytes
}

function Test-GateParallelStageAdmission {
    param([int]$Running, [AllowNull()][object]$Snapshot)
    if (-not $Snapshot) { return $false }
    $headroom = [long][Math]::Max(0.0, [double]$Snapshot.commitLimitBytes * 0.90 - [double]$Snapshot.committedBytes)
    $stages = $Running + 1
    return $Snapshot.availableBytes -ge ($stages * $script:parallelStageAvailableBytes) -and $headroom -ge ($stages * $script:parallelStageCommitBytes)
}

function Start-DevelopJourneyPreruns {
    param([string[]]$Journeys)
    # Longest journey first, so memory pressure defers the shorter one. Each
    # child saves its own scenario proof; the sequential owner later consumes
    # it only after the complete current static proof, or executes as before.
    foreach ($journey in @($Journeys | Sort-Object { Get-DevelopE2EJourneyHardBudgetSeconds -Catalog $qualityCatalog -Journey $_ } -Descending)) {
        $journeyInput = Get-DevelopE2EInputIdentity -RepositoryRoot $repoRoot -Journey $journey -Catalog $qualityCatalog -ProjectRoot $E2EProjectRoot -AiRulesSource $script:developRulesSource -AgentTarget $AgentTarget -ArtifactBinding $script:sourceE2EArtifactBinding -FreshProjectsRoot $FreshProjectsRoot
        if (-not $journeyInput) { continue } # Without a complete binding no reusable proof can result.
        $records = @(Get-DevelopScenarioReusePlan $repoRoot $tree $journey $journeyInput $qualityCatalog -AllowPendingStatic -ProjectRoot $E2EProjectRoot)
        $execute = @($records | Where-Object { $_.execution -in @('execute', 'setup') } | ForEach-Object { $_.id })
        if ($execute.Count -eq 0) { continue }
        Update-GateMemoryTelemetry
        if (-not (Test-GateParallelStageAdmission -Running $script:stagePreruns.Count -Snapshot (Get-GateMemorySnapshot))) {
            Write-Host "Develop E2E ${journey}: memory admission defers concurrent execution to the sequential journey path."
            continue
        }
        $rawPath = Join-Path $outputRoot "develop-e2e-$journey-prerun-raw.json"
        $arguments = @('-CandidateRoot', $repoRoot, '-ProjectRoot', $E2EProjectRoot, '-AiRulesSource', $script:developRulesSource,
            '-OutputPath', $rawPath, '-Journey', $journey, '-Scenario', ($execute -join ','), '-FreshProjectsRoot', $FreshProjectsRoot)
        if ($AgentTarget) { $arguments += @('-AgentTarget', $AgentTarget) }
        if ($script:sourceE2EArtifactBindingPath) { $arguments += @('-ArtifactBindingPath', $script:sourceE2EArtifactBindingPath) }
        $child = Start-PowerShellChildProcess -ScriptPath $script:developScript -Arguments $arguments -LogName "develop-e2e-$journey-prerun"
        $script:stagePreruns["develop-e2e-$journey-prerun"] = [pscustomobject]@{ child = $child; blocking = $true; progressPaths = @()
            timeoutSeconds = (Get-DevelopE2EJourneyHardBudgetSeconds -Catalog $qualityCatalog -Journey $journey)
            reason = "concurrent scenario execution before static: $($execute -join ', ')"; detail = $rawPath }
    }
}

function Invoke-ReleaseFixtureCandidatePreparation {
    $fixtureRules = if ($aiRulesRelease) { [string]$aiRulesRelease.sourceRoot } else { $resolvedAiRulesSource }
    $fixturePath = Join-Path $outputRoot 'release-fixture.json'
    Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot 'scripts/source-e2e-fixture.ps1') `
        -Arguments @('-Action','Prepare','-Phase','Release','-ProjectRoot',$E2EProjectRoot,'-CandidateRoot',$repoRoot,
            '-AiRulesSource',$fixtureRules,'-AgentTarget',$AgentTarget,'-FreshProjectsRoot',$FreshProjectsRoot,'-OutputPath',$fixturePath) -TimeoutSeconds 16800 -NoProgressSeconds 900 -LogName 'fixture-prepare-release'
    $script:releaseFixturePreparation = Get-Content -LiteralPath $fixturePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:releaseFixtureRoot = [string]$script:releaseFixturePreparation.projectRoot
}

function Get-ReleaseE2EProgressPaths {
    param([string]$ProjectRoot)
    return @(
        $outputRoot,
        (Join-Path ([IO.Path]::GetFullPath($ProjectRoot)) ".agent-1c\locks"),
        (Get-SourceE2ENativeLogsPath -ProjectRoot $ProjectRoot),
        (Get-SourceE2ENativeLogsPath -ProjectRoot (Get-SourceE2EReleaseStand -ProjectRoot $ProjectRoot).worktreePath)
    )
}

function Start-ReleaseStagePrerun {
    param([string[]]$Capabilities)
    # The Release gate still runs after Develop. Its own checkpoint admission
    # reuses a passed stage of this exact fixture identity or executes again.
    # Export requires fresh evidence in the final run. Keep ordinary child
    # cleanup and the remaining native checkpoint workload in the prerun.
    $Capabilities = @($Capabilities | Where-Object { $_ -ne 'result-cleanup' })
    if (-not $Capabilities.Count) { return }
    Update-GateMemoryTelemetry
    if (-not (Test-GateParallelStageAdmission -Running $script:stagePreruns.Count -Snapshot (Get-GateMemorySnapshot))) {
        Write-Host "Release E2E $($Capabilities -join ','): memory admission leaves the stage to the Release gate."
        return
    }
    $startedAt = [DateTime]::UtcNow
    try {
        $budget = Get-ReleaseE2EBudgetProjection -StageCatalog (Get-QualityReleaseStageCatalog -RepositoryRoot $repoRoot) -QualityCatalog $qualityCatalog -ReleaseCapability $Capabilities
        $rulesSource = if ($aiRulesRelease) { [string]$aiRulesRelease.sourceRoot } elseif ($forkSourceRoot) { $forkSourceRoot } else { $resolvedAiRulesSource }
        $fixturePath = Join-Path $outputRoot 'release-fixture.json'
        $reportPath = Join-Path $outputRoot 'release-e2e-prerun-summary.json'
        $stopPath = Join-Path $outputRoot ("release-e2e-prerun-stop-$([guid]::NewGuid().ToString('N'))")
        $arguments = @('-ProjectRoot', $E2EProjectRoot, '-AiRulesSource', $rulesSource, '-FreshProjectsRoot', $FreshProjectsRoot,
            '-FixtureReceiptPath', $fixturePath, '-OutputPath', $reportPath, '-Capabilities', ($Capabilities -join ','),
            '-QualificationContextPath', $releaseContextPath, '-PrerunStopPath', $stopPath)
        if ($AgentTarget) { $arguments += @('-AgentTarget', $AgentTarget) }
        $child = Start-PowerShellChildProcess -ScriptPath (Join-Path $repoRoot 'scripts/invoke-release-prerun.ps1') -Arguments $arguments -LogName 'release-e2e-prerun'
        $progressReader = ${function:Get-ReleaseE2EProgressPaths}
        $child | Add-Member -NotePropertyName getProgressPaths -NotePropertyValue ({
            if (Test-Path -LiteralPath $fixturePath -PathType Leaf) {
                try {
                    $fixture = Get-Content -LiteralPath $fixturePath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ([string]$fixture.claim.status -ceq 'ready') { & $progressReader -ProjectRoot ([string]$fixture.projectRoot) }
                } catch { } # The fixture owner's report and exit code decide admission.
            }
        }.GetNewClosure())
        $script:stagePreruns['release-e2e-prerun'] = [pscustomobject]@{ child = $child; blocking = $false; timeoutSeconds = (16800 + [int]$budget.e2eHardSeconds)
            progressPaths = @($outputRoot)
            reason = "speculative Release stages for the Release gate checkpoint: $($Capabilities -join ', ')"; detail = $reportPath; stopPath = $stopPath }
    } catch {
        # Speculation never decides Develop; the Release gate prepares again.
        Add-StageResult -Name 'release-e2e-prerun' -Status 'failed' -Execution 'speculative' -Reason 'Release gate executes these stages itself' -Detail $_.Exception.Message -StartedAt $startedAt -DurationMs ([int64]([DateTime]::UtcNow - $startedAt).TotalMilliseconds)
    }
}

function Request-ReleaseStagePrerunStop {
    param([string]$Failure)
    if (-not $script:stagePreruns.Contains('release-e2e-prerun')) { return }
    $prerun = $script:stagePreruns['release-e2e-prerun']
    if ($prerun.child.process.HasExited -or [IO.File]::Exists($prerun.stopPath)) { return }
    Write-Host ('ITL_GATE_PRERUN_STOP: ' + ($Failure -replace '[\r\n]+', ' '))
    try {
        [IO.File]::WriteAllBytes($prerun.stopPath, [byte[]]@())
        Write-Host 'Speculative Release will stop at its next stage boundary and retain passed checkpoints.'
    } catch {
        Write-Warning "Could not signal the speculative Release stage: $($_.Exception.Message)"
    }
}

function Complete-StagePreruns {
    $blockingFailure = $null
    foreach ($name in @($script:stagePreruns.Keys)) {
        $prerun = $script:stagePreruns[$name]
        $script:stagePreruns.Remove($name)
        $remaining = [int][Math]::Max(1, $prerun.timeoutSeconds - ([DateTime]::UtcNow - $prerun.child.startedAt).TotalSeconds)
        try {
            Complete-ParallelGateStage -Name $name -Reason $prerun.reason -Detail $prerun.detail -Child $prerun.child -TimeoutSeconds $remaining -NoProgressSeconds 900 -ProgressPaths $prerun.progressPaths
        } catch {
            if ($prerun.blocking) {
                if (-not $blockingFailure) {
                    $blockingFailure = $_
                    Request-ReleaseStagePrerunStop -Failure $_.Exception.Message
                }
            }
            else { $stage = @($script:stages | Where-Object { [string]$_['name'] -eq $name } | Select-Object -Last 1); if ($stage.Count) { $stage[0]['execution'] = 'speculative' } }
        } finally {
            if ($name -eq 'release-e2e-prerun') {
                Remove-Item -LiteralPath $prerun.stopPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
    if ($blockingFailure) { throw $blockingFailure }
}

function Resolve-AiRulesSource {
    if (-not [string]::IsNullOrWhiteSpace($AiRulesSource)) { return $AiRulesSource }
    if (-not [string]::IsNullOrWhiteSpace($env:ITL_AI_RULES_SOURCE_PATH)) { return $env:ITL_AI_RULES_SOURCE_PATH }
    return "https://github.com/xmentosx/itl_ai_rules_1c.git"
}

function Get-LocalForkRelease {
    param([string]$SourceRoot)
    if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot ".git"))) { throw "Release requires a local Git checkout of the controlled ai_rules fork." }
    if (@(& git -C $SourceRoot status --porcelain).Count -gt 0) { throw "Controlled fork checkout must be clean for qualification." }
    $origin = (& git -C $SourceRoot remote get-url origin).Trim()
    if ($origin.Replace('\', '/').TrimEnd('/').ToLowerInvariant() -notmatch 'github\.com/xmentosx/itl_ai_rules_1c(?:\.git)?$') { throw "Release aiRules source is not the controlled fork: $origin" }
    $projectTemplate = Get-Content -LiteralPath (Join-Path $repoRoot "templates\project.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    $lockTemplate = Get-Content -LiteralPath (Join-Path $repoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    $entry = $lockTemplate.dependencies.aiRules1c
    $tag = [string]$entry.ref
    $commit = [string]$entry.commit
    if ([string]::IsNullOrWhiteSpace($tag) -or $commit -notmatch '^[0-9a-fA-F]{40}$' -or [string]$projectTemplate.aiRules.ref -ne $tag) { throw "Workflow templates do not define one valid pinned fork tag and commit." }
    if ((& git -C $SourceRoot cat-file -t "refs/tags/$tag" 2>$null).Trim() -ne "tag") { throw "Pinned fork tag must exist locally and be annotated: $tag" }
    $tagCommit = (& git -C $SourceRoot rev-parse "refs/tags/$tag^{}" 2>$null).Trim().ToLowerInvariant()
    if ($tagCommit -ne $commit.ToLowerInvariant()) { throw "Pinned fork tag does not resolve to the locked commit: $tag -> $tagCommit, lock=$commit" }
    $releaseBranch = "release/$tag"
    $branchCommit = [string](& git -C $SourceRoot rev-parse --verify "refs/heads/$releaseBranch" 2>$null)
    if (-not $branchCommit) { $branchCommit = [string](& git -C $SourceRoot rev-parse --verify "refs/remotes/origin/$releaseBranch" 2>$null) }
    if (-not $branchCommit -or $branchCommit.Trim().ToLowerInvariant() -ne $commit.ToLowerInvariant()) { throw "Pinned release branch '$releaseBranch' is missing or does not match $commit." }
    $tree = (& git -C $SourceRoot rev-parse "$commit^{tree}").Trim()
    $releaseRoot = ""
    $candidateRoot = ""
    foreach ($line in @(& git -C $SourceRoot worktree list --porcelain)) {
        if ($line -like "worktree *") { $candidateRoot = $line.Substring(9) }
        elseif ($line -like "HEAD *" -and $line.Substring(5).Trim().ToLowerInvariant() -eq $commit.ToLowerInvariant()) { $releaseRoot = $candidateRoot; break }
        elseif ([string]::IsNullOrWhiteSpace($line)) { $candidateRoot = "" }
    }
    if (-not $releaseRoot) { throw "No local clean worktree is checked out at pinned release $tag@$commit. Create one from the immutable tag before Full/Release qualification." }
    $releaseRoot = [System.IO.Path]::GetFullPath($releaseRoot)
    if (@(& git -C $releaseRoot status --porcelain).Count -gt 0) { throw "Pinned fork release worktree must be clean: $releaseRoot" }
    $compatibilityStatus = [string]$entry.compatibilityStatus
    $upstreamRef = [string]$entry.upstreamRef
    $upstreamCommit = [string]$entry.upstreamCommit
    $allowPendingQualification = $effectiveMode -in @("Full", "Develop") -and $script:ExplicitAiRulesSource -and $compatibilityStatus -eq "pending"
    if (($compatibilityStatus -ne "passed" -and -not $allowPendingQualification) -or -not $upstreamRef -or $upstreamCommit -notmatch '^[0-9a-fA-F]{40}$') {
        throw "Workflow aiRules lock lacks eligible compatibility and upstream provenance. Full may qualify pending only with an explicit local -AiRulesSource; Release and implicit sources require passed."
    }
    $upstreamObjectType = (& git -C $releaseRoot cat-file -t $upstreamCommit 2>$null).Trim()
    $upstreamMergeBase = (& git -C $releaseRoot merge-base $upstreamCommit $commit 2>$null).Trim().ToLowerInvariant()
    if ($upstreamObjectType -ne "commit" -or $upstreamMergeBase -ne $upstreamCommit.ToLowerInvariant()) {
        throw "Pinned fork provenance mismatch: upstream $upstreamCommit is not an ancestor of $commit."
    }
    return [ordered]@{ repo = $origin; tag = $tag; commit = $commit.ToLowerInvariant(); tree = $tree; sourceRoot = $releaseRoot; upstreamRef = $upstreamRef; upstreamCommit = $upstreamCommit; compatibilityStatus = $compatibilityStatus }
}

function Test-HasExactInventory {
    param([object[]]$Entries, [string[]]$ActualPaths, [string]$Root)
    try {
        $expectedPaths = @($Entries | ForEach-Object { ([string]$_.path).Replace('\', '/') } | Sort-Object)
        if (($expectedPaths -join "`n") -ne (@($ActualPaths | Sort-Object) -join "`n")) { return $false }
        foreach ($entry in @($Entries)) {
            $path = if ([System.IO.Path]::IsPathRooted([string]$entry.path)) { [string]$entry.path } else { Join-Path $Root ([string]$entry.path).Replace('/', '\') }
            if (-not (Test-Path $path -PathType Leaf)) { return $false }
            $expectedHash = ([string]$entry.sha256).ToLowerInvariant()
            $canonicalHash = Get-CanonicalTextSha256 -Path $path
            $byteHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            # Workflow qualifications use canonical text hashes; controlled-fork schema 1 uses exact byte hashes.
            if ($canonicalHash -ne $expectedHash -and $byteHash -ne $expectedHash) { return $false }
        }
        return $true
    } catch { return $false }
}

function Test-ForkQualification {
    param([string]$SourceRoot, [string]$Path, [object]$Identity)
    if (-not (Test-Path $Path -PathType Leaf)) { return $false }
    try {
        $q = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$q.kind -ne "itl-ai-rules-full-qualification" -or [string]$q.status -ne "passed" -or -not [bool]$q.reusable) { return $false }
        if ([string]$q.repository.commit -ne [string]$Identity.commit -or [string]$q.repository.tree -ne [string]$Identity.tree -or -not [bool]$q.repository.worktreeClean) { return $false }
        if ([string]$q.provenance.upstreamRef -ne [string]$Identity.upstreamRef -or [string]$q.provenance.upstreamCommit -ne [string]$Identity.upstreamCommit) { return $false }
        $actualTests = @(Get-ChildItem -LiteralPath (Join-Path $SourceRoot "tests") -Recurse -File -Filter "*.ps1" | ForEach-Object { Get-RelativeRepositoryPath -Path $_.FullName -Root $SourceRoot })
        if (-not (Test-HasExactInventory -Entries @($q.inventory.tests) -ActualPaths $actualTests -Root $SourceRoot)) { return $false }
        $requiredScripts = @("scripts/check.ps1", "scripts/publish-fork-release.ps1")
        if (Test-Path -LiteralPath (Join-Path $SourceRoot "scripts\full-check-contract.ps1")) {
            $requiredScripts += "scripts/full-check-contract.ps1"
        }
        if (-not (Test-HasExactInventory -Entries @($q.inventory.scripts) -ActualPaths $requiredScripts -Root $SourceRoot)) { return $false }
        $junit = if ([System.IO.Path]::IsPathRooted([string]$q.junit.path)) { [string]$q.junit.path } else { Join-Path $SourceRoot ([string]$q.junit.path).Replace('/', '\') }
        if (-not (Test-Path $junit -PathType Leaf)) { return $false }
        return ((Get-FileHash -LiteralPath $junit -Algorithm SHA256).Hash.ToLowerInvariant() -eq ([string]$q.junit.sha256).ToLowerInvariant())
    } catch { return $false }
}

function Get-WorkflowGateScriptPaths {
    $paths = @(
        (Join-Path $repoRoot "scripts\check.ps1"),
        (Join-Path $repoRoot "scripts\git-path-list.ps1"),
        (Join-Path $repoRoot "scripts\quality-contracts.ps1"),
        (Join-Path $repoRoot "scripts\resolve-targeted-tests.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-supervisor.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-process.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-queue.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-component.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-plan.ps1"),
        (Join-Path $repoRoot "scripts\delivery-native-plan.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-resources.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-ref-cleanup.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-candidate.ps1"),
        (Join-Path $repoRoot "scripts\source-delivery-cleanup.ps1"),
        (Join-Path $repoRoot "scripts\develop-static-qualification.ps1"),
        (Join-Path $repoRoot "scripts\develop-e2e-qualification.ps1"),
        (Join-Path $repoRoot "scripts\develop-e2e-scenarios.ps1"),
        (Join-Path $repoRoot "scripts\ai-rules-native-inputs.ps1"),
        (Join-Path $repoRoot "scripts\develop-journey-inputs.ps1"),
        (Join-Path $repoRoot "scripts\invoke-develop-e2e.ps1"),
        (Join-Path $repoRoot "scripts\source-e2e-manifest-repair.ps1"),
        (Join-Path $repoRoot "scripts\source-e2e-workflow-update.ps1"),
        (Join-Path $repoRoot "scripts\test-powershell-encoding.ps1"),
        (Join-Path $repoRoot "scripts\test-release-readiness.ps1"),
        (Join-Path $repoRoot "scripts\invoke-release-e2e.ps1"),
        (Join-Path $repoRoot "scripts\release-e2e\stages.json"),
        (Join-Path $repoRoot "scripts\test-ai-rules-compatibility.ps1"),
        (Join-Path $repoRoot "scripts\test-ai-rules-overlay-lock.ps1"),
        (Join-Path $repoRoot "scripts\invoke-pester-shards.ps1"),
        (Join-Path $repoRoot "scripts\invoke-pester-runtime.ps1"),
        (Join-Path $repoRoot "scripts\run-pester-shard.ps1"),
        (Join-Path $repoRoot "scripts\pester-timings.json"),
        (Join-Path $repoRoot "scripts\release-qualification.ps1"),
        (Join-Path $repoRoot "scripts\promote-ai-rules-compatibility.ps1")
    )
    $stageRoot = Join-Path $repoRoot "scripts\release-e2e"
    if (Test-Path -LiteralPath $stageRoot -PathType Container) {
        $paths += @(Get-ChildItem -LiteralPath $stageRoot -Recurse -File | ForEach-Object { $_.FullName })
    }
    return @($paths | Sort-Object -Unique)
}

function Get-CurrentPesterInputIdentity {
    if ($script:pesterInputIdentityObserved) { return $script:pesterInputIdentity }
    $script:pesterInputIdentityObserved = $true
    try {
        $identityRoot = Join-Path $outputRoot 'pester-input-identity'
        $arguments = @('-RepositoryRoot',$repoRoot,'-OutputRoot',$identityRoot,'-JunitPath',(Join-Path $identityRoot 'unused.xml'),'-InputIdentityOnly')
        if ($resolvedAiRulesSource) { $arguments += @('-AiRulesSource',$resolvedAiRulesSource) }
        Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot 'scripts/invoke-pester-shards.ps1') -Arguments $arguments -TimeoutSeconds 300 -NoProgressSeconds 120 -LogName 'pester-input-identity'
        $identity = Get-Content -LiteralPath (Join-Path $identityRoot 'pester-shards/input-identity.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        if (Test-PesterInputIdentityRecord $identity) { $script:pesterInputIdentity = $identity }
    } catch {
        # Observation cannot qualify reuse; the ordinary scheduler remains the
        # original task's execution route, including its unknown-input policy.
        $script:pesterInputIdentity = $null
    }
    return $script:pesterInputIdentity
}

function Test-WorkflowQualification {
    param([string]$Path, [string]$Commit, [string]$Tree, [object]$ForkIdentity, [switch]$AllowIndependentExactTree)
    if (-not (Test-Path $Path -PathType Leaf)) { return $null }
    try {
        $q = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([int]$q.schemaVersion -notin @(1,2,3,4) -or -not (Test-WorkflowFullQualificationRecord $q)) { return $null }
        if (-not [bool]$q.repository.worktreeClean) { return $null }
        if (([int]$q.schemaVersion -eq 3 -or ([int]$q.schemaVersion -eq 4 -and $q.PSObject.Properties['continuation'])) -and -not (Test-RecordedWorkflowContinuation -Record $q.continuation -Commit ([string]$q.repository.commit) -Tree ([string]$q.repository.tree))) { return $null }
        $evidenceCommit = if ([int]$q.schemaVersion -ge 2 -and [string]$q.repository.evidenceCommit) { [string]$q.repository.evidenceCommit } else { [string]$q.repository.commit }
        $continuation = $null
        $reuseArguments = @{
            RepositoryRoot = $repoRoot
            SchemaVersion = [int]$q.schemaVersion
            QualifiedCommit = [string]$q.repository.commit
            EvidenceCommit = $evidenceCommit
            QualifiedTree = [string]$q.repository.tree
            CurrentCommit = $Commit
            CurrentTree = $Tree
        }
        $reuseKind = if ($AllowIndependentExactTree) {
            Get-CachedWorkflowQualificationReuseKind @reuseArguments
        } else {
            Get-WorkflowQualificationReuseKind @reuseArguments
        }
        if (-not $reuseKind) {
            $continuation = Get-WorkflowContinuationProof -RepositoryRoot $repoRoot -QualifiedCommit ([string]$q.repository.commit) -CurrentCommit $Commit -CurrentTree $Tree
            if (-not $continuation) { return $null }
            $reuseKind = "targeted-continuation"
        }
        if ([string]$q.fork.commit -ne [string]$ForkIdentity.commit -or [string]$q.fork.tree -ne [string]$ForkIdentity.tree -or
            [string]$q.fork.tag -ne [string]$ForkIdentity.tag -or [string]$q.fork.upstreamRef -ne [string]$ForkIdentity.upstreamRef -or
            [string]$q.fork.upstreamCommit -ne [string]$ForkIdentity.upstreamCommit) { return $null }
        $forkQualification = [string]$q.fork.qualificationPath
        if (-not (Test-Path -LiteralPath $forkQualification -PathType Leaf) -or (Get-FileHash -LiteralPath $forkQualification -Algorithm SHA256).Hash.ToLowerInvariant() -ne ([string]$q.fork.qualificationSha256).ToLowerInvariant()) { return $null }
        $currentPlatform = if ($PSVersionTable.ContainsKey("Platform")) { [string]$PSVersionTable["Platform"] } else { "Win32NT" }
        $currentOs = if ($PSVersionTable.ContainsKey("OS")) { [string]$PSVersionTable["OS"] } else { [string][System.Environment]::OSVersion.VersionString }
        $parentMatches = [string]$q.environment.powershellVersion -eq [string]$PSVersionTable.PSVersion -and
            [string]$q.environment.powershellEdition -eq [string]$PSVersionTable.PSEdition -and
            [string]$q.environment.platform -eq $currentPlatform -and [string]$q.environment.os -eq $currentOs
        if (-not $continuation) {
            $actualTests = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot "tests\pester") -Recurse -File -Filter "*.ps1" | ForEach-Object { Get-RelativeRepositoryPath -Path $_.FullName -Root $repoRoot })
            if (-not (Test-HasExactInventory -Entries @($q.inventory.tests) -ActualPaths $actualTests -Root $repoRoot)) { return $null }
            $requiredScripts = @(Get-WorkflowGateScriptPaths | ForEach-Object { Get-RelativeRepositoryPath -Path $_ -Root $repoRoot })
            if (-not (Test-HasExactInventory -Entries @($q.inventory.scripts) -ActualPaths $requiredScripts -Root $repoRoot)) { return $null }
        }
        $junit = if ([System.IO.Path]::IsPathRooted([string]$q.junit.path)) { [string]$q.junit.path } else { Join-Path $repoRoot ([string]$q.junit.path).Replace('/', '\') }
        if (-not (Test-Path $junit -PathType Leaf)) { return $null }
        if ((Get-FileHash -LiteralPath $junit -Algorithm SHA256).Hash.ToLowerInvariant() -ne ([string]$q.junit.sha256).ToLowerInvariant()) { return $null }
        $canReusePester = [int]$q.schemaVersion -eq 4 -and [bool]$q.reusable -and $parentMatches -and -not $continuation -and
            (Test-PesterInputIdentityMatch -Recorded $q.pesterInputs -Current (Get-CurrentPesterInputIdentity))
        return [pscustomobject]@{ qualification = $q; reuseKind = $reuseKind; evidenceCommit = $evidenceCommit; continuation = $continuation; canReusePester=[bool]$canReusePester }
    } catch { return $null }
}



function Test-DevelopQualification {
    param([string]$Commit, [string]$Tree, [object]$FullProof = $null, [string]$ExpectedIdentitySha256 = "",
        [string]$ExpectedStandStateSha256 = "", [switch]$StoredProofOnly, [ref]$RejectionReason)
    if ($RejectionReason) { $RejectionReason.Value = '' }
    try {
        if (-not (Test-Path -LiteralPath $developQualificationFullPath -PathType Leaf)) {
            throw "DEVELOP_PROOF_MISSING: '$developQualificationFullPath'."
        }
        if (-not (Test-Path -LiteralPath $qualificationFullPath -PathType Leaf)) {
            throw "DEVELOP_PROOF_STATIC_MISSING: '$qualificationFullPath'."
        }
        $qualification = Get-Content -LiteralPath $developQualificationFullPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([int]$qualification.schemaVersion -notin @(1, 2, 3, 4) -or [string]$qualification.kind -ne "itl-workflow-develop-qualification" -or [string]$qualification.status -ne "passed") {
            throw 'DEVELOP_PROOF_INVALID: unsupported or failed Develop record.'
        }
        if ([int]$qualification.schemaVersion -ge 2 -and $qualification.PSObject.Properties["continuation"] -and -not (Test-RecordedWorkflowContinuation -Record $qualification.continuation -Commit ([string]$qualification.repository.commit) -Tree ([string]$qualification.repository.tree))) {
            throw 'DEVELOP_PROOF_CONTINUATION_INVALID: the saved Targeted continuation does not validate.'
        }
        $reuseKind = Get-WorkflowQualificationReuseKind -RepositoryRoot $repoRoot -SchemaVersion 2 -QualifiedCommit ([string]$qualification.repository.commit) -EvidenceCommit ([string]$qualification.repository.evidenceCommit) -QualifiedTree ([string]$qualification.repository.tree) -CurrentCommit $Commit -CurrentTree $Tree
        $continuation = $null
        if (-not $reuseKind) {
            $continuation = Get-WorkflowContinuationProof -RepositoryRoot $repoRoot -QualifiedCommit ([string]$qualification.repository.commit) -CurrentCommit $Commit -CurrentTree $Tree
            if (-not $continuation -or @($continuation.scopes) -contains "develop") {
                throw "DEVELOP_PROOF_CANDIDATE_CHANGED: saved commit '$($qualification.repository.commit)' is not qualified for '$Commit'."
            }
            $journeyPlan = Resolve-DevelopE2EJourneyPlan -RepositoryRoot $repoRoot -ChangedPath @($continuation.paths) -Catalog $qualityCatalog
            if (@($journeyPlan.journeys).Count -gt 0) {
                throw 'DEVELOP_PROOF_CANDIDATE_CHANGED: the continuation requires Develop journeys.'
            }
            $reuseKind = "targeted-continuation"
        }
        if (-not $StoredProofOnly) {
            $currentFullHash = (Get-FileHash -LiteralPath $qualificationFullPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($currentFullHash -ne ([string]$qualification.fullQualificationSha256).ToLowerInvariant() -and
                (-not $FullProof -or [string]$FullProof.qualification.repository.commit -ne [string]$qualification.repository.commit -or
                [string]$FullProof.qualification.repository.tree -ne [string]$qualification.repository.tree)) {
                throw "DEVELOP_PROOF_STATIC_BINDING_CHANGED: '$qualificationFullPath' differs from the saved Develop binding."
            }
        }
        $reportPath = if ([IO.Path]::IsPathRooted([string]$qualification.e2e.path)) { [string]$qualification.e2e.path } else { Join-Path $repoRoot ([string]$qualification.e2e.path).Replace('/', '\') }
        if (-not (Test-Path -LiteralPath $reportPath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $reportPath -Algorithm SHA256).Hash.ToLowerInvariant() -ne ([string]$qualification.e2e.sha256).ToLowerInvariant()) {
            throw "DEVELOP_PROOF_REPORT_INVALID: missing report or mismatched SHA-256 at '$reportPath'."
        }
        if ([int]$qualification.schemaVersion -ge 3) {
            if ([string]$qualification.identitySha256 -notmatch '^[a-f0-9]{64}$' -or -not $qualification.PSObject.Properties["journeys"]) {
                throw 'DEVELOP_PROOF_INVALID: the runtime fingerprint or journey inventory is missing.'
            }
            if ($ExpectedIdentitySha256 -and [string]$qualification.identitySha256 -ne $ExpectedIdentitySha256) {
                throw "DEVELOP_PROOF_RUNTIME_CHANGED: saved fingerprint '$($qualification.identitySha256)', current '$ExpectedIdentitySha256'."
            }
            $requiredJourneys = @("upgrade", "fresh")
            if ([int]$qualification.schemaVersion -eq 4) {
                if (-not $qualification.PSObject.Properties["plan"] -or [string]$qualification.plan.kind -ne "itl-develop-e2e-journey-plan") { throw 'DEVELOP_PROOF_PLAN_INVALID: missing journey plan.' }
                $report = Get-Content -LiteralPath $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]$report.kind -ne "itl-develop-e2e-combined" -or [string]$report.status -ne "passed" -or
                    [string]$report.candidate.tree -ne $Tree -or
                    (Get-DevelopE2ECanonicalJsonSha256 -Value $report.plan) -ne (Get-DevelopE2ECanonicalJsonSha256 -Value $qualification.plan)) { throw "DEVELOP_PROOF_PLAN_INVALID: report '$reportPath' does not match the candidate and saved plan." }
                $requiredJourneys = @($qualification.journeys.PSObject.Properties | ForEach-Object { [string]$_.Name })
                $plannedJourneys = @($qualification.plan.journeys)
                if (@($plannedJourneys | Select-Object -Unique).Count -ne $plannedJourneys.Count) { throw 'DEVELOP_PROOF_PLAN_INVALID: duplicate journey in the plan.' }
                foreach ($plannedJourney in $plannedJourneys) {
                    if ($plannedJourney -notin @("upgrade", "fresh") -or $plannedJourney -notin $requiredJourneys) {
                        throw "DEVELOP_PROOF_PLAN_INVALID: unknown or missing planned journey '$plannedJourney'."
                    }
                }
            }
            foreach ($journey in $requiredJourneys) {
                if ($journey -notin @("upgrade", "fresh")) { throw "DEVELOP_PROOF_PLAN_INVALID: unknown recorded journey '$journey'." }
                $property = $qualification.journeys.PSObject.Properties[$journey]
                $record = if ($property) { $property.Value } else { $null }
                if (-not $record -or [string]$record.evidenceCommit -notmatch '^[a-f0-9]{40}$' -or [string]$record.evidenceTree -notmatch '^[a-f0-9]{40}$') {
                    throw "DEVELOP_PROOF_ROUTE_INVALID: missing evidence identity for '$journey'."
                }
                $journeyPath = if ([IO.Path]::IsPathRooted([string]$record.path)) { [string]$record.path } else { Join-Path $repoRoot ([string]$record.path).Replace('/', '\') }
                $continued = [string]$record.execution -eq "continued"
                if (-not (Test-Path -LiteralPath $journeyPath -PathType Leaf) -or
                    (Get-FileHash -LiteralPath $journeyPath -Algorithm SHA256).Hash.ToLowerInvariant() -ne ([string]$record.sha256).ToLowerInvariant()) {
                    throw "DEVELOP_PROOF_ROUTE_INVALID: '$journey' report is missing or its SHA-256 changed at '$journeyPath'."
                }
                if ([int]$qualification.schemaVersion -eq 4 -and $journey -notin $plannedJourneys -and -not $continued) {
                    throw "DEVELOP_PROOF_PLAN_INVALID: '$journey' is outside the plan and has no continuation."
                }
                $routeIdentitySha256 = if ($continued) { [string]$record.identitySha256 } else { [string]$qualification.identitySha256 }
                if ($continued -and ($routeIdentitySha256 -notmatch '^[a-f0-9]{64}$' -or [string]$record.standStateSha256 -notmatch '^[a-f0-9]{64}$')) {
                    throw "DEVELOP_PROOF_ROUTE_INVALID: continuation fingerprints are missing for '$journey'."
                }
                $routeReport = Get-Content -LiteralPath $journeyPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]$routeReport.identitySha256 -cne $routeIdentitySha256) {
                    throw "DEVELOP_PROOF_ROUTE_INVALID: '$journey' report fingerprint does not match '$journeyPath'."
                }
                if ($StoredProofOnly) { continue }

                if ($record.PSObject.Properties['inputIdentity'] -and $record.inputIdentity) {
                    $rulesRoot = if ($aiRulesRelease -and $aiRulesRelease.PSObject.Properties['sourceRoot']) { [string]$aiRulesRelease.sourceRoot } else { $resolvedAiRulesSource }
                    $currentInputs = Get-DevelopE2EInputIdentity -RepositoryRoot $repoRoot -Journey $journey -Catalog $qualityCatalog -ProjectRoot $E2EProjectRoot -AiRulesSource $rulesRoot -AgentTarget $AgentTarget -ArtifactBinding $script:sourceE2EArtifactBinding -FreshProjectsRoot ([string](Get-Variable -Name FreshProjectsRoot -ValueOnly -ErrorAction SilentlyContinue))
                    if (-not $currentInputs -or [string]$currentInputs.fingerprint -cne [string]$record.inputIdentity.fingerprint -or
                        (Get-DevelopE2ECanonicalJsonSha256 -Value $record.inputIdentity.inventory) -cne [string]$record.inputIdentity.fingerprint -or
                        ($continued -and -not (Test-RecordedWorkflowContinuation -Record $record.continuation -Commit $Commit -Tree $Tree))) {
                        throw "DEVELOP_PROOF_ROUTE_INPUTS_CHANGED: '$journey' inputs or continuation no longer validate."
                    }
                }
                $routeValid = Test-DevelopE2ERouteReport -Path $journeyPath -Journey $journey -Tree ([string]$record.evidenceTree) -IdentitySha256 $routeIdentitySha256 -StandStateSha256 $ExpectedStandStateSha256
                if (-not $routeValid) {
                    throw "DEVELOP_PROOF_ROUTE_INVALID: '$journey' report '$journeyPath' does not confirm the journey and current stand state '$ExpectedStandStateSha256' (saved '$([string]$routeReport.standStateSha256)')."
                }
                $routeInputs = if ($record.PSObject.Properties['inputIdentity']) { $record.inputIdentity } else { $null }
                if (Test-DevelopE2ENewerJourneyFailure -RepositoryRoot $repoRoot -Report $routeReport -CurrentCommit $Commit -CurrentTree $Tree -InputIdentity $routeInputs) { throw "DEVELOP_PROOF_ROUTE_FAILED_LATER: '$journey' has a newer applicable failure." }
            }
        } elseif ($ExpectedIdentitySha256 -or $StoredProofOnly) { throw 'DEVELOP_PROOF_INVALID: the record lacks route-aware runtime proof.' }
        return [pscustomobject]@{ qualification = $qualification; reuseKind = $reuseKind; continuation = $continuation }
    } catch {
        if ($RejectionReason) {
            $message = $_.Exception.Message
            $RejectionReason.Value = if ($message -cmatch '^DEVELOP_PROOF_[A-Z_]+:') { $message } else {
                "DEVELOP_PROOF_INVALID: could not read or validate '$developQualificationFullPath' ($($_.Exception.GetType().Name))."
            }
        }
        return $null
    }
}

function Update-DevelopQualificationFullBinding {
    param([string]$Commit, [string]$Tree, [object]$PreviousFullProof, [string]$ExpectedIdentitySha256, [string]$ExpectedStandStateSha256)
    $arguments = @{Commit=$Commit;Tree=$Tree;ExpectedIdentitySha256=$ExpectedIdentitySha256;ExpectedStandStateSha256=$ExpectedStandStateSha256}
    $validated = Test-DevelopQualification @arguments -FullProof $PreviousFullProof
    if (-not $validated) { throw 'Develop evidence changed during static requalification. Run Develop before Release.' }
    $validated.qualification.fullQualificationSha256 = (Get-FileHash -LiteralPath $qualificationFullPath -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($developQualificationFullPath, (($validated.qualification | ConvertTo-Json -Depth 20) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    $current = Test-DevelopQualification @arguments
    if (-not $current) { throw 'Develop evidence could not be bound to the freshly passed Full result.' }
    return $current
}

function Write-DevelopContinuationQualification {
    param([string]$Commit, [string]$Tree, [object]$SourceProof, [object]$ContinuationProof)

    $source = $SourceProof.qualification
    $qualification = [ordered]@{
        schemaVersion = $(if ([int]$source.schemaVersion -ge 3) { [int]$source.schemaVersion } else { 2 })
        kind = "itl-workflow-develop-qualification"
        status = "passed"
        reusable = $true
        repository = [ordered]@{
            commit = $Commit
            tree = $Tree
            evidenceCommit = [string]$source.repository.evidenceCommit
            evidenceTree = [string]$source.repository.tree
            worktreeClean = $true
            reuseKind = "targeted-continuation"
        }
        fullQualificationSha256 = (Get-FileHash -LiteralPath $qualificationFullPath -Algorithm SHA256).Hash.ToLowerInvariant()
        e2e = $source.e2e
        continuation = [ordered]@{
            qualifiedCommit = [string]$ContinuationProof.qualifiedCommit
            paths = @($ContinuationProof.paths)
            scopes = @($ContinuationProof.scopes)
            targetedRunPath = [string]$ContinuationProof.targetedRunPath
            targetedRunSha256 = [string]$ContinuationProof.targetedRunSha256
            targetedFinishedAt = [string]$ContinuationProof.targetedFinishedAt
        }
        finishedAt = [DateTime]::UtcNow.ToString("o")
    }
    if ([int]$source.schemaVersion -ge 3) {
        $qualification["identitySha256"] = [string]$source.identitySha256
        $qualification["journeys"] = $source.journeys
        if ([int]$source.schemaVersion -eq 4) { $qualification["plan"] = $source.plan }
    }
    [IO.File]::WriteAllText($developQualificationFullPath, (($qualification | ConvertTo-Json -Depth 20) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    return $qualification
}

function Get-DevelopE2EIdentitySha256 {
    param([object]$ReleaseContext, [object]$ForkIdentity, [string]$ProjectRoot, [string]$AgentTarget = "")

    $root = [IO.Path]::GetFullPath($ProjectRoot)
    $projectConfig = Join-Path $root ".agent-1c\project.json"
    $standConfig = Join-Path $root ".agent-1c\release-e2e.json"
    $devEnv = Join-Path $root ".dev.env"
    $identity = [ordered]@{
        schemaVersion = 1
        fork = [ordered]@{ commit = [string]$ForkIdentity.commit; tree = [string]$ForkIdentity.tree; tag = [string]$ForkIdentity.tag }
        vanessaAutomationSha256 = [string]$ReleaseContext.artifacts.vanessaAutomation.sha256
        managedPackageSha256 = [string]$ReleaseContext.managedPackage.sha256
        projectRoot = $root.ToLowerInvariant()
        clientSelection = Get-SourceE2EClientIdentity -ProjectRoot $root -AgentTarget $AgentTarget
        projectConfigSha256 = $(if (Test-Path -LiteralPath $projectConfig -PathType Leaf) { (Get-FileHash -LiteralPath $projectConfig -Algorithm SHA256).Hash.ToLowerInvariant() } else { "" })
        standConfigSha256 = $(if (Test-Path -LiteralPath $standConfig -PathType Leaf) { (Get-FileHash -LiteralPath $standConfig -Algorithm SHA256).Hash.ToLowerInvariant() } else { "" })
        devEnvSha256 = $(if (Test-Path -LiteralPath $devEnv -PathType Leaf) { Get-DeliveryStableDotEnvSha256 -Path $devEnv } else { "" })
        powershellVersion = [string]$PSVersionTable.PSVersion
        powershellEdition = [string]$PSVersionTable.PSEdition
    }
    if (Test-Path -LiteralPath $standConfig -PathType Leaf) {
        $config = Get-Content -LiteralPath $standConfig -Raw -Encoding UTF8 | ConvertFrom-Json
        $positiveRoot = Get-DevelopPositiveStandRoot -ProjectRoot $root -Config $config
        if ($positiveRoot) {
            $identity['positiveStandIdentitySha256'] = Get-DevelopE2EIdentitySha256 -ReleaseContext $ReleaseContext `
                -ForkIdentity $ForkIdentity -ProjectRoot $positiveRoot -AgentTarget $AgentTarget
        }
    }
    return Get-DevelopE2ECanonicalJsonSha256 -Value $identity
}

function Test-PublishedDevelopQualification {
    $commit = (Invoke-RepositoryGit -RepositoryRoot $repoRoot -Arguments @('rev-parse','HEAD')).stdout.Trim()
    $tree = (Invoke-RepositoryGit -RepositoryRoot $repoRoot -Arguments @('rev-parse','HEAD^{tree}')).stdout.Trim()
    $context = Get-Content -LiteralPath $PublishedDevelopReuseContextPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$context.kind -cne 'itl-release-context' -or [string]$context.status -cne 'passed' -or
        [string]$context.mode -cne 'Release' -or [string]$context.repository.commit -cne $commit -or
        [string]$context.repository.tree -cne $tree -or -not [bool]$context.repository.worktreeClean -or
        [string]$context.repository.root -ine $repoRoot -or [string]$context.stand.projectRoot -ine $E2EProjectRoot -or
        @(Get-RepositoryGitPathList -RepositoryRoot $repoRoot -Arguments @('status','--porcelain','-z')).Count) { return $false }

    # The fingerprints bind the descriptors. Validate the Develop payload at
    # admission as well, so a changed capsule cannot grant reuse.
    $standConfig = Get-Content -LiteralPath (Join-Path $E2EProjectRoot '.agent-1c/release-e2e.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $positiveRoot = Get-DevelopPositiveStandRoot -ProjectRoot $E2EProjectRoot -Config $standConfig
    $developCapsule = $standConfig.qualificationFixtures.Develop
    [void](Read-QualificationFixtureCapsule -ManifestPath ([string]$developCapsule.path) -Sha256 ([string]$developCapsule.sha256))
    if ($positiveRoot) {
        $positiveConfig = Get-Content -LiteralPath (Join-Path $positiveRoot '.agent-1c/release-e2e.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $positiveCapsule = $positiveConfig.qualificationFixtures.Develop
        [void](Read-QualificationFixtureCapsule -ManifestPath ([string]$positiveCapsule.path) -Sha256 ([string]$positiveCapsule.sha256))
    }

    $resolvedAiRulesSource = $AiRulesSource
    $aiRulesRelease = Get-LocalForkRelease -SourceRoot $resolvedAiRulesSource
    $script:sourceE2EArtifactBinding = Find-SourceE2EArtifactBinding -RepositoryRoot $repoRoot
    if (-not $script:sourceE2EArtifactBinding) { return $false }
    New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null
    $full = Test-WorkflowQualification -Path $qualificationFullPath -Commit $commit -Tree $tree -ForkIdentity $aiRulesRelease
    if (-not $full -or -not $full.canReusePester -or $full.reuseKind -cne 'exact-commit') { return $false }
    $identity = Get-DevelopE2EIdentitySha256 -ReleaseContext $context -ForkIdentity $aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
    $standState = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
    $develop = Test-DevelopQualification -Commit $commit -Tree $tree -FullProof $full -ExpectedIdentitySha256 $identity -ExpectedStandStateSha256 $standState
    if (-not $develop -or $develop.reuseKind -cne 'exact-commit' -or [int]$develop.qualification.schemaVersion -ne 4) { return $false }
    $covered = @($develop.qualification.journeys.PSObject.Properties.Name)
    $required = @($PublishedDevelopRequiredJourneys -split ',' | Where-Object { $_ })
    return (@($required | Where-Object { $_ -cnotin $covered }).Count -eq 0)
}

# This admission probe writes neither a gate summary nor a qualification.
if ($PublishedDevelopReuseContextPath) {
    if ($Mode -cne 'Develop' -or $Offline -or -not $E2EProjectRoot -or -not $AiRulesSource) {
        throw 'Published Develop proof validation requires the current stand and controlled fork.'
    }
    . (Join-Path $PSScriptRoot 'source-proof-json.ps1')
    . (Join-Path $PSScriptRoot 'lifecycle-qualification-fixture.ps1')
    . (Join-Path $PSScriptRoot 'source-e2e-artifact-discovery.ps1')
    if (Test-PublishedDevelopQualification) { Write-Output 'ITL_PUBLISHED_DEVELOP_REUSABLE' }
    return
}

New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null
Push-Location $repoRoot
try {
    $commit = (& git rev-parse HEAD).Trim()
    $tree = (& git rev-parse 'HEAD^{tree}').Trim()
    $worktreeCleanAtStart = @(& git status --porcelain).Count -eq 0
    $resolvedAiRulesSource = $(if ($effectiveMode -in @("Full", "Develop", "Release")) { Resolve-AiRulesSource } else { "" })
    $sourceIsLocal = $resolvedAiRulesSource -and (Test-Path -LiteralPath $resolvedAiRulesSource -PathType Container)
    $developNeedsStand = $false
    if ($effectiveMode -eq 'Develop') {
        if (-not $BaseRef) { throw "Develop E2E requires BaseRef so live journey ownership cannot be inferred from an unbounded candidate." }
        $script:developPlan = Resolve-DevelopE2EJourneyPlan -RepositoryRoot $repoRoot -BaseRef $BaseRef -Catalog $qualityCatalog
        # With a supplied stand retain the existing route-continuation proof
        # needed by a following Release. A stand-free static support candidate
        # cannot create or replace that live qualification.
        $developNeedsStand = @($developPlan.journeys).Count -gt 0 -or -not [string]::IsNullOrWhiteSpace($E2EProjectRoot)
    }

    if ($effectiveMode -in @("Develop", "Release")) {
        if (($effectiveMode -eq 'Release' -or $developNeedsStand) -and [string]::IsNullOrWhiteSpace($E2EProjectRoot)) { throw "$effectiveMode mode requires -E2EProjectRoot for the dedicated stand." }
        if (-not $worktreeCleanAtStart) { throw "$effectiveMode requires a clean candidate worktree." }
    }
    if ($effectiveMode -eq "Release") {
        if ($Offline) { throw "Release mode cannot run with -Offline." }
        if (-not $sourceIsLocal) { throw "Release requires -AiRulesSource (or ITL_AI_RULES_SOURCE_PATH) pointing to a local controlled fork checkout." }
    }
    if ($sourceIsLocal) {
        try { $aiRulesRelease = Get-LocalForkRelease -SourceRoot ([System.IO.Path]::GetFullPath($resolvedAiRulesSource)) } catch { if ($effectiveMode -eq "Release") { throw } }
    }
    $trackedBefore = @(& git status --porcelain --untracked-files=no)
    Invoke-GateStage -Name "git-diff-check" -Reason "always-run preflight" -Body {
        & git diff --check HEAD -- .
        if ($LASTEXITCODE -ne 0) { throw "git diff --check failed." }
    } | Out-Null

    if ($effectiveMode -eq "Targeted") {
        $encodingPath = Join-Path $outputRoot "powershell-encoding.json"
        Invoke-GateStage -Name "powershell-encoding" -Reason "register-time Windows PowerShell 5.1 encoding preflight" -Detail $encodingPath -Body {
            $encodingArguments = @("-RepositoryRoot", $repoRoot, "-OutputPath", $encodingPath)
            if ($BaseRef) { $encodingArguments += @("-BaseRef", $BaseRef) }
            Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot "scripts\test-powershell-encoding.ps1") -Arguments $encodingArguments -TimeoutSeconds 120 -NoProgressSeconds 90 -LogName "powershell-encoding"
            $encoding = Get-Content -LiteralPath $encodingPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$encoding.status -ne "passed") { throw "PowerShell encoding preflight reports '$([string]$encoding.status)'." }
        } | Out-Null
        # A changed on-demand MCP build input must be repinned in the lock before
        # Pester; unrelated changes skip the build (see ondemand-mcp-lock.ps1).
        $onDemandLockPath = Join-Path $outputRoot "ondemand-mcp-lock.json"
        Invoke-GateStage -Name "ondemand-mcp-lock" -Reason "register-time locked on-demand MCP build identity" -Detail $onDemandLockPath -Body {
            $lockArguments = @("-Action", "Verify", "-RepositoryRoot", $repoRoot, "-OutputPath", $onDemandLockPath)
            if ($BaseRef) { $lockArguments += @("-BaseRef", $BaseRef) }
            Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot "scripts\ondemand-mcp-lock.ps1") -Arguments $lockArguments -TimeoutSeconds 600 -NoProgressSeconds 300 -LogName "ondemand-mcp-lock"
            $onDemandLock = Get-Content -LiteralPath $onDemandLockPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$onDemandLock.status -eq "failed") { throw [string]$onDemandLock.reason }
        } | Out-Null
    }

    if ($effectiveMode -eq 'Release') {
        Invoke-GateStage -Name 'release-stored-qualification' -Reason 'reject unusable stored Develop proof before fixture preparation' -Body {
            $reason = ''
            if (-not (Test-DevelopQualification -Commit $commit -Tree $tree -StoredProofOnly -RejectionReason ([ref]$reason))) {
                throw "$reason Restore the exact candidate's evidence or run Develop before retrying Release."
            }
        } | Out-Null
    }

    $releaseFixtureRoot = $E2EProjectRoot
    if ($effectiveMode -in @('Develop','Release')) {
        $fixturePlan = if ($effectiveMode -eq 'Develop') { $developPlan } else { $null }
        if ($effectiveMode -eq 'Release' -or @($fixturePlan.journeys).Count -gt 0) {
            Invoke-GateStage -Name 'qualification-fixture-inputs' -Reason 'capture immutable phase baselines once through the installed snapshot owner' -Body {
                $fixtureScript = Join-Path $repoRoot 'scripts/source-e2e-fixture.ps1'
                # Develop captures both descriptors before establishing its identity.
                # In Release, Prepare already validates the Release capsule and the live seed.
                $arguments = @('-Action','Capture','-ProjectRoot',$E2EProjectRoot,'-AgentTarget',$AgentTarget)
                $developCapsule = Join-Path $outputRoot 'fixture-develop-capsule.json'
                if ($effectiveMode -eq 'Release') {
                    $arguments += @('-Phase','Develop','-OutputPath',$developCapsule)
                    Invoke-PowerShellChild -ScriptPath $fixtureScript -Arguments $arguments -TimeoutSeconds 7800 -NoProgressSeconds 900 -LogName 'fixture-capture-develop'
                } else {
                    $arguments += @('-Phase','Release','-OutputPath',(Join-Path $outputRoot 'fixture-release-capsule.json'),'-NextPhaseOutputPath',$developCapsule)
                    Invoke-PowerShellChild -ScriptPath $fixtureScript -Arguments $arguments -TimeoutSeconds 15600 -NoProgressSeconds 900 -LogName 'fixture-capture-baselines'
                }
                $config = Get-Content -LiteralPath (Join-Path $E2EProjectRoot '.agent-1c/release-e2e.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                $positiveRoot = Get-DevelopPositiveStandRoot -ProjectRoot $E2EProjectRoot -Config $config
                if ($positiveRoot) {
                    Invoke-PowerShellChild -ScriptPath $fixtureScript -Arguments @('-Action','Capture','-Phase','Develop','-ProjectRoot',$positiveRoot,
                        '-AgentTarget',$AgentTarget,'-OutputPath',(Join-Path $outputRoot 'fixture-positive-capsule.json')) -TimeoutSeconds 7800 -NoProgressSeconds 900 -LogName 'fixture-capture-positive'
                }
            } | Out-Null
        }
        if ($effectiveMode -eq 'Release') {
            Invoke-GateStage -Name 'qualification-fixture-candidate' -Reason 'prepare the exact installed candidate before Release readiness' -Body {
                Invoke-ReleaseFixtureCandidatePreparation
            } | Out-Null
            Set-StageMetrics -Name 'qualification-fixture-candidate' -Metrics ([ordered]@{
                fixtureExecution = [string]$script:releaseFixturePreparation.execution
            })
        }
    }

    if ($effectiveMode -in @("Full", "Develop", "Release")) {
        $releaseContextPath = Join-Path $outputRoot "release-context.json"
        $readinessScript = Join-Path $repoRoot "scripts\test-release-readiness.ps1"
        Invoke-GateStage -Name "release-readiness" -Reason "aggregate dependency, candidate, encoding, and stand preflight" -Detail $releaseContextPath -Body {
            $readinessMode = if ($effectiveMode -eq 'Develop' -and -not $developNeedsStand) { 'Full' } else { $effectiveMode }
            $readinessArguments = @("-Mode", $readinessMode, "-RepositoryRoot", $repoRoot, "-OutputPath", $releaseContextPath)
            if ($BaseRef) { $readinessArguments += @('-BaseRef', $BaseRef) }
            if ($Offline) { $readinessArguments += "-Offline" }
            $readinessRulesSource = if ($aiRulesRelease -and [string]$aiRulesRelease.sourceRoot) { [string]$aiRulesRelease.sourceRoot } elseif ($sourceIsLocal) { [System.IO.Path]::GetFullPath($resolvedAiRulesSource) } else { "" }
            if ($readinessRulesSource) { $readinessArguments += @("-AiRulesSource", $readinessRulesSource) }
            if ($effectiveMode -eq 'Release' -or $developNeedsStand) { $readinessArguments += @("-E2EProjectRoot", ([System.IO.Path]::GetFullPath($releaseFixtureRoot))) }
            if ($AgentTarget) { $readinessArguments += @('-AgentTarget', $AgentTarget) }
            if ($effectiveMode -eq "Release") { $readinessArguments += @("-ResumeMode", $ReleaseResumeMode) }
            Invoke-PowerShellChild -ScriptPath $readinessScript -Arguments $readinessArguments -TimeoutSeconds 300 -LogName "release-readiness"
            if (-not (Test-Path -LiteralPath $releaseContextPath -PathType Leaf)) { throw "Release readiness context was not created." }
            $script:releaseContext = Get-Content -LiteralPath $releaseContextPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$script:releaseContext.status -ne "passed") { throw "Release readiness context reports '$([string]$script:releaseContext.status)'." }
            $archivePath = [string]$script:releaseContext.artifacts.vanessaAutomation.path
            if (-not $archivePath) { throw "Release readiness did not resolve the Vanessa Automation archive." }
            $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE = $archivePath
            if ($effectiveMode -eq 'Release' -or $developNeedsStand) {
                $script:sourceE2EArtifactBinding = Resolve-SourceE2EArtifactBinding -RepositoryRoot $repoRoot -ArchivePath $archivePath -Offline:$Offline
                $script:sourceE2EArtifactBindingPath = Join-Path $outputRoot 'source-e2e-artifacts.json'
                [IO.File]::WriteAllText($script:sourceE2EArtifactBindingPath, ($script:sourceE2EArtifactBinding | ConvertTo-Json -Depth 5), $utf8NoBom)
            }
        } | Out-Null
    }

    if ($effectiveMode -eq "Release") {
        $releaseFullProof = Test-WorkflowQualification -Path $qualificationFullPath -Commit $commit -Tree $tree -ForkIdentity $aiRulesRelease
        if (-not $releaseFullProof) { throw "Release requires passed Full evidence or an exact Targeted continuation for the candidate tree." }
    }

    if ($effectiveMode -eq "Develop") {
        if (-not $BaseRef) { throw "Develop E2E requires BaseRef so live journey ownership cannot be inferred from an unbounded candidate." }
        $script:developScript = Join-Path $repoRoot "scripts\invoke-develop-e2e.ps1"
        $script:developRulesSource = $(if ($aiRulesRelease -and [string]$aiRulesRelease.sourceRoot) { [string]$aiRulesRelease.sourceRoot } else { $resolvedAiRulesSource })
        if (-not $developRulesSource) { throw "Develop E2E requires a local exact controlled-fork checkout." }
        $script:developQualificationRoot = Split-Path -Parent $developQualificationFullPath
        New-Item -ItemType Directory -Force -Path $developQualificationRoot | Out-Null
        $earlyPlan = [pscustomobject][ordered]@{
            schemaVersion = 1; kind = "itl-develop-e2e-journey-plan"; reason = [string]$developPlan.reason
            scenarios = $(if($developPlan.PSObject.Properties['scenarios']){$developPlan.scenarios}else{[pscustomobject]@{}})
            paths = @($developPlan.paths); contracts = @($developPlan.contracts); journeys = @($developPlan.journeys)
            unknownPaths = @($developPlan.unknownPaths); matchedFullPaths = @($developPlan.matchedFullPaths)
        }
        $plannedEarlyJourneys = @($developPlan.journeys | ForEach-Object { [string]$_ })
        $allDevelopJourneys = @($qualityCatalog.developJourneys.names | ForEach-Object { [string]$_ })
        $canRunFailFast = @($allDevelopJourneys | Where-Object { $_ -notin $plannedEarlyJourneys }).Count -eq 0
        foreach ($journey in @($qualityCatalog.developJourneys.failFastOrder | ForEach-Object { [string]$_ })) {
            if (-not $canRunFailFast) { continue }
            if ($journey -notin @($developPlan.journeys | ForEach-Object { [string]$_ })) { continue }
            [void](Ensure-DevelopE2ERoute -Journey $journey -Plan $earlyPlan -Reason "owner-selected fail-fast $journey journey before complete Pester" -DeferForStatic)
        }
        if ($developNeedsStand -and $qualityCatalog.developJourneys.PSObject.Properties['scenarios']) {
            Start-DevelopJourneyPreruns -Journeys $plannedEarlyJourneys
            $prerunCapabilities = @($PrerunReleaseCapabilities -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
            if ($prerunCapabilities.Count -gt 0) { Start-ReleaseStagePrerun -Capabilities $prerunCapabilities }
        }
    }

    $releaseDevelopIdentitySha256 = ""
    $releaseDevelopStandStateSha256 = ""
    if ($effectiveMode -eq "Release") {
        $releaseDevelopIdentitySha256 = Get-DevelopE2EIdentitySha256 -ReleaseContext $releaseContext -ForkIdentity $aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
        $releaseDevelopStandStateSha256 = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
        $developProofRejection = ''
        $releaseDevelopProof = Test-DevelopQualification -Commit $commit -Tree $tree -FullProof $releaseFullProof -ExpectedIdentitySha256 $releaseDevelopIdentitySha256 -ExpectedStandStateSha256 $releaseDevelopStandStateSha256 -RejectionReason ([ref]$developProofRejection)
        if (-not $releaseDevelopProof) { throw "$developProofRejection Run Develop for the current stand before retrying Release." }
    }

    $reuseQualification = $false
    if ($effectiveMode -in @("Full", "Develop", "Release") -and $aiRulesRelease) {
        $qualificationMatch = if ($effectiveMode -eq "Develop") {
            Get-DevelopStaticQualificationCacheMatch `
                -RepositoryRoot $repoRoot `
                -QualificationRoot (Split-Path -Parent $qualificationFullPath) `
                -Tree $tree `
                -Validate {
                    param([bool]$AllowIndependentExactTree)
                    Test-WorkflowQualification -Path $qualificationFullPath -Commit $commit -Tree $tree -ForkIdentity $aiRulesRelease -AllowIndependentExactTree:$AllowIndependentExactTree
                }
        } else {
            Test-WorkflowQualification -Path $qualificationFullPath -Commit $commit -Tree $tree -ForkIdentity $aiRulesRelease
        }
        if ($qualificationMatch -and $qualificationMatch.canReusePester) {
            $reuseQualification = $true
            $existingQualification = $qualificationMatch.qualification
            $qualificationReuseKind = [string]$qualificationMatch.reuseKind
            $continuationProof = $qualificationMatch.continuation
            $qualifiedResult = $existingQualification.result
            $pesterVersion = [string]$existingQualification.environment.pesterVersion
        }
    }

    $forkReadyForParallel = -not $sourceIsLocal
    if ($sourceIsLocal -and $aiRulesRelease) {
        $preflightForkQualificationPath = Join-Path ([string]$aiRulesRelease.sourceRoot) "build\test-results\qualification\full.json"
        $forkReadyForParallel = Test-ForkQualification -SourceRoot ([string]$aiRulesRelease.sourceRoot) -Path $preflightForkQualificationPath -Identity $aiRulesRelease
    }
    if ($effectiveMode -in @("Full", "Develop", "Release") -and -not $reuseQualification -and -not ($Offline -and -not $sourceIsLocal) -and $forkReadyForParallel) {
        $compatibilityPath = Join-Path $repoRoot "scripts\test-ai-rules-compatibility.ps1"
        $compatibilitySource = $(if ($aiRulesRelease -and [string]$aiRulesRelease.sourceRoot) { [string]$aiRulesRelease.sourceRoot } else { $resolvedAiRulesSource })
        $parallelCompatibility = Start-PowerShellChildProcess -ScriptPath $compatibilityPath -Arguments @("-AiRulesSource", $compatibilitySource, '-E2EProjectRoot', $E2EProjectRoot, '-AgentTarget', $AgentTarget, '-FreshProjectsRoot', $FreshProjectsRoot, '-TransitionProofPath', (Join-Path (Split-Path -Parent $qualificationFullPath) 'fork-transitions.json')) -LogName "ai-rules-compatibility"
    }

    if ($reuseQualification) {
        $pesterReuseReason = switch ($qualificationReuseKind) {
            "ancestor-same-tree" { "ancestor same-tree Full qualification" }
            "targeted-continuation" { "ancestor Full qualification plus exact Targeted continuation" }
            default { "exact clean Full qualification" }
        }
        Add-ReusedStage -Name "pester" -Reason $pesterReuseReason -Detail $qualificationFullPath
    } else {
        Invoke-GateStage -Name "pester" -Reason $(if ($effectiveMode -in @("Targeted", "Smoke")) { "$effectiveMode owner inventory" } else { "complete workflow inventory" }) -Body {
          try {
            # A complete inventory must not skip Core-host cases; stop before
            # the long run instead of after it.
            if ($effectiveMode -notin @("Targeted", "Smoke")) { [void](Resolve-WorkflowGatePwsh -RepositoryRoot $repoRoot -Required) }
            if ($effectiveMode -in @("Targeted", "Smoke")) {
                $selectionPath = Join-Path $outputRoot "test-selection.json"
                if ($effectiveMode -eq "Targeted") {
                    $selector = Join-Path $repoRoot "scripts\resolve-targeted-tests.ps1"
                    $selectorArguments = @("-RepositoryRoot", $repoRoot, "-OutputPath", $selectionPath)
                    if ($BaseRef) { $selectorArguments += @("-BaseRef", $BaseRef) }
                    foreach ($path in @($ChangedPath | Where-Object { $_ })) { $selectorArguments += @("-ChangedPath", [string]$path) }
                    if ($CoverageContract.Count -gt 0) { $selectorArguments += @("-CoverageContract", ($CoverageContract -join ",")) }
                    Invoke-PowerShellChild -ScriptPath $selector -Arguments $selectorArguments -TimeoutSeconds 30 -NoProgressSeconds 20 -LogName "targeted-selector"
                } else {
                    $catalog = Get-Content -LiteralPath (Join-Path $repoRoot "tests\quality-contracts.json") -Raw -Encoding UTF8 | ConvertFrom-Json
                    $selection = [ordered]@{ schemaVersion = 1; paths = @("<smoke>"); contracts = @(); tests = @($catalog.smokeTests) }
                    [System.IO.File]::WriteAllText($selectionPath, (($selection | ConvertTo-Json -Depth 6) + [Environment]::NewLine), [System.Text.UTF8Encoding]::new($false))
                }
                $selection = Get-Content -LiteralPath $selectionPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($effectiveMode -eq "Targeted") {
                    $shardRunner = Join-Path $repoRoot "scripts\invoke-pester-shards.ps1"
                    $shardArguments = @(Get-PesterShardRunnerArguments -ShardOutputRoot $outputRoot -ShardJunitPath $junitPath -ShardSelectionPath $selectionPath)
                    Invoke-PowerShellChild -ScriptPath $shardRunner -Arguments $shardArguments -TimeoutSeconds $modeHardBudgetSeconds -NoProgressSeconds 300 -ProgressPaths (Join-Path $outputRoot "pester-shards") -LogName "pester-selection-shards"
                    $selectionResult = Get-Content -LiteralPath (Join-Path $outputRoot "pester-shards\summary.json") -Raw -Encoding UTF8 | ConvertFrom-Json
                    $script:pesterShardSummary = $selectionResult
                } else {
                    $planPath = Join-Path $outputRoot "pester-selection-plan.json"; $resultPath = Join-Path $outputRoot "pester-selection-result.json"
                    $plan = [ordered]@{ schemaVersion = 1; worker = 0; paths = @($selection.tests) }
                    [System.IO.File]::WriteAllText($planPath, (($plan | ConvertTo-Json -Depth 6) + [Environment]::NewLine), [System.Text.UTF8Encoding]::new($false))
                    Invoke-PowerShellChild -ScriptPath (Join-Path $repoRoot "scripts\run-pester-shard.ps1") -Arguments @("-PlanPath", $planPath, "-JunitPath", $junitPath, "-ResultPath", $resultPath) -TimeoutSeconds 120 -NoProgressSeconds 90 -LogName "pester-selection"
                    $selectionResult = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
                }
                $script:pesterVersion = [string]$selectionResult.pesterVersion
                $script:pesterResult = [pscustomobject]@{ Result = $(if ([string]$selectionResult.status -eq "passed") { "Passed" } else { "Failed" }); PassedCount = [int]$selectionResult.passed; FailedCount = [int]$selectionResult.failed; SkippedCount = [int]$selectionResult.skipped }
            } else {
                $shardRunner = Join-Path $repoRoot "scripts\invoke-pester-shards.ps1"
                $shardArguments = @(Get-PesterShardRunnerArguments -ShardOutputRoot $outputRoot -ShardJunitPath $junitPath)
                Invoke-PowerShellChild -ScriptPath $shardRunner -Arguments $shardArguments -TimeoutSeconds $pesterHardBudgetSeconds -ProgressPaths (Join-Path $outputRoot "pester-shards") -LogName "pester-shards"
                $shardSummaryPath = Join-Path $outputRoot "pester-shards\summary.json"
                if (-not (Test-Path -LiteralPath $shardSummaryPath -PathType Leaf)) { throw "Pester shard summary was not created." }
                $shardSummary = Get-Content -LiteralPath $shardSummaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $script:pesterShardSummary = $shardSummary
                $script:pesterVersion = [string]$shardSummary.pesterVersion
                $script:pesterResult = [pscustomobject]@{ Result = $(if ([string]$shardSummary.status -eq "passed") { "Passed" } else { "Failed" }); PassedCount = [int]$shardSummary.passed; FailedCount = [int]$shardSummary.failed; SkippedCount = [int]$shardSummary.skipped }
            }
            if ([string]$script:pesterResult.Result -ne "Passed") { throw "Pester did not pass: result=$($script:pesterResult.Result), failed=$($script:pesterResult.FailedCount)." }
          } catch {
            # The shard runner exits non-zero on failed tests; diagnose either way.
            Request-ReleaseStagePrerunStop -Failure $_.Exception.Message
            throw "$($_.Exception.Message)$(Invoke-PesterIsolatedRerun)"
          }
        } | Out-Null
        if ($pesterShardSummary) {
            Set-StageMetrics -Name "pester" -Metrics ([ordered]@{
                executedWorkerCount = [int]$pesterShardSummary.executedWorkerCount
                reusedWorkerCount = [int]$pesterShardSummary.reusedWorkerCount
                fingerprintPlanMs = [int64]$pesterShardSummary.fingerprintPlanMs
                cacheLookupMs = [int64]$pesterShardSummary.cacheLookupMs
                workerSpanMs = [int64]$pesterShardSummary.workerSpanMs
                identityInventoryMs = [int64]$pesterShardSummary.identityInventoryMs
                runtimeProbeMs = [int64]$pesterShardSummary.runtimeProbeMs
                runtimeIdentityStatus = [string]$pesterShardSummary.runtimeIdentityStatus
                legacyDigestCount = [int]$pesterShardSummary.legacyDigestCount
            })
        }
    }

    if ($effectiveMode -in @("Full", "Develop", "Release")) {
        $helperPath = Join-Path $repoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"
        Invoke-GateStage -Name "helper-help" -Reason "always-run helper parse preflight" -Body {
            Invoke-PowerShellChild -ScriptPath $helperPath -Arguments @("-Action", "help") -TimeoutSeconds 60 -LogName "helper-help"
        } | Out-Null

        if ($Offline -and -not $sourceIsLocal) {
            Add-SkippedStage -Name "fork-check" -Reason "Offline mode and no local fork"
            Add-SkippedStage -Name "ai-rules-compatibility" -Reason "Offline mode and no local aiRules source"
        } elseif ($reuseQualification) {
            Add-ReusedStage -Name "fork-check" -Reason "exact workflow Full qualification" -Detail ([string]$aiRulesRelease.commit)
            Add-ReusedStage -Name "ai-rules-compatibility" -Reason "exact workflow Full qualification" -Detail $qualificationFullPath
        } else {
            if ($sourceIsLocal) {
                if (-not $aiRulesRelease) { $aiRulesRelease = Get-LocalForkRelease -SourceRoot ([System.IO.Path]::GetFullPath($resolvedAiRulesSource)) }
                $forkSourceRoot = [string]$aiRulesRelease.sourceRoot
                $forkQualificationPath = Join-Path $forkSourceRoot "build\test-results\qualification\full.json"
                if (Test-ForkQualification -SourceRoot $forkSourceRoot -Path $forkQualificationPath -Identity $aiRulesRelease) {
                    Add-ReusedStage -Name "fork-check" -Reason "exact clean fork Full qualification" -Detail $forkQualificationPath
                } else {
                    $forkGate = Join-Path $forkSourceRoot "scripts\check.ps1"
                    Invoke-GateStage -Name "fork-check" -Reason "missing, corrupt, or stale fork qualification" -Detail $forkSourceRoot -Body {
                        Invoke-PowerShellChild -ScriptPath $forkGate -Arguments @("-Mode", "Full", "-QualificationPath", $forkQualificationPath) -TimeoutSeconds 600 -LogName "fork-check"
                    } | Out-Null
                    if (-not (Test-ForkQualification -SourceRoot $forkSourceRoot -Path $forkQualificationPath -Identity $aiRulesRelease)) { throw "Fork Full did not produce an exact reusable qualification." }
                }
                $forkQualificationSha256 = (Get-FileHash -LiteralPath $forkQualificationPath -Algorithm SHA256).Hash.ToLowerInvariant()
            } else {
                Add-SkippedStage -Name "fork-check" -Reason "remote aiRules source has no reusable local qualification"
            }
            if ($parallelCompatibility) {
                Complete-ParallelGateStage -Name "ai-rules-compatibility" -Reason "workflow-to-fork integration boundary" -Detail $resolvedAiRulesSource -Child $parallelCompatibility -TimeoutSeconds 600
                $parallelCompatibility = $null
            } else {
                $compatibilityPath = Join-Path $repoRoot "scripts\test-ai-rules-compatibility.ps1"
                Invoke-GateStage -Name "ai-rules-compatibility" -Reason "workflow-to-fork integration boundary" -Detail $resolvedAiRulesSource -Body {
                    $compatibilitySource = $(if ($forkSourceRoot) { $forkSourceRoot } else { $resolvedAiRulesSource })
                    Invoke-PowerShellChild -ScriptPath $compatibilityPath -Arguments @("-AiRulesSource", $compatibilitySource, '-E2EProjectRoot', $E2EProjectRoot, '-AgentTarget', $AgentTarget, '-FreshProjectsRoot', $FreshProjectsRoot, '-TransitionProofPath', (Join-Path (Split-Path -Parent $qualificationFullPath) 'fork-transitions.json')) -TimeoutSeconds 600 -LogName "ai-rules-compatibility"
                } | Out-Null
            }
        }
    }

    if ($effectiveMode -in @("Full", "Develop", "Release")) {
        Invoke-GateStage -Name "static-tracked-state" -Reason "static qualification must preserve tracked state" -Body {
            & git diff --check HEAD -- .
            if ($LASTEXITCODE -ne 0) { throw "git diff --check failed after static qualification." }
            $trackedStatic = @(& git status --porcelain --untracked-files=no)
            if (($trackedBefore -join "`n") -ne ($trackedStatic -join "`n")) { throw "The static gate changed tracked worktree state." }
        } | Out-Null
        $staticResult = if ($pesterResult) {
            [ordered]@{ passed = [int]$pesterResult.PassedCount; failed = [int]$pesterResult.FailedCount; skipped = [int]$pesterResult.SkippedCount }
        } else {
            [ordered]@{ passed = [int]$qualifiedResult.passed; failed = [int]$qualifiedResult.failed; skipped = [int]$qualifiedResult.skipped }
        }
        if ($aiRulesRelease -and $worktreeCleanAtStart) {
            if ($reuseQualification) {
                $evidenceCommit = if ([string]$existingQualification.repository.evidenceCommit) { [string]$existingQualification.repository.evidenceCommit } else { [string]$existingQualification.repository.commit }
                $existingQualification = Write-WorkflowQualification -Commit $commit -Tree $tree -Result $staticResult -EvidenceCommit $evidenceCommit -ReuseKind $qualificationReuseKind -SourceQualification $existingQualification -ContinuationProof $continuationProof
            } else {
                $existingQualification = Write-WorkflowQualification -Commit $commit -Tree $tree -Result $staticResult -EvidenceCommit $commit -ReuseKind "executed" -SourceQualification $null
            }
        }
        if ($effectiveMode -eq "Develop" -and $existingQualification) {
            [void](Save-DevelopStaticQualification -RepositoryRoot $repoRoot -QualificationRoot (Split-Path -Parent $qualificationFullPath) -Tree $tree)
            $script:developCurrentStaticProof = Save-DevelopE2ECurrentStaticProof -QualificationPath $qualificationFullPath -Commit $commit -Tree $tree
        }
    }
    if ($script:stagePreruns.Count -gt 0) { Complete-StagePreruns }

    if ($effectiveMode -eq "Release" -and [string]$releaseDevelopProof.reuseKind -eq "targeted-continuation") {
        [void](Write-DevelopContinuationQualification -Commit $commit -Tree $tree -SourceProof $releaseDevelopProof -ContinuationProof $releaseDevelopProof.continuation)
        $releaseDevelopProof = Test-DevelopQualification -Commit $commit -Tree $tree -ExpectedIdentitySha256 $releaseDevelopIdentitySha256 -ExpectedStandStateSha256 $releaseDevelopStandStateSha256
        if (-not $releaseDevelopProof) { throw "Release continuation did not materialize an exact reusable Develop qualification." }
    } elseif ($effectiveMode -eq 'Release' -and -not $reuseQualification) {
        # Requalifying static inputs does not invent a new E2E success. Recheck
        # the original routes against the current stand and newer failures,
        # then bind that same evidence to the newly passed Full record.
        $releaseDevelopProof = Update-DevelopQualificationFullBinding -Commit $commit -Tree $tree -PreviousFullProof $releaseFullProof -ExpectedIdentitySha256 $releaseDevelopIdentitySha256 -ExpectedStandStateSha256 $releaseDevelopStandStateSha256
    }

    if ($effectiveMode -eq 'Develop' -and -not $developNeedsStand) {
        $developE2EReportPath = Join-Path $outputRoot 'develop-e2e-summary.json'
        $staticCompletion = [ordered]@{ schemaVersion=1; kind='itl-develop-static-completion'; status='passed';
            candidate=[ordered]@{commit=$commit;tree=$tree}; plan=$developPlan; journeys=[ordered]@{} }
        [IO.File]::WriteAllText($developE2EReportPath, ($staticCompletion | ConvertTo-Json -Depth 16), $utf8NoBom)
        [void](Write-DevelopQualification -Commit $commit -Tree $tree -ReportPath $developE2EReportPath -JourneyRecords ([ordered]@{}) -Plan $developPlan -StaticOnly)
    }
    if ($effectiveMode -eq "Develop" -and $developNeedsStand) {
        $developE2EReportPath = Join-Path $outputRoot "develop-e2e-summary.json"
        $developIdentitySha256 = Get-DevelopE2EIdentitySha256 -ReleaseContext $releaseContext -ForkIdentity $aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
        $developStandStateSha256 = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
        $developFullProof = if ($existingQualification) { [pscustomobject]@{ qualification = $existingQualification } } else { $null }
        $exactDevelopProof = Test-DevelopQualification -Commit $commit -Tree $tree -FullProof $developFullProof -ExpectedIdentitySha256 $developIdentitySha256 -ExpectedStandStateSha256 $developStandStateSha256
        if ($exactDevelopProof -and [string]$exactDevelopProof.reuseKind -in @("exact-commit", "ancestor-same-tree")) {
            Add-ReusedStage -Name "develop-e2e" -Reason "exact route-aware Develop qualification" -Detail $developQualificationFullPath
        } else {
        $qualificationRoot = $developQualificationRoot
        New-Item -ItemType Directory -Force -Path $qualificationRoot | Out-Null
        $routeRecords = [ordered]@{}
        $script:developAncestorRoutes = @{}
        $plannedJourneys = @($developPlan.journeys | ForEach-Object { [string]$_ })
        $allJourneys = @("upgrade", "fresh")
        $baseCommit = (& git rev-parse $BaseRef).Trim()
        $baseTree = (& git rev-parse "$BaseRef^{tree}").Trim()
        if ($LASTEXITCODE -ne 0 -or $baseCommit -notmatch '^[a-f0-9]{40}$' -or $baseTree -notmatch '^[a-f0-9]{40}$') { throw "Develop E2E cannot resolve BaseRef identity: $BaseRef" }
        $baseline = $null
        if (Test-Path -LiteralPath $developQualificationFullPath -PathType Leaf) {
            try { $baseline = Get-Content -LiteralPath $developQualificationFullPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $baseline = $null }
        }
        $baselineRepositoryMatches = $null -ne $baseline -and (([string]$baseline.repository.commit -eq $baseCommit -and [string]$baseline.repository.tree -eq $baseTree) -or
            ([string]$baseline.repository.commit -eq $commit -and [string]$baseline.repository.tree -eq $tree))
        $baselineValid = $null -ne $baseline -and [int]$baseline.schemaVersion -in @(3, 4) -and [string]$baseline.status -eq "passed" -and $baselineRepositoryMatches -and
            [string]$baseline.identitySha256 -match '^[a-f0-9]{64}$' -and $baseline.PSObject.Properties["journeys"]
        if ($baselineValid) {
            foreach ($journey in @($allJourneys | Where-Object { $_ -notin $plannedJourneys })) {
                $property = $baseline.journeys.PSObject.Properties[$journey]
                $record = if ($property) { $property.Value } else { $null }
                if (-not $record -or ([int]$baseline.schemaVersion -eq 4 -and -not $record.PSObject.Properties['execution'])) {
                    $baselineValid = $false
                    break
                }
                $path = if ($record -and [IO.Path]::IsPathRooted([string]$record.path)) { [string]$record.path } elseif ($record) { Join-Path $repoRoot ([string]$record.path).Replace('/', '\') } else { "" }
                $baselineRouteIdentitySha256 = if ($record.PSObject.Properties['execution'] -and [string]$record.execution -eq "continued") { [string]$record.identitySha256 } else { [string]$baseline.identitySha256 }
                if (-not $record -or $baselineRouteIdentitySha256 -notmatch '^[a-f0-9]{64}$' -or
                    -not (Test-DevelopE2ERouteReport -Path $path -Tree ([string]$record.evidenceTree) -Journey $journey -IdentitySha256 $baselineRouteIdentitySha256 -StandStateSha256 $developStandStateSha256) -or
                    (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne ([string]$record.sha256).ToLowerInvariant()) {
                    $baselineValid = $false
                    break
                }
                $routeRecords[$journey] = [ordered]@{
                    path = Get-RelativeRepositoryPath -Path $path -Root $repoRoot
                    sha256 = ([string]$record.sha256).ToLowerInvariant()
                    evidenceCommit = [string]$record.evidenceCommit
                    evidenceTree = [string]$record.evidenceTree
                    identitySha256 = $baselineRouteIdentitySha256
                    standStateSha256 = [string]$record.standStateSha256
                    execution = "continued"
                }
            }
        }
        if (-not $baselineValid -and $plannedJourneys.Count -gt 0 -and $plannedJourneys.Count -lt $allJourneys.Count) {
            if((Get-Variable -Name qualityCatalog -ErrorAction SilentlyContinue) -and $qualityCatalog.developJourneys.PSObject.Properties['scenarios']) {
                foreach($unselected in @($allJourneys | Where-Object {$_ -notin $plannedJourneys})) {
                    $continuationPlan=$developPlan | ConvertTo-Json -Depth 24 | ConvertFrom-Json
                    $continuationPlan.journeys=@($allJourneys)
                    $continuedPath=Invoke-DevelopScenarioJourney -Journey $unselected -Plan $continuationPlan -ReuseOnly
                    $prior=$script:developAncestorRoutes[$unselected]
                    $routeRecords[$unselected]=[ordered]@{path=Get-RelativeRepositoryPath -Path $continuedPath -Root $repoRoot;
                        sha256=(Get-FileHash -LiteralPath $continuedPath -Algorithm SHA256).Hash.ToLowerInvariant();
                        evidenceCommit=$prior.report.repository.commit;evidenceTree=$prior.report.repository.tree;
                        identitySha256=$prior.report.identitySha256;standStateSha256=$developStandStateSha256;
                        execution='continued';inputIdentity=$prior.inputIdentity;continuation=$prior.continuation}
                }
                $baselineValid=$true
            }
            if(-not $baselineValid) {
                throw "DEVELOP_E2E_CONTINUATION_REQUIRED: an unowned journey has no valid prior proof; refusing to widen the routed plan and rerun earlier journeys."
            }
        }
        $effectivePlan = [pscustomobject][ordered]@{
            schemaVersion = 1; kind = "itl-develop-e2e-journey-plan"; reason = [string]$developPlan.reason
            scenarios = $(if($developPlan.PSObject.Properties['scenarios']){$developPlan.scenarios}else{[pscustomobject]@{}})
            paths = @($developPlan.paths); contracts = @($developPlan.contracts); journeys = @($plannedJourneys)
            unknownPaths = @($developPlan.unknownPaths); matchedFullPaths = @($developPlan.matchedFullPaths)
        }
        foreach ($journey in $plannedJourneys) {
            $routePath = Ensure-DevelopE2ERoute -Journey $journey -Plan $effectivePlan -Reason "owner-selected public $journey journey"
            $developIdentitySha256 = Get-DevelopE2EIdentitySha256 -ReleaseContext $releaseContext -ForkIdentity $aiRulesRelease -ProjectRoot $E2EProjectRoot -AgentTarget $AgentTarget
            $developStandStateSha256 = Get-DevelopE2EStandStateSha256 -ProjectRoot $E2EProjectRoot
            $ancestor = if ($script:developAncestorRoutes.ContainsKey($journey)) { $script:developAncestorRoutes[$journey] } else { $null }
            $evidenceTree = if ($ancestor) { [string]$ancestor.report.repository.tree } else { $tree }
            $routeIdentitySha256 = if ($ancestor) { [string]$ancestor.report.identitySha256 } else { $developIdentitySha256 }
            if (-not (Test-DevelopE2ERouteReport -Path $routePath -Tree $evidenceTree -Journey $journey -IdentitySha256 $routeIdentitySha256 -StandStateSha256 $developStandStateSha256)) { throw "Develop E2E $journey route proof is invalid after execution or restore." }
            $routeRecords[$journey] = [ordered]@{ path = Get-RelativeRepositoryPath -Path $routePath -Root $repoRoot; sha256 = (Get-FileHash -LiteralPath $routePath -Algorithm SHA256).Hash.ToLowerInvariant(); evidenceCommit = $(if ($ancestor) { [string]$ancestor.report.repository.commit } else { $commit }); evidenceTree = $evidenceTree; identitySha256 = $developIdentitySha256; standStateSha256 = $developStandStateSha256; execution = $(if ($ancestor) { 'continued' } elseif (@($stages | Where-Object { [string]$_.name -eq "develop-e2e-$journey" -and [string]$_.execution -eq "reused" }).Count -gt 0) { "reused" } else { "executed" }) }
            if ($ancestor) { $routeRecords[$journey]['identitySha256'] = $routeIdentitySha256; $routeRecords[$journey]['inputIdentity'] = $ancestor.inputIdentity; $routeRecords[$journey]['continuation'] = $ancestor.continuation }
            elseif($qualityCatalog.developJourneys.PSObject.Properties['scenarios']) {$routeRecords[$journey]['inputIdentity']=$script:developJourneyInputs[$journey]}
        }
        if ($plannedJourneys.Count -gt 0) {
            foreach ($journey in $allJourneys) { if (-not $routeRecords.Contains($journey)) { throw "Develop E2E has no valid '$journey' journey evidence." } }
        }
        $combined = [ordered]@{ schemaVersion = 2; kind = "itl-develop-e2e-combined"; status = "passed"; candidate = [ordered]@{ commit = $commit; tree = $tree }; identitySha256 = $developIdentitySha256; plan = $effectivePlan; journeys = $routeRecords; finishedAt = [DateTime]::UtcNow.ToString("o") }
        [IO.File]::WriteAllText($developE2EReportPath, (($combined | ConvertTo-Json -Depth 16) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
        [void](Write-DevelopQualification -Commit $commit -Tree $tree -ReportPath $developE2EReportPath -IdentitySha256 $developIdentitySha256 -JourneyRecords $routeRecords -Plan $effectivePlan)
        }
    }

    if ($effectiveMode -eq "Release") {
        Add-ReusedStage -Name "develop-e2e" -Reason "exact or ancestor same-tree Develop qualification" -Detail $developQualificationFullPath
        if ($selectedReleaseCapabilities.Count -eq 0 -or $selectedReleaseCapabilities -contains "ondemand-mcp") {
        Invoke-GateStage -Name "ondemand-mcp-catalogs" -Reason "real backend catalogs are mandatory for the on-demand capability" -Detail "assets/ondemand-mcp/compatibility.json" -Body {
            $compatibilityPath = Join-Path $repoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json"
            $compatibility = Get-Content -LiteralPath $compatibilityPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($family in @("roctup", "vanessa-ui")) {
                $definition = $compatibility.families.$family
                if ([string]$definition.qualification -ne "live-tools-list") {
                    throw "Release requires live-tools-list qualification for $family; actual: '$($definition.qualification)'."
                }
                $catalogPath = Join-Path (Split-Path -Parent $compatibilityPath) ([string]$definition.catalog)
                $catalog = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]$catalog.generatedFrom -ne "mcp-tools-list" -or -not [string]$catalog.capturedAt) {
                    throw "Release catalog for $family was not generated from a captured real tools/list response."
                }
                $actualHash = Get-CanonicalTextSha256 -Path $catalogPath
                if ($actualHash -cne ([string]$definition.catalogSha256).ToLowerInvariant()) {
                    throw "Release catalog SHA256 mismatch for $family."
                }
            }
        }
        }
        $e2eReportPath = Join-Path $outputRoot "release-e2e-summary.json"
        $e2eScript = Join-Path $repoRoot "scripts\invoke-release-e2e.ps1"
        $releaseHelperPath = Join-Path $repoRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"
        Invoke-GateStage -Name "release-e2e" -Reason "always-run release runtime proof" -Detail $e2eReportPath -Body {
            $releaseRulesSource = $(if ($forkSourceRoot) { $forkSourceRoot } elseif ($aiRulesRelease) { [string]$aiRulesRelease.sourceRoot } else { $resolvedAiRulesSource })
            $releaseProgressPaths = @(Get-ReleaseE2EProgressPaths -ProjectRoot $releaseFixtureRoot)
            $releaseE2EArguments = @("-ProjectRoot", ([System.IO.Path]::GetFullPath($releaseFixtureRoot)), "-AiRulesSource", $releaseRulesSource, "-HelperPath", $releaseHelperPath, "-OutputPath", $e2eReportPath, "-ResumeMode", $ReleaseResumeMode, "-QualificationContextPath", $releaseContextPath)
            if (-not [string]::IsNullOrWhiteSpace($AgentTarget)) { $releaseE2EArguments += @("-AgentTarget", $AgentTarget) }
            if ($selectedReleaseCapabilities.Count -gt 0) { $releaseE2EArguments += @("-Capabilities", ($selectedReleaseCapabilities -join ',')) }
            Invoke-PowerShellChild -ScriptPath $e2eScript -Arguments $releaseE2EArguments -TimeoutSeconds $releaseE2EHardBudgetSeconds -NoProgressSeconds 900 -ProgressPaths $releaseProgressPaths -LogName "release-e2e"
            if (-not (Test-Path -LiteralPath $e2eReportPath -PathType Leaf)) { throw "Release E2E summary was not created: $e2eReportPath" }
            $e2eSummary = Get-Content -LiteralPath $e2eReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([int]$e2eSummary.schemaVersion -ne 3) { throw "Release E2E summary schema must be 3; actual: $($e2eSummary.schemaVersion)." }
            if ([string]$e2eSummary.status -ne "passed") { throw "Release E2E summary reports '$($e2eSummary.status)': $([string]$e2eSummary.error)" }
            $effectiveReleaseCapabilities = @($e2eSummary.selectedCapabilities | ForEach-Object { [string]$_ })
            if ($selectedReleaseCapabilities.Count -gt 0 -and @($selectedReleaseCapabilities | Where-Object { $effectiveReleaseCapabilities -cnotcontains [string]$_ }).Count -gt 0) {
                throw "Release E2E capability scope mismatch: requested '$($selectedReleaseCapabilities -join ',')', executed '$($effectiveReleaseCapabilities -join ',')'."
            }
            $selectedReleaseCapabilities = $effectiveReleaseCapabilities
            foreach ($capability in $effectiveReleaseCapabilities) {
                $stageProperty = $e2eSummary.stages.PSObject.Properties[$capability]
                if ($capability -eq "server-reset" -and -not [bool]$e2eSummary.serverResetConfigured -and [string]$e2eSummary.serverResetStatus -eq "unverified") { continue }
                if (-not $stageProperty -or [string]$stageProperty.Value.status -ne "passed") { throw "Release E2E capability '$capability' has no passed evidence." }
            }
            if ($effectiveReleaseCapabilities -contains "ondemand-mcp" -and [bool]$e2eSummary.onDemandMcpTestFixture) { throw "Release E2E used the test-only on-demand MCP fixture." }
            if ($effectiveReleaseCapabilities -contains "seed-parallel" -and [bool]$e2eSummary.seedParallelTestFixture) { throw "Release E2E used the test-only seed-parallel fixture." }
            if ($effectiveReleaseCapabilities -contains "seed-parallel") {
            if (-not [bool]$e2eSummary.seedParallelBranchRuntimeConcurrent -or -not [bool]$e2eSummary.seedParallelLiteRefreshConcurrent -or
                -not [bool]$e2eSummary.seedParallelRefreshAllPassed -or -not [bool]$e2eSummary.seedParallelDirtyCheckpointPassed -or
                -not [bool]$e2eSummary.seedParallelFileResetPassed -or
                -not [bool]$e2eSummary.seedParallelRepositoryLockRoundtripPassed -or
                [string]$e2eSummary.seedParallelTargetMasterCommit -notmatch '^[a-f0-9]{40}$' -or
                [int]$e2eSummary.seedParallelLiteRefreshSourceCallCount -ne 0 -or
                [int]$e2eSummary.seedParallelBaselineCount -lt 0) {
                throw "Release E2E did not prove latest-only file seed, parallel branch runtime, dirty refresh-all, and archived file reset."
            }
            }
            if ($effectiveReleaseCapabilities -contains "server-reset") {
            if ([bool]$e2eSummary.serverResetConfigured) {
                if ([string]$e2eSummary.serverResetStatus -ne "passed" -or -not [bool]$e2eSummary.seedParallelServerResetPassed) {
                    throw "Configured Release server-reset did not pass."
                }
            } elseif ([string]$e2eSummary.serverResetStatus -ne "unverified") {
                throw "Release without a server stand must report server-reset as unverified."
            }
            }
            if ($effectiveReleaseCapabilities -contains "ondemand-mcp") {
            if ([int]$e2eSummary.onDemandRoctupToolCount -ne 13 -or [int]$e2eSummary.onDemandVanessaToolCount -ne 38) { throw "Release E2E did not prove both complete on-demand MCP catalogs." }
            if ([int]$e2eSummary.onDemandRoctupPublicToolCount -ne 2 -or [int]$e2eSummary.onDemandVanessaPublicToolCount -ne 2) { throw "Release E2E did not prove both compact on-demand MCP gateway surfaces." }
            if ([int]$e2eSummary.onDemandVanessaInstances -ne 2 -or -not [bool]$e2eSummary.onDemandVanessaSecondSurvived) { throw "Release E2E did not prove isolated concurrent Vanessa facade instances." }
            if (-not [bool]$e2eSummary.onDemandVanessaSerializedHandoff) { throw "Release E2E did not prove serialized database handoff between concurrent Vanessa facades." }
            if ([int]$e2eSummary.maxConcurrentSessions -lt 1 -or [int]$e2eSummary.maxConcurrentSessions -gt 3) { throw "Release E2E did not prove maxConcurrentSessions=3; observed $([int]$e2eSummary.maxConcurrentSessions)." }
            if ([int64]$e2eSummary.ownedProcessExitWaitMs -lt 0 -or [int64]$e2eSummary.ownedProcessExitWaitMs -gt 15000) { throw "Release E2E owned process exit wait exceeded 15000 ms: $([int64]$e2eSummary.ownedProcessExitWaitMs) ms." }
            }
        } | Out-Null
    }

    if ($overallStopwatch.Elapsed.TotalSeconds -gt $modeHardBudgetSeconds) { throw "$effectiveMode exceeded its overall hard budget of $modeHardBudgetSeconds seconds." }

    Invoke-GateStage -Name "tracked-state" -Reason "tests must preserve tracked state" -Body {
        & git diff --check HEAD -- .
        if ($LASTEXITCODE -ne 0) { throw "git diff --check failed after tests." }
        $trackedAfter = @(& git status --porcelain --untracked-files=no)
        if (($trackedBefore -join "`n") -ne ($trackedAfter -join "`n")) { throw "The local gate changed tracked worktree state." }
    } | Out-Null
} catch {
    if ($parallelCompatibility -and -not $parallelCompatibility.process.HasExited) {
        Stop-GateChildProcessTree -Process $parallelCompatibility.process
    }
    $failure = $_.Exception.Message
    Request-ReleaseStagePrerunStop -Failure $failure
    # Develop siblings still finish and keep their proof for repair.
    if ($script:stagePreruns.Count -gt 0) { try { Complete-StagePreruns } catch { Write-Warning "Concurrent stage also failed: $($_.Exception.Message)" } }
} finally {
    $overallStopwatch.Stop()
    $commit = [string](& git rev-parse HEAD 2>$null)
    $tree = [string](& git rev-parse 'HEAD^{tree}' 2>$null)
    $dirty = @(& git status --porcelain).Count -gt 0
    $result = if ($pesterResult) {
        [ordered]@{ passed = [int]$pesterResult.PassedCount; failed = [int]$pesterResult.FailedCount; skipped = [int]$pesterResult.SkippedCount }
    } elseif ($qualifiedResult) {
        [ordered]@{ passed = [int]$qualifiedResult.passed; failed = [int]$qualifiedResult.failed; skipped = [int]$qualifiedResult.skipped }
    } else { [ordered]@{ passed = 0; failed = 0; skipped = 0 } }
    $budgetStatus = $(if ($failure) { "failed" } elseif ($overallStopwatch.Elapsed.TotalSeconds -le $modeTargetBudgetSeconds) { "within-target" } else { "over-target" })
    $summary = [ordered]@{
        schemaVersion = 2
        repository = "1c-agent-workflow"
        mode = $Mode
        status = $(if ($failure) { "failed" } else { "passed" })
        startedAt = $startedAt.ToString("o")
        finishedAt = [DateTime]::UtcNow.ToString("o")
        durationMs = [int64]$overallStopwatch.ElapsedMilliseconds
        targetBudgetSeconds = $modeTargetBudgetSeconds
        hardBudgetSeconds = $modeHardBudgetSeconds
        budgetStatus = $budgetStatus
        commit = $commit
        tree = $tree
        worktreeClean = (-not $dirty)
        offline = [bool]$Offline
        releaseCapabilities = $(if ($effectiveMode -eq "Release") { @($selectedReleaseCapabilities) } else { @() })
        pesterWorkers = [ordered]@{
            requested = [int]$PesterWorkers
            explicit = [bool]$pesterWorkersExplicit
            effective = [int]$effectivePesterWorkers
        }
        memory = $script:gateMemoryTelemetry
        aiRulesRelease = $aiRulesRelease
        qualificationPath = $qualificationFullPath
        developQualificationPath = $developQualificationFullPath
        developE2eReportPath = $developE2EReportPath
        journeyInputIdentities = $script:developJourneyInputs
        journeyScenarioExecution = $script:developScenarioExecution
        e2eReportPath = $e2eReportPath
        releaseContextPath = $releaseContextPath
        qualificationReuseKind = $qualificationReuseKind
        tests = $result
        stages = @($stages | ForEach-Object { $_ })
        slowestStages = @($stages | Sort-Object { [int64]$_['durationMs'] } -Descending | Select-Object -First 5)
        error = $failure
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($summaryPath, ($summary | ConvertTo-Json -Depth 12), $utf8NoBom)

    Pop-Location
}

if ($failure) { [Console]::Error.WriteLine($failure); exit 1 }
if ($budgetStatus -eq "over-target") { Write-Warning "ITL $Mode passed but exceeded its target budget of $modeTargetBudgetSeconds seconds. Inspect slowestStages in $summaryPath." }
Write-Host "ITL $Mode gate passed. Summary: $summaryPath"
if ($effectiveMode -in @("Full", "Develop")) { Write-Host "Qualification: $qualificationFullPath" }
if ($effectiveMode -eq "Develop") { Write-Host "Develop qualification: $developQualificationFullPath" }
