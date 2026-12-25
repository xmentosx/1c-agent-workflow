function Get-VerificationModel {
    $value = ([string](Get-EnvValue -Name 'ITL_VERIFICATION_MODEL')).Trim().ToLowerInvariant()
    if (-not $value) { return 'change' }
    if ($value -notin @('change', 'cumulative')) {
        throw 'VERIFICATION_MODEL_INVALID: ITL_VERIFICATION_MODEL must be change or cumulative. Correct the setting and repeat the original command.'
    }
    return $value
}

function Get-VerificationChangePath {
    return (Join-Path (Get-VerificationSelectionStateRoot) 'current-change.json')
}

function Archive-VerificationChangeForReset {
    param([Parameter(Mandatory=$true)][object]$State)
    $path=Get-VerificationChangePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    # Only the reset owner, after its exact-master commit, retires a task; ordinary planning cannot.
    $newHead=[string](Get-StateValue $State 'resetNewHead' '')
    if ([string](Get-StateValue $State 'resetPhase' '') -cne 'runtime-initializing' -or $newHead -cnotmatch '^[0-9a-f]{40}$') { throw 'VERIFICATION_CHANGE_RESET_OWNER_REQUIRED: resume the original reset owner; preserve current acceptance.' }
    $saved=Join-Path (Get-VerificationSelectionStateRoot) ('changes/reset-' + [string]$State.resetNewHead + '.json')
    Write-Utf8TextAtomic -Path $saved -Value (Read-Utf8Text -Path $path)
    if ((Get-FileHash -LiteralPath $saved -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash) { throw 'VERIFICATION_CHANGE_RESET_ARCHIVE_CHANGED: preserve current acceptance and resume reset.' }
    Remove-Item -LiteralPath $path -Force
}

function Read-VerificationChange {
    $path = Get-VerificationChangePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $value = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop
    if ([int]$value.schemaVersion -ne 1 -or [string]$value.model -cne 'change') {
        throw 'VERIFICATION_CHANGE_INVALID: preserve current-change.json and restore it through its verification owner.'
    }
    if ([string](Get-VerificationCatalogValue -Value $value -Name scopeIdentity -Default '') -cne (Get-VerificationChangeScopeIdentity -Change $value)) { throw 'VERIFICATION_CHANGE_RECORD_CHANGED: preserve the impact plan; repeat begin-verification-change through its owner instead of editing runtime state.' }
    return $value
}

function Get-VerificationChangeScopeIdentity {
    param([Parameter(Mandatory=$true)][object]$Change)
    $criteria = @($Change.criteria | ForEach-Object {
        [ordered]@{id=$_.id;expectedResult=$_.expectedResult;decision=$_.decision;reason=(Get-VerificationCatalogValue -Value $_ -Name reason -Default '');checkIds=@(Get-VerificationCatalogValue -Value $_ -Name checkIds -Default @())}
    })
    $value=[ordered]@{taskId=$Change.taskId;baseTree=$Change.baseTree;tree=$Change.tree;targetIdentity=$Change.targetIdentity;checkerIdentity=$Change.checkerIdentity;checks=@($Change.checks);paths=@($Change.paths);criteria=$criteria;requirements=@($Change.requirements);planArtifact=$Change.planArtifact;retainedDispositions=@($Change.retainedDispositions);inheritedEvidence=@(Get-VerificationCatalogValue -Value $Change -Name inheritedEvidence -Default @());priorAcceptedArtifact=(Get-VerificationCatalogValue -Value $Change -Name priorAcceptedArtifact -Default $null)}
    $unbound=[string](Get-VerificationCatalogValue -Value $Change -Name unboundTargetIdentity -Default '')
    if ($unbound) { $value.unboundTargetIdentity=$unbound }
    $system=Get-VerificationCatalogValue -Value $Change -Name systemInput -Default $null
    if ($null -ne $system) { $value.systemInput=[ordered]@{acceptedMasterCommit=[string]$system.acceptedMasterCommit;importedPaths=@($system.importedPaths);verificationOwnerPaths=@($system.verificationOwnerPaths)} }
    $platform=@(Get-VerificationCatalogValue -Value $system -Name platformPaths -Default @())
    if ($platform.Count -gt 0) { $value.systemInput.platformPaths=$platform }
    $removed=@(Get-VerificationCatalogValue -Value $Change -Name removedChecks -Default @())
    if ($removed.Count -gt 0) { $value.removedChecks=@($removed | ForEach-Object { [ordered]@{id=[string]$_.id;expectedResult=[string]$_.expectedResult;reason=[string]$_.reason} }) }
    $carried=Get-VerificationCatalogValue -Value $Change -Name carriedFrom -Default $null
    if ($null -ne $carried) { $value.carriedFrom=[ordered]@{tree=[string]$carried.tree;masterCommit=[string]$carried.masterCommit;acceptedMasterCommit=[string]$carried.acceptedMasterCommit} }
    return (Get-VerificationSelectionSha256 -Text ($value|ConvertTo-Json -Depth 16 -Compress))
}

function Get-VerificationChangeTarget {
    param([Parameter(Mandatory=$true)][object]$State, [switch]$ReadOnly)
    # The Vanessa runner is prepared inside the first check, so planning cannot
    # require it. The unbound identity keeps every other target field strict;
    # the first observation after runner preparation binds the exact runner.
    # A new branch has no tooling generation until its first tooling step;
    # establish it through that owner so the infobase identity stays strict.
    if (-not $ReadOnly -and -not [string](Get-StateValue -State $State -Name 'toolingInfoBaseGeneration' -Default '')) { $State=Ensure-DevBranchToolingGeneration -State $State }
    $projection=[ordered]@{}
    $names=if ($State -is [Collections.IDictionary]) { @($State.Keys) } else { @($State.PSObject.Properties.Name) }
    foreach ($name in $names) {
        $projection[[string]$name]=if ([string]$name -like 'vanessaServiceInfoBase*') { '' } else { Get-StateValue -State $State -Name ([string]$name) -Default $null }
    }
    $projection['vanessaServiceInfoBaseGeneration']='runner-unbound'
    $bound=if ([string](Get-StateValue -State $State -Name 'vanessaServiceInfoBaseGeneration' -Default '')) { Get-VerificationRetainedTargetIdentity -State $State } else { '' }
    return [pscustomobject]@{identity=$bound;unbound=(Get-VerificationRetainedTargetIdentity -State ([pscustomobject]$projection))}
}

function Get-VerificationChangeCheckerIdentity {
    $parts = @('verification-change-v1')
    foreach ($name in @(Get-Command -CommandType Function '*-VerificationChange*' | Select-Object -ExpandProperty Name | Sort-VerificationIdentityStrings)) {
        $command = Get-Command -Name $name -CommandType Function
        $parts += "$($command.Name)=$($command.Definition.Replace("`r`n", "`n"))"
    }
    return (Get-VerificationSelectionSha256 -Text ($parts -join "`n"))
}

function Assert-VerificationChangeCurrent {
    param([Parameter(Mandatory = $true)][object]$Change)
    if ([string]$Change.tree -cne (Get-VerificationSelectionEffectiveTree) -or
        [string]$Change.checkerIdentity -cne (Get-VerificationChangeCheckerIdentity)) {
        throw "VERIFICATION_CHANGE_STALE: source or its assessor changed. Preserve evidence, update the impact plan '$([string]$Change.planArtifact.path)' with begin-verification-change -VerificationEvidencePath, then repeat the original command; accepted master input and verification-owner paths need no new decision, and the accepted base is unchanged."
    }
    if (@($Change.requirements).Count -gt 0) { Assert-VerificationArtifactReferences -Artifacts @($Change.requirements) }
    Assert-VerificationArtifactReferences -Artifacts @($Change.planArtifact)
    $inherited=@(Get-VerificationCatalogValue -Value $Change -Name inheritedEvidence -Default @())
    if ($inherited.Count -gt 0 -and ($Change.status -ne 'accepted' -or $null -eq (Read-VerificationChangeAcceptedRecord -Change $Change -Current))) { Assert-VerificationArtifactReferences -Artifacts $inherited }
}

function Read-VerificationChangeAcceptedRecord {
    param([Parameter(Mandatory=$true)][object]$Change, [switch]$Current)
    if (-not $Change.acceptedArtifact) { return $null }
    Assert-VerificationArtifactReferences -Artifacts @($Change.acceptedArtifact)
    $accepted = Read-Utf8Text -Path (Resolve-ProjectPath ([string]$Change.acceptedArtifact.path)) | ConvertFrom-Json
    Assert-VerificationArtifactReferences -Artifacts @($accepted.observedArtifacts)
    if ($accepted.status -cne 'accepted' -or [string]$accepted.scopeIdentity -cne (Get-VerificationChangeScopeIdentity -Change $accepted)) {
        throw 'VERIFICATION_CHANGE_ACCEPTED_INVALID: preserve the accepted archive and restore it through the verification owner.'
    }
    $matchesCurrent=[string]$accepted.runToken -ceq [string]$Change.runToken -and [string]$accepted.scopeIdentity -ceq [string]$Change.scopeIdentity
    if ($Current -and -not $matchesCurrent) { return $null }
    if (-not $matchesCurrent) {
        $prior=Get-VerificationCatalogValue -Value $Change -Name priorAcceptedArtifact -Default $null
        if ($null -eq $prior -or [string]$prior.path -cne [string]$Change.acceptedArtifact.path -or [string]$prior.sha256 -cne [string]$Change.acceptedArtifact.sha256 -or [string]$accepted.tree -cne [string]$Change.baseTree) { throw 'VERIFICATION_CHANGE_BASE_CHANGED: preserve the frozen prior accepted base; restore the current record through its owner.' }
    }
    return $accepted
}

function Assert-VerificationChangeReady {
    param([Parameter(Mandatory=$true)][object]$State)
    $change=Read-VerificationChange
    if ($null -eq $change) {
        Set-RunFailureContext -Category missing-suite -RequiredAction 'prepare-current-change-plan-and-repeat-original-itl-command'
        throw 'VERIFICATION_CHANGE_REQUIRED: use begin-verification-change to inspect the full unaccepted delta; it writes a draft plan (draftPlanPath) proposing one observation for unchecked paths and listing covering tests. Complete the draft, then repeat with -VerificationEvidencePath <plan.json>; no history or criteria will be discarded.'
    }
    Assert-VerificationChangeCurrent -Change $change
    $target=Get-VerificationChangeTarget -State $State
    $changed='VERIFICATION_CHANGE_TARGET_CHANGED: prepare and observe the current plan on the exact authorized target.'
    if ([string]$change.targetIdentity) {
        if ([string]$change.targetIdentity -cne $target.identity) { throw $changed }
    } elseif ([string](Get-VerificationCatalogValue -Value $change -Name unboundTargetIdentity -Default '') -cne $target.unbound) {
        throw $changed
    } elseif ($target.identity) {
        # First use after runner preparation binds it for the rest of the change.
        $change.targetIdentity=$target.identity
        $change.PSObject.Properties.Remove('unboundTargetIdentity')
        $change.scopeIdentity=Get-VerificationChangeScopeIdentity -Change $change
        Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value (($change | ConvertTo-Json -Depth 16) + "`n")
    }
    return $change
}

function Get-VerificationChangeBaseTree {
    param([Parameter(Mandatory = $true)][object]$State, [AllowNull()][object]$Previous)
    if ($null -ne $Previous) {
        if ($Previous.acceptedArtifact) {
            $accepted = Read-VerificationChangeAcceptedRecord -Change $Previous
            return [string]$accepted.tree
        }
        return [string]$Previous.baseTree
    }
    # Adopt only an existing owner boundary, never the caller's HEAD: the last
    # successful check, or the last observed run that recorded a passed or
    # failed receipt for every acceptance suite of its plan. Suites unsettled
    # there are not proved at the base; Get-VerificationChangeRequiredSuites
    # requires them until they pass.
    $proof = Read-VerificationSelectionProof
    $receipts = @(Get-VerificationCatalogValue -Value $proof -Name 'suiteEvidence' -Default @())
    $lastPassed = [string](Get-StateValue -State $State -Name 'lastVerificationStatus' -Default '') -ceq 'passed' -and
        [string](Get-StateValue -State $State -Name 'lastVerifiedFingerprint' -Default '')
    $recordedIds = @(Get-VerificationCatalogValue -Value $proof -Name 'acceptanceSuiteIds' -Default @() | ForEach-Object { [string]$_ })
    $settledRun = $recordedIds.Count -gt 0 -and
        @($recordedIds | Where-Object { $id = $_; @($receipts | Where-Object { [string]$_.id -ceq $id }).Count -ne 1 }).Count -eq 0
    if ($null -ne $proof -and [string]$proof.tree -match '^[a-f0-9]{40}$' -and ($lastPassed -or $settledRun)) {
        foreach ($receipt in @($receipts | Where-Object { [string]$_.status -ceq 'passed' })) {
            Assert-VerificationArtifactReferences -Artifacts @($receipt.artifacts)
        }
        foreach ($receipt in @($receipts | Where-Object { [string]$_.status -ceq 'attested' })) { Assert-VerificationSuiteAttestation -Receipt $receipt }
        return [string]$proof.tree
    }
    $base = Get-DevBranchResultTransferBaseCommit -State $State
    $tree = ([string](Get-GitOutput @('rev-parse', "$base^{tree}"))).Trim()
    if ($tree -notmatch '^[a-f0-9]{40}$') { throw 'VERIFICATION_CHANGE_BASE_MISSING: restore the branch lifecycle baseline through its existing owner; do not adopt HEAD as a verified base.' }
    return $tree
}

function Get-VerificationChangeAcceptanceSuiteIds {
    # The one set of retained Vanessa suites a change plan decides (a suiteId
    # check or a retainedDispositions entry) and a check can select. Explicit
    # diagnostic suites are never selected by a check and cannot accept the
    # task, so registration and execution need no decision for them.
    param([Parameter(Mandatory = $true)][object]$Catalog)
    return @((Get-VerificationCatalogValue -Value $Catalog -Name assignments -Default @()) | Where-Object purpose -eq 'acceptance' |
        ForEach-Object { [string]$_.suiteId } | Select-Object -Unique)
}

function Get-VerificationChangeChecks {
    param([Parameter(Mandatory = $true)][object]$Plan)
    $checks = @($Plan.checks)
    if ($checks.Count -eq 0) { throw 'VERIFICATION_CHANGE_CHECKS_MISSING: declare sufficient current checks and their expected results in the impact plan.' }
    $catalog = Read-VerificationSuiteCatalog -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaVerificationFeaturesPath))
    if (-not $catalog.valid) { throw "VERIFICATION_CHANGE_CATALOG_INVALID: $(@($catalog.issues) -join '; ')" }
    $yax = Read-YAxUnitSuiteCatalog -ModuleFiles @(Get-YAxUnitModuleFiles)
    $result = @()
    foreach ($check in $checks) {
        $suiteId=[string](Get-VerificationCatalogValue -Value $check -Name 'suiteId' -Default '')
        $groupId=[string](Get-VerificationCatalogValue -Value $check -Name 'groupId' -Default '')
        if ($suiteId -and $groupId) { throw 'VERIFICATION_CHANGE_RETAINED_AMBIGUOUS: reference exactly one suiteId or groupId.' }
        if ($suiteId -or $groupId) {
            $bound = @(if ($suiteId) { $catalog.obligations | Where-Object { $_.suiteId -ceq $suiteId } } else { $yax.obligations | Where-Object { $_.groupId -ceq $groupId } })
            if ($bound.Count -ne 1 -or $bound[0].retention -cne 'retained') { throw 'VERIFICATION_CHANGE_RETAINED_UNKNOWN: reference an existing retained suiteId or groupId; do not invent its result.' }
            # Retained coverage runs only by the agent's decision, so every
            # entry says which observed result this edit could change.
            $owner = if ($suiteId) { "suite '$suiteId'" } else { "YAxUnit group '$groupId'" }
            $reason = ([string](Get-VerificationCatalogValue -Value $check -Name 'reason' -Default '')).Trim()
            if (-not $reason) { throw "VERIFICATION_CHANGE_CHECK_REASON_MISSING: $owner has no reason. Add 'reason' naming the expected result this edit could change, or remove the check: retained coverage outside the plan does not run and needs no decision. Then repeat begin-verification-change." }
            if ($reason.StartsWith('DRAFT:', [StringComparison]::OrdinalIgnoreCase)) { throw "VERIFICATION_CHANGE_DRAFT_UNREVIEWED: $owner still has a DRAFT reason; name the expected result this edit could change or remove the check, then repeat begin-verification-change." }
            $entry = @(if ($suiteId) { $catalog.suites | Where-Object id -CEQ $suiteId } else { $yax.groups | Where-Object id -CEQ $groupId })
            if ($entry.Count -ne 1 -or $entry[0].purpose -notin @('acceptance','default-fast')) { throw 'VERIFICATION_CHANGE_RETAINED_EXPLICIT: reference normal acceptance/default-fast coverage, or capture the existing named diagnostic run through a current one-off JUnit receipt. Its diagnostic status alone cannot accept the task.' }
            $result += $bound[0]
            continue
        }
        if (([string](Get-VerificationCatalogValue -Value $check -Name 'expectedResult' -Default '')).TrimStart().StartsWith('DRAFT:', [StringComparison]::OrdinalIgnoreCase)) {
            throw "VERIFICATION_CHANGE_DRAFT_UNREVIEWED: check '$(Get-VerificationCatalogValue -Value $check -Name id -Default '')' still has the helper's DRAFT expectedResult; name the result to observe, one check per result, or use admissibleProof loaded-target when no runtime result can change. Then repeat begin-verification-change."
        }
        if (-not (Get-VerificationCatalogValue -Value $check -Name 'retention' -Default '')) { $check | Add-Member retention 'one-off' }
        if (-not (Get-VerificationCatalogValue -Value $check -Name 'retentionReason' -Default '')) { $check | Add-Member retentionReason 'Current change evidence; retention is decided separately.' }
        if (-not (Get-VerificationCatalogValue -Value $check -Name 'cadence' -Default '')) { $check | Add-Member cadence 'explicit' }
        if ([string]$check.retention -cne 'one-off') { throw 'VERIFICATION_CHANGE_CHECK_INVALID: reference retained coverage by suiteId/groupId, or declare an observed one-off check.' }
        $result += @(Read-VerificationObligationDecisions -Catalog ([pscustomobject]@{schemaVersion=2;obligations=@($check)}) -CatalogPath (Get-VerificationChangePath) -Runner vanessa)
    }
    if (@($result.id | Sort-Object -Unique).Count -ne $result.Count) { throw 'VERIFICATION_CHANGE_CHECK_DUPLICATE: check ids must be unique.' }
    $scopes=@(Get-VerificationFingerprintScopePaths | ForEach-Object { ([string]$_ -replace '\\','/').TrimEnd('/') })
    foreach ($check in $result) {
        foreach ($pattern in @($check.inputPaths)) {
            $prefix=([string]$pattern -replace '[*?\[].*$', '').TrimEnd('/')
            if (@($scopes | Where-Object { $prefix -ieq $_ -or $prefix.StartsWith(([string]$_).TrimEnd('/')+'/',[StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) { throw "VERIFICATION_CHANGE_INPUT_SCOPE_REQUIRED: '$pattern' is outside the known 1C/test input envelope. Declare its bounded inputPaths through the existing verification catalog before preparing this plan; ignored or unsnapshotted inputs cannot prove the current code." }
        }
    }
    return $result
}

function Get-VerificationChangeSystemInput {
    # Accepted master imports and workflow-owned verification code are not branch
    # work: master input is the accepted base and a verification-owner change
    # selects every suite, so the impact plan needs no per-path decision. The dump
    # cursor is written by the platform and describes no behavior.
    param([string[]]$ChangedPaths, [string]$CurrentTree)
    $master = Get-VerificationAcceptedMasterInput -ChangedPaths $ChangedPaths -CurrentTree $CurrentTree
    $owners = @($ChangedPaths | Where-Object { $_ -cin @(Get-VerificationOwnerPaths) })
    $imported = @($master.importedPaths)
    $platform = @($ChangedPaths | Where-Object { $_ -cnotin $imported -and (Test-VerificationConfigurationMetadataPath -Path $_ -FileName 'ConfigDumpInfo.xml') })
    return [pscustomobject][ordered]@{
        acceptedMasterCommit = $(if ($imported.Count -gt 0) { [string]$master.acceptedCommit } else { '' })
        importedPaths = $imported; verificationOwnerPaths = $owners; platformPaths = $platform; paths = @($imported + $owners + $platform)
    }
}

function Get-VerificationDraftSuiteHints {
    param([object]$Catalog, [hashtable]$Hits, [string[]]$ChangedPaths, [string[]]$Unsettled)

    $features = @{}
    foreach ($entry in $Catalog.assignments) {
        if ($entry.purpose -eq 'acceptance' -and $entry.path -cin $ChangedPaths) { $features[$entry.suiteId] = $entry.path }
    }
    $shown = 0
    foreach ($suite in $Catalog.suites) {
        $id = $suite.id
        if ($suite.purpose -ne 'acceptance') { continue }
        $required = @(
            if ($suite.always) { 'always' }
            if ($id -cin $Unsettled) { 'unsettled' }
        )
        if (-not ($required.Count -or $features[$id] -or $Hits[$id])) { continue }
        if (++$shown -gt 5) { 'More suites omitted. See draft paths, unsettledSuiteIds and the suite catalog.'; break }
        $obligation = $Catalog.obligations | Where-Object suiteId -EQ $id | Select-Object -First 1
        $result = ([string]$obligation.expectedResult -replace '\s+', ' ').Trim()
        if ($result.Length -gt 140) { $result = $result.Substring(0,137) + '...' }
        $why = @(
            if ($required.Count) { "required=$($required -join '+')" }
            if ($features[$id]) { "feature=$($features[$id])" }
            if ($Hits[$id]) {
                $hit = $Hits[$id]
                "$($hit.inputs.Count)/$(@($obligation.inputPaths | Sort-Object -Unique).Count) inputPaths"
                "$($hit.count) path(s): $($hit.examples -join ', ')"
            }
        )
        $reason = $why -join '; '
        if ($reason.Length -gt 320) { $reason = $reason.Substring(0,317) + '...' }
        "$id [$reason] $result ($($suite.source)#$($obligation.id))"
    }
}

function Get-VerificationDraftFileSeconds {
    # Last recorded seconds of the named feature files. The journal is keyed by
    # title, so a title shared by two files has no attributable time.
    param([string[]]$Files = @(), [hashtable]$History = @{})
    $result = [pscustomobject]@{ known = 0; seconds = 0.0 }
    if ($Files.Count -eq 0 -or $History.Count -eq 0) { return $result }
    $titles = @($Files | ForEach-Object { Get-VanessaFeatureTitle -Path $_ } | Where-Object { $_ })
    foreach ($group in @($titles | Group-Object)) {
        if ($group.Count -ne 1 -or -not $History.ContainsKey($group.Name)) { continue }
        $last = $History[$group.Name][-1]
        if ([double]::IsInfinity($last) -or [double]::IsNaN($last)) { continue }
        $result.seconds += $last
        $result.known++
    }
    return $result
}

function Get-VerificationDraftChangedMethods {
    # A path pattern names a whole module; the agent decides by the procedures
    # the edit touched. Advisory: an unreadable diff leaves the path out.
    param([string]$BaseTree, [string[]]$ChangedPaths)
    $result = [ordered]@{}
    if (-not $BaseTree) { return $result }
    foreach ($path in @($ChangedPaths | Where-Object { $_ -match '(?i)\.bsl$' } | Select-Object -First 40)) {
        $full = Resolve-ProjectPath $path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $changedLines = Get-DevBranchEventLogChangedLines -Base $BaseTree -Path $path
        if ($changedLines.Count -eq 0) { continue }
        $names = [Collections.Generic.List[string]]::new()
        $method = '<module>'
        $number = 0
        foreach ($line in @((Read-Utf8Text -Path $full) -split '\r?\n')) {
            $number++
            $declaration = [regex]::Match($line, '(?i)^\s*(?:(?:Асинх|Async)\s+)?(?:Процедура|Функция|Procedure|Function)\s+([\p{L}_][\p{L}\p{N}_]*)')
            if ($declaration.Success) { $method = $declaration.Groups[1].Value }
            if ($changedLines.Contains($number) -and $line.Trim() -and -not $names.Contains($method)) { $names.Add($method) }
            if ($line -match '(?i)^\s*(?:КонецПроцедуры|КонецФункции|EndProcedure|EndFunction)(?![\p{L}\p{N}_])') { $method = '<module>' }
        }
        if ($names.Count -gt 20) { $result[$path] = @($names | Select-Object -First 20) + @("... $($names.Count - 20) more") }
        elseif ($names.Count -gt 0) { $result[$path] = @($names) }
    }
    return $result
}

function New-VerificationChangeDraftPlan {
    # A starting point, not a decision. One observation is proposed for every
    # path nothing else checks; a new saved test is never proposed. Retained
    # coverage of a changed path is listed under `candidates` and does not run;
    # only a suite or group the helper requires anyway and the one-off checks of
    # the pending plan are already checks.
    param([object]$Catalog, [string[]]$ChangedPaths, [AllowNull()][object]$Previous, [string[]]$MasterSidePaths = @(), [string[]]$ImportedPaths = @(),
        [string[]]$UnsettledSuiteIds = @(), [string]$BaseTree = '', [AllowNull()][object]$State = $null)
    $hits = @{}
    $yax = Read-YAxUnitSuiteCatalog -ModuleFiles @(Get-YAxUnitModuleFiles)
    $retained = @()
    $valid = [bool](Get-VerificationCatalogValue -Value $catalog -Name valid -Default $false)
    $acceptance = @(if ($valid) { Get-VerificationChangeAcceptanceSuiteIds -Catalog $catalog })
    foreach ($obligation in @(if ($valid) { Get-VerificationCatalogValue -Value $catalog -Name obligations -Default @() })) {
        $suiteId = [string](Get-VerificationCatalogValue -Value $obligation -Name suiteId -Default '')
        if ($suiteId -and [string]$obligation.retention -ceq 'retained' -and $suiteId -cin $acceptance) {
            $retained += [pscustomobject]@{ id = [string]$obligation.id; kind = 'suiteId'; owner = $suiteId; inputPaths = @($obligation.inputPaths); expectedResult = [string]$obligation.expectedResult }
        }
    }
    foreach ($obligation in @(Get-VerificationCatalogValue -Value $yax -Name obligations -Default @())) {
        $groupId = [string](Get-VerificationCatalogValue -Value $obligation -Name groupId -Default '')
        $group = @(Get-VerificationCatalogValue -Value $yax -Name groups -Default @() | Where-Object { [string]$_.id -ceq $groupId })
        if ($groupId -and [string]$obligation.retention -ceq 'retained' -and $group.Count -eq 1 -and [string]$group[0].purpose -ceq 'default-fast') {
            $retained += [pscustomobject]@{ id = [string]$obligation.id; kind = 'groupId'; owner = $groupId; inputPaths = @($obligation.inputPaths); expectedResult = [string]$obligation.expectedResult }
        }
    }
    # The helper runs these whatever the plan says: the draft shows them as
    # checks so the agent does not spend a decision on them.
    $required = @(
        @(if ($valid) { Get-VerificationCatalogValue -Value $catalog -Name suites -Default @() | Where-Object { $_.purpose -eq 'acceptance' -and (Get-VerificationCatalogValue -Value $_ -Name always -Default $false) } | ForEach-Object { "suiteId:$($_.id)" } }) +
        @($UnsettledSuiteIds | ForEach-Object { "suiteId:$_" }) +
        @(if ($valid) { Get-VerificationCatalogValue -Value $catalog -Name assignments -Default @() | Where-Object { $_.purpose -eq 'acceptance' -and $_.path -cin $ChangedPaths } | ForEach-Object { "suiteId:$($_.suiteId)" } }) +
        @(Get-VerificationCatalogValue -Value $yax -Name assignments -Default @() | Where-Object { $_.purpose -eq 'default-fast' -and $_.path -cin $ChangedPaths } | ForEach-Object { "groupId:$($_.groupId)" }) +
        @(Get-VerificationGroupReceipts -State $State | Where-Object { [string]$_.status -cne 'passed' } | ForEach-Object { "groupId:$($_.id)" })
    )
    $checks = [ordered]@{}; $paths = @(); $uncovered = @(); $candidates = [ordered]@{}
    $planned = @(if ([string](Get-VerificationCatalogValue -Value $Previous -Name status -Default '') -ceq 'pending') {
        $Previous.checks | Where-Object { [string]$_.retention -ceq 'one-off' } })
    foreach ($check in $planned) {
        $checks["one-off:$($check.id)"] = [ordered]@{ id = [string]$check.id; expectedResult = [string]$check.expectedResult; inputPaths = @($check.inputPaths); admissibleProof = @($check.admissibleProof) }
    }
    $observationId = 'observed-result'
    for ($number = 2; $observationId -cin @($planned | ForEach-Object { [string]$_.id }); $number++) { $observationId = "observed-result-$number" }
    $observed = @()
    $bothSides = @($ChangedPaths | Where-Object { $_ -cin $MasterSidePaths })
    foreach ($path in $ChangedPaths) {
        $overlap = if ($path -cin $bothSides) { ' Master changed it too: check the merged result.' } else { '' }
        $covering = @(foreach ($item in $retained) {
            $matching = @($item.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $path -Pattern $_ })
            if (-not $matching.Count) { continue }
            if ($item.kind -eq 'suiteId') {
                if (-not $hits[$item.owner]) { $hits[$item.owner] = @{ inputs = @{}; count = 0; examples = @() } }
                $hit = $hits[$item.owner]
                foreach ($pattern in $matching) { $hit.inputs[$pattern] = $true }
                $hit.count++
                if ($hit.count -le 2) { $hit.examples += "$path -> $($matching[0])" }
            }
            $item
        })
        if ($covering.Count -eq 0) { $uncovered += $path }
        $running = @()
        foreach ($item in $covering) {
            $key = "$($item.kind):$($item.owner)"
            if ($key -cin $required) {
                $checks[$key] = [ordered]@{ $item.kind = $item.owner; reason = 'Required: always policy, an unsettled result or a changed test source.' }
                $running += $item.id
                continue
            }
            if (-not $candidates.Contains($key)) { $candidates[$key] = [ordered]@{ $item.kind = $item.owner; checkId = $item.id; expectedResult = $item.expectedResult; lastSeconds = $null; pathCount = 0; paths = @() } }
            $candidates[$key].pathCount++
            if ($candidates[$key].pathCount -le 3) { $candidates[$key].paths += $path }
        }
        $running += @($planned | Where-Object { @($_.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $path -Pattern $_ }).Count -gt 0 } | ForEach-Object { [string]$_.id })
        if ($running.Count -eq 0) { $observed += $path; $running = @($observationId) }
        $names = (@($covering | Where-Object { "$($_.kind):$($_.owner)" -cnotin $required } | ForEach-Object { "$($_.kind -replace 'Id$','') '$($_.owner)'" }) -join ', ')
        $paths += [ordered]@{ path = $path; checkIds = $running; reason = "DRAFT: $(if ($names) { "not run by default: $names. " })Give the least sufficient check for this edit and your reason; loaded-target is enough when no runtime result can change.$overlap" }
    }
    if ($observed.Count -gt 0) {
        $checks["one-off:$observationId"] = [ordered]@{
            id = $observationId
            expectedResult = 'DRAFT: the result you observed or will observe on the loaded branch infobase; split into one check per result.'
            inputPaths = $observed; admissibleProof = @('runtime-observation')
        }
    }
    # A suite whose area master and the branch both changed is marked for the
    # agent's decision; master input alone marks nothing.
    $overlapSuites = @()
    $history = @{}
    try { if ($candidates.Count -gt 0) { $history = Get-ItlCheckFeatureDurations -State $State } } catch { $history = @{} }
    foreach ($item in @($retained | Where-Object kind -eq 'suiteId')) {
        $key = "suiteId:$($item.owner)"
        if (-not $candidates.Contains($key)) { continue }
        $p = @($item.inputPaths)
        if (@($ImportedPaths | Where-Object { $i = $_; @($p | Where-Object { Test-VerificationRepoPathPattern -Path $i -Pattern $_ }).Count -gt 0 }).Count -gt 0) {
            $overlapSuites += $item.owner
            $candidates[$key].masterChangedItsArea = $true
        }
        $duration = Get-VerificationDraftFileSeconds -Files @($catalog.assignments | Where-Object { $_.suiteId -ceq $item.owner } | ForEach-Object { [string]$_.fullPath }) -History $history
        if ($duration.known) { $candidates[$key].lastSeconds = [Math]::Round($duration.seconds, 1) }
    }
    $changedMethods = [ordered]@{}
    try { $changedMethods = Get-VerificationDraftChangedMethods -BaseTree $BaseTree -ChangedPaths $ChangedPaths }
    catch { Write-Verbose "Changed procedures unavailable: $($_.Exception.Message)" }
    $taskId = [string](Get-VerificationCatalogValue -Value $Previous -Name taskId -Default '')
    if (-not $taskId) {
        $branchName = [string](Get-Variable -Name DevBranchName -ValueOnly -ErrorAction SilentlyContinue)
        $taskId = ($branchName.ToLowerInvariant() -replace '[^a-z0-9._-]+', '-').Trim('-', '.', '_')
        if ($taskId -notmatch '^[a-z0-9][a-z0-9._-]*$') { $taskId = 'change' }
    }
    $draft = [ordered]@{
        taskId = $taskId; taskDescription = ''; sourceReference = ''
        requirementPaths = @(Get-VerificationCatalogValue -Value $Previous -Name requirements -Default @() | ForEach-Object path)
        checks = @($checks.Values); paths = $paths
        criteria = @(Get-VerificationCatalogValue -Value $Previous -Name criteria -Default @()); retainedDispositions = @()
        candidates = @($candidates.Values); changedMethods = $changedMethods
    }
    $draftPath = Join-Path (Get-VerificationSelectionStateRoot) 'change-plan.draft.json'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $draftPath) | Out-Null
    Write-Utf8TextAtomic -Path $draftPath -Value (($draft | ConvertTo-Json -Depth 10) + "`n")
    return [pscustomobject]@{ hits = $hits; path = (Get-VerificationRepoRelativePath -Path $draftPath); uncoveredPaths = @($uncovered); masterOverlapPaths = @($bothSides); overlapSuiteIds = @($overlapSuites) }
}

function Read-VerificationChangePlan {
    # The plan is written by an agent. Give absent fields their empty value so
    # registration reports its own rejection and continuation, never a
    # strict-mode property error.
    param([Parameter(Mandatory=$true)][string]$Path, [AllowNull()][object]$Previous)
    $plan = Read-Utf8Text -Path $Path | ConvertFrom-Json -ErrorAction Stop
    $taskId = if ($plan -is [pscustomobject]) { [string](Get-VerificationCatalogValue -Value $plan -Name taskId -Default '') } else { '' }
    if ($taskId -notmatch '^[a-z0-9][a-z0-9._-]*$') {
        $registered = [string](Get-VerificationCatalogValue -Value $Previous -Name taskId -Default '')
        $use = if ($registered) { "the registered taskId '$registered'" } else { 'a stable lowercase taskId for this feature and its acceptance' }
        throw "VERIFICATION_CHANGE_TASK_INVALID: '$(Get-VerificationRepoRelativePath -Path $Path)' is not an impact plan with a valid taskId. Pass a plan (taskId, checks, paths, criteria), not a run result or proof; set $use and repeat begin-verification-change -VerificationEvidencePath."
    }
    $shape = [ordered]@{
        checks = @{}
        paths = @{path='';checkIds=@();reason=''}
        criteria = @{id='';expectedResult='';decision='';checkIds=@();reason=''}
        retainedDispositions = @{suiteId='';decision='';reason=''}
        removedChecks = @{id='';reason=''}
    }
    foreach ($section in $shape.Keys) {
        $entries = @(Get-VerificationCatalogValue -Value $plan -Name $section -Default @())
        foreach ($entry in $entries) {
            if ($entry -isnot [pscustomobject]) { throw "VERIFICATION_CHANGE_PLAN_ENTRY_INVALID: every '$section' entry of '$(Get-VerificationRepoRelativePath -Path $Path)' must be a JSON object; correct it and repeat begin-verification-change." }
            foreach ($name in $shape[$section].Keys) {
                if ($null -eq $entry.PSObject.Properties[$name]) { $entry | Add-Member -NotePropertyName $name -NotePropertyValue $shape[$section][$name] }
            }
        }
        $plan | Add-Member -NotePropertyName $section -NotePropertyValue $entries -Force
    }
    return $plan
}

function Start-VerificationChange {
    param([string]$EvidencePath = '', [AllowNull()][object]$CarriedFrom = $null)
    if ((Get-VerificationModel) -cne 'change') { throw 'VERIFICATION_CHANGE_MODEL: select ITL_VERIFICATION_MODEL=change before preparing a change plan.' }
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation 'begin-verification-change'
    if (-not $EvidencePath) {
        $previous = Read-VerificationChange
        $base = Get-VerificationChangeBaseTree -State $state -Previous $previous
        $tree = Get-VerificationSelectionEffectiveTree
        $changed = @(Get-VerificationSelectionChangedPaths -BaseTree $base -CurrentTree $tree)
        $system = Get-VerificationChangeSystemInput -ChangedPaths $changed -CurrentTree $tree
        $decide = @($changed | Where-Object { $_ -cnotin $system.paths })
        # Paths master changed since this change's base: their intersection
        # with the branch delta is where a merge could have combined both sides.
        $masterSide = @()
        try {
            if ($system.acceptedMasterCommit) {
                $masterTree = ([string](Get-GitOutput @('rev-parse', "$($system.acceptedMasterCommit)^{tree}"))).Trim()
                $masterSide = @(Get-VerificationSelectionChangedPaths -BaseTree $base -CurrentTree $masterTree)
            }
        } catch { $masterSide = @() }
        # The draft is a convenience: an unreadable catalog leaves the preview intact.
        $catalog = $null
        $unsettled = @()
        try {
            $catalog = Read-VerificationSuiteCatalog -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaVerificationFeaturesPath))
            $unsettled = @(try { Get-VerificationChangeUnsettledSuites -AcceptanceSuiteIds @(Get-VerificationChangeAcceptanceSuiteIds -Catalog $catalog) } catch { @() })
            $draft = New-VerificationChangeDraftPlan -Catalog $catalog -ChangedPaths $decide -Previous $previous -MasterSidePaths $masterSide -ImportedPaths @($system.importedPaths) `
                -UnsettledSuiteIds $unsettled -BaseTree $base -State $state
        } catch { $draft = [pscustomobject]@{ path = ''; uncoveredPaths = $decide; issue = $_.Exception.Message } }
        $hints = @()
        if ($draft.path -and (Get-VerificationCatalogValue -Value $catalog -Name valid -Default $false)) {
            try { $hints = @(Get-VerificationDraftSuiteHints -Catalog $catalog -Hits $draft.hits -ChangedPaths $decide -Unsettled $unsettled) }
            catch { Write-Verbose "Draft hints unavailable: $($_.Exception.Message)" }
            try { $hints += @(Get-VerificationAuthoringAdvice -Catalog $catalog -ChangedPaths $decide -BaseTree $base) }
            catch { Write-Verbose "Authoring hints unavailable: $($_.Exception.Message)" }
        }
        return [pscustomobject]@{
            model='change';status='planning';baseTree=$base;tree=$tree
            changedPaths=$decide
            unsettledSuiteIds=$unsettled
            draftHints=$hints
            draftPlanPath=$draft.path
            draftUncoveredPaths=$draft.uncoveredPaths
            draftMasterOverlapPaths=@(Get-VerificationCatalogValue -Value $draft -Name masterOverlapPaths -Default @())
            draftOverlapSuiteIds=@(Get-VerificationCatalogValue -Value $draft -Name overlapSuiteIds -Default @())
            draftNote=$(if ($draft.path) { 'Agent: complete this draft yourself; do not hand it to the user, who answers only unclear requirements. Its candidates do not run by default: compare changedMethods with each expectedResult and move to checks, with your reason, only what this edit can change. Keep its taskId and criteria, replace every DRAFT reason, give each path a sufficient check, add the task description, source and criteria, then pass it as -VerificationEvidencePath. Observations made after the last load are recorded with one complete-one-off-proof file; do not write a test only to have proof.' } else { "No draft: $($draft.issue) Prepare the plan manually." })
            systemCoveredPaths=[pscustomobject]@{acceptedMasterCommit=$system.acceptedMasterCommit;importedPaths=$system.importedPaths;verificationOwnerPaths=$system.verificationOwnerPaths;platformPaths=$system.platformPaths;reason='No impact decision: master input is the accepted base and the verification owner selects nothing by itself; overlaps with branch changes are marked in the draft.'}
            taskId=(Get-VerificationCatalogValue -Value $previous -Name taskId -Default '')
            criteria=@(Get-VerificationCatalogValue -Value $previous -Name criteria -Default @())
            requirementPaths=@(Get-VerificationCatalogValue -Value $previous -Name requirements -Default @() | ForEach-Object path)
        }
    }
    $full = Resolve-ProjectPath $EvidencePath
    $relative = Get-VerificationRepoRelativePath -Path $full
    $previous = Read-VerificationChange
    $plan = Read-VerificationChangePlan -Path $full -Previous $previous
    if ($null -ne $previous -and [string]$previous.taskId -cne [string]$plan.taskId -and -not [bool](Get-VerificationChangeTaskAssessment -Change $previous).accepted) {
        throw 'VERIFICATION_CHANGE_TASK_PENDING: finish or explicitly resolve the previous task acceptance; a new task name cannot discard its remaining criteria.'
    }
    $lineEndingRepairs = @(Repair-OneCSourceLineEndings)
    $base = Get-VerificationChangeBaseTree -State $state -Previous $previous
    $tree = Get-VerificationSelectionEffectiveTree
    $changed = @(Get-VerificationSelectionChangedPaths -BaseTree $base -CurrentTree $tree)
    $target = Get-VerificationChangeTarget -State $state
    $checks = @(Get-VerificationChangeChecks -Plan $plan)
    foreach ($known in @(Get-VerificationCatalogOneOffObligations)) {
        $current = @($checks | Where-Object id -eq $known.id)
        if ($current.Count -gt 0 -and ((Get-VerificationOneOffObligationHash -Obligation $current[0]) -cne (Get-VerificationOneOffObligationHash -Obligation $known))) {
            throw 'VERIFICATION_CHANGE_EXISTING_CHECK_CHANGED: a current plan cannot silently redefine an existing one-off obligation.'
        }
    }
    $coverage = @($plan.paths)
    $system = Get-VerificationChangeSystemInput -ChangedPaths $changed -CurrentTree $tree
    foreach ($path in $changed) {
        $entry = @($coverage | Where-Object { [string]$_.path -ceq $path })
        if ($entry.Count -eq 0 -and $path -cin $system.paths) { continue }
        if ($entry.Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$entry[0].reason)) {
            throw "VERIFICATION_CHANGE_PATH_PENDING: '$path' needs one impact decision, reason and sufficient checkIds; update the plan and repeat begin-verification-change."
        }
        if (([string]$entry[0].reason).TrimStart().StartsWith('DRAFT:', [StringComparison]::OrdinalIgnoreCase)) {
            throw "VERIFICATION_CHANGE_DRAFT_UNREVIEWED: '$path' still has the helper's DRAFT reason; replace it with your impact decision and repeat begin-verification-change."
        }
        $ids = @($entry[0].checkIds)
        $declared = "Declared check ids: $((@($checks.id) | ForEach-Object { "'$_'" }) -join ', ')."
        $covering = @($checks | Where-Object { @($_.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $path -Pattern $_ }).Count -gt 0 } | ForEach-Object { "'$($_.id)'" })
        $coveringText = if ($covering.Count -gt 0) { "Checks whose inputPaths cover it: $($covering -join ', ')." } else { 'No declared check has inputPaths that cover it; declare one.' }
        if ($ids.Count -eq 0) {
            throw "VERIFICATION_CHANGE_PATH_UNCOVERED: '$path' lists no checkIds. $coveringText $declared"
        }
        $unknown = @($ids | Where-Object { $_ -notin @($checks.id) })
        if ($unknown.Count -gt 0) {
            throw "VERIFICATION_CHANGE_CHECK_UNKNOWN: '$path' references undeclared check ids $((@($unknown) | ForEach-Object { "'$_'" }) -join ', '). $declared"
        }
        foreach ($id in $ids) {
            $check = @($checks | Where-Object id -eq $id)[0]
            if (@($check.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $path -Pattern $_ }).Count -eq 0) {
                throw "VERIFICATION_CHANGE_PATH_UNCOVERED: '$id' does not cover '$path'. $coveringText"
            }
        }
    }
    if (@($coverage | Where-Object { [string]$_.path -cnotin $changed }).Count -gt 0) {
        throw 'VERIFICATION_CHANGE_SCOPE_CHANGED: path decisions must describe exactly the helper-owned unaccepted delta, including deletions and uncommitted edits.'
    }
    # Retained coverage runs only by decision. A suite the plan leaves out is
    # reported as not selected; it needs no disposition.
    $suiteCatalog = Read-VerificationSuiteCatalog -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaVerificationFeaturesPath))
    $acceptance = @(Get-VerificationChangeAcceptanceSuiteIds -Catalog $suiteCatalog)
    $dispositions = @(Get-VerificationCatalogValue -Value $plan -Name 'retainedDispositions' -Default @())
    $notAcceptance = @($dispositions | ForEach-Object { [string]$_.suiteId } | Where-Object { $_ -and $_ -cnotin $acceptance } | Sort-Object -Unique)
    if ($notAcceptance.Count -gt 0) {
        throw "VERIFICATION_CHANGE_SUITE_INVALID: retainedDispositions name $((@($notAcceptance) | ForEach-Object { "'$_'" }) -join ', '), which are not retained acceptance suites. Remove them: a check never selects an explicit diagnostic suite, so it needs no decision."
    }
    $runSuites = @(Get-VerificationDeclaredSuiteIds ([pscustomobject]@{ checks = $checks; retainedDispositions = $dispositions }))
    $contradictory = @($dispositions | Where-Object { $_.decision -eq 'unaffected' -and [string]$_.suiteId -cin $runSuites } | ForEach-Object { "'$($_.suiteId)'" } | Sort-Object -Unique)
    if ($contradictory.Count -gt 0) {
        # It would not run, while its old receipt closed the criteria naming it.
        throw "VERIFICATION_CHANGE_SUITE_CONTRADICTORY: the plan both runs and excludes $($contradictory -join ', '). Remove the unaffected disposition to run the suite, or remove its check and give its paths and criteria another sufficient check; then repeat begin-verification-change."
    }
    $requirements = @(New-VerificationArtifactReferences -Paths @(Get-VerificationCatalogValue -Value $plan -Name requirementPaths -Default @() | ForEach-Object { Resolve-ProjectPath ([string]$_) }))
    if ($null -ne $previous -and [string]$previous.taskId -ceq [string]$plan.taskId) {
        $oldPaths = @($previous.requirements | ForEach-Object path)
        if (@($oldPaths | Where-Object { $_ -notin @($requirements.path) }).Count -gt 0) {
            throw 'VERIFICATION_CHANGE_REQUIREMENTS_OMITTED: preserve the referenced task requirements; a new plan cannot hide acceptance by changing documents.'
        }
    }
    if (($requirements.Count -eq 0 -and ([string]::IsNullOrWhiteSpace([string](Get-VerificationCatalogValue -Value $plan -Name taskDescription -Default '')) -or [string]::IsNullOrWhiteSpace([string](Get-VerificationCatalogValue -Value $plan -Name sourceReference -Default '')))) -or @($plan.criteria).Count -eq 0) { throw 'VERIFICATION_CHANGE_ACCEPTANCE_MISSING: reference existing task requirements and list every acceptance criterion, including pending ones.' }
    $sameTask = $null -ne $previous -and [string]$previous.taskId -ceq [string]$plan.taskId
    $previousCriteria = @(if ($sameTask) { Get-VerificationCatalogValue -Value $previous -Name 'criteria' -Default @() })
    $acceptedPrevious = if ($sameTask -and $previous.acceptedArtifact) { Read-VerificationChangeAcceptedRecord -Change $previous } else { $null }
    $requiredIds = @($previousCriteria | ForEach-Object { [string]$_.id })
    if ($null -eq $previous) { $requiredIds += @(Get-VerificationCatalogOneOffObligations | ForEach-Object { [string]$_.id }) }
    foreach ($artifact in $requirements) {
        $text = Read-Utf8Text -Path (Resolve-ProjectPath ([string]$artifact.path))
        $requiredIds += @([regex]::Matches($text, '\bAC-\d+\b') | ForEach-Object Value | Select-Object -Unique)
    }
    $criteria = @($plan.criteria)
    $inheritedEvidence = @()
    if (@($criteria.id | Sort-Object -Unique).Count -ne $criteria.Count -or @($requiredIds | Where-Object { $_ -cnotin @($criteria.id) }).Count -gt 0) {
        throw 'VERIFICATION_CHANGE_ACCEPTANCE_INCOMPLETE: preserve every prior and declared AC criterion; omission does not waive acceptance.'
    }
    foreach ($criterion in $criteria) {
        if (-not $criterion.id -or [string]::IsNullOrWhiteSpace([string]$criterion.expectedResult) -or $criterion.decision -notin @('check','pending','unaffected')) {
            throw 'VERIFICATION_CHANGE_CRITERION_INVALID: each criterion needs id, expectedResult and decision=check|pending|unaffected.'
        }
        $prior = @($previousCriteria | Where-Object id -eq $criterion.id)
        $known = @(Get-VerificationCatalogOneOffObligations | Where-Object id -eq $criterion.id)
        if ($known.Count -eq 1 -and ([string]$criterion.expectedResult -cne [string]$known[0].expectedResult -or ($criterion.decision -eq 'check' -and $criterion.id -notin @($criterion.checkIds)))) {
            throw 'VERIFICATION_CHANGE_EXISTING_ACCEPTANCE_CHANGED: preserve the declared expected result and observe that named obligation; an unrelated check cannot close it.'
        }
        if ($prior.Count -eq 1 -and [string]$prior[0].expectedResult -cne [string]$criterion.expectedResult) { throw 'VERIFICATION_CHANGE_REQUIREMENT_CHANGED: do not silently replace an accepted criterion; resolve the requirement change explicitly first.' }
        if ($criterion.decision -eq 'check' -and (@($criterion.checkIds).Count -eq 0 -or @($criterion.checkIds | Where-Object { $_ -notin @($checks.id) }).Count -gt 0)) {
            throw 'VERIFICATION_CHANGE_CRITERION_UNCOVERED: a checked criterion must reference current checkIds.'
        }
        $acceptedCriterion = @(if ($null -ne $acceptedPrevious) { $acceptedPrevious.criteria | Where-Object { $_.id -ceq $criterion.id -and $_.passed -and $_.expectedResult -ceq $criterion.expectedResult } })
        $inherited = $false
        if ($null -eq $previous -and $criterion.decision -eq 'unaffected' -and $known.Count -eq 1) {
            # Initial adoption only: validate the old receipt against unchanged
            # declared inputs and the exact still-loaded target before loading.
            $oldAssessment=Get-VerificationOneOffProofAssessment -Obligation $known[0] -State $state -Treeish $tree
            if ($oldAssessment.passed) {
                $receipt=Read-Utf8Text -Path $oldAssessment.path | ConvertFrom-Json
                $inputs=@($oldAssessment.path,(Resolve-ProjectPath ([string]$receipt.evidencePath)))+@($receipt.artifacts|ForEach-Object{Resolve-ProjectPath ([string]$_.path)})
                $inheritedEvidence+=@(New-VerificationArtifactReferences -Paths $inputs)
                $inherited=$true
            }
        }
        if ($sameTask -and $null -eq $acceptedPrevious -and $criterion.decision -eq 'unaffected' -and $known.Count -eq 1 -and
            $target.identity -and [string]$previous.targetIdentity -ceq $target.identity -and [string]$previous.checkerIdentity -ceq (Get-VerificationChangeCheckerIdentity) -and
            @($previousCriteria | Where-Object { $_.id -ceq $criterion.id -and $_.decision -ceq 'unaffected' }).Count -eq 1) {
            $priorEvidence=@(Get-VerificationCatalogValue -Value $previous -Name inheritedEvidence -Default @())
            $oldPath=Get-VerificationRepoRelativePath -Path (Get-VerificationOneOffProofPath -ObligationId $criterion.id)
            if (@($priorEvidence | Where-Object path -CEQ $oldPath).Count -eq 1 -and
                (Get-VerificationObligationInputIdentity -Obligation $known[0] -Treeish $previous.tree) -ceq (Get-VerificationObligationInputIdentity -Obligation $known[0] -Treeish $tree)) {
                Assert-VerificationArtifactReferences -Artifacts $priorEvidence
                $inheritedEvidence += $priorEvidence
                $inherited=$true
            }
        }
        if ($criterion.decision -eq 'unaffected' -and ([string]::IsNullOrWhiteSpace([string]$criterion.reason) -or (-not $inherited -and ($null -eq $acceptedPrevious -or -not $target.identity -or [string]$acceptedPrevious.targetIdentity -cne $target.identity -or $acceptedCriterion.Count -ne 1)))) {
            throw 'VERIFICATION_CHANGE_REUSE_UNPROVED: unaffected needs an accepted prior criterion and an explicit impact rationale.'
        }
    }
    foreach ($criterion in $criteria) { $criterion | Add-Member -NotePropertyName passed -NotePropertyValue ($criterion.decision -eq 'unaffected') -Force }
    foreach ($decision in @(Get-VerificationCatalogValue -Value $plan -Name 'retainedDispositions' -Default @())) {
        if (-not $decision.suiteId -or $decision.decision -notin @('run','unaffected') -or [string]::IsNullOrWhiteSpace([string]$decision.reason)) { throw 'VERIFICATION_CHANGE_SUITE_INVALID: every retained-suite disposition needs an existing suite, decision and reason.' }
        if (([string]$decision.reason).TrimStart().StartsWith('DRAFT:', [StringComparison]::OrdinalIgnoreCase)) {
            throw "VERIFICATION_CHANGE_DRAFT_UNREVIEWED: suite '$($decision.suiteId)' still has the helper's DRAFT reason; decide run or unaffected and give your reason."
        }
    }
    Assert-VerificationChangeSuiteExclusions -SuiteIds @($dispositions | Where-Object decision -eq 'unaffected' | ForEach-Object { [string]$_.suiteId }) -Catalog $suiteCatalog
    $removedChecks = @(if ($null -ne $previous -and $previous.status -eq 'pending') { $previous.checks | Where-Object { $_.id -notin @($checks.id) } })
    Assert-VerificationChangeRemovedChecks -Checks $removedChecks -Decisions @($plan.removedChecks)
    # The record keeps every observation this change gave up, with its reason.
    $removedRecord = @(
        @(if ($sameTask -and $previous.status -eq 'pending') { Get-VerificationCatalogValue -Value $previous -Name removedChecks -Default @() | Where-Object { [string]$_.id -cnotin @($checks.id) } }) +
        @($removedChecks | Where-Object { Test-VerificationChangeObservedCheck -Check $_ } | ForEach-Object {
            $id = [string]$_.id
            [pscustomobject][ordered]@{ id = $id; expectedResult = [string]$_.expectedResult; reason = ([string]@($plan.removedChecks | Where-Object { [string]$_.id -ceq $id })[0].reason).Trim() }
        })
    )
    $newTests = @(Get-VerificationChangeNewTests -BaseTree $base -CurrentTree $tree)
    Assert-VerificationChangeNewTestReasons -Tests $newTests
    $acceptedArtifact = Get-VerificationCatalogValue -Value $previous -Name 'acceptedArtifact' -Default $null
    $value = [pscustomobject][ordered]@{
        schemaVersion=1; model='change'; taskId=[string]$plan.taskId; status='pending'; runToken=[guid]::NewGuid().ToString('N')
        baseTree=$base; tree=$tree; targetIdentity=$target.identity
        checkerIdentity=(Get-VerificationChangeCheckerIdentity); checks=$checks; paths=$coverage; criteria=$criteria
        requirements=$requirements; planArtifact=@(New-VerificationArtifactReferences -Paths @($full))[0]
        inheritedEvidence=$inheritedEvidence
        retainedDispositions=@(Get-VerificationCatalogValue -Value $plan -Name 'retainedDispositions' -Default @()); priorAcceptedArtifact=$acceptedArtifact; acceptedArtifact=$acceptedArtifact; taskAccepted=$false
    }
    if (-not $target.identity) { $value | Add-Member -NotePropertyName unboundTargetIdentity -NotePropertyValue $target.unbound }
    if (@($system.paths).Count -gt 0) {
        $value | Add-Member -NotePropertyName systemInput -NotePropertyValue ([pscustomobject][ordered]@{acceptedMasterCommit=$system.acceptedMasterCommit;importedPaths=@($system.importedPaths);verificationOwnerPaths=@($system.verificationOwnerPaths)})
        if (@($system.platformPaths).Count -gt 0) { $value.systemInput | Add-Member -NotePropertyName platformPaths -NotePropertyValue @($system.platformPaths) }
    }
    if ($removedRecord.Count -gt 0) { $value | Add-Member -NotePropertyName removedChecks -NotePropertyValue $removedRecord }
    if ($null -ne $CarriedFrom) { $value | Add-Member -NotePropertyName carriedFrom -NotePropertyValue $CarriedFrom }
    $value | Add-Member -NotePropertyName scopeIdentity -NotePropertyValue (Get-VerificationChangeScopeIdentity -Change $value)
    Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value (($value | ConvertTo-Json -Depth 16) + "`n")
    # Reported only; the persisted record and its scope identity stay unchanged.
    $value | Add-Member -NotePropertyName lineEndingRepairedPaths -NotePropertyValue $lineEndingRepairs
    $value | Add-Member -NotePropertyName removedCheckIds -NotePropertyValue @($removedChecks | ForEach-Object { [string]$_.id })
    $value | Add-Member -NotePropertyName notSelectedSuiteIds -NotePropertyValue @(Get-VerificationChangeCoveringSuiteIds -Catalog $suiteCatalog -ChangedPaths @($changed | Where-Object { $_ -cnotin $system.paths }) | Where-Object { $_ -cnotin $runSuites })
    $sameReasons = @(@($plan.checks | Where-Object { (Get-VerificationCatalogValue -Value $_ -Name suiteId -Default '') -or (Get-VerificationCatalogValue -Value $_ -Name groupId -Default '') }) + @($dispositions | Where-Object decision -eq 'run') |
        Group-Object { ([string]$_.reason -replace '\s+', ' ').Trim() } | Where-Object { $_.Name -and $_.Count -gt 1 -and $_.Name -notlike 'Required:*' } | ForEach-Object {
            (@($_.Group | ForEach-Object { "$(Get-VerificationCatalogValue -Value $_ -Name suiteId -Default '')$(Get-VerificationCatalogValue -Value $_ -Name groupId -Default '')" }) -join ', ') })
    $sameRetention = @($newTests | Group-Object { ($_.reason -replace '\s+', ' ').Trim() } | Where-Object Count -gt 1 | ForEach-Object { @($_.Group | ForEach-Object { $_.id }) -join ', ' })
    $value | Add-Member -NotePropertyName planWarnings -NotePropertyValue @(
        @($sameReasons | ForEach-Object { "One reason repeats for $_`: decide each separately and drop those whose expected result this edit cannot change." }) +
        @($sameRetention | ForEach-Object { "One retentionReason repeats for the new tests $_`: name for each the future edit that can break it, or delete the test and keep a one-off check." }))
    try {
        $scope = Get-VerificationDeclaredVanessaScope -Catalog $suiteCatalog -Change $value -State $state
        if ($scope) { $value | Add-Member -NotePropertyName declaredVanessaScope -NotePropertyValue $scope }
    } catch { Write-Verbose "Optional Vanessa history unavailable: $($_.Exception.Message)" }
    return $value
}

function Get-VerificationChangeRebindAssessment {
    # The only owner of automatic re-registration: allowed solely when the tree
    # changed and the agent's unchanged plan still decides exactly the current
    # delta. Everything else keeps VERIFICATION_CHANGE_STALE and its continuation.
    param([Parameter(Mandatory=$true)][object]$Change, [Parameter(Mandatory=$true)][object]$State)
    $tree = Get-VerificationSelectionEffectiveTree
    $result = [pscustomobject]@{eligible=$false; tree=$tree; reason=''}
    if ([string]$Change.tree -ceq $tree) { $result.reason='tree unchanged'; return $result }
    if ($null -ne (Get-VerificationCatalogValue -Value $Change -Name carriedFrom -Default $null)) { $result.reason='the carried plan was derived from other sources'; return $result }
    if ([string]$Change.status -cne 'pending') { $result.reason="change status is '$([string]$Change.status)'"; return $result }
    if ([string]$Change.checkerIdentity -cne (Get-VerificationChangeCheckerIdentity)) { $result.reason='verification assessor changed'; return $result }
    try {
        Assert-VerificationArtifactReferences -Artifacts @($Change.planArtifact)
        if (@($Change.requirements).Count -gt 0) { Assert-VerificationArtifactReferences -Artifacts @($Change.requirements) }
    } catch { $result.reason='plan or requirement file changed'; return $result }
    $target = Get-VerificationChangeTarget -State $State
    if (([string]$Change.targetIdentity -and [string]$Change.targetIdentity -cne $target.identity) -or
        (-not [string]$Change.targetIdentity -and [string](Get-VerificationCatalogValue -Value $Change -Name unboundTargetIdentity -Default '') -cne $target.unbound)) {
        $result.reason='verification target changed'; return $result
    }
    $base = Get-VerificationChangeBaseTree -State $State -Previous $Change
    $changed = @(Get-VerificationSelectionChangedPaths -BaseTree $base -CurrentTree $tree)
    $planned = @($Change.paths | ForEach-Object { [string]$_.path })
    $system = Get-VerificationChangeSystemInput -ChangedPaths $changed -CurrentTree $tree
    $decided = @($changed | Where-Object { $_ -cin $planned -or $_ -cnotin @($system.paths) })
    if (@($decided | Where-Object { $_ -cnotin $planned }).Count -gt 0 -or @($planned | Where-Object { $_ -cnotin $changed }).Count -gt 0) {
        $result.reason='changed paths differ from the plan paths'; return $result
    }
    $result.eligible = $true
    return $result
}

function Get-VerificationChangeCarryPlan {
    # A refresh that brings only other people's work keeps the accepted result: the
    # branch's own edits are the same, and a check reruns only when its declared
    # inputs changed. Anything undecided returns a reason and the ordinary route.
    param([Parameter(Mandatory=$true)][object]$Change)
    $result = [pscustomobject]@{plan=$null; from=$null; rerun=@(); kept=@(); reason=''}
    $tree = Get-VerificationSelectionEffectiveTree
    $carriedBefore = $null -ne (Get-VerificationCatalogValue -Value $Change -Name carriedFrom -Default $null)
    if ([string]$Change.tree -ceq $tree) { $result.reason='tree unchanged'; return $result }
    if ([string]$Change.status -cne 'accepted' -and -not $carriedBefore) { $result.reason='no accepted result'; return $result }
    if ([string]$Change.checkerIdentity -cne (Get-VerificationChangeCheckerIdentity)) { $result.reason='verification assessor changed'; return $result }
    $accepted = Read-VerificationChangeAcceptedRecord -Change $Change
    $before = [string](Get-VerificationCatalogValue -Value $accepted -Name masterCommit -Default '')
    if ($before -notmatch '^[a-f0-9]{40}$') { $result.reason='the accepted record names no master commit'; return $result }
    $changed = @(Get-VerificationSelectionChangedPaths -BaseTree ([string]$accepted.tree) -CurrentTree $tree)
    $master = Get-VerificationAcceptedMasterInput -ChangedPaths $changed -CurrentTree $tree
    if (-not $master.available -or [string]$master.acceptedCommit -ceq $before) { $result.reason='no new master input'; return $result }
    $system = Get-VerificationChangeSystemInput -ChangedPaths $changed -CurrentTree $tree
    if (@($system.verificationOwnerPaths).Count -gt 0) { $result.reason='the verification owner or its runtime changed'; return $result }

    $scopes = @(Get-VerificationFingerprintScopePaths | ForEach-Object { ([string]$_ -replace '\\','/').Trim('/') } | Where-Object { $_ } | Sort-Object -Unique)
    $metadata = Get-VerificationConfigurationMetadataRoots
    $pathSpec = @($scopes | ForEach-Object { ":(literal)$_" }) + @($metadata.configurationRoots | ForEach-Object { ":(exclude,literal)$_/ConfigDumpInfo.xml" }) +
        @($metadata.extensionRoots | ForEach-Object { ":(exclude,glob)$_/**/ConfigDumpInfo.xml" })
    $work = Get-VerificationSelectionStateRoot
    if ((Get-ItlOwnPatchSha256 -From $before -To ([string]$accepted.tree) -PathSpec $pathSpec -WorkRoot $work) -cne
        (Get-ItlOwnPatchSha256 -From ([string]$master.acceptedCommit) -To $tree -PathSpec $pathSpec -WorkRoot $work)) {
        $result.reason='the changes of the branch itself differ from the accepted ones'; return $result
    }

    # Both sides of one metadata object may interact; a declared check must own them.
    $roots = @(@($metadata.extensionRoots) + @($metadata.configurationRoots) | Where-Object { $_ } | Sort-Object Length -Descending)
    $owner = {
        param([string]$Path)
        foreach ($root in $roots) {
            if (-not $Path.StartsWith("$root/", [StringComparison]::OrdinalIgnoreCase)) { continue }
            $parts = @($Path.Substring($root.Length + 1).Split('/'))
            if ($root -ceq $metadata.primaryExtensionsRoot -and $parts.Count -gt 1) { $root = "$root/$($parts[0])"; $parts = @($parts | Select-Object -Skip 1) }
            return ((@($root) + @($parts | Select-Object -First 2)) -join '/') -replace '\.xml$', ''
        }
        return $Path
    }
    $shared = { param([string]$Path) (Test-VerificationConfigurationMetadataPath -Path $Path -FileName 'Configuration.xml') -or (Test-VerificationConfigurationMetadataPath -Path $Path -FileName 'ConfigDumpInfo.xml') }
    $own = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $masterTree = ([string](Get-GitOutput @('rev-parse', "$($master.acceptedCommit)^{tree}"))).Trim()
    foreach ($path in @(Get-VerificationSelectionChangedPaths -BaseTree $masterTree -CurrentTree $tree)) { if (-not (& $shared $path)) { [void]$own.Add((& $owner $path)) } }
    $covers = { param($Check, [string]$Path) @($Check.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $Path -Pattern $_ }).Count -gt 0 }
    $loadId = 'carried-load'
    $priorChecks = @($accepted.checks | Where-Object { [string]$_.id -cne $loadId })
    foreach ($path in $changed) {
        if ((& $shared $path) -or -not $own.Contains((& $owner $path))) { continue }
        if (@($priorChecks | Where-Object { & $covers $_ $path }).Count -eq 0) { $result.reason="'$path' changed in an object of the branch and no accepted check covers it"; return $result }
    }

    $affected = @($priorChecks | Where-Object {
        (Get-VerificationObligationInputIdentity -Obligation $_ -Treeish ([string]$accepted.tree)) -cne (Get-VerificationObligationInputIdentity -Obligation $_ -Treeish $tree)
    } | ForEach-Object { [string]$_.id })
    # Retained coverage keeps its own receipt; an unchanged one-off observation
    # stays in the accepted record.
    $checks = @($priorChecks | Where-Object { [string]$_.id -cin $affected -or $_.retention -cne 'one-off' -or (Test-VerificationLoadedTargetObligation -Obligation $_) })
    $decide = @($changed | Where-Object { $_ -cnotin @($system.paths) })
    $loadInputs = @(@("$(@($metadata.configurationRoots)[0])/Configuration.xml") + @($decide | Where-Object { & $shared $_ }) | Sort-Object -Unique)
    $load = [pscustomobject]@{id=$loadId;expectedResult='The refreshed configuration loads and updates without new event-log errors';inputPaths=$loadInputs;admissibleProof=@('loaded-target')}
    $reason = "The branch's own changes equal the accepted result; master input $before..$($master.acceptedCommit) leaves the declared inputs unchanged."
    $source = Read-Utf8Text -Path (Resolve-ProjectPath ([string]$accepted.planArtifact.path)) | ConvertFrom-Json
    Assert-VerificationArtifactReferences -Artifacts @($accepted.planArtifact)
    $result.plan = [ordered]@{
        taskId = [string]$accepted.taskId
        taskDescription = [string](Get-VerificationCatalogValue -Value $source -Name taskDescription -Default '')
        sourceReference = [string](Get-VerificationCatalogValue -Value $source -Name sourceReference -Default '')
        requirementPaths = @($accepted.requirements | ForEach-Object { [string]$_.path })
        checks = @(@($checks | ForEach-Object {
            $suite = [string](Get-VerificationCatalogValue -Value $_ -Name suiteId -Default ''); $group = [string](Get-VerificationCatalogValue -Value $_ -Name groupId -Default '')
            $why = if ([string]$_.id -cin $affected) { 'Master input changed the declared inputs of this accepted check.' } else { 'Carried with the accepted result; its declared inputs are unchanged.' }
            if ($suite) { @{suiteId=$suite;reason=$why} } elseif ($group) { @{groupId=$group;reason=$why} } else { $_ }
        }) + @($load))
        paths = @($decide | ForEach-Object {
            $path = $_
            @{path=$path;checkIds=@(@($checks) + @($load) | Where-Object { & $covers $_ $path } | ForEach-Object { [string]$_.id });reason='Master input merged with unchanged own changes; the covering checks observe the result.'}
        })
        criteria = @($accepted.criteria | ForEach-Object {
            $ids = @(Get-VerificationCatalogValue -Value $_ -Name checkIds -Default @())
            if ($_.decision -ceq 'pending') { @{id=$_.id;expectedResult=$_.expectedResult;decision='pending'} }
            elseif (@($ids | Where-Object { $_ -cin $affected }).Count -gt 0) { @{id=$_.id;expectedResult=$_.expectedResult;decision='check';checkIds=@($ids | Where-Object { $_ -cin @($checks.id) })} }
            else { @{id=$_.id;expectedResult=$_.expectedResult;decision='unaffected';reason=$reason} }
        })
        retainedDispositions = @(Get-VerificationCatalogValue -Value $accepted -Name retainedDispositions -Default @())
    }
    $result.from = [pscustomobject][ordered]@{tree=[string]$accepted.tree;masterCommit=$before;acceptedMasterCommit=[string]$master.acceptedCommit}
    $result.rerun = $affected
    $result.kept = @($priorChecks | ForEach-Object { [string]$_.id } | Where-Object { $_ -cnotin $affected })
    return $result
}

