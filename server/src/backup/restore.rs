//! Extract and validate a SQLite restore stage, then publish offline restores.

use std::{
    fs::{self, File},
    path::Path,
};

use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    ApiError, Config, acquire_runtime_lock,
    database::{self, DatabaseFileFormat, DatabaseKey},
    secure_file,
};

use super::files::{
    TempDirectory, create_private_dir, ensure_path_outside_data_dir, open_private_archive,
    prepare_new_target_path, publish_directory_noreplace, sync_directory,
};
use super::policy::{runtime_policy_drift_error, runtime_policy_drift_fields};
use super::sqlite::{
    current_migration_version, remove_sqlite_sidecars, sqlite_schema_version, sqlite_url,
    validate_archived_database_format, validate_pool, validate_sqlite_file,
};
use super::stage_files::{lock_offline_restore_stage, offline_restore_stage_name};
use super::{
    RestoreResult, read_encrypted_archive_with_database_key, remove_stale_offline_restore_stages,
};

/// Restores an archive into a new directory while preserving the active data
/// directory. The source directory lock enforces server-stopped operation;
/// the new directory is published only after migration, identity, integrity,
/// and foreign-key checks succeed.
pub async fn restore_instance_to_new_directory(
    config: Config,
    archive_path: &Path,
    backup_key_path: &Path,
    target_data_dir: &Path,
) -> Result<String, ApiError> {
    let result = restore_instance_with_runtime_policy_drift(
        config,
        archive_path,
        backup_key_path,
        target_data_dir,
        false,
    )
    .await?;
    Ok(result.generation)
}

/// Restores an instance only when the effective policy in the archive matches
/// the target process configuration, unless the operator explicitly accepts
/// policy drift. Returned drift contains field names only, never values.
pub async fn restore_instance_with_runtime_policy_drift(
    config: Config,
    archive_path: &Path,
    backup_key_path: &Path,
    target_data_dir: &Path,
    accept_runtime_policy_drift: bool,
) -> Result<RestoreResult, ApiError> {
    secure_file::secure_existing_data_dir(&config.data_dir)?;
    ensure_path_outside_data_dir(&config.data_dir, backup_key_path)?;
    ensure_path_outside_data_dir(&config.data_dir, archive_path)?;
    let source_dir = fs::canonicalize(&config.data_dir).map_err(ApiError::internal)?;
    if !source_dir.is_dir() {
        return Err(ApiError::bad_request(
            "INVALID_DATA_DIR",
            "the active data directory must already exist",
        ));
    }
    let _runtime_lock = acquire_runtime_lock(&source_dir)?;

    let backup_key = Zeroizing::new(secure_file::read_private_key(backup_key_path)?);
    let archive = open_private_archive(archive_path).map_err(ApiError::internal)?;
    let target = prepare_new_target_path(target_data_dir, &source_dir)?;
    let target_parent = target.parent().unwrap();
    // A restore killed before it finished can have left a complete database
    // (plaintext for a legacy archive) in its private stage.
    let removed_stale_restore_stages = remove_stale_offline_restore_stages(target_parent)?;
    let stage_path = target_parent.join(offline_restore_stage_name(Uuid::new_v4()));
    create_private_dir(&stage_path).map_err(ApiError::internal)?;
    let stage = TempDirectory(stage_path.clone());
    // Held until the stage is published, so a concurrent restore into the
    // same parent never removes this stage as stale.
    let stage_lock = lock_offline_restore_stage(&stage_path)?;
    let (generation, runtime_policy_drift_fields) = restore_archive_into_created_stage(
        config,
        archive,
        &backup_key,
        &stage_path,
        accept_runtime_policy_drift,
    )
    .await?;

    publish_directory_noreplace(&stage_path, &target).map_err(ApiError::internal)?;
    std::mem::forget(stage);
    drop(stage_lock);
    sync_directory(target.parent().unwrap()).map_err(ApiError::internal)?;
    Ok(RestoreResult {
        generation,
        accepted_runtime_policy_drift_fields: runtime_policy_drift_fields,
        removed_stale_restore_stages,
    })
}

pub(super) async fn restore_archive_into_private_stage(
    config: Config,
    archive: File,
    backup_key: &[u8; 32],
    stage_path: &Path,
    accept_runtime_policy_drift: bool,
) -> Result<(String, Vec<String>), ApiError> {
    create_private_dir(stage_path).map_err(ApiError::internal)?;
    restore_archive_into_created_stage(
        config,
        archive,
        backup_key,
        stage_path,
        accept_runtime_policy_drift,
    )
    .await
}

