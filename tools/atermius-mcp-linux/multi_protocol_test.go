package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"reflect"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"golang.org/x/crypto/ssh"
)

// Multi-protocol Hosts (docs/MULTI-PROTOCOL-HOSTS.md): one saved Host per
// machine, its default protocol at the top level and the others in
// "endpoints".

func multiHost(endpoints ...any) map[string]any {
	record := map[string]any{"id": "h", "type": "host", "name": "ws", "address": "10.0.0.5", "port": json.Number("22"),
		"username": "root", "group_id": nil, "credential_id": nil, "jump_host_id": nil, "auth_kind": "password",
		"login": map[string]any{"kind": "password", "password": "ssh-pw"}, "color": json.Number("0"),
		"tags": []any{}, "is_favorite": false}
	if len(endpoints) > 0 {
		record["endpoints"] = endpoints
	}
	return record
}

func endpointProtocols(record map[string]any) []string {
	var protocols []string
	list, _ := record["endpoints"].([]any)
	for _, item := range list {
		protocols = append(protocols, stringField(item.(map[string]any), "protocol"))
	}
	return protocols
}

func TestHostEndpointsParse(t *testing.T) {
	rdp := map[string]any{"protocol": "rdp", "port": json.Number("3390"), "username": "Administrator", "auth_kind": "password",
		"login": map[string]any{"kind": "password", "password": "rdp-pw"}}
	vnc := map[string]any{"protocol": "vnc", "port": float64(5901), "username": "", "auth_kind": "password"}
	parsed, err := hostEndpoints(multiHost(vnc, rdp))
	if err != nil || len(parsed) != 2 || parsed[0]["protocol"] != "rdp" || parsed[1]["protocol"] != "vnc" {
		t.Fatalf("parsed %v %v", parsed, err)
	}
	if got := hostProtocols(multiHost(vnc, rdp)); !reflect.DeepEqual(got, []string{"ssh", "rdp", "vnc"}) {
		t.Fatalf("protocols %v", got)
	}
	none := multiHost()
	if parsed, err := hostEndpoints(none); err != nil || parsed != nil {
		t.Fatalf("a single-protocol Host: %v %v", parsed, err)
	}
	none["endpoints"] = nil
	if parsed, err := hostEndpoints(none); err != nil || parsed != nil {
		t.Fatalf("null endpoints: %v %v", parsed, err)
	}
	nulls := map[string]any{"protocol": "vnc", "port": nil, "username": nil, "credential_id": nil, "auth_kind": nil, "rdp_cert_sha256": nil}
	if _, err := hostEndpoints(multiHost(nulls)); err != nil {
		t.Fatalf("null fields are absent fields: %v", err)
	}
	telnet := map[string]any{"protocol": "telnet"}
	for name, endpoints := range map[string]any{
		"not a list":              "rdp",
		"the top-level protocol":  []any{map[string]any{"protocol": "ssh"}},
		"a repeated protocol":     []any{rdp, map[string]any{"protocol": "rdp"}},
		"an unknown key":          []any{map[string]any{"protocol": "rdp", "password": "x"}},
		"an unknown protocol":     []any{map[string]any{"protocol": "spice"}},
		"no protocol":             []any{map[string]any{"port": float64(1)}},
		"too many entries":        []any{rdp, vnc, telnet, map[string]any{"protocol": "rdp"}},
		"a fractional port":       []any{map[string]any{"protocol": "rdp", "port": 3389.5}},
		"a text port":             []any{map[string]any{"protocol": "rdp", "port": "3389"}},
		"an unknown auth kind":    []any{map[string]any{"protocol": "rdp", "auth_kind": "token"}},
		"a numeric user name":     []any{map[string]any{"protocol": "rdp", "username": float64(5)}},
		"a login without secret":  []any{map[string]any{"protocol": "rdp", "login": map[string]any{"kind": "password"}}},
		"a null login":            []any{map[string]any{"protocol": "rdp", "login": nil}},
		"a login with two secret": []any{map[string]any{"protocol": "rdp", "login": map[string]any{"kind": "password", "password": "a", "private_key": "b"}}},
		"not an object":           []any{"rdp"},
	} {
		record := multiHost()
		record["endpoints"] = endpoints
		if _, err := hostEndpoints(record); err == nil {
			t.Errorf("%s was accepted", name)
		}
		if hostSupports(record, "rdp") || !reflect.DeepEqual(hostProtocols(record), []string{"ssh"}) {
			t.Errorf("%s: an unreadable list still offers protocols: %v", name, hostProtocols(record))
		}
	}
	// Saved forwarding rules follow the editor's rules.
	open := multiHost(map[string]any{"protocol": "rdp"})
	open["endpoints"] = []any{map[string]any{"protocol": "ssh", "username": "root", "port_forward_profiles": []any{
		map[string]any{"id": "f", "name": "socks", "type": "dynamic", "bind_address": "0.0.0.0", "bind_port": float64(1080)}}}}
	open["protocol"] = "rdp"
	if _, err := hostEndpoints(open); err == nil {
		t.Error("a saved listener outside loopback without expose_to_network was accepted")
	}
	open["endpoints"].([]any)[0].(map[string]any)["port_forward_profiles"].([]any)[0].(map[string]any)["expose_to_network"] = true
	if _, err := hostEndpoints(open); err != nil {
		t.Errorf("an exposed listener: %v", err)
	}
}

