[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding
$oldWorkspace = $env:GOWORK
$oldExe = $env:ITL_GATEWAY_TEST_EXE
$oldHash = $env:ITL_GATEWAY_TEST_HASH
$oldFacade = $env:ITL_CATALOG_TEST_EXE
$oldCgo = $env:CGO_ENABLED
$oldFlags = $env:GOFLAGS
$oldToolchain = $env:GOTOOLCHAIN
Push-Location -LiteralPath $PSScriptRoot
try {
    $env:GOWORK = 'off'
    $env:CGO_ENABLED = '0'
    $env:GOFLAGS = '-mod=readonly'
    $env:GOTOOLCHAIN = 'local'
    $toolchain = go version
    if ($LASTEXITCODE -ne 0 -or $toolchain -cne 'go version go1.26.4 windows/amd64') { throw 'Use the pinned Go 1.26.4 Windows amd64 toolchain.' }
    $inputs = @('go.mod', 'go.sum')
    $before = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
    go mod verify
    if ($LASTEXITCODE -ne 0) { throw 'Dependency verification failed.' }
    $out = Join-Path $PSScriptRoot 'build'
    [void][IO.Directory]::CreateDirectory($out)
    $env:ITL_CATALOG_TEST_EXE = Join-Path $out 'facade-catalog-test.exe'
    go -C ../itl-ondemand-mcp build -trimpath -buildvcs=false -o $env:ITL_CATALOG_TEST_EXE .
    if ($LASTEXITCODE -ne 0) {throw 'Local facade build failed.'}
    $hashes = foreach ($leaf in @('itl-code-mode.exe','rebuild.exe')) {
        $path = Join-Path $out $leaf
        go build -trimpath -buildvcs=false -ldflags '-s -w -buildid=' -o $path .
        if ($LASTEXITCODE -ne 0) { throw 'Local build failed.' }
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    }
    if ($hashes[0] -cne $hashes[1]) { throw 'Non-reproducible local build.' }
    $env:ITL_GATEWAY_TEST_EXE = Join-Path $out 'itl-code-mode.exe'
    $env:ITL_GATEWAY_TEST_HASH = $hashes[0]
    go test -timeout 60s ./...
    if ($LASTEXITCODE -ne 0) { throw 'Gateway tests failed.' }
    $after = @($inputs | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
    if (($before -join ',') -cne ($after -join ',')) {throw 'Module lock changed.'}
    $ver = & (Join-Path $out 'itl-code-mode.exe') --version
    if ($LASTEXITCODE -ne 0 -or !$ver) {throw 'No gateway version.'}
    $record = [ordered]@{version=$ver;toolchain=$toolchain;sha256=$hashes[0];modules=$after[0];checksums=$after[1];catalogVersion=1}
    $json = $record | ConvertTo-Json
    [IO.File]::WriteAllText((Join-Path $out 'local-build.json'), $json, [Text.UTF8Encoding]::new($false))
    $json
} finally {
    $env:GOWORK = $oldWorkspace
    $env:ITL_CATALOG_TEST_EXE = $oldFacade
    $env:ITL_GATEWAY_TEST_EXE = $oldExe
    $env:ITL_GATEWAY_TEST_HASH = $oldHash
    $env:CGO_ENABLED = $oldCgo
    $env:GOFLAGS = $oldFlags
    $env:GOTOOLCHAIN = $oldToolchain
    Pop-Location
}
