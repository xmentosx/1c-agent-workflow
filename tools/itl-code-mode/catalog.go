package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"regexp"
	"sort"
	"strings"

	"github.com/google/jsonschema-go/jsonschema"
)

const version = "0.1.0-dev"
const maxManifest = 4 << 20
const maxSchema = 16 << 10
const maxValue = 128 << 10
const maxProgram = 32 << 10
const maxResult = 32 << 10
const maxCalls = 24
const parallel = 4
const maxFrame = 256 << 10

type Object = map[string]any
type Target struct {
	Kind       string   `json:"kind"`
	ID         string   `json:"id"`
	Version    string   `json:"version,omitempty"`
	Layer      string   `json:"layer,omitempty"`
	Freshness  string   `json:"freshness,omitempty"`
	Components []string `json:"components,omitempty"`
}

func (t Target) key() string { return t.Kind + "/" + t.ID }

type Method struct {
	Family      string          `json:"family,omitempty"`
	Category    string          `json:"category"`
	Name        string          `json:"name"`
	Description string          `json:"description"`
	Example     string          `json:"example,omitempty"`
	Effect      string          `json:"effect"`
	Input       json.RawMessage `json:"input"`
	Target      string          `json:"target"`
	// Provider fields are never sent to the interpreter.
	Provider string `json:"provider"`
	Tool     string `json:"tool"`
	Fixed    Object `json:"fixed,omitempty"`
	Policy   string `json:"policy"`
	resolved *jsonschema.Resolved
}

func (m Method) key() string { return m.Target + "/" + m.Category + "." + m.Name }

type Provider struct {
	Transport string `json:"transport"`
	Endpoint  string `json:"endpoint"`
	Domain    string `json:"domain"`
}
type Category struct {
	Purpose string `json:"purpose"`
	Route   string `json:"route"`
}
type Catalog struct {
	Guide           *productGuide `json:"guide,omitempty"`
	owner           *ownerSelection
	invalidPolicies map[string]bool
	MemoryAtStart   bool                     `json:"memoryAtStart,omitempty"`
	Local           map[string]LocalEndpoint `json:"local,omitempty"`
	Format          int                      `json:"format"`
	Selected        string                   `json:"selected,omitempty"`
	Targets         []Target                 `json:"targets"`
	Providers       map[string]Provider      `json:"providers"`
	Categories      map[string]Category      `json:"categories"`
	Methods         []Method                 `json:"methods,omitempty"`
	Sources         []SourceSelection        `json:"sources,omitempty"`
	Bindings        []Binding                `json:"bindings,omitempty"`
	index           map[string]*Method
	targets         map[string]Target
	digest          string
	path            string
}

var ident = regexp.MustCompile("^[A-Za-z_][A-Za-z0-9_]{0,62}$")
var label = regexp.MustCompile("^[[:alnum:]_А-Яа-яЁё.-]{1,90}$")

