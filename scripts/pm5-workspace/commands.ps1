. (Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/lib/agent-1c.core.ps1')
# PM5 pilot GitLab workspaces. This file is loaded by the operator's entrypoint.
. (Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/lib/agent-1c.runtime-values.ps1')
function Invoke-Pm5Git {
    param([string]$Path, [string[]]$Arguments, [switch]$AllowExitCodeOne)
    . (Join-Path $PSScriptRoot '../git-path-list.ps1')
    $result = Invoke-RepositoryGit -RepositoryRoot $Path -Arguments (@('-c','core.longpaths=true','-c','core.autocrlf=false') + $Arguments) -AllowFailure
    if ($result.exitCode -and -not ($AllowExitCodeOne -and $result.exitCode -eq 1)) {
        throw ('Git не выполнил операцию ' + $Arguments[0] + ' (код ' + $result.exitCode + '). ' + $result.stderr.Trim())
    }
    if ($result.stderr) { Write-Host $result.stderr.TrimEnd() }
    if ($result.stdout) {
        if ($Arguments -contains '-z') { return $result.stdout }
        $result.stdout.TrimEnd([char[]]@([char]13,[char]10)) -split '\r?\n'
    }
}

function Get-Pm5Workspaces {
    param([string]$Root)
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return }
    foreach ($directory in Get-ChildItem -LiteralPath $Root -Directory) {
        $path = Join-Path $directory.FullName 'workspace.json'
        if (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $workspace = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
            if ($workspace.schema -ne 1 -or $workspace.id -cne $directory.Name -or $workspace.id -cnotmatch '^[a-f0-9]{12}$') { continue }
            $workspace | Add-Member -NotePropertyName path -NotePropertyValue $directory.FullName
            $workspace
        } catch { Write-Warning ('Не удалось прочитать ' + $path + '. ' + $_.Exception.Message) }
    }
}

function Save-Pm5Workspace {
    param([object]$Workspace)
    $target = Join-Path $Workspace.path 'workspace.json'
    $record = [ordered]@{}
    foreach ($p in $Workspace.PSObject.Properties) {
        if ($p.Name -cne 'path') { $record[$p.Name] = $p.Value }
    }
    Write-Utf8TextAtomic -Path $target -Value ($record | ConvertTo-Json -Depth 7)
}


function Get-Pm5RepositoryUrl {
    param([string]$Url)
    $uri = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$uri) -or
        $uri.Scheme -notin @('https','http') -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        $uri.AbsolutePath -cnotmatch '^(/[a-zA-Z0-9_.-]+){2,}\.git$') {
        throw 'Выберите HTTP(S)-адрес проекта GitLab с окончанием .git. Git запрашивает доступ обычным способом.'
    }
    $uri.AbsoluteUri
}

function Get-Pm5GitLabPage {
    param([object]$Workspace,[switch]$NewMergeRequest)
    $project = (Get-Pm5RepositoryUrl $Workspace.origin) -replace '\.git$',''
    if ($NewMergeRequest) {
        return $project + '/-/merge_requests/new?merge_request%5Bsource_branch%5D=' + [Uri]::EscapeDataString($Workspace.branch)
    }
    $project
}

function Show-Pm5ConfigurationDiff {
    param([object]$Workspace)
    $root = Assert-Pm5Repository $Workspace
    $arguments = @('--no-pager','diff','--no-color','--no-ext-diff')
    Invoke-Pm5Git $root ($arguments + @('HEAD','--','src/cf'))
    . (Join-Path $PSScriptRoot '../git-path-list.ps1')
    $untracked = Get-RepositoryGitPathList -RepositoryRoot $root -Arguments @('-c','core.longpaths=true','ls-files','--others','--exclude-standard','-z','--','src/cf')
    foreach ($path in $untracked) {
        Invoke-Pm5Git $root ($arguments + @('--no-index','--','/dev/null',$path)) -AllowExitCodeOne
    }
}

