$script:SourceFeedbackRegistry = '.agents/skills/1c-workflow/references/known-defects.json'

function Get-SourceFeedbackConfiguration {
    param($Configuration)
    if ($Configuration.configured -ne $true -or $Configuration.project_id -ne 931 -or
        $Configuration.project_name -cne 'ITL AI Agent Workflow' -or $Configuration.ready_tag_id -le 0) {
        throw 'feedback:project-configuration-unavailable'
    }
    foreach ($name in @('defect','suggestion')) {
        if ((Get-ItlIncidentValue $Configuration.categories $name 0) -le 0) { throw 'feedback:invalid-categories' }
    }
    foreach ($name in @('key','generation','ready','affects')) {
        if ((Get-ItlIncidentValue $Configuration.fields $name 0) -le 0) { throw 'feedback:invalid-fields' }
    }
    return $Configuration
}

function Get-SourceFeedbackTicketRead {
    param([int]$Id)
    Get-ItlFeedbackCall 'read_ticket' @{url_or_id=[string]$Id; include_comments=$true; include_attachments=$false}
}

function Get-SourceFeedbackKind {
    param($Configuration,$Read)
    if ($Read.ticket.category.id -eq $Configuration.categories.defect) { return 'defect' }
    if ($Read.ticket.category.id -eq $Configuration.categories.suggestion) { return 'suggestion' }
    throw 'feedback:unexpected-category'
}

function Get-SourceFeedbackCase {
    param($Configuration,$Ticket,[string]$Kind)
    if ($Kind -eq 'suggestion') { return @{ key=''; generation=0; affects='develop,master' } }
    $fields = Get-ItlFeedbackIssueFields $Ticket
    $key = $fields[[int]$Configuration.fields.key]
    $observed = $fields[[int]$Configuration.fields.generation]
    $generation = 0
    if ($key -cnotmatch '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$' -or $observed -cnotmatch '^(0|[1-9][0-9]*)$' -or
        -not [int]::TryParse($observed,[ref]$generation) -or $generation -eq [int]::MaxValue) {
        throw 'feedback:invalid-defect-case'
    }
    if ($Ticket.summary -cmatch ' \[(master|reason-[a-f0-9]{64})\]$') {
        $variant = $Matches[1]
        if ($Ticket.summary -ceq (Get-ItlFeedbackSummary @{key=$key;generation=$generation;variant=$variant})) {
            throw 'feedback:related-case-needs-canonical-key'
        }
    }
    return @{ key=$key; generation=$generation; affects=$fields[[int]$Configuration.fields.affects] }
}

function Test-SourceFeedbackCommit {
    param([string]$Commit)
    if ($Commit -cnotmatch '^[a-f0-9]{40}$') { return $false }
    $result = Invoke-DeliveryGit @('cat-file','-t',$Commit) -AllowFailure
    return $result.exitCode -eq 0 -and $result.stdout.Trim() -ceq 'commit'
}

function Test-SourceFeedbackAncestor {
    param([string]$Commit,[string]$Tip)
    if (-not $Commit -or -not $Tip) { return $false }
    return (Invoke-DeliveryGit @('merge-base','--is-ancestor',$Commit,$Tip) -AllowFailure).exitCode -eq 0
}

function Read-SourceFeedbackFix {
    param([string]$Commit,[string]$Key)
    $result = Invoke-DeliveryGit @('show',($Commit + ':' + $script:SourceFeedbackRegistry)) -AllowFailure
    if ($result.exitCode -ne 0) { return $null }
    $fixes = Get-ItlIncidentFixes ($result.stdout | ConvertFrom-Json -ErrorAction Stop)
    return $fixes[$Key]
}

function Get-SourceFeedbackWrite {
    param([string]$Kind,[string]$Identity,$Step)
    $operation = 'itl-source-feedback-' + $Kind + '-' + (Get-ItlFeedbackHash $Identity)
    $Step.project_id = 931
    return @{ status='write-plan'; operation=(Get-ItlFeedbackCall 'execute_write' @{operation_id=$operation; steps=@($Step)}) }
}

