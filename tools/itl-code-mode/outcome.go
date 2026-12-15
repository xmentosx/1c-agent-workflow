package main

import (
	"encoding/json"
	"strings"
)

// Assess the typed wire response before user JavaScript can discard it.
// A diagnostic is still useful to the program. A mismatched scope, however,
// must never be exposed even when user code catches the rejection.
func assess(m *Method, raw json.RawMessage, o *Outcome) string {
	if m.Family == "" && m.Effect != "write" {
		return ""
	}
	var obj Object
	err := json.Unmarshal(raw, &obj)
	if m.Family == "mantis" && m.Tool == "execute_write" {
		// Only the writer's matching terminal receipt authorizes continuation.
		// Do not expose a different operation's payload to the program.
		if err != nil || o.NativeID == "" || obj["id"] != o.NativeID || obj["status"] != "succeeded" {
			return "inspect the original Mantis operation_id with its owner before continuing"
		}
	}
	if err != nil || obj == nil {
		if m.Effect == "write" && strings.TrimSpace(string(raw)) == "null" {
			o.Status, o.Reason = "unknown", "missing receipt: verify the operation with its owner"
			return ""
		}
		if m.Family == "graph" || m.Tool == "verify_xml" || m.Tool == "syntaxcheck" {
			return "missing structured source evidence: verify the live contract"
		}
		return ""
	}
	if project, scoped := m.Fixed["project_id"]; m.Family == "graph" && scoped {
		scope, _ := obj["context"].(Object)
		if scope["project_id"] != project {
			return "graph project differs or is missing: verify the selected source"
		}
		if tool, present := scope["tool"]; present && tool != m.Tool {
			return "graph method mismatch: verify the response"
		}
	}
	status, _ := obj["status"].(string)
	if obj["ok"] == false || obj["success"] == false || hasError(obj["error"]) || failedStatus(status) {
		if m.Effect == "write" {
			o.Status = "unknown"
			o.Reason = "verify the operation receipt before continuing"
		} else {
			o.Status = "failed"
			o.Reason = "provider reported failure: inspect diagnostics before continuing"
		}
	}
	if obj["truncated"] == true {
		o.Truncated = true
	}
	// A provider-specific diagnostic (e.g. partial memory coverage) must
	// never hide an already uncertain write from the dispatch barrier.
	if o.Status == "unknown" {
		return ""
	}
	switch m.Family {
	case "code":
		data, _ := obj["data"].(Object)
		if m.Tool == "verify_xml" {
			switch data["status"] {
			case "valid":
				o.Validation = "valid"
			case "invalid":
				o.Validation = "invalid"
				o.Status = "findings"
				o.Reason = "invalid XML: inspect data.errors"
			default:
				o.Validation = "unverified"
				o.Status = "failed"
				o.Reason = "schema unavailable or XML check failed: inspect data.reason"
			}
		}
	case "syntax":
		if m.Tool == "syntaxcheck" {
			summary, _ := obj["summary"].(Object)
			diagnostics, hasItems := obj["diagnostics"].([]any)
			count, hasCount := summary["returned"].(float64)
			if !hasItems || !hasCount || count != float64(len(diagnostics)) || summary["truncated"] == true {
				o.Status = "failed"
				o.Validation = "unverified"
				o.Truncated = summary["truncated"] == true
				o.Reason = "incomplete syntax diagnostics: narrow the checked input and verify coverage"
			} else if count > 0 {
				o.Status = "findings"
				o.Validation = "diagnostics"
				o.Reason = "review diagnostics and severity at the selected verification depth"
			} else {
				o.Validation = "no-returned-diagnostics"
			}
		}
	case "codechecker":
		switch m.Tool {
		case "check_1c_code", "review_1c_code", "check_1c_logic":
			answer, _ := obj["answer"].(string)
			if o.Status != "returned" || strings.TrimSpace(answer) == "" {
				o.Status = "failed"
				o.Validation = "unverified"
				o.Reason = "checker returned no usable answer: inspect errors under the existing retry budget"
			} else {
				o.Validation = "requires-review"
			}
		}
	case "cognee":
		memoryState(obj, o)
	}
	if o.Status == "failed" && o.Validation != "" {
		o.Validation = "unverified"
	}
	return ""
}
func hasError(v any) bool {
	switch e := v.(type) {
	case nil:
		return false
	case string:
		return strings.TrimSpace(e) != ""
	case bool:
		return e
	default:
		return true
	}
}
func failedStatus(s string) bool {
	switch strings.ToLower(s) {
	case "error", "failed", "unavailable", "denied", "rejected", "unknown", "partial", "cancelled":
		return true
	}
	return false
}
