# Product context operation: owned by the existing registry/client/lifecycle path.
# This file is loaded only for an explicit setup or an already bound project.

function Get-ItlProductProjectPath {
    param([ValidateSet('applied','operation','cancel')][string]$Kind)
    return (Join-Path $script:ProjectRoot ('.agent-1c/mcp/product-context-' + $Kind + '.json'))
}

function Test-ItlProductRecordRoot {
    param([string]$Root)
    if (![IO.Path]::IsPathRooted($Root)) { return $false }
    $stored = [IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    $current = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\','/')
    if ($stored -ieq $current) { return $true }
    # Git for Windows expands SUBST. Both paths must lead to the same entry
    # in the current repository. A copied linked gitfile is insufficient.
    $linked = Test-Path -LiteralPath (Join-Path $current '.git') -PathType Leaf
    foreach ($entry in @(Get-GitWorktrees)) {
        if ($entry.bare) { continue }
        $registered = [IO.Path]::GetFullPath($entry.path).TrimEnd('\','/')
        if ((Test-RegisteredWorktreeAlias $current $registered -Linked:$linked) -and
            (Test-RegisteredWorktreeAlias $stored $registered -Linked:$linked)) { return $true }
    }
    return $false
}

function Get-ItlProductProjectRecordTextHash {
    # Covers every character after the checksum line. A changed BOM, line ending
    # or final newline does not change the content and does not count as damage.
    param([string]$Text)
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.UTF8Encoding]::new($false).GetBytes($Text.Replace("`r`n","`n").Trim())))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function New-ItlProductProjectRecordDamagedMessage {
    param([string]$Kind,[string]$Reason)
    $next=switch($Kind){
        applied {'Use -Action vibecoding1c-mcp-select -CatalogAction restore to return the copy kept in the saved operation, or cancel to set this record aside when restore is refused'}
        operation {'Use -Action vibecoding1c-mcp-select -CatalogAction cancel to set this record aside'}
        default {'Use -Action vibecoding1c-mcp-select -CatalogAction resume or restore'}
    }
    return "CATALOG_LOCAL_RECORD_DAMAGED: $Kind record $Reason in '$(Get-ItlProductProjectPath $Kind)'. This is damage to the ITL record, not a client settings edit; client files were not changed. Do not edit or re-encode the record. $next, then repeat the original command."
}

