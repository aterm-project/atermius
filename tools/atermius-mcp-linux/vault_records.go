package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/ssh"
)

// Record kinds the Vault tools edit. Preferences, saved workspaces, shell
// history and wallpapers belong to the apps and stay untouched.
const (
	kindHost       = "host"
	kindGroup      = "group"
	kindCredential = "credential"
	kindSnippet    = "snippet"
	kindKnownHost  = "knownHost"
)

var editableKinds = []string{kindHost, kindGroup, kindCredential, kindSnippet, kindKnownHost}

const maxJumpHostHops = 8
const maxPortForwards = 64

// vaultRecord is the current head of one record.
type vaultRecord struct {
	vaultID, id, revision, kind string
	// base is the revision a tombstone replaced.
	base string
	// data is the decrypted record; nil for an unreadable tombstone.
	data map[string]any
}

func (r *vaultRecord) key() string { return r.vaultID + "/" + r.id }

// label is the name people know the record by.
func (r *vaultRecord) label() string {
	switch r.kind {
	case kindSnippet:
		return stringField(r.data, "title")
	case kindKnownHost:
		return fmt.Sprintf("%s:%s %s", stringField(r.data, "host"), fmt.Sprint(r.data["port"]), stringField(r.data, "fingerprint"))
	}
	return stringField(r.data, "name")
}

// vaultState is one consistent read of the account's Vaults.
type vaultState struct {
	session    accountSession
	generation string
	vaults     map[string]vaultInfo
	live       map[string]*vaultRecord
	bin        []*vaultRecord
	authors    map[string]string
}

func loadVaultState(ctx context.Context) (*vaultState, error) {
	session, err := storedCloudAccount()
	if err != nil {
		return nil, errors.New("this terminal is not signed in to an Atermius account; run `atermius-mcp-linux account login`")
	}
	vaults, generation, err := readVaultInfos(ctx, session)
	if err != nil {
		return nil, err
	}
	snapshot, err := readVaultItems(ctx, session, true)
	if err != nil {
		return nil, err
	}
	state := &vaultState{session: session, generation: generation, vaults: vaults,
		live: map[string]*vaultRecord{}, authors: snapshot.authors}
	for _, item := range snapshot.items {
		record := &vaultRecord{vaultID: item.vaultID, id: stringField(item.header, "record_id"),
			revision: stringField(item.header, "revision_id"), base: stringField(item.header, "base_revision_id")}
		if item.plain != nil {
			record.data, err = decodeRecordJSON(item.plain)
			clear(item.plain)
			if err != nil {
				if item.deleted {
					record.data = nil
				} else {
					return nil, err
				}
			}
			record.kind = stringField(record.data, "type")
		}
		if item.deleted {
			state.bin = append(state.bin, record)
		} else {
			state.live[record.key()] = record
		}
	}
	return state, nil
}

// of lists the live records of a kind, in one Vault when vaultID is set.
func (s *vaultState) of(kind, vaultID string) []*vaultRecord {
	var found []*vaultRecord
	for _, key := range sortedKeys(s.live) {
		record := s.live[key]
		if record.kind == kind && (vaultID == "" || record.vaultID == vaultID) {
			found = append(found, record)
		}
	}
	return found
}

// find resolves a reference to one record of a kind: its "vault/record" key,
// its record ID, its exact name, or the "name [vault/record]" form hosts_list
// prints for duplicate names.
func (s *vaultState) find(kind, reference, vaultID string) (*vaultRecord, error) {
	reference = strings.TrimSpace(reference)
	if reference == "" {
		return nil, fmt.Errorf("name the %s to change", kindNoun(kind))
	}
	var matches []*vaultRecord
	for _, record := range s.of(kind, vaultID) {
		label := record.label()
		if record.key() == reference || record.id == reference || label == reference ||
			label+" ["+record.key()+"]" == reference {
			matches = append(matches, record)
		}
	}
	switch len(matches) {
	case 0:
		return nil, fmt.Errorf("no %s matches %q; list them with vault_records", kindNoun(kind), reference)
	case 1:
		return matches[0], nil
	}
	ids := make([]string, len(matches))
	for i, record := range matches {
		ids[i] = record.key()
	}
	return nil, fmt.Errorf("%d %ss match %q; use one of these IDs: %s", len(matches), kindNoun(kind), reference, strings.Join(ids, ", "))
}

func kindNoun(kind string) string {
	if kind == kindKnownHost {
		return "known host key"
	}
	return kind
}

// writableVault picks the Vault of a new record.
func (s *vaultState) writableVault(vaultID string) (vaultInfo, error) {
	if vaultID != "" {
		vault, ok := s.vaults[vaultID]
		if !ok {
			return vaultInfo{}, fmt.Errorf("unknown Vault %q; list them with vault_list", vaultID)
		}
		return vault, nil
	}
	var writable []vaultInfo
	for _, id := range sortedKeys(s.vaults) {
		if vault := s.vaults[id]; vault.CanWrite && vault.hasKey {
			writable = append(writable, vault)
		}
	}
	switch len(writable) {
	case 0:
		return vaultInfo{}, errors.New("this account has no Vault it can write to")
	case 1:
		return writable[0], nil
	}
	return vaultInfo{}, errors.New("this account has several Vaults; pass vault_id (see vault_list)")
}

// commit writes one operation and returns the new revision.
func (s *vaultState) commit(ctx context.Context, vaultID, recordID, base, operation string, data map[string]any) (string, error) {
	vault, ok := s.vaults[vaultID]
	if !ok {
		return "", errors.New("the record's Vault is no longer available to this account")
	}
	return pushCloudRecord(ctx, s.session, vault, s.generation, recordID, base, operation, data)
}

// ---- input fields ---------------------------------------------------------

// fields is the JSON object a tool was called with.
type fields map[string]any

func (f fields) has(name string) bool { _, ok := f[name]; return ok }

// text reads a string field; present is false when it is absent.
func (f fields) text(name string) (value string, present bool, err error) {
	raw, ok := f[name]
	if !ok {
		return "", false, nil
	}
	value, ok = raw.(string)
	if !ok {
		return "", true, fmt.Errorf("%s must be a string", name)
	}
	if !utf8.ValidString(value) || strings.ContainsRune(value, 0) {
		return "", true, fmt.Errorf("%s contains invalid characters", name)
	}
	return value, true, nil
}

// reference reads a field that names another record, where JSON null or ""
// clears the link.
func (f fields) reference(name string) (value string, present bool, err error) {
	raw, ok := f[name]
	if !ok {
		return "", false, nil
	}
	if raw == nil {
		return "", true, nil
	}
	value, ok = raw.(string)
	if !ok {
		return "", true, fmt.Errorf("%s must be a string or null", name)
	}
	return strings.TrimSpace(value), true, nil
}

func (f fields) integer(name string) (value int, present bool, err error) {
	raw, ok := f[name]
	if !ok {
		return 0, false, nil
	}
	value, ok = asInt(raw)
	if !ok {
		return 0, true, fmt.Errorf("%s must be a whole number", name)
	}
	return value, true, nil
}

func (f fields) boolean(name string) (value, present bool, err error) {
	raw, ok := f[name]
	if !ok {
		return false, false, nil
	}
	value, ok = raw.(bool)
	if !ok {
		return false, true, fmt.Errorf("%s must be true or false", name)
	}
	return value, true, nil
}

// tags reads a list of labels the way the apps parse the tags field: trimmed,
// without empty or case-insensitively repeated labels.
func (f fields) tags(name string) (value []string, present bool, err error) {
	raw, ok := f[name]
	if !ok {
		return nil, false, nil
	}
	list, ok := raw.([]any)
	if !ok {
		return nil, true, fmt.Errorf("%s must be a list of strings", name)
	}
	seen := map[string]bool{}
	value = []string{}
	for _, item := range list {
		tag, ok := item.(string)
		if !ok {
			return nil, true, fmt.Errorf("%s must be a list of strings", name)
		}
		tag = strings.TrimSpace(tag)
		if tag == "" || strings.ContainsAny(tag, ",\x00\n\r") || len(tag) > 64 {
			if tag == "" {
				continue
			}
			return nil, true, fmt.Errorf("a tag in %s is invalid (no commas or line breaks, at most 64 bytes)", name)
		}
		if lower := strings.ToLower(tag); !seen[lower] {
			seen[lower] = true
			value = append(value, tag)
		}
	}
	if len(value) > 64 {
		return nil, true, fmt.Errorf("%s holds more than 64 tags", name)
	}
	return value, true, nil
}

