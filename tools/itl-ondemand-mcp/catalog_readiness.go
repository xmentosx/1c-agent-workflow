package main

import (
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const catalogNotReadyCode = "ITL_ONDEMAND_CATALOG_NOT_READY"

// What the facade saw while it waited for the backend catalog.
type catalogObservation struct {
	Tools   []*mcp.Tool
	Polls   int
	Elapsed time.Duration
}

// The backend answered tools/list but exposed no tool for the whole wait. That
// is not a changed catalog: nothing was available to compare, and the next call
// may start a fresh backend. The cause is unproven (PM5 2026-11-21 and
// 2026-12-23), so the observation is retained instead of being acted upon.
type catalogNotReadyError struct {
	details map[string]any
}

func (e *catalogNotReadyError) Error() string {
	d := e.details
	return fmt.Sprintf("%s: the backend exposed no tools (expected %v) after %v tools/list calls in %v ms; its catalog did not change. "+
		"The original call was not sent. Run %s, then repeat the original call. Backend: pid=%v process=%v port=%v server=%v log=%v",
		catalogNotReadyCode, d["expectedTools"], d["listCalls"], d["elapsedMs"], branchHolderRepairAction,
		d["backendPid"], d["backendProcess"], d["backendPort"], d["backendServer"], d["logPath"])
}

// Must run before the failed backend is stopped: afterwards its process state
// says nothing about the wait.
func newCatalogNotReadyError(expected int, observed catalogObservation, info *backendInfo, session *mcp.ClientSession) *catalogNotReadyError {
	server, advertised := "unknown", false
	if initialized := session.InitializeResult(); initialized != nil {
		if initialized.ServerInfo != nil {
			server = initialized.ServerInfo.Name + "/" + initialized.ServerInfo.Version
		}
		advertised = initialized.Capabilities != nil && initialized.Capabilities.Tools != nil
	}
	details := map[string]any{
		"observedTools": len(observed.Tools), "expectedTools": expected,
		"listCalls": observed.Polls, "elapsedMs": observed.Elapsed.Milliseconds(),
		"backendPid": info.PID, "backendProcess": backendProcessState(info.PID), "backendProcessStartedAt": info.ProcessStartedAt,
		"backendPort": info.Port, "backendUrl": info.URL, "backendVersion": info.BackendVersion,
		"backendServer": server, "toolsCapabilityAdvertised": advertised, "logPath": info.LogPath,
		"callOutcome": "not-started", "automaticRetryPerformed": false,
		"action":       branchHolderRepairAction,
		"continuation": "Run " + branchHolderRepairAction + ", then repeat the original call; it starts a new backend. If it fails the same way, keep these details for the report.",
	}
	if stat, err := os.Stat(info.LogPath); err == nil {
		details["logBytes"] = stat.Size()
	}
	return &catalogNotReadyError{details: details}
}

func catalogNotReadyDetails(err error) map[string]any {
	var notReady *catalogNotReadyError
	if errors.As(err, &notReady) {
		return notReady.details
	}
	return nil
}

func backendProcessState(pid int) string {
	if pid <= 0 {
		return "not-reported"
	}
	_, err := readProfileProcessIdentity(pid)
	switch {
	case err == nil:
		return "running"
	case errors.Is(err, os.ErrNotExist):
		return "exited"
	default:
		return "unknown"
	}
}
