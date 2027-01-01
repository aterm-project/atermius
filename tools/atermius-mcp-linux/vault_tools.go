package main

import (
	"context"
	"errors"
	"sort"
	"sync"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// vaultToolsGuide is appended to the server instructions when the account
// Vault tools are registered.
const vaultToolsGuide = " With an Atermius account signed in, the saved hosts, groups, credentials, snippets and trusted host keys can be read and changed: " +
	"vault_list and vault_records read them (never a password or key), and host_*, group_*, credential_*, snippet_* and known_host_* change them for every device of the account. " +
	"A saved host is one machine that can offer SSH, RDP, VNC, Telnet and ADB at its address, each with its own port and login: " +
	"host_protocol_set adds or changes one, host_protocol_remove removes one, host_merge joins hosts with the same address. " +
	"A delete moves the record to the recycle bin (recycle_bin_list, record_restore). " +
	"Team Vaults: org_list, org_get and team_vault_status read organizations, teams and what still needs a person's confirmation; " +
	"team_vault_create makes an empty Vault for an organization; host_copy_preview then host_copy copy chosen hosts with what they depend on. " +
	"None of them grants anyone access: that stays with the user in an Atermius app. Change or delete only what the user asked for."

// vaultWrites serializes the read-check-write of the Vault tools in this
// process; the server refuses a write whose base another device replaced.
var vaultWrites sync.Mutex

type vaultToolSpec struct {
	name, description string
	properties        map[string]any
	required          []string
	// write marks a tool that changes the Vault; destructive one that deletes.
	write, destructive bool
	// light reads the Vault list only, so an organization question still
	// answers when some Vault's records cannot be read.
	light bool
	run   func(ctx context.Context, state *vaultState, in fields) (map[string]any, error)
}

func registerVaultTools(srv *mcp.Server) {
	text := func(description string, limit int) map[string]any {
		return map[string]any{"type": "string", "maxLength": limit, "description": description}
	}
	link := func(description string) map[string]any {
		return map[string]any{"type": []string{"string", "null"}, "maxLength": 400, "description": description}
	}
	secret := func(description string, limit int) map[string]any {
		return map[string]any{"type": "string", "maxLength": limit, "writeOnly": true, "description": description}
	}
	flag := func(description string) map[string]any {
		return map[string]any{"type": "boolean", "description": description}
	}
	tags := map[string]any{"type": "array", "maxItems": 64, "items": map[string]any{"type": "string", "maxLength": 64},
		"description": "Replaces the whole tag list."}
	vaultID := text("Vault to create it in (see vault_list). Optional when the account can write to exactly one Vault.", 36)
	color := map[string]any{"type": "integer", "minimum": 0, "maximum": 255, "description": "Colour index shown in the apps."}
	merge := func(maps ...map[string]any) map[string]any {
		result := map[string]any{}
		for _, m := range maps {
			for key, value := range m {
				result[key] = value
			}
		}
		return result
	}
	hostFields := map[string]any{
		"name":     text("Display name.", 256),
		"address":  text("Host name or IP address.", 253),
		"port":     map[string]any{"type": "integer", "minimum": 1, "maximum": 65535, "description": "Port of the default protocol. Defaults to the protocol's port on create."},
		"username": text("Login user of the default protocol. Required for SSH.", 256),
		"group_id": link("Group to put the host in (ID or exact name); null takes it out of its group."),
		"jump_host_id": link("Host offering SSH to connect through (ID or exact name); null removes it. Telnet cannot use one. " +
			"ssh_login of this tool does not connect through jump hosts."),
		"tags":        tags,
		"is_favorite": flag("Pin the host as a favourite."),
		"color":       color,
		"password":    secret("Save this password in the host for its default protocol. Replaces any saved login.", 65536),
		"private_key": secret("Save this PEM or OpenSSH private key in the host for its default protocol (SSH only). Replaces any saved login.", 262144),
		"passphrase":  secret("Passphrase of private_key; alone, it replaces the passphrase of the key already saved (\"\" removes it).", 16384),
		"credential_id": link("Use a shared credential (ID or exact name) instead of a login saved in the host; " +
			"null removes the link."),
		"clear_login": flag("Forget the default protocol's saved login: the apps then ask for the password."),
		"port_forwards": map[string]any{"type": "array", "maxItems": maxPortForwards,
			"description": "Replaces all SSH forwarding rules ([] removes them). A listener outside loopback, or a remote forward to another machine, needs expose_to_network: true: ask the user first.",
			"items": map[string]any{"type": "object", "additionalProperties": false, "required": []string{"name", "type", "bind_port"},
				"properties": map[string]any{
					"id":                  text("Keep the ID of an existing rule; omitted for a new one.", 128),
					"name":                text("Rule name.", 64),
					"type":                map[string]any{"type": "string", "enum": []string{"local", "remote", "dynamic"}},
					"bind_address":        text("Listener address; default 127.0.0.1.", 64),
					"bind_port":           map[string]any{"type": "integer", "minimum": 0, "maximum": 65535},
					"destination_address": text("Target host (not for dynamic).", 253),
					"destination_port":    map[string]any{"type": "integer", "minimum": 1, "maximum": 65535},
					"expose_to_network":   flag("Acknowledge that the rule opens a path beyond loopback."),
				}}},
		"connection_source":     link(`Where connections start: "local" (this device), "server" (Server Sync) or "device:<device id>"; null unsets it.`),
		"legacy_ssh_algorithms": flag("Allow legacy SSH algorithms for this host (hosts that offer SSH)."),
	}
	hostRef := text("Saved host: its ID from vault_records or hosts_list, or its exact name.", 400)
	groupFields := map[string]any{
		"name":                  text("Group name.", 256),
		"color":                 color,
		"parent_id":             link("Parent group (ID or exact name); null moves it to the top level."),
		"default_credential_id": link("Credential the group's hosts use when they have none of their own; null removes it."),
	}
	credentialFields := map[string]any{
		"name":        text("Display name.", 256),
		"username":    text("Login user the credential carries.", 256),
		"password":    secret("Password. Makes it a password credential.", 65536),
		"private_key": secret("PEM or OpenSSH private key. Makes it a private key credential.", 262144),
		"passphrase":  secret("Passphrase of the private key (\"\" removes it).", 16384),
		"certificate": text("OpenSSH user certificate line (*-cert.pub) for the private key (\"\" removes it).", 16384),
	}
	snippetFields := map[string]any{
		"title": text("Snippet title.", 256),
		"body":  text("The script or command text.", 256*1024),
		"shell": text(`Shell it is written for, such as "bash" or "powershell".`, 32),
		"tags":  tags,
	}
	specs := []vaultToolSpec{
		{name: "vault_list", description: "List the account's Vaults: name, role, whether this terminal can write, and how many hosts, groups, credentials, snippets and known host keys each holds.",
			properties: map[string]any{}, run: func(_ context.Context, state *vaultState, _ fields) (map[string]any, error) {
				vaults := []map[string]any{}
				for _, id := range sortedKeys(state.vaults) {
					vault := state.vaults[id]
					counts := map[string]int{}
					for _, record := range state.live {
						if record.vaultID == id && editableKind(record.kind) {
							counts[record.kind]++
						}
					}
					deleted := 0
					for _, record := range state.bin {
						if record.vaultID == id {
							deleted++
						}
					}
					row := map[string]any{"vault_id": id, "name": vault.Name, "role": vault.Role,
						"status": vault.Status, "can_write": vault.CanWrite && vault.hasKey, "has_key": vault.hasKey,
						"records": counts, "recycle_bin": deleted}
					if vault.OrgID != "" {
						row["organization"] = map[string]any{"org_id": vault.OrgID, "name": vault.OrgName}
					}
					if !vault.hasKey {
						row["next_step"] = missingKeyStep
					}
					vaults = append(vaults, row)
				}
				return map[string]any{"vaults": vaults}, nil
			}},
		{name: "vault_records", description: "List saved records of one type with their settings: host, group, credential, snippet or knownHost. " +
			"Passwords, private keys and passphrases are never returned, only whether one is saved.",
			properties: map[string]any{
				"type":     map[string]any{"type": "string", "enum": editableKinds},
				"vault_id": text("Only this Vault.", 36),
				"query":    text("Only records whose name, address, user, tag or ID contains this text.", 200),
				"offset":   intParam(0, 1000000, 0), "limit": intParam(1, 200, 100),
			}, required: []string{"type"},
			run: func(_ context.Context, state *vaultState, in fields) (map[string]any, error) {
				kind, _, _ := in.text("type")
				if !editableKind(kind) {
					return nil, errors.New("type must be host, group, credential, snippet or knownHost")
				}
				vault, _, _ := in.text("vault_id")
				query, _, _ := in.text("query")
				offset, _, _ := in.integer("offset")
				limit, hasLimit, _ := in.integer("limit")
				if !hasLimit || limit < 1 || limit > 200 {
					limit = 100
				}
				matched := []map[string]any{}
				for _, record := range state.of(kind, vault) {
					if view := state.view(record); viewMatches(view, query) {
						matched = append(matched, view)
					}
				}
				sort.SliceStable(matched, func(i, j int) bool {
					return viewLabel(matched[i]) < viewLabel(matched[j])
				})
				total := len(matched)
				if offset > total {
					offset = total
				}
				matched = matched[offset:]
				if len(matched) > limit {
					matched = matched[:limit]
				}
				return map[string]any{"type": kind, "total": total, "offset": offset, "records": matched}, nil
			}},
		{name: "host_create", description: "Save a new host in the account's Vault; every device of the account gets it. " +
			"When hosts already exist at the same address (ports ignored), the result names them in same_address_hosts: " +
			"one machine is usually one host, so prefer host_protocol_set on the existing host, or host_merge.",
			properties: merge(hostFields, map[string]any{"vault_id": vaultID,
				"protocol": map[string]any{"type": "string", "enum": hostProtocolOrder, "default": "ssh",
					"description": "Default protocol of the new host. ADB defaults to 5555 and uses device approval without username or login. Add more protocols with host_protocol_set."}}),
			required: []string{"name", "address"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.createHost(ctx, in)
			}},
		{name: "host_update", description: "Change a saved host. Only the fields given change. To replace a password that no longer works, pass password. " +
			"Port, username, login and port forwards are those of the host's default protocol; change another protocol with host_protocol_set, " +
			"and switch the default with host_protocol_set {make_default: true}.",
			properties: merge(hostFields, map[string]any{"host": hostRef,
				"protocol": map[string]any{"type": "string", "enum": hostProtocolOrder,
					"description": "Must be the host's default protocol if given; host_update never changes it."}}),
			required: []string{"host"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.updateHost(ctx, in)
			}},
		{name: "host_delete", description: "Delete a saved host for every device of the account. It moves to the recycle bin.",
			properties: map[string]any{"host": hostRef}, required: []string{"host"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.deleteHost(ctx, in)
			}},
		{name: "host_protocol_set", description: "Add one protocol (SSH, RDP, VNC, Telnet or ADB) to a saved host, or change that protocol's port, user and login. " +
			"A host offers each protocol at most once, all at the host's address; make_default makes this protocol the one a plain connection uses " +
			"(the previous default stays as another protocol). Fields not given keep their values; a new protocol starts on its usual port without a login. ADB uses device authorization, no login or username.",
			properties: map[string]any{"host": hostRef,
				"protocol":    map[string]any{"type": "string", "enum": hostProtocolOrder, "description": "The protocol to add or change."},
				"port":        map[string]any{"type": "integer", "minimum": 1, "maximum": 65535, "description": "Port of this protocol. A new protocol defaults to its usual port."},
				"username":    text("Login user of this protocol. Required for SSH.", 256),
				"password":    secret("Save this password for this protocol. Replaces its saved login.", 65536),
				"private_key": secret("Save this PEM or OpenSSH private key for SSH. Replaces its saved login.", 262144),
				"passphrase":  secret("Passphrase of private_key; alone, it replaces the passphrase of the key already saved (\"\" removes it).", 16384),
				"credential":  link("SSH only: use a shared credential (ID or exact name) for this protocol; null removes the link and the saved login."),
				"clear_login": flag("Forget this protocol's saved login: the apps then ask for the password."),
				"port_forwards": map[string]any{"type": "array", "maxItems": maxPortForwards,
					"description": "SSH only: replaces this protocol's forwarding rules ([] removes them), with the item fields host_update takes. " +
						"A listener outside loopback, or a remote forward to another machine, needs expose_to_network: true: ask the user first.",
					"items": hostFields["port_forwards"].(map[string]any)["items"]},
				"make_default": flag("Make this protocol the host's default."),
			},
			required: []string{"host", "protocol"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.setHostProtocol(ctx, in)
			}},
		{name: "host_protocol_remove", description: "Remove one protocol and its saved login from a saved host. A host keeps at least one protocol; " +
			"removing the default makes the first remaining one in the order SSH, RDP, VNC, Telnet, ADB the default.",
			properties: map[string]any{"host": hostRef,
				"protocol": map[string]any{"type": "string", "enum": hostProtocolOrder, "description": "The protocol to remove."}},
			required: []string{"host", "protocol"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.removeHostProtocol(ctx, in)
			}},
		{name: "host_merge", description: "Merge saved hosts with the same address (ports ignored) into one host that offers all their protocols. " +
			"Each other host whose protocols are all new to the target is absorbed with its ports and logins, then moves to the recycle bin; " +
			"hosts that jumped through it jump through the target. The target keeps its name, group, colour, jump host, connection source and default protocol; " +
			"tags are joined. A host offering a protocol the target already has is skipped: two logins of one protocol stay two hosts.",
			properties: map[string]any{"host": text("The host to keep (ID from vault_records or hosts_list, or exact name).", 400),
				"others": map[string]any{"type": "array", "maxItems": 64, "items": map[string]any{"type": "string", "maxLength": 400},
					"description": "Hosts to merge into it (IDs or exact names). Omit to consider every host of its Vault at the same address."}},
			required: []string{"host"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.mergeHosts(ctx, in)
			}},
		{name: "group_create", description: "Create a host group.",
			properties: merge(groupFields, map[string]any{"vault_id": vaultID}), required: []string{"name"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.createGroup(ctx, in)
			}},
		{name: "group_update", description: "Rename, recolour or move a host group, or set its default credential.",
			properties: merge(groupFields, map[string]any{"group": text("Group ID or exact name.", 400)}), required: []string{"group"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.updateGroup(ctx, in)
			}},
		{name: "group_delete", description: "Delete an empty host group. A group that still holds hosts or groups is refused.",
			properties: map[string]any{"group": text("Group ID or exact name.", 400)}, required: []string{"group"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.deleteGroup(ctx, in)
			}},
		{name: "credential_create", description: "Save a shared credential (a user name with a password or a private key) that hosts and groups can point to.",
			properties: merge(credentialFields, map[string]any{"vault_id": vaultID}), required: []string{"name"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.createCredential(ctx, in)
			}},
		{name: "credential_update", description: "Change a shared credential; every host and group that uses it logs in with the new values.",
			properties: merge(credentialFields, map[string]any{"credential": text("Credential ID or exact name.", 400)}), required: []string{"credential"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.updateCredential(ctx, in)
			}},
		{name: "credential_delete", description: "Delete a shared credential that no host or group uses any more.",
			properties: map[string]any{"credential": text("Credential ID or exact name.", 400)}, required: []string{"credential"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.deleteCredential(ctx, in)
			}},
		{name: "snippet_create", description: "Save a script snippet.",
			properties: merge(snippetFields, map[string]any{"vault_id": vaultID}), required: []string{"title", "body"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.createSnippet(ctx, in)
			}},
		{name: "snippet_update", description: "Change a saved snippet.",
			properties: merge(snippetFields, map[string]any{"snippet": text("Snippet ID or exact title.", 400)}), required: []string{"snippet"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.updateSnippet(ctx, in)
			}},
		{name: "snippet_delete", description: "Delete a saved snippet. It moves to the recycle bin.",
			properties: map[string]any{"snippet": text("Snippet ID or exact title.", 400)}, required: []string{"snippet"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.deleteSnippet(ctx, in)
			}},
		{name: "known_host_trust", description: "Save an SSH host key of a saved host as trusted in its Vault, for every device. " +
			"Give the fingerprint the user confirmed; it must be a key the host offers. A key the user revoked is refused.",
			properties: map[string]any{"host": hostRef, "fingerprint": text(`The key's fingerprint, "SHA256:…".`, 64)},
			required:   []string{"host", "fingerprint"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.trustKnownHost(ctx, in)
			}},
		{name: "known_host_revoke", description: "Revoke a trusted SSH host key: no device accepts it again until the user approves it anew in an Atermius app.",
			properties: map[string]any{"known_host": text(`ID from vault_records {type: "knownHost"}.`, 100)},
			required:   []string{"known_host"}, write: true, destructive: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.revokeKnownHost(ctx, in)
			}},
		{name: "recycle_bin_list", description: "List deleted hosts, groups, credentials, snippets and host keys that can still be restored.",
			properties: map[string]any{"vault_id": text("Only this Vault.", 36), "limit": intParam(1, 100, 30)},
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				vault, _, _ := in.text("vault_id")
				limit, hasLimit, _ := in.integer("limit")
				if !hasLimit || limit < 1 || limit > 100 {
					limit = 30
				}
				rows := state.recycleBin(ctx, vault, limit)
				if rows == nil {
					rows = []map[string]any{}
				}
				return map[string]any{"records": rows}, nil
			}},
		{name: "record_restore", description: "Restore a deleted record from the recycle bin as it was before its deletion.",
			properties: map[string]any{"record": text("ID from recycle_bin_list.", 100)}, required: []string{"record"}, write: true,
			run: func(ctx context.Context, state *vaultState, in fields) (map[string]any, error) {
				return state.restore(ctx, in)
			}},
	}
	specs = append(specs, teamToolSpecs()...)
	for _, spec := range specs {
		call := tool(spec.name, spec.description, spec.properties, spec.required...)
		if spec.write {
			destructive := spec.destructive
			call.Annotations = &mcp.ToolAnnotations{DestructiveHint: &destructive}
		}
		mcp.AddTool(srv, call, func(ctx context.Context, _ *mcp.CallToolRequest, in map[string]any) (*mcp.CallToolResult, map[string]any, error) {
			vaultWrites.Lock()
			defer vaultWrites.Unlock()
			load := loadVaultState
			if spec.light {
				load = loadVaultList
			}
			state, err := load(ctx)
			if err != nil {
				return nil, nil, err
			}
			result, err := spec.run(ctx, state, fields(in))
			return nil, result, err
		})
	}
}

func viewLabel(view map[string]any) string {
	for _, field := range []string{"name", "title", "host"} {
		if text, ok := view[field].(string); ok {
			return text
		}
	}
	return ""
}
