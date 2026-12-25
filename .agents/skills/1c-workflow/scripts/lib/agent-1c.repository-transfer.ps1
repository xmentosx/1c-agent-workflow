# Branch-owned transfer of a checked configuration CF into the repository-connected
# source infobase (openspec add-configuration-repository-transfer). Boundary approved
# in docs/package-architecture.md: partial load of the task's files, receive of
# unlocked objects without overwriting captured work, verified database update,
# commit of the listed objects and master capture. One stage record lives in branch state.

$script:RepositoryTransferStateKey = 'repositoryTransfer'
$script:RepositoryTransferHistoryLabels = @{
    'Версия:' = 'version'; 'Пользователь:' = 'user'; 'Дата создания:' = 'date'; 'Время создания:' = 'time'
    'Комментарий:' = 'comment'; 'Добавлены:' = 'added'; 'Изменены:' = 'changed'; 'Удалены:' = 'deleted'
}

# Versions already read by this command; a created repository version never changes.
$script:RepositoryTransferHistory = $null

function Import-ItlTaskRecord {
    if (-not (Test-Path -LiteralPath 'Function:\Resolve-ItlTask')) { . (Join-Path $PSScriptRoot 'agent-1c.task-record.ps1') }
}

function ConvertFrom-RepositoryTransferCompareReport {
    # /CompareCfg -ReportType Full -ReportFormat txt: legend lines, then a tree
    # "<tabs>- [***|-->|<--|^]Name". Depth 1 is the configuration; depth 2 holds
    # top-level objects or the configuration's own properties.
    param([AllowEmptyString()][string]$Text)
    $objects = [System.Collections.Generic.List[string]]::new()
    $rootProperties = [System.Collections.Generic.List[string]]::new()
    $lines = $Text.TrimEnd("`r", "`n") -split "`r?`n"
    $headers = [System.Collections.Generic.List[object]]::new()
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = $lines[$index]
        if ($line -notmatch '^(?<tabs>\t+)- (?<body>.+)$') { continue }
        $headers.Add([pscustomobject]@{ index = $index; depth = $Matches.tabs.Length; body = $Matches.body })
        if ($Matches.tabs.Length -ne 2) { continue }
        $body = [string]$Matches.body
        if ($body -match '^\^?(\*\*\*|-->|<--)?(?<name>[^\s.]+\.[^\s]+)$') {
            $parts = ([string]$Matches.name).Split('.')
            $objects.Add(($parts[0] + '.' + $parts[1])) | Out-Null
        } else {
            $rootProperties.Add($body) | Out-Null
        }
    }
    return [pscustomobject]@{
        empty = ($headers.Count -eq 0)
        objects = @($objects | Sort-Object -Unique)
        rootProperties = @($rootProperties)
        changes = @(Get-RepositoryTransferCompareChanges -Lines $lines -Headers $headers)
        preamble = @(if ($headers.Count -gt 0 -and $headers[0].index -gt 0) { $lines[0..($headers[0].index - 1)] })
    }
}

function Get-RepositoryTransferCompareChanges {
    param([string[]]$Lines, [System.Collections.Generic.List[object]]$Headers)
    # Metadata headings are fully qualified. Ordinary properties belong to the
    # nearest metadata heading, and their full report subtree is kept verbatim.
    $parents = [System.Collections.Generic.List[object]]::new()
    for ($index = 0; $index -lt $Headers.Count; $index++) {
        $header = $Headers[$index]
        while ($parents.Count -gt 0 -and $parents[$parents.Count - 1].depth -ge $header.depth) {
            $parents.RemoveAt($parents.Count - 1)
        }
        $owner = if ($parents.Count -gt 0) { $parents[$parents.Count - 1].name } else { 'Конфигурация' }
        $name = ''
        $marker = ''
        if ($header.depth -eq 1) {
            $name = 'Конфигурация'
        } elseif ($header.body -match '^(?<marker>\^?(?:\*\*\*|-->|<--)?)(?<name>[^\s.]+\.[^\s]+)$') {
            if ($header.depth -eq 2 -or $Matches.name.StartsWith("$owner.", [StringComparison]::OrdinalIgnoreCase)) {
                $name = $Matches.name
                $marker = $Matches.marker
            }
        }
        $next = $index + 1
        $hasChildren = $next -lt $Headers.Count -and $Headers[$next].depth -gt $header.depth
        if ($name) {
            $header | Add-Member -NotePropertyName name -NotePropertyValue $name
            $hasOwnText = $false
            if ($hasChildren) {
                for ($lineIndex = $header.index + 1; $lineIndex -lt $Headers[$next].index; $lineIndex++) {
                    if (-not [string]::IsNullOrWhiteSpace($Lines[$lineIndex])) { $hasOwnText = $true; break }
                }
            }
            if ($hasChildren -and $marker -in @('', '***') -and -not $hasOwnText) {
                $parents.Add($header)
                continue
            }
        } else {
            while ($next -lt $Headers.Count -and $Headers[$next].depth -gt $header.depth) { $next++ }
        }
        $end = if ($next -lt $Headers.Count) { $Headers[$next].index - 1 } else { $Lines.Count - 1 }
        [pscustomobject]@{
            name = $(if ($name) { $name } else { $owner })
            parents = @($parents | ForEach-Object { $_.index })
            start = $header.index
            end = $end
            lines = $Lines
        }
        if ($name) { $parents.Add($header) }
        $index = $next - 1
    }
}

function ConvertFrom-RepositoryTransferHistoryReport {
    # /ConfigurationRepositoryReport writes MXL only; its text cells are {"#","..."}.
    param([byte[]]$Bytes)
    $text = [Text.Encoding]::UTF8.GetString($Bytes)
    $cells = @([regex]::Matches($text, '\{"#","((?:[^"]|"")*)"\}') | ForEach-Object { $_.Groups[1].Value.Replace('""', '"') })
    $versions = [System.Collections.Generic.List[object]]::new()
    $current = $null
    $field = ''
    foreach ($cell in $cells) {
        $trimmed = $cell.Trim()
        if ($script:RepositoryTransferHistoryLabels.ContainsKey($trimmed)) {
            $field = $script:RepositoryTransferHistoryLabels[$trimmed]
            if ($field -eq 'version') { $current = $null }
            continue
        }
        if ($trimmed.EndsWith(':')) { $field = ''; continue }
        if (-not $field) { continue }
        if ($field -eq 'version') {
            # MXL renders large version numbers with a localized grouping space.
            if ($trimmed -notmatch '^(?:[0-9]+|[0-9]{1,3}(?:[ \u00a0\u202f][0-9]{3})+)$') { $field = ''; continue }
            $number = [int]($trimmed -replace '[ \u00a0\u202f]', '')
            $current = [ordered]@{ version = $number; user = ''; date = ''; time = ''; comment = ''; added = @(); changed = @(); deleted = @() }
            $versions.Add($current) | Out-Null
            $field = ''
            continue
        }
        if ($null -eq $current) { continue }
        if ($field -in @('added', 'changed', 'deleted')) {
            if ($trimmed) { $current[$field] = @($current[$field]) + $trimmed }
            continue
        }
        $current[$field] = $cell
        $field = ''
    }
    return @($versions | ForEach-Object { [pscustomobject]$_ })
}

function Get-RepositoryTransferWorkRoot {
    param([object]$State)
    $root = Get-StateValue -State $State -Name 'stateProjectRoot' -Default $script:ProjectRoot
    $safe = [string](Get-StateValue -State $State -Name 'safeDevBranchName' -Default 'branch')
    $path = Join-Path $root ".agent-1c\dev-branches\$safe-repository-transfer"
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    return (Resolve-Agent1cFullPath -Path $path)
}

function Invoke-RepositoryTransferDesigner {
    param([string[]]$DesignerArgs, [switch]$Repository)
    Invoke-RepositoryTransferTargetDesigner -DesignerArgs $DesignerArgs -Repository:$Repository
    $log = if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath -PathType Leaf)) { Read-Utf8Text -Path $script:LastLogPath } else { '' }
    # 8.3.27 reports a missing repository version with exit code 0.
    if ($log -match 'не существует запрашиваемой версии') {
        throw "REPOSITORY_TRANSFER_VERSION_MISSING: $($log.Trim())"
    }
    if ($log -match 'Ошибка блокировки информационной базы для конфигурирования') {
        throw 'REPOSITORY_TRANSFER_INFOBASE_BUSY: the source infobase is open in Designer. Close Designer, then repeat the same transfer step.'
    }
    return $log
}

function Invoke-RepositoryTransferCompare {
    # FirstVersion > 0 compares that repository version; 0 uses the main configuration.
    # An extension needs a repository version on one side: without it Designer can
    # return a well-formed empty report for different content.
    param([int]$FirstVersion = 0, [string]$SecondFile = '', [int]$SecondVersion = 0,
        [Parameter(Mandatory = $true)][string]$ReportPath, [string]$FirstFile = '', [object]$BranchState)
    $first = if ($FirstFile) { @('-FirstConfigurationType', 'File', '-FirstFile', $FirstFile) }
        elseif ($FirstVersion -gt 0) { @('-FirstConfigurationType', 'ConfigurationRepository', '-FirstVersion', [string]$FirstVersion) }
        else { @('-FirstConfigurationType', 'MainConfiguration') }
    $second = if ($SecondVersion -gt 0) { @('-SecondConfigurationType', 'ConfigurationRepository', '-SecondVersion', [string]$SecondVersion) }
        elseif ($SecondFile) { @('-SecondConfigurationType', 'File', '-SecondFile', $SecondFile) }
        else { @('-SecondConfigurationType', 'MainConfiguration') }
    if (-not $BranchState -and (Test-RepositoryTransferExtensionTarget)) {
        $name = (Get-RepositoryTransferTarget).extensionName
        if ($FirstVersion -le 0 -or $FirstFile) { throw 'REPOSITORY_TRANSFER_COMPARE_FAILED: an extension is compared only with a repository version.' }
        $first = @('-FirstConfigurationType', 'ExtensionConfigurationRepository', '-FirstName', $name, '-FirstVersion', [string]$FirstVersion)
        if ($SecondVersion -gt 0) { $second = @('-SecondConfigurationType', 'ExtensionConfigurationRepository', '-SecondName', $name, '-SecondVersion', [string]$SecondVersion) }
        elseif (-not $SecondFile) { $second = @('-SecondConfigurationType', 'ExtensionConfiguration', '-SecondName', $name) }
    }
    if (Test-Path -LiteralPath $ReportPath) { Remove-Item -LiteralPath $ReportPath -Force }
    $arguments = @('/CompareCfg') + $first + $second + @('-ReportType', 'Full', '-ReportFormat', 'txt', '-ReportFile', $ReportPath)
    if ($BranchState) {
        Invoke-Designer -InfoBasePath $BranchState.devBranchInfoBasePath -InfoBaseKind $BranchState.infoBaseKind -DesignerArgs $arguments | Out-Null
    } else {
        Invoke-RepositoryTransferDesigner -Repository:($FirstVersion -gt 0 -or $SecondVersion -gt 0) -DesignerArgs $arguments | Out-Null
    }
    if (-not (Test-Path -LiteralPath $ReportPath -PathType Leaf)) {
        throw "REPOSITORY_TRANSFER_COMPARE_FAILED: Designer did not write $ReportPath."
    }
    $text = [IO.File]::ReadAllText($ReportPath, [Text.Encoding]::Unicode)
    Write-Utf8Text -Path ([IO.Path]::ChangeExtension($ReportPath, '.utf8.txt')) -Value $text
    $parsed = ConvertFrom-RepositoryTransferCompareReport -Text $text
    if (($FirstFile -or $BranchState) -and $parsed.empty) {
        $legend = @($text -split '\r?\n' | Where-Object { $_.Trim() })
        if ($legend.Count -ne 4 -or ($legend -join '') -cnotmatch '^\s*\*\*\*- .+\s+-->- .+\s+<--- .+\s+\^- .+$') {
            throw "REPOSITORY_TRANSFER_COMPARE_FAILED: Designer did not produce a readable comparison. Report: $ReportPath. Repeat prepare; if it recurs, inspect the native report and log before a new review."
        }
    }
    $parsed | Add-Member -NotePropertyName path -NotePropertyValue ([IO.Path]::ChangeExtension($ReportPath, '.utf8.txt'))
    $parsed | Add-Member -NotePropertyName sha256 -NotePropertyValue ((Get-FileHash -LiteralPath $ReportPath -Algorithm SHA256).Hash.ToLowerInvariant())
    return $parsed
}

function Get-RepositoryTransferVersions {
    param([int]$From, [int]$To = 0, [Parameter(Mandatory = $true)][string]$WorkRoot)
    $path = Join-Path $WorkRoot ('history-{0}-{1}.mxl' -f $From, $To)
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    $range = @('-NBegin', [string]$From)
    if ($To -gt 0) { $range += @('-NEnd', [string]$To) }
    # The MXL reader expects Russian field labels and ru_RU date and time formats.
    $reportArgs = @('/ConfigurationRepositoryReport', $path) + $range + (Get-RepositoryTransferTarget).extensionArgs + @('/L', 'ru', '/VL', 'ru_RU')
    Invoke-RepositoryTransferDesigner -Repository -DesignerArgs $reportArgs | Out-Null
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
    return @(ConvertFrom-RepositoryTransferHistoryReport -Bytes ([IO.File]::ReadAllBytes($path)))
}

function Get-RepositoryTransferLatestVersion {
    param([int]$Hint = 0, [Parameter(Mandatory = $true)][string]$WorkRoot)

    # A repository can contain gaps. An open-ended report covers all versions
    # through its current tip, even when the requested starting number is absent.
    $from = [Math]::Max(1, $Hint)
    $tail = @(Get-RepositoryTransferVersions -From $from -WorkRoot $WorkRoot)
    if ($tail.Count -eq 0 -and $from -gt 1) {
        $tail = @(Get-RepositoryTransferVersions -From 1 -WorkRoot $WorkRoot)
    }
    if ($tail.Count -eq 0) {
        throw 'REPOSITORY_TRANSFER_HISTORY_UNREADABLE: Designer returned no readable versions in the open-ended history report. Check the repository connection and report, then retry the same transfer step.'
    }
    $script:RepositoryTransferHistory = [pscustomobject]@{ workRoot = $WorkRoot; from = $from; versions = $tail }
    return [int](($tail | Measure-Object -Property version -Maximum).Maximum)
}

function Get-RepositoryTransferValue {
    # Records are ordered dictionaries while a step runs and objects after JSON.
    param([object]$Record, [string]$Name, [object]$Default = $null)
    if ($null -eq $Record) { return $Default }
    if ($Record -is [Collections.IDictionary]) {
        if (-not $Record.Contains($Name)) { return $Default }
        $value = $Record[$Name]
    } else {
        $property = $Record.PSObject.Properties[$Name]
        if ($null -eq $property) { return $Default }
        $value = $property.Value
    }
    if ($null -eq $value -or ($value -is [string] -and [string]::IsNullOrWhiteSpace($value))) { return $Default }
    return $value
}

function Get-RepositoryTransferRecord {
    param([object]$State)
    $record = Get-StateValue -State $State -Name $script:RepositoryTransferStateKey -Default $null
    if ($null -eq $record) { return $null }
    return $record
}

function Get-RepositoryTransferMergeTreeFiles {
    param([string]$Tree, [string[]]$Paths)

    $files = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($entry in @(Get-WorkflowGitLiteralPathRecords -Arguments @('--literal-pathspecs', 'ls-tree', '-z', $Tree) -LiteralPaths $Paths)) {
        if ($entry -cmatch '^100644 blob ([a-f0-9]{40,64})\t(.*)$') {
            $files[$Matches[2]] = $Matches[1]
        }
    }
    return ,$files
}

function Get-RepositoryTransferMergeProof {
    param([object]$State, [string]$BranchCommit, [string]$TargetCommit)

    $proof = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $record = Get-RepositoryTransferRecord -State $State
    if ((Get-RepositoryTransferValue $record stage) -cnotin @('master-updated', 'completed') -or
        [string](Get-RepositoryTransferValue $record committedVersion) -cnotmatch '^[1-9][0-9]*$') { return ,$proof }

    $transferred = [string](Get-RepositoryTransferValue $record head)
    $capture = [string](Get-RepositoryTransferValue $record masterCommit)
    foreach ($commit in @($transferred, $capture)) {
        if ($commit -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$' -or
            -not (Test-GitCommitExists $commit)) { return ,$proof }
    }
    if (-not (Test-GitCommitIsAncestor -Ancestor $transferred -Descendant $BranchCommit) -or
        -not (Test-GitCommitIsAncestor -Ancestor $capture -Descendant $TargetCommit) -or
        (Test-GitCommitIsAncestor -Ancestor $capture -Descendant $BranchCommit)) { return ,$proof }

    $export = if ((Get-DevBranchKind -State $State) -ceq 'extension') { Get-DevBranchExtensionExportPath -State $State } else { Get-ExportPath }
    $expectedRoot = [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $export))
    $recordedRoot = [string](Get-RepositoryTransferValue $record exportPath)
    if ($recordedRoot -ine $expectedRoot) { return ,$proof }

    $prefix = $expectedRoot + [IO.Path]::DirectorySeparatorChar
    $paths = @(foreach ($path in @(Get-RepositoryTransferValue $record loadPaths @())) {
        if ($path -isnot [string] -or -not $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        try { $fullPath = [IO.Path]::GetFullPath($path) } catch { continue }
        if (-not $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $relative = $fullPath.Substring($prefix.Length).Replace('\', '/')
        $repoPath = "$export/$relative"
        if ($relative -match '\.(bsl|xml)$' -and (ConvertTo-ConfigLoadRelativePath -RepoPath $repoPath -ExportPath $export)) {
            $repoPath
        }
    })
    if ($paths.Count -eq 0) { return ,$proof }

    $bases = @(Get-GitOutput @('merge-base', '--all', $BranchCommit, $TargetCommit))
    if ($bases.Count -ne 1) { return ,$proof }
    $base = $bases[0].Trim()
    $trees = @{}
    foreach ($commit in @($base, $transferred, $capture, $BranchCommit, $TargetCommit) | Select-Object -Unique) {
        $trees[$commit] = Get-RepositoryTransferMergeTreeFiles -Tree $commit -Paths $paths
    }
    foreach ($path in $paths) {
        $before = $trees[$base][$path]
        $placed = $trees[$transferred][$path]
        $branch = $trees[$BranchCommit][$path]
        if ($before -and $placed -and $branch -and $placed -cne $before -and $branch -cne $placed -and
            $trees[$capture][$path] -ceq $placed -and $trees[$TargetCommit][$path] -ceq $placed) {
            $proof[$path] = [pscustomobject]@{ base = $base; baseBlob = $before; branchBlob = $branch; targetBlob = $placed }
        }
    }
    if ($proof.Count -eq 0) { return ,$proof }

    $ids = @($proof.Values | ForEach-Object { $_.baseBlob; $_.branchBlob; $_.targetBlob } | Select-Object -Unique)
    $blobs = Get-GitBlobBytesBatch -ObjectIds $ids
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $textIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $ids) {
        if (-not $blobs.ContainsKey($id) -or [Array]::IndexOf([byte[]]$blobs[$id], [byte]0) -ge 0) { continue }
        try { [void]$utf8.GetCharCount([byte[]]$blobs[$id]) } catch [Text.DecoderFallbackException] { continue }
        [void]$textIds.Add($id)
    }
    foreach ($path in @($proof.Keys)) {
        $file = $proof[$path]
        if (-not ($textIds.Contains($file.baseBlob) -and $textIds.Contains($file.branchBlob) -and $textIds.Contains($file.targetBlob))) {
            [void]$proof.Remove($path)
        }
    }
    return ,$proof
}

function Save-RepositoryTransferRecord {
    param([object]$State, [Collections.IDictionary]$Record)
    $Record['updatedAt'] = (Get-Date).ToString('o')
    Update-DevBranchState -State $State -Updates @{ $script:RepositoryTransferStateKey = $Record }
}

function ConvertTo-RepositoryTransferHashtable {
    param([object]$Value)
    if ($null -eq $Value) { return [ordered]@{} }
    if ($Value -is [Collections.IDictionary]) { return $Value }
    $result = [ordered]@{}
    foreach ($property in $Value.PSObject.Properties) { $result[$property.Name] = $property.Value }
    return $result
}

function Assert-RepositoryTransferBranch {
    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation 'repository-transfer'
    if (-not (Select-RepositoryTransferTarget -State $state)) {
        Assert-ItlStorageComponentRoute -ComponentId $ComponentId
        if (-not (Get-SourceUsesRepository)) {
            throw 'REPOSITORY_TRANSFER_NOT_CONFIGURED: SOURCE_USES_REPOSITORY=false; the project has no configuration repository.'
        }
        Assert-ItlSourceBaseTransferAllowed
    }
    if ((Get-DevBranchInitializationStatus -State $state) -ne 'ready') {
        throw 'REPOSITORY_TRANSFER_BRANCH_NOT_READY: the development branch must be ready.'
    }
    return $state
}

function Assert-RepositoryTransferScopeProof {
    param([object]$State, [object]$Verification, [object]$Proof)
    if ($Verification.verificationModel -ne 'change' -or -not $Verification.changeFreshPassed) {
        throw 'REPOSITORY_TRANSFER_CHECKS_DUE: perform the outstanding current-change checks, complete-verification-change and retry.'
    }
    $change = Read-VerificationChange
    $accepted = Read-VerificationChangeAcceptedRecord -Change $change -Current
    if (-not $accepted -or -not $Proof -or $Proof.acceptedSha256 -cne $change.acceptedArtifact.sha256) {
        throw 'REPOSITORY_TRANSFER_CHECKS_DUE: assess the complete transfer against the current accepted change receipt.'
    }
    $remaining = @($accepted.criteria | Where-Object { -not $_.passed } | ForEach-Object id)
    $outside = @(Get-RepositoryTransferValue $Proof 'outside' @())
    foreach ($id in $remaining) {
        $decision = @($outside | Where-Object { $_.id -ceq $id })
        if ($decision.Count -ne 1 -or [string]::IsNullOrWhiteSpace($decision[0].reason)) {
            throw "REPOSITORY_TRANSFER_CRITERION_DUE: run the check for '$id' or document why its behavior is outside this transfer."
        }
    }
    if ($outside.Count -ne $remaining.Count) { throw 'REPOSITORY_TRANSFER_SCOPE_CHANGED: reassess the open criteria for this CF.' }
    $scope = Get-RepositoryTransferScope -State $State
    foreach ($path in $scope.paths) {
        $covered = @($accepted.checks | Where-Object {
            @($_.inputPaths | Where-Object { Test-VerificationRepoPathPattern -Path $path -Pattern $_ }).Count -gt 0
        })
        if (-not $covered.Count) {
            throw "REPOSITORY_TRANSFER_PATH_UNCHECKED: include '$path' in the impact plan and observe the checks that cover it; repeat the transfer."
        }
    }
}

function Get-RepositoryTransferCheckedResult {
    param([object]$State, [switch]$AsIs)
    $manifestPath = [string](Get-StateValue -State $State -Name 'lastResultManifestPath' -Default '')
    if (-not $manifestPath -or -not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw 'REPOSITORY_TRANSFER_RESULT_MISSING: run /itl-check and /itl-result first.'
    }
    $manifest = Read-Utf8Text -Path $manifestPath | ConvertFrom-Json
    $cfPath = [string]$manifest.artifact.path
    $head = Get-CurrentCommit
    $verification = Get-VerificationState -State $State
    $problems = @()
    $resultKind = (Get-RepositoryTransferTarget).resultKind
    if ([string]$manifest.operation -ne 'export-dev-branch-result' -or [string]$manifest.artifact.kind -ne $resultKind) { $problems += "the last result is not a $($resultKind.ToUpperInvariant()) export of this branch" }
    if (-not $AsIs) {
        if ($manifest.verification.decision -eq 'transfer-checked') {
            Assert-RepositoryTransferScopeProof -State $State -Verification $verification -Proof $manifest.verification.transferScope
        } elseif ($manifest.verification.decision -ne 'fresh-passed' -or -not $manifest.verification.freshPassed -or -not $verification.isFreshPassed) {
            $problems += 'fresh verification is required for the checked transfer'
        }
    }
    if ([string]$manifest.commits.development -ne $head) { $problems += 'HEAD changed after the export' }
    if (-not [bool]$manifest.source.worktreeClean -or (Test-GitHasChanges)) { $problems += 'the worktree has uncommitted changes' }
    if (-not $verification.currentFingerprint -or [string]$verification.currentFingerprint -cne [string]$manifest.verification.currentFingerprint) { $problems += 'the current fingerprint no longer matches the exported content' }
    if (-not (Test-Path -LiteralPath $cfPath -PathType Leaf)) { $problems += "the CF file is missing: $cfPath" }
    elseif ((Get-FileHash -LiteralPath $cfPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne [string]$manifest.artifact.sha256) { $problems += 'the CF SHA-256 differs from its manifest' }
    if ($problems.Count -gt 0) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Restore the current CF through the export step of the selected transfer route, preserving the user decision on checks; repeat prepare for a new comparison.'
        throw "REPOSITORY_TRANSFER_RESULT_STALE: $($problems -join '; ')."
    }
    return [pscustomobject]@{ cfPath = $cfPath; sha256 = [string]$manifest.artifact.sha256; manifestPath = $manifestPath; head = $head; verification = $verification; decision = $manifest.verification.decision }
}

function Get-RepositoryTransferScope {
    param([object]$State)
    $exportPath = (Get-RepositoryTransferTarget).exportPath
    $plan = Get-ConfigRepositoryTransferPlan -ExportPath $exportPath -State $State -ForRepositoryLock
    if (@($plan.unresolvedPaths).Count -gt 0) {
        throw "REPOSITORY_TRANSFER_UNRESOLVED_PATHS: $(@($plan.unresolvedPaths) -join ', ')"
    }
    $items = @($plan.items | Where-Object { [string]$_.name -ne 'Конфигурация' })
    if ($items.Count -eq 0) { throw 'REPOSITORY_TRANSFER_EMPTY: the branch has no configuration changes to transfer.' }
    $prefix = ([string]$plan.exportPath).TrimEnd('/') + '/'
    $rootRequired = (-not (Test-RepositoryTransferGit diff --quiet ([string]$plan.baseCommit) -- ($prefix + 'Configuration.xml'))) -or (@($plan.items | Where-Object { [string]$_.name -eq 'Конфигурация' }).Count -gt 0)
    $candidates = @(foreach ($item in $items) {
        [pscustomobject]@{
            name = [string]$item.name
            full = ($item.scope -eq 'full')
            relativePaths = @($item.paths | ForEach-Object { $_.Substring($prefix.Length) })
        }
    })
    $modulePaths = @{}
    foreach ($item in $plan.items) {
        $paths = @($item.paths | Where-Object { [IO.Path]::GetExtension($_) -ieq '.bsl' })
        if ($paths.Count) { $modulePaths[$item.name] = $paths }
    }
    return [ordered]@{
        baseCommit = [string]$plan.baseCommit
        exportPath = (Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot $plan.exportPath))
        objects = @($items | ForEach-Object { [string]$_.name } | Sort-Object -Unique)
        fullObjects = @($items | Where-Object { [string]$_.scope -eq 'full' } | ForEach-Object { [string]$_.name } | Sort-Object -Unique)
        rootRequired = [bool]$rootRequired
        paths = @(@($items | ForEach-Object { $_.paths }) + @(if ($rootRequired) { $prefix + 'Configuration.xml' }) | Sort-Object -Unique)
        candidates = $candidates
        rootPath = (Resolve-Agent1cFullPath -Path (Join-Path $script:ProjectRoot ($prefix + 'Configuration.xml')))
        modulePaths = $modulePaths
    }
}

