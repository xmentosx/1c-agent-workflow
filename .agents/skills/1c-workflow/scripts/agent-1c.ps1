[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateSet("help", "doctor", "validate", "validate-test-classification", "check-tools", "list-platforms", "detect-web-publication", "detect-apache", "configure-web-publication", "publish-dev-branch", "install-vanessa-automation", "install-yaxunit", "repair-dev-branch-tooling", "install-agent-browser", "install-windows-mcp", "provision-openspec-cli", "openspec-context", "openspec-new-change", "openspec-archive-change", "install-ui-tools", "ui-tools-status", "window-helper-status", "window-helper-stop", "window-helper-restart", "window-show", "window-hide", "begin-verification-repair", "extend-verification-repair", "begin-one-off-proof", "complete-one-off-proof", "begin-verification-change", "complete-verification-change", "attest-verification-suites", "acknowledge-event-log-errors", "vibecoding1c-mcp-setup", "vibecoding1c-mcp-update", "vibecoding1c-mcp-status", "vibecoding1c-mcp-start", "vibecoding1c-mcp-stop", "vibecoding1c-mcp-select", "vibecoding1c-mcp-refresh-registry", "vibecoding1c-mcp-rotate-keys", "vibecoding1c-mcp-ensure-model", "vibecoding1c-mcp-write-client-config", "sync-client-mcp", "context-benchmark", "update-workflow", "update-workflow-branch", "update-ai-rules", "itl-litemode", "itl-repository-mode", "itl-switch-client", "update1cbase", "loadfrom1cbase", "getconfigfiles", "deploy-and-test", "cleanup-interrupted-vanessa-run", "stop-dev-branch-test-clients", "start-vanessa-profile", "status-vanessa-profile", "stop-vanessa-profile", "init-project", "list-components", "component-page", "project-panel", "open-infobase", "component-delivery-plan", "component-delivery-prepare", "component-delivery-report", "component-pin", "component-set", "component-restore", "component-provider-transition", "component-build", "component-package", "component-embed", "component-edt-export", "init-external-file", "component-publish", "component-status", "component-inputs", "component-update", "check-components", "export-component-result", "sync-master", "get-dev-workspace-plan", "get-dev-workspace-close-plan", "set-dev-workspace-deregistration", "adopt-dev-worktree", "initialize-dev-branch-runtime", "new-dev-branch", "new-extension-dev-branch", "fork-dev-branch", "sync-dev-branches", "configure-dev-branch-unsafe-action-protection", "init-dev-branch-extension", "set-dev-branch-extension", "dump-dev-branch-extension", "activate-dev-branch-context", "update-dev-branch-base", "check-dev-branch", "verify-dev-branch", "status", "clean-artifacts", "delete-dev-branch", "configure-auxiliary-contour", "status-auxiliary-contours", "update-auxiliary-contour", "dump-auxiliary-contour", "check-auxiliary-contour", "export-auxiliary-contour-result", "reset-auxiliary-contour", "remove-auxiliary-contour", "refresh-dev-branch", "refresh-dev-branch-lite", "refresh-all-dev-branches", "reset-dev-branch", "lock-config-repository-objects", "export-dev-branch-result", "get-review-scope", "close-dev-branch", "switch-master", "switch-dev-branch", "list-dev-branches", "release-e2e-snapshot", "release-e2e-restore", "release-e2e-prepare-ondemand", "release-e2e-config-roundtrip", "release-e2e-config-repository-lock-roundtrip", "release-e2e-extension-smoke", "repository-transfer", "task-completion")]
    [string]$Action = "help",

    [string]$ProjectRoot = (Get-Location).Path,
    [ValidateSet('', 'status', 'resume', 'restore', 'cancel', 'restore-compatible', 'list', 'preview', 'select', 'create', 'sync', 'context', 'reference-list', 'reference-enable', 'reference-disable')]
    [string]$CatalogAction = '',
    [ValidateSet('', 'auto', 'enable', 'disable', 'status', 'checkpoint')]
    [string]$MemoryAction = '',
    [ValidateSet('', 'status', 'checks', 'prepare', 'approve', 'reject', 'apply', 'smoke', 'commit', 'update-master', 'complete', 'cancel', 'release')]
    [string]$RepositoryTransferStep = '',
    [switch]$RepositoryTransferStalled,
    [switch]$RepositoryTransferAsIs,
    [ValidateSet('', 'review', 'auto')]
    [string]$RepositoryTransferMode = '',
    [ValidateSet('', 'human', 'agent')]
    [string]$RepositoryTransferDecidedBy = '',
    [ValidateSet('', 'passed', 'failed', 'unavailable', 'connected')]
    [string]$RepositoryTransferSmoke = '',
    [ValidateSet('', 'done', 'partial', 'skipped', 'failed')]
    [string]$RepositoryTransferMantis = '',
    [string]$RepositoryTransferComment = '',
    [ValidateSet('', 'status', 'employee', 'objects', 'link', 'create', 'postpone', 'start', 'record', 'help-draft', 'help-document', 'comments', 'reply', 'documents', 'publish', 'resolve', 'reopen')]
    [string]$TaskCompletionStep = '',
    [string]$TaskEmployee = '',
    [string]$TaskIssue = '',
    [string]$TaskTitle = '',
    [string]$TaskText = '',
    [string]$TaskFile = '',
    [string]$TaskMantisSkipped = '',
    [int]$TaskMantisProject = 0,
    [string]$TaskItem = '',
    [ValidateSet('', 'done', 'not-applicable', 'skipped', 'pending')]
    [string]$TaskResult = '',
    [ValidateSet('', 'ask', 'auto')]
    [string]$ApprovalDelivery = '',
    [ValidateSet('', 'ask', 'auto')]
    [string]$ApprovalKb = '',
    [ValidateSet('', 'ask', 'auto')]
    [string]$ApprovalMantis = '',
    [string]$MemorySettingsPath = '',
    [string]$MemoryPolicyPath = '',
    [string]$MemoryCheckpointPath = '',
    [string]$CatalogProjectId='',
    [string]$CatalogProfileId='',
    [string]$CatalogRecordPath='',
    [ValidateSet('', 'keep-local', 'registry', 'defer')]
    [string]$CatalogDecision = '',
    [ValidateSet("", "status", "restore", "reconcile", "abandon", "legacy-status", "legacy-copy")]
    [string]$WorkflowUpdateRecovery = "",
    [string]$WorkflowUpdateLegacySourceRoot = "",
    [string]$WorkflowUpdateSnapshotId = "",
    [string]$WorkflowUpdateReconciliationFile = "",
    [string]$WorkflowUpdateBranchRootsFile = "",
    [string]$OpenSpecChangeId = "",
    [switch]$OpenSpecArchiveSkipSpecs,
    [string]$ConfigPath,
    [string]$DevBranchName,
    [string]$ComponentId = "",
    [string]$ComponentPath = "",
    [string]$ComponentRepository = "",
    [string]$ComponentInfoBasePath = "",
    [string]$ComponentMcpServerId = "",
    [string]$ComponentRemote = "",
    [string]$ComponentRemoteBranch = "",
    [string]$ComponentMergeRequestTarget = "",
    [switch]$ConfirmComponentPush,
    [string]$ExpectedInputIdentity = '',
    # Set by the component orchestrator for the helper that serves one route.
    [switch]$ComponentRouteOnly,
    [ValidateSet("", "processor", "report")]
    [string]$ExternalFileKind = "",
    [string]$ExternalFileName = "",
    [string]$ExternalFilePath = "",
    [string[]]$ComponentAppliesTo = @(),
    [ValidateSet("", "git", "onec-storage", "local")]
    [string]$ComponentSourceProvider = "",
    [switch]$DisableProjectTestsSafeMode,
    [switch]$CleanupDryRun,
    [switch]$AllWindowHelperGroups,
    # window-show/window-hide target; -VanessaTestPort selects the TestClient by port instead.
    [int]$WindowProcessId = 0,
    # One run or session in this window mode; the project ONEC_WINDOW_MODE stays unchanged.
    [ValidateSet('', 'hidden', 'visible')]
    [string]$WindowMode = '',
    [ValidateSet('on', 'off')]
    [string]$DropdownPrompt,
    [switch]$CleanupDiagnosticsOnly,
    [string]$DiagnosticCompletionPath = "",
    [switch]$ConfirmBranchDeletion,
    [string]$PeerDevBranchName,
    [string]$BranchSyncRequestPath,
    [string]$DevBranch,
    [string]$DevBranchInfoBasePath,
    [string]$DevBranchWorktreePath,
    [string]$AuxiliaryContourName,
    [string]$AuxiliaryDisplayName = "",
    [ValidateSet("", "managed-file", "attached-readonly", "attached-disposable")]
    [string]$AuxiliaryBaseMode = "",
    [ValidateSet("", "load-only", "read-write", "extensions-only")]
    [string]$AuxiliarySourceMode = "",
    [string]$AuxiliaryConfigurationPath = "",
    [ValidateSet("", "file", "server")]
    [string]$AuxiliaryInfoBaseKind = "",
    [string]$AuxiliaryInfoBasePath = "",
    [string]$AuxiliaryInfoBaseUser = "",
    [ValidateSet("keep", "empty", "clipboard")]
    [string]$AuxiliaryPasswordMode = "keep",
    [switch]$AuxiliaryIncludePrimaryTests,
    [string]$AuxiliaryTestsPath = "",
    [string[]]$AuxiliaryExtension = @(),
    [switch]$AuxiliaryMcpRoctup,
    [switch]$AuxiliaryMcpVanessaUi,
    [ValidateSet("", "primary", "contour", "all")]
    [string]$AuxiliaryTestSet = "",
    [ValidateSet("configuration", "extension")]
    [string]$DevBranchKind = "configuration",
    [ValidateSet("", "opencode")]
    [string]$WorkspaceProvider = "",
    [string]$ClientWorkspaceId = "",
    [string]$MainWorktreePath = "",
    [string]$WorkspaceBaseCommit = "",
    [string]$RuntimeRoot = "",
    [ValidateSet("", "pending", "failed", "complete")]
    [string]$DeregistrationStatus = "",
    [string]$DeregistrationError = "",
    [string]$InfoBaseUser = "",
    [string]$ExtensionName,
    [ValidateSet("", "Empty", "Cfe")]
    [string]$ExtensionInitMode = "",
    [string]$ExtensionSourcePath = "",
    [string]$ReleaseAiRulesSource = "",
    [string]$ReleaseSnapshotPath = "",
    [string]$VanessaFeaturePath,
    [string]$VanessaProfileOwnerId,
    [string]$VanessaFilterTags,
    [string]$YAxUnitModule,
    [int]$VanessaTestPort = 0,
    [int]$VanessaMcpPort = 0,
    [int]$RoctupMcpPort = 0,
    [string]$McpDistributionPath = "",
    [ValidateSet("", "global", "project", "branch", "current", "all")]
    [string]$McpScope = "",
    [string]$McpServerId = "",
    [ValidateSet("", "remote", "local")]
    [string]$McpProvider = "",
    [string]$McpConfigId = "",
    [string]$McpHostId = "",
    [ValidateSet("", "project", "branch")]
    [string]$McpLocalScope = "",
    [ValidateSet("configured", "wizard", "json", "resume", "standalone")]
    [string]$InitMode = "configured",
    [string]$InitAnswersPath,
    [string]$ProjectComponentsPath = "",
    [switch]$ComponentPreview,
    [switch]$ReplaceEmbeddedTemplate,
    [switch]$ReplaceDesignerChanges,
    [switch]$AllowOutdatedEdt,
    [string]$ResumeRunStatusPath = "",
    [string]$RecoveryReason = "",
    [int]$LauncherPid = 0,
    [ValidateSet("", "workflow", "fresh", "locked")]
    [string]$DependencyMode = "",
    [string]$DependencySelectionFile = "",
    [switch]$DependencyHotfixOnly,
    [string]$BootstrapWorkflowRepo = "",
    [string]$BootstrapWorkflowRef = "",
    [string]$BootstrapWorkflowCommit = "",
    [ValidateSet("", "path")]
    [string]$BootstrapWorkflowSource = "",
    [string]$AgentTarget = "",
    [string]$AiRulesPacks = "",
    [ValidateSet("", "opus5", "sonnet5", "fable5", "gpt56", "gpt6", "off")]
    [string]$AgentModel = "",
    [string]$Client = "",
    [string]$Mode = "status",
    [ValidateSet("", "review", "self")]
    [string]$ReviewPurpose = "",
    [ValidateSet("", "branch", "uncommitted", "since")]
    [string]$ReviewRange = "",
    [string]$ReviewSince = "",
    [ValidateSet("run", "analyze", "compare")]
    [string]$BenchmarkMode = "analyze",
    [string]$BenchmarkModel = "",
    [string]$BenchmarkVariant = "",
    [string]$BenchmarkLabel = "",
    [string]$BenchmarkSessionId = "",
    [string]$BenchmarkBaseline = "",
    [string]$BenchmarkCandidate = "",
    [ValidateSet("", "implicit", "command", "repair", "explicit")]
    [string]$VerificationTrigger = "",
    [ValidateSet("", "yaxunit", "vanessa", "event-log", "all")]
    [string]$ExplicitVerificationComponent = "",
    [string]$RepairSessionId = "",
    [string]$VerificationRepairBasisPath = "",
    [string]$VerificationObligationId = "",
    [string]$VerificationEvidencePath = "",
    [string[]]$EventLogSignatures = @(),
    [ValidateLength(0, 1024)][string]$EventLogAcknowledgeReason = "",
    [ValidateSet("", "canonical-repair", "scenario-loop")]
    [string]$VerificationRepairKind = "",
    [int]$VerificationRepairMaxAttempts = 0,
    [ValidateLength(0, 1024)][string]$VerificationRepairGrantSource = "",
    [string[]]$ConfigObjectPaths = @(),
    [switch]$PublishToWeb,
    [switch]$Force,
    [switch]$SkipAiRules,
    [switch]$InstallVanessaIfMissing,
    [switch]$AllowUnverifiedResult,
    [switch]$Fast,
    [ValidateSet('development', 'production')]
    [string]$ResultPurpose = 'development',
    [switch]$AllowUnverifiedClose,
    [switch]$PreserveReleaseSnapshotApplicationProof,
    [switch]$UseCurrentWorktree,
    [switch]$OfferOpenAgent,
    [switch]$ConfirmTokenSpend,
    [ValidateSet("Auto", "Partial", "Full")]
    [string]$ConfigLoadMode = "Auto",
    [string]$RunStatusPath,
    [string]$RunLogPath,
    [switch]$PauseOnFailure,
    [ValidateSet("", "pre-copy", "post-copy", "post-merge", "main-helper", "reset-auxiliary-retirement")]
    [string]$LifecyclePhase = "",
    [string]$OperationId = "",
    [int]$OperationOwnerPid = 0,
    [switch]$OperationContinuation,
    [ValidateSet("", "execution-plan", "ensure", "ensure-test-client", "mark-running", "recover", "complete-test-client-close", "stop", "stop-all")][string]$InternalOnDemandOperation = "",
    [ValidateSet("", "roctup", "vanessa-ui")][string]$InternalOnDemandFamily = "",
    [string]$InternalOnDemandInstanceId = "",
    [string]$InternalOnDemandCatalogSha256 = "",
    [string]$InternalOnDemandAuxiliaryContour = "",
    [string]$InternalOnDemandReplacementInstanceId = "",
    [int]$InternalOnDemandExpectedPid = 0,
    [int]$InternalOnDemandExpectedPort = 0,
    [string]$InterruptedVanessaInfoBasePath = "",
    [string]$InterruptedVanessaTestClientInfoBasePath = "",
    [string]$InterruptedVanessaRunParamsPath = "",
    [string]$InterruptedVanessaTestPorts = "",
    [string]$ExpectedMasterCommit = "",
    # Refresh onto the approved result of the last branch waiting for its transfer.
    [switch]$RefreshFromTransferQueue,
    [ValidateRange(1, 2)][int]$MaxParallelBranches = 2,
    [ValidateRange(1, 4)][int]$MaxParallelWorkflowBranches = 3,
    [string]$WorkflowBranchRequestPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
