Describe 'Built files embedded into 1C templates' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        . (Join-Path $PSScriptRoot 'ComponentBuild.TestSupport.ps1')
        $HelperPath = (Initialize-WorkflowPesterContext).HelperPath
        $Tool = Join-Path $TestDrive 'component-tool.exe'
        New-ComponentToolExecutable -Path $Tool
        $Page = 'src/cf/DataProcessors/Редактор/Templates/Страница'
        $Common = 'src/cf/CommonTemplates'
        $Old = 'тест_Движок_0_6_11_0'
        $New = 'тест_Движок_0_7_0_0'

        function Get-TemplateXml {
            param([string]$Name, [string]$Type, [string]$Synonym = $Name)
            return "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<MetaDataObject>`r`n`t<Template uuid=`"07370461-4ec1-4f57-aa8b-02e64cb7de2f`">`r`n`t`t<Name>$Name</Name>`r`n`t`t<Synonym>$Synonym</Synonym>`r`n`t`t<Comment/>`r`n`t`t<TemplateType>$Type</TemplateType>`r`n`t</Template>`r`n</MetaDataObject>"
        }
        # What Designer writes: UTF-8 with a BOM and CRLF.
        function Get-DesignerBytes { param([string]$Text) , [Text.UTF8Encoding]::new($false).GetBytes([string][char]0xFEFF + $Text.Replace("`n", "`r`n")) }

        function New-EmbeddingProject {
            param([string]$PageTemplate = "<html>`n1`n</html>`n", [hashtable]$PageOverride = @{}, [string]$Branch = 'itldev/страница')
            $part = [ordered]@{ componentId = 'page'; kind = 'html'; path = 'web/page'; build = @(@{ command = $Tool; args = @('copy', 'page.html', 'dist/page.html') })
                test = @(@{ command = $Tool; args = @('expect', 'dist/page.html', '<html') }); artifacts = @('web/page/dist'); embed = @(@{ artifact = 'web/page/dist/page.html'; template = $Page }) }
            foreach ($name in $PageOverride.Keys) { $part[$name] = $PageOverride[$name] }
            $config = [ordered]@{ schemaVersion = 1; components = @(
                [ordered]@{ componentId = 'main'; kind = 'onec-configuration'; path = 'src/cf'; dependencies = @('page', 'engine') }
                $part
                [ordered]@{ componentId = 'engine'; kind = 'native'; path = 'native'; build = @(@{ command = $Tool; args = @('copy', 'engine.bin', 'dist/engine.zip') })
                    test = @(@{ command = $Tool; args = @('expect', 'VERSION', '.') }); artifacts = @('native/dist/engine.zip')
                    embed = @(@{ artifact = 'native/dist/engine.zip'; template = "$Common/тест_Движок_{version}"; versionFile = 'native/VERSION' }) }
            ) }
            $root = Join-Path ([IO.Path]::GetTempPath()) ('itl макеты проект ' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            $files = @{
                '.agent-1c/project.json' = ($config | ConvertTo-Json -Depth 20); '.gitignore' = "/.agent-1c/*`n!/.agent-1c/project.json`n/build/`n/logs/`ndist/`n"
                'web/page/page.html' = "<html>`n2`n</html>`n"; 'native/VERSION' = "0.6.11`n"
                "$Page.xml" = (Get-TemplateXml 'Страница' 'TextDocument'); "$Common/$Old.xml" = (Get-TemplateXml $Old 'AddIn' 'Движок 0.6.11')
                'src/cf/CommonModules/Движок/Ext/Module.bsl' = "Макет = `"ОбщийМакет.$Old`";"; 'src/cf/ConfigDumpInfo.xml' = "<Metadata name=`"CommonTemplate.$Old`"/>"
            }
            foreach ($name in $files.Keys) { Write-ComponentTestFile -Path (Join-Path $root $name) -Value $files[$name] }
            foreach ($item in @(@("$Page/Ext/Template.txt", (Get-DesignerBytes $PageTemplate)), @("$Common/$Old/Ext/Template.bin", [byte[]](1, 13, 10, 0, 255)), @('native/engine.bin', [byte[]](1, 13, 10, 0, 255)),
                @('src/cf/Configuration.xml', (Get-DesignerBytes "<ChildObjects>`n`t<CommonTemplate>Другой</CommonTemplate>`n`t<CommonTemplate>$Old</CommonTemplate>`n</ChildObjects>")))) {
                $path = Join-Path $root $item[0]
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
                [IO.File]::WriteAllBytes($path, $item[1])
            }
            & git -C $root init --quiet -b master
            & git -C $root config user.email test@example.com
            & git -C $root config user.name Fixture
            & git -C $root config core.autocrlf false
            Save-ComponentTestCommit -Root $root
            if ($Branch -cne 'master') { & git -C $root checkout --quiet -b $Branch }
            return $root
        }
        function Get-TreeState { & git -C $Root status --porcelain=v1 --untracked-files=all }
        function Build-Component { param([string]$Id) (Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId $Id)).status | Should -Be 'passed' }
        function Get-ReportedComponent { param([string]$Id) @((Get-ItlComponentStatusReport).components | Where-Object { $_.componentId -ceq $Id })[0] }
    }

    AfterEach { if ($Root -and (Split-Path -Leaf $Root) -like 'itl макеты проект *') { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }; $Root = $null }

    It 'stores a text exactly as Designer does and stops at a template changed by somebody else' {
        $Root = New-EmbeddingProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        $path = Join-Path $Root "$Page/Ext/Template.txt"
        { Invoke-ItlComponentEmbedding -ComponentId page } | Should -Throw 'ITL_COMPONENT_EMBED_NOT_BUILT:*component-build*'
        Build-Component page
        # A passed build is not a checked 1C page yet.
        $before = Get-ReportedComponent page
        $before.checkStatus | Should -Be 'partial' -Because $before.reason
        $before.reason | Should -Match '-ComponentId page'

        # The content of unknown origin is shown and kept until the user agrees.
        $preview = Invoke-ItlComponentEmbedding -ComponentId page -Preview
        $preview.templates[0].change | Should -Be 'conflict'
        { Invoke-ItlComponentEmbedding -ComponentId page } | Should -Throw 'ITL_COMPONENT_TEMPLATE_CHANGED:*-ReplaceEmbeddedTemplate*'
        Get-TreeState | Should -BeNullOrEmpty
        $result = Invoke-ItlComponentEmbedding -ComponentId page -ReplaceChanged
        $result.written | Should -BeTrue
        [IO.File]::ReadAllBytes($path) | Should -Be (Get-DesignerBytes "<html>`n2`n</html>`n")
        [IO.File]::ReadAllBytes((Join-Path $Root "$($result.replacedCopies)/$Page/Template.txt")) | Should -Be (Get-DesignerBytes "<html>`n1`n</html>`n")

        $saved = (Get-Content -LiteralPath (Join-Path $Root '.agent-1c/project.json') -Raw -Encoding UTF8 | ConvertFrom-Json).components[1].embedded
        $saved.commit | Should -Be ([string](& git -C $Root rev-parse HEAD))
        $saved.sourceIdentityStatus | Should -Be 'exact'
        $saved.files[0].sha256 | Should -Be (Get-FileHash -LiteralPath (Join-Path $Root 'web/page/dist/page.html') -Algorithm SHA256).Hash
        (Get-ReportedComponent page).checkStatus | Should -Be 'passed'
        (Get-ReportedComponent page).embedding.templates[0].state | Should -Be 'recorded'
        (Invoke-ItlComponentEmbedding -ComponentId page).written | Should -BeFalse

        # The next build replaces its own predecessor without questions.
        Write-ComponentTestFile -Path (Join-Path $Root 'web/page/page.html') -Value '<html>3</html>'
        Build-Component page
        (Invoke-ItlComponentEmbedding -ComponentId page).templates[0].change | Should -Be 'updated'
        [IO.File]::WriteAllBytes($path, (Get-DesignerBytes '<html>правка в Конфигураторе</html>'))
        (Get-ReportedComponent page).embedding.templates[0].state | Should -Be 'changed'
        (Get-ReportedComponent page).checkStatus | Should -Be 'partial'
        { Invoke-ItlComponentEmbedding -ComponentId page } | Should -Throw 'ITL_COMPONENT_TEMPLATE_CHANGED:*'
        [IO.File]::ReadAllBytes($path) | Should -Be (Get-DesignerBytes '<html>правка в Конфигураторе</html>')
    }

    It 'renames a versioned template as one object and restores everything when the write fails' {
        $Root = New-EmbeddingProject
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        # The same file is recorded without a question: nothing is lost by it.
        Build-Component engine
        (Invoke-ItlComponentEmbedding -ComponentId engine).templates[0].change | Should -Be 'current'
        Write-ComponentTestFile -Path (Join-Path $Root 'native/VERSION') -Value "0.7.0`n"
        [IO.File]::WriteAllBytes((Join-Path $Root 'native/engine.bin'), [byte[]](2, 13, 10, 0, 254))
        Save-ComponentTestCommit -Root $Root
        Build-Component engine

        $save = ${function:Save-ItlComponentRecord}
        function Save-ItlComponentRecord { throw 'диск переполнен' }
        { Invoke-ItlComponentEmbedding -ComponentId engine } | Should -Throw 'диск переполнен'
        Get-TreeState | Should -BeNullOrEmpty
        Set-Item -Path function:Save-ItlComponentRecord -Value $save

        $result = Invoke-ItlComponentEmbedding -ComponentId engine
        $result.templates[0].previousName | Should -Be $Old
        @($result.mentions) | Should -Be @('src/cf/CommonModules/Движок/Ext/Module.bsl')
        Join-Path $Root "$Common/$Old" | Should -Not -Exist
        Join-Path $Root "$Common/$Old.xml" | Should -Not -Exist
        [IO.File]::ReadAllBytes((Join-Path $Root "$Common/$New/Ext/Template.bin")) | Should -Be ([byte[]](2, 13, 10, 0, 254))
        [IO.File]::ReadAllBytes((Join-Path $Root "$Common/$New.xml")) | Should -Be (Get-DesignerBytes (Get-TemplateXml $New 'AddIn' 'Движок 0.7.0').Replace("`r`n", "`n"))
        [IO.File]::ReadAllBytes((Join-Path $Root 'src/cf/Configuration.xml')) | Should -Be (Get-DesignerBytes "<ChildObjects>`n`t<CommonTemplate>Другой</CommonTemplate>`n`t<CommonTemplate>$New</CommonTemplate>`n</ChildObjects>")
        $state = (Get-ReportedComponent engine).embedding.templates[0]
        $state.state | Should -Be 'recorded'
        $state.version | Should -Be '0.7.0'
    }

    It 'writes only into edited 1C sources of a development branch' {
        $Root = New-EmbeddingProject -Branch master
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        Build-Component page
        { Invoke-ItlComponentEmbedding -ComponentId page -ReplaceChanged } | Should -Throw 'ITL_COMPONENT_EMBED_BRANCH:*new-dev-branch*'
        & git -C $Root checkout --quiet -b itldev/проба
        Set-ComponentTestProject -Root $Root -Change { param($config) $config.components[0] | Add-Member -NotePropertyName sourceMode -NotePropertyValue reference }
        Read-ProjectConfig
        { Invoke-ItlComponentEmbedding -ComponentId page -ReplaceChanged } | Should -Throw 'ITL_COMPONENT_EMBED_OWNER:*'
        @(Get-TreeState | Where-Object { $_ -match 'src/' }) | Should -BeNullOrEmpty
    }

    It 'rejects a declaration with <Case>' -TestCases @(
        @{ Case = 'a missing version file'; Embed = @{ artifact = 'a.zip'; template = 'src/cf/CommonTemplates/Движок_{version}' } }
        @{ Case = 'a path to the file instead of the template'; Embed = @{ artifact = 'a.txt'; template = 'src/cf/CommonTemplates/Страница/Ext/Template.txt' } }
        @{ Case = 'a wildcard artifact'; Embed = @{ artifact = 'dist/*.html'; template = 'src/cf/CommonTemplates/Страница' } }
    ) {
        param($Case, $Embed)
        $Root = New-EmbeddingProject -PageOverride @{ embed = @($Embed) }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        { Get-ItlProjectComponents } | Should -Throw 'ITL_COMPONENT_EMBED_INVALID:*'
    }

    It 'serves the dispatcher contract of component-embed' {
        $Root = New-EmbeddingProject -PageTemplate "<html>`n2`n</html>`n"
        $build = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-build -Arguments @('-ComponentId', 'page')
        $build.exitCode | Should -Be 0 -Because $build.text
        $before = [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json'))
        $preview = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-embed -Arguments @('-ComponentId', 'page', '-ComponentPreview')
        $preview.exitCode | Should -Be 0 -Because $preview.text
        [IO.File]::ReadAllText((Join-Path $Root '.agent-1c/project.json')) | Should -BeExactly $before
        $run = Invoke-ComponentTestAction -HelperPath $HelperPath -Root $Root -Action component-embed -Arguments @('-ComponentId', 'page', '-ReplaceEmbeddedTemplate')
        $run.exitCode | Should -Be 0 -Because $run.text
        $run.status.status | Should -Be 'succeeded'
        @(Get-TreeState) | Should -Be @(' M .agent-1c/project.json')
    }

    It 'keeps every component of one repository on the recorded commit' {
        $Root = New-EmbeddingProject
        $editor = Join-Path $Root 'build/редактор'
        foreach ($name in 'engine/a.txt', 'page/b.txt') { Write-ComponentTestFile -Path (Join-Path $editor $name) -Value '1' }
        & git -C $editor init --quiet -b main
        & git -C $editor config user.email test@example.com
        & git -C $editor config user.name Fixture
        Save-ComponentTestCommit -Root $editor
        Set-ComponentTestProject -Root $Root -Change { param($config)
            foreach ($item in @(@(1, 'page'), @(2, 'engine'))) {
                $config.components[$item[0]] = [pscustomobject]@{ componentId = $item[1]; kind = 'html'; sourceProvider = 'git'; repositoryPath = 'build/редактор'; path = $item[1] }
            }
        }
        . $HelperPath -ProjectRoot $Root -Action help *> $null
        Read-ProjectConfig
        @((Set-ItlComponentCommitPin -ComponentId page).alsoRecorded) | Should -Be @('engine')
        $head = [string](& git -C $editor rev-parse HEAD)
        foreach ($id in 'page', 'engine') { (Resolve-ItlProjectComponent -ComponentId $id).commit | Should -Be $head }
    }
}
