//! Capture a PostgreSQL snapshot with pinned objects and verify the resulting archive metadata.

use std::{
    collections::{HashMap, HashSet},
    fs,
    path::Path,
    process::Stdio,
};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{PgPool, Postgres, Transaction};
use zeroize::Zeroizing;

use crate::{ApiError, secure_file};

use super::catalog::is_canonical_uuid;
use super::files::{
    create_private_archive_temp, create_private_temp_dir, set_private_file_mode, sync_parent,
    write_private_file,
};
use super::pg_migrations::supported_pg_archive_schema_version;
use super::pg_tools::{
    pg_tool_major, run_pg_tool_version, valid_pg_schema_identifier, validate_pg_dump,
    write_pg_service_config,
};
use super::{
    BackupManifest, BackupSummary, ConfiguredBackupPaths, MAX_BACKUP_ARCHIVE_BYTES,
    MAX_MANIFEST_BYTES, PG_BACKUP_SCHEMA_VERSION, SourceFile, build_postgres_manifest,
    configured_backup_paths, is_pg_object_archive_name, open_and_hash_generated_archive,
    write_encrypted_archive,
};

const PG_BACKUP_PIN_LEASE_SECONDS: i64 = 60 * 60;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct PgArchiveObject {
    pub(super) vault_id: String,
    pub(super) object_id: String,
    pub(super) storage_backend: String,
    pub(super) storage_key: String,
    pub(super) storage_store_id: String,
    pub(super) size: i64,
    pub(super) sha256: String,
    pub(super) archive_file: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct PgArchiveMetadata {
    pub(super) format_version: u16,
    pub(super) schema: String,
    pub(super) pg_dump_version: String,
    pub(super) server_version_num: i32,
    pub(super) object_store_id: String,
    pub(super) objects: Vec<PgArchiveObject>,
}

struct PgBackupPinCleanup {
    repository: crate::pg_objects::PgObjectRepository,
    backup_id: String,
    released: bool,
}

impl PgBackupPinCleanup {
    async fn release(mut self) -> Result<(), ApiError> {
        self.repository.release_backup_pins(&self.backup_id).await?;
        self.released = true;
        Ok(())
    }
}

impl Drop for PgBackupPinCleanup {
    fn drop(&mut self) {
        if self.released {
            return;
        }
        let repository = self.repository.clone();
        let backup_id = self.backup_id.clone();
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            runtime.spawn(async move {
                if repository.release_backup_pins(&backup_id).await.is_err() {
                    tracing::warn!(target: crate::backup::LOG_TARGET, "PostgreSQL backup pin cleanup deferred until lease expiry");
                }
            });
        }
    }
}

