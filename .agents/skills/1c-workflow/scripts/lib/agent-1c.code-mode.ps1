# ITL workflow source
# Only the existing owner supplies bindings and grants. Nothing here opens a connection.
function New-ItlCodeModeSelection {
    param(
        [Parameter(Mandatory)][object]$Composition,
        [Parameter(Mandatory)][object]$Snapshot,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Contexts,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Grants,
        [object[]]$SharedEndpoints = @(),
        [object]$OwnerSelection = $null,
        [string[]]$DisabledKeys = @(),
        [object]$ReferencePlan = $null
    )
    if ($Composition.format -ne 1) { throw 'ITL_COMPOSITION_VERSION: refresh the project export.' }
    $targets = [ordered]@{}
    $chosen = @{}
    $references = @{}
    $catalog = Get-ItlCatalogIndex @($Snapshot.catalog.sources) 'sourceId' 'sources'
    $allowReferences=Test-ItlCodeModeReferencesAllowed $OwnerSelection
    # A local project needs no synthetic product registration. The same registry
    # owner resolves foreign bindings. The explicit grant narrows that view.
    if (@($Grants | Where-Object { $_.target -clike 'reference/*' }).Count) {
        if ($null -eq $OwnerSelection) {
            $OwnerSelection=Read-Vibecoding1cMcpSelection
            $allowReferences=Test-ItlCodeModeReferencesAllowed $OwnerSelection
        }
        if (@($Composition.components | Where-Object { $_.catalogMode -ceq 'local' -and $_.kind -ceq 'configuration' }).Count) {
            foreach ($intent in @(Get-ItlProductProjectReferenceIntents -Snapshot $Snapshot -Context $null)) {
                if ($intent.configId) { $references["reference/$($intent.configId)/$($intent.sourceId)"]=$intent }
            }
        }
    }
    foreach ($component in $Composition.components) {
        $key = "component/$($component.id)"
        $targets[$key] = [ordered]@{kind='component';id=$component.id;version=$component.version;layer=$component.kind}
        if ($component.kind -ceq 'extension') { $targets[$key]['components']=$component.appliesTo }
        if (!$Contexts.Contains($component.id)) { continue }
        $context = $Contexts[$component.id]
        $binding = $component.productProject
        if (!$binding -or $binding.projectId -cne $context.projectId -or $binding.productId -cne $context.productId -or
            $context.catalogRevision -cne $Snapshot.catalogRevision -or
            ((Get-ItlCatalogField $binding 'profileId') -and $binding.profileId -cne (Get-ItlCatalogField $context 'profileId'))) {
            throw 'ITL_COMPONENT_CONTEXT: refresh the applied product, profile and catalog revision.'
        }
        foreach ($intent in $context.endpointIntents.Values) { $chosen["$key/$($intent.sourceId)"] = $intent }
        foreach ($intent in $context.referenceIntents) {
            if ($intent.configId) { $references["reference/$($intent.configId)/$($intent.sourceId)"] = $intent }
        }
    }
    foreach ($link in $Composition.environments) {
        $targets["environment/$($link.id)"] = [ordered]@{kind='environment';id=$link.id;components=$link.components}
    }
    foreach ($endpoint in $SharedEndpoints) {
        if ($endpoint.id -in @('code','graph','data') -or $endpoint.scope -cne 'global') { throw 'ITL_SHARED_SCOPE: require an exact project or environment.' }
        $chosen["shared/project/$($endpoint.id)"] = $endpoint
    }
    $sources = @()
    foreach ($grant in $Grants) {
        $key = $grant.target
        $lookup = "$key/$($grant.sourceId)"
        $intent = $chosen[$lookup]
        $source = $null
        if ($key -clike 'reference/*') {
            if ((Get-ItlCatalogField $grant 'write' @()).Count) { throw 'ITL_REFERENCE_WRITE: references are read-only.' }
            if (!$allowReferences) { continue }
            $intent = $references[$lookup]
            if ($intent) {
                if ($ReferencePlan) {
                    $record=Register-ItlCodeModeReference $ReferencePlan $intent
                    if (!$record.enabled) { continue }
                }
                $policyKey='TOOL_'+$intent.serverId.ToUpperInvariant()
                $policy=Get-ItlCatalogField $grant 'policy'
                if ((Get-ItlCatalogField $policy $policyKey) -eq 'off' -or (Get-EnvValue -Name $policyKey -Default '') -eq 'off') { continue }
                $server=@{id=$intent.serverId;scope='project'}
                $alias=Get-Vibecoding1cMcpAiRules1cClientName $intent.serverId
                if ($intent.name -in $DisabledKeys -or $alias -in $DisabledKeys -or $intent.serverId -in $DisabledKeys -or
                    !(Test-Vibecoding1cMcpServerAllowedForProject $server) -or
                    !(Test-Vibecoding1cMcpServerEnabled $server $OwnerSelection) -or
                    !(Test-Vibecoding1cMcpServerEnabled @{id=$intent.name} $OwnerSelection)) { continue }
                if ('verify_xml' -cin (Get-ItlCatalogField $grant 'read' @())) {
                    throw 'ITL_REFERENCE_VALIDATION: use the local configuration for verification.'
                }
            }
            if ($intent -and !$targets.Contains($key)) { $targets[$key] = [ordered]@{kind='reference';id=$intent.configId;layer='registry'} }
        }
        if (!$intent -or !$grant.domain -or ((Get-ItlCatalogField $grant 'url' $intent.url) -cne $intent.url) -or $grant.hostId -cne $intent.hostId -or
            [string](Get-ItlCatalogField $grant 'configId') -cne [string](Get-ItlCatalogField $intent 'configId')) {
            throw 'ITL_SOURCE_CHANGED: review the selected host, source and configuration before refreshing.'
        }
        if ($key -ceq 'shared/project') {
            $targets[$key] = [ordered]@{kind='shared';id='project'}
            $family = $intent.id
        } else {
            $family = $intent.serverId
            $entry = $catalog[$intent.sourceId]
            if (!$entry -or $entry.role -cne $intent.role) { throw 'ITL_SOURCE_ROLE: reconcile the selected role.' }
            $published = Resolve-ItlProductProjectEndpointIntent $entry $Snapshot.registry
            if ($published.url -cne $intent.url -or (Get-ItlProductProjectEndpointBindingHash $published) -cne (Get-ItlProductProjectEndpointBindingHash $intent)) {
                throw 'ITL_SOURCE_CHANGED: refresh the selected registry binding.'
            }
            $origin=Get-ItlCatalogField (Get-ItlCatalogField $entry 'origin') 'productId'
            if ($family -in 'code','graph' -and $key -clike 'component/*' -and $origin -and $origin -cne $Contexts[$key.Substring(10)].productId) {
                if ((Get-ItlCatalogField $grant 'write' @()).Count -or 'verify_xml' -cin (Get-ItlCatalogField $grant 'read' @())) {
                    throw 'ITL_REFERENCE_SCOPE: a borrowed product index is for comparison only.'
                }
            }
            $source = [ordered]@{sourceId=$entry.sourceId;role=$entry.role
                endpoint=@{serverId=$entry.endpoint.serverId;hostId=$entry.endpoint.hostId;configId=[string](Get-ItlCatalogField $entry.endpoint 'configId')}
                binding=@{mode=[string](Get-ItlCatalogField (Get-ItlCatalogField $entry 'binding') 'mode');nativeProjectId=[string]$published.expectedScope.nativeProjectId}}
            if ($family -in @('code','graph')) {
                $target = $targets[$key]
                $v = [string]$published.declaredVersion
                if ($target.Contains('freshness') -and $target.version -cne $v) { throw 'ITL_SOURCE_VERSION: reconcile index versions for this component.' }
                $target.version = $v
                $stamp = [string]$published.registry.indexedAt
                $freshness = if ($stamp) { "registry-indexed-at $stamp" } else { 'unverified' }
                if ($target.Contains('freshness') -and $target.freshness -cne $freshness) { $freshness = 'mixed-index-times' }
                $target['freshness'] = $freshness
            }
        }
        $id = [string](Get-ItlCatalogField $intent 'configId')
        $provider='p-'+(Get-ItlCatalogHash @($key,$grant.sourceId)).Substring(0,24)
        if ($ReferencePlan -and $key -clike 'reference/*') { $record.provider=$provider }
        $sources += [ordered]@{family=$family;target=$key;domain=$grant.domain;provider=$provider
            hostId=$intent.hostId;configId=$id;endpoint=@{id=$family;hostId=$intent.hostId;configId=$id;url=$intent.url};source=$source
            intersect=(Get-ItlCatalogField $grant 'intersect' $false);policy=(Get-ItlCatalogField $grant 'policy' @{});read=(Get-ItlCatalogField $grant 'read' @());write=(Get-ItlCatalogField $grant 'write' @())}
    }
    $output=[ordered]@{format=1;selected=$Composition.selected;targets=@($targets.Values);sources=$sources}
    $guide=Get-ItlCodeModeProductGuide $Snapshot $Composition $Contexts $sources
    if ($guide) { $output['guide']=$guide }
    return $output
}