function Get-SourceFeedbackInspect {
    param($Ticket,$Inspect)
    if (-not $Inspect.expected_version -or $Inspect.issue.id -ne $Ticket.id -or
        $Inspect.issue.project.id -ne 931 -or $Inspect.issue.status.id -ne $Ticket.status.id -or
        $Inspect.issue.updated_at -ne $Ticket.updated_at) { return $null }
    return [string]$Inspect.expected_version
}

function Get-SourceFeedbackInspectionPlan {
    param([int]$Id)
    return @{ status='read-inspect'; read=(Get-ItlFeedbackCall 'write_operation' @{action='inspect'; issue_id=$Id}) }
}

function Test-SourceFeedbackNote {
    param($Ticket,[string]$Text,[string]$OperationId)
    $pattern = '\A' + [regex]::Escape($Text) + '\r?\n\r?\n[^\r\n]+; \u043E\u043F\u0435\u0440\u0430\u0446\u0438\u044F ' +
        [regex]::Escape($OperationId) + ':0\s*\z'
    return @($Ticket.notes | Where-Object { $_.raw_text -cmatch $pattern }).Count -eq 1
}

function New-SourceFeedbackFieldPlan {
    param($Ticket,$Data,[hashtable]$Values)
    $version = Get-SourceFeedbackInspect $Ticket $Data.inspect
    if (-not $version) { return Get-SourceFeedbackInspectionPlan $Ticket.id }
    $changes = @($Values.Keys | Sort-Object | ForEach-Object { @{field=@{id=[int]$_}; value=[string]$Values[$_]} })
    $identity = "$($Ticket.id)|$version|" + (@($changes | ForEach-Object { "$($_.field.id)=$($_.value)" }) -join '|')
    return Get-SourceFeedbackWrite fields $identity @{action='update_issue'; issue_id=$Ticket.id;
        expected_version=$version; fields=@{custom_fields=$changes}}
}

function Test-SourceFeedbackFieldValue {
    param($Definition,[string]$Value,[int]$Level)
    if ($null -eq $Definition.access_level_rw -or $Level -lt [int]$Definition.access_level_rw -or
        $Value.Length -lt [int]$Definition.length_min -or ($Definition.length_max -and
        [int]$Definition.length_max -gt 0 -and $Value.Length -gt [int]$Definition.length_max)) { return $false }
    if ($Definition.possible_values -and ([string]$Definition.possible_values -split '\|') -cnotcontains $Value) { return $false }
    if ($Definition.valid_regexp -and $Value -cnotmatch $Definition.valid_regexp) { return $false }
    return $true
}

