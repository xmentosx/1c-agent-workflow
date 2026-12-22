# Host lifecycle and shared mounts for the 1C:DO MCP. Corporate-network mode
# deliberately has no per-user admission list or client token.
function Get-DocumentManagementServerDefinition {
    return [pscustomobject][ordered]@{
        id = 'document-management'
        title = '1C Document Management'
        scope = 'global'
        image = 'itl/document-management-mcp:local'
        internalPort = 8000
        mcpNameTemplate = 'itl-document-management-mcp'
        containerNameTemplate = 'itl-document-management-mcp'
    }
}

function Get-DocumentManagementVolumes {
    param([object]$Config)

    $settings = Get-ObjectValue -Object $Config -Name 'documentManagementServer' -Default $null
    $configPath = [string](Get-ObjectValue -Object $settings -Name 'configPath' -Default '')
    $statePath = [string](Get-ObjectValue -Object $settings -Name 'statePath' -Default '')
    if (-not [IO.Path]::IsPathRooted($configPath) -or
        -not [IO.Path]::IsPathRooted($statePath) -or
        -not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw 'Set documentManagementServer.configPath to the protected settings file and statePath to an absolute, separate index directory, then repeat setup.'
    }
    $configPath = [IO.Path]::GetFullPath($configPath)
    $statePath = [IO.Path]::GetFullPath($statePath)
    $statePrefix = $statePath.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($configPath.StartsWith($statePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Keep the 1C:DO settings file outside the index directory, then repeat setup.'
    }
    [void][IO.Directory]::CreateDirectory($statePath)
    return @(
        [pscustomobject]@{ host = $configPath; container = '/config/settings.json'; readOnly = $true },
        [pscustomobject]@{ host = $statePath; container = '/data'; readOnly = $false }
    )
}
