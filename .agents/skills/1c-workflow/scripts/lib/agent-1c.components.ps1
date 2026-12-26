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

    # 'root' is the name used before 'path'.
    $root = [string](Get-ConfigValueFromObject -Object $Component -Path 'path' -Default (Get-ConfigValueFromObject -Object $Component -Path 'root' -Default ''))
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

function ConvertTo-ItlConfigurationSourceMode {
    param([AllowEmptyString()][string]$Value, [string]$Owner = 'project')
    if (-not $Value) { return 'edit' }
    if ($Value -cnotin @('edit', 'reference', 'base-only')) {
        throw "ITL_CONFIGURATION_SOURCE_MODE: '$Value' of $Owner is not a configuration mode. Use edit (change it), reference (read its sources) or base-only (no sources, only its infobase)."
    }
    return $Value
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
        contour = ''
        sourceMode = ConvertTo-ItlConfigurationSourceMode -Value ([string](Get-ConfigValue -Path 'sourceMode' -Default ''))
        legacy = $true
    }
}

function Get-ItlComponentDeclaration {
    # The only reader of the declared identity, sources and product of a component.
    # The project composition exported to MCP clients is built from it as well.
    param([AllowNull()][object]$Component)

    $componentId = [string](Get-ConfigValueFromObject -Object $Component -Path 'componentId' -Default (Get-ConfigValueFromObject -Object $Component -Path 'id' -Default ''))
    if ($componentId -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]{0,89}$') {
        throw "ITL_COMPONENT_ID_INVALID: '$componentId' is not a component id. Use up to 90 Latin letters, digits, '.', '_', '/' or '-', starting with a letter or digit."
    }
    $paths = @(Get-ItlComponentPathValues -Component $Component)
    if ($paths.Count -eq 0) {
        throw "ITL_COMPONENT_PATHS_REQUIRED: component '$componentId' must declare path or paths."
    }
    $kind = [string](Get-ConfigValueFromObject -Object $Component -Path 'kind' -Default 'service')
    if ($kind -cnotmatch '^[a-z][a-z0-9-]*$') {
        throw "ITL_COMPONENT_KIND_INVALID: component '$componentId' has kind '$kind'. Use lowercase Latin letters, digits and '-', for example onec-configuration, web or service."
    }
    # Names used before the onec- prefix.
    if ($kind -in @('configuration', 'extension')) { $kind = "onec-$kind" }

    $productProject = Get-ConfigValueFromObject -Object $Component -Path 'productProject' -Default $null
    $catalogMode = [string](Get-ConfigValueFromObject -Object $Component -Path 'catalogMode' -Default '')
    if ($catalogMode -cnotin @('', 'local', 'registry') -or ($catalogMode -ceq 'local' -and $null -ne $productProject)) {
        throw "ITL_COMPONENT_CATALOG_MODE: component '$componentId' has catalogMode '$catalogMode'. Use local without productProject, or registry."
    }
    $names = @{}
    foreach ($field in @('dependencies', 'appliesTo')) {
        $names[$field] = @(@(Get-ConfigValueFromObject -Object $Component -Path $field -Default @()) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ } | Select-Object -Unique)
    }
    return [pscustomobject][ordered]@{
        componentId = $componentId
        kind = $kind
        paths = @($paths)
        repositoryPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'repositoryPath' -Default '')
        contour = [string](Get-ConfigValueFromObject -Object $Component -Path 'contour' -Default '')
        dependencies = @($names['dependencies'])
        appliesTo = @($names['appliesTo'])
        productProject = $productProject
        catalogMode = $catalogMode
        baseProductId = [string](Get-ConfigValueFromObject -Object $Component -Path 'baseProductId' -Default '')
        version = [string](Get-ConfigValueFromObject -Object $Component -Path 'version' -Default '')
    }
}

function ConvertTo-ItlProjectRelativePath {
    # '.' is the project itself; the result is empty for a path outside of it.
    param([string]$Path)

    $parts = [Collections.Generic.List[string]]::new()
    if ([IO.Path]::IsPathRooted($Path)) { return '' }
    foreach ($part in $Path.Replace('\', '/').Split('/')) {
        if (-not $part -or $part -eq '.') { continue }
        if ($part -ne '..') { $parts.Add($part); continue }
        if ($parts.Count -eq 0) { return '' }
        $parts.RemoveAt($parts.Count - 1)
    }
    if ($parts.Count -eq 0) { return '.' }
    return ($parts -join '/')
}

function Test-ItlRelativePathInside {
    param([string]$Root, [string]$Path)
    if (-not $Root -or -not $Path) { return $false }
    return ($Root -eq '.' -or ($Path + '/').StartsWith($Root + '/', [StringComparison]::OrdinalIgnoreCase))
}

function Get-ItlComponentProjectPaths {
    # Paths of a component inside the project. Those of an external repository
    # are relative to it unless they already lie in its folder.
    param([Parameter(Mandatory)][object]$Component)

    $repository = $(if ($Component.repositoryPath) { ConvertTo-ItlProjectRelativePath $Component.repositoryPath } else { '.' })
    $result = @()
    foreach ($path in @($Component.paths)) {
        $relative = ConvertTo-ItlProjectRelativePath $path
        if (-not (Test-ItlRelativePathInside -Root $repository -Path $relative)) {
            $relative = $(if ($repository) { ConvertTo-ItlProjectRelativePath "$repository/$path" } else { '' })
        }
        if ($relative) { $result += $relative }
    }
    return @($result | Select-Object -Unique)
}

function Resolve-ItlComponentProducts {
    # Decides which registry product every component belongs to. The project
    # binding describes the main configuration: another configuration gets it
    # only when asked, so sources of two products are never mixed by omission.
    param(
        [AllowEmptyCollection()][object[]]$Components = @(),
        [AllowNull()][object]$ProjectBinding = $null,
        [string]$PrimaryPath = 'src/cf',
        [string]$ExtensionsPath = 'src/cfe',
        [object[]]$Auxiliary = @()
    )

    $owned = @{}
    foreach ($component in $Components) { $owned[$component.componentId] = @(Get-ItlComponentProjectPaths -Component $component) }
    $owns = {
        param($Id, $Path)
        $relative = ConvertTo-ItlProjectRelativePath $Path
        return (@($owned[$Id] | Where-Object { Test-ItlRelativePathInside -Root $_ -Path $relative }).Count -gt 0)
    }
    $configurations = @($Components | Where-Object { $_.kind -ceq 'onec-configuration' })
    $primary = @($configurations | Where-Object { & $owns $_.componentId $PrimaryPath })
    if ($primary.Count -eq 0 -and $configurations.Count -eq 1) { $primary = $configurations }

    $targets = @{}
    $dependent = @('onec-extension', 'onec-processor', 'onec-report')
    foreach ($extension in @($Components | Where-Object { $_.kind -cin $dependent })) {
        $id = $extension.componentId
        $wanted = @($extension.appliesTo)
        foreach ($target in $wanted) {
            if (@($configurations | Where-Object { $_.componentId -ceq $target }).Count -ne 1) {
                throw "ITL_EXTENSION_TARGET: component '$id' applies to '$target', which is not a declared configuration. Correct appliesTo."
            }
        }
        if ($wanted.Count -eq 0) { $wanted = @($configurations | Where-Object { $_.componentId -cin $extension.dependencies } | ForEach-Object { $_.componentId }) }
        if ($wanted.Count -eq 0 -and $extension.contour -cne '@branch') {
            foreach ($contour in $Auxiliary) {
                $loads = $(if ($extension.contour) { $contour.name -ceq $extension.contour } else { @($contour.extensions | Where-Object { & $owns $id $_.path }).Count -gt 0 })
                if ($loads) { $wanted += @($configurations | Where-Object { & $owns $_.componentId $contour.configurationPath } | ForEach-Object { $_.componentId }) }
            }
        }
        if ($wanted.Count -eq 0 -and $primary.Count -eq 1 -and ($configurations.Count -eq 1 -or $extension.contour -ceq '@branch' -or
            @($owned[$id] | Where-Object { Test-ItlRelativePathInside -Root (ConvertTo-ItlProjectRelativePath $ExtensionsPath) -Path $_ }).Count)) {
            $wanted = @($primary[0].componentId)
        }
        if ($wanted.Count -eq 0 -and $configurations.Count -gt 0) {
            throw "ITL_EXTENSION_TARGET: several configurations are declared and component '$id' does not name its own. List it in appliesTo."
        }
        $targets[$id] = @($wanted | Select-Object -Unique)
    }

    $result = [ordered]@{}
    foreach ($component in @(@($Components | Where-Object { $_.kind -cnotin $dependent }) + @($Components | Where-Object { $_.kind -cin $dependent }))) {
        $id = $component.componentId
        $product = [pscustomobject]@{ binding = $component.productProject; source = 'component'; appliesTo = @($targets[$id] | Where-Object { $_ }) }
        if ($null -eq $product.binding) {
            $product.source = 'project'
            $product.binding = $ProjectBinding
            if ($component.catalogMode -ceq 'local') { $product.source = 'local' }
            elseif ($component.catalogMode -ceq 'registry') {
                if ($null -eq $ProjectBinding) { throw "ITL_COMPONENT_CATALOG_MODE: component '$id' uses the registry, but neither it nor the project has productProject. Bind one of them or set catalogMode to local." }
            } elseif ($component.kind -ceq 'onec-configuration') {
                if ($id -cnotin @($primary | ForEach-Object { $_.componentId })) { $product.source = 'local' }
            } elseif ($product.appliesTo.Count) {
                $parents = @($product.appliesTo | ForEach-Object { $result[$_] })
                $identities = @($parents | ForEach-Object { if ($_.binding) { "$($_.binding.projectId)`n$($_.binding.productId)" } else { '' } } | Select-Object -Unique)
                $product.source = $(if ($identities.Count -eq 1) { $parents[0].source } else { 'local' })
                $product.binding = $parents[0].binding
            }
            if ($product.source -ceq 'local') { $product.binding = $null }
        }
        $result[$id] = $product
    }
    return $result
}

function ConvertTo-ItlProjectComponent {
    param([AllowNull()][object]$Component)

    $declaration = Get-ItlComponentDeclaration -Component $Component
    $componentId = $declaration.componentId
    $paths = @($declaration.paths)
    $sourceMode = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceMode' -Default '')
    if ($declaration.kind -ceq 'onec-configuration') {
        $sourceMode = ConvertTo-ItlConfigurationSourceMode -Value $sourceMode -Owner "component '$componentId'"
    } elseif ($sourceMode) {
        throw "ITL_CONFIGURATION_SOURCE_MODE: component '$componentId' of kind '$($declaration.kind)' has sourceMode. Only onec-configuration components have it."
    }

    $sourceProvider = Get-ItlComponentSourceProvider -Component $Component
    # The EDT project is owned by the component, the first path stays its Designer XML.
    $edtProject = ConvertTo-ItlEdtProjectPath -Component $Component -Declaration $declaration -SourceProvider $sourceProvider
    if ($edtProject) { $paths += $edtProject }

    $builtIn = $null
    if (Test-ItlExternalFileKind -Kind $declaration.kind) {
        $own = @(@('build', 'test', 'package', 'artifacts') | Where-Object { @(Get-ConfigValueFromObject -Object $Component -Path $_ -Default @()).Count -gt 0 })
        if ($own.Count) { throw "ITL_EXTERNAL_FILE_COMMANDS: component '$componentId' of kind '$($declaration.kind)' is built and opened by the workflow itself. Remove $($own -join ', ') from .agent-1c/project.json." }
        $builtIn = Get-ItlExternalFileCommands -ComponentId $componentId -Kind $declaration.kind -Path $paths[0] -AppliesTo @($declaration.appliesTo)
    }

    return [pscustomobject][ordered]@{
        componentId = $componentId
        displayName = [string](Get-ConfigValueFromObject -Object $Component -Path 'displayName' -Default $componentId)
        kind = $declaration.kind
        sourceMode = $sourceMode
        sourceProvider = $sourceProvider
        paths = @($paths)
        path = $paths[0]
        testsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'testsPath' -Default '')
        artifactsPath = [string](Get-ConfigValueFromObject -Object $Component -Path 'artifactsPath' -Default '')
        repository = [string](Get-ConfigValueFromObject -Object $Component -Path 'repository' -Default '')
        repositoryPath = $declaration.repositoryPath
        remote = [string](Get-ConfigValueFromObject -Object $Component -Path 'remote' -Default '')
        ref = [string](Get-ConfigValueFromObject -Object $Component -Path 'ref' -Default '')
        commit = [string](Get-ConfigValueFromObject -Object $Component -Path 'commit' -Default '')
        infoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'infoBasePath' -Default '')
        sourceInfoBasePath = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBasePath' -Default '')
        sourceServerName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceServerName' -Default '')
        sourceInfoBaseName = [string](Get-ConfigValueFromObject -Object $Component -Path 'sourceInfoBaseName' -Default '')
        transferScope = [string](Get-ConfigValueFromObject -Object $Component -Path 'transferScope' -Default '')
        mcpServerId = [string](Get-ConfigValueFromObject -Object $Component -Path 'mcpServerId' -Default '')
        dependencies = @($declaration.dependencies)
        contour = $declaration.contour
        appliesTo = @($declaration.appliesTo)
        productProject = $declaration.productProject
        catalogMode = $declaration.catalogMode
        baseProductId = $declaration.baseProductId
        version = $declaration.version
        build = @(if ($builtIn) { $builtIn.build } else { ConvertTo-ItlComponentCommands -Component $Component -ComponentId $componentId -Step build -DefaultWorkingDirectory $paths[0] })
        test = @(if ($builtIn) { $builtIn.test } else { ConvertTo-ItlComponentCommands -Component $Component -ComponentId $componentId -Step test -DefaultWorkingDirectory $paths[0] })
        package = @(ConvertTo-ItlComponentCommands -Component $Component -ComponentId $componentId -Step package -DefaultWorkingDirectory $paths[0])
        artifacts = @(if ($builtIn) { $builtIn.artifacts } else { ConvertTo-ItlComponentArtifactPaths -Component $Component -ComponentId $componentId })
        embed = @(ConvertTo-ItlComponentEmbedding -Component $Component -ComponentId $componentId)
        embedded = Get-ConfigValueFromObject -Object $Component -Path 'embedded' -Default $null
        edtProject = $edtProject
        edtExported = Get-ConfigValueFromObject -Object $Component -Path 'edtExported' -Default $null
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
                transferScope = [string](Get-ConfigValueFromObject -Object $Component -Path 'transferScope' -Default '')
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

function Get-ItlComponentGitLocation {
    param([Parameter(Mandatory)][object]$Component)

    # A Git component without repository fields lives in the project repository.
    # A declared remote never falls back to the project repository: its HEAD
    # would be recorded as the identity of unrelated source.
    $binding = Get-ItlComponentSourceBinding -Component $Component
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $root = $projectRoot
    if ($binding.repositoryPath) {
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$binding.repositoryPath)).TrimEnd('\', '/')
    } elseif ($binding.repository) {
        $root = ''
        if (Test-Path -LiteralPath $binding.repository -PathType Container -ErrorAction SilentlyContinue) {
            $root = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$binding.repository)).TrimEnd('\', '/')
        }
    }

    $scopePaths = @()
    if ($root) {
        foreach ($path in @($Component.paths)) {
            # Component paths are project-relative. When they lie outside the
            # component repository, they are relative to that repository.
            $full = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$path)).TrimEnd('\', '/')
            $relative = [string]$path
            if ($full -ieq $root) {
                $relative = '.'
            } elseif ($full.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                $relative = $full.Substring($root.Length + 1)
            }
            $relative = $relative.Replace('\', '/')
            while ($relative.StartsWith('./')) { $relative = $relative.Substring(2) }
            $relative = $relative.TrimEnd('/')
            $scopePaths += $(if ($relative) { $relative } else { '.' })
        }
    }
    [pscustomobject][ordered]@{
        root = $root
        owner = $(if ($root -and $root -ieq $projectRoot) { 'project' } else { 'external' })
        scopePaths = @($scopePaths | Select-Object -Unique)
        available = [bool]($root -and (Test-Path -LiteralPath (Join-Path $root '.git')))
    }
}

