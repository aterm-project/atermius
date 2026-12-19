package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"golang.org/x/crypto/ssh"
)

// The shared fixture pins every random value, so the sealed envelope must
// equal the one every other client produces.
func TestSealCloudRecordMatchesProtocolFixture(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "protocol", "sync-fixtures", "record-envelope-v1.json"))
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Context  map[string]string `json:"context"`
		TestOnly map[string]string `json:"test_only"`
		Plain    string            `json:"plaintext_jcs_utf8"`
		Envelope map[string]any    `json:"envelope"`
	}
	if err = json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}
	decode := func(name string) []byte {
		value, err := decodeCloud(fixture.TestOnly[name])
		if err != nil {
			t.Fatal(err)
		}
		return value
	}
	plaintext, err := decodeRecordJSON([]byte(fixture.Plain))
	if err != nil {
		t.Fatal(err)
	}
	envelope, err := sealCloudRecord(recordWrite{
		serverSpaceID: fixture.Context["server_space_id"], vaultID: fixture.Context["vault_id"],
		recordID: fixture.Context["record_id"], deviceID: fixture.Context["device_id"], deviceSeq: "1",
		keyEpoch: "1", membership: "1", operation: "create", plaintext: plaintext,
	}, decode("vault_key_base64url"), ed25519.NewKeyFromSeed(decode("signing_seed_base64url")), recordSeal{
		revisionID: fixture.Context["revision_id"], opID: fixture.Context["op_id"],
		salt: decode("kdf_salt_base64url"), nonce: decode("nonce_base64url"),
	})
	if err != nil {
		t.Fatal(err)
	}
	got, _ := canonicalCloud(envelope)
	want, _ := canonicalCloud(fixture.Envelope)
	if !bytes.Equal(got, want) {
		t.Fatalf("sealed envelope differs from the fixture\n got %s\nwant %s", got, want)
	}
	access := &cloudAccess{ServerSpaceID: fixture.Context["server_space_id"]}
	record, err := decryptCloudRecord(access, decode("vault_key_base64url"), envelope, fixture.TestOnly["signing_public_key_base64url"])
	if err != nil || record["name"] != "Fixture host" {
		t.Fatalf("round trip: %v %v", record, err)
	}
}

func TestNextDeviceSeqNeverRepeats(t *testing.T) {
	dir := t.TempDir()
	seen := map[string]bool{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 25 {
				value, err := nextDeviceSeq(dir)
				if err != nil {
					t.Error(err)
					return
				}
				mu.Lock()
				if seen[value] || strings.HasPrefix(value, "0") {
					t.Errorf("sequence %s repeated or not canonical", value)
				}
				seen[value] = true
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
}

func TestCanonicalKnownHost(t *testing.T) {
	for input, want := range map[string]string{
		"DB.Example.COM.": "db.example.com", "192.0.2.7": "192.0.2.7",
		"2001:DB8:0:0:0:0:0:1": "2001:db8::1", "[2001:db8::1]": "2001:db8::1",
	} {
		if got, err := canonicalKnownHost(input); err != nil || got != want {
			t.Errorf("%s: got %q %v, want %q", input, got, err, want)
		}
	}
	for _, input := range []string{"", "a b", "fe80::1%eth0", "1.2.3", "-bad.example", "::ffff:1.2.3.4"} {
		if got, err := canonicalKnownHost(input); err == nil {
			t.Errorf("%q was accepted as %q", input, got)
		}
	}
}

// fakeVaultServer keeps record heads the way the sync server does, for one
// Vault and one signed-in CLI device.
type fakeVaultServer struct {
	t         *testing.T
	mu        sync.Mutex
	public    ed25519.PublicKey
	key       []byte
	access    *cloudAccess
	heads     map[string]map[string]any // record ID to envelope
	revisions map[string]map[string]any // revision ID to envelope
	sequences map[string]bool
	readOnly  bool
	pushes    int
}

const (
	testVault  = "20000000-0000-4000-8000-000000000002"
	testSpace  = "10000000-0000-4000-8000-000000000001"
	testDevice = "60000000-0000-4000-8000-000000000006"
)

func newFakeVaultServer(t *testing.T) (*fakeVaultServer, *httptest.Server) {
	t.Helper()
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	public, private, _ := ed25519.GenerateKey(rand.Reader)
	key := make([]byte, 32)
	rand.Read(key)
	fake := &fakeVaultServer{t: t, public: public, key: key, heads: map[string]map[string]any{},
		revisions: map[string]map[string]any{}, sequences: map[string]bool{}}
	fake.access = &cloudAccess{Format: "test", ServerSpaceID: testSpace, Device: map[string]string{
		"device_id": testDevice, "signing_secret": base64.RawURLEncoding.EncodeToString(private)}}
	fake.access.Vaults = append(fake.access.Vaults, struct {
		ID   string `json:"vault_id"`
		Keys []struct {
			Epoch      string `json:"key_epoch"`
			Membership string `json:"membership_version"`
			Key        string `json:"key"`
		} `json:"keys"`
	}{ID: testVault, Keys: []struct {
		Epoch      string `json:"key_epoch"`
		Membership string `json:"membership_version"`
		Key        string `json:"key"`
	}{{"1", "1", base64.RawURLEncoding.EncodeToString(key)}}})
	server := httptest.NewServer(http.HandlerFunc(fake.serve))
	t.Cleanup(server.Close)
	dir, err := accountDir()
	if err != nil {
		t.Fatal(err)
	}
	if err = os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	session := accountSession{Server: server.URL, AccessToken: "atcli_" + strings.Repeat("s", 43), Access: fake.access}
	if err = saveAccountSession(filepath.Join(dir, "session.json"), session); err != nil {
		t.Fatal(err)
	}
	return fake, server
}

func (f *fakeVaultServer) refuse(w http.ResponseWriter, status int, code string) {
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]any{"error": map[string]any{"code": code, "message": code}})
}

