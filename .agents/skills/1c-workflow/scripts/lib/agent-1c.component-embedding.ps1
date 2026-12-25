# Built files of a component inside 1C templates. The build stays with its own
# tools, the template with the 1C component that owns it. This module copies only
# recorded build output and remembers in project.json what it copied, so a
# template changed by anybody else is noticed and never silently replaced.

function ConvertTo-ItlComponentEmbedding {
    param([AllowNull()][object]$Component, [Parameter(Mandatory)][string]$ComponentId)

    $seen = @{}
    foreach ($entry in @(Get-ConfigValueFromObject -Object $Component -Path 'embed' -Default @())) {
        $value = @{}
        foreach ($field in @('artifact', 'template', 'versionFile')) {
            $value[$field] = ([string](Get-ConfigValueFromObject -Object $entry -Path $field -Default '')).Trim().Replace('\', '/').TrimEnd('/')
            if ($value[$field] -match '^/|:|[*?]') { throw "ITL_COMPONENT_EMBED_INVALID: '$field' of component '$ComponentId' must be a relative path without wildcards, not '$($value[$field])'. Correct .agent-1c/project.json." }
        }
        $versioned = $value.template.Contains('{version}')
        $shape = $(if ($versioned) { '(^|/)CommonTemplates/[^/{}]+_\{version\}$' } else { '(^|/)(CommonTemplates|Templates)/[^/{}]+$' })
        if (-not $value.artifact -or $value.template -cnotmatch $shape -or $value.template -match '(^|/)\.\.(/|$)' -or $versioned -ne [bool]$value.versionFile) {
            throw "ITL_COMPONENT_EMBED_INVALID: every 'embed' entry of component '$ComponentId' needs an 'artifact' and a 'template' such as src/cf/CommonTemplates/Page or src/cf/DataProcessors/Editor/Templates/Page, without an extension. A common template that carries the version in its name ends with _{version} and also needs 'versionFile'. Correct .agent-1c/project.json."
        }
        if ($seen.ContainsKey($value.template)) { throw "ITL_COMPONENT_EMBED_INVALID: component '$ComponentId' embeds two files into '$($value.template)'. Keep one of them." }
        $seen[$value.template] = $true
        [pscustomobject][ordered]@{ artifact = $value.artifact; template = $value.template; versionFile = $value.versionFile }
    }
}

function Get-ItlEmbeddedRecord {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$Template)
    return @(@(Get-ConfigValueFromObject -Object $Component.embedded -Path 'files' -Default @()) | Where-Object { $_ -and [string]$_.template -ceq $Template }) | Select-Object -First 1
}

function Get-ItlTemplateContent {
    # The identity of a text is its characters: Designer stores it with a BOM and
    # CRLF, builds usually write neither. For any other type it is the exact bytes.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][bool]$Text)

    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($Text) {
        try { $characters = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) }
        catch { throw "ITL_COMPONENT_EMBED_ENCODING: '$Path' is not UTF-8 text, so it cannot be compared with or stored in a text template. Build it as UTF-8, or use a binary template." }
        $characters = $characters.TrimStart([char]0xFEFF).Replace("`r`n", "`n")
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($characters)
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($Text) { $bytes = [Text.UTF8Encoding]::new($false).GetBytes([string][char]0xFEFF + $characters.Replace("`n", "`r`n")) }
    return [pscustomobject]@{ sha256 = $hash; stored = [byte[]]$bytes }
}

