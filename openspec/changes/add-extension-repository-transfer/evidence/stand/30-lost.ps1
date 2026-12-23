# stand-ext3: the commit answer is lost. Only the Designer process started here is stopped.
param([ValidateSet('prepare', 'kill', 'state', 'again', 'release', 'force')][string]$Part, [int]$DelayMs = 1500, [string]$Tag = 'к1', [switch]$OnWrite)
. (Join-Path $PSScriptRoot 'stand-lib.ps1')
$srv = List 'сервер' @('CommonModule.ПРТ_Сервер'); $comment = "Потерянный ответ $Tag"
$commit = (Repo $Dev) + @('/ConfigurationRepositoryCommit', '-Objects', $srv, '-comment', $comment, '-Extension', $Ext)
$d = Join-Path $Root 'ветка-потеря'
switch ($Part) {
    'prepare' {
        if (-not (Test-Path -LiteralPath $d)) { Copy-Branch 'ветка-потеря' | Out-Null }
        Put (Module $d 'ПРТ_Сервер') (ModuleText "потеря $Tag")
        Op "$Tag-lock" $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        LoadPartial "$Tag-apply" $BaseA $d @((Module $d 'ПРТ_Сервер'))
    }
    'kill' {
        # The guard admits the launch; a watcher ends this exact Designer (matched by the unique stand path and comment).
        $needle = $comment; $watch = Start-Job -ArgumentList $needle, $BaseA, $DelayMs, ([bool]$OnWrite), $RepoExt -ScriptBlock {
            param($needle, $base, $delay, $onWrite, $repo)
            $stamp = { (Get-ChildItem -LiteralPath $repo -Recurse -File | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join ';' }
            $before = & $stamp
            $limit = (Get-Date).AddSeconds(40)
            while ((Get-Date) -lt $limit) {
                $hit = @(Get-CimInstance Win32_Process -Filter "Name='1cv8.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($needle) -and $_.CommandLine.Contains($base) })
                if ($hit.Count) {
                    if ($onWrite) {
                        while ((& $stamp) -ceq $before -and (Get-Date) -lt $limit) { Start-Sleep -Milliseconds 10 }
                        $delay += ((Get-Date) - $hit[0].CreationDate).TotalMilliseconds
                    }
                    $left = $delay - ((Get-Date) - $hit[0].CreationDate).TotalMilliseconds; if ($left -gt 0) { Start-Sleep -Milliseconds $left }
                    $age = [int]((Get-Date) - $hit[0].CreationDate).TotalMilliseconds
                    try { Stop-Process -Id $hit[0].ProcessId -Force -ErrorAction Stop; return "killed after $age ms" } catch { return "already finished at $age ms" }
                }
                Start-Sleep -Milliseconds 50
            }
            'process not seen'
        }
        Op "$Tag-commit-killed" $BaseA $commit
        "    watcher: $(Receive-Job $watch -Wait -AutoRemoveJob)" | Out-Host
    }
    'state' {
        RepoLog "$Tag-history" $BaseA $Dev 1
        $last = 0; $p = Join-Path $Rep "$Tag-history.mxl"
        if (Test-Path -LiteralPath $p) { $last = (ConvertFrom-RepositoryTransferHistoryReport -Bytes ([IO.File]::ReadAllBytes($p)) | Measure-Object version -Maximum).Maximum }
        Compare1C "$Tag-repo-ext" $BaseA ((Side First repo "$last") + (Side Second ext)) $Dev
        # Who owns the lock now?
        Op "$Tag-col-lock" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        if ($script:LastOp.exit -eq 0) { Op "$Tag-col-unlock" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-Extension', $Ext)) -Quiet }
    }
    'again' { Op "$Tag-commit-again" $BaseA $commit; RepoLog "$Tag-history-again" $BaseA $Dev 1 }
    'release' {
        # The version exists, the capture stayed: release without committing again.
        Op "$Tag-unlock" $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-Extension', $Ext))
        Op "$Tag-col-lock-2" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        RepoLog "$Tag-history-released" $BaseA $Dev 1
    }
    'force' {
        # Safe only after history confirmed the version and the repository side equals the extension.
        Op "$Tag-unlock-force" $BaseA ((Repo $Dev) + @('/ConfigurationRepositoryUnLock', '-Objects', $srv, '-force', '-Extension', $Ext))
        Compare1C "$Tag-repo2-ext-forced" $BaseA ((Side First repo 2) + (Side Second ext)) $Dev
        Op "$Tag-col-lock-3" $BaseC ((Repo $Col) + @('/ConfigurationRepositoryLock', '-Objects', $srv, '-Extension', $Ext))
        RepoLog "$Tag-history-forced" $BaseA $Dev 2
    }
}