function Install-ItlCodeModeArtifact {
    param([object]$Dependencies,[string]$SourcePath=$env:ITL_CODE_MODE_SOURCE_BUILD_EXE)
    $pin = Get-ItlCatalogField $Dependencies 'itlCodeMode'
    if (!$pin -or $pin.catalogVersion -ne 1 -or $pin.assetName -cne 'itl-code-mode.exe' -or
        $pin.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $pin.rulesCommit -cnotmatch '^[a-f0-9]{40}$' -or
        $pin.rulesCommit -cne $Dependencies.aiRules1c.commit -or $pin.os -cne 'windows' -or $pin.arch -cne 'amd64') {
        throw 'ITL_CODE_MODE_PIN: restore the matching executable, catalog and rules lock before sync.'
    }
    $path = Get-ItlCodeModeExecutablePath $pin.sha256
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        if ($SourcePath) {
            if (!(Test-Path -LiteralPath $SourcePath -PathType Leaf) -or (Get-FileHash -LiteralPath $SourcePath).Hash -ine $pin.sha256) {
                throw 'ITL_CODE_MODE_BUILD: supply the exact pinned local build through ITL_CODE_MODE_SOURCE_BUILD_EXE and repeat preparation.'
            }
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
            [IO.File]::Copy($SourcePath,$path,$false)
        } else {
            $tag=Get-ItlCatalogField $pin 'releaseTag'
            $url=Get-ItlCatalogField $pin 'url'
            if (!$tag -or $tag -cne "itl-code-mode-v$($pin.version)" -or $pin.version -cnotmatch '^[0-9]+[.][0-9]+[.][0-9]+$' -or
                $url -cne "https://github.com/xmentosx/1c-agent-workflow/releases/download/$tag/$($pin.assetName)") {
                throw 'ITL_CODE_MODE_BUILD: restore the verified release pin or provide the exact local candidate via ITL_CODE_MODE_SOURCE_BUILD_EXE.'
            }
            [void](Invoke-ItlImmutableFileAcquire -Source $url -DestinationPath $path -ExpectedSha256 $pin.sha256 -Label 'ITL Code Mode')
        }
    }
    if ((Get-FileHash -LiteralPath $path).Hash -ine $pin.sha256) { throw 'ITL_CODE_MODE_HASH: restore the pinned executable before sync.' }
    $result=Invoke-ItlNativeProcessCapture -FilePath $path -Arguments @('--version') -TimeoutSeconds 10
    if ($result.exitCode -or $result.stdout.Trim() -cne $pin.version) { throw 'ITL_CODE_MODE_VERSION: reconcile build and dependency lock.' }
    return [ordered]@{path=$path;sha256=$pin.sha256;rulesCommit=$pin.rulesCommit;codexRoleHashes=(Get-ItlCatalogField $pin 'codexRoleHashes')}
}

function New-ItlCodeModeClientRequest {
    param([object]$Artifact,[object]$Selection,[string]$Client)
    $statePath = Get-ItlManagedMcpStatePath
    $dir = Join-Path (Split-Path -Parent $statePath) 'code-mode'
    if ((Get-FileHash -LiteralPath $Artifact.path).Hash -ine $Artifact.sha256) { throw 'ITL_CODE_MODE_HASH: verify the owner build before discovery.' }
    $inputText = ConvertTo-Json -InputObject $Selection -Depth 100 -Compress
    $inputHash = Get-StringSha256 $inputText
    $inputs = Join-Path $dir ($inputHash+'.selection.json')
    [void][IO.Directory]::CreateDirectory($dir)
    if (!(Test-Path -LiteralPath $inputs)) { Write-Utf8TextAtomic -Path $inputs -Value $inputText }
    $common = @('--binary-sha256',$Artifact.sha256)
    $prepare=$common+@('--catalog',$inputs,'--sha256',$inputHash,'--discover')
    if (Get-ItlCatalogField $Selection 'local') { $prepare+=@('--local-schemas') }
    $result = Invoke-ItlNativeProcessCapture -FilePath $Artifact.path -Arguments $prepare -TimeoutSeconds 300
    if ($result.exitCode -or !$result.stdout) { throw "ITL_CODE_MODE_DISCOVERY: previous selection retained. Reconcile the approved source and retry. $($result.stderr.Trim())" }
    New-ItlCodeModePreparedRequest $Artifact $Client $result.stdout
}

