[CmdletBinding()]
param(
    [string]$ProjectRoot = (Get-Location).Path,
    [string]$SourceRoot = $PSScriptRoot,
    [switch]$NoInit,
    [ValidateSet("wizard", "json", "configured", "resume", "standalone")]
    [string]$InitMode = "wizard",
    [string]$InitAnswersPath = "",
    [string]$ProjectComponentsPath = "",
    [string]$ResumeRunStatusPath = "",
    [ValidateSet("codex", "kilocode", "claude-code", "cursor", "opencode", "kimi", "qwen", "command-code", "cline", "pi")]
    [string]$AgentTarget = "",
    [string]$CatalogProjectId = '',
    [string]$CatalogProfileId = '',
    [ValidateSet("", "opus5", "sonnet5", "fable5", "gpt56", "gpt6", "off")]
    [string]$AgentModel = "",
    [Nullable[int]]$InitMaxWaitSeconds = $null,
    [switch]$KeepWindowOnFailure,
    [switch]$SkipWorkflowSourceFreshnessCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$utf8 = New-Object System.Text.UTF8Encoding $false
[Console]::InputEncoding = $utf8
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

function Get-BootstrapUtf8Text {
    param([string]$Base64)
    return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Base64))
}

if ($null -ne $InitMaxWaitSeconds -and ($InitMaxWaitSeconds -lt 1 -or $InitMaxWaitSeconds -gt 86400)) {
    throw "InitMaxWaitSeconds must be between 1 and 86400."
}

function Normalize-Agent1cFullPathText {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) {
        return $Path
    }

    $root = [System.IO.Path]::GetPathRoot($Path)
    $trimmed = $Path.TrimEnd("\", "/")
    if ([string]::IsNullOrEmpty($trimmed)) {
        return $Path
    }

    if ($root -and $trimmed -eq $root.TrimEnd("\", "/")) {
        return $root
    }
    return $trimmed
}

function Resolve-Agent1cFullPath {
    param([AllowNull()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ""
    }

    $full = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
    if (Test-Path -LiteralPath $full -ErrorAction SilentlyContinue) {
        try {
            return (Normalize-Agent1cFullPathText -Path (Get-Item -LiteralPath $full -ErrorAction Stop).FullName)
        } catch {
        }
    }

    $segments = [System.Collections.Generic.List[string]]::new()
    $current = $full
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if (Test-Path -LiteralPath $current -ErrorAction SilentlyContinue) {
            try {
                $resolved = (Get-Item -LiteralPath $current -ErrorAction Stop).FullName
                for ($i = $segments.Count - 1; $i -ge 0; $i--) {
                    $resolved = Join-Path $resolved $segments[$i]
                }
                return (Normalize-Agent1cFullPathText -Path $resolved)
            } catch {
            }
        }

        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }

        $leaf = Split-Path -Leaf $current
        if (-not [string]::IsNullOrEmpty($leaf)) {
            $segments.Add($leaf) | Out-Null
        }
        $current = $parent
    }

    return (Normalize-Agent1cFullPathText -Path $full)
}

function Get-FullPathNormalized {
    param([string]$Path)

    return (Resolve-Agent1cFullPath -Path $Path)
}

