# Scoped memory leaf of the existing MCP owner. No network or writes at import.
function Get-ItlMemoryHome {
    return (Join-Path (Get-Vibecoding1cMcpLocalHome) 'memory')
}

function Get-ItlMemoryPath {
    param([string]$Kind,[string]$Key='')
    if($Kind -notin @('identity','workspace','binding','pending','receipt','continuation','usage')){throw 'MEMORY_PATH_KIND'}
    $name=if($Key){Get-ItlCatalogHash $Key}else{'current'}
    return (Join-Path (Join-Path (Get-ItlMemoryHome) $Kind) ($name+'.json'))
}

function Get-ItlMemoryRecordKind {
    param([string]$Path)
    # Private records live in <home>/<kind>/[<workspace>/]<hash>.json.
    $parent=Split-Path -Parent $Path
    foreach($name in @((Split-Path -Leaf $parent),(Split-Path -Leaf (Split-Path -Parent $parent)))){
        if($name -in @('identity','workspace','binding','pending','receipt','continuation','source','usage')){return $name}
    }
    return 'record'
}

function Read-ItlMemoryJson {
    param([string]$Path,[object]$Default=$null,[ValidateRange(1024,4194304)][int]$MaxBytes=262144,[string]$Kind='',[DateTime]$DeadlineUtc=[DateTime]::MaxValue,[switch]$ReadOnlyObject)
    if(-not (Test-Path -LiteralPath $Path -PathType Leaf)){return $Default}
    if(-not $Kind){$Kind=Get-ItlMemoryRecordKind $Path}
    # Another operation may hold or replace this record: that is a transient
    # state, repeated a bounded number of times and never reported as damage.
    if([DateTime]::UtcNow -ge $DeadlineUtc){throw 'MEMORY_DEADLINE'}
    $read=Read-ItlMemoryRecordText $Path $MaxBytes
    for($attempt=1;$read.state -eq 'busy' -and $attempt -lt 3;$attempt++){
        $remaining=($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds
        if($remaining -le 60){throw 'MEMORY_DEADLINE'}
        Start-Sleep -Milliseconds 60
        $read=Read-ItlMemoryRecordText $Path $MaxBytes
    }
    $invalid="MEMORY_RECORD_INVALID: kind=$Kind; the record is not valid UTF-8 JSON. Preserve it and restore a known valid owned copy, not a new identity."
    if($read.state -eq 'absent'){return $Default}
    if($read.state -eq 'busy'){throw "MEMORY_RECORD_BUSY: kind=$Kind; repeat the same operation; the record, IDs and pending are preserved."}
    if($read.state -eq 'oversized'){throw "MEMORY_RECORD_TOO_LARGE: kind=$Kind; the record exceeds its $MaxBytes byte bound. Preserve it; it is not read into the tool context."}
    if($read.state -ne 'ok'){throw $invalid}
    try{
        $object=ConvertFrom-Json -InputObject $read.text -ErrorAction Stop
        if($ReadOnlyObject){return $object}
        return ConvertTo-ItlCatalogCanonicalValue $object
    }
    catch{throw $invalid}
}

function Read-ItlMemoryRecordText {
    param([string]$Path,[int]$MaxBytes)
    # One read attempt. state: ok (with text), absent, busy, oversized, invalid.
    $stream=$null;$reader=$null
    try{
        $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        if($stream.Length -gt $MaxBytes){return @{state='oversized'}}
        $reader=[IO.StreamReader]::new($stream,[Text.UTF8Encoding]::new($false,$true),$true)
        return @{state='ok';text=$reader.ReadToEnd()}
    }
    catch{
        # One handler with explicit type tests. Sibling typed catch clauses are
        # not reliable here: once this function had run often enough, Windows
        # PowerShell 5.1 sent the IOException of a held file to the
        # DirectoryNotFoundException clause and the record read as absent
        # (ScopedCogneeMemory busy-record regression).
        $cause=$_.Exception
        while($cause -is [Management.Automation.RuntimeException] -and $cause.InnerException){$cause=$cause.InnerException}
        if($cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]){return @{state='absent'}}
        if($cause -is [IO.IOException] -or $cause -is [UnauthorizedAccessException]){return @{state='busy'}}
        return @{state='invalid'}
    }
    finally{if($reader){$reader.Dispose()}elseif($stream){$stream.Dispose()}}
}

function Read-ItlMemoryAppliedContext {
    param([Parameter(Mandatory=$true)][string]$Path)
    # The registry owner retains compatibility/proof bytes in this envelope.
    # They are not a memory note or tool context; keep the ordinary 256 KiB
    # record limit and bound only this owner-produced input at 4 MiB.
    return Read-ItlMemoryJson $Path -MaxBytes 4194304 -Kind 'applied-context'
}

function Read-ItlMemoryBranchState {
    param([Parameter(Mandatory=$true)][string]$Path)
    # Lifecycle owns this file and keeps its whole evidence there: 129 event-log
    # acknowledgements took a PM5 branch past 256 KiB and stopped its memory.
    # Memory only reads a few fields, so it keeps the plain parse (8 ms against
    # 230 ms for normalizing that state) under the owner-input bound of 4 MiB.
    return Read-ItlMemoryJson $Path -MaxBytes 4194304 -Kind 'branch-state' -ReadOnlyObject
}

function Update-ItlMemoryJson {
    param([string]$Path,[scriptblock]$Update,[switch]$RemoveWhenEmpty,[DateTime]$DeadlineUtc=[DateTime]::MaxValue)
    # Stable companion of this one private record: never lock the replaceable
    # data inode across File.Replace. No workflow-wide/cross-owner lock or queue.
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $handle=$null;$lockDeadline=[DateTime]::UtcNow.AddSeconds(2)
    while(-not $handle){
        if([DateTime]::UtcNow -ge $DeadlineUtc){throw 'MEMORY_DEADLINE'}
        try{$handle=[IO.File]::Open(($Path+'.write'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)}
        catch [IO.IOException]{
            if([DateTime]::UtcNow.AddMilliseconds(25) -ge $DeadlineUtc){throw 'MEMORY_DEADLINE'}
            if([DateTime]::UtcNow -ge $lockDeadline){throw 'MEMORY_RECORD_BUSY: repeat the same operation; IDs and pending are preserved.'}
            Start-Sleep -Milliseconds 25
        }
    }
    try{
        $current=Read-ItlMemoryJson $Path -DeadlineUtc $DeadlineUtc
        $value=& $Update $current
        if($null -eq $value){
            if($RemoveWhenEmpty){[IO.File]::Delete($Path);return $null}
            throw 'MEMORY_RECORD_EMPTY: an owner update must retain its record.'
        }
        $text=ConvertTo-Json -InputObject $value -Depth 60 -Compress
        if([Text.Encoding]::UTF8.GetByteCount($text) -gt 262144){throw 'MEMORY_RECORD_TOO_LARGE'}
        if([DateTime]::UtcNow -ge $DeadlineUtc){throw 'MEMORY_DEADLINE'}
        Write-Utf8TextAtomic $Path ($text+[Environment]::NewLine)
        return $value
    }finally{$handle.Dispose()}
}

function Get-ItlMemoryRootId {
    param([string]$Root)
    # One stable private ID per local checkout root.
    $root=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    $record=Update-ItlMemoryJson (Get-ItlMemoryPath workspace $root.ToLowerInvariant()) {
        param($old)
        if($old){if($old.projectRoot -ine $root){throw 'MEMORY_WORKSPACE_MISMATCH'};return $old}
        return [ordered]@{schemaVersion=1;workspaceId=[guid]::NewGuid().ToString('N');projectRoot=$root}
    }
    return [string]$record.workspaceId
}

function Get-ItlMemoryMachineGuid {
    # An ordinary user can read this value on Windows 10/11/Server 2019+.
    try{
        $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine,[Microsoft.Win32.RegistryView]::Registry64)
        try{
            $key=$base.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
            if(-not $key){return ''}
            try{return [string]$key.GetValue('MachineGuid','')}finally{$key.Dispose()}
        }finally{$base.Dispose()}
    }catch{return ''}
}

function Get-ItlMemoryHostName {
    return [string][Environment]::MachineName
}

function Get-ItlMemoryHostId {
    # The host name separates cloned virtual machines that share one GUID.
    # No value means the host scope is unavailable; nothing is written.
    $guid=([string](Get-ItlMemoryMachineGuid)).Trim().ToLowerInvariant();$name=([string](Get-ItlMemoryHostName)).Trim().ToLowerInvariant()
    if(-not $guid -or -not $name){return ''}
    return (Get-ItlCatalogHash @($guid,$name))
}

function Get-ItlMemoryWorkspace {
    param([string]$ProjectRoot,[string]$PrincipalId,[string]$MainRoot='')
    if(-not $PrincipalId){throw 'MEMORY_IDENTITY_REQUIRED: map the authenticated Cognee principal explicitly.'}
    $root=[IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\','/')
    $machine=Update-ItlMemoryJson (Get-ItlMemoryPath identity) {
        param($old)
        if($old){return $old}
        return [ordered]@{schemaVersion=1;machineId=[guid]::NewGuid().ToString('N')}
    }
    # workspaceId stays the ID of this branch copy (pending, continuation and
    # the lifecycle cycle key). localProjectId is the main copy shared by all
    # of its branch copies and keys only the workspace dataset.
    $workspaceId=Get-ItlMemoryRootId $root
    $localProjectId=if($MainRoot){Get-ItlMemoryRootId $MainRoot}else{$workspaceId}
    return [ordered]@{workspaceId=$workspaceId;localProjectId=$localProjectId;hostId=(Get-ItlMemoryHostId);developerId=$PrincipalId;machineId=$machine.machineId;workplaceId=(Get-ItlCatalogHash @($PrincipalId,$machine.machineId));projectRoot=$root}
}

function Assert-ItlMemoryBindingCurrent {
    param([object]$Binding)
    if($Binding.schemaVersion -ne 1 -or $Binding.capability -cne 'scoped-cognee-memory-v1'){throw 'MEMORY_BINDING_UNSUPPORTED: reload the client; this memory server and the installed binding format differ.'}
    if($Binding.mode -ne 'enabled'){throw 'MEMORY_DISABLED: use the explicit memory setup; ordinary workflow remains available.'}
    $state=Read-ItlMemoryBranchState $Binding.cycleStatePath
    $cycle=Get-ItlCatalogField $state 'memoryCycle'
    if(-not $cycle -or $cycle.current -cne $Binding.cycleId -or (Get-ItlCatalogField $cycle 'workspaceId') -cne $Binding.identity.workspaceId -or (Get-ItlCatalogField $cycle 'reserved') -or (Get-ItlCatalogField $state 'resetStatus') -eq 'resetting'){
        throw 'MEMORY_STALE_CONTEXT: reload the scoped binding after the existing lifecycle operation completes; old task history is not the new cycle.'
    }
    $applied=Read-ItlMemoryAppliedContext $Binding.appliedPath
    if(-not $applied -or $applied.contextHash -cne $Binding.registryContextHash -or (Get-ItlCatalogHash $applied.context) -cne $applied.contextHash){
        throw 'MEMORY_STALE_CONTEXT: run the existing catalog apply/resume, then explicit memory setup/reload; no new catalog fetch is performed here.'
    }
    $live=Read-ItlMemoryJson (Get-ItlMemoryPath binding $Binding.projectRoot)
    if(-not $live -or $live.mode -ne 'enabled' -or $live.bindingId -cne $Binding.bindingId){throw 'MEMORY_STALE_CONTEXT: this client retains an old/disabled binding; reload it.'}
}

function Get-ItlMemoryScopes {
    param([object]$Binding,[string]$Access='read',[string]$DatasetName='',[string]$KnowledgeArea='',[string]$ReferenceProjectId='')
    if($Access -notin @('read','write')){throw 'MEMORY_ACCESS_INVALID'}
    $context=$Binding.context;$identity=$Binding.identity
    $keys=@{taskCycle=$Binding.cycleId;workplace=$identity.workplaceId;project=$context.projectId;organization=$Binding.provider.organizationId}
    # A binding written before these identities has no workspace/host scope
    # until its owner extends it; the other scopes keep working.
    foreach($pair in @(@{kind='workspace';field='localProjectId'},@{kind='host';field='hostId'})){
        $value=[string](Get-ItlCatalogField $identity $pair.field '')
        if($value){$keys[$pair.kind]=$value}
    }
    $products=@($context.knowledgeContext.productReadCandidates)
    $allowed=@()
    foreach($entry in @($Binding.provider.datasets)){
        $kind=[string](Get-ItlCatalogField $entry 'scopeKind');$id=[string](Get-ItlCatalogField $entry 'scopeId')
        $matches=if($ReferenceProjectId){$Access -ceq 'read' -and $kind -ceq 'project' -and $id -ceq $ReferenceProjectId}
            elseif($kind -eq 'product'){$products -ccontains $id}
            else{$keys.ContainsKey($kind) -and $keys[$kind] -ceq $id}
        if($kind -eq 'taskCycle' -and (Get-ItlCatalogField $entry 'workspaceId') -cne $identity.workspaceId){$matches=$false}
        if(-not $matches -or -not (Get-ItlCatalogField $entry 'admitted' $false) -or @($entry.permissions) -cnotcontains $Access){continue}
        if($DatasetName -and $entry.label -cne $DatasetName){continue}
        if($kind -eq 'product' -and $Access -eq 'write'){
            $areas=@($context.knowledgeContext.knowledgeAreas|Where-Object {$_.areaId -ceq $KnowledgeArea -and $_.status -eq 'applicable' -and $_.memoryHomeProductId -ceq $id})
            if($areas.Count -ne 1){continue}
        }
        if([string]$entry.datasetId -cnotmatch '^[a-fA-F0-9-]{36}$' -or -not $entry.ownerId){throw 'MEMORY_DATASET_UNVERIFIED: supply the native exact ID and owner, not a label lookup.'}
        $allowed+=,$entry
    }
    if($Access -eq 'write' -and (-not $DatasetName -or $allowed.Count -ne 1)){throw 'MEMORY_DESTINATION_REQUIRED: select one dataset_name: a scopeKind from memory_status destinations or an exact label. A kept pending source is completed by remember with its note_id and that dataset_name, or discarded by retire_note(note_id).'}
    return $allowed
}

function Get-ItlMemoryPrivateScopes {
    param([object]$Binding)
    $identity=$Binding.identity
    $scopes=@(@{scopeKind='taskCycle';scopeId=$Binding.cycleId;workspaceId=$identity.workspaceId;label=('itl_task_'+$Binding.cycleId)})
    # The local project, workplace and host are lazy datasets shared under one
    # technical account, with a different identity for each level.
    $localProject=[string](Get-ItlCatalogField $identity 'localProjectId' '')
    if($localProject){$scopes+=@{scopeKind='workspace';scopeId=$localProject;label=('itl_workspace_'+$localProject)}}
    $scopes+=@{scopeKind='workplace';scopeId=$identity.workplaceId;label=('itl_workplace_'+$identity.workplaceId)}
    $hostId=[string](Get-ItlCatalogField $identity 'hostId' '')
    if($hostId){$scopes+=@{scopeKind='host';scopeId=$hostId;label=('itl_host_'+$hostId)}}
    return $scopes
}

function Resolve-ItlMemoryDatasetName {
    param([object]$Binding,[string]$Name)
    # Destinations offer a scope kind instead of the copy-specific label; the
    # exact label stays accepted. A kind that names no single dataset of this
    # binding passes through, so the owner of the call reports it as before.
    $kind=if($Name -ceq 'task'){'taskCycle'}else{$Name}
    if($kind -cnotin @('taskCycle','workspace','workplace','host','project','organization','product')){return $Name}
    $labels=@(Get-ItlMemoryPrivateScopes $Binding|Where-Object {$_.scopeKind -ceq $kind}|ForEach-Object {[string]$_.label})
    if(-not $labels.Count){
        try{$labels=@(Get-ItlMemoryScopes $Binding read|Where-Object {$_.scopeKind -ceq $kind}|ForEach-Object {[string]$_.label})}catch{return $Name}
    }
    if(@($labels|Select-Object -Unique).Count -eq 1){return $labels[0]}
    return $Name
}

function Resolve-ItlMemoryRequestedDatasets {
    param([object]$Binding,[object]$Arguments)
    # recall datasets as the client sent them: each kind or label resolved,
    # none or an empty list meaning the admitted union.
    $requested=Get-ItlCatalogField $Arguments 'datasets' @()
    return ,@(foreach($name in @($requested)){if($null -ne $name){Resolve-ItlMemoryDatasetName $Binding ([string]$name)}})
}

function Find-ItlMemoryNativeDataset {
    param([object]$Binding,[string]$Label,[DateTime]$DeadlineUtc,[object]$Listing=$null)
    if(-not $Listing){$Listing=Invoke-ItlMemoryHttp $Binding.provider GET '/api/v1/datasets' -DeadlineUtc $DeadlineUtc}
    if($Listing.status -ne 200){throw 'MEMORY_DATASET_UNCONFIRMED: the native dataset list is unavailable, so absence is unproven; nothing was created. Repeat the same operation.'}
    return @(@($Listing.body)|Where-Object {$_.name -ceq $Label -and $_.ownerId -ceq $Binding.identity.developerId})
}

function Resolve-ItlMemoryPrivateDataset {
    param([object]$Binding,[string]$Label,[DateTime]$DeadlineUtc,[switch]$LookupOnly,[object]$Listing=$null)
    $private=@(Get-ItlMemoryPrivateScopes $Binding|Where-Object label -CEQ $Label)
    if($private.Count -ne 1){throw 'MEMORY_DESTINATION_REQUIRED: choose an explicit current private label or an admitted shared exact-ID mapping.'}
    $path=Get-ItlMemoryPath binding $Binding.projectRoot;$key=Get-ItlCatalogHash $Label
    $reservation=$null
    if(-not $LookupOnly){$prior=Read-ItlMemoryJson $path;$reservation=Get-ItlCatalogField (Get-ItlCatalogField $prior 'datasetReservations') $key}
    # Another copy or user of the same account may already own this dataset:
    # look it up by exact name and owner before any creation.
    $ambiguous='MEMORY_DATASET_AMBIGUOUS: several native datasets carry this exact name and owner. No further dataset was created; an operator keeps one before this scope is used.'
    $found=@(Find-ItlMemoryNativeDataset $Binding $Label $DeadlineUtc $Listing)
    if($found.Count -gt 1){throw $ambiguous}
    $native=if($found.Count){$found[0]}else{$null}
    if(-not $native){
        if($reservation){throw 'MEMORY_DATASET_UNCONFIRMED: confirm the earlier native creation under this ordinary owner; no duplicate dataset was created.'}
        if($LookupOnly){return $null}
        $null=Update-ItlMemoryJson $path {
            param($current)
            if($current.bindingId -cne $Binding.bindingId){throw 'MEMORY_STALE_CONTEXT'}
            if(-not $current.Contains('datasetReservations')){$current['datasetReservations']=[ordered]@{}}
            if($current.datasetReservations.Contains($key)){throw 'MEMORY_DATASET_UNCONFIRMED: another session owns the creation; reconcile its exact ID.'}
            $current.datasetReservations[$key]=@{state='sending';label=$Label};return $current
        }
        $response=Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/datasets' @{name=$Label} $DeadlineUtc
        if($response.status -eq 200 -or $response.status -eq 201){
            $found=@(Find-ItlMemoryNativeDataset $Binding $Label $DeadlineUtc)
            if($found.Count -gt 1){throw $ambiguous}
            if($found.Count -eq 1 -and [string]$found[0].id -ceq [string]$response.body.id){$native=$found[0]}
        }
    }
    if(-not $native -or $native.name -cne $Label -or $native.ownerId -cne $Binding.identity.developerId -or [string]$native.id -cnotmatch '^[a-fA-F0-9-]{36}$'){
        throw 'MEMORY_DATASET_UNCONFIRMED: preserve the native creation reservation; verify its exact ID/owner before retry.'
    }
    $entry=ConvertTo-ItlCatalogCanonicalValue $private[0]
    $entry['workspaceId']=$Binding.identity.workspaceId
    $entry['datasetId']=$native.id;$entry['ownerId']=$native.ownerId;$entry['admitted']=$true;$entry['permissions']=@('read','write')
    $adoptionDeadline=if($LookupOnly){$DeadlineUtc}else{[DateTime]::MaxValue}
    $updated=Update-ItlMemoryJson $path {
        param($current)
        if($current.bindingId -cne $Binding.bindingId){throw 'MEMORY_STALE_CONTEXT'}
        if($LookupOnly){
            # A concurrent binding update may have added an explicit mapping.
            # Honor it rather than replacing its exact ID or widening grants.
            $mapped=@($current.provider.datasets|Where-Object label -CEQ $Label)
            if($mapped.Count){
                if($mapped.Count -ne 1 -or $mapped[0].datasetId -cne $native.id -or $mapped[0].ownerId -cne $native.ownerId){
                    throw 'MEMORY_DATASET_UNCONFIRMED'
                }
                return $current
            }
        }
        $current.provider.datasets=@($current.provider.datasets|Where-Object label -CNE $Label)+@($entry)
        if(-not $current.Contains('datasetReservations')){$current['datasetReservations']=[ordered]@{}}
        $current.datasetReservations[$key]=@{state='confirmed';label=$Label;datasetId=$native.id}
        return $current
    } -DeadlineUtc $adoptionDeadline
    $Binding.provider.datasets=$updated.provider.datasets
    return $entry
}

function Sync-ItlMemorySharedPrivateDatasets {
    param([object]$Binding,[DateTime]$DeadlineUtc,[string[]]$Datasets=@(),[switch]$IncludeTask)
    $limit=[DateTime]::UtcNow.AddSeconds(2)
    if($DeadlineUtc -lt $limit){$limit=$DeadlineUtc}
    $report=@{notCreated=@();unavailable=@();attempted=$false}
    $mapped=@($Binding.provider.datasets|ForEach-Object {$_.label})
    $missing=@(Get-ItlMemoryPrivateScopes $Binding|Where-Object {
        $mapped -cnotcontains $_.label -and
        (($Datasets.Count -and $Datasets -ccontains $_.label) -or
            (-not $Datasets.Count -and ($IncludeTask -or $_.scopeKind -ne 'taskCycle')))
    })
    if(-not $missing.Count){return $report}
    # One list serves all scopes. Never create a dataset during a read.
    $listing=$null;$listFailure=''
    try{
        $response=Invoke-ItlMemoryHttp $Binding.provider GET '/api/v1/datasets' -DeadlineUtc $limit -Raw
        if($response.status -ne 200 -or [string]$response.body -notmatch '^\s*\['){throw 'MEMORY_DATASET_UNCONFIRMED'}
        $rows=@($response.body|ConvertFrom-Json -ErrorAction Stop|ForEach-Object {$_})
        if(@($rows|Where-Object {-not (Get-ItlCatalogField $_ 'name') -or -not (Get-ItlCatalogField $_ 'ownerId')}).Count){throw 'MEMORY_DATASET_UNCONFIRMED'}
        $listing=@{status=200;body=$rows}
    }catch{
        $listFailure=if($_.Exception.Message -in @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED: deadline')){
            'discovery_deadline'
        }else{'listing_unavailable'}
    }
    if([DateTime]::UtcNow -ge $limit){$listFailure='discovery_deadline'}
    $report.attempted=$true
    foreach($scope in $missing){
        $reason=$listFailure
        if(-not $reason){
            try{
                if([DateTime]::UtcNow -ge $limit){throw 'MEMORY_DEADLINE'}
                $native=if($scope.scopeKind -eq 'taskCycle'){
                    Find-ItlMemoryNativeDataset $Binding $scope.label $limit $listing
                }else{
                    Resolve-ItlMemoryPrivateDataset $Binding $scope.label $limit -LookupOnly -Listing $listing
                }
                if([DateTime]::UtcNow -ge $limit){throw 'MEMORY_DEADLINE'}
                if(-not $native){$report.notCreated+=@($scope.label);continue}
                if(@(Get-ItlMemoryScopes $Binding read $scope.label).Count -eq 1){continue}
                $reason='not_admitted'
            }catch{
                $reason=if([DateTime]::UtcNow -ge $limit -or $_.Exception.Message -eq 'MEMORY_DEADLINE'){'discovery_deadline'}else{'dataset_unverified'}
            }
        }
        $report.unavailable+=@{scopeKind=$scope.scopeKind;label=$scope.label;reason=$reason}
    }
    return $report
}

function Invoke-ItlMemoryHttp {
    param([object]$Provider,[string]$Method,[string]$Path,[object]$Body=$null,[DateTime]$DeadlineUtc,[string]$ContentType='application/json',[switch]$Raw,[switch]$Defer)
    $remaining=[int][Math]::Min(60000,($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds)
    if($remaining -le 0){throw 'MEMORY_DEADLINE'}
    $base=[uri]([string]$Provider.url)
    if($base.Scheme -notin @('http','https') -or $base.UserInfo -or $Path -notmatch '^/(?:api/v1/|openapi\.json$)'){throw 'MEMORY_ENDPOINT_INVALID'}
    $credentialPath=[IO.Path]::GetFullPath([string]$Provider.credentialFile)
    $privatePrefix=[IO.Path]::GetFullPath((Get-Vibecoding1cMcpLocalHome)).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if(-not $credentialPath.StartsWith($privatePrefix,[StringComparison]::OrdinalIgnoreCase)){throw 'MEMORY_CREDENTIAL_PRIVATE: store ordinary-account credentials inside the existing user-local MCP home, outside the project/reset tree.'}
    $credential=Read-ItlMemoryJson $credentialPath
    $apiKey=[string](Get-ItlCatalogField $credential 'apiKey' '')
    $accessToken=[string](Get-ItlCatalogField $credential 'accessToken' '')
    if([string]::IsNullOrWhiteSpace($apiKey) -and [string]::IsNullOrWhiteSpace($accessToken)){throw 'MEMORY_CREDENTIAL_REQUIRED: configure an ordinary-account apiKey privately (legacy accessToken is supported); no administrator credentials.'}
    Add-Type -AssemblyName System.Net.Http
    $handler=[Net.Http.HttpClientHandler]::new();$handler.AllowAutoRedirect=$false
    $client=[Net.Http.HttpClient]::new($handler)
    $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method),$base.AbsoluteUri.TrimEnd('/')+$Path)
    if(-not [string]::IsNullOrWhiteSpace($apiKey)){$request.Headers.Add('X-Api-Key',$apiKey)}
    else{$request.Headers.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$accessToken)}
    $request.Headers.Accept.ParseAdd('application/json')
    if($null -ne $Body){
        $text=if($Body -is [string]){$Body}else{ConvertTo-Json -InputObject $Body -Depth 60 -Compress}
        $request.Content=[Net.Http.ByteArrayContent]::new([Text.Encoding]::UTF8.GetBytes($text))
        $request.Content.Headers.ContentType=[Net.Http.Headers.MediaTypeHeaderValue]::Parse($ContentType)
    }
    $pending=[pscustomobject]@{client=$client;handler=$handler;request=$request;response=$null;task=$null;deadline=$DeadlineUtc;raw=$Raw.IsPresent;closed=$false}
    $remaining=[int][Math]::Min(60000,($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds)
    if($remaining -le 0){Close-ItlMemoryHttp $pending;throw 'MEMORY_DEADLINE'}
    $client.Timeout=[TimeSpan]::FromMilliseconds($remaining)
    try{$pending.task=$client.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead)}
    catch{Close-ItlMemoryHttp $pending;throw 'MEMORY_TRANSPORT_UNCONFIRMED'}
    if($Defer){return $pending}
    return (Complete-ItlMemoryHttp $pending)
}

