function Get-ItlComponentPathValues {
    param([AllowNull()][object]$Component)

    $paths = @()
    $declared = Get-ConfigValueFromObject -Object $Component -Path 'paths' -Default $null
    if ($null -ne $declared) {
        foreach ($path in @($declared)) {
            if ($null -ne $path -and -not [string]::IsNullOrWhiteSpace([string]$path)) {
                $paths += [string]$path
            }
        }
    }

    $root = [string](Get-ConfigValueFromObject -Object $Component -Path 'path' -Default '')
    if ($root -and $root -notin $paths) { $paths = @($root) + $paths }
    return @($paths | Select-Object -Unique)
}

function Get-ItlComponentSourceProvider {
    param(
        [AllowNull()][object]$Component,
        [bool]$Legacy = $false
    )

    $declared = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceProvider' -Default '')
    if ($declared) {
        $normalized = $declared.Trim().ToLowerInvariant()
        if ($normalized -notin @('git', 'onec-storage', 'local')) {
            throw "ITL_COMPONENT_SOURCE_PROVIDER_INVALID: unsupported sourceProvider '$declared'. Expected git, onec-storage or local."
        }
        return $normalized
    }

    if ($Legacy -and (ConvertTo-BoolSetting -Value (Get-ConfigValueFromObject -Object $Component -Path 'sourceUsesRepository' -Default $false) -Default $false)) {
        return 'onec-storage'
    }
    return 'local'
}

function New-ItlLegacyComponent {
    $sourceUsesRepository = ConvertTo-BoolSetting -Value (Get-ConfigValue -Path 'sourceUsesRepository' -Default $false) -Default $false
    $paths = @(
        [string](Get-ConfigValue -Path 'exportPath' -Default 'src/cf'),
        [string](Get-ConfigValue -Path 'extensionsPath' -Default 'src/cfe')
    ) | Where-Object { $_ }

    return [pscustomobject][ordered]@{
        componentId = 'onec-main'
        displayName = 'Основная конфигурация 1С'
        kind = 'onec-configuration'
        sourceProvider = $(if ($sourceUsesRepository) { 'onec-storage' } else { 'local' })
        paths = @($paths | Select-Object -Unique)
        path = [string](Get-ConfigValue -Path 'exportPath' -Default 'src/cf')
        testsPath = [string](Get-ConfigValue -Path 'testsPath' -Default 'tests/features')
        artifactsPath = [string](Get-ConfigValue -Path 'artifactsPath' -Default 'build/result')
        repositoryPath = [string](Get-ConfigValue -Path 'repositoryPath' -Default '')
        repository = [string](Get-ConfigValue -Path 'repositoryPath' -Default '')
        sourceInfoBasePath = [string](Get-ConfigValue -Path 'sourceInfoBasePath' -Default '')
        infoBasePath = [string](Get-ConfigValue -Path 'sourceInfoBasePath' -Default '')
        sourceServerName = [string](Get-ConfigValue -Path 'sourceServerName' -Default '')
        sourceInfoBaseName = [string](Get-ConfigValue -Path 'sourceInfoBaseName' -Default '')
        mcpServerId = [string](Get-ConfigValue -Path 'mcpServerId' -Default '')
        dependencies = @()
        legacy = $true
    }
}

