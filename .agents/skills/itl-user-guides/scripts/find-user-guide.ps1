[CmdletBinding(DefaultParameterSetName = 'Search')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Search')]
    [ValidateNotNullOrEmpty()][ValidateLength(1, 1024)][string]$Query,
    [Parameter(ParameterSetName = 'Search')][ValidateSet('meaning', 'exact')][string]$Mode = 'meaning',
    [Parameter(ParameterSetName = 'Search')][ValidateRange(1, 15)][int]$Limit = 3,
    [Parameter(ParameterSetName = 'Search')][ValidateRange(0, 399)][int]$Offset = 0,
    [Parameter(Mandatory, ParameterSetName = 'Read')]
    [ValidateNotNullOrEmpty()][string]$NavigationLink,
    [Parameter(ParameterSetName = 'Read')][ValidateNotNullOrEmpty()][string]$FileId,
    [Parameter(ParameterSetName = 'Read')][ValidateNotNullOrEmpty()][string]$Cursor
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$encoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $encoding
$endpoint = 'http://dev-ermakov.itland.local:18008/mcp'
$headers = @{ Accept = 'application/json, text/event-stream' }
$budget = [Diagnostics.Stopwatch]::StartNew()

function Invoke-GuideMcpRequest([hashtable]$Message) {
    $remaining = 30 - [int][Math]::Floor($budget.Elapsed.TotalSeconds)
    if ($remaining -le 0) { throw '1C:DO request timed out.' }
    $body = $encoding.GetBytes(($Message | ConvertTo-Json -Depth 8 -Compress))
    $response = Invoke-WebRequest -Uri $endpoint -Method Post -Headers $headers -Body $body `
        -ContentType 'application/json' -MaximumRedirection 0 -TimeoutSec $remaining -UseBasicParsing
    if (-not $Message.ContainsKey('id')) { return }

    $raw = $encoding.GetString($response.RawContentStream.ToArray())
    $events = @($raw)
    if ($response.Headers['Content-Type'] -like 'text/event-stream*') {
        $events = foreach ($event in ($raw -split '\r?\n\r?\n')) {
            $lines = @($event -split '\r?\n' | Where-Object { $_ -clike 'data:*' } |
                ForEach-Object { $_.Substring(5).TrimStart(' ') })
            if ($lines.Count) { $lines -join "`n" }
        }
    }
    foreach ($event in $events) {
        $reply = $event | ConvertFrom-Json
        if (-not $reply.PSObject.Properties['id'] -or $reply.id -ne $Message.id) { continue }
        if (($reply.PSObject.Properties['error'] -and $reply.error) -or
            -not $reply.PSObject.Properties['result'] -or $null -eq $reply.result) {
            throw '1C:DO rejected the MCP request.'
        }
        return $reply.result
    }
    throw '1C:DO finished the MCP response without a result.'
}

if ($PSCmdlet.ParameterSetName -eq 'Read') {
    $tool = 'read_document'
    $arguments = @{ navigation_link = $NavigationLink }
    if ($FileId) { $arguments.file_id = $FileId }
    if ($Cursor) { $arguments.cursor = $Cursor }
} else {
    $tool = 'search_documents'
    $arguments = @{ query = $Query; mode = $Mode.ToLowerInvariant(); limit = $Limit; offset = $Offset }
}

try {
    $init = Invoke-GuideMcpRequest @{
        jsonrpc = '2.0'; id = 1; method = 'initialize'
        params = @{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'itl-user-guides'; version = '1' } }
    }
    if ($init.serverInfo.name -cne 'itl-document-management-mcp' -or -not $init.protocolVersion) {
        throw 'Unexpected MCP server at the 1C:DO endpoint.'
    }
    $headers['MCP-Protocol-Version'] = [string]$init.protocolVersion
    Invoke-GuideMcpRequest @{ jsonrpc = '2.0'; method = 'notifications/initialized' }
    $result = Invoke-GuideMcpRequest @{
        jsonrpc = '2.0'; id = 2; method = 'tools/call'
        params = @{ name = $tool; arguments = $arguments }
    }
    if ($result.PSObject.Properties['isError'] -and $result.isError) {
        $errorCode = [string]$result.content[0].text
        if ($errorCode -notin @('invalid_navigation_link', 'invalid_cursor', 'invalid_search_query', 'invalid_search_parameters')) {
            $errorCode = 'operation_failed'
        }
        @{ status = $errorCode } | ConvertTo-Json -Compress
    } elseif ($result.PSObject.Properties['structuredContent'] -and $null -ne $result.structuredContent) {
        $result.structuredContent | ConvertTo-Json -Depth 12 -Compress
    } else {
        throw 'Missing structured 1C:DO result.'
    }
} catch {
    @{ status = 'source_unavailable'; detail = $_.Exception.Message } | ConvertTo-Json -Compress
}