function New-SourceFeedbackReady {
    param($Configuration,$Data,[int]$Id,[string]$Head,[switch]$Partial)
    $ranges = @(Get-QueueEntries | Where-Object { $_.head -ceq $Head })
    if ($ranges.Count -ne 1 -or -not (Test-SourceFeedbackCommit $Head) -or
        -not (Test-SourceFeedbackAncestor $ranges[0].base $Head)) { throw 'feedback:ready-head-is-not-registered' }
    if (-not $Data.ticket) {
        return @{status='read-target'; reads=@((Get-SourceFeedbackTicketRead $Id),
            (Get-ItlFeedbackCall 'mantis_metadata' @{project_id=931}))}
    }
    $kind = Get-SourceFeedbackKind $Configuration $Data.ticket
    $ticket = Get-ItlFeedbackFreshTicket $Data.ticket $kind $Configuration $Id
    if ($ticket.status.id -ge 90) { throw 'feedback:ready-ticket-is-closed' }
    $metadata = $Data.metadata
    if ($metadata.access_check -cne 'fresh' -or $metadata.project.id -ne 931 -or
        $metadata.project.name -cne 'ITL AI Agent Workflow') { throw 'feedback:fresh-project-metadata-required' }
    $fieldIds = $Configuration.fields
    $fields = Get-ItlFeedbackIssueFields $ticket
    $current = [string]$fields[[int]$fieldIds.ready]
    $affected = 'develop,master'

    if ($Partial) {
        $remaining = [string]$Data.remaining
        if ([string]::IsNullOrWhiteSpace($remaining) -or $remaining -match '[\r\n]' -or $remaining.Length -gt 2000) {
            throw 'feedback:partial-needs-remaining-work'
        }
        if ($current) {
            $values = @{}; $values[[int]$fieldIds.ready] = ''
            return New-SourceFeedbackFieldPlan $ticket $Data $values
        }
        $text = "ITL workflow partial $Head. Remaining: $remaining"
    } else {
        $case = Get-SourceFeedbackCase $Configuration $ticket $kind
        if ($kind -eq 'defect') {
            $before = Read-SourceFeedbackFix $ranges[0].base $case.key
            $after = Read-SourceFeedbackFix $Head $case.key
            $beforeGeneration = if ($before) { $before.generation } else { 0 }
            if (-not $after -or $beforeGeneration -ne $case.generation -or
                $after.generation -ne ($case.generation + 1) -or -not $after.explicitAffects) {
                throw 'feedback:registered-generation-transition-unconfirmed'
            }
            $affected = $after.affects -join ','
        }
        $readyDefinitions = @($metadata.custom_fields | Where-Object { $_.field.id -eq $fieldIds.ready -and $_.field.name -ceq 'ITL ready commits' })
        $affectDefinitions = @($metadata.custom_fields | Where-Object { $_.field.id -eq $fieldIds.affects -and $_.field.name -ceq 'ITL affects' })
        if ($readyDefinitions.Count -ne 1 -or $affectDefinitions.Count -ne 1) { throw 'feedback:missing-ready-field-definitions' }
        if (-not (Test-SourceFeedbackFieldValue $readyDefinitions[0] $Head $metadata.level) -or
            -not (Test-SourceFeedbackFieldValue $affectDefinitions[0] $affected $metadata.level)) {
            throw 'feedback:ready-values-do-not-fit'
        }
        if ($affected -ceq 'develop') {
            $stableEvidence = [string]$Data.developOnlyEvidence
            if ([string]::IsNullOrWhiteSpace($stableEvidence) -or $stableEvidence -match '[\r\n]' -or $stableEvidence.Length -gt 1500) {
                throw 'feedback:develop-only-needs-stable-tree-evidence'
            }
            $published = Get-SourceFeedbackPublished
            if (-not $published.master -or $stableEvidence -notmatch [regex]::Escape($published.master)) {
                throw 'feedback:develop-only-needs-current-master-sha'
            }
        }
        $text = "ITL workflow ready $Head / generation $($case.generation) / affects $affected"
        if ($affected -ceq 'develop') { $text += ". Stable tree: $stableEvidence" }
    }

    $plan = Get-SourceFeedbackWrite ready "$Id|$text" @{action='add_comment'; issue_id=$Id; fields=@{text=$text}}
    if (-not (Test-SourceFeedbackNote $ticket $text $plan.operation.arguments.operation_id)) { return $plan }
    if ($Partial) { return @{status='confirmed'; issueId=$Id; readiness='partial'} }
    if ($current -cne $Head -or $fields[[int]$fieldIds.affects] -cne $affected) {
        $values = @{}; $values[[int]$fieldIds.ready] = $Head; $values[[int]$fieldIds.affects] = $affected
        return New-SourceFeedbackFieldPlan $ticket $Data $values
    }
    $tag = @($ticket.tags | Where-Object { $_.id -eq $Configuration.ready_tag_id })
    if ($tag.Count -eq 0) {
        return Get-SourceFeedbackWrite tag "$Id|$($Configuration.ready_tag_id)|$Head" @{
            action='attach_tag'; issue_id=$Id; tag_id=[int]$Configuration.ready_tag_id
        }
    }
    if ($tag.Count -ne 1 -or $tag[0].name -cne 'itl-ready') { throw 'feedback:configured-tag-name-mismatch' }
    return @{status='confirmed'; issueId=$Id; readiness='full'; commit=$Head}
}

