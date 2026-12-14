# Stateless source-impact proof for operation-local legacy diagnostics. Native
# checks remain authoritative; an unknown surface selects their strict fallback.
function Get-ItlPlatformImpactBslSurface {
    param([string]$Text,[switch]$Preview,[object]$ExistingNames=$null)
    $tokens = [Collections.Generic.List[object]]::new()
    $line = 1
    for ($i=0; $i -lt $Text.Length;) {
        $c = $Text[$i]
        if ($c -eq [char]0) { throw 'BSL_NUL_UNRESOLVED' }
        if ($c -eq "`n") { $line++; $i++; continue }
        if ([char]::IsWhiteSpace($c) -or $c -eq [char]0xFEFF) { $i++; continue }
        if ($c -eq '/' -and $i+1 -lt $Text.Length -and $Text[$i+1] -eq '/') {
            while ($i -lt $Text.Length -and $Text[$i] -ne "`n") { $i++ }
            continue
        }
        $start = $i; $tokenLine = $line; $kind = 'symbol'
        if ($c -eq '"') {
            $kind = 'string'; $i++; $closed = $false
            while ($i -lt $Text.Length) {
                if ($Text[$i] -eq '"') {
                    if ($i+1 -lt $Text.Length -and $Text[$i+1] -eq '"') { $i+=2; continue }
                    $i++; $closed=$true; break
                }
                if ($Text[$i] -eq "`n") { $line++ }
                $i++
            }
            if (-not $closed) { throw 'BSL_STRING_UNRESOLVED' }
        } elseif ([char]::IsLetter($c) -or $c -eq '_') {
            $kind = 'identifier'; $i++
            while ($i -lt $Text.Length -and ([char]::IsLetterOrDigit($Text[$i]) -or $Text[$i] -eq '_')) { $i++ }
        } else { $i++ }
        $tokens.Add([pscustomobject]@{text=$Text.Substring($start,$i-$start);kind=$kind;line=$tokenLine})
    }
    if ($Preview) {
        Assert-ItlPreviewStructure -Tokens $tokens
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    }
    $surface = [Collections.Generic.List[string]]::new()
    $exports = [Collections.Generic.List[string]]::new()
    for ($i=0; $i -lt $tokens.Count;) {
        $token=$tokens[$i]
        if ($token.kind -eq 'identifier' -and $token.text -match '^(?i:Процедура|Функция|Procedure|Function)$') {
            $routineKind=$token.text; $headerStart=$i
            if ($i+2 -ge $tokens.Count -or $tokens[$i+1].kind -ne 'identifier' -or $tokens[$i+2].text -cne '(') { throw 'BSL_DECLARATION_UNRESOLVED' }
            $name=$tokens[$i+1].text; $i+=2; $depth=0
            if ($Preview -and -not $names.Add($name)) { throw 'BSL_DUPLICATE_DECLARATION' }
            do {
                if ($tokens[$i].kind -eq 'symbol' -and $tokens[$i].text -ceq '(') { $depth++ }
                if ($tokens[$i].kind -eq 'symbol' -and $tokens[$i].text -ceq ')') { $depth-- }
                $i++
                if ($i -ge $tokens.Count -and $depth -gt 0) { throw 'BSL_HEADER_UNRESOLVED' }
            } while ($depth -gt 0)
            if ($i -lt $tokens.Count -and $tokens[$i].kind -eq 'identifier' -and $tokens[$i].text -match '^(?i:Экспорт|Export)$') { $exports.Add($name); $i++ }
            # The legacy impact comparison never elides a new declaration.
            # Only a provisional body check may add a private helper. Keep
            # every existing signature and any exported addition visible.
            $addedLocal = $Preview -and $null -ne $ExistingNames -and -not $ExistingNames.Contains($name) -and
                $tokens[$i-1].text -ceq ')'
            if ($addedLocal) {
                if ($surface.Count -and $surface[$surface.Count-1] -in @('Асинх','Async')) { $surface.RemoveAt($surface.Count-1) }
                if ($surface.Count -ge 2 -and $surface[$surface.Count-2] -ceq '&' -and
                    $surface[$surface.Count-1] -match '^(НаКлиенте|НаСервере|НаСервереБезКонтекста|НаКлиентеНаСервереБезКонтекста|НаКлиентеНаСервере|AtClient|AtServer|AtServerNoContext|AtClientAtServerNoContext|AtClientAtServer)$') {
                    $surface.RemoveRange($surface.Count-2,2)
                }
            } else {
                for ($h=$headerStart; $h -lt $i; $h++) { $surface.Add($tokens[$h].text) }
            }
            $endPattern = if ($routineKind -match '^(?i:Процедура|Procedure)$') { '^(?i:КонецПроцедуры|EndProcedure)$' } else { '^(?i:КонецФункции|EndFunction)$' }
            $ended=$false
            while ($i -lt $tokens.Count) {
                $bodyToken=$tokens[$i]
                if ($bodyToken.kind -eq 'identifier' -and $bodyToken.text -match $endPattern) {
                    if (-not $addedLocal) { $surface.Add($bodyToken.text) }
                    $i++; $ended=$true; break
                }
                if ($bodyToken.kind -eq 'identifier' -and $bodyToken.text -match '^(?i:Процедура|Функция|Procedure|Function|КонецПроцедуры|КонецФункции|EndProcedure|EndFunction)$') { throw 'BSL_ROUTINE_BOUNDARY_UNRESOLVED' }
                # Conditional compilation can change availability. It is not a
                # body-only proof when any directive differs, even inside a body.
                if ($Preview -and $bodyToken.text -ceq '&') { throw 'BSL_PREVIEW_ANNOTATION' }
                if ($bodyToken.kind -eq 'symbol' -and $bodyToken.text -ceq '#') {
                    $directiveLine=$bodyToken.line
                    while ($i -lt $tokens.Count -and $tokens[$i].line -eq $directiveLine) { $surface.Add($tokens[$i].text); $i++ }
                } else { $i++ }
            }
            if (-not $ended) { throw 'BSL_ROUTINE_END_UNRESOLVED' }
        } else { $surface.Add($token.text); $i++ }
    }
    $result = [pscustomobject]@{surface=[string]::Join([string][char]0,$surface.ToArray());exportedNames=@($exports.ToArray())}
    if ($Preview) { $result | Add-Member -NotePropertyName declaredNames -NotePropertyValue $names }
    return $result
}