function Test-ItlExactGitCommitId {
    param([string]$Commit)
    return [bool]($Commit -match '^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})$')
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
        repositoryOwner = ''
        scopePaths = @()
        pinnedCommit = ''
        pinStatus = 'not-applicable'
    }

    if ($binding.provider -eq 'git') {
        $location = Get-ItlComponentGitLocation -Component $component
        $plan.repositoryPath = [string]$location.root
        $plan.repositoryOwner = [string]$location.owner
        $plan.scopePaths = @($location.scopePaths)
        $plan.pinnedCommit = [string]$binding.commit
        if (-not $location.available) {
            $plan.status = 'unavailable'
            $plan.sourceIdentityStatus = 'repository-not-local'
        } else {
            $plan.commit = ([string](Get-GitOutputAt -Root $location.root -Arguments @('rev-parse', '--verify', 'HEAD'))).Trim()
            $plan.sourceIdentityStatus = 'exact'
            foreach ($scopePath in $location.scopePaths) {
                if ($scopePath -ne '.' -and @(Get-GitPathListAt -Root $location.root -Arguments @('ls-tree', '-z', '--name-only', $plan.commit, '--', $scopePath)).Count -eq 0) {
                    $plan.sourceIdentityStatus = 'path-not-in-commit'
                }
            }
            if ($plan.sourceIdentityStatus -eq 'exact') {
                $pathSpecs = @($location.scopePaths | ForEach-Object { ':(literal)' + $_ })
                $changes = @(Get-GitPathListAt -Root $location.root -CheckFileScan -Arguments (@('status', '--porcelain=v1', '-z', '--untracked-files=all', '--') + $pathSpecs))
                if ($changes.Count -gt 0) { $plan.sourceIdentityStatus = 'modified' }
            }
            if ($plan.sourceIdentityStatus -ne 'exact') { $plan.status = 'blocked' }
        }

        if ($location.owner -eq 'project') {
            # The project commit already fixes this source. A pin stored inside
            # the same commit could never equal it.
            $plan.pinStatus = $(if ($binding.commit) { 'unsupported' } else { 'project-commit' })
        } elseif (-not $binding.commit) {
            $plan.pinStatus = 'unpinned'
        } elseif (-not (Test-ItlExactGitCommitId -Commit $binding.commit)) {
            $plan.pinStatus = 'invalid'
        } elseif (-not $plan.commit) {
            $plan.pinStatus = 'unverified'
        } else {
            $plan.pinStatus = $(if ($binding.commit -ieq $plan.commit) { 'matched' } else { 'mismatch' })
        }
    } elseif ($binding.provider -eq 'onec-storage') {
        $plan.sourceIdentityStatus = 'storage-context'
    } elseif ($binding.provider -eq 'local') {
        $plan.sourceIdentityStatus = 'local-unpinned'
    }

    [pscustomobject]$plan
}

function Assert-ItlComponentGitPlanExact {
    param([Parameter(Mandatory)][object]$Plan)

    $id = [string]$Plan.componentId
    switch ([string]$Plan.sourceIdentityStatus) {
        'exact' { return }
        'modified' { throw "ITL_COMPONENT_GIT_SOURCE_MODIFIED: component '$id' has uncommitted changes in '$($Plan.repositoryPath)' under: $(@($Plan.scopePaths) -join ', '). Commit them in that repository, then repeat the action." }
        'path-not-in-commit' { throw "ITL_COMPONENT_GIT_PATH_NOT_COMMITTED: commit '$($Plan.commit)' in '$($Plan.repositoryPath)' does not contain every path of component '$id': $(@($Plan.scopePaths) -join ', '). Commit the source or correct the component paths, then repeat the action." }
        default { throw "ITL_COMPONENT_GIT_SOURCE_UNAVAILABLE: no local Git repository is available for component '$id'. Clone it and set its repositoryPath in .agent-1c/project.json, then repeat the action." }
    }
}

