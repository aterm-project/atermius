package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/rsa"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"golang.org/x/crypto/ssh"
)

func TestParseHostKeyPolicy(t *testing.T) {
	digest := strings.Repeat("A", 43)
	for value, want := range map[string]hostKeyPolicy{
		"":           {acceptNew: true},
		"accept_new": {acceptNew: true},
		"ask":        {},
		"SHA256:" + digest + " sha256:" + strings.Repeat("B", 43) + "=": {
			fingerprints: []string{"SHA256:" + digest, "SHA256:" + strings.Repeat("B", 43)}},
	} {
		got, err := parseHostKeyPolicy(value)
		if err != nil || got.acceptNew != want.acceptNew || strings.Join(got.fingerprints, " ") != strings.Join(want.fingerprints, " ") {
			t.Errorf("parseHostKeyPolicy(%q) = %+v, %v", value, got, err)
		}
	}
	for _, bad := range []string{"always", "SHA256:short", "accept_new ask"} {
		if _, err := parseHostKeyPolicy(bad); err == nil || !strings.Contains(err.Error(), "nothing was opened") {
			t.Errorf("parseHostKeyPolicy(%q) must be refused: %v", bad, err)
		}
	}
}

// testSSHServer serves SSH key exchanges on a loopback port with one ed25519
// host key, enough for ssh-keyscan; no login succeeds.
func testSSHServer(t *testing.T) (int, ssh.PublicKey) {
	t.Helper()
	_, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := ssh.NewSignerFromKey(private)
	if err != nil {
		t.Fatal(err)
	}
	config := &ssh.ServerConfig{PasswordCallback: func(ssh.ConnMetadata, []byte) (*ssh.Permissions, error) {
		return nil, errors.New("no login")
	}}
	config.AddHostKey(signer)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				_, _, _, _ = ssh.NewServerConn(conn, config)
				conn.Close()
			}()
		}
	}()
	return listener.Addr().(*net.TCPAddr).Port, signer.PublicKey()
}

