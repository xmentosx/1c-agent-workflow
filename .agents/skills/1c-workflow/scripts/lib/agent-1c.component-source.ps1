function Invoke-ItlComponentGitAttempt {
    # A timeout is one more way a remote can be unavailable, not a crash.
    param([string]$Root, [string[]]$Arguments, [int]$TimeoutSeconds = 300)

    try {
        $result = Invoke-ItlComponentGitNetwork -Root $Root -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
        $message = (Protect-ItlGitRemoteText -Text ([string]$result.stderr)).Trim()
        return [pscustomobject]@{ ok = ([int]$result.exitCode -eq 0); exitCode = [int]$result.exitCode; stdout = [string]$result.stdout; message = $message }
    } catch {
        return [pscustomobject]@{ ok = $false; exitCode = -1; stdout = ''; message = (Protect-ItlGitRemoteText -Text $_.Exception.Message) }
    }
}

function Test-ItlGitPrimarySource {
    # True when Git, not an infobase or storage, owns the project's src/cf.
    param([string]$Commit = '')

    $previousConfig = $script:Config
    try {
        if ($Commit) {
            $text = Get-GitBlobTextAtCommit -Commit $Commit -RepoPath (ConvertTo-ProjectRelativePath $script:ConfigPath)
            $script:Config = if ($text) { $text | ConvertFrom-Json } else { [pscustomobject]@{} }
        }
        if (-not (Test-ItlDeclaredComponents)) { return $false }
        $primary = Get-ItlPrimaryComponent
        return ($null -ne $primary -and $primary.sourceProvider -eq 'git' -and $primary.sourceMode -cne 'base-only')
    } finally {
        $script:Config = $previousConfig
    }
}

function Get-ItlGitMasterSource {
    # Returns nothing for projects whose master comes from an infobase or storage.
    if (-not (Test-ItlGitPrimarySource)) { return $null }

    $primary = Get-ItlPrimaryComponent
    $id = [string]$primary.componentId
    if ((Get-ItlComponentGitLocation -Component $primary).owner -ne 'project') {
        throw "ITL_COMPONENT_GIT_MASTER_EXTERNAL: component '$id' owns '$(Get-ExportPath)' but declares another repository, so the project's master cannot be taken from it. If this project repository is the source, remove repository and repositoryPath of the component in .agent-1c/project.json, name its Git remote in 'remote', commit and repeat the action."
    }
    $remote = [string](Get-ConfigValueFromObject -Object $primary -Path 'remote' -Default 'origin')
    if ($remote -notmatch '^[A-Za-z0-9_][A-Za-z0-9._/-]*$') {
        throw "ITL_COMPONENT_GIT_REMOTE_INVALID: component '$id' must name a configured Git remote in 'remote' (for example origin), not a URL. Correct .agent-1c/project.json, commit and repeat the action."
    }
    $branch = [string]$primary.ref -replace '^refs/heads/', ''
    if (-not $branch) { $branch = Get-MasterBranch }
    $isBranchName = $branch -notmatch '^(refs/|-)' -and -not (Test-ItlExactGitCommitId -Commit $branch) -and
        (Invoke-ItlComponentGitAttempt -Root $script:ProjectRoot -Arguments @('check-ref-format', "refs/heads/$branch")).ok
    if (-not $isBranchName) {
        throw "ITL_COMPONENT_GIT_REF_INVALID: component '$id' declares ref '$($primary.ref)'; sync-master follows a branch of remote '$remote'. Declare the branch name in ref, or remove ref to use '$(Get-MasterBranch)', commit and repeat the action."
    }
    return [pscustomobject]@{ componentId = $id; remote = $remote; branch = $branch }
}