func (f *fakeVaultServer) serve(w http.ResponseWriter, request *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	devices := map[string]any{"devices": []any{map[string]any{"device_id": testDevice,
		"signing_public_key": base64.RawURLEncoding.EncodeToString(f.public)}}}
	path := request.URL.Path
	switch {
	case path == "/api/v1/instance":
		json.NewEncoder(w).Encode(map[string]any{"generation": "gen-1", "server_space_id": testSpace})
	case path == "/api/v1/vaults":
		json.NewEncoder(w).Encode(map[string]any{"vaults": []any{map[string]any{"vault_id": testVault, "role": "owner",
			"status": "active", "can_write": !f.readOnly, "active_key_epoch": 1, "membership_version": 1}}})
	case path == "/api/v1/devices", path == "/api/v1/vaults/"+testVault+"/devices":
		json.NewEncoder(w).Encode(devices)
	case path == "/api/v1/vaults/"+testVault+"/snapshots":
		json.NewEncoder(w).Encode(map[string]any{"snapshot_id": "snap"})
	case path == "/api/v1/snapshots/snap":
		manifest := []any{}
		for _, envelope := range f.heads {
			header := envelope["header"].(map[string]any)
			manifest = append(manifest, map[string]any{"envelope": envelope, "deleted": header["operation"] == "delete"})
		}
		json.NewEncoder(w).Encode(map[string]any{"manifest": manifest, "has_more": false})
	case strings.HasPrefix(path, "/api/v1/vaults/"+testVault+"/revisions/"):
		envelope := f.revisions[strings.TrimPrefix(path, "/api/v1/vaults/"+testVault+"/revisions/")]
		if envelope == nil {
			f.refuse(w, 404, "NOT_FOUND")
			return
		}
		json.NewEncoder(w).Encode(map[string]any{"record_id": envelope["header"].(map[string]any)["record_id"], "envelope": envelope})
	case path == "/api/v1/vaults/"+testVault+"/sync/push":
		f.push(w, request)
	default:
		f.refuse(w, 404, "NOT_FOUND")
	}
}