pub(super) async fn verify_postgres_archive_metadata(
    manifest: &BackupManifest,
    stage_dir: &Path,
) -> Result<(), ApiError> {
    if !supported_pg_archive_schema_version(manifest.migration_version) {
        return Err(ApiError::bad_request(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "PostgreSQL backup schema is not supported by this server",
        ));
    }
    let metadata_path = stage_dir.join("postgres-metadata.json");
    let metadata_bytes = fs::read(&metadata_path).map_err(ApiError::internal)?;
    if metadata_bytes.len() > MAX_MANIFEST_BYTES {
        return Err(ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup metadata is too large",
        ));
    }
    let metadata: PgArchiveMetadata = serde_json::from_slice(&metadata_bytes).map_err(|_| {
        ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup metadata is invalid",
        )
    })?;
    let canonical = serde_jcs::to_vec(&metadata).map_err(ApiError::internal)?;
    if canonical.as_slice() != metadata_bytes.as_slice()
        || metadata.format_version != 1
        || !valid_pg_schema_identifier(&metadata.schema)
        || metadata.object_store_id.is_empty()
        || metadata.object_store_id.len() > 512
        || metadata.object_store_id.contains(['\n', '\r', '\0'])
        || metadata.server_version_num <= 0
        || pg_tool_major(&metadata.pg_dump_version).is_err()
    {
        return Err(ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup metadata is invalid",
        ));
    }
    let archive_files = manifest
        .files
        .iter()
        .map(|entry| (entry.name.as_str(), entry))
        .collect::<HashMap<_, _>>();
    let mut object_ids = HashSet::new();
    for (index, object) in metadata.objects.iter().enumerate() {
        let expected_name = format!("object-{index:08}.blob");
        if object.archive_file != expected_name
            || !object_ids.insert((object.vault_id.as_str(), object.object_id.as_str()))
            || !matches!(object.storage_backend.as_str(), "s3" | "filesystem")
            || object.storage_key.is_empty()
            || object.storage_store_id != metadata.object_store_id
            || object.size <= 0
            || object.sha256.len() != 64
            || !object
                .sha256
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        {
            return Err(ApiError::bad_request(
                "BACKUP_MANIFEST_INVALID",
                "PostgreSQL object manifest is invalid",
            ));
        }
        let Some(file) = archive_files.get(object.archive_file.as_str()) else {
            return Err(ApiError::bad_request(
                "BACKUP_MANIFEST_INVALID",
                "PostgreSQL object is missing from the archive",
            ));
        };
        if file.size != object.size as u64 || file.sha256 != object.sha256 {
            return Err(ApiError::bad_request(
                "BACKUP_MANIFEST_INVALID",
                "PostgreSQL object integrity metadata does not match",
            ));
        }
    }
    let object_file_count = manifest
        .files
        .iter()
        .filter(|file| is_pg_object_archive_name(&file.name))
        .count();
    if object_file_count != metadata.objects.len() {
        return Err(ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL object count does not match the archive",
        ));
    }
    let dump_path = stage_dir.join("postgres.dump");
    validate_pg_dump(&dump_path).await?;
    let restore_version = run_pg_tool_version("pg_restore").await?;
    if pg_tool_major(&restore_version)? < pg_tool_major(&metadata.pg_dump_version)? {
        return Err(ApiError::bad_request(
            "BACKUP_TOOL_UNSUPPORTED",
            "installed PostgreSQL restore tools are older than the archive format",
        ));
    }
    Ok(())
}

