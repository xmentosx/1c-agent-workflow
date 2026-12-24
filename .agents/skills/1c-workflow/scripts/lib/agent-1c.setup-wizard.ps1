# The setup page asks the same questions as the console wizard and returns the
# same answers. It checks nothing by itself that an existing owner checks.

function Get-ItlSetupKnownBases {
    # File bases from the 1C launcher list of this user, so a path can be picked.
    try {
        $path = Get-LauncherListPath
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
        foreach ($section in @(Get-LauncherSections -Lines @([IO.File]::ReadAllLines($path)))) {
            $connect = [string]$section.values['Connect']
            if ($connect -match '^File="([^"]+)"') { [pscustomobject]@{ name = $section.name; path = $Matches[1] } }
        }
    } catch { Write-Verbose "The 1C base list was not read: $($_.Exception.Message)" }
}

function Get-ItlSetupCatalog {
    # An unavailable catalog never stops a project that does not need it.
    $result = [ordered]@{ projects = @(); message = '' }
    try {
        . Import-ItlProductProjectSetup
        $snapshot = Invoke-Vibecoding1cMcpRegistryOperation -Operation { Read-ItlProductProjectSnapshot }
        $result.projects = @(Get-ItlProductProjectChoices -Snapshot $snapshot | Where-Object { $_.family } | ForEach-Object {
            [ordered]@{ id = $_.id; name = $_.name; productName = $_.productName; parts = @(Get-ItlCatalogProjectParts -Catalog $snapshot.catalog -ProjectId $_.id | ForEach-Object {
                $part = Get-ItlComponentDeclaration -Component $_
                [ordered]@{ id = $part.componentId; name = [string](Get-ItlCatalogField $_ 'displayName' $part.componentId); kind = $part.kind
                    main = Test-ItlComponentOwnsPath -Component $part -ProjectPath (Get-ExportPath); provider = Get-ItlComponentSourceProvider -Component $_
                    needs = @(@($part.dependencies) + @($part.appliesTo) | Select-Object -Unique); unavailable = [string](Get-ItlCatalogField $_ 'unavailableReason' '') }
            }) }
        })
        if ([bool](Get-ItlCatalogField $snapshot 'stale' $false)) { $result.message = 'Каталог сейчас недоступен. Показан последний сохранённый список.' }
    } catch {
        Write-Warning "Catalog: $($_.Exception.Message)" -WarningAction Continue
        $result.message = 'Каталог сейчас недоступен. Можно продолжить без него или закрыть мастер и повторить позже.'
    }
    return $result
}

function Get-ItlSetupConnection {
    # A password that the page only knows about is read here, not sent to it.
    param([Parameter(Mandatory)][object]$Page)

    $kind = [string](Get-StateValue -State $Page -Name 'infoBaseKind' -Default 'file')
    $path = [string](Get-StateValue -State $Page -Name 'sourceInfoBasePath' -Default '')
    if ($kind -ceq 'server') {
        $server = [string](Get-StateValue -State $Page -Name 'sourceServerName' -Default '')
        $name = [string](Get-StateValue -State $Page -Name 'sourceInfoBaseName' -Default '')
        if (-not $server -or -not $name) { throw 'Сначала укажите сервер и имя базы.' }
        $path = "Srvr=`"$server`";Ref=`"$name`";"
    } elseif (-not $path) { throw 'Сначала укажите папку базы.' }
    $saved = $null
    if ($kind -ceq 'file' -and [bool](Get-StateValue -State $Page -Name 'useSaved' -Default $false)) {
        $saved = Read-SourceInfoBaseConnectionSettings -InfoBasePath $path
        if ($null -eq $saved) { throw 'Сохранённый рядом с базой вход больше не читается. Введите пользователя и пароль.' }
    }
    return [pscustomobject]@{
        kind = $kind; path = $path; saved = $saved
        platform = [string](Get-StateValue -State $Page -Name 'platformPath' -Default '')
        user = $(if ($null -ne $saved) { $saved.ibUser } else { [string](Get-StateValue -State $Page -Name 'ibUser' -Default '') })
        password = $(if ($null -ne $saved) { $saved.ibPassword } else { [string](Get-StateValue -State $Page -Name 'ibPassword' -Default '') })
    }
}

