# Host lifecycle and private mounts for the opt-in 1C:DO MCP.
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

function Get-DocumentManagementPortMappings {
    param([object]$Config, [object]$Runtime, [object[]]$Volumes)

    $settingsFile = ($Volumes | Where-Object container -eq '/config/settings.json').host
    $settings = Read-JsonFile -Path $settingsFile
    $ports = "$($Runtime.hostPort):$($Runtime.internalPort)"
    if ((Get-ObjectValue -Object $settings -Name 'access_mode' -Default 'token') -ne 'corporate_network') {
        return @('-p', $ports)
    }

    $hostSettings = Get-ObjectValue -Object $Config -Name 'documentManagementServer' -Default $null
    $address = [string](Get-ObjectValue -Object $hostSettings -Name 'lanAddress' -Default '')
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($address, [ref]$ip) -or
        $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
        $address -cne $ip.ToString()) {
        throw 'Set documentManagementServer.lanAddress to the private IPv4 address of the corporate interface, then repeat setup.'
    }
    $bytes = $ip.GetAddressBytes()
    $private = $bytes[0] -eq 10 -or
        ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168)
    if (-not $private) {
        throw 'Corporate network mode requires a private IPv4 listener. Set lanAddress to the corporate interface and repeat setup.'
    }
    return @('-p', ($address + ':' + $ports), '-p', ('127.0.0.1:' + $ports))
}
