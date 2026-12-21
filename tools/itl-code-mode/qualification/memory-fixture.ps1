[CmdletBinding()]
param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][int]$Port, [switch]$Rotate)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$root=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$base=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../build'))+[IO.Path]::DirectorySeparatorChar
if(-not ([IO.Path]::GetFullPath($Directory)).StartsWith($base,[StringComparison]::OrdinalIgnoreCase)){throw 'Use a private stand inside the component build directory.'}
$script:Agent1cScriptRoot=Join-Path $root '.agents/skills/1c-workflow/scripts'
foreach($leaf in @('runtime-values','core','vanessa','vibecoding1c-mcp','product-catalog','memory','memory-context','lifecycle')){
    . (Join-Path $script:Agent1cScriptRoot "lib/agent-1c.$leaf.ps1")
}
$script:ProjectRoot=Join-Path $Directory 'project'
$env:VIBECODING1C_MCP_LOCAL_HOME=Join-Path $Directory 'private'
$binding=Get-ItlMemoryPath binding $script:ProjectRoot
$cycle=[guid]::NewGuid().ToString()
function Write-FixtureCycle($Identity) {
    $record=@{memoryCycle=@{current=$cycle;reserved='';workspaceId=$Identity.workspaceId};mainWorktreePath=''}
    Write-Utf8TextAtomic (Join-Path $script:ProjectRoot 'cycle.json') ($record | ConvertTo-Json)
}
if($Rotate){
    $b=Read-ItlMemoryJson $binding
    Write-FixtureCycle $b.identity
    Sync-ItlMemoryContext
    if((Read-ItlMemoryJson $binding).bindingId -eq $b.bindingId){throw 'Cycle rotation failed.'}
    return
}
if(Test-Path -LiteralPath $script:ProjectRoot){throw 'Fixture requires a fresh project.'}
[void][IO.Directory]::CreateDirectory((Join-Path $script:ProjectRoot '.agent-1c'))
[void][IO.Directory]::CreateDirectory((Join-Path $script:ProjectRoot '.cursor/rules'))
$relative='.cursor/rules/project-memory.mdc'
$policy=Join-Path $script:ProjectRoot $relative
Copy-Item -LiteralPath (Join-Path $root 'tests/fixtures/scoped-memory/project-memory.md') -Destination $policy
$contract=Read-ItlMemoryJson (Join-Path $script:Agent1cScriptRoot '../assets/scoped-memory-policy.json')
$manifest=@{tools=@('cursor');files=@{}}
$manifest.files[$relative]=@{source='content/rules/project-memory.md';installedHash=(Get-FileHash -LiteralPath $policy -Algorithm SHA256).Hash.ToLowerInvariant();userModified=$false}
Write-Utf8TextAtomic (Join-Path $script:ProjectRoot '.ai-rules.json') ($manifest|ConvertTo-Json -Depth 12)
Write-Utf8TextAtomic (Join-Path $script:ProjectRoot '.agent-1c/dependency-lock.json') (@{schemaVersion=1;dependencies=@{aiRules1c=@{commit=$contract.rulesCandidateCommit}}}|ConvertTo-Json -Depth 10)
$identity=Get-ItlMemoryWorkspace $script:ProjectRoot 'ordinary-user'
$context=@{projectId='sample';productId='prof';catalogRevision='test';knowledgeHash='knowledge';projectContext=@{customized=$true};knowledgeContext=@{productReadCandidates=@('corp');knowledgeAreas=@();conditionValues=@{};productVersion='5.0'}}
$provider=@{instanceId='fixture';organizationId='org';url="http://127.0.0.1:$Port/";credentialFile=(Join-Path $env:VIBECODING1C_MCP_LOCAL_HOME 'credential.json')}
Write-Utf8TextAtomic $provider.credentialFile '{"apiKey":"fixture"}'
$b=[ordered]@{
    schemaVersion=1;capability='scoped-cognee-memory-v1';mode='enabled';bindingId='fixture'
    projectRoot=$script:ProjectRoot;cycleStatePath=(Join-Path $script:ProjectRoot 'cycle.json')
    appliedPath=(Join-Path $script:ProjectRoot 'applied.json');cycleId=$cycle
    registryContextHash=(Get-ItlCatalogHash $context);context=$context;identity=$identity;provider=$provider
    policyProofs=@{cursor=(Get-ItlMemoryPolicyProof $policy $script:ProjectRoot)}
    memoryProjection=@{knowledgeAreas=@{};composition=@();snapshot=@{relations=@{relations=@()}}}
}
$provider.datasets=@(Get-ItlMemoryPrivateScopes $b)+@(@{scopeKind='product';scopeId='corp';label='itl_product_corp'},@{scopeKind='project';scopeId='sample';label='itl_project_sample'},@{scopeKind='organization';scopeId='org';label='itl_org_org'})
foreach($row in $provider.datasets){
    $row.datasetId=[guid]::NewGuid().ToString()
    $row.ownerId='ordinary-user'
    $row.permissions=@('read','write')
    $row.admitted=$true
}
Write-FixtureCycle $identity
Write-Utf8TextAtomic $b.appliedPath (@{context=$context;contextHash=$b.registryContextHash}|ConvertTo-Json -Depth 20)
$null=Update-ItlMemoryJson $binding {param($old) return $b}
$endpoint=Get-ItlMemoryClientEndpoint -Client 'cursor' -NoEnroll
if(-not $endpoint){throw 'The memory owner did not grant the fixture endpoint.'}
$endpoint.command=(Get-Command powershell.exe).Source
$endpoint | ConvertTo-Json -Depth 8 -Compress
