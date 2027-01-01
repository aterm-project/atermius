package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/hkdf"
	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
)

type cloudAccess struct {
	Format        string            `json:"format"`
	AccountID     string            `json:"account_id"`
	ServerSpaceID string            `json:"server_space_id"`
	Device        map[string]string `json:"device"`
	Vaults        []accessVault     `json:"vaults"`
}

// accessVault holds the keys of one Vault this terminal can open.
type accessVault = struct {
	ID   string      `json:"vault_id"`
	Keys []accessKey `json:"keys"`
}

type accessKey = struct {
	Epoch      string `json:"key_epoch"`
	Membership string `json:"membership_version"`
	Key        string `json:"key"`
}

func storedCloudAccount() (accountSession, error) {
	dir, err := accountDir()
	if err != nil {
		return accountSession{}, err
	}
	return loadAccountSession(filepath.Join(dir, "session.json"))
}

func cloudJSON(ctx context.Context, session accountSession, method, path string, body, result any) error {
	var input io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			return err
		}
		input = bytes.NewReader(encoded)
	}
	request, err := http.NewRequestWithContext(ctx, method, session.Server+path, input)
	if err != nil {
		return err
	}
	request.Header.Set("Authorization", "Bearer "+session.AccessToken)
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("X-Atermius-Capability-Marker", "v2")
	request.Header.Set("X-Atermius-Redaction-Marker", "v1")
	response, err := accountHTTP.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		failure := &cloudError{Status: response.StatusCode}
		var body struct {
			Error struct {
				Code    string `json:"code"`
				Message string `json:"message"`
			} `json:"error"`
		}
		if json.NewDecoder(io.LimitReader(response.Body, 64*1024)).Decode(&body) == nil {
			failure.Code, failure.Message = body.Error.Code, body.Error.Message
		}
		return failure
	}
	if result == nil {
		return nil
	}
	decoder := json.NewDecoder(io.LimitReader(response.Body, 8*1024*1024))
	decoder.UseNumber()
	return decoder.Decode(result)
}

type cloudRecords map[string]map[string]any

// ownAuthorField marks, in memory only, a record whose verified author is one
// of this account's own devices.
const ownAuthorField = "_atermius_own_author"

func canonicalCloud(value any) ([]byte, error) {
	// Protocol objects use ASCII keys, integral counters, and Unicode strings.
	// encoding/json sorts map keys. Disable HTML escaping to match JCS.
	var output bytes.Buffer
	encoder := json.NewEncoder(&output)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(value); err != nil {
		return nil, err
	}
	return bytes.TrimSpace(output.Bytes()), nil
}

func stringField(row map[string]any, key string) string {
	value, _ := row[key].(string)
	return value
}

func decodeCloud(value string) ([]byte, error) {
	return base64.RawURLEncoding.DecodeString(value)
}

// cloudError is a refused account request, with the server's error code.
type cloudError struct {
	Status        int
	Code, Message string
}

func (e *cloudError) Error() string {
	text := fmt.Sprintf("Atermius account request failed (HTTP %d)", e.Status)
	if e.Code != "" {
		text += ": " + e.Code
	}
	if e.Message != "" {
		text += " (" + e.Message + ")"
	}
	return text
}

// vaultKey returns the key of a Vault epoch. The key belongs to the epoch;
// the membership version only says under which member list it was handed out.
func (access *cloudAccess) vaultKey(vaultID, epoch, membership string) []byte {
	var fallback []byte
	for _, vault := range access.Vaults {
		if vault.ID != vaultID {
			continue
		}
		for _, held := range vault.Keys {
			if held.Epoch != epoch {
				continue
			}
			key, err := decodeCloud(held.Key)
			if err != nil || len(key) != 32 {
				continue
			}
			if held.Membership == membership {
				return key
			}
			if fallback == nil {
				fallback = key
			}
		}
	}
	return fallback
}

func decryptCloudRecord(access *cloudAccess, vaultKey []byte, envelope map[string]any, authorKey string) (map[string]any, error) {
	plaintext, err := decryptCloudPlaintext(access, vaultKey, envelope, authorKey)
	if err != nil {
		return nil, err
	}
	defer clear(plaintext)
	var record map[string]any
	if err := json.Unmarshal(plaintext, &record); err != nil {
		return nil, err
	}
	return record, nil
}

