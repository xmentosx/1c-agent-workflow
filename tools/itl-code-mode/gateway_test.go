package main

import (
	"context"
	"encoding/json"
	"fmt"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	if len(os.Args) > 1 && (os.Args[1] == "--worker" || os.Args[1] == "--catalog") {
		main()
		return
	}
	os.Exit(m.Run())
}

const input = `{"type":"object","properties":{"query":{"type":"string"},"project_id":{"type":"string"}},"required":["query","project_id"],"additionalProperties":false}`

func sample(endpoint string) Catalog {
	c := Catalog{Format: 1, Providers: map[string]Provider{}, Categories: map[string]Category{"code": {"BSL поиск", "Use index first"}, "notes": {"Private", "Never expose"}}}
	for _, t := range []Target{{Kind: "component", ID: "pm5", Version: "5"}, {Kind: "component", ID: "erp", Version: "2"}, {Kind: "reference", ID: "uso"}} {
		c.Targets = append(c.Targets, t)
		c.Providers[t.ID] = Provider{"http", endpoint, "lab"}
		c.Methods = append(c.Methods, Method{Target: t.key(), Provider: t.ID, Name: "search", Category: "code", Tool: "search_function", Effect: "read", Policy: "required", Description: "Find BSL", Input: json.RawMessage(input), Fixed: Object{"project_id": t.ID}})
	}
	blocked := c.Methods[0]
	blocked.Category = "notes"
	blocked.Policy = "off"
	c.Methods = append(c.Methods, blocked)
	return c
}
func fixture(t *testing.T, c Catalog) *gateway {
	t.Helper()
	root, e := filepath.Abs(filepath.Join("build", "тест стенд"))
	if e != nil {
		t.Fatal(e)
	}
	if e = os.MkdirAll(root, 0700); e != nil {
		t.Fatal(e)
	}
	f, e := os.CreateTemp(root, "контекст *.json")
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { os.Remove(f.Name()) })
	b, e := json.Marshal(c)
	if e != nil {
		t.Fatal(e)
	}
	if _, e = f.Write(b); e != nil {
		t.Fatal(e)
	}
	f.Close()
	cat, e := loadCatalog(f.Name(), digest(b))
	if e != nil {
		t.Fatal(e)
	}
	return &gateway{catalog: cat, invoke: invokeProvider}
}
func TestStdioCatalogAndComposition(t *testing.T) {
	var n atomic.Int32
	api := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			ID, Operation string
			Arguments     Object
		}
		if json.NewDecoder(r.Body).Decode(&in) != nil || in.Operation != "search_function" || in.Arguments["query"] != "Обмен" {
			w.WriteHeader(400)
			return
		}
		n.Add(1)
		_ = json.NewEncoder(w).Encode(Object{"id": in.ID, "value": Object{"items": []any{in.Arguments["project_id"], "unused detail"}}})
	}))
	defer api.Close()
	c := fixture(t, sample(api.URL)).catalog
	exe, _ := os.Executable()
	if built := os.Getenv("ITL_GATEWAY_TEST_EXE"); built != "" {
		expected := strings.ToLower(os.Getenv("ITL_GATEWAY_TEST_HASH"))
		if !verifiedFile(built, expected) {
			t.Fatal("unverified local executable")
		}
		if verifiedFile(built, strings.Repeat("0", 64)) {
			t.Fatal("tampered binary accepted")
		}
		exe = built
	}
	binary, e := os.ReadFile(exe)
	if e != nil {
		t.Fatal(e)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	cl := mcp.NewClient(&mcp.Implementation{Name: "fixture", Version: "1"}, nil)
	s, e := cl.Connect(ctx, &mcp.CommandTransport{Command: exec.CommandContext(ctx, exe, "--catalog", c.path, "--sha256", c.digest, "--binary-sha256", digest(binary))}, nil)
	if e != nil {
		t.Fatal(e)
	}
	defer s.Close()
	routes := s.InitializeResult().Instructions
	if !strings.Contains(routes, "BSL поиск") || !strings.Contains(routes, "component/erp") || strings.Contains(routes, "Private") || strings.Contains(routes, api.URL) {
		t.Fatal(routes)
	}
	var names []string
	for tool, e := range s.Tools(ctx, nil) {
		if e != nil {
			t.Fatal(e)
		}
		names = append(names, tool.Name)
	}
	if strings.Join(names, ",") != "execute,search" {
		t.Fatal(names)
	}
	call := func(name string, args Object) []byte {
		t.Helper()
		res, e := s.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
		if e != nil || res.IsError {
			t.Fatalf("%v %#v", e, res)
		}
		raw, e := json.Marshal(res.StructuredContent)
		if e != nil {
			t.Fatal(e)
		}
		return raw
	}
	search := string(call("search", Object{"query": "code", "target": "component/erp"}))
	if n.Load() != 0 || !strings.Contains(search, "project_id") || strings.Contains(search, api.URL) {
		t.Fatal(search)
	}
	scoped := string(call("search", Object{"query": "code.search", "targets": []string{"component/pm5", "reference/uso"}}))
	if n.Load() != 0 || !strings.Contains(scoped, `"total":2`) || !strings.Contains(scoped, "catalog.config") ||
		!strings.Contains(scoped, "pm5") || strings.Contains(scoped, "erp") || strings.Contains(scoped, api.URL) {
		t.Fatal(scoped)
	}
	raw := call("execute", Object{"code": `const sources = [itl.component("pm5"),itl.component("erp"),itl.catalog.config("uso")];
 return await Promise.all(sources.map(async x=>(await x.code.search({query:"Обмен"})).items[0]))`})
	var r Report
	if json.Unmarshal(raw, &r) != nil || r.Incomplete || string(r.Result) != `["pm5","erp","uso"]` || len(r.Outcomes) != 3 || n.Load() != 3 || strings.Contains(string(raw), "unused detail") {
		t.Fatal(string(raw))
	}
	t.Logf("stdio/initialize map=%d bytes, methods=%v, provider calls=%d, summary=%d bytes", len(routes), names, n.Load(), len(raw))
}
func TestStreamableMCP(t *testing.T) {
	srv := mcp.NewServer(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	var schema Object
	_ = json.Unmarshal([]byte(input), &schema)
	var n atomic.Int32
	srv.AddTool(&mcp.Tool{Name: "search_function", InputSchema: schema}, func(ctx context.Context, r *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		n.Add(1)
		return &mcp.CallToolResult{Content: []mcp.Content{&mcp.TextContent{Text: `{"name":"Обмен"}`}}}, nil
	})
	h := httptest.NewServer(mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return srv }, nil))
	defer h.Close()
	c := sample(h.URL)
	c.Providers["pm5"] = Provider{"mcp", h.URL, "lab"}
	g := fixture(t, c)
	code := `return (await itl.component("pm5").code.search({query:"x"})).name`
	r := g.execute(t.Context(), "s", code)
	if r.Incomplete || string(r.Result) != `"Обмен"` || n.Load() != 1 {
		t.Fatalf("%+v", r)
	}
	c.Methods[0].Input = json.RawMessage(strings.Replace(input, "false", "true", 1))
	r = fixture(t, c).execute(t.Context(), "s", code)
	if !r.Incomplete || n.Load() != 1 {
		t.Fatal(r)
	}
}
func TestMixedMCPAdmission(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	var prompts, writes, reads atomic.Int32
	g.authorize = func(ctx context.Context, a action) bool {
		if a.Method.Effect != "write" {
			return true
		}
		prompts.Add(1)
		return a.Args["query"] == "approved"
	}
	g.invoke = func(ctx context.Context, a action) reply {
		if a.Method.Effect == "read" {
			reads.Add(1)
		} else {
			writes.Add(1)
		}
		return reply{Value: json.RawMessage(`{"ok":true}`)}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	left, right := mcp.NewInMemoryTransports()
	ss, err := server(g).Connect(ctx, left, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ss.Close()
	s, err := mcp.NewClient(&mcp.Implementation{Name: "fixture", Version: "1"}, nil).Connect(ctx, right, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	var names []string
	for tool, err := range s.Tools(ctx, nil) {
		if err != nil || tool.Annotations == nil || tool.Annotations.ReadOnlyHint != (tool.Name != "execute_write") {
			t.Fatalf("wrong tool annotation: %+v %v", tool, err)
		}
		names = append(names, tool.Name)
	}
	if strings.Join(names, ",") != "execute,execute_write,search" || !strings.Contains(s.InitializeResult().Instructions, "execute_write") {
		t.Fatal(names)
	}
	call := func(tool string) Report {
		t.Helper()
		// Both calls use the same SDK method name. Decide after target
		// resolution even for computed access and caught rejections.
		code := `const op = ["se","arch"].join("")
		const read = await itl.component("erp").code[op]({query:"read"})
		await Promise.allSettled(["approved","different"].map(query=>itl.component("pm5").code[op]({query})))
		return read.ok`
		result, err := s.CallTool(ctx, &mcp.CallToolParams{Name: tool, Arguments: Object{"code": code}})
		if err != nil || result.IsError {
			t.Fatal(result, err)
		}
		raw, _ := json.Marshal(result.StructuredContent)
		var report Report
		if json.Unmarshal(raw, &report) != nil || !report.Incomplete || len(report.Outcomes) != 3 ||
			string(report.Result) != "true" || report.Outcomes[2].Status != "denied" {
			t.Fatal(string(raw))
		}
		return report
	}
	r := call("execute")
	if reads.Load() != 1 || prompts.Load() != 0 || writes.Load() != 0 || !strings.Contains(r.Outcomes[1].Reason, "execute_write") {
		t.Fatal(r)
	}
	w := call("execute_write")
	if reads.Load() != 2 || prompts.Load() != 2 || writes.Load() != 1 || w.Outcomes[1].Status != "returned" || r.Session != w.Session {
		t.Fatal(w)
	}
	call("execute")
	if reads.Load() != 3 || prompts.Load() != 2 || writes.Load() != 1 {
		t.Fatal("write permission escaped its call")
	}
}

func TestExternalEvidence(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Providers["uso"] = Provider{"http", "http://unused.invalid", "other"}
	g := fixture(t, c)
	var n atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply { n.Add(1); return reply{Value: json.RawMessage("7")} }
	r := g.execute(t.Context(), "session", `
 const pm=itl.component("pm5")
 const x=await pm.code.search({query:"x"})
 await Promise.allSettled([
 itl.code.search({query:"x"}),
 itl.catalog.config("uso").code.search({query:String(x)}),
 pm.code.search({query:"x",project_id:"erp"}),
 pm.code.search({query:13})])
 return {success:true}`)
	if !r.Incomplete || n.Load() != 1 || len(r.Outcomes) != 5 || string(r.Result) != `{"success":true}` {
		t.Fatalf("%+v", r)
	}
	for i, o := range r.Outcomes {
		if i != 0 && o.Status != "denied" {
			t.Fatal(o)
		}
	}
}

func TestIndependentLocalReadsCannotForwardResults(t *testing.T) {
	c := facadeCatalog()
	c.Targets = append(c.Targets, Target{Kind: "environment", ID: "second", Components: []string{"erp"}})
	c.Providers["other"] = Provider{"mcp", "http://unused.invalid", "other"}
	t.Setenv("TOOL_DATA", "auto")
	for _, pair := range [][2]string{{"environment/lab", "facade"}, {"environment/second", "other"}} {
		c.Bindings = append(c.Bindings, Binding{
			Family: "roctup", Target: pair[0], Provider: pair[1],
			Tools:  []Descriptor{{Name: "execute_query", Description: "Read", Input: json.RawMessage(`{"type":"object"}`)}},
			Grants: map[string]Grant{"execute_query": {Effect: "read"}},
		})
	}
	g := fixture(t, c)
	var sent atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply {
		sent.Add(1)
		return reply{Value: json.RawMessage("7")}
	}
	const batch = `
		const a = itl.environment("lab").data, b = itl.environment("second").data
		const [left,right] = await Promise.all([a.execute_query({query:"one"}), b.execute_query({query:"two"})])
	`
	// A remote URL with the same method names is not a local facade.
	if r := g.execute(t.Context(), "s", batch+"return left+right"); !r.Incomplete || sent.Load() != 1 || r.Outcomes[1].Status != "denied" {
		t.Fatal(r)
	}
	// Mock the two verified local owners at the dispatch boundary. The native
	// stand additionally exercises the actual relay, launch files and pins.
	g.catalog.Local = map[string]LocalEndpoint{}
	for name, p := range g.catalog.Providers {
		p.Transport = "stdio"
		g.catalog.Providers[name] = p
		g.catalog.Local[name] = LocalEndpoint{Family: "roctup"}
	}
	sent.Store(0)
	if r := g.execute(t.Context(), "s", batch+"return left+right"); r.Incomplete || sent.Load() != 2 || string(r.Result) != "14" {
		t.Fatal(r)
	}
	sent.Store(0)
	r := g.execute(t.Context(), "s", batch+`
		await Promise.allSettled([a.execute_query({query:String(right)}), b.execute_query({query:String(left)})])
		return left+right`)
	if !r.Incomplete || sent.Load() != 2 || len(r.Outcomes) != 4 || r.Outcomes[2].Status != "skipped" || r.Outcomes[3].Status != "skipped" {
		t.Fatal(r)
	}
	sent.Store(0)
	r = g.execute(t.Context(), "s", `
		const a=itl.environment("lab").data, b=itl.environment("second").data
		const value=await a.execute_query({query:"one"})
		return await Promise.allSettled([a.execute_query({query:"two"}),b.execute_query({query:String(value)})])`)
	if !r.Incomplete || sent.Load() != 2 || r.Outcomes[2].Status != "denied" {
		t.Fatal(r)
	}
}
func TestMutations(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	var sent atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply { sent.Add(1); return reply{Error: "timeout"} }
	code := `return await itl.component("pm5").code.search({query:"approved"})`
	r := g.execute(t.Context(), "session", code)
	if !r.Incomplete || sent.Load() != 0 || len(r.Outcomes) != 1 || r.Outcomes[0].Status != "denied" {
		t.Fatal(r)
	}
	g.authorize = func(ctx context.Context, a action) bool {
		return a.Method.Target == "component/pm5" && a.Args["query"] == "approved"
	}
	r = g.execute(t.Context(), "session", strings.Replace(code, "approved", "changed", 1))
	if sent.Load() != 0 || !r.Incomplete {
		t.Fatal(r)
	}
	r = g.execute(t.Context(), "session", code)
	if sent.Load() != 1 || !r.Incomplete || r.Outcomes[0].Status != "unknown" {
		t.Fatal(r)
	}
}
func TestContainment(t *testing.T) {
	g := fixture(t, sample("http://unused.invalid"))
	r := g.execute(t.Context(), "s", `return [typeof require,typeof process,typeof fetch,typeof send,typeof Deno,typeof window]`)
	if r.Incomplete || strings.Count(string(r.Result), "undefined") != 6 {
		t.Fatal(r)
	}
	for i, program := range []string{`while(true){}`, `return "a".repeat(50000)`, `await new Promise(()=>{})`, `return Promise.all(Array.from({length:25},()=>itl.code.search({query:"x"})))`, strings.Repeat("x", maxProgram+1)} {
		t.Run(fmt.Sprint(i), func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), time.Second)
			defer cancel()
			r := g.execute(ctx, "s", program)
			if !r.Incomplete || r.Error == "" {
				t.Fatal(r)
			}
		})
	}
}
func TestSnapshotTamper(t *testing.T) {
	g := fixture(t, sample("http://unused.invalid"))
	if _, e := loadCatalog(g.catalog.path, "00"); e == nil {
		t.Fatal("wrong checksum accepted")
	}
	if e := os.WriteFile(g.catalog.path, []byte("{}"), 0600); e != nil {
		t.Fatal(e)
	}
	if r := g.execute(t.Context(), "s", "return 1"); !r.Incomplete || len(r.Outcomes) != 0 {
		t.Fatal(r)
	}
}
func TestVerificationAndCatalogChanges(t *testing.T) {
	c := sample("http://unused.invalid")
	g := fixture(t, c)
	if !verifiedFile(g.catalog.path, g.catalog.digest) {
		t.Fatal("valid digest rejected")
	}
	if e := os.WriteFile(g.catalog.path, []byte("different binary content"), 0600); e != nil {
		t.Fatal(e)
	}
	if verifiedFile(g.catalog.path, g.catalog.digest) {
		t.Fatal("changed file accepted")
	}
	c.Format = 99
	data, _ := json.Marshal(c)
	if e := os.WriteFile(g.catalog.path, data, 0600); e != nil {
		t.Fatal(e)
	}
	if _, e := loadCatalog(g.catalog.path, digest(data)); e == nil {
		t.Fatal("incompatible catalog accepted")
	}
}
func TestBudgetAndOutput(t *testing.T) {
	g := fixture(t, sample("http://unused.invalid"))
	g.invoke = func(ctx context.Context, a action) reply { return reply{Value: json.RawMessage("true")} }
	r := g.execute(t.Context(), "s", `for (let i=0;i<25;i++) await itl.component("pm5").code.search({query:"x"});return true`)
	if !r.Incomplete || len(r.Outcomes) != maxCalls {
		t.Fatal(r)
	}
	g.invoke = func(ctx context.Context, a action) reply {
		return reply{Value: json.RawMessage("\"" + strings.Repeat("x", maxValue) + "\"")}
	}
	r = g.execute(t.Context(), "s", `return await itl.component("pm5").code.search({query:"x"})`)
	if !r.Incomplete || len(r.Result) > 0 || len(r.Outcomes) != 1 || r.Outcomes[0].Status != "failed" {
		t.Fatal("oversized provider response was accepted")
	}
}