function New-ItlCodexRoleMaps {
    param([object]$Hashes,[string]$Map,[string]$RoleRoot=$script:ProjectRoot)
    # Independent turns replace the parent's developer_instructions. Every
    # pinned role gets the project map, including roles limited to file review.
    # Keep the original instructions and the client's native tool grants.
    $files=[ordered]@{}
    $quoted=ConvertTo-Vibecoding1cMcpTomlString $Map
    $manifest=$null
    [string[]]$names=@(Get-ItlCatalogKeys $Hashes)
    [Array]::Sort($names,[StringComparer]::Ordinal)
    foreach ($name in $names) {
        $expected=Get-ItlCatalogField $Hashes $name
        if ($name -cnotmatch '^1c-[a-z0-9-]+$' -or $expected -cnotmatch '^[0-9a-f]{64}$') {
            throw 'ITL_CODE_MODE_ROLE_PIN: restore the verified rules and role catalog before sync.'
        }
        $source=Join-Path $RoleRoot ('.codex/agents/'+$name.Substring(3)+'.toml')
        $text=if (Test-Path -LiteralPath $source -PathType Leaf) { Read-Utf8Text $source }
        $canonical=$text
        $installed=Get-StringSha256 $text
        # The fork may insert one model hint. Verify its exact installed
        # identity and keep all other bytes bound to the reviewed role pin.
        $model=[regex]::Match([string]$text,'\A[^\r\n]+\r?\n[^\r\n]+\r?\n(?<line>model = "(?<id>[^"\\\x00-\x1f]+)"\r?\n)')
        if ($model.Success -or $installed -cne $expected) {
            if (!$manifest) {
                $manifestPath=Join-Path $RoleRoot '.ai-rules.json'
                if (Test-Path -LiteralPath $manifestPath -PathType Leaf) { $manifest=Read-Utf8Text $manifestPath | ConvertFrom-Json }
            }
            $record=Get-ItlCatalogField (Get-ItlCatalogField $manifest 'files') ('.codex/agents/'+$name.Substring(3)+'.toml')
            $modelId=$model.Groups['id'].Value
            if ($modelId -match '^\s*(#|SUBAGENT_MODEL_[A-Z]+\s*=)' -or !$record -or
                (Get-ItlCatalogField $record 'userModified' $false) -or
                !(Test-AiRulesFileMatchesInstalledHash -Path $source -InstalledHash (Get-ItlCatalogField $record 'installedHash')) -or
                'codex' -cnotin (Get-ItlCatalogField $record 'owners' @())) {
                throw "ITL_CODE_MODE_ROLE_CHANGED: verify the configured model for $name and reinstall the pinned role before sync."
            }
            if ($model.Success) { $canonical=$text.Remove($model.Groups['line'].Index,$model.Groups['line'].Length) }
            # The reviewed pin is the LF render. A Git checkout may have
            # CRLF. Keep exact loaded bytes for the projection and receipt.
            if ((Get-StringSha256 $canonical) -cne $expected) { $canonical=$canonical.Replace("`r`n","`n") }
        }
        if (!$text -or (Get-StringSha256 $canonical) -cne $expected -or
            !$canonical.StartsWith(('name = "'+$name+'"'),[StringComparison]::Ordinal) -or
            $canonical -cnotmatch '(?s)\A[^\r\n]+\r?\ndescription = "[^\r\n]+"\r?\ndeveloper_instructions = """\r?\n.*\n"""\s*\z' -or
            [regex]::Matches($canonical,'"""').Count -ne 2) {
            throw "ITL_CODE_MODE_ROLE_CHANGED: preserve local edits to $name, restore the pinned fork role through the rules owner and repeat sync."
        }
        $body=$text.Insert($text.LastIndexOf('"""'),$quoted.Substring(1,$quoted.Length-2)+[char]10)
        $hash=Get-StringSha256 $body
        $file=Join-Path $script:ProjectRoot ".agent-1c/mcp/code-mode/$hash.toml"
        if (!(Test-Path -LiteralPath $file)) { Write-Utf8TextAtomic -Path $file -Value $body }
        $files[$name]=[ordered]@{source=$installed;profile=$hash}
    }
    return $files
}

function New-ItlCodeModePreparedRequest {
    param([object]$Artifact,[string]$Client,[string]$Content)
    $statePath=Get-ItlManagedMcpStatePath
    $dir=Join-Path (Split-Path -Parent $statePath) 'code-mode'
    $common=@('--binary-sha256',$Artifact.sha256)
    $sha = Get-StringSha256 $Content
    $catalog = Join-Path $dir ($sha+'.json')
    if (!(Test-Path -LiteralPath $catalog)) { Write-Utf8TextAtomic -Path $catalog -Value $Content }
    $map = Invoke-ItlNativeProcessCapture -FilePath $Artifact.path -Arguments ($common+@('--catalog',$catalog,'--sha256',$sha,'--map')) -TimeoutSeconds 15
    if ($map.exitCode -or !$map.stdout) { throw 'ITL_CODE_MODE_MAP: no usable verified map. Inspect grants and sync again.' }
    $pointer = [ordered]@{sha256=$sha;binarySha256=$Artifact.sha256;rulesCommit=$Artifact.rulesCommit;startup=($Client -eq 'codex');memory=($map.stdout -match '(?m)^memory ');map=$map.stdout.TrimEnd()}
    if ($Client -eq 'codex') {
        $pointer['suspended']='itl' -in (Get-ItlClientMcpEnablementObservation -Client codex).disabledServerIds
        if ($pointer.suspended) {
            $pointer.map='ITL is disabled for this Codex project. Preserve the choice. After explicit enablement, run sync-client-mcp and open a new chat.'
            $pointer.memory=$false
        }
        if ($roles=Get-ItlCatalogField $Artifact 'codexRoleHashes') {
            $pointer['roleMaps']=New-ItlCodexRoleMaps $roles $pointer.map (Get-ItlCatalogField $Artifact 'rolePreviewRoot' $script:ProjectRoot)
        }
    }
    if ($Client -eq 'mimocode') {
        # MiMo defers even search. Reuse an immutable local card on index-only
        # refreshes and keep prior versions available for owner rollback.
        $pointer['startupFileHash']=Get-StringSha256 $pointer.map
        $file=Join-Path $script:ProjectRoot (Get-ItlMiMoStartupPath $pointer)
        if (!(Test-Path -LiteralPath $file)) { Write-Utf8TextAtomic -Path $file -Value $pointer.map }
    }
    $endpoint = [ordered]@{name='itl';transport='stdio';command=$Artifact.path;args=($common+@('--managed-state',$statePath,'--client',$Client))
        startupTimeoutSeconds=30;toolTimeoutSeconds=86400}
    return [pscustomobject]@{owner='itl-code-mode';client=$Client;endpoints=@($endpoint);codeMode=$pointer}
}

# Resolve all component contexts against one snapshot. Do not bind a local
# component to an enterprise source because it happens to be the only index.
function Get-ItlCodeModeProjectSelection {
    param([object]$Project,[object]$Snapshot,[object]$AppliedContext,[object]$OwnerSelection,
        [AllowEmptyCollection()][object[]]$Grants,[object[]]$SharedEndpoints=@(),
        [object[]]$Auxiliary=@(),[object[]]$Environments=@(),[string]$SourcePath='',
        [string]$Selected='',[string[]]$DisabledKeys=@(),[object]$AutomaticContracts=$null,[string]$Client='',[object]$ReferencePlan=$null)
    if (!(Test-Path -LiteralPath 'Function:\Get-ItlProjectComposition')) { . (Join-Path $PSScriptRoot 'agent-1c.project-composition.ps1') }
    $composition=Get-ItlProjectComposition -Project $Project -Auxiliary $Auxiliary -Environments $Environments -SourcePath $SourcePath -Selected $Selected
    $contexts=@{}
    foreach ($component in $composition.components) {
        if ($component.catalogMode -eq 'local') { continue }
        if (Get-ItlCatalogField $Snapshot 'localOnly' $false) {
            throw 'ITL_COMPONENT_CONTEXT: use sync-client-mcp to resolve explicitly registered components before first use.'
        }
        $binding=$component.productProject
        $profileId=Get-ItlCatalogField $binding 'profileId'
        $useApplied=$AppliedContext -and $binding.projectId -ceq $AppliedContext.projectId -and
            $binding.productId -ceq $AppliedContext.productId -and
            (!$profileId -or $profileId -ceq (Get-ItlCatalogField $AppliedContext 'profileId'))
        if ($AppliedContext -and !(Get-ItlCatalogField $Project 'components') -and !$useApplied) {
            throw 'ITL_COMPONENT_CONTEXT: refresh the tracked binding before using a different project or profile.'
        }
        if ($useApplied) {
            $contexts[$component.id]=$AppliedContext
        } else {
            $contexts[$component.id]=Resolve-ItlProductProjectRuntimeContext -Snapshot $Snapshot -Binding $binding -ProductVersion $component.version
        }
    }
    if ($AutomaticContracts) {
        $Grants=@(Get-ItlCodeModeDefaultSources $composition $contexts $Snapshot $AutomaticContracts $OwnerSelection $DisabledKeys $SharedEndpoints $Client)
        $allowed=@($Grants | Where-Object {$_.target -eq 'shared/project'} | ForEach-Object {$_.sourceId})
        $SharedEndpoints=@($SharedEndpoints | Where-Object {$_.id -in $allowed})
    }
    return New-ItlCodeModeSelection -Composition $composition -Snapshot $Snapshot -Contexts $contexts -Grants $Grants -OwnerSelection $OwnerSelection -SharedEndpoints $SharedEndpoints -DisabledKeys $DisabledKeys -ReferencePlan $ReferencePlan
}