function Read-ItlProductProjectRecord {
    param([string]$Kind)
    $path=Get-ItlProductProjectPath $Kind
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    # A busy or unreadable file is not a damaged record and keeps its own error.
    $json = Read-Utf8Text -Path $path
    # The current writer puts the checksum first. A helper without it rewrites
    # the record in sorted order; such a record is read as one without a sum.
    if($json -match '\A\uFEFF?\s*\{\s*"recordHash":\s*"([a-f0-9]{64})",'){
        if($Matches[1] -cne (Get-ItlProductProjectRecordTextHash $json.Substring($Matches[0].Length))){throw (New-ItlProductProjectRecordDamagedMessage $Kind 'does not match its checksum')}
    }
    try {
        # A catalog context hashes ISO timestamps as strings across Windows PowerShell and pwsh.
        $parse = @{InputObject=$json;ErrorAction='Stop'}
        if ($PSVersionTable.PSVersion -ge [version]'7.5') { $parse['DateKind'] = 'String' }
        # Parser errors can quote the whole record, so only the fact is reported.
        try { $parsed=ConvertFrom-Json @parse } catch { $parsed=$null }
        if ($null -eq $parsed) { throw (New-ItlProductProjectRecordDamagedMessage $Kind 'is not valid JSON') }
        $record=ConvertTo-ItlCatalogCanonicalValue $parsed
        $record.Remove('recordHash')
        if ($record.schemaVersion -ne 1) { throw 'unsupported schema' }
        if (!(Test-ItlProductRecordRoot $record.projectRoot)) { throw 'record belongs to another root' }
        if($Kind -eq 'applied' -and ($record.catalogRevision -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$' -or $record.catalogRevision -cne $record.context.catalogRevision -or $record.contextHash -cne (Get-ItlCatalogHash $record.context))){throw 'applied context/hash/revision is invalid'}
        return $record
    } catch {
        if ($_.Exception.Message -like 'CATALOG_LOCAL_RECORD_DAMAGED:*') { throw }
        throw "CATALOG_LOCAL_RECORD_INVALID: $Kind ($($_.Exception.Message)); use catalog status/owned recovery without deleting IDs or client files."
    }
}

function Write-ItlProductProjectRecord {
    param([string]$Kind,[object]$Record)
    $path=Get-ItlProductProjectPath $Kind
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    # A record copied from an older helper can still carry a stale checksum.
    if($Record -is [Collections.IDictionary]){if($Record.Contains('recordHash')){$Record.Remove('recordHash')}}
    elseif($Record.PSObject.Properties['recordHash']){$Record.PSObject.Properties.Remove('recordHash')}
    $body=(ConvertTo-Json -InputObject $Record -Depth 100).TrimStart().Substring(1)
    Write-Utf8TextAtomic -Path $path -Value ('{'+[Environment]::NewLine+'    "recordHash":  "'+(Get-ItlProductProjectRecordTextHash $body)+'",'+$body+[Environment]::NewLine)
    if($Kind -eq 'applied' -and (Test-Path -LiteralPath (Join-Path (Get-Vibecoding1cMcpLocalHome) 'memory/binding') -PathType Container)){
        . Import-ItlMemory
        try{
            $op=Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue
            $snapshot=if($op){Get-ItlCatalogField $op.Value 'catalogSnapshot'}else{$null}
            Sync-ItlMemoryContext -Context $Record.context -Snapshot $snapshot
        }catch{Write-Warning 'Memory binding needs explicit setup/reload for this applied context; registry apply completed and ordinary workflow remains available.'}
    }

}

function ConvertFrom-ItlCatalogClientEntry {
    param([string]$Name,[object]$Entry)
    $get={param($key,$default) Get-Vibecoding1cMcpObjectValue -Object $Entry -Name $key -Default $default}
    $url=[string](& $get 'url' (& $get 'serverUrl' (& $get 'server_url' (& $get 'httpUrl' ''))))
    $result=[ordered]@{name=$Name;url=$url;transport='remote';toolTimeoutSeconds=120;startupTimeoutSeconds=20}
    if (-not $url) {
        $command=& $get 'command' ''
        $arguments=@(& $get 'args' @())
        if ($command -is [array]) { $parts=@($command);$command=$parts[0];$arguments=@($parts | Select-Object -Skip 1) }
        if (-not $command) { throw "CATALOG_RESTORE_FORMAT: cannot losslessly represent '$Name'; retain it as an explicit local override." }
        $result.transport='stdio';$result['command']=[string]$command;$result['args']=$arguments
        $result['env']=(& $get 'env' (& $get 'environment' @{}))
    }
    $milliseconds=& $get 'timeout' $null
    $result.toolTimeoutSeconds=[int](& $get 'tool_timeout_sec' $(if($milliseconds){[Math]::Max(1,[int]$milliseconds/1000)}else{120}))
    $result.startupTimeoutSeconds=[int](& $get 'startup_timeout_sec' 20)
    return [pscustomobject]$result
}

function Get-ItlProductProjectClientProof {
    param([object[]]$Requests)
    $proof=[ordered]@{}
    foreach($request in $Requests){
        $client=[string]$request.client;$owner=[string]$request.owner
        $names=@(@(Get-ItlManagedMcpOwnerKeys -Client $client -Owner $owner)+@($request.endpoints | ForEach-Object {ConvertTo-ItlClientMcpKey -Name $_.name -Client $client}) | Select-Object -Unique)
        $preserve=@(Get-Vibecoding1cMcpObjectValue -Object $request -Name 'preserveOwnedKeys' -Default @())
        $names=@($names | Where-Object {$_ -notin $preserve})
        $entries=Read-ItlClientMcpEntries -Client $client
        $signatures=[ordered]@{}
        foreach($name in $names){$signatures[$name]=Get-ItlMcpOwnedSemanticSignature -Container $entries -Names @($name)}
        $proof["$client/$owner"]=[ordered]@{client=$client;owner=$owner;names=$names;signatures=$signatures;paths=@(Get-ItlClientMcpConfigPaths -Client $client);container=[string](Get-ItlClientAdapter -Client $client).mcpContainer}
        if ($owner -eq 'itl-code-mode') {
            $proof["$client/$owner"]['pointerHash']=Get-ItlCatalogHash (Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') "$client/$owner")
        }
    }
    return $proof
}

function Assert-ItlProductProjectClientProof {
    param([object]$Proof)
    foreach($key in @(Get-ItlCatalogKeys $Proof)){
        $entry=Get-ItlCatalogField $Proof $key
        $entries=Read-ItlClientMcpEntries -Client $entry.client
        if ((Get-ItlCatalogField $entry 'owner') -eq 'itl-code-mode') {
            $pointer=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') $key
            if ((Get-ItlCatalogHash $pointer) -cne (Get-ItlCatalogField $entry 'pointerHash')) {
                throw "CATALOG_CLIENT_CONFLICT: $key catalog changed after its receipt. Preserve it and reconcile the client before resume/restore."
            }
            if ($key -eq 'codex/itl-code-mode' -and (Get-ItlCatalogField $pointer 'startup' $false)) {
                $null=Get-ItlCodexRoleInputs $pointer -Verify
                $configPath=Join-Path $script:ProjectRoot (Get-ItlClientAdapter 'codex').mcpPath
                if (!(Read-Utf8Text $configPath).StartsWith((Get-ItlCodeModeStartupBlock $pointer),[StringComparison]::Ordinal)) {
                    throw 'CATALOG_CLIENT_CONFLICT: preserve edits and reconcile the Codex startup block before resume/restore.'
                }
            }
            if ($key -eq 'mimocode/itl-code-mode' -and ($link=Get-ItlMiMoStartupPath $pointer)) {
                $configPath=Join-Path $script:ProjectRoot (Get-ItlClientAdapter 'mimocode').mcpPath
                $config=ConvertTo-Vibecoding1cMcpHashtable (Read-Utf8Text $configPath | ConvertFrom-Json)
                $links=@(Get-ItlMiMoStartupLinks $config)
                if ($links.Count -ne 1 -or $links[0] -cne $link -or
                    (Get-ItlMcpFileState (Join-Path $script:ProjectRoot $link)) -cne ('file:'+$pointer.startupFileHash)) {
                    throw 'CATALOG_CLIENT_CONFLICT: preserve local MiMo instructions and reconcile the map with sync-client-mcp before resume/restore.'
                }
            }
        }
        foreach($name in @($entry.names)){
            $current=Get-ItlMcpOwnedSemanticSignature -Container $entries -Names @($name)
            if($current -cne $entry.signatures[$name]){throw "CATALOG_CLIENT_CONFLICT: $key/$name changed after its receipt; preserve the edit and resolve this owner before resume/restore."}
        }
    }
}

function Get-ItlProductProjectRecoveryOutput {
    param([hashtable]$Inputs)

    # Reuse the existing catalog receipt. A byte hash proves the observed file,
    # while the projection, signatures and before diff establish what it owns.
    $ownerRelative = '.agent-1c/mcp/client-managed.json'
    if (-not $Inputs.ContainsKey($ownerRelative)) { return }
    $applied = Read-ItlProductProjectRecord applied
    if (-not $applied -or $applied.configurationState -cne 'configured') { return }
    $files = Get-ItlCatalogField (Get-ItlCatalogField $applied 'noOpInputs') 'files' @{}
    foreach ($inputFile in $Inputs.Values) {
        if ((Get-ItlCatalogField $files $inputFile.path) -cne $inputFile.state) { return }
    }
    $ownerFile = $Inputs[$ownerRelative]
    $beforeOwner = ConvertTo-ItlCatalogCanonicalValue (Read-Utf8Text -Path $ownerFile.beforePath | ConvertFrom-Json -ErrorAction Stop)
    $afterOwner = ConvertTo-ItlCatalogCanonicalValue (Read-ItlManagedMcpState)
    $intents = @{}
    foreach ($intent in (Get-ItlCatalogField $applied.context 'referenceIntents' @())) {
        $intents[[string]$intent.name] = [string]$intent.url
    }

    $result = @{}
    $ownerKeys = @()
    foreach ($client in @('codex','cursor','claude-code')) {
        $adapter = Get-ItlClientAdapter -Client $client
        $relative = ([string]$adapter.mcpPath).Replace('\','/')
        if (-not $Inputs.ContainsKey($relative)) { continue }
        $inputFile = $Inputs[$relative]
        $ownerKey = "$client/vibecoding1c"
        $proof = Get-ItlCatalogField (Get-ItlCatalogField $applied 'proof' @{}) $ownerKey
        if (-not $proof -or $proof.client -cne $client -or $proof.owner -cne 'vibecoding1c' -or $inputFile.path -notin @($proof.paths)) { return }
        $beforeText = Read-Utf8Text -Path $inputFile.beforePath
        $afterText = Read-Utf8Text -Path $inputFile.path
        $before = Read-ItlClientMcpEntries -Client $client -Content $beforeText
        $after = Read-ItlClientMcpEntries -Client $client -Content $afterText
        $added = @($after.Keys | Where-Object { -not $before.Contains($_) })
        if (-not $added.Count) { return }
        $owners = @($afterOwner.owners[$ownerKey])
        $baseline = Get-ItlCatalogField $afterOwner.lastWritten $ownerKey @{}
        foreach ($name in $added) {
            $signature = Get-ItlMcpOwnedSemanticSignature -Container $after -Names @($name)
            if (-not $intents.ContainsKey($name) -or $after[$name].url -cne $intents[$name] -or
                $name -notin $owners -or $name -notin @($proof.names) -or
                $signature -cne (Get-ItlCatalogField $proof.signatures $name) -or
                (Get-StringSha256 -Value (Get-ItlMcpOwnedSemanticSignature -Container $after -Names @($name) -IgnoreReferenceSwitch)) -cne (Get-ItlCatalogField $baseline $name)) { return }
        }

        # Exclude only the proven additions, then compare what remains.
        if ($adapter.mcpFormat -eq 'toml') {
            $block = '(?ms)^# >>> vibecoding1c-mcp vibecoding1c\r?\n(?<body>.*?)^# <<< vibecoding1c-mcp vibecoding1c(?:\r?\n|$)'
            $oldBlocks = [regex]::Matches($beforeText,$block)
            $newBlocks = [regex]::Matches($afterText,$block)
            if ($oldBlocks.Count -ne 1 -or $newBlocks.Count -ne 1 -or
                [regex]::Replace($beforeText,$block,'').TrimEnd() -cne [regex]::Replace($afterText,$block,'').TrimEnd()) { return }
            $newBody = $newBlocks[0].Groups['body'].Value
            foreach ($name in $added) {
                $token = [regex]::Escape((ConvertTo-Vibecoding1cMcpTomlString $name))
                $section = '(?ms)^\[mcp_servers\.' + $token + '\][^\r\n]*\r?\n.*?(?=^\[|\z)'
                if ([regex]::Matches($newBody,$section).Count -ne 1) { return }
                $newBody = [regex]::Replace($newBody,$section,'')
            }
            if ($newBody.TrimEnd() -cne $oldBlocks[0].Groups['body'].Value.TrimEnd()) { return }
        } else {
            $beforeConfig = ConvertTo-Vibecoding1cMcpHashtable ($beforeText | ConvertFrom-Json -ErrorAction Stop)
            $afterConfig = ConvertTo-Vibecoding1cMcpHashtable ($afterText | ConvertFrom-Json -ErrorAction Stop)
            $container = Get-ItlClientMcpContainer -Config $afterConfig -Path ([string]$adapter.mcpContainer)
            foreach ($name in $added) { $container.Remove($name) }
            Set-ItlClientMcpContainer -Config $afterConfig -Path ([string]$adapter.mcpContainer) -Container $container
            if ((Get-ItlCatalogHash $beforeConfig) -cne (Get-ItlCatalogHash $afterConfig)) { return }
        }
        # Normalize the ownership document by removing only the same claims.
        $afterOwner.owners[$ownerKey] = @($owners | Where-Object { $_ -notin $added })
        foreach ($name in $added) { $afterOwner.lastWritten[$ownerKey].Remove($name) }
        $ownerKeys += @($added | ForEach-Object {"$ownerKey/$_"})
        $result[$relative] = @{owner='product-catalog';keys=@($added | Sort-Object);input=$applied.contextHash}
    }
    if ($result.Count -ne ($Inputs.Count - 1) -or -not $ownerKeys.Count -or
        (Get-ItlCatalogHash $beforeOwner) -cne (Get-ItlCatalogHash $afterOwner)) { return }
    $result[$ownerRelative] = @{owner='product-catalog';keys=@($ownerKeys | Sort-Object);input=$applied.contextHash}
    foreach ($relative in $result.Keys) {
        [pscustomobject]@{path=$relative;evidence=$result[$relative]}
    }
}

function New-ItlProductProjectRestoreRequests {
    param([object[]]$Requests)
    return @($Requests | ForEach-Object {
        $client=$_.client;$owner=$_.owner;$entries=Read-ItlClientMcpEntries -Client $client
        $preserve=@(Get-Vibecoding1cMcpObjectValue -Object $_ -Name 'preserveOwnedKeys' -Default @())
        $names=@(Get-ItlManagedMcpOwnerKeys -Client $client -Owner $owner | Where-Object {$_ -notin $preserve})
        $endpoints=@(foreach($name in $names){if($entries.Contains($name)){ConvertFrom-ItlCatalogClientEntry $name $entries[$name]}})
        $restoreEntries=[ordered]@{}
        foreach($name in $names){
            if(-not $entries.Contains($name)){continue}
            $native=[ordered]@{entry=$entries[$name]}
            $adapter=Get-ItlClientAdapter $client
            if($adapter.mcpFormat -eq 'toml'){
                $text=Read-Utf8Text -Path (Join-Path $script:ProjectRoot $adapter.mcpPath)
                $token='(?:'+[regex]::Escape((ConvertTo-Vibecoding1cMcpTomlString $name))+'|'+[regex]::Escape($name)+"|'"+[regex]::Escape($name)+"')"
                $native['tomlText']=(@([regex]::Matches($text,'(?ms)^\s*\[mcp_servers\.'+$token+'(?:\.[^\]]+)?\][^\r\n]*\r?\n.*?(?=^\s*\[|^# >>>|^# <<<|\z)')|ForEach-Object {$_.Value.TrimEnd()}) -join [Environment]::NewLine)
            }
            $restoreEntries[$name]=$native
        }
        $restore=[ordered]@{client=$client;owner=$owner;endpoints=$endpoints;preserveOwnedKeys=$preserve;restoreEntries=$restoreEntries}
        if ($owner -eq 'itl-code-mode') {
            $restore['codeMode']=Get-ItlCatalogField (Get-ItlCatalogField (Read-ItlManagedMcpState) 'codeMode') "$client/$owner"
        }
        [pscustomobject]$restore
    })
}

function Set-ItlProductProjectStepProof {
    param([object]$Proof,[string]$Client,[string]$Owner,[object]$Entries,[object]$Ownership=$null)
    $source=$Proof["$Client/$Owner"]
    if ($Owner -eq 'itl-code-mode') {
        if (!$Ownership) { $Ownership=Read-ItlManagedMcpState }
        $source['pointerHash']=Get-ItlCatalogHash (Get-ItlCatalogField (Get-ItlCatalogField $Ownership 'codeMode') "$Client/$Owner")
    }
    foreach($key in @(Get-ItlCatalogKeys $Proof)){
        $target=$Proof[$key]
        if($target.container -cne $source.container -or -not @($target.paths | Where-Object {$_ -in @($source.paths)}).Count){continue}
        foreach($name in @($target.names)){
            if($name -in @($source.names)){$target.signatures[$name]=Get-ItlMcpOwnedSemanticSignature -Container $Entries -Names @($name)}
        }
    }
}

function Get-ItlProductProjectSettingPlans {
    param([object]$Operation)
    foreach($kind in @('binding','selection')){
        $field=if($kind -eq 'binding'){'binding'}else{'privateSelection'}
        $plan=Get-ItlCatalogField $Operation $field
        if($plan -and $plan.enabled){$plan['kind']=$kind;Write-Output -NoEnumerate $plan}
    }
}

function Assert-ItlProductProjectNotCancelled {
    param([string]$OperationId)
    $cancel=Read-ItlProductProjectRecord cancel
    if($cancel -and $cancel.operationId -ceq $OperationId){throw [OperationCanceledException]::new('CATALOG_CANCEL_REQUESTED: completed writes remain owned; use catalog resume or restore.')}
}

function Invoke-ItlProductProjectClientApply {
    param([object]$Context,[object[]]$Requests,
        [ValidateSet('apply','resume','restore','cancel')][string]$Mode='apply',
        [AllowNull()][object]$DesiredBinding=$null,[switch]$BindProject,
        [object]$PrivateSelection=$null,[switch]$SavePrivateSelection,
        [object]$ExpectedInputStates=$null,[string]$ExpectedOwnerState='',
        [object[]]$ProofRequests=$null,[switch]$RestoreCompatibility,[object]$BindingRestoreFile=$null,
        [scriptblock]$OnClientPlanPrepared=$null)
    $operation=Read-ItlProductProjectRecord 'operation'
    if ($Mode -eq 'apply') {
        if ($operation -and $operation.status -notin @('completed','restored','cancelled')) { throw 'CATALOG_OPERATION_PENDING: use status/resume/restore on the pinned operation; latest tip cannot replace it.' }
        if(-not $Context -or -not $Context.catalogRevision){throw 'CATALOG_CONTEXT_REQUIRED: preview a validated pinned catalog context before apply.'}
        if($BindProject -and $null -ne $DesiredBinding){Assert-ItlProductProjectBindingValue $DesiredBinding}
        if($null -ne $ExpectedInputStates){
            $expected=ConvertTo-Vibecoding1cMcpHashtable $ExpectedInputStates
            foreach($path in $expected.Keys){if((Get-ItlMcpFileState $path) -cne $expected[$path]){throw 'CLIENT_MCP_PREVIEW_CHANGED: input changed after the decision; repeat preview before applying.'}}
        }
        if($ExpectedOwnerState -and (Get-ItlMcpFileState (Get-ItlManagedMcpStatePath)) -cne $ExpectedOwnerState){throw 'CLIENT_MCP_PREVIEW_CHANGED: ownership changed after the decision; repeat preview.'}
        $operation=[ordered]@{schemaVersion=1;projectRoot=$script:ProjectRoot;operationId=[guid]::NewGuid().ToString('N');status='planning';direction='forward';prepared=$false;context=$Context;requests=$Requests;restoreRequests=@();expectedProof=@{};beforeProof=@{};receipts=@();activeWrite=$null;beforeApplied=(Read-ItlProductProjectRecord 'applied');restoreCompatibility=$RestoreCompatibility.IsPresent}
        $beforeBinding=Get-ItlCatalogField (Read-ItlProductProjectConfig) 'productProject'
        $operation['binding']=[ordered]@{enabled=$BindProject.IsPresent;before=$beforeBinding;desired=$DesiredBinding;expected=$beforeBinding;active=$false;target=$null;restoreFile=$BindingRestoreFile}
        $beforeSelection=Read-ItlProductProjectSetting selection
        $operation['privateSelection']=[ordered]@{enabled=$SavePrivateSelection.IsPresent;before=$beforeSelection;desired=$PrivateSelection;expected=$beforeSelection;active=$false;target=$null}
        $operation['previewInputStates']=$(if($null -ne $ExpectedInputStates){ConvertTo-Vibecoding1cMcpHashtable $ExpectedInputStates}else{$null})
        $operation['previewOwnerState']=$ExpectedOwnerState
        if(@($Requests).Count -eq 0 -and $operation.beforeApplied){
            $operation.expectedProof=ConvertTo-ItlCatalogCanonicalValue $operation.beforeApplied.proof
            $operation.beforeProof=ConvertTo-ItlCatalogCanonicalValue $operation.beforeApplied.proof
        }
        if($null -ne $ProofRequests){
            $operation.expectedProof=Get-ItlProductProjectClientProof $ProofRequests;$operation.beforeProof=ConvertTo-ItlCatalogCanonicalValue $operation.expectedProof
            if(@($Requests).Count -eq 0){$operation.restoreRequests=@(New-ItlProductProjectRestoreRequests $ProofRequests)}
        }
    } elseif (-not $operation) { throw 'CATALOG_OPERATION_MISSING: preview a new operation; no client state was changed.' }
    if($Mode -eq 'cancel'){
        if(-not (Test-ItlProductProjectOperationUnwritten $operation)){$operation.status='partial';Write-ItlProductProjectRecord 'operation' $operation;return [pscustomobject]@{status='needs-recovery';operationId=$operation.operationId;continuation='Use catalog resume or restore; completed writes remain owned.'}}
        $operation.status='cancelled';Write-ItlProductProjectRecord 'operation' $operation
        return [pscustomobject]@{status='cancelled';operationId=$operation.operationId}
    }
    if($Mode -in @('resume','restore')){
        if($operation.status -eq 'completed' -and $Mode -eq 'resume'){
            $compatible=Get-ItlCatalogField $operation 'restoreCompatibility' $false
            # A completed plan is not evidence that its applied marker still
            # exists and is valid. Compatibility restore may intentionally
            # retain an older marker or remove it altogether.
            try{
                $applied=Read-ItlProductProjectRecord applied
                $expected=if($compatible){Get-ItlCatalogField (Get-ItlCatalogField $operation.beforeApplied 'compatibilityBaseline') 'applied'}else{@{operationId=$operation.operationId;catalogRevision=$operation.context.catalogRevision;contextHash=(Get-ItlCatalogHash $operation.context)}}
                if($expected){
                    if(-not $applied -or $applied.operationId -cne $expected.operationId -or $applied.catalogRevision -cne $expected.catalogRevision -or $applied.contextHash -cne $expected.contextHash){throw 'Applied marker does not match the completed operation outcome.'}
                }elseif($applied){throw 'Compatibility restore expected no applied marker.'}
            }catch{
                throw 'CATALOG_COMPLETED_RESUME_NEEDS_RESTORE: the completed operation has no matching valid applied context. No files were changed. Inspect -Action vibecoding1c-mcp-status -CatalogAction status, then use -Action vibecoding1c-mcp-select -CatalogAction restore on the saved operation and repeat the original command.'
            }
            return [pscustomobject]@{status=$(if($compatible){'compatible-restored'}else{'configured'});operationId=$operation.operationId;catalogRevision=$operation.context.catalogRevision}
        }
        if($operation.status -in @('cancelled','restored')){
            # Such an operation left the applied record as it found it, so its own
            # copy is that record. Client files are not involved.
            if($Mode -eq 'restore' -and (Test-ItlProductProjectRecordDamaged applied)){
                $retained=Move-ItlProductProjectRecordAside applied
                if($operation.beforeApplied){Write-ItlProductProjectRecord applied $operation.beforeApplied}
                return [pscustomobject]@{status='restored';operationId=$operation.operationId;retainedRecord=$retained;continuation='The applied catalog record was returned from the saved operation; client files were not changed. Repeat the original command.'}
            }
            return [pscustomobject]@{status=$operation.status;operationId=$operation.operationId}
        }
        # Forward resume retains the admitted preview. Restore has its own
        # receipt/settings checks below and a fresh writer preflight. A defer
        # can complete without a client set being prepared while its selection
        # write has already made the original forward preview obsolete.
        if(-not $operation.prepared -and $Mode -eq 'resume' -and $operation.direction -ne 'restore'){$ExpectedInputStates=Get-ItlCatalogField $operation 'previewInputStates';$ExpectedOwnerState=[string](Get-ItlCatalogField $operation 'previewOwnerState' '')}
        foreach($settingPlan in @(Get-ItlProductProjectSettingPlans $operation)){
            $current=Read-ItlProductProjectSetting $settingPlan.kind
            if((Get-ItlCatalogHash $current) -cne (Get-ItlCatalogHash $settingPlan.expected)){
                if(-not $settingPlan.active -or (Get-ItlCatalogHash $current) -cne (Get-ItlCatalogHash $settingPlan.target)){throw 'CATALOG_SETTING_CONFLICT: owned preferences are neither the durable input nor intended write; preserve them before resume/restore.'}
                $settingPlan.expected=$current;$settingPlan.active=$false
                Write-ItlProductProjectRecord operation $operation
            }
        }
        if($operation.activeWrite){
            $null=Confirm-ItlClientMcpPreparedWrite $operation.activeWrite
            Set-ItlProductProjectStepProof $operation.expectedProof $operation.activeWrite.client $operation.activeWrite.owner (Read-ItlClientMcpEntries $operation.activeWrite.client)
            $operation.receipts=@($operation.receipts)+@(@{client=$operation.activeWrite.client;owner=$operation.activeWrite.owner;reconciled=$true;direction=$operation.direction})
            $operation.activeWrite=$null
            Write-ItlProductProjectRecord 'operation' $operation
        }
        Assert-ItlProductProjectClientProof $operation.expectedProof
        $Context=$operation.context
        if($Mode -eq 'restore'){$operation.direction='restore'}
        $Requests=if($operation.direction -eq 'restore'){@($operation.restoreRequests)}else{@($operation.requests)}
        $Requests=@($Requests|Where-Object {$null -ne $_})
        $cancelPath=Get-ItlProductProjectPath cancel
        if(Test-Path -LiteralPath $cancelPath){Remove-Item -LiteralPath $cancelPath}
    }
    $prepared={
        param($preparedSet)
        if(-not $operation.prepared){
            $operation.requests=@($preparedSet.requests)
            $operation.restoreRequests=@(New-ItlProductProjectRestoreRequests $preparedSet.requests)
            $operation.expectedProof=ConvertTo-Vibecoding1cMcpHashtable (Get-ItlCatalogField $operation.beforeApplied 'proof' @{})
            $updatedProof=Get-ItlProductProjectClientProof $preparedSet.requests
            foreach($key in @(Get-ItlCatalogKeys $updatedProof)){$operation.expectedProof[$key]=$updatedProof[$key]}
            $operation['beforeProof']=ConvertTo-ItlCatalogCanonicalValue $operation.expectedProof
            $operation['inputStates']=ConvertTo-Vibecoding1cMcpHashtable $preparedSet.fileStates
            $operation.prepared=$true
        }else{Assert-ItlProductProjectClientProof $operation.expectedProof}
        $operation.status='applying';Write-ItlProductProjectRecord 'operation' $operation
        if ($null -ne $OnClientPlanPrepared) { & $OnClientPlanPrepared $preparedSet | Out-Null }
    }
    $beforeWrite={
        param($intent)
        Assert-ItlProductProjectNotCancelled $operation.operationId
        Assert-ItlProductProjectClientProof $operation.expectedProof
        $intent.beforeFiles=ConvertTo-Vibecoding1cMcpHashtable $intent.beforeFiles
        $operation.activeWrite=ConvertTo-ItlCatalogCanonicalValue $intent
        $afterProof=ConvertTo-ItlCatalogCanonicalValue $operation.expectedProof
        Set-ItlProductProjectStepProof $afterProof $intent.client $intent.owner $intent.plan.afterEntries $intent.plan.afterOwnership
        $operation['stepAfterProof']=$afterProof
        Write-ItlProductProjectRecord 'operation' $operation
    }
    $receipt={
        param($step)
        $operation.receipts=@($operation.receipts)+@(@{client=$step.client;owner=$step.owner;step=$step.step;path=$step.path;fileState=$step.fileStates[$step.path];ownerState=$step.ownerState})
        $operation.expectedProof=$operation.stepAfterProof
        $operation.activeWrite=$null
        $operation.status='partial';Write-ItlProductProjectRecord 'operation' $operation
    }
    try {
        $inputs=@(foreach($settingPlan in @(Get-ItlProductProjectSettingPlans $operation)){if($settingPlan.kind -eq 'binding'){$script:ConfigPath}else{Get-Vibecoding1cMcpSelectionPath}})
        $protectForward=($Mode -eq 'apply' -or -not $operation.prepared) -and -not (Get-ItlCatalogField $operation 'restoreCompatibility' $false)
        if (@($Requests).Count) {
            Write-ItlWorkflowMcpStepMarker 'apply-client-files'
            try {
                $null=Write-ItlClientMcpEndpointSet -Requests $Requests -AdditionalInputPaths $inputs -ExpectedInputStates $ExpectedInputStates -ExpectedOwnerState $ExpectedOwnerState -PreserveUserChanges:$protectForward -OnPrepared $prepared -OnBeforeWrite $beforeWrite -OnReceipt $receipt
            } finally { Write-ItlWorkflowMcpStepMarker 'apply-client-files' -End }
        }
        elseif($Mode -eq 'apply') { $operation.status='applying';Write-ItlProductProjectRecord 'operation' $operation }
        Write-ItlWorkflowMcpStepMarker 'verify-applied-entries'
        try { Assert-ItlProductProjectClientProof $operation.expectedProof }
        finally { Write-ItlWorkflowMcpStepMarker 'verify-applied-entries' -End }
        foreach($settingPlan in @(Get-ItlProductProjectSettingPlans $operation)){
            Assert-ItlProductProjectNotCancelled $operation.operationId
            $settingPlan.target=if($operation.direction -eq 'restore'){$settingPlan.before}else{$settingPlan.desired}
            $settingPlan.active=$true
            Write-ItlProductProjectRecord operation $operation
            $restoreFile=if($operation.direction -eq 'restore'){Get-ItlCatalogField $settingPlan 'fileReceipt'}else{Get-ItlCatalogField $settingPlan 'restoreFile'}
            $saveFileReceipt={
                param($fileReceipt)
                if(-not (Get-ItlCatalogField $settingPlan 'fileReceipt')){
                    $settingPlan['fileReceipt']=$fileReceipt
                    Write-ItlProductProjectRecord operation $operation
                }
            }
            Set-ItlProductProjectSetting -Kind $settingPlan.kind -Value $settingPlan.target -Expected $settingPlan.expected -RestoreFile $restoreFile -OnBeforeWrite $saveFileReceipt
            $settingPlan.expected=$settingPlan.target;$settingPlan.active=$false
            $operation.receipts=@($operation.receipts)+@(@{kind=$settingPlan.kind})
            Write-ItlProductProjectRecord operation $operation
        }
        if($operation.direction -eq 'restore'){
            Assert-ItlProductProjectClientProof $operation.beforeProof
            if($operation.beforeApplied){Write-ItlProductProjectRecord 'applied' $operation.beforeApplied}
            else { $path=Get-ItlProductProjectPath 'applied';if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path} }
            $operation.status='restored'
        }else{
            Assert-ItlProductProjectNotCancelled $operation.operationId
            $stage=if((Get-ItlCatalogField $Context 'configurationStage') -eq 'binding-only'){'binding-only'}else{'configured'}
            $applied=[ordered]@{schemaVersion=1;projectRoot=$script:ProjectRoot;operationId=$operation.operationId;catalogRevision=$Context.catalogRevision;context=$Context;proof=$operation.expectedProof;configurationState=$stage;activeClientContext='unverified';contextHash=(Get-ItlCatalogHash $Context)}
            $baseline=Get-ItlCatalogField $operation.beforeApplied 'compatibilityBaseline'
            if(-not $baseline){$baseline=@{requests=$operation.restoreRequests;binding=(Get-ItlCatalogField (Get-ItlCatalogField $operation 'binding') 'before');bindingFile=(Get-ItlCatalogField (Get-ItlCatalogField $operation 'binding') 'fileReceipt');selection=(Get-ItlCatalogField (Get-ItlCatalogField $operation 'privateSelection') 'before');applied=$operation.beforeApplied}}
            $applied['compatibilityBaseline']=$baseline
            if(Get-Command Get-ItlProductProjectNoOpInputs -ErrorAction SilentlyContinue){$applied['noOpInputs']=Get-ItlProductProjectNoOpInputs $operation.expectedProof -IncludeClientSurfaces:([bool](Get-ItlCatalogField $Context 'catalogIncludesClientSurfaces' $false))}
            if(Get-ItlCatalogField $operation 'restoreCompatibility' $false){
                $original=Get-ItlCatalogField $baseline 'applied'
                if($original){Write-ItlProductProjectRecord applied $original}
                else{$path=Get-ItlProductProjectPath applied;if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path}}
            }else{Write-ItlProductProjectRecord 'applied' $applied}
            $operation.status='completed'
        }
        Write-ItlProductProjectRecord 'operation' $operation
        return [pscustomobject]@{status=$(if($operation.direction -eq 'restore'){'restored'}elseif(Get-ItlCatalogField $operation 'restoreCompatibility' $false){'compatible-restored'}else{'configured'});operationId=$operation.operationId;catalogRevision=$Context.catalogRevision;activeClientContext='unverified'}
    } catch {
        $operation.status=if(-not (Test-ItlProductProjectOperationUnwritten $operation)){'partial'}elseif($_.Exception -is [OperationCanceledException]){'cancelled'}else{'prepared'}
        Write-ItlProductProjectRecord 'operation' $operation
        throw
    }
}

function Invoke-ItlProductProjectCompatibilityRestore {
    $operation=Read-ItlProductProjectRecord operation
    if($operation -and $operation.status -notin @('completed','restored','cancelled')){throw 'CATALOG_OPERATION_PENDING: finish pinned resume/restore before requesting compatibility restore.'}
    $applied=Read-ItlProductProjectRecord applied
    $baseline=Get-ItlCatalogField $applied 'compatibilityBaseline'
    if(-not $baseline -or (Get-ItlCatalogField $baseline 'binding')){throw 'CATALOG_COMPAT_BASELINE_UNAVAILABLE: retain the current compatible helper and binding; no proven pre-association baseline is available for a managed downgrade.'}
    $requests=@(ConvertTo-Vibecoding1cMcpArray (Get-ItlCatalogField $baseline 'requests' @()))
    $keys=@($requests|ForEach-Object {"$($_.client)/$($_.owner)"})
    foreach($key in @(Get-ItlCatalogKeys $applied.proof)){
        if($key -notin $keys){$proof=$applied.proof[$key];$requests+=@(@{client=$proof.client;owner=$proof.owner;endpoints=@()})}
    }
    $inputs=[ordered]@{}
    foreach($path in @($script:ConfigPath,(Get-Vibecoding1cMcpSelectionPath))+@($requests|ForEach-Object {Get-ItlClientMcpConfigPaths $_.client})){$inputs[$path]=Get-ItlMcpFileState $path}
    $ownerState=Get-ItlMcpFileState (Get-ItlManagedMcpStatePath)
    Assert-ItlProductProjectClientProof $applied.proof
    $result=Invoke-ItlProductProjectClientApply -Context $applied.context -Requests $requests -BindProject -DesiredBinding (Get-ItlCatalogField $baseline 'binding') -SavePrivateSelection -PrivateSelection (Get-ItlCatalogField $baseline 'selection') -ExpectedInputStates $inputs -ExpectedOwnerState $ownerState -RestoreCompatibility -BindingRestoreFile (Get-ItlCatalogField $baseline 'bindingFile')
    return [pscustomobject]@{status='compatible-restored';operationId=$result.operationId;activeClientContext='unverified';continuation='Repeat the original update-workflow; reload the client and verify active tools separately.'}
}

function Get-ItlProductProjectRecordProblem {
    param([string]$Kind)
    try{$null=Read-ItlProductProjectRecord $Kind;return ''}catch{
        if($_.Exception.Message -notlike 'CATALOG_LOCAL_RECORD_*'){throw}
        return $_.Exception.Message
    }
}

function Test-ItlProductProjectRecordDamaged {
    # Only content that proves its own damage. A record of another root or a
    # newer schema, and a failed root check, are never set aside.
    param([string]$Kind)
    $problem=Get-ItlProductProjectRecordProblem $Kind
    return $problem -like 'CATALOG_LOCAL_RECORD_DAMAGED:*' -or $problem -like '*(applied context/hash/revision is invalid)*'
}

function Move-ItlProductProjectRecordAside {
    param([string]$Kind)
    $path=Get-ItlProductProjectPath $Kind
    $retained=$path.Substring(0,$path.Length-5)+'.set-aside-'+[DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')+'.json'
    [IO.File]::Move($path,$retained)
    return $retained
}

function Test-ItlProductProjectOperationUnwritten {
    param([object]$Operation)
    return -not @($Operation.receipts).Count -and -not $Operation.activeWrite -and -not @(Get-ItlProductProjectSettingPlans $Operation|Where-Object active).Count
}

function Invoke-ItlProductProjectCancel {
    $idle=[pscustomobject]@{status='idle';cancellationRequested=$false}
    $setAside=''
    $operation=$null
    if(Test-ItlProductProjectRecordDamaged operation){$setAside='operation'}else{
        $operation=Read-ItlProductProjectRecord operation
        if(-not $operation -or $operation.status -in @('completed','restored','cancelled')){
            if(-not (Test-ItlProductProjectRecordDamaged applied)){return $idle}
            $setAside='applied'
        }else{
            # A running operation sees the marker before its next write.
            Write-ItlProductProjectRecord cancel @{schemaVersion=1;projectRoot=$script:ProjectRoot;operationId=$operation.operationId}
        }
    }
    $requested=[pscustomobject]@{status='cancel-requested';operationId=$(if($operation){$operation.operationId}else{$null});continuation='The current write may complete. Use -Action vibecoding1c-mcp-select -CatalogAction resume or restore after it stops.'}
    # Every catalog writer runs under this lock. While it is held only the
    # request is left; nothing is waited for and the writer is not disturbed.
    $lockPath=Get-Agent1cLifecycleLockPath -WorktreePath $script:ProjectRoot
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $lockPath))
    try{$handle=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)}catch{
        if(($_.Exception.GetBaseException().HResult -band 0xffff) -notin @(32,33)){throw}
        if($setAside){throw 'CATALOG_OPERATION_BUSY: another ITL operation of this worktree is running. Repeat -CatalogAction cancel after it finishes; nothing was changed.'}
        return $requested
    }
    try{
        if($setAside){
            # The last writer may have finished with a good record meanwhile.
            if(-not (Test-ItlProductProjectRecordDamaged $setAside)){return $idle}
            $retained=Move-ItlProductProjectRecordAside $setAside
            return [pscustomobject]@{status='record-set-aside';operationId=$null;retainedRecord=$retained;continuation="The damaged $setAside record is kept in retainedRecord; client files were not changed. Repeat the original command. If it reports changed client settings, choose -CatalogDecision keep-local or registry."}
        }
        $operation=Read-ItlProductProjectRecord operation
        if($operation.status -in @('completed','restored','cancelled')){return $idle}
        if(-not (Test-ItlProductProjectOperationUnwritten $operation)){return $requested}
        $result=Invoke-ItlProductProjectClientApply -Mode cancel
        return [pscustomobject]@{status=$result.status;operationId=$result.operationId;continuation='The operation had written nothing and is closed; client files were not changed. Repeat the original command. If it reports the same conflict, first run -Action vibecoding1c-mcp-select -CatalogAction sync -CatalogDecision keep-local (keeps the current client settings) or registry.'}
    }finally{$handle.Dispose()}
}

