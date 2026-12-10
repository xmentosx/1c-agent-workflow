. (Join-Path $PSScriptRoot "TestSupport.ps1")
    $context = Initialize-WorkflowPesterContext
    $RepoRoot = $context.RepoRoot
    $DeliveryScript = Join-Path $RepoRoot "scripts\source-delivery.ps1"
    $DeliverySourcePaths = @($DeliveryScript)
    foreach ($name in @("source-delivery-supervisor.ps1", "source-delivery-queue.ps1", "source-delivery-process.ps1", "source-delivery-release-recovery.ps1", "source-delivery-component.ps1", "client-mcp-build.ps1", "vanessa-source-build-archive.ps1", "source-delivery-plan.ps1", "source-delivery-resources.ps1", "source-delivery-ref-cleanup.ps1", "source-delivery-evidence.ps1", "source-proof-json.ps1", "source-delivery-candidate.ps1", "source-delivery-integrity.ps1", "source-delivery-cleanup.ps1")) {
        $path = Join-Path $RepoRoot ("scripts\" + $name)
        if (Test-Path -LiteralPath $path -PathType Leaf) { $DeliverySourcePaths += $path }
    }
    # Shared by proof ownership and the frozen supervisor fixture: the files a
    # script loads statically, so a new delivery module needs no manual list.
    $script:DeliverySourceAsts = @{}
    function Get-DeliverySourceAst([string]$Relative) {
        if (-not $script:DeliverySourceAsts.ContainsKey($Relative)) {
            $tokens = $null; $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $Relative), [ref]$tokens, [ref]$errors)
            @($errors) | Should -BeNullOrEmpty -Because "$Relative must parse"
            $script:DeliverySourceAsts[$Relative] = $ast
        }
        return $script:DeliverySourceAsts[$Relative]
    }

    # Static `. (Join-Path $PSScriptRoot 'x')` loads, relative to the loading file.
    $script:DeliveryStaticLoads = @{}
    function Get-DeliveryStaticLoads([string]$Relative) {
        if ($script:DeliveryStaticLoads.ContainsKey($Relative)) { return $script:DeliveryStaticLoads[$Relative] }
        $directory = (Split-Path -Parent $Relative).Replace('\', '/')
        $ast = Get-DeliverySourceAst $Relative
        $script:DeliveryStaticLoads[$Relative] = @(foreach ($command in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.InvocationOperator -eq 'Dot' }, $true)) {
            $text = $command.CommandElements[0].Extent.Text
            if ($text -match '^\(Join-Path \$PSScriptRoot [''"]([^''"$]+)[''"]\)$') {
                ($directory + '/' + $Matches[1]).Replace('\', '/')
            } elseif ($text -match '^\(Join-Path \(Split-Path -Parent \$PSScriptRoot\) [''"]([^''"$]+)[''"]\)$') {
                $parent = (Split-Path -Parent $directory).Replace('\', '/')
                $(if ($parent) { $parent + '/' + $Matches[1] } else { $Matches[1] }).Replace('\', '/')
            }
        })
        return $script:DeliveryStaticLoads[$Relative]
    }

    function Get-DeliveryStaticLoadClosure([string[]]$Roots) {
        $seen = New-Object 'System.Collections.Generic.HashSet[string]'
        $pending = New-Object System.Collections.Generic.Queue[string]
        foreach ($root in $Roots) { $pending.Enqueue($root) }
        while ($pending.Count) {
            $relative = $pending.Dequeue()
            if (-not $seen.Add($relative)) { continue }
            if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $relative) -PathType Leaf)) { throw "Statically loaded file is missing: $relative" }
            foreach ($loaded in @(Get-DeliveryStaticLoads $relative)) { $pending.Enqueue($loaded) }
        }
        return @($seen | Sort-Object)
    }

    # A text assertion names the exact module it reads; -All is reserved for
    # whole-implementation negatives. SourceDeliveryProofOwnership proves each
    # named file is a Pester proof input of the consuming test.
    function Get-DeliverySourceText {
        param([string[]]$Name, [switch]$All)
        if ($All -eq [bool]$Name) { throw 'Get-DeliverySourceText requires exactly one of -Name or -All.' }
        $selected = if ($All) { @($DeliverySourcePaths) } else {
            @($Name | ForEach-Object {
                $leaf = $_
                $match = @($DeliverySourcePaths | Where-Object { (Split-Path -Leaf $_) -ceq $leaf })
                if ($match.Count -ne 1) { throw "Unknown delivery source '$leaf'." }
                $match[0]
            })
        }
        return (@($selected | ForEach-Object { Get-Content -LiteralPath $_ -Raw -Encoding UTF8 }) -join [Environment]::NewLine)
    }

    function Get-DeliveryFunctionDefinitions {
        param([string[]]$Names)
        $definitions = @()
        foreach ($path in $DeliverySourcePaths) {
            $tokens = $null
            $parseErrors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
            @($parseErrors) | Should -BeNullOrEmpty
            $definitions += @($ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.FunctionDefinitionAst]
            }, $true) | Where-Object Name -in $Names)
        }
        return @($definitions)
    }

    function Invoke-DeliveryTestPowerShell {
        param([string[]]$Arguments, [switch]$AllowFailure)
        $stdout = Join-Path ([IO.Path]::GetTempPath()) ("itl-delivery-stdout-" + [guid]::NewGuid().ToString("N") + ".log")
        $stderr = Join-Path ([IO.Path]::GetTempPath()) ("itl-delivery-stderr-" + [guid]::NewGuid().ToString("N") + ".log")
        try {
            $process = Start-Process -FilePath "powershell.exe" -ArgumentList (@("-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ('"' + $DeliveryScript + '"')) + $Arguments) -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
            $result = [pscustomobject]@{
                exitCode = [int]$process.ExitCode
                stdout = $(if (Test-Path $stdout) { Get-Content -LiteralPath $stdout -Raw -Encoding UTF8 } else { "" })
                stderr = $(if (Test-Path $stderr) { Get-Content -LiteralPath $stderr -Raw -Encoding UTF8 } else { "" })
            }
            if (-not $AllowFailure -and $result.exitCode -ne 0) { throw "Delivery command failed: $($result.stderr)" }
            return $result
        } finally {
            Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
        }
    }
    function New-DeliveryFixture {
        $root = Join-Path ([IO.Path]::GetTempPath()) ("itl delivery путь " + [guid]::NewGuid().ToString("N"))
        $remote = Join-Path ([IO.Path]::GetTempPath()) ("itl-delivery-remote-" + [guid]::NewGuid().ToString("N") + ".git")
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        & git init --quiet --bare $remote *> $null
        & git -C $root init --quiet *> $null
        & git -C $root config user.name "ITL Test"
        & git -C $root config user.email "itl-test@example.invalid"
        & git -C $root switch --quiet -c develop *> $null
        Set-Content -LiteralPath (Join-Path $root ".gitignore") -Encoding UTF8 -Value "build/"
        Set-Content -LiteralPath (Join-Path $root "README.md") -Encoding UTF8 -Value "base"
        & git -C $root add .gitignore README.md
        & git -C $root commit --quiet -m base *> $null
        & git -C $root remote add origin $remote
        & git -C $root push --quiet -u origin develop *> $null
        $fakeGate = Join-Path $root "fake-gate.ps1"
        Set-Content -LiteralPath $fakeGate -Encoding UTF8 -Value @'
param([string]$Mode, [string]$BaseRef, [string[]]$CoverageContract, [string]$AiRulesSource, [string]$E2EProjectRoot, [string]$ReleaseResumeMode, [string]$ReleaseCapabilities); $CoverageContract = @($CoverageContract -split ','); if ($CoverageContract -and @($CoverageContract).Count -ne 2) { exit 12 }
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot 'build') | Out-Null
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-modes.log') -Encoding UTF8 -Value $Mode
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-candidates.log') -Encoding UTF8 -Value ("$Mode " + (& git rev-parse HEAD).Trim())
if ($Mode -eq 'Targeted') { Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-target-bases.log') -Encoding UTF8 -Value $BaseRef }
if ($Mode -eq 'Release') { Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-release-resume.log') -Encoding UTF8 -Value $ReleaseResumeMode }
if ($Mode -eq 'Release') { Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-release-capabilities.log') -Encoding UTF8 -Value $ReleaseCapabilities }
if ($Mode -eq 'Full' -and $env:ITL_TEST_FAIL_DELIVERY_FULL -eq 'true') { exit 15 }
$failedDevelopE2E = $Mode -eq 'Develop' -and $env:ITL_TEST_SPECULATIVE_PESTER_WITH_DEVELOP_FAILURE -eq 'true'
if ($failedDevelopE2E -or ($Mode -eq 'Full' -and (Test-Path -LiteralPath 'broken.marker'))) {
    $local = Join-Path (Get-Location) 'build/test-results/local'
    New-Item -ItemType Directory -Force -Path $local | Out-Null
    $suite = [Security.SecurityElement]::Escape((Join-Path (Get-Location) (Get-Content -LiteralPath 'broken.marker' -Raw).Trim()))
    $report = Join-Path $local 'pester.xml'
    $stage = 'pester'
    if ($failedDevelopE2E) {
        $speculative = Join-Path $local 'speculative-pester'
        New-Item -ItemType Directory -Force -Path $speculative | Out-Null
        $report = Join-Path $speculative 'worker-1.xml'
        $stage = 'develop-e2e-upgrade-prerun'
    }
    Set-Content -LiteralPath $report -Encoding UTF8 -Value ('<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="' + $suite + '" tests="1" failures="1" errors="0"><testcase name="fixture" classname="' + $suite + '" status="Failed"><failure message="broken"/></testcase></testsuite></testsuites>')
    $stamp = [DateTime]::UtcNow.ToString('o')
    @{
        mode=$Mode; status='failed'; startedAt=$stamp; finishedAt=$stamp
        commit=(& git rev-parse HEAD).Trim(); tree=(& git rev-parse 'HEAD^{tree}').Trim()
        e2eReportPath=''; tests=@{passed=0;failed=[int](-not $failedDevelopE2E);skipped=0}
        stages=@(@{name=$stage;status='failed';finishedAt=$stamp;durationMs=1;detail='The fixture stage failed'})
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $local 'check-summary.json') -Encoding UTF8
    exit 16
}
if ($Mode -eq 'Full') {
    $qualification = Join-Path (Get-Location) 'build\test-results\qualification'
    New-Item -ItemType Directory -Force -Path $qualification | Out-Null
    $head = (& git rev-parse HEAD).Trim()
    $tree = (& git rev-parse 'HEAD^{tree}').Trim()
    $full = [ordered]@{
        kind = 'itl-workflow-full-qualification'; status = 'passed'; reusable = $true
        repository = [ordered]@{ commit = $head; tree = $tree; worktreeClean = $true }
        result = [ordered]@{ passed = 1; failed = 0; skipped = 0 }
        finishedAt = [DateTime]::UtcNow.ToString('o')
    }
    Set-Content -LiteralPath (Join-Path $qualification 'full.json') -Encoding UTF8 -Value ($full | ConvertTo-Json -Depth 6)
}
if ($Mode -eq 'Develop') {
    $qualification = Join-Path (Get-Location) 'build\test-results\qualification'
    New-Item -ItemType Directory -Force -Path $qualification | Out-Null
    Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-develop-bases.log') -Encoding UTF8 -Value $BaseRef
    $routeInput = [ordered]@{}
    foreach ($name in @('develop-e2e-upgrade.json', 'develop-e2e-fresh.json')) {
        $path = Join-Path $qualification $name
        if (Test-Path -LiteralPath $path -PathType Leaf) { $routeInput[$name] = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }
    }
    Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\gate-develop-route-input.log') -Encoding UTF8 -Value ($routeInput | ConvertTo-Json -Compress -Depth 6)
    Set-Content -LiteralPath (Join-Path $qualification 'full.json') -Encoding UTF8 -Value '{}'
    Set-Content -LiteralPath (Join-Path $qualification 'develop.json') -Encoding UTF8 -Value '{}'
    Set-Content -LiteralPath (Join-Path $qualification 'develop-e2e-summary.json') -Encoding UTF8 -Value '{}'
    Set-Content -LiteralPath (Join-Path $qualification 'develop-e2e-upgrade.json') -Encoding UTF8 -Value '{"source":"candidate-upgrade"}'
    Set-Content -LiteralPath (Join-Path $qualification 'develop-e2e-fresh.json') -Encoding UTF8 -Value '{"source":"candidate-fresh"}'
}
if ($Mode -eq 'Release' -and $env:ITL_TEST_FAIL_DELIVERY_RELEASE -eq 'true') { exit 14 }
exit 0
'@
        $fakePromoter = Join-Path $root "fake-compatibility-promoter.ps1"
        Set-Content -LiteralPath $fakePromoter -Encoding UTF8 -Value @'
param([string]$RepositoryRoot, [string]$QualificationPath, [string]$CheckedAt)
$lockPath = Join-Path $RepositoryRoot 'templates\dependency-lock.json'
$lock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json
$lock.dependencies.aiRules1c.compatibilityStatus = 'passed'
$lock.dependencies.aiRules1c.compatibilityCheckedAt = $(if ($CheckedAt) { $CheckedAt } else { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') })
[IO.File]::WriteAllText($lockPath, (($lock | ConvertTo-Json -Depth 12) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'build\compatibility-promoter.log') -Encoding UTF8 -Value $QualificationPath
'@
        $fakeFinalizer = Join-Path $root "fake-component-finalizer.ps1"
        Set-Content -LiteralPath $fakeFinalizer -Encoding UTF8 -Value @'
param([string]$RepositoryRoot, [string]$SourceRepositoryRoot, [string]$CandidateCommit, [string]$Remote, [switch]$ReleaseQualified)
$remoteHead = ((& git -C $RepositoryRoot ls-remote $Remote refs/heads/develop) -split "`t")[0]
$record = [ordered]@{ candidateCommit = $CandidateCommit; remoteHead = $remoteHead; releaseQualified = [bool]$ReleaseQualified }
New-Item -ItemType Directory -Force -Path (Join-Path $SourceRepositoryRoot 'build') | Out-Null
Add-Content -LiteralPath (Join-Path $SourceRepositoryRoot 'build\component-finalizer.log') -Encoding UTF8 -Value ($record | ConvertTo-Json -Compress)
if ($env:ITL_TEST_FAIL_COMPONENT_FINALIZER -eq 'true') { [Console]::Error.WriteLine('fixture component finalizer failed'); exit 17 }
exit 0
'@
        & git -C $root add fake-gate.ps1 fake-compatibility-promoter.ps1 fake-component-finalizer.ps1
        & git -C $root commit --quiet -m "test: add gate" *> $null
        & git -C $root push --quiet origin develop *> $null
        return [pscustomobject]@{ root = $root; remote = $remote; gate = $fakeGate; promoter = $fakePromoter; promoterLog = (Join-Path $root 'build\compatibility-promoter.log'); finalizer = $fakeFinalizer; finalizerLog = (Join-Path $root 'build\component-finalizer.log'); modeLog = (Join-Path $root 'build\gate-modes.log'); candidateLog = (Join-Path $root 'build\gate-candidates.log'); targetBaseLog = (Join-Path $root 'build\gate-target-bases.log'); developBaseLog = (Join-Path $root 'build\gate-develop-bases.log'); developRouteInputLog = (Join-Path $root 'build\gate-develop-route-input.log'); releaseResumeLog = (Join-Path $root 'build\gate-release-resume.log'); base = (& git -C $root rev-parse HEAD).Trim() }
    }
    function Set-DeliveryAiRulesLock {
        param([Parameter(Mandatory = $true)][object]$Fixture, [string]$CompatibilityStatus = "pending")
        $templateRoot = Join-Path $Fixture.root "templates"
        New-Item -ItemType Directory -Force -Path $templateRoot | Out-Null
        $lock = [ordered]@{
            schemaVersion = 1
            dependencies = [ordered]@{
                aiRules1c = [ordered]@{
                    repo = "https://example.invalid/ai_rules_1c.git"
                    ref = "itl-v1.0.0-r99"
                    commit = ("a" * 40)
                    upstreamRef = "v1.0.0"
                    upstreamCommit = ("b" * 40)
                    downstreamRevision = 99
                    compatibilityStatus = $CompatibilityStatus
                    compatibilityCheckedAt = $(if ($CompatibilityStatus -eq "passed") { [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ") } else { "" })
                }
            }
        }
        [IO.File]::WriteAllText((Join-Path $templateRoot "dependency-lock.json"), (($lock | ConvertTo-Json -Depth 12) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
    }
    function Remove-DeliveryFixture {
        param([object]$Fixture)
        if (-not $Fixture) { return }
        # Delivery runs create registration, supervisor and candidate worktrees
        # of this fixture in the system temp; prune alone would orphan them.
        $root = [IO.Path]::GetFullPath([string]$Fixture.root).TrimEnd('\')
        if (Test-Path -LiteralPath (Join-Path $root '.git') -PathType Container) {
            $tokens = @(& { param($helper, $repository) . $helper; Get-RepositoryGitPathList -RepositoryRoot $repository -Arguments @('worktree', 'list', '--porcelain', '-z') } (Join-Path $RepoRoot 'scripts\git-path-list.ps1') $root)
            $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
            foreach ($token in @($tokens | Where-Object { ([string]$_).StartsWith('worktree ') })) {
                $path = [IO.Path]::GetFullPath(([string]$token).Substring(9)).TrimEnd('\')
                if ([string]::Equals($path, $root, [StringComparison]::OrdinalIgnoreCase)) { continue }
                & git -C $root worktree remove --force --force -- $path *> $null
                if ((Test-Path -LiteralPath $path) -and $path.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
        & git -C $root worktree prune *> $null; Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item -LiteralPath $Fixture.remote -Recurse -Force -ErrorAction SilentlyContinue
    }