function Update-ItlGitMaster {
    param([Parameter(Mandatory)][object]$Source)

    $root = $script:ProjectRoot
    $before = Get-CurrentCommit
    $result = [ordered]@{
        componentId = [string]$Source.componentId
        remote = [string]$Source.remote
        branch = [string]$Source.branch
        previousCommit = $before
        remoteCommit = ''
        commit = $before
        commitDate = ''
        status = ''
        detail = ''
    }
    $remotes = @((Invoke-ItlComponentGitAttempt -Root $root -Arguments @('remote')).stdout -split '\r?\n' | Where-Object { $_ })
    if ($Source.remote -cnotin $remotes) {
        $result.status = 'no-remote'
        $result.detail = "Git remote '$($Source.remote)' is not configured"
    } else {
        Set-RunStage -Stage 'sync-master.git-fetch' -Detail "Fetching branch '$($Source.branch)' of Git remote '$($Source.remote)'."
        $tracking = "refs/remotes/$($Source.remote)/$($Source.branch)"
        $fetch = Invoke-WithRunStatusHeartbeat {
            Invoke-ItlComponentGitAttempt -Root $root -Arguments @('fetch', '--no-tags', '--no-recurse-submodules', $Source.remote, "+refs/heads/$($Source.branch):$tracking")
        }
        if (-not $fetch.ok) {
            $result.status = $(if ($fetch.message -match "couldn't find remote ref") { 'remote-branch-missing' } else { 'remote-unavailable' })
            $result.detail = $fetch.message
        } else {
            $result.remoteCommit = (Get-GitOutput @('rev-parse', '--verify', "$tracking^{commit}")).Trim()
            if ($result.remoteCommit -ceq $before) {
                $result.status = 'up-to-date'
            } elseif (Test-GitCommitIsAncestor -Ancestor $before -Descendant $result.remoteCommit) {
                Set-RunStage -Stage 'sync-master.git-fast-forward' -Detail "Fast-forwarding local master to $($result.remoteCommit)."
                Invoke-Git @('merge', '--ff-only', '--no-overwrite-ignore', $result.remoteCommit)
                $result.commit = Get-CurrentCommit
                if ($result.commit -cne $result.remoteCommit) {
                    throw "ITL_COMPONENT_GIT_MASTER_NOT_ADVANCED: master is at '$($result.commit)' after fast-forward to '$($result.remoteCommit)'. Inspect the repository hooks, then repeat sync-master."
                }
                $result.status = 'fast-forwarded'
            } elseif (Test-GitCommitIsAncestor -Ancestor $result.remoteCommit -Descendant $before) {
                $result.status = 'local-ahead'
            } else {
                throw ("ITL_COMPONENT_GIT_MASTER_DIVERGED: local master '$before' and '$($Source.remote)/$($Source.branch)' '$($result.remoteCommit)' have different commits; nothing was changed. " +
                    "Keep the local commits on their own branch: git branch local-master-$($before.Substring(0, 12)) $before. " +
                    "Then run in '$root': git reset --keep $($result.remoteCommit), and repeat sync-master. Deliver the saved branch through a merge request.")
            }
        }
    }
    $result.commitDate = (Get-GitOutput @('show', '-s', '--format=%cI', $result.commit)).Trim()
    return [pscustomobject]$result
}

function Get-ItlGitMasterStatusText {
    param([string]$Status)

    switch ($Status) {
        'fast-forwarded' { 'получена, локальный master перемотан вперёд' }
        'up-to-date' { 'получена, локальный master уже на этом коммите' }
        'local-ahead' { 'получена, но в локальном master есть свои неотправленные коммиты' }
        'no-remote' { 'НЕ получена: удалённый репозиторий не настроен; master не обновлён' }
        'remote-branch-missing' { 'НЕ получена: в удалённом репозитории нет такой ветки; master не обновлён' }
        default { 'НЕ получена: удалённый репозиторий недоступен; master не обновлён' }
    }
}

function Sync-ItlGitMaster {
    # Git owns src/cf: this route starts no 1C, writes no dump and commits nothing.
    param([Parameter(Mandatory)][object]$Source)

    Assert-CleanGit
    Checkout-Master -NoPull
    Clear-DevBranchContext
    $master = Update-ItlGitMaster -Source $Source
    # A branch refresh reports this outcome after its own process handoff.
    $script:RunGitMasterStatus = [string]$master.status
    # The new commit may carry another project.json.
    Read-ProjectConfig
    if ($master.status -in @('no-remote', 'remote-unavailable', 'remote-branch-missing')) {
        Write-Warning "ITL_COMPONENT_GIT_MASTER_NOT_REFRESHED ($($master.status)): local master stays at $($master.commit) from $($master.commitDate) and may be behind the shared branch. $($master.detail) A development branch can still be created from this exact commit. Restore access to '$($master.remote)' and repeat sync-master to refresh it."
    } elseif ($master.status -eq 'local-ahead') {
        Write-Warning "ITL_COMPONENT_GIT_MASTER_AHEAD: local master $($master.commit) contains commits that '$($master.remote)/$($master.branch)' ($($master.remoteCommit)) does not have. They stay local until you deliver them."
    }

    $filesStatus = 'not-git'
    if (Test-ItlGitPrimarySource) {
        $filesStatus = [string](Get-ItlComponentDeliveryPlan -ComponentId (Get-ItlPrimaryComponent).componentId).sourceIdentityStatus
        if ($filesStatus -ne 'exact') {
            Write-Warning "ITL_COMPONENT_GIT_FILES_NOT_READY ($filesStatus): '$(Get-ExportPath)' does not match commit $($master.commit). new-dev-branch stops until the source is committed."
        }
        if (-not (Test-OneCSourceGitAttributesAtCommit -Commit $master.commit)) {
            Write-Warning 'ITL_COMPONENT_GIT_ATTRIBUTES_MISSING: this commit has no managed .gitattributes block for src/cf and src/cfe, so Git may change their line endings. Deliver that block to the shared branch; sync-master does not commit it.'
        }
    }
    foreach ($conflict in @(Get-ItlComponentProviderConflicts)) { Write-Warning "$($conflict.code): $($conflict.detail) $($conflict.nextAction)" }
    Sync-KiloItlCommandSurface

    $report = [System.Collections.Generic.List[string]]::new()
    $report.Add('## Синхронизация master из Git')
    Add-RunUserReportLine -Lines $report -Label 'Компонент' -Value $master.componentId
    Add-RunUserReportLine -Lines $report -Label 'Источник' -Value "$($master.remote)/$($master.branch)"
    Add-RunUserReportLine -Lines $report -Label 'Ревизия Git' -Value (Get-ItlGitMasterStatusText -Status $master.status)
    Add-RunUserReportLine -Lines $report -Label 'Коммит удалённой ветки' -Value $master.remoteCommit -Default 'неизвестен'
    Add-RunUserReportLine -Lines $report -Label 'Коммит master' -Value "$($master.commit) от $($master.commitDate)"
    Add-RunUserReportLine -Lines $report -Label 'Файлы исходников' -Value $(if ($filesStatus -eq 'exact') { 'готовы, точно соответствуют коммиту' } else { "не готовы ($filesStatus)" })
    Add-RunUserReportLine -Lines $report -Label 'Рабочая база' -Value 'не изменялась; конфигурация загружается при создании или обновлении ветки'
    Write-AndSetRunUserReport -Lines $report
}

