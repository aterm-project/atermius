# Remote Access Protocol v1

This document is the wire contract for remote access between devices of one account. It covers the control plane, the state plane, the data plane, the device PIN handshake and the server desktop bridge. Behaviour, rationale and limits are in [`docs/REMOTE-ACCESS-DESIGN.md`](../docs/REMOTE-ACCESS-DESIGN.md).

## 1. Versioning and conventions

**Versioning**
- The server advertises the feature through capability strings on `GET /api/v1/instance` (§2).
- An incompatible change would need a new capability (`remote_access_v2`) and new paths (`/remote/v2/...`). This protocol has no silent downgrade.
- Version markers:
  - `"v": 1` in the control `hello` and the link `link` frames;
  - the link frame version byte is `1`;
  - the handshake suite is `"RA1-X25519-SHA256-XCHACHA20POLY1305"`;
  - the PIN method is `"SRP6A-2048-SHA256-ARGON2ID13"`;
  - the advert format is `"atermius-remote-advert-v1"`.
- Peers reject frames with an unknown version or suite (§11, `UNSUPPORTED_SUITE`).

**Conventions**
- **JSON.** UTF-8, objects only. Every endpoint and every JSON frame **rejects unknown fields**, except where a schema says "open".
- **Signing.** Signatures are always computed over RFC 8785 (JCS) canonical JSON.
- **Credentials.** Secrets, tickets and access tokens are never put in URLs, query strings or logs.
- **HTTP errors.** HTTP errors use the server's existing envelope:
  `{"error":{"code":"<CODE>","message":"<text>"}}`, plus `Retry-After` where noted.

**Type aliases used below**

| Alias | Format |
|---|---|
| `uuid` | lowercase canonical UUID string, 36 characters |
| `iid` | 16 random bytes, base64url without padding (22 characters) |
| `t43` | 32 random bytes, base64url without padding (43 characters) |
| `b64u(n)` | exactly *n* bytes, base64url without padding |
| `ts` | RFC 3339 UTC with seconds and `Z`, for example `2026-12-04T10:00:00Z` |
| `platform` | `"windows"`, `"macos"`, `"linux"`, `"android"`, `"ios"`, `"web"` or `"unknown"` |

## 2. Capability discovery

`GET /api/v1/instance` lists these values in `capabilities`.

| Capability | Meaning |
|---|---|
| `remote_access` | Everything in this document except §15. Never present on the PostgreSQL runtime. |
| `remote_access_server_desktop` | `POST /api/v1/remote/desktop-tickets` and `/remote/v1/desktop` (§15) are available. Only Web requesters use them. |
| `server_desktop` | The existing `/desktop/v1/connect` gateway is available (relay plus guacd). Used for the "Server" source for RDP and VNC. |

v1 defines no `remote_access_sync_hints` capability. Folding the notification socket into the control socket is future work.

Unless noted otherwise, an endpoint in this document returns `503 REMOTE_ACCESS_DISABLED` when `remote_access` is absent. On the PostgreSQL runtime every endpoint returns `503 PG_SYNC_SCOPE_LIMITED`.

## 3. Authentication model

**HTTP.** Every HTTP endpoint requires `Authorization: Bearer <access token>` from an active session of an active device and account. The caller's `user_id`, `device_id` and `session_id` come from the token, never from a request body.

**WebSockets.** Each WebSocket authenticates with a one-use ticket (§5) in its **first frame**. The socket is then bound to the login session (`session_id`), not to the access token, so access-token refresh does not close it.

**Session revalidation.** The server revalidates every bound session every 2 s. A session that is revoked or has an expired refresh token, or whose user or device is inactive, closes its sockets with `4401`.

**Origin.** These rules apply to `/remote/v1/control`, `/remote/v1/link` and `/remote/v1/desktop`:
- With exactly one `Origin` header equal to `ATERMIUS_PUBLIC_ORIGIN`, the connection is accepted.
- With no `Origin` header (native clients), the connection is accepted.
- Any other `Origin` (a different value, or several headers) gets `403 ORIGIN_DENIED` before the upgrade.

**Pre-authentication admission.** Before the ticket in the first frame is consumed, a socket holds only a pre-auth permit:

| Socket family | Global pre-auth permits | Per client network |
|---|---|---|
| `/remote/v1/control` | 64 | 8 |
| `/remote/v1/link` and `/remote/v1/desktop` (shared pool) | 128 | 8 |

- The client network is `network_protection::client_network(device_activity::client_ip(peer, headers, trusted_proxies))`, the same derivation the network guard uses.
- A socket that cannot get a pre-auth permit gets `503 REMOTE_BUSY` before the upgrade.
- The pre-auth permit is released as soon as the first frame is processed, or after the 10 s first-frame timeout.
- The post-authentication permits (control 512 global, 32 per user, 8 per device; link and bridge capacity) are taken **only after** a valid ticket is consumed. Link and desktop capacity is already reserved when the `POST` issues the ticket (§4.3, §4.6), so an unauthenticated client can never hold it.

## 4. HTTP endpoints

### 4.1 `GET /api/v1/remote/devices`

Lists the caller's account devices that are active and have stored an advert. The caller's own device is included if it has an advert, marked `self: true`.

`200`:
```json
{
  "server_time": "2026-12-04T10:00:00Z",
  "devices": [
    {
      "device_id": "uuid",
      "self": false,
      "name": "Office PC",
      "platform": "windows",
      "online": true,
      "accepting": true,
      "last_online_at": "ts | null",
      "instances": [ { "instance_id": "iid", "primary": true, "connected_at": "ts" } ],
      "advert": { "...": "§7 advert object" },
      "advert_signature": "b64u(64)",
      "sessions": [ { "...": "§8 session entry", "instance_id": "iid" } ]
    }
  ]
}
```

| Field | Value |
|---|---|
| `name` | `advert.device_name`, else `device_activity.device_name`, else `devices.name` (1–120 characters) |
| `accepting` | The server's routing view. True when the device is online and the primary instance has sent an advert with `remote_access: true` and `locked: false` on its current connection. |
| `sessions` | Present only when `advert.session_sync` is true and the device is online. Otherwise `[]`. |

### 4.2 `POST /api/v1/remote/control-tickets`

Request:
```json
{ "instance_id": "iid" }
```

`201`:
```json
{ "ticket": "t43", "expires_at": "ts", "connect_path": "/remote/v1/control" }
```

| Status | Code | When |
|---|---|---|
| 400 | `REMOTE_INVALID_REQUEST` | Malformed request |
| 429 | `REMOTE_RATE_LIMITED` | More than 30 per user per minute, or more than 12 per session per minute (`Retry-After` set) |
| 503 | `REMOTE_BUSY` | More than 4096 tickets outstanding |

### 4.3 `POST /api/v1/remote/links`

Request:
```json
{
  "target_device_id": "uuid",
  "target_instance_id": "iid | null",
  "requester_instance_id": "iid | null",
  "request_id": "uuid"
}
```
- `target_instance_id: null` selects the target's primary instance. Use it for `egress.tcp`, `spawn.console` and `list.serial_ports`.
- Attach channels must name the instance from the session entry.
- `request_id` is idempotent for 60 s per user. The server stores only `{request_id → link_id}`, never a raw ticket. A repeat while that link is still pending mints a **fresh** requester ticket for the same `link_id`, replaces the stored ticket hash (the earlier ticket stops working) and returns `201` with the same `link_id` and `target`. A repeat after the link was paired or closed returns `409 REMOTE_LINK_PENDING_GONE` and creates nothing.

`201`:
```json
{
  "link_id": "uuid",
  "ticket": "t43",
  "expires_at": "ts",
  "connect_path": "/remote/v1/link",
  "terminator": "device",
  "target": { "device_id": "uuid", "instance_id": "iid" }
}
```
The server then sends `link.offer` (§6.4) to the target instance.

| Status | Code | When |
|---|---|---|
| 404 | `REMOTE_DEVICE_NOT_FOUND` | The target is not an active device of this account (uniform for any foreign id) |
| 409 | `REMOTE_LOOP` | Target equals caller |
| 409 | `REMOTE_TARGET_OFFLINE` | No connected instance, or the offer could not be queued |
| 409 | `REMOTE_ACCESS_OFF` | The target is not accepting |
| 409 | `REMOTE_INSTANCE_GONE` | The named instance is not connected |
| 429 | `REMOTE_RATE_LIMITED` | More than 30 per user per minute or 10 per pair per minute (`Retry-After` set) |
| 429 | `REMOTE_LIMIT_REACHED` | Per-user active links, 4 per pair, or 32 pending per user |
| 503 | `REMOTE_BUSY` | 256 global links |

### 4.4 `GET /api/v1/remote/links`

Lists links in which the caller's device takes part.

`200`:
```json
{
  "links": [
    {
      "link_id": "uuid",
      "role": "requester",
      "peer_device_id": "uuid",
      "terminator": "device",
      "state": "pending",
      "opened_at": "ts",
      "channels_open": 0,
      "bytes_to_target": 0,
      "bytes_to_requester": 0
    }
  ]
}
```
- `role` is `"requester"` or `"target"`.
- `terminator` is `"device"` or `"server"`.
- `state` is `"pending"` or `"open"`.

### 4.5 `DELETE /api/v1/remote/links/{link_id}`

Closes the link with `4410` on both sockets.

| Status | When |
|---|---|
| 204 | The link was closed |
| 404 `REMOTE_LINK_NOT_FOUND` | The caller is not a participant, or the link does not exist |

### 4.6 `POST /api/v1/remote/desktop-tickets`

Requires the `remote_access_server_desktop` capability.

Request:
```json
{
  "target_device_id": "uuid",
  "target_instance_id": "iid | null",
  "server_grant": "t43",
  "protocol": "rdp",
  "request_id": "uuid"
}
```
`protocol` is `"rdp"` or `"vnc"`.

`201`:
```json
{ "ticket": "t43", "expires_at": "ts", "connect_path": "/remote/v1/desktop" }
```

The server does not validate `server_grant`. It forwards the token to the target, and the target alone decides whether it is valid (§10.6).

`request_id` follows the §4.3 rule: a repeat while pending mints a fresh desktop ticket and invalidates the previous one; no raw ticket is retained.

Errors are the same as §4.3, plus:

| Status | Code | When |
|---|---|---|
| 409 | `REMOTE_FEATURE_UNAVAILABLE` | The advert lacks `server_desktop` |
| 429 | `REMOTE_RATE_LIMITED` | More than 10 per user per minute |
| 503 | `REMOTE_BUSY` | 32 bridges globally, or 4 per user |

