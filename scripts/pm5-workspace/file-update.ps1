$script:Pm5FileUpdateJob = 'http://testserv02.itland.local:8080/job/PM5%20Pilot/job/publish-local-file-update/'
$script:Pm5FileUpdateProduct = 'PM5 КОРП'
$script:Pm5FileUpdateUuid = '1d58d968-3f7f-48e6-b39a-9013b7c0eac1'

function Get-Pm5RegisteredFileBases {
    param([string]$LauncherPath = (Join-Path ([Environment]::GetFolderPath('ApplicationData')) '1C/1CEStart/ibases.v8i'))
    if (-not [IO.File]::Exists($LauncherPath)) { return }
    $name = ''
    foreach ($line in [IO.File]::ReadLines($LauncherPath)) {
        if ($line -match '^\[(.+)\]\s*$') { $name = $Matches[1]; continue }
        if ($name -and $line -match '^Connect\s*=\s*File\s*=\s*"((?:[^"]|"")+)"\s*;?\s*$') {
            $folder = $Matches[1].Replace('""','"')
            if ($folder -match '^[a-zA-Z]:[\\/]' -and [IO.File]::Exists([IO.Path]::Combine($folder,'1Cv8.1CD'))) {
                $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($folder))
                if ($disk.DriveType -notin @([IO.DriveType]::Fixed,[IO.DriveType]::Removable)) { continue }
                [pscustomobject]@{ name=$name; path=$folder }
            }
        }
    }
}

function Set-Pm5FileUpdateProgress {
    param([string]$Path,[string]$Message)
    if ($Path) { Write-Utf8TextAtomic -Path $Path -Value $Message }
}

function Get-Pm5JenkinsFileUpdate {
    param([string]$Destination,[string]$Job = $script:Pm5FileUpdateJob)
    $published = Invoke-RestMethod -Uri ($Job + 'lastSuccessfulBuild/api/json?tree=number,result') -TimeoutSec 20 -MaximumRedirection 0
    $build = [int](Get-StateValue $published 'number' 0)
    if ($build -lt 1 -or (Get-StateValue $published 'result') -cne 'SUCCESS') {
        throw 'В Jenkins пока нет опубликованной сборки для файловых баз.'
    }
    $uri = $Job + $build + '/artifact/local-update-' + $build + '/'
    $description = Join-Path $Destination 'update.json'
    Invoke-WebRequest -Uri ($uri + 'update.json') -UseBasicParsing -TimeoutSec 20 -MaximumRedirection 0 -OutFile $description | Out-Null
    $manifest = Get-Content -LiteralPath $description -Raw -Encoding UTF8 | ConvertFrom-Json
    if ((Get-StateValue $manifest 'schemaVersion') -ne 1 -or (Get-StateValue $manifest 'kind') -cne '1c-file-base-update' -or
        (Get-StateValue $manifest 'build') -ne $build -or (Get-StateValue $manifest 'product') -cne $script:Pm5FileUpdateProduct -or
        (Get-StateValue $manifest 'uuid') -cne $script:Pm5FileUpdateUuid -or (Get-StateValue $manifest 'version') -cnotmatch '^\d+\.\d+\.\d+(?:\.\d+)?$' -or
        (Get-StateValue $manifest 'platform') -cnotmatch '^8\.\d+\.\d+\.\d+$' -or (Get-StateValue $manifest 'sourceCommit') -cnotmatch '^[a-f0-9]{40}$') {
        throw 'Описание комплекта Jenkins не соответствует опубликованной сборке PM5 КОРП.'
    }
    $names = 'configuration.cf','update-main.epf','update-deferred.epf'
    $fileList = $manifest.PSObject.Properties['files']
    $files = @(if ($fileList) { $fileList.Value })
    if ($files.Count -ne $names.Count) { throw 'Комплект PM5 КОРП должен включать CF и две обработки данных.' }
    $paths = foreach ($name in $names) {
        $entries = @($files | Where-Object { (Get-StateValue $_ 'name') -ceq $name })
        if ($entries.Count -ne 1 -or (Get-StateValue $entries[0] 'sha256') -cnotmatch '^[a-f0-9]{64}$' -or
            (Get-StateValue $entries[0] 'bytes') -le 0) { throw ('В описании сборки отсутствует проверенный файл ' + $name + '.') }
        $target = Join-Path $Destination $name
        Invoke-WebRequest -Uri ($uri + $name) -UseBasicParsing -TimeoutSec 900 -MaximumRedirection 0 -OutFile $target | Out-Null
        if ((Get-Item -LiteralPath $target).Length -ne $entries[0].bytes -or
            (Get-FileHash -LiteralPath $target).Hash -ine $entries[0].sha256) { throw ('Не совпадает контрольная сумма файла Jenkins ' + $name + '.') }
        $target
    }
    [pscustomobject]@{ build=$build; url=$Job + $build + '/'; version=$manifest.version; platform=$manifest.platform
        uuid=$manifest.uuid; commit=$manifest.sourceCommit; cf=$paths[0]; handlers=@($paths[1],$paths[2]) }
}

