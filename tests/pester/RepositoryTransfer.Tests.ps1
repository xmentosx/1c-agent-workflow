BeforeAll {
    $script:TransferHelper = Join-Path $PSScriptRoot '../../.agents/skills/1c-workflow/scripts/agent-1c.ps1'
    $script:FormObject = 'Обработка.Проверка.Форма.Основная'

    function New-TransferMxl {
        param([string[]]$Cells)
        $body = ($Cells | ForEach-Object { '{"#","' + $_.Replace('"', '""') + '"}' }) -join ",`r`n"
        return [Text.Encoding]::UTF8.GetBytes("MOXCEL`r`n{8,1,12,`r`n" + $body + "`r`n}")
    }

    # Runs a transfer step in a fresh helper scope with an in-memory branch state and
    # native boundaries replaced by $Native (versions, comparison results, calls).
    function Invoke-TransferStep {
        param([string]$Root, [hashtable]$Native, [hashtable]$Parameters)
        & {
            . $script:TransferHelper -ProjectRoot $Root -Action help *> $null
            foreach ($key in $Parameters.Keys) { Set-Variable -Name $key -Value $Parameters[$key] }
            function Read-DevBranchState { $Native.state }
            function Update-DevBranchState { param([object]$State, [hashtable]$Updates)
                $copy = [ordered]@{}
                foreach ($property in $Native.state.PSObject.Properties) { $copy[$property.Name] = $property.Value }
                foreach ($key in $Updates.Keys) { $copy[$key] = $Updates[$key] }
                $Native.state = ($copy | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
            }
            function Assert-DevelopmentBranchWorktreeContext {}
            function Get-DevBranchKind { $Native.kind }
            function Get-DevBranchInitializationStatus { 'ready' }
            function Get-SourceUsesRepository { $Native.usesRepository }
            function Get-RepositoryTransferWorkRoot { $Root }
            function Get-RepositoryTransferCheckedResult {
                param($State, [switch]$AsIs)
                if ($Native.requiresAsIs -and -not $AsIs) { throw 'Checked transfer requires proof.' }
                [pscustomobject]@{ cfPath = $Native.cfPath; sha256 = $Native.cfSha; manifestPath = 'C:\result\ветка.cf.manifest.json'; head = $Native.head; verification = $Native.verification; decision = 'fresh-passed' }
            }
            function Get-VerificationState { $Native.verification }
            function Read-VerificationChange { $Native.change }
            function Set-RunStage { param([string]$Stage, [string]$Detail) $Native.runStage = $Stage; $Native.runDetail = $Detail }
            function Set-RunFailureContext { param([string]$Category, [string]$RequiredAction) $Native.failureAction = $RequiredAction }
            function Get-RepositoryTransferScope {
                $candidates = @(foreach ($name in $Native.objects) {
                    $relative = if ($Native.relativePaths.ContainsKey($name)) { $Native.relativePaths[$name] } else { "$name.xml" }
                    $file = Join-Path $Root "source/$relative"
                    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
                        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
                        [IO.File]::WriteAllText($file, 'source')
                    }
                    [pscustomobject]@{ name = $name; full = ($name -in $Native.fullObjects); relativePaths = @($relative) }
                })
                [ordered]@{ baseCommit = 'base'; exportPath = (Join-Path $Root 'source'); objects = @($Native.objects)
                    fullObjects = @($Native.fullObjects); rootRequired = $false; candidates = $candidates }
            }
            function Get-RepositoryTransferDeltaSha256 { if ($Native.deltaSha) { $Native.deltaSha } else { "delta-$($Native.head)-$($Native.cfSha)" } }
            function Get-RepositoryPath { $Native.repositoryPath }
            function Get-SourceInfoBasePath { Join-Path $Root 'Подключённая ИБ' }
            if ($Native.ContainsKey('historyReport')) {
                function Get-RepositoryTransferGitLine { '2026-12-10T00:00:00+00:00' }
                function Test-RepositoryTransferGit { $true }
            } else {
                function Assert-RepositoryTransferMasterCurrent { $Native.calls.Add('master-current') | Out-Null }
                function Get-RepositoryTransferLatestVersion { $Native.latest }
                function Get-RepositoryTransferVersions {
                    param([int]$From)
                    @($Native.history | Where-Object version -ge $From)
                }
            }
            function Invoke-RepositoryTransferCompare { param([int]$FirstVersion = 0, [string]$SecondFile = '', [int]$SecondVersion = 0, [string]$ReportPath, [string]$FirstFile, [object]$BranchState)
                $version = if ($FirstFile) { $Native.firstFiles.Add($FirstFile); 'file' }
                    elseif ($BranchState) { 'branch' }
                    elseif ($SecondVersion) { "$FirstVersion>$SecondVersion" } else { [string]$FirstVersion }
                $key = "$version|$([IO.Path]::GetFileNameWithoutExtension($ReportPath))"
                $Native.calls.Add("compare:$key") | Out-Null
                $objects = @(if ($Native.compare.ContainsKey($key)) { $Native.compare[$key] })
                $text = if ($objects.Count) { (@("`t- ***Конфигурация.Тест") + @($objects | ForEach-Object { "`t`t- ***$_`n`t`t`t- Изменено" })) -join "`n" } else { '' }
                if ($Native.reports.ContainsKey($key)) { $text = $Native.reports[$key] }
                $parsed = ConvertFrom-RepositoryTransferCompareReport -Text $text
                $parsed | Add-Member -NotePropertyName path -NotePropertyValue $ReportPath
                $parsed | Add-Member -NotePropertyName sha256 -NotePropertyValue $Native.reportSha
                $parsed
            }
            function Invoke-RepositoryTransferDesigner {
                param([string[]]$DesignerArgs, [switch]$Repository)
                $op = $DesignerArgs[0]
                $Native.calls.Add($op)
                $Native.arguments[$op] = $DesignerArgs
                if ($op -eq '/LoadConfigFromFiles' -and $Native.inspectLoad) {
                    $Native.connectedLoad = $Repository.IsPresent
                    $Native.loadedFiles = @(Get-ChildItem -LiteralPath $DesignerArgs[1] -File -Recurse | ForEach-Object FullName)
                    $Native.listedFiles = @([IO.File]::ReadAllLines($DesignerArgs[3]))
                    $Native.loadedHashes = @($Native.listedFiles | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
                }
                if ($op -eq '/ConfigurationRepositoryUpdateCfg' -and $Native.receiveError) { throw $Native.receiveError }
                if ($op -eq '/ConfigurationRepositoryUnLock') {
                    if ($Native.unlockError) { throw $Native.unlockError }
                    $Native.unlockedList = [IO.File]::ReadAllText($DesignerArgs[2])
                }
                if ($op -eq '/ConfigurationRepositoryReport') {
                    [IO.File]::WriteAllBytes($DesignerArgs[1], $Native.historyReport)
                }
                if ($op -eq '/ConfigurationRepositoryDumpCfg') { [IO.File]::WriteAllText($DesignerArgs[1], "snapshot version $($DesignerArgs[3])") }
                if ($op -eq '/ConfigurationRepositoryUpdateCfg' -and $Native.versionAfterReceive) {
                    $Native.latest = $Native.versionAfterReceive
                }
                if ($op -eq '/ConfigurationRepositoryCommit' -and $Native.versionAfterCommit) {
                    $Native.latest = $Native.versionAfterCommit
                }
                if ($op -eq '/ConfigurationRepositoryCommit') { $Native.commitLog } else { '' }
            }
            function Invoke-WithOneCSessionAdmissionContext {
                param([string]$InfoBasePath)
                New-Item -ItemType Directory -Force -Path $InfoBasePath | Out-Null
                [IO.File]::WriteAllText((Join-Path $InfoBasePath '1Cv8.1CD'), 'temporary database')
                [pscustomobject]@{ exitCode = 0 }
            }
            function Get-PlatformPath { 'designer.exe' }
            function Get-InfoBaseKind { 'file' }
            function Invoke-Designer {
                param([string]$InfoBasePath, [string]$InfoBaseKind, [string[]]$DesignerArgs, [string]$User, [string]$Password)
                $Native.calls.Add($DesignerArgs[0])
                $Native.arguments[$DesignerArgs[0]] = $DesignerArgs
                if ($DesignerArgs[0] -ne '/DumpConfigToFiles') { return }
                $files = switch ((Split-Path -Leaf $DesignerArgs[1])) {
                    'before' { $Native.baselineFiles }
                    'version' { $Native.versionFiles }
                    { $_ -like 'nested*' } { $Native.nestedFiles }
                    'after' { $Native.diagnosticFiles }
                    'source' { if ($null -ne $Native.appliedFiles) { $Native.appliedFiles } else { $Native.diagnosticFiles } }
                }
                foreach ($relative in $files.Keys) {
                    $output = Join-Path $DesignerArgs[1] $relative
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $output) | Out-Null
                    [IO.File]::WriteAllText($output, $files[$relative])
                }
            }
            function Invoke-ConfigRepositoryObjectOperation { param($Operation, $ObjectListPath) $Native.calls.Add($Operation) | Out-Null }
            function Sync-Master { param([string]$SeedPolicy, [switch]$SkipRepositoryUpdate) $Native.calls.Add("sync-master:$SkipRepositoryUpdate") | Out-Null }
            function Get-EnvValue { param([string]$Name, [object]$Default = $null) if ($Name -eq 'REPOSITORY_USER') { 'Разработчик' } elseif ($Native.ContainsKey('settings') -and $Native.settings.ContainsKey($Name)) { $Native.settings[$Name] } else { $Default } }
            if ($Native.ContainsKey('completion')) {
                $script:Config = "{ `"completion`": $($Native.completion) }" | ConvertFrom-Json
                function Get-MainWorktreePath { $Root }
            }
            function Write-AndSetRunUserReport { param($Lines) $Native.report = ($Lines -join "`n") }
            try { Invoke-RepositoryTransfer; $Native.error = '' } catch { $Native.error = $_.Exception.Message }
        }
    }

    function New-TransferNative {
        param([string]$Name)
        $root = Join-Path $TestDrive "Перенос $Name с пробелом"
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        $cfPath = Join-Path $root 'Ветка.cf'
        [IO.File]::WriteAllText($cfPath, 'branch configuration')
        return @{
            deltaSha = ''; versionFiles = @{}
            root = $root
            state = [pscustomobject]@{ devBranch = 'itldev/задача'; safeDevBranchName = 'задача'; devBranchInfoBasePath = $root; infoBaseKind = 'file' }
            kind = 'configuration'; usesRepository = $true; cfPath = $cfPath; cfSha = (Get-FileHash -LiteralPath $cfPath).Hash; head = 'head-1'; latest = 7
            requiresAsIs = $false; verification = [pscustomobject]@{ effectiveStatus='partial'; reason='test failed'; acceptanceRemaining=@('AC-03'); isFreshPassed=$false; verificationModel='cumulative' }
            reportSha = 'report-1'; compare = @{ 'file|attempt-1-total' = @($script:FormObject) }; history = @(); objects = @($script:FormObject)
            calls = [System.Collections.Generic.List[string]]::new(); arguments = @{}; versionAfterReceive = 0; versionAfterCommit = 0
            firstFiles = [System.Collections.Generic.List[string]]::new(); repositoryPath = 'stand-repository'
            relativePaths = @{}; baselineFiles = @{}; diagnosticFiles = @{}; appliedFiles = $null; fullObjects = @()
            error = ''; report = ''; change = $null; runStage = ''; runDetail = ''; failureAction = ''
            reports = @{}; nestedFiles = @{}; commitLog = ''; inspectLoad = $false; receiveError = ''; unlockError = ''; unlockedList = ''
        }
    }

    function Get-TransferStage { param([hashtable]$Native) [string]$Native.state.repositoryTransfer.stage }

    function Assert-TransferOptions {
        param([string]$Report, [string]$Situation, [string[]]$Actions, [string]$RiskyAction)
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $options = @(Get-RepositoryTransferDecisionOptions -Situation $Situation)
            @($options | ForEach-Object { $_.action }) | Should -Be $Actions
            foreach ($option in $options) {
                $option.effect | Should -Not -BeNullOrEmpty
                $Report.Contains($option.label) | Should -BeTrue
                $Report.Contains($option.effect) | Should -BeTrue
                if ($option.action -eq $RiskyAction) {
                    $option.risk | Should -Not -BeNullOrEmpty
                    $Report.Contains($option.risk) | Should -BeTrue
                }
            }
        }
    }
}