function Invoke-ItlSetupWithSettings {
    # Existing owners read the connection from the settings, which are saved only
    # after the last step. Until then they see it for the time of one call.
    param([Parameter(Mandatory)][hashtable]$Values, [Parameter(Mandatory)][scriptblock]$Body)

    $before = @{}
    foreach ($name in $Values.Keys) { $before[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    try {
        foreach ($name in $Values.Keys) { [Environment]::SetEnvironmentVariable($name, [string]$Values[$name], 'Process') }
        & $Body
    } finally {
        foreach ($name in $before.Keys) { [Environment]::SetEnvironmentVariable($name, $before[$name], 'Process') }
    }
}

function Get-ItlSetupBase {
    param([Parameter(Mandatory)][object]$Page)

    $result = [ordered]@{ error = ''; warning = ''; saved = $null; sizeMb = 0; freeMb = 0 }
    $connection = Get-ItlSetupConnection -Page ($Page | Select-Object * -ExcludeProperty useSaved)
    if ($connection.kind -cne 'file') { return $result }
    $file = Join-Path (Resolve-InfoBasePath $connection.path) '1Cv8.1CD'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        $result.error = 'В этой папке нет файловой базы 1С (файла 1Cv8.1CD).'
        return $result
    }
    $result.sizeMb = [int][Math]::Ceiling((Get-Item -LiteralPath $file).Length / 1MB)
    $copy = [string](Get-StateValue -State $Page -Name 'workBasePath' -Default '')
    $drive = [IO.Path]::GetPathRoot($(if ($copy) { Resolve-ProjectPath $copy } else { $script:ProjectRoot }))
    if ($drive -match '^[A-Za-z]:') { $result.freeMb = [long][Math]::Floor([IO.DriveInfo]::new($drive).AvailableFreeSpace / 1MB) }
    $savedPath = Get-SourceInfoBaseConnectionSettingsPath -InfoBasePath $connection.path
    if (Test-Path -LiteralPath $savedPath -PathType Leaf) {
        $saved = Read-SourceInfoBaseConnectionSettings -InfoBasePath $connection.path
        if ($null -eq $saved) { $result.warning = 'Рядом с базой есть файл с сохранённым входом, но прочитать его нельзя. Введите пользователя и пароль.' }
        else { $result.saved = [ordered]@{ ibUser = $saved.ibUser; hasPassword = [bool]$saved.ibPassword; repositoryPath = $saved.repositoryPath } }
    }
    return $result
}

function Get-ItlSetupExtensions {
    param([Parameter(Mandatory)][object]$Page)

    $connection = Get-ItlSetupConnection -Page $Page
    $script:LastLogPath = ''
    try {
        $log = Invoke-ItlSetupWithSettings -Values @{ PLATFORM_PATH = $connection.platform } -Body {
            Invoke-Designer -InfoBaseKind $connection.kind -InfoBasePath $connection.path -User $connection.user -Password $connection.password -DesignerArgs @('/DumpDBCfgList', '-AllExtensions') | Out-Null
            Read-Utf8Text -Path $script:LastLogPath
        }
    } catch {
        # The reader of the page needs what 1C said, not the name of a log file.
        $reason = $(if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath -PathType Leaf)) { (Read-Utf8Text -Path $script:LastLogPath).Trim([char]0xFEFF, "`r", "`n", ' ') })
        if (-not $reason) { throw }
        throw "1С не показала список расширений: $reason Проверьте пользователя и пароль, закройте Конфигуратор этой базы и повторите."
    }
    # One name per line. The test tool installs its own extension, not a user's work.
    return @(([string]$log).TrimStart([char]0xFEFF) -split "`r?`n" | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ -match '^[\p{L}_][\p{L}\p{Nd}_]*$' -and $_ -cne 'VAExtension' })
}

function Assert-ItlSetupLogin {
    # Only a refused login stops the page: a base that is busy right now may
    # still be enough for the chosen work.
    param([Parameter(Mandatory)][object]$Page)

    try { Get-ItlSetupExtensions -Page $Page | Out-Null }
    catch {
        $reason = $_.Exception.Message
        if ($script:LastLogPath -and (Test-Path -LiteralPath $script:LastLogPath -PathType Leaf)) { $reason = (Read-Utf8Text -Path $script:LastLogPath).Trim([char]0xFEFF, "`r", "`n", ' ') }
        if ($reason -match '(?i)идентифи|парол|password|not (identified|authenticated)') { throw "1С не пустила в базу: $($reason.TrimEnd('.')). Вернитесь к шагу с базой и исправьте пользователя или пароль." }
        Write-Warning "Вход в базу не проверен: $reason" -WarningAction Continue
    }
}

