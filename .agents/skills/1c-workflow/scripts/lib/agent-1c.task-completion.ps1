# Loaded on demand. Answers two separate questions about finishing a task:
# what the project requires (catalog and project.json) and who approves (.dev.env).
$script:ItlCompletionSchemaPath = Join-Path $PSScriptRoot '../../../../../templates/product-project-registry/schemas/completion.schema.json'
$script:ItlCompletionDefaults = [ordered]@{
    comments = [ordered]@{ mode = 'required' }
    help     = [ordered]@{ mode = 'required'; document = $true }
    delivery = [ordered]@{ mode = 'required'; message = '{issue}: {title}. {summary}' }
    # Without a mode the item follows its address: a Mantis link or a book.
    mantis   = [ordered]@{ documents = $true; replies = $true; resolve = $true }
    kbUser   = [ordered]@{}
    kbTech   = [ordered]@{}
}
$script:ItlApprovalSettings = [ordered]@{
    delivery = [ordered]@{ key = 'ITL_APPROVAL_DELIVERY'; default = 'ask' }
    kb       = [ordered]@{ key = 'ITL_APPROVAL_KB'; default = 'ask' }
    mantis   = [ordered]@{ key = 'ITL_APPROVAL_MANTIS'; default = 'auto' }
}

function Get-ItlCompletionSchema {
    return (Get-Content -LiteralPath $script:ItlCompletionSchemaPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function ConvertTo-ItlCompletionLayer {
    # Checks one source of rules. A newer catalog may name fields this version
    # does not know: they are skipped and reported instead of stopping the task.
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string]$Source, [switch]$SkipUnknown)

    $ignored = @()
    if ($null -eq $Value) { return [pscustomobject]@{ source = $Source; rules = [ordered]@{}; ignored = $ignored } }
    $schema = Get-ItlCompletionSchema
    try {
        Assert-ItlCatalogBusinessData $Value 'completion'
        $rules = ConvertTo-ItlCatalogCanonicalValue $Value
        # A plain "off" from JSON would otherwise be reported as an unknown field Length.
        if ($rules -isnot [System.Collections.IDictionary]) { throw 'CATALOG_INVALID: completion must be object' }
        foreach ($item in @($rules.Keys)) {
            if ($item -cne 'extra' -and $null -ne (Get-ItlCatalogField $schema.properties $item) -and $rules[$item] -isnot [System.Collections.IDictionary]) { throw "CATALOG_INVALID: completion.$item must be object" }
        }
        if ($SkipUnknown) {
            foreach ($item in @($rules.Keys)) {
                $definition = Get-ItlCatalogField $schema.properties $item
                if ($null -eq $definition) { $rules.Remove($item); $ignored += "completion.$item"; continue }
                $name = if ($item -ceq 'extra') { 'extra' } else { ([string](Get-ItlCatalogField $definition '$ref' '')) -replace '^#/definitions/', '' }
                if ($name) { $definition = Get-ItlCatalogField $schema.definitions $name }
                $records = @(if ($item -ceq 'extra') { $rules[$item] } else { , $rules[$item] })
                foreach ($record in $records) {
                    if ($record -isnot [System.Collections.IDictionary]) { continue }
                    foreach ($field in @($record.Keys)) {
                        if ($null -eq (Get-ItlCatalogField $definition.properties $field)) { $record.Remove($field); $ignored += "completion.$item.$field" }
                    }
                }
            }
        }
        Assert-ItlCatalogSchemaValue $rules $schema $schema 'completion'
        $message = [string](Get-ItlCatalogField (Get-ItlCatalogField $rules 'delivery') 'message' '')
        foreach ($name in @([regex]::Matches($message, '\{([^{}]*)\}') | ForEach-Object { $_.Groups[1].Value })) {
            if ($name -cnotin @('issue', 'title', 'summary')) { throw "CATALOG_INVALID: completion.delivery.message has unknown placeholder {$name}; use {issue}, {title} or {summary}" }
        }
        $ids = @((Get-ItlCatalogField $rules 'extra' @()) | ForEach-Object { [string]$_['id'] })
        $repeated = @($ids | Group-Object -CaseSensitive | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
        if ($repeated.Count) { throw "CATALOG_INVALID: completion.extra repeats id '$($repeated[0])'" }
    } catch {
        throw "COMPLETION_RULES_INVALID: $Source, $($_.Exception.Message -replace '^CATALOG_INVALID: ', ''). Correct this field there; development and checks are not affected."
    }
    return [pscustomobject]@{ source = $Source; rules = $rules; ignored = $ignored }
}

function Assert-ItlCatalogRecordCompletion {
    # An author publishes only fields that this version understands.
    param([Parameter(Mandatory)][object]$Record, [Parameter(Mandatory)][string]$Source)
    $null = ConvertTo-ItlCompletionLayer -Value (Get-ItlCatalogField $Record 'completion') -Source $Source
}

function Resolve-ItlCompletionRules {
    # Layers go from the most general to the most specific; each replaces only its own fields.
    param([object[]]$Layers = @(), [string]$MantisLinkSource = '')

    $all = @([pscustomobject]@{ source = 'workflow'; rules = $script:ItlCompletionDefaults; ignored = @() }) + @($Layers)
    $items = [ordered]@{}
    $sources = [ordered]@{}
    $overridden = @()
    foreach ($item in $script:ItlCompletionDefaults.Keys) {
        $value = [ordered]@{}
        # An unstated mode is a value too: a local "off" must show what it replaced.
        $derive = {
            $address = if ($item -ceq 'mantis') { $MantisLinkSource } elseif ($value.Contains('bookId')) { $sources["$item.bookId"] } else { '' }
            $value['mode'] = $(if ($address) { 'required' } else { 'off' })
            $sources["$item.mode"] = $(if ($address) { $address } else { 'workflow' })
        }
        $stated = $false
        foreach ($layer in $all) {
            $fields = Get-ItlCatalogField $layer.rules $item
            if ($layer.source -ceq 'local' -and -not $stated) { & $derive }
            if (@(Get-ItlCatalogKeys $fields) -ccontains 'mode') { $stated = $true }
            foreach ($field in @(Get-ItlCatalogKeys $fields)) {
                $next = Get-ItlCatalogField $fields $field
                $path = "$item.$field"
                if ($layer.source -ceq 'local' -and $value.Contains($field) -and $sources[$path] -cne 'workflow' -and $value[$field] -cne $next) {
                    $overridden += [pscustomobject][ordered]@{ field = $path; local = $next; catalog = $value[$field]; catalogSource = $sources[$path] }
                }
                $value[$field] = $next
                $sources[$path] = $layer.source
            }
        }
        if (-not $stated) { & $derive }
        if ($item -cin @('kbUser', 'kbTech') -and $value.mode -ceq 'required' -and -not $value.Contains('bookId')) {
            throw "COMPLETION_RULES_INVALID: $($sources["$item.mode"]), completion.$item.mode is required, but no source sets completion.$item.bookId. Set the book or switch the item off."
        }
        $items[$item] = $value
    }
    $extra = [ordered]@{}
    foreach ($layer in $all) {
        foreach ($entry in @((Get-ItlCatalogField $layer.rules 'extra' @()))) {
            $id = [string](Get-ItlCatalogField $entry 'id')
            if (-not $extra.Contains($id)) { $extra[$id] = [ordered]@{ id = $id; mode = 'required'; text = '' }; $sources["extra.$id.mode"] = $layer.source }
            foreach ($field in @(Get-ItlCatalogKeys $entry | Where-Object { $_ -cne 'id' })) {
                $path = "extra.$id.$field"
                $next = Get-ItlCatalogField $entry $field
                if ($layer.source -ceq 'local' -and $sources.Contains($path) -and $sources[$path] -cne 'local' -and $extra[$id][$field] -cne $next) {
                    $overridden += [pscustomobject][ordered]@{ field = $path; local = $next; catalog = $extra[$id][$field]; catalogSource = $sources[$path] }
                }
                $extra[$id][$field] = $next
                $sources[$path] = $layer.source
            }
        }
    }
    foreach ($entry in @($extra.Values)) {
        if ($entry.mode -ceq 'required' -and -not $entry.text) { throw "COMPLETION_RULES_INVALID: $($sources["extra.$($entry.id).mode"]), completion.extra '$($entry.id)' has no text. Describe what must be done or switch the item off." }
    }
    $effective = [ordered]@{ items = $items; extra = @($extra.Values) }
    return [pscustomobject][ordered]@{
        items = $items
        extra = @($extra.Values)
        sources = $sources
        overridden = @($overridden)
        ignored = @($all | ForEach-Object { $layer = $_; $layer.ignored | ForEach-Object { "$($layer.source): $_" } })
        rulesHash = Get-ItlCatalogHash $effective
    }
}

function Get-ItlTaskProductContext {
    # The project of the downloaded catalog copy, or nothing for a project outside the catalog.
    # The caller loads Import-ItlProductProject first: its functions live in that scope.
    $binding = Get-ItlProductProjectBinding
    if (-not $binding) { return $null }
    $projectId = [string]$binding.projectId
    $snapshot = Read-ItlLocalProductCatalog
    if (-not $snapshot) {
        throw "COMPLETION_RULES_CATALOG_UNAVAILABLE: the catalog copy with the rules of '$projectId' cannot be read. Nothing was skipped. Run -Action vibecoding1c-mcp-select -CatalogAction sync and repeat."
    }
    $preferences = ConvertTo-Vibecoding1cMcpHashtable (Read-ItlProductProjectSetting selection)
    $snapshot = (Get-ItlProductProjectEffectiveSnapshot $snapshot $preferences).snapshot
    $context = Resolve-ItlProductContext -Snapshot $snapshot -ProjectId $projectId -ProfileId ([string](Get-ItlCatalogField $binding 'profileId' '')) -Overrides (Get-ItlCatalogField $preferences 'overrides' @{})
    if ($context.productId -cne $binding.productId) { throw 'CATALOG_PRODUCT_CHANGED: registry and tracked base product disagree; choose the project again before using its completion rules.' }
    return [pscustomobject]@{ projectId = $projectId; snapshot = $snapshot; context = $context }
}

function Get-ItlTaskCompletionRules {
    # Reads the already downloaded catalog copy, never the network. The rules have
    # their own hash and never enter the MCP client settings.
    . Import-ItlProductProject
    $layers = @()
    $mantis = ''
    $projectId = ''
    $revision = ''
    $product = Get-ItlTaskProductContext
    if ($product) {
        $projectId = $product.projectId
        $snapshot = $product.snapshot
        $context = $product.context
        $revision = [string]$snapshot.catalogRevision
        foreach ($level in @(@('product', 'products', $context.productId), @('profile', 'profiles', $context.profileId), @('project', 'projects', $projectId))) {
            if (-not $level[2]) { continue }
            $record = Get-ItlCatalogRecord $snapshot.catalog $level[1] $level[2]
            $layers += ConvertTo-ItlCompletionLayer -Value (Get-ItlCatalogField $record 'completion') -Source $level[0] -SkipUnknown
        }
        if ($context.links.Contains('mantis')) { $mantis = [string]$context.links.mantis.provenance }
    }
    $layers += ConvertTo-ItlCompletionLayer -Value (Get-ConfigValue -Path 'completion' -Default $null) -Source 'local'
    $rules = Resolve-ItlCompletionRules -Layers $layers -MantisLinkSource $mantis
    $rules | Add-Member -NotePropertyMembers ([ordered]@{ projectId = $projectId; catalogRevision = $revision })
    return $rules
}

function Get-ItlApprovalModes {
    # A request of the user wins for one completion only: nothing is saved here.
    param([System.Collections.IDictionary]$Requested = @{})

    foreach ($name in @($Requested.Keys)) {
        if ($name -cnotin @($script:ItlApprovalSettings.Keys)) { throw "APPROVAL_MODE_INVALID: '$name' is not an approval. Use $(@($script:ItlApprovalSettings.Keys) -join ', ')." }
        if ([string]$Requested[$name] -cnotin @('ask', 'auto')) { throw "APPROVAL_MODE_INVALID: '$name' accepts ask or auto, not '$($Requested[$name])'." }
    }
    $result = [ordered]@{}
    foreach ($name in $script:ItlApprovalSettings.Keys) {
        $setting = $script:ItlApprovalSettings[$name]
        $raw = [string](Get-EnvValue -Name $setting.key -Default '')
        $saved = $raw.Trim().ToLowerInvariant()
        $valid = $saved -cin @('', 'ask', 'auto')
        # A typo must not remove the approval the user wanted.
        $mode = $(if (-not $valid) { 'ask' } elseif ($saved) { $saved } else { $setting.default })
        $source = $(if (-not $valid) { 'invalid-setting' } elseif ($saved) { 'setting' } else { 'default' })
        if ($Requested.Contains($name)) { $mode = [string]$Requested[$name]; $source = 'request' }
        $result[$name] = [pscustomobject][ordered]@{ key = $setting.key; mode = $mode; source = $source; raw = $raw; valid = [bool]$valid }
    }
    return $result
}
