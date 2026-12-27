//! Encrypted, versioned instance backup and fail-closed restore staging.
//!
//! The archive is deliberately a small framed format instead of tar/zip: it
//! has no archive-controlled paths and only accepts the fixed files below.
//!
//! The Web interruption tests locate GDB breakpoints in this file. Keep
//! `integration/web/admin_jobs.cjs` and `admin_restore_stage.cjs` in sync
//! with the manual backup key check and the archive reader's per-file sync.

// Retain the backup tracing target for operators using exact log filters.
const LOG_TARGET: &str = module_path!();

mod catalog;
mod files;
mod install;
mod pg_archive;
mod pg_migrations;
mod pg_restore;
mod pg_stage;
mod pg_tools;
mod policy;
mod restore;
mod schedule;
mod sqlite;
mod stage;
mod stage_files;
mod stage_store;

#[cfg(test)]
mod tests;

use std::{
    collections::HashSet,
    fs::File,
    io::{self, Read, Write},
    path::{Path, PathBuf},
};

use chacha20poly1305::{KeyInit, XChaCha20Poly1305, XNonce, aead::AeadInPlace};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

use crate::{
    ApiError, Config,
    database::{self, DatabaseKey},
    secure_file,
};

pub use install::install_configured_admin_restore_stage;
pub use pg_stage::{
    PgRestoreStageActivationResult, PgRestoreStageRollbackFenceResult, activate_pg_restore_stage,
    fence_pg_restore_stage_rollback,
};
pub use restore::{restore_instance_to_new_directory, restore_instance_with_runtime_policy_drift};
pub use sqlite::backup_instance;

pub(crate) use catalog::{
    ConfiguredBackupPaths, RestoreArchiveSource, configured_backup_paths,
    generated_archive_path_for_id, list_server_generated_restore_sources_with_settings,
    pg_backup_archive_bytes_for_status, prune_configured_admin_backups,
    server_generated_restore_source_exists, validate_backup_retention_configuration,
};
pub(crate) use files::open_and_hash_generated_archive;
pub(crate) use pg_archive::run_configured_pg_admin_backup;
pub(crate) use pg_migrations::PG_BACKUP_SCHEMA_VERSION;
pub(crate) use pg_restore::reset_postgres_auto_purge_after_restore;
pub(crate) use pg_stage::{PgRestoreStageDiscardGuard, prepare_pg_restore_stage_discard};
pub(crate) use pg_tools::postgres_admin_supported_actions;
pub(crate) use schedule::{
    SCHEDULED_BACKUP_POLL_SECONDS, backup_interval_seconds,
    recover_interrupted_scheduled_backup_runs, run_due_scheduled_backup,
    validate_backup_schedule_configuration,
};
pub(crate) use sqlite::remove_stale_backup_snapshots;
pub(crate) use stage::{
    backfill_admin_restore_stage_ready, discard_admin_restore_stage_files,
    reconcile_admin_restore_stage, run_configured_admin_restore_stage,
    validate_admin_restore_stage_for_discard,
};
pub(crate) use stage_files::remove_stale_offline_restore_stages;

use files::{
    create_private_file, create_private_temp_dir, ensure_path_outside_data_dir, hash_file,
    open_private_archive, open_regular_file,
};
use pg_archive::verify_postgres_archive_metadata;
use policy::{RuntimePolicySummary, runtime_policy_summary};
use sqlite::{
    current_migration_version, sqlite_schema_version, validate_archived_database_format,
    validate_sqlite_file,
};

const MAGIC: &[u8; 16] = b"ATERMIUS-BACKUP\0";
const FORMAT_VERSION: u16 = 1;
const CHUNK_BYTES: usize = 1024 * 1024;
const AEAD_TAG_BYTES: usize = 16;
const MAX_MANIFEST_BYTES: usize = 64 * 1024;
pub(crate) const MAX_BACKUP_ARCHIVE_BYTES: u64 = 1 << 40;
const MAX_FILE_BYTES: u64 = MAX_BACKUP_ARCHIVE_BYTES;

