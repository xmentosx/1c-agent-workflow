[CmdletBinding()]
param([Parameter(Mandatory)][string]$InputPath, [string]$CatalogPath,
    [ValidateSet('B','D-B')][string]$CandidateVariant)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) '.agents/skills/1c-workflow/scripts/delegation/contract.ps1')

function Read-Study {
    param($Path)
    try { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw 'invalid-study-json' }
}

function Assert-StudyFields {
    param($Record, [string[]]$Fields)
    if ($Record -isnot [pscustomobject] -or @($Record.PSObject.Properties).Count -ne $Fields.Count -or
        ($Record.PSObject.Properties.Name | Where-Object { $_ -cnotin $Fields })) { throw 'invalid-study-fields' }
}

function Test-Quantity {
    param($Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) -and
        $Value -ge 0 -and $Value -le 1000000000
}

function Get-MedianSeconds {
    param($Rows, $Field='seconds')
    $times = @($Rows | ForEach-Object { [decimal]$_.$Field } | Sort-Object)
    $middle = [int][math]::Floor($times.Count / 2)
    if ($times.Count % 2) { return $times[$middle] }
    return ($times[$middle-1] + $times[$middle]) / 2
}

# A history trial contains final cumulative usage by local session alias.
# Waiting on a child or continuing it cannot add that session a second time.
function Get-SessionTotals {
    param($Participants)
    $known = $null -ne $Participants
    if ($known -and $Participants -isnot [array]) { throw 'invalid-participants' }
    $sessions = @{}
    $parent = $workers = 0
    $totals = [ordered]@{input=0L; cached=0L; output=0L; firstFresh=0L; compactionFresh=0L; parentTokens=0L}
    foreach ($s in $Participants) {
        Assert-StudyFields $s id,part,input,cached,output,firstFresh,compactionFresh
        if ($s.id -isnot [string] -or $s.id -cnotmatch '^s[1-9][0-9]{0,5}\z' -or
            $s.part -isnot [string] -or $s.part -cnotin 'parent','worker') { throw 'invalid-session' }
        $keys = 'input','cached','output','firstFresh','compactionFresh'
        foreach ($key in $keys) {
            $value = $s.$key
            if ($null -ne $value -and (($value -isnot [int] -and $value -isnot [long]) -or
                $value -lt 0 -or $value -gt 1000000000000L)) { throw 'invalid-token-counter' }
        }
        if ($null -ne $s.input -and $null -ne $s.cached -and ($s.cached -gt $s.input -or
            ([long]$s.firstFresh + [long]$s.compactionFresh) -gt ($s.input - $s.cached))) { throw 'invalid-token-counter' }
        $signature = @($s.part,$s.input,$s.cached,$s.output,$s.firstFresh,$s.compactionFresh) -join '/'
        if ($sessions.ContainsKey($s.id)) {
            if ($sessions[$s.id] -cne $signature) { throw 'conflicting-session-totals' }
            continue
        }
        $sessions[$s.id] = $signature
        if ($s.part -ceq 'parent') {
            $parent++
            if ($null -eq $s.input -or $null -eq $s.output) { $totals.parentTokens = $null }
            elseif ($null -ne $totals.parentTokens) { $totals.parentTokens += $s.input + $s.output }
        } else { $workers++ }
        foreach ($key in $keys) {
            if ($null -eq $s.$key) { $totals[$key] = $null }
            elseif ($null -ne $totals[$key]) { $totals[$key] += $s.$key }
        }
    }
    if ($known -and -not $parent) { throw 'missing-parent' }
    if (-not $known) { foreach ($key in @($totals.Keys)) { $totals[$key] = $null } }
    $totals.fresh = if ($null -ne $totals.input -and $null -ne $totals.cached) { $totals.input - $totals.cached }
    $totals.workers = if ($known) { $workers }
    return [pscustomobject]$totals
}

function Get-HistorySummary {
    param($Rows, $Complete)
    $counts = [ordered]@{attempted=0; launched=0; workers=0; input=0L; cached=0L; fresh=0L
        output=0L; firstFresh=0L; compactionFresh=0L}
    $timed = $Complete
    foreach ($row in $Rows) {
        if (-not (Test-Quantity $row.clientSeconds) -or $row.clientSeconds -le 0) { $timed = $false }
        foreach ($key in @($counts.Keys)) {
            $value = if ($key -in 'attempted','launched') { $row.$key } else { $row.usage.$key }
            if ($null -eq $value) { $counts[$key] = $null }
            elseif ($null -ne $counts[$key]) { $counts[$key] += [long]$value }
        }
    }
    if (-not $Rows.Count) { foreach ($key in @($counts.Keys)) { $counts[$key] = $null } }
    $counts.clientMedian = if ($timed) { Get-MedianSeconds $Rows clientSeconds }
    return [pscustomobject]$counts
}