func (f *fakeVaultServer) push(w http.ResponseWriter, request *http.Request) {
	var body struct {
		Generation string           `json:"server_generation"`
		Device     string           `json:"device_id"`
		Operations []map[string]any `json:"operations"`
	}
	if err := json.NewDecoder(request.Body).Decode(&body); err != nil || len(body.Operations) != 1 ||
		body.Generation != "gen-1" || body.Device != testDevice {
		f.refuse(w, 400, "INVALID_BATCH")
		return
	}
	if f.readOnly {
		f.refuse(w, 403, "FORBIDDEN")
		return
	}
	envelope := body.Operations[0]
	header, _ := envelope["header"].(map[string]any)
	// The same checks a client applies to a pulled record: signature, key
	// derivation, authenticated header and record identity.
	if _, err := decryptCloudPlaintext(f.access, f.key, envelope, base64.RawURLEncoding.EncodeToString(f.public)); err != nil {
		f.t.Errorf("pushed envelope does not verify: %v", err)
		f.refuse(w, 400, "INVALID_ENVELOPE")
		return
	}
	record, revision := stringField(header, "record_id"), stringField(header, "revision_id")
	sequence := stringField(header, "device_seq")
	if f.sequences[sequence] || !canonicalUUID(record) || !canonicalUUID(revision) || f.revisions[revision] != nil {
		f.refuse(w, 409, "INVALID_ENVELOPE")
		return
	}
	head := f.heads[record]
	base, _ := header["base_revision_id"].(string)
	headRevision, headDeleted := "", false
	if head != nil {
		headHeader := head["header"].(map[string]any)
		headRevision, headDeleted = stringField(headHeader, "revision_id"), headHeader["operation"] == "delete"
	}
	valid := false
	switch stringField(header, "operation") {
	case "create":
		valid = head == nil && base == ""
	case "update", "delete":
		valid = head != nil && !headDeleted && base == headRevision
	case "restore":
		valid = head != nil && headDeleted && base == headRevision
	}
	if !valid {
		f.refuse(w, 409, "REVISION_CONFLICT")
		return
	}
	f.sequences[sequence] = true
	f.heads[record], f.revisions[revision] = envelope, envelope
	f.pushes++
	json.NewEncoder(w).Encode(map[string]any{"results": []any{map[string]any{"revision_id": revision}}})
}

// plain returns the decrypted head of a record as the server holds it.
func (f *fakeVaultServer) plain(recordID string) map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	envelope := f.heads[recordID]
	if envelope == nil {
		return nil
	}
	record, err := decryptCloudRecord(f.access, f.key, envelope, base64.RawURLEncoding.EncodeToString(f.public))
	if err != nil {
		f.t.Fatal(err)
	}
	return record
}