function Assert-BootstrapProjectRootPathBudget {
    param([Parameter(Mandatory = $true)][string]$ProjectRoot)

    $maximumLength = 35
    $resolvedRoot = Resolve-Agent1cFullPath -Path $ProjectRoot
    if ($resolvedRoot.Length -le $maximumLength) {
        return
    }

    $lines = @(
        ((Get-BootstrapUtf8Text "0J3QtdCy0L7Qt9C80L7QttC90L4g0LjQvdC40YbQuNCw0LvQuNC30LjRgNC+0LLQsNGC0Ywg0L/RgNC+0LXQutGCOiDQv9C+0LvQvdGL0Lkg0L/Rg9GC0Ywg0YHQvtC00LXRgNC20LjRgiB7MH0g0YHQuNC80LLQvtC70L7Qsiwg0LHQtdC30L7Qv9Cw0YHQvdGL0Lkg0LzQsNC60YHQuNC80YPQvCDigJQgezF9Lg==") -f $resolvedRoot.Length, $maximumLength),
        ((Get-BootstrapUtf8Text "0J/Rg9GC0Yw6IHswfQ==") -f $resolvedRoot),
        (Get-BootstrapUtf8Text "0J7Qs9GA0LDQvdC40YfQtdC90LjQtSDRgdCy0Y/Qt9Cw0L3QviDRgSBNQVhfUEFUSD0yNjAg0Lgg0LTQu9C40L3QvdGL0LzQuCDQuNC80LXQvdCw0LzQuCDRhNCw0LnQu9C+0LIg0LjRgdGF0L7QtNC90LjQutC+0LIg0LrQvtC90YTQuNCz0YPRgNCw0YbQuNC5INC4INGA0LDRgdGI0LjRgNC10L3QuNC5IDHQoS4=")
    )

    $profileRoot = [Environment]::GetFolderPath("UserProfile")
    if (-not [string]::IsNullOrWhiteSpace($profileRoot)) {
        $profileRoot = Resolve-Agent1cFullPath -Path $profileRoot
        $profilePrefix = $profileRoot.TrimEnd("\", "/") + "\"
        if ($resolvedRoot.StartsWith($profilePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $recommendedParent = Join-Path $profileRoot "W"
            $maximumProjectNameLength = $maximumLength - $recommendedParent.Length - 1
            if ($maximumProjectNameLength -gt 0) {
                $lines += @(
                    (Get-BootstrapUtf8Text "0JTQu9GPINC/0YDQvtC10LrRgtCwINCyINC/0YDQvtGE0LjQu9C1INC/0L7Qu9GM0LfQvtCy0LDRgtC10LvRjyDRgNC10LrQvtC80LXQvdC00YPQtdGC0YHRjyDRgdC+0LfQtNCw0YLRjCDQutC+0YDQvtGC0LrQuNC5INGA0LDQsdC+0YfQuNC5INC60LDRgtCw0LvQvtCzOg=="),
                    $recommendedParent,
                    ((Get-BootstrapUtf8Text "0JIg0L3RkdC8INC40LzRjyDQv9Cw0L/QutC4INC/0YDQvtC10LrRgtCwINC80L7QttC10YIg0YHQvtC00LXRgNC20LDRgtGMINC90LUg0LHQvtC70LXQtSB7MH0g0YHQuNC80LLQvtC70L7Qsi4=") -f $maximumProjectNameLength)
                )
            }
        }
    }

    throw ($lines -join [Environment]::NewLine)
}

function Invoke-BootstrapGitCapture {
    param(
        [string]$Root,
        [string[]]$Arguments
    )

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = @(& git -C $Root @Arguments 2>$null)
        if ($LASTEXITCODE -ne 0) {
            return @()
        }
        return @($output | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

function ConvertTo-BootstrapRepositoryIdentity {
    param([string]$Repository)

    $value = ([string]$Repository).Trim()
    if (-not $value) {
        return ""
    }

    if ($value -match '^[^@]+@(?<host>[^:]+):(?<path>.+)$') {
        $value = "$($Matches.host)/$($Matches.path)"
    } else {
        $uri = $null
        if ([System.Uri]::TryCreate($value, [System.UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -ne "file") {
            $value = $uri.Host + $uri.AbsolutePath
        }
    }

    $value = $value.Replace("\", "/").TrimEnd("/")
    if ($value.EndsWith(".git", [System.StringComparison]::OrdinalIgnoreCase)) {
        $value = $value.Substring(0, $value.Length - 4)
    }
    return $value.ToLowerInvariant()
}

function Assert-BootstrapWorkflowSourceFreshness {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$ExpectedRepository = "https://github.com/xmentosx/1c-agent-workflow.git",
        [string]$ExpectedRef = "master"
    )

    $localCommit = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("rev-parse", "HEAD") | Select-Object -First 1)
    $origin = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("remote", "get-url", "origin") | Select-Object -First 1)
    if ($localCommit.Count -eq 0 -or $origin.Count -eq 0) {
        if (Test-Path -LiteralPath (Join-Path $Root ".git") -ErrorAction SilentlyContinue) {
            throw (@(
                ((Get-BootstrapUtf8Text "0J3QtSDRg9C00LDQu9C+0YHRjCDQv9GA0L7QstC10YDQuNGC0Ywg0LDQutGC0YPQsNC70YzQvdGL0LkgY29tbWl0INGD0LTQsNC70ZHQvdC90L7QuSDQstC10YLQutC4ICd7MH0nINC90LAgb3JpZ2luLg==") -f $ExpectedRef),
                (Get-BootstrapUtf8Text "0JjQvdC40YbQuNCw0LvQuNC30LDRhtC40Y8g0L7RgdGC0LDQvdC+0LLQu9C10L3QsCDQtNC+INC60L7Qv9C40YDQvtCy0LDQvdC40Y8g0YTQsNC50LvQvtCyLiDQn9GA0L7QstC10YDRjNGC0LUg0LTQvtGB0YLRg9C/INC6IG9yaWdpbiDQuCDQv9C+0LLRgtC+0YDQuNGC0LUg0YEg0L3QvtCy0YvQvCBjbG9uZS4=")
            ) -join [Environment]::NewLine)
        }
        return
    }

    $originUrl = [string]$origin[0]
    $originIdentity = ConvertTo-BootstrapRepositoryIdentity -Repository $originUrl
    $canonicalIdentity = ConvertTo-BootstrapRepositoryIdentity -Repository "https://github.com/xmentosx/1c-agent-workflow.git"
    if ($originIdentity -ne $canonicalIdentity -and $originIdentity -ne (ConvertTo-BootstrapRepositoryIdentity -Repository $ExpectedRepository)) {
        return
    }

    $trackedChanges = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("status", "--porcelain", "--untracked-files=no"))
    if ($trackedChanges.Count -gt 0) {
        throw (@(
            (Get-BootstrapUtf8Text "0JjRgdGC0L7Rh9C90LjQuiBJVEwgd29ya2Zsb3cg0YHQvtC00LXRgNC20LjRgiB0cmFja2VkLdC40LfQvNC10L3QtdC90LjRjywg0L/QvtGN0YLQvtC80YMg0LXQs9C+INCw0LrRgtGD0LDQu9GM0L3QvtGB0YLRjCDQvdC10LvRjNC30Y8g0L/QvtC00YLQstC10YDQtNC40YLRjC4="),
            ((Get-BootstrapUtf8Text "0J/Rg9GC0Ywg0LjRgdGC0L7Rh9C90LjQutCwOiB7MH0=") -f $Root),
            ((Get-BootstrapUtf8Text "0JjRgdC/0L7Qu9GM0LfRg9C50YLQtSDQvdC+0LLRi9C5INGH0LjRgdGC0YvQuSBjbG9uZSDQstC10YLQutC4ICd7MH0nINC4INC/0L7QstGC0L7RgNC40YLQtSBib290c3RyYXAuINCd0LUg0LjRgdC/0L7Qu9GM0LfRg9C50YLQtSDRgdGD0YnQtdGB0YLQstGD0Y7RidC40Lkg0LLRgNC10LzQtdC90L3Ri9C5IGNsb25lLg==") -f $ExpectedRef)
        ) -join [Environment]::NewLine)
    }

    $remoteLines = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("ls-remote", "--exit-code", "origin", "refs/heads/$ExpectedRef"))
    $remoteCommit = ""
    if ($remoteLines.Count -gt 0 -and ([string]$remoteLines[0]) -match '^(?<commit>[0-9a-fA-F]{40})\s+') {
        $remoteCommit = $Matches.commit.ToLowerInvariant()
    }
    if (-not $remoteCommit) {
        throw (@(
            ((Get-BootstrapUtf8Text "0J3QtSDRg9C00LDQu9C+0YHRjCDQv9GA0L7QstC10YDQuNGC0Ywg0LDQutGC0YPQsNC70YzQvdGL0LkgY29tbWl0INGD0LTQsNC70ZHQvdC90L7QuSDQstC10YLQutC4ICd7MH0nINC90LAgb3JpZ2luLg==") -f $ExpectedRef),
            (Get-BootstrapUtf8Text "0JjQvdC40YbQuNCw0LvQuNC30LDRhtC40Y8g0L7RgdGC0LDQvdC+0LLQu9C10L3QsCDQtNC+INC60L7Qv9C40YDQvtCy0LDQvdC40Y8g0YTQsNC50LvQvtCyLiDQn9GA0L7QstC10YDRjNGC0LUg0LTQvtGB0YLRg9C/INC6IG9yaWdpbiDQuCDQv9C+0LLRgtC+0YDQuNGC0LUg0YEg0L3QvtCy0YvQvCBjbG9uZS4=")
        ) -join [Environment]::NewLine)
    }

    $localCommitText = ([string]$localCommit[0]).ToLowerInvariant()
    if ($localCommitText -ne $remoteCommit) {
        throw (@(
            (Get-BootstrapUtf8Text "0JjRgdGC0L7Rh9C90LjQuiBJVEwgd29ya2Zsb3cg0YPRgdGC0LDRgNC10Lsg0Lgg0L3QtSDQsdGD0LTQtdGCINC40YHQv9C+0LvRjNC30L7QstCw0L0g0LTQu9GPINC40L3QuNGG0LjQsNC70LjQt9Cw0YbQuNC4Lg=="),
            ((Get-BootstrapUtf8Text "0J/Rg9GC0Ywg0LjRgdGC0L7Rh9C90LjQutCwOiB7MH0=") -f $Root),
            ((Get-BootstrapUtf8Text "0JvQvtC60LDQu9GM0L3Ri9C5IGNvbW1pdDogezB9") -f $localCommitText),
            ((Get-BootstrapUtf8Text "0KPQtNCw0LvRkdC90L3Ri9C5IGNvbW1pdCBvcmlnaW4vezB9OiB7MX0=") -f $ExpectedRef, $remoteCommit),
            ((Get-BootstrapUtf8Text "0JjRgdC/0L7Qu9GM0LfRg9C50YLQtSDQvdC+0LLRi9C5INGH0LjRgdGC0YvQuSBjbG9uZSDQstC10YLQutC4ICd7MH0nINC4INC/0L7QstGC0L7RgNC40YLQtSBib290c3RyYXAuINCd0LUg0LjRgdC/0L7Qu9GM0LfRg9C50YLQtSDRgdGD0YnQtdGB0YLQstGD0Y7RidC40Lkg0LLRgNC10LzQtdC90L3Ri9C5IGNsb25lLg==") -f $ExpectedRef)
        ) -join [Environment]::NewLine)
    }
}

function Resolve-BootstrapWorkflowPackageProvenance {
    param([string]$Root)

    $result = [ordered]@{
        repo = ""
        ref = ""
        commit = ""
        source = "path"
    }
    $commit = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("rev-parse", "HEAD") | Select-Object -First 1)
    if ($commit.Count -eq 0) {
        return [pscustomobject]$result
    }
    $commitText = [string]$commit[0]
    if ($commitText -notmatch '^[0-9a-fA-F]{40}$') {
        throw "Workflow package source returned an invalid Git commit: $commitText"
    }

    $origin = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("remote", "get-url", "origin") | Select-Object -First 1)
    if ($origin.Count -gt 0) {
        $result.repo = [string]$origin[0]
    }
    $branch = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("symbolic-ref", "--quiet", "--short", "HEAD") | Select-Object -First 1)
    if ($branch.Count -gt 0) {
        $result.ref = [string]$branch[0]
    } else {
        $tags = @(Invoke-BootstrapGitCapture -Root $Root -Arguments @("tag", "--points-at", "HEAD"))
        $result.ref = $(if ($tags.Count -eq 1) { [string]$tags[0] } else { $commitText })
    }
    $result.commit = $commitText.ToLowerInvariant()
    return [pscustomobject]$result
}