function ConvertTo-ItlSetupAnswers {
    param([Parameter(Mandatory)][object]$Page)

    $connection = Get-ItlSetupConnection -Page $Page
    $task = [string](Get-StateValue -State $Page -Name 'task' -Default '')
    if ($task -cnotin @('extension', 'processor', 'report', 'base', 'configuration')) { throw 'Выберите, что будете делать.' }
    if (-not [bool](Get-StateValue -State $Page -Name 'protection' -Default $false)) { throw 'Отключите защиту от опасных действий и поставьте отметку.' }
    $project = [string](Get-StateValue -State $Page -Name 'projectId' -Default '')
    $server = $connection.kind -ceq 'server'
    $storage = $task -ceq 'configuration' -and [bool](Get-StateValue -State $Page -Name 'sourceUsesRepository' -Default $false)
    $repository = $(if ($null -ne $connection.saved -and $connection.saved.repositoryPath) { $connection.saved } else { $Page })
    $answers = [ordered]@{
        agentTarget = [string]$Page.agentTarget; agentTargets = @(@([string]$Page.agentTarget) + @(Get-StateValue -State $Page -Name 'moreAgents' -Default @()) | Select-Object -Unique | ForEach-Object { [string]$_ }); agentModel = $AgentModel.Trim().ToLowerInvariant()
        platformPath = $connection.platform
        catalogMode = $(if ($project) { 'catalog' } else { 'local' }); projectId = $project
        infoBaseKind = $connection.kind; sourceUsesRepository = $storage
        workBase = $(if ($task -ceq 'configuration') { '' } else { [string]$Page.workBase }); workBasePath = [string](Get-StateValue -State $Page -Name 'workBasePath' -Default '')
        sourceInfoBasePath = $(if ($server) { '' } else { Resolve-InfoBasePath $connection.path })
        sourceServerName = $(if ($server) { [string]$Page.sourceServerName } else { '' }); sourceInfoBaseName = $(if ($server) { [string]$Page.sourceInfoBaseName } else { '' })
        ibUser = $connection.user; ibPassword = $connection.password
        repositoryPath = $(if ($storage) { [string]$repository.repositoryPath } else { '' })
        repositoryUser = $(if ($storage) { [string]$repository.repositoryUser } else { '' })
        repositoryPassword = $(if ($storage) { [string]$repository.repositoryPassword } else { '' })
        saveSourceConnectionSettings = -not $server -and $null -eq $connection.saved -and [bool](Get-StateValue -State $Page -Name 'saveSourceConnectionSettings' -Default $false)
        sourceInfoBaseUnsafeActionProtectionMode = 'confirmed'; dependencyMode = 'workflow'
        components = @(@(Get-StateValue -State $Page -Name 'components' -Default @()) | Where-Object { $_ -and $project -and $task -ceq 'configuration' } | ForEach-Object { [string]$_ })
        componentRepositories = @(@(Get-ConfigValueFromObject -Object $Page -Path 'componentRepositories' -Default @()) | Where-Object { $_ -and $task -cin @('configuration', 'extension') })
        vibecoding1cMcpSetupDuringInit = [bool]$project; installVanessaIfMissing = $true
    }
    if ($task -cin @('extension', 'processor', 'report')) {
        $answers.firstWork = [ordered]@{ kind = $task; mode = [string]$Page.workMode; name = [string]$Page.workName; filePath = ([string]$Page.workFile).Trim('"', ' '); componentId = [string]$Page.workId }
        if ($task -ceq 'extension' -and $answers.componentRepositories.Count) { $answers.firstWork.ownRepository = $true }
        Assert-ItlFirstWork -Work ([pscustomobject]$answers.firstWork)
    }
    return [pscustomobject]$answers
}

function Assert-ItlInitRepositories {
    # Storages of the parts besides the main configuration. The own extension of
    # the short path is one of them; the main configuration has its own answers.
    param([Parameter(Mandatory)][object]$Answers, [AllowNull()][object]$Request)

    $work = Get-StateValue -State $Answers -Name 'firstWork' -Default $null
    $known = @(if ($work -and $work.kind -ceq 'extension') { [string]$work.componentId })
    foreach ($component in @(if ($Request) { $Request.components })) {
        $part = Get-ItlComponentDeclaration -Component $component
        if ($part.kind -cin @('onec-extension', 'onec-configuration') -and -not (Test-ItlComponentOwnsPath -Component $part -ProjectPath (Get-ExportPath))) { $known += $part.componentId }
    }
    foreach ($item in @($Answers.componentRepositories)) {
        $id = [string](Get-StateValue -State $item -Name 'componentId' -Default '')
        if (-not $id -or $id -cnotin $known) { throw "ITL_INIT_REPOSITORY: '$id' is not an extension or an additional configuration of this project." }
        foreach ($name in @('repositoryPath', 'repositoryUser')) {
            if (-not [string](Get-StateValue -State $item -Name $name -Default '')) { throw "Хранилище для '$id': укажите адрес и пользователя." }
        }
    }
}