function Get-ItlEmbeddingTarget {
    # The template an entry points to now, and the name it must have.
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][object]$Entry, [string]$SourceRoot)

    $relative = $Entry.template
    $version = ''
    $folder = $relative.Substring(0, $relative.LastIndexOf('/'))
    $name = $relative.Substring($folder.Length + 1)
    $current = $name
    if ($Entry.versionFile) {
        $prefix = $name.Replace('{version}', '')
        $pattern = [regex]::new('^' + [regex]::Escape($prefix) + '\d+(_\d+){3}$', 'IgnoreCase,CultureInvariant')
        $directory = Join-Path $script:ProjectRoot $folder
        $found = @(if (Test-Path -LiteralPath $directory -PathType Container) { Get-ChildItem -LiteralPath $directory -Filter '*.xml' -File | Where-Object { $pattern.IsMatch($_.BaseName) } | ForEach-Object { $_.BaseName } })
        if ($found.Count -gt 1) { throw "ITL_COMPONENT_TEMPLATE_AMBIGUOUS: '$relative' matches several templates: $($found -join ', '). Delete the outdated ones from the configuration and repeat the command." }
        $current = $(if ($found.Count) { $found[0] } else { '' })
        $name = $current
        if ($SourceRoot) {
            $path = Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $Entry.versionFile
            $version = $(if (Test-Path -LiteralPath $path -PathType Leaf) { (Read-Utf8Text -Path $path).Trim() })
            if ($version -cnotmatch '^\d+(\.\d+){1,3}$') { throw "ITL_COMPONENT_EMBED_VERSION: versionFile '$($Entry.versionFile)' of component '$($Component.componentId)' must hold only a version of two to four numbers, for example 1.4.0. Correct the file and run component-build again." }
            # The library that looks a component up by its template name expects four numbers.
            $parts = @($version.Split('.'))
            while ($parts.Count -lt 4) { $parts += '0' }
            $name = $prefix + ($parts -join '_')
        }
    }
    $metadata = Join-Path $script:ProjectRoot "$folder/$current.xml"
    if (-not $current -or -not (Test-Path -LiteralPath $metadata -PathType Leaf)) {
        throw "ITL_COMPONENT_TEMPLATE_MISSING: there is no template '$relative' in the 1C sources. Create it once$(if ($name) { " as '$name'" }) with the type the file needs, export the configuration, then repeat the command."
    }
    $type = [regex]::Match((Read-Utf8Text -Path $metadata), '<TemplateType>(\w+)</TemplateType>').Groups[1].Value
    if ($type -cnotin @('TextDocument', 'BinaryData', 'AddIn')) { throw "ITL_COMPONENT_TEMPLATE_TYPE: template '$folder/$current' has type '$type'. Files are embedded only into text, binary data and add-in templates." }
    $text = $type -ceq 'TextDocument'
    return [pscustomobject][ordered]@{
        folder = $folder; name = $name; currentName = $current; version = $version; text = $text
        contentName = $(if ($text) { 'Template.txt' } else { 'Template.bin' })
        contentPath = Join-Path $script:ProjectRoot "$folder/$current/Ext/$(if ($text) { 'Template.txt' } else { 'Template.bin' })"
    }
}

function Get-ItlEmbeddingState {
    # Needs neither the component repository nor its tools.
    param([Parameter(Mandatory)][object]$Component)

    # The implicit configuration of an ordinary project has no such field.
    $embed = @(Get-ConfigValueFromObject -Object $Component -Path 'embed' -Default @())
    if ($embed.Count -eq 0) { return $null }
    $templates = @(foreach ($entry in $embed) {
        $record = Get-ItlEmbeddedRecord -Component $Component -Template $entry.template
        $state = 'not-embedded'
        $detail = ''
        try {
            $target = Get-ItlEmbeddingTarget -Component $Component -Entry $entry
            if ($null -ne $record) {
                $actual = $(if (Test-Path -LiteralPath $target.contentPath -PathType Leaf) { (Get-ItlTemplateContent -Path $target.contentPath -Text $target.text).sha256 })
                $state = $(if ($actual -ceq [string]$record.sha256) { 'recorded' } else { 'changed' })
            }
        } catch { $state = 'unavailable'; $detail = $_.Exception.Message }
        [pscustomobject][ordered]@{ template = $entry.template; state = $state; version = [string](Get-ConfigValueFromObject -Object $record -Path 'version' -Default ''); detail = $detail }
    })
    $commit = [string](Get-ConfigValueFromObject -Object $Component.embedded -Path 'commit' -Default '')
    return [pscustomobject][ordered]@{
        commit = $commit
        sourceIdentityStatus = [string](Get-ConfigValueFromObject -Object $Component.embedded -Path 'sourceIdentityStatus' -Default '')
        pinnedCommitEmbedded = $(if ($Component.commit) { $commit -ieq $Component.commit } else { $null })
        templates = $templates
    }
}