func vaultCall(t *testing.T, run func(context.Context, *vaultState) (map[string]any, error)) (map[string]any, error) {
	t.Helper()
	state, err := loadVaultState(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return run(context.Background(), state)
}

func mustVault(t *testing.T, run func(context.Context, *vaultState) (map[string]any, error)) map[string]any {
	t.Helper()
	result, err := vaultCall(t, run)
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func TestVaultHostLifecycle(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	group := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createGroup(ctx, fields{"name": "Edge"})
	})
	created := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "edge-01", "address": "192.0.2.10", "username": "root",
			"port": float64(22122), "password": "first", "group_id": "Edge", "tags": []any{" prod ", "Prod", "api"}})
	})
	recordID := created["record_id"].(string)
	if text, _ := json.Marshal(created); strings.Contains(string(text), "first") {
		t.Fatalf("a result leaks the password: %s", text)
	}
	saved := fake.plain(recordID)
	login, _ := saved["login"].(map[string]any)
	if saved["type"] != "host" || saved["port"] != float64(22122) || login["password"] != "first" ||
		saved["auth_kind"] != "password" || saved["group_id"] != group["record_id"] ||
		len(saved["tags"].([]any)) != 2 || saved["is_favorite"] != false || saved["jump_host_id"] != nil {
		t.Fatalf("created host: %v", saved)
	}
	if _, hasMarker := saved[ownAuthorField]; hasMarker {
		t.Fatal("the in-memory author marker was written to the Vault")
	}

	// A field the tool does not know survives an update, and only what was
	// given changes.
	updated := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		s.live[testVault+"/"+recordID].data["future_field"] = map[string]any{"kept": json.Number("1")}
		return s.updateHost(ctx, fields{"host": "edge-01", "password": "second", "is_favorite": true,
			"connection_source": "local", "port_forwards": []any{map[string]any{"name": "db", "type": "local",
				"bind_port": float64(15432), "destination_address": "127.0.0.1", "destination_port": float64(5432)}}})
	})
	saved = fake.plain(recordID)
	manifest, _ := saved["_manifest"].(map[string]any)
	if saved["login"].(map[string]any)["password"] != "second" || saved["address"] != "192.0.2.10" ||
		saved["is_favorite"] != true || saved["future_field"] == nil || manifest["connection_source"] != "local" ||
		manifest["ssh_connection_mode"] != "device" || len(saved["port_forward_profiles"].([]any)) != 1 {
		t.Fatalf("updated host: %v", saved)
	}
	if updated["auth"].(map[string]any)["has_password"] != true {
		t.Fatalf("updated view: %v", updated)
	}

	// The same listing an agent reads.
	state, err := loadVaultState(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if hosts := state.of(kindHost, ""); len(hosts) != 1 || hosts[0].revision != updated["revision_id"] {
		t.Fatalf("listing after update: %v", hosts)
	}

	// The group still holds the host.
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteGroup(ctx, fields{"group": "Edge"})
	}); err == nil || !strings.Contains(err.Error(), "still holds 1 host") {
		t.Fatalf("deleting a group in use: %v", err)
	}

	// A jump host that leads back to the host is refused.
	bastion := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "bastion", "address": "bastion.example", "username": "ops", "jump_host_id": "edge-01"})
	})
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "edge-01", "jump_host_id": "bastion"})
	}); err == nil || !strings.Contains(err.Error(), "loop") {
		t.Fatalf("jump host loop: %v", err)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteHost(ctx, fields{"host": "edge-01"})
	}); err == nil || !strings.Contains(err.Error(), "jump host") {
		t.Fatalf("deleting a jump host in use: %v", err)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteHost(ctx, fields{"host": bastion["id"]})
	})

	// Delete, find it in the recycle bin, restore it unchanged.
	dir, _ := accountDir()
	cache := filepath.Join(dir, "ssh", recordID)
	os.MkdirAll(cache, 0o700)
	os.WriteFile(filepath.Join(cache, "identity"), []byte("key"), 0o600)
	deleted := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteHost(ctx, fields{"host": recordID})
	})
	if tombstone := fake.plain(recordID); deleted["deleted"] != true || tombstone["deleted"] != true ||
		tombstone["type"] != "host" || len(tombstone) != 3 {
		t.Fatalf("tombstone: %v", tombstone)
	}
	if _, err := os.Stat(cache); !os.IsNotExist(err) {
		t.Fatal("the deleted host's local key copies were kept")
	}
	state, _ = loadVaultState(context.Background())
	if len(state.of(kindHost, "")) != 0 {
		t.Fatal("the deleted host is still listed")
	}
	bin := state.recycleBin(context.Background(), "", 10)
	var listed map[string]any
	for _, row := range bin {
		if row["record_id"] == recordID {
			listed = row
		}
	}
	if listed == nil || listed["name"] != "edge-01" || listed["type"] != "host" {
		t.Fatalf("recycle bin: %v", bin)
	}
	restored := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.restore(ctx, fields{"record": listed["id"]})
	})
	saved = fake.plain(recordID)
	if restored["name"] != "edge-01" || saved["login"].(map[string]any)["password"] != "second" || saved["future_field"] == nil {
		t.Fatalf("restored host: %v", saved)
	}
}

func TestVaultWriteRefusals(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	host := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "db", "address": "db.example", "username": "root"})
	})
	for name, in := range map[string]fields{
		"missing user":       {"name": "x", "address": "x.example"},
		"bad port":           {"name": "x", "address": "x.example", "username": "u", "port": float64(70000)},
		"address with space": {"name": "x", "address": "x example", "username": "u"},
		"two logins":         {"name": "x", "address": "x.example", "username": "u", "password": "p", "clear_login": true},
		"telnet password":    {"name": "x", "address": "x.example", "protocol": "telnet", "password": "p"},
		"telnet jump":        {"name": "x", "address": "x.example", "protocol": "telnet", "jump_host_id": "db"},
		"unknown group":      {"name": "x", "address": "x.example", "username": "u", "group_id": "nope"},
		"rdp private key": {"name": "x", "address": "x.example", "protocol": "rdp",
			"private_key": "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n"},
		"vnc forwards": {"name": "x", "address": "x.example", "protocol": "vnc", "port_forwards": []any{
			map[string]any{"name": "f", "type": "dynamic", "bind_port": float64(1080)}}},
		"open forward": {"name": "x", "address": "x.example", "username": "u", "port_forwards": []any{
			map[string]any{"name": "f", "type": "dynamic", "bind_address": "0.0.0.0", "bind_port": float64(1080)}}},
		"not a key": {"name": "x", "address": "x.example", "username": "u", "private_key": "hello"},
	} {
		if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
			return s.createHost(ctx, in)
		}); err == nil {
			t.Errorf("%s was accepted", name)
		}
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "db", "protocol": "rdp"})
	}); err == nil {
		t.Error("a protocol change was accepted")
	}
	before := fake.pushes
	if before != 1 {
		t.Fatalf("refused calls reached the server: %d pushes", before)
	}

	// Another device changed the host after this call read it.
	state, err := loadVaultState(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "db", "name": "db-renamed"})
	})
	if _, err = state.updateHost(context.Background(), fields{"host": host["id"], "name": "stale"}); err == nil ||
		!strings.Contains(err.Error(), "another device") {
		t.Fatalf("stale write: %v", err)
	}
	if fake.plain(host["record_id"].(string))["name"] != "db-renamed" {
		t.Fatal("a stale write replaced the newer record")
	}

	// A read-only member is told so before anything is sent.
	fake.mu.Lock()
	fake.readOnly = true
	fake.mu.Unlock()
	if _, err = vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteHost(ctx, fields{"host": "db-renamed"})
	}); err == nil || !strings.Contains(err.Error(), "only read") {
		t.Fatalf("read-only Vault: %v", err)
	}
}

