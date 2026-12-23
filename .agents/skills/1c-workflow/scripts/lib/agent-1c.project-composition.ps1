# ITL workflow source
# Read-only project contract. No MCP names, addresses, credentials or inferred grants.
function Get-ItlProjectRelativeRoot {
    param([string]$Path)
    $path = $Path.Replace('\','/').TrimEnd('/')
    if (-not $path -or $path -match '(^|/)(\.{1,2}|)(/|$)|[:*?"<>|\x00-\x1f]|[. ](/|$)') {
        throw 'ITL_COMPONENT_ROOT: use a project-relative source directory without traversal.'
    }
    return $path
}

function Get-ItlProjectComposition {
    param(
        [Parameter(Mandatory)][object]$Project,
        [object[]]$Auxiliary = @(),
        [object[]]$Environments = @(),
        [string]$Selected = '',
        [string]$SourcePath = ''
    )
    if (!(Test-Path -LiteralPath 'Function:\Resolve-ItlComponentProducts')) { . (Join-Path $PSScriptRoot 'agent-1c.components.ps1') }
    $declared = Get-ItlCatalogField $Project 'components'
    $projectBinding = Get-ItlCatalogField $Project 'productProject'
    $items = @()
    if ($null -eq $declared) {
        # A local installation keeps its original mode when the product owner
        # adds or rolls back a binding. Only this implicit component follows it.
        $id = Get-ItlCatalogField $projectBinding 'productId' 'primary'
        $items += @{id=$id; kind='configuration'; root=(Get-ItlCatalogField $Project 'exportPath' 'src/cf')
            catalogMode=$(if ($projectBinding) {'registry'}else{Get-ItlCatalogField $Project 'catalogMode' 'local'})}
        $extensions = @{}
        $path = Get-ItlCatalogField $Project 'extensionsPath' 'src/cfe'
        if ($path) { $extensions[(Get-ItlProjectRelativeRoot $path)] = @($id) }
        foreach ($contour in $Auxiliary) {
            $auxId = "aux-$($contour.name)"
            $root = Get-ItlProjectRelativeRoot $contour.configurationPath
            $same = @($items | Where-Object { (Get-ItlProjectRelativeRoot $_.root) -eq $root })
            if ($same.Count) { $auxId = $same[0].id }
            else { $items += @{id=$auxId; kind='configuration'; root=$root; catalogMode='local'} }
            foreach ($extension in $contour.extensions) {
                $root = Get-ItlProjectRelativeRoot $extension.path
                if (!$extensions.ContainsKey($root)) { $extensions[$root] = @() }
                if ($auxId -notin $extensions[$root]) { $extensions[$root] += $auxId }
                if ($path -and $root.StartsWith("$path/",[StringComparison]::OrdinalIgnoreCase) -and $id -notin $extensions[$root]) { $extensions[$root] += $id }
            }
        }
        foreach ($root in @($extensions.Keys | Sort-Object)) {
            $items += @{id=('extension-' + (Get-ItlCatalogHash $root).Substring(0,12));kind='extension';root=$root;appliesTo=$extensions[$root];catalogMode='local'}
        }
    } else {
        if ($declared -isnot [array]) { throw 'ITL_COMPONENT_LIST: expected a project components array.' }
        $items = $declared
    }
    $items = @($items | ForEach-Object { Get-ItlComponentDeclaration $_ })
    $products = Resolve-ItlComponentProducts -Components $items -ProjectBinding $projectBinding -Auxiliary $Auxiliary `
        -PrimaryPath (Get-ItlCatalogField $Project 'exportPath' 'src/cf') -ExtensionsPath (Get-ItlCatalogField $Project 'extensionsPath' 'src/cfe')
    $byId = [ordered]@{}
    $roots = @{}
    foreach ($item in $items) {
        # A target name has no slash.
        $id = $item.componentId.Replace('/','.')
        if ($byId.Contains($id)) { throw "ITL_COMPONENT_ID_DUPLICATE: component id '$id' is declared more than once. Ids differing only in case, '/' or '.' are the same name for MCP clients." }
        $paths = @(Get-ItlComponentProjectPaths $item)
        foreach ($path in $paths) { if ($path -ne '.') { $null = Get-ItlProjectRelativeRoot $path } }
        if (!$paths.Count -and !$item.repositoryPath) { throw "ITL_COMPONENT_ROOT: component '$id' must use a project-relative source directory." }
        $product = $products[$item.componentId]
        $binding = $product.binding
        if ($binding) { Assert-ItlProductProjectBindingValue $binding }
        $baseId = $item.baseProductId
        $version = $item.version
        if ($product.source -ceq 'project' -and $item.kind -ceq 'onec-configuration' -or (!$projectBinding -and $item.kind -ceq 'onec-configuration' -and
            @($paths | Where-Object { Test-ItlRelativePathInside $_ (ConvertTo-ItlProjectRelativePath (Get-ItlCatalogField $Project 'exportPath' 'src/cf')) }).Count)) {
            # The project settings describe its main configuration.
            if (!$baseId) { $baseId = [string](Get-ItlCatalogField $Project 'baseProductId' '') }
            if (!$version) { $version = [string](Get-ItlCatalogField $Project 'baseConfigurationVersion' '') }
        }
        if ($binding) { $baseId=$binding.productId }
        if ($baseId -and $baseId -cnotmatch '^[a-z0-9][a-z0-9._-]{0,89}$') { throw 'ITL_COMPONENT_PRODUCT: choose a stable base product id.' }
        if ($version.Length -gt 100 -or $version -match '[\x00-\x1f]') { throw 'ITL_COMPONENT_VERSION: invalid version.' }
        $roots[$id] = $paths
        $byId[$id] = [ordered]@{id=$id; kind=($item.kind -replace '^onec-(configuration|extension)$','$1'); root=[string]($paths | Select-Object -First 1)
            version=$version;baseProductId=$baseId;catalogMode=$(if ($binding) {'registry'}else{'local'});productProject=$binding;bindingSource=$product.source
            appliesTo=@($product.appliesTo | ForEach-Object { $_.Replace('/','.') })}
    }
    # Chosen through the configuration they work with.
    $dependent = @('extension', 'onec-processor', 'onec-report')
    $links = [ordered]@{}
    foreach ($envLink in $Environments) {
        $name = [string](Get-ItlCatalogField $envLink 'id')
        $ids = (Get-ItlCatalogField $envLink 'components' @())
        if ($name -cnotmatch '^[a-z0-9][a-z0-9._-]{0,89}$' -or $links.Contains($name) -or !$ids.Count) { throw 'ITL_ENVIRONMENT_ID: require one exact owner descriptor.' }
        foreach ($linked in $ids) {
            if (!$byId.Contains($linked) -or $byId[$linked].id -cne $linked) { throw 'ITL_ENVIRONMENT_COMPONENT: unknown component.' }
        }
        $links[$name] = [ordered]@{id=$name;components=$ids}
    }
    $matches = @($byId.Values | Where-Object { $_.kind -cnotin $dependent })
    if ($SourcePath) {
        $source = Get-ItlProjectRelativeRoot $SourcePath
        $depth = @{}
        foreach ($id in $byId.Keys) {
            foreach ($root in @($roots[$id] | Where-Object { Test-ItlRelativePathInside $_ $source })) {
                $depth[$id] = [Math]::Max([int]$depth[$id], $root.Length)
            }
        }
        $deepest = ($depth.Values | Measure-Object -Maximum).Maximum
        $matches = @($byId.Values | Where-Object { $depth.ContainsKey($_.id) -and $depth[$_.id] -eq $deepest })
    }
    $choices = @(foreach ($match in $matches) { if ($match.kind -cin $dependent -and $match.appliesTo.Count) { $match.appliesTo } else { $match.id } })
    $choices = @(Get-ItlCatalogSortedUnique $choices)
    if ($Selected -and $Selected -cnotin $choices) { throw 'ITL_COMPONENT_SCOPE: select a component applicable to this source.' }
    if (!$Selected -and $choices.Count -eq 1) { $Selected = $choices[0] }
    return [ordered]@{format=1; components=@($byId.Values); environments=@($links.Values); selected=$Selected; candidates=$choices}
}