function Get-SourceFeedbackPublished {
    $published = Get-DeliveryAuthoritativePublishedTips
    if ($published.status -ne 'available') { return @{} }
    $tips = @{}
    foreach ($tip in @($published.tips)) {
        $channel = $tip.ref.Substring('refs/heads/'.Length)
        if ($tips.ContainsKey($channel)) { throw 'feedback:ambiguous-remote-ref' }
        $tips[$channel] = $tip.sha
    }
    return $tips
}

function Read-SourceFeedbackRemoteCommit {
    param([string]$Sha)
    if (Test-SourceFeedbackCommit $Sha) { return $true }
    if ($Sha -cnotmatch '^[a-f0-9]{40}$' -or $env:OS -ne 'Windows_NT') { return $false }
    $arguments = @('-C',$script:Root,'-c','credential.interactive=never','fetch','--no-tags',
        '--no-write-fetch-head','--no-auto-maintenance','--',$script:Remote,$Sha)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'git.exe'
    $start.Arguments = @($arguments | ForEach-Object { ConvertTo-GitProcessArgument $_ }) -join ' '
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $start.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $start.EnvironmentVariables['GCM_INTERACTIVE'] = 'Never'
    $start.EnvironmentVariables['SSH_ASKPASS_REQUIRE'] = 'never'
    $start.EnvironmentVariables['GIT_SSH_COMMAND'] = 'ssh -o BatchMode=yes -o ConnectTimeout=5'
    $result = Invoke-DeliveryJobLsRemote -StartInfo $start -TimeoutMilliseconds 30000
    return $result.status -eq 'completed' -and $result.exitCode -eq 0 -and (Test-SourceFeedbackCommit $Sha)
}

function Get-SourceFeedbackDevelopHistory {
    param([string]$Develop)
    if (-not $Develop) { return @() }
    $history = Invoke-DeliveryGit @('log','--first-parent','-n','500','--format=%H %T',$Develop) -AllowFailure
    if ($history.exitCode -ne 0) { return @() }
    foreach ($row in ($history.stdout -split '\r?\n')) {
        if ($row -cmatch '^([a-f0-9]{40}) ([a-f0-9]{40})$') { @{sha=$Matches[1]; tree=$Matches[2]} }
    }
}

function Test-SourceFeedbackTreeFix {
    param([string]$Sha,$Case,[switch]$DevelopOnly)
    if (-not $Case.key) { return $true }
    $fix = Read-SourceFeedbackFix $Sha $Case.key
    if (-not $fix -or $fix.generation -lt ($Case.generation + 1)) { return $false }
    if (-not $DevelopOnly) { return $true }
    # A later fix can change scope. The ready commit proves the exact
    # generation's scope separately, even after the channel advances.
    return $fix.generation -gt ($Case.generation + 1) -or
        ($fix.explicitAffects -and ($fix.affects -join ',') -ceq 'develop')
}

function Test-SourceFeedbackReleaseTree {
    param([string]$Master,$Case,[string[]]$Ready,$DevelopHistory)
    if (-not $Master -or -not (Test-SourceFeedbackTreeFix $Master $Case)) { return $false }
    $result = Invoke-DeliveryGit @('rev-parse',"$Master^{tree}") -AllowFailure
    if ($result.exitCode -ne 0) { return $false }
    $tree = $result.stdout.Trim()
    foreach ($candidate in @($DevelopHistory | Where-Object { $_.tree -ceq $tree })) {
        if (-not @($Ready | Where-Object { -not (Test-SourceFeedbackAncestor $_ $candidate.sha) }).Count) { return $true }
    }
    return $false
}

function Get-SourceFeedbackPreparedProof {
    param($Ticket,$Case,[string]$Channel,[int]$Status)
    $pattern = '\AITL workflow publication: ' + $Channel + ' ([a-f0-9]{40}) / generation ' + $Case.generation +
        ' / affects ' + [regex]::Escape($Case.affects) + ' / status ' + $Status + '\r?\n'
    foreach ($note in @($Ticket.notes | Sort-Object id -Descending)) {
        if ($note.raw_text -cnotmatch $pattern) { continue }
        $sha = $Matches[1]
        $text = "ITL workflow publication: $Channel $sha / generation $($Case.generation) / affects $($Case.affects) / status $Status"
        $operation = 'itl-source-feedback-proof-' + (Get-ItlFeedbackHash "$($Ticket.id)|$text")
        if (Test-SourceFeedbackNote $Ticket $text $operation) { return $sha }
    }
}