function Get-ItlCodeModeLegacyFacadeProof {
    param([object]$Previous,[string[]]$DisabledKeys)
    # Older auxiliary-contour setup recorded ownership, but sometimes
    # omitted lastWritten. Reproduce the entire original client file in
    # memory. A historical signature, even a conflicting one, always wins.
    if ($Previous.owner -cne 'ondemand-facade' -or $Previous.client -eq 'opencode' -or
        !$Previous.endpoints.Count -or (Get-ItlCatalogField $Previous 'preserveOwnedKeys')) { return }
    $client=$Previous.client
    $key="$client/ondemand-facade"
    $state=Read-ItlManagedMcpState
    $recorded=Get-ItlCatalogField (Get-ItlCatalogField $state 'owners') $key @()
    if (!$recorded.Count) { return }
    $baseline=Get-ItlCatalogField (Get-ItlCatalogField $state 'lastWritten') $key
    $missing=@($recorded | Where-Object { $_ -notin @(Get-ItlCatalogKeys $baseline) })
    if (!$missing.Count) { return }
    $expected=@(foreach($ep in $Previous.endpoints){ConvertTo-ItlClientMcpKey $ep.name $client})
    if (Compare-Object $expected $recorded -CaseSensitive) { return }
    # A normal refresh copies custom auth and policy from the old entry.
    # Such a refresh would falsely prove a user's override as our own.
    $plan=Write-ItlClientMcpEndpoints -Client $client -Owner 'ondemand-facade' -Endpoints $Previous.endpoints -PlanOnly -PreviewFacadeDefaults
    if ($plan.beforeFileState -notlike 'file:*' -or $plan.afterFiles[$plan.path] -cne $plan.beforeFileState) { return }
    foreach ($name in $missing) {
        if (!$plan.entries.Contains($name) -or $name -in $DisabledKeys) { return }
    }
    return @{names=$missing;fileState=$plan.beforeFileState;ownerState=$plan.beforeOwnerState}
}

# One transition for all managed owners. Retire only endpoints explicitly
# accounted for in the approved projection, never a user's override.
function New-ItlCodeModeTransition {
    param([object]$Request,[object[]]$PreviousRequests,[object]$Selection,[string[]]$DisabledKeys=@())
    $client=$Request.client
    $entries=Read-ItlClientMcpEntries $client
    $covered=[Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::Ordinal)
    foreach ($source in $Selection.sources) {
        $covered[[string]$source.endpoint.url]=$true
    }
    $local=Get-ItlCatalogField $Selection 'local' @{}
    foreach ($key in @(Get-ItlCatalogKeys $local)) { $covered[$local[$key].server]=$true }
    foreach ($previous in $PreviousRequests) {
        if ($previous.client -cne $client -or $previous.owner -notin @('vibecoding1c','ondemand-facade','ui-tools','scoped-memory')) {
            throw 'ITL_CODE_MODE_OWNER: use the same client and its managed ITL owners.'
        }
        $ownedNames=@{}
        foreach ($endpoint in $previous.endpoints) {
            $name=ConvertTo-ItlClientMcpKey $endpoint.name $client
            $id=Get-ItlCatalogField $endpoint 'url' $endpoint.name
            $ownedNames[$name]=$true
            if ($name -notin $DisabledKeys -and !$covered.ContainsKey($id) -and (Get-ItlCatalogField $endpoint 'enabled' $true)) {
                throw "ITL_CODE_MODE_INCOMPLETE: reconcile the approved route for '$name' before retrying the complete transition."
            }
        }
        foreach ($name in @(Get-ItlManagedMcpOwnerKeys -Client $client -Owner $previous.owner)) {
            $retiredReference=$name -cmatch '^itl-ref-[a-z0-9._-]+-(?:code|graph)-[a-f0-9]{12}$' -and $previous.owner -eq 'vibecoding1c'
            if ((!$retiredReference -and !$ownedNames.ContainsKey($name)) -or !$entries.Contains($name)) {
                throw "ITL_CODE_MODE_OWNER: reconcile missing or overridden '$name' with its current owner before transition."
            }
        }
        $retirement=[ordered]@{client=$client;owner=$previous.owner;endpoints=@()}
        $proof=Get-ItlCodeModeLegacyFacadeProof $previous $DisabledKeys
        if ($proof) { $retirement['reproducedFacade']=$proof }
        [pscustomobject]$retirement
    }
    $Request
}