function Copy-Pm5FileBase {
    param([string]$Source,[string]$Destination)
    $input = [IO.File]::Open($Source,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $output = [IO.File]::Open($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try { $input.CopyTo($output,4MB); $output.Flush($true) }
        finally { $output.Dispose() }
    } finally { $input.Dispose() }
}

function Get-Pm5NativeTree {
    param([string]$Root)
    $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $fileHashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($file in Get-ChildItem -LiteralPath $Root -File -Recurse -Force) {
            $relative = $file.FullName.Substring($prefix.Length)
            if ($relative -ceq 'ConfigDumpInfo.xml') { continue }
            $stream = [IO.File]::OpenRead($file.FullName)
            try { $fileHashes.Add($relative,[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','')) }
            finally { $stream.Dispose() }
        }
    } finally { $sha.Dispose() }
    ,$fileHashes
}

function Get-Pm5ChangedFiles {
    param([object]$Before,[object]$After)
    foreach ($entry in $After.GetEnumerator()) {
        if (-not $Before.ContainsKey($entry.Key) -or $Before[$entry.Key] -cne $entry.Value) { $entry.Key }
    }
    foreach ($path in $Before.Keys) { if (-not $After.ContainsKey($path)) { $path } }
}

function Test-Pm5WorkspaceBusy {
    param([string]$Path)
    $lockPath = Join-Path $Path 'operation.lock'
    try {
        $reader = [IO.File]::Open($lockPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
        $reader.Dispose()
        $false
    } catch [IO.FileNotFoundException] {
        $false
    } catch [IO.IOException] {
        if (($_.Exception.HResult -band 0xffff) -notin @(32,33)) { throw }
        $true
    }
}

function Get-Pm5WorkspaceStatus {
    param([object]$Workspace)
    $gitRoot = Join-Path $Workspace.path 'src'
    $head = $null
    $branch = $Workspace.branch
    $dirty = $false
    if (Test-Path -LiteralPath (Join-Path $gitRoot '.git')) {
        $head = Invoke-Pm5Git $gitRoot @('rev-parse','--verify','--quiet','HEAD') -AllowExitCodeOne:($Workspace.phase -eq 'preparing')
        if ($head) { $branch = Invoke-Pm5Git $gitRoot @('branch','--show-current') }
        # Only the presence of output is used. Path lists come from -z.
        $dirty = [bool](Invoke-Pm5Git $gitRoot @('status','--porcelain','-z'))
    }
    $installed = $null
    try { $installed = Invoke-Pm5Git $Workspace.workflowRoot @('rev-parse','HEAD') }
    catch { $installed = 'недоступно' }
    [pscustomobject]@{
        id=$Workspace.id; project=$Workspace.name; directory=$Workspace.path; repository=$gitRoot
        branch=$branch; infobase=(Join-Path $Workspace.path 'ib')
        installedWorkflow=$installed; pinnedWorkflow=$Workspace.workflowPin
        head=$head; loadedSha=$Workspace.loadedSha; dirty=$dirty; phase=$Workspace.phase
        busy=(Test-Pm5WorkspaceBusy $Workspace.path); lastError=$Workspace.lastError
        migrationBaseline=(Get-StateValue (Get-StateValue $Workspace 'migrationReview') 'baseline')
        migrationBackup=(Get-StateValue $Workspace 'migrationBackup')
    }
}

function Assert-Pm5Repository {
    param([object]$Workspace,[switch]$Clean)
    $root = Join-Path $Workspace.path 'src'
    $branch = Invoke-Pm5Git $root @('branch','--show-current')
    $origin = Invoke-Pm5Git $root @('remote','get-url','origin')
    if ($branch -cne $Workspace.branch -or $origin -cne $Workspace.origin) {
        throw 'Рабочая ветка или адрес GitLab отличаются от регистрации. Верните указанную ветку и origin.'
    }
    if ($Clean -and (Invoke-Pm5Git $root @('status','--porcelain','-z'))) {
        throw 'В рабочем дереве есть изменения. Зафиксируйте их или сохраните через Git перед этой операцией.'
    }
    $root
}

function Invoke-Pm5Designer {
    param([object]$Workspace,[string[]]$Arguments,[string]$Result,[string]$Password)
    if ($Result) { $Arguments += @('/DumpResult',$Result) }
    Invoke-Designer -InfoBasePath (Join-Path $Workspace.path 'ib') -InfoBaseKind file -User $Workspace.userName -Password $Password -DesignerArgs $Arguments | Out-Null
    if ($Result -and ((Get-Content -Raw -LiteralPath $Result).Trim() -cne '0')) {
        throw ('Конфигуратор вернул ошибку на шаге ' + $Arguments[0] + '. См. ' + $Result)
    }
}

function Export-Pm5NativeTree {
    param([object]$Workspace,[string]$Path)
    [void][IO.Directory]::CreateDirectory($Path)
    Invoke-Pm5Designer $Workspace @('/DumpConfigToFiles',$Path,'-Format','Hierarchical')
    foreach ($name in @('Configuration.xml','ConfigDumpInfo.xml')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path $name) -PathType Leaf)) { throw ('В нативной выгрузке отсутствует ' + $name) }
    }
}

function Remove-Pm5ProducedTree {
    param([object]$Workspace,[string]$Relative)
    if ($Relative -cnotmatch '^(load-[a-f0-9]{32}/(before|baseline)|export-[a-f0-9]{32}/(backup-src|native)|migration-[a-f0-9]{32}/(candidate|baseline|native-baseline|ib))$') { return }
    $root = [IO.Path]::GetFullPath($Workspace.path).TrimEnd('\') + '\'
    $path = [IO.Path]::GetFullPath((Join-Path $root $Relative))
    if (-not $path.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or -not [IO.Directory]::Exists($path)) { return }
    try {
        $items = @(Get-Item -LiteralPath $path) + @(Get-ChildItem -LiteralPath $path -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1)
        if ($items | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) { return }
        [IO.Directory]::Delete($path,$true)
    } catch { Write-Warning ('Промежуточные файлы сохранены в ' + $path + '. ' + $_.Exception.Message) }
}

function Invoke-Pm5ConfigurationLoad {
    param([object]$Workspace,[switch]$Initial,[switch]$Migration)
    $repo = Assert-Pm5Repository $Workspace -Clean
    $head = Invoke-Pm5Git $repo @('rev-parse','HEAD')
    $tree = Join-Path $repo 'src/cf'
    if (-not (Test-Path -LiteralPath (Join-Path $tree 'Configuration.xml') -PathType Leaf)) { throw 'В Git отсутствует src/cf/Configuration.xml.' }
    $run = Join-Path $Workspace.path ('load-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($run)
    $database = Join-Path $Workspace.path 'ib/1Cv8.1CD'
    if (-not $Initial) {
        Sync-Pm5ExportedCommit $Workspace $repo
        if (-not $Workspace.baseline) { throw 'Не найдена контрольная выгрузка. Подготовьте или восстановите рабочую ИБ.' }
        Write-Host 'Проверяю наличие правок в рабочей ИБ.'
        $before = Join-Path $run 'before'
        Export-Pm5NativeTree $Workspace $before
        $baseline = Join-Path $Workspace.path $Workspace.baseline
        if (@(Get-Pm5ChangedFiles (Get-Pm5NativeTree $baseline) (Get-Pm5NativeTree $before)).Count) {
            throw ('В ИБ есть правки. Сохраните их перед загрузкой. Выгрузка находится в ' + $before)
        }
        Copy-Pm5FileBase $database (Join-Path $run 'backup.1CD')
    }
    if ($Migration -and -not [IO.File]::Exists((Join-Path $Workspace.path 'legacy-backup/1Cv8.1CD'))) {
        throw 'Не найдена сохранённая копия старой ИБ. Повторите подготовку переноса.'
    }
    $Workspace.phase = 'loading'
    $Workspace.pending = [IO.Path]::GetFileName($run)
    Save-Pm5Workspace $Workspace
    if ($Migration) {
        Invoke-Pm5Designer $Workspace @('/ConfigurationRepositoryUnbindCfg','-force') (Join-Path $run 'Unbind.result')
    }
    Write-Host ('Загружаю ' + $head.Substring(0,8) + ' в рабочую ИБ.')
    Invoke-Pm5Designer $Workspace @('/LoadConfigFromFiles',$tree,'-Format','Hierarchical') (Join-Path $run 'LoadConfig.result')
    Invoke-Pm5Designer $Workspace @('/UpdateDBCfg','-Dynamic-') (Join-Path $run 'UpdateDB.result')
    if ($Workspace.updateHandler -or $Workspace.deferredHandler) {
        foreach ($handler in @($Workspace.updateHandler,$Workspace.deferredHandler) | Where-Object { $_ }) {
            Invoke-Enterprise -InfoBaseKind file -InfoBasePath (Join-Path $Workspace.path 'ib') -User $Workspace.userName -Password '' -ClientType Thick -TimeoutSeconds 900 -RequireOwnedProcessRelease -EnterpriseArgs @('/AllowExecuteScheduledJobs','-Off','/Execute',$handler,'/C','ОтключитьЛогикуНачалаРаботыСистемы;РегламентныеЗаданияОтключены') | Out-Null
        }
    }
    $newBaseline = Join-Path $run 'baseline'
    Export-Pm5NativeTree $Workspace $newBaseline
    if (-not (Test-OneCNativeOperationJournalReleased -Journal $script:OneCNativeOperationJournal)) { throw '1С ещё не освободила рабочую ИБ.' }
    if ((Invoke-Pm5Git $repo @('rev-parse','HEAD')) -cne $head -or (Invoke-Pm5Git $repo @('status','--porcelain','-z'))) {
        throw 'Дерево Git изменилось во время загрузки. Воспользуйтесь восстановлением или разверните отдельную копию.'
    }
    $previousBaseline = $Workspace.baseline
    $Workspace.baseline = [IO.Path]::GetFileName($run) + '/baseline'
    $Workspace.exportedFingerprint = ''
    $Workspace.exportedBaseline = ''
    $Workspace.loadedSha = $head
    $Workspace.phase = 'ready'
    $Workspace.pending = ''
    $Workspace.lastError = ''
    Save-Pm5Workspace $Workspace
    if (-not $Initial) {
        Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/before')
        Remove-Pm5ProducedTree $Workspace $previousBaseline
        try { [IO.File]::Delete((Join-Path $run 'backup.1CD')) }
        catch { Write-Warning ('Резервная копия осталась в ' + $run) }
    }
    Write-Host ('Загрузка подтверждена. Исходный SHA ИБ ' + $head.Substring(0,8) + '.')
}

function Publish-Pm5NativeChanges {
    param([object]$Workspace)
    $repo = Assert-Pm5Repository $Workspace -Clean
    $head = Invoke-Pm5Git $repo @('rev-parse','HEAD')
    if (-not $Workspace.loadedSha -or -not $Workspace.baseline) { throw 'В рабочую ИБ ещё не загружена отслеживаемая ревизия.' }
    $run = Join-Path $Workspace.path ('export-' + [Guid]::NewGuid().ToString('N'))
    $fresh = Join-Path $run 'native'
    Export-Pm5NativeTree $Workspace $fresh
    $oldFiles = Get-Pm5NativeTree (Join-Path $Workspace.path $Workspace.baseline)
    $newFiles = Get-Pm5NativeTree $fresh
    $changes = @(Get-Pm5ChangedFiles $oldFiles $newFiles)
    if (-not $changes.Count) { Write-Host 'В ИБ нет изменений относительно последней загрузки.'; return }
    $null = Assert-Pm5Repository $Workspace -Clean
    $loadedTree = Invoke-Pm5Git $repo @('rev-parse',($Workspace.loadedSha + ':src/cf'))
    $currentTree = Invoke-Pm5Git $repo @('rev-parse',($head + ':src/cf'))
    if ($loadedTree -cne $currentTree) {
        throw ('XML в Git изменился после загрузки. Правки ИБ сохранены отдельно в ' + $fresh + '. Сверьте их с ревизией ' + $Workspace.loadedSha + ' перед объединением.')
    }
    $target = Join-Path $repo 'src/cf'
    $targetInfo = Get-Item -LiteralPath $target -ErrorAction Stop
    if (($targetInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $target -Force -Recurse -Attributes ReparsePoint | Select-Object -First 1)) {
        throw ('XML-дерево содержит переадресованные пути. Выгрузка сохранена в ' + $fresh)
    }
    $staged = Join-Path $run 'stage'
    Copy-Item -LiteralPath $target -Destination $staged -Recurse -Force
    foreach ($relative in $changes + 'ConfigDumpInfo.xml') {
        $from = Join-Path $fresh $relative
        $to = Join-Path $staged $relative
        if ([IO.File]::Exists($from)) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy($from,$to,$true)
        } else { [IO.File]::Delete($to) }
    }
    $fingerprint = Get-Pm5SourceFingerprint $staged
    $null = Assert-Pm5Repository $Workspace -Clean
    if ((Invoke-Pm5Git $repo @('rev-parse','HEAD')) -cne $head) {
        throw ('HEAD изменился во время выгрузки. Нативный XML сохранён в ' + $fresh)
    }
    $before = Join-Path $run 'backup-src'
    $Workspace.phase = 'exporting'
    $Workspace.pending = [IO.Path]::GetFileName($run)
    Save-Pm5Workspace $Workspace
    [IO.Directory]::Move($target,$before)
    try { [IO.Directory]::Move($staged,$target) }
    catch {
        [IO.Directory]::Move($before,$target)
        $Workspace.phase = 'ready'
        $Workspace.pending = ''
        Save-Pm5Workspace $Workspace
        throw
    }
    $Workspace.phase = 'ready'
    $Workspace.pending = ''
    $Workspace.exportedFingerprint = $fingerprint
    $Workspace.exportedBaseline = [IO.Path]::GetFileName($run) + '/native'
    Save-Pm5Workspace $Workspace
    Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/backup-src')
    Write-Host ('В рабочее дерево выгружено файлов с изменениями: ' + $changes.Count)
    Invoke-Pm5Git $repo @('diff','--stat','--','src/cf')
}

function Restore-Pm5Workspace {
    param([object]$Workspace)
    $relative = $Workspace.pending
    if ($relative -cnotmatch '^(load|export)-[a-f0-9]{32}$') { throw 'Для этого проекта нет незавершённой операции с резервной копией.' }
    $run = Join-Path $Workspace.path $relative
    $migration = $Workspace.phase -ceq 'loading' -and -not $Workspace.loadedSha -and (Get-StateValue $Workspace 'migrationReview')
    if ($Workspace.phase -ceq 'loading') {
        $backup = if ($migration) {
            Join-Path $Workspace.path 'legacy-backup/1Cv8.1CD'
        } else { Join-Path $run 'backup.1CD' }
        if (-not [IO.File]::Exists($backup)) { throw 'Исходная установка прервалась. Создайте новый локальный проект из исходной ИБ.' }
        $database = Join-Path $Workspace.path 'ib/1Cv8.1CD'
        $replacement = Join-Path (Split-Path -Parent $database) ('restore-' + [Guid]::NewGuid().ToString('N') + '.1CD')
        Copy-Pm5FileBase $backup $replacement
        [IO.File]::Replace($replacement,$database,(Join-Path $run ('interrupted-' + [Guid]::NewGuid().ToString('N') + '.1CD')))
    } elseif ($Workspace.phase -ceq 'exporting') {
        $target = Join-Path $Workspace.path 'src/src/cf'
        $backup = Join-Path $run 'backup-src'
        if ([IO.Directory]::Exists($backup)) {
            if ([IO.Directory]::Exists($target)) { [IO.Directory]::Move($target,(Join-Path $run ('interrupted-' + [Guid]::NewGuid().ToString('N')))) }
            [IO.Directory]::Move($backup,$target)
        } elseif (-not [IO.Directory]::Exists($target)) { throw 'Не найдены ни рабочий XML, ни резервная копия.' }
    } else { throw 'Эта операция не требует восстановления.' }
    $Workspace.phase = if ($migration) { 'migration-review' } else { 'ready' }
    $Workspace.pending = ''
    $Workspace.lastError = ''
    Save-Pm5Workspace $Workspace
    Write-Host 'Локальный проект восстановлен.'
}

function Get-Pm5SourceFingerprint {
    param([string]$Root)
    $hashes = Get-Pm5NativeTree $Root
    $paths = [string[]]@($hashes.Keys)
    [Array]::Sort($paths,[StringComparer]::Ordinal)
    $lines = foreach ($path in $paths) { $path + [char]0 + $hashes[$path] }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($lines -join [char]10)))).Replace('-','') }
    finally { $sha.Dispose() }
}

