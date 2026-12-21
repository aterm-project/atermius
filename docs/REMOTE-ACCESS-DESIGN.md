# Remote Access, Connection Sources and Device PIN — Design

Status: design for implementation, 2026-12-04, base `f7adb4c`. Revised after review the same day; every review finding and its resolution is listed in §26.
Wire format: [`protocol/REMOTE-ACCESS-PROTOCOL.md`](../protocol/REMOTE-ACCESS-PROTOCOL.md). If the two disagree,
the protocol document wins for bytes on the wire and this document wins for
behaviour.

This document turns the feature request "Client / Server communication architecture and remote collaboration" into
an implementable design. It covers:

- an account-scoped registry of online clients;
- a "Remote Client" connection source;
- on-demand end-to-end encrypted data links between devices of one account;
- a device-local PIN that the server can neither learn nor bypass (except when the user types it into the Web client, whose code the server serves: I5);
- a "Remote Access & Security" settings section;
- auto start and background running on every platform.

The core principles, restated as engineering rules:

| Principle | Rule |
|---|---|
| Not authorized by default | Remote Access, Remote Session Sync, Auto Start and Background Service are all off on a fresh install. |
| No request, no transfer | When nothing is being accessed, a device holds at most one control WebSocket and sends no state that has not changed. |
| Channels are built on demand | A data link exists only while at least one channel is open on it, plus a 15 s linger. |
| The target decides | Remote Access and the PIN are local to the target device. The server routes, but it cannot authorize. |
| Authentication cannot be bypassed | Every data channel runs inside a handshake that the target verifies with device signatures, and with the PIN when one is set. Without a PIN, a requester needs the target user's explicit local allowance. |
| Frugal | Event-driven state updates, sparse heartbeats, bounded buffers, credit-based flow control and prompt teardown. |

---

## 1. Goals and non-goals

### 1.1 Goals

- **G1.** The server keeps a live registry of the account's devices that have Remote Access enabled. For each it knows online status, platform, name and signed capabilities, and offline status is detected within 100 s.
- **G2.** A device-local "Allow remote access" switch, off by default. When it is off, or while the workspace is locked, the device is never offered link requests and never reports session state. When it is turned off or the workspace locks, every existing link is closed within 3 s.
- **G3.** A per-host **Connection Source** for SSH, Telnet, RDP and VNC hosts: Local, Server, or Remote Client (a named device). SFTP and SCP follow their SSH host. CONSOLE and serial are reached through a separate "Console on device" entry point.
- **G4.** Through a remote client A, device C can:
  - open a **new connection**: A acts as the network egress, while the protocol engine and the credentials stay on C;
  - start a **console or serial session on A** (A owns the hardware);
  - **attach** to a terminal or desktop session that is already running on A, view-only or with control, without ending it on detach;
  - open **files** (SFTP or SCP) for a host that A is connected to, through A's network, with C's own credentials (I33).
- **G5.** A state plane that carries session metadata only, never terminal output, frames or file contents.
- **G6.** Data is end-to-end encrypted between C and A, with replay protection. The server forwards opaque frames. Server-terminated paths (the "Server" source, or a server-side engine going through A) are labelled as visible to the server.
- **G7.** An optional, strongly recommended PIN:
  - verified only on A, through an SRP-6a PAKE, so the server never sees the PIN or a verifier when it is typed into a native client (a PIN typed into the Web client is only as safe as the server: I5);
  - protected by lockout and backoff that hold across every window of A;
  - unlocks a grant with a TTL that A can revoke from any window, with revocations that persist (I9).
- **G7a.** Without a PIN, a requester device needs an explicit, persisted local allowance on A (§7.13). Revoking a device persists a deny entry on A that the server cannot override.
- **G8.** Auto Start and Background Service on every platform where the OS allows it, decoupled from MCP. Auto Start never grants Remote Access.
- **G9.** A Settings section "Remote Access & Security" with the ten items from the spec and explicit dependency rules (§12).
- **G10.** The core security gates ship with the feature, each with a negative test (§20).

### 1.2 Non-goals for v1

- Multi-node PostgreSQL runtime support. In v1 the capability is not advertised and the routes fail closed (§15).
- Re-encoding desktops with video codecs. Desktop attach uses deflate-compressed dirty rectangles at a reduced frame rate (§9).
- Sharing A's existing SSH connection for SFTP or SCP (`attach.files`). v1 opens files through A with C's own SSH connection (I33); the kind name is reserved.
- Folding the notification socket into the control socket (formerly "Phase B"). Future work; v1 adds no `sync.watch`.
- Desktop attach to sessions that run through guacd (Linux without the RDP engine); they are reported as not attachable.
- Persistent server-held sessions (Server Sync / cloud SSH) whose TCP egress is a remote client. Only the guacd desktop path may egress through a remote client.
- Remote access for LocalVault (no-server) profiles.
- Waking an offline device with mobile push.
- Organization or vault-shared devices of *other* accounts. Remote access is strictly one account.
- Tuning thresholds, fuzzing and external review. These stay in the hardening stage (MH), as with the other exposed features.

---

## 2. Interpretations of ambiguous spec points

These decisions were made without asking, so each is recorded here.

- **I1 — "Server directly requests the target Client".**
  - The server never has standing authority over a device.
  - The only server-originated request is a **server-terminated link**: a server-side engine (guacd) asks A to dial a target on behalf of the user's Web device C. Native requesters never need it (I34).
  - It needs a one-use, 60 s **server grant token**. A issues the token to C inside an E2E link that C has already authenticated, with the PIN when one is set. C then hands the token to the server.
  - The server cannot mint, widen or replay the token, and the link it opens can do exactly one thing: one `egress.tcp` to the host and port in the token. A's link dispatcher enforces that for the whole link (§7.9b, protocol §10.6). A shows these sessions as "via Server" in Active Remote Sessions.
  - The PIN therefore gates server-originated requests too. Because only Web requesters use the bridge, the I5 caveat applies: the server can learn a PIN typed into the browser.
