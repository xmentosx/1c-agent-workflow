BeforeAll {
    $Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $Feedback = Join-Path $Repo '.agents/skills/1c-workflow/scripts/workflow-feedback.ps1'
    $SourceFeedback = Join-Path $Repo 'scripts/source-feedback.ps1'
    . (Join-Path $Repo 'scripts/git-path-list.ps1')
    . (Join-Path $Repo '.agents/skills/1c-workflow/scripts/lib/agent-1c.feedback.ps1')
    $Registry = '.agents/skills/1c-workflow/references/known-defects.json'
    $Caps = @{
        enabled=$true; configured=$true; actor='ITL Workflow Feedback 931'; project_id=931
        project_name='ITL AI Agent Workflow'; destination=('d'*64); ready_tag_id=33
        fields=@{key=20; generation=21; ready=22; affects=23}; categories=@{defect=10; suggestion=11}
    }
    function Write-FeedbackFixture {
        param($Path,$Text)
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
        [IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false))
    }
    function Write-FeedbackFixtureJson {
        param($Path,$Value)
        Write-FeedbackFixture $Path (ConvertTo-Json -InputObject $Value -Depth 30)
    }
    function TestFeedbackGit {
        param($Root,[string[]]$Arguments)
        (Invoke-RepositoryGit -RepositoryRoot $Root -Arguments $Arguments).stdout.Trim()
    }
    function New-FeedbackRepository {
        param($Path)
        [void][IO.Directory]::CreateDirectory($Path)
        $null = TestFeedbackGit $Path @('init','--initial-branch=develop')
        # The owner of a fixture project has already permitted sending; the permission tests clear it.
        Write-FeedbackFixture (Join-Path $Path '.dev.env') 'ITL_WORKFLOW_FEEDBACK=on'
        $null = TestFeedbackGit $Path @('-c','user.name=Fixture','-c','user.email=fixture@invalid.test','commit','--allow-empty','-m','base')
        return TestFeedbackGit $Path @('rev-parse','HEAD')
    }
    function Set-FeedbackBuild {
        param($Root,$Sha,[string]$Ref='develop')
        Write-FeedbackFixtureJson (Join-Path $Root '.agent-1c/dependency-lock.json') @{dependencies=@{workflowPackage=@{commit=$Sha;ref=$Ref}}}
    }
    function New-FeedbackHandoff {
        param($Root,[string]$Key='FAIL@runner',[int]$Generation=0,[hashtable]$Values=@{})
        $data = @{incidentKey=$Key; incidentGeneration=$Generation; client='codex'; symptom='сбой'; steps='repeat';
            expected='pass'; actual='fail'; workaround='retry once'}
        foreach ($name in $Values.Keys) { $data[$name]=$Values[$name] }
        $path = Join-Path $Root 'handoffs/отчёт о сбое.md'
        $header = "incidentKey: $Key" + [Environment]::NewLine + "incidentGeneration: $Generation"
        $fence = [string]([char]96) * 3
        Write-FeedbackFixture $path ($header + "\n" + $fence + "itl-feedback\n" +
            ($data | ConvertTo-Json -Compress) + "\n" + $fence + "\n").Replace('\n', [string][char]10)
        return $path
    }
    function Invoke-FeedbackFixture {
        param($Root,[string]$Action,$Data,[string]$Report='', [string]$Id='', [switch]$Cancel, [string]$Permission='')
        $inputFile = Join-Path $Root 'build/fixture-input.json'
        if ($null -ne $Data) { Write-FeedbackFixtureJson $inputFile $Data }
        $arguments = @{ ProjectRoot=$Root; Action=$Action; ReportPath=$Report; Cancel=$Cancel }
        if ($Id) { $arguments.ReceiptId=$Id }
        if ($Permission) { $arguments.Permission=$Permission }
        if ($null -ne $Data) { $arguments.DataPath=$inputFile }
        & $Feedback @arguments | ConvertFrom-Json
    }
    function New-FeedbackPage {
        @{cursor=''; response=@{ok=$true; read_view='index_snapshot'; next_cursor=''; issues=@(); candidate_window_limited=$false;
            project_scope=@{project_ids=@(931);unindexed_project_ids=@();pending_project_ids=@()}}}
    }
    function New-FeedbackTicket {
        param([int]$Id=42,[int]$Generation=0,[int]$Category=10,[int]$Status=10,[string]$Affects='develop,master',
            [string]$Ready='', [string]$Key='FAIL@runner', [object[]]$Notes=@(), [switch]$Tag, [string]$Resolution='open',
            [string]$Variant='')
        $custom = @(
            @{field=@{id=20}; value=$Key}
            @{field=@{id=21}; value=[string]$Generation}
            @{field=@{id=22}; value=$Ready}
            @{field=@{id=23}; value=$Affects}
        )
        $tags = @(if ($Tag) { @{id=33; name='itl-ready'} })
        $summary = 'ITL: ' + $Key + ' / ' + $Generation
        if ($Variant) { $summary += " [$Variant]" }
        return @{ok=$true; access_check='fresh'; freshness=@{last_verified=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}; ticket=@{
            id=$Id; project=@{id=931; name='ITL AI Agent Workflow'}; category=@{id=$Category}; status=@{id=$Status}; url="https://mantis.invalid/view.php?id=$Id"
            summary=$summary; custom_fields=$custom; notes=$Notes; tags=$tags; relationships=@(); resolution=@{name=$Resolution}; updated_at='fixture-time'
        }}
    }
    function New-FeedbackNote {
        param($Plan,[int]$Id=100)
        @{id=$Id; raw_text=$Plan.operation.arguments.steps[0].fields.text + [string][char]10 + [char]10 +
            'через MCP, инициатор fixture; операция ' + $Plan.operation.arguments.operation_id + ':0'}
    }
    function New-FeedbackJournal {
        param($Plan,[int]$IssueId=42,[int]$NoteId=0,[string]$Status='succeeded')
        @{id=$Plan.operation.arguments.operation_id; actor=$Caps.actor; status=$Status;
            steps=@(@{status=$Status; result=@{issue_id=$IssueId; note_id=$NoteId}})}
    }
    function Get-FeedbackObservation {
        param($Root,$Report,[int]$Generation=0,[string]$Key='FAIL@runner')
        $prepared = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $Report
        $prepared.status | Should -Be 'read-target'
        $create = Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps; searchPages=@((New-FeedbackPage)); previousSearchPages=@((New-FeedbackPage))} -Id $prepared.receipt
        $create.status | Should -Be 'write-plan' -Because ($create | ConvertTo-Json -Depth 8 -Compress)
        $read = New-FeedbackTicket -Generation $Generation -Key $Key
        $result = Invoke-FeedbackFixture $Root Confirm @{ journal=(New-FeedbackJournal $create); ticket=$read } -Id $prepared.receipt
        $result.reason | Should -Be 'continue-with-fresh-ticket'
        $observation = Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps; ticket=$read} -Id $prepared.receipt
        $observation.status | Should -Be 'write-plan'
        return @{create=$create; observe=$observation; receipt=$prepared.receipt; read=$read}
    }
    function Invoke-SourceFeedbackFixture {
        param($Root,[string]$Action,$Data,[string]$Head='', [switch]$Partial)
        $path = Join-Path $Root 'build/source-feedback-fixture.json'
        Write-FeedbackFixtureJson $path $Data
        $arguments = @{RepositoryRoot=$Root; Action=$Action; IssueId=42; DataPath=$path; Partial=$Partial}
        if ($Head) { $arguments.Commit=$Head }
        & $SourceFeedback @arguments | ConvertFrom-Json
    }
    function Set-FeedbackFix {
        param($Root,$Generation,$Affects)
        $entry = @{incidentKey='FAIL@runner'; fixedIn='fixture'; affects=$Affects}
        if ($Generation) { $entry.generation = $Generation }
        Write-FeedbackFixtureJson (Join-Path $Root $Registry) @{entries=@($entry)}
        $null = TestFeedbackGit $Root @('add','--',$Registry)
        $null = TestFeedbackGit $Root @('-c','user.name=Fixture','-c','user.email=fixture@invalid.test','commit','-m','fix')
        return TestFeedbackGit $Root @('rev-parse','HEAD')
    }
    function Register-FeedbackRangeFixture {
        param($Root,$Base,$Head)
        $null = TestFeedbackGit $Root @('update-ref','refs/itl/develop-queue/fixture/base',$Base)
        $null = TestFeedbackGit $Root @('update-ref','refs/itl/develop-queue/fixture/head',$Head)
    }
    function New-FeedbackInspect {
        param($Read,[string]$Version='fixture-etag')
        @{expected_version=$Version; issue=$Read.ticket}
    }
}