// decryptCloudPlaintext verifies the author's signature of a record envelope
// and returns its decrypted JSON, whose id is the record the header names.
func decryptCloudPlaintext(access *cloudAccess, vaultKey []byte, envelope map[string]any, authorKey string) ([]byte, error) {
	header, ok := envelope["header"].(map[string]any)
	if !ok || stringField(header, "server_space_id") != access.ServerSpaceID {
		return nil, errors.New("invalid encrypted record context")
	}
	signature, err := decodeCloud(stringField(envelope, "signature"))
	if err != nil {
		return nil, err
	}
	author, err := decodeCloud(authorKey)
	if err != nil || len(author) != ed25519.PublicKeySize {
		return nil, errors.New("invalid record author")
	}
	unsigned := map[string]any{"header": header, "nonce": envelope["nonce"], "ciphertext": envelope["ciphertext"]}
	encoded, err := canonicalCloud(unsigned)
	if err != nil || !ed25519.Verify(author, encoded, signature) {
		return nil, errors.New("encrypted record signature is invalid")
	}
	salt, err := decodeCloud(stringField(header, "kdf_salt"))
	if err != nil || len(salt) != 32 {
		return nil, errors.New("invalid record salt")
	}
	info, err := canonicalCloud([]any{"atermius", "record", 1, header["vault_id"], header["record_id"], header["revision_id"]})
	if err != nil {
		return nil, err
	}
	key := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, vaultKey, salt, info), key); err != nil {
		return nil, err
	}
	defer clear(key)
	aead, err := chacha20poly1305.NewX(key)
	if err != nil {
		return nil, err
	}
	nonce, err := decodeCloud(stringField(envelope, "nonce"))
	if err != nil || len(nonce) != aead.NonceSize() {
		return nil, errors.New("invalid record nonce")
	}
	ciphertext, err := decodeCloud(stringField(envelope, "ciphertext"))
	if err != nil {
		return nil, err
	}
	additional, err := canonicalCloud(header)
	if err != nil {
		return nil, err
	}
	plaintext, err := aead.Open(nil, nonce, ciphertext, additional)
	if err != nil {
		return nil, errors.New("record authentication failed")
	}
	var identity struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(plaintext, &identity); err != nil || identity.ID == "" || identity.ID != header["record_id"] {
		clear(plaintext)
		return nil, errors.New("record identity mismatch")
	}
	return plaintext, nil
}

// vaultItem is the current head of one record in a Vault snapshot.
type vaultItem struct {
	vaultID string
	header  map[string]any
	// deleted marks a tombstone: the record is in the recycle bin.
	deleted bool
	// plain is the decrypted record JSON; nil for a tombstone that could not
	// be read.
	plain []byte
	// own says one of this account's own devices signed this revision.
	own bool
}

// vaultSnapshot is what one read of the account's Vaults returned.
type vaultSnapshot struct {
	items []vaultItem
	// authors maps a device ID to its signing public key.
	authors map[string]string
}