function Get-ItlComponentReceiptPath {
    param([Parameter(Mandatory)][string]$ComponentId)
    # Installed projects already ignore .agent-1c/runtime/. Only '/' of the
    # allowed id characters is unsafe in a file name; the mapping stays unique.
    return (Join-Path $script:ProjectRoot ('.agent-1c/runtime/component-delivery/' + $ComponentId.Replace('/', '%2F') + '.json'))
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
    Assert-ItlComponentGitPlanExact -Plan $plan

    $receiptPath = Get-ItlComponentReceiptPath -ComponentId $plan.componentId
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $receiptPath) | Out-Null
    $receipt = [ordered]@{
        schemaVersion = 1
        kind = 'itl-component-git-delivery'
        componentId = [string]$plan.componentId
        provider = 'git'
        repositoryPath = [string]$plan.repositoryPath
        repositoryOwner = [string]$plan.repositoryOwner
        sourcePath = [string]$plan.sourcePath
        scopePaths = @($plan.scopePaths)
        commit = [string]$plan.commit
        sourceIdentityStatus = 'exact'
        pinStatus = [string]$plan.pinStatus
        storageTransferAllowed = $false
        status = 'prepared'
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
    }
    $previous = Read-ItlComponentReceipt -ComponentId $plan.componentId
    $publication = Get-ConfigValueFromObject -Object $previous -Path 'publication' -Default $null
    if ($null -ne $publication -and [string](Get-ConfigValueFromObject -Object $publication -Path 'commit' -Default '') -ieq $plan.commit) {
        # Preparing the same commit again does not unpublish it.
        $receipt.publication = $publication
    }
    Write-Utf8TextAtomic -Path $receiptPath -Value (($receipt | ConvertTo-Json -Depth 12) + "`n")
    $receiptSha256 = (Get-FileHash -LiteralPath $receiptPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $receipt.receiptPath = $receiptPath
    $receipt.receiptSha256 = $receiptSha256
    [pscustomobject]$receipt
}

function Protect-ItlGitRemoteText {
    param([string]$Text)
    # Git repeats the remote address in its messages; an address may embed a login.
    return [regex]::Replace([string]$Text, '(?i)([a-z][a-z0-9+.-]*://)[^/@\s]+@', '$1')
}

function Invoke-ItlComponentGitNetwork {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Arguments,
        [ValidateRange(1, 7200)][int]$TimeoutSeconds = 300
    )

    # A hidden credential prompt would look like a hang, so Git must fail instead.
    $previous = @{}
    $quiet = @{ GIT_TERMINAL_PROMPT = '0'; GCM_INTERACTIVE = 'Never' }
    try {
        foreach ($name in $quiet.Keys) {
            $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, $quiet[$name], 'Process')
        }
        return Invoke-ItlNativeProcessCapture -FilePath 'git.exe' `
            -Arguments (@('-c', 'core.quotepath=false', '--no-pager', '-C', [IO.Path]::GetFullPath($Root)) + $Arguments) `
            -WorkingDirectory $Root -TimeoutSeconds $TimeoutSeconds -OnWait { } -OnTimeout {
                param($process)
                Stop-ItlUiToolProcessTree -Process $process
            }
    } finally {
        foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
    }
}

function Test-ItlComponentGitCheck {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string[]]$Arguments)
    # Windows PowerShell turns suppressed native stderr into a terminating error,
    # so a negative answer of a quiet Git check needs the process helper.
    return ((Invoke-ItlNativeProcessCapture -FilePath 'git.exe' -Arguments (@('-C', $Root) + $Arguments) -WorkingDirectory $Root).exitCode -eq 0)
}

function Read-ItlComponentReceipt {
    param([Parameter(Mandatory)][string]$ComponentId)
    $path = Get-ItlComponentReceiptPath -ComponentId $ComponentId
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return (Read-Utf8Text -Path $path | ConvertFrom-Json)
}

function Get-ItlComponentRemoteCommit {
    param([string]$Root, [string]$Remote, [string]$Branch)

    $result = Invoke-ItlComponentGitNetwork -Root $Root -Arguments @('ls-remote', '--heads', $Remote, "refs/heads/$Branch") -TimeoutSeconds 120
    if ($result.exitCode -ne 0) {
        throw "ITL_COMPONENT_REMOTE_UNAVAILABLE: remote '$Remote' did not answer: $((Protect-ItlGitRemoteText -Text $result.stderr).Trim()). The local commit and its receipt are preserved; restore access and repeat the same command."
    }
    foreach ($line in @($result.stdout -split "`r?`n")) {
        $fields = @($line -split "`t")
        if ($fields.Count -eq 2 -and $fields[1] -ceq "refs/heads/$Branch") { return $fields[0].Trim() }
    }
    return ''
}

function Get-ItlComponentMergeRequestUrl {
    param([string]$RemoteUrl, [string]$SourceBranch, [string]$TargetBranch)

    $address = (Protect-ItlGitRemoteText -Text $RemoteUrl) -replace '\.git/?$', ''
    if ($address -match '^(?:ssh://)?(?:[^@/\s]+@)?(?<host>[^/:\s]+)(?::\d+/|:|/)(?<path>[^\\]+)$' -and $address -notmatch '^(?i)(?:https?|file)://' -and $address -notmatch '^[A-Za-z]:') {
        $address = "https://$($Matches.host)/$($Matches.path)"
    }
    if ($address -notmatch '^(?i)https?://') { return '' }
    return "$address/-/merge_requests/new?merge_request%5Bsource_branch%5D=$([Uri]::EscapeDataString($SourceBranch))&merge_request%5Btarget_branch%5D=$([Uri]::EscapeDataString($TargetBranch))"
}

