package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type runtime struct {
	mu                     sync.Mutex
	catalog                *loadedCatalog
	broker                 backendBroker
	projectRoot            string
	family                 string
	instanceID             string
	idle                   time.Duration
	catalogWait            time.Duration
	vanessaConnectWait     time.Duration
	logger                 *slog.Logger
	progressMu             sync.Mutex
	progress               map[string]*progressRoute
	progressSerial         atomic.Uint64
	progressWriteMu        sync.Mutex
	databaseGateOnce       sync.Once
	databaseGate           chan struct{}
	executionOwner         *executionGuardOwner
	executionPlan          *facadeExecutionPlan
	cleanupUnconfirmed     bool
	idleActivityUnresolved bool

	backend           *backendInfo
	session           *mcp.ClientSession
	sessionTransport  *backendHTTPTransport
	timer             *time.Timer
	active            int
	generation        uint64
	stopping          bool
	lastCallCompleted time.Time
	idleDeadline      time.Time
	mismatch          *catalogDiff
	closed            bool
	authoringFeature  string
	authoringLine     int
	testClientState   string
	testClientPID     int
	testClientPort    int
	suppressEvidence  bool
	// The agent closed its TestClient itself; a new one is then expected.
	testClientClosedByAgent bool
	// PID of a TestClient this facade used that was replaced unexpectedly; the
	// next UI call reports it once.
	testClientReplacedPID int
	// Installed compatibility manifest of this project; empty when unknown.
	compatibilityPath string
}

type progressRoute struct {
	session   *mcp.ServerSession
	forwarded atomic.Uint64
	token     any
	id        string
	path      string
	tool      string
	backend   *mcp.ClientSession
	// The latest notification received from the backend for this call, kept
	// in memory only so an unknown-outcome error can name the last step.
	lastMu   sync.Mutex
	last     *progressSnapshot
	received uint64
}

const (
	testClientNotStarted       = "not-started"
	testClientProcessStarted   = "process-started"
	testClientPortReady        = "port-ready"
	testClientManagerConnected = "manager-connected"
	testClientConnectionFailed = "connection-failed"
	testClientDisconnected     = "disconnected"
	testClientExited           = "exited"
)

func (r *runtime) call(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
	arguments := any(map[string]any{})
	if len(req.Params.Arguments) > 0 {
		if err := json.Unmarshal(req.Params.Arguments, &arguments); err != nil {
			return toolError("ITL_ONDEMAND_ARGUMENTS_INVALID", err.Error(), nil), nil
		}
	}
	return r.callNamed(ctx, req, req.Params.Name, arguments)
}

