# Package transport excludes disposable Python output, as in the source .gitignore.
# Snapshot/rollback callers copy raw bytes and must not use this filter.
# This manifest is the single source for bootstrap, update-workflow and source-E2E
# package ownership. New managed directories must be added here first.
function Get-WorkflowPackageManagedPathManifest {
    return [pscustomobject][ordered]@{
        schemaVersion = 1
        directories = @(
            '.agents\skills\1c-workflow',
            '.agents\skills\1c-workflow-fast',
            '.agents\skills\product-docs',
            '.agents\skills\itl-user-guides',
            '.agents\skills\itl-roctup-1c-data',
            '.agents\skills\itl-vanessa-ui-mcp',
            '.agents\skills\itl-remote-runner',
            '.agents\skills\itl-remote-agent',
            '.agents\skills\itl-performance',
            '.agents\skills\itl-document-change',
            '.agents\skills\itl-publish-change-to-mantis',
            'docs\itl-workflow',
            'templates'
        )
        optionalDirectories = @(
            '.agents\skills\itl-user-guides',
            '.agents\skills\itl-document-change',
            '.agents\skills\itl-publish-change-to-mantis'
        )
        files = @('install-agent-1c-workflow.ps1', 'AGENT-INSTALL.md')
        requiredFiles = @(
            '.agents\skills\1c-workflow\scripts\lib\agent-1c.package-content.ps1',
            '.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1',
            '.agents\skills\1c-workflow\scripts\execution-guard-cutover.ps1',
            '.agents\skills\1c-workflow\chatgpt\mcp_bridge.py',
            '.agents\skills\1c-workflow-fast\SKILL.md',
            '.agents\skills\product-docs\SKILL.md',
            '.agents\skills\itl-roctup-1c-data\SKILL.md',
            '.agents\skills\itl-vanessa-ui-mcp\SKILL.md',
            '.agents\skills\itl-remote-runner\SKILL.md',
            '.agents\skills\itl-remote-agent\SKILL.md',
            '.agents\skills\itl-performance\SKILL.md',
            '.agents\skills\itl-user-guides\SKILL.md',
            '.agents\skills\itl-user-guides\scripts\find-user-guide.ps1',
            '.agents\skills\itl-document-change\SKILL.md',
            '.agents\skills\itl-document-change\references\document-contract.md',
            '.agents\skills\itl-document-change\agents\openai.yaml',
            '.agents\skills\itl-publish-change-to-mantis\SKILL.md',
            '.agents\skills\itl-publish-change-to-mantis\references\mantis-publication.md',
            '.agents\skills\itl-publish-change-to-mantis\agents\openai.yaml',
            'templates\project.json',
            'templates\dependency-lock.json',
            'templates\USER-RULES.append.md'
        )
    }
}

function Test-WorkflowPackageManifestOptionalPath {
    param([Parameter(Mandatory = $true)][string]$Path, [object]$Manifest = $null)
    if ($null -eq $Manifest) { $Manifest = Get-WorkflowPackageManagedPathManifest }
    $normalized = $Path.Replace('/', '\').TrimEnd('\')
    foreach ($directory in @($Manifest.optionalDirectories)) {
        $prefix = ([string]$directory).Replace('/', '\').TrimEnd('\')
        if ($normalized -eq $prefix -or $normalized.StartsWith($prefix + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-WorkflowPackageContentPath {
    param([Parameter(Mandatory = $true)][string]$RelativePath)

    $parts = $RelativePath.Replace('\', '/').Split('/')
    foreach ($part in $parts) {
        if ([string]::Equals($part, '__pycache__', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return -not $RelativePath.EndsWith('.pyc', [StringComparison]::OrdinalIgnoreCase)
}

function Copy-WorkflowPackageDirectoryContent {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )

    New-Item -ItemType Directory -Path $DestinationPath -Force -ErrorAction Stop | Out-Null
    foreach ($item in @(Get-ChildItem -LiteralPath $SourcePath -Force -ErrorAction Stop)) {
        if (-not (Test-WorkflowPackageContentPath -RelativePath $item.Name)) { continue }
        $destination = Join-Path $DestinationPath $item.Name
        if ($item.PSIsContainer) {
            Copy-WorkflowPackageDirectoryContent -SourcePath $item.FullName -DestinationPath $destination
        } else {
            Copy-Item -LiteralPath $item.FullName -Destination $destination -Force -ErrorAction Stop
        }
    }
}
