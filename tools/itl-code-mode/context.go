package main

import (
	"os"
	"path/filepath"
	"strings"
)

func (c *Catalog) isReadOnly() bool {
	for _, m := range c.index {
		if m.Effect != "read" {
			return false
		}
	}
	return true
}

// These clients include tool descriptions, but drop initialize.instructions
// from the first model request. The client identity comes from the verified
// owner, never from initialize.clientInfo. Move only the public catalog card.
func (g *gateway) startupChannels() (string, string) {
	instructions := g.initialInstructions()
	search := "Discover allowed ITL operations by category, text or target. Use next as offset. No provider startup."
	if owner := g.catalog.owner; owner != nil {
		switch owner.client {
		case "kimi", "cline", "zcode", "pi":
			card := g.catalog.instructions()
			if rest, ok := strings.CutPrefix(instructions, card); ok {
				return strings.TrimPrefix(rest, "\n"), search + "\n" + card
			}
		}
	}
	return instructions, search
}

// The normal path uses the MCP initialize instructions. When the client also
// receives a managed startup block, suppress only an exact duplicate. Never
// return unrelated instruction text to MCP or to the JS process.
func (g *gateway) startupMap() string {
	card := g.catalog.instructions()
	if g.startupFile == "" {
		return card
	}
	stale := card + "\nITL startup map changed. Refresh the managed instructions and reload this client."
	if !filepath.IsAbs(g.startupFile) {
		return stale
	}
	switch strings.ToLower(filepath.Base(g.startupFile)) {
	case "agents.md", "claude.md", "qwen.md":
	default:
		return stale
	}
	f, e := os.Open(g.startupFile)
	if e != nil {
		return stale
	}
	defer f.Close()
	b, e := readLimited(f, 256<<10)
	if e != nil {
		return stale
	}
	text := strings.TrimPrefix(strings.ReplaceAll(string(b), "\r\n", "\n"), "\ufeff")
	if strings.Contains("\n"+text+"\n", "\n"+card+"\n") {
		return ""
	}
	return stale
}