// asInt reads a JSON number that is a whole number.
func asInt(raw any) (int, bool) {
	switch number := raw.(type) {
	case float64:
		if number != float64(int(number)) {
			return 0, false
		}
		return int(number), true
	case json.Number:
		value, err := strconv.Atoi(number.String())
		return value, err == nil
	case int:
		return number, true
	}
	return 0, false
}

func recordInt(record map[string]any, name string, fallback int) int {
	if value, ok := asInt(record[name]); ok {
		return value
	}
	return fallback
}

// oneLine checks a single-line label such as a name or a user name.
func oneLine(name, value string, limit int) (string, error) {
	value = strings.TrimSpace(value)
	if value == "" {
		return "", fmt.Errorf("%s is required", name)
	}
	if len(value) > limit || strings.ContainsAny(value, "\n\r") {
		return "", fmt.Errorf("%s must be one line of at most %d bytes", name, limit)
	}
	return value, nil
}

// ---- hosts ----------------------------------------------------------------

func hostProtocol(record map[string]any) string {
	if protocol := stringField(record, "protocol"); protocol != "" {
		return protocol
	}
	return "ssh"
}

func defaultPort(protocol string) int {
	switch protocol {
	case "rdp":
		return 3389
	case "vnc":
		return 5900
	case "telnet":
		return 23
	case "adb":
		return 5555
	}
	return 22
}

var hostAddressPattern = regexp.MustCompile(`^[^\s\x00-\x1f\x7f]{1,253}$`)

// applyHost copies the given fields into a host record.
func (s *vaultState) applyHost(record map[string]any, in fields, vaultID string, creating bool) error {
	if value, ok, err := in.text("protocol"); err != nil {
		return err
	} else if ok {
		if !knownHostProtocol(value) {
			return errors.New("protocol must be ssh, rdp, vnc, telnet or adb")
		}
		if !creating && value != hostProtocol(record) {
			if hostSupports(record, value) {
				return fmt.Errorf("this host already offers %s besides its default %s; to make %s the default, call host_protocol_set {protocol: %q, make_default: true}",
					protocolLabel(value), protocolLabel(hostProtocol(record)), protocolLabel(value), value)
			}
			return fmt.Errorf("host_update keeps a host's default protocol (%s); add %s to the host with host_protocol_set {protocol: %q}",
				protocolLabel(hostProtocol(record)), protocolLabel(value), value)
		}
		if value == "ssh" {
			delete(record, "protocol")
		} else {
			record["protocol"] = value
		}
	}
	protocol := hostProtocol(record)
	if value, ok, err := in.text("name"); err != nil {
		return err
	} else if ok {
		if record["name"], err = oneLine("name", value, 256); err != nil {
			return err
		}
	}
	if value, ok, err := in.text("address"); err != nil {
		return err
	} else if ok {
		value = strings.TrimSpace(value)
		if !hostAddressPattern.MatchString(value) {
			return errors.New("address must be a host name or IP address without spaces")
		}
		record["address"] = value
	}
	if value, ok, err := in.integer("port"); err != nil {
		return err
	} else if ok {
		record["port"] = value
	} else if creating {
		record["port"] = defaultPort(protocol)
	}
	if value, ok, err := in.text("username"); err != nil {
		return err
	} else if ok {
		value = strings.TrimSpace(value)
		if len(value) > 256 || strings.ContainsAny(value, "\n\r") {
			return errors.New("username must be one line of at most 256 bytes")
		}
		record["username"] = value
	}
	for _, link := range []struct{ field, kind string }{{"group_id", kindGroup}, {"jump_host_id", kindHost}} {
		value, ok, err := in.reference(link.field)
		if err != nil {
			return err
		}
		if !ok {
			continue
		}
		if value == "" {
			record[link.field] = nil
			continue
		}
		target, err := s.find(link.kind, value, vaultID)
		if err != nil {
			return fmt.Errorf("%s: %w", link.field, err)
		}
		record[link.field] = target.id
	}
	if value, ok, err := in.tags("tags"); err != nil {
		return err
	} else if ok {
		record["tags"] = value
	}
	if value, ok, err := in.boolean("is_favorite"); err != nil {
		return err
	} else if ok {
		record["is_favorite"] = value
	}
	if value, ok, err := in.integer("color"); err != nil {
		return err
	} else if ok {
		if value < 0 || value > 255 {
			return errors.New("color must be between 0 and 255")
		}
		record["color"] = value
	}
	if err := s.applyHostLogin(record, in, vaultID); err != nil {
		return err
	}
	if raw, ok := in["port_forwards"]; ok {
		profiles, err := parsePortForwards(raw)
		if err != nil {
			return err
		}
		if len(profiles) == 0 {
			delete(record, "port_forward_profiles")
		} else {
			record["port_forward_profiles"] = profiles
		}
	}
	return applyHostManifest(record, in, creating)
}

// applyHostLogin sets how the host authenticates: a password or private key
// saved in the host itself, a shared credential, or nothing saved.
func (s *vaultState) applyHostLogin(record map[string]any, in fields, vaultID string) error {
	password, hasPassword, err := in.text("password")
	if err != nil {
		return err
	}
	private, hasPrivate, err := in.text("private_key")
	if err != nil {
		return err
	}
	passphrase, hasPassphrase, err := in.text("passphrase")
	if err != nil {
		return err
	}
	credential, hasCredential, err := in.reference("credential_id")
	if err != nil {
		return err
	}
	clearLogin, _, err := in.boolean("clear_login")
	if err != nil {
		return err
	}
	chosen := 0
	for _, set := range []bool{hasPassword, hasPrivate, hasCredential && credential != "", clearLogin} {
		if set {
			chosen++
		}
	}
	if chosen > 1 {
		return errors.New("give only one of password, private_key, credential_id and clear_login")
	}
	switch {
	case hasPassword:
		if password == "" || len(password) > 65536 {
			return errors.New("password must hold 1 to 65536 bytes")
		}
		if hasPassphrase {
			return errors.New("passphrase belongs to a private_key, not to a password")
		}
		record["login"] = map[string]any{"kind": "password", "password": password}
		record["auth_kind"], record["credential_id"] = "password", nil
	case hasPrivate:
		if err := checkPrivateKey(private); err != nil {
			return err
		}
		login := map[string]any{"kind": "privateKey", "private_key": private}
		if hasPassphrase && passphrase != "" {
			if len(passphrase) > 16384 {
				return errors.New("passphrase is too long")
			}
			login["passphrase"] = passphrase
		}
		record["login"] = login
		record["auth_kind"], record["credential_id"] = "privateKey", nil
	case hasCredential && credential != "":
		target, err := s.find(kindCredential, credential, vaultID)
		if err != nil {
			return fmt.Errorf("credential_id: %w", err)
		}
		delete(record, "login")
		record["credential_id"] = target.id
		record["auth_kind"] = credentialKind(target.data)
	case clearLogin || hasCredential:
		// Nothing saved: the apps ask for the password when connecting.
		delete(record, "login")
		record["credential_id"], record["auth_kind"] = nil, "password"
	case hasPassphrase:
		login, _ := record["login"].(map[string]any)
		if stringField(login, "kind") != "privateKey" {
			return errors.New("passphrase applies to a host that saves its own private key")
		}
		if len(passphrase) > 16384 {
			return errors.New("passphrase is too long")
		}
		if passphrase == "" {
			delete(login, "passphrase")
		} else {
			login["passphrase"] = passphrase
		}
	}
	return nil
}

func credentialKind(credential map[string]any) string {
	if stringField(credential, "kind") == "privateKey" {
		return "privateKey"
	}
	return "password"
}

func checkPrivateKey(private string) error {
	if len(private) == 0 || len(private) > 262144 {
		return errors.New("private_key must hold 1 to 262144 bytes")
	}
	if !strings.Contains(private, "-----BEGIN") || !strings.Contains(private, "PRIVATE KEY-----") {
		return errors.New("private_key must be a PEM or OpenSSH private key (-----BEGIN ... PRIVATE KEY-----)")
	}
	return nil
}

