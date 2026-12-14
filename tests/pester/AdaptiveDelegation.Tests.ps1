Describe 'Installed session delegation' {
    BeforeAll {
        $root = Join-Path $TestDrive 'Копия проекта'
        $repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
        $skill = '.agents/skills/1c-workflow'
        $scripts = "$skill/scripts"
        $helper = Join-Path $root "$scripts/adaptive-delegation.ps1"
        $policy = Join-Path $root "$scripts/delegation/approved.json"
        $compare = Join-Path $repo 'scripts/compare-delegation-catalog.ps1'
        $measure = Join-Path $repo 'scripts/measure-adaptive-delegation.ps1'
        $source = Join-Path $TestDrive 'Исходные роли'
        $catalogPath = Join-Path $TestDrive 'catalog.json'
        $studyPath = Join-Path $TestDrive 'study.json'
        $clients = @('codex','claude-code','kilocode')
        $routes = @('omega-pool','claude-subscription','kilo-confirmed')
        $commit = 'a'*40
        function Write-FixtureText($Path,$Value) {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
            [IO.File]::WriteAllText($Path,$Value,[Text.UTF8Encoding]::new($false))
        }
        function Write-FixtureJson($Path,$Value) { Write-FixtureText $Path ($Value | ConvertTo-Json -Depth 15) }
        function Add-ManifestFile($Name,$Text,$From,$Owner) {
            $path = Join-Path $root $Name
            Write-FixtureText $path $Text
            $files[$Name]=@{source=$From; installedHash=(Get-FileHash -LiteralPath $path).Hash; owners=@($Owner)}
        }
        $files=@{}
        $map=@{}
        $configPath=Join-Path $root '.agent-1c/project.json'
        $manifestPath=Join-Path $root '.ai-rules.json'
        $modePath=Join-Path $root '.dev.env'
        $parts=@('adaptive-delegation.ps1','delegation/approved.json','delegation/contract.ps1')
        $parts+=@('core','lifecycle','runtime-values','client-adapters','ai-rules-migration' | ForEach-Object {"lib/agent-1c.$_.ps1"})
        foreach ($part in $parts + @('../references/adaptive-delegation.md')) {
            $dest=Join-Path $root "$scripts/$part"
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
            Copy-Item -LiteralPath (Join-Path $repo "$scripts/$part") -Destination $dest
        }
        (Get-Content -Raw -Encoding UTF8 $policy | ConvertFrom-Json).entries.Count | Should -Be 0
        Add-ManifestFile 'AGENTS.md' 'shared' 'AGENTS.md' $clients
        $files['AGENTS.md'].rulesDir='.claude/rules-1c'
        Add-ManifestFile 'CLAUDE.md' 'Claude client' 'adapters/claude-code.yaml#entry' 'claude-code'
        Add-ManifestFile 'USER-RULES.md' 'initial' 'USER-RULES.md' $clients
        $files['USER-RULES.md'].template=$true
        Write-FixtureText (Join-Path $root 'USER-RULES.md') 'installed user block'
        $front = '---','name: 1c-explorer','modelTier: light','tools: ["Read","MCP"]','---','read only'
        $roleFile=Join-Path $source 'content/agents/explorer.md'
        Write-FixtureText $roleFile ($front -join [Environment]::NewLine)
        foreach ($i in 0..2) {
            $client=$clients[$i]
            $map[$client]=@{coding='';light='';analysis=''}
            $dir=@('.codex','.claude','.kilo')[$i]
            $rules=if ($i) { 'rules-1c' } else { 'rules' }
            foreach ($rule in 'subagents','subagent-core') {
                Add-ManifestFile "$dir/$rules/$rule.md" "rules-$rule" "content/rules/$rule.md" $client
            }
            if ($i) {
                Add-ManifestFile "$dir/agents/explorer.md" (('---','name: 1c-explorer','---','read only') -join [Environment]::NewLine) 'content/agents/explorer.md' $client
            } else {
                Add-ManifestFile "$dir/agents/explorer.toml" 'name = "1c-explorer"' 'content/agents/explorer.md' $client
            }
        }
        foreach ($name in 'metadata-manager','planner','arch-reviewer','cold-reader') {
            Add-ManifestFile ".codex/agents/$name.toml" ('name = "1c-' + $name + '"') "content/agents/$name.md" 'codex'
        }
        Write-FixtureJson $configPath @{aiRules=@{tools=$clients;modelTiersByClient=@{}}}
        Write-FixtureJson $manifestPath @{version='test'; tools=$clients; files=$files; modelTiersByClient=$map}
        Write-FixtureJson (Join-Path $root '.agent-1c/dependency-lock.json') @{dependencies=@{aiRules1c=@{ref='test';commit=$commit}}}
        $entries=@()
        $contexts=@()
        foreach ($i in 0..2) {
            $client=$clients[$i]
            $catalog=& $compare -RulesRoot $source -ProjectRoot $root -Client $client -Commit $commit -Conditions ('b'*64)
            Write-FixtureJson $catalogPath $catalog
            # Exercise the live-import branch on an isolated fake host, never in the package.
            $study=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fixtures/adaptive-delegation/search.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $study.origin='live'
            Add-Member -InputObject $study.profile -NotePropertyName history -NotePropertyValue fresh
            foreach ($row in $study.observations) {
                $mode=if ($row.variant -eq 'A') { 'none' } else { 'fresh' }
                Add-Member -InputObject $row -NotePropertyName history -NotePropertyValue $mode
            }
            $p=$study.profile
            $p.client=$client; $p.route=$routes[$i]; $p.boundary="pool-$i"; $p.worker="worker-$i"
            $study.observations | Where-Object variant -EQ D-B | ForEach-Object { $_.worker=$p.worker }
            Write-FixtureJson $studyPath $study
            $entries+=& $measure -InputPath $studyPath -CatalogPath $catalogPath -CandidateVariant D-B
            $contexts+=@{
                client=$client; version=$p.version; route=$p.route; boundary=$p.boundary
                leader=$p.leader; leaderEffort=$p.leaderEffort; access=$p.access; work='search'; role='1c-explorer'
                choice='auto'; path='full-cycle'; risk='bounded'; eligible=$true; hostAllowed=$true
                available=$true; routeConfirmed=$true; perCall=$true; offers=@("worker-$i@medium")
                required=@('Read'); granted=@('Read','MCP')
                benefit='parallel'; history='fresh'; historyConfirmed=$true
            }
        }
    }

    BeforeEach {
        Write-FixtureJson $policy @{schema=1;entries=$entries}
        Write-FixtureText $modePath 'ORCHESTRATION=standard'
        $c=$contexts[0].Clone()
    }

    It 'keeps user choice, host restrictions, payment, version, permissions and role boundaries' {
        foreach ($case in @(
            @{choice='direct'},@{path='quick-fix'},@{path='docs-fix'},@{hostAllowed=$false},@{hostAllowed='false'},
            @{available=$false},@{routeConfirmed=$false},@{version='later'},@{offers=@('worker-1@medium')},
            @{granted=@('Read')},@{granted=@('Read','MCP','Write')},@{risk='high'},@{role='explore'},@{role='1c-cold-reader'},@{perCall=$false},
            @{route='claude-subscription'},@{boundary='pool-1'},@{required=@('Write')},@{suppressAutomatic=$true}
        )) {
            $inputContext=$contexts[0].Clone()
            foreach ($key in $case.Keys) { $inputContext[$key]=$case[$key] }
            (& $helper -Context $inputContext).action | Should -Be 'direct' -Because ($case.Keys -join ',')
        }
        Write-FixtureJson $policy @{schema=1;entries=@()}
        (& $helper -Context $c).reason | Should -Be 'no-evidence'
        $c.choice='native'
        (& $helper -Context $c).action | Should -Be 'native'
        $c.choice='auto'
        Write-FixtureText $modePath 'ORCHESTRATION=economy'
        (& $helper -Context $c).action | Should -Be 'native'
    }

    It 'interleaves calls and overlaps runspaces with all project files held read-only' {
        $locks=@()
        $runs=@()
        try {
            foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -Force -File) {
                $locks+=[IO.File]::Open($file.FullName,'Open','Read','Read')
            }
            foreach ($i in 0,1,2,0) {
                $ps=[PowerShell]::Create()
                [void]$ps.AddCommand($helper).AddParameter('Context',$contexts[$i])
                $runs+=@{ps=$ps;handle=$ps.BeginInvoke();index=$i}
            }
            foreach ($i in 3,2,1,0) {
                $run=$runs[$i]
                $result=$run.ps.EndInvoke($run.handle)
                $run.ps.Streams.Error.Count | Should -Be 0
                $result[0].reason | Should -Be 'qualified'
                $result[0].model | Should -Be "worker-$($run.index)"
            }
        } finally {
            foreach ($run in $runs) { $run.ps.Dispose() }
            foreach ($lock in $locks) { $lock.Dispose() }
        }
    }

    It 'separates decision, attempt, model, measurement and recovery without echoing private data' {
        $d=& $helper -Context $c
        $d.action | Should -Be 'delegate'
        $facts=@{attempted=$true;model='secret';text='private'}
        (& $helper -Decision $d -Observation @{}).state | Should -Be 'unknown'
        (& $helper -Decision $d -Observation $facts).state | Should -Be 'attempted'
        $facts.launched=$true; $facts.result='interrupted'
        $status=& $helper -Decision $d -Observation $facts
        $status.model | Should -Be 'mismatch'
        $status.measurement | Should -Be 'unknown'
        $status.suppressAutomatic | Should -BeTrue
        $status.continuation | Should -Be 'reconcile'
        ($status | ConvertTo-Json) | Should -Not -Match 'secret|private'
        $c.interrupted=$true
        (& $helper -Context $c).action | Should -Be 'reconcile'
        $c.interrupted=$false; $c.work='form'
        (& $helper -Context $c).reason | Should -Be 'scope-conflict'
        foreach ($key in 'client','boundary','role','model','effort') { $facts[$key]=$d.$key }
        $facts.result='returned'
        $unknown=& $helper -Decision $d -Observation $facts
        $unknown.model | Should -Be 'confirmed'
        $unknown.history | Should -Be 'unknown'
        $unknown.suppressAutomatic | Should -BeTrue
        $facts.history='fresh'
        $verified=& $helper -Decision $d -Observation $facts
        $verified.history | Should -Be 'confirmed'
        $verified.effort | Should -Be 'confirmed'
        $verified.role | Should -Be 'confirmed'
        $verified.continuation | Should -Be 'verify'
        $verified.suppressAutomatic | Should -BeFalse
        foreach ($key in 'model','effort','role','boundary','client','history') {
            $bad=$facts.Clone()
            $bad[$key]=if ($key -eq 'history') { 'inherited' } else { 'secret' }
            $mismatch=& $helper -Decision $d -Observation $bad
            $mismatch.suppressAutomatic | Should -BeTrue -Because $key
            if ($key -eq 'history') { $mismatch.history | Should -Be 'mismatch' }
            ($mismatch | ConvertTo-Json) | Should -Not -Match 'secret|private'
        }
    }

    It 'does not copy unknown history or turn file counts into a launch, even with a model map' {
        foreach ($choice in 'standard','native','auto') {
            $trial=$c.Clone()
            $trial.choice=$choice
            foreach ($fact in $false,'true',1,@($true)) {
                $trial.historyConfirmed=$fact
                (& $helper -Context $trial).reason | Should -Be 'unknown-history'
            }
            $trial.historyConfirmed=$true
            $trial.Remove('history')
            (& $helper -Context $trial).reason | Should -Be 'unknown-history'
            $trial.history='paginated'
            (& $helper -Context $trial).reason | Should -Be 'unknown-history'
        }
        $c.choice='standard'
        $c.Remove('benefit')
        $c.files=5; $c.objects=2; $c.modules=3
        (& $helper -Context $c).reason | Should -Be 'no-clear-benefit'
        Write-FixtureText $modePath 'ORCHESTRATION=economy'
        $c.historyConfirmed=$false
        (& $helper -Context $c).action | Should -Be 'direct'
    }

    It 'uses the current native role with no model selection and refuses unverified access' {
        Write-FixtureJson $policy @{schema=1;entries=@()}
        foreach ($i in 0..2) {
            $trial=$contexts[$i].Clone()
            $trial.choice='standard'
            foreach ($benefit in 'parallel','context') {
                $trial.benefit=$benefit
                $d=& $helper -Context $trial
                $d.action | Should -Be 'native'
                $d.history | Should -Be 'fresh'
                $d.client | Should -Be $clients[$i]
                $d.PSObject.Properties.Name | Should -Not -Contain 'model'
                $facts=@{attempted=$true;launched=$true;client=$d.client;role=$d.role;boundary=$d.boundary
                    history='fresh';model='native';effort='high';result='returned'}
                $observation=& $helper -Decision $d -Observation $facts
                $observation.continuation | Should -Be 'verify'
                $observation.model | Should -Be 'observed'
            }
            foreach ($case in @(@{routeConfirmed=$false},@{hostAllowed=$false},@{suppressAutomatic=$true},
                @{choice='invalid'},@{version='unknown'},@{access=''},@{boundary='unknown'},@{benefit='count'},
                @{granted=@('Read','MCP','Write')},@{granted=@('Read')},@{history='unknown'},@{role='explore'})) {
                $bad=$trial.Clone()
                foreach ($key in $case.Keys) { $bad[$key]=$case[$key] }
                (& $helper -Context $bad).action | Should -Be 'direct' -Because ($case.Keys -join ',')
            }
        }
        $c.choice='auto'
        (& $helper -Context $c).reason | Should -Be 'no-evidence'
    }

    It 'runs the installed PowerShell example with real input bindings and a missing capability' {
        $doc=[IO.File]::ReadAllText((Join-Path $root "$skill/references/adaptive-delegation.md"))
        $sample=[regex]::Match($doc,'(?s)```powershell\s+(.+?)```').Groups[1].Value
        $example=[scriptblock]::Create($sample)
        $client=$c.client; $build=$c.version; $route=$c.route; $subscriptionProfile=$c.boundary
        $parentModel=$c.leader; $parentEffort=$c.leaderEffort; $permissionProfile=$c.access
        $work='search'; $risk='bounded'; $choice='standard'; $projectAgent=$c.role
        $permitted=$fitsRoleAndRules=$verifiedSubscription=$hasQuotaAndModel=$true
        $exclusive=$needsReconciliation=$previousMismatch=$canChooseModel=$false
        $modelEffortPairs=@(); $neededTools=$c.required; $effectiveTools=$c.granted
        $benefit='context'; $history='fresh'; $sameCheckedAssignment=$false; $reason=$null
        Push-Location -LiteralPath $root
        try {
            foreach ($canEnforceHistory in $true,$false) {
                $decision=$null
                . $example
                $expected=if ($canEnforceHistory) { 'native' } else { 'direct' }
                $decision.action | Should -Be $expected
            }
        } finally { Pop-Location }
    }

    It 'limits an explicit mode and native model expectations to one assignment' {
        $c.choice='standard'; $c.Remove('benefit')
        $c.sessionMode='economy'
        $c.nativeModel='configured'; $c.nativeEffort='persistent'
        $d=& $helper -Context $c
        $d.action | Should -Be 'native'
        $d.history | Should -Be 'fresh'
        $facts=@{client=$d.client;role=$d.role;boundary=$d.boundary;history='fresh'
            attempted=$true;launched=$true;result='returned';model='configured';effort='persistent'}
        $observed=& $helper -Decision $d -Observation $facts
        $observed.model | Should -Be 'confirmed'
        $observed.effort | Should -Be 'confirmed'
        $observed.continuation | Should -Be 'verify'
        $facts.effort='high'
        $mismatch=& $helper -Decision $d -Observation $facts
        $mismatch.effort | Should -Be 'mismatch'
        $mismatch.suppressAutomatic | Should -BeTrue
        $facts.effort='persistent'; $facts.attempted=$false
        (& $helper -Decision $d -Observation $facts).suppressAutomatic | Should -BeTrue
        $other=$contexts[1].Clone()
        $other.choice='standard'; $other.Remove('benefit')
        (& $helper -Context $other).reason | Should -Be 'no-clear-benefit'
        [IO.File]::ReadAllText($modePath) | Should -Be 'ORCHESTRATION=standard'
        Write-FixtureText $modePath 'ORCHESTRATION=economy'
        $c.sessionMode='standard'
        (& $helper -Context $c).reason | Should -Be 'no-clear-benefit'
        $c.sessionMode='foreign-mode'
        (& $helper -Context $c).reason | Should -Be 'unknown-mode'
        [IO.File]::ReadAllText($modePath) | Should -Be 'ORCHESTRATION=economy'
    }

    It 'keeps intentional inheritance separate from resuming the same checked assignment' {
        $c.choice='standard'; $c.history='inherited'
        (& $helper -Context $c).reason | Should -Be 'inheritance-not-requested'
        foreach ($reason in 'quality','explicit') {
            $c.historyReason=$reason
            (& $helper -Context $c).history | Should -Be 'inherited'
        }
        $c.choice='auto'
        (& $helper -Context $c).action | Should -Be 'direct'
        $c.choice='standard'; $c.history='resume'; $c.Remove('benefit')
        (& $helper -Context $c).action | Should -Be 'reconcile'
        $c.resumeVerified='true'
        (& $helper -Context $c).action | Should -Be 'reconcile'
        $c.resumeVerified=$true
        (& $helper -Context $c).history | Should -Be 'resume'
        $c.interrupted=$true
        (& $helper -Context $c).action | Should -Be 'reconcile'
    }

    It 'keeps incomplete or conflicting form work with one writer and out of review routing' {
        $c.choice='standard'; $c.work='form'; $c.soleWriter=$true
        $c.granted=@('Read','MCP','Edit','Write')
        foreach ($role in '1c-planner','1c-cold-reader','1c-arch-reviewer') {
            $c.role=$role
            (& $helper -Context $c).reason | Should -Be 'special-role'
        }
        $c.role='1c-metadata-manager'
        $d=& $helper -Context $c
        $d.action | Should -Be 'native'
        $facts=@{attempted=$true;launched=$true;client=$d.client;role=$d.role;boundary=$d.boundary
            history='fresh';result='returned'}
        (& $helper -Decision $d -Observation $facts).continuation | Should -Be 'verify'
        foreach ($case in @(@{result='interrupted'},@{result='failed'},@{role='other'},@{history='inherited'},
            @{uncertainEffects=$true},@{result='unknown'},@{launched=$false})) {
            $changed=$facts.Clone()
            foreach ($key in $case.Keys) { $changed[$key]=$case[$key] }
            (& $helper -Decision $d -Observation $changed).continuation | Should -Be 'reconcile'
        }
        $c.granted=@('Read','MCP','Edit')
        (& $helper -Context $c).action | Should -Be 'direct'
        $c.soleWriter=$false
        (& $helper -Context $c).action | Should -Be 'reconcile'
        $c.choice='direct'
        (& $helper -Context $c).action | Should -Be 'reconcile'
    }

    It 'rejects a previous qualification without history even if all other identifiers match' {
        $old=$entries[0] | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $old.profile.PSObject.Properties.Remove('history')
        . (Join-Path $repo "$scripts/delegation/contract.ps1")
        $old.profileId=Get-ItlDelegationProfileId $old.profile
        $old.profileId | Should -Not -Be $entries[0].profileId
        Write-FixtureJson $policy @{schema=1;entries=@($old)}
        (& $helper -Context $c).reason | Should -Be 'outside-evidence'
    }

    It 'keeps one writer for a linked form and does not repeat an interrupted mutation' {
        $c.work='form'; $c.interrupted=$true; $c.soleWriter=$true
        (& $helper -Context $c).reason | Should -Be 'inspect-operations-and-diff'
        $c.interrupted=$false; $c.soleWriter=$false
        (& $helper -Context $c).action | Should -Be 'reconcile'
        $c.soleWriter=$true
        (& $helper -Context $c).reason | Should -Be 'special-role'
        $ast=[Management.Automation.Language.Parser]::ParseFile($helper,[ref]$null,[ref]$null)
        $commands=@($ast.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst]},$true) | ForEach-Object { $_.GetCommandName() })
        ($commands -join ' ') | Should -Not -Match '(Invoke-RestMethod|Start-Process|Invoke-WebRequest|Invoke-DevBranchCheck|Load-Configuration)'
    }

    It 'withdraws a reviewed row on evidence, role or policy drift' {
        $copy=($entries[0] | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
        $copy.summary.upper=161
        Write-FixtureJson $policy @{schema=1;entries=@($copy)}
        (& $helper -Context $c).action | Should -Be 'direct'
        Write-FixtureJson $policy @{schema=1;entries=$entries}
        $rolePath=Join-Path $root '.codex/agents/explorer.toml'
        $text=[IO.File]::ReadAllText($rolePath)
        try {
            Write-FixtureText $rolePath 'changed'
            (& $helper -Context $c).reason | Should -Be 'role-drift'
            (& $helper -Context $contexts[1]).action | Should -Be 'delegate'
        } finally { Write-FixtureText $rolePath $text }
    }

    It 'keeps explicit inheritance in its own client and never launches a reviewer' {
        $config=[IO.File]::ReadAllText($configPath)
        $manifest=[IO.File]::ReadAllText($manifestPath)
        try {
            foreach ($value in 'SUBAGENT_MODEL_LIGHT=','# off (default)') {
                $map.codex.light=$value
                Write-FixtureJson $configPath @{aiRules=@{tools=$clients;modelTiersByClient=@{codex=$map.codex}}}
                Write-FixtureJson $manifestPath @{version='test'; tools=$clients; files=$files; modelTiersByClient=$map}
                (& $helper -Context $c).reason | Should -Be 'invalid-model-setting'
            }
            Write-FixtureText $manifestPath $manifest
            $map.codex.light='inherit'
            Write-FixtureJson $configPath @{aiRules=@{tools=$clients;modelTiersByClient=@{codex=$map.codex}}}
            (& $helper -Context $c).reason | Should -Be 'map-drift'
            Write-FixtureJson $manifestPath @{version='test'; tools=$clients; files=$files; modelTiersByClient=$map}
            (& $helper -Context $c).action | Should -Be 'native'
            (& $helper -Context $contexts[2]).action | Should -Be 'delegate'
            $c.role='1c-code-reviewer'
            (& $helper -Context $c).action | Should -Be 'direct'
        } finally {
            $map.codex.light=''
            Write-FixtureText $configPath $config
            Write-FixtureText $manifestPath $manifest
        }
    }

    It 'limits adapter drift to the actual reader and invalidates shared user overrides across clients' {
        foreach ($name in 'CLAUDE.md','.claude/rules-1c/subagents.md','USER-RULES.md','AGENTS.md') {
            $file=Join-Path $root $name
            $saved=[IO.File]::ReadAllText($file)
            try {
                Write-FixtureText $file 'new instruction'
                foreach ($i in 0..2) {
                    $expected = if ($i -eq 1 -or $name -in 'USER-RULES.md','AGENTS.md') { 'direct' } else { 'delegate' }
                    (& $helper -Context $contexts[$i]).action | Should -Be $expected -Because "$name / $i"
                }
            } finally { Write-FixtureText $file $saved }
        }
    }

    It 'uses a qualified B via role inheritance without a per-call model override' {
        $case=Get-Content -Raw -Encoding UTF8 -LiteralPath $studyPath | ConvertFrom-Json
        $path=Join-Path $TestDrive 'same.json'
        $case.profile.worker=$case.profile.leader
        $case.profile.workerEffort=$case.profile.leaderEffort
        $case.profile.launch='role'
        $case.observations=@($case.observations | Where-Object variant -NE D-B)
        $case.observations | Where-Object variant -EQ B | ForEach-Object { $_.spend=80 }
        Write-FixtureJson $path $case
        $entry=& $measure -InputPath $path -CatalogPath $catalogPath -CandidateVariant B
        Write-FixtureJson $policy @{schema=1;entries=@($entry)}
        $local=$contexts[2].Clone()
        $local.perCall=$false
        $local.offers=@('large@high')
        $answer=& $helper -Context $local
        $answer.action | Should -Be 'delegate'
        $answer.launch | Should -Be 'role'
        $answer.model | Should -Be $local.leader
        $local.leaderEffort='low'
        (& $helper -Context $local).action | Should -Be 'direct'
    }

    It 'reinstates a scoped candidate only after repeat measurement with the same threshold' {
        $case=Get-Content -Raw -Encoding UTF8 -LiteralPath $studyPath | ConvertFrom-Json
        $path=Join-Path $TestDrive 'повтор.json'
        $case.profile.version='test-2'
        $newContext=$contexts[2].Clone()
        $newContext.version=$case.profile.version
        (& $helper -Context $newContext).action | Should -Be 'direct'
        $row=$case.observations | Where-Object variant -EQ D-B | Select-Object -First 1
        foreach ($key in 'spend','seconds','checks','completeMeter') {
            $saved=$row.$key
            $row.$key=if ($key -in 'spend','seconds') { $saved + 1 } else { $false }
            Write-FixtureJson $path $case
            { & $measure -InputPath $path -CatalogPath $catalogPath -CandidateVariant D-B } | Should -Throw '*not-qualified*'
            $row.$key=$saved
        }
        Write-FixtureJson $path $case
        $new=& $measure -InputPath $path -CatalogPath $catalogPath -CandidateVariant D-B
        Write-FixtureJson $policy @{schema=1;entries=@($new)}
        (& $helper -Context $newContext).action | Should -Be 'delegate'
        (& $helper -Context $contexts[2]).action | Should -Be 'direct'
    }

    It 'uses the retained compatibility install for optional comparison and reasons without a baseline' {
        $compatibility=Join-Path $repo 'scripts/test-ai-rules-compatibility.ps1'
        $ast=[Management.Automation.Language.Parser]::ParseFile($compatibility,[ref]$null,[ref]$null)
        $definition=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Save-DelegationCompatibility'},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
        $work=Join-Path $TestDrive 'проверка'
        $seed=Join-Path $work 'project-kilocode'
        [void][IO.Directory]::CreateDirectory($seed)
        foreach ($name in '.ai-rules.json','AGENTS.md','USER-RULES.md','.kilo') {
            Copy-Item -Recurse -Force -LiteralPath (Join-Path $root $name) -Destination $seed
        }
        $opt=@{ScriptPath=$compare;WorkRoot=$work;RulesRoot=$source;Commit=$commit;Client='kilocode'}
        Save-DelegationCompatibility @opt
        $target=Join-Path $work 'delegation/kilocode.json'
        $r=Get-Content -Raw -Encoding UTF8 -LiteralPath $target | ConvertFrom-Json
        $r.impact[0].reason | Should -Be 'no-baseline'
        $previous=Join-Path $work 'previous'
        [void][IO.Directory]::CreateDirectory($previous)
        Copy-Item -LiteralPath $catalogPath -Destination (Join-Path $previous 'kilocode.json')
        $conditions=Join-Path $work 'conditions.json'
        Write-FixtureJson $conditions @{kilocode=('b'*64)}
        Save-DelegationCompatibility @opt -BaselineDirectory $previous -ConditionsPath $conditions
        $r=Get-Content -Raw -Encoding UTF8 -LiteralPath $target | ConvertFrom-Json
        $r.impact[0].repeat | Should -BeFalse
        Save-DelegationCompatibility @opt -BaselineDirectory $previous
        $r=Get-Content -Raw -Encoding UTF8 -LiteralPath $target | ConvertFrom-Json
        $r.impact[0].repeat | Should -BeTrue
    }

    It 'reports removal and addition separately on a rename without granting the old authority' {
        $other=Join-Path $TestDrive 'новый каталог'
        $renamed=[IO.File]::ReadAllText($roleFile).Replace('1c-explorer','1c-new-reader')
        Write-FixtureText (Join-Path $other 'content/agents/new-reader.md') $renamed
        $old=[IO.File]::ReadAllText($manifestPath)
        try {
            $newFiles=$files.Clone()
            $name='.kilo/agents/new-reader.md'
            $path=Join-Path $root $name
            Write-FixtureText $path $renamed
            $newFiles.Remove('.kilo/agents/explorer.md')
            $newFiles[$name]=@{source='content/agents/new-reader.md';installedHash=(Get-FileHash $path).Hash;owners=@('kilocode')}
            Write-FixtureJson $manifestPath @{version='test';tools=$clients;files=$newFiles;modelTiersByClient=$map}
            $diff=& $compare -RulesRoot $other -ProjectRoot $root -Client kilocode -Commit ('d'*40) -PreviousPath $catalogPath -Conditions ('b'*64)
            $diff.impact.reason | Should -Contain 'removed'
            $diff.impact.reason | Should -Contain 'added'
            $newContext=$contexts[2].Clone()
            $newContext.role='1c-new-reader'
            (& $helper -Context $newContext).action | Should -Be 'direct'
        } finally { Write-FixtureText $manifestPath $old }
    }

    It 'compares roles by source and render, preserves unchanged clients, and repeats on unknown impact' {
        $argsForCatalog=@{RulesRoot=$source;ProjectRoot=$root;Client='kilocode';Commit=('c'*40);PreviousPath=$catalogPath}
        (& $compare @argsForCatalog).impact[0].repeat | Should -BeTrue
        $argsForCatalog.Conditions='b'*64
        (& $compare @argsForCatalog).impact[0].repeat | Should -BeFalse
        $original=[IO.File]::ReadAllText($roleFile)
        try {
            Write-FixtureText $roleFile ($original.Replace('"Read"','"Edit"'))
            $changed=(& $compare @argsForCatalog).impact[0]
            $changed.reason | Should -Be 'role-changed'
            $changed.changes | Should -Contain 'permissions'
        } finally { Write-FixtureText $roleFile $original }
    }
}
