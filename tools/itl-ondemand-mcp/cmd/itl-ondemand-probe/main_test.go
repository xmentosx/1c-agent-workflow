package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestWaitForStateCountRetriesTransientStateReadFailure(t *testing.T) {
	calls := 0
	states, err := waitForStateCountWithReader("runtime", 0, time.Second, func(string) ([]runtimeState, error) {
		calls++
		if calls == 1 {
			return nil, errors.New("sharing violation")
		}
		return []runtimeState{}, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if calls != 2 || len(states) != 0 {
		t.Fatalf("calls=%d states=%#v", calls, states)
	}
}

func TestFacadeTerminationBudgetOutlivesOwnedCleanup(t *testing.T) {
	if facadeTerminateDuration-facadeCleanupTimeout < 30*time.Second {
		t.Fatalf("facade termination budget %s must outlive owned cleanup budget %s by at least 30s", facadeTerminateDuration, facadeCleanupTimeout)
	}
	command := facadeCommand("itl-ondemand-mcp.exe", "vanessa-ui", `D:\Git\project`, `D:\Git\catalog.json`, `D:\Git\agent-1c.ps1`, 5*time.Second)
	joined := strings.Join(command.Args, " ")
	if !strings.Contains(joined, "--cleanup-timeout "+facadeCleanupTimeout.String()) {
		t.Fatalf("facade command does not bind the owned cleanup budget: %s", joined)
	}
}

func TestVanessaSmokeProbeTimeoutCoversMultiSessionWorkflow(t *testing.T) {
	if got := probeTimeout(false); got != 10*time.Minute {
		t.Fatalf("ordinary probe timeout=%s, want 10m", got)
	}
	if got := probeTimeout(true); got < 20*time.Minute {
		t.Fatalf("Vanessa smoke probe timeout=%s, must cover multiple sequential facade sessions", got)
	}
}

func TestOwnedExitMeasurementExcludesOnlyProvenExecutionGuardWait(t *testing.T) {
	log := []byte("unrelated output\n" +
		`{"msg":"waiting for database execution","waitSeconds":0}` + "\n" +
		`{"msg":"waiting for database execution","waitSeconds":52.25}` + "\n")
	guard, err := executionGuardWait(log)
	if err != nil || guard != 52250*time.Millisecond {
		t.Fatalf("guard=%s err=%v", guard, err)
	}
	exit, err := effectiveExitWait(60*time.Second, guard)
	if err != nil || exit != 7750*time.Millisecond {
		t.Fatalf("exit=%s err=%v", exit, err)
	}
	withoutProof, err := effectiveExitWait(60*time.Second, 0)
	if err != nil || withoutProof <= 15*time.Second {
		t.Fatalf("unproven 60s close was hidden: exit=%s err=%v", withoutProof, err)
	}
	if _, err := effectiveExitWait(time.Second, 2*time.Second); err == nil {
		t.Fatal("guard wait longer than close was accepted")
	}
	if _, err := executionGuardWait([]byte(`{"msg":"waiting for database execution","waitSeconds":-1}`)); err == nil {
		t.Fatal("invalid guard evidence was accepted")
	}
}

func TestFirstOSWindowTitleUsesVanessaListResult(t *testing.T) {
	result := &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: "Для снятия скриншотов найдено 1 окон:\n  -dev_test / 1С:Предприятие"}}}
	if got := firstOSWindowTitle(result); got != "dev_test / 1С:Предприятие" {
		t.Fatalf("title=%q", got)
	}
}

func TestCallWithFacadeHandoffReleasesPreviousBeforeQueuedCallContinues(t *testing.T) {
	released := make(chan struct{})
	session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult {
		<-released
		return successfulProbeResult(name)
	})
	releaseCalls := 0
	result, handedOff, err := callWithFacadeHandoff(context.Background(), session, func() error {
		releaseCalls++
		close(released)
		return nil
	}, "get_vanessa_automation_state", map[string]any{}, 10*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	if !handedOff || releaseCalls != 1 || result == nil || result.IsError {
		t.Fatalf("handedOff=%v releaseCalls=%d result=%#v", handedOff, releaseCalls, result)
	}
}

func TestCallWithFacadeHandoffKeepsPreviousWhenCallIsReady(t *testing.T) {
	session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult {
		return successfulProbeResult(name)
	})
	releaseCalls := 0
	result, handedOff, err := callWithFacadeHandoff(context.Background(), session, func() error {
		releaseCalls++
		return nil
	}, "get_vanessa_automation_state", map[string]any{}, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if handedOff || releaseCalls != 0 || result == nil || result.IsError {
		t.Fatalf("handedOff=%v releaseCalls=%d result=%#v", handedOff, releaseCalls, result)
	}
}

