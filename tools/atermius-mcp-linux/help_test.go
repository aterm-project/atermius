package main

import (
	"bytes"
	"encoding/json"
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
}
