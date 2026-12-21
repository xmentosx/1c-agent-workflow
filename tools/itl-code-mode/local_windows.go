package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Only the existing local endpoint owner supplies these launch arguments.
// Local command lines are not part of SDK calls or search results.
type LocalEndpoint struct {
	Family         string            `json:"family"`
	Server         string            `json:"server"`
	Command        string            `json:"command"`
	SHA256         string            `json:"sha256"`
	Args           []string          `json:"args"`
	Pins           map[string]string `json:"pins,omitempty"`
	Session        string            `json:"session,omitempty"`
	StartupSeconds int               `json:"startupTimeoutSeconds"`
	TimeoutSeconds int               `json:"toolTimeoutSeconds"`
}

var wheel = regexp.MustCompile("^windows-mcp @ https://files[.]pythonhosted[.]org/packages/[a-zA-Z0-9._/-]+[.]whl#sha256=[a-fA-F0-9]{64}$")

// Keep the owner timeout for an available long-running UI lane. Individual
// calls still use their own tighter deadline. Parent cancellation wins.
func (c *Catalog) executionBudget() time.Duration {
	seconds := 300
	for _, m := range c.index {
		if ep, ok := c.Local[m.Provider]; ok && ep.TimeoutSeconds > seconds {
			seconds = ep.TimeoutSeconds
		}
	}
	return time.Duration(seconds) * time.Second
}

