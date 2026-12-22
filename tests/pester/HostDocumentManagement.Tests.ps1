BeforeAll {
    . (Join-Path $PSScriptRoot 'TestSupport.ps1')
    $RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $McpHostPath = Join-Path $RepoRoot 'vibecoding1c-mcp-host/install-vibecoding1c-mcp-host.ps1'
    . (Join-Path $RepoRoot 'scripts/host-test-runtime.ps1')
    $GuideHelper = Join-Path $RepoRoot '.agents/skills/itl-user-guides/scripts/find-user-guide.ps1'
}

Describe 'Installed 1C:DO guide helper' {
    BeforeEach {
        Mock Invoke-WebRequest {
            $message = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
            if ($message.method -eq 'notifications/initialized') { return }

            if ($message.method -eq 'initialize') {
                $type = 'application/json'
                $result = @{
                    serverInfo = @{ name = 'itl-document-management-mcp' }
                    protocolVersion = '2025-03-26'
                    instructions = 'Server instructions stay in the transport.'
                }
            } else {
                $type = 'text/event-stream; charset=utf-8'
                $result = @{ structuredContent = @{
                    title = 'Руководство пользователя'
                    tool = $message.params.name
                    arguments = $message.params.arguments
                } }
            }
            $json = @{ jsonrpc = '2.0'; id = $message.id; result = $result } | ConvertTo-Json -Depth 8 -Compress
            $payload = if ($type -like 'text/event-stream*') { "event: message`ndata: $json`n`n" } else { $json }
            [pscustomobject]@{
                Headers = @{ 'Content-Type' = $type }
                RawContentStream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($payload))
            }
        } -ParameterFilter { $Uri -eq 'http://dev-ermakov.itland.local:18008/mcp' }
    }

    It 'searches the corpus in one bounded call after initialization and preserves Cyrillic' {
        $query = 'Как настроить 1С:Аналитику для PM5?'
        $result = & $GuideHelper -Query $query | ConvertFrom-Json
        $result.title | Should -BeExactly 'Руководство пользователя' -Because ($result | ConvertTo-Json -Compress)
        $result.arguments.query | Should -BeExactly $query
        $result.arguments.limit | Should -Be 3
        $result.arguments.mode | Should -BeExactly 'meaning'
        $result.tool | Should -BeExactly 'search_documents'
        Should -Invoke Invoke-WebRequest -Exactly -Times 3
        Should -Invoke Invoke-WebRequest -Exactly -Times 1 -ParameterFilter {
            (([Text.Encoding]::UTF8.GetString($Body)) | ConvertFrom-Json).method -eq 'notifications/initialized'
        }
    }

    It 'opens a supplied card or file directly and preserves the continuation' {
        $link = 'e1cib/data/Справочник.ВнутренниеДокументы?ref=123'
        $result = & $GuideHelper -NavigationLink $link -FileId 'file-1' -Cursor 'page-2' | ConvertFrom-Json
        $result.arguments.navigation_link | Should -BeExactly $link -Because ($result | ConvertTo-Json -Compress)
        $result.arguments.file_id | Should -BeExactly 'file-1'
        $result.arguments.cursor | Should -BeExactly 'page-2'
        $result.tool | Should -BeExactly 'read_document'
    }

    It 'returns a source status immediately when the endpoint fails' {
        Mock Invoke-WebRequest { throw 'Fixture connection unavailable.' } -ParameterFilter {
            $Uri -eq 'http://dev-ermakov.itland.local:18008/mcp'
        }
        $result = & $GuideHelper -Query 'Инструкция' | ConvertFrom-Json
        $result.status | Should -BeExactly 'source_unavailable'
        Should -Invoke Invoke-WebRequest -Exactly -Times 1
    }
}

Describe '1C Document Management host component' {
    BeforeAll {
        $ComponentPython = Get-SourceHostTestPython -RepositoryRoot $RepoRoot -Component DocumentManagement
    }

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

    It 'auto-enables the shared server from its configured source and index paths' {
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
            (Get-EnabledServerIds -Config $data -Scope global) | Should -Contain 'document-management'
            $volumes = @(Resolve-ServerVolumes -Config $data -Server $server)
            $volumes.Count | Should -Be 2
            $volumes[0].host | Should -BeExactly $protected
            $volumes[0].readOnly | Should -BeTrue
            $volumes[1].container | Should -BeExactly '/data'
            $volumes[1].readOnly | Should -BeFalse
            Get-HostServerSafeHealthTool -ServerId 'document-management' | Should -BeExactly 'health'
        }
    }

    It 'ships document-management in the standard host configuration' {
        $example = Get-Content -LiteralPath (Join-Path $RepoRoot 'vibecoding1c-mcp-host/host.config.example.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        @($example.enabledServers.global) | Should -Contain 'document-management'
    }

    It 'does not start the server from placeholder paths before source settings exist' {
        $hostConfig = Join-Path $TestDrive 'host.json'
        $data = @{
            schemaVersion = 1
            stateRoot = $TestDrive
            enabledServers = @{global = @('mantis')}
            documentManagementServer = @{
                configPath = Join-Path $TestDrive 'missing settings.json'
                statePath = Join-Path $TestDrive 'данные индекса'
            }
        }
        $data | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $hostConfig -Encoding UTF8
        & {
            . $McpHostPath -Action status -ConfigPath $hostConfig *> $null
            (Get-EnabledServerIds -Config $data -Scope global) | Should -Not -Contain 'document-management'
        }
    }

    It 'documents corporate-network mode without client admission controls' {
        $readme = Get-Content -LiteralPath (Join-Path $RepoRoot 'vibecoding1c-mcp-host/document-management-mcp/README.md') -Raw -Encoding UTF8
        $readme | Should -Match 'не проверяет пользователей'
        $readme | Should -Match 'не требует клиентских токенов'
    }
}
