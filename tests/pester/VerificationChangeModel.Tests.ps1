BeforeAll {
    $helperPath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    function New-ChangeFixture {
        param([string]$Root, [switch]$Retained, [switch]$LegacyOneOff, [switch]$NamedProfiles, [switch]$WithoutCatalog)
        foreach($part in @('.agent-1c','src/cf','tests/features','evidence')) { New-Item -ItemType Directory -Force -Path (Join-Path $Root $part) | Out-Null }
        [IO.File]::WriteAllText((Join-Path $Root '.agent-1c/project.json'),'{}',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $Root '.gitignore'),".agent-1c/verification-selection/`nevidence/`n.dev.env`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $Root '.dev.env'),"ITL_VERIFICATION_MODEL=change`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $Root 'requirements.md'),'AC-01: Current result. AC-02: Web acceptance.',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $Root 'src/cf/current.bsl'),'Procedure Current() EndProcedure',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $Root 'src/cf/other.bsl'),'Procedure Other() EndProcedure',[Text.UTF8Encoding]::new($false))
        if (-not $WithoutCatalog) {
            [IO.File]::WriteAllText((Join-Path $Root 'tests/verification-suites.branch.json'),'{"schemaVersion":2,"suites":[],"obligations":[]}',[Text.UTF8Encoding]::new($false))
        }
        if($LegacyOneOff) {
            $catalog=@{schemaVersion=2;suites=@();obligations=@(@{id='legacy';expectedResult='Legacy result';inputPaths=@('src/cf/other.bsl');admissibleProof=@('runtime-observation');retention='one-off';retentionReason='Previously observed behavior';cadence='explicit'})}
            [IO.File]::WriteAllText((Join-Path $Root 'tests/verification-suites.branch.json'),($catalog|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        }
        if($Retained) {
            [IO.File]::WriteAllText((Join-Path $Root 'tests/features/Existing.feature'),"Функционал: Existing UI`nСценарий: Existing result`nКогда Данные готовы`n",[Text.UTF8Encoding]::new($false))
            if($NamedProfiles) {
                [IO.File]::WriteAllText((Join-Path $Root '.agent-1c/project.json'),'{"vanessaAutomation":{"testClientManifestPath":"tests/vanessa-testclients.json"}}',[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $Root 'tests/vanessa-testclients.json'),'{"schemaVersion":1,"maxConcurrency":1,"profiles":[{"name":"Other"}]}',[Text.UTF8Encoding]::new($false))
                [IO.File]::WriteAllText((Join-Path $Root 'tests/features/Existing.feature'),"Функционал: Existing UI`nСценарий: Existing result`nДано я подключаю профиль TestClient `"Required`"`n",[Text.UTF8Encoding]::new($false))
            }
            $catalog=@{schemaVersion=2;suites=@(@{id='existing';purpose='acceptance';featurePaths=@('tests/features/Existing.feature');ownerPaths=@('src/cf/current.bsl')});obligations=@(@{id='existing-result';expectedResult='Existing result is correct';inputPaths=@('src/cf/current.bsl');admissibleProof=@('vanessa-junit');retention='retained';retentionReason='Existing reusable UI coverage';cadence='affected';suiteId='existing'})}
            [IO.File]::WriteAllText((Join-Path $Root 'tests/verification-suites.branch.json'),($catalog|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        }
        & git -C $Root init -b master *> $null
        & git -C $Root config user.email 'test@example.com'
        & git -C $Root config user.name 'Test User'
        & git -C $Root add -- .
        & git -C $Root commit -qm 'branch baseline'
    }
    function Enter-ChangeFixture {
        param([string]$Root, [scriptblock]$Body)
        & {
            . $helperPath -ProjectRoot $Root -Action help *> $null
            $script:ChangeTestState=[pscustomobject]@{
                stateProjectRoot=$Root;devBranchName='change';safeDevBranchName='change';infoBaseKind='file';devBranchInfoBasePath=(Join-Path $Root 'База 1С')
                toolingInfoBaseGeneration='target';vanessaServiceInfoBaseGeneration='runner';configLoadStatus='passed'
                lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
                lastVerificationStatus='partial';lastVerifiedFingerprint='';enterpriseNormalizationStatus='passed';enterpriseNormalizationProofVersion=1
                yaxunitApplicabilityBaseline=[pscustomobject]@{schemaVersion=1;commit=(Get-CurrentCommit);legacy=$false}
            }
            function Read-DevBranchState { $script:ChangeTestState }
            function Assert-DevelopmentBranchWorktreeContext { param($State,$Operation) }
            function Get-DevBranchResultTransferBaseCommit { param($State) (Get-GitOutput @('rev-list','--max-parents=0','HEAD')).Trim() }
            function Set-CurrentObservation {
                param([string]$Id)
                $draft=Start-VerificationOneOffProof -ObligationId $Id
                Write-Utf8TextAtomic -Path (Join-Path $Root "evidence/$Id.txt") -Value 'Observed expected result'
                $obligation=@(Get-VerificationOneOffObligations | Where-Object id -eq $Id)[0]
                $evidence=@{obligationId=$Id;runToken=$draft.runToken;expectedResult=$obligation.expectedResult;status='passed';proofType='runtime-observation';actualResult='Observed expected result';providerId='test-ui';runnerVersion='1';steps=@(@{action='Read the actual result';actual='Expected value'});artifactPaths=@("evidence/$Id.txt")}
                Write-Utf8TextAtomic -Path (Join-Path $Root "evidence/$Id.json") -Value ($evidence|ConvertTo-Json -Depth 8)
                Complete-VerificationOneOffProof -EvidencePath "evidence/$Id.json" | Out-Null
            }
            function Set-CurrentEventEvidence {
                $fp=Get-VerificationFingerprint
                Write-Utf8TextAtomic -Path (Join-Path $Root 'evidence/event.json') -Value '{"status":"passed","newErrorCount":0,"scanMode":"cursor","cursorScope":"lifecycle-pending"}'
                $receipt=[pscustomobject]@{schemaVersion=1;component='event-log';status='passed';inputFingerprint=$fp;loadedBaseIdentity=(Get-VerificationLoadedBaseIdentity -State $script:ChangeTestState);checkerIdentity=(Get-VerificationOneOffCheckerIdentity -ProofType 'event-log');artifacts=@(New-VerificationArtifactReferences -Paths @((Join-Path $Root 'evidence/event.json')))}
                $script:ChangeTestState|Add-Member -NotePropertyName lastVerificationComponentEvidence -NotePropertyValue ([pscustomobject]@{'event-log'=$receipt}) -Force
            }
            function Write-CurrentPlan {
                param([string]$Id='first',[string]$Path='src/cf/current.bsl',[switch]$ReuseFirst,[switch]$Finish)
                $criteria=@(@{id='AC-01';expectedResult='Current result';decision='check';checkIds=@($Id)},@{id='AC-02';expectedResult='Web acceptance';decision='pending'})
                if($ReuseFirst){$criteria[0]=@{id='AC-01';expectedResult='Current result';decision='unaffected';reason='Only Other changed; Current has no caller or shared state dependency.'}}
                if($Finish){$criteria[1]=@{id='AC-02';expectedResult='Web acceptance';decision='check';checkIds=@($Id)}}
                $plan=@{taskId='feature';requirementPaths=@('requirements.md');checks=@(@{id=$Id;expectedResult="Expected $Id result";inputPaths=@($Path);admissibleProof=@('runtime-observation')});paths=@(@{path=$Path;checkIds=@($Id);reason='Check the changed behavior and its boundary.'});criteria=$criteria;retainedDispositions=@()}
                Write-Utf8TextAtomic -Path (Join-Path $Root "evidence/plan-$Id.json") -Value ($plan|ConvertTo-Json -Depth 10)
                return "evidence/plan-$Id.json"
            }
            & $Body
        }
    }
}

Describe 'Change mode recovery and reuse boundaries' {
    It 'keeps begin and check independent of master after the branch <Origin>' -TestCases @(
        @{Origin='creation'}, @{Origin='refresh'}, @{Origin='fork'}
    ) {
        param($Origin)
        $root = Join-Path $TestDrive "База ветки с пробелом $Origin"
        New-ChangeFixture $root -WithoutCatalog
        $module = Join-Path $root 'src/cf/current.bsl'
        $template = Join-Path $root 'src/cf/Шаблон.xml'
        [IO.File]::WriteAllText((Join-Path $root '.gitattributes'), "src/cf/** -text`n")
        [IO.File]::WriteAllText($module, "base`r`n")
        [IO.File]::WriteAllText($template, "a`r`nb`n")
        & git -C $root add -- .
        & git -C $root commit --quiet --amend --no-edit
        $base = (& git -C $root rev-parse HEAD).Trim()
        & git -C $root branch itldev/change
        [IO.File]::WriteAllText($template, "a`r`nb`r`nc`r`n")
        [IO.File]::WriteAllText($module, "master`n")
        & git -C $root add -- src/cf
        & git -C $root commit --quiet -m 'master changes content and line endings'
        & git -C $root checkout --quiet itldev/change
        [IO.File]::WriteAllText($module, "branch`n")
        & git -C $root add -- src/cf/current.bsl
        & git -C $root commit --quiet -m 'committed branch edit with LF'

        Enter-ChangeFixture $root {
            $state = $script:ChangeTestState
            $state | Add-Member devBranch 'itldev/change'
            @(Repair-OneCSourceLineEndings) | Should -HaveCount 0
            @(Repair-OneCSourceLineEndings -ReferenceCommit $base -CandidatePaths @() -StageChanges) | Should -HaveCount 0
            (& git -C $root write-tree) | Should -Be (& git -C $root rev-parse 'HEAD^{tree}')
            [IO.File]::ReadAllText($module) | Should -BeExactly "branch`n"
            if ($Origin -eq 'refresh') {
                $at = (Get-Date).ToString('o')
                $state | Add-Member lastRefreshAt $at
                $state | Add-Member lastRefreshMasterCommit $base
                $proof = New-DevBranchResultTransferBaseline -State $state -Operation 'refresh-dev-branch' -BaseCommit $base -CompletedHead $base -CompletedAt $at
                $state | Add-Member resultTransferBaseline ([pscustomobject]$proof)
            } elseif ($Origin -eq 'fork') {
                $state | Add-Member forkId 'fork-eol'
                $state | Add-Member forkedFromCommit $base
                $proof = New-DevBranchResultTransferBaseline -State $state -Operation 'fork-dev-branch' -BaseCommit $base -CompletedHead $base
                $state | Add-Member resultTransferBaseline ([pscustomobject]$proof)
            } else {
                $state | Add-Member createdFromCommit $base
            }
            $plan = Write-CurrentPlan
            foreach ($pass in 1..2) {
                Start-VerificationChange -EvidencePath $plan | Out-Null
                [IO.File]::ReadAllText($module) | Should -BeExactly "branch`r`n"
                (& git -C $root hash-object --no-filters -- $template) | Should -Be (& git -C $root rev-parse 'HEAD:src/cf/Шаблон.xml')
            }
            # Exercise the real check preparation with an unstaged edit; stop at the platform boundary.
            [IO.File]::WriteAllText($module, "next branch edit`n")
            function Assert-VerificationClassificationReady { param($Reason,[switch]$RequireVanessa,[switch]$RequireYAxUnit) }
            function Invoke-DevBranchVanessaRuntimeRelease { throw 'Reached platform preflight' }
            { Invoke-DevBranchCheck } | Should -Throw '*Reached platform preflight*'
            [IO.File]::ReadAllText($module) | Should -BeExactly "next branch edit`r`n"
            (& git -C $root hash-object --no-filters -- $template) | Should -Be (& git -C $root rev-parse 'HEAD:src/cf/Шаблон.xml')
        }
    }

    It 'assesses a catalog-free change through real selection and completion: <Fault>' -TestCases @(
        @{Fault='none'; ErrorPattern=''},
        @{Fault='missing-one-off'; ErrorPattern='*VERIFICATION_ONE_OFF_PROOF_PENDING*'},
        @{Fault='failed-one-off'; ErrorPattern='*VERIFICATION_ONE_OFF_PROOF_INVALID*'},
        @{Fault='changed-artifact'; ErrorPattern='*VERIFICATION_ONE_OFF_PROOF_INVALID*'},
        @{Fault='stale-load'; ErrorPattern='*VERIFICATION_LOADED_INPUT_STALE*'},
        @{Fault='unready-load'; ErrorPattern='*VERIFICATION_LOADED_INPUT_UNVERIFIED*'},
        @{Fault='missing-event-log'; ErrorPattern='*VERIFICATION_COMPONENT_PROOF_PENDING*'}
    ) {
        param($Fault, $ErrorPattern)
        $root=Join-Path $TestDrive ('Без каталога ' + $Fault)
        New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Finish) | Out-Null
            if ($Fault -ne 'missing-one-off') { Set-CurrentObservation first }
            if ($Fault -ne 'missing-event-log') { Set-CurrentEventEvidence }
            switch ($Fault) {
                'failed-one-off' {
                    $path=Get-VerificationOneOffProofPath first
                    $receipt=Read-Utf8Text -Path $path | ConvertFrom-Json
                    $receipt.status='failed'
                    Write-Utf8TextAtomic -Path $path -Value ($receipt | ConvertTo-Json -Depth 16)
                }
                'changed-artifact' { Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/first.txt') -Value 'Different observation' }
                'stale-load' { $script:ChangeTestState.lastConfigDesignerFingerprint='outdated' }
                'unready-load' { $script:ChangeTestState.configLoadStatus='failed' }
            }
            # Both entry points must use the actual catalog reader and selector.
            $runnerPlan=Get-ItlVanessaVerificationSelectionPlan
            $directPlan=New-VerificationSelectionPlan -ApplicationFeatureFiles @() -RequireObservedReceipts
            $runnerPlan.mode | Should -BeExactly 'reuse'
            $directPlan.mode | Should -BeExactly $runnerPlan.mode
            $runnerPlan.catalogAvailable | Should -BeFalse
            $directPlan.catalogAvailable | Should -BeFalse
            if ($Fault -eq 'none') {
                $result=Complete-VerificationChange
                $result.changeStatus | Should -BeExactly 'accepted'
                $result.taskAccepted | Should -BeTrue
            } else {
                { Complete-VerificationChange } | Should -Throw $ErrorPattern
                (Read-VerificationChange).status | Should -BeExactly 'pending'
            }
            Test-Path -LiteralPath (Join-Path $root 'tests/verification-suites.branch.json') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $root '.agent-1c/verification-selection/proof.json') | Should -BeFalse
        }
    }

    It 'checks selected Vanessa profiles with a valid change plan before reaching the infobase loader' {
        $root=Join-Path $TestDrive 'План и профиль до загрузки'; New-ChangeFixture $root -Retained -NamedProfiles
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current UI fix'
            $file=Write-CurrentPlan -Id existing-result
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json; $plan.checks=@(@{suiteId='existing';reason='The edit can change the existing result the suite observes.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            $script:ChangeLoadReached=$false
            function Update-DevBranchBase { $script:ChangeLoadReached=$true; throw 'Unexpected load' }
            function Assert-VerificationClassificationReady { param($Reason,[switch]$RequireVanessa,[switch]$RequireYAxUnit) }
            function Invoke-DevBranchVanessaRuntimeRelease { }
            { Invoke-DevBranchCheck } | Should -Throw '*ITL_VANESSA_TESTCLIENT_PROFILES_MISSING*Required*'
            $script:ChangeLoadReached | Should -BeFalse
            (Read-VerificationChange).status | Should -BeExactly 'pending'
        }
    }

    It 'adopts valid unchanged legacy observations without another run and preserves them across pending replanning' {
        $root=Join-Path $TestDrive 'Переход без повторного наблюдения'; New-ChangeFixture $root -LegacyOneOff
        Enter-ChangeFixture $root {
            Set-CurrentObservation legacy
            $oldHash=(Get-FileHash -LiteralPath (Get-VerificationOneOffProofPath legacy)).Hash
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $file=Write-CurrentPlan
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.criteria+=@([pscustomobject]@{id='legacy';expectedResult='Legacy result';decision='unaffected';reason='Other is unchanged and independent of Current.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            @(Get-VerificationOneOffObligations).id | Should -Be @('first')
            # A load and a further current fix do not erase that validated inheritance.
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix refined'
            Start-VerificationChange -EvidencePath $file | Out-Null
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
            (Get-FileHash -LiteralPath (Get-VerificationOneOffProofPath legacy)).Hash | Should -BeExactly $oldHash
            @((Read-VerificationChange).criteria|Where-Object{ $_.id -eq 'legacy' -and $_.passed }).Count | Should -Be 1
        }
    }

    It 'keeps the always policy and only reports shared test support: <kind>' -TestCases @(@{kind='always'},@{kind='full'},@{kind='feature'},@{kind='unsettled'}) {
        param($kind)
        & {
            . (Join-Path (Split-Path -Parent $helperPath) 'lib/agent-1c.verification-change.ps1')
            function Get-VerificationCatalogValue { param($Value,$Name,$Default) $p=$Value.PSObject.Properties[$Name]; if($null -eq $p){$Default}else{$p.Value} }
            function Read-VerificationChange { [pscustomobject]@{baseTree='base';checks=@();retainedDispositions=@([pscustomobject]@{suiteId='existing';decision='unaffected';reason='Unrelated change'})} }
            function Assert-VerificationChangeCurrent { param($Change) }
            function Get-VanessaVerificationFeaturesPath { 'tests/features' }
            function Get-VanessaFeaturesPath { 'tests/features' }
            function Get-VanessaApplicationFeatureFiles { param($FeaturePath) @() }
            function Read-VerificationSuiteCatalog { param($ApplicationFeatureFiles) [pscustomobject]@{suites=@([pscustomobject]@{id='existing';purpose='acceptance';always=($kind -eq 'always')});assignments=@([pscustomobject]@{suiteId='existing';purpose='acceptance';path='tests/features/Existing.feature'});catalogPaths=@()} }
            # 'full': a shared Vanessa step changed; 'feature': the suite's own feature file changed.
            function Get-VerificationSelectionChangedPaths { param($BaseTree,$CurrentTree) switch($kind){'full'{@('tests/features/Libraries/Steps.feature')}'feature'{@('tests/features/Existing.feature')}default{@('src/cf/current.bsl')}} }
            function Get-VerificationAcceptedMasterInput { param($ChangedPaths,$CurrentTree) [pscustomobject]@{importedPaths=@()} }
            function Get-VerificationOwnerPaths { @() }
            function Get-VerificationRelevantDependencyLockFingerprint { param($Treeish) 'same' }
            function Get-VerificationRepoRelativePath { param($Path) $Path }
            # 'unsettled': the suite failed at the adopted base or in this change.
            function Read-VerificationSelectionProof { [pscustomobject]@{suiteEvidence=@([pscustomobject]@{id='existing';status=$(if($kind -eq 'unsettled'){'failed'}else{'passed'})})} }
            function Test-VerificationSuiteReceiptSettled { param($Receipt) [string]$Receipt.status -cin @('passed','attested') }
            $plan=[pscustomobject]@{mode='incremental';reason='';selectedSuiteIds=@('existing');acceptanceSuiteIds=@('existing');currentTree='tree'}
            if ($kind -eq 'always') {
                { Get-VerificationChangeSelectionPlan -Plan $plan } | Should -Throw '*VERIFICATION_CHANGE_ALWAYS_REQUIRED*'
            } elseif ($kind -eq 'unsettled') {
                { Get-VerificationChangeSelectionPlan -Plan $plan } | Should -Throw '*VERIFICATION_CHANGE_UNSETTLED_REQUIRED*'
            } else {
                # A changed shared step is reported; accepted results stay valid
                # and the agent's exclusion stands.
                $required=Get-VerificationChangeRequiredSuites -Change (Read-VerificationChange) -Catalog (Read-VerificationSuiteCatalog -ApplicationFeatureFiles @()) -CurrentTree 'tree'
                @($required.suiteIds).Count | Should -Be 0
                @($required.unaffectedSuiteIds) | Should -Be @('existing')
                if ($kind -eq 'full') { ($required.infrastructureReasons -join ' ') | Should -Match "Shared Vanessa support changed at 'tests/features/Libraries/Steps.feature'" }
                else { @($required.infrastructureReasons).Count | Should -Be 0 }
            }
        }
    }

    It 'previews the complete delta and supports a direct task without a new requirements document' {
        $root=Join-Path $TestDrive 'Прямой фикс без документа'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $script:ChangeTestState.lastVerificationStatus='passed'
            $script:ChangeTestState.lastVerifiedFingerprint=Get-VerificationFingerprint
            $script:ChangeTestState|Add-Member lastVerifiedLoadedBaseIdentity (Get-VerificationLoadedBaseIdentity -State $script:ChangeTestState)
            $legacy=Get-VerificationState -State $script:ChangeTestState
            $legacy.isFreshPassed | Should -BeFalse
            ($legacy.assessmentIssues -join ';') | Should -Match 'VERIFICATION_CHANGE_REQUIRED'
            $script:ChangeLoadReached=$false
            function Update-DevBranchBase { $script:ChangeLoadReached=$true; throw 'Unexpected load' }
            function Get-DevBranchKind { param($State) 'configuration' }
            function Assert-VerificationClassificationReady { param($Reason,[switch]$RequireVanessa,[switch]$RequireYAxUnit) }
            { Invoke-DevBranchCheck } | Should -Throw '*VERIFICATION_CHANGE_REQUIRED*'
            $script:ChangeLoadReached | Should -BeFalse
            $preview=Start-VerificationChange
            @($preview.changedPaths) | Should -Be @('src/cf/current.bsl')
            Test-Path -LiteralPath (Get-VerificationChangePath) | Should -BeFalse
            $file=Write-CurrentPlan
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.checks[0].inputPaths=@('untracked-tools/source.ps1')
            { Get-VerificationChangeChecks -Plan $plan } | Should -Throw '*VERIFICATION_CHANGE_INPUT_SCOPE_REQUIRED*'
            $plan.checks[0].inputPaths=@('src/cf/current.bsl')
            $plan.requirementPaths=@(); $plan.criteria=@($plan.criteria|Where-Object id -eq 'AC-01')
            $plan|Add-Member taskDescription 'Fix the requested current result'; $plan|Add-Member sourceReference 'Named user request for this direct fix'
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath $file | Out-Null
            { Assert-VanessaVerificationPreflight } | Should -Not -Throw
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).taskAccepted | Should -BeTrue
            (Get-VerificationState -State $script:ChangeTestState).isFreshPassed | Should -BeTrue
        }
    }
    It 'adopts the last recorded failed run as base and carries only its unsettled suites' {
        $root=Join-Path $TestDrive 'Упавший прогон как база'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            # Earlier branch work was observed by a full cumulative run that
            # failed in the only suite; a later edit is the change to plan.
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Procedure Current() Verified EndProcedure'
            & git -C $root add -- src/cf/current.bsl; & git -C $root commit -qm 'verified branch work'
            $runTree = Get-VerificationSelectionEffectiveTree
            New-Item -ItemType Directory -Force -Path (Get-VerificationSelectionStateRoot) | Out-Null
            $proofPath = Join-Path (Get-VerificationSelectionStateRoot) 'proof.json'
            $branchStart = Start-VerificationChange
            @($branchStart.changedPaths) | Should -Contain 'src/cf/current.bsl'
            Write-Utf8TextAtomic -Path $proofPath -Value (@{schemaVersion=1;tree=$runTree;acceptanceSuiteIds=@('existing');suiteEvidence=@(@{schemaVersion=1;id='existing';status='failed';artifacts=@()})}|ConvertTo-Json -Depth 6)
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Procedure Other() Changed EndProcedure'
            $preview = Start-VerificationChange
            $preview.baseTree | Should -BeExactly $runTree
            @($preview.changedPaths) | Should -Be @('src/cf/other.bsl')
            @($preview.unsettledSuiteIds) | Should -Be @('existing')
            $preview.draftHints -join ' ' | Should -Match 'required=unsettled'
            # A run that did not record every planned suite is no boundary.
            Write-Utf8TextAtomic -Path $proofPath -Value (@{schemaVersion=1;tree=$runTree;acceptanceSuiteIds=@('existing','removed');suiteEvidence=@(@{schemaVersion=1;id='existing';status='failed';artifacts=@()})}|ConvertTo-Json -Depth 6)
            @((Start-VerificationChange).changedPaths) | Should -Contain 'src/cf/current.bsl'
        }
    }
    It 'reruns a required Vanessa suite when its YAxUnit input changes, even after proof.tree advances' {
        $root = Join-Path $TestDrive 'Устаревшая квитанция Vanessa'
        New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            $sharedInput = 'tests/yaxunit/Общие тестовые данные.bsl'
            Write-Utf8TextAtomic -Path (Join-Path $root $sharedInput) -Value 'Procedure Shared() EndProcedure'
            Write-Utf8TextAtomic -Path (Join-Path $root 'tests/features/Orders.feature') -Value "Функционал: Orders UI`nСценарий: Create order`nКогда Данные готовы`n"
            Write-Utf8TextAtomic -Path (Join-Path $root 'tests/features/Reports.feature') -Value "Функционал: Reports UI`nСценарий: Show report`nКогда Данные готовы`n"
            $catalog = @{
                schemaVersion = 1
                suites = @(
                    @{ id = 'orders'; purpose = 'acceptance'; featurePaths = @('tests/features/Orders.feature'); ownerPaths = @($sharedInput) }
                    @{ id = 'reports'; purpose = 'acceptance'; featurePaths = @('tests/features/Reports.feature'); ownerPaths = @('src/cf/other.bsl') }
                )
            }
            Write-Utf8TextAtomic -Path (Join-Path $root 'tests/verification-suites.branch.json') -Value ($catalog | ConvertTo-Json -Depth 6)
            & git -C $root add -- tests
            & git -C $root commit -qm 'add acceptance coverage'
            $LASTEXITCODE | Should -Be 0

            $ordersJUnit = '<testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Create order" classname="Orders UI" /></testsuite>'
            $reportsJUnit = '<testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Show report" classname="Reports UI" /></testsuite>'
            $initialRun = Join-Path $root 'evidence/initial-run'
            Write-Utf8TextAtomic -Path (Join-Path $initialRun 'junit.xml') -Value "<testsuites>$ordersJUnit$reportsJUnit</testsuites>"
            $initialPlan = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned
            Complete-VerificationSelectionProof -Plan $initialPlan -State $script:ChangeTestState -RunDirectory $initialRun
            $script:ChangeTestState.lastVerificationStatus = 'passed'
            $initialProof = Read-VerificationSelectionProof
            $originalOrders = $initialProof.suiteEvidence | Where-Object id -eq 'orders'
            $originalOrders.status | Should -BeExactly 'passed'

            Write-Utf8TextAtomic -Path (Join-Path $root $sharedInput) -Value 'Procedure Shared() Message(42); EndProcedure'
            $changePlanPath = Join-Path $root 'evidence/change.json'
            $changePlan = @{
                taskId = 'shared-test-change'
                requirementPaths = @('requirements.md')
                checks = @(@{ suiteId = 'orders'; reason = 'Order creation uses the changed fixture.' }, @{ suiteId = 'reports'; reason = 'AC-02 needs the current report result.' })
                paths = @(@{ path = $sharedInput; checkIds = @('vanessa/orders'); reason = 'Order creation uses this shared fixture.' })
                criteria = @(
                    @{ id = 'AC-01'; expectedResult = 'Current result'; decision = 'check'; checkIds = @('vanessa/orders') }
                    @{ id = 'AC-02'; expectedResult = 'Web acceptance'; decision = 'check'; checkIds = @('vanessa/reports') }
                )
                retainedDispositions = @()
            }
            Write-Utf8TextAtomic -Path $changePlanPath -Value ($changePlan | ConvertTo-Json -Depth 8)
            Start-VerificationChange -EvidencePath $changePlanPath | Out-Null
            $beforeAdvance = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned

            # Model a run by the earlier workflow that observed only the other suite.
            $otherRun = Join-Path $root 'evidence/other-run'
            Write-Utf8TextAtomic -Path (Join-Path $otherRun 'junit.xml') -Value $reportsJUnit
            $otherPlan = $beforeAdvance.PSObject.Copy()
            $otherPlan.mode = 'incremental'
            $otherPlan.selectedSuiteIds = @('reports')
            $otherPlan.selectedFeatureFiles = @((Join-Path $root 'tests/features/Reports.feature'))
            Complete-VerificationSelectionProof -Plan $otherPlan -State $script:ChangeTestState -RunDirectory $otherRun
            $advancedProof = Read-VerificationSelectionProof
            $advancedProof.tree | Should -BeExactly (Get-VerificationSelectionEffectiveTree)
            $advancedProof.tree | Should -Not -Be $initialProof.tree
            ($advancedProof.suiteEvidence | Where-Object id -eq 'orders').inputIdentity | Should -BeExactly $originalOrders.inputIdentity

            $retry = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned
            $beforeAdvance.selectedSuiteIds | Should -Be @('orders') -Because 'an edited YAxUnit input also invalidates the Vanessa suite that owns it'
            $retry.mode | Should -BeExactly 'incremental'
            $retry.selectedSuiteIds | Should -Be @('orders') -Because 'an advanced proof.tree does not refresh another suite receipt'
            Set-CurrentEventEvidence
            $fingerprint = Get-VerificationFingerprint
            (Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint $fingerprint).issues -join ' ' | Should -Match 'VERIFICATION_CHANGE_RETAINED_RUN_DUE'

            $retryRun = Join-Path $root 'evidence/retry-run'
            Write-Utf8TextAtomic -Path (Join-Path $retryRun 'junit.xml') -Value $ordersJUnit
            Complete-VerificationSelectionProof -Plan $retry -State $script:ChangeTestState -RunDirectory $retryRun
            $finalProof = Read-VerificationSelectionProof
            ($finalProof.suiteEvidence | Where-Object id -eq 'orders').inputIdentity | Should -Not -Be $originalOrders.inputIdentity
            ($finalProof.suiteEvidence | Where-Object id -eq 'reports').artifacts[0].path | Should -BeExactly 'evidence/other-run/junit.xml'
            (Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned).mode | Should -BeExactly 'reuse'
            $assessment = Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint $fingerprint
            $assessment.passed | Should -BeTrue -Because ($assessment.issues -join '; ')
        }
    }

    It 'leaves an unnamed covering suite out, reports it and runs it only for a named reason' {
        $root=Join-Path $TestDrive 'Покрывающий набор с пробелами'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $file=Write-CurrentPlan
            # Omitted without a decision: nothing runs, readiness does not demand
            # the suite's receipt, and the omission stays visible.
            $registered=Start-VerificationChange -EvidencePath $file
            @($registered.notSelectedSuiteIds) | Should -Be @('existing')
            (Read-VerificationChange).PSObject.Properties.Name | Should -Not -Contain 'notSelectedSuiteIds'
            $selection=Get-ItlVanessaVerificationSelectionPlan
            $selection.mode | Should -BeExactly 'reuse'
            @($selection.selectedSuiteIds).Count | Should -Be 0
            $selection.reason | Should -Match 'not selected: existing\b'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
        }
        $kept=Join-Path $TestDrive 'Покрывающий набор оставлен'; New-ChangeFixture $kept -Retained
        Enter-ChangeFixture $kept {
            # Named: the suite has no receipt in this fresh branch, so it runs.
            Write-Utf8TextAtomic -Path (Join-Path $kept 'src/cf/current.bsl') -Value 'Current fix'
            $file=Write-CurrentPlan
            $plan=Read-Utf8Text -Path (Join-Path $kept $file)|ConvertFrom-Json
            $one=$plan.checks[0]
            foreach($case in @(@{reason='';code='VERIFICATION_CHANGE_CHECK_REASON_MISSING'},@{reason='DRAFT: covers this path';code='VERIFICATION_CHANGE_DRAFT_UNREVIEWED'})){
                $plan.checks=@($one,[pscustomobject]@{suiteId='existing';reason=$case.reason})
                Write-Utf8TextAtomic -Path (Join-Path $kept $file) -Value ($plan|ConvertTo-Json -Depth 10)
                { Start-VerificationChange -EvidencePath $file } | Should -Throw "*$($case.code): suite 'existing'*"
            }
            $plan.checks=@($one,[pscustomobject]@{suiteId='existing';reason='The edit can change the existing result the suite observes.'})
            # Excluded at once: it would not run while its old receipt closed criteria.
            $plan.retainedDispositions=@([pscustomobject]@{suiteId='existing';decision='unaffected';reason='Observes no changed text.'})
            Write-Utf8TextAtomic -Path (Join-Path $kept $file) -Value ($plan|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_SUITE_CONTRADICTORY*'existing'*"
            $plan.retainedDispositions=@()
            Write-Utf8TextAtomic -Path (Join-Path $kept $file) -Value ($plan|ConvertTo-Json -Depth 10)
            @((Start-VerificationChange -EvidencePath $file).notSelectedSuiteIds).Count | Should -Be 0
            @((Get-ItlVanessaVerificationSelectionPlan).selectedSuiteIds) | Should -Be @('existing')
        }
    }

    It 'decides only acceptance suites and admits schema-1 owner inputs outside the base scopes' {
        # Reproduces the PM5 deadlock: an explicit diagnostic suite covering a
        # changed path, and an acceptance suite owning a probe outside src/tests.
        $root=Join-Path $TestDrive 'Каталог схемы 1 с пробой'
        $probe='tests/probes/kanban html/src/Проба.bsl'
        $files=@{
            'tests/features/Existing.feature'="Функционал: Existing UI`nСценарий: Existing result`nКогда Данные готовы`n"
            'tests/features/Diagnostic.feature'="Функционал: Diagnostic UI`nСценарий: Diagnostic result`nКогда Данные готовы`n"
            'tests/features/Probe.feature'="Функционал: Probe UI`nСценарий: Probe result`nКогда Данные готовы`n"
            $probe='Procedure Probe() EndProcedure'
            'tests/verification-suites.branch.json'=(@{schemaVersion=1;suites=@(
                @{id='existing';purpose='acceptance';featurePaths=@('tests/features/Existing.feature');ownerPaths=@('src/cf/current.bsl')},
                @{id='diagnostic';purpose='explicit';featurePaths=@('tests/features/Diagnostic.feature');ownerPaths=@('src/cf/current.bsl','tests/probes/kanban html/src/**')},
                @{id='probe';purpose='acceptance';featurePaths=@('tests/features/Probe.feature');ownerPaths=@('src/cf/other.bsl','tests/probes/kanban html/src/**')})}|ConvertTo-Json -Depth 8)
        }
        foreach($relative in $files.Keys){
            $path=Join-Path $root $relative
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
            [IO.File]::WriteAllText($path,$files[$relative],[Text.UTF8Encoding]::new($false))
        }
        New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            # Only the probe needs its own scope; inputs inside base scopes keep
            # every existing fingerprint part unchanged.
            @(Get-VerificationDeclaredInputScopes) | Should -Be @('tests/probes/kanban html/src')
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $file=Write-CurrentPlan
            @((Start-VerificationChange -EvidencePath $file).notSelectedSuiteIds) | Should -Be @('existing')
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.retainedDispositions=@(
                [pscustomobject]@{suiteId='existing';decision='unaffected';reason='Only a message text changed; the UI suite observes no text.'},
                [pscustomobject]@{suiteId='diagnostic';decision='unaffected';reason='Diagnostic only.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_SUITE_INVALID: retainedDispositions name 'diagnostic'*"
            $plan.retainedDispositions=@($plan.retainedDispositions|Where-Object suiteId -ne 'diagnostic')
            $plan.checks+=@([pscustomobject]@{suiteId='probe';reason='The probe result depends on this branch.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            $selection=Get-ItlVanessaVerificationSelectionPlan
            @($selection.selectedSuiteIds) | Should -Be @('probe')
            $selection.reason | Should -Match 'agent: existing\b'
            # A probe edit is now a verification input in every model.
            $base=Get-VerificationSelectionEffectiveTree
            Write-Utf8TextAtomic -Path (Join-Path $root $probe) -Value 'Procedure Probe() Changed EndProcedure'
            @(Get-VerificationSelectionChangedPaths -BaseTree $base -CurrentTree (Get-VerificationSelectionEffectiveTree)) | Should -Be @($probe)
        }
    }

    It 'narrows a pending plan by omission or exclusion but keeps failures and one-off checks' {
        $root=Join-Path $TestDrive 'Сужение плана с пробелами'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Display format edit'
            function Set-Plan {
                param([switch]$Suite,[string]$Decision='',[string]$Reason='Only a display format changed; the suite asserts no dates.',[string]$OneOff='first')
                $file=Write-CurrentPlan -Id $OneOff
                $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
                if($Suite){$plan.checks+=@([pscustomobject]@{suiteId='existing';reason='The edit can change the existing result the suite observes.'})}
                if($Decision){$plan.retainedDispositions=@([pscustomobject]@{suiteId='existing';decision=$Decision;reason=$Reason})}
                Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
                return $file
            }
            function Set-SuiteReceipt { param([string]$Status)
                $failure=if($Status -eq 'failed'){'<failure message="Wrong value" />'}else{''}
                Write-Utf8TextAtomic -Path (Join-Path $root "evidence/$Status/junit.xml") -Value "<testsuite tests=`"1`" failures=`"$([int]($Status -eq 'failed'))`" errors=`"0`" skipped=`"0`"><testcase name=`"Existing result`" classname=`"Existing UI`">$failure</testcase></testsuite>"
                Complete-VerificationSelectionProof -Plan $broadSelection -State $script:ChangeTestState -RunDirectory (Join-Path $root "evidence/$Status") -Status $Status
                (Read-VerificationSelectionProof).suiteEvidence[0].status | Should -BeExactly $Status
            }
            Start-VerificationChange -EvidencePath (Set-Plan -Suite) | Out-Null
            $broadSelection=Get-ItlVanessaVerificationSelectionPlan
            @($broadSelection.selectedSuiteIds) | Should -Be @('existing')
            $broad=Read-Utf8Text -Path (Get-VerificationChangePath)

            { Start-VerificationChange -EvidencePath (Set-Plan -Decision unaffected -Reason '') } | Should -Throw '*VERIFICATION_CHANGE_SUITE_INVALID*'
            { Start-VerificationChange -EvidencePath (Set-Plan -Decision unaffected -OneOff second) } | Should -Throw "*VERIFICATION_CHANGE_CHECK_PENDING*'first'*"
            Set-SuiteReceipt failed
            { Start-VerificationChange -EvidencePath (Set-Plan -Decision unaffected) } | Should -Throw "*VERIFICATION_CHANGE_UNSETTLED_REQUIRED*'existing'*"
            Read-Utf8Text -Path (Get-VerificationChangePath) | Should -BeExactly $broad

            # Omission drops the named check, not the failure: the suite still runs.
            @((Start-VerificationChange -EvidencePath (Set-Plan)).removedCheckIds) | Should -Be @('existing-result')
            @((Get-ItlVanessaVerificationSelectionPlan).selectedSuiteIds) | Should -Be @('existing')
            Start-VerificationChange -EvidencePath (Set-Plan -Suite) | Out-Null

            Set-SuiteReceipt passed
            $narrow=Start-VerificationChange -EvidencePath (Set-Plan -Decision unaffected)
            @($narrow.removedCheckIds) | Should -Be @('existing-result')
            $saved=Read-VerificationChange
            @($saved.checks.id) | Should -Be @('first')
            $saved.PSObject.Properties['removedCheckIds'] | Should -BeNullOrEmpty
            $selection=Get-ItlVanessaVerificationSelectionPlan
            $selection.mode | Should -BeExactly 'reuse'
            @($selection.selectedSuiteIds).Count | Should -Be 0
            # The decision stays reversible while the change is pending.
            Start-VerificationChange -EvidencePath (Set-Plan -Suite) | Out-Null
            @((Get-VerificationDeclaredSuiteIds (Read-VerificationChange))) | Should -Be @('existing')
        }
    }

    It 'reports suites whose area changed after their last pass when a later increment is accepted' {
        $root=Join-Path $TestDrive 'Устаревший прогон с пробелами'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            function Get-YAxUnitProductionApplicability { param($Catalog,$State,[switch]$ReadOnly,$OneOffObligations) [pscustomobject]@{classificationComplete=$true;issues=@();decisions=@()} }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'First edit'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.checks+=@([pscustomobject]@{suiteId='existing';reason='The first edit changes the existing result.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/run/junit.xml') -Value '<testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Existing result" classname="Existing UI" /></testsuite>'
            Complete-VerificationSelectionProof -Plan (Get-ItlVanessaVerificationSelectionPlan) -State $script:ChangeTestState -RunDirectory (Join-Path $root 'evidence/run')
            Write-Utf8TextAtomic -Path (Get-ItlCheckHistoryPath -State $script:ChangeTestState) -Value '{"vanessaFeatureSeconds":{"Existing UI":12.5}}'
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).PSObject.Properties.Name | Should -Not -Contain 'outdatedCoverage'

            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Second edit'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Id second) | Out-Null
            Set-CurrentObservation second; Set-CurrentEventEvidence
            $later=Complete-VerificationChange
            # Information only: the increment is accepted without the suite.
            $later.changeStatus | Should -BeExactly 'accepted'
            @($later.outdatedCoverage.suiteId) | Should -Be @('existing')
            $later.outdatedCoverage[0].lastSeconds | Should -Be 12.5
        }
    }

    It 'records why an observation was dropped and keeps the reason through later plans' {
        $root=Join-Path $TestDrive 'Снятое наблюдение с пробелами'; New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current edit'
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            $file=Write-CurrentPlan -Id second
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_CHECK_PENDING*'first'*"
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan|Add-Member removedChecks @([pscustomobject]@{id='first';reason='Поле убрано из формы.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            @((Start-VerificationChange -EvidencePath $file).removedCheckIds) | Should -Be @('first')
            (Get-ItlVanessaVerificationSelectionPlan).reason | Should -Match 'first \(Поле убрано из формы\.\)'
            Start-VerificationChange -EvidencePath $file | Out-Null
            $saved=Read-VerificationChange
            @($saved.removedChecks.id) | Should -Be @('first')
            $saved.removedChecks[0].reason='Другая причина'
            Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value ($saved|ConvertTo-Json -Depth 16)
            { Read-VerificationChange } | Should -Throw '*VERIFICATION_CHANGE_RECORD_CHANGED*'
        }
    }

    It 'lets a pending plan drop retained coverage but a one-off check only for a reason' {
        & {
            . (Join-Path (Split-Path -Parent $helperPath) 'lib/agent-1c.verification-change.ps1')
            function Get-VerificationCatalogValue { param($Value,$Name,$Default) $p=$Value.PSObject.Properties[$Name]; if($null -eq $p){$Default}else{$p.Value} }
            $retained=@([pscustomobject]@{id='calc-result';groupId='calc'},[pscustomobject]@{id='existing-result';suiteId='existing'})
            { Assert-VerificationChangeRemovedChecks -Checks $retained } | Should -Not -Throw
            $observed=[pscustomobject]@{id='observed';admissibleProof=@('runtime-observation')}
            { Assert-VerificationChangeRemovedChecks -Checks @($retained+$observed) } | Should -Throw "*VERIFICATION_CHANGE_CHECK_PENDING*'observed'*"
            { Assert-VerificationChangeRemovedChecks -Checks $observed -Decisions @([pscustomobject]@{id='observed';reason=' '}) } | Should -Throw "*VERIFICATION_CHANGE_CHECK_PENDING*'observed'*"
            { Assert-VerificationChangeRemovedChecks -Checks $observed -Decisions @([pscustomobject]@{id='observed';reason='The field was removed'}) } | Should -Not -Throw
            { Assert-VerificationChangeRemovedChecks -Checks @([pscustomobject]@{id='load';admissibleProof=@('loaded-target')}) } | Should -Not -Throw
        }
    }

    It 'accepts a loaded-target check from the load and event log without an observation' {
        $root=Join-Path $TestDrive 'Без наблюдения в базе'; New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Message text fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Finish
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.checks[0].admissibleProof=@('loaded-target')
            $plan.paths[0].reason='Only the message text changed; loading the module is sufficient proof.'
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            { Start-VerificationOneOffProof -ObligationId first } | Should -Throw '*VERIFICATION_ONE_OFF_LOADED_TARGET*'
            # Without the check's own event-log evidence the load alone is not enough.
            { Complete-VerificationChange } | Should -Throw '*VERIFICATION_COMPONENT_PROOF_PENDING*'
            Set-CurrentEventEvidence
            $result=Complete-VerificationChange
            $result.changeStatus | Should -BeExactly 'accepted'
            $result.taskAccepted | Should -BeTrue
        }
    }

    It 'reports only effective inputs and preserves the draft when hints fail (schema <schema>)' -TestCases @(@{schema=1},@{schema=2}) {
        $root=Join-Path $TestDrive "Общий модуль $schema"; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            $file=Join-Path $root 'tests/verification-suites.branch.json'
            $catalog=Read-Utf8Text $file | ConvertFrom-Json
            $catalog.schemaVersion=$schema
            $catalog.suites[0] | Add-Member -NotePropertyName always -NotePropertyValue $true
            if ($schema -eq 1) { $catalog.PSObject.Properties.Remove('obligations') }
            else { $catalog.obligations[0].inputPaths=@('src/cf/other.bsl','src/cf/other.*') }
            Write-Utf8TextAtomic -Path $file -Value ($catalog|ConvertTo-Json -Depth 10)
            foreach ($name in 'current','other') { Write-Utf8TextAtomic -Path (Join-Path $root "src/cf/$name.bsl") -Value 'Changed' }
            $preview=Start-VerificationChange
            $preview.draftHints.Count | Should -Be 1
            $preview.draftHints[0] | Should -Match 'required=always'
            if ($schema -eq 1) {
                $preview.draftHints[0] | Should -Match '1/2 inputPaths.*current.bsl -> src/cf/current.bsl'
                $preview.draftUncoveredPaths | Should -Contain 'src/cf/other.bsl'
            } else {
                $preview.draftHints[0] | Should -Match '2/3 inputPaths.*other.bsl -> src/cf/other'
                $preview.draftUncoveredPaths | Should -Contain 'src/cf/current.bsl'
            }
            $draft=Read-Utf8Text (Join-Path $root $preview.draftPlanPath)
            $draft | Should -Not -Match 'draftHints|SUITE_SCENARIO_LONG'
            function Get-VerificationDraftSuiteHints { throw 'unavailable' }
            function Get-VerificationAuthoringAdvice { throw 'unavailable' }
            $retry=Start-VerificationChange
            $retry.draftHints.Count | Should -Be 0
            (Read-Utf8Text (Join-Path $root $retry.draftPlanPath)) | Should -BeExactly $draft
        }
    }

    It 'advises only on changed behavior in a changed acceptance file and preserves classification' {
        $root=Join-Path $TestDrive 'Сценарии с пробелами'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            $file=Join-Path $root 'tests/features/Existing.feature'
            $first="Feature: UI`nScenario: Existing`n"+("Then existing result`n"*31)
            Write-Utf8TextAtomic -Path $file -Value $first
            & git -C $root -c core.safecrlf=false add -- tests/features/Existing.feature
            $LASTEXITCODE | Should -Be 0
            & git -C $root commit -qm 'Existing long scenario'
            $LASTEXITCODE | Should -Be 0
            function Get-DevBranchResultTransferBaseCommit { param($State) (Get-CurrentCommit) }
            Write-Utf8TextAtomic -Path $file -Value ($first+"Scenario: Added`n"+("Then new result`n"*31))
            $preview=Start-VerificationChange
            @($preview.draftHints -match 'SUITE_SCENARIO_LONG').Count | Should -Be 1
            $preview.draftHints -join ' ' | Should -Match 'feature=tests/features/Existing.feature'
            $preview.draftHints -join ' ' | Should -Match 'Existing.feature:34 SUITE_SCENARIO_LONG'
            function Update-DevBranchState { param($State,$Updates) }
            function Write-VerificationClassificationRunUserReport { param($State,$Inventory) }
            function Set-RunStage { param($Stage,$Detail) }
            $output=@(Test-VerificationClassification 6>&1)
            ($output -join ' ') | Should -Match 'Existing.feature:34 SUITE_SCENARIO_LONG'
            $inventory=$output[-1]
            $inventory.classificationComplete | Should -BeTrue
            $inventory.classificationIssues.Count | Should -Be 0
            $inventory.assignments[0].purpose='explicit'
            @(Get-VerificationAuthoringAdvice -Catalog $inventory -ChangedPaths $preview.changedPaths -BaseTree $preview.baseTree).Count | Should -Be 0
        }
    }

    It 'drafts covering retained checks as candidates with the changed procedures and refuses an unreviewed draft' {
        $root=Join-Path $TestDrive 'Черновик плана с пробелами'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value "Процедура Пересчитать() Экспорт`n`tСумма = 1;`nКонецПроцедуры`n"
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Other fix'
            $preview=Start-VerificationChange
            $preview.draftNote | Should -Match '^Agent:'
            @($preview.changedPaths) | Should -Be @('src/cf/current.bsl','src/cf/other.bsl')
            @($preview.draftUncoveredPaths) | Should -Be @('src/cf/other.bsl')
            $preview.draftPlanPath | Should -BeExactly '.agent-1c/verification-selection/change-plan.draft.json'
            Test-Path -LiteralPath (Get-VerificationChangePath) | Should -BeFalse
            $draft=Read-Utf8Text -Path (Join-Path $root $preview.draftPlanPath)|ConvertFrom-Json
            # Covering coverage is offered, never selected; one observation is proposed.
            @($draft.checks.id) | Should -Be @('observed-result')
            @($draft.checks[0].inputPaths) | Should -Be @('src/cf/current.bsl','src/cf/other.bsl')
            @($draft.checks[0].admissibleProof) | Should -Be @('runtime-observation')
            @($draft.candidates.suiteId) | Should -Be @('existing')
            $draft.candidates[0].checkId | Should -BeExactly 'existing-result'
            $draft.candidates[0].expectedResult | Should -BeExactly 'Existing result is correct'
            @($draft.changedMethods.'src/cf/current.bsl') | Should -Be @('Пересчитать')
            @($draft.paths.path) | Should -Be @('src/cf/current.bsl','src/cf/other.bsl')
            @($draft.paths | Where-Object { @($_.checkIds) -cne 'observed-result' -or $_.reason -notlike 'DRAFT:*' }).Count | Should -Be 0
            $draft.taskId | Should -Match '^[a-z0-9][a-z0-9._-]*$'

            # Completing only the task fields still leaves the helper's reason unreviewed.
            $draft.taskDescription='Fix current and other results'; $draft.sourceReference='Named user request'
            $draft.criteria=@([pscustomobject]@{id='AC-01';expectedResult='Current result';decision='check';checkIds=@('existing-result','other-result')})
            $draft.checks=@([pscustomobject]@{suiteId='existing';reason='Recalculation changes the observed result.'})
            $draft.paths[0].checkIds=@('existing-result')
            $draft.checks+=@([pscustomobject]@{id='other-result';expectedResult='Other result is correct';inputPaths=@('src/cf/other.bsl');admissibleProof=@('runtime-observation')})
            $draft.paths[1].checkIds=@('other-result'); $draft.paths[1].reason='Observe the changed other result once.'
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/draft.json') -Value ($draft|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath 'evidence/draft.json' } | Should -Throw "*VERIFICATION_CHANGE_DRAFT_UNREVIEWED: 'src/cf/current.bsl'*"
            $draft.paths[0].reason='Current result changed; the existing UI suite observes it.'
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/draft.json') -Value ($draft|ConvertTo-Json -Depth 10)
            (Start-VerificationChange -EvidencePath 'evidence/draft.json').status | Should -BeExactly 'pending'

            # The next draft keeps the registered observation instead of proposing another for its path.
            $again=Read-Utf8Text -Path (Join-Path $root (Start-VerificationChange).draftPlanPath)|ConvertFrom-Json
            @($again.checks.id) | Should -Be @('other-result','observed-result')
            @($again.checks[1].inputPaths) | Should -Be @('src/cf/current.bsl')
            @($again.paths[1].checkIds) | Should -Be @('other-result')
            $again.paths | ForEach-Object { $_.reason='Observe the changed result once.' }
            $again | Add-Member -NotePropertyName taskDescription -NotePropertyValue 'Fix results' -Force
            $again.sourceReference='Named user request'
            $again.criteria[0].checkIds=@('observed-result')
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/again.json') -Value ($again|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath 'evidence/again.json' } | Should -Throw "*VERIFICATION_CHANGE_DRAFT_UNREVIEWED: check 'observed-result'*"
        }
    }

    It 'records finished observations with one command and refuses one older than the last load' {
        $root=Join-Path $TestDrive 'Одна запись наблюдений'; New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current edit'
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Other edit'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Finish
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.checks+=@([pscustomobject]@{id='second';expectedResult='Expected second result';inputPaths=@('src/cf/other.bsl');admissibleProof=@('runtime-observation')})
            $plan.paths+=@([pscustomobject]@{path='src/cf/other.bsl';checkIds=@('second');reason='Observe the other result.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            function Save-Results { param([object[]]$Results)
                Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/результаты.json') -Value (@{results=$Results}|ConvertTo-Json -Depth 8)
                return 'evidence/результаты.json'
            }
            $results=@(foreach($id in 'first','second') {
                Write-Utf8TextAtomic -Path (Join-Path $root "evidence/Наблюдение $id.txt") -Value "Итог $id"
                @{obligationId=$id;status='passed';actualResult="Итог $id";providerId='itl-vanessa-ui';steps=@(@{action='Открыть форму';actual="Итог $id"});artifactPaths=@("evidence/Наблюдение $id.txt")}
            })
            { Complete-VerificationOneOffProof -EvidencePath (Save-Results $results) } | Should -Throw '*VERIFICATION_ONE_OFF_LOAD_TIME_UNKNOWN*'
            $script:ChangeTestState|Add-Member -NotePropertyName lastConfigDesignerLoadedAt -NotePropertyValue (Get-Date).AddMinutes(-5).ToString('o')

            # The second result was saved before the load: nothing is recorded.
            [IO.File]::SetLastWriteTimeUtc((Join-Path $root 'evidence/Наблюдение second.txt'),[DateTime]::UtcNow.AddMinutes(-10))
            { Complete-VerificationOneOffProof -EvidencePath (Save-Results $results) } | Should -Throw "*VERIFICATION_ONE_OFF_OBSERVED_BEFORE_LOAD*'second'*"
            Test-Path -LiteralPath (Get-VerificationOneOffProofPath -ObligationId first) | Should -BeFalse
            [IO.File]::SetLastWriteTimeUtc((Join-Path $root 'evidence/Наблюдение second.txt'),[DateTime]::UtcNow)

            $results[1].status='failed'
            { Complete-VerificationOneOffProof -EvidencePath (Save-Results $results) } | Should -Throw "*VERIFICATION_ONE_OFF_NOT_PASSED*'second'*"
            $results[1].status='passed'
            @((Complete-VerificationOneOffProof -EvidencePath (Save-Results $results)).obligationIds) | Should -Be @('first','second')
            $receipt=Read-Utf8Text -Path (Get-VerificationOneOffProofPath -ObligationId first)|ConvertFrom-Json
            $receipt.actualResult | Should -BeExactly 'Итог first'
            $receipt.artifacts[0].path | Should -BeExactly 'evidence/Наблюдение first.txt'
            Set-CurrentEventEvidence
            (Complete-VerificationChange).taskAccepted | Should -BeTrue

            # A load of other content after the observation makes the receipt stale.
            $script:ChangeTestState.lastConfigDesignerFingerprint='other-load'
            $first=@((Read-VerificationChange).checks | Where-Object id -CEQ first)[0]
            (Get-VerificationOneOffProofAssessment -Obligation $first -State $script:ChangeTestState).passed | Should -BeFalse
        }
    }

    It 'needs a reason to keep a new saved test but not an existing one (schema <schema>)' -TestCases @(@{schema=1},@{schema=2}) {
        param($schema)
        $root=Join-Path $TestDrive "Новый тест схема $schema"; New-ChangeFixture $root -Retained
        $catalogPath=Join-Path $root 'tests/verification-suites.branch.json'
        if ($schema -eq 1) {
            [IO.File]::WriteAllText($catalogPath,(@{schemaVersion=1;suites=@(@{id='existing';purpose='acceptance';featurePaths=@('tests/features/Existing.feature');ownerPaths=@('src/cf/current.bsl')})}|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
            & git -C $root commit -qam 'schema one'
        }
        Enter-ChangeFixture $root {
            function Get-DevBranchResultTransferBaseCommit { param($State) (Get-CurrentCommit) }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current edit'
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null

            function Set-NewSuites { param([string]$Reason,[string]$Purpose='acceptance')
                $catalog=(& git -C $root show "HEAD:tests/verification-suites.branch.json") -join "`n"|ConvertFrom-Json
                foreach($id in 'form','total') {
                    Write-Utf8TextAtomic -Path (Join-Path $root "tests/features/$id.feature") -Value "Функционал: $id`nСценарий: $id result`nКогда Данные готовы`n"
                    $suite=[pscustomobject]@{id=$id;purpose=$Purpose;featurePaths=@("tests/features/$id.feature");ownerPaths=@('src/cf/current.bsl')}
                    if($schema -eq 1 -and $Reason){$suite|Add-Member retentionReason $Reason}
                    $catalog.suites+=@($suite)
                    if($schema -eq 2){$catalog.obligations+=@([pscustomobject]@{id="$id-result";expectedResult="$id is correct";inputPaths=@('src/cf/current.bsl');admissibleProof=@('vanessa-junit');retention='retained';retentionReason=$Reason;cadence=$(if($Purpose -eq 'explicit'){'explicit'}else{'affected'});suiteId=$id})}
                }
                Write-Utf8TextAtomic -Path $catalogPath -Value ($catalog|ConvertTo-Json -Depth 8)
                $file=Write-CurrentPlan
                $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
                $changed=@((Start-VerificationChange).changedPaths)
                $plan.checks[0].inputPaths=$changed
                $plan.paths=@($changed | ForEach-Object { [pscustomobject]@{path=$_;checkIds=@('first');reason='Observe the changed result.'} })
                Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
                return $file
            }
            { Start-VerificationChange -EvidencePath (Set-NewSuites '') } | Should -Throw "*VERIFICATION_CHANGE_RETENTION_REASON_MISSING*suite 'form'*suite 'total'*"
            @((Read-VerificationChange).paths.path) | Should -Be @('src/cf/current.bsl') -Because 'a refusal keeps the registered plan'
            $registered=Start-VerificationChange -EvidencePath (Set-NewSuites 'A new discount kind changes the shared total.')
            $registered.status | Should -BeExactly 'pending'
            @($registered.planWarnings) -join ' ' | Should -Match 'form, total'
            Start-VerificationChange -EvidencePath (Set-NewSuites '' explicit) | Out-Null
        }
    }

    It 'covers unchanged master imports and verification-owner updates without impact decisions, but not a branch edit of an import' {
        $root=Join-Path $TestDrive 'Импорт из master с пробелами'; New-ChangeFixture $root
        $owner='.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1'
        & git -C $root checkout -q -b itldev/change
        [IO.File]::WriteAllText((Join-Path $root 'src/cf/current.bsl'),'Branch fix',[Text.UTF8Encoding]::new($false))
        & git -C $root commit -qam 'branch fix'
        & git -C $root checkout -q master
        [IO.File]::WriteAllText((Join-Path $root 'src/cf/other.bsl'),'Master change',[Text.UTF8Encoding]::new($false))
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $root $owner)) | Out-Null
        [IO.File]::WriteAllText((Join-Path $root $owner),'# updated workflow owner',[Text.UTF8Encoding]::new($false))
        # update-workflow pins a new verification runtime in the same workflow commit.
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/dependency-lock.json'),'{"dependencies":{"itlOndemandMcp":{"version":"0.4.27","sha256":"new"}}}',[Text.UTF8Encoding]::new($false))
        & git -C $root add -- .; & git -C $root commit -qm 'master change and workflow update'
        & git -C $root checkout -q itldev/change
        & git -C $root merge -q --no-edit master
        $LASTEXITCODE | Should -Be 0
        $owners=@('.agent-1c/dependency-lock.json',$owner)
        Enter-ChangeFixture $root {
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $preview=Start-VerificationChange
            @($preview.changedPaths) | Should -Be @('src/cf/current.bsl')
            @($preview.systemCoveredPaths.importedPaths) | Should -Be @('src/cf/other.bsl')
            @($preview.systemCoveredPaths.verificationOwnerPaths) | Should -Be $owners
            $file=Write-CurrentPlan
            $change=Start-VerificationChange -EvidencePath $file
            @($change.systemInput.importedPaths) | Should -Be @('src/cf/other.bsl')
            @((Read-VerificationChange).systemInput.verificationOwnerPaths) | Should -Be $owners
            [IO.File]::WriteAllText((Join-Path $root 'src/cf/other.bsl'),'Branch edit of the import',[Text.UTF8Encoding]::new($false))
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_PATH_PENDING: 'src/cf/other.bsl'*"
        }
    }
    It 'names the declared and covering checks for an undecided path and covers a YAxUnit test module by its group' {
        $root=Join-Path $TestDrive 'Модуль теста группы с пробелами'; New-ChangeFixture $root
        $module='tests/yaxunit/CommonModules/УТ_ТекущийРезультат/Ext/Module.bsl'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $root $module)) | Out-Null
        [IO.File]::WriteAllText((Join-Path $root $module),'Procedure Existing() Export EndProcedure',[Text.UTF8Encoding]::new($false))
        $catalog=@{schemaVersion=1;registrationPaths=@();groups=@(@{id='current';purpose='default-fast';modulePaths=@($module);ownerPaths=@('src/cf/current.bsl')})}
        [IO.File]::WriteAllText((Join-Path $root 'tests/yaxunit-suites.branch.json'),($catalog|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        # The retained group belongs to the branch baseline, not to the task delta.
        & git -C $root add -- .; & git -C $root commit -q --amend --no-edit
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root $module) -Value 'Procedure Existing() Export EndProcedure Procedure NewCase() Export EndProcedure'
            $file=Write-CurrentPlan
            $p=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $p.paths=@(@{path=$module;checkIds=@();reason='A new case of the retained group.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_PATH_UNCOVERED: '$module' lists no checkIds. No declared check has inputPaths that cover it*Declared check ids: 'first'.*"
            $p.paths[0].checkIds=@('yaxunit/missing')
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_CHECK_UNKNOWN: '$module' references undeclared check ids 'yaxunit/missing'. Declared check ids: 'first'.*"
            $p.checks=@($p.checks[0],@{groupId='current';reason='The group gained a case.'})
            $p.paths[0].checkIds=@('first')
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_PATH_UNCOVERED: 'first' does not cover '$module'. Checks whose inputPaths cover it: 'yaxunit/current'.*"
            $p.paths[0].checkIds=@('yaxunit/current')
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Not -Throw
        }
    }
    It 'keeps task remainder when switching mode and rejects changed observations and target generations' {
        $root=Join-Path $TestDrive 'Режим не скрывает остаток'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            Set-CurrentObservation first; Set-CurrentEventEvidence; Complete-VerificationChange | Out-Null
            $original=(Get-Command Get-EnvValue).ScriptBlock; $script:chosenModel='cumulative'
            function Get-EnvValue { param($Name,$Default) if($Name -eq 'ITL_VERIFICATION_MODEL'){return $script:chosenModel}; & $original -Name $Name -Default $Default }
            $legacy=Get-VerificationState -State $script:ChangeTestState
            $legacy.taskAccepted | Should -BeFalse
            $legacy.isFreshPassed | Should -BeFalse
            @($legacy.acceptanceRemaining) | Should -Contain 'AC-02'
            $script:chosenModel='change'
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/first.txt') -Value 'Altered result'
            (Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)).passed | Should -BeFalse
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/first.txt') -Value 'Observed expected result'
            $script:ChangeTestState.toolingInfoBaseGeneration='different target'
            $assessment=Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)
            $assessment.passed | Should -BeFalse
            ($assessment.issues -join ';') | Should -Match 'VERIFICATION_CHANGE_TARGET_CHANGED'
        }
    }
    It 'rechecks an accepted <ProofKind> change and classifies the next edit without a Vanessa runner' -ForEach @(
        @{ProofKind='loaded-target'}
        @{ProofKind='runtime-observation'}
    ) {
        $root=Join-Path $TestDrive "План без Vanessa $ProofKind"; New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            $state=$script:ChangeTestState
            $state.PSObject.Properties.Remove('vanessaServiceInfoBaseGeneration')
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'First edit'
            $state.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Finish
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.checks[0].admissibleProof=@($ProofKind)
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            if ($ProofKind -eq 'runtime-observation') { Set-CurrentObservation first }
            Set-CurrentEventEvidence
            (Complete-VerificationChange).taskAccepted | Should -BeTrue
            $accepted=Read-VerificationChange
            $accepted.targetIdentity | Should -BeNullOrEmpty
            $accepted.unboundTargetIdentity | Should -Match '^[a-f0-9]{64}$'
            $catalog=Read-YAxUnitSuiteCatalog -ModuleFiles @()
            $again=Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly
            $again.classificationComplete | Should -BeTrue
            (Get-VerificationChangeAssessment -State $state -Fingerprint (Get-VerificationFingerprint)).passed | Should -BeTrue
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Second edit'
            $next=Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly
            $next.classificationComplete | Should -BeFalse
            ($next.issues -join ' ') | Should -Match 'other\.bsl'
            ($next.issues -join ' ') | Should -Not -Match 'current\.bsl'
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Id second -Path 'src/cf/other.bsl' -Finish) | Out-Null
            $inventory=Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -OneOffObligations @(Get-VerificationOneOffObligations)
            $inventory.classificationComplete | Should -BeTrue
            $state.toolingInfoBaseGeneration='different'
            $foreign=Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly
            ($foreign.issues -join ' ') | Should -Match 'current\.bsl'
            $state.toolingInfoBaseGeneration=''
            { Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly } | Should -Throw '*VERIFICATION_RETAINED_TARGET_UNVERIFIED*toolingInfoBaseGeneration*'
            $state.toolingInfoBaseGeneration | Should -BeNullOrEmpty
            $state.PSObject.Properties['vanessaServiceInfoBaseGeneration'] | Should -BeNullOrEmpty
        }
    }

    It 'does not project a bound accepted change onto a lost or replaced Vanessa runner' {
        $root=Join-Path $TestDrive 'Принято с Vanessa'; New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            $state=$script:ChangeTestState
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Accepted on a specific target'
            $state.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Finish) | Out-Null
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).taskAccepted | Should -BeTrue
            $catalog=Read-YAxUnitSuiteCatalog -ModuleFiles @()
            $state.vanessaServiceInfoBaseGeneration='different'
            $different=Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly
            ($different.issues -join ' ') | Should -Match 'current\.bsl'
            $state.vanessaServiceInfoBaseGeneration=''
            { Get-YAxUnitProductionApplicability -Catalog $catalog -State $state -ReadOnly } | Should -Throw '*VERIFICATION_RETAINED_TARGET_UNVERIFIED*vanessaServiceInfoBaseGeneration*'
        }
    }

    It 'plans on a branch without a prepared runner and binds the runner at first use after preparation' {
        $root=Join-Path $TestDrive 'Ветка без runner'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            # 2026-10-27 Develop upgrade: the negative stand plans before any
            # Vanessa preparation, so its branch has no runner generation yet.
            $script:ChangeTestState.PSObject.Properties.Remove('vanessaServiceInfoBaseGeneration')
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            $planned=Read-VerificationChange
            [string]$planned.targetIdentity | Should -BeNullOrEmpty
            $planned.unboundTargetIdentity | Should -Match '^[a-f0-9]{64}$'
            [string](Assert-VerificationChangeReady -State $script:ChangeTestState).targetIdentity | Should -BeNullOrEmpty
            # Every infobase target field stays strict while the runner is unbound.
            $script:ChangeTestState.toolingInfoBaseGeneration='different target'
            { Assert-VerificationChangeReady -State $script:ChangeTestState } | Should -Throw '*VERIFICATION_CHANGE_TARGET_CHANGED*'
            $script:ChangeTestState.toolingInfoBaseGeneration='target'
            $script:ChangeTestState | Add-Member -NotePropertyName vanessaServiceInfoBaseGeneration -NotePropertyValue 'runner' -Force
            $bound=Assert-VerificationChangeReady -State $script:ChangeTestState
            $bound.targetIdentity | Should -BeExactly (Get-VerificationRetainedTargetIdentity -State $script:ChangeTestState)
            $stored=Read-VerificationChange
            $stored.targetIdentity | Should -BeExactly $bound.targetIdentity
            $stored.PSObject.Properties['unboundTargetIdentity'] | Should -BeNullOrEmpty
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
            # Once bound, a different runner is a different target.
            $script:ChangeTestState.vanessaServiceInfoBaseGeneration='recreated runner'
            { Assert-VerificationChangeReady -State $script:ChangeTestState } | Should -Throw '*VERIFICATION_CHANGE_TARGET_CHANGED*'
        }
    }
    It 'plans on a new branch before its first tooling step through the tooling generation owner' {
        $root=Join-Path $TestDrive 'Новая ветка без tooling'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            # 2026-10-27 Develop fresh: new-dev-branch leaves neither the tooling
            # nor the runner generation before the first check plans its change.
            foreach ($name in @('toolingInfoBaseGeneration', 'vanessaServiceInfoBaseGeneration')) { $script:ChangeTestState.PSObject.Properties.Remove($name) }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            $generation=[string]$script:ChangeTestState.toolingInfoBaseGeneration
            $generation | Should -Match '^[a-f0-9]{32}$'
            [string](Read-VerificationChange).targetIdentity | Should -BeNullOrEmpty
            # The established generation stays strict until the runner binds.
            $script:ChangeTestState.toolingInfoBaseGeneration='recreated base'
            { Assert-VerificationChangeReady -State $script:ChangeTestState } | Should -Throw '*VERIFICATION_CHANGE_TARGET_CHANGED*'
            $script:ChangeTestState.toolingInfoBaseGeneration=$generation
            $script:ChangeTestState | Add-Member -NotePropertyName vanessaServiceInfoBaseGeneration -NotePropertyValue 'runner' -Force
            (Assert-VerificationChangeReady -State $script:ChangeTestState).targetIdentity | Should -BeExactly (Get-VerificationRetainedTargetIdentity -State $script:ChangeTestState)
        }
    }
    It 'cannot mutate the frozen current scope or claim acceptance without its completed immutable record' {
        $root=Join-Path $TestDrive 'Защита границы и приёмки'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            Set-CurrentObservation first; Set-CurrentEventEvidence
            $change=Read-VerificationChange; $change.taskAccepted=$true; $change.status='accepted'
            Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value ($change|ConvertTo-Json -Depth 16)
            (Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)).taskAccepted | Should -BeFalse
            $file=Write-CurrentPlan
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json; $plan.taskId='forged-task'
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $file } | Should -Throw '*VERIFICATION_CHANGE_TASK_PENDING*'
            $change.checks=@(); Write-Utf8TextAtomic -Path (Get-VerificationChangePath) -Value ($change|ConvertTo-Json -Depth 16)
            { Read-VerificationChange } | Should -Throw '*VERIFICATION_CHANGE_RECORD_CHANGED*'
        }
    }
    It 'keeps optional release work outside a small change and leaves a requested migration unproved' {
        $root=Join-Path $TestDrive 'Малая правка и выпуск'
        New-ChangeFixture $root -Retained
        $catalogPath=Join-Path $root 'tests/verification-suites.branch.json'
        $catalog=[IO.File]::ReadAllText($catalogPath)|ConvertFrom-Json
        foreach($trial in 'install','upgrade','clients','load'){
            $path="tests/features/$trial.feature"
            [IO.File]::WriteAllText((Join-Path $root $path),"Функционал: $trial`nСценарий: Release $trial`nКогда Данные готовы`n")
            $catalog.suites+=@{id=$trial;purpose='explicit';featurePaths=@($path);ownerPaths=@('src/cf/current.bsl')}
            $catalog.obligations+=@{id="trial-$trial";suiteId=$trial;expectedResult="Release $trial";inputPaths=@('src/cf/current.bsl');admissibleProof=@('vanessa-junit');retention='retained';retentionReason='Separate release qualification';cadence='explicit'}
        }
        [IO.File]::WriteAllText($catalogPath,($catalog|ConvertTo-Json -Depth 8))
        [IO.File]::WriteAllText((Join-Path $root 'requirements.md'),'AC-01: Current result. AC-02: Migrate records from the previous release.')
        & git -C $root add -- tests requirements.md
        # The fixture uses the branch's root commit as its transfer baseline.
        & git -C $root commit --amend -qm 'Existing release suites'
        Enter-ChangeFixture $root {
            function Get-YAxUnitProductionApplicability { [pscustomobject]@{classificationComplete=$true;issues=@();decisions=@()} }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current UI fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Id existing-result
            $plan=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $plan.criteria[1].expectedResult='Migrate records from the previous release'
            $plan.checks=@(@{suiteId='existing';reason='The edit can change the existing result the suite observes.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($plan|ConvertTo-Json -Depth 10)
            $first=Start-VerificationChange -EvidencePath $file
            $first.declaredVanessaScope.declaredFiles | Should -Be 1
            $first.declaredVanessaScope.unknownDurationFiles | Should -Be 1
            $first.declaredVanessaScope.lastRecordedSecondsSum | Should -BeNullOrEmpty
            $first.declaredVanessaScope.explicitSuitesOutsidePlan | Should -Be 4
            $history=Get-ItlCheckHistoryPath -State $script:ChangeTestState
            Write-Utf8TextAtomic -Path $history -Value '{"vanessaFeatureSeconds":{"Existing UI":3.25,"load":86400,"upgrade":3600}}'
            $review=Start-VerificationChange -EvidencePath $file
            $review.declaredVanessaScope.unknownDurationFiles | Should -Be 0
            $review.declaredVanessaScope.lastRecordedSecondsSum | Should -Be 3.25
            (Read-VerificationChange).PSObject.Properties.Name | Should -Not -Contain 'declaredVanessaScope'
            $selected=Get-ItlVanessaVerificationSelectionPlan
            $launched=[Collections.Generic.List[string]]::new()
            Invoke-VanessaSelectionBatches -Plan $selected -RunBatch {
                foreach($feature in $script:ActiveVerificationSelectionPlan.selectedFeatureFiles){
                    $launched.Add([IO.Path]::GetFileName($feature))
                }
            } | Out-Null
            @($launched) | Should -Be @('Existing.feature')
            $selected.selectedSuiteIds | Should -Be @('existing')
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/retained/junit.xml') -Value '<testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Existing result" classname="Existing UI" /></testsuite>'
            Complete-VerificationSelectionProof -Plan $selected -State $script:ChangeTestState -RunDirectory (Join-Path $root 'evidence/retained')
            Set-CurrentEventEvidence
            $result=Complete-VerificationChange
            $result.changeStatus | Should -BeExactly 'accepted'
            $result.taskAccepted | Should -BeFalse
            $result.remaining | Should -Be @('AC-02')
            (Get-ItlVanessaVerificationSelectionPlan).mode | Should -BeExactly 'reuse'
        }
    }
    It 'uses existing retained evidence and an explicit unaffected disposition without creating or rerunning a scenario' {
        $root=Join-Path $TestDrive 'Существующая регрессия'; New-ChangeFixture $root -Retained
        Enter-ChangeFixture $root {
            # This fixture isolates UI receipt reuse; applicability remains covered by its owning tests.
            function Get-YAxUnitProductionApplicability { param($Catalog,$State,[switch]$ReadOnly,$OneOffObligations) [pscustomobject]@{classificationComplete=$true;issues=@();decisions=@()} }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current UI fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Id existing-result
            $p=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json; $p.checks=@(@{suiteId='existing';reason='The edit can change the existing result the suite observes.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            Set-CurrentEventEvidence
            { Complete-VerificationChange } | Should -Throw '*VERIFICATION_CHANGE_RETAINED_RUN_DUE*'
            Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/retained/junit.xml') -Value '<testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Existing result" classname="Existing UI" /></testsuite>'
            $selection=New-VerificationSelectionPlan -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaFeaturesPath))
            Complete-VerificationSelectionProof -Plan $selection -State $script:ChangeTestState -RunDirectory (Join-Path $root 'evidence/retained')
            Set-CurrentEventEvidence; Complete-VerificationChange | Out-Null
            $junitHash=(Get-FileHash -LiteralPath (Join-Path $root 'evidence/retained/junit.xml')).Hash
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Unrelated handler changed in the same UI module'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $file=Write-CurrentPlan -Id second -ReuseFirst
            $p=Read-Utf8Text -Path (Join-Path $root $file)|ConvertFrom-Json
            $p.retainedDispositions=@(@{suiteId='existing';decision='unaffected';reason='The changed handler has no path to the previously checked command.'})
            Write-Utf8TextAtomic -Path (Join-Path $root $file) -Value ($p|ConvertTo-Json -Depth 10)
            Start-VerificationChange -EvidencePath $file | Out-Null
            (New-VerificationSelectionPlan -ApplicationFeatureFiles @(Get-VanessaApplicationFeatureFiles -FeaturePath (Get-VanessaFeaturesPath))).mode | Should -BeExactly 'reuse'
            Set-CurrentObservation second; Set-CurrentEventEvidence
            (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
            (Get-FileHash -LiteralPath (Join-Path $root 'evidence/retained/junit.xml')).Hash | Should -BeExactly $junitHash
        }
    }
}

Describe 'Verification models and migration' {
    It 'resumes the same one-time default after interruption <boundary>' -TestCases @(@{boundary='before-env'},@{boundary='after-env'}) {
        param($boundary)
        $root=Join-Path $TestDrive ("Прерывание перехода "+$boundary); New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root '.dev.env') -Value "OTHER=Кириллица с пробелом`r`n"
            $script:InterruptMigration=$true
            $originalWrite=(Get-Command Write-Utf8TextAtomic).ScriptBlock
            $originalComplete=(Get-Command Complete-DotEnvPolicyReceipt).ScriptBlock
            function Write-Utf8TextAtomic {
                param($Path,$Value)
                if($script:InterruptMigration -and $boundary -eq 'before-env' -and $Path -eq (Join-Path $root '.dev.env')) { throw 'Simulated interruption before env' }
                & $originalWrite -Path $Path -Value $Value
            }
            function Complete-DotEnvPolicyReceipt {
                param($Receipt,$Path)
                if($script:InterruptMigration -and $boundary -eq 'after-env') { throw 'Simulated interruption after env' }
                & $originalComplete -Receipt $Receipt -Path $Path
            }
            { Invoke-VerificationModelPolicyTransition } | Should -Throw '*Simulated interruption*'
            $receipt=Get-DotEnvPolicyReceiptPath -Descriptor (Get-DotEnvPolicyTransitionDescriptor verification-model)
            (Read-Utf8Text -Path $receipt|ConvertFrom-Json).status | Should -BeExactly 'applying'
            $script:InterruptMigration=$false
            Invoke-VerificationModelPolicyTransition | Out-Null
            (Read-Utf8Text -Path $receipt|ConvertFrom-Json).status | Should -BeExactly 'completed'
            (Read-Utf8Text -Path (Join-Path $root '.dev.env')) | Should -BeExactly "OTHER=Кириллица с пробелом`r`nITL_VERIFICATION_MODEL=change`r`n"
        }
    }

    It 'defaults to change and keeps explicit cumulative and strict invalid settings' {
        $root=Join-Path $TestDrive 'Настройки с пробелом'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            function Get-EnvValue { param($Name) '' }
            Get-VerificationModel | Should -BeExactly 'change'
            function Get-EnvValue { param($Name) 'cumulative' }
            Get-VerificationModel | Should -BeExactly 'cumulative'
            function Get-EnvValue { param($Name) 'invalid' }
            { Get-VerificationModel } | Should -Throw '*VERIFICATION_MODEL_INVALID*'
        }
    }
    It 'migrates an existing absent value once, preserves later cumulative and restores setting and marker together' {
        $root=Join-Path $TestDrive 'Обновление с кириллицей'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            $before="OTHER=Кириллица с пробелом`r`n"
            Write-Utf8TextAtomic -Path (Join-Path $root '.dev.env') -Value $before
            $snapshot=New-WorkflowUpdateRollbackSnapshot -RelativePaths @('.dev.env','.agent-1c/migrations/verification-model-change-v1.json') -SnapshotParent (Join-Path $root '.agent-1c/snapshots/workflow-update')
            Invoke-VerificationModelPolicyTransition | Out-Null
            (Read-Utf8Text -Path (Join-Path $root '.dev.env')) | Should -Be ($before+"ITL_VERIFICATION_MODEL=change`r`n")
            Write-Utf8TextAtomic -Path (Join-Path $root '.dev.env') -Value ($before+"ITL_VERIFICATION_MODEL=cumulative`r`n")
            Invoke-VerificationModelPolicyTransition | Out-Null
            (Read-Utf8Text -Path (Join-Path $root '.dev.env')) | Should -Match 'cumulative'
            Restore-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
            (Read-Utf8Text -Path (Join-Path $root '.dev.env')) | Should -BeExactly $before
            Test-Path -LiteralPath (Join-Path $root '.agent-1c/migrations/verification-model-change-v1.json') | Should -BeFalse
            Remove-WorkflowUpdateRollbackSnapshot -Snapshot $snapshot
        }
    }
}