function Invoke-ItlProductProjectRecovery {
    param([ValidateSet('status','resume','restore','cancel','restore-compatible')][string]$Mode='status')
    if($Mode -eq 'restore-compatible'){return Invoke-ItlProductProjectCompatibilityRestore}
    if($Mode -in @('resume','restore')){return Invoke-ItlProductProjectClientApply -Mode $Mode}
    if($Mode -eq 'cancel'){return Invoke-ItlProductProjectCancel}
    $recordError='';$recordProblems=@()
    try{$operation=Read-ItlProductProjectRecord operation}catch{$operation=$null;$recordError='invalid-operation';$recordProblems+=$_.Exception.Message}
    try{$applied=Read-ItlProductProjectRecord applied}catch{$applied=$null;$recordError+=' invalid-applied';$recordProblems+=$_.Exception.Message}
    $unwritten=$operation -and $operation.status -notin @('completed','restored','cancelled') -and (Test-ItlProductProjectOperationUnwritten $operation)
    # A damaged operation is set aside first: restore needs a readable one.
    $continuation=if($recordError -like 'invalid-operation*' -or ($recordError -and -not $operation)){'Use -Action vibecoding1c-mcp-select -CatalogAction cancel: it sets the damaged record aside without changing client files. Then repeat the original command.'}
        elseif($recordError){'Use -Action vibecoding1c-mcp-select -CatalogAction restore: the saved operation holds a copy of the applied record. If restore is refused, cancel sets the damaged record aside without changing client files. Then repeat the original command.'}
        elseif($unwritten){'Use -Action vibecoding1c-mcp-select -CatalogAction resume, or cancel: this operation has written nothing. Status is read-only and never refreshes the catalog.'}
        else{'Use -Action vibecoding1c-mcp-select -CatalogAction resume|restore; status is read-only and never refreshes the catalog.'}
    return [pscustomobject]@{
        status=$(if($recordError){$recordError.Trim()}elseif($operation){$operation.status}else{'unbound'})
        operationId=$(if($operation){$operation.operationId}else{$null})
        catalogRevision=$(if($operation){$operation.context.catalogRevision}elseif($applied){$applied.catalogRevision}else{$null})
        completedWrites=$(if($operation){@($operation.receipts).Count}else{0})
        pendingWrite=$(if($operation){$null -ne $operation.activeWrite -or @(Get-ItlProductProjectSettingPlans $operation|Where-Object active).Count -gt 0}else{$false})
        activeClientContext='unverified'
        recordProblems=$recordProblems
        continuation=$continuation
    }
}