function Get-Pm5FileUpdatePlatform {
    param([string]$Path,[string]$Version)
    if ($Path) {
        $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
        if ($item -and -not $item.PSIsContainer -and $item.Name -ieq '1cv8.exe' -and
            (-not $Version -or $item.Directory.Parent.Name -ceq $Version)) { return $item.FullName }
    }
    $roots = @([Environment]::GetFolderPath('ProgramFiles'),[Environment]::GetFolderPath('ProgramFilesX86')) | Select-Object -Unique
    foreach ($root in $roots | Where-Object { $_ }) {
        $product = Join-Path $root '1cv8'
        if ($Version) {
            $candidate = Join-Path $product ($Version + '/bin/1cv8.exe')
            if ([IO.File]::Exists($candidate)) { return $candidate }
        } else {
            $candidate = Get-ChildItem -LiteralPath $product -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^8\.\d+\.\d+\.\d+$' -and [IO.File]::Exists((Join-Path $_.FullName 'bin/1cv8.exe')) } |
                Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
            if ($candidate) { return (Join-Path $candidate.FullName 'bin/1cv8.exe') }
        }
    }
    if ($Version) { throw ('Установите платформу 1С ' + $Version + ', указанную в сборке Jenkins, и повторите обновление.') }
    throw 'Не найден установленный Конфигуратор 1С. Установите платформу и повторите обновление.'
}

function Read-Pm5FileUpdateConfiguration {
    param([object]$Workspace,[string]$Phase,[string]$Password)
    $folder = Join-Path $Workspace.path $Phase
    [void][IO.Directory]::CreateDirectory($folder)
    $list = Join-Path $folder 'metadata.txt'
    [IO.File]::WriteAllLines($list,[string[]]@('Configuration'),[Text.UTF8Encoding]::new($true))
    Invoke-Pm5Designer $Workspace @('/DumpConfigToFiles',$folder,'-listFile',$list,'-partial','-Format','Hierarchical') (Join-Path $folder 'read.result') -Password $Password
    [xml]$xml = Get-Content -LiteralPath (Join-Path $folder 'Configuration.xml') -Raw -Encoding UTF8
    $configuration = $xml.MetaDataObject.Configuration
    $version = $null
    if (-not $configuration.uuid -or -not [version]::TryParse([string]$configuration.Properties.Version,[ref]$version)) {
        throw 'Конфигуратор не вернул идентификатор и версию конфигурации.'
    }
    [pscustomobject]@{ uuid=[string]$configuration.uuid; version=$version }
}

