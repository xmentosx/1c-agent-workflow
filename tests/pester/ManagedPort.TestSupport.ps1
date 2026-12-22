# Free TCP ports for tests of the managed port allocator.

function Test-FreeTestPortBlock {
    param([int]$BasePort, [int]$Count)

    # The same two addresses Test-ItlTcpPortAvailable probes.
    for ($port = $BasePort; $port -lt ($BasePort + $Count); $port++) {
        foreach ($address in @([System.Net.IPAddress]::Any, [System.Net.IPAddress]::Loopback)) {
            $probe = New-Object System.Net.Sockets.TcpListener($address, $port)
            try { $probe.Start() } catch [System.Net.Sockets.SocketException] { return $false } finally { $probe.Stop() }
        }
    }
    return $true
}

# The allocator needs really free ports, so they cannot stay reserved for the
# scenario. Another process may take one at any moment: such an attempt proves
# nothing and is repeated on another block with a new registry. Any other
# outcome, assertion failures included, reaches the caller unchanged. The
# scenario must close its own listeners and tolerate being repeated.
function Invoke-WithFreeTestPorts {
    param(
        [ValidateRange(1, 10)][int]$Count,
        [string]$RegistryRoot,
        [scriptblock]$Scenario
    )

    $lastFailure = 'none'
    $oldPortRegistryHome = [Environment]::GetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", "Process")
    try {
        for ($attempt = 1; $attempt -le 10; $attempt++) {
            # Random start: parallel gates must not scan from the same port.
            # 41000..47999 is below the dynamic range and the product defaults.
            $basePort = 41000 + 10 * (Get-Random -Minimum 0 -Maximum 700)
            if (-not (Test-FreeTestPortBlock -BasePort $basePort -Count $Count)) { continue }
            [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", (Join-Path $RegistryRoot ("port-registry-" + [guid]::NewGuid().ToString("N"))), "Process")

            $output = @()
            $failure = $null
            try { $output = @(& $Scenario $basePort) } catch { $failure = $_ }
            if ($null -eq $failure) {
                if (Test-FreeTestPortBlock -BasePort $basePort -Count $Count) { return $output }
                continue
            }
            $lastFailure = $failure.Exception.Message
            # A listener of the scenario itself lost its port.
            if ($failure.Exception.GetBaseException() -is [System.Net.Sockets.SocketException]) { continue }
            if (Test-FreeTestPortBlock -BasePort $basePort -Count $Count) { throw $failure }
        }
    } finally {
        [Environment]::SetEnvironmentVariable("ITL_PORT_REGISTRY_HOME", $oldPortRegistryHome, "Process")
    }
    throw "Every test port block was taken by another process or left open by the scenario. Last failure: $lastFailure"
}
