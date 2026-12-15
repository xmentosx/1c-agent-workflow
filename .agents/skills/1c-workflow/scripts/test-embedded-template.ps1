# Explicit binary transport check. The project still owns its build and the caller owns the source/IB identity.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AssetPath,
    [Parameter(Mandatory)][string]$TemplatePath,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$BuildSha256,
    [string]$ReadBackPath
)

$ErrorActionPreference = 'Stop'
$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$paths = [ordered]@{ asset = $AssetPath; template = $TemplatePath }
if ($PSBoundParameters.ContainsKey('ReadBackPath')) { $paths['readback'] = $ReadBackPath }
$files = [ordered]@{}
$handles = @()
try {
    foreach ($role in $paths.Keys) {
        $path = $paths[$role]
        if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "EMBEDDED_INPUT_MISSING: $role '$path'. Supply the exact file and repeat this check."
        }
        $file = Get-Item -LiteralPath $path -Force
        if ($file -isnot [IO.FileInfo] -or $file.FullName -in $files.Values) {
            throw "EMBEDDED_INPUT_INVALID: use distinct filesystem paths for the build, template and optional read-back."
        }
        $files[$role] = $file.FullName
        # Keep the inputs open through the comparison, allowing concurrent readers.
        $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', 'Read')
        $handles += $stream
        $digest = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash
        if ($digest -ine $BuildSha256) {
            $next = switch ($role) {
                asset { 'Rebuild from the intended sources and check the build digest.' }
                template { 'Preserve both files. Reconcile manual edits before embedding the approved build.' }
                readback { 'Check the target and loaded version. Repeat the affected load or export and read back again.' }
            }
            if ($role -eq 'template' -and $file.Name -eq 'Template.txt') {
                $next += ' For EDT text, also check Git checkout line endings (CRLF/LF) against the project packager. Recheck exact bytes after sync.'
            }
            throw "EMBEDDED_BYTES_CHANGED: $role sha256=$digest. $next"
        }
    }
    [pscustomobject]@{
        byteMatch = $true
        sha256 = $BuildSha256.ToLowerInvariant()
        bytes = $handles[0].Length
        compared = @($files.Keys)
    }
} finally {
    foreach ($handle in $handles) { $handle.Dispose() }
}
