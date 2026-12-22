package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// Names here describe the operations reviewed for each ITL-owned adapter.
// None of them grants access. The owner's snapshot must independently grant
// each method, select a target and provide its schema. Unknown calls never
// acquire read permissions just because a server advertises them.
type effects struct{ read, mutate string }

var knownEffects = map[string]effects{
	"agent-browser": {"agent_browser_tools_profiles agent_browser_read agent_browser_snapshot agent_browser_wait_ms agent_browser_wait_for_selector agent_browser_wait_for_text agent_browser_wait_for_load agent_browser_screenshot agent_browser_get_text agent_browser_get_url agent_browser_get_title agent_browser_tab_list", "agent_browser_open agent_browser_click agent_browser_fill agent_browser_type agent_browser_press agent_browser_check agent_browser_uncheck agent_browser_select agent_browser_scroll agent_browser_eval agent_browser_close agent_browser_back agent_browser_forward agent_browser_reload agent_browser_tab_new agent_browser_tab_switch agent_browser_tab_close"},
	"windows-mcp":   {"Snapshot Screenshot Wait WaitFor", "App PowerShell FileSystem Click Type Scroll Move Shortcut Scrape MultiSelect MultiEdit Clipboard Process Notification Registry"},
	"code": {
		"metadatasearch codesearch helpsearch search_function get_module_structure get_method_call_hierarchy graph_dependencies get_metadata_details search_forms inspect_form_layout get_form_artifact get_role_artifact get_report_artifact list_artifact_links bsl_scope_members get_xsd_schema verify_xml compact_search compact_symbol compact_call compact_metadata stats plugin_state",
		"register_external_result_link reindex unpack_ordinary_form build_ordinary_form plugin_reload",
	},
	"graph": {
		"search_metadata get_metadata_prompt run_graph_cypher_template explain_graph_evidence explain_path find_objects_using_object find_usages_of_object find_register_movement_docs trace_impact fetch_graph_nodes resolve_graph_entity explain_graph_entity find_graph_path affected_subgraph trace_call_chain get_object_dossier answer_metadata_question search_code search_metadata_by_description find_by_guid check_metadata_paths resolve_qualified_name get_indexing_status get_graph_capabilities find_test_artifacts search_forms get_form_structure find_form_links get_access_rights get_event_subscriptions find_predefined_values get_register_writers find_object_referrers get_data_links get_report_dcs_lineage compare_base_and_extension resolve_effective_entity compare_graph_scope list_graph_projects get_graph_project_status list_graph_capabilities get_graph_tool_schema list_plugins get_graph_schema get_graph_stats list_graph_indexes health_graph metadata_report business_search",
		"register_graph_project refresh_graph_project refresh_extension_layers delete_graph_project reload_plugins unpack_ordinary_form build_ordinary_form",
	},
	"codechecker": {"ask_1c_ai check_1c_code review_1c_code rewrite_1c_code modify_1c_code search_1c_documentation its_help fetch_its diff_1c_documentation_versions config_help check_1c_logic onec_help", ""},
	"syntax":      {"syntaxcheck plugin_state", "plugin_reload"},
	"ssl":         {"ssl_search plugin_state embedding_state session_state vector_store_state", "plugin_reload"},
	"docs":        {"docsearch docinfo formatspec standards", ""},
	"templates":   {"templatesearch list_templates get_template recall plugin_state", "remember add_template plugin_reload"},
	"bookstack":   {"search_docs read_page list_structure index_status source_info", "reindex_docs write_page"},
	"mantis":      {"read_ticket read_comments ticket_history get_attachment health search_tickets mantis_metadata", "execute_write write_operation index_control workflow_feedback"},
	"sppr":        {"search_sppr read_sppr_object list_sppr_relations get_sppr_context list_sppr_objects find_sppr_paths sppr_index_status list_sppr_projects", ""},
	"document-management": {"search_documents read_document document_index_status", ""},
	"cognee":      {"memory_status recall", "remember retire_note"},
	"roctup":      {"execute_query find_references_to_object get_access_rights get_bsl_syntax_help get_event_log get_link_of_object get_metadata get_object_by_link get_screenshot", "close_1c_session execute_code restart_1c_session submit_for_deanonymization"},
	"vanessa-ui":  {"check_syntax frequently_used_steps get_active_window_data get_data_from_knowledge_base get_editor_state get_environment_data get_extension_list get_form_analysis get_form_element_data get_info_about_line_scenario get_object_attributes get_table_data get_test_results get_vanessa_automation_state get_window_list_os get_window_list_testclient get_window_screenshot_os infobase_info search_for_steps_by_keywords", "close_test_client execute_feature_step execute_form_actions load_features manage_breakpoints manage_command_interface manage_form_elements manage_test_client manage_test_client_profiles manage_variables open_feature_file run_scenario save_table_document_to_file select_scenario select_step stop_scenario user_actions_recording voice_notification window_management"},
	"data":        {"validatequery vcexecutequery vcloggetlasterror vcvalidatequery", "vcexecutecode"},
}

func reviewedEffect(family, tool string) string {
	e := knownEffects[family]
	for _, name := range strings.Fields(e.read) {
		if name == tool {
			return "read"
		}
	}
	for _, name := range strings.Fields(e.mutate) {
		if name == tool {
			return "write"
		}
	}
	return ""
}

func checkNativeBinding(m *Method, t Target) error {
	effect := reviewedEffect(m.Family, m.Tool)
	if effect == "" || effect == "write" && m.Effect != "write" {
		return fmt.Errorf("unreviewed or weakened effect for %s.%s: reconcile the adapter and owner grant", m.Family, m.Tool)
	}
	if m.Family == "code" || m.Family == "graph" {
		if t.Kind != "component" && t.Kind != "reference" {
			return errors.New("select an exact code or graph source")
		}
	}
	if m.Family == "graph" {
		var schema struct{ Properties map[string]any }
		if json.Unmarshal(m.Input, &schema) != nil {
			return errors.New("invalid graph input schema")
		}
		if _, ok := schema.Properties["project_id"]; ok {
			id, _ := m.Fixed["project_id"].(string)
			if id == "" {
				return errors.New("map project_id through the selected source before using the graph")
			}
		}
	}
	return nil
}

// These checks precede any remote dispatch, including retries. In particular,
// a project selector comes from the source binding, not a script or display name.
func (m *Method) checkArguments(args Object) string {
	has := func(keys ...string) bool {
		for _, key := range keys {
			for name := range args {
				if strings.EqualFold(name, key) {
					return true
				}
			}
		}
		return false
	}
	switch m.Family {
	case "graph":
		if has("project_name", "compare_project_id", "project_id") {
			return "use an explicit bound component for each graph query"
		}
	case "codechecker":
		if has("files") {
			return "send permitted inline text to the remote checker"
		}
	case "code":
		if m.Tool == "verify_xml" && has("xml_path", "xsd_path") {
			return "send XML text and object type to the remote verifier"
		}
	case "cognee":
		if m.Tool == "memory_status" {
			if m.Name == "checkpoint" {
				if _, ok := args["checkpoint"].(Object); !ok || len(args) != 1 || m.Effect != "write" {
					return "supply exactly one checkpoint object for the private continuation"
				}
			} else if has("checkpoint") {
				return "use the separately granted itl.memory.checkpoint write path"
			}
		}
	}
	return ""
}