/// Creates an encrypted, consistent PostgreSQL instance archive. Unlike the
/// SQLite path, the database snapshot is a `pg_dump` exported snapshot and
/// external object bytes are copied only while their catalogue keys are
/// protected by the shared PG backup-pin table.
pub(crate) async fn run_configured_pg_admin_backup(
    state: &crate::AppState,
    job_id: &str,
) -> Result<(), ApiError> {
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL backup runtime is unavailable"))?;
    let runtime = crate::pg_sync_runtime::PgSyncRuntimeConfig::from_env()?
        .ok_or_else(|| ApiError::internal("PostgreSQL backup runtime is unavailable"))?;
    let settings = configured_backup_paths(&state.config)?;
    let pg_objects = state
        .pg_objects
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL object repository is unavailable"))?;
    if !is_canonical_uuid(job_id) {
        return Err(ApiError::internal("PostgreSQL backup job ID is invalid"));
    }

    let (request_origin, scheduled_for): (String, Option<chrono::DateTime<chrono::Utc>>) =
        sqlx::query_as(
            "SELECT request_origin,scheduled_for FROM instance_admin_jobs \
             WHERE job_id=$1 AND action='backup' AND status='running'",
        )
        .bind(job_id)
        .fetch_optional(pool)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(|| ApiError::internal("PostgreSQL backup job is unavailable"))?;
    if !matches!(request_origin.as_str(), "manual" | "scheduled") {
        return Err(ApiError::internal(
            "PostgreSQL backup job origin is invalid",
        ));
    }
    let replication_repository = crate::backup_replication::replication_requested(&state.config)
        .then(|| crate::pg_backup_replication::PgBackupReplicationRepository::new(pool.clone()));
    let timestamp = scheduled_for
        .unwrap_or_else(chrono::Utc::now)
        .format("%Y%m%dT%H%M%S%.3fZ")
        .to_string();
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET archive_id=$1,archive_timestamp=$2 \
         WHERE job_id=$1 AND action='backup' AND status='running' \
           AND (archive_timestamp IS NULL OR archive_timestamp=$2) \
           AND (archive_id IS NULL OR archive_id=$1)",
    )
    .bind(job_id)
    .bind(&timestamp)
    .execute(pool)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "PostgreSQL backup archive timestamp could not be recorded",
        ));
    }

    let archive_path = settings
        .archive_dir
        .join(format!("atermius-backup-{timestamp}-{job_id}.atb"));
    if archive_path.exists() {
        return Err(ApiError::conflict(
            "BACKUP_ARCHIVE_EXISTS",
            "a server backup with this job ID already exists",
        ));
    }
    if let Some(repository) = &replication_repository {
        repository
            .register_archive_before_snapshot(job_id, &request_origin)
            .await?;
    }
    let result = create_postgres_instance_backup(
        state,
        pool,
        pg_objects,
        &runtime,
        &settings,
        job_id,
        &archive_path,
    )
    .await;
    match result {
        Ok(summary) => {
            let recorded = sqlx::query(
                "UPDATE instance_admin_jobs SET archive_sha256=$2,archive_bytes=$3 \
                 WHERE job_id=$1 AND action='backup' AND status='running' \
                   AND archive_id=$1 AND archive_timestamp=$4 \
                   AND (archive_sha256 IS NULL OR archive_sha256=$2) \
                   AND (archive_bytes IS NULL OR archive_bytes=$3)",
            )
            .bind(job_id)
            .bind(&summary.archive_sha256)
            .bind(i64::try_from(summary.archive_bytes).map_err(ApiError::internal)?)
            .bind(&timestamp)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
            if recorded.rows_affected() != 1 {
                return Err(ApiError::internal(
                    "PostgreSQL backup digest could not be recorded",
                ));
            }
            if let Some(repository) = &replication_repository {
                if let Err(error) = repository
                    .archive_created(job_id, summary.archive_bytes, &summary.archive_sha256)
                    .await
                {
                    // The local encrypted archive is already complete. Leave
                    // the pre-snapshot outbox row visible for reconciliation
                    // rather than reporting a failed backup and inviting a
                    // duplicate retry for an archive that already exists.
                    tracing::error!(
                        target: crate::backup::LOG_TARGET,
                        error_code = %error.body.code,
                        "PostgreSQL backup exists but its replication outbox metadata could not be published"
                    );
                }
            }
            if crate::backup_status::record_backup_success(
                &state.config.data_dir,
                summary.migration_version,
                summary.archive_bytes,
            )
            .is_err()
            {
                tracing::warn!(
                    target: crate::backup::LOG_TARGET,
                    job_id = %job_id,
                    "encrypted PostgreSQL backup was created but local status metadata could not be updated"
                );
            }
            Ok(())
        }
        Err(error) => {
            if let Some(repository) = &replication_repository {
                if let Err(replication_error) = repository.archive_creation_failed(job_id).await {
                    tracing::warn!(
                        target: crate::backup::LOG_TARGET,
                        error_code = %replication_error.body.code,
                        "PostgreSQL backup failure could not be recorded in its replication outbox"
                    );
                }
            }
            let _ = crate::backup_status::record_backup_failure(&state.config.data_dir);
            Err(error)
        }
    }
}

async fn create_postgres_instance_backup(
    state: &crate::AppState,
    pool: &PgPool,
    pg_objects: &crate::pg_objects::PgObjectRepository,
    runtime: &crate::pg_sync_runtime::PgSyncRuntimeConfig,
    settings: &ConfiguredBackupPaths,
    job_id: &str,
    archive_path: &Path,
) -> Result<BackupSummary, ApiError> {
    let mut phase = "prepare";
    let result = create_postgres_instance_backup_inner(
        state,
        pool,
        pg_objects,
        runtime,
        settings,
        job_id,
        archive_path,
        &mut phase,
    )
    .await;
    if let Err(error) = &result {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            phase,
            error_code = %error.body.code,
            "PostgreSQL instance backup failed"
        );
    }
    result
}