function New-SourceFeedbackTransition {
    param($Configuration,$Read,$Inspect,$Tips,$History)
    $id = [int]$Read.ticket.id
    try {
        $kind = Get-SourceFeedbackKind $Configuration $Read
        $ticket = Get-ItlFeedbackFreshTicket $Read $kind $Configuration $id
        $case = Get-SourceFeedbackCase $Configuration $ticket $kind
        $fields = Get-ItlFeedbackIssueFields $ticket
        $readyText = [string]$fields[[int]$Configuration.fields.ready]
        $tag = @($ticket.tags | Where-Object { $_.id -eq $Configuration.ready_tag_id -and $_.name -ceq 'itl-ready' })
        if ($tag.Count -ne 1) { throw 'feedback:ready-tag-not-confirmed' }
        if ($readyText -cnotmatch '^[a-f0-9]{40}(?:[ ,\r\n]+[a-f0-9]{40})*$') { throw 'feedback:ready-commits-empty-or-invalid' }
        if ($case.affects -cnotin @('develop','develop,master')) { throw 'feedback:invalid-affects' }
        $ready = @($readyText -split '[ ,\r\n]+' | Select-Object -Unique)
        if ($ready.Count -gt 50 -or @($ready | Where-Object { -not (Read-SourceFeedbackRemoteCommit $_) }).Count) {
            throw 'feedback:ready-commit-unavailable'
        }
        if (-not $Tips.develop -or @($ready | Where-Object { -not (Test-SourceFeedbackAncestor $_ $Tips.develop) }).Count) {
            throw 'feedback:ready-commits-not-proven-in-develop'
        }
        $developOnly = $case.affects -ceq 'develop'
        if (-not (Test-SourceFeedbackTreeFix $Tips.develop $case -DevelopOnly:$developOnly)) {
            throw 'feedback:published-generation-or-affects-mismatch'
        }
        if ($kind -eq 'defect') {
            $scopeProven = $false
            foreach ($sha in $ready) {
                $fix = Read-SourceFeedbackFix $sha $case.key
                if ($fix -and $fix.generation -eq ($case.generation + 1) -and $fix.explicitAffects -and
                    ($fix.affects -join ',') -ceq $case.affects) { $scopeProven = $true; break }
            }
            if (-not $scopeProven) { throw 'feedback:ready-generation-or-affects-mismatch' }
        }

        $resolution = [string]$ticket.resolution.name
        $proof = Get-ItlFeedbackPublicationEvidence $ticket $case.generation
        $channel = 'develop'; $sha = $Tips.develop; $status = if ($developOnly) { 90 } else { 80 }
        if (-not $developOnly -and $ticket.status.id -ge 80 -and
            (Test-SourceFeedbackReleaseTree $Tips.master $case $ready $History)) {
            $channel = 'master'; $sha = $Tips.master; $status = 90
        }
        if ($ticket.status.id -eq 90) {
            $closedChannel = if ($developOnly) { 'develop' } else { 'master' }
            $closed = $proof[$closedChannel]
            $proofValid = $closed -and $closed.status -eq 90 -and $closed.affects -ceq $case.affects -and
                (Test-SourceFeedbackAncestor $closed.commit $Tips[$closedChannel])
            if ($proofValid -and $closedChannel -eq 'master') {
                $proofValid = Test-SourceFeedbackReleaseTree $closed.commit $case $ready $History
            }
            if ($proofValid -and $closedChannel -eq 'develop') {
                $proofValid = -not @($ready | Where-Object { -not (Test-SourceFeedbackAncestor $_ $closed.commit) }).Count
            }
            if ($resolution -ceq 'fixed' -and $proofValid) {
                return @{status='confirmed'; issueId=$id; publication=$closed}
            }
            throw 'feedback:closed-without-confirmed-publication'
        }
        if ($ticket.status.id -notin @(10,20,30,40,50,80) -or
            ($ticket.status.id -eq 80 -and ($resolution -cne 'fixed' -or -not $proof.develop)) -or
            ($ticket.status.id -lt 80 -and $resolution -cnotin @('','open'))) {
            throw 'feedback:manual-status-conflict'
        }
        $prepared = Get-SourceFeedbackPreparedProof $ticket $case $channel $status
        if ($prepared -and (Test-SourceFeedbackAncestor $prepared $Tips[$channel])) {
            $valid = if ($channel -eq 'master') { Test-SourceFeedbackReleaseTree $prepared $case $ready $History }
            else {
                -not @($ready | Where-Object { -not (Test-SourceFeedbackAncestor $_ $prepared) }).Count -and
                    (Test-SourceFeedbackTreeFix $prepared $case -DevelopOnly:$developOnly)
            }
            if ($valid) { $sha = $prepared }
        }
        $text = "ITL workflow publication: $channel $sha / generation $($case.generation) / affects $($case.affects) / status $status"
        $write = Get-SourceFeedbackWrite proof "$id|$text" @{action='add_comment'; issue_id=$id; fields=@{text=$text}}
        if (-not (Test-SourceFeedbackNote $ticket $text $write.operation.arguments.operation_id)) { return $write }
        if ($ticket.status.id -eq $status -and $resolution -ceq 'fixed') {
            return @{status='confirmed'; issueId=$id; publication=@{channel=$channel; commit=$sha; status=$status}}
        }
        $version = Get-SourceFeedbackInspect $ticket $Inspect
        if (-not $version) { return Get-SourceFeedbackInspectionPlan $id }
        return Get-SourceFeedbackWrite status "$id|$text|$version" @{
            action='update_issue'; issue_id=$id; expected_version=$version; fields=@{status=@{id=$status}; resolution=@{name='fixed'}}
        }
    } catch {
        $message = [string]$_.Exception.Message
        $reason = if ($message -cmatch '^feedback:[a-zA-Z0-9.-]+$') { $message.Substring(9) } else { 'issue-data-or-git-unverified' }
        return @{status='pending'; issueId=$id; reason=$reason}
    }
}

