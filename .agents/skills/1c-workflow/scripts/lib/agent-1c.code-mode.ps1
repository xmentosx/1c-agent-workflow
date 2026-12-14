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
        [string[]]$DisabledKeys = @()
    )
    if ($Composition.format -ne 1) { throw 'ITL_COMPOSITION_VERSION: refresh the project export.' }
    $targets = [ordered]@{}
    $chosen = @{}
    $references = @{}
    $catalog = Get-ItlCatalogIndex @($Snapshot.catalog.sources) 'sourceId' 'sources'
    # A local project needs no synthetic product registration. The same registry
    # owner resolves foreign bindings. The explicit grant narrows that view.
    if (@($Grants | Where-Object { $_.target -clike 'reference/*' }).Count) {
        if ($null -eq $OwnerSelection) { $OwnerSelection=Read-Vibecoding1cMcpSelection }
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
            $intent = $references[$lookup]
            if ($intent) {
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
        $sources += [ordered]@{family=$family;target=$key;domain=$grant.domain;provider=('p-'+(Get-ItlCatalogHash @($key,$grant.sourceId)).Substring(0,24))
            hostId=$intent.hostId;configId=$id;endpoint=@{id=$family;hostId=$intent.hostId;configId=$id;url=$intent.url};source=$source
            policy=(Get-ItlCatalogField $grant 'policy' @{});read=(Get-ItlCatalogField $grant 'read' @());write=(Get-ItlCatalogField $grant 'write' @())}
    }
    return [ordered]@{format=1;selected=$Composition.selected;targets=@($targets.Values);sources=$sources}
}