function Update-VerificationChangeForCurrentTree {
    # check-dev-branch entry only: repeat the same registration as
    # begin-verification-change -VerificationEvidencePath <unchanged plan>.
    param([Parameter(Mandatory=$true)][object]$State, [string[]]$RepairedPaths = @())
    $change = Read-VerificationChange
    if ($null -eq $change) { return $null }
    $carry = $null
    try {
        $carry = Get-VerificationChangeCarryPlan -Change $change
        if ($null -ne $carry.plan) {
            $path = Join-Path (Get-VerificationSelectionStateRoot) ('changes/carried-' + (Get-VerificationSelectionEffectiveTree) + '.json')
            Write-Utf8TextAtomic -Path $path -Value (($carry.plan | ConvertTo-Json -Depth 12) + "`n")
            $updated = Start-VerificationChange -EvidencePath (Get-VerificationRepoRelativePath -Path $path) -CarriedFrom $carry.from
            Write-Host "Accepted checks carried over master input $($carry.from.masterCommit)..$($carry.from.acceptedMasterCommit): $(if ($carry.kept.Count) { $carry.kept -join ', ' } else { '<none>' }); inputs changed, observed again: $(if ($carry.rerun.Count) { $carry.rerun -join ', ' } else { '<none>' })."
            return $updated
        }
    } catch {
        $carry = [pscustomobject]@{reason=$_.Exception.Message}
    }
    if ([string]$change.status -ceq 'accepted' -and $carry.reason -cne 'tree unchanged') { Write-Host "Accepted checks are not carried: $($carry.reason)." }
    $assessment = Get-VerificationChangeRebindAssessment -Change $change -State $State
    if (-not $assessment.eligible) { return $null }
    $updated = Start-VerificationChange -EvidencePath ([string]$change.planArtifact.path)
    $repaired = @(@($RepairedPaths) + @($updated.lineEndingRepairedPaths) | Where-Object { $_ } | Sort-VerificationIdentityStrings -Unique)
    Write-Host "Verification change plan '$([string]$change.planArtifact.path)' rebound to tree $([string]$updated.tree); line endings restored: $(if ($repaired.Count -gt 0) { $repaired -join ', ' } else { '<none>' })."
    return $updated
}

