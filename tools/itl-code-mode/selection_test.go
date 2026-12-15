package main

import (
	"context"
	"encoding/json"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

func graphSource() SourceSelection {
	s := SourceSelection{Family: "graph", Target: "component/pm5", Provider: "graph-1", Domain: "private", HostID: "host", ConfigID: "pm5-code", Read: []string{"search_code"},
		Endpoint: PublishedEndpoint{ID: "graph", HostID: "host", ConfigID: "pm5-code", URL: "http://unused.invalid/mcp"},
		Tools:    []Descriptor{{Name: "search_code", Description: "search routines", Input: json.RawMessage(input)}}, Source: &CatalogSource{SourceID: "pm5-graph", Role: "graph"}}
	s.Source.Binding.Mode = "dedicated"
	s.Source.Binding.NativeProjectID = "proj12"
	s.Source.Endpoint.HostID = "host"
	s.Source.Endpoint.ConfigID = "pm5-code"
	s.Source.Endpoint.ServerID = "graph"
	return s
}
func TestSelectedScope(t *testing.T) {
	t.Setenv("TOOL_GRAPH", "auto")
	c := Catalog{Format: 1, Targets: []Target{{Kind: "component", ID: "pm5"}}, Sources: []SourceSelection{graphSource()}}
	g := fixture(t, c)
	var n atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply {
		if a.Args["project_id"] != "proj12" {
			return reply{Error: "wrong target"}
		}
		n.Add(1)
		return reply{Value: json.RawMessage(`{"context":{"project_id":"proj12","tool":"search_code"},"returned":1}`)}
	}
	r := g.execute(t.Context(), "s", `return (await itl.graph.search_code({query:"Обмен"})).returned`)
	if r.Incomplete || string(r.Result) != "1" || n.Load() != 1 {
		t.Fatal(r)
	}
	for _, name := range []string{"project_id", "Project_Id", "project_name", "compare_project_id"} {
		r = g.execute(t.Context(), "s", `return itl.graph.search_code({query:"q",`+name+`:"wrong"})`)
		if !r.Incomplete || n.Load() != 1 || r.Outcomes[0].Status != "denied" {
			t.Fatal(r)
		}
	}
	for _, raw := range []string{`{"context":{"project_id":"elsewhere"},"private":"foreign"}`, `{"returned":1,"private":"foreign"}`, `{"context":{"project_id":"proj12","tool":"different"},"private":"foreign"}`} {
		g.invoke = func(ctx context.Context, a action) reply { return reply{Value: json.RawMessage(raw)} }
		r = g.execute(t.Context(), "s", `try{return (await itl.graph.search_code({query:"q"})).private}catch{return "blocked"}`)
		if !r.Incomplete || r.Outcomes[0].Status != "failed" || string(r.Result) != `"blocked"` {
			t.Fatal(r)
		}
	}
}
func TestIndependentIndexesCannotReceiveEachOthersData(t *testing.T) {
	t.Setenv("TOOL_GRAPH", "auto")
	second := graphSource()
	second.Target, second.Provider, second.Domain = "reference/uso", "graph-2", "reference"
	second.HostID, second.Endpoint.HostID, second.Source.Endpoint.HostID = "elsewhere", "elsewhere", "elsewhere"
	second.Source.SourceID = "uso-graph"
	g := fixture(t, Catalog{Format: 1, Targets: []Target{{Kind: "component", ID: "pm5"}, {Kind: "reference", ID: "uso"}}, Sources: []SourceSelection{graphSource(), second}})
	var sent atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply {
		sent.Add(1)
		return reply{Value: json.RawMessage(`{"context":{"project_id":"proj12","tool":"search_code"},"returned":1}`)}
	}
	const setup = `
		const a = q => itl.component("pm5").graph.search_code({query:q})
		const b = q => itl.catalog.config("uso").graph.search_code({query:q})
	`
	r := g.execute(t.Context(), "s", setup+`
		const [x,y] = await Promise.all([a("one"),b("two")])
		try { await a(String(y.returned)) } catch {}
		return x.returned+y.returned`)
	if !r.Incomplete || sent.Load() != 2 || string(r.Result) != "2" || r.Outcomes[2].Status != "skipped" {
		t.Fatal(r)
	}
	r = g.execute(t.Context(), "s", setup+`return b(String((await a("one")).returned))`)
	if !r.Incomplete || sent.Load() != 3 || r.Outcomes[1].Status != "denied" {
		t.Fatal(r)
	}
}

func TestEndpointOrPermissionDrift(t *testing.T) {
	for _, alter := range []func(*SourceSelection){
		func(s *SourceSelection) { s.Endpoint.HostID = "other" },
		func(s *SourceSelection) { s.Endpoint.ConfigID = "other" },
		func(s *SourceSelection) { s.Source.Binding.NativeProjectID = "" },
		func(s *SourceSelection) { s.Source.Endpoint.ServerID = "code" },
		func(s *SourceSelection) { s.Read = []string{"delete_graph_project"} },
		func(s *SourceSelection) { s.Read = []string{"new_method"} },
		func(s *SourceSelection) { s.Source = nil },
		func(s *SourceSelection) { s.Policy = map[string]string{"TOOL_GRAPH": "typo"} },
	} {
		c := Catalog{}
		s := graphSource()
		alter(&s)
		if e := c.attach(s); e == nil || len(c.Methods) > 0 {
			t.Fatal("mismatched or unreviewed route")
		}
	}
	s := graphSource()
	s.Policy = map[string]string{"TOOL_GRAPH": "off"}
	c := Catalog{}
	if e := c.attach(s); e != nil || len(c.Methods) != 0 {
		t.Fatal(e)
	}
}
func TestProviderValidationIsIndependentOfProgramResult(t *testing.T) {
	for _, tc := range []struct{ family, tool, payload, status, validation string }{
		{"code", "verify_xml", `{"status":"success","data":{"status":"invalid","errors":["a"]}}`, "findings", "invalid"},
		{"code", "verify_xml", `{"status":"success","data":{"status":"valid"}}`, "returned", "valid"},
		{"code", "verify_xml", `{"status":"success","data":{"status":"not_found"}}`, "failed", "unverified"},
		{"syntax", "syntaxcheck", `{"summary":{"returned":1,"truncated":false},"diagnostics":[{"severity":"Error"}]}`, "findings", "diagnostics"},
		{"syntax", "syntaxcheck", `{"summary":{"returned":0,"truncated":true},"diagnostics":[]}`, "failed", "unverified"},
		{"syntax", "syntaxcheck", `{"summary":{"returned":0,"truncated":false},"diagnostics":[]}`, "returned", "no-returned-diagnostics"},
		{"codechecker", "check_1c_code", `{"error":"unavailable","answer":""}`, "failed", "unverified"},
		{"codechecker", "review_1c_code", `{"error":null,"answer":"review"}`, "returned", "requires-review"},
		{"codechecker", "check_1c_logic", `{"error":null,"answer":"logic"}`, "returned", "requires-review"},
		{"bookstack", "search_docs", `{"ok":false}`, "failed", ""},
		{"sppr", "list_sppr_objects", `{"status":"partial"}`, "failed", ""},
	} {
		family := families()[tc.family]
		if family.Policy != "" {
			t.Setenv(family.Policy, "auto")
		}
		c := sample("http://unused.invalid")
		c.Categories[family.Category] = Category{"fixture", "check"}
		c.Methods = []Method{{Family: tc.family, Provider: "pm5", Target: "component/pm5", Category: family.Category, Name: tc.tool, Tool: tc.tool, Description: "test", Effect: "read", Policy: "required", Input: json.RawMessage(`{"type":"object"}`)}}
		g := fixture(t, c)
		g.invoke = func(context.Context, action) reply { return reply{Value: json.RawMessage(tc.payload)} }
		r := g.execute(t.Context(), "s", `await itl.component("pm5").`+family.Category+"."+tc.tool+`({});return "success"`)
		if len(r.Outcomes) != 1 || r.Outcomes[0].Status != tc.status || r.Outcomes[0].Validation != tc.validation || r.Incomplete != (tc.status != "returned") || string(r.Result) != `"success"` {
			t.Fatal(tc, r)
		}
	}
}
func TestBindingChangedDuringRemoteHandshake(t *testing.T) {
	var count atomic.Int32
	server := mcp.NewServer(&mcp.Implementation{Name: "fixture", Version: "1"}, nil)
	var schema Object
	if err := json.Unmarshal([]byte(input), &schema); err != nil {
		t.Fatal(err)
	}
	server.AddTool(&mcp.Tool{Name: "search_function", InputSchema: schema}, func(context.Context, *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		count.Add(1)
		return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: "unexpected"}}}, nil
	})
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, nil)
	var changed atomic.Bool
	var file string
	h := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if changed.CompareAndSwap(false, true) {
			if err := os.WriteFile(file, []byte("{}"), 0600); err != nil {
				t.Error(err)
			}
		}
		handler.ServeHTTP(w, r)
	}))
	defer h.Close()
	c := sample(h.URL)
	c.Providers["pm5"] = Provider{"mcp", h.URL, "lab"}
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	file = g.catalog.path
	g.authorize = func(context.Context, action) bool { return true }
	r := g.execute(t.Context(), "s", `return itl.component("pm5").code.search({query:"x"})`)
	if !changed.Load() || count.Load() != 0 || len(r.Outcomes) != 1 || r.Outcomes[0].ProviderCode != "ITL_BINDING_CHANGED" || r.Outcomes[0].Status != "not-started" {
		t.Fatal(r)
	}
}

