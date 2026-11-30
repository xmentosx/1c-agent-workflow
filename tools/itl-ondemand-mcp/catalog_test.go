package main

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestLoadCatalogAndCompare(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "catalog.json")
	raw := `{"schemaVersion":1,"family":"roctup","backendVersions":{"roctup":"v1"},"tools":[{"name":"ping","description":"Ping","inputSchema":{"type":"object"}}]}`
	if err := os.WriteFile(path, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	catalog, err := loadCatalog(path, "roctup")
	if err != nil {
		t.Fatal(err)
	}
	diff, err := compareTools(catalog.Data.Tools, []*mcp.Tool{{Name: "ping", Description: "Ping", InputSchema: map[string]any{"type": "object"}}})
	if err != nil || !diff.empty() {
		t.Fatalf("compareTools = %#v, %v", diff, err)
	}
	diff, err = compareTools(catalog.Data.Tools, []*mcp.Tool{{Name: "other", InputSchema: map[string]any{"type": "object"}}})
	if err != nil || len(diff.Added) != 1 || len(diff.Removed) != 1 {
		t.Fatalf("unexpected diff: %#v, %v", diff, err)
	}
}

func TestDropdownOverrideInVanessaCatalog(t *testing.T) {
	path := filepath.Join("..", "..", ".agents", "skills", "1c-workflow", "assets", "ondemand-mcp", "catalogs", "vanessa-ui-v0.6.5-va-1.2.043.42.json")
	catalog, err := loadCatalog(path, "vanessa-ui")
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range []string{"execute_feature_step", "run_scenario"} {
		args := map[string]any{}
		if tool == "execute_feature_step" {
			args["lineNumber"] = 1
		}
		for _, prompt := range []any{nil, false, true, "false"} {
			if prompt != nil {
				args["dropdownPrompt"] = prompt
			}
			err := catalog.validate(tool, args)
			if (err != nil) != (prompt == "false") {
				t.Fatalf("%s: dropdownPrompt=%v: %v", tool, prompt, err)
			}
		}
	}
}

func TestLoadCatalogHashIgnoresLineEndingsAndBOM(t *testing.T) {
	dir := t.TempDir()
	lfPath := filepath.Join(dir, "lf.json")
	crlfPath := filepath.Join(dir, "crlf.json")
	raw := "{\n\"schemaVersion\":1,\n\"family\":\"roctup\",\n\"backendVersions\":{\"roctup\":\"v1\"},\n\"tools\":[{\"name\":\"ping\",\"inputSchema\":{\"type\":\"object\"}}]\n}\n"
	if err := os.WriteFile(lfPath, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	crlf := append([]byte{0xef, 0xbb, 0xbf}, []byte(strings.ReplaceAll(raw, "\n", "\r\n"))...)
	if err := os.WriteFile(crlfPath, crlf, 0o600); err != nil {
		t.Fatal(err)
	}
	lf, err := loadCatalog(lfPath, "roctup")
	if err != nil {
		t.Fatal(err)
	}
	windows, err := loadCatalog(crlfPath, "roctup")
	if err != nil {
		t.Fatal(err)
	}
	if lf.SHA256 != windows.SHA256 {
		t.Fatalf("catalog hashes differ: lf=%s crlf=%s", lf.SHA256, windows.SHA256)
	}
}

func TestReleaseCatalogSchemasResolveAndIndex(t *testing.T) {
	root := filepath.Join("..", "..", ".agents", "skills", "1c-workflow", "assets", "ondemand-mcp", "catalogs")
	for _, test := range []struct {
		family string
		file   string
		count  int
	}{
		{family: "roctup", file: "roctup-v1.10.0.json", count: 13},
		{family: "vanessa-ui", file: "vanessa-ui-v0.6.5-va-1.2.043.42.json", count: 38},
	} {
		t.Run(test.family, func(t *testing.T) {
			catalog, err := loadCatalog(filepath.Join(root, test.file), test.family)
			if err != nil {
				t.Fatal(err)
			}
			if len(catalog.Data.Tools) != test.count || len(catalog.validators) != test.count {
				t.Fatalf("catalog tools=%d validators=%d", len(catalog.Data.Tools), len(catalog.validators))
			}
			for _, tool := range catalog.Data.Tools {
				if catalog.tool(tool.Name) == nil {
					t.Fatalf("tool %q was not indexed", tool.Name)
				}
			}
		})
	}
}

func TestVanessaReleaseCatalogKeepsDistinctFileArgumentNames(t *testing.T) {
	path := filepath.Join("..", "..", ".agents", "skills", "1c-workflow", "assets", "ondemand-mcp", "catalogs", "vanessa-ui-v0.6.5-va-1.2.043.42.json")
	catalog, err := loadCatalog(path, "vanessa-ui")
	if err != nil {
		t.Fatal(err)
	}
	featurePath := `D:\Git\PM5 КОРП - work 1-perf1\tests\features\Проверка пути.feature`
	for _, name := range []string{"open_feature_file", "check_syntax"} {
		if err := catalog.validate(name, map[string]any{"filePath": featurePath}); err != nil {
			t.Fatalf("%s rejected filePath: %v", name, err)
		}
		if err := catalog.validate(name, map[string]any{"path": featurePath}); err == nil {
			t.Fatalf("%s accepted renamed path argument", name)
		}
	}
	if err := catalog.validate("load_features", map[string]any{"path": featurePath}); err != nil {
		t.Fatalf("load_features rejected path: %v", err)
	}
	if err := catalog.validate("load_features", map[string]any{"filePath": featurePath}); err == nil {
		t.Fatal("load_features accepted renamed filePath argument")
	}
}

func TestVanessaReleaseCatalogUsesActionAwareTestClientTool(t *testing.T) {
	path := filepath.Join("..", "..", ".agents", "skills", "1c-workflow", "assets", "ondemand-mcp", "catalogs", "vanessa-ui-v0.6.5-va-1.2.043.42.json")
	catalog, err := loadCatalog(path, "vanessa-ui")
	if err != nil {
		t.Fatal(err)
	}
	if catalog.tool("connect_test_client") != nil || catalog.tool("get_VanessaAutomation_state") != nil {
		t.Fatal("old Vanessa tool names remain in the live catalog")
	}
	if catalog.tool("close_test_client") == nil || catalog.tool("get_vanessa_automation_state") == nil {
		t.Fatal("current Vanessa lifecycle tools are missing")
	}
	if err := catalog.validate("manage_test_client", map[string]any{"action": "connect", "profileName": "itl-ondemand"}); err != nil {
		t.Fatalf("managed connect rejected: %v", err)
	}
	if err := catalog.validate("manage_test_client", map[string]any{"action": "disconnect"}); err != nil {
		t.Fatalf("managed disconnect rejected: %v", err)
	}
	if err := catalog.validate("manage_test_client", map[string]any{}); err == nil {
		t.Fatal("manage_test_client accepted a missing action")
	}
}

func TestLoadedCatalogConcurrentValidationIsSafe(t *testing.T) {
	catalog := &loadedCatalog{Data: catalogFile{
		SchemaVersion: 1,
		Family:        "roctup",
		Tools: []*mcp.Tool{{
			Name: "ping",
			InputSchema: map[string]any{
				"type":       "object",
				"properties": map[string]any{"value": map[string]any{"type": "string"}},
				"required":   []any{"value"},
			},
		}},
	}}

	const callers = 32
	start := make(chan struct{})
	errs := make(chan error, callers)
	var wg sync.WaitGroup
	wg.Add(callers)
	for range callers {
		go func() {
			defer wg.Done()
			<-start
			for range 100 {
				if err := catalog.validate("ping", map[string]any{"value": "ok"}); err != nil {
					errs <- err
					return
				}
			}
		}()
	}
	close(start)
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Errorf("concurrent validation failed: %v", err)
	}
	if len(catalog.tools) != 1 || len(catalog.validators) != 1 {
		t.Fatalf("catalog indexes were not initialized exactly once: tools=%d validators=%d", len(catalog.tools), len(catalog.validators))
	}
}