function Get-VerificationChangeUnsettledSuites {
    param([string[]]$AcceptanceSuiteIds = @())
    $proof = Read-VerificationSelectionProof
    return @(Get-VerificationCatalogValue -Value $proof -Name 'suiteEvidence' -Default @() |
        Where-Object { -not (Test-VerificationSuiteReceiptSettled -Receipt $_) -and [string]$_.id -cin $AcceptanceSuiteIds } | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
}

function Assert-VerificationChangeSuiteExclusions {
    # The only owner of which suites a plan may declare unaffected. Registration
    # and execution share it: an always suite and a suite without a passed
    # receipt (failed at the base or in this change) cannot be planned away.
    param([string[]]$SuiteIds = @(), [Parameter(Mandatory = $true)][object]$Catalog)
    if (@($SuiteIds).Count -eq 0) { return }
    $always = @((Get-VerificationCatalogValue -Value $Catalog -Name suites -Default @()) | Where-Object { $_.purpose -eq 'acceptance' -and (Get-VerificationCatalogValue -Value $_ -Name always -Default $false) } | ForEach-Object { [string]$_.id })
    foreach ($id in $SuiteIds) {
        if ($id -cin $always) { throw "VERIFICATION_CHANGE_ALWAYS_REQUIRED: preserve the always policy of suite '$id'; run its existing coverage before completing this change." }
    }
    foreach ($id in @(Get-VerificationChangeUnsettledSuites -AcceptanceSuiteIds $SuiteIds)) {
        throw "VERIFICATION_CHANGE_UNSETTLED_REQUIRED: suite '$id' has no passed result; run it in this change instead of declaring it unaffected."
    }
}

function Assert-VerificationChangeRemovedChecks {
    # A pending plan may drop retained coverage: it does not run by default, and
    # a failed suite or group stays required by its own receipt. Nothing but the
    # plan remembers a one-off check, so dropping it needs a recorded reason.
    # Its criterion still needs another current check or stays pending.
    param([object[]]$Checks = @(), [object[]]$Decisions = @())
    $blocking = @($Checks | Where-Object { Test-VerificationChangeObservedCheck -Check $_ } | Where-Object {
        $id = [string]$_.id
        $reasons = @($Decisions | Where-Object { [string]$_.id -ceq $id -and -not [string]::IsNullOrWhiteSpace([string]$_.reason) })
        $reasons.Count -ne 1
    } | ForEach-Object { "'$($_.id)'" })
    if ($blocking.Count -gt 0) {
        throw "VERIFICATION_CHANGE_CHECK_PENDING: one-off checks of the pending plan cannot disappear by omission: $($blocking -join ', '). Put them back in checks and observe them, or list each once in removedChecks with its id and the reason this edit no longer needs that observation (a wrong observed result is not one); then repeat begin-verification-change."
    }
}

function Test-VerificationChangeObservedCheck {
    # A one-off check that needs an observation: not retained coverage and not
    # a loaded-target check, which the ordinary check proves itself.
    param([Parameter(Mandatory = $true)][object]$Check)
    foreach ($name in @('suiteId', 'groupId')) { if (Get-VerificationCatalogValue -Value $Check -Name $name -Default '') { return $false } }
    return ((@(Get-VerificationCatalogValue -Value $Check -Name admissibleProof -Default @()) -join ',') -cne 'loaded-target')
}

function Get-VerificationChangeNewTests {
    # Ordinary suites and groups this change adds: present in the working
    # catalogs, absent from those of the change base and of accepted master.
    param([Parameter(Mandatory = $true)][string]$BaseTree, [string]$CurrentTree = '')
    $master = Get-VerificationAcceptedMasterInput -ChangedPaths @() -CurrentTree $CurrentTree
    $sources = @($BaseTree) + @(if ($master.available) { [string]$master.acceptedCommit })
    foreach ($kind in @(
        @{ owner = 'suite'; bound = 'suiteId'; entries = 'suites'; purpose = 'acceptance'; paths = @(Get-VerificationSuiteCatalogPaths) },
        @{ owner = 'YAxUnit group'; bound = 'groupId'; entries = 'groups'; purpose = 'default-fast'; paths = @(Get-YAxUnitSuiteCatalogPaths) }
    )) {
        $known = @(foreach ($path in $kind.paths) {
            foreach ($source in $sources) {
                $text = Get-GitBlobTextAtCommit -Commit $source -RepoPath (Get-VerificationRepoRelativePath -Path $path)
                # An unreadable old catalog names nothing; its entries need a reason.
                $old = try { if ($text) { $text | ConvertFrom-Json -ErrorAction Stop } } catch { $null }
                Get-VerificationCatalogValue -Value $old -Name $kind.entries -Default @() | ForEach-Object { [string](Get-VerificationCatalogValue -Value $_ -Name id -Default '') }
            }
        })
        foreach ($path in @($kind.paths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })) {
            $catalog = Read-Utf8Text -Path $path | ConvertFrom-Json -ErrorAction Stop
            foreach ($entry in @(Get-VerificationCatalogValue -Value $catalog -Name $kind.entries -Default @())) {
                $id = [string](Get-VerificationCatalogValue -Value $entry -Name id -Default '')
                if ($id -in $known -or [string](Get-VerificationCatalogValue -Value $entry -Name purpose -Default '') -cne $kind.purpose) { continue }
                $obligation = @(Get-VerificationCatalogValue -Value $catalog -Name obligations -Default @() | Where-Object { [string](Get-VerificationCatalogValue -Value $_ -Name $kind.bound -Default '') -ceq $id }) | Select-Object -First 1
                $reason = [string](Get-VerificationCatalogValue -Value $obligation -Name retentionReason -Default '')
                if (-not $reason) { $reason = [string](Get-VerificationCatalogValue -Value $entry -Name retentionReason -Default '') }
                [pscustomobject]@{ kind = $kind.owner; id = $id; reason = $reason.Trim(); path = (Get-VerificationRepoRelativePath -Path $path) }
            }
        }
    }
}