func TestHostProtocolViewsAndChanges(t *testing.T) {
	rdp := map[string]any{"protocol": "rdp", "port": json.Number("3390"), "username": "Administrator", "auth_kind": "password",
		"login": map[string]any{"kind": "password", "password": "rdp-pw"}}
	vnc := map[string]any{"protocol": "vnc", "port": json.Number("5900"), "username": "", "auth_kind": "password"}
	record := multiHost(vnc, rdp)
	before := toJSON(record)

	view, ok := hostForProtocol(record, "rdp")
	if !ok || view["protocol"] != "rdp" || view["port"] != 3390 || view["username"] != "Administrator" ||
		view["login"].(map[string]any)["password"] != "rdp-pw" || view["id"] != "h" || view["credential_id"] != nil {
		t.Fatalf("RDP view: %v", view)
	}
	if got := endpointProtocols(view); !reflect.DeepEqual(got, []string{"ssh", "vnc"}) {
		t.Fatalf("view's other protocols: %v", got)
	}
	ssh := view["endpoints"].([]any)[0].(map[string]any)
	if ssh["port"] != 22 || ssh["username"] != "root" || ssh["login"].(map[string]any)["password"] != "ssh-pw" || ssh["auth_kind"] != "password" {
		t.Fatalf("the default inside the view: %v", ssh)
	}
	if _, has := ssh["credential_id"]; has {
		t.Fatalf("an endpoint without a credential writes none: %v", ssh)
	}
	if toJSON(record) != before {
		t.Fatal("a view changed the record it came from")
	}
	if _, ok := hostForProtocol(record, "telnet"); ok {
		t.Fatal("a view of a protocol the Host does not offer")
	}
	summaries := toJSON(hostProtocolSummaries(record))
	if summaries != `[{"port":22,"protocol":"ssh","username":"root"},{"port":3390,"protocol":"rdp","username":"Administrator"},{"port":5900,"protocol":"vnc","username":""}]` {
		t.Fatalf("summaries %s", summaries)
	}

	// make_default: VNC becomes the top level, SSH and RDP the others.
	switched := copyRecord(record)
	if err := hostWithDefault(switched, "vnc"); err != nil {
		t.Fatal(err)
	}
	if switched["protocol"] != "vnc" || switched["port"] != 5900 || switched["login"] != nil ||
		!reflect.DeepEqual(hostProtocols(switched), []string{"vnc", "ssh", "rdp"}) {
		t.Fatalf("VNC default: %v", switched)
	}
	if _, has := switched["login"]; has {
		t.Fatal("VNC took over SSH's login")
	}
	// Removing the default promotes the first remaining protocol in the
	// order ssh, rdp, vnc, telnet.
	if err := hostWithout(switched, "vnc"); err != nil {
		t.Fatal(err)
	}
	if _, has := switched["protocol"]; has || switched["username"] != "root" || switched["port"] != 22 ||
		!reflect.DeepEqual(endpointProtocols(switched), []string{"rdp"}) {
		t.Fatalf("after removing VNC: %v", switched)
	}
	if err := hostWithout(switched, "rdp"); err != nil {
		t.Fatal(err)
	}
	if _, has := switched["endpoints"]; has {
		t.Fatal("a single-protocol Host keeps an endpoints key")
	}
	if err := hostWithout(switched, "ssh"); err == nil || !strings.Contains(err.Error(), "at least one protocol") {
		t.Fatalf("removing the last protocol: %v", err)
	}
	rdpFirst := multiHost(map[string]any{"protocol": "telnet"}, map[string]any{"protocol": "vnc"})
	rdpFirst["protocol"] = "rdp"
	delete(rdpFirst, "login")
	if err := hostWithout(rdpFirst, "rdp"); err != nil || rdpFirst["protocol"] != "vnc" ||
		!reflect.DeepEqual(endpointProtocols(rdpFirst), []string{"telnet"}) {
		t.Fatalf("VNC is promoted before Telnet: %v %v", rdpFirst, err)
	}

	// withEndpoint replaces a protocol's endpoint and keeps the order.
	changed := copyRecord(record)
	if err := hostWithEndpoint(changed, map[string]any{"protocol": "telnet", "port": 2323, "username": "", "auth_kind": "password"}); err != nil {
		t.Fatal(err)
	}
	if err := hostWithEndpoint(changed, map[string]any{"protocol": "rdp", "port": 3389, "username": "admin", "auth_kind": "password"}); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(endpointProtocols(changed), []string{"rdp", "vnc", "telnet"}) ||
		changed["endpoints"].([]any)[0].(map[string]any)["username"] != "admin" {
		t.Fatalf("withEndpoint: %v", changed["endpoints"])
	}
	// The top-level endpoint written back unchanged is the same JSON.
	single := multiHost()
	saved, _ := canonicalCloud(single)
	setActiveEndpoint(single, activeEndpoint(single))
	again, _ := canonicalCloud(single)
	if string(saved) != string(again) {
		t.Fatalf("round trip changed a single-protocol Host:\n%s\n%s", saved, again)
	}
}