// applyHostManifest writes the Connection Source and the legacy SSH
// algorithm choice, which the apps keep in the host's _manifest.
func applyHostManifest(record map[string]any, in fields, creating bool) error {
	source, hasSource, err := in.reference("connection_source")
	if err != nil {
		return err
	}
	legacy, hasLegacy, err := in.boolean("legacy_ssh_algorithms")
	if err != nil {
		return err
	}
	// Older records without a preference keep their historical default.
	if creating && !hasLegacy && hostSupports(record, "ssh") {
		legacy, hasLegacy = false, true
	}
	if !hasSource && !hasLegacy {
		return nil
	}
	manifest := map[string]any{}
	if current, ok := record["_manifest"].(map[string]any); ok {
		for field, value := range current {
			manifest[field] = value
		}
	}
	// The legacy SSH keys follow the Host's SSH protocol, default or not.
	overSSH := hostSupports(record, "ssh")
	if hasSource {
		delete(manifest, "connection_source")
		delete(manifest, "ssh_connection_mode")
		switch {
		case source == "":
		case source == "local" || source == "server":
			manifest["connection_source"] = source
			if overSSH {
				manifest["ssh_connection_mode"] = map[string]string{"local": "device", "server": "cloud"}[source]
			}
		case strings.HasPrefix(source, "device:") && canonicalUUID(strings.ToLower(source[7:])):
			manifest["connection_source"] = strings.ToLower(source)
			if overSSH {
				manifest["ssh_connection_mode"] = "device"
			}
		default:
			return errors.New(`connection_source must be "local", "server", "device:<device id>" or null`)
		}
	}
	if hasLegacy {
		if !overSSH {
			return errors.New("legacy_ssh_algorithms applies to hosts that offer SSH")
		}
		manifest["ssh_legacy_algorithms"] = legacy
	}
	if len(manifest) == 0 {
		delete(record, "_manifest")
	} else {
		record["_manifest"] = manifest
	}
	return nil
}

func isForwardBindAddress(value string) bool {
	if strings.EqualFold(value, "localhost") {
		return true
	}
	_, err := netip.ParseAddr(value)
	return err == nil && !strings.Contains(value, "%")
}

func isLoopbackAddress(value string) bool {
	if strings.EqualFold(value, "localhost") {
		return true
	}
	address, err := netip.ParseAddr(value)
	return err == nil && address.Unmap().IsLoopback()
}

var forwardDestinationInvalid = regexp.MustCompile(`[\s\x00-\x1f\x7f]`)

// parsePortForwards checks SSH forwarding rules (ssh -L, -R and -D) the way
// the host editor does.
func parsePortForwards(raw any) ([]any, error) {
	list, ok := raw.([]any)
	if !ok {
		return nil, errors.New("port_forwards must be a list")
	}
	if len(list) > maxPortForwards {
		return nil, fmt.Errorf("a host can have at most %d port forwards", maxPortForwards)
	}
	ids, listeners := map[string]bool{}, map[string]bool{}
	profiles := make([]any, 0, len(list))
	for index, item := range list {
		entry, ok := item.(map[string]any)
		if !ok {
			return nil, errors.New("each port forward must be an object")
		}
		in := fields(entry)
		fail := func(text string) ([]any, error) {
			return nil, fmt.Errorf("port_forwards[%d]: %s", index, text)
		}
		for field := range entry {
			switch field {
			case "id", "name", "type", "bind_address", "bind_port", "destination_address", "destination_port", "expose_to_network":
			default:
				return fail("unknown field " + field)
			}
		}
		id, _, err := in.text("id")
		if err != nil {
			return fail(err.Error())
		}
		if id == "" {
			id = newUUID()
		}
		if strings.TrimSpace(id) == "" || len(id) > 128 || ids[id] {
			return fail("id must be unique and at most 128 bytes")
		}
		ids[id] = true
		name, _, err := in.text("name")
		if err != nil {
			return fail(err.Error())
		}
		if strings.TrimSpace(name) == "" || utf8.RuneCountInString(name) > 64 {
			return fail("name must hold 1 to 64 characters")
		}
		kind, _, err := in.text("type")
		if err != nil {
			return fail(err.Error())
		}
		if kind != "local" && kind != "remote" && kind != "dynamic" {
			return fail("type must be local, remote or dynamic")
		}
		bind, hasBind, err := in.text("bind_address")
		if err != nil {
			return fail(err.Error())
		}
		if !hasBind {
			bind = "127.0.0.1"
		}
		expose, _, err := in.boolean("expose_to_network")
		if err != nil {
			return fail(err.Error())
		}
		if !isForwardBindAddress(bind) {
			return fail("bind_address must be localhost or an IP address")
		}
		if !expose && !isLoopbackAddress(bind) {
			return fail("a listener outside loopback needs expose_to_network: true; it opens a path to this network, so ask the user first")
		}
		bindPort, _, err := in.integer("bind_port")
		if err != nil {
			return fail(err.Error())
		}
		if bindPort < 0 || bindPort > 65535 {
			return fail("bind_port must be between 0 and 65535")
		}
		profile := map[string]any{"id": id, "name": name, "type": kind, "bind_address": bind, "bind_port": bindPort}
		destination, hasDestination, err := in.text("destination_address")
		if err != nil {
			return fail(err.Error())
		}
		destinationPort, hasDestinationPort, err := in.integer("destination_port")
		if err != nil {
			return fail(err.Error())
		}
		if kind == "dynamic" {
			if hasDestination || hasDestinationPort {
				return fail("a dynamic forward has no destination")
			}
		} else {
			if destination == "" || destination != strings.TrimSpace(destination) || len(destination) > 253 ||
				forwardDestinationInvalid.MatchString(destination) {
				return fail("destination_address is invalid")
			}
			if destinationPort < 1 || destinationPort > 65535 {
				return fail("destination_port must be between 1 and 65535")
			}
			if kind == "remote" && !expose && !isLoopbackAddress(destination) {
				return fail("a remote forward to another machine needs expose_to_network: true; ask the user first")
			}
			profile["destination_address"], profile["destination_port"] = destination, destinationPort
		}
		if expose {
			profile["expose_to_network"] = true
		}
		if bindPort != 0 {
			address := strings.ToLower(bind)
			if address == "localhost" {
				address = "127.0.0.1"
			}
			side := "device"
			if kind == "remote" {
				side = "remote"
			}
			listener := side + "|" + address + "|" + strconv.Itoa(bindPort)
			if listeners[listener] {
				return fail("two forwards listen on the same address and port")
			}
			listeners[listener] = true
		}
		profiles = append(profiles, profile)
	}
	return profiles, nil
}

// validateHost applies the host editor's rules to the record as it would be
// saved. hostID is the record's own ID.
func (s *vaultState) validateHost(record map[string]any, vaultID, hostID string) error {
	if err := s.validateHostRecord(record, vaultID); err != nil {
		return err
	}
	return s.validateJumpRoutes(record, vaultID, hostID)
}

// validateHostRecord is HostRecord.validate: the default endpoint, then each
// other protocol as a Host of that protocol, plus the links to the group
// and credentials. Jump routes are checked separately.
func (s *vaultState) validateHostRecord(record map[string]any, vaultID string) error {
	if !knownHostProtocol(hostProtocol(record)) {
		return errors.New("protocol must be ssh, rdp, vnc, telnet or adb")
	}
	others, err := hostEndpoints(record)
	if err != nil {
		return err
	}
	if err := s.validateHostEndpoint(record, vaultID); err != nil {
		return err
	}
	for _, endpoint := range others {
		protocol := stringField(endpoint, "protocol")
		view, _ := hostForProtocol(record, protocol)
		if err := s.validateHostEndpoint(view, vaultID); err != nil {
			return fmt.Errorf("%s: %w", protocolLabel(protocol), err)
		}
	}
	if group := stringField(record, "group_id"); group != "" && s.kindIn(vaultID, group) != kindGroup {
		return errors.New("the selected group no longer exists")
	}
	return nil
}

var rdpCertificatePattern = regexp.MustCompile(`^[a-f0-9]{64}$`)