function Read-ItlPlatformImpactXml {
    param([string]$Text,[switch]$PreserveWhitespace)
    $xml=[Xml.XmlDocument]::new(); $xml.XmlResolver=$null; $xml.PreserveWhitespace=[bool]$PreserveWhitespace
    $settings=[Xml.XmlReaderSettings]::new(); $settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit; $settings.XmlResolver=$null
    $reader=[Xml.XmlReader]::Create([IO.StringReader]::new($Text.TrimStart([char]0xFEFF)),$settings)
    try { $xml.Load($reader) } finally { $reader.Dispose() }
    return ,$xml
}

function Get-ItlPlatformImpactInventory {
    param([string]$ProjectRoot,[string]$TreeObjectId)
    $files=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($record in @(Get-GitPathListAt -Root $ProjectRoot -Arguments @('ls-tree','-r','-z',$TreeObjectId))) {
        $entry=[regex]::Match($record,'^(?<mode>100644|100755) blob (?<blob>[a-f0-9]{40,64})\t(?<path>.+)$')
        if (-not $entry.Success) { throw 'SOURCE_TREE_ENTRY_UNRESOLVED' }
        $path=$entry.Groups['path'].Value
        $files.Add($path,[pscustomobject]@{path=$path;blob=$entry.Groups['blob'].Value;mode=$entry.Groups['mode'].Value;owner=(Get-PlatformGate6MetadataOwner -RelativePath $path)})
    }
    return ,$files
}

