BeforeAll {
    $env:ITL_UI_TOOLS_AUTO_INSTALL = 'skip'
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $McpHostPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/install-vibecoding1c-mcp-host.ps1'
    . (Join-Path $RepoRoot 'scripts/host-test-runtime.ps1')
    $SourceTestPython = Get-SourceHostTestPython -RepositoryRoot $RepoRoot -Component Native
}

Describe 'EDT host offline contracts' {
    It 'checks projection, identity, diagnostics, isolation and recovery without a live installation' {
        $test = Join-Path $RepoRoot 'vibecoding1c-mcp-host/edt-validation-mcp/test_validation.py'
        $original = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & $SourceTestPython -B -X utf8 $test 2>&1
            $rc = $LASTEXITCODE
        } finally { $ErrorActionPreference = $original }
        $rc | Should -Be 0 -Because ($output -join [Environment]::NewLine)
    }
}