function Assert-VerificationChangeNewTestReasons {
    # Keeping a test is a decision about future edits, separate from proving
    # this one. Existing tests and explicit diagnostics need no new decision.
    param([AllowEmptyCollection()][object[]]$Tests = @())
    $missing = @($Tests | Where-Object { -not $_.reason } | ForEach-Object { "$($_.kind) '$($_.id)' in '$($_.path)'" })
    if ($missing.Count -gt 0) {
        throw "VERIFICATION_CHANGE_RETENTION_REASON_MISSING: this change adds saved tests without a reason to keep them: $($missing -join '; '). Add retentionReason to the catalog entry (schema 1: the suite or group; schema 2: its obligation) naming the future edit that can break this behavior. If there is none, delete the test with its entry and prove the result with a one-off check. Then repeat begin-verification-change."
    }
}

function Get-VerificationChangeCoveringSuiteIds {
    param([Parameter(Mandatory = $true)][object]$Catalog, [string[]]$ChangedPaths = @())
    $acceptance = @(Get-VerificationChangeAcceptanceSuiteIds -Catalog $Catalog)
    return @(foreach ($obligation in @(Get-VerificationCatalogValue -Value $Catalog -Name obligations -Default @())) {
        $suiteId = [string](Get-VerificationCatalogValue -Value $obligation -Name suiteId -Default '')
        if ([string]$obligation.retention -cne 'retained' -or $suiteId -cnotin $acceptance) { continue }
        # One match decides; a large branch has thousands of paths.
        $covers = $false
        foreach ($pattern in @($obligation.inputPaths)) {
            foreach ($path in $ChangedPaths) { if (Test-VerificationRepoPathPattern -Path $path -Pattern $pattern) { $covers = $true; break } }
            if ($covers) { break }
        }
        if ($covers) { $suiteId }
    })
}