func readVaultItems(ctx context.Context, session accountSession, includeDeleted bool) (vaultSnapshot, error) {
	result := vaultSnapshot{authors: map[string]string{}}
	if session.Access == nil {
		return result, errors.New("sign in again with the updated CLI to receive approved workspace access")
	}
	var devices struct {
		Devices []struct {
			ID  string `json:"device_id"`
			Key string `json:"signing_public_key"`
		} `json:"devices"`
	}
	if err := cloudJSON(ctx, session, "GET", "/api/v1/devices", nil, &devices); err != nil {
		return result, err
	}
	authors := result.authors
	// GET /api/v1/devices lists only this account's devices; Vault device
	// lists below may add other members' devices of a shared Vault.
	own := map[string]bool{}
	for _, device := range devices.Devices {
		authors[device.ID] = device.Key
		own[device.ID] = true
	}
	// A Vault deleted or withdrawn since sign-in still has its key here; the
	// server would refuse its records and with them every other Vault's.
	var listed struct {
		Vaults []struct {
			ID string `json:"vault_id"`
		} `json:"vaults"`
	}
	if err := cloudJSON(ctx, session, "GET", "/api/v1/vaults", nil, &listed); err != nil {
		return result, err
	}
	present := map[string]bool{}
	for _, vault := range listed.Vaults {
		present[vault.ID] = true
	}
	for _, vault := range session.Access.Vaults {
		if !present[vault.ID] {
			continue
		}
		var vaultDevices struct {
			Devices []struct {
				ID  string `json:"device_id"`
				Key string `json:"signing_public_key"`
			} `json:"devices"`
		}
		if err := cloudJSON(ctx, session, "GET", "/api/v1/vaults/"+url.PathEscape(vault.ID)+"/devices", nil, &vaultDevices); err != nil {
			return result, err
		}
		for _, device := range vaultDevices.Devices {
			authors[device.ID] = device.Key
		}
		var snapshot struct {
			ID string `json:"snapshot_id"`
		}
		if err := cloudJSON(ctx, session, "POST", "/api/v1/vaults/"+url.PathEscape(vault.ID)+"/snapshots", map[string]any{}, &snapshot); err != nil {
			return result, err
		}
		cursor := ""
		for {
			var page struct {
				Manifest []struct {
					Envelope map[string]any `json:"envelope"`
					Deleted  bool           `json:"deleted"`
				} `json:"manifest"`
				More   bool   `json:"has_more"`
				Cursor string `json:"next_page_cursor"`
			}
			path := "/api/v1/snapshots/" + url.PathEscape(snapshot.ID) + "?limit=200"
			if cursor != "" {
				path += "&page_cursor=" + url.QueryEscape(cursor)
			}
			if err := cloudJSON(ctx, session, "GET", path, nil, &page); err != nil {
				return result, err
			}
			for _, item := range page.Manifest {
				if item.Envelope == nil {
					continue
				}
				header, _ := item.Envelope["header"].(map[string]any)
				deleted := stringField(header, "operation") == "delete" || item.Deleted
				if deleted && !includeDeleted {
					continue
				}
				if stringField(header, "vault_id") != vault.ID {
					return result, errors.New("record belongs to a different vault")
				}
				entry := vaultItem{vaultID: vault.ID, header: header, deleted: deleted,
					own: own[stringField(header, "device_id")]}
				key := session.Access.vaultKey(vault.ID, fmt.Sprint(header["key_epoch"]), fmt.Sprint(header["membership_version"]))
				if len(key) != 32 {
					if deleted {
						// The recycle bin still lists it, without its type.
						result.items = append(result.items, entry)
						continue
					}
					return result, fmt.Errorf("the terminal is missing a key epoch of Vault %s (its key was rotated); run `account login` again", vault.ID)
				}
				plain, err := decryptCloudPlaintext(session.Access, key, item.Envelope, authors[stringField(header, "device_id")])
				clear(key)
				if err != nil {
					if deleted {
						result.items = append(result.items, entry)
						continue
					}
					return result, err
				}
				entry.plain = plain
				result.items = append(result.items, entry)
			}
			if !page.More {
				break
			}
			if page.Cursor == "" || page.Cursor == cursor {
				return result, errors.New("invalid snapshot continuation")
			}
			cursor = page.Cursor
		}
	}
	return result, nil
}

func readCloudRecords(ctx context.Context, session accountSession) (cloudRecords, error) {
	snapshot, err := readVaultItems(ctx, session, false)
	if err != nil {
		return nil, err
	}
	records := cloudRecords{}
	for _, item := range snapshot.items {
		var record map[string]any
		err := json.Unmarshal(item.plain, &record)
		clear(item.plain)
		if err != nil {
			return nil, err
		}
		// The verified signature proves which device wrote the record.
		delete(record, ownAuthorField)
		if item.own {
			record[ownAuthorField] = true
		}
		records[item.vaultID+"/"+stringField(record, "id")] = record
	}
	return records, nil
}

// sshHostLabels names the account hosts that offer SSH, the way ssh_login
// takes them: the name, or "name [vault/record]" when names repeat.
func (records cloudRecords) sshHostLabels() map[string]string {
	counts := map[string]int{}
	for _, record := range records {
		if stringField(record, "type") == "host" && hostSupports(record, "ssh") {
			counts[stringField(record, "name")]++
		}
	}
	labels := map[string]string{}
	for id, record := range records {
		if stringField(record, "type") != "host" || !hostSupports(record, "ssh") {
			continue
		}
		name := stringField(record, "name")
		if counts[name] > 1 {
			name += " [" + id + "]"
		}
		labels[id] = name
	}
	return labels
}