## 5. Tickets and tokens

**Server tickets**
- A ticket is 32 bytes from the OS CSPRNG, encoded as `t43`.
- The server keeps only `SHA-256(ticket)`, in memory, with this record:
  `{purpose, user_id, device_id, session_id, link_id?, role?, expires_at}`.
- Purposes: `control`, `link_requester`, `link_target`, `desktop`.
- Lifetime is 30 s, capped by the session's refresh expiry. Each ticket is consumed exactly once; a consumed or expired ticket gets `4401`.
- The raw `link_target` ticket appears only inside the `link.offer` frame on the target's authenticated control socket.

**Server grant tokens**
- Issued by the target device, only on a device-terminated link whose requester is a Web device (the only user of the bridge, §15). Format `t43`.
- The target stores the token's SHA-256 together with `{grant_id, requester_device_id, protocol, host, port, expires_at = now + 60 s}`. At most 8 are outstanding per target instance.
- Each token is accepted once. Consuming it binds the server-terminated link to `grant_id`: the target closes that link when the grant is revoked or expires, when the requester is denied, when Remote Access is turned off and when the workspace locks.

## 6. Control WebSocket `/remote/v1/control`

Every message is a JSON text frame. The maximum message size is 65,536 bytes; anything larger gets `1009`. A binary frame gets `4400`.

### 6.1 First frame (client → server)

The first frame must arrive within 10 s and be at most 4096 bytes. Until it is processed the socket holds only a pre-auth permit (§3).

```json
{
  "type": "hello",
  "v": 1,
  "ticket": "t43",
  "instance_id": "iid",
  "primary": true,
  "roles": ["target", "requester"],
  "client": { "platform": "linux", "version": "1.0.6+7" },
  "device_name": "workstation"
}
```

- `roles` is a non-empty subset of `"target"` and `"requester"`.
- `instance_id` must equal the value the ticket was issued for.
- `device_name` is optional: 1–120 characters, no control characters. It is written to `device_activity` together with `client.platform`.
- If a socket with the same `instance_id` is already open, the older one closes with `4409`.

Server reply:
```json
{
  "type": "welcome",
  "v": 1,
  "connection_id": "uuid",
  "account_id": "uuid",
  "device_id": "uuid",
  "heartbeat_seconds": 40,
  "server_time": "ts",
  "limits": {
    "max_message_bytes": 65536,
    "max_sessions_per_instance": 64,
    "state_min_interval_ms": 250
  }
}
```

**Heartbeat**
- The server sends a WebSocket Ping every 40 s.
- If no Pong and no other frame arrives within 100 s, the server closes with `4408`.
- A client that receives nothing, Pings included, for 100 s reconnects.

### 6.2 Requests and acknowledgements

- Every client → server frame after `hello` carries `"id": "uuid"`.
- The server answers with exactly one of:
  - `{"type":"ack","id":"uuid"}`
  - `{"type":"error","id":"uuid","code":"<CODE>","retry_after":0}`, where `retry_after` is an optional integer number of seconds.
- The inbound rate is limited to 20 frames/s sustained, with a burst of 60. Exceeding it closes the socket with `4429`.

### 6.3 Client → server frames

**`advertise`** is sent only by the primary instance. It is accepted only when the socket has the `target` role.
```json
{ "type": "advertise", "id": "uuid", "advert": { "...": "§7" }, "signature": "b64u(64)" }
```

| Error | When |
|---|---|
| `BAD_ADVERT` | Schema, size over 4 KiB, a field mismatch with the socket, or a bad signature |
| `STALE_ADVERT` | `seq` is not greater than the stored value. The error includes `"current_seq": n`; the client re-signs with `n+1`. |
| `ADVERT_SKEW` | `issued_at` is more than 600 s from server time |
| `NOT_PRIMARY` | The socket is not the primary instance |
| `NOT_TARGET` | The socket lacks the `target` role |

**`state.snapshot`** replaces this instance's whole session list.
```json
{ "type": "state.snapshot", "id": "uuid", "sessions": [ "§8 entry" ] }
```

**`state.update`** applies a delta.
```json
{ "type": "state.update", "id": "uuid", "upsert": [ "§8 entry" ], "remove": [ "uuid" ] }
```

**`state.clear`** removes every session of this instance.
```json
{ "type": "state.clear", "id": "uuid" }
```

State frame rules:
- The device's stored advert must have `session_sync: true`, otherwise the error is `SESSION_SYNC_OFF`. `state.clear` is always allowed.
- The socket must have the `target` role (`NOT_TARGET`).
- A frame is at most 32 KiB, an instance holds at most 64 sessions and a device at most 128 (`STATE_TOO_LARGE`).
- Frames arriving faster than every 250 ms are coalesced by the server, not rejected.

**`subscribe` / `unsubscribe`.** The only topic in v1 is `"devices"`. A user can have at most 16 subscribed sockets (`LIMIT`).
```json
{ "type": "subscribe", "id": "uuid", "topics": ["devices"] }
{ "type": "unsubscribe", "id": "uuid", "topics": ["devices"] }
```

**`link.decline`** is the target refusing an offer. The requester's link socket then closes with `4403`.
```json
{ "type": "link.decline", "id": "uuid", "link_id": "uuid", "code": "REMOTE_ACCESS_OFF" }
```
`code` is `REMOTE_ACCESS_OFF`, `DEVICE_LOCKED`, `PEER_DENIED` or `LIMIT`.

### 6.4 Server → client frames

**`link.offer`** is sent to the chosen target instance.
```json
{
  "type": "link.offer",
  "link_id": "uuid",
  "ticket": "t43",
  "requester": { "device_id": "uuid", "instance_id": "iid | null", "kind": "device" },
  "terminator": "device",
  "expires_at": "ts"
}
```
- `requester.kind` is `"device"` or `"server"`, and `terminator` is `"device"` or `"server"`.
- For `terminator: "server"`, `requester.device_id` is the device on whose behalf the server acts.
- The target either connects `/remote/v1/link` with the ticket within 20 s, or sends `link.decline`.

**`link.closed`** tells both participants' primary control sockets that a link ended, for UI only.
```json
{ "type": "link.closed", "link_id": "uuid", "code": "LINK_CLOSED" }
```

**`device.changed`** goes to subscribed sockets of the same user. It is debounced to 250 ms and at most 4 per second per device.
```json
{ "type": "device.changed", "device": { "...": "§4.1 device item" } }
```

**`device.removed`** is sent when a device is revoked or its advert row is deleted.
```json
{ "type": "device.removed", "device_id": "uuid" }
```

**`peer.revoked`** goes to every target instance of the user when another device of the account is revoked or signed out. Targets drop that device's grants.
```json
{ "type": "peer.revoked", "device_id": "uuid", "reason": "device_revoked" }
```
`reason` is `"device_revoked"` or `"signed_out"`.

**`bye`** is sent just before a server-initiated close.
```json
{ "type": "bye", "code": "SERVER_SHUTDOWN" }
```

Clients ignore unknown server frame types.

### 6.5 Control close codes

| Code | Reason | Client action |
|---|---|---|
| 1000 | Normal | Reconnect only if still needed |
| 1009 | Message too large | Fix the bug; reconnect with backoff |
| 4400 | `PROTOCOL_ERROR` (schema, binary frame, `id` missing) | Reconnect with backoff |
| 4401 | `AUTH_REQUIRED` (ticket invalid, expired or reused; session invalid) | Refresh the session, then reconnect |
| 4403 | `FORBIDDEN` (device revoked, account inactive) | Stop |
| 4408 | `TIMEOUT` (first frame, heartbeat, slow consumer) | Reconnect with backoff |
| 4409 | `REPLACED` (same `instance_id` connected again) | Stop this socket |
| 4429 | `RATE_LIMITED` / `LIMIT` | Reconnect after backoff, with a 30 s minimum |
| 4500 | `INTERNAL` | Reconnect with backoff |
| 1001 | Server shutdown | Reconnect with backoff |

## 7. Signed advert

```json
{
  "format": "atermius-remote-advert-v1",
  "account_id": "uuid",
  "device_id": "uuid",
  "seq": 17,
  "issued_at": "ts",
  "remote_access": true,
  "locked": false,
  "session_sync": false,
  "pin_required": true,
  "pin_locked": false,
  "features": ["attach_desktop", "attach_terminal", "console", "egress", "serial", "server_desktop"],
  "device_name": "Office PC",
  "platform": "windows",
  "app_version": "1.0.6+7"
}
```

**Field rules**
- `seq` is a strictly increasing integer of at least 1. It is persisted on the device in its remote-access settings file, which is scoped by server space, account and device id.
- `locked: true` means the workspace on the device is locked (design §7.3b). The server treats the device as not accepting, exactly as for `remote_access: false`.
- `pin_locked: true` means new PIN handshakes are refused now: during a temporary lockout (`PIN_LOCKED`) and after a hard lock (`PIN_HARD_LOCKED`) (design §7.11). The target advertises again when a temporary lockout ends. Requesters show it but still dial: the handshake `reject` says which lock applies, and a resumable grant still connects.
- `features` is a sorted set drawn from `attach_desktop`, `attach_terminal`, `console`, `egress`, `serial`, `server_desktop`, `session_preview` (§10.2b; native targets only) and `spawn_session` (§14.8; native targets only); unknown values are ignored by readers, and requesters treat a missing `spawn_session` or `session_preview` as an older target. (`attach_files` is reserved and not sent in v1.) The server validates only the name syntax and count, so a new feature needs no server change. (The example above is the §18 advert vector and keeps its original feature set.)
- `device_name` is 1–64 characters with no control characters.
- `remote_access: false` requires `session_sync: false`.
- The JCS form of the advert must be at most 4096 bytes.

**Signature**
- `signature = Ed25519(device_signing_secret, "atermius-remote-advert-v1\x00" || JCS(advert))`, encoded as `b64u(64)`.
- The server verifies it against `devices.signing_public_key` of the socket's device and checks that `account_id` and `device_id` equal the socket's own.
- Requesters verify it against their pinned copy of the device key before trusting `pin_required` or `features`.
- Requesters persist the highest verified `seq` per device, with that advert and its signature, and ignore any advert with a lower `seq`. A server that replays an older, validly signed advert therefore cannot roll back `pin_required` (§10.9).

