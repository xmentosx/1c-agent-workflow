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
            @{granted=@('Read')},@{risk='high'},@{role='explore'},@{role='1c-cold-reader'},@{perCall=$false},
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
        (& $helper -Decision $d -Observation $facts).model | Should -Be 'confirmed'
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
            (& $compare @argsForCatalog).impact[0].reason | Should -Be 'role-changed'
        } finally { Write-FixtureText $roleFile $original }
    }
}