Describe 'Repository transfer report parsing' {
    It 'separates objects, root properties and an empty comparison' {
        $legend = "`t***- Объект изменен`r`n`t-->- Объект присутствует только в конфигурации хранилища`r`n`t<--- Объект присутствует только в файле`r`n`t^- Порядок объекта изменен`r`n"
        $empty = & { . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null; ConvertFrom-RepositoryTransferCompareReport -Text $legend }
        $empty.empty | Should -BeTrue
        $text = $legend + "`t- ***Конфигурация.Тест`r`n`t`t- ***Обработка.Проверка`r`n`t`t`t- ***Обработка.Проверка.Форма.Основная`r`n`t`t`t`t- Модуль - Различаются значения`r`n`t`t- -->ОбщийМакет.Удалённый`r`n`t`t- <--ОбщийМодуль.Новый`r`n`t`t- Синоним - Различаются значения`r`n"
        $parsed = & { . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null; ConvertFrom-RepositoryTransferCompareReport -Text $text }
        $parsed.empty | Should -BeFalse
        $parsed.objects | Should -Be @('Обработка.Проверка', 'ОбщийМакет.Удалённый', 'ОбщийМодуль.Новый')
        $parsed.rootProperties | Should -Be @('Синоним - Различаются значения')
    }

    It 'keeps the edited form and its report context while excluding the sibling and parent properties' {
        $text = @(
            "`t- ***Конфигурация.Тест"
            "`t`t- ***Обработка.Проверка"
            "`t`t`t- Синоним - Различаются значения"
            "`t`t`t- ***Обработка.Проверка.Форма.Основная"
            "`t`t`t`t- Модуль - Различаются значения"
            "`t`t`t`t`t< Строка задачи"
            "`t`t`t- ***Обработка.Проверка.Форма.Чужая"
            "`t`t`t`t- Модуль - Различаются значения"
        ) -join "`n"
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $report = ConvertFrom-RepositoryTransferCompareReport -Text $text
            $report | Add-Member -NotePropertyName path -NotePropertyValue (Join-Path $TestDrive 'полный отчёт.txt')
            $scope = @{ objects = @($script:FormObject); rootRequired = $false }
            $partition = Split-RepositoryTransferCompare -Report $report -Scope $scope
            @($partition.selected.name) | Should -Be @($script:FormObject)
            @($partition.excluded.name) | Should -Be @('Обработка.Проверка', 'Обработка.Проверка.Форма.Чужая')
            $projected = Get-Content -LiteralPath (Write-RepositoryTransferScopedComparison -Report $report -Partition $partition) -Raw -Encoding utf8
            $projected | Should -Match 'Обработка.Проверка\r?\n'
            $projected | Should -Match 'Строка задачи'
            $projected | Should -Not -Match 'Чужая|Синоним'
        }
    }

    It 'renders object navigation and escaped code with direction from the native report' {
        $text = @(
            "`t-->- Объект присутствует только в конфигурации хранилища"
            "`t<--- Объект присутствует только в файле"
            "`t- ***Конфигурация.Тест"
            "`t`t- ***ОбщийМодуль.Первый"
            "`t`t`t- Модуль - Различаются значения"
            "`t`t`t`tИзменено: 1 - 2"
            '				< "До & после"'
            '				> "<img src=example onerror=alert(1)>"'
            "`t`t`t`tОбъект присутствует только в файле: 4 - 4"
            '				"Только в файле"'
            "`t`t- -->ОбщийМодуль.Исключённый"
        ) -join "`n"
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $report = ConvertFrom-RepositoryTransferCompareReport -Text $text
            $report | Add-Member -NotePropertyName path -NotePropertyValue (Join-Path $TestDrive 'полный отчёт.txt')
            $partition = Split-RepositoryTransferCompare -Report $report -Scope @{ objects = @('ОбщийМодуль.Первый'); rootRequired = $false }
            $review = Write-RepositoryTransferReviewHtml -Report $report -Partition $partition -Title 'Итог относительно хранилища' -Basis 'Версия 2 и CF' -TextPath (Join-Path $TestDrive 'состав.txt')
            $html = Get-Content -LiteralPath $review -Encoding utf8 -Raw
            $html | Should -Match 'href="#object-1"'
            $html | Should -Match 'id="object-1" open'
            $html | Should -Match 'id="object-2">'
            $html | Should -Match 'ОбщийМодуль\.Исключённый'
            $html | Should -Match 'id="review-template"'
            [regex]::Matches($html, '<section class="objects" data-scope="([^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Should -Be @('selected','excluded')
            $html | Should -Not -Match '(?:<script[^>]+src=|__REVIEW_ID__)'
            $identity = [regex]::Match($html, 'itl-review-v1-[a-f0-9]{64}').Value
            $identity | Should -Not -BeNullOrEmpty
            $second = Write-RepositoryTransferReviewHtml -Report $report -Partition $partition -Title 'Итог относительно хранилища' -Basis 'Версия 2 и CF' -TextPath (Join-Path $TestDrive 'повтор.txt')
            (Read-Utf8Text $second).Contains($identity) | Should -BeTrue
            $different = Write-RepositoryTransferReviewHtml -Report $report -Partition @{ selected = $report.changes; excluded = @() } -Title 'Итог относительно хранилища' -Basis 'Версия 2 и CF' -TextPath (Join-Path $TestDrive 'другой состав.txt')
            (Read-Utf8Text $different).Contains($identity) | Should -BeFalse
            $code = [regex]::Matches($html, '<code class="line (?<side>before|after)">(?<value>.*?)</code>')
            @($code | ForEach-Object { $_.Groups['side'].Value }) | Should -Be @('before', 'after', 'after')
            $text = @($code | ForEach-Object { [Net.WebUtility]::HtmlDecode(($_.Groups['value'].Value -replace '<[^>]+>', '')) })
            $text | Should -Be @('−До & после', '+<img src=example onerror=alert(1)>', '+Только в файле')
            $html | Should -Not -Match '<img'
        }
    }

    It 'preserves line coordinates, method boundaries and XML evidence in the offline viewer' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $report = @{ path = (Join-Path $TestDrive 'сравнение.txt'); preamble = @() }
            $page = Write-RepositoryTransferReviewHtml -Report $report -Partition @{ selected = @(); excluded = @() } -Title 'CF' -Basis '1' -TextPath $report.path
            $script = [regex]::Match((Read-Utf8Text $page), '(?s)id="review-app" hidden></div>\s*<script>(.*?)</script>').Groups[1].Value
            $boundary = $script.IndexOf('// End of data transforms.')
            $boundary | Should -BeGreaterThan 0
            $assertions = @'
const assert = require('node:assert/strict')
const u = {kind:'BSL', path:'Module.bsl', cards:[{name:'ОбщийМодуль.Тест'}],
 rows:readDiff('@@ -1,3 +1,3 @@\n Процедура ПередЗаписью()\n- Вызов(1);\n+ Вызов(2);\n КонецПроцедуры\n@@ -12,0 +13,1 @@\n+Вызов();')}