async fn create_postgres_instance_backup_inner(
    state: &crate::AppState,
    pool: &PgPool,
    pg_objects: &crate::pg_objects::PgObjectRepository,
    runtime: &crate::pg_sync_runtime::PgSyncRuntimeConfig,
    settings: &ConfiguredBackupPaths,
    job_id: &str,
    archive_path: &Path,
    phase: &mut &'static str,
) -> Result<BackupSummary, ApiError> {
    *phase = "read_backup_key";
    let backup_key = Zeroizing::new(secure_file::read_private_key(&settings.key_file)?);
    *phase = "create_private_work_dir";
    let work = create_private_temp_dir(&settings.archive_dir, "pg-backup")?;
    let dump_path = work.0.join("postgres.dump");
    let service_file = work.0.join("postgres-service.conf");
    *phase = "write_postgres_service_file";
    write_pg_service_config(&runtime.database_url, &service_file)?;

    *phase = "begin_snapshot_transaction";
    let mut tx = pool.begin().await.map_err(ApiError::internal)?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    // This migration marker also proves that the backup-pin and expanded job
    // schemas required by this archive format were applied before serving.
    *phase = "validate_postgres_schema_marker";
    let migration_version: i64 = sqlx::query_scalar(
        "SELECT schema_version::BIGINT FROM atermius_instance_schema WHERE singleton=1",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(|_| ApiError::internal("PostgreSQL backup schema readiness check failed"))?;
    if migration_version != PG_BACKUP_SCHEMA_VERSION {
        return Err(ApiError::internal(
            "PostgreSQL backup schema version is not supported by this server",
        ));
    }
    *phase = "read_postgres_server_version";
    let server_version_num: i32 =
        sqlx::query_scalar("SELECT current_setting('server_version_num')::integer")
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    *phase = "export_snapshot_and_pin_objects";
    let snapshot_id: String = sqlx::query_scalar("SELECT pg_export_snapshot()")
        .fetch_one(&mut *tx)
        .await
        .map_err(|_| ApiError::internal("PostgreSQL backup snapshot could not be exported"))?;
    let snapshot_objects =
        crate::pg_objects::pin_objects_for_backup_tx(&mut tx, job_id, PG_BACKUP_PIN_LEASE_SECONDS)
            .await?;

    *phase = "run_pg_dump";
    let pg_dump_version = run_pg_dump(
        &service_file,
        &runtime.schema,
        &snapshot_id,
        &dump_path,
        server_version_num,
        &mut tx,
        job_id,
    )
    .await?;
    *phase = "validate_pg_dump";
    validate_pg_dump(&dump_path).await?;
    *phase = "commit_snapshot_and_object_pins";
    tx.commit().await.map_err(ApiError::internal)?;
    let pin_cleanup = PgBackupPinCleanup {
        repository: pg_objects.clone(),
        backup_id: job_id.to_owned(),
        released: false,
    };

    let configured_store_id = state
        .object_store
        .store_id()
        .ok_or_else(|| ApiError::internal("PostgreSQL backup object store is unavailable"))?;
    let mut objects = Vec::with_capacity(snapshot_objects.len());
    let mut sources = Vec::with_capacity(snapshot_objects.len() + 4);
    *phase = "copy_and_verify_external_objects";
    for (index, object) in snapshot_objects.iter().enumerate() {
        if object.storage_store_id != configured_store_id
            || object.storage_backend != state.object_store.backend_name()
            || object.size <= 0
            || object.sha256.len() != 64
        {
            return Err(ApiError::internal(
                "PostgreSQL backup object catalogue does not match the configured store",
            ));
        }
        pg_objects
            .renew_backup_pins(job_id, PG_BACKUP_PIN_LEASE_SECONDS)
            .await?;
        let bytes = read_pinned_postgres_object(state, pg_objects, job_id, object).await?;
        let archive_file = format!("object-{index:08}.blob");
        let path = work.0.join(&archive_file);
        write_private_file(&path, &bytes)?;
        objects.push(PgArchiveObject {
            vault_id: object.vault_id.clone(),
            object_id: object.object_id.clone(),
            storage_backend: object.storage_backend.clone(),
            storage_key: object.storage_key.clone(),
            storage_store_id: object.storage_store_id.clone(),
            size: object.size,
            sha256: object.sha256.clone(),
            archive_file: archive_file.clone(),
        });
        sources.push(SourceFile {
            name: archive_file,
            path,
            memory: None,
        });
    }
    *phase = "release_object_pins";
    pin_cleanup.release().await?;

    *phase = "build_archive_metadata";
    let object_store_id = state
        .object_store
        .store_id()
        .ok_or_else(|| ApiError::internal("PostgreSQL backup object store is unavailable"))?;
    let archive_metadata = PgArchiveMetadata {
        format_version: 1,
        schema: runtime.schema.clone(),
        pg_dump_version,
        server_version_num,
        object_store_id: object_store_id.to_owned(),
        objects,
    };
    let metadata_bytes = serde_jcs::to_vec(&archive_metadata).map_err(ApiError::internal)?;
    let metadata_path = work.0.join("postgres-metadata.json");
    write_private_file(&metadata_path, &metadata_bytes)?;

    let rate_limit_key = Zeroizing::new(secure_file::read_private_key(
        &runtime.auth_rate_limit_key_file,
    )?);
    if rate_limit_key.as_slice() != state.auth_rate_key.as_ref() {
        return Err(ApiError::internal(
            "PostgreSQL rate-limit key changed during backup",
        ));
    }
    let signing_key = Zeroizing::new(secure_file::read_private_key(
        &runtime.instance_signing_key_file,
    )?);
    let signing_key_loaded = state.signing_key.to_bytes();
    if signing_key.as_slice() != signing_key_loaded.as_slice() {
        return Err(ApiError::internal(
            "PostgreSQL instance signing key changed during backup",
        ));
    }
    let rate_key_path = work.0.join("auth-rate-limit.key");
    let signing_key_path = work.0.join("instance-ed25519.key");
    *phase = "write_archive_key_material";
    write_private_file(&rate_key_path, rate_limit_key.as_slice())?;
    write_private_file(&signing_key_path, signing_key.as_slice())?;
    sources.extend([
        SourceFile {
            name: "auth-rate-limit.key".to_owned(),
            path: rate_key_path,
            memory: None,
        },
        SourceFile {
            name: "postgres-metadata.json".to_owned(),
            path: metadata_path,
            memory: None,
        },
        SourceFile {
            name: "postgres.dump".to_owned(),
            path: dump_path,
            memory: None,
        },
        SourceFile {
            name: "instance-ed25519.key".to_owned(),
            path: signing_key_path,
            memory: None,
        },
    ]);
    sources.sort_by(|left, right| left.name.cmp(&right.name));
    *phase = "build_archive_manifest";
    let manifest = build_postgres_manifest(&sources, migration_version, &state.config)?;
    let (output, mut archive_file) = create_private_archive_temp(archive_path)?;
    *phase = "encrypt_archive";
    write_encrypted_archive(&mut archive_file, &backup_key, &manifest, &sources)
        .map_err(ApiError::internal)?;
    archive_file.sync_all().map_err(ApiError::internal)?;
    drop(archive_file);
    *phase = "publish_archive";
    fs::hard_link(&output.0, archive_path).map_err(ApiError::internal)?;
    drop(output);
    sync_parent(archive_path).map_err(ApiError::internal)?;
    let archive_bytes = fs::metadata(archive_path)
        .map_err(ApiError::internal)?
        .len();
    if archive_bytes == 0 || archive_bytes > MAX_BACKUP_ARCHIVE_BYTES {
        return Err(ApiError::internal(
            "generated PostgreSQL backup archive size is invalid",
        ));
    }
    *phase = "hash_published_archive";
    let (_, archive_sha256) = open_and_hash_generated_archive(archive_path)?;
    Ok(BackupSummary {
        migration_version,
        archive_bytes,
        archive_sha256,
    })
}

async fn read_pinned_postgres_object(
    state: &crate::AppState,
    pg_objects: &crate::pg_objects::PgObjectRepository,
    job_id: &str,
    object: &crate::pg_objects::PgBackupObject,
) -> Result<Zeroizing<Vec<u8>>, ApiError> {
    let read =
        state
            .object_store
            .read_object(&object.storage_key, object.size, &object.sha256, None);
    tokio::pin!(read);
    let mut renew = tokio::time::interval(std::time::Duration::from_secs(30));
    renew.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            result = &mut read => {
                let bytes = result.map_err(crate::object_store::storage_api_error)?;
                if bytes.len() as i64 != object.size
                    || hex::encode(Sha256::digest(&bytes)) != object.sha256
                {
                    return Err(ApiError::internal("PostgreSQL backup object integrity check failed"));
                }
                return Ok(Zeroizing::new(bytes));
            }
            _ = renew.tick() => {
                pg_objects.renew_backup_pins(job_id, PG_BACKUP_PIN_LEASE_SECONDS).await?;
            }
        }
    }
}

