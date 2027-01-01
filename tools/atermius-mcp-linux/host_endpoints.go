package main

import (
	"errors"
	"fmt"
	"sort"
	"strings"
	"unicode/utf8"
)

// Multi-protocol Hosts (docs/MULTI-PROTOCOL-HOSTS.md).
//
// A saved Host is one machine. Its top-level connection fields (protocol,
// port, username, credential_id, login, auth_kind, rdp_cert_sha256,
// port_forward_profiles) are its default endpoint, exactly as older clients
// read a single-protocol Host. The other protocols it offers at the same
// address are listed in "endpoints", one entry per protocol, never the
// top-level protocol, sorted ssh, rdp, vnc, telnet, adb. These helpers mirror the
// app's HostRecord (forProtocol, withEndpoint, withoutProtocol,
// withDefaultProtocol) on the decoded record maps.

// hostProtocolOrder is the order endpoints are stored and promoted in.
var hostProtocolOrder = []string{"ssh", "rdp", "vnc", "telnet", "adb"}

func protocolRank(protocol string) int {
	for index, known := range hostProtocolOrder {
		if known == protocol {
			return index
		}
	}
	return len(hostProtocolOrder)
}

func knownHostProtocol(protocol string) bool {
	return protocolRank(protocol) < len(hostProtocolOrder)
}

func protocolLabel(protocol string) string {
	switch protocol {
	case "ssh", "rdp", "vnc", "adb":
		return strings.ToUpper(protocol)
	case "telnet":
		return "Telnet"
	}
	return protocol
}

// endpointKeys are the only keys an entry of "endpoints" may hold.
var endpointKeys = map[string]bool{
	"protocol": true, "port": true, "username": true, "credential_id": true, "login": true,
	"auth_kind": true, "rdp_cert_sha256": true, "port_forward_profiles": true,
}

// hostEndpoints parses a stored Host's "endpoints" the way the apps do: a
// list of fewer entries than there are protocols, each an object with only
// endpoint keys, a known protocol other than the top-level one and never
// repeated. The result is sorted in protocol order; absent or null is none.
func hostEndpoints(record map[string]any) ([]map[string]any, error) {
	raw, present := record["endpoints"]
	if !present || raw == nil {
		return nil, nil
	}
	list, ok := raw.([]any)
	if !ok || len(list) >= len(hostProtocolOrder) {
		return nil, errors.New("the host's protocol list (endpoints) is invalid")
	}
	seen := map[string]bool{hostProtocol(record): true}
	endpoints := make([]map[string]any, 0, len(list))
	for _, item := range list {
		endpoint, err := checkStoredEndpoint(item)
		if err != nil {
			return nil, err
		}
		protocol := stringField(endpoint, "protocol")
		if seen[protocol] {
			return nil, fmt.Errorf("the host's protocol list (endpoints) repeats %s", protocolLabel(protocol))
		}
		seen[protocol] = true
		endpoints = append(endpoints, endpoint)
	}
	sortEndpoints(endpoints)
	return endpoints, nil
}

func sortEndpoints(endpoints []map[string]any) {
	sort.SliceStable(endpoints, func(i, j int) bool {
		return protocolRank(stringField(endpoints[i], "protocol")) < protocolRank(stringField(endpoints[j], "protocol"))
	})
}

