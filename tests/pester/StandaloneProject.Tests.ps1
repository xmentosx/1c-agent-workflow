Describe 'ITL standalone project without 1C' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'ComponentBuild.TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath
        $InstallerPath = $context.InstallerPath
        $ToolRoot = Join-Path ([IO.Path]::GetTempPath()) ('itl инструмент ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $ToolRoot | Out-Null
        $Tool = Join-Path $ToolRoot 'tool.exe'
        New-ComponentToolExecutable -Path $Tool

        # A developer directory with sources only: no Git, no project.json.
        function New-SourceDirectory {
            param([Parameter(Mandatory)][object[]]$Components, [hashtable]$Files)
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl отдельный проект ' + [guid]::NewGuid().ToString('N'))
            foreach ($name in $Files.Keys) { Write-ComponentTestFile -Path (Join-Path $root $name) -Value $Files[$name] }
            Write-ComponentTestFile -Path (Join-Path $root 'компоненты проекта.json') -Value (@{ components = $Components } | ConvertTo-Json -Depth 20)
            return $root
        }

        function New-ServiceComponent {
            param([string]$Id = 'service')
            [ordered]@{
                componentId = $Id; kind = 'service'; sourceProvider = 'git'; path = 'сервис'
                build = @(@{ command = $Tool; args = @('copy', 'app.txt', 'dist/app.txt') })
                test = @(@{ command = $Tool; args = @('expect', 'dist/app.txt', 'ok') })
                artifacts = @('сервис/dist')
            }
        }

        # Launching 1C, 1C tooling or the MCP registry from a standalone init is
        # a defect, so the owners of those operations record and refuse.
        function Disable-OneCOwners {
            param([Collections.Generic.List[string]]$Calls)
            foreach ($name in @('Invoke-Designer', 'Invoke-DesignerAttempt', 'Invoke-OneCSessionProcessStart', 'Start-OneCProcessBackground', 'Get-PlatformPath',
                'Invoke-Vibecoding1cMcpRegistryOperation', 'Install-ItlUiTools', 'Sync-ItlClientSurface', 'Install-AiRules1c', 'Install-VanessaAutomation', 'Install-RoctupMcp', 'Initialize-Project')) {
                Get-Command $name -CommandType Function | Should -Not -BeNullOrEmpty
                Set-Item -Path "function:global:$name" -Value ({ $Calls.Add($name); throw "$name must not run" }.GetNewClosure())
            }
        }
    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    AfterAll {
        if ($ToolRoot) { Remove-Item -LiteralPath $ToolRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'initializes, checks and packages a <Kind> project offline' -ForEach @(
        @{ Kind = 'web'; Runtime = 'node'; Files = @{
            'приложение/package.json' = '{"name":"demo","version":"1.0.0","private":true,"scripts":{"build":"node build.js","test":"node test.js"}}'
            'приложение/build.js' = "const fs=require('fs');fs.mkdirSync('dist',{recursive:true});fs.writeFileSync('dist/index.html','<h1>Привет</h1>');"
            'приложение/test.js' = "const fs=require('fs');if(!fs.readFileSync('dist/index.html','utf8').includes('Привет'))process.exit(1);console.log('тест пройден');"
        }; Build = @{ command = 'npm'; args = @('run', 'build', '--offline') }; Test = @{ command = 'npm'; args = @('test', '--offline') } }
        @{ Kind = 'python-service'; Runtime = 'python'; Files = @{
            'приложение/build.py' = "import pathlib`npathlib.Path('dist').mkdir(exist_ok=True)`npathlib.Path('dist/index.html').write_text('Привет', encoding='utf-8')`n"
            'приложение/test_app.py' = "import pathlib, unittest`nclass T(unittest.TestCase):`n    def test_text(self):`n        self.assertIn('Привет', pathlib.Path('dist/index.html').read_text(encoding='utf-8'))`n        print('тест пройден')`n"
        }; Build = @{ command = 'python'; args = @('-B', 'build.py') }; Test = @{ command = 'python'; args = @('-B', '-m', 'unittest', 'test_app') } }
    ) {
        # The real tool proves the route when present; the stub keeps the same
        # lifecycle covered on a machine without it.
        & cmd.exe /d /c "$Runtime --version >nul 2>nul"
        $hasRuntime = $LASTEXITCODE -eq 0
        if (-not $hasRuntime) {
            $Files = @{ 'приложение/source.html' = 'Привет, тест пройден' }
            $Build = @{ command = $Tool; args = @('copy', 'source.html', 'dist/index.html') }
            $Test = @{ command = $Tool; args = @('expect', 'dist/index.html', 'Привет') }
        }
        $Root = New-SourceDirectory -Files $Files -Components @([ordered]@{ componentId = 'app'; kind = $Kind; sourceProvider = 'git'; path = 'приложение'; build = @($Build); test = @($Test); artifacts = @('приложение/dist') })
        $before = @(Get-ChildItem -LiteralPath $Root -Recurse -File | ForEach-Object { "$($_.FullName)|$((Get-FileHash -LiteralPath $_.FullName).Hash)" })

        $calls = [Collections.Generic.List[string]]::new()
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Disable-OneCOwners -Calls $calls
        $ProjectComponentsPath = 'компоненты проекта.json'
        Read-ProjectConfig
        Initialize-ItlStandaloneProject *> $null
        $calls.Count | Should -Be 0

        $config = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | ConvertFrom-Json
        $config.projectKind | Should -Be 'standalone'
        @($config.components).Count | Should -Be 1
        Test-ItlStandaloneProject | Should -BeTrue
        foreach ($entry in $before) { $path, $hash = $entry -split '\|'; (Get-FileHash -LiteralPath $path).Hash | Should -Be $hash }
        & git -C $Root rev-parse --verify --quiet HEAD | Should -BeNullOrEmpty
        @(& git -C $Root check-ignore 'build/result/x' '.agent-1c/runtime/x' 'logs/x').Count | Should -Be 3

        [IO.File]::AppendAllText((Join-Path $Root '.gitignore'), "`n__pycache__/`n")
        $component = Resolve-ItlProjectComponent -ComponentId app
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.error | Should -BeNullOrEmpty
        $evidence.status | Should -Be 'passed'
        [IO.File]::ReadAllText((Join-Path $Root $evidence.logPath)) | Should -Match '(тест|проверка) пройден'
        (Export-ItlComponentPackage -Component $component).manifest.verified | Should -BeTrue
        $calls.Count | Should -Be 0
    }

    It 'is idempotent, keeps other settings and appends only new components' {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        Write-ComponentTestFile -Path (Join-Path $Root '.agent-1c/project.json') -Value '{ "schemaVersion": 1, "verificationPolicy": "block", "custom": { "deep": { "a": [1, 2] } } }'
        $arguments = @('-InitMode', 'standalone', '-ProjectComponentsPath', 'компоненты проекта.json')
        $first = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action init-project -Arguments $arguments
        $first.exitCode | Should -Be 0 -Because $first.text
        $first.status.stage | Should -Be 'init.complete'
        $first.status.userReport | Should -Match 'component-build -ComponentId service'
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $text = [IO.File]::ReadAllText($configPath)
        ($text | ConvertFrom-Json).verificationPolicy | Should -Be 'block'
        @(($text | ConvertFrom-Json).custom.deep.a) | Should -Be @(1, 2)
        $ignore = [IO.File]::ReadAllText((Join-Path $Root '.gitignore'))

        $changed = New-ServiceComponent
        $changed.path = 'другое'
        Write-ComponentTestFile -Path (Join-Path $Root 'компоненты проекта.json') -Value (@{ components = @($changed, (New-ServiceComponent -Id 'second')) } | ConvertTo-Json -Depth 20)
        $again = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action init-project -Arguments @('-InitMode', 'standalone')
        $again.exitCode | Should -Be 0 -Because $again.text
        [IO.File]::ReadAllText($configPath) | Should -BeExactly $text
        [IO.File]::ReadAllText((Join-Path $Root '.gitignore')) | Should -BeExactly $ignore

        $added = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action init-project -Arguments $arguments
        $added.exitCode | Should -Be 0 -Because $added.text
        $components = @(([IO.File]::ReadAllText($configPath) | ConvertFrom-Json).components)
        @($components | ForEach-Object { $_.componentId }) | Should -Be @('service', 'second')
        $components[0].path | Should -BeExactly 'сервис'
    }

    It 'refuses a 1C project without changes and accepts the explicit conversion' {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        $configPath = Join-Path $Root '.agent-1c/project.json'
        $original = '{ "schemaVersion": 1, "exportPath": "src/cf", "sourceInfoBasePath": "C:\\базы\\источник" }'
        Write-ComponentTestFile -Path $configPath -Value $original
        $arguments = @('-InitMode', 'standalone', '-ProjectComponentsPath', 'компоненты проекта.json')
        $refused = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action init-project -Arguments $arguments
        $refused.exitCode | Should -Not -Be 0
        $refused.text | Should -Match 'ITL_STANDALONE_INIT_ONEC_PROJECT'
        $refused.text | Should -Match 'sourceInfoBasePath'
        [IO.File]::ReadAllText($configPath) | Should -BeExactly $original
        Join-Path $Root '.git' | Should -Not -Exist

        # First continuation: the 1C project keeps its kind and gains a component.
        Set-ComponentTestProject -Root $Root -Change { param($config)
            $config | Add-Member -NotePropertyName components -NotePropertyValue @([pscustomobject]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' }, [pscustomobject](New-ServiceComponent))
        }
        $build = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-build -Arguments @('-ComponentId', 'service')
        $build.exitCode | Should -Be 0 -Because $build.text

        # Second continuation: the user names the new kind.
        Write-ComponentTestFile -Path $configPath -Value $original.Replace('"schemaVersion": 1,', '"schemaVersion": 1, "projectKind": "standalone",')
        $converted = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action init-project -Arguments $arguments
        $converted.exitCode | Should -Be 0 -Because $converted.text
        ([IO.File]::ReadAllText($configPath) | ConvertFrom-Json).sourceInfoBasePath | Should -BeExactly 'C:\базы\источник'
    }

    It 'recognizes a 1C project by <Marker>' -ForEach @(
        @{ Marker = '.dev.env'; File = '.dev.env'; Value = "SOURCE_INFOBASE_PATH='C:\базы\источник'`n" }
        @{ Marker = 'configuration sources'; File = 'src/cf/Configuration.xml'; Value = '<MetaDataObject/>' }
    ) {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok'; $File = $Value } -Components @(New-ServiceComponent)
        $previous = $env:SOURCE_INFOBASE_PATH
        try { . $HelperPath -ProjectRoot $Root -Action help *> $null } finally { $env:SOURCE_INFOBASE_PATH = $previous }
        Read-ProjectConfig
        $ProjectComponentsPath = 'компоненты проекта.json'
        { Initialize-ItlStandaloneProject 6> $null } | Should -Throw "*ITL_STANDALONE_INIT_ONEC_PROJECT*$(Split-Path -Leaf $File)*"
    }

    It 'explains <Case> and works after the correction' -ForEach @(
        @{ Case = 'a missing component list'; Json = '{ "components": [] }'; Expected = 'ITL_STANDALONE_COMPONENTS_FILE' }
        @{ Case = 'a 1C component'; Json = '{ "components": [ { "componentId": "main", "kind": "onec-configuration", "sourceProvider": "git", "path": "src/cf" } ] }'; Expected = 'ITL_STANDALONE_ONEC_COMPONENT' }
        @{ Case = 'an invalid command'; Json = '{ "components": [ { "componentId": "web", "kind": "web", "sourceProvider": "git", "path": "web", "test": "npm test" } ] }'; Expected = 'ITL_COMPONENT_COMMAND_INVALID' }
        @{ Case = 'an unknown dependency'; Json = '{ "components": [ { "componentId": "web", "kind": "web", "sourceProvider": "git", "path": "web", "dependencies": ["нет"] } ] }'; Expected = 'ITL_COMPONENT' }
    ) {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        $list = Join-Path $Root 'компоненты проекта.json'
        $valid = [IO.File]::ReadAllText($list)
        Write-ComponentTestFile -Path $list -Value $Json
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $ProjectComponentsPath = 'компоненты проекта.json'
        { Initialize-ItlStandaloneProject 6> $null } | Should -Throw "*$Expected*"
        Join-Path $Root '.agent-1c/project.json' | Should -Not -Exist
        Join-Path $Root '.git' | Should -Not -Exist

        Write-ComponentTestFile -Path $list -Value $valid
        Read-ProjectConfig
        Initialize-ItlStandaloneProject *> $null
        Join-Path $Root '.agent-1c/project.json' | Should -Exist
    }

    It 'requires components and accepts them from project.json' {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Initialize-ItlStandaloneProject 6> $null } | Should -Throw '*ITL_STANDALONE_COMPONENTS_REQUIRED*-ProjectComponentsPath*'
        Copy-Item -LiteralPath (Join-Path $Root 'компоненты проекта.json') -Destination (New-Item -ItemType Directory -Force -Path (Join-Path $Root '.agent-1c')).FullName
        Move-Item -LiteralPath (Join-Path $Root '.agent-1c/компоненты проекта.json') -Destination (Join-Path $Root '.agent-1c/project.json')
        Read-ProjectConfig
        Initialize-ItlStandaloneProject *> $null
        Test-ItlStandaloneProject | Should -BeTrue
    }

    It 'does not nest a repository inside another one' {
        $Root = New-SourceDirectory -Files @{ 'вложенный/сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        & git -C $Root init --quiet
        $nested = Join-Path $Root 'вложенный'
        . $HelperPath -ProjectRoot $nested -Action help *> $null
        Read-ProjectConfig
        $ProjectComponentsPath = Join-Path $Root 'компоненты проекта.json'
        { Initialize-ItlStandaloneProject 6> $null } | Should -Throw '*ITL_STANDALONE_NESTED_REPOSITORY*git init*'
        & git -C $nested init --quiet
        Initialize-ItlStandaloneProject *> $null
        Join-Path $nested '.agent-1c/project.json' | Should -Exist
    }

    It 'names the alternative for infobase actions only in a standalone project' {
        $Root = New-ComponentTestProject -Components @(New-ServiceComponent) -Files @{ 'сервис/app.txt' = 'ok' }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        foreach ($case in @(
            @('new-dev-branch', 'ordinary Git branches'), @('sync-master', 'ordinary Git branches'), @('refresh-dev-branch', 'ordinary Git branches'),
            @('verify-dev-branch', 'component-build.*check-components'), @('publish-dev-branch', 'component-package.*export-component-result'),
            @('loadfrom1cbase', 'edit the component sources'), @('update-workflow', 'install-agent-1c-workflow')
        )) {
            { Assert-ItlActionAvailableForProjectKind -Action $case[0] } | Should -Throw '*ITL_STANDALONE_ACTION_UNAVAILABLE*'
            try { Assert-ItlActionAvailableForProjectKind -Action $case[0] } catch { $_.Exception.Message | Should -Match $case[1] }
        }
        # The component orchestrator serves these two in a standalone project.
        foreach ($action in @('check-dev-branch', 'export-dev-branch-result', 'component-build', 'component-package', 'list-components', 'status', 'init-project')) {
            { Assert-ItlActionAvailableForProjectKind -Action $action } | Should -Not -Throw
        }

        $refused = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action new-dev-branch
        $refused.exitCode | Should -Not -Be 0
        $refused.text | Should -Match 'ITL_STANDALONE_ACTION_UNAVAILABLE'

        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components += [pscustomobject]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' } }
        Read-ProjectConfig
        { Assert-ItlActionAvailableForProjectKind -Action 'new-dev-branch' } | Should -Not -Throw
        Set-ComponentTestProject -Root $Root -Change { param($config) $config.PSObject.Properties.Remove('projectKind'); $config.PSObject.Properties.Remove('components') }
        Read-ProjectConfig
        { Assert-ItlActionAvailableForProjectKind -Action 'new-dev-branch' } | Should -Not -Throw
    }

    It 'bootstraps through the public installer and builds with the installed copy' {
        $Root = New-SourceDirectory -Files @{ 'сервис/app.txt' = 'ok' } -Components @(New-ServiceComponent)
        $result = Invoke-TestPowerShellFile -FilePath $InstallerPath -Arguments @('-ProjectRoot', $Root, '-InitMode', 'standalone', '-ProjectComponentsPath', (Join-Path $Root 'компоненты проекта.json'), '-SkipWorkflowSourceFreshnessCheck')
        $result.exitCode | Should -Be 0 -Because $result.combinedText
        ([IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | ConvertFrom-Json).projectKind | Should -Be 'standalone'
        foreach ($absent in @('.dev.env', 'AGENTS.md', '.codex/config.toml', '.kilo')) { Join-Path $Root $absent | Should -Not -Exist }
        & git -C $Root rev-parse --verify --quiet HEAD | Should -BeNullOrEmpty

        $installed = Join-Path $Root '.agents/skills/1c-workflow/scripts/agent-1c.ps1'
        $build = Invoke-ComponentTestAction -HelperPath $installed -Root $Root -Action component-build -Arguments @('-ComponentId', 'service')
        $build.exitCode | Should -Be 0 -Because $build.text
        $package = Invoke-ComponentTestAction -HelperPath $installed -Root $Root -Action component-package -Arguments @('-ComponentId', 'service')
        $package.exitCode | Should -Be 0 -Because $package.text
        ([IO.File]::ReadAllText($package.status.resultManifestPath) | ConvertFrom-Json).verified | Should -BeTrue
    }
}
