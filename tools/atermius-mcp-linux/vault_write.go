package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/hkdf"
)

// recordSeal holds the fresh identifiers and random values of one record
// revision. Tests pin them to reproduce the protocol fixture.
type recordSeal struct {
	revisionID, opID string
	salt, nonce      []byte
}

func newRecordSeal() (recordSeal, error) {
	seal := recordSeal{revisionID: newUUID(), opID: newUUID(), salt: make([]byte, 32), nonce: make([]byte, 24)}
	if _, err := rand.Read(seal.salt); err != nil {
		return seal, err
	}
	_, err := rand.Read(seal.nonce)
	return seal, err
}

// newUUID returns a random lowercase UUIDv4.
func newUUID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// recordWrite is one operation on one record, before it is sealed.
type recordWrite struct {
	serverSpaceID, vaultID, recordID string
	// base is the revision this operation replaces; empty for a create.
	base                 string
	deviceID, deviceSeq  string
	keyEpoch, membership string
	// operation is create, update, delete or restore.
	operation string
	plaintext map[string]any
}

// plaintextObjectRefs returns _manifest.object_refs of a record, which the
// signed header must repeat, and the record schema its attachments need.
func plaintextObjectRefs(plaintext map[string]any) ([]string, int, error) {
	manifest, _ := plaintext["_manifest"].(map[string]any)
	schema := 1
	if attachments, ok := manifest["attachments"].([]any); ok {
		for _, attachment := range attachments {
			if entry, ok := attachment.(map[string]any); ok && entry["format"] == "atermius-host-attachment-v2" {
				schema = 2
			}
		}
	}
	raw, present := manifest["object_refs"]
	if !present {
		return nil, schema, nil
	}
	list, ok := raw.([]any)
	if !ok || len(list) > 1024 {
		return nil, 0, errors.New("the record's attachment references are invalid")
	}
	refs := make([]string, 0, len(list))
	for _, item := range list {
		ref, ok := item.(string)
		if !ok || !canonicalUUID(ref) || (len(refs) > 0 && refs[len(refs)-1] >= ref) {
			return nil, 0, errors.New("the record's attachment references are invalid")
		}
		refs = append(refs, ref)
	}
	return refs, schema, nil
}

func canonicalUUID(value string) bool {
	if len(value) != 36 {
		return false
	}
	for i, c := range []byte(value) {
		switch i {
		case 8, 13, 18, 23:
			if c != '-' {
				return false
			}
		default:
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				return false
			}
		}
	}
	return true
}

// sealCloudRecord encrypts and signs one record revision as the envelope
// POST /sync/push takes (protocol/API-CONTRACT.md, "Encrypted records").
func sealCloudRecord(write recordWrite, vaultKey []byte, signing ed25519.PrivateKey, seal recordSeal) (map[string]any, error) {
	if write.plaintext["id"] != write.recordID {
		return nil, errors.New("record plaintext id does not match its header")
	}
	if len(vaultKey) != 32 || len(signing) != ed25519.PrivateKeySize || len(seal.salt) != 32 || len(seal.nonce) != 24 {
		return nil, errors.New("record key material is invalid")
	}
	refs, schema, err := plaintextObjectRefs(write.plaintext)
	if err != nil {
		return nil, err
	}
	var base any
	if write.base != "" {
		base = write.base
	}
	header := map[string]any{
		"wire_version": 1, "server_space_id": write.serverSpaceID, "vault_id": write.vaultID,
		"record_id": write.recordID, "revision_id": seal.revisionID, "base_revision_id": base,
		"op_id": seal.opID, "device_id": write.deviceID, "device_seq": write.deviceSeq,
		"key_epoch": write.keyEpoch, "membership_version": write.membership,
		"record_schema": schema, "operation": write.operation, "crypto_suite": "atermius-vault-v1",
		"kdf_salt": base64.RawURLEncoding.EncodeToString(seal.salt),
	}
	if len(refs) > 0 {
		header["object_refs"] = refs
	}
	info, err := canonicalCloud([]any{"atermius", "record", 1, write.vaultID, write.recordID, seal.revisionID})
	if err != nil {
		return nil, err
	}
	key := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, vaultKey, seal.salt, info), key); err != nil {
		return nil, err
	}
	defer clear(key)
	aead, err := chacha20poly1305.NewX(key)
	if err != nil {
		return nil, err
	}
	cleartext, err := canonicalCloud(write.plaintext)
	if err != nil {
		return nil, err
	}
	defer clear(cleartext)
	additional, err := canonicalCloud(header)
	if err != nil {
		return nil, err
	}
	envelope := map[string]any{
		"header":     header,
		"nonce":      base64.RawURLEncoding.EncodeToString(seal.nonce),
		"ciphertext": base64.RawURLEncoding.EncodeToString(aead.Seal(nil, seal.nonce, cleartext, additional)),
	}
	signed, err := canonicalCloud(envelope)
	if err != nil {
		return nil, err
	}
	envelope["signature"] = base64.RawURLEncoding.EncodeToString(ed25519.Sign(signing, signed))
	return envelope, nil
}