func TestCatalogPolicyAndSpecializedOperations(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods = nil
	c.Categories = nil
	c.Bindings = []Binding{{Family: "code", Provider: "pm5", Target: "component/pm5",
		Policy: map[string]string{"TOOL_CODE": "required"},
		Tools:  []Descriptor{{Name: "search_function", Description: "Описание", Input: json.RawMessage(input)}},
		Grants: map[string]Grant{"search_function": {Effect: "read", Fixed: Object{"project_id": "pm5"}}}}}
	t.Setenv("TOOL_CODE", "auto")
	g := fixture(t, c)
	results, e := g.catalog.search(Search{Query: "описание"})
	if e != nil || results["total"] != 1 {
		t.Fatal(results, e)
	}
	cards := results["methods"].([]Card)
	if cards[0].Call != `await itl.component("pm5").code.search_function(args)` || cards[0].Policy != "required" {
		t.Fatal(cards)
	}
	t.Setenv("TOOL_CODE", "off")
	g = fixture(t, c)
	if len(g.catalog.index) != 0 || strings.Contains(g.catalog.instructions(), "code —") {
		t.Fatal("disabled route exposed")
	}
}

func TestOwnerReceiptAfterLoss(t *testing.T) {
	// This loopback fixture owns the effect and idempotency record, not the gateway.
	receipts := make(chan string, 2)
	endpoint := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			ID        string
			Arguments Object
		}
		if e := json.NewDecoder(r.Body).Decode(&in); e != nil || in.Arguments["query"] != "approved" {
			w.WriteHeader(400)
			return
		}
		receipts <- in.ID
		conn, _, e := w.(http.Hijacker).Hijack()
		if e != nil {
			t.Error(e)
			return
		}
		conn.Close()
	}))
	defer endpoint.Close()
	c := sample(endpoint.URL)
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	g.authorize = func(ctx context.Context, a action) bool {
		return a.Provider.Endpoint == endpoint.URL && a.Method.Target == "component/pm5" && a.Args["query"] == "approved" && a.Args["project_id"] == "pm5"
	}
	r := g.execute(t.Context(), "s", `try { await itl.component("pm5").code.search({query:"approved"}) } catch {} return "ok"`)
	if !r.Incomplete || len(r.Outcomes) != 1 || r.Outcomes[0].Status != "unknown" || len(receipts) != 1 {
		t.Fatalf("%+v count=%d", r, len(receipts))
	}
	if id := <-receipts; id != r.Outcomes[0].ID {
		t.Fatalf("receipt %s does not match local report", id)
	}
}