func TestHostAddressIdentity(t *testing.T) {
	for input, want := range map[string]string{
		" DB.Example.COM. ": "db.example.com", "[2001:DB8::1]": "2001:db8::1", "10.0.0.5..": "10.0.0.5",
		".": ".", "": "", "[]": "",
	} {
		if got := hostAddressIdentity(input); got != want {
			t.Errorf("%q: got %q, want %q", input, got, want)
		}
	}
	if !sameHostAddress(map[string]any{"address": "10.0.0.5"}, map[string]any{"address": "10.0.0.5."}) ||
		sameHostAddress(map[string]any{"address": ""}, map[string]any{"address": " "}) ||
		sameHostAddress(map[string]any{"address": "10.0.0.5"}, map[string]any{"address": "10.0.0.50"}) {
		t.Fatal("address identity")
	}
}

func TestHostLoginAndCompatibilityDefaults(t *testing.T) {
	for _, tc := range []struct {
		creating bool
		input    fields
		want     any
	}{
		{true, fields{}, false},
		{true, fields{"legacy_ssh_algorithms": true}, true},
		{false, fields{}, nil},
	} {
		host := multiHost()
		if err := applyHostManifest(host, tc.input, tc.creating); err != nil {
			t.Fatal(err)
		}
		manifest, _ := host["_manifest"].(map[string]any)
		if got := manifest["ssh_legacy_algorithms"]; got != tc.want {
			t.Errorf("legacy flag = %v, want %v", got, tc.want)
		}
	}
	if err := checkHostLogin(map[string]any{"kind": "privateKey", "private_key": "key", "certificate": "user cert"}); err != nil {
		t.Fatal(err)
	}
	if err := checkHostLogin(map[string]any{"kind": "password", "password": "pw", "certificate": "user cert"}); err == nil {
		t.Fatal("password login accepted a certificate")
	}
}