function Test-ItlPlatformLegacySourceImpact {
    param(
        [Parameter(Mandatory=$true)][string]$ProjectRoot,
        [Parameter(Mandatory=$true)][string]$PreviousTreeObjectId,
        [Parameter(Mandatory=$true)][string]$CurrentTreeObjectId
    )
    $changed=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $allOwners=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $reason=''
    try {
        if ($PreviousTreeObjectId -cnotmatch '^[a-f0-9]{40,64}$' -or $CurrentTreeObjectId -cnotmatch '^[a-f0-9]{40,64}$') { throw 'TREE_ID_UNRESOLVED' }
        $before=Get-ItlPlatformImpactInventory -ProjectRoot $ProjectRoot -TreeObjectId $PreviousTreeObjectId
        $after=Get-ItlPlatformImpactInventory -ProjectRoot $ProjectRoot -TreeObjectId $CurrentTreeObjectId
        foreach ($file in @($before.Values)+@($after.Values)) { if ($file.owner) { [void]$allOwners.Add($file.owner) } }
        $paths=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($path in @($before.Keys)+@($after.Keys)) { [void]$paths.Add($path) }
        $changedPaths=[Collections.Generic.List[string]]::new()
        foreach ($path in $paths) {
            if (-not $before.ContainsKey($path) -or -not $after.ContainsKey($path) -or $before[$path].blob -cne $after[$path].blob -or $before[$path].mode -cne $after[$path].mode) {
                $changedPaths.Add($path)
                $owner=if ($after.ContainsKey($path)) {$after[$path].owner} else {$before[$path].owner}
                if ($owner) { [void]$changed.Add($owner) }
            }
        }
        $oldOwners=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($file in $before.Values) { if ($file.owner) { [void]$oldOwners.Add($file.owner) } }
        $hasNewObject=$false
        foreach ($path in $changedPaths) {
            if (-not $before.ContainsKey($path) -and $after.ContainsKey($path) -and $after[$path].owner -and -not $oldOwners.Contains($after[$path].owner)) { $hasNewObject=$true; break }
        }
        $needed=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        [void]$needed.Add('Configuration.xml')
        foreach ($path in $changedPaths) { [void]$needed.Add($path) }
        $utf8=[Text.UTF8Encoding]::new($false,$true)
        $beforeText=@{}; $afterText=@{}
        foreach ($pair in @(@{files=$before;text=$beforeText;scanAll=$hasNewObject},@{files=$after;text=$afterText;scanAll=$false})) {
            $readFiles=@($pair.files.Values | Where-Object { $pair.scanAll -or $needed.Contains($_.path) })
            # Normal body-only loads inspect just their changed text/root. Only
            # additive admission needs a prior-reference scan. Bound the binary
            # blob buffer instead of retaining every prior resource in memory.
            for ($offset=0; $offset -lt $readFiles.Count; $offset+=128) {
                $last=[Math]::Min($offset+127,$readFiles.Count-1)
                $batch=@($readFiles[$offset..$last])
                $blobs=Get-GitBlobBytesBatch -Root $ProjectRoot -ObjectIds @($batch | ForEach-Object blob)
                foreach ($file in $batch) {
                    if (-not $blobs.ContainsKey($file.blob)) { throw 'SOURCE_BLOB_MISSING' }
                    try { $pair.text[$file.path]=$utf8.GetString([byte[]]$blobs[$file.blob]) }
                    catch { if ([IO.Path]::GetExtension($file.path) -in @('.bsl','.xml')) { throw 'SOURCE_TEXT_UTF8_UNRESOLVED' } }
                }
            }
        }
        $newOwners=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($path in $changedPaths) {
            if ($path -ceq 'ConfigDumpInfo.xml') { continue }
            if (-not $after.ContainsKey($path)) { throw ('SOURCE_DELETION_UNRESOLVED:'+ $path) }
            if ($path -ceq 'Configuration.xml') { continue }
            $owner=$after[$path].owner
            if (-not $owner) { throw ('SOURCE_OWNER_UNRESOLVED:'+ $path) }
            if (-not $before.ContainsKey($path)) {
                if ($oldOwners.Contains($owner)) { throw ('EXISTING_OBJECT_ADDITION_UNRESOLVED:'+ $path) }
                [void]$newOwners.Add($owner); continue
            }
            if ([IO.Path]::GetExtension($path) -ine '.bsl') { throw ('EXISTING_DESCRIPTOR_OR_PAYLOAD_CHANGED:'+ $path) }
            $oldSurface=Get-ItlPlatformImpactBslSurface -Text $beforeText[$path]
            $newSurface=Get-ItlPlatformImpactBslSurface -Text $afterText[$path]
            if ($oldSurface.surface -cne $newSurface.surface) { throw ('BSL_SURFACE_CHANGED:'+ $path) }
        }
        if (-not $beforeText.ContainsKey('Configuration.xml') -or -not $afterText.ContainsKey('Configuration.xml')) { throw 'ROOT_DESCRIPTOR_MISSING' }
        $oldXml=Read-ItlPlatformImpactXml $beforeText['Configuration.xml']; $newXml=Read-ItlPlatformImpactXml $afterText['Configuration.xml']
        foreach ($xml in @($oldXml,$newXml)) {
            $root=$xml.SelectSingleNode("/*[local-name()='MetaDataObject']/*[local-name()='Configuration']")
            if ($null -eq $root) { throw 'ROOT_DESCRIPTOR_UNRESOLVED' }
            foreach ($comment in @($root.SelectNodes("./*[local-name()='Properties']/*[local-name()='Comment']"))) { [void]$comment.ParentNode.RemoveChild($comment) }
        }
        $oldRootEntries=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        $newRootEntries=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($pair in @(@{xml=$oldXml;entries=$oldRootEntries},@{xml=$newXml;entries=$newRootEntries})) {
            foreach ($node in @($pair.xml.SelectNodes("/*[local-name()='MetaDataObject']/*[local-name()='Configuration']/*[local-name()='ChildObjects']/*"))) {
                if ($node.ChildNodes.Count -ne 1 -or $node.FirstChild.NodeType -ne [Xml.XmlNodeType]::Text -or -not $node.InnerText.Trim()) { throw 'ROOT_CHILD_ENTRY_UNRESOLVED' }
                $pair.entries.Add($node.LocalName+'|'+$node.InnerText,$node)
            }
        }
        foreach ($key in $oldRootEntries.Keys) { if (-not $newRootEntries.ContainsKey($key)) { throw 'ROOT_CHILD_REMOVED_OR_RENAMED' } }
        $addedRootEntries=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($key in $newRootEntries.Keys) { if (-not $oldRootEntries.ContainsKey($key)) { $addedRootEntries.Add($key,$newRootEntries[$key]) } }
        $definitionIds=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($path in $beforeText.Keys) {
            if ([IO.Path]::GetExtension($path) -ine '.xml') { continue }
            $xml=Read-ItlPlatformImpactXml $beforeText[$path]
            foreach ($id in @($xml.SelectNodes('//@uuid'))) {
                $oldId=[guid]::Empty
                if (-not [guid]::TryParse($id.Value,[ref]$oldId)) { throw 'OLD_OBJECT_UUID_UNRESOLVED' }
                [void]$definitionIds.Add($oldId.ToString('D'))
            }
        }
        $newNames=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($owner in $newOwners) {
            $descriptors=@($after.Values | Where-Object { $_.owner -ceq $owner -and $_.path.Split('/').Count -eq 2 -and $_.path.EndsWith('.xml',[StringComparison]::OrdinalIgnoreCase) })
            if ($descriptors.Count -ne 1) { throw ('NEW_OBJECT_DESCRIPTOR_UNRESOLVED:'+ $owner) }
            $descriptor=$descriptors[0]
            $xml=Read-ItlPlatformImpactXml $afterText[$descriptor.path]
            $object=$xml.SelectSingleNode("/*[local-name()='MetaDataObject']/*")
            if ($null -eq $object -or $xml.DocumentElement.ChildNodes.Count -ne 1) { throw 'NEW_OBJECT_KIND_UNRESOLVED' }
            $nameNode=$object.SelectSingleNode("./*[local-name()='Properties']/*[local-name()='Name']")
            if ($null -eq $nameNode -or $nameNode.InnerText -cne [IO.Path]::GetFileNameWithoutExtension($descriptor.path)) { throw 'NEW_OBJECT_NAME_UNRESOLVED' }
            $name=$nameNode.InnerText; $key=$object.LocalName+'|'+$name
            if (-not $addedRootEntries.ContainsKey($key)) { throw ('NEW_OBJECT_ROOT_ENTRY_MISSING:'+ $owner) }
            $addedNode=$addedRootEntries[$key]; [void]$addedNode.ParentNode.RemoveChild($addedNode); [void]$addedRootEntries.Remove($key)
            [void]$newNames.Add($name)
            $id=[guid]::Empty
            if (-not [guid]::TryParse($object.GetAttribute('uuid'),[ref]$id) -or $id -eq [guid]::Empty) { throw 'NEW_OBJECT_UUID_UNRESOLVED' }
            foreach ($newFile in @($after.Values | Where-Object owner -ceq $owner)) {
                if ($afterText.ContainsKey($newFile.path)) {
                    foreach ($oldEntry in $oldRootEntries.Values) {
                        $oldName=[regex]::Escape($oldEntry.InnerText)
                        $reference='(?<![\p{L}\p{N}_])'+$oldName+'\s*\.|\.\s*'+$oldName+'(?![\p{L}\p{N}_])'
                        if ([regex]::IsMatch($afterText[$newFile.path],$reference,[Text.RegularExpressions.RegexOptions]::IgnoreCase)) { throw 'NEW_SHARED_DEPENDENCY_UNRESOLVED' }
                    }
                }
                if ([IO.Path]::GetExtension($newFile.path) -ieq '.xml') {
                    $part=Read-ItlPlatformImpactXml $afterText[$newFile.path]
                    foreach ($uuid in @($part.SelectNodes('//@uuid'))) {
                        $parsedId=[guid]::Empty
                        if (-not [guid]::TryParse($uuid.Value,[ref]$parsedId) -or $parsedId -eq [guid]::Empty -or -not $definitionIds.Add($parsedId.ToString('D'))) { throw 'NEW_OBJECT_UUID_COLLISION' }
                        [void]$newNames.Add($parsedId.ToString('D'))
                    }
                    # These descriptor properties introduce ambient/shared
                    # behavior; object-name isolation does not prove its impact.
                    $ambient=@($part.SelectNodes("/*[local-name()='MetaDataObject']/*/*[local-name()='Properties']/*[local-name()='Global' or local-name()='AutoUse' or local-name()='Source' or local-name()='Event' or local-name()='Handler']"))
                    foreach ($node in $ambient) { if ($node.InnerText.Trim() -notin @('','false','False','DontUse')) { throw 'NEW_SHARED_DEPENDENCY_UNRESOLVED' } }
                } elseif ([IO.Path]::GetExtension($newFile.path) -ieq '.bsl') {
                    $surface=Get-ItlPlatformImpactBslSurface -Text $afterText[$newFile.path]
                    foreach ($export in $surface.exportedNames) { [void]$newNames.Add($export) }
                }
            }
        }
        if ($addedRootEntries.Count -ne 0) { throw 'ROOT_ADDITION_NOT_NEW_OBJECT' }
        if ($oldXml.OuterXml -cne $newXml.OuterXml) { throw 'ROOT_PROPERTIES_OR_EXISTING_CHILDREN_CHANGED' }
        # A new name must not resolve a prior reference, including one in a
        # string/comment. This deliberately declines ambiguous dependency cases.
        foreach ($name in $newNames) {
            $pattern='(?<![\p{L}\p{N}_])'+[regex]::Escape($name)+'(?![\p{L}\p{N}_])'
            foreach ($text in $beforeText.Values) { if ([regex]::IsMatch($text,$pattern,[Text.RegularExpressions.RegexOptions]::IgnoreCase)) { throw ('PREEXISTING_REFERENCE_TO_ADDED_NAME:'+ $name) } }
        }
    } catch { $reason=$_.Exception.Message }
    $proven=-not $reason
    return [pscustomobject][ordered]@{schemaVersion=1;proven=[bool]$proven;
        changedOwners=@($changed | Sort-Object -CaseSensitive);
        impactOwners=$(if ($proven) { @($changed | Sort-Object -CaseSensitive) } else { @($allOwners | Sort-Object -CaseSensitive) });
        reason=$(if ($proven) {'SOURCE_IMPACT_PROVEN'} else {$reason})}
}