// nextDeviceSeq returns a sequence number this device has never used. The
// server only requires that a device never reuses one within a Vault, so the
// counter starts from the clock and survives the loss of its file.
func nextDeviceSeq(dir string) (string, error) {
	file, err := os.OpenFile(filepath.Join(dir, "device-seq"), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return "", err
	}
	defer file.Close()
	if err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX); err != nil {
		return "", err
	}
	defer syscall.Flock(int(file.Fd()), syscall.LOCK_UN)
	data, err := io.ReadAll(io.LimitReader(file, 64))
	if err != nil {
		return "", err
	}
	next := uint64(time.Now().UnixMicro())
	if last, err := strconv.ParseUint(strings.TrimSpace(string(data)), 10, 63); err == nil && last >= next {
		next = last + 1
	}
	text := strconv.FormatUint(next, 10)
	if err = file.Truncate(0); err != nil {
		return "", err
	}
	if _, err = file.WriteAt([]byte(text+"\n"), 0); err != nil {
		return "", err
	}
	return text, file.Sync()
}

func accountDir() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, name, "account"), nil
}

// vaultInfo is what the server says about one Vault this account is in.
type vaultInfo struct {
	ID         string
	Name       string
	Role       string
	Status     string
	CanWrite   bool
	Epoch      string
	Membership string
	// OrgID and OrgName name the organization the Vault is attached to.
	OrgID, OrgName string
	// AdminVisible says instance administrators can read saved logins.
	AdminVisible bool
	// hasKey says this terminal holds the key of the active epoch.
	hasKey bool
}

// decryptVaultName opens a Vault's display name envelope.
func decryptVaultName(vaultID string, vaultKey []byte, envelope map[string]any) (string, error) {
	if fmt.Sprint(envelope["version"]) != "1" {
		return "", errors.New("unsupported vault name envelope")
	}
	info, err := canonicalCloud([]any{"atermius", "vault-name", 1, vaultID})
	if err != nil {
		return "", err
	}
	key := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, vaultKey, make([]byte, 32), info), key); err != nil {
		return "", err
	}
	defer clear(key)
	aead, err := chacha20poly1305.NewX(key)
	if err != nil {
		return "", err
	}
	nonce, err := decodeCloud(stringField(envelope, "nonce"))
	if err != nil || len(nonce) != aead.NonceSize() {
		return "", errors.New("invalid vault name nonce")
	}
	ciphertext, err := decodeCloud(stringField(envelope, "ciphertext"))
	if err != nil {
		return "", err
	}
	additional, err := canonicalCloud(map[string]any{"vault_id": vaultID, "version": 1, "purpose": "display_name"})
	if err != nil {
		return "", err
	}
	clearName, err := aead.Open(nil, nonce, ciphertext, additional)
	if err != nil {
		return "", err
	}
	return string(clearName), nil
}

// readVaultInfos lists the account's Vaults and the server generation a push
// must name.
func readVaultInfos(ctx context.Context, session accountSession) (map[string]vaultInfo, string, error) {
	if session.Access == nil {
		return nil, "", errors.New("sign in again with the updated CLI to receive approved workspace access")
	}
	var instance struct {
		Generation string `json:"generation"`
		Space      string `json:"server_space_id"`
	}
	if err := cloudJSON(ctx, session, "GET", "/api/v1/instance", nil, &instance); err != nil {
		return nil, "", err
	}
	if instance.Space != session.Access.ServerSpaceID {
		return nil, "", errors.New("the Atermius server is not the one this terminal signed in to; sign in again")
	}
	var listed struct {
		Vaults []map[string]any `json:"vaults"`
	}
	if err := cloudJSON(ctx, session, "GET", "/api/v1/vaults", nil, &listed); err != nil {
		return nil, "", err
	}
	vaults := map[string]vaultInfo{}
	for _, row := range listed.Vaults {
		info := vaultInfo{
			ID: stringField(row, "vault_id"), Role: stringField(row, "role"), Status: stringField(row, "status"),
			Epoch: fmt.Sprint(row["active_key_epoch"]), Membership: fmt.Sprint(row["membership_version"]),
		}
		info.CanWrite, _ = row["can_write"].(bool)
		info.AdminVisible, _ = row["admin_visible"].(bool)
		if organization, ok := row["organization"].(map[string]any); ok {
			info.OrgID, info.OrgName = stringField(organization, "org_id"), stringField(organization, "name")
		}
		if key := session.Access.vaultKey(info.ID, info.Epoch, info.Membership); len(key) == 32 {
			info.hasKey = true
			if envelope, ok := row["name_envelope"].(map[string]any); ok {
				info.Name, _ = decryptVaultName(info.ID, key, envelope)
			}
			clear(key)
		}
		vaults[info.ID] = info
	}
	return vaults, instance.Generation, nil
}