func TestValidateMultiProtocolHost(t *testing.T) {
	state := &vaultState{live: map[string]*vaultRecord{}, vaults: map[string]vaultInfo{}}
	const certificate = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	rdpDefault := func(endpoints ...any) map[string]any {
		record := multiHost(endpoints...)
		record["protocol"], record["port"], record["username"] = "rdp", 3389, "Administrator"
		record["login"] = map[string]any{"kind": "password", "password": "rdp-pw"}
		return record
	}
	sshEndpoint := func(extra map[string]any) map[string]any {
		endpoint := map[string]any{"protocol": "ssh", "port": 22, "username": "root", "auth_kind": "password"}
		for key, value := range extra {
			endpoint[key] = value
		}
		return endpoint
	}
	with := func(record map[string]any, key string, value any) map[string]any {
		record[key] = value
		return record
	}
	forwards := []any{map[string]any{"id": "f", "name": "socks", "type": "dynamic", "bind_address": "127.0.0.1", "bind_port": 1080}}
	valid := map[string]map[string]any{
		"SSH with RDP":                multiHost(map[string]any{"protocol": "rdp", "port": 3389, "username": "", "auth_kind": "password"}),
		"RDP with forwards on SSH":    rdpDefault(sshEndpoint(map[string]any{"port_forward_profiles": forwards})),
		"RDP certificate":             multiHost(map[string]any{"protocol": "rdp", "rdp_cert_sha256": certificate}),
		"RDP through a jump host":     with(rdpDefault(sshEndpoint(nil)), "jump_host_id", "j"),
		"SSH endpoint with a private": rdpDefault(sshEndpoint(map[string]any{"auth_kind": "privateKey", "login": map[string]any{"kind": "privateKey", "private_key": "k", "passphrase": ""}})),
	}
	for name, record := range valid {
		if err := state.validateHostRecord(record, testVault); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	invalid := map[string]struct {
		record map[string]any
		want   string
	}{
		"SSH without a user":       {rdpDefault(sshEndpoint(map[string]any{"username": " "})), "SSH: username"},
		"a certificate on VNC":     {multiHost(map[string]any{"protocol": "vnc", "rdp_cert_sha256": certificate}), "VNC: rdp_cert_sha256"},
		"a short RDP certificate":  {multiHost(map[string]any{"protocol": "rdp", "rdp_cert_sha256": "abc"}), "RDP: rdp_cert_sha256"},
		"an upper-case cert":       {multiHost(map[string]any{"protocol": "rdp", "rdp_cert_sha256": strings.ToUpper(certificate)}), "rdp_cert_sha256"},
		"a Telnet login":           {multiHost(map[string]any{"protocol": "telnet", "login": map[string]any{"kind": "password", "password": "x"}}), "Telnet: Telnet"},
		"Telnet behind a jump":     {with(multiHost(map[string]any{"protocol": "telnet"}), "jump_host_id", "j"), "Telnet: Telnet"},
		"an RDP credential":        {multiHost(map[string]any{"protocol": "rdp", "credential_id": "c"}), "RDP: RDP and VNC"},
		"RDP forwards":             {multiHost(map[string]any{"protocol": "rdp", "port_forward_profiles": forwards}), "RDP: RDP and VNC"},
		"port 0":                   {multiHost(map[string]any{"protocol": "vnc", "port": 0}), "VNC: port"},
		"port 65536":               {multiHost(map[string]any{"protocol": "vnc", "port": 65536}), "VNC: port"},
		"a login of another kind":  {rdpDefault(sshEndpoint(map[string]any{"auth_kind": "privateKey", "login": map[string]any{"kind": "password", "password": "x"}})), "SSH: the saved login"},
		"a missing credential":     {rdpDefault(sshEndpoint(map[string]any{"credential_id": "gone"})), "SSH: the selected credential"},
		"an unknown default":       {with(multiHost(), "protocol", "spice"), "protocol must be"},
		"an unreadable list":       {multiHost(map[string]any{"protocol": "ssh"}), "endpoints"},
		"an RDP default with keys": {with(rdpDefault(), "auth_kind", "privateKey"), "RDP and VNC"},
	}
	for name, c := range invalid {
		if err := state.validateHostRecord(c.record, testVault); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v (want %q)", name, err, c.want)
		}
	}
}