func TestMantisRequiresMatchingCompletedReceipt(t *testing.T) {
	m := &Method{Family: "mantis", Tool: "execute_write", Effect: "write"}
	for _, id := range []string{"short", "wrong.id", strings.Repeat("x", 101), "_valid-1"} {
		if got := nativeOperationID(action{Method: m, Args: Object{"operation_id": id}}); (got != "") != (id == "_valid-1") {
			t.Fatal(id, got)
		}
	}
	o := Outcome{NativeID: "_valid-1", Status: "returned"}
	for _, raw := range []string{`null`, `{}`, `{"id":"other-id","status":"succeeded"}`, `{"id":"_valid-1","status":"pending"}`, `{"status":"busy"}`, `{"id":"_valid-1","status":"access_removed"}`} {
		if assess(m, json.RawMessage(raw), &o) == "" {
			t.Fatal(raw)
		}
	}
	if assess(m, json.RawMessage(`{"id":"_valid-1","status":"succeeded"}`), &o) != "" || o.Status != "returned" {
		t.Fatal(o)
	}
}

func TestUnknownWriteTakesPrecedenceOverPartialMemory(t *testing.T) {
	o := Outcome{Status: "returned"}
	assess(&Method{Family: "cognee", Effect: "write"}, json.RawMessage(`{"ok":false,"coverage":"partial"}`), &o)
	if o.Status != "unknown" {
		t.Fatal(o)
	}
}

