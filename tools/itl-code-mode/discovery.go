package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Preparation is explicit and independent of normal MCP startup, search and
// execution. The caller chooses and verifies the endpoint through its owner.
// This operation never calls remote tools, writes a file or launches a client.
func prepareSnapshot(ctx context.Context, path, sha string) ([]byte, error) {
	return prepareOwnerSnapshot(ctx, path, sha, false)
}

func prepareOwnerSnapshot(ctx context.Context, path, sha string, local bool) ([]byte, error) {
	raw, e := readCatalog(path, sha)
	if e != nil {
		return nil, e
	}
	if err := raw.validate(); err != nil {
		return nil, err
	}
	busy := map[string]bool{}
	for name := range raw.Providers {
		busy[name] = true
	}
	plans := make([]selected, len(raw.Sources))
	for i, s := range raw.Sources {
		plan, err := s.selection()
		if err != nil {
			return nil, err
		}
		if plan.mode == "" || len(plan.binding.Grants) == 0 {
			continue
		}
		t, ok := raw.targets[s.Target]
		if !ok || !label.MatchString(s.Provider) || !label.MatchString(s.Domain) || busy[s.Provider] {
			return nil, errors.New("select an existing target and a distinct authorized provider")
		}
		if t.Kind == "reference" && len(s.Write) > 0 {
			return nil, errors.New("no reference writes")
		}
		if (s.Family == "code" || s.Family == "graph") && t.Kind != "component" && t.Kind != "reference" {
			return nil, errors.New("invalid index target")
		}
		busy[s.Provider] = true
		plans[i] = plan
	}
	var sources []SourceSelection
	for i, s := range raw.Sources {
		plan := plans[i]
		if plan.mode == "" {
			continue
		}
		if !raw.current() {
			return nil, errors.New("selection changed during discovery: reload the owner snapshot")
		}
		tools, err := discoverGranted(ctx, s.Endpoint.URL, plan.binding.Grants, s.Intersect && plan.mode != "required")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", s.Provider, err)
		}
		if s.Intersect {
			s.Read, s.Write = nil, nil
			for _, tool := range tools {
				if plan.binding.Grants[tool.Name].Effect == "read" {
					s.Read = append(s.Read, tool.Name)
				} else {
					s.Write = append(s.Write, tool.Name)
				}
			}
			s.Intersect = false
		}
		s.Tools = tools
		sources = append(sources, s)
	}
	raw.Sources = sources
	if local {
		for i, b := range raw.Bindings {
			if len(b.Tools) > 0 {
				if b.Intersect {
					if err := narrowGrants(&raw.Bindings[i], b.Tools); err != nil {
						return nil, err
					}
				}
				continue
			}
			ep, ok := raw.Local[b.Provider]
			if !ok || ep.Family != b.Family || families()[b.Family].Facade || len(b.Grants) == 0 {
				return nil, errors.New("use the pinned offline facade schema or a verified local binding")
			}
			mode, err := families()[b.Family].policyMode(b.Policy[families()[b.Family].Policy])
			if err != nil {
				return nil, err
			}
			if mode == "off" {
				continue
			}
			if raw.targets[b.Target].Kind != "shared" {
				return nil, errors.New("local project service requires a shared scope")
			}
			for name, g := range b.Grants {
				if reviewedEffect(b.Family, name) != g.Effect || g.Effect == "" {
					return nil, errors.New("unreviewed local grant")
				}
			}
			if !raw.current() {
				return nil, errors.New("selection changed during local discovery")
			}
			probe, cancel := context.WithTimeout(ctx, time.Duration(ep.StartupSeconds+20)*time.Second)
			session, err := ep.connect(probe)
			if err != nil {
				cancel()
				return nil, err
			}
			tools, err := listGranted(probe, session, b.Grants, b.Intersect && mode != "required")
			session.Close()
			cancel()
			if err != nil {
				return nil, fmt.Errorf("%s: %w", b.Family, err)
			}
			if b.Intersect {
				if err := narrowGrants(&raw.Bindings[i], tools); err != nil {
					return nil, err
				}
			}
			raw.Bindings[i].Tools = tools
		}
	}
	result, err := json.Marshal(raw)
	if err != nil || len(result) > maxManifest {
		return nil, errors.New("prepared snapshot exceeds its budget")
	}
	// Verify all exact selections and schema constraints before emitting any bytes.
	for _, source := range sources {
		if err = raw.attach(source); err != nil {
			return nil, err
		}
	}
	for _, b := range raw.Bindings {
		if err = raw.bind(b); err != nil {
			return nil, err
		}
	}
	if err = raw.validate(); err != nil {
		return nil, err
	}
	if !raw.current() {
		return nil, errors.New("selection changed during discovery: reload the owner snapshot")
	}
	return result, nil
}

func narrowGrants(b *Binding, tools []Descriptor) error {
	eligible := map[string]Grant{}
	for _, d := range tools {
		if g, ok := b.Grants[d.Name]; ok {
			eligible[d.Name] = g
		}
	}
	if len(eligible) == 0 {
		return errors.New("owner catalog has no eligible local methods")
	}
	b.Grants = eligible
	b.Intersect = false
	return nil
}
func discoverGranted(parent context.Context, endpoint string, grants map[string]Grant, intersect bool) ([]Descriptor, error) {
	ctx, cancel := context.WithTimeout(parent, 20*time.Second)
	defer cancel()
	client := &http.Client{Timeout: 20 * time.Second, Transport: boundedTransport{http.DefaultTransport}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	cl := mcp.NewClient(&mcp.Implementation{Name: "itl", Version: version}, nil)
	session, e := cl.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: endpoint, HTTPClient: client, MaxRetries: -1, DisableStandaloneSSE: true}, nil)
	if e != nil {
		return nil, errors.New("unable to initialize the selected source. Check its owner status")
	}
	defer session.Close()
	return listGranted(ctx, session, grants, intersect)
}
func listGranted(ctx context.Context, session *mcp.ClientSession, grants map[string]Grant, intersect bool) ([]Descriptor, error) {
	var tools []Descriptor
	seen := map[string]bool{}
	for t, err := range session.Tools(ctx, nil) {
		if err != nil {
			return nil, errors.New("tools/list failed: check the service and its approved selection")
		}
		if _, eligible := grants[t.Name]; !eligible {
			continue
		}
		if seen[t.Name] {
			return nil, errors.New("unexpected duplicate tool")
		}
		seen[t.Name] = true
		schema, err := json.Marshal(t.InputSchema)
		if err != nil || len(schema) > maxSchema {
			return nil, errors.New("invalid tool schema")
		}
		tools = append(tools, Descriptor{Name: t.Name, Description: t.Description, Input: schema})
	}
	if intersect && len(tools) == 0 {
		return nil, errors.New("no reviewed method in this selection")
	}
	for name := range grants {
		if !seen[name] && !intersect {
			return nil, fmt.Errorf("%s missing from tools/list: reconcile owner grants", name)
		}
	}
	return tools, nil
}