// Adding, changing, switching and removing protocols of a saved Host.
func TestVaultHostProtocols(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	created := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "ws", "address": "10.0.0.5", "username": "root", "password": "ssh-secret"})
	})
	id := created["record_id"].(string)
	if created["default_protocol"] != "ssh" || len(created["protocols"].([]map[string]any)) != 1 || created["same_address_hosts"] != nil {
		t.Fatalf("created %v", created)
	}

	set := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "ws", "protocol": "rdp", "port": float64(3390), "username": "Administrator", "password": "rdp-secret"})
	})
	if strings.Contains(toJSON(set), "secret") || set["protocol_added"] != true || set["default_protocol"] != "ssh" {
		t.Fatalf("set %s", toJSON(set))
	}
	protocols := set["protocols"].([]map[string]any)
	if len(protocols) != 2 || protocols[1]["protocol"] != "rdp" || protocols[1]["port"] != 3390 ||
		protocols[1]["username"] != "Administrator" || protocols[1]["auth"].(map[string]any)["has_password"] != true {
		t.Fatalf("protocols %v", protocols)
	}
	saved := fake.plain(id)
	want := `[{"auth_kind":"password","login":{"kind":"password","password":"rdp-secret"},"port":3390,"protocol":"rdp","username":"Administrator"}]`
	if _, has := saved["protocol"]; has || toJSON(saved["endpoints"]) != want || saved["login"].(map[string]any)["password"] != "ssh-secret" {
		t.Fatalf("stored %v", saved)
	}

	// host_update changes the default protocol and keeps the others.
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "ws", "name": "workstation", "password": "ssh-2", "tags": []any{"lab"}})
	})
	updated := fake.plain(id)
	if toJSON(updated["endpoints"]) != want || updated["login"].(map[string]any)["password"] != "ssh-2" || updated["name"] != "workstation" {
		t.Fatalf("host_update lost or changed the endpoints: %v", updated)
	}
	for protocol, hint := range map[string]string{"rdp": "make_default", "vnc": "host_protocol_set"} {
		if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
			return s.updateHost(ctx, fields{"host": "workstation", "protocol": protocol})
		}); err == nil || !strings.Contains(err.Error(), hint) || !strings.Contains(err.Error(), "host_protocol_set") {
			t.Errorf("host_update protocol %s: %v", protocol, err)
		}
	}
	const pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n"
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "rdp", "private_key": pem})
	}); err == nil || !strings.Contains(err.Error(), "RDP") {
		t.Fatalf("a key login for RDP: %v", err)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "rdp"})
	}); err == nil || !strings.Contains(err.Error(), "nothing to change") {
		t.Fatalf("an empty change: %v", err)
	}

	// SSH is already offered: this changes it rather than adding another.
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "ssh", "port": float64(2222)})
	})
	if again := fake.plain(id); again["port"] != float64(2222) || again["login"].(map[string]any)["password"] != "ssh-2" ||
		toJSON(again["endpoints"]) != want {
		t.Fatalf("changing SSH: %v", again)
	}

	// make_default: RDP to the top level, SSH (with its login) to endpoints.
	switched := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "rdp", "make_default": true})
	})
	stored := fake.plain(id)
	if stored["protocol"] != "rdp" || stored["port"] != float64(3390) || stored["username"] != "Administrator" ||
		stored["login"].(map[string]any)["password"] != "rdp-secret" || switched["default_protocol"] != "rdp" ||
		toJSON(stored["endpoints"]) != `[{"auth_kind":"password","login":{"kind":"password","password":"ssh-2"},"port":2222,"protocol":"ssh","username":"root"}]` {
		t.Fatalf("RDP default: %v", stored)
	}

	// A credential on the SSH protocol counts although SSH is not the default.
	credential := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createCredential(ctx, fields{"name": "ops", "username": "ops", "password": "cred"})
	})
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "ssh", "credential": "ops"})
	})
	ssh := fake.plain(id)["endpoints"].([]any)[0].(map[string]any)
	if ssh["credential_id"] != credential["record_id"] || ssh["login"] != nil {
		t.Fatalf("SSH credential: %v", ssh)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.deleteCredential(ctx, fields{"credential": "ops"})
	}); err == nil || !strings.Contains(err.Error(), "host workstation") {
		t.Fatalf("deleting a credential an SSH endpoint uses: %v", err)
	}

	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "vnc"})
	})
	if got := endpointProtocols(fake.plain(id)); !reflect.DeepEqual(got, []string{"ssh", "vnc"}) {
		t.Fatalf("endpoints in protocol order: %v", got)
	}
	// Removing the default promotes SSH, the first remaining protocol.
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.removeHostProtocol(ctx, fields{"host": "workstation", "protocol": "rdp"})
	})
	stored = fake.plain(id)
	if _, has := stored["protocol"]; has || stored["credential_id"] != credential["record_id"] || stored["port"] != float64(2222) ||
		!reflect.DeepEqual(endpointProtocols(stored), []string{"vnc"}) {
		t.Fatalf("after removing RDP: %v", stored)
	}
	if _, has := stored["login"]; has {
		t.Fatal("RDP's login stayed behind")
	}

	// A Jump Host is used through its SSH protocol.
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.createHost(ctx, fields{"name": "bastion", "address": "10.0.0.9", "protocol": "rdp"})
	})
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "workstation", "jump_host_id": "bastion"})
	}); err == nil || !strings.Contains(err.Error(), "must offer SSH") {
		t.Fatalf("an RDP-only jump host: %v", err)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "bastion", "protocol": "ssh", "username": "ops"})
	})
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.updateHost(ctx, fields{"host": "workstation", "jump_host_id": "bastion"})
	})
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.removeHostProtocol(ctx, fields{"host": "bastion", "protocol": "ssh"})
	}); err == nil || !strings.Contains(err.Error(), "must offer SSH") {
		t.Fatalf("removing SSH from a jump host in use: %v", err)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.setHostProtocol(ctx, fields{"host": "workstation", "protocol": "telnet"})
	}); err == nil || !strings.Contains(err.Error(), "Telnet") {
		t.Fatalf("Telnet behind a jump host: %v", err)
	}
	mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.removeHostProtocol(ctx, fields{"host": "workstation", "protocol": "vnc"})
	})
	if _, has := fake.plain(id)["endpoints"]; has {
		t.Fatal("a single-protocol Host keeps an endpoints key")
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.removeHostProtocol(ctx, fields{"host": "workstation", "protocol": "ssh"})
	}); err == nil || !strings.Contains(err.Error(), "at least one protocol") {
		t.Fatalf("removing the last protocol: %v", err)
	}
}

