Describe 'Paired subscription observations' {
    BeforeAll {
        $measure = Join-Path $PSScriptRoot '../../scripts/measure-adaptive-delegation.ps1'
        $example = Join-Path $PSScriptRoot 'fixtures/adaptive-delegation/search.json'
        $inputFile = Join-Path $TestDrive 'данные прогона.json'
        function Measure-Study {
            $study | ConvertTo-Json -Depth 10 | Set-Content -Encoding UTF8 -LiteralPath $inputFile
            & $measure -InputPath $inputFile
        }
    }
    BeforeEach {
        $study = Get-Content -Encoding UTF8 -Raw -LiteralPath $example | ConvertFrom-Json
        $candidate = @($study.observations | Where-Object variant -EQ 'D-B')
    }

    It 'preserves equality, distinguishes context, instruction and model and never activates synthetic evidence' {
        $study.profile.work = 'form'
        $study.profile.role = '1c-metadata-manager'
        foreach ($row in @($study.observations)) {
            Add-Member -InputObject $row -NotePropertyName parentTokens -NotePropertyValue 200
            if ($row.variant -eq 'A') { $row.parentTokens = 500; continue }
            $row.role = $study.profile.role
            $control = $row.PSObject.Copy()
            $control.variant = $row.variant.Replace('B','C')
            $control.role = 'general'
            $control.seconds = 124
            $study.observations += $control
        }
        $r = Measure-Study
        $r.contrasts.comparison -join ',' | Should -Be 'A/B,A/C,B/C,B/D-B,C/D-C'
        $r.contrasts[0].meanParentTokensDelta | Should -Be -300
        $r.contrasts[2].medianSecondsDelta | Should -Be 4
        $r.contrasts[3].savingLower | Should -BeGreaterThan 0.27
        $r.variants[3].savingLower | Should -Be 0.2
        $r.variants[3].reason | Should -Be 'observation-only'
        { & $measure -InputPath $inputFile -CandidateVariant D-B } | Should -Throw '*not-qualified*'
    }

    It 'denies <case> with <reason>' -ForEach @(
        @{case='80.1';reason='saving'}
        @{case='rounded';reason='saving'}
        @{case='121';reason='time'}
        @{case='missing-check';reason='acceptance'}
        @{case='unfinished';reason='acceptance'}
        @{case='scope';reason='acceptance'}
        @{case='pool-incomplete';reason='unknown-cost'}
        @{case='unknown';reason='unknown-cost'}
        @{case='zero';reason='unknown-cost'}
        @{case='mismatch';reason='incomplete-or-incomparable'}
        @{case='no-launch';reason='incomplete-or-incomparable'}
        @{case='missing';reason='incomplete-or-incomparable'}
        @{case='other-model';reason='incomplete-or-incomparable'}
    ) {
        switch ($case) {
            '80.1' { $candidate[0].spend=80.2; $candidate[0].seconds=90 }
            'rounded' { $study.observations[0].error=0.1 }
            '121' { $candidate[0].spend=60; $candidate[0].seconds=122 }
            'missing-check' { $candidate[0].spend=40; $candidate[0].checks=$false }
            'unfinished' { $candidate[0].accepted=$false; $candidate[0].retries=2 }
            'scope' { $candidate[0].equivalent=$false }
            'pool-incomplete' { $candidate[0].completeMeter=$false }
            'unknown' { $study.meter='unknown' }
            'zero' { $study.observations | Where-Object variant -EQ A | ForEach-Object { $_.spend=0 } }
            'mismatch' { $candidate[0].conditions='f'*64 }
            'no-launch' { $candidate[0].confirmed=$false }
            'missing' { $study.observations=@($study.observations | Where-Object { $_ -ne $candidate[0] }) }
            'other-model' { $candidate[0].worker='undisclosed-secret' }
        }
        $r=Measure-Study
        $r.variants[2].reason | Should -Be $reason
        if ($case -eq 'unfinished') {
            $r.variants[2].cost | Should -Be 160
            $r.variants[2].retries | Should -Be 2
        }
        ($r | ConvertTo-Json -Depth 10) | Should -Not -Match 'undisclosed-secret'
    }

    It 'supports a same-model comparison even without a counter, never using tokens as quota' {
        $study.profile.worker=$study.profile.leader
        $study.profile.workerEffort=$study.profile.leaderEffort
        $study.observations=@($study.observations | Where-Object variant -NE 'D-B')
        $study.meter='unknown'
        $r=Measure-Study
        $r.contrasts.Count | Should -Be 1
        $r.contrasts[0].equalAcceptance | Should -BeTrue
        $r.contrasts[0].savingLower | Should -BeNullOrEmpty
        $r.contrasts[0].meanParentTokensDelta | Should -BeNullOrEmpty
    }

    It 'qualifies B on a complete <work> plan with the same model and rejects missing controls' -ForEach @(
        @{work='search';role='1c-explorer';tier='light';count=2}
        @{work='form';role='1c-metadata-manager';tier='coding';count=3}
    ) {
        $study.origin='live'
        $study.profile.work=$work
        $study.profile.launch='role'
        $study.profile.role=$role
        $study.profile.worker=$study.profile.leader
        $study.profile.workerEffort=$study.profile.leaderEffort
        $study.observations=@($study.observations | Where-Object variant -NE 'D-B')
        foreach ($row in @($study.observations | Where-Object variant -EQ B)) {
            $row.role=$role
            $row.spend=80
            if ($work -ne 'search') {
                $control=$row.PSObject.Copy()
                $control.variant='C'
                $control.role='general'
                $study.observations+=$control
            }
        }
        $catalogPath=Join-Path $TestDrive 'profile.json'
        @{client='codex';inputs=('d'*64);commit=('a'*40);roles=@(@{
            name=$role;tier=$tier;hash=('b'*64);sourceHash=('c'*64);tools=@('Read','MCP')
        })} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $catalogPath -Encoding UTF8
        $params=@{InputPath=$inputFile;CatalogPath=$catalogPath;CandidateVariant='B'}
        (Measure-Study).variants.Count | Should -Be $count
        # The previous report stays readable. It has no history evidence for a new launch.
        { & $measure @params } | Should -Throw '*not-qualified*'
        Add-Member -InputObject $study.profile -NotePropertyName history -NotePropertyValue fresh
        foreach ($row in $study.observations) {
            $mode=if ($row.variant -eq 'A') { 'none' } else { 'fresh' }
            Add-Member -InputObject $row -NotePropertyName history -NotePropertyValue $mode
        }
        $workerRow=$study.observations | Where-Object variant -EQ B | Select-Object -First 1
        $workerRow.history='inherited'
        $null=Measure-Study
        { & $measure @params } | Should -Throw '*not-qualified*'
        $workerRow.history='fresh'
        (Measure-Study).variants.Count | Should -Be $count
        $entry=& $measure @params
        $entry.summary.savingLower | Should -Be 0.2
        $entry.profile.worker | Should -Be $study.profile.leader
        $entry.profile.launch | Should -Be 'role'
        $study.observations[-1].completeMeter=$false
        $null=Measure-Study
        { & $measure @params } | Should -Throw '*not-qualified*'
        $study.observations=$study.observations[0..($study.observations.Count-2)]
        $null=Measure-Study
        { & $measure @params } | Should -Throw '*not-qualified*'
    }

    It 'does not reinterpret absent D as a same-model plan' {
        $study.origin='live'
        $study.observations=@($study.observations | Where-Object variant -NE 'D-B')
        $study.observations | Where-Object variant -EQ B | ForEach-Object { $_.spend=70 }
        (Measure-Study).variants[1].reason | Should -Be 'partial-study'
    }

    Context 'History trial' {
        BeforeEach {
            $study=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $PSScriptRoot 'fixtures/adaptive-delegation/history.json') | ConvertFrom-Json
            $fresh=@($study.observations | Where-Object variant -EQ L2)
        }

        It 'separates history and model effects, counts the whole task once and never exports' {
            $fresh[0].participants+=$fresh[0].participants[0].PSObject.Copy()
            $fresh[0].participants+=$fresh[0].participants[1].PSObject.Copy()
            $r=Measure-Study
            $r.schema | Should -Be 2
            ($r.variants.variant -join ',') | Should -Be 'L0,L1,L2,L3,L4'
            ($r.contrasts.comparison -join ',') | Should -Be 'L0/L1,L1/L2,L0/L2,L2/L3,L0/L3,L0/L4,L3/L4'
            $r.variants[1].usage.firstFresh | Should -Be 31400
            $r.variants[1].usage.compactionFresh | Should -Be 29000
            $s=$r.variants[2]
            $s.meanParentTokens | Should -Be 2500
            $s.usage.workers | Should -Be 2
            $s.usage.attempted | Should -Be 2
            $s.usage.launched | Should -Be 2
            $s.usage.input | Should -Be 7200
            $s.usage.cached | Should -Be 6000
            $s.usage.fresh | Should -Be 1200
            $s.usage.output | Should -Be 300
            $s.usage.clientMedian | Should -Be 90
            $s.median | Should -Be 110
            $s.savingLower | Should -Be 0.2
            $s.reason | Should -Be 'observation-only'
            $r.variants[3].reason | Should -Be 'observation-only'
            $study.origin='live'
            (Measure-Study).variants[2].reason | Should -Be 'history-report-only'
            { & $measure -InputPath $inputFile -CandidateVariant B } | Should -Throw '*history-report-only*'
            { & $measure -InputPath $inputFile -CatalogPath $inputFile } | Should -Throw '*history-report-only*'
        }

        It 'allows a declared same-model stage without inferring one from an incomplete trial' {
            $study.observations=@($study.observations | Where-Object { $_.variant -in 'L0','L1','L2' })
            (Measure-Study).variants[2].reason | Should -Be 'partial-study'
            $study.profile.worker=$study.profile.leader
            $report=Measure-Study
            ($report.variants.variant -join ',') | Should -Be 'L0,L1,L2'
            $report.contrasts.Count | Should -Be 3
            $report.variants[2].reason | Should -Be 'observation-only'
            $study.profile.workerEffort='persistent'
            { Measure-Study } | Should -Throw '*invalid-history-profile*'
        }

        It 'leaves missing usage unknown, counts retries, retains failed cost and rejects a mixed meter' {
            $fresh[0].participants[1].cached=$null
            $fresh[1].participants[1].firstFresh=$null
            $fresh[0].accepted=$false
            $fresh[0].retries=2
            $s=(Measure-Study).variants[2]
            $s.usage.fresh | Should -BeNullOrEmpty
            $s.usage.firstFresh | Should -BeNullOrEmpty
            $s.usage.input | Should -Be 7200
            $s.reason | Should -Be 'acceptance'
            $s.cost | Should -Be 160
            $s.retries | Should -Be 2
            $fresh[0].accepted=$true
            $study.meter='contaminated'
            $s=(Measure-Study).variants[2]
            $s.savingLower | Should -BeNullOrEmpty
            $s.reason | Should -Be 'unknown-cost'
            $fresh[0].participants=$null
            $fresh[0].launched=$null
            $s=(Measure-Study).variants[2]
            $s.usage.workers | Should -BeNullOrEmpty
            $s.usage.launched | Should -BeNullOrEmpty
            $s.comparable | Should -BeFalse
        }

        It 'requires matching launch, history, model, checks, timing and conservative spend' {
            foreach ($case in @(
                @{history='inherited'},@{history=$null},@{launched=$false},@{attempted=$null},@{confirmed=$false},
                @{role='general'},@{leader='other'},@{leaderEffort='low'},@{worker='secret'},@{effort='persistent'},
                @{conditions='c'*64},@{participants=@($fresh[0].participants[0])}
            )) {
                $key=@($case.Keys)[0]
                $old=$fresh[0].$key
                $fresh[0].$key=$case[$key]
                $check=Measure-Study
                $check.variants[2].reason | Should -Be 'incomplete-or-incomparable' -Because $key
                ($check | ConvertTo-Json -Depth 10) | Should -Not -Match 'secret'
                $fresh[0].$key=$old
            }
            $fresh[0].checks=$false
            (Measure-Study).variants[2].reason | Should -Be 'acceptance'
            $fresh[0].checks=$true
            $fresh[0].spend=80.02
            (Measure-Study).variants[2].reason | Should -Be 'saving'
            $fresh[0].spend=80
            $fresh[0].error=0.01
            (Measure-Study).variants[2].reason | Should -Be 'saving'
            $fresh[0].error=0
            $fresh[0].seconds=101
            (Measure-Study).variants[2].reason | Should -Be 'time'
            $fresh[0].seconds=100
            $study.observations[0].error=200
            (Measure-Study).variants[2].reason | Should -Be 'unknown-cost'
        }

        It 'rejects invalid snapshots, privacy leaks, mixed formats and inconsistent time' {
            $changed=$fresh[0].participants[0].PSObject.Copy()
            $changed.input++
            $fresh[0].participants+=$changed
            { Measure-Study } | Should -Throw '*conflicting-session-totals*'
            $fresh[0].participants=$fresh[0].participants[0..1]
            $fresh[0].participants[1].cached=1201
            { Measure-Study } | Should -Throw '*invalid-token-counter*'
            $fresh[0].participants[1].cached=1000
            $fresh[0].variant='C'
            { Measure-Study } | Should -Throw '*unplanned-or-duplicate*'
            $fresh[0].variant='L2'
            $fresh[0].clientSeconds=1000
            { Measure-Study } | Should -Throw '*invalid-interval*'
            $fresh[0].clientSeconds=80
            Add-Member -InputObject $fresh[0].participants[0] -NotePropertyName prompt -NotePropertyValue private
            { Measure-Study } | Should -Throw '*invalid-study-fields*'
        }
    }

    It 'rejects duplicate pairs, strings impersonating flags, and unexpected private fields' {
        $study.observations += $candidate[0]
        { Measure-Study } | Should -Throw '*duplicate*'
        $study.observations=$study.observations[0..5]
        $candidate[0].checks='false'
        { Measure-Study } | Should -Throw '*invalid-study-flag*'
        Add-Member -InputObject $study -NotePropertyName prompt -NotePropertyValue 'private'
        { Measure-Study } | Should -Throw '*invalid-study-fields*'
    }
}