func TestParseBrokerOutputUsesLastMarker(t *testing.T) {
	info, err := parseBrokerOutput("noise\n" + brokerMarker + `{"schemaVersion":1,"status":"stopped","url":"http://127.0.0.1:6002/mcp"}` + "\r\n" + brokerMarker + `{"schemaVersion":1,"status":"running","url":"http://127.0.0.1:6003/mcp"}` + "\r\ntrailing noise\n")
	if err != nil {
		t.Fatal(err)
	}
	if info.Status != "running" || info.URL != "http://127.0.0.1:6003/mcp" {
		t.Fatalf("unexpected info: %#v", info)
	}
}

func TestBrokerFailureKeepsInstallationEvidence(t *testing.T) {
	progress := strings.Repeat("successful preliminary checks\n", 100)
	output := progress + brokerMarker + `{"status":"failed","logPath":"D:\\Рабочая копия\\журнал 1С.log","failure":{"extension":"client_mcp","stage":"apply-cfe","code":"GATE6_APPLY","message":"Причина отказа password=supersecret","rollback":"confirmed"}}`
	info, err := parseBrokerOutput(output)
	if err != nil {
		t.Fatal(err)
	}
	got := brokerFailureDiagnostic(info, output, "irrelevant stderr")
	for _, want := range []string{"client_mcp", "apply-cfe", "GATE6_APPLY", "Причина отказа", "rollback=confirmed", `D:\Рабочая копия\журнал 1С.log`} {
		if !strings.Contains(got, want) {
			t.Fatalf("missing %q in %q", want, got)
		}
	}
	if strings.Contains(got, "supersecret") || strings.Contains(got, "preliminary") {
		t.Fatalf("unexpected diagnostic: %q", got)
	}
	if legacy := brokerFailureDiagnostic(nil, progress, "real failure password=supersecret"); legacy != "real failure password=[redacted]" {
		t.Fatalf("unexpected legacy diagnostic: %q", legacy)
	}
}

func TestValidateBackendVersion(t *testing.T) {
	if err := validateBackendVersion("roctup", map[string]any{"roctup": "v1"}, "v1"); err != nil {
		t.Fatal(err)
	}
	if err := validateBackendVersion("vanessa-ui", map[string]any{"clientMcp": "v1", "vaExtension": "v2"}, "clientMcp=v1;vaExtension=v2"); err != nil {
		t.Fatal(err)
	}
	if err := validateBackendVersion("roctup", map[string]any{"roctup": "v1"}, "v2"); err == nil {
		t.Fatal("incompatible backend version was accepted")
	}
}
