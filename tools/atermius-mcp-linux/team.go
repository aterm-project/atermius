package main

import (
	"context"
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
	"strings"
	"syscall"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/ed25519"
	"golang.org/x/crypto/hkdf"
	"golang.org/x/crypto/nacl/box"
	"golang.org/x/text/unicode/norm"
)

// Organizations and team Vaults. A grant states who should be a member; the
// Vault key reaches another account only after its owner confirms that
// device in an app. Nothing here grants, confirms or delivers to another
// account: these tools read the organization, create an empty Vault for it
// and report what still waits for a person.

// vaultDeviceEnvelopes is the server capability that lets a new Vault be
// sealed to every device of its owner (POST /api/v1/vaults).
const vaultDeviceEnvelopes = "vault_create_device_envelopes"

const missingKeyStep = "This terminal has no key for this Vault (created or rotated after sign-in, or access is still pending). " +
	"Use `account logout` then `atermius-mcp-linux account login` and approve it on a device that can open the Vault."

// loadVaultList reads the account's Vaults without their records.
func loadVaultList(ctx context.Context) (*vaultState, error) {
	session, err := storedCloudAccount()
	if err != nil {
		return nil, errors.New("this terminal is not signed in to an Atermius account; run `atermius-mcp-linux account login`")
	}
	vaults, generation, err := readVaultInfos(ctx, session)
	if err != nil {
		return nil, err
	}
	return &vaultState{session: session, generation: generation, vaults: vaults, live: map[string]*vaultRecord{}}, nil
}

type orgSummary struct {
	ID      string `json:"org_id"`
	Name    string `json:"name"`
	Role    string `json:"role"`
	Members int    `json:"member_count"`
}

type orgDetail struct {
	ID      string `json:"org_id"`
	Name    string `json:"name"`
	Role    string `json:"role"`
	Members []struct {
		UserID   string `json:"user_id"`
		Username string `json:"username"`
		Role     string `json:"role"`
	} `json:"members"`
	Teams []struct {
		ID      string   `json:"team_id"`
		Name    string   `json:"name"`
		Members []string `json:"member_user_ids"`
	} `json:"teams"`
	Vaults []struct {
		ID    string `json:"vault_id"`
		Owner string `json:"owner_username"`
	} `json:"vaults"`
}

// teamError explains the refusals an agent can act on.
func teamError(err error) error {
	var refused *cloudError
	if !errors.As(err, &refused) {
		return err
	}
	switch refused.Code {
	case "ORGANIZATIONS_DISABLED", "ORGANIZATIONS_UNAVAILABLE":
		return errors.New("this Atermius server has organizations turned off")
	case "ORG_ROLE_REQUIRED":
		return errors.New("this needs the organization's owner or admin role")
	case "VAULT_ROLE_REQUIRED":
		return errors.New("this needs to be the Vault's owner (or one of its managers)")
	case "NOT_FOUND":
		return errors.New("not found, or this account is not a member of it")
	}
	return err
}

func (s *vaultState) orgs(ctx context.Context) (list []orgSummary, canCreate bool, err error) {
	var reply struct {
		CanCreate bool         `json:"can_create"`
		Orgs      []orgSummary `json:"organizations"`
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/orgs", nil, &reply); err != nil {
		return nil, false, teamError(err)
	}
	return reply.Orgs, reply.CanCreate, nil
}

func (s *vaultState) org(ctx context.Context, orgID string) (orgDetail, error) {
	var detail orgDetail
	if !canonicalUUID(orgID) {
		return detail, errors.New("org_id must be an organization ID from org_list")
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/orgs/"+orgID, nil, &detail); err != nil {
		return detail, teamError(err)
	}
	return detail, nil
}

func (s *vaultState) orgList(ctx context.Context) (map[string]any, error) {
	orgs, canCreate, err := s.orgs(ctx)
	if err != nil {
		return nil, err
	}
	if orgs == nil {
		orgs = []orgSummary{}
	}
	return map[string]any{"organizations": orgs, "can_create_organizations": canCreate}, nil
}

