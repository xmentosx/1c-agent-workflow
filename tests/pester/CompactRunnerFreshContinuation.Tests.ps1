Describe 'fresh helper compact native wait' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        . (Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
        . (Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1')
        $freshSourceHelper = if ($env:ITL_TEST_FRESH_BASELINE_ROOT) { Join-Path $env:ITL_TEST_FRESH_BASELINE_ROOT '.agents/skills/1c-workflow/scripts/agent-1c.ps1' } else { $context.HelperPath }
        $defaultFreshReceiptsRoot = Join-Path $context.RepoRoot ('build/test-results/local/fresh-continuation/' + [guid]::NewGuid().ToString('N'))
        function Save-FreshCompactFixtureEvidence {
            param([Collections.IDictionary]$Fixture, [object]$Failure = $null)
            if (-not $Fixture.receiptRoot) {
                $base = if ($env:ITL_TEST_FRESH_RECEIPTS_ROOT) { $env:ITL_TEST_FRESH_RECEIPTS_ROOT } else { $defaultFreshReceiptsRoot }
                $Fixture.receiptRoot = [IO.Path]::GetFullPath((Join-Path $base (Split-Path -Leaf $Fixture.root)))
            }
            $destination = $Fixture.receiptRoot
            New-Item -ItemType Directory -Path $destination -Force | Out-Null
            $utf8 = [Text.UTF8Encoding]::new($false)
            [IO.File]::WriteAllText((Join-Path $destination 'process-result.json'), ($Fixture.result | ConvertTo-Json -Depth 6), $utf8)
            if ($null -ne $Fixture.result) {
                [IO.File]::WriteAllText((Join-Path $destination 'stdout.txt'), [string]$Fixture.result.stdout, $utf8)
                [IO.File]::WriteAllText((Join-Path $destination 'stderr.txt'), [string]$Fixture.result.stderr, $utf8)
            }
            $runs = Join-Path $Fixture.root '.agent-1c/runs'
            if (Test-Path -LiteralPath $runs) { Copy-Item -LiteralPath $runs -Destination $destination -Recurse -Force -ErrorAction Stop }
            $copies = @{
                'lifecycle.json' = Join-Path $Fixture.root '.agent-1c/locks/lifecycle-operation.json'
                'native-stderr.txt' = Join-Path $Fixture.root 'native-stderr.txt'
                'parent.ps1' = Join-Path $Fixture.root '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
                'child.ps1' = Join-Path $Fixture.root 'child.ps1'
                'ContinuationStatusSnapshot.TestSupport.ps1' = Join-Path $Fixture.root 'ContinuationStatusSnapshot.TestSupport.ps1'
            }
            if ($null -ne $Fixture.summary) {
                foreach ($entry in @{ 'status.json'='statusPath'; 'console.log'='logPath' }.GetEnumerator()) {
                    $property = $Fixture.summary.PSObject.Properties[$entry.Value]
                    if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) { $copies[$entry.Key] = [string]$property.Value }
                }
            }
            foreach ($name in $copies.Keys) {
                if (Test-Path -LiteralPath $copies[$name] -PathType Leaf) {
                    Copy-Item -LiteralPath $copies[$name] -Destination (Join-Path $destination $name) -Force -ErrorAction Stop
                }
            }
            $sources = @(foreach ($path in @($Fixture.sourceHelper, (Join-Path $Fixture.sourceDirectory 'lib/agent-1c.core.ps1'),
                (Join-Path $Fixture.sourceDirectory 'lib/agent-1c.lifecycle.ps1'), (Join-Path $Fixture.sourceDirectory 'lib/agent-1c.vanessa.ps1'),
                (Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/run-itl-command.ps1'),
                (Join-Path $context.RepoRoot 'tests/pester/CompactRunnerFreshContinuation.Tests.ps1'))) {
                [ordered]@{path=$path; sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()}
            })
            $metadata = [ordered]@{schemaVersion=1; scenario=$Fixture.scenario; fixtureRoot=$Fixture.root; arguments=$Fixture.arguments
                runtime=[string]$PSVersionTable.PSVersion; sources=$sources
                failure=$(if ($null -ne $Failure) { [ordered]@{message=$Failure.Exception.Message; id=$Failure.FullyQualifiedErrorId; stack=$Failure.ScriptStackTrace} } else { $null })}
            [IO.File]::WriteAllText((Join-Path $destination 'scenario.json'), ($metadata | ConvertTo-Json -Depth 8), $utf8)
            $assets = @(Get-ChildItem -LiteralPath $destination -File -Recurse | Where-Object Name -ne 'manifest.json' | ForEach-Object {
                [ordered]@{path=$_.FullName.Substring($destination.TrimEnd('\').Length+1).Replace('\','/'); sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()}
            })
            [IO.File]::WriteAllText((Join-Path $destination 'manifest.json'), ($assets | ConvertTo-Json -Depth 4), $utf8)
        }
        function Get-FreshCompactFixtureDiagnostic {
            param([Collections.IDictionary]$Fixture)
            $status = $Fixture.status | Select-Object status,exitCode,stage,errorMessage | ConvertTo-Json -Compress
            $lifecycle = $Fixture.lifecycle | Select-Object status,exitCode,errorMessage | ConvertTo-Json -Compress
            $details = "evidence=$($Fixture.receiptRoot); status=$status; lifecycle=$lifecycle; stderr=$($Fixture.result.stderr); stdout=$($Fixture.result.stdout)"
            if ($details.Length -gt 8000) { $details = $details.Substring(0,8000) + ' [full output in evidence]' }
            return $details
        }
        function Invoke-FreshCompactFixture {
            param([string]$Mode = 'success', [int]$SilentSeconds = 4, [switch]$DefaultStale, [int]$OperationSeconds = 45, [switch]$LegacyNested, [int]$ParentSeconds = 0, [switch]$ParentFails)
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl fresh ожидание с пробелом ' + [guid]::NewGuid().ToString('N'))
            $fixtureEvidence = @{root=$root;receiptRoot='';result=$null;summary=$null;status=$null;lifecycle=$null;arguments=@()
                sourceHelper=$freshSourceHelper;sourceDirectory=(Split-Path -Parent $freshSourceHelper)
                scenario=@{mode=$Mode;silentSeconds=$SilentSeconds;operationSeconds=$OperationSeconds;defaultStale=[bool]$DefaultStale;legacyNested=[bool]$LegacyNested}}
            $oldEnvironment = @{}
            foreach ($name in @('ITL_RUNNER_STATUS_STALE_WARNING_SECONDS','ITL_RUNNER_STATUS_STALE_TIMEOUT_SECONDS','ITL_RUNNER_OPERATION_TIMEOUT_SECONDS')) { $oldEnvironment[$name] = [Environment]::GetEnvironmentVariable($name,'Process') }
            try {
                $scripts = Join-Path $root '.agents/skills/1c-workflow/scripts'
                New-Item -ItemType Directory -Path (Join-Path $scripts 'lib') -Force | Out-Null
                Copy-Item -LiteralPath (Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/run-itl-command.ps1') -Destination (Join-Path $scripts 'run-itl-command.ps1')
                Copy-Item -LiteralPath (Join-Path $context.RepoRoot '.agents/skills/1c-workflow/scripts/lib/itl-runner-timeout.ps1') -Destination (Join-Path $scripts 'lib/itl-runner-timeout.ps1')
                [IO.File]::WriteAllText((Join-Path $root '.gitignore'),'.agent-1c/' + "`n",[Text.Encoding]::ASCII)
                & git -C $root init *> $null
                & git -C $root config user.email 'fixture@example.com'
                & git -C $root config user.name 'Fixture'
                & git -C $root add .gitignore
                & git -C $root commit -m fixture *> $null
                & git -C $root branch -M master
                $parent = @'
param([string]$ProjectRoot,[string]$RunStatusPath,[string]$RunLogPath,[string]$Action,[string]$FixtureSource,[string]$Mode,[int]$SilentSeconds,[string]$RoundTrip,[switch]$ShortHeartbeat,[string]$LegacyFunctionPath)
$fixture = @{root=$ProjectRoot;status=$RunStatusPath;log=$RunLogPath;action=$Action;source=$FixtureSource;mode=$Mode;seconds=$SilentSeconds;roundTrip=$RoundTrip;short=$ShortHeartbeat;legacy=$LegacyFunctionPath}
. $FixtureSource -ProjectRoot $ProjectRoot -Action help -AgentTarget kilocode *> $null
$Action=$fixture.action; $RunStatusPath=$fixture.status; $RunLogPath=$fixture.log
$script:RunStartedAt=Get-Date
if ($fixture.short) {
    $script:FixtureMonitorFactory=${function:New-NativeWaitRunStatusMonitor}
    function New-NativeWaitRunStatusMonitor { param([string[]]$LogPaths=@()) & $script:FixtureMonitorFactory -LogPaths $LogPaths -HeartbeatSeconds 1 }
}
$script:Agent1cReexecArguments=@('-Action',$Action,'-ProjectRoot',$fixture.root,'-RunStatusPath',$RunStatusPath,'-RunLogPath',$RunLogPath,'-FixtureSource',$fixture.source,'-Mode',$fixture.mode,'-SilentSeconds',[string]$fixture.seconds,'-RoundTrip',$fixture.roundTrip,'-OriginalStatusPath',$RunStatusPath)
if($fixture.legacy){$script:Agent1cReexecArguments+=@('-LegacyFunctionPath',$fixture.legacy)}
Enter-Agent1cLifecycleOperation -RequestedAction $Action
$originalErrorWriter=[Console]::Error
$fixtureErrorStream=[IO.FileStream]::new((Join-Path $fixture.root 'native-stderr.txt'),[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
$fixtureErrorWriter=[IO.StreamWriter]::new($fixtureErrorStream,[Text.UTF8Encoding]::new($false)); $fixtureErrorWriter.AutoFlush=$true
[Console]::SetError($fixtureErrorWriter)
try {
    if($fixture.mode -eq 'post-copy-parent') {
        # The real post-copy owner and fresh-process relay; only the snapshot
        # store and the duration of the worktree checks are fixtures.
        $script:Agent1cScriptPath=Join-Path $fixture.root 'child.ps1'
        $script:pendingReads=0
        $snapshot=@{root='itl-workflow-update-rollback-fixture'}
        function Get-WorkflowUpdatePendingSnapshot { if($script:pendingReads++){return $null}; @{snapshot=$snapshot;receipt=[pscustomobject]@{phase='master-committed'}} }
        function Get-WorkflowDependencyWireFormat { @{mode='fresh'} }
        function Get-WorkflowUpdateCompletedSnapshot { @{receipt=[pscustomobject]@{phase='post-copy-complete';sourceCommit='exact-source';sourceRoot='exact-root'}} }
        function Assert-WorkflowDevelopmentBranchRolloutComplete {
            Start-Sleep -Seconds ([int][IO.File]::ReadAllText((Join-Path $fixture.root 'parent-seconds.txt')))
            Copy-Item -LiteralPath $fixture.status -Destination (Join-Path $fixture.root 'parent-work-status.json')
            Copy-Item -LiteralPath $script:LifecycleOperationStatePath -Destination (Join-Path $fixture.root 'parent-work-lifecycle.json')
            Write-Utf8Text -Path (Join-Path $fixture.root 'parent-work-heartbeat.txt') -Value ([string](Test-Path -LiteralPath ($fixture.status+'.heartbeat')))
            if(Test-Path -LiteralPath (Join-Path $fixture.root 'parent-fails.txt')){throw 'WORKFLOW_UPDATE_CLIENTS_INCOMPLETE: проверяемый отказ родителя'}
        }
        Complete-WorkflowUpdatePostCopyFromSnapshot -Snapshot $snapshot -Source @{commit='exact-source';root='exact-root'}
        Complete-Agent1cLifecycleOperation -Status succeeded -ExitCode 0
        Write-RunStatus -Status succeeded -ExitCode 0
        exit 0
    }
    $result=Invoke-Agent1cFreshProcess -ScriptPath (Join-Path $fixture.root 'child.ps1') -ReturnExitStatus -TraceTerminalWait
    # The real post-copy parent wraps a failed child like this.
    if($fixture.mode -eq 'catalog-blocker' -and $result.exitCode -ne 0){throw "WORKFLOW_UPDATE_POST_COPY_INCOMPLETE: fixture snapshot preserved. $(Import-Agent1cFreshProcessFailure -Result $result -Operation 'Fresh workflow post-copy process')"}
    if($fixture.mode -eq 'nested-report' -and $result.exitCode -eq 0){
        # The real post-copy parent continues and writes its own terminal.
        Complete-Agent1cLifecycleOperation -Status succeeded -ExitCode 0
        Write-RunStatus -Status succeeded -ExitCode 0
    }
    exit $result.exitCode
} catch {
    $message=$_.Exception.Message
    Complete-Agent1cLifecycleOperation -Status failed -ExitCode 1 -ErrorMessage $message
    Set-RunFailureContext -Category runner
    Write-RunStatus -Status failed -ExitCode 1 -ErrorMessage $message
    [Console]::Error.WriteLine($message)
    exit 1
} finally { [Console]::SetError($originalErrorWriter); $fixtureErrorWriter.Dispose(); Exit-Agent1cLifecycleOperation }
'@
                $child = @'
param([string]$ProjectRoot,[string]$RunStatusPath,[string]$RunLogPath,[string]$Action,[string]$FixtureSource,[string]$Mode,[int]$SilentSeconds,[string]$RoundTrip,[string]$OriginalStatusPath,[string]$OperationId,[int]$OperationOwnerPid,[switch]$OperationContinuation,[string]$LegacyFunctionPath,[string]$LifecyclePhase)
$fixture=@{root=$ProjectRoot;status=$RunStatusPath;log=$RunLogPath;action=$Action;source=$FixtureSource;mode=$Mode;seconds=$SilentSeconds;roundTrip=$RoundTrip;external=$OriginalStatusPath;operation=$OperationId;owner=$OperationOwnerPid;continuation=$OperationContinuation;legacy=$LegacyFunctionPath}
. $FixtureSource -ProjectRoot $ProjectRoot -Action help -AgentTarget kilocode *> $null
$Action=$fixture.action; $RunStatusPath=$fixture.status; $RunLogPath=$fixture.log
Enter-Agent1cLifecycleOperation -RequestedAction $Action -RequestedOperationId $fixture.operation -RequestedOwnerPid $fixture.owner -Continuation:$fixture.continuation
[IO.File]::WriteAllText((Join-Path $fixture.root 'child-pid.txt'),[string]$PID,[Text.Encoding]::ASCII)
Set-RunStage -Stage 'workflow-update.branches' -Detail 'Обновление ветки без stdout'
if($fixture.mode -eq 'catalog-input') {
    . Import-ItlProductProjectSetup
    $compactInputAvailable=Test-InteractiveInputAvailable
    $compactLogPath=$RunLogPath
    try {
        $RunLogPath=Join-Path $fixture.root 'foreground/console.log'
        $foregroundInputAvailable=Test-InteractiveInputAvailable
    } finally { $RunLogPath=$compactLogPath }
    function Read-InitOptional {
        Write-Utf8Text -Path (Join-Path $fixture.root 'unexpected-catalog-prompt.txt') -Value 'The hidden helper attempted to prompt.'
        return ''
    }
    $selectionError=''
    try {Invoke-ItlProductProjectPostUpdateOffer} catch {$selectionError=$_.Exception.Message}
    $inputProof=@{selectionError=$selectionError;inputRedirected=[Console]::IsInputRedirected;compactInputAvailable=$compactInputAvailable;foregroundInputAvailable=$foregroundInputAvailable;binding=(Get-ItlProductProjectBinding);selection=(Read-ItlProductProjectSetting selection)}
    Write-Utf8Text -Path (Join-Path $fixture.root 'input-proof.json') -Value ($inputProof|ConvertTo-Json -Depth 5)
}
if($fixture.mode -eq 'catalog-blocker') {
    . Import-ItlProductProjectSetup
    try {Invoke-ItlProductProjectPostUpdateOffer} catch {
        $selectionError=$_.Exception.Message
        Complete-Agent1cLifecycleOperation -Status failed -ExitCode 1 -ErrorMessage $selectionError
        Write-RunStatus -Status failed -ExitCode 1 -ErrorMessage $selectionError
        exit 1
    }
    throw 'Unattended catalog selection did not stop.'
}
if($fixture.mode -eq 'nested') {
    [IO.File]::WriteAllText((Join-Path $fixture.root 'immediate-child-pid.txt'),[string]$PID,[Text.Encoding]::ASCII)
    . $fixture.legacy
    $script:Agent1cReexecArguments=@('-Action',$Action,'-ProjectRoot',$fixture.root,'-RunStatusPath',$RunStatusPath,'-RunLogPath',$RunLogPath,'-FixtureSource',$fixture.source,'-Mode','success','-SilentSeconds',[string]$fixture.seconds,'-RoundTrip',$fixture.roundTrip,'-OriginalStatusPath',$fixture.external)
    $nestedResult=Invoke-Agent1cFreshProcess -ScriptPath (Join-Path $fixture.root 'child.ps1') -ReturnExitStatus
    exit $nestedResult.exitCode
}
if($fixture.mode -eq 'nested-report') {
    # Intermediate helper: a workflow-update.branches helper restart.
    [IO.File]::WriteAllText((Join-Path $fixture.root 'immediate-child-pid.txt'),[string]$PID,[Text.Encoding]::ASCII)
    $script:Agent1cReexecArguments=@('-Action',$Action,'-ProjectRoot',$fixture.root,'-RunStatusPath',$RunStatusPath,'-RunLogPath',$RunLogPath,'-FixtureSource',$fixture.source,'-Mode','report','-SilentSeconds',[string]$fixture.seconds,'-RoundTrip',$fixture.roundTrip,'-OriginalStatusPath',$fixture.external)
    Invoke-Agent1cFreshProcess -ScriptPath (Join-Path $fixture.root 'child.ps1')
}
if($fixture.mode -eq 'report') {
    # The section ends with its step, before the later silent wait.
    Write-RunStepMarker 'fixture.шаг отчёта'
    try { Write-Section 'Отчёт внука' } finally { Write-RunStepMarker 'fixture.шаг отчёта' -End }
    Set-RunUserReport -Report "## Workflow обновлён`n`nОтчёт внука с пробелом и кириллицей."
    Set-RunResultArtifacts -ResultPath (Join-Path $fixture.root 'результат внука.json') -ResultManifestPath ''
}
Write-Output ('UTF8 stdout: ' + $fixture.roundTrip)
[Console]::Error.WriteLine('UTF8 stderr: Кириллица с пробелом')
if ($fixture.mode -in @('foreign','stale')) {
    $status=Read-Utf8Text -Path $RunStatusPath | ConvertFrom-Json
    $status.status='succeeded'; $status.stage='FORGED_TERMINAL'
    if ($fixture.mode -eq 'foreign') { $status.pid=$PID+999999 }
    else { $status.startedAt='2000-01-01T00:00:00Z'; $status.updatedAt='2000-01-01T00:00:00Z' }
    Write-Utf8TextAtomic -Path $RunStatusPath -Value ($status|ConvertTo-Json -Depth 10)
}
if ($fixture.mode -eq 'orphan') {
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('Start-Sleep -Seconds 90'))
    $owned=Start-Process powershell.exe -ArgumentList @('-NoProfile','-EncodedCommand',$encoded) -PassThru -WindowStyle Hidden
    [IO.File]::WriteAllText((Join-Path $fixture.root 'descendant-pid.txt'),[string]$owned.Id,[Text.Encoding]::ASCII)
}
Start-Sleep -Seconds $fixture.seconds
. (Join-Path $fixture.root 'ContinuationStatusSnapshot.TestSupport.ps1')
Copy-TestContinuationStatusSnapshot -SourcePath $fixture.external -DestinationPath (Join-Path $fixture.root 'observed-external.json')
if ($fixture.mode -eq 'streaming') {
    $log=Read-Utf8Text -Path $RunLogPath
    $errorReadStream=[IO.FileStream]::new((Join-Path $fixture.root 'native-stderr.txt'),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
    $errorReader=[IO.StreamReader]::new($errorReadStream,[Text.UTF8Encoding]::new($false))
    try{$errorLog=$errorReader.ReadToEnd()}finally{$errorReader.Dispose()}
    if ($log -notmatch [regex]::Escape('UTF8 stdout: '+$fixture.roundTrip) -or $errorLog -notmatch 'UTF8 stderr: Кириллица с пробелом') { throw 'FRESH_OUTPUT_NOT_STREAMED_BEFORE_EXIT' }
}
$script:RunStage='fixture.actual-terminal'; $script:RunStageDetail='Точный финал дочернего процесса'
if ($fixture.mode -eq 'failure') {
    Complete-Agent1cLifecycleOperation -Status failed -ExitCode 7 -ErrorMessage 'Проверяемый отказ ветки'
    Write-RunStatus -Status failed -ExitCode 7 -ErrorMessage 'Проверяемый отказ ветки'
    exit 7
}
Complete-Agent1cLifecycleOperation -Status succeeded -ExitCode 0
if ($fixture.mode -eq 'invalid-final') {
    $invalid=Read-Utf8Text -Path $RunStatusPath | ConvertFrom-Json
    $invalid.status='succeeded'; $invalid.pid=$PID+999999; $invalid.exitCode=0
    Write-Utf8TextAtomic -Path $RunStatusPath -Value ($invalid|ConvertTo-Json -Depth 10)
    exit 0
}
Write-RunStatus -Status succeeded -ExitCode 0
if ($fixture.mode -eq 'cleanup-failure') {
    Start-Sleep -Seconds 3
    Complete-Agent1cLifecycleOperation -Status failed -ExitCode 7 -ErrorMessage 'Отказ очистки после первоначального успеха'
    Write-RunStatus -Status failed -ExitCode 7 -ErrorMessage 'Отказ очистки после первоначального успеха'
    exit 7
}
if ($fixture.mode -eq 'cleanup') { Start-Sleep -Seconds 4 }
if ($fixture.mode -eq 'open-pipes') {
    # The hidden descendant keeps this child's stdout/stderr handles open after exit.
    $start = [Diagnostics.ProcessStartInfo]::new('powershell.exe', '-NoProfile -Command "Start-Sleep -Seconds 5"')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $descendant = [Diagnostics.Process]::Start($start)
    $descendant.Dispose()
}
exit 0
'@
                [IO.File]::WriteAllText((Join-Path $scripts 'agent-1c.ps1'),$parent,[Text.UTF8Encoding]::new($true))
                Copy-Item -LiteralPath (Join-Path $context.RepoRoot 'tests/pester/ContinuationStatusSnapshot.TestSupport.ps1') -Destination $root -ErrorAction Stop
                [IO.File]::WriteAllText((Join-Path $root 'child.ps1'),$child,[Text.UTF8Encoding]::new($true))
                [IO.File]::WriteAllText((Join-Path $root 'parent-seconds.txt'),[string]$ParentSeconds,[Text.Encoding]::ASCII)
                if($ParentFails){[IO.File]::WriteAllText((Join-Path $root 'parent-fails.txt'),'',[Text.Encoding]::ASCII)}
                [Environment]::SetEnvironmentVariable('ITL_RUNNER_STATUS_STALE_WARNING_SECONDS',$(if($DefaultStale){$null}else{'1'}),'Process')
                [Environment]::SetEnvironmentVariable('ITL_RUNNER_STATUS_STALE_TIMEOUT_SECONDS',$(if($DefaultStale){$null}else{'2'}),'Process')
                [Environment]::SetEnvironmentVariable('ITL_RUNNER_OPERATION_TIMEOUT_SECONDS',[string]$OperationSeconds,'Process')
                $roundTrip=(Join-Path $root 'параметр с пробелом')+'\'
                $fixtureSource=if($Mode -in @('catalog-input','catalog-blocker')){$context.HelperPath}else{$freshSourceHelper}
                $fixtureEvidence.sourceHelper=$fixtureSource
                $fixtureEvidence.sourceDirectory=Split-Path -Parent $fixtureSource
                $invokeArgs=@('--','-Action','update-workflow','-FixtureSource',$fixtureSource,'-Mode',$Mode,'-SilentSeconds',[string]$SilentSeconds,'-RoundTrip',$roundTrip)
                if($LegacyNested) {
                    $legacyText=@(& git -C $context.RepoRoot show 'c6c829b61c8d31a9f52d7a64ed762c5b5b93b2d7:.agents/skills/1c-workflow/scripts/lib/agent-1c.lifecycle.ps1') -join "`n"
                    if($LASTEXITCODE -ne 0){throw 'Canonical c6 legacy function source unavailable'}
                    $legacyTokens=$null;$legacyErrors=$null
                    $legacyAst=[Management.Automation.Language.Parser]::ParseInput($legacyText,[ref]$legacyTokens,[ref]$legacyErrors)
                    $legacyFunction=$legacyAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Agent1cFreshProcess'},$true)
                    if(@($legacyErrors).Count -or $null -eq $legacyFunction){throw 'Canonical c6 legacy function parse failed'}
                    $legacyPath=Join-Path $root 'legacy c6 fresh function.ps1'
                    [IO.File]::WriteAllText($legacyPath,$legacyFunction.Extent.Text,[Text.UTF8Encoding]::new($true))
                    # The real stopped stand argv has no trailing separator.
                    # Keep the independent original trailing-separator cases.
                    $roundTrip=$roundTrip.TrimEnd('\')
                    $invokeArgs=@('--','-Action','update-workflow','-FixtureSource',$freshSourceHelper,'-Mode','nested','-SilentSeconds',[string]$SilentSeconds,'-RoundTrip',$roundTrip,'-LegacyFunctionPath',$legacyPath)
                }
                if(-not $DefaultStale){$invokeArgs+='-ShortHeartbeat'}
                $fixtureEvidence.arguments=@($invokeArgs)
                Push-Location $root
                try {
                    $timer=[Diagnostics.Stopwatch]::StartNew()
                    $native=Invoke-ItlNativeProcessCapture -FilePath 'powershell.exe' -Arguments (@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $scripts 'run-itl-command.ps1'))+$invokeArgs) -WorkingDirectory $root -TimeoutSeconds ($OperationSeconds+15)
                    $result=@{exitCode=$native.exitCode;stdout=$native.stdout;stderr=$native.stderr;combinedText=($native.stdout+"`n"+$native.stderr)}
                    $fixtureEvidence.result=$result
                    $timer.Stop()
                } finally { Pop-Location }
                $summary=($result.stdout -join "`n") | ConvertFrom-Json
                $fixtureEvidence.summary=$summary
                $status=Get-Content -LiteralPath $summary.statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $fixtureEvidence.status=$status
                $lifecycle=Get-Content -LiteralPath (Join-Path $root '.agent-1c/locks/lifecycle-operation.json') -Raw -Encoding UTF8 | ConvertFrom-Json
                $fixtureEvidence.lifecycle=$lifecycle
                $fixtureEvidence.elapsed=$timer.Elapsed.TotalSeconds
                $fixtureEvidence.roundTrip=$roundTrip
                # Snapshot before returning to assertions: every finally cleanup
                # can then remove its fixture without destroying the cause.
                Save-FreshCompactFixtureEvidence -Fixture $fixtureEvidence
                return $fixtureEvidence
            } catch {
                $failure=$_
                $failure.Exception.Data['fixtureRoot']=$root
                try {
                    Save-FreshCompactFixtureEvidence -Fixture $fixtureEvidence -Failure $failure
                    $failure.Exception.Data['evidenceRoot']=$fixtureEvidence.receiptRoot
                    if(Test-Path -LiteralPath $root){Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Stop}
                } catch {
                    # Failed evidence capture must retain the original fixture
                    # and must not replace the original process/parse failure.
                    $failure.Exception.Data['fixtureRoot']=$root
                    $failure.Exception.Data['evidenceError']=$_.Exception.Message
                }
                throw $failure
            }
            finally { foreach($name in $oldEnvironment.Keys){[Environment]::SetEnvironmentVariable($name,$oldEnvironment[$name],'Process')} }
        }
        function Remove-FreshCompactFixture { param($Fixture) Remove-Item -LiteralPath $Fixture.root -Recurse -Force }
    }

    It 'requires a project without prompting in an attached hidden console across the original fresh-process boundary' {
        # Prompting is the subject here; the short stale threshold has its own cases below.
        $fixture=Invoke-FreshCompactFixture -Mode catalog-input -SilentSeconds 1 -DefaultStale
        try {
            $fixture.result.exitCode | Should -Be 0 -Because $fixture.result.combinedText
            $fixture.status.status | Should -Be succeeded
            $proof=Get-Content -LiteralPath (Join-Path $fixture.root 'input-proof.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $proof.inputRedirected|Should -BeFalse
            $proof.compactInputAvailable|Should -BeFalse
            $proof.selectionError|Should -Match '^CATALOG_PROJECT_REQUIRED:'
            $proof.foregroundInputAvailable|Should -BeTrue
            $proof.binding|Should -BeNullOrEmpty
            $proof.selection|Should -BeNullOrEmpty
            Test-Path -LiteralPath (Join-Path $fixture.root 'unexpected-catalog-prompt.txt')|Should -BeFalse
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'returns the unattended project choice from a failed fresh child as a user decision in the compact summary' {
        $fixture=Invoke-FreshCompactFixture -Mode catalog-blocker -SilentSeconds 1 -DefaultStale
        try {
            $fixture.result.exitCode | Should -Not -Be 0 -Because $fixture.result.combinedText
            $fixture.summary.status | Should -Be failed
            $fixture.summary.error | Should -Match 'Child error: CATALOG_PROJECT_REQUIRED:'
            $fixture.summary.blockerClassification | Should -BeExactly 'catalog-project-selection'
            $fixture.summary.blockerRequiresUserDecision | Should -BeTrue
            $fixture.summary.requiredAction | Should -Match ([regex]::Escape('-CatalogProjectId <id>'))
            $fixture.summary.nextAction | Should -Match '^catalog-project-selection:'
            $fixture.summary.blockerAction.parameter | Should -BeExactly '-CatalogProjectId'
            $fixture.status.blockerClassification | Should -BeExactly 'catalog-project-selection'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'keeps the original compact parent fresh while its silent continuation exceeds the configured stale threshold' {
        $fixture=Invoke-FreshCompactFixture
        try {
            $fixture.result.exitCode | Should -Be 0 -Because $fixture.result.combinedText
            $fixture.status.status | Should -Be 'succeeded'
            $fixture.status.stage | Should -Be 'fixture.actual-terminal'
            $fixture.status.pid | Should -Be $fixture.lifecycle.pid
            $fixture.status.pid | Should -Not -Be ([int](Get-Content -LiteralPath (Join-Path $fixture.root 'child-pid.txt')))
            $fixture.lifecycle.status | Should -Be 'succeeded'
            (Get-Content -LiteralPath $fixture.summary.logPath -Raw -Encoding UTF8) | Should -Match ([regex]::Escape('UTF8 stdout: '+$fixture.roundTrip))
            (Get-Content -LiteralPath (Join-Path $fixture.root 'native-stderr.txt') -Raw -Encoding UTF8) | Should -Match 'UTF8 stderr: Кириллица с пробелом'
            $fixture.result.combinedText | Should -Not -Match 'RUNNER_STATUS_STALE'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'preserves a native nonzero continuation result and exact terminal failure fields' {
        $fixture=Invoke-FreshCompactFixture -Mode failure
        try {
            $fixture.result.exitCode | Should -Be 7 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
            $fixture.status.status | Should -Be 'failed'
            $fixture.status.exitCode | Should -Be 7
            $fixture.status.errorMessage | Should -Be 'Проверяемый отказ ветки'
            $fixture.status.stage | Should -Be 'fixture.actual-terminal'
            $fixture.lifecycle.exitCode | Should -Be 7
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'retains original process and child evidence after a controlled assertion failure and cleanup without opt-in' {
        $previousReceiptsRoot = $env:ITL_TEST_FRESH_RECEIPTS_ROOT
        $assertionFailure = $null
        $fixture = $null
        try {
            $env:ITL_TEST_FRESH_RECEIPTS_ROOT = $null
            $fixture = Invoke-FreshCompactFixture -Mode failure
            $fixture.receiptRoot.StartsWith($defaultFreshReceiptsRoot, [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
            $expected = @{}
            foreach ($relative in @('status.json','console.log')) {
                $path = if ($relative -eq 'status.json') { $fixture.summary.statusPath } else { $fixture.summary.logPath }
                $expected[$relative] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            }
            $expected['lifecycle.json'] = (Get-FileHash -LiteralPath (Join-Path $fixture.root '.agent-1c/locks/lifecycle-operation.json') -Algorithm SHA256).Hash
            $originalRuns = Join-Path $fixture.root '.agent-1c/runs'
            $privateStatuses = @(Get-ChildItem -LiteralPath $originalRuns -Recurse -File -Filter 'status.json.fresh-*.json')
            $privateStatuses.Count | Should -BeGreaterThan 0
            foreach ($file in $privateStatuses) {
                $relative = 'runs/' + $file.FullName.Substring($originalRuns.Length+1).Replace('\','/')
                $expected[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
            }
            try {
                # The original Mode=failure still returns 7. Deliberately fail
                # a separate assertion, then exercise the ordinary finally.
                $fixture.result.exitCode | Should -Be 0 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
            } catch { $assertionFailure = $_ }
            finally { Remove-FreshCompactFixture $fixture }

            $assertionFailure | Should -Not -BeNullOrEmpty
            $assertionFailure.Exception.Message | Should -Match '(?s)Expected 0.*got 7'
            $assertionFailure.Exception.Message | Should -Match ([regex]::Escape($fixture.receiptRoot))
            $assertionFailure.Exception.Message | Should -Match 'Проверяемый отказ ветки'
            Test-Path -LiteralPath $fixture.root | Should -BeFalse
            foreach ($relative in $expected.Keys) {
                (Get-FileHash -LiteralPath (Join-Path $fixture.receiptRoot $relative) -Algorithm SHA256).Hash | Should -BeExactly $expected[$relative]
            }
            $saved = Get-Content -LiteralPath (Join-Path $fixture.receiptRoot 'process-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $saved.exitCode | Should -Be 7
            $saved.stdout | Should -BeExactly $fixture.result.stdout
            $saved.stderr | Should -BeExactly $fixture.result.stderr
            [IO.File]::ReadAllText((Join-Path $fixture.receiptRoot 'stdout.txt')) | Should -BeExactly $fixture.result.stdout
            [IO.File]::ReadAllText((Join-Path $fixture.receiptRoot 'stderr.txt')) | Should -BeExactly $fixture.result.stderr
            $scenario = Get-Content -LiteralPath (Join-Path $fixture.receiptRoot 'scenario.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $scenario.scenario.mode | Should -BeExactly 'failure'
            $sourceIdentity=@($scenario.sources | Where-Object path -CEQ $fixture.sourceHelper)
            $sourceIdentity | Should -HaveCount 1
            $sourceIdentity[0].sha256 | Should -BeExactly (Get-FileHash -LiteralPath $fixture.sourceHelper -Algorithm SHA256).Hash.ToLowerInvariant()
            foreach ($asset in (Get-Content -LiteralPath (Join-Path $fixture.receiptRoot 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json)) {
                (Get-FileHash -LiteralPath (Join-Path $fixture.receiptRoot $asset.path) -Algorithm SHA256).Hash.ToLowerInvariant() | Should -BeExactly $asset.sha256
            }
            [IO.File]::ReadAllText((Join-Path $fixture.receiptRoot 'native-stderr.txt')) | Should -Match 'UTF8 stderr: Кириллица с пробелом'
        } finally {
            $env:ITL_TEST_FRESH_RECEIPTS_ROOT = $previousReceiptsRoot
            if ($null -ne $fixture -and (Test-Path -LiteralPath $fixture.root)) { Remove-FreshCompactFixture $fixture }
        }
    }

    It 'retains the original response and failure when compact output is <Defect> before assertions' -ForEach @(
        @{Defect='malformed JSON'; Response='not JSON: исходный отказ'},
        @{Defect='missing runner paths'; Response='{"unexpected":"нет путей статуса"}'}
    ) {
        $previousReceiptsRoot=$env:ITL_TEST_FRESH_RECEIPTS_ROOT
        try {
            $env:ITL_TEST_FRESH_RECEIPTS_ROOT=$null
            Mock Invoke-ItlNativeProcessCapture { [pscustomobject]@{exitCode=1;stdout=$Response;stderr='исходный stderr'} }
            $failure=try {Invoke-FreshCompactFixture -Mode failure; $null} catch {$_}
            $failure | Should -Not -BeNullOrEmpty
            $receiptRoot=[string]$failure.Exception.Data['evidenceRoot']
            $receiptRoot.StartsWith($defaultFreshReceiptsRoot,[StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
            Test-Path -LiteralPath ([string]$failure.Exception.Data['fixtureRoot']) | Should -BeFalse
            $saved=Get-Content -LiteralPath (Join-Path $receiptRoot 'process-result.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $saved.exitCode | Should -Be 1
            $saved.stdout | Should -BeExactly $Response
            $saved.stderr | Should -BeExactly 'исходный stderr'
            $scenario=Get-Content -LiteralPath (Join-Path $receiptRoot 'scenario.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $scenario.failure.message | Should -BeExactly $failure.Exception.Message
            $scenario.failure.id | Should -BeExactly $failure.FullyQualifiedErrorId
            Test-Path -LiteralPath (Join-Path $receiptRoot 'parent.ps1') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $receiptRoot 'child.ps1') | Should -BeTrue
        } finally { $env:ITL_TEST_FRESH_RECEIPTS_ROOT=$previousReceiptsRoot }
    }

    It 'forwards terminal before child cleanup without replacing it with running' {
        $fixture=Invoke-FreshCompactFixture -Mode cleanup
        try {
            $fixture.result.exitCode | Should -Be 0
            $fixture.status.status | Should -Be 'succeeded'
            $fixture.status.stage | Should -Be 'fixture.actual-terminal'
            $fixture.result.combinedText | Should -Not -Match 'RUNNER_STATUS_STALE'
            $log = Get-Content -LiteralPath $fixture.summary.logPath -Encoding UTF8
            @($log -match 'terminal wait: pid=\d+ childExited=False .*elapsedMs=\d+').Count | Should -Be 1
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'distinguishes an exited post-copy child from its inherited output pipes' {
        $fixture = Invoke-FreshCompactFixture -Mode open-pipes -SilentSeconds 0 -DefaultStale
        try {
            $fixture.result.exitCode | Should -Be 0 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
            $fixture.status.status | Should -Be 'succeeded'
            $log = Get-Content -LiteralPath $fixture.summary.logPath -Encoding UTF8
            $childPid = Get-Content -LiteralPath (Join-Path $fixture.root 'child-pid.txt')
            @($log -match "terminal wait: pid=$childPid childExited=True stdoutEof=False stderrEof=False").Count | Should -Be 1
            @($log -match "terminal wait: pid=$childPid childExited=True stdoutEof=True stderrEof=True").Count | Should -Be 1
            $fixture.result.combinedText | Should -Not -Match 'post-copy terminal wait'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'preserves a later cleanup failure after the child first publishes success' {
        $fixture=Invoke-FreshCompactFixture -Mode cleanup-failure -DefaultStale
        try {
            $fixture.result.exitCode | Should -Be 7
            $fixture.status.status | Should -Be 'failed'
            $fixture.status.exitCode | Should -Be 7
            $fixture.status.errorMessage | Should -Be 'Отказ очистки после первоначального успеха'
            $fixture.lifecycle.status | Should -Be 'failed'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'keeps the update running while the post-copy parent still verifies it and then <Outcome>' -ForEach @(@{Outcome='succeeds';Fails=$false},@{Outcome='reports its failure';Fails=$true}) {
        # PM5 2026-12-02..21: the child's success was published as the terminal
        # status of a parent that went on verifying fifteen worktrees, so the
        # runner stopped a finished update sixty seconds later.
        $fixture=Invoke-FreshCompactFixture -Mode post-copy-parent -SilentSeconds 1 -DefaultStale -ParentSeconds 3 -ParentFails:$Fails
        try {
            $during=Get-Content -LiteralPath (Join-Path $fixture.root 'parent-work-status.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $during.status | Should -Be running
            $during.stage | Should -Be 'workflow-update.finalize'
            $during.pid | Should -Be $fixture.lifecycle.pid
            (Get-Content -LiteralPath (Join-Path $fixture.root 'parent-work-lifecycle.json') -Raw -Encoding UTF8|ConvertFrom-Json).status | Should -Be running
            [IO.File]::ReadAllText((Join-Path $fixture.root 'parent-work-heartbeat.txt')).Trim() | Should -Be True
            $fixture.lifecycle.continuationPid | Should -Be $fixture.lifecycle.pid
            if($Fails) {
                $fixture.result.exitCode | Should -Be 1
                $fixture.summary.status | Should -Be failed
                $fixture.summary.error | Should -Match '^WORKFLOW_UPDATE_CLIENTS_INCOMPLETE: проверяемый отказ родителя'
                $fixture.lifecycle.status | Should -Be failed
            } else {
                $fixture.result.exitCode | Should -Be 0 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
                $fixture.summary.status | Should -Be succeeded
                $fixture.summary.stage | Should -Be 'workflow-update.complete'
                $fixture.lifecycle.status | Should -Be succeeded
            }
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'does not report success when the signed continuation has no valid terminal observation' {
        $fixture=Invoke-FreshCompactFixture -Mode invalid-final
        try {
            $fixture.result.exitCode | Should -Be 1
            $fixture.status.status | Should -Be 'failed'
            $fixture.status.errorMessage | Should -Match 'did not write valid terminal run status'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'preserves a nested c6 legacy continuation terminal from its actual grandchild writer' {
        $fixture=Invoke-FreshCompactFixture -LegacyNested
        try {
            $fixture.result.exitCode | Should -Be 0 -Because $fixture.result.combinedText
            $fixture.status.status | Should -Be 'succeeded'
            $fixture.status.stage | Should -Be 'fixture.actual-terminal'
            $grandchildPid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'child-pid.txt'))
            $immediatePid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'immediate-child-pid.txt'))
            $fixture.lifecycle.continuationPid | Should -Be $grandchildPid
            $grandchildPid | Should -Not -Be $immediatePid
            $fixture.status.pid | Should -Be $fixture.lifecycle.pid
            $fixture.status.pid | Should -Not -Be $grandchildPid
            (Get-Content -LiteralPath $fixture.summary.logPath -Raw -Encoding UTF8) | Should -Match ([regex]::Escape('UTF8 stdout: '+$fixture.roundTrip))
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'keeps the grandchild report, final stage and terminal liveness after a nested reexec under a continuing parent' {
        $fixture=Invoke-FreshCompactFixture -Mode nested-report -SilentSeconds 2
        try {
            $fixture.result.exitCode | Should -Be 0 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
            $grandchildPid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'child-pid.txt'))
            $immediatePid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'immediate-child-pid.txt'))
            $grandchildPid | Should -Not -Be $immediatePid
            $expectedResult=Join-Path $fixture.root 'результат внука.json'
            foreach ($observed in @($fixture.status, $fixture.summary)) {
                $observed.status | Should -Be 'succeeded'
                $observed.stage | Should -Be 'fixture.actual-terminal'
                $observed.stageDetail | Should -Be 'Точный финал дочернего процесса'
                $observed.liveness | Should -Not -Match '^running'
                $observed.resultPath | Should -Be $expectedResult
            }
            $fixture.status.userReport | Should -Match '^## Workflow обновлён'
            if ($fixture.summary.PSObject.Properties['userReportOmitted'] -and $fixture.summary.userReportOmitted) {
                (Get-Content -LiteralPath $fixture.summary.userReportPath -Raw -Encoding UTF8) | Should -Match '## Workflow обновлён'
            } else {
                $fixture.summary.userReport | Should -Match '^## Workflow обновлён'
            }
            $fixture.status.pid | Should -Be $fixture.lifecycle.pid
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'timestamps every compact run-log record and appends nested stage and section durations without changing stdout' {
        $fixture=Invoke-FreshCompactFixture -Mode nested-report -SilentSeconds 2
        try {
            $fixture.result.exitCode | Should -Be 0 -Because (Get-FreshCompactFixtureDiagnostic -Fixture $fixture)
            $lines=@([IO.File]::ReadAllLines($fixture.summary.logPath,[Text.UTF8Encoding]::new($false)))
            $lines.Count | Should -BeGreaterThan 5
            foreach ($line in $lines) { $line | Should -Match '^\d{2}:\d{2}:\d{2}\.\d{3} ' }
            # Stages of the parent, the intermediate and the grandchild reach the one writer.
            @($lines | Where-Object { $_ -cmatch '^\S+ ITL stage: workflow-update\.branches$' }).Count | Should -Be 2
            @($lines | Where-Object { $_ -cmatch '^\S+ ITL stage: reexec$' }).Count | Should -Be 2
            $tableStart=[Array]::FindIndex($lines,[Predicate[string]]{ param($l) $l -cmatch '^\S+ ITL run timings \(kind, duration, count, name\):$' })
            $tableStart | Should -BeGreaterThan 0
            $table=@($lines[($tableStart+1)..($lines.Count-1)])
            $duration='\d{2}:\d{2}:\d{2}\.\d{3}'
            @($table | Where-Object { $_ -cmatch "^\S+   stage   $duration    2x  workflow-update\.branches$" }).Count | Should -Be 1
            @($table | Where-Object { $_ -cmatch "^\S+   stage   $duration    2x  reexec$" }).Count | Should -Be 1
            $sectionRow=@($table | Where-Object { $_ -cmatch "^\S+   section ($duration)    1x  Отчёт внука$" })
            $sectionRow.Count | Should -Be 1
            # Closed at the step end, not after the following 2 s silent wait.
            $null=$sectionRow[0] -cmatch "section ($duration)"
            [TimeSpan]::Parse($Matches[1]).TotalSeconds | Should -BeLessThan 1.5
            @($table | Where-Object { $_ -cmatch "^\S+   step    $duration    1x  fixture\.шаг отчёта$" }).Count | Should -Be 1
            $table[-1] | Should -Match "^\S+   total   $duration        run$"
            $fixture.result.stdout | Should -Not -Match 'ITL stage:|ITL step|ITL run timings|^\d{2}:\d{2}:\d{2}\.\d{3} '
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'streams UTF8 stdout and stderr before the fresh child exits' {
        $fixture=Invoke-FreshCompactFixture -Mode streaming
        try { $fixture.result.exitCode | Should -Be 0 -Because $fixture.result.combinedText }
        finally { Remove-FreshCompactFixture $fixture }
    }

    It 'rejects a <Mode> observation from the private child channel' -ForEach @(@{Mode='foreign'},@{Mode='stale'}) {
        $fixture=Invoke-FreshCompactFixture -Mode $Mode
        try {
            $fixture.result.exitCode | Should -Be 0
            $observed=Get-Content -LiteralPath (Join-Path $fixture.root 'observed-external.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $observed.status | Should -Be 'running'
            $observed.pid | Should -Be $fixture.lifecycle.pid
            $observed.stage | Should -Not -Be 'FORGED_TERMINAL'
            $fixture.status.stage | Should -Be 'fixture.actual-terminal'
        } finally { Remove-FreshCompactFixture $fixture }
    }

    It 'bounds a silent continuation and stops its owned descendant at the original operation deadline' {
        $fixture=Invoke-FreshCompactFixture -Mode orphan -SilentSeconds 90 -OperationSeconds 20
        try {
            $fixture.result.exitCode | Should -Not -Be 0
            $fixture.elapsed | Should -BeLessThan 40
            $fixture.status.status | Should -Be 'failed'
            $childPid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'child-pid.txt'))
            $descendantPid=[int](Get-Content -LiteralPath (Join-Path $fixture.root 'descendant-pid.txt'))
            @(Get-Process -Id $childPid -ErrorAction SilentlyContinue).Count | Should -Be 0
            @(Get-Process -Id $descendantPid -ErrorAction SilentlyContinue).Count | Should -Be 0
            $fixture.status.errorMessage | Should -Match 'TIMEOUT'
        } finally { Remove-FreshCompactFixture $fixture }
    }
}


Describe 'Native Windows PowerShell child environment' -Tag WorkflowDependencyTransport {
    It 'loads the matching hash cmdlet through the shared capture boundary and round-trips a Unicode whitespace path' {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context=Initialize-WorkflowPesterContext
        $core=Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if(-not $core){Set-ItResult -Skipped -Because 'PowerShell Core is not installed; the cross-edition boundary is inapplicable';return}
        $root=Join-Path $TestDrive 'Модули и путь с пробелом'
        New-Item -ItemType Directory -Path $root | Out-Null
        $payload=Join-Path $root 'Файл для hash.txt'
        [IO.File]::WriteAllText($payload,'Unicode round trip',[Text.UTF8Encoding]::new($false))
        $expected=(Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash.ToLowerInvariant()
        $child=Join-Path $root 'Child script.ps1'
        $childText=@'
param([string]$Payload)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$hash=Get-FileHash -LiteralPath $Payload -Algorithm SHA256
[pscustomobject]@{path=$Payload;sha256=$hash.Hash.ToLowerInvariant();edition=$PSVersionTable.PSEdition}|ConvertTo-Json -Compress
'@
        [IO.File]::WriteAllText($child,$childText,[Text.UTF8Encoding]::new($true))
        $parent=Join-Path $root 'Parent script.ps1'
        $parentText=@'
param([string]$Helper,[string]$Root,[string]$Child,[string]$Payload)
$ErrorActionPreference='Stop'
. $Helper -ProjectRoot $Root -Action help *> $null
$before=$env:PSModulePath
$result=Invoke-ItlNativeProcessCapture -FilePath (Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe') -Arguments @('-NoProfile','-ExecutionPolicy','Bypass','-File',$Child,'-Payload',$Payload) -WorkingDirectory $Root -TimeoutSeconds 60
if($env:PSModulePath -cne $before){throw 'Parent module environment changed'}
if($result.exitCode -ne 0){throw $result.stderr}
[pscustomobject]@{parentEdition=$PSVersionTable.PSEdition;child=($result.stdout|ConvertFrom-Json)}|ConvertTo-Json -Compress
'@
        [IO.File]::WriteAllText($parent,$parentText,[Text.UTF8Encoding]::new($true))
        & {
            . $context.HelperPath -ProjectRoot $root -Action help *> $null
            $result=Invoke-ItlNativeProcessCapture -FilePath $core.Source -Arguments @('-NoProfile','-File',$parent,'-Helper',$context.HelperPath,'-Root',$root,'-Child',$child,'-Payload',$payload) -WorkingDirectory $root -TimeoutSeconds 90
            $result.exitCode | Should -Be 0 -Because $result.stderr
            $data=$result.stdout|ConvertFrom-Json
            $data.parentEdition | Should -Be Core
            $data.child.edition | Should -Be Desktop
            $data.child.path | Should -BeExactly $payload
            $data.child.sha256 | Should -BeExactly $expected
        }
    }
}
