package main

import (
	"context"
	"crypto/ed25519"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/crypto/ssh"
)

func testHostKey(t *testing.T) ssh.PublicKey {
	t.Helper()
	_, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	signer, err := ssh.NewSignerFromKey(private)
	if err != nil {
		t.Fatal(err)
	}
	return signer.PublicKey()
}

func knownHostRecord(public ssh.PublicKey, state string, own bool) map[string]any {
	record := map[string]any{
		"type": "knownHost", "host": "db.lan", "port": float64(2222), "algorithm": public.Type(),
		"fingerprint": ssh.FingerprintSHA256(public), "state": state,
	}
	if own {
		record[ownAuthorField] = true
	}
	return record
}

func TestHostKeyDecisionAcrossOwnVaults(t *testing.T) {
	public := testHostKey(t)
	localTrusts := func(string, net.Addr, ssh.PublicKey) error { return nil }
	cases := []struct {
		name    string
		records cloudRecords
		local   ssh.HostKeyCallback
		want    bool
	}{
		{"this account trusted it in another Vault", cloudRecords{
			"w/k": knownHostRecord(public, "trusted", true)}, nil, true},
		{"another member's decision stays in its shared Vault", cloudRecords{
			"w/k": knownHostRecord(public, "trusted", false)}, nil, false},
		{"the host's own Vault decides first", cloudRecords{
			"v/k": knownHostRecord(public, "revoked", false),
			"w/k": knownHostRecord(public, "trusted", true)}, nil, false},
		{"a pending decision in the host's Vault still decides", cloudRecords{
			"v/k": knownHostRecord(public, "pending", false),
			"w/k": knownHostRecord(public, "trusted", true)}, localTrusts, false},
		{"this account's revocation beats known_hosts", cloudRecords{
			"w/k": knownHostRecord(public, "revoked", true)}, localTrusts, false},
		{"a revocation in any own Vault wins", cloudRecords{
			"w/k": knownHostRecord(public, "trusted", true),
			"x/k": knownHostRecord(public, "revoked", true)}, nil, false},
		{"a pending decision elsewhere leaves known_hosts", cloudRecords{
			"w/k": knownHostRecord(public, "pending", true)}, localTrusts, true},
	}
	for _, c := range cases {
		if got := c.records.hostKeyTrusted("v/", "db.lan", 2222, public, c.local); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

func TestKnownHostKeyTypes(t *testing.T) {
	ed := testHostKey(t)
	ecdsa := map[string]any{"type": "knownHost", "host": "db.lan", "port": float64(2222),
		"algorithm": ssh.KeyAlgoECDSA384, "fingerprint": "SHA256:x", "state": "trusted", ownAuthorField: true}
	rsa := map[string]any{"type": "knownHost", "host": "db.lan", "port": float64(2222),
		"algorithm": ssh.KeyAlgoRSA, "fingerprint": "SHA256:y", "state": "revoked"}
	foreign := map[string]any{"type": "knownHost", "host": "db.lan", "port": float64(2222),
		"algorithm": ssh.KeyAlgoRSA, "fingerprint": "SHA256:z", "state": "trusted"}
	records := cloudRecords{"v/a": knownHostRecord(ed, "trusted", false), "w/b": ecdsa, "v/c": rsa, "w/d": foreign}
	if got := records.knownHostKeyTypes("v/", "db.lan", 2222); !slices.Equal(got, []string{"ecdsa", "ed25519"}) {
		t.Fatalf("only trusted keys of this Vault and own Vaults narrow the scan: %v", got)
	}
	if got := (cloudRecords{}).knownHostKeyTypes("v/", "db.lan", 2222); got != nil {
		t.Fatalf("without a decision every type is scanned: %v", got)
	}
	unknown := knownHostRecord(ed, "trusted", false)
	delete(unknown, "algorithm")
	if got := (cloudRecords{"v/a": unknown}).knownHostKeyTypes("v/", "db.lan", 2222); got != nil {
		t.Fatalf("a record without its algorithm scans every type: %v", got)
	}
	if got := scanFamilies([][]string{{ssh.KeyAlgoED25519}, {ssh.KeyAlgoECDSA256}, {ssh.KeyAlgoRSASHA512}},
		[]string{"ed25519"}); len(got) != 1 || got[0][0] != ssh.KeyAlgoED25519 {
		t.Fatalf("a device scan asks only for the wanted family: %v", got)
	}
}

func TestUntrustedHostKeySaysWhy(t *testing.T) {
	offered, pinned := testHostKey(t), testHostKey(t)
	offer := ssh.FingerprintSHA256(offered)
	cases := []struct {
		records cloudRecords
		want    []string
	}{
		{cloudRecords{}, []string{"no trusted host key for db.lan:2222", offer}},
		{cloudRecords{"v/k": knownHostRecord(pinned, "trusted", false)},
			[]string{"host key mismatch", ssh.FingerprintSHA256(pinned), offer}},
		{cloudRecords{"v/k": knownHostRecord(offered, "revoked", false)}, []string{"revoked", offer}},
	}
	for _, c := range cases {
		err := c.records.untrustedHostKey("v/", "db.lan", 2222, []ssh.PublicKey{offered}, nil, nil, hostKeyPolicy{})
		for _, want := range c.want {
			if err == nil || !strings.Contains(err.Error(), want) {
				t.Errorf("error %v does not say %q", err, want)
			}
		}
	}
}

// A host that refuses the scan (a rate limit) is still identified by the keys
// an earlier login verified, as long as Atermius still trusts them.
func TestTargetFallsBackToVerifiedKeysWhenScanFails(t *testing.T) {
	if _, err := exec.LookPath("ssh-keyscan"); err != nil {
		t.Skip("ssh-keyscan is not installed")
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close() // nothing listens: the scan fails
	config := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", config)
	t.Setenv("HOME", t.TempDir())
	public := testHostKey(t)
	known := knownHostRecord(public, "trusted", false)
	known["host"], known["port"] = "127.0.0.1", float64(port)
	records := cloudRecords{
		"v/h": {"type": "host", "id": "h", "name": "srv", "address": "127.0.0.1", "port": float64(port),
			"username": "ops", "login": map[string]any{"password": "pw"}},
		"v/k": known,
	}
	cache := filepath.Join(config, name, "account", "ssh", "h", "known_hosts")
	if err := os.MkdirAll(filepath.Dir(cache), 0700); err != nil {
		t.Fatal(err)
	}
	line := "[127.0.0.1]:" + strconv.Itoa(port) + " " + strings.TrimSpace(string(ssh.MarshalAuthorizedKey(public)))
	if err := os.WriteFile(cache, []byte("# earlier login\n"+line+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	saved, password, err := records.target(context.Background(), "srv", hostKeyPolicy{acceptNew: true})
	if err != nil {
		t.Fatalf("verified keys must carry a failed scan: %v", err)
	}
	if password != "pw" || saved.target.KnownHosts != cache {
		t.Fatalf("unexpected target %+v", saved.target)
	}
	if data, _ := os.ReadFile(cache); strings.TrimSpace(string(data)) != line {
		t.Fatalf("cache rewritten as %q", data)
	}
	known["state"] = "revoked"
	if _, _, err := records.target(context.Background(), "srv", hostKeyPolicy{acceptNew: true}); err == nil ||
		!strings.Contains(err.Error(), "could not obtain the host public key") {
		t.Fatalf("a revoked cached key must not be used: %v", err)
	}
}