function Sync-Pm5ExportedCommit {
    param([object]$Workspace,[string]$Repository)
    if (-not $Workspace.exportedFingerprint) { return }
    $current = Get-Pm5SourceFingerprint (Join-Path $Repository 'src/cf')
    if ($current -cne $Workspace.exportedFingerprint) { return }
    $Workspace.loadedSha = Invoke-Pm5Git $Repository @('rev-parse','HEAD')
    $previousBaseline = $Workspace.baseline
    $Workspace.baseline = $Workspace.exportedBaseline
    $Workspace.exportedFingerprint = ''
    $Workspace.exportedBaseline = ''
    Save-Pm5Workspace $Workspace
    Remove-Pm5ProducedTree $Workspace $previousBaseline
}

function New-Pm5WorkspaceRecord {
    param([object]$Request)
    if (-not [IO.Path]::IsPathRooted($Request.root)) { throw 'Укажите абсолютный каталог локальных проектов.' }
    $name = $Request.name.Trim()
    if (-not $name) { throw 'Укажите название проекта.' }
    $origin = Get-Pm5RepositoryUrl $Request.origin
    $branch = $Request.branch.Trim()
    if ($branch -notmatch '^[a-zA-Z0-9][a-zA-Z0-9/_\.-]+$' -or $branch -in @('master','main','develop')) {
        throw 'Укажите отдельную рабочую ветку, например codex/pm5-test.'
    }
    & git check-ref-format --branch $branch | Out-Null
    if ($LASTEXITCODE) { throw 'Имя рабочей ветки недопустимо в Git.' }
    $workflow = (Resolve-Path -LiteralPath $Request.workflow).ProviderPath
    $platform = (Resolve-Path -LiteralPath $Request.platform).ProviderPath
    if (-not [IO.File]::Exists($platform) -or [IO.Path]::GetFileName($platform) -ine '1cv8.exe') {
        throw 'Укажите исполняемый файл Конфигуратора 1cv8.exe.'
    }
    if (-not [IO.File]::Exists((Join-Path $workflow '.agents/skills/1c-workflow/scripts/agent-1c.ps1'))) {
        throw 'В выбранном каталоге отсутствует комплект ITL Workflow.'
    }
    $revision = Invoke-Pm5Git $workflow @('rev-parse','HEAD')
    if ($revision -cne $Request.pin -or $revision -cnotmatch '^[a-f0-9]{40}$') {
        throw 'Версия комплекта ITL отличается от закреплённого SHA.'
    }
    $catalog = $null
    if ($Request.catalog) { $catalog = Get-Content -Raw -Encoding UTF8 -LiteralPath $Request.catalog | ConvertFrom-Json }
    if ($catalog -and ($catalog.origin -cne $origin -or $catalog.workflowPin -cne $revision)) {
        throw 'Каталог снимков относится к другому проекту или закреплению ITL.'
    }
    $reference = $Request.source
    $seedDate = ''
    $seedVersion = ''
    if ($Request.sourceKind -in @('Demo','Test')) {
        if (-not $catalog) { throw 'Для выбора демобазы или тестовой базы укажите каталог снимков проекта.' }
        $entry = if ($Request.sourceKind -eq 'Demo') { $catalog.demo } else { $catalog.test }
        if (-not $entry.path -or -not $entry.date -or -not $entry.version) { throw 'Каталог снимков не содержит пути, даты и версии выбранной базы.' }
        $reference = $entry.path
        $seedDate = $entry.date
        $seedVersion = $entry.version
    }
    if (-not $reference) { throw 'Укажите исходную файловую ИБ или файл DT.' }
    $reference = (Resolve-Path -LiteralPath $reference).ProviderPath
    if ($Request.sourceKind -ceq 'Dt' -and [IO.Path]::GetExtension($reference) -ine '.dt') {
        throw 'Для источника DT выберите файл с расширением .dt.'
    }
    if ($Request.sourceKind -ceq 'File' -and -not [IO.Directory]::Exists($reference)) {
        throw 'Для источника «Файловая ИБ» выберите папку базы.'
    }
    if (-not [IO.Directory]::Exists($reference) -and [IO.Path]::GetExtension($reference) -ine '.dt') {
        throw 'Источник должен быть папкой файловой ИБ или файлом DT.'
    }
    $handlers = foreach ($handler in @($catalog.updateHandler,$catalog.deferredHandler)) {
        if ($handler) {
            $resolved = (Resolve-Path -LiteralPath $handler).ProviderPath
            if (-not [IO.File]::Exists($resolved) -or [IO.Path]::GetExtension($resolved) -ine '.epf') { throw 'Обработчик обновления должен быть файлом EPF.' }
            $resolved
        } else { '' }
    }
    $id = [Guid]::NewGuid().ToString('N').Substring(0,12)
    $workspacePath = Join-Path ([IO.Path]::GetFullPath($Request.root)) $id
    if ([IO.Directory]::Exists($workspacePath)) { throw 'Каталог проекта уже существует.' }
    [void][IO.Directory]::CreateDirectory($workspacePath)
    [pscustomobject]@{
        schema=1; id=$id; path=$workspacePath; name=$name; origin=$origin; branch=$branch
        userName=$Request.userName; sourceKind=$Request.sourceKind; seed=$reference; seedDate=$seedDate; seedVersion=$seedVersion
        workflowRoot=$workflow; workflowRevision=$revision; workflowPin=$Request.pin; platform=$platform
        updateHandler=$handlers[0]; deferredHandler=$handlers[1]
        phase='preparing'; loadedSha=''; baseline=''; pending=''; lastError=''; exportedFingerprint=''; exportedBaseline=''
        migrationReview=$null; migrationBackup=''
    }
}