function Assert-SourcePackage {
    param([string]$Root)

    $manifestPath = Join-Path $Root '.agents\skills\1c-workflow\scripts\lib\agent-1c.package-content.ps1'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "ITL workflow package source is missing its managed-path manifest: $manifestPath"
    }
    . $manifestPath
    $manifest = Get-WorkflowPackageManagedPathManifest
    foreach ($relativeDirectory in @($manifest.directories)) {
        if ((Test-WorkflowPackageManifestOptionalPath -Path $relativeDirectory -Manifest $manifest) -and
            -not (Test-Path -LiteralPath (Join-Path $Root $relativeDirectory) -PathType Container -ErrorAction SilentlyContinue)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Root $relativeDirectory) -PathType Container -ErrorAction SilentlyContinue)) {
            throw "ITL workflow package source is missing managed directory '$relativeDirectory': $Root"
        }
    }
    foreach ($relativePath in @($manifest.files) + @($manifest.requiredFiles)) {
        if ((Test-WorkflowPackageManifestOptionalPath -Path $relativePath -Manifest $manifest) -and
            -not (Test-Path -LiteralPath (Join-Path $Root $relativePath) -PathType Leaf -ErrorAction SilentlyContinue)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Root $relativePath) -PathType Leaf -ErrorAction SilentlyContinue)) {
            throw "ITL workflow package source is missing required managed file '$relativePath': $Root"
        }
    }
}