function New-SourceFeedbackReconcile {
    param($Configuration,$Data,[int]$Id)
    if ($Id) { $ids = @($Id) }
    elseif (-not $Data.searchPages) {
        return @{status='read-candidates'; read=(Get-ItlFeedbackCall 'search_tickets' @{
            filters=@{project_id=931; tags=@($Configuration.ready_tag_id)}; semantic=$false
        })}
    } else { $ids = Read-ItlFeedbackSearch $Data.searchPages }
    if (-not $ids.Count) { return @{status='confirmed'; issues=@()} }
    $missing = @($ids | Where-Object { $number = $_; -not @($Data.tickets | Where-Object { $_.ticket.id -eq $number }).Count })
    if ($missing.Count) {
        return @{status='read-targets'; reads=@($missing | ForEach-Object { Get-SourceFeedbackTicketRead $_ })}
    }
    $tips = Get-SourceFeedbackPublished
    foreach ($channel in @('develop','master')) {
        if ($tips[$channel] -and -not (Read-SourceFeedbackRemoteCommit $tips[$channel])) { $tips.Remove($channel) }
    }
    if (-not $tips.develop) { throw 'feedback:published-develop-unavailable' }
    $history = @(Get-SourceFeedbackDevelopHistory $tips.develop)
    $issues = foreach ($number in $ids) {
        $read = @($Data.tickets | Where-Object { $_.ticket.id -eq $number })
        $inspect = @($Data.inspections | Where-Object { $_.issue.id -eq $number })
        if ($read.Count -ne 1 -or $inspect.Count -gt 1) { @{status='pending'; issueId=$number; reason='ambiguous-live-read'}; continue }
        $result = New-SourceFeedbackTransition $Configuration $read[0] ($inspect | Select-Object -First 1) $tips $history
        $result.issueId = $number
        $result
    }
    return @{status='reconciled-plan'; issues=@($issues)}
}
