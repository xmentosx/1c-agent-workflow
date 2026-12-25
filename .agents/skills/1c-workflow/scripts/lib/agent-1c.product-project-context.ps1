# The existing registry operation owns this pinned view. No background worker.
function Get-ItlProductProjectBinding {
    $binding=Get-ConfigValue -Path 'productProject' -Default $null
    if($null -eq $binding){return $null}
    Assert-ItlProductProjectBindingValue $binding
    return ConvertTo-ItlCatalogCanonicalValue $binding
}

function Assert-ItlProductProjectBindingValue {
    param([object]$Binding)
    Assert-ItlCatalogBusinessData $Binding 'productProject'
    if((Get-ItlCatalogField $binding 'schemaVersion') -ne 1 -or (Get-ItlCatalogField $binding 'requiredCapability') -cne 'product-project-registry-v1'){
        throw 'CATALOG_BINDING_CAPABILITY: this helper cannot use the binding schema/capability; use a compatible workflow or its owned compatibility restore before downgrade.'
    }
    foreach($field in @('projectId','productId')){if([string](Get-ItlCatalogField $binding $field '') -cnotmatch '^[a-z0-9][a-z0-9._-]*$'){throw "CATALOG_BINDING_INVALID: $field is required; choose the project explicitly without guessing from a directory or MCP URL."}}
    if((Get-ItlCatalogField $binding 'profileId') -and [string]$binding.profileId -cnotmatch '^[a-z0-9][a-z0-9._-]*$'){throw 'CATALOG_BINDING_INVALID: profileId must be a stable catalog ID.'}
    foreach($key in @(Get-ItlCatalogKeys $binding)){if($key -cnotin @('schemaVersion','requiredCapability','projectId','productId','profileId')){throw "CATALOG_BINDING_INVALID: unsupported binding field '$key'; use a compatible helper before changing the tracked schema."}}
}

