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
    $declared = Get-ItlCatalogField $Project 'components'
    $items = @()
    if ($null -eq $declared) {
        # A local installation keeps its original mode when the product owner
        # adds or rolls back a binding. Only this implicit component follows it.
        $binding = Get-ItlCatalogField $Project 'productProject'
        $id = Get-ItlCatalogField $binding 'productId' 'primary'
        $items += @{id=$id; kind='configuration'; root=(Get-ItlCatalogField $Project 'exportPath' 'src/cf')
            productProject=$binding; baseProductId=(Get-ItlCatalogField $Project 'baseProductId' ''); catalogMode=$(if ($binding) {'registry'}else{Get-ItlCatalogField $Project 'catalogMode' 'local'}); version=(Get-ItlCatalogField $Project 'baseConfigurationVersion' '')}
        $extensions = @{}
        $path = Get-ItlCatalogField $Project 'extensionsPath' 'src/cfe'
        if ($path) { $extensions[(Get-ItlProjectRelativeRoot $path)] = @($id) }
        foreach ($contour in $Auxiliary) {
            $auxId = "aux-$($contour.name)"
            $root = Get-ItlProjectRelativeRoot $contour.configurationPath
            $same = @($items | Where-Object { (Get-ItlProjectRelativeRoot $_.root) -eq $root })
            if ($same.Count) { $auxId = $same[0].id }
            else { $items += @{id=$auxId; kind='configuration'; root=$root} }
            foreach ($extension in $contour.extensions) {
                $root = Get-ItlProjectRelativeRoot $extension.path
                if (!$extensions.ContainsKey($root)) { $extensions[$root] = @() }
                if ($auxId -notin $extensions[$root]) { $extensions[$root] += $auxId }
                if ($path -and $root.StartsWith("$path/",[StringComparison]::OrdinalIgnoreCase) -and $id -notin $extensions[$root]) { $extensions[$root] += $id }
            }
        }
        foreach ($root in @($extensions.Keys | Sort-Object)) {
            $items += @{id=('extension-' + (Get-ItlCatalogHash $root).Substring(0,12));kind='extension';root=$root;appliesTo=$extensions[$root]}
        }
    } else {
        if ($declared -isnot [array]) { throw 'ITL_COMPONENT_LIST: expected a project components array.' }
        $items = $declared
    }
    $byId = [ordered]@{}
    foreach ($item in $items) {
        $id = [string](Get-ItlCatalogField $item 'id')
        $kind = [string](Get-ItlCatalogField $item 'kind')
        if ($id -cnotmatch '^[a-z0-9][a-z0-9._-]{0,89}$' -or $byId.Contains($id) -or $kind -cnotmatch '^[a-z][a-z0-9-]*$') {
            throw 'ITL_COMPONENT_ID: supply a unique stable component id and kind.'
        }
        $binding = Get-ItlCatalogField $item 'productProject'
        $mode = [string](Get-ItlCatalogField $item 'catalogMode' $(if ($binding) {'registry'}else{'local'}))
        if ($mode -cnotin @('local','registry') -or ($mode -ceq 'registry') -ne [bool]$binding) {
            throw 'ITL_COMPONENT_CATALOG_MODE: local components have no productProject. Registry components require an explicit binding.'
        }
        if ($binding) { Assert-ItlProductProjectBindingValue $binding }
        $baseId = [string](Get-ItlCatalogField $item 'baseProductId' '')
        if ($binding) { $baseId=$binding.productId }
        if ($baseId -and $baseId -cnotmatch '^[a-z0-9][a-z0-9._-]{0,89}$') { throw 'ITL_COMPONENT_PRODUCT: choose a stable base product id.' }
        $version = [string](Get-ItlCatalogField $item 'version' '')
        if ($version.Length -gt 100 -or $version -match '[\x00-\x1f]') { throw 'ITL_COMPONENT_VERSION: invalid version.' }
        $byId[$id] = [ordered]@{id=$id; kind=$kind; root=(Get-ItlProjectRelativeRoot (Get-ItlCatalogField $item 'root'))
            version=$version;baseProductId=$baseId;catalogMode=$mode;productProject=$binding;appliesTo=(Get-ItlCatalogField $item 'appliesTo' @())}
    }
    foreach ($item in $byId.Values) {
        if ($item.kind -ceq 'extension' -and !$item.appliesTo.Count) { throw 'ITL_EXTENSION_TARGET: declare the applicable configurations.' }
        foreach ($parent in $item.appliesTo) {
            if ($item.kind -cne 'extension' -or !$byId.Contains($parent) -or $byId[$parent].kind -cne 'configuration' -or $byId[$parent].id -cne $parent) {
                throw 'ITL_EXTENSION_TARGET: select an existing configuration.'
            }
        }
    }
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
    $matches = @($byId.Values | Where-Object { $_.kind -cne 'extension' })
    if ($SourcePath) {
        $source = (Get-ItlProjectRelativeRoot $SourcePath) + '/'
        $matches = @($byId.Values | Where-Object { $source.StartsWith($_.root+'/',[StringComparison]::OrdinalIgnoreCase) } | Sort-Object { $_.root.Length } -Descending)
        if ($matches.Count) { $matches = @($matches | Where-Object { $_.root.Length -eq $matches[0].root.Length }) }
    }
    $choices = @(foreach ($match in $matches) { if ($match.kind -ceq 'extension') { $match.appliesTo } else { $match.id } })
    $choices = @(Get-ItlCatalogSortedUnique $choices)
    if ($Selected -and $Selected -cnotin $choices) { throw 'ITL_COMPONENT_SCOPE: select a component applicable to this source.' }
    if (!$Selected -and $choices.Count -eq 1) { $Selected = $choices[0] }
    return [ordered]@{format=1; components=@($byId.Values); environments=@($links.Values); selected=$Selected; candidates=$choices}
}