function Publish-ItlComponentGitCommit {
    param(
        [string]$ComponentId = '',
        [string]$Path = '',
        [string]$Remote = '',
        [string]$RemoteBranch = '',
        [string]$MergeRequestTarget = '',
        [switch]$Confirmed
    )

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $Path
    $id = [string]$plan.componentId
    if ($plan.provider -ne 'git') {
        throw "ITL_COMPONENT_DELIVERY_PROVIDER: only git components are pushed. Component '$id' uses provider '$($plan.provider)'; see component-delivery-report -ComponentId $id."
    }
    Assert-ItlComponentGitPlanExact -Plan $plan
    $receipt = Read-ItlComponentReceipt -ComponentId $id
    if ([string](Get-ConfigValueFromObject -Object $receipt -Path 'commit' -Default '') -ine $plan.commit) {
        throw "ITL_COMPONENT_NOT_PREPARED: commit '$($plan.commit)' of component '$id' has no delivery receipt. Run component-delivery-prepare -ComponentId $id, then repeat the action."
    }

    $root = [string]$plan.repositoryPath
    $commit = [string]$plan.commit
    if (-not $Remote) { $Remote = 'origin' }
    # Only a configured remote name is accepted: a pasted address could send the source elsewhere.
    if (@(Get-GitOutputAt -Root $root -Arguments @('remote')) -cnotcontains $Remote) {
        throw "ITL_COMPONENT_REMOTE_NOT_CONFIGURED: repository '$root' has no remote '$Remote'. Add it with git remote add, or pass -ComponentRemote with an existing name. The commit stays available locally."
    }
    $remoteUrl = ([string](Get-GitOutputAt -Root $root -Arguments @('remote', 'get-url', '--push', $Remote))).Trim()
    $currentBranch = ([string](Get-GitOutputAt -Root $root -Arguments @('branch', '--show-current'))).Trim()
    if (-not $RemoteBranch) {
        $mainBranches = @([string](Resolve-ItlProjectComponent -ComponentId $id).ref, 'master', 'main') | Where-Object { $_ }
        if (-not $currentBranch -or $mainBranches -contains $currentBranch) {
            throw "ITL_COMPONENT_REMOTE_BRANCH_REQUIRED: '$root' is $(if ($currentBranch) { "on the main branch '$currentBranch'" } else { 'not on a branch' }), so the target must be named explicitly. Repeat the action with -ComponentRemoteBranch <task branch>."
        }
        $RemoteBranch = $currentBranch
    }
    if (-not (Test-ItlComponentGitCheck -Root $root -Arguments @('check-ref-format', "refs/heads/$RemoteBranch"))) { throw "ITL_COMPONENT_REMOTE_BRANCH_INVALID: '$RemoteBranch' is not a branch name. Pass a valid name in -ComponentRemoteBranch." }
    if ($MergeRequestTarget -and $MergeRequestTarget -ceq $RemoteBranch) {
        throw "ITL_COMPONENT_MERGE_REQUEST_TARGET: source and target branch are both '$RemoteBranch'. Push to a task branch with -ComponentRemoteBranch."
    }

    $result = [ordered]@{
        schemaVersion = 1
        componentId = $id
        repositoryPath = $root
        repositoryOwner = [string]$plan.repositoryOwner
        remote = $Remote
        remoteUrl = Protect-ItlGitRemoteText -Text $remoteUrl
        branch = $RemoteBranch
        commit = $commit
        status = 'authorization-required'
        pushed = $false
        mergeRequest = [ordered]@{ status = $(if ($MergeRequestTarget) { 'not-requested' } else { 'not-required' }); target = $MergeRequestTarget; url = '' }
        nextAction = 'Show the user the remote, branch and commit. After their consent repeat the command with -ConfirmComponentPush. No network was used.'
    }
    if ($plan.repositoryOwner -eq 'project') {
        $result.scopeNote = 'The component lives in the project repository, so the push carries every commit of the project branch, including other components.'
    }
    if (-not $Confirmed) { return [pscustomobject]$result }

    $remoteCommit = Get-ItlComponentRemoteCommit -Root $root -Remote $Remote -Branch $RemoteBranch
    $contains = {
        param([string]$Candidate)
        if ($Candidate -ieq $commit) { return $true }
        if (-not $Candidate) { return $false }
        if (-not (Test-ItlComponentGitCheck -Root $root -Arguments @('cat-file', '-e', "$Candidate^{commit}"))) {
            $fetch = Invoke-ItlComponentGitNetwork -Root $root -Arguments @('fetch', '--no-tags', $Remote, "refs/heads/$RemoteBranch")
            if ($fetch.exitCode -ne 0) { throw "ITL_COMPONENT_REMOTE_UNAVAILABLE: branch '$RemoteBranch' of '$Remote' could not be read: $((Protect-ItlGitRemoteText -Text $fetch.stderr).Trim()). Nothing was pushed; repeat the same command." }
        }
        return (Test-ItlComponentGitCheck -Root $root -Arguments @('merge-base', '--is-ancestor', $commit, $Candidate))
    }
    if (& $contains $remoteCommit) {
        # An earlier push arrived although its answer was lost.
        $result.status = 'published'
    } else {
        if ($remoteCommit) {
            if (-not (Test-ItlComponentGitCheck -Root $root -Arguments @('merge-base', '--is-ancestor', $remoteCommit, $commit))) {
                throw "ITL_COMPONENT_PUSH_DIVERGED: branch '$RemoteBranch' of '$Remote' contains commit '$remoteCommit' that component '$id' does not include. Nothing was pushed. Merge it in '$root', check the component, run component-delivery-prepare -ComponentId $id and repeat; or name another -ComponentRemoteBranch."
            }
        }
        $pushOptions = @()
        if ($MergeRequestTarget) { $pushOptions = @('-o', 'merge_request.create', '-o', "merge_request.target=$MergeRequestTarget") }
        $refSpec = "${commit}:refs/heads/$RemoteBranch"
        $push = Invoke-ItlComponentGitNetwork -Root $root -Arguments (@('push') + $pushOptions + @($Remote, $refSpec)) -TimeoutSeconds 1800
        if ($push.exitCode -ne 0 -and $pushOptions.Count -gt 0 -and $push.stderr -match 'does not support push options') {
            $pushOptions = @()
            $push = Invoke-ItlComponentGitNetwork -Root $root -Arguments @('push', $Remote, $refSpec) -TimeoutSeconds 1800
        }
        # The remote ref, not the exit code, proves delivery.
        if (-not (& $contains (Get-ItlComponentRemoteCommit -Root $root -Remote $Remote -Branch $RemoteBranch))) {
            throw "ITL_COMPONENT_PUSH_FAILED: '$Remote' did not accept commit '$commit' into '$RemoteBranch': $((Protect-ItlGitRemoteText -Text $push.stderr).Trim()). The local commit and receipt are preserved. Remove the reported cause and repeat the same command."
        }
        $result.status = 'published'
        $result.pushed = $true
        if ($pushOptions.Count -gt 0) {
            $result.mergeRequest.status = 'requested'
            $url = [regex]::Match([string]$push.stderr, 'https?://\S+/merge_requests/\d+\S*')
            if ($url.Success) { $result.mergeRequest.status = 'open'; $result.mergeRequest.url = $url.Value }
        }
    }
    $result.nextAction = ''
    if ($MergeRequestTarget -and $result.mergeRequest.status -ne 'open') {
        $recorded = Get-ConfigValueFromObject -Object $receipt -Path 'publication.mergeRequest' -Default $null
        if ([string](Get-ConfigValueFromObject -Object $recorded -Path 'status' -Default '') -eq 'open' -and [string](Get-ConfigValueFromObject -Object $recorded -Path 'target' -Default '') -ceq $MergeRequestTarget) {
            $result.mergeRequest = $recorded
        } else {
            # A push options reply is the only proof of a merge request available here.
            if (-not $result.mergeRequest.url) { $result.mergeRequest.url = Get-ItlComponentMergeRequestUrl -RemoteUrl $remoteUrl -SourceBranch $RemoteBranch -TargetBranch $MergeRequestTarget }
            if ($result.mergeRequest.status -ne 'requested') { $result.mergeRequest.status = 'manual' }
            $result.nextAction = "The commit is published. Check in the Git service whether a merge request from '$RemoteBranch' to '$MergeRequestTarget' exists$(if ($result.mergeRequest.url) { "; if not, create it at $($result.mergeRequest.url)" } else { ' and create it if needed' })."
        }
    }
    $publication = [ordered]@{ status = 'published'; remote = $Remote; remoteUrl = $result.remoteUrl; branch = $RemoteBranch; commit = $commit; mergeRequest = $result.mergeRequest; confirmedAtUtc = [DateTime]::UtcNow.ToString('o') }
    $receipt | Add-Member -NotePropertyName 'publication' -NotePropertyValue ([pscustomobject]$publication) -Force
    Write-Utf8TextAtomic -Path (Get-ItlComponentReceiptPath -ComponentId $id) -Value (($receipt | ConvertTo-Json -Depth 12) + "`n")
    return [pscustomobject]$result
}

function Test-ItlDeclaredComponents {
    return (@(Get-ConfigValue -Path 'components' -Default @()).Count -gt 0)
}

function Get-ItlPrimaryComponent {
    # Storage, seed and refresh commands work with one 1C contour: src/cf and
    # the project-level infobase and repository settings.
    $primaryPath = [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot (Get-ExportPath))).TrimEnd('\', '/')
    $matches = @(Get-ItlProjectComponents | Where-Object {
        $owns = $false
        foreach ($root in @(Get-ItlComponentAbsolutePaths -Component $_)) {
            $root = $root.TrimEnd('\', '/')
            if ($primaryPath -ieq $root -or $primaryPath.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { $owns = $true }
        }
        $owns
    })
    if ($matches.Count -gt 1) {
        throw "ITL_COMPONENT_AMBIGUOUS: '$(Get-ExportPath)' belongs to multiple components: $(@($matches | ForEach-Object { $_.componentId }) -join ', '). Give each component separate paths in .agent-1c/project.json."
    }
    if ($matches.Count -eq 0) { return $null }
    return $matches[0]
}

function Get-ItlConfigurationSourceMode {
    # The mode of the configuration in src/cf, the only one a branch can load.
    $primary = $(if (Test-ItlDeclaredComponents) { Get-ItlPrimaryComponent })
    if ($null -ne $primary) { return [string]$primary.sourceMode }
    return (ConvertTo-ItlConfigurationSourceMode -Value ([string](Get-ConfigValue -Path 'sourceMode' -Default '')))
}

function Set-ItlConfigurationSourceMode {
    param([Parameter(Mandatory)][ValidateSet('edit', 'reference', 'base-only')][string]$Mode)

    if ((Get-ItlConfigurationSourceMode) -ceq $Mode) { return }
    $config = Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json
    $owner = $config
    $primary = $(if (Test-ItlDeclaredComponents) { Get-ItlPrimaryComponent })
    if ($null -ne $primary) {
        $owner = @($config.components | Where-Object { (Get-ItlComponentDeclaration -Component $_).componentId -ceq $primary.componentId })[0]
    }
    # Absence means edit, so an ordinary project keeps its former file. The mode
    # of a project that got components later has only one place.
    $config.PSObject.Properties.Remove('sourceMode')
    if ($Mode -ceq 'edit') { $owner.PSObject.Properties.Remove('sourceMode') }
    else { $owner | Add-Member -NotePropertyName 'sourceMode' -NotePropertyValue $Mode -Force }
    Write-Utf8TextAtomic -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 64) + [Environment]::NewLine)
    Read-ProjectConfig
}

function Assert-ItlConfigurationWritable {
    # Only an edited configuration is ever loaded back, exported or transferred.
    param([Parameter(Mandatory)][string]$Operation)

    $mode = Get-ItlConfigurationSourceMode
    if ($mode -ceq 'edit') { return }
    $primary = $(if (Test-ItlDeclaredComponents) { Get-ItlPrimaryComponent })
    $id = $(if ($null -ne $primary) { $primary.componentId } else { 'onec-main' })
    $usage = 'only as a base'
    $step = 'create a branch with new-dev-branch in the main project folder'
    if ($mode -ceq 'reference') {
        $usage = 'only for reading'
        $step = 'run component-set with { "components": [ { "componentId": "' + $id + '", "sourceMode": null } ] }'
    }
    throw "ITL_CONFIGURATION_READ_ONLY: '$Operation' would change or hand over the configuration, and this project uses it $usage. Nothing was changed. Ask the user whether to develop the configuration itself; then $step and repeat the command."
}

function Get-ItlComponentRepositoryKeys {
    # The main configuration keeps the settings of the project, so the storage
    # commands read what they always did. Any other component has its own keys.
    param([Parameter(Mandatory)][string]$ComponentId)

    $primary = Get-ItlPrimaryComponent
    $prefix = $(if ($null -ne $primary -and $primary.componentId -ceq $ComponentId) { '' } else { 'COMPONENT_' + [regex]::Replace($ComponentId.ToUpperInvariant(), '[^A-Z0-9]', '_') + '_' })
    return [pscustomobject]@{ path = "${prefix}REPOSITORY_PATH"; user = "${prefix}REPOSITORY_USER"; password = "${prefix}REPOSITORY_PASSWORD" }
}

function Save-ItlComponentRepository {
    param([Parameter(Mandatory)][string]$ComponentId, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$User, [AllowEmptyString()][string]$Password = '')

    $keys = Get-ItlComponentRepositoryKeys -ComponentId $ComponentId
    foreach ($other in @(Get-ItlProjectComponents | Where-Object { $_.componentId -cne $ComponentId })) {
        if ((Get-ItlComponentRepositoryKeys -ComponentId $other.componentId).path -ceq $keys.path) {
            throw "ITL_COMPONENT_REPOSITORY_KEY: components '$ComponentId' and '$($other.componentId)' would share the setting $($keys.path). Give one of them another id. Nothing was changed."
        }
    }
    Set-DotEnvValues -Values @{ $keys.path = $Path; $keys.user = $User; $keys.password = $Password }
    Import-DotEnv -Path (Join-Path $script:ProjectRoot '.dev.env') -Overwrite
}