function Close-ItlMemoryHttp {
    param([object]$Pending)
    if(-not (Get-ItlCatalogField $Pending 'client') -or $Pending.closed){return}
    $Pending.closed=$true
    # This operation owns only these HTTP requests, never another process.
    $Pending.client.CancelPendingRequests()
    if(-not $Pending.response -and $Pending.task -and $Pending.task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion){$Pending.response=$Pending.task.GetAwaiter().GetResult()}
    if($Pending.response){$Pending.response.Dispose()}
    $Pending.request.Dispose();$Pending.client.Dispose();$Pending.handler.Dispose()
}

function Read-ItlMemoryHttpText {
    param([object]$Content,[DateTime]$DeadlineUtc,[int]$ByteLimit)
    $remaining=[int][Math]::Max(0,($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds)
    $open=$Content.ReadAsStreamAsync()
    if(-not $remaining -or -not $open.Wait($remaining)){throw 'MEMORY_DEADLINE'}
    $stream=$open.GetAwaiter().GetResult()
    $buffer=[byte[]]::new(8192);$memory=[IO.MemoryStream]::new()
    try{
        while($true){
            $remaining=[int][Math]::Max(0,($DeadlineUtc-[DateTime]::UtcNow).TotalMilliseconds)
            if(-not $remaining){throw 'MEMORY_DEADLINE'}
            $read=$stream.ReadAsync($buffer,0,$buffer.Length)
            if(-not $read.Wait($remaining)){throw 'MEMORY_DEADLINE'}
            $n=$read.GetAwaiter().GetResult();if(-not $n){break}
            if($memory.Length+$n -gt $ByteLimit){throw 'MEMORY_RESPONSE_BOUNDED'}
            $memory.Write($buffer,0,$n)
        }
        return [Text.UTF8Encoding]::new($false,$true).GetString($memory.ToArray())
    }finally{$stream.Dispose();$memory.Dispose()}
}

function Complete-ItlMemoryHttp {
    param([object]$Pending)
    # A synchronous transport can supply an already completed response.
    if(-not (Get-ItlCatalogField $Pending 'task')){return $Pending}
    try{
        $remaining=[int][Math]::Max(0,($Pending.deadline-[DateTime]::UtcNow).TotalMilliseconds)
        try{
            $ready=$remaining -gt 0 -and $Pending.task.Wait($remaining)
        }catch{
            if([DateTime]::UtcNow -ge $Pending.deadline -or $Pending.task.IsCanceled){
                throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'
            }
            throw 'MEMORY_TRANSPORT_UNCONFIRMED'
        }
        if(-not $ready){throw 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'}
        $Pending.response=$Pending.task.GetAwaiter().GetResult()
        $status=[int]$Pending.response.StatusCode
        if($status -ge 400 -and -not $Pending.raw){
            $failure=[ordered]@{status=$status;body=$null}
            if($status -eq 422 -and $Pending.request.Method.Method -ceq 'POST' -and $Pending.request.RequestUri.AbsolutePath.EndsWith('/api/v1/recall',[StringComparison]::Ordinal)){
                # Only a fixed diagnostic leaves the transport. A malformed, oversized or slow
                # error page still returns the original HTTP status.
                $limit=[DateTime]::UtcNow.AddSeconds(1)
                if($Pending.deadline -lt $limit){$limit=$Pending.deadline}
                try{
                    $page=Read-ItlMemoryHttpText $Pending.response.Content $limit 8192
                    $detail=($page | ConvertFrom-Json -ErrorAction Stop).detail
                    if($detail -is [string] -and $detail -cmatch '(?s)^\s*Error code:\s*403\b.*\[EmbeddingCredentialsError\]\s*$'){
                        $failure['failureKind']='embedding_access_denied'
                    }
                }catch{}
            }
            return [pscustomobject]$failure
        }
        $text=Read-ItlMemoryHttpText $Pending.response.Content $Pending.deadline 2097152
        $value=if($Pending.raw){$text}elseif($text){$text|ConvertFrom-Json -ErrorAction Stop}else{$null}
        return [pscustomobject]@{status=$status;body=$value}
    }finally{Close-ItlMemoryHttp $Pending}
}

function Get-ItlMemoryToolPolicy {
    param([object]$Provider=$null)
    $values=@([Environment]::GetEnvironmentVariable('TOOL_COGNEE','Process'),(Get-ItlCatalogField $Provider 'toolPolicy' 'auto'))
    $modes=@(foreach($value in $values){
        $mode=([string]$value).Trim().ToLowerInvariant()
        if(-not $mode){$mode='auto'}
        if($mode -notin @('off','auto','required')){throw 'MEMORY_TOOL_POLICY_INVALID: correct TOOL_COGNEE/common toolPolicy; no provider call was made.'}
        $mode
    })
    if($modes -contains 'off'){return 'off'}
    if($modes -contains 'required'){return 'required'}
    return 'auto'
}

function Assert-ItlMemoryPrincipal {
    param([object]$Binding,[DateTime]$DeadlineUtc)
    if((Get-ItlMemoryToolPolicy $Binding.provider) -eq 'off'){throw 'MEMORY_TOOL_OFF'}
    $me=Invoke-ItlMemoryHttp $Binding.provider GET '/api/v1/users/me' -DeadlineUtc $DeadlineUtc
    $super=Get-ItlCatalogField $me.body 'is_superuser'
    if($me.status -ne 200 -or [string](Get-ItlCatalogField $me.body 'id') -cne [string]$Binding.identity.developerId -or $super -isnot [bool] -or $super){
        throw 'MEMORY_PRINCIPAL_UNVERIFIED: map the authenticated ordinary principal; do not use administrator credentials.'
    }
}

function Get-ItlMemoryIntentHash {
    param([object]$Note)
    $origin=Get-ItlCatalogField $Note 'updatedByOrigin' (Get-ItlCatalogField $Note 'origin' @{})
    # An intent says status=standing; the stored note says status=verified plus
    # a standing mark, so a copy on the previous workflow reads it as verified.
    $status=[string]$Note.status;$standing=($status -ceq 'standing') -or [bool](Get-ItlCatalogField $Note 'standing' $false)
    if($standing){$status='verified'}
    $value=@{
        fact=(Get-ItlCatalogField $Note 'fact' (Get-ItlCatalogField $Note 'data'))
        applicability=$Note.applicability;evidence=$Note.evidence;status=$status
        source=(Get-ItlCatalogField $origin 'source' (Get-ItlCatalogField $Note 'source' ''))
        revision=(Get-ItlCatalogField $origin 'revision' (Get-ItlCatalogField $Note 'revision' ''))
    }
    # Only present values extend the hash: notes, pending and receipts written
    # before title/standing keep their recorded value.
    $title=[string](Get-ItlCatalogField $Note 'title' '')
    if($title){$value['title']=$title}
    if($standing){$value['standing']=$true}
    return (Get-ItlCatalogHash $value)
}

function Get-ItlMemoryNoteTitle {
    param([object]$Note)
    # An explicit title, else the first sentence of the fact; safe as one
    # segment of a document name. A lead such as "PM5." names nothing: 81 of 99
    # PM5 task notes had no title and many were listed under that one word.
    $title=[string](Get-ItlCatalogField $Note 'title' '')
    if(-not $title){
        $title=@(([string](Get-ItlCatalogField $Note 'fact' (Get-ItlCatalogField $Note 'data' ''))).Trim() -split "\r?\n")[0]
        $sentence=[regex]::Match($title,('^(.{20,}?[.!?'+[char]0x2026+'])(?:\s|$)'))
        if($sentence.Success){$title=$sentence.Groups[1].Value}
    }
    $title=[regex]::Replace([regex]::Replace($title,'[\p{C}/\\~"]+',' '),'\s+',' ').Trim()
    if($title.Length -gt 80){$title=$title.Substring(0,80).TrimEnd()}
    return $title
}

function Get-ItlMemoryNoteKey {
    param([string]$NoteId)
    return (Get-ItlCatalogHash $NoteId).Substring(0,8)
}

function Get-ItlMemoryDocumentName {
    param([object]$Note)
    # <status>~<knowledge area>~<title>~<id8>.txt. Cognee lists this name and
    # replaces it on every update, so one dataset listing is the index. The
    # original stays authoritative; the name is derived from it.
    $status=if(Get-ItlCatalogField $Note 'standing' $false){'standing'}else{[string]$Note.status}
    $area=''
    if($Note.scope.kind -eq 'product'){$area=[regex]::Replace([string](Get-ItlCatalogField $Note.applicability 'knowledgeArea' ''),'[\p{C}/\\~"\s]+','-')}
    $title=Get-ItlMemoryNoteTitle $Note;$key=Get-ItlMemoryNoteKey ([string]$Note.noteId)
    # The qualified server limit is 255 bytes with its own suffix; keep 200.
    while($title -and [Text.Encoding]::UTF8.GetByteCount(('{0}~{1}~{2}~{3}.txt' -f $status,$area,$title,$key)) -gt 200){$title=$title.Substring(0,$title.Length-1).TrimEnd()}
    return ('{0}~{1}~{2}~{3}.txt' -f $status,$area,$title,$key)
}

function ConvertFrom-ItlMemoryDocumentName {
    param([string]$Name)
    # $null is a note of the previous name format, not an error.
    $match=[regex]::Match([string]$Name,'^(candidate|verified|standing)~([^~]*)~([^~]*)~([0-9a-f]{8})(?:\.txt)?$')
    if(-not $match.Success){return $null}
    return @{status=$match.Groups[1].Value;area=$match.Groups[2].Value;title=$match.Groups[3].Value;key=$match.Groups[4].Value}
}

function Get-ItlMemoryLevelLimits {
    # Maxima per level in the order memory_status reports them:
    # standing notes returned in full / index rows.
    return [ordered]@{
        project=@{standing=5;index=30};workspace=@{standing=2;index=10};organization=@{standing=5;index=30}
        product=@{standing=3;index=20};host=@{standing=3;index=10};workplace=@{standing=3;index=10};taskCycle=@{standing=0;index=10}
    }
}

function Get-ItlMemoryDatasetRows {
    param([object]$Binding,[object]$Dataset,[DateTime]$DeadlineUtc,[object]$Response=$null)
    # One page of up to 1000 documents: ID, parsed name and last change.
    $listing=if($null -ne $Response){$Response}else{Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/$($Dataset.datasetId)/data?limit=1000" -DeadlineUtc $DeadlineUtc}
    if($listing.status -ne 200){throw 'MEMORY_DATASET_UNAVAILABLE: the dataset listing is unavailable; repeat the same operation.'}
    return @(foreach($item in @($listing.body)){
        $id=[string](Get-ItlCatalogField $item 'id' '')
        if($id -cnotmatch '^[a-fA-F0-9-]{36}$'){continue}
        @{dataId=$id;dataset=$Dataset;parsed=(ConvertFrom-ItlMemoryDocumentName ([string](Get-ItlCatalogField $item 'name' '')));updatedAt=[string](Get-ItlCatalogField $item 'updatedAt' (Get-ItlCatalogField $item 'createdAt' ''));note=$null}
    })
}

function Complete-ItlMemoryPending {
    param([object]$Binding,[string]$NoteId,[string]$IntentHash,[string]$DatasetId,[string]$DataId)
    $path=Get-ItlMemoryPendingPath $Binding $NoteId
    if(Test-Path -LiteralPath $path){
        $null=Update-ItlMemoryJson $path {param($old)
            $attempt=Get-ItlCatalogField $old 'attempt'
            $target=Get-ItlCatalogField $old 'targetDataId'
            if($attempt -and $attempt.datasetId -ceq $DatasetId -and (-not $target -or $target -ceq $DataId) -and
                $attempt.instanceId -ceq $Binding.provider.instanceId -and $attempt.principalId -ceq $Binding.identity.developerId -and
                (Get-ItlMemoryIntentHash $old.intent) -ceq $IntentHash){
                $old['state']='durable'
                $source=Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $Binding.identity.workspaceId) ((Get-ItlCatalogHash $NoteId)+'.json')
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $source))
                Write-Utf8TextAtomic $source (ConvertTo-Json -InputObject $old -Depth 60 -Compress)
                # Persist exact source, then delete while its stable private
                # record guard is held. No replacement/new writer
                # can be erased by a later unconditional Remove-Item.
                return $null
            }
            return $old
        } -RemoveWhenEmpty
    }
}