const MANIFEST_AAD: &[u8] = b"atermius/instance-backup/manifest/v1\0";
const FILE_AAD: &[u8] = b"atermius/instance-backup/chunk/v1\0";
const ALLOWED_FILES: [&str; 3] = [
    "auth-rate-limit.key",
    "database.sqlite",
    "instance-ed25519.key",
];
/// A SQLCipher instance archives its still-encrypted snapshot together with
/// the snapshot's raw database key. The key exists only inside the
/// authenticated, encrypted archive payload and in memory; it is never
/// extracted to disk.
const ENCRYPTED_SQLITE_FILES: [&str; 4] = [
    "auth-rate-limit.key",
    DATABASE_KEY_ARCHIVE_FILE,
    "database.sqlite",
    "instance-ed25519.key",
];
const DATABASE_KEY_ARCHIVE_FILE: &str = "database.key";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct BackupManifest {
    format_version: u16,
    app_version: String,
    created_at: String,
    database_engine: String,
    journal_mode: String,
    migration_version: i64,
    runtime_policy: RuntimePolicySummary,
    files: Vec<BackupFile>,
    /// Absent for plaintext SQLite snapshots (the legacy format, unchanged)
    /// and PostgreSQL archives; `sqlcipher4-raw-key-v1` when the snapshot is
    /// SQLCipher-encrypted and `database.key` carries its key.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    database_encryption: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct BackupFile {
    name: String,
    size: u64,
    sha256: String,
}

