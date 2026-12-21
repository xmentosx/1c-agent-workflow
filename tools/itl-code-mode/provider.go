package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"github.com/modelcontextprotocol/go-sdk/jsonrpc"
	"io"
	"net/http"
	"reflect"
	"regexp"
	"sync/atomic"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

var safeOwnerCode = regexp.MustCompile("^[A-Z][A-Z0-9_]{2,95}$")

// Retain the owner's typed failure and whether dispatch started. Raw native
// messages can contain user paths or connection arguments and stay local.
func classifiedError(m *Method, result *mcp.CallToolResult) reply {
	fail := reply{Error: "provider failure"}
	if result == nil || m.Family == "" {
		return fail
	}
	obj, ok := result.StructuredContent.(map[string]any)
	if !ok {
		return fail
	}
	code, _ := obj["code"].(string)
	if safeOwnerCode.MatchString(code) {
		fail.ProviderCode = code
	}
	if m.Family == "roctup" || m.Family == "vanessa-ui" {
		details, _ := obj["details"].(map[string]any)
		fail.NotStarted = details["callOutcome"] == "not-started" && details["partialEffectsPossible"] != true
	}
	return fail
}

type boundedTransport struct{ base http.RoundTripper }

// One transport per action. Capture temporary POST failures without retaining
// response bodies, endpoint details or subsequent session cleanup responses.
type actionTransport struct {
	boundedTransport
	temporary atomic.Int32
}

func (t *actionTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	resp, err := t.boundedTransport.RoundTrip(req)
	if err == nil && req.Method == http.MethodPost &&
		(resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable) {
		t.temporary.Store(int32(resp.StatusCode))
	}
	return resp, err
}

func (t boundedTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	r, e := t.base.RoundTrip(req)
	if e == nil {
		r.Body = struct {
			io.Reader
			io.Closer
		}{io.LimitReader(r.Body, maxManifest+1), r.Body}
	}
	return r, e
}

func (a action) mayDispatch(ctx context.Context) bool {
	return ctx.Err() == nil && a.current != nil && a.current()
}
func staleAction() reply {
	return reply{Error: "changed before dispatch", ProviderCode: "ITL_BINDING_CHANGED", NotStarted: true}
}

func invokeProvider(ctx context.Context, a action) (out reply) {
	fail := reply{Error: "provider failure"}
	// Protected branches must enter through the local session owner. Refuse a
	// raw URL even when it exposes an otherwise matching tools/list contract.
	switch a.Method.Family {
	case "roctup", "vanessa-ui", "agent-browser", "windows-mcp", "cognee":
		return reply{Error: "local owner required", ProviderCode: "ITL_LOCAL_OWNER_REQUIRED", NotStarted: true}
	}
	// Only the owner-supplied snapshot selects transport, endpoint and native method.
	transport := &actionTransport{boundedTransport: boundedTransport{http.DefaultTransport}}
	defer func() {
		if out.Error == "" || out.ProviderCode != "" || a.Method.Effect != "read" || ctx.Err() != nil {
			return
		}
		switch transport.temporary.Load() {
		case http.StatusTooManyRequests:
			out.ProviderCode = "ITL_HTTP_429"
		case http.StatusServiceUnavailable:
			out.ProviderCode = "ITL_HTTP_503"
		}
	}()
	client := &http.Client{Timeout: 300 * time.Second, Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	switch a.Provider.Transport {
	case "http":
		data, e := json.Marshal(Object{"id": a.ID, "operation": a.Method.Tool, "arguments": a.Args})
		if e != nil {
			return fail
		}
		req, e := http.NewRequestWithContext(ctx, "POST", a.Provider.Endpoint, bytes.NewReader(data))
		if e != nil {
			return fail
		}
		req.Header.Set("Content-Type", "application/json")
		if !a.mayDispatch(ctx) {
			return staleAction()
		}
		resp, e := client.Do(req)
		if e != nil {
			return fail
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return fail
		}
		raw, e := readLimited(resp.Body, maxValue)
		var result struct {
			ID    string          `json:"id"`
			Value json.RawMessage `json:"value"`
			Error json.RawMessage `json:"error"`
		}
		if e != nil || json.Unmarshal(raw, &result) != nil || result.ID != a.ID || len(result.Value) == 0 || len(result.Error) > 0 {
			return fail
		}
		return reply{Value: result.Value}
	case "mcp":
		cl := mcp.NewClient(&mcp.Implementation{Name: "itl", Version: version}, nil)
		sess, e := cl.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: a.Provider.Endpoint, HTTPClient: client, MaxRetries: -1, DisableStandaloneSSE: true}, nil)
		if e != nil {
			return fail
		}
		defer sess.Close()
		return callSession(ctx, sess, a)
	}
	return fail
}