func validID(s string) bool {
	return ident.MatchString(s) && s != "constructor" && s != "then" && s != "__proto__" && s != "prototype" && s != "id" && s != "kind"
}
func digest(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }
func readLimited(r io.Reader, n int) ([]byte, error) {
	b, e := io.ReadAll(io.LimitReader(r, int64(n+1)))
	if len(b) > n {
		return nil, errors.New("size limit")
	}
	return b, e
}
func snapshot(path string) ([]byte, error) {
	f, e := os.Open(path)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	return readLimited(f, maxManifest)
}
func readCatalog(path, sha string) (*Catalog, error) {
	b, e := snapshot(path)
	if e != nil || sha == "" || digest(b) != sha {
		return nil, errors.New("catalog unavailable or changed: refresh the owner snapshot")
	}
	c := &Catalog{path: path, digest: sha}
	d := json.NewDecoder(bytes.NewReader(b))
	d.DisallowUnknownFields()
	if e = d.Decode(c); e != nil || d.Decode(new(any)) != io.EOF || c.Format != 1 {
		return nil, errors.New("invalid catalog")
	}
	return c, nil
}
func loadCatalog(path, sha string) (*Catalog, error) {
	c, e := readCatalog(path, sha)
	if e != nil {
		return nil, e
	}
	for _, source := range c.Sources {
		if err := c.bindingError(c.attach(source)); err != nil {
			return nil, err
		}
	}
	for _, binding := range c.Bindings {
		if e = c.bindingError(c.bind(binding)); e != nil {
			return nil, e
		}
	}
	if e = c.validate(); e != nil {
		return nil, e
	}
	return c, nil
}
func (c *Catalog) current() bool {
	if c.owner != nil {
		_, hash, err := c.owner.resolve()
		if err != nil || hash != c.digest {
			return false
		}
	}
	b, e := snapshot(c.path)
	return e == nil && digest(b) == c.digest
}
func (c *Catalog) validate() error {
	c.index = map[string]*Method{}
	c.targets = map[string]Target{}
	for _, t := range c.Targets {
		switch t.Kind {
		case "component", "reference", "environment", "shared":
		default:
			return errors.New("unknown target kind")
		}
		if !label.MatchString(t.ID) || c.targets[t.key()].ID != "" || len(t.Version)+len(t.Layer)+len(t.Freshness) > 256 {
			return errors.New("invalid or duplicate target")
		}
		c.targets[t.key()] = t
	}
	if err := c.validateGuide(); err != nil {
		return err
	}
	if c.Selected != "" && c.targets["component/"+c.Selected].ID == "" {
		return errors.New("unknown selected component")
	}
	for _, t := range c.Targets {
		if t.Kind == "environment" && len(t.Components) == 0 {
			return errors.New("environment has no linked component")
		}
		for _, id := range t.Components {
			if c.targets["component/"+id].ID == "" {
				return errors.New("invalid component link")
			}
		}
	}
	for id, ep := range c.Local {
		if !label.MatchString(id) || c.Providers[id].Transport != "stdio" || c.Providers[id].Endpoint != ep.Server {
			return errors.New("unbound local endpoint")
		}
		if e := ep.validate(); e != nil {
			return e
		}
	}
	for id, p := range c.Providers {
		if p.Transport == "stdio" {
			if _, ok := c.Local[id]; !ok || !label.MatchString(p.Domain) {
				return errors.New("missing managed endpoint or domain")
			}
			continue
		}
		u, e := url.Parse(p.Endpoint)
		if !label.MatchString(id) || !label.MatchString(p.Domain) || e != nil || u.Hostname() == "" || u.User != nil || u.Fragment != "" || u.RawQuery != "" || (u.Scheme != "https" && u.Scheme != "http") || (p.Transport != "mcp" && p.Transport != "http") {
			return errors.New("invalid provider")
		}
	}
	familyMap := families()
	for i := range c.Methods {
		m := &c.Methods[i]
		if m.Policy == "off" {
			continue
		}
		if m.Family != "" {
			family, ok := familyMap[m.Family]
			if !ok {
				return errors.New("unknown family")
			}
			if family.Policy != "" {
				mode, err := family.policyMode(m.Policy)
				if err != nil {
					c.blockInvalid(family.Policy)
					continue
				}
				if mode == "off" {
					continue
				}
				m.Policy = mode
			}
		}
		cat, ok := c.Categories[m.Category]
		if !ok || m.Category == "products" || m.Category == "project" || m.Category == "component" || m.Category == "catalog" || m.Category == "environment" || m.Category == "shared" || !validID(m.Category) || !validID(m.Name) || len(cat.Purpose) == 0 || len(cat.Route) == 0 || len(cat.Route)+len(cat.Purpose) > 512 || len(m.Description) == 0 || len(m.Description)+len(m.Example) > 2048 || !label.MatchString(m.Tool) {
			return fmt.Errorf("invalid method %d", i)
		}
		t, ok := c.targets[m.Target]
		if m.Family != "" {
			f, exists := familyMap[m.Family]
			if !exists || f.Category != m.Category {
				return errors.New("category does not match family")
			}
			if err := checkNativeBinding(m, t); err != nil {
				return err
			}
			if (f.Facade || m.Family == "data") && t.Kind != "environment" {
				return errors.New("explicit environment required")
			}
		}
		if loc, managed := c.Local[m.Provider]; managed && m.Family != loc.Family {
			return errors.New("local method belongs to another family")
		}
		if !ok || c.Providers[m.Provider].Domain == "" || c.index[m.key()] != nil {
			return errors.New("unknown or duplicate binding")
		}
		if m.Policy != "auto" && m.Policy != "required" {
			return errors.New("invalid policy")
		}
		if m.Effect != "read" && m.Effect != "write" {
			return errors.New("unclassified effect")
		}
		if t.Kind == "reference" && m.Effect != "read" {
			return errors.New("reference cannot be a write target")
		}
		var s jsonschema.Schema
		if len(m.Input) > maxSchema || json.Unmarshal(m.Input, &s) != nil || s.Type != "object" {
			return errors.New("object input schema required")
		}
		var e error
		m.resolved, e = s.Resolve(nil)
		if e != nil {
			return e
		}
		c.index[m.key()] = m
	}
	return nil
}

