package main

import (
	"encoding/json"
	"testing"
)

func TestSourceObservation(t *testing.T) {
	a := action{Provider: Provider{Transport: "mcp", Endpoint: "https://example.invalid"}, Method: &Method{Family: "graph", Tool: "search_code", Effect: "read"}, Args: Object{"project_id": "primary", "search_type": "fulltext"}}
	good := json.RawMessage(`{"returned":1,"text":"content","context":{"project_id":"primary","mcp_namespace":"ns"}}`)
	if o := observeSource(a, good); o == nil || o.Namespace != "ns" || o.Payload != digest(good) || o.Endpoint != digest([]byte(a.Provider.Endpoint)) {
		t.Fatal(o)
	}
	for _, bad := range []string{`{}`, `{"returned":1,"text":"content","context":{"project_id":"neighbor"}}`, `{"returned":1,"context":{"project_id":"primary"}}`} {
		if observeSource(a, []byte(bad)) != nil {
			t.Fatal(bad)
		}
	}
	a.Args["search_type"] = "semantic"
	if observeSource(a, good) != nil {
		t.Fatal("non-deterministic selector")
	}
	a.Method = &Method{Family: "code", Tool: "search_function", Effect: "read"}
	if observeSource(a, []byte(`{"data":{"results":[1]}}`)) == nil {
		t.Fatal("missing code proof")
	}
	for _, bad := range []string{`{"data":{"results":[]}}`, `{"data":{"results":[1],"indexing_status":"in_progress"}}`} {
		if observeSource(a, []byte(bad)) != nil {
			t.Fatal(bad)
		}
	}
}