function Assert-ManagedTargetPath {
    param(
        [string]$Root,
        [string]$Path
    )

    $rootFull = Get-FullPathNormalized $Root
    $targetFull = Get-FullPathNormalized $Path
    if ($targetFull -eq $rootFull) {
        throw "Refusing to replace project root as a managed workflow path: $targetFull"
    }
    if (-not $targetFull.StartsWith(($rootFull + "\"), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to copy a managed workflow path outside project root: $targetFull"
    }
}

function Copy-ManagedDirectory {
    param(
        [string]$SourceRoot,
        [string]$TargetRoot,
        [string]$RelativePath
    )

    $sourcePath = Join-Path $SourceRoot $RelativePath
    $targetPath = Join-Path $TargetRoot $RelativePath
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Container -ErrorAction SilentlyContinue)) {
        throw "Managed workflow directory is missing: $RelativePath"
    }

    Assert-ManagedTargetPath -Root $TargetRoot -Path $targetPath
    if ((Get-FullPathNormalized $sourcePath) -eq (Get-FullPathNormalized $targetPath)) {
        Write-Host "Managed directory already present: $RelativePath"
        return
    }

    $parent = Split-Path -Parent $targetPath
    if ($parent) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    if (Test-Path -LiteralPath $targetPath -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $targetPath -Recurse -Force
    }
    Copy-WorkflowPackageDirectoryContent -SourcePath $sourcePath -DestinationPath $targetPath
    Write-Host "Installed workflow directory: $RelativePath"
}