func TestVaultHostMerge(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	create := func(in fields) map[string]any {
		t.Helper()
		return mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) { return s.createHost(ctx, in) })
	}
	// Settings the apps write that the tools do not edit.
	setManifest := func(host string, manifest map[string]any) {
		t.Helper()
		mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
			record, err := s.find(kindHost, host, "")
			if err != nil {
				return nil, err
			}
			current, _ := record.data["_manifest"].(map[string]any)
			if current == nil {
				current = map[string]any{}
			}
			for key, value := range manifest {
				current[key] = value
			}
			record.data["_manifest"] = current
			return s.updateHost(ctx, fields{"host": host})
		})
	}
	desk := create(fields{"name": "desk", "address": "10.0.0.7", "protocol": "rdp", "password": "rdp", "tags": []any{"Lab", "b"}, "color": float64(3)})
	setManifest("desk", map[string]any{"rdp_settings_v1": map[string]any{"width": float64(1920)}})
	sshA := create(fields{"name": "desk-ssh", "address": "10.0.0.7.", "username": "root", "password": "ssh",
		"tags": []any{"lab", "c"}, "is_favorite": true, "legacy_ssh_algorithms": true})
	if same := sshA["same_address_hosts"].([]map[string]any); len(same) != 1 || same[0]["name"] != "desk" ||
		!reflect.DeepEqual(same[0]["protocols"], []string{"rdp"}) || !strings.Contains(sshA["hint"].(string), "host_merge") {
		t.Fatalf("host_create at a known address: %v", sshA)
	}
	vncA := create(fields{"name": "desk-vnc", "address": "[10.0.0.7]", "protocol": "vnc", "port": float64(5901)})
	setManifest("desk-vnc", map[string]any{"vnc_settings_v1": map[string]any{"quality": "high"}, "rdp_settings_v1": "not moved"})
	sshB := create(fields{"name": "desk-ssh2", "address": "10.0.0.7", "username": "admin"})
	create(fields{"name": "elsewhere", "address": "10.0.0.8", "username": "root"})
	inner := create(fields{"name": "inner", "address": "192.168.1.2", "username": "u", "jump_host_id": "desk-ssh"})

	result := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.mergeHosts(ctx, fields{"host": "desk"})
	})
	if strings.Contains(toJSON(result), `"login"`) {
		t.Fatalf("the result shows a login: %s", toJSON(result))
	}
	absorbed := result["absorbed"].([]map[string]any)
	skipped := result["skipped"].([]map[string]any)
	if len(absorbed) != 2 || absorbed[0]["name"] != "desk-ssh" || absorbed[1]["name"] != "desk-vnc" ||
		len(skipped) != 1 || skipped[0]["name"] != "desk-ssh2" || !strings.Contains(skipped[0]["reason"].(string), "SSH") {
		t.Fatalf("absorbed %v skipped %v", absorbed, skipped)
	}
	if repointed := result["repointed_jump_hosts"].([]map[string]any); len(repointed) != 1 || repointed[0]["name"] != "inner" {
		t.Fatalf("repointed %v", repointed)
	}
	merged := fake.plain(desk["record_id"].(string))
	manifest := merged["_manifest"].(map[string]any)
	if merged["protocol"] != "rdp" || merged["name"] != "desk" || merged["color"] != float64(3) || merged["address"] != "10.0.0.7" ||
		toJSON(merged["tags"]) != `["Lab","b","c"]` || merged["is_favorite"] != true ||
		toJSON(manifest["rdp_settings_v1"]) != `{"width":1920}` || manifest["ssh_legacy_algorithms"] != true ||
		toJSON(manifest["vnc_settings_v1"]) != `{"quality":"high"}` {
		t.Fatalf("merged %v", merged)
	}
	want := `[{"auth_kind":"password","login":{"kind":"password","password":"ssh"},"port":22,"protocol":"ssh","username":"root"},` +
		`{"auth_kind":"password","port":5901,"protocol":"vnc","username":""}]`
	if toJSON(merged["endpoints"]) != want {
		t.Fatalf("merged endpoints %s", toJSON(merged["endpoints"]))
	}
	if fake.plain(inner["record_id"].(string))["jump_host_id"] != desk["record_id"] {
		t.Fatal("a host that jumped through an absorbed host was not pointed at the merged one")
	}
	if fake.plain(sshA["record_id"].(string))["deleted"] != true || fake.plain(vncA["record_id"].(string))["deleted"] != true ||
		fake.plain(sshB["record_id"].(string))["deleted"] == true {
		t.Fatal("absorbed hosts must move to the recycle bin, skipped ones stay")
	}

	// Nothing more to merge: nothing is written.
	pushes := fake.pushes
	again := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.mergeHosts(ctx, fields{"host": "desk"})
	})
	if len(again["absorbed"].([]any)) != 0 || fake.pushes != pushes || !strings.Contains(again["note"].(string), "Nothing") {
		t.Fatalf("second merge: %v", again)
	}
	named := mustVault(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.mergeHosts(ctx, fields{"host": "desk", "others": []any{"elsewhere", "desk"}})
	})
	if skipped := named["skipped"].([]map[string]any); len(skipped) != 1 || !strings.Contains(skipped[0]["reason"].(string), "another address") {
		t.Fatalf("merging another address: %v", named)
	}
	if _, err := vaultCall(t, func(ctx context.Context, s *vaultState) (map[string]any, error) {
		return s.mergeHosts(ctx, fields{"host": "desk", "others": []any{"missing"}})
	}); err == nil || !strings.Contains(err.Error(), "no host matches") {
		t.Fatalf("an unknown other host: %v", err)
	}
}

