package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"sort"
	"strings"
	"sync"
)

type Outcome struct {
	Source          *sourceObservation `json:"source,omitempty"`
	AvailableImages int                `json:"availableImages,omitempty"`
	ReturnedImages  int                `json:"returnedImages,omitempty"`
	ProviderCode    string             `json:"providerCode,omitempty"`
	ContextChanged  bool               `json:"contextChanged,omitempty"`
	Validation      string             `json:"validation,omitempty"`
	Truncated       bool               `json:"truncated,omitempty"`
	NativeID        string             `json:"nativeOperationId,omitempty"`
	ID              string             `json:"id"`
	Target          string             `json:"target,omitempty"`
	Provider        string             `json:"provider,omitempty"`
	Operation       string             `json:"operation"`
	Effect          string             `json:"effect,omitempty"`
	Required        bool               `json:"required,omitempty"`
	Version         string             `json:"version,omitempty"`
	Layer           string             `json:"layer,omitempty"`
	Freshness       string             `json:"freshness,omitempty"`
	Status          string             `json:"status"`
	Reason          string             `json:"reason,omitempty"`
}
type Report struct {
	ProgramHash string `json:"programSha256,omitempty"`
	images      []imageBlock
	imageBytes  int
	ID          string          `json:"execution"`
	Session     string          `json:"session"`
	Revision    string          `json:"revision"`
	Result      json.RawMessage `json:"result,omitempty"`
	Error       string          `json:"error,omitempty"`
	Incomplete  bool            `json:"incomplete"`
	Outcomes    []Outcome       `json:"outcomes"`
}
type action struct {
	current  func() bool
	ID       string
	Method   *Method
	Args     Object
	Provider Provider
}
type gateway struct {
	readsOnly      bool
	startupFile    string
	catalog        *Catalog
	executableHash string
	// Only a trusted owner may implement these hooks. Clients cannot supply them.
	authorize func(context.Context, action) bool
	invoke    func(context.Context, action) reply
}
type execution struct {
	*gateway
	domain     string
	stopReason string
	report     Report
}

func (x *execution) resolve(r request) (*Method, string) {
	var found *Method
	var choices []string
	for _, m := range x.catalog.index {
		if m.Name != r.Method || m.Category != r.Category {
			continue
		}
		t := x.catalog.targets[m.Target]
		if r.Target != "" && r.Target != m.Target {
			continue
		}
		if r.Target == "" && x.catalog.Selected != "" && t.Kind == "component" && t.ID != x.catalog.Selected {
			continue
		}
		if r.Target == "" && (t.Kind == "reference" || t.Kind == "environment") {
			continue
		}
		found = m
		choices = append(choices, m.Target)
	}
	if found == nil {
		return nil, "unavailable: search allowed methods and select the correct target"
	}
	if len(choices) > 1 {
		sort.Strings(choices)
		if len(choices) > 3 {
			choices = choices[:3]
		}
		return nil, fmt.Sprintf("select explicit target: %v", choices)
	}
	if r.Target == "" && x.catalog.targets[found.Target].Kind == "component" {
		if x.catalog.Selected != "" && found.Target != "component/"+x.catalog.Selected {
			return nil, "unavailable on selected component: search scoped alternatives"
		}
		if x.catalog.Selected == "" {
			count := 0
			for _, t := range x.catalog.Targets {
				if t.Kind == "component" {
					count++
				}
			}
			if count != 1 {
				return nil, "multiple project components: select the exact component"
			}
		}
	}
	return found, ""
}
func (x *execution) plan(r request, o *Outcome) (action, string) {
	m, why := x.resolve(r)
	if m == nil {
		return action{}, why
	}
	t := x.catalog.targets[m.Target]
	o.Target = m.Target
	o.Provider = m.Provider
	o.Effect = m.Effect
	o.Required = m.Policy == "required"
	o.Version = t.Version
	o.Layer = t.Layer
	o.Freshness = t.Freshness
	if x.readsOnly && m.Effect != "read" {
		return action{}, "execute accepts reads only: no write sent. Use execute_write for the intended mutation alone if permitted"
	}
	if why := m.checkArguments(r.Args); why != "" {
		return action{}, why
	}
	args := r.Args
	if args == nil {
		return action{}, "object arguments required"
	}
	for k, v := range m.Fixed {
		for name := range args {
			if strings.EqualFold(name, k) {
				return action{}, "omit bound selectors"
			}
		}
		args[k] = v
	}
	if m.resolved.Validate(args) != nil {
		return action{}, "invalid arguments: search the exact schema"
	}
	return action{current: x.catalog.current, ID: o.ID, Method: m, Args: args, Provider: x.catalog.Providers[m.Provider]}, ""
}

