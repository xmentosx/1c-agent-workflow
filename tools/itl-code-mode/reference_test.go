package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestOfflineRevocation(t *testing.T) {
	c := Catalog{Format: 1, Targets: []Target{{Kind: "reference", ID: "one"}, {Kind: "component", ID: "two"}}, Sources: []SourceSelection{
		{Family: "code", Target: "reference/one", Provider: "ref1"}, {Family: "graph", Target: "reference/one", Provider: "ref2"}, {Family: "code", Target: "component/two", Provider: "own"},
	}}
	path := filepath.Join(t.TempDir(), "pinned.json")
	save := func() string {
		b, e := json.Marshal(c)
		if e != nil {
			t.Fatal(e)
		}
		if e = os.WriteFile(path, b, 0600); e != nil {
			t.Fatal(e)
		}
		return digest(b)
	}
	h := save()
	for _, id := range []string{"own", "absent"} {
		if _, e := revokeReference(path, h, id); e == nil {
			t.Fatal(id)
		}
	}
	if _, e := revokeReference(path, "wrong", "ref1"); e == nil {
		t.Fatal("unverified input")
	}
	for i, id := range []string{"ref1", "ref2"} {
		data, e := revokeReference(path, h, id)
		if e != nil {
			t.Fatal(e)
		}
		var got Catalog
		if e = json.Unmarshal(data, &got); e != nil || len(got.Sources) != 2-i || len(got.Targets) != 2-i || got.Sources[1-i].Provider != "own" {
			t.Fatal(e, got)
		}
		c = got
		h = save()
	}
}
