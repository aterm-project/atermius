# PostgreSQL bounded retention maintenance

> **Historical schedule acceptance.** Migration 0026 introduced the schedule and the
> scheduling fields in the shared instance-admin job ledger. The dual-node HTTP acceptance passed on a
> disposable PostgreSQL 17 cluster. A full schema-25 encrypted archive restore
> was not part of that schedule acceptance.

**Batch-boundary verification (2026-10-10):** two focused acceptance tests
passed against disposable PostgreSQL 17.11. They verified that one maintenance
pass removes at most 500 expired change events and processes at most eight
expired snapshots per Vault, and that presence cleanup removes at most 10,000
expired leases and 10,000 obsolete heartbeat-gate rows per pass. The harness
also verified fixture process shutdown and exact temporary-root cleanup. This
does not cover PG Settings Chromium or establish general PostgreSQL parity.

This procedure runs one bounded retention pass for the restricted PostgreSQL
runtime. It is safe to run while service nodes are online. SQLite remains the
default backend; select PostgreSQL explicitly and use the same deployment
configuration, secrets, service account, and local `ATERMIUS_DATA_DIR` used by
the running server.

## When to run it

Each PostgreSQL node starts an hourly maintenance worker. The interval's first
tick runs immediately after startup; later ticks run every hour. The worker and
the operator command use the same bounded pass, so the command is useful for
draining an accumulated backlog or retrying after a transient database error.
Repeated and concurrent passes are safe. A single pass may leave due work for
the next worker tick or operator run.

The maintenance process takes the database-scoped shared runtime advisory
lock. This allows it to coexist with serving nodes and prevents an offline
operation from starting during a pass. MFA key rotation needs the exclusive
lock and a database with no other client connections, so stop nodes and
workers and follow [the MFA key rotation runbook](mfa-seed-key-rotation.md)
before rotating that key.

## Run one pass

For a running Compose service named `server`, run this from the deployment's
Compose project with the same environment file and overlays used to start it.
The example assumes that service is already configured for PostgreSQL; this
repository's default Compose file is SQLite-only and does not provision or
configure a PostgreSQL database:

```sh
docker compose --env-file deploy/.env \
  -f deploy/compose.yaml \
  exec server /usr/local/bin/atermius-server maintenance
```

For another deployment, invoke `atermius-server maintenance` as the service
user with the service's normal environment and secret mounts. In particular,
keep `ATERMIUS_SYNC_BACKEND=postgres`, the shared PG URL/schema, the runtime key
file settings, and the local SQLite `ATERMIUS_DATABASE_URL` configuration
unchanged. Do not put database credentials or key material in command-line
arguments. The command prints `Maintenance completed.` and exits zero on
success; a failed configuration or database operation exits nonzero. The
command accepts no additional arguments; unsupported arguments fail before the
runtime opens either database. It does not print row counts or secret values.

An allowlisted instance administrator can also start this same bounded pass
from Settings with **Run maintenance now**. In PostgreSQL mode the API stores a
durable job in the shared migration-0022 ledger; every node can observe it, and
one worker claims it with a database-clock lease. Request replay by the same
administrator and device returns the original job. Only one maintenance job
can be queued or running across the instance. The UI shows the fixed result and
does not expose internal errors. Settings, the CLI and the hourly worker
all call `run_maintenance`, including its opted-in record purge scan.

## Backup and restore capabilities

Check `GET /api/v1/admin/jobs` on the serving node. Once the shared schema
is ready, `backup_status`, `backup_replication` and `backup_schedule` expose
status even without an S3 provider. A status row alone cannot establish that
an archive is present or restorable.

| Action | Additional requirements |
| --- | --- |
| `backup` | Private archive directory and encryption key, with `pg_dump` at least as new as the server and `pg_restore` at least as new as `pg_dump` by major version. |
| `restore` | Backup prerequisites, a dedicated application schema and `ATERMIUS_PG_RESTORE_TARGET_URL` pointing to a distinct, reachable, empty database. |
| `restore_replica` | Restore prerequisites plus configured S3 replication. Only successful replicas matching the exact successful backup job can be selected. |
| `restore_stage_discard` | Configured target URL and private staging directory. Discard checks the requesting administrator and stage binding independently of the backup key and dump tools. |

Local and replica restores prepare a separate database and staged object
files. Activation is a separate offline operation. See the [backup and
restore runbook](instance-backup-restore.md) for source validation, discard
and the scope of earlier S3-compatible fixture checks.

## Scheduled backups

An allowlisted administrator uses
`GET /api/v1/admin/backup-schedule` and `PUT /api/v1/admin/backup-schedule`
with `interval_hours` from 1 to 720 or `null` to disable. Each PG node polls
shared due state every 30 seconds using the PostgreSQL clock. A short
transaction locks the schedule row, claims one due slot, creates a scheduled
backup in the shared `instance_admin_jobs` ledger and advances the
next due time atomically. Missed intervals coalesce to the next future due
time. The ledger's unique queued/running-job fence serializes scheduled work
against manual backup, restore and maintenance across nodes; if another job
owns the slot, the schedule remains due. Restart recovery marks unfinished
scheduled work interrupted and never replays it. Schedule changes are audited
with the real administrator actor; run lifecycle records use an explicit
scheduler/system origin, never a fabricated administrator. The schedule
capability requires schema/API readiness. Enabling also requires every node
that can claim the job to share the private archive directory, 32-byte backup
key, PostgreSQL schema and external object store, with compatible
`pg_dump`/`pg_restore` tools. When backup storage or key is missing, GET still
returns the schedule state and PUT enable fails with `BACKUP_NOT_CONFIGURED`.