// hosts lists the account hosts ssh_login can use: every Host that offers
// SSH, as its default protocol or besides it.
func (records cloudRecords) hosts() []string {
	var result []string
	for _, label := range records.sshHostLabels() {
		result = append(result, label)
	}
	sort.Strings(result)
	return result
}

// hostDetails describes the hosts of hosts(), in the same order, with the
// protocols each one offers (never a login).
func (records cloudRecords) hostDetails() []map[string]any {
	labels := records.sshHostLabels()
	ids := make([]string, 0, len(labels))
	for id := range labels {
		ids = append(ids, id)
	}
	sort.Slice(ids, func(i, j int) bool {
		if labels[ids[i]] != labels[ids[j]] {
			return labels[ids[i]] < labels[ids[j]]
		}
		return ids[i] < ids[j]
	})
	details := make([]map[string]any, 0, len(ids))
	for _, id := range ids {
		record := records[id]
		details = append(details, map[string]any{"host": labels[id], "id": id, "address": stringField(record, "address"),
			"default_protocol": hostProtocol(record), "protocols": hostProtocolSummaries(record)})
	}
	return details
}

func (records cloudRecords) target(ctx context.Context, hostName string, policy hostKeyPolicy) (settings, string, error) {
	return records.targetFor(ctx, hostName, policy, "")
}

func (records cloudRecords) sshHostKey(hostName string) (string, error) {
	if stringField(records[hostName], "type") == "host" {
		return hostName, nil
	}
	var matches []string
	for key, record := range records {
		if stringField(record, "type") == "host" && (strings.EqualFold(stringField(record, "name"), hostName) || strings.EqualFold(stringField(record, "address"), hostName) ||
			key == hostName || stringField(record, "name")+" ["+key+"]" == hostName) {
			matches = append(matches, key)
		}
	}
	if len(matches) > 1 {
		// A name shared with Hosts that do not offer SSH still names the
		// one that does.
		var overSSH []string
		for _, key := range matches {
			if hostSupports(records[key], "ssh") {
				overSSH = append(overSSH, key)
			}
		}
		if len(overSSH) == 1 {
			matches = overSSH
		}
	}
	switch len(matches) {
	case 0:
		return "", errors.New("unknown account host")
	case 1:
	default:
		return "", errors.New("host name is ambiguous; use its record ID")
	}
	return matches[0], nil
}