function Invoke-Pm5FileUpdate {
    param([string]$DatabasePath,[string]$ConfigurationPath,[string]$RuntimeRoot,[string]$PlatformPath,[string]$User,[string]$ProgressPath,[string]$Password)
    if ($DatabasePath -notmatch '^[a-zA-Z]:[\\/]') { throw 'Выберите папку существующей файловой базы 1С на локальном диске Windows.' }
    $selected = Get-Item -LiteralPath $DatabasePath -ErrorAction SilentlyContinue
    if ($selected -and $selected.PSIsContainer) { $selected = Get-Item -LiteralPath (Join-Path $selected.FullName '1Cv8.1CD') -ErrorAction SilentlyContinue }
    if (-not $selected -or $selected.Name -ine '1Cv8.1CD' -or $selected.PSIsContainer -or ($selected.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'В выбранном месте не найден обычный файл 1Cv8.1CD. Выберите папку файловой базы.'
    }
    $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($selected.FullName))
    if ($disk.DriveType -notin @([IO.DriveType]::Fixed,[IO.DriveType]::Removable)) { throw 'Выберите файловую базу на локальном диске Windows.' }
    $source = $selected.FullName
    $id = [guid]::NewGuid().ToString('N')
    $stage = Join-Path $selected.DirectoryName ('.itl-file-update-' + $id)
    $diag = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) ('ITL/file-base-updates/' + $id)
    $nativeStarted = $false
    $inputStream = $null
    $operation = $null
    try {
        $lockPath = Join-Path $selected.DirectoryName '1Cv8.itl-update.lock'
        # Serialize this tool's updates. The separate database handle blocks 1C writers.
        try {
            $operation = [IO.FileStream]::new($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,
                [IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)
        }
        catch [IO.IOException] { throw 'Панель уже обновляет эту базу. Дождитесь окончания и повторите при необходимости.' }
        try { $inputStream = [IO.File]::Open($source,'Open','Read',([IO.FileShare]::Read -bor [IO.FileShare]::Delete)) }
        catch [IO.IOException] { throw 'Файловая база занята. Закройте её в 1С и Конфигураторе и нажмите «Обновить базу» ещё раз.' }
        [void][IO.Directory]::CreateDirectory($stage)
        [void][IO.Directory]::CreateDirectory($diag)
        if ($ConfigurationPath) {
            $cf = Get-Item -LiteralPath $ConfigurationPath -ErrorAction SilentlyContinue
            if (-not $cf -or $cf.PSIsContainer -or $cf.Extension -ine '.cf' -or $cf.Length -eq 0) { throw 'Выберите готовый файл конфигурации .cf.' }
            $localCf = Join-Path $stage 'configuration.cf'
            Copy-Pm5FileBase $cf.FullName $localCf
            $package = [pscustomobject]@{ cf=$localCf; handlers=@(); build=0; platform=''; uuid=''; version=''; commit=''; url='' }
        } else {
            Set-Pm5FileUpdateProgress $ProgressPath 'Загружаю и сверяю комплект из Jenkins…'
            $package = Get-Pm5JenkinsFileUpdate $stage
        }
        $env:PLATFORM_PATH = Get-Pm5FileUpdatePlatform $PlatformPath $package.platform
        . (Join-Path $RuntimeRoot '.agents/skills/1c-workflow/scripts/agent-1c.ps1') -ProjectRoot $diag -Action help *> $null

        Set-Pm5FileUpdateProgress $ProgressPath 'Создаю временную копию базы…'
        $scratch = Join-Path $stage 'ib'
        [void][IO.Directory]::CreateDirectory($scratch)
        $workingFile = Join-Path $scratch '1Cv8.1CD'
        $output = [IO.File]::Open($workingFile,'CreateNew','Write','None')
        try { $inputStream.CopyTo($output,4MB); $output.Flush($true) }
        finally { $output.Dispose() }
        $workspace = [pscustomobject]@{ path=$stage; userName=$User }
        $script:OneCNativeOperationJournal = New-OneCNativeOperationJournal -Resources @([pscustomobject]@{kind='file';path=$scratch})
        $nativeStarted = $true

        Set-Pm5FileUpdateProgress $ProgressPath 'Проверяю конфигурацию базы…'
        try { $before = Read-Pm5FileUpdateConfiguration $workspace 'before' $Password }
        catch {
            $lastLog = Get-ChildItem -LiteralPath (Join-Path $diag 'logs/1c') -Filter '1c-*.log' -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($lastLog -and (Select-String -LiteralPath $lastLog.FullName -Pattern 'Пользователь ИБ не идентифицирован|User is not identified|Неправильное имя пользователя или пароль' -Quiet)) {
                throw '1С не приняла данные для входа. Откройте «Вход в базу…», укажите пользователя с правом обновления и повторите.'
            }
            throw
        }
        if ($package.uuid -and $before.uuid -ine $package.uuid) { throw 'Выбранная база относится к другой конфигурации. Выберите файловую базу PM5 КОРП.' }
        Set-Pm5FileUpdateProgress $ProgressPath 'Загружаю конфигурацию во временную копию…'
        Invoke-Pm5Designer $workspace @('/LoadCfg',$package.cf) (Join-Path $diag 'LoadCfg.result') -Password $Password
        $after = Read-Pm5FileUpdateConfiguration $workspace 'after' $Password
        if ($before.uuid -ine $after.uuid -or ($package.version -and $after.version -ne [version]$package.version) -or $after.version -lt $before.version) {
            throw 'Файл CF относится к другой конфигурации, понижает версию или расходится с описанием Jenkins. Выберите подходящую сборку.'
        }
        Set-Pm5FileUpdateProgress $ProgressPath 'Применяю конфигурацию к базе данных…'
        Invoke-Pm5Designer $workspace @('/UpdateDBCfg','-Dynamic-') (Join-Path $diag 'UpdateDBCfg.result') -Password $Password
        foreach ($handler in $package.handlers) {
            $label = if ([IO.Path]::GetFileName($handler) -ceq 'update-main.epf') { 'Выполняю обновление данных…' } else { 'Выполняю отложенные обработки…' }
            Set-Pm5FileUpdateProgress $ProgressPath $label
            # The PM5 startup flag suppresses application jobs. The update handlers themselves need the platform scheduler.
            $params = @('/Execute',$handler,'/C','ОтключитьЛогикуНачалаРаботыСистемы;РегламентныеЗаданияОтключены')
            Invoke-Enterprise -InfoBaseKind file -InfoBasePath $scratch -User $User -Password $Password -ClientType Thick -TimeoutSeconds 900 -RequireOwnedProcessRelease -EnterpriseArgs $params | Out-Null
        }
        if (-not (Test-OneCNativeOperationJournalReleased -Journal $script:OneCNativeOperationJournal)) { throw '1С ещё не освободила временную копию.' }

        Set-Pm5FileUpdateProgress $ProgressPath 'Сохраняю резервную копию и заменяю базу…'
        $backup = Join-Path $selected.DirectoryName ('1Cv8.before-update-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $id.Substring(0,8) + '.1CD')
        [IO.File]::Replace($workingFile,$source,$backup)
        [pscustomobject]@{ status='updated'; database=$source; backup=$backup; log=$diag; previous=$before.version.ToString()
            version=$after.version.ToString(); build=$package.build; buildUrl=$package.url; commit=$package.commit; dataUpdated=($package.handlers.Count -gt 0) }
    } catch {
        if ([IO.Directory]::Exists($diag)) {
            throw ('Обновление остановлено. ' + $_.Exception.Message + [Environment]::NewLine + 'Журнал: ' + $diag)
        }
        throw
    } finally {
        if ($inputStream) { $inputStream.Dispose() }
        if ($operation) { $operation.Dispose() }
        if ((-not $nativeStarted -or (Test-OneCNativeOperationJournalReleased -Journal $script:OneCNativeOperationJournal)) -and [IO.Directory]::Exists($stage)) {
            try {
                $item = Get-Item -LiteralPath $stage
                if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
                    -not (Get-ChildItem -LiteralPath $stage -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1)) {
                    [IO.Directory]::Delete($stage,$true)
                }
            } catch { Write-Warning ('Временная копия осталась в ' + $stage) }
        }
    }
}