$study = Read-Study $InputPath
Assert-StudyFields $study schema,origin,selection,profile,meter,plan,observations
if (($study.schema -isnot [int] -and $study.schema -isnot [long]) -or $study.schema -notin 1,2) { throw 'invalid-study-plan' }
$trial = $study.schema -eq 2
if ($trial -and ($CatalogPath -or $CandidateVariant)) { throw 'history-report-only' }
$p = $study.profile
$profileFields = 'client','version','route','boundary','leader','leaderEffort','worker','workerEffort','access','launch','work','role'
$historyBound = $null -ne $p.PSObject.Properties['history']
if ($historyBound) { $profileFields += 'history' }
Assert-StudyFields $p $profileFields
$profileId = Get-ItlDelegationProfileId $p
if ($trial) {
    if ($historyBound -or $p.leaderEffort -cne 'high' -or $p.workerEffort -cne 'high') { throw 'invalid-history-profile' }
    $profileId = Get-ItlDelegationDigest @('history-v2',$profileId)
}
if ($study.origin -isnot [string] -or $study.selection -isnot [string] -or $study.meter -isnot [string] -or
    $study.origin -cnotin 'live','synthetic' -or
    $study.selection -cnotin 'controlled','natural' -or ($study.meter -cnotin 'attributed','isolated','unknown' -and
        -not ($trial -and $study.meter -ceq 'contaminated')) -or
    $study.plan -isnot [array] -or $study.observations -isnot [array] -or $study.plan.Count -lt 2 -or
    ($p.worker -ceq $p.leader -and $p.workerEffort -cne $p.leaderEffort)) { throw 'invalid-study-plan' }
$plan = @{}
foreach ($pair in $study.plan) {
    Assert-StudyFields $pair pair,conditions
    if ($pair.pair -isnot [string] -or $pair.pair -cnotmatch '^p[0-9]{1,6}\z' -or $plan.ContainsKey($pair.pair) -or
        $pair.conditions -isnot [string] -or $pair.conditions -cnotmatch '^[a-f0-9]{64}\z') { throw 'invalid-pair' }
    $plan[$pair.pair] = $pair.conditions
}
$sameModelOnly = $p.worker -ceq $p.leader
if ($trial) {
    $variants = @('L0','L1','L2')
    if (-not $sameModelOnly) { $variants += 'L3','L4' }
    $comparisons = 'L0/L1','L1/L2','L0/L2','L2/L3','L0/L3','L0/L4','L3/L4'
} else {
    $variants = if ($p.work -eq 'search') { 'A','B','D-B' } else { 'A','B','C','D-B','D-C' }
    if ($sameModelOnly) { $variants = @($variants | Where-Object { $_ -notlike 'D-*' }) }
    $comparisons = 'A/B','A/C','B/C','B/D-B','C/D-C'
}
$seen = @{}
foreach ($row in $study.observations) {
    $fields = 'pair','variant','conditions','role','worker','effort','confirmed','seconds','spend','error',
        'completeMeter','retries','accepted','checks','equivalent'
    if ($trial) {
        $fields += 'leader','leaderEffort','attempted','launched','participants','clientSeconds'
    } else {
        if (-not $row.PSObject.Properties['parentTokens']) { Add-Member -InputObject $row -NotePropertyName parentTokens -NotePropertyValue $null }
        $fields += 'parentTokens'
    }
    if ($historyBound -or $trial) { $fields += 'history' }
    Assert-StudyFields $row $fields
    if ($trial) {
        foreach ($flag in 'attempted','launched') {
            if ($null -ne $row.$flag -and $row.$flag -isnot [bool]) { throw 'invalid-study-flag' }
        }
        foreach ($field in 'leader','leaderEffort','history') {
            if ($null -ne $row.$field -and $row.$field -isnot [string]) { throw 'invalid-observation' }
        }
        $usage = Get-SessionTotals $row.participants
        Add-Member -InputObject $row -NotePropertyName usage -NotePropertyValue $usage
        Add-Member -InputObject $row -NotePropertyName parentTokens -NotePropertyValue $usage.parentTokens
    }
    $key = "$($row.pair)/$($row.variant)"
    if ($row.pair -isnot [string] -or -not $plan.ContainsKey($row.pair) -or $row.variant -isnot [string] -or
        $row.variant -cnotin $variants -or $seen.ContainsKey($key)) { throw 'unplanned-or-duplicate-observation' }
    $seen[$key] = $true
    foreach ($flag in 'confirmed','completeMeter','accepted','checks','equivalent') {
        if ($row.$flag -isnot [bool]) { throw 'invalid-study-flag' }
    }
    if (($row.retries -isnot [int] -and $row.retries -isnot [long]) -or $row.retries -lt 0) { throw 'invalid-retries' }
    foreach ($field in 'conditions','role','worker','effort') {
        if ($null -ne $row.$field -and $row.$field -isnot [string]) { throw 'invalid-observation' }
    }
}