func (records cloudRecords) targetFor(ctx context.Context, hostName string, policy hostKeyPolicy, expect string) (settings, string, error) {
	key, err := records.sshHostKey(hostName)
	if err != nil {
		return settings{}, "", err
	}
	scope := strings.SplitN(key, "/", 2)[0] + "/"
	// A multi-protocol Host logs in with its SSH protocol whatever its
	// default: that endpoint's port, user and login.
	host, ok := hostForProtocol(records[key], "ssh")
	if !ok {
		if _, err := hostEndpoints(records[key]); err != nil {
			return settings{}, "", fmt.Errorf("%s: %w; edit it in an Atermius app", hostName, err)
		}
		return settings{}, "", fmt.Errorf("%s does not offer SSH (it offers %s)", hostName, strings.Join(hostProtocols(records[key]), ", "))
	}
	login, _ := host["login"].(map[string]any)
	credential := records[scope+stringField(host, "credential_id")]
	if login == nil && credential == nil {
		group := records[scope+stringField(host, "group_id")]
		credential = records[scope+stringField(group, "default_credential_id")]
	}
	if login == nil {
		login = credential
	}
	user := stringField(host, "username")
	if value := stringField(credential, "username"); value != "" {
		user = value
	}
	port := recordInt(host, "port", 22)
	target := sshcore.Target{Host: stringField(host, "address"), User: user, Port: port, ConnectTimeout: 10}
	if expect != "" && expect != user+"@"+net.JoinHostPort(target.Host, strconv.Itoa(port)) {
		return settings{}, "", errors.New("saved SSH destination does not match --expect")
	}
	source, via := hostConnectionSource(host, records.selfDevice())
	if source == sourceServer {
		// No silent fallback to a direct connection (design §13.3).
		return settings{}, "", errors.New("this host's Connection Source is Server (Server Sync), which the " +
			"headless tool does not offer; set it to Local or a device in Atermius to use it here")
	}
	target.Via = via
	if _, err := target.Normalize(); err != nil {
		return settings{}, "", err
	}
	if stringField(host, "jump_host_id") != "" {
		return settings{}, "", errors.New("this host requires a saved jump host")
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return settings{}, "", err
	}
	dir = filepath.Join(dir, name, "account", "ssh", stringField(host, "id"))
	if err = os.MkdirAll(dir, 0700); err != nil {
		return settings{}, "", err
	}
	target.KnownHosts = filepath.Join(dir, "known_hosts")
	var localTrust ssh.HostKeyCallback
	if userHome, err := os.UserHomeDir(); err == nil {
		localTrust, _ = knownhosts.New(filepath.Join(userHome, ".ssh", "known_hosts"))
	}
	scan := func(types []string) ([]byte, error) {
		if target.Via != "" {
			// The host is reached from the source device's network.
			scanCtx, cancel := context.WithTimeout(ctx, 45*time.Second)
			defer cancel()
			scanned, err := scanHostKeysVia(scanCtx, target.Via, target.Host, port, types)
			if err != nil {
				err = fmt.Errorf("through device %s: %w", target.Via, err)
			}
			return scanned, err
		}
		return scanHostKeys(ctx, target.Host, port, types)
	}
	address := net.JoinHostPort(target.Host, strconv.Itoa(port))
	// The keys of an earlier login on this machine: verified then, or
	// accepted on first use while nobody had decided on the host.
	cached := parseKnownHostLines(func() []byte { data, _ := os.ReadFile(target.KnownHosts); return data }())
	decided := records.hostKeyDecided(scope, target.Host, port)
	firstUse := map[string]bool{}
	for _, line := range cached {
		if !decided && !localHostKeyConflict(localTrust, target.Host, port, line.key) {
			firstUse[ssh.FingerprintSHA256(line.key)] = true
		}
	}
	accepted := func(lines []knownHostLine) (trusted []string) {
		for _, line := range lines {
			if records.hostKeyTrusted(scope, target.Host, port, line.key, localTrust) ||
				firstUse[ssh.FingerprintSHA256(line.key)] {
				trusted = append(trusted, line.line)
			}
		}
		return trusted
	}
	// Every scanned key type costs the host one more connection before the
	// login itself, and devices that rate-limit SSH (Junos rate-limit and
	// connection-limit, for example) then refuse the login. Ask only for the
	// types Atermius already holds a decision for, else those of an earlier
	// login, and for all types only when there are none or the host no
	// longer offers them.
	types := records.knownHostKeyTypes(scope, target.Host, port)
	if types == nil {
		types = keyTypes(cached)
	}
	scanned, scanErr := scan(types)
	offered := parseKnownHostLines(scanned)
	if scanErr == nil && len(offered) == 0 && len(types) > 0 {
		scanned, scanErr = scan(nil)
		offered = parseKnownHostLines(scanned)
	}
	trusted := accepted(offered)
	const kept = "It is kept for this machine only, not saved to the Atermius Vault; confirming it in an Atermius app saves it there."
	notice := func() string { return "" }
	switch {
	case len(offered) == 0:
		// The scan failed, for instance because the host is rate-limiting
		// connections or refuses ssh-keyscan. Keys verified on an earlier
		// login, else those ~/.ssh/known_hosts holds for it, still identify
		// it, re-checked against the current decisions so a revocation
		// applies; OpenSSH then checks the host against them.
		trusted = accepted(cached)
		if len(trusted) == 0 {
			trusted = accepted(localHostKeys(localTrust, target.Host, port))
		}
		if len(trusted) > 0 {
			break
		}
		if scanErr == nil {
			scanErr = errors.New("the host offered no public key")
		}
		if !policy.acceptNew || decided || len(cached) > 0 {
			return settings{}, "", fmt.Errorf("could not obtain the host public key of %s: %w", address, scanErr)
		}
		// A first connection to a host that refuses ssh-keyscan (some reject
		// its client banner): OpenSSH accepts the key the login itself is
		// shown, into this host's cache, and still refuses one that differs
		// from a key in ~/.ssh/known_hosts.
		if err = os.WriteFile(target.KnownHosts, nil, 0600); err != nil {
			return settings{}, "", err
		}
		target.FirstUseKnownHosts, target.KnownHosts = target.KnownHosts, ""
		target.AcceptNewHostKeys = true
		notice = addedHostKeys(target.FirstUseKnownHosts, nil, address, kept)
	case len(trusted) == 0:
		// Nobody decided on this host and this machine never connected to
		// it: a first connection, which the policy may accept.
		var keys []ssh.PublicKey
		first := !decided && len(cached) == 0
		for _, line := range offered {
			keys = append(keys, line.key)
			first = first && !localHostKeyConflict(localTrust, target.Host, port, line.key)
		}
		var acceptedKeys []ssh.PublicKey
		for _, line := range offered {
			if first && policy.accepts(line.key) {
				trusted = append(trusted, line.line)
				acceptedKeys = append(acceptedKeys, line.key)
			}
		}
		if len(trusted) == 0 {
			var before []ssh.PublicKey
			for _, line := range cached {
				before = append(before, line.key)
			}
			return settings{}, "", records.untrustedHostKey(scope, target.Host, port, keys, before, localTrust, policy)
		}
		text := hostKeyNotice(address, acceptedKeys, kept)
		notice = func() string { return text }
	}
	if !target.AcceptNewHostKeys {
		if err = os.WriteFile(target.KnownHosts, []byte(strings.Join(trusted, "\n")+"\n"), 0600); err != nil {
			return settings{}, "", err
		}
		target.LegacyRSA = onlyRSA(parseKnownHostLines([]byte(strings.Join(trusted, "\n"))))
	}
	password := stringField(login, "password")
	if password == "" {
		password = stringField(login, "secret")
	}
	if private := stringField(login, "private_key"); private != "" {
		target.Identity = filepath.Join(dir, "identity")
		target.KeyAuthentication = true
		if err = os.WriteFile(target.Identity, []byte(private), 0600); err != nil {
			return settings{}, "", err
		}
		// OpenSSH looks for the user certificate next to the identity file.
		certPath := target.Identity + "-cert.pub"
		if cert := stringField(login, "certificate"); cert != "" {
			if err = os.WriteFile(certPath, []byte(cert+"\n"), 0600); err != nil {
				return settings{}, "", err
			}
		} else if err = os.Remove(certPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return settings{}, "", err
		}
		password = stringField(login, "passphrase")
	}
	return settings{target: target, vaultID: strings.TrimSuffix(scope, "/"), hostID: stringField(host, "id"), hostKeyNotice: notice}, password, nil
}