function Get-ItlEmbeddingGap {
    # A passed build says nothing about 1C while the templates hold another one.
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][object]$Evidence)

    $behind = @(foreach ($entry in @($Component.embed)) {
        $artifact = @($Evidence.artifacts | Where-Object { [string]$_.path -ieq $entry.artifact })
        $record = Get-ItlEmbeddedRecord -Component $Component -Template $entry.template
        $target = Get-ItlEmbeddingTarget -Component $Component -Entry $entry -SourceRoot (Get-ItlComponentSourceRoot -Component $Component)
        $source = $(if ($artifact.Count) { (Get-ItlTemplateContent -Path (Resolve-ItlComponentPath -Component $Component -SourceRoot (Get-ItlComponentSourceRoot -Component $Component) -Path $entry.artifact) -Text $target.text).sha256 })
        $actual = $(if (Test-Path -LiteralPath $target.contentPath -PathType Leaf) { (Get-ItlTemplateContent -Path $target.contentPath -Text $target.text).sha256 })
        if (-not $source -or $actual -cne $source -or $target.name -cne $target.currentName -or $null -eq $record -or [string]$record.sha256 -cne $source) { $entry.template }
    })
    if ($behind.Count) { return "The checked build is not embedded into $($behind -join ', '). Run component-embed -ComponentId $($Component.componentId), then repeat the check." }
    return ''
}

function Assert-ItlEmbeddingAllowed {
    param([Parameter(Mandatory)][object]$Component)

    $id = [string]$Component.componentId
    foreach ($entry in @($Component.embed)) {
        $owner = @(Get-ItlProjectComponents | Where-Object { $_.kind -like 'onec-*' -and (Test-ItlComponentOwnsPath -Component $_ -ProjectPath $entry.template) })
        if ($owner.Count -ne 1 -or $owner[0].sourceMode -cin @('reference', 'base-only')) {
            throw "ITL_COMPONENT_EMBED_OWNER: template '$($entry.template)' of component '$id' does not belong to a 1C component whose sources are edited here. Correct 'template', or declare that configuration or extension. Nothing was changed."
        }
    }
    Assert-ItlSourceWriteBranch -Code 'ITL_COMPONENT_EMBED_BRANCH'
}

function Assert-ItlSourceWriteBranch {
    # Master mirrors the 1C source, so an edit there would be lost or block the next refresh.
    param([Parameter(Mandatory)][string]$Code)
    if ((Test-GitHasAnyCommit) -and (Get-CurrentBranch) -ceq (Get-MasterBranch) -and -not (Get-ItlBaseWorkplaceBaseline)) {
        throw "${Code}: 1C sources are changed in a development branch, not in '$(Get-MasterBranch)'. Create one with new-dev-branch and repeat the command there. Nothing was changed."
    }
}

