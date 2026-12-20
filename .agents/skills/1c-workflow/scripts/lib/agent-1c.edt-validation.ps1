# Optional development feedback. Never contributes to Gate 6 platform evidence.
function Get-ItlEdtSettings {
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not $local) { return }
    $path = Join-Path $local 'ITL\edt-validation.json'
    if (-not [IO.File]::Exists($path)) { return }
    $config = [IO.File]::ReadAllText($path,[Text.UTF8Encoding]::new($false,$true)) | ConvertFrom-Json
    if ($config.enabled -ne $true -or $config.enabled -isnot [bool] -or
        @($config.roots) -inotcontains $script:ProjectRoot) { return }
    $url = [Uri]$config.url
    if (-not $url.IsAbsoluteUri -or $url.UserInfo -or $url.Query -or $url.Fragment -or
        ($url.Scheme -ne 'https' -and ($url.Scheme -ne 'http' -or $url.Host -ne '127.0.0.1')) -or
        $config.PSObject.Properties.Name -contains 'token') { throw 'EDT token is not supported in no-auth mode' }
    if ([Diagnostics.FileVersionInfo]::GetVersionInfo((Get-PlatformPath)).FileVersion -notmatch '^8\.3\.27\.') {
        throw 'EDT target version unavailable'
    }
    return $config
}

function Read-ItlEdtInput {
    param([hashtable]$Work,[string]$Path,[switch]$Optional)
    $full = Resolve-ItlPlatformEvidencePath -Path $Path -BaseRoot $Work.root -ContainedRoot $Work.root
    if ($Optional -and -not [IO.File]::Exists($full)) {
        if ($Work.missing.Count -ge 512) { throw 'EDT dependency budget exceeded' }
        $Work.missing.Add($full)
        return
    }
    $Work.bytes += ([IO.FileInfo]$full).Length
    if ($Work.bytes -gt 32MB -or $Work.hashes.Count -ge 512) { throw 'EDT context budget exceeded' }
    $bytes = [IO.File]::ReadAllBytes($full)
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes).TrimStart([char]0xFEFF)
    $digest = Get-AiRulesBytesSha256 -Bytes $bytes
    if ($Work.hashes.ContainsKey($full) -and $Work.hashes[$full] -cne $digest) { throw 'EDT dependency changed' }
    $Work.hashes[$full] = $digest
    return $text
}

function Add-ItlEdtMetadata {
    param([hashtable]$Work,[string]$Path)
    if (-not $Work.context.Contains($Path)) {
        $xml = Read-ItlEdtInput $Work $Path
        $null = Read-ItlPlatformImpactXml $xml
        $Work.context[$Path] = $xml
    }
}

function Add-ItlEdtInterfaces {
    param([hashtable]$Work,[hashtable]$Calls)
    foreach ($name in @($Calls.Keys | Sort-Object)) {
        $rel = "CommonModules/$name/Ext/Module.bsl"
        if ($Work.loaded -icontains $rel) { continue }
        $text = Read-ItlEdtInput $Work $rel -Optional
        if (-not $text) { $Work.incomplete=$true; continue }
        $descriptor = Read-ItlEdtInput $Work "CommonModules/$name.xml"
        $canonical = (Read-ItlPlatformImpactXml $descriptor).MetaDataObject.CommonModule.Properties.Name
        if ($canonical -ine $name) { throw 'Unexpected EDT module name' }
        $Work.context["CommonModules/$canonical.xml"] = $descriptor
        $wanted = $Calls[$name]
        $stub = [Text.StringBuilder]::new()
        $headers = [regex]::Matches($text,'(?im)^[ \t]*(Функция|Процедура|Function|Procedure)\s+(\w+)\s*\(([^()]{0,2048}?)\)\s*(?:Экспорт|Export)\b')
        foreach ($header in $headers) {
            $method = $header.Groups[2].Value
            if (-not $wanted.ContainsKey($method)) { continue }
            # Only a declaration. Never forward a dependency method body.
            if ($header.Groups[3].Value -match '(?im)//|;|#|&|^\s*(Функция|Процедура|Function|Procedure)\b') { continue }
            $wanted.Remove($method)
            [void]$stub.AppendLine($header.Value)
            if ($header.Groups[1].Value -in @('Функция','Function')) {
                [void]$stub.AppendLine('Возврат Неопределено;').AppendLine('КонецФункции')
            } else { [void]$stub.AppendLine('КонецПроцедуры') }
        }
        if ($wanted.Count) { $Work.incomplete=$true }
        if ($stub.Length) { $Work.context["CommonModules/$canonical/Ext/Module.bsl"]=$stub.ToString() }
    }
}

