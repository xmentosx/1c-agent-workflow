package main

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
)

//go:embed families.json
var familyJSON []byte

type family struct {
	Server, Category, Policy, Purpose, Route string
	Facade                                   bool
}

var families = sync.OnceValue(func() map[string]family {
	var f map[string]family
	if err := json.Unmarshal(familyJSON, &f); err != nil {
		panic(err)
	}
	return f
})

func (c *Catalog) blockInvalid(key string) {
	if c.invalidPolicies == nil {
		c.invalidPolicies = map[string]bool{}
	}
	c.invalidPolicies[key] = true
}

type policyFailure struct{ key string }

func (e policyFailure) Error() string { return fmt.Sprintf("invalid %s", e.key) }
func (f family) policyMode(project string) (string, error) {
	mode := "auto"
	if f.Policy == "" {
		return mode, nil
	}
	for _, v := range []string{project, os.Getenv(f.Policy)} {
		switch strings.ToLower(strings.TrimSpace(v)) {
		case "off":
			return "off", nil
		case "required":
			mode = "required"
		case "auto", "":
		default:
			return "", policyFailure{f.Policy}
		}
	}
	return mode, nil
}
func (c *Catalog) bindingError(err error) error {
	var invalid policyFailure
	if errors.As(err, &invalid) {
		c.blockInvalid(invalid.key)
		return nil
	}
	return err
}

// Binding is an adapter input from the trusted owner. It contains no executable,
// credentials or independently persisted copy of the project composition.
type Binding struct {
	Intersect                bool `json:"intersect,omitempty"`
	Checkpoint               bool `json:"checkpoint,omitempty"`
	Family, Target, Provider string
	Policy                   map[string]string
	// Grants are explicit per native method. No automatic effect inference from names.
	Grants map[string]Grant
	Tools  []Descriptor
}
type Grant struct {
	Effect string
	Fixed  Object
}
type Descriptor struct {
	Name        string          `json:"name"`
	Description string          `json:"description"`
	Input       json.RawMessage `json:"inputSchema"`
}

// Bind only a qualified catalog and exact operations allowed for this target.
// Newly published tools never inherit the permissions of another method.
func (c *Catalog) bind(b Binding) error {
	f, ok := families()[b.Family]
	if !ok {
		return errors.New("unknown family")
	}
	mode, err := f.policyMode(b.Policy[f.Policy])
	if err != nil || mode == "off" {
		return err
	}
	return c.bindOperations(b, f, mode)
}

func (c *Catalog) bindOperations(b Binding, f family, mode string) error {
	if (f.Facade || b.Family == "data") && !strings.HasPrefix(b.Target, "environment/") {
		return errors.New("select an exact environment")
	}
	var planned []Method
	seen := map[string]bool{}
	for _, d := range b.Tools {
		grant, ok := b.Grants[d.Name]
		if !ok {
			continue
		}
		if seen[d.Name] || d.Name == "call_tool" || d.Name == "resolve_tool" {
			return errors.New("duplicate or unscoped method")
		}
		seen[d.Name] = true
		if grant.Effect != "read" && grant.Effect != "write" {
			return errors.New("explicit method effect required")
		}
		name := d.Name
		if b.Family == "cognee" {
			switch d.Name {
			case "memory_status":
				name = "status"
			case "retire_note":
				name = "retire"
			case "remember":
			case "recall":
			default:
				return errors.New("unknown scoped memory method")
			}
			if (name == "remember" || name == "retire") && grant.Effect != "write" {
				return errors.New("memory mutation requires write permission")
			}
		}
		desc := []rune(d.Description)
		if len(desc) > 320 {
			desc = append(desc[:319], '…')
		}
		planned = append(planned, Method{Target: b.Target, Provider: b.Provider, Name: name, Category: f.Category, Policy: mode, Description: string(desc), Input: d.Input, Tool: d.Name, Fixed: grant.Fixed, Effect: grant.Effect, Family: b.Family})
	}
	if b.Checkpoint {
		if b.Family != "cognee" || !seen["memory_status"] {
			return errors.New("checkpoint requires an explicit scoped status binding")
		}
		for _, m := range planned {
			if m.Tool == "memory_status" {
				m.Name = "checkpoint"
				m.Effect = "write"
				m.Description = "Save a private task checkpoint. Pass only checkpoint with goal, constraints, nextStep, proofs."
				planned = append(planned, m)
				break
			}
		}
	}
	if len(seen) != len(b.Grants) {
		return errors.New("granted method missing in qualified catalog")
	}
	if len(planned) == 0 {
		return nil
	}
	if c.Categories == nil {
		c.Categories = map[string]Category{}
	}
	c.Categories[f.Category] = Category{Purpose: f.Purpose, Route: f.Route}
	c.Methods = append(c.Methods, planned...)
	return nil
}
