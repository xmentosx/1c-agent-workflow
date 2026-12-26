Describe '1C sources generated from an EDT project' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'ComponentBuild.TestSupport.ps1')
        $HelperPath = (Initialize-WorkflowPesterContext).HelperPath
        # Behaves as observed with 1C:EDT 2026.1: exit code 204 on an error with a part
        # of the files already written, a shared startup file in TEMP, projects by name.
        $Cli = Join-Path $TestDrive 'EDT с пробелом\1cedtcli.exe'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Cli))
        Add-Type -OutputAssembly $Cli -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
using System.Text;
public static class FakeEdt {
    static string Option(string[] a, string name) { int i = Array.IndexOf(a, name); return i < 0 ? null : a[i + 1]; }
    public static int Main(string[] a) {
        Console.OutputEncoding = new UTF8Encoding(false);
        string workspace = Option(a, "-data"), project = Option(a, "--project"), target = Option(a, "--configuration-files");
        string command = Option(a, "-command");
        Directory.CreateDirectory(workspace);
        File.AppendAllText(workspace + "-calls.txt", command + " " + Path.GetFileName(project) + "\n");
        if (!Path.GetTempPath().TrimEnd('\\').Equals(Path.GetFullPath(workspace + "-tmp"), StringComparison.OrdinalIgnoreCase)) return 1;
        string known = Path.Combine(workspace, @".metadata\.plugins\org.eclipse.core.resources\.projects\" + Path.GetFileName(project));
        Directory.CreateDirectory(known);
        if (command == "import") return 0;
        string source = Path.Combine(project, "src");
        foreach (string file in Directory.GetFiles(source, "*", SearchOption.AllDirectories)) {
            string path = Path.Combine(target, file.Substring(source.Length + 1));
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            File.Copy(file, path);
        }
        string need = Path.Combine(project, "needs.txt");
        if (File.Exists(need) && !Directory.Exists(Path.Combine(Path.GetDirectoryName(known), File.ReadAllText(need)))) {
            Console.WriteLine("edtsh: Ошибка при экспорте проекта");
            return 204;
        }
        return 0;
    }
}
'@
        function New-EdtProject {
            param([object[]]$Components = @([ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf'; edtProject = 'edt/Main' }), [string]$Branch = 'itldev/проба', [hashtable]$Files = @{})
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl исходники EDT ' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            $all = @{
                '.agent-1c/project.json' = ([ordered]@{ schemaVersion = 1; components = $Components } | ConvertTo-Json -Depth 20); '.gitignore' = "/.agent-1c/*`n!/.agent-1c/project.json`n/logs/`n"; '.dev.env' = "EDT_CLI_PATH=$Cli`n"
                'src/cf/Configuration.xml' = '<Configuration uuid="11">1</Configuration>'; 'src/cf/ConfigDumpInfo.xml' = '<index/>'; 'src/cf/Ext/ParentConfigurations.bin' = 'support'
                'src/cf/CommonModules/Общий/Ext/Module.bsl' = "А = 1;`r`n"; 'src/cf/Roles/Р/Ext/Rights.xml' = ([string][char]0xFEFF + '<Rights/>')
                'edt/Main/.project' = '<projectDescription><name>Main</name></projectDescription>'; 'edt/Main/DT-INF/PROJECT.PMF' = 'Runtime-Version: 8.3.27'
                'edt/Main/src/Configuration.xml' = '<Configuration uuid="11">1</Configuration>'; 'edt/Main/src/Ext/ParentConfigurations.bin' = 'other identifiers'
                'edt/Main/src/CommonModules/Общий/Ext/Module.bsl' = "А = 1;`r`n"; 'edt/Main/src/Roles/Р/Ext/Rights.xml' = "<Rights/>`r`n"
            }
            foreach ($name in $Files.Keys) { $all[$name] = $Files[$name] }
            foreach ($name in $all.Keys) { Write-ComponentTestFile -Path (Join-Path $root $name) -Value $all[$name] }
            Add-Content -LiteralPath (Join-Path $root '.gitignore') -Value '/.dev.env' -Encoding ASCII
            & git -C $root init --quiet -b master
            & git -C $root config user.email test@example.com
            & git -C $root config user.name Fixture
            & git -C $root config core.autocrlf false
            Save-ComponentTestCommit -Root $root
            if ($Branch -cne 'master') { & git -C $root checkout --quiet -b $Branch }
            return $root
        }
        function Get-TreeState { & git -C $Root -c core.quotepath=false status --porcelain=v1 --untracked-files=all }
        function Get-EdtReport { param([string]$Id = 'main') @((Get-ItlComponentStatusReport).components | Where-Object { $_.componentId -ceq $Id })[0] }
        function Get-EdtCalls { param([string]$Id = 'main') @([IO.File]::ReadAllLines((Join-Path $Root ".agent-1c/runtime/edt/$Id-calls.txt"))) }
    }

    AfterEach { if ($Root -and (Split-Path -Leaf $Root) -like 'itl исходники EDT *') { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }; $Root = $null }

    It 'exports only real changes and asks before replacing somebody else''s ones' {
        $Root = New-EdtProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        (Get-EdtReport).edt.state | Should -Be 'not-exported'
        # Equal content is recorded without a question, a BOM or a line end is not a change.
        $first = Invoke-ItlEdtExport -ComponentId main
        $first.changeCount | Should -Be 0
        Get-TreeState | Should -Be @(' M .agent-1c/project.json')
        (Get-EdtReport).edt.state | Should -Be 'current'
        (Invoke-ItlEdtExport -ComponentId main).written | Should -BeFalse
        @(Get-EdtCalls).Count | Should -Be 1

        $module = Join-Path $Root 'src/cf/CommonModules/Общий/Ext/Module.bsl'
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/CommonModules/Общий/Ext/Module.bsl') -Value "А = 2;`r`n"
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/Catalogs/Новый.xml') -Value '<Catalog/>'
        Remove-Item -LiteralPath (Join-Path $Root 'edt/Main/src/Roles') -Recurse
        $report = Get-EdtReport
        $report.edt.state | Should -Be 'outdated'
        $report.checkStatus | Should -Not -Be 'passed'
        $report.reason | Should -Match '-ComponentId main'
        @((Invoke-ItlEdtExport -ComponentId main).changes | ForEach-Object { "$($_.change) $($_.path)" } | Sort-Object) | Should -Be @('added Catalogs/Новый.xml', 'deleted Roles/Р/Ext/Rights.xml', 'updated CommonModules/Общий/Ext/Module.bsl')
        [IO.File]::ReadAllText($module) | Should -BeExactly "А = 2;`r`n"
        Join-Path $Root 'src/cf/Roles' | Should -Not -Exist
        [IO.File]::ReadAllText((Join-Path $Root 'src/cf/Ext/ParentConfigurations.bin')) | Should -BeExactly 'support'
        Join-Path $Root 'src/cf/ConfigDumpInfo.xml' | Should -Exist
        # The infobase index changes with every load and is nobody's edit.
        Write-ComponentTestFile -Path (Join-Path $Root 'src/cf/ConfigDumpInfo.xml') -Value '<index>2</index>'
        (Get-EdtReport).edt.state | Should -Be 'current'

        [IO.File]::WriteAllText($module, "А = 3;`r`n")
        (Get-EdtReport).edt.state | Should -Be 'changed'
        (Invoke-ItlEdtExport -ComponentId main -Preview).changes[0].change | Should -Be 'updated'
        { Invoke-ItlEdtExport -ComponentId main } | Should -Throw 'ITL_EDT_XML_CHANGED:*-ReplaceDesignerChanges*'
        [IO.File]::ReadAllText($module) | Should -BeExactly "А = 3;`r`n"
        $replaced = Invoke-ItlEdtExport -ComponentId main -ReplaceChanged
        [IO.File]::ReadAllText($module) | Should -BeExactly "А = 2;`r`n"
        [IO.File]::ReadAllText((Join-Path $Root "$($replaced.replacedCopies)/CommonModules/Общий/Ext/Module.bsl")) | Should -BeExactly "А = 3;`r`n"
        @(Get-ChildItem -LiteralPath (Join-Path $Root '.agent-1c/runtime/edt-export') -Recurse -Directory -Filter xml).Count | Should -Be 0
    }

    It 'keeps the 1C sources when EDT or the write fails' {
        $Root = New-EdtProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        [void](Invoke-ItlEdtExport -ComponentId main)
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/CommonModules/Общий/Ext/Module.bsl') -Value 'А = 2;'
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/Catalogs/Новый.xml') -Value '<Catalog/>'
        Save-ComponentTestCommit -Root $Root

        $save = ${function:Save-ItlComponentRecord}
        function Save-ItlComponentRecord { throw 'диск переполнен' }
        { Invoke-ItlEdtExport -ComponentId main } | Should -Throw 'диск переполнен'
        Get-TreeState | Should -BeNullOrEmpty
        Set-Item -Path function:Save-ItlComponentRecord -Value $save

        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/needs.txt') -Value 'База'
        { Invoke-ItlEdtExport -ComponentId main } | Should -Throw 'ITL_EDT_EXPORT_FAILED:*Ошибка при экспорте*'
        # A kept workspace is replaced once before giving up.
        @(Get-EdtCalls).Count | Should -Be 4
        @(Get-TreeState | Where-Object { $_ -match 'src/cf' }) | Should -BeNullOrEmpty
        Remove-Item -LiteralPath (Join-Path $Root 'edt/Main/needs.txt')
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/Configuration.xml') -Value '<Configuration uuid="22"/>'
        { Invoke-ItlEdtExport -ComponentId main -ReplaceChanged } | Should -Throw 'ITL_EDT_PROJECT_MISMATCH:*'
        $env:EDT_CLI_PATH = Join-Path $Root 'нет\1cedtcli.exe'
        try { { Invoke-ItlEdtExport -ComponentId main } | Should -Throw 'ITL_EDT_CLI_MISSING:*' } finally { Remove-Item Env:EDT_CLI_PATH }
        @(Get-TreeState | Where-Object { $_ -match 'src/cf' }) | Should -BeNullOrEmpty
    }

    It 'loads the configuration project next to an extension that needs it' {
        $form = 'src/CommonForms/Настройки'
        $extension = [ordered]@{ componentId = 'ext'; kind = 'onec-extension'; sourceProvider = 'git'; path = 'src/cfe/Р'; edtProject = 'edt/Ext'; appliesTo = @('main') }
        $Root = New-EdtProject -Files @{ 'edt/Ext/src/Configuration.xml' = '<Configuration uuid="33"/>'; 'edt/Ext/DT-INF/PROJECT.PMF' = 'Base-Project: Main'; 'edt/Ext/needs.txt' = 'Main'
            "edt/Ext/$form/Form.form" = '<form/>'; "edt/Ext/$form/BaseForm/Form.form" = '<form/>'; "edt/Main/$form/Form.form" = '<form/>' } -Components @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf'; edtProject = 'edt/Main' }, $extension)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $result = Invoke-ItlEdtExport -ComponentId ext
        $result.written | Should -BeTrue
        Join-Path $Root 'src/cfe/Р/Configuration.xml' | Should -Exist
        Get-EdtCalls -Id ext | Should -Be @('import Main', 'export Ext')
        # Only the forms that the extension adopted make its export outdated.
        Write-ComponentTestFile -Path (Join-Path $Root 'edt/Main/src/CommonModules/Общий/Ext/Module.bsl') -Value 'А = 5;'
        (Get-EdtReport ext).edt.state | Should -Be 'current'
        Write-ComponentTestFile -Path (Join-Path $Root "edt/Main/$form/Form.form") -Value '<form>2</form>'
        (Get-EdtReport ext).edt.state | Should -Be 'outdated'
        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0].PSObject.Properties.Remove('edtProject') }
        Read-ProjectConfig
        { Invoke-ItlEdtExport -ComponentId ext } | Should -Throw 'ITL_EDT_BASE_REQUIRED:*Настройки*'
        # A change of the EDT project belongs to its component.
        (Resolve-ItlProjectComponent -Path (Join-Path $Root 'edt/Ext/src/Configuration.xml')).componentId | Should -Be 'ext'
    }

    It 'rejects <Case>' -TestCases @(
        @{ Case = 'an EDT project of a 1C storage'; Change = @{ sourceProvider = 'onec-storage' } }
        @{ Case = 'one folder for both formats'; Change = @{ edtProject = 'src/cf/edt' } }
        @{ Case = 'a folder outside the project'; Change = @{ edtProject = '../edt' } }
        @{ Case = 'another kind of component'; Change = @{ kind = 'web' } }
    ) {
        param($Case, $Change)
        $component = [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf'; edtProject = 'edt/Main' }
        foreach ($name in $Change.Keys) { $component[$name] = $Change[$name] }
        $Root = New-EdtProject -Components @($component)
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectComponents } | Should -Throw 'ITL_EDT_PROJECT_INVALID:*'
    }

    It 'stops the check of a component whose EDT edits are not exported and finishes it after the export' {
        $module = 'CommonModules/Общий/Ext/Module.bsl'
        $second = [ordered]@{ componentId = 'second'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/second'; edtProject = 'edt/Second'; sourceMode = 'reference' }
        $Root = New-EdtProject -Files @{ 'src/second/Configuration.xml' = '<Configuration uuid="44"/>'; 'edt/Second/src/Configuration.xml' = '<Configuration uuid="44"/>'; 'services/s/app.txt' = '1' } -Components @(
            [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; sourceProvider = 'git'; path = 'src/cf'; edtProject = 'edt/Main' }, $second, [ordered]@{ componentId = 'svc'; kind = 'service'; path = 'services/s' })
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        [void](Invoke-ItlEdtExport -ComponentId main)
        Read-ProjectConfig
        # The project of a configuration that is not edited here is never exported.
        (Get-EdtReport second).PSObject.Properties.Name | Should -Not -Contain 'edt'
        { Invoke-ItlEdtExport -ComponentId second } | Should -Throw 'ITL_EDT_READ_ONLY:*'

        # Stand in for the route owners; the component order and the stop are real.
        $Calls = [Collections.Generic.List[string]]::new()
        $state = [pscustomobject]@{ devBranch = 'itldev/проба'; devBranchKind = 'configuration' }
        function Read-DevBranchState { $state }
        function Get-VerificationState { [pscustomobject]@{ isFreshPassed = $true } }
        function Test-ItlComponentHasBuildRoute { param($Component) $Component.componentId -ceq 'svc' }
        function Get-ItlComponentBuildEvidence { [pscustomobject]@{ status = 'passed'; testStatus = 'passed'; fresh = $Calls.Contains('component-build') } }
        function Invoke-ItlComponentHelper { param($HelperAction, $Arguments, $Completed) $Calls.Add($HelperAction); [pscustomobject]@{ succeeded = $true; error = ''; userReport = '' } }
        function Assert-DevelopmentBranchWorktreeContext { }
        function Assert-DevBranchExtensionInitialized { }
        function Assert-SingleManagedExtensionArtifact { }
        function Invoke-DevBranchCheck { $Calls.Add('direct check') }

        Write-ComponentTestFile -Path (Join-Path $Root "edt/Main/src/$module") -Value 'А = 2;'
        { Invoke-ItlComponentChecks -ComponentId 'main,svc' 6>$null } | Should -Throw 'ITL_COMPONENT_CHECK_FAILED: main: ITL_EDT_NOT_EXPORTED:*component-edt-export -ComponentId main*repeat the same check*'
        # The independent component is still checked.
        $Calls | Should -Be @('component-build')
        { Check-DevBranch } | Should -Throw 'ITL_EDT_NOT_EXPORTED:*'
        $Calls.Count | Should -Be 1

        # Without EDT the user may agree to check the exported sources; the component is not called checked.
        $AllowOutdatedEdt = $true
        $report = Invoke-ItlComponentChecks -ComponentId main 3>$null 6>$null
        $report.status | Should -Be 'partial'
        @($report.components | Where-Object { $_.componentId -ceq 'main' })[0].reason | Should -Match 'component-edt-export'
        Check-DevBranch -WarningVariable warned 3>$null
        $Calls | Should -Be @('component-build', 'check-dev-branch', 'direct check')
        $AllowOutdatedEdt = $false

        # The named continuation finishes the original check.
        [void](Invoke-ItlEdtExport -ComponentId main)
        Read-ProjectConfig
        [IO.File]::ReadAllText((Join-Path $Root "src/cf/$module")) | Should -BeExactly 'А = 2;'
        (Invoke-ItlComponentChecks -ComponentId main 6>$null).status | Should -Be 'passed'
        Check-DevBranch
        $Calls.Count | Should -Be 5
        # XML changed past EDT is what the base gets, so it is checked and only reported.
        [IO.File]::WriteAllText((Join-Path $Root "src/cf/$module"), 'А = 3;')
        Check-DevBranch
        (Invoke-ItlComponentChecks -ComponentId main 6>$null).status | Should -Be 'partial'
    }

    It 'serves the dispatcher contract of component-edt-export' {
        $Root = New-EdtProject -Branch master -Files @{ 'edt/Main/src/CommonModules/Общий/Ext/Module.bsl' = 'А = 2;' }
        $refused = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-edt-export -Arguments @('-ComponentId', 'main', '-ReplaceDesignerChanges')
        $refused.text | Should -Match 'ITL_EDT_BRANCH'
        $preview = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-edt-export -Arguments @('-ComponentId', 'main', '-ComponentPreview')
        $preview.exitCode | Should -Be 0 -Because $preview.text
        Get-TreeState | Should -BeNullOrEmpty
        & git -C $Root checkout --quiet -b itldev/проба
        $run = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-edt-export -Arguments @('-ComponentId', 'main', '-ReplaceDesignerChanges')
        $run.exitCode | Should -Be 0 -Because $run.text
        $run.status.status | Should -Be 'succeeded'
        [IO.File]::ReadAllText((Join-Path $Root 'src/cf/CommonModules/Общий/Ext/Module.bsl')) | Should -BeExactly 'А = 2;'
    }
}