func (r *runtime) callNamed(ctx context.Context, req *mcp.CallToolRequest, toolName string, arguments any) (callResult *mcp.CallToolResult, callError error) {
	defer func() { r.appendFacadeNotes(toolName, callResult) }()
	callerContext := ctx
	ctx, cancel, budgetErr := phaseRequestContext(ctx, req.Params.Meta)
	if budgetErr != nil {
		return toolError("ITL_ONDEMAND_PHASE_BUDGET_INVALID", budgetErr.Error(), nil), nil
	}
	defer cancel()
	if toolName == ownerRecoveryTool {
		return r.recoverConnection(ctx, req.Params.Meta, arguments), nil
	}
	progressTokenProvided := req.Params.GetProgressToken() != nil
	tool := r.catalog.tool(toolName)
	if tool == nil {
		return toolError("ITL_ONDEMAND_TOOL_UNKNOWN", "tool is not present in the verified compatibility catalog", map[string]any{"name": toolName, "repair": "Call resolve_tool with an exact name or short operation description."}), nil
	}
	if err := r.catalog.validate(toolName, arguments); err != nil {
		return toolError("ITL_ONDEMAND_ARGUMENTS_INVALID", err.Error(), map[string]any{
			"name": toolName, "inputSchema": tool.InputSchema,
			"repair": "Retry with only explicitly intended fields; omit absent optional fields.",
		}), nil
	}

	ctx, finishDatabaseCall, err := r.beginDatabaseCall(ctx, req.Params.Meta)
	if err != nil {
		code := "EXECUTION_GUARD_ADMISSION_FAILED"
		return toolError(code, err.Error(), map[string]any{"callOutcome": "not-started", "automaticRetryPerformed": false, "recoveryTool": ownerRecoveryTool, "repairAction": branchHolderRepairAction}), nil
	}
	defer func() {
		terminal, message := "succeeded", ""
		if callError != nil {
			terminal, message = "failed", callError.Error()
		} else if callResult != nil && callResult.IsError {
			terminal, message = "failed", resultText(callResult)
		}
		r.mu.Lock()
		finalBackend, finalInstance, finalExecution := r.backend, r.instanceID, ""
		if r.executionOwner != nil {
			finalExecution = r.executionOwner.Proof.ID
		}
		r.mu.Unlock()
		if err := finishDatabaseCall(terminal, message); err != nil {
			r.mu.Lock()
			r.writeEvidenceLocked(toolName, arguments, "cleanup-failed", "EXECUTION_GUARD_CLEANUP_UNCONFIRMED", resultEvidenceMessage(nil, err), finalInstance, finalBackend, progressTokenProvided, 0, "", finalExecution)
			r.mu.Unlock()
			if callResult != nil && callResult.IsError {
				// Keep the original failure and dispatch outcome. Cleanup failure
				// adds its owner continuation, never erases the primary evidence.
				if structured, ok := callResult.StructuredContent.(map[string]any); ok {
					details, _ := structured["details"].(map[string]any)
					if details == nil {
						details = map[string]any{}
						structured["details"] = details
					}
					details["cleanupUnconfirmed"], details["automaticRetryPerformed"] = true, false
					details["action"], details["cleanupError"] = ownerRecoveryTool, err.Error()
					details["continuation"] = connectionRecoveryContinuation
				}
				callResult.Content = append(callResult.Content, &mcp.TextContent{Text: err.Error()})
				return
			}
			details := map[string]any{"action": ownerRecoveryTool, "automaticRetryPerformed": false, "callOutcome": "unknown", "continuation": connectionRecoveryContinuation, "repairAction": branchHolderRepairAction}
			failure := toolError("EXECUTION_GUARD_CLEANUP_UNCONFIRMED", err.Error(), details)
			if callResult != nil {
				details["callOutcome"], details["upstreamOutcome"] = "completed", "succeeded"
				failure.Content = append(callResult.Content, failure.Content...)
				failure.Meta = callResult.Meta
				failure.StructuredContent.(map[string]any)["upstreamResult"] = callResult.StructuredContent
			}
			callResult, callError = failure, nil
		}
	}()

	r.mu.Lock()
	if r.timer != nil {
		r.timer.Stop()
		r.timer = nil
	}
	r.generation++
	if r.mismatch != nil {
		diff := r.mismatch
		r.mu.Unlock()
		return toolError("ITL_ONDEMAND_CATALOG_MISMATCH", "backend tool catalog changed", diff), nil
	}
	if r.session != nil && r.backend != nil && r.backend.PID > 0 {
		statePath := filepath.Join(r.projectRoot, ".agent-1c", "mcp", "ondemand", r.family, r.instanceID+".json")
		if _, statErr := os.Stat(statePath); os.IsNotExist(statErr) {
			if r.executionOwner != nil {
				// Only a confirmed stop removes a registration, so its absence
				// between calls means the backend was retired (normally by a
				// lifecycle drain). Stop whatever this facade itself launched and
				// start a replacement; if that stop stays unconfirmed, drop the
				// backend and start fresh anyway. Nothing was dispatched yet.
				previous := r.instanceID
				if _, err := r.recoverLocked(ctx, r.session, previous, r.backend); err != nil {
					r.writeLifecycleEvidenceLocked(toolName, "recovery", "ITL_ONDEMAND_RECOVERY_ACTION_REQUIRED", err)
					r.logger.Warn("missing-state recovery did not confirm the old backend stop; starting a new backend", "instanceId", previous, "error", err)
					r.resetBackendLocked()
				}
			} else {
				_ = r.session.Close()
				r.clearProgress(r.session)
				r.session = nil
				r.backend = nil
			}
		}
	}
	if isFacadeSessionLifecycleTool(r.family, toolName) {
		result := r.callSessionLifecycleLocked(ctx, toolName, arguments, progressTokenProvided)
		r.mu.Unlock()
		return result, nil
	}
	if err := r.ensureLocked(ctx); err != nil {
		diff := r.mismatch
		code := "ITL_ONDEMAND_START_FAILED"
		if diff != nil {
			code = "ITL_ONDEMAND_CATALOG_MISMATCH"
		}
		for _, candidate := range []string{
			"ITL_ONDEMAND_BACKEND_VERSION_MISMATCH",
			"ITL_VANESSA_UNSAFE_ACTION_PROTECTION_UNCONFIRMED",
			"ITL_VANESSA_EXT_NOT_READY",
			catalogNotReadyCode,
		} {
			if diff == nil && strings.Contains(err.Error(), candidate) {
				code = candidate
			}
		}
		r.writeLifecycleEvidenceLocked(toolName, "start", code, err)
		r.mu.Unlock()
		if diff != nil {
			return toolError(code, "backend tool catalog changed", diff), nil
		}
		if details := catalogNotReadyDetails(err); details != nil {
			return toolError(code, err.Error(), details), nil
		}
		return toolError(code, err.Error(), nil), nil
	}
	if r.mismatch != nil {
		diff := r.mismatch
		r.mu.Unlock()
		return toolError("ITL_ONDEMAND_CATALOG_MISMATCH", "backend tool catalog changed", diff), nil
	}
	if guarded := r.validateManagedVanessaRequest(arguments, toolName); guarded != nil {
		r.armIdleLocked()
		r.mu.Unlock()
		return guarded, nil
	}
	if preflight := r.preflightVanessaTestClientLocked(ctx, toolName, arguments); preflight != nil {
		r.attachVanessaTestClientMetaLocked(preflight)
		r.writeEvidenceLocked(toolName, arguments, "failed", toolResultCode(preflight), resultEvidenceMessage(preflight, nil), r.instanceID, r.backend, progressTokenProvided, 0)
		r.completeCallLocked()
		r.mu.Unlock()
		return preflight, nil
	}
	session := r.session
	callInstanceID := r.instanceID
	callBackend := r.backend
	params := &mcp.CallToolParams{Name: toolName, Arguments: arguments, Meta: publicBackendMeta(req.Params.Meta)}
	var route *progressRoute
	if progressTokenProvided {
		progressID := fmt.Sprintf("%s-%d", callInstanceID, r.progressSerial.Add(1))
		route = &progressRoute{session: req.Session, token: req.Params.GetProgressToken(),
			id: progressID, tool: toolName, backend: session,
			path: filepath.Join(r.projectRoot, ".agent-1c", "mcp", "ondemand", r.family, callInstanceID+".progress.jsonl")}
		params.Meta["progressToken"] = progressID
		r.progressMu.Lock()
		r.progress[progressTokenKey(progressID)] = route
		r.progressMu.Unlock()
	}
	r.active++
	r.noteIdleActivityLocked(toolName, arguments)
	r.writeEvidenceLocked(toolName, arguments, "started", "ITL_ONDEMAND_CALL_STARTED", "upstream tool call started", callInstanceID, callBackend, progressTokenProvided, 0, progressEvidenceID(route))
	r.mu.Unlock()
	callContext := ctx
	stopCallClock := func() {}
	if _, explicitBudget := req.Params.Meta["itlPhaseRemainingMs"]; !explicitBudget &&
		r.family == "vanessa-ui" && classifyVanessaTool(toolName, arguments) == vanessaToolRuntime &&
		callBackend != nil && callBackend.WindowGroupDirectory != "" {
		callContext, stopCallClock = withDesktopConsentClock(ctx, callerContext, filepath.Join(callBackend.WindowGroupDirectory, "pause.json"))
	}
	result, err := r.callUpstream(callContext, session, params)
	stopCallClock()
	forwardedProtocolError, forwardedProtocolCode := backendProtocolToolError(err)
	r.mu.Lock()
	r.active--
	r.applyVanessaTestClientResultLocked(toolName, arguments, result)
	r.attachVanessaTestClientMetaLocked(result)
	r.attachTestClientReplacementNoticeLocked(result)
	outcome, resultCode := callOutcome(result, err)
	if forwardedProtocolCode != "" {
		resultCode = forwardedProtocolCode
	}
	r.writeEvidenceLocked(toolName, arguments, outcome, resultCode, resultEvidenceMessageForOutcome(outcome, result, err), callInstanceID, callBackend, progressTokenProvided, progressForwardedCount(route), progressEvidenceID(route))
	if err != nil && isConnectionRefused(err) {
		recovery, recoveryErr := r.recoverLocked(ctx, session, callInstanceID, callBackend)
		if recoveryErr != nil {
			currentInstanceID := r.instanceID
			r.writeLifecycleEvidenceLocked(toolName, "recovery", "ITL_ONDEMAND_RECOVERY_ACTION_REQUIRED", recoveryErr)
			r.completeCallLocked()
			r.mu.Unlock()
			return recoveryAction(toolName, callInstanceID, currentInstanceID, false, "unknown", recoveryErr), nil
		}
		if !isIdempotentTool(r.family, tool) {
			r.completeCallLocked()
			r.mu.Unlock()
			return recoveryAction(toolName, recovery.PreviousInstanceID, recovery.InstanceID, true, "unknown", nil), nil
		}
		if preflight := r.preflightVanessaTestClientLocked(ctx, toolName, arguments); preflight != nil {
			r.attachVanessaTestClientMetaLocked(preflight)
			r.writeEvidenceLocked(toolName, arguments, "failed", toolResultCode(preflight), resultEvidenceMessage(preflight, nil), r.instanceID, r.backend, progressTokenProvided, progressForwardedCount(route))
			r.completeCallLocked()
			r.mu.Unlock()
			return preflight, nil
		}

		retrySession := r.session
		retryInstanceID := r.instanceID
		retryBackend := r.backend
		r.active++
		r.mu.Unlock()
		retryResult, retryErr := r.callUpstream(ctx, retrySession, params)
		r.mu.Lock()
		r.active--
		r.applyVanessaTestClientResultLocked(toolName, arguments, retryResult)
		r.attachVanessaTestClientMetaLocked(retryResult)
		retryOutcome, retryCode := callOutcome(retryResult, retryErr)
		r.writeEvidenceLocked(toolName, arguments, retryOutcome, retryCode, resultEvidenceMessageForOutcome(retryOutcome, retryResult, retryErr), retryInstanceID, retryBackend, progressTokenProvided, progressForwardedCount(route))
		if retryErr != nil {
			retryErr = r.cleanupFailedDatabaseCallLocked(ctx, retryErr)
		}
		r.completeCallLocked()
		r.mu.Unlock()
		if retryErr != nil {
			if strings.Contains(retryErr.Error(), "EXECUTION_GUARD_OWNED_CALL_CLEANUP_UNCONFIRMED") {
				return toolError("EXECUTION_GUARD_CLEANUP_UNCONFIRMED", retryErr.Error(), nil), nil
			}
			return toolError("ITL_ONDEMAND_BACKEND_RECOVERY_RETRY_FAILED", retryErr.Error(), map[string]any{
				"action": "retry-tool-call", "automaticRetryPerformed": true, "automaticRetryLimit": 1,
				"tool": toolName, "previousInstanceId": recovery.PreviousInstanceID, "instanceId": recovery.InstanceID,
			}), nil
		}
		if retryResult == nil {
			return toolError("ITL_ONDEMAND_EMPTY_RESULT", "recovered backend returned no tool result", map[string]any{"instanceId": recovery.InstanceID}), nil
		}
		return recoveredResult(retryResult, recovery), nil
	}
	if err != nil {
		err = r.cleanupFailedDatabaseCallLocked(ctx, err)
	}
	r.completeCallLocked()
	r.mu.Unlock()
	if err != nil {
		if strings.Contains(err.Error(), "EXECUTION_GUARD_OWNED_CALL_CLEANUP_UNCONFIRMED") {
			return toolError("EXECUTION_GUARD_CLEANUP_UNCONFIRMED", err.Error(), nil), nil
		}
		if forwardedProtocolError != nil {
			return forwardedProtocolError, nil
		}
		if r.family == "vanessa-ui" && protocolErrorReportsTestClientDisconnected(err) {
			return testClientDisconnectedFailure(toolName, err), nil
		}
		if phaseDeadlineExceeded(callContext, err) {
			return phaseDeadlineFailure(toolName, err, route, !isIdempotentTool(r.family, tool)), nil
		}
		return backendCallFailure(toolName, err, !isIdempotentTool(r.family, tool)), nil
	}
	if result == nil {
		return toolError("ITL_ONDEMAND_EMPTY_RESULT", "backend returned no tool result", nil), nil
	}
	return result, nil
}

type recoveryResult struct {
	PreviousInstanceID string
	InstanceID         string
	Concurrent         bool
}

func callOutcome(result *mcp.CallToolResult, err error) (string, string) {
	if err != nil {
		return "failed", "ITL_ONDEMAND_BACKEND_CALL_FAILED"
	}
	if result == nil {
		return "failed", "ITL_ONDEMAND_EMPTY_RESULT"
	}
	if result.IsError {
		code := toolResultCode(result)
		if code == "" {
			code = "ITL_ONDEMAND_TOOL_ERROR"
		}
		return "failed", code
	}
	return "passed", "ITL_OK"
}

func (r *runtime) completeCallLocked() {
	r.lastCallCompleted = time.Now()
	if r.active == 0 {
		r.armIdleLocked()
	}
}

func isConnectionRefused(err error) bool {
	if err == nil {
		return false
	}
	text := strings.ToLower(err.Error())
	return strings.Contains(text, "connection refused") ||
		strings.Contains(text, "actively refused") ||
		strings.Contains(text, "no connection could be made because the target machine")
}