function Read-ItlLocalProductCatalog {
    # The already downloaded registry copy; never touches the network.
    param([string]$Revision='')
    $root=Get-Vibecoding1cMcpRegistryRoot
    if(-not (Test-Path -LiteralPath (Join-Path $root '.git'))){return $null}
    try{return Read-ItlProductCatalogSnapshot -RepositoryRoot $root -Commit $(if($Revision){$Revision}else{'HEAD'})}catch{return $null}
}
function Resolve-ItlComponentProductRequest {
    # Completes a requested component binding and checks it against the local copy.
    param([string]$ComponentId,[object]$Binding)
    $projectId=[string](Get-ItlCatalogField $Binding 'projectId' '')
    $result=[ordered]@{schemaVersion=1;requiredCapability='product-project-registry-v1';projectId=$projectId;productId=[string](Get-ItlCatalogField $Binding 'productId' '')}
    foreach($key in @(Get-ItlCatalogKeys $Binding)){$result[$key]=Get-ItlCatalogField $Binding $key}
    $snapshot=Read-ItlLocalProductCatalog
    if($snapshot){
        $refresh='vibecoding1c-mcp-status -CatalogAction list refreshes the copy and shows the published projects'
        $found=@($snapshot.catalog.projects|Where-Object {$_.projectId -ceq $projectId})
        if($found.Count -ne 1){throw "ITL_COMPONENT_PRODUCT: component '$ComponentId' names registry project '$projectId', which is not published in the local registry copy; $refresh. Nothing was changed."}
        if(-not $result.productId){$result.productId=[string]$found[0].productId}
        if($result.productId -cne $found[0].productId){throw "ITL_COMPONENT_PRODUCT: registry project '$projectId' belongs to product '$($found[0].productId)', not '$($result.productId)' requested for component '$ComponentId'; $refresh. Nothing was changed."}
        $profileId=[string](Get-ItlCatalogField $result 'profileId' '')
        if($profileId -and @((Get-ItlCatalogField $snapshot.catalog 'profiles' @())|Where-Object {$_.profileId -ceq $profileId -and $_.productId -ceq $result.productId}).Count -ne 1){throw "ITL_COMPONENT_PRODUCT: profile '$profileId' is not published for product '$($result.productId)'; $refresh. Nothing was changed."}
    }
    Assert-ItlProductProjectBindingValue $result
    return @{binding=[pscustomobject]$result;registry=$(if($snapshot){'verified'}else{'unavailable'})}
}
function Read-ItlProductProjectConfig {
    $path=[IO.Path]::GetFullPath($script:ConfigPath)
    $prefix=[IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\')+'\'
    if(-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'CATALOG_BINDING_PATH: the selected common project config must be inside this local project; preserve external config and use an in-project configuration for association.'}
    if(-not (Test-Path -LiteralPath $path -PathType Leaf)){return [ordered]@{}}
    return ConvertTo-ItlCatalogCanonicalValue (Read-Utf8Text $path|ConvertFrom-Json -ErrorAction Stop)
}

function Set-ItlProductProjectBinding {
    param([AllowNull()][object]$Binding,[AllowNull()][object]$Expected,[object]$RestoreFile=$null,[scriptblock]$OnBeforeWrite)
    $before=Get-ItlMcpFileState $script:ConfigPath
    $config=Read-ItlProductProjectConfig
    if((Get-ItlCatalogHash (Get-ItlCatalogField $config 'productProject')) -cne (Get-ItlCatalogHash $Expected)){throw 'CATALOG_BINDING_CONFLICT: the tracked association changed after preview; preserve it and resolve the pinned operation before resume/restore.'}
    if((Get-ItlCatalogHash (Get-ItlCatalogField $config 'productProject')) -ceq (Get-ItlCatalogHash $Binding)){return}
    if($null -eq $Binding){$config.Remove('productProject')}else{
        Assert-ItlProductProjectBindingValue $Binding
        $config['productProject']=$Binding
    }
    $text=($config|ConvertTo-Json -Depth 40)+[Environment]::NewLine
    $remove=$false
    # Exact rollback is safe only while the whole file still matches our write.
    # Otherwise retain later unrelated settings through the normal property merge.
    if($RestoreFile -and $before -ceq $RestoreFile.afterState){
        $remove=$RestoreFile.beforeState -ceq 'absent'
        $text=[string]$RestoreFile.beforeText
        $original=if($remove){@{}}else{$text.TrimStart([char]0xfeff)|ConvertFrom-Json -ErrorAction Stop}
        if((-not $remove -and (Get-ItlMcpTextState $text) -cne $RestoreFile.beforeState) -or (Get-ItlCatalogHash (Get-ItlCatalogField $original 'productProject')) -cne (Get-ItlCatalogHash $Binding)){throw 'CATALOG_BINDING_CONFLICT: saved descriptor does not match the pinned restore intent; retain the operation and resolve its receipt.'}
    }
    if($OnBeforeWrite){
        # Decode bytes directly to retain a possible UTF-8 BOM in the saved text.
        $beforeText=if($before -eq 'absent'){$null}else{(Get-Utf8Encoding).GetString([IO.File]::ReadAllBytes($script:ConfigPath))}
        & $OnBeforeWrite ([ordered]@{beforeState=$before;beforeText=$beforeText;afterState=$(if($remove){'absent'}else{Get-ItlMcpTextState $text})})
    }
    if((Get-ItlMcpFileState $script:ConfigPath) -cne $before){throw 'CATALOG_BINDING_CONFLICT: project config changed while composing the binding; preserve that edit and repeat the original recovery.'}
    if($remove){Remove-Item -LiteralPath $script:ConfigPath -ErrorAction Stop}
    elseif((Get-ItlMcpTextState $text) -cne $before){Write-Utf8TextAtomic $script:ConfigPath $text}
    Read-ProjectConfig
}

function Read-ItlProductProjectSetting {
    param([ValidateSet('binding','selection')][string]$Kind)
    if($Kind -eq 'binding'){return Get-ItlCatalogField (Read-ItlProductProjectConfig) 'productProject'}
    return Get-ItlCatalogField (Read-Vibecoding1cMcpSelection) 'productProject'
}

function Set-ItlProductProjectSetting {
    param([ValidateSet('binding','selection')][string]$Kind,[object]$Value,[object]$Expected,[object]$RestoreFile=$null,[scriptblock]$OnBeforeWrite)
    if($Kind -eq 'binding'){Set-ItlProductProjectBinding -Binding $Value -Expected $Expected -RestoreFile $RestoreFile -OnBeforeWrite $OnBeforeWrite;return}
    $path=Get-Vibecoding1cMcpSelectionPath;$before=Get-ItlMcpFileState $path
    $selection=ConvertTo-ItlCatalogCanonicalValue (Read-Vibecoding1cMcpJsonFile -Path $path -Default @{})
    # Preserve the historical native intent of a pre-existing empty file;
    # a new catalog-only file never persists reader-inferred MCP defaults.
    if($before -ne 'absent' -and $selection.Count -eq 0){$selection=ConvertTo-ItlCatalogCanonicalValue (Read-Vibecoding1cMcpSelection)}
    $current=Get-ItlCatalogField $selection 'productProject'
    if((Get-ItlCatalogHash $current) -cne (Get-ItlCatalogHash $Expected)){throw 'CATALOG_SELECTION_CONFLICT: local catalog preferences changed after preview; preserve them and resolve the pinned operation.'}
    if((Get-ItlCatalogHash $current) -ceq (Get-ItlCatalogHash $Value)){return}
    if($null -eq $Value){$selection.Remove('productProject')}else{$selection['productProject']=$Value}
    if((Get-ItlMcpFileState $path) -cne $before){throw 'CATALOG_SELECTION_CONFLICT: selection changed during composition; no preferences were written.'}
    if($selection.Count){Write-Vibecoding1cMcpJsonFile -Path $path -Value $selection}
    else{Remove-Item -LiteralPath $path -ErrorAction Stop}
}

function Get-ItlProductProjectStartupDisposition {
    param([string]$RequestedAction,[string]$CatalogMode='', [string]$BrokerOperation='', [string]$WorkflowRecovery='', [string]$WorkflowPhase='')
    if($BrokerOperation){return 'inherited-broker'}
    if($CatalogMode -or $WorkflowRecovery){return 'explicit-recovery'}
    # File post-copy owns client reconciliation inside the update transaction.
    # A startup write in either phase would change client files outside its
    # recorded before/after path state: pre-copy before the snapshot, and the
    # fresh child before validating it.
    if($RequestedAction -in @('update-workflow','update-workflow-branch')){return 'inherited-update'}
    if($RequestedAction -eq 'remove-auxiliary-contour'){return 'inherited-runtime'}
    if($RequestedAction -eq 'init-project'){return 'bootstrap'}
    if($RequestedAction -eq 'vibecoding1c-mcp-select'){return 'mcp-selection'}
    # These runtime owners intentionally do not acquire a new lifecycle guard.
    if($RequestedAction -in @('start-vanessa-profile','stop-vanessa-profile')){return 'inherited-runtime'}
    # This action corrects the bindings a client sync reads, so it must work
    # while they are wrong. It checks them against the local copy itself.
    if($RequestedAction -eq 'component-set'){return 'diagnostic'}
    # Writes only the local result of a task and reads the downloaded catalog copy.
    if($RequestedAction -eq 'task-completion'){return 'diagnostic'}
    if(-not (Test-Agent1cActionRequiresLifecycleLock $RequestedAction)){return 'diagnostic'}
    return 'project-operation'
}

function Read-ItlProductProjectSnapshot {
    param([object]$NoOpApplied=$null,[switch]$IncludeClientSurfaces)
    $operation=Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue
    if(-not $operation){throw 'CATALOG_OPERATION_CONTEXT_REQUIRED: enter the existing registry operation before reading the catalog.'}
    $state=$operation.Value
    if($state.Contains('catalogAttempted') -and $state.catalogAttempted){
        if($state.catalogError){throw $state.catalogError}
        return $state.catalogSnapshot
    }
    if(-not (Get-ItlCatalogField $state 'catalogRefreshAttempted' $false)){
        $state['catalogRefreshAttempted']=$true;$state['catalogRefreshError']=$null;$state.attempted=$true
        try{$null=Update-Vibecoding1cMcpRegistryCheckout -DeadlineUtc ([DateTime]::UtcNow.AddSeconds(30))}catch{$state.catalogRefreshError=$_.Exception}
    }
    $refreshError=Get-ItlCatalogField $state 'catalogRefreshError'
    $inputsMatch=$false;$inputs=$null
    if(-not $refreshError -and $NoOpApplied -and $NoOpApplied.configurationState -eq 'configured' -and
        (Get-ItlCatalogField $NoOpApplied 'noOpInputs') -and (Get-ItlCatalogField $NoOpApplied.context 'registryMetadata') -and
        (-not $IncludeClientSurfaces -or (Get-ItlCatalogField $NoOpApplied.noOpInputs 'includeClientSurfaces' $false))){
        # Reuse only the existing checked receipt, never a new persistent cache.
        # An unreadable/changed input takes the normal full validation path.
        $inputsMatch=$false
        try{$inputs=Get-ItlProductProjectNoOpInputs $NoOpApplied.proof -IncludeClientSurfaces:([bool](Get-ItlCatalogField $NoOpApplied.noOpInputs 'includeClientSurfaces' $false));$inputsMatch=(Get-ItlProductProjectNoOpIdentity $inputs) -ceq (Get-ItlProductProjectNoOpIdentity $NoOpApplied.noOpInputs)}catch{}
        if($inputsMatch){
            $root=Get-ItlCatalogField $state 'catalogPinnedRoot' (Get-Vibecoding1cMcpRegistryRoot)
            $revision=Get-ItlCatalogField $state 'catalogPinnedRevision' ''
            if(-not $revision){$revision=((Get-GitOutputAt -Root $root -Arguments @('rev-parse','--verify','--end-of-options','HEAD^{commit}')) -join "`n").Trim()}
            if($revision -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$'){throw 'CATALOG_INVALID: current commit did not resolve to an immutable Git object'}
            $state['catalogPinnedRoot']=$root;$state['catalogPinnedRevision']=$revision
            if($revision -ceq $NoOpApplied.catalogRevision){
                $state.snapshot=$NoOpApplied.context.registryMetadata
                return [pscustomobject]@{reusedAppliedContext=$NoOpApplied.context;catalogRevision=$revision}
            }
        }
    }
    $state['catalogAttempted']=$true;$state['catalogSnapshot']=$null;$state['catalogError']=$null
    try{
        $commit=Get-ItlCatalogField $state 'catalogPinnedRevision' 'HEAD'
        if($refreshError){
            $reference=Get-ItlCatalogField (Read-ItlProductProjectSetting selection) 'catalogRevision'
            if($reference -cmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$'){$commit=$reference}
        }
        $snapshot=Read-ItlProductCatalogSnapshot -RepositoryRoot (Get-ItlCatalogField $state 'catalogPinnedRoot' (Get-Vibecoding1cMcpRegistryRoot)) -Commit $commit
        $snapshot|Add-Member -NotePropertyName stale -NotePropertyValue ([bool]$refreshError) -Force
        $state.catalogSnapshot=$snapshot;$state.snapshot=$snapshot.registry
        if($inputsMatch){$snapshot|Add-Member -NotePropertyName checkedNoOpInputs -NotePropertyValue $inputs -Force}
        if($refreshError){$state.error=$refreshError}
        return $snapshot
    }catch{
        $state.catalogError=[InvalidOperationException]::new('CATALOG_REFRESH_UNAVAILABLE: no validated new snapshot; use the previous applied context with a freshness warning or explicit setup when no valid baseline exists.',$_.Exception)
        $state.error=$state.catalogError
        throw $state.catalogError
    }
}

function Get-ItlProductProjectOperationContext {
    $operation=Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue
    if(-not $operation){return $null}
    if(-not $operation.Value.Contains('productContexts')){$operation.Value['productContexts']=@{}}
    $key=[IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\').ToLowerInvariant()
    if(-not $operation.Value.productContexts.ContainsKey($key) -and (Get-ItlCatalogField $operation.Value 'catalogSnapshot')){
        $binding=Get-ItlProductProjectBinding
        if($binding){
            $preferences=ConvertTo-Vibecoding1cMcpHashtable (Read-ItlProductProjectSetting selection)
            $effective=Get-ItlProductProjectEffectiveSnapshot $operation.Value.catalogSnapshot $preferences
            $context=Resolve-ItlProductProjectRuntimeContext -Snapshot $effective.snapshot -Binding $binding -Overrides (Get-ItlCatalogField $preferences 'overrides' @{}) -Conditions (ConvertTo-Agent1cHashtable (Get-ItlCatalogField $preferences 'conditionValues' @{})) -ProductVersion (Get-ItlCatalogField $preferences 'productVersion' '')
            $context['catalogPublication']=$effective.publication
            $context['registryMetadata']=$operation.Value.snapshot
            $operation.Value.productContexts[$key]=$context
        }
    }
    return $operation.Value.productContexts[$key]
}

function Set-ItlProductProjectOperationContext {
    param([object]$Context)
    $operation=Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue
    if(-not $operation){throw 'CATALOG_OPERATION_CONTEXT_REQUIRED: use the existing registry operation for a pinned context.'}
    if(-not $operation.Value.Contains('productContexts')){$operation.Value['productContexts']=@{}}
    $key=[IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\').ToLowerInvariant()
    $operation.Value.productContexts[$key]=$Context
}

function Resolve-ItlProductProjectEndpointIntent {
    param([object]$Source,[object]$Registry)
    $id=[string]$Source.endpoint.serverId
    $scope=if($Source.role -in @('code','graph')){'project'}else{'global'}
    $selection=@{servers=@(@{id=$id;hostId=$Source.endpoint.hostId;configId=(Get-ItlCatalogField $Source.endpoint 'configId' '')})}
    $server=@{id=$id;scope=$scope}
    $candidates=@(Get-Vibecoding1cMcpRemoteEndpointCandidates -Server $server -Selection $selection -IgnoreSelectedHost -ConfigId (Get-ItlCatalogField $Source.endpoint 'configId' '') -Registry $Registry | Where-Object {$_.hostId -ceq $Source.endpoint.hostId})
    if($candidates.Count -ne 1){throw "CATALOG_SOURCE_BINDING_INVALID: source '$($Source.sourceId)' does not have one exact host/server/config binding; retain the applied context and inspect registry metadata."}
    $candidate=$candidates[0]
    $url=[string](Get-ItlCatalogField $candidate 'url' '')
    $sourceBinding=Get-ItlCatalogField $Source 'binding' @{}
    $viewId=[string](Get-ItlCatalogField $sourceBinding 'viewId' '')
    if((Get-ItlCatalogField $sourceBinding 'mode') -eq 'view'){
        if($Source.role -ne 'productDocs' -or -not $viewId){throw 'CATALOG_SOURCE_BINDING_INVALID: a docs view requires its explicit view ID.'}
        $views=@((Get-ItlCatalogField $candidate 'viewBindings' @())|Where-Object {(Get-ItlCatalogField $_ 'viewId') -ceq $viewId})
        if($views.Count -ne 1 -or (Get-ItlCatalogField $views[0] 'capability') -cne 'product-docs-view-v1'){throw "CATALOG_SOURCE_VIEW_UNAVAILABLE: '$viewId' is not published by this exact endpoint; an unscoped URL cannot replace it."}
        $url=[string]$views[0].url
        $parentAddress=[Uri]$candidate.url;$viewAddress=[Uri]$url
        if($parentAddress.Scheme -cne $viewAddress.Scheme -or $parentAddress.Authority -cne $viewAddress.Authority){throw 'CATALOG_SOURCE_VIEW_UNAVAILABLE: the published view changes this source public origin.'}
    }
    $address=$null
    if(-not [Uri]::TryCreate($url,[UriKind]::Absolute,[ref]$address) -or $address.Scheme -notin @('http','https') -or $address.UserInfo -or $address.Fragment){throw 'CATALOG_SOURCE_URL_INVALID: the registry must publish an HTTP MCP URL without embedded credentials or fragments.'}
    $hostEntry=@($Registry.hosts|Where-Object {$_.hostId -ceq $Source.endpoint.hostId})[0]
    $configuration=@((Get-ItlCatalogField $hostEntry 'configurations' @())|Where-Object {(Get-ItlCatalogField $_ 'id') -ceq (Get-ItlCatalogField $Source.endpoint 'configId')})|Select-Object -First 1
    $published=[ordered]@{provenance='registry';configurationName=$null;configurationVersion=$null;indexedAt=$null;indexStatus=$null;publishedAt=(Get-ItlCatalogField $hostEntry 'publishedAt' (Get-ItlCatalogField $hostEntry 'hostPublishedAt'))}
    foreach($field in @('configurationName','configurationVersion','indexedAt')){
        $value=Get-ItlCatalogField $candidate $field
        if(-not $value){$value=Get-ItlCatalogField $configuration $field}
        $published[$field]=$value
    }
    $published.indexStatus=Get-ItlCatalogField $configuration 'nightlyIndexStatus'
    $scope=[ordered]@{nativeProjectId=(Get-ItlCatalogField $sourceBinding 'nativeProjectId' (Get-ItlCatalogField (Get-ItlCatalogField $candidate 'sourceIdentity' @{}) 'nativeProjectId'));namespace=(Get-ItlCatalogField $Source 'namespace')}
    return [ordered]@{sourceId=$Source.sourceId;role=$Source.role;hostId=$Source.endpoint.hostId;serverId=$id;configId=(Get-ItlCatalogField $Source.endpoint 'configId');namespace=$scope.namespace;viewId=$viewId;url=$url;scope='whole-source';readiness='unverified';expectedScope=$scope;registry=$published;versionPin=(Get-ItlCatalogField $sourceBinding 'versionPin' @{});declaredVersion=$published.configurationVersion;sourceFingerprint=(Get-ItlCatalogField $candidate 'sourceFingerprint')}
}

function Resolve-ItlProductProjectRuntimeContext {
    param([object]$Snapshot,[object]$Binding,[object]$Overrides=@{},[hashtable]$Conditions=@{},[string]$ProductVersion='')
    $context=ConvertTo-ItlCatalogCanonicalValue (Resolve-ItlProductContext -Snapshot $Snapshot -ProjectId $Binding.projectId -ProfileId (Get-ItlCatalogField $Binding 'profileId' '') -Overrides $Overrides -Conditions $Conditions -ProductVersion $ProductVersion)
    if($context.productId -cne $Binding.productId){throw 'CATALOG_PRODUCT_CHANGED: registry and tracked base product disagree; automatic update cannot switch the product or infobase.'}
    $products=@($Snapshot.catalog.products|Where-Object {$_.productId -ceq $context.productId})
    $projects=@($Snapshot.catalog.projects|Where-Object {$_.projectId -ceq $context.projectId})
    $context['productName']=$products[0].name;$context['projectName']=$projects[0].name
    $context['baseConfigurationVersion']=Get-ItlCatalogField $products[0] 'baseConfigurationVersion'
    $context['endpointIntents']=[ordered]@{}
    foreach($role in @('code','graph','productDocs')){
        if($context.roles[$role].resolution -eq 'resolved'){$context.endpointIntents[$role]=Resolve-ItlProductProjectEndpointIntent $context.roles[$role].source $Snapshot.registry}
    }
    $context['referenceIntents']=@(Get-ItlProductProjectReferenceIntents -Snapshot $Snapshot -Context $context)
    return $context
}

function Get-ItlProductProjectReferenceIntents {
    param([object]$Snapshot, [object]$Context)

    $sources = Get-ItlCatalogIndex @($Snapshot.catalog.sources) 'sourceId' 'sources'
    $profiles = Get-ItlCatalogField $Snapshot.catalog 'profiles' @()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ownIntents = Get-ItlCatalogField $Context 'endpointIntents' @{}
    foreach ($intent in $ownIntents.Values) {
        [void]$seen.Add((Get-ItlProductProjectEndpointBindingHash $intent))
    }

    $references = [ordered]@{}
    $borrowedLabels = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $records = @($profiles | Sort-Object { $_.profileId }) + @($Snapshot.catalog.products | Sort-Object { $_.productId })
    foreach ($record in $records) {
        if ($Context -and $record.productId -ceq $Context.productId) { continue }
        $profileId = [string](Get-ItlCatalogField $record 'profileId')
        foreach ($role in @('code','graph')) {
            $setting = Get-ItlCatalogField (Get-ItlCatalogField $record 'roles') $role
            if ((Get-ItlCatalogField $setting 'mode') -cne 'own') { continue }
            $source = $sources[$setting.sourceId]
            $originProductId = Get-ItlCatalogField (Get-ItlCatalogField $source 'origin') 'productId'
            $borrowed = $originProductId -and $record.productId -cne $originProductId
            $label = if ($borrowed) {
                $originProductId
            } elseif ($profileId) {
                $profileId
            } else {
                $record.productId
            }
            try {
                $intent = Resolve-ItlProductProjectEndpointIntent $source $Snapshot.registry
            } catch {
                Write-Warning "Optional MCP '$label-$role' was skipped: $($_.Exception.Message)"
                continue
            }
            $identity = Get-ItlProductProjectEndpointBindingHash $intent
            if ($seen.Contains($identity)) { continue }
            if ($references.Contains($identity) -and ($borrowed -or -not $borrowedLabels.Remove($identity))) { continue }
            if ($borrowed) { [void]$borrowedLabels.Add($identity) }
            # A changed binding must start off even in clients whose switch is keyed only by name.
            $intent['name'] = "itl-ref-$label-$role-$($identity.Substring(0, 12))"
            $references[$identity] = $intent
        }
    }
    $references.Values
}

function Get-ItlProductProjectEndpointBindingHash {
    param([object]$Intent)
    $binding = [ordered]@{}
    foreach ($field in @('role','hostId','serverId','configId','expectedScope','versionPin')) {
        $binding[$field] = Get-ItlCatalogField $Intent $field
    }
    return (Get-ItlCatalogHash $binding)
}

function Get-ItlProductProjectEffectiveSnapshot {
    param([object]$Snapshot,[object]$Preferences)
    $effective=$Snapshot;$overlays=@()
    foreach($pending in @(ConvertTo-Vibecoding1cMcpArray (Get-ItlCatalogField $Preferences 'pendingCatalogRecords' @()))){
        if($pending.collection -notin @('products','projects')){throw 'CATALOG_PENDING_RECORD_INVALID: only explicit product/project drafts are supported here.'}
        $field=Get-ItlCatalogRecordKey $pending.collection
        $id=[string](Get-ItlCatalogField $pending.record $field)
        $current=Get-ItlCatalogRecord $Snapshot.catalog $pending.collection $id
        if($current -and ((Get-ItlCatalogHash $current) -ceq (Get-ItlCatalogHash $pending.record) -or $pending.status -eq 'saved')){continue}
        if((Get-ItlCatalogHash $current) -cne $pending.baseRecordHash){throw 'CATALOG_PENDING_RECORD_CONFLICT: the public record changed; review the saved draft through catalog create/preview without replacing its ID.'}
        if(-not $overlays.Count){$effective=ConvertTo-ItlCatalogCanonicalValue $Snapshot}
        $effective.catalog=Set-ItlCatalogRecord $effective.catalog $pending.collection $pending.record
        $overlays+=@(@{collection=$pending.collection;recordId=$id;recordHash=(Get-ItlCatalogHash $pending.record);status=$pending.status})
    }
    if($overlays.Count){$null=Assert-ItlProductCatalog $effective.catalog $effective.relations $effective.registry}
    return [pscustomobject]@{snapshot=$effective;publication=@{state=$(if($overlays.Count){'local-pending'}else{'published'});baseRevision=$Snapshot.catalogRevision;localRecords=$overlays}}
}

function New-ItlProductProjectPreview {
    param([object]$Context,[string[]]$Clients,[switch]$IncludeClientSurfaces)
    Write-ItlWorkflowMcpStepMarker 'resolve-endpoints'
    try {
        $endpointSet=Get-Vibecoding1cMcpClientConfigEndpointSet -ProductContext $Context
        $Context=ConvertTo-ItlCatalogCanonicalValue $Context
        $Context['catalogIncludesClientSurfaces']=$IncludeClientSurfaces.IsPresent
        $Context['nativeRoleOverrides']=Get-ItlCatalogField $endpointSet 'roleOverrides' @{}
        $requests=@(Write-Vibecoding1cMcpClientConfig -Clients $Clients -EndpointSet $endpointSet -ReturnRequests -UsePinnedCatalog -IncludeClientSurfaces:$IncludeClientSurfaces)
    } finally { Write-ItlWorkflowMcpStepMarker 'resolve-endpoints' -End }
    $preferences=ConvertTo-Vibecoding1cMcpHashtable (Read-ItlProductProjectSetting selection)
    $overrides=ConvertTo-Vibecoding1cMcpHashtable (Get-ItlCatalogField $preferences 'clientOverrides' @{})
    $applied=Read-ItlProductProjectRecord applied
    $ownerState=Read-ItlManagedMcpState
    $lastWritten=Get-ItlCatalogField $ownerState 'lastWritten' @{}
    $whatIf=@(foreach($request in $requests){
        $copy=ConvertTo-ItlCatalogCanonicalValue $request;$key="$($request.client)/$($request.owner)"
        $copy['acceptedOwnedKeys']=@(Get-ItlManagedMcpOwnerKeys -Client $request.client -Owner $request.owner)
        $copy['preserveOwnedKeys']=@()
        [pscustomobject]$copy
    })
    $inputs=@($script:ConfigPath,(Get-Vibecoding1cMcpSelectionPath))
    Write-ItlWorkflowMcpStepMarker 'build-client-plan'
    try {
        $plan=Write-ItlClientMcpEndpointSet -Requests $whatIf -AdditionalInputPaths $inputs -PreserveUserChanges -ReturnPlan
    } finally { Write-ItlWorkflowMcpStepMarker 'build-client-plan' -End }
    Write-ItlWorkflowMcpStepMarker 'compare-client-entries'
    try {
        $changes=@(foreach($request in $requests){
            $key="$($request.client)/$($request.owner)";$entries=Read-ItlClientMcpEntries $request.client
            $projection=@($plan.projections|Where-Object {$_.client -eq $request.client -and $_.owner -eq $request.owner})[0]
            $owned=@(Get-ItlManagedMcpOwnerKeys -Client $request.client -Owner $request.owner)
            $plannedRequest=@($plan.requests|Where-Object {$_.client -eq $request.client -and $_.owner -eq $request.owner})[0]
            $names=@(@($owned)+@($plannedRequest.endpoints|ForEach-Object {ConvertTo-ItlClientMcpKey $_.name $request.client})|Select-Object -Unique)
            $previousProof=Get-ItlCatalogField (Get-ItlCatalogField $applied 'proof' @{}) $key @{}
            $baseline=Get-ItlCatalogField $lastWritten $key @{}
            foreach($name in $names){
                $isReference = $name -like 'itl-ref-*'
                $current=Get-ItlMcpOwnedSemanticSignature $entries @($name) -IgnoreReferenceSwitch
                $desired=Get-ItlMcpOwnedSemanticSignature $projection.entries @($name) -IgnoreReferenceSwitch
                $old=Get-ItlCatalogField (Get-ItlCatalogField $previousProof 'signatures' @{}) $name
                if ($isReference -and $old) {
                    $oldEntries = ConvertTo-Vibecoding1cMcpHashtable ($old | ConvertFrom-Json)
                    $old = Get-ItlMcpOwnedSemanticSignature $oldEntries @($name) -IgnoreReferenceSwitch
                }
                $explicit=$name -in @($overrides[$key])
                $unownedCollision=$entries.Contains($name) -and $name -notin $owned -and $name -in @($request.endpoints|ForEach-Object {ConvertTo-ItlClientMcpKey $_.name $request.client})
                if ($isReference -and $name -in @($plannedRequest.endpoints | ForEach-Object name)) { $unownedCollision = $false }
                $pointerChanged=$false
                if ($request.owner -eq 'itl-code-mode' -and $name -ceq 'itl') {
                    $existingPointer=Get-ItlCatalogField (Get-ItlCatalogField $ownerState 'codeMode') $key
                    $pointerChanged=(Get-ItlCatalogHash $existingPointer) -cne (Get-ItlCatalogHash $request.codeMode)
                }
                if($current -ceq $desired -and -not $pointerChanged -and -not $explicit -and -not $unownedCollision){continue}
                # The owner write receipt separates ITL's own writes from user edits.
                # A managed writer outside this apply (facade or MCP refresh) can
                # move an owned entry past the applied proof; that is not a local edit.
                $itlWritten=$entries.Contains($name) -and $name -in $owned -and (Get-ItlCatalogField $baseline $name) -ceq (Get-StringSha256 $current)
                if (!$old -and $request.owner -eq 'ondemand-facade' -and $name -cin $owned -and
                    $name -cin (Get-ItlCatalogField (Get-ItlCatalogField $plannedRequest 'reproducedFacade') 'names' @())) {
                    $itlWritten=$true
                }
                $status='managed-change'
                if($explicit){$status='local-override'}
                elseif($old -and $current -cne $old -and -not $itlWritten){$status=if($desired -cne $old -and $current -cne $desired){'conflict'}else{'local-override'}}
                elseif(-not $old -and $entries.Contains($name) -and -not $itlWritten){$status='local-override'}
                elseif(-not $entries.Contains($name)){$status='addition'}
                elseif(-not $projection.entries.Contains($name)){$status='retirement'}
                [pscustomobject]@{client=$request.client;owner=$request.owner;name=$name;status=$status;owned=($name -in $owned)}
            }
        })
    } finally { Write-ItlWorkflowMcpStepMarker 'compare-client-entries' -End }
    # Private plans contain native entries; the user-facing projection below
    # intentionally contains no headers, env values or other private fields.
    $settingsIntent = @{settings=$Context.settingsHash;clients=@($Clients|Sort-Object -Unique);roleOverrides=$Context.nativeRoleOverrides;endpoints=@($endpointSet.allEndpoints|ForEach-Object {@{name=(Get-Vibecoding1cMcpEndpointClientName $_);url=$_.url;timeout=(Get-ItlCatalogField $_ 'toolTimeoutSeconds' 300)}})}
    $gatewayIntents=@($requests | Where-Object { $_.owner -eq 'itl-code-mode' } | ForEach-Object {
        @{client=$_.client;pointer=(Get-ItlCatalogHash $_.codeMode)}
    })
    if ($gatewayIntents.Count) { $settingsIntent['gateway']=$gatewayIntents }
    $references = Get-ItlCatalogField $endpointSet 'referenceIntents' @()
    if ($references.Count) {
        $settingsIntent['references'] = @($references | ForEach-Object { @{name=$_.name;url=$_.url} })
    }
    return [pscustomobject]@{context=$Context;endpointSet=$endpointSet;requests=$requests;plan=$plan;preferences=$preferences;changes=$changes;applied=$applied;settingsIntentHash=(Get-ItlCatalogHash $settingsIntent)}
}

function Test-ItlProductProjectPreviewClientChanges {
    param([object]$Preview,[string]$Decision='')
    return @($Preview.changes|Where-Object {($_.status -in @('managed-change','addition','retirement','conflict')) -or ($_.status -eq 'local-override' -and $_.owned -and $Decision -eq 'registry')}).Count -gt 0
}

function Test-ItlProductProjectPreviewAlreadyApplied {
    param([object]$Preview,[object]$Chosen,[string]$Decision='')
    $applied=$Preview.applied
    if(-not $applied -or $applied.configurationState -ne 'configured' -or (Test-ItlProductProjectPreviewClientChanges $Preview $Decision)){return $false}
    if((Get-ItlProductProjectResolvedHash $applied.context) -cne (Get-ItlProductProjectResolvedHash $Chosen.context)){return $false}
    if((Get-ItlCatalogHash (Get-ItlCatalogField $applied.context 'nativeRoleOverrides' @{})) -cne (Get-ItlCatalogHash (Get-ItlCatalogField $Chosen.context 'nativeRoleOverrides' @{}))){return $false}
    if((Get-ItlCatalogField $Chosen.context 'catalogIncludesClientSurfaces' $false) -and -not (Get-ItlCatalogField $applied.context 'catalogIncludesClientSurfaces' $false)){return $false}
    # A caller can request a subset of the configured clients. Its client-list
    # hash must not replace a current project-wide receipt. Every requested
    # owner still needs existing proof; a new client must take the normal apply.
    foreach($request in @($Preview.requests)){
        $proof=Get-ItlCatalogField (Get-ItlCatalogField $applied 'proof' @{}) "$($request.client)/$($request.owner)"
        if (!$proof) { return $false }
        if ($request.owner -eq 'itl-code-mode' -and (Get-ItlCatalogField $proof 'pointerHash') -cne (Get-ItlCatalogHash $request.codeMode)) { return $false }
    }
    return (Get-ItlCatalogHash (Read-ItlProductProjectSetting selection)) -ceq (Get-ItlCatalogHash $Chosen.preferences)
}

function Get-ItlProductProjectSourceSummary {
    param([object]$Context)
    return @(foreach($role in @('code','graph')){
        $resolved=Get-ItlCatalogField $Context.roles $role
        if((Get-ItlCatalogField $resolved 'resolution') -ne 'resolved'){continue}
        $source=Get-ItlCatalogField $resolved 'source'
        $origin=Get-ItlCatalogField $source 'origin'
        $usage=Get-ItlCatalogField $resolved 'usage'
        $status=if(-not $origin -or -not $usage){'incomplete'}elseif($usage -eq 'project' -and (Get-ItlCatalogField $origin 'projectId') -cne $Context.projectId){'needs-review'}else{'declared'}
        [ordered]@{role=$role;sourceId=$source.sourceId;origin=$origin;usage=$usage;limitations=(Get-ItlCatalogField $resolved 'limitations');descriptionStatus=$status;registry=(Get-ItlCatalogField (Get-ItlCatalogField $Context.endpointIntents $role) 'registry');nativeReadiness='unverified'}
    })
}

function Show-ItlProductProjectPreview {
    param([object]$Preview)
    [pscustomobject]@{project=$Preview.context.projectName;product=$Preview.context.productName;projectDifferences=(Get-ItlCatalogField $Preview.context 'projectContext');sources=@(Get-ItlProductProjectSourceSummary $Preview.context);catalogRevision=$Preview.context.catalogRevision;changes=@($Preview.changes|Select-Object client,name,status);activeClientContext='unverified';integrationState='intent-unverified'}
}

function Resolve-ItlProductProjectPreviewDecision {
    param([object]$Preview,[ValidateSet('','keep-local','registry','defer')][string]$Decision='', [bool]$AllowPrompt=$false)
    $conflicts=@($Preview.changes|Where-Object status -eq conflict)
    if($conflicts.Count -and -not $Decision){
        if(-not $AllowPrompt){throw 'CATALOG_CONFLICT_NEEDS_USER_ACTION: no settings or main phase were started. Run catalog preview and choose keep-local, registry or defer, then repeat the original command.'}
        Show-ItlProductProjectPreview $Preview|Format-List|Out-Host
        $answer=(Read-Host 'Catalog conflict: keep-local / registry / defer').Trim().ToLowerInvariant()
        if($answer -notin @('keep-local','registry','defer')){throw 'CATALOG_CONFLICT_NEEDS_USER_ACTION: no valid decision was supplied; no settings or main phase were started.'}
        $Decision=$answer
    }
    if($Decision -eq 'defer' -and -not $Preview.applied){throw 'CATALOG_DEFER_BASELINE_MISSING: first association has no applied baseline; cancel it or select the project explicitly after resolving local settings.'}
    $preferences=ConvertTo-ItlCatalogCanonicalValue $Preview.preferences
    # An ordinary writer consumes the applied view pinned by startup. That
    # projection is not a new decision about the deferred registry update.
    $defer=Get-ItlCatalogField $preferences 'defer'
    $retainPinnedDefer=-not $Decision -and $Preview.applied -and $defer -and
        $defer.catalogRevision -ceq $Preview.context.catalogRevision -and $defer.catalogRevision -ceq $Preview.applied.catalogRevision
    $overrides=ConvertTo-Vibecoding1cMcpHashtable (Get-ItlCatalogField $preferences 'clientOverrides' @{})
    foreach($change in @($Preview.changes)){
        $key="$($change.client)/$($change.owner)"
        if(($change.status -eq 'local-override' -and ($Decision -ne 'registry' -or -not $change.owned)) -or ($change.status -eq 'conflict' -and $Decision -ne 'registry')){
            $overrides[$key]=@(@($overrides[$key])+@($change.name)|Where-Object {$_}|Select-Object -Unique)
        }elseif($change.status -in @('conflict','local-override') -and $Decision -eq 'registry'){$overrides[$key]=@($overrides[$key]|Where-Object {$_ -cne $change.name})}
    }
    $preferences['clientOverrides']=$overrides
    if($Decision -eq 'defer'){$preferences['defer']=@{settingsIntentHash=$Preview.settingsIntentHash;knowledgeHash=$Preview.context.knowledgeHash;catalogRevision=$Preview.applied.catalogRevision}}
    elseif($preferences.Contains('defer') -and -not $retainPinnedDefer){$preferences.Remove('defer')}
    $requests=@(foreach($original in $Preview.requests){
        $request=ConvertTo-ItlCatalogCanonicalValue $original;$key="$($request.client)/$($request.owner)"
        $owned=@(Get-ItlManagedMcpOwnerKeys -Client $request.client -Owner $request.owner)
        $request['preserveOwnedKeys']=@($owned|Where-Object {$_ -in @($overrides[$key])})
        $request['endpoints']=@($request.endpoints|Where-Object {(ConvertTo-ItlClientMcpKey $_.name $request.client) -notin @($overrides[$key])})
        $request['acceptedOwnedKeys']=@($Preview.changes|Where-Object {$_.client -eq $request.client -and $_.owner -eq $request.owner -and $_.status -in @('conflict','local-override') -and $_.owned -and $Decision -eq 'registry'}|ForEach-Object {$_.name})
        [pscustomobject]$request
    })
    $context=if($Decision -eq 'defer'){ConvertTo-ItlCatalogCanonicalValue $Preview.applied.context}else{ConvertTo-ItlCatalogCanonicalValue $Preview.context}
    $context['nativeClientOverrides']=$overrides
    $preferences['catalogRevision']=$context.catalogRevision
    $context['settingsIntentHash']=if($Decision -eq 'defer'){Get-ItlCatalogField $Preview.applied.context 'settingsIntentHash'}else{$Preview.settingsIntentHash}
    $proofRequests=$null
    if($Decision -eq 'defer'){$proofRequests=$requests;$requests=@()}
    return [pscustomobject]@{context=$context;requests=$requests;preferences=$preferences;proofRequests=$proofRequests;deferred=($Decision -eq 'defer')}
}

function Set-ItlProductProjectAppliedContext {
    param([object]$Applied,[string]$Reason='')
    if(-not $Applied -or (Get-ItlCatalogHash $Applied.context) -cne $Applied.contextHash){throw 'CATALOG_BASELINE_MISSING: no valid applied context is available; use catalog preview/select after restoring access, without guessing IDs or changing the infobase.'}
    $state=(Get-Variable ItlMcpRegistryOperation -Scope Script).Value
    $state.snapshot=Get-ItlCatalogField $Applied.context 'registryMetadata'
    if(-not $state.snapshot){throw 'CATALOG_BASELINE_MISSING: the saved context has no pinned endpoint metadata; repeat explicit setup with a validated catalog.'}
    # Retain one effective revision. An observed latest tip is not the deferred
    # context and must not leak through nested legacy endpoint consumers.
    try{
        if((Get-ItlCatalogField (Get-ItlCatalogField $state 'catalogSnapshot') 'catalogRevision') -cne $Applied.catalogRevision){$state.catalogSnapshot=Read-ItlProductCatalogSnapshot (Get-Vibecoding1cMcpRegistryRoot) $Applied.catalogRevision}
        $state.catalogError=$null
    }
    catch{$state.catalogSnapshot=$null;$state.catalogError=[InvalidOperationException]::new('CATALOG_PINNED_OBJECT_UNAVAILABLE: use the saved selected projection; full old catalog objects are unavailable.')}
    $state['catalogAttempted']=$true;$state.attempted=$true
    $state['warningShown']=$true
    Set-ItlProductProjectOperationContext $Applied.context
    if($Reason){Write-Warning $Reason}
}

function Get-ItlProductProjectPublisherContext {
    param([object]$Snapshot,[object]$Applied)
    # A validated new snapshot may change publication metadata without changing
    # any effective setting. Reuse only the existing checked receipt and exact
    # catalog/relation blobs; any input/registry business change uses full preview.
    $inputs=Get-ItlCatalogField $Snapshot 'checkedNoOpInputs'
    if(-not $inputs -or -not $Applied -or $Applied.configurationState -ne 'configured' -or
        (Get-ItlProductProjectNoOpIdentity $inputs) -cne (Get-ItlProductProjectNoOpIdentity $Applied.noOpInputs)){return $null}
    foreach($path in @('registry.json','catalog/catalog.json','catalog/product-relations.json')){
        $old=Get-ItlCatalogField $Applied.context.inputGitObjectIds $path
        $new=Get-ItlCatalogField $Snapshot.inputGitObjectIds $path
        if($old -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$' -or $new -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$'){return $null}
        if($path -ne 'registry.json' -and $old -cne $new){return $null}
    }
    $before=ConvertTo-ItlCatalogCanonicalValue (Get-ItlCatalogField $Applied.context 'registryMetadata')
    $after=ConvertTo-ItlCatalogCanonicalValue $Snapshot.registry
    if(-not $before -or -not $after -or -not (Get-ItlCatalogField $Applied.context 'catalogPublication')){return $null}
    $before.Remove('publishedAt');$after.Remove('publishedAt')
    if((Get-ItlCatalogHash $before) -cne (Get-ItlCatalogHash $after)){return $null}
    $context=ConvertTo-ItlCatalogCanonicalValue $Applied.context
    $context.catalogRevision=$Snapshot.catalogRevision
    $context.inputGitObjectIds=ConvertTo-ItlCatalogCanonicalValue $Snapshot.inputGitObjectIds
    $context.registryMetadata=ConvertTo-ItlCatalogCanonicalValue $Snapshot.registry
    $context.catalogPublication.baseRevision=$Snapshot.catalogRevision
    return $context
}

function Register-ItlProductProjectPostCopyVerification {
    param([switch]$IncludeClientSurfaces)
    # update-workflow post-copy only. The legacy MCP writer that follows in the
    # same post-copy reuses this full catalog verification instead of building
    # a second identical preview; see Test-ItlProductProjectPostCopyVerified.
    # Never alters the caller's catalog outcome: without a record the writer
    # takes its ordinary full preview.
    Remove-Variable ItlProductProjectPostCopyVerification -Scope Script -ErrorAction SilentlyContinue
    if(-not (Get-Variable ItlWorkflowPostCopyDefersClientSurfaces -Scope Script -ValueOnly -ErrorAction SilentlyContinue)){return}
    try{
        $clients=@(Get-ConfigValue -Path aiRules.tools -Default @()|Where-Object {$_}|Select-Object -Unique)
        if(-not $clients.Count){$clients=@(Get-ItlActiveClient)}
        $script:ItlProductProjectPostCopyVerification=@{root=[string]$script:ProjectRoot;context=(Get-ItlProductProjectOperationContext);clients=$clients
            includeClientSurfaces=$IncludeClientSurfaces.IsPresent;selectionHash=(Get-ItlCatalogHash (Read-ItlProductProjectSetting selection))}
    }catch{Remove-Variable ItlProductProjectPostCopyVerification -Scope Script -ErrorAction SilentlyContinue}
}

function Get-ItlProductProjectProvenMcpPlan {
    param([object]$Applied,[string[]]$Clients,[object[]]$RetainedRequests=@())

    $proof = Get-ItlCatalogField $Applied 'proof' @{}
    $ownedKeys = @(foreach ($client in $Clients) {
        $owner = if (Get-ItlCatalogField $proof "$client/itl-code-mode") { 'itl-code-mode' } else { 'vibecoding1c' }
        $ownerKey = "$client/$owner"
        $entry = Get-ItlCatalogField $proof $ownerKey
        $request = $RetainedRequests | Where-Object { $_.client -eq $client -and $_.owner -eq $owner }
        $retained = @(Get-ItlCatalogField $request 'preserveOwnedKeys' @())
        foreach ($name in @($entry.names | Where-Object { $_ -notin $retained })) {
            $signature = Get-ItlCatalogField $entry.signatures $name
            if ($signature -and $signature -cne (Get-ItlMcpOwnedSemanticSignature -Container ([ordered]@{}) -Names @($name))) {
                [pscustomobject]@{ownerKey=$ownerKey;name=$name;entryExpected=$true}
            }
        }
        if ($retained.Count) {
            $entries = Read-ItlClientMcpEntries -Client $client
            foreach ($name in $retained) {
                [pscustomobject]@{ownerKey=$ownerKey;name=$name;entryExpected=$entries.Contains($name)}
            }
        }
    })
    return [pscustomobject]@{ownedKeys=$ownedKeys}
}

function Test-ItlProductProjectPostCopyVerified {
    param([string[]]$Clients,[switch]$IncludeClientSurfaces,[scriptblock]$OnPrepared=$null)
    if(-not (Get-Variable ItlWorkflowPostCopyDefersClientSurfaces -Scope Script -ValueOnly -ErrorAction SilentlyContinue)){return $false}
    $verified=Get-Variable ItlProductProjectPostCopyVerification -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if(-not $verified -or $verified.root -cne [string]$script:ProjectRoot){return $false}
    # The exact context object verified in this operation; any later context
    # replacement, client, surface or private-selection change takes the preview.
    $context=Get-ItlProductProjectOperationContext
    if($null -eq $context -or -not [object]::ReferenceEquals($context,$verified.context)){return $false}
    if($IncludeClientSurfaces -and -not $verified.includeClientSurfaces){return $false}
    if(@($Clients|Where-Object {$_ -notin @($verified.clients)}).Count){return $false}
    if((Get-ItlCatalogHash (Read-ItlProductProjectSetting selection)) -cne $verified.selectionHash){return $false}
    $applied=Read-ItlProductProjectRecord applied
    if(-not $applied -or $applied.configurationState -ne 'configured'){return $false}
    $proof=Get-ItlCatalogField $applied 'proof' @{}
    $proofKeys=@(Get-ItlCatalogKeys $proof)
    foreach($client in @($Clients)){if(-not @($proofKeys|Where-Object {$_ -like "$client/*"}).Count){return $false}}
    # Another writer since the verification (client surfaces) must have left
    # every catalog-owned entry exactly as proven and added no owned key.
    # Any unreadable state returns to the full preview, which reports it.
    try{
        foreach($key in $proofKeys){
            $entry=Get-ItlCatalogField $proof $key
            if(@(Get-ItlManagedMcpOwnerKeys -Client $entry.client -Owner $entry.owner|Where-Object {$_ -notin @($entry.names)}).Count){return $false}
        }
        Assert-ItlProductProjectClientProof $proof
    }catch{return $false}
    if ($null -ne $OnPrepared) { & $OnPrepared (Get-ItlProductProjectProvenMcpPlan -Applied $applied -Clients $Clients) | Out-Null }
    return $true
}

function Assert-ItlProductProjectOperationIdle {
    $operation=Read-ItlProductProjectRecord operation
    if($operation -and $operation.status -notin @('completed','restored','cancelled')){throw 'CATALOG_OPERATION_PENDING: the main phase was not started. Use -Action vibecoding1c-mcp-status -CatalogAction status, then vibecoding1c-mcp-select -CatalogAction resume or restore on the pinned operation.'}
}

function Set-ItlProductProjectMcpSelection {
    param([ValidateSet('','keep-local','registry','defer')][string]$Decision='', [bool]$AllowPrompt=$false)

    Assert-ItlProductProjectOperationIdle
    if (-not (Get-ItlProductProjectBinding)) {
        Set-Vibecoding1cMcpSelection -AllowPrompt:$AllowPrompt
        return
    }

    Invoke-Vibecoding1cMcpRegistryOperation {
        # Pin the registry and catalog together before either selection or client planning.
        $null = Read-ItlProductProjectSnapshot
        Set-Vibecoding1cMcpSelection -AllowPrompt:$AllowPrompt

        # The selection switches are local to the edit. The client plan reads the
        # complete saved selection, including previously selected servers.
        $McpScope = $McpServerId = $McpProvider = $McpConfigId = $McpHostId = $McpLocalScope = ''
        Initialize-ItlProductProjectContext -Decision $Decision -AllowPrompt:$AllowPrompt
    }
}

function Test-ItlProductProjectAppliedBinding {
    param([object]$Applied,[object]$Binding)
    if(-not $Applied -or -not $Binding){return $false}
    $context=$Applied.context
    # An omitted profile can be supplied by the registered project's defaults.
    $profile=Get-ItlCatalogField $Binding 'profileId'
    $family=Get-ConfigValue -Path baseConfigurationVersion -Default ''
    $appliedFamily=Get-ItlCatalogField $context 'baseConfigurationVersion'
    return ($context.projectId -ceq $Binding.projectId -and $context.productId -ceq $Binding.productId -and
        (-not $profile -or $profile -ceq (Get-ItlCatalogField $context 'profileId')) -and
        (-not $family -or -not $appliedFamily -or $family -ceq $appliedFamily))
}

function Initialize-ItlProductProjectContext {
    param([ValidateSet('','keep-local','registry','defer')][string]$Decision='', [bool]$AllowPrompt=$false,[switch]$IncludeClientSurfaces,[string]$StartupAction='')
    Assert-ItlProductProjectOperationIdle
    $binding=Get-ItlProductProjectBinding
    if(-not $binding){return}
    $applied=Read-ItlProductProjectRecord applied
    $matchesBinding=Test-ItlProductProjectAppliedBinding $applied $binding
    $preferences=ConvertTo-Vibecoding1cMcpHashtable (Read-ItlProductProjectSetting selection)
    $publisherContext=$null
    Write-ItlWorkflowMcpStepMarker 'resolve-catalog'
    try{
        $noOpApplied=if(-not $Decision -and $matchesBinding){$applied}else{$null}
        $snapshot=Read-ItlProductProjectSnapshot -NoOpApplied $noOpApplied -IncludeClientSurfaces:$IncludeClientSurfaces
        $reused=Get-ItlCatalogField $snapshot 'reusedAppliedContext'
        if($reused){Set-ItlProductProjectOperationContext $reused;Register-ItlProductProjectPostCopyVerification -IncludeClientSurfaces:$IncludeClientSurfaces;return}
        if((Get-ItlCatalogField $snapshot 'stale' $false) -and $applied){
            if(-not $matchesBinding){throw 'CATALOG_REFRESH_UNAVAILABLE: saved MCP context differs from the tracked binding. Restore catalog access and repeat catalog preview/select.'}
            Set-ItlProductProjectAppliedContext $applied 'Catalog is offline; the validated applied revision is retained without client writes.'
            return
        }
        $publisherContext=if(-not $Decision -and -not (Get-ItlCatalogField $preferences 'defer')){Get-ItlProductProjectPublisherContext $snapshot $noOpApplied}else{$null}
        if(-not $publisherContext){
            $effective=Get-ItlProductProjectEffectiveSnapshot $snapshot $preferences
            $context=Resolve-ItlProductProjectRuntimeContext -Snapshot $effective.snapshot -Binding $binding -Overrides (Get-ItlCatalogField $preferences 'overrides' @{}) -Conditions (ConvertTo-Agent1cHashtable (Get-ItlCatalogField $preferences 'conditionValues' @{})) -ProductVersion (Get-ItlCatalogField $preferences 'productVersion' '')
            $context['catalogPublication']=$effective.publication
        }
    }catch{
        if($matchesBinding){Set-ItlProductProjectAppliedContext $applied ('Catalog refresh/validation failed; continuing with applied revision '+$applied.catalogRevision+'. Freshness and current native readiness are unverified.');return}
        # A branch may have no matching private snapshot. Only the optional
        # startup refresh may be left unresolved.
        # Explicit setup, pending recovery and validation errors remain strict.
        if (-not $Decision -and $_.Exception.Message -like 'CATALOG_REFRESH_UNAVAILABLE:*' -and
            $StartupAction -in @('new-dev-branch','new-extension-dev-branch','fork-dev-branch','activate-dev-branch-context',
                'init-dev-branch-extension','set-dev-branch-extension','dump-dev-branch-extension','update-dev-branch-base',
                'begin-verification-change','complete-verification-change','begin-one-off-proof','complete-one-off-proof',
                'check-dev-branch','verify-dev-branch','get-review-scope','export-dev-branch-result','close-dev-branch',
                'refresh-dev-branch','refresh-dev-branch-lite','refresh-all-dev-branches','sync-dev-branches',
                'reset-dev-branch','switch-dev-branch','switch-master','sync-master') -and
            (Get-ItlCatalogField $script:ItlMcpRegistryOperation 'catalogRefreshError')) {
            # Prevent lazy resolution from a stale catalog for this root only.
            Set-ItlProductProjectOperationContext $null
            Write-Warning 'Catalog offline. No matching MCP context in use. Keeping the tracked binding and client settings. Continue with local inputs. Retry catalog sync after connectivity returns.'
            return
        }
        throw
    }finally { Write-ItlWorkflowMcpStepMarker 'resolve-catalog' -End }
    if($publisherContext){
        $savePrivate=(Get-ItlCatalogField $preferences 'catalogRevision') -cne $publisherContext.catalogRevision
        $preferences['catalogRevision']=$publisherContext.catalogRevision
        $inputs=$snapshot.checkedNoOpInputs
        $null=Invoke-ItlProductProjectClientApply -Context $publisherContext -Requests @() -SavePrivateSelection:$savePrivate -PrivateSelection $preferences -ExpectedInputStates $inputs.files -ExpectedOwnerState (Get-ItlCatalogField $inputs.files (Get-ItlManagedMcpStatePath))
        Set-ItlProductProjectOperationContext $publisherContext
        Register-ItlProductProjectPostCopyVerification -IncludeClientSurfaces:$IncludeClientSurfaces
        Write-Host 'Catalog context updated; client MCP settings unchanged.'
        return
    }
    if(Get-ItlCatalogField $snapshot 'stale' $false){Write-Warning 'Catalog is offline; this root is materialized from a validated cached Git snapshot. Freshness and native readiness are unverified.'}
    $family=Get-ConfigValue -Path baseConfigurationVersion -Default ''
    if($family -and $context.baseConfigurationVersion -and $family -cne $context.baseConfigurationVersion){throw 'CATALOG_PRODUCT_FAMILY_CHANGED: automatic catalog update cannot change the local product family or infobase; review the project record before continuing.'}
    $context['registryMetadata']=$snapshot.registry
    $clients=@(Get-ConfigValue -Path aiRules.tools -Default @()|Where-Object {$_}|Select-Object -Unique)
    if(-not $clients.Count){$clients=@(Get-ItlActiveClient)}
    $cachedInputs=Get-ItlCatalogField $applied 'noOpInputs'
    if(-not $Decision -and $applied -and $applied.configurationState -eq 'configured' -and $cachedInputs -and
        (Get-ItlProductProjectResolvedHash $applied.context) -ceq (Get-ItlProductProjectResolvedHash $context) -and
        (-not $IncludeClientSurfaces -or (Get-ItlCatalogField $cachedInputs 'includeClientSurfaces' $false))){
        $currentInputs=Get-ItlProductProjectNoOpInputs $applied.proof -IncludeClientSurfaces:([bool](Get-ItlCatalogField $cachedInputs 'includeClientSurfaces' $false))
        if((Get-ItlProductProjectNoOpIdentity $cachedInputs) -ceq (Get-ItlProductProjectNoOpIdentity $currentInputs)){Set-ItlProductProjectOperationContext $applied.context;Register-ItlProductProjectPostCopyVerification -IncludeClientSurfaces:$IncludeClientSurfaces;return}
    }
    $preview=New-ItlProductProjectPreview $context $clients -IncludeClientSurfaces:$IncludeClientSurfaces
    $defer=Get-ItlCatalogField $preferences 'defer'
    if(-not $Decision -and $applied -and $defer -and $defer.settingsIntentHash -ceq $preview.settingsIntentHash -and $defer.knowledgeHash -ceq $context.knowledgeHash){Set-ItlProductProjectAppliedContext $applied 'Catalog update remains explicitly deferred; the applied revision and local overrides are retained.';return}
    $chosen=Resolve-ItlProductProjectPreviewDecision $preview -Decision $Decision -AllowPrompt:$AllowPrompt
    $privateChanged=(Get-ItlCatalogHash $preferences) -cne (Get-ItlCatalogHash $chosen.preferences)
    $hasClientChanges=Test-ItlProductProjectPreviewClientChanges $preview $Decision
    if(-not $chosen.deferred -and -not $hasClientChanges){$chosen.proofRequests=$chosen.requests;$chosen.requests=@()}
    if(Test-ItlProductProjectPreviewAlreadyApplied $preview $chosen $Decision){
        $newInputs=Get-ItlProductProjectNoOpInputs $applied.proof -IncludeClientSurfaces:$IncludeClientSurfaces
        if((Get-ItlProductProjectNoOpIdentity $cachedInputs) -cne (Get-ItlProductProjectNoOpIdentity $newInputs)){$applied['noOpInputs']=$newInputs;Write-ItlProductProjectRecord applied $applied}
        # A narrower preview did not replace the applied receipt. Nested owners
        # must retain that receipt's exact context and full hash.
        Set-ItlProductProjectOperationContext $applied.context;Register-ItlProductProjectPostCopyVerification -IncludeClientSurfaces:$IncludeClientSurfaces;return
    }
    $null=Invoke-ItlProductProjectClientApply -Context $chosen.context -Requests $chosen.requests -ProofRequests $chosen.proofRequests -SavePrivateSelection:$privateChanged -PrivateSelection $chosen.preferences -ExpectedInputStates $preview.plan.fileStates -ExpectedOwnerState $preview.plan.ownerState
    if($chosen.deferred){Set-ItlProductProjectAppliedContext (Read-ItlProductProjectRecord applied) 'Catalog changes deferred; current local settings were preserved on the prior revision.'}
    else{Set-ItlProductProjectOperationContext $chosen.context;Register-ItlProductProjectPostCopyVerification -IncludeClientSurfaces:$IncludeClientSurfaces;if($hasClientChanges){Write-Host 'Catalog settings applied. Reload the client/new session and verify tools before treating the active MCP context as updated.'}else{Write-Host 'Catalog context updated; client MCP settings unchanged.'}}
}

function Get-ItlProductProjectResolvedHash {
    param([object]$Context)
    $projection=[ordered]@{}
    foreach($field in @('catalogRevision','projectId','productId','profileId','roles','links','projectContext','knowledgeContext','settingsHash','knowledgeHash','endpointIntents','baseConfigurationVersion','projectName','productName','catalogPublication','inputGitObjectIds')){$projection[$field]=Get-ItlCatalogField $Context $field}
    $references = Get-ItlCatalogField $Context 'referenceIntents' @()
    if ($references.Count) { $projection['referenceIntents'] = $references }
    return Get-ItlCatalogHash $projection
}

function Get-ItlProductProjectNoOpIdentity {
    param([object]$Inputs)

    $identity = ConvertTo-Agent1cHashtable $Inputs
    if ($identity.Contains('dependencyState')) {
        $identity['files'] = ConvertTo-Agent1cHashtable $identity.files
        $identity.files.Remove((Join-Path $script:ProjectRoot '.agent-1c/dependency-lock.json'))
    }
    return Get-ItlCatalogHash $identity
}

function Get-ItlProductProjectNoOpInputs {
    param([object]$Proof,[switch]$IncludeClientSurfaces)
    $paths=@($script:ConfigPath,(Get-Vibecoding1cMcpSelectionPath),(Get-ItlManagedMcpStatePath),(Join-Path $script:ProjectRoot '.dev.env'),(Get-Vibecoding1cMcpLocalPath 'state.json'),(Get-Vibecoding1cMcpLocalPath 'config.env'),(Join-Path (Get-Vibecoding1cMcpDistributionRoot) 'vibecoding1c-mcp.manifest.json'),(Join-Path (Get-Vibecoding1cMcpDistributionRoot) 'config.env'))
    foreach($key in @(Get-ItlCatalogKeys $Proof)){
        $paths+=@($Proof[$key].paths)
        if ($key -like '*/itl-code-mode') {
            $pointer=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') $key
            if ($pointer -and $pointer.sha256 -cmatch '^[0-9a-f]{64}$' -and $pointer.binarySha256 -cmatch '^[0-9a-f]{64}$') {
                $paths+=Join-Path $script:ProjectRoot ('.agent-1c/mcp/code-mode/'+$pointer.sha256+'.json')
                $paths+=Get-ItlCodeModeExecutablePath $pointer.binarySha256
                if ($key -eq 'codex/itl-code-mode') { $paths+=@(Get-ItlCodexRoleInputs $pointer) }
                if ($key -eq 'mimocode/itl-code-mode') {
                    $startup=Get-ItlMiMoStartupPath $pointer
                    if ($startup) { $paths+=Join-Path $script:ProjectRoot $startup }
                }
            }
        }
    }
    $dependencyPath = Join-Path $script:ProjectRoot '.agent-1c/dependency-lock.json'
    $paths += $dependencyPath
    foreach($leaf in @('core','dependencies','client-adapters','client-opencode','jsonc','components','project-composition','code-mode','vibecoding1c-mcp','ondemand-mcp','product-catalog','product-project-runtime','product-project-context','product-source-evidence')){$paths+=Join-Path $PSScriptRoot "agent-1c.$leaf.ps1"}
    foreach($schema in @('catalog','product-relations')){$paths+=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../../../../../templates/product-project-registry/schemas/$schema.schema.json"))}
    foreach($relative in @('../../assets/ondemand-mcp/compatibility.json','../../assets/ondemand-mcp/roctup.catalog.json','../../assets/ondemand-mcp/vanessa-ui.catalog.json')){$paths+=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot $relative))}
    Write-ItlWorkflowMcpStepMarker 'fingerprint-inputs'
    try {
        $files=[ordered]@{};foreach($path in @($paths|Where-Object {$_}|Sort-Object -Unique)){$files[$path]=Get-ItlMcpFileState $path}
    } finally { Write-ItlWorkflowMcpStepMarker 'fingerprint-inputs' -End }
    $invocation=[ordered]@{}
    foreach($name in @('McpScope','McpServerId','McpProvider','McpConfigId','McpHostId','McpLocalScope','AgentTarget')){$variable=Get-Variable $name -ErrorAction SilentlyContinue;$invocation[$name]=if($variable){$variable.Value}else{$null}}
    $gatewayProof=@(Get-ItlCatalogKeys $Proof | Where-Object { $_ -like '*/itl-code-mode' }).Count
    foreach($entry in [Environment]::GetEnvironmentVariables('Process').GetEnumerator()){
        $key=[string]$entry.Key
        if($key -like 'VIBECODING1C_MCP_*' -or ($gatewayProof -and $key -match '^(AGENT_1C_)?TOOL_')){$invocation[$key]=[string]$entry.Value}
    }
    $dependencyState = $files[$dependencyPath]
    if ($dependencyState -like 'file:*') {
        $dependencyLock = ConvertTo-Agent1cHashtable (Read-Utf8Text -Path $dependencyPath | ConvertFrom-Json -ErrorAction Stop)
        $dependencies = Get-ItlCatalogField $dependencyLock 'dependencies'
        if ($dependencies -isnot [pscustomobject] -and $dependencies -isnot [System.Collections.IDictionary]) {
            throw 'Catalog proof requires a readable dependency map.'
        }
        $dependencies = ConvertTo-Agent1cHashtable $dependencies
        $dependencyLock['dependencies'] = $dependencies
        # The package checkout identity is recorded here on every rollout. The
        # exact catalog/client implementation files above and all other locks
        # still invalidate the proof when a relevant input changes.
        $dependencies.Remove('workflowPackage')
        if ((Get-ItlMcpFileState $dependencyPath) -cne $dependencyState) {
            throw 'The dependency lock changed while reading catalog inputs.'
        }
        $dependencyState = Get-ItlCatalogHash $dependencyLock
    }
    # Keep the byte state for compare-and-swap. Only proof reuse projects out
    # the raw lock hash. A receipt from the old format takes full preview.
    return [ordered]@{files=$files;dependencyState=$dependencyState;invocationHash=(Get-ItlCatalogHash $invocation);includeClientSurfaces=$IncludeClientSurfaces.IsPresent}
}

function Get-ItlProductProjectSetupContext {
    # Setup may resume after a long unattended init. It must retain the choice
    # made before that phase, rather than refreshing it half way through.
    if(-not (Get-ItlProductProjectBinding)){return $null}
    $pending=Read-ItlProductProjectRecord operation
    if($pending -and $pending.status -notin @('completed','restored','cancelled')){throw 'CATALOG_OPERATION_PENDING: use catalog status/resume/restore before MCP setup.'}
    $context=Get-ItlProductProjectOperationContext
    if($context){return $context}
    $applied=Read-ItlProductProjectRecord applied
    if($applied){
        $binding=Get-ItlProductProjectBinding
        if(-not (Test-ItlProductProjectAppliedBinding $applied $binding)){throw 'CATALOG_BINDING_CONFLICT: the saved init context differs from the tracked binding; use explicit catalog preview/select.'}
        Set-ItlProductProjectAppliedContext $applied
    }else{Initialize-ItlProductProjectContext}
    return Get-ItlProductProjectOperationContext
}

function Test-ItlProductProjectCatalogRole {
    param([string]$ServerId,[object]$Selection)
    if($ServerId -notin @('code','graph','bookstack')){return $false}
    $entry=Get-Vibecoding1cMcpSelectionEntry -Selection $Selection -ServerId $ServerId
    return (Get-Vibecoding1cMcpSelectedProvider -Server @{id=$ServerId} -Selection $Selection) -ne 'local' -and -not (Get-Vibecoding1cMcpObjectValue -Object $entry -Name catalogOverride -Default $false)
}

function Assert-ItlProductProjectPackageCompatibility {
    param([string]$SourceRoot)
    if(Test-Path -LiteralPath (Join-Path (Get-Vibecoding1cMcpLocalHome) 'memory/binding') -PathType Container){
        . Import-ItlMemory
        $memory=Read-ItlMemoryJson (Get-ItlMemoryPath binding $script:ProjectRoot)
        if($memory -and $memory.mode -eq 'enabled'){
            $capability=Read-ItlMemoryJson (Join-Path $SourceRoot '.agents/skills/1c-workflow/assets/scoped-memory-policy.json')
            if(-not $capability -or @($capability.capabilities) -cnotcontains $memory.capability){throw 'MEMORY_PACKAGE_INCOMPATIBLE: no helper files were replaced. Use the current helper -Action vibecoding1c-mcp-select -MemoryAction disable, reload the client, then repeat the same update-workflow. Private pending/receipts and datasets remain preserved.'}
        }
    }
    $binding=Get-ItlProductProjectBinding
    if(-not $binding){return}
    $path=Join-Path $SourceRoot '.agents/skills/1c-workflow/assets/product-project-compatibility.json'
    $compatible=$false
    if(Test-Path -LiteralPath $path -PathType Leaf){
        try{
            $descriptor=Read-Utf8Text $path|ConvertFrom-Json -ErrorAction Stop
            $capabilities=Get-ItlCatalogField $descriptor 'capabilities' @()
            $compatible=(Get-ItlCatalogField $descriptor 'schemaVersion') -eq 1 -and $binding.requiredCapability -cin @($capabilities)
        }catch{$compatible=$false}
    }
    if(-not $compatible){throw 'CATALOG_PACKAGE_INCOMPATIBLE: no helper files were replaced. Preserve the binding and use the current helper -Action vibecoding1c-mcp-select -CatalogAction restore-compatible, then repeat update-workflow with the same requested package. A legacy permissive parser cannot validate this capability.'}
}

function Get-ItlProductProjectIntegrationIntent {
    param([object]$Context,[ValidateSet('mantis-search','mantis-create','sppr-exact')][string]$Operation,[string]$Purpose='', [int]$IssueId=0,[int]$ExplicitProjectId=0)
    if($Operation -eq 'mantis-search' -and $IssueId -gt 0){return [pscustomobject]@{status='ready';issueId=$IssueId;filters=@{};provenance='explicit-issue-id';scopeIsAccessControl=$false}}
    $kind=if($Operation -eq 'sppr-exact'){'sppr'}else{'mantis'}
    $link=Get-ItlCatalogField $Context.links $kind
    $value=Get-ItlCatalogField $link 'value'
    if($Operation -eq 'mantis-search'){
        $ids=Get-ItlCatalogField $value 'searchProjectIds' @()
        $hasScope=@(Get-ItlCatalogKeys $value) -ccontains 'searchProjectIds'
        $filters=if($hasScope){@{project_ids=@($ids)}}else{@{}}
        return [pscustomobject]@{status=$(if($hasScope){'ready'}else{'global'});filters=$filters;provenance=(Get-ItlCatalogField $link 'provenance');scopeIsAccessControl=$false}
    }
    if($Operation -eq 'mantis-create'){
        $id=if($ExplicitProjectId -gt 0){$ExplicitProjectId}else{Get-ItlCatalogField (Get-ItlCatalogField $value 'createRoutes' @{}) $Purpose}
        return [pscustomobject]@{status=$(if($id){'ready'}else{'needs-input'});projectId=$id;purpose=$Purpose;provenance=$(if($ExplicitProjectId -gt 0){'explicit-operation'}else{Get-ItlCatalogField $link 'provenance'});continuation=$(if(-not $id){'Ask for the Mantis project for this creation only; do not guess from search scopes or save it as a default.'}else{''})}
    }
    return [pscustomobject]@{status=$(if($value){'linked'}else{'unlinked'});exactLink=$value;provenance=(Get-ItlCatalogField $link 'provenance');similarity='independent-search-evidence';nativeReadiness='unverified'}
}

function New-ItlProductProjectMantisWriteArguments {
    param([object]$Context,[string]$Purpose,[Parameter(Mandatory=$true)][string]$OperationId,[Parameter(Mandatory=$true)][object[]]$Steps,[int]$ExplicitProjectId=0)
    if([string]::IsNullOrWhiteSpace($OperationId)){throw 'CATALOG_MANTIS_OPERATION_REQUIRED: retain the existing writer operation ID across retries.'}
    $prepared=@($Steps|ForEach-Object {ConvertTo-ItlCatalogCanonicalValue $_})
    foreach($step in $prepared){
        if($step.action -ne 'create_issue'){continue}
        # An explicit operation payload has priority; no writer, operation
        # journal or idempotency policy is implemented here.
        if(Get-ItlCatalogField $step 'project_id'){continue}
        $route=Get-ItlProductProjectIntegrationIntent $Context mantis-create -Purpose $Purpose -ExplicitProjectId $ExplicitProjectId
        if($route.status -ne 'ready'){throw 'CATALOG_MANTIS_ROUTE_REQUIRED: ask for the target project for this operation only, then retry with the same operation ID; no write was sent.'}
        $step['project_id']=$route.projectId
    }
    return [pscustomobject]@{operation_id=$OperationId;steps=$prepared}
}
