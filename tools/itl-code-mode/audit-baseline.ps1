[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Fork,
    [ValidatePattern('^[0-9a-f]{40}$')][string]$Candidate,
    [string]$SnapshotPath
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$lib = Join-Path $root '.agents/skills/1c-workflow/scripts/lib'
. (Join-Path $lib 'agent-1c.product-catalog.ps1')
. (Join-Path $lib 'agent-1c.product-source-evidence.ps1')

# Use the actual comparison function with two otherwise identical native envelopes.
$endpoint = 'https://code.example.invalid/mcp'
$binding = @{endpointIntents=@{code=@{url=$endpoint}}}
function Test-BaselineObservation([string]$ServerName) {
    $proof = @{
        checkedAt='2026-12-14T00:00:00Z'; endpoint=$endpoint; transport='native-client'
        client=@{serverName=$ServerName;sessionId='s';requestIds=@(7);loadedEndpoint=$endpoint}
        read=@{
            sessionId='s'
            request=@{id=7;method='mcpServer/tool/call';params=@{threadId='s';server=$ServerName;tool='search_function';arguments=@{}}}
            response=@{id=7;result=@{structuredContent=@{data=@{results=@('demo')}}}}
        }
    }
    Compare-ItlProductSourceObservation -Context $binding -Role code -Observation $proof
}
$old = Test-BaselineObservation '1c-code-metadata-mcp'
$renamed = Test-BaselineObservation 'itl'
if ($old.clientActivation -ne 'matched' -or $renamed.clientActivation -ne 'unverified' -or $renamed.binding -ne 'matched') {
    throw "Baseline changed. Inspect the native proof before interpreting this comparison. $(@($old,$renamed) | ConvertTo-Json -Compress)"
}

$lock = Get-Content (Join-Path $root 'templates/dependency-lock.json') -Raw -Encoding utf8 | ConvertFrom-Json
$ref = if($Candidate){$Candidate}else{$lock.dependencies.aiRules1c.commit}
$selected = @{}
if($SnapshotPath){
    $projection=Get-Content -LiteralPath $SnapshotPath -Raw -Encoding utf8 | ConvertFrom-Json
    foreach($server in $projection.sources){
        $selected[$server.family] = @($selected[$server.family]) + @($server)
    }
}
if (!$ref) {throw 'Expected pinned fork'}
$catalog = (Get-Content (Join-Path $root 'vibecoding1c-mcp-host/tools-list-proxy/tools-contract.json') -Raw -Encoding utf8 | ConvertFrom-Json).servers
$families = @{}
$table = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'families.json') -Raw -Encoding utf8 | ConvertFrom-Json
foreach($item in $table.psobject.Properties) {if ($item.Value.server) {$families[$item.Value.server]=$item.Name}}
$lines = @(git -C $Fork grep -h -E '^allowed-tools:.*mcp__' $ref -- 'content/skills/*/SKILL.md')
if($LASTEXITCODE -ne 0){throw 'Fork lookup failed'}
$symbols = @($lines | ForEach-Object {[regex]::Matches($_,'mcp__[\w-]+?__[\w-]+').Value} | Sort-Object -Unique)
$all = @(git -C $Fork grep -h -o -E 'mcp__[[:alnum:]_-]+__[[:alnum:]_-]+' $ref -- content/rules content/commands content/skills content/agents AGENTS.md | Sort-Object -Unique)
if ($LASTEXITCODE -ne 0 -or (Compare-Object $all $symbols -CaseSensitive)) {throw 'Review additional references before trusting the coverage map.'}
$routes = foreach($symbol in $symbols) {
    $prefix,$server,$method = $symbol -split '__'
    $family = $families[$server]
    if(!$family){throw "Unclassified server $server"}
    $state = if ($family -eq 'roctup') {'scoped-facade'} elseif($family -eq 'data') {'legacy'} elseif($method -cin $catalog.$family.toolDescriptions.psobject.Properties.Name){'listed'}else{'unconfirmed'}
    $route = $table.$family.category
    $op = if ($family -eq 'roctup') {if ($method -eq 'resolve_tool') {'search'}else{'environment.data.<inner>'}} else {"$route.$method"}
    $sources=@($selected[$family] | Where-Object { $null -ne $_ })
    $listed=@($sources | Where-Object {$method -cin $_.tools.name})
    $granted=@($listed | Where-Object {$method -cin @($_.read) -or $method -cin @($_.write)})
    $qualification=if(!$sources.Count){'not-sampled'}elseif(!$listed.Count){'missing'}elseif(!$granted.Count){'outside-grant'}elseif($granted.Count -eq $sources.Count){'selected'}else{'mixed'}
    $next=if($family -eq 'roctup'){'check scoped environment and live facade'}elseif($family -eq 'data'){'require an admitted legacy IB or the documented scoped data route'}elseif($method -eq 'syntaxcheck_file'){'managed host uses saved text with syntaxcheck'}elseif($method -eq 'business_search'){'use the documented eligible operation or report the gap'}else{'apply operation fallback and preserve required evidence gaps'}
    [ordered]@{symbol=$symbol;family=$family;method=$method;catalog=$state;route=$op;policy=$table.$family.policy;presence=$qualification;listed=$listed.Count;granted=$granted.Count;continuation=$next}
}
[ordered]@{fork=$ref;skills=$lines.Count;symbols=$symbols.Count;original=$old.clientActivation;renamed=$renamed.clientActivation;routes=$routes} | ConvertTo-Json -Depth 5
