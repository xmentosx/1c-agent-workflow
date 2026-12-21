package main

import (
	"context"
	"errors"
	"os"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Match the existing facade contract. The signed pair is opaque and private to
// this outer request. Only the guard owner can admit it. Neither the worker nor
// a remote provider or an unrelated local process receives this pair.
type parentContext struct{ proof, key string }
type parentKey struct{}

const proofMeta = "itlExecutionContext"
const keyMeta = "itlExecutionContextKey"

func inherit(ctx context.Context, meta mcp.Meta) (context.Context, error) {
	proof, presentProof := meta[proofMeta]
	key, presentKey := meta[keyMeta]
	if !presentProof && !presentKey {
		proof = os.Getenv("ITL_EXECUTION_CONTEXT")
		key = os.Getenv("ITL_EXECUTION_CONTEXT_KEY")
		if proof == "" && key == "" {
			return ctx, nil
		}
	}
	p, _ := proof.(string)
	k, _ := key.(string)
	if p == "" || k == "" {
		return ctx, errors.New("EXECUTION_CONTEXT_INVALID: pass both owner context fields or retry from the original owner")
	}
	return context.WithValue(ctx, parentKey{}, parentContext{p, k}), nil
}
func ownerMeta(ctx context.Context, a action) mcp.Meta {
	if a.Provider.Transport != "stdio" || (a.Method.Family != "roctup" && a.Method.Family != "vanessa-ui") {
		return nil
	}
	parent, ok := ctx.Value(parentKey{}).(parentContext)
	if !ok {
		return nil
	}
	return mcp.Meta{proofMeta: parent.proof, keyMeta: parent.key}
}
func localEnvironment() []string {
	var result []string
	for _, s := range os.Environ() {
		k, _, _ := strings.Cut(s, "=")
		switch strings.ToUpper(k) {
		case "ITL_EXECUTION_CONTEXT", "ITL_EXECUTION_CONTEXT_KEY", "ITL_EXECUTION_INVOCATION":
			continue
		}
		result = append(result, s)
	}
	return result
}