## 8. Session state entry

```json
{
  "session_id": "uuid",
  "protocol": "ssh",
  "kind": "host",
  "state": "connected",
  "attachable": true,
  "via": "local",
  "started_at": "ts",
  "vault_id": "uuid | null",
  "host_id": "uuid | null",
  "viewers": 0,
  "remote_controller": false,
  "spawned_by": "uuid | null",
  "label_ct": "b64u | null"
}
```

| Field | Values |
|---|---|
| `protocol` | `"ssh"`, `"telnet"`, `"rdp"`, `"vnc"`, `"adb"`, `"console"` or `"serial"` |
| `kind` | `"host"`, `"quick"` or `"console"` |
| `state` | `"connecting"`, `"connected"`, `"reconnecting"` or `"disconnected"` |
| `via` | `"local"`, `"server"` or `"device"` |
| `viewers` | 0–4 |

- `vault_id` and `host_id` are opaque record ids, or null for quick connect and console sessions.
- No plaintext label, address, username, port, path or output is ever included.
- `label_ct` is the node label sealed for devices of the same account only, so a requester can show which node a quick-connect or console session is connected to:
  - `K_label = HKDF-SHA256(ikm = account_key, salt = UTF-8("atermius-ra-v1 label"), info = UTF-8(account_id), 32)`, where `account_key` is the account key every unlocked device of the account holds and the server never sees;
  - `label_ct = b64u(nonce(24) || XChaCha20-Poly1305(K_label, nonce, aad = UTF-8("atermius-ra-v1 label|" + device_id + "|" + session_id), UTF-8(label)))`;
  - the label is the Host name for Host sessions, `user@address:port` for quick connect, the shell name for local shells and `port · baud` for serial; at most 256 bytes before sealing, so `label_ct` is at most 400 characters;
  - readers that cannot open it (wrong key, tampering) show the protocol only. It is optional: a target that is locked or has no account key sends `null`.
- The server adds `instance_id` when it serves an entry (§4.1, §6.4).

## 9. Link WebSocket `/remote/v1/link`

### 9.1 Connect and pairing

**First frame (client → server)**, text, at most 1024 bytes, within 10 s:
```json
{ "type": "link", "v": 1, "ticket": "t43" }
```
The ticket decides the socket's role (`link_requester` or `link_target`). The target ticket is accepted only from the device and session it was issued to. Until this frame is processed the socket holds only a pre-auth permit (§3).

**Pairing**
- While the peer has not arrived, the server may send `{"type":"waiting"}`.
- Once both sockets are connected, the server sends each side:
  ```json
  {
    "type": "linked",
    "link_id": "uuid",
    "role": "requester",
    "terminator": "device",
    "peer": { "device_id": "uuid", "instance_id": "iid | null", "kind": "device" },
    "max_frame_body": 32784
  }
  ```
  `role` is `"requester"` or `"target"`, and `terminator` is `"device"` or `"server"`.
- After `linked`, only binary frames are allowed; a text frame closes the link with `4400`.
- If the peer does not arrive within 20 s, the waiting socket closes with `4408` and code `REMOTE_TARGET_TIMEOUT`.

**Size limits.** The maximum WebSocket message is 36,864 bytes. A frame body is at most 32,784 bytes: a payload of up to 32,768 bytes plus a 16-byte tag.

**Liveness.** The server Pings each socket every 30 s and closes after 75 s without a Pong.

### 9.2 Binary frame layout

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `version` = `0x01` |
| 1 | 1 | `type` (§9.3) |
| 2 | 4 | `channel_id`, u32 big-endian |
| 6 | 8 | `seq`, u64 big-endian |
| 14 | n | `body` |

**`seq`**
- Each direction keeps its own counter, starting at 0 with the first binary frame that side sends.
- Every frame increments it by exactly 1.
- The server and the receiving peer both close the link with `4400` on any gap, duplicate or decrease.

**`body`**
- HELLO bodies are plaintext JSON on every link (§10).
- On a device-terminated link, after the handshake, every other body is `AEAD(plaintext)` (§11).
- On a server-terminated link (§15), no body is encrypted.

### 9.3 Frame types and server-enforced rules

| Type | Name | Channel | Sender | Body (plaintext) |
|---|---|---|---|---|
| `0x01` | HELLO | 0 | both | handshake JSON (§10) |
| `0x02` | OPEN | odd ≥ 1, new | requester | JSON (§13) |
| `0x03` | ACCEPT | pending | target | JSON (§13) |
| `0x04` | REJECT | pending | target | JSON `{"code":"…"}` |
| `0x05` | DATA | open | both | bytes |
| `0x06` | WINDOW | open | both | u32 BE credit increment (1 … 2^31−1) |
| `0x07` | CLOSE | open or pending | both | JSON `{"code":"…"}` |
| `0x08` | CTRL | 0 or open | both | JSON object with a `"t"` field |
| `0x09` | PING | 0 | both | 8 bytes (opaque) |
| `0x0A` | PONG | 0 | both | echo of the PING body |
| `0x0F` | LINK_CLOSE | 0 | both | JSON `{"code":"…"}` |

The server tracks each channel's state from the frame types alone; it never decrypts. It **forwards every frame it accepts, in order, and never drops an individual frame**: on device-terminated links the receiver requires `seq` to be exactly the previous value + 1, so a dropped frame would break the link anyway. Anything the server will not forward is a violation that closes the link. Its rules:

1. **Handshake phase.** HELLO frames may be sent only before the first non-HELLO frame from that side.
   - Requester: the first non-HELLO frame it may send is OPEN or CTRL (channel 0).
   - Target: CTRL (channel 0) or ACCEPT/REJECT.
2. **OPEN**
   - only from the requester;
   - `channel_id` must be odd and never used before on this link;
   - at most 16 channels open or pending at a time.
3. **ACCEPT and REJECT**
   - only from the target, and only for a channel that is pending (or pending and already closed by the requester, see 5);
   - REJECT closes the channel.
4. **DATA, WINDOW and CTRL (channel ≠ 0)** from side *s*: only on an open channel that *s* has not closed yet. Frames from the other side that were in flight when *s* sent CLOSE are still valid and forwarded.
5. **CLOSE.** Per channel the server keeps `pending → open → closing(by r|t) → closed`.
   - CLOSE from *s* on a pending or open channel moves it to `closing(s)`; CLOSE from the other side then moves it to `closed`.
   - A requester CLOSE that crosses the target's REJECT (the channel is already closed by REJECT) is forwarded once; any later frame on that channel is a violation.
   - After `closed`, any frame on that channel id is a violation.
6. **LINK_CLOSE.** The sender sends LINK_CLOSE and then closes **its own** WebSocket with the close code mapped from its code (§16.2). The server forwards the LINK_CLOSE frame to the peer and then closes the peer socket with the same close code if it is one of `1000`, `4400`, `4403`, `4408`, `4500`, otherwise with `4410`. After the handshake the LINK_CLOSE body is sealed (§11); the server never decrypts it and maps only from the sender's close code. The server may parse the body only of a LINK_CLOSE sent during the handshake phase, which is plaintext, and uses it for logging only.
7. **Server-terminated links** (§15) have extra rules, which the target enforces (§10.6): the server endpoint sends `server_open` and exactly one OPEN.

Any violation closes the link with `4400`.

**Other server limits**
- A link with no open channels for 120 s closes with `4408 IDLE`. The idle timer starts only once **both** sides have sent a non-HELLO frame. Before that the handshake phase is capped at 150 s (target handshake timeout 120 s plus margin), after which the link closes with `4408`.
- A link's lifetime is at most 24 h; it then closes with `4408 LIFETIME`.
- A link carries at most 16 GiB in total; it then closes with `4429 BYTES`.
- Forwarding uses awaited writes with a 30 s timeout per frame; a timeout closes the link with `4408`.

### 9.4 Link close codes

When the **server** decides to close a link (violation, timeout, revocation, `DELETE`, limits), it applies the code to both sockets. When a **peer** closes, rule 6 of §9.3 applies: the closing side uses the mapped code on its own socket, and the server closes the other socket with the same code if it is in `{1000, 4400, 4403, 4408, 4500}`, otherwise with `4410`. A peer socket that closes without LINK_CLOSE causes `4410` on the other socket.

| Code | Reason |
|---|---|
| 1000 | Normal (`LINK_CLOSE` with `LINK_CLOSED`) |
| 4400 | Protocol violation (header, seq, channel state, size, text frame) |
| 4401 | Ticket invalid or expired, or session invalid |
| 4403 | Revoked or refused: `REMOTE_ACCESS_OFF`, `DEVICE_LOCKED`, `GRANT_REVOKED`, `PEER_DENIED`, device revoked, declined offer, handshake reject |
| 4404 | Peer device removed |
| 4408 | Timeouts: first frame, pairing, handshake phase (150 s at the server, 120 s at the target), idle, lifetime, write stall |
| 4409 | Replaced or duplicate |
| 4410 | Closed by `DELETE /api/v1/remote/links/{id}`, or the peer closed without a mappable code |
| 4429 | Limits (bytes, rate) |
| 4500 | Internal |

## 10. Handshake

The handshake runs in HELLO frames on channel 0. Each body is the JCS encoding of the JSON object. The requester and the target keep a running transcript (§10.7).

### 10.1 `client_hello` (requester → target)

```json
{
  "msg": "client_hello",
  "v": 1,
  "suite": "RA1-X25519-SHA256-XCHACHA20POLY1305",
  "mode": "full",
  "link_id": "uuid",
  "account_id": "uuid",
  "requester_device_id": "uuid",
  "requester_platform": "linux",
  "target_device_id": "uuid",
  "eph": "b64u(32)",
  "nonce": "b64u(32)",
  "grant_id": "b64u(16)",
  "pin_methods": ["SRP6A-2048-SHA256-ARGON2ID13"],
  "time": "ts",
  "sig": "b64u(64)"
}
```

- `mode` is `"full"`, `"resume"` or `"preview"`. A requester sends `"preview"` only to a target whose advert lists the `session_preview` feature (§7); older targets would reject it with `PROTOCOL_ERROR`. See §10.2b.
- `grant_id` is present if and only if `mode` is `"resume"`. Like every HELLO body it is plaintext, so the server sees it; it is useless without the grant secret.
- `requester_platform` is the requester's own `platform` value (§1).
- `sig = Ed25519(requester_signing_sk, "atermius-ra-v1 client_hello\x00" || JCS(object without "sig"))`.

