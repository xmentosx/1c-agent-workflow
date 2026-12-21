package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func catalogs(t *testing.T, fn func(string, Binding)) {
	t.Helper()
	root := "../../.agents/skills/1c-workflow/assets/ondemand-mcp/catalogs"
	paths, e := filepath.Glob(filepath.Join(root, "*.json"))
	if e != nil || len(paths) < 2 {
		t.Fatal(paths, e)
	}
	for _, path := range paths {
		b, e := os.ReadFile(path)
		if e != nil {
			t.Fatal(e)
		}
		var catalog struct {
			Family string
			Tools  []Descriptor
		}
		if e = json.Unmarshal(b, &catalog); e != nil {
			t.Fatal(e)
		}
		name := "get_environment_data"
		if catalog.Family == "roctup" {
			name = "execute_query"
		}
		fn(path, Binding{Family: catalog.Family, Provider: "facade", Target: "environment/lab", Grants: map[string]Grant{name: {Effect: "read"}}, Tools: catalog.Tools})
	}
}
func facadeCatalog() Catalog {
	return Catalog{Format: 1, Targets: []Target{{Kind: "component", ID: "pm5"}, {Kind: "component", ID: "erp"}, {Kind: "environment", ID: "lab", Components: []string{"pm5", "erp"}}}, Providers: map[string]Provider{"facade": {"mcp", "http://unused.invalid", "lab"}}}
}

func TestFacadeContracts(t *testing.T) {
	catalogs(t, func(path string, b Binding) {
		c := facadeCatalog()
		if e := c.bind(b); e != nil {
			t.Fatal(e)
		}
		if e := c.validate(); e != nil {
			t.Fatal(e)
		}
		if len(c.index) != 1 {
			t.Fatal("ungranted methods imported")
		}
		if b.Family == "roctup" {
			b.Policy = map[string]string{"TOOL_DATA": "OFF"}
			if e := c.bind(b); e != nil || len(c.Methods) != 1 {
				t.Fatal("off not respected")
			}
		}
		g := fixture(t, c)
		var calls atomic.Int32
		g.invoke = func(ctx context.Context, a action) reply { calls.Add(1); return reply{Value: json.RawMessage("[]")} }
		m := c.Methods[0]
		args := "{}"
		if b.Family == "roctup" {
			args = `{query:"ВЫБРАТЬ 1"}`
		}
		code := "." + m.Category + "." + m.Name + "(" + args + ")"
		if r := g.execute(t.Context(), "s", "return itl"+code); !r.Incomplete || calls.Load() != 0 {
			t.Fatal(r)
		}
		if r := g.execute(t.Context(), "s", `return itl.environment("lab")`+code); r.Incomplete || calls.Load() != 1 {
			t.Fatal(r)
		}
	})
}

// The optional command is the locally built facade; the helper path intentionally
// does not exist. This test never invokes call_tool or a 1C launch.
func TestNativeFacadeDiscovery(t *testing.T) {
	exe := os.Getenv("ITL_CATALOG_TEST_EXE")
	if exe == "" {
		t.Skip("run build.ps1 to qualify native catalog discovery")
	}
	root, e := filepath.Abs("../..")
	if e != nil {
		t.Fatal(e)
	}
	catalogs(t, func(path string, b Binding) {
		ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
		defer cancel()
		c := facadeCatalog()
		if e := c.bind(b); e != nil {
			t.Fatal(e)
		}
		abs, _ := filepath.Abs(path)
		cmd := exec.CommandContext(ctx, exe, "serve", "--family", b.Family, "--project-root", root, "--catalog", abs, "--helper", filepath.Join(root, "build", "forbidden-test-helper.ps1"))
		cl := mcp.NewClient(&mcp.Implementation{Name: "fixture", Version: "1"}, nil)
		sess, e := cl.Connect(ctx, &mcp.CommandTransport{Command: cmd}, nil)
		if e != nil {
			t.Fatal(e)
		}
		defer sess.Close()
		if !verifyFacade(ctx, sess, &c.Methods[0]) {
			t.Fatal(path, "live schema differs")
		}
		t.Log(b.Family, filepath.Base(path), c.Methods[0].Tool)
	})
}