Apply all PostgreSQL migrations through `0045_cli_device_access.sql` before
starting the current runtime. Follow the [upgrade procedure](postgres-runtime-upgrade.md)
for ordering and concurrent-index recovery. The command does not apply
PostgreSQL migrations or fall back to SQLite for retention work. Startup
still opens and migrates the node-local SQLite application database.

## What one pass removes

The [automatic purge scan](../../protocol/RECORD-REDACTION-v1.md) visits
up to 32 Vaults and four candidates per Vault. Each delete starts opted out.
The Vault Owner must authorize that exact tombstone. The purge transaction
rechecks consent, the current delete revision and sequence, its stored
`restore_until` (set using `ATERMIUS_RECORD_RESTORE_RETENTION_DAYS`, default
30 days), verified v1 reports for every active member device including offline
devices, conflicts and reference ownership. Expiry alone leaves the record
reserved. Purge invalidates old snapshots and scrubs payloads while retaining
the signed proof. Object GC separately checks the grace period, references
and pins. Earlier backups may still contain the data. Restoring a backup
disables automatic purge consent.

History retention uses the configured `ATERMIUS_HISTORY_RETENTION_DAYS`
cutoff (default 90 days, valid range 1–3650). It advances only a contiguous
expired prefix of each Vault's ordered event stream. At most 32 Vault counters
with due work are claimed per pass, and at most 500 events are examined per
Vault. The counter floor update and deletion of that exact prefix commit in
the same transaction. A recent or missing event at the floor stops compaction;
later events are not skipped. Idle Vaults do not consume the due-work batch.

Per-record history is bounded by the instance sync policy (migration `0042`;
deployment default `ATERMIUS_RECORD_HISTORY_LIMIT`, 20 when unset, valid range
2–1000). A pass examines at most 5,000 records that hold more revisions than
the limit, prunes at most 500 of them, and removes at most 256 revisions per
record. It skips a Vault whose row is locked by another writer, redacted
records, current heads, and bases of unresolved conflicts. Objects left
without a reference get the normal `ATERMIUS_OBJECT_GC_GRACE_SECONDS` deadline.

Expired snapshots are first changed to an empty manifest with format
`expired`. A pass claims at most eight snapshots per claimed Vault and deletes
at most 1,000 snapshot child rows across the entire pass. It keeps the parent
snapshot row as a tombstone. Snapshot reads use the PostgreSQL clock and return
`410 SNAPSHOT_EXPIRED` as soon as the snapshot expires, including while child
rows are being removed and after cleanup completes. Do not delete these parent
rows as a manual cleanup step.

Authentication rate-limit cleanup deletes at most 1,000 expired buckets per
pass. A metadata row lock serializes cleanup with bucket writes, and the
existing database trigger keeps the global bucket count in sync.

Notification-ticket cleanup deletes at most 1,000 rows per pass, and only
after their creation time is at least 60 seconds old according to PostgreSQL.
Tickets remain part of per-user and per-session issuance limits for that full
minute, even though an unconsumed ticket can authenticate a WebSocket for only
30 seconds. This preserves the rate-limit window while bounding cleanup work.

Presence maintenance deletes at most 10,000 expired or no-longer-authorized
Vault leases and 10,000 obsolete heartbeat-gate rows per pass. Presence reads
filter expired leases immediately using PostgreSQL time, so a cleanup backlog
cannot make an offline device appear online. The 90-second lease TTL and
five-second heartbeat gate are shared across service nodes.

All cutoffs use PostgreSQL time. Row locks and `SKIP LOCKED` coordinate
multiple nodes and operator runs. History/snapshot cleanup and rate-limit
cleanup commit in separate transactions; a failure rolls back the affected
subsystem's batch and can be retried by a later pass.

## Troubleshooting

- If the command exits nonzero, check the service's sanitized application
  logs and PostgreSQL availability, schema, and permissions. Do not advance
  `minimum_available_seq`, delete snapshot parents, or edit bucket counts by
  hand.
- A pass reports no counts. To drain a large backlog sooner, run it again;
  each invocation remains bounded.
- If a snapshot has expired, clients should create a new snapshot and preserve
  their local outbox according to the sync recovery flow. The server retains
  the expired parent so all nodes return the same `410` response.
- This pass covers opted-in record purge, revision limits, sync-event retention, expired
  snapshot payloads, expired notification tickets, authentication rate-limit
  buckets, and presence leases. It does not establish general PostgreSQL/HA
  parity or replace account/Vault deletion, object-store, backup, or restore
  workers. Account and Vault deletion deadlines and retention cutoffs are
  rechecked against PostgreSQL time in their own lifecycle paths.

The supported boundaries and current source-check scope are recorded in
[implementation status](../IMPLEMENTATION-STATUS.md). Follow the dated evidence
in this runbook for its specific PostgreSQL slice; it is not a general PG parity claim.