struct SourceFile {
    name: String,
    path: PathBuf,
    /// Archive input that must never be written to disk (the SQLCipher key).
    /// When present, `path` is unused.
    memory: Option<Zeroizing<Vec<u8>>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PgRestoreStageBinding {
    pub(crate) binding_id: String,
    pub(crate) target_fingerprint: String,
    pub(crate) target_database_oid: i64,
    pub(crate) target_database_name: String,
    pub(crate) schema: String,
    pub(crate) object_store_id: String,
    pub(crate) restored_objects: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RestoreResult {
    pub generation: String,
    pub accepted_runtime_policy_drift_fields: Vec<String>,
    /// Stale private stages of earlier interrupted offline restores that were
    /// removed from the target's parent directory before this restore.
    pub removed_stale_restore_stages: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackupVerification {
    pub migration_version: i64,
    pub file_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackupSummary {
    pub migration_version: i64,
    pub archive_bytes: u64,
    pub archive_sha256: String,
}

/// Creates a server-named encrypted archive for an admin job. The job ID is
/// unique and canonical, and neither it nor the generated path is returned to
/// the requester; operators discover archives through their configured dir.
/// Archive creation is the operation's success boundary. Sidecar metadata is
/// best effort after a valid archive exists: a sidecar I/O problem must not
/// turn an already-created archive into a reported backup failure that could
/// encourage an operator or client to retry and create another archive.
pub(crate) async fn run_configured_admin_backup(
    state: &crate::AppState,
    job_id: &str,
) -> Result<(), ApiError> {
    if state.pg_sync_only {
        return run_configured_pg_admin_backup(state, job_id).await;
    }
    #[cfg(test)]
    {
        run_configured_admin_backup_locked(state, job_id, None).await
    }
    #[cfg(not(test))]
    {
        run_configured_admin_backup_locked(state, job_id).await
    }
}

async fn run_configured_admin_backup_locked(
    state: &crate::AppState,
    job_id: &str,
    #[cfg(test)] after_outbox_registered: Option<std::sync::Arc<crate::recovery::TestPause>>,
) -> Result<(), ApiError> {
    // Keep the shared lock from before the pending outbox row is created until
    // its archive metadata is durable. The replication worker uses this same
    // lock while claiming work, so it cannot mistake an in-progress snapshot
    // for a permanently missing archive or claim the row between archive
    // publication and the outbox transition.
    let _operation_guard = match crate::acquire_instance_maintenance_lock(state).await {
        Ok(guard) => guard,
        Err(error) => {
            let _ = crate::backup_status::record_backup_failure(&state.config.data_dir);
            return Err(error);
        }
    };
    crate::backup_replication::register_archive_before_snapshot(state, job_id, "manual").await?;
    #[cfg(test)]
    if let Some(gate) = after_outbox_registered.as_ref() {
        gate.pause().await;
    }
    match run_configured_admin_backup_archive(state, job_id).await {
        Ok(summary) => {
            crate::backup_replication::archive_created(
                state,
                job_id,
                summary.archive_bytes,
                &summary.archive_sha256,
            )
            .await
        }
        Err(error) => {
            crate::backup_replication::archive_creation_failed(state, job_id).await?;
            Err(error)
        }
    }
}

async fn run_configured_admin_backup_archive(
    state: &crate::AppState,
    job_id: &str,
) -> Result<BackupSummary, ApiError> {
    if let Err(error) = configured_backup_paths(&state.config) {
        let _ = crate::backup_status::record_backup_failure(&state.config.data_dir);
        return Err(error);
    }
    // The caller holds the shared maintenance/backup lock for this entire
    // operation, including replication outbox metadata persistence.
    // Revalidate inside the lock because an operator may have replaced a key
    // or directory since job submission.
    let settings = match configured_backup_paths(&state.config) {
        Ok(settings) => settings,
        Err(error) => {
            let _ = crate::backup_status::record_backup_failure(&state.config.data_dir);
            return Err(error);
        }
    };
    let timestamp = chrono::Utc::now().format("%Y%m%dT%H%M%S%.3fZ").to_string();
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET archive_timestamp=? \
         WHERE job_id=? AND action='backup' AND status='running' \
           AND (archive_timestamp IS NULL OR archive_timestamp=?)",
    )
    .bind(&timestamp)
    .bind(job_id)
    .bind(&timestamp)
    .execute(&state.db)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "admin backup archive timestamp could not be recorded",
        ));
    }
    let archive_path = settings
        .archive_dir
        .join(format!("atermius-backup-{timestamp}-{job_id}.atb"));
    let database_url = format!(
        "sqlite://{}/atermius.db?mode=rwc",
        state.config.data_dir.display()
    );
    let result = backup_instance(
        &state.config,
        &database_url,
        &archive_path,
        &settings.key_file,
    )
    .await;
    match result {
        Ok(summary) => {
            if crate::backup_status::record_backup_success(
                &state.config.data_dir,
                summary.migration_version,
                summary.archive_bytes,
            )
            .is_err()
            {
                tracing::warn!(
                    job_id = %job_id,
                    "encrypted admin backup was created but backup status metadata could not be updated"
                );
            }
            Ok(summary)
        }
        Err(error) => {
            let _ = crate::backup_status::record_backup_failure(&state.config.data_dir);
            Err(error)
        }
    }
}

/// Authenticates and validates an archive without touching the active
/// instance, publishing a restore target, or running database migrations.
/// Extracted bytes live only in a private system-temporary directory that is
/// removed on success and on every error path.
pub async fn verify_instance_backup(
    data_dir: &Path,
    archive_path: &Path,
    backup_key_path: &Path,
) -> Result<BackupVerification, ApiError> {
    secure_file::secure_existing_data_dir(data_dir)?;
    ensure_path_outside_data_dir(data_dir, backup_key_path)?;
    ensure_path_outside_data_dir(data_dir, archive_path)?;

    let backup_key = Zeroizing::new(secure_file::read_private_key(backup_key_path)?);
    let archive = open_private_archive(archive_path).map_err(ApiError::internal)?;
    let temp_parent = std::env::temp_dir();
    ensure_path_outside_data_dir(
        data_dir,
        &temp_parent.join(".atermius-backup-verify-staging"),
    )?;
    let stage = create_private_temp_dir(&temp_parent, "atermius-backup-verify")?;
    let (manifest, archived_database_key) =
        read_encrypted_archive_with_database_key(archive, &backup_key, &stage.0)
            .map_err(ApiError::internal)?;

    for file_name in ["auth-rate-limit.key", "instance-ed25519.key"] {
        let _key = Zeroizing::new(secure_file::read_private_key(&stage.0.join(file_name))?);
    }
    if manifest.database_engine == "postgresql" {
        verify_postgres_archive_metadata(&manifest, &stage.0).await?;
        return Ok(BackupVerification {
            migration_version: manifest.migration_version,
            file_count: manifest.files.len(),
        });
    }
    if manifest.database_engine != "sqlite" {
        return Err(ApiError::bad_request(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "backup database engine is not supported by this server",
        ));
    }
    if manifest.migration_version > current_migration_version() {
        return Err(ApiError::bad_request(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "backup schema is newer than this server",
        ));
    }
    let database = stage.0.join("atermius.db");
    validate_archived_database_format(&database, archived_database_key.as_ref())?;
    validate_sqlite_file(&database, archived_database_key.as_ref()).await?;
    if sqlite_schema_version(&database, archived_database_key.as_ref()).await?
        != manifest.migration_version
    {
        return Err(ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "backup migration version does not match its database",
        ));
    }

    Ok(BackupVerification {
        migration_version: manifest.migration_version,
        file_count: manifest.files.len(),
    })
}