// checkStoredEndpoint applies HostEndpoint.fromJson's checks to one entry.
func checkStoredEndpoint(raw any) (map[string]any, error) {
	endpoint, ok := raw.(map[string]any)
	invalid := errors.New("an entry of the host's protocol list (endpoints) is invalid")
	if !ok {
		return nil, invalid
	}
	for key := range endpoint {
		if !endpointKeys[key] {
			return nil, fmt.Errorf("the host's protocol list (endpoints) holds an unknown field %q", key)
		}
	}
	protocol, ok := endpoint["protocol"].(string)
	if !ok || !knownHostProtocol(protocol) {
		return nil, invalid
	}
	if port, present := endpoint["port"]; present && port != nil {
		if _, ok := asInt(port); !ok {
			return nil, invalid
		}
	}
	for _, key := range []string{"username", "credential_id", "rdp_cert_sha256"} {
		if value, present := endpoint[key]; present && value != nil {
			if _, ok := value.(string); !ok {
				return nil, invalid
			}
		}
	}
	if kind, present := endpoint["auth_kind"]; present && kind != nil && kind != "password" && kind != "privateKey" {
		return nil, invalid
	}
	if login, present := endpoint["login"]; present {
		if err := checkHostLogin(login); err != nil {
			return nil, fmt.Errorf("%s: %w", protocolLabel(protocol), err)
		}
	}
	if err := checkStoredForwards(endpoint["port_forward_profiles"]); err != nil {
		return nil, fmt.Errorf("%s: %w", protocolLabel(protocol), err)
	}
	return endpoint, nil
}

// checkHostLogin applies HostLogin.fromJson and HostLogin.validate: a
// password, or a private key with an optional passphrase and certificate.
func checkHostLogin(raw any) error {
	login, ok := raw.(map[string]any)
	invalid := errors.New("the saved login is invalid")
	if !ok {
		return invalid
	}
	for key := range login {
		switch key {
		case "kind", "password", "private_key", "passphrase", "certificate":
		default:
			return invalid
		}
	}
	// A null field counts as absent.
	values := map[string]string{}
	for _, key := range []string{"password", "private_key", "passphrase", "certificate"} {
		value, present := login[key]
		if !present || value == nil {
			continue
		}
		text, ok := value.(string)
		if !ok {
			return invalid
		}
		values[key] = text
	}
	valid := func(value string, limit int, empty bool) bool {
		return (empty || value != "") && !strings.ContainsRune(value, 0) && len(value) <= limit && utf8.ValidString(value)
	}
	password, hasPassword := values["password"]
	private, hasPrivate := values["private_key"]
	passphrase, hasPassphrase := values["passphrase"]
	certificate, hasCertificate := values["certificate"]
	switch login["kind"] {
	case "password":
		if !hasPassword || !valid(password, 65536, false) || hasPrivate || hasPassphrase || hasCertificate {
			return errors.New("the saved login needs a valid password")
		}
	case "privateKey":
		if !hasPrivate || !valid(private, 262144, false) || hasPassword ||
			(hasPassphrase && !valid(passphrase, 16384, true)) ||
			(hasCertificate && !valid(certificate, 32768, false)) {
			return errors.New("the saved login needs a valid private key")
		}
	default:
		return invalid
	}
	return nil
}

// checkStoredForwards checks saved forwarding rules the way the apps read
// them: at most maxPortForwards objects that each pass the editor's rules.
func checkStoredForwards(raw any) error {
	if raw == nil {
		return nil
	}
	list, ok := raw.([]any)
	if !ok || len(list) > maxPortForwards {
		return errors.New("the saved port forwards are invalid")
	}
	known := []string{"id", "name", "type", "bind_address", "bind_port", "destination_address", "destination_port", "expose_to_network"}
	input := make([]any, 0, len(list))
	for _, item := range list {
		profile, ok := item.(map[string]any)
		if !ok {
			return errors.New("the saved port forwards are invalid")
		}
		if id, _ := profile["id"].(string); strings.TrimSpace(id) == "" {
			return errors.New("a saved port forward has no ID")
		}
		// Unknown and null fields are ignored, as the apps do.
		filtered := map[string]any{}
		for _, key := range known {
			if value, present := profile[key]; present && value != nil {
				filtered[key] = value
			}
		}
		input = append(input, filtered)
	}
	if _, err := parsePortForwards(input); err != nil {
		return fmt.Errorf("the saved port forwards are invalid: %w", err)
	}
	return nil
}