func (s *vaultState) orgGet(ctx context.Context, in fields) (map[string]any, error) {
	orgID, _, err := in.text("org_id")
	if err != nil {
		return nil, err
	}
	detail, err := s.org(ctx, orgID)
	if err != nil {
		return nil, err
	}
	names := map[string]string{}
	members := []map[string]any{}
	for _, member := range detail.Members {
		names[member.UserID] = member.Username
		members = append(members, map[string]any{"user_id": member.UserID, "username": member.Username, "role": member.Role})
	}
	teams := []map[string]any{}
	for _, team := range detail.Teams {
		list := []map[string]any{}
		for _, id := range team.Members {
			list = append(list, map[string]any{"user_id": id, "username": names[id]})
		}
		teams = append(teams, map[string]any{"team_id": team.ID, "name": team.Name, "members": list})
	}
	vaults := []map[string]any{}
	for _, vault := range detail.Vaults {
		info, listed := s.vaults[vault.ID]
		row := map[string]any{"vault_id": vault.ID, "owner_username": vault.Owner, "member": listed,
			"can_open_here": listed && info.hasKey}
		if listed {
			row["name"], row["role"] = info.Name, info.Role
		}
		if listed && !info.hasKey {
			row["next_step"] = missingKeyStep
		}
		vaults = append(vaults, row)
	}
	return map[string]any{"org_id": detail.ID, "name": detail.Name, "role": detail.Role,
		"members": members, "teams": teams, "team_vaults": vaults}, nil
}

// ---- creating a team Vault --------------------------------------------------

type accountDevice struct {
	ID         string `json:"device_id"`
	Name       string `json:"name"`
	Status     string `json:"status"`
	Signing    string `json:"signing_public_key"`
	Encryption string `json:"encryption_public_key"`
}

// pendingVault is a Vault this terminal started to create. It is written
// before the request, so a lost answer never loses the key of a Vault the
// server committed.
type pendingVault struct {
	Server  string `json:"server"`
	Account string `json:"account_id"`
	Org     string `json:"org_id"`
	Name    string `json:"name"`
	ID      string `json:"vault_id"`
	Key     string `json:"key"`
}