The target checks, in order:
1. `suite` and `v`.
2. `link_id` equals the link.
3. `account_id` equals its own account.
4. `target_device_id` equals itself.
5. `requester_device_id` equals `linked.peer.device_id` and is an active device in `GET /api/v1/devices`.
6. The signature verifies with the pinned key (§10.9).
7. `|time − now| ≤ 300 s`.
8. **Replay guard.** Neither `(requester_device_id, nonce)` nor `link_id` has been seen in a `client_hello` in the last 15 min. The guard is shared by every instance of the target device (design §7.11), so a recorded `client_hello` cannot be replayed into a new offer that reuses the `link_id`. One link may carry up to 3 `client_hello` messages, each with a fresh nonce; the `link_id` entry is recorded at the first one and only that link may continue to use it.
9. **Requester state** (design §7.13). A requester on the target's deny list is rejected with `PEER_DENIED`.
10. Handshake rate limits (design §7.11).

Failures reject with `ACCOUNT_MISMATCH`, `PEER_UNKNOWN`, `PEER_KEY_CHANGED`, `BAD_SIGNATURE`, `UNSUPPORTED_SUITE`, `HELLO_REPLAYED`, `PEER_DENIED` or `HANDSHAKE_RATE_LIMITED`.

The target treats the requester as **Web** if `requester_platform`, the platform pinned with its key, or the directory's current platform says `web`.

A link may carry at most 3 `client_hello` messages. Each one restarts the transcript.

### 10.2 `target_hello` (target → requester)

```json
{
  "msg": "target_hello",
  "v": 1,
  "link_id": "uuid",
  "ch": "b64u(32)",
  "eph": "b64u(32)",
  "nonce": "b64u(32)",
  "auth": "pin",
  "pin": {
    "method": "SRP6A-2048-SHA256-ARGON2ID13",
    "argon_salt": "b64u(16)",
    "argon_ops": 3,
    "argon_mem": 67108864,
    "srp_salt": "b64u(32)",
    "B": "b64u(256)"
  },
  "policy": { "grant_ttl": 28800, "idle_ttl": 1800 },
  "sig": "b64u(64)"
}
```

- `ch = SHA-256(client_hello body bytes)`.
- `auth` values (the decision table is design §7.13):

  | `auth` | When | `pin` present |
  |---|---|---|
  | `"none"` | full mode, PIN off, requester on the target's allow list | no |
  | `"approval"` | full mode, PIN off, requester not yet allowed: the target asks its local user (≤ 60 s) | no |
  | `"pin"` | full mode, PIN on | yes |
  | `"resume"` | valid grant | no |
  | `"preview"` | preview mode, the requester may preview (§10.2b) | no |

- `policy.grant_ttl` is `0` for Web requesters: no resumable grant is issued (§12).
- `sig = Ed25519(target_signing_sk, "atermius-ra-v1 target_hello\x00" || JCS(object without "sig"))`.
- The requester verifies the signature with the pinned target key, and checks `ch`, `link_id` and `eph`.

**Downgrade and first-contact protection (requester side).** Let `pinned` be the requester's key pin record for the target (§10.9) and `advert` the highest-`seq` verified advert it holds.

| Condition when `auth` is `"none"` or `"approval"` | Requester action |
|---|---|
| `advert.pin_required` is true | Refresh the directory once. If a verified advert with a higher `seq` now says `pin_required: false`, continue with the next rows; otherwise abort with `PIN_REQUIRED`. |
| `pinned.pin_seen` is true (a PIN handshake with this target succeeded before) | Ask the user, pane-scoped: "PIN protection is off on <device> now. Continue?" (`RemotePromptKind.pinTurnedOff`). Decline → `PIN_REQUIRED`. Confirm → clear `pin_seen`. Never continue silently. |
| `pinned.confirmed` is false (key learnt from the directory, never PIN-verified, never confirmed) | Ask the user, pane-scoped: "Unverified device <name> · <fingerprint>" (`RemotePromptKind.unverifiedDevice`). Decline → `UNVERIFIED_DECLINED`. Confirm → set `confirmed`. |

With `auth: "pin"` no confirmation is needed: a successful SRP exchange proves that the target holds the verifier, so it authenticates the target to the requester as well. On success the requester sets `pin_seen` and `confirmed`.

### 10.2b Preview links (`mode: "preview"`, design §7.8a)

A preview link shows the target's shared sessions as live, view-only thumbnails without asking for the PIN.

- The target answers `auth: "preview"` only to a **native** requester (never Web) that is not denied and that **authenticated in full** on this target (PIN, approval or allow list, or a resume of such a grant) under the target's current revocation epoch and PIN generation. The target records that pair per requester (`settings.json` `requesters.<id>.preview`) after every successful full or resumed handshake. With the PIN off, a requester on the allow list may also preview. Anything else is rejected with `PREVIEW_NOT_ALLOWED`. The target never prompts its user for a preview.
- No PIN and no prompt on the requester either: the keys come from the X25519 exchange alone (`ikm = X25519(eph)`), both sides still sign their HELLO with their pinned keys, and `finished` follows `target_hello` directly.
- `policy.grant_ttl` is `0` and no CTRL `grant` is sent: a preview link never leaves a resumable grant behind. The target issues a non-resumable grant of tier `preview` for the link.
- A preview grant may only `OPEN` `attach.terminal` or `attach.desktop` with `mode: "view"`; anything else is REJECTed with `FEATURE_OFF`, and CTRL `control` requests are denied. Preview viewers are kept apart from ordinary viewers: they do not replace the requester's ordinary viewer of the same session (only another preview), they are not counted in the session state's `viewers`, and each session allows 8 of them besides the 4 ordinary viewers.
- The requester keeps preview links apart from its ordinary links (the link pool keys them separately) and never reuses one for another channel.

### 10.2a `approval_ok` (target → requester, `auth: "approval"` only)

```json
{ "msg": "approval_ok" }
```
The target sends it once its local user allows the requester. A denial is `reject{PEER_DENIED}` (the requester is put on the deny list); no answer within 60 s, or no UI to ask in, is `reject{PEER_NOT_ALLOWED}`. While waiting, the requester shows "Waiting for <device> to allow this device".

### 10.3 `pin_proof` and `pin_ok`

Requester → target:
```json
{ "msg": "pin_proof", "A": "b64u(256)", "M1": "b64u(32)" }
```

Target → requester, on success:
```json
{ "msg": "pin_ok", "M2": "b64u(32)" }
```

On failure the target sends `reject` (§10.5) with `PIN_INVALID`, `PIN_LOCKED`, `PIN_HARD_LOCKED` or `PIN_CHANGED`, and a new `client_hello` may follow.

**Target processing order for `pin_proof`** (closes the lockout race):
1. Take the PIN-record lock (design §7.11), which is shared by every instance of the device. Proofs are therefore verified one at a time per device.
2. Re-read the PIN record. If its `generation` differs from the one used for `target_hello`, reject with `PIN_CHANGED`. If a lockout is active, reject with `PIN_LOCKED` or `PIN_HARD_LOCKED`; this does not count as a failure.
3. Increment the failure counters and write the record **before** verifying.
4. Compute the expected `M1` locally and compare the 32 bytes in constant time. Do not use pointycastle `verifyClientEvidenceMessage`, which compares `BigInt` values.
5. On success, roll the consecutive counter back to 0 (the 24 h log entry added in step 3 is removed again), write the record, release the lock and send `pin_ok`. On failure, release the lock and send `reject`.

**Requester rules for the PIN.**
- The PIN is never stored on the requester. Each full PIN handshake uses fresh user input. At most one full handshake is retried automatically (after `GRANT_UNKNOWN` or a stale advert), and it prompts again.
- A `pin_ok` whose `M2` does not verify ends the attempt with `TARGET_UNVERIFIED` ("Couldn't verify <device>; it may be impersonated") and is never retried automatically.
- The requester allows at most 5 failed PIN attempts (`PIN_INVALID` or `TARGET_UNVERIFIED`) per target device per 15 min, then stops prompting with `PIN_ATTEMPTS_EXHAUSTED`. This bounds online guesses by an impostor target, whose wrong answers do not reach the real target's lockout.

### 10.4 `finished`

Requester first:
```json
{ "msg": "finished", "mac": "b64u(32)" }
```
Then the target sends its own `finished`.

After both Finished messages verify, a full-mode handshake ends with the target sending the encrypted CTRL `grant` (§12).

### 10.5 `reject` (target → requester)

```json
{ "msg": "reject", "code": "PIN_INVALID", "attempts_left": 2, "retry_after": 30 }
```
- `attempts_left` is present for `PIN_INVALID` before the backoff starts.
- `retry_after` (seconds) is present for `PIN_LOCKED` and `HANDSHAKE_RATE_LIMITED`.
- The other codes are §16.1 handshake codes.
- After a `reject`, the target closes the link with `4403` if no new `client_hello` arrives within 30 s, or after the third attempt. After `PEER_DENIED`, `PEER_NOT_ALLOWED`, `HELLO_REPLAYED` or `BAD_SIGNATURE` it closes at once.

### 10.6 `server_open` / `server_ok` (server-terminated links only)

Server → target:
```json
{ "msg": "server_open", "v": 1, "link_id": "uuid", "token": "t43", "on_behalf_of": "uuid", "protocol": "rdp" }
```

The target checks that the token:
- exists and is unexpired and unused;
- was issued to a grant whose requester is `on_behalf_of`, and that grant is still valid and its requester is not denied;
- was issued for this `protocol`.

On success it consumes the token and replies:
```json
{ "msg": "server_ok" }
```
Otherwise it sends `reject` with `SERVER_GRANT_INVALID` and closes the link.

There are no keys, no encryption and no Finished on these links.

**Server-terminated link invariant.** The target's link dispatcher (slice C2) enforces this for the whole link, before any channel handler runs. On these links the server is the requester endpoint and sends plaintext, so nothing else on the link is trusted:

| Link `terminator` (from `link.offer` and `linked`) | Accepted | Anything else |
|---|---|---|
| `server` | Exactly one HELLO `server_open` as the first frame. After `server_ok`: **exactly one** OPEN, which must be `kind: "egress.tcp"` on channel 1; then DATA, WINDOW, CTRL `eof` and CLOSE on channel 1, plus PING/PONG and LINK_CLOSE on channel 0. | `client_hello`, a second `server_open`, any CTRL on channel 0 (for example `server_grant.request`), any other OPEN kind (`spawn.console`, `attach.*`, `list.serial_ports`, `session.end`) or a second OPEN: REJECT `UNSUPPORTED_KIND` if it was an OPEN, then LINK_CLOSE `PROTOCOL_ERROR` and close `4400`. |
| `device` | HELLO `client_hello` and the handshake of §10.1–§10.5 | `server_open`: `reject{PROTOCOL_ERROR}`, then close `4400`. |