function Get-ItlStorageRouteProblem {
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    if ($Component.sourceProvider -ne 'onec-storage') {
        return "ITL_COMPONENT_STORAGE_PROVIDER: component '$id' uses provider '$($Component.sourceProvider)'; storage commands are allowed only for onec-storage components. See component-delivery-report -ComponentId $id for its own route."
    }
    $primary = Get-ItlPrimaryComponent
    if ($null -eq $primary -or $primary.componentId -cne $id) {
        if ($Component.kind -ceq 'onec-extension') {
            return "ITL_COMPONENT_STORAGE_CONTOUR: extension component '$id' is transferred from its own extension branch, not from this one. Nothing was changed. Create or open that branch with new-extension-dev-branch, change the extension there and repeat the command."
        }
        $own = [string](Get-EnvValue -Name (Get-ItlComponentRepositoryKeys -ComponentId $id).path -Default '')
        return "ITL_COMPONENT_STORAGE_CONTOUR: storage commands use '$(Get-ExportPath)' and the project repository, which do not belong to component '$id'. Deliver this component in Designer against its own repository$(if ($own) { " '$own'" }); the other components keep their routes."
    }
    $configured = [string](Get-Setting -EnvName 'REPOSITORY_PATH' -ConfigName 'repositoryPath' -Default '')
    $declared = [string]$Component.repositoryPath
    if ($configured -and $declared -and $configured.Replace('/', '\').TrimEnd('\') -ine $declared.Replace('/', '\').TrimEnd('\')) {
        return "ITL_COMPONENT_STORAGE_REPOSITORY_MISMATCH: component '$id' declares repository '$declared', but the project is connected to '$configured'. Correct the component repositoryPath or REPOSITORY_PATH, then repeat the action."
    }
    return ''
}

function Assert-ItlStorageComponentRoute {
    param([string]$ComponentId = '')

    Assert-ItlConfigurationWritable -Operation 'configuration repository transfer'
    # Projects without declared components keep the project-level setting.
    if (-not (Test-ItlDeclaredComponents)) {
        if ($ComponentId) { Resolve-ItlProjectComponent -ComponentId $ComponentId | Out-Null }
        return
    }
    $component = $(if ($ComponentId) { Resolve-ItlProjectComponent -ComponentId $ComponentId } else { Get-ItlPrimaryComponent })
    if ($null -eq $component) {
        throw "ITL_COMPONENT_STORAGE_CONTOUR: no declared component owns '$(Get-ExportPath)', the only source path of storage commands. See component-delivery-report for the available routes."
    }
    $problem = Get-ItlStorageRouteProblem -Component $component
    if ($problem) { throw $problem }
}

function Get-ItlGitComponentDeliveryReport {
    param([Parameter(Mandatory)][object]$Component)

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $Component.componentId
    $id = [string]$plan.componentId
    $receipt = Read-ItlComponentReceipt -ComponentId $id
    $preparedCommit = [string](Get-ConfigValueFromObject -Object $receipt -Path 'commit' -Default '')
    # No remote is contacted here: this is the last confirmed push of this exact commit.
    $publication = Get-ConfigValueFromObject -Object $receipt -Path 'publication' -Default $null
    if ($null -eq $publication -or [string](Get-ConfigValueFromObject -Object $publication -Path 'commit' -Default '') -ine $plan.commit) {
        $publication = [ordered]@{ status = 'not-published' }
    }
    $status = 'prepared'
    $nextAction = ''
    if ($plan.status -eq 'unavailable') {
        $status = 'unavailable'
        $nextAction = 'Clone the repository and set repositoryPath of the component.'
    } elseif ($plan.status -eq 'blocked') {
        $status = 'blocked'
        $nextAction = "Commit the component source in '$($plan.repositoryPath)', then run component-delivery-prepare -ComponentId $id."
    } elseif ($preparedCommit -ine $plan.commit) {
        $status = $(if ($preparedCommit) { 'stale' } else { 'not-prepared' })
        $nextAction = "Run component-delivery-prepare -ComponentId $id."
    } elseif ($plan.pinStatus -in @('unpinned', 'invalid', 'mismatch')) {
        $nextAction = "Run component-pin -ComponentId $id."
    } elseif ($plan.pinStatus -eq 'unsupported') {
        $nextAction = 'Remove the commit field of the component; the project commit identifies it.'
    }
    return [ordered]@{
        status = $status
        nextAction = $nextAction
        git = [ordered]@{
            repository = [string]$Component.repository
            repositoryPath = [string]$plan.repositoryPath
            repositoryOwner = [string]$plan.repositoryOwner
            scopePaths = @($plan.scopePaths)
            commit = [string]$plan.commit
            sourceIdentityStatus = [string]$plan.sourceIdentityStatus
            preparedCommit = $preparedCommit
            pinnedCommit = [string]$plan.pinnedCommit
            pinStatus = [string]$plan.pinStatus
            publication = $publication
        }
    }
}

function Get-ItlStorageComponentDeliveryReport {
    param([Parameter(Mandatory)][object]$Component)

    $state = $null
    if ($Component.kind -ceq 'onec-extension') {
        # The branch that develops this extension also transfers it.
        try { $state = Read-DevBranchState -Name $DevBranchName } catch { $state = $null }
        if ($null -ne $state -and ((Get-DevBranchKind -State $state) -cne 'extension' -or -not (Get-StateValue -State $state -Name 'extensionName' -Default '') -or
            -not (Test-ItlComponentOwnsPath -Component $Component -ProjectPath (Get-DevBranchExtensionExportPath -State $state)))) { $state = $null }
    }
    if ($null -eq $state) {
        if (-not $Component.legacy) {
            $problem = Get-ItlStorageRouteProblem -Component $Component
            if ($problem) { return [ordered]@{ status = 'blocked'; nextAction = $problem } }
        }
        $state = Read-DevBranchState -Name $DevBranchName
        if ((Get-DevBranchKind -State $state) -ne 'configuration') {
            return [ordered]@{ status = 'other-branch'; nextAction = 'This extension branch transfers only its extension. Open a configuration branch for this component.' }
        }
    }
    # The transfer record of the branch remains the only owner of this state.
    $record = Get-RepositoryTransferRecord -State $state
    $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default 'not-started')
    $transfer = [ordered]@{ branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default ''); stage = $stage }
    foreach ($name in @('mode', 'baseVersion', 'committedVersion', 'masterCommit', 'cfSha256', 'lastError')) {
        $transfer[$name] = Get-RepositoryTransferValue -Record $record -Name $name -Default ''
    }
    $transfer['objects'] = @(Get-RepositoryTransferValue -Record $record -Name 'objects' -Default @())
    $transferHead = [string](Get-RepositoryTransferValue -Record $record -Name 'head' -Default '')
    $transfer['sourceCommit'] = $transferHead
    $transfer['sourceIsCurrentHead'] = [bool]($transferHead -and $transferHead -ieq (Get-CurrentCommit))
    $nextAction = [string](Get-RepositoryTransferValue -Record $record -Name 'nextAction' -Default '')
    if ($stage -in @('not-started', 'cancelled')) {
        $nextAction = 'After a current check and result export, run repository-transfer -RepositoryTransferStep prepare.'
    }
    return [ordered]@{ status = $stage; nextAction = $nextAction; storage = $transfer }
}

function Get-ItlComponentDeliveryReport {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $components = $(if ($ComponentId -or $Path) { @(Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path) } else { @(Get-ItlProjectComponents) })
    $reports = @(foreach ($component in $components) {
        $report = [ordered]@{
            componentId = [string]$component.componentId
            kind = [string]$component.kind
            provider = [string]$component.sourceProvider
            paths = @($component.paths)
        }
        # One unreadable component must not hide the state of the others.
        try {
            $details = switch ([string]$component.sourceProvider) {
                'git' { Get-ItlGitComponentDeliveryReport -Component $component }
                'onec-storage' { Get-ItlStorageComponentDeliveryReport -Component $component }
                default { [ordered]@{ status = 'no-delivery-route'; nextAction = 'A local source has no delivery target. Set sourceProvider to git or onec-storage before a release.' } }
            }
        } catch {
            $details = [ordered]@{ status = 'unavailable'; nextAction = $_.Exception.Message }
        }
        foreach ($name in $details.Keys) { $report[$name] = $details[$name] }
        [pscustomobject]$report
    })
    [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-component-delivery-report'
        projectRoot = $script:ProjectRoot
        components = $reports
    }
}