# Accept only typed endpoints emitted by the existing owners. A request
# cannot choose a process, connection, catalog, helper or environment.
function Add-ItlCodeModeLocalBindings {
    param([object]$Selection,[object[]]$Requests,[object[]]$Grants,[object]$Dependencies,[string[]]$DisabledKeys=@())
    $Selection['providers']=[ordered]@{}
    $Selection['local']=[ordered]@{}
    $Selection['bindings']=@()
    foreach ($request in $Requests) {
        if ($request.owner -notin @('scoped-memory','ui-tools','ondemand-facade')) { continue }
        foreach ($endpoint in $request.endpoints) {
            $name=[string]$endpoint.name
            if ($name -in $DisabledKeys -or !(Get-ItlCatalogField $endpoint 'enabled' $true)) { continue }
            $matchingGrants=@($Grants | Where-Object { $_.server -ceq $name })
            if ($matchingGrants.Count -ne 1) { throw "ITL_LOCAL_GRANT: select one explicit grant for $name before client sync." }
            $grant=$matchingGrants[0]
            $command=[string]$endpoint.command
            $arguments=@($endpoint.args)
            $target='shared/project'
            $pins=[ordered]@{}
            $tools=@()
            $session=''
            $checkpoint=$false
            switch ($request.owner) {
                'ondemand-facade' {
                    $launch=Get-ItlOnDemandLaunchDescriptorPath -Server $name
                    $descriptor=Read-Utf8Text $launch | ConvertFrom-Json
                    $family=$descriptor.family
                    $envId=if ($name -cmatch '^itl-(?:roctup|vanessa-ui)-aux-(.+)$') { $Matches[1] } else { 'primary' }
                    $target="environment/$envId"
                    if ($arguments.Count -ne 4 -or $arguments[1] -ine $script:ProjectRoot -or $arguments[3] -cne $name -or
                        $descriptor.server -cne $name -or $descriptor.args[4] -ine $script:ProjectRoot -or $descriptor.args[2] -cne $family -or
                        $Dependencies.itlOndemandRelay.sha256 -ine (Get-FileHash -LiteralPath $command).Hash -or
                        $Dependencies.itlOndemandMcp.sha256 -ine $descriptor.facadeSha256 -or
                        $descriptor.facadeSha256 -ine (Get-FileHash -LiteralPath $descriptor.facadePath).Hash) {
                        throw "ITL_FACADE_SOURCE: refresh the verified relay and facade for $name."
                    }
                    $definition=Get-ItlOnDemandMcpFamilyDefinition -Family $family
                    if ($definition.catalogPath -ine $descriptor.args[6]) { throw 'ITL_FACADE_SOURCE: catalog differs from owner selection.' }
                    foreach ($path in @($launch,$descriptor.facadePath,$descriptor.args[6],$descriptor.args[8])) {
                        $pins[$path]=(Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
                    }
                    $tools=@((Read-Utf8Text $definition.catalogPath|ConvertFrom-Json).tools | ForEach-Object {
                        @{name=$_.name;description=$_.description;inputSchema=$_.inputSchema}
                    })
                }
                'scoped-memory' {
                    $family='cognee'
                    $command=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
                    if ($arguments[5] -ine (Join-Path $script:Agent1cScriptRoot 'cognee-memory-mcp.ps1') -or $arguments[9] -cne $request.client) {
                        throw 'ITL_MEMORY_SCOPE: repeat scoped memory setup in this worktree.'
                    }
                    $pins[$arguments[5]]=(Get-FileHash -LiteralPath $arguments[5]).Hash.ToLowerInvariant()
                    $checkpoint=Get-ItlCatalogField $grant 'checkpoint' $false
                }
                'ui-tools' {
                    $family=$name
                    if ($family -ceq 'agent-browser') {
                        if ($command -ine (Get-ItlAgentBrowserExecutablePath -Pin $Dependencies.agentBrowser) -or
                            $endpoint.env.AGENT_BROWSER_SESSION -cne (Get-ItlWorktreeBrowserSession) -or
                            !(Test-ItlAgentBrowserReady -Pin $Dependencies.agentBrowser -StaticOnly)) {
                            throw 'ITL_AGENT_BROWSER: reconcile the selected version and worktree session with the UI owner before retrying.'
                        }
                        $session=$endpoint.env.AGENT_BROWSER_SESSION
                        $command=Resolve-ItlAgentBrowserBinary $command
                    }
                }
            }
            if ($target -ceq 'shared/project' -and !@($Selection.targets|Where-Object {$_.kind -eq 'shared' -and $_.id -eq 'project'}).Count) {
                $Selection.targets+=@([ordered]@{kind='shared';id='project'})
            }
            $methods=[ordered]@{}
            foreach ($effect in 'read','write') {
                foreach ($method in (Get-ItlCatalogField $grant $effect @())) {
                    if ($methods.Contains($method)) { throw 'ITL_LOCAL_GRANT: duplicate method.' }
                    $methods[$method]=@{effect=$effect}
                }
            }
            if (!$methods.Count -or !$grant.domain -or $Selection.local.Contains($name)) { throw 'ITL_LOCAL_GRANT: missing grant or duplicate owner.' }
            $Selection.providers[$name]=@{transport='stdio';endpoint=$name;domain=$grant.domain}
            $Selection.local[$name]=[ordered]@{family=$family;server=$name;command=$command;args=$arguments;session=$session;pins=$pins
                sha256=(Get-FileHash -LiteralPath $command).Hash.ToLowerInvariant()
                startupTimeoutSeconds=$endpoint.startupTimeoutSeconds;toolTimeoutSeconds=$endpoint.toolTimeoutSeconds}
            $Selection.bindings+=@([ordered]@{family=$family;target=$target;provider=$name;grants=$methods;tools=$tools;intersect=(Get-ItlCatalogField $grant 'intersect' $false);checkpoint=$checkpoint;policy=(Get-ItlCatalogField $grant 'policy' @{})})
        }
    }
}

function Get-ItlCodeModeClientPlans {
    param([object]$Dependencies,[object[]]$Requests,[object]$EndpointSet,[object]$Snapshot,
        [object]$Context,[object]$OwnerSelection,[object]$Project,[object[]]$Auxiliary=@(),[string]$RolePreviewRoot='')
    if (!(Test-Path -LiteralPath 'Function:\Get-ItlProjectComposition')) { . (Join-Path $PSScriptRoot 'agent-1c.project-composition.ps1') }
    foreach ($role in @(Get-ItlCatalogKeys (Get-ItlCatalogField $EndpointSet 'roleOverrides'))) {
        $entry=Get-ItlCatalogField $EndpointSet.roleOverrides $role
        if ((Get-ItlCatalogField $entry 'provenance') -ceq 'local-selection') {
            throw "ITL_CODE_MODE_LOCAL_OVERRIDE: $role uses a private provider. Keep the existing setup until the exact binding is selected in catalog preview. No connection has been changed."
        }
    }
    $artifact=Install-ItlCodeModeArtifact $Dependencies
    if ($RolePreviewRoot) { $artifact['rolePreviewRoot']=$RolePreviewRoot }
    $inventory=Invoke-ItlNativeProcessCapture -FilePath $artifact.path -Arguments @('--contracts','--binary-sha256',$artifact.sha256) -TimeoutSeconds 10
    if ($inventory.exitCode) { throw 'ITL_CODE_MODE_BUILD: restore the verified build and retry discovery.' }
    $contracts=$inventory.stdout|ConvertFrom-Json
    $profiles=Get-ItlCatalogField (Get-ItlCatalogField $OwnerSelection 'codeMode') 'clients' @{}
    $clients=@($Requests.client | Select-Object -Unique)
    foreach ($client in $clients) {
        $profile=Get-ItlCatalogField $profiles $client
        $auto=(Get-ItlCatalogKeys $profiles) -notcontains $client
        if (!$auto -and $null -eq $profile) { throw 'ITL_CODE_MODE_APPROVAL: invalid client scope. Restore the approved profile before retrying.' }
        $observed=Get-ItlClientMcpEnablementObservation -Client $client
        $prior=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') "$client/itl-code-mode"
        $disabled=@($observed.disabledServerIds)+ (Get-ItlCatalogField $prior 'disabled' @())
        $disabled+=@(Get-ItlCodeModeDeniedKeys $client)
        $enable=''
        $registry=Get-Variable ItlMcpRegistryOperation -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($client -eq 'codex' -and $registry) { $enable=Get-ItlCatalogField $registry 'enableReference' '' }
        if ($enable) { $disabled=@($disabled|Where-Object { $_ -cne $enable }) }
        $disabled=@($disabled | Where-Object { $_ -and $_ -ne 'itl' } | Sort-Object -Unique)
        $previous=@($Requests | Where-Object { $_.client -eq $client })
        $remote=@(foreach ($grant in (Get-ItlCatalogField $profile 'grants' @())) {
            $entry=Get-ItlCatalogField $grant 'sourceId'
            $family=$entry
            if ($grant.target -cne 'shared/project') {
                $sources=@($Snapshot.catalog.sources | Where-Object { $_.sourceId -ceq $entry })
                if ($sources.Count -ne 1) { throw 'ITL_SOURCE_CHANGED: review grants against the current registry.' }
                $family=$sources[0].endpoint.serverId
            }
            $name=Get-Vibecoding1cMcpAiRules1cClientName $family
            if ($name -in $disabled -or (ConvertTo-ItlClientMcpKey $name $client) -in $disabled -or
                !(Test-Vibecoding1cMcpServerAllowedForProject @{id=$family}) -or
                !(Test-Vibecoding1cMcpServerEnabled @{id=$family} $OwnerSelection)) { continue }
            $grant
        })
        $shared=@($EndpointSet.allEndpoints | Where-Object { $_.scope -eq 'global' -and $_.id -in @($remote|Where-Object {$_.target -eq 'shared/project'}|ForEach-Object {$_.sourceId}) })
        $params=@{Project=$Project;Snapshot=$Snapshot;AppliedContext=$Context;OwnerSelection=$OwnerSelection;Grants=$remote
            SharedEndpoints=$shared;Auxiliary=$Auxiliary;DisabledKeys=$disabled;Environments=(Get-ItlCatalogField $profile 'environments' @())}
        $localGrants=Get-ItlCatalogField $profile 'local' @()
        if ($auto) {
            $params['AutomaticContracts']=$contracts
            $params['Client']=$client
            $params.SharedEndpoints=@($EndpointSet.allEndpoints|Where-Object {$_.scope -eq 'global'})
            $localGrants=@(Get-ItlCodeModeDefaultLocal $previous $contracts)
            if (@($previous|Where-Object {$_.owner -eq 'ondemand-facade' -and $_.endpoints.Count}).Count) {
                $composition=Get-ItlProjectComposition $Project $Auxiliary
                $configs=@($composition.components|Where-Object {$_.kind -eq 'configuration'})
                $links=@()
                foreach ($id in @('primary')+@($Auxiliary | ForEach-Object {$_.name})) {
                    $root=if ($id -eq 'primary') { Get-ItlCatalogField $Project 'exportPath' 'src/cf' } else { ($Auxiliary|Where-Object {$_.name -ceq $id}).configurationPath }
                    $candidates=@($configs | Where-Object {$_.root -ieq (Get-ItlProjectRelativeRoot $root)})
                    if ($candidates.Count -ne 1) { continue }
                    $links+=@(@{id=$id;components=@($candidates[0].id)})
                }
                $params.Environments=$links
            }
        }
        $referenceHistoryValue=Get-ItlCatalogField $prior 'referenceHistory' @()
        $referenceHistory=@()
        foreach ($item in @($referenceHistoryValue)) {
            if ($item -is [Array]) { $referenceHistory+=@($item) } else { $referenceHistory+=$item }
        }
        $referencesValue=Get-ItlCatalogField $prior 'references' @()
        $previousReferences=@()
        foreach ($item in @($referencesValue)) {
            if ($item -is [Array]) { $previousReferences+=@($item) } else { $previousReferences+=$item }
        }
        $refs=@{before=$previousReferences;history=$referenceHistory;disabled=$disabled;enable=$enable;rows=@();legacy=@($observed.managedServerIds)}
        $selection=Get-ItlCodeModeProjectSelection @params -ReferencePlan $refs
        foreach ($ref in $refs.rows) {
            if (!$ref.provider) { $ref.enabled=$false }
        }
        $currentReferenceNames=@($refs.rows | ForEach-Object { [string]$_.name })
        foreach ($oldReference in @($refs.before | Where-Object { $_.enabled -eq $false -and $_.name -notin $currentReferenceNames })) {
            $duplicate=@($refs.history | Where-Object { $_.identity -ceq $oldReference.identity })
            if (!$duplicate.Count) { $refs.history+=@($oldReference) }
        }
        $refs.history=@($refs.history | Sort-Object identity,name -Unique)
        if ($enable -and !@($refs.rows|Where-Object { $_.name -ceq $enable -and $_.enabled }).Count) {
            throw 'CATALOG_REFERENCE_UNKNOWN: the selected binding changed or is disabled. Refresh the client and list current references.'
        }
        Add-ItlCodeModeLocalBindings -Selection $selection -Requests $previous -Grants $localGrants -Dependencies $Dependencies -DisabledKeys $disabled
        if ($client -in 'kilocode','opencode','claude-code','qwen' -and @($selection.bindings | Where-Object {$_.family -ceq 'cognee' -and $_.grants.Contains('memory_status')}).Count) {
            $selection['memoryAtStart']=$true
        }
        $request=New-ItlCodeModeClientRequest $artifact $selection $client
        $request.codeMode['disabled']=$disabled
        $request.codeMode['references']=@($refs.rows | Sort-Object name)
        $request.codeMode['referenceHistory']=@($refs.history | Sort-Object identity,name)
        New-ItlCodeModeTransition $request $previous $selection -DisabledKeys $disabled
    }
}

# Build a public projection, never pass project records, private settings or
# memory grants to the JS process. Use the same applicability owner as Cognee.
function Get-ItlCodeModeProductGuide {
    param([object]$Snapshot,[object]$Composition,[object]$Contexts,[object[]]$Sources)
    $relations=Get-ItlCatalogField $Snapshot 'relations'
    if (!$relations) { return $null }
    $index=Get-ItlCatalogIndex @($Snapshot.catalog.products) 'productId' 'products'
    $entries=Get-ItlCatalogIndex @($Snapshot.catalog.sources) 'sourceId' 'sources'
    $components=[ordered]@{}
    $origins=[ordered]@{}
    $usage=[ordered]@{}
    $ids=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($component in $Composition.components) {
        $id=[string](Get-ItlCatalogField $component 'baseProductId' '')
        if (!$id) { continue }
        if (!$index.ContainsKey($id)) { throw 'ITL_COMPONENT_PRODUCT: unknown baseProductId. Correct the product selection or leave it unset for local work.' }
        [void]$ids.Add($id)
        $ctx=$Contexts[$component.id]
        $custom=Get-ItlCatalogField (Get-ItlCatalogField $ctx 'projectContext') 'customized'
        $components[$component.id]=[ordered]@{product=$id;local=($component.catalogMode -eq 'local');customized=$custom;version=[string](Get-ItlCatalogField (Get-ItlCatalogField $ctx 'knowledgeContext') 'productVersion' $component.version)}
    }
    foreach ($s in $Sources) {
        if (!$s.source -or $s.family -notin 'graph','code') { continue }
        $entry=$entries[$s.source.sourceId]
        $origin=[string](Get-ItlCatalogField (Get-ItlCatalogField $entry 'origin') 'productId')
        if (!$origin -or !$index.ContainsKey($origin)) { continue }
        [void]$ids.Add($origin)
        $origins[$s.provider]=$origin
        if ($s.target -clike 'component/*') {
            $role=Get-ItlCatalogField (Get-ItlCatalogField $Contexts[$s.target.Substring(10)] 'roles') $s.family
            $usage[$s.provider]=@{role=[string](Get-ItlCatalogField $role 'usage' '')
                limitations=[string](Get-ItlCatalogField (Get-ItlCatalogField $role 'limitations') 'summary' '')}
        }
    }
    if (!$ids.Count) { return $null }
    $edges=@(foreach ($edge in $relations.relations) {
        $to=switch ($edge.type) { 'derivedFrom' {$edge.fromProductId} 'contains' {$edge.componentProductId} 'requires' {$edge.requiredProductId} }
        [ordered]@{from=$edge.productId;type=$edge.type;to=$to}
    })
    do {
        $changed=$false
        foreach ($edge in $edges) { if ($ids.Contains($edge.from) -and $ids.Add($edge.to)) { $changed=$true } }
    } while ($changed)
    $products=[ordered]@{}
    foreach ($id in @(Get-ItlCatalogSortedUnique @($ids))) {
        $products[$id]=[ordered]@{name=$index[$id].name;relations=@($edges|Where-Object {$_.from -ceq $id})}
    }
    $areas=[ordered]@{}
    foreach ($key in @(Get-ItlCatalogSortedUnique @(Get-ItlCatalogKeys $relations.knowledgeAreas))) {
        $rule=Get-ItlCatalogField $relations.knowledgeAreas $key
        $status=[ordered]@{}
        foreach ($id in $rule.availableIn) {
            if (!$ids.Contains($id)) { continue }
            $status[$id]=(Resolve-ItlCatalogArea $Snapshot $id $rule).status
        }
        if (!$status.Count) { continue }
        $observed=[ordered]@{}
        foreach ($cid in $components.Keys) {
            $id=$components[$cid].product
            if (!$status.Contains($id)) { continue }
            $knowledge=Get-ItlCatalogField $Contexts[$cid] 'knowledgeContext'
            $conditions=ConvertTo-Agent1cHashtable (Get-ItlCatalogField $knowledge 'conditionValues' @{})
            $value=Resolve-ItlCatalogArea $Snapshot $id $rule $conditions $components[$cid].version
            $observed[$cid]=@{status=$value.status;reason=$value.reason}
        }
        $memoryHome=[string](Get-ItlCatalogField $rule 'memoryHomeProductId' '')
        if (!$ids.Contains($memoryHome)) { $memoryHome='' }
        $areas[$key]=[ordered]@{title=[string](Get-ItlCatalogField $rule 'title' $key);products=$status;components=$observed;memoryHome=$memoryHome
            limitations=[string](Get-ItlCatalogField $rule 'limitations' '')}
    }
    return [ordered]@{products=$products;components=$components;origins=$origins;usage=$usage;areas=$areas}
}

# Intersect owner-selected endpoints with reviewed operations in the pinned
# binary. A sibling index never donates a write, environment or memory grant.
function New-ItlCodeModeDefaultGrant {
    param([object]$Contract,[string]$Domain,[switch]$Reference)
    $policy=[ordered]@{}
    if ($Contract.policy) { $policy[$Contract.policy]=[string](Get-EnvValue -Name $Contract.policy -Default 'auto') }
    $read=@($Contract.read | Where-Object { $_ -and (!$Reference -or $_ -notin @('verify_xml','plugin_state','list_graph_projects')) })
    $write=@($Contract.write | Where-Object { $_ -and !$Reference })
    return [ordered]@{domain=$Domain;policy=$policy;read=$read;write=$write;intersect=$true}
}

function Test-ItlCodeModeReferencesAllowed {
    param([object]$Selection)
    $allow=Get-ItlCatalogField (Get-ItlCatalogField $Selection 'codeMode') 'references' $true
    return $allow -is [bool] -and $allow
}

function Get-ItlCodeModeDefaultSources {
    param([object]$Composition,[object]$Contexts,[object]$Snapshot,[object]$Contracts,[object]$Selection,
        [string[]]$DisabledKeys,[object[]]$SharedEndpoints,[string]$Client)
    $roles=@()
    $own=@{}
    $seen=@{}
    $references=@{}
    $allowReferences=!(Get-ItlCatalogField $Snapshot 'localOnly' $false) -and (Test-ItlCodeModeReferencesAllowed $Selection)
    foreach ($component in $Composition.components) {
        if ($component.kind -cne 'configuration') { continue }
        $ctx=$Contexts[$component.id]
        if ($ctx) {
            foreach ($intent in $ctx.endpointIntents.Values) {
                $own[$intent.sourceId]=$true
                $roles+=@(@{target="component/$($component.id)";intent=$intent})
            }
            foreach ($intent in $ctx.referenceIntents) { $references[$intent.sourceId]=$intent }
        } elseif ($allowReferences) {
            foreach ($intent in @(Get-ItlProductProjectReferenceIntents $Snapshot $null)) { $references[$intent.sourceId]=$intent }
        }
    }
    if ($allowReferences) {
        foreach ($id in @($references.Keys|Sort-Object)) {
            $intent=$references[$id]
            if ($own.ContainsKey($id) -or !$intent.configId) { continue }
            $roles+=@(@{target="reference/$($intent.configId)";intent=$intent})
        }
    }
    foreach ($item in $roles) {
        $intent=$item.intent
        $reference=$item.target -clike 'reference/*'
        $family=$intent.serverId
        $contract=Get-ItlCatalogField $Contracts $family
        if (!$contract -or $family -in $DisabledKeys -or $contract.server -in $DisabledKeys -or
            ($Client -and (ConvertTo-ItlClientMcpKey $contract.server $Client) -in $DisabledKeys) -or
            !(Test-Vibecoding1cMcpServerEnabled @{id=$family} $Selection) -or
            !(Test-Vibecoding1cMcpServerAllowedForProject @{id=$family})) { continue }
        $key=$item.target+'/'+$family
        if ($seen.ContainsKey($key)) { throw "ITL_SOURCE_AMBIGUOUS: reconcile multiple bindings for $key." }
        $seen[$key]=$true
        $borrowed=$false
        if (!$reference -and $family -in 'code','graph') {
            $ctx=$Contexts[$item.target.Substring(10)]
            $role=Get-ItlCatalogField $ctx.roles $family
            $origin=Get-ItlCatalogField (Get-ItlCatalogField $role.source 'origin') 'productId'
            $borrowed=($origin -and $origin -cne $ctx.productId) -or $role.usage -in 'base-product','reference-product'
        }
        $domain=if ($family -in 'code','graph') {
            'index-'+(Get-ItlCatalogHash @($intent.hostId,($reference -or $borrowed)))
        } else { $family }
        $grant=New-ItlCodeModeDefaultGrant $contract $domain -Reference:($reference -or $borrowed)
        $grant['target']=$item.target
        $grant['sourceId']=$intent.sourceId
        $grant['hostId']=$intent.hostId
        $grant['configId']=$intent.configId
        $grant
    }
    foreach ($ep in $SharedEndpoints) {
        if ($ep.scope -ne 'global' -or $ep.id -in 'code','graph','data' -or $ep.id -in $DisabledKeys -or
            ($ep.id -eq 'bookstack' -and @($roles | Where-Object {$_.intent.serverId -eq 'bookstack'}).Count)) { continue }
        $contract=Get-ItlCatalogField $Contracts $ep.id
        if (!$contract -or $contract.server -in $DisabledKeys -or !$ep.hostId -or
            !(Test-Vibecoding1cMcpServerEnabled $ep $Selection) -or !(Test-Vibecoding1cMcpServerAllowedForProject $ep)) { continue }
        $grant=New-ItlCodeModeDefaultGrant $contract $ep.id
        $grant['target']='shared/project'
        $grant['sourceId']=$ep.id
        $grant['hostId']=$ep.hostId
        $grant['configId']=Get-ItlCatalogField $ep 'configId'
        $grant
    }
}

function Get-ItlCodeModeDefaultLocal {
    param([object[]]$Requests,[object]$Contracts)
    foreach ($request in $Requests) {
        if ($request.owner -notin 'ui-tools','scoped-memory','ondemand-facade') { continue }
        foreach ($endpoint in $request.endpoints) {
            $family=@(Get-ItlCatalogKeys $Contracts|Where-Object { (Get-ItlCatalogField $Contracts $_).server -ceq $endpoint.name })
            if ($endpoint.name -cmatch '^itl-(roctup|vanessa-ui)-aux-') { $family=@($Matches[1]) }
            if ($family.Count -ne 1) { throw 'ITL_LOCAL_GRANT: check the managed endpoint identity.' }
            $grant=New-ItlCodeModeDefaultGrant (Get-ItlCatalogField $Contracts $family[0]) $endpoint.name
            $grant['server']=$endpoint.name
            if ($family[0] -eq 'cognee') { $grant['checkpoint']=$true }
            $grant
        }
    }
}

# Record only public identities in the existing client receipt. Identity
# includes the binding, so a previous choice cannot authorize a replacement.
function Register-ItlCodeModeReference {
    param([object]$Plan,[object]$Intent)
    $name=[string]$Intent.name
    $prefix=$name -replace '[a-f0-9]{12}$',''
    $identity=Get-ItlProductProjectEndpointBindingHash $Intent
    $historyValue=Get-ItlCatalogField $Plan 'history' @()
    $history=@()
    foreach ($item in @($historyValue)) {
        if ($item -is [Array]) { $history+=@($item) } else { $history+=$item }
    }
    $allBefore=@()
    $allBefore+=@($Plan.before)
    $allBefore+=@($history)
    $sameIdentity=@($allBefore | Where-Object { (Get-ItlCatalogField $_ 'identity' '') -ceq $identity })
    $related=@($allBefore | Where-Object {
        (Get-ItlCatalogField $_ 'sourceId' '') -ceq $Intent.sourceId -or
        ((Get-ItlCatalogField $_ 'role' '') -ceq $Intent.role -and (Get-ItlCatalogField $_ 'configId' '') -ceq $Intent.configId) -or
        ([string](Get-ItlCatalogField $_ 'name' '')).StartsWith($prefix,[StringComparison]::Ordinal)
    })
    # Prefer the exact binding when a historical row for an older host is
    # retained. A changed host must remain disabled until the current name is
    # explicitly enabled.
    $old=@()
    if ($sameIdentity.Count) { $old=@($sameIdentity) } else { $old=@($related) }
    $enabled=$name -cnotin $Plan.disabled
    $suffix=$name.Substring($prefix.Length)
    if (@($Plan.disabled | Where-Object { $_ -clike "itl-ref-*-$($Intent.role)-$suffix" }).Count) { $enabled=$false }
    if ($old.Count) {
        $enabled=$enabled -and $old.Count -eq 1 -and (Get-ItlCatalogField $old[0] 'identity' '') -ceq $identity -and [bool](Get-ItlCatalogField $old[0] 'enabled' $false)
    } elseif (@($Plan.legacy | Where-Object { $_ -cne $name -and $_.StartsWith($prefix,[StringComparison]::Ordinal) }).Count) {
        $enabled=$false
    }
    if ($Plan.enable -ceq $name) {
        $enabled=$true
        $Plan.history=@($history | Where-Object { (Get-ItlCatalogField $_ 'identity' '') -cne $identity })
    }
    $row=[ordered]@{name=$name;sourceId=$Intent.sourceId;role=$Intent.role;configId=$Intent.configId;identity=$identity;enabled=[bool]$enabled;provider=''}
    $Plan.rows+=@($row)
    return $row
}

function Get-ItlCodeModeDeniedKeys {
    param([string]$Client)
    if ($Client -in 'claude-code','command-code') {
        $adapter=Get-ItlClientAdapter 'claude-code'
        $path=Join-Path $script:ProjectRoot $adapter.mcpApprovalPath
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $settings=Read-Utf8Text $path|ConvertFrom-Json -ErrorAction Stop
            foreach ($key in (Get-ItlCatalogField $settings $adapter.mcpApprovalDenyKey @())) { [string]$key }
        }
    }
    if ($Client -eq 'qwen') {
        $path=Join-Path $script:ProjectRoot (Get-ItlClientAdapter $Client).mcpPath
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $settings=Read-Utf8Text $path|ConvertFrom-Json -ErrorAction Stop
            foreach ($key in (Get-ItlCatalogField (Get-ItlCatalogField $settings 'mcp') 'excluded' @())) { [string]$key }
        }
    }
}