function ConvertTo-ItlProjectComponent {
    param([AllowNull()][object]$Component)

    $componentId = [string](Get-ConfigValueFromObject -Object $Component -Path 'componentId' -Default '')
    if (-not $componentId) { $componentId = [string](Get-ConfigValueFromObject -Object $Component -Path 'id' -Default '') }
    if (-not $componentId -or $componentId -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]*$') {
        throw "ITL_COMPONENT_ID_INVALID: componentId must contain letters, digits, '.', '_' , '/' or '-'."
    }

    $paths = @(Get-ItlComponentPathValues -Component $Component)
    if ($paths.Count -eq 0) {
        throw "ITL_COMPONENT_PATHS_REQUIRED: component '$componentId' must declare path or paths."
    }

    $kind = [string](Get-ConfigValueFromObject -Object $Component -Path 'kind' -Default 'service')
    $dependencies = @()
    foreach ($dependency in @(Get-ConfigValueFromObject -Object $Component -Path 'dependencies' -Default @())) {
        if ($null -ne $dependency -and -not [string]::IsNullOrWhiteSpace([string]$dependency)) {
            $dependencies += [string]$dependency
        }
    }

    return [pscustomobject][ordered]@{
        componentId = $componentId
        displayName = [string](Get-ConfigValueFromObject -Object $Component -Path 'displayName' -Default $componentId)
        kind = $kind
        sourceProvider = Get-ItlComponentSourceProvider -Component $Component
        paths = @($paths | Select-Object -Unique)
        path = $paths[0]
        testsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'testsPath' -Default '')
        artifactsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'artifactsPath' -Default '')
        repository = [string](Get-ConfigValueFromObject -Object $Component -Path 'repository' -Default '')
        repositoryPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'repositoryPath' -Default '')
        ref = [string](Get-ConfigValueFromObject -Object $Component -Path 'ref' -Default '')
        commit = [string](Get-ConfigValueFromObject -Object $Component -Path 'commit' -Default '')
        infoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'infoBasePath' -Default '')
        sourceInfoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBasePath' -Default '')
        sourceServerName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceServerName' -Default '')
        sourceInfoBaseName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBaseName' -Default '')
        transferScope = [string](Get-ConfigValueFromObject -Object $Component -Path 'transferScope' -Default '')
        mcpServerId = [string](Get-ConfigValueFromObject -Object $Component -Path 'mcpServerId' -Default '')
        dependencies = @($dependencies | Select-Object -Unique)
        legacy = $false
    }
}

function Get-ItlComponentSourceBinding {
    param([Parameter(Mandatory)][object]$Component)

    $provider = [string]$Component.sourceProvider
    switch ($provider) {
        'git' {
            return [pscustomobject][ordered]@{
                provider = 'git'
                repository = [string]$Component.repository
                repositoryPath = [string]$Component.repositoryPath
                path = [string]$Component.path
                ref = [string]$Component.ref
                commit = [string]$Component.commit
                storageTransferAllowed = $false
                localOnly = $false
            }
        }
        'onec-storage' {
            return [pscustomobject][ordered]@{
                provider = 'onec-storage'
                repositoryPath = $(if ($Component.repositoryPath) { [string]$Component.repositoryPath } else { [string]$Component.repository })
                sourceInfoBasePath = $(if ($Component.sourceInfoBasePath) { [string]$Component.sourceInfoBasePath } else { [string]$Component.infoBasePath })
                sourceServerName = [string]$Component.sourceServerName
                sourceInfoBaseName = [string]$Component.sourceInfoBaseName
                transferScope = [string]$Component.transferScope
                storageTransferAllowed = $true
                localOnly = $false
            }
        }
        'local' {
            return [pscustomobject][ordered]@{
                provider = 'local'
                path = [string]$Component.path
                storageTransferAllowed = $false
                localOnly = $true
            }
        }
        default { throw "ITL_COMPONENT_SOURCE_PROVIDER_INVALID: cannot build a binding for '$provider'." }
    }
}

function Get-ItlComponentDeliveryRoute {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path
    $binding = Get-ItlComponentSourceBinding -Component $component
    [pscustomobject][ordered]@{
        componentId = [string]$component.componentId
        provider = [string]$binding.provider
        route = $(switch ([string]$binding.provider) {
            'onec-storage' { 'storage' }
            'git' { 'git' }
            'local' { 'local' }
            default { 'unsupported' }
        })
        storageCommandsAllowed = ([string]$binding.provider -eq 'onec-storage')
        gitCommandsAllowed = ([string]$binding.provider -eq 'git')
        localCommandsAllowed = ([string]$binding.provider -eq 'local')
    }
}

