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
