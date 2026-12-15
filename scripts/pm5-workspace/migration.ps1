function Initialize-Pm5LegacyReview {
    param([object]$Workspace)
    $Workspace.migrationBackup = 'legacy-backup/1Cv8.1CD'
    $backup = Join-Path $Workspace.path $Workspace.migrationBackup
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $backup))
    Copy-Pm5FileBase (Join-Path $Workspace.path 'ib/1Cv8.1CD') $backup
    Save-Pm5Workspace $Workspace
    $legacy = Join-Path $Workspace.path 'legacy-xml'
    Export-Pm5NativeTree $Workspace $legacy
    if (-not (Test-OneCNativeOperationJournalReleased -Journal $script:OneCNativeOperationJournal)) { throw '1С ещё не освободила копию ИБ.' }
    $Workspace.phase = 'migration-review'
    Save-Pm5Workspace $Workspace
    Write-Host ('XML старой конфигурации сохранён в ' + $legacy)
    Write-Host 'Сопоставьте версию хранилища с коммитом Git и выберите «Сверить старую ИБ…».'
}

function Show-Pm5MigrationDiff {
    param([object]$Workspace)
    $review = $Workspace.migrationReview
    if (-not $review) { throw 'Сначала выберите базовый коммит через «Сверить старую ИБ…».' }
    $repo = Assert-Pm5Repository $Workspace
    Write-Host ('Правки ИБ относительно ' + $review.baseline + ' поверх ветки от ' + $review.head + '.')
    Invoke-Pm5Git $repo @('--no-pager','diff','--no-ext-diff','--no-color',$review.head,$review.tree,'--','src/cf')
}

function Export-Pm5MigrationBaseline {
    param([object]$Workspace,[string]$Run,[string]$GitTree)
    $base = Join-Path $Run 'ib'
    $resource = [pscustomobject]@{kind='file'; path=$base}
    $script:OneCNativeOperationJournal = New-OneCNativeOperationJournal -Resources @($resource)
    $reference = [pscustomobject]@{path=$Run; userName=''}
    Write-Host 'Готовлю нативную выгрузку опорной конфигурации для сравнения.'
    Invoke-VanessaBuildOwnedNative -FilePath $Workspace.platform -Arguments @(
        'CREATEINFOBASE',(New-FileInfoBaseConnectionString -Path $base),'/DisableStartupDialogs','/Out',(Join-Path $Run 'create-reference.log')
    ) -Bases @($resource) -Purpose 'pm5-migration-reference' -CreateInfoBase -TimeoutSeconds 300 | Out-Null
    Invoke-Pm5Designer $reference @('/LoadConfigFromFiles',$GitTree,'-Format','Hierarchical') (Join-Path $Run 'ReferenceLoad.result')
    $native = Join-Path $Run 'native-baseline'
    Export-Pm5NativeTree $reference $native
    if (-not (Test-OneCNativeOperationJournalReleased -Journal $script:OneCNativeOperationJournal)) { throw '1С ещё не освободила опорную ИБ.' }
    $native
}