// validateHostEndpoint checks the record's top-level (active) endpoint with
// the rules of its protocol, like HostRecord._validateActive.
func (s *vaultState) validateHostEndpoint(record map[string]any, vaultID string) error {
	protocol := hostProtocol(record)
	if certificate, present := record["rdp_cert_sha256"]; present && certificate != nil {
		if text, ok := certificate.(string); !ok || protocol != "rdp" || !rdpCertificatePattern.MatchString(text) {
			return errors.New("rdp_cert_sha256 belongs to RDP and must be 64 lowercase hex digits")
		}
	}
	if strings.TrimSpace(stringField(record, "name")) == "" {
		return errors.New("name is required")
	}
	if strings.TrimSpace(stringField(record, "address")) == "" {
		return errors.New("address is required")
	}
	if port := recordInt(record, "port", defaultPort(protocol)); port < 1 || port > 65535 {
		return errors.New("port must be between 1 and 65535")
	}
	if protocol == "ssh" && strings.TrimSpace(stringField(record, "username")) == "" {
		return errors.New("username is required for SSH")
	}
	rawLogin, hasLogin := record["login"]
	login, _ := rawLogin.(map[string]any)
	forwards, _ := record["port_forward_profiles"].([]any)
	authKind := stringField(record, "auth_kind")
	if authKind == "" {
		authKind = "password"
	}
	credentialID := stringField(record, "credential_id")
	jumpID := stringField(record, "jump_host_id")
	if protocol == "adb" && (stringField(record, "username") != "" || authKind != "password" || hasLogin || credentialID != "" || len(forwards) > 0) {
		return errors.New("ADB uses per-device authorization, without a username, login, credential or port forwards")
	}
	if protocol == "telnet" && (jumpID != "" || len(forwards) > 0 || authKind != "password" || credentialID != "" || hasLogin) {
		return errors.New("Telnet has no saved login, credential, jump host or port forwards")
	}
	if protocol != "ssh" && (len(forwards) > 0 || authKind != "password" || credentialID != "") {
		return errors.New("RDP and VNC use a password login without a credential or port forwards")
	}
	if hasLogin {
		if err := checkHostLogin(rawLogin); err != nil {
			return err
		}
		if credentialID != "" || authKind != stringField(login, "kind") {
			return errors.New("the saved login and the authentication settings do not match")
		}
	}
	if credentialID != "" && s.kindIn(vaultID, credentialID) != kindCredential {
		return errors.New("the selected credential no longer exists")
	}
	if len(forwards) > maxPortForwards {
		return fmt.Errorf("a host can have at most %d port forwards", maxPortForwards)
	}
	return nil
}

func (s *vaultState) kindIn(vaultID, recordID string) string {
	if record := s.live[vaultID+"/"+recordID]; record != nil {
		return record.kind
	}
	return ""
}

// validateJumpRoutes refuses a jump host chain that loops, is longer than
// the apps follow, or leads to a host that is missing or does not offer
// SSH. Only routes through the edited host are judged.
func (s *vaultState) validateJumpRoutes(edited map[string]any, vaultID, hostID string) error {
	return s.checkJumpRoutes(vaultID, map[string]map[string]any{hostID: edited}, nil)
}

// checkJumpRoutes judges the jump host routes of a Vault as they would be
// once edits replace saved hosts (or add new ones) and the hosts in removed
// are gone. Only routes through an edited host are judged.
func (s *vaultState) checkJumpRoutes(vaultID string, edits map[string]map[string]any, removed map[string]bool) error {
	projected := map[string]map[string]any{}
	for _, host := range s.of(kindHost, vaultID) {
		if !removed[host.id] {
			projected[host.id] = host.data
		}
	}
	for id, data := range edits {
		projected[id] = data
	}
	for _, sourceID := range sortedKeys(projected) {
		current, currentID := projected[sourceID], sourceID
		_, touches := edits[sourceID]
		depth := 0
		seen := map[string]bool{sourceID: true}
		for stringField(current, "jump_host_id") != "" {
			nextID := stringField(current, "jump_host_id")
			if _, edited := edits[nextID]; edited {
				touches = true
			}
			if nextID == currentID && touches {
				return errors.New("a host cannot be its own jump host")
			}
			depth++
			if depth > maxJumpHostHops {
				if touches {
					return fmt.Errorf("a jump host chain supports up to %d hops", maxJumpHostHops)
				}
				break
			}
			if seen[nextID] {
				if touches {
					return errors.New("the jump host chain cannot form a loop")
				}
				break
			}
			seen[nextID] = true
			next, ok := projected[nextID]
			if !ok {
				if touches {
					return errors.New("the selected jump host no longer exists")
				}
				break
			}
			// Routes go through the jump host's SSH protocol.
			if !hostSupports(next, "ssh") && touches {
				return errors.New("a jump host must offer SSH")
			}
			current, currentID = next, nextID
		}
	}
	return nil
}

// hostView describes a host without any secret.
func (s *vaultState) hostView(record *vaultRecord) map[string]any {
	data := record.data
	view := map[string]any{
		"id": record.key(), "vault_id": record.vaultID, "record_id": record.id, "revision_id": record.revision,
		"name": data["name"], "address": data["address"], "port": data["port"],
		"protocol": hostProtocol(data), "username": data["username"],
		"tags": orEmptyList(data["tags"]), "is_favorite": data["is_favorite"] == true,
		"color": recordInt(data, "color", 0),
	}
	if group := stringField(data, "group_id"); group != "" {
		view["group_id"] = group
		if found := s.live[record.vaultID+"/"+group]; found != nil {
			view["group"] = found.label()
		}
	}
	if jump := stringField(data, "jump_host_id"); jump != "" {
		view["jump_host_id"] = jump
		if found := s.live[record.vaultID+"/"+jump]; found != nil {
			view["jump_host"] = found.label()
		}
	}
	view["auth"] = s.hostAuth(record.vaultID, data)
	if forwards, ok := data["port_forward_profiles"].([]any); ok && len(forwards) > 0 {
		view["port_forwards"] = forwards
	}
	// Every protocol the Host offers at its address, the default first,
	// each with its own port, user and saved login (never the secret).
	view["default_protocol"] = hostProtocol(data)
	protocols := hostProtocolSummaries(data)
	for _, summary := range protocols {
		protocol := summary["protocol"].(string)
		if endpoint, ok := hostForProtocol(data, protocol); ok {
			summary["auth"] = s.hostAuth(record.vaultID, endpoint)
			if forwards, ok := endpoint["port_forward_profiles"].([]any); ok && len(forwards) > 0 {
				summary["port_forwards"] = len(forwards)
			}
		}
	}
	view["protocols"] = protocols
	if _, err := hostEndpoints(data); err != nil {
		view["endpoints_error"] = err.Error()
	}
	if manifest, ok := data["_manifest"].(map[string]any); ok {
		if source := stringField(manifest, "connection_source"); source != "" {
			view["connection_source"] = source
		}
		if legacy, ok := manifest["ssh_legacy_algorithms"].(bool); ok {
			view["legacy_ssh_algorithms"] = legacy
		}
		if attachments, ok := manifest["attachments"].([]any); ok && len(attachments) > 0 {
			view["attachments"] = len(attachments)
		}
	}
	return view
}

// hostAuth says how a Host's top-level endpoint logs in, without secrets.
func (s *vaultState) hostAuth(vaultID string, data map[string]any) map[string]any {
	auth := map[string]any{"saved": "none"}
	if login, ok := data["login"].(map[string]any); ok {
		auth = map[string]any{"saved": "host", "kind": stringField(login, "kind"),
			"has_password": stringField(login, "password") != "", "has_private_key": stringField(login, "private_key") != "",
			"has_passphrase": stringField(login, "passphrase") != ""}
	} else if credential := stringField(data, "credential_id"); credential != "" {
		auth = map[string]any{"saved": "credential", "credential_id": credential}
		if found := s.live[vaultID+"/"+credential]; found != nil {
			auth["credential"], auth["kind"] = found.label(), credentialKind(found.data)
		}
	} else if group := s.live[vaultID+"/"+stringField(data, "group_id")]; group != nil &&
		stringField(group.data, "default_credential_id") != "" {
		auth = map[string]any{"saved": "group_default_credential", "credential_id": stringField(group.data, "default_credential_id")}
	}
	return auth
}

