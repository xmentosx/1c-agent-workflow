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
}