The link is bound to the consumed token's grant. The target closes it with LINK_CLOSE `GRANT_REVOKED` when that grant is revoked or expires, when the requester is denied, and on Remote Access off or lock. `host`, `port` and `protocol` for the single egress come only from the token (§14.1).

### 10.7 Transcript and key schedule

**Transcript.** `th(n)` is the SHA-256 of the concatenation, over the first *n* handshake messages, of `u32be(len(body)) || body`. Count every handshake message from the current `client_hello` onwards, including both Finished messages.

**Shared secret**
- `ss = X25519(eph_sk_self, eph_pk_peer)`.
- Abort with `PROTOCOL_ERROR` if `ss` is all zero.

**Input key material**

| Mode | `ikm` |
|---|---|
| full, `auth: none` or `approval` | `ss` |
| full, `auth: pin` | `ss` ‖ `K_srp` (32 bytes, §10.8) |
| resume | `ss` ‖ `grant_secret` (32 bytes) |

**Derivation.** `HKDF(ikm, salt, info, L)` is HKDF-SHA256 with extract and expand. `link_salt` is the 16 raw bytes of the `link_id` UUID.

| Value | Derivation |
|---|---|
| `th_h` | The transcript after the last of `target_hello`, `approval_ok` (auth `approval`) or `pin_ok` (auth `pin`) |
| `ms` | `HKDF(ikm, th_h, "atermius-ra-v1 master", 32)` |
| `fk_r` | `HKDF(ms, link_salt, "atermius-ra-v1 finished r", 32)` |
| `fk_t` | `HKDF(ms, link_salt, "atermius-ra-v1 finished t", 32)` |
| requester `finished.mac` | `HMAC-SHA256(fk_r, th_h)` |
| target `finished.mac` | `HMAC-SHA256(fk_t, th(h+1))`, a transcript that includes the requester's Finished |
| `k_r2t` | `HKDF(ms, link_salt, "atermius-ra-v1 key r2t", 32)` |
| `iv_r2t` | `HKDF(ms, link_salt, "atermius-ra-v1 iv r2t", 16)` |
| `k_t2r` | `HKDF(ms, link_salt, "atermius-ra-v1 key t2r", 32)` |
| `iv_t2r` | `HKDF(ms, link_salt, "atermius-ra-v1 iv t2r", 16)` |
| `grant_secret` (full mode only) | `HKDF(ms, link_salt, "atermius-ra-v1 grant", 32)` |

Both sides keep `grant_secret` with the `grant_id`. The requester's copy is the resumption secret, kept in memory only. Web requesters get no `grant` CTRL (`grant_ttl: 0`), so they never hold one. Exception: the headless Linux tool keeps it on disk (0600) because each of its connections is a separate process; it honours `expires_at` and `idle_ttl` locally and deletes it on sign-out (design §7.12).

All MAC comparisons are constant-time.

### 10.8 SRP-6a parameters

These follow pointycastle 4.0.0 `SRP6Util` (BouncyCastle semantics).

- **Group.** RFC 5054 2048-bit `N` with `g = 2`. `PAD(x)` is big-endian, left-padded to 256 bytes.
- **Hash.** `H` is SHA-256.
- **Identity.** `I = UTF-8("atermius-remote-pin-v1:" + account_id + ":" + target_device_id)`.
- **Stretched password.** `P = UTF-8(b64u(Argon2id13(NFKC(pin) as UTF-8, argon_salt, opslimit = argon_ops, memlimit = argon_mem, outlen 32))))`.
- **Derived values**

  | Value | Formula |
  |---|---|
  | `x` | `H(srp_salt ‖ H(I ‖ ":" ‖ P))` |
  | `v` | `g^x mod N`, stored on the target only |
  | `k` | `H(PAD(N) ‖ PAD(g))` |
  | `u` | `H(PAD(A) ‖ PAD(B))` |
  | `B` | `k·v + g^b mod N` |
  | `S` (requester) | `(B − k·g^x)^(a + u·x) mod N` |
  | `S` (target) | `(A·v^u)^b mod N` |
  | `M1` | `H(PAD(A) ‖ PAD(B) ‖ PAD(S))` |
  | `M2` | `H(PAD(A) ‖ PAD(M1) ‖ PAD(S))` |
  | `K_srp` | `H(PAD(S))` |

  `M1`, `M2` and `K_srp` are sent or used as 32-byte big-endian values.
- **Checks.** The requester rejects `B mod N = 0`, and the target rejects `A mod N = 0`. Both reject `u = 0`. Private values `a` and `b` are 256-bit, as in pointycastle.
- **Parameter bounds.** The requester refuses `argon_mem` outside 64 MiB … 256 MiB, or `argon_ops` outside 3 … 10.

### 10.9 Peer key pinning

Each device keeps one pin record per peer `device_id` in `peers.json` (design §16), scoped by server space, account and its own device id. Both roles use it: requesters for targets, targets for requesters.

```json
{
  "key": "b64u(32)",
  "platform": "windows",
  "source": "enrollment",
  "confirmed": true,
  "pin_seen": false,
  "advert": { "...": "§7 advert" },
  "advert_signature": "b64u(64)",
  "advert_seq": 17,
  "first_seen": "ts"
}
```

- **Seeding from enrollment.** When this device approves a new device, it pins the key from the device card it signed. When this device completes its own enrollment, it pins the approver's key that verified the approval certificate. Both are written with `source: "enrollment"`, `confirmed: true`, before any directory read.
- **Trust on first use.** Any other key is pinned the first time it is read from `GET /api/v1/devices`, with `source: "directory"` and `confirmed: false`. The platform seen at that moment is pinned with it.
- **Never unpinned.** A later directory key that differs causes `PEER_KEY_CHANGED` for ever; there is no automatic or manual repinning in v1. A device that disappears from the directory (revoked) keeps its record, so a device id that is re-activated later (for example by cancelling an account deletion) cannot bring a new key. Device ids are never reused.
- **`confirmed`** becomes true after a successful PIN handshake with that peer, after the local user confirms an unverified device (§10.2), or by enrollment seeding.
- **`pin_seen`** (requester side) becomes true after a successful PIN handshake with that target (§10.2).
- **`advert_seq`** is the highest verified advert `seq`; lower ones are ignored (§7).
- **Fingerprint.** The short fingerprint shown in the UI is `SHA256:` followed by the first 16 characters of the unpadded standard base64 of SHA-256(signing public key), the same format as the existing `publicKeyFingerprint` truncated.

## 11. Post-handshake AEAD and replay protection

This section applies to device-terminated links once a side's Finished has been sent. That covers every non-HELLO frame (OPEN, ACCEPT, REJECT, DATA, WINDOW, CLOSE, CTRL, PING, PONG and LINK_CLOSE), as well as a LINK_CLOSE sent after the handshake.

```
key   = k_r2t (requester→target) | k_t2r (target→requester)
iv    = iv_r2t | iv_t2r
nonce = iv (16 bytes) || seq (u64 BE, the header's seq)      -- 24 bytes
aad   = "ARL1" (4 ASCII bytes) || link_id (16 raw bytes) || header (14 bytes)
body  = XChaCha20-Poly1305-IETF(key, nonce, aad, plaintext) (ciphertext || 16-byte tag)
```

- **Errors.** An authentication failure, a `seq` that is not exactly the previous value + 1, or an unexpected type is fatal: the receiver sends `LINK_CLOSE{PROTOCOL_ERROR}` (if possible) and closes the WebSocket with `4400`.
- **Frames before the handshake.** A LINK_CLOSE sent before the handshake completes is plaintext, and only its `code` is trusted for display.
- **Replay.** Keys are unique per link and per resume, because a fresh ephemeral key exchange happens each time. Together with strict sequencing, this makes replay or splicing across or within links impossible.

## 12. Link-scope CTRL messages (channel 0, encrypted)

| `t` | Direction | Fields |
|---|---|---|
| `grant` | target → requester | `grant_id` b64u(16), `expires_at` ts, `idle_ttl` int (seconds). Not sent to Web requesters. |
| `server_grant.request` | requester → target | `protocol` `"rdp"`\|`"vnc"`, `host` string (1–255), `port` int (1–65535). Accepted only from Web requesters on device-terminated links. |
| `server_grant` | target → requester | `token` t43, `expires_at` ts |
| `server_grant.denied` | target → requester | `code` (`TARGET_FORBIDDEN`, `FEATURE_OFF`, `LIMIT`) |
| `revoked` | target → requester | `code` (`GRANT_REVOKED`, `REMOTE_ACCESS_OFF`, `DEVICE_LOCKED`, `PEER_DENIED`, `PIN_CHANGED`), sent before LINK_CLOSE |

Unknown `t` values on channel 0 are ignored on device-terminated links. On server-terminated links any channel-0 CTRL is a violation (§10.6).

## 13. Channel lifecycle messages

**OPEN** (requester → target, encrypted JSON). Every OPEN carries:
- `"kind"` (§14);
- `"window"`, the requester's receive window in bytes: an integer from 4096 to 16,777,216.

Kind-specific fields are listed in §14.

**ACCEPT** (target → requester):
```json
{ "window": 1048576 }
```
plus kind-specific fields. The window rules are the same as for OPEN.

**REJECT:**
```json
{ "code": "…" }
```
The codes are in §16.1.

**CLOSE:**
```json
{ "code": "…" }
```

| Code | Meaning |
|---|---|
| `closed` | Normal close |
| `eof` | Normal end of stream |
| `replaced` | A newer duplicate attach replaced this channel |
| `ended` | The session ended on the target |
| `detached` | The viewer detached |
| `SLOW_CONSUMER`, `FEATURE_OFF`, `GRANT_REVOKED`, `REMOTE_ACCESS_OFF`, `DEVICE_LOCKED`, `PEER_DENIED`, `PROTOCOL_ERROR`, `TARGET_UNREACHABLE` | Errors |

