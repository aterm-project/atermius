package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"os"
	"slices"
	"strings"
	"testing"

	"golang.org/x/crypto/nacl/box"
)

const (
	creationVaultID = "11111111-1111-4111-8111-111111111111"
	creationName    = "测试 Vault 🔑"
	creationVector  = "../../protocol/test-vectors/vault-creation-v1.json"
)

// All inputs are public test material. No local session or account files are read.
func creationDevice(t *testing.T, id string, fill byte) (accountDevice, *[32]byte, ed25519.PrivateKey) {
	t.Helper()
	public, secret, err := box.GenerateKey(bytes.NewReader(bytes.Repeat([]byte{fill}, 32)))
	if err != nil {
		t.Fatal(err)
	}
	signing := ed25519.NewKeyFromSeed(bytes.Repeat([]byte{fill + 1}, ed25519.SeedSize))
	encode := base64.RawURLEncoding.EncodeToString
	return accountDevice{
		ID: id, Status: "active", Name: "Fixture",
		Encryption: encode(public[:]), Signing: encode(signing.Public().(ed25519.PublicKey)),
	}, secret, signing
}

func creationState(t *testing.T) (*vaultState, accountDevice, accountDevice, *[32]byte, *[32]byte) {
	t.Helper()
	creator, firstKey, signing := creationDevice(t, "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", 1)
	second, secondKey, _ := creationDevice(t, "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", 3)
	state := &vaultState{session: accountSession{
		AccountID: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
		Access: &cloudAccess{Device: map[string]string{
			"device_id": creator.ID, "encryption_public": creator.Encryption,
			"signing_secret": base64.RawURLEncoding.EncodeToString(signing),
		}},
	}}
	return state, creator, second, firstKey, secondKey
}

func creationRequest(state *vaultState, vaultKey []byte, devices []accountDevice) (map[string]any, []accountDevice, error) {
	// Pin only the name nonce and two ephemeral keys for this synchronous call.
	// Do not run in parallel with other tests using crypto/rand.Reader.
	entropy := make([]byte, 24+32+32)
	for i := range entropy {
		entropy[i] = byte(i)
	}
	original := rand.Reader
	rand.Reader = bytes.NewReader(entropy)
	defer func() { rand.Reader = original }()
	return state.newVaultPayload(creationVaultID, creationName, vaultKey, devices)
}

