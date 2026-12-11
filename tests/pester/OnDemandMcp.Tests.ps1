BeforeAll {
    $script:AdmissionFixturePythonOverride = $env:ITL_PYTHON_EXECUTABLE
    if (-not $env:ITL_PYTHON_EXECUTABLE) { $env:ITL_PYTHON_EXECUTABLE = (Get-Command python -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source }
}
AfterAll { $env:ITL_PYTHON_EXECUTABLE = $script:AdmissionFixturePythonOverride }
Describe 'On-demand runtime inventory after the mailbox removal' -Tag 'ConnectionContinuation' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $script:connectionRoot = Join-Path $TestDrive 'Проект с пробелом'
        New-Item -ItemType Directory -Force -Path (Join-Path $connectionRoot '.agent-1c') | Out-Null
        Set-Content -LiteralPath (Join-Path $connectionRoot '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
        . $context.HelperPath -ProjectRoot $connectionRoot -Action help *> $null
        $script:connectionInstanceReader = (Get-Command Get-ItlOnDemandRuntimeInstances).ScriptBlock
    }
    BeforeEach { $script:ProjectRoot = $connectionRoot }

    # Projects updated from facades older than 0.4.30 may keep mailbox and
    # receipt files; they are never backend registrations.
    It 'keeps leftover mailbox requests, responses and recovery receipts outside backend inventory' {
        $runtimeRoot = Join-Path $connectionRoot '.agent-1c/mcp/ondemand/roctup'
        Write-Utf8Text (Join-Path $runtimeRoot (('d'*32)+'.json')) '{"family":"roctup","instanceId":"native"}'
        foreach ($name in @('connections/requests/request-','connections/responses/response-','connection-recovery/recovery-')) {
            Write-Utf8Text (Join-Path $runtimeRoot ($name+('e'*32)+'.json')) '{"diagnostic":true}'
        }
        $items = @(& $script:connectionInstanceReader)
        $items.Count | Should -Be 1
        $items[0].instanceId | Should -Be 'native'
    }
}

Describe 'ITL performance TestClient owner bridge' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $fixtureRoot = Join-Path $TestDrive 'Профиль с пробелом'
        New-Item -ItemType Directory -Path (Join-Path $fixtureRoot '.agent-1c') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $fixtureRoot '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
        . $context.HelperPath -ProjectRoot $fixtureRoot -Action help *> $null
        $savedPerformanceContext = $env:ITL_PERFORMANCE_CONTEXT
    }
    BeforeEach {
        $env:ITL_PERFORMANCE_CONTEXT = Join-Path $fixtureRoot 'context.json'
        $script:performanceFixture = @{ jobId='job'; operations=@('measure'); target=@{
            workspace=$fixtureRoot; infoBase=@{kind='file';path=(Join-Path $fixtureRoot 'База данных')}
        }; rdbg=@{url='http://127.0.0.1:1550'} }
        $script:performanceState = [pscustomobject]@{ infoBaseKind='file'; devBranchInfoBasePath=$performanceFixture.target.infoBase.path }
        Write-Utf8Text -Path $env:ITL_PERFORMANCE_CONTEXT -Value ($performanceFixture | ConvertTo-Json -Depth 8)
    }
    AfterAll { $env:ITL_PERFORMANCE_CONTEXT = $savedPerformanceContext }

    It 'keeps ordinary launches unchanged and binds the profile to the exact owned base' {
        $proof = Get-ItlPerformanceTestClientContext -State $performanceState
        $proof.jobId | Should -Be 'job'
        $proof.runDirectory | Should -Be $fixtureRoot
        $performanceState.devBranchInfoBasePath = 'D:\foreign'
        { Get-ItlPerformanceTestClientContext -State $performanceState } | Should -Throw '*TARGET_MISMATCH*'
        $env:ITL_PERFORMANCE_CONTEXT = $null
        Get-ItlPerformanceTestClientContext -State $performanceState | Should -BeNullOrEmpty
    }

    It 'rejects non-local debugger URLs and missing measurement authorization' {
        foreach ($url in @('http://example.com:1550','http://127.0.0.1:1550/path','http://user@127.0.0.1:1550')) {
            $performanceFixture.rdbg.url=$url
            Write-Utf8Text -Path $env:ITL_PERFORMANCE_CONTEXT -Value ($performanceFixture | ConvertTo-Json -Depth 8)
            { Get-ItlPerformanceTestClientContext -State $performanceState } | Should -Throw '*DEBUGGER_URL_INVALID*'
        }
        $performanceFixture.operations=@()
        Write-Utf8Text -Path $env:ITL_PERFORMANCE_CONTEXT -Value ($performanceFixture | ConvertTo-Json -Depth 8)
        { Get-ItlPerformanceTestClientContext -State $performanceState } | Should -Throw '*JOB_INVALID*'
    }

    It 'exports the real guarded process and passes debugger arguments through the normal launcher' {
        $actual = & {
            $script:launchedArgs = @()
            $runtime = [pscustomobject]@{ instanceId=('f'*32); pid=75001; port=9877; testClientPort=48151; testClientPid=0 }
            function Read-ItlOnDemandRuntimeState { $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{owned=$true} }
            function Test-TcpPortOpen { $true }
            function Read-CurrentDevBranchStateForRoctupMcp { $performanceState }
            function Assert-DevBranchApplicationReady { param($State) $State }
            function Test-VanessaTestPortOwnedByState { $false }
            function Test-VanessaTestPortUsedByForeignProcess { $false }
            function Start-EnterpriseBackground {
                param($EnterpriseArgs, [switch]$UseTestClient, $InfoBasePath, $InfoBaseKind, $User, $Password, $TestClientPort, $SessionLimitRecovery,
                      $SessionWaitTimeoutSeconds, $SessionCancelPath, $SessionDeadlineMonotonicNs)
                if (-not $UseTestClient -or $InfoBasePath -ne $performanceState.devBranchInfoBasePath) { throw 'wrong launch' }
                if ($null -ne $SessionLimitRecovery -or $SessionWaitTimeoutSeconds -le 0) { throw 'capacity must wait without stopping foreign clients' }
                $script:launchedArgs = $EnterpriseArgs
                [pscustomobject]@{ process=[pscustomobject]@{Id=75002}; executablePath='D:\platform\1cv8c.exe'; logPath='fixture.log' }
            }
            function Get-Process { [pscustomobject]@{Id=75002;StartTime=[datetime]'2026-09-08T01:00:00Z'} }
            function Write-ItlOnDemandRuntimeState { }
            function Wait-ItlOnDemandTestClientPortReady { $true }
            function Set-ItlOnDemandManagedPortLeaseStatus { }
            $ensured = Ensure-ItlOnDemandVanessaTestClient -InstanceId ('f'*32)
            [pscustomobject]@{args=$script:launchedArgs;state=$ensured}
        }
        ($actual.args -join '|') | Should -Be '/DEBUG|-http|/DEBUGGERURL|http://127.0.0.1:1550'
        $actual.state.performanceJobId | Should -Be 'job'
        $record = Read-Utf8Text -Path (Join-Path $fixtureRoot 'onec-process-75002.json') | ConvertFrom-Json
        $record.pid | Should -Be 75002
        ([datetime]$record.startedAt).ToUniversalTime() | Should -Be ([datetime]'2026-09-08T01:00:00Z').ToUniversalTime()
        $record.infoBase.path | Should -Be $performanceState.devBranchInfoBasePath
        $record.ownershipKind | Should -Be 'itl-broker'
    }

    It 'refuses adoption of an existing client and a changed debugger in the same job' {
        & {
            $runtime = [pscustomobject]@{ instanceId=('f'*32);pid=75001;port=9877;testClientPort=48151;testClientPid=75002 }
            function Read-ItlOnDemandRuntimeState { $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{owned=$true} }
            function Test-TcpPortOpen { $true }
            function Read-CurrentDevBranchStateForRoctupMcp { $performanceState }
            function Assert-DevBranchApplicationReady { param($State) $State }
            { Ensure-ItlOnDemandVanessaTestClient -InstanceId ('f'*32) } | Should -Throw '*EXISTING_CLIENT_NOT_ADOPTED*'
            $runtime = Set-ItlOnDemandRuntimeStateValues -RuntimeState $runtime -Values @{ performanceJobId='job';performanceDebuggerUrl='http://127.0.0.1:1551' }
            { Ensure-ItlOnDemandVanessaTestClient -InstanceId ('f'*32) } | Should -Throw '*DEBUGGER_CHANGED*'
        }
    }
}