**WINDOW.** The body is a u32 BE credit increment.
- A sender may not have more DATA payload bytes outstanding than the credit the receiver has granted. The initial credit is the window from OPEN or ACCEPT.
- Credit is returned once the data has been consumed: written and flushed to the sink, or delivered to the stream subscriber.
- Exceeding the credit gets `CLOSE{PROTOCOL_ERROR}`.

**DATA.** The body is 1 to 32,768 bytes of payload.

**PING / PONG** (channel 0) are optional application-level liveness checks. A PING must be answered within 10 s.

## 14. Channel kinds

**Authorization tiers.** Every OPEN on a device-terminated link carries the tier of the link's grant (design §7.13): `strong` (requester on the target's allow list, or PIN-verified and not Web) or `limited` (PIN-verified Web requester that is not on the allow list). `limited` links may open `egress.tcp`, `list.serial_ports` and `attach.terminal` / `attach.desktop` in `mode: "view"` only; `spawn.console`, `spawn.session`, `session.end`, `mode: "control"` and CTRL `control` `request` are rejected with `FEATURE_OFF`. Every handler re-checks the tier and `serverTerminated` itself; only `egress.tcp` ever runs on a server-terminated link.

### 14.1 `egress.tcp`

OPEN fields:
```json
{ "kind": "egress.tcp", "host": "db.lan", "port": 22, "protocol": "ssh", "window": 1048576 }
```
- `host` is 1–255 characters: a DNS name or an IP literal (IPv6 without brackets).
- `port` is 1–65535.
- `protocol` is `"ssh"`, `"telnet"`, `"vnc"`, `"rdp"` or `"tcp"`. It is used for display only.

Target behaviour:
1. Resolve `host` with the OS resolver (5 s timeout).
2. Try each address in order, skipping forbidden ones. Forbidden addresses are unspecified, multicast, broadcast, `169.254.169.254`, `100.100.100.200` and `fd00:ec2::254`, including IPv4-mapped forms. Port 0 is also forbidden.
3. Connect over TCP with `TCP_NODELAY` and a 15 s timeout.

ACCEPT:
```json
{ "window": 1048576, "address": "10.0.0.5", "family": "ipv4" }
```
`family` is `"ipv4"` or `"ipv6"`.

REJECT codes: `TARGET_FORBIDDEN`, `DNS_FAILED`, `TARGET_UNREACHABLE`, `TARGET_TIMEOUT`, `FEATURE_OFF`, `CHANNEL_LIMIT`.

DATA carries raw TCP bytes in both directions. CTRL `{"t":"eof"}` half-closes the sender's direction. A channel whose direction reached EOF on both sides is closed with CLOSE `eof`.

On a server-terminated link, the only OPEN allowed is `{"kind":"egress.tcp","window":n}` on channel 1 (§10.6). The target takes `host`, `port` and `protocol` from the consumed server grant token; any `host` or `port` field in the OPEN is ignored. The floor above applies again at dial time.

### 14.2 `attach.terminal`

OPEN fields:
```json
{
  "kind": "attach.terminal",
  "session_id": "uuid",
  "mode": "view",
  "columns": 120,
  "rows": 40,
  "encoding": "utf8",
  "window": 262144
}
```
- `mode` is `"view"` or `"control"`.
- `encoding` is `"utf8"` or `"raw"`. Use `raw` only for serial sessions.
- `columns` is 1–500 and `rows` is 1–300.

ACCEPT:
```json
{
  "window": 262144,
  "columns": 120,
  "rows": 40,
  "history_bytes": 52341,
  "sequence": 9912,
  "controller": "none",
  "protocol": "ssh"
}
```
`controller` is `"local"`, `"you"`, `"other"` or `"none"`.

REJECT codes: `SESSION_NOT_FOUND`, `SESSION_NOT_ATTACHABLE`, `FEATURE_OFF` (Session Sync off), `CHANNEL_LIMIT` (more than 4 viewers).

**Target → requester stream**
1. `history_bytes` of DATA, the terminal history snapshot, which is at most 512 KiB.
2. CTRL `{"t":"live","sequence":n}`.
3. Live output DATA.

**Requester → target DATA** is terminal input, at most 8 KiB per frame and at most 64 KiB/s. It is accepted only while the requester holds the controller lease; otherwise it is dropped and answered with CTRL `{"t":"control","state":"denied","code":"CONTROL_BUSY"}`.

**CTRL messages**

| `t` | Direction | Fields |
|---|---|---|
| `resize` | requester → target | `columns`, `rows`. Applied only to the lease holder while A's tab is hidden. |
| `control` | requester → target | `action`: `"request"` or `"release"`; `takeover`: bool |
| `control` | target → requester | `state`: `"granted"`, `"denied"`, `"revoked"` or `"none"`; `holder`: `"local"`, `"you"`, `"other"` or `"none"`; `code`? |
| `size` | target → requester | `columns`, `rows` (authoritative size) |
| `title` | target → requester | `text` (≤ 256) |
| `ended` | target → requester | `exit_code`? (int) — followed by CLOSE `ended` |

### 14.3 `attach.desktop`

OPEN fields:
```json
{
  "kind": "attach.desktop",
  "session_id": "uuid",
  "mode": "view",
  "max_fps": 8,
  "encodings": ["deflate", "raw"],
  "window": 4194304
}
```
`mode` is `"view"` or `"control"`, and `max_fps` is 1–15.

ACCEPT:
```json
{
  "window": 4194304,
  "width": 1920,
  "height": 1080,
  "encoding": "deflate",
  "controller": "none",
  "protocol": "rdp"
}
```

REJECT codes: `SESSION_NOT_FOUND`, `SESSION_NOT_ATTACHABLE` (no direct engine on the target, so no frame stream), `FEATURE_OFF`, `CHANNEL_LIMIT`.

**DATA (target → requester)** consists of binary records. All integers are big-endian.

| Record | Layout |
|---|---|
| `0x01` rect fragment | `u8 0x01, u32 frame, u16 rect, u16 x, u16 y, u16 w, u16 h, u8 enc (0 = raw, 1 = zlib-deflate), u8 format (0 = BGRA, 1 = RGBA), u32 total_len, u32 offset, bytes…` |
| `0x02` frame end | `u8 0x02, u32 frame, u16 width, u16 height` |

- The first frame after ACCEPT, and the frame after every `refresh`, is a full snapshot: one rect covering `(0, 0, width, height)`, in `format` RGBA (taken like the desktop-window broker: `display.layer(0).snapshot()` then `toByteData(rawRgba)`). Later frames carry BGRA dirty regions from `DesktopSession.frameUpdates`.
- Fragments of one rect have the same `(frame, rect)` and together cover `[0, total_len)`.
- The receiver composes a frame when `frame end` arrives.

**Receiver bounds** (a violation closes the channel with `CLOSE{PROTOCOL_ERROR}`):
- `width` and `height` in ACCEPT, CTRL `size` and `frame end` are 1–8192, and `frame end` must equal the current size.
- Every rect lies inside the frame: `x + w ≤ width` and `y + h ≤ height`, with `w, h ≥ 1`.
- For `raw`, `total_len = w·h·4`. For `deflate`, `total_len ≤ min(w·h·4 + 1024, 64 MiB)`, and the inflated size must equal `w·h·4`, which is itself at most 64 MiB per rect (larger rects are split by the sender).
- Inflation uses a bounded, chunked decoder that stops as soon as the output would exceed `w·h·4`.
- The sum of `total_len` over the rects of one pending frame is at most 2 × `width·height·4`.
- `offset + fragment length ≤ total_len`, fragments do not overlap, and a frame with incomplete rects at `frame end` is a violation.

**CTRL (requester → target)**

| `t` | Fields |
|---|---|
| `ack` | `frame` |
| `refresh` | (none) |
| `key` | `keysym` int, `down` bool |
| `mouse` | `x`, `y`, `buttons` (bit mask) |
| `wheel` | `x`, `y`, `dx`, `dy` |
| `paste` | `text`, at most 64 KiB |
| `control` | as in §14.2 |

Input, `paste` and `control.request` are honoured only for the lease holder.

**CTRL (target → requester)**

| `t` | Fields |
|---|---|
| `size` | `width`, `height` |
| `control` | as in §14.2 |
| `clipboard` | `text`, at most 64 KiB, sent to the lease holder only |
| `ended` | (none) |

**Pacing.** The target sends at most `max_fps` frames per second and keeps at most 2 frames unacknowledged. While it waits, it copies dirty regions into a per-attach pending list of at most 8 MiB; when the list would exceed that, it drops the list and sends a full snapshot next (latest wins).

### 14.4 `attach.files` (reserved)

The kind name `attach.files` and the feature `attach_files` are reserved. v1 targets reject the kind with `UNSUPPORTED_KIND`. SFTP and SCP through a remote client use `egress.tcp`: the requester runs its own SSH connection through the target, with its own vault credentials (design I33).

### 14.5 `spawn.console`

OPEN fields:
```json
{ "kind": "spawn.console", "shell": true, "columns": 120, "rows": 40, "window": 262144 }
```
```json
{ "kind": "spawn.console", "serial": { "port": "/dev/ttyUSB0", "baud": 115200 }, "columns": 120, "rows": 40, "window": 262144 }
```
- Exactly one of `shell` or `serial` is present.
- `baud` is 50–4,000,000.
- `serial.port` must **exactly** equal a `path` in the target's current `list.serial_ports` result (computed again for every OPEN) whose `available` is true (a `busy` port gets `SERIAL_BUSY`). The target then opens it with `O_NOCTTY | O_NONBLOCK` and requires `isatty`/`tcgetattr` to succeed (POSIX), or accepts only `COMn` or `\\.\COMn` (Windows). Anything else is `SERIAL_UNAVAILABLE`. The target never follows a requester-supplied path to a regular file, a pipe or a pseudo-terminal.
- On Android the target opens only adapters that already have USB permission; it never shows the system permission prompt for a remote request.
- Requires the `strong` tier.

ACCEPT:
```json
{
  "window": 262144,
  "session_id": "uuid",
  "columns": 120,
  "rows": 40,
  "history_bytes": 0,
  "sequence": 0,
  "controller": "you",
  "protocol": "console"
}
```
`protocol` is `"console"` or `"serial"`. Serial channels use the `raw` encoding.

After ACCEPT the channel behaves exactly like `attach.terminal` in `control` mode.

REJECT codes: `CONSOLE_UNSUPPORTED`, `SERIAL_UNAVAILABLE`, `SERIAL_BUSY`, `FEATURE_OFF`, `CHANNEL_LIMIT` (more than 8 spawned sessions).

