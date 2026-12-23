Describe 'Working base without a branch' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath

        function New-WorkplaceProject {
            param([string]$Ownership = 'direct', [string]$Kind = 'base', [switch]$NoRecord)
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl рабочая база ' + [guid]::NewGuid().ToString('N'))
            $base = Join-Path $root 'база пользователя'
            New-Item -ItemType Directory -Force -Path $base, (Join-Path $root '.agent-1c\dev-branches') | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $base '1Cv8.1CD'), [byte[]](1, 2, 3))
            [IO.File]::WriteAllText((Join-Path $root '.agent-1c\project.json'), '{"aiRules":{"tools":["kilocode"]}}')
            foreach ($arguments in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'test@example.invalid'), @('config', 'user.name', 'test'),
                @('add', '.agent-1c/project.json'), @('commit', '-q', '-m', 'start'))) { & git -C $root @arguments | Out-Null }
            if (-not $NoRecord) {
                $record = [ordered]@{
                    workplaceKind = 'base'; infoBaseOwnership = $Ownership; devBranchName = 'base-workplace'; safeDevBranchName = 'base-workplace'
                    devBranch = 'master'; devBranchKind = $Kind; infoBaseKind = 'file'; devBranchInfoBasePath = $base
                    createdWithWorktree = $false; initializationStatus = 'ready'; createdFromCommit = (& git -C $root rev-parse HEAD)
                }
                [IO.File]::WriteAllText((Join-Path $root '.agent-1c\dev-branches\base-workplace.json'), ($record | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            }
            return $root
        }
    }

    AfterEach {
        if ($Root -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
        $Root = $null
    }

    It 'gives ROCTUP, Vanessa and readiness the same base without a branch' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        function Ensure-DevBranchEnterpriseNormalized { throw 'no Enterprise start is needed' }
        $expected = Join-Path $Root 'база пользователя'
        (Read-CurrentDevBranchStateForRoctupMcp -Operation 'start-roctup-mcp').devBranchInfoBasePath | Should -Be $expected
        (Read-CurrentDevBranchStateForVanessaMcp -Operation 'start-vanessa-profile').devBranchInfoBasePath | Should -Be $expected
        $state = Read-DevBranchState -Name ''
        $state.devBranchInfoBasePath | Should -Be $expected
        (Assert-DevBranchApplicationReady -State $state -Operation 'test').devBranchInfoBasePath | Should -Be $expected
        # Lifecycle code re-reads the record by its name.
        (Read-DevBranchState -Name $state.devBranchName).devBranchInfoBasePath | Should -Be $expected
    }

    It 'keeps the former refusal in a main folder that has no working base' {
        $Root = New-WorkplaceProject -NoRecord
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        { Read-CurrentDevBranchStateForRoctupMcp -Operation 'start-roctup-mcp' } | Should -Throw '*must be run from an active itldev/* development branch worktree*'
        { Read-DevBranchState -Name '' } | Should -Throw 'Run this from a development branch*'
    }

    It 'lets the branch win over the working base of the same folder' {
        $Root = New-WorkplaceProject
        & git -C $Root switch -q -c itldev/task1
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        { Read-CurrentDevBranchStateForRoctupMcp -Operation 'start-roctup-mcp' } | Should -Throw "*state not found for 'task1'*"
    }

    It 'refuses branch operations before any change and names the continuation' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $state = Read-DevBranchState -Name ''
        foreach ($operation in @('refresh-dev-branch', 'reset-dev-branch', 'sync-dev-branches', 'close-dev-branch', 'fork-dev-branch',
            'lock-config-repository-objects', 'repository-transfer', 'an operation added later')) {
            { Assert-DevelopmentBranchWorktreeContext -State $state -Operation $operation } |
                Should -Throw "ITL_BASE_WORKPLACE_BRANCH_REQUIRED: '$operation'*new-dev-branch -DevBranchName*" -Because $operation
        }
    }

    It 'opens the check, result and review operations' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $state = Read-DevBranchState -Name ''
        foreach ($operation in @('check-dev-branch', 'export-dev-branch-result', 'init-dev-branch-extension')) {
            { Assert-DevelopmentBranchWorktreeContext -State $state -Operation $operation } | Should -Not -Throw
        }
        { Assert-DevelopmentBranchWorktreeContext -State $null -Operation 'get-review-scope' } | Should -Not -Throw
    }

    It 'compares work without a branch with the commit that connected the base' {
        $Root = New-WorkplaceProject
        $start = & git -C $Root rev-parse HEAD
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'tests\features') | Out-Null
        [IO.File]::WriteAllText((Join-Path $Root 'tests\features\ошибка.feature'), 'Функционал: ошибка')
        & git -C $Root add tests
        & git -C $Root commit -q -m 'test'
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        # Master itself already holds the commit, so a merge base would hide it.
        @(Get-VanessaChangedFeatureFiles).Count | Should -Be 1
        (Get-ItlComponentChangeBase).commit | Should -Be $start
        (Get-DevBranchResultTransferBaseline -State (Read-ItlBaseWorkplace)).commit | Should -Be $start
        (Get-VerificationAcceptedMasterInput -CurrentTree (& git -C $Root rev-parse 'HEAD^{tree}')).acceptedCommit | Should -Be $start
        # The sources dumped for the first branch are no work of the main folder.
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'src\cf') | Out-Null
        [IO.File]::WriteAllText((Join-Path $Root 'src\cf\Configuration.xml'), '<MetaDataObject/>')
        & git -C $Root add src
        & git -C $Root commit -q -m 'dump'
        Get-VerificationFingerprintScopePaths | Should -Not -Contain 'src/cf'
        & git -C $Root rm -q -r tests
        & git -C $Root commit -q -m 'no test'
        @((Get-ItlComponentSelection).entries | Where-Object { $_.selected }).Count | Should -Be 0
        & git -C $Root switch -q -c itldev/task1
        Get-ItlBaseWorkplaceBaseline | Should -Be ''
        Get-VerificationFingerprintScopePaths | Should -Contain 'src/cf'
    }

    It 'checks a base without sources and explains that queries leave no result' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        function Sync-DevBranchContextToDotEnv { }
        function Ensure-DevBranchEventLogBaseline { param($State) return $State }
        function Ensure-DevBranchEventLogPendingCursor { }
        function Load-ConfigFromFiles { throw 'nothing may be loaded' }
        (Update-DevBranchBase -PassThruPlatformPreparation 6> $null).status | Should -Be 'not-required-no-load'
        { Export-DevBranchResult } | Should -Throw 'ITL_BASE_WORKPLACE_NO_RESULT*init-external-file*new-dev-branch*'
    }

    It 'switches to development with the first branch and protects a read-only configuration' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Set-ItlConfigurationSourceMode -Mode 'base-only'
        & git -C $Root commit -q -am 'base-only'
        { Assert-ItlStorageComponentRoute } | Should -Throw 'ITL_CONFIGURATION_READ_ONLY*new-dev-branch*'
        Start-ItlConfigurationDevelopment *> $null
        Get-ItlConfigurationSourceMode | Should -Be 'edit'
        & git -C $Root status --porcelain -- .agent-1c/project.json | Should -BeNullOrEmpty
        { Assert-ItlConfigurationWritable -Operation 'test' } | Should -Not -Throw

        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'build') | Out-Null
        $request = Join-Path $Root 'build\режим.json'
        $set = { param($Mode) [IO.File]::WriteAllText($request, "{`"components`":[{`"componentId`":`"onec-main`",`"sourceMode`":$Mode}]}"); Set-ItlProjectComponentDeclarations -Path $request | Out-Null }
        New-Item -ItemType Directory -Force -Path (Join-Path $Root 'src\cf') | Out-Null
        [IO.File]::WriteAllText((Join-Path $Root 'src\cf\Configuration.xml'), '<MetaDataObject/>')
        & $set '"reference"'
        { Assert-ItlStorageComponentRoute } | Should -Throw 'ITL_CONFIGURATION_READ_ONLY*component-set*'
        { & $set '"base-only"' } | Should -Throw 'ITL_CONFIGURATION_SOURCE_MODE*'
        # The continuation named by the refusal.
        & $set 'null'
        { Assert-ItlConfigurationWritable -Operation 'test' } | Should -Not -Throw
    }

    It 'never starts Designer to replace the configuration or data of the user base' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $script:PlatformReached = $false
        function Get-PlatformPath { $script:PlatformReached = $true; throw 'platform must not be reached' }
        # Another spelling of the same folder is still the same base.
        $path = (Join-Path $Root 'БАЗА пользователя') + '\'
        foreach ($arguments in @(@('/RestoreIB', 'C:\копия.dt'), @('/LoadConfigFromFiles', 'src\cf', '/UpdateDBCfg'), @('/LoadCfg', 'x.cf'),
            @('/UpdateDBCfg', '-Dynamic-'), @('/RollbackCfg', '-force'), @('/ConfigurationRepositoryUnbindCfg', '-force'))) {
            { Invoke-Designer -InfoBasePath $path -InfoBaseKind file -DesignerArgs $arguments } | Should -Throw 'ITL_BASE_WORKPLACE_PROTECTED*' -Because $arguments[0]
        }
        $script:PlatformReached | Should -BeFalse
    }

    It 'still allows an extension, a query of the base and every operation on a copy' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $base = Join-Path $Root 'база пользователя'
        foreach ($arguments in @(@('/LoadConfigFromFiles', 'src\cfe\A', '-Extension', 'A', '/UpdateDBCfg'), @('/DumpDBCfgList', '-AllExtensions'))) {
            { Assert-ItlDirectBaseDesignerOperation -InfoBaseKind file -InfoBasePath $base -DesignerArgs $arguments } | Should -Not -Throw
        }
        { Assert-ItlDirectBaseDesignerOperation -InfoBaseKind file -InfoBasePath (Join-Path $Root 'копия ветки') -DesignerArgs @('/RestoreIB', 'x.dt') } | Should -Not -Throw
        Update-DevBranchState -State (Read-DevBranchState -Name '') -Updates @{ infoBaseOwnership = 'copy' }
        { Assert-ItlDirectBaseDesignerOperation -InfoBaseKind file -InfoBasePath $base -DesignerArgs @('/ConfigurationRepositoryUnbindCfg', '-force') } | Should -Not -Throw
    }

    It 'is not listed or refreshed as a development branch and reserves its name' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        @(Get-WorkflowActiveDevBranchStates) | Should -HaveCount 0
        (List-DevBranches 6>&1 | Out-String) | Should -Match 'No active development branches'
        $targets = Get-ActiveReadyDevBranchTargets
        ($targets | ConvertTo-Json -Depth 5) | Should -Not -Match 'base-workplace'
        { Assert-ItlBaseWorkplaceNameAvailable -SafeName (ConvertTo-SafeName 'Base-Workplace') } | Should -Throw 'ITL_BASE_WORKPLACE_NAME_RESERVED*'
        (Write-ItlBaseWorkplaceStatusLines 6>&1 | Out-String) | Should -Match 'cannot be undone'
    }

    It 'protects the own base from a branch folder, a storage transfer and a web publication' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $base = [string](Read-DevBranchState -Name '').devBranchInfoBasePath
        [Environment]::SetEnvironmentVariable('INFOBASE_KIND', 'file')
        [Environment]::SetEnvironmentVariable('SOURCE_INFOBASE_PATH', $base)
        { Publish-DevBranch } | Should -Throw 'ITL_BASE_WORKPLACE_BRANCH_REQUIRED*'
        function Get-MainWorktreePath { return $Root }
        $script:ProjectRoot = Join-Path $TestDrive 'папка ветки'
        New-Item -ItemType Directory -Force -Path $script:ProjectRoot | Out-Null
        { Assert-ItlDirectBaseDesignerOperation -InfoBaseKind file -InfoBasePath $base -DesignerArgs @('/UpdateDBCfg') } | Should -Throw 'ITL_BASE_WORKPLACE_PROTECTED*'
        { Assert-ItlSourceBaseTransferAllowed } | Should -Throw 'ITL_BASE_WORKPLACE_PROTECTED*SOURCE_INFOBASE_PATH*'
        [Environment]::SetEnvironmentVariable('SOURCE_INFOBASE_PATH', (Join-Path $Root 'отдельная база'))
        { Assert-ItlSourceBaseTransferAllowed } | Should -Not -Throw
        foreach ($name in @('INFOBASE_KIND', 'SOURCE_INFOBASE_PATH')) { [Environment]::SetEnvironmentVariable($name, $null) }
    }

    It 'repeats an unfinished dump of the first branch only in a project with a working base' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        $script:Synced = 0
        function Sync-Master { param([switch]$NoDelegate, [string]$SeedPolicy) if ($SeedPolicy -cne 'Rebuild') { throw $SeedPolicy }; $script:Synced++ }
        function Test-BranchSeedArtifactReady { param($Manifest) return [string]$Manifest.status -ceq 'ready' }
        Resume-ItlConfigurationDevelopment -SeedManifest ([pscustomobject]@{ status = 'failed' }) 6> $null | Should -BeTrue
        Resume-ItlConfigurationDevelopment -SeedManifest ([pscustomobject]@{ status = 'ready' }) | Should -BeFalse
        function Read-ItlBaseWorkplace { return $null }
        Resume-ItlConfigurationDevelopment -SeedManifest ([pscustomobject]@{ status = 'failed' }) | Should -BeFalse
        $script:Synced | Should -Be 1
    }

    It 'creates an extension without a full base copy and removes only it after a failure' -ForEach @(@{ Fail = $false }, @{ Fail = $true }) {
        $Root = New-WorkplaceProject
        $tools = Join-Path $Root 'инструменты'
        New-Item -ItemType Directory -Force -Path $tools | Out-Null
        foreach ($name in @('cfe-init.ps1', 'cfe-validate.ps1')) { [IO.File]::WriteAllText((Join-Path $tools $name), '# fixture') }
        . $HelperPath -ProjectRoot $Root -Action help -ExtensionInitMode Empty -ExtensionName 'НовоеРасширение' *> $null
        $script:ExtensionLifecycleToolRootOverride = $tools
        $script:Calls = [Collections.Generic.List[string]]::new()
        $script:ToolArguments = [Collections.Generic.List[string]]::new()
        function Test-DevBranchExtensionExists { return $false }
        function Get-RoctupMcpRuntimeInfo { return [pscustomobject]@{ processAlive = $false } }
        function Get-VanessaMcpRuntimeInfo { return [pscustomobject]@{ processAlive = $false } }
        function Stop-DevBranchRuntimeBeforeInfobaseMutation {}
        function Restore-ExtensionInitMcpRuntime {}
        function Sync-DevBranchContextToDotEnv {}
        function Get-PlatformPath { return 'fixture-1cv8.exe' }
        function Get-ConfigSourceFingerprint { return [pscustomobject]@{ fingerprint = 'source'; treeObjectId = 'tree' } }
        function Invoke-ExtensionLifecycleTool { param([string]$ScriptPath, [string[]]$Arguments) $script:ToolArguments.Add($Arguments -join '|') }
        function Invoke-ConfigLoadDesignerAttempt {
            param($CheckProfile, $InfoBasePath, $InfoBaseKind, $ExtensionName, $SourceFingerprint, $EnclosingSnapshot, $ExtensionPresence, $DesignerArgs)
            if ($null -ne $EnclosingSnapshot -or $ExtensionPresence -cne 'absent') { throw 'a working base has no snapshot' }
            $script:Calls.Add('load'); return [pscustomobject]@{ sourceFingerprint = 'source' }
        }
        function Invoke-Designer {
            param([string]$InfoBasePath, [string]$InfoBaseKind, [string]$User, [string]$Password, [object]$NativeEffectContract, [string[]]$DesignerArgs)
            $script:Calls.Add($DesignerArgs[0] + $(if ($DesignerArgs -contains '-Extension') { ' -Extension' }))
            $result = [Array]::IndexOf($DesignerArgs, '/DumpResult')
            if ($result -ge 0) { [IO.File]::WriteAllText($DesignerArgs[$result + 1], '0') }
            if ($DesignerArgs[0] -ne '/DumpConfigToFiles') { return }
            if ($DesignerArgs -contains '-Extension' -and $Fail) { throw 'сбой выгрузки' }
            $content = '<MetaDataObject xmlns="http://v8.1c.ru/8.3/MDClasses"><Configuration><Properties><Name>НовоеРасширение</Name><DefaultLanguage>Language.Русский</DefaultLanguage></Properties></Configuration></MetaDataObject>'
            [IO.File]::WriteAllText((Join-Path $DesignerArgs[1] 'Configuration.xml'), $content, [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $DesignerArgs[1] 'ConfigDumpInfo.xml'), '<ConfigDumpInfo />')
        }

        $failure = ''
        try { Init-DevBranchExtension *> $null } catch { $failure = $_.Exception.Message }
        $state = Read-DevBranchState -Name ''
        $script:Calls | Should -Not -Contain '/DumpIB'
        $script:Calls | Should -Not -Contain '/RestoreIB'
        $script:ToolArguments[0] | Should -Match ([regex]::Escape('.agent-1c\extension-init\'))
        if ($Fail) {
            $failure | Should -Match "the working base has no extension 'НовоеРасширение'.*сбой выгрузки"
            $script:Calls | Should -Contain '/DeleteCfg -Extension'
            $state.devBranchKind | Should -Be 'base'
            Test-Path -LiteralPath (Join-Path $Root 'src\cfe\НовоеРасширение') | Should -BeFalse
        } else {
            $failure | Should -BeNullOrEmpty
            $script:Calls | Should -Not -Contain '/DeleteCfg -Extension'
            $state.devBranchKind | Should -Be 'extension'
            $state.extensionExportPath | Should -Be 'src/cfe/НовоеРасширение'
        }
    }

    It 'takes over an extension that is already in the working base' {
        $Root = New-WorkplaceProject
        . $HelperPath -ProjectRoot $Root -Action help -ExtensionInitMode Empty -ExtensionName 'ГотовоеРасширение' *> $null
        function Test-DevBranchExtensionExists { return $true }
        function Sync-DevBranchContextToDotEnv {}
        { Init-DevBranchExtension 6> $null } | Should -Throw 'EXTENSION_ALREADY_IN_WORKING_BASE*set-dev-branch-extension*dump-dev-branch-extension*'
        Set-DevBranchExtension 6> $null
        $state = Read-DevBranchState -Name ''
        $state.devBranchKind | Should -Be 'extension'
        $state.extensionName | Should -Be 'ГотовоеРасширение'

        $tools = Join-Path $Root 'инструменты'
        New-Item -ItemType Directory -Force -Path $tools | Out-Null
        foreach ($name in @('cfe-init.ps1', 'cfe-validate.ps1')) { [IO.File]::WriteAllText((Join-Path $tools $name), "'validator text'") }
        $script:ExtensionLifecycleToolRootOverride = $tools
        function Invoke-Designer {
            param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs)
            $content = '<MetaDataObject xmlns="http://v8.1c.ru/8.3/MDClasses"><Configuration><Properties><Name>ГотовоеРасширение</Name></Properties></Configuration></MetaDataObject>'
            [IO.File]::WriteAllText((Join-Path $DesignerArgs[1] 'Configuration.xml'), $content, [Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText((Join-Path $DesignerArgs[1] 'ConfigDumpInfo.xml'), '<ConfigDumpInfo />')
        }
        Dump-DevBranchExtension 6> $null
        (Read-DevBranchState -Name '').extensionRecoveryStatus | Should -Be 'passed'
        Test-Path -LiteralPath (Join-Path $Root 'src\cfe\ГотовоеРасширение\Configuration.xml') | Should -BeTrue
    }

    Context 'project creation' {
        BeforeAll {
            function Initialize-CreationMocks {
                # Native 1C and client configuration are replaced; records, copies and settings are real.
                $script:Native = [Collections.Generic.List[string]]::new()
                $script:Normalized = 0
                $script:FailNormalization = $false
                function Invoke-Designer { param($InfoBasePath, $InfoBaseKind, $DesignerArgs) $script:Native.Add("$($DesignerArgs[0]) $InfoBasePath") }
                function Register-DevBranchInLauncher { return [pscustomobject]@{ registered = $true; name = 'копия'; folder = '/'; id = 'id'; listPath = 'list' } }
                function Invoke-DevBranchDefaultMcpSetup { param($State) return $State }
                function Stop-DevBranchRuntimeBeforeInfobaseMutation {}
                function Get-SourceEventLogSeedBaseline { return [ordered]@{ signatures = @(); errorCount = 0; reader = 'test'; durationMs = 0; cache = @{ path = ''; sourceKey = ''; segmentCount = 0 } } }
                function Ensure-DevBranchEventLogPendingCursor {}
                function Sync-KiloItlCommandSurface {}
                function Ensure-DevBranchEnterpriseNormalized {
                    param($State, $Reason)
                    if ($script:FailNormalization) { throw 'сбой запуска' }
                    $script:Normalized++
                    Update-DevBranchState -State $State -Updates @{ enterpriseNormalizationStatus = 'passed'; enterpriseNormalizationProofVersion = 1 }
                }
            }
            function Set-WorkBase([string]$Mode, [string]$Path = '') {
                [IO.File]::WriteAllText((Join-Path $Root '.dev.env'), "INFOBASE_KIND=file`nSOURCE_INFOBASE_PATH=$(Join-Path $Root 'база пользователя')`nWORK_BASE=$Mode`nWORK_BASE_PATH=$Path`n")
                [IO.File]::WriteAllText((Join-Path $Root '.agent-1c\project.json'), '{"aiRules":{"tools":["kilocode"]},"catalogMode":"local","sourceMode":"base-only"}')
            }
        }

        AfterEach { foreach ($name in @('WORK_BASE', 'WORK_BASE_PATH', 'INFOBASE_KIND', 'SOURCE_INFOBASE_PATH', 'INFOBASE_PATH')) { [Environment]::SetEnvironmentVariable($name, $null) } }

        It 'works in the base itself without a copy, a seed or a 1C start' {
            $Root = New-WorkplaceProject -NoRecord
            Set-WorkBase direct
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            . Initialize-CreationMocks
            $record = Initialize-ItlBaseWorkplace 6> $null
            $record.devBranchInfoBasePath | Should -Be (Join-Path $Root 'база пользователя')
            $record.infoBaseOwnership | Should -Be 'direct'
            $record.initializationStatus | Should -Be 'ready'
            $record.unsafeActionProtectionResolution | Should -Be 'skip'
            $record.createdFromCommit | Should -Be (& git -C $Root rev-parse HEAD)
            $script:Native | Should -HaveCount 0
            $script:Normalized | Should -Be 0
            @(Get-ChildItem -LiteralPath $Root -Recurse -Force -Filter '1Cv8.1CD') | Should -HaveCount 1
            [IO.File]::ReadAllText((Join-Path $Root '.dev.env')) | Should -Match 'INFOBASE_PATH=.*база пользователя'
            # Returning to the main folder restores this base, not an empty context.
            Clear-DevBranchContext 6> $null
            Get-EnvValue -Name 'INFOBASE_PATH' | Should -Be (Join-Path $Root 'база пользователя')
        }

        It 'makes exactly one copy, disconnects it from storage and resumes without copying again' {
            $Root = New-WorkplaceProject -NoRecord
            Set-WorkBase copy
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            . Initialize-CreationMocks
            $copy = Join-Path $Root '.agent-1c\infobases\dev-branches\base-workplace'
            $script:FailNormalization = $true
            { Initialize-ItlBaseWorkplace 6> $null } | Should -Throw 'сбой запуска'
            [IO.File]::WriteAllBytes((Join-Path $copy '1Cv8.1CD'), [byte[]](9, 9))
            $script:FailNormalization = $false
            $record = Initialize-ItlBaseWorkplace 6> $null
            $record.initializationStatus | Should -Be 'ready'
            $record.infoBaseOwnership | Should -Be 'copy'
            [IO.File]::ReadAllBytes((Join-Path $copy '1Cv8.1CD')) | Should -Be ([byte[]](9, 9)) -Because 'the finished copy is continued, not taken again'
            @($script:Native) | Should -Be @("/ConfigurationRepositoryUnbindCfg $copy")
            @(Get-ChildItem -LiteralPath $Root -Recurse -Force -Filter '1Cv8.1CD') | Should -HaveCount 2
            Initialize-ItlBaseWorkplace 6> $null | Out-Null
            $script:Normalized | Should -Be 1
            # sync-master takes the copy again and forgets what was loaded into the old one.
            Update-DevBranchState -State (Read-ItlBaseWorkplace) -Updates @{ lastExtensionDesignerFingerprint = 'old'; lastVerificationStatus = 'passed'; toolingInfoBaseGeneration = 'old' }
            Sync-ItlBaseWorkplace 6> $null
            [IO.File]::ReadAllBytes((Join-Path $copy '1Cv8.1CD')) | Should -Be ([byte[]](1, 2, 3))
            (Read-ItlBaseWorkplace).lastExtensionDesignerFingerprint | Should -BeNullOrEmpty
            (Read-ItlBaseWorkplace).lastVerificationStatus | Should -Be 'stale'
            (Read-ItlBaseWorkplace).toolingInfoBaseGeneration | Should -Not -BeIn @('', 'old')
        }

        It 'stops before the long setup and names the continuation' {
            $Root = New-WorkplaceProject -NoRecord
            $foreign = Join-Path $Root 'чужая база'
            New-Item -ItemType Directory -Path $foreign | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $foreign '1Cv8.1CD'), [byte[]](7))
            Set-WorkBase copy $foreign
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            { Assert-ItlWorkBaseReady } | Should -Throw 'ITL_WORK_BASE_COPY_OCCUPIED*WORK_BASE_PATH*'
            [IO.File]::ReadAllBytes((Join-Path $foreign '1Cv8.1CD')) | Should -Be ([byte[]](7))
            Set-WorkBase copy (Join-Path $Root 'БАЗА пользователя')
            Import-DotEnv -Path (Join-Path $Root '.dev.env') -Overwrite
            { Assert-ItlWorkBaseReady } | Should -Throw 'ITL_WORK_BASE_COPY_IS_SOURCE*WORK_BASE=direct*'
            Set-WorkBase ''
            Import-DotEnv -Path (Join-Path $Root '.dev.env') -Overwrite
            { Assert-ItlWorkBaseReady } | Should -Throw 'ITL_WORK_BASE_REQUIRED*'
            [Environment]::SetEnvironmentVariable('INFOBASE_KIND', 'server')
            [Environment]::SetEnvironmentVariable('SOURCE_INFOBASE_PATH', 'Srvr="s";Ref="b";')
            [Environment]::SetEnvironmentVariable('WORK_BASE', 'copy')
            [Environment]::SetEnvironmentVariable('WORK_BASE_PATH', 'Srvr="s:1541";Ref="b";')
            { Assert-ItlWorkBaseReady } | Should -Throw 'ITL_WORK_BASE_COPY_SERVER*WORK_BASE=direct*'
            [Environment]::SetEnvironmentVariable('WORK_BASE', 'direct')
            { Assert-ItlWorkBaseReady } | Should -Not -Throw
        }

        It 'never copies over the base that was the working base itself' {
            $Root = New-WorkplaceProject
            $own = Join-Path $Root 'база пользователя'
            $other = Join-Path $Root 'другая база'
            New-Item -ItemType Directory -Path $other | Out-Null
            [IO.File]::WriteAllBytes((Join-Path $own '1Cv8.1CD'), [byte[]](7))
            [IO.File]::WriteAllBytes((Join-Path $other '1Cv8.1CD'), [byte[]](8))
            Set-WorkBase copy $own
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            [Environment]::SetEnvironmentVariable('SOURCE_INFOBASE_PATH', $other)
            { Sync-ItlBaseWorkplace } | Should -Throw 'ITL_WORK_BASE_COPY_OCCUPIED*'
            [IO.File]::ReadAllBytes((Join-Path $own '1Cv8.1CD')) | Should -Be ([byte[]](7))
        }

        It 'keeps dumped sources in development when the setup is repeated' {
            $Root = New-WorkplaceProject -NoRecord
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Set-ItlConfigurationSourceMode -Mode edit
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'src\cf') | Out-Null
            [IO.File]::WriteAllText((Join-Path $Root 'src\cf\Configuration.xml'), '<x />')
            $answers = Normalize-InitAnswers ([pscustomobject]@{ agentTarget = 'kilocode'; platformPath = 'p'; catalogMode = 'local'; sourceInfoBasePath = 'b'; workBase = 'direct'; sourceInfoBaseUnsafeActionProtectionMode = 'confirmed' })
            Save-InitAnswers -Answers $answers 6> $null
            Test-ItlBaseOnlyProject | Should -BeFalse
        }

        It 'does not ask for storage and records the choice for the next run' {
            $Root = New-WorkplaceProject -NoRecord
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            $answers = Normalize-InitAnswers ([pscustomobject]@{ agentTarget = 'kilocode'; platformPath = 'p'; catalogMode = 'local'; sourceInfoBasePath = 'b'; workBase = 'Direct'; sourceInfoBaseUnsafeActionProtectionMode = 'confirmed' })
            $answers.workBase | Should -BeExactly 'direct'
            $answers.sourceUsesRepository | Should -BeFalse
            { Assert-InitAnswers -Answers $answers } | Should -Not -Throw
            Save-InitAnswers -Answers $answers 6> $null
            Test-ItlBaseOnlyProject | Should -BeTrue
            Get-ItlWorkBaseMode | Should -Be 'direct'
            { Normalize-InitAnswers ([pscustomobject]@{ catalogMode = 'local'; workBase = 'somewhere' }) } | Should -Throw 'ITL_WORK_BASE_INVALID*'
            Set-ItlConfigurationSourceMode -Mode edit
            [IO.File]::ReadAllText((Join-Path $Root '.agent-1c\project.json')) | Should -Not -Match 'sourceMode'
        }

        It 'keeps the configuration mode in its component' {
            $Root = New-WorkplaceProject -NoRecord
            $project = @{ components = @(@{ componentId = 'erp'; kind = 'onec-configuration'; path = 'src/cf' }, @{ componentId = 'ext'; kind = 'onec-extension'; path = 'src/cfe/A'; appliesTo = @('erp') }) }
            [IO.File]::WriteAllText((Join-Path $Root '.agent-1c\project.json'), ($project | ConvertTo-Json -Depth 6))
            . $HelperPath -ProjectRoot $Root -Action help *> $null
            Get-ItlConfigurationSourceMode | Should -Be 'edit'
            Set-ItlConfigurationSourceMode -Mode base-only
            (Resolve-ItlProjectComponent -ComponentId erp).sourceMode | Should -Be 'base-only'
            (Resolve-ItlProjectComponent -ComponentId ext).sourceMode | Should -BeNullOrEmpty
            { ConvertTo-ItlProjectComponent ([pscustomobject]@{ componentId = 'w'; kind = 'web'; path = 'w'; sourceMode = 'reference' }) } | Should -Throw 'ITL_CONFIGURATION_SOURCE_MODE*'
            { ConvertTo-ItlProjectComponent ([pscustomobject]@{ componentId = 'c'; kind = 'onec-configuration'; path = 'c'; sourceMode = 'readonly' }) } | Should -Throw 'ITL_CONFIGURATION_SOURCE_MODE*'
        }
    }
}