function New-ItlEdtRequest {
    param([object]$ChangeSet)
    $base = $ChangeSet.previousTreeObjectId
    $head = $ChangeSet.currentTreeObjectId
    foreach ($tree in @($base,$head)) {
        if ($tree -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$') { throw 'Missing EDT revision' }
    }
    $targets = @($ChangeSet.files | Where-Object { $_ -clike '*.bsl' })
    if (-not $targets.Count -or $targets.Count -gt 32) { return }
    $raw = @(Get-GitPathListAt -Root $script:ProjectRoot -CheckFileScan -Arguments @(
        'diff','--raw','-z','--no-abbrev','--no-renames','--no-ext-diff','--no-textconv',
        '--ignore-submodules=none',$base,$head,'--'))
    $edits = @{}
    for ($i=0; $i -lt $raw.Count; $i+=2) {
        $path=$raw[$i+1]
        if ($targets -cnotcontains $path) { continue }
        if ($raw[$i] -cnotmatch '^:100644 100644 ([a-f0-9]{40,64}) ([a-f0-9]{40,64}) M$') { throw 'Unsupported EDT delta' }
        $edits[$path]=@($Matches[1],$Matches[2])
    }
    if ($edits.Count -ne $targets.Count) { throw 'Incomplete EDT revision' }
    $work=@{root=$ChangeSet.absoluteExportPath;hashes=@{};missing=[Collections.Generic.List[string]]::new()
        loaded=@();bytes=0L;context=[ordered]@{};incomplete=$false}
    $beforeAfter=@()
    $currentBytes=0L
    foreach ($path in $targets) {
        if ($path -cnotmatch '^(?:CommonModules|CommonForms|Catalogs|Documents|DataProcessors|Reports|InformationRegisters|AccumulationRegisters)/\w+/(?:Forms/\w+/)?Ext/(?:Form/Module|Module|ObjectModule|ManagerModule|RecordSetModule)\.bsl$') {
            throw 'Unsupported EDT module'
        }
        $absolute=Resolve-ItlPlatformEvidencePath $path $work.root $work.root
        $currentBytes+=([IO.FileInfo]$absolute).Length
        if ($currentBytes -gt 4MB -or ([IO.FileInfo]$absolute).Length -gt 2MB) { throw 'Large EDT input' }
        $beforeAfter += $edits[$path]
    }
    $blobs=Get-GitBlobBytesBatch -ObjectIds $beforeAfter
    $calls=@{}
    $required=@{}
    $metadata=@{Справочники='Catalogs';Перечисления='Enums';Документы='Documents';РегистрыСведений='InformationRegisters'}
    $files=@()
    foreach ($path in $targets) {
        $scope=$path.Split('/')
        $required[$scope[0]+'/'+$scope[1]+'.xml']=$true
    }
    foreach ($path in $targets) {
        $text=Read-ItlEdtInput $work $path
        $left=$blobs[$edits[$path][0]]
        $right=$blobs[$edits[$path][1]]
        $absolute=Resolve-ItlPlatformEvidencePath $path $work.root $work.root
        if ($left.Length -gt 2MB -or (Get-AiRulesBytesSha256 -Bytes $right) -cne $work.hashes[$absolute]) { throw 'EDT input drift' }
        if (Test-ItlEquivalentModuleFile -Path $path -Before $left -After $right) { continue }
        $before=[Text.UTF8Encoding]::new($false,$true).GetString($left).TrimStart([char]0xFEFF)
        $work.loaded += $path
        $files += [ordered]@{path=$path;before=$before;after=$text}
        $parts=$path.Split('/')
        Add-ItlEdtMetadata $work ($parts[0]+'/'+$parts[1]+'.xml')
        if ($path.EndsWith('/Ext/Form/Module.bsl')) {
            if ($parts.Length -eq 7) { Add-ItlEdtMetadata $work (($parts[0..3] -join '/')+'.xml') }
            Add-ItlEdtMetadata $work ($path.Substring(0,$path.Length-'/Module.bsl'.Length)+'.xml')
        }
        foreach ($revision in @($text,$before)) {
            $clean=[regex]::Replace($revision,'//[^\r\n]*|"(?:[^"]|"")*"',' ')
            foreach ($m in [regex]::Matches($clean,'(?<![\w.])(\w+)\s*\.\s*(\w+)\s*(\()?')) {
                $name=$m.Groups[1].Value
                $method=$m.Groups[2].Value
                if ($metadata.ContainsKey($name)) {
                    $rel=$metadata[$name]+'/'+$method+'.xml'
                    if ($required.ContainsKey($rel) -or $work.context.Contains($rel)) { continue }
                    $descriptor=Read-ItlEdtInput $work $rel -Optional
                    if (-not $descriptor) { $work.incomplete=$true;continue }
                    $doc=Read-ItlPlatformImpactXml $descriptor
                    $obj=$doc.DocumentElement.SelectSingleNode('*')
                    $declared=$obj.SelectSingleNode("*[local-name()='Properties']/*[local-name()='Name']").InnerText
                    if ($declared -ine $method) { throw 'Unexpected metadata name' }
                    $child=$obj.SelectSingleNode("*[local-name()='ChildObjects']")
                    if ($child -and $metadata[$name] -ne 'Enums') { $child.RemoveAll() }
                    $work.context[$metadata[$name]+'/'+$declared+'.xml']=$doc.OuterXml
                } elseif ($m.Groups[3].Success -and $name -match '^[\p{L}_]\w{0,109}$') {
                    if (-not $calls.ContainsKey($name)) { $calls[$name]=@{} }
                    $calls[$name][$method]=$true
                }
            }
        }
    }
    if (-not $files.Count) { return }
    Add-ItlEdtInterfaces $work $calls
    $data=[ordered]@{version='8.3.27';files=$files;context=$work.context;incomplete=$work.incomplete}
    $payload=ConvertTo-Json -InputObject $data -Depth 6 -Compress
    if ([Text.Encoding]::UTF8.GetByteCount($payload) -gt 8MB) { throw 'EDT packet budget exceeded' }
    return [pscustomobject]@{payload=$payload;hashes=$work.hashes;missing=$work.missing;targets=@($files.path)
        id=[guid]::NewGuid().ToString('N');digest=Get-StringSha256 $payload}
}

function Invoke-ItlEdtMcp {
    param([object]$Settings,[object]$Request)
    Add-Type -AssemblyName System.Net.Http
    $handler=[Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect=$false
    $handler.UseProxy=$false
    $client=[Net.Http.HttpClient]::new($handler)
    $client.MaxResponseContentBufferSize=1MB
    $cancel=[Threading.CancellationTokenSource]::new(90000)
    try {
        $client.DefaultRequestHeaders.Accept.ParseAdd('application/json, text/event-stream')
        $commands=@(
            @{id=1;method='initialize';params=@{protocolVersion='2025-06-18';capabilities=@{};clientInfo=@{name='itl';version='1'}}}
            @{method='notifications/initialized'}
            @{id=2;method='tools/call';params=@{name='validate_bsl';arguments=@{package=$Request.payload;request_id=$Request.id}}}
        )
        foreach ($cmd in $commands) {
            $cmd.jsonrpc='2.0'
            $body=[Net.Http.StringContent]::new((ConvertTo-Json -InputObject $cmd -Compress -Depth 7),[Text.Encoding]::UTF8,'application/json')
            $response=$null
            try {
                $response=$client.PostAsync([Uri]$Settings.url,$body,$cancel.Token).GetAwaiter().GetResult()
                if (-not $response.IsSuccessStatusCode) { throw 'EDT transport' }
                if (-not $cmd.ContainsKey('id')) { continue }
                $raw=$response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
                $reply=[Text.UTF8Encoding]::new($false,$true).GetString($raw)|ConvertFrom-Json
                if ($reply.id -ne $cmd.id -or $reply.jsonrpc -cne '2.0') { throw 'EDT correlation' }
                if ($cmd.id -eq 1) {
                    if ($reply.result.protocolVersion -cne '2025-06-18') { throw 'EDT protocol' }
                    $client.DefaultRequestHeaders.Add('MCP-Protocol-Version','2025-06-18')
                } else {
                    if ($reply.result.isError) { throw 'EDT validation failed' }
                    return $reply.result.structuredContent
                }
            } finally {
                if ($null -ne $response) { $response.Dispose() }
                $body.Dispose()
            }
        }
    } finally { $client.Dispose();$cancel.Dispose() }
}

function Get-ItlEdtObservation {
    param([object]$Request,[object]$Reply)
    if ($Reply.requestId -isnot [string] -or $Reply.digest -isnot [string] -or $Reply.requestId -cne $Request.id -or $Reply.digest -cne $Request.digest -or
        $Reply.protocol -ne 1 -or $Reply.nativeVerified -isnot [bool] -or $Reply.nativeVerified -or
        $Reply.status -cnotin @('partial','observed') -or $Reply.count -lt 0 -or
        $Reply.findings -isnot [array] -or $Reply.findings.Count -ne [Math]::Min(24,[int]$Reply.count)) {
        throw 'Invalid EDT observation'
    }
    foreach ($path in $Request.hashes.Keys) {
        if ((Get-ItlPlatformEvidenceHash $path) -cne $Request.hashes[$path]) { throw 'Changed EDT input' }
    }
    foreach ($path in $Request.missing) {
        if ([IO.File]::Exists($path)) { throw 'New EDT dependency' }
    }
    $confirmed=$false
    $locations=@{}
    $lines=@()
    foreach ($d in $Reply.findings) {
        if ($d.path -isnot [string] -or $Request.targets -cnotcontains $d.path -or
            ($d.line -isnot [int] -and $d.line -isnot [long]) -or $d.line -lt 0 -or $d.tool -cnotin @('edt','syntaxcheck')) {
            throw 'Unexpected EDT location'
        }
        if ($d.confirmed -is [bool] -and $d.confirmed -and $d.syntax -is [bool] -and $d.syntax -and
            $d.line -gt 0 -and $Reply.coverage.edt -is [bool] -and $Reply.coverage.edt -and
            $Reply.coverage.syntaxcheck -is [bool] -and $Reply.coverage.syntaxcheck) {
            $key="$($d.path)|$($d.line)"
            if ($locations.ContainsKey($key) -and $locations[$key] -cne $d.tool) { $confirmed=$true }
            $locations[$key]=$d.tool
        }
        if ($lines.Count -lt 5) {
            $message=([string]$d.message -replace '[\p{C}\r\n]',' ')
            $lines+=("$($d.tool) $($d.path)($($d.line)) "+$message.Substring(0,[Math]::Min(200,$message.Length)))
        }
    }
    $summary="EDT=$($Reply.coverage.edt), syntaxcheck=$($Reply.coverage.syntaxcheck), неполный контекст=$($Reply.incompleteContext), новых замечаний=$($Reply.count)."
    return [pscustomobject]@{stop=$confirmed;detail=(@($summary)+$lines -join [Environment]::NewLine)}
}

function Invoke-ItlEdtPreflight {
    param([object]$State,[object]$ChangeSet,[string]$InfoBasePath,[string]$InfoBaseKind)
    $script:ItlEdtPreflightPassed = $false
    try {
        $settings=Get-ItlEdtSettings
        if (-not $settings -or $InfoBaseKind -cne 'file' -or $InfoBasePath -cne $State.devBranchInfoBasePath -or
            -not (Test-ItlPreviewTarget $State)) { return $false }
        $request=New-ItlEdtRequest $ChangeSet
        if (-not $request) { return $false }
        Set-RunStage -Stage 'config-load.edt' -Detail 'Checking changed BSL with the configured EDT service.'
        $reply=Invoke-WithRunStatusHeartbeat -Body { Invoke-ItlEdtMcp $settings $request }
        $observation=Get-ItlEdtObservation $request $reply
    } catch {
        $script:ItlEdtObservation='Ранняя проверка BSL недоступна или входные данные изменились. Продолжена штатная проверка.'
        Write-Warning $script:ItlEdtObservation -WarningAction Continue
        return $false
    }
    $script:ItlEdtObservation=$observation.detail
    $script:ItlEdtPreflightPassed = $true
    Write-Host $observation.detail
    if ($observation.stop) {
        throw ("ITL_EDT_SYNTAX: исправьте новую синтаксическую ошибку и повторите /itl-check -Fast. Для штатной проверки платформой выполните /itl-check без -Fast. " + $observation.detail)
    }
    return $true
}