// Account-backed destinations inherit the account's host access directly.
func accountDestinations(ctx context.Context) (cloudRecords, error) {
	session, err := storedCloudAccount()
	if err != nil {
		return nil, err
	}
	return readCloudRecords(ctx, session)
}

func accountHostsAvailable() bool {
	session, err := storedCloudAccount()
	return err == nil && session.Access != nil
}

func (records cloudRecords) hostDescriptions() []map[string]any {
	var hosts []map[string]any
	for id, host := range records {
		if stringField(host, "type") != "host" {
			continue
		}
		scope := strings.SplitN(id, "/", 2)[0] + "/"
		// Host keys belong to the SSH protocol, whatever the default is.
		var pins []string
		if view, ok := hostForProtocol(host, "ssh"); ok {
			for key, known := range records {
				if strings.HasPrefix(key, scope) && stringField(known, "type") == "knownHost" &&
					stringField(known, "host") == stringField(host, "address") &&
					fmt.Sprint(known["port"]) == strconv.Itoa(recordInt(view, "port", 22)) {
					pins = append(pins, stringField(known, "state")+" "+stringField(known, "fingerprint"))
				}
			}
		}
		description := map[string]any{
			"id": id, "name": host["name"], "address": host["address"],
			"port": host["port"], "username": host["username"], "host_keys": pins,
			"default_protocol": hostProtocol(host), "protocols": hostProtocolSummaries(host),
		}
		switch source, via := hostConnectionSource(host, records.selfDevice()); source {
		case sourceDevice:
			description["via_device"] = via
		case sourceServer:
			description["connection_source"] = "server (not available here)"
		}
		hosts = append(hosts, description)
	}
	return hosts
}

// knownHosts calls visit for every knownHost record of host and port that may
// decide for a host in the Vault scope: the records of that Vault, and the
// records this account's own devices wrote in its other Vaults. Records other
// members wrote in a shared Vault never cross over to another Vault.
func (records cloudRecords) knownHosts(scope, host string, port int, visit func(known map[string]any, sameVault bool)) {
	for key, known := range records {
		if stringField(known, "type") != "knownHost" || stringField(known, "host") != host ||
			fmt.Sprint(known["port"]) != strconv.Itoa(port) {
			continue
		}
		if sameVault := strings.HasPrefix(key, scope); sameVault || known[ownAuthorField] == true {
			visit(known, sameVault)
		}
	}
}