# Equivalence for the native module check only. Never use these projections
# as a source fingerprint, a test input, or input to the Designer.
function Get-ItlBslCompilationText {
    param([string]$Text)
    if ($Text -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0085\u2028\u2029\uFEFF]|\r(?!\n)') { throw 'Unsupported control' }
    $result = [Text.StringBuilder]::new()
    $quoted = $false
    foreach ($line in ($Text -split '\r?\n')) {
        # Preserve multiline content verbatim, including leading |, // and
        # empty lines. Doubled quotes preserve quote parity.
        $inside = $quoted
        $code = $line
        if (-not $inside -and $line -match '^\s*[#&]') {
            if ($line.Contains('"')) { throw 'Quoted directive' }
            [void]$result.AppendLine($line)
            continue
        }
        if ($line.Contains('"') -or $line.Contains('/') -or $inside) {
            $pos = 0
            while ($pos -lt $line.Length) {
                if ($quoted) {
                    $pos = $line.IndexOf('"',$pos)
                    if ($pos -lt 0) { break }
                    $quoted = $false
                } else {
                    $pos = $line.IndexOfAny([char[]]'"/',$pos)
                    if ($pos -lt 0) { break }
                    if ($line[$pos] -eq '"') { $quoted = $true }
                    elseif ($pos+1 -lt $line.Length -and $line[$pos+1] -eq '/') {
                        $comment = $line.Substring($pos+2).Trim()
                        if ($comment -match '^[^\p{L}\d]|(?:BSL[- ]?LS|EDT|NOSONAR|@|#|область|проверка:|noinspection|lint:|форматтер|formatter|region|структура:|параметры:|возвращаемое значение:|замерпроизводительности|Вставка|Удаление|КонецВставки|КонецУдаления|suppress|disable|enable|исключения|HACK|FIXME|TODO)') {
                            $inside = $true # preserve this entire line
                        } else { $code = $line.Substring(0,$pos) }
                        break
                    }
                }
                $pos++
            }
        }
        if ($inside -or $quoted -or $code.Contains("'") -or $code -match '^\s*\|') {
            [void]$result.AppendLine($line)
            continue
        }
        # Only whitespace between tokens is compressible. Retain the presence
        # of a separator, all literal bytes, and every executable line break.
        $code = $code.Trim([char[]]@(32,9))
        if (-not $code.Length) { continue }
        if ($code -match '[ \t]{2,}|\t') {
            $code = [regex]::Replace($code,'"(?:[^"]|"")*"|[ \t]+',{
                param($part)
                if ($part.Value[0] -eq '"') { return $part.Value }
                return ' '
            })
        }
        [void]$result.AppendLine($code)
    }
    if ($quoted) { throw 'Unterminated literal' }
    return $result.ToString()
}