func orEmptyList(value any) any {
	if list, ok := value.([]any); ok {
		return list
	}
	if list, ok := value.([]string); ok {
		return list
	}
	return []any{}
}

func (s *vaultState) createHost(ctx context.Context, in fields) (map[string]any, error) {
	for _, required := range []string{"name", "address"} {
		if !in.has(required) {
			return nil, fmt.Errorf("%s is required", required)
		}
	}
	record := map[string]any{"type": kindHost, "username": "", "group_id": nil, "credential_id": nil,
		"jump_host_id": nil, "auth_kind": "password", "color": 0, "tags": []string{}, "is_favorite": false}
	var vault string
	result, err := s.create(ctx, in, record, func(vaultID, id string) error {
		vault = vaultID
		if err := s.applyHost(record, in, vaultID, true); err != nil {
			return err
		}
		return s.validateHost(record, vaultID, id)
	})
	if err != nil {
		return nil, err
	}
	// One machine is meant to be one Host: name the Hosts already saved at
	// this address so the agent can fold the new protocol into one of them.
	var same []map[string]any
	for _, other := range s.sameAddressHosts(vault, record) {
		same = append(same, map[string]any{"id": other.key(), "name": other.label(), "protocols": hostProtocols(other.data)})
	}
	if len(same) > 0 {
		result["same_address_hosts"] = same
		result["hint"] = "Hosts at this address already exist. One machine is usually one Host with several protocols: " +
			"host_merge {host: <one of them>} folds this Host into it (when its protocol is new there), " +
			"or delete this one and add the protocol with host_protocol_set."
	}
	return result, nil
}

// sameAddressHosts lists the other live Hosts of a Vault at the address of
// record, ports ignored, by name.
func (s *vaultState) sameAddressHosts(vaultID string, record map[string]any) []*vaultRecord {
	var found []*vaultRecord
	for _, other := range s.of(kindHost, vaultID) {
		if other.id != stringField(record, "id") && sameHostAddress(record, other.data) {
			found = append(found, other)
		}
	}
	sort.SliceStable(found, func(i, j int) bool { return found[i].label() < found[j].label() })
	return found
}

func (s *vaultState) updateHost(ctx context.Context, in fields) (map[string]any, error) {
	return s.update(ctx, in, kindHost, "host", func(host *vaultRecord, record map[string]any) error {
		if err := s.applyHost(record, in, host.vaultID, false); err != nil {
			return err
		}
		return s.validateHost(record, host.vaultID, host.id)
	})
}

func (s *vaultState) deleteHost(ctx context.Context, in fields) (map[string]any, error) {
	host, err := s.named(in, kindHost, "host")
	if err != nil {
		return nil, err
	}
	var dependants []string
	for _, other := range s.of(kindHost, host.vaultID) {
		if other.id != host.id && stringField(other.data, "jump_host_id") == host.id {
			dependants = append(dependants, other.label())
		}
	}
	if len(dependants) > 0 {
		return nil, fmt.Errorf("%d host(s) use this host as their jump host (%s); change them first", len(dependants), strings.Join(dependants, ", "))
	}
	result, err := s.remove(ctx, host)
	if err != nil {
		return nil, err
	}
	// This terminal's copy of the host's keys goes with it.
	forgetLocalHostCopies(host.id)
	return result, nil
}

// named resolves the record a tool call names in one of its fields.
func (s *vaultState) named(in fields, kind, field string) (*vaultRecord, error) {
	reference, _, err := in.text(field)
	if err != nil {
		return nil, err
	}
	return s.find(kind, reference, "")
}

// create saves record as a new record of its type. prepare fills it in and
// checks it once its Vault and ID are known.
func (s *vaultState) create(ctx context.Context, in fields, record map[string]any,
	prepare func(vaultID, id string) error) (map[string]any, error) {
	vaultID, _, err := in.text("vault_id")
	if err != nil {
		return nil, err
	}
	vault, err := s.writableVault(vaultID)
	if err != nil {
		return nil, err
	}
	id := newUUID()
	record["id"] = id
	if err = prepare(vault.ID, id); err != nil {
		return nil, err
	}
	revision, err := s.commit(ctx, vault.ID, id, "", "create", record)
	if err != nil {
		return nil, err
	}
	created := &vaultRecord{vaultID: vault.ID, id: id, revision: revision, kind: stringField(record, "type"), data: record}
	s.live[created.key()] = created
	return s.view(created), nil
}

// update saves a changed copy of the record the call names in field.
// change edits and checks the copy; current is the record as it is saved.
func (s *vaultState) update(ctx context.Context, in fields, kind, field string,
	change func(current *vaultRecord, record map[string]any) error) (map[string]any, error) {
	current, err := s.named(in, kind, field)
	if err != nil {
		return nil, err
	}
	record := copyRecord(current.data)
	if err = change(current, record); err != nil {
		return nil, err
	}
	revision, err := s.commit(ctx, current.vaultID, current.id, current.revision, "update", record)
	if err != nil {
		return nil, err
	}
	current.data, current.revision = record, revision
	return s.view(current), nil
}

// remove writes the tombstone the apps write: the record moves to the
// recycle bin, from where it can be restored until the server purges it.
func (s *vaultState) remove(ctx context.Context, record *vaultRecord) (map[string]any, error) {
	tombstone := map[string]any{"id": record.id, "type": record.kind, "deleted": true}
	revision, err := s.commit(ctx, record.vaultID, record.id, record.revision, "delete", tombstone)
	if err != nil {
		return nil, err
	}
	delete(s.live, record.key())
	return map[string]any{"deleted": true, "id": record.key(), "type": record.kind, "name": record.label(),
		"deleted_revision_id": revision,
		"note":                "Moved to the recycle bin; record_restore brings it back until the server purges it."}, nil
}

// copyRecord deep-copies decoded JSON.
func copyRecord(value map[string]any) map[string]any {
	return copyJSON(value).(map[string]any)
}

func copyJSON(value any) any {
	switch typed := value.(type) {
	case map[string]any:
		result := make(map[string]any, len(typed))
		for field, item := range typed {
			result[field] = copyJSON(item)
		}
		return result
	case []any:
		result := make([]any, len(typed))
		for i, item := range typed {
			result[i] = copyJSON(item)
		}
		return result
	}
	return value
}

// ---- groups ---------------------------------------------------------------

func (s *vaultState) groupView(record *vaultRecord) map[string]any {
	view := map[string]any{"id": record.key(), "vault_id": record.vaultID, "record_id": record.id,
		"revision_id": record.revision, "name": record.data["name"], "color": recordInt(record.data, "color", 0)}
	if parent := stringField(record.data, "parent_id"); parent != "" {
		view["parent_id"] = parent
	}
	if credential := stringField(record.data, "default_credential_id"); credential != "" {
		view["default_credential_id"] = credential
	}
	hosts := 0
	for _, host := range s.of(kindHost, record.vaultID) {
		if stringField(host.data, "group_id") == record.id {
			hosts++
		}
	}
	view["host_count"] = hosts
	return view
}

func (s *vaultState) applyGroup(record map[string]any, in fields, vaultID, groupID string) error {
	if value, ok, err := in.text("name"); err != nil {
		return err
	} else if ok {
		if record["name"], err = oneLine("name", value, 256); err != nil {
			return err
		}
	}
	if value, ok, err := in.integer("color"); err != nil {
		return err
	} else if ok {
		if value < 0 || value > 255 {
			return errors.New("color must be between 0 and 255")
		}
		record["color"] = value
	}
	if value, ok, err := in.reference("parent_id"); err != nil {
		return err
	} else if ok {
		record["parent_id"] = nil
		if value != "" {
			parent, err := s.find(kindGroup, value, vaultID)
			if err != nil {
				return fmt.Errorf("parent_id: %w", err)
			}
			record["parent_id"] = parent.id
		}
	}
	if value, ok, err := in.reference("default_credential_id"); err != nil {
		return err
	} else if ok {
		delete(record, "default_credential_id")
		if value != "" {
			credential, err := s.find(kindCredential, value, vaultID)
			if err != nil {
				return fmt.Errorf("default_credential_id: %w", err)
			}
			record["default_credential_id"] = credential.id
		}
	}
	if strings.TrimSpace(stringField(record, "name")) == "" {
		return errors.New("name is required")
	}
	// A group may not end up inside itself.
	seen := map[string]bool{groupID: true}
	for parent := stringField(record, "parent_id"); parent != ""; {
		if seen[parent] {
			return errors.New("a group cannot be placed inside itself")
		}
		seen[parent] = true
		next := s.live[vaultID+"/"+parent]
		if next == nil || next.kind != kindGroup {
			return errors.New("the parent group no longer exists")
		}
		parent = stringField(next.data, "parent_id")
	}
	return nil
}