function Save-ItlInitRepositories {
    param([Parameter(Mandatory)][object]$Answers)

    foreach ($item in @($Answers.componentRepositories)) {
        Save-ItlComponentRepository -ComponentId $item.componentId -Path $item.repositoryPath -User $item.repositoryUser -Password (ConvertFrom-OptionalPasswordAnswer ([string](Get-StateValue -State $item -Name 'repositoryPassword' -Default '')))
        Write-Host "Хранилище для '$($item.componentId)' записано. Изменения расширения помещаются из его ветки, второй конфигурации – через Конфигуратор."
    }
}

function Get-ItlInitComponentsRequest {
    # The chosen parts of the catalog project, read from the same published
    # catalog that the binding of the project uses.
    param([Parameter(Mandatory)][object]$Answers)

    if ([string]$Answers.catalogMode -cne 'catalog') { throw 'ITL_INIT_COMPONENTS: components are taken from a catalog project; pass projectId, or declare them later with component-set.' }
    . Import-ItlProductProjectSetup
    $snapshot = Invoke-Vibecoding1cMcpRegistryOperation -Operation { Read-ItlProductProjectSnapshot }
    $parts = @(Get-ItlCatalogProjectParts -Catalog $snapshot.catalog -ProjectId $Answers.projectId)
    return (Resolve-ItlCatalogPartsRequest -Parts $parts -Selected @($Answers.components))
}