function Assert-ItlGitPrimaryInitSource {
    # Initialization never exports an infobase over a source that Git owns.
    $status = 'path-not-in-commit'
    if (Test-GitHasAnyCommit) { $status = [string](Get-ItlComponentDeliveryPlan -ComponentId (Get-ItlPrimaryComponent).componentId).sourceIdentityStatus }
    if ($status -ne 'exact') {
        throw "ITL_COMPONENT_GIT_INIT_SOURCE_NOT_READY ($status): Git owns '$(Get-ExportPath)', so initialization needs it committed there. Commit or restore the source and repeat init-project. If the infobase must supply it instead, set sourceProvider of the component to local first."
    }
}

function Initialize-ItlGitDataSeed {
    # For a Git source the seed supplies data only. Its fingerprint is a marker:
    # it never equals a source fingerprint, so src/cf is always loaded over it.
    $existing = Read-BranchSeedManifest -AllowMissing
    if (Test-BranchSeedArtifactReady -Manifest $existing) { return $existing }
    Write-Host 'Preparing the data seed from the source infobase. Its configuration is not exported to src/cf.'
    return (New-BranchSeed -ConfigurationFingerprint 'git-source-data-only')
}

function Set-ItlGitSourceLoadPending {
    # The seed holds the source infobase configuration. Unless it is proved to
    # equal the selected commit, recording it as loaded would be false evidence.
    param([Collections.IDictionary]$State, [string]$SeedFingerprint, [string]$SourceFingerprint)

    if ($SeedFingerprint -and $SeedFingerprint -ceq $SourceFingerprint) { return }
    $State['lastConfigDesignerFingerprint'] = ''
    $State['lastConfigDesignerTreeObjectId'] = ''
    $State['lastConfigDesignerLoadedAt'] = ''
    $State['configLoadStatus'] = 'pending'
    $State['loadReason'] = 'git-source-load-pending'
}

function Invoke-ItlGitSourceInfobaseLoad {
    param([Parameter(Mandatory)][object]$State)

    $commit = Get-CurrentCommit
    Set-RunStage -Stage 'git-source.load' -Detail "Bringing the branch infobase configuration to Git commit $commit."
    # The source validator may live in ignored rule files a new worktree lacks.
    Sync-AiRules1cManagedIgnoredFilesFromMain -State $State | Out-Null
    $exportPath = Get-ExportPath
    # Designer rewrites its cursor during a load; the commit's bytes must stay.
    $snapshot = New-ConfigDumpInfoLoadSnapshot -AbsoluteExportPath (Assert-ExportPathInsideProject -ExportPath $exportPath)
    try {
        $loadResult = Load-ConfigFromFiles -InfoBasePath $State.devBranchInfoBasePath -InfoBaseKind $State.infoBaseKind -State $State -ExportPath $exportPath -ContentKind 'configuration'
    } finally {
        try { Restore-ConfigDumpInfoLoadSnapshot -Snapshot $snapshot } finally { Remove-ConfigDumpInfoLoadSnapshot -Snapshot $snapshot }
    }
    # The load owner has already saved its proof; continue from the saved state.
    $current = Read-DevBranchStateFile -Path ([string]$State.statePath)
    Update-DevBranchState -State $current -Updates (New-LoadStateUpdates -LoadResult $loadResult -ContentKind 'configuration')
    return (Read-DevBranchStateFile -Path ([string]$State.statePath))
}