Describe "ITL on-demand MCP facade" {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $RepoRoot = $context.RepoRoot
        $HelperPath = $context.HelperPath
        $AssetRoot = Join-Path $RepoRoot ".agents\skills\1c-workflow\assets\ondemand-mcp"
        $expectedFacadeVersion = (Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json).dependencies.itlOndemandMcp.version
        $SavedSourceBuildExe = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE", "Process")
        . (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.ondemand-mcp.ps1")
        $ModuleFixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-module-fixture-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path (Join-Path $ModuleFixtureRoot ".agent-1c") | Out-Null
        Set-Content -LiteralPath (Join-Path $ModuleFixtureRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
        . $HelperPath -ProjectRoot $ModuleFixtureRoot -Action help *> $null
    }

    BeforeEach {
        [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE", $null, "Process")
    }

    AfterAll {
        [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_SOURCE_BUILD_EXE", $SavedSourceBuildExe, "Process")
        Remove-Item -LiteralPath $ModuleFixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "pins compatible catalogs and keeps development-worktree endpoint assets isolated from main" {
        $manifest = Get-Content -LiteralPath (Join-Path $AssetRoot "compatibility.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $manifest.minimumFacadeVersion | Should -Be "0.4.17"
        $mainSource = Get-Content -LiteralPath (Join-Path $RepoRoot "tools\itl-ondemand-mcp\main.go") -Raw -Encoding UTF8
        $gatewaySource = Get-Content -LiteralPath (Join-Path $RepoRoot "tools\itl-ondemand-mcp\gateway.go") -Raw -Encoding UTF8
        $databaseRuntimeSource = Get-Content -LiteralPath (Join-Path $RepoRoot "tools\itl-ondemand-mcp\database_runtime.go") -Raw -Encoding UTF8
        $mainSource | Should -Match '"gateway"'
        $gatewaySource | Should -Match 'gatewayResolveTool\s*=\s*"resolve_tool"'
        $gatewaySource | Should -Match 'gatewayCallTool\s*=\s*"call_tool"'
        $probeSource = Get-Content -LiteralPath (Join-Path $RepoRoot "tools\itl-ondemand-mcp\cmd\itl-ondemand-probe\main.go") -Raw -Encoding UTF8
        $probeSource | Should -Match 'gatewayPublicToolCount = 2'
        $probeSource | Should -Match 'item.count != gatewayPublicToolCount'
        $gatewaySource | Should -Not -Match 'finish_database_access'
        $databaseRuntimeSource | Should -Match 'beginDatabaseCall'
        $databaseRuntimeSource | Should -Match 'acquireExecutionGuard'
        $gatewaySource | Should -Match 'ArgumentsJSON\s+\*string\s+`json:"argumentsJson,omitempty"`'
        $gatewaySource | Should -Match '"additionalProperties":\s*true'
        $manifest.families.roctup.backendVersions.roctup | Should -Be "v1.10.0"
        $manifest.families.'vanessa-ui'.backendVersions.clientMcp | Should -Be "v0.6.5"
        $manifest.families.'vanessa-ui'.backendVersions.vaExtension | Should -Be "1.2.043.42"
        $manifest.families.'vanessa-ui'.backendVersions.vanessaAutomation | Should -Be "1.2.043.42"
        $manifest.families.'vanessa-ui'.backendRevisions.vanessaAutomation | Should -Be "itl-r20"
        $manifest.families.'vanessa-ui'.vanessaAutomationArtifact.archiveSha256 | Should -Be "9da8c9317a287957be55b6c075729180a93d63ec4b4dc5f8b8f76c5b39373390"
        $manifest.families.'vanessa-ui'.vanessaAutomationArtifact.epfSha256 | Should -Be "6ef8fca33c1044188e53f653715206376580b66e4f160590ebf7d17514b680ca"
        $manifest.families.'vanessa-ui'.vanessaAutomationArtifact.manifestSha256 | Should -Be "5bc733ca905486f4ce5e3320ba58054d3889c8779f95aeecd2bd1df51dfa89e4"
        $manifest.families.'vanessa-ui'.vanessaAutomationArtifact.patchSha256 | Should -Be "062ee3aae4a99b9d326474598ec702f50ed4a9eed25f7a723e7f43709ef82d41"
        $manifest.families.'vanessa-ui'.pairedExtensionArtifact.assetName | Should -Be "VAExtension.1.32-itl-r20.cfe"
        $manifest.families.'vanessa-ui'.pairedExtensionArtifact.sha256 | Should -Be "3ea3deb6ab9b39f79c59852ca322860386fdfa46d2a890a3964af532512c239f"
        $manifest.families.'vanessa-ui'.pairedExtensionArtifact.protocol | Should -Be "itl-file-code-v1"
        $manifest.families.'vanessa-ui'.backendVersions.vanessaExt | Should -Be "1.3.9.139"
        $manifest.families.'vanessa-ui'.embeddedDependencies.vanessaExt.version | Should -Be "1.3.9.139"
        $manifest.families.'vanessa-ui'.embeddedDependencies.vanessaExt.sha256 | Should -Match '^[0-9a-f]{64}$'
        $lock = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        # The lock owns the facade version. Manifest, tag, URL and the Go constant are
        # reconciled with it by the quality catalog loader before any Pester stage
        # (ONDEMAND_VERSION_MISMATCH); its regression lives in SourceQualityCatalog.
        [string]$lock.dependencies.itlOndemandMcp.url | Should -Match '^https://github\.com/xmentosx/1c-agent-workflow/releases/download/'
        [string]$lock.dependencies.itlOndemandMcp.sha256 | Should -Match '^[0-9a-f]{64}$'
        [string]$lock.dependencies.itlOndemandMcp.sha256 | Should -Not -Be "a75216a2e1c7d65835720e4f657313de8b5813929b4e458dc0693f7b12acbb1b"
        foreach ($family in @("roctup", "vanessa-ui")) {
            $definition = $manifest.families.$family
            $catalogPath = Join-Path $AssetRoot ([string]$definition.catalog)
            (Get-ItlOnDemandCatalogCanonicalSha256 -Path $catalogPath) | Should -Be ([string]$definition.catalogSha256)
            $catalog = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
            @($catalog.tools).Count | Should -Be $(if ($family -eq "roctup") { 13 } else { 38 })
            @($catalog.tools.name | Sort-Object -Unique).Count | Should -Be @($catalog.tools).Count
            foreach ($tool in @($catalog.tools)) {
                [string]$tool.name | Should -Not -BeNullOrEmpty
                $null -eq $tool.inputSchema | Should -BeFalse
            }
        }
        $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itl-ondemand-main-helper-" + [guid]::NewGuid().ToString("N"))
        $mainRoot = Join-Path $tempRoot "main"; $branchRoot = Join-Path $tempRoot "branch"
        $oldExecutable = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", "Process")
        try {
            $workflowRoot = Join-Path $mainRoot ".agents\skills\1c-workflow"
            New-Item -ItemType Directory -Force -Path (Join-Path $workflowRoot "scripts"), (Join-Path $workflowRoot "assets"), $mainRoot | Out-Null
            Copy-Item -LiteralPath $AssetRoot -Destination (Join-Path $workflowRoot "assets\ondemand-mcp") -Recurse
            Set-Content -LiteralPath (Join-Path $workflowRoot "scripts\agent-1c.ps1") -Encoding UTF8 -Value "param()"
            Set-Content -LiteralPath (Join-Path $mainRoot "README.md") -Encoding UTF8 -Value "fixture"
            $executable = Join-Path $tempRoot "itl-ondemand-mcp.exe"
            Set-Content -LiteralPath $executable -Encoding ASCII -Value "fixture"
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination (Join-Path $mainRoot "templates") -Recurse
            $fixtureTemplatePath = Join-Path $mainRoot 'templates/dependency-lock.json'
            $fixtureTemplate = Get-Content -LiteralPath $fixtureTemplatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $fixtureTemplate.dependencies.itlOndemandMcp.sha256 = (Get-FileHash -LiteralPath $executable -Algorithm SHA256).Hash.ToLowerInvariant()
            Set-Content -LiteralPath $fixtureTemplatePath -Encoding UTF8 -Value ($fixtureTemplate | ConvertTo-Json -Depth 30)
            & git -C $mainRoot init *> $null; & git -C $mainRoot config user.email "test@example.com"; & git -C $mainRoot config user.name "Test User"; & git -C $mainRoot add .
            & git -C $mainRoot commit -m "base" *> $null
            & git -C $mainRoot branch -M master
            & git -C $mainRoot worktree add --quiet -b itldev/test $branchRoot master *> $null

            $mainCompatibilityPath = Join-Path $mainRoot ".agents\skills\1c-workflow\assets\ondemand-mcp\compatibility.json"
            $mainCompatibility = Get-Content -LiteralPath $mainCompatibilityPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $mainCompatibility.facadeVersion = "99.0.0"
            $mainCompatibility.minimumFacadeVersion = "99.0.0"
            Set-Content -LiteralPath $mainCompatibilityPath -Encoding UTF8 -Value ($mainCompatibility | ConvertTo-Json -Depth 20)

            $executable = Join-Path $tempRoot "itl-ondemand-mcp.exe"
            Set-Content -LiteralPath $executable -Encoding ASCII -Value "fixture"
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $executable, "Process")
            $endpoints = & {
                . $HelperPath -ProjectRoot $branchRoot -Action help *> $null
                Get-ItlOnDemandMcpEndpointDescriptors
            }

            @($endpoints).Count | Should -Be 2
            $branchWorkflowRoot = Join-Path $branchRoot ".agents\skills\1c-workflow"
            $expectedHelper = [System.IO.Path]::GetFullPath((Join-Path $branchWorkflowRoot "scripts\agent-1c.ps1")); $expectedCatalogRoot = [System.IO.Path]::GetFullPath((Join-Path $branchWorkflowRoot "assets\ondemand-mcp\catalogs"))
            foreach ($endpoint in @($endpoints)) {
                # The pinned relay entry names the branch and the server; the resolved
                # facade launch with its helper and catalog lives in the launch descriptor.
                @($endpoint.args) | Should -Be @("--project-root", [IO.Path]::GetFullPath($branchRoot), "--server", [string]$endpoint.name)
                $descriptor = Get-Content -LiteralPath (Join-Path $branchRoot ".agent-1c\mcp\ondemand\launch\$($endpoint.name).json") -Raw -Encoding UTF8 | ConvertFrom-Json
                $facadeArgs = [object[]]@($descriptor.args)
                $helperIndex = [Array]::IndexOf($facadeArgs, "--helper"); $catalogIndex = [Array]::IndexOf($facadeArgs, "--catalog")
                $facadeArgs[$helperIndex + 1] | Should -Be $expectedHelper
                [string]$facadeArgs[$catalogIndex + 1] | Should -Match ("^" + [regex]::Escape($expectedCatalogRoot))
                $facadeArgs[$helperIndex + 1] | Should -Not -Match ([regex]::Escape($mainRoot))
            }
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $oldExecutable, "Process")
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                if (Test-Path -LiteralPath $branchRoot -PathType Container -ErrorAction SilentlyContinue) {
                    & git -C $mainRoot worktree remove --force --force $branchRoot *> $null
                }
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps parallel worker facade installs in GUID temp roots" {
        $moduleText = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.ondemand-mcp.ps1") -Raw -Encoding UTF8
        $workerText = Get-Content -LiteralPath (Join-Path $RepoRoot "scripts\run-pester-shard.ps1") -Raw -Encoding UTF8
        $moduleText | Should -Match 'ITL_ONDEMAND_MCP_INSTALL_ROOT'
        $workerText | Should -Match 'itl-pester-worker-'
        $workerText | Should -Match 'ITL_ONDEMAND_MCP_INSTALL_ROOT'
        $workerText | Should -Match 'Remove-Item -LiteralPath \$fixtureRuntimeRoot -Recurse'
    }

    It "keeps catalog identity stable across Windows and Unix line endings" {
        $sourcePath = Join-Path $AssetRoot "catalogs\roctup-v1.10.0.json"
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-line-endings-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
            $text = [IO.File]::ReadAllText($sourcePath).Replace("`r`n", "`n").Replace("`r", "`n")
            $lfPath = Join-Path $tempRoot "lf.json"
            $crlfPath = Join-Path $tempRoot "crlf.json"
            [IO.File]::WriteAllText($lfPath, $text, (New-Object Text.UTF8Encoding $false))
            [IO.File]::WriteAllText($crlfPath, $text.Replace("`n", "`r`n"), (New-Object Text.UTF8Encoding $false))
            Get-ItlOnDemandCatalogCanonicalSha256 -Path $lfPath | Should -Be (Get-ItlOnDemandCatalogCanonicalSha256 -Path $crlfPath)
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "publishes the exact hash-locked Windows facade asset from a matching tag" {
        $workflowPath = Join-Path $RepoRoot ".github\workflows\release-ondemand-mcp.yml"
        $workflow = Get-Content -LiteralPath $workflowPath -Raw -Encoding UTF8
        $lock = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $workflow | Should -Match 'itl-ondemand-mcp-v\*'
        $workflow | Should -Match 'scripts\\Build-ItlOnDemandMcp\.ps1'
        $buildScript = Get-Content -LiteralPath (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -Raw
        $buildScript | Should -Match '\$env:CGO_ENABLED\s*=\s*"0"'
        $buildScript | Should -Match '\$env:GOAMD64\s*=\s*"v1"'
        $buildScript | Should -Match '\[guid\]::NewGuid'
        # The facade and its relay are each moved into place atomically.
        $buildScript | Should -Match 'Move-Item\s+-LiteralPath\s+\$target\.temporary\s+-Destination\s+\$target\.output\s+-Force'
        $buildScript | Should -Match 'output = \$OutputPath'
        $workflow | Should -Match 'result\.sha256'
        $workflow | Should -Match 'dependency-lock\.json'
        $workflow | Should -Match 'softprops/action-gh-release@v2'
        $workflow | Should -Match 'itl-ondemand-mcp-windows-amd64\.exe'

        $buildResult = @(& (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -SkipTests)
        $reader = [IO.File]::Open($buildResult[0].path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            $repeatBuildResult = @(& (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -SkipTests)
            $reader.ReadByte() | Should -Be 77
        } finally { $reader.Dispose() }
        $buildResult.Count | Should -Be 1
        $repeatBuildResult.Count | Should -Be 1
        $buildResult[0].path | Should -Be (Join-Path $RepoRoot "tools\itl-ondemand-mcp\build\itl-ondemand-mcp-windows-amd64.exe")
        $buildResult[0].sha256 | Should -Be ([string]$lock.dependencies.itlOndemandMcp.sha256)
        $repeatBuildResult[0].sha256 | Should -Be $buildResult[0].sha256
    }

    It "preserves a different occupied output and supports an unused Unicode output path" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl сборка " + [guid]::NewGuid().ToString("N"))
        $occupiedPath = Join-Path $tempRoot "занятый файл.exe"
        $unusedPath = Join-Path $tempRoot "новый файл.exe"
        $reader = $null
        try {
            New-Item -ItemType Directory -Path $tempRoot | Out-Null
            [IO.File]::WriteAllBytes($occupiedPath, [byte[]]@(1, 2, 3))
            $beforeHash = (Get-FileHash -LiteralPath $occupiedPath -Algorithm SHA256).Hash
            $reader = [IO.File]::Open($occupiedPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            { & (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -OutputPath $occupiedPath -SkipTests } |
                Should -Throw '*ITL_ONDEMAND_BUILD_OUTPUT_REPLACE_FAILED*unused -OutputPath*'
            (Get-FileHash -LiteralPath $occupiedPath -Algorithm SHA256).Hash | Should -Be $beforeHash
            $reader.ReadByte() | Should -Be 1
            $result = @(& (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -OutputPath $unusedPath -SkipTests)
            $lock = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $result.Count | Should -Be 1
            $result[0].path | Should -Be $unusedPath
            $result[0].sha256 | Should -Be ([string]$lock.dependencies.itlOndemandMcp.sha256)
            @(Get-ChildItem -LiteralPath $tempRoot -Filter '*.tmp').Count | Should -Be 0
        } finally {
            if ($reader) { $reader.Dispose() }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "uses the compatibility manifest instead of an unsupported upstream latest in fresh mode" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-fresh-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Get-DependencyMode { "fresh" }
                function Get-WorkflowDependencyEntry { param([string]$Name); [pscustomobject]@{ version = "v999"; assetName = "MCP_Toolkit.epf"; url = "https://invalid"; sha256 = "aa" } }
                function Get-GitHubReleaseAssetInfo { throw "must not query latest" }
                try { Get-RoctupMcpReleaseAssetInfo | Out-Null; "accepted" } catch { $_.Exception.Message }
            }
            $result | Should -Match "ITL_ONDEMAND_BACKEND_UNSUPPORTED"
            $result | Should -Not -Match "must not query latest"
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "requires a decision before replacing a custom legacy facade and then synchronizes the selected release" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-lock-sync-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"dependencyMode":"fresh","aiRules":{"tools":["kilocode"]}}'
            $oldLock = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $oldLock.dependencies.itlOndemandMcp.version = "0.3.1"
            $oldLock.dependencies.itlOndemandMcp.url = "https://example.invalid/itl-ondemand-mcp-v0.3.1.exe"
            $oldLock.dependencies.itlOndemandMcp.sha256 = ("b" * 64)
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value ($oldLock | ConvertTo-Json -Depth 10)

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                { Sync-ItlOnDemandMcpDependencyLock } | Should -Throw '*DEPENDENCY_SELECTION_REQUIRED*'
                (Read-DependencyLockManifest).dependencies.itlOndemandMcp.version | Should -Be '0.3.1'
                $selectionPath = Join-Path $tempRoot 'selection.json'
                $selection = @{schemaVersion=1;worktrees=@(@{worktreePath=$tempRoot;decisions=@{itlOndemandMcp='workflow'}})}
                Write-Utf8Text -Path $selectionPath -Value ($selection | ConvertTo-Json -Depth 10)
                $DependencySelectionFile = $selectionPath
                Sync-ItlOnDemandMcpDependencyLock *> $null
                Read-DependencyLockManifest
            }
            $canonical = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $result.dependencies.itlOndemandMcp.version | Should -Be $canonical.dependencies.itlOndemandMcp.version
            $result.dependencies.itlOndemandMcp.url | Should -Be $canonical.dependencies.itlOndemandMcp.url
            $result.dependencies.itlOndemandMcp.sha256 | Should -Be $canonical.dependencies.itlOndemandMcp.sha256
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "rejects a facade lock mismatch and never falls back to an older installed version" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-contract-" + [guid]::NewGuid().ToString("N"))
        $oldInstallRoot = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            $lock = Get-Content -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $lock.dependencies.itlOndemandMcp.version = "0.4.2"
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value ($lock | ConvertTo-Json -Depth 20)
            $installRoot = Join-Path $tempRoot "ondemand"
            New-Item -ItemType Directory -Force -Path (Join-Path $installRoot "0.4.2") | Out-Null
            Set-Content -LiteralPath (Join-Path $installRoot "0.4.2\itl-ondemand-mcp-windows-amd64.exe") -Encoding ASCII -Value "old facade"
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $installRoot, "Process")

            $mismatch = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                try { Get-ItlOnDemandMcpExecutablePath -AllowMissing } catch { $_.Exception.Message }
            }
            $mismatch | Should -Match "DEPENDENCY_SELECTION_REQUIRED"

            $lock.dependencies.itlOndemandMcp.version = $expectedFacadeVersion
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\dependency-lock.json") -Encoding UTF8 -Value ($lock | ConvertTo-Json -Depth 20)
            $resolved = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Get-ItlOnDemandMcpExecutablePath -AllowMissing
            }
            $resolved | Should -Be (Join-Path $installRoot "$expectedFacadeVersion\$($lock.dependencies.itlOndemandMcp.sha256)\itl-ondemand-mcp-windows-amd64.exe")
            $resolved | Should -Not -Match ([regex]::Escape("\0.4.2\"))
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $oldInstallRoot, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "reports a facade contract mismatch as a status warning without throwing" {
        $output = & {
            function Get-ItlOnDemandMcpExecutablePath { throw "ITL_ONDEMAND_FACADE_LOCK_MISMATCH: compatibility='0.4.12' dependencyLock='0.4.8'." }
            Write-ItlOnDemandMcpStatusLines
        } 6>&1 | Out-String

        $output | Should -Match "ITL on-demand MCP facade: warning"
        $output | Should -Match "ITL_ONDEMAND_FACADE_LOCK_MISMATCH"
    }

    It "installs from the cached release asset when the workflow is an installed copy without Git metadata" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-installed-copy-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agents\skills") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow") -Destination (Join-Path $tempRoot ".agents\skills\1c-workflow") -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination (Join-Path $tempRoot "templates") -Recurse -Force
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            $installedHelper = Join-Path $tempRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"

            $result = & {
                . $installedHelper -ProjectRoot $tempRoot -Action help *> $null
                $installRoot = Join-Path $tempRoot "localapp\ondemand"
                function Get-ItlOnDemandMcpInstallRoot { return $installRoot }

                $version = $expectedFacadeVersion
                $assetName = "itl-ondemand-mcp-windows-amd64.exe"
                $cacheBytes = [byte[]](1, 2, 3, 4)
                $sha256 = ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create().ComputeHash($cacheBytes)))).Replace('-', '').ToLowerInvariant()
                $targetDirectory = Join-Path $installRoot $version
                $targetPath = Join-Path $targetDirectory $assetName
                New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null
                [IO.File]::WriteAllBytes($targetPath, $cacheBytes)
                function Get-WorkflowDependencyEntry {
                    param([string]$Name)
                    # The facade fixture pins no relay; other dependencies are absent.
                    if ($Name -cne 'itlOndemandMcp') { return $null }
                    return [pscustomobject]@{
                        version = $version
                        assetName = $assetName
                        url = "https://example.invalid/itl-ondemand-mcp.exe"
                        sha256 = $sha256
                    }
                }

                Install-ItlOnDemandMcp
            }

            $result.path | Should -Be (Join-Path $tempRoot "localapp\ondemand\$expectedFacadeVersion\$($result.sha256)\itl-ondemand-mcp-windows-amd64.exe")
            $result.sha256 | Should -Match '^[a-f0-9]{64}$'
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "downloads the pinned facade through the shared bounded immutable owner" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-shared-download " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agents\skills") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow") -Destination (Join-Path $tempRoot ".agents\skills\1c-workflow") -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination (Join-Path $tempRoot "templates") -Recurse -Force
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'
            $installedHelper = Join-Path $tempRoot ".agents\skills\1c-workflow\scripts\agent-1c.ps1"

            $result = & {
                . $installedHelper -ProjectRoot $tempRoot -Action help *> $null
                $installRoot = Join-Path $tempRoot "Локальные данные\ondemand"
                function Get-ItlOnDemandMcpInstallRoot { return $installRoot }
                $payload = [byte[]](3, 1, 4, 1, 5)
                $sha256 = ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create().ComputeHash($payload)))).Replace('-', '').ToLowerInvariant()
                function Get-WorkflowDependencyEntry {
                    param([string]$Name)
                    # The facade fixture pins no relay; other dependencies are absent.
                    if ($Name -cne 'itlOndemandMcp') { return $null }
                    return [pscustomobject]@{ version = $expectedFacadeVersion; assetName = "itl-ondemand-mcp-windows-amd64.exe"; url = "https://example.invalid/itl-ondemand-mcp.exe"; sha256 = $sha256 }
                }
                $script:OnDemandRequests = 0
                $script:OnDemandPayload = $payload
                function Start-Sleep {}
                function Invoke-WebRequest {
                    param($Uri, $OutFile, $TimeoutSec, [switch]$UseBasicParsing)
                    $script:OnDemandRequests++
                    if ($script:OnDemandRequests -eq 1) { $failure = [Exception]::new("service unavailable"); $failure.Data["StatusCode"] = 503; throw $failure }
                    [IO.File]::WriteAllBytes($OutFile, $script:OnDemandPayload)
                }
                $installed = Install-ItlOnDemandMcp -ForceDownload 3>$null

                $script:OnDemandPayload = [byte[]](9, 9)
                $mismatch = $null
                try { Install-ItlOnDemandMcp -ForceDownload 3>$null } catch { $mismatch = $_.Exception.Message }
                [pscustomobject]@{ installed = $installed; requests = $script:OnDemandRequests; mismatch = $mismatch; payload = $payload }
            }

            $result.requests | Should -Be 3
            [IO.File]::ReadAllBytes([string]$result.installed.path) | Should -Be $result.payload
            $result.mismatch | Should -Match "SHA256 mismatch"
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "does not replace a verified cached facade with a stale source-repository build" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-stale-source-" + [guid]::NewGuid().ToString("N"))
        try {
            $skillRoot = Join-Path $tempRoot ".agents\skills\1c-workflow"
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            & git -C $tempRoot init *> $null
            if ($LASTEXITCODE -ne 0) { throw "Failed to initialize the stale source-build fixture repository." }
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow") -Destination $skillRoot -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination (Join-Path $tempRoot "templates") -Recurse -Force
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'

            $sourceBuild = Join-Path $tempRoot "tools\itl-ondemand-mcp\build\itl-ondemand-mcp-windows-amd64.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $sourceBuild) | Out-Null
            Set-Content -LiteralPath $sourceBuild -Encoding Byte -Value ([byte[]](1, 2, 3))
            $cachedBytes = [byte[]](4, 5, 6, 7)
            $cachedSha256 = ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create().ComputeHash($cachedBytes)))).Replace("-", "").ToLowerInvariant()
            $installedHelper = Join-Path $skillRoot "scripts\agent-1c.ps1"

            $result = & {
                . $installedHelper -ProjectRoot $tempRoot -Action help *> $null
                $installRoot = Join-Path $tempRoot "localapp\ondemand"
                function Get-ItlOnDemandMcpInstallRoot { return $installRoot }
                function Get-WorkflowDependencyEntry {
                    param([string]$Name)
                    # The facade fixture pins no relay; other dependencies are absent.
                    if ($Name -cne 'itlOndemandMcp') { return $null }
                    return [pscustomobject]@{
                        version = $expectedFacadeVersion
                        assetName = "itl-ondemand-mcp-windows-amd64.exe"
                        url = "https://example.invalid/itl-ondemand-mcp.exe"
                        sha256 = $cachedSha256
                    }
                }
                $targetPath = Join-Path $installRoot "$expectedFacadeVersion\$cachedSha256\itl-ondemand-mcp-windows-amd64.exe"
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $targetPath) | Out-Null
                [IO.File]::WriteAllBytes($targetPath, $cachedBytes)
                Install-ItlOnDemandMcp
            }

            $result.sha256 | Should -Be $cachedSha256
            [IO.File]::ReadAllBytes([string]$result.path) | Should -Be $cachedBytes
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "installs an exact source-build facade from a publication candidate without Git metadata" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-publication-candidate-" + [guid]::NewGuid().ToString("N"))
        try {
            $skillRoot = Join-Path $tempRoot ".agents\skills\1c-workflow"
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow") -Destination $skillRoot -Recurse -Force
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates") -Destination (Join-Path $tempRoot "templates") -Recurse -Force
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["kilocode"]}}'

            $sourceBuild = Join-Path $tempRoot "tools\itl-ondemand-mcp\build\itl-ondemand-mcp-windows-amd64.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $sourceBuild) | Out-Null
            $sourceBytes = [byte[]](8, 6, 7, 5, 3, 0, 9)
            [IO.File]::WriteAllBytes($sourceBuild, $sourceBytes)
            $sourceSha256 = (Get-FileHash -LiteralPath $sourceBuild -Algorithm SHA256).Hash.ToLowerInvariant()
            $installedHelper = Join-Path $skillRoot "scripts\agent-1c.ps1"

            $result = & {
                . $installedHelper -ProjectRoot $tempRoot -Action help *> $null
                $installRoot = Join-Path $tempRoot "localapp\ondemand"
                function Get-ItlOnDemandMcpInstallRoot { return $installRoot }
                function Get-WorkflowDependencyEntry {
                    param([string]$Name)
                    # The facade fixture pins no relay; other dependencies are absent.
                    if ($Name -cne 'itlOndemandMcp') { return $null }
                    return [pscustomobject]@{
                        version = $expectedFacadeVersion
                        assetName = "itl-ondemand-mcp-windows-amd64.exe"
                        url = "https://example.invalid/itl-ondemand-mcp.exe"
                        sha256 = $sourceSha256
                    }
                }
                Install-ItlOnDemandMcp
            }

            $result.sha256 | Should -Be $sourceSha256
            [IO.File]::ReadAllBytes([string]$result.path) | Should -Be $sourceBytes
            (Test-Path -LiteralPath (Join-Path $tempRoot ".git")) | Should -BeFalse
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "does not overwrite an identical source-build facade that another project is using" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-shared-binary-" + [guid]::NewGuid().ToString("N"))
        $handle = $null
        try {
            $sourceBuild = Join-Path $RepoRoot "tools\itl-ondemand-mcp\build\itl-ondemand-mcp-windows-amd64.exe"
            if (-not (Test-Path -LiteralPath $sourceBuild -PathType Leaf)) {
                & (Join-Path $RepoRoot "scripts\Build-ItlOnDemandMcp.ps1") -SkipTests | Out-Null
            }
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["opencode"]}}'
            Copy-Item -LiteralPath (Join-Path $RepoRoot "templates\dependency-lock.json") -Destination (Join-Path $tempRoot ".agent-1c\dependency-lock.json")
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $installRoot = Join-Path $tempRoot "shared-ondemand"
                function Get-ItlOnDemandMcpInstallRoot { return $installRoot }
                $entry = Get-DependencyLockEntry -Name "itlOndemandMcp"
                $targetDirectory = Join-Path (Join-Path $installRoot ([string]$entry.version)) ([string]$entry.sha256)
                $targetPath = Join-Path $targetDirectory ([string]$entry.assetName)
                New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null
                Copy-Item -LiteralPath $sourceBuild -Destination $targetPath
                $script:sharedFacadeHandle = [IO.File]::Open($targetPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                Install-ItlOnDemandMcp
            }
            $handle = $script:sharedFacadeHandle
            $result.sha256 | Should -Be ((Get-FileHash -LiteralPath $sourceBuild -Algorithm SHA256).Hash.ToLowerInvariant())
        } finally {
            if ($null -ne $handle) { $handle.Dispose() }
            $script:sharedFacadeHandle = $null
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "writes native stdio facade entries for all ten clients and preserves unrelated config" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-clients-" + [guid]::NewGuid().ToString("N"))
        $fakeExe = Join-Path $tempRoot "itl-ondemand-mcp.exe"
        $savedInstallRoot = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            Set-Content -LiteralPath $fakeExe -Encoding Byte -Value ([byte[]](1, 2, 3))
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'templates') -Destination (Join-Path $tempRoot 'templates') -Recurse
            $fixtureTemplatePath = Join-Path $tempRoot 'templates/dependency-lock.json'
            $fixtureTemplate = Get-Content -LiteralPath $fixtureTemplatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $fixtureTemplate.dependencies.itlOndemandMcp.sha256 = (Get-FileHash -LiteralPath $fakeExe -Algorithm SHA256).Hash.ToLowerInvariant()
            $relayBytes = [byte[]](4, 5, 6)
            $relaySha = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($relayBytes))).Replace("-", "").ToLowerInvariant()
            $fixtureTemplate.dependencies.itlOndemandRelay.sha256 = $relaySha
            $relayExe = Join-Path $tempRoot "cache\relay\v1\$relaySha\itl-ondemand-relay-windows-amd64.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $relayExe) | Out-Null
            [IO.File]::WriteAllBytes($relayExe, $relayBytes)
            Set-Content -LiteralPath $fixtureTemplatePath -Encoding UTF8 -Value ($fixtureTemplate | ConvertTo-Json -Depth 30)
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $fakeExe, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", (Join-Path $tempRoot "cache\ondemand"), "Process")
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                foreach ($client in @("codex", "kilocode", "claude-code", "cursor", "opencode", "kimi", "qwen", "command-code", "cline", "pi")) {
                    $adapter = Get-ItlClientAdapter -Client $client
                    $path = Join-Path $tempRoot $adapter.mcpPath
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
                    if ($client -eq "codex") {
                        Set-Content -LiteralPath $path -Encoding UTF8 -Value "# unrelated-setting`nmodel = `"keep`"`n"
                    } else {
                        $container = [string]$adapter.mcpContainer
                        Set-Content -LiteralPath $path -Encoding UTF8 -Value (([ordered]@{ keep = "value"; $container = [ordered]@{ custom = [ordered]@{ url = "https://example.invalid" }; legacyBranch = [ordered]@{ url = "http://127.0.0.1:9999/mcp"; managedBy = "itl-branch-mcp" } } } | ConvertTo-Json -Depth 8))
                    }
                    Remove-ItlLegacyBranchMcpEntries -Client $client
                    Write-ItlOnDemandMcpClientConfig -Client $client | Out-Null
                }
            }

            $codex = Get-Content -LiteralPath (Join-Path $tempRoot ".codex\config.toml") -Raw -Encoding UTF8
            $codex | Should -Match 'model = "keep"'
            $codex | Should -Match '\[mcp_servers\."itl-roctup-data"\]'
            $codex | Should -Match ([regex]::Escape($relayExe.Replace('\', '\\')))
            $codex | Should -Match 'tool_timeout_sec = 600'
            $codex | Should -Match '(?s)\[mcp_servers\."itl-vanessa-ui"\](?:(?!\[mcp_servers\.).)*tool_timeout_sec = 11400'
            $codex | Should -Match '"--server"'
            $codex | Should -Not -Match ([regex]::Escape($fakeExe.Replace('\', '\\')))
            # The facade launch the relay serves keeps the gateway surface.
            $descriptor = Get-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\ondemand\launch\itl-vanessa-ui.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $descriptor.facadePath | Should -Be $fakeExe
            @($descriptor.args) | Should -Contain "vanessa-ui"
            @($descriptor.args) | Should -Contain "--surface"
            @($descriptor.args) | Should -Contain "gateway"

            foreach ($case in @(
                [pscustomobject]@{ client = "kilocode"; path = ".kilo\kilo.json"; container = "mcp"; local = $true },
                [pscustomobject]@{ client = "opencode"; path = "opencode.json"; container = "mcp"; local = $true },
                [pscustomobject]@{ client = "claude-code"; path = ".mcp.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "cursor"; path = ".cursor\mcp.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "kimi"; path = ".kimi-code\mcp.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "qwen"; path = ".qwen\settings.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "command-code"; path = ".mcp.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "cline"; path = ".cline\mcp.json"; container = "mcpServers"; local = $false },
                [pscustomobject]@{ client = "pi"; path = ".pi\mcp.json"; container = "mcpServers"; local = $false; pi = $true }
            )) {
                $config = Get-Content -LiteralPath (Join-Path $tempRoot $case.path) -Raw -Encoding UTF8 | ConvertFrom-Json
                $config.keep | Should -Be "value"
                $config.($case.container).custom.url | Should -Be "https://example.invalid"
                @($config.($case.container).PSObject.Properties.Name) | Should -Not -Contain "legacyBranch"
                $entry = $config.($case.container).'itl-vanessa-ui'
                if ($case.local) {
                    $entry.type | Should -Be "local"
                    @($entry.command)[0] | Should -Be $relayExe
                    $entry.timeout | Should -Be 11400000
                    $config.($case.container).'itl-roctup-data'.timeout | Should -Be 600000
                    @($entry.command) | Should -Contain "--server"
                    @($entry.command) | Should -Contain "itl-vanessa-ui"
                } elseif ($case.PSObject.Properties.Name -contains "pi" -and $case.pi) {
                    $entry.transport | Should -Be "stdio"
                    $entry.lifecycle | Should -Be "eager"
                    $entry.command | Should -Be $relayExe
                    @($entry.args) | Should -Contain "--server"
                    @($entry.args) | Should -Contain "itl-vanessa-ui"
                } else {
                    $entry.command | Should -Be $relayExe
                    @($entry.args) | Should -Contain "--server"
                    @($entry.args) | Should -Contain "itl-vanessa-ui"
                }
                @($config.($case.container).PSObject.Properties.Name) | Should -Contain "itl-roctup-data"
            }
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $null, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $savedInstallRoot, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # B3-alt: with a pinned relay a facade-only change rewrites the launch
    # descriptor, never the client entry, so the client needs no restart.
    It "points client entries at the pinned relay and keeps them stable when only the facade changes" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl ondemand relay Проект " + [guid]::NewGuid().ToString("N"))
        $savedInstallRoot = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", "Process")
        $savedRelaySource = [Environment]::GetEnvironmentVariable("ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["claude-code"]}}'
            $facade = Join-Path $tempRoot "facade one\itl-ondemand-mcp.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $facade) | Out-Null
            Set-Content -LiteralPath $facade -Encoding Byte -Value ([byte[]](1, 2, 3))
            $installRoot = Join-Path $tempRoot "cache\ondemand"
            $relayBytes = [byte[]](4, 5, 6)
            $relaySha = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($relayBytes))).Replace("-", "").ToLowerInvariant()
            $relay = Join-Path $tempRoot "cache\relay\v1\$relaySha\itl-ondemand-relay-windows-amd64.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $relay) | Out-Null
            [IO.File]::WriteAllBytes($relay, $relayBytes)
            Copy-Item -LiteralPath (Join-Path $RepoRoot 'templates') -Destination (Join-Path $tempRoot 'templates') -Recurse
            $templatePath = Join-Path $tempRoot 'templates/dependency-lock.json'
            $writeLock = {
                param([string]$FacadePath, [string]$RelayUrl)
                $template = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8 | ConvertFrom-Json
                $template.dependencies.itlOndemandMcp.sha256 = (Get-FileHash -LiteralPath $FacadePath -Algorithm SHA256).Hash.ToLowerInvariant()
                $template.dependencies | Add-Member -Force -NotePropertyName itlOndemandRelay -NotePropertyValue ([pscustomobject]@{
                    version = "1.0.0"; releaseTag = "itl-ondemand-relay-v1.0.0"; assetName = "itl-ondemand-relay-windows-amd64.exe"
                    url = $RelayUrl; sha256 = $relaySha; os = "windows"; arch = "amd64"; source = "workflow release asset" })
                Set-Content -LiteralPath $templatePath -Encoding UTF8 -Value ($template | ConvertTo-Json -Depth 30)
                [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $FacadePath, "Process")
            }
            & $writeLock $facade "https://github.com/xmentosx/1c-agent-workflow/releases/download/itl-ondemand-relay-v1.0.0/itl-ondemand-relay-windows-amd64.exe"
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $installRoot, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE", $null, "Process")
            $configPath = Join-Path $tempRoot ".mcp.json"
            $descriptorPath = Join-Path $tempRoot ".agent-1c\mcp\ondemand\launch\itl-vanessa-ui.json"

            & { . $HelperPath -ProjectRoot $tempRoot -Action help *> $null; Write-ItlOnDemandMcpClientConfig -Client "claude-code" | Out-Null }
            $entry = (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json).mcpServers.'itl-vanessa-ui'
            $entry.command | Should -Be $relay
            @($entry.args) | Should -Be @("--project-root", [IO.Path]::GetFullPath($tempRoot), "--server", "itl-vanessa-ui")
            $descriptor = Get-Content -LiteralPath $descriptorPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $descriptor.family | Should -Be "vanessa-ui"
            $descriptor.facadePath | Should -Be $facade
            $descriptor.facadeSha256 | Should -Be (Get-FileHash -LiteralPath $facade -Algorithm SHA256).Hash.ToLowerInvariant()
            @($descriptor.args) | Should -Contain "--catalog"
            @($descriptor.args) | Should -Contain "gateway"
            Test-Path -LiteralPath (Join-Path $tempRoot ".agent-1c\mcp\ondemand\launch\itl-roctup-data.json") | Should -BeTrue
            $configBefore = [IO.File]::ReadAllBytes($configPath)

            $nextFacade = Join-Path $tempRoot "facade two\itl-ondemand-mcp.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $nextFacade) | Out-Null
            Set-Content -LiteralPath $nextFacade -Encoding Byte -Value ([byte[]](7, 8, 9))
            & $writeLock $nextFacade "https://github.com/xmentosx/1c-agent-workflow/releases/download/itl-ondemand-relay-v1.0.0/itl-ondemand-relay-windows-amd64.exe"
            $changes = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                # The change register is shared by this test file; count only this write.
                $script:ItlClientMcpSemanticChanges = [ordered]@{}
                Write-ItlOnDemandMcpClientConfig -Client "claude-code" | Out-Null
                @(Get-ItlClientMcpSemanticChanges)
            }
            @($changes).Count | Should -Be 0
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) | Should -Be ([Convert]::ToBase64String($configBefore))
            $descriptor = Get-Content -LiteralPath $descriptorPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $descriptor.facadePath | Should -Be $nextFacade
            $descriptor.facadeSha256 | Should -Be (Get-FileHash -LiteralPath $nextFacade -Algorithm SHA256).Hash.ToLowerInvariant()

            # One configuration mode: no relay means no entries, never direct ones.
            Remove-Item -LiteralPath $relay -Force
            & $writeLock $nextFacade ""
            & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                Write-ItlOnDemandMcpClientConfig -Client "claude-code" -PlanOnly | Should -BeNullOrEmpty
                { Install-ItlOnDemandRelay } | Should -Throw "*ITL_ONDEMAND_RELAY_URL_MISSING*"
            }
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) | Should -Be ([Convert]::ToBase64String($configBefore))
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_EXE", $null, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_MCP_INSTALL_ROOT", $savedInstallRoot, "Process")
            [Environment]::SetEnvironmentVariable("ITL_ONDEMAND_RELAY_SOURCE_BUILD_EXE", $savedRelaySource, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keeps backend broker actions private and removes legacy public MCP control" {
        $entrypoint = Get-Content -LiteralPath $HelperPath -Raw -Encoding UTF8
        $entrypoint | Should -Match 'InternalOnDemandOperation'
        $entrypoint | Should -Match 'Invoke-ItlOnDemandBackendBroker'
        foreach ($action in @("install-roctup-mcp", "update-roctup-mcp", "start-roctup-mcp", "stop-roctup-mcp", "roctup-mcp-status", "install-vanessa-mcp", "start-vanessa-mcp", "stop-vanessa-mcp", "vanessa-mcp-status")) {
            $entrypoint | Should -Not -Match ('"' + [regex]::Escape($action) + '"')
        }
        $vanessa = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.vanessa.ps1") -Raw -Encoding UTF8
        foreach ($functionName in @("Start-VanessaMcp", "Stop-VanessaMcp", "Show-VanessaMcpStatus", "Resolve-VanessaMcpPort")) {
            $vanessa | Should -Not -Match ("function " + [regex]::Escape($functionName) + "\s*\{")
        }
        $vanessa | Should -Match 'function Get-VanessaMcpRuntimeInfo\s*\{'
        $vanessa | Should -Match 'function Stop-VanessaMcpForState\s*\{'
    }

    It "does not reacquire the runtime lock from nested facade broker operations" {
        $tokens = $null
        $parseErrors = $null
        $entrypointAst = [Management.Automation.Language.Parser]::ParseFile($HelperPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors) | Should -BeNullOrEmpty
        $operationParameter = @($entrypointAst.ParamBlock.Parameters | Where-Object {
            $_.Name.VariablePath.UserPath -eq "InternalOnDemandOperation"
        })
        $operationParameter.Count | Should -Be 1
        $validateSet = @($operationParameter[0].Attributes | Where-Object {
            $_.TypeName.Name -eq "ValidateSet"
        })
        $validateSet.Count | Should -Be 1
        $brokerOperations = @($validateSet[0].PositionalArguments | ForEach-Object { [string]$_.Value } | Where-Object { $_ })
        $brokerOperations | Should -Contain "mark-running"

        foreach ($operation in @($brokerOperations | Where-Object { $_ -ne "stop-all" })) {
            $action = "internal-ondemand-$operation"
            Test-Agent1cActionRequiresLifecycleLock -RequestedAction $action | Should -BeFalse -Because "$action runs inside the facade-owned runtime lease"
        }
        Test-Agent1cActionRequiresLifecycleLock -RequestedAction "internal-ondemand-stop-all" | Should -BeTrue
    }

    It "exposes execution planning without legacy recovery operations" {
        $tokens = $null; $parseErrors = $null
        $entrypointAst = [Management.Automation.Language.Parser]::ParseFile($HelperPath, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors) | Should -BeNullOrEmpty
        $operationParameter = @($entrypointAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'InternalOnDemandOperation' })[0]
        $operations = @($operationParameter.Attributes | Where-Object TypeName -Match ValidateSet | ForEach-Object PositionalArguments | ForEach-Object { [string]$_.Value })
        $operations | Should -Contain 'execution-plan'
        $operations | Should -Not -Contain 'access-plan'
        $operations | Should -Not -Contain 'recover-stop'
    }

    It "does not interpret legacy database ownership environment" {
        $savedLegacy = $env:ITL_DATABASE_ACCESS_CONTEXT
        try {
            $env:ITL_DATABASE_ACCESS_CONTEXT = '{"schemaVersion":1,"proof":{"token":"stale-secret"}}'
            $text = Get-Content -LiteralPath (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.ondemand-mcp.ps1') -Raw -Encoding UTF8
            $text | Should -Not -Match 'ITL_DATABASE_ACCESS_CONTEXT'
            $text | Should -Not -Match 'ITL_INFOBASE_ACCESS_LEASE'
        } finally { $env:ITL_DATABASE_ACCESS_CONTEXT = $savedLegacy }
    }

    It "does not turn absent idle runtime state into an execution gate" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl absent idle runtime путь " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $lines = @(& {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                function Read-ItlOnDemandRuntimeState { return $null }
                function Remove-ItlOnDemandOrphanPortLeases { @([pscustomobject]@{family='vanessa-mcp';port=48101}) }
                $instance = 'a' * 32
                Invoke-ItlOnDemandBackendBroker -Operation stop -Family vanessa-ui -InstanceId $instance
            })
            $marker = [string](@($lines | Where-Object { [string]$_ -like 'ITL_ONDEMAND_RESULT=*' })[-1])
            $result = $marker.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json
            $result.status | Should -Be 'stopped'
            $result.status | Should -BeIn @('stopped','already-stopped')
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "confirms stop of a <Registration> recovery candidate without the original launch proof" -ForEach @(
        @{Registration='never-registered'},@{Registration='registered'}
    ) {
        param($Registration)
        # Observed 2026-11-08: a failed recover left the candidate id in every
        # later stop; demanding the original proof for it retained the guard forever.
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl candidate stop путь " + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $outcome = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $script:calls = [Collections.Generic.List[string]]::new()
                $script:candidateRegistration = $Registration
                function Read-ItlOnDemandExecutionInvocation {
                    [pscustomobject]@{plan=[pscustomobject]@{family='roctup'};expectedBackend=[pscustomobject]@{instanceId=('a'*32);pid=101;port=9874;nativeLaunchProof=[pscustomobject]@{instanceId=('a'*32);pid=101}}}
                }
                function Confirm-ItlOnDemandExecutionInvocation { $null }
                function Read-ItlOnDemandRuntimeState {
                    if ($script:candidateRegistration -eq 'registered') { [pscustomobject]@{instanceId=('b'*32);pid=103;port=9875} }
                }
                function Remove-ItlOnDemandOrphanPortLeases { param($Family,$InstanceId) $script:calls.Add("orphan-$InstanceId"); @() }
                function Stop-ItlOnDemandBackendInstance {
                    param($Family,$InstanceId,[switch]$StrictOwnership,$LaunchProof,$ExpectedRuntimeState)
                    $script:calls.Add("stop-$InstanceId-expected=$($null -ne $ExpectedRuntimeState)-proof=$($null -ne $LaunchProof)")
                    [pscustomobject]@{status='stopped';family=$Family;instanceId=$InstanceId}
                }
                $lines = @(Invoke-ItlOnDemandBackendBroker -Operation stop -Family roctup -InstanceId ('b'*32) -CatalogSha256 ('c'*64) -ExpectedPid -1 -ExpectedPort 0)
                [pscustomobject]@{lines=$lines;calls=$script:calls.ToArray()}
            }
            $marker = [string](@($outcome.lines | Where-Object { [string]$_ -like 'ITL_ONDEMAND_RESULT=*' })[-1])
            ($marker.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json).status | Should -Be 'stopped'
            $expectedCalls = @(if ($Registration -eq 'never-registered') { 'orphan-' + ('b'*32) }) + @('stop-' + ('b'*32) + '-expected=False-proof=False')
            @($outcome.calls) | Should -Be $expectedCalls
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "keys ports by family, project, worktree, branch, and client instance" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-keys-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $first = [pscustomobject]@{ stateProjectRoot = $tempRoot; worktreePath = (Join-Path $tempRoot 'wt-a'); safeDevBranchName = 'branch-a' }
                $second = [pscustomobject]@{ stateProjectRoot = $tempRoot; worktreePath = (Join-Path $tempRoot 'wt-b'); safeDevBranchName = 'branch-b' }
                [pscustomobject]@{
                    roctupA = Get-ItlOnDemandPortKey -Family roctup -State $first -InstanceId client-a
                    roctupB = Get-ItlOnDemandPortKey -Family roctup -State $first -InstanceId client-b
                    roctupOtherBranch = Get-ItlOnDemandPortKey -Family roctup -State $second -InstanceId client-a
                    vanessaA = Get-ItlOnDemandPortKey -Family 'vanessa-ui' -State $first -InstanceId client-a
                }
            }
            $result.roctupA | Should -Match '^roctup-mcp:'
            $result.vanessaA | Should -Match '^vanessa-mcp:'
            $result.roctupA | Should -Match '\|instance=client-a$'
            @($result.roctupA, $result.roctupB, $result.roctupOtherBranch, $result.vanessaA | Sort-Object -Unique).Count | Should -Be 4
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'binds on-demand Vanessa projectpath to each actual normalized checkout across repeated setup' {
        foreach ($suffix in @('первый checkout', 'второй checkout')) {
            $root = Join-Path $TestDrive $suffix
            New-Item -ItemType Directory -Path (Join-Path $root '.agent-1c') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $root '.agent-1c/project.json') -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            & {
                . $HelperPath -ProjectRoot (Join-Path $root '.') -Action help *> $null
                $state = [pscustomobject]@{ infoBaseKind = 'file'; devBranchInfoBasePath = (Join-Path $root 'база'); stateProjectRoot = 'C:\unrelated'; worktreePath = 'C:\unrelated' }
                foreach ($iteration in 1..2) {
                    $path = New-ItlOnDemandVanessaParamsFile -State $state -InstanceId ('b' * 32) -TestClientPort 48177 -VanessaVersion '1.2.043.28' -User '' -Password ''
                    $params = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
                    $params.projectpath | Should -Be (Get-FullPathNormalized $root)
                    $params.projectpath | Should -Not -Match 'unrelated'
                }
            }
        }
    }

    It "creates a private Vanessa profile with a separately leased TestClient port and silent VanessaExt setup" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-vanessa-profile-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $state = [pscustomobject]@{
                    infoBaseKind = "file"
                    devBranchInfoBasePath = (Join-Path $tempRoot "branch-ib")
                    stateProjectRoot = $tempRoot
                    worktreePath = $tempRoot
                    safeDevBranchName = "itldev/test"
                }
                $path = New-ItlOnDemandVanessaParamsFile -State $state -InstanceId ("a" * 32) -TestClientPort 48177 -VanessaVersion "1.2.043.28"
                $params = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
                $clientsKey = ConvertFrom-Utf8Base64 "0JrQu9C40LXQvdGC0KLQtdGB0YLQuNGA0L7QstCw0L3QuNGP"
                $profilesKey = ConvertFrom-Utf8Base64 "0JTQsNC90L3Ri9C10JrQu9C40LXQvdGC0L7QstCi0LXRgdGC0LjRgNC+0LLQsNC90LjRjw=="
                $nameKey = ConvertFrom-Utf8Base64 "0JjQvNGP"
                $portKey = ConvertFrom-Utf8Base64 "0J/QvtGA0YLQl9Cw0L/Rg9GB0LrQsNCi0LXRgdGC0JrQu9C40LXQvdGC0LA="
                $profile = @($params.$clientsKey.$profilesKey)[0]
                [pscustomobject]@{
                    path = $path
                    useaddin = $params.useaddin
                    screenshotAddin = $params.useaddinforscreencapture
                    failClosed = $params.QuitIfSilentInstallationAddinFails
                    disableLegacyProfiles = $params.DisableLoadTestClientsTable
                    useEditor = $params.UseEditor
                    useVanessaEditor = $params.usevanessaeditor
                    soundNotification = $params.soundnotificationwhenscriptends
                    sleepUsingPing = $params.dosleepusingping
                    name = $profile.$nameKey
                    port = $profile.$portKey
                    range = Get-ItlOnDemandVanessaTestClientPortRange
                    portKey = Get-ItlOnDemandVanessaTestClientPortKey -State $state -InstanceId ("a" * 32)
                    agentLaunch = $params.dopparams.ITLAgentLaunch
                    channelRoot = [string]$params.dopparams.ITLClientCodeChannelRoot
                    expectedChannelRoot = Get-ItlOnDemandVanessaClientCodeRoot -InstanceId ("a" * 32)
                    runtimeRecords = @(Get-ItlOnDemandRuntimeRecordFiles -RuntimeRoot (Get-ItlOnDemandRuntimeRoot) | ForEach-Object Name)
                }
            }
            $result.agentLaunch | Should -BeTrue
            $result.channelRoot | Should -Be $result.expectedChannelRoot
            Test-Path -LiteralPath $result.channelRoot -PathType Container | Should -BeTrue
            # Channel JSON files are never enumerated as on-demand runtime records.
            $result.channelRoot.StartsWith((Join-Path $tempRoot ".agent-1c\mcp\ondemand"), [StringComparison]::OrdinalIgnoreCase) | Should -BeFalse
            $result.runtimeRecords | Should -BeNullOrEmpty
            $result.useaddin | Should -BeTrue
            $result.screenshotAddin | Should -BeTrue
            $result.failClosed | Should -BeTrue
            $result.disableLegacyProfiles | Should -BeTrue
            $result.useEditor | Should -BeTrue
            $result.useVanessaEditor | Should -BeTrue
            $result.soundNotification | Should -BeFalse
            $result.sleepUsingPing | Should -BeFalse
            $result.name | Should -Be "itl-ondemand"
            $result.port | Should -Be 48177
            $result.range.start | Should -Be 48151
            $result.range.end | Should -Be 48250
            $result.portKey | Should -Match '^vanessa-mcp-testclient:'

            $broker = Get-Content -LiteralPath (Join-Path $RepoRoot ".agents\skills\1c-workflow\scripts\lib\agent-1c.ondemand-mcp.ps1") -Raw -Encoding UTF8
            $broker | Should -Match 'QuietInstallVanessaExt;DisableFirstRunHelper;UseEditor=true;usevanessaeditor=true'
            $broker | Should -Match 'ITL_VANESSA_UNSAFE_ACTION_PROTECTION_UNCONFIRMED'
            $broker | Should -Match 'function Ensure-ItlOnDemandVanessaTestClient'
            $broker | Should -Match '(?s)Start-EnterpriseBackground.*?-InfoBasePath \$serviceInfoBase\.path.*?-UseTestManager'
            $broker | Should -Match 'managerInfoBasePath = \$\(if \(\$Family -eq "vanessa-ui"\) \{ \[string\]\$serviceInfoBase\.path \}'
            $broker | Should -Match 'infoBasePath = \[string\]\$state\.devBranchInfoBasePath'
            $broker | Should -Match 'Start-EnterpriseBackground[\s\S]*-UseTestClient[\s\S]*-TestClientPort'
            $broker | Should -Not -Match 'Assert-VanessaTestClientCapacity'
            $broker | Should -Match 'testClientProcessStartTime'
            $broker | Should -Match 'schemaVersion\s*=\s*4'
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'keeps ROCTUP failure observations before cleanup, including early exit and diagnostic write failure' {
        foreach ($case in @('running', 'exited', 'identity-error', 'launch-error', 'write-error')) {
            $actual = & {
                $savedRoot = $script:ProjectRoot
                $script:ProjectRoot = Join-Path $TestDrive ('ROCTUP Проба ' + $case)
                $root = $script:ProjectRoot
                $script:cleanupCalls = 0; $script:identityCalls = 0; $script:observedBeforeStop = $null; $script:roctupLaunches = 0
                $script:launchProcess = [pscustomobject]@{ Id = 76001; StartTime = [datetime]'2026-10-15T08:00:00Z'; HasExited = ($case -eq 'exited'); ExitCode = 17 }
                $script:launchProcess | Add-Member ScriptMethod Refresh { }
                function Read-ItlOnDemandRuntimeState { $null }
                function Read-CurrentDevBranchStateForRoctupMcp { [pscustomobject]@{ devBranchInfoBasePath = (Join-Path $root 'База 1'); infoBaseKind = 'file' } }
                function Assert-DevBranchApplicationReady { param($State) $State }
                function Get-ItlOnDemandPortFamily { 'roctup-mcp' }
                function Get-ItlOnDemandPortKey { 'roctup-key' }
                function Install-RoctupMcpArtifact { [pscustomobject]@{path='fixture.epf';version='v1.7.1'} }
                function Get-RoctupMcpPortRange { [pscustomobject]@{start=48000;end=48010} }
                function New-ItlManagedPortLeaseToken { 'private-lease-secret' }
                function Resolve-ItlManagedPortLease { [pscustomobject]@{port=48001;leaseToken='private-lease-secret'} }
                function Get-RoctupMcpUrl { 'http://127.0.0.1:48001/mcp' }
                function Start-EnterpriseBackground {
                    $script:roctupLaunches++
                    if ($case -eq 'launch-error') { throw 'original launch failure' }
                    $log = Join-Path $root 'Журнал 1С.log'
                    Write-Utf8Text -Path $log -Value ''
                    [pscustomobject]@{process=$script:launchProcess;logPath=$log;executablePath='C:\platform\1cv8c.exe'}
                }
                function Get-Process {
                    $script:identityCalls++
                    if ($script:identityCalls -eq 1) {
                        if ($case -eq 'identity-error') { throw 'original identity failure' }
                        return $script:launchProcess
                    }
                    return $null
                }
                function Resolve-Agent1cFullPath { param($Path) $Path }
                function Write-ItlOnDemandRuntimeState { }
                function Set-ItlOnDemandManagedPortLeaseStatus { }
                function Wait-RoctupMcpPort { param($Port,$TimeoutSeconds) if ($TimeoutSeconds -ne 30) { throw 'changed timeout' }; $false }
                function Test-TcpPortOpen { $false }
                function Stop-Process {
                    $files = @(Get-ChildItem -LiteralPath (Join-Path $root 'logs/1c') -Filter 'roctup-startup-failure-*.json' -ErrorAction SilentlyContinue)
                    if ($files.Count) { $script:observedBeforeStop = Read-Utf8Text $files[0].FullName | ConvertFrom-Json }
                    $script:launchProcess.HasExited = $true
                }
                function Start-Sleep { }
                function Stop-ItlOnDemandBackendInstance { $script:cleanupCalls++ }
                if ($case -eq 'write-error') { function Write-Utf8TextAtomic { throw 'diagnostic write denied' } }
                $message = ''
                try { Start-ItlOnDemandBackendInstance -Family roctup -InstanceId ('a'*32) -CatalogSha256 ('b'*64) | Out-Null }
                catch { $message = $_.Exception.Message }
                finally { $script:ProjectRoot = $savedRoot }
                $files = @(Get-ChildItem -LiteralPath (Join-Path $root 'logs/1c') -Filter 'roctup-startup-failure-*.json' -ErrorAction SilentlyContinue)
                [pscustomobject]@{message=$message;before=$script:observedBeforeStop;files=$files;cleanup=$script:cleanupCalls;process=$script:launchProcess;launches=$script:roctupLaunches}
            }
            $actual.cleanup | Should -Be 1
            # Only a Vanessa backend that exited early is launched again.
            $actual.launches | Should -Be 1
            if ($case -eq 'write-error') {
                $actual.message | Should -Match 'did not open port.*Diagnostic could not be saved: diagnostic write denied'
                $actual.files.Count | Should -Be 0
                continue
            }
            $actual.files.Count | Should -Be 1
            $json = Read-Utf8Text $actual.files[0].FullName
            $json | Should -Not -Match 'private-lease-secret|portLeaseToken|commandLine|environment'
            $record = $json | ConvertFrom-Json
            $record.capturedBeforeCleanup | Should -BeTrue
            $record.infoBasePath | Should -Match 'ROCTUP Проба .*База 1'
            if ($case -eq 'launch-error') {
                $actual.message | Should -Match '^original launch failure.*stage=launch'
                $record.process.state | Should -Be 'unknown'
                $record.process.pid | Should -BeNullOrEmpty
            } else {
                $actual.before.process.pid | Should -Be 76001
                $record.log.status | Should -Be 'empty'
                if ($case -eq 'exited') { $record.process.state | Should -Be 'exited'; $record.process.exitCode | Should -Be 17 }
                else { $record.process.state | Should -Be 'running'; $record.process.exitCode | Should -BeNullOrEmpty }
                $actual.process.HasExited | Should -BeTrue
                if ($case -eq 'identity-error') { $actual.message | Should -Match '^original identity failure.*stage=process-identity' }
                else { $actual.message | Should -Match '^roctup on-demand MCP did not open port.*stage=port-readiness' }
            }
        }
    }

    It 'observes the original exited native Process without invoking its invalid string conversion' {
        & {
            $savedRoot = $script:ProjectRoot
            $script:ProjectRoot = Join-Path $TestDrive 'ROCTUP Завершенный процесс'
            $child = $null
            try {
                $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path, '-NoProfile -Command exit 17')
                $start.UseShellExecute = $false; $start.CreateNoWindow = $true
                $child = [Diagnostics.Process]::Start($start)
                $child.WaitForExit(10000) | Should -BeTrue
                $log = Join-Path $script:ProjectRoot 'Журнал открыт.log'
                Write-Utf8Text $log 'Ошибка запуска 1С'
                $writer = [IO.FileStream]::new($log, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
                try {
                    $launch = [pscustomobject]@{ process=$child;logPath=$log;executablePath=$start.FileName }
                    $message = Write-ItlOnDemandStartupFailureDiagnostic -InstanceId ('d'*32) -LaunchResult $launch -StartedAt (Get-Date) -Stage port-readiness -StartupMessage 'original'
                    $record = Read-Utf8Text (($message -split 'Diagnostic: ',2)[1]) | ConvertFrom-Json
                    $record.process.pid | Should -Be $child.Id
                    $record.process.state | Should -Be 'exited'
                    $record.process.exitCode | Should -Be 17
                    $record.log.status | Should -Be 'read'
                    $record.log.excerpt | Should -Be 'Ошибка запуска 1С'
                } finally { $writer.Dispose() }
            } finally {
                if ($null -ne $child) { $child.Dispose() }
                $script:ProjectRoot = $savedRoot
            }
        }
    }

    It 'bounds and redacts startup log observations and distinguishes missing unreadable and unknown data' {
        & {
            $savedRoot = $script:ProjectRoot
            $script:ProjectRoot = Join-Path $TestDrive 'Диагностика ROCTUP'
            function Test-TcpPortOpen { throw 'port observation unavailable' }
            try {
                $state = [pscustomobject]@{ infoBaseKind='file';devBranchInfoBasePath='C:\База с пробелом' }
                $log = Join-Path $script:ProjectRoot 'Лог 1С.log'
                foreach ($status in @('read','missing','unreadable','unknown')) {
                    if ($status -eq 'read') { Write-Utf8Text -Path $log -Value ('пароль-secret;' + ('Текст '*2000)) }
                    if ($status -eq 'missing') { Remove-Item -LiteralPath $log }
                    if ($status -eq 'unreadable') { [IO.File]::WriteAllBytes($log,[byte[]]@(255,255,255)) }
                    $launch = if ($status -eq 'unknown') { $null } else { [pscustomobject]@{logPath=$log;executablePath='1cv8c.exe';process=$null} }
                    $summary = Write-ItlOnDemandStartupFailureDiagnostic -InstanceId ('c'*32) -State $state -LaunchResult $launch -Port 6003 -Stage launch -StartedAt (Get-Date) -StartupMessage 'original пароль-secret error' -Password 'пароль-secret'
                    $path = ($summary -split 'Diagnostic: ',2)[1]
                    $raw = Read-Utf8Text $path
                    $record = $raw | ConvertFrom-Json
                    $record.log.status | Should -Be $status
                    $record.process.state | Should -Be 'unknown'
                    $record.portState | Should -Be 'unknown'
                    $record.process.pid | Should -BeNullOrEmpty
                    $raw | Should -Not -Match 'пароль-secret'
                    $record.startupMessage | Should -Be 'original [redacted] error'
                    $record.infoBasePath | Should -Be 'C:\База с пробелом'
                    $raw.Length | Should -BeLessThan 10000
                    if ($status -eq 'read') { $record.log.truncated | Should -BeTrue; $record.log.excerpt.Length | Should -BeLessOrEqual 4096 }
                }
            } finally { $script:ProjectRoot = $savedRoot }
        }
    }

    It 'records a Vanessa backend that exited before its port and launches it once more' {
        # PM5 itldev/branch8, 2026-11-08: the TESTMANAGER on the Vanessa service
        # infobase exited about a second after start; a repeated command worked.
        foreach ($case in @('second-ready', 'second-exited')) {
            $actual = & {
                $savedRoot = $script:ProjectRoot
                $savedLocal = $env:LOCALAPPDATA
                $script:ProjectRoot = Join-Path $TestDrive ('Vanessa Проба ' + $case)
                $root = $script:ProjectRoot
                $serviceBase = Join-Path $root 'Сервисная база'
                New-Item -ItemType Directory -Force -Path (Join-Path $serviceBase '1Cv8Log') | Out-Null
                $env:LOCALAPPDATA = Join-Path $root 'Локальный профиль'
                $dumpRoot = Join-Path $env:LOCALAPPDATA '1C\1cv8\dumps'
                New-Item -ItemType Directory -Force -Path $dumpRoot | Out-Null
                $staleDump = Join-Path $dumpRoot 'old.mdmp'
                Write-Utf8Text -Path $staleDump -Value 'old'
                (Get-Item -LiteralPath $staleDump).LastWriteTimeUtc = [datetime]'2020-01-01T00:00:00Z'
                $script:launches = @(); $script:cleanupCalls = 0
                function Read-ItlOnDemandRuntimeState { $null }
                function Read-CurrentDevBranchStateForRoctupMcp { [pscustomobject]@{ devBranchInfoBasePath = (Join-Path $root 'База ветки'); infoBaseKind = 'file'; unsafeActionProtectionConfirmed = $true } }
                function Assert-DevBranchApplicationReady { param($State) $State }
                function Ensure-VanessaMcpInstalled {
                    param($State, $ServiceAdmissionPlan, [ref]$PreparedServiceInfoBase)
                    $PreparedServiceInfoBase.Value = [pscustomobject]@{ path = $serviceBase; kind = 'file'; user = 'manager'; password = 'пароль-secret' }
                    $State
                }
                function Ensure-ProjectTestsReady { param($State) $State }
                function Ensure-VanessaAutomationReady { [pscustomobject]@{ version = '1.2.3'; epfPath = 'vanessa.epf'; downstreamRevision = 'r1'; archiveSha256 = 'a'; epfSha256 = 'e' } }
                function Get-ItlOnDemandPortFamily { 'vanessa-mcp' }
                function Get-ItlOnDemandPortKey { 'vanessa-key' }
                function Get-VanessaMcpPortRange { [pscustomobject]@{ start = 48100; end = 48110 } }
                function Get-ItlOnDemandVanessaTestClientPortKey { 'vanessa-mcp-testclient:key' }
                function Get-ItlOnDemandVanessaTestClientPortRange { [pscustomobject]@{ start = 48151; end = 48160 } }
                function New-ItlManagedPortLeaseToken { 'private-lease-secret' }
                function Resolve-ItlManagedPortLease { param($Family) [pscustomobject]@{ port = $(if ($Family -eq 'vanessa-mcp') { 48101 } else { 48152 }); leaseToken = 'private-lease-secret' } }
                function Start-ItlWindowHelperGroup { $null }
                function New-ItlOnDemandVanessaParamsFile { Join-Path $root 'VAParams.json' }
                function Get-VanessaMcpUrl { 'http://127.0.0.1:48101/mcp' }
                function Get-ItlOnDemandMcpFamilyDefinition { [pscustomobject]@{ backendVersions = [pscustomobject]@{} } }
                function Get-OneCSessionWaitParameters { @{} }
                function Start-EnterpriseBackground {
                    $number = $script:launches.Count + 1
                    $log = Join-Path $root "Журнал запуска $number.log"
                    Write-Utf8Text -Path $log -Value "Запуск $number"
                    $exits = $number -eq 1 -or $case -eq 'second-exited'
                    if ($exits) { Write-Utf8Text -Path (Join-Path $dumpRoot "crash $number.mdmp") -Value 'dump' }
                    # Alive at the identity check; an exiting backend exits during the port wait.
                    $process = [pscustomobject]@{ Id = 76100 + $number; StartTime = [datetime]'2026-11-08T08:00:00Z'; HasExited = $false; ExitCode = 3; WillExit = $exits }
                    $process | Add-Member ScriptMethod Refresh { }
                    $script:launches += $process
                    [pscustomobject]@{ process = $process; logPath = $log; executablePath = 'C:\platform\1cv8c.exe' }
                }
                function Get-Process { param($Id) $script:launches | Where-Object { $_.Id -eq $Id -and -not $_.HasExited } | Select-Object -First 1 }
                function Resolve-Agent1cFullPath { param($Path) $Path }
                function Write-ItlOnDemandRuntimeState { }
                function Set-ItlOnDemandManagedPortLeaseStatus { }
                function Wait-VanessaMcpPort {
                    param($Port, $TimeoutSeconds, $FocusGuard, $Process)
                    if ($Process.WillExit) { $Process.HasExited = $true; return $false }
                    $true
                }
                function Get-ItlOnDemandPortOwnership { [pscustomobject]@{ decision = 'owned'; diagnostic = 'decision=owned fixture' } }
                function Test-TcpPortOpen { $false }
                function Stop-Process { }
                function Start-Sleep { }
                function Stop-ItlOnDemandBackendInstance { $script:cleanupCalls++ }
                $message = ''; $started = $null
                try { $started = Start-ItlOnDemandBackendInstance -Family vanessa-ui -InstanceId ('c'*32) -CatalogSha256 ('d'*64) }
                catch { $message = $_.Exception.Message }
                finally { $script:ProjectRoot = $savedRoot; $env:LOCALAPPDATA = $savedLocal }
                $files = @(Get-ChildItem -LiteralPath (Join-Path $root 'logs/1c') -Filter 'vanessa-ui-startup-failure-*.json' -ErrorAction SilentlyContinue)
                [pscustomobject]@{ message = $message; started = $started; launches = $script:launches.Count; cleanup = $script:cleanupCalls
                    records = @($files | ForEach-Object { Read-Utf8Text $_.FullName } | Sort-Object { ($_ | ConvertFrom-Json).attempt })
                    paths = @($files.FullName); serviceBase = $serviceBase; dumpRoot = $dumpRoot }
            }

            $actual.launches | Should -Be 2
            $first = $actual.records[0] | ConvertFrom-Json
            $first.kind | Should -Be 'vanessa-ui-startup-failure-observation'
            $first.attempt | Should -Be 1
            $first.stage | Should -Be 'port-readiness'
            $first.process.pid | Should -Be 76101
            $first.process.state | Should -Be 'exited'
            $first.process.exitCode | Should -Be 3
            $first.infoBasePath | Should -Be $actual.serviceBase
            $first.eventLogPath | Should -Be (Join-Path $actual.serviceBase '1Cv8Log')
            @($first.dumps) | Should -Be @((Join-Path $actual.dumpRoot 'crash 1.mdmp'))
            $first.log.excerpt | Should -Be 'Запуск 1'
            ($first.startupMessage -split ':', 2)[0] | Should -Be 'ITL_ONDEMAND_BACKEND_EXITED'
            $actual.records | ForEach-Object { $_ | Should -Not -Match 'пароль-secret|private-lease-secret' }
            if ($case -eq 'second-ready') {
                $actual.message | Should -BeNullOrEmpty
                $actual.records.Count | Should -Be 1
                $actual.started.pid | Should -Be 76102
                $actual.started.readiness | Should -Be 'tcp-port-owner-verified'
                $actual.cleanup | Should -Be 0
            } else {
                $actual.records.Count | Should -Be 2
                $second = $actual.records[1] | ConvertFrom-Json
                $second.attempt | Should -Be 2
                $second.process.pid | Should -Be 76102
                ($actual.message -split ':', 2)[0] | Should -Be 'ITL_ONDEMAND_BACKEND_EXITED'
                $actual.message | Should -Match '\bPID 76102\b'
                foreach ($path in $actual.paths) { $actual.message | Should -Match ([regex]::Escape($path)) }
                $actual.cleanup | Should -Be 1
            }
        }
    }

    It "records the actual executable returned for an on-demand backend manager" {
        $runtime = & {
            $script:runtimeStatuses = @()
            function Read-ItlOnDemandRuntimeState { return $null }
            function Read-CurrentDevBranchStateForRoctupMcp {
                return [pscustomobject]@{ devBranchInfoBasePath = "D:\owned\base"; infoBaseKind = "file" }
            }
            function Assert-DevBranchApplicationReady { param([object]$State) return $State }
            function Get-ItlOnDemandPortFamily { return "roctup-mcp" }
            function Get-ItlOnDemandPortKey { return "roctup-key" }
            function Install-RoctupMcpArtifact { return [pscustomobject]@{ path = "D:\tools\roctup.epf"; version = "1.0" } }
            function Get-RoctupMcpPortRange { return [pscustomobject]@{ start = 48000; end = 48010 } }
            function New-ItlManagedPortLeaseToken { return "backend-token" }
            function Resolve-ItlManagedPortLease { return [pscustomobject]@{ port = 48001; leaseToken = "backend-token" } }
            function Get-RoctupMcpUrl { return "http://127.0.0.1:48001/mcp" }
            function Start-EnterpriseBackground {
                return [pscustomobject]@{
                    process = [pscustomobject]@{ Id = 76001 }
                    executablePath = "D:\platform\bin\1cv8c.exe"
                    logPath = "D:\logs\roctup.log"
                }
            }
            function Wait-RoctupMcpPort { return $true }
            function Write-ItlOnDemandStartupFailureDiagnostic { throw 'successful start must not collect diagnostics' }
            function Get-ItlOnDemandPortOwnership { [pscustomobject]@{ decision = 'owned'; status = 'proven'; owners = @(); diagnostic = 'decision=owned fixture' } }
            function Set-ItlOnDemandManagedPortLeaseStatus {}
            function Get-Process { return [pscustomobject]@{ Id = 76001; StartTime = [datetime]"2026-07-31T08:00:00Z" } }
            function Resolve-Agent1cFullPath { param([string]$Path) return $Path }
            function Write-ItlOnDemandRuntimeState {
                param([object]$RuntimeState)
                $script:runtimeStatuses += [string]$RuntimeState.status
                return "runtime.json"
            }

            $started = Start-ItlOnDemandBackendInstance -Family "roctup" -InstanceId ("a" * 32) -CatalogSha256 ("b" * 64)
            [pscustomobject]@{ state = $started; statuses = @($script:runtimeStatuses) }
        }

        $runtime.state.executablePath | Should -Be "D:\platform\bin\1cv8c.exe"
        $runtime.state.pid | Should -Be 76001
        $runtime.state.status | Should -Be "readiness"
        $runtime.statuses | Should -Be @("starting", "process-started", "readiness")
    }

    It "prepares changed project tests before the Vanessa UI TestClient target starts, except for an auxiliary target=<Auxiliary>" -TestCases @(
        @{ Auxiliary = $false }, @{ Auxiliary = $true }
    ) {
        param($Auxiliary)
        $result = & {
            $script:mcpOrder = [Collections.Generic.List[string]]::new()
            $state = [pscustomobject]@{ devBranchName = "demo"; devBranchInfoBasePath = "D:\Проект с пробелом\база"; infoBaseKind = "file"; unsafeActionProtectionConfirmed = $true }
            function Read-CurrentDevBranchStateForRoctupMcp { return $state }
            function Assert-DevBranchApplicationReady { param([object]$State); return $State }
            function Get-AuxiliaryContour { return [pscustomobject]@{ name = "exchange"; baseMode = "attached-readonly" } }
            function Get-AuxiliaryContourConnection { return [pscustomobject]@{ kind = "file"; path = "D:\Контур\база"; user = ""; password = "" } }
            function Assert-InfoBaseAvailable {}
            function Read-ItlOnDemandRuntimeState { return $null }
            function Get-ItlOnDemandPortFamily { return "vanessa-mcp" }
            function Get-ItlOnDemandPortKey { return "vanessa-key" }
            function New-ItlManagedPortLeaseToken { return "lease-token" }
            function Ensure-VanessaMcpInstalled {
                param($State, $ServiceAdmissionPlan, [ref]$PreparedServiceInfoBase)
                $script:mcpOrder.Add('vanessa-tooling')
                $PreparedServiceInfoBase.Value = [pscustomobject]@{ path = 'service-base'; kind = 'file' }
                return $State
            }
            function Ensure-ProjectTestsReady {
                param([object]$State, [switch]$TrustCurrentProof)
                $script:mcpOrder.Add("project-tests:trust=$([bool]$TrustCurrentProof)")
                return $State
            }
            function Ensure-VanessaServiceInfoBase { throw 'service base must not be ensured twice' }
            function Ensure-VanessaAutomationReady { throw "stop-after-test-preparation" }

            $message = ""
            try {
                Start-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId ("c" * 32) -CatalogSha256 ("d" * 64) -AuxiliaryContour $(if ($Auxiliary) { "exchange" } else { "" }) | Out-Null
            } catch { $message = $_.Exception.Message }
            [pscustomobject]@{ message = $message; order = @($script:mcpOrder) }
        }

        $result.message | Should -Match "stop-after-test-preparation"
        if ($Auxiliary) { $result.order | Should -Be @('vanessa-tooling') }
        else { $result.order | Should -Be @('vanessa-tooling', 'project-tests:trust=True') }
    }

    It "records the refreshed Vanessa installation proof on the first backend start" {
        $result = & {
            $script:firstRuntimeState = $null
            $script:leaseIndex = 0
            $staleState = [pscustomobject]@{
                devBranchName = "demo"
                devBranchInfoBasePath = "target-base"
                infoBaseKind = "file"
                unsafeActionProtectionConfirmed = $true
                vanessaMcpClientMcpVersion = "stale-client"
                vanessaMcpVaExtensionVersion = "stale-va"
            }
            $freshState = [pscustomobject]@{
                devBranchName = "demo"
                devBranchInfoBasePath = "target-base"
                infoBaseKind = "file"
                unsafeActionProtectionConfirmed = $true
                vanessaMcpClientMcpVersion = "fresh-client"
                vanessaMcpVaExtensionVersion = "fresh-va"
                vanessaMcpSafeModeProof = [pscustomobject]@{
                    clientMcpSafeMode = $false
                    vaExtensionSafeMode = $false
                }
            }
            function Read-CurrentDevBranchStateForRoctupMcp { return $staleState }
            function Assert-DevBranchApplicationReady { param([object]$State); return $State }
            function Read-ItlOnDemandRuntimeState { return $null }
            function Get-ItlOnDemandPortFamily { return "vanessa-mcp" }
            function Get-ItlOnDemandPortKey { return "vanessa-key" }
            function New-ItlManagedPortLeaseToken { return "lease-token" }
            function Resolve-ItlManagedPortLease {
                $script:leaseIndex++
                return [pscustomobject]@{ port = (48000 + $script:leaseIndex); leaseToken = "lease-token" }
            }
            function Ensure-VanessaMcpInstalled {
                param($State, $ServiceAdmissionPlan, [ref]$PreparedServiceInfoBase)
                $PreparedServiceInfoBase.Value = [pscustomobject]@{ kind = "file"; path = "service-base"; user = "itl_vanessa_service"; password = "" }
                return $freshState
            }
            function Ensure-VanessaServiceInfoBase { throw 'service base must not be ensured twice' }
            function Get-VanessaAutomationState {
                return [pscustomobject]@{
                    ready = $true
                    version = "1.2.043.28"
                    downstreamRevision = "itl-r8"
                    archiveSha256 = ("a" * 64)
                    epfSha256 = ("b" * 64)
                    epfPath = "vanessa.epf"
                }
            }
            function Get-VanessaMcpPortRange { return [pscustomobject]@{ start = 9876; end = 9975 } }
            function Get-ItlOnDemandVanessaTestClientPortKey { return "test-client-key" }
            function Get-ItlOnDemandVanessaTestClientPortRange { return [pscustomobject]@{ start = 48151; end = 48250 } }
            function New-ItlOnDemandVanessaParamsFile { return "params.json" }
            function Get-VanessaMcpUrl { param([int]$Port); return "http://127.0.0.1:$Port/mcp" }
            function Get-ItlOnDemandMcpFamilyDefinition {
                return [pscustomobject]@{ backendVersions = [pscustomobject]@{ vanessaAutomation = "1.2.043.28"; vanessaExt = "1.3.9.131" } }
            }
            function Write-ItlOnDemandRuntimeState {
                param([object]$RuntimeState)
                if ($null -eq $script:firstRuntimeState) { $script:firstRuntimeState = $RuntimeState }
                return "runtime.json"
            }
            function Start-EnterpriseBackground { throw "stop-after-runtime-state" }
            function Test-TcpPortOpen { return $false }
            function Stop-ItlOnDemandBackendInstance { param([string]$Family, [string]$InstanceId, [switch]$StrictOwnership) }

            $message = ""
            try {
                Start-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId ("c" * 32) -CatalogSha256 ("d" * 64) | Out-Null
            } catch {
                $message = $_.Exception.Message
            }
            [pscustomobject]@{ message = $message; state = $script:firstRuntimeState }
        }

        $result.message | Should -Match "stop-after-runtime-state"
        $result.state.ownershipMarkers | Should -Contain "service-base"
        $result.state.backendVersion | Should -Match "clientMcp=fresh-client;vaExtension=fresh-va"
        $result.state.clientMcpSafeMode | Should -BeFalse
        $result.state.vaExtensionSafeMode | Should -BeFalse
    }

    It "retains startup state and leases when failed readiness cannot prove process exit and closed ports" {
        $result = & {
            $script:statuses = @()
            $script:releaseCalls = 0
            function Read-ItlOnDemandRuntimeState { return $null }
            function Read-CurrentDevBranchStateForRoctupMcp { return [pscustomobject]@{ devBranchInfoBasePath = "D:\owned\base"; infoBaseKind = "file" } }
            function Assert-DevBranchApplicationReady { param([object]$State) return $State }
            function Get-ItlOnDemandPortFamily { return "roctup-mcp" }
            function Get-ItlOnDemandPortKey { return "roctup-key" }
            function Install-RoctupMcpArtifact { return [pscustomobject]@{ path = "D:\tools\roctup.epf"; version = "1.0" } }
            function Get-RoctupMcpPortRange { return [pscustomobject]@{ start = 48000; end = 48010 } }
            function New-ItlManagedPortLeaseToken { return "failure-token" }
            function Resolve-ItlManagedPortLease { return [pscustomobject]@{ port = 48002; leaseToken = "failure-token" } }
            function Get-RoctupMcpUrl { return "http://127.0.0.1:48002/mcp" }
            function Start-EnterpriseBackground { return [pscustomobject]@{ process = [pscustomobject]@{ Id = 76002 }; executablePath = "D:\platform\bin\1cv8c.exe"; logPath = "D:\logs\roctup.log" } }
            function Get-Process { return [pscustomobject]@{ Id = 76002; StartTime = [datetime]"2026-07-31T08:00:00Z" } }
            function Resolve-Agent1cFullPath { param([string]$Path) return $Path }
            function Set-ItlOnDemandManagedPortLeaseStatus {}
            function Wait-RoctupMcpPort { return $false }
            function Stop-Process {}
            function Test-TcpPortOpen { return $true }
            function Release-ItlOnDemandManagedPortLease { $script:releaseCalls++ }
            function Write-ItlOnDemandRuntimeState {
                param([object]$RuntimeState)
                $script:statuses += [string]$RuntimeState.status
                return "runtime.json"
            }
            $message = ""
            try { Start-ItlOnDemandBackendInstance -Family "roctup" -InstanceId ("2" * 32) -CatalogSha256 ("b" * 64) | Out-Null } catch { $message = $_.Exception.Message }
            [pscustomobject]@{ message = $message; statuses = @($script:statuses); releaseCalls = $script:releaseCalls }
        }
        $result.message | Should -Match "runtime state and leases were retained"
        $result.statuses | Should -Be @("starting", "process-started")
        $result.releaseCalls | Should -Be 0
    }

    It "marks a backend running only after strict process and port identity confirmation" {
        $result = & {
            $script:written = $null
            $script:allocationStatus = ""
            $script:confirmationEvents = @()
            $runtime = [pscustomobject]@{
                schemaVersion = 4; status = "readiness"; family = "roctup"; instanceId = ("5" * 32)
                pid = 76003; port = 48003; catalogSha256 = ("b" * 64); portFamily = "roctup-mcp"; portKey = "roctup-key"; portLeaseToken = "backend-token"
            }
            function Read-ItlOnDemandRuntimeState { return $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{ owned = $true; failedPredicate = ""; expected = ""; actual = "" } }
            function Get-ItlOnDemandPortOwnership { [pscustomobject]@{ decision = 'owned'; status = 'proven'; owners = @(); diagnostic = 'decision=owned fixture' } }
            function Write-ItlOnDemandRuntimeState { param([object]$RuntimeState); $script:confirmationEvents += "runtime"; $script:written = $RuntimeState; return "runtime.json" }
            function Set-ItlOnDemandManagedPortLeaseStatus { param($Family, $Key, $LeaseToken, $Status, $ProcessId); $script:confirmationEvents += "lease"; $script:allocationStatus = "$LeaseToken/$Status" }
            $confirmed = Confirm-ItlOnDemandBackendRunning -Family "roctup" -InstanceId ("5" * 32) -ExpectedPid 76003 -ExpectedPort 48003 -CatalogSha256 ("b" * 64)
            [pscustomobject]@{ confirmed = $confirmed; written = $script:written; allocationStatus = $script:allocationStatus; events = @($script:confirmationEvents) }
        }
        $result.confirmed.status | Should -Be "running"
        $result.written.readiness | Should -Be "mcp-handshake-catalog-verified"
        $result.written.portOwnerPidVerified | Should -BeTrue
        $result.allocationStatus | Should -Be "backend-token/running"
        $result.events | Should -Be @("lease", "runtime")
    }

    It "excludes only the proven on-demand manager from TestClient port conflict checks" {
        $result = & {
            $state = [pscustomobject]@{
                devBranchInfoBasePath = "D:\work\owned\base"
                worktreePath = "D:\work\owned"
                stateProjectRoot = "D:\work"
                safeDevBranchName = "branch-owned"
            }
            function Get-OneCProcessInfo {
                @(
                    [pscustomobject]@{ processId = 71501; name = "1cv8.exe"; commandLine = '1cv8.exe ENTERPRISE /TESTMANAGER -TPort 48151 /F "D:\work\owned\base"' },
                    [pscustomobject]@{ processId = 71502; name = "1cv8c.exe"; commandLine = '1cv8c.exe ENTERPRISE /TESTCLIENT -TPort 48151 /F "D:\foreign\base"' }
                )
            }
            [pscustomobject]@{
                ownedWithoutExclusion = Test-VanessaTestPortOwnedByState -State $state -Port 48151
                ownedWithExclusion = Test-VanessaTestPortOwnedByState -State $state -Port 48151 -ExcludeProcessId 71501
                foreignWithManagerExcluded = Test-VanessaTestPortUsedByForeignProcess -State $state -Port 48151 -ExcludeProcessId 71501
                foreignWithForeignExcluded = Test-VanessaTestPortUsedByForeignProcess -State $state -Port 48151 -ExcludeProcessId 71502
            }
        }
        $result.ownedWithoutExclusion | Should -BeTrue
        $result.ownedWithExclusion | Should -BeFalse
        $result.foreignWithManagerExcluded | Should -BeTrue
        $result.foreignWithForeignExcluded | Should -BeFalse
    }

    It "reuses a proven owned on-demand TestClient without a new process" {
        $result = & {
            $script:testClientStarts = 0
            $runtime = [pscustomobject]@{
                schemaVersion = 3; status = "running"; family = "vanessa-ui"; instanceId = ("a" * 32)
                pid = 72001; port = 9877; url = "http://127.0.0.1:9877/mcp"
                testClientPid = 72002; testClientPort = 48151; testClientState = "port-ready"
            }
            function Read-ItlOnDemandRuntimeState { return $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{ owned = $true; failedPredicate = ""; expected = ""; actual = "" } }
            function Test-TcpPortOpen { return $true }
            function Read-CurrentDevBranchStateForRoctupMcp { return [pscustomobject]@{ devBranchInfoBasePath = "D:\owned\base" } }
            function Assert-DevBranchApplicationReady { param([object]$State) return $State }
            function Get-Process { return [pscustomobject]@{ Id = 72002 } }
            function Get-ItlOnDemandOwnedTestClientProcesses { return @([pscustomobject]@{ process = [pscustomobject]@{ Id = 72002 } }) }
            function Start-EnterpriseBackground { $script:testClientStarts++ }
            function Write-ItlOnDemandRuntimeState { return "state.json" }
            $reused = Ensure-ItlOnDemandVanessaTestClient -InstanceId ("a" * 32)
            [pscustomobject]@{ state = $reused.testClientState; reused = $reused.testClientReused; starts = $script:testClientStarts }
        }
        $result.state | Should -Be "port-ready"
        $result.reused | Should -BeTrue
        $result.starts | Should -Be 0
    }

    It "does not claim or stop a foreign process stored as TestClient ownership" {
        $result = & {
            $script:stops = 0
            $runtime = [pscustomobject]@{
                schemaVersion = 3; status = "running"; family = "vanessa-ui"; instanceId = ("b" * 32)
                pid = 73001; port = 9877; url = "http://127.0.0.1:9877/mcp"
                testClientPid = 73002; testClientPort = 48151; testClientState = "port-ready"
            }
            function Read-ItlOnDemandRuntimeState { return $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{ owned = $true; failedPredicate = ""; expected = ""; actual = "" } }
            function Test-TcpPortOpen { return $true }
            function Read-CurrentDevBranchStateForRoctupMcp { return [pscustomobject]@{ devBranchInfoBasePath = "D:\owned\base" } }
            function Assert-DevBranchApplicationReady { param([object]$State) return $State }
            function Get-Process { return [pscustomobject]@{ Id = 73002 } }
            function Get-ItlOnDemandOwnedTestClientProcesses { return @() }
            function Stop-Process { $script:stops++ }
            $message = ""
            try {
                Ensure-ItlOnDemandVanessaTestClient -InstanceId ("b" * 32) | Out-Null
            } catch {
                $message = $_.Exception.Message
            }
            [pscustomobject]@{ message = $message; stops = $script:stops }
        }
        $result.message | Should -Match '^ITL_ONDEMAND_OWNERSHIP_MISMATCH: failedPredicate=testClientOwnership.*pid=73002'
        $result.stops | Should -Be 0
    }

    It "records the actual thin TestClient executable returned by the launcher" {
        $result = & {
            $runtime = [pscustomobject]@{
                schemaVersion = 3; status = "running"; family = "vanessa-ui"; instanceId = ("d" * 32)
                pid = 75001; port = 9877; url = "http://127.0.0.1:9877/mcp"
                testClientPid = 0; testClientPort = 48151; testClientState = "not-started"
                testClientPortFamily = "vanessa-test"; testClientPortKey = "fixture"; testClientPortLeaseToken = "client-token"
            }
            $script:WrittenRuntime = $null
            function Read-ItlOnDemandRuntimeState { return $runtime }
            function Get-ItlOnDemandProcessOwnershipProof { [pscustomobject]@{ owned = $true; failedPredicate = ""; expected = ""; actual = "" } }
            function Test-TcpPortOpen { return $true }
            function Read-CurrentDevBranchStateForRoctupMcp {
                return [pscustomobject]@{ devBranchInfoBasePath = "D:\owned\base"; infoBaseKind = "file" }
            }
            function Assert-DevBranchApplicationReady { param([object]$State) return $State }
            function Test-VanessaTestPortOwnedByState { return $false }
            function Test-VanessaTestPortUsedByForeignProcess { return $false }
            function Start-EnterpriseBackground {
                return [pscustomobject]@{
                    process = [pscustomobject]@{ Id = 75002 }
                    executablePath = "D:\platform\bin\1cv8c.exe"
                    logPath = "D:\logs\test-client.log"
                }
            }
            function Get-Process {
                return [pscustomobject]@{ Id = 75002; StartTime = [datetime]"2026-07-31T08:00:00Z" }
            }
            function Write-ItlOnDemandRuntimeState {
                param([object]$RuntimeState)
                $script:WrittenRuntime = $RuntimeState
                return "state.json"
            }
            function Wait-ItlOnDemandTestClientPortReady { return $true }
            function Set-ItlOnDemandManagedPortLeaseStatus {}

            $ensured = Ensure-ItlOnDemandVanessaTestClient -InstanceId ("d" * 32)
            [pscustomobject]@{
                returnedPath = $ensured.testClientExecutablePath
                writtenPath = $script:WrittenRuntime.testClientExecutablePath
                state = $ensured.testClientState
            }
        }

        $result.returnedPath | Should -Be "D:\platform\bin\1cv8c.exe"
        $result.writtenPath | Should -Be "D:\platform\bin\1cv8c.exe"
        $result.state | Should -Be "port-ready"
    }

    It "refuses to claim a process when the ownership markers do not match" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-owner-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $proof = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$PID"
                $state = [pscustomobject]@{
                    pid = $PID
                    processStartTime = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
                    executablePath = [string]$native.ExecutablePath
                    ownershipMarkers = @('itl-marker-that-is-not-in-the-command-line')
                }
                $fromJson = ($state | ConvertTo-Json -Depth 4 | ConvertFrom-Json)
                Get-ItlOnDemandProcessOwnershipProof -RuntimeState $fromJson
            }
            $proof.owned | Should -BeFalse
            $proof.failedPredicate | Should -Be "ownershipMarker"
            $proof.expected | Should -Match "itl-marker-that-is-not-in-the-command-line"
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "proves a registered runtime stale when its PID is dead after checking the port" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-Process { return $null }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'absent'; owners = @(); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=absent fixture' } }
            function Test-ItlOnDemandOwnedProcess { return $false }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{ pid = 41001; port = 48101 })
        }
        $health.stale | Should -BeTrue
        $health.status | Should -Be "pid-dead"
        $health.pidAlive | Should -BeFalse
        $health.portOpen | Should -BeFalse
    }

    It "proves a registered runtime stale when its owned live PID has an unavailable port" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-Process { return [pscustomobject]@{ Id = 41002 } }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'absent'; owners = @(); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=absent fixture' } }
            function Test-ItlOnDemandOwnedProcess { return $true }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{ pid = 41002; port = 48102 })
        }
        $health.stale | Should -BeTrue
        $health.status | Should -Be "owned-pid-port-unavailable"
        $health.pidAlive | Should -BeTrue
        $health.portOpen | Should -BeFalse
        $health.owned | Should -BeTrue
    }

    It "does not classify an unverified live PID as stale" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-Process { return [pscustomobject]@{ Id = 41003 } }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'absent'; owners = @(); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=absent fixture' } }
            function Test-ItlOnDemandOwnedProcess { return $false }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{ pid = 41003; port = 48103 })
        }
        $health.stale | Should -BeFalse
        $health.status | Should -Be "ownership-unverified"
    }

    It "does not classify a missing PID with an open startup port as stale" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'proven'; owners = @(4321); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=proven fixture' } }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{ status = "starting"; pid = 0; port = 48109 })
        }
        $health.stale | Should -BeFalse
        $health.status | Should -Be "startup-port-open-ownership-unverified"
        $health.portOpen | Should -BeTrue
    }

    It "retains a recent starting registration with no PID while launch may still be in progress" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'absent'; owners = @(); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=absent fixture' } }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{
                status = "starting"
                startingAt = (Get-Date).ToUniversalTime().ToString("o")
                pid = 0
                port = 48112
            })
        }
        $health.stale | Should -BeFalse
        $health.status | Should -Be "startup-registration-unexpired"
        $health.portOpen | Should -BeFalse
    }

    It "classifies an expired starting registration stale only after PID absence and closed port are proven" {
        $health = & {
            function ConvertTo-IntOrDefault { param($Value, $Default) return [int]$Value }
            function Get-ItlTcpListenerOwnership { [pscustomobject]@{ status = 'absent'; owners = @(); source = 'connection'; attempts = 1; elapsedMs = 0; diagnostic = 'status=absent fixture' } }
            Get-ItlOnDemandBackendRuntimeHealth -RuntimeState ([pscustomobject]@{
                status = "starting"
                startingAt = (Get-Date).ToUniversalTime().AddMinutes(-10).ToString("o")
                pid = 0
                port = 48113
            })
        }
        $health.stale | Should -BeTrue
        $health.status | Should -Be "startup-no-process-port-closed"
        $health.portOpen | Should -BeFalse
    }

    It "does not let stale cleanup remove an open-port startup lease" {
        $result = & {
            $script:stops = 0
            function Get-ItlOnDemandRuntimeInstances { return @([pscustomobject]@{ status = "starting"; family = "roctup"; instanceId = ("3" * 32); pid = 0; port = 48110 }) }
            function Get-ItlOnDemandBackendRuntimeHealth { return [pscustomobject]@{ stale = $false; status = "startup-port-open-ownership-unverified" } }
            function Stop-ItlOnDemandBackendInstance { $script:stops++ }
            [pscustomobject]@{ removed = Remove-ItlOnDemandStaleInstances; stops = $script:stops }
        }
        $result.removed | Should -Be 0
        $result.stops | Should -Be 0
    }

    It "replaces a proven stale runtime exactly once with a new instance identity" {
        $result = & {
            $script:recoveryStops = 0
            $script:recoveryStarts = 0
            function Read-ItlOnDemandRuntimeState {
                return [pscustomobject]@{ family = "vanessa-ui"; instanceId = ("a" * 32); pid = 41004; port = 48104 }
            }
            function Get-ItlOnDemandBackendRuntimeHealth {
                return [pscustomobject]@{ stale = $true; status = "pid-dead"; pidAlive = $false; portOpen = $false; owned = $false }
            }
            function Stop-ItlOnDemandBackendInstance {
                $script:recoveryStops++
                return [pscustomobject]@{ status = "stopped" }
            }
            function Start-ItlOnDemandBackendInstance {
                param($Family, $InstanceId, $CatalogSha256)
                $script:recoveryStarts++
                return [pscustomobject]@{ status = "running"; family = $Family; instanceId = $InstanceId; pid = 41005; port = 48105 }
            }
            $replacement = Recover-ItlOnDemandBackendInstance `
                -Family "vanessa-ui" `
                -InstanceId ("a" * 32) `
                -ReplacementInstanceId ("b" * 32) `
                -ExpectedPid 41004 `
                -ExpectedPort 48104 `
                -CatalogSha256 ("c" * 64)
            [pscustomobject]@{ stops = $script:recoveryStops; starts = $script:recoveryStarts; replacement = $replacement }
        }
        $result.stops | Should -Be 1
        $result.starts | Should -Be 1
        $result.replacement.instanceId | Should -Be ("b" * 32)
    }

    It "restores an atomically claimed runtime when strict ownership validation fails" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-recovery-rollback-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$PID"
                $instanceId = "d" * 32
                $path = & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                    schemaVersion = 2
                    status = "running"
                    family = "vanessa-ui"
                    instanceId = $instanceId
                    pid = $PID
                    processStartTime = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString("o")
                    executablePath = [string]$native.ExecutablePath
                    ownershipMarkers = @("marker-that-cannot-match")
                    portFamily = "vanessa"
                    portKey = "owned-key"
                    port = 48106
                    testClientPid = 0
                    testClientPort = 0
                    testClientPortFamily = ""
                    testClientPortKey = ""
                    vanessaParamsPath = ""
                })
                $message = ""
                try {
                    Stop-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId $instanceId -StrictOwnership | Out-Null
                } catch {
                    $message = $_.Exception.Message
                }
                [pscustomobject]@{
                    message = $message
                    restored = Test-Path -LiteralPath $path -PathType Leaf
                    claims = @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter "*.removing-*").Count
                }
            }
            $result.message | Should -Match "^ITL_ONDEMAND_OWNERSHIP_MISMATCH"
            $result.restored | Should -BeTrue
            $result.claims | Should -Be 0
        } finally {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "drains only on-demand runtime records that target the selected infobase" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-target-drain-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                function Release-ItlManagedPortAllocation { }
                $baseA = Join-Path $tempRoot "base-a"
                $baseB = Join-Path $tempRoot "base-b"
                foreach ($item in @(
                    [pscustomobject]@{ family = "roctup"; instanceId = ("a" * 32); infoBasePath = $baseA; portFamily = "roctup"; portKey = "a" },
                    [pscustomobject]@{ family = "vanessa-ui"; instanceId = ("b" * 32); infoBasePath = $baseA; portFamily = "vanessa"; portKey = "b" },
                    [pscustomobject]@{ family = "roctup"; instanceId = ("c" * 32); infoBasePath = $baseB; portFamily = "roctup"; portKey = "c" }
                )) {
                    & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                        schemaVersion = 2
                        status = "running"
                        family = $item.family
                        instanceId = $item.instanceId
                        pid = 0
                        processStartTime = ""
                        executablePath = ""
                        ownershipMarkers = @()
                        portFamily = $item.portFamily
                        portKey = $item.portKey
                        port = 0
                        infoBasePath = $item.infoBasePath
                        testClientPid = 0
                        testClientPort = 0
                        testClientPortFamily = ""
                        testClientPortKey = ""
                        vanessaParamsPath = ""
                    }) | Out-Null
                }

                Stop-ItlOnDemandBackends -InfoBasePath $baseA -Strict
                [pscustomobject]@{
                    baseA = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object { Test-ItlOnDemandInfoBaseMatch $_.infoBasePath $baseA }).Count
                    baseB = @(Get-ItlOnDemandRuntimeInstances -Strict | Where-Object { Test-ItlOnDemandInfoBaseMatch $_.infoBasePath $baseB }).Count
                }
            }
            $result.baseA | Should -Be 0
            $result.baseB | Should -Be 1
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "atomically removes a stopped Vanessa runtime and releases both managed ports" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-release-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                $script:Released = @()
                function Release-ItlOnDemandManagedPortLease {
                    param([string]$Family, [string]$Key, [string]$LeaseToken)
                    $script:Released += "$Family/$Key/$LeaseToken"
                }
                $instanceId = "e" * 32
                $paramsPath = Join-Path $tempRoot "vanessa-params.json"
                Set-Content -LiteralPath $paramsPath -Encoding UTF8 -Value "{}"
                $path = & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                    schemaVersion = 2
                    status = "running"
                    family = "vanessa-ui"
                    instanceId = $instanceId
                    pid = 0
                    processStartTime = ""
                    executablePath = ""
                    ownershipMarkers = @()
                    portFamily = "vanessa-mcp"
                    portKey = "backend-key"
                    portLeaseToken = "backend-token"
                    port = 48120
                    infoBasePath = (Join-Path $tempRoot "base")
                    testClientPid = 0
                    testClientPort = 48170
                    testClientPortFamily = "vanessa-mcp-testclient"
                    testClientPortKey = "client-key"
                    testClientPortLeaseToken = "client-token"
                    vanessaParamsPath = $paramsPath
                })

                Stop-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId $instanceId -StrictOwnership | Out-Null
                [pscustomobject]@{
                    runtimeRemoved = -not (Test-Path -LiteralPath $path)
                    paramsRemoved = -not (Test-Path -LiteralPath $paramsPath)
                    claims = @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter "*.removing-*").Count
                    released = @($script:Released)
                }
            }
            $result.runtimeRemoved | Should -BeTrue
            $result.paramsRemoved | Should -BeTrue
            $result.claims | Should -Be 0
            $result.released | Should -Contain "vanessa-mcp/backend-key/backend-token"
            $result.released | Should -Contain "vanessa-mcp-testclient/client-key/client-token"
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "waits for a strictly owned process to finish exiting after force stop" {
        $result = & {
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            $script:ProcessChecks = 0
            function Get-Process {
                param([int]$Id, [object]$ErrorAction)
                $script:ProcessChecks++
                if ($script:ProcessChecks -lt 3) { return [pscustomobject]@{ Id = $Id } }
                return $null
            }
            function Start-Sleep { param([int]$Milliseconds) }
            [pscustomobject]@{
                exited = Wait-ItlOnDemandProcessExit -ProcessId 42001 -TimeoutSeconds 1 -PollMilliseconds 1
                checks = $script:ProcessChecks
            }
        }
        $result.exited | Should -BeTrue
        $result.checks | Should -Be 3
    }

    It "fails closed when a strictly owned process remains alive through the exit deadline" {
        $result = & {
            . $HelperPath -ProjectRoot $TestDrive -Action help *> $null
            function Get-Process { param([int]$Id, [object]$ErrorAction); return [pscustomobject]@{ Id = $Id } }
            Wait-ItlOnDemandProcessExit -ProcessId 42002 -TimeoutSeconds 0 -PollMilliseconds 1
        }
        $result | Should -BeFalse
    }

    It "isolates on-demand lease tokens from branch leases and rejects ABA replacement cleanup" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-lease-token-" + [guid]::NewGuid().ToString("N"))
        $oldRegistryHome = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", "Process")
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", (Join-Path $tempRoot "registry"), "Process")

            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $state = [pscustomobject]@{
                    devBranchName = "Lease isolation"
                    safeDevBranchName = "lease-isolation"
                    devBranch = "itldev/lease-isolation"
                    stateProjectRoot = $tempRoot
                    worktreePath = $tempRoot
                }
                $branchToken = New-ItlManagedPortLeaseToken
                $backendToken = New-ItlManagedPortLeaseToken
                $clientToken = New-ItlManagedPortLeaseToken
                $branch = Resolve-ItlManagedPortLease -Family "vanessa-mcp" -Key "branch-lease" -Start 45000 -End 55000 -State $state -LeaseToken $branchToken
                $backend = Resolve-ItlManagedPortLease -Family "vanessa-mcp" -Key "ondemand-backend" -Start 45000 -End 55000 -State $state -LeaseToken $backendToken
                $client = Resolve-ItlManagedPortLease -Family "vanessa-mcp-testclient" -Key "ondemand-client" -Start 45000 -End 55000 -State $state -LeaseToken $clientToken
                $allocatedPorts = @(
                    [int](Get-ItlPortObjectValue -Object $branch -Name "port" -Default 0)
                    [int](Get-ItlPortObjectValue -Object $backend -Name "port" -Default 0)
                    [int](Get-ItlPortObjectValue -Object $client -Name "port" -Default 0)
                )

                Set-ItlOnDemandManagedPortLeaseStatus -Family "vanessa-mcp" -Key "ondemand-backend" -LeaseToken $backendToken -Status "running" -ProcessId $PID
                Release-ItlOnDemandManagedPortLease -Family "vanessa-mcp" -Key "ondemand-backend" -LeaseToken $backendToken
                Release-ItlOnDemandManagedPortLease -Family "vanessa-mcp-testclient" -Key "ondemand-client" -LeaseToken $clientToken
                $afterOwnRelease = Read-ItlPortRegistry

                $oldToken = New-ItlManagedPortLeaseToken
                $replacementToken = New-ItlManagedPortLeaseToken
                $oldLease = Resolve-ItlManagedPortLease -Family "roctup-mcp" -Key "replacement-key" -Start 45000 -End 55000 -State $state -LeaseToken $oldToken
                Release-ItlManagedPortAllocation -Family "roctup-mcp" -Key "replacement-key" -LeaseToken $oldToken
                $replacement = Resolve-ItlManagedPortLease -Family "roctup-mcp" -Key "replacement-key" -Start 45000 -End 55000 -State $state -LeaseToken $replacementToken
                $replacementPort = [int](Get-ItlPortObjectValue -Object $replacement -Name "port" -Default 0)
                $mismatch = ""
                try {
                    Release-ItlOnDemandManagedPortLease -Family "roctup-mcp" -Key "replacement-key" -LeaseToken $oldToken
                } catch {
                    $mismatch = $_.Exception.Message
                }
                $afterStaleRelease = Read-ItlPortRegistry

                [pscustomobject]@{
                    distinctTokens = @(@($branchToken, $backendToken, $clientToken) | Sort-Object -Unique).Count
                    distinctPorts = @($allocatedPorts | Sort-Object -Unique).Count
                    branchCount = @($afterOwnRelease.allocations | Where-Object { $_.family -eq "vanessa-mcp" -and $_.key -eq "branch-lease" -and $_.leaseToken -eq $branchToken }).Count
                    backendCount = @($afterOwnRelease.allocations | Where-Object { $_.key -eq "ondemand-backend" }).Count
                    clientCount = @($afterOwnRelease.allocations | Where-Object { $_.key -eq "ondemand-client" }).Count
                    mismatch = $mismatch
                    replacementPort = $replacementPort
                    replacementCount = @($afterStaleRelease.allocations | Where-Object { $_.family -eq "roctup-mcp" -and $_.key -eq "replacement-key" -and $_.leaseToken -eq $replacementToken }).Count
                    oldTokenCount = @($afterStaleRelease.allocations | Where-Object { $_.leaseToken -eq $oldToken }).Count
                }
            }

            $result.distinctTokens | Should -Be 3
            $result.distinctPorts | Should -Be 3
            $result.branchCount | Should -Be 1
            $result.backendCount | Should -Be 0
            $result.clientCount | Should -Be 0
            $result.mismatch | Should -Match "ITL_ONDEMAND_PORT_LEASE_MISMATCH"
            $result.replacementPort | Should -BeGreaterThan 0
            $result.replacementCount | Should -Be 1
            $result.oldTokenCount | Should -Be 0
        } finally {
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", $oldRegistryHome, "Process")
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'answers listener ownership as proven, absent or unknown from rows and the own connection: <Case>' -TestCases @(
        @{Case='state0-connection-owned';Expected=$true;Status='proven'},
        @{Case='state0-server-row-missing';Expected=$false;Status='unknown'},
        @{Case='foreign-connection-owner';Expected=$false;Status='proven'},
        @{Case='mixed-connection-owner';Expected=$false;Status='proven'},
        @{Case='listen-owned';Expected=$true;Status='proven'},
        @{Case='listen-mixed-owner';Expected=$false;Status='proven'},
        @{Case='listen-zero-owner-connection-owned';Expected=$true;Status='proven'},
        @{Case='refused';Expected=$false;Status='absent'},
        @{Case='timeout-without-listener-rows';Expected=$false;Status='absent'},
        @{Case='timeout-with-state0-row';Expected=$false;Status='unknown'},
        @{Case='unreadable';Expected=$false;Status='unknown'}
    ) {
        param($Case,$Expected,$Status)
        & {
            $rows=@([pscustomobject]@{State=0;RemotePort=0;OwningProcess=1234})
            $probe=[pscustomobject]@{outcome='connected';localPort=50123;owners=@(1234);rows=@();error=''}
            switch ($Case) {
                'state0-server-row-missing' { $probe.owners=@(); $probe.error='server-side-row-missing' }
                'foreign-connection-owner' { $probe.owners=@(4321) }
                'mixed-connection-owner' { $probe.owners=@(1234,4321) }
                'listen-owned' { $rows=@([pscustomobject]@{State='Listen';RemotePort=0;OwningProcess=1234}); $probe=$null }
                'listen-mixed-owner' { $rows=@([pscustomobject]@{State='Listen';RemotePort=0;OwningProcess=1234},[pscustomobject]@{State=2;RemotePort=0;OwningProcess=4321}); $probe=$null }
                'listen-zero-owner-connection-owned' { $rows=@([pscustomobject]@{State='Listen';RemotePort=0;OwningProcess=0}) }
                'refused' { $rows=@(); $probe.outcome='refused'; $probe.owners=@() }
                'timeout-without-listener-rows' { $rows=@([pscustomobject]@{State=11;RemotePort=123;OwningProcess=0}); $probe.outcome='timeout'; $probe.owners=@() }
                'timeout-with-state0-row' { $probe.outcome='timeout'; $probe.owners=@() }
            }
            # Script-scope fixtures: implementation locals must not shadow them.
            $script:probeFixture=$probe
            $script:rowsFixture=$rows
            $script:caseFixture=$Case
            function Get-NetTCPConnection {param($LocalPort,$RemotePort,$ErrorAction) if($script:caseFixture -eq 'unreadable'){throw 'CIM unavailable'};$script:rowsFixture}
            function Get-ItlTcpConnectionProbe { if($null -eq $script:probeFixture){throw 'a classified listener must not need a connection'}; $script:probeFixture }
            Test-ItlOnDemandPortOwnedByProcess -Port 4567 -ProcessId 1234 | Should -Be $Expected
            $ownership=Get-ItlTcpListenerOwnership -Port 4567
            $ownership.status | Should -Be $Status
            $ownership.diagnostic | Should -Match "status=$Status .*rows\(state/pid/remote\)=.*attempts=1 elapsedMs="
            if ($Case -like 'state0-*' -or $Case -like '*connection*') { $ownership.diagnostic | Should -Match 'connection=' }
        }
    }

    It 'retries an unknown owner within one caller budget and never turns it into a verdict' {
        & {
            $script:tableCalls=0
            function Get-NetTCPConnection {param($LocalPort,$ErrorAction) $script:tableCalls++; if($script:tableCalls -eq 1){throw 'CIM transient failure'}; [pscustomobject]@{State=0;RemotePort=0;OwningProcess=1234}}
            function Get-ItlTcpConnectionProbe { [pscustomobject]@{outcome='connected';localPort=50124;owners=@(1234);rows=@();error=''} }
            $recovered=Get-ItlOnDemandPortOwnership -Port 4567 -ProcessId 1234 -RetryUntil (New-ItlPortOwnershipDeadline -BudgetMilliseconds 3000)
            $recovered.decision | Should -Be 'owned'
            $script:tableCalls | Should -Be 2
            $recovered.diagnostic | Should -Match 'source=connection .*attempts=2'

            function Get-NetTCPConnection {param($LocalPort,$ErrorAction) throw 'CIM unavailable'}
            $watch=[Diagnostics.Stopwatch]::StartNew()
            $exhausted=Get-ItlOnDemandPortOwnership -Port 4567 -ProcessId 1234 -RetryUntil (New-ItlPortOwnershipDeadline -BudgetMilliseconds 900)
            $watch.Stop()
            $exhausted.decision | Should -Be 'unknown'
            $exhausted.diagnostic | Should -Match 'status=unknown .*attempts=[2-9].*error=CIM unavailable'
            $watch.ElapsedMilliseconds | Should -BeLessThan 3000
            Test-ItlOnDemandPortOwnedByProcess -Port 4567 -ProcessId 1234 | Should -BeFalse

            $script:singleCalls=0
            function Get-NetTCPConnection {param($LocalPort,$ErrorAction) $script:singleCalls++; throw 'CIM unavailable'}
            (Get-ItlOnDemandPortOwnership -Port 4567 -ProcessId 1234).decision | Should -Be 'unknown'
            $script:singleCalls | Should -Be 1
        }
    }

    It 'proves a real hidden-or-listed loopback listener through the shared probe' {
        $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
        try {
            $listener.Start();$port=([Net.IPEndPoint]$listener.LocalEndpoint).Port
            $ownership=Get-ItlOnDemandPortOwnership -Port $port -ProcessId $PID -RetryUntil (New-ItlPortOwnershipDeadline)
            $ownership.decision | Should -Be 'owned'
            $ownership.diagnostic | Should -Match 'source=(listen|connection)'
            (Get-ItlOnDemandPortOwnership -Port $port -ProcessId ($PID+100000)).decision | Should -Be 'foreign'
        } finally { $listener.Stop() }
        (Get-ItlOnDemandPortOwnership -Port $port -ProcessId $PID -RetryUntil (New-ItlPortOwnershipDeadline)).decision | Should -Be 'absent'
    }

    It 'keeps the previous State=0 source for TestClient ports' {
        & {
            function Get-NetTCPConnection {param($LocalPort,$RemotePort,$ErrorAction) [pscustomobject]@{State=0;RemotePort=0;OwningProcess=1234}}
            function Get-ItlTcpConnectionProbe {param($Address,$Port,$TimeoutMilliseconds,[switch]$ResolveServerOwner) if($ResolveServerOwner){throw 'TestClient ports keep the legacy source'}; [pscustomobject]@{outcome='connected';localPort=50125;owners=@();rows=@();error=''} }
            $client=Get-ItlOnDemandPortOwnership -Port 48151 -ProcessId 1234 -TestClient
            $client.decision | Should -Be 'owned'
            $client.diagnostic | Should -Match 'source=legacy-state0'
        }
    }

    It 'retains real listener ownership after the server closed a connection' {
        $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
        $client=$null;$accepted=$null
        try {
            $listener.Start();$port=([Net.IPEndPoint]$listener.LocalEndpoint).Port
            $client=[Net.Sockets.TcpClient]::new();$client.Connect('127.0.0.1',$port)
            $accepted=$listener.AcceptTcpClient();$accepted.Dispose();$accepted=$null;$client.Dispose();$client=$null
            Test-ItlOnDemandPortOwnedByProcess -Port $port -ProcessId $PID | Should -BeTrue
        } finally {if($accepted){$accepted.Dispose()};if($client){$client.Dispose()};$listener.Stop()}
    }

    It "stops the strictly owned backend process and closes its listening port" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-owned-process-" + [guid]::NewGuid().ToString("N"))
        $child = $null
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                function Release-ItlManagedPortAllocation {}
                $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
                $listener.Start()
                $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
                $listener.Stop()
                $command = '$listener=[System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback,{0});$listener.Start();Start-Sleep -Seconds 60' -f $port
                $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
                $powershell = (Get-Command powershell.exe).Source
                $script:OwnedChild = Start-Process `
                    -FilePath $powershell `
                    -ArgumentList @("-NoProfile", "-EncodedCommand", $encoded) `
                    -WindowStyle Hidden `
                    -PassThru
                $deadline = (Get-Date).AddSeconds(10)
                while (-not (Test-TcpPortOpen -Port $port) -and (Get-Date) -lt $deadline) {
                    Start-Sleep -Milliseconds 50
                }
                if (-not (Test-TcpPortOpen -Port $port)) {
                    throw "Owned backend fixture did not open port $port."
                }
                $portOwnedBeforeStop = Test-ItlOnDemandPortOwnedByProcess -Port $port -ProcessId $script:OwnedChild.Id
                $process = Get-Process -Id $script:OwnedChild.Id -ErrorAction Stop
                $native = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$($script:OwnedChild.Id)"
                $instanceId = "f" * 32
                $path = & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                    schemaVersion = 2
                    status = "running"
                    family = "vanessa-ui"
                    instanceId = $instanceId
                    pid = $script:OwnedChild.Id
                    processStartTime = $process.StartTime.ToUniversalTime().ToString("o")
                    executablePath = [string]$native.ExecutablePath
                    ownershipMarkers = @($encoded)
                    portFamily = "vanessa-mcp"
                    portKey = "owned-process-key"
                    port = $port
                    infoBasePath = (Join-Path $tempRoot "base")
                    testClientPid = 0
                    testClientPort = 0
                    testClientPortFamily = ""
                    testClientPortKey = ""
                    vanessaParamsPath = ""
                })

                Stop-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId $instanceId -StrictOwnership | Out-Null
                [pscustomobject]@{
                    child = $script:OwnedChild
                    processAlive = $null -ne (Get-Process -Id $script:OwnedChild.Id -ErrorAction SilentlyContinue)
                    portOpen = Test-TcpPortOpen -Port $port
                    portOwnedBeforeStop = $portOwnedBeforeStop
                    runtimeRemoved = -not (Test-Path -LiteralPath $path)
                }
            }
            $child = $result.child
            $result.processAlive | Should -BeFalse
            $result.portOpen | Should -BeFalse
            $result.portOwnedBeforeStop | Should -BeTrue
            $result.runtimeRemoved | Should -BeTrue
        } finally {
            if ($null -ne $child -and $null -ne (Get-Process -Id $child.Id -ErrorAction SilentlyContinue)) {
                Stop-Process -Id $child.Id -Force -ErrorAction SilentlyContinue
            }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "retains runtime state and leases when a strict stop cannot prove the port was released" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-open-port-" + [guid]::NewGuid().ToString("N"))
        $listener = $null
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $listener.Start()
            $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                $script:ReleaseCalls = 0
                function Release-ItlManagedPortAllocation { $script:ReleaseCalls++ }
                $instanceId = "1" * 32
                $path = & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                    schemaVersion = 2
                    status = "running"
                    family = "vanessa-ui"
                    instanceId = $instanceId
                    pid = 0
                    processStartTime = ""
                    executablePath = ""
                    ownershipMarkers = @()
                    portFamily = "vanessa-mcp"
                    portKey = "open-port-key"
                    port = $port
                    infoBasePath = (Join-Path $tempRoot "base")
                    testClientPid = 0
                    testClientPort = 0
                    testClientPortFamily = ""
                    testClientPortKey = ""
                    vanessaParamsPath = ""
                })
                $message = ""
                try {
                    Stop-ItlOnDemandBackendInstance -Family "vanessa-ui" -InstanceId $instanceId -StrictOwnership | Out-Null
                } catch {
                    $message = $_.Exception.Message
                }
                [pscustomobject]@{
                    message = $message
                    runtimeRestored = Test-Path -LiteralPath $path -PathType Leaf
                    releaseCalls = $script:ReleaseCalls
                }
            }
            $result.message | Should -Match "^ITL_ONDEMAND_STOP_FAILED: backend port $port is still open"
            $result.runtimeRestored | Should -BeTrue
            $result.releaseCalls | Should -Be 0
        } finally {
            if ($null -ne $listener) { $listener.Stop() }
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "uses strict ownership by default and retains an unverified live PID without an explicit switch" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-default-strict-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $result = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                $script:releaseCalls = 0
                function Release-ItlManagedPortAllocation { $script:releaseCalls++ }
                function Get-Process { return [pscustomobject]@{ Id = 79001 } }
                function Test-ItlOnDemandOwnedProcess { return $false }
                function Test-TcpPortOpen { return $true }
                $instanceId = "4" * 32
                $path = & { param($fixtureState) Invoke-WithItlOnDemandRuntimeMutation -Family $fixtureState.family -InstanceIds @($fixtureState.instanceId) -OwnerFunction Write-ItlOnDemandRuntimeState -OwnerArguments @{RuntimeState=$fixtureState} } ([pscustomobject][ordered]@{
                    schemaVersion = 4; status = "readiness"; family = "roctup"; instanceId = $instanceId
                    pid = 79001; processStartTime = "2026-08-03T00:00:00Z"; executablePath = "D:\platform\1cv8c.exe"
                    ownershipMarkers = @("owned-marker"); portFamily = "roctup-mcp"; portKey = "strict-key"; port = 48111
                    testClientPid = 0; testClientPort = 0; testClientPortFamily = ""; testClientPortKey = ""; vanessaParamsPath = ""
                })
                $message = ""
                try { Stop-ItlOnDemandBackendInstance -Family "roctup" -InstanceId $instanceId | Out-Null } catch { $message = $_.Exception.Message }
                [pscustomobject]@{ message = $message; restored = Test-Path -LiteralPath $path; releaseCalls = $script:releaseCalls }
            }
            $result.message | Should -Match "^ITL_ONDEMAND_OWNERSHIP_MISMATCH"
            $result.restored | Should -BeTrue
            $result.releaseCalls | Should -Be 0
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "fails closed when strict runtime drain encounters unreadable ownership state" {
        $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("itl-ondemand-invalid-state-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot ".agent-1c") | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot ".agent-1c\project.json") -Encoding UTF8 -Value '{"aiRules":{"tools":["codex"]}}'
            $message = & {
                . $HelperPath -ProjectRoot $tempRoot -Action help *> $null
                $runtimeRoot = Join-Path $tempRoot "runtime"
                function Get-ItlOnDemandRuntimeRoot { return $runtimeRoot }
                $invalidPath = Join-Path $runtimeRoot ("roctup\" + ("d" * 32) + ".json")
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $invalidPath) | Out-Null
                Set-Content -LiteralPath $invalidPath -Encoding UTF8 -Value "{not-json"
                try {
                    Stop-ItlOnDemandBackends -InfoBasePath (Join-Path $tempRoot "base") -Strict
                } catch {
                    return $_.Exception.Message
                }
                return ""
            }
            $message | Should -Match "^ITL_ONDEMAND_RUNTIME_STATE_INVALID "
        } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
}