$totals = @{}
foreach ($variant in $variants) {
    $rows = @($study.observations | Where-Object variant -CEQ $variant)
    $complete = $rows.Count -eq $plan.Count
    $reliable = $complete -and $study.meter -cin 'isolated','attributed'
    $comparable = $complete
    $equivalent = $complete
    $timed = $complete
    $contextKnown = $complete
    [decimal]$tokens = 0
    $accepted = $retries = 0
    [decimal]$spend = [decimal]$uncertainty = 0
    $direct = $variant -in 'A','L0','L4'
    $alternate = $variant -like 'D-*' -or $variant -in 'L3','L4'
    $worker = if ($alternate) { $p.worker } else { $p.leader }
    $effort = if ($alternate) { $p.workerEffort } else { $p.leaderEffort }
    $role = if ($direct) { 'parent' } elseif ($variant -like '*C') { 'general' } else { $p.role }
    $leader = if ($variant -ceq 'L4') { $p.worker } else { $p.leader }
    $expectedHistory = if ($direct) { 'none' } elseif ($variant -ceq 'L1') { 'inherited' } else { 'fresh' }
    foreach ($row in $rows) {
        if ($row.accepted) { $accepted++ }
        $retries += $row.retries
        if (($trial -and $null -ne $row.parentTokens) -or (Test-Quantity $row.parentTokens)) {
            $tokens += $row.parentTokens
        } else { $contextKnown = $false }
        if ($historyBound -or $trial) {
            if ($row.history -isnot [string] -or $row.history -cne $expectedHistory) { $comparable = $false }
        }
        if ($trial) {
            if ($row.leader -cne $leader -or $row.leaderEffort -cne $p.leaderEffort -or
                $null -eq $row.attempted -or $null -eq $row.launched -or $row.attempted -eq $direct -or
                $row.launched -eq $direct -or $null -eq $row.usage.workers -or
                ($row.usage.workers -eq 0) -ne $direct) { $comparable = $false }
            if ((Test-Quantity $row.clientSeconds) -and (Test-Quantity $row.seconds) -and
                $row.clientSeconds -gt $row.seconds) { throw 'invalid-interval' }
        }
        if (-not $row.confirmed -or $row.conditions -cne $plan[$row.pair] -or $row.role -cne $role -or
            $row.worker -cne $worker -or $row.effort -cne $effort) { $comparable = $false }
        if (-not $row.accepted -or -not $row.equivalent -or -not $row.checks) { $equivalent = $false }
        if (-not (Test-Quantity $row.seconds) -or $row.seconds -le 0) { $timed = $false }
        if ($row.completeMeter -and (Test-Quantity $row.spend) -and (Test-Quantity $row.error)) {
            $spend += [decimal]$row.spend
            $uncertainty += [decimal]$row.error
        } else { $reliable = $false }
    }
    $totals[$variant] = [ordered]@{
        variant=$variant; pairs=$plan.Count; observed=$rows.Count; accepted=$accepted; retries=$retries
        comparable=$comparable; checksAndAcceptance=$equivalent; meterComplete=$reliable
        spend=$(if ($reliable) { $spend } else { $null }); error=$(if ($reliable) { $uncertainty } else { $null })
        cost=$(if ($reliable -and $accepted) { $spend / $accepted } else { $null })
        meanParentTokens=$(if ($contextKnown) { $tokens / $plan.Count } else { $null })
        median=$(if ($timed) { Get-MedianSeconds $rows } else { $null })
    }
    if ($trial) {
        $totals[$variant].expectedHistory = $expectedHistory
        $totals[$variant].usage = Get-HistorySummary $rows $complete
    }
}
# The declared worker defines the study before observations. A same-model
# plan has no model substitution to measure. Never infer it from missing rows.
$completePlan = $seen.Count -eq ($variants.Count * $plan.Count) -and -not @(
    $totals.Values | Where-Object {
        -not $_.comparable -or -not $_.checksAndAcceptance -or -not $_.meterComplete -or -not $_.median -or $_.accepted -ne $_.pairs
    }
).Count
$base = $totals[$variants[0]]
$report = foreach ($variant in $variants) {
    $s = $totals[$variant]
    $s.equivalent = $s.checksAndAcceptance -and $base.checksAndAcceptance -and $s.comparable -and $base.comparable
    $s.reliable = $s.meterComplete -and $base.meterComplete
    $s.baseLower = if ($s.reliable) { $base.spend - $base.error } else { $null }
    $s.upper = if ($s.reliable) { $s.spend + $s.error } else { $null }
    $s.baseMedian = $base.median
    $s.savingLower = if ($s.equivalent -and $s.baseLower -gt 0) { 1 - $s.upper / $s.baseLower } else { $null }
    $s.reason = if ($variant -eq $variants[0]) { 'baseline' }
        elseif (-not $s.comparable -or -not $base.comparable) { 'incomplete-or-incomparable' }
        elseif (-not $s.equivalent) { 'acceptance' }
        elseif (-not $s.reliable -or $s.baseLower -le 0) { 'unknown-cost' }
        elseif (-not $s.median -or -not $s.baseMedian -or $s.median -gt $s.baseMedian) { 'time' }
        elseif (-not (Test-ItlDelegationThreshold $s)) { 'saving' }
        elseif ($variant -like '*C') { 'comparison-only' }
        elseif (-not $completePlan) { 'partial-study' }
        elseif ($variant -eq 'D-B' -and (-not $totals.B.comparable -or $p.launch -ne 'call')) { 'no-model-control' }
        elseif ($study.origin -ne 'live' -or $study.selection -ne 'controlled') { 'observation-only' }
        elseif ($trial) { 'history-report-only' }
        elseif (-not $historyBound) { 'unverified-history' }
        elseif (-not $CatalogPath) { 'no-catalog' }
        else { 'candidate' }
    [pscustomobject]$s
}
$binding = if ($CatalogPath) {
    $catalog = Read-Study $CatalogPath
    $role = @($catalog.roles | Where-Object name -CEQ $p.role)
    if ($catalog.client -cne $p.client -or $role.Count -ne 1 -or $role[0].tier -cnotin 'light','coding' -or
        $catalog.inputs -cnotmatch '^[a-f0-9]{64}$' -or $catalog.commit -cnotmatch '^[a-f0-9]{40}$') { throw 'catalog-mismatch' }
    foreach ($hash in $role[0].hash,$role[0].sourceHash) {
        if ($hash -isnot [string] -or $hash -notmatch '^[a-f0-9]{64}$') { throw 'catalog-mismatch' }
    }
    [pscustomobject]@{commit=$catalog.commit; inputs=$catalog.inputs; roleHash=$role[0].hash; sourceHash=$role[0].sourceHash}
} else { $null }
# Context growth is a proxy for parent load only. It never enters the subscription gate.
$contrasts = @(foreach ($pair in $comparisons) {
    $left,$right = $pair.Split('/')
    if (-not $totals.ContainsKey($right)) { continue }
    $a = $totals[$left]
    $b = $totals[$right]
    $comparable = $a.comparable -and $b.comparable
    $equal = $comparable -and $a.checksAndAcceptance -and $b.checksAndAcceptance
    [pscustomobject]@{
        comparison=$pair; comparable=$comparable; equalAcceptance=$equal
        acceptedDelta=$(if ($comparable) { $b.accepted - $a.accepted } else { $null })
        retryDelta=$(if ($comparable) { $b.retries - $a.retries } else { $null })
        medianSecondsDelta=$(if ($comparable -and $a.median -and $b.median) { $b.median - $a.median } else { $null })
        meanParentTokensDelta=$(if ($comparable -and $null -ne $a.meanParentTokens -and $null -ne $b.meanParentTokens) {
            $b.meanParentTokens - $a.meanParentTokens
        } else { $null })
        savingLower=$(if ($equal -and $a.meterComplete -and $b.meterComplete -and $a.spend -gt $a.error) {
            1 - ($b.spend + $b.error) / ($a.spend - $a.error)
        } else { $null })
    }
})
$result = [pscustomobject]@{
    schema=$study.schema; client=$p.client; work=$p.work; profileId=$profileId; binding=$binding
    origin=[string]$study.origin; selection=[string]$study.selection; meter=[string]$study.meter
    planId=(Get-ItlDelegationDigest @($study.plan | ForEach-Object { "$($_.pair)=$($_.conditions)" }))
    variants=@($report); contrasts=$contrasts
}
if (-not $CandidateVariant) { return $result }
if (-not $binding -or -not $totals.ContainsKey($CandidateVariant) -or $totals[$CandidateVariant].reason -ne 'candidate') {
    throw 'not-qualified'
}
# A separate explicit export for review. The report itself never enables a route.
if ($CandidateVariant -eq 'B') { $p.worker = $p.leader; $p.workerEffort = $p.leaderEffort }
[pscustomobject]@{
    profile=$p; profileId=(Get-ItlDelegationProfileId $p); commit=$binding.commit; inputs=$binding.inputs
    role=$role[0]; summary=$totals[$CandidateVariant]
    evidence=(Get-ItlDelegationDigest ($result | ConvertTo-Json -Depth 8 -Compress))
}
