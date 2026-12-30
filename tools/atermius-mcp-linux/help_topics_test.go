package main

import (
	"bytes"
	"slices"
	"strings"
	"testing"
)

func TestHelpTopics(t *testing.T) {
	pool := newSessionPool()
	defer pool.close()
	tools, err := listServerTools(t.Context(), newServer(nil, nil, pool, t.TempDir()))
	if err != nil {
		t.Fatal(err)
	}
	const guide = "Server guidance"
	ask := func(topic string) map[string]any {
		t.Helper()
		answer, err := helpAnswer(tools, guide, topic)
		if err != nil {
			t.Fatal(err)
		}
		return answer
	}
	index := ask(" INDEX ")
	groups, ok := index["index"].(map[string][]string)
	if !ok || len(index) != 1 {
		t.Fatalf("expected only grouped names, got %v", index)
	}
	if answer := ask("guide"); len(answer) != 1 || answer["guide"] != guide {
		t.Fatal("guide included the catalog or omitted the instructions")
	}
	count := 0
	for _, names := range groups {
		count += len(names)
	}
	if count != len(tools) {
		t.Fatalf("index has %d entries for %d tools", count, len(tools))
	}
	summaries := map[string]string{}
	for _, tool := range tools {
		if !slices.Contains(groups[helpGroupOf(tool.Name)], tool.Name) {
			t.Errorf("missing or misplaced tool %s", tool.Name)
		}
		summary := firstSentence(tool.Description)
		if other := summaries[summary]; other != "" {
			t.Errorf("%s and %s have the same summary", tool.Name, other)
		}
		summaries[summary] = tool.Name
	}
	for _, topic := range []string{"", "tools"} {
		full := ask(topic)
		if full["guide"] != guide || full["groups"] == nil {
			t.Fatalf("missing full overview for %q", topic)
		}
		for _, group := range full["groups"].([]map[string]any) {
			key := group["group"].(string)
			if key == "team" || key == "protocols" {
				detail := ask(key)["about"].(string)
				if group["about"] != firstSentence(detail) || group["about"] == detail {
					t.Errorf("expected a summary and separate %s details", key)
				}
			}
		}
	}
	if detail := ask("sftp_stat"); detail["parameters"] == nil || detail["guide"] != nil || detail["groups"] != nil {
		t.Fatal("tool lookup should return just its own details")
	}
	for _, topic := range []string{"index", "guide", "terminal_send_keys"} {
		var out bytes.Buffer
		if err := helpCommand([]string{topic}, &out); err != nil {
			t.Fatal(err)
		}
		text := out.String()
		switch topic {
		case "index":
			if !strings.Contains(text, "terminal_wait") || strings.Contains(text, "Parameters") {
				t.Fatal("CLI index should only list names")
			}
		case "guide":
			if !strings.Contains(text, "ssh_run") || strings.Contains(text, "sftp_stat") {
				t.Fatal("CLI guide should only print instructions")
			}
		case "terminal_send_keys":
			if !strings.Contains(text, "ctrl_c") || !strings.Contains(text, "f12") {
				t.Fatal("CLI help omitted valid key names")
			}
		}
	}
}
