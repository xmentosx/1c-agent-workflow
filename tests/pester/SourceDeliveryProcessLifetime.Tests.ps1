BeforeAll {
    . (Join-Path $PSScriptRoot "SourceDelivery.TestSupport.ps1")
    . (Join-Path $RepoRoot "scripts/quality-contracts.ps1")
}

Describe "Source develop queue and delivery" {
It "classifies failures without widening the selected route" {
        $definition = Get-DeliveryFunctionDefinitions -Names @('Get-DeliveryFailureClass') | Select-Object -First 1
        $definition | Should -Not -BeNullOrEmpty; Invoke-Expression $definition.Extent.Text
        (Get-DeliveryFailureClass -Message 'cleanup resource could not be removed') | Should -Be 'cleanup'
        (Get-DeliveryFailureClass -Message 'QUALITY_OWNER_MISSING') | Should -Be 'test-contract'
        (Get-DeliveryFailureClass -Message 'invalid parameter invocation') | Should -Be 'invocation'
        (Get-DeliveryFailureClass -Message 'port 1545 is occupied') | Should -Be 'environment'
        (Get-DeliveryFailureClass -Message "Targeted source gate failed with exit code 1.`npester-selection-shards stopped after remaining mode budget 3593 seconds.") | Should -Be 'environment'
        (Get-DeliveryFailureClass -Message 'Pester admission waiting for host physical/commit memory; pending=12') | Should -Be 'environment'
        (Get-DeliveryFailureClass -Message 'DELIVERY_PLAN identity mismatch') | Should -Be 'supervisor'
        (Get-DeliveryFailureClass -Message 'SOURCE_E2E_UPDATE_FAILED: legacy continuation refused') | Should -Be 'supervisor'
        (Get-DeliveryFailureClass -Message 'SOURCE_E2E_WORKFLOW_PACKAGE_INCOMPLETE: managed path missing') | Should -Be 'supervisor'
        (Get-DeliveryFailureClass -Message 'ITL_ENTERPRISE_AUTO_UPDATE_PROOF_MISSING: result file was not created') | Should -Be 'environment'
        (Get-DeliveryFailureClass -Message 'behavior assertion failed') | Should -Be 'product'
    }

It "keeps the delivery wrapper budget above the authoritative child gate budget" {
        $definition = Get-DeliveryFunctionDefinitions -Names @('Get-SourceGateHardBudgetSeconds') | Select-Object -First 1
        $definition | Should -Not -BeNullOrEmpty
        Invoke-Expression $definition.Extent.Text
        $catalog = Get-Content -LiteralPath (Join-Path $RepoRoot 'tests\quality-contracts.json') -Raw -Encoding UTF8 | ConvertFrom-Json

        foreach ($mode in @('Targeted', 'Smoke', 'Full', 'Develop', 'Release')) {
            $budgetPrefix = $mode.Substring(0, 1).ToLowerInvariant() + $mode.Substring(1)
            $childHardSeconds = [int]$catalog.budgets.("${budgetPrefix}HardSeconds")
            $wrapperHardSeconds = Get-SourceGateHardBudgetSeconds -Mode $mode -WorkingRoot $RepoRoot
            $wrapperHardSeconds | Should -Be ($childHardSeconds + 300)
            $wrapperHardSeconds | Should -BeGreaterThan $childHardSeconds
        }

        $missingRoot = Join-Path ([IO.Path]::GetTempPath()) ('itl delivery budget ' + [guid]::NewGuid().ToString('N'))
        { Get-SourceGateHardBudgetSeconds -Mode 'Targeted' -WorkingRoot $missingRoot } | Should -Throw '*Quality contract catalog is missing*'
        (Get-SourceGateHardBudgetSeconds -Mode 'Targeted' -WorkingRoot $missingRoot -AllowMissingCatalog) | Should -Be 7500
        (Get-SourceGateHardBudgetSeconds -Mode 'Targeted' -WorkingRoot $RepoRoot -AllowMissingCatalog) | Should -Be 7500
    }

It "does not shorten an authoritative Develop or Release gate to a reused plan estimate" {
        foreach ($definition in @(Get-DeliveryFunctionDefinitions -Names @('Get-SourceGateHardBudgetSeconds', 'Get-SourceGateSupervisionBudgetSeconds'))) {
            Invoke-Expression $definition.Extent.Text
        }
        $developAllowance = Get-SourceGateHardBudgetSeconds -Mode Develop -WorkingRoot $RepoRoot
        $releaseAllowance = Get-SourceGateHardBudgetSeconds -Mode Release -WorkingRoot $RepoRoot
        (Get-SourceGateSupervisionBudgetSeconds -Mode Develop -WorkingRoot $RepoRoot -PlanBudgetSeconds 900) | Should -Be $developAllowance
        (Get-SourceGateSupervisionBudgetSeconds -Mode Release -WorkingRoot $RepoRoot -PlanBudgetSeconds 900) | Should -Be $releaseAllowance
        (Get-SourceGateSupervisionBudgetSeconds -Mode Develop -WorkingRoot $RepoRoot -PlanBudgetSeconds 6000) | Should -Be ([Math]::Max($developAllowance, 6000))
        (Get-SourceGateSupervisionBudgetSeconds -Mode Develop -WorkingRoot $RepoRoot -PlanBudgetSeconds ($developAllowance + 600)) | Should -Be ($developAllowance + 600)
        (Get-SourceGateSupervisionBudgetSeconds -Mode Develop -WorkingRoot $RepoRoot -PlanBudgetSeconds 900 -InjectedGate) | Should -Be 900
    }

It "bounds taskkill teardown and keeps a direct kill fallback" {
        $definition = Get-DeliveryFunctionDefinitions -Names @('Stop-DeliveryProcessTree') | Select-Object -First 1
        $definition | Should -Not -BeNullOrEmpty
        $text = $definition.Extent.Text
        $text | Should -Match '\[int\]\$TimeoutMilliseconds = 5000'
        $text | Should -Match 'Test-DeliveryProcessCreationIdentity -ProcessId \$processId -CreatedAt \$processStartedAt'
        $text | Should -Match '\$killer\.WaitForExit\(\$remaining\)'
        $text | Should -Not -Match '\$killer\.WaitForExit\(\)'
        $text | Should -Match '\$descendantCreatedAt -gt \$processExitedAt'
        $text | Should -Match 'Test-DeliveryProcessCreationIdentity -ProcessId \$descendantId -CreatedAt \$descendantCreatedAt'
        $text | Should -Match '\$Process\.WaitForExit\(\$remaining\)'
    }

It "rejects reused root and foreign descendant identities without invoking a real kill" {
        $definitions = @(Get-DeliveryFunctionDefinitions -Names @('Test-DeliveryProcessCreationIdentity', 'Stop-DeliveryProcessTree'))
        Invoke-Expression (($definitions | Sort-Object { if ($_.Name -eq 'Test-DeliveryProcessCreationIdentity') { 0 } else { 1 } } | ForEach-Object Extent | ForEach-Object Text) -join "`n")
        $createdAt = [DateTime]::UtcNow.AddMinutes(-1)
        $fakeRoot = [pscustomobject]@{ Id=2147483000; HasExited=$true; StartTime=$createdAt.ToLocalTime(); ExitTime=$createdAt.AddSeconds(1).ToLocalTime() }
        $fakeRoot | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { param([int]$Milliseconds); return $true }
        Mock Get-Process {
            [pscustomobject]@{ Id=$Id; HasExited=$false; StartTime=$createdAt.AddMinutes(1).ToLocalTime() }
        }
        Mock Stop-Process {}

        Stop-DeliveryProcessTree -Process $fakeRoot -TimeoutMilliseconds 50 -CapturedDescendants @(
            [pscustomobject]@{ processId=2147483001; createdAt=$createdAt.AddSeconds(2) },
            [pscustomobject]@{ processId=2147483002; createdAt=$createdAt.AddMilliseconds(500) }
        )

        Assert-MockCalled Stop-Process -Times 0 -Exactly
    }

It "converts typed and round-trip delivery timestamps without current-culture stringification" {
        $definition = Get-DeliveryFunctionDefinitions -Names @('ConvertTo-DeliveryUtcDateTime') | Select-Object -First 1
        Invoke-Expression $definition.Extent.Text
        $priorCulture = [Globalization.CultureInfo]::CurrentCulture
        try {
            [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('ru-RU')
            $expected = '2026-08-18T12:38:51.2815040Z'
            $typedDateTime = [DateTime]::new(2026, 8, 18, 12, 38, 51, [DateTimeKind]::Utc).AddTicks(2815040)
            $typedOffset = [DateTimeOffset]::new($typedDateTime)

            (ConvertTo-DeliveryUtcDateTime -Value $typedDateTime).ToString('o') | Should -Be $expected
            (ConvertTo-DeliveryUtcDateTime -Value $typedOffset).ToString('o') | Should -Be $expected
            (ConvertTo-DeliveryUtcDateTime -Value $expected).ToString('o') | Should -Be $expected
        } finally {
            [Globalization.CultureInfo]::CurrentCulture = $priorCulture
        }
    }

It "persists compact gate and release stage timing for the publication result" {
        $write = Get-DeliveryFunctionDefinitions -Names @('Write-DeliveryRunRecord') | Select-Object -First 1
        $summary = Get-DeliveryFunctionDefinitions -Names @('Get-DeliveryQualificationTimingSummary') | Select-Object -First 1
        $write.Extent.Text | Should -Match 'releaseE2E'
        $write.Extent.Text | Should -Match 'executedStages'
        $write.Extent.Text | Should -Match 'invalidationDetails'
        $write.Extent.Text | Should -Match 'slowestStages'
        $summary.Extent.Text | Should -Match 'operationDurationMs'
        $summary.Extent.Text | Should -Match 'gateDurationMs'
    }

It 'reports the full promotion trace and distinguishes recovered confirmations' {
        $definitions = @(Get-DeliveryFunctionDefinitions -Names @(
            'ConvertTo-DeliveryUtcDateTime', 'Get-DeliveryQualificationTimingSummary'))
        . ([scriptblock]::Create(($definitions.Extent.Text -join "`n")))
        $tree = 'a' * 40
        $start = [DateTime]::UtcNow.AddMinutes(-60)
        $script:ActiveOperation = [pscustomobject]@{
            startedAt = $start.AddMinutes(58)
            publication = [pscustomobject]@{
                trace = [pscustomobject]@{startedAt=$start}
                channels = [pscustomobject]@{
                    develop = [pscustomobject]@{commit=('b'*40);at=$start.AddMinutes(59);recovered=$true}
                    master = [pscustomobject]@{commit=('c'*40);at=$start.AddMinutes(59);recovered=$false}
                }
            }
        }
        function Get-DeliveryRunHistory {
            [pscustomobject]@{indexStatus='ready';truncated=$false;lastRuns=@(
                [pscustomobject]@{tree=$tree;mode='Develop';status='passed';startedAt=$start.AddMinutes(15);durationMs=120000;stages=@()}
            )}
        }
        $script:DeliveryRunHotIndexCapacity = 24
        $preparation = [pscustomobject]@{durationMs=8000;steps=@([pscustomobject]@{name='stand-capture';status='passed';durationMs=8000})}
        try {
            $summary = Get-DeliveryQualificationTimingSummary -Tree $tree -NotBefore $start -OperationStartedAt $start.AddMinutes(59) -StandPreparation $preparation
            $summary.operationDurationMs | Should -BeGreaterOrEqual 3600000
            $summary.invocationDurationMs | Should -BeLessThan 180000
            $summary.beforeDevelopGateMs | Should -Be 900000
            $summary.channels.master.elapsedMs | Should -Be 3540000
            $summary.channels.develop.elapsedMs | Should -BeNullOrEmpty
            $summary.channels.develop.recovered | Should -BeTrue
            $summary.standPreparationSteps[0].durationMs | Should -Be 8000
            $script:ActiveOperation.publication.trace.startedAt = $null
            (Get-DeliveryQualificationTimingSummary -Tree $tree -NotBefore $start).operationDurationMs | Should -BeNullOrEmpty
        } finally {
            Remove-Variable -Name ActiveOperation -Scope Script -ErrorAction SilentlyContinue
        }
    }

It "fails fast below Windows 10 or Windows Server 2016 before using atomic job-list launch" {
        $startDefinition = Get-DeliveryFunctionDefinitions -Names @('Start-DeliveryProcess') | Select-Object -First 1
        $startDefinition.Extent.Text | Should -Match 'AssertAtomicJobListSupport\(\);\s*IntPtr job = CreateJobObject'
        $startDefinition.Extent.Text | Should -Match 'RtlGetVersion'
        $startDefinition.Extent.Text | Should -Match 'requires Windows 10 or Windows Server 2016\+'
        $startDefinition.Extent.Text | Should -Not -Match 'PlatformNotSupportedException[\s\S]+Start-Process'
    }

It "lets a Windows PowerShell delivery child rebuild its native module path when launched from PowerShell Core" {
        $startDefinition = Get-DeliveryFunctionDefinitions -Names @('Start-DeliveryProcess') | Select-Object -First 1
        $text = $startDefinition.Extent.Text
        $resetOffset = $text.IndexOf('environment = CreateEnvironmentWithout("PSModulePath")', [StringComparison]::Ordinal)
        $launchOffset = $text.IndexOf('[ItlDeliveryProcessJob]::Start(', [StringComparison]::Ordinal)

        $text | Should -Match '\$resetModulePathForWindowsPowerShell = \[string\]\$PSVersionTable\.PSEdition -eq "Core"'
        $resetOffset | Should -BeGreaterThan -1
        $resetOffset | Should -BeLessThan $launchOffset
        $text | Should -Match 'CREATE_UNICODE_ENVIRONMENT'
        $text | Should -Match 'Marshal\.FreeHGlobal\(environment\)'
        $text | Should -Match '\[ItlDeliveryProcessJob\]::Start\([^\r\n]+\$resetModulePathForWindowsPowerShell\)'
    }

It "owns the publication gate tree across forced wrapper termination" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl delivery cancel путь " + [guid]::NewGuid().ToString("N"))
        $wrapper = $null; $gatePid = 0; $childPid = 0
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $gatePath = Join-Path $tempRoot "interrupt-gate.ps1"
            Set-Content -LiteralPath $gatePath -Encoding UTF8 -Value @'
param([string]$Mode)
$payload = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('while ($true) { Start-Sleep -Seconds 1 }'))
$child = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo', '-NoProfile', '-EncodedCommand', $payload) -WindowStyle Hidden -PassThru
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'child.pid'), [string]$child.Id, [Text.UTF8Encoding]::new($false))
while ($true) { Start-Sleep -Seconds 1 }
'@
            # The wrapper runs the real gate closure; only its run-record and operation writers are substituted below.
            . (Join-Path $PSScriptRoot 'FunctionClosure.TestSupport.ps1')
            $gateClosure = @(Get-TestFunctionClosure -Path @(Join-Path $RepoRoot 'scripts/source-delivery-process.ps1') -Root @('Invoke-SourceGate') -Exclude @('Update-DeliveryOperation', 'Write-DeliveryRunRecord'))
            $functions = @($gateClosure) + @(Get-DeliveryFunctionDefinitions -Names @('Invoke-ComponentPublicationFinalizer'))
            $identityDefinition = $functions | Where-Object Name -eq 'Test-DeliveryProcessCreationIdentity' | Select-Object -First 1
            $stopDefinition = $functions | Where-Object Name -eq 'Stop-DeliveryProcessTree' | Select-Object -First 1
            $startDefinition = $functions | Where-Object Name -eq 'Start-DeliveryProcess' | Select-Object -First 1
            $closeJobDefinition = $functions | Where-Object Name -eq 'Close-DeliveryProcessJob' | Select-Object -First 1
            $gateDefinition = $functions | Where-Object Name -eq 'Invoke-SourceGate' | Select-Object -First 1
            $finalizerDefinition = $functions | Where-Object Name -eq 'Invoke-ComponentPublicationFinalizer' | Select-Object -First 1
            $stopDefinition | Should -Not -BeNullOrEmpty
            $startDefinition.Extent.Text | Should -Match 'JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE'
            $startDefinition.Extent.Text | Should -Match 'PROC_THREAD_ATTRIBUTE_JOB_LIST'
            $startDefinition.Extent.Text | Should -Match 'EXTENDED_STARTUPINFO_PRESENT'
            $startDefinition.Extent.Text | Should -Not -Match 'AssignProcessToJobObject'
            $closeJobDefinition.Extent.Text | Should -Match 'Stop-DeliveryProcessTree -Process \$Process'
            $closeJobDefinition.Extent.Text | Should -Match 'publication cannot continue'
            $closeJobDefinition.Extent.Text | Should -Not -Match 'Write-Warning'
            $gateDefinition.Extent.Text | Should -Match 'Start-DeliveryProcess -ArgumentList'
            $gateDefinition.Extent.Text | Should -Match 'finally\s*\{[\s\S]+Close-DeliveryProcessJob -JobHandle \$processJob -Process \$process -PriorErrorMessage \$gateError'
            $finalizerDefinition.Extent.Text | Should -Match 'Start-DeliveryProcess -ArgumentList'
            $finalizerDefinition.Extent.Text | Should -Match 'finally\s*\{[\s\S]+Close-DeliveryProcessJob -JobHandle \$processJob -Process \$process -PriorErrorMessage \$finalizerError'
            $finalizerDefinition.Extent.Text | Should -Not -Match 'Start-Process[^\r\n]+-Wait'

            $escapedRoot = $tempRoot.Replace("'", "''")
            $escapedGate = $gatePath.Replace("'", "''")
            $runspaceBody = @(
                @($gateClosure | ForEach-Object { $_.Extent.Text })
                @'
function Update-DeliveryOperation {
    param([hashtable]$Values)
    if ($Values.ContainsKey('gatePid') -and [int]$Values.gatePid -gt 0) {
        [IO.File]::WriteAllText((Join-Path $script:TestRoot 'gate.pid'), [string]$Values.gatePid, [Text.UTF8Encoding]::new($false))
    }
}
function Write-DeliveryRunRecord { return 'test-run.json' }
function Get-DeliveryCommonGitDirectory { return (Join-Path $script:TestRoot 'common git') }
'@
                "`$script:Root = '$escapedRoot'"
                "`$script:GateScript = '$escapedGate'"
                "`$script:TestRoot = '$escapedRoot'"
                '$CoverageContract = @(); $AiRulesSource = ""; $E2EProjectRoot = ""; $ReleaseResumeMode = "Auto"'
                "Invoke-SourceGate -Mode 'Develop' -WorkingRoot '$escapedRoot'"
            ) -join [Environment]::NewLine
            $wrapperPath = Join-Path $tempRoot 'delivery-wrapper.ps1'
            [IO.File]::WriteAllText($wrapperPath, ($runspaceBody + [Environment]::NewLine), [Text.UTF8Encoding]::new($true))
            $wrapperStdout = Join-Path $tempRoot 'wrapper.stdout.log'; $wrapperStderr = Join-Path $tempRoot 'wrapper.stderr.log'
            $wrapper = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $wrapperPath + '"')) -WindowStyle Hidden -RedirectStandardOutput $wrapperStdout -RedirectStandardError $wrapperStderr -PassThru
            $null = $wrapper.Handle

            $gatePidPath = Join-Path $tempRoot 'gate.pid'; $childPidPath = Join-Path $tempRoot 'child.pid'
            $readyDeadline = [DateTime]::UtcNow.AddSeconds(15)
            while ([DateTime]::UtcNow -lt $readyDeadline -and (-not (Test-Path -LiteralPath $gatePidPath) -or -not (Test-Path -LiteralPath $childPidPath))) { Start-Sleep -Milliseconds 100 }
            Test-Path -LiteralPath $gatePidPath | Should -BeTrue
            Test-Path -LiteralPath $childPidPath | Should -BeTrue
            $gatePid = [int](Get-Content -LiteralPath $gatePidPath -Raw -Encoding UTF8)
            $childPid = [int](Get-Content -LiteralPath $childPidPath -Raw -Encoding UTF8)
            (Get-Process -Id $gatePid -ErrorAction Stop).HasExited | Should -BeFalse
            (Get-Process -Id $childPid -ErrorAction Stop).HasExited | Should -BeFalse

            Stop-Process -Id $wrapper.Id -Force -ErrorAction Stop
            [void]$wrapper.WaitForExit(15000)
            $exitDeadline = [DateTime]::UtcNow.AddSeconds(15)
            do {
                $gateAlive = $null -ne (Get-Process -Id $gatePid -ErrorAction SilentlyContinue)
                $childAlive = $null -ne (Get-Process -Id $childPid -ErrorAction SilentlyContinue)
                if (-not $gateAlive -and -not $childAlive) { break }
                Start-Sleep -Milliseconds 100
            } while ([DateTime]::UtcNow -lt $exitDeadline)
            $gateAlive | Should -BeFalse
            $childAlive | Should -BeFalse
            # The killed supervisor's gate slot is free without any recovery
            # step; its stale holder record is not reported as live.
            $slotPath = Join-Path $tempRoot 'common git\itl\gate-slots\slot-0.lock'
            (Get-Content -LiteralPath $slotPath -Raw -Encoding UTF8) | Should -Match ('"pid":' + $wrapper.Id + ',')
            $slot = [IO.File]::Open($slotPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
            $slot.Dispose()
        } finally {
            if ($wrapper -and -not $wrapper.HasExited) { Stop-Process -Id $wrapper.Id -Force -ErrorAction SilentlyContinue }
            foreach ($processId in @($gatePid, $childPid)) { if ($processId -gt 0) { Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue } }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

It "owns the custom finalizer and its grandchild across forced wrapper termination" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl finalizer cancel путь " + [guid]::NewGuid().ToString("N"))
        $wrapper = $null; $finalizerPid = 0; $childPid = 0
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $finalizerPath = Join-Path $tempRoot "interrupt-finalizer.ps1"
            Set-Content -LiteralPath $finalizerPath -Encoding UTF8 -Value @'
param([string]$RepositoryRoot, [string]$SourceRepositoryRoot, [string]$CandidateCommit, [string]$Remote, [switch]$ReleaseQualified)
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'finalizer.pid'), [string]$PID, [Text.UTF8Encoding]::new($false))
$payload = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('while ($true) { Start-Sleep -Seconds 1 }'))
$child = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo', '-NoProfile', '-EncodedCommand', $payload) -WindowStyle Hidden -PassThru
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'finalizer-child.pid'), [string]$child.Id, [Text.UTF8Encoding]::new($false))
while ($true) { Start-Sleep -Seconds 1 }
'@
            $names = @('Test-DeliveryProcessCreationIdentity', 'Stop-DeliveryProcessTree', 'Start-DeliveryProcess', 'Close-DeliveryProcessJob', 'ConvertTo-DeliveryNativeArgument', 'Invoke-ComponentPublicationFinalizer')
            $functions = @(Get-DeliveryFunctionDefinitions -Names $names)
            foreach ($name in $names) { ($functions | Where-Object Name -eq $name | Select-Object -First 1) | Should -Not -BeNullOrEmpty }

            $escapedRoot = $tempRoot.Replace("'", "''")
            $escapedFinalizer = $finalizerPath.Replace("'", "''")
            $runspaceBody = @(
                ($functions | Where-Object Name -eq 'Test-DeliveryProcessCreationIdentity' | Select-Object -First 1).Extent.Text
                ($functions | Where-Object Name -eq 'Stop-DeliveryProcessTree' | Select-Object -First 1).Extent.Text
                ($functions | Where-Object Name -eq 'Start-DeliveryProcess' | Select-Object -First 1).Extent.Text
                ($functions | Where-Object Name -eq 'Close-DeliveryProcessJob' | Select-Object -First 1).Extent.Text
                ($functions | Where-Object Name -eq 'ConvertTo-DeliveryNativeArgument' | Select-Object -First 1).Extent.Text
                ($functions | Where-Object Name -eq 'Invoke-ComponentPublicationFinalizer' | Select-Object -First 1).Extent.Text
                "`$script:Root = '$escapedRoot'"
                "`$script:Remote = 'origin'"
                "`$script:ComponentFinalizerScript = '$escapedFinalizer'"
                '$RequireRelease = $false'
                "Invoke-ComponentPublicationFinalizer -CandidateRoot '$escapedRoot' -CandidateCommit 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'"
            ) -join [Environment]::NewLine
            $wrapperPath = Join-Path $tempRoot 'finalizer-wrapper.ps1'
            [IO.File]::WriteAllText($wrapperPath, ($runspaceBody + [Environment]::NewLine), [Text.UTF8Encoding]::new($true))
            $wrapperStdout = Join-Path $tempRoot 'wrapper.stdout.log'; $wrapperStderr = Join-Path $tempRoot 'wrapper.stderr.log'
            $wrapper = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $wrapperPath + '"')) -WindowStyle Hidden -RedirectStandardOutput $wrapperStdout -RedirectStandardError $wrapperStderr -PassThru
            $null = $wrapper.Handle

            $finalizerPidPath = Join-Path $tempRoot 'finalizer.pid'; $childPidPath = Join-Path $tempRoot 'finalizer-child.pid'
            $readyDeadline = [DateTime]::UtcNow.AddSeconds(15)
            while ([DateTime]::UtcNow -lt $readyDeadline -and (-not (Test-Path -LiteralPath $finalizerPidPath) -or -not (Test-Path -LiteralPath $childPidPath))) { Start-Sleep -Milliseconds 100 }
            Test-Path -LiteralPath $finalizerPidPath | Should -BeTrue
            Test-Path -LiteralPath $childPidPath | Should -BeTrue
            $finalizerPid = [int](Get-Content -LiteralPath $finalizerPidPath -Raw -Encoding UTF8)
            $childPid = [int](Get-Content -LiteralPath $childPidPath -Raw -Encoding UTF8)
            (Get-Process -Id $finalizerPid -ErrorAction Stop).HasExited | Should -BeFalse
            (Get-Process -Id $childPid -ErrorAction Stop).HasExited | Should -BeFalse

            Stop-Process -Id $wrapper.Id -Force -ErrorAction Stop
            [void]$wrapper.WaitForExit(15000)
            $exitDeadline = [DateTime]::UtcNow.AddSeconds(15)
            do {
                $finalizerAlive = $null -ne (Get-Process -Id $finalizerPid -ErrorAction SilentlyContinue)
                $childAlive = $null -ne (Get-Process -Id $childPid -ErrorAction SilentlyContinue)
                if (-not $finalizerAlive -and -not $childAlive) { break }
                Start-Sleep -Milliseconds 100
            } while ([DateTime]::UtcNow -lt $exitDeadline)
            $finalizerAlive | Should -BeFalse
            $childAlive | Should -BeFalse
        } finally {
            if ($wrapper -and -not $wrapper.HasExited) { Stop-Process -Id $wrapper.Id -Force -ErrorAction SilentlyContinue }
            foreach ($processId in @($finalizerPid, $childPid)) { if ($processId -gt 0) { Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue } }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
