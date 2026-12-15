package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestOwnerPointer(t *testing.T) {
	dir := t.TempDir()
	o := ownerSelection{filepath.Join(dir, "client-managed.json"), "codex", digest([]byte("binary"))}
	if err := os.Mkdir(filepath.Join(dir, "code-mode"), 0700); err != nil {
		t.Fatal(err)
	}
	suspended := false
	write := func(data string, client string, sha string) {
		t.Helper()
		if sha == "" {
			sha = digest([]byte(data))
			if err := os.WriteFile(filepath.Join(dir, "code-mode", sha+".json"), []byte(data), 0600); err != nil {
				t.Fatal(err)
			}
		}
		b, _ := json.Marshal(Object{"schemaVersion": 1, "owners": Object{client + "/itl-code-mode": []string{"itl"}}, "codeMode": Object{"codex/itl-code-mode": ownerPointer{sha, o.binary, suspended}}})
		if err := os.WriteFile(o.path, b, 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(`{"format":1}`, "codex", "")
	old, err := o.load()
	if err != nil || !old.current() {
		t.Fatal(err)
	}
	suspended = true
	write(`{"format":1}`, "codex", "")
	if _, err := o.load(); err == nil || old.current() {
		t.Fatal("disabled gateway remained callable")
	}
	suspended = false
	write(`{"format":1,"targets":[{"kind":"reference","id":"extra"}]}`, "codex", "")
	if old.current() {
		t.Fatal("old session retained access")
	}
	if _, err = o.load(); err != nil {
		t.Fatal(err)
	}
	write(`{"format":1}`, "other", "")
	if _, err = o.load(); err == nil {
		t.Fatal("foreign owner accepted")
	}
	write("", "codex", "../anything")
	if _, err = o.load(); err == nil {
		t.Fatal("invalid pointer accepted")
	}
}