function Install-ItlCodeModeArtifact {
    param([object]$Dependencies,[string]$SourcePath=$env:ITL_CODE_MODE_SOURCE_BUILD_EXE)
    $pin = Get-ItlCatalogField $Dependencies 'itlCodeMode'
    if (!$pin -or $pin.catalogVersion -ne 1 -or $pin.assetName -cne 'itl-code-mode.exe' -or
        $pin.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $pin.rulesCommit -cnotmatch '^[a-f0-9]{40}$' -or
        $pin.rulesCommit -cne $Dependencies.aiRules1c.commit -or $pin.os -cne 'windows' -or $pin.arch -cne 'amd64') {
        throw 'ITL_CODE_MODE_PIN: restore the matching executable, catalog and rules lock before sync.'
    }
    $dir = Join-Path $script:ProjectRoot ('.agent-1c/mcp/code-mode/' + $pin.sha256)
    $path = Join-Path $dir $pin.assetName
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        if (!$SourcePath -or !(Test-Path -LiteralPath $SourcePath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $SourcePath).Hash -ine $pin.sha256) {
            throw 'ITL_CODE_MODE_BUILD: supply the exact pinned local build through ITL_CODE_MODE_SOURCE_BUILD_EXE and repeat preparation.'
        }
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::Copy($SourcePath,$path,$false)
    }
    if ((Get-FileHash -LiteralPath $path).Hash -ine $pin.sha256) { throw 'ITL_CODE_MODE_HASH: restore the pinned executable before sync.' }
    $result=Invoke-ItlNativeProcessCapture -FilePath $path -Arguments @('--version') -TimeoutSeconds 10
    if ($result.exitCode -or $result.stdout.Trim() -cne $pin.version) { throw 'ITL_CODE_MODE_VERSION: reconcile build and dependency lock.' }
    return [ordered]@{path=$path;sha256=$pin.sha256;rulesCommit=$pin.rulesCommit}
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
    $sha = Get-StringSha256 $result.stdout
    $catalog = Join-Path $dir ($sha+'.json')
    if (!(Test-Path -LiteralPath $catalog)) { Write-Utf8TextAtomic -Path $catalog -Value $result.stdout }
    $map = Invoke-ItlNativeProcessCapture -FilePath $Artifact.path -Arguments ($common+@('--catalog',$catalog,'--sha256',$sha,'--map')) -TimeoutSeconds 15
    if ($map.exitCode -or !$map.stdout) { throw 'ITL_CODE_MODE_MAP: no usable verified map. Inspect grants and sync again.' }
    $pointer = [ordered]@{sha256=$sha;binarySha256=$Artifact.sha256;rulesCommit=$Artifact.rulesCommit;startup=($Client -eq 'codex');memory=($map.stdout -match '(?m)^memory ');map=$map.stdout.TrimEnd()}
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
        [string]$Selected='',[string[]]$DisabledKeys=@())
    if (!(Test-Path -LiteralPath 'Function:\Get-ItlProjectComposition')) { . (Join-Path $PSScriptRoot 'agent-1c.project-composition.ps1') }
    $composition=Get-ItlProjectComposition -Project $Project -Auxiliary $Auxiliary -Environments $Environments -SourcePath $SourcePath -Selected $Selected
    $contexts=@{}
    foreach ($component in $composition.components) {
        if ($component.catalogMode -eq 'local') { continue }
        $binding=$component.productProject
        if ($AppliedContext -and $binding.projectId -ceq $AppliedContext.projectId -and
            [string](Get-ItlCatalogField $binding 'profileId') -ceq [string](Get-ItlCatalogField $AppliedContext 'profileId')) {
            $contexts[$component.id]=$AppliedContext
        } else {
            $contexts[$component.id]=Resolve-ItlProductProjectRuntimeContext -Snapshot $Snapshot -Binding $binding -ProductVersion $component.version
        }
    }
    New-ItlCodeModeSelection -Composition $composition -Snapshot $Snapshot -Contexts $contexts -Grants $Grants -OwnerSelection $OwnerSelection -SharedEndpoints $SharedEndpoints -DisabledKeys $DisabledKeys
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
            if (!$ownedNames.ContainsKey($name) -or !$entries.Contains($name)) {
                throw "ITL_CODE_MODE_OWNER: reconcile missing or overridden '$name' with its current owner before transition."
            }
        }
        [pscustomobject]@{client=$client;owner=$previous.owner;endpoints=@()}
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
                    if ($family -ceq 'agent-browser') { $session=$endpoint.env.AGENT_BROWSER_SESSION }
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
            $Selection.bindings+=@([ordered]@{family=$family;target=$target;provider=$name;grants=$methods;tools=$tools;checkpoint=$checkpoint;policy=(Get-ItlCatalogField $grant 'policy' @{})})
        }
    }
}

function Get-ItlCodeModeClientPlans {
    param([object]$Dependencies,[object[]]$Requests,[object]$EndpointSet,[object]$Snapshot,
        [object]$Context,[object]$OwnerSelection,[object]$Project,[object[]]$Auxiliary=@())
    $artifact=Install-ItlCodeModeArtifact $Dependencies
    $profiles=Get-ItlCatalogField (Get-ItlCatalogField $OwnerSelection 'codeMode') 'clients' @{}
    $clients=@($Requests.client | Select-Object -Unique)
    foreach ($client in $clients) {
        $profile=Get-ItlCatalogField $profiles $client
        if (!$profile) { throw "ITL_CODE_MODE_APPROVAL: retain the previous setup until the source and method grants for $client have been selected." }
        $observed=Get-ItlClientMcpEnablementObservation -Client $client
        $prior=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') "$client/itl-code-mode"
        $disabled=@($observed.disabledServerIds)+ (Get-ItlCatalogField $prior 'disabled' @())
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
        $selection=Get-ItlCodeModeProjectSelection @params
        Add-ItlCodeModeLocalBindings -Selection $selection -Requests $previous -Grants (Get-ItlCatalogField $profile 'local' @()) -Dependencies $Dependencies -DisabledKeys $disabled
        $request=New-ItlCodeModeClientRequest $artifact $selection $client
        $request.codeMode['disabled']=$disabled
        New-ItlCodeModeTransition $request $previous $selection -DisabledKeys $disabled
    }
}