Describe 'On-demand execution guard plan' {
    BeforeAll {
        $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $helper = Join-Path $repo '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.runtime-values.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.lifecycle.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.roctup-mcp.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.auxiliary.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1')
        . (Join-Path $repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.ondemand-mcp.ps1')
    }
    BeforeEach {
        $root = Join-Path $TestDrive ('Execution guard путь ' + [guid]::NewGuid().ToString('N'))
        $script:ProjectRoot = $root
        $guardRoot = Join-Path $root 'execution-guards-v2'
        $primary = [pscustomobject]@{devBranchName='test';infoBaseKind='file';devBranchInfoBasePath=(Join-Path $root 'основная база')}
        $instanceId = 'a' * 32
        Mock Read-CurrentDevBranchStateForRoctupMcp { $primary }
        Mock Read-ItlOnDemandRuntimeState { $null }
        Mock Get-Setting { param($EnvName,$ConfigName,$Default) if ($EnvName -eq 'ITL_EXECUTION_GUARD_ROOT') { $guardRoot } else { $Default } }
        Mock Start-ItlOnDemandBackendInstance { throw 'planning must not start runtime' }
    }

    It 'plans exact resources without creating guard state or runtime locks' {
        $plan = Get-ItlOnDemandExecutionPlan -Family roctup -InstanceId $instanceId
        $plan.schemaVersion | Should -Be 2
        @($plan.bases).Count | Should -Be 1
        $plan.targetBase.path | Should -Be $primary.devBranchInfoBasePath
        $plan.guardRoot | Should -Match 'execution-guards-v2'
        (Test-Path -LiteralPath $plan.guardRoot) | Should -BeFalse
        (Test-Path -LiteralPath (Join-Path $root '.agent-1c/locks/ondemand-start.lock')) | Should -BeFalse
        Should -Invoke Start-ItlOnDemandBackendInstance -Times 0
    }

    It 'returns the execution plan through the private broker without runtime start' {
        $line = Invoke-ItlOnDemandBackendBroker -Operation execution-plan -Family roctup -InstanceId $instanceId
        $value = $line.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json
        $value.status | Should -Be 'planned'
        $value.executionGuard.schemaVersion | Should -Be 2
        @($value.executionGuard.bases).Count | Should -Be 1
        (Test-Path -LiteralPath (Join-Path $root '.agent-1c/locks/ondemand-start.lock')) | Should -BeFalse
        Should -Invoke Start-ItlOnDemandBackendInstance -Times 0
    }

    It 're-reads <Family> guard resources without resolving another interpreter for the admitted call' -ForEach @(
        @{Family = 'roctup'}, @{Family = 'vanessa-ui'}
    ) {
        Mock Get-VanessaServiceInfoBasePlan {
            param($State, $CandidateGeneration)
            $generation = if ($CandidateGeneration) { $CandidateGeneration } else { 'admitted-service' }
            [pscustomobject]@{kind = 'file'; path = (Join-Path $root $generation); generation = $generation}
        }
        $reserved = Get-ItlOnDemandExecutionPlan -Family $Family -InstanceId $instanceId
        $reserved.python = Join-Path $root 'started guard/python.exe'
        $primary.devBranchInfoBasePath = Join-Path $root 'новая база'
        Mock Get-Setting {
            param($EnvName, $ConfigName, $Default)
            switch ($EnvName) {
                'ITL_EXECUTION_GUARD_ROOT' { $guardRoot }
                'ITL_EXECUTION_GUARD_PYTHON' { Join-Path $root 'missing interpreter.exe' }
                default { $Default }
            }
        }
        $savedInvocation = $env:ITL_EXECUTION_INVOCATION
        try {
            $env:ITL_EXECUTION_INVOCATION = ''
            { Invoke-ItlOnDemandBackendBroker -Operation execution-plan -Family $Family -InstanceId $instanceId } | Should -Throw

            $env:ITL_EXECUTION_INVOCATION = @{ schemaVersion=2; context=@{ id='test' }; plan=$reserved } | ConvertTo-Json -Depth 10 -Compress
            $line = Invoke-ItlOnDemandBackendBroker -Operation execution-plan -Family $Family -InstanceId $instanceId
            $plan = ($line.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json).executionGuard
            $plan.python | Should -Be $reserved.python
            $plan.targetBase.path | Should -Be $primary.devBranchInfoBasePath
            $plan.bases.path | Should -Contain $primary.devBranchInfoBasePath
            if ($Family -eq 'vanessa-ui') {
                $plan.servicePlan.generation | Should -Be $reserved.servicePlan.generation
                $plan.bases.path | Should -Contain $reserved.servicePlan.path
                Should -Invoke Get-VanessaServiceInfoBasePlan -Times 1 -Exactly -ParameterFilter {
                    $CandidateGeneration -eq $reserved.servicePlan.generation
                }
            }
            Should -Invoke Start-ItlOnDemandBackendInstance -Times 0
        } finally { $env:ITL_EXECUTION_INVOCATION = $savedInvocation }
    }

    It 'revalidates an exact <Family> plan through the helper entry point' -ForEach @(
        @{Family = 'roctup'}, @{Family = 'vanessa-ui'}
    ) {
        $stateDirectory = Join-Path $root '.agent-1c/dev-branches'
        New-Item -ItemType Directory -Force -Path $stateDirectory | Out-Null
        git -C $root init -q -b itldev/test
        $LASTEXITCODE | Should -Be 0
        $configuration = @{ auxiliaryContours = @{ fixture = @{ baseMode = 'managed-file' } } }
        $configuration | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $root '.agent-1c/project.json') -Encoding UTF8
        $primary | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stateDirectory 'test.json') -Encoding UTF8
        $generation = 'c' * 32
        $invocation = @{ schemaVersion = 2; context = @{ id = 'test' }; plan = @{
                schemaVersion = 2; family = $Family; projectRoot = $root; auxiliaryContour = 'fixture'
                python = 'admitted-python.exe'; servicePlan = @{ generation = $generation }
            } }
        $previousInvocation = $env:ITL_EXECUTION_INVOCATION
        try {
            $env:ITL_EXECUTION_INVOCATION = $invocation | ConvertTo-Json -Depth 6 -Compress
            $result = & (Join-Path $PSHOME 'powershell.exe') -NoProfile -File $helper -ProjectRoot $root `
                -InternalOnDemandOperation execution-plan -InternalOnDemandFamily $Family `
                -InternalOnDemandInstanceId $instanceId -InternalOnDemandAuxiliaryContour fixture
            $LASTEXITCODE | Should -Be 0
            $line = $result | Where-Object { $_ -like 'ITL_ONDEMAND_RESULT=*' }
            $plan = ($line.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json).executionGuard
            $plan.python | Should -Be 'admitted-python.exe'
            $plan.targetBase.path | Should -Match '[\\/]auxiliary[\\/].+[\\/]fixture$'
            if ($Family -eq 'vanessa-ui') {
                $plan.bases.path | Should -Contain $primary.devBranchInfoBasePath
                $plan.servicePlan.generation | Should -Be $generation
                $plan.bases.path | Should -Contain $plan.servicePlan.path
            } else {
                @($plan.bases).Count | Should -Be 1
            }
            (Test-Path -LiteralPath (Join-Path $root '.agent-1c/locks/ondemand-start.lock')) | Should -BeFalse
        } finally { $env:ITL_EXECUTION_INVOCATION = $previousInvocation }
    }

    It 'emits the primary CFE failure and Unicode log on the existing broker channel' {
        $log = Join-Path $root 'Журнал применения клиентского расширения.log'
        Mock Read-ItlOnDemandExecutionInvocation { $null }
        Mock Start-ItlOnDemandBackendInstance {
            $script:LastLogPath = $log
            $errorCause = [InvalidOperationException]::new('GATE6_ROLLBACK_RECOVERY_FAILED: secondary failure')
            $errorCause.Data['ItlVanessaInstallExtension'] = 'client_mcp'
            $errorCause.Data['ItlCheckedLoadFailure'] = [pscustomobject]@{
                stage='apply-cfe'; logPath=$log; rollback='failed'
                primaryMessage='PLATFORM_APPLY_FAILED: Причина применения password=never-emit'
            }
            throw $errorCause
        }
        $resultLines = [Collections.Generic.List[string]]::new()
        try {
            Invoke-ItlOnDemandBackendBroker -Operation ensure -Family vanessa-ui -InstanceId $instanceId |
                ForEach-Object { $resultLines.Add([string]$_) }
            throw 'expected broker failure'
        } catch {
            $_.Exception.Message | Should -Match '^GATE6_ROLLBACK_RECOVERY_FAILED:'
        }
        $line = $resultLines | Where-Object { $_ -like 'ITL_ONDEMAND_RESULT=*' } | Select-Object -Last 1
        $line | Should -Not -Match '[^\x00-\x7f]|never-emit'
        $evidence = $line.Substring('ITL_ONDEMAND_RESULT='.Length) | ConvertFrom-Json
        $evidence.status | Should -Be 'failed'
        $evidence.logPath | Should -BeExactly $log
        $evidence.failure.extension | Should -Be 'client_mcp'
        $evidence.failure.stage | Should -Be 'apply-cfe'
        $evidence.failure.code | Should -Be 'PLATFORM_APPLY_FAILED'
        $evidence.failure.message | Should -Match 'Причина применения'
        $evidence.failure.rollback | Should -Be 'failed'
    }

    It 'rejects malformed signed invocation before backend work' {
        $saved = $env:ITL_EXECUTION_INVOCATION
        try {
            foreach ($raw in @('{broken','{}','{"schemaVersion":2,"context":{},"plan":{"schemaVersion":2,"family":"vanessa-ui"}}')) {
                $env:ITL_EXECUTION_INVOCATION = $raw
                { Invoke-ItlOnDemandBackendBroker -Operation ensure -Family roctup -InstanceId $instanceId } | Should -Throw '*ITL_ONDEMAND_EXECUTION_CONTEXT_INVALID*'
            }
            Should -Invoke Start-ItlOnDemandBackendInstance -Times 0
        } finally { $env:ITL_EXECUTION_INVOCATION = $saved }
    }

    It 'rejects target expansion when revalidating an inherited call' {
        $plan = Get-ItlOnDemandExecutionPlan -Family roctup -InstanceId $instanceId
        $invocation = [pscustomobject]@{schemaVersion=2;context=[pscustomobject]@{encoded='signed';key='private'};plan=$plan}
        $primary.devBranchInfoBasePath = Join-Path $root 'другая база'
        { Confirm-ItlOnDemandExecutionInvocation -Invocation $invocation -Operation ensure -Family roctup -InstanceId $instanceId } | Should -Throw '*PLAN_CHANGED*'
        Should -Invoke Start-ItlOnDemandBackendInstance -Times 0
    }

    It 'does not expose retained ownership or the old public handoff' {
        $gateway = Get-Content -LiteralPath (Join-Path $repo 'tools/itl-ondemand-mcp/gateway.go') -Raw -Encoding UTF8
        $runtime = Get-Content -LiteralPath (Join-Path $repo 'tools/itl-ondemand-mcp/database_runtime.go') -Raw -Encoding UTF8
        $gateway | Should -Not -Match 'finish_database_access'
        $runtime | Should -Match 'beginDatabaseCall'
        # The old public retained phase remains forbidden. An unfinished
        # execution's private cleanup owner is not that phase; the real Go
        # idle-release and failed-cleanup regressions exercise the OS handles.
        $runtime | Should -Not -Match '["'']retained["'']|finish_database_access'
    }
}