func (s *vaultState) createGroup(ctx context.Context, in fields) (map[string]any, error) {
	record := map[string]any{"type": kindGroup, "name": "", "color": 0, "parent_id": nil}
	return s.create(ctx, in, record, func(vaultID, id string) error {
		return s.applyGroup(record, in, vaultID, id)
	})
}

func (s *vaultState) updateGroup(ctx context.Context, in fields) (map[string]any, error) {
	return s.update(ctx, in, kindGroup, "group", func(group *vaultRecord, record map[string]any) error {
		return s.applyGroup(record, in, group.vaultID, group.id)
	})
}

func (s *vaultState) deleteGroup(ctx context.Context, in fields) (map[string]any, error) {
	group, err := s.named(in, kindGroup, "group")
	if err != nil {
		return nil, err
	}
	hosts, children := 0, 0
	for _, host := range s.of(kindHost, group.vaultID) {
		if stringField(host.data, "group_id") == group.id {
			hosts++
		}
	}
	for _, other := range s.of(kindGroup, group.vaultID) {
		if other.id != group.id && stringField(other.data, "parent_id") == group.id {
			children++
		}
	}
	if hosts > 0 || children > 0 {
		return nil, fmt.Errorf("this group still holds %d host(s) and %d group(s); move or delete them first", hosts, children)
	}
	return s.remove(ctx, group)
}

// ---- credentials ----------------------------------------------------------

func (s *vaultState) credentialView(record *vaultRecord) map[string]any {
	data := record.data
	view := map[string]any{"id": record.key(), "vault_id": record.vaultID, "record_id": record.id,
		"revision_id": record.revision, "name": data["name"], "username": data["username"],
		"kind": credentialKind(data), "has_password": stringField(data, "secret") != "",
		"has_private_key": stringField(data, "private_key") != "", "has_passphrase": stringField(data, "passphrase") != "",
		"has_certificate": stringField(data, "certificate") != ""}
	if fingerprint := stringField(data, "fingerprint"); fingerprint != "" {
		view["fingerprint"] = fingerprint
	}
	view["used_by"] = len(s.credentialUsers(record))
	return view
}

// credentialUsers names the hosts and groups that point at a credential.
func (s *vaultState) credentialUsers(credential *vaultRecord) []string {
	var users []string
	for _, host := range s.of(kindHost, credential.vaultID) {
		endpoints, _ := hostEndpointList(host.data)
		for _, endpoint := range endpoints {
			if stringField(endpoint, "credential_id") == credential.id {
				users = append(users, "host "+host.label())
				break
			}
		}
	}
	for _, group := range s.of(kindGroup, credential.vaultID) {
		if stringField(group.data, "default_credential_id") == credential.id {
			users = append(users, "group "+group.label())
		}
	}
	return users
}

func applyCredential(record map[string]any, in fields) error {
	if value, ok, err := in.text("name"); err != nil {
		return err
	} else if ok {
		if record["name"], err = oneLine("name", value, 256); err != nil {
			return err
		}
	}
	if value, ok, err := in.text("username"); err != nil {
		return err
	} else if ok {
		value = strings.TrimSpace(value)
		if len(value) > 256 || strings.ContainsAny(value, "\n\r") {
			return errors.New("username must be one line of at most 256 bytes")
		}
		record["username"] = value
	}
	password, hasPassword, err := in.text("password")
	if err != nil {
		return err
	}
	private, hasPrivate, err := in.text("private_key")
	if err != nil {
		return err
	}
	passphrase, hasPassphrase, err := in.text("passphrase")
	if err != nil {
		return err
	}
	certificate, hasCertificate, err := in.text("certificate")
	if err != nil {
		return err
	}
	if hasPassword && hasPrivate {
		return errors.New("give either password or private_key")
	}
	switch {
	case hasPassword:
		if password == "" || len(password) > 65536 {
			return errors.New("password must hold 1 to 65536 bytes")
		}
		if hasPassphrase || hasCertificate {
			return errors.New("passphrase and certificate belong to a private_key")
		}
		record["kind"], record["secret"] = "password", password
		for _, field := range []string{"private_key", "passphrase", "fingerprint", "certificate"} {
			delete(record, field)
		}
	case hasPrivate:
		if err := checkPrivateKey(private); err != nil {
			return err
		}
		record["kind"], record["private_key"] = "privateKey", private
		// The old key's fingerprint and certificate do not describe this one.
		for _, field := range []string{"secret", "passphrase", "fingerprint", "certificate"} {
			delete(record, field)
		}
	}
	if !hasPassword && (hasPassphrase || hasCertificate) && credentialKind(record) != "privateKey" {
		return errors.New("passphrase and certificate apply to a private key credential")
	}
	if hasPassphrase && !hasPassword {
		if len(passphrase) > 16384 {
			return errors.New("passphrase is too long")
		}
		if passphrase == "" {
			delete(record, "passphrase")
		} else {
			record["passphrase"] = passphrase
		}
	}
	if hasCertificate && !hasPassword {
		certificate = strings.TrimSpace(certificate)
		if certificate == "" {
			delete(record, "certificate")
		} else {
			if _, _, _, _, err := ssh.ParseAuthorizedKey([]byte(certificate)); err != nil || !strings.Contains(strings.Fields(certificate)[0], "-cert-v01@openssh.com") {
				return errors.New("certificate must be one OpenSSH user certificate line (*-cert.pub)")
			}
			record["certificate"] = certificate
		}
	}
	if strings.TrimSpace(stringField(record, "name")) == "" {
		return errors.New("name is required")
	}
	if credentialKind(record) == "password" && stringField(record, "secret") == "" {
		return errors.New("a credential needs a password or a private_key")
	}
	if credentialKind(record) == "privateKey" && stringField(record, "private_key") == "" {
		return errors.New("a credential needs a password or a private_key")
	}
	return nil
}

func (s *vaultState) createCredential(ctx context.Context, in fields) (map[string]any, error) {
	record := map[string]any{"type": kindCredential, "name": "", "username": "", "kind": "password"}
	return s.create(ctx, in, record, func(string, string) error { return applyCredential(record, in) })
}

func (s *vaultState) updateCredential(ctx context.Context, in fields) (map[string]any, error) {
	return s.update(ctx, in, kindCredential, "credential", func(credential *vaultRecord, record map[string]any) error {
		if err := applyCredential(record, in); err != nil {
			return err
		}
		if users := s.credentialUsers(credential); len(users) > 0 && credentialKind(record) != credentialKind(credential.data) {
			return fmt.Errorf("%d host(s) or group(s) use this credential, so it cannot switch between password and private key; create a new credential and point them at it", len(users))
		}
		return nil
	})
}

func (s *vaultState) deleteCredential(ctx context.Context, in fields) (map[string]any, error) {
	credential, err := s.named(in, kindCredential, "credential")
	if err != nil {
		return nil, err
	}
	if users := s.credentialUsers(credential); len(users) > 0 {
		sort.Strings(users)
		if len(users) > 10 {
			users = append(users[:10], "…")
		}
		return nil, fmt.Errorf("this credential is still used by %s; change them first", strings.Join(users, ", "))
	}
	return s.remove(ctx, credential)
}

// ---- snippets -------------------------------------------------------------

func snippetView(record *vaultRecord) map[string]any {
	data := record.data
	view := map[string]any{"id": record.key(), "vault_id": record.vaultID, "record_id": record.id,
		"revision_id": record.revision, "title": data["title"], "body": data["body"],
		"shell": stringField(data, "shell_kind"), "tags": orEmptyList(data["tags"])}
	if mode := stringField(data, "execution_mode"); mode != "" {
		view["execution_mode"] = mode
	}
	return view
}

var shellKindPattern = regexp.MustCompile(`^[A-Za-z0-9._+-]{1,32}$`)