function Get-ItlMemoryOriginal {
    param([object]$Binding,[object]$Dataset,[string]$DataId,[DateTime]$DeadlineUtc,[object]$Response=$null)
    if($DataId -cnotmatch '^[a-fA-F0-9-]{36}$'){return $null}
    $raw=if($null -ne $Response){Complete-ItlMemoryHttp $Response}else{Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/$($Dataset.datasetId)/data/$DataId/raw" -DeadlineUtc $DeadlineUtc -Raw}
    if($raw.status -eq 404){return $null}
    if($raw.status -ne 200){throw 'MEMORY_SOURCE_UNAVAILABLE: no current authorized original; do not use a cached fragment.'}
    try{$note=ConvertTo-ItlCatalogCanonicalValue ($raw.body|ConvertFrom-Json -ErrorAction Stop)}catch{return $null}
    if((Get-ItlCatalogField $note 'format') -cne 'itl-memory-v1' -or $note.scope.kind -cne $Dataset.scopeKind -or $note.scope.id -cne $Dataset.scopeId){return $null}
    return $note
}

function Test-ItlMemoryAreaApplicable {
    param([object]$Binding,[string]$Area,[string]$ProductId)
    # One rule for recall cards and for index rows of a product dataset.
    $rule=if($Area){Get-ItlCatalogField $Binding.memoryProjection.knowledgeAreas $Area}else{$null}
    if(-not $rule -or (Get-ItlCatalogField $rule 'memoryHomeProductId') -cne $ProductId){return $false}
    $result=Resolve-ItlCatalogArea $Binding.memoryProjection.snapshot $Binding.context.productId $rule (ConvertTo-Agent1cHashtable $Binding.context.knowledgeContext.conditionValues) ([string]$Binding.context.knowledgeContext.productVersion)
    return ($result.status -eq 'applicable')
}

function Get-ItlMemoryNoteExclusionReason {
    param([object]$Binding,[object]$Note,[string]$ReferenceProjectId='')
    if($Note.status -ne 'verified'){return 'note_inapplicable'}
    $project=Get-ItlCatalogField $Note.applicability 'projectId'
    if($ReferenceProjectId){
        if($Note.scope.kind -ceq 'project' -and $Note.scope.id -ceq $ReferenceProjectId -and
            (-not $project -or $project -ceq $ReferenceProjectId)){return ''}
        return 'note_inapplicable'
    }
    if($project -and $project -cne $Binding.context.projectId){return 'note_inapplicable'}
    if($Note.scope.kind -eq 'taskCycle' -and ($Note.scope.id -cne $Binding.cycleId -or (Get-ItlCatalogField $Note.origin 'projectId') -cne $Binding.context.projectId)){return 'note_inapplicable'}
    if($Note.scope.kind -eq 'product' -and -not (Test-ItlMemoryAreaApplicable $Binding ([string](Get-ItlCatalogField $Note.applicability 'knowledgeArea' '')) ([string]$Note.scope.id))){return 'note_inapplicable'}
    $requiresProducts=Get-ItlCatalogField $Note.applicability 'requiresProducts' @()
    foreach($required in $requiresProducts){if(@($Binding.memoryProjection.composition) -cnotcontains $required){return 'note_inapplicable'}}
    $check=[ordered]@{availableIn=@($Binding.context.productId)}
    $available=Get-ItlCatalogField $Note.applicability 'availableIn'
    if($available){$check.availableIn=$available}
    foreach($field in @('conditions','versionRange')){$value=Get-ItlCatalogField $Note.applicability $field;if($value){$check[$field]=$value}}
    $result=Resolve-ItlCatalogArea $Binding.memoryProjection.snapshot $Binding.context.productId $check (ConvertTo-Agent1cHashtable $Binding.context.knowledgeContext.conditionValues) ([string]$Binding.context.knowledgeContext.productVersion)
    if($result.status -eq 'applicable'){return ''}
    if($result.status -eq 'needs-review'){return 'note_applicability_unresolved'}
    return 'note_inapplicable'
}

function Test-ItlMemoryNoteApplicable {
    param([object]$Binding,[object]$Note,[string]$ReferenceProjectId='')
    return (-not (Get-ItlMemoryNoteExclusionReason $Binding $Note $ReferenceProjectId))
}

function Assert-ItlMemoryConditionKeys {
    param([object]$Binding,[object]$Applicability,[string]$PendingGuidance)
    $conditions=Get-ItlCatalogField $Applicability 'conditions'
    if($null -eq $conditions -or @($conditions).Count -eq 0){return}
    # A recognized condition need not be true, or even set, in the writing copy.
    # Shared notes can carry conditions declared for another catalog product.
    $known=@(Get-ItlCatalogKeys $Binding.context.knowledgeContext.conditionValues)
    $areas=Get-ItlCatalogField $Binding.memoryProjection.snapshot.relations 'knowledgeAreas'
    foreach($areaId in @(Get-ItlCatalogKeys $areas)){
        $known+=@((Get-ItlCatalogField (Get-ItlCatalogField $areas $areaId) 'conditions' @()))
    }
    foreach($key in @($conditions)){
        if($key -isnot [string] -or $known -notcontains $key){
            throw "MEMORY_CONDITION_UNKNOWN: applicability.conditions accepts only keys declared in the catalog or configured for this copy. Put prose conditions in data, or supply recognized keys. ${PendingGuidance}: repeat remember with that note_id and corrected data or applicability."
        }
    }
}

function Get-ItlMemoryRecordKey {
    param([object]$Binding,[string]$DatasetId,[string]$NoteId)
    return (Get-ItlCatalogHash @($Binding.provider.instanceId,$Binding.identity.developerId,$DatasetId,$NoteId))
}

function Find-ItlMemoryNativeNote {
    param([object]$Binding,[object]$Dataset,[string]$NoteId,[DateTime]$DeadlineUtc)
    $rows=@(Get-ItlMemoryDatasetRows $Binding $Dataset $DeadlineUtc);$key=Get-ItlMemoryNoteKey $NoteId;$count=0
    # A current name carries the note key: read those originals first, then
    # names of the previous format. A name with another key is another note.
    $ordered=@($rows|Where-Object {$_.parsed -and $_.parsed.key -ceq $key})+@($rows|Where-Object {-not $_.parsed})
    foreach($row in $ordered){
        if($count++ -ge 24 -or [DateTime]::UtcNow -ge $DeadlineUtc){break}
        $id=$row.dataId
        $note=Get-ItlMemoryOriginal $Binding $Dataset $id $DeadlineUtc
        if($note -and $note.noteId -ceq $NoteId){return [ordered]@{dataId=$id;note=$note}}
    }
    # Absence in a bounded page is never permission to replay an uncertain write.
    return $null
}

function Get-ItlMemoryWriteRecovery {
    param([object]$Receipt,[string]$DatasetName)
    $httpStatus=Get-ItlCatalogField $Receipt 'httpStatus'
    $feedback=[ordered]@{state=$Receipt.state;pending=$true;noteId=$Receipt.noteId;datasetName=$DatasetName}
    if($Receipt.dataId){$feedback['dataId']=$Receipt.dataId}
    if($httpStatus){$feedback['httpStatus']=$httpStatus}
    $feedback['continuation']=if($Receipt.state -eq 'rejected' -and $httpStatus){
        $action=switch([int]$httpStatus){
            401 {'Restore the ordinary account credential.'}
            403 {'Verify native write access for the same account and dataset.'}
            429 {'Wait for the native rate limit to clear.'}
            default {"Check native request validation and destination for HTTP $httpStatus."}
        }
        "No confirmed save. $action The draft is kept under this note_id. The adapter repeats this remember itself while the copy uses memory. Continue the task and report the draft if memory_status still lists it."
    }else{
        'Save unconfirmed. Use memory_status with datasetName as dataset_name and noteId as note_id to check the original. Keep the pending note; do not replay the write or change destination. The adapter also reconciles it on later calls.'
    }
    return $feedback
}

function Resolve-ItlMemoryExactWrite {
    param($Binding,[string]$DatasetName,[string]$NoteId,[string]$DataId,[string]$KnowledgeArea,[DateTime]$Deadline)
    # A logical project write may have landed at a product home. Only the exact
    # native ID plus its note ID can select that original, never a search hit.
    $sources=@(Get-ItlMemoryScopes $Binding read $DatasetName)
    if(-not $DatasetName -or $sources.Count -ne 1){throw 'MEMORY_DESTINATION_REQUIRED: use the admitted dataset name from the card or routedTo.'}
    if($sources[0].scopeKind -eq 'project'){
        $sources+=@(Get-ItlMemoryScopes $Binding read | Where-Object scopeKind -EQ product)
    }
    foreach($source in $sources){
        $note=Get-ItlMemoryOriginal $Binding $source $DataId $Deadline
        if(-not $note){continue}
        if($note.noteId -cne $NoteId){
            throw 'MEMORY_NOTE_ID_MISMATCH: read memory_status with dataset_name and data_id, then use the full noteId of that original.'
        }
        $area=[string](Get-ItlCatalogField $note.applicability 'knowledgeArea' '')
        if($source.scopeKind -eq 'product' -and $KnowledgeArea -and $area -cne $KnowledgeArea){
            throw "MEMORY_AREA_MISMATCH: use the original knowledgeArea=$area and dataset_name=$($source.label) with the same IDs."
        }
        # Recheck the live grant and the original area even when a receipt exists.
        $target=@(Get-ItlMemoryScopes $Binding write $source.label $area)
        if($target[0].datasetId -cne $source.datasetId){throw 'MEMORY_DATASET_UNVERIFIED: check the current mapping before correcting this note.'}
        return @{dataset=$source;note=$note;area=$area;dataId=$DataId}
    }
    throw "MEMORY_EXACT_SOURCE_REQUIRED: check memory_status with the original dataset_name and data_id=$DataId. Repeat with the full note_id and data_id. Never create a replacement."
}

function Get-ItlMemoryPendingPath {
    param([object]$Binding,[string]$NoteId)
    return (Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'pending') $Binding.identity.workspaceId) ((Get-ItlCatalogHash $NoteId)+'.json'))
}

function Get-ItlMemoryDefaultNoteId {
    param([object]$Binding,[string]$Data)
    return (Get-ItlCatalogHash @($Binding.identity.workspaceId,$Binding.context.projectId,$Data))
}

