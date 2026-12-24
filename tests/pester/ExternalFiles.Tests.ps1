Describe 'External processors and reports' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath

        function Write-FixtureFile {
            param([string]$Path, [string]$Text)
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
            [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
        }

        function New-ExternalFileProject {
            param([object[]]$Components = @(), [hashtable]$Settings = @{ sourceMode = 'base-only' })
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl внешние файлы ' + [guid]::NewGuid().ToString('N'))
            $config = [ordered]@{ aiRules = @{ tools = @('kilocode') } }
            foreach ($name in $Settings.Keys) { $config[$name] = $Settings[$name] }
            if ($Components.Count) { $config['components'] = $Components }
            Write-FixtureFile (Join-Path $root '.agent-1c/project.json') ($config | ConvertTo-Json -Depth 12)
            Write-FixtureFile (Join-Path $root '.gitignore') "/.agent-1c/runtime/`n/.agent-1c/tmp/`n/.agent-1c/dev-branches/`n/logs/`n/build/`n"
            foreach ($arguments in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'test@example.invalid'), @('config', 'user.name', 'test'), @('add', '--all'), @('commit', '-q', '-m', 'start'))) { & git -C $root @arguments | Out-Null }
            $base = Join-Path $root 'база пользователя'
            Write-FixtureFile (Join-Path $root '.agent-1c/dev-branches/base-workplace.json') ([ordered]@{
                workplaceKind = 'base'; infoBaseOwnership = 'direct'; devBranchName = 'base-workplace'; safeDevBranchName = 'base-workplace'; devBranch = 'master'
                devBranchKind = 'base'; infoBaseKind = 'file'; devBranchInfoBasePath = $base; initializationStatus = 'ready'; createdFromCommit = (& git -C $root rev-parse HEAD)
            } | ConvertTo-Json)
            return $root
        }

        # Stands in for 1C: a build copies the root XML, an unpacking writes sources
        # and opening succeeds unless a module carries the marker of a broken one.
        $Platform = {
            $script:Launches = [Collections.Generic.List[string]]::new()
            function Get-ItlExternalFileScaffold {
                param($Type)
                $path = Join-Path $script:ProjectRoot '.agent-1c/tmp/заготовка.ps1'
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
                [IO.File]::WriteAllText($path, "param(`$Name,`$SrcDir); [IO.File]::WriteAllText((Join-Path `$SrcDir `"`$Name.xml`"), `"<MetaDataObject><$($Type.root)><Properties><Name>`$Name</Name></Properties></$($Type.root)></MetaDataObject>`")", [Text.UTF8Encoding]::new($true))
                return $path
            }
            function Invoke-Designer {
                param($InfoBaseKind, $InfoBasePath, $User, $Password, [string[]]$DesignerArgs)
                $script:Launches.Add("$($DesignerArgs[0]) $InfoBasePath")
                if ($DesignerArgs[0] -eq '/DumpExternalDataProcessorOrReportToFiles') {
                    [IO.File]::WriteAllText((Join-Path $DesignerArgs[1] 'ГотоваяОбработка.xml'), '<MetaDataObject><ExternalDataProcessor><Properties><Name>ГотоваяОбработка</Name></Properties></ExternalDataProcessor></MetaDataObject>')
                } elseif (-not $script:SilentBuildFailure) { Copy-Item -LiteralPath $DesignerArgs[1] -Destination $DesignerArgs[2] }
            }
            function Test-ItlExternalFileOpens {
                param($Target, $Path, $Kind)
                $script:Launches.Add("open $($Target.path)")
                if ($script:BrokenModule) { throw 'ITL_EXTERNAL_FILE_NOT_OPENED: object-module: ожидается имя параметра' }
                return [pscustomobject]@{ notOpenedForms = @('Настройки') }
            }
            $script:SilentBuildFailure = $false
            $script:BrokenModule = $false
        }
    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    It 'goes from nothing to a checked report and hands over the file itself' {
        $Root = New-ExternalFileProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        . $Platform
        $created = Initialize-ItlExternalFile -ComponentId 'debts' -Kind report -Name 'ОтчетПоДолгам' 6> $null
        $created.appliesTo | Should -Be @('onec-main')
        $config = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | ConvertFrom-Json
        # The implicit configuration keeps its mode when the first component is declared.
        $config.components[0].sourceMode | Should -Be 'base-only'
        Test-ItlBaseOnlyProject | Should -BeTrue

        $selection = Get-ItlComponentSelection
        @($selection.entries | Where-Object { $_.selected } | ForEach-Object { $_.component.componentId }) | Should -Be @('debts')
        $component = Resolve-ItlProjectComponent -ComponentId 'debts'
        @((Get-ItlComponentRoutes -Component $component -State (Read-ItlBaseWorkplace)).kind) | Should -Be @('build')
        $evidence = Invoke-ItlComponentBuildRoute -Component $component
        $evidence.status | Should -Be 'passed'
        @($evidence.steps[1].notOpenedForms) | Should -Be @('Настройки')
        $base = Join-Path $Root 'база пользователя'
        @($script:Launches) | Should -Be @("/LoadExternalDataProcessorOrReportFromFiles $base", "open $base")

        $package = Export-ItlComponentPackage -Component $component
        $package.manifest.verified | Should -BeTrue
        Test-Path -LiteralPath (Join-Path (Split-Path -Parent $package.manifestPath) 'ОтчетПоДолгам.erf') | Should -BeTrue

        # The proof belongs to these sources, this base and what is loaded in it.
        $record = Join-Path $Root '.agent-1c/dev-branches/base-workplace.json'
        $before = [IO.File]::ReadAllText($record)
        $state = $before | ConvertFrom-Json
        $state | Add-Member -NotePropertyName lastExtensionDesignerFingerprint -NotePropertyValue 'другое расширение'
        Write-FixtureFile $record ($state | ConvertTo-Json)
        (Get-ItlComponentBuildEvidence -Component $component).staleReason | Should -Be 'source-changed'
        Write-FixtureFile $record $before
        (Get-ItlComponentBuildEvidence -Component $component).fresh | Should -BeTrue
        Write-FixtureFile (Join-Path $Root 'src/erf/debts/ОтчетПоДолгам/Ext/ObjectModule.bsl') '// правка'
        (Get-ItlComponentBuildEvidence -Component $component).fresh | Should -BeFalse
    }

    It 'builds a new or changed file by itself when only the result is asked for' {
        $Root = New-ExternalFileProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        . $Platform
        Initialize-ItlExternalFile -ComponentId 'debts' -Kind report -Name 'ОтчетПоДолгам' *> $null
        $component = Resolve-ItlProjectComponent -ComponentId 'debts'
        # The real helper is another process of the same action.
        $script:Calls = [Collections.Generic.List[string]]::new()
        function Invoke-ItlComponentHelper {
            param($HelperAction, $Arguments, $Completed)
            $script:Calls.Add($HelperAction)
            $result = [pscustomobject]@{ succeeded = $true; error = ''; manifestPath = ''; resultPath = ''; statusPath = '' }
            if ($HelperAction -ceq 'component-build') {
                $evidence = Invoke-ItlComponentBuildRoute -Component $component
                if ($evidence.status -ceq 'failed') { $result.succeeded = $false; $result.error = $evidence.error }
            } else { $result.manifestPath = (Export-ItlComponentPackage -Component $component).manifestPath }
            return $result
        }
        $result = { ((Export-ItlComponentResults *>&1 | Where-Object { $_.PSObject.Properties['components'] }).components | Where-Object { $_.componentId -ceq 'debts' }).status }
        & $result | Should -Be 'exported'
        & $result | Should -Be 'exported'
        Write-FixtureFile (Join-Path $Root 'src/erf/debts/ОтчетПоДолгам/Ext/ObjectModule.bsl') '// правка'
        & $result | Should -Be 'exported'
        @($script:Calls) | Should -Be @('component-build', 'component-package', 'component-package', 'component-build', 'component-package')

        # A former file never stands in for one that could not be built.
        Write-FixtureFile (Join-Path $Root 'src/erf/debts/ОтчетПоДолгам/Ext/ObjectModule.bsl') '// ошибка'
        $script:SilentBuildFailure = $true
        { Export-ItlComponentResults *> $null } | Should -Throw '*ITL_EXTERNAL_FILE_BUILD*'
        $script:Calls[-1] | Should -Be 'component-build'
    }

    It 'never passes a file that the platform did not build or could not open' {
        $Root = New-ExternalFileProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        . $Platform
        Initialize-ItlExternalFile -ComponentId 'debts' -Kind report -Name 'ОтчетПоДолгам' *> $null
        $component = Resolve-ItlProjectComponent -ComponentId 'debts'
        (Invoke-ItlComponentBuildRoute -Component $component).status | Should -Be 'passed'
        # Designer returns success for unreadable sources, and the former file is still there.
        $script:SilentBuildFailure = $true
        $unbuilt = Invoke-ItlComponentBuildRoute -Component $component
        $unbuilt.status | Should -Be 'failed'
        $unbuilt.error | Should -BeLike 'ITL_EXTERNAL_FILE_BUILD*'
        { Export-ItlComponentPackage -Component $component } | Should -Throw 'ITL_COMPONENT_ARTIFACTS_NOT_BUILT*'
        $script:SilentBuildFailure = $false
        $script:BrokenModule = $true
        $broken = Invoke-ItlComponentBuildRoute -Component $component
        $broken.testStatus | Should -Be 'failed'
        $broken.error | Should -BeLike "Configuration 'onec-main': ITL_EXTERNAL_FILE_NOT_OPENED*"
    }

    It 'unpacks a copy of a ready file and refuses before the first change' {
        $Root = New-ExternalFileProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        . $Platform
        $ready = Join-Path $Root 'build/готовая обработка.epf'
        Write-FixtureFile $ready 'исходный файл'
        $config = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json'))
        { Initialize-ItlExternalFile -ComponentId 'ready' -Kind report -FilePath $ready } | Should -Throw 'ITL_EXTERNAL_FILE_INPUT*'
        { Initialize-ItlExternalFile -ComponentId 'ready' -Name 'Имя' } | Should -Throw 'ITL_EXTERNAL_FILE_INPUT*'
        { Initialize-ItlExternalFile -ComponentId 'ready' -FilePath $ready -AppliesTo 'нет-такой' } | Should -Throw 'ITL_EXTENSION_TARGET*'
        Test-Path -LiteralPath (Join-Path $Root 'src') | Should -BeFalse
        [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | Should -BeExactly $config

        $created = Initialize-ItlExternalFile -ComponentId 'ready' -FilePath $ready 6> $null
        $created.componentKind | Should -Be 'onec-processor'
        $created.name | Should -Be 'ГотоваяОбработка'
        [IO.File]::ReadAllText($ready) | Should -BeExactly 'исходный файл'
        { Initialize-ItlExternalFile -ComponentId 'ready' -FilePath $ready } | Should -Throw 'ITL_EXTERNAL_FILE_EXISTS*'
        New-Item -ItemType Directory -Path (Join-Path $Root 'src/epf/interrupted') | Out-Null
        { Initialize-ItlExternalFile -ComponentId 'interrupted' -FilePath $ready } | Should -Throw 'ITL_EXTERNAL_FILE_UNDECLARED*component-set*'
    }

    It 'reports every configuration of a shared file separately' {
        $Root = New-ExternalFileProject -Settings @{} -Components @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf'; sourceMode = 'base-only' }
            [ordered]@{ componentId = 'second'; kind = 'onec-configuration'; path = 'src/вторая'; sourceMode = 'base-only' }
            [ordered]@{ componentId = 'shared'; kind = 'onec-processor'; path = 'src/epf/shared'; appliesTo = @('main', 'second') })
        Write-FixtureFile (Join-Path $Root 'src/epf/shared/Общая.xml') '<MetaDataObject><ExternalDataProcessor><Properties><Name>Общая</Name></Properties></ExternalDataProcessor></MetaDataObject>'
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        . $Platform
        $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId 'shared')
        @($evidence.steps | ForEach-Object { "$($_.step) $($_.args[0]) $($_.status)" }) | Should -Be @('build main passed', 'test main passed', 'test second failed')
        $evidence.error | Should -BeLike "Configuration 'second': ITL_EXTERNAL_FILE_BASE*"
    }

    It 'requires a configuration for a dependent component but keeps older projects opening' {
        $Root = New-ExternalFileProject -Settings @{} -Components @([ordered]@{ componentId = 'old-extension'; kind = 'onec-extension'; path = 'src/cfe/Старое' })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        @(Get-ItlProjectComponents).componentId | Should -Be @('old-extension')
        $request = Join-Path $Root 'build/запрос.json'
        Write-FixtureFile $request '{"components":[{"componentId":"old-extension","displayName":"Старое"}]}'
        $before = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json'))
        { Set-ItlProjectComponentDeclarations -Path $request } | Should -Throw 'ITL_COMPONENT_CONFIGURATION_REQUIRED*'
        [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | Should -BeExactly $before
        Write-FixtureFile $request '{"components":[{"componentId":"base","kind":"onec-configuration","path":"src/cf","sourceMode":"base-only"},{"componentId":"old-extension","appliesTo":["base"]}]}'
        (Set-ItlProjectComponentDeclarations -Path $request).written | Should -BeTrue
    }

    It 'rejects own commands of a built-in kind' {
        $Root = New-ExternalFileProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        { ConvertTo-ItlProjectComponent -Component ([pscustomobject]@{ componentId = 'x'; kind = 'onec-report'; path = 'src/erf/x'; build = @([pscustomobject]@{ command = 'make' }) }) } | Should -Throw 'ITL_EXTERNAL_FILE_COMMANDS*'
    }
}
