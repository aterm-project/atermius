package main

import (
	"context"
	"crypto/ed25519"
	"net"
	"strings"
	"testing"

	"golang.org/x/crypto/ssh"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
)

func TestHostSourceDevice(t *testing.T) {
	self := "11111111-1111-4111-8111-111111111111"
	other := "22222222-2222-4222-8222-222222222222"
	host := func(manifest map[string]any, protocol string) map[string]any {
		h := map[string]any{"type": "host", "_manifest": manifest}
		if protocol != "" {
			h["protocol"] = protocol
		}
		return h
	}
	cases := []struct {
		name string
		host map[string]any
		want string
	}{
		{"no manifest", map[string]any{"type": "host"}, ""},
		{"local", host(map[string]any{"connection_source": "local"}, ""), ""},
		{"server", host(map[string]any{"connection_source": "server", "ssh_connection_mode": "cloud"}, ""), ""},
		{"device", host(map[string]any{"connection_source": "device:" + other, "ssh_connection_mode": "device"}, ""), other},
		{"device upper case", host(map[string]any{"connection_source": "device:" + strings.ToUpper(other)}, ""), other},
		{"older client set Server later", host(map[string]any{"connection_source": "device:" + other, "ssh_connection_mode": "cloud"}, ""), ""},
		{"telnet ignores the SSH legacy key", host(map[string]any{"connection_source": "device:" + other, "ssh_connection_mode": "cloud"}, "telnet"), other},
		{"this device itself", host(map[string]any{"connection_source": "device:" + self}, ""), ""},
		{"not a uuid", host(map[string]any{"connection_source": "device:x; rm -rf /"}, ""), ""},
	}
	for _, c := range cases {
		if _, got := hostConnectionSource(c.host, self); got != c.want {
			t.Errorf("%s: got %q want %q", c.name, got, c.want)
		}
	}
}

func TestServerSourceIsNotLocal(t *testing.T) {
	other := "22222222-2222-4222-8222-222222222222"
	for _, manifest := range []map[string]any{
		{"connection_source": "server"},
		{"connection_source": "server", "ssh_connection_mode": "cloud"},
		{"ssh_connection_mode": "cloud"},
		{"connection_source": "device:" + other, "ssh_connection_mode": "cloud"},
	} {
		if kind, _ := hostConnectionSource(map[string]any{"_manifest": manifest}, ""); kind != sourceServer {
			t.Errorf("%v: got %s, want server", manifest, kind)
		}
	}
	// An older client set Local later: the legacy "device" wins over Server.
	if kind, _ := hostConnectionSource(map[string]any{"_manifest": map[string]any{
		"connection_source": "server", "ssh_connection_mode": "device"}}, ""); kind != sourceLocal {
		t.Errorf("legacy device over stored server: %s", kind)
	}
	records := cloudRecords{"v/h": {
		"type": "host", "id": "h", "name": "srv", "address": "db.lan",
		"_manifest": map[string]any{"connection_source": "server"},
	}}
	if _, _, err := records.target(context.Background(), "srv", hostKeyPolicy{acceptNew: true}); err == nil ||
		!strings.Contains(err.Error(), "Server") {
		t.Fatalf("a Server-source host must be refused, not connected directly: %v", err)
	}
}

func TestVaultHostKeyDecisionBeatsKnownHosts(t *testing.T) {
	_, private, _ := ed25519.GenerateKey(nil)
	signer, _ := ssh.NewSignerFromKey(private)
	public := signer.PublicKey()
	fingerprint := ssh.FingerprintSHA256(public)
	localTrusts := func(string, net.Addr, ssh.PublicKey) error { return nil }
	known := func(state string) cloudRecords {
		return cloudRecords{"v/k": {
			"type": "knownHost", "host": "db.lan", "port": float64(2222), "fingerprint": fingerprint, "state": state,
		}}
	}
	if known("revoked").hostKeyTrusted("v/", "db.lan", 2222, public, localTrusts) {
		t.Fatal("a key the Vault revoked must not be accepted from ~/.ssh/known_hosts")
	}
	if !known("trusted").hostKeyTrusted("v/", "db.lan", 2222, public, nil) {
		t.Fatal("a Vault-trusted key")
	}
	if known("pending").hostKeyTrusted("v/", "db.lan", 2222, public, localTrusts) {
		t.Fatal("any Vault decision replaces known_hosts")
	}
	if !(cloudRecords{}).hostKeyTrusted("v/", "db.lan", 2222, public, localTrusts) {
		t.Fatal("without a Vault decision known_hosts counts")
	}
	if known("revoked").hostKeyTrusted("w/", "db.lan", 2222, public, nil) {
		t.Fatal("records of another vault do not count")
	}
}

func TestViaTargetRefusesJumpAndBadIDs(t *testing.T) {
	if _, err := (sshcore.Target{Host: "db.lan", Via: "22222222-2222-4222-8222-222222222222", Jump: "bastion"}).Normalize(); err == nil {
		t.Fatal("a device source with a jump host must be refused")
	}
	if _, err := (sshcore.Target{Host: "db.lan", Via: "not-a-device"}).Normalize(); err == nil {
		t.Fatal("an invalid device id must be refused")
	}
	if _, err := (sshcore.Target{Host: "db.lan", Via: "22222222-2222-4222-8222-222222222222"}).Normalize(); err != nil {
		t.Fatal(err)
	}
}