function Test-ItlPresentationEdit {
    param([string]$Path,[string]$Before,[string]$After)
    $form = $Path -cmatch '^(?:(?:Catalogs|Documents|DataProcessors|Reports)/\w+/Forms/\w+|CommonForms/\w+)/Ext/Form\.xml$'
    if (-not $form -and $Path -cnotmatch '^(?:Catalogs|Documents|DataProcessors|Reports|CommonModules)/\w+\.xml$') { return $false }
    $docs = @((Read-ItlPlatformImpactXml -PreserveWhitespace -Text $Before),(Read-ItlPlatformImpactXml -PreserveWhitespace -Text $After))
    $values = @()
    foreach ($doc in $docs) {
        $ns = [Xml.XmlNamespaceManager]::new($doc.NameTable)
        $ns.AddNamespace('v','http://v8.1c.ru/8.1/data/core')
        $ns.AddNamespace('m','http://v8.1c.ru/8.3/MDClasses')
        $ns.AddNamespace('f','http://v8.1c.ru/8.3/xcf/logform')
        $query = if ($form) {
            '/f:Form/f:Title/v:item/v:content | /f:Form//f:ChildItems/*[self::f:InputField or self::f:Button or self::f:LabelDecoration or self::f:UsualGroup or self::f:Table]/*[self::f:Title or self::f:ToolTip]/v:item/v:content | /f:Form//f:ChildItems/*[self::f:InputField or self::f:Button or self::f:Table]/*[self::f:Width or self::f:Height]'
        } else {
            '/m:MetaDataObject/*[self::m:Catalog or self::m:Document or self::m:DataProcessor or self::m:Report or self::m:CommonModule]/m:Properties/m:Synonym/v:item/v:content'
        }
        $items = [Collections.Generic.List[string]]::new()
        foreach ($node in $doc.SelectNodes($query,$ns)) {
            if ($node.HasAttributes -or $node.ChildNodes.Count -ne 1 -or $node.FirstChild.NodeType -ne [Xml.XmlNodeType]::Text) { continue }
            if ($node.LocalName -ne 'content' -and $node.InnerText -cnotmatch '^[0-9]{1,6}$') { continue }
            $items.Add($node.InnerText)
            $node.InnerText = 'ITL:' + $items.Count
        }
        $values += ,($items.ToArray())
    }
    return $values[0].Count -gt 0 -and $values[0].Count -eq $values[1].Count -and
        [string]::Equals($docs[0].OuterXml,$docs[1].OuterXml,[StringComparison]::Ordinal) -and
        -not [string]::Equals(($values[0] -join [char]0),($values[1] -join [char]0),[StringComparison]::Ordinal)
}

