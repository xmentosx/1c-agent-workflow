[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$BindingPath,[Parameter(Mandatory=$true)][string]$Client)
Set-StrictMode -Version 2
$ErrorActionPreference='Stop';$ProgressPreference='SilentlyContinue'
[Console]::InputEncoding=[Text.UTF8Encoding]::new($false,$true)
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
# Native clients can inherit a PowerShell 7 module path. Policy hash checks
# require the utility functions from this process's own PowerShell runtime.
Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop
foreach($leaf in @('agent-1c.core.ps1','agent-1c.vibecoding1c-mcp.ps1','agent-1c.product-catalog.ps1','agent-1c.memory.ps1','agent-1c.memory-context.ps1')){. (Join-Path $PSScriptRoot ('lib/'+$leaf))}
$binding=Read-ItlMemoryJson $BindingPath
if(-not $binding -or [IO.Path]::GetFullPath($BindingPath) -ine [IO.Path]::GetFullPath((Get-ItlMemoryPath binding $binding.projectRoot))){throw 'MEMORY_BINDING_PATH: use the existing owner-provided private locator.'}
$script:ProjectRoot=$binding.projectRoot
if($binding.mode -eq 'enabled' -and -not (Test-ItlMemoryIdentityComplete $binding.identity)){
    # A binding written by the previous workflow: its owner extends it once,
    # whichever of update-workflow and this first new server comes first.
    try{Sync-ItlMemoryContext -Context $null;$extended=Read-ItlMemoryJson $BindingPath;if($extended){$binding=$extended}}catch{}
}
# One journal session per server process. The two values below live only in
# this process: the context change still to be reported, and the hold on the
# first write after a task cycle or project change.
$recentCards=[ordered]@{}
$maintenance=@{};$settledDrafts=@()
$sessionId=[guid]::NewGuid().ToString('N');$contextNotice=$null;$writeHold=$false
$tools=@(
    @{name='remember';description='After corrections or rejected approaches save only a reusable decision or confirmed lesson in the same turn. Keep permissions for one action and predictions in context until verified. One fact up to 600 characters with why, conditions and version. Never save progress, runs, SHAs, line numbers or facts already in code, specs or test results. Checkpoint progress. Choose dataset_name by future audience and lifetime: project for recurring project knowledge (use a listed applicability.knowledgeArea for product routing), organization across products, workplace for lasting personal practices, host for machine facts, task only for a permission or exception of this cycle, or a user decision that has no specification or decision record yet. Write a task decision into its specification or decision record instead of a note. Use status=verified for confirmed facts with evidence; candidate is only an unproven hypothesis and recall never returns it. Standing requires a rule with {source:"user",reference:"chat <date>",quote:"exact user words"}. Correct in source.dataset or routedTo with full note_id and data_id from the recall card. Keep the note_id of an unsent pending draft. Reconcile uncertain IDs exactly.';inputSchema=@{type='object';properties=@{data=@{type='string';maxLength=16384};dataset_name=@{type='string';description='project, organization, workplace, host or task.'};note_id=@{type='string'};data_id=@{type='string'};status=@{type='string';enum=@('candidate','verified','standing');description='Terms, decisions and handoffs use verified. Standing: explicit ongoing user requirement for agent behavior at session start, max 400 characters.'};title=@{type='string';maxLength=80;description='State the claim. Defaults to the first sentence.'};applicability=@{type='object';description='knowledgeArea: listed area when the fact holds for the base product. incidentKey CODE@owner and incidentGeneration for an ITL defect workaround.'};evidence=@{type='array';items=@{type='object'}};source=@{type='string'};revision=@{type='string'}};required=@('data');additionalProperties=$false}},
    @{name='recall';description='Before designing or first editing a 1C topic (including direct fixes or mid-chat connection), search unless already covered in this chat (even empty). Search new areas/objects or gaps, by tool/action before tests or stand setup and by symptom before retrying. One topic per query. Scope datasets if known, omit for union. project_id alone for one admitted reference project. CHUNKS for meaning (falls back to words by itself), CHUNKS_LEXICAL for one exact code. Cards below the relevance threshold are omitted; no card is not proof of absence. Verify fixes in branch. On temporary failure read exact status or retry once if needed, then continue and report the gap. Coverage may be partial.';inputSchema=@{type='object';properties=@{query=@{type='string';maxLength=4096};datasets=@{type='array';items=@{type='string'}};project_id=@{type='string'};search_type=@{type='string';enum=@('CHUNKS','CHUNKS_LEXICAL')};top_k=@{type='integer';minimum=1;maximum=8}};required=@('query');additionalProperties=$false}},
    @{name='memory_status';description='Call once at session start and after a contextChanged notice for pending, standing and index. scopeKind=dataset_name. See readState and serverCoverage. local_only=true works offline. Reconcile by dataset_name and note_id or data_id. Checkpoint goal, constraints, next step and proofs. Report applied_data_ids alone for recall cards that changed your action.';inputSchema=@{type='object';properties=@{dataset_name=@{type='string'};note_id=@{type='string'};data_id=@{type='string'};local_only=@{type='boolean'};history=@{type='boolean'};checkpoint=@{type='object'};applied_data_ids=@{type='array';items=@{type='string'};maxItems=8}};additionalProperties=$false}},
    @{name='retire_note';description='When outdated or contradicts a checked source, retire by source.dataset, full note_id and data_id with native rights. note_id alone discards an own unsent pending draft with audit. Never deletes a dataset.';inputSchema=@{type='object';properties=@{dataset_name=@{type='string'};note_id=@{type='string'};data_id=@{type='string'};knowledge_area=@{type='string'}};required=@('note_id');additionalProperties=$false}}
)
while($null -ne ($line=[Console]::ReadLine())){
    $message=$null;$calledTool='';$serverReached=$false;$recallWatch=$null;$recallBudget=$null;$trace=[ordered]@{}
    try{
        if([Text.Encoding]::UTF8.GetByteCount($line) -gt 65536){throw 'MEMORY_REQUEST_TOO_LARGE'}
        # A .NET client whose console input is UTF-8 prefixes its first line
        # with a byte order mark.
        $line=$line.TrimStart([char]0xFEFF)
        $message=ConvertTo-ItlCatalogCanonicalValue ($line|ConvertFrom-Json -ErrorAction Stop)
        if(-not $message.Contains('id')){continue}
        $result=$null
        switch([string]$message.method){
            'initialize' {$result=@{protocolVersion='2025-03-26';serverInfo=@{name='itl-scoped-cognee';version='1'};capabilities=@{tools=@{}};instructions='Seven logical areas, one write, one union recall. Call memory_status first. If connected mid-task, recall the 1C topic before the next related edit or check unless already covered (even empty). Use remember for durable lessons even in older Claude chats mentioning personal memory. Confirm writes by receipt.'}}
            'ping' {$result=@{}}
            'tools/list' {$result=@{tools=$tools}}
            'tools/call' {
                $name=[string]$message.params.name
                $tool=@($tools|Where-Object name -CEQ $name)
                if($tool.Count -ne 1){throw 'MEMORY_TOOL_UNKNOWN'}
                $calledTool=$name
                if($name -ceq 'recall'){$recallWatch=[Diagnostics.Stopwatch]::StartNew()}
                # The binding owner may have updated the record since the last
                # call: follow it instead of refusing until a client reload.
                $live=Resolve-ItlMemoryLiveBinding $binding (Read-ItlMemoryJson $BindingPath)
                $binding=$live.binding
                if($live.contextChanged){$recentCards.Clear();$contextNotice=$live.contextChanged;if($live.holdWrites){$writeHold=$true}}
                $proof=Get-ItlCatalogField $binding.policyProofs $Client
                if(-not $proof){throw 'MEMORY_POLICY_UNQUALIFIED'}
                $null=Get-ItlMemoryPolicyProof $proof.path $binding.projectRoot $Client
                $arguments=Get-ItlCatalogField $message.params 'arguments' @{}
                $accepted=@(Get-ItlCatalogKeys $tool[0].inputSchema.properties)
                $unknown=@(Get-ItlCatalogKeys $arguments|Where-Object {$_ -cnotin $accepted})
                # PM5 2026-11: agents sent fact, content, text or note for data and
                # could not tell which key the bare code meant.
                if($unknown.Count){throw "MEMORY_ARGUMENT_UNKNOWN: $name has no argument $($unknown -join ', '); it accepts $($accepted -join ', ')."}
                $requiredKeys=Get-ItlCatalogField $tool[0].inputSchema 'required' @()
                foreach($key in $requiredKeys){if(-not (Get-ItlCatalogField $arguments $key)){throw 'MEMORY_ARGUMENT_REQUIRED'}}
                $evidence=Get-ItlCatalogField $arguments 'evidence' @()
                # Destinations name a scope kind; every tool resolves it to this
                # copy's exact dataset label before its owner sees the name.
                $requestedDatasets=Resolve-ItlMemoryRequestedDatasets $binding $arguments
                $datasetName=Resolve-ItlMemoryDatasetName $binding ([string](Get-ItlCatalogField $arguments 'dataset_name' ''))
                $held='MEMORY_CONTEXT_CHANGED: the task cycle or project changed under this session, so nothing was written. Call memory_status, then repeat the write only if it belongs to the new context.'
                $value=switch($name){
                    # A held remember still saves its private pending source.
                    'remember' {Invoke-ItlMemoryRemember $binding ([string]$arguments.data) $datasetName ([string](Get-ItlCatalogField $arguments 'note_id' '')) (Get-ItlCatalogField $arguments 'applicability' @{}) $evidence ([string](Get-ItlCatalogField $arguments 'status' 'candidate')) ([string](Get-ItlCatalogField $arguments 'source' '')) ([string](Get-ItlCatalogField $arguments 'revision' '')) ([string](Get-ItlCatalogField $arguments 'data_id' '')) -Title ([string](Get-ItlCatalogField $arguments 'title' '')) -ContextHold:$writeHold}
                    'recall' {
                        $recallBudget=[DateTime]::UtcNow.AddSeconds(20)
                        $selector=@{}
                        $argumentKeys=@(Get-ItlCatalogKeys $arguments)
                        if($argumentKeys -ccontains 'project_id'){
                            if($argumentKeys -ccontains 'datasets'){throw 'MEMORY_ARGUMENT_INVALID: use one registry project_id without datasets.'}
                            $selector['ReferenceProjectId']=Get-ItlCatalogField $arguments 'project_id'
                        }
                        Invoke-ItlMemoryRecall $binding ([string]$arguments.query) $requestedDatasets ([int](Get-ItlCatalogField $arguments 'top_k' 8)) -SearchType ([string](Get-ItlCatalogField $arguments 'search_type' 'CHUNKS')) -Trace $trace -DeadlineUtc $recallBudget @selector
                    }
                    'memory_status' {
                        if($arguments.Contains('applied_data_ids')){
                            if(@(Get-ItlCatalogKeys $arguments).Count -ne 1){throw 'MEMORY_ARGUMENT_INVALID: supply applied_data_ids alone.'}
                            Register-ItlMemoryApplication $recentCards $arguments.applied_data_ids
                        }elseif(Get-ItlCatalogField $arguments 'checkpoint'){
                            if($writeHold){throw $held}
                            Assert-ItlMemoryBindingCurrent $binding;Invoke-ItlMemorySetup checkpoint -Checkpoint $arguments.checkpoint
                        }else{
                            Invoke-ItlMemoryStatus $binding $datasetName ([string](Get-ItlCatalogField $arguments 'note_id' '')) ([string](Get-ItlCatalogField $arguments 'data_id' '')) -LocalOnly:([bool](Get-ItlCatalogField $arguments 'local_only' $false)) -History:([bool](Get-ItlCatalogField $arguments 'history' $false))
                            $writeHold=$false
                        }
                    }
                    'retire_note' {
                        if($writeHold){throw $held}
                        Invoke-ItlMemoryRetire $binding $datasetName ([string]$arguments.note_id) ([string](Get-ItlCatalogField $arguments 'knowledge_area' '')) ([string](Get-ItlCatalogField $arguments 'data_id' ''))
                    }
                }
                if($name -ceq 'remember' -and $value.state -ceq 'durable' -and (Get-ItlCatalogField $value 'operation') -ceq 'saved'){
                    $similar=@(Get-ItlMemorySimilarNotes $binding ([string]$value.dataId) ([string](Get-ItlCatalogField $arguments 'title' '')) ([string]$arguments.data))
                    if($similar.Count){$value['similarNotes']=$similar;$value['similarAction']='Very close saved notes. If one states the same fact, update that one by its IDs and retire_note this new one.'}
                }
                $serverReached=switch($name){
                    'remember' {$value.state -ceq 'durable'}
                    'recall' {$value.coverage -cne 'unavailable' -and -not (Get-ItlCatalogField $value 'searchFallback')}
                    'memory_status' {[string](Get-ItlCatalogField $value 'serverCoverage' 'unavailable') -notlike 'unavailable*'}
                    default {$false}
                }
                if($settledDrafts.Count -and $value -is [Collections.IDictionary]){$value['settledDrafts']=@($settledDrafts);$settledDrafts=@()}
                if($contextNotice -and $value -is [Collections.IDictionary]){$value['contextChanged']=$contextNotice;$contextNotice=$null}
                if($recallWatch){
                    $trace['elapsedMs']=$recallWatch.ElapsedMilliseconds
                    foreach($card in $value.cards){
                        $id=[string]$card.source.dataId
                        $applied=[bool]$recentCards[$id]
                        $recentCards.Remove($id)
                        $recentCards[$id]=$applied
                        if($recentCards.Count -gt 64){$recentCards.RemoveAt(0)}
                    }
                }
                Add-ItlMemoryUsage $binding $name $sessionId 'ok' $value $trace
                $writeRejected=$name -ceq 'remember' -and $value.state -ceq 'rejected'
                $result=@{content=@(@{type='text';text=(ConvertTo-Json -InputObject $value -Depth 40 -Compress)});isError=$writeRejected}
            }
            default {throw 'MEMORY_METHOD_UNKNOWN'}
        }
        [Console]::WriteLine((ConvertTo-Json -InputObject @{jsonrpc='2.0';id=$message.id;result=$result} -Depth 60 -Compress))
        # The answer is out: use the pause before the next request for one step
        # of unfinished work, while the server is known to answer.
        if($serverReached -and -not $writeHold){
            $draft=Invoke-ItlMemoryMaintenance $binding $maintenance
            if($draft){
                Add-ItlMemoryUsage $binding 'draft' $sessionId 'ok' $draft
                if($draft.state -ceq 'durable'){$settledDrafts+=,$draft}
            }
        }
    }catch{
        $text=[string]$_.Exception.Message
        $errorCode=($text -split ':')[0]
        $continuation='Retain private pending/receipts. Check memory_status or existing catalog/lifecycle recovery; do not widen scope or replay an uncertain write.'
        # Owner messages are fixed texts naming the way forward; anything else
        # stays behind the generic code.
        if($errorCode -cmatch '^MEMORY_[A-Z_]+$'){$detail=$text.Substring($errorCode.Length).TrimStart(':',' ');if($detail){$continuation=$detail}}
        else{
            # The client log keeps the unexpected cause; the model sees the code.
            [Console]::Error.WriteLine(('itl-scoped-cognee: '+$_.Exception.GetType().Name+': '+$text.Substring(0,[Math]::Min(300,$text.Length))+' @ '+(@($_.ScriptStackTrace -split "`n")[0])))
            $errorCode='MEMORY_OPERATION_UNCONFIRMED';$text=$errorCode
        }
        if($recallWatch){
            $trace['elapsedMs']=$recallWatch.ElapsedMilliseconds
            if(-not $trace.Contains('failureStage')){$trace['failureStage']='validation'}
            if($errorCode -in @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED')){
                $timedOut=$errorCode -eq 'MEMORY_DEADLINE' -or $text -ceq 'MEMORY_TRANSPORT_UNCONFIRMED: deadline'
                $reason=if($timedOut){'The search in this turn timed out.'}else{'This call ended with a transport failure.'}
                $continuation="$reason $(Get-ItlMemoryRecallRetryGuidance) A known original can be read with memory_status(dataset_name, data_id)."
                $trace['failureKind']=if($timedOut){'operation_deadline'}else{'transport'}
            }
        }
        if($calledTool){Add-ItlMemoryUsage $binding $calledTool $sessionId $text -Trace $trace}
        $data=@{continuation=$continuation}
        if($contextNotice){$data['contextChanged']=$contextNotice}
        $id=if($message -and $message.Contains('id')){$message.id}else{$null}
        $errorDetail=@{code=-32000;message=$errorCode;data=$data}
        if(($calledTool -and $errorCode -ceq 'MEMORY_ARGUMENT_UNKNOWN') -or
           ($calledTool -eq 'remember' -and $errorCode -in @('MEMORY_DESTINATION_REQUIRED','MEMORY_EVIDENCE_REQUIRED','MEMORY_PENDING_CONFLICT','MEMORY_STANDING_TOO_LONG','MEMORY_STANDING_LIMIT','MEMORY_NOTE_TOO_LONG','MEMORY_NOTE_INVALID','MEMORY_CONDITION_UNKNOWN','MEMORY_EXACT_SOURCE_REQUIRED','MEMORY_AREA_MISMATCH','MEMORY_NOTE_ID_MISMATCH','MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED','MEMORY_DATASET_UNAVAILABLE','MEMORY_SOURCE_UNAVAILABLE')) -or
           ($calledTool -eq 'recall' -and $errorCode -in @('MEMORY_DEADLINE','MEMORY_TRANSPORT_UNCONFIRMED'))){
            # Tool failures carry their recovery in visible content even on clients that hide JSON-RPC error.data.
            $reply=@{result=@{isError=$true;content=@(@{type='text';text=($errorDetail|ConvertTo-Json -Depth 8 -Compress)})}}
        }else{$reply=@{error=$errorDetail}}
        $reply['jsonrpc']='2.0';$reply['id']=$id
        [Console]::WriteLine(($reply|ConvertTo-Json -Depth 10 -Compress))
    }
}