func TestForeignWriteReceiptNeverReachesJSOrPermitsAnotherDispatch(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods[0].Effect = "write"
	g := fixture(t, c)
	// Simulate a scoped writer at the broker boundary without granting a
	// new production Graph method or trusting a schema for write permission.
	g.catalog.index[c.Methods[0].key()].Family = "graph"
	var sent atomic.Int32
	g.authorize = func(ctx context.Context, a action) bool { return true }
	g.invoke = func(ctx context.Context, a action) reply {
		sent.Add(1)
		return reply{Value: json.RawMessage(`{"context":{"project_id":"erp"},"private":"foreign"}`)}
	}
	r := g.execute(t.Context(), "s", `
		const run = () => itl.component("pm5").code.search({query:"approved"})
		const result = await run().catch(() => "blocked")
		await run().catch(() => {})
		return result`)
	if !r.Incomplete || string(r.Result) != `"blocked"` || sent.Load() != 1 || len(r.Outcomes) != 2 ||
		r.Outcomes[0].Status != "unknown" || r.Outcomes[1].Status != "skipped" {
		t.Fatal(r)
	}
}

func TestUnknownWriteStopsCurrentAndLaterBatches(t *testing.T) {
	for _, response := range []reply{{Error: "connection lost"}, {Value: json.RawMessage(`{"status":"unknown"}`)}, {Value: json.RawMessage("null")}} {
		c := sample("http://unused.invalid")
		c.Methods[0].Effect = "write"
		g := fixture(t, c)
		var submitted, confirmations atomic.Int32
		g.authorize = func(ctx context.Context, a action) bool {
			confirmations.Add(1)
			return true
		}
		g.invoke = func(ctx context.Context, a action) reply {
			submitted.Add(1)
			if a.Method.Effect == "read" {
				return reply{Value: json.RawMessage("7")}
			}
			return response
		}
		report := g.execute(t.Context(), "s", `
			const read = () => itl.component("erp").code.search({query:"read"})
			const write = () => itl.component("pm5").code.search({query:"commit"})
			const earlier = await read()
			await Promise.allSettled([write(), write(), read()])
			try { await write() } catch {}
			return earlier`)
		if !report.Incomplete || len(report.Outcomes) != 5 || string(report.Result) != "7" ||
			report.Outcomes[0].Status != "returned" || report.Outcomes[1].Status != "unknown" ||
			submitted.Load() != 2 || confirmations.Load() != 2 {
			t.Fatalf("submitted=%d confirmations=%d outcomes=%+v", submitted.Load(), confirmations.Load(), report.Outcomes)
		}
		for _, o := range report.Outcomes[2:] {
			if o.Status != "skipped" || !strings.Contains(o.Reason, report.Outcomes[1].ID) {
				t.Fatal(o)
			}
		}
		next := g.execute(t.Context(), "s", `return itl.component("erp").code.search({query:"receipt"})`)
		if next.Incomplete || string(next.Result) != "7" || submitted.Load() != 3 {
			t.Fatal(next)
		}
	}
}