func TestValidateInstanceHistoryAllowsReleasedVanessaResourcesToBeReused(t *testing.T) {
	states := []runtimeState{
		{InstanceID: "first", PID: 101, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
		{InstanceID: "second", PID: 202, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
	}
	if err := validateInstanceHistory("vanessa-ui", states, true); err != nil {
		t.Fatal(err)
	}
}

func TestValidateInstanceHistoryRejectsConcurrentPortReuse(t *testing.T) {
	states := []runtimeState{
		{InstanceID: "first", PID: 101, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
		{InstanceID: "second", PID: 202, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48153},
	}
	if err := validateInstanceHistory("vanessa-ui", states, false); err == nil {
		t.Fatal("concurrent runtime port reuse was accepted")
	}

	states[1].Port = 9875
	states[1].TestClientPort = 48152
	if err := validateInstanceHistory("vanessa-ui", states, false); err == nil {
		t.Fatal("concurrent TestClient port reuse was accepted")
	}
}

func TestValidateInstanceHistoryRejectsDuplicateRuntimeIdentityAfterHandoff(t *testing.T) {
	states := []runtimeState{
		{InstanceID: "same", PID: 101, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
		{InstanceID: "same", PID: 202, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
	}
	if err := validateInstanceHistory("vanessa-ui", states, true); err == nil {
		t.Fatal("duplicate runtime instance ID was accepted")
	}

	states[1].InstanceID = "second"
	states[1].PID = 101
	if err := validateInstanceHistory("vanessa-ui", states, true); err == nil {
		t.Fatal("duplicate runtime PID was accepted")
	}
}

func TestValidateInstanceHistoryRejectsInvalidVanessaManagedFields(t *testing.T) {
	state := runtimeState{InstanceID: "first", PID: 101, Port: 9874, TestClientProfile: "custom", TestClientPort: 48152}
	if err := validateInstanceHistory("vanessa-ui", []runtimeState{state}, true); err == nil {
		t.Fatal("unexpected TestClient profile was accepted")
	}

	state.TestClientProfile = "itl-ondemand"
	state.TestClientPort = 0
	if err := validateInstanceHistory("vanessa-ui", []runtimeState{state}, true); err == nil {
		t.Fatal("non-positive TestClient port was accepted")
	}

	states := []runtimeState{
		{InstanceID: "first", PID: 101, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPID: 202, TestClientPort: 48152},
		{InstanceID: "second", PID: 202, Port: 9874, TestClientProfile: "itl-ondemand", TestClientPort: 48152},
	}
	if err := validateInstanceHistory("vanessa-ui", states, true); err == nil {
		t.Fatal("TestClient PID colliding with a later runtime PID was accepted")
	}
}

func newProbeGatewaySession(t *testing.T, handler func(string, map[string]any) *mcp.CallToolResult) *mcp.ClientSession {
	t.Helper()
	server := mcp.NewServer(&mcp.Implementation{Name: "fake-gateway", Version: "1"}, nil)
	server.AddTool(&mcp.Tool{
		Name: gatewayCallTool,
		InputSchema: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"name":          map[string]any{"type": "string"},
				"arguments":     map[string]any{"type": "object", "additionalProperties": true},
				"argumentsJson": map[string]any{"type": "string"},
			},
			"required": []string{"name"},
		},
	}, func(_ context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		var call struct {
			Name          string         `json:"name"`
			Arguments     map[string]any `json:"arguments"`
			ArgumentsJSON string         `json:"argumentsJson"`
		}
		if err := json.Unmarshal(req.Params.Arguments, &call); err != nil {
			t.Fatalf("decode gateway call: %v", err)
		}
		if call.ArgumentsJSON != "" {
			if call.Arguments != nil {
				t.Fatal("probe sent both arguments forms")
			}
			if err := json.Unmarshal([]byte(call.ArgumentsJSON), &call.Arguments); err != nil {
				t.Fatalf("decode probe argumentsJson: %v", err)
			}
		}
		return handler(call.Name, call.Arguments), nil
	})
	client := mcp.NewClient(&mcp.Implementation{Name: "probe-test", Version: "1"}, nil)
	left, right := mcp.NewInMemoryTransports()
	serverSession, err := server.Connect(context.Background(), left, nil)
	if err != nil {
		t.Fatal(err)
	}
	clientSession, err := client.Connect(context.Background(), right, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = clientSession.Close()
		_ = serverSession.Close()
	})
	return clientSession
}

func successfulProbeResult(name string) *mcp.CallToolResult {
	text := name
	if name == "get_window_list_os" {
		text = "Для снятия скриншотов найдено 1 окон:\n  -PM5 / 1С:Предприятие"
	}
	return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: text}}}
}

