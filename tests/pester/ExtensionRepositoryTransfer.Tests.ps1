BeforeAll {
    $script:ExtensionHelper = Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    $script:ExtensionName = 'Проверки'
    $script:TaskObject = 'ОбщийМодуль.Задача'
    $script:Secret = 'секрет-хранилища'

    function Invoke-FixtureGit {
        param([string]$Root, [string[]]$Arguments)
        $output = & git -C $Root @Arguments 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $output" }
        return $output
    }

    function Write-FixtureFiles {
        param([string]$Root, [Collections.IDictionary]$Files)
        foreach ($name in $Files.Keys) {
            $path = Join-Path $Root $name
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
            [IO.File]::WriteAllText($path, $Files[$name], [Text.UTF8Encoding]::new($false))
        }
    }

    function New-ExtensionSources {
        param([string[]]$Modules = @('Задача', 'Соседний'), [string]$Value = 'исходно')
        $files = [ordered]@{ 'ConfigDumpInfo.xml' = '<ConfigDumpInfo/>' }
        $files['Configuration.xml'] = '<MetaDataObject xmlns="http://v8.1c.ru/8.3/MDClasses"><Configuration uuid="11111111-1111-1111-1111-111111111111"><Properties><Name>Проверки</Name></Properties><ChildObjects>' +
            (@($Modules | ForEach-Object { "<CommonModule>$_</CommonModule>" }) -join '') + '</ChildObjects></Configuration></MetaDataObject>'
        foreach ($module in $Modules) {
            $files["CommonModules/$module.xml"] = "<MetaDataObject xmlns=`"http://v8.1c.ru/8.3/MDClasses`"><CommonModule uuid=`"$([guid]::NewGuid())`"><Properties><Name>$module</Name></Properties></CommonModule></MetaDataObject>"
            $files["CommonModules/$module/Ext/Module.bsl"] = "// $Value $module"
        }
        return $files
    }

    # A project with the main configuration from Git, a second configuration and an
    # extension with its own repository. The branch develops only the extension.
    function New-ExtensionProject {
        param([hashtable]$Extension = @{}, [hashtable]$Settings = @{}, [switch]$WithoutComponents, [switch]$WithContour)
        $home1C = Join-Path $TestDrive ('п ' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $home1C 'основная'; $task = Join-Path $home1C 'ветка'
        $sources = New-ExtensionSources
        $declared = [ordered]@{ componentId = 'checks'; kind = 'onec-extension'; sourceProvider = 'onec-storage'; path = "src/cfe/$script:ExtensionName"; repositoryPath = 'C:\Хранилище проверок'; appliesTo = @('main', 'second') }
        foreach ($key in $Extension.Keys) { if ($null -eq $Extension[$key]) { $declared.Remove($key) } else { $declared[$key] = $Extension[$key] } }
        $config = [ordered]@{ schemaVersion = 1; sourceUsesRepository = $false; sourceInfoBasePath = 'C:\Базы\Основная' }
        if (-not $WithoutComponents) {
            $config.components = @(
                [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' },
                [ordered]@{ componentId = 'second'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/configs/b'; sourceInfoBasePath = 'C:\Базы\Вторая' }, $declared)
        }
        if ($WithContour) {
            $config.auxiliaryContours = @{ 'check-b' = @{ baseMode = 'managed-file'; configurationPath = 'src/configs/b'; extensions = @(@{ name = $script:ExtensionName; path = "src/cfe/$script:ExtensionName" }) } }
            Write-FixtureFiles -Root $main -Files @{ 'src/configs/b/Configuration.xml' = '<Configuration/>' }
        }
        Write-FixtureFiles -Root $main -Files ([ordered]@{
            '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 10)
            '.gitignore' = ".dev.env`n.agent-1c/*`n!.agent-1c/project.json`nlogs/`n.tx/`n"
            '.gitattributes' = "src/** -text`n"
            'src/cf/Configuration.xml' = '<Configuration/>'
        })
        Write-FixtureFiles -Root (Join-Path $main "src/cfe/$script:ExtensionName") -Files $sources
        $values = @{ COMPONENT_CHECKS_REPOSITORY_USER = 'Разработчик'; COMPONENT_CHECKS_REPOSITORY_PASSWORD = $script:Secret; COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_USER = 'Вторая'; COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_PASSWORD = $script:Secret; INFOBASE_KIND = 'file' }
        foreach ($key in $Settings.Keys) { $values[$key] = $Settings[$key] }
        [IO.File]::WriteAllLines((Join-Path $main '.dev.env'), [string[]]@($values.Keys | ForEach-Object { "$_=$($values[$_])" }), [Text.UTF8Encoding]::new($false))
        Invoke-FixtureGit $main @('init', '--quiet', '-b', 'master') | Out-Null
        foreach ($pair in @(@('user.email', 'test@example.com'), @('user.name', 'Fixture'), @('core.autocrlf', 'false'))) { Invoke-FixtureGit $main @('config', $pair[0], $pair[1]) | Out-Null }
        Invoke-FixtureGit $main @('add', '--all') | Out-Null
        Invoke-FixtureGit $main @('commit', '--quiet', '-m', 'fixture') | Out-Null
        Invoke-FixtureGit $main @('worktree', 'add', '--quiet', '-b', 'itldev/task', $task) | Out-Null
        $state = [ordered]@{ devBranchName = 'task'; safeDevBranchName = 'task'; devBranch = 'itldev/task'; devBranchKind = 'extension'; extensionName = $script:ExtensionName; safeExtensionName = $script:ExtensionName
            initializationStatus = 'ready'; createdFromCommit = [string](Invoke-FixtureGit $main @('rev-parse', 'HEAD')); worktreePath = $task; mainWorktreePath = $main
            devBranchInfoBasePath = (Join-Path $home1C 'ИБ ветки'); infoBaseKind = 'file' }
        Write-FixtureFiles -Root $task -Files @{ '.agent-1c/dev-branches/task.json' = ($state | ConvertTo-Json -Depth 6) }
        $files = @{}; foreach ($name in $sources.Keys) { if ($name -ne 'ConfigDumpInfo.xml') { $files[$name] = $sources[$name] } }
        return @{
            main = $main; task = $task; cfe = (Join-Path $home1C 'ветка.cfe'); sourceName = "src/cfe/$script:ExtensionName"
            versions = [Collections.ArrayList]@([pscustomobject]@{ version = 1; at = [datetime]'2020-01-01'; user = 'Разработчик'; comment = ''; files = $files; added = @(); changed = @(); deleted = @() })
            bases = @{ 'Основная' = @{} + $files; 'Вторая' = @{} + $files }; launches = [Collections.Generic.List[object]]::new()
            failure = @{}; verdicts = @{}; error = ''; trace = ''; action = ''; report = ''; protected = ''; dropLoad = $false; outcome = $null; captures = @()
        }
    }

    function Get-FixtureObjectName {
        param([string]$File)
        if ($File -ceq 'Configuration.xml') { return 'Конфигурация' }
        return 'ОбщийМодуль.' + [IO.Path]::GetFileNameWithoutExtension(($File -split '/')[1])
    }

    # Replaces only the 1C platform: infobases and versions are maps of files.
    function Invoke-ExtensionStep {
        param([hashtable]$Native, [string]$Step, [hashtable]$Parameters = @{})
        & {
            . $script:ExtensionHelper -ProjectRoot $Native.task -Action help *> $null
            Set-StrictMode -Version Latest
            foreach ($key in $Parameters.Keys) { Set-Variable -Name $key -Value $Parameters[$key] }
            foreach ($stale in @(Get-ChildItem Env: | Where-Object Name -like 'COMPONENT_CHECKS_*')) { Remove-Item "Env:$($stale.Name)" }
            Set-ProjectContext -Root $Native.task
            function Set-RunStage { param([string]$Stage, [string]$Detail) }
            function Set-RunFailureContext { param([string]$Category, [string]$RequiredAction) $Native.action = $RequiredAction }
            function Write-AndSetRunUserReport { param($Lines) $Native.report = ($Lines -join "`n") }
            function Restart-Agent1cFromMainWorktreeIfNeeded { param([string]$MainWorktreePath) }
            function Test-ItlProtectedInfoBase { param([string]$InfoBaseKind, [string]$InfoBasePath) $Native.protected -and $InfoBasePath.EndsWith($Native.protected) }
            function Get-ExtensionLifecycleToolPaths { [pscustomobject]@{ init = ''; validate = '' } }
            function Invoke-ExtensionLifecycleTool { param([string]$ScriptPath, [string[]]$Arguments) }
            function Get-PlatformPath { 'designer.exe' }
            function Invoke-WithOneCSessionAdmissionContext {
                param([string]$InfoBasePath)
                New-Item -ItemType Directory -Force -Path $InfoBasePath | Out-Null
                [IO.File]::WriteAllText((Join-Path $InfoBasePath '1Cv8.1CD'), 'temporary database')
                [pscustomobject]@{ exitCode = 0 }
            }
            function Get-RepositoryTransferCheckedResult { param([object]$State, [switch]$AsIs)
                [pscustomobject]@{ cfPath = $Native.cfe; sha256 = (Get-FileHash -LiteralPath $Native.cfe).Hash.ToLowerInvariant(); manifestPath = 'manifest.json'; head = (Get-CurrentCommit); decision = 'fresh-passed'
                    verification = [pscustomobject]@{ effectiveStatus = 'passed'; reason = ''; acceptanceRemaining = @(); isFreshPassed = $true; verificationModel = 'cumulative' } }
            }
            function Get-RepositoryTransferVersions { param([int]$From, [int]$To = 0, [string]$WorkRoot)
                @($Native.versions | Where-Object { $_.version -ge $From -and (-not $To -or $_.version -le $To) })
            }
            function Get-RepositoryTransferVersionTime { param([object]$Version) $Version.at }
            function Read-FixtureCfe { param([string]$Path) $map = @{}; $json = [IO.File]::ReadAllText($Path) | ConvertFrom-Json; foreach ($p in $json.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }; $map }
            function Get-FixtureSide { param([string[]]$A, [string]$N, [hashtable]$Base)
                $kind = $A[[array]::IndexOf($A, "-${N}ConfigurationType") + 1]
                if ($kind -ceq 'File') { return (Read-FixtureCfe $A[[array]::IndexOf($A, "-${N}File") + 1]) }
                $A[[array]::IndexOf($A, "-${N}Name") + 1] | Should -BeExactly $script:ExtensionName
                if ($kind -ceq 'ExtensionConfigurationRepository') { return $Native.versions[[int]$A[[array]::IndexOf($A, "-${N}Version") + 1] - 1].files }
                $kind | Should -BeExactly 'ExtensionConfiguration'
                return $Base
            }
            function Invoke-Designer {
                param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs, [string]$User, [string]$Password, [object]$NativeEffectContract, [object]$RestorationDuty)
                $a = $DesignerArgs; $name = Split-Path -Leaf $InfoBasePath
                $script:LastLogPath = Join-Path $Native.task 'logs/native.log'
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:LastLogPath) | Out-Null
                $connected = $a[0] -ceq '/ConfigurationRepositoryF'
                $rest = if ($connected) { @($a[6..($a.Count - 1)]) } else { @($a) }
                $op = $rest[0]; $log = ''
                $Native.launches.Add([pscustomobject]@{ base = $name; op = $op; args = @($rest); path = $(if ($connected) { $a[1] }); user = $(if ($connected) { $a[3] }); password = $(if ($connected) { $a[5] }) })
                if ($op -cne '/CompareCfg') { @($rest | Where-Object { $_ -ceq '-Extension' }).Count | Should -Be 1 -Because "$op must name the extension" }
                $fault = $Native.failure["$name|$op"]
                if ($fault -and $fault.before) { $Native.failure.Remove("$name|$op"); [IO.File]::WriteAllText($script:LastLogPath, $fault.log); if ($fault.exit) { throw "native failure: $($fault.log)" }; return }
                if (-not $Native.bases.ContainsKey($name)) { $Native.bases[$name] = @{} }
                $base = $Native.bases[$name]
                $list = { param($flag) [IO.File]::ReadAllText($rest[[array]::IndexOf($rest, $flag) + 1]) }
                switch ($op) {
                    '/ConfigurationRepositoryDumpCfg' { [IO.File]::WriteAllText($rest[1], ($Native.versions[[int]$rest[3] - 1].files | ConvertTo-Json)) }
                    '/LoadCfg' { $Native.bases[$name] = Read-FixtureCfe $rest[1] }
                    '/DumpConfigToFiles' { Write-FixtureFiles -Root $rest[1] -Files $base; Write-FixtureFiles -Root $rest[1] -Files @{ 'ConfigDumpInfo.xml' = '<ConfigDumpInfo/>' } }
                    '/LoadConfigFromFiles' {
                        if (-not $Native.dropLoad) {
                            foreach ($file in @((& $list '-listFile') -split "`r?`n" | Where-Object { $_ })) { $base[$file.Trim([char]0xFEFF).Substring($rest[1].TrimEnd('\').Length + 1).Replace('\', '/')] = [IO.File]::ReadAllText($file.Trim([char]0xFEFF)) }
                        }
                    }
                    '/ConfigurationRepositoryUpdateCfg' {
                        foreach ($file in @($Native.versions[-1].files.Keys)) { if ((Get-FixtureObjectName $file) -cnotin $Native.captures) { $base[$file] = $Native.versions[-1].files[$file] } }
                    }
                    '/ConfigurationRepositoryCommit' {
                        $text = & $list '-Objects'; $previous = $Native.versions[-1].files; $next = @{} + $previous; $changed = @()
                        foreach ($file in @($base.Keys)) {
                            $object = Get-FixtureObjectName $file
                            $listed = if ($object -ceq 'Конфигурация') { $text -match '<Configuration ' } else { $text.Contains("CommonModule.$($object.Split('.')[1])`"") -or $text.Contains("$object`"") }
                            if ($listed -and [string]$next[$file] -cne [string]$base[$file]) { $next[$file] = $base[$file]; $changed += $(if ($object -ceq 'Конфигурация') { $script:ExtensionName } else { $object }) }
                        }
                        $Native.versions.Add([pscustomobject]@{ version = $Native.versions.Count + 1; at = Get-Date; user = $a[3]; comment = $rest[[array]::IndexOf($rest, '-comment') + 1]; files = $next; added = @(); changed = @($changed | Sort-Object -Unique); deleted = @() }) | Out-Null
                        $Native.captures = @()
                    }
                    '/ConfigurationRepositoryLock' { $log = "---- Начало операции с хранилищем конфигурации ----`nОбъект захвачен для редактирования: $script:ExtensionName`nОбъект захвачен для редактирования: $script:TaskObject`n---- Операция с хранилищем конфигурации завершена ----" }
                    '/CheckCanApplyConfigurationExtensions' { $log = [string]$Native.verdicts[$name]; [IO.File]::WriteAllText($rest[[array]::IndexOf($rest, '/DumpResult') + 1], '0') }
                    '/CompareCfg' {
                        $first = Get-FixtureSide $rest 'First' $base; $second = Get-FixtureSide $rest 'Second' $base
                        $names = @(@($first.Keys) + @($second.Keys) | Sort-Object -Unique | Where-Object { [string]$first[$_] -cne [string]$second[$_] } | ForEach-Object { Get-FixtureObjectName $_ } | Sort-Object -Unique)
                        $lines = @("`t***- Объект изменен", "`t-->- Объект присутствует только в хранилище", "`t<--- Объект присутствует только в файле", "`t^- Порядок объекта изменен")
                        if ($names.Count) { $lines += "`t- ***Конфигурация.$script:ExtensionName"; foreach ($n in $names) { $lines += $(if ($n -ceq 'Конфигурация') { "`t`t- Комментарий - Различаются значения" } else { "`t`t- ***$n"; "`t`t`t- Модуль - Различаются значения" }) } }
                        [IO.File]::WriteAllText($rest[[array]::IndexOf($rest, '-ReportFile') + 1], ($lines -join "`r`n"), [Text.Encoding]::Unicode)
                    }
                }
                [IO.File]::WriteAllText($script:LastLogPath, $log)
                if ($fault) { $Native.failure.Remove("$name|$op"); throw 'the answer of Designer was lost' }
            }
            $Native.error = ''; $Native.trace = ''; $Native.action = ''; $Native.report = ''
            try {
                switch ($Step) {
                    'lock' { Lock-ConfigRepositoryObjects *> $null }
                    'contour' {
                        # What a finished update-auxiliary-contour records.
                        $contour = Get-AuxiliaryContour -Name 'check-b'; $source = Get-AuxiliaryContourFingerprint -Contour $contour
                        Save-AuxiliaryContourState -Contour $contour -Updates @{ readinessStatus = 'ready'; connectionIdentityHash = (Get-AuxiliaryContourConnection -Contour $contour).identityHash; sourceFingerprint = $source.combined
                            configurationFingerprint = $source.configuration.fingerprint; enterpriseNormalizationStatus = 'passed'; enterpriseNormalizationProofVersion = 1 } | Out-Null
                    }
                    'contour-state' { $Native.outcome = Read-AuxiliaryContourState -Contour (Get-AuxiliaryContour -Name 'check-b') }
                    'target' { $Native.outcome = New-RepositoryTransferExtensionTarget -State (Read-DevBranchState -Name 'task') }
                    'delivery' { $Native.outcome = Get-ItlStorageComponentDeliveryReport -Component (Resolve-ItlProjectComponent -ComponentId 'checks') }
                    'unfinished' { $Native.outcome = @{ checks = @(Get-ItlUnfinishedStorageTransfers -ComponentId 'checks'); main = @(Get-ItlUnfinishedStorageTransfers -ComponentId 'main') } }
                    'turn' {
                        $RepositoryTransferStep = 'apply'
                        $required = Test-RepositoryTransferTurnRequired -RequestedAction 'repository-transfer'
                        $Native.outcome = @{ required = $required; key = $(if ($required) { Get-RepositoryTransferSourceKey }); block = $(if ($required) { Get-RepositoryTransferTurnBlock -RequestedAction 'repository-transfer' })
                            refresh = (Test-RepositoryTransferTurnRequired -RequestedAction 'refresh-dev-branch') }
                    }
                    default { $RepositoryTransferStep = $Step; Invoke-RepositoryTransfer *> $null }
                }
            } catch { $Native.error = $_.Exception.Message; $Native.trace = $_.ScriptStackTrace }
        }
    }

    function Save-ExtensionChange {
        param([hashtable]$Native, [string]$Value = 'задача', [hashtable]$Foreign = @{})
        $file = Join-Path $Native.task "$($Native.sourceName)/CommonModules/Задача/Ext/Module.bsl"
        [IO.File]::WriteAllText($file, "// $Value", [Text.UTF8Encoding]::new($false))
        Invoke-FixtureGit $Native.task @('add', '--all') | Out-Null
        Invoke-FixtureGit $Native.task @('commit', '--quiet', '-m', $Value) | Out-Null
        $files = @{} + $Native.versions[-1].files; $files['CommonModules/Задача/Ext/Module.bsl'] = "// $Value"
        foreach ($key in $Foreign.Keys) { $files[$key] = $Foreign[$key] }
        [IO.File]::WriteAllText($Native.cfe, ($files | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    }

    function Get-ExtensionRecord {
        param([hashtable]$Native)
        $state = [IO.File]::ReadAllText((Join-Path $Native.task '.agent-1c/dev-branches/task.json')) | ConvertFrom-Json
        if ($state.PSObject.Properties['repositoryTransfer']) { return $state.repositoryTransfer }
    }

    function Invoke-ExtensionUntilApplied {
        param([hashtable]$Native)
        Save-ExtensionChange $Native
        Invoke-ExtensionStep $Native 'prepare' @{ RepositoryTransferMode = 'review' }
        $Native.error | Should -BeNullOrEmpty -Because $Native.trace
        Invoke-ExtensionStep $Native 'approve' @{ RepositoryTransferDecidedBy = 'human'; RepositoryTransferAsIs = $true }
        $Native.error | Should -BeNullOrEmpty -Because $Native.trace
        Invoke-ExtensionStep $Native 'apply'
    }
}

Describe 'Extension repository transfer' {
    It 'moves only the task into the extension repository, its bases and its master folder' {
        $native = New-ExtensionProject
        Save-ExtensionChange $native -Foreign @{ 'CommonModules/Соседний/Ext/Module.bsl' = '// чужое' }
        Invoke-ExtensionStep $native 'lock'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.report | Should -Match 'компонент checks'
        $native.report | Should -Match 'ОбщийМодуль\.Задача'

        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $record = Get-ExtensionRecord $native
        $record.componentId | Should -Be 'checks'
        @($record.objects) | Should -Be @($script:TaskObject)
        @($record.excludedDifferences) | Should -Be @('ОбщийМодуль.Соседний')
        @($record.applicability | ForEach-Object { "$($_.componentId)=$($_.status)" }) | Should -Be @('main=passed', 'second=unchecked')
        $native.report | Should -Match 'Конфигурация second: не проверено'

        # A configuration nobody could check needs a human decision.
        Invoke-ExtensionStep $native 'approve' @{ RepositoryTransferDecidedBy = 'human' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_TARGETS_UNCHECKED: second'
        $native.action | Should -Match 'RepositoryTransferAsIs'
        Invoke-ExtensionStep $native 'approve' @{ RepositoryTransferDecidedBy = 'human'; RepositoryTransferAsIs = $true }
        Invoke-ExtensionStep $native 'apply'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.bases['Основная']['CommonModules/Задача/Ext/Module.bsl'] | Should -Be '// задача'
        $native.bases['Основная']['CommonModules/Соседний/Ext/Module.bsl'] | Should -Be '// исходно Соседний'
        Invoke-ExtensionStep $native 'smoke' @{ RepositoryTransferSmoke = 'passed' }
        Invoke-ExtensionStep $native 'commit' @{ RepositoryTransferComment = '1: Задача' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).committedVersion | Should -Be 2

        # The version already exists: a failed base is repeated alone.
        $native.failure['Вторая|/ConfigurationRepositoryUpdateCfg'] = @{ before = $true; exit = $true; log = 'база занята' }
        Invoke-ExtensionStep $native 'update-master'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'master-updated'
        (Get-ExtensionRecord $native).otherBases[0].status | Should -Be 'failed'
        $native.report | Should -Match 'не обновлена'
        @(Invoke-FixtureGit $native.main @('-c', 'core.quotepath=false', 'diff', '--name-only', 'HEAD~1', 'HEAD', '--', 'src')) | Should -Be @("$($native.sourceName)/CommonModules/Задача/Ext/Module.bsl")
        $masterHead = Invoke-FixtureGit $native.main @('rev-parse', 'HEAD')
        Invoke-ExtensionStep $native 'update-master'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).otherBases[0].status | Should -Be 'updated'
        $native.bases['Вторая']['CommonModules/Задача/Ext/Module.bsl'] | Should -Be '// задача'
        Invoke-FixtureGit $native.main @('rev-parse', 'HEAD') | Should -Be $masterHead
        Invoke-ExtensionStep $native 'complete' @{ RepositoryTransferMantis = 'skipped' }
        (Get-ExtensionRecord $native).stage | Should -Be 'completed'

        # Every repository launch used the settings of the component, and nothing kept its password.
        foreach ($launch in @($native.launches | Where-Object path)) {
            $launch.path | Should -Be 'C:\Хранилище проверок'
            $launch.user | Should -Be $(if ($launch.base -eq 'Вторая') { 'Вторая' } else { 'Разработчик' })
            $launch.password | Should -Be $script:Secret
        }
        @($native.launches | Where-Object op -eq '/ConfigurationRepositoryCommit').Count | Should -Be 1
        @($native.launches | Where-Object { $_.op -eq '/ConfigurationRepositoryUpdateCfg' -and $_.args -notcontains '-force' }).Count | Should -Be 0
        foreach ($file in @(Get-ChildItem -LiteralPath $native.task, $native.main -Recurse -File -Force | Where-Object Name -ne '.dev.env')) {
            [IO.File]::ReadAllText($file.FullName).Contains($script:Secret) | Should -BeFalse -Because $file.FullName
        }
    }

    It 'checks the candidate in the second configuration and stops an unsuitable one before approval' {
        $native = New-ExtensionProject -WithContour
        Invoke-ExtensionStep $native 'contour'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        Save-ExtensionChange $native

        # The contour still holds the previous extension: only the CFE is loaded, not the configuration.
        $native.verdicts['check-b'] = 'Не найден метод "ТолькоВА"'
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        @($native.launches | Where-Object base -eq 'check-b' | ForEach-Object op) | Should -Be @('/LoadCfg', '/CheckCanApplyConfigurationExtensions')
        $native.bases['check-b']['CommonModules/Задача/Ext/Module.bsl'] | Should -Be '// задача'
        $native.report | Should -Match 'Конфигурация main: подходит'
        @((Get-ExtensionRecord $native).applicability | ForEach-Object { "$($_.componentId)=$($_.status)" }) | Should -Be @('main=passed', 'second=failed')
        $native.report | Should -Match 'second: .*ТолькоВА'
        Invoke-ExtensionStep $native 'approve' @{ RepositoryTransferDecidedBy = 'human' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_TARGETS_UNCHECKED: second - failed'
        @($native.launches | Where-Object op -match 'LoadConfigFromFiles|RepositoryCommit').Count | Should -Be 0

        # The loaded candidate never passes for an updated contour.
        Invoke-ExtensionStep $native 'contour-state'
        $native.outcome.readinessStatus | Should -Be 'extension-candidate'
        $native.outcome.sourceFingerprint | Should -BeNullOrEmpty

        Save-ExtensionChange $native -Value 'исправлено'
        $native.verdicts.Remove('check-b')
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        @((Get-ExtensionRecord $native).applicability | ForEach-Object { "$($_.componentId)=$($_.status)" }) | Should -Be @('main=passed', 'second=passed')
        $native.bases['check-b']['CommonModules/Задача/Ext/Module.bsl'] | Should -Be '// исправлено'
        Invoke-ExtensionStep $native 'approve' @{ RepositoryTransferDecidedBy = 'human' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'approved'
    }

    It 'leaves <Case> as it is' -TestCases @(
        @{ Case = 'a current contour'; Update = $true; Configuration = $false; Verdict = 'passed'; Launches = @('/CheckCanApplyConfigurationExtensions'); Readiness = 'ready'; Detail = '^$' }
        @{ Case = 'a contour with another configuration'; Update = $false; Configuration = $true; Verdict = 'unchecked'; Launches = @(); Readiness = 'ready'; Detail = 'update-auxiliary-contour -AuxiliaryContourName check-b' }
    ) {
        param($Case, $Update, $Configuration, $Verdict, $Launches, $Readiness, $Detail)
        $native = New-ExtensionProject -WithContour
        Invoke-ExtensionStep $native 'contour'
        if ($Configuration) { Write-FixtureFiles -Root $native.task -Files @{ 'src/configs/b/Configuration.xml' = '<Configuration changed="1"/>' } }
        Save-ExtensionChange $native
        if ($Update) { Invoke-ExtensionStep $native 'contour' }
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $item = @((Get-ExtensionRecord $native).applicability | Where-Object componentId -eq 'second')[0]
        $item.status | Should -Be $Verdict
        $item.detail | Should -Match $Detail
        @($native.launches | Where-Object base -eq 'check-b' | ForEach-Object op) | Should -Be $Launches
        Invoke-ExtensionStep $native 'contour-state'
        $native.outcome.readinessStatus | Should -Be $Readiness
    }

    It 'refuses before any launch and names the setting: <Case>' -TestCases @(
        @{ Case = 'без компонентов'; Bare = $true; Code = 'REPOSITORY_TRANSFER_EXTENSION_UNSUPPORTED'; Action = 'component-page' }
        @{ Case = 'источник Git'; Extension = @{ sourceProvider = 'git' }; Code = 'ITL_COMPONENT_STORAGE_PROVIDER'; Action = '' }
        @{ Case = 'нет пользователя'; Settings = @{ COMPONENT_CHECKS_REPOSITORY_USER = '' }; Code = 'REPOSITORY_TRANSFER_NOT_CONFIGURED'; Action = 'component-page' }
        @{ Case = 'другой адрес хранилища'; Settings = @{ COMPONENT_CHECKS_REPOSITORY_PATH = 'C:\Другое' }; Code = 'ITL_COMPONENT_STORAGE_REPOSITORY_MISMATCH'; Action = '' }
        @{ Case = 'две базы, основная не указана'; Extension = @{ appliesTo = @('second', 'third') }; Code = 'REPOSITORY_TRANSFER_BASE_UNKNOWN'; Action = 'sourceInfoBasePath' }
        @{ Case = 'своя рабочая база'; Protected = 'Основная'; Code = 'ITL_BASE_WORKPLACE_PROTECTED'; Action = 'sourceInfoBasePath' }
        @{ Case = 'другой компонент'; Component = 'second'; Code = 'REPOSITORY_TRANSFER_COMPONENT_BRANCH'; Action = '' }
    ) {
        param($Case, $Bare, $Extension, $Settings, $Protected, $Component, $Code, $Action)
        $native = New-ExtensionProject -Extension $(if ($Extension) { $Extension } else { @{} }) -Settings $(if ($Settings) { $Settings } else { @{} }) -WithoutComponents:([bool]$Bare)
        if ($Code -eq 'REPOSITORY_TRANSFER_BASE_UNKNOWN') {
            foreach ($root in $native.main, $native.task) {
                $path = Join-Path $root '.agent-1c/project.json'; $config = [IO.File]::ReadAllText($path) | ConvertFrom-Json
                $config.components += [pscustomobject]@{ componentId = 'third'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/configs/c'; sourceInfoBasePath = 'C:\Базы\Третья' }
                [IO.File]::WriteAllText($path, ($config | ConvertTo-Json -Depth 10))
            }
        }
        $native.protected = [string]$Protected
        $parameters = @{ RepositoryTransferMode = 'review' }; if ($Component) { $parameters.ComponentId = $Component }
        foreach ($step in 'prepare', 'lock') {
            Invoke-ExtensionStep $native $step $parameters
            $native.error | Should -Match "^$Code" -Because $native.trace
            if ($Action) { $native.action | Should -Match $Action }
            $native.error.Contains($script:Secret) | Should -BeFalse
        }
        $native.launches.Count | Should -Be 0
    }

    It 'chooses the working base from <Case>' -TestCases @(
        @{ Case = 'компонента'; Extension = @{ sourceInfoBasePath = 'C:\Базы\Своя' }; Working = 'C:\Базы\Своя'; Others = 'main,second' }
        @{ Case = 'сервера компонента'; Extension = @{ sourceServerName = 'srv'; sourceInfoBaseName = 'ext' }; Working = 'Srvr="srv";Ref="ext";'; Others = 'main,second' }
        @{ Case = 'основной конфигурации'; Extension = @{}; Working = 'C:\Базы\Основная'; Others = 'second' }
        @{ Case = 'единственной конфигурации'; Extension = @{ appliesTo = @('second') }; Working = 'C:\Базы\Вторая'; Others = '' }
    ) {
        param($Case, $Extension, $Working, $Others)
        $native = New-ExtensionProject -Extension $Extension
        Invoke-ExtensionStep $native 'target'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.outcome.infoBasePath | Should -Be $Working
        $native.outcome.infoBaseKind | Should -Be $(if ($Working -like 'Srvr*') { 'server' } else { 'file' })
        (@($native.outcome.otherBases | ForEach-Object componentId) -join ',') | Should -Be $Others
    }

    It 'explains a wrong connection reported by Designer: <Code>' -TestCases @(
        @{ Code = 'REPOSITORY_TRANSFER_EXTENSION_MISSING'; Exit = $false; Log = 'Операция не может быть выполнена, так как расширение конфигурации с указанным именем не найдено: Проверки' }
        @{ Code = 'REPOSITORY_TRANSFER_STORAGE_MISMATCH'; Exit = $true; Log = 'Конфигурация связана с другим хранилищем.' }
        @{ Code = 'REPOSITORY_TRANSFER_USER_MISMATCH'; Exit = $true; Log = '(Пользователь существующей связи отличается от текущего.)' }
        @{ Code = 'REPOSITORY_TRANSFER_LOGIN_REJECTED'; Exit = $true; Log = 'Пользователь хранилища не идентифицирован' }
    ) {
        param($Code, $Exit, $Log)
        $native = New-ExtensionProject
        Save-ExtensionChange $native
        $native.failure['Основная|/ConfigurationRepositoryLock'] = @{ before = $true; exit = $Exit; log = $Log }
        Invoke-ExtensionStep $native 'lock'
        $native.error | Should -Match $Code -Because $native.trace
        $native.action | Should -Match 'checks'
        Invoke-ExtensionStep $native 'lock'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
    }

    It 'does not commit when the working base silently kept its previous content' {
        $native = New-ExtensionProject
        $native.dropLoad = $true
        Invoke-ExtensionUntilApplied $native
        $native.error | Should -Not -BeNullOrEmpty
        (Get-ExtensionRecord $native).stage | Should -Be 'applying'
        @($native.launches | Where-Object op -eq '/UpdateDBCfg').Count | Should -Be 0
        $native.dropLoad = $false
        Invoke-ExtensionStep $native 'apply'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'applied'
    }

    It 'finds the version of a commit whose answer was lost' {
        $native = New-ExtensionProject
        Invoke-ExtensionUntilApplied $native
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        Invoke-ExtensionStep $native 'smoke' @{ RepositoryTransferSmoke = 'passed' }
        $native.failure['Основная|/ConfigurationRepositoryCommit'] = @{ before = $false }
        Invoke-ExtensionStep $native 'commit' @{ RepositoryTransferComment = '1: Задача' }
        (Get-ExtensionRecord $native).stage | Should -Be 'committing'
        Invoke-ExtensionStep $native 'commit'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).committedVersion | Should -Be 2
        $native.versions.Count | Should -Be 2
        # Captures that the lost commit could leave are released for this extension only.
        @($native.launches | Where-Object op -eq '/ConfigurationRepositoryUnLock').Count | Should -Be 1
    }

    It 'receives a newer version into master and asks for a branch refresh' {
        $native = New-ExtensionProject
        Save-ExtensionChange $native
        $files = @{} + $native.versions[0].files; $files['CommonModules/Соседний/Ext/Module.bsl'] = '// коллега'
        $native.versions.Add([pscustomobject]@{ version = 2; at = (Get-Date).AddDays(1); user = 'Коллега'; comment = ''; files = $files; added = @(); changed = @('ОбщийМодуль.Соседний'); deleted = @() }) | Out-Null
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_BRANCH_BEHIND_REPOSITORY' -Because $native.trace
        $native.action | Should -Match '/itl-refresh'
        [IO.File]::ReadAllText((Join-Path $native.main "$($native.sourceName)/CommonModules/Соседний/Ext/Module.bsl")) | Should -Be '// коллега'
        Get-ExtensionRecord $native | Should -BeNullOrEmpty
    }

    It 'never uses the user of the working base in another base' {
        # 1C moves the binding to the last infobase of a repository user.
        $native = New-ExtensionProject -Settings @{ COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_USER = '' }
        Invoke-ExtensionUntilApplied $native
        $native.report | Should -Match 'COMPONENT_CHECKS_FOR_SECOND_REPOSITORY_USER'
        Invoke-ExtensionStep $native 'smoke' @{ RepositoryTransferSmoke = 'passed' }
        Invoke-ExtensionStep $native 'commit' @{ RepositoryTransferComment = '1: Задача' }
        Invoke-ExtensionStep $native 'update-master'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).otherBases[0].status | Should -Be 'failed'
        @($native.launches | Where-Object base -eq 'Вторая').Count | Should -Be 0
        Invoke-ExtensionStep $native 'complete' @{ RepositoryTransferMantis = 'skipped' }
        (Get-ExtensionRecord $native).stage | Should -Be 'completed'
    }

    It 'returns only the extension after a failed smoke and keeps an approval that still holds' {
        $native = New-ExtensionProject
        Invoke-ExtensionUntilApplied $native
        Invoke-ExtensionStep $native 'smoke' @{ RepositoryTransferSmoke = 'failed' }
        $native.report | Should -Match 'release'
        $approvedAt = (Get-ExtensionRecord $native).approvedAt
        $native.launches.Clear()

        # Designer reports success for a load that changed nothing.
        $native.dropLoad = $true
        Invoke-ExtensionStep $native 'release'
        $native.error | Should -Match '^REPOSITORY_TRANSFER_RELEASE_INCOMPLETE' -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'releasing'
        $native.dropLoad = $false
        Invoke-ExtensionStep $native 'release' @{ RepositoryTransferComment = 'сценарий упал' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'deferred'
        $native.bases['Основная']['CommonModules/Задача/Ext/Module.bsl'] | Should -Be '// исходно Задача'
        @($native.launches | Where-Object { $_.base -eq 'Вторая' -or $_.op -match 'UnLock|RepositoryCommit' }).Count | Should -Be 0

        # The same changes keep the accepted verdicts; a new refusal needs a new decision.
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $record = Get-ExtensionRecord $native
        $record.stage | Should -Be 'approved'
        $record.approvedAt | Should -Be $approvedAt
        $record.applicabilityDecision | Should -Match 'human'
        $native.verdicts['ИБ ветки'] = 'Расширение не может быть подключено'
        Invoke-ExtensionStep $native 'prepare' @{ RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        (Get-ExtensionRecord $native).stage | Should -Be 'prepared'
    }

    It 'waits for the working base of the extension, not for the project source' {
        $native = New-ExtensionProject -Extension @{ sourceInfoBasePath = 'C:\Базы\Расширение' }
        $neighbour = Join-Path (Split-Path -Parent $native.main) 'сосед'
        Invoke-FixtureGit $native.main @('worktree', 'add', '--quiet', '-b', 'itldev/other', $neighbour) | Out-Null
        $hold = { param([string]$Base)
            $state = [ordered]@{ devBranchName = 'other'; safeDevBranchName = 'other'; devBranch = 'itldev/other'; worktreePath = $neighbour
                repositoryTransfer = [ordered]@{ stage = 'applied'; mode = 'review'; updatedAt = (Get-Date).ToString('o'); applied = @{ baseVersion = 1 }; sourceInfoBasePath = $Base } }
            Write-FixtureFiles -Root $neighbour -Files @{ '.agent-1c/dev-branches/other.json' = ($state | ConvertTo-Json -Depth 6) }
        }
        & $hold 'C:\Базы\Основная'
        Invoke-ExtensionStep $native 'turn'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.outcome.required | Should -BeTrue
        $native.outcome.key | Should -Be 'c:\базы\расширение'
        $native.outcome.block | Should -BeNullOrEmpty
        # The main configuration comes from Git here, so its refresh has nothing to wait for.
        $native.outcome.refresh | Should -BeFalse

        # Another transfer or refresh between its 1C launches uses a different base.
        $owner = Get-Process -Id $PID
        foreach ($action in @('repository-transfer', 'refresh-dev-branch')) {
            & {
                . $script:ExtensionHelper -ProjectRoot $native.main -Action help *> $null
                Write-Agent1cLifecycleOperationRecord -Path (Get-Agent1cLifecycleOperationStatePath $neighbour) -Record ([ordered]@{ status = 'waiting-execution'; action = $action; pid = $PID; startedAt = $owner.StartTime.AddSeconds(1).ToString('o') })
            }
            Invoke-ExtensionStep $native 'turn'
            $native.error | Should -BeNullOrEmpty -Because $native.trace
            $native.outcome.block | Should -BeNullOrEmpty -Because $action
        }
        & $hold 'c:/базы/расширение/'
        Invoke-ExtensionStep $native 'turn'
        $native.outcome.block.message | Should -Match 'itldev/other'

        # Missing settings are reported by the step itself, without waiting for anyone.
        [IO.File]::WriteAllText((Join-Path $native.task '.dev.env'), "INFOBASE_KIND=file`r`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $native.main '.dev.env'), "INFOBASE_KIND=file`r`n", [Text.UTF8Encoding]::new($false))
        Invoke-ExtensionStep $native 'turn'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.outcome.required | Should -BeFalse
    }

    It 'shows the transfer to its component only' {
        $native = New-ExtensionProject
        Invoke-ExtensionStep $native 'delivery'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.outcome.status | Should -Not -BeIn @('manual', 'blocked')
        Invoke-ExtensionUntilApplied $native
        Invoke-ExtensionStep $native 'unfinished'
        $native.error | Should -BeNullOrEmpty -Because $native.trace
        $native.outcome.checks.Count | Should -Be 1
        $native.outcome.main.Count | Should -Be 0
    }
}