function Invoke-ItlMemoryRemember {
    param([object]$Binding,[string]$Data,[string]$DatasetName,[string]$NoteId='', [object]$Applicability=@{},[object[]]$Evidence=@(),[string]$Status='candidate',[string]$Source='', [string]$Revision='',[string]$DataId='',[string]$Title='',[switch]$ContextHold,[int]$BudgetSeconds=60)
    try{return Invoke-ItlMemoryRememberOnce @PSBoundParameters}
    catch{
        # The server did not answer before the write was sent. The checked draft
        # is marked, so maintenance can send it without the agent.
        $code=([string]$_.Exception.Message -split ':')[0]
        if($code -cnotin @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED','MEMORY_DATASET_UNAVAILABLE','MEMORY_SOURCE_UNAVAILABLE')){throw}
        $id=if($NoteId){$NoteId}else{Get-ItlMemoryDefaultNoteId $Binding $Data}
        $path=Get-ItlMemoryPendingPath $Binding $id
        if(-not (Test-Path -LiteralPath $path)){throw}
        $null=Update-ItlMemoryJson $path {param($old) if($old){$old['resend']=$true};return $old}
        throw "${code}: the memory server did not answer, so nothing was sent. The draft is kept under note_id=$id and the adapter sends it itself on a later memory call of this copy. Continue the task."
    }
}

function Invoke-ItlMemoryRememberOnce {
    param([object]$Binding,[string]$Data,[string]$DatasetName,[string]$NoteId='', [object]$Applicability=@{},[object[]]$Evidence=@(),[string]$Status='candidate',[string]$Source='', [string]$Revision='',[string]$DataId='',[string]$Title='',[switch]$ContextHold,[int]$BudgetSeconds=60)
    $deadline=[DateTime]::UtcNow.AddSeconds($BudgetSeconds)
    if([string]::IsNullOrWhiteSpace($Data) -or [Text.Encoding]::UTF8.GetByteCount($Data) -gt 16384 -or $Status -notin @('candidate','verified','standing')){throw 'MEMORY_NOTE_INVALID: data is one non-empty fact up to 16 KiB; status is candidate, verified or standing.'}
    $Title=$Title.Trim()
    if($Title.Length -gt 80){throw 'MEMORY_NOTE_INVALID: title is at most 80 characters.'}
    if($Status -eq 'verified' -and $Evidence.Count -eq 0){throw 'MEMORY_EVIDENCE_REQUIRED: verified and standing need evidence [{source,reference}]; keep an unsupported assumption as candidate.'}
    foreach($proof in $Evidence){if(-not (Get-ItlCatalogField $proof 'source') -and -not (Get-ItlCatalogField $proof 'reference')){throw 'MEMORY_EVIDENCE_REQUIRED: evidence needs an identifiable source/reference.'}}
    if($Status -eq 'standing'){
        $userProof=$Evidence | Where-Object {
            $reference=Get-ItlCatalogField $_ 'reference'
            $quote=Get-ItlCatalogField $_ 'quote'
            (Get-ItlCatalogField $_ 'source') -eq 'user' -and
                $reference -is [string] -and -not [string]::IsNullOrWhiteSpace($reference) -and
                $quote -is [string] -and -not [string]::IsNullOrWhiteSpace($quote)
        } | Select-Object -First 1
        if(-not $userProof){throw 'MEMORY_EVIDENCE_REQUIRED: standing needs one evidence entry with source=user, a chat reference and a direct quote of the future obligation for this scope. Supply the original words or leave the remark in this task. Use verified only for an independently supported fact or convention.'}
    }
    if($DataId -and -not $NoteId){throw 'MEMORY_NOTE_ID_REQUIRED: pair the exact native data ID with the recalled note ID.'}
    $intent=[ordered]@{data=$Data;datasetName=$DatasetName;applicability=$Applicability;evidence=$Evidence;status=$Status;source=$Source;revision=$Revision;at=[DateTime]::UtcNow.ToString('o')}
    if($Title){$intent['title']=$Title}
    # The default ID ignores the destination: repeating the same fact with a
    # chosen dataset completes its pending record instead of leaving an orphan.
    if(-not $NoteId){$NoteId=Get-ItlMemoryDefaultNoteId $Binding $Data}
    if($NoteId -cnotmatch '^[a-zA-Z0-9._-]{1,128}$'){throw 'MEMORY_NOTE_ID_INVALID'}
    $kept="The pending source is kept under note_id=$NoteId"
    $pendingPath=Get-ItlMemoryPendingPath $Binding $NoteId
    $pending=Update-ItlMemoryJson $pendingPath {param($old)
        $unresolved=$old -and $old.state -ne 'durable'
        $attempt=if($unresolved){Get-ItlCatalogField $old 'attempt'}else{$null}
        $targetId=Get-ItlCatalogField $old 'targetDataId'
        if($attempt -and $targetId -and $DataId -ceq $targetId -and -not (Get-ItlCatalogField $Applicability 'knowledgeArea')){
            $storedArea=Get-ItlCatalogField $old.intent.applicability 'knowledgeArea'
            if($storedArea){
                $intent.applicability=ConvertTo-ItlCatalogCanonicalValue $Applicability
                $intent.applicability['knowledgeArea']=$storedArea
            }
        }
        if($unresolved -and $targetId -and -not $DataId){
            throw "MEMORY_EXACT_SOURCE_REQUIRED: this draft updates an original. Retry with note_id=$NoteId and data_id=$targetId or discard the unsent draft with retire_note(note_id)."
        }
        if($attempt -and $targetId -and $targetId -cne $DataId){throw 'MEMORY_NOTE_ID_MISMATCH: reconcile the sent update with its original data_id.'}
        $replaced=@()
        if($unresolved -and $old.Contains('replacedIntents')){foreach($item in @($old['replacedIntents'])){if($item -is [Collections.IDictionary]){$replaced+=,$item}}}
        if($unresolved -and (Get-ItlMemoryIntentHash $old.intent) -cne (Get-ItlMemoryIntentHash $intent)){
            # Only a sent attempt can have a backend effect. An unsent draft is
            # completed under its ID; its replaced intents stay private for audit.
            if($attempt){throw 'MEMORY_PENDING_CONFLICT: this pending note was already sent; reconcile it with memory_status(dataset_name, note_id) before changing it. Only an unsent draft is completed by remember with its note_id and a dataset_name, or discarded by retire_note(note_id).'}
            $replaced+=,$old.intent;if($replaced.Count -gt 4){$replaced=@($replaced[($replaced.Count-4)..($replaced.Count-1)])}
        }
        if($attempt -and ($old.intent.datasetName -cne $DatasetName -or $attempt.instanceId -cne $Binding.provider.instanceId -or $attempt.principalId -cne $Binding.identity.developerId)){throw 'MEMORY_DESTINATION_LOCKED: reconcile the original attempt before changing scope/provider; its source is preserved.'}
        $record=[ordered]@{schemaVersion=1;noteId=$NoteId;workspaceId=$Binding.identity.workspaceId;projectId=$Binding.context.projectId;cycleId=$Binding.cycleId;intent=$intent;state='pending';attempt=$attempt}
        $record['tries']=1+$(if($unresolved){[int](Get-ItlCatalogField $old 'tries' 0)}else{0})
        if($DataId){$record['targetDataId']=$DataId}
        if($replaced.Count){$record['replacedIntents']=$replaced}
        return $record
    }
    $Applicability=$pending.intent.applicability
    $intentHash=Get-ItlMemoryIntentHash $pending.intent
    # The source survives even when destination/principal/readiness is rejected.
    if($ContextHold){throw "MEMORY_CONTEXT_CHANGED: the task cycle or project changed under this session, so nothing was written. Call memory_status, then repeat remember only if the fact belongs to the new context. $kept."}
    Assert-ItlMemoryBindingCurrent $Binding
    if($Status -eq 'standing' -and $Data.Length -gt 400){throw "MEMORY_STANDING_TOO_LONG: a standing rule is at most 400 characters. Shorten the fact or save it as verified. $kept."}
    # A note is reusable knowledge, not a work log: progress, runs and proofs
    # belong to the checkpoint, OpenSpec, evidence, Git or test results.
    if($Data.Length -gt 600){throw "MEMORY_NOTE_TOO_LONG: a note is one fact of at most 600 characters: rule, why, when to apply, conditions and versions. Cite proofs by reference in evidence and keep progress in the memory_status checkpoint. $kept`: repeat remember with that note_id and the shortened data."}
    Assert-ItlMemoryConditionKeys $Binding $Applicability $kept
    $route=$null
    $exact=$null
    $area=[string](Get-ItlCatalogField $Applicability 'knowledgeArea')
    if($DataId){
        Assert-ItlMemoryPrincipal $Binding $deadline
        $exact=Resolve-ItlMemoryExactWrite $Binding $DatasetName $NoteId $DataId $area $deadline
        $dataset=$exact.dataset
        if($dataset.scopeKind -eq 'product' -and -not $area){
            $Applicability=ConvertTo-ItlCatalogCanonicalValue $Applicability
            $Applicability['knowledgeArea']=$exact.area
            $intent.applicability=$Applicability
        }
        $route=@{dataset=$dataset;reason='existing-note'}
    }else{
        $private=@(Get-ItlMemoryPrivateScopes $Binding|Where-Object label -CEQ $DatasetName)
        if($private.Count -and @($Binding.provider.datasets|Where-Object label -CEQ $DatasetName).Count -eq 0){
            Assert-ItlMemoryPrincipal $Binding $deadline
            $null=Resolve-ItlMemoryPrivateDataset $Binding $DatasetName $deadline
        }
        try{$datasets=@(Get-ItlMemoryScopes $Binding write $DatasetName ([string](Get-ItlCatalogField $Applicability 'knowledgeArea')))}
        catch{
            if($_.Exception.Message -notlike 'MEMORY_DESTINATION_REQUIRED*'){throw}
            throw "MEMORY_DESTINATION_REQUIRED: select one dataset_name: a scopeKind from memory_status destinations or an exact label. $kept`: repeat remember with that note_id and the dataset_name, or discard it with retire_note(note_id)."
        }
        $dataset=$datasets[0]
        if($dataset.scopeKind -eq 'project'){
            $route=Resolve-ItlMemoryProjectRoute $Binding $dataset $NoteId $Applicability $Status $pendingPath
            $dataset=$route.dataset
        }
    }
    if($dataset.scopeKind -eq 'product' -and (Get-ItlCatalogField $Binding.context.projectContext 'customized' $false) -and -not (Get-ItlCatalogField $Applicability 'independentOfCustomization' $false)){
        throw 'MEMORY_PROJECT_CANDIDATE: prove independence from customer customizations before a product write; the private pending source is retained.'
    }
    if($dataset.scopeKind -eq 'product' -and $Status -eq 'candidate'){throw 'MEMORY_PROJECT_CANDIDATE: keep an unverified product fact in a private task/project scope.'}
    if($Status -eq 'standing' -and $dataset.scopeKind -eq 'taskCycle'){throw "MEMORY_STANDING_SCOPE: a task note cannot be standing. Save it as verified, or choose a lasting destination. $kept."}
    if(-not $exact){Assert-ItlMemoryPrincipal $Binding $deadline}
    if($Status -eq 'standing'){
        # The level limit counts current standing names of the target dataset;
        # this note itself may already be one of them.
        $limit=(Get-ItlMemoryLevelLimits)[$dataset.scopeKind].standing;$own=Get-ItlMemoryNoteKey $NoteId
        $others=@(Get-ItlMemoryDatasetRows $Binding $dataset $deadline|Where-Object {$_.parsed -and $_.parsed.status -ceq 'standing' -and $_.parsed.key -cne $own})
        if($others.Count -ge $limit){throw "MEMORY_STANDING_LIMIT: this level already holds its $limit standing notes. Move another one to verified (remember its note_id and data_id with status=verified) or save this fact as verified. $kept."}
    }
    $key=Get-ItlMemoryRecordKey $Binding $dataset.datasetId $NoteId
    $receiptPath=Get-ItlMemoryPath receipt $key
    $existing=Read-ItlMemoryJson $receiptPath;$existingHash=Get-ItlCatalogHash $existing;$found=$null
    if($existing -and $existing.state -in @('retired','retirement-unconfirmed')){throw 'MEMORY_NOTE_RETIRED: resolve retirement status; use a new explicit ID for a new fact.'}
    if(-not $DataId -and $existing -and $existing.state -eq 'rejected'){$DataId=[string](Get-ItlCatalogField $existing 'dataId' '')}
    if($DataId){
        if($existing -and $existing.dataId -and $existing.dataId -cne $DataId){throw 'MEMORY_NOTE_ID_MISMATCH'}
        $native=if($exact){$exact.note}else{Get-ItlMemoryOriginal $Binding $dataset $DataId $deadline}
        if(-not $native -or $native.noteId -cne $NoteId){throw 'MEMORY_EXACT_SOURCE_REQUIRED: preserve pending; no new POST replaces a missing or unauthorized original.'}
        if(-not $existing){$existing=@{state='durable';dataId=$DataId}}
        $found=@{note=$native;dataId=$DataId}
    }
    $null=Update-ItlMemoryJson $pendingPath {param($old)
        if(-not $old -or $old.intent.at -cne $pending.intent.at -or $old.intent.datasetName -cne $DatasetName -or (Get-ItlMemoryIntentHash $old.intent) -cne $intentHash){throw 'MEMORY_PENDING_CONFLICT: another call changed this pending note; read it with memory_status(note_id) and repeat the intended remember once.'}
        $oldAttempt=Get-ItlCatalogField $old 'attempt'
        if($oldAttempt -and $oldAttempt.datasetId -cne $dataset.datasetId){throw 'MEMORY_DESTINATION_LOCKED: preserve the original exact-ID attempt even if its label was remapped.'}
        $old.intent=$intent
        $old['attempt']=@{instanceId=$Binding.provider.instanceId;principalId=$Binding.identity.developerId;datasetId=$dataset.datasetId}
        return $old
    }
    if($exact -and $dataset.scopeKind -eq 'product' -and -not $area){$intentHash=Get-ItlMemoryIntentHash $intent}
    $legacyRejection=$existing -and $existing.state -eq 'rejected' -and -not (Get-ItlCatalogField $existing 'httpStatus')
    if($existing -and ($legacyRejection -or $existing.state -in @('sending','unconfirmed','indexing','durable'))){
        if(-not $found){$found=if($existing.dataId){$n=Get-ItlMemoryOriginal $Binding $dataset $existing.dataId $deadline;if($n){@{note=$n;dataId=$existing.dataId}}}else{Find-ItlMemoryNativeNote $Binding $dataset $NoteId $deadline}}
        # A creation whose answer was lost may be sent again only when the
        # complete listing proves absence after the request has long ended. The
        # server also refuses a second document of the same name with 409.
        $absent=-not $found -and -not $existing.dataId -and -not $legacyRejection -and
            [IO.File]::GetLastWriteTimeUtc($receiptPath) -lt [DateTime]::UtcNow.AddMinutes(-5) -and
            (Test-ItlMemoryNoteAbsent $Binding $dataset $NoteId $deadline)
        if(-not $found -and -not $absent){return Get-ItlMemoryWriteRecovery @{state='unconfirmed';noteId=$NoteId;dataId=$existing.dataId} $dataset.label}
        if(-not $absent){
        if($found.note.noteId -cne $NoteId){throw 'MEMORY_NOTE_ID_MISMATCH'}
        if(($legacyRejection -or $existing.state -in @('sending','unconfirmed','indexing')) -and (Get-ItlMemoryIntentHash $found.note) -cne $existing.contentHash){return Get-ItlMemoryWriteRecovery @{state='unconfirmed';noteId=$NoteId;dataId=$found.dataId} $dataset.label}
        if((Get-ItlMemoryIntentHash $found.note) -ceq $intentHash){
            $receipt=[ordered]@{schemaVersion=1;state='durable';noteId=$NoteId;datasetId=$dataset.datasetId;dataId=$found.dataId;contentHash=$intentHash;status=$Status}
            $null=Update-ItlMemoryJson $receiptPath {param($old) if((Get-ItlCatalogHash $old) -cne $existingHash){throw 'MEMORY_WRITE_IN_FLIGHT'};return $receipt}
            Complete-ItlMemoryPending $Binding $NoteId $intentHash $dataset.datasetId $receipt.dataId
            if($route){$receipt['routedTo']=$dataset.label;$receipt['routeReason']=$route.reason}
            return $receipt
        }
        # A confirmed existing original is updated precisely, never superseded
        # merely by a second semantic hit with no authoritative old-ID update.
        $existing['dataId']=$found.dataId
        }
    }
    # standing is stored as verified plus a mark: a copy on the previous
    # workflow reads an ordinary verified note and ignores the extra fields.
    # title stands beside the fact: at the end it fell into the service part of
    # the text, which then matched unrelated queries.
    $note=[ordered]@{format='itl-memory-v1';noteId=$NoteId;fact=$Data;scope=@{kind=$dataset.scopeKind;id=$dataset.scopeId};date=[DateTime]::UtcNow.ToString('o');status=$(if($Status -eq 'standing'){'verified'}else{$Status});origin=@{projectId=$Binding.context.projectId;workspaceId=$Binding.identity.workspaceId;cycleId=$Binding.cycleId;source=$Source;revision=$Revision};applicability=$Applicability;evidence=$Evidence}
    if($Status -eq 'standing'){$note['standing']=$true}
    if($Title){$note.Insert(2,'title',$Title)}
    $updating=[bool]($existing -and $existing.dataId -and $found)
    if($updating){$note['updatedByOrigin']=$note.origin;$note['origin']=$found.note.origin;$note['supersedes']=$found.note.noteId}
    $text=ConvertTo-Json -InputObject $note -Depth 40 -Compress
    $receipt=[ordered]@{schemaVersion=1;state='sending';attemptId=[guid]::NewGuid().ToString('N');noteId=$NoteId;datasetId=$dataset.datasetId;dataId=$(if($existing){Get-ItlCatalogField $existing 'dataId' ''}else{''});contentHash=$intentHash;status=$Status}
    $null=Update-ItlMemoryJson $receiptPath {
        param($old)
        if((Get-ItlCatalogHash $old) -cne $existingHash){throw 'MEMORY_WRITE_IN_FLIGHT: use exact status reconciliation, not a concurrent remember.'}
        return $receipt
    }
    try{
        # Content and its derived document name travel in one request, on
        # creation and on every update.
        # The server stores the document in seconds, then indexes it for up to a
        # minute, and finishes both after the client stops waiting. Wait half of
        # the budget, then confirm the stored original instead of its index.
        $sendDeadline=[DateTime]::UtcNow.AddSeconds($BudgetSeconds/2);if($deadline -lt $sendDeadline){$sendDeadline=$deadline}
        $timedOut=[pscustomobject]@{status=0;body=$null}
        $boundary='itl_'+[guid]::NewGuid().ToString('N')
        $file="--$boundary`r`nContent-Disposition: form-data; name=`"data`"; filename=`"$(Get-ItlMemoryDocumentName $note)`"`r`nContent-Type: text/plain; charset=utf-8`r`n`r`n$text`r`n"
        if($receipt.dataId){
            $send=@{Method='PATCH';Path="/api/v1/update?data_id=$($receipt.dataId)&dataset_id=$($dataset.datasetId)&chunk_level_diff=true";Body=($file+"--$boundary--`r`n")}
        }else{
            $fields=''
            foreach($field in @(@{name='datasetId';value=$dataset.datasetId},@{name='self_improvement';value='false'},@{name='run_in_background';value='false'})){
                $fields+="--$boundary`r`nContent-Disposition: form-data; name=`"$($field.name)`"`r`n`r`n$($field.value)`r`n"
            }
            $send=@{Method='POST';Path='/api/v1/remember';Body=($file+$fields+"--$boundary--`r`n")}
        }
        try{$result=Invoke-ItlMemoryHttp $Binding.provider @send -DeadlineUtc $sendDeadline -ContentType ("multipart/form-data; boundary="+$boundary)}
        catch{if($_.Exception.Message -cnotin @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED: deadline')){throw};$result=$timedOut}
        if($result.status -in @(0,409,422) -or $result.status -ge 500){
            # 0: no answer in time. 409: a name is unique per note, so the document is this note from
            # an earlier accepted request. 422 and 5xx may come from indexing
            # after the document itself was stored (PM5 2026-12-24: 9 of 12
            # refused notes were on the server). Read the exact original.
            $receipt.state=if($result.status -eq 422){'rejected'}else{'unconfirmed'}
            try{
                $found=if($receipt.dataId){$n=Get-ItlMemoryOriginal $Binding $dataset $receipt.dataId $deadline;if($n){@{dataId=$receipt.dataId;note=$n}}}else{Find-ItlMemoryNativeNote $Binding $dataset $NoteId $deadline}
                if($found -and (Get-ItlMemoryIntentHash $found.note) -ceq $intentHash){$receipt.dataId=$found.dataId;$receipt.state='durable'}
                elseif($found -and -not $receipt.dataId){$receipt.dataId=$found.dataId;$receipt.state='unconfirmed'}
            }catch{}
        }
        elseif($result.status -ge 400 -and $result.status -lt 500 -and $result.status -ne 408){$receipt.state='rejected'}
        elseif($result.status -eq 200){
            $nativeIds=Get-ItlCatalogField $result.body 'items' @();$ids=@($nativeIds)
            if(-not $receipt.dataId -and $ids.Count -eq 1){$receipt.dataId=[string](Get-ItlCatalogField $ids[0] 'id')}
            $original=if($receipt.dataId){Get-ItlMemoryOriginal $Binding $dataset $receipt.dataId $deadline}else{$null}
            if(-not $original){$found=Find-ItlMemoryNativeNote $Binding $dataset $NoteId $deadline;if($found){$receipt.dataId=$found.dataId;$original=$found.note}}
            $receipt.state=if($original -and (Get-ItlMemoryIntentHash $original) -ceq $intentHash){'durable'}else{'unconfirmed'}
        }else{$receipt.state='unconfirmed'}
        if($result.status -notin @(0,200)){$receipt['httpStatus']=[int]$result.status}
    }catch{$receipt.state='unconfirmed'}
    $null=Update-ItlMemoryJson $receiptPath {param($old)
        if((Get-ItlCatalogField $old 'attemptId') -cne $receipt.attemptId){throw 'MEMORY_WRITE_IN_FLIGHT'}
        return $receipt
    }
    if($receipt.state -eq 'durable'){Complete-ItlMemoryPending $Binding $NoteId $intentHash $dataset.datasetId $receipt.dataId}
    $receipt['pending']=($receipt.state -ne 'durable');$receipt['searchState']='unverified'
    if($receipt.state -eq 'durable'){
        $receipt.searchState=Get-ItlMemoryNoteIndexState $Binding $dataset.datasetId $receipt.dataId $deadline
        $advice=@(Get-ItlMemoryWriteAdvice $Binding $Title $Data $Applicability $dataset.scopeKind $(if($route){$route.reason}else{''}))
        if($receipt.searchState -eq 'pending'){$advice=@('Saved, but recall cannot find it until indexing finishes. The adapter restarts interrupted indexing itself.')+$advice}
        if($advice.Count){$receipt['guidance']=$advice -join ' '}
        $receipt['operation']=if($updating){'updated'}else{'saved'}
    }else{
        $feedback=Get-ItlMemoryWriteRecovery $receipt $dataset.label
        foreach($field in $feedback.Keys){$receipt[$field]=$feedback[$field]}
    }
    $receipt['scopeKind']=$dataset.scopeKind
    if($route){$receipt['routedTo']=$dataset.label;$receipt['routeReason']=$route.reason}
    return $receipt
}

function Test-ItlMemoryNoteAbsent {
    param([object]$Binding,[object]$Dataset,[string]$NoteId,[DateTime]$DeadlineUtc)
    # True only for one complete listing in which every name carries a note key
    # and none is this one. Anything else leaves the question open.
    try{$rows=@(Get-ItlMemoryDatasetRows $Binding $Dataset $DeadlineUtc)}catch{return $false}
    if($rows.Count -ge 1000){return $false}
    $key=Get-ItlMemoryNoteKey $NoteId
    return (-not @($rows|Where-Object {-not $_.parsed -or $_.parsed.key -ceq $key}).Count)
}

function Get-ItlMemoryNoteIndexState {
    param([object]$Binding,[string]$DatasetId,[string]$DataId,[DateTime]$DeadlineUtc)
    # The server's own per-document mark of the indexing pipeline.
    $limit=[DateTime]::UtcNow.AddSeconds(5);if($DeadlineUtc -lt $limit){$limit=$DeadlineUtc}
    try{
        $answer=Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/$DatasetId/processing-status" -DeadlineUtc $limit
        if($answer.status -ne 200){return 'unverified'}
        $items=Get-ItlCatalogField $answer.body 'items' @()
        $row=@(@($items)|Where-Object {[string](Get-ItlCatalogField $_ 'id') -ceq $DataId})
        if($row.Count -ne 1){return 'unverified'}
        if([bool](Get-ItlCatalogField $row[0] 'completed' $false)){return 'indexed'}
        return 'pending'
    }catch{return 'unverified'}
}

function Get-ItlMemoryWriteAdvice {
    param([object]$Binding,[string]$Title,[string]$Data,[object]$Applicability,[string]$ScopeKind,[string]$RouteReason)
    # Advice on a saved note, never a refusal: the knowledge is kept either way.
    $lead=$Title+' '+$Data.Substring(0,[Math]::Min(120,$Data.Length))
    if($lead -match '(?i)(?:\u0434\u0435\u0444\u0435\u043a\u0442|\u043e\u0431\u0445\u043e\u0434)[^.]{0,12}\bITL\b|\bITL\s+(?:defect|workaround)\b'){
        if(-not (Get-Command Get-ItlIncidentNoteCase -ErrorAction SilentlyContinue)){. (Join-Path $PSScriptRoot 'agent-1c.incidents.ps1')}
        if(-not (Get-ItlIncidentNoteCase $Title $Applicability)){
            'This looks like an ITL defect note without an incident key, so no installed fix can hide it. Update it with the same IDs and applicability.incidentKey=<CODE>@<owner> and incidentGeneration (references/workflow-feedback.md).'
        }
        if($ScopeKind -ne 'organization'){'ITL defect workarounds belong to the organization scope.'}
    }
    if($RouteReason -eq 'area-not-applicable'){'Saved in project. Check knowledgeAreas in memory_status before a future product write. Correct this original by its IDs.'}
    elseif($RouteReason -eq 'no-area' -and @(Get-ItlMemoryScopes $Binding read|Where-Object {$_.scopeKind -eq 'product' -and @($_.permissions) -contains 'write'}).Count){
        'Saved in project without applicability.knowledgeArea. If it describes base-product behaviour, retire_note it and remember the fact under a new note_id with the matching area from memory_status.'
    }
    if(-not $Title){'No title was given: the index shows the first sentence. Pass a title that states the claim.'}
}

function Resolve-ItlMemoryProjectRoute {
    param([object]$Binding,[object]$Project,[string]$NoteId,[object]$Applicability,[string]$Status,[string]$PendingPath)
    # The agent writes shared knowledge to its project. Base-product behaviour
    # with one confirmed home goes to that product; an existing note, a sent
    # attempt or any doubt keeps the project. Registry applicability stays the
    # only owner of which product may receive the fact.
    $keep={param($reason) @{dataset=$Project;reason=$reason}}
    $pending=Read-ItlMemoryJson $PendingPath
    $attempt=if($pending -and $pending.state -ne 'durable'){Get-ItlCatalogField $pending 'attempt'}else{$null}
    if($attempt){
        $locked=@(Get-ItlMemoryScopes $Binding read|Where-Object datasetId -CEQ ([string]$attempt.datasetId))
        $receipt=Read-ItlMemoryJson (Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding $attempt.datasetId $NoteId))
        if(-not $receipt){
            throw "MEMORY_EXACT_SOURCE_REQUIRED: pending attempt without a receipt. Reconcile note_id=$NoteId by exact status on the original dataset before another write."
        }
        if($locked.Count -eq 1 -and $locked[0].scopeKind -eq 'product'){
            $writable=@(Get-ItlMemoryScopes $Binding write $locked[0].label ([string](Get-ItlCatalogField $Applicability 'knowledgeArea')))
            return @{dataset=$writable[0];reason='existing-note'}
        }
        return (& $keep 'existing-note')
    }
    $projectReceipt=Read-ItlMemoryJson (Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding $Project.datasetId $NoteId))
    $receiptedProducts=@()
    $area=[string](Get-ItlCatalogField $Applicability 'knowledgeArea' '')
    # A previous route may already have a receipt even after the caller
    # omitted the area on a retry. Never create its project twin.
    foreach($product in @(Get-ItlMemoryScopes $Binding read | Where-Object scopeKind -EQ product)){
        $receipt=Read-ItlMemoryJson (Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding $product.datasetId $NoteId))
        if(-not $receipt -or $receipt.state -eq 'retired'){continue}
        if($receipt.state -eq 'rejected' -and -not (Get-ItlCatalogField $receipt 'dataId')){continue}
        $receiptedProducts+=,@{product=$product;state=$receipt.state}
    }
    if($receiptedProducts.Count){
        if(-not $projectReceipt -and $receiptedProducts.Count -eq 1 -and $receiptedProducts[0].state -eq 'durable' -and $area){
            $target=@(Get-ItlMemoryScopes $Binding write $receiptedProducts[0].product.label $area)
            return @{dataset=$target[0];reason='existing-note'}
        }
        throw "MEMORY_EXACT_SOURCE_REQUIRED: this ID already has a product receipt. Read memory_status(dataset_name=$($receiptedProducts[0].product.label), note_id=$NoteId), then correct with the full returned data_id and note_id on that dataset. Resolve both originals explicitly if the project also has one."
    }
    if($projectReceipt -and $projectReceipt.state -notin @('rejected')){return (& $keep 'existing-note')}
    if(-not $area){return (& $keep 'no-area')}
    if($Status -eq 'candidate'){return (& $keep 'candidate')}
    $allAreas=Get-ItlCatalogField (Get-ItlCatalogField $Binding.context 'knowledgeContext') 'knowledgeAreas' @()
    $homes=@(@($allAreas)|Where-Object {$_ -and [string](Get-ItlCatalogField $_ 'areaId' '') -ceq $area -and (Get-ItlCatalogField $_ 'status') -eq 'applicable' -and (Get-ItlCatalogField $_ 'memoryHomeProductId')}|ForEach-Object {[string](Get-ItlCatalogField $_ 'memoryHomeProductId' '')}|Select-Object -Unique)
    if($homes.Count -eq 0){return (& $keep 'area-not-applicable')}
    if($homes.Count -gt 1){return (& $keep 'ambiguous-home')}
    if((Get-ItlCatalogField $Binding.context.projectContext 'customized' $false) -and -not (Get-ItlCatalogField $Applicability 'independentOfCustomization' $false)){return (& $keep 'customization-unproven')}
    $products=@(Get-ItlMemoryScopes $Binding read|Where-Object {$_.scopeKind -eq 'product' -and $_.scopeId -ceq $homes[0] -and @($_.permissions) -contains 'write'})
    if($products.Count -ne 1){return (& $keep 'area-not-applicable')}
    try{$target=@(Get-ItlMemoryScopes $Binding write $products[0].label $area)}catch{return (& $keep 'area-not-applicable')}
    return @{dataset=$target[0];reason='product-home'}
}

function Get-ItlMemoryRecallRetryGuidance {
    return 'Coverage is unknown. Before the next related edit or check, retry recall once with the same topic and scope. If that retry also fails, continue with available sources and report the missing coverage.'
}

function Invoke-ItlMemoryRecallStage {
    param([Collections.IDictionary]$Trace,[string]$Stage,[scriptblock]$Action)
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $Trace['failureStage']=$Stage
    try{
        $result=& $Action
        $null=$Trace.Remove('failureStage')
        return $result
    }finally{$Trace.stageMs[$Stage]=$watch.ElapsedMilliseconds}
}

function Invoke-ItlMemoryRecall {
    param([object]$Binding,[string]$Query,[string[]]$Datasets=@(),[int]$TopK=8,[ValidateSet('CHUNKS','CHUNKS_LEXICAL')][string]$SearchType='CHUNKS',[Collections.IDictionary]$Trace=@{},[DateTime]$DeadlineUtc=[DateTime]::MaxValue,[object]$ReferenceProjectId)
    $Trace['stageMs']=[ordered]@{}
    if([string]::IsNullOrWhiteSpace($Query) -or $Query.Length -gt 4096){throw 'MEMORY_QUERY_INVALID'}
    Assert-ItlMemoryBindingCurrent $Binding
    $contract=Read-ItlMemoryJson (Join-Path $PSScriptRoot '../../assets/scoped-memory-policy.json')
    $qualifiedTypes=@((Get-ItlCatalogField $contract 'searchTypes' @('CHUNKS')))
    if($SearchType -ne 'CHUNKS' -and $qualifiedTypes -cnotcontains $SearchType){throw 'MEMORY_SEARCH_TYPE_UNQUALIFIED'}
    $deadline=if($DeadlineUtc -eq [DateTime]::MaxValue){[DateTime]::UtcNow.AddSeconds(20)}else{$DeadlineUtc}
    $reference=$PSBoundParameters.ContainsKey('ReferenceProjectId')
    $Trace['failureStage']='scope'
    if($reference){
        if($ReferenceProjectId -isnot [string] -or $ReferenceProjectId -cnotmatch '^[a-z0-9][a-z0-9._-]*\z' -or $Datasets.Count){
            throw 'MEMORY_ARGUMENT_INVALID: use one registry project_id without datasets.'
        }
        $selected=@(Get-ItlMemoryScopes $Binding read -ReferenceProjectId $ReferenceProjectId)
        if($selected.Count -ne 1){throw 'MEMORY_READ_SCOPE_DENIED: project_id needs one admitted project read mapping.'}
    }
    Invoke-ItlMemoryRecallStage $Trace 'principal' {Assert-ItlMemoryPrincipal $Binding $deadline}
    $discovery=Invoke-ItlMemoryRecallStage $Trace 'discovery' {
        if(-not $reference){return Sync-ItlMemorySharedPrivateDatasets $Binding $deadline -Datasets $Datasets}
        $limit=[DateTime]::UtcNow.AddSeconds(2)
        if($deadline -lt $limit){$limit=$deadline}
        $listing=Invoke-ItlMemoryHttp $Binding.provider GET '/api/v1/datasets' -DeadlineUtc $limit -Raw
        if($listing.status -eq 403){throw 'MEMORY_READ_SCOPE_DENIED: the native account cannot list the requested project dataset.'}
        if($listing.status -ne 200 -or [string]$listing.body -notmatch '^\s*\['){
            throw 'MEMORY_DATASET_UNCONFIRMED: retry the explicit project search when the native dataset list is available.'
        }
        $target=$selected[0]
        $match=@($listing.body|ConvertFrom-Json -ErrorAction Stop|ForEach-Object {$_}|Where-Object {
            (Get-ItlCatalogField $_ 'id') -ceq $target.datasetId -and
            (Get-ItlCatalogField $_ 'ownerId') -ceq $target.ownerId -and
            (Get-ItlCatalogField $_ 'name') -ceq $target.label
        })
        if($match.Count -ne 1){throw 'MEMORY_READ_SCOPE_DENIED: the native project dataset ID, owner and label must match the admitted mapping.'}
        return @{unavailable=@();attempted=$true}
    }
    $issues=@($discovery.unavailable)
    if($issues.Count){$Trace['coverageIssues']=@($issues|ForEach-Object {@{scopeKind=$_.scopeKind;reason=$_.reason}})}
    if([DateTime]::UtcNow -ge $deadline){$Trace['failureStage']='discovery';throw 'MEMORY_DEADLINE'}
    $Trace['failureStage']='scope'
    if(-not $reference){$allowed=@(Get-ItlMemoryScopes $Binding read);$selected=@($allowed)}
    if($Datasets.Count){
        foreach($label in $Datasets){
            if(@($allowed|Where-Object label -CEQ $label).Count -eq 1){continue}
            $reason=if($discovery.notCreated -ccontains $label){'dataset does not exist under the expected owner'}
                elseif(@($issues|Where-Object {$_.label -ceq $label -and $_.reason -ne 'not_admitted'}).Count){'read access could not be verified'}
                else{'dataset is outside the admitted read set'}
            $name=[string]$label
            $name=$name.Substring(0,[Math]::Min(160,$name.Length)) -replace '[\x00-\x1f]','?'
            throw "MEMORY_READ_SCOPE_DENIED: '${name}': $reason. Correct the dataset list or omit datasets to search the admitted set."
        }
        $selected=@($allowed|Where-Object {$Datasets -ccontains $_.label})
    }
    if([DateTime]::UtcNow -ge $deadline){throw 'MEMORY_DEADLINE'}
    if(-not $selected.Count){
        return @{cards=@();coverage='unavailable';coverageIssues=$issues;continuation=("Prepare admitted dataset IDs/grants. "+(Get-ItlMemoryRecallRetryGuidance))}
    }
    $ids=@($selected|ForEach-Object {$_.datasetId}|Select-Object -Unique)
    $Trace['datasetCount']=$ids.Count
    $Trace['searchType']=$SearchType
    # Search by meaning needs the embedding service; search by words does not
    # and answers in about a second. When the first one is refused or slow, the
    # last five seconds of the same budget go to the second.
    $wordSearch=$SearchType -ceq 'CHUNKS' -and $qualifiedTypes -ccontains 'CHUNKS_LEXICAL'
    $searchDeadline=$deadline
    if($wordSearch -and $deadline.AddSeconds(-5) -gt [DateTime]::UtcNow.AddSeconds(3)){$searchDeadline=$deadline.AddSeconds(-5)}
    $fallback='';$result=$null
    try{
        $result=Invoke-ItlMemoryRecallStage $Trace 'search' {
            $response=Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/recall' @{query=$Query;dataset_ids=$ids;search_type=$SearchType;top_k=24;only_context=$false} $searchDeadline
            if([DateTime]::UtcNow -ge $deadline){throw 'MEMORY_DEADLINE'}
            return $response
        }
        if((Get-ItlCatalogField $result 'failureKind') -ceq 'embedding_access_denied'){$fallback='embedding_access_denied'}
        elseif($result.status -eq 504){$fallback='search_timeout'}
    }catch{
        if($searchDeadline -ge $deadline -or $_.Exception.Message -cnotin @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED: deadline')){throw}
        $fallback='search_timeout'
    }
    $searchCalls=0
    if($fallback -and $wordSearch -and [DateTime]::UtcNow -lt $deadline){
        $words=$null;$searchCalls=1
        try{$words=Invoke-ItlMemoryRecallStage $Trace 'words' {Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/recall' @{query=$Query;dataset_ids=$ids;search_type='CHUNKS_LEXICAL';top_k=24;only_context=$false} $deadline}}
        catch{$Trace['failureStage']='search'}
        if($words -and $words.status -eq 200){
            $result=$words;$SearchType='CHUNKS_LEXICAL'
            $Trace['searchType']=$SearchType;$Trace['searchFallback']=$fallback
        }else{$fallback=''}
    }else{$fallback=''}
    if(-not $result){$Trace['failureStage']='search';throw 'MEMORY_DEADLINE'}
    if($reference -and $result.status -in @(401,403)){$Trace['failureStage']='search';throw 'MEMORY_READ_SCOPE_DENIED: the native account refused the explicit project search.'}
    if($result.status -ne 200){
        $Trace['failureStage']='search';$Trace['httpStatus']=[int]$result.status
        $failure=@{cards=@();coverage='unavailable';coverageIssues=$issues;failureStage='search';httpStatus=$Trace.httpStatus;continuation=(Get-ItlMemoryRecallRetryGuidance)}
        if((Get-ItlCatalogField $result 'failureKind') -ceq 'embedding_access_denied'){
            $Trace['failureKind']=$failure['failureKind']='embedding_access_denied'
            $Trace['upstreamHttpStatus']=$failure['upstreamHttpStatus']=403
            $failure.continuation='The embedding service denied access (403). Check the VPN route from the Cognee host to OpenRouter. '+$failure.continuation
        }
        return $failure
    }
    # Native Cognee answers datasets without graph data by one system status
    # row instead of chunks. That is known absence, not unattributed results.
    $backendCalls=2+[int]$discovery.attempted+$searchCalls
    $chunks=@($result.body|Where-Object {$null -ne $_})
    $statusRows=@($chunks|Where-Object {([string](Get-ItlCatalogField $_ 'source')) -ceq 'system' -and -not (Get-ItlCatalogField $_ 'dataset_id')})
    if($statusRows.Count -and $statusRows.Count -eq $chunks.Count -and -not @($statusRows|Where-Object {([string](Get-ItlCatalogField $_ 'status')) -cne 'memory_warming_up'}).Count){
        $empty=[ordered]@{cards=@();coverage=$(if($issues.Count){'partial'}else{'empty'});backendStatus='memory_warming_up';sourceLookups=0;backendCalls=$backendCalls;continuation='The searched datasets have no indexed notes yet. Check a just-saved note with exact memory_status.';context=@{projectId=$Binding.context.projectId;catalogRevision=$Binding.context.catalogRevision;cycleId=$Binding.cycleId}}
        if($issues.Count){$empty['coverageIssues']=$issues}
        return $empty
    }
    # Interleaving keeps small groups visible; the calibrated threshold keeps a
    # group's best but unrelated note out of the answer.
    $relevance=Select-ItlMemoryRelevantChunks $chunks $Query $SearchType ([string](Get-ItlCatalogField $Binding.provider 'profile' ''))
    $chunks=@($relevance.chunks)
    $Trace['failureStage']='originals'
    $originalWatch=[Diagnostics.Stopwatch]::StartNew()
    try{
        $output=Get-ItlMemoryRecallCards $Binding $selected $chunks $TopK $deadline $backendCalls $issues $Trace -ReferenceProjectId $ReferenceProjectId -RankByDistance:($relevance.rankByDistance)
        if($fallback){
            $output['searchFallback']=@{reason=$fallback;searchType='CHUNKS_LEXICAL'}
            if($output.coverage -ne 'partial'){$output['coverage']='partial'}
            $output['continuation']='Search by meaning was unavailable, so these cards match words only. No card is not proof of absence: search again with an exact object, error code or tool name.'
        }
        if($relevance.dropped){
            $output['belowThreshold']=$relevance.dropped
            if(-not @($output.cards).Count -and $output.coverage -eq 'bounded'){$output['continuation']='No note passed the relevance threshold. This is not proof of absence; search again only with more specific terms or for another topic.'}
        }
        $null=$Trace.Remove('failureStage')
        return $output
    }finally{$Trace.stageMs['originals']=$originalWatch.ElapsedMilliseconds}
}

function Get-ItlMemoryQueryTerms {
    param([string]$Query)
    # Terms of three or more letters/digits, case- and yo-insensitive.
    $stop=@('the','and','for','with','from','that','this','are','not')
    $normal=$Query.ToLowerInvariant().Replace([string][char]0x0451,[string][char]0x0435)
    return @([regex]::Matches($normal,'[\p{L}\p{N}_.-]{3,}')|ForEach-Object {$_.Value.Trim('.','-')}|Where-Object {$_.Length -ge 3 -and $stop -cnotcontains $_}|Select-Object -Unique)
}

function Get-ItlMemoryTermStem {
    param([string]$Term)
    # Russian words differ by ending; identifiers and Latin terms stay exact.
    if($Term -cmatch '^[\u0430-\u044f]{6,}$'){return $Term.Substring(0,[Math]::Max(5,$Term.Length-3))}
    return $Term
}

function Select-ItlMemoryRelevantChunks {
    param([object[]]$Chunks,[string]$Query,[string]$SearchType,[string]$Profile='')
    # Thresholds are calibrated per search type in the policy. CHUNKS carries a
    # native cosine distance that depends on the embedding model, so its rule
    # belongs to the qualified profile; CHUNKS_LEXICAL has no usable score, so
    # the share of query terms present in the chunk is used for every profile.
    # Without a rule, or for a chunk without a score, nothing is dropped.
    # Kept chunks carry the rank used for ordering. A chunk that holds only the
    # service part of a note (evidence, IDs) ranks behind an equally close fact:
    # on PM5 (2026-12-25) such chunks put unrelated notes first.
    $contract=Read-ItlMemoryJson (Join-Path $PSScriptRoot '../../assets/scoped-memory-policy.json')
    $profiles=Get-ItlCatalogField $contract 'additionalQualifiedProfiles' @()
    $profileEntry=@(@($profiles)|Where-Object {$Profile -and [string](Get-ItlCatalogField $_ 'profile' '') -ceq $Profile})
    $rule=if($profileEntry.Count -eq 1){Get-ItlCatalogField (Get-ItlCatalogField $profileEntry[0] 'recallRelevance') $SearchType}else{$null}
    if(-not $rule){$rule=Get-ItlCatalogField (Get-ItlCatalogField $contract 'recallRelevance') $SearchType}
    if(-not $rule -or -not @($Chunks).Count){return @{chunks=@($Chunks);dropped=0;rankByDistance=$false}}
    $kept=@();$measure=[string](Get-ItlCatalogField $rule 'measure' '')
    if($measure -ceq 'distance'){
        $max=[double](Get-ItlCatalogField $rule 'max' 2);$penalty=[double](Get-ItlCatalogField $rule 'servicePartPenalty' 0)
        foreach($chunk in $Chunks){
            $score=Get-ItlCatalogField $chunk 'score' $null
            if($null -eq $score -or ([string](Get-ItlCatalogField $chunk 'source')) -ceq 'system' -or [double]$score -le $max){
                $text=[string](Get-ItlCatalogField $chunk 'text' '')
                $rank=if($null -eq $score){$null}elseif($text -and -not $text.Contains('"fact":')){[double]$score+$penalty}else{[double]$score}
                $kept+=,@{dataset_id=(Get-ItlCatalogField $chunk 'dataset_id');metadata=(Get-ItlCatalogField $chunk 'metadata');score=$rank}
            }
        }
    }elseif($measure -ceq 'termShare'){
        $min=[double](Get-ItlCatalogField $rule 'min' 0);$terms=@(Get-ItlMemoryQueryTerms $Query)
        # An exact incident code is more discriminating than the common
        # title prefix ("ITL", "defect", "workaround"). Keep native status rows.
        $codes=@([regex]::Matches($Query,'(?<![\p{L}\d_])[A-Z][A-Z0-9]+(?:_[A-Z0-9]+)+(?![\p{L}\d_])') | ForEach-Object Value | Select-Object -Unique)
        foreach($chunk in $Chunks){
            $text=([string](Get-ItlCatalogField $chunk 'text' '')).ToLowerInvariant().Replace([string][char]0x0451,[string][char]0x0435)
            if($codes.Count -eq 1 -and (Get-ItlCatalogField $chunk 'source') -cne 'system'){
                if($text -match ('(?<![\p{L}\d_])'+[regex]::Escape($codes[0])+'(?![\p{L}\d_])')){$kept+=,$chunk}
                continue
            }
            $hits=@($terms|Where-Object {$text.Contains((Get-ItlMemoryTermStem $_))}).Count
            if(-not $terms.Count -or ([string](Get-ItlCatalogField $chunk 'source')) -ceq 'system'){$kept+=,$chunk}
            elseif($hits/$terms.Count -ge $min){$kept+=,@{dataset_id=(Get-ItlCatalogField $chunk 'dataset_id');metadata=(Get-ItlCatalogField $chunk 'metadata');score=(1-$hits/$terms.Count)}}
        }
    }else{$kept=@($Chunks)}
    return @{chunks=$kept;dropped=(@($Chunks).Count-$kept.Count);rankByDistance=($measure -cin @('distance','termShare'))}
}

function Get-ItlMemoryRecallCards {
    param([object]$Binding,[object[]]$Selected,[object[]]$Chunks,[int]$TopK,[DateTime]$Deadline,[int]$BackendCalls,[object[]]$Issues,[Collections.IDictionary]$Trace,[string]$ReferenceProjectId='',[switch]$RankByDistance)
    $cards=@();$seen=@{};$lookups=0;$bytes=0;$partial=$issues.Count -gt 0;$budgetLimited=$false
    $readIssues=[ordered]@{}
    $incidentContext = $null
    # partial means incomplete coverage; reaching top_k, the candidate cap or
    # the token cap is a separate truncation of a complete search.
    $truncated=$false
    if(-not (Test-Path -LiteralPath 'Function:\Measure-ItlMemoryTokens')){. (Join-Path $PSScriptRoot 'agent-1c.memory-tokens.ps1')}
    # D8 bounds tokens, not UTF-8 bytes. The native transport already bounds
    # raw originals; an exact named counter admits compact non-ASCII facts.
    # Cognee returns per-dataset groups, not a globally ranked top_k union.
    # Ranked chunks are comparable between groups, so the closest originals come
    # first whatever their dataset; an equal place per group put a small level's
    # unrelated best note before the answer. Equal or missing ranks interleave
    # the groups, so a large one cannot starve the others. A second fragment of
    # the same original only improves its rank, never takes another slot.
    $groups=@();$candidates=@();$attributed=0
    foreach($scope in $selected){
        $group=@()
        foreach($chunk in $chunks){
            if((Get-ItlCatalogField $chunk 'dataset_id') -cne $scope.datasetId){continue}
            $attributed++
            $id=[string](Get-ItlCatalogField (Get-ItlCatalogField $chunk 'metadata') 'data_id')
            if($id -cnotmatch '^[a-fA-F0-9-]{36}$'){$partial=$true;continue}
            $key=$scope.datasetId+':'+$id
            $score=Get-ItlCatalogField $chunk 'score'
            if($seen.ContainsKey($key)){
                if($null -ne $score -and $null -ne $seen[$key].score -and [double]$score -lt [double]$seen[$key].score){$seen[$key].score=$score}
                continue
            }
            $seen[$key]=@{dataset=$scope;id=$id;pending=$null;score=$score;place=$group.Count;order=$groups.Count}
            $group+=,$seen[$key]
        }
        if($group.Count){$groups+=,@($group)}
    }
    if($RankByDistance -and -not @($seen.Values|Where-Object {$null -eq $_.score}).Count){
        $candidates=@($seen.Values|Sort-Object @{Expression={[double]$_.score}},@{Expression={$_.place}},@{Expression={$_.order}}|Select-Object -First 24)
    }else{
        for($rank=0;$rank -lt 24 -and $candidates.Count -lt 24;$rank++){
            $round=@(foreach($group in $groups){if($rank -lt $group.Count){$group[$rank]}})
            if(-not $round.Count){break}
            foreach($item in $round){
                $candidates+=,$item
                if($candidates.Count -eq 24){break}
            }
        }
    }
    # A chunk outside every admitted group is unattributed coverage; more
    # attributed chunks than the candidate cap is only truncation.
    if($chunks.Count -gt $attributed){$partial=$true}
    if($seen.Count -gt $candidates.Count){$truncated=$true}
    $queue=$candidates
    $started=0
    try{
    for($position=0;$position -lt $queue.Count;$position++){
        if([DateTime]::UtcNow -ge $deadline){$partial=$true;$budgetLimited=$true;break}
        while($started -lt $queue.Count -and $started -le $position+1 -and [DateTime]::UtcNow -lt $deadline){
            $item=$queue[$started];$started++;$lookups++
            try{$item.pending=Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/$($item.dataset.datasetId)/data/$($item.id)/raw" -DeadlineUtc $deadline -Raw -Defer}
            catch{$partial=$true}
        }
        $item=$queue[$position];$dataset=@($item.dataset);$id=$item.id
        $note=$null
        if($item.pending){
            try{$note=Get-ItlMemoryOriginal $Binding $item.dataset $id $deadline -Response $item.pending}
            catch { $note=$null }
            finally{$item.pending=$null}
        }
        if([DateTime]::UtcNow -ge $deadline){$partial=$true;$budgetLimited=$true;break}
        $reason=if($note){Get-ItlMemoryNoteExclusionReason $Binding $note $ReferenceProjectId}else{'original_unavailable'}
        if($reason){
            $partial=$true
            $readIssues[$reason]=1+[int]$readIssues[$reason]
            continue
        }
        if ($dataset[0].scopeKind -eq 'organization') {
            if ($null -eq $incidentContext) { $incidentContext = Get-ItlMemoryIncidentContext -Root ([string](Get-ItlCatalogField $Binding 'projectRoot' '')) }
            if (Get-ItlMemoryFixedIncident $incidentContext (Get-ItlMemoryNoteTitle $note) $note.applicability) { continue }
        }
        $card=[ordered]@{noteId=$note.noteId;fact=$note.fact;status=$note.status;source=@{dataset=$dataset[0].label;dataId=$id};evidence=$note.evidence;applicability=$note.applicability}
        if($ReferenceProjectId){$card.source.projectId=$dataset[0].scopeId;$card.source.referenceOnly=$true}
        elseif(Get-ItlCatalogField $note 'standing' $false){$card['standing']=$true}
        $next=@($cards)+@($card)
        $serialized=ConvertTo-Json -InputObject $next -Depth 30 -Compress
        $size=[Text.Encoding]::UTF8.GetByteCount($serialized)
        try{
            $candidateTokens=Measure-ItlMemoryTokens $serialized
            $exceeded=if($candidateTokens.measurement -eq 'measured-encode-ordinary'){
                $candidateTokens.cl100k_base -gt 1600 -or $candidateTokens.o200k_base -gt 1600
            }else{$size -gt 1600} # retain the labelled conservative fallback
        }catch{$partial=$true;break}
        if([DateTime]::UtcNow -ge $deadline){$partial=$true;$budgetLimited=$true;break}
        if($exceeded){$truncated=$true;continue}
        $cards=$next;$bytes=$size
        if($cards.Count -ge [Math]::Min(8,[Math]::Max(1,$TopK))){$truncated=$truncated -or $position -lt $queue.Count-1;break}
    }
    }finally{foreach($item in $queue){if($item.pending){Close-ItlMemoryHttp $item.pending}}}
    $output=[ordered]@{cards=@($cards);coverage=$(if($partial){'partial'}else{'bounded'});rawCandidateCap=24;sourceLookups=$lookups;backendCalls=($backendCalls+$lookups);utf8Bytes=$bytes;tokenCounts=@{};context=@{projectId=$Binding.context.projectId;catalogRevision=$Binding.context.catalogRevision;cycleId=$Binding.cycleId}}
    if($truncated){$output['truncated']=$true}
    $readCoverage=@(foreach($reason in $readIssues.Keys){@{reason=$reason;count=$readIssues[$reason]}})
    if($budgetLimited){$readCoverage+=@{reason='operation_deadline'}}
    if($readCoverage.Count){
        $issues+=$readCoverage
        $Trace['coverageIssues']=@($Trace['coverageIssues']|Where-Object {$_})+$readCoverage
    }
    if($issues.Count){$output['coverageIssues']=$issues}
    # Bound the final serialized response, including provenance and metrics,
    # with the same actual token limit. Bytes remain a separate metric.
    while($true){
        try{
            $output.tokenCounts=Measure-ItlMemoryTokens (ConvertTo-Json -InputObject @($output.cards) -Depth 30 -Compress)
            # Only the decimal byte count changes: converge its serialized size
            # before measuring so the returned object is the measured object.
            do{
                $payload=ConvertTo-Json -InputObject $output -Depth 30 -Compress
                $size=[Text.Encoding]::UTF8.GetByteCount($payload)
                $stable=($output.utf8Bytes -eq $size);$output.utf8Bytes=$size
            }while(-not $stable)
            $responseTokens=Measure-ItlMemoryTokens $payload
            $exceeded=if($responseTokens.measurement -eq 'measured-encode-ordinary'){
                $responseTokens.cl100k_base -gt 1600 -or $responseTokens.o200k_base -gt 1600
            }else{$size -gt 1600}
        }catch{$output.cards=@();$output.coverage='partial';$output.tokenCounts=@{measurement='unavailable';continuation='repair the packaged tokenizer; no unmeasured cards returned'};break}
        if(-not @($output.cards).Count -or -not $exceeded){break}
        $output.cards=@($output.cards|Select-Object -SkipLast 1);$output['truncated']=$true
    }
    $output.utf8Bytes=[Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $output -Depth 30 -Compress))
    return $output
}

function Get-ItlMemorySimilarNotes {
    param([object]$Binding,[string]$DataId,[string]$Title,[string]$Data)
    # After a new note: stored notes close enough to state the same fact. An
    # unavailable search changes nothing about the save.
    $contract=Read-ItlMemoryJson (Join-Path $PSScriptRoot '../../assets/scoped-memory-policy.json')
    $profiles=Get-ItlCatalogField $contract 'additionalQualifiedProfiles' @()
    $entry=@(@($profiles)|Where-Object {[string](Get-ItlCatalogField $_ 'profile' '') -ceq [string](Get-ItlCatalogField $Binding.provider 'profile' '')})
    $rule=if($entry.Count -eq 1){Get-ItlCatalogField (Get-ItlCatalogField $entry[0] 'recallRelevance') 'CHUNKS'}else{$null}
    $max=Get-ItlCatalogField $rule 'sameFactMax'
    if($null -eq $max){return @()}
    $deadline=[DateTime]::UtcNow.AddSeconds(8);$found=@()
    try{
        $scopes=@(Get-ItlMemoryScopes $Binding read)
        $text=(@($Title,$Data)|Where-Object {$_}) -join '. '
        $answer=Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/recall' @{query=$text.Substring(0,[Math]::Min(400,$text.Length));dataset_ids=@($scopes|ForEach-Object {$_.datasetId});search_type='CHUNKS';top_k=6;only_context=$false} $deadline
        if($answer.status -ne 200){return @()}
        $seen=@{$DataId=$true}
        foreach($hit in @(@($answer.body)|Where-Object {$null -ne (Get-ItlCatalogField $_ 'score') -and [double](Get-ItlCatalogField $_ 'score') -le [double]$max}|Sort-Object {[double](Get-ItlCatalogField $_ 'score')})){
            $id=[string](Get-ItlCatalogField (Get-ItlCatalogField $hit 'metadata') 'data_id')
            if(-not $id -or $seen.ContainsKey($id)){continue}
            $seen[$id]=$true
            $scope=@($scopes|Where-Object datasetId -CEQ ([string](Get-ItlCatalogField $hit 'dataset_id')))
            if($scope.Count -ne 1){continue}
            $note=Get-ItlMemoryOriginal $Binding $scope[0] $id $deadline
            if(-not $note -or (Get-ItlMemoryNoteExclusionReason $Binding $note)){continue}
            $found+=,[ordered]@{title=(Get-ItlMemoryNoteTitle $note);dataset=$scope[0].label;noteId=$note.noteId;dataId=$id}
            if($found.Count -ge 2){break}
        }
    }catch{}
    return $found
}

function Get-ItlMemoryDueDraft {
    param([object]$Binding)
    # The oldest checked draft of this copy that is ready for another attempt:
    # it was already sent, or the server was unreachable before sending. Drafts
    # refused for their content or context wait for the agent. The pause grows
    # from five minutes to two hours; every attempt rewrites the file, so all
    # sessions of the copy share it.
    $directory=Split-Path -Parent (Get-ItlMemoryPendingPath $Binding 'any')
    if(-not (Test-Path -LiteralPath $directory -PathType Container)){return $null}
    foreach($file in @(Get-ChildItem -LiteralPath $directory -File -Filter '*.json'|Sort-Object LastWriteTimeUtc|Select-Object -First 64)){
        $record=try{Read-ItlMemoryJson $file.FullName}catch{$null}
        if(-not $record -or $record.state -cne 'pending' -or $record.projectId -cne $Binding.context.projectId){continue}
        $attempt=Get-ItlCatalogField $record 'attempt'
        if(-not $attempt -and -not (Get-ItlCatalogField $record 'resend' $false)){continue}
        if($attempt -and ($attempt.instanceId -cne $Binding.provider.instanceId -or $attempt.principalId -cne $Binding.identity.developerId)){continue}
        if([string]$record.intent.datasetName -like 'itl_task_*' -and $record.cycleId -cne $Binding.cycleId){continue}
        $pause=[Math]::Min(120,5*[Math]::Pow(2,[Math]::Min(6,[Math]::Max(0,[int](Get-ItlCatalogField $record 'tries' 1)-1))))
        if($file.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddMinutes(-$pause)){continue}
        return $record
    }
    return $null
}

function Resume-ItlMemoryIndexing {
    param([object]$Binding)
    # A failed indexing run leaves stored notes that no search returns until
    # the next run. The native continuation processes only unfinished documents.
    $scopes=@(Get-ItlMemoryScopes $Binding read|Where-Object {@($_.permissions) -contains 'write'})
    if(-not $scopes.Count){return 0}
    $limit=[DateTime]::UtcNow.AddSeconds(10)
    $query=@($scopes|ForEach-Object {'dataset='+$_.datasetId}) -join '&'
    $answer=Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/status?$query&pipeline=cognify_pipeline" -DeadlineUtc $limit
    if($answer.status -ne 200){return 0}
    $resumed=0
    foreach($scope in $scopes){
        if([string](Get-ItlCatalogField $answer.body $scope.datasetId '') -cne 'DATASET_PROCESSING_ERRORED'){continue}
        $started=Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/cognify' @{datasetIds=@($scope.datasetId);runInBackground=$true} $limit
        if($started.status -eq 200){$resumed++}
    }
    return $resumed
}

function Invoke-ItlMemoryMaintenance {
    param([object]$Binding,[Collections.IDictionary]$State)
    # One bounded step after an answered call: send one due draft, else once in
    # 30 minutes continue interrupted indexing. No process or schedule of its
    # own; a failure leaves the draft for the next step.
    try{
        Assert-ItlMemoryBindingCurrent $Binding
        $record=Get-ItlMemoryDueDraft $Binding
        if($record){
            $intent=$record.intent
            $call=@{Binding=$Binding;Data=[string]$intent.data;DatasetName=[string]$intent.datasetName;NoteId=[string]$record.noteId
                Applicability=(Get-ItlCatalogField $intent 'applicability' @{});Evidence=@((Get-ItlCatalogField $intent 'evidence' @()));Status=[string]$intent.status
                Source=[string](Get-ItlCatalogField $intent 'source' '');Revision=[string](Get-ItlCatalogField $intent 'revision' '')
                DataId=[string](Get-ItlCatalogField $record 'targetDataId' '');Title=[string](Get-ItlCatalogField $intent 'title' '');BudgetSeconds=20}
            $outcome=[ordered]@{noteId=$call.NoteId;title=(Get-ItlMemoryNoteTitle $intent);state=''}
            try{
                $saved=Invoke-ItlMemoryRemember @call
                $outcome.state=[string]$saved.state
                if($saved.state -ceq 'durable'){$outcome['dataId']=[string]$saved.dataId;$outcome['datasetName']=[string](Get-ItlCatalogField $saved 'routedTo' $call.DatasetName)}
            }catch{$outcome.state=([string]$_.Exception.Message -split ':')[0]}
            return $outcome
        }
        $checked=Get-ItlCatalogField $State 'indexingCheckedAt'
        if(-not $checked -or $checked -lt [DateTime]::UtcNow.AddMinutes(-30)){
            $State['indexingCheckedAt']=[DateTime]::UtcNow
            $null=Resume-ItlMemoryIndexing $Binding
        }
    }catch{}
    return $null
}

function Set-ItlMemoryDestinationReadStates {
    param([object]$Binding,[object[]]$Destinations,[object[]]$ReadScopes,[string[]]$NotCreated=@())
    foreach($destination in $Destinations){
        $label=Resolve-ItlMemoryDatasetName $Binding $destination.scopeKind
        $destination['readState']=if(@($ReadScopes|Where-Object label -CEQ $label).Count -eq 1){'admitted'}
            elseif($NotCreated -ccontains $label){'not_created'}
            else{'unknown'}
    }
}

function Get-ItlMemoryLocalContext {
    param([object]$Binding,[string]$NoteId='',[switch]$History,[switch]$UnsettledReceipts)
    $directory=Join-Path (Join-Path (Get-ItlMemoryHome) 'pending') $Binding.identity.workspaceId
    $pending=@();$earlier=@();$cycle=Read-ItlMemoryBranchState $Binding.cycleStatePath
    $currentCycle=[string](Get-ItlCatalogField (Get-ItlCatalogField $cycle 'memoryCycle') 'current' '')
    $applied=Read-ItlMemoryAppliedContext $Binding.appliedPath
    $project=if($applied){[string]$applied.context.projectId}else{[string]$Binding.context.projectId}
    if(Test-Path -LiteralPath $directory -PathType Container){
        $files=if($NoteId){Get-Item -LiteralPath (Join-Path $directory ((Get-ItlCatalogHash $NoteId)+'.json')) -ErrorAction SilentlyContinue}else{Get-ChildItem -LiteralPath $directory -File -Filter '*.json'|Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 24}
        foreach($file in @($files)){
            $record=Read-ItlMemoryJson $file.FullName
            if(-not $record){continue}
            if($record.state -eq 'durable' -or $record.projectId -cne $project -or ($NoteId -and $record.noteId -cne $NoteId)){continue}
            # PM5 2026-11-27: two sent drafts stayed pending for days after
            # retire_note had retired their notes, because the retirement only
            # discarded unsent drafts. A retirement receipt written after the
            # draft settles it; that retirement also rewrote the draft file, so
            # the draft's own time is the one in its intent.
            $attempt=Get-ItlCatalogField $record 'attempt'
            if($attempt){
                $retirement=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding ([string](Get-ItlCatalogField $attempt 'datasetId' '')) ([string]$record.noteId))
                $retired=Read-ItlMemoryJson $retirement
                if($retired -and $retired.state -ceq 'retired' -and $retired.noteId -ceq $record.noteId -and
                    (Get-Item -LiteralPath $retirement).LastWriteTimeUtc -ge (ConvertTo-ItlMemoryUtc (Get-ItlCatalogField $record.intent 'at' '')) -and
                    (Remove-ItlMemoryUnsentDraft $Binding ([string]$record.noteId) -Retired -RetiredDataset $retired.datasetId -RetiredDataId $retired.dataId)){continue}
            }
            $label=[string]$record.intent.datasetName
            if($attempt){
                $actual=@($Binding.provider.datasets|Where-Object datasetId -CEQ $attempt.datasetId)
                if($actual.Count -eq 1){$label=$actual[0].label}
            }
            $task=@($Binding.provider.datasets|Where-Object {$_.label -ceq $label -and $_.scopeKind -eq 'taskCycle'}).Count -gt 0 -or $label -like 'itl_task_*'
            if($task -and $record.cycleId -cne $currentCycle -and -not ($History -and $NoteId)){
                # Its dataset closed with the cycle, so only the agent can decide
                # whether the unsaved fact still matters.
                if($earlier.Count -lt 4 -and (ConvertTo-ItlMemoryUtc (Get-ItlCatalogField $record.intent 'at' '')) -gt [DateTime]::UtcNow.AddDays(-30)){$earlier+=,[ordered]@{noteId=$record.noteId;title=(Get-ItlMemoryNoteTitle $record.intent)}}
                continue
            }
            $row=[ordered]@{noteId=$record.noteId;state=$record.state;datasetName=$label;status=[string](Get-ItlCatalogField $record.intent 'status' '');sent=[bool](Get-ItlCatalogField $record 'attempt');fact=$(if($NoteId){$record.intent.data}else{([string]$record.intent.data).Substring(0,[Math]::Min(180,([string]$record.intent.data).Length))});sourcePreserved=$true}
            $row['resends']=[bool]($attempt -or (Get-ItlCatalogField $record 'resend' $false))
            if(Get-ItlCatalogField $record 'targetDataId'){$row['dataId']=$record.targetDataId}
            if($NoteId){foreach($field in @('applicability','evidence','source','revision')){$row[$field]=Get-ItlCatalogField $record.intent $field}}
            $pending+=,$row
            if($pending.Count -ge 8){break}
        }
    }
    $preservedSource=$null
    if($NoteId){
        $sourcePath=Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $Binding.identity.workspaceId) ((Get-ItlCatalogHash $NoteId)+'.json')
        $source=Read-ItlMemoryJson $sourcePath
        if($source -and $source.projectId -ceq $project -and ($source.intent.datasetName -notlike 'itl_task_*' -or $source.cycleId -ceq $currentCycle -or $History)){
            $preservedSource=@{noteId=$source.noteId;intent=$source.intent;backendCurrentness='unverified-local-source';history=($source.cycleId -cne $currentCycle)}
        }
    }
    $continuation=Read-ItlMemoryJson (Get-ItlMemoryPath continuation $Binding.identity.workspaceId)
    if($continuation -and ((Get-ItlCatalogField $continuation 'projectId') -cne $project -or (Get-ItlCatalogField $continuation 'cycleId') -cne $currentCycle)){$continuation=$null}
    # Offered write choices: project (routing base-product areas to their home),
    # organization, workplace, host and task. The local-project workspace stays
    # readable and an explicit label is still accepted, but it is not offered.
    # A row names the scope kind that dataset_name accepts; the copy-specific
    # label and IDs stay with the server.
    $destinations=@(Get-ItlMemoryPrivateScopes $Binding|Where-Object {
        $privateLabel=$_.label;$mapped=@($Binding.provider.datasets|Where-Object label -CEQ $privateLabel)
        $_.scopeKind -ne 'workspace' -and (-not $mapped.Count -or ($mapped.Count -eq 1 -and $mapped[0].admitted -and @($mapped[0].permissions) -ccontains 'write'))
    }|ForEach-Object {[ordered]@{scopeKind=$_.scopeKind}})
    $writableProducts=@(Get-ItlMemoryScopes $Binding read|Where-Object {$_.scopeKind -eq 'product' -and @($_.permissions) -contains 'write'}|ForEach-Object {[string]$_.scopeId})
    $allAreas=Get-ItlCatalogField (Get-ItlCatalogField $Binding.context 'knowledgeContext') 'knowledgeAreas' @()
    $routedAreas=@(@($allAreas)|Where-Object {$_ -and (Get-ItlCatalogField $_ 'status') -eq 'applicable' -and $writableProducts -ccontains [string](Get-ItlCatalogField $_ 'memoryHomeProductId' '')}|ForEach-Object {[string](Get-ItlCatalogField $_ 'areaId' '')}|Select-Object -Unique)
    foreach($shared in @(Get-ItlMemoryScopes $Binding read|Where-Object {$_.scopeKind -notin @('taskCycle','workspace','workplace','host','product') -and @($_.permissions) -contains 'write'})){
        $row=[ordered]@{scopeKind=$shared.scopeKind}
        if($shared.scopeKind -eq 'project' -and $routedAreas.Count){$row['knowledgeAreas']=$routedAreas}
        $destinations+=$row
    }
    $bindingState='current';$readScopes=@()
    try{Assert-ItlMemoryBindingCurrent $Binding}catch{$bindingState='stale-or-disabled';$destinations=@()}
    if($bindingState -eq 'current'){
        $readScopes=@(Get-ItlMemoryScopes $Binding read)
        Set-ItlMemoryDestinationReadStates $Binding $destinations $readScopes
    }
    $receipts=@();$candidates=@();$settled=$false;$receiptRoot=Join-Path (Get-ItlMemoryHome) 'receipt'
    if($bindingState -eq 'current' -and (Test-Path -LiteralPath $receiptRoot -PathType Container)){
        $readIds=@($readScopes|ForEach-Object {$_.datasetId})
        foreach($file in @(Get-ChildItem -LiteralPath $receiptRoot -File -Filter '*.json'|Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 24)){
            $record=Read-ItlMemoryJson $file.FullName
            if(-not $record -or $readIds -cnotcontains $record.datasetId -or ($NoteId -and $record.noteId -cne $NoteId)){continue}
            $expected=Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding $record.datasetId $record.noteId)
            if($expected -ine $file.FullName){continue}
            # recall never returns candidates, so this owner is the only place
            # a writer finds them again. Older receipts derive status from the
            # exact private source of the same note.
            $noteStatus=[string](Get-ItlCatalogField $record 'status' '');$source=$null
            if(-not $noteStatus -or $noteStatus -ceq 'candidate'){
                $source=Read-ItlMemoryJson (Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $Binding.identity.workspaceId) ((Get-ItlCatalogHash $record.noteId)+'.json'))
                if($source -and $source.noteId -cne $record.noteId){$source=$null}
                if(-not $noteStatus -and $source){$noteStatus=[string](Get-ItlCatalogField $source.intent 'status' '')}
            }
            # Session start lists only writes still to reconcile; a confirmed
            # one needs no action and local_only=true lists it.
            if($UnsettledReceipts -and $record.state -eq 'durable'){$settled=$true}
            elseif($receipts.Count -lt 4){$receipts+=@{noteId=$record.noteId;datasetId=$record.datasetId;dataId=(Get-ItlCatalogField $record 'dataId' '');state=$record.state;status=$(if($noteStatus){$noteStatus}else{'unknown'});searchState=(Get-ItlCatalogField $record 'searchState' 'unverified');currentness='local receipt only'}}
            if($noteStatus -ceq 'candidate' -and $record.state -eq 'durable' -and $candidates.Count -lt 4){
                $fact=if($source){[string]$source.intent.data}else{''}
                if($fact.Length -gt 400){$fact=$fact.Substring(0,400)+'...'}
                $candidates+=@{noteId=$record.noteId;dataId=(Get-ItlCatalogField $record 'dataId' '');dataset=@($readScopes|Where-Object datasetId -CEQ $record.datasetId)[0].label;fact=$fact}
            }
            if($receipts.Count -ge 4 -and $candidates.Count -ge 4){break}
        }
    }
    $output=[ordered]@{pending=$pending;receipts=$receipts;candidates=$candidates;preservedSource=$preservedSource;continuation=$continuation;coverage='bounded-local; old task pending is history, not current';destinations=$destinations;currentCycleId=$currentCycle;bindingState=$bindingState}
    if($settled){$output['confirmedReceipts']='local_only=true lists them'}
    if($pending.Count){$output['pendingAction']='resends=true: the adapter sends this draft itself, do nothing. resends=false: complete it now with remember (same note_id, and data_id when listed) or discard it with retire_note(note_id).'}
    if($earlier.Count){
        $output['earlierCyclePending']=$earlier
        $output['earlierCycleAction']='Never saved before the task changed. Read one with memory_status(note_id, history=true, local_only=true) and remember a still useful fact as a new project note.'
    }
    if(@($destinations|Where-Object {$_.Contains('knowledgeAreas')}).Count){
        $output.writeGuidance='Write shared knowledge to the project destination. For confirmed base-product behaviour add applicability.knowledgeArea from its knowledgeAreas: remember routes it to the product home and reports routedTo and routeReason. Without an area the note stays in the project.'
        if(Get-ItlCatalogField $Binding.context.projectContext 'customized' $false){
            $output.writeGuidance+=' From a customized project, prove the fact holds for the base product and set applicability.independentOfCustomization=true.'
        }
    }
    if($output.Contains('writeGuidance')){
        $output.writeGuidance+=' Task decisions go into the specification or decision record, not notes. Task is for cycle-only permissions and for decisions that have no such file yet; retire that note once the file holds it. Use project for enduring decisions absent from specifications, organization for cross-product tools. Correct in the returned dataset with both IDs. Reuse the full pending noteId.'
    }
    if($candidates.Count){$output.candidateAction='recall omits candidates. At user confirmation, a fresh passed check or before the final report: remember the same note_id and data_id with status=verified and evidence, or retire_note a disproved one.'}
    return $output
}

function Invoke-ItlMemoryReads {
    param([object]$Provider,[string[]]$Paths,[DateTime]$DeadlineUtc,[switch]$Raw)
    # At most two requests in flight, completed in request order. A failed or
    # late read is $null: its caller reports partial coverage.
    $pending=[object[]]::new($Paths.Count);$responses=[object[]]::new($Paths.Count);$started=0
    try{
        for($position=0;$position -lt $Paths.Count;$position++){
            while($started -lt $Paths.Count -and $started -le $position+1 -and [DateTime]::UtcNow -lt $DeadlineUtc){
                try{$pending[$started]=Invoke-ItlMemoryHttp $Provider GET $Paths[$started] -DeadlineUtc $DeadlineUtc -Raw:$Raw -Defer}catch{}
                $started++
            }
            if($pending[$position]){
                try{$responses[$position]=Complete-ItlMemoryHttp $pending[$position]}catch{}
                $pending[$position]=$null
            }
        }
    }finally{foreach($item in $pending){if($item){Close-ItlMemoryHttp $item}}}
    return ,$responses
}

function Measure-ItlMemoryStatusTokens {
    param([object]$Value)
    # The same counter as recall; an unmeasurable text keeps the conservative
    # byte bound (a token is at least one byte).
    $json=ConvertTo-Json -InputObject $Value -Depth 30 -Compress
    try{
        if(-not (Test-Path -LiteralPath 'Function:\Measure-ItlMemoryTokens')){. (Join-Path $PSScriptRoot 'agent-1c.memory-tokens.ps1')}
        $tokens=Measure-ItlMemoryTokens $json
        if($tokens.measurement -eq 'measured-encode-ordinary'){return [Math]::Max([int]$tokens.cl100k_base,[int]$tokens.o200k_base)}
    }catch{}
    return [Text.Encoding]::UTF8.GetByteCount($json)
}

function Get-ItlMemoryOverview {
    param([object]$Binding,[DateTime]$DeadlineUtc)
    # Standing notes in full plus an index of the other notes, from one listing
    # per admitted dataset. Originals are read only for standing notes and for
    # at most six names of the previous format. No cache between operations.
    $limits=Get-ItlMemoryLevelLimits;$partial=$false;$missing=@()
    $scopes=@(Get-ItlMemoryScopes $Binding read)
    $responses=Invoke-ItlMemoryReads $Binding.provider @($scopes|ForEach-Object {"/api/v1/datasets/$($_.datasetId)/data?limit=1000"}) $DeadlineUtc
    $rows=@()
    for($i=0;$i -lt $scopes.Count;$i++){
        try{
            if(-not $responses[$i]){throw 'MEMORY_DATASET_UNAVAILABLE'}
            $listed=@(Get-ItlMemoryDatasetRows $Binding $scopes[$i] $DeadlineUtc -Response $responses[$i])
            # A full page may hide further notes.
            if($listed.Count -ge 1000){$partial=$true}
            $rows+=$listed
        }catch{$partial=$true;$missing+=$scopes[$i].label}
    }
    # A product row of an inapplicable knowledge area is not this context's.
    $rows=@($rows|Where-Object {-not $_.parsed -or $_.dataset.scopeKind -ne 'product' -or (Test-ItlMemoryAreaApplicable $Binding $_.parsed.area ([string]$_.dataset.scopeId))})
    # PM5 2026-11-27: about 40 notes a week filled the project rows, and the
    # newest change alone pushed out older notes that are still recalled. A
    # note ranks by the later of its last change and its last use here (a
    # recall card or a write), so notes nobody touched go to more first.
    $noteUse=Get-ItlMemoryNoteUse $Binding
    $lastTouched={param($row)
        $at=ConvertTo-ItlMemoryUtc $row.updatedAt
        if($noteUse.Contains($row.dataId)){$used=ConvertTo-ItlMemoryUtc $noteUse[$row.dataId];if($used -gt $at){$at=$used}}
        $at
    }
    $order={param($items) @($items|Sort-Object @{Expression={if($_.parsed -and $_.parsed.status -ceq 'candidate'){1}else{0}}},@{Expression={& $lastTouched $_};Descending=$true})}
    $levels=[ordered]@{}
    foreach($kind in $limits.Keys){$levels[$kind]=@{rows=@(& $order @($rows|Where-Object {$_.dataset.scopeKind -eq $kind}));more=0}}
    # Names of the previous format: status and title come from the original.
    $legacy=@(foreach($kind in $limits.Keys){$levels[$kind].rows|Where-Object {-not $_.parsed}})
    $readable=@($legacy|Select-Object -First 6)
    $originals=Invoke-ItlMemoryReads $Binding.provider @($readable|ForEach-Object {"/api/v1/datasets/$($_.dataset.datasetId)/data/$($_.dataId)/raw"}) $DeadlineUtc -Raw
    for($i=0;$i -lt $readable.Count;$i++){
        $row=$readable[$i];$note=$null
        try{if($originals[$i]){$note=Get-ItlMemoryOriginal $Binding $row.dataset $row.dataId $DeadlineUtc -Response $originals[$i]}else{$partial=$true}}catch{$partial=$true}
        if(-not $note){continue}
        $area=[string](Get-ItlCatalogField $note.applicability 'knowledgeArea' '')
        if($row.dataset.scopeKind -eq 'product' -and -not (Test-ItlMemoryAreaApplicable $Binding $area ([string]$row.dataset.scopeId))){continue}
        $row.note=$note
        $row.parsed=@{status=$(if(Get-ItlCatalogField $note 'standing' $false){'standing'}else{[string]$note.status});area=$area;title=(Get-ItlMemoryNoteTitle $note);key=(Get-ItlMemoryNoteKey ([string]$note.noteId))}
    }
    foreach($kind in $limits.Keys){
        $level=$levels[$kind]
        # An unread legacy name is counted, an unusable document is dropped.
        $level.more+=@($level.rows|Where-Object {-not $_.parsed -and $readable -notcontains $_}).Count
        $level.rows=@(& $order @($level.rows|Where-Object {$_.parsed}))
        $level.standing=@($level.rows|Where-Object {$_.parsed.status -ceq 'standing'}|Select-Object -First $limits[$kind].standing)
    }
    # Each standing note is confirmed and checked in full by its original.
    $candidates=@(foreach($kind in $limits.Keys){$levels[$kind].standing|Where-Object {-not $_.note}})
    $originals=Invoke-ItlMemoryReads $Binding.provider @($candidates|ForEach-Object {"/api/v1/datasets/$($_.dataset.datasetId)/data/$($_.dataId)/raw"}) $DeadlineUtc -Raw
    for($i=0;$i -lt $candidates.Count;$i++){
        $row=$candidates[$i]
        try{if($originals[$i]){$row.note=Get-ItlMemoryOriginal $Binding $row.dataset $row.dataId $DeadlineUtc -Response $originals[$i]}}catch{}
        if(-not $row.note){$partial=$true}
    }
    $standing=@();$index=@()
    foreach($kind in $limits.Keys){
        $level=$levels[$kind];$confirmed=@();$dropped=@()
        foreach($row in $level.standing){
            if(-not $row.note){continue} # unread: stays an index row under its listed name
            if(-not (Get-ItlCatalogField $row.note 'standing' $false)){$row.parsed.status=[string]$row.note.status;$row.parsed.title=Get-ItlMemoryNoteTitle $row.note;continue}
            if(-not (Test-ItlMemoryNoteApplicable $Binding $row.note)){$dropped+=,$row;continue}
            $confirmed+=,$row
            # The level names the dataset (dataset_name accepts it); only a
            # product level may hold several. memory_status(dataset_name,
            # data_id) returns the note ID for a correction.
            $entry=[ordered]@{level=$kind;dataId=$row.dataId;fact=$row.note.fact}
            if($kind -eq 'product'){$entry.Insert(1,'dataset',$row.dataset.label)}
            $standing+=,$entry
        }
        $rest=@(& $order @($level.rows|Where-Object {$confirmed -notcontains $_ -and $dropped -notcontains $_}))
        $shown=@($rest|Select-Object -First $limits[$kind].index)
        $level.more+=$rest.Count-$shown.Count
        if($shown.Count -or $level.more){
            $index+=,[ordered]@{level=$kind;notes=@($shown|ForEach-Object {$(if($_.parsed.title){$_.parsed.title}else{'(untitled)'})+$(if($_.parsed.status -cne 'verified'){' ['+$_.parsed.status+']'}else{''})});more=$level.more}
        }
    }
    return [ordered]@{standing=$standing;index=$index;coverage=$(if($partial){'partial'}else{'bounded'});unavailable=$missing}
}

function Get-ItlMemoryIncidentContext {
    param([string]$Root,[string]$RegistryPath=(Join-Path $PSScriptRoot '../../references/known-defects.json'))
    if (-not (Get-Command Read-ItlIncidentFixes -ErrorAction SilentlyContinue)) {
        . (Join-Path $PSScriptRoot 'agent-1c.incidents.ps1')
    }
    try {
        $build = if ($Root) { Get-ItlIncidentInstalledBuild $Root }
        if ($Root -and -not $PSBoundParameters.ContainsKey('RegistryPath')) {
            $installedRegistry = Join-Path $Root '.agents/skills/1c-workflow/references/known-defects.json'
            if ([IO.File]::Exists($installedRegistry)) { $RegistryPath = $installedRegistry }
        }
        return @{ fixes=(Read-ItlIncidentFixes $RegistryPath); ref=[string](Get-ItlIncidentValue $build ref) }
    } catch { return @{ fixes=@{}; ref='' } }
}

function Get-ItlMemoryFixedIncident {
    param($Installed,[string]$Title,$Applicability)
    if (-not $Installed.fixes.Count) { return $null }
    if (-not (Get-Command Get-ItlIncidentNoteCase -ErrorAction SilentlyContinue)) {
        . (Join-Path $PSScriptRoot 'agent-1c.incidents.ps1')
    }
    $case = Get-ItlIncidentNoteCase $Title $Applicability
    if ($case) {
        $fix = $Installed.fixes[$case.key]
        if (Test-ItlIncidentFixed $fix $case.generation $Installed.ref) { return $fix }
    }
}

function Get-ItlMemoryFixedDefectNotes {
    param([object[]]$Index,[string]$RegistryPath=(Join-Path $PSScriptRoot '../../references/known-defects.json'),$Installed)
    if (-not $Installed) { $Installed = Get-ItlMemoryIncidentContext -RegistryPath $RegistryPath }
    $found = @(
        foreach ($level in @($Index | Where-Object level -EQ 'organization')) {
            foreach ($title in @($level.notes)) {
                $fix = Get-ItlMemoryFixedIncident $Installed $title
                if ($fix) { [ordered]@{ level=$level.level; title=[string]$title; fixedIn=$fix.fixedIn; generation=$fix.generation } }
            }
        }
    )
    return ,$found
}

function Get-ItlMemoryStatusOverview {
    param([object]$Binding)
    # Session start: the local part always, then the server part within one
    # bounded deadline. The task never depends on the server part.
    $output=Get-ItlMemoryLocalContext $Binding -UnsettledReceipts
    $output['standing']=@();$output['index']=@()
    if($output.bindingState -ne 'current'){$output['serverCoverage']='unavailable: the binding is stale or disabled; local part only';return $output}
    $deadline=[DateTime]::UtcNow.AddSeconds(15)
    try{
        Assert-ItlMemoryPrincipal $Binding $deadline
        $discovery=Sync-ItlMemorySharedPrivateDatasets $Binding $deadline -IncludeTask
        Set-ItlMemoryDestinationReadStates $Binding $output.destinations @(Get-ItlMemoryScopes $Binding read) $discovery.notCreated
        if([DateTime]::UtcNow -ge $deadline){throw 'MEMORY_DEADLINE'}
        $overview=Get-ItlMemoryOverview $Binding $deadline
    }catch{
        $code=($_.Exception.Message -split ':')[0];if($code -cnotmatch '^MEMORY_[A-Z_]+$'){$code='MEMORY_OPERATION_UNCONFIRMED'}
        $output['serverCoverage']="unavailable: $code; local part only. A missing index is not absence of knowledge; recall still applies"
        return $output
    }
    $output['serverCoverage']=$(if($overview.coverage -eq 'partial'){'partial: some datasets or originals were not read in time'+$(if(@($overview.unavailable).Count){' ('+(@($overview.unavailable) -join ', ')+')'}else{''})+'; not absence of knowledge'}else{'bounded'})
    if($discovery.unavailable.Count){
        $missed=@($discovery.unavailable|ForEach-Object {"$($_.scopeKind)=$($_.reason)"}) -join ', '
        $suffix=if($overview.coverage -eq 'partial'){'; '+$output.serverCoverage}else{''}
        $output['serverCoverage']='partial: '+$missed+$suffix
    }
    $output['indexUse']='standing: rules in force. index: titles only, verified unless marked; read content with recall. more: further notes, find them with recall.'
    $install = Get-ItlMemoryIncidentContext -Root ([string](Get-ItlCatalogField $Binding 'projectRoot' ''))
    $stale = Get-ItlMemoryFixedDefectNotes @($overview.index) -Installed $install
    if (@($stale).Count) {
        $output['fixedDefectNotes'] = @($stale)
        $output['fixedDefectUse'] = 'The installed ITL hides these workaround generations locally. The notes remain available to other installations.'
        foreach ($level in @($overview.index | Where-Object level -EQ 'organization')) {
            $level.notes = @($level.notes | Where-Object { -not (Get-ItlMemoryFixedIncident $install $_) })
        }
    }
    # 4500 tokens for the whole answer: standing notes first, then the local
    # receipt list, then index rows, in level order. Receipts are a local
    # convenience that local_only=true returns in full; a rule in force is not.
    # Whatever does not fit is counted in more. PM5 2026-11-27: 31 project
    # titles filled 3000 tokens and no organization or product title was shown.
    $receipts=@($output.receipts);$output.receipts=@()
    $budget=4500;$used=(Measure-ItlMemoryStatusTokens $output)+40
    $moreOf={param($kind) $entry=@($output.index|Where-Object {$_.level -eq $kind});if(-not $entry.Count){$entry=@([ordered]@{level=$kind;notes=@();more=0});$output.index=@($output.index)+$entry};$entry[0]}
    foreach($note in @($overview.standing)){
        $cost=(Measure-ItlMemoryStatusTokens $note)+2
        if($used+$cost -le $budget){$output.standing=@($output.standing)+@($note);$used+=$cost}else{$omitted=& $moreOf $note.level;$omitted.more++;$used+=12}
    }
    $output.receipts=$receipts;if($receipts.Count){$used+=Measure-ItlMemoryStatusTokens $receipts}
    # One title of every level in turn: filling level by level hid the short
    # host, workplace and task lists behind the long ones (PM5 2026-12-25).
    $rounds=0
    foreach($level in @($overview.index)){$entry=& $moreOf $level.level;$entry.more+=$level.more;$used+=12;$rounds=[Math]::Max($rounds,@($level.notes).Count)}
    for($rank=0;$rank -lt $rounds;$rank++){
        foreach($level in @($overview.index)){
            if($rank -ge @($level.notes).Count){continue}
            $entry=& $moreOf $level.level;$title=@($level.notes)[$rank]
            $cost=(Measure-ItlMemoryStatusTokens $title)+1
            if($used+$cost -le $budget){$entry.notes=@($entry.notes)+@($title);$used+=$cost}else{$entry.more++}
        }
    }
    $output.index=@($output.index|Where-Object {@($_.notes).Count -or $_.more})
    # The estimate above is per item; converge on the measured whole answer.
    while((Measure-ItlMemoryStatusTokens $output) -gt $budget){
        $last=@($output.index|Where-Object {@($_.notes).Count}|Sort-Object {@($_.notes).Count} -Descending)|Select-Object -First 1
        if($last){$last.notes=@($last.notes|Select-Object -SkipLast 1);$last.more++;continue}
        # Receipts are newest first: the oldest gives way before any rule.
        if(@($output.receipts).Count){
            $output['localTrimmed']='local part shortened for the '+$budget+'-token bound; local_only=true returns it in full'
            $output.receipts=@(@($output.receipts)|Select-Object -SkipLast 1);continue
        }
        if(@($output.standing).Count){
            $dropped=@($output.standing)[-1];$output.standing=@(@($output.standing)|Select-Object -SkipLast 1)
            $entry=& $moreOf $dropped.level;$entry.more++;continue
        }
        # Only the local part is left: keep continuation and pending, shed the
        # rest. memory_status(local_only=true) still returns it in full.
        $output['localTrimmed']='local part shortened for the '+$budget+'-token bound; local_only=true returns it in full'
        if(@($output.candidates).Count){$output.candidates=@(@($output.candidates)|Select-Object -SkipLast 1);continue}
        if(@($output.index).Count){$output.index=@();continue}
        if(@($output.pending).Count -gt 1){$output.pending=@(@($output.pending)|Select-Object -SkipLast 1);continue}
        break
    }
    return $output
}

function Invoke-ItlMemoryStatus {
    param([object]$Binding,[string]$DatasetName='', [string]$NoteId='', [string]$DataId='',[switch]$LocalOnly,[switch]$History)
    if($LocalOnly -or (-not $DatasetName -and ($NoteId -or $DataId))){return Get-ItlMemoryLocalContext $Binding $NoteId -History:$History}
    if(-not $DatasetName){return Get-ItlMemoryStatusOverview $Binding}
    Assert-ItlMemoryBindingCurrent $Binding
    $deadline=[DateTime]::UtcNow.AddSeconds(60);Assert-ItlMemoryPrincipal $Binding $deadline
    $scope=@(if($History -and ($NoteId -or $DataId)){
        # History by exact ID: an old task cycle of this copy, or the per-copy
        # workspace dataset this copy used before workspace became the local
        # project. Such notes are not migrated and never join union recall.
        @($Binding.provider.datasets|Where-Object {$_.label -ceq $DatasetName -and $_.admitted -and @($_.permissions) -ccontains 'read' -and (
            ($_.scopeKind -eq 'taskCycle' -and $_.label -ceq ('itl_task_'+$_.scopeId) -and (Get-ItlCatalogField $_ 'workspaceId') -ceq $Binding.identity.workspaceId) -or
            ($_.scopeKind -eq 'workspace' -and $_.scopeId -ceq $Binding.identity.workspaceId -and $_.label -ceq ('itl_workspace_'+$_.scopeId)))})
    }else{Get-ItlMemoryScopes $Binding read $DatasetName})
    if($scope.Count -ne 1){throw 'MEMORY_READ_SCOPE_DENIED'}
    $exact=$null
    if($DataId){
        $note=Get-ItlMemoryOriginal $Binding $scope[0] $DataId $deadline
        if(-not $note){return @{state='unverified-or-retired';history=[bool]$History}}
        if($NoteId -and $note.noteId -cne $NoteId){throw 'MEMORY_NOTE_ID_MISMATCH'}
        $NoteId=$note.noteId;$exact=@{dataId=$DataId;note=$note}
    }
    $key=Get-ItlMemoryRecordKey $Binding $scope[0].datasetId $NoteId
    $receipt=Read-ItlMemoryJson (Get-ItlMemoryPath receipt $key)
    $found=if($exact){$exact}elseif($receipt -and $receipt.dataId){$note=Get-ItlMemoryOriginal $Binding $scope[0] $receipt.dataId $deadline;if($note){@{dataId=$receipt.dataId;note=$note}}}else{Find-ItlMemoryNativeNote $Binding $scope[0] $NoteId $deadline}
    if($receipt -and $receipt.state -eq 'rejected' -and (-not $found -or (Get-ItlMemoryIntentHash $found.note) -cne $receipt.contentHash)){
        return Get-ItlMemoryWriteRecovery $receipt $scope[0].label
    }
    if(-not $found){return @{state='unconfirmed-or-retired';noteId=$NoteId;continuation='Retain pending; absence in a bounded lookup is not permission to replay remember.'}}
    if($found.note.noteId -cne $NoteId){throw 'MEMORY_NOTE_ID_MISMATCH'}
    if($receipt -and $receipt.state -in @('sending','unconfirmed','indexing') -and (Get-ItlMemoryIntentHash $found.note) -cne $receipt.contentHash){return @{state='unconfirmed';noteId=$NoteId;dataId=$found.dataId;pending=$true;continuation='Current original differs from the attempted update; preserve source and receipt, do not replay.'}}
    $receiptHash=Get-ItlCatalogHash $receipt
    $confirmed=@{schemaVersion=1;state='durable';noteId=$NoteId;datasetId=$scope[0].datasetId;dataId=$found.dataId;contentHash=(Get-ItlMemoryIntentHash $found.note)}
    $null=Update-ItlMemoryJson (Get-ItlMemoryPath receipt $key) {param($old)
        if((Get-ItlCatalogHash $old) -cne $receiptHash){throw 'MEMORY_WRITE_IN_FLIGHT'}
        return $confirmed
    }
    Complete-ItlMemoryPending $Binding $NoteId $confirmed.contentHash $confirmed.datasetId $confirmed.dataId
    $status=Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/status?dataset=$($scope[0].datasetId)&pipeline=add_pipeline&pipeline=cognify_pipeline" -DeadlineUtc $deadline
    $pipelines=Get-ItlCatalogField $status.body $scope[0].datasetId
    $searchable=$status.status -eq 200 -and (Get-ItlCatalogField $pipelines 'add_pipeline') -eq 'DATASET_PROCESSING_COMPLETED' -and (Get-ItlCatalogField $pipelines 'cognify_pipeline') -eq 'DATASET_PROCESSING_COMPLETED'
    return @{state='durable';searchState=$(if($searchable){'indexed-dataset; per-note retrieval not asserted'}else{'indexing-or-unverified'});dataId=$found.dataId;noteId=$found.note.noteId;note=$found.note;applicable=(Test-ItlMemoryNoteApplicable $Binding $found.note);history=[bool]$History}
}

function Remove-ItlMemoryUnsentDraft {
    param([object]$Binding,[string]$NoteId,[switch]$Retired,[string]$RetiredDataset,[string]$RetiredDataId)
    # A draft without attempt never reached the backend. Discard it under its
    # record guard, keeping a private audit copy beside the preserved sources.
    # Retired: the exact note is confirmed retired, so a sent draft of it can
    # no longer land or be confirmed either; it is discarded the same way.
    $path=Get-ItlMemoryPendingPath $Binding $NoteId
    $outcome=@{discarded=$false}
    if(Test-Path -LiteralPath $path){
        $null=Update-ItlMemoryJson $path {param($old)
            if(-not $old -or $old.state -eq 'durable' -or $old.noteId -cne $NoteId -or ((Get-ItlCatalogField $old 'attempt') -and -not $Retired)){return $old}
            if($Retired){
                $attempt=Get-ItlCatalogField $old 'attempt'
                $target=Get-ItlCatalogField $old 'targetDataId'
                if($attempt -and $attempt.datasetId -cne $RetiredDataset){return $old}
                if($target -and $target -cne $RetiredDataId){return $old}
                if(-not $attempt -and -not $target){return $old}
            }
            $audit=Join-Path (Join-Path (Join-Path (Get-ItlMemoryHome) 'source') $Binding.identity.workspaceId) ((Get-ItlCatalogHash $NoteId)+$(if($Retired){'.retired.json'}else{'.discarded.json'}))
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $audit))
            $old['state']=$(if($Retired){'retired'}else{'discarded'});$old['discardedAt']=[DateTime]::UtcNow.ToString('o')
            Write-Utf8TextAtomic $audit (ConvertTo-Json -InputObject $old -Depth 60 -Compress)
            $outcome.discarded=$true
            return $null
        } -RemoveWhenEmpty
    }
    return $outcome.discarded
}

function Invoke-ItlMemoryRetire {
    param([object]$Binding,[string]$DatasetName,[string]$NoteId,[string]$KnowledgeArea='',[string]$DataId='')
    Assert-ItlMemoryBindingCurrent $Binding
    $discarded=[ordered]@{state='discarded-unsent';noteId=$NoteId;auditPreserved=$true}
    if(-not $DatasetName){
        if(Remove-ItlMemoryUnsentDraft $Binding $NoteId){return $discarded}
        throw 'MEMORY_ARGUMENT_REQUIRED: name the dataset of a sent note (dataset_name, and data_id from its recall card); note_id alone discards only an own unsent pending draft.'
    }
    $deadline=[DateTime]::UtcNow.AddSeconds(60);Assert-ItlMemoryPrincipal $Binding $deadline
    $found=$null
    if($DataId){
        $found=Resolve-ItlMemoryExactWrite $Binding $DatasetName $NoteId $DataId $KnowledgeArea $deadline
        $dataset=$found.dataset
    }else{
        $scopes=@(Get-ItlMemoryScopes $Binding write $DatasetName $KnowledgeArea)
        $dataset=$scopes[0]
    }
    $key=Get-ItlMemoryRecordKey $Binding $dataset.datasetId $NoteId;$path=Get-ItlMemoryPath receipt $key
    $record=Read-ItlMemoryJson $path
    $exactId=if($DataId){$DataId}elseif($record){Get-ItlCatalogField $record 'dataId' ''}else{''}
    if(-not $found){
        $found=if($exactId){$n=Get-ItlMemoryOriginal $Binding $dataset $exactId $deadline;if($n){@{dataId=$exactId;note=$n}}}else{Find-ItlMemoryNativeNote $Binding $dataset $NoteId $deadline}
    }
    if($record -and (Get-ItlCatalogField $record 'dataId') -and $record.dataId -cne $exactId){throw 'MEMORY_NOTE_ID_MISMATCH: check the receipt with exact memory_status before retirement.'}
    if(-not $found -and -not $record -and (Remove-ItlMemoryUnsentDraft $Binding $NoteId)){return $discarded}
    if(-not $found -or $found.note.noteId -cne $NoteId){throw 'MEMORY_RETIRE_UNVERIFIED: resolve the exact note first; never delete a whole dataset.'}
    $recordHash=Get-ItlCatalogHash $record
    $receipt=[ordered]@{schemaVersion=1;noteId=$NoteId;dataId=$found.dataId;datasetId=$dataset.datasetId;state='retirement-unconfirmed';source=$found.note}
    $null=Update-ItlMemoryJson $path {param($old)
        if((Get-ItlCatalogHash $old) -cne $recordHash){throw 'MEMORY_WRITE_IN_FLIGHT'};return $receipt
    }
    try{
        $result=Invoke-ItlMemoryHttp $Binding.provider POST '/api/v1/forget' @{datasetId=$dataset.datasetId;dataId=$found.dataId;memoryOnly=$false} $deadline
        $check=Invoke-ItlMemoryHttp $Binding.provider GET "/api/v1/datasets/$($dataset.datasetId)/data/$($found.dataId)/raw" -DeadlineUtc $deadline -Raw
        if($result.status -eq 200 -and $check.status -eq 404){$receipt.state='retired'}
    }catch{ $receipt.state='retirement-unconfirmed' }
    $null=Update-ItlMemoryJson $path {param($old)
        if($old.state -ne 'retirement-unconfirmed'){throw 'MEMORY_WRITE_IN_FLIGHT'};return $receipt
    }
    # A retired note can never accept its update, sent or not; do not leave
    # it pending.
    if($receipt.state -eq 'retired'){$null=Remove-ItlMemoryUnsentDraft $Binding $NoteId -Retired -RetiredDataset $dataset.datasetId -RetiredDataId $found.dataId}
    return $receipt
}

function ConvertTo-ItlMemoryUtc {
    param([object]$Value)
    $parsed=[DateTime]::MinValue
    if([DateTime]::TryParse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal,[ref]$parsed)){return $parsed}
    return [DateTime]::MinValue
}

function Get-ItlMemoryNoteUse {
    param([object]$Binding)
    # data ID -> last use from this copy's journal; an unreadable journal
    # leaves the index ordered by last change alone.
    $uses=@{}
    try{
        $journal=Read-ItlMemoryJson (Get-ItlMemoryPath usage ([string]$Binding.identity.workspaceId))
        $recorded=Get-ItlCatalogField $journal 'noteUse' $null
        foreach($id in @(Get-ItlCatalogKeys $recorded)){$uses[[string]$id]=[string](Get-ItlCatalogField $recorded $id '')}
    }catch{}
    return $uses
}

function Register-ItlMemoryApplication {
    param([Collections.IDictionary]$Recent,[object]$Ids)
    # This process remembers only the last 64 returned IDs. No note text or
    # free-form rationale enters the private usage journal.
    if($Ids -isnot [array] -or $Ids.Count -lt 1 -or $Ids.Count -gt 8){
        throw 'MEMORY_ARGUMENT_INVALID: applied_data_ids takes 1 to 8 data IDs returned by recall in this session.'
    }
    foreach($id in $Ids){
        if($id -isnot [string] -or -not $Recent.Contains($id)){
            throw 'MEMORY_ARGUMENT_INVALID: report only dataId values returned in this session and context. Omit unknown IDs.'
        }
    }
    $count=0
    foreach($id in $Ids){
        if(-not $Recent[$id]){$count++;$Recent[$id]=$true}
    }
    return @{applied=$count}
}

function Add-ItlMemoryUsage {
    param([object]$Binding,[string]$Tool,[string]$SessionId,[string]$Outcome='ok',[object]$Result=$null,[Collections.IDictionary]$Trace=@{})
    # Private call journal of this working copy: what was called and how it
    # ended, never the query or a fact. A journal failure changes no result.
    # noteUse keeps the last use of each note (data ID only) for the index
    # order: a recall card or a durable write.
    try{
        $entry=[ordered]@{at=[DateTime]::UtcNow.ToString('o');tool=$Tool;session=$SessionId;cycleId=[string](Get-ItlCatalogField $Binding 'cycleId' '');outcome=($Outcome -split ':')[0]}
        $usedIds=@()
        $kind=[regex]::Match($Outcome,'kind=([a-z-]+)')
        if($kind.Success){$entry['recordKind']=$kind.Groups[1].Value}
        if($Tool -eq 'recall' -and $Trace.Contains('elapsedMs')){
            foreach($field in @('elapsedMs','stageMs','datasetCount','searchType','failureStage','failureKind','coverageIssues','httpStatus','upstreamHttpStatus','searchFallback')){
                if($Trace.Contains($field)){$entry[$field]=$Trace[$field]}
            }
            $entry['readOutcome']=if($Outcome -ne 'ok'){'failed'}elseif($Result.coverage -in @('partial','unavailable')){$Result.coverage}elseif(-not @($Result.cards).Count){'empty'}else{'cards'}
        }
        if($Result -is [Collections.IDictionary]){
            if($Tool -eq 'memory_status' -and $Result.Contains('applied')){$entry['applied']=[int]$Result.applied}
            if($Result.Contains('cards')){
                $entry['cards']=@($Result['cards']).Count
                foreach($field in @('sourceLookups','truncated','belowThreshold')){
                    if($Result.Contains($field)){$entry[$field]=$Result[$field]}
                }
                if($Tool -eq 'recall' -and $Outcome -eq 'ok'){$usedIds=@(@($Result['cards'])|ForEach-Object {[string](Get-ItlCatalogField (Get-ItlCatalogField $_ 'source') 'dataId' '')})}
            }
            $state=[string](Get-ItlCatalogField $Result 'state' '');$operation=[string](Get-ItlCatalogField $Result 'operation' '')
            if($Tool -eq 'remember' -and $state -in @('rejected','unconfirmed')){
                $entry['outcome']=$state
                if($Result.Contains('httpStatus')){$entry['httpStatus']=$Result.httpStatus}
            }
            if($state -eq 'durable' -and $operation -in @('saved','updated')){
                $entry[$operation]=1
                $usedIds+=[string](Get-ItlCatalogField $Result 'dataId' '')
                $scopeKind=[string](Get-ItlCatalogField $Result 'scopeKind' '')
                if($scopeKind){$entry['scopeKind']=$scopeKind}
            }
            if($Tool -eq 'draft'){$entry['state']=$state}
            if($Tool -eq 'retire_note' -and $state -in @('retired','discarded-unsent')){$entry['retired']=1}
        }
        $workspaceId=[string]$Binding.identity.workspaceId
        $null=Update-ItlMemoryJson (Get-ItlMemoryPath usage $workspaceId) {param($old)
            $entries=@(if($old){@($old.entries)})+@($entry)
            if($entries.Count -gt 200){$entries=@($entries[($entries.Count-200)..($entries.Count-1)])}
            $previous=Get-ItlCatalogField $old 'noteUse' $null
            $uses=[ordered]@{}
            foreach($id in @(Get-ItlCatalogKeys $previous)){$uses[$id]=[string](Get-ItlCatalogField $previous $id '')}
            foreach($id in @($usedIds|Where-Object {$_ -cmatch '^[a-fA-F0-9-]{36}$'})){$uses.Remove($id);$uses[$id]=$entry.at}
            # Bounded like the call list: the 500 most recently used notes.
            $keep=@($uses.Keys|Sort-Object {$uses[$_]} -Descending|Select-Object -First 500)
            $noteUse=[ordered]@{};foreach($id in @($uses.Keys)){if($keep -ccontains $id){$noteUse[$id]=$uses[$id]}}
            return [ordered]@{schemaVersion=1;workspaceId=$workspaceId;entries=$entries;noteUse=$noteUse}
        }
    }catch{}
}

function Get-ItlMemoryUsageSummary {
    param([object]$Binding)
    # Read-only summary of the current task cycle for status and /itl-check.
    $cycleId=[string](Get-ItlCatalogField $Binding 'cycleId' '')
    $journal=Read-ItlMemoryJson (Get-ItlMemoryPath usage ([string]$Binding.identity.workspaceId))
    $entries=@(if($journal){@($journal.entries)|Where-Object {$_.cycleId -ceq $cycleId}})
    $summary=[ordered]@{cycleId=$cycleId;calls=$entries.Count;sessions=@($entries|ForEach-Object {$_.session}|Select-Object -Unique).Count}
    foreach($tool in @('memory_status','recall','remember','retire_note')){$summary[$tool]=@($entries|Where-Object tool -CEQ $tool).Count}
    foreach($counter in @('saved','updated','retired')){$summary[$counter]=@($entries|Where-Object {Get-ItlCatalogField $_ $counter}).Count}
    $summary['reportedApplications']=0
    foreach($entry in $entries){$summary.reportedApplications+=[int](Get-ItlCatalogField $entry 'applied' 0)}
    $failed=@($entries|Where-Object {$_.outcome -cne 'ok'})
    $summary['errors']=$failed.Count
    if($failed.Count){$summary['lastErrors']=@($failed|Select-Object -Last 3|ForEach-Object {$_.outcome+$(if(Get-ItlCatalogField $_ 'recordKind'){' ('+$_.recordKind+')'}else{''})})}
    return $summary
}

function Get-ItlMemoryUsageLine {
    param([string]$ProjectRoot)
    # Informational only: $null while memory is not enabled for this copy.
    $binding=Read-ItlMemoryJson (Get-ItlMemoryPath binding $ProjectRoot)
    if(-not $binding -or $binding.mode -ne 'enabled'){return $null}
    $summary=Get-ItlMemoryUsageSummary $binding
    $line='Memory (current task cycle): recall: {0}, remember: {1}; saved {2}, updated {3}, retired {4}, errors {5}.' -f $summary.recall,$summary.remember,$summary.saved,$summary.updated,$summary.retired,$summary.errors
    $notes=@(Get-ItlMemoryCycleNoteTitles $binding)
    if($notes.Count){
        $shown=@($notes|Select-Object -First 8)
        $line+=' Notes this cycle (review before completion): '+(($shown|ForEach-Object {'['+$_.level+'] '+$_.title}) -join '; ')
        if($notes.Count -gt $shown.Count){$line+='; and '+($notes.Count-$shown.Count)+' more'}
        $line+='.'
    }
    return $line
}

function Get-ItlMemoryCycleNoteTitles {
    param([object]$Binding)
    # Local sources only: no backend call, an unreadable record is skipped.
    $cycleId=[string](Get-ItlCatalogField $Binding 'cycleId' '')
    $directory=Join-Path (Join-Path (Get-ItlMemoryHome) 'source') ([string]$Binding.identity.workspaceId)
    if(-not $cycleId -or -not (Test-Path -LiteralPath $directory -PathType Container)){return @()}
    $kinds=@{};foreach($entry in @($Binding.provider.datasets)){$kinds[[string](Get-ItlCatalogField $entry 'datasetId' '')]=[string](Get-ItlCatalogField $entry 'scopeKind' '')}
    $notes=foreach($file in @(Get-ChildItem -LiteralPath $directory -File -Filter '*.json')){
        $record=try{Read-ItlMemoryJson $file.FullName}catch{$null}
        if(-not $record -or [string](Get-ItlCatalogField $record 'cycleId' '') -cne $cycleId -or [string](Get-ItlCatalogField $record 'state' '') -cne 'durable'){continue}
        # retire_note records the retirement in the receipt, not in the source.
        $datasetId=[string](Get-ItlCatalogField (Get-ItlCatalogField $record 'attempt') 'datasetId' '')
        $receipt=try{Read-ItlMemoryJson (Get-ItlMemoryPath receipt (Get-ItlMemoryRecordKey $Binding $datasetId ([string](Get-ItlCatalogField $record 'noteId' ''))))}catch{$null}
        if($receipt -and [string](Get-ItlCatalogField $receipt 'state' '') -ceq 'retired'){continue}
        $intent=Get-ItlCatalogField $record 'intent'
        $label=[string](Get-ItlCatalogField $intent 'datasetName' '')
        $level=$kinds[$datasetId]
        if(-not $level){$level=if($label -match '^itl_([a-z]+)_'){$Matches[1]}else{'unknown'}}
        if($level -ceq 'taskCycle'){$level='task'}
        $title=[string](Get-ItlCatalogField $intent 'title' '')
        if(-not $title){$fact=[string](Get-ItlCatalogField $intent 'data' '');$title=$fact.Substring(0,[Math]::Min(60,$fact.Length))}
        [pscustomobject]@{level=$level;title=$title;at=[string](Get-ItlCatalogField $intent 'at' '')}
    }
    return @($notes|Sort-Object at -Descending)
}