func isIdempotentTool(family string, tool *mcp.Tool) bool {
	if tool == nil {
		return false
	}
	if tool.Annotations != nil && (tool.Annotations.ReadOnlyHint || tool.Annotations.IdempotentHint) {
		return true
	}
	if family != "vanessa-ui" {
		return false
	}
	switch tool.Name {
	case "check_syntax",
		"frequently_used_steps",
		"get_active_window_data",
		"get_data_from_knowledge_base",
		"get_editor_state",
		"get_environment_data",
		"get_extension_list",
		"get_form_analysis",
		"get_form_element_data",
		"get_info_about_line_scenario",
		"get_object_attributes",
		"get_table_data",
		"get_test_results",
		"get_VanessaAutomation_state",
		"get_vanessa_automation_state",
		"get_window_list_os",
		"get_window_list_testclient",
		"get_window_screenshot_os",
		"infobase_info",
		"load_features",
		"open_feature_file",
		"search_for_steps_by_keywords",
		"select_scenario",
		"select_step",
		"voice_notification":
		return true
	default:
		return false
	}
}

func (r *runtime) recoverLocked(ctx context.Context, failedSession *mcp.ClientSession, previousInstanceID string, previousBackend *backendInfo) (*recoveryResult, error) {
	if r.session != failedSession {
		if r.session != nil && r.backend != nil && r.instanceID != previousInstanceID {
			return &recoveryResult{PreviousInstanceID: previousInstanceID, InstanceID: r.instanceID, Concurrent: true}, nil
		}
		return nil, fmt.Errorf("another recovery attempt did not establish a replacement backend")
	}
	replacementInstanceID, err := randomID()
	if err != nil {
		return nil, fmt.Errorf("generate replacement instance ID: %w", err)
	}
	if err := r.enterDatabasePreparationMode(ctx); err != nil {
		return nil, err
	}
	r.publishHolderState(ctx, r.executionOwner, holderStateRecovering)
	info, err := r.broker.Recover(ctx, previousBackend, replacementInstanceID)
	if err != nil {
		// No confirmed cleanup receipt was returned. The end of this execution
		// drops the backend and releases the guard; nothing is retained.
		r.cleanupUnconfirmed = true
		return nil, err
	}
	r.publishHolderState(ctx, r.executionOwner, holderStateActiveNativeCall)
	if r.session != nil {
		_ = r.session.Close()
		r.clearProgress(r.session)
	}
	r.session = nil
	r.backend = nil
	r.instanceID = replacementInstanceID
	r.mismatch = nil
	if err := r.connectLocked(ctx, info); err != nil {
		return nil, fmt.Errorf("connect recovered backend: %w", err)
	}
	if err := r.restoreDatabaseRuntimeMode(ctx); err != nil {
		return nil, err
	}
	return &recoveryResult{PreviousInstanceID: previousInstanceID, InstanceID: replacementInstanceID}, nil
}

func recoveryAction(toolName, previousInstanceID, instanceID string, backendRecovered bool, callOutcome string, reason error) *mcp.CallToolResult {
	details := map[string]any{
		"action": "review-and-retry-tool-call", "automaticRetryPerformed": false,
		"tool": toolName, "previousInstanceId": previousInstanceID, "instanceId": instanceID,
		"backendRecovered": backendRecovered, "callOutcome": callOutcome,
		"continuation": connectionRecoveryContinuation,
	}
	message := "backend connection was lost; automatic replay is not allowed for this tool"
	if reason != nil {
		details["reason"] = reason.Error()
		details["action"] = "retry-after-backend-recovery"
		message = "backend connection was lost and automatic recovery could not be completed"
	}
	if callOutcome == "not-started" {
		message = "runtime registration disappeared; owned recovery could not be completed before tool dispatch; the original call was not sent"
	}
	if toolName == ownerRecoveryTool {
		message = "owned connection recovery could not be completed; no previous tool operation was replayed"
		details["action"] = ownerRecoveryTool
	}
	if reason != nil {
		message += "; reason: " + recoveryReasonSummary(reason)
	}
	if readiness := catalogNotReadyDetails(reason); readiness != nil {
		details["catalogReadiness"] = readiness
		details["action"], details["continuation"] = readiness["action"], readiness["continuation"]
	}
	return toolError("ITL_ONDEMAND_RECOVERY_ACTION_REQUIRED", message, details)
}

const recoveryReasonLimit = 600

// The full reason stays in details.reason; the visible text starts at the
// first workflow code (for example RECOVERY_NOT_STALE status=...) and is bounded.
func recoveryReasonSummary(reason error) string {
	text := evidenceWhitespace.ReplaceAllString(strings.TrimSpace(reason.Error()), " ")
	if index := strings.Index(text, "ITL_"); index > 0 {
		text = text[index:]
	}
	runes := []rune(text)
	if len(runes) > recoveryReasonLimit {
		text = string(runes[:recoveryReasonLimit-3]) + "..."
	}
	return text
}

func recoveredResult(result *mcp.CallToolResult, recovery *recoveryResult) *mcp.CallToolResult {
	// A qualified rejection may be the final reply to an existing idempotent
	// recovery retry. Report that earlier retry consistently with the metadata.
	if structured, ok := result.StructuredContent.(map[string]any); ok {
		if details, ok := structured["details"].(map[string]any); ok && details["callOutcome"] == "not-started" {
			details["automaticRetryPerformed"] = true
		}
	}
	if result.Meta == nil {
		result.Meta = mcp.Meta{}
	}
	result.Meta["itlRecovery"] = map[string]any{
		"recovered": true, "automaticRetryPerformed": true, "automaticRetryLimit": 1,
		"previousInstanceId": recovery.PreviousInstanceID, "instanceId": recovery.InstanceID,
		"concurrentRecovery": recovery.Concurrent,
	}
	notice, _ := json.Marshal(map[string]any{
		"code": "ITL_ONDEMAND_BACKEND_RECOVERED", "previousInstanceId": recovery.PreviousInstanceID,
		"instanceId": recovery.InstanceID, "automaticRetryPerformed": true,
	})
	result.Content = append(result.Content, &mcp.TextContent{Text: string(notice)})
	return result
}

func backendProtocolToolError(err error) (*mcp.CallToolResult, string) {
	if err == nil {
		return nil, ""
	}
	var rpcError *jsonrpc.Error
	if !errors.As(err, &rpcError) {
		return nil, ""
	}
	message := strings.TrimSpace(rpcError.Message)
	code, _, found := strings.Cut(message, ":")
	if !found {
		return nil, ""
	}
	switch code {
	case "PATH_INVALID", "PATH_NOT_FOUND", "PATH_ACCESS_DENIED", "ITL_VANESSA_COMMAND_REJECTED", "INVALID_PARAMS":
		return toolError(code, message, map[string]any{"backendJSONRPCCode": rpcError.Code}), code
	default:
		return nil, ""
	}
}

// Only these producer sites establish that no client action was dispatched.
// An unqualified ACTION_FAILED (including older backends) remains ambiguous.
func qualifiedVanessaCommandRejection(family, tool string, err error) *mcp.CallToolResult {
	if family != "vanessa-ui" {
		return nil
	}
	result, code := backendProtocolToolError(err)
	qualified := false
	switch code {
	case "ITL_VANESSA_COMMAND_REJECTED":
		qualified = tool == "execute_feature_step" || tool == "run_scenario"
	case "PATH_INVALID", "PATH_NOT_FOUND", "PATH_ACCESS_DENIED":
		qualified = tool == "open_feature_file" || tool == "load_features" || tool == "check_syntax"
	case "INVALID_PARAMS":
		// OpenFeatureFile's missing path/file checks precede request setup and
		// MCPOpenFeatureFile dispatch. Other tools do not establish this proof.
		qualified = tool == "open_feature_file"
	}
	if !qualified {
		return nil
	}
	details := result.StructuredContent.(map[string]any)["details"].(map[string]any)
	details["callOutcome"] = "not-started"
	details["automaticRetryPerformed"] = false
	details["action"] = "correct-command-and-retry"
	return result
}

// A Vanessa tool handler raises ACTION_FAILED or INVALID_PARAMS only after it
// has stopped: MCPVA handlers return synchronously, and the asynchronous error
// completions return or unwind right after answering. The answer therefore
// leaves nothing running, exactly like a successful call, and stopping the
// backend would only discard the forms the agent must inspect (PM5 13a). The
// outcome may include partial effects and is never replayed. A disconnected
// TestClient, an uncoded error, a transport failure and a deadline still stop
// the owned backend.
func answeredVanessaHandlerFailure(family, tool string, err error) *mcp.CallToolResult {
	if family != "vanessa-ui" || protocolErrorReportsTestClientDisconnected(err) {
		return nil
	}
	var rpcError *jsonrpc.Error
	if !errors.As(err, &rpcError) {
		return nil
	}
	message := strings.TrimSpace(rpcError.Message)
	code, _, found := strings.Cut(message, ":")
	if !found || (code != "ACTION_FAILED" && code != "INVALID_PARAMS") {
		return nil
	}
	return toolError(code, message, map[string]any{
		"backendJSONRPCCode": rpcError.Code, "tool": tool, "callOutcome": "failed",
		"partialEffectsPossible": true, "automaticRetryPerformed": false, "backendKept": true,
		"action": "inspect-form-state-before-retry",
	})
}

