function Get-ItlLegacyBridgeState {
    param([string]$Operation)

    $state = Read-DevBranchState -Name $DevBranchName
    Assert-DevelopmentBranchWorktreeContext -State $state -Operation $Operation
    Assert-CurrentProjectRootMatchesDevBranchState -State $state -Operation $Operation
    Assert-DevBranchExtensionInitialized -State $state -Operation $Operation
    $branchBase = [string](Get-StateValue -State $state -Name "devBranchInfoBasePath" -Default "")
    if (-not $branchBase) { throw "$Operation cannot prove the branch infobase from ITL state." }
    $sourceBase = [string](Get-SourceInfoBasePath)
    $sameAsSource = if ([string](Get-StateValue -State $state -Name "infoBaseKind" -Default "file") -eq "server") {
        [string]::Equals($sourceBase, $branchBase, [System.StringComparison]::OrdinalIgnoreCase)
    } else {
        $sourceBase -and [string]::Equals((Resolve-Agent1cFullPath -Path $sourceBase), (Resolve-Agent1cFullPath -Path $branchBase), [System.StringComparison]::OrdinalIgnoreCase)
    }
    if ($sameAsSource) {
        throw "$Operation refused to target the source infobase."
    }
    Sync-DevBranchContextToDotEnv -State $state -AllowIncompleteExtension
    $activePath = [string](Get-EnvValue -Name "INFOBASE_PATH" -Default "")
    $contextMatches = if ([string](Get-StateValue -State $state -Name "infoBaseKind" -Default "file") -eq "server") {
        [string]::Equals($activePath, $branchBase, [System.StringComparison]::OrdinalIgnoreCase)
    } else {
        [string]::Equals((Resolve-Agent1cFullPath -Path $activePath), (Resolve-Agent1cFullPath -Path $branchBase), [System.StringComparison]::OrdinalIgnoreCase)
    }
    if (-not $contextMatches) {
        throw "$Operation could not reconcile INFOBASE_PATH to the branch infobase."
    }
    return $state
}