function Get-ItlComponentDeliveryPlan {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $context = Get-ItlProjectComponentContext -ComponentId $ComponentId -Path $Path
    $component = $context.component
    $binding = Get-ItlComponentSourceBinding -Component $component
    $plan = [ordered]@{
        schemaVersion = 1
        componentId = [string]$component.componentId
        provider = [string]$binding.provider
        sourcePath = [string]$component.path
        storageTransferAllowed = [bool]$binding.storageTransferAllowed
        status = 'ready'
        sourceIdentityStatus = 'not-required'
        commit = ''
        repositoryPath = ''
    }

    if ($binding.provider -eq 'git') {
        $repositoryPath = [string]$binding.repositoryPath
        if ($repositoryPath -and -not [IO.Path]::IsPathRooted($repositoryPath)) {
            $repositoryPath = Join-Path $script:ProjectRoot $repositoryPath
        }
        if (-not $repositoryPath -and (Test-Path -LiteralPath $binding.repository -PathType Container)) {
            $repositoryPath = [string]$binding.repository
        }
        if (-not $repositoryPath) {
            $repositoryPath = [string]$script:ProjectRoot
        }
        $plan.repositoryPath = $repositoryPath
        if (-not (Test-Path -LiteralPath (Join-Path $repositoryPath '.git'))) {
            $plan.status = 'unavailable'
            $plan.sourceIdentityStatus = 'repository-not-local'
        } else {
            $head = ([string](Get-GitOutputAt -Root $repositoryPath -Arguments @('rev-parse', 'HEAD'))).Trim()
            $plan.commit = $head
            $plan.sourceIdentityStatus = 'exact'
            if ($binding.commit -and $binding.commit -ine $head) {
                throw "ITL_COMPONENT_GIT_COMMIT_MISMATCH: component '$($component.componentId)' records '$($binding.commit)' but repository HEAD is '$head'."
            }
        }
    } elseif ($binding.provider -eq 'onec-storage') {
        $plan.sourceIdentityStatus = 'storage-context'
    } elseif ($binding.provider -eq 'local') {
        $plan.sourceIdentityStatus = 'local-unpinned'
    }

    [pscustomobject]$plan
}

function New-ItlComponentGitDeliveryReceipt {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $Path
    if ($plan.provider -ne 'git') {
        throw "ITL_COMPONENT_DELIVERY_PROVIDER: receipt preparation is only available for git components. Provider '$($plan.provider)' remains on its existing route."
    }
    if ($plan.status -ne 'ready' -or $plan.sourceIdentityStatus -ne 'exact' -or -not $plan.commit) {
        throw "ITL_COMPONENT_GIT_SOURCE_UNAVAILABLE: exact local Git identity is required before preparing a delivery receipt."
    }

    $safeId = ([string]$plan.componentId -replace '[^A-Za-z0-9._-]', '_')
    $directory = Join-Path $script:ProjectRoot '.agent-1c/component-delivery'
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $receiptPath = Join-Path $directory ($safeId + '.json')
    $receipt = [ordered]@{
        schemaVersion = 1
        kind = 'itl-component-git-delivery'
        componentId = [string]$plan.componentId
        provider = 'git'
        repositoryPath = [string]$plan.repositoryPath
        sourcePath = [string]$plan.sourcePath
        commit = [string]$plan.commit
        sourceIdentityStatus = 'exact'
        storageTransferAllowed = $false
        status = 'prepared'
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
    }
    $json = $receipt | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($receiptPath, $json + "`n", [Text.UTF8Encoding]::new($false))
    $receiptSha256 = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $receipt.receiptPath = $receiptPath
    $receipt.receiptSha256 = $receiptSha256
    [pscustomobject]$receipt
}