function Get-RepositoryTransferGitLine {
    # Empty native output casts to $null in Windows PowerShell 5.1; stderr must not
    # become a terminating NativeCommandError under ErrorActionPreference Stop.
    $ErrorActionPreference = 'Continue'
    $output = @(& git -C $script:ProjectRoot @args 2>$null)
    if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) { return '' }
    return ([string]$output[0]).Trim()
}

function Test-RepositoryTransferGit {
    # Exit code 0 of a quiet Git check (diff --quiet, merge-base --is-ancestor).
    $ErrorActionPreference = 'Continue'
    & git -C $script:ProjectRoot @args 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Get-RepositoryTransferTopLevelNames {
    param([string[]]$Objects)
    return @($Objects | ForEach-Object { $parts = ([string]$_).Split('.'); if ($parts.Count -ge 2) { $parts[0] + '.' + $parts[1] } else { [string]$_ } } | Sort-Object -Unique)
}

function Test-RepositoryTransferObjectInScope {
    param([string]$Name, [object]$Scope)
    if ($Name -eq 'Конфигурация') { return [bool]$Scope.rootRequired }
    if ($Name -in @($Scope.objects)) { return $true }
    $reviewId = Get-RepositoryTransferValue -Record $Scope -Name 'reviewId'
    $withChildren = @(Get-RepositoryTransferValue -Record $Scope -Name 'commitFullObjects' -Default @())
    foreach ($full in @(Get-RepositoryTransferValue -Record $Scope -Name 'fullObjects' -Default @())) {
        if (-not $Name.StartsWith("$full.", [StringComparison]::OrdinalIgnoreCase)) { continue }
        # A descriptor can cover inline metadata. Separate files for forms,
        # layouts and commands need their own Git candidate, except when the
        # entire newly added or removed object was reviewed.
        if ($reviewId -and $full -notin $withChildren -and
            $Name.Substring($full.Length + 1) -match '^(?:Форма|Макет|Команда|Таблица|Куб|Подсистема)\.') { continue }
        return $true
    }
    return $false
}

function Split-RepositoryTransferCompare {
    param([object]$Report, [object]$Scope)
    $selected = [System.Collections.Generic.List[object]]::new()
    $excluded = [System.Collections.Generic.List[object]]::new()
    foreach ($change in $Report.changes) {
        if (Test-RepositoryTransferObjectInScope -Name $change.name -Scope $Scope) {
            $selected.Add($change)
        } else {
            $excluded.Add($change)
        }
    }
    return [pscustomobject]@{ selected = $selected.ToArray(); excluded = $excluded.ToArray() }
}

function Get-RepositoryTransferCandidateXml {
    param([string]$Path, [string]$RelativePath, [switch]$KeepLast)
    $document = [Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    $document.Load($Path)
    if ($RelativePath -match '^Roles/[^/]+/Ext/Rights\.xml$') {
        $nodes = $document.SelectNodes('/*[local-name()="Rights"]/*[local-name()="object"]')
    } else {
        $nodes = $document.SelectNodes('/*[local-name()="MetaDataObject"]/*[local-name()="ChartOfCharacteristicTypes"]/*[local-name()="Properties"]/*[local-name()="Type"]/*[local-name()="Type"]')
    }
    # Designer drops identical entries in these two lists. Differing entries
    # for the same object and all values in other parts of the XML stay intact.
    $nodes = @($nodes)
    if ($KeepLast) { [Array]::Reverse($nodes) }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($node in $nodes) {
        if (-not $seen.Add($node.OuterXml)) { [void]$node.ParentNode.RemoveChild($node) }
    }
    return $document.DocumentElement.OuterXml
}

function Export-RepositoryTransferCandidateFiles {
    param([string]$InfoBasePath, [string]$Kind, [string]$OutputPath, [string[]]$Names, [switch]$Scratch)
    $arguments = @{}
    if ($Scratch) { $arguments = @{ User = ''; Password = '' } }
    $list = "$OutputPath-list.txt"
    [IO.File]::WriteAllLines($list, [string[]]$Names, [Text.UTF8Encoding]::new($true))
    $extensionArgs = @((Get-RepositoryTransferTarget).extensionArgs)
    $dumpArgs = @('/DumpConfigToFiles', $OutputPath, '-Format', 'Hierarchical') + $extensionArgs
    # Designer ignores dump-specific switches placed after the global locale switches.
    $localeArgs = @('/L', 'ru', '/VL', 'ru_RU')
    if ($extensionArgs.Count) {
        # The root file belongs to the proof of an extension, so it is dumped whole.
        Invoke-Designer -InfoBasePath $InfoBasePath -InfoBaseKind $Kind -DesignerArgs ($dumpArgs + $localeArgs) @arguments | Out-Null
        return $OutputPath
    }
    try {
        Invoke-Designer -InfoBasePath $InfoBasePath -InfoBaseKind $Kind -DesignerArgs ($dumpArgs + @('-listFile', $list) + $localeArgs) @arguments | Out-Null
        return $OutputPath
    } catch {
        # An added or removed object can only be listed on one side of the comparison.
        $batch = $_.Exception.Data['ItlDesignerBatchResult']
        if ($null -eq $batch -or -not $batch.ownedProcessesReleased -or -not $batch.logPath -or
            (Read-Utf8Text -Path $batch.logPath) -notmatch 'Объект метаданных .+ не существует в конфигурации') { throw }
        $fullPath = "$OutputPath-full"
        $dumpArgs[1] = $fullPath
        Invoke-Designer -InfoBasePath $InfoBasePath -InfoBaseKind $Kind -DesignerArgs ($dumpArgs + $localeArgs) @arguments | Out-Null
        return $fullPath
    }
}

function Get-RepositoryTransferFileSha {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    }
    return ''
}

function Get-RepositoryTransferFileReview {
    param([string]$Before, [string]$After, [string]$Relative, [string]$EmptyFile, [string]$BeforeSha, [string]$AfterSha)
    $git = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $left = if ($BeforeSha) { $Before } else { $EmptyFile }
    $right = if ($AfterSha) { $After } else { $EmptyFile }
    $diff = Invoke-ItlNativeProcessCapture -FilePath $git -Arguments @(
        'diff', '--no-index', '--no-ext-diff', '--no-textconv', '--no-color', '--', $left, $right
    ) -TimeoutSeconds 30
    if ($diff.exitCode -notin @(0, 1)) { throw "Cannot compare $Relative. $($diff.stderr)" }
    $details = [regex]::Match($diff.stdout, '(?ms)^@@.*').Value.TrimEnd()
    if (-not $details) { $details = "SHA-256 до: $BeforeSha; после: $AfterSha" }
    # Capture both sources before the temporary CF dumps are removed. Keep the
    # contextual text diff even if the optional BSL view cannot be built.
    $module = if ([IO.Path]::GetExtension($Relative) -ieq '.bsl') {
        Get-RepositoryReviewModule -Path $Relative -Base $left -Head $right -FromCf
    }
    return @{ detail = "$Relative$([Environment]::NewLine)$details"; module = $module }
}

function Remove-RepositoryTransferMaterialScratch {
    param([string]$Root, [string]$Path)
    $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $absolutePath = [IO.Path]::GetFullPath($Path)
    if (-not $absolutePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Invalid temporary repository transfer path: $Path"
    }
    if (Test-Path -LiteralPath $absolutePath) {
        Remove-Item -LiteralPath $absolutePath -Recurse -Force -ErrorAction Continue
    }
}

function New-RepositoryTransferScratchInfoBase {
    param([string]$Path, [string]$LogPath)
    $createArgs = @('CREATEINFOBASE', (New-FileInfoBaseConnectionString -Path $Path), '/DisableStartupDialogs', '/Out', $LogPath)
    $platform = Get-PlatformPath
    $created = Invoke-WithOneCSessionAdmissionContext -InfoBaseKind 'file' -InfoBasePath $Path -Purpose 'repository-transfer-review-create' -ScriptBlock {
        Invoke-NativeProcessAndWaitResult -FilePath $platform -Arguments $createArgs -OneCCreateInfoBaseSyntax -TimeoutSeconds 300
    }
    if ($created.exitCode -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $Path '1Cv8.1CD') -PathType Leaf)) {
        throw "Could not create the temporary review infobase. Log: $LogPath"
    }
}

