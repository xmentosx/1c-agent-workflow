function Get-ItlComponentsPageState {
    # What the page shows. A saved password is only reported as present.
    $revision = (Get-FileHash -LiteralPath $script:ConfigPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $primary = Get-ItlPrimaryComponent
    $entries = @(Get-ConfigValue -Path 'components' -Default @())
    $own = @('componentId', 'id', 'displayName', 'kind', 'path', 'paths', 'root', 'dependencies', 'appliesTo', 'sourceProvider', 'repository', 'ref')
    $describe = {
        param($Declaration, [string]$Provider, [bool]$Main)
        $part = Get-ItlComponentDeclaration -Component $Declaration
        $more = [ordered]@{}
        foreach ($field in @($Declaration.PSObject.Properties)) { if ($field.Name -cnotin ($own + 'unavailableReason')) { $more[$field.Name] = $field.Value } }
        [ordered]@{
            id = $part.componentId; name = [string](Get-ConfigValueFromObject -Object $Declaration -Path 'displayName' -Default $part.componentId); kind = $part.kind
            paths = @($part.paths); needs = @($part.dependencies); appliesTo = @($part.appliesTo); provider = $Provider; main = $Main
            repository = [string](Get-ConfigValueFromObject -Object $Declaration -Path 'repository' -Default ''); ref = [string](Get-ConfigValueFromObject -Object $Declaration -Path 'ref' -Default ''); more = $more
        }
    }
    $parts = @(foreach ($component in @(Get-ItlProjectComponents)) {
        $main = $null -ne $primary -and $primary.componentId -ceq $component.componentId
        $entry = @($entries | Where-Object { $_ -and (Get-ItlComponentDeclaration -Component $_).componentId -ceq $component.componentId })
        $part = & $describe $(if ($entry.Count) { $entry[0] } else { [pscustomobject]@{ componentId = $component.componentId; displayName = $component.displayName; kind = $component.kind; paths = @($component.paths) } }) $component.sourceProvider $main
        $keys = Get-ItlComponentRepositoryKeys -ComponentId $component.componentId
        $part.storage = [ordered]@{ path = $(if ($main) { '' } else { [string](Get-EnvValue -Name $keys.path -Default '') }); user = $(if ($main) { '' } else { [string](Get-EnvValue -Name $keys.user -Default '') })
            saved = -not $main -and [bool](Get-EnvValue -Name $keys.password -Default '') }
        $part
    })
    $result = [ordered]@{ projectRoot = $script:ProjectRoot; revision = $revision; parts = $parts; catalog = @(); catalogMessage = '' }
    $binding = Get-ConfigValue -Path 'productProject' -Default $null
    if ($null -eq $binding) { return $result }
    try {
        . Import-ItlProductProjectSetup
        $snapshot = Invoke-Vibecoding1cMcpRegistryOperation -Operation { Read-ItlProductProjectSnapshot }
        $result.catalog = @(foreach ($published in @(Get-ItlCatalogProjectParts -Catalog $snapshot.catalog -ProjectId ([string]$binding.projectId))) {
            $part = & $describe $published (Get-ItlComponentSourceProvider -Component $published) $false
            $part.unavailable = [string](Get-ConfigValueFromObject -Object $published -Path 'unavailableReason' -Default '')
            $part.storage = [ordered]@{ path = ''; user = ''; saved = $false }
            $part
        })
        if ([bool](Get-ItlCatalogField $snapshot 'stale' $false)) { $result.catalogMessage = 'Каталог сейчас недоступен. Показан последний сохранённый список.' }
    } catch {
        Write-Warning "Catalog: $($_.Exception.Message)" -WarningAction Continue
        $result.catalogMessage = 'Каталог сейчас недоступен. Части можно добавить вручную.'
    }
    return $result
}

function Invoke-ItlComponentsPageRequest {
    # The page never writes project.json: the request goes to component-set,
    # which takes the project lock only for the time of the change.
    param([Parameter(Mandatory)][object]$Page, [switch]$Preview)

    $request = $Page.request
    $repositories = @(@(Get-ConfigValueFromObject -Object $Page -Path 'repositories' -Default @()) | Where-Object { $_ })
    foreach ($item in $repositories) {
        if (-not [string]$item.repositoryPath -or -not [string]$item.repositoryUser) { throw "Хранилище для '$($item.componentId)': укажите адрес и пользователя." }
    }
    $hasChanges = @($request.components).Count -or @($request.remove).Count
    if (-not $hasChanges -and $Preview) { return [ordered]@{ changes = @(); preparation = @() } }
    $relative = ".agent-1c/runtime/components-page-$([guid]::NewGuid().ToString('N')).json"
    $path = Join-Path $script:ProjectRoot $relative
    try {
        if ($hasChanges) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
            Write-Utf8Text -Path $path -Value (ConvertTo-Json -InputObject $request -Depth 64)
            if ($Preview) {
                $result = Set-ItlProjectComponentDeclarations -Path $relative -Preview
                return [ordered]@{ changes = @($result.changes); preparation = @($result.preparation) }
            }
            $run = Invoke-ItlComponentHelper -HelperAction 'component-set' -Arguments @('-ProjectComponentsPath', $relative) -Completed @{}
            if (-not $run.succeeded) { throw $run.error }
        }
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    Read-ProjectConfig
    foreach ($item in $repositories) {
        $password = [string](Get-ConfigValueFromObject -Object $item -Path 'repositoryPassword' -Default '')
        if ([bool](Get-ConfigValueFromObject -Object $item -Path 'keepPassword' -Default $false)) { $password = [string](Get-EnvValue -Name (Get-ItlComponentRepositoryKeys -ComponentId $item.componentId).password -Default '') }
        Save-ItlComponentRepository -ComponentId $item.componentId -Path $item.repositoryPath -User $item.repositoryUser -Password (ConvertFrom-OptionalPasswordAnswer $password)
    }
    return [ordered]@{ saved = $true }
}

function Show-ItlComponentsPage {
    # Waits for a person, so it holds no lock of the project.
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) { throw "ITL_COMPONENT_SET_UNINITIALIZED: '$($script:ConfigPath)' does not exist. Initialize the project first with install-agent-1c-workflow.ps1." }
    . Import-ItlSetupWizard
    $routes = @{
        '/api/state' = { param($Body, $Session) Read-ProjectConfig; Get-ItlComponentsPageState }
        '/api/preview' = { param($Body, $Session) Invoke-ItlComponentsPageRequest -Page $Body -Preview }
        '/api/save' = { param($Body, $Session) $saved = Invoke-ItlComponentsPageRequest -Page $Body; $Session.outcome = 'saved'; $saved }
        '/api/cancel' = { param($Body, $Session) $Session.outcome = 'cancelled'; [ordered]@{ ok = $true } }
    }
    $result = Invoke-ItlLocalPage -Html (Read-ItlLocalPageAsset -Name 'components-page.html') -Routes $routes -Open {
        param($Url)
        Write-Host 'Состав проекта открывается в браузере.'
        Write-Host "Если страница не появилась, откройте ссылку: $Url"
        Start-Process -FilePath $Url
    }
    if ($result.outcome -ceq 'saved') { Write-Host 'Состав проекта сохранён. Проверьте и закоммитьте .agent-1c/project.json, затем выполните sync-client-mcp.' }
    else { Write-Host "Состав проекта не изменён ($($result.outcome))." }
}
