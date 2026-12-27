package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Every tool the server offers is described by help, under a named group,
// with the same parameters the tool itself declares.
func TestHelpCoversEveryTool(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	pool := newSessionPool()
	defer pool.close()
	ctx := t.Context()
	clientSide, serverSide := mcp.NewInMemoryTransports()
	serving, err := newServer(nil, nil, pool, t.TempDir()).Connect(ctx, serverSide, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer serving.Close()
	client, err := mcp.NewClient(&mcp.Implementation{Name: "agent-test", Version: "1"}, nil).Connect(ctx, clientSide, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	ask := func(topic string) (map[string]any, bool) {
		t.Helper()
		arguments := map[string]any{}
		if topic != "" {
			arguments["topic"] = topic
		}
		result, err := client.CallTool(ctx, &mcp.CallToolParams{Name: "help", Arguments: arguments})
		if err != nil {
			t.Fatal(err)
		}
		if result.IsError {
			return map[string]any{"error": result.Content[0].(*mcp.TextContent).Text}, true
		}
		data, _ := json.Marshal(result.StructuredContent)
		var answer map[string]any
		json.Unmarshal(data, &answer)
		return answer, false
	}
	listed, err := client.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	overview, failed := ask("")
	if failed || !strings.Contains(overview["guide"].(string), "hosts_list") {
		t.Fatalf("overview: %v", overview)
	}
	grouped := map[string]string{}
	for _, group := range overview["groups"].([]any) {
		for _, row := range group.(map[string]any)["tools"].([]any) {
			grouped[row.(map[string]any)["tool"].(string)] = group.(map[string]any)["group"].(string)
		}
	}
	for _, tool := range listed.Tools {
		if group := grouped[tool.Name]; group == "" || group == "other" {
			t.Errorf("%s is in group %q of the overview", tool.Name, group)
		}
		detail, failed := ask(tool.Name)
		if failed || detail["description"] != tool.Description {
			t.Fatalf("help for %s: %v", tool.Name, detail)
		}
		declared, _ := tool.InputSchema.(map[string]any)["properties"].(map[string]any)
		if len(detail["parameters"].([]any)) != len(declared) {
			t.Errorf("help for %s lists %d of %d parameters", tool.Name, len(detail["parameters"].([]any)), len(declared))
		}
	}
	if len(grouped) != len(listed.Tools) || grouped["help"] != "help" || grouped["host_get"] != "sessions" || grouped["host_delete"] != "vault" {
		t.Fatalf("overview lists %d of %d tools: %v", len(grouped), len(listed.Tools), grouped)
	}
	vault, failed := ask("vault")
	if failed || len(vault["tools"].([]any)) != 18 {
		t.Fatalf("group help: %v", vault)
	}
	host, _ := ask("host_delete")
	if host["effect"] != "changes or deletes" || host["parameters"].([]any)[0].(map[string]any)["required"] != true {
		t.Fatalf("host_delete: %v", host)
	}
	if read, _ := ask("vault_records"); read["effect"] != "reads" {
		t.Fatalf("vault_records: %v", read)
	}
	if near, failed := ask("credential"); !failed || !strings.Contains(near["error"].(string), "credential_update") {
		t.Fatalf("partial name: %v", near)
	}
	if _, failed = ask("no-such-thing"); !failed {
		t.Fatal("an unknown topic was answered")
	}
	if overview["related_topic"] != "skydive" {
		t.Fatal("desktop guide not discoverable")
	}
	for _, topic := range []string{"skydive", "Desktop", " Open Skydive ", "vision", "桌面"} {
		answer, failed := ask(topic)
		if failed || answer["topic"] != "skydive" || answer["planner_config"] != "not_configured" {
			t.Fatalf("desktop help %s: %v", topic, answer)
		}
	}
	for _, name := range []string{"host_connect", "desktop_frame", "desktop_act", "desktop_stop", "desktop_task"} {
		detail, failed := ask(name)
		if failed || detail["related_topic"] != "skydive" {
			t.Errorf("missing guide for %s", name)
		}
	}
	// Pairing may change during a long-running MCP session. Only its coarse
	// configuration state is public, never part of the paired credentials.
	dir := filepath.Join(os.Getenv("XDG_CONFIG_HOME"), "atermius-skydive")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	config := plannerConfig{URL: "wss://private-planner.invalid/path", Key: strings.Repeat("a", 64), ControlsHost: "private-host"}
	data, _ := json.Marshal(config)
	path := filepath.Join(dir, "client.json")
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	paired, failed := ask("skydive")
	encoded, _ := json.Marshal(paired)
	if failed || paired["planner_config"] != "configured" || len(paired["examples"].([]any)) != 4 {
		t.Fatal("pairing was not refreshed")
	}
	for _, private := range []string{config.URL, config.Key, config.ControlsHost, dir} {
		if bytes.Contains(encoded, []byte(private)) {
			t.Fatal("private data returned by help")
		}
	}
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if answer, failed := ask("skydive"); failed || answer["planner_config"] != "invalid" {
		t.Fatal("unsafe file was not detected")
	}
	sshOnly := []*mcp.Tool{{Name: "ssh_exec"}, {Name: "help"}}
	if _, err := helpAnswer(sshOnly, "", "skydive"); err == nil {
		t.Fatal("desktop help offered in SSH-only mode")
	}
	if overview, err := helpAnswer(sshOnly, "", ""); err != nil || overview["related_topic"] != nil {
		t.Fatal("desktop help leaked into SSH overview")
	}
}

func TestHelpCommand(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	var out bytes.Buffer
	if err := helpCommand(nil, &out); err != nil || !strings.Contains(out.String(), "help [subcommand") {
		t.Fatalf("usage: %v %s", err, out.String())
	}
	out.Reset()
	if err := helpCommand([]string{"tools"}, &out); err != nil || !strings.Contains(out.String(), "sftp_upload") || !strings.Contains(out.String(), "record_restore") {
		t.Fatalf("tools: %v %s", err, out.String())
	}
	out.Reset()
	if err := helpCommand([]string{"host_update"}, &out); err != nil || !strings.Contains(out.String(), "expose_to_network (boolean)") ||
		!strings.Contains(out.String(), "host (string, required)") || !strings.Contains(out.String(), "password (string, secret)") {
		t.Fatalf("host_update: %v %s", err, out.String())
	}
	if err := helpCommand([]string{"nope"}, &out); err == nil {
		t.Fatal("an unknown topic was answered")
	}
	out.Reset()
	if err := helpCommand([]string{"skydive"}, &out); err != nil {
		t.Fatal(err)
	}
	for _, part := range []string{"Open Skydive", "planner_config = not_configured", "image_url", "desktop_task", "observe_only", "desktop_stop", "handoff", "engine=caller", "needs_action", "stale_frame"} {
		if !strings.Contains(out.String(), part) {
			t.Errorf("missing %s in desktop help", part)
		}
	}
	out.Reset()
	if err := helpCommand([]string{"desktop_act"}, &out); err != nil || !strings.Contains(out.String(), "maxItems 16") || !strings.Contains(out.String(), "maxLength 1024") || !strings.Contains(out.String(), "help skydive") {
		t.Error("missing nested step limits or guide")
	}
}