function Get-RepositoryTransferSupplementalReview {
    # Candidates outside DetailNames only fix the expected file content.
    param([object]$Scope, [object[]]$Candidates, [object]$Result, [string]$ReviewRoot, [string[]]$DetailNames = @($Candidates | ForEach-Object name))
    if (-not $Candidates.Count) { return }
    $extensionArgs = @((Get-RepositoryTransferTarget).extensionArgs)
    $continuation = 'Сверьте указанные файлы Git с CF. При пропуске правки повторите update-dev-branch-base -ConfigLoadMode Full только для ИБ ветки, заново экспортируйте CF и повторите prepare. Захваты сохранены.'
    Set-RunStage -Stage 'repository-transfer.branch-content' -Detail 'Comparing candidate files in the two fixed CF snapshots.'
    $workRoot = Split-Path -Parent $ReviewRoot
    $scratchRoot = Join-Path $workRoot ('m-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
    $scratch = Join-Path $scratchRoot 'ib'
    try {
        New-Item -ItemType Directory -Path $scratchRoot -ErrorAction Stop | Out-Null
        New-RepositoryTransferScratchInfoBase -Path $scratch -LogPath (Join-Path $ReviewRoot 'material-create.log')
        $names = @($Candidates | ForEach-Object name)
        Invoke-Designer -InfoBasePath $scratch -InfoBaseKind 'file' -User '' -Password '' -DesignerArgs (@('/LoadCfg', (Join-Path $ReviewRoot (Get-RepositoryTransferBaselineName))) + $extensionArgs) | Out-Null
        $before = Export-RepositoryTransferCandidateFiles -InfoBasePath $scratch -Kind 'file' -OutputPath (Join-Path $scratchRoot 'before') -Names $names -Scratch
        Invoke-Designer -InfoBasePath $scratch -InfoBaseKind 'file' -User '' -Password '' -DesignerArgs (@('/LoadCfg', $Result.cfPath) + $extensionArgs) | Out-Null
        $after = Export-RepositoryTransferCandidateFiles -InfoBasePath $scratch -Kind 'file' -OutputPath (Join-Path $scratchRoot 'after') -Names $names -Scratch
        $emptyFile = Join-Path $scratchRoot 'empty'
        [IO.File]::WriteAllBytes($emptyFile, [byte[]]@())
        foreach ($candidate in $Candidates) {
            $files = @(foreach ($relative in $candidate.relativePaths) {
                $source = Join-Path $Scope.exportPath $relative
                $left = Join-Path $before $relative
                $right = Join-Path $after $relative
                $sourceSha = Get-RepositoryTransferFileSha $source
                $beforeSha = Get-RepositoryTransferFileSha $left
                $afterSha = Get-RepositoryTransferFileSha $right
                if ($candidate.name -notin $DetailNames) {
                    if ($beforeSha -cne $afterSha) { [pscustomobject]@{ path = $relative; sha = $afterSha; structural = $false; detail = ''; module = $null } }
                    continue
                }
                if ($sourceSha -cne $afterSha) {
                    $same = $false
                    if ($sourceSha -and $afterSha -and $relative -match '^(?:Roles/[^/]+/Ext/Rights|ChartsOfCharacteristicTypes/[^/]+)\.xml$') {
                        $actual = Get-RepositoryTransferCandidateXml $right $relative
                        $same = $actual -ceq (Get-RepositoryTransferCandidateXml $source $relative) -or
                            $actual -ceq (Get-RepositoryTransferCandidateXml $source $relative -KeepLast)
                    }
                    if (-not $same) { throw "Содержимое кандидата в CF отличается от Git: $relative" }
                }
                if ($beforeSha -ceq $afterSha) { continue }
                $pathInfo = ConvertTo-ConfigRepositoryTransferPath -RelativePath $relative
                $review = Get-RepositoryTransferFileReview -Before $left -After $right -Relative $relative -EmptyFile $emptyFile -BeforeSha $beforeSha -AfterSha $afterSha
                [pscustomobject]@{
                    path = $relative
                    sha = $afterSha
                    structural = ($pathInfo.scope -eq 'full' -and (-not $beforeSha -or -not $afterSha))
                    detail = $review.detail
                    module = $review.module
                }
            })
            if ($files.Count) { [pscustomobject]@{ name = $candidate.name; files = $files } }
        }
    } catch {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction $continuation
        throw "REPOSITORY_TRANSFER_BRANCH_CONTENT_UNCONFIRMED: $($_.Exception.Message) $continuation"
    } finally {
        Remove-RepositoryTransferMaterialScratch -Root $workRoot -Path $scratchRoot
    }
}

function Get-RepositoryTransferReviewedScope {
    param([object]$Scope, [object]$Partition, [object[]]$Supplemental = @())
    $supplementalNames = @($Supplemental | ForEach-Object name)
    $structuralNames = @($Supplemental | Where-Object { @($_.files | Where-Object structural).Count } | ForEach-Object name)
    $kept = [Collections.Generic.List[object]]::new()
    $omitted = [Collections.Generic.List[object]]::new()
    $structural = [Collections.Generic.List[string]]::new()
    foreach ($candidate in $Scope.candidates) {
        $name = [string]$candidate.name
        $changes = @($Partition.selected | Where-Object { $_.name -eq $name -or ($candidate.full -and $_.name.StartsWith("$name.", [StringComparison]::OrdinalIgnoreCase)) })
        if (-not $changes.Count -and $name -notin $supplementalNames) { $omitted.Add($candidate); continue }
        $kept.Add($candidate)
        if ($name -in $structuralNames -or @($changes | Where-Object { $_.name -eq $name -and $_.lines[$_.start] -match '^\t+- (?:-->|<--|\^)'}).Count) { $structural.Add($name) }
    }
    $rootRequired = ($Scope.rootRequired -and (@($Partition.selected | Where-Object name -eq 'Конфигурация').Count -gt 0 -or
        @($structural | Where-Object { $_ -match '^[^.]+\.[^.]+$' }).Count -gt 0))
    $loadPaths = @(foreach ($relative in @($kept | ForEach-Object relativePaths)) {
        $path = Join-Path $Scope.exportPath $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) { $path }
    })
    if ($rootRequired) { $loadPaths += $Scope.rootPath }
    # Git holds no other change of these forms, so only their module is loaded.
    $moduleForms = @($kept | Where-Object {
        $_.name -match '(?:^ОбщаяФорма|\.Форма)\.[^.]+$' -and @($_.relativePaths).Count -and
        -not @($_.relativePaths | Where-Object { ([string]$_).Replace('\', '/') -notlike '*/Ext/Form/Module.bsl' }).Count
    } | ForEach-Object name)
    return [pscustomobject]@{
        moduleForms = $moduleForms
        objects = @($kept | ForEach-Object name)
        fullObjects = @($kept | Where-Object full | ForEach-Object name)
        commitFullObjects = @(@($Scope.commitFullObjects) + $structuralNames | Sort-Object -Unique)
        rootRequired = $rootRequired
        loadPaths = @($loadPaths | Sort-Object -Unique)
        omitted = $omitted.ToArray()
        reviewId = $Scope.reviewId
    }
}

function Get-RepositoryTransferBaselineName { return "baseline.$((Get-RepositoryTransferTarget).resultKind)" }

function Get-RepositoryTransferReviewRoot {
    param([string]$WorkRoot, [string]$ReviewId)
    if ($ReviewId -cnotmatch '^[a-f0-9]{32}$') { throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: prepare a new transfer from a fixed repository version.' }
    return (Join-Path $WorkRoot "review-$ReviewId")
}

function Remove-RepositoryTransferReviewBaseline {
    param([string]$WorkRoot, [object]$Record)
    $id = [string](Get-RepositoryTransferValue -Record $Record -Name 'reviewId' -Default '')
    if (-not $id) { return }
    $path = Join-Path (Get-RepositoryTransferReviewRoot -WorkRoot $WorkRoot -ReviewId $id) (Get-RepositoryTransferBaselineName)
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Remove-Item -LiteralPath $path -Force -ErrorAction Continue
    }
}

function Write-RepositoryTransferScopedComparison {
    param([object]$Report, [object]$Partition, [object[]]$Supplemental = @())
    if ($Partition.excluded.Count -eq 0 -and -not $Supplemental.Count) { return $Report.path }
    $path = [IO.Path]::ChangeExtension($Report.path, 'scope.txt')
    $lineIndexes = [System.Collections.Generic.SortedSet[int]]::new()
    foreach ($change in $Partition.selected) {
        $lineIndexes.UnionWith([int[]](@($change.parents) + @($change.start..$change.end)))
    }
    $lines = @(if ($Partition.selected.Count -gt 0) { $Partition.selected[0].lines[@($lineIndexes)] })
    $fileDetails = @(foreach ($object in $Supplemental) {
        ''
        "$($object.name) (сравнение файлов из CF)"
        $object.files | ForEach-Object detail
    })
    Write-Utf8Text -Path $path -Value ((@($Report.preamble) + $lines + $fileDetails) -join "`r`n")
    return $path
}

function ConvertTo-RepositoryReviewBsl {
    param([AllowEmptyString()][string]$Line)
    $pattern = @'
(?<comment>//.*$)|(?<directive>^[\t ]*[#&].*$)|(?<string>"(?:[^"]|"")*(?:"|$)|^[\t ]*\|(?:[^"]|"")*(?:"|$)|'[^']*')|(?<number>(?<![\p{L}\p{N}_])\d+(?:\.\d+)?(?![\p{L}\p{N}_]))|(?<keyword>\b(?:Асинх|Ждать|Процедура|КонецПроцедуры|Функция|КонецФункции|Экспорт|Перем|Знач|Если|Тогда|ИначеЕсли|Иначе|КонецЕсли|Для|Каждого|Из|По|Пока|Цикл|КонецЦикла|Прервать|Продолжить|Возврат|Попытка|Исключение|КонецПопытки|ВызватьИсключение|Новый|Выполнить|Перейти|И|Или|Не|Истина|Ложь|Неопределено|Null|Async|Await|Procedure|EndProcedure|Function|EndFunction|Export|Var|Val|If|Then|ElsIf|Else|EndIf|For|Each|In|To|While|Do|EndDo|Break|Continue|Return|Try|Except|EndTry|Raise|New|Execute|Goto|And|Or|Not|True|False|Undefined)\b)
'@
    $builder = [Text.StringBuilder]::new()
    $offset = 0
    foreach ($token in [regex]::Matches($Line, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
        [void]$builder.Append([Net.WebUtility]::HtmlEncode($Line.Substring($offset, $token.Index - $offset)))
        $kind = foreach ($group in @('comment', 'directive', 'string', 'number', 'keyword')) {
            if ($token.Groups[$group].Success) { $group; break }
        }
        [void]$builder.Append(('<span class="bsl-{0}">{1}</span>' -f $kind, [Net.WebUtility]::HtmlEncode($token.Value)))
        $offset = $token.Index + $token.Length
    }
    [void]$builder.Append([Net.WebUtility]::HtmlEncode($Line.Substring($offset)))
    return $builder.ToString()
}

function Get-RepositoryReviewSourceSide {
    param([AllowEmptyString()][string]$Text, [Collections.Generic.HashSet[int]]$Changed)
    $lines = @(if ($Text) { $Text -split '\r?\n' })
    if ($lines.Count -gt 0 -and $lines[-1] -eq '') { $lines = @($lines | Select-Object -First ($lines.Count - 1)) }
    $regions = [Collections.Generic.List[object]]::new()
    $start = 1
    foreach ($method in @(Get-OneCBslDeclarationRecords -Text $Text)) {
        if ($method.line -gt $start) { $regions.Add(@{ name = 'Вне методов'; start = $start; end = $method.line - 1 }) }
        $end = $method.line
        while ($end -le $lines.Count -and $lines[$end - 1] -notmatch '^\s*(КонецПроцедуры|КонецФункции|EndProcedure|EndFunction)\b') { $end++ }
        $end = [Math]::Min($end, $lines.Count)
        $regions.Add(@{ name = $method.name; start = $method.line; end = $end })
        $start = $end + 1
    }
    if ($start -le $lines.Count) { $regions.Add(@{ name = 'Вне методов'; start = $start; end = $lines.Count }) }
    return @{ lines = $lines; changed = $Changed; regions = $regions.ToArray() }
}

function Get-RepositoryReviewModule {
    param([string]$Path, [string]$Base, [string]$Head, [switch]$FromCf)
    try {
        $git = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $arguments = @('--literal-pathspecs', 'diff', '--no-ext-diff', '--no-textconv', '--no-renames', '--no-color', '--unified=0')
        if ($FromCf) { $arguments += @('--no-index', '--', $Base, $Head) }
        else { $arguments += @($Base, $Head, '--', $Path) }
        $diff = Invoke-ItlNativeProcessCapture -FilePath $git -Arguments $arguments -TimeoutSeconds 30
        if ($diff.exitCode -ne 0 -and -not ($FromCf -and $diff.exitCode -eq 1)) { throw $diff.stderr }
        $beforeMarked = [Collections.Generic.HashSet[int]]::new()
        $afterMarked = [Collections.Generic.HashSet[int]]::new()
        $hunks = @(foreach ($hunk in [regex]::Matches($diff.stdout, '(?m)^@@ -(?<old>\d+)(?:,(?<oc>\d+))? \+(?<new>\d+)(?:,(?<nc>\d+))? @@')) {
            $oldCount = if ($hunk.Groups['oc'].Success) { [int]$hunk.Groups['oc'].Value } else { 1 }
            $newCount = if ($hunk.Groups['nc'].Success) { [int]$hunk.Groups['nc'].Value } else { 1 }
            $oldStart = [int]$hunk.Groups['old'].Value
            $newStart = [int]$hunk.Groups['new'].Value
            for ($i = 0; $i -lt $oldCount; $i++) { [void]$beforeMarked.Add($oldStart + $i) }
            for ($i = 0; $i -lt $newCount; $i++) { [void]$afterMarked.Add($newStart + $i) }
            @{ oldStart = $oldStart; oldCount = $oldCount; newStart = $newStart; newCount = $newCount }
        })
        if (-not $hunks.Count) { return }
        $before = if ($FromCf) { Read-Utf8Text -Path $Base } else { Get-GitBlobTextAtCommit -Commit $Base -RepoPath $Path }
        $after = if ($FromCf) { Read-Utf8Text -Path $Head } else { Get-GitBlobTextAtCommit -Commit $Head -RepoPath $Path }
        return @{
            path = $Path; hunks = $hunks
            provenance = if ($FromCf) { 'CF хранилища → CF ветки' } else { 'Исходники Git · {0} → {1}' -f $Base.Substring(0, 8), $Head.Substring(0, 8) }
            before = Get-RepositoryReviewSourceSide -Text $before -Changed $beforeMarked
            after = Get-RepositoryReviewSourceSide -Text $after -Changed $afterMarked
        }
    } catch {
        Write-Host "ITL repository transfer BSL review ($Path): $($_.Exception.Message)"
    }
}

function Get-RepositoryReviewModules {
    param([object]$Scope, [string]$Base, [string]$Head, [string[]]$ExcludeOwners = @())
    $modules = @{}
    $pathsByOwner = Get-RepositoryTransferValue -Record $Scope -Name 'modulePaths' -Default @{}
    if (-not $Base -or -not $Head -or -not $pathsByOwner.Count) { return $modules }
    foreach ($owner in $pathsByOwner.Keys) {
        if ($owner -in $ExcludeOwners) { continue }
        $modules[$owner] = @(foreach ($path in $pathsByOwner[$owner]) {
            Get-RepositoryReviewModule -Path $path -Base $Base -Head $Head
        })
    }
    return $modules
}

function Add-RepositoryReviewSourceLine {
    param([Text.StringBuilder]$Html, [AllowEmptyString()][string]$Line, [int]$Number, [string]$Side, [string]$Anchor, [int]$Change)
    $style = if ($Side) { " changed $Side" } else { '' }
    $sign = switch ($Side) { 'before' { '−' } 'after' { '+' } default { ' ' } }
    $attributes = if ($Anchor) { ' id="{0}" data-change="{1}"' -f "$Anchor-$Side-$Number", $Change } else { '' }
    [void]$Html.Append(('<code class="line{0}"{4}><span class="line-number">{1}</span><span class="line-sign">{2}</span>{3}</code>' -f $style, $Number, $sign, (ConvertTo-RepositoryReviewBsl $Line), $attributes))
}

function Add-RepositoryReviewSourceLines {
    param([Text.StringBuilder]$Html, [object]$Side, [int[]]$Numbers)
    [void]$Html.Append('<pre class="source-code">')
    $previous = 0
    foreach ($number in $Numbers) {
        if ($previous -and $number -gt $previous + 1) { [void]$Html.Append('<span class="gap">…</span>') }
        $kind = if ($Side.source.changed.Contains($number)) { $Side.type } else { '' }
        Add-RepositoryReviewSourceLine -Html $Html -Line $Side.source.lines[$number - 1] -Number $number -Side $kind
        $previous = $number
    }
    [void]$Html.Append('</pre>')
}

function Add-RepositoryReviewUnifiedModule {
    param([Text.StringBuilder]$Html, [object]$Module, [string]$Anchor)
    [void]$Html.Append('<details class="bsl-expand" data-view="module"><summary>Весь модуль</summary>')
    [void]$Html.Append('<div class="module-nav" hidden><button type="button" data-prev disabled>← Предыдущее</button><output aria-live="polite"></output><button type="button" data-next>Следующее →</button></div>')
    [void]$Html.Append('<pre class="source-code module-code">')
    $cursor = 1
    $change = 0
    foreach ($hunk in $Module.hunks) {
        # A zero-length range starts at the preceding line, including 0 at BOF.
        $position = $hunk.newStart + [int]($hunk.newCount -eq 0)
        for (; $cursor -lt $position; $cursor++) {
            Add-RepositoryReviewSourceLine -Html $Html -Line $Module.after.lines[$cursor - 1] -Number $cursor
        }
        $kind, $label = if (-not $hunk.oldCount) { 'insert', 'Вставка' } elseif (-not $hunk.newCount) { 'delete', 'Удаление' } else { 'replace', 'Изменение' }
        [void]$Html.Append(('<span class="module-change" data-kind="{0}">{1}</span>' -f $kind, $label))
        for ($offset = 0; $offset -lt $hunk.oldCount; $offset++) {
            $number = $hunk.oldStart + $offset
            Add-RepositoryReviewSourceLine -Html $Html -Line $Module.before.lines[$number - 1] -Number $number -Side before -Anchor $Anchor -Change $change
        }
        for ($offset = 0; $offset -lt $hunk.newCount; $offset++) {
            $number = $position + $offset
            Add-RepositoryReviewSourceLine -Html $Html -Line $Module.after.lines[$number - 1] -Number $number -Side after -Anchor $Anchor -Change $change
        }
        $cursor = $position + $hunk.newCount
        $change++
    }
    for (; $cursor -le $Module.after.lines.Count; $cursor++) {
        Add-RepositoryReviewSourceLine -Html $Html -Line $Module.after.lines[$cursor - 1] -Number $cursor
    }
    [void]$Html.Append('</pre></details>')
}

function ConvertTo-RepositoryReviewModule {
    param([object]$Module, [string]$Anchor = 'bsl-1-1')
    $html = [Text.StringBuilder]::new()
    $path = [Net.WebUtility]::HtmlEncode($Module.path)
    [void]$html.Append(('<section class="bsl-module"><h3>{0}</h3><p class="provenance">{1}</p>' -f $path, [Net.WebUtility]::HtmlEncode($Module.provenance)))
    $sides = @(
        @{ label = 'До'; type = 'before'; source = $Module.before }
        @{ label = 'После'; type = 'after'; source = $Module.after }
    )
    Add-RepositoryReviewUnifiedModule -Html $html -Module $Module -Anchor $Anchor
    $methods = [ordered]@{}
    foreach ($view in $sides) {
        $changed = $view.source.changed
        $marked = @($changed | Sort-Object)
        foreach ($region in $view.source.regions) {
            $context = [Collections.Generic.SortedSet[int]]::new()
            foreach ($line in $marked) {
                if ($line -lt $region.start -or $line -gt $region.end) { continue }
                $first = [Math]::Max($region.start, $line - 3)
                $last = [Math]::Min($region.end, $line + 3)
                $context.UnionWith([int[]]($first..$last))
            }
            if ($context.Count) {
                if (-not $methods.Contains($region.name)) { $methods[$region.name] = $true }
                $region.firstChanged = @($context | Where-Object { $changed.Contains($_) })[0]
            }
            $region.context = [int[]]@($context)
        }
    }
    foreach ($method in $methods.Keys) {
        $label = [Net.WebUtility]::HtmlEncode($method)
        [void]$html.Append(('<section class="bsl-method"><h4>{0}</h4>' -f $label))
        foreach ($view in $sides) {
            foreach ($region in $view.source.regions) {
                if ($region.name -ne $method -or -not $region.context.Count) { continue }
                [void]$html.Append(('<p class="source-label">{0} · <a class="source-jump" href="#{1}-{2}-{3}">Строка {3} в полном модуле</a></p>' -f $view.label, $Anchor, $view.type, $region.firstChanged))
                Add-RepositoryReviewSourceLines -Html $html -Side $view -Numbers $region.context
            }
        }
        if ($method -ne 'Вне методов') {
            [void]$html.Append('<details class="bsl-expand" data-view="method"><summary>Весь код метода</summary>')
            foreach ($view in $sides) {
                foreach ($region in $view.source.regions) {
                    if ($region.name -ne $method) { continue }
                    [void]$html.Append(('<p class="source-label">{0}</p>' -f $view.label))
                    Add-RepositoryReviewSourceLines -Html $html -Side $view -Numbers ($region.start..$region.end)
                }
            }
            [void]$html.Append('</details>')
        }
        [void]$html.Append('</section>')
    }
    [void]$html.Append('</section>')
    return $html.ToString()
}

function ConvertTo-RepositoryTransferReviewDetails {
    param([object]$Change, [hashtable]$Sides)
    $html = [Text.StringBuilder]::new()
    $rows = @($Change.lines[$Change.start..$Change.end])
    for ($index = 0; $index -lt $rows.Count; $index++) {
        $line = $rows[$index].TrimStart([char]9)
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^(?:Изменено|Объект присутствует только (?<location>.+)):\s*(?<range>\d+(?:\s*-\s*\d+)?)$') {
            $range = $Matches.range
            $location = [string]$Matches['location']
            $side = if ($Sides.ContainsKey($location)) { $Sides[$location] } else { '' }
            $following = $index + 1
            $code = [System.Collections.Generic.List[object]]::new()
            while ($following -lt $rows.Count -and $rows[$following].TrimStart([char]9) -match '^(?:(?<sign>[<>]) )?"(?<text>.*)"$') {
                $code.Add([pscustomobject]@{ sign = [string]$Matches['sign']; text = $Matches.text })
                $following++
            }
            $index = $following - 1
            $signs = ($code | ForEach-Object { $_.sign }) -join ''
            $hasTwoSides = $signs.Length -eq $code.Count -and $signs -match '^<+>+$'
            $label = switch ($side) { 'before' { 'Удаление' } 'after' { 'Добавление' } default { 'Изменение' } }
            [void]$html.AppendLine(('<div class="hunk"><p>{0} · строки {1}</p><pre>' -f $label, [Net.WebUtility]::HtmlEncode($range)))
            foreach ($row in $code) {
                $rowSide = if ($hasTwoSides) { if ($row.sign -eq '<') { 'before' } else { 'after' } } else { $side }
                $sign = switch ($rowSide) { 'before' { '−' } 'after' { '+' } default { $row.sign } }
                $codeLine = [regex]::Replace($row.text, '^·+', [Text.RegularExpressions.MatchEvaluator]{ param($match) ' ' * $match.Length })
                [void]$html.Append(('<code class="line {0}"><span class="line-sign">{1}</span>{2}</code>' -f $rowSide, [Net.WebUtility]::HtmlEncode($sign), (ConvertTo-RepositoryReviewBsl $codeLine)))
            }
            if (-not $code.Count) { [void]$html.Append([Net.WebUtility]::HtmlEncode($line)) }
            [void]$html.AppendLine('</pre></div>')
            continue
        }
        if ($line -match '^- (?<marker>\^?(?:\*\*\*|-->|<--)?)(?<value>.*)$') {
            $label = switch ($Matches.marker) { '-->' { 'Удалено' } '<--' { 'Добавлено' } '^' { 'Порядок изменён' } default { '' } }
            $value = if ($Matches.value -ne $Change.name) { [Net.WebUtility]::HtmlEncode($Matches.value) } else { '' }
            $badge = if ($label) { '<span class="tag">' + $label + '</span> ' } else { '' }
            if ($value -or $badge) { [void]$html.AppendLine(('<p class="property">{0}{1}</p>' -f $badge, $value)) }
        } else {
            [void]$html.AppendLine(('<div class="raw">{0}</div>' -f [Net.WebUtility]::HtmlEncode($line)))
        }
    }
    return $html.ToString()
}

function ConvertTo-RepositoryReviewPacketJson {
    param([object]$Packet)
    # This JSON is data in an HTML script element, including user and agent text.
    return (ConvertTo-Json -InputObject $Packet -Depth 20 -Compress).Replace('&','\u0026').Replace('<','\u003c').Replace('>','\u003e')
}

function Get-RepositoryReviewFeedback {
    param([string]$ReportPath, [string]$ExpectedReviewId, [string]$ExpectedView)
    $html = Read-Utf8Text -Path $ReportPath
    $marker = [regex]::Match($html, '(?s)<script id="itl-feedback" type="application/json">(?<data>.*?)</script>')
    if (-not $marker.Success) { throw 'REVIEW_COMMENTS_UNSUPPORTED: create a new report with the current workflow.' }
    $packet = $marker.Groups['data'].Value | ConvertFrom-Json
    $source = $packet.source
    if ($packet.schema -cne 'itl-review-comments-v1' -or $source.view -cnotin @('total','now') -or $source.fingerprint -cnotmatch '^[a-f0-9]{64}$' -or
        ($ExpectedReviewId -and $source.reviewId -cne $ExpectedReviewId) -or ($ExpectedView -and $source.view -cne $ExpectedView)) {
        throw 'REVIEW_COMMENTS_REPORT_MISMATCH: use the report from the current branch review.'
    }
    $dir = Split-Path -Parent $ReportPath
    $suffix = if ($source.view -ceq 'now') { '-now' } else { '' }
    $commentsPath = Join-Path $dir "review-comments$suffix.json"
    $repliesPath = Join-Path $dir "review-replies$suffix.json"
    $exported = Test-Path -LiteralPath $commentsPath -PathType Leaf
    $answers = @()
    foreach ($path in @($commentsPath,$repliesPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $file = Read-Utf8Text -Path $path | ConvertFrom-Json
        $kind = if ($path -eq $commentsPath) { 'itl-review-comments-v1' } else { 'itl-review-replies-v1' }
        if ($file.schema -cne $kind) { throw "REVIEW_COMMENTS_SCHEMA: save a fresh export next to the correct report. $path" }
        foreach ($field in @('fingerprint','reviewId','view','branch','head','cfSha256','baseVersion')) {
            if ([string]$file.source.$field -cne [string]$source.$field) {
                throw "REVIEW_COMMENTS_MISMATCH: wrong $field. Keep this file with its own report and export again. $path"
            }
        }
        if ($path -eq $commentsPath) { $packet.comments = $file.comments }
        else { $answers = @($file.answers) }
    }
    $ids = @{}
    if ($packet.comments -isnot [array]) { throw "REVIEW_COMMENTS_INVALID: expected a list in $commentsPath" }
    foreach ($note in $packet.comments) {
        if ($note.uid -cnotmatch '^[a-f0-9]{32}$' -or $ids.ContainsKey($note.uid) -or
            $note.revision -cnotmatch '^[a-f0-9]{32}$' -or $note.category -cnotin @('error','question','suggestion') -or
            $note.status -cnotin @('new','discussion','fixed','accepted') -or $note.text -isnot [string] -or
            [string]::IsNullOrWhiteSpace($note.text) -or $note.history -isnot [array] -or
            $note.anchor.scope -cnotin @('selected','excluded') -or -not $note.anchor.object -or
            $note.anchor.before -isnot [array] -or $note.anchor.after -isnot [array] -or
            $note.origin.fingerprint -cnotmatch '^[a-f0-9]{64}$') {
            throw "REVIEW_COMMENTS_INVALID: export the comments again from the report. $commentsPath"
        }
        $ids[$note.uid] = $true
        foreach ($answer in $answers) {
            if ($answer.uid -cne $note.uid -or $answer.eventId -in @($note.history | ForEach-Object eventId)) { continue }
            $note.history = @($note.history) + $answer
            if ($answer.revision -ceq $note.revision -and $note.status -cne 'accepted') { $note.status = $answer.status }
        }
    }
    return @{
        packet = $packet; answers = $answers; path = $commentsPath; repliesPath = $repliesPath; exported = $exported
        html = $html; data = $marker.Groups['data']; reportPath = $ReportPath
    }
}

function Get-RepositoryReviewComments {
    param([object]$Previous, [string]$View)
    if (-not $Previous -or $Previous.stage -in @('completed','cancelled','committed','master-updated')) { return }
    $path = Get-RepositoryTransferValue -Record $Previous -Name ($View + 'ReviewPath')
    if (-not $path -or ($View -eq 'now' -and $path -eq $Previous.totalReviewPath)) { return }
    try {
        $feedback = Get-RepositoryReviewFeedback -ReportPath $path -ExpectedReviewId $Previous.reviewId -ExpectedView $View
        return $feedback.packet.comments
    } catch {
        # An unreadable sidecar cannot change the approved scope or prevent preparing a comparison.
        Write-Host "ITL review history unavailable ($path): $($_.Exception.Message)"
    }
}

function Invoke-RepositoryReviewFeedback {
    param([string]$ReportPath, [string]$Token, [string]$Reply, [string]$Status)
    $targets = @()
    $head = ''
    if ($ReportPath) {
        $targets += @{ ReportPath = (Get-Item -LiteralPath $ReportPath -ErrorAction Stop).FullName }
    } else {
        $state = Read-DevBranchState
        Assert-DevelopmentBranchWorktreeContext -State $state -Operation 'repository-review'
        $record = Get-RepositoryTransferRecord -State $state
        if (-not (Get-RepositoryTransferValue -Record $record -Name 'totalReviewPath')) { throw 'REVIEW_COMMENTS_NOT_FOUND: open the current HTML review or specify -ReportPath.' }
        $head = Get-CurrentCommit
        foreach ($view in @('total','now')) {
            $path = Get-RepositoryTransferValue -Record $record -Name ($view + 'ReviewPath')
            if (-not $path -or ($view -eq 'now' -and $path -eq $record.totalReviewPath)) { continue }
            $targets += @{ ReportPath = $path; ExpectedReviewId = $record.reviewId; ExpectedView = $view }
        }
    }
    if (-not $Token) { return Invoke-RepositoryReviewExchange -Targets $targets -Head $head }
    # Serialize only replies for this review. A competing writer must reread the
    # current revision. Never acquire a transfer operation or modify its record.
    $lockPath = Join-Path (Split-Path -Parent $targets[0].ReportPath) '.review-replies.lock'
    try {
        $writer = [IO.FileStream]::new($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
    } catch [IO.IOException] {
        throw 'REVIEW_COMMENTS_BUSY: another reply is being saved. Reread comments before replying.'
    }
    try {
        return Invoke-RepositoryReviewExchange -Targets $targets -Head $head -Token $Token -Reply $Reply -Status $Status
    } finally { $writer.Dispose() }
}

function Invoke-RepositoryReviewExchange {
    param([object[]]$Targets, [string]$Head, [string]$Token, [string]$Reply, [string]$Status)
    $reports = [Collections.Generic.List[object]]::new()
    foreach ($target in $targets) {
        $feedback = Get-RepositoryReviewFeedback @target
        $packet = $feedback.packet
        $items = [Collections.Generic.List[object]]::new()
        foreach ($note in $packet.comments) {
            # Bind a reply to the exact exported thread and revision that the agent inspected.
            $digest = Get-DotEnvPolicyTextHash -Text ((ConvertTo-RepositoryReviewPacketJson $packet.source) + (ConvertTo-RepositoryReviewPacketJson $note))
            if ($Token -and $digest -cne $Token) { continue }
            if ($Token) {
                $answer = [ordered]@{
                    uid = $note.uid; revision = $note.revision; eventId = [guid]::NewGuid().ToString('N')
                    actor = 'agent'; text = $Reply; status = $Status; head = $head
                    at = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                }
                $note.history = @($note.history) + $answer
                $note.status = $Status
                $response = @{ schema = 'itl-review-replies-v1'; source = $packet.source; answers = @($feedback.answers) + $answer }
                Write-Utf8TextAtomic -Path $feedback.repliesPath -Value (ConvertTo-RepositoryReviewPacketJson $response)
                $output = [IO.Path]::ChangeExtension(($feedback.reportPath -replace '\.answers\.html$', '.html'), 'answers.html')
                $html = $feedback.html.Remove($feedback.data.Index, $feedback.data.Length).Insert($feedback.data.Index, (ConvertTo-RepositoryReviewPacketJson $packet))
                Write-Utf8TextAtomic -Path $output -Value $html
                return [pscustomobject]@{ report = $output; comment = $note.uid; status = $Status }
            }
            $items.Add([pscustomobject]@{ token = $digest; comment = $note })
        }
        $reports.Add([pscustomobject]@{
            source = $packet.source; currentHead = $head; report = $feedback.reportPath
            commentsFile = $feedback.path; exported = $feedback.exported; items = $items.ToArray()
        })
    }
    if ($Token) { throw 'REVIEW_COMMENTS_STALE: reread the current comments and use the token of the intended revision.' }
    return [pscustomobject]@{ reports = $reports.ToArray() }
}

function Write-RepositoryTransferReviewHtml {
    param([object]$Report, [object]$Partition, [string]$Title, [string]$Basis, [string]$TextPath,
        [hashtable]$Modules = @{}, [object[]]$Supplemental = @(), [hashtable]$Binding = @{}, [object]$Previous, [string]$View = 'total')
    $path = [IO.Path]::ChangeExtension($TextPath, '.html')
    $htmlTitle = [Net.WebUtility]::HtmlEncode($Title)
    $htmlBasis = [Net.WebUtility]::HtmlEncode($Basis)
    $sides = @{}
    foreach ($line in $Report.preamble) {
        if ($line -match '^\s*(?<marker>-->|<--)-\s*Объект присутствует только (?<location>.+)$') {
            $sides[$Matches.location.Trim()] = if ($Matches.marker -eq '-->') { 'before' } else { 'after' }
        }
    }
    $nav = [Text.StringBuilder]::new()
    $content = [Text.StringBuilder]::new()
    $number = 0
    foreach ($group in @(
        @{ scope = 'selected'; title = 'В составе переноса'; changes = $Partition.selected; files = $Supplemental; open = ' open' }
        @{ scope = 'excluded'; title = 'Вне состава'; changes = $Partition.excluded; files = @(); open = '' }
    )) {
        $objects = @(@($group.changes | Group-Object -Property name) +
            @($group.files | ForEach-Object { [pscustomobject]@{ Name = $_.name; Group = @(); Files = $_.files } }))
        if (-not $objects.Count) { continue }
        [void]$nav.AppendLine(('<details class="nav-group"{2}><summary>{0} <span>{1}</span></summary>' -f $group.title, $objects.Count, $group.open))
        [void]$content.AppendLine(('<section class="objects" data-scope="{2}"><h2>{0} <span>{1}</span></h2>' -f $group.title, $objects.Count, $group.scope))
        foreach ($object in $objects) {
            $number++
            $name = [Net.WebUtility]::HtmlEncode($object.Name)
            [void]$nav.AppendLine(('<a data-object="{0}" href="#object-{0}">{1}</a>' -f $number, $name))
            [void]$content.AppendLine(('<details data-object="{0}" id="object-{0}"{2}><summary>{1}</summary><div class="details">' -f $number, $name, $group.open))
            $files = @(Get-RepositoryTransferValue -Record $object -Name 'Files' -Default @())
            $moduleNumber = 0
            if ($files.Count) {
                [void]$content.AppendLine('<p>Сравнение файлов из CF. Конфигуратор пропустил этот объект в отчёте.</p>')
                foreach ($file in $files) {
                    if ($file.module) {
                        $moduleNumber++
                        [void]$content.Append((ConvertTo-RepositoryReviewModule -Module $file.module -Anchor "bsl-$number-$moduleNumber"))
                        [void]$content.AppendLine('<details class="bsl-expand"><summary>Текстовое сравнение файлов из CF</summary>')
                    }
                    [void]$content.AppendLine(('<pre>{0}</pre>' -f [Net.WebUtility]::HtmlEncode($file.detail)))
                    if ($file.module) { [void]$content.AppendLine('</details>') }
                }
            } elseif ($Modules.ContainsKey($object.Name)) {
                foreach ($module in $Modules[$object.Name]) {
                    $moduleNumber++
                    [void]$content.Append((ConvertTo-RepositoryReviewModule -Module $module -Anchor "bsl-$number-$moduleNumber"))
                }
            }
            $hasSource = $moduleNumber -gt 0 -and -not $files.Count
            if ($hasSource) {
                [void]$content.AppendLine('<details class="bsl-expand"><summary>Сравнение Конфигуратора</summary><div class="details">')
            }
            foreach ($change in $object.Group) {
                [void]$content.Append((ConvertTo-RepositoryTransferReviewDetails -Change $change -Sides $sides))
            }
            if ($hasSource) { [void]$content.AppendLine('</div></details>') }
            [void]$content.AppendLine('</div></details>')
        }
        [void]$nav.AppendLine('</details>')
        [void]$content.AppendLine('</section>')
    }
    if (-not $number) { [void]$content.AppendLine('<p>В этом сравнении изменений нет.</p>') }
    $textLink = [Net.WebUtility]::HtmlEncode([Uri]::EscapeDataString([IO.Path]::GetFileName($TextPath)))
    $fullLink = if ($Report.path -ne $TextPath) {
        '<a href="' + [Net.WebUtility]::HtmlEncode([Uri]::EscapeDataString([IO.Path]::GetFileName($Report.path))) + '">Полное сравнение 1С</a>'
    }
    $style = @'
<style>
:root{color-scheme:light dark;--page:#f4f6fb;--card:#fff;--text:#17233c;--muted:#4b5a72;--stroke:#dbe2ef;--accent:#184ca8;--before:#fee7e7;--before-text:#8c1d27;--after:#ddf6e8;--after-text:#145537;--keyword:#6731a6;--string:#8b330e;--comment:#4e6d50;--number:#155ca1}
@media(prefers-color-scheme:dark){:root{--page:#111928;--card:#19243a;--text:#eff4ff;--muted:#b0bfd8;--stroke:#34435f;--accent:#a9c5ff;--before:#48262f;--before-text:#ffb5bb;--after:#1c3e36;--after-text:#a7e8c5;--keyword:#dfbaff;--string:#ffbf91;--comment:#a3d8a1;--number:#8bd5ff}}
*{box-sizing:border-box}body{margin:0;background:var(--page);color:var(--text);font:15px/1.5 system-ui,sans-serif}
.wrapper{max-width:1450px;margin:auto;padding:30px clamp(16px,4vw,48px)}
.review-return{position:fixed;bottom:12px;right:20px;z-index:2;border:1px solid var(--stroke);border-radius:8px;background:var(--card);color:var(--accent);font:inherit;padding:8px 14px;cursor:pointer}
header{border-bottom:1px solid var(--stroke);padding-bottom:20px;margin-bottom:24px}
h1{font-size:clamp(24px,4vw,36px);line-height:1.15;margin:0 0 8px}h2{font-size:16px;margin:0 0 12px}
header p{color:var(--muted);margin:0}a{color:var(--accent)}
.layout{display:grid;grid-template-columns:minmax(180px,265px) minmax(0,1fr);gap:24px;align-items:start}
nav{position:sticky;top:16px;max-height:calc(100vh - 32px);overflow:auto;background:var(--card);border:1px solid var(--stroke);border-radius:12px;padding:14px}
label{font-weight:600}input{display:block;width:100%;margin:7px 0 15px;padding:8px 10px;border:1px solid var(--stroke);border-radius:7px;background:var(--page);color:var(--text);font:inherit}
.nav-group{border:0;margin:0 0 10px}.nav-group summary{padding:4px 0}
.nav-group summary span{color:var(--muted);font-weight:500;margin-left:4px}
.nav-group a{display:block;padding:5px 0;overflow-wrap:anywhere;line-height:1.3}
h2 span{color:var(--muted);font-weight:500;margin-left:4px}
.objects{margin-bottom:24px}details{background:var(--card);border:1px solid var(--stroke);border-radius:11px;margin:0 0 10px;overflow:hidden;scroll-margin-top:14px}
details:target{outline:2px solid var(--accent)}summary{cursor:pointer;padding:12px 14px;font-weight:650;overflow-wrap:anywhere}.details{border-top:1px solid var(--stroke);padding:10px 14px 14px}
.property,.raw{margin:6px 0;overflow-wrap:anywhere}.property{font-weight:600}.raw{white-space:pre-wrap;color:var(--muted)}
.tag{font-weight:500;color:var(--accent);margin-right:5px}
.hunk{margin:8px 0;border:1px solid var(--stroke);border-radius:7px;overflow:hidden}.hunk p{margin:0;padding:4px 8px;color:var(--muted);background:var(--page)}
.hunk pre{margin:0;padding:0 0 3px;white-space:pre-wrap;overflow-wrap:anywhere;font:13px/1.45 Consolas,monospace}
.line{display:block;padding:2px 6px}.line-sign{display:inline-block;width:2ch;font-weight:700}
.before{background:var(--before);color:var(--before-text)}.after{background:var(--after);color:var(--after-text)}
.bsl-module h3{margin:4px 0;font:600 14px/1.5 system-ui,sans-serif;overflow-wrap:anywhere}
.provenance,.source-label{margin:6px 0;color:var(--muted);font-size:13px}
.bsl-method{padding:10px 0 14px;border-top:1px solid var(--stroke)}.bsl-method h4{margin:0 0 6px;font-size:16px;overflow-wrap:anywhere}
.bsl-expand{margin:8px 0}.bsl-expand>summary{padding:7px 10px}.bsl-expand>pre,.bsl-expand>p,.bsl-expand>details{margin:6px 8px}
.source-code{margin:0;border:1px solid var(--stroke);border-radius:7px;padding:4px 0;overflow:auto;max-height:70vh;color:var(--text);font:13px/1.5 Consolas,monospace}
.source-code .line{min-width:max-content;border-left:3px solid transparent;padding:1px 7px 1px 4px}
.source-code .changed.before{border-color:var(--before-text)}.source-code .changed.after{border-color:var(--after-text)}
.source-code .changed{color:inherit}.line-number{display:inline-block;width:7ch;text-align:right;padding-right:2ch;color:var(--muted);user-select:none}.gap{display:block;padding-left:2ch;color:var(--muted)}
.source-code .line:target{outline:2px solid var(--accent);outline-offset:-2px;scroll-margin-block:14px}
.module-nav{display:flex;align-items:center;justify-content:space-between;gap:8px;margin:6px 8px;color:var(--muted)}
.module-nav button{padding:5px 9px;border:1px solid var(--stroke);border-radius:5px;background:var(--card);color:var(--accent);font:inherit;cursor:pointer}
.module-nav button:disabled{color:var(--muted);opacity:.6;cursor:default}
.module-change{display:block;min-width:max-content;padding:3px 8px;background:var(--page);border-block:1px solid var(--stroke);color:var(--muted);font-weight:600}
.module-change.is-current,.module-code .is-current{outline:2px solid var(--accent);outline-offset:-2px}
.bsl-keyword,.bsl-directive{color:var(--keyword);font-weight:600}.bsl-string{color:var(--string)}.bsl-comment{color:var(--comment);font-style:italic}.bsl-number{color:var(--number)}
.legend{display:flex;flex-wrap:wrap;gap:8px;margin:0 0 13px}.legend span{padding:3px 7px;border-radius:4px}
footer{display:flex;flex-wrap:wrap;gap:12px;border-top:1px solid var(--stroke);padding-top:12px}
[hidden]{display:none!important}:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
@media(max-width:760px){.layout{grid-template-columns:minmax(0,1fr)}nav{position:static;max-height:260px}}
</style>
'@
    $scriptText = @'
<script>
const search = document.querySelector('#object-search');
const entries = [...document.querySelectorAll('details[data-object]')];
const links = [...document.querySelectorAll('a[data-object]')];
document.querySelector('#search-box').hidden = !entries.length;
search.addEventListener('input', () => {
  const term = search.value.trim().toLocaleLowerCase('ru');
  for (const [index, entry] of entries.entries()) {
    const matches = entry.querySelector('summary').textContent.toLocaleLowerCase('ru').includes(term);
    entry.hidden = links[index].hidden = !matches;
    if (term && matches) links[index].closest('.nav-group').open = true;
  }
  document.querySelector('#no-matches').hidden = !entries.length || entries.some(entry => !entry.hidden);
});
for (const link of links) link.addEventListener('click', () => document.querySelector(link.hash).open = true);
const moduleNavigators = new Map();
for (const moduleView of document.querySelectorAll('details[data-view="module"]')) {
  const code = moduleView.querySelector('.module-code');
  const changes = [...code.querySelectorAll('.module-change')];
  const bar = moduleView.querySelector('.module-nav');
  const previous = bar.querySelector('[data-prev]');
  const next = bar.querySelector('[data-next]');
  const counter = bar.querySelector('output');
  let index = -1;
  let highlighted;
  let lastJumpScroll;
  function select(targetIndex, row) {
    highlighted?.classList.remove('is-current');
    highlighted = row || changes[targetIndex];
    highlighted?.classList.add('is-current');
    index = targetIndex;
    counter.textContent = (index + 1) + ' / ' + changes.length;
    previous.disabled = index < 1;
    next.disabled = index >= changes.length - 1;
  }
  function jump(targetIndex, row = changes[targetIndex]) {
    if (!row) return;
    select(targetIndex, row);
    code.scrollTop += row.getBoundingClientRect().top - code.getBoundingClientRect().top - 8;
    lastJumpScroll = code.scrollTop;
  }
  previous.addEventListener('click', () => jump(index - 1));
  next.addEventListener('click', () => jump(index + 1));
  code.addEventListener('scroll', () => {
    if (lastJumpScroll === code.scrollTop) return;
    lastJumpScroll = undefined;
    const top = code.getBoundingClientRect().top + 9;
    let active = -1;
    for (const change of changes) {
      if (change.getBoundingClientRect().top > top) break;
      active++;
    }
    if (active !== index) select(active);
  }, {passive: true});
  select(-1);
  bar.hidden = false;
  moduleNavigators.set(moduleView, jump);
}
for (const link of document.querySelectorAll('.source-jump')) link.addEventListener('click', event => {
  const row = document.querySelector(link.hash);
  if (!row) return;
  event.preventDefault();
  for (let parent = row.parentElement; parent; parent = parent.parentElement) {
    if (parent.tagName === 'DETAILS') parent.open = true;
  }
  const moduleView = row.closest('details[data-view="module"]');
  moduleView.scrollIntoView({block: 'start'});
  moduleNavigators.get(moduleView)(Number(row.dataset.change), row);
});
</script>
'@
    # Keep the complete static report usable even if the viewer is missing or
    # scripting/storage is disabled. Local review marks never enter transfer state.
    $viewer = ''
    try {
        $template = Read-Utf8Text -Path (Join-Path $PSScriptRoot '../../assets/repository-review.html')
        $identity = Get-DotEnvPolicyTextHash -Text ("$Title`n$Basis`n" + $content.ToString())
        $source = [ordered]@{
            view = $View; reviewId = [string]$Binding['reviewId']; branch = [string]$Binding['branch']
            head = [string]$Binding['head']; baseVersion = [string]$Binding['baseVersion']
            cfSha256 = [string]$Binding['cfSha256']; fingerprint = $identity
        }
        $packet = @{ schema = 'itl-review-comments-v1'; source = $source; comments = @(Get-RepositoryReviewComments -Previous $Previous -View $View) }
        $data = ConvertTo-RepositoryReviewPacketJson $packet
        $viewer = '<script id="itl-feedback" type="application/json">' + $data + '</script>' + $template.Replace('__REVIEW_ID__', $identity)
    } catch {
        Write-Host "ITL repository transfer viewer: $($_.Exception.Message)"
    }
    $document = @"
<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>$htmlTitle</title>$style</head>
<body><div class="wrapper">
<header><h1>$htmlTitle</h1><p>$htmlBasis</p></header>
<div class="layout"><nav aria-label="Объекты"><div id="search-box" hidden><label for="object-search">Поиск по объектам</label>
<input id="object-search" type="search" placeholder="Имя или тип объекта"></div>$nav</nav>
<main><div class="legend"><span class="before">− Исходное содержимое</span><span class="after">+ CF ветки</span></div>
<p id="no-matches" hidden aria-live="polite">Объекты не найдены.</p>$content
<footer><a href="$textLink">Текст отчёта</a>$fullLink</footer>
</main></div></div>$scriptText$viewer</body></html>
"@
    Write-Utf8Text -Path $path -Value $document
    return $path
}

function Get-RepositoryTransferSourceVersion {
    param([object]$Record)
    return [int](Get-RepositoryTransferValue -Record $Record -Name 'sourceVersion' -Default $Record.baseVersion)
}

function Get-RepositoryTransferSupplementalMismatch {
    param([object[]]$Objects, [string]$ReportPath)
    $root = Split-Path -Parent $ReportPath
    $scratch = Join-Path $root ('m-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
    try {
        New-Item -ItemType Directory -Path $scratch -ErrorAction Stop | Out-Null
        $base = Get-RepositoryTransferInfoBase
        $dump = Export-RepositoryTransferCandidateFiles -InfoBasePath $base.path -Kind $base.kind `
            -OutputPath (Join-Path $scratch 'source') -Names @($Objects | ForEach-Object name)
        foreach ($object in $Objects) {
            foreach ($file in $object.files) {
                $actual = Get-RepositoryTransferFileSha (Join-Path $dump $file.path)
                if ($actual -cne [string]$file.sha) {
                    [pscustomobject]@{ name = $object.name; path = $file.path; actual = $actual; expected = [string]$file.sha }
                }
            }
        }
    } finally {
        Remove-RepositoryTransferMaterialScratch -Root $root -Path $scratch
    }
}

function Test-RepositoryTransferAppliedExtension {
    # The dumped files prove the reviewed content; the repository version proves
    # that nothing outside it changed. Designer cannot compare the extension with
    # the CFE reliably in the base that created the repository.
    param([object]$Record, [string]$ReportPath, [int]$AgainstVersion)
    $mismatch = @(Get-RepositoryTransferSupplementalMismatch -Objects @($Record.contentFiles) -ReportPath $ReportPath)
    if ($mismatch.Count) {
        $materialReport = [IO.Path]::ChangeExtension($ReportPath, 'material.json')
        Write-Utf8Text -Path $materialReport -Value (ConvertTo-Json -InputObject $mismatch -Depth 4)
        return [pscustomobject]@{ matches = $false; path = $materialReport; differences = @($mismatch | ForEach-Object name | Sort-Object -Unique) }
    }
    $basis = Invoke-RepositoryTransferCompare -FirstVersion $AgainstVersion -ReportPath $ReportPath
    # The file of the root is no proof when the CFE holds changes that stay out of
    # the transfer; the reviewed properties then have to appear in the report.
    if ($Record.rootRequired -and $AgainstVersion -eq [int]$Record.baseVersion -and @($Record.contentFiles | ForEach-Object name) -notcontains 'Конфигурация') {
        $reviewed = ConvertFrom-RepositoryTransferCompareReport -Text (Read-Utf8Text -Path ([string]$Record.fullReportPath))
        if (@($reviewed.rootProperties | Where-Object { $_ -notin $basis.rootProperties }).Count) {
            return [pscustomobject]@{ matches = $false; path = $basis.path; differences = @('Конфигурация') }
        }
    }
    $different = @((Split-RepositoryTransferCompare -Report $basis -Scope $Record).excluded | ForEach-Object name | Sort-Object -Unique)
    return [pscustomobject]@{ matches = ($different.Count -eq 0); path = $basis.path; differences = $different; differsOnlyFromRepository = $true; cfDifferences = $different }
}

function Get-RepositoryTransferKeptFormChanges {
    # A CF built from XML can record some form elements differently from the
    # repository, for example the source of a search string inside a Gantt chart.
    # When Git changed only the module, such a difference is not part of the task.
    param([object[]]$Changes, [object]$Record)
    $forms = @(Get-RepositoryTransferValue -Record $Record -Name 'moduleForms' -Default @())
    return @($Changes | Where-Object { $_.name -in $forms -and $_.lines[$_.start] -notmatch '^\t+- Модуль(?: |$)' })
}

function Test-RepositoryTransferAppliedResult {
    param([object]$Record, [string]$ReportPath, [int]$AgainstVersion = (Get-RepositoryTransferSourceVersion $Record), [switch]$BeforeCommit)
    if (Test-RepositoryTransferExtensionTarget) { return (Test-RepositoryTransferAppliedExtension -Record $Record -ReportPath $ReportPath -AgainstVersion $AgainstVersion) }
    $branch = Invoke-RepositoryTransferCompare -SecondFile ([string]$Record.cfCopyPath) -ReportPath $ReportPath
    $supplemental = @(Get-RepositoryTransferValue -Record $Record -Name 'supplementalObjects' -Default @())
    if ($supplemental.Count) {
        $mismatch = @(Get-RepositoryTransferSupplementalMismatch -Objects $supplemental -ReportPath $ReportPath)
        if ($mismatch.Count) {
            $materialReport = [IO.Path]::ChangeExtension($ReportPath, 'material.json')
            Write-Utf8Text -Path $materialReport -Value (ConvertTo-Json -InputObject $mismatch -Depth 4)
            return [pscustomobject]@{ matches = $false; path = $materialReport; differences = @($mismatch | ForEach-Object name | Sort-Object -Unique) }
        }
    }
    # A resumed load can already contain a newer version. Let the recovery
    # owner identify it before accepting differences absent from the review.
    $checkOutsideScope = $Record.rootRequired -or ($BeforeCommit -and -not $branch.empty) -or
        $AgainstVersion -ne [int]$Record.baseVersion -or @(Get-RepositoryTransferValue -Record $Record -Name 'excludedDifferences' -Default @()).Count -gt 0
    $kept = @(Get-RepositoryTransferKeptFormChanges -Changes $branch.changes -Record $Record)
    if (-not $checkOutsideScope -and ($branch.empty -or $kept.Count -ne @($branch.changes).Count)) {
        return [pscustomobject]@{ matches = $branch.empty; path = $branch.path; differences = @($branch.changes | ForEach-Object { $_.name } | Sort-Object -Unique) }
    }
    # Compare both sides with Designer. In-scope values must equal the reviewed
    # CF; out-of-scope values must equal the pinned repository version.
    # A form whose module alone is loaded keeps the rest of the repository version.
    $different = @((Split-RepositoryTransferCompare -Report $branch -Scope $Record).selected | Where-Object { $_ -notin $kept })
    if ($different.Count -gt 0) {
        return [pscustomobject]@{ matches = $false; path = $branch.path; differences = @($different | ForEach-Object { $_.name } | Sort-Object -Unique) }
    }
    $basis = Invoke-RepositoryTransferCompare -FirstVersion $AgainstVersion -ReportPath ([IO.Path]::ChangeExtension($ReportPath, 'basis.txt'))
    $different = @((Split-RepositoryTransferCompare -Report $basis -Scope $Record).excluded) +
        @(Get-RepositoryTransferKeptFormChanges -Changes $basis.changes -Record $Record)
    return [pscustomobject]@{
        matches = ($different.Count -eq 0)
        path = $basis.path
        differences = @($different | ForEach-Object name | Sort-Object -Unique)
        differsOnlyFromRepository = $true
        cfDifferences = @($branch.changes | ForEach-Object name | Sort-Object -Unique)
    }
}

function Test-RepositoryTransferHistoryDisjoint {
    # True only when the history itself proves that no version of the range touches
    # the scope. Anything else, including a possible overlap, needs the comparison.
    param([object]$Scope, [int]$Before, [int]$After, [string]$WorkRoot, [int[]]$Except = @())
    $rootRequired = [bool]$Scope.rootRequired
    if ($rootRequired -and (Test-RepositoryTransferExtensionTarget)) { return $false }
    $known = $script:RepositoryTransferHistory
    $versions = if ($null -ne $known -and $known.workRoot -ceq $WorkRoot -and $known.from -le $Before + 1) { $known.versions } else {
        Get-RepositoryTransferVersions -From ($Before + 1) -To $After -WorkRoot $WorkRoot
    }
    $versions = @($versions | Where-Object { $_.version -gt $Before -and $_.version -le $After } | Sort-Object version -Unique)
    # A number absent from the report was either never created or not read.
    if ($versions.Count -ne $After - $Before) { return $false }
    foreach ($version in $versions) {
        # The reviewed CF was built on these versions.
        if ($version.version -in $Except) { continue }
        $resized = @(@($version.added) + @($version.deleted) | Where-Object { $_ })
        $names = @($resized + @($version.changed) | Where-Object { $_ })
        if (-not $names.Count) { return $false }
        if ($rootRequired -and @($resized | Where-Object { $_ -match '^[^.]+\.[^.]+$' }).Count) { return $false }
        foreach ($name in $names) {
            if ($name -notmatch '\.' -or $name -like 'Конфигурация.*') {
                if ($rootRequired) { return $false }
                continue
            }
            if ($name -notmatch '^\w+(?:\.\w+)+$' -or (Test-RepositoryTransferObjectInScope -Name $name -Scope $Scope)) { return $false }
            # An attribute is reported under its owner, so the owner of a selected part is a possible overlap.
            if (@($Scope.objects | Where-Object { ([string]$_).StartsWith("$name.", [StringComparison]::OrdinalIgnoreCase) }).Count) { return $false }
        }
    }
    return $true
}

function Get-RepositoryTransferTouchedNames {
    # Compared objects that belong to the scope or contain a part of it.
    param([object[]]$Changes, [object]$Scope)
    foreach ($change in $Changes) {
        $name = [string]$change.name
        $rootStructureChanged = $Scope.rootRequired -and ($name -match '^[^.]+\.[^.]+$') -and ($change.lines[$change.start] -match '^\t+- (?:-->|<--|\^)')
        $containsSelected = @($Scope.objects | Where-Object { ([string]$_).StartsWith("$name.", [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
        if ($rootStructureChanged -or $containsSelected -or (Test-RepositoryTransferObjectInScope -Name $name -Scope $Scope)) { $name }
    }
}

function Assert-RepositoryTransferDisjointVersion {
    param([object]$Scope, [int]$Before, [int]$After, [string]$WorkRoot)
    if ($Before -eq $After) { return }
    if ($After -lt $Before) { throw "REPOSITORY_TRANSFER_MATERIAL_CHANGED: repository version $Before is no longer the baseline. Prepare a new transfer from version $After." }
    if (Test-RepositoryTransferHistoryDisjoint -Scope $Scope -Before $Before -After $After -WorkRoot $WorkRoot) {
        Write-Host "Repository versions $($Before + 1)-$After do not touch the reviewed scope according to the repository history."
        return
    }
    $diff = Invoke-RepositoryTransferCompare -FirstVersion $Before -SecondVersion $After -ReportPath (Join-Path $WorkRoot "repository-$Before-vs-$After.txt")
    $conflicts = @(Get-RepositoryTransferTouchedNames -Changes $diff.changes -Scope $Scope)
    if ($conflicts.Count) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'repository-advanced') -join "`n")
        throw "REPOSITORY_TRANSFER_SCOPE_CHANGED: newer repository versions touch the reviewed scope ($($conflicts -join ', ')). Report: $($diff.path)"
    }
}

function Test-RepositoryTransferLoadDrift {
    param([object]$Record, [object]$Result)
    if (-not (Get-RepositoryTransferValue -Record $Result -Name 'differsOnlyFromRepository' -Default $false)) { return $false }
    $approved = @(Get-RepositoryTransferValue -Record $Record -Name 'excludedDifferences' -Default @())
    if (@($Result.differences | Where-Object { $_ -notin $approved }).Count) { return $false }
    $targets = @(Get-RepositoryTransferTopLevelNames -Objects $Result.differences)
    $full = @(Get-RepositoryTransferValue -Record $Record -Name 'fullObjects' -Default @())
    $protected = @(Get-RepositoryTransferTopLevelNames -Objects (@($Record.objects) + $full + @($Result.cfDifferences)))
    return $targets.Count -gt 0 -and @($targets | Where-Object { $_ -notmatch '^[^.]+\.[^.]+$' -or $_ -in $protected }).Count -eq 0
}

function Sync-RepositoryTransferSource {
    param([Collections.IDictionary]$Record, [object]$Proof, [string]$WorkRoot, [switch]$FreshLoad,
        [int]$ScopeBase = (Get-RepositoryTransferSourceVersion $Record))
    $base = Get-RepositoryTransferSourceVersion $Record
    $latest = Get-RepositoryTransferLatestVersion -Hint $base -WorkRoot $WorkRoot
    Assert-RepositoryTransferDisjointVersion -Scope $Record -Before $ScopeBase -After $latest -WorkRoot $WorkRoot
    if ($Proof.matches -and $latest -eq $base) { return $Proof }

    $canReceive = $Proof.matches -or ($FreshLoad -and (Test-RepositoryTransferLoadDrift -Record $Record -Result $Proof))
    if (-not $canReceive -and $latest -eq $base) { return $Proof }
    if (-not $canReceive) {
        # A previous invocation may have received the latest configuration and
        # stopped before saving its proof. Adoption here requires a full match.
        $current = Test-RepositoryTransferAppliedResult -Record $Record -AgainstVersion $latest -ReportPath (Join-Path $WorkRoot "adopt-$latest-vs-cf.txt")
        if ($current.matches) { $Record['sourceVersion'] = $latest }
        return $current
    }

    for ($receiveAttempt = 1; $receiveAttempt -le 2; $receiveAttempt++) {
        Set-RunStage -Stage 'repository-transfer.receive-unlocked' -Detail 'Receiving the latest repository objects while keeping captured objects.'
        Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryUpdateCfg', '-force') + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
        $received = Get-RepositoryTransferLatestVersion -Hint $latest -WorkRoot $WorkRoot
        Assert-RepositoryTransferDisjointVersion -Scope $Record -Before $latest -After $received -WorkRoot $WorkRoot
        $after = Test-RepositoryTransferAppliedResult -Record $Record -AgainstVersion $received -ReportPath (Join-Path $WorkRoot "received-$received-vs-cf.txt")
        if ($after.matches) {
            $Record['sourceVersion'] = $received
            return $after
        }
        if ($received -eq $latest) { return $after }
        # Another version appeared after the receive. Retry only from a proved
        # coherent configuration, never from an unexplained mixture.
        $previous = Test-RepositoryTransferAppliedResult -Record $Record -AgainstVersion $latest -ReportPath (Join-Path $WorkRoot "received-$latest-vs-cf.txt")
        if (-not $previous.matches) { return $after }
        $Record['sourceVersion'] = $latest
        $latest = $received
    }
    return $after
}

function Get-RepositoryTransferVersionTime {
    param([object]$Version)
    $stamp = "$([string]$Version.date) $([string]$Version.time)".Trim()
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($stamp, 'dd.MM.yyyy H:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed)) {
        throw "REPOSITORY_TRANSFER_HISTORY_UNREADABLE: version $($Version.version) has no creation time ('$stamp')."
    }
    return $parsed
}

function Assert-RepositoryTransferMasterCurrent {
    # master was captured from the source infobase; it must not predate the latest
    # repository version, otherwise the branch misses that version.
    param([int]$LatestVersion, [string]$WorkRoot, [object]$State)
    $version = @(Get-RepositoryTransferVersions -From $LatestVersion -To $LatestVersion -WorkRoot $WorkRoot) | Select-Object -First 1
    if ($null -eq $version) { throw "REPOSITORY_TRANSFER_HISTORY_UNREADABLE: version $LatestVersion is missing from the history report." }
    $master = Get-MasterBranch
    $captured = Get-RepositoryTransferGitLine log -1 --format=%cI $master -- (Get-ExportPath)
    if (-not $captured) { throw 'REPOSITORY_TRANSFER_MASTER_UNKNOWN: master has no configuration capture.' }
    $masterTime = [datetimeoffset]::Parse($captured).LocalDateTime
    $contained = Test-RepositoryTransferGit merge-base --is-ancestor $master HEAD
    if (-not $contained -and $null -ne $State) {
        # A branch prepared on the predecessor already contains the same configuration.
        $chain = Get-RepositoryTransferChain -State $State
        $contained = $null -ne $chain -and (Test-RepositoryTransferSameSources -From ([string]$chain.commit) -To $master)
    }
    if (-not $contained -or $masterTime -lt (Get-RepositoryTransferVersionTime -Version $version)) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Run /itl-refresh, then /itl-check, /itl-result and the transfer command again.'
        $reason = if (-not $contained) { 'the branch does not contain the current master' } else { "repository version $LatestVersion was created after the last master capture" }
        throw "REPOSITORY_TRANSFER_BRANCH_BEHIND_REPOSITORY: $reason."
    }
}

function Write-RepositoryTransferObjectList {
    # A new or wholly changed object is committed with its child objects.
    param([string[]]$Objects, [string[]]$FullObjects = @(), [bool]$IncludeRoot, [string]$Path)
    $items = @($Objects | ForEach-Object { [pscustomobject]@{ name = $_; scope = $(if ($_ -in $FullObjects) { 'full' } else { 'partial' }) } })
    if ($IncludeRoot) { $items += [pscustomobject]@{ name = 'Конфигурация'; scope = 'partial' } }
    return (Write-ConfigRepositoryObjectList -Plan ([pscustomobject]@{ items = $items }) -Path $Path)
}

function Add-RepositoryTransferStatusLines {
    param([System.Collections.Generic.List[string]]$Lines, [object]$Record)
    if ($null -eq $Record) {
        Add-RunUserReportLine -Lines $Lines -Label 'Перенос' -Value 'не начат'
        return
    }
    $resultLabel = if (Get-RepositoryTransferValue -Record $Record -Name 'extensionName' -Default '') { 'CFE' } else { 'CF' }
    foreach ($line in @(Get-RepositoryTransferTargetLines -Record $Record)) { $Lines.Add($line) | Out-Null }
    $task = Get-RepositoryTransferValue -Record $Record -Name 'task'
    $taskIssue = [string](Get-RepositoryTransferValue -Record $task -Name 'issue' -Default '')
    $taskSkip = [string](Get-RepositoryTransferValue -Record $task -Name 'skipWords' -Default '')
    if ($taskIssue) { Add-RunUserReportLine -Lines $Lines -Label 'Обращение' -Value "$taskIssue$(if ($task.title) { ": $($task.title)" })" }
    elseif ($taskSkip) { Add-RunUserReportLine -Lines $Lines -Label 'Обращение' -Value "без Mantis по решению пользователя: «$taskSkip»" }
    $chain = Get-RepositoryTransferValue -Record $Record -Name 'predecessor'
    if ($null -ne $chain) {
        $confirmed = Get-RepositoryTransferValue -Record $chain -Name 'version'
        Add-RunUserReportLine -Lines $Lines -Label 'Собрано на результате ветки' -Value "$($chain.branch)$(if ($confirmed) { ", в хранилище начиная с версии $confirmed" } else { ', ещё не помещён' })"
    }
    foreach ($pair in @(
        @('Этап', 'stage'), @('Режим просмотра', 'mode'), @('Попытка', 'attempt'), @('Версия хранилища при просмотре', 'baseVersion'), @('Полученная версия хранилища', 'sourceVersion'),
        @($resultLabel, 'cfPath'), @("SHA-256 $resultLabel", 'cfSha256'),
        @('Проверки ветки при подготовке', 'verificationSummary'),
        @('Текст версии', 'commitComment'), @('Решение', 'decision'), @('Дымовая проверка', 'smoke'), @('Созданная версия', 'committedVersion'), @('Подтверждение версии', 'commitProof'), @('master', 'masterCommit'), @('Mantis', 'mantis'), @('Ошибка', 'lastError'))) {
        $value = [string](Get-RepositoryTransferValue -Record $Record -Name $pair[1] -Default '')
        if ($pair[1] -eq 'verificationSummary' -and $value -match '^Как есть по решению пользователя\. (?<status>[a-z-]+)(?:;|$)') {
            # Old transfers stored the technical verifier diagnostic in this field.
            $value = "Как есть по решению пользователя. $(Get-RepositoryTransferVerificationText -Status $Matches.status)"
        }
        if ($value) { Add-RunUserReportLine -Lines $Lines -Label $pair[0] -Value $value }
    }
    $previousReportPath = ''
    foreach ($pair in @(@('Итог относительно хранилища', 'totalReviewPath', 'totalReportPath'), @('Изменения в ИБ сейчас', 'nowReviewPath', 'nowReportPath'))) {
        $textPath = [string](Get-RepositoryTransferValue -Record $Record -Name $pair[2] -Default '')
        if ($textPath) {
            $reviewPath = [string](Get-RepositoryTransferValue -Record $Record -Name $pair[1] -Default '')
            $displayPath = if ($reviewPath -and (Test-Path -LiteralPath $reviewPath -PathType Leaf)) { $reviewPath } else { $textPath }
            if ($displayPath -ne $previousReportPath) {
                Add-RunUserReportLine -Lines $Lines -Label $pair[0] -Value $displayPath
                $previousReportPath = $displayPath
            }
        }
    }
    $objects = @(Get-RepositoryTransferValue -Record $Record -Name 'objects' -Default @())
    if ($objects.Count -gt 0) { $Lines.Add('Объекты: ' + ($objects -join ', ')) | Out-Null }
    $keptForms = @(Get-RepositoryTransferValue -Record $Record -Name 'keptFormContent' -Default @())
    if ($keptForms.Count -gt 0) {
        Add-RunUserReportLine -Lines $Lines -Label 'Переносится только модуль, остальные отличия формы в CF не переносятся' -Value ($keptForms -join ', ')
    }
    $unchanged = @(Get-RepositoryTransferValue -Record $Record -Name 'unchangedCandidates' -Default @())
    if ($unchanged.Count -gt 0) {
        Add-RunUserReportLine -Lines $Lines -Label 'Кандидаты из Git без отличий в конфигурации' -Value ($unchanged -join ', ')
    }
    $excluded = @(Get-RepositoryTransferValue -Record $Record -Name 'excludedDifferences' -Default @())
    if ($excluded.Count -gt 0) {
        Add-RunUserReportLine -Lines $Lines -Label 'Отличия CF вне состава' -Value ($excluded -join ', ')
        Add-RunUserReportLine -Lines $Lines -Label 'Полное сравнение для диагностики' -Value ([string]$Record.fullReportPath)
    }
}

function Get-RepositoryTransferDecisionOptions {
    param([string]$Situation)
    $options = switch ($Situation) {
        'review' {
            @{ action = 'approve'; label = 'Принять показанный состав'; effect = 'В хранилище попадут только перечисленные правки. После помещения захваты этих объектов будут сняты.' }
            @{ action = 'reconsider'; label = 'Пересмотреть состав'; effect = 'Перенос вернётся в ветку на исправление. Следующая попытка потребует нового просмотра и проверки захватов.' }
        }
        'excluded' {
            @{
                action = 'ignore-exclusions'; label = 'Игнорировать отличия вне состава и продолжить'
                effect = 'В хранилище попадут только показанные правки. Захваты помещённых объектов снимутся. Исключённые объекты сохранят содержимое текущей версии и свои захваты.'
                risk = 'Если среди исключений есть зависимость задачи, она тоже не попадёт в версию.'
            }
            @{ action = 'reconsider'; label = 'Пересмотреть состав'; effect = 'Включите только необходимые зависимости задачи, затем проверьте захваты и просмотрите новый результат.' }
        }
        'checks' {
            @{ action = 'check'; label = 'Выполнить проверки'; effect = 'Перенос продолжится после успешных проверок ветки и дымового сценария.' }
            @{ action = 'as-is'; label = 'Поместить изменения как есть'; effect = 'В хранилище попадёт проверенный по составу результат без проверок ветки и дымового сценария.'; risk = 'Ошибка поведения может остаться незамеченной.' }
        }
        'applicability' {
            @{ action = 'fix-branch'; label = 'Исправить расширение в ветке'; effect = 'После /itl-check и /itl-result команда переноса покажет новый просмотр.' }
            @{ action = 'check-again'; label = 'Подготовить указанный контур и повторить проверку'; effect = 'Повторный prepare проверит конфигурацию заново. Состав не изменится.' }
            @{ action = 'as-is'; label = 'Принять как есть'; effect = 'Повторите approve с -RepositoryTransferDecidedBy human и -RepositoryTransferAsIs.'; risk = 'В названной конфигурации расширение может не подключиться.' }
        }
        'smoke-failed' {
            @{ action = 'fix-branch'; label = 'Исправить ветку и повторить перенос'; effect = 'Подключённая ИБ вернётся к версии хранилища, чтобы следующая ветка не ждала. Изменённые правки потребуют нового просмотра.' }
            @{ action = 'as-is'; label = 'Поместить изменения как есть'; effect = 'В хранилище попадёт проверенный по составу результат с известной ошибкой дымового сценария.' }
        }
        'smoke-unavailable' {
            @{ action = 'retry-smoke'; label = 'Повторить дымовую проверку после устранения причины'; effect = 'Помещение будет отложено до получения результата.' }
            @{ action = 'commit-by-human'; label = 'Поместить по решению пользователя'; effect = 'В хранилище попадёт проверенный по составу результат.'; risk = 'Работа сценария в подключённой ИБ останется неподтверждённой.' }
        }
        'applied-mismatch' {
            @{ action = 'retry-apply'; label = 'Устранить расхождение в подключённой ИБ и повторить apply'; effect = 'Если подтверждён согласованный результат, workflow продолжит с обновления ИБ. Если восстановлено состояние до загрузки, workflow заново загрузит файлы задачи.' }
            @{ action = 'exclude-object'; label = 'Исключить спорный объект и подготовить перенос заново'; effect = 'Сначала восстановите проверенное состояние ИБ и отмените текущую попытку. В версию войдёт только новый согласованный состав.'; risk = 'Задача может быть перенесена частично.' }
        }
        'source-changed' {
            @{ action = 'restore-source'; label = 'Уточнить происхождение расхождений и привести подключённую ИБ к ожидаемому состоянию, сохранив работу коллег'; effect = 'После повторной сверки перенос сможет продолжиться.' }
            @{ action = 'reconsider'; label = 'Пересмотреть состав после согласования правок в ИБ'; effect = 'Потребуются новое сравнение и подтверждение. До этого задача в хранилище не попадёт.' }
        }
        'repository-advanced' {
            @{ action = 'prepare-again'; label = 'Учесть новые версии хранилища и подготовить новый перенос'; effect = 'Если задача уже загружена в подключённую ИБ, сначала согласуйте, как сохранить эти правки. Понадобятся новое сравнение и подтверждение.' }
        }
        'commit-ambiguous' {
            @{ action = 'verify-history'; label = 'Сверить историю и содержимое версий'; effect = 'Если нужная версия уже создана, фиксируем её результат без повторного помещения. Если её нет, дальнейший перенос требует свежего сравнения.' }
            @{ action = 'inspect-with-owner'; label = 'Разобрать кандидатов с владельцем хранилища'; effect = 'Повторное помещение до сверки может создать лишнюю версию.' }
        }
    }
    $defer = switch ($Situation) {
        'commit-ambiguous' { 'Уже созданные версии сохранятся. Точный итог помещения пока неизвестен.' }
        { $_ -in @('applied-mismatch', 'smoke-failed', 'smoke-unavailable') } {
            'Команда не создаст новую версию. Шаг release вернёт подключённую ИБ к версии хранилища, сохранит захваты и пропустит следующую ветку.'
        }
        { $_ -in @('source-changed', 'repository-advanced') } {
            'Команда не создаст новую версию. Текущее содержимое подключённой ИБ и захваты сохранятся.'
        }
        default { 'Новая версия не создаётся, захваты сохраняются.' }
    }
    return @($options) + @{ action = 'defer'; label = 'Отложить'; effect = $defer }
}

function Format-RepositoryTransferDecisionOptions {
    param([string]$Situation)
    foreach ($option in (Get-RepositoryTransferDecisionOptions -Situation $Situation)) {
        "$($option.label). $($option.effect)$(if ($option.ContainsKey('risk')) { ' ' + $option.risk })"
    }
}

function Write-RepositoryTransferReport {
    param([string]$Title, [object]$Record, [switch]$Queue, [string]$Question = '')
    $stage = [string](Get-RepositoryTransferValue -Record $Record -Name 'stage' -Default 'not-started')
    $next = [string](Get-RepositoryTransferValue -Record $Record -Name 'nextAction' -Default '')
    Set-RunStage -Stage "repository-transfer.$stage" -Detail $next
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("## $Title") | Out-Null
    Add-RepositoryTransferStatusLines -Lines $lines -Record $Record
    $situation = switch ($stage) {
        'prepared' {
            if (@(Get-RepositoryTransferValue -Record $Record -Name 'excludedDifferences' -Default @()).Count -gt 0) { 'excluded' } else { 'review' }
            if (-not (Get-RepositoryTransferValue -Record $Record -Name 'asIs' -Default $false) -and @(Get-RepositoryTransferOpenApplicability -Record $Record).Count) { 'applicability' }
        }
        { $_ -in @('smoke-failed', 'smoke-unavailable') } { $stage }
        'applying' { if (Get-RepositoryTransferValue -Record $Record -Name 'lastError' -Default '') { 'applied-mismatch' } }
    }
    if ($situation) {
        $lines.Add('')
        $lines.Add('Варианты дальнейших действий')
        foreach ($option in @($situation | ForEach-Object { Format-RepositoryTransferDecisionOptions -Situation $_ } | Select-Object -Unique)) { $lines.Add("- $option") }
    }
    if ($Question) {
        $lines.Add('')
        $lines.Add($Question)
    }
    if ($Queue) { Add-RepositoryTransferQueueLines -Lines $lines }
    Write-AndSetRunUserReport -Lines $lines
}

function Get-RepositoryTransferNextAction {
    param([string]$Stage, [string]$Mode, [object]$Record)
    $smokeFirst = $null -ne $Record -and -not [bool](Get-RepositoryTransferValue -Record $Record -Name 'asIs' -Default $false) -and
        $null -eq (Get-RepositoryTransferValue -Record $Record -Name 'applied') -and $null -eq (Get-RepositoryTransferValue -Record $Record -Name 'earlySmoke')
    $smokeText = 'выполните дымовой сценарий в ИБ ветки и запишите smoke; для обработчика обновления или реструктуризации запишите smoke connected с причиной'
    switch ($Stage) {
        'prepared' {
            $review = if ($Mode -eq 'review') { 'покажите человеку итоговое сравнение; после его ответа: approve или reject' } else { 'изучите итоговое сравнение: approve или reject; непонятную деталь покажите человеку' }
            return $(if ($smokeFirst) { "$review. Не дожидаясь решения, $smokeText" } else { $review })
        }
        'approved' { return $(if ($smokeFirst) { "$smokeText; затем apply" } else { 'apply' }) }
        'applying' { return 'apply (сверит фактическое состояние ИБ)' }
        'applied' { return 'выполните дымовой сценарий и запишите его результат: smoke' }
        'smoke-failed' { return 'release (вернёт подключённую ИБ и освободит очередь), затем исправьте ветку, /itl-check, /itl-result и повторите команду переноса' }
        'smoke-unavailable' { return 'если решение человека уже есть: commit с -RepositoryTransferDecidedBy human; иначе release, чтобы не держать очередь, и вопрос человеку' }
        'releasing' { return 'release (сверит и завершит возврат подключённой ИБ)' }
        'deferred' { return 'устраните причину; после правок выполните /itl-check и /itl-result; затем prepare' }
        'smoke-passed' { return 'commit с комментарием версии' }
        'smoke-skipped' { return 'commit с комментарием версии (помещение как есть по решению пользователя)' }
        'committing' { return 'commit (сверит историю хранилища)' }
        'committed' { return 'update-master' }
        'master-updated' { return 'запишите итог в Mantis или пропустите: complete; остальные пункты задачи покажет task-completion' }
        'returned' { return 'исправьте ветку по замечаниям, затем /itl-check, /itl-result и повторите команду переноса' }
        default { return '' }
    }
}

function Set-RepositoryTransferStage {
    param([object]$State, [Collections.IDictionary]$Record, [string]$Stage)
    $Record['stage'] = $Stage
    $Record['nextAction'] = Get-RepositoryTransferNextAction -Stage $Stage -Mode ([string]$Record['mode']) -Record $Record
    Save-RepositoryTransferRecord -State $State -Record $Record
}

function Invoke-RepositoryTransferPrepare {
    param([object]$State, [object]$Existing)
    $existingStage = [string](Get-RepositoryTransferValue -Record $Existing -Name 'stage' -Default '')
    if ($existingStage -in @('applying', 'applied', 'smoke-passed', 'smoke-skipped', 'committing', 'committed', 'master-updated', 'releasing')) {
        throw "REPOSITORY_TRANSFER_IN_PROGRESS: the transfer is at stage '$existingStage'. Continue it with: $(Get-RepositoryTransferNextAction -Stage $existingStage -Mode ([string](Get-RepositoryTransferValue -Record $Existing -Name 'mode' -Default '')))."
    }
    $applied = if ($existingStage -in @('smoke-failed', 'smoke-unavailable', 'returned', 'prepared', 'approved')) { Get-RepositoryTransferValue -Record $Existing -Name 'applied' -Default $null } else { $null }
    if ($null -ne $applied) { Assert-RepositoryTransferReviewedTarget -Record (ConvertTo-RepositoryTransferHashtable -Value $Existing) }
    # Before any 1C launch: the number belongs to the text of the version.
    . Import-ItlTaskRecord
    $taskBinding = Resolve-ItlTask -State $State -Transfer $Existing -SkipWords $TaskMantisSkipped -NewDelivery -Repeat 'repository-transfer -RepositoryTransferStep prepare'
    $State = Read-DevBranchState -Name $DevBranchName
    if (-not $RepositoryTransferMode) { $RepositoryTransferMode = Get-ItlTaskDeliveryMode -Binding $taskBinding -State $State }
    $workRoot = Get-RepositoryTransferWorkRoot -State $State
    Set-RunStage -Stage 'repository-transfer.result' -Detail 'Checking the CF identity and selected verification route.'
    $result = Get-RepositoryTransferCheckedResult -State $State -AsIs:$RepositoryTransferAsIs
    $scope = Get-RepositoryTransferScope -State $State
    $chain = if ($script:RepositoryTransferChainAdmitted) { Get-RepositoryTransferChain -State $State }
    if ($null -eq $chain) {
        Set-RunStage -Stage 'repository-transfer.version' -Detail 'Reading the latest repository version.'
        $hint = [int](Get-RepositoryTransferValue -Record $Existing -Name 'baseVersion' -Default 0)
        $latest = Get-RepositoryTransferLatestVersion -Hint $hint -WorkRoot $workRoot
    } else { $latest = [int]$chain.baseVersion }
    $attempt = 1
    if ($null -ne $chain) {
        # apply checks the repository and the connected infobase in the turn of this branch.
        Write-Host "Reviewing on the approved result of '$($chain.branch)'; the connected infobase is not used."
    } elseif ($null -ne $applied) {
        $attempt = [int](Get-RepositoryTransferValue -Record $Existing -Name 'attempt' -Default 1) + 1
        $base = Get-RepositoryTransferSourceVersion $applied
        Assert-RepositoryTransferDisjointVersion -Scope $applied -Before $base -After $latest -WorkRoot $workRoot
        Set-RunStage -Stage 'repository-transfer.probe' -Detail 'Checking that the source infobase still holds only the first applied CF.'
        $probe = Test-RepositoryTransferAppliedResult -Record $applied -ReportPath (Join-Path $workRoot 'probe-applied.txt')
        if (-not $probe.matches) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
            throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase differs from the first applied CF. Report: $($probe.path)"
        }
    } else {
        if (Test-RepositoryTransferExtensionTarget) { Assert-RepositoryTransferExtensionMasterCurrent -State $State -LatestVersion $latest -WorkRoot $workRoot }
        else { Assert-RepositoryTransferMasterCurrent -LatestVersion $latest -WorkRoot $workRoot -State $State }
        Set-RunStage -Stage 'repository-transfer.probe' -Detail 'Checking the source infobase for uncommitted changes.'
        $probe = Invoke-RepositoryTransferCompare -FirstVersion $latest -ReportPath (Join-Path $workRoot 'probe-repository.txt')
        if (-not $probe.empty) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
            throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase differs from repository version $latest. Report: $($probe.path)"
        }
    }
    $review = @{ reviewId = [guid]::NewGuid().ToString('N') }
    $reviewRoot = Get-RepositoryTransferReviewRoot -WorkRoot $workRoot -ReviewId $review.reviewId
    New-Item -ItemType Directory -Path $reviewRoot | Out-Null
    $saved = $false
    try {
        $baseline = Join-Path $reviewRoot (Get-RepositoryTransferBaselineName)
        if ($null -ne $chain) {
            Set-RunStage -Stage 'repository-transfer.snapshot' -Detail 'Fixing the approved CF of the predecessor for review.'
            if (Test-Path -LiteralPath ([string]$chain.cfPath) -PathType Leaf) { Copy-Item -LiteralPath ([string]$chain.cfPath) -Destination $baseline }
            if ((Get-RepositoryTransferFileSha $baseline) -ine [string]$chain.cfSha256) {
                Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Обновите ветку: refresh-dev-branch -RefreshFromTransferQueue. Затем проверки, экспорт и prepare.'
                throw "REPOSITORY_TRANSFER_PREDECESSOR_CHANGED: the approved CF of '$($chain.branch)' was rebuilt or removed: $($chain.cfPath)"
            }
        } else {
            Set-RunStage -Stage 'repository-transfer.snapshot' -Detail "Exporting repository version $latest for review."
            Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryDumpCfg', $baseline, '-v', [string]$latest) + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
        }
        if (-not (Test-Path -LiteralPath $baseline -PathType Leaf) -or (Get-Item -LiteralPath $baseline).Length -eq 0) {
            throw "REPOSITORY_TRANSFER_COMPARE_FAILED: Designer did not export version $latest to $baseline. Check the repository connection and repeat prepare."
        }
        $review.baselineSha256 = (Get-FileHash -LiteralPath $baseline -Algorithm SHA256).Hash
        $record = New-RepositoryTransferReviewRecord -State $State -Existing $Existing -Applied $applied -Scope $scope -Result $result -Latest $latest -Attempt $attempt -ReviewRoot $reviewRoot -Review $review -Chain $chain
        $record['task'] = New-ItlTransferTask -Binding $taskBinding
        $carried = Get-RepositoryTransferCarriedApproval -Existing $Existing -Record $record
        if ($null -ne $carried) {
            $record['approval'] = $carried
            $record['approvedAt'] = [string]$carried.at
            $record['decision'] = "сохранено, правки ветки не изменились: $($carried.decision)"
            $applicabilityDecision = [string](Get-RepositoryTransferValue -Record $carried -Name 'applicabilityDecision' -Default '')
            if ($applicabilityDecision) { $record['applicabilityDecision'] = $applicabilityDecision }
            Set-RepositoryTransferChainOrder -Record $record
        }
        Set-RepositoryTransferStage -State $State -Record $record -Stage $(if ($null -ne $carried) { 'approved' } else { 'prepared' })
        $saved = $true
    } finally {
        if ($saved) { Remove-RepositoryTransferReviewBaseline -WorkRoot $workRoot -Record $Existing }
        else { Remove-RepositoryTransferReviewBaseline -WorkRoot $workRoot -Record $review }
    }
    Write-RepositoryTransferReport -Title $(if ($null -ne $carried) { 'Перенос в хранилище: правки ветки прежние, одобрение сохранено' } else { 'Перенос в хранилище: сравнение готово' }) -Record $record
}

function New-RepositoryTransferReviewRecord {
    param([object]$State, [object]$Existing, [object]$Applied, [object]$Scope, [object]$Result,
        [int]$Latest, [int]$Attempt, [string]$ReviewRoot, [object]$Review, [object]$Chain)
    Set-RunStage -Stage 'repository-transfer.compare' -Detail 'Comparing the fixed repository and branch CF files.'
    $target = Get-RepositoryTransferTarget
    $isExtension = $target.kind -ceq 'extension'
    $totalReport = Join-Path $ReviewRoot "attempt-$Attempt-total.txt"
    $total = if ($isExtension) { Invoke-RepositoryTransferCompare -FirstVersion $Latest -SecondFile $Result.cfPath -ReportPath $totalReport }
        else { Invoke-RepositoryTransferCompare -FirstFile (Join-Path $ReviewRoot 'baseline.cf') -SecondFile $Result.cfPath -ReportPath $totalReport -BranchState $(if ($null -ne $Chain) { $State }) }
    $scope.reviewId = $Review.reviewId
    $scope.commitFullObjects = @($total.changes | Where-Object {
        $_.name -in $Scope.fullObjects -and $_.lines[$_.start] -match '^\t+- (?:-->|<--)'
    } | ForEach-Object name | Sort-Object -Unique)
    $partition = Split-RepositoryTransferCompare -Report $total -Scope $scope
    $selected = Get-RepositoryTransferReviewedScope -Scope $Scope -Partition $partition
    $contentFiles = @()
    if ($isExtension) {
        $omittedNames = @($selected.omitted | ForEach-Object name)
        # Another object missing from the scope makes the reviewed root file unusable as the expected one.
        $rootCandidate = @(if ($selected.rootRequired -and -not $partition.excluded.Count) { [pscustomobject]@{ name = 'Конфигурация'; full = $false; relativePaths = @('Configuration.xml') } })
        $contentFiles = @(Get-RepositoryTransferSupplementalReview -Scope $Scope -Candidates (@($Scope.candidates) + $rootCandidate) -DetailNames $omittedNames -Result $Result -ReviewRoot $ReviewRoot)
        $supplemental = @($contentFiles | Where-Object { $_.name -in $omittedNames })
    } else {
        $supplemental = @(Get-RepositoryTransferSupplementalReview -Scope $Scope -Candidates $selected.omitted -Result $Result -ReviewRoot $ReviewRoot)
    }
    if ($supplemental.Count) {
        $selected = Get-RepositoryTransferReviewedScope -Scope $Scope -Partition $partition -Supplemental $supplemental
    }
    if (-not $selected.objects.Count) {
        $excluded = @($partition.excluded | ForEach-Object { $_.name } | Sort-Object -Unique)
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Сверить состав задачи и пересобрать результат. Новый перенос сможет включить подтверждённые правки.`nИгнорировать все отличия или отложить. Состав останется пустым, версии не будет, захваты сохранятся."
        throw "REPOSITORY_TRANSFER_EMPTY_COMPARISON: в сравнении с версией $latest нет правок в объектах задачи. Исключения: $($excluded -join ', '). Отчёт: $($total.path)"
    }
    if (-not $selected.loadPaths.Count) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Сверьте отчёт и файлы задачи, обновите ветку и повторите prepare. Захваты сохранены.'
        throw "REPOSITORY_TRANSFER_BRANCH_CONTENT_UNCONFIRMED: для рассмотренных отличий нет файлов для частичной загрузки. Отчёт: $($total.path)"
    }
    # There is no reliable report between an extension and a CFE, so a repeated
    # attempt shows the total comparison only.
    $previousApplied = $applied
    if ($isExtension) { $applied = $null }
    $now = if ($null -ne $applied) { Invoke-RepositoryTransferCompare -SecondFile $result.cfPath -ReportPath (Join-Path $ReviewRoot "attempt-$attempt-now.txt") } else { $total }
    $totalReportPath = Write-RepositoryTransferScopedComparison -Report $total -Partition $partition -Supplemental $supplemental
    $nowPartition = if ($null -ne $applied) { Split-RepositoryTransferCompare -Report $now -Scope $selected } else { $partition }
    $nowReportPath = if ($null -ne $applied) { Write-RepositoryTransferScopedComparison -Report $now -Partition $nowPartition } else { $totalReportPath }
    $totalReviewPath = ''
    $nowReviewPath = ''
    $applicability = @(if ($isExtension) { Get-RepositoryTransferApplicability -State $State -CfePath $Result.cfPath -WorkRoot $ReviewRoot })
    $basisText = if ($isExtension) {
        $verdicts = @($applicability | ForEach-Object { "$(if ($_.componentId) { $_.componentId } else { 'конфигурация ветки' }) — $(switch ($_.status) { 'passed' { 'подходит' } 'failed' { 'не подходит' } default { 'не проверено' } })$(if ($_.detail) { ": $($_.detail)" })" })
        "Расширение $($target.extensionName), версия хранилища $latest и CFE ветки. Конфигурации: $($verdicts -join '; ')"
    } elseif ($null -ne $Chain) { "Одобренный результат ветки $($Chain.branch), ещё не помещённый в хранилище, и CF ветки" } else { "Версия хранилища $latest и CF ветки" }
    $binding = @{ reviewId = $Review.reviewId; branch = $State.devBranch; head = $result.head; baseVersion = $Latest; cfSha256 = $result.sha256 }
    try {
        $totalModules = Get-RepositoryReviewModules -Scope $scope -Base ([string](Get-RepositoryTransferValue -Record $scope -Name 'baseCommit' -Default '')) -Head $result.head -ExcludeOwners @($supplemental | ForEach-Object name)
        $totalReviewPath = Write-RepositoryTransferReviewHtml -Report $total -Partition $partition -Title 'Итог относительно хранилища' -Basis $basisText -TextPath $totalReportPath -Modules $totalModules -Supplemental $supplemental -Binding $binding -Previous $Existing
        $nowReviewPath = if ($null -ne $applied) {
            $nowModules = Get-RepositoryReviewModules -Scope $scope -Base ([string](Get-RepositoryTransferValue -Record $applied -Name 'head' -Default '')) -Head $result.head
            Write-RepositoryTransferReviewHtml -Report $now -Partition $nowPartition -Title 'Изменения в подключённой ИБ' -Basis 'Текущая конфигурация подключённой ИБ и CF ветки' -TextPath $nowReportPath -Modules $nowModules -Binding $binding -Previous $Existing -View now
        } else { $totalReviewPath }
    } catch {
        Write-Host "ITL repository transfer HTML report: $($_.Exception.Message)"
    }
    # A smoke of the branch infobase belongs to the CF, not to the review of it.
    $earlySmoke = Get-RepositoryTransferValue -Record $Existing -Name 'earlySmoke'
    if ($null -ne $previousApplied -or $RepositoryTransferAsIs -or [string](Get-RepositoryTransferValue -Record $earlySmoke -Name 'cfSha256' -Default '') -cne [string]$Result.sha256) { $earlySmoke = $null }
    $record = [ordered]@{
        id = $(if ($Existing) { [string](Get-RepositoryTransferValue -Record $Existing -Name 'id' -Default ([guid]::NewGuid().ToString('N'))) } else { [guid]::NewGuid().ToString('N') })
        mode = $RepositoryTransferMode
        asIs = [bool]$RepositoryTransferAsIs
        verificationSummary = $(if ($RepositoryTransferAsIs) { "Как есть по решению пользователя. $(Format-RepositoryTransferVerification $result.verification)" } elseif ($result.decision -eq 'transfer-checked') { "Состав проверен. Открытые пункты вне переноса: $($result.verification.acceptanceRemaining -join ', ')" })
        attempt = $attempt
        baseVersion = $latest
        sourceVersion = $(if ($null -ne $previousApplied) { Get-RepositoryTransferSourceVersion $previousApplied } else { $latest })
        head = $result.head
        cfPath = $result.cfPath
        cfSha256 = $result.sha256
        manifestPath = $result.manifestPath
        reviewId = $Review.reviewId
        baselineSha256 = $Review.baselineSha256
        deltaSha256 = Get-RepositoryTransferDeltaSha256 -Scope $scope -Head $result.head -WorkRoot (Split-Path -Parent $ReviewRoot)
        repositoryPath = Get-RepositoryTransferRepositoryPath
        sourceInfoBasePath = (Get-RepositoryTransferInfoBase).path
        baseCommit = [string](Get-RepositoryTransferValue -Record $scope -Name 'baseCommit' -Default '')
        predecessor = $Chain
        objects = @($selected.objects)
        fullObjects = @($selected.fullObjects)
        commitFullObjects = @($selected.commitFullObjects)
        rootRequired = $selected.rootRequired
        exportPath = $scope.exportPath
        loadPaths = @($selected.loadPaths)
        moduleForms = @($selected.moduleForms)
        keptFormContent = @(Get-RepositoryTransferKeptFormChanges -Changes $partition.selected -Record $selected | ForEach-Object name | Sort-Object -Unique)
        totalReportPath = $totalReportPath
        totalReviewPath = $totalReviewPath
        totalReportSha256 = $total.sha256
        nowReportPath = $nowReportPath
        nowReviewPath = $nowReviewPath
        fullReportPath = $total.path
        unchangedCandidates = @($selected.omitted | ForEach-Object name)
        supplementalObjects = @(foreach ($object in $supplemental) {
            @{ name = $object.name; files = @(foreach ($file in $object.files) { @{ path = $file.path; sha = $file.sha } }) }
        })
        excludedDifferences = @($partition.excluded | ForEach-Object { $_.name } | Sort-Object -Unique)
        applied = $applied
        earlySmoke = $earlySmoke
        smoke = $(if ($null -ne $earlySmoke) { [string]$earlySmoke.text } else { '' })
        createdAt = $(if ($Existing) { [string](Get-RepositoryTransferValue -Record $Existing -Name 'createdAt' -Default (Get-Date).ToString('o')) } else { (Get-Date).ToString('o') })
    }
    if ($isExtension) {
        $record['componentId'] = $target.componentId
        $record['extensionName'] = $target.extensionName
        $record['contentFiles'] = @(foreach ($object in $contentFiles) {
            @{ name = $object.name; files = @(foreach ($file in $object.files) { @{ path = $file.path; sha = $file.sha } }) }
        })
        $record['applicability'] = $applicability
        $record['otherBases'] = @($target.otherBases)
        $record['applied'] = $previousApplied
    }
    return $record
}

function Assert-RepositoryTransferStage {
    param([object]$Record, [string[]]$Allowed, [string]$Step)
    $stage = [string](Get-RepositoryTransferValue -Record $Record -Name 'stage' -Default '')
    if ($stage -notin $Allowed) {
        $next = Get-RepositoryTransferNextAction -Stage $stage -Mode ([string](Get-RepositoryTransferValue -Record $Record -Name 'mode' -Default ''))
        throw "REPOSITORY_TRANSFER_STAGE: '$Step' is not available at stage '$stage'.$(if ($next) { " Next: $next." })"
    }
}

function Assert-RepositoryTransferResultUnchanged {
    param([object]$State, [Collections.IDictionary]$Record)
    $result = Get-RepositoryTransferCheckedResult -State $State -AsIs:([bool]$Record['asIs'])
    if ($result.sha256 -cne [string]$Record['cfSha256'] -or $result.cfPath -cne [string]$Record['cfPath'] -or $result.head -cne [string]$Record['head']) {
        throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: the CF was rebuilt or HEAD moved after the review. Repeat the transfer command for a new review.'
    }
    return $result
}

function Assert-RepositoryTransferMaterialUnchanged {
    # The decision belongs to this CF, this repository version and this composition.
    param([object]$State, [Collections.IDictionary]$Record, [string]$WorkRoot, [switch]$Resuming)
    $result = Assert-RepositoryTransferResultUnchanged -State $State -Record $Record
    $legacy = ($Resuming -and -not $Record['reviewId'])
    $baseline = if (-not $legacy) { Assert-RepositoryTransferReviewBaseline -Record $Record -WorkRoot $WorkRoot }
    $reviewedVersion = [int]$Record['baseVersion']
    $latest = Get-RepositoryTransferLatestVersion -Hint $reviewedVersion -WorkRoot $WorkRoot
    Assert-RepositoryTransferDisjointVersion -Scope $Record -Before $reviewedVersion -After $latest -WorkRoot $WorkRoot
    if ($legacy -or (Test-RepositoryTransferExtensionTarget)) {
        # Preserve recovery for an older workflow already in the applying stage.
        $total = Invoke-RepositoryTransferCompare -FirstVersion $reviewedVersion -SecondFile $result.cfPath -ReportPath (Join-Path $WorkRoot "attempt-$($Record['attempt'])-recheck.txt")
    } else {
        $total = Invoke-RepositoryTransferCompare -FirstFile $baseline -SecondFile $result.cfPath -ReportPath (Join-Path (Split-Path -Parent $baseline) "attempt-$($Record['attempt'])-recheck.txt")
    }
    if ($total.sha256 -cne [string]$Record['totalReportSha256']) {
        throw "REPOSITORY_TRANSFER_MATERIAL_CHANGED: the reviewed composition changed. New report: $($total.path). Repeat the transfer command for a new review."
    }
    return $latest
}

function Assert-RepositoryTransferReviewBaseline {
    param([Collections.IDictionary]$Record, [string]$WorkRoot)
    $path = Join-Path (Get-RepositoryTransferReviewRoot -WorkRoot $WorkRoot -ReviewId ([string]$Record['reviewId'])) (Get-RepositoryTransferBaselineName)
    Assert-RepositoryTransferReviewedTarget -Record $Record
    if (-not $Record['baselineSha256'] -or -not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne [string]$Record['baselineSha256']) {
        throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: the reviewed repository snapshot changed. Repeat prepare for a new review.'
    }
    return $path
}

function Assert-RepositoryTransferReviewedTarget {
    param([Collections.IDictionary]$Record)
    if ($Record['reviewId'] -and ([string]$Record['repositoryPath'] -cne (Get-RepositoryTransferRepositoryPath) -or
        [string]$Record['sourceInfoBasePath'] -cne (Get-RepositoryTransferInfoBase).path)) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Верните подключённую ИБ и хранилище, для которых выполнен просмотр, и повторите текущий шаг. Для переноса в другую ИБ сначала разберите состояние прежней попытки и подготовьте новый просмотр.'
        throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: the repository or source infobase differs from the reviewed target.'
    }
}

function Invoke-RepositoryTransferDecision {
    param([object]$State, [object]$Existing, [bool]$Approve)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    Assert-RepositoryTransferStage -Record $record -Allowed @('prepared') -Step $(if ($Approve) { 'approve' } else { 'reject' })
    if ($RepositoryTransferDecidedBy -notin @('human', 'agent')) { throw 'REPOSITORY_TRANSFER_DECIDER_REQUIRED: pass -RepositoryTransferDecidedBy human or agent.' }
    if ($RepositoryTransferDecidedBy -eq 'agent' -and [string]$record['mode'] -ne 'auto') {
        throw 'REPOSITORY_TRANSFER_HUMAN_REVIEW_REQUIRED: the review mode needs the human decision.'
    }
    Assert-RepositoryTransferResultUnchanged -State $State -Record $record | Out-Null
    if ($Approve) {
        Assert-RepositoryTransferReviewBaseline -Record $record -WorkRoot (Get-RepositoryTransferWorkRoot -State $State) | Out-Null
        Assert-RepositoryTransferApplicabilityAccepted -Record $record
    }
    $record['decision'] = "$(if ($Approve) { 'принято' } else { 'возвращено' }): $RepositoryTransferDecidedBy, $((Get-Date).ToString('o'))$(if ($RepositoryTransferComment) { "; $RepositoryTransferComment" })"
    if ($Approve) {
        $record['approvedAt'] = (Get-Date).ToString('o')
        $record['approval'] = [ordered]@{
            decidedBy = $RepositoryTransferDecidedBy; at = $record['approvedAt']; decision = $record['decision']
            deltaSha256 = [string](Get-RepositoryTransferValue -Record $record -Name 'deltaSha256' -Default '')
            objects = @($record['objects']); rootRequired = [bool]$record['rootRequired']
            applicability = @(Get-RepositoryTransferOpenApplicability -Record $record)
            applicabilityDecision = [string](Get-RepositoryTransferValue -Record $record -Name 'applicabilityDecision' -Default '')
        }
        Set-RepositoryTransferChainOrder -Record $record
    } else { $record['approval'] = $null }
    Set-RepositoryTransferStage -State $State -Record $record -Stage $(if ($Approve) { 'approved' } else { 'returned' })
    if (-not $Approve) { Remove-RepositoryTransferReviewBaseline -WorkRoot (Get-RepositoryTransferWorkRoot -State $State) -Record $record }
    Write-RepositoryTransferReport -Title $(if ($Approve) { 'Перенос в хранилище: решение принято' } else { 'Перенос в хранилище: возвращено в ветку' }) -Record $record
}

function Get-RepositoryTransferNestedDescriptors {
    # Designer resolves the forms, layouts and subsystems that a listed descriptor
    # names. Their own descriptors must exist beside it, even when they are not loaded.
    param([string]$Export, [string[]]$Paths)
    $root = [IO.Path]::GetFullPath($Export).TrimEnd('\', '/')
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($path in $Paths) { $queue.Enqueue([IO.Path]::GetFullPath($path)) }
    while ($queue.Count) {
        $path = $queue.Dequeue()
        $relative = $path.Substring($root.Length + 1)
        if ([IO.Path]::GetExtension($path) -ine '.xml' -or $relative -notmatch '[\\/]' -or $relative -match '[\\/]Ext[\\/]') { continue }
        $directory = [IO.Path]::ChangeExtension($path, $null).TrimEnd('.')
        if (-not [IO.Directory]::Exists($directory)) { continue }
        foreach ($collection in [IO.Directory]::GetDirectories($directory)) {
            if ([IO.Path]::GetFileName($collection) -ieq 'Ext') { continue }
            foreach ($descriptor in [IO.Directory]::GetFiles($collection, '*.xml')) { $descriptor; $queue.Enqueue($descriptor) }
        }
    }
}

function Invoke-RepositoryTransferLoad {
    param([Collections.IDictionary]$Record, [string]$WorkRoot)
    $export = [IO.Path]::GetFullPath($Record['exportPath']).TrimEnd('\', '/')
    $files = [string[]]$Record['loadPaths']
    $listPath = Join-Path $WorkRoot "attempt-$($Record['attempt'])-files.txt"
    $scratch = $null
    try {
        # With Configuration.xml in -listFile, Designer also reads files next to
        # the listed ones. Give it only the reviewed hierarchy, even on resume;
        # nested descriptors are added unlisted, and the comparison follows.
        if ($Record['rootRequired']) {
            $loadDirectory = Join-Path $WorkRoot ('l-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            $scratch = (New-Item -ItemType Directory -Path $loadDirectory -ErrorAction Stop).FullName
            $copy = {
                param([string]$source)
                if (-not (Test-ItlArtifactPathWithoutReparse -Root $export -Path $source)) {
                    throw "REPOSITORY_TRANSFER_MATERIAL_CHANGED: restore the reviewed file under the export and repeat apply: $source"
                }
                $relative = [IO.Path]::GetFullPath($source).Substring($export.Length + 1)
                $destination = Join-Path $scratch $relative
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
                if (-not [IO.File]::Exists($destination)) { [IO.File]::Copy($source, $destination) }
                $destination
            }
            $nested = @(Get-RepositoryTransferNestedDescriptors -Export $export -Paths $files)
            $files = @(foreach ($source in $files) { & $copy $source })
            foreach ($source in $nested) { & $copy $source | Out-Null }
            $export = $scratch
        }
        [IO.File]::WriteAllLines($listPath, [string[]]$files, [Text.UTF8Encoding]::new($true))
        Invoke-RepositoryTransferDesigner -Repository:([bool]$Record['rootRequired']) -DesignerArgs (@(
            '/LoadConfigFromFiles', $export, '-listFile', $listPath, '-partial', '-Format', 'Hierarchical'
        ) + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
    } finally {
        if ($scratch) { Remove-RepositoryTransferMaterialScratch -Root $WorkRoot -Path $scratch }
    }
}

function Invoke-RepositoryTransferApply {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    Assert-RepositoryTransferStage -Record $record -Allowed @('approved', 'applying') -Step 'apply'
    $workRoot = Get-RepositoryTransferWorkRoot -State $State
    $resumed = ([string]$record['stage'] -eq 'applying')
    if (-not $resumed -and -not $record.Contains('supplementalObjects') -and @(Get-RepositoryTransferValue -Record $record -Name 'unchangedCandidates' -Default @()).Count) {
        throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: повторите prepare и согласуйте состав со сверкой пропущенных объектов.'
    }
    $loadNeeded = $true
    if ($resumed) {
        Assert-RepositoryTransferReviewedTarget -Record $record
        $after = Test-RepositoryTransferAppliedResult -Record $record -ReportPath (Join-Path $workRoot 'resume-main-vs-cf.txt')
        $after = Sync-RepositoryTransferSource -Record $record -Proof $after -WorkRoot $workRoot
        $loadNeeded = -not $after.matches
    } else {
        $chain = Get-RepositoryTransferValue -Record $record -Name 'predecessor'
        if ($null -ne $chain -and -not (Get-RepositoryTransferValue -Record $chain -Name 'confirmedAt')) {
            Set-RunStage -Stage 'repository-transfer.predecessor' -Detail 'Confirming that the repository holds the result under this CF.'
            Confirm-RepositoryTransferPredecessor -State $State -Record $record -WorkRoot $workRoot
        }
        $latest = Assert-RepositoryTransferMaterialUnchanged -State $State -Record $record -WorkRoot $workRoot
        $applied = Get-RepositoryTransferValue -Record $record -Name 'applied' -Default $null
        $probe = if ($null -ne $applied) {
            Test-RepositoryTransferAppliedResult -Record $applied -ReportPath (Join-Path $workRoot 'apply-probe-applied.txt')
        } else {
            # Another branch may have committed through this infobase after the review;
            # the check above has proved that its versions do not touch this scope.
            $baseline = if ($latest -ne (Get-RepositoryTransferSourceVersion $record)) {
                Invoke-RepositoryTransferCompare -FirstVersion $latest -ReportPath (Join-Path $workRoot 'apply-probe-latest.txt')
            }
            if ($null -ne $baseline -and $baseline.empty) { $record['sourceVersion'] = $latest } else {
                $baseline = Invoke-RepositoryTransferCompare -FirstVersion (Get-RepositoryTransferSourceVersion $record) -ReportPath (Join-Path $workRoot 'apply-probe-repository.txt')
            }
            [pscustomobject]@{ matches = $baseline.empty; path = $baseline.path }
        }
        if (-not $probe.matches) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
            throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase changed after the review. Report: $($probe.path)"
        }
        $record['cfCopyPath'] = Join-Path $workRoot "attempt-$($record['attempt']).$((Get-RepositoryTransferTarget).resultKind)"
        Copy-Item -LiteralPath ([string]$record['cfPath']) -Destination $record['cfCopyPath'] -Force
        if ((Get-FileHash -LiteralPath $record['cfCopyPath'] -Algorithm SHA256).Hash -ine [string]$record['cfSha256']) {
            throw 'REPOSITORY_TRANSFER_MATERIAL_CHANGED: the CF changed while it was copied. Repeat prepare for a new review.'
        }
        if ($null -ne $chain) {
            Set-RunStage -Stage 'repository-transfer.locks' -Detail 'Locking the objects that the commit of the predecessor released.'
            Lock-RepositoryTransferChainObjects -Record $record -WorkRoot $workRoot
        }
        if ([bool]$record['rootRequired']) {
            Set-RunStage -Stage 'repository-transfer.root' -Detail 'Locking the configuration root for added or removed objects.'
            Invoke-ConfigRepositoryObjectOperation -Operation '/ConfigurationRepositoryLock' -ObjectListPath (Write-RepositoryTransferObjectList -Objects @() -IncludeRoot $true -Path (Join-Path $workRoot 'root.xml'))
        }
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'applying'
    }
    if ($loadNeeded) {
        if ($resumed) {
            # An interrupted load is repeated only when the infobase still matches its pre-load basis.
            $applied = Get-RepositoryTransferValue -Record $record -Name 'applied' -Default $null
            $basis = if ($null -ne $applied) {
                Test-RepositoryTransferAppliedResult -Record $applied -ReportPath (Join-Path $workRoot 'resume-basis.txt')
            } else {
                $baseline = Invoke-RepositoryTransferCompare -FirstVersion (Get-RepositoryTransferSourceVersion $record) -ReportPath (Join-Path $workRoot 'resume-basis.txt')
                [pscustomobject]@{ matches = $baseline.empty; path = $baseline.path }
            }
            if (-not $basis.matches) {
                $record['lastError'] = "the source infobase matches neither the reviewed result nor its pre-load basis; report: $($basis.path)"
                Save-RepositoryTransferRecord -State $State -Record $record
                Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'applied-mismatch') -join "`n")
                throw "REPOSITORY_TRANSFER_APPLY_UNKNOWN: $($record['lastError']). A human decides how to continue or cancels."
            }
            Assert-RepositoryTransferMaterialUnchanged -State $State -Record $record -WorkRoot $workRoot -Resuming | Out-Null
        }
        Set-RunStage -Stage 'repository-transfer.load' -Detail 'Loading the task files into the locked objects of the source infobase.'
        Invoke-RepositoryTransferLoad -Record $record -WorkRoot $workRoot
        $after = Test-RepositoryTransferAppliedResult -Record $record -ReportPath (Join-Path $workRoot "attempt-$($record['attempt'])-main-vs-cf.txt")
        $after = Sync-RepositoryTransferSource -Record $record -Proof $after -WorkRoot $workRoot -FreshLoad
        if (-not $after.matches) {
            $record['lastError'] = "after the load the main configuration differs from the reviewed result ($($after.differences -join ', ')); report: $($after.path)"
            Save-RepositoryTransferRecord -State $State -Record $record
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'applied-mismatch') -join "`n")
            throw "REPOSITORY_TRANSFER_APPLY_MISMATCH: $($record['lastError'])."
        }
    }
    Save-RepositoryTransferRecord -State $State -Record $record
    Set-RunStage -Stage 'repository-transfer.update-db' -Detail 'Updating the database configuration of the source infobase.'
    Invoke-RepositoryTransferDesigner -DesignerArgs (@('/UpdateDBCfg') + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
    $record['applied'] = [ordered]@{
        cfCopyPath = $record['cfCopyPath']; cfSha256 = $record['cfSha256']; baseVersion = $record['baseVersion']; sourceVersion = (Get-RepositoryTransferSourceVersion $record); head = $record['head']
        objects = @($record['objects']); fullObjects = @($record['fullObjects']); rootRequired = $record['rootRequired']
        reviewId = $record['reviewId']; commitFullObjects = @($record['commitFullObjects'])
        supplementalObjects = @(Get-RepositoryTransferValue -Record $record -Name 'supplementalObjects' -Default @())
        contentFiles = @(Get-RepositoryTransferValue -Record $record -Name 'contentFiles' -Default @())
        moduleForms = @(Get-RepositoryTransferValue -Record $record -Name 'moduleForms' -Default @())
        excludedDifferences = @(Get-RepositoryTransferValue -Record $record -Name 'excludedDifferences' -Default @())
        at = (Get-Date).ToString('o')
    }
    $record['lastError'] = ''
    if ($record['asIs']) {
        $record['smoke'] = 'skipped: пользователь поручил поместить как есть'
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'smoke-skipped'
    } elseif (Test-RepositoryTransferEarlySmokePassed -Record $record) {
        $record['smoke'] = [string]$record['earlySmoke'].text
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'smoke-passed'
    } else {
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'applied'
    }
    Remove-RepositoryTransferReviewBaseline -WorkRoot $workRoot -Record $record
    Write-RepositoryTransferReport -Title "Перенос в хранилище: $((Get-RepositoryTransferTarget).resultKind.ToUpperInvariant()) применён к подключённой ИБ" -Record $record
}

function Test-RepositoryTransferEarlySmokePassed {
    param([object]$Record)
    $early = Get-RepositoryTransferValue -Record $Record -Name 'earlySmoke'
    return $null -ne $early -and [string]$early.result -ceq 'passed' -and [string]$early.cfSha256 -ceq [string]$Record['cfSha256']
}

function Invoke-RepositoryTransferEarlySmoke {
    # The branch infobase holds the CF of this transfer, so an ordinary change is
    # observed there and the connected infobase stays free for other branches.
    param([object]$State, [Collections.IDictionary]$Record)
    if ($RepositoryTransferSmoke -notin @('passed', 'failed', 'connected')) {
        throw 'REPOSITORY_TRANSFER_SMOKE_REQUIRED: before apply pass -RepositoryTransferSmoke passed or failed for the branch infobase, or connected with the reason to run it after the load.'
    }
    if ($RepositoryTransferSmoke -eq 'connected' -and -not $RepositoryTransferComment) {
        throw 'REPOSITORY_TRANSFER_COMMENT_REQUIRED: name the update handler or the restructuring that needs the connected infobase in -RepositoryTransferComment.'
    }
    $result = Assert-RepositoryTransferResultUnchanged -State $State -Record $Record
    $note = $(if ($RepositoryTransferComment) { ": $RepositoryTransferComment" })
    if ($RepositoryTransferSmoke -eq 'failed') {
        $Record['smoke'] = "failed, ИБ ветки$note"
        $Record['lastError'] = "дымовой сценарий не прошёл в ИБ ветки$note"
        $Record['earlySmoke'] = $null
        Set-RepositoryTransferStage -State $State -Record $Record -Stage 'deferred'
        Remove-RepositoryTransferReviewBaseline -WorkRoot (Get-RepositoryTransferWorkRoot -State $State) -Record $Record
        Write-RepositoryTransferReport -Title 'Перенос в хранилище отложен: дымовой сценарий не прошёл, подключённая ИБ не занята' -Record $Record
        return
    }
    $text = if ($RepositoryTransferSmoke -eq 'passed') { "passed, ИБ ветки$note" } else { "после загрузки в подключённую ИБ$note" }
    $Record['earlySmoke'] = [ordered]@{ result = $RepositoryTransferSmoke; cfSha256 = $result.sha256; text = $text; at = (Get-Date).ToString('o') }
    $Record['smoke'] = $text
    Set-RepositoryTransferStage -State $State -Record $Record -Stage ([string]$Record['stage'])
    Write-RepositoryTransferReport -Title 'Перенос в хранилище: дымовая проверка записана' -Record $Record
}

function Invoke-RepositoryTransferSmoke {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    if ([string]$record['stage'] -in @('prepared', 'approved') -and $null -eq (Get-RepositoryTransferValue -Record $record -Name 'applied')) {
        Invoke-RepositoryTransferEarlySmoke -State $State -Record $record
        return
    }
    Assert-RepositoryTransferStage -Record $record -Allowed @('applied', 'smoke-unavailable') -Step 'smoke'
    $stage = switch ($RepositoryTransferSmoke) { 'passed' { 'smoke-passed' } 'failed' { 'smoke-failed' } 'unavailable' { 'smoke-unavailable' } default { throw 'REPOSITORY_TRANSFER_SMOKE_REQUIRED: pass -RepositoryTransferSmoke passed, failed or unavailable.' } }
    $record['smoke'] = "$RepositoryTransferSmoke$(if ($RepositoryTransferComment) { ": $RepositoryTransferComment" })"
    Set-RepositoryTransferStage -State $State -Record $record -Stage $stage
    Write-RepositoryTransferReport -Title 'Перенос в хранилище: дымовая проверка записана' -Record $record
}

function Find-RepositoryTransferCommittedVersion {
    param([Collections.IDictionary]$Record, [string]$WorkRoot)
    $user = [string](Get-RepositoryTransferTarget).repositoryUser
    $candidates = @(Get-RepositoryTransferVersions -From ((Get-RepositoryTransferSourceVersion $Record) + 1) -WorkRoot $WorkRoot | Where-Object {
        $touched = @((@($_.added) + @($_.changed) + @($_.deleted)) | Where-Object { ([string]$_).Contains('.') })
        if ($Record['fullReportPath']) {
            $outside = @($touched | Where-Object {
                $name = if ($_ -like 'Конфигурация.*') { 'Конфигурация' } else { $_ }
                -not (Test-RepositoryTransferObjectInScope -Name $name -Scope $Record)
            })
        } else {
            $planned = Get-RepositoryTransferTopLevelNames -Objects @($Record['objects'])
            $outside = @(Get-RepositoryTransferTopLevelNames -Objects $touched | Where-Object { $_ -notin $planned })
        }
        [string]$_.user -eq $user -and [string]$_.comment -ceq [string]$Record['commitComment'] -and $outside.Count -eq 0 -and $touched.Count -gt 0
    })
    return @($candidates)
}

function Write-RepositoryTransferCommitList {
    param([Collections.IDictionary]$Record, [string]$WorkRoot)
    $full = if ($Record.Contains('commitFullObjects')) { @($Record['commitFullObjects']) } else { @($Record['fullObjects']) }
    return (Write-RepositoryTransferObjectList -Objects @($Record['objects']) -FullObjects $full -IncludeRoot ([bool]$Record['rootRequired']) -Path (Join-Path $WorkRoot 'commit-objects.xml'))
}

function Unlock-RepositoryTransferCommittedObjects {
    # An interrupted commit can create the version and keep the author's captures.
    # The caller has proved that this version equals the main configuration, so
    # -force, required for changed objects, replaces them with the same content.
    param([Collections.IDictionary]$Record, [int]$Version, [string]$WorkRoot)
    $newer = @(Get-RepositoryTransferVersions -From $Version -WorkRoot $WorkRoot | Where-Object version -gt $Version |
        ForEach-Object { @($_.added) + @($_.changed) + @($_.deleted) } | Where-Object {
            $name = if (-not ([string]$_).Contains('.') -or $_ -like 'Конфигурация.*') { 'Конфигурация' } else { [string]$_ }
            Test-RepositoryTransferObjectInScope -Name $name -Scope $Record
        })
    # A newer version of these objects proves that the captures are already released;
    # -force would then receive that version into the reviewed configuration.
    if ($newer.Count) { return }
    Set-RunStage -Stage 'repository-transfer.release-captures' -Detail 'Releasing captures left by the interrupted commit.'
    $listPath = Write-RepositoryTransferCommitList -Record $Record -WorkRoot $WorkRoot
    try {
        Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryUnLock', '-Objects', $listPath, '-force') + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
    } catch {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Версия $Version уже создана, захваты её объектов могли остаться. Устраните ошибку Конфигуратора и повторите шаг commit: он снимет захваты без повторного помещения."
        throw "REPOSITORY_TRANSFER_CAPTURE_NOT_RELEASED: версия $Version создана, снятие захватов не подтверждено. $($_.Exception.Message)"
    }
}

function Get-RepositoryTransferCommitComment {
    param([object]$State, [Collections.IDictionary]$Record)
    . Import-ItlTaskRecord
    # A transfer prepared by an earlier workflow has no task and keeps the text it was given.
    $task = ConvertTo-ItlTaskTable $Record['task']
    if ($null -eq $task) { $text = $RepositoryTransferComment }
    else {
        $binding = Get-ItlTaskBinding $State
        if ($null -ne $binding -and $binding['issue'] -and $binding['id'] -cne $task['id']) {
            $task = New-ItlTransferTask -Binding $binding
            $Record['task'] = $task
        }
        $text = Format-ItlTaskDeliveryText -Task $task -Summary $RepositoryTransferComment
    }
    if (-not $text) { throw 'REPOSITORY_TRANSFER_COMMENT_REQUIRED: pass a short description of the changes in -RepositoryTransferComment; the issue number and title are added by the helper.' }
    return $text
}

function Save-RepositoryTransferTaskDelivery {
    # The version already exists, so a failure here never repeats or undoes the commit.
    try {
        . Import-ItlTaskRecord
        $current = Read-DevBranchState -Name $DevBranchName
        Save-ItlTransferDelivery -State $current -Transfer (Get-RepositoryTransferRecord -State $current)
    } catch { Write-Warning "ITL task completion: the created version is not recorded yet. The next step or task-completion records it. $($_.Exception.Message)" }
}

function Invoke-RepositoryTransferCommit {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    if ($RepositoryTransferAsIs -and $record['stage'] -in @('applied', 'smoke-failed', 'smoke-unavailable')) {
        $record['asIs'] = $true
        $record['verificationSummary'] = 'Пользователь поручил поместить уже применённый результат как есть.'
        if ($record['stage'] -eq 'applied') { $record['smoke'] = 'skipped: пользователь поручил поместить как есть' }
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'smoke-skipped'
    }
    Assert-RepositoryTransferStage -Record $record -Allowed @('smoke-passed', 'smoke-skipped', 'smoke-unavailable', 'committing') -Step 'commit'
    Assert-RepositoryTransferReviewedTarget -Record $record
    if ([string]$record['stage'] -eq 'smoke-unavailable' -and $RepositoryTransferDecidedBy -ne 'human') {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'smoke-unavailable') -join "`n")
        throw 'REPOSITORY_TRANSFER_HUMAN_REVIEW_REQUIRED: the smoke scenario was unavailable; commit needs -RepositoryTransferDecidedBy human.'
    }
    $workRoot = Get-RepositoryTransferWorkRoot -State $State
    if ([string]$record['stage'] -ne 'committing') {
        $record['commitComment'] = Get-RepositoryTransferCommitComment -State $State -Record $record
    } else {
        $found = @(Find-RepositoryTransferCommittedVersion -Record $record -WorkRoot $workRoot)
        if ($record['committedVersion']) {
            $found = @($found | Where-Object version -eq $record['committedVersion'])
            if ($found.Count -ne 1) {
                Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
                throw "REPOSITORY_TRANSFER_COMMIT_UNCONFIRMED: verify recorded version $($record['committedVersion']) in the repository history before resuming commit."
            }
        }
        if ($found.Count -gt 1) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
            throw "REPOSITORY_TRANSFER_COMMIT_AMBIGUOUS: versions $(@($found.version) -join ', ') match this transfer. A human chooses the version."
        }
        if ($found.Count -eq 1) { return (Complete-RepositoryTransferCommit -State $State -Record $record -Version $found[0] -WorkRoot $workRoot -Reconcile) }
    }
    $before = Get-RepositoryTransferSourceVersion $record
    $probe = Test-RepositoryTransferAppliedResult -Record $record -ReportPath (Join-Path $workRoot 'commit-probe.txt') -BeforeCommit
    $probe = Sync-RepositoryTransferSource -Record $record -Proof $probe -WorkRoot $workRoot
    if (-not $probe.matches) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
        throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase changed after the application. Report: $($probe.path)"
    }
    if ((Get-RepositoryTransferSourceVersion $record) -ne $before) {
        $record['smoke'] = ''
        Set-RepositoryTransferStage -State $State -Record $record -Stage 'applying'
        Invoke-RepositoryTransferApply -State $State -Existing $record
        $State = Read-DevBranchState -Name $DevBranchName
        $record = ConvertTo-RepositoryTransferHashtable -Value (Get-RepositoryTransferRecord -State $State)
        # A smoke of the connected infobase only covered the configuration before this
        # refresh. A smoke of the branch infobase covered the CF, which did not change.
        if ([string]$record['stage'] -notin @('smoke-passed', 'smoke-skipped')) { return }
    }
    $record.Remove('commitReportedAt')
    Set-RepositoryTransferStage -State $State -Record $record -Stage 'committing'
    Set-RunStage -Stage 'repository-transfer.commit' -Detail 'Committing the reviewed objects to the configuration repository.'
    $listPath = Write-RepositoryTransferCommitList -Record $record -WorkRoot $workRoot
    $log = Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryCommit', '-Objects', $listPath, '-comment', [string]$record['commitComment']) + (Get-RepositoryTransferTarget).extensionArgs)
    if ($log -match 'успешно заверш') {
        # Reading the version back can take hours; an interruption must not lose this answer.
        $record['commitReportedAt'] = (Get-Date).ToString('o')
        Save-RepositoryTransferRecord -State $State -Record $record
    }
    $found = @(Find-RepositoryTransferCommittedVersion -Record $record -WorkRoot $workRoot)
    if ($found.Count -ne 1) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
        throw "REPOSITORY_TRANSFER_COMMIT_UNCONFIRMED: expected one matching version after $(Get-RepositoryTransferSourceVersion $record), found $($found.Count). Repeat commit to reconcile."
    }
    Complete-RepositoryTransferCommit -State $State -Record $record -Version $found[0] -WorkRoot $workRoot
}

