package main

import (
	"context"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"strings"
	"testing"
)

func TestOnlyExistingFacadeOwnersInheritNativeContext(t *testing.T) {
	for _, key := range []string{"ITL_EXECUTION_INVOCATION", "ITL_EXECUTION_CONTEXT", "ITL_EXECUTION_CONTEXT_KEY"} {
		t.Setenv(key, "private-fixture")
	}
	for _, line := range localEnvironment() {
		if strings.HasPrefix(strings.ToUpper(line), "ITL_EXECUTION_") && strings.Contains(line, "private-fixture") {
			t.Fatal("context copied to subprocess")
		}
	}
	for _, invalid := range []mcp.Meta{{proofMeta: "fake"}, {keyMeta: "fake"}, {proofMeta: nil, keyMeta: 12}, {proofMeta: "", keyMeta: ""}} {
		if _, e := inherit(t.Context(), invalid); e == nil {
			t.Fatal("invalid context admitted")
		}
	}
	for _, source := range []mcp.Meta{nil, {proofMeta: "request-only", keyMeta: "fresh", "other": "unrelated"}} {
		ctx, e := inherit(context.Background(), source)
		if e != nil {
			t.Fatal(e)
		}
		owners := 0
		for family, f := range families() {
			call := action{Provider: Provider{Transport: "stdio"}, Method: &Method{Family: family}}
			meta := ownerMeta(ctx, call)
			call.Provider.Transport = "mcp"
			if len(ownerMeta(ctx, call)) != 0 {
				t.Fatal("remote session received a local guard proof")
			}
			if f.Facade {
				owners++
				if len(meta) != 2 || meta[proofMeta] == "" || meta[keyMeta] == "" {
					t.Fatal("lost signed context", family)
				}
				if source != nil && (meta[proofMeta] != "request-only" || meta[keyMeta] != "fresh") {
					t.Fatal("another session's context")
				}
			} else if len(meta) != 0 {
				t.Fatal("exposed execution metadata", family)
			}
		}
		if owners != 2 {
			t.Fatal("review new native owner before forwarding an inherited proof")
		}
	}
}