// withAccountLock runs fn while no other process of this terminal changes
// the account files.
func withAccountLock(fn func(dir string) error) error {
	dir, err := accountDir()
	if err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDONLY|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	for attempt := 0; ; attempt++ {
		if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err == nil {
			break
		}
		if attempt == 50 {
			return errors.New("another account command is running on this terminal; retry when it has finished")
		}
		time.Sleep(100 * time.Millisecond)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	return fn(dir)
}

func readPendingVaults(dir string) ([]pendingVault, error) {
	file, err := os.OpenFile(filepath.Join(dir, "pending-vaults.json"), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("pending-vaults.json must be a private regular file")
	}
	var list []pendingVault
	if err := json.NewDecoder(io.LimitReader(file, 1<<20)).Decode(&list); err != nil {
		return nil, errors.New("the file of Vaults being created (pending-vaults.json) is damaged")
	}
	return list, nil
}

// changePendingVaults rewrites the journal (mode 0600) under the lock.
func changePendingVaults(change func([]pendingVault) []pendingVault) error {
	return withAccountLock(func(dir string) error {
		list, err := readPendingVaults(dir)
		if err != nil {
			return err
		}
		list = change(list)
		path := filepath.Join(dir, "pending-vaults.json")
		if len(list) == 0 {
			if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
			return nil
		}
		file, err := os.CreateTemp(dir, ".pending-*")
		if err != nil {
			return err
		}
		defer os.Remove(file.Name())
		writeErr := json.NewEncoder(file).Encode(list)
		if err := errors.Join(writeErr, file.Sync(), file.Close()); err != nil {
			return err
		}
		return os.Rename(file.Name(), path)
	})
}

// saveVaultKey keeps the key of a Vault this terminal created with the ones
// approved at sign-in.
func saveVaultKey(token, vaultID string, key []byte) error {
	return withAccountLock(func(dir string) error {
		path := filepath.Join(dir, "session.json")
		session, err := loadAccountSession(path)
		if err != nil {
			return err
		}
		if session.AccessToken != token || session.Access == nil {
			return errors.New("the signed-in account changed while the Vault was being created")
		}
		for _, vault := range session.Access.Vaults {
			if vault.ID == vaultID {
				return nil
			}
		}
		session.Access.Vaults = append(session.Access.Vaults, accessVault{ID: vaultID, Keys: []accessKey{
			{Epoch: "1", Membership: "1", Key: base64.RawURLEncoding.EncodeToString(key)}}})
		return saveAccountSession(path, session)
	})
}

// sealDeviceEnvelope seals the first key of a Vault to one device, signed by
// this terminal, as vault_crypto.dart createDeviceKeyEnvelope does.
func sealDeviceEnvelope(vaultID, deviceID string, recipient *[32]byte, vaultKey []byte, signing ed25519.PrivateKey) (map[string]any, error) {
	clearBody, err := canonicalCloud(map[string]any{"vault_id": vaultID, "recipient_device_id": deviceID,
		"key_epoch": 1, "membership_version": 1, "vault_key": base64.RawURLEncoding.EncodeToString(vaultKey)})
	if err != nil {
		return nil, err
	}
	defer clear(clearBody)
	sealed, err := box.SealAnonymous(nil, clearBody, recipient, rand.Reader)
	if err != nil {
		return nil, err
	}
	envelope := map[string]any{"version": 1, "suite": "crypto_box_seal", "ciphertext": base64.RawURLEncoding.EncodeToString(sealed)}
	signed, err := canonicalCloud(map[string]any{"vault_id": vaultID, "recipient_device_id": deviceID,
		"key_epoch": 1, "membership_version": 1, "envelope": envelope})
	if err != nil {
		return nil, err
	}
	return map[string]any{"recipient_device_id": deviceID, "key_epoch": 1, "membership_version": 1, "envelope": envelope,
		"signature": base64.RawURLEncoding.EncodeToString(ed25519.Sign(signing, signed))}, nil
}

func vaultNameKey(vaultID string, vaultKey []byte) ([]byte, error) {
	info, err := canonicalCloud([]any{"atermius", "vault-name", 1, vaultID})
	if err != nil {
		return nil, err
	}
	key := make([]byte, 32)
	_, err = io.ReadFull(hkdf.New(sha256.New, vaultKey, make([]byte, 32), info), key)
	return key, err
}

func encryptVaultName(vaultID string, vaultKey []byte, name string) (map[string]any, error) {
	key, err := vaultNameKey(vaultID, vaultKey)
	if err != nil {
		return nil, err
	}
	defer clear(key)
	aead, err := chacha20poly1305.NewX(key)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	additional, err := canonicalCloud(map[string]any{"vault_id": vaultID, "version": 1, "purpose": "display_name"})
	if err != nil {
		return nil, err
	}
	return map[string]any{"version": 1, "nonce": base64.RawURLEncoding.EncodeToString(nonce),
		"ciphertext": base64.RawURLEncoding.EncodeToString(aead.Seal(nil, nonce, []byte(name), additional))}, nil
}

// newVaultPayload builds POST /api/v1/vaults like vault_crypto.dart
// createInitialVault, with the same key also sealed to the account's other
// active devices.
func (s *vaultState) newVaultPayload(vaultID, name string, vaultKey []byte, devices []accountDevice) (map[string]any, []accountDevice, error) {
	access := s.session.Access
	signing, err := decodeCloud(access.Device["signing_secret"])
	if err != nil || len(signing) != ed25519.PrivateKeySize {
		return nil, nil, errors.New("this terminal has no device signing key; run `account login` again")
	}
	defer clear(signing)
	self := access.Device["device_id"]
	var others []accountDevice
	var selfKey *[32]byte
	var recipients []accountDevice
	keys := map[string]*[32]byte{}
	for _, device := range devices {
		if device.Status != "" && device.Status != "active" {
			continue
		}
		raw, err := decodeCloud(device.Encryption)
		if err != nil || len(raw) != 32 || !canonicalUUID(device.ID) || keys[device.ID] != nil {
			return nil, nil, fmt.Errorf("the server listed a device with an unusable encryption key (%s)", device.ID)
		}
		keys[device.ID] = (*[32]byte)(raw)
		recipients = append(recipients, device)
		if device.ID == self {
			selfKey = keys[device.ID]
			// The server must not substitute this terminal's own key.
			if local := access.Device["encryption_public"]; local != "" && local != device.Encryption {
				return nil, nil, errors.New("the server lists another encryption key for this terminal; nothing was created")
			}
		} else {
			others = append(others, device)
		}
	}
	if selfKey == nil {
		return nil, nil, errors.New("the server does not list this terminal as an active device; run `account login` again")
	}
	nameEnvelope, err := encryptVaultName(vaultID, vaultKey, name)
	if err != nil {
		return nil, nil, err
	}
	fingerprint := sha256.Sum256(selfKey[:])
	manifest := map[string]any{"key_epoch": 1, "display_name_envelope": nameEnvelope, "signer_device_id": self,
		"members": []any{map[string]any{"user_id": s.session.AccountID, "role": "owner", "state": "active",
			"encryption_key_fingerprint": base64.RawURLEncoding.EncodeToString(fingerprint[:])}}}
	signed, err := canonicalCloud(map[string]any{"vault_id": vaultID, "membership_version": 1, "previous_digest": nil, "manifest": manifest})
	if err != nil {
		return nil, nil, err
	}
	own, err := sealDeviceEnvelope(vaultID, self, selfKey, vaultKey, signing)
	if err != nil {
		return nil, nil, err
	}
	extra := []any{}
	sort.Slice(others, func(i, j int) bool { return others[i].ID < others[j].ID })
	for _, device := range others {
		envelope, err := sealDeviceEnvelope(vaultID, device.ID, keys[device.ID], vaultKey, signing)
		if err != nil {
			return nil, nil, err
		}
		extra = append(extra, envelope)
	}
	return map[string]any{"vault_id": vaultID, "name_envelope": nameEnvelope, "key_epoch": 1, "membership_version": 1,
		"key_envelope": own,
		"membership": map[string]any{"membership_version": 1, "previous_digest": nil, "manifest": manifest,
			"signature": base64.RawURLEncoding.EncodeToString(ed25519.Sign(signing, signed))},
		"device_key_envelopes": extra}, recipients, nil
}

// normalizeVaultName applies the server's name rules for organizations.
func normalizeVaultName(raw string) (string, error) {
	return oneLine("name", strings.TrimSpace(norm.NFKC.String(raw)), 80)
}

func (s *vaultState) accountDevices(ctx context.Context) ([]accountDevice, error) {
	var reply struct {
		Devices []accountDevice `json:"devices"`
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/devices", nil, &reply); err != nil {
		return nil, err
	}
	return reply.Devices, nil
}

func (s *vaultState) capabilities(ctx context.Context) (map[string]bool, error) {
	var instance struct {
		Capabilities []string `json:"capabilities"`
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/instance", nil, &instance); err != nil {
		return nil, err
	}
	set := map[string]bool{}
	for _, capability := range instance.Capabilities {
		set[capability] = true
	}
	return set, nil
}

func requireVaultDeviceEnvelopes(capabilities map[string]bool) error {
	if !capabilities[vaultDeviceEnvelopes] {
		return errors.New("this Atermius server cannot seal a new Vault to your other devices yet, so creating it here " +
			"would leave them unable to load their Vaults; update the server, or create the Vault in an Atermius app")
	}
	return nil
}

// createTeamVault creates an empty Vault owned by this account, sealed to
// all of its devices, and attaches it to an organization. It never attaches
// a Vault it did not create itself.
func (s *vaultState) createTeamVault(ctx context.Context, in fields) (map[string]any, error) {
	orgID, _, err := in.text("org_id")
	if err != nil {
		return nil, err
	}
	raw, _, err := in.text("name")
	if err != nil {
		return nil, err
	}
	name, err := normalizeVaultName(raw)
	if err != nil {
		return nil, err
	}
	if s.session.Access == nil || s.session.AccountID == "" {
		return nil, errors.New("sign in again with the updated CLI to receive approved workspace access")
	}
	capabilities, err := s.capabilities(ctx)
	if err != nil {
		return nil, err
	}
	if err := requireVaultDeviceEnvelopes(capabilities); err != nil {
		return nil, err
	}
	detail, err := s.org(ctx, orgID)
	if err != nil {
		return nil, err
	}
	if detail.Role != "owner" && detail.Role != "admin" {
		return nil, errors.New("attaching a Vault needs the organization's owner or admin role")
	}
	dir, err := accountDir()
	if err != nil {
		return nil, err
	}
	journal, err := readPendingVaults(dir)
	if err != nil {
		return nil, err
	}
	var pending *pendingVault
	for i := range journal {
		entry := &journal[i]
		if entry.Server == s.session.Server && entry.Account == s.session.AccountID && entry.Org == orgID &&
			strings.EqualFold(entry.Name, name) {
			pending = entry
		}
	}
	attached := map[string]bool{}
	for _, vault := range detail.Vaults {
		attached[vault.ID] = true
		if pending != nil && vault.ID == pending.ID {
			continue
		}
		if info := s.vaults[vault.ID]; info.hasKey && strings.EqualFold(info.Name, name) {
			return map[string]any{"created": false, "already_exists": true, "vault_id": vault.ID, "name": info.Name,
				"organization": map[string]any{"org_id": orgID, "name": detail.Name},
				"note":         "The organization already has a Vault of this name; nothing was created."}, nil
		}
	}
	if pending == nil {
		for _, id := range sortedKeys(s.vaults) {
			if info := s.vaults[id]; info.Role == "owner" && info.hasKey && !attached[id] && strings.EqualFold(info.Name, name) {
				return nil, fmt.Errorf("you already own a Vault named %q (%s) that is not attached to this organization; "+
					"this tool only attaches Vaults it creates, so attach it in an Atermius app or choose another name", info.Name, id)
			}
		}
		key := make([]byte, 32)
		if _, err := rand.Read(key); err != nil {
			return nil, err
		}
		pending = &pendingVault{Server: s.session.Server, Account: s.session.AccountID, Org: orgID, Name: name,
			ID: newUUID(), Key: base64.RawURLEncoding.EncodeToString(key)}
		clear(key)
		entry := *pending
		if err := changePendingVaults(func(list []pendingVault) []pendingVault { return append(list, entry) }); err != nil {
			return nil, err
		}
	}
	forget := func() error {
		id := pending.ID
		return changePendingVaults(func(list []pendingVault) []pendingVault {
			kept := list[:0]
			for _, entry := range list {
				if entry.ID != id {
					kept = append(kept, entry)
				}
			}
			return kept
		})
	}
	key, err := decodeCloud(pending.Key)
	if err != nil || len(key) != 32 {
		return nil, errors.New("the saved key of the Vault being created is damaged")
	}
	defer clear(key)
	resumed := true
	var recipients []accountDevice
	if _, listed := s.vaults[pending.ID]; !listed {
		resumed = false
		for attempt := 0; ; attempt++ {
			devices, err := s.accountDevices(ctx)
			if err != nil {
				return nil, err
			}
			payload, sealedTo, err := s.newVaultPayload(pending.ID, pending.Name, key, devices)
			if err != nil {
				return nil, err
			}
			recipients = sealedTo
			err = cloudJSON(ctx, s.session, "POST", "/api/v1/vaults", payload, nil)
			if err == nil {
				break
			}
			var refused *cloudError
			if !errors.As(err, &refused) || refused.Status >= 500 {
				return nil, fmt.Errorf("the server did not answer whether the Vault was created (%w); "+
					"call team_vault_create again with the same org_id and name to finish it", err)
			}
			if refused.Code == "VAULT_EXISTS" {
				break
			}
			if refused.Code == "VAULT_DEVICE_SET_CHANGED" && attempt < 2 {
				continue
			}
			return nil, errors.Join(err, forget())
		}
	}
	// The server's list must show the Vault, under the name sealed here.
	check := s.session
	access := *check.Access
	access.Vaults = append(append([]accessVault(nil), access.Vaults...), accessVault{ID: pending.ID, Keys: []accessKey{{Epoch: "1", Membership: "1", Key: pending.Key}}})
	check.Access = &access
	vaults, _, err := readVaultInfos(ctx, check)
	if err != nil {
		return nil, fmt.Errorf("could not confirm the new Vault (%w); call team_vault_create again to finish it", err)
	}
	if v, listed := vaults[pending.ID]; !listed || v.Role != "owner" || !v.hasKey || v.Name != pending.Name || v.Epoch != "1" || v.Membership != "1" || v.Status != "active" {
		return nil, errors.New("could not verify the new Vault, its name or ownership; no attachment was made")
	}
	if err := saveVaultKey(s.session.AccessToken, pending.ID, key); err != nil {
		return nil, fmt.Errorf("the Vault was created but its key could not be saved (%w); call team_vault_create again", err)
	}
	path := "/api/v1/vaults/" + url.PathEscape(pending.ID) + "/organization"
	if err := cloudJSON(ctx, s.session, "PUT", path, map[string]any{"org_id": orgID}, nil); err != nil {
		return nil, fmt.Errorf("the Vault %s was created but not attached to the organization (%w); "+
			"call team_vault_create again with the same org_id and name to attach it", pending.ID, teamError(err))
	}
	id, saved := pending.ID, pending.Name
	if err := forget(); err != nil {
		return nil, err
	}
	devices := []map[string]any{}
	for _, device := range recipients {
		devices = append(devices, map[string]any{"device_id": device.ID, "name": device.Name,
			"this_terminal": device.ID == s.selfDevice()})
	}
	result := map[string]any{"created": true, "resumed": resumed, "vault_id": id, "name": saved,
		"organization": map[string]any{"org_id": orgID, "name": detail.Name}, "members_with_access": 1,
		"next_steps": []string{
			"Nobody else can open it yet. In an Atermius app, grant teams or members access to this Vault and confirm each member's device fingerprint.",
			"Open Atermius once on one of your own devices: it then stores what a new device needs to open this Vault after a password sign-in (team_vault_status shows new_device_sign_in).",
			"Fill it with host_copy_preview and host_copy.",
		}}
	if len(devices) > 0 {
		result["sealed_to_your_devices"] = devices
	}
	return result, nil
}

// ---- status -----------------------------------------------------------------

// newDeviceSignIn reports whether the account keyring holds the wrapped keys
// a password sign-in on a new device needs for this Vault. It reads only
// whether they exist.
func (s *vaultState) newDeviceSignIn(ctx context.Context, vaultID string) string {
	var reply struct {
		Keys []struct {
			Vault    string          `json:"vault_id"`
			Envelope json.RawMessage `json:"envelope"`
		} `json:"keys"`
	}
	if err := cloudJSON(ctx, s.session, "GET", "/api/v1/auth/password-keyring", nil, &reply); err != nil {
		return "unknown"
	}
	found := false
	for _, key := range reply.Keys {
		if key.Vault != vaultID {
			continue
		}
		found = true
		if len(key.Envelope) == 0 || string(key.Envelope) == "null" {
			return "waiting: open Atermius (signed in with your password) on one of your devices so it can store this Vault's key"
		}
	}
	if !found {
		return "unknown"
	}
	return "ready"
}

func (s *vaultState) teamVaultStatus(ctx context.Context, in fields) (map[string]any, error) {
	vaultID, _, err := in.text("vault_id")
	if err != nil {
		return nil, err
	}
	info, ok := s.vaults[vaultID]
	if !ok {
		return nil, errors.New("unknown Vault; list them with vault_list")
	}
	result := map[string]any{"vault_id": vaultID, "name": info.Name, "role": info.Role, "status": info.Status,
		"has_key_here": info.hasKey, "can_write_here": info.CanWrite && info.hasKey, "admin_visible": info.AdminVisible,
		"new_device_sign_in": s.newDeviceSignIn(ctx, vaultID)}
	if info.OrgID != "" {
		result["organization"] = map[string]any{"org_id": info.OrgID, "name": info.OrgName}
	}
	steps := []string{}
	if !info.hasKey {
		steps = append(steps, missingKeyStep)
	}
	base := "/api/v1/vaults/" + url.PathEscape(vaultID)
	var members struct {
		Members []struct {
			UserID     string         `json:"user_id"`
			Username   string         `json:"username"`
			Role       string         `json:"role"`
			State      string         `json:"state"`
			Waiting    bool           `json:"waiting_for_access"`
			Invitation map[string]any `json:"invitation"`
		} `json:"members"`
	}
	if err := cloudJSON(ctx, s.session, "GET", base+"/members", nil, &members); err != nil {
		return nil, teamError(err)
	}
	rows := []map[string]any{}
	for _, member := range members.Members {
		row := map[string]any{"user_id": member.UserID, "username": member.Username, "role": member.Role, "state": member.State}
		if member.Invitation != nil {
			row["invitation"] = member.Invitation["status"]
			steps = append(steps, member.Username+" has not accepted the Vault invitation yet; they accept it on the device it was sealed to.")
		}
		if member.Waiting {
			row["waiting_for_access"] = true
		}
		rows = append(rows, row)
	}
	result["members"] = rows
	if info.OrgID == "" {
		result["next_steps"] = steps
		return result, nil
	}
	var grants struct {
		Grants []map[string]any `json:"grants"`
	}
	if err := cloudJSON(ctx, s.session, "GET", base+"/grants", nil, &grants); err != nil {
		result["grants_unavailable"] = teamError(err).Error()
	} else {
		if grants.Grants == nil {
			grants.Grants = []map[string]any{}
		}
		result["grants"] = grants.Grants
		if len(grants.Grants) == 0 {
			steps = append(steps, "No team or member is granted access. The user grants it in an Atermius app.")
		}
	}
	var distribution struct {
		Additions []struct {
			Username string `json:"username"`
			Role     string `json:"desired_role"`
			Via      any    `json:"via"`
			Status   string `json:"status"`
			Cards    []any  `json:"device_cards"`
		} `json:"pending_additions"`
		Removals []map[string]any `json:"pending_removals"`
		Rotate   bool             `json:"rotation_required"`
	}
	if err := cloudJSON(ctx, s.session, "GET", base+"/key-distribution", nil, &distribution); err != nil {
		result["key_distribution_unavailable"] = teamError(err).Error()
	} else {
		additions := []map[string]any{}
		for _, addition := range distribution.Additions {
			additions = append(additions, map[string]any{"username": addition.Username, "desired_role": addition.Role,
				"via": addition.Via, "status": addition.Status, "devices_announced": len(addition.Cards)})
			if len(addition.Cards) == 0 {
				steps = append(steps, addition.Username+" has not signed in with a device that can receive keys yet.")
			} else {
				steps = append(steps, "The Vault owner must confirm "+addition.Username+"'s device fingerprint in an Atermius app before the key is delivered.")
			}
		}
		result["awaiting_device_confirmation"] = additions
		if distribution.Removals == nil {
			distribution.Removals = []map[string]any{}
		}
		result["pending_removals"], result["key_rotation_required"] = distribution.Removals, distribution.Rotate
		if distribution.Rotate {
			steps = append(steps, "The owner must rotate the Vault key in an Atermius app to finish removing members.")
		}
	}
	result["next_steps"] = steps
	return result, nil
}

// ---- tool definitions ---------------------------------------------------------

func teamToolSpecs() []vaultToolSpec {
	text := func(description string, limit int) map[string]any {
		return map[string]any{"type": "string", "maxLength": limit, "description": description}
	}
	ids := func(description string) map[string]any {
		return map[string]any{"type": "array", "maxItems": maxCopyHosts, "uniqueItems": true,
			"items": map[string]any{"type": "string", "maxLength": 80}, "description": description}
	}
	copyFields := func() map[string]any {
		return map[string]any{
			"source_vault_id": text("Vault to copy from (vault_list). It is only read.", 36),
			"target_vault_id": text("Vault to copy into (vault_list); this terminal must be able to write it.", 36),
			"host_ids":        ids("Hosts to copy, by record ID or Vault ID/record ID (vault_records). Never names."),
			"exclude_ids": ids("Records that must never be copied (host, group, credential or known host IDs). " +
				"If a chosen host needs one, the copy is blocked rather than made without it; known host keys are just left out."),
			"accept_conflict_ids": ids("Source record IDs whose reported conflict (a similar record already in the target) " +
				"should be copied as a separate record anyway. Only with the user's consent."),
			"copy_known_hosts": map[string]any{"type": "boolean", "default": true, "description": "Also copy the trusted SSH host keys of the copied hosts."},
		}
	}
	apply := copyFields()
	apply["plan_digest"] = text("plan_digest of the host_copy_preview result the user agreed to.", 64)
	apply["acknowledge_shared_target"] = map[string]any{"type": "boolean",
		"description": "Required when the preview reports target_shared: other accounts (or administrators) will be able to read " +
			"the copied logins. Set it only after the user agreed to that."}
	return []vaultToolSpec{
		{name: "org_list", description: "List the organizations this account belongs to, with its role in each.",
			properties: map[string]any{}, light: true,
			run: func(ctx context.Context, state *vaultState, _ fields) (map[string]any, error) {
				return state.orgList(ctx)
			}},
		{name: "org_get", description: "Show one organization: members, teams with their members, and the team Vaults attached to it, " +
			"marking which this terminal can open.",
			properties: map[string]any{"org_id": text("Organization ID from org_list.", 36)}, required: []string{"org_id"}, light: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.orgGet(ctx, in)
			}},
		{name: "team_vault_create", description: "Create an empty Vault owned by this account, open to all of this account's devices, " +
			"and attach it to an organization. It gives no other account access. Calling it again with the same org_id and name " +
			"finishes an interrupted creation or returns the existing Vault. It never attaches an existing Vault.",
			properties: map[string]any{"org_id": text("Organization ID from org_list; needs the owner or admin role there.", 36),
				"name": text("Name of the new team Vault.", 80)},
			required: []string{"org_id", "name"}, write: true, light: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.createTeamVault(ctx, in)
			}},
		{name: "team_vault_status", description: "Show who can open a Vault and what still waits for a person: members and invitations, " +
			"grants, devices the owner must confirm, pending removals, and whether your own new devices can open it.",
			properties: map[string]any{"vault_id": text("Vault ID from vault_list or org_get.", 36)}, required: []string{"vault_id"}, light: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.teamVaultStatus(ctx, in)
			}},
		{name: "host_copy_preview", description: "Show what host_copy would do, changing nothing: the records to create (chosen hosts, " +
			"the jump hosts they go through, groups, credentials, trusted host keys), those already there, conflicts and blockers, " +
			"who can read the target, and the plan_digest host_copy needs. No password or key is returned.",
			properties: copyFields(), required: []string{"source_vault_id", "target_vault_id", "host_ids"},
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.hostCopy(ctx, in, false)
			}},
		{name: "host_copy", description: "Copy the chosen hosts and what they depend on into another Vault, as host_copy_preview showed. " +
			"The source is never changed, nothing in the target is overwritten and nobody gets access they did not have to the target. " +
			"After a failure, preview again: records already copied are recognised and skipped.",
			properties: apply, required: []string{"source_vault_id", "target_vault_id", "host_ids", "plan_digest"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.hostCopy(ctx, in, true)
			}},
	}
}
