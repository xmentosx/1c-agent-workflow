BeforeAll {
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $McpHostPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/install-vibecoding1c-mcp-host.ps1'
    . (Join-Path $RepoRoot 'scripts/host-test-runtime.ps1')
    $ComponentPython = Get-SourceHostTestPython -RepositoryRoot $RepoRoot -Component DocumentManagement
}

Describe '1C Document Management host component' {
    It 'runs SOAP, access, recovery, extraction, search and HTTP tool regressions' {
        $hostConfig = Join-Path $TestDrive 'host.json'
        @{schemaVersion=1; stateRoot=$TestDrive} | ConvertTo-Json | Set-Content -LiteralPath $hostConfig -Encoding UTF8
        & {
            . $McpHostPath -Action status -ConfigPath $hostConfig *> $null
            $path = Join-Path $RepoRoot 'vibecoding1c-mcp-host/document-management-mcp/test_document_management.py'
            $result = Invoke-ProcessWithTimeout -FilePath $ComponentPython -Arguments @('-X','utf8','-B',$path) -TimeoutSec 120
            $result.exitCode | Should -Be 0 -Because ($result.lines -join [Environment]::NewLine)
            ($result.lines -join [Environment]::NewLine) | Should -Match 'OK'
        }
    }

    It 'registers the server as opt-in and separates the read-only settings from the index' {
        $hostConfig = Join-Path $TestDrive 'host.json'
        $protected = Join-Path $TestDrive 'настройки доступа.json'
        '{}' | Set-Content -LiteralPath $protected -Encoding UTF8
        $data = @{
            schemaVersion = 1
            stateRoot = $TestDrive
            enabledServers = @{global = @('mantis')}
            documentManagementServer = @{
                configPath = $protected
                statePath = Join-Path $TestDrive 'данные индекса'
            }
        }
        $data | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $hostConfig -Encoding UTF8
        & {
            . $McpHostPath -Action status -ConfigPath $hostConfig *> $null
            $manifest = Add-HostVirtualServersToManifest -Manifest @{servers = @()} -Config $data
            $server = $manifest.servers | Where-Object id -eq 'document-management'
            $server.mcpNameTemplate | Should -BeExactly 'itl-document-management-mcp'
            (Get-EnabledServerIds -Config $data -Scope global) | Should -Not -Contain 'document-management'
            $volumes = @(Resolve-ServerVolumes -Config $data -Server $server)
            $volumes.Count | Should -Be 2
            $volumes[0].host | Should -BeExactly $protected
            $volumes[0].readOnly | Should -BeTrue
            $volumes[1].container | Should -BeExactly '/data'
            $volumes[1].readOnly | Should -BeFalse
            Get-HostServerSafeHealthTool -ServerId 'document-management' | Should -BeExactly 'health'

            $runtime = @{hostPort=18008; internalPort=8000}
            @(Get-DocumentManagementPortMappings -Config $data -Runtime $runtime -Volumes $volumes) | Should -Be @('-p','18008:8000')
            '{"access_mode":"corporate_network"}' | Set-Content -LiteralPath $protected -Encoding UTF8
            { Get-DocumentManagementPortMappings -Config $data -Runtime $runtime -Volumes $volumes } | Should -Throw '*lanAddress*'
            $data.documentManagementServer.lanAddress = '0.0.0.0'
            { Get-DocumentManagementPortMappings -Config $data -Runtime $runtime -Volumes $volumes } | Should -Throw '*private IPv4*'
            $data.documentManagementServer.lanAddress = '10.0.12.53'
            @(Get-DocumentManagementPortMappings -Config $data -Runtime $runtime -Volumes $volumes) | Should -Be @(
                '-p','10.0.12.53:18008:8000','-p','127.0.0.1:18008:8000'
            )
        }
    }
}