function Get-ItlProjectComponentProducts {
    # Registry product of every component of this project, by component id.
    $components = @(Get-ItlProjectComponents)
    $binding = Get-ConfigValue -Path 'productProject' -Default $null
    if (-not (Test-ItlDeclaredComponents)) {
        return [ordered]@{ ([string]$components[0].componentId) = [pscustomobject]@{ binding = $binding; source = 'project'; appliesTo = @() } }
    }
    return (Resolve-ItlComponentProducts -Components $components -ProjectBinding $binding -PrimaryPath (Get-ExportPath) `
        -ExtensionsPath ([string](Get-ConfigValue -Path 'extensionsPath' -Default 'src/cfe')) -Auxiliary @(Get-AuxiliaryContourDefinitions))
}

function ConvertTo-ItlComponentProductSummary {
    param([Parameter(Mandatory)][string]$ComponentId, [Parameter(Mandatory)][object]$Product)
    return [pscustomobject][ordered]@{
        componentId = $ComponentId
        source = $(if ($Product.binding) { [string]$Product.source } else { 'local' })
        projectId = [string](Get-ConfigValueFromObject -Object $Product.binding -Path 'projectId' -Default '')
        productId = [string](Get-ConfigValueFromObject -Object $Product.binding -Path 'productId' -Default '')
        profileId = [string](Get-ConfigValueFromObject -Object $Product.binding -Path 'profileId' -Default '')
        appliesTo = @($Product.appliesTo)
    }
}

function Read-ItlRequestedComponents {
    param([string]$Path, [switch]$WithRemoved)

    if (-not $Path) { return }
    $full = Resolve-ProjectPath $Path
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "ITL_COMPONENTS_FILE: '$full' was not found. Pass -ProjectComponentsPath with an existing JSON file." }
    try { $document = Read-Utf8Text -Path $full | ConvertFrom-Json -ErrorAction Stop }
    catch { throw "ITL_COMPONENTS_FILE: '$full' is not valid JSON: $($_.Exception.Message)" }
    $components = @(Get-ConfigValueFromObject -Object $document -Path 'components' -Default @())
    $removed = @(@(Get-ConfigValueFromObject -Object $document -Path 'remove' -Default @()) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $expected = [string](Get-ConfigValueFromObject -Object $document -Path 'expected' -Default '')
    if ($WithRemoved -and $removed.Count) { return [pscustomobject]@{ components = $components; removed = $removed; expected = $expected } }
    if ($removed.Count) { throw "ITL_COMPONENTS_FILE: 'remove' in '$full' is accepted only by component-set." }
    if ($components.Count -eq 0) { throw "ITL_COMPONENTS_FILE: '$full' must be an object with a non-empty 'components' array. See references/project-components.md." }
    if ($WithRemoved) { return [pscustomobject]@{ components = $components; removed = @(); expected = $expected } }
    return $components
}

function Assert-ItlComponentsRemovable {
    # Only the description goes away, so nothing that remains may need it.
    param([string[]]$Removed, [object[]]$Declared, [object[]]$Remaining)

    $ids = @($Declared | ForEach-Object { $_.componentId })
    $primary = Get-ItlPrimaryComponent
    foreach ($id in $Removed) {
        if ($id -cnotin $ids) { throw "ITL_COMPONENT_NOT_FOUND: component '$id' is not declared, so it cannot be removed. Declared: $($ids -join ', '). Nothing was changed." }
        if ($null -ne $primary -and $primary.componentId -ceq $id -and [string](Get-ConfigValue -Path 'projectKind' -Default '') -ine 'standalone') {
            throw "ITL_COMPONENT_REMOVE_MAIN: '$id' is the main configuration of this project; its infobase and branches belong to it. Nothing was changed."
        }
        $users = @($Remaining | Where-Object { $id -cin @($_.dependencies) -or $id -cin @($_.appliesTo) } | ForEach-Object { $_.componentId })
        if ($users.Count) { throw "ITL_COMPONENT_IN_USE: '$id' is needed by $($users -join ', '). Remove them in the same request or change their dependencies and appliesTo. Nothing was changed." }
    }
    if ($Remaining.Count -eq 0) { throw 'ITL_COMPONENT_REMOVE_LAST: a project needs at least one component. Nothing was changed.' }
}

function Get-ItlComponentRequestFields {
    return @('componentId', 'id', 'displayName', 'kind', 'sourceProvider', 'path', 'paths', 'root', 'testsPath', 'artifactsPath', 'repository', 'repositoryPath',
        'remote', 'ref', 'commit', 'infoBasePath', 'sourceInfoBasePath', 'sourceServerName', 'sourceInfoBaseName', 'transferScope', 'mcpServerId', 'dependencies',
        'contour', 'build', 'test', 'package', 'artifacts', 'embed', 'edtProject', 'appliesTo', 'productProject', 'catalogMode', 'baseProductId', 'version', 'sourceMode')
}

function Merge-ItlComponentRequest {
    # A requested field replaces the declared one, null removes it. Nothing
    # else of the declaration changes.
    param([AllowNull()][object]$Current, [Parameter(Mandatory)][object]$Requested)

    $known = @(Get-ItlComponentRequestFields)
    $id = [string](Get-ConfigValueFromObject -Object $Requested -Path 'componentId' -Default (Get-ConfigValueFromObject -Object $Requested -Path 'id' -Default ''))
    $fields = @($Requested.PSObject.Properties)
    $unknown = @($fields | Where-Object { $_.Name -cnotin $known } | ForEach-Object { $_.Name })
    if ($unknown.Count) {
        throw "ITL_COMPONENT_FIELD_UNKNOWN: component '$id' has unsupported fields: $($unknown -join ', '). Supported: $($known -join ', '). Nothing was changed."
    }
    if ($null -ne $Current) {
        $owned = @{ sourceProvider = "component-provider-transition -ComponentId $id -ComponentSourceProvider <provider>"; commit = "component-pin -ComponentId $id" }
        foreach ($field in $owned.Keys) {
            if ($field -cin $fields.Name -and [string]$Requested.$field -cne [string](Get-ConfigValueFromObject -Object $Current -Path $field -Default '')) {
                throw "ITL_COMPONENT_FIELD_OWNED: '$field' of the declared component '$id' is changed only by $($owned[$field]), which checks the sources first. Remove it from the request; nothing was changed."
            }
        }
    }

    $replaced = @('componentId', 'id') + $fields.Name
    if (@($fields.Name | Where-Object { $_ -cin @('path', 'paths', 'root') }).Count) { $replaced += @('path', 'paths', 'root') }
    if ($null -ne $Requested.PSObject.Properties['productProject'] -and $null -ne $Requested.productProject) { $replaced += 'catalogMode' }
    if ([string](Get-ConfigValueFromObject -Object $Requested -Path 'catalogMode' -Default '') -ceq 'local') { $replaced += 'productProject' }
    $result = [ordered]@{ componentId = $id }
    foreach ($field in $(if ($null -ne $Current) { @($Current.PSObject.Properties) })) {
        if ($field.Name -cnotin $replaced) { $result[$field.Name] = $field.Value }
        # Keep the original order of a replaced field.
        elseif ($field.Name -cin $fields.Name -and $field.Name -cnotin @('componentId', 'id') -and $null -ne $Requested.($field.Name)) { $result[$field.Name] = $Requested.($field.Name) }
    }
    foreach ($field in $fields) {
        if ($field.Name -cin @('componentId', 'id')) { continue }
        if ($null -ne $field.Value) { $result[$field.Name] = $field.Value }
    }
    return [pscustomobject]$result
}

function New-ItlMainComponentDeclaration {
    # Declaring any component ends the implicit one, so the configuration the
    # project already has is written down with its current storage setting.
    param([AllowEmptyCollection()][object[]]$Requested = @())

    $exportPath = ConvertTo-ItlProjectRelativePath (Get-ExportPath)
    $claimed = @($Requested | ForEach-Object { Get-ItlComponentProjectPaths -Component (Get-ItlComponentDeclaration -Component $_) })
    if (@($claimed | Where-Object { Test-ItlRelativePathInside -Root $_ -Path $exportPath }).Count) { return }
    $extensions = ConvertTo-ItlProjectRelativePath ([string](Get-ConfigValue -Path 'extensionsPath' -Default 'src/cfe'))
    $paths = @($exportPath)
    if (@($claimed | Where-Object { Test-ItlRelativePathInside -Root $extensions -Path $_ }).Count -eq 0) {
        $paths += $extensions
    } else {
        $folder = Join-Path $script:ProjectRoot $extensions
        foreach ($item in $(if (Test-Path -LiteralPath $folder -PathType Container) { @(Get-ChildItem -LiteralPath $folder -Directory | Sort-Object Name) })) {
            $path = "$extensions/$($item.Name)"
            if (@($claimed | Where-Object { (Test-ItlRelativePathInside -Root $_ -Path $path) -or (Test-ItlRelativePathInside -Root $path -Path $_) }).Count -eq 0) { $paths += $path }
        }
    }
    $main = [ordered]@{
        componentId = 'onec-main'
        kind = 'onec-configuration'
        sourceProvider = $(if (Get-SourceUsesRepository) { 'onec-storage' } else { 'local' })
        paths = @($paths)
    }
    $mode = [string](Get-ConfigValue -Path 'sourceMode' -Default '')
    if ($mode) { $main['sourceMode'] = $mode }
    return [pscustomobject]$main
}

function Get-ItlComponentPreparation {
    # What is still missing before the component can be loaded or checked.
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    $isConfiguration = $Component.kind -ceq 'onec-configuration'
    # A base without sources is complete, and an extension folder is optional.
    if ($isConfiguration -and $Component.sourceMode -ceq 'base-only') { return }
    $missing = @(Get-ItlComponentProjectPaths -Component $Component | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:ProjectRoot $_)) })
    if ($missing.Count) {
        $step = $(if ($isConfiguration -and (Test-ItlComponentOwnsPath -Component $Component -ProjectPath (Get-ExportPath))) { 'dump them from the base with sync-master' } elseif ($Component.repositoryPath) { "restore the repository with component-restore -ComponentId $id" } else { 'add the sources' })
        [pscustomobject][ordered]@{ componentId = $id; code = 'sources-missing'; nextAction = "No files yet in $($missing -join ', '): $step." }
    }
    if (Test-ItlExternalFileKind -Kind $Component.kind) { return }
    if ($Component.kind -like 'onec-*') {
        $known = @(Get-AuxiliaryContourDefinitions | Where-Object {
            if ($Component.contour) { $_.name -ceq $Component.contour } else {
                (Test-ItlComponentOwnsPath -Component $Component -ProjectPath $_.configurationPath) -or
                @($_.extensions | Where-Object { Test-ItlComponentOwnsPath -Component $Component -ProjectPath $_.path }).Count -gt 0
            }
        })
        $branch = $Component.contour -ceq '@branch' -or (-not $Component.contour -and (Test-ItlComponentOwnsPath -Component $Component -ProjectPath (Get-ExportPath)))
        if (-not $branch -and $known.Count -eq 0) {
            [pscustomobject][ordered]@{ componentId = $id; code = 'infobase-missing'; nextAction = "Configure its infobase with configure-auxiliary-contour for '$($Component.path)'." }
        }
    } elseif ($Component.contour -and $Component.contour -cne '@branch' -and @(Get-AuxiliaryContourDefinitions | Where-Object { $_.name -ceq $Component.contour }).Count -eq 0) {
        [pscustomobject][ordered]@{ componentId = $id; code = 'infobase-missing'; nextAction = "Create contour '$($Component.contour)' with configure-auxiliary-contour." }
    } elseif (-not $Component.contour -and -not (Test-ItlComponentHasBuildRoute -Component $Component)) {
        [pscustomobject][ordered]@{ componentId = $id; code = 'check-missing'; nextAction = 'Declare build or test commands, otherwise its result stays unverified.' }
    }
}

function Assert-ItlComponentGraph {
    # Links and paths of a list of components, whether it is a project or a
    # composition published in the catalog.
    param([AllowEmptyCollection()][object[]]$Components = @())

    $owners = [Collections.Generic.List[object]]::new()
    foreach ($component in $components) {
        foreach ($dependency in $component.dependencies) {
            if (@($components | Where-Object { $_.componentId -ceq $dependency }).Count -ne 1) {
                throw "ITL_COMPONENT_NOT_FOUND: component '$($component.componentId)' depends on '$dependency', which is not declared. Correct dependencies or add that component in the same request."
            }
        }
        $paths = @(Get-ItlComponentProjectPaths -Component $component)
        if ($paths.Count -eq 0 -and -not $component.repositoryPath) {
            throw "ITL_COMPONENT_ROOT: component '$($component.componentId)' has no path inside the project. Use a project-relative path, or repositoryPath for an external repository."
        }
        foreach ($path in $paths) {
            foreach ($other in $owners) {
                if ($other.id -cne $component.componentId -and ((Test-ItlRelativePathInside -Root $other.path -Path $path) -or (Test-ItlRelativePathInside -Root $path -Path $other.path))) {
                    throw "ITL_COMPONENT_AMBIGUOUS: '$path' of component '$($component.componentId)' overlaps '$($other.path)' of component '$($other.id)'. A file has one owner; give them separate paths."
                }
            }
            $owners.Add([pscustomobject]@{ id = $component.componentId; path = $path })
        }
    }
    $left = @($components)
    while ($left.Count) {
        $names = @($left | ForEach-Object { $_.componentId })
        $next = @($left | Where-Object { @($_.dependencies | Where-Object { $_ -cin $names }).Count })
        if ($next.Count -eq $left.Count) { throw "ITL_COMPONENT_DEPENDENCY_CYCLE: these components depend on each other: $($names -join ', '). Remove one of the dependencies." }
        $left = $next
    }
}

function Assert-ItlComponentSet {
    # Everything the later owners would reject, checked before the file is written.
    $components = @(Get-ItlProjectComponents)
    Assert-ItlComponentGraph -Components $components
    # The same composition the MCP clients receive.
    . Import-ItlProductProject
    if (-not (Test-Path -LiteralPath 'Function:\Get-ItlProjectComposition')) { . (Join-Path $PSScriptRoot 'agent-1c.project-composition.ps1') }
    Get-ItlProjectComposition -Project $script:Config -Auxiliary @(Get-AuxiliaryContourDefinitions) | Out-Null
    return $components
}

function Set-ItlProjectComponentDeclarations {
    param([string]$Path, [switch]$Preview)

    if (-not $Path) {
        throw 'ITL_COMPONENT_SET_INPUT: pass -ProjectComponentsPath with a JSON file such as { "components": [ { "componentId": "api", "kind": "service", "path": "services/api" } ] }. Listed fields are added or replaced, null removes a field.'
    }
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) {
        throw "ITL_COMPONENT_SET_UNINITIALIZED: '$($script:ConfigPath)' does not exist. Initialize the project first with install-agent-1c-workflow.ps1."
    }
    $request = Read-ItlRequestedComponents -Path $Path -WithRemoved
    $requested = @($request.components)
    $removed = @($request.removed)
    . Import-ItlProductProject
    $registry = 'not-used'
    foreach ($item in $requested) {
        $binding = Get-ConfigValueFromObject -Object $item -Path 'productProject' -Default $null
        if ($null -eq $binding) { continue }
        $resolved = Resolve-ItlComponentProductRequest -ComponentId ([string](Get-ConfigValueFromObject -Object $item -Path 'componentId' -Default '')) -Binding $binding
        $item.productProject = $resolved.binding
        if ($registry -cne 'unavailable') { $registry = $resolved.registry }
    }

    $bytes = [IO.File]::ReadAllBytes($script:ConfigPath)
    if ($request.expected) {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $current = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') } finally { $sha.Dispose() }
        if ($current -ine $request.expected) { throw "ITL_COMPONENT_SET_STALE: '$($script:ConfigPath)' changed after this request was prepared. Nothing was changed. Read the components again and repeat the change." }
    }
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $text = Read-Utf8Text -Path $script:ConfigPath
    $entries = [Collections.Generic.List[object]]::new()
    $names = @{}
    $changes = @()
    foreach ($entry in @(Get-ConfigValueFromObject -Object ($text | ConvertFrom-Json) -Path 'components' -Default @())) {
        $names[(Get-ItlComponentDeclaration -Component $entry).componentId] = $entries.Count
        $entries.Add($entry)
    }
    $added = @{}
    $standalone = [string](Get-ConfigValue -Path 'projectKind' -Default '') -ieq 'standalone'
    if ($entries.Count -eq 0 -and -not $standalone -and $requested.Count) {
        # The implicit configuration is changed under the id that list-components shows.
        $own = @($requested | Where-Object { [string](Get-ConfigValueFromObject -Object $_ -Path 'componentId' -Default '') -ceq 'onec-main' -and @(Get-ItlComponentPathValues -Component $_).Count -eq 0 })
        if ($own.Count -eq 1) {
            foreach ($main in @(New-ItlMainComponentDeclaration -Requested @($requested | Where-Object { $_ -ne $own[0] }))) { $names[$main.componentId] = 0; $entries.Add($main) }
        }
    }
    $merged = @(foreach ($item in $requested) {
        $id = [string](Get-ConfigValueFromObject -Object $item -Path 'componentId' -Default (Get-ConfigValueFromObject -Object $item -Path 'id' -Default ''))
        if ($added.ContainsKey($id)) { throw "ITL_COMPONENT_ID_DUPLICATE: the request lists component '$id' twice. Nothing was changed." }
        $added[$id] = $true
        Merge-ItlComponentRequest -Current $(if ($names.ContainsKey($id)) { $entries[$names[$id]] }) -Requested $item
    })
    if ($entries.Count -eq 0 -and -not $standalone) {
        foreach ($main in @(New-ItlMainComponentDeclaration -Requested $merged)) {
            if ($added.ContainsKey($main.componentId)) { throw "ITL_COMPONENT_ID_DUPLICATE: '$($main.componentId)' names the existing configuration of this project. Choose another id for the new component." }
            $entries.Add($main)
            $changes += [pscustomobject][ordered]@{ componentId = $main.componentId; change = 'declared-existing' }
        }
    }
    foreach ($item in $merged) {
        $change = 'added'
        if ($names.ContainsKey($item.componentId)) {
            $index = $names[$item.componentId]
            $change = $(if (($entries[$index] | ConvertTo-Json -Depth 64 -Compress) -ceq ($item | ConvertTo-Json -Depth 64 -Compress)) { 'unchanged' } else { 'changed' })
            $entries[$index] = $item
        } else { $entries.Add($item) }
        $changes += [pscustomobject][ordered]@{ componentId = $item.componentId; change = $change }
    }
    if ($removed.Count) {
        $both = @($removed | Where-Object { $added.ContainsKey($_) })
        if ($both.Count) { throw "ITL_COMPONENT_REMOVE_CONFLICT: the request both changes and removes $($both -join ', '). Nothing was changed." }
        $declared = @($entries | ForEach-Object { Get-ItlComponentDeclaration -Component $_ })
        Assert-ItlComponentsRemovable -Removed $removed -Declared $declared -Remaining @($declared | Where-Object { $_.componentId -cnotin $removed })
        [void]$entries.RemoveAll([Predicate[object]] { param($entry) (Get-ItlComponentDeclaration -Component $entry).componentId -cin $removed })
        $changes += @($removed | Select-Object -Unique | ForEach-Object { [pscustomobject][ordered]@{ componentId = $_; change = 'removed' } })
    }
    $changed = @($changes | Where-Object { $_.change -cne 'unchanged' }).Count -gt 0
    if ($changed) {
        Initialize-ItlJsoncRuntime
        $text = [Itl.Jsonc.Editor]::Set($text, [string[]]@('components'), (ConvertTo-Json -InputObject $entries.ToArray() -Depth 64))
    }

    # Read the result exactly as its owners will read it after the change.
    $previousConfig = $script:Config
    $previousMode = Get-ItlConfigurationSourceMode
    try {
        $script:Config = $text | ConvertFrom-Json
        $components = @(Assert-ItlComponentSet)
        if ((Get-ItlConfigurationSourceMode) -ceq 'base-only' -and $previousMode -cne 'base-only' -and (Test-Path -LiteralPath (Join-Path (Resolve-ProjectPath (Get-ExportPath)) 'Configuration.xml') -PathType Leaf)) {
            throw 'ITL_CONFIGURATION_SOURCE_MODE: this project already keeps the sources of its configuration, so base-only cannot be set for it. Use reference to forbid changing them, or create a separate project with workBase in its answers. Nothing was changed.'
        }
        $products = Get-ItlProjectComponentProducts
        # Older declarations keep opening; the next change of one names its configuration.
        foreach ($component in @($components | Where-Object { $_.componentId -cin @($merged | ForEach-Object { $_.componentId }) -and (Test-ItlDependentComponentKind -Kind $_.kind) })) {
            if (@($products[$component.componentId].appliesTo).Count -eq 0) {
                throw "ITL_COMPONENT_CONFIGURATION_REQUIRED: component '$($component.componentId)' of kind '$($component.kind)' needs a configuration to work with. Add an onec-configuration component to the same request and name it in appliesTo; sourceMode base-only needs no sources. Nothing was changed."
            }
        }
        $result = [ordered]@{
            schemaVersion = 1
            kind = 'itl-component-set'
            changes = @($changes)
            changed = $changed
            written = $false
            registryCheck = $registry
            products = @(foreach ($id in $products.Keys) { ConvertTo-ItlComponentProductSummary -ComponentId $id -Product $products[$id] })
            preparation = @(foreach ($component in @($components | Where-Object { $_.componentId -cin @($changes.componentId) })) { Get-ItlComponentPreparation -Component $component })
            configPath = [string]$script:ConfigPath
            nextAction = 'Nothing to change.'
        }
    } finally {
        $script:Config = $previousConfig
    }
    if (-not $changed) { return [pscustomobject]$result }
    if ($Preview) {
        $result.nextAction = 'The request is valid. Repeat it without -ComponentPreview to save it.'
        return [pscustomobject]$result
    }
    Write-Utf8TextAtomic -Path $script:ConfigPath -Value $(if ($hasBom) { [string][char]0xFEFF + $text } else { $text })
    Read-ProjectConfig
    $result.written = $true
    $result.nextAction = 'Finish the steps in preparation, run sync-client-mcp, then review and commit .agent-1c/project.json.'
    return [pscustomobject]$result
}

function Set-ItlComponentCommitPin {
    param(
        [string]$ComponentId = '',
        [string]$Path = ''
    )

    $plan = Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $Path
    if ($plan.provider -ne 'git') {
        throw "ITL_COMPONENT_PIN_PROVIDER: only git components record a commit. Component '$($plan.componentId)' uses provider '$($plan.provider)'."
    }
    if ($plan.repositoryOwner -eq 'project') {
        throw "ITL_COMPONENT_PIN_PROJECT_OWNED: component '$($plan.componentId)' lives in the project repository; the project commit is its exact identity. No pin is needed; remove any declared commit."
    }
    Assert-ItlComponentGitPlanExact -Plan $plan

    $changed = ([string]$plan.pinnedCommit -cne [string]$plan.commit)
    $alsoRecorded = @()
    if ($changed) {
        $config = Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json
        $entries = @(@($config.components) | Where-Object { (ConvertTo-ItlProjectComponent -Component $_).componentId -ceq $plan.componentId })
        if ($entries.Count -ne 1) {
            throw "ITL_COMPONENT_NOT_FOUND: component '$($plan.componentId)' changed in project.json while its commit was being recorded. Repeat the action."
        }
        $entries[0] | Add-Member -NotePropertyName 'commit' -NotePropertyValue ([string]$plan.commit) -Force
        # One working copy has one HEAD: the other components in it move along.
        foreach ($entry in @($config.components)) {
            $other = ConvertTo-ItlProjectComponent -Component $entry
            if ($other.componentId -ceq $plan.componentId -or $other.sourceProvider -cne 'git' -or (Get-ItlComponentGitLocation -Component $other).root -ine $plan.repositoryPath) { continue }
            $entry | Add-Member -NotePropertyName 'commit' -NotePropertyValue ([string]$plan.commit) -Force
            $alsoRecorded += $other.componentId
        }
        Write-Utf8TextAtomic -Path $script:ConfigPath -Value (($config | ConvertTo-Json -Depth 64) + [Environment]::NewLine)
        Read-ProjectConfig
    }
    [pscustomobject][ordered]@{
        schemaVersion = 1
        componentId = [string]$plan.componentId
        repositoryPath = [string]$plan.repositoryPath
        previousCommit = [string]$plan.pinnedCommit
        commit = [string]$plan.commit
        alsoRecorded = @($alsoRecorded)
        changed = $changed
        configPath = [string]$script:ConfigPath
    }
}

function Assert-ItlComponentManifestPin {
    param([Parameter(Mandatory)][object]$Plan)

    $id = [string]$Plan.componentId
    switch ([string]$Plan.pinStatus) {
        'unpinned' { throw "ITL_COMPONENT_MANIFEST_UNPINNED: Git component '$id' must declare a pinned commit before result or release. Run component-pin -ComponentId $id." }
        'invalid' { throw "ITL_COMPONENT_MANIFEST_MOVING_REF: Git component '$id' declares '$($Plan.pinnedCommit)', which is not a full commit id. Run component-pin -ComponentId $id, or record the full commit id when the repository is not available locally." }
        'mismatch' { throw "ITL_COMPONENT_GIT_COMMIT_MISMATCH: component '$id' records '$($Plan.pinnedCommit)' but repository HEAD is '$($Plan.commit)'. Run component-pin -ComponentId $id to accept HEAD, or check out the recorded commit in '$($Plan.repositoryPath)'." }
        'unsupported' { throw "ITL_COMPONENT_PROJECT_COMMIT_DECLARED: component '$id' lives in the project repository, so its declared commit cannot match the commit that contains it. Remove the commit field; the project commit is recorded instead." }
    }
}

function Get-ItlProjectComponentManifest {
    param([switch]$RequirePinnedGit)

    $entries = @()
    foreach ($component in @(Get-ItlProjectComponents)) {
        $plan = Get-ItlComponentDeliveryPlan -ComponentId $component.componentId
        $commit = ''
        $identityStatus = 'not-required'
        if ($plan.provider -eq 'git') {
            if ($RequirePinnedGit) { Assert-ItlComponentManifestPin -Plan $plan }
            $commit = [string]$plan.commit
            $identityStatus = [string]$plan.sourceIdentityStatus
            if ($plan.pinStatus -eq 'unverified') {
                # A remote repository may be unavailable. The declared commit
                # remains a usable immutable input pending local revalidation.
                $commit = [string]$plan.pinnedCommit
                $identityStatus = 'pinned-unverified'
            }
            if ($identityStatus -ne 'exact') {
                Write-Warning "Component '$($component.componentId)' source identity is '$identityStatus'; the manifest does not claim that its working files match commit '$commit'."
            }
        }
        $entries += [pscustomobject][ordered]@{
            componentId = [string]$component.componentId
            kind = [string]$component.kind
            provider = [string]$plan.provider
            repository = $(if ($plan.provider -eq 'git') { [string]$component.repository } else { '' })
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

function Get-ItlProjectInputIdentity {
    # Everything a release or CI build needs to obtain the same component set.
    # The project commit fixes every source inside the project; an external
    # repository is fixed by its declared commit.
    param([AllowNull()][object]$Manifest)

    if (-not (Test-GitHasAnyCommit) -or (Test-GitHasChanges)) {
        throw 'ITL_COMPONENT_INPUT_NOT_COMMITTED: the project has changes outside its commit, so another machine cannot reproduce them. Commit the prepared changes and repeat component-inputs.'
    }
    if ($null -eq $Manifest) { $Manifest = Get-ItlProjectComponentManifest -RequirePinnedGit 3>$null }
    $projectCommit = Get-CurrentCommit
    $projectPrefix = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $components = @(foreach ($entry in @($Manifest.components)) {
        $commit = [string]$entry.commit
        if ($entry.provider -ne 'git') {
            foreach ($path in @(Get-ItlComponentAbsolutePaths -Component (Resolve-ItlProjectComponent -ComponentId $entry.componentId))) {
                if (-not $path.StartsWith($projectPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "ITL_COMPONENT_INPUT_NOT_REPRODUCIBLE: component '$($entry.componentId)' is read from outside the project and has no commit. Move its source into the project or declare it with the git provider and pin its commit."
                }
            }
            $commit = $projectCommit
        } elseif ($entry.sourceIdentityStatus -notin @('exact', 'pinned-unverified')) {
            throw "ITL_COMPONENT_INPUT_NOT_COMMITTED: component '$($entry.componentId)' differs from commit '$commit' ($($entry.sourceIdentityStatus)). Commit it in its repository, run component-pin and repeat component-inputs."
        }
        [pscustomobject][ordered]@{
            componentId = [string]$entry.componentId
            kind = [string]$entry.kind
            provider = [string]$entry.provider
            repository = Protect-ItlGitRemoteText -Text ([string]$entry.repository)
            paths = @($entry.paths | ForEach-Object { ([string]$_).Replace('\', '/') })
            commit = $commit.ToLowerInvariant()
            sourceIdentityStatus = $(if ($entry.provider -eq 'git') { [string]$entry.sourceIdentityStatus } else { 'exact' })
        }
    })
    # Plain sorted lines give the same digest in every PowerShell version.
    $lines = @(foreach ($component in $components) {
        (@('component', $component.componentId, $component.kind, $component.provider, $component.repository, $component.commit) + $component.paths) -join "`t"
    })
    [Array]::Sort($lines, [StringComparer]::Ordinal)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes((@("project`t$projectCommit") + $lines) -join "`n")) } finally { $sha.Dispose() }
    [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-project-inputs'
        identity = [BitConverter]::ToString($digest).Replace('-', '').ToLowerInvariant()
        projectCommit = $projectCommit
        # False means that a pinned repository is not present here to be compared.
        verified = (@($components | Where-Object { $_.sourceIdentityStatus -ne 'exact' }).Count -eq 0)
        components = $components
    }
}

