package main

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestRunOutputDrain(t *testing.T) {
	r := &commandRun{started: time.Now(), done: make(chan struct{})}
	out, errOut := runWriter{run: r}, runWriter{run: r, stderr: true}
	raw := []byte("开")
	out.Write(raw[:2])
	errOut.Write([]byte("error"))
	out.Write(raw[2:])
	got, err := r.wait(context.Background(), 0, 30000)
	if err != nil || got["stdout"] != "开" || got["stderr"] != "error" || got["output"] != "error开" || got["running"] != true {
		t.Fatal(got, err)
	}
	if again := r.read(30000); again["output"] != "" || again["stderr"] != "" {
		t.Fatal(again)
	}
	r.append("second", false)
	r.exit = 3
	r.ended = time.Now()
	close(r.done)
	got, err = r.wait(context.Background(), 30, 30000)
	if err != nil || got["running"] != false || got["exit_code"] != 3 || got["stdout"] != "second" {
		t.Fatal(got, err)
	}
}
func TestRunLimits(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	r := &commandRun{started: time.Now(), cancel: cancel}
	for range 33 {
		r.append(strings.Repeat("X", 32768), false)
	}
	got := r.read(1000)
	if got["missed_chars"] != 32768 || got["omitted_chars"] != retainedOutput-1000 || got["truncated"] != true {
		t.Fatal("unexpected output accounting")
	}
	r.total = totalOutput - 4
	r.append("中文", true)
	if ctx.Err() == nil || r.read(1000)["stderr"] != "中" {
		t.Fatal("limit split a character or did not cancel")
	}
}
func TestExpireRun(t *testing.T) {
	p := newSessionPool()
	p.report = nil
	defer p.close()
	r := &commandRun{ended: time.Now().Add(-11 * time.Minute), done: make(chan struct{})}
	close(r.done)
	p.mu.Lock()
	p.runs["old"] = r
	p.pruneRunsLocked()
	n := len(p.runs)
	p.mu.Unlock()
	if n != 0 {
		t.Fatal("expired output still available")
	}
}
func TestAccountSSHReferences(t *testing.T) {
	records := cloudRecords{"vault/a": {"type": "host", "address": "10.0.0.1", "name": "Web", "protocol": "ssh"}}
	for _, ref := range []string{"vault/a", "10.0.0.1", "Web", "web", "Web [vault/a]"} {
		if key, err := records.sshHostKey(ref); err != nil || key != "vault/a" {
			t.Fatal(ref, key, err)
		}
	}
	s := runScope{mode: "account", identity: "one", records: records}
	before := s.key("vault/a", "ask")
	records["vault/a"]["username"] = "other"
	if before == s.key("vault/a", "ask") {
		t.Fatal("session reused across login change")
	}
	before = s.key("vault/a", "ask")
	records["other/key"] = map[string]any{"type": "knownHost", "host": "10.0.0.1", "state": "revoked", ownAuthorField: true}
	if before == s.key("vault/a", "ask") {
		t.Fatal("session reused across a host key decision")
	}
	records["vault/b"] = records["vault/a"]
	if _, err := records.sshHostKey("10.0.0.1"); err == nil {
		t.Fatal("ambiguous address")
	}
}
func TestConcurrentLoginFailureShared(t *testing.T) {
	p := newSessionPool()
	defer p.close()
	entered, release := make(chan struct{}), make(chan struct{})
	done := make(chan error)
	go func() {
		_, err := p.reuse(context.Background(), "x", func() (loginResult, error) {
			close(entered)
			<-release
			return loginResult{}, errors.New("login failed")
		})
		done <- err
	}()
	<-entered
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err := p.reuse(ctx, "x", func() (loginResult, error) { t.Fatal("double login"); return loginResult{}, nil })
	close(release)
	if err != context.Canceled || <-done == nil {
		t.Fatal(err)
	}
}
func TestRunToolInputs(t *testing.T) {
	p := newSessionPool()
	defer p.close()
	ctx := context.Background()
	ct, st := mcp.NewInMemoryTransports()
	server, err := newServer(&settings{}, nil, p, "").Connect(ctx, st, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	client, err := mcp.NewClient(&mcp.Implementation{Name: "run-test", Version: "1"}, nil).Connect(ctx, ct, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	for tool, args := range map[string]any{
		"ssh_run":             map[string]any{"command": "true"},
		"ssh_run_many":        map[string]any{"hosts": []string{}, "command": "true"},
		"ssh_run_output":      map[string]any{"run_id": "old"},
		"ssh_run_kill":        map[string]any{"run_id": "old"},
		"sftp_sync_directory": map[string]any{"files": []any{}, "path": "/"},
		"sftp_patch_text":     map[string]any{"path": "/file", "old_text": "x"},
	} {
		res, e := client.CallTool(ctx, &mcp.CallToolParams{Name: tool, Arguments: args})
		if e == nil && !res.IsError {
			t.Fatal(tool, res)
		}
	}
}