func TestVaultCredentialsSnippetsAndHostKeys(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	credential := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createCredential(ctx, fields{"name": "ops", "username": "ops", "password": "pw"})
	})
	host := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "web", "address": "Web.Example.com", "username": "ignored", "credential_id": "ops"})
	})
	saved := fake.plain(host["record_id"].(string))
	if saved["credential_id"] != credential["record_id"] || saved["login"] != nil || saved["auth_kind"] != "password" {
		t.Fatalf("host with a credential: %v", saved)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteCredential(ctx, fields{"credential": "ops"})
	}); err == nil || !strings.Contains(err.Error(), "host web") {
		t.Fatalf("deleting a credential in use: %v", err)
	}
	const pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n"
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateCredential(ctx, fields{"credential": "ops", "private_key": pem})
	}); err == nil || !strings.Contains(err.Error(), "cannot switch") {
		t.Fatalf("changing the kind of a credential in use: %v", err)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateCredential(ctx, fields{"credential": "ops", "password": "pw2"})
	})
	if stored := fake.plain(credential["record_id"].(string)); stored["secret"] != "pw2" || stored["kind"] != "password" {
		t.Fatalf("updated credential: %v", stored)
	}

	snippet := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createSnippet(ctx, fields{"title": "uptime", "body": "uptime\n"})
	})
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateSnippet(ctx, fields{"snippet": "uptime", "body": "uptime -p\n", "tags": []any{"diag"}})
	})
	if stored := fake.plain(snippet["record_id"].(string)); stored["body"] != "uptime -p\n" || stored["shell_kind"] != "bash" {
		t.Fatalf("snippet: %v", stored)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteSnippet(ctx, fields{"snippet": "uptime"})
	})

	// Only a key the host offers can be trusted, under the canonical host.
	offered := testHostKey(t)
	original := offeredHostKeys
	offeredHostKeys = func(context.Context, *vaultRecord, string) []ssh.PublicKey { return []ssh.PublicKey{offered} }
	t.Cleanup(func() { offeredHostKeys = original })
	other := ssh.FingerprintSHA256(testHostKey(t))
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.trustKnownHost(ctx, fields{"host": "web", "fingerprint": other})
	}); err == nil || !strings.Contains(err.Error(), "does not offer") {
		t.Fatalf("trusting a key the host does not offer: %v", err)
	}
	trusted := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.trustKnownHost(ctx, fields{"host": "web", "fingerprint": ssh.FingerprintSHA256(offered)})
	})
	known := fake.plain(trusted["record_id"].(string))
	if known["host"] != "web.example.com" || known["port"] != float64(22) || known["algorithm"] != offered.Type() ||
		known["state"] != "trusted" || known["approved_by_device_id"] != testDevice || known["revoked_at"] != nil ||
		len(known) != 12 || !strings.HasSuffix(known["approved_at"].(string), "Z") || len(known["approved_at"].(string)) != 24 {
		t.Fatalf("knownHost record: %v", known)
	}
	again := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.trustKnownHost(ctx, fields{"host": "web", "fingerprint": ssh.FingerprintSHA256(offered)})
	})
	if again["already_trusted"] != true || again["record_id"] != trusted["record_id"] {
		t.Fatalf("trusting twice: %v", again)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.revokeKnownHost(ctx, fields{"known_host": trusted["id"]})
	})
	if known = fake.plain(trusted["record_id"].(string)); known["state"] != "revoked" || known["revoked_by_device_id"] != testDevice {
		t.Fatalf("revoked record: %v", known)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.trustKnownHost(ctx, fields{"host": "web", "fingerprint": ssh.FingerprintSHA256(offered)})
	}); err == nil || !strings.Contains(err.Error(), "revoked") {
		t.Fatalf("re-trusting a revoked key: %v", err)
	}
}