func probeVanessaCatalog(t *testing.T) string {
	t.Helper()
	path := filepath.Join("..", "..", "..", "..", ".agents", "skills", "1c-workflow", "assets", "ondemand-mcp", "catalogs", "vanessa-ui-v0.6.5-va-1.2.043.42.json")
	if _, err := os.Stat(path); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestProbeSequenceKeepsOneSessionOrderAndExactUnicodeObservations(t *testing.T) {
	const navigation = "e1cib/app/Обработка.ITLQ23UiProbe"
	const diagnostic = "Форма Кириллица с пробелом: значение 14"
	sequencePath := filepath.Join(t.TempDir(), "Вызовы UI с пробелом.json")
	calls := []probeCall{
		{Name: "manage_test_client", Arguments: map[string]any{"action": "connect", "profileName": "itl-ondemand"}},
		{Name: "window_management", Arguments: map[string]any{"action": "open_navigation", "navigation_link": navigation}},
		{Name: "get_active_window_data", Arguments: map[string]any{"type": "form_name"}},
		{Name: "execute_form_actions", Arguments: map[string]any{"actions_json": `[{"action":"input_text","element_name":"InputValue","value":"7"},{"action":"click_button","element_name":"Calculate"}]`}},
		{Name: "get_form_element_data", Arguments: map[string]any{"element_name": "InputValue"}},
		{Name: "get_form_element_data", Arguments: map[string]any{"element_name": "OutputValue"}},
		{Name: "manage_test_client", Arguments: map[string]any{"action": "disconnect"}},
	}
	raw, err := json.Marshal(calls)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(sequencePath, append([]byte{0xef, 0xbb, 0xbf}, raw...), 0o600); err != nil {
		t.Fatal(err)
	}
	calls, err = readProbeSequence(sequencePath, probeVanessaCatalog(t))
	if err != nil {
		t.Fatal(err)
	}
	var observed []string
	connected, formOpened, calculated := false, false, false
	session := newProbeGatewaySession(t, func(name string, arguments map[string]any) *mcp.CallToolResult {
		observed = append(observed, name)
		switch name {
		case "manage_test_client":
			connected = arguments["action"] == "connect"
		case "window_management":
			if !connected || arguments["navigation_link"] != navigation {
				t.Fatalf("navigation before connect or corrupted UTF-8 arguments: %#v", arguments)
			}
			formOpened = true
		case "execute_form_actions":
			if !formOpened || arguments["actions_json"] != calls[3].Arguments["actions_json"] {
				t.Fatalf("input before navigation or changed batch: %#v", arguments)
			}
			calculated = true
		case "get_form_element_data":
			if !calculated {
				t.Fatal("observation before the input/click batch")
			}
			value := 7
			if arguments["element_name"] == "OutputValue" {
				value = 14
			}
			return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: diagnostic}}, StructuredContent: map[string]any{"value": value}}
		}
		return successfulProbeResult(name)
	})
	closeCalls := 0
	records, err := executeProbeSequence(context.Background(), session, calls, func() error {
		closeCalls++
		return session.Close()
	})
	if err != nil || closeCalls != 1 || connected || len(records) != 7 {
		t.Fatalf("err=%v closeCalls=%d connected=%v records=%#v", err, closeCalls, connected, records)
	}
	for index, call := range calls {
		if observed[index] != call.Name || records[index].Name != call.Name || records[index].Error != "" {
			t.Fatalf("changed sequence order/outcome at %d: %#v", index, records)
		}
	}
	output := filepath.Join(t.TempDir(), "Наблюдение 7 в 14 с пробелом.json")
	if err := writeProbeEvidence(output, records); err != nil {
		t.Fatal(err)
	}
	evidence, err := os.ReadFile(output)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(evidence), navigation) || !strings.Contains(string(evidence), diagnostic) {
		t.Fatalf("Unicode arguments or results did not survive evidence transport: %s", evidence)
	}
	var decoded []struct {
		Result struct {
			StructuredContent map[string]any `json:"structuredContent"`
		} `json:"result"`
	}
	if err := json.Unmarshal(evidence, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded[4].Result.StructuredContent["value"] != float64(7) || decoded[5].Result.StructuredContent["value"] != float64(14) {
		t.Fatalf("actual observations were lost or replaced: %s", evidence)
	}
}