function Initialize-Pm5Workspace {
    param([object]$Workspace,[switch]$Migration)
    $repo = Join-Path $Workspace.path 'src'
    [void][IO.Directory]::CreateDirectory($repo)
    Invoke-Pm5Git $repo @('init') | Out-Null
    Invoke-Pm5Git $repo @('remote','add','origin',$Workspace.origin) | Out-Null
    Write-Host 'Получаю master проекта из GitLab.'
    Invoke-Pm5Git $repo @('fetch','--no-tags','origin','+refs/heads/master:refs/remotes/origin/master') | Out-Null
    $start = Invoke-Pm5Git $repo @('rev-parse','refs/remotes/origin/master')
    $existing = Invoke-Pm5Git $repo @('ls-remote','--heads','origin',('refs/heads/' + $Workspace.branch))
    if ($existing) {
        if ($Migration) { throw 'Для переноса выберите новую ветку GitLab от master.' }
        Invoke-Pm5Git $repo @('fetch','--no-tags','origin',('refs/heads/' + $Workspace.branch)) | Out-Null
        $start = Invoke-Pm5Git $repo @('rev-parse','FETCH_HEAD')
    }
    Invoke-Pm5Git $repo @('switch','--no-track','-c',$Workspace.branch,$start) | Out-Null
    $base = Join-Path $Workspace.path 'ib'
    if ([IO.Directory]::Exists($Workspace.seed)) {
        [void][IO.Directory]::CreateDirectory($base)
        Copy-Pm5FileBase (Join-Path $Workspace.seed '1Cv8.1CD') (Join-Path $base '1Cv8.1CD')
    } else {
        $resource = [pscustomobject]@{kind='file';path=$base}
        Invoke-VanessaBuildOwnedNative -FilePath $Workspace.platform -Arguments @(
            'CREATEINFOBASE',(New-FileInfoBaseConnectionString -Path $base),'/DisableStartupDialogs','/Out',(Join-Path $Workspace.path 'create.log')
        ) -Bases @($resource) -Purpose 'pm5-workspace-create' -CreateInfoBase -TimeoutSeconds 300 | Out-Null
        $restoreResult = Join-Path $Workspace.path 'RestoreIB.result'
        Invoke-Designer -InfoBasePath $base -InfoBaseKind file -User '' -Password '' -DesignerArgs @('/RestoreIB',$Workspace.seed,'/DumpResult',$restoreResult) | Out-Null
        if ((Get-Content -Raw -LiteralPath $restoreResult).Trim() -cne '0') { throw ('Восстановление DT завершилось ошибкой. См. ' + $restoreResult) }
    }
    if ($Migration) {
        Initialize-Pm5LegacyReview $Workspace
    } else {
        Invoke-Pm5ConfigurationLoad $Workspace -Initial
    }
}