Describe 'Current change proof and whole task acceptance' {
    It 'accepts observed current behavior without a feature file and preserves task remainder (absent catalog: <WithoutCatalog>)' -TestCases @(@{WithoutCatalog=$false}, @{WithoutCatalog=$true}) {
        param($WithoutCatalog)
        $root=Join-Path $TestDrive ('Изменение без feature ' + $WithoutCatalog); New-ChangeFixture $root -WithoutCatalog:$WithoutCatalog
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Procedure Current() Message(42); EndProcedure'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            $plan=Write-CurrentPlan
            Start-VerificationChange -EvidencePath $plan | Out-Null
            $selection = Get-ItlVanessaVerificationSelectionPlan
            $selection.mode | Should -BeExactly 'reuse'
            $selection.catalogAvailable | Should -Be (-not $WithoutCatalog)
            $selection.reason | Should -Match 'One-off obligations'
            if ($WithoutCatalog) {
                Complete-VerificationSelectionProof -Plan $selection
                Test-Path -LiteralPath (Join-Path $root '.agent-1c/verification-selection/proof.json') | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $root 'tests/verification-suites.branch.json') | Should -BeFalse
            }
            { Complete-VerificationChange } | Should -Throw '*VERIFICATION_CHANGE_PENDING*'
            Set-CurrentObservation first
            Set-CurrentEventEvidence
            $actual=Complete-VerificationChange
            $actual.changeStatus | Should -BeExactly 'accepted'
            $acceptedTree=(Read-VerificationChange).tree
            & git -C $root gc --prune=now --quiet
            $LASTEXITCODE | Should -Be 0
            & git -C $root cat-file -e "$acceptedTree^{tree}"
            $LASTEXITCODE | Should -Be 0 -Because 'the accepted base must survive collection of unreferenced temporary trees'
            $actual.taskAccepted | Should -BeFalse
            @($actual.remaining) | Should -Contain 'AC-02'
            $history=(Read-VerificationChange).acceptedArtifact
            $historyHash=(Get-FileHash -LiteralPath (Join-Path $root $history.path)).Hash
            (Complete-VerificationChange).taskAccepted | Should -BeFalse
            (Get-FileHash -LiteralPath (Join-Path $root $history.path)).Hash | Should -BeExactly $historyHash
            @(Get-ChildItem -LiteralPath (Join-Path $root 'tests/features') -File).Count | Should -Be 0
            $state=Get-VerificationState -State $script:ChangeTestState
            $state.changeFreshPassed | Should -BeTrue
            $state.isFreshPassed | Should -BeFalse
            $state.taskAccepted | Should -BeFalse
        }
    }
    It 'preserves prior acceptance through an unrelated config load and observes only the new change' {
        $root=Join-Path $TestDrive 'Повтор без старого MCP'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Procedure Current() Message(42); EndProcedure'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            Set-CurrentObservation first; Set-CurrentEventEvidence; Complete-VerificationChange | Out-Null
            $firstHash=(Get-FileHash -LiteralPath (Get-VerificationOneOffProofPath first)).Hash
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Procedure Other() Message(2); EndProcedure'
            & git -C $root add -- src
            & git -C $root commit -qm 'A new commit cannot reset the accepted base'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Id second -Path 'src/cf/other.bsl' -ReuseFirst -Finish) | Out-Null
            @(Get-VerificationOneOffObligations).id | Should -Be @('second')
            Set-CurrentObservation second; Set-CurrentEventEvidence
            $actual=Complete-VerificationChange
            $actual.taskAccepted | Should -BeTrue
            (Get-FileHash -LiteralPath (Get-VerificationOneOffProofPath first)).Hash | Should -BeExactly $firstHash
            (Get-VerificationState -State $script:ChangeTestState).isFreshPassed | Should -BeTrue
            { Start-VerificationOneOffProof -ObligationId first } | Should -Throw '*VERIFICATION_ONE_OFF_OBLIGATION_MISSING*'
        }
    }
    It 'names an incomplete impact plan field instead of a PowerShell property error and accepts the completed plan' {
        $root=Join-Path $TestDrive 'Неполный план проверки'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Changed current'
            $file=Write-CurrentPlan
            $full=Join-Path $root $file
            $complete=Read-Utf8Text -Path $full
            Start-VerificationChange -EvidencePath $file | Out-Null
            $registered=(Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash
            # The registered plan becomes stale; its recovery receives an incomplete file.
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Changed current again'
            foreach ($text in '','[]','{}','{"status":"failed"}') {
                Write-Utf8TextAtomic -Path $full -Value $text
                { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_TASK_INVALID*plan-first.json*'feature'*" -Because "plan text '$text'"
            }
            foreach ($case in @(
                @{drop={param($p) $p.PSObject.Properties.Remove('taskId')};code='TASK_INVALID'}
                @{drop={param($p) $p.PSObject.Properties.Remove('checks')};code='CHECKS_MISSING'}
                @{drop={param($p) $p.PSObject.Properties.Remove('paths')};code='PATH_PENDING'}
                @{drop={param($p) $p.paths[0].PSObject.Properties.Remove('path')};code='PATH_PENDING'}
                @{drop={param($p) $p.paths[0].PSObject.Properties.Remove('reason')};code='PATH_PENDING'}
                @{drop={param($p) $p.paths[0].PSObject.Properties.Remove('checkIds')};code='PATH_UNCOVERED'}
                @{drop={param($p) $p.paths=@('src/cf/current.bsl')};code='PLAN_ENTRY_INVALID'}
                @{drop={param($p) $p.PSObject.Properties.Remove('criteria')};code='ACCEPTANCE_MISSING'}
                @{drop={param($p) $p.criteria[0].PSObject.Properties.Remove('id')};code='ACCEPTANCE_INCOMPLETE'}
                @{drop={param($p) $p.criteria[0].PSObject.Properties.Remove('expectedResult')};code='CRITERION_INVALID'}
                @{drop={param($p) $p.criteria[0].PSObject.Properties.Remove('decision')};code='CRITERION_INVALID'}
                @{drop={param($p) $p.criteria[0].PSObject.Properties.Remove('checkIds')};code='CRITERION_UNCOVERED'}
                @{drop={param($p) $p.criteria[0].decision='unaffected'};code='REUSE_UNPROVED'}
                @{drop={param($p) $p|Add-Member -Force retainedDispositions @([pscustomobject]@{reason='No suite named'})};code='SUITE_INVALID'}
            )) {
                $plan=$complete|ConvertFrom-Json; & $case.drop $plan
                Write-Utf8TextAtomic -Path $full -Value ($plan|ConvertTo-Json -Depth 10)
                { Start-VerificationChange -EvidencePath $file } | Should -Throw "*VERIFICATION_CHANGE_$($case.code)*" -Because "$($case.drop)"
            }
            (Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash | Should -BeExactly $registered
            # Completing the same file continues the original task.
            Write-Utf8TextAtomic -Path $full -Value $complete
            $updated=Start-VerificationChange -EvidencePath $file
            $updated.taskId | Should -BeExactly 'feature'
            $updated.tree | Should -BeExactly (Get-VerificationSelectionEffectiveTree)
            { Assert-VerificationChangeCurrent -Change (Read-VerificationChange) } | Should -Not -Throw
        }
    }
    It 'rejects omitted source, omitted criteria and post-plan edits without advancing the base' {
        $root=Join-Path $TestDrive 'Нельзя спрятать правку'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Changed current'
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/other.bsl') -Value 'Changed other'
            $plan=Write-CurrentPlan
            { Start-VerificationChange -EvidencePath $plan } | Should -Throw '*VERIFICATION_CHANGE_PATH_PENDING*'
            & git -C $root checkout -- src/cf/other.bsl
            $p=Read-Utf8Text -Path (Join-Path $root $plan)|ConvertFrom-Json
            $p.criteria=@($p.criteria|Where-Object id -eq 'AC-01')
            Write-Utf8TextAtomic -Path (Join-Path $root $plan) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $plan } | Should -Throw '*VERIFICATION_CHANGE_ACCEPTANCE_INCOMPLETE*'
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            $base=(Read-VerificationChange).baseTree
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Changed again'
            { Complete-VerificationChange } | Should -Throw '*VERIFICATION_CHANGE_STALE*'
            (Read-VerificationChange).baseTree | Should -BeExactly $base
            $script:ChangeTestState|Add-Member resetPhase 'git-reset-complete'
            $script:ChangeTestState|Add-Member resetNewHead ('1'*40)
            { Archive-VerificationChangeForReset -State $script:ChangeTestState } | Should -Throw '*VERIFICATION_CHANGE_RESET_OWNER_REQUIRED*'
            Test-Path -LiteralPath (Get-VerificationChangePath) | Should -BeTrue
            $script:ChangeTestState.resetPhase='runtime-initializing'
            $oldHash=(Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash
            Archive-VerificationChangeForReset -State $script:ChangeTestState
            Test-Path -LiteralPath (Get-VerificationChangePath) | Should -BeFalse
            (Get-FileHash -LiteralPath (Join-Path (Get-VerificationSelectionStateRoot) ('changes/reset-'+('1'*40)+'.json'))).Hash | Should -BeExactly $oldHash
        }
    }
    It 'retires the previous task suite and one-off receipts before reset cleanup' {
        $root=Join-Path $TestDrive 'Сброс доказательств'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            $selection=Get-VerificationSelectionStateRoot
            New-Item -ItemType Directory -Force -Path (Join-Path $selection 'one-off/history') | Out-Null
            $sources=[ordered]@{'proof.json'='{"schemaVersion":1,"suiteEvidence":[]}';'one-off/ui check.json'='{"status":"passed"}';'one-off/history/ui check-old.json'='{"status":"pending"}'}
            foreach ($name in $sources.Keys) { [IO.File]::WriteAllText((Join-Path $selection $name),$sources[$name],[Text.UTF8Encoding]::new($true)) }
            $hashes=@{}; foreach ($name in $sources.Keys) { $hashes[$name]=(Get-FileHash -LiteralPath (Join-Path $selection $name)).Hash }
            $state=[pscustomobject]@{resetPhase='git-reset-complete';resetNewHead=('2'*40)}
            { Archive-VerificationSelectionEvidenceForReset -State $state } | Should -Throw '*VERIFICATION_EVIDENCE_RESET_OWNER_REQUIRED*'
            foreach ($name in $sources.Keys) { Test-Path -LiteralPath (Join-Path $selection $name) | Should -BeTrue -Because $name }
            $state.resetPhase='runtime-initializing'
            # An interrupted earlier attempt left a partial copy; the repeat replaces it.
            $archive=Join-Path $selection ('changes/reset-'+('2'*40))
            New-Item -ItemType Directory -Force -Path $archive | Out-Null
            [IO.File]::WriteAllText((Join-Path $archive 'proof.json'),'{',[Text.UTF8Encoding]::new($false))
            Archive-VerificationSelectionEvidenceForReset -State $state
            foreach ($name in $sources.Keys) {
                Test-Path -LiteralPath (Join-Path $selection $name) | Should -BeFalse -Because $name
                (Get-FileHash -LiteralPath (Join-Path $archive $name)).Hash | Should -BeExactly $hashes[$name] -Because $name
            }
            Read-VerificationSelectionProof | Should -BeNullOrEmpty
            Archive-VerificationSelectionEvidenceForReset -State ([pscustomobject]@{})
        }
    }
    It 'cannot manufacture old acceptance or erase pending checks with a new task name' {
        $root=Join-Path $TestDrive 'Не терять приёмку'; New-ChangeFixture $root
        Enter-ChangeFixture $root {
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Changed'
            $plan=Write-CurrentPlan -ReuseFirst
            { Start-VerificationChange -EvidencePath $plan } | Should -Throw '*VERIFICATION_CHANGE_REUSE_UNPROVED*'
            Start-VerificationChange -EvidencePath (Write-CurrentPlan) | Out-Null
            $p=Read-Utf8Text -Path (Join-Path $root $plan)|ConvertFrom-Json; $p.taskId='different'
            Write-Utf8TextAtomic -Path (Join-Path $root $plan) -Value ($p|ConvertTo-Json -Depth 10)
            { Start-VerificationChange -EvidencePath $plan } | Should -Throw '*VERIFICATION_CHANGE_TASK_PENDING*'
        }
    }
}

