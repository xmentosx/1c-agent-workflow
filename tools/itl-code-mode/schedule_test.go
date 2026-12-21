package main

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// A fresh project has one Vanessa manager generation. Two simultaneous UI
// plans could reserve distinct generations. ROCTUP must still run in parallel.
func TestBatchQueuesOnlyReadsSharingVanessaService(t *testing.T) {
	c := facadeCatalog()
	c.Targets = append(c.Targets, Target{Kind: "environment", ID: "second", Components: []string{"pm5"}})
	for _, op := range []struct{ env, family, name string }{{"lab", "roctup", "get_metadata"}, {"lab", "vanessa-ui", "get_environment_data"}, {"second", "vanessa-ui", "get_environment_data"}} {
		if err := c.bind(Binding{Target: "environment/" + op.env, Family: op.family, Provider: "facade", Grants: map[string]Grant{op.name: {Effect: "read"}}, Tools: []Descriptor{{Name: op.name, Description: "test", Input: json.RawMessage(`{"type":"object"}`)}}}); err != nil {
			t.Fatal(err)
		}
	}
	g := fixture(t, c)
	data := make(chan struct{})
	first := make(chan struct{})
	finished := make(chan struct{})
	g.invoke = func(ctx context.Context, a action) reply {
		switch {
		case a.Method.Family == "roctup":
			close(data)
			select {
			case <-first:
			case <-ctx.Done():
				return reply{Error: "no concurrency"}
			}
		case strings.HasSuffix(a.Method.Target, "/lab"):
			close(first)
			select {
			case <-data:
			case <-ctx.Done():
				return reply{Error: "data blocked"}
			}
			close(finished)
		default:
			select {
			case <-finished:
			default:
				return reply{Error: "two plans overlap"}
			}
		}
		return reply{Value: json.RawMessage("true")}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	r := g.execute(ctx, "s", `return Promise.all([itl.environment("lab").ui.get_environment_data(),itl.environment("second").ui.get_environment_data(),itl.environment("lab").data.get_metadata()])`)
	if r.Incomplete || string(r.Result) != "[true,true,true]" {
		t.Fatal(r)
	}
}
