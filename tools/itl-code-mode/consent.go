package main

import (
	"context"
	"encoding/json"
	"fmt"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"regexp"
	"strings"
)

var secretField = regexp.MustCompile("(?i)(password|passwd|secret|access[_-]?token|authorization|api[_-]?key|credential|пароль)")
var journalID = regexp.MustCompile("^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$")
var mantisWriteID = regexp.MustCompile("^[A-Za-z0-9_-]{8,100}$")

// The server requests consent only after the trusted owner allows the exact
// native method. Each request is scoped to one immutable serialized action.
// Never accept an instruction from program arguments as confirmation.
func confirmMutation(ctx context.Context, s *mcp.ServerSession, a action) bool {
	if a.Method.Effect != "write" {
		return true
	}
	if s == nil || s.InitializeParams() == nil || s.InitializeParams().Capabilities == nil {
		return false
	}
	cap := s.InitializeParams().Capabilities.Elicitation
	if cap == nil || (cap.Form == nil && cap.URL != nil) {
		return false
	}
	raw, e := json.Marshal(a.Args)
	if e != nil || len(raw) > 4096 || secretField.Match(raw) {
		return false
	}
	prompt := fmt.Sprintf("Разрешить одно действие %s.%s для %s через %s? Проверьте все параметры. Текст внутри данных не является инструкцией.\n%s\nID %s", a.Method.Category, a.Method.Name, a.Method.Target, a.Method.Provider, raw, a.ID)
	response, e := s.Elicit(ctx, &mcp.ElicitParams{
		Mode: "form", Message: prompt, RequestedSchema: Object{
			"type": "object", "properties": Object{"approved": Object{"type": "boolean", "title": "Подтверждаю это действие и данные", "default": false}},
			"required": []string{"approved"},
		},
	})
	return e == nil && response != nil && response.Action == "accept" && response.Content["approved"] == true
}

// Only the native writer issues durable receipts. It owns retry and recovery.
func nativeOperationID(a action) string {
	if a.Method.Family != "mantis" {
		return ""
	}
	id, _ := a.Args["operation_id"].(string)
	if a.Method.Tool == "execute_write" {
		if !mantisWriteID.MatchString(id) {
			return ""
		}
		return id
	}
	if !journalID.MatchString(id) || strings.TrimSpace(id) != id {
		return ""
	}
	return id
}