- **I2 — "New connection through a remote client": A opens saved terminal Hosts itself; everything else is egress.** (Revised 2026-12-05: a session started through A must be an ordinary terminal on A, which A's user can see and type in like any other.)
  - **Saved SSH and Telnet Hosts are opened on A** (`spawn.session`, §7.7a). C sends only a reference to the Host (vault id, host id). A resolves it in the Vault it has open, connects with its own copy of the Host and its credentials, exactly as if its user had clicked Connect, and shows the session as an **ordinary tab of A's**. C is attached to that tab in control mode. Credentials never travel over the link; the Host record is already on both devices through vault sync. "Client A is responsible for the actual connection and the session operations" is then literal.
  - **Everything else is egress.** C runs the protocol engine (SSH, Telnet, RFB, FreeRDP) with its own vault credentials; A only opens the TCP connection from its own network and pipes bytes, so SSH and RDP-TLS stay end-to-end to the target and nothing reaches A or the server. Egress covers RDP and VNC, SFTP/SCP file tabs (I33), Hosts with port forwards, MCP-started connections, Web requesters, and every SSH or Telnet connection A cannot open itself (§7.7a, "Fallback"). The fallback keeps the source A: it is not a source switch, and C's pane says why in one line.
  - CONSOLE and serial: the resource exists only on A, so A **spawns** the session and C attaches to it (§7.7, unchanged).
- **I3 — "Access a session already established on A".**
  - **Terminals** (SSH, Telnet, local shell, serial): fully supported. A sends the history snapshot and then streams output live. Input follows a controller lease. Serial sessions are byte-exact through a raw byte ring (`LocalConsoleRawBytes`, §21.4).
  - **Desktops** (RDP, VNC): the best achievable is a mirror. A sends a full RGBA snapshot taken like the existing desktop-window broker, then re-encodes `DesktopSession.frameUpdates` as deflate-compressed BGRA dirty rectangles, at 8 fps by default and at most 15, with input relayed. The native engine's own stream cannot be shared. This is stated in the UI as "reduced frame rate". Only sessions driven by the direct engine emit `frameUpdates`; guacd-path sessions are reported with `attachable: false`.
  - **SFTP and SCP**: not an attach in v1 (I33). C opens files for the same host through A with its own SSH connection.
  - **Server Sync (cloud SSH) tabs on A** are reported as not attachable with `via: server`. C joins those rooms directly through the server, as it does today.
- **I4 — "Empty selection / Local".**
  - An unset source behaves as Local. The one exception: for SSH hosts, the existing account preference "Use Server Sync by default" still applies to unset hosts, because the user configured it explicitly.
  - The editor shows an unset host as "Local (default)" or "Server (default)".
  - The old first-connection dialog that asked "device or cloud" is removed. The dropdown makes the choice explicit, and the spec defines empty as Local.
- **I5 — Web clients.**
  - The browser has no local network. Its "Local" source keeps today's behaviour, which is the server relay or Server Sync, unchanged.
  - The browser can be a **requester only**: SSH and Telnet run E2E in the browser through A; RDP and VNC need the server-terminated desktop bridge.
  - The browser is never a target.
  - **Trust.** The Web client runs JavaScript that the server serves, and keeps its device signing secret where that code can read it. A PIN typed into the Web client, and anything a Web device is authorized to do, are therefore **only as trustworthy as the server**: a malicious or compromised server could exfiltrate the PIN and the Web device key and then pass A's handshake whenever it likes. A therefore limits what Web requesters can do:
    - Active Remote Sessions labels their links "Web";
    - A never issues resumable grants to them, so every Web link needs the PIN (or, with the PIN off, A's local allowance) again;
    - they get the `limited` tier (§7.13) unless A's user allowed the device locally: egress and view-only attach, but no console spawn, no serial, no control;
    - the deny list blocks them like any device.
  - The Settings PIN row, the Web PIN prompt and the D1 docs state this in one line each.
- **I6 — Device Name.**
  - A device-local display name, stored on the device.
  - It is reported as `device_activity.device_name` and inside the signed advert.
  - The enrollment name (`devices.name`, part of signed enrollment material) never changes. No server rename endpoint is added.
- **I7 — Auto Start and Background Service.**
  - Both are device-level settings, independent of Remote Access. Auto Start launches the app hidden (`--background`), so it **requires** Background Service. This keeps the existing MCP rule.
  - Turning either on never changes Remote Access.
  - Both move out of MCP. The MCP page keeps a status row that links to the new section.
- **I8 — Remote Session Sync.**
  - It governs both *reporting* session metadata and *accepting attach requests*.
  - Egress, console spawn and Host spawn (`spawn.session`) need only Remote Access.
  - Turning Remote Access off also turns Session Sync off and stores it as off, so re-enabling Remote Access never silently resumes reporting.
- **I9 — Disconnect, Revoke, Revoke Remote Access, and turning it off.** All of them act on every window of A (I15) and persist where noted.
  - **Disconnect** (one link): closes that link through `DELETE /api/v1/remote/links/{id}` and locally in the owning window. The grant survives, so the requester may reconnect.
  - **Revoke** (one requester device, from a session row or the devices list): closes its links, drops its grants and puts the device on A's **persisted deny list**, shown with "Allow again". A denied device is refused at `client_hello` whatever the PIN state, so revocation holds without a PIN too.
  - **Revoke Remote Access** (all): revokes every grant, closes every link and channel, and denies **every requester A knows so far**. Each needs "Allow again" before it can connect. The switch stays on.
  - **Turning Remote Access off** revokes every grant, closes everything and stops advertising and reporting, but does not deny anyone: nobody can connect while it is off anyway.
- **I10 — PIN.**
  - A PIN is 6 to 32 characters after Unicode NFKC normalisation. The numeric keypad is the default input. Setting a PIN where every character is identical is refused.
  - Setting, changing, disabling or resetting the PIN revokes every grant.
- **I11 — "Local trusted authentication" for Reset PIN.**
  - The account password is verified **locally**, by unwrapping the account-key envelope on the device. This is the same check as unlocking the workspace, and the server is not asked.
  - On a device without a usable envelope, the user must sign in again first.
  - Reset also clears a hard lockout.
- **I12 — Authorization validity.**
  - A grant lasts at most 8 h, and lapses after 30 min with no link. A Web requester's grant is never sent to it and lapses 60 s after its last link closes; it exists only to bind server grant tokens.
  - Grants live in memory only, on both sides, so restarting either app requires a new handshake.
  - A grant is valid only in the target instance that issued it. Attaching to a session hosted by another window of A therefore needs a new handshake with that instance, with a PIN prompt when a PIN is set.
  - Revocation reaches every instance through persisted state (I15): a revocation epoch, the deny list and the PIN record generation.
- **I13 — The egress floor on the target client.**
  - A refuses non-unicast destinations (unspecified, multicast, broadcast), port 0, and the cloud metadata addresses (`169.254.169.254`, `100.100.100.200`, `fd00:ec2::254`, including IPv4-mapped forms).
  - A **allows** loopback and link-local destinations. Reaching services on A itself (local VNC or RDP, SSH to `127.0.0.1`) and LAN gear on link-local addresses is a primary use case. The requester is an authenticated device of the same account that either proved knowledge of the PIN or was allowed by A's user (§7.13).
  - The server's own fixed floor (`relay::is_forbidden_ip`) is unchanged and still applies to server-originated TCP.
  - There is no configurable policy, in keeping with the relay-no-policy decision.
- **I14 — Session metadata visible to the server.**
  - The server sees session id, protocol, kind, state, whether the session is attachable, viewer count, start time and the opaque `vault_id`/`host_id` record ids, which it already stores as ciphertext record heads.
  - Host labels, addresses and usernames are never reported in plaintext. Requesters resolve `host_id` in their own vault.
  - Spec 4.1 "the node currently being connected" also covers quick-connect and console sessions, which have no `host_id`. Every entry therefore carries an optional `label_ct`: the node label sealed with a key derived from the account key, which every device of the account holds and the server does not (protocol §8).
- **I15 — Several windows on one device.**
  - Each app process is an *instance* with its own random `instance_id`.
  - One instance per device is the elected **primary**, through a held cross-process try-lock (the MCP `owner.lock` pattern, §21.4). It advertises, serves egress and spawn requests, and keeps the device online.
  - Other instances open a control socket only while they host attachable sessions with Session Sync on, or while a remote-device UI is open. The idle device has one socket.
  - **Security state is shared, not per process.** Every instance reads and writes the same files under one `ProcessFileLock` (§16) and watches them, applying changes within 1 s:
    - `settings.json`: Remote Access, Session Sync, device name, advert `seq`, `revocation_epoch`, the requester allow and deny lists, and links to close;
    - `pin.json` and `guard.json`: the PIN record with its `generation`, lockout counters, handshake rate counters and the `client_hello` replay guard. Instances never keep the verifier in memory; they re-read the record at every handshake, and revoke all their grants when the `generation` changes;
    - `instances/<instance_id>.json`: each instance's inbound link views, which Settings aggregates so links in any window can be seen, disconnected and revoked.
- **I16 — Conflicts on one session.**
  - The local user on A can always type. No lease ever blocks A's keyboard, also in a tab A opened for C (§7.7a) while C holds control.
  - At most one *remote* controller lease exists per session. Other remote viewers are view-only, and taking over requires an explicit choice.
  - The PTY size follows A's visible tab. While that tab is hidden, it follows the remote controller.
  - The remote controller can take the size, also from A's visible tab: **Fit to this window** or typing on C sends CTRL `resize` with `take: true`. From then on its sizes apply, and A's tab keeps that grid scaled down (TerminalSizeFrame) instead of resizing it back. A decides again when A's user types in the tab or chooses **Fit to this window** there, or when C releases the lease, loses it to a takeover or detaches. Every viewer always keeps the PTY's exact grid, scaled, and never reflows it.
- **I17 — Ending sessions, and focus.**
  - Detaching never ends a session on A.
  - A console or serial session that C *spawned* on A (§7.7) ends when C explicitly closes its tab ("End on <device>"). If the link drops, it survives 30 min for reattachment. If A's user focuses it, it becomes an ordinary local tab.
  - A Host session A opened for C (§7.7a) is an ordinary tab of A's from the start, so it follows A's normal tab lifecycle: closing it on C, Disconnect on C and a lost link only **detach** C. It ends when A's user closes it or the remote host ends it. It has no "End on <device>", no detached TTL and no adoption.
  - A tab opened for another device is never selected and never changes A's page: A's user may be typing, and a focus switch would send their keystrokes into the session C started. A shows a top-right notice "<device> opened <host> here" with "Show" instead, and the tab carries a small remote badge while C is attached.
- **I18 — The PIN method.**
  - SRP-6a: RFC 5054 2048-bit group, SHA-256, with an Argon2id-stretched password (64 MiB, 3 passes).
  - pointycastle 4.0.0 is already a dependency and ships SRP-6a. The installed sodium package exposes no ristretto255 or hash-to-curve, so CPace or SPAKE2 would need new crypto code.
  - The SRP session key is mixed into the link keys and the Finished MACs. A server that substitutes device keys (MITM) still has to guess the PIN online against A's lockout.
- **I19 — Key authenticity.**
  - Device signing keys are pinned per `device_id` and never unpinned (protocol §10.9). Pins are seeded from device enrollment where possible: the approver pins the new device's key and the new device pins the approver's key, both from the material verified during approval. Every other key is trusted on first use from `GET /api/v1/devices`. A changed key fails closed with `PEER_KEY_CHANGED`.
  - **C authenticates to A** with its device signature plus, when A has a PIN, knowledge of the PIN (SRP). When A has no PIN, A accepts only requesters its user allowed locally (§7.13), so a device row the server injects with its own key gets nowhere without someone at A clicking Allow.
  - **A authenticates to C** through A's pinned key. A successful PIN handshake also proves A holds the verifier (`M2`). But at a *first contact* that A answers with `auth: none` or `approval`, A's key is only as authentic as the server's directory, **even if A really has a PIN**: a malicious server could substitute the key and a forged advert. C therefore asks the user to confirm an "Unverified device <name> · <fingerprint>", keeps `pin_seen` sticky so a later downgrade needs confirmation, ignores adverts older than the highest `seq` it has verified, and never caches the PIN, so an impostor gets at most one PIN guess per user-typed attempt (and C stops after 5 failures in 15 min).
  - Settings and the Remote devices page show short key fingerprints of both devices so users can compare them out of band.
- **I20 — Multi-node PostgreSQL.** v1 is single-process (the SQLite runtime). The PostgreSQL runtime does not advertise `remote_access` and keeps the routes fail-closed. §15 sketches the v2 path.
- **I21 — iOS** is a full requester. It is a target only while the app is in the foreground: the OS closes the socket in the background and the device shows as offline. Auto Start and Background Service are shown as unsupported.
- **I22 — Android Background Service.** It is the existing MCP foreground service, generalized into one "background agent" service. Its `specialUse` type carries the reasons `mcp` and `remote_access`. It is started at boot only when Auto Start and Background are both on, and it stops itself when there is no reason to stay.
- **I23 — macOS.**
  - Auto Start uses `SMAppService.mainApp` on macOS 13 and later, and a per-user LaunchAgent plist on macOS 12.
  - Background Service adds a menu-bar status item and keeps the app alive with no windows.
- **I24 — Live device list.**
  - "Dynamically update the client list" is met by `device.changed` push events on the control socket.
  - Only clients showing a remote-device UI (editor dropdown, remote devices page, settings, and the Home host list, which lists Hosts open on other devices first) subscribe. Other clients read `GET /api/v1/remote/devices` once, when needed.
- **I25 — Frugality side effect.** While a control socket is connected, the 15 s `PUT /api/v1/devices/activity` loop is suppressed; the server records the same activity (platform, name) from the control `hello` (`device_activity` has no timestamp column, so nothing is lost). Folding the notification socket into the control socket is future work: it would bring back a per-socket database poll on the server and serve only clients with Remote Access on.
- **I26 — CONSOLE in the Connection Source.** CONSOLE is not a host protocol, so it has no dropdown. Remote consoles start from "Remote devices → New console / Serial port" or from the Add menu's "Console on another device…". They always run on the device that owns the hardware.
- **I27 — Saving a host with an offline remote client** is allowed, with an inline warning. Connecting while the device is unavailable shows an explicit error naming the device and the reason. The app never falls back to Local or Server.
- **I28 — A host whose source names the current device** connects locally. That is the identity case, not a fallback: the manifest syncs to every device, including the source device itself.
- **I29 — MCP.**
  - MCP-driven connections follow host sources like any other connection, through the same `openTerminalTab` dispatch (§13.3).
  - PIN prompts, unverified-device and PIN-turned-off confirmations, A's Allow/Deny prompt and every PIN dialog are never answerable through MCP: they are not `session_answer_prompt` prompts and their widgets are wrapped in `McpUiProtected`.
  - The settings section is wrapped in `McpUiProtected`.
  - On the Remote devices page, "New console", "Serial port", "Control" and "Take control" are wrapped in `McpUiProtected`, so `ui_*` tools cannot spawn a shell on another device or take control of its sessions even while a grant exists. "View" stays reachable.
  - The connect prompts `spawn.session` relays from A to C (§7.7a: SSH host key, keyboard-interactive) are **the session's own prompts**, not remote-access prompts, so they are not `McpUiProtected`. On C they are the same prompts a local connection shows: the host-key review is a `ConnectProgress` question in C's pane, which MCP's `session_answer_prompt` may answer as for any tab, and keyboard-interactive is the same pane dialog. A host key that was revoked before keeps its explicit confirmation on whichever side answers: A refuses a relayed approval without `confirm_dangerous`. On A the same prompts stay answerable as for any of A's tabs. MCP-started connections (`host_connect`, `ssh_run`) keep using egress, because they need an SSH connection of C's own.
- **I30 — SFTP and SCP via Server.** Server Sync has no SFTP, and a Server Sync tab has no client-side SSH connection, so Files stays unavailable on Server Sync tabs, as today. Without `cloud_ssh`, a Server-source SSH host runs over the server relay and Files works on it as today. No new relay-files path is added in v1.
- **I31 — A locked workspace suspends remote access.** Locking leaves `stage == workspace` but disposes the device signing key, disconnects tabs and refuses new device tabs, so A cannot serve anything. On lock, before the identity is disposed, A runs the §7.3 teardown without changing the stored setting: it signs and sends an advert with `locked: true`, closes every inbound and outbound link with `DEVICE_LOCKED`, revokes its grants, drops requester resumption secrets, declines offers and closes the control socket. Unlocking restarts remote access. Auto Start and `--background` bring the device online only when the workspace unlocks through the remembered key (`_restoreRememberedWorkspace`); after an explicit Lock, which forgets that key, the device stays offline and Settings shows "Locked: unlock to allow remote access".
- **I32 — Requester authorization on A** (spec 5.1 "permission controlled by the target"): A keeps a persisted allow list and deny list of requester devices (§7.13). With the PIN off, only allowed requesters are accepted; a first contact asks A's user to Allow or Deny (pane-scoped, 60 s, refused when nobody answers). With the PIN on, the PIN suffices for `strong` access from native devices; Web devices stay `limited` unless allowed (I5).
- **I33 — Files through a remote client.** SFTP and SCP to a host whose source is `device:A` run over C's own SSH connection through A's egress; the file tab reuses that SSH tab's connection, exactly as file tabs work today. A terminal tab attached to a Host session A opened for C (§7.7a) has no SSH connection on C, so its "Files" opens the same Host's files through A's egress with C's credentials. For an SSH session listed under A on the Remote devices page whose `host_id` resolves in C's vault, "Files" opens that host's files through A. A's existing SSH connection is not shared, so sessions whose credentials exist only on A (quick connect) offer no Files. This removes the scp-command execution surface of an `attach.files` channel.
- **I34 — Linux RDP without the bundled engine** uses the local guacd at `127.0.0.1:4822` through the same loopback route tunnel as the native engine, so it stays end-to-end and never needs the server bridge. The server bridge is for Web only.
- **I35 — Server source acknowledgement.** The host manifest is synced and field-merged, so another vault member or device can switch a host to Server, which then sends credentials to Server Sync or guacd. Before an explicit Server source sends credentials, this device must have acknowledged Server for that host: its own editor saved it, the user confirmed a one-time dialog showing `cloudSshTrustNotice`, or the host was already Server when this version first ran (seeding). Acknowledgements are device-local, keyed by host id. MCP-started connections to an unacknowledged Server host fail with that message instead of prompting.
- **I36 — The current device in the dropdown** is never offered as a source (Local already is that). Only when the stored value is `device:<self>` (chosen on another device and synced) is it shown, as "<name> (this device)", keeping the I28 semantics (connects locally), so it never shows as unknown and saving here does not rewrite it.
- **I37 — Older clients and `device:X`.** Writing `device:X` also writes `ssh_connection_mode = device`, so old native clients connect locally, never through the server, and an old editor's save (which writes `device` while the cloud choice is shown) leaves `device:X` intact. Old Web clients use Server Sync for SSH, which is their "Local" anyway.

---

## 3. Roles and terms

| Term | Meaning |
|---|---|
| **Target (A)** | The device whose network, hardware or sessions are used. Remote Access must be on. |
| **Requester (C)** | The device whose user asks: any client of the same account, including Web. |
| **Instance** | One running app process on a device, identified by `instance_id`. |
| **Primary instance** | The instance holding the device's remote-access lock. It advertises and serves egress and spawn requests. |
| **Control socket** | `/remote/v1/control`: device registration, heartbeat, adverts, state, link offers, device events. |
| **Advert** | A target-signed statement: remote access on or off, session sync, PIN required, features. The server stores it, verifies it and routes on it, but cannot forge it. |
| **Link** | A pair of WebSockets (`/remote/v1/link`), requester side and target side, that the server joins by `link_id`. It multiplexes channels and is E2E encrypted after the handshake. |
| **Channel** | One stream inside a link (`channel_id`), with its own credit window. Kinds: `egress.tcp`, `attach.terminal`, `attach.desktop`, `spawn.console`, `spawn.session`, `list.serial_ports`, `session.end` (`attach.files` is reserved). |
| **Handshake** | Runs at the start of each link: signed ephemeral X25519, an optional SRP-6a PIN, and Finished MACs. |
| **Grant** | The authorization that results from a full handshake, held by one target instance with a TTL and a tier. Native requesters hold a resumption secret, so later links to that instance resume without the PIN; Web requesters do not. |
| **Tier** | `strong` (requester allowed locally on A, or PIN-verified and not Web) or `limited` (PIN-verified Web requester not allowed locally): egress and view-only attach only (§7.13). |
| **Allow list / deny list** | A's persisted per-requester decisions (§7.13). Allowed requesters may connect without a PIN; denied ones are refused before any PIN check. |
| **Server grant token** | A one-use token from A that lets the server open one server-terminated egress channel on behalf of a Web requester C (I1). |
| **Terminator** | `device`: the link is E2E from C to A. `server`: the server is the requester endpoint, as for the guacd bridge, and frames are not E2E. A server-terminated link may carry exactly one `egress.tcp` channel. |

---

## 4. Architecture

### 4.1 Overview

```
                    ┌────────────────────────── Server (single process, SQLite runtime) ──────────────────────────┐
                    │  Control plane  (remote_access::RemoteHub)                                                │
 C (requester) ─────┤   tickets · control WS · registry(device→instances) · adverts · offers · revocation bus    ├───── A (target)
   control WS*      │  State plane    (in-memory per-instance session metadata, device.changed fan-out)          │     control WS
                    │  Data plane     (remote_link::LinkRegistry)                                                │
   link WS ═════════╡   pairs requester/target link sockets · validates 14-byte headers · forwards opaque        ╞═════ link WS ──► target node
                    │   ciphertext with awaited writes · channel accounting · caps · guacd bridge (server term.)  │      (TCP / PTY / serial / session)
                    └────────────────────────────────────────────────────────────────────────────────────────────┘
  * requester control socket only while a remote-device UI is open (I24)
```

### 4.2 Control plane

- **Transport.** One WebSocket per instance (`/remote/v1/control`).
  - The ticket comes from `POST /api/v1/remote/control-tickets`: one use, 30 s, stored as a hash in memory, sent in the first frame and never in a URL.
  - Until the first frame is processed, a socket holds only a **pre-auth permit** from a small separate pool (64 global, 8 per client network for control; 128 and 8 for link and desktop sockets). The 512/32/8 control permits are taken only after a valid ticket is consumed, and link and bridge capacity is reserved by the authenticated `POST` that issued the ticket. Unauthenticated sockets therefore cannot exhaust authenticated capacity (protocol §3).
  - The socket binds to the **login session** (`session_id`), not to the access token, so it survives access-token refresh (unlike notifications).
- **Session revalidation.** One batched sweeper runs every 2 s over every bound session: `SELECT … FROM sessions JOIN users JOIN devices WHERE session_id IN (…)`. It checks the session is not revoked, refresh has not expired, and the user and device are active.
  - Invalid sessions get `RevocationEvent::SessionInvalid`, and their control and link sockets close within 3 s.
  - The cost is one read query per 2 s for the whole instance, not one per socket.
- **Heartbeat.** The server sends a WebSocket Ping every 40 s. With no Pong or other frame for 100 s, the server closes with `4408`. A client that receives nothing, Pings included, for 100 s reconnects.
- **Reconnect.** Full-jitter backoff `1 + rand(min(60, 2^min(n,6)))` s. On a connectivity change it reconnects immediately. A `4401` close refreshes the session first, through the existing `_refreshSessionForSyncHint` path.
- **Authorization.**
  - Every request is scoped to the user taken from the token; device ids from another account return a uniform 404.
  - A target is accepting only when its latest advert says `remote_access: true` and `locked: false`, **and** its primary instance has sent that advert on its *current* connection. This avoids stale enabled states after a reconnect.
  - The server never sends a frame that changes device settings, and a client ignores unknown frame types.

### 4.3 State plane

- **Adverts.**
  - Sent when the primary connects and whenever a value in the advert changes.
  - Signed with Ed25519 over JCS with a domain prefix. The server verifies against `devices.signing_public_key`.
  - `seq` is strictly increasing. The latest advert is persisted in `remote_access_devices`, so offline devices still appear with their last state.
- **Session state.**
  - On connect the instance sends `state.snapshot`. Afterwards it sends `state.update` deltas, coalesced over 250 ms, and only while Session Sync is on.
  - The server keeps the state in memory only. Restarting the server or reconnecting a client simply triggers a new snapshot.
  - Limits: 64 sessions per instance, 128 per device, 32 KiB per frame.
- **Fan-out.** `device.changed` goes to subscribed control sockets of the same user only. It is debounced to 250 ms and at most 4 per second per device. There is no polling anywhere in the state plane.

### 4.4 Data plane

- **Link lifecycle.**
  - Requested with `POST /api/v1/remote/links`, which is idempotent by `request_id`.
  - The server checks the account, loops, online status, accepting status and caps. It returns the requester ticket and pushes `link.offer`, with the target ticket, to the chosen target instance.
  - Both sides connect `/remote/v1/link` within 20 s and the server pairs them.
- **Framing.** Binary frames with a 14-byte cleartext header (version, type, channel id, sequence) and an AEAD body. The server enforces:
  - header sanity and the per-direction sequence;
  - channel state (OPEN only from the requester; ACCEPT and REJECT only from the target; the half-close state machine of protocol §9.3);
  - at most 16 open channels, the size cap, the lifetime and the byte cap.
  It forwards every frame it accepts and never drops one; anything else closes the link. It never sees plaintext on device-terminated links.
- **Server-terminated links** are restricted by **A**, not by the server: A's link dispatcher accepts only `server_open` and then exactly one `egress.tcp` OPEN on channel 1, and closes the link on anything else (protocol §10.6). This is a dispatcher invariant in C2, checked again by every handler.
- **Forwarding.** Two tasks per link, one per direction. Each reads a frame from one socket and awaits the write to the other, with a 30 s write timeout. There is no queue beyond the frame in flight, so TCP backpressure propagates end to end.
- **Fairness and flow control.**
  - Credits are per channel and end to end (§8.3), so one stalled channel cannot block the others in its link.
  - The server holds no per-channel buffers.
- **Teardown.**
  - A link closes when it has had no open channel for 15 s (client linger) or 120 s (server-enforced; the server's timer starts only after both sides have left the handshake phase, which is itself capped at 150 s).
  - It also closes on a lifetime of 24 h, a byte cap of 16 GiB, revocation, or either socket closing.
  - Either side closing tears down the pair immediately.

### 4.5 Component map

**Server (Rust).**

| Module | Slice | Contents |
|---|---|---|
| `src/remote_contracts.rs` | S1, S2 (identical copy) | Shared types and the `TargetRouter` trait (§21.1). |
| `src/remote_access/` | S1 | `mod.rs`, `config.rs` (`RemoteAccessConfig::from_env`), `registry.rs` (`RemoteHub`), `tickets.rs`, `control.rs` (WS), `advert.rs`, `state.rs`, `api.rs` (REST), `sweeper.rs`, `audit.rs`, `limits.rs` (rate limits and the control pre-auth pool). |
| `src/remote_link/` | S2 | `mod.rs` (`LinkRegistry`), `api.rs` (links and desktop-ticket REST), `frame.rs` (header codec and channel state machine), `pump.rs`, `desktop_bridge.rs`, `bridge_floor.rs`, `limits.rs` (including the link/desktop pre-auth pool). |
| `migrations/0062_remote_access.sql` | S1 | The `remote_access_devices` table. |

These existing server modules are reused rather than duplicated:

| Existing piece | Reused for |
|---|---|
| `notifications` | Ticket, first-frame, Origin and bounded-send patterns. |
| `relay` | `relay_io_with_guards` write-timeout discipline and `is_forbidden_ip` (unchanged). |
| `collaboration` | The `ConnectionRef` with mpsc plus watch close. |
| `share_guest::pump` | Awaited-write pumping. |
| `desktop::handshake` | The guacd connect, called with the bridge listener address. |
| `audit::record_account_event_tx` | Audit records. |
| `cloud::RateLimiter` | In-memory sliding-window limits. |

**Client (Dart).** All new code lives under `apps/client/lib/remote_access/`, except where a seam already exists.

| Path | Slice | Contents |
|---|---|---|
| `remote_access/contracts.dart` | all client slices (identical copy) | §21.2 |
| `domain/connection_source.dart` | C3, C7 (identical copy) | §21.3 |
| `remote_access/crypto/*`, `remote_access/pin/*` | C1 | Handshake, SRP, key schedule, frame cipher, grant book, peer key pins, PIN store, lockout and replay guard. |
| `remote_access/core/*` | C2 | `RemoteAccessController`, control client, link pool and multiplexer, inbound dispatcher, requester policy (allow/deny/tier), directory, settings store, instance registry, owner election, session labels, API wrapper, error strings. |
| `remote_access/egress/*` | C3 | `RemoteEgressSocket` (an `SSHSocket`), target egress handler, loopback route tunnel, source router, Server-source acknowledgements. |
| `remote_access/attach/*` | C4, C5 | Session reporter, terminal and console handlers and clients (C4); desktop attach (C5). |
| `ui/remote_access_*.dart` | C6 | Settings section, PIN dialogs, requester PIN and confirmation prompts, A-side Allow/Deny prompt, active sessions and devices view. |
| `ui/connection_source_field.dart`, `ui/remote_devices_page.dart` | C7 | Source dropdown and the remote devices and sessions browser. |
| `platform/app_background*.dart` + native code | C8 | App-level background and auto start; tray and status item; Android background agent and boot receiver. |

These existing client seams are reused rather than duplicated:

| Seam | Used for |
|---|---|
| `SshService(directSocketConnector:)`, with `connectRelaySocket` as the pattern | SSH egress. |
| `RelayTelnetChannel(SSHSocket)` | Telnet egress. |
| `DesktopSession` jump-host loopback tunnel plus `ssh_tunnel_port` (generalized to a "route tunnel") | RDP and VNC egress (VNC swaps its endpoint to `127.0.0.1:<port>` exactly as the jump-host path does; Linux guacd dials the same port). |
| `LiveTerminalBroker` subscribe-then-snapshot, sequence and input caps (extracted into `terminal/terminal_attach_feed.dart`) | Terminal attach; the live-window broker uses the same helper. |
| `MovedTerminalConsole`-style `LocalConsole` adapter (detach-only) | Attached views on C. |
| Desktop-window broker snapshot, ack and input validation (extracted into `desktop/desktop_frame_feed.dart`) plus `DesktopSession.frameUpdates` | Desktop attach; the desktop-window broker uses the same helper. |
| `resolveHostFileSession` and the file tab reuse of an SSH tab's `SshConnection` | Files through a remote client (I33). |
| `LoginItem`, `--background`, `resident_beacon`, `McpBackgroundHost` (generalized) | Auto start and background. |
| `McpForegroundService` (generalized) | Android background agent. |
| `ProcessFileLock` and the MCP `owner.lock` election pattern | Primary instance election. |
| `terminal_collaboration_crypto.dart` conventions | Reused, not called. |

---

## 5. Identifiers

| Id | Format | Allocated by | Scope / uniqueness | Visible to server |
|---|---|---|---|---|
| `account_id` / `user_id` | existing UUID | server | global | yes |
| `device_id` | existing UUID (`devices`) | enrollment | global; authenticated from the token, never caller-supplied for "self" | yes |
| `instance_id` | 16 random bytes, b64url (22 chars) | client, per process start | per device; a reconnect with the same id replaces the older socket (`4409`) | yes |
| `connection_id` | UUID v4 | server | per control socket | yes |
| `request_id` | UUID v4 | client | per HTTP link request; idempotent for 60 s per user | yes |
| `session_id` | UUID v4 (= A's tab id) | target | per device; the global reference is `(device_id, session_id)` | yes (opaque) |
| `link_id` | UUID v4 | server | global; bound into the key schedule and the AAD | yes |
| `channel_id` | u32, odd, requester-allocated, 1..2^31−1, never reused within a link; `0` = link scope | requester | per link | yes (header) |
| `grant_id` | 16 random bytes, b64url | target | per target instance; in memory | yes: it is sent in the plaintext `client_hello` on resume. Useless without the grant secret. |
| `server grant token` | 32 random bytes, b64url (43 chars) | target | one use, 60 s | yes, by design (the server presents it) |
| tickets | 32 random bytes, b64url (43 chars) | server | one use, 30 s, stored only as SHA-256 | sent in the first frame or `link.offer` only |

---

## 6. Trust model

| Path | Server sees | A sees | Notes |
|---|---|---|---|
| C → A egress (SSH, SFTP, SCP) | link metadata, sizes and timing | TCP ciphertext of SSH | SSH is E2E between C and the target. A learns the destination host and port, which is necessary. |
| C → A egress (Telnet, VNC) | link metadata | plaintext Telnet or RFB bytes | Telnet and RFB have no encryption of their own. A is the user's own device. The server sees nothing (E2E link). |
| C → A egress (RDP, native engine or local guacd on Linux) | link metadata | TLS ciphertext | The engine pins the certificate on C. |
| C attaches to an A session | link metadata | everything; it is A's session | E2E between C and A. |
| Server source (relay, cloud SSH, desktop gateway) | relay: SSH ciphertext. Cloud SSH and guacd: **plaintext and credentials**. | n/a | Existing, labelled behaviour; an explicit Server source needs a per-device acknowledgement (I35). |
| Server-terminated via A (guacd bridge, Web only) | **plaintext and credentials**, as with the Server source | TCP to the target | Labelled "via Server". Needs a server grant token from A (I1). The link can carry one egress to the token's destination and nothing else. |
| Web requester (any path) | everything the browser does, potentially | — | The server serves the Web client's code, so a PIN typed there and the Web device key are only as safe as the server (I5). |
| Directory keys | serves them | — | Pinned per `device_id`, seeded from enrollment where possible, never unpinned (I19). |

**What authenticates whom.**

| Direction | With a PIN on A | Without a PIN on A |
|---|---|---|
| C to A | Device signature with the pinned key, plus SRP proof of the PIN. | Device signature with the pinned key, plus A's persisted local allowance; first contact needs A's user to click Allow (§7.13). |
| A to C | Pinned key; a successful SRP exchange also proves A holds the verifier. At a first contact answered with `auth: none`/`approval`, the key is only as good as the directory (TOFU) even though A may have a PIN, so C asks the user to confirm the unverified device. | Pinned key; TOFU on the directory at first contact, confirmed by the user on C. |

**Attackers considered.**

- **Malicious or compromised server.**
  - It cannot open channels without a handshake that A verifies, and it cannot get past A's deny list or, with the PIN off, past A's allow list: a device row it injects with its own key ends at an Allow/Deny prompt on A.
  - It cannot learn a PIN typed into a native client: SRP-6a gives an impostor one online guess per attempt, A's lockout limits guesses against A, and C never caches the PIN and stops after 5 failures in 15 min, which limits guesses by an impostor A.
  - It cannot replay a recorded `client_hello`: A's replay guard rejects reused nonces and link ids for 15 min across all instances.
  - It cannot widen a server-terminated link beyond one egress to the token's destination.
  - It cannot read device-terminated data.
  - It *can* deny service, drop links and observe metadata. At a first contact between two devices that did not enroll each other, it can substitute keys; the user sees an unverified-device confirmation with a fingerprint on C, and an Allow prompt with a fingerprint on A when A has no PIN. Users can compare fingerprints out of band.
  - It **can** capture anything entered in the Web client, including A's PIN, and act as that Web device (I5). A limits Web devices to the `limited` tier unless allowed locally, never gives them resumable grants, and labels their links "Web".
- **Another account.** Uniform 404s, no routes, and A checks the account id in `client_hello`.
- **A stolen requester device of the same account.** Revoking the device on the Devices page revokes its sessions. The server closes its links within 3 s and sends `peer.revoked` to targets, which drop its grants. A's user can also Revoke it locally, which persists a deny entry the server cannot remove. Without the PIN it gets nowhere on PIN-protected targets.
- **A phished CLI device login or a hijacked web session** enrolls or acts as a device of the account. It is a new requester to A: with the PIN off it needs A's local Allow; with the PIN on it needs the PIN; as a Web device it stays `limited`.
- **Network attacker.** TLS on every hop, plus E2E for device-terminated links.
- **Device backup or transfer.** The remote-access files are excluded from Android cloud backup and device transfer and from iOS/macOS backups, are scoped by device id (a restored copy on another device is ignored), and the PIN verifier is encrypted with a key kept in the platform secure store (§16).
- **Local attacker on A.** Out of scope beyond file permissions: the remote-access files are 0600 and the PIN verifier is encrypted as above.

---

## 7. Lifecycles

All diagrams use `→` for the direction of a message, with `==` for a WebSocket and `--` for HTTP. On the server side, `R` is the registry (S1) and `L` the link registry (S2).

### 7.1 Device online, heartbeat, reconnect, offline

```
A (primary instance)                         Server                                   C (devices UI open)
 | -- POST /api/v1/remote/control-tickets {instance_id} -->|  rate-limit; ticket(32B) → sha256 in memory, ttl 30 s
 | <-- 201 {ticket, expires_at, connect_path} -------------|
 | == WSS /remote/v1/control  (Origin: exact or absent) ==>|  pre-auth permit only (64 global / 8 per network)
 | == hello{v:1,ticket,instance_id,primary:true,roles,client} =>| consume ticket (one use) → bind session_id;
 |                                                          |  release pre-auth permit; take 512 / 32 per user / 8 per device
 | <= welcome{connection_id,heartbeat_seconds:40,limits} ===|  R.insert(device, instance); device online
 |                                                          |  device_activity upsert(platform,name)  (replaces 15 s PUT)
 | == advertise{advert(seq=n+1),signature} ================>|  verify Ed25519+JCS, seq>stored, skew ≤ 10 min
 | <= ack ==================================================|  UPSERT remote_access_devices; accepting=true
 |                                                          | == device.changed{device} ==========================>|
 | == state.snapshot{sessions} (only if session_sync) =====>|  store in memory; debounce 250 ms
 |                                                          | == device.changed ==================================>|
 |     … idle: server Ping every 40 s, client auto-Pong; no application frames …
 |  (network lost)                                          |  no Pong for 100 s → close 4408; R.remove(instance)
 |                                                          |  last instance gone → online=false, last_online_at=now
 |                                                          | == device.changed{online:false} ====================>|
 | reconnect: backoff 1+rand(min(60,2^n)) s; new ticket; hello; advertise; snapshot
```

- Duplicate `instance_id`: the new socket wins and the old one is closed with `4409 REPLACED`.
- Secondary instances connect with `primary: false`. They never advertise, but they report sessions. The device is accepting while the primary's current-connection advert allows it.
- If the primary exits, a secondary takes the lock within 15 s (lock attempts every 15 s while Remote Access is on), connects as primary and advertises.

### 7.2 Enabling Remote Access

```
User on A: Settings › Remote Access ON   (only while the workspace is unlocked)
 A: settings.remote_access=true (settings.json, scoped to server space + account + device id) — Auto Start untouched
 A: if PIN off → Set-PIN dialog (Skip allowed; warning row remains while PIN off)
 A: elect primary (held try-lock) → control socket (7.1) → advertise{remote_access:true, locked:false, pin_required, features}
 A: BackgroundKeepAliveRegistry.instance?.acquire('remote_access') (Android keeps the background agent running)
 Server: audit remote_access.advert_updated; device.changed to subscribers
 C: dropdown/remote devices list shows A "Online"
```

### 7.3 Disabling Remote Access: immediate revocation

```
User on A: Remote Access OFF (any window of A)
 A (every instance, synchronously before any network await):
   accepting=false → decline any pending offer; abort in-flight handshakes
   for each inbound link: send LINK_CLOSE{code:REMOTE_ACCESS_OFF} → close WS 4403
   grants.revokeAll(); serverGrantTokens.clear()
   attach/spawn channels closed; spawned sessions stay as ordinary local tabs
   settings.remote_access=false, session_sync=false (persisted under the settings lock; every other
     instance sees the file change ≤1 s and runs the same local steps)
   keep-alive reason 'remote_access' released
 A → Server (if online): advertise{remote_access:false} ; state.clear
 Server: accepting=false; RevocationEvent::TargetDisabled(A) → L closes any remaining link with A as target (4403) ≤1 s
         persist advert; device.changed → subscribers; audit remote_access.advert_updated
 A: control socket closed unless another role needs it (requester UI open)
 C: link closed 4403 / LINK_CLOSE REMOTE_ACCESS_OFF → tab shows "Remote access was turned off on <A>"; no fallback
 Offline case: local enforcement is immediate; the next connection sends the disabled advert before anything else,
               and the server treats a new connection as non-accepting until an advert arrives.
```

On C, a tab that had connected keeps its output and the Connection lost card. The remote client's reason (this one, a revoke, a lock, a refused reconnect such as a cancelled PIN prompt) is shown at once in the pane, below the output and on the card itself, instead of the generic "Closed by remote host".

### 7.3b Workspace lock and unlock (I31)

```
User on A: Lock (or auto-lock)                       AppController._lockWorkspace, before identity.dispose()
 A: await remoteAccess.suspend(DEVICE_LOCKED) — bounded to 1 s for the network part:
   accepting=false → decline pending offers (link.decline DEVICE_LOCKED); abort handshakes
   every inbound link: LINK_CLOSE{DEVICE_LOCKED} → close 4403; every outbound link (requester role): same
   grants.revokeAll(); serverGrantTokens.clear(); requester resumption secrets dropped
   sign advert{remote_access:<stored>, locked:true, seq+1} while the signing key still exists → advertise
   state.clear → close the control socket (1000)
   stored settings (settings.json) unchanged
 Server: accepting=false; RevocationEvent::TargetDisabled(A) → any remaining link with A as target closes ≤1 s
 C: "<A> is locked" (DEVICE_LOCKED); the directory shows A as Locked while the stored advert says so
User on A: Unlock (password, biometrics, remembered key)
 A: RemoteAccessHost.workspaceUnlocked fires → remoteAccess.resume(): elect, connect, advertise{locked:false}
Boot with Auto Start: online only if _restoreRememberedWorkspace unlocks; otherwise status "Locked: unlock to allow remote access"
```

Every instance of A runs `suspend` from its own `_lockWorkspace`; each instance locks itself, as today.

### 7.4 State reporting

```
A tab opens/changes/closes ─► SessionReporter (C4) collects RemoteSessionInfo for tabs whose transport this
                              process owns (not moved mirrors, not remote-attached views, not local-profile),
                              with label_ct sealed by C2's session label key
                           ─► coalesce 250 ms ─► state.update{upsert[],remove[]} (only if RA on && Session Sync on)
Server: merge per instance; device.changed (debounced) only to subscribed sockets of the same user
C (subscribed): RemoteDirectory updates the dropdown / remote devices page
Session Sync OFF → state.clear; attach channels closed (code FEATURE_OFF); egress unaffected
```

### 7.5 Link establishment and handshake

```
C                                 Server                                        A (target instance)
 -- POST /api/v1/remote/links {target_device_id, target_instance_id?, request_id} ->
    checks: same user (else 404) · target≠self (409 REMOTE_LOOP) · online (409 REMOTE_TARGET_OFFLINE)
            accepting (409 REMOTE_ACCESS_OFF) · instance exists (409 REMOTE_INSTANCE_GONE) · caps (429)
 <- 201 {link_id, ticket, connect_path, target{device_id,instance_id}, expires_at}
                                  == link.offer{link_id, ticket_t, requester{C}, terminator:device} ==> (A: RA on, unlocked,
                                                                                            C not denied? else link.decline)
 == WSS /remote/v1/link {type:link,ticket} ==>        <== WSS /remote/v1/link {type:link,ticket_t} ==
 <= linked{link_id,role:requester,peer:A} ==          == linked{link_id,role:target,peer:C} =>
 HELLO client_hello{mode:full|resume, eph_C, nonce_C, ids, platform, sig_C} ─────────────► verify sig_C with C's pinned
                                                                                            key; account; link_id; time ±300 s;
                                                                                            C == linked.peer; replay guard;
                                                                                            deny list; rate limits
                                                                                            auth := resume | pin | none (allowed)
                                                                                                    | approval (PIN off, unknown)
 ◄─────────────────────── HELLO target_hello{eph_A, nonce_A, ch, auth, [pin{argon,srp salt,B}], policy, sig_A}
 verify sig_A (pinned A key); downgrade / first-contact rules (protocol §10.2):
   advert says PIN, or pin_seen, or key unconfirmed → abort or ask the user (pane-scoped)
 [auth=approval]  "Waiting for <A> to allow this device"      A: Allow/Deny prompt (pane-scoped, 60 s)
 ◄─────────────────────────────────────────────────────────────── HELLO approval_ok | reject{PEER_DENIED|PEER_NOT_ALLOWED}
 [auth=pin] prompt PIN (pane-scoped, fresh input every time) → Argon2id → SRP
 HELLO pin_proof{A, M1} ─────────────────────────────────────────────────────────────────► PIN lock; recheck lockout;
                                                                                            count failure first; constant-time
                                                                                            M1; roll back on success
                                                                                            reject{PIN_INVALID|PIN_LOCKED|…}
 ◄─────────────────────────────────────────────────────────────── HELLO pin_ok{M2}
 verify M2 (failure → TARGET_UNVERIFIED, no automatic retry); set pin_seen, confirmed
 HELLO finished{mac_r} ──────────────────────────────────────────────────────────────────► verify
 ◄─────────────────────────────────────────────────────────────── HELLO finished{mac_t}
 ◄──────────────────────────────────── CTRL ch0 (AEAD) {t:grant, grant_id, expires_at, idle_ttl}   (full mode, not Web)
 link ready — OPEN/ACCEPT/DATA/WINDOW/CLOSE all AEAD-sealed
```

- **Resume.** `client_hello{mode: resume, grant_id}`. A checks that the grant exists in this instance, is bound to this requester device, was issued under the current `revocation_epoch` and PIN `generation`, the requester is not denied, and it is not expired or revoked. Resume keeps the grant's tier.
  - On success, A answers `target_hello{auth: resume}`. Fresh ephemeral keys and the grant secret together derive new link keys, with no PIN.
  - Otherwise A sends `reject{GRANT_UNKNOWN}` and C sends a full `client_hello` on the same link.
  - A link allows at most 3 `client_hello` messages.
- **Timeout.** A handshake must finish within 120 s, which leaves time for PIN entry or A's approval. Otherwise A closes with `4408`. The server's own handshake-phase cap is 150 s.
- **Stale advert.** If the downgrade check fails against C's cached advert, C's `LinkPool` refreshes the directory once and retries the handshake once on a new link; a second failure is final (`PIN_REQUIRED`).

### 7.6 Client C opens a NEW connection via Client A (egress)

A saved SSH or Telnet Host goes to §7.7a first: A opens it. Egress is used for everything else (RDP, VNC, file tabs, Hosts with port forwards, MCP-started connections, Web requesters) and as the fallback of §7.7a.

```
C: user connects host H (source = device:A)
 C: H.source.deviceId == self? → local (I28)
 C: directory.availability(A) ∉ {available} → explicit error, no connection (I27)
 C: LinkPool.get(A, primary)  → reuse an authenticated link or run 7.5 (prompts inside H's pane via askRemotePin(tabId))
 C ─ OPEN ch=2k+1 {kind:egress.tcp, host, port, protocol:"ssh", window:1 MiB} ─► A
 A: handler egress.tcp: RA on? grant valid (tier any)? channels ≤ caps? resolve host on A (5 s) → floor (I13) on every
    address tried → TCP connect (15 s, TCP_NODELAY)
 A ─ ACCEPT {window:1 MiB, address} ─► C        (or REJECT {code: TARGET_FORBIDDEN|DNS_FAILED|TARGET_UNREACHABLE|…})
 C: RemoteEgressSocket(channel) is an SSHSocket → SshService(directSocketConnector) → SSH handshake E2E with
    target; host-key verification, credentials, jump chain (hop 0 only), port forwards and SFTP all stay on C
 bytes: DATA both ways with credits; A pauses the TCP read when C's credit is 0; A grants credit after flush
 C closes tab → SSH close → CLOSE ch ─► A closes TCP → CLOSE ack; link lingers 15 s, then LINK_CLOSE
 A: the channel appears in Active Remote Sessions ("SSH egress to H:22 from <C>") while open
```

Per protocol:

| Protocol | How C runs it over the egress channel |
|---|---|
| Telnet | `TelnetSession.attach(RelayTelnetChannel(RemoteEgressSocket))`: in the browser, and natively when A cannot open the Host itself (§7.7a fallback). |
| VNC (native) | The **route tunnel**: a loopback listener on C (`127.0.0.1:0`, one accept at a time) bridged to an egress channel per accepted connection. The endpoint becomes `127.0.0.1:<port>`, exactly as the jump-host path does today; `rfb.dart` is unchanged. |
| RDP (native engine) | The same route tunnel, with `ssh_tunnel_port=<port>` in the engine config. This needs `RdpFeatures.sshTunnel`, otherwise the error is `desktopJumpUpdateEngine`. The RDP certificate pin still uses the real host name. |
| RDP (Linux without the engine) | The same route tunnel; the local guacd at `127.0.0.1:4822` dials `127.0.0.1:<port>` through `_connectLocalGateway`, as for jump hosts (I34). |
| RDP / VNC (Web) | The server-terminated bridge (§7.9b). |
| SFTP / SCP | The file tab reuses the SSH tab's connection, which runs over egress (I33). |
| Jump hosts | Hop 0 is dialled through A; later hops tunnel through hop 0 on C, as today. A desktop host with a jump host and source `device:A` dials its first jump host through A. |

### 7.7 C starts a console or serial session on A

```
C: Remote devices › A › "New console" | "Serial port…" (ports from OPEN list.serial_ports; both McpUiProtected)
 C ─ OPEN {kind:spawn.console, shell:true | serial:{port,baud}, columns, rows, window} ─► A
 A: RA on, grant valid, tier strong, feature console/serial, ≤8 spawned sessions;
    serial: port must exactly match A's current list (available, not busy) and be a tty (protocol §14.5);
            Android: only adapters that already have USB permission, never a prompt
    opens the tab with AppController.openRemoteSpawnedConsole (→ _openConsoleTab(activate:false)): added to the
    tab bar only, never switching A's active tab or page; tagged spawned_by=C with a "remote" badge;
    serial port busy → REJECT SERIAL_BUSY
 A ─ ACCEPT {session_id, columns, rows, history_bytes:0, controller:"you"} ─► C   (then behaves as attach.terminal, 7.8)
 C closes tab explicitly → OPEN {kind:session.end, session_id} → A closes the spawned tab
 link lost → spawned session kept 30 min detached; A's user focusing it converts it to a normal local tab
```

### 7.7a C opens a saved SSH or Telnet Host on A (`spawn.session`)

The default for a saved SSH or Telnet Host whose source is `device:A` (I2). A connects; C watches and types.

```
C: user connects host H (source = device:A), H saved in the open Vault, protocol ssh|telnet, no port forwards,
   native C, A's verified advert lists feature spawn_session        (otherwise: fallback below, before any OPEN)
 C: LinkPool.get(A, primary)  (as 7.6; PIN prompt in H's pane)
 C ─ OPEN {kind:spawn.session, vault_id, host_id, protocol, columns, rows, session_id?, window:256 KiB} ─► A
 A: RA on, grant valid, tier strong (Web → FEATURE_OFF), ≤ 16 tabs open for this requester (else CHANNEL_LIMIT);
    Session Sync is NOT required (I8)
    reattach: session_id names a tab A opened for this requester and it is still open → attach to it (no new tab)
    otherwise resolve H in A's own open Vault:
      workspace locked / not open, or H has port forwards here → REJECT HOST_UNAVAILABLE
      another Vault open, no such Host, or protocol differs        → REJECT HOST_NOT_FOUND
    open H exactly as A's user would (openTerminalTab path: A's copy of H, A's credentials, A's known hosts,
      jump hosts, source forced to Local on A) with activate:false: added to the tab bar, never selected, page
      unchanged (I17); title = host name; ordinary tab (duplicate, split, Files, Disconnect, Reconnect all work)
    top-right notice on A: "<C> opened <H> here" [Show → selects the tab]
 A ─ ACCEPT {session_id, state, reattached, columns, rows, history_bytes, sequence, controller:"you"} ─► C
    then the channel is attach.terminal in control mode (7.8), plus the CTRL messages below
 connect state: A ─ CTRL {t:state, state:connecting|connected|failed|disconnected, error?, reason?} on every change
 prompts on A while it connects (ConnectProgress question or keyboard-interactive dialog in A's tab):
    A ─ CTRL {t:prompt, id, kind:ssh_host_key|ssh_user_info|other, …} ─► C   C shows it in H's pane
    C ─ CTRL {t:prompt.answer, id, approve | responses, confirm_dangerous?} ─► A
    the prompt is also shown in A's tab; whichever side answers first wins, the other gets CTRL {t:prompt.closed}
    and its prompt closes. 'other' (a question C cannot render) can only be rejected from C.
 C Retry / Reconnect while attached → CTRL {t:retry} → A retries that tab (Retry or its reconnect)
 C closes its tab, Disconnect on C, link lost → C detaches (CLOSE ch). A's tab stays connected until A's user
    closes it or the remote host ends it. A's user closing the tab → CTRL {t:ended} + CLOSE ended to C.
 C reconnect (manual or automatic, same policy and remoteSourceFinalCodes as egress) → OPEN with session_id:
    the same tab on A if it still exists; otherwise A opens H again.
```

- **What C sends.** Only references: `vault_id`, `host_id`, `protocol`, the terminal size and, on reconnect, the `session_id` it had. No address, user name or credential crosses the link; A uses its own copy of the Host record and secrets, as synced to it. The Host must therefore be in a Vault A has open. A Host saved a moment ago ("Save and connect" from quick connect) is still in C's outbox: C uploads pending edits before the OPEN (≤ 10 s), and A, when it does not find the Host, pulls its Vault once (≤ 5 s) before it answers `HOST_NOT_FOUND`.
- **Ordinary tab on A.** The tab is created through the same code path as a local connect, so it is not a special or restricted tab: A's user can type in it at any time (I16), and its menus, Files, duplicate, split and reconnect behave as for any tab. It is reported to Session Sync like any tab when Session Sync is on. The only marks are the remote badge while C is attached and the notice. `spawned_by` is not set (there is nothing to "End on <device>").
- **C's name on A.** The notice, the badge and Active remote sessions name C by its advert name or by the name A's handshake took from the account's device list (activity name, then enrollment name; §13), so a C with Remote Access off, which never advertises, is still named; the short device ID only when nothing knows it. The notice stays up 8 s (others 4 s) and while the pointer rests on it; for accessibility it is a live region with a dismiss action and its Show button, and for the MCP `ui_*` tools it belongs to the tab it opened.
- **On C.** The tab is a normal host tab (host icon, host name, Retry, Disconnect, Reconnect) bound to A's tab with `RemoteTabBinding{spawned:false, mode:control}`; `TerminalTabSession.remoteSpawnedHost` marks it. Its connect progress follows A's CTRL `state`; prompts appear in its pane, never over the window: the host-key review as a `ConnectProgress` question, keyboard-interactive as the pane dialog (`askSshUserInfoInTab`), `other` as a reject-only question. Secrets typed on C travel only inside the E2E link. "Files" on it opens the Host's files through A's egress (I33).
- **Prompt answers on A.** A applies a relayed answer only to the prompt it names and only while that prompt is open; a host-key approval for a key revoked before needs `confirm_dangerous`; keyboard-interactive responses are bounded (≤ 8 prompts, ≤ 1024 characters each, ≤ 24 KiB in all). MCP stance: I29. Time a password or keyboard-interactive question waits for an answer (on either device) does not count against the SSH sign-in limits (dartssh2 `authTimeout` 20 s, SshService 35 s); the time the server takes still does, and the server's own login limit (OpenSSH `LoginGraceTime`) bounds the wait. A server that closes the connection while the question is open, or disconnects with a reason, is reported as the server ending the sign-in, not as a network failure.
- **Fallback to egress (same source, not a switch).** C uses §7.6 for the connection, A stays the source, and C's pane shows one dim line "Runs on this device through <A>: <reason>" once per tab. Reasons:
  - decided on C before any OPEN: a Web/browser requester (I5); a quick-connect or local-profile Host that is not saved in the open Vault; a Host with port forwards (they run on C); A's advert has no `spawn_session` (older client);
  - decided by A's REJECT: `UNSUPPORTED_KIND` or `FEATURE_OFF` (older client, Web tier), `HOST_NOT_FOUND` (A has another Vault open or lacks the Host), `HOST_UNAVAILABLE` (A's workspace locked or closed, or the Host cannot be opened there), `CHANNEL_LIMIT`.
  - Every other refusal (`PEER_DENIED`, PIN errors, `REMOTE_ACCESS_OFF`, offline, …) would refuse egress too, so it is shown as the connection's error, never bypassed (I27).
  - Retries of a fallen-back tab stay on egress and do not ask A again.
- **Not through spawn.session.** SFTP/SCP file tabs (`openTerminalTabForFiles`), MCP connections, port-forward hosts and RDP/VNC keep egress; CONSOLE and serial keep `spawn.console` (§7.7).

### 7.8 C attaches to an EXISTING session on A, and detach

```
C: Remote devices › A › session S (from state) › View | Control
 C: LinkPool.get(A, instance=S.instance_id)  (a separate grant per target instance: PIN prompt again if set, I12)
 C ─ OPEN {kind:attach.terminal, session_id:S, mode:"view"|"control", columns, rows, window:256 KiB, encoding} ─► A
 A: RA on, Session Sync on (else REJECT FEATURE_OFF), S attachable and owned by this instance, ≤4 viewers;
    mode control needs tier strong (else FEATURE_OFF);
    duplicate attach from the same requester device → the older channel gets CLOSE{replaced}
    TerminalAttachFeed: subscribe to mirroredOutput (or the raw byte ring for serial) FIRST, then snapshot
    history+sequence (no gap) — the same helper the live-window broker uses
 A ─ ACCEPT {columns, rows, history_bytes, sequence, controller} ─► C
 A ─ DATA history chunks … CTRL {t:live, sequence} … DATA live output …
 control: C ─ CTRL {t:control, action:request, takeover:false}; A grants if no remote controller, else denied
          (C may ask takeover:true after user confirmation; the previous controller gets {state:revoked})
 input:   C ─ DATA bytes (only while holding the lease) → A sendTerminalInputFor(S, text)
 resize:  authoritative size = A's visible tab; while hidden, the remote controller's CTRL resize applies.
          The controller's CTRL {t:resize, columns, rows, take:true} takes the size also from the visible tab
          (A's tab then shows it scaled) until A's user types or takes it back, or C stops holding the lease.
          A sends every PTY size to every viewer as CTRL {t:size, columns, rows}.
 detach:  C closes the attached tab → CLOSE ch → A unsubscribes. A's session is NEVER closed by detach,
          link loss, revocation or Remote Access off. Asserted by tests (§23).
 S ends on A → CTRL {t:ended} + CLOSE to every viewer; C shows "Session ended on <A>"
```

- **Desktop attach** (`attach.desktop`) works the same way. A sends a full snapshot, then subscribes to `frameUpdates`, re-encodes dirty rectangles (§9), and relays input only from the lease holder. Only direct-engine sessions are attachable.
- **Files for an attached SSH session** are not an attach (I33): the Remote devices page offers "Files" for an SSH session whose `host_id` resolves in C's vault, which opens that host's files through A with C's own SSH connection.
- On C, an attached tab without the lease shows a "View only" indicator in its pane (`session_workspace.dart`).

### 7.8a Session previews and the Host session chooser (added 2026-12-21)

The user asked (原话)「一个ssh正在被别的设备发起的时候 可以同步会话缩略图（全分辨率），然后进去操作才需要输密码，其次 默认逻辑改为不是立即发起 应该是 选择会话 或者在选择列表top添加新建会话」.

- **The chooser.** A Host card whose Host runs somewhere already (a Server Sync window, or a tab another device shares, §7.8 / Home) no longer re-enters a window at once, not even a single one. It opens a chooser: **New session** comes first, then one card per running session with a live thumbnail, its name and where it runs. Picking a card enters that session exactly as before (device tabs ask for control, Server Sync windows join); New session connects by the Host's Connection Source (a new Server Sync window when only Server Sync windows run and this device can start one). AI-driven UI actions (I29), which nobody watches, still re-enter a single window directly. The card menu's "New connection" stays.
- **Full-resolution thumbnails.** A terminal thumbnail keeps the session's own grid (columns × rows) and scales the whole grid down to the card, so it shows the same screen as the session, never a reflowed or cropped copy. A desktop thumbnail paints the whole desktop at its aspect ratio (2 fps). Thumbnails never type, resize or take the size; at most 8 are open per chooser, all closed with it.
- **Watching needs no PIN; working does.** Device thumbnails use a **preview link** (protocol §10.2b): `client_hello{mode: "preview"}` gets `auth: "preview"` without PIN or prompt and a non-resumable grant of tier `preview` that may only attach in view mode. Entering the session afterwards opens an ordinary link, with the PIN as before (or a resumed grant).
- **Who may preview (security trade-off).** Only a native device of the account that already authenticated in full on the target (PIN, approval or allow list, or a resume of such a grant) under the target's current revocation epoch and PIN generation, and that is not denied. With the PIN off, an allowed device may preview too. So a device enrolled by a phished login, or a device row a malicious server injects, still sees nothing until A's user allowed it or someone typed the PIN on it; a PIN change, Revoke all or Deny ends previews until the next full handshake. Web requesters never preview (the server serves their code, I5). This weakens I-level guarantees in one respect, which is the point of the request: a device that once knew the PIN can watch A's shared sessions later without typing it again. It still cannot type, resize, open anything else, or resume an ordinary grant.
- **Server Sync thumbnails** join the window's output read-only through the ordinary cloud SSH attach (the server already holds the plaintext, §6); they never send input or a resize, but count in the window's `attached_devices` while the chooser is open.
- **On A** preview viewers do not replace the requester's ordinary viewer of the same session, are not reported as viewers, never start a spawned session's clock, show no "connected" notice, and appear in Active Remote Sessions tagged "Preview". The feature is advertised as `session_preview`; a requester whose target does not advertise it shows the card without a thumbnail ("Update Atermius on <device>").
- **Not covered:** the iPhone-native host list has no chooser. The Web client shows Server Sync thumbnails but no device thumbnails (it cannot open preview links); those cards show "No preview".

### 7.9 Server-origin connections

**(a) Connection Source = Server.** This is existing infrastructure, now explicit per host.

| Protocol | Server source mechanism | Capability |
|---|---|---|
| SSH terminal | Server Sync: `cloud_ssh`, a server-held PTY that receives credentials | `cloud_ssh` |
| SSH without `cloud_ssh`, and SFTP/SCP | relay (`/relay/v1/connect`); SSH stays E2E and the server dials TCP | `relay` |
| Telnet | relay | `relay` |
| RDP / VNC | server guacd (`/desktop/v1/connect`); credentials pass through the server | `server_desktop` (new string for an existing path) |

An explicit Server source sends credentials only after this device acknowledged Server for the host (I35): `openTerminalTab` checks the acknowledgement and otherwise calls `askServerSourceConfirm(host)`, a one-time dialog in the active pane showing `cloudSshTrustNotice`. Without that callback (MCP, headless), it fails with "Confirm the Server connection for <host> in Atermius first".

**(b) A server-side engine through remote client A.** This is the guacd bridge, used **only by Web** requesters (I34).

```
C (browser)                         Server                                          A
 (link C↔A authenticated, 7.5, PIN if set; C is Web, so its grant is not resumable)
 C ─ CTRL ch0 {t:server_grant.request, protocol:"rdp", host, port} ─────────────────► A: Web requester? floor; stores
 ◄──────────────────────────────────────────────────────────── CTRL {t:server_grant, token, expires_at}  (one use, 60 s)
 -- POST /api/v1/remote/desktop-tickets {target_device_id, target_instance_id?, server_grant:token, protocol} ->
 <- 201 {ticket, connect_path:"/remote/v1/desktop", expires_at}
 == WSS /remote/v1/desktop: frame1=ticket, frame2=DesktopHello{protocol, certificate_sha256?, username, password, w, h}
                                    L: server-terminated link: link.offer{terminator:server, requester{kind:server, on behalf of C}}
                                    == link (target side) ◄── A connects
                                    HELLO server_open{token, on_behalf_of:C} ─────────► A: token valid, one use,
                                                                                        issued to a grant of C
                                    ◄────────────────────────────────────────────────── HELLO server_ok
                                    OPEN ch1 {kind:egress.tcp} (plaintext; target from token) → A dials → ACCEPT
                                    (A's dispatcher: anything but this single OPEN → REJECT UNSUPPORTED_KIND +
                                     LINK_CLOSE PROTOCOL_ERROR; the link is bound to the token's grant)
                                    only now bind a one-shot listener on the bridge address, port 0;
                                    desktop::handshake(guacd, hello, listener_ip, listener_port)
                                    accept exactly one TCP connection from guacd's IP within 10 s, close the
                                    listener at once → pump ⇄ ch1
 ◄═══ Guacamole stream (as /desktop/v1/connect) ═══
 A: Active Remote Sessions shows "RDP via Server for <C> (Web)"; Remote Access off, lock, revoke or
    the grant ending closes it ≤3 s
```

**Bridge hardening (S2).**
- The bridge address (the server's local IP towards guacd) is added to the fixed destination floor in `relay::relay_target_allowed` while `remote_access_server_desktop` is enabled, for every port. No Relay ticket or `/desktop/v1/connect` session of any account can make guacd dial a bridge listener, so another account's guacd session cannot be pumped into a victim's channel. The floor stays fixed and non-configurable; only this one server-owned address is added, so Relay to the server host's other addresses keeps working (§26).
- The listener exists only between ACCEPT and the first accepted connection (at most 10 s) and accepts only guacd's peer IP.

### 7.10 PIN set, change, reset and disable

All PIN operations happen on A, in the UI, and never touch the network. Each one increments the PIN record's `generation`, which makes every instance of A revoke all its grants within 1 s (§7.12).

```
Set (PIN Protection ON): dialog "New PIN" ×2 (PasswordField, numeric keyboard) → validate (I10)
   argon_salt=rand16, srp_salt=rand32; P = b64u(Argon2id(NFKC(pin), argon_salt, ops 3, mem 64 MiB, 32 B))
   x = SRP6Util.calculateX(SHA-256, N, srp_salt, I, P); v = g^x mod N
   verifier_ct = XChaCha20-Poly1305(K_pin_store, nonce, aad = "atermius-ra-v1 pin-store"||device_id, v)
     where K_pin_store (32 B) lives in the platform secure store, this-device-only (§16)
   under the "pin" ProcessFileLock: write pin.json {device_id, enabled, generation+1, srp_salt, verifier_ct,
     argon_salt, ops, mem, failures:0, ...} atomically, 0600 → advertise{pin_required:true}
Change: "Current PIN" verified locally (counts toward lockout) → "New PIN" ×2 → as Set
Disable: current PIN (local verify) OR account password (local verify, I11) → record {enabled:false, generation+1},
   verifier wiped → advertise{pin_required:false}
Reset (forgot PIN / hard lock): account password verified locally (I11) → wipe verifier + counters, generation+1
   → optional "New PIN" dialog (skippable → PIN off) → advertise
Every instance: watches pin.json; generation changed → grants.revokeAll() (CTRL revoked{PIN_CHANGED}, LINK_CLOSE)
The server is never contacted for any PIN operation; it only receives the next advert (pin_required flag).
```

- No instance keeps the verifier in memory: `target_hello` reads it to compute `B`, `pin_proof` reads it again (and rejects with `PIN_CHANGED` if the generation moved in between). After Change PIN, every window rejects the old PIN at once.
- If `K_pin_store` is missing or the record cannot be decrypted (for example the OS keychain was reset), the PIN is treated as hard-locked: Reset PIN is required. This fails closed.

### 7.11 Lockout, backoff and handshake guards (enforced on A, shared by every window, persisted)

| Consecutive failures | Effect |
|---|---|
| 1–4 | Rejected immediately (`PIN_INVALID`, `attempts_left` before backoff). |
| 5th and later | Locked for `30 s × 2^(n−5)`, capped at 60 min (`PIN_LOCKED`, `retry_after`). Handshakes during the lock are rejected *before* SRP, so they do not count. The advert carries `pin_locked: true` until the lock ends; the target reads the PIN status again then and advertises `pin_locked: false`. |
| 20 consecutive, or 50 within a rolling 24 h | **Hard lock** (`PIN_HARD_LOCKED`). Only a local Reset PIN on A clears it. The advert carries `pin_locked: true`, and requesters show "PIN locked on <A>". |

- A success resets the consecutive counter.
- **Lock ordering.** `pin_proof` takes the `pin` lock, re-checks the lockout, increments the counters and writes them **before** verifying `M1`, compares `M1` in constant time, and rolls the failure back on success (protocol §10.3). Proofs are therefore verified one at a time per device across all windows, and no burst of concurrent handshakes can test more guesses than the schedule allows.
- The counters live in `pin.json`; the replay guard, the in-flight handshake list and the rate counters live in `guard.json`. Both are written atomically under the same `pin` lock, so they hold across windows and restarts.
- **Replay guard.** `(requester_device_id, nonce)` pairs and `link_id`s from `client_hello` are kept for 15 min (at most 4096 entries; when full, new handshakes get `HANDSHAKE_RATE_LIMITED` rather than evicting live entries).
- Rate limits on A independent of the PIN, counted across all windows:
  - at most 10 concurrent handshakes;
  - at most 30 handshakes per minute in total;
  - at most 10 per minute per requester device.
- Requester side (C): at most 5 failed PIN attempts per target per 15 min, fresh PIN input for every attempt, and no automatic retry after `TARGET_UNVERIFIED` (protocol §10.3).
- The server adds coarse limits: link creation at 30 per minute per user and 10 per minute per pair.
- Every lock and hard lock shows an AppNotice on A ("Several wrong PIN attempts from <device>").

### 7.12 Grant TTL and revocation

- A grant belongs to one target instance and has an absolute lifetime of 8 h and an idle lifetime of 30 min (no open link); a Web requester's grant lapses 60 s after its last link. An instance holds at most 32 grants and evicts the oldest idle one first.
- Each grant records its tier, its requester, the `revocation_epoch` and the PIN `generation` it was issued under.
- A grant is revoked by:
  - Settings › Revoke on a device or session row (that requester's grants, plus a deny entry, I9);
  - Revoke Remote Access (all grants, plus deny entries for every known requester);
  - Remote Access off (all grants);
  - lock (all grants of the locking instance, I31);
  - any PIN state change (`generation` changes: all grants);
  - `peer.revoked{device_id}` from the server (requester device revoked or signed out): that device's grants;
  - expiry.
- **Cross-window delivery.** Revocations are written to `settings.json` (`revocation_epoch` increments for "all"; `requesters[id].state = denied` for one device) or `pin.json` (`generation`). Every instance watches both files and applies the change within 1 s. Disconnect is delivered through `DELETE /api/v1/remote/links/{id}` and, for the case where the server does not cooperate, through `settings.json.close_links` (link ids, kept 10 min), which the owning instance enforces.
- On revocation, the owning instance closes every link of the grant (`CTRL revoked`, `LINK_CLOSE GRANT_REVOKED` or `PEER_DENIED`, then WebSocket `4403`), including server-terminated links bound to it, and later resumes fail with `GRANT_UNKNOWN`.
- C keeps its resumption secrets in memory only, and drops them on sign-out, lock, `GRANT_UNKNOWN`, or expiry.
- **Exception: the headless Linux tool** (`tools/atermius-mcp-linux`, design note added 2026-12-05). Every SSH connection it makes through a device runs as its own short-lived `ProxyCommand` process, so a resumption secret held in memory would never be reused and every MCP connection would need a PIN, which MCP must never answer (I29). It therefore keeps the grant it received after a PIN handshake typed in a terminal (`remote-access pair`) on disk, in `resume.json` (mode 0600, in its 0700 per-device state directory next to the device's signing key, which already gives the same access). The bounds stay the target's: it is used only for the target instance that issued it, only before the announced `expires_at` (≤ 8 h) and only within the announced `idle_ttl` of its last use (minus 10 s; refreshed every minute while a link uses it); it is dropped on `GRANT_UNKNOWN`, `GRANT_REVOKED`, `revoked`, a new `pair`, and `account logout` removes the whole state directory. The PIN itself is never stored.

### 7.13 Requester authorization on A (allow list, deny list, tiers)

A keeps one record per requester device it has seen, in `settings.json.requesters`: `{state: "allowed" | "denied" | "known", name, platform, key_fingerprint, decided_at}`. The server cannot change it.

**Full handshake decision** (after signature, account, replay and rate checks):

| Requester state | PIN on | PIN off |
|---|---|---|
| `denied` | `reject PEER_DENIED` | `reject PEER_DENIED` |
| `allowed` | `auth: pin` | `auth: none` |
| `known` or new | `auth: pin` | `auth: approval`: ask A's user (below) |

**Approval prompt on A.** `askRemoteAllow(RemoteAllowRequest)` shows a pane-scoped `showAppDialog` in the window of the instance doing the handshake: "<name> (<platform>, <fingerprint>) wants to use this device remotely. [Allow] [Deny]". Allow → `allowed`, `approval_ok`. Deny → `denied`, `PEER_DENIED`. No answer within 60 s, no window to show it in (hidden window, background engine), or an MCP-driven UI → `PEER_NOT_ALLOWED`; nothing is persisted. The dialog is `McpUiProtected`. At most one approval prompt per requester is open at a time; others for the same requester wait for it.

**Tier of the resulting grant.**

| Grant | Tier |
|---|---|
| Requester `allowed` (with or without PIN) | `strong` |
| PIN-verified, not Web, not `allowed` | `strong` |
| PIN-verified Web requester, not `allowed` | `limited` |

`limited` allows `egress.tcp`, `list.serial_ports`, view-only `attach.terminal`/`attach.desktop` and `server_grant.request`. It refuses `spawn.console` (shell or serial), `spawn.session`, `session.end`, `mode: "control"` and control requests (`FEATURE_OFF`). A device is treated as Web if its signed `client_hello` platform, its pinned platform or the directory says so (protocol §10.1).

**Settings › Sessions › Devices** lists every record with its state and fingerprint and offers Allow, Deny (= Revoke) and "Allow again". "Revoke Remote Access" sets every record to `denied`.

---

## 8. Data plane mechanics

### 8.1 Framing and multiplexing

- One link multiplexes up to 16 channels.
- Requesters allocate odd channel ids. The ids are visible to the server, so it can do accounting, caps and teardown without seeing contents.
- The frame types are HELLO, OPEN, ACCEPT, REJECT, DATA, WINDOW, CLOSE, CTRL, PING, PONG and LINK_CLOSE. The exact layout is in the protocol document, §8.
- `LinkPool` on C keeps at most one link per target instance per process, and reuses it for every channel to that instance.
- The server allows 4 concurrent links per (requester device, target device, terminator), which covers several windows on C.

### 8.2 End-to-end encryption and replay protection

- **Keys.** After the handshake each direction has its own key and a 16-byte IV prefix, derived with HKDF from the master secret and salted with the `link_id`.
- **Cipher.** XChaCha20-Poly1305-IETF from sodium. The nonce is `iv_dir || seq_be64`. The AAD is `"ARL1" || link_id(16) || header(14)`.
- **Ordering and replay.** `seq` starts at 0 per direction per link, counts every binary frame including HELLO, and must be exactly the previous value plus 1.
  - Any gap, duplicate, reorder or failed tag is fatal: `LINK_CLOSE`, then close `4400`.
  - The server also checks seq continuity, which stops a misbehaving client early, but it cannot forge frames.
  - Because keys are per link and fresh ephemeral keys are mixed in on resume, a recorded link can never be replayed into a new one.
- **Server-terminated links** have no E2E encryption: the server is the endpoint. The same header and sequence rules apply.

### 8.3 Flow control and backpressure

- **Credits.** Each channel has a per-direction receive window, announced in OPEN and ACCEPT:

  | Channel kind | Window |
  |---|---|
  | terminal | 256 KiB |
  | egress | 1 MiB |
  | files | 1 MiB |
  | desktop | 4 MiB |

  A sender may have at most `window` bytes of DATA payload unacknowledged. The receiver returns credit with WINDOW frames once data has been *consumed*: written to the TCP socket and flushed on A, or read by the stream subscriber on C. Exceeding the credit resets the channel with `PROTOCOL_ERROR`.
- **Egress on A.** When credit runs out, A pauses its TCP read subscription. TCP backpressure then reaches the target.
- **Terminal output on A.** It never blocks A's session. When a viewer's credit is exhausted, A buffers up to 512 KiB for that viewer. Beyond that the viewer is closed with `SLOW_CONSUMER`, and C can reattach and get a fresh snapshot. This is the live-window broker discipline.
- **Desktop on A.** Latest-wins: dirty regions are merged while waiting, and there are at most 2 unacknowledged frames.
- **Server.** Writes are awaited, one frame is in flight per direction, the write timeout is 30 s, and there is no per-link queue. A stalled reader stalls its writer's socket, never the server's memory.

### 8.4 Conflict handling

| Situation | Rule |
|---|---|
| Terminal input | A's local keyboard is always live. At most one remote controller lease per session. A `takeover` request needs explicit user confirmation on C, and the previous holder is notified. |
| Terminal size | It follows A's visible tab. When A's tab is hidden, it follows the remote controller. Viewers render at the authoritative size. |
| Desktop input | Same lease as terminals. Remote resolution changes are not allowed, because A's view owns the size. |
| Two requesters spawning on the same serial port | The second gets `SERIAL_BUSY` and the UI offers to attach to the existing session. |
| A remote spawn while A's user is working | The spawned tab is added to A's tab bar without activation; A's active tab and page never change. |
| Duplicate attach from the same requester device | The newer channel replaces the older (`CLOSE{replaced}`). |
| Settings change during use | Applied immediately (§7.3, §7.4, §7.10). |
| Files | No locking. SFTP operations are atomic per request, and the existing `renameNoReplace` semantics prevent clobbering. |

### 8.5 Loop and duplicate-route prevention

- The server rejects requester == target with `409 REMOTE_LOOP`. C treats `device:<self>` as Local (I28).
- The egress handler on A **never** looks at host connection sources. It dials directly, never chains through another device or the server, and never opens a link itself.
- Remote-attached views and moved-window mirrors are never reported or attachable, so the attach depth is 1 and attach rings are impossible.
- An idempotent `request_id` and the 4-links-per-pair cap stop duplicate links. `LinkPool` reuses links.
- A duplicate control instance replaces the older one (`4409`).
- No frame carries a forwarding address. The topology is always requester ⇄ server ⇄ target.

### 8.6 Timeouts and resource recycling

| Phase | Timeout |
|---|---|
| Control, link and desktop first frame (pre-auth permit) | 10 s |
| Link pairing | 20 s |
| Handshake | 120 s at A; 150 s handshake-phase cap at the server |
| A's approval prompt | 60 s |
| Egress DNS | 5 s |
| Egress connect | 15 s |
| Bridge accept | 10 s |
| Link with no channels | 15 s (client linger) / 120 s (server, after the handshake phase) |
| Link lifetime | 24 h |
| Grant idle | 30 min (Web: 60 s after the last link) |
| Replay guard entries | 15 min |
| Spawned session detached | 30 min |

- Every channel, link or control close releases its semaphore permits, counters and subscriptions in `Drop` guards on the server and in `finally` blocks on the client.
- Nothing remote-related is persisted on the server except the advert row and audit events.

---

## 9. Per-protocol adapters

| Protocol | New connection via A (requester C) | Target-side handler (A) | Access a session already on A | Server source |
|---|---|---|---|---|
| SSH | Saved Host: `spawn.session` — A connects with its own copy of the Host, C is attached in control mode with the prompt relay (§7.7a). Otherwise (fallback, file tabs, forwards, MCP): `RemoteEgressSocket` as `SshService(useRelay: false, directSocketConnector:)`; jump hop 0 through A | `spawn.session` (tier `strong`), `egress.tcp` | `attach.terminal` via `TerminalAttachFeed` (`MirroredTerminal`) + `sendTerminalInputFor`/`resizeTerminalFor` | Server Sync (`cloud_ssh`) / relay |
| SFTP | SFTP on C's SSH connection over egress (the file tab reuses the SSH tab's connection) | `egress.tcp` | "Files" for an SSH session on A whose host resolves in C's vault: that host's files through A with C's credentials (I33) | relay (no Files on Server Sync tabs, I30) |
| SCP | `scp` exec on C's SSH connection over egress, with the existing `scpUploadCommand`/`scpDownloadCommand` built on C | `egress.tcp` | as SFTP | relay |
| TELNET | Saved Host: `spawn.session` (§7.7a). Otherwise and in the browser: `RelayTelnetChannel(RemoteEgressSocket)` | `spawn.session` (tier `strong`), `egress.tcp` | `attach.terminal` | relay |
| CONSOLE (shell) | `spawn.console{shell}` (A runs the PTY) | `spawn.console` (Windows, Linux, macOS), tier `strong` | `attach.terminal` | n/a |
| CONSOLE (serial) | `spawn.console{serial}`; ports from `list.serial_ports`, exact match only | `spawn.console`: Windows `COMn`, macOS `/dev/cu.*`, **Linux `/dev/tty{S,USB,ACM,AMA}*`, `/dev/serial/by-id/*` (new)**, Android USB adapters with permission; tier `strong` | `attach.terminal{encoding:raw}`: byte-exact through `LocalConsoleRawBytes` (history from its raw ring) | n/a |
| VNC | Route tunnel: endpoint `127.0.0.1:<tunnel port>` (native); server bridge (Web) | `egress.tcp` | `attach.desktop` (direct-engine sessions only) | server guacd |
| RDP | Route tunnel plus `ssh_tunnel_port` (native engine), or route tunnel plus local guacd (Linux without the engine); server bridge (Web) | `egress.tcp` | `attach.desktop` (direct-engine sessions only) | server guacd |

**Terminal adapter on C.** `RemoteAttachedConsole implements LocalConsole`:

- `output` decodes DATA as UTF-8 (`allowMalformed`), or keeps the raw bytes for serial.
- `input` sends DATA, but only while C holds the lease. Otherwise input is dropped and the pane shows "View only".
- `resize` sends CTRL, and `takeSize` sends it with `take: true` (only while holding the lease).
- `close()` only **detaches**, unlike `MovedTerminalConsole.close` (`requestUserClose`).

A normal tab hosts it, with `TerminalTabSession.remote = RemoteTabBinding{deviceId, instanceId, sessionId, mode, spawned}` (§21.4), a remote badge in the tab bar, and a menu with "Take control", "Release control" and "Detach", plus "End on <device>" when spawned.

**Terminal attach on A.** `TerminalAttachFeed` (C4, `lib/terminal/terminal_attach_feed.dart`) is extracted from `LiveTerminalBroker`: it subscribes to `mirroredOutput` (or to the raw byte ring for serial) before it snapshots history and sequence, enforces the input caps (8 KiB per frame, 64 KiB/s) and the 512 KiB per-viewer backlog. `LiveTerminalBroker` is changed to use the same helper, so both paths share one implementation.

**Desktop attach codec (C5).**

- `DesktopFrameFeed` (C5, `lib/desktop/desktop_frame_feed.dart`) is extracted from the desktop-window broker in `desktop_window_native.dart`: the full snapshot (`display.layer(0).snapshot()` → clone → `toByteData(rawRgba)`), frame-ack accounting and input validation (key, mouse, wheel, paste limits). The broker is changed to use it.
- On attach, A sends one full RGBA snapshot rect (protocol §14.3, `format` 1), then BGRA dirty regions from `frameUpdates` (`format` 0), each:
  1. copied out of the `DesktopFrame` synchronously (the engine buffer is released right after the event);
  2. compressed with zlib (`ZLibCodec(level: 1)`, `dart:io` on A);
  3. fragmented into payloads of at most 32 KiB;
  4. sent, followed by a `frame_end` record.
- Throughput limits: at most `max_fps` frames per second (default 8, maximum 15) and at most 2 unacknowledged frames.
- **Memory.** While it waits, A keeps copied regions in a per-attach pending list of at most 8 MiB. When a new region would exceed that, A drops the list and marks a full snapshot as due (latest wins). The transient snapshot buffer is `width·height·4` (at most 64 MiB at the 4096 × 4096 desktop limit). With at most 4 viewers per session, the worst case per session is 4 × 8 MiB plus one snapshot.
- Only direct-engine sessions emit `frameUpdates`. C5 sets `SessionReporter.desktopAttachable` to `(session) => session.directEngineActive` (a getter C3 adds to `DesktopSession`), so guacd-path sessions are reported with `attachable: false`.
- On C, `RemoteMirroredDesktop` implements the same surface as `MirroredDesktopSession`, so `DesktopView` renders unchanged. It enforces the receiver bounds of protocol §14.3 and inflates with a bounded, chunked decoder that stops as soon as the output would exceed `w·h·4` (`dart:io` `ZLibDecoder.startChunkedConversion` on native; on Web a chunked `package:archive` inflater, or a small bounded inflater in C5 if the package exposes none).
- Input messages mirror the existing desktop-window broker messages (key, mouse, wheel, paste) and go through `DesktopFrameFeed`'s validation.

---

## 10. Account isolation and authorization checklist

**Server.**

- Every REST handler starts with `auth::authenticate`. Target lookup is `WHERE user_id = auth.user_id AND device_id = ? AND status = 'active'`; a miss is a uniform 404 `REMOTE_DEVICE_NOT_FOUND`.
- Link and desktop tickets are bound to `(user_id, device_id, session_id, role, link_id)`. Consuming a ticket rechecks that the session is active.
- `link.offer` is delivered only to control sockets whose bound user equals the link's user.
- `device.changed` reaches only sockets of the same user. `GET /remote/devices` returns only the caller's devices.
- `DELETE /remote/links/{id}` is allowed only for the link's participants, and returns 404 to everyone else.
- Adverts are accepted only from the device they name, signed with that device's key.
- Pre-auth sockets hold only pre-auth permits; authenticated capacity is taken after the ticket (§4.2).
- With `remote_access_server_desktop`, the bridge address is in the fixed Relay/desktop destination floor (§7.9b).

**Target (A).**

- The workspace must be unlocked and Remote Access on; otherwise offers are declined.
- `client_hello.account_id` must equal A's account.
- `requester_device_id` must equal `linked.peer.device_id`, must be active in `GET /api/v1/devices`, and its signature must verify with the pinned key.
- `link_id` must match the link; `time` must be within ±300 s; the nonce and `link_id` must pass the replay guard.
- The requester must not be denied; with the PIN off it must be allowed, or A's user must allow it now (§7.13).
- **Dispatcher invariant (C2).** On a `terminator: server` link, only `server_open` and then exactly one `egress.tcp` OPEN on channel 1; on a `terminator: device` link, never `server_open`. Anything else: REJECT `UNSUPPORTED_KIND`, LINK_CLOSE `PROTOCOL_ERROR` (protocol §10.6).
- Each OPEN is checked against Remote Access, the grant (non-null except for the single server-terminated egress, which carries the token's grant), the tier, the feature, Session Sync (for attach), caps and the floor. Every handler other than `egress.tcp` rejects `serverTerminated` opens itself as well.
- `server_open` tokens must be one use, unexpired, and issued to a valid grant whose requester is `on_behalf_of` and is not denied.

**Requester (C).**

- The `target_hello` signature must verify with A's pinned key, `ch` must match, and `link_id` must match.
- Advert signatures are verified before showing `pin_required` or features, and adverts older than the highest verified `seq` are ignored.
- Downgrade and first-contact rules (protocol §10.2): `PIN_REQUIRED`, `pin_seen` confirmation, unverified-device confirmation.
- The PIN is never cached; `M2` must verify.

---

## 11. Platforms: requester, target, auto start, background

| Platform | Requester | Target | Auto Start | Background Service |
|---|---|---|---|---|
| Windows | yes, every protocol | yes: egress, shell, COM serial, attach (terminal, direct-engine desktop) | HKCU `Run` value `Atermius` → `--background` (existing `WindowsLoginItem`) | Tray plus hide-on-close (existing runner) |
| Linux | yes, every protocol. RDP uses the bundled engine when `ATERMIUS_RDP_LIBRARY` is present, otherwise the local guacd (4822) through the route tunnel; both E2E | yes: egress, shell, **serial (new; also enabled for local consoles)**, attach (terminal; desktop only for direct-engine sessions) | XDG autostart `.desktop` → `--background` (existing) | StatusNotifierItem tray (existing) |
| macOS | yes | yes: egress, shell, `/dev/cu.*` serial, attach | **new**: `SMAppService.mainApp` (13 and later) or a LaunchAgent plist (12), through `atermius/login_item` | **new**: `NSStatusItem` menu (Open / Quit) and no termination after the last window closes |
| Android | yes | yes while the process lives: egress, USB serial (adapters that already have permission), attach (no local shell) | **new**: `BOOT_COMPLETED` receiver → background agent FGS → cached `FlutterEngine` running `main(['--background'])` | **generalized** background agent foreground service (`specialUse`), started while Remote Access or MCP needs it |
| iOS | yes | foreground only; the device shows offline in the background | not supported (OS) | not supported (OS); the settings row shows "Only while Atermius is open" |
| Web | yes, `limited` tier unless allowed on A (I5). SSH and Telnet run E2E in the browser; RDP and VNC need `remote_access_server_desktop`; terminal and desktop attach (view-only unless allowed) | no (no raw TCP, PTY or background) | n/a | n/a |

On every platform the target role needs an **unlocked workspace** (I31). Auto Start and `--background` bring the device online only when the workspace unlocks through the remembered key; otherwise the device stays offline until the user unlocks.

**Background host (C8).**

- `AppBackgroundController` (singleton `AppBackgroundController.instance`, like `McpService.instance`) owns `app-background-v1.json` (`{background, auto_start}`), stored device-locally, never synced and excluded from backups (§16). It implements `AppBackgroundSettingsApi` and `BackgroundKeepAlive` (§21.2), and `main.dart` registers it as `BackgroundKeepAliveRegistry.instance`; C2's controller acquires the `remote_access` reason through that registry, so neither slice imports the other.
- Migration on the first read when the file is absent:
  - `background = mcp.enabled && mcp.resident`, so existing MCP users keep their tray;
  - `auto_start = mcp.startAtLogin`.
- `McpBackgroundHost` becomes `AppBackgroundHost` with the same runner bridge:
  - Hide-to-tray on close: `background && trayConfirmed`.
  - `--background` start stays hidden: `background && trayConfirmed`. Otherwise the window shows after 30 s, as today.
  - Tray strings become generic (`appTray*`).
- `McpService.resident` and `startAtLogin` delegate to the controller. The MCP page loses its two switches and gains a status row, "Background: On/Off › Remote Access & Security".
- Android: `BackgroundAgentService` (formerly `McpForegroundService`) is driven by Dart `BackgroundAgent.acquire(reason)` / `release(reason)`.
  - Its notification lists the active reasons. The notification's Stop action ends every reason for the current run only: MCP stops listening and remote access goes offline until the next launch. The stored settings are untouched. C2 learns it through `BackgroundKeepAlive.stoppedThisRun`/`runStopped` (§21.2): it runs the §7.3 local teardown, advertises `remote_access: false` and drops the target role without writing `settings.json`; the switch reads Off for the rest of the run, and turning it on again in Settings brings remote access back while the app is open.
  - `MainActivity.keepEngineOnBack` uses `BackgroundAgentLease.active()`.
- Boot: `BootReceiver` reads `SharedPreferences("atermius_background")`, which Dart mirrors whenever the settings change (excluded from backup, §16).
  - If `auto_start && background`, it starts the service with reason `boot`. The service creates and caches the engine, and Dart restores the stored session through the native remembered key; without it the workspace stays locked and remote access stays offline (I31).
  - Remote Access starts if enabled. If no reason remains after 60 s, the service stops itself.

---

## 12. Settings › Remote Access & Security

Section id `remote-access`, icon `Icons.settings_remote_outlined`. It sits after `mcp` in the account settings and is wrapped in `McpUiProtected`. The page is plain: controls, status lines and one-line warnings only.

**Cards and items, in order:**

1. **Remote access**
   - Remote Access `[switch]`, with a status line: Online / Connecting / Offline (retrying) / Locked: unlock to allow remote access / Not available on this server / Not supported on this device / Only while Atermius is open (iOS, or Android without Background).
   - Warning line while on with PIN off: "PIN protection is off".
   - Remote Session Sync `[switch]`.
   - Device Name `[text field + Save]`, with this device's key fingerprint as a status line ("Key SHA256:…").
2. **PIN**
   - PIN Protection `[switch]`, with status Off / On / Locked until hh:mm / Locked: reset required.
   - Warning line, always shown while the PIN is on: "A PIN typed in a web browser is only as safe as the server" (I5).
   - Change PIN `[button]`.
   - Reset PIN `[button]`.
3. **Sessions**
   - Active Remote Sessions `[list]`, aggregated from every window of this device (`instances/*.json`), one row per inbound link: requester device · platform ("Web" label for Web requesters) · key fingerprint · channels (kind, protocol, host label resolved locally: the name of the Host saved in this device's Vault for the channel's address and port, Hosts of the channel's protocol first; `address:port` when none is saved, such as quick connect) · since · PIN-verified / Allowed marker · "via Server" for server-terminated links · `[Disconnect]` `[Revoke]`. The empty state reads "No remote sessions".
   - Devices `[list]`: every requester A has seen, with state (Allowed / Denied / PIN only), platform and fingerprint, and `[Allow]` / `[Deny]` / `[Allow again]`.
   - Revoke Remote Access `[button, destructive, confirm dialog: "Every device will need to be allowed again"]`.
4. **Startup**
   - Background Service `[switch]`.
   - Auto Start `[switch]`.

**Dependency rules.** The UI enforces them and the controller re-checks them, so MCP or scripts cannot bypass them.

| Item | Enabled when | Default | Side effects / invariants |
|---|---|---|---|
| Remote Access | account workspace; `remote_access` capability; platform can be a target (not Web); workspace unlocked | off | ON: prompts to set a PIN (skippable). OFF: 7.3, and Session Sync is forced off. Never changed by Auto Start, Background, lock, the server or MCP. |
| Remote Session Sync | Remote Access on | off | OFF: `state.clear` and attach channels closed. Cannot be on while Remote Access is off. |
| Auto Start | Background Service on and `autoStartSupported` | off | Never touches Remote Access. Turning Background off turns Auto Start off. |
| Background Service | `backgroundSupported` | off (migrated from MCP) | OFF: Auto Start off; Android releases the `remote_access` reason (Remote Access then works only while the app is open). |
| PIN Protection | account workspace (configurable even while Remote Access is off) | off | ON: set PIN. OFF: current PIN or account password. Revokes all grants; advert updated. |
| Change PIN | PIN on and not hard-locked | — | Current PIN, then new PIN twice. Revokes all grants. |
| Reset PIN | PIN on (including when locked) | — | Account password verified locally (I11). Wipes the verifier and counters, revokes all grants, then optionally sets a new PIN. |
| Active Remote Sessions | Remote Access on (otherwise the list is empty and hidden) | — | Disconnect closes one link in whichever window owns it (I9). Revoke denies that requester device on A (persisted) and closes its links in every window. |
| Devices (allow/deny) | Remote Access on | empty | Allow / Deny / Allow again write `settings.json.requesters`; every window applies the change within 1 s. Denied devices are refused before any PIN check. |
| Revoke Remote Access | at least one grant, link or known requester exists | — | Revokes every grant, closes every link in every window, and denies every known requester. Remote Access stays on. |
| Device Name | account workspace | OS hostname or model | 1–64 characters, no control characters. Reported in device activity and the next advert. Local only, never synced to other devices. |

- In local-profile settings, only the Startup card is shown (`remote-access` section with device-level items).
- iPhone navigator: bucket "Security", tint indigo, `iosValue` "On"/"Off" from Remote Access.
- Every dialog uses `showAppDialog`. PIN fields are plain `PasswordField`s with no `canReveal`. Notices use `AppNotices`.
- The PIN dialogs, the requester PIN and confirmation prompts and A's Allow/Deny prompt are wrapped in `McpUiProtected` (I29).

---

## 13. Edit page: Connection Source

### 13.1 Model and compatibility (`domain/connection_source.dart`, §21.3)

- **New manifest key.** `connection_source` ∈ {`local`, `server`, `device:<uuid>`}. It is stored in the encrypted host manifest, synced, and field-merged; C7 adds it to `_hostEditorManifestEntries`.
- **Legacy key.** `ssh_connection_mode` ∈ {`cloud`, `device`} (SSH only).
- **Reading:**
  1. Parse `connection_source`.
  2. Compute the legacy projection of the parsed value: local → `device`, server → `cloud`, `device:X` → `device`.
  3. If the legacy key is present and differs from that projection, an older client edited it more recently, so the legacy value wins: `cloud` → Server, `device` → Local. For `device:X` this means only a legacy `cloud` overrides it; a legacy `device` keeps `device:X`.
  4. If neither key is present, the source is unset.
- **Writing:**
  - Local, Server or `device:X` on SSH: write `connection_source` and the matching legacy key (`device`, `cloud`, `device`).
  - Unset: remove both keys.
  - Non-SSH hosts: write only `connection_source`.
- **Why `device:X` writes `device`** (I37): an old native client then connects locally, never through the server (a missing key would let it follow the account's "Use Server Sync by default" preference); and an old editor, which writes `ssh_connection_mode = device` on every save while the cloud choice is shown, no longer turns `device:X` into Local. Old Web clients still use Server Sync, which is their Local. The cost: an old client cannot switch a `device:X` host to Local (its `device` choice looks like an untouched value), only to Server.
- `HostRecord.prefersCloudSsh` stays as a derived getter (server → true, local and device → false, unset → null), so older call sites keep compiling.

### 13.2 Dropdown behaviour

- **Where it appears.**
  - `DropdownButtonFormField` with key `${prefix}_connection_source`, which replaces `${prefix}_cloud_ssh`. On iPhone it is an `IosPickerRow`.
  - Shown for SSH, Telnet, RDP and VNC in account workspaces. Hidden in the local-profile editor.
- **Items:**
  - **Local**: always present. On Web it is labelled "Local (browser via server)" (I5).
  - **Server**: enabled only when the server supports it for the protocol (§7.9a). Otherwise it is disabled and labelled "Not available on this server".
  - **Remote clients**: only when the `remote_access` capability is present. Each entry is a device with an advert, excluding Web devices. The current device is not listed; a stored `device:<self>` is shown first as "<name> (this device)" and behaves as Local (I28, I36). Each shows a platform icon, the name (advert name, then activity name, then enrollment name), a short key fingerprint in its tooltip or subtitle, and a status dot:

    | Status | Dot | Selectable |
    |---|---|---|
    | Available | green | yes |
    | Offline | grey | yes, with a warning |
    | Remote access off | — | no ("Remote access is off") |
    | Locked | grey | yes, with a warning ("Locked") |
    | PIN locked | — | yes, with a warning |

  - A saved `device:X` that is not in the directory shows as "Unknown device" with a warning, and stays selected until changed.
- **Live updates.** While the editor is open it holds a `RemoteDirectory.subscribe()` handle, so the list updates live through the control socket.
- **Unset hosts** display "Local (default)" or "Server (default)" (I4).
- **Helper line** (one line) below the dropdown:
  - Server: `cloudSshTrustNotice`, the existing text.
  - Remote client: "End-to-end encrypted between this device and <name>".
  - RDP or VNC through a remote client from Web or Linux without the engine: "Desktop runs on the server via <name>".

### 13.3 Connect behaviour (no silent fallback)

**`AppController.openTerminalTab` is the single dispatch point by source** (C3). The UI, MCP (`app_mcp_workspace.dart`), Duplicate tab, restore and the Files page all call it, so the same host connects the same way from every entry point:

```
openTerminalTab(host, {onTabOpened, userStarted, activate, HostConnectionSource? sourceOverride}):
  host   = _hostSavedNow(host)
  source = sourceOverride ?? HostConnectionSource.ofHost(host)
  if source is device(<this device>) → source = local                       (I28)
  server   → requireServerAck(host) (I35), then
             SSH with cloud_ssh → openServerSyncTab;
             otherwise _openTerminalTab(route: server): relay for SSH/SFTP/SCP/Telnet, /desktop/v1/connect for RDP/VNC;
             capability missing → error tab "Server connections aren't available on this server"
  device:X → _openTerminalTab(route: device X) — never Server Sync, on Web too; availability checked first
  unset/local → today's rule: Web with cloud_ssh → openServerSyncTab; else _openTerminalTab(route: local)
```

- `connectHostWithSource(host)` (C7, replaces `connectHostWithCloudChoice`) keeps the one UI-only rule from today: an **unset** SSH host follows the account preference "Use Server Sync by default" (`prefersCloudSsh()`), calling `openServerSyncTab` directly as now. Everything else calls `openTerminalTab(host)`.
- Explicit one-off actions ("Connect via cloud" in host menus) call `openServerSyncTab` directly as today; the user's click is the acknowledgement.
- **Remote client availability.** Before opening a remote-client connection, the controller checks availability from the directory, refreshing it once if older than 10 s. If unavailable, the tab opens in an **error state** in its pane (`session_workspace.dart`, C3): "<Device> is offline" / "…has turned off remote access" / "…is locked" / "…is no longer available". The pane offers "Retry" and "Edit host". There is no connection attempt through another source. A PIN lock in the advert is shown (dropdown status and warning, Remote devices) but does not stop the attempt: `pin_locked` covers temporary lockouts as well as the hard lock, and a resumable grant still connects, so the handshake reports "…PIN is locked. Try again in N s" (`PIN_LOCKED`) or "…Reset it on that device" (`PIN_HARD_LOCKED`).
- **Prompts** for the PIN, unverified devices and PIN-turned-off confirmations go through `AppController.askRemotePin(tabId, request)`, which `app_shell.dart` installs next to `askSshUserInfo` (C6); they appear in the connecting tab's pane.
- Menus: the existing "Connect via cloud" action stays as an explicit one-off override. Host cards show a device badge (`Icons.devices_outlined`) next to the existing cloud badge, and tabs connected through a device show the same badge.

---

## 14. Limits

### 14.1 Server

| Limit | Value |
|---|---|
| Pre-auth admission | control 64 global / 8 per client network; link and desktop 128 global / 8 per client network; released after the first frame or 10 s |
| Control sockets (after ticket) | 512 global (own semaphore), 32 per user, 8 per device |
| Control first frame | 10 s, ≤ 4 KiB |
| Control message | ≤ 64 KiB |
| Control inbound rate | 20 frames/s sustained, burst 60 → `4429` |
| Control outbound | queue of 64 messages, 1 s send timeout → close `4408` |
| Heartbeat | Ping every 40 s; idle close at 100 s |
| Sessions | 64 per instance, 128 per device; `state.*` frame ≤ 32 KiB |
| `device.changed` | debounce 250 ms, ≤ 4/s per device; 16 subscribed sockets per user |
| Tickets (in memory) | 30 s TTL capped by the session's refresh expiry; ≤ 4096 outstanding globally. Control 30/min per user and 12/min per session; links 30/min per user and 10/min per pair; desktop 10/min per user |
| Advert | ≤ 4 KiB, `seq` strictly increasing, `issued_at` within ±10 min |
| Links | 256 global (pairs; own semaphore); per user `ATERMIUS_REMOTE_ACCESS_MAX_LINKS_PER_USER` (default 16, range 1..64); 4 per (requester, target, terminator); 32 pending per user |
| Link pairing | 20 s |
| Link frame | WebSocket message ≤ 36,864 B; body ≤ 32,784 B (32 KiB + 16-byte tag) |
| Link channels | ≤ 16 open |
| Link lifetime / no-channel idle / bytes | 24 h / 120 s (after the handshake phase; that phase ≤ 150 s) / 16 GiB |
| Link write timeout | 30 s per frame; Ping every 30 s, Pong timeout 75 s |
| Session sweeper | every 2 s, IN-lists of ≤ 500 ids |
| Desktop bridges | 32 global, 4 per user; accept 10 s; WebSocket message ≤ 96 KiB (as `/desktop`) |
| `request_id` idempotency | 60 s, 256 entries per user; stores `request_id → link_id` only (a repeat mints a fresh ticket) |
| Bridge floor | the guacd-facing bridge address, all ports, while `remote_access_server_desktop` is on |

### 14.2 Client

| Limit | Value |
|---|---|
| Grants (A) | per instance; 8 h absolute, 30 min idle (Web: 60 s after the last link), ≤ 32 |
| Handshakes (A) | across all windows: ≤ 10 concurrent, ≤ 30/min total, ≤ 10/min per requester; 3 `client_hello` per link; 120 s; `time` ±300 s; replay guard 15 min, ≤ 4096 entries |
| Approval prompt (A) | 60 s; one open prompt per requester |
| PIN | 6–32 characters (NFKC); lockout per §7.11 |
| PIN attempts (C) | 5 failures per target per 15 min; no PIN caching; one automatic full retry at most |
| Channels | 16 per link, 64 per device (A) |
| Viewers | 4 remote viewers per session, 1 remote controller |
| Windows | terminal 256 KiB, egress 1 MiB, files 1 MiB, desktop 4 MiB; per-viewer terminal backlog 512 KiB |
| Desktop attach | default 8 fps, max 15; ≤ 2 unacknowledged frames; pending regions ≤ 8 MiB per attach; size ≤ 8192²; inflated rect ≤ 64 MiB; paste ≤ 64 KiB |
| Spawned sessions | ≤ 8 per device; detached TTL 30 min |
| Host sessions opened for a requester (`spawn.session`) | ≤ 16 open per requester device (`CHANNEL_LIMIT`, then C uses egress); no TTL (ordinary tabs); prompt relay ≤ 8 prompts, ≤ 1024 characters per response, answer ≤ 24 KiB |
| Server grant tokens | 60 s, one use, ≤ 8 outstanding per instance, Web requesters only |
| Egress | DNS 5 s, connect 15 s |
| Reporter | coalesce 250 ms |
| Link linger | 15 s |

---

## 15. Multi-node behaviour

- **v1: single node.**
  - The PostgreSQL runtime does not advertise `remote_access` or `remote_access_server_desktop`.
  - `/api/v1/remote/*` stays outside `pg_sync_route_is_supported`, so it returns 503 `PG_SYNC_SCOPE_LIMITED`.
  - `/remote` is excluded from the SPA fallback (`pg_web_fallback_request_is_supported`), so `/remote/v1/*` is never served as a page.
  - Tests in `pg_sync_scope_tests` pin this.
  - The SQLite runtime is single-process by construction (`acquire_runtime_lock`), so in-memory registries are authoritative.
  - This matches collaboration, cloud SSH and share links (ADR A1).
- **v2 sketch (not built).**
  - `remote_device_leases(device_id, instance_id, node_id, lease_expires_at)`, renewed every 10 s, as with `relay_connection_leases`.
  - A payload-carrying `pg_notify('atermius_remote_v1', json ≤ 4 KiB)` for `link.offer` and `device.changed` across nodes.
  - Data links need both sockets on one node. The offer would carry a node-scoped `connect_path` (`/remote/v1/link?node=<id>` routed by the proxy), or nodes would forward to each other over mTLS.
  - Gated by a new capability string and PostgreSQL migration `0046`.

---

## 16. Migrations

- **SQLite `server/migrations/0062_remote_access.sql`** (additive):

```sql
CREATE TABLE remote_access_devices (
    device_id TEXT PRIMARY KEY REFERENCES devices(device_id) ON DELETE CASCADE,
    user_id TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    advert_json TEXT NOT NULL,            -- canonical JSON (JCS), ≤ 4096 bytes
    advert_signature TEXT NOT NULL,       -- b64url Ed25519
    advert_seq INTEGER NOT NULL CHECK (advert_seq >= 1),
    remote_access_enabled INTEGER NOT NULL CHECK (remote_access_enabled IN (0, 1)),
    last_online_at TEXT,
    updated_at TEXT NOT NULL
);
CREATE INDEX idx_remote_access_devices_user ON remote_access_devices(user_id);
```

- When a device is revoked, its row is deleted in the same transaction (an S1 hook in `auth::revoke_device`). Account deletion cascades.
- There is no PostgreSQL migration in v1, and `pg_sync_runtime.rs` keeps `schema_version = 45`.
- `server/tests/remote_access_migration.rs` (S1), modelled on `relay_migration.rs`, applies every migration to a fresh database and checks the table, its index and both cascades.

**Client files (device-local, never synced, no Drift schema change).** All remote-access state lives under one directory in the app-support directory (`RemoteAccessHost.storagePath()`, overridable per `AppController` for tests):

```
<app support>/remote-access-v1/
  <scope>/                      scope = first 32 hex chars of SHA-256(UTF-8("atermius-ra-v1|" + server_space_id + "|"
                                                                     + account_id + "|" + device_id))
    settings.json     (C2)  {v, device_id, remote_access, session_sync, device_name, advert_seq, revocation_epoch,
                             requesters{device_id → {state, name, platform, key_fingerprint, decided_at}},
                             close_links[{link_id, until}]}
    pin.json          (C1)  {v, device_id, enabled, generation, srp_salt, verifier_ct, verifier_nonce, argon_salt,
                             ops, mem, failures, failure_times[], locked_until, hard_locked}
    guard.json        (C1)  {v, device_id, replay[{d, n, exp}], links[{id, exp}], inflight[{instance, link, exp}],
                             rate[{d, t}]}
    peers.json        (C1)  {v, device_id, peers{device_id → pin record, protocol §10.9}}
    instances/<instance_id>.json  (C2)  inbound link views of one instance; touched every 2 s while it has links,
                             stale after 6 s, deleted on exit
    owner.lock        (C2)  primary election: exclusive try-lock held for the process lifetime
<app support>/app-background-v1.json   (C8)
<app support>/connection-source-ack-v1.json   (C3)  {scope → {host_id → "server"}, seeded}
```

- **Locks.** `ProcessFileLock(<scope dir>)` with namespace `settings` for `settings.json`, and namespace `pin` for `pin.json` and `guard.json` together. Writes are atomic (temp file + rename), mode 0600 on POSIX.
- **Device scoping.** Every JSON file carries `device_id`. A file whose `device_id` differs from the running device (a copy restored from another device) is ignored as if absent, so a restore can never switch Remote Access, Background or Auto Start on, nor bring back a verifier bound to another device id.
- **Verifier encryption.** `pin.json` stores the SRP verifier only as `verifier_ct`, sealed with `K_pin_store`, a random 32-byte key in the platform secure store (`ClientSecureStore` generic device secret, this-device-only accessibility on iOS and macOS), name `remote_pin_store_v1.<scope>`. A copied `pin.json` alone cannot be attacked offline.
- **Backups.**
  - Android: `remote-access-v1/`, `app-background-v1.json` and `connection-source-ack-v1.json` (domain `file`), and the `atermius_background.xml` shared preferences (domain `sharedpref`) are excluded in both `backup_rules.xml` and `data_extraction_rules.xml` (cloud backup and device transfer), next to the existing MCP entries (C8).
  - iOS and macOS: the `remote-access-v1/` directory and `app-background-v1.json` get `NSURLIsExcludedFromBackupKey` through the method channel `atermius/backup_exclusion` (method `exclude`, argument the absolute path), which C8 implements in the iOS and macOS runners. The Dart stores (C1, C2) call it best-effort when they create the directory; a missing handler is ignored because device scoping and verifier encryption already protect the data.
- **Web** is never a target, so it stores only `peers.json` (requester pins), in browser storage under the same scope.
- `app-background-v1.json` is migrated from `mcp-listen-v1.json`, which keeps its fields for older builds.

---

## 17. Capabilities and environment variables

| Capability | Advertised when |
|---|---|
| `remote_access` | `ATERMIUS_REMOTE_ACCESS_ENABLED=true` && `ATERMIUS_PUBLIC_ORIGIN` set && `!pg_sync_only` |
| `remote_access_server_desktop` | `remote_access` && `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP=true` && `ATERMIUS_GUACD_ADDRESS` set |
| `server_desktop` | `relay` available && `ATERMIUS_GUACD_ADDRESS` set (describes the existing `/desktop/v1/connect`; no behaviour change) |

| Env var | Values | Default |
|---|---|---|
| `ATERMIUS_REMOTE_ACCESS_ENABLED` | `true` / `false` | `false` |
| `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP` | `true` / `false` | `false` |
| `ATERMIUS_REMOTE_ACCESS_MAX_LINKS_PER_USER` | 1..64 | 16 |

- A malformed value (anything other than `true`, `false` or empty, or an out-of-range number) closes the feature, logs a startup warning, and leaves the capability unadvertised. It never widens anything (ADR A2).
- These variables are parsed by `RemoteAccessConfig::from_env()` into `AppState.remote_access` (inside `RemoteHub`) in `open_state`, following the `device_trusted_proxies` pattern. `Config` is **not** changed, so the many `Config { .. }` test literals keep compiling. Tests switch the feature on with `state.remote_access.set_config(RemoteAccessConfig { .. })` (§21.1).
- The client gates every UI on these capabilities. Older servers therefore hide Remote Client options and server-only sources.

---

## 18. Backward compatibility

- **Old clients on a new server** see no change. They ignore unknown capabilities and never receive remote frames.
- **New clients on an old server** have no `remote_access`, so:
  - the Remote Client options and the device list are hidden;
  - Settings shows "Not available on this server" for the Remote Access items;
  - Startup items still work.
- **Host manifests** follow §13.1. Existing `cloud` and `device` keep their meaning. `device:X` is written together with `ssh_connection_mode = device`, so old native clients connect locally and never through the server, and an old editor's save keeps `device:X` (I37). Old Web clients use Server Sync, their Local.
- **MCP** behaviour is preserved by the migration (§11). `mcp-listen-v1.json` keeps `resident` and `startAtLogin` for downgrade.
- **The notification socket** is unchanged.
- **Existing per-protocol paths** are unchanged: native SSH and Telnet are direct, Web goes through the relay or Server Sync, desktops go through the gateway.

---

## 19. Observability and audit

**Server audit events.** Recorded through `audit::record_account_event_tx`. They carry metadata only: no target, ticket, token, PIN, payload or advert body.

| Action | Resource | When |
|---|---|---|
| `remote_access.advert_updated` | device | `remote_access`, `session_sync` or `pin_required` changed |
| `remote_access.link_opened` | link | pairing completed (actor = requester device) |
| `remote_access.link_closed` | link | closed (reason in the structured log, not the audit row) |
| `remote_access.link_declined` | link | the target declined, or pairing timed out |
| `remote_access.server_desktop_opened` | link | bridge established |

- **Logs** (`tracing`) carry `link_id`, `connection_id`, device ids, close codes, byte counts and durations. They **never** carry tickets, tokens, advert signatures, host names, addresses, Authorization headers, PINs or payloads. G9 sentinel scans enforce this (§20).
- **Admin metrics.** `/api/v1/admin/metrics` gains `remote_access` with `{control_connections, online_devices, accepting_devices, active_links, pending_links, server_desktop_bridges, link_bytes_total}`.
- **Client.**
  - Each instance of A keeps an in-memory ring of its last 100 inbound events (connected, PIN failed, approval asked, revoked), which the Active Remote Sessions view shows for the current window.
  - The account audit page maps the new `remote_access.*` actions to localized labels and an icon (C7, `app_shell.dart` `_auditActionLabel`).
  - AppNotices on A: "<device> connected remotely" (on the first authenticated link per grant) and lockout notices.
  - Debug logs carry ids and codes only.

---

## 20. Security gates shipped with the feature

Each gate needs a negative test. G-numbers refer to `docs/cloud-collaboration-design/ACCEPTANCE-TESTS.md`.

| Gate | Requirement | Negative tests (owner) |
|---|---|---|
| G1/G2 object authorization | foreign `device_id`, `link_id` or ticket → uniform 404 or 4401 | cross-account link create, delete and desktop ticket; foreign link ticket (S1, S2, T1) |
| Target consent | no offer to a non-accepting or locked device; A refuses when Remote Access is off or locked; the server cannot open a channel without A's handshake | stale advert after reconnect not routed; `locked: true` advert not routed (S1); forged `client_hello` and a server-injected link without a valid signature are rejected by A (C1, C2 with a fake server) |
| Server-terminated invariant | a server-terminated link carries `server_open` and one `egress.tcp` only | fake server sends `spawn.console`, `attach.terminal`, `list.serial_ports`, a second OPEN, a channel-0 `server_grant.request`, or `client_hello` after `server_ok`: each gets REJECT/LINK_CLOSE and the link closes (C2); `server_open` on a device link is refused (C2); real server bridge with a fake target that sees only one plaintext OPEN (S2) |
| Requester authorization | PIN off: only locally allowed requesters; deny list persisted | server-injected self-signed device refused while the PIN is off (`PEER_NOT_ALLOWED` with no UI answer) (C2); revoked device reconnecting with `auth: none` refused (`PEER_DENIED`) (C2, T1); `limited` Web grant cannot `spawn.console` or take control (C2, C4) |
| Requester-side authenticity | no silent downgrade, no PIN oracle | `auth: none` after `pin_seen` without confirmation → `PIN_REQUIRED`; first contact with an unconfirmed key prompts; lower advert `seq` ignored; bad `M2` → `TARGET_UNVERIFIED` with no retry; 6th failed attempt in 15 min → `PIN_ATTEMPTS_EXHAUSTED`; no PIN retained after the handshake (C1, C2) |
| Cross-window revocation | revoke, Revoke all, PIN change and disable reach every window ≤ 1 s | two processes on one scope directory: Change PIN in A1 → A2 rejects the old PIN and drops its grants within 1 s; Revoke in A1 closes A2's link (C2) |
| Lock | lock suspends the target | lock closes links within 1 s and the fake server sees `locked: true` then a closed control socket; unlock re-advertises (C2) |
| G4/G16 revocation ≤ 3 s | Remote Access off, lock, device revoke, sign-out, session revoke and Revoke all close links | S1, S2 timing tests; T1 E2E |
| G5 Origin | wrong Origin on control, link and desktop WebSockets → 403; absent Origin allowed | S1, S2 |
| G8 hash-only tickets, one use | ticket replay rejected; memory holds the hash only, also for repeated `request_id` | S1, S2 (repeat mints a fresh ticket; the old one gets 4401) |
| G9 no secret leakage | sentinel PIN, password and ticket never appear in server logs (trace level), DB files (`-wal`, `-shm`, `-journal`) or audit | T1 (log and DB scan with a non-empty-log marker check); C1 (no PIN in client logs or crash text) |
| G10 SSRF floor | server floor unchanged plus the bridge address; client floor blocks metadata IPs, multicast and port 0 | C3 unit tests; S2 (a desktop session of another user aimed at the bridge address is refused by the floor); T1 |
| G14 caps | per-user, per-device and global control caps; link caps; pairing timeout; frame size; inbound rate; pre-auth admission | S1, S2 (600 unauthenticated sockets from one network do not delay an authenticated hello from another network, or a link pairing) |
| PIN brute force | lockout schedule, hard lock, persistence across restarts and windows; lock-ordered verification | C1 unit tests (concurrent proofs never exceed the schedule; constant-time byte compare); T1 E2E |
| Replay | duplicate, gap or reordered seq; tag failure; replayed `client_hello` | S2 (server check), C1/C2 (client; `HELLO_REPLAYED` for a reused nonce or `link_id`) |
| Loop | self link → 409; attached views not attachable | S1, C4 |
| Serial and desktop input bounds | spawn only on listed serial ports; bounded desktop frames | port not in the list, a regular file, `/dev/pts/N` without the test switch → `SERIAL_UNAVAILABLE` (C4); oversized frame, rect outside the frame, inflation over `w·h·4` → `PROTOCOL_ERROR` (C5) |
| MCP | UI tools cannot spawn or take control | `ui_click` on "New console" and "Control" is refused (C7) |
| Server source | a synced switch to Server never sends credentials silently | unacknowledged Server host prompts once; MCP connect fails; acknowledged host connects (C3, C7) |

Threshold calibration, fuzzing (frame parser, handshake JSON) and external review are deferred to MH.

---

## 21. Shared interfaces for parallel implementation

Every slice that needs a file below adds it **byte-identical** to the block here, in the same path. Identical additions merge cleanly. Any change goes through this document first.

### 21.1 `server/src/remote_contracts.rs` (slices S1, S2)

Both slices insert `mod remote_contracts;` into `server/src/lib.rs` on the line directly after `mod redaction_capabilities;`.

```rust
//! Remote-access contracts shared by `remote_access` (control and state
//! planes) and `remote_link` (data plane). Byte-identical copy of
//! docs/REMOTE-ACCESS-DESIGN.md §21.1; change it only there.
#![allow(dead_code)]

use axum::http::StatusCode;
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, watch};
use uuid::Uuid;

pub(crate) const CONTROL_CONNECT_PATH: &str = "/remote/v1/control";
pub(crate) const LINK_CONNECT_PATH: &str = "/remote/v1/link";
pub(crate) const DESKTOP_CONNECT_PATH: &str = "/remote/v1/desktop";

/// Parsed from ATERMIUS_REMOTE_ACCESS_* in `open_state` (S1) and held by
/// `RemoteHub`. Not part of `Config`, so `Config { .. }` literals in tests
/// stay unchanged. `Default` is the disabled state.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteAccessConfig {
    pub enabled: bool,
    pub server_desktop: bool,
    pub max_links_per_user: usize,
}

impl Default for RemoteAccessConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            server_desktop: false,
            max_links_per_user: 16,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Terminator {
    Device,
    Server,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum RequesterKind {
    Device,
    Server,
}

/// The authenticated caller. Always taken from the access token or the
/// consumed ticket, never from a request body.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Principal {
    pub user_id: String,
    pub device_id: String,
    pub session_id: String,
}

/// A target instance that may receive a `link.offer` now.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct AcceptingTarget {
    pub user_id: String,
    pub device_id: String,
    pub instance_id: String,
    /// Login session of the instance's control socket. The target's link
    /// ticket is bound to it and the link watches it (design §10).
    pub session_id: String,
    pub advert_seq: i64,
    pub features: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub(crate) struct OfferRequester {
    pub device_id: String,
    pub instance_id: Option<String>,
    pub kind: RequesterKind,
}

/// Delivered to the target instance as the `link.offer` control frame.
#[derive(Clone, Debug)]
pub(crate) struct LinkOffer {
    pub link_id: Uuid,
    pub requester: OfferRequester,
    pub terminator: Terminator,
    pub target: AcceptingTarget,
    /// Raw one-use target ticket. It appears only inside this frame.
    pub target_ticket: String,
    /// Unix seconds.
    pub expires_at: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RouteError {
    Disabled,
    NotFound,
    Loop,
    Offline,
    RemoteAccessOff,
    InstanceGone,
    FeatureMissing,
    Limit,
    Busy,
}

impl RouteError {
    pub(crate) fn code(self) -> &'static str {
        match self {
            RouteError::Disabled => "REMOTE_ACCESS_DISABLED",
            RouteError::NotFound => "REMOTE_DEVICE_NOT_FOUND",
            RouteError::Loop => "REMOTE_LOOP",
            RouteError::Offline => "REMOTE_TARGET_OFFLINE",
            RouteError::RemoteAccessOff => "REMOTE_ACCESS_OFF",
            RouteError::InstanceGone => "REMOTE_INSTANCE_GONE",
            RouteError::FeatureMissing => "REMOTE_FEATURE_UNAVAILABLE",
            RouteError::Limit => "REMOTE_LIMIT_REACHED",
            RouteError::Busy => "REMOTE_BUSY",
        }
    }

    pub(crate) fn status(self) -> StatusCode {
        match self {
            RouteError::Disabled | RouteError::Busy => StatusCode::SERVICE_UNAVAILABLE,
            RouteError::NotFound => StatusCode::NOT_FOUND,
            RouteError::Limit => StatusCode::TOO_MANY_REQUESTS,
            RouteError::Loop
            | RouteError::Offline
            | RouteError::RemoteAccessOff
            | RouteError::InstanceGone
            | RouteError::FeatureMissing => StatusCode::CONFLICT,
        }
    }
}

/// Broadcast by `RemoteHub` (capacity 256). Link pumps close affected links
/// within one second of receiving an event. A control socket going away is
/// deliberately NOT an event: live links outlive control reconnects.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum RevocationEvent {
    TargetDisabled { user_id: String, device_id: String },
    DeviceRevoked { user_id: String, device_id: String },
    SessionInvalid { session_id: String },
    AccountClosed { user_id: String },
    Shutdown,
}

/// Registration with the 2 s session sweeper. `revoked` becomes `true` once
/// the bound login session is invalid. Dropping the watch unregisters it.
pub(crate) struct SessionWatch {
    pub revoked: watch::Receiver<bool>,
    pub guard: Box<dyn std::any::Any + Send + Sync>,
}

/// Implemented by `remote_access::RemoteHub` (S1), used by `remote_link` (S2).
/// All methods are synchronous and non-blocking (in-memory registry).
pub(crate) trait TargetRouter: Send + Sync + 'static {
    /// The feature is enabled and advertised (`remote_access`).
    fn enabled(&self) -> bool;
    /// Current configuration; S2 reads its limits and the server-desktop
    /// switch from here, so tests that call `set_config` affect both.
    fn config(&self) -> RemoteAccessConfig;
    /// Same-user, non-loop, online, accepting and feature checks.
    /// `target_instance_id = None` selects the primary instance.
    fn resolve_target(
        &self,
        requester: &Principal,
        target_device_id: &str,
        target_instance_id: Option<&str>,
        terminator: Terminator,
    ) -> Result<AcceptingTarget, RouteError>;
    /// Queues `link.offer` on the target instance's control socket with
    /// `try_send`. A full or closed queue returns `Offline`.
    fn deliver_offer(&self, offer: LinkOffer) -> Result<(), RouteError>;
    fn revocations(&self) -> broadcast::Receiver<RevocationEvent>;
    fn watch_session(&self, session_id: &str) -> SessionWatch;
    /// Informs the hub, for metrics and `link.closed` fan-out to both sides.
    fn link_closed(&self, link_id: Uuid, user_id: &str, reason: &str);
}
```

**Additional S1 → S2 names**, documented rather than shared:

- `state.remote_access: Arc<remote_access::RemoteHub>` (`AppState`), where `RemoteHub: TargetRouter`, built in `open_state` with `RemoteHub::new(RemoteAccessConfig::from_env())` (malformed values: disabled plus a startup warning).
- `RemoteHub::set_config(&self, RemoteAccessConfig)` for tests (interior mutability), and `pub use remote_contracts::RemoteAccessConfig;` in `lib.rs` (S1 only) so `server/tests/*.rs` can build one.
- `config.public_origin` stays where it is; the capability needs it as before.

**S2 → lib.rs names:**

- `state.remote_links: Arc<remote_link::LinkRegistry>`, built by `LinkRegistry::new(state.remote_access.clone() as Arc<dyn TargetRouter>, &config)`; it reads limits through `TargetRouter::config()`.
- Handlers: `remote_link::api::create_link`, `delete_link`, `list_links`, `create_desktop_ticket`, `remote_link::connect` and `remote_link::connect_desktop`.
- `LinkRegistry::stats() -> LinkStats`, used by admin metrics.
- `remote_link::bridge_floor::init(config: &Config, enabled: bool)` called once in `open_state` (computes the guacd-facing bridge address) and `remote_link::bridge_floor::is_bridge_ip(IpAddr) -> bool`, which `relay::relay_target_allowed` consults (§7.9b).

### 21.2 `apps/client/lib/remote_access/contracts.dart` (every client slice that uses any of it)

```dart
// Remote-access contracts shared by every client slice. Byte-identical copy
// of docs/REMOTE-ACCESS-DESIGN.md §21.2; change it only there.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

abstract final class RemoteAccessProtocol {
  static const capability = 'remote_access';
  static const serverDesktopCapability = 'remote_access_server_desktop';
  static const serverDesktopGatewayCapability = 'server_desktop';
  static const controlPath = 'remote/v1/control';
  static const linkPath = 'remote/v1/link';
  static const desktopPath = 'remote/v1/desktop';
  static const frameVersion = 1;
  static const headerBytes = 14;
  static const maxFramePayload = 32768;
  static const maxOpenChannelsPerLink = 16;
  /// Directory under the app-support directory (§16).
  static const storageDirectory = 'remote-access-v1';
  /// Method channel implemented by C8 on iOS and macOS (§16).
  static const backupExclusionChannel = 'atermius/backup_exclusion';
}

abstract final class RemoteChannelKind {
  static const egressTcp = 'egress.tcp';
  static const attachTerminal = 'attach.terminal';
  static const attachDesktop = 'attach.desktop';
  /// Reserved; v1 targets reject it with UNSUPPORTED_KIND (I33).
  static const attachFilesReserved = 'attach.files';
  static const spawnConsole = 'spawn.console';
  /// A saved SSH/Telnet Host opened on the target (§7.7a, protocol §14.8).
  static const spawnSession = 'spawn.session';
  static const listSerialPorts = 'list.serial_ports';
  static const sessionEnd = 'session.end';
}

abstract final class RemoteFeature {
  static const egress = 'egress';
  static const console = 'console';
  static const serial = 'serial';
  static const attachTerminal = 'attach_terminal';
  static const attachDesktop = 'attach_desktop';
  static const serverDesktop = 'server_desktop';
  static const spawnSession = 'spawn_session';
}

/// Stable codes shared by HTTP errors, handshake rejects, channel REJECT,
/// LINK_CLOSE and client-local UI errors. UI text is mapped in C2's
/// remote_access_l10n.dart.
abstract final class RemoteErrorCode {
  static const disabled = 'REMOTE_ACCESS_DISABLED';
  static const deviceNotFound = 'REMOTE_DEVICE_NOT_FOUND';
  static const linkPendingGone = 'REMOTE_LINK_PENDING_GONE';
  static const loop = 'REMOTE_LOOP';
  static const targetOffline = 'REMOTE_TARGET_OFFLINE';
  static const remoteAccessOff = 'REMOTE_ACCESS_OFF';
  static const deviceLocked = 'DEVICE_LOCKED';
  static const instanceGone = 'REMOTE_INSTANCE_GONE';
  static const featureUnavailable = 'REMOTE_FEATURE_UNAVAILABLE';
  static const limitReached = 'REMOTE_LIMIT_REACHED';
  static const rateLimited = 'REMOTE_RATE_LIMITED';
  static const busy = 'REMOTE_BUSY';
  /// Link pairing timed out (HTTP/close reason).
  static const targetTimeout = 'REMOTE_TARGET_TIMEOUT';
  static const accountMismatch = 'ACCOUNT_MISMATCH';
  static const peerUnknown = 'PEER_UNKNOWN';
  static const peerKeyChanged = 'PEER_KEY_CHANGED';
  static const peerDenied = 'PEER_DENIED';
  static const peerNotAllowed = 'PEER_NOT_ALLOWED';
  static const helloReplayed = 'HELLO_REPLAYED';
  static const badSignature = 'BAD_SIGNATURE';
  static const unsupportedSuite = 'UNSUPPORTED_SUITE';
  static const grantUnknown = 'GRANT_UNKNOWN';
  static const grantRevoked = 'GRANT_REVOKED';
  static const pinRequired = 'PIN_REQUIRED';
  static const pinInvalid = 'PIN_INVALID';
  static const pinLocked = 'PIN_LOCKED';
  static const pinHardLocked = 'PIN_HARD_LOCKED';
  static const pinChanged = 'PIN_CHANGED';
  static const pinCancelled = 'PIN_CANCELLED';
  static const pinAttemptsExhausted = 'PIN_ATTEMPTS_EXHAUSTED';
  static const targetUnverified = 'TARGET_UNVERIFIED';
  static const unverifiedDeclined = 'UNVERIFIED_DECLINED';
  static const handshakeRateLimited = 'HANDSHAKE_RATE_LIMITED';
  static const handshakeTimeout = 'HANDSHAKE_TIMEOUT';
  static const unsupportedKind = 'UNSUPPORTED_KIND';
  static const featureOff = 'FEATURE_OFF';
  static const sessionNotFound = 'SESSION_NOT_FOUND';
  static const sessionNotAttachable = 'SESSION_NOT_ATTACHABLE';
  static const targetForbidden = 'TARGET_FORBIDDEN';
  static const targetUnreachable = 'TARGET_UNREACHABLE';
  /// Egress connect timeout (channel REJECT), not the pairing timeout.
  static const egressTimeout = 'TARGET_TIMEOUT';
  static const dnsFailed = 'DNS_FAILED';
  static const serialBusy = 'SERIAL_BUSY';
  /// spawn.session: the Host is not in the Vault the target has open.
  static const hostNotFound = 'HOST_NOT_FOUND';
  /// spawn.session: the target cannot open the Host now (locked, …).
  static const hostUnavailable = 'HOST_UNAVAILABLE';
  static const serialUnavailable = 'SERIAL_UNAVAILABLE';
  static const consoleUnsupported = 'CONSOLE_UNSUPPORTED';
  static const channelLimit = 'CHANNEL_LIMIT';
  static const limit = 'LIMIT';
  static const controlBusy = 'CONTROL_BUSY';
  static const serverGrantInvalid = 'SERVER_GRANT_INVALID';
  static const slowConsumer = 'SLOW_CONSUMER';
  static const protocolError = 'PROTOCOL_ERROR';
  static const linkClosed = 'LINK_CLOSED';
  static const internal = 'INTERNAL';
  // Client-local (never on the wire).
  static const passwordInvalid = 'PASSWORD_INVALID';
  static const platformUnsupported = 'PLATFORM_UNSUPPORTED';
  static const noAccount = 'NO_ACCOUNT';
  static const serverSourceUnconfirmed = 'SERVER_SOURCE_UNCONFIRMED';
}

class RemoteAccessException implements Exception {
  const RemoteAccessException(
    this.code, {
    this.retryAfter,
    this.attemptsLeft,
    this.deviceId,
  });

  final String code;
  final Duration? retryAfter;
  final int? attemptsLeft;
  final String? deviceId;

  @override
  String toString() => 'RemoteAccessException($code)';
}

enum RemoteSessionProtocol { ssh, telnet, rdp, vnc, console, serial }

enum RemoteSessionKind { host, quick, console }

enum RemoteSessionState { connecting, connected, reconnecting, disconnected }

enum RemoteSessionVia { local, server, device }

@immutable
class RemoteSessionInfo {
  const RemoteSessionInfo({
    required this.sessionId,
    required this.protocol,
    required this.kind,
    required this.state,
    required this.attachable,
    required this.via,
    required this.startedAt,
    this.instanceId,
    this.vaultId,
    this.hostId,
    this.viewers = 0,
    this.remoteController = false,
    this.spawnedBy,
    this.labelCt,
    this.label,
  });

  final String sessionId;
  final RemoteSessionProtocol protocol;
  final RemoteSessionKind kind;
  final RemoteSessionState state;
  final bool attachable;
  final RemoteSessionVia via;
  final DateTime startedAt;
  /// Filled in from the server view; null in a target's own report.
  final String? instanceId;
  final String? vaultId;
  final String? hostId;
  final int viewers;
  final bool remoteController;
  final String? spawnedBy;
  /// Sealed node label (protocol §8), as sent on the wire.
  final String? labelCt;
  /// Opened locally from [labelCt] by the directory; never serialized.
  final String? label;

  RemoteSessionInfo withLabel(String? value) => RemoteSessionInfo(
    sessionId: sessionId,
    protocol: protocol,
    kind: kind,
    state: state,
    attachable: attachable,
    via: via,
    startedAt: startedAt,
    instanceId: instanceId,
    vaultId: vaultId,
    hostId: hostId,
    viewers: viewers,
    remoteController: remoteController,
    spawnedBy: spawnedBy,
    labelCt: labelCt,
    label: value,
  );

  Map<String, Object?> toJson() => {
    'session_id': sessionId,
    'protocol': protocol.name,
    'kind': kind.name,
    'state': state.name,
    'attachable': attachable,
    'via': via.name,
    'started_at': startedAt.toUtc().toIso8601String(),
    'vault_id': vaultId,
    'host_id': hostId,
    'viewers': viewers,
    'remote_controller': remoteController,
    'spawned_by': spawnedBy,
    'label_ct': labelCt,
  };

  static RemoteSessionInfo fromJson(Map<String, Object?> json) {
    T pick<T extends Enum>(List<T> values, Object? name) =>
        values.firstWhere(
          (value) => value.name == name,
          orElse: () => throw const FormatException('remote session enum'),
        );
    return RemoteSessionInfo(
      sessionId: json['session_id']! as String,
      protocol: pick(RemoteSessionProtocol.values, json['protocol']),
      kind: pick(RemoteSessionKind.values, json['kind']),
      state: pick(RemoteSessionState.values, json['state']),
      attachable: json['attachable']! as bool,
      via: pick(RemoteSessionVia.values, json['via']),
      startedAt: DateTime.parse(json['started_at']! as String),
      instanceId: json['instance_id'] as String?,
      vaultId: json['vault_id'] as String?,
      hostId: json['host_id'] as String?,
      viewers: (json['viewers'] as int?) ?? 0,
      remoteController: (json['remote_controller'] as bool?) ?? false,
      spawnedBy: json['spawned_by'] as String?,
      labelCt: json['label_ct'] as String?,
    );
  }
}

enum RemoteDeviceAvailability {
  available,
  offline,
  remoteAccessOff,
  locked,
  pinLocked,
  unknownDevice,
}

@immutable
class RemoteDeviceView {
  const RemoteDeviceView({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.online,
    required this.remoteAccessEnabled,
    required this.locked,
    required this.sessionSync,
    required this.pinRequired,
    required this.pinLocked,
    required this.features,
    required this.sessions,
    required this.isSelf,
    required this.keyFingerprint,
    this.lastOnlineAt,
    this.primaryInstanceId,
    this.advertVerified = false,
    this.keyConfirmed = false,
  });

  final String deviceId;
  final String name;
  final String platform;
  final bool online;
  final bool remoteAccessEnabled;
  final bool locked;
  final bool sessionSync;
  final bool pinRequired;
  final bool pinLocked;
  final Set<String> features;
  final List<RemoteSessionInfo> sessions;
  final bool isSelf;
  /// Short fingerprint of the pinned key (protocol §10.9).
  final String keyFingerprint;
  final DateTime? lastOnlineAt;
  final String? primaryInstanceId;
  /// True once the advert signature was verified with the pinned key and
  /// its seq is not lower than the highest seq seen for this device.
  final bool advertVerified;
  /// The pinned key came from enrollment, a PIN handshake or a user
  /// confirmation (protocol §10.9 `confirmed`).
  final bool keyConfirmed;

  /// A device that locked its workspace closes its control socket right
  /// after the `locked: true` advert, so its stored advert decides: it
  /// shows as Locked, not Offline (§7.3b).
  RemoteDeviceAvailability get availability {
    if (!remoteAccessEnabled) return RemoteDeviceAvailability.remoteAccessOff;
    if (locked) return RemoteDeviceAvailability.locked;
    if (!online) return RemoteDeviceAvailability.offline;
    if (pinLocked) return RemoteDeviceAvailability.pinLocked;
    return RemoteDeviceAvailability.available;
  }
}

@immutable
class RemoteTargetRef {
  const RemoteTargetRef(this.deviceId, {this.instanceId});
  final String deviceId;
  /// Null selects the target's primary instance (egress, spawn).
  final String? instanceId;
}

abstract interface class RemoteDirectorySubscription {
  void cancel();
}

/// Account devices that ever advertised remote access (C2). Notifies on
/// change.
abstract interface class RemoteDirectory implements Listenable {
  bool get serverSupported;
  List<RemoteDeviceView> get devices;
  RemoteDeviceView? device(String deviceId);
  DateTime? get fetchedAt;
  Future<void> refresh();
  /// Keeps a control socket subscribed to `device.changed` until cancelled.
  RemoteDirectorySubscription subscribe();
}

/// One multiplexed, flow-controlled stream inside an authenticated link.
/// The same interface is used on the requester and the target side.
abstract interface class RemoteChannel {
  int get id;
  String get kind;
  /// Decrypted ACCEPT payload (requester side) or OPEN payload (target side).
  Map<String, Object?> get info;
  /// Incoming DATA payloads. Credit is returned only after a listener has
  /// received a chunk. A paused subscription stops returning credit, which
  /// gives backpressure.
  Stream<Uint8List> get data;
  /// Completes when the payload is within credit and handed to the link
  /// writer. Splits payloads larger than [RemoteAccessProtocol.maxFramePayload].
  Future<void> send(Uint8List bytes);
  /// Channel-scoped CTRL messages (JSON objects with a `t` field).
  Stream<Map<String, Object?>> get control;
  Future<void> sendControl(Map<String, Object?> message);
  /// Completes with the close reason code when the channel is closed.
  Future<String> get done;
  bool get isClosed;
  Future<void> close([String reason = 'closed']);
}

/// What a requester-side prompt asks the user (protocol §10.2, §10.3).
enum RemotePromptKind {
  /// Enter the target's PIN. Return the PIN, or null to cancel.
  pin,
  /// First contact with a key learnt from the directory. Return any
  /// non-null value to continue, null to decline.
  unverifiedDevice,
  /// The target answered without a PIN after a PIN handshake succeeded
  /// before. Return any non-null value to continue, null to decline.
  pinTurnedOff,
  /// Informational: waiting for the target's user to allow this device.
  /// The returned future is ignored; the prompt is dismissed when the
  /// handshake moves on.
  awaitingApproval,
}

@immutable
class RemotePinRequest {
  const RemotePinRequest({
    required this.kind,
    required this.deviceId,
    required this.deviceName,
    required this.keyFingerprint,
    this.lastError,
    this.attemptsLeft,
    this.retryAfter,
  });

  final RemotePromptKind kind;
  final String deviceId;
  final String deviceName;
  final String keyFingerprint;
  /// Null on the first prompt, otherwise a [RemoteErrorCode] (PIN_INVALID…).
  final String? lastError;
  final int? attemptsLeft;
  final Duration? retryAfter;
}

/// Answers a [RemotePinRequest] (see [RemotePromptKind] for the meaning of
/// the result). Must be pane-scoped: the opener passes the prompt of the
/// tab that is connecting. Never answerable through MCP.
typedef RemotePinPrompt = Future<String?> Function(RemotePinRequest request);

/// Target side: A's local user is asked to allow a requester (§7.13).
@immutable
class RemoteAllowRequest {
  const RemoteAllowRequest({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.keyFingerprint,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final String keyFingerprint;
  bool get web => platform == 'web';
}

/// True allows, false denies, null (dismissed, no UI, 60 s timeout) refuses
/// without persisting anything.
typedef RemoteAllowPrompt = Future<bool?> Function(RemoteAllowRequest request);

/// Requester-side API (C2) used by egress/attach adapters and UI.
abstract interface class RemoteAccessRequester {
  RemoteDirectory get directory;

  /// Reuses or creates an authenticated link (prompting when needed) and
  /// opens one channel. Throws [RemoteAccessException].
  Future<RemoteChannel> openChannel(
    RemoteTargetRef target,
    Map<String, Object?> open, {
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
  });

  /// Asks the target for a one-use server grant token (§7.9b). Web only.
  Future<String> requestServerGrant(
    RemoteTargetRef target, {
    required String protocol,
    required String host,
    required int port,
    RemotePinPrompt? pinPrompt,
  });
}

enum RemoteRequesterTier { strong, limited }

/// Host and port bound into a consumed server grant token.
@immutable
class RemoteServerGrantUse {
  const RemoteServerGrantUse({
    required this.protocol,
    required this.host,
    required this.port,
  });

  final String protocol;
  final String host;
  final int port;
}

/// Target side: an OPEN that passed link authentication and the C2
/// dispatcher invariants.
@immutable
class RemoteInboundOpen {
  const RemoteInboundOpen({
    required this.linkId,
    required this.grantId,
    required this.requesterDeviceId,
    required this.requesterPlatform,
    required this.tier,
    required this.serverTerminated,
    required this.params,
    this.serverGrant,
  });

  final String linkId;
  /// The grant of the link. For a server-terminated link, the grant the
  /// consumed server grant token was issued under. Never null.
  final String grantId;
  final String requesterDeviceId;
  final String requesterPlatform;
  final RemoteRequesterTier tier;
  /// Only `egress.tcp` may ever see true; every other handler must throw
  /// RemoteAccessException(RemoteErrorCode.unsupportedKind).
  final bool serverTerminated;
  /// Decrypted (or, server-terminated, plaintext) OPEN payload incl. `kind`.
  final Map<String, Object?> params;
  /// Set exactly when [serverTerminated]; the egress target comes from here.
  final RemoteServerGrantUse? serverGrant;
}

@immutable
class RemoteChannelAcceptance {
  const RemoteChannelAcceptance({
    required this.info,
    required this.window,
    required this.run,
  });

  /// ACCEPT payload, excluding `window`, which is set from [window].
  final Map<String, Object?> info;
  final int window;
  /// Drives the accepted channel until it ends. Must not end a pre-existing
  /// local session when the channel closes.
  final Future<void> Function(RemoteChannel channel) run;
}

/// Target-side handler registered per channel kind (C3, C4 and C5 register).
abstract interface class RemoteChannelHandler {
  String get kind;
  /// Accepts, or throws [RemoteAccessException] (code goes into REJECT).
  /// Must re-check [RemoteInboundOpen.serverTerminated] and the tier.
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open);
}

/// Target side: sessions this instance reports (C4 implements).
abstract interface class RemoteSessionSource implements Listenable {
  List<RemoteSessionInfo> get sessions;
}

@immutable
class RemoteInboundChannelView {
  const RemoteInboundChannelView({
    required this.channelId,
    required this.kind,
    required this.openedAt,
    this.protocol,
    this.sessionId,
    this.hostLabel,
    this.controlling = false,
  });

  final int channelId;
  final String kind;
  final DateTime openedAt;
  final String? protocol;
  final String? sessionId;
  /// Resolved locally on A; never sent to the server.
  final String? hostLabel;
  final bool controlling;

  Map<String, Object?> toJson() => {
    'channel_id': channelId,
    'kind': kind,
    'opened_at': openedAt.toUtc().toIso8601String(),
    'protocol': protocol,
    'session_id': sessionId,
    'host_label': hostLabel,
    'controlling': controlling,
  };
}

/// One inbound link, as written by its owning instance to
/// `instances/<instance_id>.json` and aggregated by Settings.
@immutable
class RemoteInboundLinkView {
  const RemoteInboundLinkView({
    required this.linkId,
    required this.instanceId,
    required this.requesterDeviceId,
    required this.requesterName,
    required this.requesterPlatform,
    required this.keyFingerprint,
    required this.authenticatedAt,
    required this.pinVerified,
    required this.tier,
    required this.serverTerminated,
    required this.channels,
    required this.grantId,
  });

  final String linkId;
  final String instanceId;
  final String requesterDeviceId;
  final String requesterName;
  final String requesterPlatform;
  final String keyFingerprint;
  final DateTime authenticatedAt;
  final bool pinVerified;
  final RemoteRequesterTier tier;
  final bool serverTerminated;
  final List<RemoteInboundChannelView> channels;
  final String grantId;

  bool get web => requesterPlatform == 'web';
}

enum RemoteRequesterState { known, allowed, denied }

/// One entry of A's requester list (`settings.json.requesters`, §7.13).
@immutable
class RemoteRequesterView {
  const RemoteRequesterView({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.keyFingerprint,
    required this.state,
    this.decidedAt,
  });

  final String deviceId;
  final String name;
  final String platform;
  final String keyFingerprint;
  final RemoteRequesterState state;
  final DateTime? decidedAt;
}

enum RemotePinState { off, on, locked, hardLocked }

@immutable
class RemotePinStatus {
  const RemotePinStatus({
    required this.state,
    this.lockedUntil,
    this.consecutiveFailures = 0,
    this.generation = 0,
  });

  final RemotePinState state;
  final DateTime? lockedUntil;
  final int consecutiveFailures;
  /// Incremented by every set, change, disable and reset (§7.10).
  final int generation;

  bool get enabled => state != RemotePinState.off;
}

/// Target-side PIN record and lockout (C1), shared by every instance of the
/// device through pin.json under the `pin` lock. Never caches the verifier.
/// Never reachable from the network except through the SRP handshake in C1.
abstract interface class RemotePinAuthority {
  Future<RemotePinStatus> status();
  /// Fires when pin.json changes (any instance), within 1 s.
  Stream<RemotePinStatus> get changes;
  /// Throws FormatException when the PIN violates the policy (I10).
  Future<void> setPin(String pin);
  /// Local verification for Change/Disable. Counts toward the lockout.
  Future<bool> verify(String pin);
  Future<void> disable();
  /// Wipes the verifier and the counters. Callers must have completed
  /// local trusted authentication first (I11).
  Future<void> reset();
}

/// Transport for HELLO bodies (C2 provides it, C1 consumes it).
abstract interface class RemoteHandshakeTransport {
  /// The next HELLO body from the peer. Throws [RemoteAccessException]
  /// when the link closes.
  Future<Uint8List> receiveHello();
  void sendHello(Uint8List body);
}

@immutable
class RemoteLinkContext {
  const RemoteLinkContext({
    required this.linkId,
    required this.accountId,
    required this.selfDeviceId,
    required this.selfPlatform,
    required this.peerDeviceId,
    this.peerInstanceId,
  });

  /// Canonical lowercase UUID.
  final String linkId;
  final String accountId;
  final String selfDeviceId;
  final String selfPlatform;
  final String peerDeviceId;
  /// Requester side: the target instance from `linked.peer.instance_id`.
  /// Resumption secrets are kept per target instance (grants are per
  /// instance, I12); null keys them by device only.
  final String? peerInstanceId;
}

/// Seals and opens post-handshake frames of one link (C1).
abstract interface class RemoteFrameCipher {
  /// [header] is the 14-byte frame header. Returns the frame body.
  Uint8List seal(Uint8List header, Uint8List plaintext);
  /// Verifies the tag and returns the plaintext. Throws
  /// [RemoteAccessException] with [RemoteErrorCode.protocolError].
  Uint8List open(Uint8List header, Uint8List body);
}

enum RemoteLinkAuth { none, approval, pin, resume }

@immutable
class RemoteSecuredLink {
  const RemoteSecuredLink({
    required this.cipher,
    required this.auth,
    required this.tier,
    required this.peerPlatform,
    required this.grantId,
    this.grantExpiresAt,
    this.acceptGrant,
  });

  final RemoteFrameCipher cipher;
  final RemoteLinkAuth auth;
  final RemoteRequesterTier tier;
  /// Target side: the requester's effective platform ('web' if any source
  /// says so, protocol §10.1). Requester side: the target's platform.
  final String peerPlatform;
  /// Target side: always set (also for Web requesters, whose grant is not
  /// sent). Requester side: the resumed grant for `auth: resume`, otherwise
  /// null (a full handshake's grant arrives later as CTRL, see
  /// [acceptGrant]).
  final String? grantId;
  final DateTime? grantExpiresAt;
  /// Requester side, full handshake with a resumable grant offered
  /// (`policy.grant_ttl > 0`): C2 passes the target's channel-0 CTRL
  /// `{t: grant, ...}` (protocol §12) here once; C1 binds it to the
  /// resumption secret derived by this handshake. Null otherwise.
  final void Function(Map<String, Object?> grant)? acceptGrant;

  bool get pinVerified => auth == RemoteLinkAuth.pin;
}

@immutable
class RemoteGrantView {
  const RemoteGrantView({
    required this.grantId,
    required this.requesterDeviceId,
    required this.issuedAt,
    required this.expiresAt,
    required this.lastUsedAt,
    required this.pinVerified,
    required this.tier,
    required this.resumable,
  });

  final String grantId;
  final String requesterDeviceId;
  final DateTime issuedAt;
  final DateTime expiresAt;
  final DateTime lastUsedAt;
  final bool pinVerified;
  final RemoteRequesterTier tier;
  /// False for Web requesters.
  final bool resumable;
}

/// Target-side grants of one instance, in memory (C1).
abstract interface class RemoteGrantBook implements Listenable {
  List<RemoteGrantView> get active;
  bool isValid(String grantId, String requesterDeviceId);
  RemoteGrantView? grant(String grantId);
  void touch(String grantId);
  /// The idle lifetime (30 min; Web 60 s) runs only while a grant has no
  /// open link. `RemoteLinkSecurity.target` counts the link it returns;
  /// C2 calls [linkClosed] when that link closes, and [linkOpened] /
  /// [linkClosed] around a server-terminated link bound to the grant.
  void linkOpened(String grantId);
  void linkClosed(String grantId);
  void revoke(String grantId);
  void revokeDevice(String requesterDeviceId);
  void revokeAll();
  /// Grant ids as they are revoked or expire.
  Stream<String> get revoked;
}

/// Target side: the requester policy the handshake consults (C2 implements
/// it over settings.json; C1 calls it). See §7.13.
enum RemoteRequesterDecision { denied, allowed, unknown }

abstract interface class RemoteRequesterGate {
  /// Current persisted decision for [deviceId].
  Future<RemoteRequesterDecision> decision(String deviceId);
  /// Asks A's user (≤ 60 s). True persists `allowed`, false persists
  /// `denied`, null persists nothing.
  Future<bool?> approve(RemoteAllowRequest request);
  /// Records the requester as `known` (name, platform, fingerprint).
  Future<void> remember(RemoteAllowRequest request);
}

/// Requester side: what C knows about the target before the handshake.
@immutable
class RemotePeerExpectation {
  const RemotePeerExpectation({
    required this.peerName,
    required this.advertPinRequired,
  });

  final String peerName;
  /// From the highest-seq advert verified against the pinned key.
  final bool advertPinRequired;
}

/// Link handshake engine (C1). C2 runs it once per link before any
/// non-HELLO frame. Signing keys, peer key pins, the PIN authority, the
/// replay guard and the grant book are bound at construction.
abstract interface class RemoteLinkSecurity {
  /// Throws RemoteAccessException with PIN_REQUIRED when the downgrade
  /// rules fail; C2's LinkPool then refreshes the directory once and
  /// retries once on a new link (§7.5).
  Future<RemoteSecuredLink> requester({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemotePeerExpectation expectation,
    RemotePinPrompt? pinPrompt,
  });

  Future<RemoteSecuredLink> target({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemoteRequesterGate gate,
  });

  RemoteGrantBook get grants;

  /// Requester side: forget cached resumption secrets for [peerDeviceId]
  /// (all of them when null).
  void forgetResumption([String? peerDeviceId]);
}

enum RemoteAccessConnectionState {
  off,
  unavailable,
  locked,
  connecting,
  online,
  offline,
}

/// Settings surface (C2 implements, C6 renders). Every mutation is written
/// to the shared files and reaches every instance of the device (I15).
abstract interface class RemoteAccessSettingsApi implements Listenable {
  /// Account workspace, `remote_access` capability, platform can be target.
  bool get available;
  /// Null when available, otherwise a [RemoteErrorCode] such as
  /// PLATFORM_UNSUPPORTED, NO_ACCOUNT or REMOTE_ACCESS_DISABLED.
  String? get unavailableReason;
  bool get foregroundOnly;
  bool get remoteAccessEnabled;
  bool get sessionSyncEnabled;
  RemoteAccessConnectionState get connectionState;
  RemotePinStatus get pinStatus;
  String get deviceName;
  /// Short fingerprint of this device's signing key.
  String get keyFingerprint;
  /// Aggregated from every instance of this device.
  List<RemoteInboundLinkView> get inboundLinks;
  List<RemoteRequesterView> get requesters;
  Future<void> setRemoteAccessEnabled(bool enabled);
  Future<void> setSessionSyncEnabled(bool enabled);
  Future<void> setDeviceName(String name);
  Future<void> enablePin(String newPin);
  Future<void> changePin(String currentPin, String newPin);
  /// Exactly one of [currentPin] or [accountPassword] must be given.
  Future<void> disablePin({String? currentPin, String? accountPassword});
  /// Throws RemoteAccessException(RemoteErrorCode.passwordInvalid).
  Future<void> resetPin({required String accountPassword, String? newPin});
  /// Closes one link wherever it lives (I9); its grant survives.
  Future<void> disconnectLink(String linkId);
  /// Denies the device (persisted) and closes its links everywhere.
  Future<void> revokeDevice(String deviceId);
  /// Allow (also "Allow again"): persists `allowed`.
  Future<void> allowDevice(String deviceId);
  /// Revokes every grant and denies every known requester.
  Future<void> revokeAll();
}

/// Device-level startup settings (C8 implements, C6 renders).
abstract interface class AppBackgroundSettingsApi implements Listenable {
  bool get backgroundSupported;
  bool get autoStartSupported;
  bool get background;
  bool get autoStart;
  /// Null, or 'ios_foreground_only' / 'web_unsupported' /
  /// 'android_notification_required'.
  String? get platformNote;
  Future<bool> setBackground(bool enabled);
  /// Refused (returns false) while [background] is false.
  Future<bool> setAutoStart(bool enabled);
}

/// Keeps the app process alive in the background for a named reason
/// (C8 implements; C2 acquires 'remote_access' while Remote Access is on
/// and the workspace is unlocked).
abstract interface class BackgroundKeepAlive {
  void acquire(String reason);
  void release(String reason);
  /// True once the background notification's Stop (Android) ended every
  /// reason for the current run (§11): C2 then keeps remote access offline
  /// until the next launch, without changing the stored settings.
  bool get stoppedThisRun;
  /// Notifies when [stoppedThisRun] may have changed.
  Listenable get runStopped;
}

/// Set once by main.dart (C8) to AppBackgroundController.instance, so C2
/// never imports C8. Null in tests and on Web.
abstract final class BackgroundKeepAliveRegistry {
  static BackgroundKeepAlive? instance;
}
```

### 21.3 `apps/client/lib/domain/connection_source.dart` (slices C3, C7)

```dart
// Host connection source (Local / Server / Remote Client). Byte-identical
// copy of docs/REMOTE-ACCESS-DESIGN.md §21.3; change it only there.
import 'package:flutter/foundation.dart';

import 'models.dart';

enum HostConnectionSourceKind { local, server, device }

@immutable
final class HostConnectionSource {
  const HostConnectionSource._(this.kind, this.deviceId);

  static const local = HostConnectionSource._(
    HostConnectionSourceKind.local,
    null,
  );
  static const server = HostConnectionSource._(
    HostConnectionSourceKind.server,
    null,
  );

  factory HostConnectionSource.device(String deviceId) {
    final id = deviceId.trim().toLowerCase();
    if (!_uuid.hasMatch(id)) {
      throw const FormatException('invalid connection source device');
    }
    return HostConnectionSource._(HostConnectionSourceKind.device, id);
  }

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  static const manifestKey = 'connection_source';
  static const legacySshKey = 'ssh_connection_mode';

  final HostConnectionSourceKind kind;
  final String? deviceId;

  String get storageValue => switch (kind) {
    HostConnectionSourceKind.local => 'local',
    HostConnectionSourceKind.server => 'server',
    HostConnectionSourceKind.device => 'device:$deviceId',
  };

  /// The legacy `ssh_connection_mode` value this source projects to.
  /// `device:X` projects to 'device' so older clients connect locally and
  /// an older editor's save keeps `device:X` (§13.1, I37).
  String get legacyValue => switch (kind) {
    HostConnectionSourceKind.local => 'device',
    HostConnectionSourceKind.server => 'cloud',
    HostConnectionSourceKind.device => 'device',
  };

  static HostConnectionSource? parse(Object? value) {
    if (value is! String) return null;
    if (value == 'local') return local;
    if (value == 'server') return server;
    if (value.startsWith('device:')) {
      try {
        return HostConnectionSource.device(value.substring(7));
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static HostConnectionSource? _fromLegacy(Object? value) => switch (value) {
    'cloud' => server,
    'device' => local,
    _ => null,
  };

  /// Explicitly stored source after legacy reconciliation (§13.1). Null
  /// means unset (behaves as Local, or as the SSH account default). A
  /// legacy value that differs from the stored source's projection was
  /// written later by an older client and wins.
  static HostConnectionSource? ofHost(HostRecord host) {
    final manifest = host.manifest;
    final stored = parse(manifest?[manifestKey]);
    if (host.protocol != HostProtocol.ssh) return stored;
    final legacy = manifest?[legacySshKey];
    if (legacy != null && legacy != stored?.legacyValue) {
      return _fromLegacy(legacy) ?? stored;
    }
    return stored;
  }

  /// Returns [host] with [source] written (null clears both keys).
  static HostRecord write(HostRecord host, HostConnectionSource? source) {
    final settings = {...?host.manifest};
    settings.remove(manifestKey);
    settings.remove(legacySshKey);
    if (source != null) {
      settings[manifestKey] = source.storageValue;
      if (host.protocol == HostProtocol.ssh) {
        settings[legacySshKey] = source.legacyValue;
      }
    }
    return host.copyWith(manifest: settings, clearManifest: settings.isEmpty);
  }

  @override
  bool operator ==(Object other) =>
      other is HostConnectionSource &&
      other.kind == kind &&
      other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(kind, deviceId);

  @override
  String toString() => storageValue;
}
```

### 21.4 Client wiring contract (not shared verbatim)

These signatures are fixed here so slices can build against each other; the owning slice implements them exactly.

**`RemoteAccessHost`** (C2, `lib/remote_access/core/remote_access_host.dart`). The C2 edit to `app_controller.dart` creates the adapter `_AppRemoteAccessHost`:

```dart
abstract interface class RemoteAccessHost {
  ApiClient? get api;
  String? get accountId;
  String? get deviceId;
  String? get serverSpaceId;
  /// Null while the workspace is locked (I31).
  DeviceIdentity? get deviceIdentity;
  Set<String> get serverCapabilities;
  bool get accountWorkspace;
  /// Notifies when the workspace locks or unlocks; [unlocked] is
  /// `!workspaceLocked && identity != null && stage == workspace`.
  Listenable get workspaceUnlocked;
  bool get unlocked;
  /// Absolute app-support path (null on Web). AppController's
  /// `remoteAccessStoragePathForTesting` overrides it (T1, C2 tests).
  Future<String?> storagePath();
  Future<List<Map<String, dynamic>>> accountDevices();
  Future<bool> verifyAccountPasswordLocally(String password);
  /// HKDF of the account key for label_ct (protocol §8); null while locked.
  Future<Uint8List?> sessionLabelKey();
  /// The name of the Host saved on this device for an inbound channel's
  /// destination (Active Remote Sessions), or null when there is none.
  String? savedHostLabel({required String address, int? port, String? protocol});
  /// Generic this-device-only secure storage (ClientSecureStore).
  Future<String?> readDeviceSecret(String name);
  Future<void> writeDeviceSecret(String name, String value);
  String defaultDeviceName();
  String get platform;
  void showNotice(String text, {bool error = false});
  Future<void> refreshSession();
  /// Requester prompts, routed to AppController.askRemotePin with the tab.
  Future<String?> askRemotePin(String? tabId, RemotePinRequest request);
  /// Target approval prompt, routed to AppController.askRemoteAllow.
  Future<bool?> askRemoteAllow(RemoteAllowRequest request);
}
```

**`AppController` gains** (C2 edits):

- `final RemoteAccessController remoteAccess`, which implements `RemoteAccessRequester` and `RemoteAccessSettingsApi`;
- constructor parameter `Future<String?> Function()? remoteAccessStoragePathForTesting`;
- fields `Future<String?> Function(String? tabId, RemotePinRequest request)? askRemotePin` and `RemoteAllowPrompt? askRemoteAllow`, installed by `app_shell.dart` (C6) next to `askSshUserInfo` and cleared in the same `dispose` branch; when null, requester prompts fail with `PIN_CANCELLED` and approvals return null;
- `remoteAccess.start()` / `stop()` on sign-in, sign-out and capability changes, and `resume()` when `workspaceUnlocked` reports unlocked;
- in `_lockWorkspace`, right after the first `workspaceLocked = true;` and before `disconnectAllTerminalTabs()` and `identity?.dispose()`: `await remoteAccess.suspend(RemoteErrorCode.deviceLocked)` (its network part bounded to 1 s, §7.3b);
- in `approveDeviceEnrollment`, after the certificate is signed: `await remoteAccess.peerPins.seedFromEnrollment(deviceId, signingPublicKey, platform)`; in the enrollment completion, after `verifyDeviceApprovalCertificate` succeeds: the same for the approver (protocol §10.9);
- `bool get remoteAccessAvailable`;
- `Future<bool> verifyAccountPasswordLocally(String)`, which wraps `crypto.unwrapAccountKey` with the cached KDF parameters;
- `_reportDeviceActivity` skips its 15 s PUT while `remoteAccess.controlAuthenticated` is true (I25);
- an empty `_installRemoteAccessHandlers()` called once (other slices append one line each).

C2 also adds `readDeviceSecret` / `writeDeviceSecret(String name, ...)` to `ClientSecureStore` (`lib/storage/secure_store.dart`), using this-device-only accessibility on iOS and macOS.

**C3 adds:**

- `Future<void> openTerminalTab(HostRecord host, {void Function(String tabId)? onTabOpened, bool userStarted = true, bool activate = true, HostConnectionSource? sourceOverride})`: the single dispatch of §13.3;
- field `Future<bool> Function(HostRecord host)? askServerSourceConfirm` (installed by C7 in `app_shell.dart`; null → `SERVER_SOURCE_UNCONFIRMED` error);
- `bool get directEngineActive` on `DesktopSession` (true while a direct engine connection drives the display);
- an optional connector on the desktop SSH-tunnel opener so hop 0 can dial through A.

**C4 adds** (`lib/remote_access/attach/remote_tab_binding.dart` and `app_controller.dart`):

```dart
enum RemoteTabMode { view, control }

@immutable
class RemoteTabBinding {
  const RemoteTabBinding({
    required this.deviceId,
    required this.instanceId,
    required this.sessionId,
    required this.protocol,
    required this.mode,
    required this.spawned,
  });
  final String deviceId;
  final String instanceId;
  final String sessionId;
  final RemoteSessionProtocol protocol;
  final RemoteTabMode mode;
  final bool spawned;
}

@immutable
class RemoteSerialPort {
  const RemoteSerialPort(this.path, this.label, {this.available = true, this.busy = false});
  final String path;
  final String label;
  final bool available;
  final bool busy;
}

typedef RemoteDesktopAttachOpener = Future<String?> Function(
  RemoteTargetRef target,
  RemoteSessionInfo session, {
  required bool control,
});

// AppController (C4):
//   RemoteTabBinding? TerminalTabSession.remote
//   Future<String?> openRemoteSession(RemoteTargetRef target, RemoteSessionInfo session, {bool control = false})
//   Future<String?> openRemoteConsole(String deviceId, {String? serialPort, int baudRate = 115200})
//   Future<List<RemoteSerialPort>> listRemoteSerialPorts(String deviceId)
//   Future<void> takeRemoteControl(String tabId, {bool takeover = false})
//   Future<void> releaseRemoteControl(String tabId)
//   Future<void> detachRemote(String tabId)
//   Future<void> endRemoteSpawned(String tabId)
//   Future<String?> openRemoteSpawnedConsole({String? serialPort, int baudRate = 115200, required String spawnedBy})
//       target side; calls _openConsoleTab(..., activate: false)
//   RemoteDesktopAttachOpener? remoteDesktopAttachOpener   (set by C5)
// SessionReporter (C4):
//   bool Function(Object desktopSession) desktopAttachable = (_) => false;   (set by C5)
```

`LocalConsoleRawBytes` (C4, `lib/console/local_console_contract.dart`), implemented by every serial backend:

```dart
abstract interface class LocalConsoleRawBytes {
  /// Raw bytes as read from the port, before any decoding.
  Stream<Uint8List> get rawOutput;
  /// Writes raw bytes to the port.
  void inputBytes(Uint8List bytes);
  /// Number of raw chunks emitted so far.
  int get rawSequence;
  /// The most recent raw output (a ring of at most 512 KiB) and the
  /// sequence number of its last chunk. Attach subscribes to [rawOutput]
  /// first, then takes this snapshot, so there is no gap.
  ({Uint8List bytes, int sequence}) rawHistory();
}
```

**C5** sets `remoteDesktopAttachOpener` and `SessionReporter.desktopAttachable = (s) => (s as DesktopSession).directEngineActive`.

**C8** exposes `AppBackgroundController.instance` (C6 renders it) and sets `BackgroundKeepAliveRegistry.instance = AppBackgroundController.instance` in `main.dart`. It implements the `atermius/backup_exclusion` channel on iOS and macOS.

**Owner election** (C2, `owner_election_native.dart`): the MCP `owner.lock` pattern from `mcp_shared_desktop_io.dart`: open `<scope>/owner.lock` as a `RandomAccessFile` and `lock(FileLock.exclusive)` without blocking (try-lock); hold it for the life of the process while Remote Access is on and the workspace is unlocked; retry every 15 s; release on stop. `ProcessFileLock.run` is used only for the short settings and PIN writes. Because the scope includes the device id, two in-process controllers of different devices (T1) never share a lock file.

**Handler registration.** Each slice adds one line in `AppController._installRemoteAccessHandlers()`, which C2 creates:

| Slice | Registers |
|---|---|
| C3 | `registerHandler(EgressTcpHandler(...))` |
| C4 | `registerHandler(...)` for `attach.terminal`, `spawn.console`, `list.serial_ports` and `session.end`, plus `remoteAccess.sessionSource = SessionReporter(this)` |
| C5 | `registerHandler(DesktopAttachHandler(...))`, `remoteDesktopAttachOpener = ...`, `SessionReporter.desktopAttachable = ...` |

The C2 dispatcher rejects unregistered kinds (including the reserved `attach.files`) with `UNSUPPORTED_KIND`, and enforces the server-terminated invariant before any handler runs.

---

## 22. Implementation slices

The machine-readable plan is in the workflow output. In summary:

| Id | Title | Depends on |
|---|---|---|
| S1 | Server control and state planes, pre-auth admission | — |
| S2 | Server data plane (links), the guacd bridge and its floor | S1 (codes against §21.1) |
| C1 | Client crypto, handshake, PIN store, peer pins, replay guard and vectors | — |
| C2 | Client core: controller, control socket, link multiplexer and dispatcher, requester policy, directory, shared settings, lock suspend | C1 (codes against §21.2) |
| C3 | Client egress, route tunnel and the single source dispatch | C2 |
| C4 | Client terminal, console and serial attach, session reporter, Linux serial | C2 |
| C5 | Client desktop attach | C2, C3, C4 |
| C6 | Settings UI: Remote Access & Security, PIN dialogs and prompts, sessions and devices | C2, C8 |
| C7 | Connection Source UI, model and remote devices browser | C2, C3, C4 |
| C8 | Background and auto start on every platform (decoupled from MCP); backup exclusions | — |
| T1 | End-to-end tests | all |
| D1 | Docs and deploy configuration | — (finalized last) |

**Merge order:** S1 → S2 → C1 → C8 → C2 → C3 → C4 → C5 → C6 → C7 → D1 → T1.

**Shared generated files.** Slices append their ARB keys at the end of all four catalogs. On merge, keep both blocks and run `flutter gen-l10n`.

**Files with uncommitted edits in the shared checkout.** `live_terminal_window_native.dart`, `desktop_window_native.dart`, `app_controller.dart`, `app_shell.dart`, `session_workspace.dart` and others are currently modified, uncommitted, in `/root/workspace/atermius` by other sessions. Slices work in worktrees from `origin/main` and must expect to rebase over those changes when they land.

---

## 23. Test plan

**Rust (S1, S2).** WebSocket tests in `server/tests/remote_access_*_ws.rs`, modelled on `terminal_collaboration_ws.rs`, enabling the feature with `state.remote_access.set_config(..)`.

- Registration and heartbeat timeout to offline, using tokio time pause.
- Advert signature, seq, skew and `locked` checks; the fixed advert vector (protocol §18) and, once present, its cross-check against the JSON vectors.
- `device.changed` fan-out is same-user only.
- Cross-account 404s.
- Origin rules.
- Pre-auth admission: 600 unauthenticated sockets from one client network (bound to `127.0.1.x`) neither delay an authenticated hello from `127.0.0.1` nor a link pairing; their sockets get 503 or a 10 s timeout.
- Ticket replay; a repeated `request_id` mints a fresh ticket and the earlier one gets 4401.
- Pairing timeout.
- Header, seq and channel-state violations close the link; the half-close races of protocol §9.3 rule 5 are forwarded, not dropped; no frame is ever dropped silently.
- LINK_CLOSE handling: the server forwards the frame and closes the peer with the sender's close code (or 4410).
- The no-channel idle timer starts only after the handshake phase; a 100 s PIN entry is not cut off; the 150 s phase cap applies.
- Caps.
- Revocation within 3 s for Remote Access off, lock, device revoke, sign-out and session revoke.
- Loop.
- Bridge: end to end with a fake guacd and a fake target client that sees exactly one plaintext OPEN; the listener is bound only after ACCEPT and closed after the first accept; it accepts only guacd's IP; a desktop session of another user aimed at the bridge address is refused by the floor.
- The PostgreSQL scope stays fail-closed.
- `remote_access_migration.rs` applies 0062.

**Dart unit (C1–C8).**

- Crypto vectors, round trip and tamper; approval and label vectors.
- SRP against pointycastle with fixed randoms; constant-time `M1` compare.
- Lockout schedule, persistence and lock ordering (concurrent proofs never test more guesses than allowed); replay guard.
- Handshake state machine with a fake transport, including a hostile server: substituted keys, replayed `client_hello`, reordered frames, server-injected OPEN, `server_open` on a device link, any non-egress OPEN or a second OPEN on a server-terminated link, a server-injected device with the PIN off, a denied device, downgrade after `pin_seen`, an older advert, a bad `M2`.
- Requester policy: approval prompt timeout, allow, deny, tiers, Web limits.
- Two processes on one scope directory: Change PIN, Revoke and Revoke all reach the other process within 1 s.
- Lock and unlock with a fake server.
- Mux credit accounting and slow consumers.
- Source dispatch table, including Web with `device:X` never calling `openServerSyncTab` and the Server acknowledgement.
- Editor dropdown and the iOS picker; old-editor saves keep `device:X`.
- Settings dependency rules.
- Background migration from `mcp-listen-v1.json`; backup rules contain every new file.
- Linux termios open on a socat pty pair (with the test switch); serial port validation.
- Desktop codec round trip and receiver bounds.
- `spawn.session` handler (`spawn_session_handler_test.dart`): refusals, per-requester cap, tier, control mode and size, state/prompt relay, revoked key needs confirmation, user-info answers, close detaches, reattach by the same requester only. Two `AppController`s (`spawn_session_app_test.dart`): A's tab is not selected and gets the notice, A's keyboard works while C holds control, C closing or disconnecting only detaches, reconnect reattaches, host key and password prompts answered on either side, and every fallback reason ends on egress with the pane line.

**Dart real-server E2E (T1)** in `apps/client/test/remote_access_real_server_test.dart`.

- `TestServer.start(extraEnv: {ATERMIUS_REMOTE_ACCESS_ENABLED: true, RUST_LOG: trace}, encryptedDatabase: false, logPath: <temp file>)`. The parties are A and B (same account, enrolled through approval, so their key pins are seeded) and X (another account). Each `AppController` gets its own `remoteAccessStoragePathForTesting` directory and its own secure-store prefix.
- Scenarios:
  - A turns on Remote Access and a PIN.
  - B uses source `device:A` for SSH to a temporary sshd on 127.0.0.1 (loopback is allowed by I13), checking the wrong-PIN lockout first and then the correct PIN. A opens the Host as its own tab (`spawn.session`), not selected and with the page unchanged, with the notice; A's unknown host key review is answered on B; a command typed on B runs and its output is on both; A's user types while B holds control and it runs.
  - SFTP list and SCP upload over B → A egress (a Files connection of B's own); "Files" for A's SSH session opens the same host's files through A.
  - B disconnects and reconnects to the same tab on A; B closes its tab and A's tab stays connected, and A's user types into it.
  - A quick-connect Host (not saved) runs on B through A's egress, with the one-line reason in its pane.
  - Telnet via the in-process server, opened on A (`spawn.session`); B closing detaches.
  - VNC egress to the in-process RFB fake through the route tunnel.
  - RDP route tunnel to a TCP echo server (the engine is verified only when `ATERMIUS_RDP_LIBRARY` is present).
  - Console spawn on A (compiled with `--dart-define=CONSOLE_ACCEPTANCE=true`; skipped otherwise, like the existing acceptance tests), checking that A's active tab did not change.
  - Serial: with `serialPortsIncludePtyForTesting`, A opens one end of a `socat` pty pair, the test writes all 256 byte values into the other end, and B sees them byte-exact.
  - B attaches to A's SSH tab, types under the lease, detaches, and A's tab is still connected.
  - A turns the PIN off; B (allowed earlier) connects with `auth: none`; A revokes B; B's next attempt gets `PEER_DENIED`.
  - A locks its workspace: B's channels close within 3 s and the directory shows A as locked; A unlocks and is online again.
  - A turns Remote Access off and B's channels close within 3 s.
  - X cannot see or link A.
- Assertions:
  - Idle: over 30 s there are 0 application frames on the control sockets and no links.
  - The captured server log is non-empty and contains a known non-secret marker (a `link_id`), proving the scan ran; neither it nor `atermius.db`, `-wal`, `-shm` or `-journal` contains the PIN, password or ticket sentinels.

**Python black-box (T1).** `integration/test_remote_access.py` covers G1, G5, G8, G9 and G14 over HTTP and raw WebSockets, plus OpenAPI body contracts.

**Packaged and device checks (T1 scripts, run by the release workflow, not by the user).**

- Linux AppImage under Xvfb (`release-tools/linux-window-e2e`): auto start through XDG with `--background` and MCP off; the tray; reconnect after a server restart.
- Android test device: the background agent foreground service survives Back; reboot through `adb reboot`; the device comes online within 60 s when auto start is on.
- Windows `Run` key under the existing auto-update e2e.
- macOS and iOS: compile probes only (`ios-compile-probe` branch); runtime unverified.

---

## 24. Rollout

1. Merge the slices behind the server flag, which defaults to off. Release a client: the UI stays hidden without the capability, so shipping is safe.
2. Enable on the development instance and the preview machine with `ATERMIUS_REMOTE_ACCESS_ENABLED=true`, plus `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP=true` where guacd runs. Run T1 against it.
3. Add the `/remote/` WebSocket location to nginx and the service worker `NETWORK_ONLY` list (D1). Purge the Cloudflare cache after the web bundle changes.
4. Enable on the production instance after it passes. Record the change in the release-tools instance manual.
5. MH: threshold tuning, fuzzing of the frame parser and handshake JSON, external review, and evaluation of multi-node PostgreSQL (v2).
6. Future work, not scheduled: `attach.files` (sharing A's SSH connection), folding the notification socket into the control socket, desktop attach for guacd-path sessions.

---

## 25. Open risks

- **SRP on Web.** SRP-6a with the 2048-bit group uses Dart `BigInt` on Web. dart2js may need about 1 s per handshake, and Argon2id with 64 MiB about 1 s more. Web requesters get no resumable grants, so this is paid on every Web link (after the 15 s linger); it should be measured in C1.
- **Web trust** (I5). A compromised server can capture a PIN typed in the browser and act as that Web device. Mitigated by the `limited` tier, no resumable grants and labelling; documented, not solved.
- **First contact** (I19). Between devices that did not enroll each other, the first key is trusted from the directory. Mitigated by enrollment seeding, never unpinning, the unverified-device confirmation and fingerprints that users may or may not compare.
- **Unattended PIN-off targets** accept no new requester: the approval prompt needs someone at A. This is intended; the Settings warning recommends a PIN, and previously allowed devices keep working.
- **Platform detection for the Web tier** relies on the signed `client_hello` platform, the pinned platform and the directory. A server that already stole a Web device key at its first contact could present it as a native device; this is within the I5 caveat.
- **Secure storage at auto start.** The PIN verifier key lives in the platform secure store. Where that store is unavailable at boot (for example a locked Linux keyring), the PIN reads as hard-locked and the device refuses PIN handshakes until the user unlocks; this fails closed. The remembered account key has the same dependency today.
- **Android boot start.** Starting a cached `FlutterEngine` from a boot-started `specialUse` foreground service must be verified on Android 14 and 15. If OEM policy blocks it, auto start degrades to the next manual launch, and the status says so.
- **macOS and iOS.** `SMAppService`, `NSStatusItem` and the backup-exclusion channel cannot be tested on this machine (compile probes only).
- **iOS** is a foreground-only target. Users may expect background availability; the status line says otherwise.
- **Desktop attach** frame rate, CPU and memory (up to 8 MiB pending per viewer plus one snapshot) on low-end Android targets. The default is 8 fps and the stream is view-first.
- **The guacd bridge** assumes guacd can reach the server address it was contacted from. Typical Docker networks satisfy this. If not, the bridge times out and the capability flag stays off by default. With the flag on, Relay to the server's guacd-facing address is refused.
- **Multi-window targets.** Sessions in secondary windows need that window's control socket and a grant from that window. If the window process is hung, attach fails with `REMOTE_INSTANCE_GONE`.
- **Old clients and `device:X`.** An old client cannot switch a `device:X` host to Local (§13.1); it can switch it to Server.
- **Linux serial** needs FFI termios structure layouts (glibc x86_64 and aarch64). Other libc variants are unverified.
- **`app_controller.dart`** is touched by several slices, and several touched files have uncommitted edits from other sessions in the shared checkout (§22). Merges must keep each slice's hook lines intact.

---

## 26. Review decisions

The first version of this design (commit `d0762f1`) was reviewed. Every finding was checked against the code; this table records the outcome. "Accepted" means the fix is in this revision as proposed; deviations are explained.

| # | Severity | Finding | Decision |
|---|---|---|---|
| 1 | blocker | Nothing limited a server-terminated link after `server_ok`; the server could OPEN `spawn.console` etc. | Accepted. C2 dispatcher invariant (protocol §10.6, design §4.4, §10): `server_open` only on `terminator: server` links and never on device links; exactly one `egress.tcp` OPEN on channel 1; anything else REJECT `UNSUPPORTED_KIND` + LINK_CLOSE `PROTOCOL_ERROR`; link bound to the token's grant. `RemoteInboundOpen.grantId` is now non-null and carries `serverGrant`; handlers re-check. Negative tests in C2 and S2. Server grant tokens are now issued only to Web requesters, the only bridge users. |
| 2 | major | The PIN does not authenticate A to C at first contact; downgrade, PIN oracle, unpinning, advert replay | Accepted: §6 and I19 corrected; `pin_seen`, `confirmed`, enrollment seeding, never unpin, no PIN caching with at most one automatic retry, highest advert `seq` persisted, fingerprints in Settings and Remote devices (protocol §10.2, §10.3, §10.9). One deviation: after `pin_seen`, `auth: none` asks the user ("PIN protection is off on <A> now. Continue?") instead of aborting for ever. A target key that once completed SRP is authenticated, so its signed `auth: none` is genuine; a permanent abort would lock users out after a legitimate PIN removal, while the confirmation keeps the downgrade from ever being silent. Added: C stops after 5 failed PIN attempts per target in 15 min, and a bad `M2` is reported as `TARGET_UNVERIFIED` without retry. |
| 3 | major | With the PIN off, the server could inject a device; revocation did not persist | Accepted: §7.13 allow and deny lists in `settings.json`, first-contact Allow/Deny prompt on A (60 s, refused when unattended), Revoke persists a deny entry, Revoke all denies every known requester. Point (c) is met because with the PIN off every requester must be allowed; tiers add the Web restriction. Negative tests in C2 and T1. |
| 4 | major | Web PIN and Web device key are as trustworthy as the server; `grant_id` is not opaque | Accepted: I5, §6, Settings warning, D1; Web links labelled; no resumable grants; `limited` tier unless allowed locally; deny list applies; §5 corrected. The `limited` tier refuses serial spawn and control as well as shell spawn, since each gives the same standing power to a server that holds the Web key. |
| 5 | major | Grants, links and rate limits were per process; revoke and PIN change missed other windows | Accepted (I15, §7.10–§7.12): `revocation_epoch`, deny entries and `close_links` in `settings.json`; PIN `generation`, counters, rate counters and the replay guard in `pin.json`/`guard.json` under one lock; verifier never held in memory; per-instance link views in `instances/*.json`; two-process test. Settings aggregates the local per-instance files rather than `GET /api/v1/remote/links` (finding 21's variant) so the list does not depend on the server being honest or reachable; Disconnect uses `DELETE /api/v1/remote/links/{id}` plus the local `close_links` fallback. |
| 6 | major | Lock left remote access running | Accepted (I31, §7.3b): suspend before the identity is disposed, close links with `DEVICE_LOCKED`, resume on unlock, Auto Start online only through the remembered key. The advert uses a new `locked: true` field rather than `remote_access: false`, so the stored switch stays truthful and requesters can show "Locked"; the server treats both as not accepting. |
| 7 | major | New device-local files were not excluded from Android backup | Accepted (§16): one `remote-access-v1/` directory plus `app-background-v1.json`, `connection-source-ack-v1.json` and the `atermius_background` shared preferences excluded in both XML files (C8 owns them); device-id scoping; verifier encrypted with a secure-store key; iOS/macOS `NSURLIsExcludedFromBackupKey` through a C8 channel. |
| 8 | major | Bridge listener authenticated only by guacd's IP: cross-account pivot | Accepted in part: listener bound only after ACCEPT and closed after the first accept; the bridge address is added to the fixed Relay/desktop floor while the bridge is enabled; S2 negative test. **Rejected:** adding every server interface address to the floor. It would refuse legitimate Relay connections to the server host's own LAN address, and the relay-no-policy decision keeps the floor minimal; the single guacd-facing address closes the pivot. Native Linux no longer uses the bridge at all (finding 26). |
| 9 | major | `attach.files` scp `command` was a shell-execution primitive and broke the safe upload command | Resolved by removing `attach.files` from v1 (finding 24). SCP through a remote client runs on C's own SSH connection over egress with the existing quoted `scpUploadCommand`/`scpDownloadCommand`; no command crosses the link. |
| 10 | major | Control semaphore taken before the ticket; no pre-auth bound | Accepted: separate pre-auth pools (control 64 global / 8 per client network; link and desktop 128 / 8), authenticated permits after the ticket; S1/S2 tests. 8 rather than 4 per network because one household NAT often carries several devices and windows reconnecting together. |
| 11 | minor | Repeated `request_id` needed the raw ticket | Accepted: store `request_id → link_id`, mint a fresh ticket, invalidate the old one; `REMOTE_LINK_PENDING_GONE` after pairing. |
| 12 | minor | No `client_hello` replay cache; lockout race across concurrent handshakes | Accepted: replay guard (nonce and `link_id`, 15 min, shared by all windows); `pin_proof` under the PIN lock with counters incremented before verification and constant-time byte compare. `client_hello.time` tightened to ±300 s so the 15 min guard covers the whole acceptance window. |
| 13 | minor | T1 log scan could pass vacuously | Accepted: `TestServer.start` gains `logPath`; `RUST_LOG=trace`; plaintext database; `-wal`/`-shm`/`-journal` scanned; non-empty log with a `link_id` marker asserted. |
| 14 | minor | Desktop frames unbounded after inflation | Accepted: protocol §14.3 receiver bounds, bounded chunked inflater, C5 tests. |
| 15 | minor | `spawn.console` serial port was any string | Accepted: exact match against the current list, tty checks, Windows `COMn` only, `/dev/pts` only behind a test switch. |
| 16 | minor | A synced switch to Server could silently send credentials to the server | Accepted with a change (I35): the acknowledgement is per device and keyed by host id, not `(host_id, revision_id)`, because revision ids change on unrelated edits and the client cannot tell which revision set the field. Existing Server hosts are acknowledged on first run of this version. The confirmation is a dialog in the active pane before the tab opens, since credentials are sent as soon as a Server Sync tab starts. |
| 17 | minor | Remote devices page and PIN prompt not MCP-protected | Accepted (I29): prompts, PIN dialogs, New console, Serial port, Control and Take control wrapped in `McpUiProtected`; C7 test that `ui_click` is refused. |
| 18 | major | `device:X` removed the legacy key; old clients could use Server Sync or erase the source | Accepted: `legacyValue` of `device:X` is `device`, written alongside; reconciliation keeps `device:X` unless the legacy value is `cloud`; C7 tests. |
| 19 | major | `openTerminalTab` sent Web SSH hosts to Server Sync before source routing | Accepted: `openTerminalTab` is the single dispatch point (§13.3), in C3's `touches_shared`; test that Web with `device:X` never calls `openServerSyncTab`. |
| 20 | major | Locked workspace (duplicate of 6) | Accepted as in 6, including `RemoteAccessHost.workspaceUnlocked` and the "Locked" status line. |
| 21 | major | Per-process grants and links (duplicate of 5) | Accepted as in 5; grants are documented as per instance (I12). |
| 22 | major | The server could not map sealed LINK_CLOSE codes | Accepted (protocol §9.3 rule 6, §9.4, §16.2): the sender closes its own socket with the mapped code; the server copies a code in `{1000, 4400, 4403, 4408, 4500}` to the peer, otherwise `4410`. |
| 23 | major | `request_id` idempotency vs hash-only tickets (duplicate of 11) | Accepted as in 11, also for desktop tickets. |
| 24 | major | `attach.files` could not be built as sliced | Accepted, first option: dropped from v1 and reserved (I33). Files through a remote client use egress; the Remote devices page offers "Files" for a session whose host resolves in C's vault. Quick-connect sessions whose credentials exist only on A offer no Files in v1. |
| 25 | major | No composed BGRA framebuffer; guacd sessions emit no frames | Accepted: snapshot like the desktop-window broker (RGBA `format`), deltas from `frameUpdates`, 8 MiB pending cap with snapshot fallback, extracted `DesktopFrameFeed`, `attachable: false` without a direct engine. |
| 26 | major | Linux RDP did not need the server bridge | Accepted (I34): route tunnel plus local guacd; the bridge is Web-only. |
| 27 | major | `RemoteLinkSecurity.requester` lacked the advert input | Accepted: `RemotePeerExpectation{peerName, advertPinRequired}`; `LinkPool` refreshes and retries once. |
| 28 | major | No PIN prompt seam on `AppController` | Accepted: `askRemotePin(tabId, request)` and `askRemoteAllow` fields added by C2, installed by C6 in `app_shell.dart`; T1 answers them headlessly. |
| 29 | major | C7 called C4 methods without depending on C4 | Accepted both ways: the signatures are in §21.4 and C7 depends on C3 and C4. |
| 30 | major | New `Config` fields broke ~28 test literals | Accepted, preferred option: `RemoteAccessConfig` lives in `RemoteHub` on `AppState`, parsed in `open_state`; `set_config` for tests; `Config` untouched. |
| 31 | major | T1's in-process A and B would share settings, PIN and election lock | Accepted: device id in every scope; `remoteAccessStoragePathForTesting` per controller. |
| 32 | major | `CONSOLE_ACCEPTANCE=1` env var is ignored | Accepted: `--dart-define=CONSOLE_ACCEPTANCE=true`. |
| 33 | major | New macOS Swift files need `project.pbxproj` entries | Accepted: `project.pbxproj` in C8 `owns` plus a macOS compile probe. |
| 34 | minor | Linux serial needs `local_console_io.dart` | Accepted: C4 owns it; local Linux serial consoles are in scope, with a test. |
| 35 | minor | `LocalConsoleRawBytes` undefined; attach to serial was not byte-exact | Accepted: defined in §21.4 with a raw ring; attach subscribes then snapshots. |
| 36 | minor | Android USB permission prompt on remote spawn | Accepted: only adapters with permission; `available` flag in `list.serial_ports`. |
| 37 | minor | dartssh2 has no tests directory | Moot: no dartssh2 change remains in v1. |
| 38 | minor | `--test migrations` does not exist | Accepted: `server/tests/remote_access_migration.rs`. |
| 39 | minor | "Frames for a closed channel are dropped" | Accepted: the server forwards every frame or closes with 4400; the half-close races are specified. |
| 40 | minor | Server idle timer could cut off PIN entry | Accepted: the timer starts after both sides leave the handshake phase, with a 150 s phase cap. |
| 41 | minor | `ProcessFileLock.run` does not fit a held election | Accepted: held try-lock like the MCP `owner.lock`. |
| 42 | minor | Missing error-code constants | Accepted: `egressTimeout`, `pinChanged`, `limit`, `passwordInvalid`, `platformUnsupported`, `noAccount` and the new codes. |
| 43 | minor | The current device showed as unknown in its own dropdown | Accepted (I36). |
| 44 | minor | C6/C8 wiring unspecified | Accepted with a change: `AppBackgroundController.instance`; the keep-alive binding lives in C2 through `BackgroundKeepAliveRegistry` (§21.2), which C8's `main.dart` fills, so neither slice imports the other. |
| 45 | minor | Phase B reintroduced polling | Accepted: dropped from v1, recorded as future work. |
| 46 | minor | No node label for quick-connect and console sessions | Accepted: optional `label_ct` sealed with an account-key-derived key (protocol §8). |
| 47 | minor | Files on Server Sync tabs had no owner | Documented as unavailable, unchanged from today (I30). |
| 48 | minor | Unowned UI pieces | Accepted: `session_workspace.dart` in C3 (error state) and C4 (View only); audit labels in C7. |
| 49 | minor | Remote spawn would switch A's active tab | Accepted: `openRemoteSpawnedConsole` uses `activate: false`; C4 and T1 test it. |
| 50 | minor | VNC socket factory and attach logic duplicated existing code | Accepted: VNC uses the route tunnel (`rfb.dart` untouched); `TerminalAttachFeed` and `DesktopFrameFeed` are extracted from the brokers and shared. |
| 51 | minor | S1 could not reuse C1's vector file | Accepted: fixed advert vector inputs in protocol §18; S1 carries its own Rust copy and cross-checks the JSON once it exists. |
