Describe 'Projects with several kinds of components' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'ComponentBuild.TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath
        $Tool = Join-Path $TestDrive 'component-tool.exe'
        New-ComponentToolExecutable -Path $Tool

        function New-PilotRepository {
            param([string]$Path, [hashtable]$Files, [string]$Branch = 'master')
            foreach ($name in $Files.Keys) { Write-ComponentTestFile -Path (Join-Path $Path $name) -Value $Files[$name] }
            & git -C $Path init --quiet -b $Branch
            & git -C $Path config user.email test@example.com
            & git -C $Path config user.name Fixture
            & git -C $Path config core.autocrlf false
            Save-ComponentTestCommit -Root $Path
        }

        # Only 1C itself is replaced; every declared command runs in a real helper process.
        $OneCStub = {
            $script:OneCCalls = [Collections.Generic.List[string]]::new()
            $script:RealHelper = ${function:Invoke-ItlComponentHelper}
            function Invoke-ItlComponentHelper {
                param([string]$HelperAction, [string[]]$Arguments = @(), [hashtable]$Completed)
                if ($HelperAction -like 'component-*') { return (& $script:RealHelper -HelperAction $HelperAction -Arguments $Arguments -Completed $Completed) }
                $script:OneCCalls.Add((@($HelperAction) + $Arguments) -join ' ')
                $manifest = ''
                if ($HelperAction -eq 'check-auxiliary-contour') {
                    $contour = Get-AuxiliaryContour -Name $Arguments[1]
                    $source = Get-AuxiliaryContourFingerprint -Contour $contour
                    Save-AuxiliaryContourState -Contour $contour -Updates @{
                        readinessStatus = 'ready'; connectionIdentityHash = (Get-AuxiliaryContourConnection -Contour $contour).identityHash; sourceFingerprint = $source.combined; lastVerificationStatus = 'passed'
                        lastVerificationFingerprint = Get-AuxiliaryVerificationFingerprint -ReadyContext ([pscustomobject]@{ source = $source }) -FeaturePaths @(Get-AuxiliaryRequiredFeaturePaths -Contour $contour)
                    } | Out-Null
                } elseif ($HelperAction -eq 'export-auxiliary-contour-result') {
                    $manifest = Join-Path $script:ProjectRoot 'build/result/auxiliary/result.cf.manifest.json'
                    Write-ComponentTestFile -Path $manifest -Value '{}'
                }
                [pscustomobject]@{ succeeded = $true; error = ''; requiredAction = ''; userReport = ''; resultPath = ''; manifestPath = $manifest; statusPath = 'status.json' }
            }
        }
        function Get-PilotResult { param($Report, [string]$Id) @($Report.components | Where-Object { $_.componentId -eq $Id })[0] }
        $Ignored = "/.agent-1c/*`n!/.agent-1c/project.json`n/build/`n/logs/`n"
        $Contours = @{ app = @{ baseMode = 'managed-file'; configurationPath = 'src/configs/app/cf'; tests = @{ includePrimary = $false; path = 'tests/app' } } }
    }

    BeforeEach { $Base = Join-Path ([IO.Path]::GetTempPath()) ('itl пилот проект ' + [guid]::NewGuid().ToString('N').Substring(0, 12)) }
    AfterEach { if ($Base -and (Split-Path -Leaf $Base) -like 'itl пилот проект *') { Remove-Item -LiteralPath $Base -Recurse -Force -ErrorAction SilentlyContinue } }

    It 'carries a 1C page, a native part and an external service through one task with remotes unavailable' {
        $service = Join-Path $Base 'сервис api'
        New-PilotRepository -Path $service -Files @{ 'app/main.txt' = 'version 1' }
        $template = 'src/configs/app/cf/CommonTemplates/Страница/Ext/Template.txt'
        $config = [ordered]@{ schemaVersion = 1; aiRules = @{ tools = @('codex') }; auxiliaryContours = $Contours; components = @(
            [ordered]@{ componentId = 'app'; kind = 'onec-configuration'; path = 'src/configs/app'; testsPath = 'tests/app' }
            [ordered]@{ componentId = 'page'; kind = 'html'; path = 'web/page'
                build = @(@{ command = $Tool; args = @('copy', 'page.html', "../../$template") }); test = @(@{ command = $Tool; args = @('expect', 'page.html', '<html') }) }
            [ordered]@{ componentId = 'engine'; kind = 'native'; path = 'native/engine'; build = @(@{ command = 'itl-нет-cargo'; args = @('build') }) }
            [ordered]@{ componentId = 'api'; kind = 'service'; sourceProvider = 'git'; repository = 'https://gitlab.invalid/team/api.git'; repositoryPath = '../сервис api'; path = 'app'
                test = @(@{ command = $Tool; args = @('expect', 'main.txt', 'version') }); artifacts = @('app/main.txt') }
            [ordered]@{ componentId = 'contract'; kind = 'integration'; path = 'tests/contract'; dependencies = @('app', 'api'); contour = 'app' }
        ) }
        $Root = Join-Path $Base 'проект'
        New-PilotRepository -Path $Root -Files @{
            '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 20); '.gitignore' = $Ignored; 'web/page/page.html' = '<html>1</html>'; $template = '<html>1</html>'
            'src/configs/app/cf/Configuration.xml' = 'app'; 'native/engine/lib.rs' = 'fn main() {}'; 'tests/app/smoke.feature' = 'app'; 'tests/contract/exchange.feature' = 'contract'
        }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        Set-ItlComponentCommitPin -ComponentId api | Out-Null
        Save-ComponentTestCommit -Root $Root
        & git -C $Root checkout --quiet -b itldev/страница
        . $OneCStub

        # Only the page is edited. Its build regenerates the template, so 1C and the integration follow.
        Write-ComponentTestFile -Path (Join-Path $Root 'web/page/page.html') -Value '<html>2</html>'
        $report = Invoke-ItlComponentChecks 6>$null
        [IO.File]::ReadAllText((Join-Path $Root $template)) | Should -BeExactly '<html>2</html>'
        @($script:OneCCalls) | Should -Be @('check-auxiliary-contour -AuxiliaryContourName app')
        $report.status | Should -Be 'passed'
        foreach ($id in 'page', 'app', 'contract') { (Get-PilotResult $report $id).status | Should -Be 'passed' -Because $id }
        foreach ($id in 'engine', 'api') { (Get-PilotResult $report $id).status | Should -Be 'unchanged' -Because $id }

        # A change without its toolchain stays unverified and stops nobody else.
        Write-ComponentTestFile -Path (Join-Path $Root 'native/engine/lib.rs') -Value 'fn main() { run() }'
        Write-ComponentTestFile -Path (Join-Path $service 'app/main.txt') -Value 'version 2'
        Save-ComponentTestCommit -Root $service
        Set-ItlComponentCommitPin -ComponentId api | Out-Null
        $report = Invoke-ItlComponentChecks 6>$null 3>$null
        $report.status | Should -Be 'partial'
        $engine = Get-PilotResult $report 'engine'
        $engine.status | Should -Be 'unverified'
        $engine.reason | Should -Match 'ITL_COMPONENT_COMMAND_NOT_FOUND.*itl-нет-cargo'
        foreach ($id in 'page', 'api', 'app', 'contract') { (Get-PilotResult $report $id).status | Should -Be 'passed' -Because $id }

        # Delivery needs neither the server nor the missing toolchain for the other parts.
        Save-ComponentTestCommit -Root $Root
        { Export-ItlComponentResults 6>$null 3>$null } | Should -Throw 'ITL_COMPONENT_RESULT_FAILED: engine:*'
        $manifest = Read-Utf8Text -Path $script:RunResultManifestPath | ConvertFrom-Json
        $manifest.status | Should -Be 'partial'
        foreach ($id in 'app', 'api') { (Get-PilotResult $manifest $id).status | Should -Be 'exported' -Because $id }
        (Get-PilotResult $manifest 'api').commit | Should -Be ([string](& git -C $service rev-parse HEAD)).Trim()
        $manifest.inputs.identity | Should -Match '^[0-9a-f]{64}$'
    }

    It 'works on a Git configuration next to a storage configuration while GitLab is unavailable' {
        $config = [ordered]@{ schemaVersion = 1; infoBaseKind = 'file'; sourceUsesRepository = $false; aiRules = @{ tools = @('codex') }; auxiliaryContours = $Contours; components = @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf' }
            [ordered]@{ componentId = 'app'; kind = 'onec-configuration'; sourceProvider = 'onec-storage'; path = 'src/configs/app' }
        ) }
        $Root = Join-Path $Base 'проект'
        New-PilotRepository -Path $Root -Files @{ '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 20); '.gitignore' = $Ignored; 'src/cf/Configuration.xml' = 'main'; 'src/configs/app/cf/Configuration.xml' = 'app'; 'tests/app/smoke.feature' = 'app' }
        & git -C $Root remote add origin (Join-Path $Base 'нет такого сервера.git')
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        # Client command files belong to an installed package, which this fixture has not.
        function Sync-KiloItlCommandSurface {}
        function Invoke-Designer { throw '1C must not start' }
        (Sync-Master -NoDelegate 3>&1 6>$null | Out-String) | Should -Match 'ITL_COMPONENT_GIT_MASTER_NOT_REFRESHED'

        & git -C $Root checkout --quiet -b itldev/обмен
        . $OneCStub
        Write-ComponentTestFile -Path (Join-Path $Root 'src/configs/app/cf/Configuration.xml') -Value 'app 2'
        $report = Invoke-ItlComponentChecks 6>$null
        $report.status | Should -Be 'passed'
        @($script:OneCCalls) | Should -Be @('check-auxiliary-contour -AuxiliaryContourName app')
        { Assert-ItlStorageComponentRoute -ComponentId 'main' } | Should -Throw 'ITL_COMPONENT_STORAGE_PROVIDER*'
        (Get-ItlComponentDeliveryPlan -ComponentId 'main').storageTransferAllowed | Should -BeFalse
        (Get-ItlComponentDeliveryPlan -ComponentId 'app').provider | Should -Be 'onec-storage'

        Save-ComponentTestCommit -Root $Root
        New-ItlComponentGitDeliveryReceipt -ComponentId 'main' | Out-Null
        { Publish-ItlComponentGitCommit -ComponentId 'main' -Remote origin -RemoteBranch 'feature/task' -Confirmed } | Should -Throw 'ITL_COMPONENT_REMOTE_UNAVAILABLE*'
        (Get-ItlProjectInputIdentity).verified | Should -BeTrue
        (Get-PilotResult (Export-ItlComponentResults 6>$null) 'app').status | Should -Be 'exported'
    }

    It 'keeps an ordinary project on its previous routes and never writes components into it' {
        $Root = Join-Path $Base 'обычный проект'
        $config = [ordered]@{ schemaVersion = 1; infoBaseKind = 'file'; sourceUsesRepository = $true; repositoryPath = 'D:/хранилище/основная'; aiRules = @{ tools = @('codex') } }
        New-PilotRepository -Path $Root -Files @{ '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 20); '.gitignore' = $Ignored; 'src/cf/Configuration.xml' = 'main' }
        & git -C $Root checkout --quiet -b itldev/задача
        $path = Join-Path $Root '.agent-1c/project.json'
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
        $status = Invoke-Agent1cEntrypointProbe -ProbeId 'legacy-status' -HelperPath $HelperPath -ProjectRoot $Root -Action 'component-status'
        $status.exitCode | Should -Be 0 -Because $status.combinedText
        $status.combinedText | Should -Match 'onec-main'
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        foreach ($action in 'check-dev-branch', 'export-dev-branch-result') { Test-ItlComponentOrchestration -RequestedAction $action | Should -BeFalse -Because $action }
        Test-ItlGitPrimarySource | Should -BeFalse
        Get-ItlGitMasterSource | Should -BeNullOrEmpty
        { Assert-ItlStorageComponentRoute } | Should -Not -Throw
        Write-ItlStaleComponentNotice 6>&1 | Should -BeNullOrEmpty
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) | Should -BeExactly $before
        & git -C $Root status --porcelain | Should -BeNullOrEmpty
    }

    It 'checks and exports a project without 1C through the usual commands' {
        $config = [ordered]@{ schemaVersion = 1; projectKind = 'standalone'; components = @([ordered]@{ componentId = 'site'; kind = 'web'; path = 'site'
            build = @(@{ command = $Tool; args = @('copy', 'index.html', 'dist/index.html') }); test = @(@{ command = $Tool; args = @('expect', 'dist/index.html', '<html') }); artifacts = @('site/dist') }) }
        $Root = Join-Path $Base 'сайт'
        New-PilotRepository -Path $Root -Files @{ '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 20); '.gitignore' = $Ignored; 'site/index.html' = '<html/>' }
        & git -C $Root checkout --quiet -b feature/страница
        Write-ComponentTestFile -Path (Join-Path $Root 'site/index.html') -Value '<html>2</html>'
        $check = Invoke-Agent1cEntrypointProbe -ProbeId 'standalone-check' -HelperPath $HelperPath -ProjectRoot $Root -Action 'check-dev-branch'
        $check.exitCode | Should -Be 0 -Because $check.combinedText
        $check.combinedText | Should -Match 'Проверка компонентов пройдена'
        $export = Invoke-Agent1cEntrypointProbe -ProbeId 'standalone-export' -HelperPath $HelperPath -ProjectRoot $Root -Action 'export-dev-branch-result'
        $export.exitCode | Should -Be 0 -Because $export.combinedText
        $export.combinedText + $check.combinedText | Should -Not -Match '1cv8|DESIGNER|ENTERPRISE'
        $manifest = [IO.File]::ReadAllText(@(Get-ChildItem -LiteralPath (Join-Path $Root 'build/result/project') -Filter '*.manifest.json')[0].FullName) | ConvertFrom-Json
        $manifest.status | Should -Be 'complete'
        (Get-PilotResult $manifest 'site').checkStatus | Should -Be 'passed'
    }
}