// The tools as an agent calls them, through the HTTP MCP endpoint.
func TestVaultToolsOverMCP(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	pool := newSessionPool()
	defer pool.close()
	config := daemonConfig{Token: "fixture-token"}
	server := httptest.NewServer(httpHandler(config, pool))
	defer server.Close()
	ctx := t.Context()
	connect := func(endpoint string) *mcp.ClientSession {
		client := mcp.NewClient(&mcp.Implementation{Name: "agent-test", Version: "1"}, nil)
		session, err := client.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: endpoint + "/mcp",
			HTTPClient: &http.Client{Transport: bearerTransport{config.Token, http.DefaultTransport}}}, nil)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { session.Close() })
		return session
	}
	session := connect(server.URL)
	call := func(name string, arguments map[string]any) (map[string]any, bool) {
		t.Helper()
		result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: arguments})
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		data, _ := json.Marshal(result.StructuredContent)
		var decoded map[string]any
		json.Unmarshal(data, &decoded)
		if result.IsError && len(result.Content) > 0 {
			decoded = map[string]any{"error": result.Content[0].(*mcp.TextContent).Text}
		}
		return decoded, result.IsError
	}
	created, failed := call("host_create", map[string]any{"name": "old-ip", "address": "198.51.100.7", "username": "root",
		"password": "hunter2", "group_id": nil, "tags": []string{"stale"}})
	if failed || created["name"] != "old-ip" || strings.Contains(strings.ToLower(toJSON(created)), "hunter2") {
		t.Fatalf("host_create: %v", created)
	}
	listed, failed := call("vault_records", map[string]any{"type": "host", "query": "198.51.100"})
	if failed || listed["total"] != float64(1) || strings.Contains(toJSON(listed), "hunter2") {
		t.Fatalf("vault_records: %v", listed)
	}
	if hosts, _ := call("hosts_list", nil); !strings.Contains(toJSON(hosts), "old-ip") {
		t.Fatalf("hosts_list does not show the new host: %v", hosts)
	}
	if _, failed = call("host_update", map[string]any{"host": "old-ip", "port": 70000}); !failed {
		t.Fatal("host_update accepted a port outside the schema")
	}
	if refused, failed := call("host_delete", map[string]any{"host": "missing"}); !failed || !strings.Contains(toJSON(refused), "no host matches") {
		t.Fatalf("host_delete of an unknown host: %v", refused)
	}
	deleted, failed := call("host_delete", map[string]any{"host": created["id"]})
	if failed || deleted["deleted"] != true {
		t.Fatalf("host_delete: %v", deleted)
	}
	if fake.plain(created["record_id"].(string))["deleted"] != true {
		t.Fatal("the server holds no tombstone")
	}
	vaults, failed := call("vault_list", nil)
	if failed || !strings.Contains(toJSON(vaults), `"recycle_bin":1`) {
		t.Fatalf("vault_list: %v", vaults)
	}
	bin, _ := call("recycle_bin_list", nil)
	if !strings.Contains(toJSON(bin), "old-ip") {
		t.Fatalf("recycle_bin_list: %v", bin)
	}
	tools, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range tools.Tools {
		if tool.Name == "host_delete" && (tool.Annotations == nil || tool.Annotations.ReadOnlyHint ||
			tool.Annotations.DestructiveHint == nil || !*tool.Annotations.DestructiveHint) {
			t.Fatal("host_delete is not announced as destructive")
		}
	}

	// A server bound to YAML profiles never offers the account's Vault.
	profiles := httptest.NewServer(httpHandler(daemonConfig{Token: config.Token, Hosts: map[string]sshProfile{"lab": {Host: "lab.invalid"}}}, pool))
	defer profiles.Close()
	bound, err := connect(profiles.URL).ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range bound.Tools {
		if tool.Name == "host_delete" || tool.Name == "vault_records" {
			t.Fatalf("%s is offered by a profile-bound server", tool.Name)
		}
	}
}

func toJSON(value any) string {
	data, _ := json.Marshal(value)
	return string(data)
}