### 14.6 `list.serial_ports`

OPEN:
```json
{ "kind": "list.serial_ports", "window": 65536 }
```

ACCEPT:
```json
{ "window": 65536, "ports": [ { "path": "COM3", "label": "USB Serial (COM3)", "available": true, "busy": false } ] }
```
The target then sends CLOSE `closed`. At most 64 ports are returned.

- `available` is false for an Android adapter without USB permission (checked without prompting). `busy` is true for a port that a tab on the target has open already; spawning on it gets `SERIAL_BUSY`, and the requester offers to attach to that session instead.
- Linux enumerates `/dev/ttyS*`, `/dev/ttyUSB*`, `/dev/ttyACM*`, `/dev/ttyAMA*` and `/dev/serial/by-id/*`. `/dev/pts/*` is listed only when the test-only switch `serialPortsIncludePtyForTesting` is set (slice T1); production builds never list it.

### 14.7 `session.end`

OPEN:
```json
{ "kind": "session.end", "session_id": "uuid", "window": 4096 }
```
This is allowed only for a session whose `spawned_by` is the requester's device; otherwise the target rejects with `SESSION_NOT_FOUND`.

ACCEPT:
```json
{ "window": 4096 }
```
The target closes the spawned session and then sends CLOSE `closed`.

### 14.8 `spawn.session`

The requester asks the target to open one of the account's saved SSH or Telnet Hosts **itself** (design §7.7a). The target resolves the Host in the Vault it has open and connects with its own copy of the Host and its credentials; nothing but the reference crosses the link. The session is an ordinary tab of the target, opened without being selected; the requester is attached to it in control mode.

OPEN fields:
```json
{
  "kind": "spawn.session",
  "vault_id": "uuid",
  "host_id": "record id",
  "protocol": "ssh",
  "columns": 120,
  "rows": 40,
  "session_id": "uuid",
  "window": 262144
}
```
- `vault_id` is a UUID (compared lowercased) and `host_id` is 1–64 characters: the Host record ids, the same ids the requester's vault holds.
- `protocol` is `"ssh"` or `"telnet"`; it must equal the target's copy of the Host.
- `columns` is 1–500 and `rows` is 1–300; both are optional (default 80 × 24).
- `session_id` is optional (1–64 characters): the session the requester was attached to before (reconnect). When the target still has that tab and opened it for this requester, the channel attaches to it and no new tab is opened; otherwise the field is ignored and the Host is opened again.
- Requires the `strong` tier (`FEATURE_OFF` otherwise) and is refused on server-terminated links (`UNSUPPORTED_KIND`). Session Sync is not required.
- At most 16 tabs opened by `spawn.session` may be open per requester device (`CHANNEL_LIMIT`).
- If the Host is missing from the target's open Vault (or its `protocol` differs), the target pulls its Vault once (≤ 5 s) before refusing, so a Host the requester has just saved is found.

ACCEPT:
```json
{
  "window": 262144,
  "session_id": "uuid",
  "state": "connecting",
  "reattached": false,
  "columns": 120,
  "rows": 40,
  "history_bytes": 0,
  "sequence": 0,
  "controller": "you",
  "protocol": "ssh"
}
```
`state` is the session's connect state (below). After ACCEPT the channel behaves exactly like `attach.terminal` in `control` mode (§14.2: history, live output, input under the lease, resize, `control`, `size`, `title`, `ended`), plus the CTRL messages below. The target's local keyboard is never blocked by the lease.

REJECT codes: `HOST_NOT_FOUND` (the target's open Vault is another one, or has no such Host, or its protocol differs), `HOST_UNAVAILABLE` (the target's workspace is locked or not open, the Host has port forwards there, or the tab closed again before it could be attached), `FEATURE_OFF` (`limited` tier), `UNSUPPORTED_KIND` (older target, server-terminated link), `CHANNEL_LIMIT`, `PROTOCOL_ERROR` (malformed OPEN). A requester that gets `HOST_NOT_FOUND`, `HOST_UNAVAILABLE`, `FEATURE_OFF`, `UNSUPPORTED_KIND` or `CHANNEL_LIMIT` may run the same connection over `egress.tcp` instead (design §7.7a "Fallback").

**CTRL (target → requester)**