func (r *runtime) callUpstream(ctx context.Context, session *mcp.ClientSession, params *mcp.CallToolParams) (*mcp.CallToolResult, error) {
	deadline := time.Now().Add(r.vanessaConnectWait)
	for {
		result, err := session.CallTool(ctx, params)
		if rejected := qualifiedVanessaCommandRejection(r.family, params.Name, err); rejected != nil {
			return rejected, nil
		}
		if failed := answeredVanessaHandlerFailure(r.family, params.Name, err); failed != nil {
			return failed, nil
		}
		if err != nil || result == nil || result.IsError {
			return result, err
		}
		result = r.validateVanessaResult(ctx, params.Name, params.Arguments, result, session)
		result = roctupDangerousKeywordRejection(r.family, params.Name, result)
		if params.Name == "close_test_client" && result != nil && !result.IsError {
			if owner, ok := r.broker.(testClientCloseBroker); ok {
				if err := owner.CompleteTestClientClose(ctx, r.backend); err != nil {
					return nil, fmt.Errorf("complete owned TestClient close: %w", err)
				}
			}
		}
		code := toolResultCode(result)
		retryConnect := code == "ITL_VANESSA_TESTCLIENT_CONNECT_FAILED" || code == "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED"
		if r.family != "vanessa-ui" || classifyVanessaTool(params.Name, params.Arguments) != vanessaToolConnect || r.vanessaConnectWait <= 0 || !retryConnect || !time.Now().Before(deadline) {
			return result, nil
		}
		wait := 500 * time.Millisecond
		if remaining := time.Until(deadline); remaining < wait {
			wait = remaining
		}
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
}

func toolResultCode(result *mcp.CallToolResult) string {
	if result == nil || !result.IsError {
		return ""
	}
	structured, ok := result.StructuredContent.(map[string]any)
	if !ok {
		return ""
	}
	code, _ := structured["code"].(string)
	return code
}

var (
	evidenceSecretAssignment = regexp.MustCompile(`(?i)\b(password|passwd|pwd|token|secret|api[-_ ]?key|authorization|connection[-_ ]?string)\b\s*[:=]\s*("[^"]*"|'[^']*'|[^,;\s]+)`)
	evidenceBearerToken      = regexp.MustCompile(`(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+`)
	evidenceURLUserInfo      = regexp.MustCompile(`://[^/@\s]+@`)
	evidenceURLSecretQuery   = regexp.MustCompile(`(?i)([?&](?:access_token|token|api_key|key|sig|signature)=)[^&#\s]+`)
	evidenceConfiguration    = regexp.MustCompile(`\{[^{}]+\}`)
	evidencePasswordArgument = regexp.MustCompile(`(?i)(/(?:P|Password)\s+)("[^"]*"|'[^']*'|\S+)`)
	evidenceWhitespace       = regexp.MustCompile(`\s+`)
)

func resultEvidenceMessage(result *mcp.CallToolResult, err error) string {
	return redactedEvidenceMessage(result, err, 240)
}

// Lifecycle diagnostics carry port-owner evidence and joined cleanup errors.
func resultEvidenceMessageLimited(err error, limit int) string {
	return redactedEvidenceMessage(nil, err, limit)
}

func redactedEvidenceMessage(result *mcp.CallToolResult, err error, limit int) string {
	message := ""
	if err != nil {
		message = err.Error()
	} else if result == nil {
		message = "backend returned no tool result"
	} else if structured, ok := result.StructuredContent.(map[string]any); ok {
		message, _ = structured["message"].(string)
	}
	if message == "" && result != nil {
		message = resultText(result)
	}
	message = evidenceWhitespace.ReplaceAllString(strings.TrimSpace(message), " ")
	message = evidenceSecretAssignment.ReplaceAllString(message, "$1=[redacted]")
	message = evidencePasswordArgument.ReplaceAllString(message, "${1}[redacted]")
	message = evidenceBearerToken.ReplaceAllString(message, "Bearer [redacted]")
	message = evidenceURLUserInfo.ReplaceAllString(message, "://[redacted]@")
	message = evidenceURLSecretQuery.ReplaceAllString(message, "$1[redacted]")
	message = evidenceConfiguration.ReplaceAllString(message, "[configuration redacted]")
	runes := []rune(message)
	if len(runes) > limit {
		message = string(runes[:limit-3]) + "..."
	}
	return message
}

func resultEvidenceMessageForOutcome(outcome string, result *mcp.CallToolResult, err error) string {
	if outcome != "failed" {
		return ""
	}
	return resultEvidenceMessage(result, err)
}

func (r *runtime) ensureLocked(ctx context.Context) error {
	if r.closed {
		return fmt.Errorf("gateway is closed")
	}
	if r.session != nil {
		return r.restoreDatabaseRuntimeMode(ctx)
	}
	if err := r.enterDatabasePreparationMode(ctx); err != nil {
		return err
	}
	completePhase := r.backendPhase(ctx, "broker-start")
	info, err := r.broker.Ensure(ctx)
	err = completePhase(err)
	if err != nil {
		return err
	}
	if info.URL == "" {
		return fmt.Errorf("backend broker returned an empty URL")
	}
	if err := r.connectLocked(ctx, info); err != nil {
		return err
	}
	return r.restoreDatabaseRuntimeMode(ctx)
}

func (r *runtime) connectLocked(ctx context.Context, info *backendInfo) error {
	r.backend = info
	r.idleActivityUnresolved = false
	if err := validateBackendVersion(r.family, r.catalog.Data.BackendVersions, info.BackendVersion); err != nil {
		return errors.Join(err, r.stopBrokerAfterFailure(ctx))
	}
	if r.family == "vanessa-ui" {
		// A replacement backend brings its own TestClient; the forms of the one
		// this facade used are gone unless the agent closed it.
		if r.testClientPID > 0 && info.TestClientPID != r.testClientPID && !r.testClientClosedByAgent {
			r.testClientReplacedPID = r.testClientPID
		}
		r.testClientState = testClientNotStarted
		r.testClientPID = info.TestClientPID
		r.testClientPort = info.TestClientPort
		if info.TestClientState != "" {
			r.testClientState = info.TestClientState
		}
	}
	completePhase := r.backendPhase(ctx, "mcp-connect")
	client := mcp.NewClient(&mcp.Implementation{Name: "itl-ondemand-mcp", Version: version}, &mcp.ClientOptions{
		Capabilities: &mcp.ClientCapabilities{},
		ProgressNotificationHandler: func(ctx context.Context, req *mcp.ProgressNotificationClientRequest) {
			r.forwardProgress(ctx, req.Params)
		},
		ToolListChangedHandler: func(_ context.Context, _ *mcp.ToolListChangedRequest) {
			// A backend may announce its catalog while Connect still owns r.mu.
			// Notification handlers run on the MCP receive path, so waiting for that
			// mutex here deadlocks Connect and leaves the first tools/call hanging.
			go func() {
				ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
				defer cancel()
				r.revalidate(ctx)
			}()
		},
	})
	r.sessionTransport = &backendHTTPTransport{}
	transport := &mcp.StreamableClientTransport{
		Endpoint: info.URL,
		// RPC contexts own phase deadlines; a fixed transport timeout would
		// truncate explicitly budgeted long 1C calculations.
		HTTPClient: &http.Client{Transport: r.sessionTransport},
		MaxRetries: 2,
	}
	session, err := client.Connect(ctx, transport, nil)
	err = completePhase(err)
	if err != nil {
		return errors.Join(fmt.Errorf("connect backend MCP: %w", err), r.stopBrokerAfterFailure(ctx))
	}
	completePhase = r.backendPhase(ctx, "catalog-verify")
	observed, diff, err := r.waitForCatalog(ctx, session)
	err = completePhase(err)
	if err != nil {
		_ = session.Close()
		return errors.Join(fmt.Errorf("list backend tools: %w", err), r.stopBrokerAfterFailure(ctx))
	}
	if !diff.empty() && len(observed.Tools) == 0 {
		notReady := newCatalogNotReadyError(len(r.catalog.Data.Tools), observed, info, session)
		_ = session.Close()
		return errors.Join(notReady, r.stopBrokerAfterFailure(ctx))
	}
	if !diff.empty() {
		r.mismatch = diff
		_ = session.Close()
		return errors.Join(fmt.Errorf("ITL_ONDEMAND_CATALOG_MISMATCH: added=%v removed=%v changed=%v", diff.Added, diff.Removed, diff.Changed), r.stopBrokerAfterFailure(ctx))
	}
	r.session = session
	r.mismatch = nil
	completePhase = r.backendPhase(ctx, "preflight")
	if err := completePhase(r.preflightVanessa(ctx, session)); err != nil {
		r.session = nil
		_ = session.Close()
		stopErr := r.stopBrokerAfterFailure(ctx)
		r.backend = nil
		return errors.Join(err, stopErr)
	}
	completePhase = r.backendPhase(ctx, "mark-running")
	confirmed, err := r.broker.MarkRunning(ctx, info)
	err = completePhase(err)
	if err != nil {
		r.session = nil
		_ = session.Close()
		stopErr := r.stopBrokerAfterFailure(ctx)
		r.backend = nil
		return errors.Join(fmt.Errorf("confirm backend protocol readiness: %w", err), stopErr)
	}
	info = confirmed
	r.backend = confirmed
	r.logger.Info("ensure backend", "family", r.family, "instanceId", r.instanceID, "stage", "ready")
	return nil
}

func (r *runtime) waitForCatalog(ctx context.Context, session *mcp.ClientSession) (catalogObservation, *catalogDiff, error) {
	started := time.Now()
	deadline := started.Add(r.catalogWait)
	observed := catalogObservation{}
	for {
		actual, err := listAllTools(ctx, session)
		if err != nil {
			return observed, nil, err
		}
		observed.Tools, observed.Elapsed = actual, time.Since(started)
		observed.Polls++
		diff, err := compareTools(r.catalog.Data.Tools, actual)
		if err != nil {
			return observed, nil, err
		}
		if diff.empty() || r.catalogWait <= 0 || !time.Now().Before(deadline) {
			return observed, diff, nil
		}
		timer := time.NewTimer(250 * time.Millisecond)
		select {
		case <-ctx.Done():
			timer.Stop()
			return observed, nil, ctx.Err()
		case <-timer.C:
		}
	}
}

func validateBackendVersion(family string, expected any, actual string) error {
	if expected == nil {
		return nil
	}
	raw, err := json.Marshal(expected)
	if err != nil {
		return err
	}
	versions := map[string]string{}
	if err := json.Unmarshal(raw, &versions); err != nil {
		return fmt.Errorf("decode catalog backend versions: %w", err)
	}
	want := versions["roctup"]
	if family == "vanessa-ui" {
		want = "clientMcp=" + versions["clientMcp"] + ";vaExtension=" + versions["vaExtension"]
		if versions["vanessaAutomation"] != "" || versions["vanessaExt"] != "" {
			want += ";vanessaAutomation=" + versions["vanessaAutomation"] + ";vanessaExt=" + versions["vanessaExt"]
		}
	}
	if want != "" && actual != want {
		return fmt.Errorf("ITL_ONDEMAND_BACKEND_VERSION_MISMATCH: expected %q, actual %q", want, actual)
	}
	return nil
}

func listAllTools(ctx context.Context, session *mcp.ClientSession) ([]*mcp.Tool, error) {
	var tools []*mcp.Tool
	cursor := ""
	for {
		result, err := session.ListTools(ctx, &mcp.ListToolsParams{Cursor: cursor})
		if err != nil {
			return nil, err
		}
		tools = append(tools, result.Tools...)
		if result.NextCursor == "" {
			break
		}
		cursor = result.NextCursor
	}
	sort.Slice(tools, func(i, j int) bool { return tools[i].Name < tools[j].Name })
	return tools, nil
}

func (r *runtime) revalidate(ctx context.Context) {
	r.mu.Lock()
	if r.session == nil {
		r.mu.Unlock()
		return
	}
	session := r.session
	r.mu.Unlock()
	tools, err := listAllTools(ctx, session)
	if err != nil {
		r.logger.Error("revalidate backend catalog", "error", err)
		return
	}
	diff, err := compareTools(r.catalog.Data.Tools, tools)
	if err != nil {
		r.logger.Error("compare backend catalog", "error", err)
		return
	}
	if !diff.empty() {
		r.mu.Lock()
		r.mismatch = diff
		r.mu.Unlock()
		go func() {
			cleanupCtx, cancel := context.WithTimeout(context.Background(), time.Minute)
			defer cancel()
			if err := r.stop(cleanupCtx); err != nil {
				r.logger.Error("stop incompatible backend", "error", err)
			}
		}()
	}
}

func progressTokenKey(token any) string {
	if token == nil {
		return ""
	}
	raw, err := json.Marshal(token)
	if err != nil {
		return fmt.Sprint(token)
	}
	return string(raw)
}

func progressForwardedCount(route *progressRoute) uint64 {
	if route == nil {
		return 0
	}
	return route.forwarded.Load()
}

func (r *runtime) forwardProgress(ctx context.Context, params *mcp.ProgressNotificationParams) {
	key := progressTokenKey(params.ProgressToken)
	if key == "" {
		return
	}
	r.progressMu.Lock()
	route := r.progress[key]
	r.progressMu.Unlock()
	if route != nil {
		route.recordProgress(params)
		forwarded := *params
		forwarded.ProgressToken = route.token
		if route.session.NotifyProgress(ctx, &forwarded) == nil {
			count := route.forwarded.Add(1)
			r.writeProgressEvidence(route, count)
		}
	}
}

func (r *runtime) armIdleLocked() {
	if r.idle <= 0 || r.closed {
		return
	}
	generation := r.generation
	r.idleDeadline = time.Now().Add(r.idle)
	r.timer = time.AfterFunc(r.idle, func() {
		ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
		if err := r.stopIdle(ctx, generation); err != nil {
			r.logger.Error("idle backend cleanup", "error", err)
		}
	})
}

func (r *runtime) stopIdle(ctx context.Context, generation uint64) error {
	// Terminal close and newer calls supersede an armed idle callback. Check
	// that before admission: recovery may have held the mutex past this
	// callback's deadline, and it has no work to admit in the new generation.
	r.mu.Lock()
	superseded := r.closed || r.generation != generation
	r.mu.Unlock()
	if superseded {
		return nil
	}
	unlock, err := r.lockDatabaseCalls(ctx)
	if err != nil {
		r.mu.Lock()
		obsolete := r.closed || r.generation != generation
		r.mu.Unlock()
		if obsolete {
			return nil
		}
		return err
	}
	r.mu.Lock()
	if r.closed || r.backend == nil || r.active > 0 || r.generation != generation {
		r.mu.Unlock()
		unlock()
		return nil
	}
	if time.Now().Before(r.idleDeadline) {
		r.armIdleLocked()
		r.mu.Unlock()
		unlock()
		return nil
	}
	if handled, err := r.tryOwnedIdleStopLocked(ctx); handled {
		if err != nil {
			r.writeEvidenceLocked("idle-cleanup", map[string]any{}, "cleanup-failed", "EXECUTION_GUARD_CLEANUP_UNCONFIRMED", resultEvidenceMessage(nil, err), r.instanceID, r.backend, false, 0)
		}
		r.mu.Unlock()
		unlock()
		return err
	}
	r.mu.Unlock()
	ctx, finish, err := r.beginDatabaseExecutionWithLocalGate(ctx, nil, unlock)
	if err != nil {
		// Another holder kept the base for this callback's admission budget.
		// The idle backend still holds its file infobase: retry after the next
		// idle interval rather than leave it running until the facade exits.
		r.mu.Lock()
		if !r.closed && r.backend != nil && r.active == 0 && r.generation == generation {
			r.armIdleLocked()
			r.logger.Warn("idle backend cleanup deferred", "reason", "database admission", "error", err, "retryAfter", r.idle)
		}
		r.mu.Unlock()
		return err
	}
	r.mu.Lock()
	if r.closed || r.backend == nil || r.active > 0 || r.generation != generation {
		r.mu.Unlock()
		return finish("succeeded", "")
	}
	r.stopping = true
	err = r.stopDatabaseBackendLocked(ctx, false)
	r.stopping = false
	if err != nil {
		r.armIdleLocked()
		r.writeEvidenceLocked("idle-cleanup", map[string]any{}, "cleanup-failed", "EXECUTION_GUARD_CLEANUP_UNCONFIRMED", resultEvidenceMessage(nil, err), r.instanceID, r.backend, false, 0)
		r.mu.Unlock()
		_ = finish("failed", err.Error())
		return err
	}
	if r.session != nil {
		_ = r.session.Close()
		r.clearProgress(r.session)
		r.session = nil
	}
	r.backend = nil
	r.timer = nil
	r.logger.Info("idle backend cleanup completed", "lastCallCompletedAt", r.lastCallCompleted, "reason", "idle")
	r.mu.Unlock()
	return finish("succeeded", "")
}

func (r *runtime) stop(ctx context.Context) error {
	return r.stopWithMeta(ctx, nil)
}

func (r *runtime) stopWithMeta(ctx context.Context, meta mcp.Meta) error {
	unlock, err := r.lockDatabaseCalls(ctx)
	if err != nil {
		return err
	}
	return r.stopWithLocalGate(ctx, meta, unlock)
}

func (r *runtime) stopWithLocalGate(ctx context.Context, meta mcp.Meta, unlock func()) error {
	r.mu.Lock()
	if handled, err := r.tryOwnedIdleStopLocked(ctx); handled {
		r.mu.Unlock()
		unlock()
		return err
	}
	r.mu.Unlock()
	ctx, finish, err := r.beginDatabaseExecutionWithLocalGate(ctx, meta, unlock)
	if err != nil {
		return err
	}
	r.mu.Lock()
	if r.timer != nil {
		r.timer.Stop()
		r.timer = nil
	}
	if err := r.stopDatabaseBackendLocked(ctx, true); err != nil {
		r.mu.Unlock()
		return errors.Join(err, finish("failed", err.Error()))
	}
	r.mu.Unlock()
	return finish("succeeded", "")
}

func (r *runtime) validateManagedVanessaRequest(arguments any, toolName string) *mcp.CallToolResult {
	if r.family != "vanessa-ui" || r.backend == nil {
		return nil
	}
	args, _ := arguments.(map[string]any)
	if classifyVanessaTool(toolName, arguments) == vanessaToolConnect {
		profile, _ := args["profileName"].(string)
		if profile != r.backend.TestClientProfile {
			return toolError("ITL_VANESSA_MANAGED_PROFILE_REQUIRED", toolName+" must use profileName=\""+r.backend.TestClientProfile+"\"", map[string]any{"profileName": r.backend.TestClientProfile, "testClientPort": r.backend.TestClientPort})
		}
	}
	if toolName == "manage_test_client_profiles" {
		action, _ := args["action"].(string)
		name, _ := args["name"].(string)
		if (action == "add" || action == "edit") && name == r.backend.TestClientProfile {
			return toolError("ITL_VANESSA_MANAGED_PROFILE_REQUIRED", "the itl-ondemand profile is managed by the gateway", map[string]any{"profileName": r.backend.TestClientProfile})
		}
	}
	return nil
}

const (
	vanessaToolUnknown       = ""
	vanessaToolEditorManager = "editor-manager"
	vanessaToolRuntime       = "testclient-runtime"
	vanessaToolConnect       = "testclient-connect"
	vanessaToolDisconnect    = "testclient-disconnect"
)

func classifyVanessaTool(name string, arguments ...any) string {
	if name == "manage_test_client" {
		if len(arguments) == 0 {
			return vanessaToolUnknown
		}
		args, _ := arguments[0].(map[string]any)
		action, _ := args["action"].(string)
		switch action {
		case "connect":
			return vanessaToolConnect
		case "disconnect":
			return vanessaToolDisconnect
		default:
			return vanessaToolUnknown
		}
	}
	switch name {
	case "execute_feature_step",
		"execute_form_actions",
		"get_active_window_data",
		"get_extension_list",
		"get_form_analysis",
		"get_form_element_data",
		"get_object_attributes",
		"get_window_list_testclient",
		"manage_command_interface",
		"manage_form_elements",
		"run_scenario",
		"save_table_document_to_file",
		"user_actions_recording",
		"window_management":
		return vanessaToolRuntime
	case "connect_test_client":
		return vanessaToolConnect
	case "close_test_client":
		return vanessaToolDisconnect
	case "check_syntax",
		"frequently_used_steps",
		"get_data_from_knowledge_base",
		"get_editor_state",
		"get_environment_data",
		"get_info_about_line_scenario",
		"get_table_data",
		"get_test_results",
		"get_VanessaAutomation_state",
		"get_vanessa_automation_state",
		"get_window_list_os",
		"get_window_screenshot_os",
		"infobase_info",
		"load_features",
		"manage_breakpoints",
		"manage_test_client_profiles",
		"manage_variables",
		"open_feature_file",
		"search_for_steps_by_keywords",
		"select_scenario",
		"select_step",
		"stop_scenario",
		"voice_notification":
		return vanessaToolEditorManager
	default:
		return vanessaToolUnknown
	}
}

func vanessaToolRequiresTestClient(name string) bool {
	return classifyVanessaTool(name) == vanessaToolRuntime
}

func (r *runtime) managedTestClientConnectParams(profile string) *mcp.CallToolParams {
	arguments := map[string]any{"profileName": profile}
	if r.catalog.tool("manage_test_client") != nil {
		arguments["action"] = "connect"
		return &mcp.CallToolParams{Name: "manage_test_client", Arguments: arguments}
	}
	return &mcp.CallToolParams{Name: "connect_test_client", Arguments: arguments}
}

func (r *runtime) preflightVanessaTestClientLocked(ctx context.Context, toolName string, arguments any) *mcp.CallToolResult {
	if r.family != "vanessa-ui" || r.backend == nil {
		return nil
	}
	class := classifyVanessaTool(toolName, arguments)
	if class == vanessaToolUnknown {
		return toolError("ITL_VANESSA_TOOL_CLASSIFICATION_MISSING", "Vanessa tool has no reviewed TestClient lifecycle classification", map[string]any{
			"tool": toolName, "action": "classify-tool-before-forwarding",
		})
	}
	needsProcess := class == vanessaToolConnect || class == vanessaToolRuntime
	if !needsProcess {
		return nil
	}
	info, err := r.broker.EnsureTestClient(ctx)
	if err != nil {
		code := "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED"
		if strings.Contains(err.Error(), "ITL_VANESSA_LICENSE_LIMIT") {
			code = "ITL_VANESSA_LICENSE_LIMIT"
		} else if strings.Contains(err.Error(), "ITL_VANESSA_LICENSE_PREFLIGHT_UNAVAILABLE") {
			code = "ITL_VANESSA_LICENSE_PREFLIGHT_UNAVAILABLE"
		}
		state := r.testClientState
		if state == "" {
			state = testClientNotStarted
		}
		r.setTestClientStateLocked(state, toolName, code, err.Error())
		return toolError(code, "TestClient process preflight failed", map[string]any{
			"tool": toolName, "cause": err.Error(),
			"action": "stop-an-owned-testclient-or-review-license-capacity",
		})
	}
	r.applyTestClientBackendInfoLocked(info, toolName)
	if r.testClientReplacedPID > 0 && vanessaToolNeedsLiveUIState(toolName, arguments) {
		previous := r.testClientReplacedPID
		r.testClientReplacedPID = 0
		return toolError("ITL_VANESSA_TESTCLIENT_REPLACED",
			fmt.Sprintf("The TestClient was replaced since the previous call (PID %d exited; the new TestClient is PID %d): its open forms and unsaved UI state are gone, so this call was not sent. Recreate the needed state with one self-contained run_scenario (mode all or reloadAndRun) that opens, enters and asserts, then continue.", previous, r.testClientPID),
			map[string]any{
				"tool": toolName, "previousTestClientPid": previous, "testClientPid": r.testClientPID,
				"callOutcome": "not-started", "automaticRetryPerformed": false, "action": "rerun-self-contained-scenario",
			})
	}
	if class == vanessaToolConnect {
		return nil
	}

	if r.testClientState == testClientManagerConnected {
		switch state := probeTestClientConnection(ctx, r.session); state {
		case testClientManagerConnected:
			return nil
		case testClientDisconnected:
			r.setTestClientStateLocked(testClientDisconnected, toolName, "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", "connection probe reported no logical connection")
		default:
			r.setTestClientStateLocked(testClientConnectionFailed, toolName, "ITL_VANESSA_TESTCLIENT_CONNECTION_STATE_UNAVAILABLE", "connection probe returned no positive or negative state")
		}
	}

	connectResult, connectErr := r.callUpstream(ctx, r.session, r.managedTestClientConnectParams(r.backend.TestClientProfile))
	if connectErr != nil {
		r.setTestClientStateLocked(testClientConnectionFailed, toolName, "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", connectErr.Error())
		return toolError("ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", "automatic TestClient connection failed", map[string]any{
			"tool": toolName, "cause": connectErr.Error(), "action": "review-testclient-log-and-retry",
		})
	}
	code := toolResultCode(connectResult)
	if code == "" {
		r.setTestClientStateLocked(testClientManagerConnected, toolName, "ITL_OK", "automatic connection postcondition proved")
		return nil
	}
	r.setTestClientStateLocked(testClientConnectionFailed, toolName, code, resultText(connectResult))
	if code == "ITL_VANESSA_TESTCLIENT_CONNECTION_STATE_UNAVAILABLE" {
		return connectResult
	}
	return toolError("ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", "automatic TestClient connection did not establish a logical manager connection", map[string]any{
		"tool": toolName, "causeCode": code, "action": "review-testclient-log-and-retry",
	})
}

func (r *runtime) applyTestClientBackendInfoLocked(info *backendInfo, toolName string) {
	if r.backend != nil && info != nil && len(info.NativeLaunchProof) > 0 {
		r.backend.NativeLaunchProof = append(json.RawMessage(nil), info.NativeLaunchProof...)
	}
	if info == nil {
		return
	}
	previousPID := r.testClientPID
	// A client this facade already used is gone and the agent did not close it:
	// its forms and unsaved UI state are lost (PM5 2026-11-16/17).
	if previousPID > 0 && info.TestClientPID > 0 && info.TestClientPID != previousPID && !r.testClientClosedByAgent {
		r.testClientReplacedPID = previousPID
	}
	if info.TestClientPID != previousPID {
		r.testClientClosedByAgent = false
	}
	if info.PreviousTestClientState == testClientExited && info.PreviousTestClientPID > 0 {
		r.testClientPID = info.PreviousTestClientPID
		r.setTestClientStateLocked(testClientExited, toolName, "ITL_VANESSA_TESTCLIENT_EXITED", "previous owned TestClient process exited")
	}
	r.backend.TestClientPID = info.TestClientPID
	r.backend.TestClientPort = info.TestClientPort
	r.backend.TestClientState = info.TestClientState
	r.testClientPID = info.TestClientPID
	r.testClientPort = info.TestClientPort
	if !info.TestClientReused || previousPID != info.TestClientPID {
		r.setTestClientStateLocked(testClientProcessStarted, toolName, "ITL_OK", "owned TestClient process started")
	}
	if r.testClientState != testClientManagerConnected || previousPID != info.TestClientPID {
		r.setTestClientStateLocked(testClientPortReady, toolName, "ITL_OK", "owned TestClient port ready")
	}
}

func (r *runtime) applyVanessaTestClientResultLocked(toolName string, arguments any, result *mcp.CallToolResult) {
	if r.family != "vanessa-ui" || result == nil {
		return
	}
	code := toolResultCode(result)
	switch classifyVanessaTool(toolName, arguments) {
	case vanessaToolConnect:
		if code == "" {
			r.testClientClosedByAgent = false
			r.setTestClientStateLocked(testClientManagerConnected, toolName, "ITL_OK", "connection postcondition proved")
		} else {
			r.setTestClientStateLocked(testClientConnectionFailed, toolName, code, resultText(result))
		}
	case vanessaToolDisconnect:
		if code == "" {
			r.testClientClosedByAgent = true
			r.setTestClientStateLocked(testClientDisconnected, toolName, "ITL_OK", "manager disconnected from TestClient")
		}
	default:
		if code == "ITL_VANESSA_TESTCLIENT_NOT_CONNECTED" {
			r.setTestClientStateLocked(testClientDisconnected, toolName, code, resultText(result))
		}
	}
}

func (r *runtime) attachVanessaTestClientMetaLocked(result *mcp.CallToolResult) {
	if r.family != "vanessa-ui" || result == nil {
		return
	}
	if result.Meta == nil {
		result.Meta = mcp.Meta{}
	}
	result.Meta["itlTestClient"] = map[string]any{
		"state": r.testClientState, "pid": r.testClientPID, "port": r.testClientPort,
	}
}

func (r *runtime) setTestClientStateLocked(state, toolName, code, message string) {
	if r.family != "vanessa-ui" || state == "" {
		return
	}
	r.testClientState = state
	r.logger.Info("TestClient lifecycle", "family", r.family, "instanceId", r.instanceID,
		"state", state, "pid", r.testClientPID, "port", r.testClientPort, "tool", toolName, "code", code)
	directory := filepath.Join(r.projectRoot, ".agent-1c", "mcp", "ondemand", r.family)
	if err := os.MkdirAll(directory, 0o755); err != nil {
		r.logger.Error("create TestClient lifecycle directory", "error", err)
		return
	}
	entry := map[string]any{
		"schemaVersion": 1, "family": r.family, "instanceId": r.instanceID,
		"state": state, "pid": r.testClientPID, "port": r.testClientPort,
		"tool": toolName, "code": code, "message": message,
		"recordedAt": time.Now().UTC().Format(time.RFC3339Nano),
	}
	raw, _ := json.Marshal(entry)
	path := filepath.Join(directory, r.instanceID+".testclient-lifecycle.jsonl")
	file, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err == nil {
		_, _ = file.Write(append(raw, '\n'))
		_ = file.Close()
	}
}

func (r *runtime) preflightVanessa(ctx context.Context, session *mcp.ClientSession) error {
	if r.family != "vanessa-ui" {
		return nil
	}
	result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "get_environment_data", Arguments: map[string]any{}})
	if err != nil {
		return fmt.Errorf("ITL_VANESSA_EXT_NOT_READY: environment preflight failed: %w", err)
	}
	if result == nil || result.IsError || !confirmsVanessaExt(resultText(result)) {
		return fmt.Errorf("ITL_VANESSA_EXT_NOT_READY: get_environment_data did not confirm VanessaExt")
	}
	return nil
}

