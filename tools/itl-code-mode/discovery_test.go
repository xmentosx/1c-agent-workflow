package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestExplicitDiscoveryRestrictsSurfaceAndNeverRunsTools(t *testing.T) {
	server := mcp.NewServer(&mcp.Implementation{Name: "fixture", Version: "1"}, nil)
	var schema Object
	if err := json.Unmarshal([]byte(input), &schema); err != nil {
		t.Fatal(err)
	}
	var requests, calls atomic.Int32
	for _, name := range []string{"search_code", "reload_plugins", "unreviewed"} {
		server.AddTool(&mcp.Tool{Name: name, Description: "fixture " + name, InputSchema: schema}, func(context.Context, *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
			calls.Add(1)
			return &mcp.CallToolResult{}, nil
		})
	}
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, nil)
	h := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { requests.Add(1); handler.ServeHTTP(w, r) }))
	defer h.Close()
	target := Target{Kind: "component", ID: "pm5"}
	source := graphSource()
	source.Endpoint.URL = h.URL
	source.Tools = nil
	dir := filepath.Join("build", "тест стенд")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	file, e := os.CreateTemp(dir, "права *.json")
	if e != nil {
		t.Fatal(e)
	}
	file.Close()
	defer os.Remove(file.Name())
	build := func(s SourceSelection) ([]byte, error) {
		b, err := json.Marshal(Catalog{Format: 1, Targets: []Target{target}, Sources: []SourceSelection{s}})
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(file.Name(), b, 0600); err != nil {
			t.Fatal(err)
		}
		return prepareSnapshot(t.Context(), file.Name(), digest(b))
	}
	t.Setenv("TOOL_GRAPH", "off")
	b, e := build(source)
	if e != nil || requests.Load() != 0 || strings.Contains(string(b), "search_code") {
		t.Fatal(e, requests.Load())
	}
	t.Setenv("TOOL_GRAPH", "auto")
	forged := source
	forged.ConfigID = "not-this-config"
	if b, e = build(forged); e == nil || b != nil || requests.Load() != 0 {
		t.Fatal("mismatch contacted a host")
	}
	b, e = build(source)
	if e != nil {
		t.Fatal(e)
	}
	if requests.Load() == 0 || calls.Load() != 0 || strings.Contains(string(b), "reload_plugins") || strings.Contains(string(b), "unreviewed") {
		t.Fatal("bad discovery boundary")
	}
	if err := os.WriteFile(file.Name(), b, 0600); err != nil {
		t.Fatal(err)
	}
	prepared, e := loadCatalog(file.Name(), digest(b))
	if e != nil {
		t.Fatal(e)
	}
	selected := prepared.index["component/pm5/graph.search_code"]
	if len(prepared.index) != 1 || selected == nil || selected.Fixed["project_id"] != "proj12" {
		t.Fatal("scope lost")
	}
	before := requests.Load()
	_, e = prepared.search(Search{Query: "search_code"})
	if e != nil || requests.Load() != before {
		t.Fatal("search must stay offline")
	}
	source.Read = []string{"search_code", "trace_impact"}
	if b, e = build(source); e == nil || b != nil || calls.Load() != 0 {
		t.Fatal("missing tool accepted or executed")
	}
	source.Intersect = true
	b, e = build(source)
	if e != nil || !strings.Contains(string(b), "search_code") || strings.Contains(string(b), "trace_impact") || strings.Contains(string(b), "reload_plugins") || calls.Load() != 0 {
		t.Fatal("automatic projection widened or lost grants", e)
	}
	t.Setenv("TOOL_GRAPH", "required")
	if b, e = build(source); e == nil || b != nil || calls.Load() != 0 {
		t.Fatal("required operation silently dropped")
	}
}