function Test-ItlEquivalentModuleFile {
    param([string]$Path,[byte[]]$Before,[byte[]]$After)
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $left = $encoding.GetString($Before)
    $right = $encoding.GetString($After)
    if ($left.StartsWith([string][char]0xFEFF,[StringComparison]::Ordinal)) {
        if (-not $right.StartsWith([string][char]0xFEFF,[StringComparison]::Ordinal)) { return $false }
        $left = $left.Substring(1)
        $right = $right.Substring(1)
    }
    if ($left.Contains([char]0xFEFF) -or $right.Contains([char]0xFEFF)) { return $false }
    if ($Path -cmatch '^(?:CommonModules/\w+/Ext/Module|(?:CommonForms/\w+|\w+/\w+/Forms/\w+)/Ext/Form/Module|\w+/\w+/Ext/(?:Object|Manager|RecordSet|ValueManager|Command)Module|Ext/(?:ManagedApplication|OrdinaryApplication|Session|ExternalConnection)Module)\.bsl$') {
        return [string]::Equals((Get-ItlBslCompilationText $left),(Get-ItlBslCompilationText $right),[StringComparison]::Ordinal)
    }
    return Test-ItlPresentationEdit -Path $Path -Before $left -After $right
}

function Test-ItlPreviewModuleSyntax {
    # Optional local compiler, never execute a module, load libraries requested
    # by source code or search PATH/the working directory for a runtime.
    param([string]$SourceRoot,[string]$Path,[string]$Text)
    $bin = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'OneScript\bin'
    $libraries = [ordered]@{
        'ScriptEngine.dll'='82A5C11CA2F92EBF27A365964381FC2A07C21465E22C0DC2F2C34E21682C732E'
        'ScriptEngine.HostedScript.dll'='50B8D187A16ACBCD38BEB5798D69964F0B9074B1BF26F0AE047E07F20A9A72BA'
    }
    foreach ($dll in $libraries.Keys) {
        $file = Join-Path $bin $dll
        if (-not [IO.File]::Exists($file) -or (Get-ItlPlatformEvidenceHash $file) -ine $libraries[$dll]) {
            # Never load an unrecognized assembly. The structural screen is
            # sufficient only for a provisional branch load.
            return $null
        }
    }
    foreach ($dll in $libraries.Keys) {
        $file = Join-Path $bin $dll
        $assembly = [Reflection.Assembly]::LoadFrom($file)
        if ($assembly.Location -ine $file) { return $false }
    }
    $descriptor = $Path.Substring(0,$Path.Length-'/Ext/Module.bsl'.Length) + '.xml'
    $metadata = Read-ItlPlatformImpactXml (Read-Utf8Text (Join-Path $SourceRoot $descriptor))
    $module = $metadata.MetaDataObject.CommonModule.Properties
    $modes = @(
        if ($module.Server -ceq 'true') { 'Сервер,Server' }
        if ($module.ClientManagedApplication -ceq 'true') { 'ТонкийКлиент,ThinClient,Клиент,Client' }
        if ($module.ExternalConnection -ceq 'true') { 'ВнешнееСоединение,ExternalConnection' }
    )
    if (-not $modes.Count) { return $false }
    if ($module.Global -ceq 'true' -or $module.ClientOrdinaryApplication -ceq 'true') { return $null }
    $cfg = Read-ItlPlatformImpactXml (Read-Utf8Text (Join-Path $SourceRoot 'Configuration.xml'))
    $names = @($cfg.MetaDataObject.Configuration.ChildObjects.CommonModule)
    if ($names -cnotcontains $module.Name -or $Path -cne ('CommonModules/'+$module.Name+'/Ext/Module.bsl')) { return $false }
    $engine = [ScriptEngine.HostedScript.HostedScriptEngine]::new()
    try {
        $engine.Initialize()
        $inconclusive = $false
        foreach ($mode in $modes) {
            $compiler = $engine.GetCompilerService()
            foreach ($flag in $mode.Split(',')) { $compiler.DefinePreprocessorValue($flag) }
            foreach ($name in $names) {
                [void]$compiler.DefineVariable($name,'',[ScriptEngine.Machine.SymbolType]::Variable)
            }
            # 1C platform function absent from the standalone compiler.
            $fn = [ScriptEngine.Machine.MethodInfo]::new()
            $fn.Name='ПредопределенноеЗначение'; $fn.Alias='PredefinedValue'; $fn.IsFunction=$true
            $arg = [ScriptEngine.Machine.ParameterDefinition]::new()
            $arg.Name='Name'; $arg.IsByValue=$true
            $fn.Params=[ScriptEngine.Machine.ParameterDefinition[]]@($arg)
            [void]$compiler.DefineMethod($fn)
            try { [void]$compiler.Compile($engine.Loader.FromString($Text)) }
            catch {
                # An unknown platform symbol is inconclusive. A concrete
                # compiler error still requires the normal native route.
                if ($_.Exception.GetBaseException().Message -notmatch 'Неизвестный символ:|Unknown symbol:') { return $false }
                $inconclusive = $true
            }
        }
        if ($inconclusive) { return $null }
        return $true
    } finally { $engine.Dispose() }
}