if ($Fast -and ($Action -ne 'check-dev-branch' -or $ResultPurpose -ne 'development' -or
    $VerificationTrigger -notin @('','command') -or $ConfigLoadMode -ne 'Auto' -or $InternalOnDemandOperation)) {
    throw 'ITL_FAST_SCOPE_INVALID: use -Fast only with check-dev-branch in ordinary development. Repeat the requested action without -Fast.'
}
if ($ResultPurpose -eq 'production' -and $Action -notin @('export-dev-branch-result', 'close-dev-branch', 'export-auxiliary-contour-result', 'check-dev-branch', 'verify-dev-branch', 'check-components', 'export-component-result')) {
    throw 'RESULT_PURPOSE_ACTION_INVALID: production preparation requires an explicit result export, close or branch check; it never authorizes production deployment.'
}
if ($DependencySelectionFile -and -not [IO.Path]::IsPathRooted($DependencySelectionFile)) {
    $DependencySelectionFile = [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $DependencySelectionFile))
}
$fileHashCommand = Get-Command Get-FileHash -ErrorAction SilentlyContinue
if ($null -eq $fileHashCommand) {
    # Windows PowerShell can inherit a PowerShell Core module root ahead of its
    # own built-in modules. Import the matching Utility module by absolute path
    # so direct helper launches keep their hash boundary without depending on
    # the caller's PSModulePath ordering.
    $utilityModulePath = Join-Path $PSHOME "Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1"
    Import-Module -Name $utilityModulePath -ErrorAction Stop
}
$script:ConsoleOutputEncoding = New-Object System.Text.UTF8Encoding $false
[Console]::InputEncoding = $script:ConsoleOutputEncoding
[Console]::OutputEncoding = $script:ConsoleOutputEncoding
$OutputEncoding = $script:ConsoleOutputEncoding