function Test-RepositoryTransferCommitReported {
    # 1C reported success for exactly the checked configuration: the version follows
    # the checked one and holds every reviewed object. A root load is never trusted
    # this way, because its repository binding has to be proved by receiving.
    param([Collections.IDictionary]$Record, [object]$Version)
    if (-not $Record['commitReportedAt'] -or $Record['rootRequired'] -or $Record['postCommitUpdatePending'] -or
        [int]$Version.version -ne (Get-RepositoryTransferSourceVersion $Record) + 1) { return $false }
    $touched = @(@($Version.added) + @($Version.changed) + @($Version.deleted))
    return @($Record['objects'] | Where-Object { $_ -notin $touched }).Count -eq 0
}

function Complete-RepositoryTransferCommit {
    param([object]$State, [Collections.IDictionary]$Record, [object]$Version, [string]$WorkRoot, [switch]$Reconcile)
    if (Test-RepositoryTransferCommitReported -Record $Record -Version $Version) {
        $Record['committedVersion'] = [int]$Version.version
        $Record['commitProof'] = 'успех помещения сообщила 1С, состав версии совпал; содержимое с сервера повторно не читалось'
        $Record['applied'] = $null
        Set-RepositoryTransferStage -State $State -Record $Record -Stage 'committed'
        Save-RepositoryTransferTaskDelivery
        Write-RepositoryTransferReport -Title "Перенос в хранилище: создана версия $($Version.version)" -Record $Record
        return
    }
    $check = Invoke-RepositoryTransferCompare -FirstVersion ([int]$Version.version) -ReportPath (Join-Path $WorkRoot 'committed-vs-main.txt')
    if ($Reconcile -and $check.empty) {
        $checkCf = Test-RepositoryTransferAppliedResult -Record $Record -AgainstVersion $Version.version -ReportPath (Join-Path $WorkRoot 'reconciled-vs-cf.txt')
        if (-not $checkCf.matches) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
            throw "REPOSITORY_TRANSFER_COMMIT_INCOMPLETE: version $($Version.version) differs from the reviewed objects. Report: $($checkCf.path)"
        }
    }
    if (-not $check.empty -or $Record['rootRequired']) {
        if ((Split-RepositoryTransferCompare -Report $check -Scope $Record).selected.Count) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
            throw "REPOSITORY_TRANSFER_COMMIT_INCOMPLETE: version $($Version.version) differs from the reviewed objects. Report: $($check.path)"
        }
        # A clean comparison does not prove that the local repository binding
        # can receive changes after a root load. Pin the version before receiving.
        $Record['committedVersion'] = [int]$Version.version
        $Record['postCommitUpdatePending'] = $true
        Save-RepositoryTransferRecord -State $State -Record $Record
        $before = if ($check.empty) { [pscustomobject]@{ matches = $true } } else {
            Test-RepositoryTransferAppliedResult -Record $Record -ReportPath (Join-Path $WorkRoot 'post-commit-before-sync.txt')
        }
        try {
            $after = Sync-RepositoryTransferSource -Record $Record -Proof $before -WorkRoot $WorkRoot -ScopeBase $Version.version
        } catch {
            if ($_.Exception.Message -match 'Объект в хранилище конфигурации не обнаружен|Ошибка обновления конфигурации из хранилища') {
                Set-RunFailureContext -Category 'source-integrity' -RequiredAction "Версия $($Version.version) уже создана. Проверьте обновление подключённой ИБ из хранилища, затем повторите шаг commit для сверки этой версии без повторного помещения."
                throw "REPOSITORY_TRANSFER_COMMIT_INCOMPLETE: версия $($Version.version) создана, получение не подтверждено. $($_.Exception.Message)"
            }
            throw
        }
        if (-not $after.matches) {
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'commit-ambiguous') -join "`n")
            throw "REPOSITORY_TRANSFER_COMMIT_INCOMPLETE: version $($Version.version) exists; the source infobase is not verified. Report: $($after.path)"
        }
    }
    if ($Reconcile) {
        # Releasing with -force receives the same content again and leaves the
        # database configuration to be updated, as after any other receive.
        $Record['committedVersion'] = [int]$Version.version
        $Record['postCommitUpdatePending'] = $true
        Save-RepositoryTransferRecord -State $State -Record $Record
        Unlock-RepositoryTransferCommittedObjects -Record $Record -Version $Version.version -WorkRoot $WorkRoot
    }
    if ($Record['postCommitUpdatePending']) {
        Invoke-RepositoryTransferDesigner -DesignerArgs (@('/UpdateDBCfg') + (Get-RepositoryTransferTarget).extensionArgs) | Out-Null
        $Record.Remove('postCommitUpdatePending')
    }
    $Record['committedVersion'] = [int]$Version.version
    $Record['applied'] = $null
    Set-RepositoryTransferStage -State $State -Record $Record -Stage 'committed'
    Save-RepositoryTransferTaskDelivery
    Write-RepositoryTransferReport -Title "Перенос в хранилище: создана версия $($Version.version)" -Record $Record
}