function Set-ItlInitComponents {
    param([Parameter(Mandatory)][object]$Request, [AllowEmptyCollection()][string[]]$WithRepository = @())

    $path = Join-Path $script:ProjectRoot '.agent-1c/runtime/init-components.json'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    $components = @($Request.components | Select-Object * -ExcludeProperty unavailableReason)
    $mode = Get-ItlConfigurationSourceMode
    foreach ($component in $components) {
        # Whether the storage is used here was answered on the step of the base.
        $declaration = Get-ItlComponentDeclaration -Component $component
        if ($declaration.kind -ceq 'onec-configuration' -and (Get-ItlComponentSourceProvider -Component $component) -cne 'git' -and (Test-ItlComponentOwnsPath -Component $declaration -ProjectPath (Get-ExportPath))) {
            $component | Add-Member -NotePropertyName sourceProvider -NotePropertyValue $(if (Get-SourceUsesRepository) { 'onec-storage' } else { 'local' }) -Force
        } elseif ($declaration.componentId -cin $WithRepository) { $component | Add-Member -NotePropertyName sourceProvider -NotePropertyValue 'onec-storage' -Force }
    }
    try {
        Write-Utf8Text -Path $path -Value (ConvertTo-Json -InputObject ([ordered]@{ components = $components }) -Depth 64)
        $result = Set-ItlProjectComponentDeclarations -Path $path
        # The answers decide how the configuration is used, not the catalog.
        Set-ItlConfigurationSourceMode -Mode $mode
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    foreach ($item in @($Request.added)) { Write-Host "Добавлена часть '$($item.componentId)': без неё не работает '$($item.neededBy)'." }
    foreach ($step in @($result.preparation | Where-Object { $_.code -cne 'sources-missing' -or $_.nextAction -cnotmatch 'sync-master' })) { Write-Host "- $($step.componentId): $($step.nextAction)" }
}

function Assert-ItlFirstWork {
    param([Parameter(Mandatory)][object]$Work)

    $extensions = @{ extension = '.cfe'; processor = '.epf'; report = '.erf' }
    if ([string]$Work.kind -cnotin @($extensions.Keys) -or [string]$Work.mode -cnotin @('new', 'existing', 'file') -or ($Work.mode -ceq 'existing' -and $Work.kind -cne 'extension')) {
        throw 'ITL_FIRST_WORK_INVALID: use kind extension, processor or report and mode new, file or, for an extension of the base, existing.'
    }
    if ($Work.mode -ceq 'file' -and (-not (Test-Path -LiteralPath ([string]$Work.filePath) -PathType Leaf) -or [IO.Path]::GetExtension([string]$Work.filePath) -ine $extensions[[string]$Work.kind])) {
        throw "Файл '$($Work.filePath)' не найден или это не $($extensions[[string]$Work.kind])."
    }
    if ($Work.kind -ceq 'extension' -or $Work.mode -ceq 'new') { Assert-ExtensionInitName -Name ([string]$Work.name) | Out-Null }
    if (($Work.kind -cne 'extension' -or [bool](Get-StateValue -State $Work -Name 'ownRepository' -Default $false)) -and [string]$Work.componentId -cnotmatch '^[a-z\d][a-z\d-]*$') { throw 'Короткий код: латинские буквы, цифры и дефис.' }
}

function Get-ItlFirstWorkPath { return (Join-Path $script:ProjectRoot '.agent-1c/runtime/first-work.json') }

function Save-ItlFirstWork {
    # Kept until it is done, so a resumed initialization finishes it too.
    param([Parameter(Mandatory)][object]$Work)

    $path = Get-ItlFirstWorkPath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    Write-Utf8Text -Path $path -Value (($Work | ConvertTo-Json) + [Environment]::NewLine)
}

function Invoke-ItlFirstWork {
    # The project is ready by now, so a failure here never undoes it: the reader
    # gets the reason and the one command that finishes the step.
    $path = Get-ItlFirstWorkPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $Work = Read-Utf8Text -Path $path | ConvertFrom-Json
    $isExtension = $Work.kind -ceq 'extension'
    $command = $(if (-not $isExtension) { "init-external-file -ComponentId $($Work.componentId) " + $(if ($Work.mode -ceq 'file') { "-ExternalFilePath `"$($Work.filePath)`"" } else { "-ExternalFileKind $($Work.kind) -ExternalFileName $($Work.name)" }) }
        elseif ($Work.mode -ceq 'existing') { "set-dev-branch-extension -ExtensionName $($Work.name), затем dump-dev-branch-extension" }
        else { "init-dev-branch-extension -ExtensionName $($Work.name) " + $(if ($Work.mode -ceq 'file') { "-ExtensionInitMode Cfe -ExtensionSourcePath `"$($Work.filePath)`"" } else { '-ExtensionInitMode Empty' }) })
    $previousReport = [string]$script:RunUserReport
    try {
        Assert-ItlFirstWork -Work $Work
        if ($isExtension) {
            $script:ExtensionName = [string]$Work.name
            if ($Work.mode -ceq 'existing') { Set-DevBranchExtension; Dump-DevBranchExtension }
            else {
                $script:ExtensionInitMode = $(if ($Work.mode -ceq 'file') { 'Cfe' } else { 'Empty' })
                $script:ExtensionSourcePath = $(if ($Work.mode -ceq 'file') { [string]$Work.filePath } else { '' })
                Init-DevBranchExtension
            }
            $paths = @("src/cfe/$($Work.name)")
            if ([bool](Get-StateValue -State $Work -Name 'ownRepository' -Default $false)) {
                Set-ItlInitComponents -Request ([pscustomobject]@{ added = @(); components = @([pscustomobject][ordered]@{ componentId = [string]$Work.componentId; displayName = [string]$Work.name; kind = 'onec-extension'; path = "src/cfe/$($Work.name)" }) }) -WithRepository @([string]$Work.componentId)
                $paths += ConvertTo-ProjectRelativePath -Path $script:ConfigPath
            }
            $line = "- Расширение '$($Work.name)' готово к доработке: ``src/cfe/$($Work.name)``."
        } else {
            $created = $(if ($Work.mode -ceq 'file') { Initialize-ItlExternalFile -ComponentId $Work.componentId -FilePath $Work.filePath } else { Initialize-ItlExternalFile -ComponentId $Work.componentId -Kind $Work.kind -Name $Work.name })
            $paths = @([string]$created.path, (ConvertTo-ProjectRelativePath -Path $script:ConfigPath))
            $line = "- $(if ($Work.kind -ceq 'report') { 'Отчёт' } else { 'Обработка' }) '$($created.name)' готов$(if ($Work.kind -cne 'report') { 'а' }) к доработке: ``$($created.path)``."
        }
        Invoke-Git (@('add', '--') + $paths)
        Invoke-Git (@('commit', '--quiet', '-m', "feat: start $($Work.kind) $(if ($isExtension) { $Work.name } else { $Work.componentId })", '--') + $paths)
    } catch {
        $line = "- Проект создан и готов к работе, но $(@{ extension = 'расширение'; processor = 'обработка'; report = 'отчёт' }[[string]$Work.kind]) не добавлено: $($_.Exception.Message) После исправления причины выполните действие $command."
    }
    Remove-Item -LiteralPath $path -Force
    Write-Host $line
    Set-RunUserReport -Report ("$previousReport`n$line".Trim())
}

function Read-ItlSetupPageAnswers {
    # Returns $null when the person prefers the console or the page did not open.
    param([string]$Page = 'setup-wizard.html')

    $routes = @{
        '/api/state' = { param($Body, $Session)
            . Import-ItlProductProject
            $client = $(if ($AgentTarget) { $AgentTarget } else { Get-InitAgentTargetDefault })
            [ordered]@{
                projectRoot = $script:ProjectRoot; agentTarget = $client; projectId = [string]$CatalogProjectId
                clients = @(Get-InitAgentTargetChoices -DefaultClient $client | ForEach-Object { [ordered]@{ id = $_ } })
                platforms = @(Find-Installed1CPlatforms | ForEach-Object { [ordered]@{ version = $_.version; path = $_.exePath } })
                bases = @(Get-ItlSetupKnownBases); catalog = Get-ItlSetupCatalog
            } }
        '/api/base' = { param($Body, $Session) Get-ItlSetupBase -Page $Body }
        '/api/extensions' = { param($Body, $Session) [ordered]@{ names = @(Get-ItlSetupExtensions -Page $Body) } }
        '/api/protection' = { param($Body, $Session)
            $connection = Get-ItlSetupConnection -Page $Body
            Invoke-ItlSetupWithSettings -Values @{ PLATFORM_PATH = $connection.platform } -Body {
                Invoke-DesignerInteractive -InfoBasePath $connection.path -InfoBaseKind $connection.kind -User $connection.user -Password $connection.password | Out-Null }
            [ordered]@{ closed = $true } }
        '/api/finish' = { param($Body, $Session)
            $answers = ConvertTo-ItlSetupAnswers -Page $Body
            if ($answers.workBase) {
                Invoke-ItlSetupWithSettings -Values @{ INFOBASE_KIND = $answers.infoBaseKind; SOURCE_INFOBASE_PATH = $answers.sourceInfoBasePath
                    SOURCE_SERVER_NAME = $answers.sourceServerName; SOURCE_INFOBASE_NAME = $answers.sourceInfoBaseName; WORK_BASE = $answers.workBase; WORK_BASE_PATH = $answers.workBasePath
                } -Body { Assert-ItlWorkBaseReady }
            } elseif ($answers.infoBaseKind -ceq 'file') { Assert-InfoBaseAvailable -Kind 'file' -Path $answers.sourceInfoBasePath }
            Invoke-Vibecoding1cMcpRegistryOperation -Operation {
                $checked = Normalize-InitAnswers -Answers $answers
                Assert-InitAnswers -Answers $checked
                Assert-ItlInitRepositories -Answers $checked -Request $(if ($checked.components.Count) { Get-ItlInitComponentsRequest -Answers $checked })
            }
            Assert-ItlSetupLogin -Page $Body
            $Session.value = $answers
            $Session.outcome = 'saved'
            [ordered]@{ ok = $true } }
        '/api/cancel' = { param($Body, $Session) $Session.outcome = 'cancelled'; [ordered]@{ ok = $true } }
    }
    Write-Section 'Мастер проекта'
    try {
        $result = Invoke-ItlLocalPage -Html (Read-ItlLocalPageAsset -Name $Page) -Routes $routes -Open {
            param($Url)
            Write-Host 'Мастер открывается в браузере. Чтобы ответить на вопросы здесь, нажмите K.'
            Write-Host "Если страница не появилась, откройте ссылку: $Url"
            Start-Process -FilePath $Url
        } -OnWait {
            param($Session)
            if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq [ConsoleKey]::K) { $Session.outcome = 'console' }
        }
    } catch {
        Write-Warning "Страница мастера не открылась: $($_.Exception.Message)" -WarningAction Continue
        $result = [pscustomobject]@{ outcome = 'console'; value = $null }
    }
    if ($result.outcome -ceq 'console') {
        Write-Host 'Продолжаем вопросами здесь. Ответы, уже введённые на странице, не переносятся.'
        return $null
    }
    if ($result.outcome -cne 'saved') {
        $script:InitCancelledByDeveloper = $true
        throw "Init canceled by developer: $($result.outcome)."
    }
    return $result.value
}