type Search struct {
	Query   string   `json:"query,omitempty" jsonschema:"Category, purpose or comma-separated methods, e.g. graph.search_code,code.search_function."`
	Target  string   `json:"target,omitempty" jsonschema:"One exact kind/id, for example component/pm5."`
	Targets []string `json:"targets,omitempty" jsonschema:"Several exact kind/id values instead of target. Omit both to search all granted routes."`
	Offset  int      `json:"offset,omitempty"`
}
type Card struct {
	Target      Target          `json:"target"`
	Category    string          `json:"category"`
	Name        string          `json:"name"`
	Description string          `json:"description"`
	Effect      string          `json:"effect"`
	Policy      string          `json:"policy"`
	Example     string          `json:"example,omitempty"`
	Input       json.RawMessage `json:"input"`
	Fixed       []string        `json:"boundArguments,omitempty"`
	Call        string          `json:"call"`
}

func (c *Catalog) search(in Search) (Object, error) {
	if in.Offset < 0 || len(in.Query) > 256 {
		return nil, errors.New("use a shorter query and nonnegative offset")
	}
	// Scope discovery to the requested union. Never treat an empty selection
	// as the unfiltered catalog, or expand it to a related product.
	var targets map[string]bool
	if in.Targets != nil {
		if in.Target != "" || len(in.Targets) == 0 || len(in.Targets) > maxCalls {
			return nil, fmt.Errorf("use target or 1 to %d exact targets, not both", maxCalls)
		}
		targets = make(map[string]bool, len(in.Targets))
		for _, id := range in.Targets {
			if id == "" || targets[id] {
				return nil, errors.New("use distinct nonempty kind/id values in targets")
			}
			targets[id] = true
		}
	}
	var keys []string
	familiesByName := families()
	queries := strings.Split(strings.ToLower(in.Query), ",")
	if len(queries) > 8 {
		return nil, errors.New("use at most eight comma-separated alternatives")
	}
	// A provider may mention a different method in its description. An exact
	// operation query should not fill the page with those incidental matches.
	// Resolve each alternative separately, inside the caller's target filter.
	inScope := func(m *Method) bool {
		return (in.Target == "" || m.Target == in.Target) && (targets == nil || targets[m.Target])
	}
	exact := make(map[string]bool)
	var sets [][]string
	for _, q := range queries {
		q = strings.TrimSpace(q)
		if q == "" {
			continue
		}
		for _, m := range c.index {
			if inScope(m) && (strings.EqualFold(q, m.Name) || strings.EqualFold(q, m.Category+"."+m.Name)) {
				exact[q] = true
				break
			}
		}
		if terms := strings.Fields(q); !exact[q] && len(terms) > 0 {
			sets = append(sets, terms)
		}
	}
	for k, m := range c.index {
		if !inScope(m) {
			continue
		}
		if exact[strings.ToLower(m.Name)] || exact[strings.ToLower(m.Category+"."+m.Name)] {
			keys = append(keys, k)
			continue
		}
		if len(sets) == 0 && len(exact) != 0 {
			continue
		}
		f := familiesByName[m.Family]
		pool := strings.ToLower(strings.Join([]string{k, m.Tool, m.Description, c.Categories[m.Category].Purpose, f.Server, m.Family}, " "))
		matched := len(sets) == 0
		for _, terms := range sets {
			matched = true
			for _, term := range terms {
				if !strings.Contains(pool, term) {
					matched = false
					break
				}
			}
			if matched {
				break
			}
		}
		if matched {
			keys = append(keys, k)
		}
	}
	// Match an exact API operation before incidental mentions in descriptions.
	score := func(m *Method) int {
		rank := 3
		for _, phrase := range queries {
			q := strings.TrimSpace(phrase)
			if q == strings.ToLower(m.Name) || q == strings.ToLower(m.Category+"."+m.Name) {
				return 0
			}
			if q == strings.ToLower(m.Tool) && m.Name != "checkpoint" {
				rank = 1
			}
			if q == strings.ToLower(m.Category) && rank > 2 {
				rank = 2
			}
		}
		return rank
	}
	sort.Slice(keys, func(i, j int) bool {
		a, b := score(c.index[keys[i]]), score(c.index[keys[j]])
		if a == b {
			return keys[i] < keys[j]
		}
		return a < b
	})
	cards := []Card{}
	n := 0
	for i := in.Offset; i < len(keys) && len(cards) < 6; i++ {
		m := c.index[keys[i]]
		var fixed []string
		for name := range m.Fixed {
			fixed = append(fixed, name)
		}
		sort.Strings(fixed)
		t := c.targets[m.Target]
		receiver := t.Kind
		if receiver == "reference" {
			receiver = "catalog.config"
		}
		call := fmt.Sprintf("await itl.%s(%q).%s.%s(args)", receiver, t.ID, m.Category, m.Name)
		card := Card{t, m.Category, m.Name, m.Description, m.Effect, m.Policy, m.Example, m.Input, fixed, call}
		b, _ := json.Marshal(card)
		if n+len(b) > maxResult {
			if len(cards) == 0 {
				return nil, errors.New("schema exceeds the page budget: check the adapter contract")
			}
			break
		}
		n += len(b)
		cards = append(cards, card)
	}
	res := Object{"methods": cards, "total": len(keys)}
	if in.Offset < len(keys)-len(cards) {
		res["next"] = in.Offset + len(cards)
	}
	return res, nil
}