func TestAccountHostFirstUse(t *testing.T) {
	if _, err := exec.LookPath("ssh-keyscan"); err != nil {
		t.Skip("ssh-keyscan is not installed")
	}
	port, served := testSSHServer(t)
	fingerprint := ssh.FingerprintSHA256(served)
	other := testHostKey(t)
	host := func() cloudRecords {
		return cloudRecords{"v/h": {"type": "host", "id": "h", "name": "srv", "address": "127.0.0.1",
			"port": float64(port), "username": "ops", "login": map[string]any{"password": "pw"}}}
	}
	decision := func(key ssh.PublicKey, state string) map[string]any {
		known := knownHostRecord(key, state, false)
		known["host"], known["port"] = "127.0.0.1", float64(port)
		return known
	}
	fresh := func(t *testing.T) string {
		config := t.TempDir()
		t.Setenv("XDG_CONFIG_HOME", config)
		t.Setenv("HOME", t.TempDir())
		return filepath.Join(config, name, "account", "ssh", "h", "known_hosts")
	}
	line := func(key ssh.PublicKey) string {
		return "[127.0.0.1]:" + strconv.Itoa(port) + " " + strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key)))
	}
	ctx := context.Background()
	acceptNew := hostKeyPolicy{acceptNew: true}

	t.Run("accept_new trusts a first key once and says so", func(t *testing.T) {
		cache := fresh(t)
		saved, _, err := host().target(ctx, "srv", acceptNew)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(saved.hostKeyNotice(), fingerprint) || !strings.Contains(saved.hostKeyNotice(), "not saved to the Atermius Vault") {
			t.Fatalf("notice %q", saved.hostKeyNotice())
		}
		if data, _ := os.ReadFile(cache); !strings.Contains(string(data), served.Type()) {
			t.Fatalf("first-use key not kept: %q", data)
		}
		// Known now: the next login does not report it again, even with ask.
		saved, _, err = host().target(ctx, "srv", hostKeyPolicy{})
		if err != nil || saved.hostKeyNotice() != "" {
			t.Fatalf("second login: %v %q", err, saved.hostKeyNotice())
		}
	})
	t.Run("ask refuses and names the fingerprint to pass", func(t *testing.T) {
		fresh(t)
		_, _, err := host().target(ctx, "srv", hostKeyPolicy{})
		if err == nil || !strings.Contains(err.Error(), "no trusted host key") || !strings.Contains(err.Error(), `host_key "`+fingerprint+`"`) {
			t.Fatalf("got %v", err)
		}
	})
	t.Run("an expected fingerprint trusts only that key", func(t *testing.T) {
		fresh(t)
		if _, _, err := host().target(ctx, "srv", hostKeyPolicy{fingerprints: []string{ssh.FingerprintSHA256(other)}}); err == nil ||
			!strings.Contains(err.Error(), "fingerprints passed in host_key") {
			t.Fatalf("got %v", err)
		}
		saved, _, err := host().target(ctx, "srv", hostKeyPolicy{fingerprints: []string{fingerprint}})
		if err != nil || !strings.Contains(saved.hostKeyNotice(), fingerprint) {
			t.Fatalf("got %v %q", err, saved.hostKeyNotice())
		}
	})
	t.Run("a key that changed since the last login is refused", func(t *testing.T) {
		cache := fresh(t)
		if err := os.MkdirAll(filepath.Dir(cache), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(cache, []byte(line(other)+"\n"), 0600); err != nil {
			t.Fatal(err)
		}
		if _, _, err := host().target(ctx, "srv", acceptNew); err == nil || !strings.Contains(err.Error(), "changed since this machine last connected") {
			t.Fatalf("got %v", err)
		}
	})
	t.Run("a different key trusted in the Vault is a mismatch", func(t *testing.T) {
		fresh(t)
		records := host()
		records["v/k"] = decision(other, "trusted")
		if _, _, err := records.target(ctx, "srv", acceptNew); err == nil || !strings.Contains(err.Error(), "host key mismatch") {
			t.Fatalf("got %v", err)
		}
	})
	t.Run("a revoked key is never trusted on first use", func(t *testing.T) {
		fresh(t)
		records := host()
		records["v/k"] = decision(served, "revoked")
		if _, _, err := records.target(ctx, "srv", acceptNew); err == nil || !strings.Contains(err.Error(), "revoked") {
			t.Fatalf("got %v", err)
		}
	})
	t.Run("a host refusing ssh-keyscan is left to OpenSSH accept-new on first use", func(t *testing.T) {
		cache := fresh(t)
		closed, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		closedPort := closed.Addr().(*net.TCPAddr).Port
		closed.Close()
		records := host()
		records["v/h"]["port"] = float64(closedPort)
		saved, _, err := records.target(ctx, "srv", acceptNew)
		if err != nil {
			t.Fatal(err)
		}
		if !saved.target.AcceptNewHostKeys || saved.target.FirstUseKnownHosts != cache || saved.target.KnownHosts != "" {
			t.Fatalf("target %+v", saved.target)
		}
		if saved.hostKeyNotice() != "" {
			t.Fatalf("nothing was added yet: %q", saved.hostKeyNotice())
		}
		// What OpenSSH appends during the login.
		if err := os.WriteFile(cache, []byte(line(other)+"\n"), 0600); err != nil {
			t.Fatal(err)
		}
		if text := saved.hostKeyNotice(); !strings.Contains(text, ssh.FingerprintSHA256(other)) {
			t.Fatalf("notice %q", text)
		}
		// The key is known now: still no scan, and no notice.
		saved, _, err = records.target(ctx, "srv", acceptNew)
		if err != nil || saved.target.AcceptNewHostKeys || saved.hostKeyNotice() != "" {
			t.Fatalf("second login: %v %+v", err, saved.target)
		}
		// "ask", or a host somebody decided on, is not connected to blind.
		fresh(t)
		if _, _, err := records.target(ctx, "srv", hostKeyPolicy{}); err == nil || !strings.Contains(err.Error(), "could not obtain") {
			t.Fatalf("ask: %v", err)
		}
		records["v/k"] = decision(other, "trusted")
		records["v/k"]["port"] = float64(closedPort)
		if _, _, err := records.target(ctx, "srv", acceptNew); err == nil || !strings.Contains(err.Error(), "could not obtain") {
			t.Fatalf("decided: %v", err)
		}
	})
	t.Run("without a scan, a key in ~/.ssh/known_hosts is used if the Vault agrees", func(t *testing.T) {
		writeLocal := func(key ssh.PublicKey, port int) {
			home := os.Getenv("HOME")
			if err := os.MkdirAll(filepath.Join(home, ".ssh"), 0700); err != nil {
				t.Fatal(err)
			}
			text := "[127.0.0.1]:" + strconv.Itoa(port) + " " + strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key))) + "\n"
			if err := os.WriteFile(filepath.Join(home, ".ssh", "known_hosts"), []byte(text), 0600); err != nil {
				t.Fatal(err)
			}
		}
		closed, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		closedPort := closed.Addr().(*net.TCPAddr).Port
		closed.Close()
		records := host()
		records["v/h"]["port"] = float64(closedPort)
		records["v/k"] = decision(other, "trusted")
		records["v/k"]["port"] = float64(closedPort)
		cache := fresh(t)
		writeLocal(other, closedPort)
		saved, _, err := records.target(ctx, "srv", acceptNew)
		if err != nil || saved.target.AcceptNewHostKeys || saved.hostKeyNotice() != "" {
			t.Fatalf("got %v %+v", err, saved.target)
		}
		if data, _ := os.ReadFile(cache); !strings.Contains(string(data), strings.Fields(string(ssh.MarshalAuthorizedKey(other)))[1]) {
			t.Fatalf("cache %q", data)
		}
		// The Vault revoked it: ~/.ssh/known_hosts does not bring it back.
		fresh(t)
		writeLocal(other, closedPort)
		records["v/k"] = decision(other, "revoked")
		records["v/k"]["port"] = float64(closedPort)
		if _, _, err := records.target(ctx, "srv", acceptNew); err == nil {
			t.Fatal("a revoked key was used")
		}
	})
	t.Run("a different key in ~/.ssh/known_hosts is a mismatch", func(t *testing.T) {
		fresh(t)
		home := os.Getenv("HOME")
		if err := os.MkdirAll(filepath.Join(home, ".ssh"), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(home, ".ssh", "known_hosts"), []byte(line(other)+"\n"), 0600); err != nil {
			t.Fatal(err)
		}
		if _, _, err := host().target(ctx, "srv", acceptNew); err == nil || !strings.Contains(err.Error(), "~/.ssh/known_hosts") {
			t.Fatalf("got %v", err)
		}
	})
}

