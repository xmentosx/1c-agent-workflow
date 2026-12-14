BeforeAll { . (Join-Path $PSScriptRoot 'WorkflowUpdateRollback.TestSupport.ps1') }

Describe 'Scoped reconciliation of an interrupted post-copy stage' {
    It 'reviews a later activation separately and keeps it when abandoning the old transaction' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Активация ветки после установки') -PendingInterruption -Branch 'itldev/recovery'
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Set-RollbackSourceFixture
        $pending = Get-WorkflowUpdatePendingSnapshot
        $envPath = Join-Path $fixture.root '.dev.env'
        $activationState = [pscustomobject]@{ devBranch='itldev/recovery'; infoBaseKind='file'; devBranchInfoBasePath=(Join-Path $fixture.root 'База 1С') }
        Mock Read-DevBranchState { $activationState }
        $before = @($pending.snapshot.records | Where-Object relativePath -eq '.dev.env')[0]
        [IO.File]::Copy($before.backupPath, $envPath, $true)
        Sync-DevBranchContextToDotEnv -State $activationState
        { Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot) } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REQUIRED*'
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        $report = Get-Content -LiteralPath $status.reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $activation = $report.paths | Where-Object relativePath -eq '.dev.env'
        $activation.branchEvidence.owner | Should -Be 'branch-context'
        $decisionPath = Join-Path $fixture.root '.agent-1c/snapshots/decision.json'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        $decision = Get-Content -LiteralPath $decisionPath -Raw -Encoding UTF8 | ConvertFrom-Json
        ($decision.paths | Where-Object relativePath -eq '.dev.env').decision = 'preserve-confirmed-branch-output'
        [IO.File]::WriteAllText($decisionPath, ($decision | ConvertTo-Json -Depth 8))
        Sync-DevBranchContextToDotEnv -State $activationState
        { Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_CHANGED*.dev.env*'
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        $decision = Get-Content -LiteralPath $decisionPath -Raw -Encoding UTF8 | ConvertFrom-Json
        ($decision.paths | Where-Object relativePath -eq '.dev.env').decision = 'preserve-confirmed-branch-output'
        [IO.File]::WriteAllText($decisionPath, ($decision | ConvertTo-Json -Depth 8))
        $activated = [IO.File]::ReadAllText($envPath)
        Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath
        Abandon-PendingWorkflowBranchUpdate -SnapshotId $fixture.id
        [IO.File]::ReadAllText($envPath) | Should -BeExactly $activated
        [IO.File]::ReadAllText((Join-Path $fixture.root 'AGENT-INSTALL.md')) | Should -BeExactly 'old package'
    }

    It 'reuses local catalog receipts, rejects a touched config, and restores package bytes with the full MCP write retained' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Записи MCP после установки') -PendingInterruption -Branch 'itldev/catalog' -CatalogBranchOutputs
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Set-RollbackSourceFixture
        . Import-ItlProductProject
        $name = 'itl-ref-example-code-abcdef123456'
        $reference = [pscustomobject]@{ name=$name;url='https://example.invalid/mcp';enabled=$false }
        $clients = @('claude-code','codex','cursor')
        $requests = @($clients | ForEach-Object { [pscustomobject]@{client=$_;owner='vibecoding1c';endpoints=@($reference)} })
        Write-ItlClientMcpEndpointSet -Requests $requests | Out-Null
        $proof = Get-ItlProductProjectClientProof -Requests $requests
        $context = @{catalogRevision=('a' * 40);referenceIntents=@($reference)}
        $applied = @{
            schemaVersion=1; projectRoot=$fixture.root; configurationState='configured';catalogRevision=$context.catalogRevision
            context=$context; contextHash=(Get-ItlCatalogHash $context);proof=$proof
            noOpInputs=(Get-ItlProductProjectNoOpInputs $proof)
        }
        Write-ItlProductProjectRecord applied $applied
        { Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot) } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REQUIRED*'
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        $report = Get-Content -LiteralPath $status.reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $catalogRows = @($report.paths | Where-Object { $_.branchEvidence -and $_.branchEvidence.owner -eq 'product-catalog' })
        $catalogRows.Count | Should -Be 4
        $decisionPath = Join-Path $fixture.root '.agent-1c/snapshots/decision.json'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        $decision = Get-Content -LiteralPath $decisionPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($row in $decision.paths) {
            if ($row.relativePath -in $catalogRows.relativePath) { $row.decision = 'preserve-confirmed-branch-output' }
        }
        [IO.File]::WriteAllText($decisionPath, ($decision | ConvertTo-Json -Depth 8))
        $clientFile = Join-Path $fixture.root '.cursor/mcp.json'
        $savedClient = [IO.File]::ReadAllBytes($clientFile)
        [IO.File]::AppendAllText($clientFile, ' ')
        { Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_CHANGED*'
        [IO.File]::WriteAllBytes($clientFile, $savedClient)
        Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath
        $businessPath = 'src/cf/Модуль.bsl'
        [IO.File]::WriteAllText((Join-Path $fixture.root $businessPath), 'independent staged business edit')
        Invoke-Git @('add','--',$businessPath)
        $businessStage = (Get-GitOutput @('rev-parse',":$businessPath")).Trim()
        $catalogState = [pscustomobject]@{devBranch='itldev/catalog';devBranchKind='configuration'}
        Mock Read-DevBranchState { $catalogState }
        Mock Assert-WorkflowUpdateDevelopmentBranchRoot {}
        Mock Add-WorkflowDotEnvPolicySnapshotPaths {}
        Mock Set-ItlOnDemandMcpSemanticReloadRequiredAction {}
        Mock Invoke-WorkflowPackageFilePostCopy {
            $other = [pscustomobject]@{ name='ordinary';url='https://example.invalid/ordinary' }
            $request = [pscustomobject]@{client='cursor';owner='vibecoding1c';endpoints=@($other)}
            Write-ItlClientMcpEndpointSet -Requests @($request) | Out-Null
            [pscustomobject]@{aiRulesPathsBefore=@();clientSurfacePathsBefore=@()}
        }
        $candidate = Resolve-WorkflowPackageSource
        $result = Invoke-WorkflowDevelopmentBranchUpdate -Source $candidate
        $result.status | Should -Be 'completed'
        (Read-ItlClientMcpEntries -Client cursor).Contains($name) | Should -BeTrue
        (Read-ItlClientMcpEntries -Client cursor).Contains('ordinary') | Should -BeTrue
        (Get-GitOutput @('rev-parse',":$businessPath")).Trim() | Should -BeExactly $businessStage
        Restore-CompletedWorkflowUpdate -SnapshotId $fixture.id
        (Get-GitOutput @('rev-parse',":$businessPath")).Trim() | Should -BeExactly $businessStage
        foreach ($row in $catalogRows) {
            (Get-WorkflowUpdatePathState -RelativePath $row.relativePath) | Should -BeExactly $row.observedState
        }
        [IO.File]::ReadAllText((Join-Path $fixture.root 'AGENT-INSTALL.md')) | Should -BeExactly 'old package'
    }

    It 'preserves ambiguous bytes and acknowledges reviewed helper outputs without changing business staging or HEAD, then resumes the original owner' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Прерванный post-copy с пробелом') -PendingInterruption
        $business = Join-Path $fixture.root 'src/cf/Модуль.bsl'
        [IO.File]::WriteAllText($business, 'business staged', [Text.UTF8Encoding]::new($false))
        & git -C $fixture.root add -- 'src/cf/Модуль.bsl'
        $staged = (& git -C $fixture.root rev-parse ':src/cf/Модуль.bsl').Trim()
        [IO.File]::WriteAllText($business, 'business unstaged', [Text.UTF8Encoding]::new($false))
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Set-RollbackSourceFixture
        { Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot) } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REQUIRED*'
        $script:RunRequiredAction | Should -Match ([regex]::Escape('-Recovery status -SnapshotId ' + $fixture.id))
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        $status.changedPathCount | Should -Be 2
        $report = Get-Content -LiteralPath $status.reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
        [IO.File]::ReadAllText(($report.paths | Where-Object relativePath -eq '.dev.env').currentPath) | Should -Be "CAVEMAN=auto`n"
        [IO.File]::ReadAllText(($report.paths | Where-Object relativePath -eq '.dev.env').beforePath) | Should -Be "CAVEMAN=On`n"
        $decisionPath = Join-Path $fixture.root '.agent-1c/snapshots/decision.json'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath
        Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot)
        Get-CurrentCommit | Should -Be $fixture.beforeHead
        [IO.File]::ReadAllText($business) | Should -Be 'business unstaged'
        (& git -C $fixture.root rev-parse ':src/cf/Модуль.bsl').Trim() | Should -Be $staged
        Mock Assert-WorkflowPackageUpdateContext {}
        Mock Invoke-Agent1cFreshProcess { [pscustomobject]@{ exitCode = 0 } }
        Mock Assert-WorkflowDevelopmentBranchRolloutComplete {}
        $previousSource = $env:ITL_WORKFLOW_SOURCE_PATH
        try {
            $env:ITL_WORKFLOW_SOURCE_PATH = ''
            Update-WorkflowPackage
        } finally { $env:ITL_WORKFLOW_SOURCE_PATH = $previousSource }
        Should -Invoke Invoke-Agent1cFreshProcess -Times 1 -Exactly
        Get-WorkflowUpdatePendingSnapshot | Should -BeNullOrEmpty
        (Get-WorkflowUpdateRecoveryStatus).retainedCount | Should -Be 1
    }

    It 'refuses an edit after the reviewed report and retains the original receipt and every current byte' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Поздняя правка после review') -PendingInterruption
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Set-RollbackSourceFixture
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        $decisionPath = Join-Path $fixture.root '.agent-1c/snapshots/decision.json'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        $receiptPath = (Get-WorkflowUpdatePendingSnapshot).receiptPath
        $beforeHash = (Get-FileHash -LiteralPath $receiptPath).Hash
        [IO.File]::WriteAllText((Join-Path $fixture.root '.dev.env'), 'later user edit', [Text.UTF8Encoding]::new($false))
        { Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_CHANGED*'
        (Get-FileHash -LiteralPath $receiptPath).Hash | Should -Be $beforeHash
        [IO.File]::ReadAllText((Join-Path $fixture.root '.dev.env')) | Should -Be 'later user edit'
        Get-CurrentCommit | Should -Be $fixture.beforeHead
    }

    It 'rejects incomplete review and tampered report proof before acknowledging the transaction' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Неполный review post-copy') -PendingInterruption
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Set-RollbackSourceFixture
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $fixture.id
        $decisionPath = Join-Path $fixture.root '.agent-1c/snapshots/decision.json'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        $decision = Get-Content -LiteralPath $decisionPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $decision.paths = @($decision.paths | Select-Object -First 1)
        [IO.File]::WriteAllText($decisionPath, ($decision | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        { Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_DECISION_INVALID*'
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        [IO.File]::AppendAllText($status.reportPath, ' ', [Text.UTF8Encoding]::new($false))
        { Complete-WorkflowUpdateReconciliation -SnapshotId $fixture.id -DecisionFile $decisionPath } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REPORT_INVALID*'
        { Assert-WorkflowUpdateSnapshotCurrentState -Pending (Get-WorkflowUpdatePendingSnapshot) } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REQUIRED*'
    }
}

Describe 'Reviewed fork placement interrupted before manifest replacement' {
    BeforeEach {
        $root = Join-Path $TestDrive ('replay ' + [guid]::NewGuid().ToString('N'))
        $relative = '.codex/rules/project-memory.md'
        $rule = Join-Path $root $relative
        $manifestPath = Join-Path $root '.ai-rules.json'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $rule))
        & git -C $root init --quiet -b master
        & git -C $root config user.email 'fixture@example.invalid'
        & git -C $root config user.name 'Fixture'
        $original = 'r63 owned bytes'
        $incoming = 'r64 rendered bytes'
        [IO.File]::WriteAllText($rule,$original)
        $entry = @{source='content/rules/project-memory.md';installedHash=(Get-FileHash $rule).Hash.ToLowerInvariant()}
        if ($case -eq 'user-owned') { $entry.userModified=$true }
        if ($case -eq 'old-drift') { [IO.File]::WriteAllText($rule,'unrecorded old edit') }
        $old = @{version='r63';tools=@('codex');files=@{$relative=$entry}}
        [IO.File]::WriteAllText($manifestPath,($old|ConvertTo-Json -Depth 6))
        & git -C $root add -- $relative '.ai-rules.json'
        & git -C $root commit --quiet -m initial
        . $helperPath -ProjectRoot $root -Action help *> $null
        Set-RollbackSourceFixture
        $pin = @{commit=('b'*40);ref='r64';repo='fixture';compatibilityStatus='passed';isConfigured=$true}
        if ($case -eq 'pending') { $pin.compatibilityStatus='pending' }
        $source = [pscustomobject]@{root=$repoRoot;commit=('b'*40)}
        $snapshot = New-WorkflowUpdateRollbackSnapshot -RelativePaths @($relative,'.ai-rules.json') -SnapshotParent (Join-Path $root '.agent-1c/snapshots/workflow-update')
        $plan = @{manifest=@{dependencies=@{aiRules1c=$pin}}}
        Save-WorkflowUpdateSnapshotReceipt -Snapshot $snapshot -Source $source -Phase prepared -Details @{dependencyPlan=$plan}
        Save-WorkflowUpdateSnapshotReceipt -Snapshot $snapshot -Source $source -Phase post-copy-running
        [IO.File]::WriteAllText($rule,$incoming)
        $hash=(Get-FileHash $rule).Hash.ToLowerInvariant()
        $rendered = @{source=$entry.source;installedHash=$hash}
        if ($case -eq 'other-source') { $rendered.source='content/rules/other.md' }
        if ($case -eq 'different-render') { $rendered.installedHash='0'*64 }
        $fresh = [pscustomobject]@{version='r64';files=[pscustomobject]@{$relative=$rendered}}
        Mock Get-AiRulesBaselineTarget { $pin }
        Mock Get-AiRules1cTools { 'codex' }
        Mock Sync-AiRules1cCheckout { [pscustomobject]@{root='isolated'} }
        Mock Assert-AiRulesMigrationCandidateScope {}
        Mock Get-AiRulesCandidateInstallInventoryCore { $fresh } -ParameterFilter { $RenderedManifest }
        $id=(Split-Path -Leaf $snapshot.root).Substring('itl-workflow-update-rollback-'.Length)
        $decisionPath = Join-Path $root '.agent-1c/snapshots/review.json'
        $status = Get-WorkflowUpdateRecoveryStatus -SnapshotId $id
        Write-ReconciliationDecisionFixture -Status $status -Path $decisionPath
        Complete-WorkflowUpdateReconciliation -SnapshotId $id -DecisionFile $decisionPath
        $pending = Get-WorkflowUpdatePendingSnapshot
        $manifestHash=(Get-FileHash $manifestPath).Hash
    }

    It 'restores only the verified preimage, then requires review after a second interruption' -ForEach @(@{case='exact'}) {
        [IO.File]::ReadAllText($rule) | Should -BeExactly $incoming
        Restore-AiRulesInterruptedPlacement -Pending $pending
        [IO.File]::ReadAllText($rule) | Should -BeExactly $original
        (Get-FileHash $manifestPath).Hash | Should -BeExactly $manifestHash
        { Assert-WorkflowUpdateSnapshotCurrentState -Pending $pending } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_REQUIRED*'
        $second = Get-WorkflowUpdateRecoveryStatus -SnapshotId $id
        Write-ReconciliationDecisionFixture -Status $second -Path $decisionPath
        Complete-WorkflowUpdateReconciliation -SnapshotId $id -DecisionFile $decisionPath
        $again=Get-WorkflowUpdatePendingSnapshot
        Assert-WorkflowUpdateSnapshotCurrentState -Pending $again
        Restore-AiRulesInterruptedPlacement -Pending $again
        [IO.File]::ReadAllText($rule) | Should -BeExactly $original
        Should -Invoke Get-AiRulesCandidateInstallInventoryCore -Exactly -Times 1
    }

    It 'does not claim ambiguous, unconfirmed or changed output: <case>' -ForEach @(
        @{case='user-owned'},@{case='old-drift'},@{case='different-render'},@{case='other-source'},
        @{case='pending'},@{case='legacy'},@{case='changed-manifest'},@{case='changed-backup'}
    ) {
        if ($case -eq 'legacy') { $pending.receipt.PSObject.Properties.Remove('confirmedInstallerOutputs') }
        if ($case -eq 'changed-manifest') { [IO.File]::AppendAllText($manifestPath,' ') }
        if ($case -eq 'changed-backup') {
            $saved = $pending.snapshot.records | Where-Object relativePath -eq $relative
            [IO.File]::WriteAllText($saved.backupPath,'tampered')
        }
        $currentHash=(Get-FileHash $manifestPath).Hash
        Restore-AiRulesInterruptedPlacement -Pending $pending
        [IO.File]::ReadAllText($rule) | Should -BeExactly $incoming
        (Get-FileHash $manifestPath).Hash | Should -BeExactly $currentHash
    }

    It 'does not touch a later user edit even with the original timestamp and size' -ForEach @(@{case='same-stat'}) {
        $time = [IO.File]::GetLastWriteTimeUtc($rule)
        $late = 'x' * $incoming.Length
        [IO.File]::WriteAllText($rule,$late)
        [IO.File]::SetLastWriteTimeUtc($rule,$time)
        Mock Invoke-WorkflowManagedPathReplace { throw 'must not enter replacement' }
        { Restore-AiRulesInterruptedPlacement -Pending $pending } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_CHANGED*'
        Should -Invoke Invoke-WorkflowManagedPathReplace -Times 0
        [IO.File]::ReadAllText($rule) | Should -BeExactly $late
    }

    It 'retains a concurrent edit made after approval at the final rename boundary' -ForEach @(@{case='late'}) {
        $script:realMove = (Get-Command Move-WorkflowManagedPathAtomic).ScriptBlock
        $script:latePath = $rule
        function Move-WorkflowManagedPathAtomic {
            param($SourcePath,$DestinationPath)
            if ($SourcePath -eq $script:latePath) { [IO.File]::WriteAllText($SourcePath,'late owner bytes') }
            & $script:realMove -SourcePath $SourcePath -DestinationPath $DestinationPath
        }
        { Restore-AiRulesInterruptedPlacement -Pending $pending } | Should -Throw '*WORKFLOW_UPDATE_RECONCILIATION_CHANGED*'
        [IO.File]::ReadAllText($rule) | Should -BeExactly 'late owner bytes'
        (Get-FileHash $manifestPath).Hash | Should -BeExactly $manifestHash
    }
}