function Get-ItlEmbeddingPlan {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][object]$Evidence)

    $sourceRoot = Get-ItlComponentSourceRoot -Component $Component
    foreach ($entry in @($Component.embed)) {
        $artifact = @($Evidence.artifacts | Where-Object { [string]$_.path -ieq $entry.artifact })
        if ($artifact.Count -ne 1) { throw "ITL_COMPONENT_EMBED_ARTIFACT: the last build of component '$($Component.componentId)' recorded no '$($entry.artifact)'. List it in 'artifacts' exactly as in 'embed', run component-build and repeat the command." }
        $target = Get-ItlEmbeddingTarget -Component $Component -Entry $entry -SourceRoot $sourceRoot
        $path = Resolve-ItlComponentPath -Component $Component -SourceRoot $sourceRoot -Path $entry.artifact
        $content = Get-ItlTemplateContent -Path $path -Text $target.text
        if ((Get-ItlFileSha256 -Path $path) -cne [string]$artifact[0].sha256) { throw "ITL_COMPONENT_ARTIFACT_CHANGED: '$($entry.artifact)' changed after its build. Run component-build and repeat the command." }
        $actual = $(if (Test-Path -LiteralPath $target.contentPath -PathType Leaf) { (Get-ItlTemplateContent -Path $target.contentPath -Text $target.text).sha256 })
        $record = Get-ItlEmbeddedRecord -Component $Component -Template $entry.template
        $change = 'updated'
        $reason = ''
        if ($actual -ceq $content.sha256) { $change = $(if ($target.name -ceq $target.currentName) { 'current' } else { 'renamed' }) }
        elseif (-not $actual) { $change = 'updated' }
        elseif ($null -eq $record) { $change = 'conflict'; $reason = 'The template holds a file that was not embedded by component-embed.' }
        elseif ([string]$record.sha256 -cne $actual) { $change = 'conflict'; $reason = 'The template was changed after the last embedding: by hand, by a merge or by a newer version from the 1C storage.' }
        [pscustomobject]@{ entry = $entry; target = $target; content = $content; change = $change; reason = $reason }
    }
}

function Rename-ItlVersionedTemplate {
    # The object keeps its uuid, so for 1C it is the same template with a new name.
    param([Parameter(Mandatory)][object]$Target, [Parameter(Mandatory)][scriptblock]$Write, [Parameter(Mandatory)][scriptblock]$Remove, [string]$PreviousVersion)

    $root = Join-Path $script:ProjectRoot $Target.folder
    $configuration = Join-Path (Split-Path -Parent $root) 'Configuration.xml'
    $old = $Target.currentName
    $new = $Target.name
    $listed = "<CommonTemplate>$old</CommonTemplate>"
    $text = $(if (Test-Path -LiteralPath $configuration -PathType Leaf) { [IO.File]::ReadAllText($configuration) } else { '' })
    if ($text.IndexOf($listed, [StringComparison]::Ordinal) -lt 0) { throw "ITL_COMPONENT_TEMPLATE_UNLISTED: '$configuration' does not list common template '$old'. Export the configuration again and repeat the command." }
    # ReadAllText drops the BOM that Designer writes, so it is written back.
    $bytes = { param([string]$Value) , [Text.UTF8Encoding]::new($false).GetBytes([string][char]0xFEFF + $Value) }
    $metadata = [IO.File]::ReadAllText((Join-Path $root "$old.xml")).Replace("<Name>$old</Name>", "<Name>$new</Name>")
    if ($PreviousVersion) {
        $metadata = [regex]::Replace($metadata, '(?s)<Synonym>.*?</Synonym>', [Text.RegularExpressions.MatchEvaluator] { param($match) $match.Value -replace ('(?<![\d.])' + [regex]::Escape($PreviousVersion) + '(?![\d.])'), $Target.version })
    }
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $root $old) -Recurse -File -Force)) {
        & $Write (Join-Path $root ($new + $file.FullName.Substring((Join-Path $root $old).Length))) ([IO.File]::ReadAllBytes($file.FullName))
        & $Remove $file.FullName
    }
    & $Write (Join-Path $root "$new.xml") (& $bytes $metadata)
    & $Remove (Join-Path $root "$old.xml")
    & $Write $configuration (& $bytes $text.Replace($listed, "<CommonTemplate>$new</CommonTemplate>"))
}

function Get-ItlTemplateNameMentions {
    # Code and metadata that name the template directly are changed by their author.
    param([string[]]$Names)
    if (-not @($Names).Count -or -not (Test-GitHasAnyCommit)) { return }
    $search = Invoke-ItlComponentGitAttempt -Root $script:ProjectRoot -Arguments (@('grep', '-l', '-z', '-I', '-F', '--untracked') + @($Names | ForEach-Object { '-e'; $_ }) + @('--', 'src'))
    # Git answers 1 when nothing is found.
    if ($search.exitCode -notin @(0, 1)) { Write-Warning "The sources were not searched for the old template name: $($search.message)"; return }
    return @($search.stdout.Split([char]0) | Where-Object { $_ -and $_ -notlike '*ConfigDumpInfo.xml' } | Sort-Object -Unique)
}