func confirmsVanessaExt(text string) bool {
	for _, line := range strings.Split(strings.ToLower(text), "\n") {
		if !strings.Contains(line, "vanessaext") {
			continue
		}
		if strings.Contains(line, "ложь") || strings.Contains(line, "false") || strings.Contains(line, "не установлен") || strings.Contains(line, "not installed") {
			return false
		}
		if strings.Contains(line, "истина") || strings.Contains(line, "true") || strings.Contains(line, "установлен") || strings.Contains(line, "enabled") || strings.HasSuffix(strings.TrimSpace(line), ": да") {
			return true
		}
	}
	return false
}

func (r *runtime) validateVanessaResult(ctx context.Context, name string, arguments any, result *mcp.CallToolResult, session *mcp.ClientSession) *mcp.CallToolResult {
	if r.family != "vanessa-ui" {
		return result
	}
	if vanessaToolRequiresTestClient(name) && reportsTestClientDisconnected(resultText(result)) {
		return toolError("ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", "Vanessa manager is not logically connected to TestClient", map[string]any{"tool": name})
	}
	if marker := vanessaSemanticFailureMarker(name, resultText(result)); marker != "" {
		return toolError("ITL_VANESSA_TOOL_RESULT_FAILED", "Vanessa returned a runtime/editor failure", map[string]any{"tool": name, "marker": marker})
	}
	if failed := vanessaStepOutcomeFailure(name, resultText(result)); failed != nil {
		return failed
	}
	if classifyVanessaTool(name, arguments) != vanessaToolConnect {
		return result
	}
	text := strings.ToLower(resultText(result))
	if strings.Contains(text, "безопасн") && strings.Contains(text, "запрещ") {
		return toolError("ITL_VANESSA_UNSAFE_ACTION_PROTECTION", resultText(result), nil)
	}
	if strings.Contains(text, "не удалось подключить") || strings.Contains(text, "failed to connect") {
		return toolError("ITL_VANESSA_TESTCLIENT_CONNECT_FAILED", resultText(result), nil)
	}
	post, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "get_window_list_testclient", Arguments: map[string]any{}})
	if err != nil || post == nil || post.IsError {
		message := "TestClient connection postcondition failed"
		if err != nil {
			message += ": " + err.Error()
		} else if post != nil {
			message += ": " + resultText(post)
		}
		return toolError("ITL_VANESSA_TESTCLIENT_CONNECT_FAILED", message, nil)
	}
	switch state := classifyTestClientConnectionProof(post); state {
	case testClientManagerConnected:
		return result
	case testClientDisconnected:
		return toolError("ITL_VANESSA_TESTCLIENT_NOT_CONNECTED", "TestClient connection postcondition reported no logical manager connection", nil)
	default:
		return toolError(
			"ITL_VANESSA_TESTCLIENT_CONNECTION_STATE_UNAVAILABLE",
			"upstream backend returned no proof of logical TestClient connection",
			map[string]any{
				"upstreamGap": "Vanessa UI MCP needs an explicit machine-readable TestClient connection-state contract",
				"action":      "do-not-run-testclient-dependent-tool",
			},
		)
	}
}

