package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestConcurrentFirstStartAndBackfill(t *testing.T) {
	for _, existing := range []bool{false, true} {
		dir := t.TempDir()
		file := filepath.Join(dir, "config.yaml")
		if existing {
			if err := os.Mkdir(filepath.Join(dir, "uploads"), 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(file, []byte("# retained\nlisten: 127.0.0.1:9801\nlocal_transfer_root: uploads\nhosts:\n  lab:\n    host: lab.example\n    identity: key\n"), 0640); err != nil {
				t.Fatal(err)
			}
		}
		var wg sync.WaitGroup
		tokens := make(chan string, 12)
		for range 12 {
			wg.Add(1)
			go func() {
				defer wg.Done()
				c, err := loadDaemonConfig(file)
				if err != nil {
					t.Error(err)
					return
				}
				tokens <- c.Token
				if existing && (c.Hosts["lab"].Identity != filepath.Join(dir, "key") || c.Listen != "127.0.0.1:9801" || c.LocalTransferRoot != filepath.Join(dir, "uploads")) {
					t.Error("lost existing settings")
				}
			}()
		}
		wg.Wait()
		close(tokens)
		first := ""
		for key := range tokens {
			if first == "" {
				first = key
			}
			if len(key) != 43 || key != first {
				t.Fatal("unstable token")
			}
		}
		st, err := os.Stat(file)
		if err != nil || st.Mode().Perm() != 0600 {
			t.Fatal("unsafe generated file permissions")
		}
		data, _ := os.ReadFile(file)
		if existing && !bytes.Contains(data, []byte("# retained")) {
			t.Fatal("lost existing comment")
		}
	}
}
func TestInvalidConfigIsPreserved(t *testing.T) {
	for _, data := range []string{"listen: 0.0.0.0:9876\n", "bearer_token: [SECRET]\n", "listen: broken\n", "unknown: SECRET\n", "hosts: {}\n---\nextra: SECRET\n"} {
		path := filepath.Join(t.TempDir(), "config.yaml")
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		_, err := loadDaemonConfig(path)
		if err == nil || strings.Contains(err.Error(), "SECRET") {
			t.Fatal("invalid config was accepted or disclosed")
		}
		after, _ := os.ReadFile(path)
		if string(after) != data {
			t.Fatal("rewrote invalid config")
		}
	}
}

func TestBearerOnAllMethodsAndSDKClient(t *testing.T) {
	p := newSessionPool()
	defer p.close()
	c := daemonConfig{Token: "fixture-token", Hosts: map[string]sshProfile{"lab": {Host: "lab.invalid"}}, LocalTransferRoot: t.TempDir()}
	server := httptest.NewServer(httpHandler(c, p))
	defer server.Close()
	for _, method := range []string{"GET", "POST", "DELETE", "OPTIONS"} {
		for _, token := range []string{"", "Bearer wrong", "Token fixture-token"} {
			r, _ := http.NewRequest(method, server.URL+"/mcp", nil)
			r.Header.Set("Authorization", token)
			resp, err := server.Client().Do(r)
			if err != nil {
				t.Fatal(err)
			}
			resp.Body.Close()
			if resp.StatusCode != 401 || resp.Header.Get("WWW-Authenticate") == "" {
				t.Fatalf("unauthorized %s: %d", method, resp.StatusCode)
			}
		}
	}
	r, _ := http.NewRequest("POST", server.URL+"/mcp", nil)
	r.Header.Set("Origin", "https://untrusted.invalid")
	r.Header.Set("Authorization", "Bearer "+c.Token)
	resp, err := server.Client().Do(r)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 403 {
		t.Fatal("cross-origin request accepted")
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	client := mcp.NewClient(&mcp.Implementation{Name: "agent-test", Version: "1"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: server.URL + "/mcp", HTTPClient: &http.Client{Transport: bearerTransport{c.Token, http.DefaultTransport}}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	res, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "hosts_list"})
	if err != nil || res.IsError {
		t.Fatalf("hosts_list: %v %v", res, err)
	}
	data, _ := json.Marshal(res.StructuredContent)
	if !strings.Contains(string(data), "lab") || strings.Contains(string(data), c.Token) {
		t.Fatal("unexpected discovery result")
	}
	res, err = session.CallTool(ctx, &mcp.CallToolParams{Name: "ssh_check", Arguments: map[string]any{"session_id": "not-issued"}})
	if err != nil || !res.IsError {
		t.Fatal("unregistered session accepted")
	}
	list, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	transfers := map[string]bool{"sftp_upload": false, "sftp_download": false, "sftp_copy": false}
	for _, tool := range list.Tools {
		if _, ok := transfers[tool.Name]; ok {
			transfers[tool.Name] = true
		}
	}
	for name, available := range transfers {
		if !available {
			t.Fatalf("%s unavailable with local transfers configured", name)
		}
		res, err = session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: map[string]any{
			"source_path": "/source", "destination_path": "/destination", "session_id": "not-issued",
		}})
		if err != nil || !res.IsError {
			t.Fatalf("%s accepted an unregistered session", name)
		}
	}
}

func TestConfiguredTokenIsUsedWithoutRewriting(t *testing.T) {
	for _, key := range []string{"bearer_token", "bearertoken", "bearerToken"} {
		path := filepath.Join(t.TempDir(), "cfg.yaml")
		data := []byte(key + ": configured-test-value\n")
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
		cfg, err := loadDaemonConfig(path)
		if err != nil || cfg.Token != "configured-test-value" {
			t.Fatal("configured token was not loaded")
		}
		after, _ := os.ReadFile(path)
		if !bytes.Equal(after, data) {
			t.Fatal("rewrote provided token")
		}
	}
}