/// [`restore_archive_into_private_stage`] for a stage directory the caller
/// already created as a private directory.
async fn restore_archive_into_created_stage(
    mut config: Config,
    archive: File,
    backup_key: &[u8; 32],
    stage_path: &Path,
    accept_runtime_policy_drift: bool,
) -> Result<(String, Vec<String>), ApiError> {
    let (manifest, archived_database_key) =
        read_encrypted_archive_with_database_key(archive, backup_key, stage_path)
            .map_err(ApiError::internal)?;
    let runtime_policy_drift_fields =
        runtime_policy_drift_fields(&manifest.runtime_policy, &config)?;
    if !runtime_policy_drift_fields.is_empty() && !accept_runtime_policy_drift {
        return Err(runtime_policy_drift_error(&runtime_policy_drift_fields));
    }
    if manifest.migration_version > current_migration_version() {
        return Err(ApiError::bad_request(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "backup schema is newer than this server",
        ));
    }
    let database_path = stage_path.join("atermius.db");
    // The restore target's configured key (if any) must be usable before the
    // archived database is touched.
    let target_database_key = DatabaseKey::configured(&config)?;
    if archived_database_key.is_some() && target_database_key.is_none() {
        return Err(ApiError::conflict(
            "DATABASE_KEY_REQUIRED",
            "the backup contains an encrypted database; configure ATERMIUS_DATABASE_KEY_FILE for the restore target",
        ));
    }
    validate_archived_database_format(&database_path, archived_database_key.as_ref())?;
    validate_sqlite_file(&database_path, archived_database_key.as_ref()).await?;
    if sqlite_schema_version(&database_path, archived_database_key.as_ref()).await?
        != manifest.migration_version
    {
        return Err(ApiError::bad_request(
            "BACKUP_MANIFEST_INVALID",
            "backup migration version does not match its database",
        ));
    }
    match (archived_database_key.as_ref(), target_database_key.as_ref()) {
        // (a) Encrypted archive: re-encrypt the private stage copy from the
        // archived key to the target key (unchanged when they match).
        (Some(archived), Some(target)) if archived != target => {
            database::rekey_database_file(&database_path, archived, target).await?;
        }
        // (b) Legacy plaintext archive into an encrypted target.
        (None, Some(target)) => {
            encrypt_restore_stage_database(stage_path, &database_path, target).await?;
        }
        // (c) Plaintext into plaintext, or an already matching key.
        _ => {}
    }
    drop(archived_database_key);

    config.data_dir = stage_path.to_path_buf();
    let state = crate::open_state_with_restore_policy(
        &sqlite_url(&database_path),
        config,
        manifest.runtime_policy.record_restore_retention_days,
    )
    .await?;
    let generation = Uuid::new_v4().to_string();
    let now = chrono::Utc::now().to_rfc3339();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let updated = sqlx::query("UPDATE instance_meta SET generation=? WHERE id=1")
        .bind(&generation)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::internal("restored instance metadata is missing"));
    }
    sqlx::query("UPDATE sessions SET revoked_at=COALESCE(revoked_at,?)")
        .bind(now)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(
        "UPDATE record_graveyard SET auto_purge_enabled=0, \
             auto_purge_revision=CASE WHEN auto_purge_revision < 9223372036854775807 \
                                      THEN auto_purge_revision+1 ELSE auto_purge_revision END \
         WHERE auto_purge_enabled=1",
    )
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query("DELETE FROM record_auto_purge_vault_cursors")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let scan_control_reset = sqlx::query(
        "UPDATE record_auto_purge_scan_control \
         SET after_vault_id=NULL,server_generation=1,cursor_revision=cursor_revision+1, \
             lease_token=NULL,lease_expires_at=NULL,last_scan_status='never', \
             last_scan_started_at=NULL,last_scan_finished_at=NULL, \
             last_scan_candidates=0,last_scan_purged=0,last_scan_not_due=0, \
             last_scan_capability_blocked=0,last_scan_conflict_blocked=0, \
             last_scan_reference_blocked=0,last_scan_stale_or_withdrawn=0 \
         WHERE singleton=1 AND cursor_revision < 9223372036854775807",
    )
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if scan_control_reset.rows_affected() != 1 {
        return Err(ApiError::internal(
            "automatic purge scan state could not be safely fenced after archive restore",
        ));
    }
    crate::mfa::invalidate_after_restore_tx(&mut tx, &state, chrono::Utc::now().timestamp())
        .await?;
    tx.commit().await.map_err(ApiError::internal)?;

    validate_pool(&state).await?;
    sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
        .fetch_all(&state.db)
        .await
        .map_err(ApiError::internal)?;
    state.db.close().await;
    drop(state);
    remove_sqlite_sidecars(&database_path).map_err(ApiError::internal)?;
    validate_sqlite_file(&database_path, target_database_key.as_ref()).await?;
    sync_directory(stage_path).map_err(ApiError::internal)?;
    Ok((generation, runtime_policy_drift_fields))
}

/// Encrypts a legacy plaintext archive's database inside the private restore
/// stage before the stage is opened as a data directory. The transient
/// plaintext extraction never leaves the private stage and is replaced
/// atomically by the verified SQLCipher copy.
async fn encrypt_restore_stage_database(
    stage_path: &Path,
    database_path: &Path,
    key: &DatabaseKey,
) -> Result<(), ApiError> {
    let encrypted = stage_path.join(".atermius.db.encrypting");
    database::export_plaintext_to_encrypted(database_path, &encrypted, key).await?;
    remove_sqlite_sidecars(database_path).map_err(ApiError::internal)?;
    remove_sqlite_sidecars(&encrypted).map_err(ApiError::internal)?;
    fs::rename(&encrypted, database_path).map_err(ApiError::internal)?;
    sync_directory(stage_path).map_err(ApiError::internal)?;
    if database::detect_database_file(database_path)? != DatabaseFileFormat::Encrypted {
        return Err(ApiError::internal(
            "restore stage database was not encrypted",
        ));
    }
    Ok(())
}