function Assert-ItlPreviewStructure {
    # Conservative structural screen, not proof of compilation. Strings and
    # comments have already been separated by the impact tokenizer.
    param([object]$Tokens)
    $pairs = @{
        '('=')'; '['=']'; 'Если'='КонецЕсли'; 'If'='EndIf'; 'Цикл'='КонецЦикла'; 'Do'='EndDo'
        'Попытка'='КонецПопытки'; 'Try'='EndTry'
        'Процедура'='КонецПроцедуры'; 'Procedure'='EndProcedure'; 'Функция'='КонецФункции'; 'Function'='EndFunction'
    }
    $ends = [Collections.Generic.HashSet[string]]::new([string[]]$pairs.Values,[StringComparer]::OrdinalIgnoreCase)
    $stack = [Collections.Generic.Stack[string]]::new()
    $directives = [Collections.Generic.Stack[string]]::new()
    $previous = ''
    for ($i=0; $i -lt $Tokens.Count; $i++) {
        $word = $Tokens[$i].text
        if ($word -ceq '#') {
            $line = $Tokens[$i].line
            if ($i+1 -ge $Tokens.Count -or $Tokens[$i+1].line -ne $line) { throw 'BSL_PREVIEW_DIRECTIVE' }
            $keyword = $Tokens[$i+1].text
            if ($i -gt 0 -and $Tokens[$i-1].line -eq $line) { throw 'BSL_PREVIEW_DIRECTIVE' }
            if ($keyword -in @('Если','If')) { $directives.Push('if') }
            elseif ($keyword -in @('Область','Region')) { $directives.Push('region') }
            elseif ($keyword -in @('КонецЕсли','EndIf')) {
                if (-not $directives.Count -or $directives.Pop() -ne 'if') { throw 'BSL_PREVIEW_DIRECTIVE' }
            } elseif ($keyword -in @('КонецОбласти','EndRegion')) {
                if (-not $directives.Count -or $directives.Pop() -ne 'region') { throw 'BSL_PREVIEW_DIRECTIVE' }
            } elseif ($keyword -notin @('Иначе','ИначеЕсли','Else','ElsIf') -or
                -not $directives.Count -or $directives.Peek() -ne 'if') { throw 'BSL_PREVIEW_DIRECTIVE' }
            while ($i+1 -lt $Tokens.Count -and $Tokens[$i+1].line -eq $line) { $i++ }
            continue
        }
        if ($previous -ceq '=' -and ($word -in @(';',')',']',',') -or $ends.Contains($word))) { throw 'BSL_PREVIEW_EXPRESSION' }
        if ($previous -cne '.') {
            if ($word -in @('Иначе','ИначеЕсли','Else','ElsIf') -and
                (-not $stack.Count -or $stack.Peek() -notin @('КонецЕсли','EndIf'))) { throw 'BSL_PREVIEW_BRANCH' }
            if ($word -in @('Исключение','Except') -and
                (-not $stack.Count -or $stack.Peek() -notin @('КонецПопытки','EndTry'))) { throw 'BSL_PREVIEW_BRANCH' }
            if ($pairs.ContainsKey($word)) { $stack.Push($pairs[$word]) }
            elseif ($ends.Contains($word)) {
                if (-not $stack.Count -or $stack.Pop() -ine $word) { throw 'BSL_PREVIEW_DELIMITER' }
            }
        }
        $previous=$word
    }
    if ($stack.Count -or $directives.Count -or $previous -ceq '=') { throw 'BSL_PREVIEW_INCOMPLETE' }
}