func probeTestClientConnection(ctx context.Context, session *mcp.ClientSession) string {
	if session == nil {
		return testClientDisconnected
	}
	result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "get_window_list_testclient", Arguments: map[string]any{}})
	if err != nil || result == nil || result.IsError {
		return testClientDisconnected
	}
	return classifyTestClientConnectionProof(result)
}

func classifyTestClientConnectionProof(result *mcp.CallToolResult) string {
	text := strings.TrimSpace(strings.ToLower(resultText(result)))
	if reportsTestClientDisconnected(text) {
		return testClientDisconnected
	}
	if text == "" || strings.Contains(text, "окна не найдены") || strings.Contains(text, "no windows") {
		return testClientConnectionFailed
	}
	for _, marker := range []string{"окно", "окон", "window", "заголовок", "caption"} {
		if strings.Contains(text, marker) {
			return testClientManagerConnected
		}
	}
	return testClientConnectionFailed
}

func reportsTestClientDisconnected(text string) bool {
	normalized := strings.ToLower(text)
	for _, marker := range []string{
		"testclient не подключ",
		"клиент тестирования не подключ",
		"test client is not connected",
		"testclient is not connected",
		"нет соединения",
		"no connection",
	} {
		if strings.Contains(normalized, marker) {
			return true
		}
	}
	return false
}