func TestPolicyFailureDoesNotHideIndependentCapabilities(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Sources = []SourceSelection{graphSource()}
	t.Setenv("TOOL_GRAPH", "reqiured")
	g := fixture(t, c)
	text := g.catalog.instructions()
	if !strings.Contains(text, "Invalid TOOL_GRAPH") || !strings.Contains(text, "code —") || strings.Contains(text, "graph —") {
		t.Fatal(text)
	}
	rows, e := g.catalog.search(Search{Query: "graph, code search"})
	if e != nil || rows["total"] != 3 {
		t.Fatal(rows, e)
	}
	t.Setenv("TOOL_GRAPH", "off")
	g = fixture(t, c)
	if strings.Contains(g.catalog.instructions(), "graph —") {
		t.Fatal("disabled category displayed")
	}
	t.Setenv("TOOL_GRAPH", "required")
	g = fixture(t, c)
	rows, e = g.catalog.search(Search{Query: "graph.search_code,code.search"})
	if e != nil || rows["total"] != 4 {
		t.Fatal(rows, e)
	}
	if g.catalog.index["component/pm5/graph.search_code"].Policy != "required" {
		t.Fatal("required policy lost")
	}
}

func TestMethodPolicyCompleteness(t *testing.T) {
	for id, f := range families() {
		e, ok := knownEffects[id]
		if !ok {
			t.Fatal(id, "missing effects")
		}
		names := map[string]bool{}
		for _, n := range strings.Fields(e.read + " " + e.mutate) {
			if names[n] || !validID(n) {
				t.Fatal(id, n)
			}
			names[n] = true
			if reviewedEffect(id, n) == "write" {
				m := Method{Family: id, Tool: n, Category: f.Category, Effect: "read"}
				if checkNativeBinding(&m, Target{Kind: "component"}) == nil {
					t.Fatal("effect downgrade", id, n)
				}
			}
		}
	}
}