function Copy-ManagedFile {
    param(
        [string]$SourceRoot,
        [string]$TargetRoot,
        [string]$RelativePath
    )

    $sourcePath = Join-Path $SourceRoot $RelativePath
    $targetPath = Join-Path $TargetRoot $RelativePath
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "Managed workflow file is missing: $RelativePath"
    }

    Assert-ManagedTargetPath -Root $TargetRoot -Path $targetPath
    if ((Get-FullPathNormalized $sourcePath) -eq (Get-FullPathNormalized $targetPath)) {
        Write-Host "Managed file already present: $RelativePath"
        return
    }

    $parent = Split-Path -Parent $targetPath
    if ($parent) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    Copy-Item -LiteralPath $sourcePath -Destination $targetPath -Force
    Write-Host "Installed workflow file: $RelativePath"
}

function New-BootstrapRollbackSnapshot {
    param(
        [string]$SourceRoot,
        [string]$TargetRoot,
        [string[]]$RelativePaths
    )

    $tempRoot = Get-FullPathNormalized ([System.IO.Path]::GetTempPath())
    $snapshotRoot = Join-Path $tempRoot ("itl-bootstrap-rollback-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $snapshotRoot | Out-Null
    $records = @()
    $parentStates = @{}
    $index = 0

    foreach ($relativePath in $RelativePaths) {
        $sourcePath = Join-Path $SourceRoot $relativePath
        $targetPath = Join-Path $TargetRoot $relativePath
        Assert-ManagedTargetPath -Root $TargetRoot -Path $targetPath
        if ((Get-FullPathNormalized $sourcePath) -eq (Get-FullPathNormalized $targetPath)) {
            continue
        }

        $parent = Split-Path -Parent $targetPath
        while ($parent -and (Get-FullPathNormalized $parent) -ne (Get-FullPathNormalized $TargetRoot)) {
            $parentFull = Get-FullPathNormalized $parent
            if (-not $parentStates.ContainsKey($parentFull)) {
                $parentStates[$parentFull] = Test-Path -LiteralPath $parentFull -PathType Container -ErrorAction SilentlyContinue
            }
            $parent = Split-Path -Parent $parentFull
        }

        $existed = Test-Path -LiteralPath $targetPath -ErrorAction SilentlyContinue
        $backupPath = ""
        $wasDirectory = $false
        if ($existed) {
            $wasDirectory = Test-Path -LiteralPath $targetPath -PathType Container -ErrorAction SilentlyContinue
            $backupPath = Join-Path $snapshotRoot ("item-{0}" -f $index)
            if ($wasDirectory) {
                Copy-Item -LiteralPath $targetPath -Destination $backupPath -Recurse -Force
            } else {
                Copy-Item -LiteralPath $targetPath -Destination $backupPath -Force
            }
        }
        $records += [pscustomobject]@{
            relativePath = $relativePath
            targetPath = $targetPath
            existed = [bool]$existed
            wasDirectory = [bool]$wasDirectory
            backupPath = $backupPath
        }
        $index++
    }

    return [pscustomobject]@{
        root = $snapshotRoot
        tempRoot = $tempRoot
        targetRoot = $TargetRoot
        records = @($records)
        parentStates = $parentStates
    }
}

function Restore-BootstrapRollbackSnapshot {
    param([Parameter(Mandatory = $true)][object]$Snapshot)

    foreach ($record in @($Snapshot.records)) {
        Assert-ManagedTargetPath -Root $Snapshot.targetRoot -Path $record.targetPath
        if (Test-Path -LiteralPath $record.targetPath -ErrorAction SilentlyContinue) {
            Remove-Item -LiteralPath $record.targetPath -Recurse -Force -ErrorAction Stop
        }
        if ($record.existed) {
            $parent = Split-Path -Parent $record.targetPath
            if ($parent) {
                New-Item -ItemType Directory -Force -Path $parent | Out-Null
            }
            if ($record.wasDirectory) {
                Copy-Item -LiteralPath $record.backupPath -Destination $record.targetPath -Recurse -Force
            } else {
                Copy-Item -LiteralPath $record.backupPath -Destination $record.targetPath -Force
            }
        }
    }

    foreach ($entry in @($Snapshot.parentStates.GetEnumerator() | Sort-Object { ([string]$_.Key).Length } -Descending)) {
        $parentPath = [string]$entry.Key
        $existed = [bool]$entry.Value
        Assert-ManagedTargetPath -Root $Snapshot.targetRoot -Path $parentPath
        if (-not $existed -and
            (Test-Path -LiteralPath $parentPath -PathType Container -ErrorAction SilentlyContinue) -and
            @(Get-ChildItem -LiteralPath $parentPath -Force -ErrorAction Stop).Count -eq 0) {
            Remove-Item -LiteralPath $parentPath -Force -ErrorAction Stop
        }
    }
}

function Remove-BootstrapRollbackSnapshot {
    param([Parameter(Mandatory = $true)][object]$Snapshot)

    $snapshotRoot = Get-FullPathNormalized ([string]$Snapshot.root)
    $tempRoot = Get-FullPathNormalized ([string]$Snapshot.tempRoot)
    if ((Split-Path -Parent $snapshotRoot) -ne $tempRoot -or (Split-Path -Leaf $snapshotRoot) -notlike "itl-bootstrap-rollback-*") {
        throw "Refusing to remove an invalid bootstrap rollback snapshot path: $snapshotRoot"
    }
    if (Test-Path -LiteralPath $snapshotRoot -PathType Container -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $snapshotRoot -Recurse -Force -ErrorAction Stop
    }
}

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($SourceRoot)) {
    $SourceRoot = $scriptRoot
}