function Compare-Pm5LegacyConfiguration {
    param([object]$Workspace,[string]$Baseline)
    if ($Workspace.migrationReview -and $Workspace.migrationReview.commit) {
        throw 'Коммит переноса уже подготовлен. Проверьте его diff и продолжите применение.'
    }
    $repo = Assert-Pm5Repository $Workspace -Clean
    $head = Invoke-Pm5Git $repo @('rev-parse','HEAD')
    if (-not $Baseline) {
        Write-Host ('Выгрузка исходной ИБ: ' + (Join-Path $Workspace.path 'legacy-xml'))
        Write-Host 'Если версия хранилища неизвестна, сравните конфигурацию с кандидатами из истории Git и укажите полный SHA подходящей базы.'
        Invoke-Pm5Git $repo @('--no-pager','log','-20','--format=%H %s','refs/remotes/origin/master')
        return
    }
    if ($Baseline -cnotmatch '^[a-f0-9]{40}$') { throw 'Укажите полный SHA проверенного базового коммита.' }
    if ($Workspace.migrationReview) {
        $Workspace.migrationReview = $null
        Save-Pm5Workspace $Workspace
    }
    $null = Invoke-Pm5Git $repo @('merge-base','--is-ancestor',$Baseline,$head)
    $baselineTree = Invoke-Pm5Git $repo @('rev-parse',($Baseline + ':src/cf'))
    $targetTree = Invoke-Pm5Git $repo @('rev-parse',($head + ':src/cf'))

    # The approved tree is written via a private index. The checked-out branch
    # and the operator's index are untouched until the explicit apply action.
    $run = Join-Path $Workspace.path ('migration-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($run)
    $target = Join-Path $repo 'src/cf'
    $legacy = Join-Path $Workspace.path 'legacy-xml'
    $baselineRoot = $target
    $previousIndex = $env:GIT_INDEX_FILE
    $env:GIT_INDEX_FILE = Join-Path $run 'index'
    try {
        if ($baselineTree -cne $targetTree) {
            $baselineRoot = Join-Path $run 'baseline'
            [void][IO.Directory]::CreateDirectory($baselineRoot)
            Invoke-Pm5Git $repo @('read-tree',$baselineTree) | Out-Null
            $prefix = $baselineRoot.Replace('\','/') + '/'
            Invoke-Pm5Git $repo @('checkout-index','--all',('--prefix=' + $prefix)) | Out-Null
        }
        $reference = Export-Pm5MigrationBaseline $Workspace $run $baselineRoot
        $old = Get-Pm5NativeTree $reference
        $incoming = Get-Pm5NativeTree $legacy
        $changes = @(Get-Pm5ChangedFiles $old $incoming)
        if ($baselineTree -cne $targetTree) {
            $oldGit = Get-Pm5NativeTree $baselineRoot
            $current = Get-Pm5NativeTree $target
            $conflicts = @($changes | Where-Object { $current[$_] -cne $oldGit[$_] -and $current[$_] -cne $incoming[$_] })
            if ($conflicts.Count) {
                throw ('Git и старая ИБ изменили одни и те же файлы. Сверьте их вручную. Исходная выгрузка: ' + $legacy + '. Файлы: ' + (($conflicts | Select-Object -First 12) -join ', '))
            }
        }

        $candidate = Join-Path $run 'candidate'
        $staged = Join-Path $candidate 'src/cf'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $staged))
        Copy-Item -LiteralPath $target -Destination $staged -Recurse -Force
        foreach ($attributes in '.gitattributes','src/.gitattributes') {
            $source = Join-Path $repo $attributes
            if ([IO.File]::Exists($source)) { [IO.File]::Copy($source,(Join-Path $candidate $attributes)) }
        }
        foreach ($relative in $changes) {
            $from = Join-Path $legacy $relative
            $to = Join-Path $staged $relative
            if ($incoming.ContainsKey($relative)) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
                [IO.File]::Copy($from,$to,$true)
            } else { [IO.File]::Delete($to) }
        }
        Invoke-Pm5Git $repo @('read-tree',$head) | Out-Null
        Invoke-Pm5Git $repo @(('--work-tree=' + $candidate),'add','--all','--force','--','src/cf') | Out-Null
        $tree = Invoke-Pm5Git $repo @('write-tree')
    } finally { $env:GIT_INDEX_FILE = $previousIndex }
    $null = Assert-Pm5Repository $Workspace -Clean
    if ((Invoke-Pm5Git $repo @('rev-parse','HEAD')) -cne $head) { throw 'Ветка изменилась во время сравнения. Повторите сверку.' }
    $Workspace.migrationReview = [pscustomobject]@{baseline=$Baseline; head=$head; tree=$tree; commit=''}
    $Workspace.lastError = ''
    Save-Pm5Workspace $Workspace
    Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/candidate')
    Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/baseline')
    Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/native-baseline')
    Remove-Pm5ProducedTree $Workspace ([IO.Path]::GetFileName($run) + '/ib')
    Show-Pm5MigrationDiff $Workspace
    if (-not $changes.Count) { Write-Host 'Правок относительно указанной ревизии нет.' }
}

function Complete-Pm5LegacyMigration {
    param([object]$Workspace,[string]$Message)
    $review = $Workspace.migrationReview
    if (-not $review) { throw 'Сначала сравните старую ИБ с базовым коммитом и просмотрите diff.' }
    $repo = Assert-Pm5Repository $Workspace -Clean
    $head = Invoke-Pm5Git $repo @('rev-parse','HEAD')
    if ($head -cne $review.head -and $head -cne $review.commit) { throw 'Ветка изменилась после сравнения. Перенос остановлен.' }

    if (-not $review.commit) {
        $currentTree = Invoke-Pm5Git $repo @('rev-parse','HEAD^{tree}')
        if ($currentTree -cne $review.tree) {
            if (-not $Message.Trim()) { throw 'Введите сообщение коммита переноса.' }
            $review.commit = Invoke-Pm5Git $repo @('commit-tree',$review.tree,'-p',$review.head,'-m',$Message)
        } else { $review.commit = $review.head }
        Save-Pm5Workspace $Workspace
    }
    if ($head -cne $review.commit) { Invoke-Pm5Git $repo @('merge','--ff-only',$review.commit) | Out-Null }
    Invoke-Pm5ConfigurationLoad $Workspace -Initial -Migration
}
