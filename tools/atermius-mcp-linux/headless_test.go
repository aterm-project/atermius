package main

import (
	"bytes"
	"encoding/json"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"image"
	"image/png"
	"strings"
	"testing"
)

func TestAccountModeAndNoSecrets(t *testing.T) {
	settings, err := parse("mcp-config", []string{"--account", "--format", "toml"})
	if err != nil {
		t.Fatal(err)
	}
	data, err := config(settings, "/opt/example")
	if err != nil || !strings.Contains(string(data), `["serve","--account"]`) {
		t.Fatal(string(data), err)
	}
	for _, args := range [][]string{{"--account", "host"}, {"--account", "--identity", "foo"}} {
		if _, err := parse("serve", args); err == nil {
			t.Fatal("mixed account and fixed-host options")
		}
	}
	status := publicStatus(accountSession{AccessToken: "secret-token", Bundle: "private-bundle", Access: &cloudAccess{Device: map[string]string{"signing_secret": "private-signing"}}})
	raw, _ := json.Marshal(status)
	if bytes.Contains(raw, []byte("private-")) || bytes.Contains(raw, []byte("secret-token")) || status["workspace_access"] != true {
		t.Fatal("bad account projection")
	}
}

func TestHeadlessToolScope(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	p := newSessionPool()
	defer p.close()
	for _, account := range []bool{false, true} {
		var profiles map[string]sshProfile
		if !account {
			profiles = map[string]sshProfile{"one": {Host: "host"}}
		}
		list, err := listServerTools(t.Context(), makeServer(nil, profiles, p, t.TempDir(), account))
		if err != nil {
			t.Fatal(err)
		}
		names := map[string]bool{}
		for _, tool := range list {
			names[tool.Name] = true
		}
		for _, name := range []string{"host_connect", "desktop_frame", "desktop_input", "desktop_act", "terminal_read", "terminal_write", "session_close", "account_status", "org_get", "team_vault_status", "host_copy_preview", "host_copy"} {
			if names[name] != account {
				t.Errorf("unexpected tool %s in account=%v", name, account)
			}
		}
		for _, name := range []string{"sftp_upload", "sftp_download", "scp_upload", "scp_download"} {
			if !names[name] {
				t.Error(name)
			}
		}
	}
}

func TestCopyGraphAndRepreview(t *testing.T) {
	from, to := newUUID(), newUUID()
	s := vaultState{vaults: map[string]vaultInfo{from: {ID: from, Status: "active", hasKey: true}, to: {ID: to, Status: "active", CanWrite: true, hasKey: true, Role: "owner", OrgID: newUUID()}}, live: map[string]*vaultRecord{}}
	add := func(kind string, data fields) string {
		id := newUUID()
		data["id"], data["type"] = id, kind
		r := &vaultRecord{vaultID: from, id: id, revision: newUUID(), kind: kind, data: data}
		s.live[r.key()] = r
		return id
	}
	credential := add(kindCredential, fields{"name": "login", "password": "never-print-this"})
	group := add(kindGroup, fields{"name": "ops", "default_credential_id": credential})
	bastion := add(kindHost, fields{"name": "jump", "username": "admin", "address": "jump.example.test"})
	host := add(kindHost, fields{"name": "desktop", "protocol": "rdp", "address": "desk.example.test", "jump_host_id": bastion, "group_id": group,
		"endpoints": []any{map[string]any{"protocol": "ssh", "username": "admin", "credential_id": credential}}})
	add(kindKnownHost, fields{"host": "desk.example.test", "port": json.Number("22"), "state": "trusted", "fingerprint": "SHA256:fixture", "algorithm": "ssh-ed25519"})
	in := fields{"source_vault_id": from, "target_vault_id": to, "host_ids": []any{from + "/" + host}}
	plan, err := s.planCopy(in)
	if err != nil || len(plan.created) != 5 {
		t.Fatal("missing copy dependencies", err)
	}
	desktop := plan.live[to+"/"+plan.ids[host]].data
	ssh, _ := hostForProtocol(desktop, "ssh")
	if desktop["jump_host_id"] != plan.ids[bastion] || ssh["credential_id"] != plan.ids[credential] || desktop["group_id"] != plan.ids[group] {
		t.Fatal("references not remapped")
	}
	if s.live[from+"/"+host].data["group_id"] != group {
		t.Fatal("source mutated")
	}
	out, err := plan.report("acct", "gen", nil)
	if err != nil || out["target_shared"] != true || strings.Contains(toJSON(out), "never-print-this") {
		t.Fatal("preview disclosure or incorrect sharing information")
	}
	again, err := s.planCopy(in)
	if err != nil {
		t.Fatal(err)
	}
	next, _ := again.report("acct", "gen", nil)
	if next["plan_digest"] != out["plan_digest"] {
		t.Fatal("digest unstable")
	}
	in["exclude_ids"] = []any{credential}
	if _, err := s.planCopy(in); err == nil {
		t.Fatal("copied excluded credential")
	}
	delete(in, "exclude_ids")
	for _, r := range plan.created {
		r.revision = newUUID()
		s.live[r.key()] = r
	}
	after, err := s.planCopy(in)
	if err != nil || len(after.created) != 0 {
		t.Fatal("idempotence failed", err)
	}
	s.live[from+"/"+bastion].data["jump_host_id"] = host
	if _, err := s.planCopy(in); err == nil {
		t.Fatal("jump cycle accepted")
	}
}

func TestMCPFrameRoundTrip(t *testing.T) {
	frame := image.NewRGBA(image.Rect(0, 0, 8, 4))
	result, meta, err := desktopFrameResult(frame, 11, screenArgs{Format: "png"})
	if err != nil {
		t.Fatal(err)
	}
	result.StructuredContent = meta
	packet, err := json.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	var decoded mcp.CallToolResult
	if err := json.Unmarshal(packet, &decoded); err != nil {
		t.Fatal(err)
	}
	if len(decoded.Content) != 2 {
		t.Fatal("expected one caption and one image")
	}
	content, ok := decoded.Content[1].(*mcp.ImageContent)
	if !ok || content.MIMEType != "image/png" {
		t.Fatal("not a native MCP image")
	}
	got, err := png.Decode(bytes.NewReader(content.Data))
	if err != nil || got.Bounds() != frame.Bounds() {
		t.Fatal("MCP image is not decodable", err)
	}
	unchanged, meta, err := desktopFrameResult(frame, 11, screenArgs{Revision: 11})
	if err != nil || unchanged != nil || meta["changed"] != false {
		t.Fatal("same frame was retransmitted")
	}
}