function Normalize-Agent1cFullPathText {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) {
        return $Path
    }

    $root = [System.IO.Path]::GetPathRoot($Path)
    $trimmed = $Path.TrimEnd("\", "/")
    if ([string]::IsNullOrEmpty($trimmed)) {
        return $Path
    }

    if ($root -and $trimmed -eq $root.TrimEnd("\", "/")) {
        return $root
    }
    return $trimmed
}

function Resolve-Agent1cFullPath {
    param([AllowNull()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ""
    }

    $full = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
    if (Test-Path -LiteralPath $full -ErrorAction SilentlyContinue) {
        try {
            return (Normalize-Agent1cFullPathText -Path (Get-Item -LiteralPath $full -ErrorAction Stop).FullName)
        } catch {
        }
    }

    $segments = [System.Collections.Generic.List[string]]::new()
    $current = $full
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if (Test-Path -LiteralPath $current -ErrorAction SilentlyContinue) {
            try {
                $resolved = (Get-Item -LiteralPath $current -ErrorAction Stop).FullName
                for ($i = $segments.Count - 1; $i -ge 0; $i--) {
                    $resolved = Join-Path $resolved $segments[$i]
                }
                return (Normalize-Agent1cFullPathText -Path $resolved)
            } catch {
            }
        }

        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }

        $leaf = Split-Path -Leaf $current
        if (-not [string]::IsNullOrEmpty($leaf)) {
            $segments.Add($leaf) | Out-Null
        }
        $current = $parent
    }

    return (Normalize-Agent1cFullPathText -Path $full)
}

if (-not $ConfigPath) {
    $ConfigPath = Join-Path (Resolve-Agent1cFullPath -Path $ProjectRoot) ".agent-1c\project.json"
}

function Add-Agent1cReexecArgument {
    param(
        [System.Collections.Generic.List[string]]$Arguments,
        [string]$Name,
        [AllowNull()][object]$Value
    )

    if ($null -eq $Value) {
        return
    }
    if ($Value -is [System.Management.Automation.SwitchParameter]) {
        if ($Value.IsPresent) {
            $Arguments.Add("-$Name") | Out-Null
        }
        return
    }

    $text = [string]$Value
    if ($text -eq "") {
        return
    }

    $Arguments.Add("-$Name") | Out-Null
    $Arguments.Add($text) | Out-Null
}