function Get-ItlProjectComponentManifest {
    param([switch]$RequirePinnedGit)

    $entries = @()
    foreach ($component in @(Get-ItlProjectComponents)) {
        $binding = Get-ItlComponentSourceBinding -Component $component
        $commit = [string]$component.commit
        $identityStatus = 'not-required'
        if ($binding.provider -eq 'git') {
            $plan = Get-ItlComponentDeliveryPlan -ComponentId $component.componentId
            if ($RequirePinnedGit -and -not $component.commit) {
                throw "ITL_COMPONENT_MANIFEST_UNPINNED: Git component '$($component.componentId)' must declare a pinned commit before result or release."
            }
            if ($plan.status -eq 'ready' -and $plan.sourceIdentityStatus -eq 'exact') {
                if ($plan.commit) { $commit = [string]$plan.commit }
                $identityStatus = 'exact'
            } elseif ($component.commit) {
                # A remote repository may be unavailable. The declared commit
                # remains a usable immutable input and is reported as pending
                # local revalidation instead of inventing a moving ref.
                $identityStatus = 'pinned-unverified'
            } else {
                $identityStatus = [string]$plan.sourceIdentityStatus
            }
        }
        $entries += [pscustomobject][ordered]@{
            componentId = [string]$component.componentId
            kind = [string]$component.kind
            provider = [string]$binding.provider
            paths = @($component.paths)
            commit = $commit
            sourceIdentityStatus = $identityStatus
            dependencies = @($component.dependencies)
        }
    }
    [pscustomobject][ordered]@{
        schemaVersion = 1
        projectRoot = $script:ProjectRoot
        components = @($entries)
    }
}

function Get-ItlProjectComponents {
    $declared = Get-ConfigValue -Path 'components' -Default $null
    if ($null -ne $declared -and @($declared).Count -gt 0) {
        $result = @()
        $seen = @{}
        foreach ($component in @($declared)) {
            $normalized = ConvertTo-ItlProjectComponent -Component $component
            if ($seen.ContainsKey($normalized.componentId)) {
                throw "ITL_COMPONENT_ID_DUPLICATE: componentId '$($normalized.componentId)' is declared more than once."
            }
            $seen[$normalized.componentId] = $true
            $result += $normalized
        }
        return @($result)
    }

    return @(New-ItlLegacyComponent)
}

function Get-ItlComponentAbsolutePaths {
    param([Parameter(Mandatory)][object]$Component)

    $result = @()
    foreach ($relative in @(Get-ConfigValueFromObject -Object $Component -Path 'paths' -Default @())) {
        $text = ([string]$relative).Trim()
        if (-not $text) { continue }
        $result += [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $text))
    }
    return @($result | Select-Object -Unique)
}

