BeforeAll {
    $env:ITL_UI_TOOLS_AUTO_INSTALL = 'skip'
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $McpHostPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/install-vibecoding1c-mcp-host.ps1'
    . (Join-Path $RepoRoot 'scripts/host-test-runtime.ps1')
    $SourceTestPython = Get-SourceHostTestPython -RepositoryRoot $RepoRoot -Component 'Mantis'
}

Describe 'HostMantis component regressions' {
    It 'bounds organization feedback through the real Writer journal' {
        $testPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/mantis-ticket-mcp/test_feedback.py'
        $previousPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & $SourceTestPython -X utf8 -B $testPath 2>&1
            $testExit = $LASTEXITCODE
        } finally { $ErrorActionPreference = $previousPreference }
        $testExit | Should -Be 0 -Because ($output -join [Environment]::NewLine)
        ($output -join [Environment]::NewLine) | Should -Match 'Ran 6 tests'
    }

    It 'applies project unions before the original candidate cap and binds cursors to scope' {
        $previousPreference=$ErrorActionPreference
        try {
            $ErrorActionPreference='Continue'
            $output = & $SourceTestPython -X utf8 -B (Join-Path $RepoRoot 'vibecoding1c-mcp-host/mantis-ticket-mcp/test_project_scope.py') 2>&1
            $testExit=$LASTEXITCODE
        } finally { $ErrorActionPreference=$previousPreference }
        $testExit | Should -Be 0 -Because ($output -join [Environment]::NewLine)
        ($output -join [Environment]::NewLine) | Should -Match 'Ran 4 tests'
    }
    It "keeps the Mantis MCP transport stateless" {
        $testPath = Join-Path $RepoRoot "vibecoding1c-mcp-host\mantis-ticket-mcp\test_server.py"
        $previousErrorActionPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = "Continue"
            $output = & $SourceTestPython -X utf8 -B $testPath 2>&1
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $previousErrorActionPreference
        }
        $exitCode | Should -Be 0 -Because ($output -join [Environment]::NewLine)
        ($output -join [Environment]::NewLine) | Should -Match "Ran 12 tests"
    }

    It "qualifies Mantis delta, recovery and write journal through UTF-8 native transport" {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1')
        $script:ProjectRoot = $RepoRoot
        $testPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/mantis-ticket-mcp/test_index.py'
        $result = Invoke-ItlNativeProcessCapture -FilePath $SourceTestPython -Arguments @('-X', 'utf8', $testPath)
        $result.exitCode | Should -Be 0 -Because $result.stderr
        $result.stderr | Should -Match 'OK'
        $result.stdout | Should -Match ([regex]::Escape('Mantis UTF-8: путь с пробелом / original имя.txt'))
    }

    It 'extracts bounded text attachments with line coordinates' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1')
        $script:ProjectRoot = $RepoRoot
        $testPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/mantis-ticket-mcp/test_extract.py'
        $result = Invoke-ItlNativeProcessCapture -FilePath $SourceTestPython -Arguments @('-X', 'utf8', '-B', $testPath, 'TextExtractionTests')
        $result.exitCode | Should -Be 0 -Because $result.stderr
        $result.stderr | Should -Match 'Ran 2 tests'
    }

    It 'proves native search lookup preserves source identity and scope' {
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
        . (Join-Path $RepoRoot '.agents/skills/1c-workflow/scripts/lib/agent-1c.vanessa.ps1')
        $script:ProjectRoot = $RepoRoot
        $testPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/mantis-ticket-mcp/test_search_lookup.py'
        $result = Invoke-ItlNativeProcessCapture -FilePath $SourceTestPython -Arguments @('-X', 'utf8', '-B', $testPath)
        $result.exitCode | Should -Be 0 -Because $result.stderr
        $result.stderr | Should -Match 'OK'
    }
}
