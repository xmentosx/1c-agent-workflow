package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
)

// SourceSelection is an input projection of the already selected owner data,
// never a second registry. A source from another host or another configuration
// cannot silently replace the selected one, even if it is the only one online.
type SourceSelection struct {
	Intersect bool              `json:"intersect,omitempty"`
	Family    string            `json:"family"`
	Target    string            `json:"target"`
	Provider  string            `json:"provider"`
	Domain    string            `json:"domain"`
	HostID    string            `json:"hostId"`
	ConfigID  string            `json:"configId,omitempty"`
	Policy    map[string]string `json:"policy,omitempty"`
	Read      []string          `json:"read"`
	Write     []string          `json:"write,omitempty"`
	Endpoint  PublishedEndpoint `json:"endpoint"`
	Source    *CatalogSource    `json:"source,omitempty"`
	Tools     []Descriptor      `json:"tools"`
}
type PublishedEndpoint struct {
	ID       string `json:"id"`
	HostID   string `json:"hostId"`
	ConfigID string `json:"configId,omitempty"`
	URL      string `json:"url"`
}
type CatalogSource struct {
	SourceID string                                      `json:"sourceId"`
	Role     string                                      `json:"role"`
	Endpoint struct{ ServerID, HostID, ConfigID string } `json:"endpoint"`
	Binding  struct{ Mode, NativeProjectID string }      `json:"binding"`
}

type selected struct {
	description   family
	mode, project string
	binding       Binding
}

func (s SourceSelection) selection() (selected, error) {
	f, ok := families()[s.Family]
	if !ok || f.Facade || s.Family == "cognee" || s.Family == "agent-browser" || s.Family == "windows-mcp" {
		return selected{}, errors.New("select a supported remote adapter")
	}
	mode, err := f.policyMode(s.Policy[f.Policy])
	if err != nil || mode == "off" {
		return selected{}, err
	}
	e := s.Endpoint
	if s.HostID == "" || s.HostID != e.HostID || s.Family != e.ID || s.ConfigID != e.ConfigID {
		return selected{}, errors.New("source selection differs from the published endpoint")
	}
	u, err := url.Parse(e.URL)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Fragment != "" || u.RawQuery != "" || (u.Scheme != "https" && u.Scheme != "http") {
		return selected{}, errors.New("invalid source URL")
	}
	var project string
	if s.Family == "code" || s.Family == "graph" || s.Source != nil {
		a := s.Source
		if a == nil || a.SourceID == "" || a.Endpoint.HostID != e.HostID || a.Endpoint.ConfigID != e.ConfigID || a.Endpoint.ServerID != e.ID {
			return selected{}, errors.New("missing or mismatched applied registry source")
		}
		role := s.Family
		if role == "bookstack" {
			role = "productDocs"
		}
		if a.Role != role {
			return selected{}, errors.New("mismatched source role")
		}
		if s.Family == "code" && a.Binding.Mode != "dedicated" {
			return selected{}, errors.New("code requires a dedicated verified binding")
		}
		if s.Family == "graph" {
			project = a.Binding.NativeProjectID
			if project == "" {
				return selected{}, errors.New("select the native project from the registry binding")
			}
		}
	}

	b := Binding{Family: s.Family, Provider: s.Provider, Target: s.Target, Tools: s.Tools, Grants: map[string]Grant{}, Policy: s.Policy}
	for _, set := range []struct {
		effect string
		names  []string
	}{{"read", s.Read}, {"write", s.Write}} {
		for _, name := range set.names {
			if _, exists := b.Grants[name]; exists || reviewedEffect(s.Family, name) != set.effect {
				return selected{}, fmt.Errorf("unreviewed or conflicting grant for %s.%s", s.Family, name)
			}
			b.Grants[name] = Grant{Effect: set.effect}
		}
	}

	return selected{description: f, mode: mode, project: project, binding: b}, nil
}

func (c *Catalog) attach(s SourceSelection) error {
	plan, err := s.selection()
	if err != nil || plan.mode == "" {
		return err
	}
	b, f, mode, project := plan.binding, plan.description, plan.mode, plan.project
	if c.Providers == nil {
		c.Providers = map[string]Provider{}
	}
	if _, exists := c.Providers[s.Provider]; exists {
		return errors.New("duplicate provider identity")
	}

	if s.Family == "graph" {
		for _, d := range s.Tools {
			grant, granted := b.Grants[d.Name]
			if !granted {
				continue
			}
			var schema struct{ Properties map[string]any }
			if json.Unmarshal(d.Input, &schema) != nil {
				return errors.New("invalid graph input")
			}
			if _, ok := schema.Properties["project_id"]; ok {
				grant.Fixed = Object{"project_id": project}
				b.Grants[d.Name] = grant
			} else if a := s.Source; a.Binding.Mode != "dedicated" && d.Name != "list_graph_projects" {
				return fmt.Errorf("scope not proven for %s", d.Name)
			}
		}
	}
	if err = c.bindOperations(b, f, mode); err != nil {
		return err
	}
	c.Providers[s.Provider] = Provider{Transport: "mcp", Endpoint: s.Endpoint.URL, Domain: s.Domain}
	return nil
}