function Resolve-ItlProjectComponent {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = '',
        [switch]$AllowSingleDefault
    )

    $components = @(Get-ItlProjectComponents)
    if ($ComponentId) {
        $match = @($components | Where-Object { $_.componentId -ceq $ComponentId })
        if ($match.Count -eq 0) { throw "ITL_COMPONENT_NOT_FOUND: component '$ComponentId' is not declared in this project." }
        if ($match.Count -gt 1) { throw "ITL_COMPONENT_ID_DUPLICATE: componentId '$ComponentId' resolves to multiple components." }
        return $match[0]
    }

    if ($Path) {
        $candidate = [IO.Path]::GetFullPath($Path)
        $matches = @()
        foreach ($component in $components) {
            foreach ($root in @(Get-ItlComponentAbsolutePaths -Component $component)) {
                $prefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                if ($candidate -ieq $root -or $candidate.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                    $matches += $component
                    break
                }
            }
        }
        $matches = @($matches | Sort-Object componentId -Unique)
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($matches.Count -gt 1) {
            $ids = ($matches | ForEach-Object { $_.componentId }) -join ', '
            throw "ITL_COMPONENT_AMBIGUOUS: path '$Path' belongs to multiple components: $ids. Specify -ComponentId."
        }
        throw "ITL_COMPONENT_PATH_NOT_OWNED: path '$Path' is not owned by a declared project component."
    }

    if ($Repository -or $InfoBasePath -or $McpServerId) {
        $matches = @($components | Where-Object {
            $repositoryMatches = (-not $Repository) -or [string]::Equals(([string]$_.repository).TrimEnd('/', '\'), $Repository.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)
            $infoBaseMatches = (-not $InfoBasePath) -or [string]::Equals(([string]$_.infoBasePath).TrimEnd('/', '\'), $InfoBasePath.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)
            $mcpMatches = (-not $McpServerId) -or [string]::Equals([string]$_.mcpServerId, $McpServerId, [StringComparison]::OrdinalIgnoreCase)
            $repositoryMatches -and $infoBaseMatches -and $mcpMatches
        })
        if ($matches.Count -eq 1) { return $matches[0] }
        if ($matches.Count -gt 1) {
            $ids = ($matches | ForEach-Object { $_.componentId }) -join ', '
            throw "ITL_COMPONENT_AMBIGUOUS: ownership target matches multiple components: $ids. Specify -ComponentId."
        }
        throw "ITL_COMPONENT_OWNERSHIP_NOT_FOUND: no component owns the requested repository, infobase or MCP target."
    }

    if ($components.Count -eq 1 -or $AllowSingleDefault) { return $components[0] }
    $ids = ($components | ForEach-Object { $_.componentId }) -join ', '
    throw "ITL_COMPONENT_SELECTION_REQUIRED: specify a component. Available components: $ids."
}

function Get-ItlProjectComponentContext {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path -Repository $Repository -InfoBasePath $InfoBasePath -McpServerId $McpServerId
    $dependencies = @($component.dependencies)
    $resolvedDependencies = @()
    foreach ($dependencyId in $dependencies) {
        $resolvedDependencies += @(Resolve-ItlProjectComponent -ComponentId $dependencyId)
    }
    return [pscustomobject][ordered]@{
        projectRoot = $script:ProjectRoot
        component = $component
        dependencies = @($resolvedDependencies)
        componentCount = @(Get-ItlProjectComponents).Count
    }
}

function Assert-ItlComponentOwnership {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path
    $mismatches = @()
    if ($Repository -and -not [string]::Equals(([string]$component.repository).TrimEnd('/', '\'), $Repository.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "repository '$Repository'"
    }
    if ($InfoBasePath -and -not [string]::Equals(([string]$component.infoBasePath).TrimEnd('/', '\'), $InfoBasePath.TrimEnd('/', '\'), [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "infobase '$InfoBasePath'"
    }
    if ($McpServerId -and -not [string]::Equals([string]$component.mcpServerId, $McpServerId, [StringComparison]::OrdinalIgnoreCase)) {
        $mismatches += "MCP '$McpServerId'"
    }
    if ($mismatches.Count -gt 0) {
        throw "ITL_COMPONENT_OWNERSHIP_MISMATCH: component '$($component.componentId)' does not own $($mismatches -join ', ')."
    }
    return $component
}

function Show-ItlProjectComponents {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Repository = '',
        [string]$InfoBasePath = '',
        [string]$McpServerId = ''
    )

    if ($ComponentId -or $Path -or $Repository -or $InfoBasePath -or $McpServerId) {
        Get-ItlProjectComponentContext -ComponentId $ComponentId -Path $Path -Repository $Repository -InfoBasePath $InfoBasePath -McpServerId $McpServerId | ConvertTo-Json -Depth 12
        return
    }
    [pscustomobject][ordered]@{
        projectRoot = $script:ProjectRoot
        legacyNormalized = (@(Get-ItlProjectComponents | Where-Object { $_.legacy }).Count -gt 0)
        components = @(Get-ItlProjectComponents)
    } | ConvertTo-Json -Depth 12
}