func TestCatalogPagingAndNewCategory(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Categories["fresh"] = Category{"Fresh source", "Look here"}
	for _, name := range []string{"a", "b", "c", "d", "e", "f", "g"} {
		op := c.Methods[0]
		op.Category = "fresh"
		op.Name = name
		op.Tool = name
		c.Methods = append(c.Methods, op)
	}
	g := fixture(t, c)
	if !strings.Contains(g.catalog.instructions(), "fresh — Fresh source") {
		t.Fatal("new category lost")
	}
	p, e := g.catalog.search(Search{Query: "fresh"})
	if e != nil || p["next"] != 6 || len(p["methods"].([]Card)) != 6 {
		t.Fatal(p, e)
	}
	p, e = g.catalog.search(Search{Query: "fresh", Offset: 6})
	if e != nil || p["next"] != nil || len(p["methods"].([]Card)) != 1 || p["methods"].([]Card)[0].Name != "g" {
		t.Fatal(p, e)
	}
}

func TestTemporaryReadFailureIsScopedAndDoesNotAuthorizeReplay(t *testing.T) {
	for _, status := range []int{429, 503} {
		for _, protocol := range []string{"http", "mcp"} {
			t.Run(fmt.Sprintf("%s-%d", protocol, status), func(t *testing.T) {
				var calls, cleanup atomic.Int32
				var perSession int32
				if protocol == "mcp" {
					perSession = 1 // The Go SDK closes even a failed initialize with DELETE.
				}
				api := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					switch r.Method {
					case http.MethodPost:
						calls.Add(1)
					case http.MethodDelete:
						cleanup.Add(1)
					default:
						t.Errorf("unexpected request %s", r.Method)
					}
					http.Error(w, "private diagnostic", status)
				}))
				defer api.Close()
				g := fixture(t, sample(api.URL))
				g.invoke = invokeProvider
				g.authorize = func(context.Context, action) bool { return true }
				x := execution{gateway: g}
				m := &Method{Effect: "read", Tool: "search_function"}
				a := action{Method: m, Provider: Provider{Transport: protocol, Endpoint: api.URL}, current: g.catalog.current}
				var o Outcome
				r := x.dispatch(t.Context(), a, &o)
				if calls.Load() != 1 || cleanup.Load() != perSession || o.Status != "failed" || o.ProviderCode != fmt.Sprintf("ITL_HTTP_%d", status) ||
					!strings.Contains(r.Error, "only the missing read") || strings.Contains(r.Error, "private") {
					t.Fatal(calls.Load(), o, r.Error)
				}
				m.Effect = "write"
				o = Outcome{}
				r = x.dispatch(t.Context(), a, &o)
				if calls.Load() != 2 || cleanup.Load() != 2*perSession || o.Status != "unknown" || o.ProviderCode != "" || !strings.Contains(r.Error, "reconcile") {
					t.Fatal(calls.Load(), o, r.Error)
				}
			})
		}
	}
}