indexUnit(u)
assert.deepEqual(u.methods.get('ПередЗаписью'), {plus:1,minus:1})
assert.equal(u.risks.length,1)
assert.equal(u.plus,2)
assert.equal(u.minus,1)
assert.equal(u.rows[4].now,13)
const exported = {kind:'BSL',path:'Module.bsl',cards:[],rows:readDiff('@@ -1,2 +1,2 @@\n Функция Метод() Экспорт\n- Возврат 1;\n+ Возврат 2;')}
indexUnit(exported)
assert.equal(exported.risks.length,1)
assert.equal(risks({kind:'XML',path:'Roles/A/Ext/Rights.xml',cards:[],rows:[]}).length,1)
assert.equal(risks({kind:'Метаданные',path:'',cards:[{name:'Тест',deleted:true,typeChange:true}],rows:[]}).length,2)
assert.ok(!u.changes.includes('КонецПроцедуры'))
assert.ok(u.text.includes('конецпроцедуры'))
const pairs = pairRows(u.rows)
assert.deepEqual(pairs[1].map(x=>[x.old,x.now]),[[2,''],['',2]])
assert.deepEqual(deltaBounds('Вызов(1);','Вызов(2);'),[[6,7],[6,7]])
const rows=readDiff('@@ -1 +1 @@\n-<Width>1</Width>\n+<Width>2</Width>\n@@ -10 +10 @@\n-<Key>A</Key>\n+<Label>B</Label>')
indexUnit({kind:'XML',path:'Form.xml',cards:[],rows})
assert.deepEqual(xmlProperties(rows),[['Width','1','2',0],['Key','A',null,2],['Label',null,'B',3]])
assert.equal(E('<img>'),'&lt;img&gt;')
const isMeta=x=>x.kind==='Метаданные'
function locationOf(r,col){return col==='old'?'До':'После'}
const note={anchor:reviewContext(u,'После',2),origin:{fingerprint:'v1'}}
assert.equal(note.anchor.method,'ПередЗаписью')
assert.equal(note.anchor.before[1].text,' Вызов(1);')
assert.equal(note.anchor.after[1].text,' Вызов(2);')
assert.equal(note.anchor.number,2)
const shifted={...u,id:3,rows:u.rows.map(r=>({...r,now:r.now?r.now+3:''}))}
const v2={fingerprint:'v2'}
assert.equal(locateThread(note,[shifted],v2).currentNumber,5)
assert.equal(locateThread(note,[{...shifted,scope:1}],v2).match,'missing')
shifted.rows.push({...shifted.rows[2],now:8})
assert.equal(locateThread(note,[shifted],v2).match,'ambiguous')
assert.equal(locateThread(note,[{...u,rows:[]}],v2).match,'changed')
const event={actor:'agent',eventId:'a',revision:'one',status:'fixed',at:10}
const previous={revision:'one',status:'fixed',history:[event],updated:1}
const revised={revision:'two',status:'new',history:[event],updated:20}
assert.equal(mergeThread(previous,revised).status,'new')
assert.equal(mergeThread(previous,revised).history.length,1)
})()
'@
            $entry = Join-Path $TestDrive 'Проверка отображения.cjs'
            Write-Utf8Text -Path $entry -Value ($script.Substring(0,$boundary) + $assertions)
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $run = Invoke-ItlNativeProcessCapture -FilePath $node -Arguments @($entry) -TimeoutSeconds 10
            $run.exitCode | Should -Be 0 -Because $run.stderr
        }
    }

    It 'binds offline comments and replies to one review, retaining the conversation across a returned transfer' {
        $native = New-TransferNative 'Замечания и ответы'
        $prepare = @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true }
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -BeNullOrEmpty
        $record = $native.state.repositoryTransfer
        $original = $record.totalReviewPath
        $hash = (Get-FileHash -LiteralPath $original).Hash
        & {
            . $script:TransferHelper -ProjectRoot $native.root -Action help *> $null
            function Assert-DevelopmentBranchWorktreeContext {}
            function Read-DevBranchState { $native.state }
            function Get-CurrentCommit { 'head-2' }
            $empty = Invoke-RepositoryReviewFeedback
            $empty.reports.Count | Should -Be 1
            $empty.reports[0].exported | Should -BeFalse
            $feedback = Get-RepositoryReviewFeedback -ReportPath $original
            $packet = $feedback.packet
            $packet.source.reviewId | Should -BeExactly $record.reviewId
            $packet.source.branch | Should -BeExactly $native.state.devBranch
            $packet.source.cfSha256 | Should -BeExactly $native.cfSha
            $packet.comments = @([ordered]@{
                uid='1'*32; revision='2'*32; category='question'; status='new'; text='Почему <так>?'; line='После · 3'
                origin=$packet.source; updated=1; history=@()
                anchor=@{object=$script:FormObject;scope='selected';path='Forms/Тест/Ext/Form/Module.bsl';kind='BSL'
                    method='Проверить';number=3;side='after';text='Возврат 2;';before=@();after=@();property=''}
            })
            Write-Utf8Text -Path $feedback.path -Value (ConvertTo-RepositoryReviewPacketJson $packet)
            $before = (Get-FileHash -LiteralPath $feedback.path).Hash
            $read = (Invoke-RepositoryReviewFeedback).reports[0]
            $read.currentHead | Should -BeExactly 'head-2'
            $read.source.head | Should -BeExactly 'head-1'
            $read.items[0].comment.text | Should -BeExactly 'Почему <так>?'
            $token = $read.items[0].token
            $reply = 'Ответ </script><img src=x> с кириллицей'
            $answer = Invoke-RepositoryReviewFeedback -Token $token -Reply $reply -Status discussion
            (Read-Utf8Text $answer.report).Contains('<img src=x>') | Should -BeFalse
            (Get-FileHash -LiteralPath $feedback.path).Hash | Should -BeExactly $before
            (Get-FileHash -LiteralPath $original).Hash | Should -BeExactly $hash
            { Invoke-RepositoryReviewFeedback -Token $token -Reply 'повтор' -Status fixed } | Should -Throw '*REVIEW_COMMENTS_STALE*'
            $fresh = (Invoke-RepositoryReviewFeedback).reports[0].items[0]
            $fresh.comment.history[0].text | Should -BeExactly $reply
            $fresh.comment.status | Should -BeExactly 'discussion'
            $answer = Invoke-RepositoryReviewFeedback -Token $fresh.token -Reply 'Исправлено в ветке' -Status fixed
            $answer.status | Should -Be 'fixed'
            $cli = Join-Path (Split-Path -Parent $script:TransferHelper) 'repository-review.ps1'
            $readback = (& $cli -ReportPath $original | Out-String) | ConvertFrom-Json
            $readback.reports[0].items[0].comment.history.Count | Should -Be 2
            $nowPath = Write-RepositoryTransferReviewHtml -Report @{path=$record.totalReportPath;preamble=@()} -Partition @{ selected=@(); excluded=@() } -Title 'ИБ' -Basis 'CF' -TextPath (Join-Path (Split-Path -Parent $original) 'now.txt') -View now
            $now = Get-RepositoryReviewFeedback -ReportPath $nowPath
            (Split-Path -Leaf $now.path) | Should -Be 'review-comments-now.json'
            $now.exported | Should -BeFalse
            $now.packet.comments.Count | Should -Be 0
            $packet.source.reviewId = 'c'*32
            Write-Utf8Text -Path $feedback.path -Value (ConvertTo-RepositoryReviewPacketJson $packet)
            { Invoke-RepositoryReviewFeedback } | Should -Throw '*REVIEW_COMMENTS_MISMATCH*'
            $packet.source.reviewId = $record.reviewId
            Write-Utf8Text -Path $feedback.path -Value (ConvertTo-RepositoryReviewPacketJson $packet)
        }
        Get-TransferStage $native | Should -Be 'prepared'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='reject'; RepositoryTransferDecidedBy='human' }
        Get-TransferStage $native | Should -Be 'returned'
        $native.head = 'head-2'
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -BeNullOrEmpty
        $next = $native.state.repositoryTransfer
        $next.reviewId | Should -Not -Be $record.reviewId
        & {
            . $script:TransferHelper -ProjectRoot $native.root -Action help *> $null
            $latest = (Get-RepositoryReviewFeedback -ReportPath $next.totalReviewPath).packet
            $latest.comments.Count | Should -Be 1
            $latest.comments[0].origin.head | Should -Be 'head-1'
            $latest.source.head | Should -Be 'head-2'
            $latest.comments[0].history.Count | Should -Be 2
            $latest.comments[0].status | Should -Be 'fixed'
            (Get-RepositoryReviewComments -Previous @{stage='completed'} -View total) | Should -BeNullOrEmpty
        }
    }

    It 'shows the changed method with local context, its full body and the complete highlighted module' {
        $before = @(
            'Процедура Соседняя()'
            '    Сообщить("Соседняя процедура");'
            'КонецПроцедуры'
            ''
            'Функция Цель() Экспорт'
            '    ДалекоДо = 0;'
            '    ТриСтрокиДо = 1;'
            '    ДвеСтрокиДо = 2;'
            '    ОднаСтрокаДо = 3;'
            '    Результат = "старое"; // комментарий'
            '    ОднаСтрокаПосле = 4;'
            '    ДвеСтрокиПосле = 5;'
            '    ТриСтрокиПосле = 6;'
            '    ДалекоПосле = 7;'
            '    Возврат Результат;'
            'КонецФункции'
        ) -join "`n"
        $after = $before.Replace('"старое"', '"новое // строка"')
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $marked = [Collections.Generic.HashSet[int]]::new()
            [void]$marked.Add(10)
            $module = @{
                path = 'src/cf/CommonModules/Цель/Ext/Module.bsl'; provenance = 'Исходники Git · 11111111 → 22222222'
                hunks = @(@{ oldStart = 10; oldCount = 1; newStart = 10; newCount = 1 })
                before = Get-RepositoryReviewSourceSide -Text $before -Changed $marked
                after = Get-RepositoryReviewSourceSide -Text $after -Changed $marked
            }
            $html = ConvertTo-RepositoryReviewModule -Module $module
            $method = ($html -split '<section class="bsl-method">', 2)[1]
            $context = ($method -split '<details', 2)[0]
            $context | Should -Match '<h4>Цель</h4>'
            $context | Should -Match 'ТриСтрокиДо'
            $context | Should -Match 'ТриСтрокиПосле'
            $context | Should -Not -Match 'Далеко|Соседняя'
            $classes = [regex]::Matches($context, '<code class="(?<classes>[^"]+)">') | ForEach-Object { $_.Groups['classes'].Value }
            @($classes | Where-Object { 'changed' -in ($_ -split ' ') -and 'after' -in ($_ -split ' ') }).Count | Should -Be 1
            $tokens = [regex]::Matches($context, '<span class="bsl-(?<kind>\w+)">(?<value>.*?)</span>')
            @($tokens | Where-Object { $_.Groups['kind'].Value -eq 'string' } | ForEach-Object { [Net.WebUtility]::HtmlDecode($_.Groups['value'].Value) }) | Should -Contain '"новое // строка"'
            @($tokens | Where-Object { $_.Groups['kind'].Value -eq 'comment' } | ForEach-Object { $_.Groups['value'].Value }) | Should -Contain '// комментарий'
            $html | Should -Match 'data-view="method"'
            $html | Should -Match 'data-view="module"'
            $html | Should -Match 'id="bsl-1-1-after-10"'
            $context | Should -Match 'href="#bsl-1-1-after-10"'
            $html | Should -Match 'Соседняя процедура'
            $html.Contains('<span class="bsl-keyword">Функция</span>') | Should -BeTrue
            $html | Should -Match 'class="bsl-number">7'
        }
    }

    It 'loads Git sources only for objects outside the supplemental CF comparison' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            function Invoke-ItlNativeProcessCapture {
                param($FilePath, $Arguments, $TimeoutSeconds)
                $Arguments[-1] | Should -Be 'src/cf/Обычный.bsl'
                @{ exitCode = 0; stdout = '@@ -1 +1 @@' }
            }
            function Get-GitBlobTextAtCommit { param($Commit, $RepoPath) "Возврат $Commit;" }
            $scope = @{ modulePaths = @{ First = @('src/cf/Обычный.bsl'); Second = @('src/cf/ИзCF.bsl') } }
            $modules = Get-RepositoryReviewModules -Scope $scope -Base '111111111' -Head '222222222' -ExcludeOwners @('Second')
            $modules.Keys | Should -Be @('First')
            $html = ConvertTo-RepositoryReviewModule -Module $modules.First[0]
            [Net.WebUtility]::HtmlDecode($html) | Should -Match 'Исходники Git · 11111111 → 22222222'
            $html | Should -Match '111111111'
            $html | Should -Match '222222222'
        }
    }

    It 'renders insertions, deletions and replacements in one full module at their original positions' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $module = @{
                before = @{ lines = @('RemovedStart', 'SameOne', 'OldValue', 'SameTwo', 'RemovedMiddle', 'SameThree', 'SameFour') }
                after = @{ lines = @('SameOne', 'NewValue', 'SameTwo', 'SameThree', 'SameFour', 'AppendedValue') }
                hunks = @(
                    @{ oldStart = 1; oldCount = 1; newStart = 0; newCount = 0 }
                    @{ oldStart = 3; oldCount = 1; newStart = 2; newCount = 1 }
                    @{ oldStart = 5; oldCount = 1; newStart = 3; newCount = 0 }
                    @{ oldStart = 7; oldCount = 0; newStart = 6; newCount = 1 }
                )
            }
            $buffer = [Text.StringBuilder]::new()
            Add-RepositoryReviewUnifiedModule -Html $buffer -Module $module -Anchor 'bsl-3-1'
            $html = $buffer.ToString()
            $changes = [regex]::Matches($html, 'data-kind="(?<kind>[^"]+)"')
            @($changes | ForEach-Object { $_.Groups['kind'].Value }) | Should -Be @('delete', 'replace', 'delete', 'insert')
            $lines = [regex]::Matches($html, '<code\b[^>]*>.*?</span><span class="line-sign">(?<sign>.)</span>(?<text>[^<]*)</code>')
            @($lines | ForEach-Object { $_.Groups['sign'].Value + $_.Groups['text'].Value }) | Should -Be @(
                '−RemovedStart', ' SameOne', '−OldValue', '+NewValue', ' SameTwo', '−RemovedMiddle', ' SameThree', ' SameFour', '+AppendedValue'
            )
            @([regex]::Matches($html, '<pre\b')).Count | Should -Be 1
            $targets = @{}
            foreach ($target in [regex]::Matches($html, 'id="(?<id>[^"]+)" data-change="(?<index>\d+)"')) {
                $targets[$target.Groups['id'].Value] = [int]$target.Groups['index'].Value
            }
            $targets['bsl-3-1-before-1'] | Should -Be 0
            $targets['bsl-3-1-after-6'] | Should -Be 3
            $html | Should -Match 'data-prev'
            $html | Should -Match 'data-next'
        }
    }

    It 'reads versions, users, comments and object lists from the MXL history' {
        $bytes = New-TransferMxl -Cells @('Отчет по версиям хранилища:', 'C:\Хранилище с пробелом', 'Версия:', '4', 'Пользователь:', 'Разработчик', 'Дата создания:', '25.11.2026', 'Время создания:', '23:18:53',
            'Комментарий:', '0001234: "Задача"', 'Добавлены:', 'ОбщийМодуль.Новый', 'Изменены:', 'Конфигурация.Тест', 'Справочник.Товары', 'Удалены:', 'ОбщийМакет.Старый',
            'Версия:', '5', 'Пользователь:', 'Коллега', 'Комментарий:', '', 'Изменены:', 'Обработка.Проверка.Форма.Основная')
        $versions = & { . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null; ConvertFrom-RepositoryTransferHistoryReport -Bytes $bytes }
        $versions.Count | Should -Be 2
        $versions[0].version | Should -Be 4
        $versions[0].comment | Should -BeExactly '0001234: "Задача"'
        $versions[0].added | Should -Be @('ОбщийМодуль.Новый')
        $versions[0].changed | Should -Be @('Конфигурация.Тест', 'Справочник.Товары')
        $versions[0].deleted | Should -Be @('ОбщийМакет.Старый')
        $versions[1].user | Should -Be 'Коллега'
        $versions[1].comment | Should -Be ''
        $versions[1].changed | Should -Be @('Обработка.Проверка.Форма.Основная')
    }

    It 'finds the tip in an open-ended MXL report with gaps and grouped version numbers' {
        $result = & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $requests = [System.Collections.Generic.List[int]]::new()
            $numbers = [ordered]@{
                '63'=63; '65'=65; '999'=999; "1$([char]0xA0)000"=1000
                "8$([char]0xA0)925"=8925
            }
            function Invoke-RepositoryTransferDesigner {
                param([string[]]$DesignerArgs, [switch]$Repository)
                $Repository.IsPresent | Should -BeTrue
                $DesignerArgs[0] | Should -Be '/ConfigurationRepositoryReport'
                ($DesignerArgs | Select-Object -Last 4) | Should -Be @('/L', 'ru', '/VL', 'ru_RU')
                $DesignerArgs | Should -Not -Contain '-NEnd'
                $from = [int]$DesignerArgs[3]
                $requests.Add($from)
                $cells = @(
                    foreach ($entry in $numbers.GetEnumerator()) {
                        if ($entry.Value -ge $from) { 'Версия:'; $entry.Key; 'Дата создания:'; '30.11.2026' }
                    }
                )
                [IO.File]::WriteAllBytes($DesignerArgs[1], (New-TransferMxl -Cells $cells))
            }

            $plain = Get-RepositoryTransferLatestVersion -WorkRoot $TestDrive
            $gappedHint = Get-RepositoryTransferLatestVersion -Hint 64 -WorkRoot $TestDrive
            $obsoleteHint = Get-RepositoryTransferLatestVersion -Hint 9000 -WorkRoot $TestDrive
            $numbers.Clear()
            { Get-RepositoryTransferLatestVersion -WorkRoot $TestDrive } | Should -Throw '*REPOSITORY_TRANSFER_HISTORY_UNREADABLE*'
            [pscustomobject]@{versions=@($plain,$gappedHint,$obsoleteHint);requests=@($requests)}
        }
        $result.versions | Should -Be @(8925,8925,8925)
        $result.requests | Should -Be @(1,64,9000,1,1)
    }
}

Describe 'Repository transfer user report' {
    It 'asks a direct localized question when verification evidence is stale' {
        $native = New-TransferNative 'устаревшие проверки'
        $native.verification.effectiveStatus = 'stale'
        $native.verification.reason = 'The classified inventory has no retained acceptance suite. VERIFICATION_CHANGE_STALE: update the impact plan with begin-verification-change.'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='checks'; RepositoryTransferMode='review' }

        $native.error | Should -BeNullOrEmpty
        $native.report | Should -Match 'Результаты проверок устарели'
        $question = ($native.report -split "`n")[-1]
        $question | Should -Match '^[А-ЯЁ]'
        $question | Should -Match 'проверки'
        $question | Should -Match 'как есть'
        $question | Should -Match '\?$'
        $native.report | Should -Match 'AC-03'
        $native.report | Should -Not -Match 'Доступное действие|спросить|classified inventory|VERIFICATION_CHANGE_STALE|begin-verification-change'
        $native.runStage | Should -Be 'repository-transfer.checks.decision-required'
        $native.runDetail | Should -Match 'VERIFICATION_CHANGE_STALE'
    }

    It 'keeps the accepted scope receipt available to the agent without asking prematurely' {
        $native = New-TransferNative 'принятое изменение'
        $native.verification.verificationModel = 'change'
        $native.verification | Add-Member -NotePropertyName changeFreshPassed -NotePropertyValue $true
        $native.change = [pscustomobject]@{status='accepted';acceptedArtifact=[pscustomobject]@{sha256=('a' * 64)}}
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='checks' }

        $native.error | Should -BeNullOrEmpty
        $native.report | Should -Match 'отдельного изменения'
        $native.report | Should -Not -Match '\?|test failed|acceptedSha256'
        $native.runStage | Should -Be 'repository-transfer.checks.scope-assessment'
        $native.runDetail | Should -Match "acceptedSha256=$('a' * 64)"
    }

    It 'skips the choice when the user already selected as-is or the evidence is current' -TestCases @(
        @{ asIs=$true; fresh=$false; expected='as-is' }, @{ asIs=$false; fresh=$true; expected='ready' }
    ) {
        param($asIs, $fresh, $expected)
        $native = New-TransferNative $expected
        $native.verification.isFreshPassed = $fresh
        if ($fresh) { $native.verification.effectiveStatus = 'passed' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='checks'; RepositoryTransferAsIs=$asIs }

        $native.error | Should -BeNullOrEmpty
        $native.report | Should -Not -Match '\?|Доступное действие|test failed'
        $native.runStage | Should -Be "repository-transfer.checks.$expected"
    }

    It 'keeps instructions and old technical summaries out of the resumed user report' {
        $native = New-TransferNative 'ранее начатый перенос'
        $native.state | Add-Member -NotePropertyName repositoryTransfer -NotePropertyValue ([pscustomobject]@{
            stage='prepared'; mode='review'; nextAction='покажите человеку итоговое сравнение; после его ответа: approve или reject'
            verificationSummary='Как есть по решению пользователя. stale; Preserve evidence and update the impact plan.'
        })
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='status' }

        $native.error | Should -BeNullOrEmpty
        $native.report | Should -Match 'Результаты проверок устарели'
        $native.report | Should -Not -Match 'Preserve evidence|покажите человеку|Доступное действие'
        $native.runStage | Should -Be 'repository-transfer.prepared'
        $native.runDetail | Should -Match 'approve или reject'
    }
}