function Invoke-ItlCodeModeReferenceSwitch {
    param([string]$Mode,[string]$Name,[object]$Pointer,[string]$Path,[string]$ConfigState,[string]$OwnerState)
    $rows=Get-ItlCatalogField $Pointer 'references' @()
    if ($Mode -eq 'reference-list') {
        $list=@(foreach($row in $rows){[pscustomobject]@{name=$row.name;enabled=[bool]$row.enabled}})
        return [pscustomobject]@{configPath=$Path;servers=$list}
    }
    $matchesByName=@($rows | Where-Object { $_.name -ceq $Name })
    if ($matchesByName.Count -ne 1) { throw 'CATALOG_REFERENCE_UNKNOWN: sync-client-mcp -Client codex and choose the exact managed name from reference-list.' }
    $ref=$matchesByName[0]
    $enabled=$Mode -eq 'reference-enable'
    $changed=$enabled -ne $ref.enabled
    if ($changed) {
        $operation=Read-ItlProductProjectRecord operation
        if ($operation -and $operation.status -notin @('completed','restored','cancelled')) { throw 'CATALOG_OPERATION_PENDING: resume or restore the pinned catalog operation before switching.' }
        $deps=Get-ItlCodeModeDependencies
        if (!$deps -or $deps.itlCodeMode.sha256 -cne $Pointer.binarySha256 -or $deps.aiRules1c.commit -cne $Pointer.rulesCommit) {
            throw 'ITL_CODE_MODE_PACKAGE: reconcile the approved package before switching references.'
        }
        if ($ConfigState -cne (Get-ItlMcpFileState $Path) -or $OwnerState -cne (Get-ItlMcpFileState (Get-ItlManagedMcpStatePath))) {
            throw 'CLIENT_MCP_FINAL_SET_CHANGED: repeat the reference command with the current client settings.'
        }
        if ($enabled) {
            Invoke-Vibecoding1cMcpRegistryOperation {
                $op=$script:ItlMcpRegistryOperation
                if ($op.Contains('enableReference')) { throw 'CATALOG_OPERATION_PENDING: complete the current reference sync first.' }
                $op['enableReference']=$Name
                try { $null=Sync-ItlClientMcpConfigCore -Client codex }
                finally { $op.Remove('enableReference') }
            }
        } else {
            # No network or provider launch for a revocation. A failed
            # discovery of an unrelated service must not prevent this action.
            $artifact=Install-ItlCodeModeArtifact $deps
            if ($Pointer.sha256 -cnotmatch '^[a-f0-9]{64}$' -or !$ref.provider) { throw 'ITL_CODE_MODE_SNAPSHOT_REQUIRED: reconcile the selected reference through sync-client-mcp.' }
            $snapshot=Join-Path (Split-Path -Parent (Get-ItlManagedMcpStatePath)) ('code-mode/'+$Pointer.sha256+'.json')
            $result=Invoke-ItlNativeProcessCapture -FilePath $artifact.path -Arguments @('--catalog',$snapshot,'--sha256',$Pointer.sha256,'--binary-sha256',$artifact.sha256,'--drop-reference',$ref.provider) -TimeoutSeconds 20
            if ($result.exitCode -or !$result.stdout) { throw 'ITL_CODE_MODE_SNAPSHOT_REQUIRED: revocation failed. Disable the client connection until a verified snapshot is restored.' }
            $request=New-ItlCodeModePreparedRequest $artifact codex $result.stdout
            $ref.enabled=$false
            $ref.provider=''
            $request.codeMode['references']=$rows
            $request.codeMode['disabled']=@(@((Get-ItlCatalogField $Pointer 'disabled' @()))+@($Name)|Sort-Object -Unique)
            $null=Write-ItlClientMcpEndpointSet -Requests @($request) -ExpectedInputStates @{$Path=$ConfigState} -ExpectedOwnerState $OwnerState -PreserveUserChanges
        }
        $current=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') 'codex/itl-code-mode'
        $after=@((Get-ItlCatalogField $current 'references' @())|Where-Object { $_.name -ceq $Name -and $_.identity -ceq $ref.identity -and $_.enabled -eq $enabled })
        if ($after.Count -ne 1) { throw 'CATALOG_REFERENCE_UNCONFIRMED: check registry availability and enabled families, then repeat sync and reference-list.' }
    }
    return [pscustomobject]@{name=$Name;enabled=$enabled;changed=$changed;configPath=$Path;clientActivation='unverified';nextAction=$(if($changed){(Get-ItlClientAdapter codex).mcpReloadUserReport})}
}