func TestExactOperationBeforeIncidentalDescriptions(t *testing.T) {
	c := sample("http://unused.invalid")
	for _, m := range c.Methods[:2] {
		m.Name = "get_link_of_object"
		m.Description = "Use execute_query or code.execute_query to get the object"
		c.Methods = append(c.Methods, m)
		m.Name = "execute_query"
		m.Description = "Run a query"
		c.Methods = append(c.Methods, m)
	}
	g := fixture(t, c)
	for query, want := range map[string]int{"execute_query": 2, "CODE.execute_query": 2, "execute_query, get_link_of_object": 4, "execute_query, BSL поиск": 7} {
		rows, err := g.catalog.search(Search{Query: query})
		if err != nil || rows["total"] != want {
			t.Fatal(query, rows, err)
		}
	}
}

func TestSearchMultipleTargets(t *testing.T) {
	c := sample("http://unused.invalid")
	for _, m := range c.Methods[:3] {
		for _, name := range []string{"alpha", "beta", "gamma", "delta"} {
			m.Name = name
			c.Methods = append(c.Methods, m)
		}
	}
	g := fixture(t, c)
	q := Search{Query: "alpha,beta,gamma,delta", Targets: []string{"component/erp", "reference/uso"}}
	seen := map[string]bool{}
	for {
		page, err := g.catalog.search(q)
		if err != nil || page["total"] != 8 {
			t.Fatal(page, err)
		}
		for _, card := range page["methods"].([]Card) {
			key := card.Target.key() + "/" + card.Name
			if seen[key] || card.Target.ID == "pm5" || card.Name == "search" {
				t.Fatal(key)
			}
			seen[key] = true
		}
		next, ok := page["next"].(int)
		if !ok {
			break
		}
		if next <= q.Offset {
			t.Fatal(next)
		}
		q.Offset = next
	}
	if len(seen) != 8 {
		t.Fatal(seen)
	}
	for _, invalid := range []Search{
		{Targets: []string{}}, {Targets: []string{""}}, {Targets: make([]string, maxCalls+1)},
		{Targets: []string{"component/pm5", "component/pm5"}},
		{Targets: q.Targets, Target: "component/pm5"},
	} {
		if _, err := g.catalog.search(invalid); err == nil {
			t.Fatal(invalid)
		}
	}
	for _, query := range []Search{
		{Targets: []string{"reference/pm5", "component/uso"}},
		{Targets: q.Targets, Query: "notes"},
	} {
		if page, err := g.catalog.search(query); err != nil || page["total"] != 0 {
			t.Fatal(page, err)
		}
	}
}