fn build_manifest(
    files: &[SourceFile],
    migration_version: i64,
    config: &Config,
) -> Result<BackupManifest, ApiError> {
    let mut entries = Vec::with_capacity(files.len());
    for file in files {
        let (size, sha256) = match file.memory.as_ref() {
            Some(bytes) => (
                bytes.len() as u64,
                hex::encode(Sha256::digest(bytes.as_slice())),
            ),
            None => hash_file(&file.path).map_err(ApiError::internal)?,
        };
        entries.push(BackupFile {
            name: file.name.to_owned(),
            size,
            sha256,
        });
    }
    Ok(BackupManifest {
        format_version: FORMAT_VERSION,
        app_version: atermius_workspace_admin::APP_VERSION.to_owned(),
        created_at: chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
        database_engine: "sqlite".to_owned(),
        journal_mode: "wal".to_owned(),
        migration_version,
        runtime_policy: runtime_policy_summary(config),
        files: entries,
        database_encryption: None,
    })
}

fn build_postgres_manifest(
    files: &[SourceFile],
    migration_version: i64,
    config: &Config,
) -> Result<BackupManifest, ApiError> {
    let mut manifest = build_manifest(files, migration_version, config)?;
    manifest.database_engine = "postgresql".to_owned();
    manifest.journal_mode = "consistent-snapshot".to_owned();
    Ok(manifest)
}

fn write_encrypted_archive(
    output: &mut impl Write,
    key: &[u8; 32],
    manifest: &BackupManifest,
    files: &[SourceFile],
) -> io::Result<()> {
    let manifest_bytes = Zeroizing::new(serde_jcs::to_vec(manifest).map_err(invalid_data)?);
    if manifest_bytes.len() > MAX_MANIFEST_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "backup manifest too large",
        ));
    }
    validate_manifest(manifest).map_err(invalid_data)?;
    let manifest_hash: [u8; 32] = Sha256::digest(&manifest_bytes).into();
    let mut nonce_prefix = [0_u8; 16];
    rand::thread_rng().fill_bytes(&mut nonce_prefix);
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(invalid_data)?;
    let mut encrypted_manifest = Zeroizing::new(manifest_bytes.to_vec());
    let manifest_nonce = nonce(&nonce_prefix, 0);
    cipher
        .encrypt_in_place(
            XNonce::from_slice(&manifest_nonce),
            MANIFEST_AAD,
            &mut *encrypted_manifest,
        )
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "backup encryption failed"))?;

    output.write_all(MAGIC)?;
    output.write_all(&FORMAT_VERSION.to_be_bytes())?;
    output.write_all(&nonce_prefix)?;
    let manifest_len = u32::try_from(encrypted_manifest.len())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "manifest length overflow"))?;
    output.write_all(&manifest_len.to_be_bytes())?;
    output.write_all(&encrypted_manifest)?;

    let mut sequence = 1_u64;
    for (file_index, source) in files.iter().enumerate() {
        let mut input: Box<dyn Read + '_> = match source.memory.as_ref() {
            Some(bytes) => Box::new(io::Cursor::new(bytes.as_slice())),
            None => Box::new(open_regular_file(&source.path, false)?),
        };
        let file_size = manifest.files[file_index].size;
        let mut remaining = file_size;
        let mut chunk_index = 0_u64;
        while remaining > 0 {
            let chunk_len = remaining.min(CHUNK_BYTES as u64) as usize;
            let mut bytes = Zeroizing::new(vec![0_u8; chunk_len]);
            input.read_exact(&mut bytes)?;
            let aad = file_aad(
                &manifest_hash,
                file_index as u32,
                chunk_index,
                chunk_len as u32,
            );
            let chunk_nonce = nonce(&nonce_prefix, sequence);
            cipher
                .encrypt_in_place(XNonce::from_slice(&chunk_nonce), &aad, &mut *bytes)
                .map_err(|_| {
                    io::Error::new(io::ErrorKind::InvalidData, "backup encryption failed")
                })?;
            output.write_all(&bytes)?;
            sequence = sequence.checked_add(1).ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "too many backup chunks")
            })?;
            chunk_index += 1;
            remaining -= chunk_len as u64;
        }
        let mut extra = [0_u8; 1];
        if input.read(&mut extra)? != 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "backup source changed while being archived",
            ));
        }
    }
    Ok(())
}