// ssh_login reaches a multi-protocol Host through its SSH endpoint: that
// endpoint's port, user and login, and host keys saved for that port.
func TestAccountTargetUsesSSHEndpoint(t *testing.T) {
	if _, err := exec.LookPath("ssh-keyscan"); err != nil {
		t.Skip("ssh-keyscan is not installed")
	}
	port, served := testSSHServer(t)
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	known := knownHostRecord(served, "trusted", false)
	known["host"], known["port"] = "127.0.0.1", float64(port)
	records := cloudRecords{
		"v/h": {"type": "host", "id": "h", "name": "desk", "address": "127.0.0.1", "protocol": "rdp", "port": float64(3389),
			"username": "Administrator", "auth_kind": "password", "login": map[string]any{"kind": "password", "password": "rdp-pw"},
			"endpoints": []any{map[string]any{"protocol": "ssh", "port": float64(port), "username": "ops", "auth_kind": "password",
				"login": map[string]any{"kind": "password", "password": "ssh-pw"}}}},
		"v/r": {"type": "host", "id": "r", "name": "rdp-only", "address": "127.0.0.2", "protocol": "rdp", "port": float64(3389), "username": "x"},
		"v/d": {"type": "host", "id": "d", "name": "desk", "address": "127.0.0.3", "protocol": "vnc", "port": float64(5900)},
		"v/k": known,
	}
	if hosts := records.hosts(); !reflect.DeepEqual(hosts, []string{"desk"}) {
		t.Fatalf("hosts %v", hosts)
	}
	details := records.hostDetails()
	if len(details) != 1 || details[0]["host"] != "desk" || details[0]["default_protocol"] != "rdp" ||
		toJSON(details[0]["protocols"]) != `[{"port":3389,"protocol":"rdp","username":"Administrator"},{"port":`+toJSON(port)+`,"protocol":"ssh","username":"ops"}]` {
		t.Fatalf("details %v", details)
	}
	// Ask: only a Vault decision for the SSH port lets the login through.
	saved, password, err := records.target(context.Background(), "desk", hostKeyPolicy{})
	if err != nil {
		t.Fatal(err)
	}
	if saved.target.Port != port || saved.target.User != "ops" || password != "ssh-pw" || saved.hostID != "h" || saved.hostKeyNotice() != "" {
		t.Fatalf("target %+v password %q", saved.target, password)
	}
	if _, _, err := records.target(context.Background(), "rdp-only", hostKeyPolicy{}); err == nil || !strings.Contains(err.Error(), "does not offer SSH") {
		t.Fatalf("an RDP-only host: %v", err)
	}
	var description map[string]any
	for _, each := range records.hostDescriptions() {
		if each["id"] == "v/h" {
			description = each
		}
	}
	if pins := description["host_keys"].([]string); len(pins) != 1 || pins[0] != "trusted "+ssh.FingerprintSHA256(served) ||
		description["default_protocol"] != "rdp" {
		t.Fatalf("description %v", description)
	}
	// The legacy SSH connection mode applies to the SSH endpoint too.
	records["v/h"]["_manifest"] = map[string]any{"ssh_connection_mode": "cloud"}
	if source, _ := hostConnectionSource(records["v/h"], ""); source != sourceServer {
		t.Fatalf("legacy SSH mode on a Host whose default is RDP: %s", source)
	}
}