function Get-VerificationChangeGroupScope {
    # The YAxUnit groups the current change must observe, the same way as its
    # Vanessa suites: groups the plan names, groups whose own test module
    # changed and groups without a passed result. Pending ones have no receipt
    # for their current inputs. $null leaves the complete run to its owner.
    param([Parameter(Mandatory = $true)][object]$State)
    if ((Get-VerificationModel) -ne 'change' -or -not (Test-YAxUnitSuitePresent)) { return $null }
    $change = Read-VerificationChange
    if ($null -eq $change) { return $null }
    $catalog = Read-YAxUnitSuiteCatalog -ModuleFiles @(Get-YAxUnitModuleFiles)
    if (-not $catalog.classificationComplete) { return $null }
    $fast = @($catalog.groups | Where-Object purpose -eq 'default-fast' | ForEach-Object { [string]$_.id })
    $tree = Get-VerificationSelectionEffectiveTree
    $changed = @(Get-VerificationSelectionChangedPaths -BaseTree ([string]$change.baseTree) -CurrentTree $tree)
    $imported = @((Get-VerificationAcceptedMasterInput -ChangedPaths $changed -CurrentTree $tree).importedPaths)
    $receipts = @(Get-VerificationGroupReceipts -State $State)
    $ids = @(
        @($change.checks | ForEach-Object { [string](Get-VerificationCatalogValue -Value $_ -Name groupId -Default '') }) +
        @($catalog.assignments | Where-Object { $_.path -cin $changed -and $_.path -cnotin $imported } | ForEach-Object { [string]$_.groupId }) +
        @($receipts | Where-Object { [string]$_.status -cne 'passed' } | ForEach-Object { [string]$_.id })
    )
    $required = @($fast | Where-Object { $_ -cin $ids })
    $pending = @(foreach ($id in $required) {
        $receipt = @($receipts | Where-Object { [string]$_.id -ceq $id })
        $obligation = @($catalog.obligations | Where-Object { [string](Get-VerificationCatalogValue -Value $_ -Name groupId -Default '') -ceq $id })[0]
        if ($receipt.Count -ne 1 -or -not (Test-VerificationGroupReceiptCurrent -Receipt $receipt[0] -Obligation $obligation -State $State -Tree $tree)) { $id }
    })
    return [pscustomobject]@{ requiredGroupIds = $required; pendingGroupIds = $pending }
}