func TestMemoryAndAvailability(t *testing.T) {
	c := facadeCatalog()
	b := Binding{Family: "cognee", Target: "component/pm5", Provider: "facade", Policy: map[string]string{"TOOL_COGNEE": "required"},
		Grants: map[string]Grant{"memory_status": {Effect: "read"}, "recall": {Effect: "read"}, "remember": {Effect: "write"}, "retire_note": {Effect: "write"}}}
	for name := range b.Grants {
		b.Tools = append(b.Tools, Descriptor{Name: name, Description: "test", Input: json.RawMessage(`{"type":"object"}`)})
	}
	if e := c.bind(b); e != nil {
		t.Fatal(e)
	}
	g := fixture(t, c)
	if !strings.Contains(g.catalog.instructions(), "memory —") {
		t.Fatal("missing startup card")
	}
	var n atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply { n.Add(1); return reply{Value: json.RawMessage("true")} }
	r := g.execute(t.Context(), "s", `const s=await itl.component("pm5").memory.status(); return await itl.component("pm5").memory.recall({query:"Обмен"})`)
	if r.Incomplete || n.Load() != 2 || !r.Outcomes[0].Required {
		t.Fatal(r)
	}
	r = g.execute(t.Context(), "s", `const mem=itl.component("pm5").memory; return await Promise.allSettled([mem.status({checkpoint:{}}),mem.remember({}),mem.retire({})])`)
	if !r.Incomplete || n.Load() != 2 || len(r.Outcomes) != 3 {
		t.Fatal(r)
	}
}

func TestStandaloneAndPartial(t *testing.T) {
	c := Catalog{Format: 1, Targets: []Target{{Kind: "component", ID: "scheduler"}}, Providers: map[string]Provider{"api": {"http", "http://unused.invalid", "lab"}}, Categories: map[string]Category{"jobs": {"Расписание", "Read jobs"}}}
	for _, name := range []string{"north", "south", "west", "east", "center"} {
		c.Methods = append(c.Methods, Method{Name: name, Category: "jobs", Target: "component/scheduler", Provider: "api", Tool: name, Input: json.RawMessage(`{"type":"object"}`), Description: name, Effect: "read", Policy: "required"})
	}
	g := fixture(t, c)
	var active, max atomic.Int32
	g.invoke = func(ctx context.Context, a action) reply {
		v := active.Add(1)
		defer active.Add(-1)
		for old := max.Load(); v > old && !max.CompareAndSwap(old, v); old = max.Load() {
		}
		time.Sleep(8 * time.Millisecond)
		if a.Method.Tool == "east" {
			return reply{Error: "unavailable"}
		}
		return reply{Value: json.RawMessage("1")}
	}
	r := g.execute(t.Context(), "s", `const results=await Promise.allSettled(Object.values(itl.jobs).map(f=>f())); return results.filter(r=>r.status==="fulfilled").length`)
	if !r.Incomplete || len(r.Outcomes) != 5 || string(r.Result) != "4" || max.Load() > parallel || max.Load() < 2 {
		t.Fatal(r)
	}
}

func TestImplicitTargetNeedsWorkspaceEvidence(t *testing.T) {
	c := sample("http://unused.invalid")
	c.Methods = c.Methods[:1] // ERP is in the workspace but has no matching operation.
	for _, sel := range []string{"", "erp", "pm5"} {
		c.Selected = sel
		g := fixture(t, c)
		var calls atomic.Int32
		g.invoke = func(ctx context.Context, a action) reply { calls.Add(1); return reply{Value: json.RawMessage("true")} }
		r := g.execute(t.Context(), "s", `await itl.code.search({query:"x"});return itl.project.components().map(c=>c.id)`)
		if sel == "pm5" {
			if r.Incomplete || calls.Load() != 1 || string(r.Result) != `["pm5","erp"]` {
				t.Fatal(r)
			}
		} else if !r.Incomplete || calls.Load() != 0 {
			t.Fatal(r)
		}
	}
}
func TestJSResourceLimits(t *testing.T) {
	g := fixture(t, sample("http://unused.invalid"))
	for _, program := range []string{`while(true){}`, `return new ArrayBuffer(300*1024*1024).byteLength`} {
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
		r := g.execute(ctx, "s", program)
		if ctx.Err() != nil || !r.Incomplete || r.Error == "" {
			cancel()
			t.Fatalf("expected job budget before wall deadline: %+v", r)
		}
		cancel()
	}
	if r := g.execute(t.Context(), "s", "return 2"); r.Incomplete || string(r.Result) != "2" {
		t.Fatal(r)
	}
}