// pushCloudRecord seals one operation with this terminal's device identity
// and commits it. It returns the new revision ID.
func pushCloudRecord(ctx context.Context, session accountSession, vault vaultInfo, generation string,
	recordID, base, operation string, plaintext map[string]any) (string, error) {
	access := session.Access
	if access == nil {
		return "", errors.New("sign in again with the updated CLI to receive approved workspace access")
	}
	if !vault.CanWrite {
		if vault.Status != "" && vault.Status != "active" {
			return "", errors.New("this Vault is being deleted and can no longer be changed")
		}
		return "", fmt.Errorf("this account can only read Vault %s (role %s)", vault.ID, vault.Role)
	}
	key := access.vaultKey(vault.ID, vault.Epoch, vault.Membership)
	if len(key) != 32 {
		return "", errors.New("the Vault key was rotated since this terminal signed in; run `account login` again")
	}
	defer clear(key)
	signing, err := decodeCloud(access.Device["signing_secret"])
	if err != nil || len(signing) != ed25519.PrivateKeySize {
		return "", errors.New("this terminal has no device signing key; run `account login` again")
	}
	defer clear(signing)
	dir, err := accountDir()
	if err != nil {
		return "", err
	}
	sequence, err := nextDeviceSeq(dir)
	if err != nil {
		return "", fmt.Errorf("could not reserve a device sequence number: %w", err)
	}
	seal, err := newRecordSeal()
	if err != nil {
		return "", err
	}
	// The in-memory author marker is never part of a record.
	clean := map[string]any{}
	for field, value := range plaintext {
		if field != ownAuthorField {
			clean[field] = value
		}
	}
	envelope, err := sealCloudRecord(recordWrite{
		serverSpaceID: access.ServerSpaceID, vaultID: vault.ID, recordID: recordID, base: base,
		deviceID: access.Device["device_id"], deviceSeq: sequence,
		keyEpoch: vault.Epoch, membership: vault.Membership, operation: operation, plaintext: clean,
	}, key, ed25519.PrivateKey(signing), seal)
	if err != nil {
		return "", err
	}
	request := map[string]any{
		"protocol_version": 1, "server_generation": generation, "vault_id": vault.ID,
		"device_id": access.Device["device_id"], "batch_id": newUUID(), "operations": []any{envelope},
	}
	var reply struct {
		Results []struct {
			Revision string `json:"revision_id"`
		} `json:"results"`
	}
	err = cloudJSON(ctx, session, "POST", "/api/v1/vaults/"+url.PathEscape(vault.ID)+"/sync/push", request, &reply)
	var refused *cloudError
	if errors.As(err, &refused) {
		switch refused.Code {
		case "REVISION_CONFLICT":
			return "", errors.New("the record was changed on another device in the meantime; read it again and retry")
		case "KEY_EPOCH_OUTDATED", "MEMBERSHIP_VERSION_CONFLICT":
			return "", errors.New("the Vault's keys or members changed; run `account login` again, then retry")
		case "VAULT_CLIENT_CAPABILITY_REQUIRED":
			return "", errors.New("this record has attachments that another device of the Vault cannot read yet; edit it in an Atermius app")
		}
	}
	if err != nil {
		return "", err
	}
	if len(reply.Results) != 1 || reply.Results[0].Revision != seal.revisionID {
		return "", errors.New("the server did not confirm the change; read the record again before retrying")
	}
	return seal.revisionID, nil
}

// sortedKeys returns the keys of a map in ascending order.
func sortedKeys[V any](values map[string]V) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

// decodeRecordJSON decodes record plaintext keeping every number as written,
// so a rewrite does not change values this tool does not understand.
func decodeRecordJSON(plain []byte) (map[string]any, error) {
	decoder := json.NewDecoder(bytes.NewReader(plain))
	decoder.UseNumber()
	var record map[string]any
	if err := decoder.Decode(&record); err != nil {
		return nil, err
	}
	return record, nil
}