func applySnippet(record map[string]any, in fields) error {
	if value, ok, err := in.text("title"); err != nil {
		return err
	} else if ok {
		if record["title"], err = oneLine("title", value, 256); err != nil {
			return err
		}
	}
	if value, ok, err := in.text("body"); err != nil {
		return err
	} else if ok {
		if len(value) > 256*1024 {
			return errors.New("body is larger than 256 KiB")
		}
		record["body"] = value
	}
	if value, ok, err := in.text("shell"); err != nil {
		return err
	} else if ok {
		if !shellKindPattern.MatchString(value) {
			return errors.New(`shell must be a short name such as "bash" or "powershell"`)
		}
		record["shell_kind"] = value
	}
	if value, ok, err := in.tags("tags"); err != nil {
		return err
	} else if ok {
		record["tags"] = value
	}
	if strings.TrimSpace(stringField(record, "title")) == "" {
		return errors.New("title is required")
	}
	return nil
}

func (s *vaultState) createSnippet(ctx context.Context, in fields) (map[string]any, error) {
	record := map[string]any{"type": kindSnippet, "title": "", "body": "", "shell_kind": "bash", "tags": []string{}}
	return s.create(ctx, in, record, func(string, string) error { return applySnippet(record, in) })
}

func (s *vaultState) updateSnippet(ctx context.Context, in fields) (map[string]any, error) {
	return s.update(ctx, in, kindSnippet, "snippet", func(_ *vaultRecord, record map[string]any) error {
		return applySnippet(record, in)
	})
}

func (s *vaultState) deleteSnippet(ctx context.Context, in fields) (map[string]any, error) {
	snippet, err := s.named(in, kindSnippet, "snippet")
	if err != nil {
		return nil, err
	}
	return s.remove(ctx, snippet)
}

// ---- known host keys ------------------------------------------------------

func knownHostView(record *vaultRecord) map[string]any {
	data := record.data
	view := map[string]any{"id": record.key(), "vault_id": record.vaultID, "record_id": record.id,
		"revision_id": record.revision, "host": data["host"], "port": data["port"],
		"algorithm": data["algorithm"], "fingerprint": data["fingerprint"], "state": data["state"],
		"approved_at": data["approved_at"]}
	if revoked := stringField(data, "revoked_at"); revoked != "" {
		view["revoked_at"] = revoked
	}
	return view
}

var dnsLabelPattern = regexp.MustCompile(`^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$`)
var digitsAndDots = regexp.MustCompile(`^[0-9.]+$`)

// canonicalKnownHost writes a host the way knownHost records store it: a
// lowercase DNS name without the final dot, or an IP address in its
// canonical text form without a zone.
func canonicalKnownHost(input string) (string, error) {
	host := input
	if strings.HasPrefix(host, "[") && strings.HasSuffix(host, "]") {
		host = host[1 : len(host)-1]
	}
	if host == "" || strings.ContainsAny(host, " \t\r\n%") {
		return "", errors.New("the host address cannot hold spaces or an IPv6 zone")
	}
	if address, err := netip.ParseAddr(host); err == nil {
		if address.Is4In6() {
			return "", errors.New("write an IPv4-mapped address as plain IPv4")
		}
		return address.String(), nil
	}
	if strings.Contains(host, ":") || digitsAndDots.MatchString(host) {
		return "", errors.New("the host address is not a valid IP address")
	}
	host = strings.TrimSuffix(host, ".")
	if host == "" || len(host) > 253 {
		return "", errors.New("the host name is invalid")
	}
	for _, label := range strings.Split(host, ".") {
		if !dnsLabelPattern.MatchString(label) {
			return "", errors.New("the host name is invalid (an internationalized name must be written in punycode)")
		}
	}
	return strings.ToLower(host), nil
}

var uuidV4Pattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)
var fingerprintPattern = regexp.MustCompile(`^SHA256:[A-Za-z0-9+/]{43}$`)

// recordTimestamp is the UTC form the apps require in knownHost records.
func recordTimestamp(now time.Time) string {
	return now.UTC().Format("2006-01-02T15:04:05.000Z")
}

// offeredHostKeys lists the keys a host shows now, and those an earlier
// login of this terminal recorded for it.
var offeredHostKeys = func(ctx context.Context, host *vaultRecord, self string) []ssh.PublicKey {
	var keys []ssh.PublicKey
	// Host keys belong to the Host's SSH protocol, default or not.
	view, ok := hostForProtocol(host.data, "ssh")
	if !ok {
		return nil
	}
	address, port := stringField(view, "address"), recordInt(view, "port", 22)
	if source, _ := hostConnectionSource(host.data, self); source == sourceLocal {
		if scanned, err := scanHostKeys(ctx, address, port, nil); err == nil {
			for _, line := range parseKnownHostLines(scanned) {
				keys = append(keys, line.key)
			}
		}
	}
	if dir, err := accountDir(); err == nil {
		cached, _ := os.ReadFile(filepath.Join(dir, "ssh", host.id, "known_hosts"))
		for _, line := range parseKnownHostLines(cached) {
			keys = append(keys, line.key)
		}
	}
	return keys
}

func (s *vaultState) selfDevice() string {
	if s.session.Access == nil {
		return ""
	}
	return s.session.Access.Device["device_id"]
}

// trustKnownHost saves a host key as trusted for every device of the Vault.
// The caller names the fingerprint; the key must be one the host offers.
func (s *vaultState) trustKnownHost(ctx context.Context, in fields) (map[string]any, error) {
	reference, _, err := in.text("host")
	if err != nil {
		return nil, err
	}
	fingerprint, _, err := in.text("fingerprint")
	if err != nil {
		return nil, err
	}
	fingerprint = strings.TrimSpace(fingerprint)
	if !fingerprintPattern.MatchString(fingerprint) {
		return nil, errors.New(`fingerprint must be the OpenSSH form "SHA256:…" (43 base64 characters)`)
	}
	host, err := s.find(kindHost, reference, "")
	if err != nil {
		return nil, err
	}
	view, ok := hostForProtocol(host.data, "ssh")
	if !ok {
		return nil, errors.New("host keys belong to SSH; this host does not offer SSH")
	}
	device := s.selfDevice()
	if !uuidV4Pattern.MatchString(device) {
		return nil, errors.New("this terminal's device identity cannot sign host key decisions; confirm the key in an Atermius app")
	}
	address, err := canonicalKnownHost(stringField(host.data, "address"))
	if err != nil {
		return nil, err
	}
	port := recordInt(view, "port", 22)
	for _, known := range s.of(kindKnownHost, host.vaultID) {
		if stringField(known.data, "host") != address || recordInt(known.data, "port", 0) != port ||
			stringField(known.data, "fingerprint") != fingerprint {
			continue
		}
		switch stringField(known.data, "state") {
		case "trusted":
			view := knownHostView(known)
			view["already_trusted"] = true
			return view, nil
		case "revoked":
			return nil, errors.New("this key was revoked in Atermius; only the user can approve it again, in an Atermius app")
		}
	}
	var algorithm string
	var offered []string
	for _, key := range offeredHostKeys(ctx, host, device) {
		print := ssh.FingerprintSHA256(key)
		offered = append(offered, key.Type()+" "+print)
		if print == fingerprint {
			algorithm = key.Type()
		}
	}
	if algorithm == "" {
		if len(offered) == 0 {
			return nil, errors.New("could not read the host's public keys; log in to it once with ssh_login, then retry")
		}
		sort.Strings(offered)
		return nil, fmt.Errorf("the host does not offer a key with that fingerprint; it offers %s", strings.Join(uniqueStrings(offered), ", "))
	}
	id := newUUID()
	record := map[string]any{"id": id, "type": kindKnownHost, "host": address, "port": port,
		"algorithm": algorithm, "fingerprint": fingerprint, "state": "trusted",
		"approval_source": "out_of_band_fingerprint", "approved_by_device_id": device,
		"approved_at": recordTimestamp(time.Now()), "revoked_by_device_id": nil, "revoked_at": nil}
	revision, err := s.commit(ctx, host.vaultID, id, "", "create", record)
	if err != nil {
		return nil, err
	}
	created := &vaultRecord{vaultID: host.vaultID, id: id, revision: revision, kind: kindKnownHost, data: record}
	s.live[created.key()] = created
	return knownHostView(created), nil
}