// Only the first frame can be independent of all provider responses. The
// worker supplies every argument before the broker returns any data. Limit
// this exception to either the local facades or registry-backed indexes.
func (x *execution) independentReads(calls []request) bool {
	if len(x.report.Outcomes) != 0 || len(calls) < 2 {
		return false
	}
	var group string
	for _, call := range calls {
		m, _ := x.resolve(call)
		if m == nil || m.Effect != "read" || call.Target != m.Target {
			return false
		}
		switch m.Family {
		case "roctup", "vanessa-ui":
			if group == "index" || x.catalog.Local[m.Provider].Family != m.Family ||
				x.catalog.Providers[m.Provider].Transport != "stdio" || x.catalog.targets[m.Target].Kind != "environment" {
				return false
			}
			group = "local"
		case "code", "graph":
			if group == "local" || x.catalog.Providers[m.Provider].Transport != "mcp" {
				return false
			}
			found := false
			for _, s := range x.catalog.Sources {
				if s.Provider == m.Provider && s.Family == m.Family && s.Target == m.Target && s.Source != nil {
					found = true
					break
				}
			}
			if !found {
				return false
			}
			group = "index"
		default:
			return false
		}
	}
	return true
}
func (x *execution) dispatch(ctx context.Context, a action, o *Outcome) reply {
	fail := func(status, reason string) reply { o.Status = status; o.Reason = reason; return reply{Error: reason} }
	if ctx.Err() != nil {
		return fail("cancelled", "cancelled before dispatch")
	}
	if !x.catalog.current() {
		return fail("denied", "binding changed: refresh the owner snapshot")
	}
	o.NativeID = nativeOperationID(a)
	if a.Method.Family == "mantis" && a.Method.Tool == "execute_write" && o.NativeID == "" {
		return fail("denied", "set a stable Mantis operation_id (8-100 ASCII letters, digits, _ or -) and keep it for status checks")
	}
	if a.Method.Effect == "write" && x.authorize == nil {
		return fail("denied", "use the owner confirmation flow for this exact action")
	}
	if x.authorize != nil && !x.authorize(ctx, a) {
		return fail("denied", "not approved: use the owner's exact-action confirmation or a client with form support. No action was sent")
	}
	if ctx.Err() != nil || !x.catalog.current() {
		return fail("skipped", "expired or changed: check binding and authorization")
	}
	result := x.invoke(ctx, a)
	if result.Error == "MEMORY_CONTEXT_CHANGED" || result.Error == "MEMORY_STALE_CONTEXT" {
		o.ContextChanged = true
		return fail("denied", result.Error+": call itl.memory.status({}) and check pending notes and privileges before continuing")
	}
	if result.Error != "" || !json.Valid(result.Value) || len(result.Value) > maxValue {
		o.ProviderCode = result.ProviderCode
		if result.NotStarted && result.ProviderCode == "ITL_BINDING_CHANGED" {
			return fail("not-started", "binding changed during negotiation: refresh the owner snapshot before continuing")
		}
		if result.NotStarted {
			return fail("not-started", "owner refused before dispatch: check the scoped connection and repair-dev-branch-tooling for this environment before continuing")
		}
		if a.Method.Effect == "write" {
			return fail("unknown", "reconcile with the owner by operation ID before any retry")
		}
		if ctx.Err() != nil {
			return fail("cancelled", "check source status before continuing")
		}
		if result.ProviderCode == "ITL_HTTP_429" || result.ProviderCode == "ITL_HTTP_503" {
			return fail("failed", result.ProviderCode+": source temporarily unavailable. Keep independent results, report this gap and retry only the missing read later. Do not probe other methods on this source now.")
		}
		return fail("failed", "verify source, live schema and response size")
	}
	o.Status = "returned"
	if reason := assess(a.Method, result.Value, o); reason != "" {
		if a.Method.Effect == "write" {
			return fail("unknown", reason)
		}
		return fail("failed", reason)
	}
	if o.Status == "returned" {
		o.Source = observeSource(a, result.Value)
	}
	return result
}
func (x *execution) batch(ctx context.Context, calls []request) []reply {
	start := len(x.report.Outcomes)
	independent := x.independentReads(calls)
	mixed := false
	x.report.Outcomes = append(x.report.Outcomes, make([]Outcome, len(calls))...)
	replies := make([]reply, len(calls))
	var wg sync.WaitGroup
	sem := make(chan struct{}, parallel)
	// Vanessa targets in this checkout plan the very same service generation.
	// Do not plan a second UI read against a generation being created by the
	// first. The data lane and independent services remain parallel. No guard
	// or instance is held while a queued read waits for its predecessor.
	var previousUI <-chan struct{}
	for i, r := range calls {
		o := &x.report.Outcomes[start+i]
		o.ID = fmt.Sprintf("%s-%d", x.report.ID, start+i+1)
		o.Operation = "unresolved"
		if validID(r.Method) && validID(r.Category) {
			o.Operation = r.Category + "." + r.Method
		}
		if x.stopReason != "" {
			o.Status, o.Reason = "skipped", x.stopReason
			replies[i].Error = x.stopReason
			continue
		}
		a, why := x.plan(r, o)
		if why == "" {
			if x.domain == "" {
				x.domain = a.Provider.Domain
			} else if a.Provider.Domain != x.domain {
				if independent {
					mixed = true
				} else {
					why = "cross-domain transfer denied: use the owner's approved data path"
				}
			}
		}
		if why != "" {
			o.Status = "denied"
			o.Reason = why
			replies[i].Error = why
			continue
		}
		// Serialize mutations and keep read parallelism bounded.
		if a.Method.Effect == "write" {
			wg.Wait()
			replies[i] = x.dispatch(ctx, a, o)
			if o.Status == "unknown" {
				x.stopReason = "reconcile uncertain write " + o.ID + " with its owner in a separate request; do not replay this program"
			}
			continue
		}
		var prior <-chan struct{}
		var done chan struct{}
		if a.Method.Family == "vanessa-ui" {
			prior = previousUI
			done = make(chan struct{})
			previousUI = done
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			if done != nil {
				defer close(done)
			}
			if prior != nil {
				select {
				case <-prior:
				case <-ctx.Done():
				}
			}
			sem <- struct{}{}
			defer func() { <-sem }()
			replies[i] = x.dispatch(ctx, a, o)
		}()
	}
	wg.Wait()
	if mixed {
		x.stopReason = "independent reads completed: reduce results locally; start a separate scoped program for further operations"
	}
	for i := range replies {
		keepImages(&x.report, &x.report.Outcomes[start+i], calls[i].ReturnImages, replies[i].images)
		replies[i].images = nil
	}
	return replies
}
func (g *gateway) execute(parent context.Context, session, program string) Report {
	ctx, cancel := context.WithTimeout(parent, g.catalog.executionBudget())
	defer cancel()
	x := execution{gateway: g, report: Report{ID: rand.Text(), Session: session, ProgramHash: digest([]byte(program)), Revision: g.catalog.digest, Outcomes: []Outcome{}}}
	failure := func(msg string) Report {
		if ctx.Err() != nil {
			msg = "cancelled or expired: inspect outcomes before continuing"
		}
		x.report.Incomplete = true
		x.report.Error = msg
		return x.report
	}
	if len(program) == 0 || len(program) > maxProgram {
		return failure("provide 1..32768 UTF-8 bytes of JavaScript")
	}
	if !g.catalog.current() {
		return failure("catalog changed: refresh the owner snapshot and reload the client")
	}
	boot := bootstrap{Guide: g.catalog.Guide, Routes: g.catalog.routes(), Code: program, Operations: [][2]string{}}
	seen := map[[2]string]bool{}
	for _, t := range g.catalog.Targets {
		if t.Kind == "component" {
			boot.Components = append(boot.Components, t.ID)
		}
	}
	for _, m := range g.catalog.index {
		k := [2]string{m.Category, m.Name}
		if !seen[k] {
			boot.Operations = append(boot.Operations, k)
			seen[k] = true
		}
	}
	exe, e := os.Executable()
	if e != nil {
		return failure("worker unavailable")
	}
	if g.executableHash != "" && !verifiedFile(exe, g.executableHash) {
		return failure("worker checksum mismatch: restore the verified build")
	}
	cmd := exec.CommandContext(ctx, exe, "--worker")
	cmd.Env = []string{"GOMAXPROCS=1", "GOMEMLIMIT=96MiB"}
	in, e := cmd.StdinPipe()
	if e != nil {
		return failure("worker input unavailable")
	}
	defer in.Close()
	out, e := cmd.StdoutPipe()
	if e != nil {
		return failure("worker output unavailable")
	}
	defer out.Close()
	if e = cmd.Start(); e != nil {
		return failure("worker start failed")
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	closeJob, e := restrict(cmd.Process.Pid)
	if e != nil {
		return failure("worker isolation unavailable: check Windows job support")
	}
	defer closeJob()
	if e = writeFrame(in, boot); e != nil {
		return failure("program or SDK descriptor too large")
	}
	r := bufio.NewReaderSize(out, maxFrame)
	for {
		var f frame
		if e = readFrame(r, &f); e != nil {
			return failure("worker stopped or exceeded resource budget: reduce computation")
		}
		if f.Error != "" {
			return failure(f.Error)
		}
		if len(f.Result) > 0 {
			if len(f.Result) > maxResult || len(f.Calls) > 0 {
				return failure("invalid final frame")
			}
			x.report.Result = f.Result
			for _, o := range x.report.Outcomes {
				if o.Status != "returned" {
					x.report.Incomplete = true
				}
			}
			return x.report
		}
		if len(f.Calls) == 0 || len(x.report.Outcomes)+len(f.Calls) > maxCalls {
			return failure("call limit: reduce the program to 24 calls")
		}
		if e = writeFrame(in, x.batch(ctx, f.Calls)); e != nil {
			return failure("reply budget exceeded: inspect outcomes and reduce batch")
		}
	}
}
func verifiedFile(path, expected string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	h := sha256.New()
	if _, err = io.Copy(h, f); err != nil {
		return false
	}
	return hex.EncodeToString(h.Sum(nil)) == expected
}