function Save-ItlComponentRecord {
    # What a command wrote into the 1C sources is remembered next to the component.
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][object]$Record)

    $hasBom = @(Get-Content -LiteralPath $script:ConfigPath -Encoding Byte -TotalCount 3) -join ',' -ceq '239,187,191'
    $text = Read-Utf8Text -Path $script:ConfigPath
    $entries = @(($text | ConvertFrom-Json).components)
    $own = @($entries | Where-Object { (Get-ItlComponentDeclaration -Component $_).componentId -ceq $Component.componentId })
    if ($own.Count -ne 1) { throw "ITL_COMPONENT_NOT_FOUND: component '$($Component.componentId)' changed in project.json during the command. Repeat it." }
    if (((Get-ConfigValueFromObject -Object $own[0] -Path $Name -Default $null) | ConvertTo-Json -Depth 8 -Compress) -ceq ($Record | ConvertTo-Json -Depth 8 -Compress)) { return $false }
    $own[0] | Add-Member -NotePropertyName $Name -NotePropertyValue $Record -Force
    Initialize-ItlJsoncRuntime
    $text = [Itl.Jsonc.Editor]::Set($text, [string[]]@('components'), (ConvertTo-Json -InputObject $entries -Depth 64))
    Write-Utf8TextAtomic -Path $script:ConfigPath -Value $(if ($hasBom) { [string][char]0xFEFF + $text } else { $text })
    Read-ProjectConfig
    return $true
}

