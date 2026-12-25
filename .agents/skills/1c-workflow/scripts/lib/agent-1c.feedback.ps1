function Get-ItlFeedbackHash {
    param([string]$Text,[byte[]]$Key)
    $algorithm = if ($Key) { [Security.Cryptography.HMACSHA256]::new($Key) } else { [Security.Cryptography.SHA256]::Create() }
    try { return [BitConverter]::ToString($algorithm.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-','').ToLowerInvariant() }
    finally { $algorithm.Dispose() }
}

function Get-ItlFeedbackContext {
    $root = ([string](Get-GitOutput @('rev-parse','--show-toplevel'))).Trim()
    if ([IO.Path]::GetFullPath($root) -ine $script:ProjectRoot) { throw 'feedback:project-root-required' }
    $worktrees = @(Get-GitWorktrees)
    if (-not $worktrees.Count -or $worktrees[0].bare) { throw 'feedback:main-worktree-unavailable' }
    $main = [IO.Path]::GetFullPath($worktrees[0].path)
    if (-not [IO.Directory]::Exists($main)) { throw 'feedback:main-worktree-unavailable' }
    $git = ([string](Get-GitOutput @('rev-parse','--path-format=absolute','--absolute-git-dir'))).Trim()
    $common = ([string](Get-GitOutput @('rev-parse','--path-format=absolute','--git-common-dir'))).Trim()
    return @{ root=$root; main=$main; git=$git; store=(Join-Path $common 'itl-workflow-feedback'); env=@(Join-Path $main '.dev.env'; Join-Path $root '.dev.env') | Select-Object -Unique }
}

function Get-ItlFeedbackEnv {
    param($Context)
    foreach ($path in $Context.env) {
        if (-not [IO.File]::Exists($path)) { continue }
        foreach ($line in (Read-Utf8Lines $path)) {
            if ($line -notmatch '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { continue }
            $name, $value = $Matches[1], $Matches[2]
            if ($value -match '^("|\x27)(.*)\1$') { $value = $Matches[2] }
            [pscustomobject]@{ key=$name; value=$value }
        }
    }
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
        [pscustomobject]@{ key=[string]$entry.Key; value=[string]$entry.Value }
    }
}

function Assert-ItlFeedbackLocalPermission {
    param($EnvironmentRows)
    if (@($EnvironmentRows | Where-Object { $_.key -eq 'ITL_WORKFLOW_FEEDBACK' -and $_.value -eq 'off' }).Count) {
        throw 'feedback:local-off'
    }
}

function Save-ItlFeedbackPermission {
    # The answer belongs to the project owner and covers the whole clone, so it is
    # kept in the main checkout. Call only with an answer the person has given.
    param($Context,[ValidateSet('on','off')][string]$Value)
    $projectRoot = $script:ProjectRoot
    try {
        $script:ProjectRoot = $Context.main
        Set-DotEnvValues @{ ITL_WORKFLOW_FEEDBACK=$Value }
    } finally { $script:ProjectRoot = $projectRoot }
}

function Get-ItlFeedbackPermissionRequest {
    param($EnvironmentRows,[string]$Given,[string]$Action,[string]$ReportPath,[string]$ReceiptId)
    if ($Given -eq 'once' -or @($EnvironmentRows | Where-Object { $_.key -eq 'ITL_WORKFLOW_FEEDBACK' -and $_.value -eq 'on' }).Count) { return }
    return @{
        status='ask-permission'; reason='owner-permission-not-recorded'; receipt=$ReceiptId; reportPath=$ReportPath
        question='Send reports about ITL Workflow defects to the organization tracker? Answers: always for this project; only this report; keep reports local.'
        continuation="Ask the person once, in their language. Repeat $Action with the same input and -Permission always, once or never. If they keep only this report local, stop here and continue the original task."
    }
}

function Assert-ItlFeedbackFields {
    param([Collections.IDictionary]$Fields,$EnvironmentRows)
    $secrets = @($EnvironmentRows | Where-Object {
        $_.key -match '(?:TOKEN|PASSWORD|PASSWD|PWD|SECRET|API_?KEY|ACCESS_?KEY|PRIVATE_?KEY|CREDENTIAL|CONNECTION_?STRING)' -and
        $_.value -and $_.value.Trim()
    } | ForEach-Object value | Select-Object -Unique)
    foreach ($name in $Fields.Keys) {
        $value = $Fields[$name]
        if ($value -isnot [string] -or $value -match '\x00') { throw "feedback:invalid.$name" }
        $limit = switch ($name) { title { 128 } ref { 256 } report { 255 } default { 2000 } }
        if ($value.Length -gt $limit) { throw "feedback:too-long.$name" }
        if ($value -match '(?im)(?:\b(?:pwd|usr|password|passwd|secret|(?:access_|api_?)?token|api_?key)\s*[:=]\s*\S|\bBearer\s+\S|-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,})|[a-z][a-z0-9+.-]*://[^/\s]+:[^@\s]+@|\b(?:File|Srvr|Ref)\s*=\s*["\x27]|\b[A-Z]:[\\/]|\\\\[^\\\s]+\\)') {
            throw "feedback:sensitive.$name"
        }
        foreach ($secret in $secrets) {
            $comparison = [StringComparison]::Ordinal
            if ($secret.Length -lt 4) {
                if ($value -ceq $secret -or [regex]::IsMatch($value, '(?<!\w)' + [regex]::Escape($secret) + '(?!\w)')) {
                    throw "feedback:sensitive.$name"
                }
            } elseif ($value.IndexOf($secret, $comparison) -ge 0) { throw "feedback:sensitive.$name" }
        }
    }
}

function Read-ItlFeedbackJson {
    param([string]$Path,[long]$MaxBytes=4194304)
    $file = Get-Item -LiteralPath $Path
    if ($file.PSIsContainer -or $file.Length -gt $MaxBytes -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'feedback:invalid-input-file'
    }
    return (Read-Utf8Text $file.FullName | ConvertFrom-Json -ErrorAction Stop)
}

function Get-ItlFeedbackSecret {
    param($Context)
    $path = Join-Path $Context.store 'identity'
    if (-not [IO.File]::Exists($path)) {
        $key = [byte[]]::new(32)
        $random = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $random.GetBytes($key) } finally { $random.Dispose() }
        $temporary = Join-Path $Context.store ([guid]::NewGuid().ToString('N') + '.identity.tmp')
        try {
            [IO.File]::WriteAllBytes($temporary,$key)
            try { [IO.File]::Move($temporary,$path) } catch [IO.IOException] { if (-not [IO.File]::Exists($path)) { throw } }
        } finally { [IO.File]::Delete($temporary) }
    }
    $info = Get-Item -LiteralPath $path
    if ($info.Length -ne 32 -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'feedback:installation-identity-invalid' }
    return ,([IO.File]::ReadAllBytes($path))
}

function Get-ItlFeedbackCapabilities {
    param($Data)
    $value = Get-ItlIncidentValue $Data capabilities
    if (-not $value -or $value.enabled -ne $true -or $value.project_id -ne 931 -or
        $value.project_name -cne 'ITL AI Agent Workflow' -or $value.actor -cne 'ITL Workflow Feedback 931' -or
        $value.destination -cnotmatch '^[a-f0-9]{64}$') { throw 'feedback:organization-route-unavailable' }
    foreach ($property in @('defect','suggestion')) {
        if ((Get-ItlIncidentValue $value.categories $property 0) -le 0) { throw 'feedback:invalid-capabilities' }
    }
    foreach ($property in @('key','generation','ready','affects')) {
        if ((Get-ItlIncidentValue $value.fields $property 0) -le 0) { throw 'feedback:invalid-capabilities' }
    }
    return $value
}

function Get-ItlFeedbackReport {
    param($Context,[string]$ReportPath,$Data,$EnvironmentRows)
    $build = Get-ItlIncidentInstalledBuild $Context.root
    if (-not $build -or $build.commit -cnotmatch '^[a-f0-9]{40}$' -or -not $build.ref) { throw 'feedback:installed-build-unavailable' }
    if ($ReportPath) {
        $handoffs = Get-Item -LiteralPath (Join-Path $Context.root 'handoffs')
        $file = Get-Item -LiteralPath $ReportPath
        if (($handoffs.Attributes -bor $file.Attributes) -band [IO.FileAttributes]::ReparsePoint -or
            $file.DirectoryName -ine $handoffs.FullName -or $file.Extension -ine '.md' -or $file.Length -gt 1048576) {
            throw 'feedback:invalid-handoff-path'
        }
        $handoff = Read-Utf8Text $file.FullName
        $fragment = [regex]::Matches($handoff, '(?ms)^(\x60{3,})itl-feedback[ \t]*\r?\n(.*?)^\1[ \t]*\r?$')
        if ($fragment.Count -ne 1) { throw 'feedback:handoff-feedback-block-required' }
        try { $inputReport = $fragment[0].Groups[2].Value | ConvertFrom-Json -ErrorAction Stop }
        catch { throw 'feedback:invalid-handoff-feedback-block' }
        $key = [string]$inputReport.incidentKey
        if ($key.Length -gt 160 -or $key -cnotmatch '^([A-Za-z0-9_.-]+)@([A-Za-z0-9_.-]+)$') { throw 'feedback:invalid-incident-key' }
        $code, $component = $Matches[1], $Matches[2]
        $fixes = Read-ItlIncidentFixes (Join-Path $Context.root '.agents/skills/1c-workflow/references/known-defects.json')
        $fix = $fixes[$key]
        $generation = if ($fix) { $fix.generation } else { 0 }
        $declared = Get-ItlIncidentValue $inputReport incidentGeneration
        if ($null -eq $declared) { throw 'feedback:handoff-generation-required' }
        if ([string]$declared -cne [string]$generation) { throw 'feedback:handoff-build-generation-mismatch' }
        $report = [ordered]@{ code=$code; component=$component; report=$file.Name; ref=[string]$build.ref; commit=[string]$build.commit }
        foreach ($name in @('client','symptom','steps','expected','actual','workaround')) {
            $report[$name] = Get-ItlIncidentValue $inputReport $name ''
            if ($name -ne 'workaround' -and [string]::IsNullOrWhiteSpace([string]$report[$name])) { throw "feedback:invalid.$name" }
        }
        $report['fixedIn'] = if ($fix) { $fix.fixedIn } else { '' }
        Assert-ItlFeedbackFields $report $EnvironmentRows
        return [ordered]@{ kind='defect'; key=$key; generation=$generation; report=$report; path=$file.FullName }
    }
    $suggestion = Get-ItlIncidentValue $Data suggestion
    if (-not $suggestion -or -not $suggestion.title -or -not $suggestion.description) { throw 'feedback:suggestion-required' }
    $report = [ordered]@{ title=$suggestion.title; description=$suggestion.description; ref=[string]$build.ref; commit=[string]$build.commit }
    Assert-ItlFeedbackFields $report $EnvironmentRows
    return [ordered]@{ kind='suggestion'; key=''; generation=0; report=$report; path='' }
}

function Get-ItlFeedbackCall {
    param([string]$Tool,$Arguments)
    return @{ tool=$Tool; arguments=$Arguments }
}

function Get-ItlFeedbackSearch {
    param($Receipt,$Capabilities)
    $filter = @{ project_id=931 }
    if ($Receipt.kind -eq 'suggestion') {
        return Get-ItlFeedbackCall 'search_tickets' @{ query=$Receipt.report.title; filters=$filter; semantic=$false }
    }
    $filter.custom_fields = @{}
    $filter.custom_fields[[string]$Capabilities.fields.key] = $Receipt.key
    $filter.custom_fields[[string]$Capabilities.fields.generation] = [string]$Receipt.generation
    return Get-ItlFeedbackCall 'search_tickets' @{ filters=$filter; semantic=$false }
}

function Read-ItlFeedbackSearch {
    param($Pages)
    $cursor = ''
    $ids = [Collections.Generic.List[int]]::new()
    foreach ($page in @($Pages)) {
        if (-not $page -or $page.response.ok -ne $true -or $page.response.read_view -ne 'index_snapshot' -or
            $page.response.candidate_window_limited -eq $true -or [string]$page.cursor -cne $cursor) {
            throw 'feedback:search-incomplete'
        }
        $scope = $page.response.project_scope
        if ($scope.project_ids -isnot [array] -or $scope.project_ids.Count -ne 1 -or $scope.project_ids[0] -ne 931 -or
            $scope.unindexed_project_ids -isnot [array] -or $scope.unindexed_project_ids.Count -ne 0 -or
            $scope.pending_project_ids -isnot [array] -or $scope.pending_project_ids.Count -ne 0) {
            throw 'feedback:search-incomplete'
        }
        foreach ($issue in @($page.response.issues)) {
            if (-not $issue -or $issue.id -le 0) { throw 'feedback:search-incomplete' }
            if (-not $ids.Contains([int]$issue.id)) { $ids.Add([int]$issue.id) }
        }
        $cursor = [string]$page.response.next_cursor
    }
    if ($cursor -or -not $Pages) { throw 'feedback:search-incomplete' }
    return ,($ids.ToArray())
}

function Get-ItlFeedbackIssueFields {
    param($Issue)
    $fields = @{}
    foreach ($row in @($Issue.custom_fields)) { if ($row) { $fields[[int]$row.field.id] = [string]$row.value } }
    return $fields
}

function Get-ItlFeedbackFreshTicket {
    param($Read,[string]$Kind,$Capabilities,[int]$Id)
    $issue = $Read.ticket
    $asOf = [double](Get-ItlIncidentValue $Read.freshness last_verified 0)
    $age = ([DateTime]::UtcNow - [DateTime]::new(1970,1,1,0,0,0,[DateTimeKind]::Utc)).TotalSeconds - $asOf
    if (-not $issue -or $Read.ok -ne $true -or $Read.access_check -cne 'fresh' -or $age -gt 300 -or $age -lt -30 -or
        $issue.id -ne $Id -or $issue.project.id -ne 931 -or $issue.project.name -cne 'ITL AI Agent Workflow' -or
        $issue.category.id -ne (Get-ItlIncidentValue $Capabilities.categories $Kind) -or $issue.status.id -le 0) {
        throw 'feedback:fresh-target-required'
    }
    return $issue
}

function Get-ItlFeedbackSummary {
    param($Receipt)
    $prefix = 'ITL: '
    $suffix = ' / ' + $Receipt.generation
    if ($Receipt.variant) { $suffix += ' [' + $Receipt.variant + ']' }
    $key = [string]$Receipt.key
    return $prefix + $key.Substring(0, [Math]::Min($key.Length, 128 - $prefix.Length - $suffix.Length)) + $suffix
}

function Test-ItlFeedbackDefectTicket {
    param($Issue,$Receipt,$Capabilities,[int]$Generation)
    $fields = Get-ItlFeedbackIssueFields $Issue
    return ($fields[[int]$Capabilities.fields.key] -ceq $Receipt.key -and
            $fields[[int]$Capabilities.fields.generation] -ceq ([string]$Generation))
}

function Get-ItlFeedbackPublicationEvidence {
    param($Issue,[int]$Generation)
    $proofs = @{}
    if ($Issue.resolution.name -cne 'fixed') { return $proofs }
    foreach ($note in @($Issue.notes)) {
        if ($note.raw_text -cmatch ('\AITL workflow publication: (develop|master) ([a-f0-9]{40}) / generation ' + $Generation +
            ' / affects (develop(?:,master)?) / status (80|90)\r?\n\r?\n[^\r\n]+; \u043E\u043F\u0435\u0440\u0430\u0446\u0438\u044F itl-source-feedback-proof-([a-f0-9]{64}):0\s*\z')) {
            $channel, $commit, $affects, $status = $Matches[1], $Matches[2], $Matches[3], [int]$Matches[4]
            if (($channel -eq 'master' -and $status -ne 90) -or $Issue.status.id -lt $status) { continue }
            $text = "ITL workflow publication: $channel $commit / generation $Generation / affects $affects / status $status"
            if ((Get-ItlFeedbackHash "$($Issue.id)|$text") -cne $Matches[5]) { continue }
            $proofs[$channel] = @{ channel=$channel; commit=$commit; affects=$affects; status=$status }
        }
    }
    return $proofs
}

function Save-ItlFeedbackReceipt {
    param($Context,$Receipt)
    Write-Utf8TextAtomic (Join-Path $Context.store ($Receipt.id + '.json')) (ConvertTo-Json -InputObject $Receipt -Depth 30)
}

function Get-ItlFeedbackResult {
    param($Receipt,[string]$State,[string]$Reason)
    $result = @{ status=$State; reason=$Reason; receipt=$Receipt.id; reportPath=$Receipt.path; issueId=$Receipt.issueId; url=$Receipt.url }
    if ($Receipt.proof.Count) {
        $result.proof = $Receipt.proof
        $result.installedChannel = $Receipt.report.ref -creplace '^refs/heads/',''
    }
    return $result
}

function Set-ItlFeedbackOperation {
    param($Context,$Receipt,[string]$Action,[string]$Identity,$Request)
    $id = 'itl-feedback-' + $Action + '-' + (Get-ItlFeedbackHash $Identity)
    $Receipt.operation = Get-ItlFeedbackCall 'workflow_feedback' @{ action=$Action; operation_id=$id; request=$Request }
    $Receipt.state = 'pending'
    Save-ItlFeedbackReceipt $Context $Receipt
    return @{ status='write-plan'; receipt=$Receipt.id; operation=$Receipt.operation }
}

function Get-ItlFeedbackStatusCall {
    param($Receipt)
    return Get-ItlFeedbackCall 'workflow_feedback' @{ action='status'; operation_id=$Receipt.operation.arguments.operation_id }
}

function New-ItlFeedbackPlan {
    param($Context,$Receipt,$Data,$Capabilities)
    if ($Receipt.operation) {
        $status = Get-ItlIncidentValue $Data journal
        if (-not $status) { return @{ status='read-journal'; receipt=$Receipt.id; read=(Get-ItlFeedbackStatusCall $Receipt) } }
        if ($status.status -eq 'not_found' -or $status.status -in @('pending','failed','running','busy')) {
            if ($status.status -notin @('not_found','busy') -and ($status.id -cne $Receipt.operation.arguments.operation_id -or $status.actor -cne $Capabilities.actor)) {
                throw 'feedback:journal-mismatch'
            }
            return @{ status='write-plan'; receipt=$Receipt.id; operation=$Receipt.operation }
        }
        if ($status.status -in @('unknown','partial')) {
            # Writer reconciles the same operation and never posts an ambiguous step again.
            if ($status.id -cne $Receipt.operation.arguments.operation_id -or $status.actor -cne $Capabilities.actor) { throw 'feedback:journal-mismatch' }
            return @{ status='write-plan'; receipt=$Receipt.id; operation=$Receipt.operation }
        }
        return Get-ItlFeedbackResult $Receipt 'confirm-required' ([string]$status.status)
    }

    $kind = [string]$Receipt.kind
    $read = Get-ItlIncidentValue $Data ticket
    if (-not $Receipt.issueId) {
        $ids = Read-ItlFeedbackSearch (Get-ItlIncidentValue $Data searchPages)
        $selected = [int](Get-ItlIncidentValue $Data issueId 0)
        if ($kind -eq 'defect') {
            $matches = @()
            foreach ($candidate in $ids) {
                $found = @((Get-ItlIncidentValue $Data tickets @()) | Where-Object { $_.ticket.id -eq $candidate })
                if ($found.Count -ne 1) { throw 'feedback:defect-search-needs-live-tickets' }
                $issue = Get-ItlFeedbackFreshTicket $found[0] $kind $Capabilities $candidate
                if (-not (Test-ItlFeedbackDefectTicket $issue $Receipt $Capabilities $Receipt.generation)) { throw 'feedback:search-target-mismatch' }
                if ($issue.summary -ceq (Get-ItlFeedbackSummary $Receipt)) { $matches += $issue }
            }
            if ($matches.Count -gt 1) { throw 'feedback:ambiguous-canonical-ticket' }
            if ($matches.Count) {
                $issue = $matches[0]
                $reasonKey = [string](Get-ItlIncidentValue $Data distinctCause)
                if ($reasonKey) {
                    if ($Receipt.variant -or $reasonKey -cnotmatch '^[A-Za-z0-9_.-]{3,100}$') { throw 'feedback:invalid-distinct-cause' }
                    $Receipt.variant = 'reason-' + (Get-ItlFeedbackHash $reasonKey)
                    $Receipt.relatedId = $issue.id
                    Save-ItlFeedbackReceipt $Context $Receipt
                    return New-ItlFeedbackPlan $Context $Receipt $Data $Capabilities
                }
                if ($issue.status.id -ge 90) {
                    $proof = Get-ItlFeedbackPublicationEvidence $issue $Receipt.generation
                    $channel = $Receipt.report.ref -creplace '^refs/heads/',''
                    if ($channel -ceq 'master' -and $proof.develop -and $proof.develop.affects -ceq 'develop' -and -not $Receipt.variant) {
                        $Receipt.variant = 'master'
                        $Receipt.relatedId = $issue.id
                        Save-ItlFeedbackReceipt $Context $Receipt
                        return New-ItlFeedbackPlan $Context $Receipt $Data $Capabilities
                    }
                    $Receipt.state = 'complete'; $Receipt.issueId = $issue.id; $Receipt.url = $issue.url
                    $Receipt.proof = @($proof.Values)
                    Save-ItlFeedbackReceipt $Context $Receipt
                    return Get-ItlFeedbackResult $Receipt 'closed' 'see-publication'
                }
                $Receipt.issueId = $issue.id
                $read = @($Data.tickets | Where-Object { $_.ticket.id -eq $issue.id })[0]
            }
            if ($Receipt.generation -gt 0 -and -not $Receipt.relatedId) {
                $previous = Read-ItlFeedbackSearch (Get-ItlIncidentValue $Data previousSearchPages)
                foreach ($candidate in $previous) {
                    $found = @((Get-ItlIncidentValue $Data previousTickets @()) | Where-Object { $_.ticket.id -eq $candidate })
                    if ($found.Count -ne 1) { throw 'feedback:previous-generation-needs-live-tickets' }
                    $prior = Get-ItlFeedbackFreshTicket $found[0] $kind $Capabilities $candidate
                    if (-not (Test-ItlFeedbackDefectTicket $prior $Receipt $Capabilities ($Receipt.generation - 1))) { throw 'feedback:previous-target-mismatch' }
                    if ($prior.summary -ceq (Get-ItlFeedbackSummary @{key=$Receipt.key;generation=($Receipt.generation-1);variant=''})) {
                        if ($Receipt.relatedId) { throw 'feedback:ambiguous-previous-ticket' }
                        $Receipt.relatedId = $prior.id
                    }
                }
            }
        } elseif ($selected) {
            if ($ids -notcontains $selected) { throw 'feedback:target-not-found-in-search' }
            $issue = Get-ItlFeedbackFreshTicket $read $kind $Capabilities $selected
            if ($issue.status.id -ge 90) { throw 'feedback:suggestion-is-closed' }
            $Receipt.issueId = $issue.id
        }
        if (-not $Receipt.issueId) {
            if ($kind -eq 'defect') {
                $identity = "931|defect|$($Receipt.key)|$($Receipt.generation)|$($Receipt.variant)"
                $request = @{ kind=$kind; key=$Receipt.key; generation=$Receipt.generation; variant=$Receipt.variant }
            } else {
                $identity = $Receipt.id
                $request = @{ kind=$kind; title=$Receipt.report.title; description=$Receipt.report.description; ref=$Receipt.report.ref; commit=$Receipt.report.commit }
            }
            return Set-ItlFeedbackOperation $Context $Receipt create $identity $request
        }
    }

    $issue = Get-ItlFeedbackFreshTicket $read $kind $Capabilities $Receipt.issueId
    if ($kind -eq 'defect' -and (-not (Test-ItlFeedbackDefectTicket $issue $Receipt $Capabilities $Receipt.generation) -or
        $issue.summary -cne (Get-ItlFeedbackSummary $Receipt))) { throw 'feedback:target-case-changed' }
    if ($issue.status.id -ge 90) { throw 'feedback:target-is-closed' }
    if (-not $Receipt.observed) {
        $baseKey = "931|defect|$($Receipt.key)|$($Receipt.generation)|"
        $identity = if ($kind -eq 'defect') {
            "$baseKey$($Receipt.variant)|$($Receipt.report.alias)|$($Receipt.report.ref)|$($Receipt.report.commit)"
        } else { "$($Receipt.id)|$($Receipt.issueId)" }
        return Set-ItlFeedbackOperation $Context $Receipt observe $identity @{ kind=$kind; issue_id=$Receipt.issueId; report=$Receipt.report }
    }
    if ($Receipt.relatedId -and -not (@($issue.relationships | Where-Object {
        $_.issue.id -eq $Receipt.relatedId -and $_.type.name -eq 'related-to'
    }).Count)) {
        $null = Get-ItlFeedbackFreshTicket (Get-ItlIncidentValue $Data relatedTicket) $kind $Capabilities $Receipt.relatedId
        $inspect = Get-ItlIncidentValue $Data inspect
        if (-not $inspect.expected_version -or $inspect.issue.id -ne $issue.id -or $inspect.issue.project.id -ne 931) {
            throw 'feedback:fresh-inspection-required'
        }
        $identity = "$($issue.id)|$($Receipt.relatedId)|$($inspect.expected_version)"
        return Set-ItlFeedbackOperation $Context $Receipt relate $identity @{
            kind=$kind; issue_id=$issue.id; related_issue_id=$Receipt.relatedId; expected_version=$inspect.expected_version
        }
    }
    $Receipt.state = 'complete'; $Receipt.url = $issue.url
    Save-ItlFeedbackReceipt $Context $Receipt
    return Get-ItlFeedbackResult $Receipt 'confirmed' 'delivered'
}

function Confirm-ItlFeedbackOperation {
    param($Context,$Receipt,$Data)
    if (-not $Receipt.operation) { return Get-ItlFeedbackResult $Receipt $Receipt.state 'no-outstanding-operation' }
    $journal = Get-ItlIncidentValue $Data journal
    $arguments = $Receipt.operation.arguments
    if ($journal.id -cne $arguments.operation_id -or $journal.actor -cne $Receipt.capabilities.actor) {
        return Get-ItlFeedbackResult $Receipt 'pending' 'journal-not-confirmed'
    }
    if ($journal.status -eq 'conflict' -and $arguments.action -eq 'relate') {
        $Receipt.operation = $null
        Save-ItlFeedbackReceipt $Context $Receipt
        return Get-ItlFeedbackResult $Receipt 'pending' 'reinspect-relationship'
    }
    if ($journal.status -in @('cancelled','access_removed')) {
        $Receipt.state = 'stopped'
        Save-ItlFeedbackReceipt $Context $Receipt
        return Get-ItlFeedbackResult $Receipt 'local-only' ([string]$journal.status)
    }
    $step = @($journal.steps)[0]
    if ($journal.status -ne 'succeeded' -or $step.status -ne 'succeeded' -or $step.result.issue_id -le 0) {
        if ($journal.status -in @('unknown','partial')) {
            $Receipt.operatorRequired = $true
            Save-ItlFeedbackReceipt $Context $Receipt
        }
        $result = Get-ItlFeedbackResult $Receipt 'pending' ([string]$journal.status)
        $result.operationId = $arguments.operation_id
        return $result
    }
    $targetId = [int]$step.result.issue_id
    if ($Receipt.issueId -and $Receipt.issueId -ne $targetId) { throw 'feedback:confirmed-target-mismatch' }
    $issue = Get-ItlFeedbackFreshTicket (Get-ItlIncidentValue $Data ticket) $Receipt.kind $Receipt.capabilities $targetId
    if ($Receipt.kind -eq 'defect') { $Receipt.proof = @((Get-ItlFeedbackPublicationEvidence $issue $Receipt.generation).Values) }
    if ($Receipt.kind -eq 'defect' -and (-not (Test-ItlFeedbackDefectTicket $issue $Receipt $Receipt.capabilities $Receipt.generation) -or
        $issue.summary -cne (Get-ItlFeedbackSummary $Receipt))) { throw 'feedback:confirmed-case-mismatch' }
    if ($arguments.action -eq 'observe') {
        $note = @($issue.notes | Where-Object { $_.id -eq $step.result.note_id })
        $marker = [regex]::Escape($arguments.operation_id) + ':0\s*$'
        if ($note.Count -ne 1 -or $note[0].raw_text -notmatch $marker) { throw 'feedback:confirmed-note-mismatch' }
        if ($Receipt.kind -eq 'defect') {
            foreach ($key in @('alias','ref','commit')) {
                $line = '(?m)^' + $key + ': ' + [regex]::Escape([string](Get-ItlIncidentValue $Receipt.report $key)) + '\r?$'
                if ($note[0].raw_text -cnotmatch $line) { throw 'feedback:confirmed-observation-mismatch' }
            }
        }
        $Receipt.observed = $true
    }
    if ($arguments.action -eq 'relate' -and -not @($issue.relationships | Where-Object {
        $_.issue.id -eq $Receipt.relatedId -and $_.type.name -eq 'related-to'
    }).Count) { throw 'feedback:confirmed-relationship-mismatch' }
    $Receipt.issueId = $targetId
    $Receipt.url = $issue.url
    $Receipt.operation = $null
    $Receipt.operatorRequired = $false
    $Receipt.state = if (($Receipt.kind -eq 'suggestion' -and $arguments.action -eq 'create') -or
        $arguments.action -eq 'relate' -or ($Receipt.observed -and -not $Receipt.relatedId)) { 'complete' } else { 'pending' }
    Save-ItlFeedbackReceipt $Context $Receipt
    if ($Receipt.state -eq 'complete') { return Get-ItlFeedbackResult $Receipt 'confirmed' 'delivered' }
    return Get-ItlFeedbackResult $Receipt 'pending' 'continue-with-fresh-ticket'
}

function Invoke-ItlFeedback {
    param($Context,[string]$Action,[string]$ReportPath,[string]$DataPath,[string]$ReceiptId,[switch]$Cancel,[string]$Permission='')
    if ($Permission -and $Action -notin @('Prepare','Plan')) { throw 'feedback:permission-requires-prepare-or-plan' }
    if ($Permission -in @('always','never')) {
        Save-ItlFeedbackPermission $Context $(if ($Permission -eq 'always') { 'on' } else { 'off' })
    }
    if ($Cancel -and $Action -ne 'Confirm') { throw 'feedback:cancel-requires-confirm' }
    $envRows = @(Get-ItlFeedbackEnv $Context)
    if ($Action -notin @('Confirm','Pending')) { Assert-ItlFeedbackLocalPermission $envRows }
    $data = if ($DataPath) { Read-ItlFeedbackJson $DataPath }
    if ($Action -eq 'Prepare' -and -not (Get-ItlIncidentValue $data capabilities) -and
        (Get-ItlIncidentValue $data enabled) -is [bool]) {
        return @{
            status = 'local-only'
            reason = 'capabilities-data-shape'
            reportPath = $ReportPath
            continuation = 'Put the exact workflow_feedback capabilities response under the capabilities key, preserve suggestion if present, and repeat Prepare with the corrected DataPath.'
        }
    }
    if (-not [IO.Directory]::Exists($Context.store)) {
        if ($Action -eq 'Pending') {
            Assert-ItlFeedbackLocalPermission $envRows
            return @{ status='pending'; receipts=@() }
        }
        [void][IO.Directory]::CreateDirectory($Context.store)
    }
    if ((Get-Item -LiteralPath $Context.store).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'feedback:unsafe-receipt-directory' }
    if ($Action -eq 'Prepare') {
        $prepared = Get-ItlFeedbackReport $Context $ReportPath $data $envRows
        if (-not (Get-ItlIncidentValue $data capabilities)) {
            return @{ status='read-capabilities'; read=(Get-ItlFeedbackCall 'workflow_feedback' @{ action='capabilities' }) }
        }
        $caps = Get-ItlFeedbackCapabilities $data
        $request = Get-ItlFeedbackPermissionRequest $envRows $Permission $Action $ReportPath ''
        if ($request) { return $request }
        $receipt = [ordered]@{ schema=1; id=[guid]::NewGuid().ToString('N'); created=[DateTime]::UtcNow.ToString('o');
            root=$Context.root; git=$Context.git; capabilities=$caps; kind=$prepared.kind; key=$prepared.key;
            generation=$prepared.generation; path=$prepared.path; report=$prepared.report; variant=''; relatedId=0;
            state='pending'; operation=$null; issueId=0; url=''; observed=$false; operatorRequired=$false; proof=@()
            permission=$(if ($Permission -eq 'once') { 'once' } else { '' }) }
        if ($receipt.kind -eq 'defect') {
            $receipt.report.alias = Get-ItlFeedbackHash "931|defect|$($receipt.key)|$($receipt.generation)|" (Get-ItlFeedbackSecret $Context)
        }
        Save-ItlFeedbackReceipt $Context $receipt
        $result = @{ status='read-target'; receipt=$receipt.id; read=(Get-ItlFeedbackSearch $receipt $caps) }
        if ($receipt.generation -gt 0) {
            $result.previous = Get-ItlFeedbackSearch @{ kind='defect'; key=$receipt.key; generation=($receipt.generation - 1) } $caps
        }
        return $result
    }

    if ($Action -eq 'Pending') {
        $results = [Collections.Generic.List[object]]::new()
        foreach ($file in @(Get-ChildItem -LiteralPath $Context.store -Filter '*.json' -File | Sort-Object LastWriteTimeUtc)) {
            if ($file.BaseName -cnotmatch '^[a-f0-9]{32}$') { continue }
            try {
                $receipt = Read-ItlFeedbackJson $file.FullName
                if (([datetime]$receipt.created).ToUniversalTime() -lt [DateTime]::UtcNow.AddDays(-90)) {
                    [IO.File]::Delete($file.FullName)
                    continue
                }
            } catch { continue }
            if ($receipt.root -ine $Context.root -or $receipt.git -ine $Context.git -or $receipt.state -ne 'pending') { continue }
            if ($receipt.operation -and (Get-ItlIncidentValue $receipt 'operatorRequired' $false)) { continue }
            if ($results.Count -lt 5) { $results.Add((Get-ItlFeedbackResult $receipt 'pending' 'resume-with-plan')) }
        }
        Assert-ItlFeedbackLocalPermission $envRows
        return @{ status='pending'; receipts=$results.ToArray() }
    }

    if (-not $ReceiptId) { throw 'feedback:receipt-required' }
    $receiptPath = Join-Path $Context.store ($ReceiptId + '.json')
    # Serialize updates to one receipt across local processes. A sibling
    # worktree can never claim it, including for an already prepared plan.
    try { $lease = [IO.FileStream]::new($receiptPath + '.lock',[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose) }
    catch [IO.IOException] { return @{ status='pending'; reason='receipt-busy'; receipt=$ReceiptId } }
    try {
        $receipt = Read-ItlFeedbackJson $receiptPath
        if ($receipt.schema -ne 1 -or $receipt.id -cne $ReceiptId -or
            $receipt.root -ine $Context.root -or $receipt.git -ine $Context.git) { throw 'feedback:receipt-source-mismatch' }
        if (([datetime]$receipt.created).ToUniversalTime() -lt [DateTime]::UtcNow.AddDays(-90)) { throw 'feedback:receipt-expired' }
        if ($receipt.state -eq 'complete') { return Get-ItlFeedbackResult $receipt 'confirmed' 'already-complete' }
        if ($receipt.state -eq 'stopped') { return Get-ItlFeedbackResult $receipt 'local-only' 'receipt-stopped' }
        if ($Cancel) {
            $receipt.state = 'stopped'
            Save-ItlFeedbackReceipt $Context $receipt
            return Get-ItlFeedbackResult $receipt 'local-only' 'cancelled-by-user'
        }
        if ($Action -eq 'Confirm') { return Confirm-ItlFeedbackOperation $Context $receipt $data }
        $caps = Get-ItlFeedbackCapabilities $data
        $given = if ($Permission) { $Permission } else { [string](Get-ItlIncidentValue $receipt permission '') }
        $request = Get-ItlFeedbackPermissionRequest $envRows $given $Action $receipt.path $receipt.id
        if ($request) { return $request }
        if ($Permission -eq 'once') {
            $receipt | Add-Member -NotePropertyName permission -NotePropertyValue once -Force
            Save-ItlFeedbackReceipt $Context $receipt
        }
        foreach ($field in @('destination','categories','fields')) {
            if ((ConvertTo-Json -InputObject (Get-ItlIncidentValue $caps $field) -Compress) -cne
                (ConvertTo-Json -InputObject (Get-ItlIncidentValue $receipt.capabilities $field) -Compress)) {
                throw 'feedback:receipt-destination-changed'
            }
        }
        $reportFields = [ordered]@{}
        foreach ($property in $receipt.report.PSObject.Properties) { $reportFields[$property.Name] = $property.Value }
        Assert-ItlFeedbackFields $reportFields $envRows
        if (-not $receipt.operation -and -not (Get-ItlIncidentValue $data searchPages) -and -not $receipt.issueId) {
            $result = @{ status='read-target'; receipt=$receipt.id; read=(Get-ItlFeedbackSearch $receipt $caps) }
            if ($receipt.generation -gt 0 -and -not $receipt.relatedId) {
                $result.previous = Get-ItlFeedbackSearch @{ kind='defect'; key=$receipt.key; generation=($receipt.generation-1) } $caps
            }
            return $result
        }
        return New-ItlFeedbackPlan $Context $receipt $data $caps
    } finally { $lease.Dispose() }
}