function Invoke-ItlTransactionalBranchDump {
    param(
        [object]$State,
        [string[]]$ObjectPaths = @()
    )

    Assert-CleanGit
    Assert-SingleManagedExtensionArtifact -State $State
    $kind = Get-DevBranchKind -State $State
    $extensionName = ""
    $relativeTarget = if ($kind -eq "extension") {
        $extensionName = Require-DevBranchExtensionName -State $State
        Get-DevBranchExtensionExportPath -State $State
    } else { Get-ExportPath }
    $target = Assert-ExportPathInsideProject -ExportPath $relativeTarget
    $transactionRoot = Assert-ExportPathInsideProject -ExportPath (".agent-1c/branch-dumps/" + (Get-Date -Format "yyyyMMdd-HHmmss-fff") + "-" + [guid]::NewGuid().ToString("N"))
    $staged = Join-Path $transactionRoot "staged"
    $backup = Join-Path $transactionRoot "backup"
    $evidencePath = Join-Path $transactionRoot "evidence.json"
    $targetMoved = $false
    $stageInstalled = $false
    New-Item -ItemType Directory -Force -Path $transactionRoot | Out-Null
    try {
        $partial = $ObjectPaths.Count -gt 0
        $dumpPath = $staged
        $normalizedObjects = @()
        $emittedFiles = @()
        if ($partial) {
            if (-not (Test-Path -LiteralPath (Join-Path $target "ConfigDumpInfo.xml") -PathType Leaf)) {
                throw "Partial dump requires an existing normalized source tree with ConfigDumpInfo.xml: $target. Run loadfrom1cbase to create it, then repeat getconfigfiles."
            }
            $normalizedObjects = @($ObjectPaths | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Sort-Object -Unique)
            if ($normalizedObjects.Count -eq 0) { throw "getconfigfiles requires at least one explicit metadata name." }
            $dumpPath = Join-Path $transactionRoot "selected"
        }
        New-Item -ItemType Directory -Force -Path $dumpPath -ErrorAction Stop | Out-Null
        $args = @("/DumpConfigToFiles", $dumpPath, "-Format", "Hierarchical")
        if ($extensionName) { $args += @("-Extension", $extensionName) }
        if ($partial) {
            $listPath = Join-Path $transactionRoot "selected-objects.txt"
            Write-Utf8Text -Path $listPath -Value (($normalizedObjects -join [Environment]::NewLine) + [Environment]::NewLine)
            $args += @("-listFile", $listPath)
        }
        Invoke-Designer -InfoBasePath $State.devBranchInfoBasePath -InfoBaseKind $State.infoBaseKind -DesignerArgs $args | Out-Null
        if ($partial) {
            # The native dump has released its writers. The prior synchronization
            # cursor stays in the source tree and does not count as selected output.
            $dumpCursor = Join-Path $dumpPath "ConfigDumpInfo.xml"
            $files = @(Get-ChildItem -LiteralPath $dumpPath -Recurse -File -Force -ErrorAction Stop |
                Where-Object { $_.FullName -ine $dumpCursor })
            if ($files.Count -eq 0) { throw "Branch dump produced no selected object files. Check the metadata names and repeat getconfigfiles." }
            Copy-Item -LiteralPath $target -Destination $staged -Recurse -Force -ErrorAction Stop
            $emittedFiles = @(foreach ($file in $files) {
                $relative = $file.FullName.Substring($dumpPath.Length + 1).Replace('\', '/')
                $destination = Join-Path $staged $relative
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
                [IO.File]::Copy($file.FullName, $destination, $true)
                [ordered]@{
                    path = $relative
                    sha256 = (Get-FileHash -LiteralPath $destination -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
                }
            })
        }
        if (-not (Test-Path -LiteralPath (Join-Path $staged "ConfigDumpInfo.xml") -PathType Leaf)) { throw "Branch dump did not produce ConfigDumpInfo.xml." }
        if (@(Get-ChildItem -LiteralPath $staged -Force).Count -eq 0) { throw "Branch dump produced no files." }
        if (Test-Path -LiteralPath $target) {
            Move-Item -LiteralPath $target -Destination $backup
            $targetMoved = $true
        }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
        Move-Item -LiteralPath $staged -Destination $target
        $stageInstalled = $true
        $fingerprint = Get-ConfigSourceFingerprint -ExportPath $relativeTarget
        $now = (Get-Date).ToString("o")
        $updates = @{
            sourceFingerprint = $fingerprint.fingerprint
            lastTransactionalDumpAt = $now
            lastTransactionalDumpPath = $relativeTarget
            lastTransactionalDumpKind = $(if ($partial) { "partial" } else { "full" })
            lastTransactionalDumpEvidencePath = $evidencePath
            lastLogPath = $script:LastLogPath
        }
        Add-VerificationStaleIfNeeded -State $State -Updates $updates -Reason "Branch infobase was dumped to source files." -Force
        Update-DevBranchState -State $State -Updates $updates
        $evidence = [ordered]@{
            schemaVersion = 1
            status = "passed"
            operation = $updates.lastTransactionalDumpKind
            recordedAt = $now
            branch = [string]$State.devBranch
            infobase = [string]$State.devBranchInfoBasePath
            target = $relativeTarget
            selectedObjects = $normalizedObjects
            fingerprint = $fingerprint.fingerprint
            logPath = $script:LastLogPath
        }
        if ($partial) { $evidence.emittedFiles = $emittedFiles }
        Write-Utf8Text -Path $evidencePath -Value (($evidence | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
        # The previous source tree is in Git; its copy only served the rollback above.
        if ($targetMoved) {
            try { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop }
            catch { Write-Warning "Transactional dump backup left for retention: $backup ($($_.Exception.Message))" }
        }
        Sync-DevBranchContextToDotEnv -State (Read-DevBranchState -Name $DevBranchName) -AllowIncompleteExtension
        Write-Host "Transactional branch dump completed: $relativeTarget"
        Write-Host "Rollback evidence: $evidencePath"
    } catch {
        $failure = $_.Exception.Message
        if ($stageInstalled -and (Test-Path -LiteralPath $target)) { Remove-Item -LiteralPath $target -Recurse -Force }
        if ($targetMoved -and (Test-Path -LiteralPath $backup)) { Move-Item -LiteralPath $backup -Destination $target }
        Write-Utf8Text -Path $evidencePath -Value (([ordered]@{ schemaVersion = 1; status = "failed-rolled-back"; recordedAt = (Get-Date).ToString("o"); error = $failure } | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
        throw "Transactional branch dump failed and source files were restored: $failure. Evidence: $evidencePath"
    }
}

function Invoke-ItlUpdate1cBaseBridge {
    Get-ItlLegacyBridgeState -Operation "update1cbase" | Out-Null
    Update-DevBranchBase
}

function Invoke-ItlLoadFrom1cBaseBridge {
    $state = Get-ItlLegacyBridgeState -Operation "loadfrom1cbase"
    Invoke-ItlTransactionalBranchDump -State $state
}

function Invoke-ItlGetConfigFilesBridge {
    $state = Get-ItlLegacyBridgeState -Operation "getconfigfiles"
    $objects = @($ConfigObjectPaths | ForEach-Object { ([string]$_).Split(',') } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($objects.Count -eq 0) { throw "getconfigfiles requires -ConfigObjectPaths with full metadata names, for example CommonModule.MyModule." }
    Invoke-ItlTransactionalBranchDump -State $state -ObjectPaths $objects
}

function Invoke-ItlDeployAndTestBridge {
    Get-ItlLegacyBridgeState -Operation "deploy-and-test" | Out-Null
    $script:VerificationTrigger = "command"
    Check-DevBranch
}