function Invoke-ItlComponentEmbedding {
    param([string]$ComponentId = '', [string]$Path = '', [switch]$Preview, [switch]$ReplaceChanged)

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path
    $id = [string]$component.componentId
    if (@(Get-ConfigValueFromObject -Object $component -Path 'embed' -Default @()).Count -eq 0) { throw "ITL_COMPONENT_EMBED_NOT_DECLARED: component '$id' does not say which files go into which templates. Add 'embed' with component-set and repeat the command." }
    Assert-ItlEmbeddingAllowed -Component $component
    $evidence = Get-ItlComponentBuildEvidence -Component $component
    if ($null -eq $evidence -or -not $evidence.fresh -or $evidence.status -cnotin @('passed', 'partial')) {
        $state = $(if ($null -eq $evidence) { 'not-run' } elseif (-not $evidence.fresh) { $evidence.staleReason } else { $evidence.status })
        throw "ITL_COMPONENT_EMBED_NOT_BUILT: component '$id' has no successful build of its current sources ($state). Run component-build -ComponentId $id and repeat the command. Nothing was changed."
    }
    $plan = @(Get-ItlEmbeddingPlan -Component $component -Evidence $evidence)
    $conflicts = @($plan | Where-Object { $_.change -ceq 'conflict' })
    $result = [ordered]@{
        schemaVersion = 1; kind = 'itl-component-embedding'; componentId = $id; commit = [string]$evidence.sourceCommit; sourceIdentityStatus = [string]$evidence.sourceIdentityStatus
        buildStatus = [string]$evidence.status; written = $false
        templates = @($plan | ForEach-Object { [pscustomobject][ordered]@{ template = "$($_.target.folder)/$($_.target.name)"; previousName = $(if ($_.target.name -cne $_.target.currentName) { $_.target.currentName } else { '' }); artifact = $_.entry.artifact; change = $_.change; reason = $_.reason; sha256 = $_.content.sha256 } })
        replacedCopies = ''; mentions = @(); nextAction = ''
    }
    if ($Preview) {
        $result.nextAction = $(if ($conflicts.Count) { 'Compare the changed templates with the build. Show the difference to the user before replacing them with -ReplaceEmbeddedTemplate.' } else { 'Repeat the command without -ComponentPreview to write the templates.' })
        return [pscustomobject]$result
    }
    if ($conflicts.Count -and -not $ReplaceChanged) {
        throw "ITL_COMPONENT_TEMPLATE_CHANGED: $(@($conflicts | ForEach-Object { "$($_.target.contentPath): $($_.reason)" }) -join ' ') Nothing was changed. Move the needed edits into the sources of component '$id' and build it again. If the user agrees to drop the content of the template, repeat with -ReplaceEmbeddedTemplate; a copy is kept."
    }

    $undo = [Collections.Generic.Stack[object]]::new()
    $write = {
        param([string]$File, [byte[]]$Value)
        $undo.Push([pscustomobject]@{ path = $File; bytes = $(if ([IO.File]::Exists($File)) { , [IO.File]::ReadAllBytes($File) }) })
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($File))
        [IO.File]::WriteAllBytes($File, $Value)
    }
    $remove = {
        param([string]$File)
        $undo.Push([pscustomobject]@{ path = $File; bytes = [IO.File]::ReadAllBytes($File) })
        [IO.File]::Delete($File)
    }
    Set-RunStage -Stage 'component-embed' -Detail "Embedding component '$id'."
    try {
        if ($conflicts.Count) {
            $copies = '.agent-1c/runtime/component-embed/' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff')
            foreach ($item in $conflicts) {
                $copy = Join-Path $script:ProjectRoot "$copies/$($item.target.folder)/$($item.target.currentName)/$($item.target.contentName)"
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
                [IO.File]::Copy($item.target.contentPath, $copy)
            }
            $result.replacedCopies = $copies
        }
        foreach ($item in @($plan | Where-Object { $_.change -cnotin @('current', 'renamed') })) { & $write $item.target.contentPath $item.content.stored }
        foreach ($item in @($plan | Where-Object { $_.target.name -cne $_.target.currentName })) {
            $record = Get-ItlEmbeddedRecord -Component $component -Template $item.entry.template
            $previous = [string](Get-ConfigValueFromObject -Object $record -Path 'version' -Default '')
            if (-not $previous) { $previous = ([regex]::Match($item.target.currentName, '\d+(_\d+){3}$').Value -replace '_0$', '').Replace('_', '.') }
            $folder = Join-Path $script:ProjectRoot "$($item.target.folder)/$($item.target.currentName)"
            Rename-ItlVersionedTemplate -Target $item.target -Write $write -Remove $remove -PreviousVersion $previous
            if (-not @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force).Count) { [IO.Directory]::Delete($folder, $true) }
        }
        $saved = Save-ItlComponentRecord -Component $component -Name 'embedded' -Record ([pscustomobject][ordered]@{
            commit = $result.commit; sourceIdentityStatus = $result.sourceIdentityStatus
            files = @($plan | ForEach-Object {
                $file = [ordered]@{ template = $_.entry.template; sha256 = $_.content.sha256 }
                if ($_.target.version) { $file['version'] = $_.target.version }
                [pscustomobject]$file
            })
        })
    } catch {
        while ($undo.Count) {
            $step = $undo.Pop()
            if ($null -eq $step.bytes) { [IO.File]::Delete($step.path) }
            else { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($step.path)); [IO.File]::WriteAllBytes($step.path, [byte[]]$step.bytes) }
        }
        throw
    }
    $result.written = $undo.Count -gt 0 -or $saved
    $result.mentions = @(Get-ItlTemplateNameMentions -Names @($plan | Where-Object { $_.target.name -cne $_.target.currentName } | ForEach-Object { $_.target.currentName }))
    $result.nextAction = $(if (-not $result.written) { 'The templates already hold this build.' } else {
        $(if ($result.mentions.Count) { 'Correct the old template name in the files listed in mentions. ' }) + 'Check the change with /itl-check, then commit the templates together with .agent-1c/project.json.'
    })
    return [pscustomobject]$result
}