function Get-VerificationDeclaredSuiteIds {
    param($Change)
    foreach ($check in @($Change.checks)) {
        $suiteId = [string](Get-VerificationCatalogValue -Value $check -Name 'suiteId' -Default '')
        if ($suiteId) { $suiteId }
    }
    foreach ($decision in @($Change.retainedDispositions | Where-Object decision -eq 'run')) { [string]$decision.suiteId }
}

function Get-VerificationDeclaredVanessaScope {
    # Advisory only. Use the existing journal, never a runner, queue or timing
    # threshold. The plan identity must not depend on timing history.
    param($Catalog, $Change, $State)
    if (-not $Catalog.classificationComplete) { return }
    $explicit = @($Catalog.assignments | Where-Object purpose -eq 'explicit' | Select-Object -ExpandProperty suiteId -Unique)
    $ids = @(Get-VerificationDeclaredSuiteIds $Change)
    if (-not $explicit.Count -and -not $ids.Count) { return }
    $files = @($Catalog.assignments | Where-Object { $_.suiteId -cin $ids } | Select-Object -ExpandProperty fullPath -Unique)
    $duration = Get-VerificationDraftFileSeconds -Files $files -History $(if ($files.Count) { Get-ItlCheckFeatureDurations -State $State } else { @{} })
    $known = $duration.known
    $seconds = $duration.seconds
    return [ordered]@{
        declaredFiles = $files.Count
        unknownDurationFiles = $files.Count - $known
        lastRecordedSecondsSum = $(if ($known) { [Math]::Round($seconds, 2) } else { $null })
        explicitSuitesOutsidePlan = $explicit.Count
    }
}