fn read_encrypted_archive(
    input: File,
    key: &[u8; 32],
    stage_dir: &Path,
) -> io::Result<BackupManifest> {
    read_encrypted_archive_with_database_key(input, key, stage_dir).map(|(manifest, _)| manifest)
}

/// Authenticates and extracts an archive. A SQLCipher snapshot's archived
/// database key is returned in memory and never written into `stage_dir`
/// (which becomes a data directory on restore).
fn read_encrypted_archive_with_database_key(
    mut input: File,
    key: &[u8; 32],
    stage_dir: &Path,
) -> io::Result<(BackupManifest, Option<DatabaseKey>)> {
    let metadata = input.metadata()?;
    let mut magic = [0_u8; 16];
    input.read_exact(&mut magic)?;
    if &magic != MAGIC {
        return Err(invalid_data("unknown instance backup format"));
    }
    let version = read_u16(&mut input)?;
    if version != FORMAT_VERSION {
        return Err(invalid_data("unsupported instance backup format version"));
    }
    let mut nonce_prefix = [0_u8; 16];
    input.read_exact(&mut nonce_prefix)?;
    let manifest_cipher_len = read_u32(&mut input)? as usize;
    if !(AEAD_TAG_BYTES..=MAX_MANIFEST_BYTES + AEAD_TAG_BYTES).contains(&manifest_cipher_len) {
        return Err(invalid_data("invalid backup manifest length"));
    }
    let mut encrypted_manifest = Zeroizing::new(vec![0_u8; manifest_cipher_len]);
    input.read_exact(&mut encrypted_manifest)?;
    let cipher = XChaCha20Poly1305::new_from_slice(key).map_err(invalid_data)?;
    let manifest_nonce = nonce(&nonce_prefix, 0);
    cipher
        .decrypt_in_place(
            XNonce::from_slice(&manifest_nonce),
            MANIFEST_AAD,
            &mut *encrypted_manifest,
        )
        .map_err(|_| invalid_data("backup key or manifest authentication is invalid"))?;
    let manifest: BackupManifest = serde_json::from_slice(&encrypted_manifest)
        .map_err(|_| invalid_data("backup manifest is invalid"))?;
    let canonical_manifest = serde_jcs::to_vec(&manifest).map_err(invalid_data)?;
    if canonical_manifest.as_slice() != encrypted_manifest.as_slice() {
        return Err(invalid_data("backup manifest is not canonical JCS"));
    }
    validate_manifest(&manifest)?;
    let expected_len = archive_length(&manifest, manifest_cipher_len)?;
    if metadata.len() != expected_len {
        return Err(invalid_data(
            "backup archive is truncated or has trailing bytes",
        ));
    }
    let manifest_hash: [u8; 32] = Sha256::digest(&encrypted_manifest).into();

    let mut sequence = 1_u64;
    let mut database_key = None;
    for (file_index, entry) in manifest.files.iter().enumerate() {
        // validate_manifest bounded the key entry to exactly 32 bytes, so the
        // preallocated buffer never reallocates (no stray key copies).
        let mut key_buffer = Zeroizing::new(Vec::with_capacity(32));
        let mut file_output = None;
        if entry.name != DATABASE_KEY_ARCHIVE_FILE {
            let output_path = stage_dir.join(target_file_name(&entry.name)?);
            file_output = Some(create_private_file(&output_path)?);
        }
        let output: &mut dyn Write = match file_output.as_mut() {
            Some(file) => file,
            None => &mut *key_buffer,
        };
        let mut remaining = entry.size;
        let mut chunk_index = 0_u64;
        let mut hasher = Sha256::new();
        while remaining > 0 {
            let chunk_len = remaining.min(CHUNK_BYTES as u64) as usize;
            let mut bytes = Zeroizing::new(vec![0_u8; chunk_len + AEAD_TAG_BYTES]);
            input.read_exact(&mut bytes)?;
            let aad = file_aad(
                &manifest_hash,
                file_index as u32,
                chunk_index,
                chunk_len as u32,
            );
            let chunk_nonce = nonce(&nonce_prefix, sequence);
            cipher
                .decrypt_in_place(XNonce::from_slice(&chunk_nonce), &aad, &mut *bytes)
                .map_err(|_| invalid_data("backup file authentication failed"))?;
            if bytes.len() != chunk_len {
                return Err(invalid_data("backup chunk has an invalid length"));
            }
            output.write_all(&bytes)?;
            hasher.update(&bytes);
            sequence = sequence
                .checked_add(1)
                .ok_or_else(|| invalid_data("too many backup chunks"))?;
            chunk_index += 1;
            remaining -= chunk_len as u64;
        }
        output.flush()?;
        if hex::encode(hasher.finalize()) != entry.sha256 {
            return Err(invalid_data("backup file SHA-256 does not match manifest"));
        }
        match file_output {
            Some(file) => file.sync_all()?,
            None => {
                database_key = Some(
                    DatabaseKey::from_slice(&key_buffer)
                        .map_err(|_| invalid_data("archived database key is invalid"))?,
                );
            }
        }
    }
    let mut trailing = [0_u8; 1];
    if input.read(&mut trailing)? != 0 {
        return Err(invalid_data("backup archive has trailing data"));
    }
    Ok((manifest, database_key))
}