func (c *Catalog) restrictReads() {
	for key, m := range c.index {
		if m.Effect != "read" || m.Tool == "modify_1c_code" || m.Tool == "rewrite_1c_code" {
			delete(c.index, key)
		}
	}
}

// Render from the authorized projection only. Never include full schemas or endpoints.
func (c *Catalog) hasMemoryStatus() bool {
	for _, m := range c.index {
		if m.Family == "cognee" && m.Name == "status" && m.Tool == "memory_status" && m.Effect == "read" {
			return true
		}
	}
	return false
}

func (c *Catalog) instructions() string {
	names := map[string]bool{}
	for _, m := range c.index {
		names[m.Category] = true
	}
	var lines, index []string
	for category := range names {
		index = append(index, category)
		v := c.Categories[category]
		lines = append(lines, category+" — "+v.Purpose+". "+v.Route)
	}
	for _, t := range c.Targets {
		if t.Kind == "component" {
			item := strings.TrimSpace(t.key() + " " + t.Version)
			if t.Layer == "extension" && len(t.Components) > 0 {
				item += " → " + strings.Join(t.Components, ", ")
			}
			lines = append(lines, item)
		}
	}
	if c.Selected != "" {
		lines = append(lines, "Selected component: "+c.Selected)
	}
	for key := range c.invalidPolicies {
		lines = append(lines, "Invalid "+key+": correct the selected policy and refresh. Only its dependent operations are blocked.")
	}
	sort.Strings(lines)
	lines = append(lines, c.productMap()...)
	sort.Strings(index)
	// Some clients show only a short prefix of initialize.instructions to
	// deferred models. Keep the category index before any guidance.
	head := "ITL [" + strings.Join(index, ", ") + "] — search signatures, execute an async JavaScript body. Routes require live verification."
	if c.isReadOnly() {
		head += " This session has read-only ITL methods."
	} else {
		head += " Use execute for reads only, execute_write for programs containing writes. Each write requires consent."
	}
	if c.hasMemoryStatus() {
		head += " At session start use itl.memory.status({}) unless a scoped status was delivered. Do not substitute recall."
	}
	if names["graph"] || names["code"] || names["syntax"] || names["checker"] {
		head += " Before the first 1C call read mcp-policy, tool-policy, mcp-1c-tools and the operation skill. Scope every call by component."
	}
	return head + "\n" + strings.Join(lines, "\n")
}