async fn run_pg_dump(
    service_file: &Path,
    schema: &str,
    snapshot_id: &str,
    dump_path: &Path,
    server_version_num: i32,
    transaction: &mut Transaction<'_, Postgres>,
    backup_id: &str,
) -> Result<String, ApiError> {
    if !valid_pg_schema_identifier(schema) {
        return Err(ApiError::internal("PostgreSQL backup schema is invalid"));
    }
    let version = run_pg_tool_version("pg_dump").await?;
    let tool_major = pg_tool_major(&version)?;
    let server_major = if server_version_num >= 100_000 {
        server_version_num / 10_000
    } else {
        server_version_num / 10_000
    };
    if tool_major < server_major {
        return Err(ApiError::internal(
            "installed pg_dump is older than the PostgreSQL server",
        ));
    }
    let mut command = tokio::process::Command::new("pg_dump");
    command
        .arg("--format=custom")
        .arg("--no-owner")
        .arg("--no-privileges")
        .arg("--schema")
        .arg(schema)
        .arg("--snapshot")
        .arg(snapshot_id)
        .arg("--file")
        .arg(dump_path)
        .arg("--dbname=service=atermius-backup")
        .env("PGSERVICEFILE", service_file)
        .env_remove("PGPASSWORD")
        .env_remove("PGPASSFILE")
        .env_remove("PGHOST")
        .env_remove("PGPORT")
        .env_remove("PGDATABASE")
        .env_remove("PGUSER")
        .env_remove("PGSERVICE")
        .env_remove("PGOPTIONS")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    let mut child = command
        .spawn()
        .map_err(|_| ApiError::internal("pg_dump could not be started"))?;
    let result = tokio::time::timeout(std::time::Duration::from_secs(6 * 60 * 60), async {
        let mut renew = tokio::time::interval_at(
            tokio::time::Instant::now() + std::time::Duration::from_secs(60),
            std::time::Duration::from_secs(60),
        );
        renew.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            tokio::select! {
                    status = child.wait() => {
                        break status.map_err(|_| ApiError::internal("pg_dump process failed"));
                    }
                    _ = renew.tick() => {
                    crate::pg_objects::renew_backup_pins_tx(
                        transaction,
                        backup_id,
                        PG_BACKUP_PIN_LEASE_SECONDS,
                    )
                    .await?;
                }
            }
        }
    })
    .await
    .map_err(|_| ApiError::internal("PostgreSQL backup dump timed out"))??;
    if !result.success() {
        return Err(ApiError::internal("PostgreSQL backup dump failed"));
    }
    set_private_file_mode(dump_path).map_err(ApiError::internal)?;
    Ok(version)
}
