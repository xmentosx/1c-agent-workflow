Describe 'ITL component build, test and package' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'ComponentBuild.TestSupport.ps1')
        $HelperPath = (Initialize-WorkflowPesterContext).HelperPath
        $ToolRoot = Join-Path ([IO.Path]::GetTempPath()) ('itl инструмент ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $ToolRoot | Out-Null
        $Tool = Join-Path $ToolRoot 'tool.exe'
        New-ComponentToolExecutable -Path $Tool
        # The same forwarding line as in the shims npm writes on Windows.
        Write-ComponentTestFile -Path (Join-Path $ToolRoot 'shim.cmd') -Value "@ECHO off`r`nSETLOCAL`r`n`"%~dp0tool.exe`" %*`r`n"
        Write-ComponentTestFile -Path (Join-Path $ToolRoot 'shim') -Value "#!/bin/sh`n"

        function Get-WebComponent {
            param([hashtable]$Override = @{})
            $component = [ordered]@{
                componentId = 'web/portal'; kind = 'web'; sourceProvider = 'git'; path = 'веб часть'
                build = @(@{ command = $Tool; args = @('copy', 'исходник.txt', 'dist/страница 1.html') })
                test = @(@{ command = $Tool; args = @('expect', 'dist/страница 1.html', 'готово') })
                artifacts = @('веб часть/dist')
            }
            foreach ($name in $Override.Keys) { $component[$name] = $Override[$name] }
            return $component
        }

        $WebFiles = @{ 'веб часть/исходник.txt' = 'готово' }
    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    AfterAll {
        if ($ToolRoot) { Remove-Item -LiteralPath $ToolRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'builds, tests and packages a component without starting 1C' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files $WebFiles
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $launches = [Collections.Generic.List[string]]::new()
        foreach ($name in @('Invoke-Designer', 'Invoke-DesignerAttempt', 'Invoke-OneCSessionProcessStart', 'Start-OneCProcessBackground', 'Get-PlatformPath')) {
            Get-Command $name -CommandType Function | Should -Not -BeNullOrEmpty
            Set-Item -Path "function:$name" -Value ([scriptblock]::Create("`$launches.Add('$name'); throw '1C must not start'"))
        }
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        Test-ItlComponentHasBuildRoute -Component $component | Should -BeTrue

        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.error | Should -BeNullOrEmpty
        $evidence.status | Should -Be 'passed'
        $evidence.testStatus | Should -Be 'passed'
        $evidence.sourceIdentityStatus | Should -Be 'exact'
        $evidence.sourceCommit | Should -Be ([string](& git -C $Root rev-parse HEAD))
        @($evidence.steps | ForEach-Object { "$($_.step):$($_.status):$($_.exitCode)" }) | Should -Be @('build:passed:0', 'test:passed:0')
        @($evidence.artifacts).Count | Should -Be 1
        $evidence.artifacts[0].path | Should -BeExactly 'веб часть/dist/страница 1.html'
        [IO.File]::ReadAllText((Join-Path $Root $evidence.logPath)) | Should -Match 'проверка пройдена'
        Join-Path $Root '.agent-1c/runtime/component-checks/web%2Fportal.json' | Should -Exist
        (Get-ItlComponentBuildEvidence -Component $component).fresh | Should -BeTrue

        $package = Export-ItlComponentPackage -Component $component
        $package.manifest.verified | Should -BeTrue
        $package.manifest.status | Should -Be 'passed'
        $directory = Split-Path -Parent $package.manifestPath
        [IO.File]::ReadAllText((Join-Path $directory 'веб часть/dist/страница 1.html')) | Should -BeExactly 'готово'
        $text = [IO.File]::ReadAllText($package.manifestPath)
        $text | Should -Not -Match ([regex]::Escape((Split-Path -Leaf $Root)))
        $text | Should -Not -Match '[A-Za-z]:\\\\|logPath|tool\.exe'
        $launches.Count | Should -Be 0
        # Packaging is output too and must not make the evidence stale.
        (Get-ItlComponentBuildEvidence -Component $component).fresh | Should -BeTrue
    }

    It 'keeps the fingerprint independent of ignored files and artifacts but not of sources and commands' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent -Override @{ testsPath = 'проверки'; artifacts = @('веб часть/bundle-*.js') }) -Files ($WebFiles + @{ 'проверки/a.txt' = '1'; 'вне/other.txt' = '1' })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $first = Get-ItlComponentInputFingerprint -Component $component
        $first.fileCount | Should -Be 2

        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/node_modules/m/index.js') -Value 'generated'
        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/bundle-1.js') -Value 'artifact'
        Write-ComponentTestFile -Path (Join-Path $Root 'вне/other.txt') -Value '2'
        (Get-ItlComponentInputFingerprint -Component $component).fingerprint | Should -BeExactly $first.fingerprint

        Write-ComponentTestFile -Path (Join-Path $Root 'проверки/a.txt') -Value '2'
        (Get-ItlComponentInputFingerprint -Component $component).fingerprint | Should -Not -BeExactly $first.fingerprint
        Write-ComponentTestFile -Path (Join-Path $Root 'проверки/a.txt') -Value '1'
        (Get-ItlComponentInputFingerprint -Component $component).fingerprint | Should -BeExactly $first.fingerprint

        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/новый файл.txt') -Value 'untracked'
        (Get-ItlComponentInputFingerprint -Component $component).fileCount | Should -Be 3
        Remove-Item -LiteralPath (Join-Path $Root 'веб часть/новый файл.txt')
        $component.test[0].args = @('expect', 'dist/страница 1.html', 'иначе')
        (Get-ItlComponentInputFingerprint -Component $component).fingerprint | Should -Not -BeExactly $first.fingerprint
    }

    It 'fingerprints files of a repository nested inside the component' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files $WebFiles
        $nested = Join-Path $Root 'веб часть/вложенный'
        Write-ComponentTestFile -Path (Join-Path $nested 'a.txt') -Value '1'
        & git -C $nested init --quiet
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $first = Get-ItlComponentInputFingerprint -Component $component
        $first.fileCount | Should -Be 2
        Write-ComponentTestFile -Path (Join-Path $nested 'a.txt') -Value '2'
        (Get-ItlComponentInputFingerprint -Component $component).fingerprint | Should -Not -BeExactly $first.fingerprint
    }

    It 'works outside Git and in a separate component repository' {
        $Root = New-ComponentTestProject -NoGit -Components @(Get-WebComponent) -Files $WebFiles
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
        $evidence.status | Should -Be 'passed'
        $evidence.sourceIdentityStatus | Should -Be 'unversioned'
        $evidence.sourceCommit | Should -BeExactly ''

        $external = Join-Path $Root 'внешний репозиторий'
        Write-ComponentTestFile -Path (Join-Path $external 'src/исходник.txt') -Value 'готово'
        & git -C $external init --quiet
        & git -C $external config user.email test@example.com
        & git -C $external config user.name Fixture
        Save-ComponentTestCommit -Root $external
        Set-ComponentTestProject -Root $Root -Change { param($config)
            $config.components = @([pscustomobject](Get-WebComponent -Override @{ path = 'src'; repositoryPath = $external; artifacts = @('src/dist') }))
        }
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.error | Should -BeNullOrEmpty
        $evidence.status | Should -Be 'passed'
        $evidence.sourceCommit | Should -Be ([string](& git -C $external rev-parse HEAD))
        $manifest = (Export-ItlComponentPackage -Component $component).manifest
        $manifest.verified | Should -BeTrue
        $manifest.artifacts[0].sha256 | Should -Be (Get-FileHash -LiteralPath (Join-Path $external 'src/dist/страница 1.html')).Hash
    }

    It 'passes spaces, Cyrillic, quotes and shell characters unchanged to <Kind>' -ForEach @(
        @{ Kind = 'an executable'; File = 'tool.exe' }
        @{ Kind = 'a .cmd shim'; File = 'shim.cmd' }
        @{ Kind = 'a shim named without extension'; File = 'shim' }
    ) {
        $values = @('простой', 'два слова', 'кавычка " внутри', '"в кавычках"', 'a&b|c<d>e^f', '100% %PATH% %ITL_QUOTE%', '!знак!', 'C:\каталог с пробелом\', '\"', 'a"&echo взлом', '', '*.txt', '(x)', 'конец\\')
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ build = @(@{ command = (Join-Path $ToolRoot $File); args = @('echo') + $values }); test = @(); artifacts = @() })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
        $log = [IO.File]::ReadAllText((Join-Path $Root $evidence.logPath))
        $log | Should -Match "получено: $($values.Count)"
        $received = @([IO.File]::ReadAllText((Join-Path $Root 'веб часть/arguments.txt')).TrimEnd("`n") -split "`n")
        $received | Should -BeExactly $values
        [Environment]::GetEnvironmentVariable('ITL_QUOTE', 'Process') | Should -BeNullOrEmpty
    }

    It 'finds a .cmd tool on PATH although a shell script has the same name' {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ build = @{ command = 'shim'; args = @('copy', 'исходник.txt', 'dist/a.txt') }; test = @{ command = 'shim'; args = 'expect', 'dist/a.txt', 'готово' } })
        $path = $env:PATH
        try {
            $env:PATH = "$ToolRoot;$path"
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
        } finally { $env:PATH = $path }
        $evidence.error | Should -BeNullOrEmpty
        $evidence.status | Should -Be 'passed'
    }

    It 'stops at a failed build, keeps its output and passes after the correction' {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ build = @(@{ command = $Tool; args = @('break') }) })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
        $evidence.status | Should -Be 'failed'
        $evidence.testStatus | Should -Be 'not-run'
        $evidence.error | Should -Match 'exit code 3'
        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/dist/старая сборка.html') -Value 'готово'
        (Get-ItlComponentBuildEvidence -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).fresh | Should -BeTrue
        @($evidence.steps).Count | Should -Be 1
        [IO.File]::ReadAllText((Join-Path $Root $evidence.logPath)) | Should -Match 'ошибка сборки'
        { Export-ItlComponentPackage -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal') -AllowUnverified } | Should -Throw '*ITL_COMPONENT_ARTIFACTS_NOT_BUILT*component-build*'

        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0].build[0].args = @('copy', 'исходник.txt', 'dist/a.html'); $config.components[0].test[0].args[1] = 'dist/a.html' }
        Read-ProjectConfig
        (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).status | Should -Be 'passed'
    }

    It 'reports a failed test and hands the build over only with that status' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files @{ 'веб часть/исходник.txt' = 'черновик' }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.status | Should -Be 'failed'
        $evidence.testStatus | Should -Be 'failed'
        $manifest = (Export-ItlComponentPackage -Component $component -WarningVariable warnings -WarningAction SilentlyContinue).manifest
        $manifest.verified | Should -BeFalse
        $manifest.status | Should -Be 'failed'
        @($manifest.limitations) | Should -Contain 'tests-failed'
        "$warnings" | Should -Match 'unverified'

        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/исходник.txt') -Value 'готово'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.status | Should -Be 'passed'
        $evidence.sourceIdentityStatus | Should -Be 'modified'
    }

    It 'never reports a component without tests as verified' {
        $Root = New-ComponentTestProject -Files $WebFiles -Settings @{ verificationPolicy = 'block' } -Components @(Get-WebComponent -Override @{ test = @() })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.status | Should -Be 'partial'
        $evidence.testStatus | Should -Be 'not-declared'
        { Export-ItlComponentPackage -Component $component -AllowUnverified } | Should -Throw '*verificationPolicy=block*tests-not-declared*Declare its test commands*'

        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0].test = @([pscustomobject]@{ command = $Tool; args = @('expect', 'dist/страница 1.html', 'готово') }) }
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        (Invoke-ItlComponentBuildRoute -Component $component).status | Should -Be 'passed'
        (Export-ItlComponentPackage -Component $component).manifest.verified | Should -BeTrue
    }

    It 'treats a subset of steps as partial' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files $WebFiles
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component -Steps build
        $evidence.status | Should -Be 'partial'
        $evidence.testStatus | Should -Be 'not-run'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component -Steps test
        $evidence.status | Should -Be 'partial'
        $evidence.testStatus | Should -Be 'passed'
        $evidence.nextStep | Should -Match 'build'
    }

    It 'names a missing <Case>' -ForEach @(
        @{ Case = 'tool'; Status = 'unverified'; Override = @{ build = @(@{ command = 'itl-нет-такой-программы' }) }; Expected = 'ITL_COMPONENT_COMMAND_NOT_FOUND*PATH' }
        @{ Case = 'artifact'; Status = 'failed'; Override = @{ artifacts = @('веб часть/dist', 'веб часть/out/*.zip') }; Expected = 'ITL_COMPONENT_ARTIFACT_MISSING*веб часть/out/*.zip' }
        @{ Case = 'working directory'; Status = 'failed'; Override = @{ build = @(@{ command = 'cmd.exe'; workingDirectory = 'нет' }) }; Expected = 'ITL_COMPONENT_WORKING_DIRECTORY_MISSING*нет' }
        @{ Case = 'source'; Status = 'failed'; Override = @{ paths = @('веб часть', 'пусто') }; Expected = 'ITL_COMPONENT_SOURCE_MISSING*пусто' }
    ) {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override $Override)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
        $evidence.status | Should -Be $Status
        $evidence.error.Contains($Expected.Split('*')[0]) | Should -BeTrue -Because $evidence.error
        $evidence.error.Contains($Expected.Substring($Expected.IndexOf('*') + 1)) | Should -BeTrue -Because $evidence.error
        (Get-ItlComponentBuildEvidence -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).status | Should -Be $Status
    }

    It 'refuses to start 1C and scripts Windows cannot execute' {
        $Root = New-ComponentTestProject -Files ($WebFiles + @{ 'веб часть/build.ps1' = 'exit 0' }) -Components @(Get-WebComponent -Override @{ build = @(@{ command = 'build.ps1' }) })
        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/bin/1cv8.exe') -Value 'stub'
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).error | Should -BeLike 'ITL_COMPONENT_COMMAND_NOT_EXECUTABLE*powershell.exe*-File*'
        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0].build[0].command = 'bin/1cv8.exe' }
        Read-ProjectConfig
        (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).error | Should -BeLike 'ITL_COMPONENT_COMMAND_ONEC*'

        Set-ComponentTestProject -Root $Root -Change { param($config)
            $config.components[0].build[0].command = 'powershell.exe'
            $config.components[0].build[0] | Add-Member -NotePropertyName args -NotePropertyValue @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'build.ps1')
            $config.components[0].test[0].args = @('expect', 'исходник.txt', 'готово')
            $config.components[0].artifacts = @()
        }
        Read-ProjectConfig
        (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).status | Should -Be 'passed'
    }

    It 'stops only its own process tree on timeout and keeps the output' {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ build = @(@{ command = $Tool; args = @('hang', 'dist.pid'); timeoutSeconds = 4 }); artifacts = @('веб часть/dist.pid') })
        $foreign = Start-Process -FilePath $Tool -ArgumentList 'sleep' -WindowStyle Hidden -PassThru
        try {
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Read-ProjectConfig
            $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')
            $evidence.status | Should -Be 'failed'
            $evidence.error | Should -Match 'ITL_COMPONENT_STEP_TIMEOUT'
            [IO.File]::ReadAllText((Join-Path $Root $evidence.logPath)) | Should -Match 'жду ответа'
            $ids = @([IO.File]::ReadAllText((Join-Path $Root 'веб часть/dist.pid')) -split ' ')
            $ids.Count | Should -Be 2
            foreach ($id in $ids) { Get-Process -Id $id -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -eq 'tool' } | Should -BeNullOrEmpty }
            $foreign.HasExited | Should -BeFalse
        } finally { if (-not $foreign.HasExited) { $foreign.Kill(); $foreign.WaitForExit() } }
    }

    It 'does not pass when sources change during the run and names them' {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ package = @(@{ command = $Tool; args = @('append', 'версия.txt', '1') }) })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.status | Should -Be 'failed'
        $evidence.testStatus | Should -Be 'not-run'
        $evidence.error | Should -Match 'ITL_COMPONENT_INPUTS_CHANGED.*веб часть/версия\.txt.*\.gitignore'

        [IO.File]::AppendAllText((Join-Path $Root '.gitignore'), "версия.txt`n")
        (Invoke-ItlComponentBuildRoute -Component $component).status | Should -Be 'passed'
    }

    It 'marks evidence stale after a source edit and records that in the package' {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files $WebFiles
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        Get-ItlComponentBuildEvidence -Component $component | Should -BeNullOrEmpty
        { Export-ItlComponentPackage -Component $component } | Should -Throw '*ITL_COMPONENT_NOT_BUILT*component-build -ComponentId web/portal*'
        $null = Invoke-ItlComponentBuildRoute -Component $component
        Write-ComponentTestFile -Path (Join-Path $Root 'веб часть/исходник.txt') -Value 'готово, правка'
        $evidence = Get-ItlComponentBuildEvidence -Component $component
        $evidence.fresh | Should -BeFalse
        $evidence.staleReason | Should -Be 'source-changed'
        $manifest = (Export-ItlComponentPackage -Component $component -WarningAction SilentlyContinue).manifest
        $manifest.verified | Should -BeFalse
        $manifest.status | Should -Be 'partial'
        @($manifest.limitations) | Should -Contain 'source-changed-after-check'
    }

    It 'refuses a <Case> artifact until the component is rebuilt' -ForEach @(
        @{ Case = 'tampered'; Change = { param($file) [IO.File]::AppendAllText($file, 'x') } }
        @{ Case = 'removed'; Change = { param($file) Remove-Item -LiteralPath $file } }
        @{ Case = 'foreign'; Change = { param($file) [IO.File]::WriteAllText("$file.map", 'x') } }
    ) {
        $Root = New-ComponentTestProject -Components @(Get-WebComponent) -Files $WebFiles
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $component = Resolve-ItlProjectComponent -ComponentId 'web/portal'
        $null = Invoke-ItlComponentBuildRoute -Component $component
        $file = Join-Path $Root 'веб часть/dist/страница 1.html'
        & $Change $file
        (Get-ItlComponentBuildEvidence -Component $component).staleReason | Should -Be 'artifacts-changed'
        { Export-ItlComponentPackage -Component $component -AllowUnverified } | Should -Throw '*ITL_COMPONENT_ARTIFACT_CHANGED*component-build*'
        Join-Path $Root 'build/result' | Should -Not -Exist
        (Invoke-ItlComponentBuildRoute -Component $component).status | Should -Be 'passed'
        (Export-ItlComponentPackage -Component $component).manifest.verified | Should -BeTrue
    }

    It 'rejects a malformed <Field> declaration with a correction' -ForEach @(
        @{ Field = 'build'; Value = 'npm run build'; Expected = '*ITL_COMPONENT_COMMAND_INVALID*args*' }
        @{ Field = 'test'; Value = @{ command = 'npm'; timeoutSeconds = 0 }; Expected = '*timeoutSeconds*1 to 86400*' }
        @{ Field = 'package'; Value = @{ command = 'npm'; args = @(@{ a = 1 }) }; Expected = '*only strings*' }
        @{ Field = 'artifacts'; Value = @('C:\чужое'); Expected = '*ITL_COMPONENT_ARTIFACT_PATH_INVALID*' }
        @{ Field = 'artifacts'; Value = @('di*/a.zip'); Expected = '*last segment*' }
    ) {
        $Root = New-ComponentTestProject -NoGit -Files $WebFiles -Components @(Get-WebComponent -Override @{ $Field = $Value })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectComponents } | Should -Throw $Expected
    }

    It 'rejects paths outside the project' {
        $Root = New-ComponentTestProject -NoGit -Files $WebFiles -Components @(Get-WebComponent -Override @{ artifacts = @('../чужое.zip') })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'web/portal')).error | Should -BeLike 'ITL_COMPONENT_PATH_OUTSIDE*'
    }

    It 'serves the dispatcher contract of component-build and component-package' {
        $Root = New-ComponentTestProject -Files $WebFiles -Components @(Get-WebComponent -Override @{ test = @() })
        $build = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-build -Arguments @('-ComponentId', 'web/portal')
        $build.exitCode | Should -Be 0 -Because $build.text
        $build.text | Should -Match 'partial'
        $package = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-package -Arguments @('-ComponentId', 'web/portal')
        $package.exitCode | Should -Be 0 -Because $package.text
        $package.status.status | Should -Be 'succeeded'
        $package.status.resultManifestPath | Should -Exist
        $package.status.resultPath | Should -Be (Split-Path -Parent $package.status.resultManifestPath)
        ([IO.File]::ReadAllText($package.status.resultManifestPath) | ConvertFrom-Json).testStatus | Should -Be 'not-declared'

        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0].test = @([pscustomobject]@{ command = $Tool; args = @('expect', 'dist/страница 1.html', 'другое') }) }
        $failed = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-build -Arguments @('-ComponentPath', (Join-Path $Root 'веб часть'))
        $failed.exitCode | Should -Not -Be 0
        $failed.status.errorMessage | Should -Match 'ITL_COMPONENT_STEP_FAILED'
        ([IO.File]::ReadAllText((Join-Path $Root '.agent-1c/runtime/component-checks/web%2Fportal.json')) | ConvertFrom-Json).testStatus | Should -Be 'failed'
    }
}
