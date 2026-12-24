function ConvertTo-ItlComponentCommands {
    param(
        [AllowNull()][object]$Component,
        [Parameter(Mandatory)][string]$ComponentId,
        [Parameter(Mandatory)][ValidateSet('build', 'test', 'package')][string]$Step,
        [Parameter(Mandatory)][string]$DefaultWorkingDirectory
    )

    foreach ($entry in @(Get-ConfigValueFromObject -Object $Component -Path $Step -Default @())) {
        $command = [string](Get-ConfigValueFromObject -Object $entry -Path 'command' -Default '')
        if ($entry -is [string] -or -not $command.Trim()) {
            throw "ITL_COMPONENT_COMMAND_INVALID: every '$Step' entry of component '$ComponentId' must be an object with 'command' and an optional 'args' array, for example { `"command`": `"npm`", `"args`": [`"test`"] }. Correct .agent-1c/project.json."
        }
        $arguments = @(foreach ($value in @(Get-ConfigValueFromObject -Object $entry -Path 'args' -Default @())) {
            if ($null -eq $value -or -not ($value -is [string] -or $value -is [ValueType])) {
                throw "ITL_COMPONENT_COMMAND_INVALID: 'args' of '$Step' command '$command' in component '$ComponentId' must contain only strings, numbers or booleans. Correct .agent-1c/project.json."
            }
            if ($value -is [bool]) { ([string]$value).ToLowerInvariant() } else { [string]$value }
        })
        $timeout = 0
        $declaredTimeout = [string](Get-ConfigValueFromObject -Object $entry -Path 'timeoutSeconds' -Default 1800)
        if (-not [int]::TryParse($declaredTimeout, [ref]$timeout) -or $timeout -lt 1 -or $timeout -gt 86400) {
            throw "ITL_COMPONENT_COMMAND_INVALID: timeoutSeconds '$declaredTimeout' of '$Step' command '$command' in component '$ComponentId' must be a whole number from 1 to 86400. Correct .agent-1c/project.json."
        }
        [pscustomobject][ordered]@{
            command = $command.Trim()
            args = $arguments
            workingDirectory = [string](Get-ConfigValueFromObject -Object $entry -Path 'workingDirectory' -Default $DefaultWorkingDirectory)
            timeoutSeconds = $timeout
        }
    }
}

function ConvertTo-ItlComponentArtifactPaths {
    param([AllowNull()][object]$Component, [Parameter(Mandatory)][string]$ComponentId)

    foreach ($value in @(Get-ConfigValueFromObject -Object $Component -Path 'artifacts' -Default @())) {
        $path = ([string]$value).Trim().Replace('\', '/').TrimEnd('/')
        $parent = $(if ($path.Contains('/')) { $path.Substring(0, $path.LastIndexOf('/')) } else { '' })
        if (-not $path -or $path -match '^/|:' -or $parent -match '[*?]') {
            throw "ITL_COMPONENT_ARTIFACT_PATH_INVALID: artifact '$value' of component '$ComponentId' must be a relative file or directory path; wildcards are allowed only in its last segment. Correct .agent-1c/project.json."
        }
        $path
    }
}

function Get-ItlComponentEntries {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][ValidateSet('build', 'test', 'package', 'artifacts')][string]$Name)
    # The implicit onec-main component of a legacy project has no such fields.
    return @(Get-ConfigValueFromObject -Object $Component -Path $Name -Default @())
}

function Test-ItlComponentHasBuildRoute {
    param([Parameter(Mandatory)][object]$Component)

    foreach ($step in @('build', 'test', 'package')) {
        if (@(Get-ItlComponentEntries -Component $Component -Name $step).Count -gt 0) { return $true }
    }
    return $false
}

function Test-ItlPathInside {
    param([string]$Root, [string]$Path)
    return ($Path -ieq $Root -or $Path.StartsWith($Root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase))
}

function Get-ItlComponentSourceRoot {
    param([Parameter(Mandatory)][object]$Component)

    if ([string]$Component.sourceProvider -ne 'git') { return [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/') }
    $root = [string](Get-ItlComponentGitLocation -Component $Component).root
    if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) {
        throw "ITL_COMPONENT_GIT_SOURCE_UNAVAILABLE: no local Git repository is available for component '$($Component.componentId)'. Clone it and set its repositoryPath in .agent-1c/project.json, then repeat the action."
    }
    return $root
}

function Resolve-ItlComponentPath {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$SourceRoot, [string]$Path)

    # The same rule as Get-ItlComponentGitLocation: paths are project-relative;
    # outside the component repository they are relative to that repository.
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    # .NET Framework rejects wildcards in GetFullPath, so set that segment aside.
    $literal = $Path
    $wildcard = ''
    if ($Path -match '[*?]') {
        $cut = $Path.LastIndexOfAny([char[]]'\/') + 1
        $literal = $Path.Substring(0, $cut)
        $wildcard = '\' + $Path.Substring($cut)
    }
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, $literal)).TrimEnd('\', '/')
    if (-not (Test-ItlPathInside -Root $SourceRoot -Path $full)) {
        $full = [IO.Path]::GetFullPath([IO.Path]::Combine($SourceRoot, $literal)).TrimEnd('\', '/')
    }
    if (-not (Test-ItlPathInside -Root $SourceRoot -Path $full)) {
        throw "ITL_COMPONENT_PATH_OUTSIDE: path '$Path' of component '$($Component.componentId)' leaves its source root. Use a path inside the project, or set sourceProvider 'git' and repositoryPath for a component in another repository."
    }
    return $full + $wildcard
}

function ConvertTo-ItlComponentRelativePath {
    param([Parameter(Mandatory)][string]$SourceRoot, [Parameter(Mandatory)][string]$FullPath)

    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $base = $(if (Test-ItlPathInside -Root $projectRoot -Path $FullPath) { $projectRoot } else { $SourceRoot })
    return $FullPath.Substring($base.Length).TrimStart('\').Replace('\', '/')
}

function Get-ItlComponentStateFileName {
    param([Parameter(Mandatory)][string]$ComponentId)
    # '/' is the only allowed id character that is unsafe in a file name.
    return $ComponentId.Replace('/', '%2F')
}

function Get-ItlComponentEvidencePath {
    param([Parameter(Mandatory)][string]$ComponentId)
    return (Join-Path $script:ProjectRoot ('.agent-1c/runtime/component-checks/' + (Get-ItlComponentStateFileName -ComponentId $ComponentId) + '.json'))
}

function Get-ItlComponentResultRoot {
    param([Parameter(Mandatory)][object]$Component)

    $declared = [string]$Component.artifactsPath
    $relative = $(if ($declared) { $declared } else { 'build/result/components/' + (Get-ItlComponentStateFileName -ComponentId $Component.componentId) })
    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $full = [IO.Path]::GetFullPath([IO.Path]::Combine($projectRoot, $relative)).TrimEnd('\', '/')
    if (-not (Test-ItlPathInside -Root $projectRoot -Path $full) -or $full -ieq $projectRoot) {
        throw "ITL_COMPONENT_RESULT_PATH_INVALID: artifactsPath '$declared' of component '$($Component.componentId)' must be a directory inside the project. Correct it or remove it to use build/result/components."
    }
    return $full
}

function ConvertTo-ItlPathPattern {
    param([Parameter(Mandatory)][string]$FullPath)
    # Only the last segment can hold a wildcard. It never crosses a separator.
    return [regex]::Escape($FullPath).Replace('\*', '[^\\]*').Replace('\?', '[^\\]')
}

function Get-ItlComponentOutputPattern {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$SourceRoot, [string[]]$InputPaths)

    $projectRoot = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\', '/')
    $patterns = @('.agent-1c\runtime', 'logs\components', 'build\result' | ForEach-Object { ConvertTo-ItlPathPattern -FullPath "$projectRoot\$_" })
    foreach ($artifact in @(Get-ItlComponentEntries -Component $Component -Name artifacts)) {
        $patterns += ConvertTo-ItlPathPattern -FullPath (Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $artifact)
    }
    # A result directory that holds the sources must not hide them.
    $resultRoot = Get-ItlComponentResultRoot -Component $Component
    if (@($InputPaths | Where-Object { Test-ItlPathInside -Root $resultRoot -Path $_ }).Count -eq 0) {
        $patterns += ConvertTo-ItlPathPattern -FullPath $resultRoot
    }
    return [regex]::new('^(?:' + ($patterns -join '|') + ')(?:\\|$)', 'IgnoreCase,CultureInvariant')
}

function Get-ItlGitTopLevel {
    param([Parameter(Mandatory)][string]$Path)

    $current = $(if (Test-Path -LiteralPath $Path -PathType Container) { $Path } else { Split-Path -Parent $Path })
    while ($current) {
        if (Test-Path -LiteralPath (Join-Path $current '.git')) { return $current.TrimEnd('\') }
        $current = Split-Path -Parent $current
    }
    return ''
}

function Get-ItlGitPathSpec {
    param([Parameter(Mandatory)][string]$TopLevel, [Parameter(Mandatory)][string]$FullPath)
    $relative = $FullPath.Substring($TopLevel.Length).TrimStart('\').Replace('\', '/')
    return ':(literal,icase)' + $(if ($relative) { $relative } else { '.' })
}

function Get-ItlComponentSourceFiles {
    param([Parameter(Mandatory)][string]$FullPath)

    $topLevel = Get-ItlGitTopLevel -Path $FullPath
    if (-not $topLevel) {
        if (Test-Path -LiteralPath $FullPath -PathType Leaf) { return $FullPath }
        return @(Get-ChildItem -LiteralPath $FullPath -Recurse -File -Force | ForEach-Object { $_.FullName })
    }
    foreach ($relative in @(Get-GitPathListAt -Root $topLevel -Arguments @('ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', (Get-ItlGitPathSpec -TopLevel $topLevel -FullPath $FullPath)))) {
        $file = [IO.Path]::GetFullPath([IO.Path]::Combine($topLevel, $relative)).TrimEnd('\')
        if ([IO.File]::Exists($file)) {
            $file
        } elseif (Test-Path -LiteralPath (Join-Path $file '.git')) {
            # Git lists a nested repository or submodule as one entry. Its files
            # are inputs too; otherwise their changes would keep old evidence.
            Get-ItlComponentSourceFiles -FullPath $file
        }
    }
}

function Get-ItlComponentInputPaths {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$SourceRoot)

    $paths = @($Component.paths | ForEach-Object { Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $_ })
    if ($Component.testsPath) {
        $tests = Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $Component.testsPath
        # Tests of an external component can live in the project repository.
        $projectTests = [IO.Path]::GetFullPath([IO.Path]::Combine($script:ProjectRoot, [string]$Component.testsPath)).TrimEnd('\', '/')
        if (-not (Test-Path -LiteralPath $tests) -and (Test-Path -LiteralPath $projectTests)) { $tests = $projectTests }
        $paths += $tests
    }
    return @($paths | Select-Object -Unique)
}

function Get-ItlComponentInputSnapshot {
    param([Parameter(Mandatory)][object]$Component)

    $sourceRoot = Get-ItlComponentSourceRoot -Component $Component
    $inputPaths = @(Get-ItlComponentInputPaths -Component $Component -SourceRoot $sourceRoot)
    $outputs = Get-ItlComponentOutputPattern -Component $Component -SourceRoot $sourceRoot -InputPaths $inputPaths
    $files = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    $missing = @()
    foreach ($inputPath in $inputPaths) {
        $sources = @(if (Test-Path -LiteralPath $inputPath) { Get-ItlComponentSourceFiles -FullPath $inputPath })
        if ($sources.Count -eq 0) { $missing += ConvertTo-ItlComponentRelativePath -SourceRoot $sourceRoot -FullPath $inputPath }
        foreach ($file in $sources) {
            if ($outputs.IsMatch($file) -or $file -match '\\\.git(\\|$)') { continue }
            $files[(ConvertTo-ItlComponentRelativePath -SourceRoot $sourceRoot -FullPath $file)] = Get-ItlFileSha256 -Path $file
        }
    }

    $commands = [ordered]@{
        build = @(Get-ItlComponentEntries -Component $Component -Name build); test = @(Get-ItlComponentEntries -Component $Component -Name test); package = @(Get-ItlComponentEntries -Component $Component -Name package); artifacts = @(Get-ItlComponentEntries -Component $Component -Name artifacts)
    } | ConvertTo-Json -Depth 6 -Compress
    if (Test-ItlExternalFileKind -Kind $Component.kind) { $commands += Get-ItlExternalFileBaseIdentity -Component $Component }
    $text = [Text.StringBuilder]::new()
    foreach ($name in $files.Keys) { [void]$text.Append($name).Append([char]0).Append($files[$name]).Append("`n") }
    [void]$text.Append($commands)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text.ToString())) } finally { $sha.Dispose() }
    [pscustomobject]@{
        fingerprint = ([BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
        files = $files
        missing = $missing
        sourceRoot = $sourceRoot
        inputPaths = $inputPaths
        outputs = $outputs
    }
}

function Get-ItlComponentInputFingerprint {
    param([Parameter(Mandatory)][object]$Component)

    $snapshot = Get-ItlComponentInputSnapshot -Component $Component
    [pscustomobject][ordered]@{ fingerprint = $snapshot.fingerprint; fileCount = $snapshot.files.Count }
}

function Get-ItlComponentSourceIdentity {
    param([Parameter(Mandatory)][object]$Snapshot)

    $commit = ''
    $topLevel = Get-ItlGitTopLevel -Path $Snapshot.inputPaths[0]
    if ($topLevel) {
        $commit = [string](& git -C $topLevel rev-parse --verify --quiet HEAD 2>$null)
        if ($LASTEXITCODE -ne 0) { $commit = '' }
    }
    if (-not $commit) { return [pscustomobject]@{ commit = ''; status = 'unversioned' } }

    foreach ($inputPath in $Snapshot.inputPaths) {
        $owner = Get-ItlGitTopLevel -Path $inputPath
        if (-not $owner) { return [pscustomobject]@{ commit = $commit; status = 'modified' } }
        # A rebuilt artifact kept in Git is output, not a source change.
        $changes = @(Get-GitPathListAt -Root $owner -CheckFileScan -Arguments @('status', '--porcelain=v1', '-z', '--no-renames', '--untracked-files=all', '--', (Get-ItlGitPathSpec -TopLevel $owner -FullPath $inputPath)) |
            Where-Object { -not $Snapshot.outputs.IsMatch([IO.Path]::GetFullPath([IO.Path]::Combine($owner, $_.Substring(3))).TrimEnd('\')) })
        if ($changes.Count -gt 0) { return [pscustomobject]@{ commit = $commit; status = 'modified' } }
    }
    return [pscustomobject]@{ commit = $commit; status = 'exact' }
}

function Get-ItlComponentArtifacts {
    param([Parameter(Mandatory)][object]$Component, [Parameter(Mandatory)][string]$SourceRoot)

    $files = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    $missing = @()
    foreach ($artifact in @(Get-ItlComponentEntries -Component $Component -Name artifacts)) {
        $full = Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $artifact
        $parent = $full.Substring(0, $full.LastIndexOf('\'))
        $pattern = [regex]::new('^' + (ConvertTo-ItlPathPattern -FullPath $full) + '$', 'IgnoreCase,CultureInvariant')
        $found = @(if (Test-Path -LiteralPath $parent -PathType Container) {
            Get-ChildItem -LiteralPath $parent -Force | Where-Object { $pattern.IsMatch($_.FullName) } | ForEach-Object {
                if ($_.PSIsContainer) { Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force } else { $_ }
            }
        })
        if ($found.Count -eq 0) { $missing += $artifact }
        foreach ($file in $found) { $files[(ConvertTo-ItlComponentRelativePath -SourceRoot $SourceRoot -FullPath $file.FullName)] = $file.FullName }
    }
    [pscustomobject]@{
        missing = $missing
        files = @(foreach ($name in $files.Keys) {
            [pscustomobject][ordered]@{ path = $name; sha256 = Get-ItlFileSha256 -Path $files[$name]; length = ([IO.FileInfo]$files[$name]).Length }
        })
    }
}

function Resolve-ItlComponentExecutable {
    param([Parameter(Mandatory)][string]$Command, [Parameter(Mandatory)][string]$WorkingDirectory)

    $extensions = @('.exe', '.com', '.cmd', '.bat')
    $found = @()
    if ($Command -notmatch '[\\/]') {
        # Node installs an extensionless shell script next to npm.cmd; only the
        # forms Windows can start are candidates, in PATH order.
        $found = @(Get-Command -Name ([Management.Automation.WildcardPattern]::Escape($Command)) -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Path })
    }
    if ($found.Count -eq 0) {
        foreach ($base in @($WorkingDirectory, $script:ProjectRoot)) {
            $path = [IO.Path]::GetFullPath([IO.Path]::Combine($base, $Command))
            $found += @(@('') + $extensions | ForEach-Object { $path + $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
        }
    }
    $executable = @($found | Where-Object { [IO.Path]::GetExtension($_) -in $extensions }) | Select-Object -First 1
    if (-not $executable) {
        if ($found.Count -gt 0) { throw "ITL_COMPONENT_COMMAND_NOT_EXECUTABLE: Windows cannot start '$($found[0])' directly. Declare its interpreter as the command, for example powershell.exe with args -NoProfile, -File and the script, then repeat component-build." }
        throw "ITL_COMPONENT_COMMAND_NOT_FOUND: '$Command' was not found on PATH or relative to the working directory. Install the tool for the current user or correct the command in .agent-1c/project.json, then repeat component-build."
    }
    if ([IO.Path]::GetFileName($executable) -match '^(1cv8.*|1cestart|ib(cmd|srv))\.exe$') {
        # A direct launch would bypass the per-infobase session guard.
        throw "ITL_COMPONENT_COMMAND_ONEC: component commands must not start 1C ('$Command'). Remove it and check the 1C component through check-dev-branch."
    }
    return $executable
}

function ConvertTo-ItlComponentInvocation {
    param([Parameter(Mandatory)][string]$Executable, [string[]]$Arguments = @())

    if ([IO.Path]::GetExtension($Executable) -notin @('.cmd', '.bat')) {
        return [pscustomobject]@{ file = $Executable; arguments = $Arguments }
    }
    # cmd.exe does not understand \" and expands % and & in arguments. Quote every
    # value for cmd itself. The shared launcher escapes literal quotes, so they
    # arrive through a variable that cmd expands before it parses the line.
    $values = foreach ($value in @($Executable) + @($Arguments)) {
        if ($value -match '[\r\n\x00]') { throw "ITL_COMPONENT_ARGUMENT_UNSUPPORTED: '$([IO.Path]::GetFileName($Executable))' is a batch file and cannot receive a line break in an argument. Put the text in a file or call the underlying program directly." }
        $text = [regex]::Replace($value, '(\\+)("|$)', '$1$1$2').Replace('%', '%%cd:~,%').Replace('"', '%ITL_QUOTE%%ITL_QUOTE%')
        '%ITL_QUOTE%' + $text + '%ITL_QUOTE%'
    }
    [pscustomobject]@{
        file = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
        arguments = @('/d', '/e:on', '/v:off', '/s', '/c', ('chcp 65001>nul&' + ($values -join ' ')))
    }
}

function Invoke-ItlComponentCommand {
    param(
        [Parameter(Mandatory)][object]$Component,
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][object]$Command,
        [Parameter(Mandatory)][string]$LogPath
    )

    $result = [ordered]@{ step = $Step; command = $Command.command; args = @($Command.args); exitCode = $null; durationSeconds = 0.0; status = 'failed' }
    $problem = ''
    $output = @{ stdout = ''; stderr = '' }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    # Python writes the ANSI code page to a pipe unless told otherwise.
    $childEnvironment = @{ ITL_QUOTE = '"'; PYTHONIOENCODING = 'utf-8' }
    $previous = @{}
    foreach ($name in $childEnvironment.Keys) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    try {
        $workingDirectory = Resolve-ItlComponentPath -Component $Component -SourceRoot $SourceRoot -Path $Command.workingDirectory
        if (Test-Path -LiteralPath $workingDirectory -PathType Leaf) { $workingDirectory = Split-Path -Parent $workingDirectory }
        if (-not (Test-Path -LiteralPath $workingDirectory -PathType Container)) {
            throw "ITL_COMPONENT_WORKING_DIRECTORY_MISSING: '$($Command.workingDirectory)' does not exist. Correct workingDirectory in .agent-1c/project.json, then repeat component-build."
        }
        $invocation = ConvertTo-ItlComponentInvocation -Executable (Resolve-ItlComponentExecutable -Command $Command.command -WorkingDirectory $workingDirectory) -Arguments $Command.args
        foreach ($name in $childEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $childEnvironment[$name], 'Process') }
        $capture = Invoke-ItlNativeProcessCapture -FilePath $invocation.file -Arguments $invocation.arguments -WorkingDirectory $workingDirectory -TimeoutSeconds $Command.timeoutSeconds -OnTimeout {
            param($process)
            $cleanup = Stop-ItlUiToolProcessTree -Process $process
            # The launcher drops what a hung command printed, although it is the
            # only clue. Its pending readers complete once the tree is gone.
            foreach ($stream in @('stdout', 'stderr')) {
                $reader = Get-Variable -Name ($stream + 'Task') -ValueOnly -ErrorAction SilentlyContinue
                if ($null -ne $reader -and $reader.Wait(5000)) { $output[$stream] = [string]$reader.Result }
            }
            $cleanup
        }
        $output.stdout = $capture.stdout
        $output.stderr = $capture.stderr
        $result.exitCode = [int]$capture.exitCode
        if ($result.exitCode -eq 0) { $result.status = 'passed' }
        else { $problem = "ITL_COMPONENT_STEP_FAILED: '$Step' command '$($Command.command)' of component '$($Component.componentId)' returned exit code $($result.exitCode). Read the log, correct the cause and repeat component-build." }
    } catch {
        $problem = $_.Exception.Message
        if ($problem -like 'NATIVE_PROCESS_TIMEOUT*') {
            $stopped = $(if ($problem -match 'confirmed=True') { 'Its process tree was stopped' } else { 'Stopping its process tree was not confirmed; check for a remaining process' })
            $problem = "ITL_COMPONENT_STEP_TIMEOUT: '$Step' command '$($Command.command)' of component '$($Component.componentId)' did not finish in $($Command.timeoutSeconds) seconds or left a background process holding its output. $stopped. Use a command that exits on its own or raise timeoutSeconds, then repeat component-build."
        } elseif ($problem -notlike 'ITL_*') {
            $problem = "ITL_COMPONENT_STEP_NOT_STARTED: '$Step' command '$($Command.command)' of component '$($Component.componentId)' could not run: $problem"
        }
    } finally {
        foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
    }
    $result.durationSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
    Add-Utf8Text -Path $LogPath -Value (@(
        "=== ${Step}: $(Join-NativeCommandLineArguments -Arguments (@($Command.command) + @($Command.args)))"
        $output.stdout.TrimEnd()
        $output.stderr.TrimEnd()
        "--- $($result.status); exit code: $($result.exitCode); seconds: $($result.durationSeconds) $problem"
        ''
    ) -join [Environment]::NewLine)
    [pscustomobject]@{ record = [pscustomobject]$result; problem = $problem }
}

function Invoke-ItlComponentBuildRoute {
    param(
        [Parameter(Mandatory)][object]$Component,
        [ValidateSet('build', 'test', 'package')][string[]]$Steps = @('build', 'test', 'package')
    )

    $id = [string]$Component.componentId
    $evidencePath = Get-ItlComponentEvidencePath -ComponentId $id
    # An interrupted run must not leave an earlier success as current evidence.
    if (Test-Path -LiteralPath $evidencePath -PathType Leaf) { Remove-Item -LiteralPath $evidencePath -Force }
    $logRelative = 'logs/components/{0}/{1}.log' -f (Get-ItlComponentStateFileName -ComponentId $id), [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff')

    $evidence = [ordered]@{
        schemaVersion = 1
        kind = 'itl-component-check'
        componentId = $id
        status = 'not-run'
        testStatus = $(if (@(Get-ItlComponentEntries -Component $Component -Name test).Count -gt 0) { 'not-run' } else { 'not-declared' })
        sourceFingerprint = ''
        sourceCommit = ''
        sourceIdentityStatus = 'unversioned'
        steps = @()
        artifacts = @()
        logPath = ''
        error = ''
        nextStep = ''
        finishedAtUtc = ''
    }
    $problem = ''
    $executed = @()
    $skipped = @(@('build', 'test', 'package') | Where-Object { $_ -notin $Steps -and @(Get-ItlComponentEntries -Component $Component -Name $_).Count -gt 0 })
    $planned = @(foreach ($step in @('build', 'test', 'package')) {
        if ($step -in $Steps) { foreach ($command in @(Get-ItlComponentEntries -Component $Component -Name $step)) { [pscustomobject]@{ step = $step; command = $command } } }
    })
    if ($planned.Count -eq 0) {
        $evidence.nextStep = "Declare build, test or package commands of component '$id' in .agent-1c/project.json, then run component-build -ComponentId $id."
    } else {
        try {
            $evidence.logPath = $logRelative
            $before = Get-ItlComponentInputSnapshot -Component $Component
            $evidence.sourceFingerprint = $before.fingerprint
            if ($before.missing.Count -gt 0) {
                throw "ITL_COMPONENT_SOURCE_MISSING: component '$id' has no source files under: $($before.missing -join ', '). Create them, stop ignoring them in Git, or correct paths/testsPath in .agent-1c/project.json, then repeat component-build."
            }
            $identity = Get-ItlComponentSourceIdentity -Snapshot $before
            $evidence.sourceCommit = $identity.commit
            $evidence.sourceIdentityStatus = $identity.status

            foreach ($item in $planned) {
                Set-RunStage -Stage "component-build.$($item.step)" -Detail "Component ${id}: $($item.command.command)"
                if (Test-ItlExternalFileKind -Kind $Component.kind) { $run = Invoke-ItlExternalFileCommand -Component $Component -Step $item.step -Command $item.command -LogPath (Join-Path $script:ProjectRoot $logRelative) }
                else { $run = Invoke-ItlComponentCommand -Component $Component -SourceRoot $before.sourceRoot -Step $item.step -Command $item.command -LogPath (Join-Path $script:ProjectRoot $logRelative) }
                $executed += $run.record
                if ($run.problem) { $problem = $run.problem; break }
            }
            $evidence.steps = $executed
            $testRuns = @($executed | Where-Object { $_.step -eq 'test' })
            if (@($testRuns | Where-Object { $_.status -eq 'failed' }).Count -gt 0) { $evidence.testStatus = 'failed' }
            elseif ($testRuns.Count -gt 0 -and $testRuns.Count -eq @(Get-ItlComponentEntries -Component $Component -Name test).Count) { $evidence.testStatus = 'passed' }

            # After a failed or skipped build the files on disk have an unknown
            # origin. A build with failed tests can still be handed over as such.
            $builds = @($executed | Where-Object { $_.step -eq 'build' -and $_.status -eq 'passed' })
            if ($builds.Count -eq @(Get-ItlComponentEntries -Component $Component -Name build).Count) {
                $artifacts = Get-ItlComponentArtifacts -Component $Component -SourceRoot $before.sourceRoot
                $evidence.artifacts = @($artifacts.files)
                if (-not $problem -and 'package' -notin $skipped -and $artifacts.missing.Count -gt 0) {
                    $problem = "ITL_COMPONENT_ARTIFACT_MISSING: the commands of component '$id' finished, but did not produce: $($artifacts.missing -join ', '). Correct the command or the artifacts list in .agent-1c/project.json, then repeat component-build."
                }
            }

            $after = Get-ItlComponentInputSnapshot -Component $Component
            if ($after.fingerprint -cne $before.fingerprint) {
                $changed = @(@($before.files.Keys) + @($after.files.Keys) | Select-Object -Unique | Where-Object {
                    -not $before.files.ContainsKey($_) -or -not $after.files.ContainsKey($_) -or $before.files[$_] -cne $after.files[$_]
                })
                # A run over moving sources proves nothing about either version.
                if ($evidence.testStatus -eq 'passed') { $evidence.testStatus = 'not-run' }
                if (-not $problem) {
                    $problem = "ITL_COMPONENT_INPUTS_CHANGED: source files of component '$id' changed during the run: $(@($changed | Select-Object -First 5) -join ', ')$(if ($changed.Count -gt 5) { " and $($changed.Count - 5) more" }). If the commands generate them, add them to .gitignore or to artifacts; then repeat component-build."
                }
            }
        } catch {
            $problem = $_.Exception.Message
        }
        if ($problem -like 'ITL_COMPONENT_COMMAND_NOT_FOUND*') {
            # An absent toolchain says nothing about the component itself.
            $evidence.status = 'unverified'
            if ($evidence.testStatus -eq 'failed') { $evidence.testStatus = 'not-run' }
            $evidence.error = $problem
            $evidence.nextStep = "Install the named tool or check the component where it is available, then run component-build -ComponentId $id."
        } elseif ($problem) {
            $evidence.status = 'failed'
            $evidence.error = $problem
            $evidence.nextStep = "Correct the reported cause, then run component-build -ComponentId $id."
        } elseif ($evidence.testStatus -eq 'passed' -and $skipped.Count -eq 0) {
            $evidence.status = 'passed'
        } else {
            $evidence.status = 'partial'
            $evidence.nextStep = $(if ($evidence.testStatus -eq 'not-declared') { "Declare test commands of component '$id' in .agent-1c/project.json to make its result verifiable." } else { "Run component-build -ComponentId $id to complete the skipped steps: $($skipped -join ', ')." })
        }
        if (-not (Test-Path -LiteralPath (Join-Path $script:ProjectRoot $logRelative) -PathType Leaf)) { $evidence.logPath = '' }
    }
    $evidence.finishedAtUtc = [DateTime]::UtcNow.ToString('o')
    Write-Utf8TextAtomic -Path $evidencePath -Value (([pscustomobject]$evidence | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    return [pscustomobject]$evidence
}

function Get-ItlComponentBuildEvidence {
    param([Parameter(Mandatory)][object]$Component)

    $path = Get-ItlComponentEvidencePath -ComponentId $Component.componentId
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $evidence = Read-Utf8Text -Path $path | ConvertFrom-Json } catch { $evidence = $null }
    if ([string](Get-ConfigValueFromObject -Object $evidence -Path 'kind' -Default '') -cne 'itl-component-check' -or [string]$evidence.componentId -cne [string]$Component.componentId) {
        Write-Warning "Component evidence '$path' is unreadable and is ignored. Run component-build -ComponentId $($Component.componentId)."
        return $null
    }

    $staleReason = ''
    try {
        $snapshot = Get-ItlComponentInputSnapshot -Component $Component
        if ($snapshot.fingerprint -cne [string]$evidence.sourceFingerprint) {
            $staleReason = 'source-changed'
        } elseif (@($evidence.artifacts).Count -gt 0) {
            # A failed build records no artifacts; files left from an earlier
            # build must not turn its current failure into a stale result.
            $actual = @((Get-ItlComponentArtifacts -Component $Component -SourceRoot $snapshot.sourceRoot).files | ForEach-Object { "$($_.path)|$($_.sha256)" })
            $recorded = @($evidence.artifacts | ForEach-Object { "$($_.path)|$($_.sha256)" })
            if (($actual -join "`n") -cne ($recorded -join "`n")) { $staleReason = 'artifacts-changed' }
        }
    } catch {
        $staleReason = 'source-unavailable'
    }
    $evidence | Add-Member -NotePropertyName fresh -NotePropertyValue (-not $staleReason) -Force
    $evidence | Add-Member -NotePropertyName staleReason -NotePropertyValue $staleReason -Force
    return $evidence
}

function Export-ItlComponentPackage {
    param([Parameter(Mandatory)][object]$Component, [switch]$AllowUnverified)

    $id = [string]$Component.componentId
    $rebuild = "Run component-build -ComponentId $id, then repeat component-package."
    $evidence = Get-ItlComponentBuildEvidence -Component $Component
    if ($null -eq $evidence) { throw "ITL_COMPONENT_NOT_BUILT: component '$id' has no recorded build. $rebuild" }
    if (@(Get-ItlComponentEntries -Component $Component -Name artifacts).Count -eq 0) { throw "ITL_COMPONENT_ARTIFACTS_NOT_DECLARED: component '$id' declares no artifacts to hand over. Add them to artifacts in .agent-1c/project.json. $rebuild" }
    if (@($evidence.artifacts).Count -eq 0) { throw "ITL_COMPONENT_ARTIFACTS_NOT_BUILT: the last run of component '$id' ($($evidence.status)) recorded no artifacts. $rebuild" }

    # Only recorded bytes can leave the project, whatever their check status is.
    $sourceRoot = Get-ItlComponentSourceRoot -Component $Component
    $actual = @{}
    foreach ($artifact in (Get-ItlComponentArtifacts -Component $Component -SourceRoot $sourceRoot).files) { $actual[$artifact.path] = $artifact.sha256 }
    $different = @($evidence.artifacts | Where-Object { -not $actual.ContainsKey($_.path) -or $actual[$_.path] -cne $_.sha256 } | ForEach-Object { $_.path })
    $different += @($actual.Keys | Where-Object { $_ -notin @($evidence.artifacts | ForEach-Object { $_.path }) })
    if ($different.Count -gt 0) { throw "ITL_COMPONENT_ARTIFACT_CHANGED: artifacts of component '$id' differ from the recorded build: $(@($different | Select-Object -First 5) -join ', '). $rebuild" }

    $limitations = @(
        if ($evidence.testStatus -ne 'passed') { "tests-$($evidence.testStatus)" }
        if ($evidence.status -eq 'failed') { 'check-failed' } elseif ($evidence.testStatus -eq 'passed' -and $evidence.status -ne 'passed') { 'steps-skipped' }
        if (-not $evidence.fresh) { 'source-changed-after-check' }
    )
    $verified = $limitations.Count -eq 0
    if (-not $verified) {
        if ((Get-VerificationPolicy) -eq 'block') {
            throw "ITL_COMPONENT_RESULT_UNVERIFIED: component-package stopped because verificationPolicy=block and the component check of '$id' is not complete: $($limitations -join ', '). $(if ($evidence.testStatus -eq 'not-declared') { 'Declare its test commands. ' })$rebuild"
        }
        Write-Warning "Component '$id' is handed over unverified: $($limitations -join ', '). The manifest records this status.$(if ($AllowUnverified) { ' The explicit override was accepted.' })"
    }

    $resultRoot = Get-ItlComponentResultRoot -Component $Component
    foreach ($artifact in @(Get-ItlComponentEntries -Component $Component -Name artifacts)) {
        $pattern = [regex]::new('^' + (ConvertTo-ItlPathPattern -FullPath (Resolve-ItlComponentPath -Component $Component -SourceRoot $sourceRoot -Path $artifact)) + '(\\|$)', 'IgnoreCase,CultureInvariant')
        if ($pattern.IsMatch($resultRoot)) { throw "ITL_COMPONENT_RESULT_PATH_INVALID: artifactsPath of component '$id' lies inside its artifact '$artifact', so every export would change the checked files. Choose another artifactsPath or remove it." }
    }
    $directory = Join-Path $resultRoot ([DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff'))
    $external = Test-ItlExternalFileKind -Kind $Component.kind
    $manifestPath = Join-Path $directory 'component.manifest.json'
    $manifest = [pscustomobject][ordered]@{
        schemaVersion = 1
        kind = 'itl-component-result'
        componentId = $id
        componentKind = [string]$Component.kind
        provider = [string]$Component.sourceProvider
        sourceCommit = [string]$evidence.sourceCommit
        sourceIdentityStatus = [string]$evidence.sourceIdentityStatus
        sourceFingerprint = [string]$evidence.sourceFingerprint
        testStatus = [string]$evidence.testStatus
        status = $(if ($evidence.status -eq 'passed' -and -not $verified) { 'partial' } else { [string]$evidence.status })
        verified = $verified
        limitations = @($limitations)
        # An external file is handed over by itself, without its build folder.
        artifacts = @($evidence.artifacts | ForEach-Object { [pscustomobject][ordered]@{ path = $(if ($external) { Split-Path -Leaf $_.path } else { $_.path }); sha256 = $_.sha256; length = $_.length } })
        dependencies = @($Component.dependencies)
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
    }
    if (Test-Path -LiteralPath $directory) { throw "ITL_COMPONENT_RESULT_EXISTS: '$directory' already exists. Repeat component-package." }
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    try {
        foreach ($artifact in $manifest.artifacts) {
            $source = Resolve-ItlComponentPath -Component $Component -SourceRoot $sourceRoot -Path $(if ($external) { (Split-Path -Parent @($Component.artifacts)[0]).Replace('\', '/') + '/' + $artifact.path } else { $artifact.path })
            $target = Join-Path $directory $artifact.path.Replace('/', '\')
            if ($target -ieq $manifestPath) { throw "ITL_COMPONENT_ARTIFACT_PATH_INVALID: artifact '$($artifact.path)' would replace the result manifest. Rename it and repeat component-build." }
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
            [IO.File]::Copy($source, $target)
            if ((Get-ItlFileSha256 -Path $target) -cne $artifact.sha256) { throw "ITL_COMPONENT_ARTIFACT_CHANGED: '$($artifact.path)' changed while it was being copied. $rebuild" }
        }
        # Written last: a directory without a manifest is not a result.
        Write-Utf8TextAtomic -Path $manifestPath -Value (($manifest | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    } catch {
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    return [pscustomobject][ordered]@{ manifestPath = $manifestPath; manifest = $manifest }
}

function Invoke-ItlComponentBuildAction {
    param([string]$ComponentId = '', [string]$Path = '')

    $evidence = Invoke-ItlComponentBuildRoute -Component (Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path)
    $evidence | ConvertTo-Json -Depth 8
    if ($evidence.status -in @('failed', 'unverified')) { throw "$($evidence.error)$(if ($evidence.logPath) { " Log: $($evidence.logPath)" })" }
    if ($evidence.nextStep) { Write-Warning "Component '$($evidence.componentId)' check status: $($evidence.status). $($evidence.nextStep)" }
}

function Invoke-ItlComponentPackageAction {
    param([string]$ComponentId = '', [string]$Path = '', [switch]$AllowUnverified)

    $package = Export-ItlComponentPackage -Component (Resolve-ItlProjectComponent -ComponentId $ComponentId -Path $Path) -AllowUnverified:$AllowUnverified
    $directory = Split-Path -Parent $package.manifestPath
    Set-RunResultArtifacts -ResultPath $(if ($package.manifest.componentKind -cin @('onec-processor', 'onec-report')) { Join-Path $directory $package.manifest.artifacts[0].path } else { $directory }) -ResultManifestPath $package.manifestPath
    $package | ConvertTo-Json -Depth 8
}
