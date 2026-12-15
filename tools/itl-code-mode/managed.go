package main

import (
	"encoding/json"
	"errors"
	"path/filepath"
	"regexp"
	"strings"
)

type ownerPointer struct {
	SHA       string `json:"sha256"`
	Binary    string `json:"binarySha256"`
	Suspended bool   `json:"suspended,omitempty"`
}

type ownerSelection struct{ path, client, binary string }

var shaPattern = regexp.MustCompile("^[0-9a-f]{64}$")

func (o ownerSelection) resolve() (string, string, error) {
	invalid := errors.New("managed selection missing or changed: sync-client-mcp for this client and reload")
	if !filepath.IsAbs(o.path) || !strings.EqualFold(filepath.Base(o.path), "client-managed.json") || !label.MatchString(o.client) || !shaPattern.MatchString(o.binary) {
		return "", "", invalid
	}
	data, err := snapshot(o.path)
	var state struct {
		SchemaVersion int
		Owners        map[string][]string
		PathOwners    map[string]map[string][]string
		CodeMode      map[string]ownerPointer
	}
	if err != nil || json.Unmarshal(data, &state) != nil || state.SchemaVersion != 1 {
		return "", "", invalid
	}
	key := o.client + "/itl-code-mode"
	entry := state.CodeMode[key]
	keys := state.Owners[key]
	if o.client == "opencode" {
		for _, path := range []string{"opencode.jsonc", ".opencode/opencode.json", ".opencode/opencode.jsonc"} {
			keys = append(keys, state.PathOwners[key][path]...)
		}
	}
	if entry.Suspended || len(keys) != 1 || keys[0] != "itl" || !shaPattern.MatchString(entry.SHA) || entry.Binary != o.binary {
		return "", "", invalid
	}
	return filepath.Join(filepath.Dir(o.path), "code-mode", entry.SHA+".json"), entry.SHA, nil
}
func (o ownerSelection) load() (*Catalog, error) {
	path, hash, err := o.resolve()
	if err != nil {
		return nil, err
	}
	c, err := loadCatalog(path, hash)
	if err != nil {
		return nil, err
	}
	c.owner = &o
	if !c.current() {
		return nil, errors.New("selection changed during load: reload client")
	}
	return c, nil
}
