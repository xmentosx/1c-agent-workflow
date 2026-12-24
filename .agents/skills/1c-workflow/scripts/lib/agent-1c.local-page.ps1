# One temporary page on the local address. It lives inside the command that asked
# for it, holds no project lock while a person thinks, and leaves nothing behind.
# Rules of the project stay with the owners called by the routes.

function New-ItlLocalPageKey {
    $bytes = [byte[]]::new(32)
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) } finally { $random.Dispose() }
    return ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

function Read-ItlLocalPageRequest {
    # Takes what has already arrived and never waits: browsers open connections
    # in advance and say nothing on them.
    param([Parameter(Mandatory)][object]$Connection)

    $stream = $Connection.client.GetStream()
    $chunk = [byte[]]::new(16384)
    while ($stream.DataAvailable) {
        $count = $stream.Read($chunk, 0, $chunk.Length)
        if ($count -le 0) { break }
        $Connection.data.Write($chunk, 0, $count)
        if ($Connection.data.Length -gt 1MB) { return [pscustomobject]@{ status = 413 } }
    }
    if ($null -eq $Connection.head) {
        $text = [Text.Encoding]::ASCII.GetString($Connection.data.GetBuffer(), 0, [int][Math]::Min($Connection.data.Length, 32768))
        $end = $text.IndexOf("`r`n`r`n", [StringComparison]::Ordinal)
        if ($end -lt 0) {
            if ($Connection.data.Length -ge 32768) { return [pscustomobject]@{ status = 431 } }
            return $null
        }
        $lines = $text.Substring(0, $end) -split "`r`n"
        if ($lines[0] -cnotmatch '^(GET|POST) (/[^ ]*) HTTP/1\.[01]$') { return [pscustomobject]@{ status = 400 } }
        $head = [pscustomobject]@{ method = $Matches[1]; target = $Matches[2]; headers = @{}; bodyStart = $end + 4; length = 0 }
        foreach ($line in @($lines | Select-Object -Skip 1)) {
            $colon = $line.IndexOf(':')
            if ($colon -lt 1) { return [pscustomobject]@{ status = 400 } }
            $name = $line.Substring(0, $colon).Trim().ToLowerInvariant()
            # A repeated header could be read differently by two readers.
            if ($head.headers.ContainsKey($name)) { return [pscustomobject]@{ status = 400 } }
            $head.headers[$name] = $line.Substring($colon + 1).Trim()
        }
        $length = 0
        if ($head.headers.ContainsKey('transfer-encoding') -or
            ($head.headers.ContainsKey('content-length') -and -not [int]::TryParse($head.headers['content-length'], [ref]$length)) -or $length -lt 0) {
            return [pscustomobject]@{ status = 400 }
        }
        $head.length = $length
        $Connection.head = $head
    }
    $head = $Connection.head
    if ($head.length -gt 1MB) { return [pscustomobject]@{ status = 413 } }
    if ($Connection.data.Length -lt $head.bodyStart + $head.length) { return $null }
    return [pscustomobject]@{
        status = 0; method = $head.method; target = $head.target; headers = $head.headers
        body = [Text.Encoding]::UTF8.GetString($Connection.data.GetBuffer(), $head.bodyStart, $head.length)
    }
}

function Send-ItlLocalPageResponse {
    param([Parameter(Mandatory)][object]$Connection, [int]$Status, [string]$Type = 'text/plain', [AllowEmptyString()][string]$Body = '', [string[]]$Headers = @())

    $reasons = @{ 200 = 'OK'; 303 = 'See Other'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 413 = 'Too Large'; 431 = 'Too Large'; 500 = 'Error' }
    $content = [Text.Encoding]::UTF8.GetBytes($Body)
    $lines = @("HTTP/1.1 $Status $($reasons[$Status])", "Content-Type: $Type; charset=utf-8", "Content-Length: $($content.Length)", 'Connection: close',
        'Cache-Control: no-store', 'X-Content-Type-Options: nosniff', 'Referrer-Policy: no-referrer') + $Headers
    $head = [Text.Encoding]::ASCII.GetBytes(($lines -join "`r`n") + "`r`n`r`n")
    try {
        $Connection.client.SendTimeout = 5000
        $stream = $Connection.client.GetStream()
        $stream.Write($head, 0, $head.Length)
        if ($content.Length) { $stream.Write($content, 0, $content.Length) }
        $stream.Flush()
        $Connection.client.LingerState = [Net.Sockets.LingerOption]::new($true, 2)
    } catch { Write-Verbose "The page closed the connection: $($_.Exception.Message)" }
}