// activeEndpoint is the default (top-level) endpoint of a record, written
// the way HostEndpoint.toJson writes an entry of "endpoints".
func activeEndpoint(record map[string]any) map[string]any {
	protocol := hostProtocol(record)
	endpoint := map[string]any{"protocol": protocol, "port": recordInt(record, "port", defaultPort(protocol)),
		"username": stringField(record, "username")}
	if id, ok := record["credential_id"].(string); ok {
		endpoint["credential_id"] = id
	}
	if login, ok := record["login"].(map[string]any); ok {
		endpoint["login"] = copyRecord(login)
	}
	endpoint["auth_kind"] = "password"
	if kind := stringField(record, "auth_kind"); kind != "" {
		endpoint["auth_kind"] = kind
	}
	if certificate, ok := record["rdp_cert_sha256"].(string); ok {
		endpoint["rdp_cert_sha256"] = certificate
	}
	if forwards, ok := record["port_forward_profiles"].([]any); ok && len(forwards) > 0 {
		endpoint["port_forward_profiles"] = copyJSON(forwards)
	}
	return endpoint
}

// setActiveEndpoint writes endpoint into the record's top-level fields, the
// way HostRecord.toJson writes them.
func setActiveEndpoint(record, endpoint map[string]any) {
	protocol := stringField(endpoint, "protocol")
	if protocol == "ssh" {
		delete(record, "protocol")
	} else {
		record["protocol"] = protocol
	}
	if port, ok := asInt(endpoint["port"]); ok {
		record["port"] = port
	} else {
		record["port"] = defaultPort(protocol)
	}
	record["username"] = stringField(endpoint, "username")
	if id, ok := endpoint["credential_id"].(string); ok {
		record["credential_id"] = id
	} else {
		record["credential_id"] = nil
	}
	if login, ok := endpoint["login"].(map[string]any); ok {
		record["login"] = copyRecord(login)
	} else {
		delete(record, "login")
	}
	record["auth_kind"] = "password"
	if kind := stringField(endpoint, "auth_kind"); kind != "" {
		record["auth_kind"] = kind
	}
	if certificate, ok := endpoint["rdp_cert_sha256"].(string); ok {
		record["rdp_cert_sha256"] = certificate
	} else {
		delete(record, "rdp_cert_sha256")
	}
	if forwards, ok := endpoint["port_forward_profiles"].([]any); ok && len(forwards) > 0 {
		record["port_forward_profiles"] = copyJSON(forwards)
	} else {
		delete(record, "port_forward_profiles")
	}
}

// setOtherEndpoints stores the non-default endpoints in protocol order; a
// single-protocol Host has no "endpoints" key at all.
func setOtherEndpoints(record map[string]any, endpoints []map[string]any) {
	if len(endpoints) == 0 {
		delete(record, "endpoints")
		return
	}
	sorted := append([]map[string]any(nil), endpoints...)
	sortEndpoints(sorted)
	list := make([]any, len(sorted))
	for i, endpoint := range sorted {
		list[i] = endpoint
	}
	record["endpoints"] = list
}

// hostEndpointList lists every endpoint, the default first, then the others
// in protocol order. When "endpoints" cannot be read it returns the default
// alone together with the error.
func hostEndpointList(record map[string]any) ([]map[string]any, error) {
	others, err := hostEndpoints(record)
	return append([]map[string]any{activeEndpoint(record)}, others...), err
}

// hostProtocols lists the protocols a Host offers, the default first.
func hostProtocols(record map[string]any) []string {
	endpoints, _ := hostEndpointList(record)
	protocols := make([]string, len(endpoints))
	for i, endpoint := range endpoints {
		protocols[i] = stringField(endpoint, "protocol")
	}
	return protocols
}

// hostSupports reports whether a Host offers protocol, as its default or
// in "endpoints".
func hostSupports(record map[string]any, protocol string) bool {
	for _, offered := range hostProtocols(record) {
		if offered == protocol {
			return true
		}
	}
	return false
}