function Get-VerificationChangeRequiredSuites {
    # The acceptance suites the current change must observe. The agent's plan
    # names them (checks by suiteId, run dispositions); the catalog's always
    # policy and a changed branch feature file add to them. Branch start,
    # master input, shared Vanessa support, the verification owner and the
    # pinned runtime are reported, not selected.
    param([Parameter(Mandatory = $true)][object]$Change, [Parameter(Mandatory = $true)][object]$Catalog, [string]$CurrentTree = '')
    $acceptance = @(Get-VerificationChangeAcceptanceSuiteIds -Catalog $Catalog)
    $ids = [Collections.Generic.List[string]]::new()
    foreach ($id in @(Get-VerificationDeclaredSuiteIds $Change)) { $ids.Add($id) }
    $always = @((Get-VerificationCatalogValue -Value $Catalog -Name suites -Default @()) | Where-Object { $_.purpose -eq 'acceptance' -and $_.always } | ForEach-Object { [string]$_.id })
    foreach ($id in $always) { $ids.Add($id) }
    $infrastructure = @()
    if (-not $CurrentTree) { $CurrentTree = Get-VerificationSelectionEffectiveTree }
    $changed = @(Get-VerificationSelectionChangedPaths -BaseTree ([string]$Change.baseTree) -CurrentTree $CurrentTree)
    $imported = @((Get-VerificationAcceptedMasterInput -ChangedPaths $changed -CurrentTree $CurrentTree).importedPaths)
    $catalogRepoPaths = @((Get-VerificationCatalogValue -Value $Catalog -Name catalogPaths -Default @()) | ForEach-Object { Get-VerificationRepoRelativePath -Path $_ })
    $featureRoot = ((Get-VanessaFeaturesPath) -replace '\\', '/').Trim('/')
    foreach ($path in $changed) {
        if ($path -in @(Get-VerificationOwnerPaths)) { $infrastructure += "The verification owner changed at '$path'."; continue }
        if ($path -cin $imported -or $path -in $catalogRepoPaths) { continue }
        $assignment = @((Get-VerificationCatalogValue -Value $Catalog -Name assignments -Default @()) | Where-Object path -eq $path)
        if ($assignment.Count -eq 1) {
            if ($assignment[0].purpose -eq 'acceptance') { $ids.Add([string]$assignment[0].suiteId) }
            continue
        }
        if ($featureRoot -and $path.StartsWith("$featureRoot/", [StringComparison]::OrdinalIgnoreCase)) { $infrastructure += "Shared Vanessa support changed at '$path'." }
    }
    if ((Get-VerificationRelevantDependencyLockFingerprint -Treeish ([string]$Change.baseTree)) -cne (Get-VerificationRelevantDependencyLockFingerprint -Treeish $CurrentTree)) {
        $infrastructure += 'The pinned verification runtime changed.'
    }
    # Shared test support, the verification owner and the runtime are reported
    # only: earlier accepted results stay valid, and suites the plan selects
    # exercise the changed support anyway. The agent decides what else to run.
    $unaffected = @($Change.retainedDispositions | Where-Object decision -eq 'unaffected' | ForEach-Object { [string]$_.suiteId })
    Assert-VerificationChangeSuiteExclusions -SuiteIds $unaffected -Catalog $Catalog
    # A recorded failed or partial suite stays required until it passes.
    foreach ($id in @(Get-VerificationChangeUnsettledSuites -AcceptanceSuiteIds $acceptance)) { $ids.Add($id) }
    $required = @($ids | Where-Object { $_ -cin $acceptance -and $_ -cnotin $unaffected } | Sort-Object -Unique)
    return [pscustomobject]@{ suiteIds = $required; unaffectedSuiteIds = $unaffected; infrastructureReasons = $infrastructure; branchPaths = @($changed | Where-Object { $_ -cnotin $imported }) }
}