func vanessaSemanticFailureMarker(name, text string) string {
	if !isVanessaAuthoringTool(name) {
		return ""
	}
	// A run that reached Vanessa's own scenario report returns that report: its
	// failed step quotes any platform or product error, including the markers
	// below (PM5 2026-11-17: a product error in a cell check became a tool
	// failure and the failed step was lost).
	if (name == "run_scenario" || name == "get_test_results") && reportsVanessaScenarioResult(text) {
		return ""
	}
	normalized := strings.ToLower(text)
	markers := []string{
		"ошибка при вызове конструктора (файл)",
		"значение не является значением объектного типа",
		"ошибка доступа к редактору",
		"internal error:",
		"внутренняя ошибка",
	}
	for _, marker := range markers {
		if strings.Contains(normalized, marker) {
			return marker
		}
	}
	return ""
}

// Vanessa itl-r17 answers a failed or unproven execute_feature_step through a
// successful MCP completion that starts with one of these codes: a JSON-RPC
// error would make this facade stop the backend and its TestClient after an
// ordinary failed step. The step ran, so the error is not a pre-action rejection.
func vanessaStepOutcomeFailure(name, text string) *mcp.CallToolResult {
	if name != "execute_feature_step" {
		return nil
	}
	trimmed := strings.TrimSpace(text)
	for _, code := range []string{"ITL_VANESSA_STEP_FAILED", "ITL_VANESSA_STEP_NOT_PROVEN"} {
		if rest, ok := strings.CutPrefix(trimmed, code+":"); ok {
			return toolError(code, strings.TrimSpace(rest), map[string]any{
				"tool": name, "stepExecuted": true, "automaticRetryPerformed": false,
				"action": "fix-the-step-or-product-and-repeat",
			})
		}
	}
	return nil
}

