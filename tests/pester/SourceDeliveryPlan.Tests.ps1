BeforeAll { . (Join-Path $PSScriptRoot 'SourceDeliveryPlan.TestSupport.ps1') }

Describe 'Delivery v3 immutable selective plan' {
    AfterEach { Exit-DeliveryPlanFixtureEnvironment -Snapshot $script:deliveryPlanFixtureEnvironment }

    It 'does not turn an unknown resource wait into a static ETA and retains a ready work estimate' {
        $preview=[pscustomobject]@{estimatedSeconds=8;durationMs=1000;executedCount=1;reusedCount=0;
            admission=[pscustomobject]@{state='waiting-for-host-memory'};
            files=@([pscustomobject]@{path='owned.Tests.ps1';execution='execute';estimatedSeconds=8;reason='changed owner inputs';changedInputs=@()})}
        $plan=[pscustomobject]@{stages=@([pscustomobject]@{id='develop.static'});requireRelease=$false}
        $runs=@([pscustomobject]@{mode='Develop';status='passed';stages=@([pscustomobject]@{name='other-static';durationMs=1000})})
        $blocked=Get-DeliveryStaticReuseEstimate -Preview $preview -Plan $plan -Runs $runs
        $blocked.estimatedSeconds | Should -BeNullOrEmpty
        $blocked.basis | Should -Match 'waiting-for-host-memory'
        $blocked.pesterSeconds | Should -Be 8
        $preview.admission.state='ready'
        (Get-DeliveryStaticReuseEstimate -Preview $preview -Plan $plan -Runs $runs).estimatedSeconds | Should -Be 10
    }
    It 'does not present the gate subtotal as a command ETA when preparation and preliminary Full are unmeasured' {
        $plan=[pscustomobject]@{timeEstimate=[pscustomobject]@{estimatedSeconds=8048;note='gate estimate'}}
        Add-DeliveryPreparationEstimate -Plan $plan -Preparation ([pscustomobject]@{requiresStateChange=$true}) -PendingCompatibility
        $plan.timeEstimate.estimatedSeconds | Should -BeNullOrEmpty
        $plan.timeEstimate.gateEstimatedSeconds | Should -Be 8048
        $plan.timeEstimate.unmeasuredPreparation | Should -Contain 'stand-preparation-and-capture'
        $plan.timeEstimate.unmeasuredPreparation | Should -Contain 'preliminary-compatibility-Full'
        $plan.timeEstimate.preparationSpentSeconds | Should -Be 0
        $next=[pscustomobject]@{timeEstimate=[pscustomobject]@{estimatedSeconds=8048;note='gate estimate'}}
        Add-DeliveryPreparationEstimate -Plan $next -CompletedPreparation ([pscustomobject]@{durationMs=123001})
        $next.timeEstimate.preparationSpentSeconds | Should -Be 124
        $next.timeEstimate.unmeasuredPreparation | Should -Not -Contain 'stand-preparation-and-capture'
    }
    It 'retains passed qualification timing after a burst of Targeted runs without reading raw records' {
        function Get-DeliveryRunHistory {
            param([int]$Limit,[switch]$IncludeDetails)
            $script:timingHistoryLimit=$Limit
            [pscustomobject]@{lastRuns=@(@(1..40|ForEach-Object {[pscustomobject]@{mode='Targeted';status='passed'}})+
                @([pscustomobject]@{mode='Develop';status='failed'},[pscustomobject]@{mode='Develop';status='passed';stages=@(@{name='develop-e2e-fresh';status='passed';durationMs=2400000})},[pscustomobject]@{mode='Release';status='passed';stages=@()})) | Select-Object -First $Limit}
        }
        $runs=@(Get-DeliveryPlanTimingRuns)
        $script:timingHistoryLimit | Should -BeGreaterThan 40
        @($runs.mode) | Should -Be @('Develop','Release')
        $plan=[pscustomobject]@{executedBudgetSeconds=3600;stages=@(@{id='develop.fresh';mode='Develop';execution='execute';budgetSeconds=3600})}
        $estimate=Get-DeliveryPlanTimeEstimate -Plan $plan -Runs $runs
        $estimate.estimatedSeconds | Should -Be 2400
        $estimate.stages[0].sampleCount | Should -Be 1
    }
    It 'estimates a Release capability from executed component time without charging aggregate or reused proof time' {
        $plan=[pscustomobject]@{executedBudgetSeconds=1500;stages=@(@{id='release.ondemand-mcp';mode='Release';execution='execute';budgetSeconds=1500})}
        $runs=@(
            [pscustomobject]@{mode='Release';status='passed';stages=@(@{name='release-e2e';status='passed';durationMs=1800000});releaseE2E=@{slowestStages=@(@{name='ondemand-mcp';execution='executed';durationMs=110000})}},
            [pscustomobject]@{mode='Release';status='passed';releaseE2E=@{slowestStages=@(@{name='ondemand-mcp';execution='reused';durationMs=0;proofDurationMs=999000})}})
        $estimate=Get-DeliveryPlanTimeEstimate -Plan $plan -Runs $runs
        $estimate.estimatedSeconds | Should -Be 110
        $estimate.stages[0].sampleCount | Should -Be 1
        (Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($runs[1])).estimatedSeconds | Should -BeNullOrEmpty
    }
    It 'batch-matches the same ordered Unicode inventory with the original wildcard semantics' {
        $paths=@('scripts/a.ps1','SCRIPTS/b.PS1','tests/путь с пробелом/a.Tests.ps1','src/a[1].bsl','src/a1.bsl','other/file')
        foreach($patterns in @(@('scripts/*'),@('tests/*/*.Tests.ps1','scripts/?.ps1'),@('src/a[1].bsl'),@('src/a`[1`].bsl'),@('missing/*'),@('*','scripts/*'))) {
            $expected=@(foreach($path in $paths) {
                foreach($pattern in $patterns) {if(Test-QualityPathPattern -Path $path -Pattern $pattern) {$path;break}}
            })
            @(Select-QualityPaths -Paths $paths -Pattern $patterns) -join "`n" | Should -BeExactly ($expected -join "`n")
        }
    }

    It 'finds binding in the real <Layout> cache layout without provisioning and rejects changed bytes' -TestCases @(@{Layout='canonical'},@{Layout='shared-sha'},@{Layout='installed-sha'}) {
        param($Layout)
        $repo=New-PlanRepository
        $cache=Join-Path $TestDrive 'cache with spaces'
        $sha=@{}; $files=@{
            ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE='build/third-party/vanessa-automation/1-r1/archive.zip'
            VANESSA_MCP_CLIENT_CFE_PATH='build/third-party/client-mcp/client.cfe'
            ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE='tools/itl-ondemand-mcp/build/mcp.exe'
        }
        $previous=@{}
        try {
            foreach($key in @('ITL_ARTIFACT_CACHE_ROOT','ITL_ONDEMAND_MCP_INSTALL_ROOT')) {
                $previous[$key]=[Environment]::GetEnvironmentVariable($key,'Process')
                [Environment]::SetEnvironmentVariable($key,(Join-Path $cache $key),'Process')
            }
            foreach($name in $files.Keys) {
                $previous[$name]=[Environment]::GetEnvironmentVariable($name,'Process')
                [Environment]::SetEnvironmentVariable($name,$null,'Process')
                $path=Join-Path $cache $files[$name]
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
                [IO.File]::WriteAllText($path,$name,[Text.UTF8Encoding]::new($false))
                $sha[$name]=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            $deps=@{vanessaAutomation=@{sha256=$sha.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE;compatibilityVersion='1';downstreamRevision='r1';assetName='archive.zip'};
                vanessaMcp=@{clientMcp=@{sha256=$sha.VANESSA_MCP_CLIENT_CFE_PATH;version='1';assetName='client.cfe'}};
                itlOndemandMcp=@{sha256=$sha.ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE;version='1';assetName='mcp.exe'}}
            New-Item -ItemType Directory -Force -Path (Join-Path $repo.root 'templates') | Out-Null
            [IO.File]::WriteAllText((Join-Path $repo.root 'templates/dependency-lock.json'),(@{dependencies=$deps}|ConvertTo-Json -Depth 6))
            if($Layout -eq 'shared-sha') {
                $shared=Join-Path $repo.root ('.git/itl/dependencies/vanessa-automation/1-r1/'+$sha.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE+'-archive.zip')
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $shared) | Out-Null
                Move-Item -LiteralPath (Join-Path $cache $files.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE) -Destination $shared
                # An invalid legacy alias must not conceal the SHA-keyed file.
                [IO.File]::WriteAllText((Join-Path (Split-Path -Parent $shared) 'archive.zip'),'wrong alias')
            }
            if($Layout -eq 'installed-sha') {
                foreach($key in @('VANESSA_MCP_CLIENT_CFE_PATH','ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE')) {
                    $destination=if($key -eq 'VANESSA_MCP_CLIENT_CFE_PATH') {
                        Join-Path $env:ITL_ARTIFACT_CACHE_ROOT ('vanessa-mcp-clientMcp/1/'+$sha[$key]+'/client.cfe')
                    } else {Join-Path $env:ITL_ONDEMAND_MCP_INSTALL_ROOT ('1/'+$sha[$key]+'/mcp.exe')}
                    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
                    Move-Item -LiteralPath (Join-Path $cache $files[$key]) -Destination $destination
                }
            }
            $binding=Find-SourceE2EArtifactBinding -RepositoryRoot $repo.root -SearchRoot @($cache)
            $binding | Should -Not -BeNullOrEmpty
            (Get-SourceE2EArtifactBindingHashes -RepositoryRoot $repo.root -Binding $binding).Count | Should -Be 3
            $same=Find-SourceE2EArtifactBinding -RepositoryRoot $repo.root -SearchRoot @($cache)
            $same.paths.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE | Should -BeExactly $binding.paths.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE
            if($Layout -eq 'installed-sha') {
                foreach($key in @('VANESSA_MCP_CLIENT_CFE_PATH','ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE')) {
                    $exact=$binding.paths.$key; $bytes=[IO.File]::ReadAllBytes($exact)
                    [IO.File]::WriteAllText($exact,'corrupt cached artifact')
                    $missing=''
                    Find-SourceE2EArtifactBinding -RepositoryRoot $repo.root -SearchRoot @($cache) -MissingInput ([ref]$missing) | Should -BeNullOrEmpty
                    $missing | Should -BeExactly $key
                    [IO.File]::WriteAllBytes($exact,$bytes)
                }
            }
            if($Layout -eq 'shared-sha') {
                $bytes=[IO.File]::ReadAllBytes($shared)
                [IO.File]::WriteAllText($shared,'changed immutable bytes')
                $missing=''
                Find-SourceE2EArtifactBinding -RepositoryRoot $repo.root -SearchRoot @($cache) -MissingInput ([ref]$missing) | Should -BeNullOrEmpty
                $missing | Should -BeExactly 'ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE'
                [IO.File]::WriteAllBytes($shared,$bytes)
            }
            $bad=Join-Path $TestDrive 'corrupt.cfe'; [IO.File]::WriteAllText($bad,'corrupt')
            [Environment]::SetEnvironmentVariable('VANESSA_MCP_CLIENT_CFE_PATH',$bad,'Process')
            {Find-SourceE2EArtifactBinding -RepositoryRoot $repo.root -SearchRoot @($cache)} | Should -Throw '*SOURCE_E2E_ARTIFACT_HASH_MISMATCH*'
        } finally {
            foreach($name in $previous.Keys) {[Environment]::SetEnvironmentVariable($name,$previous[$name],'Process')}
        }
    }

    # 2026-11-20 publication: the unreleased facade 0.4.37 was built in its task
    # worktree, the candidate was another worktree, and the binding stopped at
    # ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE, so the stand fetched an absent release.
    It 'finds an unreleased facade and relay in the task worktree that built them' {
        $repo=New-PlanRepository
        $cache=Join-Path $TestDrive ('empty caches ' + [guid]::NewGuid().ToString('N'))
        $taskRoot=Join-Path $TestDrive ('задача с пробелом ' + [guid]::NewGuid().ToString('N'))
        $candidateRoot=Join-Path $TestDrive ('кандидат публикации ' + [guid]::NewGuid().ToString('N'))
        & git -C $repo.root worktree add --quiet --detach $taskRoot HEAD
        & git -C $repo.root worktree add --quiet --detach $candidateRoot HEAD
        $files=[ordered]@{
            ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE=@{root=$repo.root; relative='build/third-party/vanessa-automation/1-r1/archive.zip'}
            VANESSA_MCP_CLIENT_CFE_PATH=@{root=$repo.root; relative='build/third-party/client-mcp/client.cfe'}
            ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE=@{root=$taskRoot; relative='tools/itl-ondemand-mcp/build/mcp.exe'}
            ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE=@{root=$taskRoot; relative='tools/itl-ondemand-mcp/build/relay.exe'}
        }
        $sha=@{}; $previous=@{}
        try {
            foreach($key in @('ITL_ARTIFACT_CACHE_ROOT','ITL_ONDEMAND_MCP_INSTALL_ROOT')) {
                $previous[$key]=[Environment]::GetEnvironmentVariable($key,'Process')
                [Environment]::SetEnvironmentVariable($key,(Join-Path $cache $key),'Process')
            }
            foreach($name in $files.Keys) {
                $previous[$name]=[Environment]::GetEnvironmentVariable($name,'Process')
                [Environment]::SetEnvironmentVariable($name,$null,'Process')
                $path=Join-Path $files[$name].root $files[$name].relative
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
                [IO.File]::WriteAllText($path,$name,[Text.UTF8Encoding]::new($false))
                $sha[$name]=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            # A stale build at the same path in the candidate is never accepted.
            $stale=Join-Path $candidateRoot 'tools/itl-ondemand-mcp/build/mcp.exe'
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $stale) | Out-Null
            [IO.File]::WriteAllText($stale,'previous facade build')
            $deps=@{vanessaAutomation=@{sha256=$sha.ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE;compatibilityVersion='1';downstreamRevision='r1';assetName='archive.zip'};
                vanessaMcp=@{clientMcp=@{sha256=$sha.VANESSA_MCP_CLIENT_CFE_PATH;version='1';assetName='client.cfe'}};
                itlOndemandMcp=@{sha256=$sha.ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE;version='1';assetName='mcp.exe'};
                itlOndemandRelay=@{sha256=$sha.ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE;version='1.0.0';assetName='relay.exe'}}
            New-Item -ItemType Directory -Force -Path (Join-Path $candidateRoot 'templates') | Out-Null
            [IO.File]::WriteAllText((Join-Path $candidateRoot 'templates/dependency-lock.json'),(@{dependencies=$deps}|ConvertTo-Json -Depth 6))

            $missing=''
            $binding=Find-SourceE2EArtifactBinding -RepositoryRoot $candidateRoot -MissingInput ([ref]$missing)
            $missing | Should -BeNullOrEmpty
            $binding | Should -Not -BeNullOrEmpty
            $binding.paths.ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE | Should -Be ([IO.Path]::GetFullPath((Join-Path $taskRoot 'tools/itl-ondemand-mcp/build/mcp.exe')))
            $binding.paths.ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE | Should -Be ([IO.Path]::GetFullPath((Join-Path $taskRoot 'tools/itl-ondemand-mcp/build/relay.exe')))
            (Get-SourceE2EArtifactBindingHashes -RepositoryRoot $candidateRoot -Binding $binding).Count | Should -Be 4

            # The published supervisor dot-sources this candidate discovery next to its own
            # older git-path-list.ps1, which has no worktree lister (2026-11-20 retry).
            $scripts=Join-Path $PSScriptRoot '..\..\scripts'
            $helperText=[IO.File]::ReadAllText((Join-Path $scripts 'git-path-list.ps1'))
            $tokens=$null; $errors=$null
            $ast=[Management.Automation.Language.Parser]::ParseInput($helperText,[ref]$tokens,[ref]$errors)
            $lister=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-RepositoryWorktreeRoots'},$true)
            $lister | Should -Not -BeNullOrEmpty
            $olderHelper=Join-Path $TestDrive ('older supervisor helper ' + [guid]::NewGuid().ToString('N') + '.ps1')
            [IO.File]::WriteAllText($olderHelper,$helperText.Remove($lister.Extent.StartOffset,$lister.Extent.EndOffset-$lister.Extent.StartOffset),[Text.UTF8Encoding]::new($true))
            $runspace=[powershell]::Create()
            try {
                [void]$runspace.AddScript({
                    param($OlderHelper,$Identity,$Discovery,$Root)
                    . $OlderHelper; . $Identity
                    $before=[bool](Get-Command Get-RepositoryWorktreeRoots -ErrorAction SilentlyContinue)
                    & { param($module,$candidate) . $module; [pscustomobject]@{before=$before;binding=Find-SourceE2EArtifactBinding -RepositoryRoot $candidate} } $Discovery $Root
                }).AddArgument($olderHelper).AddArgument((Join-Path $scripts 'stand-env-identity.ps1')).AddArgument((Join-Path $scripts 'source-e2e-artifact-discovery.ps1')).AddArgument($candidateRoot)
                $older=@($runspace.Invoke())
                @($runspace.Streams.Error) | Should -BeNullOrEmpty
            } finally { $runspace.Dispose() }
            $older[0].before | Should -BeFalse
            $older[0].binding.paths.ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE | Should -Be $binding.paths.ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE

            # Changed bytes in the task worktree are not exact: the binding stays incomplete.
            [IO.File]::WriteAllText((Join-Path $taskRoot 'tools/itl-ondemand-mcp/build/relay.exe'),'rebuilt relay')
            $missing=''
            Find-SourceE2EArtifactBinding -RepositoryRoot $candidateRoot -MissingInput ([ref]$missing) | Should -BeNullOrEmpty
            $missing | Should -BeExactly 'ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE'
        } finally {
            foreach($name in $previous.Keys) {[Environment]::SetEnvironmentVariable($name,$previous[$name],'Process')}
            & git -C $repo.root worktree remove --force $candidateRoot 2>$null
            & git -C $repo.root worktree remove --force $taskRoot 2>$null
        }
    }
    It 'passes the read-only SHA-validated artifact binding to planner identity and requires current static before reuse' {
        $repo=New-PlanRepository; $script:Root=$repo.root; $catalog=New-PlanCatalog
        $script:GateScript=Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog {$catalog}; Mock Test-QualityContractCatalog {$true}
        Mock Resolve-QualityContractsForPaths {[pscustomobject]@{contracts=@($catalog.contracts[0]);tests=@();unknownPaths=@()}}
        Mock Resolve-DevelopE2EJourneyPlanCore {[pscustomobject]@{journeys=@('fresh');unknownPaths=@()}}
        $artifact=[pscustomobject]@{schemaVersion=1;kind='itl-source-e2e-artifact-binding';paths=@{}}
        Mock Find-SourceE2EArtifactBinding {$artifact}
        Mock Get-SourceE2EArtifactBindingHashes {@{locked='verified'}}
        Mock Get-DevelopE2EInputIdentity {[pscustomobject]@{fingerprint=('a'*64);inventory=@{external=@{standStateSha256=('c'*64)}}}}
        Mock Get-DevelopE2EAncestorQualification {[pscustomobject]@{continuation=@{proofKind='pending-current-static'}}}
        $plan=New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        @($plan.stages.execution) | Should -Be @('execute','reuse')
        Should -Invoke Get-DevelopE2EInputIdentity -Times 1 -Exactly -ParameterFilter {$ArtifactBinding -eq $artifact}
        Should -Invoke Get-DevelopE2EAncestorQualification -Times 1 -Exactly -ParameterFilter {$AllowPendingStatic}
        Should -Invoke Get-SourceE2EArtifactBindingHashes -Times 1 -Exactly
        Should -Invoke Test-QualityContractCatalog -Times 1 -Exactly
    }

    It 'reports observed time separately from deadlines and never charges reused journeys their timeout' {
        $plan=[pscustomobject]@{executedBudgetSeconds=13200;stages=@(
            @{id='develop.static';mode='Develop';execution='execute';budgetSeconds=4200},
            @{id='develop.upgrade';mode='Develop';execution='execute';budgetSeconds=5400},
            @{id='develop.fresh';mode='Develop';execution='reuse';budgetSeconds=3600})}
        $run=[pscustomobject]@{mode='Develop';status='passed';stages=@(
            [pscustomobject]@{name='pester';status='passed';durationMs=600000;startedAt='2026-10-23T00:00:00Z';finishedAt='2026-10-23T00:10:00Z'},
            [pscustomobject]@{name='ai-rules-compatibility';status='passed';durationMs=480000;startedAt='2026-10-23T00:00:00Z';finishedAt='2026-10-23T00:08:00Z'},
            [pscustomobject]@{name='develop-e2e-upgrade';status='passed';durationMs=1200000;startedAt='2026-10-23T00:10:00Z';finishedAt='2026-10-23T00:30:00Z'})}
        $estimate=Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($run)
        $estimate.estimatedSeconds | Should -Be 1800
        $estimate.hardLimitSeconds | Should -Be 13200
        $estimate.stages[2].estimatedSeconds | Should -Be 0
        $estimate.stages[1].sampleCount | Should -Be 1
        $unknown=Get-DeliveryPlanTimeEstimate -Plan $plan
        $unknown.estimatedSeconds | Should -BeNullOrEmpty
        @($unknown.unknownStages) | Should -Be @('develop.static','develop.upgrade')
        # Timing observations are advisory; changing them cannot alter plan identity.
        $repo=New-PlanRepository; $script:Root=$repo.root
        $plan | Add-Member -NotePropertyName timeEstimate -NotePropertyValue $estimate
        $estimate.note | Should -Match 'not expected duration'
    }



    It 'uses the checker Desktop host, Unicode path and shared preview deadline (<Deadline>)' -TestCases @(@{Deadline=$false},@{Deadline=$true}) -Skip:(-not (Get-Command pwsh.exe -ErrorAction SilentlyContinue)) {
        param([bool]$Deadline)
        $root=Join-Path $TestDrive 'план с пробелами'
        [void][IO.Directory]::CreateDirectory((Join-Path $root scripts))
        $stub='param($RepositoryRoot,$OutputRoot,$JunitPath,$AiRulesSource,$WorkerCount,[switch]$PlanOnly,$BaseRef)'+[Environment]::NewLine+'[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false);[pscustomobject]@{kind="itl-pester-reuse-plan";edition=$PSVersionTable.PSEdition;root=$RepositoryRoot;planOnly=[bool]$PlanOnly}|ConvertTo-Json'
        [IO.File]::WriteAllText((Join-Path $root scripts/invoke-pester-shards.ps1),$stub,[Text.UTF8Encoding]::new($true))
        $entry=Join-Path $TestDrive 'core preview.ps1'
        $lines=@()
        foreach($module in @('git-path-list.ps1','quality-contracts.ps1','source-delivery-process.ps1','source-delivery-plan.ps1','delivery-native-plan.ps1')) {
            $lines+=". '"+(Join-Path $RepoRoot ('scripts/'+$module)).Replace("'","''")+"'"
        }
        if($Deadline) {
            # Exercise the real child wait and cleanup without waiting five minutes.
            $lines+='function Get-DeliveryPlanningBudget { [pscustomobject]@{warningMilliseconds=0;hardMilliseconds=1} }'
        }
        $lines+="Get-DeliveryStaticWorkloadPreview -CandidateRoot '"+$root.Replace("'","''")+"' -Catalog @{} -BaseCommit $('a'*40) | ConvertTo-Json"
        [IO.File]::WriteAllText($entry,($lines -join [Environment]::NewLine),[Text.UTF8Encoding]::new($true))
        $core=(Get-Command pwsh.exe -CommandType Application|Select-Object -First 1).Source
        $wrapper=Join-Path $TestDrive invoke-core-preview.ps1
        [IO.File]::WriteAllText($wrapper,("[Console]::OutputEncoding=[Text.UTF8Encoding]::new(0); & '"+$core.Replace("'","''")+"' -NoLogo -NoProfile -File '"+$entry.Replace("'","''")+"'; exit "+'$LASTEXITCODE'),[Text.UTF8Encoding]::new($true))
        $run=Invoke-TestPowerShellFile -FilePath $wrapper
        if($Deadline) {
            $run.exitCode | Should -Not -Be 0
            $run.combinedText | Should -Match 'Static reuse preview exceeded.*planning deadline'
            $run.combinedText | Should -Match 'Queue and checkpoint were preserved'
            return
        }
        $run.exitCode | Should -Be 0 -Because $run.combinedText
        $preview=($run.stdout -join [Environment]::NewLine)|ConvertFrom-Json
        $preview.edition | Should -BeExactly Desktop
        $preview.root | Should -BeExactly $root
        $preview.planOnly | Should -BeTrue
    }

    It 'estimates current shard reuse, preserves parallel overlap and charges fixture inputs only when selected' {
        $preview=[pscustomobject]@{estimatedSeconds=120;executedCount=2;reusedCount=190;durationMs=2000;files=@(
            @{path='slow';execution='execute';estimatedSeconds=120;reason='unqualified external runtime'},
            @{path='cached';execution='reuse';estimatedSeconds=0;reason='exact owner input fingerprint'})}
        $plan=[pscustomobject]@{requireRelease=$false;executedBudgetSeconds=4200;stages=@(
            @{id='develop.static';mode='Develop';execution='execute';budgetSeconds=4200})}
        $run=[pscustomobject]@{mode='Develop';status='passed';stages=@(
            @{name='qualification-fixture-inputs';durationMs=600000},
            @{name='pester';durationMs=900000},
            @{name='ai-rules-compatibility';durationMs=180000},
            @{name='release-readiness';durationMs=20000})}
        $estimate=Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($run) -StaticPreview $preview
        $estimate.estimatedSeconds | Should -Be 202
        $estimate.stages[0].workload.reusedFiles | Should -Be 190
        $estimate.stages[0].workload.fixtureInputsRequired | Should -BeFalse
        $run.stages[2] = [pscustomobject]@{name='ai-rules-compatibility';durationMs=900000;
            metrics=[pscustomobject]@{timingKind='process-exit';processDurationMs=180000}}
        $measured=Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($run) -StaticPreview $preview
        $measured.estimatedSeconds | Should -Be 202
        $measured.stages[0].workload.compatibilityTimingBasis | Should -BeExactly process-exit
        $preview.estimatedSeconds=500
        (Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($run) -StaticPreview $preview).estimatedSeconds | Should -Be 522
        $plan.requireRelease=$true
        (Get-DeliveryPlanTimeEstimate -Plan $plan -Runs @($run) -StaticPreview $preview).estimatedSeconds | Should -Be 1122
        (Get-DeliveryPlanTimeEstimate -Plan $plan -StaticPreview $preview).estimatedSeconds | Should -BeNullOrEmpty
    }

    It 'accounts for preflight and serial admission barriers while reused files consume no worker slots' {
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/invoke-pester-shards.ps1'),[ref]$tokens,[ref]$errors)
        @($errors) | Should -BeNullOrEmpty
        $definition=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PesterWorkloadEstimate'},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
        $files=@(
            @{path='pre';execution='execute';serial=$false;preflight=$true;estimatedSeconds=5},
            @{path='a';execution='execute';serial=$false;preflight=$false;estimatedSeconds=10},
            @{path='b';execution='execute';serial=$false;preflight=$false;estimatedSeconds=8},
            @{path='c';execution='execute';serial=$false;preflight=$false;estimatedSeconds=4},
            @{path='serial';execution='execute';serial=$true;preflight=$false;estimatedSeconds=7},
            @{path='cached';execution='reuse';serial=$true;preflight=$false;estimatedSeconds=900})
        Get-PesterWorkloadEstimate -Files $files -WorkerCount 2 | Should -Be 24
    }

    It 'estimates only the matching scenario workload and excludes composition-only and legacy full timings' {
        $plan=[pscustomobject]@{executedBudgetSeconds=3600;stages=@([pscustomobject]@{
            id='develop.fresh';mode='Develop';execution='execute';budgetSeconds=3600;scenarios=@(
                @{id='install';execution='setup'},@{id='branch';execution='execute'},@{id='verification';execution='reuse'})})}
        $legacy=[pscustomobject]@{mode='Develop';status='passed';stages=@(@{name='develop-e2e-fresh';status='passed';durationMs=2400000})}
        $composition=[pscustomobject]@{mode='Develop';status='passed';journeyScenarioExecution=@{};stages=$legacy.stages}
        $different=[pscustomobject]@{mode='Develop';status='passed';journeyScenarioExecution=@{fresh=@('install')};stages=$legacy.stages}
        $matching=[pscustomobject]@{mode='Develop';status='passed';journeyScenarioExecution=@{fresh=@('install','branch')};stages=@(@{name='develop-e2e-fresh';status='passed';durationMs=300000})}
        $unknown=Get-DeliveryPlanTimeEstimate $plan @($legacy,$composition,$different)
        $unknown.estimatedSeconds | Should -BeNullOrEmpty
        $unknown.stages[0].sampleCount | Should -Be 0
        $known=Get-DeliveryPlanTimeEstimate $plan @($legacy,$composition,$different,$matching)
        $known.estimatedSeconds | Should -Be 300
        $known.stages[0].sampleCount | Should -Be 1
    }

    It 'keeps completed measured plans usable and warns only beyond the 120-second target' {
        Mock Write-Warning {}
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 32000 } | Should -Not -Throw
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 120000 } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 0 -Exactly
        # Retain the actual cold-plan failures as regressions, with nine leaves.
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 126000 } | Should -Not -Throw
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 151000 } | Should -Not -Throw
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 300000 } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 3 -Exactly -ParameterFilter { $Message -like '*120s target*300s hard limit*' }
    }

    It 'preserves the queue and checkpoint when the 300-second planning limit is exceeded' {
        Mock Write-Warning {}
        { Assert-DeliveryPlanningBudget -ElapsedMilliseconds 300001 } | Should -Throw '*hard limit is 300s*Queue and checkpoint were preserved*'
        Should -Invoke Write-Warning -Times 0 -Exactly
    }

    BeforeEach {
        $script:deliveryPlanFixtureEnvironment=Enter-DeliveryPlanFixtureEnvironment

        $script:DeliverySupervisorCommit = '1111111111111111111111111111111111111111'
        $script:DeliverySupervisorChannel = 'master'
        $script:DeliverySupervisorBootstrap = $false
        $script:ResumePlan = ''
        $script:E2EProjectRoot = ''
        $script:AiRulesSource = ''
        $script:DeliveryRequestedAiRulesSource = ''
        $script:developAncestorRoutes = @{}
        $script:developJourneyInputs = @{}
        $script:developCurrentStaticProof = $null
        $script:sourceE2EArtifactBinding = $null
        $script:sourceE2EArtifactBindingPath = ''
    }

    It 'builds a stage DAG from changed owner inputs and reuses matching immutable evidence' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@('upgrade'); unknownPaths=@() } }

        $first = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $first.schemaVersion | Should -Be 1
        $first.status | Should -Be 'ready'; @($first.stages.id) | Should -Be @('develop.static','develop.upgrade'); @($first.stages.execution | Select-Object -Unique) | Should -Be @('execute')
        $proof = Join-Path $TestDrive 'proof.json'; [IO.File]::WriteAllText($proof, '{"status":"passed"}', [Text.UTF8Encoding]::new($false))
        foreach ($stage in $first.stages) { Save-DeliveryStageEvidence -Stage $stage -CandidateCommit $repo.commit -CandidateTree $repo.tree -ProofPath $proof | Out-Null }
        $second = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        @($second.stages.execution | Select-Object -Unique) | Should -Be @('reuse'); $second.planId | Should -Be $first.planId
        $saved = Save-DeliveryQualityPlan -Plan $first; $first.createdAt = [DateTime]::UtcNow.AddMinutes(1).ToString('o'); (Save-DeliveryQualityPlan -Plan $first) | Should -Be $saved
    }

    It 'resolves evidence ownership once per plan while rereading proofs and isolating repository roots' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@('upgrade','fresh'); unknownPaths=@() } }
        $script:evidenceOwnershipCalls = 0
        Mock Get-DeliveryCommonGitDirectory {
            $script:evidenceOwnershipCalls++
            (& git -C $script:Root rev-parse --path-format=absolute --git-common-dir).Trim()
        }

        $first = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $script:evidenceOwnershipCalls | Should -Be 1
        @($first.stages.execution | Select-Object -Unique) | Should -Be @('execute')
        $proof = Join-Path $TestDrive 'resolved-evidence-proof.json'
        [IO.File]::WriteAllText($proof, '{"status":"passed"}', [Text.UTF8Encoding]::new($false))
        $records = @(foreach ($stage in $first.stages) {
            Save-DeliveryStageEvidence -Stage $stage -CandidateCommit $repo.commit -CandidateTree $repo.tree -ProofPath $proof
        })
        $script:evidenceOwnershipCalls = 0
        $second = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $script:evidenceOwnershipCalls | Should -Be 1
        @($second.stages.execution | Select-Object -Unique) | Should -Be @('reuse')
        $second.planId | Should -Be $first.planId

        [IO.File]::WriteAllText($records[0].proof.path, 'corrupt proof', [Text.UTF8Encoding]::new($false))
        $script:evidenceOwnershipCalls = 0
        $afterCorruption = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $script:evidenceOwnershipCalls | Should -Be 1
        $afterCorruption.stages[0].execution | Should -Be 'execute'
        @($afterCorruption.stages[1..2].execution | Select-Object -Unique) | Should -Be @('reuse')

        $other = New-PlanRepository; $script:Root = $other.root
        $script:GateScript = Join-Path $other.root 'check.ps1'
        $script:evidenceOwnershipCalls = 0
        $otherPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $other.root -BaseCommit $other.base -CandidateCommit $other.commit -CandidateTree $other.tree
        $script:evidenceOwnershipCalls | Should -Be 1
        @($otherPlan.stages.execution | Select-Object -Unique) | Should -Be @('execute')
    }

    It 'budgets Develop journeys again when matching owner evidence belongs to an older tree' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@('upgrade','fresh'); unknownPaths=@() } }

        $oldPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $proof = Join-Path $TestDrive 'older-tree-proof.json'
        [IO.File]::WriteAllText($proof, '{"status":"passed"}', [Text.UTF8Encoding]::new($false))
        foreach ($stage in $oldPlan.stages) {
            Save-DeliveryStageEvidence -Stage $stage -CandidateCommit $repo.commit -CandidateTree $repo.tree -ProofPath $proof | Out-Null
        }
        $reusedOldPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        @($reusedOldPlan.stages.execution | Select-Object -Unique) | Should -Be @('reuse')

        [IO.File]::WriteAllText((Join-Path $repo.root 'harness.ps1'), "'h2'", [Text.UTF8Encoding]::new($false))
        & git -C $repo.root add harness.ps1
        & git -C $repo.root commit --quiet -m 'change delivery harness'
        $newCommit = (& git -C $repo.root rev-parse HEAD).Trim()
        $newTree = (& git -C $repo.root rev-parse 'HEAD^{tree}').Trim()
        $newPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $newCommit -CandidateTree $newTree

        @($newPlan.stages.execution | Select-Object -Unique) | Should -Be @('execute')
        $newPlan.stages[0].budgetSeconds | Should -Be 2400
        $newPlan.executedBudgetSeconds | Should -Be 5700
        (Get-DeliveryPlanGateBudgetSeconds -Plan $newPlan -Mode Develop) | Should -Be 5700
        $newPlan.stages[1].inputFingerprint | Should -Not -Be $oldPlan.stages[1].inputFingerprint
        $reusedOldPlan.candidate.tree = $newTree
        (Restore-DeliveryPlanQualification -Plan $reusedOldPlan -CandidateRoot $repo.root) | Should -BeFalse
    }

    It 'uses the shared complete journey binding while keeping static qualification current' {
        $repo=New-PlanRepository; $script:Root=$repo.root; $catalog=New-PlanCatalog
        $script:GateScript=Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{contracts=@($catalog.contracts[0]);tests=@('tests/pester/Runtime.Tests.ps1');unknownPaths=@()} }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{journeys=@('upgrade','fresh');unknownPaths=@()} }
        $binding=[pscustomobject]@{fingerprint=('d'*64);inventory=[pscustomobject]@{external=[pscustomobject]@{standStateSha256=('c'*64)}}}
        Mock Get-DevelopE2EInputIdentity { $binding }
        Mock Get-DevelopE2EAncestorQualification { [pscustomobject]@{reportPath='verified original';inputIdentity=$binding} }
        Mock Get-DeliveryInputFingerprint { throw 'LEGACY_JOURNEY_FINGERPRINT_DUPLICATED' } -ParameterFilter { $StageId -in @('develop.upgrade','develop.fresh') }
        $plan=New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $plan.stages[0].execution | Should -BeExactly 'execute'
        @($plan.stages | Where-Object id -in @('develop.upgrade','develop.fresh') | ForEach-Object execution) | Should -Be @('reuse','reuse')
        $plan.stages[1].inputFingerprint | Should -BeExactly $binding.fingerprint
        Should -Invoke Get-DevelopE2EAncestorQualification -Times 2 -Exactly -ParameterFilter { $InputIdentity.fingerprint -eq $binding.fingerprint -and $Tree -eq $repo.tree }
        Mock Get-DevelopE2EAncestorQualification { $null }
        $missing=New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        @($missing.stages.execution | Select-Object -Unique) | Should -Be @('execute')
        Should -Invoke Get-DeliveryInputFingerprint -Times 0 -Exactly -ParameterFilter { $StageId -in @('develop.upgrade','develop.fresh') }
    }

    It 'retains the original route execution identity when a legacy supervisor saves current stage evidence' {
        $repo=New-PlanRepository; $script:Root=$repo.root
        $original=Join-Path $TestDrive 'original ancestor route.json'
        [IO.File]::WriteAllText($original, ('{"status":"passed","repository":{"tree":"' + $repo.tree + '"},"result":{"status":"passed"}}'), [Text.UTF8Encoding]::new($false))
        $sha=Get-DeliveryFileSha256 -Path $original
        $currentTree='a'*40
        $saved=Save-DeliveryStageEvidence -Stage ([pscustomobject]@{id='develop.fresh';version=1;inputFingerprint=('e'*64)}) -CandidateCommit ('b'*40) -CandidateTree $currentTree -ProofPath $original
        $saved.candidate.tree | Should -BeExactly $currentTree
        $saved.proof.sha256 | Should -BeExactly $sha
        (Get-Content -LiteralPath $saved.proof.path -Raw|ConvertFrom-Json).repository.tree | Should -BeExactly $repo.tree
        (Get-DeliveryFileSha256 -Path $original) | Should -BeExactly $sha
    }

    It 'continues through the candidate checker without rewriting the historical route or launching a child' {
        $repo=New-PlanRepository; $repoRoot=$repo.root; $tree=$repo.tree; $qualityCatalog=New-PlanCatalog
        $script:developQualificationRoot=Join-Path $TestDrive 'checker ancestor route'
        New-Item -ItemType Directory -Force -Path $script:developQualificationRoot | Out-Null
        $script:releaseContext=[pscustomobject]@{}; $script:aiRulesRelease=[pscustomobject]@{}
        $script:developRulesSource=$repo.root; $E2EProjectRoot=$repo.root; $AgentTarget='kilocode'
        $original=Join-Path $TestDrive 'historical route bytes.json'
        [IO.File]::WriteAllText($original, '{"repository":{"tree":"old"},"result":{"status":"passed"}}', [Text.UTF8Encoding]::new($true))
        $sha=Get-DeliveryFileSha256 -Path $original
        $binding=[pscustomobject]@{fingerprint=('d'*64)}
        $script:developCurrentStaticProof=[pscustomobject]@{fixture='current static proof argument'}
        $ancestor=[pscustomobject]@{reportPath=$original;sha256=$sha;inputIdentity=$binding;continuation=[pscustomobject]@{proofKind='owner-input-static'}}
        Mock Get-DevelopE2EIdentitySha256 { 'a'*64 }; Mock Get-DevelopE2EStandStateSha256 { 'c'*64 }
        Mock Restore-DevelopE2EQualification { $false }; Mock Get-DevelopE2EInputIdentity { $binding }
        Mock Get-DevelopE2EAncestorQualification { $ancestor }
        Mock Add-ReusedStage { }
        Mock Invoke-PowerShellChild { throw 'A verified ancestor must not launch another journey.' }
        $route=Ensure-DevelopE2ERoute -Journey fresh -Plan ([pscustomobject]@{journeys=@('fresh')})
        (Get-DeliveryFileSha256 -Path $route) | Should -BeExactly $sha
        (Get-Content -LiteralPath $route -Raw|ConvertFrom-Json).repository.tree | Should -BeExactly 'old'
        $script:developAncestorRoutes.fresh.inputIdentity.fingerprint | Should -BeExactly $binding.fingerprint
        Should -Invoke Get-DevelopE2EAncestorQualification -Times 1 -Exactly -ParameterFilter {
            $StaticProof -eq $script:developCurrentStaticProof -and -not $AllowPendingStatic
        }
        Should -Invoke Invoke-PowerShellChild -Times 0 -Exactly
    }

    It 'passes the same catalog budget from the actual checker and immutable planner to each journey' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $catalog.budgets.fullHardSeconds = 2700
        $catalog.developJourneys.routes.upgrade | Add-Member -NotePropertyName hardSeconds -NotePropertyValue 1200
        $catalog.developJourneys.routes.fresh | Add-Member -NotePropertyName hardSeconds -NotePropertyValue 3600
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@('upgrade','fresh'); unknownPaths=@() } }
        $plan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $plan.executedBudgetSeconds | Should -Be 7500
        (Get-DeliveryPlanGateBudgetSeconds -Plan $plan -Mode Develop) | Should -Be 7500

        $script:qualityCatalog = $catalog
        $script:developQualificationRoot = Join-Path $TestDrive 'checker budgets'
        New-Item -ItemType Directory -Force -Path $script:developQualificationRoot | Out-Null
        $script:releaseContext = [pscustomobject]@{}; $script:aiRulesRelease = [pscustomobject]@{}
        $script:developRulesSource = $repo.root; $script:developScript = Join-Path $repo.root 'journey.ps1'
        $repoRoot = $repo.root; $outputRoot = $script:developQualificationRoot; $tree = $repo.tree
        $E2EProjectRoot = $repo.root; $AgentTarget = 'kilocode'; $FreshProjectsRoot = Join-Path $TestDrive 'qualification roots'
        Mock Get-DevelopE2EIdentitySha256 { 'a' * 64 }
        Mock Get-DevelopE2EStandStateSha256 { 'b' * 64 }
        Mock Restore-DevelopE2EQualification { $false }
        Mock Invoke-PowerShellChild {
            $script:observedJourneyBudget = $TimeoutSeconds
            throw 'fixture child boundary'
        }
        foreach ($journey in @('upgrade','fresh')) {
            { Ensure-DevelopE2ERoute -Journey $journey -Plan $plan } | Should -Throw '*fixture child boundary*'
            $stage = @($plan.stages | Where-Object id -eq "develop.$journey")[0]
            $script:observedJourneyBudget | Should -Be $stage.budgetSeconds
        }
        Should -Invoke Invoke-PowerShellChild -Exactly -Times 2 -ParameterFilter {
            $NoProgressSeconds -eq 900 -and $Arguments -contains '-AgentTarget' -and $Arguments -contains 'kilocode'
        }
    }

    It 'changes the immutable plan identity and refuses old-tree reuse when the committed fresh budget changes' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $catalog.budgets.fullHardSeconds = 2700
        $catalogPath = Join-Path $repo.root 'tests\quality-contracts.json'
        [IO.File]::WriteAllText($catalogPath, ($catalog | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        & git -C $repo.root add -- tests/quality-contracts.json
        & git -C $repo.root commit --quiet -m 'record legacy route catalog'
        $oldCommit = (& git -C $repo.root rev-parse HEAD).Trim(); $oldTree = (& git -C $repo.root rev-parse 'HEAD^{tree}').Trim()
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@('upgrade','fresh'); unknownPaths=@() } }
        $oldPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $oldCommit -CandidateTree $oldTree
        $oldPlan.executedBudgetSeconds | Should -Be 6000
        $proof = Join-Path $TestDrive 'prior-budget-proof.json'
        [IO.File]::WriteAllText($proof, '{"status":"passed"}', [Text.UTF8Encoding]::new($false))
        foreach ($stage in $oldPlan.stages) { Save-DeliveryStageEvidence -Stage $stage -CandidateCommit $oldCommit -CandidateTree $oldTree -ProofPath $proof | Out-Null }
        $reused = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $oldCommit -CandidateTree $oldTree
        @($reused.stages.execution | Select-Object -Unique) | Should -Be @('reuse')

        $catalog.developJourneys.routes.fresh | Add-Member -NotePropertyName hardSeconds -NotePropertyValue 3600
        [IO.File]::WriteAllText($catalogPath, ($catalog | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
        & git -C $repo.root add -- tests/quality-contracts.json
        & git -C $repo.root commit --quiet -m 'extend the unchanged fresh proof deadline'
        $newCommit = (& git -C $repo.root rev-parse HEAD).Trim(); $newTree = (& git -C $repo.root rev-parse 'HEAD^{tree}').Trim()
        $newPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $newCommit -CandidateTree $newTree
        $newPlan.executedBudgetSeconds | Should -Be 7500
        $newPlan.planId | Should -Not -Be $oldPlan.planId
        @($newPlan.stages.execution | Select-Object -Unique) | Should -Be @('execute')
        $newPlan.stages[2].budgetSeconds | Should -Be 3600
        $newPlan.stages[2].inputFingerprint | Should -Not -Be $oldPlan.stages[2].inputFingerprint
    }

    It 'blocks an unknown path without inventing a full fallback' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        Mock Get-QualityContractCatalog { $catalog }; Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@(); tests=@(); unknownPaths=@('runtime.ps1') } }
        $plan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $plan.status | Should -Be 'blocked'; @($plan.stages.execution) | Should -Be @('blocked'); @($plan.stages.reason) | Should -Match 'QUALITY_OWNER_MISSING'
        { Assert-DeliveryQualityPlanMayRun -Plan $plan } | Should -Throw '*QUALITY_OWNER_MISSING*'
    }

    It 'pins the authority channel into the immutable plan identity' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@(); unknownPaths=@() } }

        $masterPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $script:DeliverySupervisorChannel = 'develop'
        $developPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $masterPlan.supervisor.channel | Should -Be 'master'
        $developPlan.supervisor.channel | Should -Be 'develop'
        $developPlan.planId | Should -Not -Be $masterPlan.planId
    }

    It 'selects only requested Release capabilities and their dependencies' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@(); unknownPaths=@() } }
        Mock Get-DeliveryPlanEnvironmentIdentity { param([string]$Mode) [ordered]@{ mode=$Mode } }
        Mock Get-DeliveryReleaseStageCatalog {
            [pscustomobject]@{ stages=@(
                [pscustomobject]@{ id='config-cadence'; version=1; budgetSeconds=10; dependsOn=@(); paths=@('runtime.ps1') },
                [pscustomobject]@{ id='extension-smoke'; version=1; budgetSeconds=10; dependsOn=@('config-cadence'); paths=@('runtime.ps1') },
                [pscustomobject]@{ id='ondemand-mcp'; version=1; budgetSeconds=10; dependsOn=@(); paths=@('runtime.ps1') }
            ) }
        }

        $componentPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'ondemand-mcp'
        @($componentPlan.releaseCapabilities) | Should -Be @('ondemand-mcp')
        @($componentPlan.stages.id | Where-Object { $_ -like 'release.*' }) | Should -Be @('release.ondemand-mcp')

        $vanessaPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'extension-smoke'
        @($vanessaPlan.releaseCapabilities) | Should -Be @('config-cadence','extension-smoke')
        @($vanessaPlan.stages.id | Where-Object { $_ -like 'release.*' }) | Should -Be @('release.config-cadence','release.extension-smoke')

        $combinedPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability @('extension-smoke','ondemand-mcp')
        @($combinedPlan.releaseCapabilities) | Should -Be @('config-cadence','extension-smoke','ondemand-mcp')

        $fullPlan = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -RequireRelease
        @($fullPlan.releaseCapabilities) | Should -Be @('config-cadence','extension-smoke','ondemand-mcp')
    }

    It 'pins the enclosing Release reserve once and preserves continuation scope and reusable evidence' {
        $repo = New-PlanRepository; $script:Root = $repo.root; $catalog = New-PlanCatalog
        $catalog.budgets | Add-Member -NotePropertyName releaseHardSeconds -NotePropertyValue 9240
        $releaseCatalog = [pscustomobject]@{ enclosingOverheadSeconds=1140; stages=@(
            [pscustomobject]@{ id='config-cadence'; version=3; budgetSeconds=4800; dependsOn=@(); paths=@('runtime.ps1') },
            [pscustomobject]@{ id='extension-smoke'; version=2; budgetSeconds=900; dependsOn=@('config-cadence'); paths=@('runtime.ps1') }
        ) }
        $script:GateScript = Join-Path $repo.root 'check.ps1'
        Mock Get-QualityContractCatalog { $catalog }
        Mock Test-QualityContractCatalog { $true }
        Mock Resolve-QualityContractsForPaths { [pscustomobject]@{ contracts=@($catalog.contracts[0]); tests=@('tests/pester/Runtime.Tests.ps1'); unknownPaths=@() } }
        Mock Resolve-DevelopE2EJourneyPlanCore { [pscustomobject]@{ journeys=@(); unknownPaths=@() } }
        Mock Get-DeliveryPlanEnvironmentIdentity { param([string]$Mode) [ordered]@{ mode=$Mode } }
        Mock Get-DeliveryReleaseStageCatalog { $releaseCatalog }
        Mock Test-DeliveryStageEvidence { $null }
        $none = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree
        $none.PSObject.Properties.Name | Should -Not -Contain 'releaseEnclosingOverheadSeconds'
        $none.executedBudgetSeconds | Should -Be 2400
        $first = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'extension-smoke'
        $first.releaseCapabilities | Should -Be @('config-cadence','extension-smoke')
        $first.stages.id | Should -Be @('develop.static','release.config-cadence','release.extension-smoke')
        $first.executedBudgetSeconds | Should -Be 9240
        Get-DeliveryPlanGateBudgetSeconds -Plan $first -Mode Release | Should -Be 6840
        # Original 2026-10-07 Release ran out of the 900s extension budget after
        # UI passed and CFE apply, during canonical dump and before final restore.
        # Budget correction must preserve the same capability work and evidence.
        $productionStages = Get-QualityReleaseStageCatalog -RepositoryRoot $RepoRoot
        ($releaseCatalog.stages | Where-Object id -eq 'extension-smoke').budgetSeconds =
            [int]($productionStages.stages | Where-Object id -eq 'extension-smoke').budgetSeconds
        $catalog.budgets.releaseHardSeconds = 9540
        $budgetCorrected = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'extension-smoke'
        ($budgetCorrected.stages | Where-Object id -eq 'release.extension-smoke').budgetSeconds | Should -Be 1200
        ($budgetCorrected.stages | Where-Object id -eq 'release.config-cadence').budgetSeconds | Should -Be 4800
        $budgetCorrected.executedBudgetSeconds | Should -Be 9540
        Get-DeliveryPlanGateBudgetSeconds -Plan $budgetCorrected -Mode Release | Should -Be 7140
        $budgetCorrected.planId | Should -Not -Be $first.planId
        $budgetCorrected.stages.inputFingerprint | Should -Be $first.stages.inputFingerprint
        $budgetCorrected.releaseCapabilities | Should -Be $first.releaseCapabilities
        $budgetCorrected.releaseEnclosingOverheadSeconds | Should -Be 1140
        $releaseCatalog.enclosingOverheadSeconds = 1200
        $catalog.budgets.releaseHardSeconds = 9600
        $corrected = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'extension-smoke'
        $corrected.planId | Should -Not -Be $first.planId
        $corrected.planId | Should -Not -Be $budgetCorrected.planId
        $corrected.stages.inputFingerprint | Should -Be $first.stages.inputFingerprint
        $first.releaseEnclosingOverheadSeconds | Should -Be 1140
        # Both original backend probes passed in 1177.836s on 2026-10-08,
        # then the stage correctly rejected the obsolete 900s ceiling.
        # Correct its owner budget without changing capability fingerprints.
        $releaseCatalog.stages += [pscustomobject]@{ id='ondemand-mcp'; version=5; budgetSeconds=900; dependsOn=@(); paths=@('runtime.ps1') }
        $catalog.budgets.releaseHardSeconds = 10500
        $mcpBefore = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability @('extension-smoke','ondemand-mcp')
        ($releaseCatalog.stages | Where-Object id -eq 'ondemand-mcp').budgetSeconds =
            [int]($productionStages.stages | Where-Object id -eq 'ondemand-mcp').budgetSeconds
        $catalog.budgets.releaseHardSeconds = 11100
        $mcpAfter = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability @('extension-smoke','ondemand-mcp')
        ($mcpAfter.stages | Where-Object id -eq 'release.ondemand-mcp').budgetSeconds | Should -Be 1500
        $mcpAfter.planId | Should -Not -Be $mcpBefore.planId
        $mcpAfter.stages.inputFingerprint | Should -Be $mcpBefore.stages.inputFingerprint
        $mcpAfter.releaseCapabilities | Should -Be $mcpBefore.releaseCapabilities
        ($mcpAfter.executedBudgetSeconds - $mcpBefore.executedBudgetSeconds) | Should -Be 600
        ((Get-DeliveryPlanGateBudgetSeconds -Plan $mcpAfter -Mode Release) - (Get-DeliveryPlanGateBudgetSeconds -Plan $mcpBefore -Mode Release)) | Should -Be 600
        Mock Test-DeliveryStageEvidence { [pscustomobject]@{ candidate=[pscustomobject]@{ tree=$repo.tree } } }
        $reused = New-DeliveryQualityPlanForCandidate -CandidateRoot $repo.root -BaseCommit $repo.base -CandidateCommit $repo.commit -CandidateTree $repo.tree -ReleaseCapability 'extension-smoke'
        @($reused.stages | Where-Object execution -eq 'execute').Count | Should -Be 0
        $reused.executedBudgetSeconds | Should -Be 1200
        Get-DeliveryPlanGateBudgetSeconds -Plan $reused -Mode Release | Should -Be 1200
        $reused.releaseCapabilities | Should -Be @('config-cadence','extension-smoke')
        $reused.planId | Should -Be $corrected.planId
    }

    It 'does not invalidate an independent runtime fingerprint when only harness content changes' {
        $repo = New-PlanRepository; $script:Root = $repo.root
        $before = Get-DeliveryInputFingerprint -StageId 'release.runtime' -Version 1 -CandidateRoot $repo.root -ExactPath @('runtime.ps1')
        [IO.File]::WriteAllText((Join-Path $repo.root 'harness.ps1'), "'h2'", [Text.UTF8Encoding]::new($false))
        $after = Get-DeliveryInputFingerprint -StageId 'release.runtime' -Version 1 -CandidateRoot $repo.root -ExactPath @('runtime.ps1')
        $after | Should -Be $before
    }

    It 'fingerprints the current complete production input set rather than only the latest diff' {
        $repo = New-PlanRepository; $script:Root = $repo.root
        $before = Get-DeliveryInputFingerprint -StageId 'release.runtime' -Version 1 -CandidateRoot $repo.root -Pattern @('runtime.ps1')
        [IO.File]::WriteAllText((Join-Path $repo.root 'runtime.ps1'), "'v3'", [Text.UTF8Encoding]::new($false))
        $after = Get-DeliveryInputFingerprint -StageId 'release.runtime' -Version 1 -CandidateRoot $repo.root -Pattern @('runtime.ps1')
        $after | Should -Not -Be $before
    }

    It 'keeps Develop evidence reusable when helpers only rewrite volatile stand context' {
        $stand = Join-Path $TestDrive 'stand identity'
        New-Item -ItemType Directory -Force -Path (Join-Path $stand '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\project.json'), '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\release-e2e.json'), '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
        $envPath = Join-Path $stand '.dev.env'
        [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\1cv8`nEXPORT_PATH=src/cf`nEXTENSION_NAME=FirstExtension`nITL_ACTIVE_CONTEXT_UPDATED_AT=first`nROCTUP_MCP_PORT=6001`n", [Text.UTF8Encoding]::new($false))
        $script:E2EProjectRoot = $stand
        $before = Get-DeliveryPlanEnvironmentIdentity -Mode Develop
        $before.environmentIdentitySchemaVersion | Should -Be 3

        [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\1cv8`nEXPORT_PATH=`nEXTENSION_NAME=`nITL_ACTIVE_CONTEXT_UPDATED_AT=second`nROCTUP_MCP_PORT=6002`nFUTURE_HELPER_OUTPUT=changed`n", [Text.UTF8Encoding]::new($false))
        $volatileRewrite = Get-DeliveryPlanEnvironmentIdentity -Mode Develop
        (Get-DeliveryCanonicalJsonSha256 -Value $volatileRewrite) | Should -Be (Get-DeliveryCanonicalJsonSha256 -Value $before)

        [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\new-1cv8`nEXPORT_PATH=src/cfe`nEXTENSION_NAME=SecondExtension`nITL_ACTIVE_CONTEXT_UPDATED_AT=third`nROCTUP_MCP_PORT=6003`n", [Text.UTF8Encoding]::new($false))
        $materialRewrite = Get-DeliveryPlanEnvironmentIdentity -Mode Develop
        (Get-DeliveryCanonicalJsonSha256 -Value $materialRewrite) | Should -Not -Be (Get-DeliveryCanonicalJsonSha256 -Value $before)
    }

    It 'keeps durable publication identity stable across helper-owned dev-env rewrites' {
        $candidateSource = Get-Content -LiteralPath (Join-Path $RepoRoot 'scripts\source-delivery-candidate.ps1') -Raw -Encoding UTF8
        $functionText = [regex]::Match($candidateSource, '(?ms)^function Get-DevelopPublicationEnvironmentIdentity \{.*?^\}').Value
        & {
            Invoke-Expression $functionText
            $stand = Join-Path $TestDrive 'durable stand identity'; $develop = Join-Path $stand 'develop'
            New-Item -ItemType Directory -Force -Path (Join-Path $stand '.agent-1c'), $develop | Out-Null
            [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\project.json'), '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\release-e2e.json'), ('{"developWorktreePath":"' + ($develop -replace '\\','\\\\') + '"}'), [Text.UTF8Encoding]::new($false))
            $envPath = Join-Path $stand '.dev.env'; $script:E2EProjectRoot = $stand
            function Invoke-RepositoryGit { param([string]$RepositoryRoot,[string[]]$Arguments,[switch]$AllowFailure); if ($Arguments[0] -eq 'rev-parse') { return [pscustomobject]@{exitCode=0;stdout=('a' * 40)} }; return [pscustomobject]@{exitCode=0;stdout=''} }
            [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\1cv8`nITL_ACTIVE_CONTEXT_UPDATED_AT=first`nROCTUP_MCP_PORT=6001`n", [Text.UTF8Encoding]::new($false))
            $before = Get-DevelopPublicationEnvironmentIdentity
            [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\1cv8`nITL_ACTIVE_CONTEXT_UPDATED_AT=second`nROCTUP_MCP_PORT=6002`nFUTURE_HELPER_OUTPUT=changed`n", [Text.UTF8Encoding]::new($false))
            (Get-DevelopPublicationEnvironmentIdentity) | Should -Be $before
            [IO.File]::WriteAllText($envPath, "PLATFORM_PATH=C:\\new-1cv8`nITL_ACTIVE_CONTEXT_UPDATED_AT=third`n", [Text.UTF8Encoding]::new($false))
            (Get-DevelopPublicationEnvironmentIdentity) | Should -Not -Be $before
        }
    }

    It 'canonicalizes allowlisted env inputs without persisting secret values' {
        $first = Join-Path $TestDrive 'first.env'
        $second = Join-Path $TestDrive 'second.env'
        $missing = Join-Path $TestDrive 'missing.env'
        $empty = Join-Path $TestDrive 'empty.env'
        [IO.File]::WriteAllText($first, "# comment`nIB_PASSWORD=old`n PLATFORM_PATH = 'C:\\1cv8' `nIB_PASSWORD=secret-value`nFUTURE_HELPER_OUTPUT=one`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($second, "IB_PASSWORD = `"secret-value`"`r`n# another comment`r`nFUTURE_HELPER_OUTPUT=two`r`nPLATFORM_PATH=C:\\1cv8`r`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($missing, "# PLATFORM_ARGS is absent`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($empty, "PLATFORM_ARGS=`n", [Text.UTF8Encoding]::new($false))

        $firstHash = Get-DeliveryStableDotEnvSha256 -Path $first
        $firstHash | Should -Be (Get-DeliveryStableDotEnvSha256 -Path $second)
        $firstHash | Should -Not -Match 'secret-value'
        (Get-DeliveryStableDotEnvSha256 -Path $missing) | Should -Not -Be (Get-DeliveryStableDotEnvSha256 -Path $empty)

        $missingHash = Get-DeliveryStableDotEnvSha256 -Path $missing
        foreach ($name in @(Get-DeliveryPlanSemanticDotEnvNames)) {
            [IO.File]::WriteAllText($empty, "$name=semantic-value`n", [Text.UTF8Encoding]::new($false))
            (Get-DeliveryStableDotEnvSha256 -Path $empty) | Should -Not -Be $missingHash -Because "$name is a declared semantic plan input"
        }
    }

    It 'identifies the maintainer Vanessa source build by bytes rather than its path' {
        $stand = Join-Path $TestDrive 'source build stand'
        New-Item -ItemType Directory -Force -Path (Join-Path $stand '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\project.json'), '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $stand '.agent-1c\release-e2e.json'), '{"schemaVersion":1}', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $stand '.dev.env'), "PLATFORM_PATH=C:\\1cv8`n", [Text.UTF8Encoding]::new($false))
        $archive = Join-Path $TestDrive 'candidate archive.zip'
        $copy = Join-Path $TestDrive 'same archive elsewhere.zip'
        [IO.File]::WriteAllText($archive, 'first bytes', [Text.UTF8Encoding]::new($false))
        Copy-Item -LiteralPath $archive -Destination $copy
        $savedArchive = [Environment]::GetEnvironmentVariable('ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE', 'Process')
        try {
            $script:E2EProjectRoot = $stand
            $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE = $archive
            $before = Get-DeliveryPlanEnvironmentIdentity -Mode Release
            $env:ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE = $copy
            $sameBytes = Get-DeliveryPlanEnvironmentIdentity -Mode Release
            (Get-DeliveryCanonicalJsonSha256 -Value $sameBytes) | Should -Be (Get-DeliveryCanonicalJsonSha256 -Value $before)
            (($before | ConvertTo-Json -Depth 8) -join '') | Should -Not -Match ([regex]::Escape($archive))

            [IO.File]::WriteAllText($copy, 'second bytes', [Text.UTF8Encoding]::new($false))
            $changed = Get-DeliveryPlanEnvironmentIdentity -Mode Release
            (Get-DeliveryCanonicalJsonSha256 -Value $changed) | Should -Not -Be (Get-DeliveryCanonicalJsonSha256 -Value $before)
        } finally {
            [Environment]::SetEnvironmentVariable('ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE', $savedArchive, 'Process')
        }
    }

    It 'keys ai rules identity by commit and tree rather than temporary checkout path' {
        $repo = New-PlanRepository
        $clone = Join-Path $TestDrive 'equivalent rules checkout'
        & git clone --quiet -- $repo.root $clone
        $LASTEXITCODE | Should -Be 0

        $script:AiRulesSource = $repo.root
        $before = Get-DeliveryPlanEnvironmentIdentity -Mode Release
        $script:AiRulesSource = $clone
        $after = Get-DeliveryPlanEnvironmentIdentity -Mode Release

        (Get-DeliveryCanonicalJsonSha256 -Value $after) | Should -Be (Get-DeliveryCanonicalJsonSha256 -Value $before)
    }

    It 'invalidates clientMcp qualification when the configured CFE bytes change' {
        $file = Join-Path $TestDrive 'client build.cfe'
        $copy = Join-Path $TestDrive 'same client elsewhere.cfe'
        [IO.File]::WriteAllBytes($file, [byte[]]@(1,2,3))
        [IO.File]::Copy($file, $copy)
        $saved = [Environment]::GetEnvironmentVariable('VANESSA_MCP_CLIENT_CFE_PATH', 'Process')
        try {
            $env:VANESSA_MCP_CLIENT_CFE_PATH = $file
            $before = Get-DeliveryPlanEnvironmentIdentity -Mode Release
            $env:VANESSA_MCP_CLIENT_CFE_PATH = $copy
            (Get-DeliveryCanonicalJsonSha256 (Get-DeliveryPlanEnvironmentIdentity -Mode Release)) | Should -Be (Get-DeliveryCanonicalJsonSha256 $before)
            [IO.File]::WriteAllBytes($copy, [byte[]]@(1,2,4))
            (Get-DeliveryCanonicalJsonSha256 (Get-DeliveryPlanEnvironmentIdentity -Mode Release)) | Should -Not -Be (Get-DeliveryCanonicalJsonSha256 $before)
        } finally { [Environment]::SetEnvironmentVariable('VANESSA_MCP_CLIENT_CFE_PATH', $saved, 'Process') }
    }

    It 'resolves the locked controlled fork before accumulated plan runtime fingerprints' {
        $planSource = Get-Content -LiteralPath (Join-Path $RepoRoot 'scripts\source-delivery-plan.ps1') -Raw -Encoding UTF8
        $candidateSource = Get-Content -LiteralPath (Join-Path $RepoRoot 'scripts\source-delivery-candidate.ps1') -Raw -Encoding UTF8
        $resolverText = [regex]::Match($planSource, '(?ms)^function Resolve-DeliveryPlanAiRulesSource \{.*?^\}').Value
        $accumulatedText = [regex]::Match($planSource, '(?ms)^function New-AccumulatedDeliveryPlan \{.*?^\}').Value
        $publishText = [regex]::Match($candidateSource, '(?ms)^function Publish-AccumulatedDevelop \{.*?^\}').Value
        $resolverText | Should -Match 'Resolve-DeliveryAiRulesSource -Lock \$aiRulesLock'
        $accumulatedText | Should -Match 'Resolve-DeliveryPlanAiRulesSource[\s\S]*Invoke-DeliveryCandidatePlanCalculation'
        $publishText | Should -Match 'Resolve-DeliveryPlanAiRulesSource[\s\S]*Invoke-DeliveryCandidatePlanCalculation'

        & {
            Invoke-Expression $resolverText
            $candidateRoot = Join-Path $TestDrive 'plan locked rules candidate'
            New-Item -ItemType Directory -Force -Path (Join-Path $candidateRoot 'templates') | Out-Null
            $lock = [ordered]@{ dependencies = [ordered]@{ aiRules1c = [ordered]@{ repo='https://example.invalid/ai_rules_1c.git'; commit=('a' * 40) } } }
            [IO.File]::WriteAllText((Join-Path $candidateRoot 'templates\dependency-lock.json'), ($lock | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
            $script:DeliveryCustomGateBoundary = $false
            $script:seenRulesLock = $null
            function Resolve-DeliveryAiRulesSource {
                param([object]$Lock)
                $script:seenRulesLock = $Lock
                $script:AiRulesSource = 'C:\exact-rules'
                return $script:AiRulesSource
            }

            (Resolve-DeliveryPlanAiRulesSource -CandidateRoot $candidateRoot) | Should -Be 'C:\exact-rules'
            [string]$script:seenRulesLock.commit | Should -Be ('a' * 40)
            $script:AiRulesSource | Should -Be 'C:\exact-rules'
        }
    }

    It 'adds owned component Release capabilities and forecasts stand changes: <StandChanges>, <ComponentShape>' -ForEach @(
        @{StandChanges=$false;ComponentShape='empty'},@{StandChanges=$true;ComponentShape='empty'},
        @{StandChanges=$false;ComponentShape='seam'},@{StandChanges=$true;ComponentShape='seam'},
        @{StandChanges=$false;ComponentShape='missing'},@{StandChanges=$true;ComponentShape='missing'},
        @{StandChanges=$false;ComponentShape='pending'},@{StandChanges=$true;ComponentShape='pending'}
    ) {
        $planSource = Get-Content -LiteralPath (Join-Path $RepoRoot 'scripts\source-delivery-plan.ps1') -Raw -Encoding UTF8
        $accumulatedText = [regex]::Match($planSource, '(?ms)^function New-AccumulatedDeliveryPlan \{.*?^\}').Value
        & {
            Invoke-Expression $accumulatedText
            $script:Remote = 'origin'; $script:preflightCalled = $false; $script:resolverCalled = $false; $script:DeliveryCustomGateBoundary=$false
            function Assert-CleanDeliveryWorktree {}
            function Invoke-DeliveryGit { param([string[]]$Arguments); return [pscustomobject]@{ exitCode=0; stdout='' } }
            function Get-GitValue { return ('b' * 40) }
            function Get-QueueEntries { return @([pscustomobject]@{ id='develop'; base=('a' * 40); head=('c' * 40) }) }
            function Get-SourceRegistrationSnapshot { return [pscustomobject]@{ entries=@(Get-QueueEntries); remoteBefore=('b' * 40) } }
            function Get-SourceRegistrationStartPoint { param($Snapshot); return $Snapshot.remoteBefore }
            function Get-PublishableQueueEntries { param($Entries); return @($Entries) }
            function New-DeliveryWorktree { return [pscustomobject]@{ path='C:\candidate'; branch='itl/plan' } }
            function Add-QueuedRangesToCandidate {}
            function Invoke-WorktreeGit {
                param([string]$Root,[string[]]$Arguments)
                return [pscustomobject]@{ exitCode=0; stdout=$(if ($Arguments -contains 'HEAD^{tree}') { ('d' * 40) } else { ('c' * 40) }) }
            }
            function Get-OwnedComponentPublicationPlan {
                if($ComponentShape -eq 'missing'){return [pscustomobject]@{status='planned';requiredReleaseCapabilities=@('ondemand-mcp')}}
                $components=switch($ComponentShape){
                    'empty' {@()}
                    'seam' {@('test-seam')}
                    'pending' {@([pscustomobject]@{name='aiRules1c';compatibilityPromotionRequired=$true})}
                }
                return [pscustomobject]@{ status='planned'; requiredReleaseCapabilities=@('ondemand-mcp'); components=@($components) }
            }
            function Assert-ComponentPublicationFinalizerPreflight { $script:preflightCalled = $true }
            function Resolve-DeliveryPlanAiRulesSource { $script:resolverCalled = $true; return 'C:\exact-rules' }
            function Get-DeliveryStandPreparation { param($CandidateRoot,$BaseCommit,[switch]$RequireRelease) $script:preparationReleaseRequested=[bool]$RequireRelease; if($StandChanges){return [pscustomobject]@{requiresStateChange=$true}}; return $null }
            function Invoke-DeliveryCandidatePlanCalculation {
                param([string]$CandidateRoot,[string]$BaseCommit,[string]$CandidateCommit,[string]$CandidateTree,[switch]$RequireRelease,[string[]]$ReleaseCapability,[switch]$AllowCustomGateFixture)
                return [pscustomobject]@{ planId='plan'; status='ready'; requireRelease=(@($ReleaseCapability).Count -gt 0); releaseCapabilities=@($ReleaseCapability);timeEstimate=[pscustomobject]@{estimatedSeconds=30;note='fixture gate subtotal'} }
            }
            $script:planSaved=$false
            function Save-DeliveryQualityPlan { $script:planSaved=$true; return 'C:\plan.json' }
            function Set-DeliveryPlanQueue { param($Plan, $Entries); $Plan | Add-Member -NotePropertyName queue -NotePropertyValue @($Entries) }
            function Remove-DeliveryWorktree {}

            $plan = New-AccumulatedDeliveryPlan
            $plan.requireRelease | Should -BeTrue
            @($plan.releaseCapabilities) | Should -Be @('ondemand-mcp')
            @($plan.queue.id) | Should -Be @('develop')
            $script:preflightCalled | Should -BeTrue
            $script:resolverCalled | Should -BeTrue
            $script:preparationReleaseRequested | Should -BeTrue
            if($ComponentShape -eq 'pending'){$plan.timeEstimate.unmeasuredPreparation | Should -Contain 'preliminary-compatibility-Full'}
            else{$plan.timeEstimate.unmeasuredPreparation | Should -Not -Contain 'preliminary-compatibility-Full'}
            $script:planSaved | Should -Be (-not $StandChanges)
            if($StandChanges){$plan.resumable | Should -BeFalse;$plan.continuation | Should -Match 'without ResumePlan'}
        }
    }

    It 'runs a plan of any hard-limit budget without a separate approval step' {
        $repo = New-PlanRepository; $script:Root = $repo.root
        function Invoke-DeliveryGit { param([string[]]$Arguments, [switch]$AllowFailure); Invoke-RepositoryGit -RepositoryRoot $script:Root -Arguments $Arguments -AllowFailure:$AllowFailure }
        # Stage hard limits stop a runaway run; a retired standing setting is ignored.
        & git -C $repo.root config itl.delivery.approvedBudgetSeconds 'six hours'
        foreach ($budget in @(3601, 22740, 86400)) {
            $plan = [pscustomobject]@{ status='ready'; planId='long-plan'; executedBudgetSeconds=$budget }
            { Assert-DeliveryQualityPlanMayRun -Plan $plan } | Should -Not -Throw
        }
        (Get-Command -Name Get-DeliveryStandingPlanApprovalSeconds -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        (Get-Command -Name (Join-Path $RepoRoot 'scripts\source-delivery.ps1')).Parameters.ContainsKey('ApproveLongPlan') | Should -BeFalse
    }

    It 'selects the Release stages whose specific inputs the queued ranges change' {
        $catalog = Get-QualityReleaseStageCatalog -RepositoryRoot $RepoRoot
        # Shared runtime listed by most stages is Develop E2E's input, not a Release trigger.
        @(Get-DeliveryChangedPathReleaseCapabilities -Catalog $catalog -ChangedPaths @(
            '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1', '.agents/skills/1c-workflow/scripts/agent-1c.ps1',
            'scripts/stand-env-identity.ps1', 'README.md')) | Should -BeNullOrEmpty
        @(Get-DeliveryChangedPathReleaseCapabilities -Catalog $catalog -ChangedPaths @('scripts/release-e2e/server-reset.ps1')) | Should -Be @('server-reset')
        # 174e7796 (2026-10-25) changed the verification model; config-cadence broke and
        # surfaced only on 2026-11-06 in another publication. Its own files select it now.
        $files = @(& git -C $RepoRoot -c core.quotepath=false show --name-only --format= 174e7796 2>$null | Where-Object { $_ })
        if ($files.Count -eq 0) { $files = @('.agents/skills/1c-workflow/scripts/lib/agent-1c.verification-modes.ps1') }
        @(Get-DeliveryChangedPathReleaseCapabilities -Catalog $catalog -ChangedPaths $files) | Should -Contain 'config-cadence'

        $repo = New-PlanRepository; $script:Root = $repo.root
        New-Item -ItemType Directory -Force -Path (Join-Path $repo.root 'scripts\release-e2e') | Out-Null
        $stages = [ordered]@{ schemaVersion=1; enclosingOverheadSeconds=60; stages=@(
            [ordered]@{ id='alpha'; version=1; budgetSeconds=60; dependsOn=@(); paths=@('runtime.ps1','alpha/**/*') },
            [ordered]@{ id='beta'; version=1; budgetSeconds=60; dependsOn=@(); paths=@('runtime.ps1','beta.ps1') },
            [ordered]@{ id='gamma'; version=1; budgetSeconds=60; dependsOn=@(); paths=@('runtime.ps1','gamma.ps1') }) }
        [IO.File]::WriteAllText((Join-Path $repo.root 'scripts\release-e2e\stages.json'), ($stages | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        & git -C $repo.root add --all; & git -C $repo.root commit --quiet -m 'stages'
        $base = (& git -C $repo.root rev-parse HEAD).Trim()
        $nonAscii = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('0L/Rg9GC0Yw='))
        New-Item -ItemType Directory -Force -Path (Join-Path $repo.root "alpha\$nonAscii dir") | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo.root "alpha\$nonAscii dir\step one.ps1"), "'a'", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $repo.root 'runtime.ps1'), "'v3'", [Text.UTF8Encoding]::new($false))
        & git -C $repo.root add --all; & git -C $repo.root commit --quiet -m 'queued'
        $queued = (& git -C $repo.root rev-parse HEAD).Trim()
        $component = [pscustomobject]@{ requiredReleaseCapabilities=@('gamma') }
        @(Get-DeliveryPublicationReleaseCapabilities -CandidateRoot $repo.root -BaseCommit $base -QueuedCommit $queued -ComponentPlan $component) | Should -Be @('alpha','gamma')
        @(Get-DeliveryPublicationReleaseCapabilities -CandidateRoot $repo.root -BaseCommit $base -QueuedCommit $base -ComponentPlan $null) | Should -BeNullOrEmpty
    }

    It 'keeps the supervisor stage catalog identical to candidate Release capability definitions' {
        . (Join-Path $RepoRoot 'scripts\release-e2e\common.ps1')
        foreach ($module in @('seed-parallel.ps1','server-reset.ps1','config-cadence.ps1','config-roundtrip.ps1','extension-smoke.ps1','ondemand-mcp.ps1','result-cleanup.ps1')) {
            . (Join-Path $RepoRoot "scripts\release-e2e\$module")
        }
        $catalog = Get-DeliveryReleaseStageCatalog -CandidateRoot $RepoRoot
        @($catalog.stages.id) | Should -Be @($script:ReleaseE2EStageDefinitions.Keys)
        foreach ($stage in $catalog.stages) {
            $definition = $script:ReleaseE2EStageDefinitions[[string]$stage.id]
            [int]$stage.version | Should -Be ([int]$definition.version)
            @($stage.dependsOn) | Should -Be @($definition.dependsOn)
            $expectedPaths = @($definition.paths) + @("scripts/release-e2e/$([string]$definition.moduleFile)")
            @($stage.paths | Sort-Object) | Should -Be @($expectedPaths | Sort-Object)
        }
        $seedParallel = @($catalog.stages | Where-Object { [string]$_.id -eq 'seed-parallel' })[0]
        [int]$seedParallel.version | Should -Be 6
        [int]$seedParallel.budgetSeconds | Should -Be 1800
    }
}

Describe 'E2E client delivery inputs' {
    AfterEach { Exit-DeliveryPlanFixtureEnvironment -Snapshot $script:deliveryPlanFixtureEnvironment }
    BeforeEach { $script:deliveryPlanFixtureEnvironment=Enter-DeliveryPlanFixtureEnvironment }

    It 'binds the plan and publication identity to explicit client selection' {
        & {
            $stand=Join-Path $TestDrive 'client plan путь'
            New-Item -ItemType Directory -Force -Path (Join-Path $stand '.agent-1c')|Out-Null
            [IO.File]::WriteAllText((Join-Path $stand '.agent-1c/project.json'),'{"aiRules":{"tools":["kilocode","codex"]}}',[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $stand '.agent-1c/release-e2e.json'),'{}',[Text.UTF8Encoding]::new($false))
            $script:E2EProjectRoot=$stand
            $AgentTarget='kilocode';$before=Get-DeliveryCanonicalJsonSha256 (Get-DeliveryPlanEnvironmentIdentity -Mode Develop)
            $AgentTarget='codex';(Get-DeliveryCanonicalJsonSha256 (Get-DeliveryPlanEnvironmentIdentity -Mode Develop))|Should -Not -Be $before
            $AgentTarget='kilocode';(Get-DeliveryCanonicalJsonSha256 (Get-DeliveryPlanEnvironmentIdentity -Mode Develop))|Should -Be $before
            $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/source-delivery-candidate.ps1'),[ref]$tokens,[ref]$errors)
            . ([scriptblock]::Create(($ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Get-DevelopPublicationEnvironmentIdentity'},$false)).Extent.Text))
            function Invoke-RepositoryGit {param($RepositoryRoot,$Arguments,[switch]$AllowFailure)[pscustomobject]@{exitCode=0;stdout=$(if($Arguments[0] -eq 'rev-parse'){'a'*40}else{''})}}
            $publication=Get-DevelopPublicationEnvironmentIdentity
            $AgentTarget='codex';(Get-DevelopPublicationEnvironmentIdentity)|Should -Not -Be $publication
        }
    }

    It 'forwards the optional selection across source gate and check runner boundaries' {
        & {
            $tokens=$null;$errors=$null
            foreach($file in @('source-delivery.ps1','source-delivery-supervisor.ps1','check.ps1','invoke-develop-e2e.ps1','invoke-release-e2e.ps1')){
                $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot ('scripts/'+$file)),[ref]$tokens,[ref]$errors)
                @($ast.ParamBlock.Parameters|Where-Object{$_.Name.VariablePath.UserPath -ceq 'AgentTarget'}).Count|Should -Be 1
            }
            $source=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/source-delivery-process.ps1'),[ref]$tokens,[ref]$errors)
            . ([scriptblock]::Create(($source.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-SourceGate'},$false)).Extent.Text))
            $script:Root=$RepoRoot;$script:GateScript=Join-Path $TestDrive 'fixture gate.ps1'
            [IO.File]::WriteAllText($script:GateScript,'# process boundary is mocked',[Text.UTF8Encoding]::new($false))
            $CoverageContract=@();$AiRulesSource='';$E2EProjectRoot='';$ReleaseResumeMode='Auto';$AgentTarget='kilocode'
            function Start-DeliveryProcess {param($ArgumentList,$WorkingDirectory,$StandardOutputPath,$StandardErrorPath)$script:capturedClientArguments=$ArgumentList;throw 'fixture launch boundary'}
            function Close-DeliveryProcessJob {param($JobHandle,$Process,$PriorErrorMessage)}
            function Stop-DeliveryProcessTree {param($Process)}
            function Write-DeliveryRunRecord {param($Mode,$Status,$ErrorMessage,$WorkingRoot,$StartedAt,$FinishedAt,$ExitCode,$ReleaseCapability)'fixture-record'}
            function Update-DeliveryOperation {param($Values)}
            function Enter-SourceGateSlot {param($Mode,$WorkingRoot)[pscustomobject]@{stream=$null;slot=0;waitedSeconds=0}}
            function Exit-SourceGateSlot {param($Slot)}
            foreach($mode in @('Develop','Release')){
                {Invoke-SourceGate -Mode $mode -WorkingRoot $TestDrive}|Should -Throw '*fixture launch boundary*'
                ([regex]::Matches($script:capturedClientArguments,'-AgentTarget kilocode')).Count|Should -Be 1
            }
            $AgentTarget=''
            {Invoke-SourceGate -Mode Develop -WorkingRoot $TestDrive}|Should -Throw '*fixture launch boundary*'
            $script:capturedClientArguments|Should -Not -Match 'AgentTarget'
            $check=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/check.ps1'),[ref]$tokens,[ref]$errors)
            $E2EProjectRoot=$TestDrive;$releaseFixtureRoot=$E2EProjectRoot;$FreshProjectsRoot=Join-Path $TestDrive 'qualification roots';$repoRoot=$RepoRoot;$script:developRulesSource=$RepoRoot;$rawPath='raw.json';$Journey='upgrade'
            $releaseRulesSource=$RepoRoot;$releaseHelperPath='helper.ps1';$e2eReportPath='release.json';$AgentTarget='kilocode'
            $releaseContextPath=Join-Path $TestDrive 'контекст квалификации.json'
            foreach($variable in @('developArguments','releaseE2EArguments')){
                $assignment=$check.Find({param($n)$n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -ceq $variable -and $n.Operator -eq 'Equals'},$true)
                $append=$check.Find({param($n)$n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text -like ('if (-not [[]string[]]::IsNullOrWhiteSpace($AgentTarget))*$'+$variable+' +=*')},$true)
                $assignment|Should -Not -BeNullOrEmpty;$append|Should -Not -BeNullOrEmpty
                . ([scriptblock]::Create($assignment.Extent.Text+"`n"+$append.Extent.Text))
                $forwarded=Get-Variable -Name $variable -ValueOnly
                @($forwarded|Where-Object{$_ -ceq '-AgentTarget'}).Count|Should -Be 1
                $forwarded[[Array]::IndexOf($forwarded,'-AgentTarget')+1]|Should -BeExactly 'kilocode'
            }
            @($releaseE2EArguments | Where-Object { $_ -ceq '-QualificationContextPath' }).Count | Should -Be 1
            $releaseE2EArguments[[Array]::IndexOf($releaseE2EArguments,'-QualificationContextPath')+1] | Should -BeExactly $releaseContextPath
            $developArguments | Should -Not -Contain '-QualificationContextPath'
        }
    }
}
Describe 'Pinned supervisor client option compatibility' {
    AfterEach { Exit-DeliveryPlanFixtureEnvironment -Snapshot $script:deliveryPlanFixtureEnvironment }
    BeforeEach { $script:deliveryPlanFixtureEnvironment=Enter-DeliveryPlanFixtureEnvironment }

    It 'preserves explicit intent on old authority and delegates it once after support is present' {
        & {
            $tokens=$null;$errors=$null
            $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/source-delivery.ps1'),[ref]$tokens,[ref]$errors)
            . ([scriptblock]::Create(($ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Assert-DeliveryBootstrapAgentTargetSupport'},$false)).Extent.Text))
            $legacy=[Management.Automation.Language.Parser]::ParseInput('param([string]$Action) $Action',[ref]$tokens,[ref]$errors)
            $bound=@{Action='Plan';AgentTarget='kilocode'}
            {Assert-DeliveryBootstrapAgentTargetSupport $legacy ('a'*40) $bound}|Should -Throw '*DELIVERY_E2E_CLIENT_OPTION_UNSUPPORTED*Publish*same explicit command*'
            $bound.AgentTarget|Should -BeExactly 'kilocode'
            {Assert-DeliveryBootstrapAgentTargetSupport $legacy ('a'*40) @{Action='Plan'}}|Should -Not -Throw
            $current=[Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'scripts/source-delivery-supervisor.ps1'),[ref]$tokens,[ref]$errors)
            {Assert-DeliveryBootstrapAgentTargetSupport $current ('b'*40) $bound}|Should -Not -Throw
            $bound.Count|Should -Be 2;$bound.AgentTarget|Should -BeExactly 'kilocode'
            # Execute the entrypoint's actual bound-parameter projection; no publication.
            $projection=$ast.Find({param($n)$n -is [Management.Automation.Language.ForEachStatementAst] -and $n.Extent.Text -ceq 'foreach ($entry in $PSBoundParameters.GetEnumerator()) { $arguments[$entry.Key] = $entry.Value }'},$true)
            $projection|Should -Not -BeNullOrEmpty
            $projectBoundParameters=[scriptblock]::Create('param($Action,$AgentTarget) $arguments=@{};'+$projection.Extent.Text+';return $arguments')
            $delegated=& $projectBoundParameters @bound
            $delegated.Count|Should -Be 2;$delegated.AgentTarget|Should -BeExactly 'kilocode'
        }
    }
}