// Accept an existing session for managed local providers. Only their owner
// starts 1C or the memory service, never a command embedded in the snapshot.
func callSession(ctx context.Context, sess *mcp.ClientSession, a action) reply {
	fail := reply{Error: "provider failure"}
	tool, args := a.Method.Tool, a.Args
	if f, ok := families()[a.Method.Family]; ok && f.Facade {
		if a.Method.Tool == "call_tool" || a.Method.Tool == "resolve_tool" || a.Method.Tool == "itl_recover_connection" {
			return fail
		}
		if !verifyFacade(ctx, sess, a.Method) {
			return fail
		}
		raw, e := json.Marshal(args)
		if e != nil {
			return fail
		}
		args = Object{"name": tool, "argumentsJson": string(raw)}
		tool = "call_tool"
	} else {
		var expected any
		if json.Unmarshal(a.Method.Input, &expected) != nil {
			return fail
		}
		found := false
		for t, e := range sess.Tools(ctx, nil) {
			if e != nil {
				return fail
			}
			if t.Name != a.Method.Tool {
				continue
			}
			raw, e := json.Marshal(t.InputSchema)
			var live any
			if e != nil || json.Unmarshal(raw, &live) != nil || !reflect.DeepEqual(expected, live) {
				return fail
			}
			found = true
			break
		}
		if !found || ctx.Err() != nil {
			return fail
		}
	}
	if !a.mayDispatch(ctx) {
		return staleAction()
	}
	result, e := sess.CallTool(ctx, &mcp.CallToolParams{Meta: ownerMeta(ctx, a), Name: tool, Arguments: args})
	if e != nil && a.Method.Family == "cognee" {
		var fault *jsonrpc.Error
		if errors.As(e, &fault) && (fault.Message == "MEMORY_CONTEXT_CHANGED" || fault.Message == "MEMORY_STALE_CONTEXT") {
			return reply{Error: fault.Message}
		}
	}
	if e != nil {
		return fail
	}
	if result == nil || result.IsError {
		return classifiedError(a.Method, result)
	}
	return providerResult(result)
}
func verifyFacade(ctx context.Context, sess *mcp.ClientSession, m *Method) bool {
	tool := m.Tool
	probe, e := sess.CallTool(ctx, &mcp.CallToolParams{Name: "resolve_tool", Arguments: Object{"query": tool, "limit": 1}})
	if e != nil || probe.IsError || len(probe.Content) != 1 {
		return false
	}
	txt, ok := probe.Content[0].(*mcp.TextContent)
	if !ok || len(txt.Text) > maxValue {
		return false
	}
	var live struct {
		Family string
		Tools  []Descriptor
	}
	if json.Unmarshal([]byte(txt.Text), &live) != nil || live.Family != m.Family || len(live.Tools) != 1 || live.Tools[0].Name != tool {
		return false
	}
	var want, got any
	if json.Unmarshal(m.Input, &want) != nil || json.Unmarshal(live.Tools[0].Input, &got) != nil || !reflect.DeepEqual(got, want) {
		return false
	}

	return true
}
