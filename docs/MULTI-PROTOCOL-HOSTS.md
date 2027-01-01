# Multi-protocol hosts

One saved Host is one machine. A machine often offers several protocols at the
same address, for example SSH on 22, RDP on 3389, VNC on 5900 and ADB on 5555. Since
2026-12-17 such a machine is one Host with several **endpoints** instead of
one Host per protocol. Ports do not identify a machine: two Hosts are the
same machine when their addresses are equal after `hostAddressIdentity`
(trimmed, lower-case, IPv6 brackets and a trailing DNS dot removed).

## What belongs to an endpoint, what is shared

| Per endpoint (per protocol) | Shared by the whole Host |
| --- | --- |
| `protocol`, `port`, `username`, `credential_id`, `login`, `auth_kind`, `rdp_cert_sha256` (RDP), `port_forward_profiles` (SSH) | `id`, `name`, `address`, `group_id`, `jump_host_id`, `color`, `tags`, `is_favorite`, `_manifest` (connection source, RDP/VNC display settings, SSH legacy algorithms, detected OS, attachments …) |

A Host has at most one endpoint per protocol. Two different SSH logins to one
machine stay two Hosts.

ADB endpoints use port 5555 by default and have an empty username. The
legacy `auth_kind` field stays `password` for schema compatibility. ADB
rejects any login, credential ID or SSH forwarding rule. The device
authorizes a local client identity. Upgrade older clients before editing a
host with an ADB endpoint because they reject unknown protocol names.

## Stored record (Vault JSON, encrypted like every record)

The top-level connection fields are exactly the old single-protocol fields
and describe the **default** endpoint, so older clients still read the Host
as the default protocol. The other protocols are listed in `endpoints`,
sorted in protocol order (`ssh`, `rdp`, `vnc`, `telnet`, `adb`), never repeating the
top-level protocol:

```json
{
  "id": "…", "type": "host", "name": "Workstation", "address": "10.0.0.5",
  "port": 22, "username": "root", "auth_kind": "password",
  "login": {"kind": "password", "password": "…"},
  "group_id": null, "credential_id": null, "jump_host_id": null,
  "color": 0, "tags": [], "is_favorite": false,
  "endpoints": [
    {"protocol": "rdp", "port": 3389, "username": "Administrator",
     "auth_kind": "password", "login": {"kind": "password", "password": "…"}},
    {"protocol": "vnc", "port": 5900, "username": "", "auth_kind": "password"}
  ]
}
```

Endpoint keys: `protocol` (required), `port`, `username`, `credential_id`,
`login`, `auth_kind`, `rdp_cert_sha256`, `port_forward_profiles`; unknown keys
are rejected. Each endpoint follows the same rules as a single-protocol Host
of that protocol (`HostRecord.validate`). A single-protocol Host has no
`endpoints` key and is stored byte-for-byte as before.

`endpoints` is both a credential field and a connection-security field for
conflict review: a review chooses it together with the top-level connection
fields. Automatic latest-wins sync merges each protocol's target, sign-in
and forwarding rules as separate units, keeping edits to different protocols.
Concurrent changes to a legacy Host's sole protocol and connection fall back
to the whole local record, so an SSH password rotation cannot become an RDP
login. Changing a sole protocol never implicitly adds the previous protocol.

## Client model (`apps/client/lib/domain/models.dart`)

- `HostEndpoint`: one protocol's fields.
- `HostRecord.otherEndpoints`, `endpoints` (default first), `protocols`,
  `defaultProtocol`, `supports(p)`, `endpointFor(p)`, `isMultiProtocol`.
- `HostRecord.forProtocol(p)` returns a **view**: the same Host (same id)
  whose top-level fields are protocol `p`. Every connection path takes such a
  view, so code reading `host.protocol`, `host.port`, `host.login` works
  unchanged. `tryForProtocol(p)` returns null when `p` is not offered.
- `toJson()` is canonical: saving a view stores the whole Host with its
  default unchanged, and a change to the view's fields (a trusted RDP
  certificate, a new password) lands in that protocol's endpoint.
- `withEndpoint`, `withoutProtocol`, `withDefaultProtocol`, `canonical`.
- A tab, pane, workspace snapshot or remote session that connects to a Host
  remembers the protocol it uses; when the Host changes (sync), it takes
  `host.tryForProtocol(protocol)` of the new record.
- A Jump Host must offer SSH; routes use its SSH view.
- Files (SFTP/SCP), port forwards, `ssh_run` and other SSH-only features are
  available whenever the Host offers SSH, through its SSH view, whatever the
  default protocol is.

## Same address, merging (`apps/client/lib/domain/host_merge.dart`)

- `hostsAtAddress`, `sameAddressHostGroups`: Hosts with the same address.
- `planHostMerge(target, others)`: adds every other Host whose protocols are
  all new to the target, keeps the target's name, group, colour, Jump Host,
  connection source and default; unions tags; moves RDP/VNC display settings
  and SSH legacy-algorithm settings with their protocol. Absorbed Hosts are
  deleted (recycle bin) after the merged Host is saved.
- `repointJumpHosts`: Hosts that jumped through an absorbed Host jump through
  the merged one.
- Adding a Host whose address already exists offers to add the protocol to
  the existing Host instead. Existing data is never merged automatically;
  the user (or an AI over MCP) merges on request.

## MCP

- In-app MCP (`lib/mcp`): `hosts_list` / `host_get` report `protocols`
  (each with `protocol`, `port`, `username`) and `default_protocol`; the
  `protocol` filter matches any endpoint. `host_connect` takes an optional
  `protocol` (default: the Host's default). `ssh_run`, `ssh_exec`, SFTP and
  the other SSH tools use the Host's SSH endpoint whatever its default is.
- Headless Linux MCP (`tools/atermius-mcp-linux`): hosts list and views show
  `protocols` and `default_protocol`; `ssh_login` uses the SSH endpoint;
  `host_protocol_set` adds or changes one protocol on a saved Host,
  `host_protocol_remove` removes one, `host_merge` merges Hosts with the same
  address; `host_update` changes the default endpoint as before.
- MCP access policy stays per Host: one setting covers all its protocols.

## Compatibility

- Single-protocol Hosts are unchanged on disk and on the wire.
- An older client shows a multi-protocol Host as its default protocol.
  If an older client edits and saves such a Host, it does not write
  `endpoints` and the other protocols are dropped from the new version; the
  previous version stays in the record's history and can be restored. All
  clients auto-update, so this window is short.
- The server stores encrypted records and needs no change.
  The existing server API and database schema support the full multi-protocol
  client. A real-server regression covers legacy data, two enrolled devices,
  stale editor saves, default changes and protocol removal.