function Receive-Pm5Workspace {
    param([object]$Workspace)
    $repo = Assert-Pm5Repository $Workspace -Clean
    Sync-Pm5ExportedCommit $Workspace $repo
    $ref = 'refs/heads/' + $Workspace.branch
    $upstream = if (Invoke-Pm5Git $repo @('ls-remote','--heads','origin',$ref)) { $ref } else { 'refs/heads/master' }
    Invoke-Pm5Git $repo @('fetch','--no-tags','origin',$upstream) | Out-Null
    Invoke-Pm5Git $repo @('merge','--ff-only','FETCH_HEAD')
}

function Commit-Pm5Workspace {
    param([object]$Workspace,[string]$Message)
    if (-not $Message.Trim()) { throw 'Введите сообщение коммита.' }
    $repo = Assert-Pm5Repository $Workspace
    if (Invoke-Pm5Git $repo @('diff','--cached','--name-only','-z')) { throw 'В индексе уже есть изменения. Завершите текущий коммит в Git-клиенте.' }
    Invoke-Pm5Git $repo @('add','--','src/cf') | Out-Null
    Invoke-Pm5Git $repo @('commit','-m',$Message,'--','src/cf')
    $null = Assert-Pm5Repository $Workspace -Clean
    Sync-Pm5ExportedCommit $Workspace $repo
}