Describe 'Repository transfer stages' {
    It 'keeps a failed smoke in the report when the user later accepts the applied material as is' {
        $native = New-TransferNative 'после неудачной проверки'
        foreach ($step in @(@{RepositoryTransferStep='prepare';RepositoryTransferMode='auto'},@{RepositoryTransferStep='approve';RepositoryTransferDecidedBy='agent'},@{RepositoryTransferStep='apply'},@{RepositoryTransferStep='smoke';RepositoryTransferSmoke='failed';RepositoryTransferComment='unexpected result'})) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        Invoke-TransferStep $native.root $native @{RepositoryTransferStep='commit';RepositoryTransferComment='issue'}
        $native.error | Should -Match 'REPOSITORY_TRANSFER_STAGE'
        $native.history = @([pscustomobject]@{version=8;user='Разработчик';comment='issue';added=@();changed=@($script:FormObject);deleted=@()})
        Invoke-TransferStep $native.root $native @{RepositoryTransferStep='commit';RepositoryTransferComment='issue';RepositoryTransferAsIs=$true}
        Get-TransferStage $native | Should -Be 'committed'
        $native.report | Should -Match 'failed: unexpected result'
    }
    It 'keeps a matching CF mandatory when the user waives tests' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            function Get-CurrentCommit { 'head' }
            function Test-GitHasChanges { $false }
            function Set-RunFailureContext {}
            function Get-VerificationState { [pscustomobject]@{isFreshPassed=$false;currentFingerprint=$fingerprint} }
            $fingerprint = 'current'
            $cf = Join-Path $TestDrive 'Текущая ветка.cf'
            Write-Utf8Text -Path $cf -Value 'test CF'
            $manifestPath = "$cf.manifest.json"
            $manifest = @{
                operation='export-dev-branch-result'; commits=@{development='head'}
                artifact=@{kind='cf';path=$cf;sha256=(Get-FileHash $cf).Hash.ToLowerInvariant()}
                source=@{worktreeClean=$true};verification=@{decision='warn-unverified';freshPassed=$false;currentFingerprint=$fingerprint}
            }
            Write-Utf8Text -Path $manifestPath -Value ($manifest | ConvertTo-Json)
            $state = [pscustomobject]@{lastResultManifestPath=$manifestPath}
            { Get-RepositoryTransferCheckedResult -State $state } | Should -Throw '*RESULT_STALE*'
            (Get-RepositoryTransferCheckedResult -State $state -AsIs).cfPath | Should -Be $cf
            $fingerprint = 'changed'
            { Get-RepositoryTransferCheckedResult -State $state -AsIs } | Should -Throw '*fingerprint*'
            $fingerprint = 'current'
            Write-Utf8Text -Path $cf -Value 'replaced CF'
            { Get-RepositoryTransferCheckedResult -State $state -AsIs } | Should -Throw '*SHA-256*'
        }
    }

    It 'requires current coverage of both transferred modules and a disposition for every pending criterion' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            function Read-VerificationChange { [pscustomobject]@{acceptedArtifact=@{sha256='accepted'}} }
            function Read-VerificationChangeAcceptedRecord { $accepted }
            function Get-RepositoryTransferScope { @{paths=$paths} }
            $paths = @('src/cf/first.bsl','src/cf/second.bsl')
            $v = [pscustomobject]@{verificationModel='change';changeFreshPassed=$true}
            $accepted = [pscustomobject]@{criteria=@(@{id='older';passed=$false});checks=@(@{inputPaths=$paths})}
            $proof = [pscustomobject]@{acceptedSha256='accepted';outside=@(@{id='older';reason='The changed modules affect calendar calculation only.'})}
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Not -Throw
            $evidencePath = Join-Path $TestDrive 'Область переноса.json'
            Write-Utf8Text -Path $evidencePath -Value ($proof | ConvertTo-Json -Depth 4)
            $proof = Read-Utf8Text -Path $evidencePath | ConvertFrom-Json
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Not -Throw

            $accepted.criteria += @{id='second';passed=$false}
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Throw "*CRITERION_DUE*'second'*"
            $proof.outside += @{id='second';reason='Only reporting uses this behavior.'}
            $proof = $proof | ConvertTo-Json -Depth 4 | ConvertFrom-Json
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Not -Throw
            $paths += 'src/cf/third.bsl'
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Throw '*PATH_UNCHECKED*'
            $proof.outside = @()
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Throw '*CRITERION_DUE*'
            $v.changeFreshPassed = $false
            { Assert-RepositoryTransferScopeProof $null $v $proof } | Should -Throw '*CHECKS_DUE*'
        }
    }
    It 'prepares a review as-is from an MXL history with hour <time>' -TestCases @(
        @{ time='9:55:38' }, @{ time='09:55:38' }, @{ time='23:18:53' }
    ) {
        param($time)
        $native = New-TransferNative "отчёт $($time.Replace(':', '-'))"
        $native.requiresAsIs = $true
        $native.historyReport = New-TransferMxl -Cells @('Версия:', '7', 'Дата создания:', '08.12.2026', 'Время создания:', $time)

        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true }

        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'prepared'
        $native.state.repositoryTransfer.baseVersion | Should -Be 7
    }

    It 'reports the invalid MXL creation time before preparing a review as-is' {
        $native = New-TransferNative 'ошибка времени отчёта'
        $native.historyReport = New-TransferMxl -Cells @('Версия:', '7', 'Дата создания:', '08.12.2026', 'Время создания:', '25:55:38')

        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true }

        $native.error | Should -BeExactly "REPOSITORY_TRANSFER_HISTORY_UNREADABLE: version 7 has no creation time ('08.12.2026 25:55:38')."
        $native.state.PSObject.Properties['repositoryTransfer'] | Should -BeNullOrEmpty
        @($native.calls | Where-Object { $_ -like 'compare:*' }) | Should -BeNullOrEmpty
    }

    It 'continues an explicitly unchecked <mode> transfer to a version and completion' -TestCases @(
        @{ mode='review'; decider='human' }, @{ mode='auto'; decider='agent' }
    ) {
        param($mode, $decider)
        $native = New-TransferNative $mode
        $native.requiresAsIs = $true
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='checks' }
        $native.report | Should -Match 'AC-03'
        $native.runStage | Should -Be 'repository-transfer.checks.decision-required'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode=$mode; RepositoryTransferAsIs=$true }
        Get-TransferStage $native | Should -Be 'prepared'
        $native.report | Should -Match 'Проверки выполнены частично'
        $native.report | Should -Not -Match 'test failed|Доступное действие'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -Match 'REPOSITORY_TRANSFER_STAGE'
        if ($mode -eq 'review') {
            Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
            $native.error | Should -Match 'HUMAN_REVIEW_REQUIRED'
        }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy=$decider }
        $native.error | Should -BeNullOrEmpty
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        Get-TransferStage $native | Should -Be 'smoke-skipped'
        $native.report | Should -Match 'skipped'
        $native.history = @([pscustomobject]@{ version=8; user='Разработчик'; comment='as is'; added=@(); changed=@($script:FormObject); deleted=@() })
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='commit'; RepositoryTransferComment='as is' }
        Get-TransferStage $native | Should -Be 'committed'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='update-master' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='complete'; RepositoryTransferMantis='skipped' }
        Get-TransferStage $native | Should -Be 'completed'
        $native.report | Should -Match 'AC-03'
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryCommit' }).Count | Should -Be 1
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode=$mode }
        $native.error | Should -Match 'requires proof'
    }
    It 'refuses extension branches and projects without a repository before any native call' {
        $native = New-TransferNative 'расширение'
        $native.kind = 'extension'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_EXTENSION_UNSUPPORTED'
        $native.kind = 'configuration'; $native.usesRepository = $false
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_NOT_CONFIGURED'
        $native.calls.Count | Should -Be 0
    }

    It 'runs a reviewed transfer to a confirmed version and a master capture without repository update' {
        $native = New-TransferNative 'ручной'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'prepared'
        $native.state.repositoryTransfer.baseVersion | Should -Be 7
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_HUMAN_REVIEW_REQUIRED'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        Get-TransferStage $native | Should -Be 'approved'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = '1: Задача' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_STAGE'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'applied'
        @($native.calls) | Should -Contain '/LoadConfigFromFiles'
        @($native.calls) | Should -Contain '/UpdateDBCfg'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'движение по регистру есть' }
        Get-TransferStage $native | Should -Be 'smoke-passed'
        $native.history = @([pscustomobject]@{ version = 8; user = 'Разработчик'; comment = '1: Задача'; added = @(); changed = @($script:FormObject); deleted = @() })
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = '1: Задача' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'committed'
        $native.state.repositoryTransfer.committedVersion | Should -Be 8
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryCommit' }).Count | Should -Be 1
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'cancel' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_ALREADY_COMMITTED'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'update-master' }
        $native.error | Should -BeNullOrEmpty
        @($native.calls) | Should -Contain 'sync-master:True'
        Get-TransferStage $native | Should -Be 'master-updated'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'complete'; RepositoryTransferMantis = 'skipped' }
        Get-TransferStage $native | Should -Be 'completed'
    }

    It 'isolates a root load and resumes the first receive without a second commit' {
        $native = New-TransferNative 'корень и новый объект'
        $native.objects = @('Константа.Новая')
        $native.relativePaths['Константа.Новая'] = 'Constants/Новая.xml'
        $native.compare['file|attempt-1-total'] = $native.objects
        $native.inspectLoad = $true
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto'; RepositoryTransferAsIs=$true }
        $native.error | Should -BeNullOrEmpty
        $record = $native.state.repositoryTransfer
        $configuration = Join-Path $record.exportPath 'Configuration.xml'
        [IO.File]::WriteAllText($configuration, 'root')
        [IO.File]::WriteAllText((Join-Path $record.exportPath 'Constants/Посторонняя.xml'), 'outside')
        $record.rootRequired = $true
        $record.loadPaths = @($record.loadPaths) + $configuration
        $expectedHashes = @($record.loadPaths | ForEach-Object { (Get-FileHash -LiteralPath $_).Hash })
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -BeNullOrEmpty
        $native.connectedLoad | Should -BeTrue
        $temporary = $native.arguments['/LoadConfigFromFiles'][1]
        $temporary | Should -Not -Be $record.exportPath
        @($native.loadedFiles | Sort-Object) | Should -Be (@($native.listedFiles | Sort-Object))
        $native.listedFiles | Should -Be @((Join-Path $temporary 'Constants/Новая.xml'), (Join-Path $temporary 'Configuration.xml'))
        $native.loadedHashes | Should -Be $expectedHashes
        Test-Path -LiteralPath $temporary | Should -BeFalse
        $native.state.repositoryTransfer.loadPaths | Should -Be $record.loadPaths
        $native.history = @([pscustomobject]@{ version=8; user='Разработчик'; comment='Добавление'; added=$native.objects; changed=@('Тест'); deleted=@() })
        $native.versionAfterCommit = 8
        $native.receiveError = 'Объект в хранилище конфигурации не обнаружен.'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='commit'; RepositoryTransferComment='Добавление' }
        $native.error | Should -Match 'Объект в хранилище'
        $native.failureAction | Should -Match 'Версия 8.*commit'
        Get-TransferStage $native | Should -Be 'committing'
        $native.state.repositoryTransfer.committedVersion | Should -Be 8
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='cancel' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_ALREADY_COMMITTED'
        Get-TransferStage $native | Should -Be 'committing'
        $history = $native.history
        $native.history = @()
        $native.receiveError = ''
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='commit' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_COMMIT_UNCONFIRMED'
        $native.history = $history
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='commit' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'committed'
        $native.state.repositoryTransfer.sourceVersion | Should -Be 8
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryCommit' }) | Should -HaveCount 1
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryUpdateCfg' }) | Should -HaveCount 2
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='update-master' }
        Get-TransferStage $native | Should -Be 'master-updated'
    }

    It 'keeps a root load inside the reviewed export and cleans up an incomplete copy' {
        $native = New-TransferNative 'выход за каталог'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto' }
        $record = $native.state.repositoryTransfer
        $record.rootRequired = $true
        $record.loadPaths = @($record.loadPaths) + (Join-Path $record.exportPath '../Ветка.cf')
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        @(Get-ChildItem -LiteralPath $native.root -Directory -Filter 'l-*') | Should -HaveCount 0
        (Get-FileHash -LiteralPath $native.cfPath).Hash | Should -Be $native.cfSha
    }

    It 'checks previously unseen CF differences against the pinned repository and keeps foreign edits blocked' {
        $native = New-TransferNative 'индексы вне задачи'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto'; RepositoryTransferAsIs=$true }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.compare['0|commit-probe'] = @('Документ.Бюджет')
        $native.compare['7|commit-probe.basis'] = @('Документ.Бюджет')
        $commit = @{ RepositoryTransferStep='commit'; RepositoryTransferComment='Задача' }
        Invoke-TransferStep $native.root $native $commit
        $native.error | Should -Match '^REPOSITORY_TRANSFER_FOREIGN_CHANGES'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryCommit'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryUpdateCfg'
        $native.compare['7|commit-probe.basis'] = @($script:FormObject)
        $native.history = @([pscustomobject]@{ version=8; user='Разработчик'; comment='Задача'; added=@(); changed=$native.objects; deleted=@() })
        Invoke-TransferStep $native.root $native $commit
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'committed'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryUpdateCfg'
    }

    It 'stops a stale decision after the CF is rebuilt and before any write' {
        $native = New-TransferNative 'пересборка'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        Get-TransferStage $native | Should -Be 'approved'
        $originalSha = $native.cfSha
        $native.cfSha = 'sha-2'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        @($native.calls) | Should -Not -Contain '/LoadConfigFromFiles'
        $native.cfSha = $originalSha; $native.reportSha = 'report-2'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        @($native.calls) | Should -Not -Contain '/LoadConfigFromFiles'
    }

    It 'reuses the fixed version for recheck and commits only objects with an actual CF difference' {
        $native = New-TransferNative 'Гит и CF расходятся'
        $role = 'Роль.НеИзменена'
        $chart = 'ПланВидовХарактеристик.Изменен'
        $foreignChild = "$chart.Форма.Чужая"
        $rolePath = 'Roles/НеИзменена/Ext/Rights.xml'
        $common = '<object><name>Catalog.Example</name><right><name>Read</name><value>true</value></right></object>'
        $native.objects = @($script:FormObject, $role, $chart)
        $native.fullObjects = @($chart)
        $native.relativePaths[$role] = $rolePath
        $native.diagnosticFiles[$rolePath] = "<Rights>$common</Rights>"
        $native.baselineFiles[$rolePath] = $native.diagnosticFiles[$rolePath]
        $source = Join-Path $native.root "source/$rolePath"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        [IO.File]::WriteAllText($source, "<Rights>$common$common</Rights>")
        $native.compare['file|attempt-1-total'] = @($script:FormObject, $chart, $foreignChild)
        $native.history = @([pscustomobject]@{version=8;user='Разработчик';comment='issue';added=@();changed=@($script:FormObject, $chart);deleted=@()})
        foreach ($step in @(
            @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true },
            @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='human' },
            @{ RepositoryTransferStep='apply' },
            @{ RepositoryTransferStep='commit'; RepositoryTransferComment='issue' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $native.state.repositoryTransfer.unchangedCandidates | Should -Be $role
        $native.state.repositoryTransfer.excludedDifferences | Should -Be $foreignChild
        @($native.calls | Where-Object { $_ -eq '/LoadCfg' }).Count | Should -Be 2
        $native.arguments['/DumpConfigToFiles'] | Should -Contain '-listFile'
        $native.arguments['/DumpConfigToFiles'] | Should -Not -Contain '-update'
        $dumpArgs = $native.arguments['/DumpConfigToFiles']
        [array]::IndexOf($dumpArgs, '-listFile') | Should -BeLessThan ([array]::IndexOf($dumpArgs, '/L'))
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryDumpCfg' }).Count | Should -Be 1
        $native.arguments['/ConfigurationRepositoryDumpCfg'][-2..-1] | Should -Be @('-v','7')
        $native.firstFiles.Count | Should -Be 2
        $native.firstFiles[0] | Should -Be $native.firstFiles[1]
        Test-Path -LiteralPath $native.firstFiles[0] | Should -BeFalse
        [xml]$commit = Get-Content -LiteralPath (Join-Path $native.root 'commit-objects.xml') -Raw -Encoding UTF8
        @($commit.Objects.Object.fullName | Sort-Object) | Should -Be (@($script:FormObject, $chart) | Sort-Object)
        ($commit.Objects.Object | Where-Object fullName -eq $chart).includeChildObjects | Should -Be 'false'
        Get-Content -LiteralPath (Join-Path $native.root 'attempt-1-files.txt') -Encoding UTF8 | Should -Not -Contain $source
        Get-TransferStage $native | Should -Be 'committed'
    }

    It 'checks duplicate characteristic types without accepting a different type' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $relative = 'ChartsOfCharacteristicTypes/План.xml'
            $source = Join-Path $TestDrive 'Кандидат Git.xml'
            $actual = Join-Path $TestDrive 'Выгрузка ИБ.xml'
            $prefix = '<MetaDataObject><ChartOfCharacteristicTypes><Properties><Type>'
            $suffix = '</Type></Properties></ChartOfCharacteristicTypes></MetaDataObject>'
            $firstType = '<Type>cfg:EnumRef.First</Type>'
            $secondType = '<Type>cfg:EnumRef.Second</Type>'
            [IO.File]::WriteAllText($source, "$prefix$firstType$secondType$firstType$suffix")
            [IO.File]::WriteAllText($actual, "$prefix$secondType$firstType$suffix")
            (Get-RepositoryTransferCandidateXml $source $relative -KeepLast) | Should -BeExactly (Get-RepositoryTransferCandidateXml $actual $relative)
            [IO.File]::WriteAllText($actual, "$prefix$firstType$suffix")
            (Get-RepositoryTransferCandidateXml $source $relative -KeepLast) | Should -Not -BeExactly (Get-RepositoryTransferCandidateXml $actual $relative)
        }
    }

    It 'stops before approval if an omitted role loses a real right, then accepts a fresh export with that right' {
        $native = New-TransferNative 'пропущенные права'
        $role = 'Роль.СПравкой'
        $relative = 'Roles/СПравкой/Ext/Rights.xml'
        $native.objects += $role
        $native.relativePaths[$role] = $relative
        $source = Join-Path $native.root "source/$relative"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        [IO.File]::WriteAllText($source, '<Rights><object><name>Catalog.Example</name><right><name>Read</name><value>true</value></right></object></Rights>')
        $native.diagnosticFiles[$relative] = '<Rights/>'
        $prepare = @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto' }
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -Match '^REPOSITORY_TRANSFER_BRANCH_CONTENT_UNCONFIRMED.*Rights.xml'
        $native.failureAction | Should -Match 'ConfigLoadMode Full'
        $native.state.PSObject.Properties.Name | Should -Not -Contain 'repositoryTransfer'
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        $native.cfSha = 'recovered'
        $native.baselineFiles[$relative] = $native.diagnosticFiles[$relative]
        $native.diagnosticFiles[$relative] = [IO.File]::ReadAllText($source)
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.objects | Should -Contain $role
        Get-TransferStage $native | Should -Be 'prepared'
    }

    It 'carries verified quiet CF changes through review and commit with a <NativeReport> report' -TestCases @(
        @{ NativeReport = 'partial'; KeepNative = $true }
        @{ NativeReport = 'empty'; KeepNative = $false }
    ) {
        param([string]$NativeReport, [bool]$KeepNative)
        $native = New-TransferNative "полнота отчёта $NativeReport"
        $module = 'ОбщийМодуль.МодульЗадачи'
        $relative = 'CommonModules/МодульЗадачи/Ext/Module.bsl'
        $before = 'Возврат "Версия хранилища";'
        $after = 'Возврат "Изменение задачи";'
        $native.baselineFiles[$relative] = $before
        $native.diagnosticFiles[$relative] = $after
        $native.objects = @($module) + @(if ($KeepNative) { $script:FormObject })
        $native.relativePaths[$module] = $relative
        $native.compare['file|attempt-1-total'] = @(if ($KeepNative) { $script:FormObject })
        $source = Join-Path $native.root "source/$relative"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        [IO.File]::WriteAllText($source, $after)
        $native.history = @([pscustomobject]@{version=8;user='Разработчик';comment='issue';added=@();changed=$native.objects;deleted=@()})

        $prepare = @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true }
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -BeNullOrEmpty
        $record = $native.state.repositoryTransfer
        @($record.objects | Sort-Object) | Should -Be (@($native.objects) | Sort-Object)
        $record.unchangedCandidates | Should -BeNullOrEmpty
        @($record.loadPaths) | Should -Contain $source
        $html = [Net.WebUtility]::HtmlDecode((Get-Content -LiteralPath $record.totalReviewPath -Raw -Encoding UTF8))
        $html | Should -Match ([regex]::Escape($module))
        $html | Should -Match ([regex]::Escape($before))
        $html | Should -Match ([regex]::Escape($after))
        $keywords = [regex]::Matches($html, '<span class="bsl-keyword">([^<]+)</span>') | ForEach-Object { $_.Groups[1].Value }
        $keywords | Should -Contain 'Возврат'
        $html | Should -Match 'data-view="module"'
        $provenance = [regex]::Match($html, '<p class="provenance">([^<]+)</p>').Groups[1].Value
        $provenance | Should -Match '^CF .* → CF '
        $html | Should -Not -Match 'Исходники Git'
        $html | Should -Match '<pre>CommonModules/МодульЗадачи/Ext/Module.bsl'
        ($record.supplementalObjects | ConvertTo-Json -Depth 6) | Should -Not -Match 'Изменение задачи|Версия хранилища'

        foreach ($step in @(
            @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='human' },
            @{ RepositoryTransferStep='apply' },
            @{ RepositoryTransferStep='commit'; RepositoryTransferComment='issue' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        [xml]$commit = Get-Content -LiteralPath (Join-Path $native.root 'commit-objects.xml') -Raw -Encoding UTF8
        @($commit.Objects.Object.fullName | Sort-Object) | Should -Be (@($native.objects) | Sort-Object)
        Get-TransferStage $native | Should -Be 'committed'
    }

    It 'shows the full CF module and marks only changed lines when Designer omits a form' {
        $native = New-TransferNative 'Код формы из CF'
        $relative = 'DataProcessors/Проверка/Forms/Основная/Ext/Form/Module.bsl'
        $before = @(
            'Процедура Соседняя()'
            '    Сообщить("Вне фрагмента");'
            'КонецПроцедуры'
            ''
            '&НаКлиенте'
            'Процедура Проверить()'
            '    Результат = 1;'
            '    Сообщить(Результат);'
            'КонецПроцедуры'
        ) -join "`r`n"
        $after = $before.Replace('= 1;', '= 2;').Replace("`r`n`r`n", "`r`n")
        $native.objects = @($script:FormObject)
        $native.relativePaths[$script:FormObject] = $relative
        $native.baselineFiles[$relative] = $before
        $native.diagnosticFiles[$relative] = $after
        $native.compare['file|attempt-1-total'] = @()
        $source = Join-Path $native.root "source/$relative"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        [IO.File]::WriteAllText($source, $after)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='review'; RepositoryTransferAsIs=$true }
        $native.error | Should -BeNullOrEmpty
        $record = $native.state.repositoryTransfer
        $html = Get-Content -LiteralPath $record.totalReviewPath -Raw -Encoding UTF8
        $full = [regex]::Match($html, '(?s)<pre class="source-code module-code">.*?</pre>').Value
        $full | Should -Match 'Вне фрагмента'
        $full | Should -Match 'data-kind="delete"'
        $full | Should -Match 'data-kind="replace"'
        [regex]::Matches($full, 'class="line changed').Count | Should -Be 3
        $change = [regex]::Match($full, 'id="bsl-1-1-after-6" data-change="(\d+)"')
        $change.Groups[1].Value | Should -Be '1'
        $html | Should -Match 'href="#bsl-1-1-after-6"'
        $html | Should -Match '<h4>Проверить</h4>'
        $html | Should -Match 'data-view="method"'
        $html | Should -Not -Match '<h4>Соседняя</h4>'
        Get-Content -LiteralPath $record.totalReportPath -Raw -Encoding UTF8 | Should -Match '(?m)^\+    Результат = 2;'
    }

    It 'keeps separate anchors for added and deleted CF modules alongside a plain XML diff' {
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            $empty = Join-Path $TestDrive 'пустой файл'
            $source = Join-Path $TestDrive 'Код модуля.bsl'
            $form = Join-Path $TestDrive 'Форма.xml'
            [IO.File]::WriteAllBytes($empty, @())
            [IO.File]::WriteAllText($source, 'Возврат "<код>";', [Text.Encoding]::UTF8)
            [IO.File]::WriteAllText($form, '<Form/>')
            $sha = Get-RepositoryTransferFileSha $source
            $files = @(
                Get-RepositoryTransferFileReview -Before $empty -After $source -Relative 'ObjectModule.bsl' -EmptyFile $empty -AfterSha $sha
                Get-RepositoryTransferFileReview -Before $source -After $empty -Relative 'ManagerModule.bsl' -EmptyFile $empty -BeforeSha $sha
                Get-RepositoryTransferFileReview -Before $empty -After $form -Relative 'Form.xml' -EmptyFile $empty -AfterSha (Get-RepositoryTransferFileSha $form)
            )
            $path = Join-Path $TestDrive 'Сравнение CF.txt'
            $htmlPath = Write-RepositoryTransferReviewHtml -Report @{ preamble = @(); path = $path } -Partition @{ selected = @(); excluded = @() } -TextPath $path -Title 'Итог' -Basis 'CF' -Supplemental @(@{ name = 'Обработка.Тест'; files = $files })
            $html = Read-Utf8Text $htmlPath
            [regex]::Matches($html, '<section class="bsl-module">').Count | Should -Be 2
            $html | Should -Match 'id="bsl-1-1-after-1"'
            $html | Should -Match 'id="bsl-1-2-before-1"'
            $html | Should -Match 'data-kind="insert"'
            $html | Should -Match 'data-kind="delete"'
            $html | Should -Match '<pre>Form.xml'
            $html | Should -Match '&lt;Form/&gt;'
            $html | Should -Match '&lt;код&gt;'
            $html | Should -Not -Match '<код>'
        }
    }

    It 'stops before database update if a quiet candidate still has its baseline content after partial load' {
        $native = New-TransferNative 'Конфигуратор пропустил результат загрузки'
        $role = 'Роль.СПравкой'
        $relative = 'Roles/СПравкой/Ext/Rights.xml'
        $before = '<Rights/>'
        $after = '<Rights><object><name>Catalog.Example</name><right><name>Read</name><value>true</value></right></object></Rights>'
        $native.objects += $role
        $native.relativePaths[$role] = $relative
        $native.baselineFiles[$relative] = $before
        $native.diagnosticFiles[$relative] = $after
        $native.appliedFiles = @{ $relative = $before }
        $source = Join-Path $native.root "source/$relative"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        [IO.File]::WriteAllText($source, $after)

        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto' }
        $native.error | Should -BeNullOrEmpty
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_MISMATCH'
        $native.calls | Should -Contain '/LoadConfigFromFiles'
        $native.calls | Should -Not -Contain '/UpdateDBCfg'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryCommit'
    }

    It 'requires a fresh review when the fixed repository file or target changes' {
        $native = New-TransferNative 'снимок версии заменен'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='prepare'; RepositoryTransferMode='auto' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='approve'; RepositoryTransferDecidedBy='agent' }
        $native.error | Should -BeNullOrEmpty
        $native.repositoryPath = 'another-repository'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        $native.repositoryPath = 'stand-repository'
        [IO.File]::WriteAllText($native.firstFiles[0], 'another version')
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep='apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryCommit'
    }

    It 'blocks foreign infobase changes and offers a scoped transfer for foreign CF differences' {
        $native = New-TransferNative 'посторонние'
        $native.compare['7|probe-repository'] = @('Справочник.Чужой')
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_FOREIGN_CHANGES'
        Assert-TransferOptions -Report $native.failureAction -Situation 'source-changed' -Actions @('restore-source', 'reconsider', 'defer')
        $native.compare.Remove('7|probe-repository')
        $native.objects = @('ОбщийМодуль.Первый', 'ОбщийМодуль.Второй')
        $native.compare['file|attempt-1-total'] = @($native.objects) + @('Справочник.Чужой')
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty
        Assert-TransferOptions -Report $native.report -Situation 'excluded' -Actions @('ignore-exclusions', 'reconsider', 'defer') -RiskyAction 'ignore-exclusions'
        $native.report.Contains($native.state.repositoryTransfer.totalReviewPath) | Should -BeTrue
        [IO.Path]::GetExtension($native.state.repositoryTransfer.totalReviewPath) | Should -Be '.html'
        Test-Path -LiteralPath $native.state.repositoryTransfer.totalReviewPath | Should -BeTrue
        $native.state.repositoryTransfer.excludedDifferences | Should -Be @('Справочник.Чужой')
        $native.compare['0|attempt-1-main-vs-cf'] = @('Справочник.Чужой')
        $native.compare['7|attempt-1-main-vs-cf.basis'] = @($native.objects)
        $native.compare['0|commit-probe'] = @('Справочник.Чужой')
        $native.compare['7|commit-probe.basis'] = @($native.objects)
        $native.history = @([pscustomobject]@{ version = 8; user = 'Разработчик'; comment = 'два модуля'; added = @(); changed = @($native.objects); deleted = @() })
        $steps = @(
            @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
            @{ RepositoryTransferStep = 'apply' }
            @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' }
            @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'два модуля' }
        )
        foreach ($step in $steps) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $native.state.repositoryTransfer.committedVersion | Should -Be 8
        $list = Get-Content -LiteralPath (Join-Path $native.root 'commit-objects.xml') -Raw -Encoding utf8
        $list | Should -Match 'Первый'
        $list | Should -Match 'Второй'
        $list | Should -Not -Match 'Чужой'
    }

    It 'keeps collateral under the same top-level object as the selected form untouched' {
        $native = New-TransferNative 'побочный эффект'
        $foreign = 'Обработка.Проверка.Форма.Чужая'
        $native.compare['file|attempt-1-total'] = @($script:FormObject, $foreign)
        $native.compare['7|attempt-1-main-vs-cf.basis'] = @($script:FormObject, $foreign)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_MISMATCH'
        $native.error | Should -Match ([regex]::Escape($foreign))
        Assert-TransferOptions -Report $native.failureAction -Situation 'applied-mismatch' -Actions @('retry-apply', 'exclude-object', 'defer') -RiskyAction 'exclude-object'
        @($native.calls) | Should -Not -Contain '/UpdateDBCfg'
        @($native.calls) | Should -Not -Contain '/ConfigurationRepositoryUpdateCfg'
        $native.calls.Clear()
        $native.compare['0|resume-main-vs-cf'] = @($foreign)
        $native.compare['7|resume-main-vs-cf.basis'] = @($script:FormObject)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.stage | Should -Be 'applied'
        @($native.calls) | Should -Not -Contain '/LoadConfigFromFiles'
        @($native.calls) | Should -Contain '/UpdateDBCfg'
    }

    It 'keeps the approval when only the repository moved and asks again when the own changes differ' {
        $native = New-TransferNative 'одобрение сохранено'
        $native.deltaSha = 'own-1'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        $approvedAt = $native.state.repositoryTransfer.approvedAt
        $approvedAt | Should -Not -BeNullOrEmpty

        # The refresh brought another branch: a new CF, version and foreign difference.
        $native.cfSha = 'sha-2'; $native.head = 'head-2'; $native.latest = 8
        $native.compare['file|attempt-1-total'] = @($script:FormObject, 'Справочник.ЧужаяВетка')
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'approved'
        $native.state.repositoryTransfer.approvedAt | Should -Be $approvedAt
        $native.report | Should -Match 'одобрение сохранено'

        $native.deltaSha = 'own-2'
        $native.compare['file|attempt-1-total'] = @($script:FormObject)
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        Get-TransferStage $native | Should -Be 'prepared'
        $native.state.repositoryTransfer.PSObject.Properties.Name | Should -Not -Contain 'approval'
    }

    It 'does not extend an agent approval to a human review or to more objects' {
        foreach ($case in @(@{ mode = 'review'; objects = @($script:FormObject) }, @{ mode = 'auto'; objects = @($script:FormObject, 'ОбщийМодуль.Ещё') })) {
            $native = New-TransferNative "одобрение $($case.mode)"
            $native.deltaSha = 'own-1'
            Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
            Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
            $native.objects = $case.objects
            $native.compare['file|attempt-1-total'] = $case.objects
            Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = $case.mode }
            $native.error | Should -BeNullOrEmpty
            Get-TransferStage $native | Should -Be 'prepared'
        }
    }

    It 'ignores line positions and other work in the branch delta but not the branch text' {
        $root = Join-Path $TestDrive 'Правки ветки'
        $module = Join-Path $root 'src/cf/CommonModules/Общий/Ext/Module.bsl'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $module) | Out-Null
        $save = { param([string[]]$Lines, [string]$Message) [IO.File]::WriteAllText($module, ($Lines -join "`r`n")); & git -C $root add -A; & git -C $root -c user.name=T -c user.email=t@example.com commit --quiet -m $Message; (& git -C $root rev-parse HEAD) }
        & git init --quiet $root
        & git -C $root config core.autocrlf false
        $base = & $save @('А', 'Б', 'В', 'Г', 'Д', 'Е') 'base'
        $task = & $save @('А', 'Б', 'В', 'Г', 'Моя строка', 'Е') 'task'
        & git -C $root checkout --quiet --detach $base
        $master = & $save @('Чужая', 'А', 'Б', 'В', 'Г', 'Д', 'Е') 'other branch'
        $merged = & $save @('Чужая', 'А', 'Б', 'В', 'Г', 'Моя строка', 'Е') 'refresh'
        $changed = & $save @('Чужая', 'А', 'Б', 'В', 'Г', 'Моя другая строка', 'Е') 'changed'
        & {
            . $script:TransferHelper -ProjectRoot $root -Action help *> $null
            function Get-ExportPath { 'src/cf' }
            $before = Get-RepositoryTransferDeltaSha256 -Scope @{ baseCommit = $base } -Head $task -WorkRoot $root
            $before | Should -Match '^[a-f0-9]{64}$'
            Get-RepositoryTransferDeltaSha256 -Scope @{ baseCommit = $master } -Head $merged -WorkRoot $root | Should -Be $before
            Get-RepositoryTransferDeltaSha256 -Scope @{ baseCommit = $master } -Head $changed -WorkRoot $root | Should -Not -Be $before
        }
        @(Get-ChildItem -LiteralPath $root -Filter 'delta-*').Count | Should -Be 0
    }

    It 'applies an approved transfer after a disjoint version of the previous branch' {
        $native = New-TransferNative 'после соседа'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        # The infobase already holds version 8 with somebody else's module.
        $native.latest = 8
        $native.compare['7>8|repository-7-vs-8'] = @('ОбщийМодуль.Сосед')
        $native.compare['7|apply-probe-repository'] = @('ОбщийМодуль.Сосед')
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'applied'
        $native.state.repositoryTransfer.sourceVersion | Should -Be 8
        @($native.calls) | Should -Contain '/LoadConfigFromFiles'
    }

    It 'accepts foreign versions by history and compares the versions only when history leaves doubt: <Case>' -TestCases @(
        @{ Case = 'чужие объекты'; Versions = @(@{ version = 8; changed = @('ОбщийМодуль.Сосед') }, @{ version = 9; added = @('Справочник.Новый'); changed = @('Конфигурация.Тест') }); Compared = $false; Conflict = $false }
        @{ Case = 'пропущена версия'; Versions = @(@{ version = 9; changed = @('ОбщийМодуль.Сосед') }); Compared = $true; Conflict = $false }
        @{ Case = 'версия без состава'; Versions = @(@{ version = 8 }, @{ version = 9; changed = @('ОбщийМодуль.Сосед') }); Compared = $true; Conflict = $false }
        @{ Case = 'непонятное имя'; Versions = @(@{ version = 8; changed = @('Общий модуль.Сосед') }, @{ version = 9; changed = @('ОбщийМодуль.Сосед') }); Compared = $true; Conflict = $false }
        @{ Case = 'владелец формы'; Versions = @(@{ version = 8; changed = @('Обработка.Проверка') }, @{ version = 9; changed = @('ОбщийМодуль.Сосед') }); Compared = $true; Conflict = $false }
        @{ Case = 'сама форма'; Versions = @(@{ version = 8; changed = @('Обработка.Проверка.Форма.Основная') }, @{ version = 9; changed = @('ОбщийМодуль.Сосед') }); Compared = $true; Conflict = $true }
    ) {
        param($Case, $Versions, $Compared, $Conflict)
        $native = New-TransferNative "история $Case"
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' })) {
            Invoke-TransferStep $native.root $native $step
        }
        $native.latest = 9
        $native.history = @(foreach ($item in $Versions) { [pscustomobject]@{ version = $item.version; user = 'Коллега'; comment = ''; added = @($item['added'] | Where-Object { $_ }); changed = @($item['changed'] | Where-Object { $_ }); deleted = @() } })
        if ($Conflict) { $native.compare['7>9|repository-7-vs-9'] = @($script:FormObject) }
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        ($native.calls -contains 'compare:7>9|repository-7-vs-9') | Should -Be $Compared
        if ($Conflict) {
            $native.error | Should -Match '^REPOSITORY_TRANSFER_SCOPE_CHANGED'
            $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        } else {
            $native.error | Should -BeNullOrEmpty
            Get-TransferStage $native | Should -Be 'applied'
        }
    }

    It 'leaves a possible root overlap to the comparison: <Case>' -TestCases @(
        @{ Case = 'корень изменён'; Added = @(); Changed = @('Конфигурация.Тест'); Disjoint = $false }
        @{ Case = 'объект добавлен'; Added = @('Справочник.Новый'); Changed = @(); Disjoint = $false }
        @{ Case = 'корень не затронут'; Added = @('Справочник.Чужой.Форма.Новая'); Changed = @('ОбщийМодуль.Сосед'); Disjoint = $true }
    ) {
        param($Case, $Added, $Changed, $Disjoint)
        & {
            . $script:TransferHelper -ProjectRoot $TestDrive -Action help *> $null
            Set-StrictMode -Version Latest
            $script:reads = 0
            $version = [pscustomobject]@{ version = 8; added = $Added; changed = $Changed; deleted = @() }
            function Get-RepositoryTransferVersions { $script:reads++; $version }
            $scope = @{ objects = @('ОбщийМодуль.Задача'); fullObjects = @(); rootRequired = $true }
            Test-RepositoryTransferHistoryDisjoint -Scope $scope -Before 7 -After 8 -WorkRoot $TestDrive | Should -Be $Disjoint
            # The report that named the latest version is not requested again.
            Get-RepositoryTransferLatestVersion -Hint 7 -WorkRoot $TestDrive | Should -Be 8
            $script:reads = 0
            Test-RepositoryTransferHistoryDisjoint -Scope $scope -Before 7 -After 8 -WorkRoot $TestDrive | Should -Be $Disjoint
            $script:reads | Should -Be 0
        }
    }

    It 'commits right after the load when the smoke passed in the branch infobase, also after a disjoint version' {
        $native = New-TransferNative 'ранний сценарий'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        $native.state.repositoryTransfer.nextAction | Should -Match 'дымовой сценарий в ИБ ветки'
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed'; RepositoryTransferComment = 'документ проведён' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'prepared'
        # Neither infobase is opened to record an observation.
        $native.calls | Should -BeNullOrEmpty
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        $native.state.repositoryTransfer.nextAction | Should -Be 'apply'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        Get-TransferStage $native | Should -Be 'smoke-passed'
        $native.state.repositoryTransfer.earlySmoke.result | Should -Be 'passed'
        $native.report | Should -Match 'документ проведён'
        $native.latest = 8; $native.versionAfterCommit = 9
        $native.history = @(
            [pscustomobject]@{ version = 8; user = 'Коллега'; comment = ''; added = @(); changed = @('Справочник.Зависимость'); deleted = @() }
            [pscustomobject]@{ version = 9; user = 'Разработчик'; comment = 'Задача'; added = @(); changed = @($script:FormObject); deleted = @() }
        )
        foreach ($report in @('0|received-8-vs-cf', '0|resume-main-vs-cf')) { $native.compare[$report] = @('Справочник.Зависимость') }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Задача' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'committed'
        $native.state.repositoryTransfer.committedVersion | Should -Be 9
    }

    It 'does not accept the smoke of another CF' {
        $native = New-TransferNative 'другой CF'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' }
        [IO.File]::WriteAllText($native.cfPath, 'rebuilt configuration')
        $native.cfSha = (Get-FileHash -LiteralPath $native.cfPath).Hash
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_MATERIAL_CHANGED'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.state.repositoryTransfer.smoke | Should -BeNullOrEmpty
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        Get-TransferStage $native | Should -Be 'applied'
    }

    It 'keeps the connected infobase smoke for an update handler and names its reason' {
        $native = New-TransferNative 'обработчик'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'connected' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_COMMENT_REQUIRED'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'connected'; RepositoryTransferComment = 'обработчик 5.0.3.112' }
        $native.state.repositoryTransfer.earlySmoke.result | Should -Be 'connected'
        $native.report | Should -Match 'обработчик 5\.0\.3\.112'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        Get-TransferStage $native | Should -Be 'applied'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Задача' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_STAGE'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'connected'; RepositoryTransferComment = 'ещё раз' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_SMOKE_REQUIRED'
    }

    It 'defers a transfer whose smoke failed before the load without touching the connected infobase' {
        $native = New-TransferNative 'ранний отказ'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'failed'; RepositoryTransferComment = 'нет движений' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'deferred'
        $native.calls | Should -BeNullOrEmpty
        $native.report | Should -Match 'нет движений'
        # The own changes are still approved, so a repeated prepare asks nobody.
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        Get-TransferStage $native | Should -Be 'approved'
        $native.state.repositoryTransfer.nextAction | Should -Match 'дымовой сценарий в ИБ ветки'
    }

    It 'returns the infobase after a failed smoke, defers the branch and resumes an interrupted return' {
        $native = New-TransferNative 'возврат'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'failed' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        $native.report | Should -Match 'release'
        $native.versionFiles = @{ 'DataProcessors\Проверка\Forms\Основная.xml' = 'версия хранилища' }
        $native.compare['7|release-before'] = @($script:FormObject)
        $native.compare['7|release-after'] = @($script:FormObject)
        $native.calls.Clear()
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_RELEASE_INCOMPLETE'
        Get-TransferStage $native | Should -Be 'releasing'
        $native.failureAction | Should -Match 'release'

        $native.inspectLoad = $true
        $native.compare.Remove('7|release-after')
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release'; RepositoryTransferComment = 'дымовой сценарий упал' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'deferred'
        $native.state.repositoryTransfer.applied | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.lastError | Should -Be 'дымовой сценарий упал'
        $native.connectedLoad | Should -BeFalse
        @($native.listedFiles | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('Основная.xml')
        @($native.calls) | Should -Contain '/UpdateDBCfg'
        @($native.calls | Where-Object { $_ -match 'UnLock|RepositoryCommit' }).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $native.root -Directory -Filter 'r-*').Count | Should -Be 0

        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -BeNullOrEmpty
        @($native.calls) | Should -Contain 'master-current'
    }

    It 'never returns foreign edits, a started commit or a transfer that is still moving' {
        $native = New-TransferNative 'возврат отказ'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_STAGE'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'apply' }
        $native.calls.Clear()
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release'; RepositoryTransferStalled = $true }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_NOT_STALLED'
        $native.compare['7|release-before'] = @($script:FormObject, 'Справочник.РучнаяПравка')
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_FOREIGN_CHANGES'
        Get-TransferStage $native | Should -Be 'applied'
        $native.state.repositoryTransfer.stage = 'committing'
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'release' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_RELEASE_COMMITTED'
        @($native.calls | Where-Object { $_ -match 'LoadConfig|UpdateDBCfg|UpdateCfg' }).Count | Should -Be 0
    }

    It 'retries after a failed smoke and stops when a newer version touches the applied scope' {
        $native = New-TransferNative 'повтор'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'failed' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        Get-TransferStage $native | Should -Be 'smoke-failed'
        $native.cfSha = 'sha-2'; $native.head = 'head-2'
        $native.compare['file|attempt-2-total'] = @($script:FormObject)
        $native.calls.Clear()
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.attempt | Should -Be 2
        @($native.calls) | Should -Contain 'compare:0|probe-applied'
        @($native.calls) | Should -Not -Contain 'master-current'
        $native.state.repositoryTransfer.applied.baseVersion | Should -Be 7
        $native.latest = 8
        $native.compare['7>8|repository-7-vs-8'] = @($script:FormObject)
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_SCOPE_CHANGED'
    }

    It 'receives the complete newer version when it arrives during recovery and only commits the task' {
        $native = New-TransferNative 'версия пришла при восстановлении'
        $drift = 'Документ.Шум'
        $colleague = @('Справочник.Зависимость', 'ОбщийМодуль.Коллега')
        $native.compare['file|attempt-1-total'] = @($script:FormObject, $drift)
        $native.compare['7|attempt-1-main-vs-cf.basis'] = @($script:FormObject, $drift)
        $native.compare['7>8|repository-7-vs-8'] = $colleague
        $native.compare['0|received-8-vs-cf'] = @($drift) + $colleague
        $native.compare['8|received-8-vs-cf.basis'] = @($script:FormObject)
        $native.versionAfterReceive = 8
        foreach ($step in @(
            @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review'; RepositoryTransferAsIs = $true },
            @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' },
            @{ RepositoryTransferStep = 'apply' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $native.arguments['/LoadConfigFromFiles'] | Should -Contain '-partial'
        $native.arguments['/ConfigurationRepositoryUpdateCfg'] | Should -Be @('/ConfigurationRepositoryUpdateCfg', '-force')
        $native.calls | Should -Contain 'compare:8|received-8-vs-cf.basis'
        $native.state.repositoryTransfer.baseVersion | Should -Be 7
        $native.state.repositoryTransfer.sourceVersion | Should -Be 8
        $native.state.repositoryTransfer.applied.sourceVersion | Should -Be 8

        $native.compare['0|commit-probe'] = @($drift) + $colleague
        $native.compare['8|commit-probe.basis'] = @($script:FormObject)
        $native.history = @(
            [pscustomobject]@{version=8;user='Коллега';comment='Зависимость';added=@();changed=$colleague;deleted=@()},
            [pscustomobject]@{version=9;user='Разработчик';comment='Задача';added=@();changed=@($script:FormObject);deleted=@()}
        )
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Задача' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.committedVersion | Should -Be 9
        [xml]$list = Get-Content -Raw -Encoding utf8 -LiteralPath (Join-Path $native.root 'commit-objects.xml')
        @($list.Objects.Object.fullName) | Should -Be @($script:FormObject)
    }

    It 'recovers proved collateral even when the repository has no new version' {
        $native = New-TransferNative 'та же версия'
        $drift = 'Документ.Шум'
        $native.compare['file|attempt-1-total'] = @($script:FormObject, $drift)
        $native.compare['7|attempt-1-main-vs-cf.basis'] = @($script:FormObject, $drift)
        $native.compare['0|received-7-vs-cf'] = @($drift)
        $native.compare['7|received-7-vs-cf.basis'] = @($script:FormObject)
        foreach ($step in @(
            @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' },
            @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' },
            @{ RepositoryTransferStep = 'apply' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        @($native.calls | Select-Object -Last 4) | Should -Be @(
            '/ConfigurationRepositoryUpdateCfg', 'compare:0|received-7-vs-cf', 'compare:7|received-7-vs-cf.basis', '/UpdateDBCfg'
        )
    }

    It 'reports overlap before loading the reviewed CF even if the repository only changed its parent' {
        $native = New-TransferNative 'родитель формы'
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        $native.latest = 8
        $native.compare['7>8|repository-7-vs-8'] = @('Обработка.Проверка')
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_SCOPE_CHANGED'
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryUpdateCfg'
        $native.calls | Should -Not -Contain '/UpdateDBCfg'
    }

    It 'adopts a received version after interruption only when the entire applied result is verified' -TestCases @(
        @{ remaining = @(); expected = 'smoke-skipped' }
        @{ remaining = @('Документ.ЧужаяПравка'); expected = 'applying' }
    ) {
        param($remaining, $expected)
        $native = New-TransferNative "прерванное получение $expected"
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review'; RepositoryTransferAsIs = $true }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' }
        $native.state.repositoryTransfer.stage = 'applying'
        $native.state.repositoryTransfer | Add-Member -NotePropertyName cfCopyPath -NotePropertyValue 'C:\result\approved.cf'
        $colleague = 'Справочник.Зависимость'
        $native.latest = 8
        $native.compare['0|resume-main-vs-cf'] = @($colleague)
        $native.compare['7>8|repository-7-vs-8'] = @($colleague)
        $native.compare['0|adopt-8-vs-cf'] = @($colleague)
        $native.compare['8|adopt-8-vs-cf.basis'] = @($script:FormObject) + $remaining
        $native.compare['7|resume-basis'] = @($script:FormObject, $colleague) + $remaining
        $native.calls.Clear()

        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        Get-TransferStage $native | Should -Be $expected
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryUpdateCfg'
        if ($remaining.Count) {
            $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_UNKNOWN'
            $native.calls | Should -Not -Contain '/UpdateDBCfg'
        } else {
            $native.error | Should -BeNullOrEmpty
            $native.state.repositoryTransfer.sourceVersion | Should -Be 8
            $native.calls | Should -Contain '/UpdateDBCfg'
        }
    }

    It 'receives a disjoint version before commit and checks smoke on the refreshed database' {
        $native = New-TransferNative 'новая основа после проверки'
        foreach ($step in @(
            @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review' },
            @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' },
            @{ RepositoryTransferStep = 'apply' },
            @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $native.latest = 8
        $native.compare['7>8|repository-7-vs-8'] = @('Справочник.Зависимость')
        $native.compare['0|received-8-vs-cf'] = @('Справочник.Зависимость')
        $native.compare['0|resume-main-vs-cf'] = @('Справочник.Зависимость')
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Задача' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'applied'
        $native.state.repositoryTransfer.sourceVersion | Should -Be 8
        $native.state.repositoryTransfer.smoke | Should -BeNullOrEmpty
        $native.calls | Should -Contain '/ConfigurationRepositoryUpdateCfg'
        $native.calls | Should -Contain '/UpdateDBCfg'
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryCommit'
        $native.calls | Should -Not -Contain '/LoadConfigFromFiles'
    }

    It 'confirms one task commit and receives outside changes committed in the last write window' {
        $native = New-TransferNative 'версия во время помещения'
        foreach ($step in @(
            @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'review'; RepositoryTransferAsIs = $true },
            @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'human' },
            @{ RepositoryTransferStep = 'apply' }
        )) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $colleague = 'Справочник.Зависимость'
        $native.versionAfterCommit = 9
        $native.compare['9|committed-vs-main'] = @($colleague)
        $native.compare['0|received-9-vs-cf'] = @($colleague)
        $native.history = @(
            [pscustomobject]@{version=8;user='Коллега';comment='Зависимость';added=@();changed=@($colleague);deleted=@()},
            [pscustomobject]@{version=9;user='Разработчик';comment='Задача';added=@();changed=@($script:FormObject);deleted=@()}
        )
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Задача' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.committedVersion | Should -Be 9
        $native.state.repositoryTransfer.sourceVersion | Should -Be 9
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryCommit' }) | Should -HaveCount 1
        @($native.calls | Select-Object -Last 4) | Should -Be @(
            '/ConfigurationRepositoryUpdateCfg', 'compare:0|received-9-vs-cf', 'compare:9|received-9-vs-cf.basis', '/UpdateDBCfg'
        )
    }

    It 'asks for the Mantis issue before 1C starts, then the same transfer reaches one version with number and title: <Mode>' -TestCases @(
        @{ Mode = 'review' }, @{ Mode = 'auto' }, @{ Mode = 'setting' }
    ) {
        param($Mode)
        $native = New-TransferNative "обращение $Mode"
        $native.completion = '{ "mantis": { "mode": "required" } }'
        $native.settings = @{ ITL_APPROVAL_DELIVERY = 'auto'; ITL_APPROVAL_KB = 'auto'; ITL_APPROVAL_MANTIS = 'auto' }
        $prepare = @{ RepositoryTransferStep = 'prepare' }
        if ($Mode -ne 'setting') { $prepare.RepositoryTransferMode = $Mode }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'status' }
        $native.report | Should -Match '-TaskCompletionStep link'
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -Match '^TASK_ISSUE_REQUIRED'
        $native.failureAction | Should -Match '-TaskMantisSkipped'
        @($native.calls) | Should -BeNullOrEmpty -Because 'no lock, export or comparison starts without the answer'
        $native.state | Add-Member -NotePropertyName taskCompletion -NotePropertyValue ([pscustomobject]@{ id = 'a' * 32; issue = '63075'; title = 'Отчёт "Продажи" не строится'; skipWords = ''; postponed = ''; create = $null; at = (Get-Date).ToString('o') }) -Force
        Invoke-TransferStep $native.root $native $prepare
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.mode | Should -BeExactly $(if ($Mode -eq 'review') { 'review' } else { 'auto' })
        foreach ($step in @(@{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = $(if ($Mode -eq 'review') { 'human' } else { 'agent' }) }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' })) {
            Invoke-TransferStep $native.root $native $step
            $native.error | Should -BeNullOrEmpty
        }
        $text = '63075: Отчёт «Продажи» не строится. Исправлен отбор по складу'
        $native.history = @([pscustomobject]@{ version = 8; user = 'Разработчик'; comment = $text; added = @(); changed = @($script:FormObject); deleted = @() })
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'Исправлен отбор по складу' }
        $native.error | Should -BeNullOrEmpty
        $native.arguments['/ConfigurationRepositoryCommit'] | Should -Contain $text
        $native.report | Should -Match ([regex]::Escape($text))
        $saved = Get-Content -LiteralPath (Join-Path $native.root '.agent-1c/completion/63075.json') -Raw -Encoding utf8 | ConvertFrom-Json
        $saved.deliveries.configuration.version | Should -BeExactly '8'
        $saved.deliveries.configuration.text | Should -BeExactly $text
    }

    It 'finds the version by its full text after the answer of the commit was lost' {
        $native = New-TransferNative 'обрыв с обращением'
        $native.completion = '{ "mantis": { "mode": "required" } }'
        $native.state | Add-Member -NotePropertyName taskCompletion -NotePropertyValue ([pscustomobject]@{ id = 'b' * 32; issue = '63075'; title = 'Заголовок'; skipWords = ''; postponed = ''; create = $null; at = (Get-Date).ToString('o') }) -Force
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' })) { Invoke-TransferStep $native.root $native $step }
        $native.state.repositoryTransfer.stage = 'committing'
        $native.state.repositoryTransfer | Add-Member -NotePropertyName commitComment -NotePropertyValue '63075: Заголовок. Исправлен отбор' -Force
        $native.calls.Clear()
        $native.history = @([pscustomobject]@{ version = 8; user = 'Разработчик'; comment = '63075: Заголовок. Исправлен отбор'; added = @(); changed = @($script:FormObject); deleted = @() })
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = 'другое описание' }
        $native.error | Should -BeNullOrEmpty
        @($native.calls) | Should -Not -Contain '/ConfigurationRepositoryCommit'
        $saved = Get-Content -LiteralPath (Join-Path $native.root '.agent-1c/completion/63075.json') -Raw -Encoding utf8 | ConvertFrom-Json
        $saved.deliveries.configuration.version | Should -BeExactly '8'
    }

    It 'reconciles an interrupted commit from history without committing twice' {
        $native = New-TransferNative 'обрыв'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        $native.state.repositoryTransfer.stage = 'committing'
        $native.state.repositoryTransfer | Add-Member -NotePropertyName commitComment -NotePropertyValue '1: Задача' -Force
        $native.calls.Clear()
        $native.history = @(
            [pscustomobject]@{ version = 8; user = 'Разработчик'; comment = '1: Задача'; added = @(); changed = @($script:FormObject); deleted = @() },
            [pscustomobject]@{ version = 9; user = 'Разработчик'; comment = '1: Задача'; added = @(); changed = @($script:FormObject); deleted = @() })
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_COMMIT_AMBIGUOUS'
        $native.history = @($native.history[0])
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.committedVersion | Should -Be 8
        @($native.calls) | Should -Not -Contain '/ConfigurationRepositoryCommit'
        # The capture is released only after the version was compared with the infobase and the CF.
        $native.arguments['/ConfigurationRepositoryUnLock'][-1] | Should -Be '-force'
        @(([xml]$native.unlockedList).Objects.ChildNodes | ForEach-Object { $_.fullName }) | Should -Be @($script:FormObject)
        $calls = @($native.calls)
        $calls[-2..-1] | Should -Be @('/ConfigurationRepositoryUnLock', '/UpdateDBCfg')
        $calls | Should -Contain 'compare:8|committed-vs-main'
        $calls | Should -Contain 'compare:0|reconciled-vs-cf'
    }

    It 'handles captures of a version created by an interrupted commit: <Case>' -TestCases @(
        @{ Case = 'different content keeps them'; Difference = $true; Newer = $false; UnlockError = ''; Expected = '^REPOSITORY_TRANSFER_COMMIT_INCOMPLETE'; Stage = 'committing'; Unlocks = 0 },
        @{ Case = 'a newer version proves the release'; Difference = $false; Newer = $true; UnlockError = ''; Expected = '^$'; Stage = 'committed'; Unlocks = 0 },
        @{ Case = 'a failed release resumes without a second commit'; Difference = $false; Newer = $false; UnlockError = 'Ошибка отмены захвата объектов в хранилище'; Expected = '^REPOSITORY_TRANSFER_CAPTURE_NOT_RELEASED'; Stage = 'committing'; Unlocks = 1 }
    ) {
        param($Case, $Difference, $Newer, $UnlockError, $Expected, $Stage, $Unlocks)
        $native = New-TransferNative "захват $Stage $Unlocks $Newer"
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        $native.state.repositoryTransfer.stage = 'committing'
        $native.state.repositoryTransfer | Add-Member -NotePropertyName commitComment -NotePropertyValue '1: Задача' -Force
        $native.history = @([pscustomobject]@{ version = 8; user = 'Разработчик'; comment = '1: Задача'; added = @(); changed = @($script:FormObject); deleted = @() })
        if ($Newer) { $native.history += [pscustomobject]@{ version = 9; user = 'Коллега'; comment = 'Позже'; added = @(); changed = @($script:FormObject); deleted = @() } }
        if ($Difference) { $native.compare['8|committed-vs-main'] = @($script:FormObject) }
        $native.unlockError = $UnlockError
        $native.calls.Clear()
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit' }
        $native.error | Should -Match $Expected
        Get-TransferStage $native | Should -Be $Stage
        @($native.calls | Where-Object { $_ -eq '/ConfigurationRepositoryUnLock' }) | Should -HaveCount $Unlocks
        if ($UnlockError) {
            $native.failureAction | Should -Match 'Версия 8.*commit'
            $native.unlockError = ''
            Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'commit' }
            $native.error | Should -BeNullOrEmpty
            Get-TransferStage $native | Should -Be 'committed'
        }
        @($native.calls) | Should -Not -Contain '/ConfigurationRepositoryCommit'
    }

    It 'puts nested descriptors beside a listed owner without loading them' {
        # PM5 itldev/branch10 and branch7, 2026-12-23..24: Designer refused the owner because its
        # unchanged forms and subsystems were absent from the isolated directory.
        $native = New-TransferNative 'вложенные описания'
        $native.objects = @('Обработка.Проверка')
        $native.relativePaths['Обработка.Проверка'] = 'DataProcessors/Проверка.xml'
        $native.compare['file|attempt-1-total'] = $native.objects
        $native.inspectLoad = $true
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $record = $native.state.repositoryTransfer
        $extra = @('Configuration.xml', 'DataProcessors/Проверка/Forms/Старая форма.xml', 'DataProcessors/Проверка/Ext/Help.xml', 'DataProcessors/Проверка/Forms/Старая форма/Ext/Form.xml',
            'DataProcessors/Посторонняя.xml', 'DataProcessors/Проверка/Subsystems/Первая.xml', 'DataProcessors/Проверка/Subsystems/Первая/Subsystems/Вторая.xml')
        foreach ($relative in $extra) {
            $path = Join-Path $record.exportPath $relative
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
            [IO.File]::WriteAllText($path, $relative)
        }
        $record.rootRequired = $true
        $record.loadPaths = @($record.loadPaths) + (Join-Path $record.exportPath 'Configuration.xml')
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -BeNullOrEmpty
        $temporary = $native.arguments['/LoadConfigFromFiles'][1]
        $relativeTo = { param($Paths) @($Paths | ForEach-Object { $_.Substring($temporary.Length + 1).Replace('\', '/') } | Sort-Object) }
        & $relativeTo $native.listedFiles | Should -Be @('Configuration.xml', 'DataProcessors/Проверка.xml')
        & $relativeTo $native.loadedFiles | Should -Be @(@('Configuration.xml', 'DataProcessors/Проверка.xml', $extra[1], $extra[5], $extra[6]) | Sort-Object)
    }

    It 'transfers only the module of a form that the CF records differently, unless the repository form changed too' {
        # PM5 itldev/branch10, 2026-12-23: two Gantt charts share a nested table name, so XML loses the
        # source of their search strings and the CF can never equal the repository.
        $native = New-TransferNative 'модуль формы'
        $native.relativePaths[$script:FormObject] = 'DataProcessors/Проверка/Forms/Основная/Ext/Form/Module.bsl'
        $line = { param([string[]]$Sections) (@("`t- ***Конфигурация.Тест", "`t`t- ***Обработка.Проверка", "`t`t`t- ***$script:FormObject") + @($Sections | ForEach-Object { "`t`t`t`t- $_" })) -join "`n" }
        $elements = '***Элементы'; $module = 'Модуль - Различаются значения'
        $native.reports['file|attempt-1-total'] = & $line @($elements, $module)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }
        $native.error | Should -BeNullOrEmpty
        $native.state.repositoryTransfer.moduleForms | Should -Be @($script:FormObject)
        $native.state.repositoryTransfer.keptFormContent | Should -Be @($script:FormObject)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }

        # The module itself did not arrive.
        $native.reports['0|attempt-1-main-vs-cf'] = & $line @($elements, $module)
        $native.reports['7|attempt-1-main-vs-cf.basis'] = & $line @($module)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_MISMATCH'
        # The form elements differ from the repository version as well.
        $native.reports['0|attempt-1-main-vs-cf'] = & $line @($elements)
        $native.reports['7|attempt-1-main-vs-cf.basis'] = & $line @($elements, $module)
        $native.reports['0|resume-main-vs-cf'] = & $line @($elements)
        $native.reports['7|resume-main-vs-cf.basis'] = & $line @($elements, $module)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_MISMATCH'
        $native.calls | Should -Not -Contain '/UpdateDBCfg'

        $native.reports['7|attempt-1-main-vs-cf.basis'] = & $line @($module)
        $native.reports['7|resume-main-vs-cf.basis'] = & $line @($module)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'applied'
        $native.state.repositoryTransfer.applied.moduleForms | Should -Be @($script:FormObject)

        # Returning such a form restores its module and leaves the rest alone.
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'failed' }
        $native.versionFiles = @{ 'DataProcessors\Проверка\Forms\Основная.xml' = 'описание'; 'DataProcessors\Проверка\Forms\Основная\Ext\Form.xml' = 'элементы'; 'DataProcessors\Проверка\Forms\Основная\Ext\Form\Module.bsl' = 'модуль' }
        $native.reports['7|release-before'] = & $line @($module)
        $native.inspectLoad = $true
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'release' }
        $native.error | Should -BeNullOrEmpty
        @($native.listedFiles | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('Module.bsl')
        @($native.loadedFiles | ForEach-Object { Split-Path -Leaf $_ }) | Should -Not -Contain 'Form.xml'
    }

    It 'returns an unfinished load from the database configuration, without XML files' {
        $native = New-TransferNative 'возврат до обновления базы'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' })) {
            Invoke-TransferStep $native.root $native $step
        }
        $native.compare['0|attempt-1-main-vs-cf'] = @($script:FormObject)
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'apply' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_APPLY_MISMATCH'
        $native.report | Should -Not -Match 'RollbackCfg'

        # Somebody else's edits would be lost, so they stop the return first.
        $native.compare['7|release-before'] = @($script:FormObject, 'Справочник.РучнаяПравка')
        $native.compare['7|release-after'] = @('Справочник.РучнаяПравка')
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'release' }
        $native.calls | Should -Not -Contain '/RollbackCfg'
        $native.state.repositoryTransfer.stage = 'applying'

        $native.compare['7|release-before'] = @($script:FormObject)
        $native.compare.Remove('7|release-after')
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'release' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'deferred'
        @($native.calls) | Should -Be @('compare:7|release-before', '/RollbackCfg', 'compare:7|release-rollback', '/UpdateDBCfg')

        # /UpdateDBCfg had finished before the interruption: the rollback changes nothing.
        $native.state.repositoryTransfer.stage = 'applying'
        $native.compare['7|release-rollback'] = @($script:FormObject)
        $native.versionFiles = @{ 'DataProcessors\Проверка\Forms\Основная.xml' = 'версия хранилища' }
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'release' }
        $native.error | Should -BeNullOrEmpty
        $native.calls | Should -Contain '/LoadConfigFromFiles'
    }

    It 'restores a root transfer together with the descriptors named by its owner' {
        $native = New-TransferNative 'возврат корня'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'failed' })) {
            Invoke-TransferStep $native.root $native $step
        }
        $native.state.repositoryTransfer.applied.rootRequired = $true
        $native.state.repositoryTransfer.applied.objects = @('Обработка.Проверка')
        $descriptor = { param([string]$Kind, [string]$Name, [string]$Children) "<MetaDataObject><$Kind><Properties><Name>$Name</Name></Properties><ChildObjects>$Children</ChildObjects></$Kind></MetaDataObject>" }
        [IO.File]::WriteAllText((Join-Path $native.state.repositoryTransfer.exportPath 'Configuration.xml'), (& $descriptor 'Configuration' 'Тест' '<DataProcessor>Проверка</DataProcessor>'))
        $native.versionFiles = @{
            'Configuration.xml' = (& $descriptor 'Configuration' 'Тест' '<DataProcessor>Проверка</DataProcessor>')
            'DataProcessors\Проверка.xml' = (& $descriptor 'DataProcessor' 'Проверка' '<Attribute><Properties/></Attribute><Form>Старая форма</Form>')
        }
        $nested = 'DataProcessors\Проверка\Forms\Старая форма.xml'
        $native.nestedFiles = @{ $nested = (& $descriptor 'Form' 'Старая форма' '') }
        $native.compare['7|release-before'] = @('Обработка.Проверка')
        $native.inspectLoad = $true
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'release' }
        $native.error | Should -BeNullOrEmpty
        @($native.listedFiles | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object) | Should -Be @('Configuration.xml', 'Проверка.xml')
        @($native.loadedFiles | ForEach-Object { Split-Path -Leaf $_ }) | Should -Contain 'Старая форма.xml'
    }

    It 'trusts a reported commit after an interruption only for exactly the checked objects: <Case>' -TestCases @(
        @{ Case = 'the next version'; Version = 8; Objects = @('form'); Log = 'Помещение изменений объектов в хранилище успешно завершено'; Trusted = $true },
        @{ Case = 'a version after somebody else'; Version = 9; Objects = @('form'); Log = 'Помещение изменений объектов в хранилище успешно завершено'; Trusted = $false },
        @{ Case = 'no success message'; Version = 8; Objects = @('form'); Log = ''; Trusted = $false }
        @{ Case = 'an incomplete version'; Version = 8; Objects = @('form', 'Константа.Вторая'); Log = 'Помещение изменений объектов в хранилище успешно завершено'; Trusted = $false }
    ) {
        param($Case, $Version, $Objects, $Log, $Trusted)
        # PM5 2-branch2, 2026-12-22: three hours of reading back version 9015, repeated after every interruption.
        $native = New-TransferNative "сообщённое помещение $Version $($Objects.Count) $($Log.Length)"
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' }, @{ RepositoryTransferStep = 'smoke'; RepositoryTransferSmoke = 'passed' })) {
            Invoke-TransferStep $native.root $native $step
        }
        $native.commitLog = $Log
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit'; RepositoryTransferComment = '1: Задача' }
        $native.error | Should -Match '^REPOSITORY_TRANSFER_COMMIT_UNCONFIRMED' -Because 'the history was unavailable'
        $native.history = @([pscustomobject]@{ version = $Version; user = 'Разработчик'; comment = '1: Задача'; added = @(); changed = @($script:FormObject); deleted = @() })
        $native.state.repositoryTransfer.objects = @($Objects | ForEach-Object { if ($_ -eq 'form') { $script:FormObject } else { $_ } })
        $native.calls.Clear()
        Invoke-TransferStep $native.root $native @{ RepositoryTransferStep = 'commit' }
        $native.error | Should -BeNullOrEmpty
        Get-TransferStage $native | Should -Be 'committed'
        $native.state.repositoryTransfer.committedVersion | Should -Be $Version
        $native.calls | Should -Not -Contain '/ConfigurationRepositoryCommit'
        ($native.calls -contains "compare:$Version|committed-vs-main") | Should -Be (-not $Trusted)
        ($native.calls -contains '/ConfigurationRepositoryUnLock') | Should -Be (-not $Trusted)
    }

    It 'cancels without rollback and keeps the locks' {
        $native = New-TransferNative 'отмена'
        foreach ($step in @(@{ RepositoryTransferStep = 'prepare'; RepositoryTransferMode = 'auto' }, @{ RepositoryTransferStep = 'approve'; RepositoryTransferDecidedBy = 'agent' }, @{ RepositoryTransferStep = 'apply' })) {
            Invoke-TransferStep -Root $native.root -Native $native -Parameters $step
        }
        $native.calls.Clear()
        Invoke-TransferStep -Root $native.root -Native $native -Parameters @{ RepositoryTransferStep = 'cancel'; RepositoryTransferComment = 'передумали' }
        Get-TransferStage $native | Should -Be 'cancelled'
        $native.state.repositoryTransfer.cancelled | Should -Not -BeNullOrEmpty
        @($native.calls | Where-Object { $_ -match 'UnLock|LoadConfig|Rollback' }).Count | Should -Be 0
    }
}