func TestProbeSequenceStopsAfterToolFailureAndKeepsActualErrorResult(t *testing.T) {
	var observed []string
	session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult {
		observed = append(observed, name)
		if name == "window_management" {
			return &mcp.CallToolResult{IsError: true, Content: []mcp.Content{&mcp.TextContent{Text: "Форма не открылась Кириллица"}}, StructuredContent: map[string]any{"code": "ITL_VANESSA_TOOL_RESULT_FAILED"}}
		}
		return successfulProbeResult(name)
	})
	closeCalls := 0
	records, err := executeProbeSequence(context.Background(), session, []probeCall{
		{Name: "manage_test_client", Arguments: map[string]any{"action": "connect", "profileName": "itl-ondemand"}},
		{Name: "window_management", Arguments: map[string]any{"action": "open_navigation", "navigation_link": "e1cib/app/Обработка.ITLQ23UiProbe"}},
		{Name: "execute_form_actions", Arguments: map[string]any{"actions_json": "[]"}},
	}, func() error { closeCalls++; return session.Close() })
	if err == nil || !strings.Contains(err.Error(), "sequence call 2 window_management") || closeCalls != 1 || len(observed) != 2 || len(records) != 2 {
		t.Fatalf("err=%v closeCalls=%d observed=%#v records=%#v", err, closeCalls, observed, records)
	}
	if !records[1].Result.IsError || records[1].Error == "" || records[1].Result.Content[0].(*mcp.TextContent).Text != "Форма не открылась Кириллица" {
		t.Fatalf("actual failed result was hidden: %#v", records[1])
	}
}

func TestProbeSequenceCancellationAndCleanupFailureRemainFailures(t *testing.T) {
	for _, cancelBeforeCall := range []bool{false, true} {
		t.Run(fmt.Sprint(cancelBeforeCall), func(t *testing.T) {
			calls := 0
			session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult { calls++; return successfulProbeResult(name) })
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			if cancelBeforeCall {
				cancel()
			}
			closeCalls := 0
			records, err := executeProbeSequence(ctx, session, []probeCall{{Name: "get_active_window_data", Arguments: map[string]any{"type": "form_name"}}}, func() error {
				closeCalls++
				_ = session.Close()
				return errors.New("owned cleanup failed Кириллица")
			})
			if err == nil || !strings.Contains(err.Error(), "owned cleanup failed Кириллица") || closeCalls != 1 {
				t.Fatalf("err=%v closeCalls=%d", err, closeCalls)
			}
			if cancelBeforeCall && (!errors.Is(err, context.Canceled) || calls != 0 || len(records) != 0) {
				t.Fatalf("cancellation ran a call or was lost: err=%v calls=%d records=%#v", err, calls, records)
			}
			if !cancelBeforeCall && (calls != 1 || len(records) != 1) {
				t.Fatalf("cleanup failure discarded the actual observation: calls=%d records=%#v", calls, records)
			}
		})
	}
}

func TestProbeSequenceRejectsInvalidInputBeforeFacadeLaunch(t *testing.T) {
	for name, raw := range map[string][]byte{
		"unknown tool":    []byte(`[{"name":"execute_batch","arguments":{}}]`),
		"array arguments": []byte(`[{"name":"get_active_window_data","arguments":[]}]`),
		"unknown field":   []byte(`[{"name":"get_active_window_data","result":"invented"}]`),
		"trailing JSON":   []byte(`[{"name":"get_active_window_data"}] {}`),
		"empty":           []byte(`[]`),
		"invalid UTF8":    append([]byte(`[{"name":"get_active_window_data","arguments":{"type":"`), 0xff),
	} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "Неизменный вход с пробелом.json")
			if err := os.WriteFile(path, raw, 0o600); err != nil {
				t.Fatal(err)
			}
			if calls, err := readProbeSequence(path, probeVanessaCatalog(t)); err == nil || calls != nil {
				t.Fatalf("invalid sequence accepted: calls=%#v err=%v", calls, err)
			}
			after, err := os.ReadFile(path)
			if err != nil || string(after) != string(raw) {
				t.Fatalf("preflight changed input bytes: err=%v", err)
			}
		})
	}
}

