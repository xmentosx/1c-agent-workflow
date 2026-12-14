package main

import (
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strings"
)

// The registry owner evaluates product applicability. This view cannot grant
// a method, change the selected target or choose a memory dataset.
type usageInfo struct {
	Role        string `json:"role"`
	Limitations string `json:"limitations,omitempty"`
}
type productGuide struct {
	Usage      map[string]usageInfo     `json:"usage,omitempty"`
	Products   map[string]productInfo   `json:"products"`
	Components map[string]componentInfo `json:"components"`
	Origins    map[string]string        `json:"origins,omitempty"`
	Areas      map[string]areaInfo      `json:"areas"`
}
type productInfo struct {
	Name      string        `json:"name"`
	Relations []productEdge `json:"relations"`
}
type productEdge struct {
	From string `json:"from"`
	Type string `json:"type"`
	To   string `json:"to"`
}
type componentInfo struct {
	Product    string `json:"product"`
	Local      bool   `json:"local"`
	Customized *bool  `json:"customized"`
	Version    string `json:"version,omitempty"`
}
type areaInfo struct {
	Title       string               `json:"title"`
	Products    map[string]string    `json:"products"`
	Components  map[string]areaState `json:"components"`
	MemoryHome  string               `json:"memoryHome,omitempty"`
	Limitations string               `json:"limitations,omitempty"`
}
type areaState struct {
	Status string `json:"status"`
	Reason string `json:"reason"`
}
type productRoute struct {
	Usage     *usageInfo `json:"usage,omitempty"`
	Target    string     `json:"target"`
	Family    string     `json:"family"`
	Origin    string     `json:"origin,omitempty"`
	Version   string     `json:"version,omitempty"`
	Freshness string     `json:"freshness,omitempty"`
}

var productName = regexp.MustCompile(`^[\p{L}\p{N} ._:+()/-]{1,90}$`)

func (c *Catalog) validateGuide() error {
	g := c.Guide
	if g == nil {
		return nil
	}
	bad := errors.New("invalid or oversized product guide: refresh the owner catalog")
	if b, e := json.Marshal(g); e != nil || len(b) > 128<<10 {
		return bad
	}
	for id, p := range g.Products {
		if !label.MatchString(id) || !productName.MatchString(p.Name) {
			return bad
		}
		for _, link := range p.Relations {
			if link.From != id || g.Products[link.To].Name == "" || (link.Type != "derivedFrom" && link.Type != "contains" && link.Type != "requires") {
				return bad
			}
		}
	}
	for id, v := range g.Components {
		if c.targets["component/"+id].ID == "" || g.Products[v.Product].Name == "" {
			return bad
		}
	}
	for _, id := range g.Origins {
		if g.Products[id].Name == "" {
			return bad
		}
	}
	return nil
}
func (c *Catalog) routes() []productRoute {
	seen := map[string]bool{}
	routes := []productRoute{}
	for _, m := range c.index {
		if m.Family != "code" && m.Family != "graph" {
			continue
		}
		key := m.Target + "/" + m.Family
		if seen[key] {
			continue
		}
		seen[key] = true
		t := c.targets[m.Target]
		r := productRoute{Target: m.Target, Family: m.Family, Version: t.Version, Freshness: t.Freshness}
		if c.Guide != nil {
			r.Origin = c.Guide.Origins[m.Provider]
			if info, ok := c.Guide.Usage[m.Provider]; ok {
				r.Usage = &info
			}
		}
		routes = append(routes, r)
	}
	sort.Slice(routes, func(i, j int) bool {
		return routes[i].Target+"/"+routes[i].Family < routes[j].Target+"/"+routes[j].Family
	})
	return routes
}
func (c *Catalog) productMap() []string {
	g := c.Guide
	routes := c.routes()
	if len(routes) == 0 && g == nil {
		return nil
	}
	var entries []string
	needed := map[string]bool{}
	if g != nil {
		for id, comp := range g.Components {
			needed[comp.Product] = true
			s := "component/" + id + " = " + comp.Product
			if comp.Local {
				s += " (локальный проект)"
			}
			if comp.Customized != nil && *comp.Customized {
				s += " (доработки)"
			}
			entries = append(entries, s)
		}
		for {
			old := len(needed)
			for id := range needed {
				for _, e := range g.Products[id].Relations {
					needed[e.To] = true
				}
			}
			if old == len(needed) {
				break
			}
		}
	}
	groups := map[string][]string{}
	for _, r := range routes {
		k := r.Target
		if r.Origin != "" {
			needed[r.Origin] = true
			k += " ← " + r.Origin
			if r.Usage != nil && (r.Usage.Role == "base-product" || r.Usage.Role == "reference-product") {
				k += " (заимствованный индекс, только справка)"
			}
		}
		groups[k] = append(groups[k], r.Family)
	}
	for k, v := range groups {
		entries = append(entries, k+" ["+strings.Join(v, ",")+"]")
	}
	if g != nil {
		for id := range needed {
			p := g.Products[id]
			line := id + " = " + p.Name
			for _, edge := range p.Relations {
				line += ", " + map[string]string{"derivedFrom": "происходит от", "contains": "включает", "requires": "требует"}[edge.Type] + " " + edge.To
				if edge.Type == "derivedFrom" {
					line += " (часть функций может отсутствовать)"
				}
			}
			entries = append(entries, line)
		}
	}
	sort.Strings(entries)
	lines := []string{"itl.products.routes() — индексы. .list(), .components(), .describe(id), .relations(id), .compare(a,b), .applicability(area,id)."}
	if g != nil {
		var hints []string
		for id, comp := range g.Components {
			if !comp.Local {
				continue
			}
			var exact, related []string
			for _, route := range routes {
				if route.Family != "graph" && route.Family != "code" || !strings.HasPrefix(route.Target, "reference/") {
					continue
				}
				x := route.Target + "." + route.Family
				if route.Origin == comp.Product {
					exact = append(exact, x)
					continue
				}
				for _, edge := range g.Products[comp.Product].Relations {
					if edge.To == route.Origin && edge.Type != "requires" {
						related = append(related, x)
					}
				}
			}
			if len(exact) == 0 {
				exact = related
			}
			if len(exact) > 0 && len(exact) <= 6 {
				hints = append(hints, "Справка для "+id+": "+strings.Join(exact, ", "))
			}
		}
		sort.Strings(hints)
		lines = append(lines, hints...)
	}
	if len(routes) > 0 {
		lines = append(lines, "Анализ 1С: сначала Graph → Code своего компонента. Для аналогов и при отсутствии своего индекса используй разрешённую справку itl.catalog.config(id). Сверяй адресно локальные отличия. Текст и подсчёты — по mcp-first-search. Родство не гарантирует наличия функции и не даёт прав.")
	}
	n := 0
	for _, s := range entries {
		n += len(s) + 1
		if n > 1650 {
			lines = append(lines, "Полный список — itl.products.routes() и .list().")
			break
		}
		lines = append(lines, s)
	}
	return lines
}