function Add-ItlGitSourceRunUserReportLines {
    param([System.Collections.Generic.List[string]]$Lines, [object]$State)

    if (-not (Test-ItlGitPrimarySource)) { return }
    $loaded = [string](Get-StateValue -State $State -Name 'configLoadStatus' -Default '') -in @('passed', 'fallback-succeeded')
    Add-RunUserReportLine -Lines $Lines -Label 'Источник конфигурации' -Value "Git, коммит $(Get-StateValue -State $State -Name 'createdFromCommit' -Default '')"
    Add-RunUserReportLine -Lines $Lines -Label 'Конфигурация рабочей базы' -Value $(if ($loaded) { "соответствует коммиту $(Get-StateValue -State $State -Name 'lastConfigBaseUpdatedCommit' -Default '')" } else { 'ещё не загружена из Git; повторите команду создания ветки' })
}

function Get-ItlGitRepositoryState {
    param([Parameter(Mandatory)][string]$Path)

    $state = [ordered]@{ valid = $false; head = ''; branch = ''; changes = @() }
    # A damaged .git would resolve to the project repository above it.
    $prefix = Invoke-ItlComponentGitAttempt -Root $Path -Arguments @('rev-parse', '--is-inside-work-tree', '--show-prefix')
    if ((Test-Path -LiteralPath (Join-Path $Path '.git')) -and $prefix.ok -and $prefix.stdout.Trim() -ceq 'true') {
        $status = Invoke-ItlComponentGitAttempt -Root $Path -Arguments @('--no-optional-locks', 'status', '--porcelain=v1', '-z', '--untracked-files=all')
        if ($status.ok) {
            $state.valid = $true
            $state.changes = @($status.stdout -split ([string][char]0) | Where-Object { $_ })
            $head = Invoke-ItlComponentGitAttempt -Root $Path -Arguments @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}')
            if ($head.ok) { $state.head = $head.stdout.Trim() }
            $branch = Invoke-ItlComponentGitAttempt -Root $Path -Arguments @('symbolic-ref', '--quiet', '--short', 'HEAD')
            if ($branch.ok) { $state.branch = $branch.stdout.Trim() }
        }
    }
    return [pscustomobject]$state
}

function Resolve-ItlComponentGitUrl {
    param([string]$Repository)

    # A plain relative folder is relative to the project, not to the current directory.
    if ($Repository -and $Repository -notmatch '^[A-Za-z][A-Za-z0-9+.-]*:' -and -not [IO.Path]::IsPathRooted($Repository) -and
        $Repository -notmatch '[<>"|?*:]') {
        $local = [IO.Path]::GetFullPath([IO.Path]::Combine($script:ProjectRoot, $Repository))
        if (Test-Path -LiteralPath $local -PathType Container) { return $local }
    }
    return $Repository
}

function Get-ItlComponentPinnedCommit {
    # Makes the exact commit available in an existing repository.
    param([string]$Root, [string]$Url, [string]$Commit)

    $present = @('cat-file', '-e', "$Commit^{commit}")
    if ((Invoke-ItlComponentGitAttempt -Root $Root -Arguments $present).ok) { return [pscustomobject]@{ status = 'present'; message = '' } }
    if (-not $Url) { return [pscustomobject]@{ status = 'unavailable'; message = 'The commit is not in the local repository and no repository address is declared.' } }

    # The local reference keeps a commit no branch contains, so a later change
    # of the pin does not look like abandoned local work.
    $keep = "refs/itl/component-pin/$Commit"
    $fetch = Invoke-ItlComponentGitAttempt -Root $Root -Arguments @('fetch', '--no-tags', '--no-recurse-submodules', $Url, "+${Commit}:$keep")
    if (-not $fetch.ok -and $fetch.exitCode -ge 0) {
        # A server may refuse a direct request for a commit that its branches contain.
        $fetch = Invoke-ItlComponentGitAttempt -Root $Root -Arguments @('fetch', '--no-tags', '--no-recurse-submodules', '--prune', $Url,
            '+refs/heads/*:refs/itl/component-fetch/heads/*', '+refs/tags/*:refs/itl/component-fetch/tags/*')
    }
    if ((Invoke-ItlComponentGitAttempt -Root $Root -Arguments $present).ok) {
        Invoke-ItlComponentGitAttempt -Root $Root -Arguments @('update-ref', $keep, $Commit) | Out-Null
        return [pscustomobject]@{ status = 'present'; message = '' }
    }
    if ($fetch.ok) { return [pscustomobject]@{ status = 'commit-not-found'; message = 'The repository is available but does not contain the recorded commit.' } }
    return [pscustomobject]@{ status = 'unavailable'; message = $fetch.message }
}