Describe 'Installed workflow feedback' {
    BeforeEach {
        $Root = Join-Path $TestDrive ('Проект основная копия ' + [guid]::NewGuid().ToString('N'))
        $Sha = New-FeedbackRepository $Root
        Set-FeedbackBuild $Root $Sha
    }

    It 'correlates linked worktrees and independent installations without sharing a cross-case alias' {
        $Sibling = Join-Path $TestDrive 'Связанный worktree'
        $Clone = Join-Path $TestDrive 'Независимый клон'
        $null = TestFeedbackGit $Root @('worktree','add','-b','fixture-sibling',$Sibling)
        $null = TestFeedbackGit $Root @('clone','--quiet','--',$Root,$Clone)
        Write-FeedbackFixture (Join-Path $Clone '.dev.env') 'ITL_WORKFLOW_FEEDBACK=on'
        Set-FeedbackBuild $Sibling $Sha
        Set-FeedbackBuild $Clone $Sha
        $main = Get-FeedbackObservation $Root (New-FeedbackHandoff $Root)
        $siblingResult = Get-FeedbackObservation $Sibling (New-FeedbackHandoff $Sibling)
        $other = Get-FeedbackObservation $Clone (New-FeedbackHandoff $Clone)
        $siblingResult.create.operation.arguments.operation_id | Should -BeExactly $main.create.operation.arguments.operation_id
        $other.create.operation.arguments.operation_id | Should -BeExactly $main.create.operation.arguments.operation_id
        $siblingResult.observe.operation.arguments.operation_id | Should -BeExactly $main.observe.operation.arguments.operation_id
        $other.observe.operation.arguments.operation_id | Should -Not -BeExactly $main.observe.operation.arguments.operation_id
        $oldAlias = $main.observe.operation.arguments.request.report.alias
        Set-FeedbackBuild $Root ('9'*40)
        $updated = Get-FeedbackObservation $Root (New-FeedbackHandoff $Root)
        $updated.observe.operation.arguments.request.report.alias | Should -BeExactly $oldAlias
        $updated.observe.operation.arguments.operation_id | Should -Not -BeExactly $main.observe.operation.arguments.operation_id
        $secondCase = Get-FeedbackObservation $Root (New-FeedbackHandoff $Root 'FAIL@other') -Key 'FAIL@other'
        $secondCase.observe.operation.arguments.request.report.alias | Should -Not -BeExactly $oldAlias
    }

    It 'rejects a configured secret in every outbound text field' {
        $secret = 'secret-value-for-this-fixture'
        foreach ($field in @('alias','ref','commit','client','report','code','component','symptom','steps',
            'expected','actual','workaround','fixedIn','title','description')) {
            { Assert-ItlFeedbackFields @{$field=$secret} @(@{key='API_KEY';value=$secret}) } | Should -Throw "*sensitive.$field*"
        }
    }

    It 'rejects secrets before search and applies local off to a saved plan and its worktree' {
        $secret = 'test-secret-hidden-from-mantis'
        Write-FeedbackFixture (Join-Path $Root '.dev.env') "ITL_WORKFLOW_FEEDBACK=on`nMANTIS_API_TOKEN=$secret"
        foreach ($field in @('client','symptom','steps','expected','actual','workaround')) {
            $report = New-FeedbackHandoff $Root -Values @{$field=$secret}
            $result = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report
            $result.status | Should -Be 'local-only'
            $result.reason | Should -Be "sensitive.$field"
            ($result | ConvertTo-Json) | Should -Not -Match $secret
        }
        $result = Invoke-FeedbackFixture $Root Prepare @{suggestion=@{title='idea'; description=('x'*2001)}}
        $result.reason | Should -Be 'too-long.description'
        $result = Invoke-FeedbackFixture $Root Prepare @{suggestion=@{title=$secret; description='keep it short'}}
        $result.reason | Should -Be 'sensitive.title'
        $observed = Get-FeedbackObservation $Root (New-FeedbackHandoff $Root)
        $Sibling = Join-Path $TestDrive 'Вторая ветка'
        $null = TestFeedbackGit $Root @('worktree','add','-b','other',$Sibling)
        (Invoke-FeedbackFixture $Sibling Plan @{capabilities=$Caps} -Id $observed.receipt).reason | Should -Be 'receipt-source-mismatch'
        Write-FeedbackFixture (Join-Path $Root '.dev.env') 'ITL_WORKFLOW_FEEDBACK=off'
        (Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps} -Id $observed.receipt).reason | Should -Be 'local-off'
        (Invoke-FeedbackFixture $Sibling Pending $null).reason | Should -Be 'local-off'
    }

    It 'reads the journal and retries only the remaining operation after a lost response' {
        $observed = Get-FeedbackObservation $Root (New-FeedbackHandoff $Root)
        $lookup = Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps} -Id $observed.receipt
        $lookup.status | Should -Be 'read-journal'
        $lookup.read.arguments.operation_id | Should -BeExactly $observed.observe.operation.arguments.operation_id
        $retry = Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps; journal=(New-FeedbackJournal $observed.observe -Status failed)} -Id $observed.receipt
        $retry.operation.arguments.action | Should -Be 'observe'
        $retry.operation.arguments.operation_id | Should -BeExactly $lookup.read.arguments.operation_id
        $pending = Invoke-FeedbackFixture $Root Confirm @{journal=(New-FeedbackJournal $observed.observe -Status unknown)} -Id $observed.receipt
        $pending.reason | Should -Be 'unknown'
        @( (Invoke-FeedbackFixture $Root Pending $null).receipts ).Count | Should -Be 0
        $report = $observed.observe.operation.arguments.request.report
        $note = @('alias: '+$report.alias; 'ref: '+$report.ref; 'commit: '+$report.commit;
            ('операция '+$lookup.read.arguments.operation_id+':0')) -join [char]10
        $read = New-FeedbackTicket -Notes @(@{id=100;raw_text=$note})
        $result = Invoke-FeedbackFixture $Root Confirm @{journal=(New-FeedbackJournal $observed.observe -NoteId 100); ticket=$read} -Id $observed.receipt
        $result.status | Should -Be 'confirmed'
        $result.url | Should -Match 'id=42$'
    }

    It 'keeps a legacy handoff local and requests capabilities for a valid report only with local permission' {
        $report = New-FeedbackHandoff $Root
        Write-FeedbackFixture $report ('incidentKey: FAIL@runner' + [Environment]::NewLine + 'Original local report.')
        $incomplete = Invoke-FeedbackFixture $Root Prepare $null $report
        $incomplete.status | Should -Be 'local-only'
        $incomplete.reason | Should -Be 'handoff-feedback-block-required'

        $validReport = New-FeedbackHandoff $Root
        $prepared = Invoke-FeedbackFixture $Root Prepare $null $validReport
        $prepared.status | Should -Be 'read-capabilities'
        $prepared.read.arguments.action | Should -Be 'capabilities'
        (Invoke-FeedbackFixture $Root Pending $null).receipts.Count | Should -Be 0

        Write-FeedbackFixture (Join-Path $Root '.dev.env') 'ITL_WORKFLOW_FEEDBACK=off'
        $disabled = Invoke-FeedbackFixture $Root Prepare $null $validReport
        $disabled.status | Should -Be 'local-only'
        $disabled.reason | Should -Be 'local-off'
    }

    It 'asks the owner once and keeps the answer for the clone' {
        $env = Join-Path $Root '.dev.env'
        Write-FeedbackFixture $env "# заметка владельца`r`nIB_USER=Иванов`r`n"
        $Sibling = Join-Path $TestDrive ('Вторая ветка ' + [guid]::NewGuid().ToString('N'))
        $null = TestFeedbackGit $Root @('worktree','add','-b','sibling',$Sibling)
        Set-FeedbackBuild $Sibling $Sha
        $report = New-FeedbackHandoff $Sibling
        (Invoke-FeedbackFixture $Sibling Prepare $null $report).status | Should -Be 'read-capabilities'
        $asked = Invoke-FeedbackFixture $Sibling Prepare @{capabilities=$Caps} $report
        $asked.status | Should -Be 'ask-permission'
        $asked.question | Should -Not -BeNullOrEmpty
        $asked.continuation | Should -Match '-Permission always'
        @( (Invoke-FeedbackFixture $Sibling Pending $null).receipts ).Count | Should -Be 0

        (Invoke-FeedbackFixture $Sibling Prepare @{capabilities=$Caps} $report -Permission always).status | Should -Be 'read-target'
        [IO.File]::ReadAllText($env) | Should -BeExactly "# заметка владельца`r`nIB_USER=Иванов`r`nITL_WORKFLOW_FEEDBACK=on`r`n"
        Test-Path -LiteralPath (Join-Path $Sibling '.dev.env') | Should -BeFalse
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} (New-FeedbackHandoff $Root)).status | Should -Be 'read-target'
    }

    It 'limits a single permission to its receipt and saves a refusal' {
        $env = Join-Path $Root '.dev.env'
        Write-FeedbackFixture $env ''
        $report = New-FeedbackHandoff $Root
        $once = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report -Permission once
        $once.status | Should -Be 'read-target'
        [IO.File]::ReadAllText($env) | Should -BeExactly ''
        $data = @{capabilities=$Caps; searchPages=@((New-FeedbackPage))}
        (Invoke-FeedbackFixture $Root Plan $data -Id $once.receipt).status | Should -Be 'write-plan'
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report).status | Should -Be 'ask-permission'

        # A receipt saved before the permission existed continues after one answer.
        $legacyPath = Join-Path $Root ('.git/itl-workflow-feedback/' + $once.receipt + '.json')
        $legacy = [IO.File]::ReadAllText($legacyPath) | ConvertFrom-Json
        $legacy.PSObject.Properties.Remove('permission'); $legacy.operation = $null
        Write-FeedbackFixtureJson $legacyPath $legacy
        $asked = Invoke-FeedbackFixture $Root Plan $data -Id $once.receipt
        $asked.status | Should -Be 'ask-permission'
        $asked.receipt | Should -Be $once.receipt
        (Invoke-FeedbackFixture $Root Plan $data -Id $once.receipt -Permission once).status | Should -Be 'write-plan'

        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report -Permission never).reason | Should -Be 'local-off'
        [IO.File]::ReadAllText($env).Trim() | Should -BeExactly 'ITL_WORKFLOW_FEEDBACK=off'
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report -Permission once).reason | Should -Be 'local-off'
        (Invoke-FeedbackFixture $Root Pending $null -Permission once).reason | Should -Be 'permission-requires-prepare-or-plan'
    }

    It 'returns a local result before searching when an older host lacks the feedback capability' {
        $report = New-FeedbackHandoff $Root
        (Invoke-FeedbackFixture $Root Prepare $null $report).status | Should -Be 'read-capabilities'
        $result = Invoke-FeedbackFixture $Root Prepare @{capabilities=@{enabled=$false}} $report
        $result.status | Should -Be 'local-only'
        $result.reason | Should -Be 'organization-route-unavailable'
        (Invoke-FeedbackFixture $Root Pending $null).receipts.Count | Should -Be 0
    }

    It 'repairs unwrapped capabilities and reaches target search without a second capability read' {
        $suggestion = @{title='Improve diagnostics'; description='Describe the local input error.'}
        (Invoke-FeedbackFixture $Root Prepare @{suggestion=$suggestion}).status | Should -Be 'read-capabilities'
        $raw = $Caps.Clone()
        $raw.suggestion = $suggestion
        $wrong = Invoke-FeedbackFixture $Root Prepare $raw
        $wrong.status | Should -Be 'local-only'
        $wrong.reason | Should -Be 'capabilities-data-shape'
        $wrong.continuation | Should -Not -BeNullOrEmpty
        (Invoke-FeedbackFixture $Root Pending $null).receipts.Count | Should -Be 0

        $report = New-FeedbackHandoff $Root
        $disabled = @{enabled=$false; reason='organization-disabled'}
        (Invoke-FeedbackFixture $Root Prepare $disabled $report).reason | Should -Be 'capabilities-data-shape'
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$disabled} $report).reason | Should -Be 'organization-route-unavailable'
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps; suggestion=$suggestion}).status | Should -Be 'read-target'
    }

    It 'distinguishes a missing handoff generation from a mismatched one and accepts generation zero' {
        $report = New-FeedbackHandoff $Root
        $original = [IO.File]::ReadAllText($report)
        Write-FeedbackFixture $report ($original -replace '"incidentGeneration":0,|,"incidentGeneration":0', '')
        $missing = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report
        $missing.status | Should -Be 'local-only'
        $missing.reason | Should -Be 'handoff-generation-required'
        $missing.continuation | Should -Not -BeNullOrEmpty

        $wrong = New-FeedbackHandoff $Root -Generation 1
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $wrong).reason | Should -Be 'handoff-build-generation-mismatch'
        Write-FeedbackFixture $report $original
        (Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report).status | Should -Be 'read-target'
    }

    It 'keeps the receipt pending until the empty search page proves project coverage' {
        $prepared = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} (New-FeedbackHandoff $Root)
        $prepared.status | Should -Be 'read-target'
        $page = New-FeedbackPage
        $scope = $page.response.project_scope
        $page.response.Remove('project_scope')
        $data = @{capabilities=$Caps; searchPages=@($page)}
        $incomplete = Invoke-FeedbackFixture $Root Plan $data -Id $prepared.receipt
        $incomplete.reason | Should -Be 'search-incomplete'
        $incomplete.PSObject.Properties['operation'] | Should -BeNullOrEmpty
        (Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps} -Id $prepared.receipt).status | Should -Be 'read-target'

        $page.response.project_scope = $scope
        $plan = Invoke-FeedbackFixture $Root Plan $data -Id $prepared.receipt
        $plan.status | Should -Be 'write-plan'
        $plan.receipt | Should -BeExactly $prepared.receipt
        $plan.operation.arguments.action | Should -BeExactly 'create'
    }

    It 'expires receipts in UTC even when sending is disabled and preserves the handoff' {
        $report = New-FeedbackHandoff $Root
        $prepared = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} $report
        $path = Join-Path $Root ('.git/itl-workflow-feedback/' + $prepared.receipt + '.json')
        $receipt = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        $receipt.created = [DateTime]::UtcNow.AddDays(-90).AddMinutes(-5).ToString('o')
        Write-FeedbackFixtureJson $path $receipt
        (Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps} -Id $prepared.receipt).reason | Should -Be 'receipt-expired'
        Write-FeedbackFixture (Join-Path $Root '.dev.env') 'ITL_WORKFLOW_FEEDBACK=off'
        (Invoke-FeedbackFixture $Root Pending $null).reason | Should -Be 'local-off'
        [IO.File]::Exists($path) | Should -BeFalse
        [IO.File]::Exists($report) | Should -BeTrue
    }

    It 'routes suggestions without a handoff and keeps create and comment IDs separate' {
        $data = @{capabilities=$Caps; suggestion=@{title='Improve workflow';description='Describe the current limitation and evidence.'}}
        $a = Invoke-FeedbackFixture $Root Prepare $data
        $read = @{capabilities=$Caps; searchPages=@((New-FeedbackPage))}
        $create = Invoke-FeedbackFixture $Root Plan $read -Id $a.receipt
        $create.operation.arguments.action | Should -Be 'create'
        $b = Invoke-FeedbackFixture $Root Prepare $data
        $read.searchPages[0].response.issues = @(@{id=42})
        $read.issueId = 42
        $read.ticket = New-FeedbackTicket -Category 11
        $comment = Invoke-FeedbackFixture $Root Plan $read -Id $b.receipt
        $comment.operation.arguments.action | Should -Be 'observe'
        $comment.operation.arguments.operation_id | Should -Not -BeExactly $create.operation.arguments.operation_id
    }

    It 'creates one open related scope case after a confirmed develop-only close on master' {
        Set-FeedbackBuild $Root $Sha master
        $prep = Invoke-FeedbackFixture $Root Prepare @{capabilities=$Caps} (New-FeedbackHandoff $Root)
        $proof = "ITL workflow publication: develop $Sha / generation 0 / affects develop / status 90"
        $note = $proof + [char]10 + [char]10 + 'через MCP, инициатор fixture; операция itl-source-feedback-proof-' +
            (Get-ItlFeedbackHash "42|$proof") + ':0'
        $read = New-FeedbackTicket -Status 90 -Resolution fixed -Notes @(@{id=201;raw_text=$note})
        $page = New-FeedbackPage
        $page.response.issues = @(@{id=42})
        $plan = Invoke-FeedbackFixture $Root Plan @{capabilities=$Caps;searchPages=@($page);tickets=@($read)} -Id $prep.receipt
        $plan.status | Should -Be 'write-plan'
        $plan.operation.arguments.request.variant | Should -Be 'master'
    }
}