| `t` | Fields |
|---|---|
| `state` | `state`: `"connecting"`, `"connected"`, `"failed"` (a first connection did not come up; the tab shows the failure and Retry) or `"disconnected"` (connected before and dropped; the target may be reconnecting it); `error`? (≤ 512 characters, the text the target's tab shows); `reason`? (≤ 64, a disconnect reason). Sent after ACCEPT and on every change. |
| `prompt` | A question the session waits on, shown in the target's tab too: `id` (1–40 characters), `kind`, and per kind: `ssh_host_key`: `host` (≤ 255), `port`, `key_type` (≤ 64), `fingerprint` (≤ 128), `key_status` (`"new"`, `"changed"`: it differs from the key the target trusts, or `"revoked"`), `known_keys`? (with `"changed"`: ≤ 8 of `{key_type, fingerprint}`, the keys trusted now), `legacy_algorithms`? (≤ 8 names), `offline`? (bool); `ssh_user_info` (keyboard-interactive: passwords, one-time codes): `name` (≤ 256), `instruction` (≤ 1024), `prompts`: 1–8 of `{text (≤ 256), echo (bool)}`; `other`: no fields (a question the requester cannot show; it may only reject it). Unknown kinds are read as `other`. At most one prompt is open at a time. |
| `prompt.closed` | `id`: the prompt was answered (on either side) or withdrawn; the requester closes its copy. |

**CTRL (requester → target)**

| `t` | Fields |
|---|---|
| `prompt.answer` | `id` of the open prompt; for `ssh_user_info` `responses`: one string per prompt (≤ 8, each ≤ 1024 characters, the message ≤ 24 KiB); otherwise `approve` (bool) and, to trust a key whose `key_status` is `"changed"` or `"revoked"`, `confirm_dangerous: true`. The first answer from either side wins; an answer for a prompt that is no longer open, a malformed answer, an approval of a changed or revoked key without `confirm_dangerous`, or an approval of an `other` prompt is ignored. |
| `retry` | Retry the session: Retry after a failed first connection, or reconnect after a drop. The target answers with `state` even when nothing changed. |

**Lifecycle.** Closing the channel (requester closes its tab, disconnects, or the link drops) only detaches; the tab stays open on the target until the target's user closes it or the remote host ends the session. When the tab closes, the target sends CTRL `ended` and CLOSE `ended`. There is no `session.end` for these sessions (`spawned_by` is not set).

Responses typed on the requester travel only inside the link's AEAD; neither side logs them.

## 15. Server desktop bridge `/remote/v1/desktop`

Requires the `remote_access_server_desktop` capability. Only Web requesters use it: native requesters run RDP and VNC end to end through a loopback route tunnel (design §7.6). The client-visible protocol is identical to `/desktop/v1/connect`:

1. The first frame (text) is the raw desktop ticket (`t43`). It must arrive within 10 s.
2. The second frame (text) is a `DesktopHello` JSON:
   ```json
   {
     "protocol": "rdp",
     "certificate_sha256": "64 hex | absent",
     "username": "…",
     "password": "…",
     "width": 1280,
     "height": 800,
     "audio": "local | remote | absent"
   }
   ```
   The limits are those of `desktop::handshake`. `audio` (RDP only, ignored for VNC) asks for the sound at this client (`local`: guacd `audio` with `audio/L16`) or on the remote computer (`remote`: `console-audio`); absent means no sound. A client sends it only to a server with the `desktop_audio_v1` capability, as other servers refuse unknown fields.
3. Then the binary Guacamole stream flows in both directions. Input is filtered by `desktop::valid_input`.

The maximum WebSocket message is 96 KiB.

**Server-side sequence**
1. Create a server-terminated link:
   - send `link.offer{terminator:"server", requester:{kind:"server", device_id:<caller>}}` to the target instance;
   - the target connects its link socket within 20 s, otherwise close `4404`.
2. Send HELLO `server_open{token, on_behalf_of, protocol}`, then wait for `server_ok`. A `reject` closes the bridge with `4403`.
3. Send OPEN on channel 1, `egress.tcp{window: 1 MiB}`, in plaintext, and wait for ACCEPT. A REJECT closes the bridge with `4502`. The server sends nothing else on this link except DATA, WINDOW, CTRL `eof` and CLOSE on channel 1, PING/PONG and LINK_CLOSE (§10.6).
4. Only after ACCEPT, bind a TCP listener on the **bridge address** (the local IP of the server's connection to guacd), port 0. Run `desktop::handshake(guacd, hello, listener_ip, listener_port)`.
5. Accept exactly one connection, from guacd's peer IP, within 10 s; otherwise close `4502`. Close the listener immediately after that first accept, whatever its outcome. Pump the accepted connection's bytes to and from channel 1 using DATA and WINDOW credits.

**Bridge floor.** Guacd connections of every account come from one IP, so the peer-IP check alone cannot tell sessions apart. While `remote_access_server_desktop` is enabled, the bridge address (computed once at startup from the guacd address) is added to the server's fixed destination floor: `relay::relay_target_allowed` refuses it for every port, so neither a Relay ticket nor a `/desktop/v1/connect` session can make guacd dial a bridge listener. The floor stays non-configurable (relay-no-policy). When guacd is on loopback, the bridge address is `127.0.0.1`, which the floor already refuses.

**Close codes**

| Code | Meaning |
|---|---|
| 1000 | Normal |
| 4400 | Protocol |
| 4401 | Ticket |
| 4403 | Grant rejected, revoked, or Remote Access off |
| 4404 | The target did not connect |
| 4408 | Timeout |
| 4429 | Limits |
| 4502 | Upstream (dial, bridge or guacd) |

## 16. Error codes

### 16.1 In-band codes (handshake `reject`, channel REJECT and CLOSE, LINK_CLOSE)

| Code | Where | Meaning |
|---|---|---|
| `REMOTE_ACCESS_OFF` | handshake, REJECT, LINK_CLOSE | The target turned remote access off |
| `DEVICE_LOCKED` | handshake, LINK_CLOSE, CTRL `revoked`, `link.decline` | The target's workspace is locked |
| `ACCOUNT_MISMATCH` | handshake | The account id differs |
| `PEER_UNKNOWN` | handshake | The requester is not an active account device |
| `PEER_KEY_CHANGED` | handshake (both sides) | The directory key differs from the pinned key |
| `PEER_DENIED` | handshake, LINK_CLOSE, CTRL `revoked` | The requester is on the target's deny list |
| `PEER_NOT_ALLOWED` | handshake | PIN off and the target's user did not allow the requester within 60 s |
| `PREVIEW_NOT_ALLOWED` | handshake | A preview from a requester that has not authenticated in full under the current epoch and PIN generation, or from a Web requester (§10.2b) |
| `HELLO_REPLAYED` | handshake | `client_hello` nonce or `link_id` seen before (§10.1) |
| `BAD_SIGNATURE` | handshake | Signature or Finished verification failed |
| `UNSUPPORTED_SUITE` | handshake | Unknown `v`, `suite` or PIN method |
| `GRANT_UNKNOWN` | handshake | The resume grant is missing or expired; retry with `mode:"full"` |
| `GRANT_REVOKED` | LINK_CLOSE, CTRL `revoked` | The grant was revoked |
| `PIN_REQUIRED` | requester abort | Downgrade detected (§10.2) |
| `PIN_INVALID` | handshake | Wrong PIN (`attempts_left`) |
| `PIN_LOCKED` | handshake | Backoff active (`retry_after`) |
| `PIN_HARD_LOCKED` | handshake | Local reset required |
| `PIN_CHANGED` | handshake, CTRL `revoked` | The PIN record changed during the handshake, or grants were revoked by a PIN change |
| `PIN_CANCELLED` | requester abort | The user cancelled the PIN prompt |
| `PIN_ATTEMPTS_EXHAUSTED` | requester abort | 5 failed PIN attempts against this target in 15 min (§10.3) |
| `TARGET_UNVERIFIED` | requester abort | `M2` did not verify: the peer may be an impostor |
| `UNVERIFIED_DECLINED` | requester abort | The user declined an unverified device (§10.2) |
| `HANDSHAKE_RATE_LIMITED` | handshake | Target handshake limits (`retry_after`) |
| `HANDSHAKE_TIMEOUT` | LINK_CLOSE | The handshake took more than 120 s |
| `SERVER_GRANT_INVALID` | handshake (`server_open`) | The token is invalid, used or expired |
| `UNSUPPORTED_KIND` | REJECT | Unknown channel kind |
| `FEATURE_OFF` | REJECT, CLOSE | Session Sync off, or the feature is unavailable on this platform |
| `SESSION_NOT_FOUND` | REJECT | No such session in this instance |
| `SESSION_NOT_ATTACHABLE` | REJECT | The session is a mirror, a remote view, Server Sync, or not connected |
| `TARGET_FORBIDDEN` | REJECT, CTRL | The address is forbidden by the target floor |
| `DNS_FAILED` | REJECT | Resolution failed or timed out |
| `TARGET_UNREACHABLE` | REJECT, CLOSE | The connection was refused or reset |
| `TARGET_TIMEOUT` | REJECT | Egress connect timeout (distinct from the HTTP/pairing code `REMOTE_TARGET_TIMEOUT`) |
| `SERIAL_BUSY` | REJECT | The port is already open on the target |
| `SERIAL_UNAVAILABLE` | REJECT | The port is not in the current list, is not a serial device, or has no permission |
| `CONSOLE_UNSUPPORTED` | REJECT | No local shell or serial on this platform |
| `CHANNEL_LIMIT` | REJECT | A channel, viewer or spawned-session cap was reached |
| `HOST_NOT_FOUND` | REJECT (`spawn.session`) | The Host is not in the Vault the target has open |
| `HOST_UNAVAILABLE` | REJECT (`spawn.session`) | The target cannot open the Host now (workspace locked or closed, port forwards, tab gone) |
| `LIMIT` | CTRL `server_grant.denied`, `link.decline` | Too many outstanding server grant tokens or links |
| `CONTROL_BUSY` | CTRL `control` | Another remote controller holds the lease |
| `SLOW_CONSUMER` | CLOSE | The viewer's backlog exceeded 512 KiB |
| `PROTOCOL_ERROR` | CLOSE, LINK_CLOSE | Framing, credit or AEAD violation |
| `INTERNAL` | any | Unexpected failure |

### 16.2 HTTP codes

`REMOTE_INVALID_REQUEST`, `REMOTE_ACCESS_DISABLED`, `REMOTE_DEVICE_NOT_FOUND`, `REMOTE_LINK_NOT_FOUND`, `REMOTE_LINK_PENDING_GONE`, `REMOTE_LOOP`, `REMOTE_TARGET_OFFLINE`, `REMOTE_TARGET_TIMEOUT` (pairing), `REMOTE_ACCESS_OFF`, `REMOTE_INSTANCE_GONE`, `REMOTE_FEATURE_UNAVAILABLE`, `REMOTE_RATE_LIMITED`, `REMOTE_LIMIT_REACHED`, `REMOTE_BUSY`, `ORIGIN_DENIED`, `PG_SYNC_SCOPE_LIMITED`, `AUTH_REQUIRED` (existing).

**LINK_CLOSE code → WebSocket close code.** The **sender** of LINK_CLOSE uses this table for its own socket; the server copies the code to the peer socket as described in §9.3 rule 6.

| LINK_CLOSE code | Close code |
|---|---|
| `LINK_CLOSED` | 1000 |
| `PROTOCOL_ERROR` | 4400 |
| `REMOTE_ACCESS_OFF`, `DEVICE_LOCKED`, `GRANT_REVOKED`, `PEER_DENIED`, any handshake reject | 4403 |
| `HANDSHAKE_TIMEOUT` | 4408 |
| `INTERNAL` and anything else | 4500 |

### 16.3 Control error-frame codes

`PROTOCOL_ERROR`, `RATE_LIMITED`, `LIMIT`, `BAD_ADVERT`, `STALE_ADVERT`, `ADVERT_SKEW`, `NOT_PRIMARY`, `NOT_TARGET`, `SESSION_SYNC_OFF`, `STATE_TOO_LARGE`, `INTERNAL`.

### 16.4 Client-local codes

These never appear on the wire; they are shared UI codes in `RemoteErrorCode` (design §21.2): `PASSWORD_INVALID` (Reset PIN), `PLATFORM_UNSUPPORTED` and `NO_ACCOUNT` (Settings availability).

## 17. Wire limits (summary)

| Item | Limit |
|---|---|
| Pre-auth admission | control 64 global / 8 per client network; link and desktop 128 global / 8 per client network |
| Control: first frame / message | 4 KiB in 10 s / 64 KiB |
| Control: sockets (after ticket) | 512 global / 32 per user / 8 per device |
| Control: inbound rate | 20/s (burst 60) |
| Control: heartbeat | Ping 40 s; idle 100 s |
| State | 64 sessions per instance, 128 per device; 32 KiB per frame |
| Advert | ≤ 4 KiB JCS; `seq` increasing; skew ±600 s |
| Tickets | 30 s, one use; control 30/min/user and 12/min/session; links 30/min/user and 10/min/pair; desktop 10/min/user |
| Links | 256 global; per user `ATERMIUS_REMOTE_ACCESS_MAX_LINKS_PER_USER` (16); 4 per pair; 32 pending per user; pairing 20 s |
| Link frames | WebSocket message 36,864 B; body ≤ 32,784 B; 16 channels open |
| Link lifetime | 24 h; 120 s with no channel (after both sides left the handshake phase; handshake phase ≤ 150 s); 16 GiB |
| Link liveness | Ping 30 s; Pong 75 s; write stall 30 s |
| Handshake | 3 attempts per link; 120 s; `client_hello.time` ±300 s; replay guard 15 min; approval wait 60 s |
| Requester PIN attempts | 5 failures per target per 15 min |
| Windows | 4 KiB … 16 MiB per channel and direction |
| Terminal | history ≤ 512 KiB; input ≤ 8 KiB per frame and ≤ 64 KiB/s; 4 viewers |
| Desktop | ≤ 15 fps; 2 frames unacknowledged; size ≤ 8192 × 8192; inflated rect ≤ 64 MiB; pending regions ≤ 8 MiB per attach; paste and clipboard ≤ 64 KiB |
| Serial | ports ≤ 64; port must match the current list exactly |
| Host sessions (`spawn.session`) | ≤ 16 open per requester; prompt ≤ 8 fields; `prompt.answer` ≤ 24 KiB, responses ≤ 1024 characters each |
| Desktop bridge | 32 global / 4 per user; accept 10 s |

## 18. Test vectors

`protocol/test-vectors/remote-access-v1.json` is produced by slice C1 and verified by the Dart client on native and Web.

The advert vector has fixed inputs so the server can carry its own copy: S1 keeps a Rust constant with the same inputs, computes the JCS bytes and the signature with its own code, and asserts them. Once the JSON file exists, an S1 test also cross-checks the Rust values against it (it skips only while the file is absent; T1 runs it after merge, when it must not skip).

- **Advert vector inputs:** Ed25519 seed = bytes `0x00, 0x01, …, 0x1f`; advert = the §7 example object with `account_id` `"00000000-0000-4000-8000-000000000001"`, `device_id` `"00000000-0000-4000-8000-000000000002"`, `seq` 17, `issued_at` `"2026-12-04T10:00:00Z"`.

It contains:

- **`advert`**: device Ed25519 seed, advert object, JCS bytes (hex), signature.
- **`handshake_full_pin`**:
  - static seeds for both devices, ephemeral X25519 secrets, nonces, the link id;
  - PIN `"246810"`, argon salt and parameters (ops 3, mem 64 MiB), `srp_salt`, SRP private values `a` and `b`;
  - every handshake message body (hex);
  - `th_h`, `ms`, both Finished MACs, `k_*`, `iv_*`, `grant_secret`.
- **`handshake_resume`**: grant secret, new ephemeral keys and nonces, the messages, the derived keys.
- **`frames`**: three sealed frames per direction (header hex, plaintext hex, body hex), plus one frame with a tampered tag and one with a replayed seq, both expected to fail.
- **`srp`**: `I`, `P`, `x`, `v`, `A`, `B`, `u`, `S`, `M1`, `M2`, `K_srp` for the fixed values above.
- **`handshake_approval`**: a full handshake with `auth: "approval"` and `approval_ok`, with `th_h` and the derived keys.
- **`label`**: account key, account id, device id, session id, nonce, label, `K_label` and `label_ct` (§8).
