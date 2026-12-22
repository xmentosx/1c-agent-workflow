Describe 'ITL component lifecycle' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath

        function Write-FixtureFile {
            param([string]$Path, [string]$Text)
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
            [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
        }

        function Save-FixtureCommit {
            param([string]$Path)
            foreach ($arguments in @(@('add', '--all'), @('commit', '--quiet', '-m', 'fixture'))) {
                $output = & git -C $Path @arguments 2>&1
                if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
            }
        }

        function New-LifecycleFixture {
            param([object[]]$Components, [hashtable]$Contours = @{}, [string]$Branch = 'itldev/задача')
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl lifecycle компоненты ' + [guid]::NewGuid().ToString('N'))
            $config = [ordered]@{ schemaVersion = 1; components = $Components; auxiliaryContours = $Contours; aiRules = [ordered]@{ tools = @('codex') } }
            Write-FixtureFile (Join-Path $root '.agent-1c/project.json') ($config | ConvertTo-Json -Depth 20)
            Write-FixtureFile (Join-Path $root '.gitignore') ".agent-1c/dev-branches/`n.agent-1c/auxiliary-contours/`n.agent-1c/infobases/`n.agent-1c/runtime/`n.agent-1c/runs/`n.agent-1c/locks/`nbuild/`nвнешний/`n"
            foreach ($file in @('src/cf/Configuration.xml', 'src/приёмник/cf/Configuration.xml', 'services/svc/app.txt', 'web/svc-ui/app.js', 'tests/features/smoke.feature', 'tests/приёмник/smoke.feature', 'tests/integration/contract.txt')) {
                Write-FixtureFile (Join-Path $root $file) 'first'
            }
            & git -C $root init --quiet
            & git -C $root config user.email test@example.com
            & git -C $root config user.name Fixture
            & git -C $root config core.autocrlf false
            & git -C $root checkout --quiet -b master
            Save-FixtureCommit $root
            if ($Branch) { & git -C $root checkout --quiet -b $Branch }
            return $root
        }

        $TwoConfigurations = @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }
            [ordered]@{ componentId = 'receiver'; kind = 'onec-configuration'; path = 'src/приёмник'; testsPath = 'tests/приёмник' }
            [ordered]@{ componentId = 'svc'; kind = 'service'; path = 'services/svc' }
            [ordered]@{ componentId = 'svc-ui'; kind = 'web'; path = 'web/svc-ui'; dependencies = @('svc') }
            [ordered]@{ componentId = 'exchange-check'; kind = 'integration'; path = 'tests/integration'; dependencies = @('receiver', 'svc-ui'); contour = 'receiver' }
        )
        $ReceiverContour = @{ receiver = @{ baseMode = 'managed-file'; configurationPath = 'src/приёмник/cf'; tests = @{ includePrimary = $false; path = 'tests/приёмник' } } }

        # Stands in for the helper process of each owner and records its evidence.
        $OwnerStubs = {
            $script:HelperCalls = [Collections.Generic.List[string]]::new()
            $script:HelperFailures = @{}
            $script:BuildEvidence = @{}
            function Test-ItlComponentHasBuildRoute { param($Component) $Component.componentId -like 'svc*' }
            function Get-ItlComponentBuildEvidence { param($Component) $script:BuildEvidence[$Component.componentId] }
            function Get-VerificationState { param($State) $State.verification }
            function Invoke-ItlComponentHelper {
                param([string]$HelperAction, [string[]]$Arguments = @(), [hashtable]$Completed)
                $key = (@($HelperAction) + $Arguments) -join ' '
                if ($Completed.ContainsKey($key)) { return $Completed[$key] }
                $script:HelperCalls.Add($key)
                $failure = [string]$script:HelperFailures[$key]
                $manifest = ''; $resultPath = ''
                if (-not $failure) {
                    if ($HelperAction -eq 'component-build') { $script:BuildEvidence[$Arguments[1]] = [pscustomobject]@{ status = 'passed'; testStatus = 'passed'; fresh = $true } }
                    if ($HelperAction -like '*-auxiliary-contour') {
                        $contour = Get-AuxiliaryContour -Name $Arguments[1]
                        $source = Get-AuxiliaryContourFingerprint -Contour $contour
                        $updates = @{ readinessStatus = 'ready'; connectionIdentityHash = (Get-AuxiliaryContourConnection -Contour $contour).identityHash; sourceFingerprint = $source.combined }
                        if ($HelperAction -like 'check-*') { $updates.lastVerificationStatus = 'passed'; $updates.lastVerificationFingerprint = Get-AuxiliaryVerificationFingerprint -ReadyContext ([pscustomobject]@{ source = $source }) -FeaturePaths @(Get-AuxiliaryRequiredFeaturePaths -Contour $contour) }
                        Save-AuxiliaryContourState -Contour $contour -Updates $updates | Out-Null
                    }
                    if ($HelperAction -match 'result|package') {
                        $resultPath = Join-Path $Root ('build/result/' + ($Arguments -join '_').Replace('@', '') + $HelperAction + '.cf')
                        Write-FixtureFile $resultPath 'binary'
                        $manifest = "$resultPath.manifest.json"
                        Write-FixtureFile $manifest '{}'
                    }
                }
                $Completed[$key] = [pscustomobject]@{ succeeded = -not $failure; error = $failure; requiredAction = ''; userReport = ''; resultPath = $resultPath; manifestPath = $manifest; statusPath = 'status.json' }
                return $Completed[$key]
            }
        }
        function Get-ComponentResult { param($Report, [string]$Id) @($Report.components | Where-Object { $_.componentId -eq $Id })[0] }
    }

    BeforeEach {
        $ComponentRouteOnly = $false
        $AllowUnverifiedResult = $false
    }

    AfterEach {
        if ($Root -and (Split-Path -Leaf $Root) -like 'itl lifecycle*') { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    Context 'two 1C configurations, services and an integration check' {
        BeforeEach {
            $Root = New-LifecycleFixture -Components $TwoConfigurations -Contours $ReceiverContour
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            . $OwnerStubs
            $branchState = [pscustomobject]@{ devBranch = 'itldev/задача'; devBranchKind = 'configuration'; devBranchInfoBasePath = (Join-Path $Root '.agent-1c/infobases/задача'); lastConfigDesignerFingerprint = ''
                verification = [pscustomobject]@{ isFreshPassed = $true; changeFreshPassed = $true; effectiveStatus = 'passed'; acceptanceRemaining = @(); reason = '' } }
            function Read-DevBranchState { $branchState }
            $branchState.lastConfigDesignerFingerprint = (Get-ConfigSourceFingerprint -ExportPath 'src/cf').fingerprint
        }

        It 'gives every 1C component its own infobase, state, tests and evidence' {
            $components = @{}
            foreach ($component in @(Get-ItlProjectComponents)) { $components[$component.componentId] = $component }
            @(Get-ItlComponentRoutes -Component $components.main -State $branchState).kind | Should -Be 'branch'
            $receiver = @(Get-ItlComponentRoutes -Component $components.receiver -State $branchState)
            $receiver.kind | Should -Be 'contour'
            $connection = Get-AuxiliaryContourConnection -Contour $receiver[0].contour
            $connection.path | Should -Not -Be $branchState.devBranchInfoBasePath
            # A passed branch check proves nothing about the second configuration.
            (Get-ItlComponentEvidence -Component $components.main -State $branchState).status | Should -Be 'passed'
            (Get-ItlComponentEvidence -Component $components.receiver -State $branchState).status | Should -Be 'not-run'
        }

        It 'starts no 1C operation for a service change without a declared integration' {
            $config = Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json
            $config.components = @($config.components | Where-Object { $_.componentId -ne 'exchange-check' })
            [IO.File]::WriteAllText($script:ConfigPath, ($config | ConvertTo-Json -Depth 20))
            Save-FixtureCommit $Root
            & git -C $Root branch --quiet -f master HEAD
            Read-ProjectConfig
            Write-FixtureFile (Join-Path $Root 'services/svc/app.txt') 'second'
            $report = Invoke-ItlComponentChecks 6>$null
            @($script:HelperCalls) | Should -Be @('component-build -ComponentId svc')
            $report.status | Should -Be 'passed'
            (Get-ComponentResult $report 'main').status | Should -Be 'unchanged'
            (Get-ComponentResult $report 'receiver').status | Should -Be 'unchanged'
            $dependent = Get-ComponentResult $report 'svc-ui'
            $dependent.status | Should -Be 'unchanged'
            @($dependent.affectedBy) | Should -Be @('svc')
            $script:HelperCalls.Clear()
            Update-ItlComponents 6>$null | Out-Null
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'runs the declared integration route when a transitive dependency changes' {
            Write-FixtureFile (Join-Path $Root 'services/svc/app.txt') 'second'
            $report = Invoke-ItlComponentChecks 6>$null
            @($script:HelperCalls) | Should -Be @('component-build -ComponentId svc', 'check-auxiliary-contour -AuxiliaryContourName receiver')
            $report.status | Should -Be 'passed'
            (Get-ComponentResult $report 'exchange-check').reasons | Should -Contain 'integration'
            (Get-ComponentResult $report 'receiver').status | Should -Be 'unchanged'
        }

        It 'loads and checks one shared contour once and reuses only current evidence' {
            Write-FixtureFile (Join-Path $Root 'src/приёмник/cf/Configuration.xml') 'second'
            $first = Invoke-ItlComponentChecks 6>$null
            @($script:HelperCalls) | Should -Be @('check-auxiliary-contour -AuxiliaryContourName receiver')
            $first.status | Should -Be 'passed'
            $script:HelperCalls.Clear()
            $second = Invoke-ItlComponentChecks 6>$null
            $script:HelperCalls.Count | Should -Be 0
            (Get-ComponentResult $second 'receiver').reused | Should -BeTrue
            Write-FixtureFile (Join-Path $Root 'tests/приёмник/smoke.feature') 'changed'
            (Get-ItlComponentStatusReport).components | Where-Object { $_.componentId -eq 'receiver' } | ForEach-Object { $_.checkStatus } | Should -Be 'stale'
            Invoke-ItlComponentChecks 6>$null | Out-Null
            $script:HelperCalls.Count | Should -Be 1
        }

        It 'continues independent components after a failure and skips only the dependent integration' {
            foreach ($file in 'services/svc/app.txt', 'src/cf/Configuration.xml') { Write-FixtureFile (Join-Path $Root $file) 'second' }
            $script:HelperFailures['component-build -ComponentId svc'] = 'tests failed'
            { Invoke-ItlComponentChecks 6>$null } | Should -Throw 'ITL_COMPONENT_CHECK_FAILED: svc: tests failed*repeat the same check*'
            @($script:HelperCalls) | Should -Be @('component-build -ComponentId svc', 'check-dev-branch')
            $script:RunUserReport | Should -Match 'exchange-check: не проверено'
            # The stated continuation: fix and repeat.
            $script:HelperFailures.Clear()
            $script:HelperCalls.Clear()
            (Invoke-ItlComponentChecks 6>$null).status | Should -Be 'passed'
            @($script:HelperCalls) | Should -Contain 'check-auxiliary-contour -AuxiliaryContourName receiver'
        }

        It 'keeps the aggregate partial for an unselected change and for open acceptance' {
            foreach ($file in 'services/svc/app.txt', 'src/cf/Configuration.xml') { Write-FixtureFile (Join-Path $Root $file) 'second' }
            $branchState.verification = [pscustomobject]@{ isFreshPassed = $false; changeFreshPassed = $true; effectiveStatus = 'partial'; acceptanceRemaining = @('A1'); reason = '' }
            $report = Invoke-ItlComponentChecks -ComponentId 'svc' 6>$null
            $report.status | Should -Be 'partial'
            (Get-ComponentResult $report 'main').status | Should -Be 'not-selected'
            $report = Invoke-ItlComponentChecks -ComponentId 'svc, main' 6>$null
            $main = Get-ComponentResult $report 'main'
            $main.status | Should -Be 'partial'
            $main.reason | Should -Match 'A1'
        }

        It 'loads changed and outdated bases and leaves a base that was never needed absent' {
            Update-ItlComponents 6>$null | Out-Null
            $script:HelperCalls.Count | Should -Be 0
            (Update-ItlComponents -ComponentId receiver 6>$null).components | Where-Object { $_.componentId -eq 'receiver' } | ForEach-Object { $_.status } | Should -Be 'updated'
            $script:HelperCalls.Clear()
            # Master brings a new receiver version: not a branch change, but the loaded base is outdated.
            Write-FixtureFile (Join-Path $Root 'src/приёмник/cf/Configuration.xml') 'from master'
            Save-FixtureCommit $Root
            & git -C $Root branch --quiet -f master HEAD
            (Get-ItlComponentSelection).entries | Where-Object { $_.changed } | Should -BeNullOrEmpty
            Write-ItlStaleComponentNotice 6>&1 | Should -Match 'receiver.*component-update'
            Update-ItlComponents 6>$null | Out-Null
            @($script:HelperCalls) | Should -Be @('update-auxiliary-contour -AuxiliaryContourName receiver')
        }

        It 'does not take the dump index rewritten by a load for a source change' {
            Write-FixtureFile (Join-Path $Root 'src/cf/ConfigDumpInfo.xml') 'written by 1C'
            Save-FixtureCommit $Root
            Write-FixtureFile (Join-Path $Root 'src/приёмник/cf/ConfigDumpInfo.xml') 'written by 1C'
            $selection = Get-ItlComponentSelection
            @($selection.entries | Where-Object { $_.changed }).Count | Should -Be 0
            @($selection.unownedChanges).Count | Should -Be 0
        }

        It 'reports changes outside every component without claiming their check' {
            Write-FixtureFile (Join-Path $Root 'общая библиотека/lib.txt') 'x'
            $report = Invoke-ItlComponentChecks 6>$null
            $report.status | Should -Be 'nothing-changed'
            @($report.unownedChanges) | Should -Be @('общая библиотека/lib.txt')
            $script:RunUserReport | Should -Match 'Изменения вне компонентов: 1'
        }

        It 'exports component manifests and one project manifest without local paths' {
            foreach ($file in 'services/svc/app.txt', 'src/приёмник/cf/Configuration.xml') { Write-FixtureFile (Join-Path $Root $file) 'second' }
            Invoke-ItlComponentChecks 6>$null | Out-Null
            $script:HelperCalls.Clear()
            $report = Export-ItlComponentResults 6>$null
            @($script:HelperCalls) | Should -Be @('component-package -ComponentId svc', 'export-auxiliary-contour-result -AuxiliaryContourName receiver -AllowUnverifiedResult')
            $report.status | Should -Be 'complete'
            $text = Read-Utf8Text -Path $report.manifestPath
            $text | Should -Not -Match ([regex]::Escape($Root.Replace('\', '\\')))
            $manifest = $text | ConvertFrom-Json
            @($manifest.components).Count | Should -Be 5
            $manifest.project.commit | Should -Be ([string](& git -C $Root rev-parse HEAD)).Trim()
            $manifest.project.worktreeClean | Should -BeFalse
            $manifest.inputs.identity | Should -Be ''
            $manifest.inputs.reason | Should -Be 'ITL_COMPONENT_INPUT_NOT_COMMITTED'
            Save-FixtureCommit $Root
            $committed = Read-Utf8Text -Path (Export-ItlComponentResults 6>$null).manifestPath | ConvertFrom-Json
            $committed.inputs.identity | Should -Be (Get-ItlProjectInputIdentity).identity
            $receiver = Get-ComponentResult $manifest 'receiver'
            $receiver.checkStatus | Should -Be 'passed'
            $file = Join-Path $Root ('build/result/' + $receiver.manifests[0].file)
            (Get-FileHash -LiteralPath $file).Hash | Should -Be $receiver.manifests[0].sha256
            $main = Get-ComponentResult $manifest 'main'
            $main.status | Should -Be 'not-included'
            $main.checkStatus | Should -Be 'not-claimed'
        }

        It 'records a failed export next to the finished components and keeps an unchecked result partial' {
            foreach ($file in 'services/svc/app.txt', 'src/cf/Configuration.xml') { Write-FixtureFile (Join-Path $Root $file) 'second' }
            $script:HelperFailures['export-dev-branch-result'] = 'base is busy'
            { Export-ItlComponentResults 6>$null } | Should -Throw 'ITL_COMPONENT_RESULT_FAILED: main: base is busy*repeat the export*'
            $manifest = Read-Utf8Text -Path $script:RunResultManifestPath | ConvertFrom-Json
            $manifest.status | Should -Be 'partial'
            (Get-ComponentResult $manifest 'svc').status | Should -Be 'exported'
            (Get-ComponentResult $manifest 'svc').checkStatus | Should -Be 'not-run'
            $script:HelperFailures.Clear()
            (Get-ComponentResult (Export-ItlComponentResults 6>$null) 'main').status | Should -Be 'exported'
        }

        It 'orchestrates the usual commands and leaves branch diagnostics with their owner' {
            foreach ($name in 'VerificationTrigger', 'VanessaFeaturePath', 'VanessaFilterTags', 'YAxUnitModule', 'ExplicitVerificationComponent', 'RepositoryTransferMode') { Set-Variable -Name $name -Value '' }
            $Fast = $false
            Test-ItlComponentOrchestration -RequestedAction 'check-dev-branch' | Should -BeTrue
            Test-ItlComponentOrchestration -RequestedAction 'export-dev-branch-result' | Should -BeTrue
            Test-ItlComponentOrchestration -RequestedAction 'refresh-dev-branch' | Should -BeFalse
            $VerificationTrigger = 'repair'
            Test-ItlComponentOrchestration -RequestedAction 'check-dev-branch' | Should -BeFalse
            $VerificationTrigger = ''
            $ComponentRouteOnly = $true
            Test-ItlComponentOrchestration -RequestedAction 'check-dev-branch' | Should -BeFalse
            $ComponentRouteOnly = $false
            $script:Config = [pscustomobject]@{ schemaVersion = 1 }
            Test-ItlComponentOrchestration -RequestedAction 'check-dev-branch' | Should -BeFalse
            $script:Config = [pscustomobject]@{ schemaVersion = 1; components = @([pscustomobject]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }) }
            Test-ItlComponentOrchestration -RequestedAction 'check-dev-branch' | Should -BeFalse
        }
    }

    It 'stops before loading two configurations into one infobase and names the continuation' {
        $contours = @{
            receiver = @{ baseMode = 'attached-disposable'; configurationPath = 'src/приёмник/cf' }
            other = @{ baseMode = 'attached-disposable'; configurationPath = 'src/cf' }
        }
        $Root = New-LifecycleFixture -Components $TwoConfigurations -Contours $contours
        $shared = Join-Path $Root 'общая база'
        [IO.File]::WriteAllText((Join-Path $Root '.dev.env'), "ITL_AUX_RECEIVER_INFOBASE_KIND=file`nITL_AUX_RECEIVER_INFOBASE_PATH=$shared`nITL_AUX_OTHER_INFOBASE_KIND=file`nITL_AUX_OTHER_INFOBASE_PATH=$shared`n", [Text.UTF8Encoding]::new($false))
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Import-DotEnv -Path (Join-Path $Root '.dev.env')
        Read-ProjectConfig
        . $OwnerStubs
        try {
            { Update-ItlComponents -ComponentId receiver 6>$null } | Should -Throw 'ITL_COMPONENT_UPDATE_FAILED*ITL_COMPONENT_INFOBASE_SHARED*separate infobase*'
            $script:HelperCalls.Count | Should -Be 0
            [Environment]::SetEnvironmentVariable('ITL_AUX_RECEIVER_INFOBASE_PATH', (Join-Path $Root 'отдельная база'), 'Process')
            Update-ItlComponents -ComponentId receiver 6>$null | Out-Null
            $script:HelperCalls.Count | Should -Be 1
        } finally {
            foreach ($name in 'RECEIVER', 'OTHER') { foreach ($field in 'KIND', 'PATH') { [Environment]::SetEnvironmentVariable("ITL_AUX_${name}_INFOBASE_$field", $null, 'Process') } }
        }
    }

    It 'selects everything without a branch base and names a 1C component without an infobase' {
        $Root = New-LifecycleFixture -Components $TwoConfigurations -Contours @{} -Branch ''
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        . $OwnerStubs
        $selection = Get-ItlComponentSelection
        $selection.basis | Should -Be 'all-without-branch-base'
        @($selection.entries | Where-Object { -not $_.selected }).Count | Should -Be 0
        $report = Invoke-ItlComponentChecks -ComponentId receiver 6>$null
        $report.status | Should -Be 'partial'
        (Get-ComponentResult $report 'receiver').reason | Should -Match 'configure-auxiliary-contour'
        { Get-ItlComponentSelection -ComponentId 'missing' } | Should -Throw 'ITL_COMPONENT_NOT_FOUND*'
    }

    It 'follows an external repository by its commit and pin' {
        $components = @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }
            [ordered]@{ componentId = 'svc'; kind = 'service'; sourceProvider = 'git'; path = 'app'; repositoryPath = 'внешний/svc' }
        )
        $Root = New-LifecycleFixture -Components $components -Branch ''
        $repo = Join-Path $Root 'внешний/svc'
        Write-FixtureFile (Join-Path $repo 'app/main.txt') 'first'
        & git -C $repo init --quiet
        & git -C $repo config user.email test@example.com
        & git -C $repo config user.name Fixture
        Save-FixtureCommit $repo
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        . $OwnerStubs
        Set-ItlComponentCommitPin -ComponentId svc | Out-Null
        Save-FixtureCommit $Root
        & git -C $Root checkout --quiet -b itldev/задача
        $reason = { @((Get-ItlComponentSelection).entries | Where-Object { $_.component.componentId -eq 'svc' })[0].reasons }
        @(& $reason).Count | Should -Be 0
        Write-FixtureFile (Join-Path $repo 'app/main.txt') 'second'
        & $reason | Should -Contain 'external-source'
        Save-FixtureCommit $repo
        & $reason | Should -Contain 'external-source'
        Set-ItlComponentCommitPin -ComponentId svc | Out-Null
        @(& $reason) | Should -Be @('declaration')
    }

    It 'gives a clone with the pinned commits the same input identity' {
        $components = @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }
            [ordered]@{ componentId = 'svc'; kind = 'service'; sourceProvider = 'git'; path = 'app'; repositoryPath = 'внешний/svc'; repository = '../../внешний/svc' }
        )
        $Root = New-LifecycleFixture -Components $components -Branch ''
        $repo = Join-Path $Root 'внешний/svc'
        Write-FixtureFile (Join-Path $repo 'app/main.txt') 'first'
        & git -C $repo init --quiet
        foreach ($setting in @(@('user.email', 'test@example.com'), @('user.name', 'Fixture'), @('core.autocrlf', 'false'))) { & git -C $repo config @setting }
        Save-FixtureCommit $repo
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectInputIdentity } | Should -Throw '*ITL_COMPONENT_MANIFEST_UNPINNED*component-pin*'
        Set-ItlComponentCommitPin -ComponentId svc | Out-Null
        { Get-ItlProjectInputIdentity } | Should -Throw 'ITL_COMPONENT_INPUT_NOT_COMMITTED*Commit the prepared changes*'
        Save-FixtureCommit $Root
        $first = Get-ItlProjectInputIdentity
        $first.verified | Should -BeTrue
        ($first | ConvertTo-Json -Depth 12) | Should -Not -Match 'itl lifecycle'

        $clone = Join-Path $Root 'build/копия сборки'
        & git clone --quiet $Root $clone 2>&1 | Out-Null
        # The pin alone defines the input; an absent repository is reported as not verified.
        $absent = Invoke-Agent1cEntrypointProbe -ProbeId 'component-inputs-absent' -HelperPath $HelperPath -ProjectRoot $clone -Action 'component-inputs' -Arguments @{ ExpectedInputIdentity = $first.identity }
        $absent.exitCode | Should -Be 0 -Because $absent.combinedText
        $absent.combinedText | Should -Match '"verified":\s+false'
        $restore = Invoke-Agent1cEntrypointProbe -ProbeId 'component-restore-inputs' -HelperPath $HelperPath -ProjectRoot $clone -Action 'component-restore'
        $restore.exitCode | Should -Be 0 -Because $restore.combinedText
        $restored = Invoke-Agent1cEntrypointProbe -ProbeId 'component-inputs-restored' -HelperPath $HelperPath -ProjectRoot $clone -Action 'component-inputs' -Arguments @{ ExpectedInputIdentity = $first.identity }
        $restored.exitCode | Should -Be 0 -Because $restored.combinedText
        $restored.combinedText | Should -Match '"verified":\s+true'

        Write-FixtureFile (Join-Path $repo 'app/main.txt') 'second'
        { Get-ItlProjectInputIdentity } | Should -Throw 'ITL_COMPONENT_INPUT_NOT_COMMITTED*svc*component-pin*'
        Save-FixtureCommit $repo
        Set-ItlComponentCommitPin -ComponentId svc | Out-Null
        Save-FixtureCommit $Root
        $second = Get-ItlProjectInputIdentity
        $second.identity | Should -Not -Be $first.identity
        { Assert-ItlProjectInputIdentity -Inputs $second -Expected $first.identity } | Should -Throw 'ITL_COMPONENT_INPUT_MISMATCH*component-restore*'
    }

    It 'runs a component through a real helper process that owns its lock and status' {
        $components = @([ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf' }, [ordered]@{ componentId = 'receiver'; kind = 'onec-configuration'; path = 'src/приёмник' })
        $Root = New-LifecycleFixture -Components $components -Contours @{ receiver = @{ baseMode = 'attached-disposable'; configurationPath = 'src/приёмник/cf' } }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        # The missing connection stops the owner before any 1C process.
        $child = Invoke-ItlComponentHelper -HelperAction 'update-auxiliary-contour' -Arguments @('-AuxiliaryContourName', 'receiver') -Completed @{} 6>$null
        $child.succeeded | Should -BeFalse
        $child.error | Should -Match 'ITL_AUXILIARY_CONNECTION_MISSING'
        (Read-Utf8Text -Path $child.statusPath | ConvertFrom-Json).action | Should -Be 'update-auxiliary-contour'
        $status = Invoke-Agent1cEntrypointProbe -ProbeId 'component-status' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-status'
        $status.exitCode | Should -Be 0 -Because $status.combinedText
        $status.combinedText | Should -Match 'itl-component-status'
    }
}
