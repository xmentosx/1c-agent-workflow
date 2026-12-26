# Several components of one project branch. Every route keeps its existing owner:
# the branch infobase, an auxiliary contour or the declared build commands. This
# module selects components, runs those owners one by one as separate helper
# processes with their own locks, and derives every status from their evidence.

function Get-ItlComponentIdList {
    param([string]$ComponentId)
    return @(@($ComponentId -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
}

function Test-ItlComponentOwnsPath {
    param([Parameter(Mandatory)][object]$Component, [string]$ProjectPath)
    if (-not $ProjectPath) { return $false }
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($script:ProjectRoot, $ProjectPath)).TrimEnd('\', '/')
    foreach ($root in @(Get-ItlComponentAbsolutePaths -Component $Component)) {
        $root = $root.TrimEnd('\', '/')
        if ($full -ieq $root -or $full.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-ItlProjectPathPrefixes {
    # Git-style prefixes with a trailing slash; a path outside the project has none.
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Paths)
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($path in @($Paths | Where-Object { $_ })) {
        $full = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, $path)).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if ($full.StartsWith($projectRoot, [StringComparison]::OrdinalIgnoreCase)) { $full.Substring($projectRoot.Length).Replace('\', '/') }
    }
}

function Get-ItlBranchStateOrNull {
    try { return (Read-DevBranchState -Name $DevBranchName) } catch { return $null }
}

function Get-ItlBranchContourPath {
    # An extension branch loads its extension instead of the main configuration.
    param([AllowNull()][object]$State)
    if ($null -ne $State -and (Get-DevBranchKind -State $State) -eq 'extension') { return (Get-DevBranchExtensionExportPath -State $State) }
    return (Get-ExportPath)
}

function Get-ItlComponentContour {
    param([Parameter(Mandatory)][object]$Component, [AllowNull()][object]$State)

    $id = [string]$Component.componentId
    $contours = @(Get-AuxiliaryContourDefinitions)
    if ($Component.contour) {
        $found = @($contours | Where-Object { $_.name -ceq $Component.contour })
        if ($found.Count -ne 1) { throw "ITL_COMPONENT_CONTOUR_NOT_FOUND: component '$id' names auxiliary contour '$($Component.contour)', which is not configured. Create it with configure-auxiliary-contour or correct the contour field." }
    } else {
        $found = @($contours | Where-Object {
            (Test-ItlComponentOwnsPath -Component $Component -ProjectPath $_.configurationPath) -or
            @($_.extensions | Where-Object { Test-ItlComponentOwnsPath -Component $Component -ProjectPath $_.path }).Count -gt 0
        })
        if ($found.Count -eq 0) { return $null }
        if ($found.Count -gt 1) {
            throw "ITL_COMPONENT_CONTOUR_AMBIGUOUS: component '$id' is loaded by several auxiliary contours: $(@($found.name) -join ', '). Set its contour field to the one that proves the component."
        }
    }
    $contour = $found[0]
    $connection = Get-AuxiliaryContourConnection -Contour $contour
    if ($Component.infoBasePath -and $Component.kind -like 'onec-*' -and $Component.infoBasePath.Replace('/', '\').TrimEnd('\') -ine $connection.path.Replace('/', '\').TrimEnd('\')) {
        throw "ITL_COMPONENT_INFOBASE_MISMATCH: component '$id' declares infobase '$($Component.infoBasePath)', but contour '$($contour.name)' uses '$($connection.path)'. Correct one of them; nothing was loaded."
    }
    # A full configuration load replaces the target, so two configurations never share a base.
    $sharers = @()
    if ($null -ne $State -and [string](Get-StateValue -State $State -Name 'devBranchInfoBasePath' -Default '') -ieq $connection.path) { $sharers += 'the branch infobase' }
    foreach ($other in $contours) {
        if ($other.name -ceq $contour.name -or $other.configurationPath -ieq $contour.configurationPath) { continue }
        # Another contour may lack its connection settings; that is reported by its own component.
        $otherIdentity = $(try { (Get-AuxiliaryContourConnection -Contour $other).identityHash } catch { '' })
        if ($otherIdentity -ceq $connection.identityHash) { $sharers += "contour '$($other.name)'" }
    }
    if ($sharers.Count -gt 0) {
        throw "ITL_COMPONENT_INFOBASE_SHARED: contour '$($contour.name)' of component '$id' uses the same infobase as $($sharers -join ' and '), which holds another configuration. Configure a separate infobase for the contour; nothing was loaded."
    }
    return $contour
}

function Get-ItlComponentRoutes {
    param([Parameter(Mandatory)][object]$Component, [AllowNull()][object]$State)

    $routes = @()
    if (Test-ItlComponentHasBuildRoute -Component $Component) { $routes += [pscustomobject]@{ kind = 'build'; contour = $null } }
    # An external file is opened in the base of every configuration it serves.
    if (Test-ItlExternalFileKind -Kind $Component.kind) { return @($routes) }
    if ($Component.contour -ceq '@branch' -or (-not $Component.contour -and $Component.kind -like 'onec-*' -and
        (Test-ItlComponentOwnsPath -Component $Component -ProjectPath (Get-ItlBranchContourPath -State $State)))) {
        $routes += [pscustomobject]@{ kind = 'branch'; contour = $null }
    } elseif ($Component.contour -or $Component.kind -like 'onec-*') {
        $contour = Get-ItlComponentContour -Component $Component -State $State
        if ($null -ne $contour) { $routes += [pscustomobject]@{ kind = 'contour'; contour = $contour } }
    }
    return @($routes)
}

function Get-ItlComponentRouteHint {
    param([Parameter(Mandatory)][object]$Component)
    if ($Component.kind -like 'onec-*') {
        return "Component '$($Component.componentId)' is not loaded by the branch infobase or an auxiliary contour. Configure a contour for its source path with configure-auxiliary-contour."
    }
    return "Component '$($Component.componentId)' declares no build, test or package commands. Add them in .agent-1c/project.json or check it with its own tools."
}

function Get-ItlComponentChangeBase {
    # The base of the current branch. Without one nothing proves that a component is unchanged.
    $result = [pscustomobject]@{ commit = ''; basis = 'all-without-branch-base' }
    if (-not (Test-GitHasAnyCommit)) { return $result }
    $workplaceBase = Get-ItlBaseWorkplaceBaseline
    if ($workplaceBase) { return [pscustomobject]@{ commit = $workplaceBase; basis = 'changes-since-base-connected' } }
    $master = Get-MasterBranch
    if ((Get-CurrentBranch) -ceq $master -or -not (Test-GitBranchExists -Branch $master)) { return $result }
    $base = Invoke-ItlNativeProcessCapture -FilePath 'git.exe' -Arguments @('-C', $script:ProjectRoot, 'merge-base', 'HEAD', "refs/heads/$master") -WorkingDirectory $script:ProjectRoot
    if ($base.exitCode -ne 0 -or -not $base.stdout.Trim()) { return $result }
    return [pscustomobject]@{ commit = $base.stdout.Trim(); basis = 'changes-since-master' }
}

function Get-ItlComponentDeclarationsAt {
    param([string]$Commit)
    $declarations = @{}
    $relative = '.agent-1c/project.json'
    if (@(Get-GitPathListAt -Root $script:ProjectRoot -Arguments @('ls-tree', '-z', '--name-only', $Commit, '--', $relative)).Count -eq 0) { return $declarations }
    $text = (Invoke-ItlNativeProcessCapture -FilePath 'git.exe' -Arguments @('-C', $script:ProjectRoot, 'show', "${Commit}:$relative") -WorkingDirectory $script:ProjectRoot).stdout.TrimStart([char]0xFEFF)
    foreach ($component in @(Get-ConfigValueFromObject -Object ($text | ConvertFrom-Json) -Path 'components' -Default @())) {
        $declarations[(ConvertTo-ItlProjectComponent -Component $component).componentId] = ($component | ConvertTo-Json -Depth 32 -Compress)
    }
    return $declarations
}

function Get-ItlComponentSelection {
    param([string]$ComponentId = '')

    $components = @(Get-ItlProjectComponents)
    $requested = @(Get-ItlComponentIdList -ComponentId $ComponentId)
    foreach ($id in $requested) { Resolve-ItlProjectComponent -ComponentId $id | Out-Null }
    $base = Get-ItlComponentChangeBase
    $reasons = @{}
    foreach ($component in $components) { $reasons[$component.componentId] = @() }
    $unowned = @()
    if ($base.commit) {
        $changed = @(Get-GitPathListAt -Root $script:ProjectRoot -CheckFileScan -Arguments @('diff', '--name-only', '-z', '--no-renames', $base.commit, '--')) +
            @(Get-GitPathListAt -Root $script:ProjectRoot -CheckFileScan -Arguments @('ls-files', '-z', '--others', '--exclude-standard'))
        $scopes = @(foreach ($component in $components) {
            $tests = [string]$component.testsPath
            if (-not $tests -and (Test-ItlComponentOwnsPath -Component $component -ProjectPath (Get-ExportPath))) { $tests = Get-VanessaFeaturesPath }
            [pscustomobject]@{ id = $component.componentId; prefixes = @(Get-ItlProjectPathPrefixes -Paths (@($component.paths) + @($tests))) }
        })
        $ignored = $(if (Test-ItlWorkplaceIgnoresConfigurationSource) { @(Get-ItlProjectPathPrefixes -Paths @(Get-ExportPath))[0] } else { '' })
        # A separate repository inside the project folder is compared by its own commit below.
        $external = @(Get-ItlProjectPathPrefixes -Paths @($components | Where-Object { $_.sourceProvider -eq 'git' -and $_.repositoryPath } | ForEach-Object { $_.repositoryPath }))
        foreach ($path in @([Collections.Generic.HashSet[string]]::new([string[]]$changed))) {
            # 1C rewrites this index while loading; source fingerprints ignore it too.
            if ([IO.Path]::GetFileName($path) -ieq 'ConfigDumpInfo.xml') { continue }
            if ($ignored -and $path.StartsWith($ignored, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $candidate = $path.TrimEnd('/') + '/'
            $owned = $false
            foreach ($scope in $scopes) {
                foreach ($prefix in $scope.prefixes) {
                    if (-not $candidate.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
                    $owned = $true
                    if ($reasons[$scope.id] -notcontains 'source') { $reasons[$scope.id] += 'source' }
                    break
                }
            }
            foreach ($prefix in $external) { if ($candidate.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { $owned = $true } }
            if (-not $owned -and $path -notmatch '^(?:\.agent-1c|openspec)/' -and $path -notmatch '\.md$') { $unowned += $path }
        }
        $declared = Get-ItlComponentDeclarationsAt -Commit $base.commit
        foreach ($raw in @(Get-ConfigValue -Path 'components' -Default @())) {
            $component = ConvertTo-ItlProjectComponent -Component $raw
            $id = $component.componentId
            # Nothing is loaded for this declaration; its tests and extension are compared as files.
            if ($component.sourceMode -ceq 'base-only' -or ($ignored -and (Test-ItlComponentOwnsPath -Component $component -ProjectPath (Get-ExportPath)))) { continue }
            if (-not $declared.ContainsKey($id)) { $reasons[$id] += 'added' }
            elseif ($declared[$id] -cne ($raw | ConvertTo-Json -Depth 32 -Compress)) { $reasons[$id] += 'declaration' }
        }
        foreach ($component in @($components | Where-Object { $_.sourceProvider -eq 'git' })) {
            $plan = Get-ItlComponentDeliveryPlan -ComponentId $component.componentId
            if ($plan.repositoryOwner -eq 'external' -and ($plan.sourceIdentityStatus -in @('modified', 'path-not-in-commit') -or $plan.pinStatus -in @('mismatch', 'unpinned', 'invalid'))) {
                $reasons[$component.componentId] += 'external-source'
            }
        }
    } else {
        foreach ($component in $components) { $reasons[$component.componentId] += 'no-branch-base' }
    }

    # Dependencies are followed to the end: a chain through a library still reaches the integration check.
    $affectedBy = @{}
    foreach ($component in $components) {
        $seen = @{}
        $queue = [Collections.Generic.Queue[string]]::new()
        foreach ($dependency in $component.dependencies) { $queue.Enqueue($dependency) }
        while ($queue.Count -gt 0) {
            $id = $queue.Dequeue()
            if ($seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            foreach ($dependency in (Resolve-ItlProjectComponent -ComponentId $id).dependencies) { $queue.Enqueue($dependency) }
        }
        $affectedBy[$component.componentId] = @($components | Where-Object { $seen.ContainsKey($_.componentId) -and $reasons[$_.componentId].Count -gt 0 } | ForEach-Object { $_.componentId })
        if ($component.kind -eq 'integration' -and $affectedBy[$component.componentId].Count -gt 0) { $reasons[$component.componentId] += 'integration' }
    }

    $entries = @(foreach ($component in $components) {
        $id = [string]$component.componentId
        [pscustomobject][ordered]@{
            component = $component
            changed = ($reasons[$id].Count -gt 0)
            reasons = @($reasons[$id] | Select-Object -Unique)
            selected = $(if ($requested.Count -gt 0) { $requested -ccontains $id } else { $reasons[$id].Count -gt 0 })
            # Information for the agent: an ordinary dependent is checked only by an explicit choice.
            affectedBy = @($affectedBy[$id])
        }
    })
    # Producers first, 1C consumers next, files opened in their loaded bases, integration last.
    $rank = { if ($_.component.kind -eq 'integration') { 3 } elseif (Test-ItlExternalFileKind -Kind $_.component.kind) { 2 } elseif ($_.component.kind -like 'onec-*') { 1 } else { 0 } }
    [pscustomobject][ordered]@{
        baseCommit = $base.commit
        basis = $(if ($requested.Count -gt 0) { 'requested' } else { $base.basis })
        entries = @($entries | Sort-Object -Property @{ Expression = $rank }, @{ Expression = { [Array]::IndexOf(@($components.componentId), $_.component.componentId) } })
        unownedChanges = @($unowned)
    }
}

function Get-ItlComponentRouteEvidence {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][object]$Route, [AllowNull()][object]$State)

    switch ([string]$Route.kind) {
        'build' {
            $evidence = Get-ItlComponentBuildEvidence -Component $Component
            if ($null -eq $evidence) { return [pscustomobject]@{ status = 'not-run'; reason = 'The declared commands were not run.' } }
            if (-not $evidence.fresh) { return [pscustomobject]@{ status = 'stale'; reason = 'Source or artifacts changed after the last run.' } }
            $reason = [string](Get-StateValue -State $evidence -Name 'error' -Default '')
            if (-not $reason -and $evidence.testStatus -eq 'not-declared') { $reason = 'No test commands are declared.' }
            if ($evidence.status -in @('passed', 'partial')) {
                $gap = Get-ItlEmbeddingGap -Component $Component -Evidence $evidence
                if ($gap) { return [pscustomobject]@{ status = 'partial'; reason = (@($reason, $gap | Where-Object { $_ }) -join ' ') } }
            }
            return [pscustomobject]@{ status = [string]$evidence.status; reason = $reason }
        }
        'contour' {
            $verification = Get-AuxiliaryContourVerification -Contour $Route.contour
            return [pscustomobject]@{ status = $verification.status; reason = $verification.reason }
        }
        'branch' {
            if ($null -eq $State) { return [pscustomobject]@{ status = 'not-run'; reason = 'No development branch owns an infobase here.' } }
            $verification = Get-VerificationState -State $State
            if ($verification.isFreshPassed) { return [pscustomobject]@{ status = 'passed'; reason = '' } }
            if ($verification.changeFreshPassed) { return [pscustomobject]@{ status = 'partial'; reason = "The current change passed; acceptance remains: $(@($verification.acceptanceRemaining) -join ', ')" } }
            $status = $(if ($verification.effectiveStatus -in @('failed', 'partial', 'stale')) { [string]$verification.effectiveStatus } else { 'not-run' })
            return [pscustomobject]@{ status = $status; reason = [string]$verification.reason }
        }
    }
}

function Join-ItlComponentStatus {
    # The worst route decides, so a passed build never hides an unchecked 1C part.
    param([string[]]$Status)
    foreach ($candidate in @('failed', 'not-run', 'stale', 'partial', 'unverified')) { if ($Status -contains $candidate) { return $candidate } }
    return $(if (@($Status).Count -gt 0) { 'passed' } else { 'unverified' })
}

function Get-ItlComponentEvidence {
    param([Parameter(Mandatory)][object]$Component, [AllowNull()][object]$State)

    try {
        $routes = @(Get-ItlComponentRoutes -Component $Component -State $State)
        if ($routes.Count -eq 0) { return [pscustomobject]@{ status = 'unverified'; routes = @(); reason = (Get-ItlComponentRouteHint -Component $Component) } }
        $evidence = @(foreach ($route in $routes) { Get-ItlComponentRouteEvidence -Component $Component -Route $route -State $State }) + @(Get-ItlEdtGap -Component $Component | Where-Object { $_ })
        return [pscustomobject]@{ status = (Join-ItlComponentStatus -Status @($evidence.status)); routes = $routes; reason = (@($evidence.reason | Where-Object { $_ }) -join '; ') }
    } catch {
        # One unusable component must not hide the state of the others.
        return [pscustomobject]@{ status = 'unverified'; routes = @(); reason = $_.Exception.Message }
    }
}

function Get-ItlComponentStatusReport {
    param([string]$ComponentId = '')

    $selection = Get-ItlComponentSelection -ComponentId $ComponentId
    $state = Get-ItlBranchStateOrNull
    [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-component-status'
        basis = $selection.basis
        baseCommit = $selection.baseCommit
        components = @(foreach ($entry in $selection.entries) {
            $evidence = Get-ItlComponentEvidence -Component $entry.component -State $state
            $item = [ordered]@{
                componentId = [string]$entry.component.componentId
                kind = [string]$entry.component.kind
                changed = $entry.changed
                reasons = @($entry.reasons)
                affectedBy = @($entry.affectedBy)
                routes = @($evidence.routes | ForEach-Object { $(if ($_.kind -eq 'contour') { "contour:$($_.contour.name)" } else { $_.kind }) })
                testsPath = [string]$entry.component.testsPath
                artifactsPath = [string]$entry.component.artifactsPath
                checkStatus = $evidence.status
                reason = $evidence.reason
            }
            $embedding = Get-ItlEmbeddingState -Component $entry.component
            if ($null -ne $embedding) { $item['embedding'] = $embedding }
            $edt = Get-ItlEdtState -Component $entry.component
            if ($null -ne $edt) { $item['edt'] = $edt }
            [pscustomobject]$item
        })
        unownedChanges = @($selection.unownedChanges | Select-Object -First 20)
        unownedChangeCount = @($selection.unownedChanges).Count
    }
}

function Invoke-ItlComponentHelper {
    # A separate helper process keeps the lifecycle lock, execution guard and run
    # state of each route with its owner. One failure cannot stop the next component.
    param([Parameter(Mandatory)][string]$HelperAction, [string[]]$Arguments = @(), [Parameter(Mandatory)][hashtable]$Completed)

    # Components may share an infobase; its owner runs once per command.
    $key = (@($HelperAction) + $Arguments) -join "`0"
    if ($Completed.ContainsKey($key)) { return $Completed[$key] }
    $directory = Join-Path $script:ProjectRoot ".agent-1c\runs\components\$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $statusPath = Join-Path $directory 'status.json'
    $helperArguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $script:Agent1cScriptRoot 'agent-1c.ps1'),
        '-Action', $HelperAction, '-ProjectRoot', $script:ProjectRoot, '-RunStatusPath', $statusPath, '-ComponentRouteOnly')
    if ($DevBranchName) { $helperArguments += @('-DevBranchName', $DevBranchName) }
    if ($AgentTarget) { $helperArguments += @('-AgentTarget', [string]$AgentTarget) }
    $run = Invoke-WithRunStatusHeartbeat {
        Invoke-ItlNativeProcessCapture -FilePath 'powershell.exe' -Arguments ($helperArguments + $Arguments) -OnStdoutLine { param($line) Write-Host $line }
    }
    $status = $(if (Test-Path -LiteralPath $statusPath -PathType Leaf) { Read-Utf8Text -Path $statusPath | ConvertFrom-Json } else { $null })
    $succeeded = ($run.exitCode -eq 0 -and [string](Get-StateValue -State $status -Name 'status' -Default '') -eq 'succeeded')
    $message = [string](Get-StateValue -State $status -Name 'errorMessage' -Default '')
    if (-not $succeeded -and -not $message) { $message = ("$HelperAction exited with code $($run.exitCode). " + $run.stderr).Trim() }
    $Completed[$key] = [pscustomobject]@{
        succeeded = $succeeded
        error = $(if ($succeeded) { '' } else { $message })
        requiredAction = [string](Get-StateValue -State $status -Name 'requiredAction' -Default '')
        userReport = [string](Get-StateValue -State $status -Name 'userReport' -Default '')
        resultPath = [string](Get-StateValue -State $status -Name 'resultPath' -Default '')
        manifestPath = [string](Get-StateValue -State $status -Name 'resultManifestPath' -Default '')
        statusPath = $statusPath
    }
    return $Completed[$key]
}

function Get-ItlComponentVerificationArguments {
    $arguments = @()
    if ($ResultPurpose -and $ResultPurpose -ne 'development') { $arguments += @('-ResultPurpose', $ResultPurpose) }
    return $arguments
}

function Write-ItlComponentUserReport {
    param([string]$Title, [object]$Report, [string[]]$Details = @())

    $labels = @{ passed = 'проверено'; failed = 'ошибка'; partial = 'проверено частично'; unverified = 'не проверено'; 'not-run' = 'не проверено'; stale = 'проверка устарела'; unchanged = 'не менялся, проверка не запускалась'; 'not-selected' = 'изменён, но не выбран'; current = 'уже актуален'; updated = 'загружен'; skipped = 'не требуется'; exported = 'выгружен'; 'not-included' = 'не включён' }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("## $Title")
    foreach ($component in $Report.components) {
        $text = $(if ($labels.ContainsKey([string]$component.status)) { $labels[[string]$component.status] } else { [string]$component.status })
        $reason = [string](Get-StateValue -State $component -Name 'reason' -Default '')
        if ($reason) { $text += ': ' + $(if ($reason.Length -gt 400) { $reason.Substring(0, 397) + '…' } else { $reason }) }
        Add-RunUserReportLine -Lines $lines -Label $component.componentId -Value $text
    }
    $unowned = [int](Get-StateValue -State $Report -Name 'unownedChangeCount' -Default 0)
    if ($unowned -gt 0) { Add-RunUserReportLine -Lines $lines -Label 'Изменения вне компонентов' -Value "$unowned; первые: $(@($Report.unownedChanges | Select-Object -First 5) -join ', '). Их проверка не заявлена" }
    foreach ($detail in @($Details | Where-Object { $_ })) { $lines.Add(''); $lines.Add($detail) }
    Write-AndSetRunUserReport -Lines $lines
}

function Update-ItlComponents {
    param([string]$ComponentId = '')

    $selection = Get-ItlComponentSelection -ComponentId $ComponentId
    $state = Get-ItlBranchStateOrNull
    $completed = @{}
    $results = @(foreach ($entry in $selection.entries) {
        $component = $entry.component
        $result = [ordered]@{ componentId = [string]$component.componentId; status = 'skipped'; reason = '' }
        try {
            $routes = @(Get-ItlComponentRoutes -Component $component -State $state | Where-Object { $_.kind -ne 'build' })
            foreach ($route in $routes) {
                # A base that was never loaded stays absent until its component changes or is requested.
                $loadedAndStale = $false
                if ($route.kind -eq 'contour') {
                    $contourState = Read-AuxiliaryContourState -Contour $route.contour
                    $recorded = [string](Get-StateValue -State $contourState -Name 'sourceFingerprint' -Default '')
                    $loadedAndStale = $recorded -and $recorded -cne (Get-AuxiliaryContourFingerprint -Contour $route.contour).combined
                } elseif ($null -ne $state) {
                    $kind = $(if ((Get-DevBranchKind -State $state) -eq 'extension') { 'extension' } else { 'configuration' })
                    $recorded = [string](Get-StateValue -State $state -Name (Get-DesignerFingerprintFieldName -ContentKind $kind) -Default '')
                    $loadedAndStale = $recorded -cne (Get-ConfigSourceFingerprint -ExportPath (Get-ItlBranchContourPath -State $state)).fingerprint
                }
                if (-not $entry.selected -and -not ($loadedAndStale -and -not $ComponentId)) { continue }
                Set-RunStage -Stage 'components.update' -Detail "Loading component '$($component.componentId)'."
                $child = $(if ($route.kind -eq 'contour') { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'update-auxiliary-contour' -Arguments @('-AuxiliaryContourName', $route.contour.name) } else { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'update-dev-branch-base' })
                if (-not $child.succeeded) { throw $child.error }
                $result.status = 'updated'
            }
            if ($routes.Count -eq 0 -and $entry.selected -and $component.kind -like 'onec-*') { $result.status = 'unverified'; $result.reason = Get-ItlComponentRouteHint -Component $component }
        } catch { $result.status = 'failed'; $result.reason = $_.Exception.Message }
        [pscustomobject]$result
    })
    $report = [pscustomobject][ordered]@{ schemaVersion = 1; kind = 'itl-component-update'; basis = $selection.basis; components = $results }
    Write-ItlComponentUserReport -Title 'Загрузка компонентов 1С' -Report $report
    $failed = @($results | Where-Object { $_.status -eq 'failed' })
    if ($failed.Count -gt 0) { throw "ITL_COMPONENT_UPDATE_FAILED: $(@($failed | ForEach-Object { "$($_.componentId): $($_.reason)" }) -join ' | ') Other components kept their results. Remove the cause and repeat component-update." }
    return $report
}

function Invoke-ItlComponentChecks {
    param([string]$ComponentId = '')

    $selection = Get-ItlComponentSelection -ComponentId $ComponentId
    $state = Get-ItlBranchStateOrNull
    $completed = @{}
    $details = @()
    $broken = @{}
    $results = @(foreach ($id in @($selection.entries | ForEach-Object { [string]$_.component.componentId })) {
        # A build may generate files of a later component, such as an embedded page.
        $entry = @($selection.entries | Where-Object { $_.component.componentId -ceq $id })[0]
        $component = $entry.component
        $result = [ordered]@{ componentId = $id; kind = [string]$component.kind; selected = $entry.selected; reasons = @($entry.reasons); affectedBy = @($entry.affectedBy); routes = @(); reused = $false; status = 'unchanged'; reason = '' }
        if (-not $entry.selected) {
            # Neither state claims a check; a changed component keeps the whole result partial.
            if ($entry.changed) {
                $evidence = Get-ItlComponentEvidence -Component $component -State $state
                $result.status = $(if ($evidence.status -eq 'passed') { 'passed' } else { 'not-selected' })
                $result.reused = ($evidence.status -eq 'passed')
            }
            [pscustomobject]$result
            continue
        }
        try {
            Assert-ItlEdtExported -Components @($component)
            $routes = @(Get-ItlComponentRoutes -Component $component -State $state)
            $result.routes = @($routes | ForEach-Object { $(if ($_.kind -eq 'contour') { "contour:$($_.contour.name)" } else { $_.kind }) })
            $failedDependencies = @($entry.affectedBy | Where-Object { $broken.ContainsKey($_) })
            if ($component.kind -eq 'integration' -and $failedDependencies.Count -gt 0) {
                $result.status = 'not-run'
                $result.reason = "Not started: $($failedDependencies -join ', ') has no passed check. Resolve it and repeat the check."
            } elseif ($routes.Count -eq 0) {
                $result.status = 'unverified'
                $result.reason = Get-ItlComponentRouteHint -Component $component
            } else {
                $ran = $false
                foreach ($route in $routes) {
                    # The branch owner decides itself what is still current.
                    if ($route.kind -ne 'branch' -and -not $Force -and (Get-ItlComponentRouteEvidence -Component $component -Route $route -State $state).status -eq 'passed') { continue }
                    $ran = $true
                    Set-RunStage -Stage 'components.check' -Detail "Checking component '$id' through $($route.kind)."
                    $child = $(switch ($route.kind) {
                        'build' { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'component-build' -Arguments @('-ComponentId', $id) }
                        'branch' { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'check-dev-branch' -Arguments @(Get-ItlComponentVerificationArguments) }
                        'contour' {
                            # Without tests the load is still proved, and the evidence stays partial.
                            $contourAction = $(if ($route.contour.testsIncludePrimary -or $route.contour.testsPath) { 'check-auxiliary-contour' } else { 'update-auxiliary-contour' })
                            Invoke-ItlComponentHelper -Completed $completed -HelperAction $contourAction -Arguments @('-AuxiliaryContourName', $route.contour.name)
                        }
                    })
                    if ($child.userReport) { $details += $child.userReport }
                    if ($route.kind -eq 'build') { $selection = Get-ItlComponentSelection -ComponentId $ComponentId }
                    if (-not $child.succeeded) {
                        $broken[$id] = $true
                        # A missing local toolchain leaves the component unverified, not wrong.
                        if ($route.kind -ne 'build' -or (Get-ItlComponentRouteEvidence -Component $component -Route $route -State $state).status -ne 'unverified') { throw $child.error }
                    }
                }
                $result.reused = -not $ran
                $evidence = Get-ItlComponentEvidence -Component $component -State (Get-ItlBranchStateOrNull)
                $result.status = $evidence.status
                $result.reason = $evidence.reason
            }
        } catch {
            $result.status = 'failed'
            $result.reason = $_.Exception.Message
        }
        if ($result.status -eq 'failed') { $broken[$id] = $true }
        [pscustomobject]$result
    })
    $relevant = @($results | Where-Object { $_.status -ne 'unchanged' })
    $status = 'passed'
    if ($relevant.Count -eq 0) { $status = 'nothing-changed' }
    elseif (@($relevant | Where-Object { $_.status -eq 'failed' }).Count -gt 0) { $status = 'failed' }
    elseif (@($relevant | Where-Object { $_.status -ne 'passed' }).Count -gt 0) { $status = 'partial' }
    $report = [pscustomobject][ordered]@{
        schemaVersion = 1; kind = 'itl-component-check-report'; status = $status; basis = $selection.basis; baseCommit = $selection.baseCommit
        components = $results; unownedChanges = @($selection.unownedChanges | Select-Object -First 20); unownedChangeCount = @($selection.unownedChanges).Count
    }
    $title = @{ passed = 'Проверка компонентов пройдена'; failed = 'Проверка компонентов не пройдена'; partial = 'Проверка компонентов частичная'; 'nothing-changed' = 'Изменённых компонентов нет, проверка не запускалась' }[$status]
    Write-ItlComponentUserReport -Title $title -Report $report -Details $details
    if ($status -eq 'failed') {
        throw "ITL_COMPONENT_CHECK_FAILED: $(@($results | Where-Object { $_.status -eq 'failed' } | ForEach-Object { "$($_.componentId): $($_.reason)" }) -join ' | ') Fix the named components and repeat the same check; passed components are reused."
    }
    return $report
}

function Export-ItlComponentResults {
    param([string]$ComponentId = '')

    # Reject an unusable identity before the first long export.
    Get-ItlProjectComponentManifest -RequirePinnedGit 3>$null | Out-Null
    $selection = Get-ItlComponentSelection -ComponentId $ComponentId
    $state = Get-ItlBranchStateOrNull
    $allow = [bool]$AllowUnverifiedResult
    $allowContour = $allow -or (Get-VerificationPolicy) -ne 'block'
    $completed = @{}
    $results = @{}
    foreach ($entry in $selection.entries) {
        $component = $entry.component
        $id = [string]$component.componentId
        $result = [ordered]@{ componentId = $id; status = 'not-included'; selection = $(if ($entry.selected) { $(if ($ComponentId) { 'requested' } else { 'changed' }) } elseif ($entry.changed) { 'changed-not-requested' } else { 'unchanged' }); checkStatus = 'not-claimed'; reason = ''; resultPaths = @(); manifests = @() }
        # An integration check delivers nothing of its own, and neither does a
        # configuration whose base is only used for queries, tests and files.
        $deliversNothing = $component.kind -eq 'integration' -or ($component.kind -ceq 'onec-configuration' -and $component.sourceMode -ceq 'base-only' -and
            ($null -eq $state -or (Get-DevBranchKind -State $state) -ne 'extension'))
        if ($entry.selected -and -not $deliversNothing) {
            try {
                $routes = @(Get-ItlComponentRoutes -Component $component -State $state)
                if ($routes.Count -eq 0) { throw (Get-ItlComponentRouteHint -Component $component) }
                if (Test-ItlExternalFileKind -Kind $component.kind) {
                    # The file is made from the sources in the project, so an older
                    # one would silently miss the last changes. A file that was built
                    # but not opened is left to the verification policy.
                    $built = Get-ItlComponentBuildEvidence -Component $component
                    if ($null -eq $built -or -not $built.fresh) {
                        $build = Invoke-ItlComponentHelper -Completed $completed -HelperAction 'component-build' -Arguments @('-ComponentId', $id)
                        $built = Get-ItlComponentBuildEvidence -Component $component
                        if (-not $build.succeeded -and ($null -eq $built -or @($built.artifacts).Count -eq 0)) { throw $build.error }
                    }
                }
                foreach ($route in $routes) {
                    Set-RunStage -Stage 'components.export' -Detail "Exporting component '$id' through $($route.kind)."
                    $arguments = @(Get-ItlComponentVerificationArguments)
                    $child = $(switch ($route.kind) {
                        'build' { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'component-package' -Arguments (@('-ComponentId', $id) + @($(if ($allow) { '-AllowUnverifiedResult' }))) }
                        'branch' { Invoke-ItlComponentHelper -Completed $completed -HelperAction 'export-dev-branch-result' -Arguments ($arguments + @($(if ($allow) { '-AllowUnverifiedResult' }))) }
                        'contour' {
                            $parts = @($route.contour.extensions | Where-Object { Test-ItlComponentOwnsPath -Component $component -ProjectPath $_.path } | ForEach-Object { $_.name })
                            if ($parts.Count -gt 0 -and (Test-ItlComponentOwnsPath -Component $component -ProjectPath $route.contour.configurationPath)) { $parts = @('@cf') + $parts }
                            $arguments += @('-AuxiliaryContourName', $route.contour.name)
                            if ($parts.Count -gt 0) { $arguments += @('-AuxiliaryExtension', ($parts -join ',')) }
                            if ($allowContour) { $arguments += '-AllowUnverifiedResult' }
                            Invoke-ItlComponentHelper -Completed $completed -HelperAction 'export-auxiliary-contour-result' -Arguments $arguments
                        }
                    })
                    if (-not $child.succeeded) { throw $child.error }
                    if (-not $child.manifestPath -or -not (Test-Path -LiteralPath $child.manifestPath -PathType Leaf)) { throw "The $($route.kind) export of component '$id' returned no manifest; see $($child.statusPath)." }
                    $result.manifests += $child.manifestPath
                    if ($child.resultPath) { $result.resultPaths += $child.resultPath }
                }
                $result.status = 'exported'
                $evidence = Get-ItlComponentEvidence -Component $component -State (Get-ItlBranchStateOrNull)
                $result.checkStatus = $evidence.status
                if ($evidence.status -ne 'passed') { $result.reason = ("Check status: $($evidence.status). " + $evidence.reason).Trim() }
            } catch {
                $result.status = 'failed'
                $result.reason = $_.Exception.Message
            }
        }
        $results[$id] = [pscustomobject]$result
    }

    # Repositories can move during a long export, so identities are read again.
    $identity = Get-ItlProjectComponentManifest -RequirePinnedGit
    $root = Resolve-ProjectPath ([string](Get-ConfigValue -Path 'artifactsPath' -Default 'build/result'))
    $hasCommit = Test-GitHasAnyCommit
    $branch = $(if ($hasCommit) { Get-CurrentBranch } else { '' })
    $directory = Join-Path $root 'project'
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $relativeName = {
        # A delivered manifest names files inside the result folder, never local paths.
        param([string]$Path)
        $full = [IO.Path]::GetFullPath($Path)
        $prefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        return $(if ($full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { $full.Substring($prefix.Length).Replace('\', '/') } else { [IO.Path]::GetFileName($full) })
    }
    $components = @(foreach ($component in $identity.components) {
        $result = $results[[string]$component.componentId]
        [pscustomobject][ordered]@{
            componentId = $component.componentId; kind = $component.kind; provider = $component.provider
            repository = Protect-ItlGitRemoteText -Text $component.repository
            paths = @($component.paths); commit = $component.commit; sourceIdentityStatus = $component.sourceIdentityStatus; dependencies = @($component.dependencies)
            status = $result.status; selection = $result.selection; checkStatus = $result.checkStatus
            manifests = @($result.manifests | ForEach-Object { [ordered]@{ file = (& $relativeName $_); sha256 = (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash.ToLowerInvariant() } })
        }
    })
    $inputs = $(try {
        $current = Get-ItlProjectInputIdentity -Manifest $identity
        [ordered]@{ identity = $current.identity; verified = $current.verified; reason = '' }
    } catch { [ordered]@{ identity = ''; verified = $false; reason = [string]([regex]::Match($_.Exception.Message, '^ITL_[A-Z_]+').Value) } })
    $failed = @($results.Values | Where-Object { $_.status -eq 'failed' })
    $exported = @($results.Values | Where-Object { $_.status -eq 'exported' })
    $status = $(if ($failed.Count -gt 0 -or @($exported | Where-Object { $_.checkStatus -ne 'passed' }).Count -gt 0 -or @($results.Values | Where-Object { $_.selection -eq 'changed-not-requested' }).Count -gt 0) { 'partial' } elseif ($exported.Count -eq 0) { 'empty' } else { 'complete' })
    $manifest = [ordered]@{
        schemaVersion = 1; kind = 'itl-project-result'; status = $status
        project = [ordered]@{ branch = $branch; commit = $(if ($hasCommit) { Get-CurrentCommit } else { '' }); worktreeClean = $(if ($hasCommit) { -not (Test-GitHasChanges) } else { $false }) }
        # Empty identity: these files cannot be rebuilt from commits alone.
        inputs = $inputs
        components = $components
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
    }
    $manifestPath = New-TimestampedFilePath -Directory $directory -Prefix ((ConvertTo-SafeName $(if ($branch) { $branch } else { 'project' })) + '-') -Extension '.manifest.json'
    Write-Utf8TextAtomic -Path $manifestPath -Value (($manifest | ConvertTo-Json -Depth 16) + "`n")
    $resultPaths = @($exported | ForEach-Object { $_.resultPaths })
    Set-RunResultArtifacts -ResultManifestPath $manifestPath -ResultPath $(if ($resultPaths.Count -eq 1) { $resultPaths[0] } else { '' })
    $report = [pscustomobject][ordered]@{ schemaVersion = 1; kind = 'itl-component-result-report'; status = $status; manifestPath = $manifestPath; components = @($selection.entries | ForEach-Object { $results[[string]$_.component.componentId] }) }
    $paths = @($exported | ForEach-Object { $id = $_.componentId; @($_.resultPaths) + @($_.manifests) | ForEach-Object { "- ${id}: $_" } })
    Write-ItlComponentUserReport -Title 'Результат проекта' -Report $report -Details @("Манифест проекта: $manifestPath", $(if ($paths.Count -gt 0) { "Файлы и манифесты компонентов:`n" + ($paths -join "`n") }))
    if ($failed.Count -gt 0) { throw "ITL_COMPONENT_RESULT_FAILED: $(@($failed | ForEach-Object { "$($_.componentId): $($_.reason)" }) -join ' | ') The project manifest '$manifestPath' records the other components as they are. Fix the cause and repeat the export." }
    return $report
}

function Test-ItlComponentOrchestration {
    # The usual check and result commands serve the whole project once it declares
    # components beyond the branch infobase. Diagnostics of the 1C branch stay there.
    param([string]$RequestedAction)
    if ($RequestedAction -in @('check-components', 'export-component-result', 'component-update')) { return $true }
    if ($RequestedAction -notin @('check-dev-branch', 'export-dev-branch-result') -or $ComponentRouteOnly -or -not (Test-ItlDeclaredComponents)) { return $false }
    if ($VerificationTrigger -or $Fast -or $VanessaFeaturePath -or $VanessaFilterTags -or $YAxUnitModule -or $ExplicitVerificationComponent -or $RepositoryTransferMode) { return $false }
    $components = @(Get-ItlProjectComponents)
    return ($components.Count -gt 1 -or -not (Test-ItlComponentOwnsPath -Component $components[0] -ProjectPath (Get-ItlBranchContourPath -State (Get-ItlBranchStateOrNull))))
}

function Write-ItlStaleComponentNotice {
    # A branch refresh loads only the branch infobase.
    if (-not (Test-ItlDeclaredComponents)) { return }
    $stale = @(foreach ($contour in @(Get-AuxiliaryContourDefinitions)) {
        $recorded = [string](Get-StateValue -State (Read-AuxiliaryContourState -Contour $contour) -Name 'sourceFingerprint' -Default '')
        if ($recorded -and $recorded -cne (Get-AuxiliaryContourFingerprint -Contour $contour).combined) { $contour.name }
    })
    if ($stale.Count -eq 0) { return }
    $line = "- Базы других компонентов отстают от исходников: $($stale -join ', '). Загрузите их через component-update; /itl-check обновит изменённые сам."
    Write-Host $line
    if ($script:RunUserReport) { Set-RunUserReport -Report "$script:RunUserReport`n$line" }
}
