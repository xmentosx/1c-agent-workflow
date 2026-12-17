. (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '.agents/skills/1c-workflow/scripts/lib/agent-1c.package-content.ps1')

function Get-ManagedTextOrBinarySha256 {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $normalizedBytes = $bytes
    if ([Array]::IndexOf($bytes, [byte]0) -lt 0) {
        try {
            $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
            $text = $strictUtf8.GetString($bytes)
            $normalizedText = $text.Replace("`r`n", "`n").Replace("`r", "`n")
            $normalizedBytes = [System.Text.Encoding]::UTF8.GetBytes($normalizedText)
        } catch {
            $normalizedBytes = $bytes
        }
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($normalizedBytes))).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-ManagedPackageInventory {
    param([string]$Root)
    $relativeRoots = @(
        ".agents\skills\1c-workflow",
        ".agents\skills\1c-workflow-fast",
        ".agents\skills\product-docs",
        ".agents\skills\itl-user-guides",
        ".agents\skills\itl-roctup-1c-data",
        ".agents\skills\itl-vanessa-ui-mcp",
        ".agents\skills\itl-remote-runner",
        ".agents\skills\itl-remote-agent",
        ".agents\skills\itl-performance",
        ".agents\skills\itl-document-change",
        ".agents\skills\itl-publish-change-to-mantis",
        "docs\itl-workflow",
        "templates"
    )
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($relativeRoot in $relativeRoots) {
        $fullRoot = Join-Path $Root $relativeRoot
        if (-not (Test-Path -LiteralPath $fullRoot -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $fullRoot -Recurse -File | Sort-Object FullName)) {
            $relative = $file.FullName.Substring($Root.TrimEnd('\', '/').Length).TrimStart('\', '/').Replace('\', '/')
            if (-not (Test-WorkflowPackageContentPath -RelativePath $relative)) { continue }
            $entries.Add([ordered]@{ path = $relative; sha256 = Get-ManagedTextOrBinarySha256 -Path $file.FullName }) | Out-Null
        }
    }
    foreach ($relativeFile in @("AGENT-INSTALL.md", "install-agent-1c-workflow.ps1")) {
        $fullPath = Join-Path $Root $relativeFile
        if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
            $entries.Add([ordered]@{ path = $relativeFile.Replace('\', '/'); sha256 = Get-ManagedTextOrBinarySha256 -Path $fullPath }) | Out-Null
        }
    }
    return @($entries | Sort-Object path)
}

function Get-ManagedPackageMismatches {
    param([object[]]$ExpectedInventory, [object[]]$ActualInventory)
    $expectedByPath = @{}
    foreach ($entry in $ExpectedInventory) { $expectedByPath[[string]$entry.path] = [string]$entry.sha256 }
    $actualByPath = @{}
    foreach ($entry in $ActualInventory) { $actualByPath[[string]$entry.path] = [string]$entry.sha256 }
    $mismatches = New-Object System.Collections.Generic.List[string]
    foreach ($path in @($expectedByPath.Keys | Sort-Object)) {
        if (-not $actualByPath.ContainsKey($path) -or $actualByPath[$path] -cne $expectedByPath[$path]) { $mismatches.Add($path) | Out-Null }
    }
    foreach ($path in @($actualByPath.Keys | Sort-Object)) {
        if (-not $expectedByPath.ContainsKey($path)) { $mismatches.Add($path) | Out-Null }
    }
    return $mismatches.ToArray()
}
