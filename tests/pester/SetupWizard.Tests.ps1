Describe 'Setup page of a new project' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestSupport.ps1')
        $context = Initialize-WorkflowPesterContext
        $HelperPath = $context.HelperPath
        $LibRoot = Join-Path (Split-Path -Parent $HelperPath) 'lib'

        # The browser side: runs beside the page, because the page owns this thread.
        $Browser = {
            param($Url, $Script)
            Add-Type -AssemblyName System.Net.Http
            function Send-PageRequest {
                param($Client, [string]$Method, [string]$Target, $Body, [hashtable]$Headers = @{})
                $request = [Net.Http.HttpRequestMessage]::new($Method, $Target)
                if ($null -ne $Body) { $request.Content = [Net.Http.StringContent]::new($Body, [Text.Encoding]::UTF8, 'application/json') }
                foreach ($name in $Headers.Keys) { [void]$request.Headers.TryAddWithoutValidation($name, $Headers[$name]) }
                $response = $Client.SendAsync($request).Result
                [pscustomobject]@{ status = [int]$response.StatusCode; text = $response.Content.ReadAsStringAsync().Result }
            }
            $base = $Url -replace '/\?key.*', ''
            $origin = @{ Origin = $base }
            $person = [Net.Http.HttpClient]::new()
            $stranger = [Net.Http.HttpClient]::new()
            $result = [ordered]@{}
            . ([scriptblock]::Create($Script))
            $result
        }

        function Invoke-PageWithBrowser {
            param([hashtable]$Routes, [string]$Script, [int]$IdleSeconds = 60)
            $state = @{ job = [powershell]::Create(); started = $null }
            try {
                $page = Invoke-ItlLocalPage -Html '<b nonce="{{nonce}}">Мастер</b>' -Routes $Routes -IdleSeconds $IdleSeconds -Open {
                    param($Url)
                    [void]$state.job.AddScript($Browser.ToString()).AddArgument($Url).AddArgument($Script)
                    $state.started = $state.job.BeginInvoke()
                }
                [pscustomobject]@{ page = $page; seen = $state.job.EndInvoke($state.started)[0]; errors = @($state.job.Streams.Error) }
            } finally { $state.job.Dispose() }
        }

        function New-PageAnswers {
            param([hashtable]$Change = @{})
            $page = @{
                task = 'extension'; agentTarget = 'kilocode'; platformPath = 'C:\1cv8\bin\1cv8.exe'; projectId = ''; infoBaseKind = 'file'; sourceInfoBasePath = 'C:\базы моих проверок\база'
                sourceServerName = ''; sourceInfoBaseName = ''; ibUser = 'Аналитик'; ibPassword = 'слово 1'; useSaved = $false; saveSourceConnectionSettings = $false
                sourceUsesRepository = $false; repositoryPath = ''; repositoryUser = ''; repositoryPassword = ''; workBase = 'direct'; workBasePath = ''; protection = $true
                workMode = 'new'; workName = 'МоёРасширение'; workFile = ''; workId = ''
            }
            foreach ($name in $Change.Keys) { $page[$name] = $Change[$name] }
            return [pscustomobject]$page
        }
    }

    It 'serves only the browser that opened the one-time link' {
        . (Join-Path $LibRoot 'agent-1c.local-page.ps1')
        $routes = @{
            '/api/echo' = { param($Body, $Session) [ordered]@{ back = $Body.text } }
            '/api/fail' = { param($Body, $Session) throw 'причина отказа' }
            '/api/save' = { param($Body, $Session) $Session.outcome = 'saved'; $Session.value = $Body; @{ ok = $true } }
        }
        $run = Invoke-PageWithBrowser -Routes $routes -Script @'
$silent = [Net.Sockets.TcpClient]::new('127.0.0.1', ([uri]$base).Port)
$result.withoutKey = (Send-PageRequest $stranger GET "$base/").status
$result.wrongKey = (Send-PageRequest $stranger GET "$base/?key=1").status
$opened = Send-PageRequest $person GET $Url
$result.opened = $opened.status; $result.html = $opened.text
$result.keyAgain = (Send-PageRequest $stranger GET $Url).status
$result.stranger = (Send-PageRequest $stranger POST "$base/api/echo" '{}' $origin).status
$result.noOrigin = (Send-PageRequest $person POST "$base/api/echo" '{}').status
$result.otherOrigin = (Send-PageRequest $person POST "$base/api/echo" '{}' @{ Origin = 'http://evil' }).status
$result.otherHost = (Send-PageRequest $person GET "$base/" $null @{ Host = 'localhost' }).status
$result.unknown = (Send-PageRequest $person POST "$base/api/none" '{}' $origin).status
$result.echo = (Send-PageRequest $person POST "$base/api/echo" '{"text":"путь с пробелом Ж"}' $origin).text
$fail = Send-PageRequest $person POST "$base/api/fail" '{}' $origin
$result.failStatus = $fail.status; $result.fail = $fail.text
$result.save = (Send-PageRequest $person POST "$base/api/save" '{"name":"готово"}' $origin).status
$silent.Close()
'@
        $run.errors | Should -BeNullOrEmpty
        foreach ($refused in 'withoutKey', 'wrongKey', 'keyAgain', 'stranger', 'noOrigin', 'otherOrigin', 'otherHost') { $run.seen[$refused] | Should -Be 403 -Because $refused }
        $run.seen.opened | Should -Be 200
        $run.seen.html | Should -Match 'Мастер'
        $run.seen.html | Should -Not -Match '\{\{nonce\}\}'
        $run.seen.unknown | Should -Be 404
        ($run.seen.echo | ConvertFrom-Json).back | Should -BeExactly 'путь с пробелом Ж'
        $run.seen.failStatus | Should -Be 400
        ($run.seen.fail | ConvertFrom-Json).error | Should -BeExactly 'причина отказа'
        $run.seen.save | Should -Be 200
        $run.page.outcome | Should -BeExactly 'saved'
        $run.page.value.name | Should -BeExactly 'готово'
    }

    It 'gives two pages different ports and closes a page nobody opened' {
        . (Join-Path $LibRoot 'agent-1c.local-page.ps1')
        $script:Links = [Collections.Generic.List[string]]::new()
        $outer = Invoke-ItlLocalPage -Html 'x' -Routes @{} -IdleSeconds 1 -Open {
            param($Url)
            $script:Links.Add($Url)
            $script:Inner = Invoke-ItlLocalPage -Html 'x' -Routes @{} -IdleSeconds 1 -Open { param($Url) $script:Links.Add($Url) }
        }
        $outer.outcome | Should -BeExactly 'not-opened'
        $script:Inner.outcome | Should -BeExactly 'not-opened'
        @($script:Links | ForEach-Object { ([uri]$_).Port } | Select-Object -Unique).Count | Should -Be 2
        { [Net.Sockets.TcpClient]::new('127.0.0.1', ([uri]$script:Links[0]).Port) } | Should -Throw
    }

    It 'turns every choice of the page into the answers of initialization' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl мастер ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        try {
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                $file = Join-Path $root 'готовый отчёт.erf'
                [IO.File]::WriteAllText($file, 'x')

                $answers = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers)
                $answers.workBase | Should -BeExactly 'direct'
                @($answers.agentTargets) | Should -Be @('kilocode')
                @((ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ moreAgents = @('codex', 'kilocode') })).agentTargets) | Should -Be @('kilocode', 'codex')
                $answers.catalogMode | Should -BeExactly 'local'
                $answers.sourceUsesRepository | Should -BeFalse
                $answers.ibPassword | Should -BeExactly 'слово 1'
                $answers.sourceInfoBaseUnsafeActionProtectionMode | Should -BeExactly 'confirmed'
                $answers.firstWork.kind | Should -BeExactly 'extension'
                Assert-InitAnswers -Answers (Normalize-InitAnswers -Answers $answers)
                (Normalize-InitAnswers -Answers $answers).firstWork.name | Should -BeExactly 'МоёРасширение'

                $report = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ task = 'report'; workMode = 'file'; workFile = "`"$file`""; workId = 'ostatki'; workBase = 'copy' })
                $report.firstWork.filePath | Should -BeExactly $file
                $report.workBase | Should -BeExactly 'copy'

                (ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ task = 'base' })).PSObject.Properties['firstWork'] | Should -BeNullOrEmpty

                # The storage belongs to configuration work only.
                $storage = @{ sourceUsesRepository = $true; repositoryPath = 'tcp://хранилище/база'; repositoryUser = 'agent' }
                (ConvertTo-ItlSetupAnswers -Page (New-PageAnswers $storage)).sourceUsesRepository | Should -BeFalse
                $configuration = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers ($storage + @{ task = 'configuration'; infoBaseKind = 'server'; sourceServerName = 'srv'; sourceInfoBaseName = 'pm' }))
                $configuration.workBase | Should -BeExactly ''
                $configuration.repositoryPath | Should -BeExactly 'tcp://хранилище/база'
                $configuration.sourceServerName | Should -BeExactly 'srv'

                foreach ($wrong in @(@{ protection = $false }, @{ task = 'other' }, @{ workName = 'с пробелом' }, @{ task = 'processor'; workId = 'Код' }, @{ task = 'report'; workMode = 'file'; workFile = 'C:\нет.erf'; workId = 'a' }, @{ task = 'report'; workMode = 'existing'; workId = 'a' })) {
                    { ConvertTo-ItlSetupAnswers -Page (New-PageAnswers $wrong) } | Should -Throw -Because ($wrong.Keys -join ',')
                }
            }
        } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'creates the project from the chosen parts of the catalog' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl состав ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{ "schemaVersion": 1, "sourceUsesRepository": false }')
        try {
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                . Import-ItlProductProjectSetup
                Read-ProjectConfig
                $published = '{"products":[{"productId":"pm5","composition":[{"componentId":"pm5","kind":"onec-configuration","path":"src/cf","sourceProvider":"onec-storage"},{"componentId":"core","kind":"service","path":"modules/core"},{"componentId":"editor","kind":"web","path":"modules/editor","dependencies":["core"]},{"componentId":"other","kind":"service","path":"modules/other"},{"componentId":"later","kind":"service","path":"later","unavailableReason":"ещё нет"}]}],"projects":[{"projectId":"dev","productId":"pm5"}]}' | ConvertFrom-Json
                function Read-ItlProductProjectSnapshot { [pscustomobject]@{ stale = $false; catalog = $published } }

                $page = New-PageAnswers @{ task = 'configuration'; projectId = 'dev'; components = @('pm5', 'editor') }
                $answers = ConvertTo-ItlSetupAnswers -Page $page
                @($answers.components) | Should -Be @('pm5', 'editor')
                $local = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers)
                $local.components = @('pm5')
                @((Normalize-InitAnswers -Answers $local).components) | Should -Be @('pm5')
                Set-ItlInitComponents -Request (Get-ItlInitComponentsRequest -Answers $answers) *> $null
                $declared = @((Read-Utf8Text -Path $script:ConfigPath | ConvertFrom-Json).components)
                @($declared.componentId) | Should -Be @('pm5', 'core', 'editor')
                # The person said that this base has no storage.
                $declared[0].sourceProvider | Should -BeExactly 'local'
                Get-SourceUsesRepository | Should -BeFalse
                $before = [IO.File]::ReadAllText($script:ConfigPath)
                Set-ItlInitComponents -Request (Get-ItlInitComponentsRequest -Answers $answers) *> $null
                [IO.File]::ReadAllText($script:ConfigPath) | Should -BeExactly $before

                # A storage of an additional part has its own settings; those of the project stay.
                $published.products[0].composition[2].kind = 'onec-extension'; $published.products[0].composition[2].path = 'src/cfe/Editor'
                Set-DotEnvValues -Values @{ REPOSITORY_PATH = 'tcp://сервер/основное'; REPOSITORY_USER = 'главный' }
                $answers.componentRepositories = @([pscustomobject]@{ componentId = 'editor'; repositoryPath = 'tcp://сервер/мост'; repositoryUser = 'агент'; repositoryPassword = 'слово 7' })
                Assert-ItlInitRepositories -Answers $answers -Request (Get-ItlInitComponentsRequest -Answers $answers)
                Save-ItlInitRepositories -Answers $answers *> $null
                Get-EnvValue -Name 'COMPONENT_EDITOR_REPOSITORY_PATH' | Should -BeExactly 'tcp://сервер/мост'
                Get-EnvValue -Name 'COMPONENT_EDITOR_REPOSITORY_PASSWORD' | Should -BeExactly 'слово 7'
                Get-EnvValue -Name 'REPOSITORY_PATH' | Should -BeExactly 'tcp://сервер/основное'
                (Get-ItlComponentRepositoryKeys -ComponentId 'pm5').user | Should -BeExactly 'REPOSITORY_USER'
                [IO.File]::ReadAllText($script:ConfigPath) | Should -Not -Match 'слово'
                foreach ($wrong in @(@{ componentId = 'pm5'; repositoryPath = 'x'; repositoryUser = 'x' }, @{ componentId = 'editor'; repositoryPath = 'x'; repositoryUser = '' })) {
                    $answers.componentRepositories = @([pscustomobject]$wrong)
                    { Assert-ItlInitRepositories -Answers $answers -Request (Get-ItlInitComponentsRequest -Answers $answers) } | Should -Throw -Because $wrong.componentId
                }
                $extension = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ workId = 'moe'; componentRepositories = @([pscustomobject]@{ componentId = 'moe'; repositoryPath = 'x'; repositoryUser = 'x'; repositoryPassword = 'слово 8' }) })
                $extension.firstWork.ownRepository | Should -BeTrue
                ($extension.firstWork | ConvertTo-Json) | Should -Not -Match 'слово'

                $answers.components = @('later')
                { Get-ItlInitComponentsRequest -Answers $answers } | Should -Throw '*CATALOG_PART_UNAVAILABLE*'
                $answers.catalogMode = 'local'
                { Get-ItlInitComponentsRequest -Answers $answers } | Should -Throw '*ITL_INIT_COMPONENTS*'
                @((ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ projectId = 'dev'; components = @('pm5') })).components).Count | Should -Be 0
            }
        } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'edits the composition of a ready project without holding its lock' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl состав ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root '.agent-1c') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root '.agent-1c/project.json'), '{ "schemaVersion": 1, "components": [ { "componentId": "main", "kind": "onec-configuration", "path": "src/cf" }, { "componentId": "sales", "displayName": "Продажи", "kind": "onec-extension", "path": "src/cfe/Продажи", "appliesTo": ["main"], "sourceProvider": "onec-storage", "version": "3" } ] }')
        [IO.File]::WriteAllText((Join-Path $root '.dev.env'), "COMPONENT_SALES_REPOSITORY_PATH=tcp://сервер/продажи`nCOMPONENT_SALES_REPOSITORY_USER=агент`nCOMPONENT_SALES_REPOSITORY_PASSWORD=слово 5`n")
        try {
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                . (Join-Path $LibRoot 'agent-1c.components-page.ps1')
                Import-DotEnv -Path (Join-Path $root '.dev.env') -Overwrite
                Read-ProjectConfig
                Test-Agent1cActionRequiresLifecycleLock 'component-page' | Should -BeFalse
                # The real helper is another process of the same action.
                function Invoke-ItlComponentHelper {
                    param($HelperAction, $Arguments, $Completed)
                    $HelperAction | Should -BeExactly 'component-set'
                    try { $null = Set-ItlProjectComponentDeclarations -Path $Arguments[1]; [pscustomobject]@{ succeeded = $true; error = '' } }
                    catch { [pscustomobject]@{ succeeded = $false; error = $_.Exception.Message } }
                }
                $state = Get-ItlComponentsPageState
                @($state.parts | ForEach-Object { "$($_.id)|$($_.name)|$($_.main)" }) | Should -Be @('main|main|True', 'sales|Продажи|False')
                $state.parts[1].more.version | Should -BeExactly '3'
                $state.parts[1].storage.saved | Should -BeTrue
                (ConvertTo-Json -InputObject $state -Depth 32) | Should -Not -Match 'слово'

                $page = [pscustomobject]@{
                    request = [pscustomobject]@{ components = @([pscustomobject]@{ componentId = 'core'; kind = 'service'; path = 'ядро' }); remove = @(); expected = $state.revision }
                    repositories = @([pscustomobject]@{ componentId = 'sales'; repositoryPath = 'tcp://сервер/новое'; repositoryUser = 'агент'; repositoryPassword = ''; keepPassword = $true })
                }
                @((Invoke-ItlComponentsPageRequest -Page $page -Preview).changes | ForEach-Object { "$($_.componentId):$($_.change)" }) | Should -Be @('core:added')
                (Get-ItlComponentsPageState).revision | Should -BeExactly $state.revision

                (Invoke-ItlComponentsPageRequest -Page $page).saved | Should -BeTrue
                @(Get-ItlProjectComponents).componentId | Should -Be @('main', 'sales', 'core')
                Get-EnvValue -Name 'COMPONENT_SALES_REPOSITORY_PATH' | Should -BeExactly 'tcp://сервер/новое'
                Get-EnvValue -Name 'COMPONENT_SALES_REPOSITORY_PASSWORD' | Should -BeExactly 'слово 5'

                # The page was opened before the previous save.
                $before = [IO.File]::ReadAllText($script:ConfigPath)
                $page.request.remove = @('core'); $page.request.components = @()
                { Invoke-ItlComponentsPageRequest -Page $page } | Should -Throw '*ITL_COMPONENT_SET_STALE*'
                [IO.File]::ReadAllText($script:ConfigPath) | Should -BeExactly $before
                @(Get-ChildItem -LiteralPath (Join-Path $root '.agent-1c/runtime') -Filter '*.json').Count | Should -Be 0
                foreach ($asset in @('setup-wizard.html', 'components-page.html')) { Read-ItlLocalPageAsset -Name $asset | Should -Not -Match '\{\{(style|common|parts)' }
            }
        } finally {
            foreach ($name in @('PATH', 'USER', 'PASSWORD')) { [Environment]::SetEnvironmentVariable("COMPONENT_SALES_REPOSITORY_$name", $null, 'Process') }
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'offers the login saved beside the base without sending its password to the page' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl мастер ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        try {
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                $base = Join-Path $root 'база данных'
                (Get-ItlSetupBase -Page (New-PageAnswers @{ sourceInfoBasePath = $base })).error | Should -Not -BeNullOrEmpty
                New-Item -ItemType Directory -Path $base | Out-Null
                [IO.File]::WriteAllText((Join-Path $base '1Cv8.1CD'), 'x')
                Save-SourceInfoBaseConnectionSettings -InfoBasePath $base -Answers ([pscustomobject]@{ ibUser = 'Аналитик'; ibPassword = 'тайное слово'; sourceUsesRepository = $false }) | Out-Null

                $seen = Get-ItlSetupBase -Page (New-PageAnswers @{ sourceInfoBasePath = $base; useSaved = $true })
                $seen.error | Should -BeNullOrEmpty
                $seen.saved.ibUser | Should -BeExactly 'Аналитик'
                $seen.saved.hasPassword | Should -BeTrue
                ($seen | ConvertTo-Json -Depth 5) | Should -Not -Match 'тайное'

                $answers = ConvertTo-ItlSetupAnswers -Page (New-PageAnswers @{ sourceInfoBasePath = $base; useSaved = $true; ibUser = ''; ibPassword = '' })
                $answers.ibPassword | Should -BeExactly 'тайное слово'
                $answers.saveSourceConnectionSettings | Should -BeFalse
            }
        } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'lists the extensions of the base for the time of one call' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl мастер ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        try {
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                function Invoke-Designer {
                    param($InfoBaseKind, $InfoBasePath, $User, $Password, $DesignerArgs)
                    $script:Seen = "$env:PLATFORM_PATH|$InfoBasePath|$User|$Password|$($DesignerArgs -join ' ')"
                    $script:LastLogPath = Join-Path $script:ProjectRoot 'список.log'
                    [IO.File]::WriteAllText($script:LastLogPath, "ПробаАналитика`r`nVAExtension`r`nВтороеРасширение`r`n", [Text.UTF8Encoding]::new($true))
                }
                $before = $env:PLATFORM_PATH
                Get-ItlSetupExtensions -Page (New-PageAnswers) | Should -Be @('ПробаАналитика', 'ВтороеРасширение')
                $script:Seen | Should -BeExactly 'C:\1cv8\bin\1cv8.exe|C:\базы моих проверок\база|Аналитик|слово 1|/DumpDBCfgList -AllExtensions'
                $env:PLATFORM_PATH | Should -Be $before

                function Invoke-Designer {
                    $script:LastLogPath = Join-Path $script:ProjectRoot 'отказ.log'
                    [IO.File]::WriteAllText($script:LastLogPath, 'Неправильное имя или пароль', [Text.UTF8Encoding]::new($true))
                    throw '1C Designer failed with exit code 1.'
                }
                { Get-ItlSetupExtensions -Page (New-PageAnswers) } | Should -Throw '*Неправильное имя или пароль*'
                { Assert-ItlSetupLogin -Page (New-PageAnswers) } | Should -Throw '1С не пустила в базу: Неправильное имя или пароль.*'

                function Invoke-Designer {
                    $script:LastLogPath = Join-Path $script:ProjectRoot 'занята.log'
                    [IO.File]::WriteAllText($script:LastLogPath, 'Конфигуратор уже открыт', [Text.UTF8Encoding]::new($true))
                    throw '1C Designer failed with exit code 1.'
                }
                { Assert-ItlSetupLogin -Page (New-PageAnswers) 3>$null } | Should -Not -Throw
            }
        } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'reads the catalog inside the operation of its owner' {
        & {
            . $HelperPath -ProjectRoot $context.RepoRoot -Action help *> $null
            . Import-ItlSetupWizard
            . Import-ItlProductProjectSetup
            function Read-ItlProductProjectSnapshot {
                if (-not (Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue)) { throw 'CATALOG_OPERATION_CONTEXT_REQUIRED' }
                if ($script:CatalogDown) { throw 'CATALOG_REFRESH_UNAVAILABLE' }
                [pscustomobject]@{ stale = $false; catalog = ('{"products":[{"productId":"pm5","name":"PM5","composition":[{"componentId":"pm5","kind":"onec-configuration","path":"src/cf"},{"componentId":"bridge","displayName":"Мост","kind":"onec-extension","path":"src/cfe/Bridge","appliesTo":["pm5"]},{"componentId":"later","path":"later","unavailableReason":"ещё нет"}]}],"projects":[{"projectId":"pm5","productId":"pm5","name":"Разработка"}]}' | ConvertFrom-Json) }
            }
            function Get-ItlProductProjectChoices { [pscustomobject]@{ id = 'pm5'; name = 'Разработка'; productName = 'PM5'; family = 'PM5' }; [pscustomobject]@{ id = 'x'; name = 'x'; productName = 'x'; family = '' } }
            $script:CatalogDown = $false
            $catalog = Get-ItlSetupCatalog
            $catalog.message | Should -BeNullOrEmpty
            @($catalog.projects | ForEach-Object { $_.id }) | Should -Be @('pm5')
            @($catalog.projects[0].parts | ForEach-Object { "$($_.id)|$($_.name)|$($_.needs -join ',')|$($_.unavailable)" }) | Should -Be @('pm5|pm5||', 'bridge|Мост|pm5|', 'later|later||ещё нет')
            $script:CatalogDown = $true
            $catalog = Get-ItlSetupCatalog 3>$null
            $catalog.message | Should -Not -BeNullOrEmpty
            @($catalog.projects).Count | Should -Be 0
        }
    }

    It 'asks in the console when there is no person at the terminal or the page does not open' {
        & {
            . $HelperPath -ProjectRoot $context.RepoRoot -Action help *> $null
            function Read-ItlSetupPageAnswers { throw 'the page must not open' }
            function Test-InteractiveInputAvailable { return $false }
            Start-ItlSetupPage | Should -BeFalse
            function Test-InteractiveInputAvailable { return $true }
            function Read-ItlSetupPageAnswers { return $null }
            Start-ItlSetupPage | Should -BeFalse
            $script:InitWizardProjectRootConfirmed | Should -BeFalse
            function Read-ItlSetupPageAnswers { return [pscustomobject]@{ infoBaseKind = 'server'; platformPath = 'со страницы' } }
            Start-ItlSetupPage | Should -BeTrue
            (Read-InitAnswersFromWizard).platformPath | Should -BeExactly 'со страницы'
        }
    }

    It 'starts the chosen work once and keeps a ready project when that fails' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('itl мастер ' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $root 'src/cfe/МоёРасширение') | Out-Null
        [IO.File]::WriteAllText((Join-Path $root 'src/cfe/МоёРасширение/Configuration.xml'), 'x')
        try {
            foreach ($arguments in @(@('init', '-q', '-b', 'master'), @('config', 'user.email', 'test@example.invalid'), @('config', 'user.name', 'test'))) { & git -C $root @arguments | Out-Null }
            & {
                . $HelperPath -ProjectRoot $root -Action help *> $null
                . Import-ItlSetupWizard
                $script:Started = 0
                function Init-DevBranchExtension { $script:Started++; if ($script:Broken) { throw 'база занята' } }
                $work = [pscustomobject]@{ kind = 'extension'; mode = 'new'; name = 'МоёРасширение'; filePath = ''; componentId = '' }

                $script:Broken = $true
                Save-ItlFirstWork -Work $work
                { Invoke-ItlFirstWork 6>$null } | Should -Not -Throw
                $script:RunUserReport | Should -Match 'база занята'
                $script:RunUserReport | Should -Match '-ExtensionInitMode Empty'

                $script:Broken = $false
                Save-ItlFirstWork -Work $work
                Invoke-ItlFirstWork 6>$null
                Invoke-ItlFirstWork 6>$null
                $script:Started | Should -Be 2
                @(& git -C $root -c core.quotepath=false ls-files) | Should -Contain 'src/cfe/МоёРасширение/Configuration.xml'
            }
        } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