$projectRootFull = Resolve-Agent1cFullPath -Path $ProjectRoot
$sourceRootFull = Resolve-Agent1cFullPath -Path $SourceRoot
. (Join-Path $scriptRoot '.agents\skills\1c-workflow\scripts\lib\agent-1c.package-content.ps1')
$callerRoot = Resolve-Agent1cFullPath -Path (Get-Location).Path

if (-not (Test-Path -LiteralPath $sourceRootFull -PathType Container -ErrorAction SilentlyContinue)) {
    throw "ITL workflow package source was not found: $sourceRootFull"
}

$workflowProvenance = Resolve-BootstrapWorkflowPackageProvenance -Root $sourceRootFull
if (-not $SkipWorkflowSourceFreshnessCheck) {
    $expectedWorkflowRepository = if ([string]::IsNullOrWhiteSpace($env:ITL_WORKFLOW_REPO)) {
        "https://github.com/xmentosx/1c-agent-workflow.git"
    } else {
        $env:ITL_WORKFLOW_REPO
    }
    $expectedWorkflowRef = if (-not [string]::IsNullOrWhiteSpace($env:ITL_WORKFLOW_REF)) {
        $env:ITL_WORKFLOW_REF
    } elseif (-not [string]::IsNullOrWhiteSpace([string]$workflowProvenance.ref)) {
        [string]$workflowProvenance.ref
    } else {
        "master"
    }
    Assert-BootstrapWorkflowSourceFreshness -Root $sourceRootFull -ExpectedRepository $expectedWorkflowRepository -ExpectedRef $expectedWorkflowRef
}