function Get-VerificationChangeSelectionPlan {
    param([Parameter(Mandatory = $true)][object]$Plan)
    $change = Read-VerificationChange
    if ($null -eq $change) { return $Plan }
    Assert-VerificationChangeCurrent -Change $change
    if ($Plan.mode -eq 'classification-required') { return $Plan }
    $catalog = Read-VerificationSuiteCatalog -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaVerificationFeaturesPath))
    $acceptance = @(Get-VerificationChangeAcceptanceSuiteIds -Catalog $catalog)
    foreach ($decision in @($change.retainedDispositions)) {
        if ([string]$decision.suiteId -cnotin $acceptance -or $decision.decision -notin @('run','unaffected') -or -not $decision.reason) {
            throw "VERIFICATION_CHANGE_SUITE_INVALID: disposition '$([string]$decision.suiteId)' needs a retained acceptance suite, run|unaffected and impact rationale; update the plan with begin-verification-change -VerificationEvidencePath."
        }
    }
    $required = Get-VerificationChangeRequiredSuites -Change $change -Catalog $catalog -CurrentTree ([string](Get-VerificationCatalogValue -Value $Plan -Name currentTree -Default ''))
    $removed = @(Get-VerificationCatalogValue -Value $change -Name removedChecks -Default @())
    $removedText = if ($removed.Count -gt 0) { " Observations dropped by the agent: $(@($removed | ForEach-Object { "$($_.id) ($($_.reason))" }) -join '; ')." } else { '' }
    if (@($Plan.acceptanceSuiteIds).Count -eq 0) {
        # No retained acceptance suite: keep the selector's own reuse reason.
        $Plan.reason = "$($Plan.reason)$removedText"
        $Plan | Add-Member -NotePropertyName changeRequiredSuiteIds -NotePropertyValue @() -Force
        return $Plan
    }
    # A required suite runs when the cumulative selector found its inputs
    # changed since the last proof or when no passed receipt exists for it.
    $proof = Read-VerificationSelectionProof
    $passed = @(Get-VerificationCatalogValue -Value $proof -Name 'suiteEvidence' -Default @() | Where-Object { Test-VerificationSuiteReceiptSettled -Receipt $_ } | ForEach-Object { [string]$_.id })
    $run = @($required.suiteIds | Where-Object { $_ -cin @($Plan.selectedSuiteIds) -or $_ -cnotin $passed })
    $Plan.selectedSuiteIds = $run
    $Plan.selectedFeatureFiles = @($catalog.assignments | Where-Object { $_.suiteId -in $run } | Select-Object -ExpandProperty fullPath -Unique)
    $Plan.mode = if ($run.Count -eq 0) { 'reuse' } elseif ($run.Count -lt @($Plan.acceptanceSuiteIds).Count) { 'incremental' } else { 'full' }
    $notSelected = @(Get-VerificationChangeCoveringSuiteIds -Catalog $catalog -ChangedPaths $required.branchPaths | Where-Object { $_ -cnotin $required.suiteIds -and $_ -cnotin $required.unaffectedSuiteIds })
    $Plan.reason = "Change plan selects suites: $(if ($required.suiteIds.Count) { $required.suiteIds -join ', ' } else { '<none>' }); running: $(if ($run.Count) { $run -join ', ' } else { '<none>' })." +
        $(if ($required.infrastructureReasons.Count) { ' Reported, not selected: ' + ($required.infrastructureReasons -join ' ') } else { '' }) +
        $(if ($required.unaffectedSuiteIds.Count) { " Excluded by the agent: $($required.unaffectedSuiteIds -join ', ')." } else { '' }) +
        $(if ($notSelected.Count) { " Cover the changed files but not selected: $($notSelected -join ', ')." } else { '' }) +
        $removedText +
        $(if ($null -ne (Get-VerificationCatalogValue -Value $change -Name carriedFrom -Default $null)) { " Carried from the accepted result: $(@($required.suiteIds | Where-Object { $_ -cnotin $run }) -join ', ')." } else { '' })
    $Plan | Add-Member -NotePropertyName changeRequiredSuiteIds -NotePropertyValue @($required.suiteIds) -Force
    return $Plan
}

function Get-VerificationChangeTaskAssessment {
    param([Parameter(Mandatory=$true)][object]$Change)
    $accepted=$null
    if ($Change.status -eq 'accepted' -and $Change.acceptedArtifact) {
        $accepted=Read-VerificationChangeAcceptedRecord -Change $Change -Current
    }
    $remaining = @(if ($null -ne $accepted) { $accepted.criteria | Where-Object { -not $_.passed } | ForEach-Object id }
        else { $Change.criteria | Where-Object decision -ne 'unaffected' | ForEach-Object id })
    return [pscustomobject]@{accepted=($null -ne $accepted -and $remaining.Count -eq 0);remaining=$remaining}
}

function Get-VerificationChangeAssessment {
    param([Parameter(Mandatory = $true)][object]$State, [string]$Fingerprint)
    try {
        $change = Assert-VerificationChangeReady -State $State
        $files = @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaVerificationFeaturesPath))
        $selection=Get-VerificationChangeSelectionPlan -Plan (New-VerificationCumulativeSelectionPlan -ApplicationFeatureFiles $files -YAxUnitVerificationPlanned -RequireObservedReceipts)
        if ($selection.mode -eq 'classification-required' -or @($selection.selectedSuiteIds).Count -gt 0) { throw "VERIFICATION_CHANGE_RETAINED_RUN_DUE: $($selection.reason) Resolve classification and run the normal unfiltered check; current plan preparation cannot substitute for its observed retained result." }
        # Suites outside the change's required set belong to the accepted base.
        $assessment = Get-VerificationCumulativeProofAssessment -State $State -Fingerprint $Fingerprint -OneOffOverride @($change.checks | Where-Object retention -eq 'one-off') -RequiredSuiteIds @($selection.changeRequiredSuiteIds)
        $task=Get-VerificationChangeTaskAssessment -Change $change
        $assessment | Add-Member -NotePropertyName taskAccepted -NotePropertyValue ([bool]$task.accepted) -Force
        $assessment | Add-Member -NotePropertyName acceptanceRemaining -NotePropertyValue @($task.remaining) -Force
        return $assessment
    } catch {
        return [pscustomobject]@{passed=$false;issues=@($_.Exception.Message);oneOffIssues=@();taskAccepted=$false;acceptanceRemaining=@()}
    }
}

function Complete-VerificationChange {
    if ((Get-VerificationModel) -cne 'change') { throw 'VERIFICATION_CHANGE_MODEL: completion belongs to the change model.' }
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation 'complete-verification-change'
    Assert-ItlNoPendingCompilation $state
    $assessment = Get-VerificationChangeAssessment -State $state -Fingerprint (Get-VerificationFingerprint)
    if (-not $assessment.passed) { throw "VERIFICATION_CHANGE_PENDING: $(@($assessment.issues + $assessment.oneOffIssues) -join '; '). Satisfy the missing current check, then repeat complete-verification-change; do not restart successful checks." }
    $change = Read-VerificationChange
    if ($change.status -eq 'accepted') {
        $completed = Read-VerificationChangeAcceptedRecord -Change $change -Current
        if ($null -ne $completed) { return [pscustomobject]@{model='change';changeStatus='accepted';taskId=$completed.taskId;taskAccepted=[bool]$completed.taskAccepted;remaining=@($completed.criteria | Where-Object { -not $_.passed } | ForEach-Object id)} }
    }
    foreach ($criterion in @($change.criteria)) {
        $criterion | Add-Member -NotePropertyName passed -NotePropertyValue ($criterion.decision -in @('check','unaffected')) -Force
    }
    $archived = @()
    $allInputs = @((Resolve-ProjectPath ([string]$change.planArtifact.path))) + @($change.requirements | ForEach-Object { Resolve-ProjectPath ([string]$_.path) }) +
        @(Get-VerificationCatalogValue -Value $change -Name inheritedEvidence -Default @() | ForEach-Object { Resolve-ProjectPath ([string]$_.path) })
    foreach ($check in @($change.checks)) {
        if (Test-VerificationLoadedTargetObligation -Obligation $check) { continue }
        if ($check.retention -eq 'one-off') {
            $proofPath = Get-VerificationOneOffProofPath -ObligationId ([string]$check.id)
            $proof = Read-Utf8Text -Path $proofPath | ConvertFrom-Json
            $inputs = @($proofPath, (Resolve-ProjectPath ([string]$proof.evidencePath))) + @($proof.artifacts | ForEach-Object { Resolve-ProjectPath ([string]$_.path) })
        } elseif ((Get-VerificationCatalogValue -Value $check -Name 'suiteId' -Default '')) {
            $proofPath = Join-Path (Get-VerificationSelectionStateRoot) 'proof.json'
            $proof = @(Read-VerificationSelectionProof | ForEach-Object suiteEvidence | Where-Object id -eq $check.suiteId)[0]
            $inputs = @($proofPath) + @($proof.artifacts | ForEach-Object { Resolve-ProjectPath ([string]$_.path) })
        } else {
            # A complete run and a run of the selected groups settle the same receipt.
            $proofPath = Join-Path (Get-VerificationSelectionStateRoot) ('changes/' + [string]$change.runToken + "/yaxunit-$($check.groupId).json")
            $proof = @(Get-VerificationGroupReceipts -State $state | Where-Object { [string]$_.id -ceq [string]$check.groupId -and [string]$_.status -ceq 'passed' })[0]
            if ($null -eq $proof) { $proof = Get-StateValue -State (Get-StateValue -State $state -Name 'lastVerificationComponentEvidence' -Default $null) -Name yaxunit -Default $null }
            Write-Utf8TextAtomic -Path $proofPath -Value ($proof | ConvertTo-Json -Depth 10)
            $inputs = @($proofPath) + @($proof.artifacts | ForEach-Object { Resolve-ProjectPath ([string]$_.path) })
        }
        $allInputs += $inputs
    }
    foreach ($inputPath in @($allInputs | Select-Object -Unique)) {
            $hash=(Get-FileHash -LiteralPath $inputPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $copy=Join-Path (Get-VerificationSelectionStateRoot) ('changes/' + [string]$change.runToken + '/' + $hash + '.evidence')
            [IO.Directory]::CreateDirectory((Split-Path -Parent $copy)) | Out-Null
            [IO.File]::Copy($inputPath, $copy, $true)
            if ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'VERIFICATION_CHANGE_ARCHIVE_CHANGED: preserve the original artifacts and repeat completion.' }
            $archived += @(New-VerificationArtifactReferences -Paths @($copy))
    }
    $change | Add-Member -NotePropertyName observedArtifacts -NotePropertyValue $archived -Force
    # The next refresh compares the branch's own changes against this ancestor.
    $master=Get-VerificationAcceptedMasterInput -ChangedPaths @() -CurrentTree ([string]$change.tree)
    if ($master.available) { $change | Add-Member -NotePropertyName masterCommit -NotePropertyValue ([string]$master.acceptedCommit) -Force }
    $change.status='accepted'
    $change.taskAccepted=@($change.criteria | Where-Object { -not $_.passed }).Count -eq 0
    $history = Join-Path (Get-VerificationSelectionStateRoot) ('changes/' + [string]$change.runToken + '.json')
    Write-Utf8TextAtomic -Path $history -Value (($change | ConvertTo-Json -Depth 16) + "`n")
    # write-tree objects from an uncommitted accepted increment are otherwise
    # unreachable. One local ref per worktree pins the authoritative latest base.
    $sourceRef='refs/itl/verification-change/' + (Get-VerificationSelectionSha256 -Text (Get-FullPathNormalized $script:ProjectRoot))
    Invoke-Git @('update-ref','--create-reflog',$sourceRef,[string]$change.tree)
    $change.acceptedArtifact=@(New-VerificationArtifactReferences -Paths @($history))[0]
    Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value (($change | ConvertTo-Json -Depth 16) + "`n")
    $result = [pscustomobject]@{model='change';changeStatus='accepted';taskId=$change.taskId;taskAccepted=$change.taskAccepted;remaining=@($change.criteria | Where-Object { -not $_.passed } | ForEach-Object id)}
    # Information before hand-over, never a condition of acceptance.
    $outdated = @((Get-ItlBranchSuiteCoverageSummary -State $state).outdated)
    if ($outdated.Count -gt 0) {
        $result | Add-Member -NotePropertyName outdatedCoverage -NotePropertyValue $outdated
        $result | Add-Member -NotePropertyName outdatedCoverageNote -NotePropertyValue 'The area of these suites and groups changed after their last pass. Before handing over the whole task run only those whose expected result the later edits could change; a complete run needs the user''s request.'
    }
    return $result
}