// hostForProtocol is HostRecord.forProtocol: a copy of the Host whose
// top-level fields are protocol's endpoint and whose "endpoints" hold the
// others. ok is false when the Host does not offer protocol.
func hostForProtocol(record map[string]any, protocol string) (map[string]any, bool) {
	view := copyRecord(record)
	if hostProtocol(record) == protocol {
		return view, true
	}
	others, err := hostEndpoints(record)
	if err != nil {
		return nil, false
	}
	var chosen map[string]any
	rest := []map[string]any{activeEndpoint(record)}
	for _, endpoint := range others {
		if stringField(endpoint, "protocol") == protocol {
			chosen = endpoint
		} else {
			rest = append(rest, copyRecord(endpoint))
		}
	}
	if chosen == nil {
		return nil, false
	}
	setActiveEndpoint(view, chosen)
	setOtherEndpoints(view, rest)
	return view, true
}

// hostWithEndpoint is HostRecord.withEndpoint: adds endpoint, or replaces
// the Host's endpoint of its protocol. The default stays.
func hostWithEndpoint(record, endpoint map[string]any) error {
	protocol := stringField(endpoint, "protocol")
	if protocol == hostProtocol(record) {
		setActiveEndpoint(record, endpoint)
		return nil
	}
	others, err := hostEndpoints(record)
	if err != nil {
		return err
	}
	kept := []map[string]any{endpoint}
	for _, other := range others {
		if stringField(other, "protocol") != protocol {
			kept = append(kept, other)
		}
	}
	setOtherEndpoints(record, kept)
	return nil
}

// hostWithDefault is HostRecord.withDefaultProtocol: protocol's endpoint
// moves to the top level and the previous default into "endpoints".
func hostWithDefault(record map[string]any, protocol string) error {
	if hostProtocol(record) == protocol {
		return nil
	}
	view, ok := hostForProtocol(record, protocol)
	if !ok {
		return fmt.Errorf("the host does not offer %s", protocolLabel(protocol))
	}
	for key := range record {
		delete(record, key)
	}
	for key, value := range view {
		record[key] = value
	}
	return nil
}

// hostWithout is HostRecord.withoutProtocol: removing the default promotes
// the first remaining protocol in ssh, rdp, vnc, telnet, adb order. A Host keeps
// at least one protocol.
func hostWithout(record map[string]any, protocol string) error {
	others, err := hostEndpoints(record)
	if err != nil {
		return err
	}
	if !hostSupports(record, protocol) {
		return fmt.Errorf("the host does not offer %s", protocolLabel(protocol))
	}
	if len(others) == 0 {
		return errors.New("a host needs at least one protocol; delete the host with host_delete instead")
	}
	if protocol != hostProtocol(record) {
		var kept []map[string]any
		for _, other := range others {
			if stringField(other, "protocol") != protocol {
				kept = append(kept, other)
			}
		}
		setOtherEndpoints(record, kept)
		return nil
	}
	setActiveEndpoint(record, others[0])
	setOtherEndpoints(record, others[1:])
	return nil
}

// hostAddressIdentity is the app's hostAddressIdentity: two Hosts are the
// same machine when these are equal, whatever their ports.
func hostAddressIdentity(address string) string {
	value := strings.ToLower(strings.TrimSpace(address))
	if strings.HasPrefix(value, "[") && strings.HasSuffix(value, "]") {
		value = value[1 : len(value)-1]
	}
	for strings.HasSuffix(value, ".") && len(value) > 1 {
		value = value[:len(value)-1]
	}
	return value
}

// sameHostAddress is HostRecord.sameAddressAs.
func sameHostAddress(a, b map[string]any) bool {
	identity := hostAddressIdentity(stringField(a, "address"))
	return identity != "" && identity == hostAddressIdentity(stringField(b, "address"))
}

// hostProtocolSummaries describes each protocol of a Host without a login:
// protocol, port and user name, the default first.
func hostProtocolSummaries(record map[string]any) []map[string]any {
	endpoints, _ := hostEndpointList(record)
	summaries := make([]map[string]any, len(endpoints))
	for i, endpoint := range endpoints {
		protocol := stringField(endpoint, "protocol")
		summaries[i] = map[string]any{"protocol": protocol, "port": recordInt(endpoint, "port", defaultPort(protocol)),
			"username": stringField(endpoint, "username")}
	}
	return summaries
}
