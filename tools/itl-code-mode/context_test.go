package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestManagedStartupChannels(t *testing.T) {
	g := fixture(t, sample("http://unused.invalid"))
	card := g.catalog.instructions()
	for _, client := range []string{"kimi", "cline", "zcode", "pi", "claude-code", "qwen", "kilocode", "opencode", "codex", "mimocode", "cursor", "command-code"} {
		g.catalog.owner = &ownerSelection{client: client}
		instructions, search := g.startupChannels()
		viaTool := client == "kimi" || client == "cline" || client == "zcode" || client == "pi"
		if strings.Contains(search, card) != viaTool || strings.Count(instructions+search, card) != 1 ||
			strings.Contains(search, "Private") || strings.Contains(search, "unused.invalid") {
			t.Errorf("%s: wrong startup surface or scope", client)
		}
	}
	g.catalog.owner = &ownerSelection{client: "pi"}
	g.catalog.MemoryAtStart = true
	if strings.Contains(g.initialInstructions(), "itl.memory.status") {
		t.Fatal("auto-start suggested a method absent from the effective catalog")
	}
	// A granted status on an ineligible transport must retain the fallback
	// continuation, without embedding that diagnostic in the search schema.
	c := sample("http://unused.invalid")
	c.MemoryAtStart = true
	c.Bindings = []Binding{{Family: "cognee", Target: "component/pm5", Provider: "pm5", Tools: []Descriptor{{Name: "memory_status", Description: "Status", Input: json.RawMessage(`{"type":"object"}`)}}, Grants: map[string]Grant{"memory_status": {Effect: "read"}}}}
	t.Setenv("TOOL_COGNEE", "auto")
	g = fixture(t, c)
	g.catalog.owner = &ownerSelection{client: "pi"}
	instructions, search := g.startupChannels()
	if !strings.HasPrefix(instructions, "Scoped memory status not delivered") || strings.Contains(search, "status not delivered") {
		t.Fatal("automatic status must stay out of tool metadata")
	}
}

func TestStartupMapIsNeverSilentlyLost(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	if g.catalog.isReadOnly() {
		t.Fatal("writer advertised as a reader")
	}
	g.catalog.restrictReads()
	if !g.catalog.isReadOnly() {
		t.Fatal("read projection retains mutations")
	}
	card := g.initialInstructions()
	if !strings.Contains(card, "read-only") || !strings.Contains(card, "BSL поиск") {
		t.Fatal(card)
	}
	g.startupFile = filepath.Join(filepath.Dir(g.catalog.path), "AGENTS.md")
	file, err := os.MkdirTemp(filepath.Dir(g.catalog.path), "Карта клиента ")
	if err != nil {
		t.Fatal(err)
	}
	defer os.Remove(file)
	g.startupFile = filepath.Join(file, "AGENTS.md")
	defer os.Remove(g.startupFile)
	if !strings.Contains(g.initialInstructions(), "Refresh") {
		t.Fatal("missing continuation")
	}
	body := []byte("Unrelated user rules\r\n" + strings.ReplaceAll(card, "\n", "\r\n") + "\r\n")
	if err = os.WriteFile(g.startupFile, body, 0600); err != nil {
		t.Fatal(err)
	}
	if g.initialInstructions() != "" {
		t.Fatal("duplicate startup card")
	}
	if err = os.WriteFile(g.startupFile, []byte("Unrelated user rules"), 0600); err != nil {
		t.Fatal(err)
	}
	after := g.initialInstructions()
	if !strings.Contains(after, card) || strings.Contains(after, "Unrelated") {
		t.Fatal(after)
	}
	g.invoke = func(context.Context, action) reply { t.Error("ungranted write was dispatched"); return reply{} }
	r := g.execute(t.Context(), "s", `return itl.component("pm5").code.search({query:"no"})`)
	if !r.Incomplete {
		t.Fatal(r)
	}
}
func TestSearchMatchesCanonicalAndMultiwordNames(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods = nil
	c.Bindings = []Binding{{Family: "cognee", Target: "component/pm5", Provider: "pm5", Tools: []Descriptor{{Name: "memory_status", Description: "Status", Input: json.RawMessage(`{"type":"object"}`)}}, Grants: map[string]Grant{"memory_status": {Effect: "read"}}}}
	t.Setenv("TOOL_COGNEE", "auto")
	g := fixture(t, c)
	for _, q := range []string{"memory status", "memory_status", "itl-scoped-cognee"} {
		res, e := g.catalog.search(Search{Query: q})
		if e != nil || res["total"] != 1 {
			t.Fatal(q, res, e)
		}
	}
}
func TestScopedLocalBudgetAndDenial(t *testing.T) {
	c := facadeCatalog()
	c.Local = map[string]LocalEndpoint{"facade": {Family: "vanessa-ui", TimeoutSeconds: 11400}}
	c.index = map[string]*Method{"ui": {Family: "vanessa-ui", Provider: "facade", Effect: "read"}}
	if c.executionBudget() != 11400*time.Second {
		t.Fatal("shortened owner budget")
	}
	delete(c.index, "ui")
	if c.executionBudget() != 300*time.Second {
		t.Fatal("unavailable UI affects ordinary budget")
	}
	failure := &mcp.CallToolResult{IsError: true, StructuredContent: Object{"code": "EXECUTION_GUARD_ADMISSION_FAILED", "message": "private-path", "details": Object{"callOutcome": "not-started"}}}
	m := &Method{Family: "roctup", Name: "execute_query", Effect: "read"}
	classified := classifiedError(m, failure)
	if classified.ProviderCode != "EXECUTION_GUARD_ADMISSION_FAILED" || !classified.NotStarted || strings.Contains(classified.Error, "private-path") {
		t.Fatal(classified)
	}
	failure.StructuredContent.(Object)["details"].(Object)["partialEffectsPossible"] = true
	if classifiedError(m, failure).NotStarted {
		t.Fatal("uncertain mutation cannot be a safe retry")
	}
}
