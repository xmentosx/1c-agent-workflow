package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func server(g *gateway) *mcp.Server {
	instructions, search := g.startupChannels()
	s := mcp.NewServer(&mcp.Implementation{Name: "itl", Version: version}, &mcp.ServerOptions{Instructions: instructions})
	session := rand.Text()
	closed := false
	mcp.AddTool(s, &mcp.Tool{Name: "search", Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true, OpenWorldHint: &closed}, Description: search}, func(ctx context.Context, r *mcp.CallToolRequest, in Search) (*mcp.CallToolResult, any, error) {
		if !g.catalog.current() {
			return nil, nil, errors.New("catalog changed: refresh the owner snapshot")
		}
		result, e := g.catalog.search(in)
		return nil, result, e
	})
	// Bind the execution boundary to the registered tool, never to client
	// metadata, a program argument or static inspection of JavaScript.
	register := func(name, description string, readOnly bool) {
		mcp.AddTool(s, &mcp.Tool{Name: name, Annotations: &mcp.ToolAnnotations{ReadOnlyHint: readOnly}, Description: description}, func(ctx context.Context, r *mcp.CallToolRequest, in Program) (*mcp.CallToolResult, any, error) {
			ctx, err := inherit(ctx, r.Params.Meta)
			if err != nil {
				return nil, nil, err
			}
			bound := *g
			bound.readsOnly = readOnly
			if bound.authorize == nil {
				bound.authorize = func(ctx context.Context, a action) bool { return confirmMutation(ctx, r.Session, a) }
			}
			return response(bound.execute(ctx, session, in.Code))
		})
	}
	register("execute", "Read via async ITL JavaScript. Check incomplete and outcomes. Request native images with {returnImages:true} as the method's second argument.", true)
	if !g.catalog.isReadOnly() {
		register("execute_write", "Run async ITL JavaScript containing writes. Each write requires consent. Check outcomes. Never replay an uncertain write.", false)
	}
	return s
}
func main() {
	if len(os.Args) == 2 && os.Args[1] == "--worker" {
		if worker() != nil {
			os.Exit(1)
		}
		return
	}
	state := flag.String("managed-state", "", "existing local client ownership record")
	client := flag.String("client", "", "owner client key")
	path := flag.String("catalog", "", "trusted local owner snapshot")
	hash := flag.String("sha256", "", "expected digest from the owner")
	binary := flag.String("binary-sha256", "", "expected executable digest from the owner")
	readOnly := flag.Bool("read-only", false, "restrict this managed session to granted reads")
	startupFile := flag.String("startup-file", "", "verified project instructions already carrying this exact map")
	drop := flag.String("drop-reference", "", "remove one selected reference without contacting providers")
	discover := flag.Bool("discover", false, "print a selected remote snapshot with granted schemas only and exit")
	probeLocal := flag.Bool("local-schemas", false, "during owner preparation only, list tools of already pinned non-IB local services")
	show := flag.Bool("map", false, "print compact route map and exit")
	contracts := flag.Bool("contracts", false, "print reviewed operations for owner selection without starting providers")
	ver := flag.Bool("version", false, "print version and exit")
	flag.Parse()
	if *ver {
		fmt.Println(version)
		return
	}
	exe, e := os.Executable()
	if e != nil || *binary == "" || !verifiedFile(exe, *binary) {
		fmt.Fprintln(os.Stderr, "verify the executable against the owner build before use")
		os.Exit(1)
	}
	if *drop != "" {
		if *contracts || *discover || *state != "" || *client != "" || *readOnly || *show || *probeLocal || *startupFile != "" {
			fmt.Fprintln(os.Stderr, "use --drop-reference with an explicit pinned snapshot only")
			os.Exit(1)
		}
		data, err := revokeReference(*path, *hash, *drop)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		if _, err = os.Stdout.Write(data); err != nil {
			os.Exit(1)
		}
		return
	}
	if *contracts {
		out := Object{}
		for family, f := range families() {
			e := knownEffects[family]
			out[family] = Object{"server": f.Server, "policy": f.Policy, "read": strings.Fields(e.read), "write": strings.Fields(e.mutate)}
		}
		if json.NewEncoder(os.Stdout).Encode(out) != nil {
			os.Exit(1)
		}
		return
	}
	if (*state != "" || *client != "") && (*state == "" || *client == "" || *path != "" || *hash != "" || *discover) {
		fmt.Fprintln(os.Stderr, "use the managed owner or one explicit owner snapshot")
		os.Exit(1)
	}
	if *probeLocal && !*discover {
		fmt.Fprintln(os.Stderr, "use --local-schemas with --discover only")
		os.Exit(1)
	}
	if *discover {
		if *show || *readOnly || *startupFile != "" {
			fmt.Fprintln(os.Stderr, "use --discover only with the owner snapshot and its digests")
			os.Exit(1)
		}
		prepared, err := prepareOwnerSnapshot(context.Background(), *path, *hash, *probeLocal)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		if _, err = os.Stdout.Write(prepared); err != nil {
			os.Exit(1)
		}
		return
	}
	var c *Catalog
	if *state != "" {
		c, e = (ownerSelection{*state, *client, *binary}).load()
	} else {
		c, e = loadCatalog(*path, *hash)
	}
	if e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
	if *readOnly {
		c.restrictReads()
	}
	if *show {
		fmt.Println(c.instructions())
		return
	}
	pool := newLocalPool(c)
	g := &gateway{catalog: c, invoke: pool.invoke, executableHash: *binary, startupFile: *startupFile}
	e = server(g).Run(context.Background(), &mcp.StdioTransport{})
	pool.close()
	if e != nil {
		fmt.Fprintln(os.Stderr, "MCP transport ended")
		os.Exit(1)
	}
}
