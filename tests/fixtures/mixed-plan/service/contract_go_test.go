// Optional independent consumer of the same JSON API as the 1C probe.
// Run with go test contract_go_test.go from this directory.
package service

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func TestPlanContract(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "Сервис проекта")
	cmd := exec.Command("python", "-X", "utf8", "-B", "plan_api.py", "--directory", dir, "--instance", "go-test")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })

	var ready struct {
		Instance string
		Port     int
		Version  string
	}
	until := time.Now().Add(10 * time.Second)
	for time.Now().Before(until) {
		data, err := os.ReadFile(filepath.Join(dir, "ready.json"))
		if err == nil {
			if err = json.Unmarshal(data, &ready); err != nil {
				t.Fatal(err)
			}
			break
		}
		if !os.IsNotExist(err) {
			t.Fatal(err)
		}
		time.Sleep(40 * time.Millisecond)
	}
	if ready.Instance != "go-test" || ready.Port <= 0 || ready.Version != "1.0" {
		t.Fatalf("invalid readiness %+v", ready)
	}
	client := http.Client{Timeout: 2 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	defer client.CloseIdleConnections()
	for i, dt := range []int{9, 9, 10} {
		payload, err := json.Marshal(map[string]any{"requestId": "check-1", "start": dt, "days": 4, "today": 14, "done": false})
		if err != nil {
			t.Fatal(err)
		}
		resp, err := client.Post("http://127.0.0.1:"+strconv.Itoa(ready.Port)+"/v1/late", "application/json", bytes.NewReader(payload))
		if err != nil {
			t.Fatal(err)
		}
		raw, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
		resp.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if i == 2 {
			if resp.StatusCode != 409 {
				t.Fatalf("expected conflict, got %d", resp.StatusCode)
			}
			continue
		}
		var result struct {
			RequestID, Instance, Version string
			LateDays                     int
			Replayed                     *bool
		}
		if err = json.Unmarshal(raw, &result); err != nil {
			t.Fatal(err)
		}
		if resp.StatusCode != 200 || result.RequestID != "check-1" || result.Instance != ready.Instance ||
			result.Version != ready.Version || result.LateDays != 2 || result.Replayed == nil || *result.Replayed != (i == 1) {
			t.Fatalf("incompatible response %s", raw)
		}
	}
}