function Invoke-RepositoryTransferUpdateMaster {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    $isExtension = Test-RepositoryTransferExtensionTarget
    $onlyBases = $isExtension -and [string]$record['stage'] -ceq 'master-updated' -and @(Get-RepositoryTransferUnfinishedBases -Record $record).Count -gt 0
    if (-not $onlyBases) { Assert-RepositoryTransferStage -Record $record -Allowed @('committed') -Step 'update-master' }
    try {
        if ($onlyBases) { }
        elseif ($isExtension) { Update-RepositoryTransferExtensionMaster -State $State }
        else { Sync-Master -SeedPolicy 'EnsureCompatible' -SkipRepositoryUpdate }
    } catch {
        $record['lastError'] = "master update failed after version $($record['committedVersion']): $($_.Exception.Message)"
        $branchState = Read-DevBranchState -Name $DevBranchName
        Save-RepositoryTransferRecord -State $branchState -Record $record
        throw
    }
    $branchState = Read-DevBranchState -Name $DevBranchName
    if (-not $onlyBases) {
        $record['masterCommit'] = Get-RepositoryTransferGitLine rev-parse (Get-MasterBranch)
        $record['lastError'] = ''
        Set-RepositoryTransferStage -State $branchState -Record $record -Stage 'master-updated'
    }
    if ($isExtension) {
        Update-RepositoryTransferOtherBases -State $branchState -Record $record -WorkRoot (Get-RepositoryTransferWorkRoot -State $branchState)
        Set-RepositoryTransferStage -State $branchState -Record $record -Stage 'master-updated'
        if (@(Get-RepositoryTransferUnfinishedBases -Record $record).Count) {
            $record['nextAction'] = "повторите update-master для не обновлённых баз или продолжите: $($record['nextAction'])"
            Save-RepositoryTransferRecord -State $branchState -Record $record
        }
    }
    Write-RepositoryTransferReport -Title "Перенос в хранилище: master обновлён по версии $($record['committedVersion'])" -Record $record
}

