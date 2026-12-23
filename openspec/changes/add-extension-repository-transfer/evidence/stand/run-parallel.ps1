# Runs independent stand scripts at the same time; each has its own infobase or stand copy.
# Usage: run-parallel.ps1 "02-repository.ps1 -Part colleague" "02-repository.ps1 -Part second"
$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$jobs = foreach ($spec in $args) {
    $name, $rest = $spec -split ' ', 2
    $envPart = ''; if ($rest -match '@(\S+)') { $envPart = "`$env:ITL_EXT_STAND_ID='$($Matches[1])'; "; $rest = $rest -replace '@\S+', '' }
    if ($rest -match '%(\S+)') { $envPart += "`$env:ITL_EXT_STAND_PLATFORM='$($Matches[1])'; "; $rest = $rest -replace '%\S+', '' }
    $out = [IO.Path]::GetTempFileName()
    $cmd = "$envPart[Console]::OutputEncoding=[Text.UTF8Encoding]::new(`$false); `$ProgressPreference='SilentlyContinue'; & '$(Join-Path $PSScriptRoot $name)' $rest"
    $p = Start-Process powershell -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))) -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError "$out.err"
    [pscustomobject]@{ spec = $spec; p = $p; out = $out }
}
foreach ($j in $jobs) { $j.p.WaitForExit(); "######## $($j.spec)"; [IO.File]::ReadAllText($j.out); $e = [IO.File]::ReadAllText("$($j.out).err"); if ($e.Trim() -and $e -notmatch "CLIXML") { "ERR: $e" } }
