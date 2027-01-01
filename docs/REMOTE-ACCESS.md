# Remote access between your devices

[中文](REMOTE-ACCESS.zh-CN.md) · [Features](FEATURES.md) · [Server install](install/server.en.md) · [Design](REMOTE-ACCESS-DESIGN.md) · [Protocol](../protocol/REMOTE-ACCESS-PROTOCOL.md)

Remote access lets one of your devices use another device signed in to the **same Atermius account**. The device you sit at is the **requester**; the device whose network, hardware or sessions you use is the **target**. From the requester you can:

- **connect a saved host through the target.** Native apps normally open a saved SSH or Telnet host **on the target**, as an ordinary terminal tab of the target that you work in from the requester ([below](#ssh-and-telnet-sessions-run-on-the-target)). File transfers and native RDP/VNC run on the requester through the target. Browser RDP/VNC also requires a trusted server desktop bridge.
- **open a console or a serial port on the target**, for example a shell on your office PC or a USB-to-serial adapter plugged into it.
- **view or take control of a session already running on the target**: a terminal (SSH, Telnet, local shell, serial) or a remote desktop. Leaving it never ends the session on the target.
- **open the files of an SSH session you see on the target**, through the target's network, with your own credentials for that host.

Nothing of this is on by default. The target decides who may use it, and a PIN that only the target can check is strongly recommended. Your Atermius server has to offer the feature (see [For operators](#for-operators)).

## What you need

- An Atermius server that advertises remote access. It is off until the operator turns it on, and it is not available on the PostgreSQL runtime.
- Both devices signed in to the same account, in the account workspace. Local-only profiles take no part.
- A target that can be one: Windows, Linux or macOS; Android while the app is running; iPhone and iPad only while Atermius is open in the foreground. A browser can be a requester, never a target.
- The target's workspace unlocked. Locking it suspends remote access ([Locking](#locking-signing-out-and-revoking-a-device)).

## Turn it on on the target

Open **Settings › Remote access & security** on the target. The section has four cards.

**Remote access**

- **Remote access** turns the device into a target. The status line says *Online*, *Connecting*, *Offline (retrying)*, *Locked: unlock to allow remote access*, *Not available on this server*, *Not supported on this device* or *Only while Atermius is open*. When you turn it on, Atermius offers to set a PIN; you can skip that, and the card then shows *PIN protection is off* until you set one.
- **Remote session sync** lets your other devices see which sessions run here and attach to them. Without it they can still connect through this device and open consoles on it, but they see no session list and cannot attach. Turning Remote access off turns Remote session sync off as well, so turning Remote access back on never resumes reporting by itself.
- **Device name** is the name your other devices show for this one (1–64 characters). It is stored on this device only. Below it is this device's key fingerprint (*Key SHA256:…*), which you can compare with what your other devices show.

**PIN**

- **PIN protection** sets a PIN of 6 to 32 characters. The numeric keypad is the default, letters are allowed, and a PIN made of one repeated character is refused. Turning it off needs the current PIN or your account password.
- **Change PIN** asks for the current PIN and the new one twice.
- **Reset PIN** is for a forgotten PIN or a hard lock: it asks for your account password, checked on this device without contacting the server, then lets you set a new PIN or leave it off.
- Setting, changing, turning off or resetting the PIN ends every authorization this device has given, in every window.

The PIN never leaves the target. Only a verifier derived from it is stored, encrypted with a key kept in the system's secure storage. The server learns neither the PIN nor the verifier when you type the PIN into the desktop or mobile app (see [Browsers](#browsers) for the exception).

**Sessions**

- **Active remote sessions** lists every device connected to this one right now, from all Atermius windows on this device: the device name and platform (*Web* for browsers), its key fingerprint, what it uses (for example *SSH to db01*, *Console* or *Controlling a terminal*), since when, whether it entered the PIN or was allowed, and *via Server* for desktop connections the server runs on a browser's behalf. **Disconnect** ends that connection; the device may connect again. **Revoke** ends all its connections and puts it on the deny list.
- **Devices** lists every device that has asked to use this one, with its state (*Allowed*, *Denied* or *PIN only*), platform and fingerprint, and **Allow**, **Deny** and **Allow again**.
- **Revoke remote access** ends every authorization and connection and denies every device listed so far. Each of them needs **Allow again** before it can connect. Remote access itself stays on.

**Startup** — **Background service** and **Auto start**, described in [Background and start at login](#background-and-start-at-login).

The settings take effect in every Atermius window of the device within about a second. Atermius never turns Remote access on by itself: not at start, not through Auto start, not from the server and not through MCP.

## Choose how a host connects: Connection source

The host editor's **Connection source** decides where a saved host's connection starts. It replaces the earlier **Connect via cloud** switch and the "this device or the cloud?" question asked at the first connection. It is shown for SSH, Telnet, RDP and VNC hosts in the account workspace; SFTP and SCP follow their SSH host. Local-only profiles do not show it.

| Choice | What happens |
| --- | --- |
| **Local** | This device connects directly, as before. In the browser it reads *Local (browser via server)*, because a browser has no network of its own: SSH uses Server Sync or the server's Relay as before, Telnet the Relay, RDP and VNC the server's desktop gateway. |
| **Server** | The server connects: SSH uses Server Sync when the server offers it, otherwise the Relay; Telnet uses the Relay; RDP and VNC use the server's desktop gateway. Shown as *Not available on this server* when the server lacks the feature. |
| **A device** | Your other devices with remote access (the current device is not listed; use Local). Each device shows its platform, key fingerprint and status: *Online*, *Offline* and *Locked* can be selected with a warning, *Remote access is off* cannot, *PIN locked* can be selected with a warning. The list updates live while the editor is open. |

- A host saved without a choice shows **Local (default)**. An SSH host follows the account preference **Use Server Sync by default** and then shows **Server (default)**.
- One line under the field says what the choice means: the server's trust notice for Server, *End-to-end encrypted between this device and &lt;name&gt;* for a device, and *Desktop runs on the server via &lt;name&gt;* for RDP or VNC from a browser through a device.
- **No silent fallback.** If the chosen device is offline, has remote access off, is locked, has its PIN locked or no longer exists, the tab opens with an error naming the device and the reason, plus **Retry** and **Edit host**. Atermius never tries Local or Server instead. A host saved with a device that later disappears shows *Unknown device* in the editor until you change it.
- **One-time Server confirmation.** Server SSH and the desktop gateway receive your login. Hosts are synced, so another device or another member of a shared Vault can switch a host to Server. Before the first such connection from this device, Atermius asks once in the active pane, showing what the server will see. Saving Server in this device's editor counts as that confirmation, and hosts that were already set to the cloud when this version first ran count as confirmed. A connection started through MCP to a host that is not confirmed fails with *Confirm the Server connection for &lt;host&gt; in Atermius first* instead of asking.
- **Connect via cloud** stays in the host menus as an explicit one-off.
- Host cards and tabs connected through a device show a device badge next to the existing cloud badge.
- **Older Atermius versions** still read the earlier SSH setting, which is written alongside. An SSH host set to a device is stored for them as "connect from this device", so an older desktop or mobile app connects it directly and never through the server, and saving it in an older editor keeps the device choice. An older version can switch such a host to Server, but not back to Local. An older browser uses Server Sync, which is its Local anyway.
- Connections started by MCP tools follow the host's Connection source exactly like a click.

### How each protocol travels through a device

| Protocol | What happens |
| --- | --- |
| SSH, Telnet (saved host) | The target opens the host itself, with its own copy of the host and its login from your Vault, and shows it as an ordinary tab of its own. Your tab on the requester is attached to it. See [SSH and Telnet sessions run on the target](#ssh-and-telnet-sessions-run-on-the-target). |
| SSH, Telnet (otherwise) | When the target cannot open the host itself, SSH or Telnet runs on the requester over an end-to-end encrypted channel to the target, which opens the TCP connection. Host-key checks, credentials, jump hosts (the first hop is dialled through the target) and port forwards stay on the requester. The browser always works this way. |
| SFTP, SCP | Run on the requester with its own SSH connection through the target, also from a tab attached to a session on the target. |
| VNC, RDP (desktop and mobile apps) | A temporary listener on the requester's loopback address carries the connection to the target. The RDP certificate is still checked against the real host. Linux without the bundled RDP engine uses its local guacd through the same tunnel. |
| RDP, VNC (browser) | Needs the server desktop bridge; see [Browsers](#browsers). |

### SSH and Telnet sessions run on the target

When you connect a saved SSH or Telnet host whose Connection source is another device, that device makes the connection and runs the session; it is the same as if someone sitting there had clicked **Connect**:

- **The target opens a normal tab** in its tab bar, named after the host. It is not selected, so whatever the person there is typing stays where it is; a notice in the top-right corner says *&lt;device&gt; opened &lt;host&gt; here* with **Show**. While you are attached, the tab carries a small remote badge. It is an ordinary tab in every other way: the person at the target can type in it at any time, even while you control it, and use its menus, Files, Duplicate and Split.
- **Your login never leaves your devices' Vault.** The requester sends only which host to open; the target uses its own copy of the host and its login, as synced to it. The host therefore has to be in the Vault the target has open. A host you have just saved (for example with quick connect's **Save and connect**) is fetched by the target first.
- **Your tab on the requester is attached in control.** Output appears on both devices, what you type runs there, and **Retry**, **Reconnect** and the connection-lost card work as usual.
- **Questions while it connects** (a new or changed host key, a password or one-time code) are asked in the target's tab and in your tab at once. Whoever answers first answers for both, and the other copy closes. A host key that changed or was revoked before still needs the explicit confirmation. What you type travels only inside the end-to-end encrypted connection.
- **Closing your tab only leaves the session.** So do **Disconnect** and a dropped connection. The tab on the target stays open and connected until someone there closes it or the host ends the session. When you reconnect, you return to the same tab if it is still open; otherwise the target opens the host again.
- **When the target cannot open it**, the connection runs on the requester through the target instead, as described above, and one line in the tab says why: *Runs on this device through &lt;device&gt;:* the host isn't saved in the Vault; the target has another Vault open or doesn't have the host; the target is locked or can't open it now; the host has port forwards (they run on the requester); the target runs an older version; or the target has too many hosts open for this device. The Connection source stays that device either way. A refusal that would stop that route too (denied, wrong PIN, offline, …) is shown as an error, as always.
- **Files**, port forwards, RDP, VNC and connections started through MCP keep running on the requester through the target.

The target may reach its own loopback and link-local addresses, so `127.0.0.1` on the target (a local VNC server, SSH on the target itself) and link-local LAN gear work. It refuses multicast, broadcast and unspecified addresses, port 0 and the cloud metadata addresses. The target always dials directly: it never follows a host's Connection source, never chains through another device and never goes through the server.

## Remote devices: consoles, serial ports and running sessions

**Remote devices** in the workspace menu lists your devices with their status and fingerprints and, when Remote session sync is on there, their sessions.

- **New console** starts a shell on a Windows, Linux or macOS target. **Serial port…** lists the target's serial ports and opens one; the Add menu's **Console on another device…** leads to the same place. The session runs on the device that owns the shell or the port. It appears in the target's tab bar in the background, marked as remote, without changing what the user there is looking at. Closing it on the requester with **End on &lt;device&gt;** ends it; if the connection drops it waits 30 minutes for you to reattach, and if someone at the target selects it, it becomes an ordinary tab there. A port already open on the target is refused as busy, and you can attach to the existing session instead.
- **View** and **Control** attach to a running session. Viewers see the history and then live output; a desktop is mirrored at a reduced frame rate (8 frames per second by default). Only one remote device controls a session at a time: the others watch (*View only* in their pane), and **Take control** asks before taking over. The tab's menu also offers **Take control** and **Release control**. The person at the target can always type. The terminal size follows the target's visible tab, or the remote controller while that tab is hidden. A viewing device keeps exactly that grid, scaled down to fit its own window (the size is shown at the bottom right), instead of reflowing the target's output to its own width. The controlling device can take the size: click **Fit to this window** on the size label at the bottom right, or type there. The target's tab then keeps that grid, scaled, until someone types on the target or clicks its own **Fit to this window**, or until the controlling device releases control or detaches. **Detach** never ends the session on the target, and neither do a dropped connection, a revocation or Remote access turning off.
- **Files** opens the files of an SSH session's host through the target, with your own SSH connection. It is offered when that host is in your Vault; quick-connect sessions whose login exists only on the target have no Files. The same applies to **Files** on a tab attached to an SSH session the target opened for you.
- Not attachable: views attached from elsewhere, tabs moved from another window, Server Sync tabs (open those through the server as before) and desktops that run through guacd.
- Sessions in another Atermius window of the target belong to that window, and attaching to them needs its own authorization (with the PIN prompt again when a PIN is set).

### Hosts open on your other devices, on Home

While Home is shown it follows the same session lists. A saved host of the current Vault that has a connected, attachable tab on another of your devices (online, unlocked, Remote session sync on) moves to the top of the host list with the same tinted background as a running Server Sync window and a device badge on its icon. Clicking it never connects at once: a chooser opens with **New session** at the top and a card for every running session of the host (tabs on your other devices and Server Sync windows), each with a live thumbnail of the whole screen at the session's own size. Watching the thumbnails needs no PIN. Picking a card attaches to that tab and asks for control, which asks for the target's PIN when it has one (a browser only views); if this window already shows the tab, it is selected instead. **New session** connects anew through the host's Connection source, as does **New connection** in the host's menu.

Thumbnails of another device's tabs appear once this device has connected to that device in full (with its PIN, or allowed by its user) since its PIN last changed and since its last **Revoke all**; until then the card says to enter the session once with the PIN. Thumbnails are view-only: they never type, resize or take control, and the other device lists them under Active remote sessions as **Preview** without counting them as viewers. A browser shows Server Sync thumbnails only. The host returns to its sorted place when the tab closes there or the device goes offline.

## When two devices meet

Every connection starts with a handshake that the target checks with both devices' keys. What happens next depends on the target's PIN.

**With a PIN on the target.** The requester asks for the PIN in the pane of the connecting tab, every time a new authorization is needed. The requester never stores the PIN. A correct PIN also proves to the requester that it reached the real target.

**Without a PIN.** The target must allow the requester. The first time a device asks, the target shows *&lt;name&gt; (&lt;platform&gt;, &lt;fingerprint&gt;) wants to use this device remotely* with **Allow** and **Deny**, in the window doing the handshake, for 60 seconds. The requester shows *Waiting for &lt;device&gt; to allow this device*. Allow is remembered; Deny puts the device on the deny list. If nobody answers, or the window is hidden, nothing is remembered and the request is refused. This means an unattended target without a PIN accepts no new devices; devices allowed earlier keep working.

**Verifying the target.** Device keys are learnt from the server's device list the first time they are needed and then kept for good (trust on first use). Two devices of which one approved the other's sign-in already know each other's keys from that approval. Otherwise, the first time a target answers without a PIN, the requester shows *Unverified device* with the device name and key fingerprint: compare the fingerprint with the one in the target's Settings before you continue. If a target that used to ask for a PIN stops asking, the requester asks *PIN protection is off on &lt;device&gt; now. Continue?* A device whose key changes is refused from then on; nothing re-trusts it automatically.

The prompts, the PIN dialogs and the Allow/Deny question can never be answered through MCP or its UI tools.

**Authorizations.** A successful handshake gives the requester an authorization from that one Atermius window of the target. It lasts at most 8 hours and lapses after 30 minutes without a connection. It is kept in memory only, so restarting either app means a new handshake. A connection with no open channels is closed after 15 seconds.

## Wrong PINs and lockout

The target counts wrong PINs for all its windows together, and the count survives restarts.

| Consecutive wrong PINs | Effect |
| --- | --- |
| 1–4 | Refused, with the number of attempts left. |
| 5 and more | Locked for 30 seconds, doubling with each further failure up to 60 minutes. Attempts during the lock are refused without counting. |
| 20 in a row, or 50 within 24 hours | **Hard lock**: only **Reset PIN** on the target clears it. Requesters show *PIN locked on &lt;device&gt;*. |

A correct PIN resets the count. The target shows a notice when a device locks it. Independent of the PIN, the target accepts at most 10 handshakes at once, 30 per minute and 10 per minute per device. The requester stops after 5 failed attempts against one target within 15 minutes, which also limits how often an impostor could make you type your PIN.

## Disconnect, revoke and turn off

| Action (on the target) | Effect |
| --- | --- |
| **Disconnect** | Ends one connection in whichever window holds it. The authorization stays, so the device may reconnect. |
| **Revoke** (a session row or a device) | Ends the device's connections and authorizations and denies it. A denied device is refused before any PIN check, with or without a PIN, until you **Allow again**. The server cannot undo a deny. |
| **Revoke remote access** | Ends everything and denies every device the target knows. Remote access stays on. |
| **Remote access** off | Ends every authorization and connection and stops announcing the device. Nobody is denied; nobody can connect while it is off anyway. Sessions started from elsewhere keep running as ordinary local tabs. |
| PIN set, changed, turned off or reset | Ends every authorization. |

Connections close within about three seconds, in every window of the target. On the requester the tab says why, for example *Remote access was turned off on &lt;device&gt;*.

### Locking, signing out and revoking a device

- **Locking the workspace** on the target suspends remote access: connections close, the device announces that it is locked (*Locked* on your other devices) and goes offline. The Remote access switch is unchanged, and unlocking brings the device back online.
- Revoking a device on the account's **Devices** page, or signing it out, closes its connections within a few seconds, and targets drop its authorizations.
- Locking or signing out the requester drops its authorizations as well.

## Browsers

The Web client runs code that the server delivers, and it keeps its device key where that code can read it. **A PIN typed into the Web client, and anything a Web device is allowed to do, are therefore only as trustworthy as the server.** A malicious or compromised server could capture the PIN and the browser's device key and later pass the target's checks on its own. Targets therefore treat browsers with care:

- Browser connections are labelled *Web* in Active remote sessions.
- A browser never receives a reusable authorization: every new connection from it asks for the PIN (or the target's approval) again.
- A browser gets **limited** access unless it was allowed on the target: connecting hosts through the target and **View** only. It cannot open consoles or serial ports, end sessions or take control. Allowing it on the target's Devices list grants full access, under the same caveat.
- The deny list blocks browsers like any device.

RDP and VNC from a browser through a device use the **server desktop bridge**: the target opens the TCP connection, and the server's guacd runs the desktop. The server then sees the screen, the input and the login, as it does for the Server source. These connections show as *via Server* on the target, need a one-use permission the target issues to that browser for exactly one host and port, and end with the browser's authorization.

## What the server sees

The server routes remote access but cannot authorize it, and it cannot read device-to-device traffic.

| Path | The server sees | The target sees |
| --- | --- | --- |
| SSH, SFTP, SCP running on the requester through a device | which devices are linked, sizes and timing | the destination host and port, and SSH ciphertext |
| Telnet and native VNC running on the requester through a device | which devices are linked, sizes and timing | the plaintext protocol (neither has its own encryption) |
| RDP through a device (apps) | which devices are linked, sizes and timing | TLS ciphertext |
| Opening a tab on the target or attaching to a session there | which devices are linked, sizes and timing | everything (it is the target's own session) |
| Server source: Relay | the destination and the bytes: SSH ciphertext, Telnet plaintext | — |
| Server source: Server Sync SSH, desktop gateway | **plaintext and credentials** | — |
| Browser RDP/VNC through a device (bridge) | **plaintext and credentials** | the TCP connection to the host |
| Anything in a browser | potentially everything the browser does | — |

The server also stores, per device with remote access, the device's last signed announcement: its name, platform, app version, whether remote access, Session Sync and a PIN are on, whether the PIN is locked, and what it can do. While Session Sync is on it keeps in memory, for each session: protocol, kind, state, whether it can be attached, viewer count, start time, the record ids of the Vault and host (already known to the server as encrypted records), and the node label sealed with a key that only your devices have. Host names, addresses, usernames, terminal output, screens and files are never reported. Audit events record that links opened and closed, without destinations.

**What a malicious server can and cannot do.** It cannot open anything on a target without the target's handshake, get past a deny list, get past the allow list when the PIN is off (a device it invents ends at the target's Allow/Deny question), learn a PIN typed in an app (an impostor gets one guess per attempt you make), replay a recorded handshake, or read device-to-device traffic. It can refuse service, drop connections and see the metadata above. At a first contact between two devices that never approved each other, it could substitute keys: that is what the fingerprints in Settings, the *Unverified device* question and the target's Allow question are for. And it can capture anything typed into a browser.

## Platforms

| Platform | As requester | As target | Background service | Auto start |
| --- | --- | --- | --- | --- |
| Windows | everything | connections, shell, COM serial ports, attach to terminals and to desktops run by the built-in engine | tray icon, hide on close | yes |
| Linux | everything; RDP through the bundled engine, or the local guacd | connections, shell, serial ports (`/dev/ttyS*`, `ttyUSB*`, `ttyACM*`, `ttyAMA*`, `/dev/serial/by-id/*`), attach | tray icon | yes (XDG autostart) |
| macOS | everything | connections, shell, `/dev/cu.*` serial ports, attach | menu bar item; keeps running without windows | yes (login item; a LaunchAgent on macOS 12) |
| Android | everything | while the app runs: connections, USB serial adapters, attach (no local shell) | background agent (a foreground service with a notification) | yes, at boot |
| iPhone, iPad | everything | only while Atermius is open in the foreground; offline otherwise | not supported by iOS | not supported by iOS |
| Browser | limited unless allowed; RDP/VNC need the server bridge | no | — | — |

- **Android serial**: only adapters that already have USB permission are offered to other devices; a remote request never brings up the permission dialog. Open the adapter once on the Android device itself to grant it.
- **Android background**: Remote access keeps the background agent running while Background service is on. Without Background service, remote access works only while Atermius is open.
- **iOS**: the system closes the connection when Atermius goes to the background, so the device shows as offline then.
- The macOS and iOS specifics (login item, menu bar item, backup exclusion) have not been tested on real devices yet; Android start at boot still needs verification on Android 14 and 15.

### Headless Linux (atermius-mcp-linux)

A Linux machine without a desktop can be a target too: the headless tool [`atermius-mcp-linux`](../tools/atermius-mcp-linux/README.md), signed in with `account login` (a CLI device of the account), runs `atermius-mcp-linux remote-access run` in the foreground or as a systemd user service (`atermius-remote-access.service` ships with it). It appears in **Remote devices** like any other device, with the platform Linux, and can be picked as a Connection source.

- **What it serves**: connections only (`egress.tcp`), behind the same address floor as the apps. No shell, consoles, serial ports, attach or sessions started on it.
- **Who may connect**: there is no Allow/Deny window, so everything is decided on the command line: a PIN (`remote-access pin set`, same lockout as the apps), or the allow list (`remote-access allow DEVICE_ID`, `deny`, `revoke-all`). `allow` pins the key the account lists for that device and prints its fingerprint to compare with the device's Settings; a different key later is refused. With the PIN off, an unknown device waits up to 60 seconds (`approval-wait`) while the log shows the `allow` command and the same fingerprint; nothing lets it in on its own.
- **The PIN on a headless device is stored differently**: there is no system keychain, so the PIN verifier and the key that seals it (`pin.key`) sit in the same folder. Anyone with a copy of both, a backup for example, can try PINs offline. The tool therefore asks for at least 8 characters including a non-digit, or at least 10 digits; keep the folder out of unencrypted backups. Anyone who can use this Unix account controls the device's remote access anyway: `remote-access pin reset` needs no PIN, and the PIN asked by `pin change` and `pin disable` only guards against mistakes.
- **Session Sync**: when on (`remote-access session-sync on`), the SSH sessions its MCP processes have open are listed under this device as not attachable.
- **As a requester**: the tool's MCP `ssh_login` follows a host's Connection source; a host set to Server is refused (Server Sync is not available in the tool) rather than connected directly. For a host whose source is another device, the host key scan and the SSH connection go through that device's egress. MCP never answers a PIN or the *Unverified device* question: run `atermius-mcp-linux remote-access pair DEVICE_ID` once in a terminal, and connections reuse the grant the device gives (up to 8 hours, 30 minutes idle), kept in `resume.json` (0600, checked against the grant's expiry and idle time, deleted by `account logout` with the rest of the folder). `remote-access proxy DEVICE_ID HOST PORT` works as an OpenSSH `ProxyCommand`.
- **Data**: everything lives in the tool's config folder (`~/.config/atermius-mcp-linux/account/remote-access/<device id>/`), readable by your user only.

## Background and start at login

**Settings › Remote access & security › Startup** (in a local-only profile, **Settings › Background & startup**) holds two device settings that used to be MCP options. They apply to the whole app:

- **Background service** keeps Atermius running without a window: closing the main window hides it to the tray (Windows, Linux) or the menu bar (macOS), and on Android the background agent keeps the app alive in the background. Turning it off also turns Auto start off.
- **Auto start** starts Atermius hidden when you sign in to the computer (Windows, Linux, macOS) or when the phone starts (Android). It needs Background service.

Neither one turns Remote access on. After an automatic start, the device comes online only if the workspace unlocks with the remembered key; after an explicit **Lock**, which forgets that key, it stays offline and Settings shows *Locked: unlock to allow remote access*. The first time this version runs, the previous MCP settings carry over: Background service is on if MCP was on with its background mode, and Auto start follows MCP's start-at-login. The MCP page now shows a status row that links here. See [MCP](MCP.md#后台常驻).

## Data on the device

- Everything lives in one `remote-access-v1` folder in the app's data directory, separated by server, account and device: settings, allow and deny lists, the PIN record, the lockout counters and the keys learnt from other devices. Files are readable by your user only. Nothing of it is synced.
- Each file names the device it belongs to; a copy restored onto another device is ignored, so a restore never turns remote access, background running or start at login on.
- The PIN verifier is encrypted with a key in the system's secure storage. If that key is missing (for example after the keychain was reset), the PIN counts as hard-locked until **Reset PIN**.
- The folder, the background settings and the Server confirmations are excluded from Android cloud backup and device transfer and from iOS and macOS backups. Browsers, which are never targets, keep only the keys they learnt from other devices.

## Limits

| What | Limit |
| --- | --- |
| Authorization | 8 hours at most; 30 minutes without a connection (browsers: one minute after the last connection) |
| PIN prompt answered by the target | 60 seconds for Allow/Deny |
| Requester PIN attempts | 5 failures per target per 15 minutes |
| Connections between two devices | 4 at once per pair; 16 per account by default (an operator setting) |
| Channels | 16 per connection |
| Viewers | 4 remote viewers and 1 remote controller per session |
| Consoles started from elsewhere | 8 per target; kept 30 minutes after the connection drops |
| SSH and Telnet hosts a target opens for one device | 16 open at once (beyond that the connection runs on the requester through the target); they stay open until closed on the target |
| Connecting through the target | name lookup 5 seconds, connect 15 seconds |
| A connection between two devices | 24 hours at most |

## Messages

| Message | Meaning |
| --- | --- |
| *&lt;device&gt; is offline* | The target has no connection to the server. |
| *…has turned off remote access* | Remote access is off on the target. |
| *…is locked* | The target's workspace is locked. Unlock it there. |
| *PIN locked on &lt;device&gt;* | Too many wrong PINs; wait, or use Reset PIN on the target after a hard lock. |
| *Waiting for &lt;device&gt; to allow this device* | The target has no PIN and asks its user. |
| Not allowed / denied | Nobody allowed the request within 60 seconds, or the target denied this device. Ask for **Allow again** on the target. |
| *&lt;device&gt; could not prove that it knows the PIN. The connection was stopped.* | The PIN exchange did not prove the target's identity. Atermius does not retry. |
| Key changed | The target's key differs from the one this device learnt. It is refused for good. |
| *Confirm the Server connection for &lt;host&gt; in Atermius first* | An MCP-started connection to a Server host this device has not confirmed. |

## For operators

### Enable it

| Variable | Values | Default |
| --- | --- | --- |
| `ATERMIUS_REMOTE_ACCESS_ENABLED` | `true` / `false` | `false` |
| `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP` | `true` / `false` | `false` |
| `ATERMIUS_REMOTE_ACCESS_MAX_LINKS_PER_USER` | 1–64 | 16 |

- The server advertises `remote_access` in `GET /api/v1/instance` when `ATERMIUS_REMOTE_ACCESS_ENABLED=true` and `ATERMIUS_PUBLIC_ORIGIN` is set, on the SQLite runtime. Clients hide every remote-access control without it.
- **PostgreSQL is not supported** in this version: the PostgreSQL runtime never advertises the capability, `/api/v1/remote/*` answers `503 PG_SYNC_SCOPE_LIMITED`, and `/remote/v1/*` is never served as a page. The SQLite server is a single process, which the in-memory device registry relies on.
- `ATERMIUS_REMOTE_ACCESS_SERVER_DESKTOP=true` adds `remote_access_server_desktop` (the browser desktop bridge) when guacd is configured (`ATERMIUS_GUACD_ADDRESS`, for example through `deploy/compose.desktop.yaml`).
- A malformed value (anything but `true`, `false` or empty, or a number out of range) turns the feature off, logs a startup warning and leaves the capability out. It never widens anything.
- The repository's `deploy/compose.yaml` passes the three variables through, and `deploy/.env.example` lists them off.

### Reverse proxy

Forward **`/remote/`** to the server with WebSocket upgrade, on the same origin as the API. It carries `/remote/v1/control` (one socket per online device), `/remote/v1/link` (device-to-device connections, up to 24 hours) and `/remote/v1/desktop` (the browser bridge). The REST routes are under `/api/v1/remote/`. The repository's `deploy/nginx.conf` and the Caddy configurations already do this; `tools/verify_cloud_proxy.py` checks the upgrade through the real nginx image. Keep read timeouts above one minute: the server pings links every 30 seconds and control sockets every 40.

The WebSockets accept exactly one `Origin` equal to `ATERMIUS_PUBLIC_ORIGIN`, or none (native apps); anything else gets `403`. The Web client's cache worker leaves `/remote/` and every other server path to the network; purge any CDN cache after deploying the new Web bundle so browsers load the current worker.

### The desktop bridge and the Relay floor

The bridge runs a browser's RDP/VNC session in the server's guacd and pumps it through the target device. For each session the server opens a one-shot listener on its own address facing guacd, only after the target accepted, accepts exactly one connection from guacd's address within 10 seconds and closes it right away.

**While the bridge is on, that guacd-facing address joins the fixed Relay destination floor**: Relay and the desktop gateway (`/desktop/v1/connect`) refuse it on every port, so no account can aim guacd at another account's bridge. Relay to the server host's other addresses is unaffected. When guacd runs on loopback, the address is `127.0.0.1`, which the floor refuses anyway. The bridge assumes guacd can reach the server at the address it was contacted from, which typical Docker networks provide; otherwise bridge sessions time out.

The bridge means the server sees those desktops and their logins, as with the Server source. Leave it off unless browser users need RDP or VNC through their devices.

### Capacity

| Item | Limit |
| --- | --- |
| Control sockets | 512 per instance, 32 per account, 8 per device |
| Device links | 256 per instance; `ATERMIUS_REMOTE_ACCESS_MAX_LINKS_PER_USER` per account (default 16); 4 per pair of devices; 32 waiting to pair per account |
| Desktop bridges | 32 per instance, 4 per account |
| Sockets before authentication | control 64, link and bridge 128, at most 8 from one client network |
| Requests | control tickets 30 per account per minute; links 30 per account and 10 per pair per minute; desktop tickets 10 per account per minute |
| Device link | 24 hours, 16 GiB, closed after 120 seconds without channels |

Idle devices hold one WebSocket each and send nothing but heartbeats.

### What the server keeps and logs

- One table, `remote_access_devices`, holds each device's last signed announcement (SQLite migration `0062`, applied at startup). It is deleted with the device. Everything else (online devices, session lists, links, tickets) is in memory and gone after a restart; clients reconnect and report again.
- Tickets are one use, 30 seconds, stored only as SHA-256 hashes.
- Audit events: `remote_access.advert_updated`, `remote_access.link_opened`, `remote_access.link_closed`, `remote_access.link_declined` and `remote_access.server_desktop_opened`, without destinations, tickets or payloads.
- Logs carry link and device ids, close codes, byte counts and durations, never tickets, tokens, host names, addresses, PINs or payloads.
- Instance administrators get aggregate counters (control connections, online and accepting devices, active and pending links, desktop bridges, link bytes) with the admin metrics.

### Upgrading

Older clients see no change. Newer clients on an older server hide the remote-access controls and still offer Background service and Auto start. The wire format is in [REMOTE-ACCESS-PROTOCOL.md](../protocol/REMOTE-ACCESS-PROTOCOL.md) and the routes are summarized in the [API contract](../protocol/API-CONTRACT.md#remote-access-v1).