function Get-Agent1cReexecArguments {
    $arguments = [System.Collections.Generic.List[string]]::new()
    Add-Agent1cReexecArgument -Arguments $arguments -Name "Action" -Value $Action
    Add-Agent1cReexecArgument -Arguments $arguments -Name 'CatalogProjectId' -Value $CatalogProjectId
    Add-Agent1cReexecArgument -Arguments $arguments -Name 'CatalogProfileId' -Value $CatalogProfileId
    Add-Agent1cReexecArgument -Arguments $arguments -Name 'CatalogDecision' -Value $CatalogDecision
    Add-Agent1cReexecArgument -Arguments $arguments -Name "CleanupDryRun" -Value $CleanupDryRun
    Add-Agent1cReexecArgument -Arguments $arguments -Name "CleanupDiagnosticsOnly" -Value $CleanupDiagnosticsOnly
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DiagnosticCompletionPath" -Value $DiagnosticCompletionPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ProjectRoot" -Value (Resolve-Agent1cFullPath -Path $ProjectRoot)
    if ($WorkflowUpdateRecovery -eq 'legacy-copy') {
        # Keep source recovery's startup disposition in the fresh post-copy
        # process; its receipt, rather than the review input, owns continuation.
        Add-Agent1cReexecArgument -Arguments $arguments -Name 'WorkflowUpdateRecovery' -Value $WorkflowUpdateRecovery
    }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "OpenSpecChangeId" -Value $OpenSpecChangeId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "OpenSpecArchiveSkipSpecs" -Value $OpenSpecArchiveSkipSpecs
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ConfigPath" -Value (Resolve-Agent1cFullPath -Path $ConfigPath)
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DevBranchName" -Value $DevBranchName
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DisableProjectTestsSafeMode" -Value $DisableProjectTestsSafeMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "PeerDevBranchName" -Value $PeerDevBranchName
    Add-Agent1cReexecArgument -Arguments $arguments -Name "BranchSyncRequestPath" -Value $BranchSyncRequestPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DevBranch" -Value $DevBranch
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DevBranchInfoBasePath" -Value $DevBranchInfoBasePath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DevBranchWorktreePath" -Value $DevBranchWorktreePath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryContourName" -Value $AuxiliaryContourName
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryDisplayName" -Value $AuxiliaryDisplayName
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryBaseMode" -Value $AuxiliaryBaseMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliarySourceMode" -Value $AuxiliarySourceMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryConfigurationPath" -Value $AuxiliaryConfigurationPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryInfoBaseKind" -Value $AuxiliaryInfoBaseKind
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryInfoBasePath" -Value $AuxiliaryInfoBasePath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryInfoBaseUser" -Value $AuxiliaryInfoBaseUser
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryPasswordMode" -Value $(if ($AuxiliaryPasswordMode -ne "keep") { $AuxiliaryPasswordMode } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryIncludePrimaryTests" -Value $AuxiliaryIncludePrimaryTests
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryTestsPath" -Value $AuxiliaryTestsPath
    if ($AuxiliaryExtension.Count -gt 0) {
        $arguments.Add("-AuxiliaryExtension") | Out-Null
        foreach ($extension in $AuxiliaryExtension) { $arguments.Add([string]$extension) | Out-Null }
    }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryMcpRoctup" -Value $AuxiliaryMcpRoctup
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryMcpVanessaUi" -Value $AuxiliaryMcpVanessaUi
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AuxiliaryTestSet" -Value $AuxiliaryTestSet
    Add-Agent1cReexecArgument -Arguments $arguments -Name "InfoBaseUser" -Value $InfoBaseUser
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ExtensionName" -Value $ExtensionName
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ExtensionInitMode" -Value $ExtensionInitMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ExtensionSourcePath" -Value $ExtensionSourcePath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VanessaFeaturePath" -Value $VanessaFeaturePath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VanessaProfileOwnerId" -Value $VanessaProfileOwnerId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VanessaFilterTags" -Value $VanessaFilterTags
    Add-Agent1cReexecArgument -Arguments $arguments -Name "YAxUnitModule" -Value $YAxUnitModule
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DropdownPrompt" -Value $DropdownPrompt
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VanessaTestPort" -Value $(if ($VanessaTestPort -ne 0) { $VanessaTestPort } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VanessaMcpPort" -Value $(if ($VanessaMcpPort -ne 0) { $VanessaMcpPort } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RoctupMcpPort" -Value $(if ($RoctupMcpPort -ne 0) { $RoctupMcpPort } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpDistributionPath" -Value $McpDistributionPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpScope" -Value $McpScope
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpServerId" -Value $McpServerId
    if ($CatalogAction -like 'reference-*') { Add-Agent1cReexecArgument -Arguments $arguments -Name "CatalogAction" -Value $CatalogAction }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpProvider" -Value $McpProvider
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpConfigId" -Value $McpConfigId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpHostId" -Value $McpHostId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "McpLocalScope" -Value $McpLocalScope
    Add-Agent1cReexecArgument -Arguments $arguments -Name "InitMode" -Value $InitMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "InitAnswersPath" -Value $InitAnswersPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ProjectComponentsPath" -Value $ProjectComponentsPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ComponentPreview" -Value $ComponentPreview
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ReplaceEmbeddedTemplate" -Value $ReplaceEmbeddedTemplate
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ReplaceDesignerChanges" -Value $ReplaceDesignerChanges
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AllowOutdatedEdt" -Value $AllowOutdatedEdt
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ResumeRunStatusPath" -Value $ResumeRunStatusPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RecoveryReason" -Value $RecoveryReason
    Add-Agent1cReexecArgument -Arguments $arguments -Name "LauncherPid" -Value $(if ($LauncherPid -gt 0) { $LauncherPid } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DependencyMode" -Value $DependencyMode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "DependencySelectionFile" -Value $DependencySelectionFile
    if ($DependencyHotfixOnly) { $arguments.Add('-DependencyHotfixOnly') }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AgentTarget" -Value $AgentTarget
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AiRulesPacks" -Value $AiRulesPacks
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AgentModel" -Value $AgentModel
    Add-Agent1cReexecArgument -Arguments $arguments -Name "Client" -Value $Client
    Add-Agent1cReexecArgument -Arguments $arguments -Name "Mode" -Value $Mode
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ReviewPurpose" -Value $ReviewPurpose
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ReviewRange" -Value $ReviewRange
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ReviewSince" -Value $ReviewSince
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationTrigger" -Value $VerificationTrigger
    if ($ResultPurpose -eq 'production') { Add-Agent1cReexecArgument -Arguments $arguments -Name 'ResultPurpose' -Value $ResultPurpose }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ExplicitVerificationComponent" -Value $ExplicitVerificationComponent
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RepairSessionId" -Value $RepairSessionId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationRepairBasisPath" -Value $VerificationRepairBasisPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationObligationId" -Value $VerificationObligationId
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationEvidencePath" -Value $VerificationEvidencePath
    if ($EventLogSignatures.Count -gt 0) { Add-Agent1cReexecArgument -Arguments $arguments -Name "EventLogSignatures" -Value ($EventLogSignatures -join ",") }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "EventLogAcknowledgeReason" -Value $EventLogAcknowledgeReason
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationRepairKind" -Value $VerificationRepairKind
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationRepairMaxAttempts" -Value $(if ($VerificationRepairMaxAttempts -ne 0) { $VerificationRepairMaxAttempts } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "VerificationRepairGrantSource" -Value $VerificationRepairGrantSource
    if ($ConfigObjectPaths.Count -gt 0) { Add-Agent1cReexecArgument -Arguments $arguments -Name "ConfigObjectPaths" -Value ($ConfigObjectPaths -join ",") }
    Add-Agent1cReexecArgument -Arguments $arguments -Name "PublishToWeb" -Value $PublishToWeb
    Add-Agent1cReexecArgument -Arguments $arguments -Name "Force" -Value $Force
    Add-Agent1cReexecArgument -Arguments $arguments -Name "SkipAiRules" -Value $SkipAiRules
    Add-Agent1cReexecArgument -Arguments $arguments -Name "InstallVanessaIfMissing" -Value $InstallVanessaIfMissing
    Add-Agent1cReexecArgument -Arguments $arguments -Name "Fast" -Value $Fast
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AllowUnverifiedResult" -Value $AllowUnverifiedResult
    foreach ($name in @('RepositoryTransferStep', 'RepositoryTransferMode', 'RepositoryTransferAsIs', 'RepositoryTransferStalled', 'RepositoryTransferDecidedBy', 'RepositoryTransferSmoke', 'RepositoryTransferMantis', 'RepositoryTransferComment',
        'TaskCompletionStep', 'TaskEmployee', 'TaskIssue', 'TaskTitle', 'TaskText', 'TaskFile', 'TaskMantisSkipped', 'TaskItem', 'TaskResult', 'ApprovalDelivery', 'ApprovalKb', 'ApprovalMantis')) {
        Add-Agent1cReexecArgument -Arguments $arguments -Name $name -Value (Get-Variable -Name $name -ValueOnly)
    }
    Add-Agent1cReexecArgument -Arguments $arguments -Name 'TaskMantisProject' -Value $(if ($TaskMantisProject) { $TaskMantisProject } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "AllowUnverifiedClose" -Value $AllowUnverifiedClose
    Add-Agent1cReexecArgument -Arguments $arguments -Name "UseCurrentWorktree" -Value $UseCurrentWorktree
    Add-Agent1cReexecArgument -Arguments $arguments -Name "OfferOpenAgent" -Value $OfferOpenAgent
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ConfigLoadMode" -Value $(if ($ConfigLoadMode -ne "Auto") { $ConfigLoadMode } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RunStatusPath" -Value $RunStatusPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RunLogPath" -Value $RunLogPath
    Add-Agent1cReexecArgument -Arguments $arguments -Name "PauseOnFailure" -Value $PauseOnFailure
    Add-Agent1cReexecArgument -Arguments $arguments -Name "LifecyclePhase" -Value $LifecyclePhase
    Add-Agent1cReexecArgument -Arguments $arguments -Name "BootstrapWorkflowRepo" -Value $BootstrapWorkflowRepo
    Add-Agent1cReexecArgument -Arguments $arguments -Name "BootstrapWorkflowRef" -Value $BootstrapWorkflowRef
    Add-Agent1cReexecArgument -Arguments $arguments -Name "BootstrapWorkflowCommit" -Value $BootstrapWorkflowCommit
    Add-Agent1cReexecArgument -Arguments $arguments -Name "BootstrapWorkflowSource" -Value $BootstrapWorkflowSource
    Add-Agent1cReexecArgument -Arguments $arguments -Name "ExpectedMasterCommit" -Value $ExpectedMasterCommit
    Add-Agent1cReexecArgument -Arguments $arguments -Name "RefreshFromTransferQueue" -Value $RefreshFromTransferQueue
    Add-Agent1cReexecArgument -Arguments $arguments -Name "MaxParallelBranches" -Value $(if ($MaxParallelBranches -ne 2) { $MaxParallelBranches } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "MaxParallelWorkflowBranches" -Value $(if ($MaxParallelWorkflowBranches -ne 3) { $MaxParallelWorkflowBranches } else { $null })
    Add-Agent1cReexecArgument -Arguments $arguments -Name "WorkflowBranchRequestPath" -Value $WorkflowBranchRequestPath
    return [string[]]$arguments.ToArray()
}

$script:LastLogPath = $null
$script:LastProcessId = 0
$script:LastProcessTimedOut = $false
$script:LastProcessMemoryLimitExceeded = $false
$script:LastProcessPeakWorkingSetMb = 0
$script:LastProcessWorkingSetLimitMb = 0
$script:RunLiveness = ""
$script:RunNoProgressSeconds = 0
$script:RunStallTimeoutRemainingSeconds = 0
$script:RunTimeoutRemainingSeconds = 0
$script:RunOwnedProcessIds = @()
$script:RunProbePhase = ""
$script:RunProbeStartedAt = ""
$script:RunProbeAgeSeconds = 0
$script:RunProbeLastCompletedAt = ""
$script:RunCpuDeltaMilliseconds = 0
$script:RunWorkingSetMb = 0
$script:RunLogGrowthBytes = [int64]0
$script:RunStage = ""
$script:RunStageDetail = ""
$script:RunStartedAt = Get-Date
$script:ResolvedRunStatusPath = ""
$script:ResolvedRunLogPath = ""
$script:GitIndexLockPath = ""
$script:GitIndexLockPreExisted = $false
$script:LauncherPid = $LauncherPid
$script:ResumedFrom = $(if ($ResumeRunStatusPath) { Resolve-Agent1cFullPath -Path $ResumeRunStatusPath } else { "" })
$script:RecoveryReason = $RecoveryReason
$script:RunErrorCategory = ""
$script:RunRequiredAction = ""
$script:RunBlockerClassification = ""
$script:RunBlockerRequiresUserDecision = $false
$script:RunBlockerRetryOriginal = $false
$script:RunBlockerAction = $null
$script:RunBlockerOwner = $null
$script:RunRefreshMasterCommit = ""
$script:RunDevBranch = ""
$script:RunWorktreePath = ""
$script:RunExtensionInitializationStatus = ""
$script:RunUserReport = ""
$script:RunResultPath = ""
$script:RunResultManifestPath = ""
$script:RunSourceIntegrityReportPath = ""
$script:ProjectRoot = Resolve-Agent1cFullPath -Path $ProjectRoot
$script:ConfigPath = Resolve-Agent1cFullPath -Path $ConfigPath
$script:Config = $null
$script:ProjectTestsSafeModeRequested = [bool]$DisableProjectTestsSafeMode
$script:ToolsManifest = $null
$script:ToolsManifestLoaded = $false
$script:InitVibecoding1cMcpSetupRequested = $false
$script:InitCancelledByDeveloper = $false
$script:InitWizardProjectRootConfirmed = $false
$script:InitPageAnswers = $null
$script:ItlSkipEventLogForVerification = $false
$script:DependencyLockPath = Join-Path $script:ProjectRoot ".agent-1c\dependency-lock.json"
$script:Agent1cScriptPath = Resolve-Agent1cFullPath -Path $PSCommandPath
$script:Agent1cReexecArguments = Get-Agent1cReexecArguments
$script:LifecycleOperationHandles = @()
$script:LifecycleOperationRecord = $null
$script:LifecycleOperationStatePath = ""
$script:LifecycleOperationId = ""
$script:LifecycleOperationIsContinuation = [bool]$OperationContinuation
$script:LifecycleOperationOwnerPid = $OperationOwnerPid
$script:LifecycleOperationTerminalWrittenByContinuation = $false
$script:LifecycleWaitCancelled = $false
$script:ActiveVanessaRunEvidence = $null
$script:ActiveAuxiliaryVanessaContext = $null
$script:ActiveVerificationSelectionPlan = $null

$script:Agent1cScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:Agent1cLibRoot = Join-Path $script:Agent1cScriptRoot "lib"
$onDemandPlanOnly = $InternalOnDemandOperation -eq 'execution-plan' -and $Action -eq 'help' -and -not $MemoryAction -and -not $CatalogAction
$script:Agent1cModuleFiles = @(
    "agent-1c.immutable-download.ps1",
    "agent-1c.core.ps1",
    "agent-1c.dependencies.ps1",
    "agent-1c.package-content.ps1",
    "agent-1c.openspec-cli.ps1",
    "agent-1c.ports.ps1",
    "agent-1c.sessions.ps1",
    "agent-1c.vanessa.ps1",
    "agent-1c.window-helper.ps1",
    "agent-1c.tooling.ps1",
    "agent-1c.yaxunit.ps1",
    "agent-1c.verification-selection.ps1",
    "agent-1c.verification-change.ps1",
    "agent-1c.seed.ps1",
    "agent-1c.vibecoding1c-mcp.ps1",
    "agent-1c.data-mcp.ps1",
    "agent-1c.roctup-mcp.ps1",
    "agent-1c.platform-evidence.ps1",
    "agent-1c.platform-diagnostics.ps1",
    "agent-1c.platform-impact.ps1",
    "agent-1c.edt-validation.ps1",
    "agent-1c.lifecycle.ps1",
    "agent-1c.jsonc.ps1",
    "agent-1c.client-adapters.ps1",
    "agent-1c.client-opencode.ps1",
    "agent-1c.ui-tools.ps1",
    "agent-1c.context-diagnostics.ps1",
    "agent-1c.ondemand-mcp.ps1",
    "agent-1c.auxiliary.ps1",
    "agent-1c.auxiliary-retirement.ps1",
    "agent-1c.components.ps1",
    "agent-1c.component-lifecycle.ps1",
    "agent-1c.component-build.ps1",
    "agent-1c.component-embedding.ps1",
    "agent-1c.edt-sources.ps1",
    "agent-1c.external-files.ps1",
    "agent-1c.standalone.ps1",
    "agent-1c.component-source.ps1",
    "agent-1c.artifact-retention.ps1",
    "agent-1c.branch-deletion.ps1",
    "agent-1c.review-scope.ps1",
    "agent-1c.repository-transfer-target.ps1",
    "agent-1c.repository-transfer.ps1",
    "agent-1c.repository-transfer-queue.ps1",
    "agent-1c.repository-transfer-chain.ps1",
    "agent-1c.verification-modes.ps1",
    "agent-1c.workplace.ps1",
    "agent-1c.legacy-bridges.ps1",
    "agent-1c.ai-rules-migration.ps1"
)
# Plan through the same broker without loading unrelated helper modules.
$onDemandPlanModules = @(
    "agent-1c.immutable-download.ps1",
    "agent-1c.core.ps1",
    "agent-1c.sessions.ps1",
    "agent-1c.vanessa.ps1",
    "agent-1c.roctup-mcp.ps1",
    "agent-1c.lifecycle.ps1",
    "agent-1c.ondemand-mcp.ps1",
    "agent-1c.auxiliary.ps1",
    "agent-1c.workplace.ps1"
)
foreach ($moduleFile in $script:Agent1cModuleFiles) {
    if ($onDemandPlanOnly -and $moduleFile -notin $onDemandPlanModules) { continue }
    $modulePath = Join-Path $script:Agent1cLibRoot $moduleFile
    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
        throw "ITL helper module was not found: $modulePath"
    }
    . $modulePath
}
# Before any launch: an invalid -WindowMode stops the action before it starts.
Set-OneCRunWindowMode -Mode $WindowMode
if ($DropdownPrompt) { $env:ITL_RUN_DROPDOWN_PROMPT = $DropdownPrompt }

$script:InitDatabaseSettingsReady = $false
$script:ItlComponentOrchestration = $false
$script:CatalogRegistryOperationOwned=$false
$script:PreparedCatalogCandidate=$null
try {
    if ($AiRulesPacks -and $Action -notin @('update-workflow','update-workflow-branch')) {
        throw 'ITL_RULE_PACK_SCOPE: use update-workflow -AiRulesPacks with the desired project set.'
    }
    if($MemoryAction){
        if($InternalOnDemandOperation -or $CatalogAction -or $Action -notin @('vibecoding1c-mcp-select','vibecoding1c-mcp-status') -or ($Action -eq 'vibecoding1c-mcp-status' -and $MemoryAction -ne 'status')){throw 'MEMORY_ACTION_SCOPE: use existing MCP select for explicit mutation, status for local read-only diagnostics.'}
        . Import-ItlMemory
    }
    if($CatalogAction){
        if($InternalOnDemandOperation -or $Action -notin @('vibecoding1c-mcp-select','vibecoding1c-mcp-status') -or ($Action -eq 'vibecoding1c-mcp-status' -and $CatalogAction -notin @('status','list','preview','context','reference-list')) -or ($Action -eq 'vibecoding1c-mcp-select' -and $CatalogAction -eq 'reference-list')){throw 'CATALOG_ACTION_SCOPE: use vibecoding1c-mcp-select for mutation/recovery or vibecoding1c-mcp-status for read-only catalog commands.'}
        if($CatalogAction -like 'reference-*' -and $Client -and $Client -ne 'codex'){throw 'CATALOG_REFERENCE_CLIENT: use Client codex for project-local reference switches. For other clients use their project MCP switch.'}
        . Import-ItlProductProject
        if($CatalogAction -in @('list','preview','select','create','sync','context')){. Import-ItlProductProjectSetup}
        # Cooperative cancellation only signals the current operation. It never
        # acquires its writer authority or changes clients, binding or receipts.
        if($CatalogAction -eq 'cancel'){Invoke-ItlProductProjectRecovery cancel;return}
    }
    if ($Action -eq "init-project" -and $InitMode -eq "wizard") {
        # The page shows the project root and can cancel, so it asks nothing here.
        if (-not (Start-ItlSetupPage)) { Confirm-InitWizardProjectRoot }
    }
    if ($Action -eq "adopt-dev-worktree" -and $MainWorktreePath) {
        $sourceDotEnv = Join-Path ([System.IO.Path]::GetFullPath($MainWorktreePath)) ".dev.env"
        $targetDotEnv = Join-Path $script:ProjectRoot ".dev.env"
        if (-not (Test-Path -LiteralPath $targetDotEnv -PathType Leaf) -and (Test-Path -LiteralPath $sourceDotEnv -PathType Leaf)) {
            Copy-Item -LiteralPath $sourceDotEnv -Destination $targetDotEnv
        }
    }
    $lifecycleEnvPath = Join-Path $script:ProjectRoot ".dev.env"
    $lifecycleEnvBefore = if (Test-Path -LiteralPath $lifecycleEnvPath) { Read-Utf8Text -Path $lifecycleEnvPath } else { $null }
    Import-DotEnv -Path $lifecycleEnvPath
    Read-ProjectConfig
    if (-not $InternalOnDemandOperation) { Assert-ItlActionAvailableForProjectKind -Action $Action }
    $requestedLifecycleAction = $(if ($InternalOnDemandOperation) { "internal-ondemand-$InternalOnDemandOperation" } else { $Action })
    if ($requestedLifecycleAction -eq 'sync-dev-branches') {
        $script:BranchSourceSyncFrozenScope = Get-BranchSourceSyncScope -State (Read-DevBranchState -Name $DevBranchName)
    }
    if (-not $InternalOnDemandOperation) { $script:ItlComponentOrchestration = Test-ItlComponentOrchestration -RequestedAction $Action }
    # The orchestrator holds no lock: each component helper takes its own.
    if (-not $script:ItlComponentOrchestration) {
        Enter-Agent1cLifecycleOperation `
            -RequestedAction $requestedLifecycleAction `
            -RequestedOperationId $OperationId `
            -RequestedOwnerPid $OperationOwnerPid `
            -Continuation:$OperationContinuation
    }
    $lifecycleEnvAfter = if (Test-Path -LiteralPath $lifecycleEnvPath) { Read-Utf8Text -Path $lifecycleEnvPath } else { $null }
    if ($lifecycleEnvBefore -cne $lifecycleEnvAfter) {
        throw "LIFECYCLE_INPUT_CHANGED .dev.env changed during lock acquisition. Repeat the same helper to resolve the current target."
    }
    # All action preconditions run with the current configuration. Exact
    # database execution is admitted only at the native phase boundary.
    Read-ProjectConfig
    # The planning broker has no index writer and cannot own an index lock.
    if (-not $onDemandPlanOnly) { Initialize-GitIndexLockTracking }
    $catalogStartupDisposition = ''
    $initializeProductProjectForAction = {
        if(-not $InternalOnDemandOperation -and -not $CatalogAction -and -not $WorkflowUpdateRecovery -and
            ((Get-ConfigValue -Path productProject -Default $null) -or (Test-Path -LiteralPath (Join-Path $script:ProjectRoot '.agent-1c/mcp/product-context-operation.json')))){
            . Import-ItlProductProject
            $catalogStartupDisposition = Get-ItlProductProjectStartupDisposition $Action $CatalogAction $InternalOnDemandOperation $WorkflowUpdateRecovery $LifecyclePhase
            if ($catalogStartupDisposition -eq 'project-operation') {
                if(-not (Get-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue)){$script:ItlMcpRegistryOperation=@{attempted=$false;snapshot=$null;error=$null};$script:CatalogRegistryOperationOwned=$true}
                Initialize-ItlProductProjectContext -Decision $CatalogDecision -AllowPrompt:(Test-InteractiveInputAvailable) -IncludeClientSurfaces:($Action -eq 'sync-client-mcp') -StartupAction $Action
                Read-ProjectConfig
            }
        }
    }
    if ($Action -ne 'reset-dev-branch') { . $initializeProductProjectForAction }
    Set-RunStage -Stage "start" -Detail "Starting helper action '$requestedLifecycleAction'"

    $workflowNoticeStatus = $Action -eq 'status' -and $Mode -notin @('dependencies', 'json', 'versions')
    $workflowNoticeCheck = $Action -in @(
        'new-dev-branch', 'new-extension-dev-branch', 'fork-dev-branch', 'sync-dev-branches',
        'check-dev-branch', 'verify-dev-branch', 'refresh-dev-branch', 'refresh-dev-branch-lite',
        'refresh-all-dev-branches', 'sync-master', 'export-dev-branch-result', 'close-dev-branch',
        'lock-config-repository-objects', 'repository-transfer'
    )
    $workflowNotice = $null
    if (($workflowNoticeStatus -or $workflowNoticeCheck) -and -not ($InternalOnDemandOperation -or $MemoryAction -or $CatalogAction -or $LifecyclePhase -or $OperationContinuation)) {
        try {
            . (Join-Path $script:Agent1cLibRoot 'agent-1c.workflow-update-notice.ps1')
            $workflowNotice = Get-ItlWorkflowUpdateNoticeContext
            Invoke-ItlWorkflowUpdateNoticeCheck $workflowNotice
        } catch {
            Write-Verbose 'ITL workflow update notice context unavailable.'
        }
    }

    if ($InternalOnDemandOperation) {
        Invoke-ItlOnDemandBackendBroker `
            -Operation $InternalOnDemandOperation `
            -Family $InternalOnDemandFamily `
            -InstanceId $InternalOnDemandInstanceId `
            -CatalogSha256 $InternalOnDemandCatalogSha256 `
            -AuxiliaryContour $InternalOnDemandAuxiliaryContour `
            -ReplacementInstanceId $InternalOnDemandReplacementInstanceId `
            -ExpectedPid $InternalOnDemandExpectedPid `
            -ExpectedPort $InternalOnDemandExpectedPort
    } elseif($MemoryAction){
        $checkpoint=if($MemoryCheckpointPath){Read-ItlMemoryJson $MemoryCheckpointPath}else{$null}
        Invoke-ItlMemorySetup -Mode $MemoryAction -SettingsPath $MemorySettingsPath -PolicyPath $MemoryPolicyPath -Client $(if($Client){$Client}else{Get-ItlActiveClient}) -Checkpoint $checkpoint | ConvertTo-Json -Depth 20 -Compress
    } elseif ($CatalogAction -like 'reference-*') {
        Invoke-ItlCodexReferenceMcpSwitch -Mode $CatalogAction -Name $McpServerId
    } else { switch ($Action) {
        "help" { Show-Help }
        "doctor" { Show-ItlDoctor }
        "validate" { Validate-Project }
        "validate-test-classification" { Test-VerificationClassification }
        "check-tools" { Check-Tools -StopOnMissing }
        "list-platforms" { List-Platforms }
        "detect-web-publication" { Detect-WebPublication }
        "detect-apache" { Detect-WebPublication }
        "configure-web-publication" { Configure-WebPublication }
        "publish-dev-branch" { Publish-DevBranch }
        "install-vanessa-automation" { Install-VanessaAutomation }
        "install-yaxunit" { Install-YAxUnit | Out-Null }
        "provision-openspec-cli" { Provision-ItlOpenSpecCli | Out-Null }
        "openspec-context" { Show-ItlOpenSpecContext -ChangeId $OpenSpecChangeId }
        "openspec-new-change" { Invoke-ItlLocalOpenSpecNewChange -ChangeId $OpenSpecChangeId | ConvertTo-Json -Depth 5 -Compress }
        "openspec-archive-change" { Invoke-ItlLocalOpenSpecArchiveChange -ChangeId $OpenSpecChangeId -SkipSpecs:$OpenSpecArchiveSkipSpecs | ConvertTo-Json -Depth 7 -Compress }
        "repair-dev-branch-tooling" { Repair-DevBranchTooling }
        "begin-verification-repair" { Start-ItlVerificationRepairSession }
        "extend-verification-repair" { Extend-ItlVerificationRepairSession }
        "begin-verification-change" { Start-VerificationChange -EvidencePath $VerificationEvidencePath | ConvertTo-Json -Depth 16 -Compress }
        "complete-verification-change" { Complete-VerificationChange | ConvertTo-Json -Depth 8 -Compress }
        "attest-verification-suites" { Add-VerificationSuiteAttestation -EvidencePath $VerificationEvidencePath | ConvertTo-Json -Depth 6 -Compress }
        "begin-one-off-proof" { Start-VerificationOneOffProof -ObligationId $VerificationObligationId -Force:$Force | ConvertTo-Json -Depth 8 -Compress }
        "complete-one-off-proof" { Complete-VerificationOneOffProof -EvidencePath $VerificationEvidencePath | ConvertTo-Json -Depth 8 -Compress }
        "acknowledge-event-log-errors" { Add-DevBranchEventLogAcknowledgement -Signatures $EventLogSignatures -Reason $EventLogAcknowledgeReason | ConvertTo-Json -Depth 6 -Compress }
        "vibecoding1c-mcp-setup" { Setup-Vibecoding1cMcp }
        "vibecoding1c-mcp-update" { Update-Vibecoding1cMcp }
        "vibecoding1c-mcp-status" { if($CatalogAction -eq 'status'){Invoke-ItlProductProjectRecovery status}elseif($CatalogAction){Invoke-ItlProductProjectCommand $CatalogAction -ProjectId $CatalogProjectId -ProfileId $CatalogProfileId -RecordPath $CatalogRecordPath -Decision $CatalogDecision -AllowPrompt:(Test-InteractiveInputAvailable) -AsJson:($CatalogAction -eq 'context') -ComponentId $ComponentId -ComponentPath $ComponentPath}else{Show-Vibecoding1cMcpStatus} }
        "context-benchmark" { Invoke-KiloContextBenchmark }
        "vibecoding1c-mcp-start" { Start-Vibecoding1cMcp }
        "vibecoding1c-mcp-stop" { Stop-Vibecoding1cMcp }
        "vibecoding1c-mcp-select" {
            if ($CatalogAction -in @('status','resume','restore','cancel','restore-compatible')) {
                Invoke-ItlProductProjectRecovery $CatalogAction
            } elseif ($CatalogAction) {
                Invoke-ItlProductProjectCommand $CatalogAction -ProjectId $CatalogProjectId -ProfileId $CatalogProfileId -RecordPath $CatalogRecordPath -Decision $CatalogDecision -AllowPrompt:(Test-InteractiveInputAvailable) -AsJson:($CatalogAction -eq 'context') -ComponentId $ComponentId -ComponentPath $ComponentPath
            } elseif ($catalogStartupDisposition -eq 'mcp-selection') {
                Set-ItlProductProjectMcpSelection -Decision $CatalogDecision -AllowPrompt:(Test-InteractiveInputAvailable)
            } else {
                Set-Vibecoding1cMcpSelection
            }
        }
        "vibecoding1c-mcp-refresh-registry" { Refresh-Vibecoding1cMcpRegistry }
        "vibecoding1c-mcp-rotate-keys" { Rotate-Vibecoding1cMcpKeys }
        "vibecoding1c-mcp-ensure-model" { Ensure-Vibecoding1cMcpModel | Out-Null }
        "vibecoding1c-mcp-write-client-config" { Write-Vibecoding1cMcpClientConfig }
        "sync-client-mcp" { Sync-ItlClientMcpConfig -Client $Client }
        "update-workflow" { Update-WorkflowPackage }
        "update-workflow-branch" { Invoke-WorkflowDevelopmentBranchChild }
        "update-ai-rules" { Update-AiRules1c }
        "itl-litemode" { Set-ItlLiteMode -Mode $Mode }
        "itl-repository-mode" { Set-SourceRepositoryUpdateMode -Mode $Mode }
        "itl-switch-client" { Switch-ItlClient -Client $Client -Mode $Mode }
        "update1cbase" { Invoke-ItlUpdate1cBaseBridge }
        "loadfrom1cbase" { Invoke-ItlLoadFrom1cBaseBridge }
        "getconfigfiles" { Invoke-ItlGetConfigFilesBridge }
        "deploy-and-test" { Invoke-ItlDeployAndTestBridge }
        "status" {
            if ($Mode -eq 'dependencies') { Show-WorkflowDependencySelection | ConvertTo-Json -Depth 100 }
            elseif ($Mode -in @('json', 'versions')) {
                . (Join-Path $script:Agent1cLibRoot 'agent-1c.project-status.ps1')
                ConvertTo-Json -InputObject $(if ($Mode -eq 'json') { Get-ItlProjectStatus } else { Get-ItlWorkflowVersions }) -Depth 12 -Compress
            }
            else { Show-WorkflowStatus; Show-ItlArtifactFootprint }
        }
        "clean-artifacts" {
            if ($CleanupDiagnosticsOnly) {
                $policy = Get-ItlArtifactRetentionPolicy
                if ($policy.enabled) {
                    if ($DiagnosticCompletionPath -and -not $CleanupDryRun) {
                        Complete-ItlDiagnosticArtifacts -ProjectRoot $script:ProjectRoot -CompletionPath $DiagnosticCompletionPath | Out-Null
                    }
                    $cleanup = Invoke-ItlDiagnosticArtifactCleanup -ProjectRoot $script:ProjectRoot -MinimumAgeDays $policy.diagnosticDays -ProtectedPaths (Get-ItlArtifactProtectedPaths) -DryRun:$CleanupDryRun
                    Write-Host "ITL disposable diagnostics: candidates=$($cleanup.entries.Count), removedBytes=$($cleanup.removedBytes), retainedErrors=$($cleanup.failed.Count), dryRun=$([bool]$CleanupDryRun)."
                    foreach ($issue in $cleanup.failed) { Write-Warning "ITL diagnostic retained: $($issue.path): $($issue.error)" }
                }
            } else { Invoke-ItlArtifactCleanup -DryRun:$CleanupDryRun -IncludeAuxiliaryInventory | Out-Null }
        }
        "delete-dev-branch" { Remove-ItlDevBranch -Name $DevBranchName -Confirmed:$ConfirmBranchDeletion }
        "configure-auxiliary-contour" { Configure-AuxiliaryContour }
        "status-auxiliary-contours" { Show-AuxiliaryContoursStatus }
        "update-auxiliary-contour" { Update-AuxiliaryContour }
        "dump-auxiliary-contour" { Dump-AuxiliaryContour }
        "check-auxiliary-contour" { Check-AuxiliaryContour }
        "export-auxiliary-contour-result" { Export-AuxiliaryContourResult }
        "reset-auxiliary-contour" { Reset-AuxiliaryContour }
        "remove-auxiliary-contour" { Remove-AuxiliaryContour }
        "cleanup-interrupted-vanessa-run" { Invoke-InterruptedDevBranchVanessaRunCleanup }
        "stop-dev-branch-test-clients" { Stop-DevBranchTestClients }
        "start-vanessa-profile" { Start-DevBranchVanessaInteractiveProfile | Out-Null }
        "status-vanessa-profile" { Show-DevBranchVanessaInteractiveProfile | Out-Null }
        "stop-vanessa-profile" { Stop-DevBranchVanessaInteractiveProfile | Out-Null }
        "check-dev-branch" {
            if ($script:ItlComponentOrchestration) { Invoke-ItlComponentChecks -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
            else { Check-DevBranch }
        }
        "verify-dev-branch" { Verify-DevBranch }
        "init-project" {
            if ($InitMode -eq 'standalone') { Initialize-ItlStandaloneProject }
            else { Initialize-Project; Install-ItlUiTools -BestEffort; Sync-ItlClientSurface; Sync-ItlClientUserEnvironment -Client (Get-ItlActiveClient) }
        }
        "list-components" { Show-ItlProjectComponents -ComponentId $ComponentId -Path $ComponentPath -Repository $ComponentRepository -InfoBasePath $ComponentInfoBasePath -McpServerId $ComponentMcpServerId }
        "component-delivery-plan" { Get-ItlComponentDeliveryPlan -ComponentId $ComponentId -Path $ComponentPath | ConvertTo-Json -Depth 12 }
        "component-delivery-report" { Get-ItlComponentDeliveryReport -ComponentId $ComponentId -Path $ComponentPath | ConvertTo-Json -Depth 12 }
        "component-page" { . (Join-Path $PSScriptRoot 'lib/agent-1c.components-page.ps1'); Show-ItlComponentsPage }
        "project-panel" { . (Join-Path $PSScriptRoot 'lib/agent-1c.project-panel.ps1'); Show-ItlProjectPanel }
        "open-infobase" { Open-ItlInfoBase }
        "component-set" { Set-ItlProjectComponentDeclarations -Path $ProjectComponentsPath -Preview:$ComponentPreview | ConvertTo-Json -Depth 12 }
        "component-pin" { Set-ItlComponentCommitPin -ComponentId $ComponentId -Path $ComponentPath | ConvertTo-Json -Depth 12 }
        "component-status" { Get-ItlComponentStatusReport -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
        "component-update" { Update-ItlComponents -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
        "check-components" { Invoke-ItlComponentChecks -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
        "export-component-result" { Export-ItlComponentResults -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
        "component-inputs" {
            $componentInputs = Get-ItlProjectInputIdentity
            Assert-ItlProjectInputIdentity -Inputs $componentInputs -Expected $ExpectedInputIdentity
            $componentInputs | ConvertTo-Json -Depth 12
        }
        "component-publish" { Publish-ItlComponentGitCommit -ComponentId $ComponentId -Path $ComponentPath -Remote $ComponentRemote -RemoteBranch $ComponentRemoteBranch -MergeRequestTarget $ComponentMergeRequestTarget -Confirmed:$ConfirmComponentPush | ConvertTo-Json -Depth 12 }
        "component-build" { Invoke-ItlComponentBuildAction -ComponentId $ComponentId -Path $ComponentPath }
        "component-package" { Invoke-ItlComponentPackageAction -ComponentId $ComponentId -Path $ComponentPath -AllowUnverified:$AllowUnverifiedResult }
        "component-embed" { Invoke-ItlComponentEmbedding -ComponentId $ComponentId -Path $ComponentPath -Preview:$ComponentPreview -ReplaceChanged:$ReplaceEmbeddedTemplate | ConvertTo-Json -Depth 8 }
        "component-edt-export" { Invoke-ItlEdtExport -ComponentId $ComponentId -Path $ComponentPath -Preview:$ComponentPreview -ReplaceChanged:$ReplaceDesignerChanges | ConvertTo-Json -Depth 8 }
        "init-external-file" { Initialize-ItlExternalFile -ComponentId $ComponentId -Kind $ExternalFileKind -Name $ExternalFileName -FilePath $ExternalFilePath -AppliesTo $ComponentAppliesTo | ConvertTo-Json -Depth 8 }
        "component-restore" { Invoke-ItlComponentRestoreAction -ComponentId $ComponentId }
        "component-provider-transition" { Set-ItlComponentSourceProvider -ComponentId $ComponentId -Provider $ComponentSourceProvider | ConvertTo-Json -Depth 12 }
        "component-delivery-prepare" { New-ItlComponentGitDeliveryReceipt -ComponentId $ComponentId -Path $ComponentPath | ConvertTo-Json -Depth 12 }
        "install-agent-browser" { Install-ItlAgentBrowser; Sync-ItlUiToolsMcp; Show-ItlUiToolsStatus }
        "install-windows-mcp" { Install-ItlWindowsMcp; Sync-ItlUiToolsMcp; Show-ItlUiToolsStatus }
        "install-ui-tools" { Install-ItlUiTools; Sync-ItlUiToolsMcp; Show-ItlUiToolsStatus }
        "ui-tools-status" { Show-ItlUiToolsStatus }
        "window-helper-status" { Show-ItlWindowHelperStatus -All:$AllWindowHelperGroups }
        "window-helper-stop" { Stop-ItlWindowHelper -All:$AllWindowHelperGroups }
        "window-helper-restart" { Stop-ItlWindowHelper -All:$AllWindowHelperGroups -Restart }
        "window-show" { Set-ItlWindowHelperClientVisibility -Operation show -ProcessId $WindowProcessId -Port $VanessaTestPort }
        "window-hide" { Set-ItlWindowHelperClientVisibility -Operation hide -ProcessId $WindowProcessId -Port $VanessaTestPort }
        "sync-master" { Sync-Master }
        "get-dev-workspace-plan" { Get-DevWorkspacePlan }
        "get-dev-workspace-close-plan" { Get-DevWorkspaceClosePlan }
        "set-dev-workspace-deregistration" { Set-DevWorkspaceDeregistration }
        "adopt-dev-worktree" { Adopt-DevWorktree }
        "initialize-dev-branch-runtime" { Initialize-DevBranchRuntimeAction }
        "new-dev-branch" { New-DevBranch }
        "new-extension-dev-branch" { New-ExtensionDevBranch }
        "fork-dev-branch" { Fork-DevBranch }
        "sync-dev-branches" { Sync-DevBranches }
        "configure-dev-branch-unsafe-action-protection" { Configure-DevBranchUnsafeActionProtection }
        "init-dev-branch-extension" { Init-DevBranchExtension }
        "set-dev-branch-extension" { Set-DevBranchExtension }
        "dump-dev-branch-extension" { Dump-DevBranchExtension }
        "activate-dev-branch-context" { Activate-DevBranchContext }
        "update-dev-branch-base" { Update-DevBranchBase }
        "refresh-dev-branch" { Refresh-DevBranch; Write-ItlStaleComponentNotice }
        "refresh-dev-branch-lite" { Refresh-DevBranchLite; Write-ItlStaleComponentNotice }
        "refresh-all-dev-branches" { Refresh-AllDevBranches }
        "reset-dev-branch" { Reset-DevBranch }
        "lock-config-repository-objects" { Lock-ConfigRepositoryObjects }
        "repository-transfer" { Invoke-RepositoryTransfer }
        "task-completion" { . (Join-Path $PSScriptRoot 'lib/agent-1c.task-record.ps1'); Invoke-ItlTaskCompletion }
        "export-dev-branch-result" {
            if ($script:ItlComponentOrchestration) { Export-ItlComponentResults -ComponentId $ComponentId | ConvertTo-Json -Depth 12 }
            else { Export-DevBranchResult }
        }
        "get-review-scope" { Invoke-ReviewScopeAction -ReviewPurpose $ReviewPurpose -ReviewRange $ReviewRange -ReviewSince $ReviewSince }
        "close-dev-branch" { Close-DevBranch }
        "switch-master" { Switch-Master }
        "switch-dev-branch" { Switch-DevBranch }
        "list-dev-branches" { List-DevBranches }
        "release-e2e-snapshot" { Save-ReleaseE2EInfobaseSnapshot }
        "release-e2e-restore" { Restore-ReleaseE2EInfobaseSnapshot }
        "release-e2e-prepare-ondemand" { Prepare-ReleaseE2EOnDemandDependencies }
        "release-e2e-config-roundtrip" { Invoke-ReleaseE2EConfigRoundtrip }
        "release-e2e-config-repository-lock-roundtrip" { Invoke-ReleaseE2EConfigRepositoryLockRoundtrip }
        "release-e2e-extension-smoke" { Invoke-ReleaseE2EExtensionSmoke }
    } }
    if (-not $script:ItlComponentOrchestration -and $Action -in @('export-dev-branch-result', 'close-dev-branch', 'export-auxiliary-contour-result', 'reset-dev-branch', 'reset-auxiliary-contour', 'check-dev-branch', 'verify-dev-branch', 'check-auxiliary-contour', 'refresh-dev-branch', 'refresh-dev-branch-lite', 'sync-master')) {
        try { Invoke-ItlArtifactCleanup -Automatic | Out-Null } catch { Write-Warning "ITL artifact cleanup skipped: $($_.Exception.Message)" }
    }
    Complete-Agent1cLifecycleOperation -Status "succeeded" -ExitCode 0
    if ($workflowNotice -and ($workflowNoticeStatus -or $script:RunUserReport)) {
        $notice = Get-ItlWorkflowUpdateNotice $workflowNotice -StatusOnly:$workflowNoticeStatus
        if ($notice) {
            if (-not $workflowNoticeStatus) { Set-RunUserReport -Report "$script:RunUserReport`n`n$notice" }
            Write-Host $notice
        }
    }
    Write-RunStatus -Status "succeeded" -ExitCode 0
} catch {
    $errorMessage = $_.Exception.Message
    if (($Action -eq "init-project" -and $script:InitCancelledByDeveloper) -or $script:LifecycleWaitCancelled) {
        $script:RunLiveness = "cancelled"
        try {
            Complete-Agent1cLifecycleOperation -Status "cancelled" -ExitCode 2 -ErrorMessage $errorMessage
        } catch {
            [Console]::Error.WriteLine("Failed to write cancelled lifecycle operation status: $($_.Exception.Message)")
        }
        try {
            Write-RunStatus -Status "cancelled" -ExitCode 2 -ErrorMessage $errorMessage
        } catch {
            [Console]::Error.WriteLine("Failed to write cancelled run status: $($_.Exception.Message)")
        }
        if ($script:LifecycleWaitCancelled) {
            Write-Host "ITL lock wait cancelled by developer. It will not be resumed automatically."
        } else {
            Write-Host "ITL initialization cancelled by developer. It will not be resumed automatically."
        }
        exit 2
    }
    Set-RunFailureContextFromMessage -Message $errorMessage -RequestedAction $Action
    try {
        $cleanupMessage = if ($script:LifecycleOperationHandles.Count -gt 0) { Invoke-GitIndexLockCleanupOnFailure } else { "" }
        if ($cleanupMessage) {
            Write-Host $cleanupMessage
            $errorMessage = "$errorMessage $cleanupMessage"
        }
    } catch {
        $cleanupError = "Git index lock cleanup check failed: $($_.Exception.Message)"
        [Console]::Error.WriteLine($cleanupError)
        $errorMessage = "$errorMessage $cleanupError"
    }
    try {
        Complete-Agent1cLifecycleOperation -Status "failed" -ExitCode 1 -ErrorMessage $errorMessage
    } catch {
        [Console]::Error.WriteLine("Failed to write lifecycle operation status: $($_.Exception.Message)")
    }
    try {
        Write-RunStatus -Status "failed" -ExitCode 1 -ErrorMessage $errorMessage
    } catch {
        [Console]::Error.WriteLine("Failed to write run status: $($_.Exception.Message)")
    }
    $failureCategory = $(if ($script:RunErrorCategory) { [string]$script:RunErrorCategory } else { "runner" })
    $requiredAction = $(if ($script:RunRequiredAction) { [string]$script:RunRequiredAction } else { "none" })
    $completionState = $(if ($script:RunRequiredAction) { "pending-verification" } else { "failed" })
    [Console]::Error.WriteLine("ITL failure: status=failed; errorCategory=$failureCategory; requiredAction=$requiredAction; completion=$completionState.")
    [Console]::Error.WriteLine($errorMessage)
    if ($PauseOnFailure) {
        Write-Host ""
        try {
            [void](Read-Host "ITL helper failed. Press Enter to close this window")
        } catch {
            Write-Host "ITL helper failed; unable to pause for input."
        }
    }
    exit 1
} finally { if($script:CatalogRegistryOperationOwned){Remove-Variable ItlMcpRegistryOperation -Scope Script -ErrorAction SilentlyContinue}; Exit-Agent1cLifecycleOperation }