Assert-SourcePackage -Root $sourceRootFull
# The path limit protects long 1C dump file names, which standalone lacks.
if (-not $NoInit -and $InitMode -ne "standalone") {
    Assert-BootstrapProjectRootPathBudget -ProjectRoot $projectRootFull
}
New-Item -ItemType Directory -Force -Path $projectRootFull | Out-Null

Write-Host "Installing ITL workflow package."
Write-Host "Source: $sourceRootFull"
Write-Host "Project: $projectRootFull"

$workflowManifest = Get-WorkflowPackageManagedPathManifest
$managedDirectoryPaths = @($workflowManifest.directories | Where-Object {
    $path = [string]$_
    -not (Test-WorkflowPackageManifestOptionalPath -Path $path -Manifest $workflowManifest) -or
    (Test-Path -LiteralPath (Join-Path $sourceRootFull $path) -PathType Container -ErrorAction SilentlyContinue)
})
$managedFilePaths = @($workflowManifest.files)
$rollbackSnapshot = $null
$preserveRollbackSnapshot = $false
if (-not $NoInit -and $InitMode -eq "wizard") {
    $rollbackSnapshot = New-BootstrapRollbackSnapshot `
        -SourceRoot $sourceRootFull `
        -TargetRoot $projectRootFull `
        -RelativePaths @($managedDirectoryPaths + $managedFilePaths)
}

try {
    foreach ($relativePath in $managedDirectoryPaths) {
        Copy-ManagedDirectory -SourceRoot $sourceRootFull -TargetRoot $projectRootFull -RelativePath $relativePath
    }

    foreach ($relativePath in $managedFilePaths) {
        Copy-ManagedFile -SourceRoot $sourceRootFull -TargetRoot $projectRootFull -RelativePath $relativePath
    }

    if ($NoInit) {
        Write-Host "Initialization skipped because -NoInit was specified."
        exit 0
    }

    $cutoverPath = Join-Path $projectRootFull '.agents\skills\1c-workflow\scripts\execution-guard-cutover.ps1'
    if (-not (Test-Path -LiteralPath $cutoverPath -PathType Leaf)) {
        throw "Installed execution-guard cutover entrypoint was not found: $cutoverPath"
    }
    & $cutoverPath -ProjectRoot $projectRootFull | Out-Null

    $launcherPath = Join-Path $projectRootFull ".agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1"
    if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        throw "Installed monitored launcher was not found: $launcherPath"
    }

    $initArgs = @("-Action", "init-project", "-InitMode", $InitMode)
    if ($CatalogProjectId) { $initArgs += @('-CatalogProjectId', $CatalogProjectId) }
    if ($CatalogProfileId) { $initArgs += @('-CatalogProfileId', $CatalogProfileId) }
    if ($AgentTarget) {
        $initArgs += @("-AgentTarget", $AgentTarget)
    }
    if ($AgentModel) {
        $initArgs += @("-AgentModel", $AgentModel)
    }
    foreach ($provenanceArgument in @(
        @{ name = "-BootstrapWorkflowRepo"; value = [string]$workflowProvenance.repo },
        @{ name = "-BootstrapWorkflowRef"; value = [string]$workflowProvenance.ref },
        @{ name = "-BootstrapWorkflowCommit"; value = [string]$workflowProvenance.commit },
        @{ name = "-BootstrapWorkflowSource"; value = [string]$workflowProvenance.source }
    )) {
        if (-not [string]::IsNullOrWhiteSpace($provenanceArgument.value)) {
            $initArgs += @($provenanceArgument.name, $provenanceArgument.value)
        }
    }
    if ($InitAnswersPath) {
        $answersFull = if ([System.IO.Path]::IsPathRooted($InitAnswersPath)) {
            Resolve-Agent1cFullPath -Path $InitAnswersPath
        } else {
            Resolve-Agent1cFullPath -Path (Join-Path $callerRoot $InitAnswersPath)
        }
        $initArgs += @("-InitAnswersPath", $answersFull)
    }
    if ($ProjectComponentsPath) {
        $initArgs += @("-ProjectComponentsPath", (Resolve-Agent1cFullPath -Path ([IO.Path]::Combine($callerRoot, $ProjectComponentsPath))))
    }
    if ($ResumeRunStatusPath) {
        $resumeStatusFull = if ([System.IO.Path]::IsPathRooted($ResumeRunStatusPath)) {
            Resolve-Agent1cFullPath -Path $ResumeRunStatusPath
        } else {
            Resolve-Agent1cFullPath -Path (Join-Path $projectRootFull $ResumeRunStatusPath)
        }
        $initArgs += @("-ResumeRunStatusPath", $resumeStatusFull)
    }

    $launcherArgs = @()
    if ($KeepWindowOnFailure) {
        $launcherArgs += "-KeepWindowOnFailure"
    }
    if ($null -ne $InitMaxWaitSeconds) {
        $launcherArgs += @("-MaxWaitSeconds", [string]$InitMaxWaitSeconds)
    }
    $launcherArgs += @("--") + $initArgs

    Write-Host "Starting monitored ITL initialization."
    Push-Location (Resolve-Agent1cFullPath -Path $projectRootFull)
    try {
        & powershell -ExecutionPolicy Bypass -File $launcherPath @launcherArgs
        $initExitCode = if ($LASTEXITCODE -is [int]) { [int]$LASTEXITCODE } elseif ($?) { 0 } else { 1 }
    } finally {
        Pop-Location
    }

    if ($InitMode -eq "wizard" -and $initExitCode -eq 2 -and $null -ne $rollbackSnapshot) {
        try {
            Restore-BootstrapRollbackSnapshot -Snapshot $rollbackSnapshot
            Write-Host "Cancelled initialization rollback restored the target project's pre-bootstrap managed paths."
        } catch {
            $preserveRollbackSnapshot = $true
            throw "Cancelled initialization rollback failed. Backup retained at '$($rollbackSnapshot.root)'. $($_.Exception.Message)"
        }
        exit 2
    }
    if ($initExitCode -ne 0) {
        exit $initExitCode
    }
} finally {
    if ($null -ne $rollbackSnapshot -and -not $preserveRollbackSnapshot) {
        Remove-BootstrapRollbackSnapshot -Snapshot $rollbackSnapshot
    }
}