function Invoke-RepositoryTransferComplete {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    Assert-RepositoryTransferStage -Record $record -Allowed @('master-updated') -Step 'complete'
    if ($RepositoryTransferMantis -notin @('done', 'partial', 'skipped', 'failed')) { throw 'REPOSITORY_TRANSFER_MANTIS_REQUIRED: pass -RepositoryTransferMantis done, partial, skipped or failed.' }
    Save-RepositoryTransferTaskDelivery
    $record['mantis'] = "$RepositoryTransferMantis$(if ($RepositoryTransferComment) { ": $RepositoryTransferComment" })"
    $record['completedAt'] = (Get-Date).ToString('o')
    if ($RepositoryTransferMantis -eq 'failed') {
        Save-RepositoryTransferRecord -State $State -Record $record
        Write-RepositoryTransferReport -Title "Перенос в хранилище: версия $($record['committedVersion']) создана, запись Mantis не подтверждена" -Record $record
        return
    }
    Set-RepositoryTransferStage -State $State -Record $record -Stage 'completed'
    Write-RepositoryTransferReport -Title "Перенос в хранилище завершён: версия $($record['committedVersion'])" -Record $record
}

function Get-RepositoryTransferDeltaSha256 {
    # The branch's own configuration changes against its recorded base, without line
    # positions. A refresh that only brings other people's work keeps this value.
    param([object]$Scope, [string]$Head, [string]$WorkRoot)
    $export = ([string](Get-RepositoryTransferTarget).exportPath).Replace('\', '/').TrimEnd('/')
    return (Get-ItlOwnPatchSha256 -From ([string]$Scope.baseCommit) -To $Head -PathSpec @($export, ":(exclude)$export/ConfigDumpInfo.xml") -WorkRoot $WorkRoot)
}

function Get-RepositoryTransferCarriedApproval {
    # The reviewer accepted the branch's own changes. The decision stays valid while
    # they and the affected objects are the same, whatever else entered the repository.
    param([object]$Existing, [Collections.IDictionary]$Record)
    $approval = Get-RepositoryTransferValue -Record $Existing -Name 'approval'
    if ($null -eq $approval -or [string](Get-RepositoryTransferValue -Record $Existing -Name 'stage' -Default '') -in @('returned', 'cancelled', 'completed')) { return $null }
    if ([string]$Record['mode'] -eq 'review' -and [string]$approval.decidedBy -ne 'human') { return $null }
    if (-not $approval.deltaSha256 -or [string]$approval.deltaSha256 -cne [string]$Record['deltaSha256']) { return $null }
    # Fewer objects are possible when a predecessor delivered the same content.
    if (([bool]$Record['rootRequired'] -and -not [bool]$approval.rootRequired) -or
        @($Record['objects'] | Where-Object { $_ -notin @($approval.objects) }).Count) { return $null }
    if (-not (Test-RepositoryTransferApplicabilityCarried -Approval $approval -Record $Record)) { return $null }
    return $approval
}

function Get-RepositoryTransferRestoreFiles {
    # Collects the repository version of every object that the applied CF changed.
    param([object]$Record, [object[]]$Changes, [object[]]$Supplemental, [bool]$RootRequired, [int]$Version, [string]$ScratchRoot)
    $target = Get-RepositoryTransferTarget
    $isExtension = $target.kind -ceq 'extension'
    $baseline = Join-Path $ScratchRoot "version.$($target.resultKind)"
    Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryDumpCfg', $baseline, '-v', [string]$Version) + $target.extensionArgs) | Out-Null
    if (-not (Test-Path -LiteralPath $baseline -PathType Leaf)) {
        throw "REPOSITORY_TRANSFER_RELEASE_INCOMPLETE: Designer did not export repository version $Version. Check the repository connection and repeat release."
    }
    $scratch = Join-Path $ScratchRoot 'ib'
    New-RepositoryTransferScratchInfoBase -Path $scratch -LogPath (Join-Path $ScratchRoot 'create.log')
    Invoke-Designer -InfoBasePath $scratch -InfoBaseKind 'file' -User '' -Password '' -DesignerArgs (@('/LoadCfg', $baseline) + $target.extensionArgs) | Out-Null

    # An extension names every applied file in its reviewed content, so its report
    # does not choose what to restore.
    if ($isExtension) {
        $Changes = @()
        if ($RootRequired -and @($Supplemental | ForEach-Object name) -notcontains 'Конфигурация') {
            $Supplemental = @($Supplemental) + @{ name = 'Конфигурация'; files = @(@{ path = 'Configuration.xml' }) }
        }
    }
    $names = [Collections.Generic.List[string]]::new()
    $removed = [Collections.Generic.List[string]]::new()
    # Restoring only the module keeps form elements that XML cannot reproduce.
    $formSections = @($Changes | Where-Object { [string]$_.name -match '(?:^ОбщаяФорма|\.Форма)\.[^.]+$' } | Group-Object name)
    $moduleForms = @($formSections | Where-Object { -not @($_.Group | Where-Object { $_.lines[$_.start] -notmatch '^\t+- Модуль(?: |$)' }).Count } | ForEach-Object Name)
    $marked = @(foreach ($change in $Changes) {
        if ([string]$change.name -eq 'Конфигурация') { continue }
        [pscustomobject]@{ name = [string]$change.name; marker = [regex]::Match([string]$change.lines[$change.start], '^\t+- \^?(-->|<--)').Groups[1].Value }
    })
    $added = @($marked | Where-Object marker -eq '<--' | ForEach-Object name)
    foreach ($item in $marked) {
        if ($item.marker -ne '<--') { $names.Add($item.name) }
        if ($item.marker -eq '-->') { $removed.Add($item.name) }
        # A nested form or layout is listed in the descriptor of its owner.
        $parts = $item.name.Split('.')
        if (-not $item.marker -or $parts.Count -le 2) { continue }
        $owner = $parts[0..($parts.Count - 3)] -join '.'
        if ($owner -notin $added) { $names.Add($owner) }
    }
    if ($RootRequired -and -not $isExtension) {
        $root = [Xml.XmlDocument]::new()
        $root.XmlResolver = $null
        $root.Load((Join-Path ([string]$Record.exportPath) 'Configuration.xml'))
        $names.Add('Конфигурация.' + $root.SelectSingleNode('/*[local-name()="MetaDataObject"]/*[local-name()="Configuration"]/*[local-name()="Properties"]/*[local-name()="Name"]').InnerText)
    }
    $output = Join-Path $ScratchRoot 'restore'
    New-Item -ItemType Directory -Force -Path $output | Out-Null
    $files = [Collections.Generic.List[string]]::new()
    $take = {
        param([string]$From, [string]$Relative, [switch]$Unlisted)
        $source = Join-Path $From $Relative
        $target = Join-Path $output $Relative
        if (-not (Test-Path -LiteralPath $source -PathType Leaf) -or (Test-Path -LiteralPath $target)) { return }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
        [IO.File]::Copy($source, $target)
        if (-not $Unlisted) { $files.Add($target) }
    }
    $list = { param([string]$From) Get-ChildItem -LiteralPath $From -Recurse -File | ForEach-Object { $_.FullName.Substring($From.TrimEnd('\').Length + 1) } }
    if ($names.Count) {
        $dump = Export-RepositoryTransferCandidateFiles -InfoBasePath $scratch -Kind 'file' -OutputPath (Join-Path $ScratchRoot 'version') -Names @($names | Sort-Object -Unique) -Scratch
        if ($dump -ne (Join-Path $ScratchRoot 'version')) {
            throw "REPOSITORY_TRANSFER_RELEASE_INCOMPLETE: repository version $Version does not contain an object of the applied transfer. Compare the infobase with the repository before repeating release."
        }
        $full = ''
        foreach ($relative in @(& $list $dump)) {
            # The support file next to the root was never part of the transfer.
            if ($relative -in @('ConfigDumpInfo.xml', 'Ext\ParentConfigurations.bin')) { continue }
            if ($moduleForms.Count -and $relative -notlike '*\Ext\Form\Module.bsl') {
                $info = ConvertTo-ConfigRepositoryTransferPath -RelativePath $relative.Replace('\', '/')
                if ($null -ne $info -and [string]$info.objectName -in $moduleForms) {
                    if ($info.scope -eq 'full') { & $take $dump $relative -Unlisted }
                    continue
                }
            }
            & $take $dump $relative
            if ([IO.Path]::GetExtension($relative) -ine '.xml' -or -not $removed.Count) { continue }
            $info = ConvertTo-ConfigRepositoryTransferPath -RelativePath $relative.Replace('\', '/')
            if ($null -eq $info -or $info.scope -ne 'full' -or [string]$info.objectName -notin $removed -or
                [IO.File]::ReadAllText((Join-Path $dump $relative)) -notmatch '<(?:Form|Template|Subsystem|Table|Cube|Command)\b') { continue }
            # A removed object returns with its children, which a selective dump omits.
            if (-not $full) {
                $full = Join-Path $ScratchRoot 'full'
                Invoke-Designer -InfoBasePath $scratch -InfoBaseKind 'file' -User '' -Password '' -DesignerArgs @('/DumpConfigToFiles', $full, '-Format', 'Hierarchical') | Out-Null
            }
            $directory = [IO.Path]::ChangeExtension($relative, $null).TrimEnd('.')
            $children = Join-Path $full $directory
            if (Test-Path -LiteralPath $children -PathType Container) {
                foreach ($child in @(& $list $children)) { & $take $full (Join-Path $directory $child) }
            }
        }
    }
    $hidden = @()
    if ($Supplemental.Count) {
        # Designer omitted these objects from its report, so their files are named explicitly.
        $dump = Export-RepositoryTransferCandidateFiles -InfoBasePath $scratch -Kind 'file' -OutputPath (Join-Path $ScratchRoot 'hidden') -Names @($Supplemental | ForEach-Object name | Sort-Object -Unique) -Scratch
        $hidden = @(foreach ($object in $Supplemental) {
            @{ name = $object.name; files = @(foreach ($file in $object.files) {
                $relative = ([string]$file.path).Replace('/', '\')
                & $take $dump $relative
                @{ path = $file.path; sha = (Get-RepositoryTransferFileSha (Join-Path $dump $relative)) }
            }) }
        })
    }
    if ($RootRequired) {
        # A selective dump omits the nested descriptors that a listed owner names.
        $owners = @($files | Where-Object { [IO.Path]::GetExtension($_) -ieq '.xml' })
        for ($level = 1; $owners.Count; $level++) {
            $missing = @(foreach ($owner in $owners) {
                $relative = $owner.Substring($output.Length + 1)
                $info = ConvertTo-ConfigRepositoryTransferPath -RelativePath $relative.Replace('\', '/')
                if ($null -eq $info -or $info.scope -ne 'full') { continue }
                $xml = [Xml.XmlDocument]::new()
                $xml.XmlResolver = $null
                $xml.Load($owner)
                foreach ($child in @($xml.SelectNodes('/*/*/*[local-name()="ChildObjects"]/*[not(*)]'))) {
                    $label = Get-ConfigRepositoryMetadataCollectionLabel -Collection "$($child.LocalName)s"
                    $path = Join-Path ([IO.Path]::ChangeExtension($relative, $null).TrimEnd('.')) "$($child.LocalName)s\$($child.InnerText).xml"
                    if ($label -and -not (Test-Path -LiteralPath (Join-Path $output $path))) { @{ name = "$($info.objectName).$label.$($child.InnerText)"; path = $path } }
                }
            })
            if (-not $missing.Count) { break }
            $dump = Export-RepositoryTransferCandidateFiles -InfoBasePath $scratch -Kind 'file' -OutputPath (Join-Path $ScratchRoot "nested$level") -Names @($missing | ForEach-Object { $_.name }) -Scratch
            foreach ($item in $missing) { & $take $dump $item.path -Unlisted }
            $owners = @($missing | ForEach-Object { Join-Path $output $_.path } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
        }
    }
    return [pscustomobject]@{ root = $output; files = $files.ToArray(); hidden = $hidden }
}

function Invoke-RepositoryTransferRelease {
    # Returns the connected infobase to the repository and keeps the object locks, so
    # the next branch can continue while this one is repaired.
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    $applied = Get-RepositoryTransferValue -Record $record -Name 'applied' -Default $null
    $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default '')
    if ($record['committedVersion'] -or $stage -in @('committing', 'committed', 'master-updated', 'completed')) {
        throw "REPOSITORY_TRANSFER_RELEASE_COMMITTED: the commit has started or finished. Continue with: $(Get-RepositoryTransferNextAction -Stage $stage -Mode ([string]$record['mode']))."
    }
    if ($null -eq $applied -and $stage -notin @('applying', 'releasing')) {
        throw "REPOSITORY_TRANSFER_STAGE: 'release' is not needed at stage '$stage'; the source infobase holds no load of this transfer."
    }
    if ($RepositoryTransferStalled) {
        $idle = ([datetimeoffset]::Now - [datetimeoffset]::Parse([string]$record['updatedAt'])).TotalSeconds
        if ($idle -lt (Get-RepositoryTransferQueueLimits).stalledSeconds) {
            throw 'REPOSITORY_TRANSFER_NOT_STALLED: this transfer has continued since the report. Repeat the original command in your branch.'
        }
    }
    Assert-RepositoryTransferReviewedTarget -Record $record
    $workRoot = Get-RepositoryTransferWorkRoot -State $State
    $scopes = @($record; if ($null -ne $applied) { $applied })
    $split = {
        param([object]$Report)
        $own = [Collections.Generic.List[object]]::new()
        $foreign = [Collections.Generic.List[object]]::new()
        foreach ($change in $Report.changes) {
            $matched = @($scopes | Where-Object { Test-RepositoryTransferObjectInScope -Name $change.name -Scope $_ }).Count -gt 0
            if ($matched) { $own.Add($change) } else { $foreign.Add($change) }
        }
        [pscustomobject]@{ own = $own.ToArray(); foreign = $foreign.ToArray() }
    }
    $interrupted = $stage -in @('applying', 'releasing')
    $version = if ($null -ne $applied -and $stage -ne 'applying') { Get-RepositoryTransferSourceVersion $applied } else { Get-RepositoryTransferSourceVersion $record }
    $probe = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $workRoot 'release-before.txt')
    $changes = & $split $probe
    if ($changes.foreign.Count -and $interrupted) {
        # An interrupted load may already have received a newer version.
        $latest = Get-RepositoryTransferLatestVersion -Hint $version -WorkRoot $workRoot
        if ($latest -ne $version) {
            $newer = Invoke-RepositoryTransferCompare -FirstVersion $latest -ReportPath (Join-Path $workRoot 'release-before-latest.txt')
            $candidate = & $split $newer
            if ($candidate.foreign.Count -lt $changes.foreign.Count) { $version = $latest; $probe = $newer; $changes = $candidate }
        }
    } elseif ($changes.foreign.Count) {
        Set-RunFailureContext -Category 'source-integrity' -RequiredAction ((Format-RepositoryTransferDecisionOptions -Situation 'source-changed') -join "`n")
        throw "REPOSITORY_TRANSFER_FOREIGN_CHANGES: the source infobase holds changes outside this transfer ($(@($changes.foreign | ForEach-Object name | Sort-Object -Unique) -join ', ')); nothing was returned. Report: $($probe.path)"
    }
    $extensionArgs = @((Get-RepositoryTransferTarget).extensionArgs)
    $contentName = $(if (Test-RepositoryTransferExtensionTarget) { 'contentFiles' } else { 'supplementalObjects' })
    $supplemental = @(foreach ($scope in $scopes) { Get-RepositoryTransferValue -Record $scope -Name $contentName -Default @() })
    $rootRequired = @($scopes | Where-Object { [bool](Get-RepositoryTransferValue -Record $_ -Name 'rootRequired' -Default $false) }).Count -gt 0
    Set-RepositoryTransferStage -State $State -Record $record -Stage 'releasing'
    if ($null -eq $applied -and $changes.own.Count -and -not $changes.foreign.Count -and -not (Test-RepositoryTransferExtensionTarget)) {
        # Before /UpdateDBCfg the database configuration still holds the state proved
        # equal to the repository before the load; it does not depend on XML files.
        Set-RunStage -Stage 'repository-transfer.release' -Detail 'Returning the main configuration to the database configuration.'
        Invoke-RepositoryTransferDesigner -DesignerArgs @('/RollbackCfg') | Out-Null
        $probe = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $workRoot 'release-rollback.txt')
        $changes = & $split $probe
    }
    if (-not $probe.empty -or $supplemental.Count) {
        Set-RunStage -Stage 'repository-transfer.release' -Detail "Returning the transferred objects to repository version $version."
        $scratchRoot = Join-Path $workRoot ('r-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
        $hidden = @()
        if ($changes.own.Count -or $supplemental.Count) { try {
            New-Item -ItemType Directory -Path $scratchRoot | Out-Null
            $restore = Get-RepositoryTransferRestoreFiles -Record $record -Changes $changes.own -Supplemental $supplemental -RootRequired $rootRequired -Version $version -ScratchRoot $scratchRoot
            if ($restore.files.Count) {
                Invoke-RepositoryTransferLoad -WorkRoot $workRoot -Record @{ exportPath = $restore.root; loadPaths = $restore.files; rootRequired = $rootRequired; attempt = 'release' }
            }
            $hidden = @(if ($restore.hidden.Count) { Get-RepositoryTransferSupplementalMismatch -Objects $restore.hidden -ReportPath (Join-Path $workRoot 'release-hidden.txt') })
        } finally { Remove-RepositoryTransferMaterialScratch -Root $workRoot -Path $scratchRoot } }
        $after = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $workRoot 'release-after.txt')
        if (-not $after.empty -and -not (& $split $after).own.Count) {
            # The partial load also touched unlocked objects; the repository owns them.
            Invoke-RepositoryTransferDesigner -Repository -DesignerArgs (@('/ConfigurationRepositoryUpdateCfg', '-force') + $extensionArgs) | Out-Null
            $version = Get-RepositoryTransferLatestVersion -Hint $version -WorkRoot $workRoot
            $after = Invoke-RepositoryTransferCompare -FirstVersion $version -ReportPath (Join-Path $workRoot 'release-after.txt')
        }
        if (-not $after.empty -or $hidden.Count) {
            $names = @(@($after.changes | ForEach-Object name) + @($hidden | ForEach-Object name) | Sort-Object -Unique)
            $record['lastError'] = "подключённая ИБ не вернулась к версии хранилища ${version}: $($names -join ', ')"
            Save-RepositoryTransferRecord -State $State -Record $record
            Set-RunFailureContext -Category 'source-integrity' -RequiredAction 'Сравните подключённую ИБ с указанной версией хранилища, устраните расхождение и повторите release. До этого очередь помещения стоит.'
            throw "REPOSITORY_TRANSFER_RELEASE_INCOMPLETE: $($record['lastError']). Report: $($after.path)"
        }
    }
    Set-RunStage -Stage 'repository-transfer.update-db' -Detail 'Updating the database configuration of the source infobase.'
    Invoke-RepositoryTransferDesigner -DesignerArgs (@('/UpdateDBCfg') + $extensionArgs) | Out-Null
    $reason = if ($RepositoryTransferComment) { $RepositoryTransferComment } elseif ($RepositoryTransferStalled) { 'перенос не продолжался' } else { [string](Get-RepositoryTransferValue -Record $record -Name 'smoke' -Default ([string](Get-RepositoryTransferValue -Record $record -Name 'lastError' -Default ''))) }
    $record['applied'] = $null
    $record['lastError'] = $reason
    $record['releasedAt'] = (Get-Date).ToString('o')
    Set-RepositoryTransferStage -State $State -Record $record -Stage 'deferred'
    Remove-RepositoryTransferReviewBaseline -WorkRoot $workRoot -Record $record
    Write-RepositoryTransferReport -Title "Перенос в хранилище отложен: подключённая ИБ возвращена к версии $version" -Record $record
}

function Invoke-RepositoryTransferCancel {
    param([object]$State, [object]$Existing)
    $record = ConvertTo-RepositoryTransferHashtable -Value $Existing
    $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default '')
    if ($record['committedVersion'] -or $stage -in @('committed', 'master-updated', 'completed')) {
        throw "REPOSITORY_TRANSFER_ALREADY_COMMITTED: version $($record['committedVersion']) exists; continue with: $(Get-RepositoryTransferNextAction -Stage $stage -Mode ([string]$record['mode']))."
    }
    $done = @()
    if ($null -ne (Get-RepositoryTransferValue -Record $record -Name 'applied' -Default $null) -or $stage -in @('applying', 'applied', 'smoke-passed', 'smoke-failed', 'smoke-unavailable', 'committing')) {
        $done += 'CF применён к подключённой ИБ и не помещён; cancel его не откатывает, вернуть ИБ к версии хранилища может release'
    }
    if ($stage -eq 'committing') { $done += 'помещение могло начаться: сверьте историю хранилища перед ручным продолжением' }
    $record['cancelled'] = "$((Get-Date).ToString('o'))$(if ($RepositoryTransferComment) { ": $RepositoryTransferComment" })"
    $record['lastError'] = ($done + 'захваты объектов сохранены') -join '; '
    Set-RepositoryTransferStage -State $State -Record $record -Stage 'cancelled'
    Remove-RepositoryTransferReviewBaseline -WorkRoot (Get-RepositoryTransferWorkRoot -State $State) -Record $record
    Write-RepositoryTransferReport -Title 'Перенос в хранилище отменён' -Record $record
}

function Get-RepositoryTransferVerificationText {
    param([string]$Status)
    switch ($Status) {
        'passed' { return 'Проверки пройдены.' }
        'stale' { return 'Результаты проверок устарели.' }
        'partial' { return 'Проверки выполнены частично.' }
        'failed' { return 'Проверки завершились с ошибкой.' }
        'missing' { return 'Результат проверок отсутствует.' }
        'skipped' { return 'Проверки пропущены.' }
        default { return 'Статус проверок не установлен.' }
    }
}

function Format-RepositoryTransferVerification {
    param([object]$Verification)
    $text = Get-RepositoryTransferVerificationText -Status $Verification.effectiveStatus
    $remaining = @($Verification.acceptanceRemaining | Where-Object { $_ })
    if ($remaining.Count -gt 0) { $text += " Открытые критерии — $($remaining -join ', ')." }
    return $text
}

function Invoke-RepositoryTransfer {
    $state = Assert-RepositoryTransferBranch
    $existing = Get-RepositoryTransferRecord -State $state
    switch ($RepositoryTransferStep) {
        'status' {
            . Import-ItlTaskRecord
            Write-RepositoryTransferReport -Title 'Перенос в хранилище: статус' -Record $existing -Queue -Question (Get-ItlTaskQuestionForDelivery -State $state -Transfer $existing)
            return
        }
        'checks' {
            $verification = Get-VerificationState -State $state
            $lines = [System.Collections.Generic.List[string]]::new()
            $lines.Add("Проверки ветки: $(Format-RepositoryTransferVerification $verification)")
            $acceptedSha = ''
            $outcome = if ($RepositoryTransferAsIs) {
                $lines.Add('Перенос продолжится без проверок ветки и дымовой проверки по вашему решению.')
                'as-is'
            } elseif ($verification.isFreshPassed) {
                'ready'
            } elseif ($verification.verificationModel -eq 'change' -and $verification.changeFreshPassed) {
                $change = Read-VerificationChange
                if ($change.status -eq 'accepted') { $acceptedSha = [string]$change.acceptedArtifact.sha256 }
                $lines.Add('Проверка отдельного изменения принята. Покрытие всего состава переноса уточняется.')
                'scope-assessment'
            } else {
                $lines.Add('')
                foreach ($option in (Format-RepositoryTransferDecisionOptions -Situation 'checks')) { $lines.Add("- $option") }
                $lines.Add('Запустить проверки перед переносом или поместить изменения как есть, без проверок ветки и дымовой проверки?')
                'decision-required'
            }
            $detail = "verificationStatus=$($verification.effectiveStatus)$(if ($acceptedSha) { "; acceptedSha256=$acceptedSha" })"
            if ($verification.reason) {
                $detail += "; $($verification.reason)"
                Write-Host "ITL repository transfer verification: $($verification.reason)"
            }
            Set-RunStage -Stage "repository-transfer.checks.$outcome" -Detail $detail
            Write-AndSetRunUserReport -Lines $lines
            return
        }
        'prepare' { Invoke-RepositoryTransferPrepare -State $state -Existing $existing; return }
        'approve' { Invoke-RepositoryTransferDecision -State $state -Existing $existing -Approve $true; return }
        'reject' { Invoke-RepositoryTransferDecision -State $state -Existing $existing -Approve $false; return }
    }
    if ($null -eq $existing) { throw "REPOSITORY_TRANSFER_NOT_STARTED: run the transfer command first (prepare)." }
    switch ($RepositoryTransferStep) {
        'apply' { Invoke-RepositoryTransferApply -State $state -Existing $existing }
        'smoke' { Invoke-RepositoryTransferSmoke -State $state -Existing $existing }
        'commit' { Invoke-RepositoryTransferCommit -State $state -Existing $existing }
        'update-master' { Invoke-RepositoryTransferUpdateMaster -State $state -Existing $existing }
        'complete' { Invoke-RepositoryTransferComplete -State $state -Existing $existing }
        'cancel' { Invoke-RepositoryTransferCancel -State $state -Existing $existing }
        'release' { Invoke-RepositoryTransferRelease -State $state -Existing $existing }
        default { throw 'REPOSITORY_TRANSFER_STEP_REQUIRED: pass -RepositoryTransferStep status, prepare, approve, reject, apply, smoke, commit, update-master, complete, release or cancel.' }
    }
}