fn validate_manifest(manifest: &BackupManifest) -> io::Result<()> {
    if manifest.format_version != FORMAT_VERSION || manifest.migration_version < 0 {
        return Err(invalid_data("unsupported backup manifest metadata"));
    }
    let names = manifest
        .files
        .iter()
        .map(|entry| entry.name.as_str())
        .collect::<Vec<_>>();
    match (
        manifest.database_engine.as_str(),
        manifest.journal_mode.as_str(),
    ) {
        ("sqlite", "wal") if manifest.database_encryption.is_none() && names == ALLOWED_FILES => {}
        ("sqlite", "wal")
            if manifest.database_encryption.as_deref()
                == Some(database::SQLCIPHER_RAW_KEY_SCHEME)
                && names == ENCRYPTED_SQLITE_FILES =>
        {
            if manifest
                .files
                .iter()
                .any(|entry| entry.name == DATABASE_KEY_ARCHIVE_FILE && entry.size != 32)
            {
                return Err(invalid_data("backup database key metadata is invalid"));
            }
        }
        ("postgresql", "consistent-snapshot") if manifest.database_encryption.is_none() => {
            let required = [
                "auth-rate-limit.key",
                "postgres-metadata.json",
                "postgres.dump",
                "instance-ed25519.key",
            ];
            if required.iter().any(|name| !names.contains(name))
                || names
                    .iter()
                    .any(|name| !required.contains(name) && !is_pg_object_archive_name(name))
                || names
                    .iter()
                    .filter(|name| is_pg_object_archive_name(name))
                    .count()
                    != names.len().saturating_sub(required.len())
            {
                return Err(invalid_data("backup contains missing or unknown files"));
            }
            let objects = names
                .iter()
                .filter(|name| is_pg_object_archive_name(name))
                .copied()
                .collect::<Vec<_>>();
            if objects.windows(2).any(|pair| pair[0] >= pair[1]) {
                return Err(invalid_data(
                    "backup object files are not canonically ordered",
                ));
            }
        }
        _ => return Err(invalid_data("unsupported backup manifest metadata")),
    }
    let unique_names = names.iter().copied().collect::<HashSet<_>>();
    if unique_names.len() != names.len() {
        return Err(invalid_data("backup contains duplicate files"));
    }
    let mut total = 0_u64;
    for entry in &manifest.files {
        if entry.size > MAX_FILE_BYTES
            || entry.sha256.len() != 64
            || !entry
                .sha256
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        {
            return Err(invalid_data("backup file metadata is invalid"));
        }
        total = total
            .checked_add(entry.size)
            .ok_or_else(|| invalid_data("backup size overflow"))?;
    }
    if total > MAX_FILE_BYTES {
        return Err(invalid_data("backup is larger than the supported maximum"));
    }
    Ok(())
}

