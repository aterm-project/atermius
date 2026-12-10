package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestGeneratedSettingsSurviveDifferentWorkingDirectory(t *testing.T) {
	dir := t.TempDir()
	t.Chdir(dir)
	s, err := parse("mcp-config", []string{"-F", "ssh config", "-p", "2200", "-i", "client", "--known-hosts", "pinned", "--jump", "ops@gateway:2201", "--connect-timeout", "20", "--log-source", "ssh.service", "--log-source", "/var/log/agent", "--local-transfer-root", ".", "ops@[::1]"})
	if err != nil {
		t.Fatal(err)
	}
	data, err := config(s, "/bin with spaces/atermius-mcp-linux")
	if err != nil {
		t.Fatal(err)
	}
	var entries struct {
		MCPServers map[string]entry `json:"mcpServers"`
	}
	if err = json.Unmarshal(data, &entries); err != nil {
		t.Fatal(err)
	}
	agent := entries.MCPServers[name]
	t.Chdir(t.TempDir())
	got, err := parse("serve", agent.Args[1:])
	if err != nil {
		t.Fatal(err)
	}
	if got.target != s.target || !filepath.IsAbs(got.target.Identity) || !reflect.DeepEqual(got.logSources, s.logSources) || got.transferRoot != dir {
		t.Fatalf("lost settings: %+v", got)
	}
}

func TestRejectInvalidConnectionSettings(t *testing.T) {
	for _, args := range [][]string{{"-p", "0", "example"}, {"-p", "65536", "example"}, {"--connect-timeout", "0", "example"}, {"--host", "-oProxyCommand=test"}, {"--jump", "bad hop", "example"}, {"--log-source", "../messages", "example"}} {
		if _, err := parse("serve", args); err == nil {
			t.Errorf("accepted %v", args)
		}
	}
}

func TestConfigFileIsCompleteAndPreservesOtherEntries(t *testing.T) {
	s, err := parse("mcp-config", []string{"--output", filepath.Join(t.TempDir(), "agent.json"), "example"})
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := writeConfig(s, &bytes.Buffer{}); err != nil {
			t.Fatal(err)
		}
	}
	st, err := os.Stat(s.output)
	if err != nil || st.Mode().Perm() != 0600 {
		t.Fatalf("config permissions: %v %v", st, err)
	}
	if err := os.WriteFile(s.output, []byte("existing config"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := writeConfig(s, &bytes.Buffer{}); err == nil {
		t.Fatal("replaced unrelated config")
	}
	data, err := os.ReadFile(s.output)
	if err != nil || string(data) != "existing config" {
		t.Fatalf("lost existing configuration: %v", err)
	}
}

// Verify a stock SDK client can discover the default surface before SSH login.
func TestAgentDiscoveryWithoutLogSources(t *testing.T) {
	ctx := t.Context()
	s, err := parse("serve", []string{"docs.invalid"})
	if err != nil {
		t.Fatal(err)
	}
	ct, st := mcp.NewInMemoryTransports()
	pool := newSessionPool()
	defer pool.close()
	ss, err := newServer(&s, nil, pool, s.transferRoot).Connect(ctx, st, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ss.Close()
	client, err := mcp.NewClient(&mcp.Implementation{Name: "agent-test", Version: "1"}, nil).Connect(ctx, ct, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	list, err := client.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(list.Tools) != 17 {
		t.Fatalf("unexpected tools: %v", list.Tools)
	}
	for _, tool := range list.Tools {
		if tool.Name == "ssh_service_logs" || tool.Name == "sftp_upload" || tool.Name == "sftp_download" || tool.OutputSchema == nil {
			t.Errorf("unexpected discovery entry: %s", tool.Name)
		}
	}
	host, err := client.CallTool(ctx, &mcp.CallToolParams{Name: "host_get"})
	if err != nil || host.IsError || host.StructuredContent == nil {
		t.Fatalf("host_get: %v %v", host, err)
	}
}