Describe 'Automatic re-registration of an unchanged plan in check-dev-branch' {
    BeforeAll {
        function Enter-RebindFixture {
            param([string]$Root, [scriptblock]$Body)
            New-ChangeFixture $Root
            $module=Join-Path $Root 'src/cf/Общий модуль'
            New-Item -ItemType Directory -Force -Path $module | Out-Null
            [IO.File]::WriteAllText((Join-Path $module 'Модуль расчёта.bsl'),"Procedure Calc()`nEndProcedure`n",[Text.UTF8Encoding]::new($false))
            & git -C $Root config core.autocrlf false
            & git -C $Root add -- .
            & git -C $Root commit -qm 'module with LF reference'
            $script:RebindBody=$Body
            Enter-ChangeFixture $Root {
                $script:ChangeTestState | Add-Member createdFromCommit (Get-CurrentCommit)
                function Get-DevBranchKind { param($State) 'configuration' }
                function Assert-VerificationClassificationReady { param($Reason,[switch]$RequireVanessa,[switch]$RequireYAxUnit) }
                function Invoke-DevBranchVanessaRuntimeRelease { throw 'stop-after-change-preflight' }
                function Invoke-RebindCheck {
                    $output=@(& { try { Invoke-DevBranchCheck } catch { "FAILURE: $($_.Exception.Message)" } } 6>&1 | ForEach-Object { [string]$_ })
                    return ($output -join "`n")
                }
                function Set-RebindContent { param([string]$Text) [IO.File]::WriteAllText($script:RebindFull,$Text,[Text.UTF8Encoding]::new($false)) }
                $script:RebindPath='src/cf/Общий модуль/Модуль расчёта.bsl'
                $script:RebindFull=Join-Path $Root $script:RebindPath
                Set-RebindContent "Procedure Calc()`n  Fixed = 1;`nEndProcedure`n"
                $script:RebindPlan=Write-CurrentPlan -Path $script:RebindPath
                $script:RebindFirst=Start-VerificationChange -EvidencePath $script:RebindPlan
                . $script:RebindBody
            }
        }
    }

    It 'rebinds the unchanged plan to the edited tree, names line-ending repairs and stays deterministic except runToken' {
        Enter-RebindFixture (Join-Path $TestDrive 'Цикл правки теста') {
            # Repeating the manual registration on the same tree is deterministic.
            $repeat=Start-VerificationChange -EvidencePath $script:RebindPlan
            $strip={ param($v) $o=$v|ConvertTo-Json -Depth 16|ConvertFrom-Json; $o.PSObject.Properties.Remove('runToken'); $o.PSObject.Properties.Remove('lineEndingRepairedPaths'); $o|ConvertTo-Json -Depth 16 }
            (& $strip $repeat) | Should -BeExactly (& $strip $script:RebindFirst)
            $repeat.runToken | Should -Not -Be $script:RebindFirst.runToken

            # Next debugging round: the agent edits the planned file with CRLF.
            Set-RebindContent "Procedure Calc()`r`n  Fixed = 2;`r`nEndProcedure`r`n"
            $text=Invoke-RebindCheck
            $text | Should -Match 'stop-after-change-preflight'
            $text | Should -Not -Match 'VERIFICATION_CHANGE_STALE'
            $current=Read-VerificationChange
            $current.tree | Should -BeExactly (Get-VerificationSelectionEffectiveTree)
            $current.tree | Should -Not -Be $repeat.tree
            $current.status | Should -BeExactly 'pending'
            $current.runToken | Should -Not -Be $repeat.runToken
            $text | Should -Match ([regex]::Escape("rebound to tree $($current.tree); line endings restored: $script:RebindPath."))
            [IO.File]::ReadAllText($script:RebindFull) | Should -BeExactly "Procedure Calc()`n  Fixed = 2;`nEndProcedure`n"

            # A further edit is again one command; an unchanged tree needs no rebind.
            Set-RebindContent "Procedure Calc()`n  Fixed = 3;`nEndProcedure`n"
            (Invoke-RebindCheck) | Should -Match 'line endings restored: <none>\.'
            $token=(Read-VerificationChange).runToken
            (Invoke-RebindCheck) | Should -Not -Match 'rebound to tree'
            (Read-VerificationChange).runToken | Should -BeExactly $token
        }
    }

    It 'keeps VERIFICATION_CHANGE_STALE without registering for <Case>' -TestCases @(
        @{Case='a new path without a decision'},
        @{Case='a planned path that is no longer changed'},
        @{Case='an edited plan file'},
        @{Case='an edited requirement file'},
        @{Case='a changed assessor'}
    ) {
        param($Case)
        $script:RebindCase=$Case
        Enter-RebindFixture (Join-Path $TestDrive ('Барьер ' + $Case)) {
            # The accepted base predates the module, so removing it restores the base.
            if ($script:RebindCase -eq 'a planned path that is no longer changed') { Remove-Item -LiteralPath $script:RebindFull }
            else { Set-RebindContent "Procedure Calc()`n  Fixed = 2;`nEndProcedure`n" }
            switch ($script:RebindCase) {
                'a new path without a decision' { Write-Utf8TextAtomic -Path (Join-Path $Root 'src/cf/other.bsl') -Value 'Other changed' }
                'an edited plan file' { [IO.File]::AppendAllText((Join-Path $Root $script:RebindPlan), ' ') }
                'an edited requirement file' { Write-Utf8TextAtomic -Path (Join-Path $Root 'requirements.md') -Value 'AC-01: Current result. AC-02: Web acceptance. Clarified.' }
                'a changed assessor' { function global:Test-VerificationChangeAssessorRevision { 'changed' } }
            }
            try {
                $before=(Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash
                $text=Invoke-RebindCheck
                $text | Should -Match 'FAILURE: VERIFICATION_CHANGE_STALE: .*begin-verification-change -VerificationEvidencePath'
                $text | Should -Not -Match 'rebound to tree'
                (Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash | Should -BeExactly $before
                if ($script:RebindCase -eq 'a new path without a decision') {
                    { Start-VerificationChange -EvidencePath $script:RebindPlan } | Should -Throw "*VERIFICATION_CHANGE_PATH_PENDING: 'src/cf/other.bsl'*"
                }
            } finally { Remove-Item -LiteralPath 'Function:\Test-VerificationChangeAssessorRevision' -ErrorAction SilentlyContinue }
        }
    }

    It 'never registers from selection planning' {
        Enter-RebindFixture (Join-Path $TestDrive 'Выбор наборов без записи') {
            Set-RebindContent "Procedure Calc()`n  Fixed = 2;`nEndProcedure`n"
            $before=(Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash
            { Get-VerificationChangeSelectionPlan -Plan ([pscustomobject]@{mode='full';selectedSuiteIds=@();acceptanceSuiteIds=@()}) } | Should -Throw '*VERIFICATION_CHANGE_STALE*'
            (Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash | Should -BeExactly $before
        }
    }

    It 'keeps an accepted change behind VERIFICATION_CHANGE_STALE' {
        $root=Join-Path $TestDrive 'Принятое изменение'
        New-ChangeFixture $root -WithoutCatalog
        Enter-ChangeFixture $root {
            function Get-DevBranchKind { param($State) 'configuration' }
            function Assert-VerificationClassificationReady { param($Reason,[switch]$RequireVanessa,[switch]$RequireYAxUnit) }
            function Invoke-DevBranchVanessaRuntimeRelease { throw 'stop-after-change-preflight' }
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix'
            $script:ChangeTestState.lastConfigDesignerFingerprint=(Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
            Start-VerificationChange -EvidencePath (Write-CurrentPlan -Finish) | Out-Null
            Set-CurrentObservation first; Set-CurrentEventEvidence
            (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
            Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/current.bsl') -Value 'Current fix after acceptance'
            $before=(Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash
            { Invoke-DevBranchCheck } | Should -Throw '*VERIFICATION_CHANGE_STALE*'
            (Get-FileHash -LiteralPath (Get-VerificationChangePath)).Hash | Should -BeExactly $before
            (Read-VerificationChange).status | Should -BeExactly 'accepted'
        }
    }
}

Describe 'Accepted result after a refresh' {
    BeforeAll {
        function Enter-RefreshFixture {
            # A branch whose accepted result rests on two suites and one observation.
            param([string]$Name, [scriptblock]$Body)
            $root = Join-Path $TestDrive "Обновление ветки $Name"
            New-ChangeFixture $root -WithoutCatalog
            & git -C $root config core.autocrlf false
            foreach ($module in 'Свой', 'Общий', 'Отчёты', 'Чужой') {
                New-Item -ItemType Directory -Force -Path (Join-Path $root "src/cf/CommonModules/$module/Ext") | Out-Null
                [IO.File]::WriteAllText((Join-Path $root "src/cf/CommonModules/$module/Ext/Module.bsl"), "// $module`n`n`n`n// конец`n", [Text.UTF8Encoding]::new($false))
            }
            [IO.File]::WriteAllText((Join-Path $root 'src/cf/Configuration.xml'), "<Objects>`n<A/>`n<B/>`n<C/>`n<D/>`n</Objects>`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root 'src/cf/ConfigDumpInfo.xml'), "<Dump/>`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root 'tests/features/Orders.feature'), "Функционал: Orders UI`nСценарий: Create order`nКогда Данные готовы`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $root 'tests/features/Reports.feature'), "Функционал: Reports UI`nСценарий: Show report`nКогда Данные готовы`n", [Text.UTF8Encoding]::new($false))
            $catalog = @{ schemaVersion = 1; suites = @(
                @{ id = 'orders'; purpose = 'acceptance'; featurePaths = @('tests/features/Orders.feature'); ownerPaths = @('src/cf/CommonModules/Свой/Ext/Module.bsl', 'src/cf/CommonModules/Общий/Ext/Module.bsl') }
                @{ id = 'reports'; purpose = 'acceptance'; featurePaths = @('tests/features/Reports.feature'); ownerPaths = @('src/cf/CommonModules/Отчёты/Ext/Module.bsl') }
            ) }
            [IO.File]::WriteAllText((Join-Path $root 'tests/verification-suites.branch.json'), ($catalog | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
            & git -C $root add -- .; & git -C $root commit -qm 'configuration'
            & git -C $root checkout -q -b itldev/change
            $script:RefreshBody = $Body
            Enter-ChangeFixture $root {
                function Get-DevBranchKind { param($State) 'configuration' }
                function Get-DevBranchResultTransferBaseCommit { param($State) (Get-GitOutput @('rev-parse', 'master')).Trim() }
                function Set-RefreshSource { param([string]$Path, [string]$Old, [string]$New) $full = Join-Path $root $Path; Write-Utf8TextAtomic -Path $full -Value ((Read-Utf8Text -Path $full).Replace($Old, $New)) }
                function Set-RefreshLoaded {
                    # The load, the database update and the event log of an ordinary check.
                    $script:ChangeTestState.lastConfigDesignerFingerprint = (Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
                    Set-CurrentEventEvidence
                }
                function Invoke-RefreshMerge {
                    param([scriptblock]$Master)
                    & git -C $root checkout -q master
                    . $Master
                    & git -C $root add -- .; & git -C $root commit -qm 'other work'
                    & git -C $root checkout -q itldev/change
                    & git -C $root merge -q --no-edit master
                    $LASTEXITCODE | Should -Be 0
                }
                function Invoke-RefreshCarry { return (@(& { Update-VerificationChangeForCurrentTree -State $script:ChangeTestState | Out-Null } 6>&1 | ForEach-Object { [string]$_ }) -join "`n") }
                $own = 'src/cf/CommonModules/Свой/Ext/Module.bsl'
                Set-RefreshSource $own '// Свой' '// Свой исправлен'
                Set-RefreshSource 'src/cf/Configuration.xml' '<A/>' "<A/>`n<Own/>"
                Set-RefreshSource 'src/cf/ConfigDumpInfo.xml' '<Dump/>' '<Dump own="1"/>'
                & git -C $root commit -qam 'own change'
                $plan = @{
                    taskId = 'feature'; requirementPaths = @('requirements.md')
                    checks = @(@{ suiteId = 'orders'; reason = 'The own edit changes the created order.' }, @{ suiteId = 'reports'; reason = 'AC-02 needs the current report.' }, @{ id = 'seen'; expectedResult = 'Seen in the form'; inputPaths = @($own, 'src/cf/Configuration.xml', 'src/cf/other.bsl'); admissibleProof = @('runtime-observation') })
                    paths = @(@{ path = $own; checkIds = @('vanessa/orders', 'seen'); reason = 'Changed behavior.' }, @{ path = 'src/cf/Configuration.xml'; checkIds = @('seen'); reason = 'New object.' })
                    criteria = @(@{ id = 'AC-01'; expectedResult = 'Current result'; decision = 'check'; checkIds = @('vanessa/orders') }, @{ id = 'AC-02'; expectedResult = 'Web acceptance'; decision = 'check'; checkIds = @('vanessa/reports') })
                    retainedDispositions = @()
                }
                if ($script:RefreshSeenInputs) { $plan.checks[2].inputPaths = $script:RefreshSeenInputs; $plan.paths[1].checkIds = @('seen-root'); $plan.checks += @{ id = 'seen-root'; expectedResult = 'Loaded'; inputPaths = @('src/cf/Configuration.xml'); admissibleProof = @('loaded-target') } }
                $plan.criteria += @{ id = 'AC-03'; expectedResult = 'Seen in the form'; decision = 'check'; checkIds = @('seen') }
                Write-Utf8TextAtomic -Path (Join-Path $root 'evidence/plan.json') -Value ($plan | ConvertTo-Json -Depth 10)
                Start-VerificationChange -EvidencePath 'evidence/plan.json' | Out-Null
                Set-RefreshLoaded
                Set-CurrentObservation seen
                $run = Join-Path $root 'evidence/run'
                Write-Utf8TextAtomic -Path (Join-Path $run 'junit.xml') -Value '<testsuites><testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Create order" classname="Orders UI" /></testsuite><testsuite tests="1" failures="0" errors="0" skipped="0"><testcase name="Show report" classname="Reports UI" /></testsuite></testsuites>'
                Complete-VerificationSelectionProof -Plan (Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned) -State $script:ChangeTestState -RunDirectory $run
                (Complete-VerificationChange).changeStatus | Should -BeExactly 'accepted'
                $script:RefreshAccepted = Read-VerificationChange
                . $script:RefreshBody
            }
        }
        $script:RefreshSeenInputs = @('src/cf/CommonModules/Свой/Ext/Module.bsl')
    }

    It 'carries the accepted result over independent work without a scenario, twice in a row' {
        Enter-RefreshFixture 'независимая' {
            Invoke-RefreshMerge {
                Set-RefreshSource 'src/cf/CommonModules/Чужой/Ext/Module.bsl' '// Чужой' '// Чужой изменён'
                Set-RefreshSource 'src/cf/Configuration.xml' '<D/>' "<D/>`n<Other/>"
            }
            $output = Invoke-RefreshCarry
            foreach ($id in 'vanessa/orders', 'vanessa/reports', 'seen') { $output | Should -Match ([regex]::Escape($id)) }
            $carried = Read-VerificationChange
            $carried.status | Should -BeExactly 'pending'
            $carried.tree | Should -BeExactly (Get-VerificationSelectionEffectiveTree)
            $carried.carriedFrom.tree | Should -BeExactly $script:RefreshAccepted.tree
            @($carried.criteria | Where-Object decision -cne 'unaffected').Count | Should -Be 0

            # The database still has to be loaded and its event log read.
            (Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)).passed | Should -BeFalse
            Set-RefreshLoaded
            $selection = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned
            $selection.mode | Should -BeExactly 'reuse'
            @($selection.selectedSuiteIds).Count | Should -Be 0

            # Another refresh may arrive before the carried result is completed.
            Invoke-RefreshMerge { Set-RefreshSource 'src/cf/CommonModules/Чужой/Ext/Module.bsl' '// конец' '// ещё правка' }
            Invoke-RefreshCarry | Out-Null
            Set-RefreshLoaded
            $assessment = Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)
            $assessment.passed | Should -BeTrue -Because (@($assessment.issues) + @($assessment.oneOffIssues) -join '; ')
            $completed = Complete-VerificationChange
            $completed.taskAccepted | Should -BeTrue
            (Read-VerificationChange).masterCommit | Should -BeExactly (Get-GitOutput @('rev-parse', 'master')).Trim()
        }
    }

    It 'observes again only the check whose input changed' {
        Enter-RefreshFixture 'вход проверки' {
            Invoke-RefreshMerge { Set-RefreshSource 'src/cf/CommonModules/Общий/Ext/Module.bsl' '// Общий' '// Общий изменён' }
            Invoke-RefreshCarry | Out-Null
            Set-RefreshLoaded
            $selection = Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned
            $selection.selectedSuiteIds | Should -Be @('orders')
            $criteria = (Read-VerificationChange).criteria
            ($criteria | Where-Object id -eq 'AC-01').decision | Should -BeExactly 'check'
            ($criteria | Where-Object id -eq 'AC-03').decision | Should -BeExactly 'unaffected'
        }
    }

    It 'repeats the covering checks when master changed the same module' {
        Enter-RefreshFixture 'тот же модуль' {
            Invoke-RefreshMerge { Set-RefreshSource 'src/cf/CommonModules/Свой/Ext/Module.bsl' '// конец' '// конец коллеги' }
            Invoke-RefreshCarry | Out-Null
            Set-RefreshLoaded
            (Get-ItlVanessaVerificationSelectionPlan -YAxUnitVerificationPlanned).selectedSuiteIds | Should -Be @('orders')
            $assessment = Get-VerificationChangeAssessment -State $script:ChangeTestState -Fingerprint (Get-VerificationFingerprint)
            $assessment.passed | Should -BeFalse
            (Read-VerificationChange).checks.id | Should -Contain 'seen'
        }
    }

    It 'does not carry <Case>' -TestCases @(
        @{ Case = 'an edit of the branch' }, @{ Case = 'an uncovered part of a branch object' }, @{ Case = 'a changed verification owner' }
    ) {
        param($Case)
        $script:RefreshCase = $Case
        Enter-RefreshFixture $Case {
            Invoke-RefreshMerge {
                Set-RefreshSource 'src/cf/CommonModules/Чужой/Ext/Module.bsl' '// Чужой' '// Чужой изменён'
                if ($script:RefreshCase -eq 'an uncovered part of a branch object') { Write-Utf8TextAtomic -Path (Join-Path $root 'src/cf/CommonModules/Свой.xml') -Value '<Module/>' }
                if ($script:RefreshCase -eq 'a changed verification owner') { Write-Utf8TextAtomic -Path (Join-Path $root '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1') -Value '# new' }
            }
            if ($script:RefreshCase -eq 'an edit of the branch') { Set-RefreshSource 'src/cf/CommonModules/Свой/Ext/Module.bsl' 'исправлен' 'исправлен иначе' }
            Invoke-RefreshCarry | Should -Match 'not carried'
            (Read-VerificationChange).runToken | Should -BeExactly $script:RefreshAccepted.runToken
            { Assert-VerificationChangeReady -State $script:ChangeTestState } | Should -Throw '*VERIFICATION_CHANGE_STALE*'
        }
    }

    It 'needs no decision for the dump cursor and accepts an older plan that has one' {
        Enter-RefreshFixture 'курсор выгрузки' {
            @($script:RefreshAccepted.systemInput.platformPaths) | Should -Be @('src/cf/ConfigDumpInfo.xml')
            $script:RefreshAccepted.paths.path | Should -Not -Contain 'src/cf/ConfigDumpInfo.xml'
        }
    }
}
