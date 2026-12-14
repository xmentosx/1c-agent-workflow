package main

import "encoding/json"

// Evidence is produced on the broker side, before JS receives any data.
// Retain only the scope needed by the product owner, never rows or source text.
type sourceObservation struct {
	Endpoint  string `json:"endpointSha256"`
	Payload   string `json:"responseSha256"`
	Project   string `json:"project,omitempty"`
	Namespace string `json:"namespace,omitempty"`
}

func observeSource(a action, raw json.RawMessage) *sourceObservation {
	m := a.Method
	if a.Provider.Transport != "mcp" || m.Effect != "read" || (m.Family != "code" && m.Family != "graph") {
		return nil
	}
	var obj Object
	if json.Unmarshal(raw, &obj) != nil || obj == nil || obj["indexing_status"] == "in_progress" {
		return nil
	}
	data, _ := obj["data"].(Object)
	if data["indexing_status"] == "in_progress" {
		return nil
	}
	obs := &sourceObservation{Endpoint: digest([]byte(a.Provider.Endpoint)), Payload: digest(raw)}
	switch m.Family + "." + m.Tool {
	case "code.search_function":
		rows, _ := data["results"].([]any)
		if len(rows) == 0 {
			return nil
		}
	case "code.get_module_structure":
		if len(data) == 0 {
			return nil
		}
	case "graph.search_code":
		n, _ := obj["returned"].(float64)
		rows, _ := obj["items"].([]any)
		text, _ := obj["text"].(string)
		scope, _ := obj["context"].(Object)
		obs.Project, _ = scope["project_id"].(string)
		obs.Namespace, _ = scope["mcp_namespace"].(string)
		if a.Args["search_type"] != "fulltext" || obs.Project == "" || obs.Project != a.Args["project_id"] || n <= 0 || (len(rows) == 0 && text == "") || len(obs.Project)+len(obs.Namespace) > 256 {
			return nil
		}
	default:
		return nil
	}
	return obs
}