function Assert-ItlProjectInputIdentity {
    param([Parameter(Mandatory)][object]$Inputs, [string]$Expected = '')
    if ($Expected -and $Inputs.identity -ine $Expected.Trim()) {
        throw "ITL_COMPONENT_INPUT_MISMATCH: this checkout has input identity '$($Inputs.identity)', but '$Expected' was requested. Check out the project commit named in the release manifest, run component-restore and repeat."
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
        $context = Get-ItlProjectComponentContext -ComponentId $ComponentId -Path $Path -Repository $Repository -InfoBasePath $InfoBasePath -McpServerId $McpServerId
        $id = [string]$context.component.componentId
        $context | Add-Member -NotePropertyName 'product' -NotePropertyValue (ConvertTo-ItlComponentProductSummary -ComponentId $id -Product (Get-ItlProjectComponentProducts)[$id])
        $context | ConvertTo-Json -Depth 12
        return
    }
    $products = Get-ItlProjectComponentProducts
    [pscustomobject][ordered]@{
        projectRoot = $script:ProjectRoot
        legacyNormalized = (@(Get-ItlProjectComponents | Where-Object { $_.legacy }).Count -gt 0)
        components = @(Get-ItlProjectComponents)
        products = @(foreach ($id in $products.Keys) { ConvertTo-ItlComponentProductSummary -ComponentId $id -Product $products[$id] })
    } | ConvertTo-Json -Depth 12
}