Describe 'Abandon of a failed uncommitted branch package update' {
    It 'returns only owned paths to their before bytes without the defective candidate, keeps evidence and repeats as a no-op' {
        $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive 'Дефектный кандидат ветки') -PendingInterruption -Branch 'itldev/defect'
        $business = Join-Path $fixture.root 'src/cf/Модуль.bsl'
        [IO.File]::WriteAllText($business, 'business staged', [Text.UTF8Encoding]::new($false))
        & git -C $fixture.root add -- 'src/cf/Модуль.bsl'
        $staged = (& git -C $fixture.root rev-parse ':src/cf/Модуль.bsl').Trim()
        [IO.File]::WriteAllText($business, 'business unstaged', [Text.UTF8Encoding]::new($false))
        . $helperPath -ProjectRoot $fixture.root -Action help *> $null
        Mock Resolve-WorkflowPackageSource { [pscustomobject]@{ root=$repoRoot; commit=('c' * 40); ref='develop'; repo='fixture'; source='path' } }
        Mock Assert-WorkflowUpdateRecordedSource { throw 'the defective candidate checkout must not be required' }
        # Output written after the recorded checkpoint is ambiguous; nothing moves.
        { Abandon-PendingWorkflowBranchUpdate -SnapshotId $fixture.id } | Should -Throw '*WORKFLOW_UPDATE_ROLLBACK_RECONCILIATION_REQUIRED*'
        [IO.File]::ReadAllText((Join-Path $fixture.root 'AGENT-INSTALL.md')) | Should -Be 'new package'
        Get-WorkflowUpdatePendingSnapshot | Should -Not -BeNullOrEmpty
        # The branch owner records the failed state exactly as it does after a post-copy defect.
        $pending = Get-WorkflowUpdatePendingSnapshot
        Save-WorkflowUpdateSnapshotReceipt -Snapshot $pending.snapshot -Source ([pscustomobject]@{ root=$repoRoot; commit=('b' * 40) }) -Phase post-copy-failed
        Abandon-PendingWorkflowBranchUpdate -SnapshotId $fixture.id
        [IO.File]::ReadAllText((Join-Path $fixture.root 'AGENT-INSTALL.md')) | Should -Be 'old package'
        [IO.File]::ReadAllText((Join-Path $fixture.root '.dev.env')) | Should -Be "CAVEMAN=On`n"
        [IO.File]::ReadAllText((Join-Path $fixture.root '.agent-1c/mcp/client-managed.json')) | Should -Be '{"owners":{"old":"keep"}}'
        Get-CurrentCommit | Should -Be $fixture.beforeHead
        [IO.File]::ReadAllText($business) | Should -Be 'business unstaged'
        (& git -C $fixture.root rev-parse ':src/cf/Модуль.bsl').Trim() | Should -Be $staged
        Get-WorkflowUpdatePendingSnapshot | Should -BeNullOrEmpty
        $evidence = Join-Path $fixture.root ('.agent-1c/snapshots/workflow-update/itl-workflow-update-abandoned-' + $fixture.id)
        $result = Get-Content -LiteralPath (Join-Path $evidence 'abandon-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $result.sourceCommit | Should -Be ('b' * 40)
        $result.head | Should -Be $fixture.beforeHead
        Test-Path -LiteralPath (Join-Path $evidence 'transaction.json') -PathType Leaf | Should -BeTrue
        { Abandon-PendingWorkflowBranchUpdate -SnapshotId $fixture.id } | Should -Not -Throw
        (Get-WorkflowUpdateRecoveryStatus).retainedCount | Should -Be 0
    }

    It 'refuses master, committed phases and owned staging before any project byte changes' {
        foreach ($case in @('master', 'branch-commit-ready', 'staged')) {
            $branch = if ($case -eq 'master') { 'master' } else { 'itldev/defect' }
            $fixture = New-WorkflowRollbackFixture -Root (Join-Path $TestDrive ('Отказ отката ' + $case)) -PendingInterruption -Branch $branch
            . $helperPath -ProjectRoot $fixture.root -Action help *> $null
            Mock Resolve-WorkflowPackageSource { [pscustomobject]@{ root=$repoRoot; commit=('c' * 40); ref='develop'; repo='fixture'; source='path' } }
            Mock Assert-WorkflowUpdateRecordedSource {}
            $pending = Get-WorkflowUpdatePendingSnapshot
            $phase = if ($case -eq 'branch-commit-ready') { 'branch-commit-ready' } else { 'post-copy-failed' }
            Save-WorkflowUpdateSnapshotReceipt -Snapshot $pending.snapshot -Source ([pscustomobject]@{ root=$repoRoot; commit=('b' * 40) }) -Phase $phase
            if ($case -eq 'staged') { & git -C $fixture.root add -- 'AGENT-INSTALL.md' }
            $expected = @{ master='*WORKFLOW_UPDATE_ABANDON_SCOPE_INVALID*'; 'branch-commit-ready'='*WORKFLOW_UPDATE_RECONCILIATION_SCOPE_INVALID*'; staged='*WORKFLOW_UPDATE_ABANDON_INDEX_CHANGED*' }[$case]
            { Abandon-PendingWorkflowBranchUpdate -SnapshotId $fixture.id } | Should -Throw $expected
            [IO.File]::ReadAllText((Join-Path $fixture.root 'AGENT-INSTALL.md')) | Should -Be 'new package'
            [IO.File]::ReadAllText((Join-Path $fixture.root '.dev.env')) | Should -Be "CAVEMAN=auto`n"
            Get-WorkflowUpdatePendingSnapshot | Should -Not -BeNullOrEmpty
        }
    }
}
