# A 1C component edited in 1C:EDT. The EDT project is the source, the Designer
# XML in the component path is generated from it: branches, checks and results
# keep working with that XML. The direction is one way, so XML changed by anybody
# else is noticed and never silently replaced.

function ConvertTo-ItlEdtProjectPath {
    param([AllowNull()][object]$Component, [Parameter(Mandatory)][object]$Declaration, [string]$SourceProvider)

    $path = ([string](Get-ConfigValueFromObject -Object $Component -Path 'edtProject' -Default '')).Trim().Replace('\', '/').TrimEnd('/')
    if (-not $path) { return '' }
    $id = $Declaration.componentId
    $problem = ''
    if ($path -match '^/|:|[*?]|(^|/)\.\.?(/|$)') { $problem = 'it must be a relative folder inside the project' }
    elseif ($Declaration.kind -cnotin @('onec-configuration', 'onec-extension')) { $problem = 'only a configuration or an extension has an EDT project' }
    elseif (@($Declaration.paths | Where-Object { (Test-ItlRelativePathInside -Root $_ -Path $path) -or (Test-ItlRelativePathInside -Root $path -Path $_) }).Count) { $problem = 'the EDT project and the Designer XML must be different folders' }
    elseif ($Declaration.repositoryPath) { $problem = 'the EDT project and its XML must be in this repository, not in a separate one' }
    # Colleagues change a storage through Designer; their edits would never reach EDT.
    elseif ($SourceProvider -ceq 'onec-storage') { $problem = "its source is a 1C storage. Transfer the ownership to Git first, see references/component-git-source.md" }
    if ($problem) { throw "ITL_EDT_PROJECT_INVALID: edtProject '$path' of component '$id' cannot be used: $problem. Correct .agent-1c/project.json." }
    return $path
}

function Get-ItlEdtTreeHash {
    # Git filters make the identity equal on every computer. ConfigDumpInfo.xml
    # belongs to the infobase, .settings and .project to the EDT workspace.
    param([Parameter(Mandatory)][string[]]$Paths, [string[]]$OnlyFiles = @())

    $tree = New-VerificationEffectiveTree -ChangedPaths @(Get-VerificationWorkingTreeChangePaths -PathSpec $Paths -IncludeIgnored)
    $files = @(Get-GitPathList -Arguments (@('ls-tree', '-r', '-z', '--full-tree', $tree, '--') + $Paths) | Where-Object { $_ -notlike '*ConfigDumpInfo.xml' })
    if ($OnlyFiles.Count) { $files = @($files | Where-Object { $_.Substring($_.IndexOf("`t") + 1) -cin $OnlyFiles }) }
    if (-not $files.Count) { return '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($files -join "`n"))).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
}

function Get-ItlEdtAdoptedForms {
    # EDT keeps a copy of the extended form next to every adopted one.
    param([Parameter(Mandatory)][string]$Project)
    $source = Join-Path $script:ProjectRoot "$Project/src"
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { return }
    $length = [IO.Path]::GetFullPath($source).Length + 1
    foreach ($folder in [IO.Directory]::GetDirectories([IO.Path]::GetFullPath($source), 'BaseForm', [IO.SearchOption]::AllDirectories)) {
        'src/' + (Split-Path -Parent $folder).Substring($length).Replace('\', '/') + '/Form.form'
    }
}

function Get-ItlEdtBaseProject {
    # Without the form it extends an adopted form is exported differently, and EDT reports no error.
    param([Parameter(Mandatory)][object]$Component)

    if ($Component.kind -cne 'onec-extension') { return $null }
    $forms = @(Get-ItlEdtAdoptedForms -Project $Component.edtProject)
    if (-not $forms.Count) { return $null }
    $targets = @($Component.appliesTo)
    $base = @(Get-ItlProjectComponents | Where-Object { $_.kind -ceq 'onec-configuration' -and $_.edtProject -and (-not $targets.Count -or $_.componentId -cin $targets) }) | Select-Object -First 1
    return [pscustomobject]@{ project = $(if ($base) { [string]$base.edtProject } else { '' }); forms = $forms }
}

function Test-ItlEdtExported {
    # A component that is not edited here has an EDT project only for its extensions.
    param([Parameter(Mandatory)][object]$Component)
    return [bool](Get-ConfigValueFromObject -Object $Component -Path 'edtProject' -Default '') -and $Component.sourceMode -cnotin @('reference', 'base-only')
}

function Get-ItlEdtSource {
    param([Parameter(Mandatory)][object]$Component)

    $project = [string]$Component.edtProject
    $source = Get-ItlEdtTreeHash -Paths @("$project/src", "$project/DT-INF")
    $base = Get-ItlEdtBaseProject -Component $Component
    if ($source -and $base -and $base.project) { $source += ':' + (Get-ItlEdtTreeHash -Paths @("$($base.project)/src") -OnlyFiles @($base.forms | ForEach-Object { "$($base.project)/$_" })) }
    return $source
}

function Assert-ItlEdtExported {
    # A check of the older XML would confirm code that the developer no longer has in EDT.
    param([AllowEmptyCollection()][object[]]$Components)

    foreach ($component in @($Components | Where-Object { Test-ItlEdtExported -Component $_ })) {
        $source = Get-ItlEdtSource -Component $component
        if (-not $source -or $source -ceq [string](Get-ConfigValueFromObject -Object $component.edtExported -Path 'source' -Default '')) { continue }
        $id = [string]$component.componentId
        $fact = "the EDT project '$($component.edtProject)' of component '$id' has edits that are not in its 1C sources '$($component.path)'"
        if ($AllowOutdatedEdt) { Write-Warning "ITL_EDT_NOT_EXPORTED: $fact. They are not checked." -WarningAction Continue; continue }
        throw "ITL_EDT_NOT_EXPORTED: $fact, so the previous code would be checked. This component was not loaded or checked. Run component-edt-export -ComponentId $id and repeat the same check. If there is no EDT on this computer, the author of the edits can export and commit them; with the user's consent repeat with -AllowOutdatedEdt to check the 1C sources as they are."
    }
}

function Get-ItlEdtState {
    # Needs no EDT. 'outdated': EDT sources are newer than the XML. 'changed': the XML was changed by somebody else.
    param([Parameter(Mandatory)][object]$Component)

    if (-not (Test-ItlEdtExported -Component $Component)) { return $null }
    $project = [string]$Component.edtProject
    $source = Get-ItlEdtSource -Component $Component
    $xml = Get-ItlEdtTreeHash -Paths @($Component.path)
    $record = $Component.edtExported
    $sourceSame = $source -and $source -ceq [string](Get-ConfigValueFromObject -Object $record -Path 'source' -Default '')
    $xmlSame = $xml -and $xml -ceq [string](Get-ConfigValueFromObject -Object $record -Path 'xml' -Default '')
    $state = $(if (-not $source) { 'missing' } elseif (-not $record) { 'not-exported' } elseif (-not $xmlSame) { 'changed' } elseif (-not $sourceSame) { 'outdated' } else { 'current' })
    return [pscustomobject][ordered]@{ project = $project; state = $state; source = $source; xml = $xml }
}

function Get-ItlEdtGap {
    param([Parameter(Mandatory)][object]$Component)

    $state = Get-ItlEdtState -Component $Component
    if ($null -eq $state -or $state.state -ceq 'current') { return $null }
    $repeat = "Run component-edt-export -ComponentId $($Component.componentId), then repeat the check."
    return $(switch ($state.state) {
        'changed' { [pscustomobject]@{ status = 'partial'; reason = "The 1C sources were changed past EDT. $repeat" } }
        'missing' { [pscustomobject]@{ status = 'unverified'; reason = "There is no EDT project in '$($state.project)'. Correct edtProject or restore the folder." } }
        default { [pscustomobject]@{ status = 'stale'; reason = "The EDT sources are newer than the 1C sources. $repeat" } }
    })
}

function Get-ItlEdtCliPath {
    $declared = [string](Get-Setting -EnvName 'EDT_CLI_PATH' -ConfigName 'edtCliPath' -Default '')
    if ($declared) {
        if ((Split-Path -Leaf $declared) -ine '1cedtcli.exe' -or -not (Test-Path -LiteralPath $declared -PathType Leaf)) { throw "ITL_EDT_CLI_MISSING: EDT_CLI_PATH '$declared' is not an existing 1cedtcli.exe. Correct .dev.env and repeat the command." }
        return $declared
    }
    $places = @()
    $products = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) '1C\1cedtstart\products.json'
    if (Test-Path -LiteralPath $products -PathType Leaf) {
        try { $places += @((Read-Utf8Text -Path $products | ConvertFrom-Json).data | ForEach-Object { Split-Path -Parent ([string]$_.location) }) } catch { Write-Verbose $_.Exception.Message }
    }
    $places += @(Get-ChildItem -Path (Join-Path $env:ProgramFiles '1C\1CE\components\1c-edt-*') -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $found = @($places | Where-Object { $_ } | ForEach-Object { Join-Path $_ '1cedtcli.exe' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Sort-Object -Unique | Sort-Object -Descending { $version = [regex]::Match($_, '1c-edt-(\d+(\.\d+)+)').Groups[1].Value; $(if ($version) { [version]$version } else { [version]'0.0' }) })
    if (-not $found.Count) { throw 'ITL_EDT_CLI_MISSING: 1C:EDT is not found on this computer. Install it or set EDT_CLI_PATH in .dev.env to its 1cedtcli.exe. Only component-edt-export needs EDT; checking and transferring the exported 1C sources does not.' }
    return $found[0]
}

function Invoke-ItlEdtCli {
    param([Parameter(Mandatory)][string]$Workspace, [Parameter(Mandatory)][string]$LogPath, [Parameter(Mandatory)][string[]]$Command)

    # EDT copies its startup script to TEMP, so two launches with one TEMP collide.
    $temporary = "$Workspace-tmp"
    [void][IO.Directory]::CreateDirectory($temporary)
    $run = Invoke-ItlNativeProcessCapture -FilePath (Get-ItlEdtCliPath) -Arguments (@('-data', $Workspace, '-command') + $Command) -TimeoutSeconds 7200 -OnTimeout { param($process) Stop-ItlUiToolProcessTree -Process $process } -Environment @{ TEMP = $temporary; TMP = $temporary }
    $text = (@($run.stdout, $run.stderr) | Where-Object { $_ } | ForEach-Object { $_.Trim() }) -join "`n"
    Add-Utf8Text -Path $LogPath -Value "=== $(Join-NativeCommandLineArguments -Arguments $Command)`n$text`n--- exit code: $($run.exitCode)`n"
    return [pscustomobject]@{ exitCode = [int]$run.exitCode; message = $text.Substring(0, [Math]::Min(600, $text.Length)) }
}

function Export-ItlEdtProject {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$Destination, [Parameter(Mandatory)][string]$LogPath)

    $id = [string]$Component.componentId
    $workspace = Join-Path $script:ProjectRoot ".agent-1c/runtime/edt/$(Get-ItlComponentStateFileName -ComponentId $id)"
    $project = [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $Component.edtProject))
    $needed = Get-ItlEdtBaseProject -Component $Component
    $base = $(if ($needed) { $needed.project } else { '' })
    if ($needed -and -not $base) { throw "ITL_EDT_BASE_REQUIRED: extension '$id' changes forms of its configuration ($(@($needed.forms | Select-Object -First 3) -join ', ')). Without the EDT project of that configuration EDT exports them incorrectly and reports no error. Add this project to the repository and declare it as edtProject of the configuration. The 1C sources were not changed." }
    # A kept workspace saves the import; a damaged one is replaced once.
    foreach ($reused in @((Test-Path -LiteralPath $workspace -PathType Container), $false)) {
        if (-not $reused -and (Test-Path -LiteralPath $workspace)) { Remove-Item -LiteralPath $workspace -Recurse -Force }
        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
        $run = $null
        if ($base) {
            $description = Join-Path $script:ProjectRoot "$base/.project"
            $name = [regex]::Match($(if (Test-Path -LiteralPath $description -PathType Leaf) { Read-Utf8Text -Path $description }), '<name>([^<]+)</name>').Groups[1].Value
            if (-not $name -or -not (Test-Path -LiteralPath (Join-Path $workspace ".metadata/.plugins/org.eclipse.core.resources/.projects/$name"))) {
                Set-RunStage -Stage 'edt-import' -Detail "Loading the base project of '$id' into EDT."
                $run = Invoke-ItlEdtCli -Workspace $workspace -LogPath $LogPath -Command @('import', '--project', [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $base)))
            }
        }
        if ($null -eq $run -or $run.exitCode -eq 0) {
            Set-RunStage -Stage 'edt-export' -Detail "Exporting '$id' from EDT."
            $run = Invoke-ItlEdtCli -Workspace $workspace -LogPath $LogPath -Command @('export', '--project', $project, '--configuration-files', $Destination)
        }
        # EDT leaves a part of the files behind when it fails, so only its exit code counts.
        if ($run.exitCode -eq 0 -and (Test-Path -LiteralPath (Join-Path $Destination 'Configuration.xml') -PathType Leaf)) { return }
        if (-not $reused) { break }
    }
    throw "ITL_EDT_EXPORT_FAILED: EDT did not export component '$id' (exit code $($run.exitCode)). $($run.message) Log: $LogPath. The 1C sources were not changed. Correct the EDT project and repeat the command."
}

function Get-ItlEdtDifference {
    # Git compares the trees; only the files it names are read here.
    param([Parameter(Mandatory)][string]$Current, [Parameter(Mandatory)][string]$Exported)

    $text = { param([string]$Path) [IO.File]::ReadAllText($Path).Replace("`r`n", "`n").TrimEnd("`n") }
    if (-not (Test-Path -LiteralPath $Current -PathType Container)) { [void][IO.Directory]::CreateDirectory($Current) }
    $run = Invoke-ItlComponentGitAttempt -Root $script:ProjectRoot -Arguments @('-c', 'core.quotepath=false', 'diff', '--no-index', '--no-renames', '--no-ext-diff', '--name-status', '-z', '--', $Current, $Exported)
    if ($run.exitCode -notin @(0, 1)) { throw "ITL_EDT_COMPARE_FAILED: the exported files could not be compared: $($run.message)" }
    $fields = @($run.stdout.Split([char]0))
    $roots = @($Current, $Exported | ForEach-Object { [IO.Path]::GetFullPath($_).Replace('\', '/').TrimEnd('/') + '/' })
    for ($index = 0; $index + 1 -lt $fields.Count; $index += 2) {
        $path = $fields[$index + 1].Replace('\', '/')
        $root = @($roots | Where-Object { $path.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) })
        if ($root.Count -ne 1) { throw "ITL_EDT_COMPARE_FAILED: unexpected path '$path'." }
        $path = $path.Substring($root[0].Length)
        $change = $(switch ($fields[$index]) { 'A' { 'added' } 'D' { 'deleted' } default { 'updated' } })
        # The infobase index is not a source, and EDT writes new support identifiers of its own.
        if ($path -ceq 'ConfigDumpInfo.xml' -or ($path -ceq 'Ext/ParentConfigurations.bin' -and $change -cne 'added')) { continue }
        if ($change -ceq 'updated' -and $path -match '\.(xml|bsl|txt|html)$' -and (& $text (Join-Path $Current $path)) -ceq (& $text (Join-Path $Exported $path))) { continue }
        [pscustomobject]@{ path = $path; change = $change }
    }
}

function Set-ItlEdtDifference {
    param([Parameter(Mandatory)][string]$Current, [Parameter(Mandatory)][string]$Exported, [Parameter(Mandatory)][string]$Backup, [object[]]$Changes, [Parameter(Mandatory)][scriptblock]$Complete)

    $done = [Collections.Generic.Stack[object]]::new()
    try {
        foreach ($item in @($Changes)) {
            $target = Join-Path $Current $item.path
            $done.Push($item)
            if ($item.change -cne 'added') {
                $copy = Join-Path $Backup $item.path
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
                [IO.File]::Copy($target, $copy)
            }
            if ($item.change -ceq 'deleted') {
                [IO.File]::Delete($target)
                $folder = [IO.Path]::GetDirectoryName($target)
                while ($folder.Length -gt $Current.Length -and -not @([IO.Directory]::GetFileSystemEntries($folder)).Count) { [IO.Directory]::Delete($folder); $folder = [IO.Path]::GetDirectoryName($folder) }
            } else {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                [IO.File]::Copy((Join-Path $Exported $item.path), $target, $true)
            }
        }
        # Without its record the export is not finished, so it is taken back as well.
        return & $Complete
    } catch {
        while ($done.Count) {
            $item = $done.Pop()
            $target = Join-Path $Current $item.path
            $copy = Join-Path $Backup $item.path
            if ($item.change -ceq 'added') { if ([IO.File]::Exists($target)) { [IO.File]::Delete($target) } }
            elseif ([IO.File]::Exists($copy)) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)); [IO.File]::Copy($copy, $target, $true) }
        }
        throw
    }
}

function Invoke-ItlEdtExport {
    param([string]$ComponentId = '', [string]$Path = '', [switch]$Preview, [switch]$ReplaceChanged)

    $component = Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path
    $id = [string]$component.componentId
    if (-not [string](Get-ConfigValueFromObject -Object $component -Path 'edtProject' -Default '')) { throw "ITL_EDT_NOT_DECLARED: component '$id' has no EDT project. Add edtProject with component-set and repeat the command." }
    if (-not (Test-ItlEdtExported -Component $component)) { throw "ITL_EDT_READ_ONLY: component '$id' is declared as '$($component.sourceMode)' and is not edited here. Its EDT project only serves its extensions." }
    $state = Get-ItlEdtState -Component $component
    if ($state.state -ceq 'missing') { throw "ITL_EDT_PROJECT_MISSING: there is no EDT project in '$($state.project)'. Create it by importing '$($component.path)' in EDT, or correct edtProject. Nothing was changed." }
    $result = [ordered]@{ schemaVersion = 1; kind = 'itl-edt-export'; componentId = $id; project = $state.project; path = $component.path; previousState = $state.state
        written = $false; changeCount = 0; changes = @(); replacedCopies = ''; nextAction = '' }
    if ($state.state -ceq 'current') { $result.nextAction = 'The 1C sources already match the EDT project.'; return [pscustomobject]$result }
    if (-not $Preview) { Assert-ItlSourceWriteBranch -Code 'ITL_EDT_BRANCH' }

    $time = [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff')
    $work = Join-Path $script:ProjectRoot ".agent-1c/runtime/edt-export/$time"
    $exported = Join-Path $work 'xml'
    $current = [IO.Path]::GetFullPath((Join-Path $script:ProjectRoot $component.path)).TrimEnd('\')
    $keep = $false
    try {
        Export-ItlEdtProject -Component $component -Destination $exported -LogPath (Join-Path $script:ProjectRoot "logs/components/$(Get-ItlComponentStateFileName -ComponentId $id)/$time-edt.log")
        if ((Get-ItlEdtState -Component $component).source -cne $state.source) { throw "ITL_EDT_PROJECT_CHANGED: the EDT project '$($state.project)' changed during the export. Nothing was changed. Repeat the command." }
        $identity = { param([string]$Root) $file = Join-Path $Root 'Configuration.xml'; $(if (Test-Path -LiteralPath $file -PathType Leaf) { [regex]::Match([IO.File]::ReadAllText($file), '<Configuration uuid="([^"]+)"').Groups[1].Value }) }
        $was = & $identity $current
        if ($was -and $was -cne (& $identity $exported)) { throw "ITL_EDT_PROJECT_MISMATCH: '$($state.project)' and '$($component.path)' are different configurations or extensions. Correct edtProject or path of component '$id'. Nothing was changed." }
        $changes = @(Get-ItlEdtDifference -Current $current -Exported $exported)
        $result.changeCount = $changes.Count
        $result.changes = @($changes | Select-Object -First 100)
        $foreign = $was -and $state.state -cin @('changed', 'not-exported') -and $changes.Count -gt 0
        if ($Preview) {
            $result.nextAction = $(if ($foreign) { 'These files were not written by component-edt-export. Show the difference to the user before replacing them with -ReplaceDesignerChanges.' } else { 'Repeat the command without -ComponentPreview to write the 1C sources.' })
            return [pscustomobject]$result
        }
        if ($foreign -and -not $ReplaceChanged) {
            throw "ITL_EDT_XML_CHANGED: '$($component.path)' holds changes that did not come from the EDT project: by hand, from an infobase or by a merge. Files that differ: $($changes.Count), for example $(@($changes | Select-Object -First 5 | ForEach-Object { $_.path }) -join ', '). Nothing was changed. Repeat with -ComponentPreview for the list and move the needed edits into the EDT project. If the user agrees to drop them, repeat with -ReplaceDesignerChanges; copies are kept."
        }
        Set-RunStage -Stage 'edt-write' -Detail "Writing the 1C sources of '$id'."
        $saved = Set-ItlEdtDifference -Current $current -Exported $exported -Backup (Join-Path $work 'replaced') -Changes $changes -Complete {
            Save-ItlComponentRecord -Component $component -Name 'edtExported' -Record ([pscustomobject][ordered]@{ source = $state.source; xml = (Get-ItlEdtTreeHash -Paths @($component.path)) })
        }
        $keep = [bool]$foreign
        if ($foreign) { $result.replacedCopies = ".agent-1c/runtime/edt-export/$time/replaced" }
        $result.written = $changes.Count -gt 0 -or $saved
        $result.nextAction = 'Check the change with /itl-check, then commit the EDT project, the 1C sources and .agent-1c/project.json together.'
        return [pscustomobject]$result
    } finally {
        $remove = $(if ($keep) { $exported } else { $work })
        if (Test-Path -LiteralPath $remove) { Remove-Item -LiteralPath $remove -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
