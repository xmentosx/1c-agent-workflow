package main

import (
	"bufio"
	_ "embed"
	"encoding/json"
	"errors"
	"github.com/dop251/goja"
	"github.com/dop251/goja/parser"
	"io"
	"os"
)

//go:embed sdk.js
var sdk string

type Program struct {
	Code string `json:"code" jsonschema:"Async JS body. Return a compact result. await itl.component(id).category.method(args), itl.environment(id), itl.catalog.config(id), itl.shared(id), or itl.category.method(args) if unambiguous."`
}
type bootstrap struct {
	Guide      *productGuide
	Routes     []productRoute
	Code       string
	Operations [][2]string
	Components []string
}
type request struct {
	ReturnImages bool   `json:"returnImages,omitempty"`
	Target       string `json:"target"`
	Category     string `json:"category"`
	Method       string `json:"method"`
	Args         Object `json:"args"`
}
type reply struct {
	images       []imageBlock
	ProviderCode string          `json:"-"`
	NotStarted   bool            `json:"-"`
	Value        json.RawMessage `json:"value,omitempty"`
	Error        string          `json:"error,omitempty"`
}
type frame struct {
	Calls  []request       `json:"calls,omitempty"`
	Result json.RawMessage `json:"result,omitempty"`
	Error  string          `json:"error,omitempty"`
}

func readFrame(r *bufio.Reader, dst any) error {
	line, e := r.ReadSlice('\n')
	if e != nil {
		return e
	}
	return json.Unmarshal(line, dst)
}
func writeFrame(w io.Writer, v any) error {
	b, e := json.Marshal(v)
	if e != nil || len(b) >= maxFrame {
		return errors.New("frame limit")
	}
	_, e = w.Write(append(b, '\n'))
	return e
}
func worker() error {
	r := bufio.NewReaderSize(os.Stdin, maxFrame)
	var b bootstrap
	if e := readFrame(r, &b); e != nil {
		return e
	}
	vm := goja.New()
	vm.SetParserOptions(parser.WithDisableSourceMaps)
	vm.SetMaxCallStackSize(512)
	js, e := vm.RunString(sdk)
	if e != nil {
		return e
	}
	run, ok := goja.AssertFunction(js)
	if !ok {
		return errors.New("invalid sdk")
	}
	var calls []request
	var pending []func(any) error
	fail := func(reason string) error { return writeFrame(os.Stdout, frame{Error: reason}) }
	send := func(fc goja.FunctionCall) goja.Value {
		var call request
		data := fc.Argument(0).String()
		if len(calls) >= maxCalls || len(data) > maxProgram || json.Unmarshal([]byte(data), &call) != nil || call.Args == nil {
			vm.Interrupt("invalid call or batch limit")
			return goja.Undefined()
		}
		p, resolve, _ := vm.NewPromise()
		calls = append(calls, call)
		pending = append(pending, resolve)
		return vm.ToValue(p)
	}
	desc, _ := json.Marshal(Object{"methods": b.Operations, "components": b.Components, "guide": b.Guide, "routes": b.Routes})
	value, e := run(goja.Undefined(), vm.ToValue(send), vm.ToValue(string(desc)), vm.ToValue(b.Code))
	if e != nil {
		return fail("invalid program or call: check syntax, arguments and batch size")
	}
	p, ok := value.Export().(*goja.Promise)
	if !ok {
		return fail("invalid program")
	}
	for p.State() == goja.PromiseStatePending {
		if len(calls) == 0 {
			return fail("unresolved promise: await SDK operations only")
		}
		if e = writeFrame(os.Stdout, frame{Calls: calls}); e != nil {
			return fail("input limit: reduce batch size")
		}
		var replies []reply
		if e = readFrame(r, &replies); e != nil || len(replies) != len(calls) {
			return errors.New("protocol error")
		}
		waiters := pending
		calls = nil
		pending = nil
		for i, resolve := range waiters {
			raw, _ := json.Marshal(replies[i])
			if e = resolve(string(raw)); e != nil {
				return fail("runtime limit: reduce work")
			}
		}
	}
	if p.State() != goja.PromiseStateFulfilled {
		return fail("program rejected: check source outcomes and JS")
	}
	if len(calls) > 0 {
		return fail("unawaited requests: await all operations")
	}
	var out reply
	if json.Unmarshal([]byte(p.Result().String()), &out) != nil || len(out.Value) == 0 || len(out.Value) > maxResult {
		return fail("invalid or oversized output: return fewer items")
	}
	return writeFrame(os.Stdout, frame{Result: out.Value})
}