func TestRunVanessaSmokeCoversColdHotAndSelectedScenarioPathsBeforeUI(t *testing.T) {
	type recordedCall struct {
		name      string
		arguments map[string]any
	}
	var calls []recordedCall
	session := newProbeGatewaySession(t, func(name string, arguments map[string]any) *mcp.CallToolResult {
		calls = append(calls, recordedCall{name: name, arguments: arguments})
		return successfulProbeResult(name)
	})

	featurePath := `D:\Git\PM5 КОРП - work 1-perf1\tests\features\Проверка пути.feature`
	secondaryFeaturePath := `D:\Git\PM5 КОРП - work 1-perf1\tests\features\Проверка второго пути.feature`
	clientCount := 0
	maxClientCount := 0
	timingsMs := map[string]int64{}
	outcome, authoringCalls, err := runVanessaSmoke(context.Background(), session, 48151, featurePath, secondaryFeaturePath, timingsMs, func(delta int) {
		clientCount += delta
		if clientCount > maxClientCount {
			maxClientCount = clientCount
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, step := range []string{"fileAuthoringAndScenariosMs", "testClientConnectMs"} {
		if duration, ok := timingsMs[step]; !ok || duration < 0 {
			t.Fatalf("missing or invalid timing for %s: %v", step, timingsMs)
		}
	}
	if clientCount != 0 || maxClientCount != 1 {
		t.Fatalf("unexpected TestClient concurrency observation: current=%d max=%d", clientCount, maxClientCount)
	}
	wantProofs := "run_scenario:cold,get_vanessa_automation_state:cold,get_test_results:cold,run_scenario:hot,get_vanessa_automation_state:hot,get_test_results:hot,run_scenario:from-line-cold,get_vanessa_automation_state:from-line-cold,get_test_results:from-line-cold,open_feature_file:secondary,check_syntax:secondary,load_features:secondary,select_scenario:secondary,run_scenario:selected,get_vanessa_automation_state:selected,get_test_results:selected"
	if outcome != "passed" || strings.Join(authoringCalls, ",") != wantProofs {
		t.Fatalf("outcome=%q authoringCalls=%#v", outcome, authoringCalls)
	}
	for _, proof := range strings.Split(wantProofs, ",") {
		if duration, ok := timingsMs["fileAuthoring."+proof]; !ok || duration < 0 {
			t.Fatalf("missing or invalid timing for %s: %v", proof, timingsMs)
		}
	}
	if len(calls) < 21 {
		t.Fatalf("calls=%#v", calls)
	}
	want := []struct {
		name  string
		key   string
		value any
	}{
		{name: "run_scenario", key: "filePath", value: featurePath},
		{name: "get_vanessa_automation_state"},
		{name: "get_test_results"},
		{name: "run_scenario", key: "filePath", value: featurePath},
		{name: "get_vanessa_automation_state"},
		{name: "get_test_results"},
		{name: "run_scenario", key: "filePath", value: secondaryFeaturePath},
		{name: "get_vanessa_automation_state"},
		{name: "get_test_results"},
		{name: "open_feature_file", key: "filePath", value: secondaryFeaturePath},
		{name: "check_syntax", key: "filePath", value: secondaryFeaturePath},
		{name: "load_features", key: "path", value: secondaryFeaturePath},
		{name: "select_scenario", key: "name", value: "MCP cold B"},
		{name: "run_scenario", key: "mode", value: "selected"},
		{name: "get_vanessa_automation_state"},
		{name: "get_test_results"},
	}
	for index, expected := range want {
		call := calls[index]
		if call.name != expected.name {
			t.Fatalf("call %d changed scenario smoke order: %#v", index, call)
		}
		if expected.key != "" && call.arguments[expected.key] != expected.value {
			t.Fatalf("call %d changed scenario smoke arguments: %#v", index, call)
		}
	}
	if calls[0].name != "run_scenario" || calls[0].arguments["mode"] != "reloadAndRun" {
		t.Fatalf("cold run_scenario was not the first feature operation: %#v", calls[0])
	}
	if calls[6].arguments["mode"] != "reloadAndRunFromLine" || calls[6].arguments["lineNumber"] != float64(5) {
		t.Fatalf("secondary feature was not first opened by cold reloadAndRunFromLine: %#v", calls[6])
	}
	for index := 0; index < len(want); index++ {
		if calls[index].name == "manage_test_client" || strings.HasPrefix(calls[index].name, "get_window_") {
			t.Fatalf("UI call ran before scenario probes completed: %#v", calls[index])
		}
	}
	if calls[len(calls)-1].name != "close_test_client" {
		t.Fatalf("Vanessa smoke did not release its TestClient before the next facade: %#v", calls)
	}
}

func TestValidateVanessaScenarioEvidenceBindsPassedRunsAndResultsToFeatureSHA(t *testing.T) {
	projectRoot := t.TempDir()
	featureRoot := filepath.Join(projectRoot, "tests", "features")
	if err := os.MkdirAll(featureRoot, 0o755); err != nil {
		t.Fatal(err)
	}
	primary := filepath.Join(featureRoot, "cold-a.feature")
	secondary := filepath.Join(featureRoot, "cold-b.feature")
	if err := os.WriteFile(primary, []byte("Feature: A\nScenario: A\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(secondary, []byte("Feature: B\nScenario: B\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	instanceID := "0123456789abcdef0123456789abcdef"
	evidenceRoot := filepath.Join(projectRoot, ".agent-1c", "mcp", "ondemand", "vanessa-ui")
	if err := os.MkdirAll(evidenceRoot, 0o755); err != nil {
		t.Fatal(err)
	}
	paths := []string{primary, primary, primary, primary, secondary, secondary, secondary, secondary}
	tools := []string{"run_scenario", "get_test_results", "run_scenario", "get_test_results", "run_scenario", "get_test_results", "run_scenario", "get_test_results"}
	var lines []string
	for index, path := range paths {
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		hash := sha256.Sum256(raw)
		relative, err := filepath.Rel(projectRoot, path)
		if err != nil {
			t.Fatal(err)
		}
		scenarioLine := 0
		if index >= 4 {
			scenarioLine = 5
		}
		entry, err := json.Marshal(vanessaScenarioEvidence{Tool: tools[index], Outcome: "passed", ResultCode: "ITL_OK", FeaturePath: filepath.ToSlash(relative), FeatureSHA256: fmt.Sprintf("%x", hash[:]), ScenarioLine: scenarioLine})
		if err != nil {
			t.Fatal(err)
		}
		lines = append(lines, string(entry))
	}
	if err := os.WriteFile(filepath.Join(evidenceRoot, instanceID+".evidence.jsonl"), []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := validateVanessaScenarioEvidence(projectRoot, instanceID, primary, secondary); err != nil {
		t.Fatal(err)
	}
}

func TestRunVanessaSmokeRequiresManagedTestClientClose(t *testing.T) {
	session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult {
		if name == "close_test_client" {
			return &mcp.CallToolResult{IsError: true, StructuredContent: map[string]any{"code": "ITL_VANESSA_TESTCLIENT_STOP_FAILED"}}
		}
		return successfulProbeResult(name)
	})

	outcome, calls, err := runVanessaSmoke(context.Background(), session, 48151, `D:\Git\PM5 КОРП - work 1-perf1\tests\features\Проверка пути.feature`, `D:\Git\PM5 КОРП - work 1-perf1\tests\features\Проверка второго пути.feature`, map[string]int64{}, nil)
	if err == nil || !strings.Contains(err.Error(), "close_test_client returned a tool error") {
		t.Fatalf("unexpected error: %v", err)
	}
	if outcome != "" || calls != nil {
		t.Fatalf("outcome=%q calls=%#v", outcome, calls)
	}
}

func TestRunVanessaSmokeRejectsFileAuthoringBackendFailure(t *testing.T) {
	session := newProbeGatewaySession(t, func(name string, _ map[string]any) *mcp.CallToolResult {
		if name == "open_feature_file" {
			return &mcp.CallToolResult{
				IsError:           true,
				StructuredContent: map[string]any{"code": "ITL_ONDEMAND_BACKEND_CALL_FAILED"},
			}
		}
		return successfulProbeResult(name)
	})

	outcome, calls, err := runVanessaSmoke(context.Background(), session, 48151, `D:\Git\PM5 КОРП\tests\features\Проверка пути.feature`, `D:\Git\PM5 КОРП\tests\features\Проверка второго пути.feature`, map[string]int64{}, nil)
	if err == nil || !strings.Contains(err.Error(), "open_feature_file returned a tool error") {
		t.Fatalf("unexpected error: %v", err)
	}
	if outcome != "" || calls != nil {
		t.Fatalf("outcome=%q calls=%#v", outcome, calls)
	}
}