// Regenerate from this directory with:
// UPDATE_VAULT_CREATION_VECTOR=1 go test -run '^TestNewVaultPayloadVector$' -count=1 .
func TestNewVaultPayloadVector(t *testing.T) {
	state, creator, second, firstKey, secondKey := creationState(t)
	vaultKey := bytes.Repeat([]byte{5}, 32)
	revoked := accountDevice{Status: "revoked"}
	request, recipients, err := creationRequest(state, vaultKey, []accountDevice{second, revoked, creator})
	if err != nil {
		t.Fatal(err)
	}
	if len(recipients) != 2 || !slices.Contains(recipients, creator) || !slices.Contains(recipients, second) {
		t.Fatalf("wrong recipients: %v", recipients)
	}
	encode := base64.RawURLEncoding.EncodeToString
	wire, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	for _, plaintext := range []string{creationName, encode(vaultKey), state.session.Access.Device["signing_secret"]} {
		if bytes.Contains(wire, []byte(plaintext)) {
			t.Fatal("creation request contains a plaintext name or key")
		}
	}
	vector := map[string]any{
		"vector_version": 1,
		"purpose":        "Linux MCP POST /api/v1/vaults. All keys are public synthetic test inputs. Never use them outside tests.",
		"account_id":     state.session.AccountID,
		"creator":        creator,
		"second_device":  second,
		"test_only": map[string]string{
			"name":                      creationName,
			"vault_key":                 encode(vaultKey),
			"creator_encryption_secret": encode(firstKey[:]),
			"second_encryption_secret":  encode(secondKey[:]),
		},
		"request": request,
	}
	got, err := json.MarshalIndent(vector, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	got = append(got, '\n')
	if os.Getenv("UPDATE_VAULT_CREATION_VECTOR") == "1" {
		if err := os.WriteFile(creationVector, got, 0644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(creationVector)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("Linux MCP creation payload differs from %s", creationVector)
	}
	// Check the actual second recipient can open the key and encrypted name.
	extra := request["device_key_envelopes"].([]any)
	if len(extra) != 1 {
		t.Fatalf("expected a single additional envelope, got %d", len(extra))
	}
	key := extra[0].(map[string]any)
	public, err := decodeCloud(second.Encryption)
	if err != nil {
		t.Fatal(err)
	}
	ciphertext, err := decodeCloud(key["envelope"].(map[string]any)["ciphertext"].(string))
	if err != nil {
		t.Fatal(err)
	}
	opened, ok := box.OpenAnonymous(nil, ciphertext, (*[32]byte)(public), secondKey)
	expected, err := canonicalCloud(map[string]any{
		"vault_id": creationVaultID, "recipient_device_id": second.ID,
		"key_epoch": 1, "membership_version": 1, "vault_key": encode(vaultKey),
	})
	if err != nil || !ok || !bytes.Equal(opened, expected) || key["recipient_device_id"] != second.ID {
		t.Fatal("second device did not receive the expected Vault key and context")
	}
	name, err := decryptVaultName(creationVaultID, vaultKey, request["name_envelope"].(map[string]any))
	if err != nil || name != creationName {
		t.Fatalf("unexpected Vault name %q: %v", name, err)
	}
}

func TestNewVaultPayloadSingleDevice(t *testing.T) {
	state, creator, other, _, _ := creationState(t)
	other.Status = "revoked"
	request, recipients, err := state.newVaultPayload(creationVaultID, creationName, make([]byte, 32), []accountDevice{creator, other})
	if err != nil {
		t.Fatal(err)
	}
	wire, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(wire, &fields); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(recipients, []accountDevice{creator}) || string(fields["device_key_envelopes"]) != "[]" {
		t.Fatal("single-device creation must explicitly send an empty array so the server checks for newly active devices")
	}
}

func TestNewVaultPayloadRejectsInvalidDevices(t *testing.T) {
	state, creator, second, _, _ := creationState(t)
	revoked := creator
	revoked.Status = "revoked"
	for name, devices := range map[string][]accountDevice{
		"missing creator":         {second},
		"revoked creator":         {revoked, second},
		"duplicate creator":       {creator, creator},
		"duplicate recipient":     {creator, second, second},
		"substituted creator key": {{ID: creator.ID, Encryption: second.Encryption}},
		"noncanonical ID":         {creator, {ID: strings.ToUpper(second.ID), Encryption: second.Encryption}},
		"invalid base64":          {creator, {ID: second.ID, Encryption: "!"}},
		"short key":               {creator, {ID: second.ID, Encryption: "AQ"}},
	} {
		t.Run(name, func(t *testing.T) {
			request, recipients, err := state.newVaultPayload(creationVaultID, creationName, make([]byte, 32), devices)
			if err == nil || request != nil || recipients != nil {
				t.Fatal("expected rejection without a partial payload")
			}
		})
	}
	t.Run("missing signing key", func(t *testing.T) {
		delete(state.session.Access.Device, "signing_secret")
		request, recipients, err := state.newVaultPayload(creationVaultID, creationName, make([]byte, 32), []accountDevice{creator})
		if err == nil || request != nil || recipients != nil {
			t.Fatal("expected rejection without a device signing key")
		}
	})
}

func TestTeamVaultRequiresDeviceEnvelopeCapability(t *testing.T) {
	const capability = "vault_create_device_envelopes"
	for _, old := range []map[string]bool{nil, {"vault_create": true}, {capability: false}} {
		if err := requireVaultDeviceEnvelopes(old); err == nil || !strings.Contains(err.Error(), "update the server") {
			t.Fatalf("old server must require an upgrade before creation, got %v", err)
		}
	}
	if err := requireVaultDeviceEnvelopes(map[string]bool{capability: true}); err != nil {
		t.Fatal(err)
	}
}