func isVanessaAuthoringTool(name string) bool {
	switch name {
	case "search_for_steps_by_keywords", "open_feature_file", "check_syntax", "get_info_about_line_scenario", "run_scenario", "get_test_results", "get_editor_state", "load_features":
		return true
	default:
		return false
	}
}

func resultText(result *mcp.CallToolResult) string {
	if result == nil {
		return ""
	}
	var parts []string
	for _, content := range result.Content {
		if item, ok := content.(*mcp.TextContent); ok {
			parts = append(parts, item.Text)
		}
	}
	return strings.Join(parts, "\n")
}

func (r *runtime) close(ctx context.Context) error {
	defer func() {
		// EOF is terminal even if native cleanup cannot be proven. Close our
		// HTTP session and private pipe without reporting database release.
		// Retain backend/native evidence for recovery, and do not hold r.mu
		// while the MCP transport waits for its reader to finish.
		r.mu.Lock()
		session, owner := r.session, r.executionOwner
		if session != nil {
			r.clearProgress(session)
			r.session = nil
		}
		if r.timer != nil {
			r.timer.Stop()
			r.timer = nil
		}
		r.mu.Unlock()
		if session != nil {
			_ = session.Close()
		}
		if owner != nil {
			_ = owner.Close()
		}
	}()
	return r.stopOwnedRuntime(ctx)
}

// Terminal stop. The owned stop already retries transient failures; an
// unconfirmed stop leaves the registration for the lifecycle drain or repair.
func (r *runtime) stopOwnedRuntime(ctx context.Context) error {
	r.mu.Lock()
	r.closed = true
	r.mu.Unlock()
	if err := r.stop(ctx); err != nil {
		return fmt.Errorf("cleanup owned backend: %w", err)
	}
	return nil
}

func (r *runtime) writeEvidenceLocked(toolName string, arguments any, outcome, resultCode, resultMessage, instanceID string, backend *backendInfo, progressTokenProvided bool, progressNotificationsForwarded uint64, progressID ...string) {
	if r.suppressEvidence {
		return
	}
	if r.catalog == nil {
		return
	}
	if backend == nil {
		// Lifecycle failures happen before or after a backend exists.
		backend = &backendInfo{}
	}
	argumentsRaw, _ := json.Marshal(arguments)
	argumentsHash := sha256.Sum256(argumentsRaw)
	featurePath, featureSHA, scenarioLine := r.authoringEvidenceContextLocked(toolName, arguments, outcome)
	logPath := ""
	if outcome == "failed" || outcome == "cleanup-failed" {
		logPath = backend.LogPath
	}
	entry := map[string]any{
		"schemaVersion": 3, "family": r.family, "instanceId": instanceID,
		"backendVersion": backend.BackendVersion, "catalogSha256": r.catalog.SHA256,
		"tool": toolName, "outcome": outcome, "resultCode": resultCode,
		"resultMessage": resultMessage, "logPath": logPath,
		"argumentsSha256": fmt.Sprintf("%x", argumentsHash[:]),
		"featurePath":     featurePath, "featureSha256": featureSHA, "scenarioLine": scenarioLine,
		"progressTokenProvided": progressTokenProvided, "progressNotificationsForwarded": progressNotificationsForwarded,
		"recordedAt": time.Now().UTC().Format(time.RFC3339Nano),
	}
	if len(progressID) > 0 && progressID[0] != "" {
		entry["progressEvidenceId"] = progressID[0]
		entry["progressCountScope"] = "snapshot-at-outcome; complete events in instance.progress.jsonl"
	}
	// Finalization may already have released the local gate. Its captured
	// execution must not be replaced by a newer call's owner in the evidence.
	if len(progressID) > 1 {
		entry["executionId"] = progressID[1]
	} else if r.executionOwner != nil {
		entry["executionId"] = r.executionOwner.Proof.ID
	}
	r.appendEvidenceLocked(instanceID, entry)
}

func (r *runtime) appendEvidenceLocked(instanceID string, entry map[string]any) {
	directory := filepath.Join(r.projectRoot, ".agent-1c", "mcp", "ondemand", r.family)
	if err := os.MkdirAll(directory, 0o755); err != nil {
		r.logger.Error("create evidence directory", "error", err)
		return
	}
	raw, _ := json.Marshal(entry)
	path := filepath.Join(directory, instanceID+".evidence.jsonl")
	file, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err == nil {
		_, _ = file.Write(append(raw, '\n'))
		_ = file.Close()
	}
}

var lifecyclePhasePattern = regexp.MustCompile(`phase=([a-z-]+)`)

const lifecycleEvidenceMessageLimit = 2000

// Start, mark-running, stop and recovery failures are recorded for the
// instance even when no backend was established. phase is the failed backend
// phase when known, otherwise the lifecycle step.
func (r *runtime) writeLifecycleEvidenceLocked(toolName, step, code string, failure error) {
	if r.suppressEvidence || r.catalog == nil || failure == nil {
		return
	}
	phase := step
	if match := lifecyclePhasePattern.FindStringSubmatch(failure.Error()); match != nil {
		phase = match[1]
	}
	message := resultEvidenceMessageLimited(failure, lifecycleEvidenceMessageLimit)
	entry := map[string]any{
		"schemaVersion": 3, "family": r.family, "instanceId": r.instanceID,
		"catalogSha256": r.catalog.SHA256, "tool": toolName, "outcome": "failed",
		"lifecycleStep": step, "phase": phase, "resultCode": code, "resultMessage": message,
		"recordedAt": time.Now().UTC().Format(time.RFC3339Nano),
	}
	if r.backend != nil {
		entry["backendVersion"], entry["logPath"] = r.backend.BackendVersion, r.backend.LogPath
	}
	if details := catalogNotReadyDetails(failure); details != nil {
		// The failed backend is already stopped and forgotten here.
		entry["backendVersion"], entry["logPath"] = details["backendVersion"], details["logPath"]
		entry["phase"], entry["catalogReadiness"] = "catalog-verify", details
	}
	if r.executionOwner != nil {
		entry["executionId"] = r.executionOwner.Proof.ID
	}
	r.appendEvidenceLocked(r.instanceID, entry)
}

func (r *runtime) authoringEvidenceContextLocked(toolName string, arguments any, outcome string) (string, string, int) {
	if r.family != "vanessa-ui" || !isVanessaAuthoringTool(toolName) {
		return "", "", 0
	}
	if toolName == "search_for_steps_by_keywords" {
		return "", "", 0
	}
	args, _ := arguments.(map[string]any)
	pathValue, _ := args["filePath"].(string)
	if pathValue == "" && toolName == "load_features" {
		pathValue, _ = args["path"].(string)
	}
	featurePath := r.projectRelativeFeature(pathValue)
	if featurePath == "" {
		featurePath = r.authoringFeature
	}
	line := integerArgument(args["lineNumber"])
	if line == 0 {
		line = r.authoringLine
	}
	if outcome == "passed" {
		if featurePath != "" && toolName != "search_for_steps_by_keywords" {
			r.authoringFeature = featurePath
		}
		if line > 0 && (toolName == "get_info_about_line_scenario" || toolName == "run_scenario") {
			r.authoringLine = line
		}
	}
	featureSHA := ""
	if featurePath != "" {
		if raw, err := os.ReadFile(filepath.Join(r.projectRoot, filepath.FromSlash(featurePath))); err == nil {
			hash := sha256.Sum256(raw)
			featureSHA = fmt.Sprintf("%x", hash[:])
		}
	}
	return featurePath, featureSHA, line
}

func (r *runtime) projectRelativeFeature(value string) string {
	if strings.TrimSpace(value) == "" {
		return ""
	}
	full := value
	if !filepath.IsAbs(full) {
		full = filepath.Join(r.projectRoot, full)
	}
	abs, err := filepath.Abs(full)
	if err != nil || !strings.EqualFold(filepath.Ext(abs), ".feature") {
		return ""
	}
	relative, err := filepath.Rel(r.projectRoot, abs)
	if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
		return ""
	}
	return filepath.ToSlash(relative)
}

func integerArgument(value any) int {
	switch typed := value.(type) {
	case float64:
		return int(typed)
	case int:
		return typed
	case int64:
		return int(typed)
	case json.Number:
		parsed, _ := typed.Int64()
		return int(parsed)
	default:
		return 0
	}
}

func toolError(code, message string, details any) *mcp.CallToolResult {
	structured := map[string]any{"code": code, "message": message}
	if details != nil {
		structured["details"] = details
	}
	return &mcp.CallToolResult{
		IsError:           true,
		Content:           []mcp.Content{&mcp.TextContent{Text: code + ": " + message}},
		StructuredContent: structured,
	}
}