func (l LocalEndpoint) validate() error {
	if !filepath.IsAbs(l.Command) || len(l.SHA256) != 64 || l.StartupSeconds < 1 || l.StartupSeconds > 300 || l.TimeoutSeconds < 1 || l.TimeoutSeconds > 86400 {
		return errors.New("invalid launch contract or budgets")
	}
	f, ok := families()[l.Family]
	if !ok {
		return errors.New("unknown local family")
	}
	if l.Server != f.Server {
		prefix := "itl-" + l.Family + "-aux-"
		if !f.Facade || !strings.HasPrefix(l.Server, prefix) || !label.MatchString(strings.TrimPrefix(l.Server, prefix)) {
			return errors.New("unexpected local server identity")
		}
	}
	a := l.Args
	exe := strings.ToLower(filepath.Base(l.Command))
	pinned := func(p string) bool { return filepath.IsAbs(p) && len(l.Pins[p]) == 64 }
	switch l.Family {
	case "cognee":
		if !strings.EqualFold(l.Command, filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")) || len(a) != 10 ||
			strings.Join(a[:5], " ") != "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File" || !pinned(a[5]) || filepath.Base(a[5]) != "cognee-memory-mcp.ps1" || a[6] != "-BindingPath" || !filepath.IsAbs(a[7]) || a[8] != "-Client" || !label.MatchString(a[9]) {
			return errors.New("use the scoped memory owner's endpoint")
		}
	case "roctup", "vanessa-ui":
		relay := len(a) == 4 && a[0] == "--project-root" && filepath.IsAbs(a[1]) && a[2] == "--server" && a[3] == l.Server &&
			pinned(filepath.Join(a[1], ".agent-1c", "mcp", "ondemand", "launch", l.Server+".json"))
		direct := len(a) == 13 && a[0] == "serve" && a[1] == "--family" && a[2] == l.Family && a[3] == "--project-root" && filepath.IsAbs(a[4]) && a[5] == "--catalog" && pinned(a[6]) && a[7] == "--helper" && pinned(a[8]) && a[9] == "--surface" && a[10] == "gateway" && a[11] == "--idle-timeout" && a[12] == "10m"
		if (!direct && !relay) || (direct && exe != "itl-ondemand-mcp-windows-amd64.exe") || (relay && exe != "itl-ondemand-relay-windows-amd64.exe") {
			return errors.New("use the exact owner relay or facade descriptor")
		}
	case "agent-browser":
		if exe != "agent-browser-win32-x64.exe" || len(a) != 1 || a[0] != "mcp" || !label.MatchString(l.Session) {
			return errors.New("select the pinned native agent-browser and worktree session")
		}
	case "windows-mcp":
		if exe != "uvx.exe" || len(a) != 4 || a[0] != "--from" || !wheel.MatchString(a[1]) || a[2] != "windows-mcp" || a[3] != "serve" {
			return errors.New("use the hash-pinned Windows MCP owner descriptor")
		}
	default:
		return errors.New("unsupported managed process")
	}
	return nil
}

func (l LocalEndpoint) verify() error {
	if err := l.validate(); err != nil {
		return err
	}
	if !verifiedFile(l.Command, strings.ToLower(l.SHA256)) {
		return errors.New("executable hash mismatch")
	}
	for path, sha := range l.Pins {
		if !filepath.IsAbs(path) || !verifiedFile(path, strings.ToLower(sha)) {
			return errors.New("managed input changed")
		}
	}
	return nil
}
func (l LocalEndpoint) connect(ctx context.Context) (*mcp.ClientSession, error) {
	if e := l.verify(); e != nil {
		return nil, e
	}
	cmd := exec.Command(l.Command, l.Args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	cmd.Env = localEnvironment()
	if l.Family == "agent-browser" {
		cmd.Env = append(cmd.Env, "AGENT_BROWSER_SESSION="+l.Session)
	}
	if l.Family == "windows-mcp" {
		cmd.Env = append(cmd.Env, "ANONYMIZED_TELEMETRY=false", "UV_OFFLINE=1")
	}
	cl := mcp.NewClient(&mcp.Implementation{Name: "itl", Version: version}, nil)
	deadline, cancel := context.WithTimeout(ctx, time.Duration(l.StartupSeconds)*time.Second)
	defer cancel()
	transport := &mcp.CommandTransport{Command: cmd, TerminateDuration: time.Minute}
	cs, e := cl.Connect(deadline, transport, nil)
	if e != nil {
		return nil, fmt.Errorf("could not initialize %s through its owner", l.Server)
	}
	return cs, nil
}

// Owned stdio processes are kept per endpoint and MCP session. The scoped
// frontend tracks context notices between calls. Do not lose that state by
// creating another process per SDK method, or fall back to another target.
type localSession struct {
	endpoint LocalEndpoint
	token    chan struct{}
	session  *mcp.ClientSession
}
type localPool struct{ entries map[string]*localSession }

func newLocalPool(c *Catalog) *localPool {
	p := &localPool{entries: map[string]*localSession{}}
	for id, ep := range c.Local {
		p.entries[id] = &localSession{endpoint: ep, token: make(chan struct{}, 1)}
	}
	return p
}
func (p *localPool) close() {
	var wg sync.WaitGroup
	for _, s := range p.entries {
		wg.Add(1)
		go func() {
			defer wg.Done()
			s.token <- struct{}{}
			defer func() { <-s.token }()
			if s.session != nil {
				s.session.Close()
				s.session = nil
			}
		}()
	}
	wg.Wait()
}
func (p *localPool) invoke(ctx context.Context, a action) reply {
	if a.Provider.Transport != "stdio" {
		return invokeProvider(ctx, a)
	}
	h := p.entries[a.Method.Provider]
	if h == nil || h.endpoint.Family != a.Method.Family {
		return reply{Error: "unbound local service"}
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(h.endpoint.TimeoutSeconds)*time.Second)
	defer cancel()
	select {
	case h.token <- struct{}{}:
		defer func() { <-h.token }()
	case <-ctx.Done():
		return reply{Error: "cancelled"}
	}
	if !a.mayDispatch(ctx) {
		return staleAction()
	}
	if h.session == nil {
		var e error
		h.session, e = h.endpoint.connect(ctx)
		if e != nil {
			return reply{Error: "local initialization failed"}
		}
	} else if h.endpoint.verify() != nil {
		return reply{Error: "local inputs changed"}
	}
	return callSession(ctx, h.session, a)
}

// Get only tool descriptions. This path does not call any tools, install
// extensions, touch an IB or attempt to elevate.
func localDescriptors(ctx context.Context, l LocalEndpoint) ([]Descriptor, error) {
	cs, e := l.connect(ctx)
	if e != nil {
		return nil, e
	}
	defer cs.Close()
	var tools []Descriptor
	for t, err := range cs.Tools(ctx, nil) {
		if err != nil {
			return nil, err
		}
		raw, e := json.Marshal(t.InputSchema)
		if e != nil {
			return nil, e
		}
		tools = append(tools, Descriptor{Name: t.Name, Description: t.Description, Input: raw})
	}
	return tools, nil
}