function Get-ItlLocalPageAnswer {
    # Another user of a terminal server can reach this port. Without the one-time
    # key or the cookie it brings, a caller gets nothing about the project.
    param([Parameter(Mandatory)][object]$Request, [Parameter(Mandatory)][object]$Session, [Parameter(Mandatory)][hashtable]$Routes, [Parameter(Mandatory)][string]$Html)

    $denied = [pscustomobject]@{ status = 403; type = 'text/plain'; body = 'This page belongs to another window.'; headers = @() }
    if ([string]$Request.headers['host'] -cne $Session.host) { return $denied }
    if ($Request.method -ceq 'GET' -and $Session.key -and $Request.target -ceq "/?key=$($Session.key)") {
        $Session.key = ''
        $Session.opened = $true
        return [pscustomobject]@{ status = 303; type = 'text/plain'; body = ''; headers = @('Location: /', "Set-Cookie: $($Session.cookieName)=$($Session.cookie); Path=/; HttpOnly; SameSite=Strict") }
    }
    $cookies = @(([string]$Request.headers['cookie']) -split ';' | ForEach-Object { $_.Trim() })
    if ($cookies -cnotcontains "$($Session.cookieName)=$($Session.cookie)") { return $denied }
    if ($Request.method -ceq 'GET') {
        if ($Request.target -cne '/') { return [pscustomobject]@{ status = 404; type = 'text/plain'; body = ''; headers = @() } }
        $nonce = New-ItlLocalPageKey
        return [pscustomobject]@{ status = 200; type = 'text/html'; body = $Html.Replace('{{nonce}}', $nonce); headers = @(
            "Content-Security-Policy: default-src 'none'; script-src 'nonce-$nonce'; style-src 'nonce-$nonce'; connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'") }
    }
    if ([string]$Request.headers['origin'] -cne "http://$($Session.host)" -or [string]$Request.headers['content-type'] -notmatch '^application/json\b') { return $denied }
    if (-not $Routes.ContainsKey($Request.target)) { return [pscustomobject]@{ status = 404; type = 'text/plain'; body = ''; headers = @() } }
    $status = 200
    try {
        $value = & $Routes[$Request.target] $(if ($Request.body) { $Request.body | ConvertFrom-Json } else { [pscustomobject]@{} }) $Session
    } catch {
        $status = 400
        $value = [ordered]@{ error = $_.Exception.Message }
    }
    return [pscustomobject]@{ status = $status; type = 'application/json'; body = (ConvertTo-Json -InputObject $value -Depth 32 -Compress); headers = @() }
}

function Read-ItlLocalPageAsset {
    # Pages share their look and the way they call the script.
    param([Parameter(Mandatory)][string]$Name)

    $assets = Join-Path $script:Agent1cCoreRoot '..\..\assets'
    $html = Read-Utf8Text -Path (Join-Path $assets $Name)
    return $html.Replace('{{style}}', (Read-Utf8Text -Path (Join-Path $assets 'local-page.css'))).Replace('{{common}}', (Read-Utf8Text -Path (Join-Path $assets 'local-page.js'))).Replace('{{parts}}', (Read-Utf8Text -Path (Join-Path $assets 'components-view.js')))
}

function Invoke-ItlLocalPage {
    # Routes finish the page by setting $Session.outcome. Every other end leaves
    # the project as it was: 'cancelled', 'idle' or 'not-opened'.
    param(
        [Parameter(Mandatory)][string]$Html, [Parameter(Mandatory)][hashtable]$Routes, [Parameter(Mandatory)][scriptblock]$Open,
        [scriptblock]$OnWait = {}, [int]$IdleSeconds = 1800
    )

    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.ExclusiveAddressUse = $true
    $connections = [Collections.Generic.List[object]]::new()
    $listener.Start()
    try {
        $port = ([Net.IPEndPoint]$listener.LocalEndpoint).Port
        # Cookies ignore the port, so two pages of one person need two names.
        $session = [pscustomobject]@{
            host = "127.0.0.1:$port"; key = (New-ItlLocalPageKey); cookie = (New-ItlLocalPageKey); cookieName = "itl_$port"
            opened = $false; outcome = ''; value = $null
        }
        & $Open "http://$($session.host)/?key=$($session.key)" | Out-Null
        $active = [Diagnostics.Stopwatch]::StartNew()
        while (-not $session.outcome) {
            & $OnWait $session | Out-Null
            if ($active.Elapsed.TotalSeconds -ge $IdleSeconds) { $session.outcome = $(if ($session.opened) { 'idle' } else { 'not-opened' }); break }
            while ($listener.Pending()) {
                $client = $listener.AcceptTcpClient()
                if ($connections.Count -ge 64) { $client.Close(); continue }
                $connections.Add([pscustomobject]@{ client = $client; data = [IO.MemoryStream]::new(); head = $null; since = [Diagnostics.Stopwatch]::StartNew() })
            }
            $busy = $false
            foreach ($connection in $connections.ToArray()) {
                $done = $connection.since.Elapsed.TotalSeconds -gt 30
                try {
                    $request = Read-ItlLocalPageRequest -Connection $connection
                    if ($null -ne $request) {
                        $busy = $true
                        $done = $true
                        if ($request.status) { Send-ItlLocalPageResponse -Connection $connection -Status $request.status }
                        else {
                            $answer = Get-ItlLocalPageAnswer -Request $request -Session $session -Routes $Routes -Html $Html
                            if ($answer.status -ne 403) { $active.Restart() }
                            Send-ItlLocalPageResponse -Connection $connection -Status $answer.status -Type $answer.type -Body $answer.body -Headers $answer.headers
                        }
                    }
                } catch [IO.IOException] { $done = $true }
                if ($done) { $connection.client.Close(); [void]$connections.Remove($connection) }
                if ($session.outcome) { break }
            }
            if (-not $busy) { Start-Sleep -Milliseconds 50 }
        }
        return [pscustomobject]@{ outcome = $session.outcome; value = $session.value }
    } finally {
        foreach ($connection in $connections) { $connection.client.Close() }
        $listener.Stop()
    }
}
