package main

import (
	"encoding/json"
	"errors"
	"strings"
)

// A local revocation is independent of every provider. The input is the
// existing owner's immutable snapshot; the only possible change removes
// a verified reference provider. Re-enabling requires fresh owner resolution.
func revokeReference(path, hash, provider string) ([]byte, error) {
	c, err := readCatalog(path, hash)
	if err != nil {
		return nil, err
	}
	if err = c.validate(); err != nil {
		return nil, err
	}
	var target string
	keep := make([]SourceSelection, 0, len(c.Sources))
	for _, s := range c.Sources {
		if s.Provider != provider {
			keep = append(keep, s)
			continue
		}
		if target != "" || !strings.HasPrefix(s.Target, "reference/") || len(s.Write) > 0 || (s.Family != "code" && s.Family != "graph") {
			return nil, errors.New("only a single reference source can be revoked")
		}
		target = s.Target
	}
	if target == "" || !label.MatchString(provider) {
		return nil, errors.New("reference not present: sync and list current references")
	}
	c.Sources = keep
	if c.Guide != nil {
		delete(c.Guide.Origins, provider)
		delete(c.Guide.Usage, provider)
	}
	inUse := false
	for _, s := range keep {
		if s.Target == target {
			inUse = true
		}
	}
	for _, b := range c.Bindings {
		if b.Target == target {
			inUse = true
		}
	}
	for _, m := range c.Methods {
		if m.Target == target {
			inUse = true
		}
	}
	if !inUse {
		for i, t := range c.Targets {
			if t.key() == target {
				c.Targets = append(c.Targets[:i], c.Targets[i+1:]...)
				break
			}
		}
	}
	if !c.current() {
		return nil, errors.New("selection changed during revocation")
	}
	return json.Marshal(c)
}
