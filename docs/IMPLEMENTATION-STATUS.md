# Implementation and verification boundaries

[Install](install/server.en.md) · [中文安装](install/server.md) · [Cloud behavior](CLOUD-SHARING.md)

The table summarizes the current source. The dated verification results below cover the earlier cloud integration baseline. Check the capabilities of the deployed instance before using an optional feature.

| Area | Current boundary |
| --- | --- |
| SQLite Vault sync | Existing signed membership/device and encrypted-record/object protocol |
| Organizations and member Host sharing | Implemented; desired grants require owner-confirmed encrypted key delivery. Added 2026-12-22 (SQLite, `organizations_v2`): rename/delete, removing a Vault from an organization, activity log, administrator Organizations page and owner take-over, automatic key arrival |
| Temporary browser SSH/RDP | Implemented opt-in trusted gateway with schedule, slug, quotas, activity and revocation |
| [Credential visibility](CREDENTIAL-VISIBILITY.md) | Server routes, escrow storage, view log and audit implemented for SQLite (2026-11-13); escrow tables are covered by database encryption at rest and kept by backup/restore (server tests, 2026-11-14); the client (`apps/client`) shows the mode notices, deposits automatically, warns owners before sharing with an `admin_visible` account, and gives administrators the viewer and the database-encryption status (widget tests and a real-server end-to-end test on plaintext and SQLCipher databases, 2026-11-14); PostgreSQL closed |
| [Remote access between devices](REMOTE-ACCESS.md) | Added 2026-12 per the [design](REMOTE-ACCESS-DESIGN.md); off by default (`ATERMIUS_REMOTE_ACCESS_ENABLED`), SQLite only. Server routing, the end-to-end device handshake and authorization on the target, per-host Connection source, remote consoles/serial and session attach. The macOS/iOS-specific parts (login item, menu bar item, backup exclusion) and Android start at boot carry no device acceptance claim; browser RDP/VNC through a device needs the opt-in server desktop bridge |
| [Direct terminal collaboration](../protocol/TERMINAL-COLLABORATION.md) | SQLite clients use `terminal_join_v1` and `host_activity_v1` for host-approved joining and controller leases. Cross-device acceptance remains to be recorded. |
| [Workspace Agent](../workspace-agent/README.md) | Published SSH services, Debian workspaces, offline migration and instance administration. General egress assignment remains a [proposal](design/online-sandbox.md). |
| [Record purge](../protocol/RECORD-REDACTION-v1.md) | SQLite and PostgreSQL support explicit Owner purge and bounded Maintenance scans with per-delete opt-in. |
| PostgreSQL | Restricted sync-core and allowlisted routes, including [conditional replica restore](runbooks/postgres-maintenance.md). Cloud sharing, Server Sync and device remote access remain closed. |
| Database encryption at rest | SQLCipher for the SQLite database, WAL, backup snapshots and restore stages with an operator key outside the data volume; PostgreSQL relies on storage-level encryption ([runbook](runbooks/database-encryption.md)) |
| Server Relay | Both backends advertise `relay` when enabled with a public origin and `server_desktop` when guacd is also configured. A client requiring a missing capability reports the explicit Server source unavailable. A ticket still requires an active session and an allowed destination. |
| Native clients | Shared source in `apps/client/`. Track platform builds, signing and device acceptance separately. |
| Physical redirection/multiple monitors | [USB, camera, microphone, smart card, printer and multiple displays](REMOTE-DESKTOP.md) need separate checks with compatible hardware. |

## Platform acceptance

- The [Android Gradle release variant](../apps/client/android/app/build.gradle.kts) uses the debug key by default. The [daily workflow](../.github/workflows/daily-android.yml) separately [re-signs and checks](../.github/daily-build/recipe/android_sign.sh) the APK certificate and alignment. Record the actual artifact and signing result for each release.
- Device evidence is still needed for Android 14 and 15 start at boot, macOS login and menu bar items, and Apple backup exclusion. Record the OS, build, device or peripheral, steps and observed result separately. A skipped runner or missing device leaves that check unverified.

## Historical verification (2026-11-09 cloud integration)

The client and server repositories were separate at this baseline. The linked server CI run belongs to the archived repository.

- [Server source CI](https://github.com/aterm-project/server/actions/runs/42584697609) recorded 426 Rust cases passed, 0 failed and 114 PG-gated ignores.
- Client source CI at the same integration covered 37 focused cases per repository. Web additionally built its JS release and verified the real pinned nginx runtime.
- Separate local merged-client acceptance covered 134 unique cases, plus normal/guest startup browser checks.
- The isolated gateway suite passed 12 cases. The final merged guest browser ran an additional actual SSH gateway flow with no skips. RDP checks establish certificate pinning and rendered frames, not full interactive Windows GUI or all device/hardware behavior. VNC through the temporary gateway has no live acceptance claim.
- The full Flutter suite has disclosed historical failures. Focused checks and missing-fixture skips are not represented as a full-suite pass.

The gateway can decrypt login capsules and observe sessions. Losing its separate key requires owners to reseal old capsules. Member removal restricts server access immediately but cannot erase credentials or keys a recipient already learned. Operational procedures and PostgreSQL evidence remain scoped to their own [runbooks](README.md).