// The new tools as an agent calls them.
func TestHostProtocolToolsOverMCP(t *testing.T) {
	fake, _ := newFakeVaultServer(t)
	pool := newSessionPool()
	defer pool.close()
	config := daemonConfig{Token: "fixture-token"}
	server := httptest.NewServer(httpHandler(config, pool))
	defer server.Close()
	ctx := t.Context()
	client := mcp.NewClient(&mcp.Implementation{Name: "agent-test", Version: "1"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: server.URL + "/mcp",
		HTTPClient: &http.Client{Transport: bearerTransport{config.Token, http.DefaultTransport}}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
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
	created, failed := call("host_create", map[string]any{"name": "lab", "address": "203.0.113.4", "protocol": "rdp", "password": "rdp-pw"})
	if failed {
		t.Fatalf("host_create: %v", created)
	}
	set, failed := call("host_protocol_set", map[string]any{"host": "lab", "protocol": "ssh", "username": "root", "password": "ssh-pw"})
	if failed || strings.Contains(toJSON(set), "-pw") || set["default_protocol"] != "rdp" {
		t.Fatalf("host_protocol_set: %v", set)
	}
	listed, failed := call("hosts_list", nil)
	if failed || toJSON(listed["hosts"]) != `["lab"]` || !strings.Contains(toJSON(listed["details"]), `"default_protocol":"rdp"`) ||
		!strings.Contains(toJSON(listed["details"]), `{"port":22,"protocol":"ssh","username":"root"}`) {
		t.Fatalf("hosts_list: %v", listed)
	}
	records, _ := call("vault_records", map[string]any{"type": "host"})
	if !strings.Contains(toJSON(records), `"protocols"`) || strings.Contains(toJSON(records), "-pw") {
		t.Fatalf("vault_records: %v", records)
	}
	if refused, failed := call("host_update", map[string]any{"host": "lab", "protocol": "ssh"}); !failed ||
		!strings.Contains(refused["error"].(string), "make_default") {
		t.Fatalf("host_update protocol: %v", refused)
	}
	if switched, failed := call("host_protocol_set", map[string]any{"host": "lab", "protocol": "ssh", "make_default": true}); failed ||
		switched["default_protocol"] != "ssh" {
		t.Fatalf("make_default: %v", switched)
	}
	if removed, failed := call("host_protocol_remove", map[string]any{"host": "lab", "protocol": "rdp"}); failed ||
		toJSON(removed["protocols"]) != `[{"auth":{"has_passphrase":false,"has_password":true,"has_private_key":false,"kind":"password","saved":"host"},"port":22,"protocol":"ssh","username":"root"}]` {
		t.Fatalf("host_protocol_remove: %v", removed)
	}
	if _, has := fake.plain(created["record_id"].(string))["endpoints"]; has {
		t.Fatal("the stored host still lists other protocols")
	}
	merged, failed := call("host_merge", map[string]any{"host": "lab"})
	if failed || merged["note"] == nil {
		t.Fatalf("host_merge: %v", merged)
	}
	help, failed := call("help", map[string]any{"topic": "protocols"})
	if failed || len(help["tools"].([]any)) != 3 || !strings.Contains(help["about"].(string), "host_protocol_set") {
		t.Fatalf("help protocols: %v", help)
	}
}