// hostKeyTrusted decides one scanned host key. Vault knownHost records for
// this host, port and fingerprint decide when there are any (a revoked one
// wins). Without a decision in the host's own Vault, a trusted or revoked
// decision this account made in another of its Vaults counts (a revoked one
// again wins): the same person already confirmed or rejected that key. Only
// without either does ~/.ssh/known_hosts count.
func (records cloudRecords) hostKeyTrusted(scope, host string, port int, public ssh.PublicKey,
	localTrust ssh.HostKeyCallback) bool {
	fingerprint := ssh.FingerprintSHA256(public)
	var approved, decided, revoked, otherTrusted, otherRevoked bool
	records.knownHosts(scope, host, port, func(known map[string]any, sameVault bool) {
		if stringField(known, "fingerprint") != fingerprint {
			return
		}
		state := stringField(known, "state")
		switch {
		case sameVault:
			decided = true
			revoked = revoked || state == "revoked"
			approved = approved || state == "trusted"
		case state == "revoked":
			otherRevoked = true
		case state == "trusted":
			otherTrusted = true
		}
	})
	if decided {
		return approved && !revoked
	}
	if otherRevoked || otherTrusted {
		return otherTrusted && !otherRevoked
	}
	if localTrust == nil {
		return false
	}
	remote := &net.TCPAddr{IP: net.ParseIP(host), Port: port}
	return localTrust(net.JoinHostPort(host, strconv.Itoa(port)), remote, public) == nil
}

// sameHostKeyType compares the algorithms of two knownHost records. An RSA key
// may be recorded under any of its signature algorithms.
func sameHostKeyType(a, b map[string]any) bool {
	kind := func(data map[string]any) string {
		switch algorithm := stringField(data, "algorithm"); algorithm {
		case ssh.KeyAlgoRSASHA256, ssh.KeyAlgoRSASHA512:
			return ssh.KeyAlgoRSA
		default:
			return algorithm
		}
	}
	return kind(a) == kind(b)
}

// keyScanType maps a knownHost algorithm to an ssh-keyscan -t type.
func keyScanType(algorithm string) string {
	switch {
	case algorithm == ssh.KeyAlgoED25519:
		return "ed25519"
	case algorithm == ssh.KeyAlgoSKED25519:
		return "ed25519-sk"
	case algorithm == ssh.KeyAlgoSKECDSA256:
		return "ecdsa-sk"
	case strings.HasPrefix(algorithm, "ecdsa-sha2-"):
		return "ecdsa"
	case algorithm == ssh.KeyAlgoRSA || algorithm == ssh.KeyAlgoRSASHA256 || algorithm == ssh.KeyAlgoRSASHA512:
		return "rsa"
	}
	return ""
}

// knownHostKeyTypes lists the key types of the trusted keys Atermius holds for
// host and port, or nil (scan every type) when there are none or a record does
// not say its algorithm.
func (records cloudRecords) knownHostKeyTypes(scope, host string, port int) []string {
	seen := map[string]bool{}
	unknown := false
	records.knownHosts(scope, host, port, func(known map[string]any, _ bool) {
		if stringField(known, "state") != "trusted" {
			return
		}
		if kind := keyScanType(stringField(known, "algorithm")); kind != "" {
			seen[kind] = true
		} else {
			unknown = true
		}
	})
	if unknown || len(seen) == 0 {
		return nil
	}
	types := make([]string, 0, len(seen))
	for kind := range seen {
		types = append(types, kind)
	}
	sort.Strings(types)
	return types
}

// hostKeyDecided reports whether Atermius holds a trusted or revoked
// decision for any key of host and port (in the host's Vault, or one this
// account wrote in another of its Vaults).
func (records cloudRecords) hostKeyDecided(scope, host string, port int) bool {
	decided := false
	records.knownHosts(scope, host, port, func(known map[string]any, _ bool) {
		state := stringField(known, "state")
		decided = decided || state == "trusted" || state == "revoked"
	})
	return decided
}

// onlyRSA reports whether every key is RSA: such a host may sign only with
// ssh-rsa, which OpenSSH no longer offers unless asked to.
func onlyRSA(lines []knownHostLine) bool {
	for _, line := range lines {
		if line.key.Type() != ssh.KeyAlgoRSA {
			return false
		}
	}
	return len(lines) > 0
}