function Restore-ItlExternalComponent {
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    $commit = ([string]$Component.commit).ToLowerInvariant()
    $result = [ordered]@{
        componentId = $id
        status = ''
        commit = $commit
        repository = Protect-ItlGitRemoteText -Text $Component.repository
        repositoryPath = ''
        previousCommit = ''
        changed = $false
        detail = ''
        nextAction = ''
    }
    $stop = {
        param([string]$Status, [string]$Detail, [string]$NextAction)
        $result.status = $Status
        $result.detail = $Detail
        $result.nextAction = $NextAction
        [pscustomobject]$result
    }
    $repeat = "repeat component-restore -ComponentId $id"

    if (-not $commit) {
        return (& $stop 'unpinned' 'No commit is recorded for this component.' "Record the full commit id in the component's commit field, or run component-pin -ComponentId $id where its repository is checked out; then $repeat.")
    }
    if (-not (Test-ItlExactGitCommitId -Commit $commit)) {
        return (& $stop 'moving-ref' "'$($Component.commit)' is not a full commit id, so it cannot reproduce one version." "Record the full 40 or 64 character commit id in the component's commit field, then $repeat.")
    }
    if (-not $Component.repositoryPath) {
        return (& $stop 'blocked' 'No local folder is declared.' "Set repositoryPath of the component in .agent-1c/project.json, then $repeat.")
    }
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $target = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, [string]$Component.repositoryPath)).TrimEnd('\', '/')
    $result.repositoryPath = $target
    $separator = [IO.Path]::DirectorySeparatorChar
    if (($projectRoot + $separator).StartsWith($target + $separator, [StringComparison]::OrdinalIgnoreCase)) {
        return (& $stop 'blocked' 'repositoryPath contains the project itself.' "Point repositoryPath to a separate folder, then $repeat.")
    }

    $url = Resolve-ItlComponentGitUrl -Repository $Component.repository
    if ($url.StartsWith('-')) {
        return (& $stop 'blocked' 'The repository address is not valid.' "Correct repository of the component, then $repeat.")
    }

    $exists = Test-Path -LiteralPath $target
    if ($exists -and -not (Test-Path -LiteralPath $target -PathType Container)) {
        return (& $stop 'blocked' 'repositoryPath is a file.' "Move that file or correct repositoryPath, then $repeat.")
    }
    if ($exists -and @(Get-ChildItem -LiteralPath $target -Force | Select-Object -First 1).Count -gt 0) {
        $repository = Get-ItlGitRepositoryState -Path $target
        if (-not $repository.valid) {
            return (& $stop 'blocked' 'The folder is not empty and is not a readable Git repository of its own.' "Move '$target' aside, then $repeat; it is cloned again.")
        }
        $result.previousCommit = $repository.head
        $changeCount = @($repository.changes).Count
        if ($repository.head -ieq $commit) {
            return (& $stop 'current' $(if ($changeCount) { "The recorded commit is checked out. $changeCount uncommitted path(s) were left as they are." } else { 'The recorded commit is already checked out.' }) '')
        }
        if ($changeCount) {
            return (& $stop 'blocked' "$changeCount uncommitted path(s); nothing was changed." "Commit the work in '$target' (or git stash push --include-untracked), then $repeat. To keep your own version instead, commit it and run component-pin -ComponentId $id.")
        }
        if ($repository.branch) {
            return (& $stop 'blocked' "Branch '$($repository.branch)' is checked out at another commit; nothing was changed." "Run git switch --detach in '$target' (the branch keeps its commits), then $repeat. To record the checked out version instead, run component-pin -ComponentId $id.")
        }
        if ($repository.head) {
            $containing = Invoke-ItlComponentGitAttempt -Root $target -Arguments @('for-each-ref', '--count=1', '--format=%(refname)', "--contains=$($repository.head)")
            if (-not $containing.ok -or -not $containing.stdout.Trim()) {
                return (& $stop 'blocked' "Commit $($repository.head) belongs to no branch and would be lost; nothing was changed." "Run git branch <name> $($repository.head) in '$target', then $repeat.")
            }
        }
        $available = Get-ItlComponentPinnedCommit -Root $target -Url $(if ($url) { $url } else { [string](Get-ConfigValueFromObject -Object $Component -Path 'remote' -Default 'origin') }) -Commit $commit
        if ($available.status -ne 'present') {
            return (& $stop $available.status $available.message "Check access to the repository and the recorded commit, then $repeat.")
        }
        # switch, unlike checkout, also refuses to abandon an unfinished merge or rebase.
        $checkout = Invoke-ItlComponentGitAttempt -Root $target -Arguments @('-c', 'advice.detachedHead=false', 'switch', '--detach', '--no-overwrite-ignore', $commit)
        if (-not $checkout.ok) {
            return (& $stop 'blocked' $checkout.message "Resolve the state Git reports in '$target', then $repeat.")
        }
        $result.changed = $true
        return (& $stop 'restored' 'The recorded commit was checked out.' '')
    }

    if (-not $url) {
        return (& $stop 'blocked' 'The folder is missing and no repository address is declared.' "Set repository of the component in .agent-1c/project.json, or clone it into '$target'; then $repeat.")
    }
    $parent = Split-Path -Parent $target
    $leaf = Split-Path -Leaf $target
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    # The lifecycle lock excludes another restore inside this project, so an
    # own-named leftover here belongs to an interrupted run.
    if ($target.StartsWith($projectRoot + $separator, [StringComparison]::OrdinalIgnoreCase)) {
        $leftover = '^' + [regex]::Escape(".$leaf.itl-restore-") + '[0-9a-f]{32}$'
        foreach ($stale in @(Get-ChildItem -LiteralPath $parent -Directory -Force | Where-Object { $_.Name -match $leftover })) {
            Remove-Item -LiteralPath $stale.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    # The clone becomes visible at its own path only when it is complete.
    $temporary = Join-Path $parent (".$leaf.itl-restore-" + [guid]::NewGuid().ToString('N'))
    try {
        $clone = Invoke-ItlComponentGitAttempt -Root $parent -TimeoutSeconds 1800 -Arguments @('clone', '--no-checkout', '--config', 'core.longpaths=true', '--', $url, $temporary)
        if (-not $clone.ok) {
            return (& $stop 'unavailable' $clone.message "Check access to the repository, then $repeat.")
        }
        $available = Get-ItlComponentPinnedCommit -Root $temporary -Url $url -Commit $commit
        if ($available.status -ne 'present') {
            return (& $stop $available.status $available.message "Check the recorded commit and that it was pushed, then $repeat.")
        }
        $checkout = Invoke-ItlComponentGitAttempt -Root $temporary -TimeoutSeconds 1800 -Arguments @('-c', 'advice.detachedHead=false', 'checkout', '--detach', $commit)
        $cloned = Get-ItlGitRepositoryState -Path $temporary
        if (-not $checkout.ok -or $cloned.head -ine $commit) {
            return (& $stop 'blocked' "The clone could not be checked out: $($checkout.message)" "Correct the reported cause, then $repeat.")
        }
        if ($exists) { [IO.Directory]::Delete($target) }
        [IO.Directory]::Move($temporary, $target)
    } finally {
        if (Test-Path -LiteralPath $temporary) {
            Remove-Item -LiteralPath $temporary -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    $result.changed = $true
    return (& $stop 'restored' 'The repository was cloned and the recorded commit was checked out.' '')
}

function Restore-ItlExternalComponents {
    param([string]$ComponentId = '')

    if ($ComponentId) {
        $component = Resolve-ItlProjectComponent -ComponentId $ComponentId
        if ($component.sourceProvider -ne 'git') {
            throw "ITL_COMPONENT_RESTORE_PROVIDER: component '$ComponentId' uses provider '$($component.sourceProvider)'; only external Git components are restored. See component-delivery-report -ComponentId $ComponentId for its route."
        }
        if ((Get-ItlComponentGitLocation -Component $component).owner -eq 'project') {
            throw "ITL_COMPONENT_RESTORE_PROJECT_OWNED: component '$ComponentId' lives in the project repository, so the project commit already restores it. Nothing else is needed."
        }
        $components = @($component)
    } else {
        $components = @(Get-ItlProjectComponents | Where-Object {
            $_.sourceProvider -eq 'git' -and (Get-ItlComponentGitLocation -Component $_).owner -ne 'project'
        })
    }

    $projectPrefix = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $entries = @(foreach ($component in $components) {
        Set-RunStage -Stage 'component-restore' -Detail "Restoring component '$($component.componentId)'."
        # One component must not hide or stop the others.
        try { $entry = Invoke-WithRunStatusHeartbeat { Restore-ItlExternalComponent -Component $component } }
        catch {
            $entry = [pscustomobject][ordered]@{
                componentId = [string]$component.componentId; status = 'blocked'; commit = [string]$component.commit
                repository = Protect-ItlGitRemoteText -Text $component.repository; repositoryPath = [string]$component.repositoryPath
                previousCommit = ''; changed = $false; detail = Protect-ItlGitRemoteText -Text $_.Exception.Message
                nextAction = "Correct the reported cause, then repeat component-restore -ComponentId $($component.componentId)."
            }
        }
        if ($entry.status -in @('current', 'restored') -and $entry.repositoryPath.StartsWith($projectPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            $relative = $entry.repositoryPath.Substring($projectPrefix.Length).Replace('\', '/')
            if ((Invoke-ItlComponentGitAttempt -Root $script:ProjectRoot -Arguments @('check-ignore', '--quiet', '--', $relative)).exitCode -eq 1) {
                Write-Warning "ITL_COMPONENT_FOLDER_NOT_IGNORED: '$relative' is a separate repository inside the project and is not ignored, so the project looks changed. Add '/$relative/' to .gitignore and commit it."
            }
        }
        $entry
    })
    return [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-component-restore'
        projectRoot = $script:ProjectRoot
        status = $(if (@($entries | Where-Object { $_.status -notin @('current', 'restored') }).Count) { 'incomplete' } else { 'complete' })
        components = $entries
    }
}

function Invoke-ItlComponentRestoreAction {
    param([string]$ComponentId = '')

    $report = Restore-ItlExternalComponents -ComponentId $ComponentId
    $report | ConvertTo-Json -Depth 12
    $failed = @($report.components | Where-Object { $_.status -notin @('current', 'restored') })
    if ($failed.Count) {
        $actions = @($failed | ForEach-Object { "$($_.componentId): $($_.nextAction)" }) -join ' '
        Set-RunFailureContext -RequiredAction $actions
        throw "ITL_COMPONENT_RESTORE_INCOMPLETE: $(@($failed | ForEach-Object { "$($_.componentId) ($($_.status))" }) -join ', '). $actions"
    }
}

function Get-ItlUnfinishedStorageTransfers {
    # The branch state remains the only owner of a transfer; this only reads it.
    param([Parameter(Mandatory)][string]$ComponentId)

    $primary = Get-ItlPrimaryComponent
    foreach ($path in @(Get-DevBranchStateFiles | ForEach-Object { $_.FullName })) {
        try { $state = Read-DevBranchStateFile -Path $path }
        catch {
            Write-Warning "ITL_COMPONENT_TRANSFER_STATE_UNREADABLE: '$path' was not checked for an unfinished storage transfer. $($_.Exception.Message)"
            continue
        }
        $record = Get-RepositoryTransferRecord -State $state
        # Only an extension transfer names its component; the other records belong to the main configuration.
        $owner = [string](Get-RepositoryTransferValue -Record $record -Name 'componentId' -Default '')
        if (-not $owner -and $null -ne $primary) { $owner = [string]$primary.componentId }
        if ($owner -cne $ComponentId) { continue }
        $stage = [string](Get-RepositoryTransferValue -Record $record -Name 'stage' -Default '')
        if ($stage -and $stage -notin @('completed', 'cancelled')) {
            [pscustomobject]@{
                branch = [string](Get-StateValue -State $state -Name 'devBranch' -Default '')
                worktreePath = [string](Get-StateValue -State $state -Name 'worktreePath' -Default ([string]$state.stateProjectRoot))
                stage = $stage
            }
        }
    }
}

function Get-ItlComponentProviderConflicts {
    # A provider edited by hand can contradict the recorded delivery state.
    if (-not (Test-ItlDeclaredComponents)) { return }
    foreach ($component in @(Get-ItlProjectComponents | Where-Object { $_.sourceProvider -ne 'onec-storage' -and $_.kind -like 'onec-*' })) {
        foreach ($transfer in @(Get-ItlUnfinishedStorageTransfers -ComponentId $component.componentId)) {
            [pscustomobject][ordered]@{
                componentId = [string]$component.componentId
                code = 'ITL_COMPONENT_TRANSFER_UNFINISHED'
                detail = "Component '$($component.componentId)' uses provider '$($component.sourceProvider)', but branch '$($transfer.branch)' has a storage transfer at stage '$($transfer.stage)'."
                nextAction = "In '$($transfer.worktreePath)' run component-provider-transition -ComponentId $($component.componentId) -ComponentSourceProvider onec-storage, then finish the transfer (repository-transfer -RepositoryTransferStep status) or cancel it."
            }
        }
    }
}

function Set-ItlComponentProviderText {
    # Replaces one value and leaves every other byte of project.json alone.
    param([string]$Text, [string]$ComponentId, [string]$Provider)

    $found = @()
    foreach ($member in @((Read-ItlJsoncDocument -Text $Text).Root.Members | Where-Object { $_.Name -ceq 'components' })) {
        foreach ($item in @($member.Value.Items)) {
            $itemText = $Text.Substring($item.Start, $item.End - $item.Start)
            if ((ConvertTo-ItlProjectComponent -Component ($itemText | ConvertFrom-Json)).componentId -ceq $ComponentId) { $found += $item }
        }
    }
    if ($found.Count -ne 1) {
        throw "ITL_COMPONENT_NOT_FOUND: component '$ComponentId' changed in project.json while its provider was being changed. Repeat the action."
    }
    $item = $found[0]
    $updated = Set-ItlJsoncObjectProperty -Text $Text.Substring($item.Start, $item.End - $item.Start) -PropertyPath @('sourceProvider') -Value $Provider
    return $Text.Substring(0, $item.Start) + $updated + $Text.Substring($item.End)
}

function Set-ItlComponentSourceProvider {
    param([string]$ComponentId = '', [string]$Provider = '')

    if (-not $ComponentId -or -not $Provider) {
        throw 'ITL_COMPONENT_TRANSITION_INPUT: pass -ComponentId and -ComponentSourceProvider git, onec-storage or local.'
    }
    if (-not (Test-ItlDeclaredComponents)) {
        throw 'ITL_COMPONENT_TRANSITION_UNDECLARED: this project declares no components and keeps its project-level setting. Declare them in .agent-1c/project.json first; list-components shows the current inventory.'
    }
    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId
    $result = [ordered]@{
        schemaVersion = 1
        kind = 'itl-component-provider-transition'
        componentId = $ComponentId
        previousProvider = [string]$component.sourceProvider
        sourceProvider = $Provider
        changed = $false
        configPath = [string]$script:ConfigPath
        nextAction = ''
        conflicts = @()
    }
    if ($component.sourceProvider -ceq $Provider) {
        $result.conflicts = @(Get-ItlComponentProviderConflicts | Where-Object { $_.componentId -ceq $ComponentId })
        return [pscustomobject]$result
    }

    $primary = Get-ItlPrimaryComponent
    $isPrimary = $null -ne $primary -and $primary.componentId -ceq $ComponentId
    # Returning to storage stays possible: it is how such a transfer is finished.
    if ($Provider -ne 'onec-storage') {
        $transfers = @(Get-ItlUnfinishedStorageTransfers -ComponentId $ComponentId)
        if ($transfers.Count) {
            $list = @($transfers | ForEach-Object { "'$($_.branch)' (stage $($_.stage), '$($_.worktreePath)')" }) -join ', '
            $return = $(if ($component.sourceProvider -ne 'onec-storage') { "first run component-provider-transition -ComponentId $ComponentId -ComponentSourceProvider onec-storage there, then " } else { '' })
            throw "ITL_COMPONENT_TRANSITION_TRANSFER_UNFINISHED: component '$ComponentId' has an unfinished storage transfer in: $list. In that worktree ${return}see repository-transfer -RepositoryTransferStep status and either finish it or run -RepositoryTransferStep cancel. Then repeat the transition."
        }
    }

    $bytes = [IO.File]::ReadAllBytes($script:ConfigPath)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $text = Set-ItlComponentProviderText -Text (Read-Utf8Text -Path $script:ConfigPath) -ComponentId $ComponentId -Provider $Provider

    # Check the target exactly as its owners will read it after the change.
    $previousConfig = $script:Config
    try {
        $script:Config = $text | ConvertFrom-Json
        $candidate = Resolve-ItlProjectComponent -ComponentId $ComponentId
        if ($Provider -eq 'onec-storage') {
            $problem = Get-ItlStorageRouteProblem -Component $candidate
            if ($problem) { throw $problem }
            if (-not [string](Get-Setting -EnvName 'REPOSITORY_PATH' -ConfigName 'repositoryPath' -Default '')) {
                throw "ITL_COMPONENT_TRANSITION_STORAGE_UNCONFIGURED: no 1C storage is configured for this project. Set REPOSITORY_PATH in .dev.env (or repositoryPath in project.json), then repeat the transition."
            }
        } elseif ($Provider -eq 'git') {
            if ($isPrimary) { Get-ItlGitMasterSource | Out-Null }
            Assert-ItlComponentGitPlanExact -Plan (Get-ItlComponentDeliveryPlan -ComponentId $ComponentId)
        }
    } finally {
        $script:Config = $previousConfig
    }

    # The current source must be committed too: its uncommitted part would
    # otherwise be delivered by the new provider without anyone choosing it.
    $gitView = $(if ($component.sourceProvider -eq 'git') { Get-ItlComponentGitLocation -Component $component } else { $null })
    $sourceRoot = $(if ($null -ne $gitView -and $gitView.available) { $gitView.root } else { [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/') })
    $scope = @(if ($null -ne $gitView -and $gitView.available) { $gitView.scopePaths } else {
        foreach ($path in @(Get-ItlComponentAbsolutePaths -Component $component)) {
            if ($path.StartsWith($sourceRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { $path.Substring($sourceRoot.Length + 1).Replace('\', '/').TrimEnd('/') }
        }
    })
    if ($scope.Count) {
        $changes = @(Get-GitPathListAt -Root $sourceRoot -CheckFileScan -Arguments (@('status', '--porcelain=v1', '-z', '--untracked-files=all', '--') + @($scope | ForEach-Object { ':(literal)' + $_ })))
        if ($changes.Count) {
            throw "ITL_COMPONENT_GIT_SOURCE_MODIFIED: component '$ComponentId' has uncommitted changes in '$sourceRoot' under: $($scope -join ', '). Commit them there, then repeat the transition."
        }
    }

    Write-Utf8TextAtomic -Path $script:ConfigPath -Value $(if ($hasBom) { [string][char]0xFEFF + $text } else { $text })
    Read-ProjectConfig
    $result.changed = $true
    $result.nextAction = 'Review and commit .agent-1c/project.json so every worktree receives the same provider.'
    if ($isPrimary -and $Provider -eq 'onec-storage') {
        $result.nextAction += ' Before the next sync-master bring the storage to the committed Git source: sync-master will again take src/cf from the source infobase.'
    }
    $result.conflicts = @(Get-ItlComponentProviderConflicts | Where-Object { $_.componentId -ceq $ComponentId })
    return [pscustomobject]$result
}