func uniqueStrings(sorted []string) []string {
	var result []string
	for _, value := range sorted {
		if len(result) == 0 || result[len(result)-1] != value {
			result = append(result, value)
		}
	}
	return result
}

// revokeKnownHost marks a trusted host key as revoked: no device accepts it
// again until the user re-approves it in an app.
func (s *vaultState) revokeKnownHost(ctx context.Context, in fields) (map[string]any, error) {
	reference, _, err := in.text("known_host")
	if err != nil {
		return nil, err
	}
	var known *vaultRecord
	for _, candidate := range s.of(kindKnownHost, "") {
		if candidate.key() == reference || candidate.id == reference {
			known = candidate
		}
	}
	if known == nil {
		return nil, errors.New("no known host key has that ID; list them with vault_records {type: \"knownHost\"}")
	}
	if stringField(known.data, "state") != "trusted" {
		return nil, errors.New("this key is already revoked")
	}
	device := s.selfDevice()
	if !uuidV4Pattern.MatchString(device) {
		return nil, errors.New("this terminal's device identity cannot sign host key decisions; revoke the key in an Atermius app")
	}
	record := copyRecord(known.data)
	record["state"], record["revoked_by_device_id"], record["revoked_at"] = "revoked", device, recordTimestamp(time.Now())
	revision, err := s.commit(ctx, known.vaultID, known.id, known.revision, "update", record)
	if err != nil {
		return nil, err
	}
	known.data, known.revision = record, revision
	return knownHostView(known), nil
}

// ---- recycle bin ----------------------------------------------------------

// previousRevision fetches and verifies the revision a tombstone replaced.
func (s *vaultState) previousRevision(ctx context.Context, tombstone *vaultRecord) (map[string]any, error) {
	if !canonicalUUID(tombstone.base) {
		return nil, errors.New("the deleted record has no earlier version")
	}
	var detail struct {
		RecordID string         `json:"record_id"`
		Envelope map[string]any `json:"envelope"`
	}
	path := "/api/v1/vaults/" + url.PathEscape(tombstone.vaultID) + "/revisions/" + url.PathEscape(tombstone.base)
	if err := cloudJSON(ctx, s.session, "GET", path, nil, &detail); err != nil {
		var refused *cloudError
		if errors.As(err, &refused) && (refused.Status == 404 || refused.Status == 410) {
			return nil, errors.New("the server no longer keeps the version before the deletion")
		}
		return nil, err
	}
	header, _ := detail.Envelope["header"].(map[string]any)
	if detail.RecordID != tombstone.id || stringField(header, "record_id") != tombstone.id ||
		stringField(header, "revision_id") != tombstone.base || stringField(header, "vault_id") != tombstone.vaultID ||
		stringField(header, "operation") == "delete" {
		return nil, errors.New("the earlier version the server returned does not belong to this record")
	}
	key := s.session.Access.vaultKey(tombstone.vaultID, fmt.Sprint(header["key_epoch"]), fmt.Sprint(header["membership_version"]))
	if len(key) != 32 {
		return nil, errors.New("the terminal is missing the Vault key of the earlier version")
	}
	defer clear(key)
	plain, err := decryptCloudPlaintext(s.session.Access, key, detail.Envelope, s.authors[stringField(header, "device_id")])
	if err != nil {
		return nil, err
	}
	defer clear(plain)
	return decodeRecordJSON(plain)
}

// recycleBin lists deleted records of the kinds these tools edit.
func (s *vaultState) recycleBin(ctx context.Context, vaultID string, limit int) []map[string]any {
	var rows []map[string]any
	for _, tombstone := range s.bin {
		if vaultID != "" && tombstone.vaultID != vaultID {
			continue
		}
		if tombstone.data != nil && !editableKind(tombstone.kind) {
			continue
		}
		if len(rows) >= limit {
			break
		}
		row := map[string]any{"id": tombstone.key(), "vault_id": tombstone.vaultID, "record_id": tombstone.id,
			"type": tombstone.kind, "deleted_revision_id": tombstone.revision}
		if previous, err := s.previousRevision(ctx, tombstone); err == nil {
			restored := &vaultRecord{vaultID: tombstone.vaultID, id: tombstone.id, kind: stringField(previous, "type"), data: previous}
			row["type"], row["name"] = restored.kind, restored.label()
			if restored.kind == kindHost {
				row["address"] = previous["address"]
			}
		} else {
			row["restorable"], row["reason"] = false, err.Error()
		}
		rows = append(rows, row)
	}
	return rows
}

func editableKind(kind string) bool {
	for _, known := range editableKinds {
		if kind == known {
			return true
		}
	}
	return false
}

// restore brings a deleted record back as it was before its deletion.
func (s *vaultState) restore(ctx context.Context, in fields) (map[string]any, error) {
	reference, _, err := in.text("record")
	if err != nil {
		return nil, err
	}
	var tombstone *vaultRecord
	for _, candidate := range s.bin {
		if candidate.key() == reference || candidate.id == reference {
			tombstone = candidate
		}
	}
	if tombstone == nil {
		return nil, errors.New("the recycle bin holds no record with that ID; see recycle_bin_list")
	}
	previous, err := s.previousRevision(ctx, tombstone)
	if err != nil {
		return nil, err
	}
	kind := stringField(previous, "type")
	if !editableKind(kind) || (tombstone.kind != "" && tombstone.kind != kind) {
		return nil, errors.New("this record can only be restored in an Atermius app")
	}
	// Links to records deleted since then would leave it broken.
	missing := func(field, wanted string) error {
		if id := stringField(previous, field); id != "" && s.kindIn(tombstone.vaultID, id) != wanted {
			return fmt.Errorf("the %s this %s pointed to (%s) no longer exists; restore that first", wanted, kind, field)
		}
		return nil
	}
	var links []struct{ field, kind string }
	switch kind {
	case kindHost:
		links = []struct{ field, kind string }{{"group_id", kindGroup}, {"credential_id", kindCredential}, {"jump_host_id", kindHost}}
	case kindGroup:
		links = []struct{ field, kind string }{{"parent_id", kindGroup}, {"default_credential_id", kindCredential}}
	}
	for _, link := range links {
		if err := missing(link.field, link.kind); err != nil {
			return nil, err
		}
	}
	if kind == kindHost {
		// Each protocol of a multi-protocol Host may use its own credential.
		endpoints, _ := hostEndpointList(previous)
		for _, endpoint := range endpoints {
			if id := stringField(endpoint, "credential_id"); id != "" && s.kindIn(tombstone.vaultID, id) != kindCredential {
				return nil, fmt.Errorf("the credential this host's %s login pointed to no longer exists; restore that first",
					protocolLabel(stringField(endpoint, "protocol")))
			}
		}
	}
	revision, err := s.commit(ctx, tombstone.vaultID, tombstone.id, tombstone.revision, "restore", previous)
	if err != nil {
		return nil, err
	}
	restored := &vaultRecord{vaultID: tombstone.vaultID, id: tombstone.id, revision: revision, kind: kind, data: previous}
	s.live[restored.key()] = restored
	return s.view(restored), nil
}

// view describes any editable record without secrets.
func (s *vaultState) view(record *vaultRecord) map[string]any {
	switch record.kind {
	case kindHost:
		return s.hostView(record)
	case kindGroup:
		return s.groupView(record)
	case kindCredential:
		return s.credentialView(record)
	case kindSnippet:
		return snippetView(record)
	case kindKnownHost:
		return knownHostView(record)
	}
	return map[string]any{"id": record.key(), "type": record.kind}
}

// viewMatches reports whether a record view mentions the query.
func viewMatches(view map[string]any, query string) bool {
	if query == "" {
		return true
	}
	query = strings.ToLower(query)
	for _, field := range []string{"name", "title", "address", "username", "host", "fingerprint", "group", "id"} {
		if text, ok := view[field].(string); ok && strings.Contains(strings.ToLower(text), query) {
			return true
		}
	}
	switch tags := view["tags"].(type) {
	case []any:
		for _, tag := range tags {
			if text, ok := tag.(string); ok && strings.Contains(strings.ToLower(text), query) {
				return true
			}
		}
	case []string:
		for _, tag := range tags {
			if strings.Contains(strings.ToLower(tag), query) {
				return true
			}
		}
	}
	return false
}