fn is_pg_object_archive_name(name: &str) -> bool {
    let Some(index) = name
        .strip_prefix("object-")
        .and_then(|name| name.strip_suffix(".blob"))
    else {
        return false;
    };
    index.len() == 8 && index.bytes().all(|byte| byte.is_ascii_digit())
}

fn archive_length(manifest: &BackupManifest, encrypted_manifest_len: usize) -> io::Result<u64> {
    let mut length = (MAGIC.len() + 2 + 16 + 4 + encrypted_manifest_len) as u64;
    for entry in &manifest.files {
        let chunks = entry.size.div_ceil(CHUNK_BYTES as u64);
        length = length
            .checked_add(entry.size)
            .and_then(|value| value.checked_add(chunks * AEAD_TAG_BYTES as u64))
            .ok_or_else(|| invalid_data("backup size overflow"))?;
    }
    Ok(length)
}

fn file_aad(manifest_hash: &[u8; 32], file_index: u32, chunk_index: u64, size: u32) -> Vec<u8> {
    let mut aad = Vec::with_capacity(FILE_AAD.len() + 32 + 4 + 8 + 4);
    aad.extend_from_slice(FILE_AAD);
    aad.extend_from_slice(manifest_hash);
    aad.extend_from_slice(&file_index.to_be_bytes());
    aad.extend_from_slice(&chunk_index.to_be_bytes());
    aad.extend_from_slice(&size.to_be_bytes());
    aad
}

fn nonce(prefix: &[u8; 16], sequence: u64) -> [u8; 24] {
    let mut nonce = [0_u8; 24];
    nonce[..16].copy_from_slice(prefix);
    nonce[16..].copy_from_slice(&sequence.to_be_bytes());
    nonce
}

fn target_file_name(name: &str) -> io::Result<&str> {
    match name {
        "auth-rate-limit.key" => Ok("auth-rate-limit.key"),
        "database.sqlite" => Ok("atermius.db"),
        "instance-ed25519.key" => Ok("instance-ed25519.key"),
        "postgres-metadata.json" | "postgres.dump" => Ok(name),
        _ if is_pg_object_archive_name(name) => Ok(name),
        _ => Err(invalid_data("unknown backup file")),
    }
}

fn read_u16(input: &mut impl Read) -> io::Result<u16> {
    let mut bytes = [0; 2];
    input.read_exact(&mut bytes)?;
    Ok(u16::from_be_bytes(bytes))
}

fn read_u32(input: &mut impl Read) -> io::Result<u32> {
    let mut bytes = [0; 4];
    input.read_exact(&mut bytes)?;
    Ok(u32::from_be_bytes(bytes))
}

fn invalid_data(message: impl std::fmt::Display) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message.to_string())
}