// keyTypes lists the ssh-keyscan types of known_hosts lines, or nil.
func keyTypes(lines []knownHostLine) []string {
	var types []string
	for _, line := range lines {
		if kind := keyScanType(line.key.Type()); kind == "" {
			return nil
		} else if !slices.Contains(types, kind) {
			types = append(types, kind)
		}
	}
	sort.Strings(types)
	return types
}

// untrustedHostKey says why none of the keys the host offered is trusted,
// and names their fingerprints so they can be checked before trusting one.
// before lists the keys an earlier login on this machine used.
func (records cloudRecords) untrustedHostKey(scope, host string, port int, offered, before []ssh.PublicKey,
	localTrust ssh.HostKeyCallback, policy hostKeyPolicy) error {
	address := net.JoinHostPort(host, strconv.Itoa(port))
	offers := map[string]bool{}
	for _, key := range offered {
		offers[ssh.FingerprintSHA256(key)] = true
	}
	offer := describeKeys(offered)
	var revoked string
	pinned := map[string]bool{}
	records.knownHosts(scope, host, port, func(known map[string]any, _ bool) {
		fingerprint := stringField(known, "fingerprint")
		switch stringField(known, "state") {
		case "revoked":
			if offers[fingerprint] {
				revoked = fingerprint
			}
		case "trusted":
			pinned[fingerprint] = true
		}
	})
	if revoked != "" {
		return fmt.Errorf("the host key %s of %s is revoked in Atermius; it is never trusted on its own, ask the user", revoked, address)
	}
	if len(pinned) > 0 {
		var trusted []string
		for fingerprint := range pinned {
			trusted = append(trusted, fingerprint)
		}
		sort.Strings(trusted)
		return fmt.Errorf("host key mismatch for %s: Atermius trusts %s but the host offers %s; "+
			"this may be an attack, so nothing was trusted; if the host was reinstalled, the user confirms its new key in Atermius",
			address, strings.Join(trusted, ", "), offer)
	}
	for _, key := range offered {
		if localHostKeyConflict(localTrust, host, port, key) {
			return fmt.Errorf("host key mismatch for %s: ~/.ssh/known_hosts holds a different or revoked key, and the host offers %s; "+
				"this may be an attack, so nothing was trusted; ask the user", address, offer)
		}
	}
	if len(before) > 0 {
		return fmt.Errorf("the host key of %s changed since this machine last connected (it had %s; the host offers %s); "+
			"this may be an attack, so nothing was trusted; if the host was reinstalled, the user confirms its new key in Atermius",
			address, describeKeys(before), offer)
	}
	return fmt.Errorf("no trusted host key for %s; the host offers %s; %s", address, offer, policy.hostKeyRetry(offered))
}

// scanHostKeys runs ssh-keyscan for the given types (all when empty).
// ssh-keyscan exits non-zero when one type fails, so any key printed counts.
func scanHostKeys(ctx context.Context, host string, port int, types []string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	args := []string{"-T", "8", "-p", strconv.Itoa(port)}
	if len(types) > 0 {
		args = append(args, "-t", strings.Join(types, ","))
	}
	cmd := exec.CommandContext(ctx, "ssh-keyscan", append(args, "--", host)...)
	stderr := &limitedBuffer{max: 2048}
	cmd.Stderr = stderr
	out, err := cmd.Output()
	if len(bytes.TrimSpace(out)) > 0 {
		return out, nil
	}
	var detail []string
	for _, line := range strings.Split(stderr.String(), "\n") {
		if line = strings.TrimSpace(line); line != "" && !strings.HasPrefix(line, "#") {
			detail = append(detail, line)
		}
	}
	if len(detail) > 0 {
		return nil, errors.New(strings.Join(slices.Compact(detail), "; "))
	}
	if err == nil {
		return nil, nil
	}
	return nil, fmt.Errorf("ssh-keyscan: %w", err)
}

// limitedBuffer keeps the first max bytes written to it.
type limitedBuffer struct {
	bytes.Buffer
	max int
}

func (b *limitedBuffer) Write(data []byte) (int, error) {
	if room := b.max - b.Len(); room < len(data) {
		b.Buffer.Write(data[:max(room, 0)])
		return len(data), nil
	}
	return b.Buffer.Write(data)
}