Describe 'Workflow feedback source status' {
    BeforeEach {
        $Root = Join-Path $TestDrive ('Источник ' + [guid]::NewGuid().ToString('N'))
        $Remote = Join-Path $TestDrive ('Публикация ' + [guid]::NewGuid().ToString('N'))
        $newBase = New-FeedbackRepository $Root
        [void][IO.Directory]::CreateDirectory($Remote)
        $null = TestFeedbackGit $Remote @('init','--bare')
        $null = TestFeedbackGit $Root @('remote','add','origin',$Remote)
        $null = TestFeedbackGit $Root @('push','--quiet','origin','HEAD:refs/heads/develop','HEAD:refs/heads/master')
    }

    It 'reuses a publication comment across an interrupted reconcile and qualifies a squash by tree' {
        $head = Set-FeedbackFix $Root 1 @('develop','master')
        Register-FeedbackRangeFixture $Root $newBase $head
        $read = New-FeedbackTicket -Ready $head -Tag
        $data = @{configuration=$Caps;tickets=@($read)}
        $blocked = Invoke-SourceFeedbackFixture $Root Reconcile $data
        $blocked.issues[0].reason | Should -Be 'ready-commits-not-proven-in-develop'
        $null = TestFeedbackGit $Root @('push','--quiet','origin','HEAD:refs/heads/develop')
        $plan = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $plan.operation.arguments.steps[0].action | Should -Be 'add_comment'
        $plan.operation.arguments.steps[0].fields.text | Should -Match "develop $head"
        $developNote = New-FeedbackNote $plan
        $read.ticket.notes = @($developNote)
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].status | Should -Be 'read-inspect'
        $data.inspections = @((New-FeedbackInspect $read))
        $resume = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $resume.operation.arguments.steps[0].fields.status.id | Should -Be 80
        $tree = TestFeedbackGit $Root @('rev-parse','HEAD^{tree}')
        $squash = TestFeedbackGit $Root @('-c','user.name=Fixture','-c','user.email=fixture@invalid.test','commit-tree',$tree,'-p',$newBase,'-m','release')
        $null = TestFeedbackGit $Root @('push','--quiet','origin',($squash + ':refs/heads/master'))
        $resolved = New-FeedbackTicket -Status 80 -Resolution fixed -Ready $head -Tag -Notes @($developNote)
        $data.tickets = @($resolved)
        $data.inspections = @()
        $masterProof = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $masterProof.operation.arguments.steps[0].fields.text | Should -Match "master $squash"
        $masterNote = New-FeedbackNote $masterProof 101
        $resolved.ticket.notes += $masterNote
        $data.inspections = @((New-FeedbackInspect $resolved 'different-version'))
        $close = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $close.operation.arguments.steps[0].fields.status.id | Should -Be 90
        $close.operation.arguments.steps[0].expected_version | Should -Be 'different-version'
        $data.tickets = @((New-FeedbackTicket -Status 90 -Resolution fixed -Ready $head -Tag -Notes @($developNote,$masterNote)))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].status | Should -Be 'confirmed'
        $null = TestFeedbackGit $Root @('push','--quiet','--force','origin','HEAD:refs/heads/master')
        $data.tickets = @((New-FeedbackTicket -Status 80 -Resolution fixed -Ready $head -Tag -Notes @($developNote)))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].operation.arguments.steps[0].fields.text | Should -Match "master $head"
        $data.tickets = @((New-FeedbackTicket -Status 80 -Resolution duplicate -Ready $head -Tag -Notes @($developNote)))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].reason | Should -Be 'manual-status-conflict'
        $data.tickets = @((New-FeedbackTicket -Status 40 -Resolution reopened -Ready $head -Tag -Notes @($developNote)))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].reason | Should -Be 'manual-status-conflict'
    }

    It 'closes develop-only and skips partial, stale and unknown proof' {
        $head = Set-FeedbackFix $Root 1 @('develop')
        $null = TestFeedbackGit $Root @('push','--quiet','origin','HEAD:refs/heads/develop')
        $data = @{configuration=$Caps;tickets=@((New-FeedbackTicket -Ready $head -Affects develop -Tag))}
        $plan = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $plan.operation.arguments.steps[0].fields.text | Should -Match 'affects develop / status 90$'
        $data.tickets = @((New-FeedbackTicket -Tag))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].reason | Should -Be 'ready-commits-empty-or-invalid'
        $data.tickets = @((New-FeedbackTicket -Ready $head -Tag -Generation 1))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].reason | Should -Be 'published-generation-or-affects-mismatch'
        $data.tickets = @((New-FeedbackTicket -Ready ('a'*40) -Tag))
        (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0].reason | Should -Be 'ready-commit-unavailable'
        $data.tickets = @((New-FeedbackTicket -Category 11 -Ready $head -Tag))
        $proposal = (Invoke-SourceFeedbackFixture $Root Reconcile $data).issues[0]
        $resolved = New-FeedbackTicket -Category 11 -Status 80 -Resolution fixed -Notes @((New-FeedbackNote $proposal))
        $evidence = Get-ItlFeedbackPublicationEvidence $resolved.ticket 0
        $evidence.develop.status | Should -Be 80
        $evidence.develop.affects | Should -BeExactly 'develop,master'
    }

    It 'accepts a legacy to generation two registered Ready and clears the field before Partial' {
        $base = Set-FeedbackFix $Root 0 @('develop','master')
        $head = Set-FeedbackFix $Root 2 @('develop','master')
        Register-FeedbackRangeFixture $Root $base $head
        $metadata = @{access_check='fresh';project=@{id=931;name='ITL AI Agent Workflow'};level=55;custom_fields=@(
            @{field=@{id=22;name='ITL ready commits'};length_min=0;length_max=255;access_level_rw=55}
            @{field=@{id=23;name='ITL affects'};length_min=0;length_max=100;access_level_rw=55}
        )}
        $read = New-FeedbackTicket -Generation 1
        $data = @{configuration=$Caps;ticket=$read;metadata=$metadata}
        $ready = Invoke-SourceFeedbackFixture $Root Ready $data $head
        $ready.operation.arguments.steps[0].fields.text | Should -Match 'generation 1'
        $read.ticket.notes = @((New-FeedbackNote $ready))
        (Invoke-SourceFeedbackFixture $Root Ready $data $head).status | Should -Be 'read-inspect'
        $data.inspect = New-FeedbackInspect $read
        (Invoke-SourceFeedbackFixture $Root Ready $data $head).operation.arguments.steps[0].fields.custom_fields.Count | Should -Be 2
        $data.ticket = New-FeedbackTicket -Generation 1 -Ready $head -Notes $read.ticket.notes
        (Invoke-SourceFeedbackFixture $Root Ready $data $head).operation.arguments.steps[0].action | Should -Be 'attach_tag'
        $data.remaining = 'Keep reproducer active'
        $clear = Invoke-SourceFeedbackFixture $Root Ready $data $head -Partial
        $clear.operation.arguments.steps[0].fields.custom_fields[0].value | Should -BeExactly ''
        $data.ticket = New-FeedbackTicket -Generation 1 -Tag
        (Invoke-SourceFeedbackFixture $Root Ready $data $head -Partial).operation.arguments.steps[0].action | Should -Be 'add_comment'
    }
}