function Test-ItlPreviewModuleEdit {
    param([string]$SourceRoot,[string]$Path,[byte[]]$Before,[byte[]]$After,[hashtable]$Analysis=@{})
    $common = $Path -cmatch '^CommonModules/\w+/Ext/Module\.bsl$'
    $form = $Path -cmatch '^(?:CommonForms/\w+|\w+/\w+/Forms/\w+)/Ext/Form/Module\.bsl$'
    if (-not $common -and -not $form -and $Path -cnotmatch '^\w+/\w+/Ext/(?:Object|Manager|RecordSet|ValueManager|Command)Module\.bsl$') { return $false }
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $old = $encoding.GetString($Before).TrimStart([char]0xFEFF)
    $new = $encoding.GetString($After).TrimStart([char]0xFEFF)
    if ($new -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0085\u2028\u2029\uFEFF]|\r(?!\n)' -or
        $new -match '(?i)\b(?:ТекущийСценарий|CurrentScript)\b') { return $false }
    try {
        $previous = Get-ItlPlatformImpactBslSurface -Text $old -Preview
        $candidate = Get-ItlPlatformImpactBslSurface -Text $new -Preview -ExistingNames $previous.declaredNames
    } catch { return $false }
    if (-not $candidate.declaredNames.Count -or -not [string]::Equals($previous.surface,$candidate.surface,[StringComparison]::Ordinal)) { return $false }
    # The standalone compiler does not model form/object contexts, 1C async
    # syntax or conditional branches. Never strip directives to force a pass.
    $compiled = $null
    if ($form) {
        $xml = $Path.Substring(0,$Path.Length-'/Module.bsl'.Length) + '.xml'
        $file = Resolve-ItlPlatformEvidencePath -Path $xml -BaseRoot $SourceRoot -ContainedRoot $SourceRoot
        if (-not [IO.File]::Exists($file)) { return $false }
    } elseif ($common -and $new -notmatch '(?im)^\s*(?:&|#(?:Если|If)\b)|\b(?:Асинх|Async|Ждать|Await)\b') {
        $compiled = Test-ItlPreviewModuleSyntax -SourceRoot $SourceRoot -Path $Path -Text $new
        if ($null -ne $compiled -and $compiled -ne $true) { return $false }
    }
    # Count only complete local verdicts. Neither category is native evidence.
    $method = if ($null -eq $compiled) { 'structureOnly' } else { 'oneScript' }
    $Analysis[$method] = 1 + [int]$Analysis[$method]
    return $true
}

function Test-ItlEquivalentLoadDelta {
    param([string]$PreviousTree,[string]$CurrentTree,[string]$SourceRoot,[string]$ListFile,[switch]$Preview,[hashtable]$Analysis=@{})
    if ($PreviousTree -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$' -or
        $CurrentTree -cnotmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$' -or $PreviousTree -ceq $CurrentTree) { return $false }
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $files = [IO.File]::ReadAllLines($ListFile,$encoding)
    if (-not $files.Count -or $files.Count -gt 32) { return $false }
    $pending = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in $files) {
        if ($path -cnotmatch '^\w+(?:/\w+)*\.(?:bsl|xml)$' -or -not $pending.Add($path)) { return $false }
    }

    # Do not let rename detection, path filters or the supplied load list hide
    # another edit. ConfigDumpInfo is the same excluded cursor as in the digest.
    $diff = @(Get-GitPathListAt -Root $script:ProjectRoot -CheckFileScan -Arguments @(
        'diff','--raw','-z','--no-abbrev','--no-renames','--no-ext-diff','--no-textconv',
        '--ignore-submodules=none',$PreviousTree,$CurrentTree,'--'))
    if ($diff.Count % 2 -or $diff.Count -gt 2 * ($files.Count+1)) { return $false }
    $changes = @()
    $size = 0L
    for ($i=0; $i -lt $diff.Count; $i+=2) {
        $path = $diff[$i+1]
        if ($path -ceq 'ConfigDumpInfo.xml') { continue }
        if (-not $pending.Remove($path) -or
            $diff[$i] -cnotmatch '^:100644 100644 ([a-f0-9]{40,64}) ([a-f0-9]{40,64}) M$') { return $false }
        $old = $Matches[1]; $new = $Matches[2]
        $file = Resolve-ItlPlatformEvidencePath -Path $path -BaseRoot $SourceRoot -ContainedRoot $SourceRoot
        $size += ([IO.FileInfo]$file).Length
        if ($size -gt 2MB) { return $false }
        $changes += [pscustomobject]@{path=$path;absolute=$file;old=$old;new=$new}
    }
    if ($pending.Count -or $changes.Count -ne $files.Count) { return $false }
    $executable = $false
    $blobs = Get-GitBlobBytesBatch -ObjectIds (@($changes.old) + @($changes.new))
    foreach ($edit in $changes) {
        $before = $blobs[$edit.old]; $after = $blobs[$edit.new]
        if (-not $before.Length -or -not $after.Length -or $before.Length -gt 2MB -or
            -not [Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($edit.absolute),[byte[]]$after)) { return $false }
        if (Test-ItlEquivalentModuleFile -Path $edit.path -Before $before -After $after) { continue }
        if (-not $Preview -or -not (Test-ItlPreviewModuleEdit -SourceRoot $SourceRoot -Path $edit.path -Before $before -After $after -Analysis $Analysis)) { return $false }
        $executable = $true
    }
    # Even a successful first file cannot admit an unexamined tail.
    return -not $Preview -or $executable
}