func TestDirectHostFirstUse(t *testing.T) {
	config := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", config)
	t.Setenv("HOME", t.TempDir())
	file := filepath.Join(config, name, "first_use_known_hosts")
	ctx := context.Background()

	asked, notice, err := prepareDirectHostKey(ctx, sshcore.Target{Host: "db.lan"}, hostKeyPolicy{})
	if err != nil || asked.AcceptNewHostKeys || asked.FirstUseKnownHosts != file || notice() != "" {
		t.Fatalf("ask keeps strict checking with earlier first-use keys: %+v %v", asked, err)
	}
	prepared, notice, err := prepareDirectHostKey(ctx, sshcore.Target{Host: "db.lan", Port: 2222}, hostKeyPolicy{acceptNew: true})
	if err != nil || !prepared.AcceptNewHostKeys || prepared.FirstUseKnownHosts != file {
		t.Fatalf("accept_new: %+v %v", prepared, err)
	}
	// What OpenSSH's accept-new appends during the login.
	key := testHostKey(t)
	if err := os.WriteFile(file, []byte("[db.lan]:2222 "+string(ssh.MarshalAuthorizedKey(key))), 0600); err != nil {
		t.Fatal(err)
	}
	if text := notice(); !strings.Contains(text, ssh.FingerprintSHA256(key)) || !strings.Contains(text, "db.lan:2222") || !strings.Contains(text, file) {
		t.Fatalf("notice %q", text)
	}

	if _, err := exec.LookPath("ssh-keyscan"); err != nil {
		return
	}
	port, served := testSSHServer(t)
	target := sshcore.Target{Host: "127.0.0.1", Port: port}
	if _, _, err := prepareDirectHostKey(ctx, target, hostKeyPolicy{fingerprints: []string{ssh.FingerprintSHA256(key)}}); err == nil ||
		!strings.Contains(err.Error(), ssh.FingerprintSHA256(served)) {
		t.Fatalf("a fingerprint that does not match: %v", err)
	}
	_, notice, err = prepareDirectHostKey(ctx, target, hostKeyPolicy{fingerprints: []string{ssh.FingerprintSHA256(served)}})
	if err != nil || !strings.Contains(notice(), ssh.FingerprintSHA256(served)) {
		t.Fatalf("matching fingerprint: %v", err)
	}
	// Known now: nothing more to add.
	_, notice, err = prepareDirectHostKey(ctx, target, hostKeyPolicy{fingerprints: []string{ssh.FingerprintSHA256(served)}})
	if err != nil || notice() != "" {
		t.Fatalf("second time: %v %q", err, notice())
	}
}

func TestOnlyRSA(t *testing.T) {
	private, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	rsaKey, err := ssh.NewPublicKey(&private.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	line := func(key ssh.PublicKey) []byte {
		return []byte("h " + strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key))))
	}
	rsaLines, edLines := parseKnownHostLines(line(rsaKey)), parseKnownHostLines(line(testHostKey(t)))
	if len(rsaLines) != 1 || len(edLines) != 1 {
		t.Fatalf("fixtures: %d %d", len(rsaLines), len(edLines))
	}
	if !onlyRSA(rsaLines) || onlyRSA(append(rsaLines, edLines...)) || onlyRSA(nil) {
		t.Fatal("ssh-rsa is allowed only for a host whose trusted keys are all RSA")
	}
}
