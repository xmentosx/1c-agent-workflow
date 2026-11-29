function Get-ItlIncidentValue {
    param($InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
    } else {
        $property = $InputObject.PSObject.Properties[$Name]
        if ($null -ne $property) { return $property.Value }
    }
    return $Default
}

function Get-ItlIncidentInstalledBuild {
    param([string]$Root)
    $path = Join-Path $Root '.agent-1c/dependency-lock.json'
    if (-not [IO.File]::Exists($path)) { return $null }
    $lock = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    return Get-ItlIncidentValue (Get-ItlIncidentValue $lock dependencies) workflowPackage
}

function Get-ItlIncidentFixes {
    param($Registry)
    $fixes = @{}
    foreach ($entry in @(Get-ItlIncidentValue $Registry entries @())) {
        $key = [string](Get-ItlIncidentValue $entry incidentKey)
        if ($key -cnotmatch '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$' -or
            (Get-ItlIncidentValue $entry status 'fixed') -cne 'fixed') { continue }
        $generation = [int]0
        if (-not [int]::TryParse([string](Get-ItlIncidentValue $entry generation 1), [ref]$generation) -or
            $generation -lt 1) { throw "Invalid incident generation for $key" }
        $affects = @(Get-ItlIncidentValue $entry affects @('develop','master'))
        if (($affects -join ',') -cnotin @('develop','develop,master')) { throw "Invalid incident channels for $key" }
        if ($fixes.ContainsKey($key)) { throw "Duplicate incident key $key" }
        $fixes[$key] = [pscustomobject]@{
            generation = $generation
            affects = $affects
            fixedIn = [string](Get-ItlIncidentValue $entry fixedIn)
            explicitAffects = $null -ne (Get-ItlIncidentValue $entry affects)
        }
    }
    return $fixes
}

function Read-ItlIncidentFixes {
    param([string]$Path)
    $registry = if ([IO.File]::Exists($Path)) {
        [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    }
    return Get-ItlIncidentFixes $registry
}

function Test-ItlIncidentFixed {
    param($Fix, [int]$Generation, [string]$Ref)
    if (-not $Fix -or $Fix.generation -le $Generation) { return $false }
    $channel = $Ref -creplace '^refs/heads/', ''
    return $Fix.affects -ccontains $channel -or ($channel -cnotin @('develop','master') -and $Fix.affects.Count -eq 2)
}

function Get-ItlIncidentNoteCase {
    param([string]$Title, $Applicability)
    $titleMatch = [regex]::Match($Title, '^(?:\u041E\u0431\u0445\u043E\u0434 \u2014 )?(?:\u0414\u0435\u0444\u0435\u043A\u0442 ITL|ITL defect)\s+([A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+)(?: \u2014 \u043F\u043E\u0441\u043B\u0435 ([0-9]+))?(?:[:\s]|$)')
    $key = [string](Get-ItlIncidentValue $Applicability incidentKey)
    $generation = Get-ItlIncidentValue $Applicability incidentGeneration
    $protected = $Title -cmatch '^\u041E\u0431\u0445\u043E\u0434 \u2014 '
    # The index title limit can cut a long key or its generation suffix.
    # Status preserves ambiguous titles; recall can check the original note.
    if ($protected -and $null -eq $generation -and -not $titleMatch.Groups[2].Success) { return $null }
    $metadataOwnsShortTitle = $protected -and $key -and $null -ne $generation -and -not $titleMatch.Groups[2].Success
    if ($titleMatch.Success -and -not $metadataOwnsShortTitle) {
        if ($key -and $key -cne $titleMatch.Groups[1].Value) { return $null }
        $key = $titleMatch.Groups[1].Value
        if ($titleMatch.Groups[2].Success) {
            if ($null -ne $generation -and [string]$generation -cne $titleMatch.Groups[2].Value) { return $null }
            $generation = $titleMatch.Groups[2].Value
        }
    }
    if ($key -cnotmatch '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$') { return $null }
    $number = 0
    if ($null -ne $generation -and (-not [int]::TryParse([string]$generation,[ref]$number) -or $number -lt 0)) { return $null }
    return [pscustomobject]@{ key = $key; generation = $number }
}
