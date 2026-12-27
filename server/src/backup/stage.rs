//! Prepare, reconcile and discard online SQLite restore stages.

use std::{collections::HashSet, fs, io, path::Path};

use zeroize::Zeroizing;

use crate::{
    ApiError, AppState,
    database::{self, DatabaseFileFormat, DatabaseKey},
    secure_file,
};

use super::catalog::{is_canonical_uuid, resolved_server_generated_restore_sources_with_settings};
use super::files::{
    TempDirectory, ensure_path_outside_data_dir, publish_admin_restore_noreplace, sync_directory,
    validate_private_restore_file_metadata,
};
use super::pg_restore::run_configured_pg_admin_restore_stage;
use super::policy::{runtime_policy_drift_error, runtime_policy_sha256};
use super::restore::restore_archive_into_private_stage;
use super::sqlite::{sqlite_instance_generation, validate_sqlite_file};
use super::stage_files::{
    cleanup_exact_restore_source_file, cleanup_exact_restore_temporary,
    ensure_restore_source_path_absent, ensure_restore_stage_paths_absent,
    ensure_restore_staging_dir, ensure_restore_staging_dir_if_present,
    remove_private_restore_stage_file, validate_private_directory_metadata,
    validate_private_restore_database,
};
use super::stage_store::{
    RESTORE_STAGE_DATA_FILES, RESTORE_STAGE_RECEIPT_FILE, RestoreStageReceipt,
    persist_admin_restore_archive_digest, persist_admin_restore_stage_ready,
    read_restore_stage_receipt, write_restore_stage_receipt,
};
use super::{configured_backup_paths, open_and_hash_generated_archive, verify_instance_backup};

/// Restores a verified generated archive into its fixed Web-requested staging
/// directory. This online-only path intentionally does not take the active
/// runtime lock: the server already owns that lock for its lifetime. The
/// caller holds the shared maintenance mutex and OS maintenance lock.
pub(crate) async fn run_configured_admin_restore_stage(
    state: &crate::AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
) -> Result<(), ApiError> {
    if !is_canonical_uuid(job_id) || !is_canonical_uuid(archive_id) {
        return Err(ApiError::internal("restore job identifiers are invalid"));
    }
    if state.pg_sync_only {
        return run_configured_pg_admin_restore_stage(state, job_id, archive_id, archive_source)
            .await;
    }
    let _maintenance_guard = crate::acquire_instance_maintenance_lock(state).await?;
    let settings = configured_backup_paths(&state.config)?;
    let staging_dir = ensure_restore_staging_dir(&settings.archive_dir)?;
    let target = staging_dir.join(format!("atermius-restore-{job_id}"));
    let temporary = staging_dir.join(format!("atermius-restore-{job_id}.staging"));
    ensure_restore_stage_paths_absent(&target, &temporary)?;
    ensure_path_outside_data_dir(&state.config.data_dir, &target)?;

    let backup_key = Zeroizing::new(secure_file::read_private_key(&settings.key_file)?);
    let runtime_policy_sha256 = runtime_policy_sha256(&state.config)?;
    let (archive_path, remote_archive) = match archive_source {
        crate::backup_replication::ArchiveSource::Local => {
            let sources =
                resolved_server_generated_restore_sources_with_settings(state, &settings).await?;
            let Some((_, archive_path)) = sources
                .into_iter()
                .find(|(source, _)| source.archive_id == archive_id && source.source == "local")
            else {
                return Err(ApiError::conflict(
                    "RESTORE_SOURCE_UNAVAILABLE",
                    "the selected server backup is unavailable for restore",
                ));
            };
            (archive_path, None)
        }
        crate::backup_replication::ArchiveSource::Replica => {
            let remote_path = staging_dir.join(format!("atermius-restore-{job_id}.source.atb"));
            ensure_restore_source_path_absent(&remote_path)?;
            let Some((expected_bytes, expected_sha256)) =
                crate::backup_replication::replica_archive_metadata(state, archive_id).await?
            else {
                return Err(ApiError::conflict(
                    "RESTORE_SOURCE_UNAVAILABLE",
                    "the selected server backup is unavailable for restore",
                ));
            };
            let (remote_archive, _, _) = crate::backup_replication::download_replica_archive(
                state,
                archive_id,
                &remote_path,
                expected_bytes,
                &expected_sha256,
            )
            .await?;
            verify_instance_backup(&state.config.data_dir, &remote_path, &settings.key_file)
                .await
                .map_err(|_| {
                    ApiError::conflict(
                        "RESTORE_SOURCE_UNAVAILABLE",
                        "the selected server backup is unavailable for restore",
                    )
                })?;
            (remote_path, Some(remote_archive))
        }
    };
    let (archive, archive_sha256) = open_and_hash_generated_archive(&archive_path)?;
    let stage = TempDirectory(temporary.clone());
    let (generation, drift_fields) = restore_archive_into_private_stage(
        (*state.config).clone(),
        archive,
        &backup_key,
        &temporary,
        false,
    )
    .await?;
    if !drift_fields.is_empty() {
        return Err(runtime_policy_drift_error(&drift_fields));
    }
    persist_admin_restore_archive_digest(
        state,
        job_id,
        archive_id,
        archive_source,
        &archive_sha256,
    )
    .await?;
    let receipt = RestoreStageReceipt {
        job_id: job_id.to_owned(),
        archive_id: archive_id.to_owned(),
        archive_source: archive_source.as_str().to_owned(),
        archive_sha256,
        generation: generation.clone(),
        runtime_policy_sha256: Some(runtime_policy_sha256),
    };
    write_restore_stage_receipt(&temporary, &receipt)?;
    sync_directory(&temporary).map_err(ApiError::internal)?;
    publish_admin_restore_noreplace(&temporary, &target).map_err(ApiError::internal)?;
    std::mem::forget(stage);
    // The staged database, receipt and directory are already fsynced. A
    // failed parent fsync is surfaced as a warning because the no-replace
    // publish succeeded and retrying would risk a second target.
    if sync_directory(&staging_dir).is_err() {
        tracing::warn!(target: crate::backup::LOG_TARGET, job_id = %job_id, "restore stage published but staging directory sync failed");
    }
    persist_admin_restore_stage_ready(state, &receipt).await?;
    drop(remote_archive);
    Ok(())
}

/// Online stage reconciliation and discard open a stage with the server's
/// key, except a plaintext stage prepared before encryption was enabled,
/// which stays discardable. (Installation still requires the deployment key.)
fn online_stage_database_key<'a>(
    database_path: &Path,
    state: &'a AppState,
) -> Result<Option<&'a DatabaseKey>, ApiError> {
    Ok(match database::detect_database_file(database_path)? {
        DatabaseFileFormat::Plaintext => None,
        _ => state.database_key.as_deref(),
    })
}

/// Reconciles only the exact fixed target and temporary names for a durable
/// restore job. `true` means a valid published stage exists and the caller may
/// complete the job; `false` means no target exists and the exact temp tree was
/// safely removed, so the caller should mark the job interrupted without
/// replaying it.
pub(crate) async fn reconcile_admin_restore_stage(
    state: &crate::AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: Option<&str>,
) -> Result<bool, ApiError> {
    if !is_canonical_uuid(job_id) || !is_canonical_uuid(archive_id) {
        return Err(ApiError::internal("restore job identifiers are invalid"));
    }
    let settings = configured_backup_paths(&state.config)?;
    let staging_dir = match ensure_restore_staging_dir_if_present(&settings.archive_dir)? {
        Some(path) => path,
        None => return Ok(false),
    };
    let target = staging_dir.join(format!("atermius-restore-{job_id}"));
    let temporary = staging_dir.join(format!("atermius-restore-{job_id}.staging"));
    if archive_source == crate::backup_replication::ArchiveSource::Replica {
        cleanup_exact_restore_source_file(
            &staging_dir.join(format!("atermius-restore-{job_id}.source.atb")),
        )?;
    }
    match fs::symlink_metadata(&target) {
        Ok(metadata) => {
            validate_private_directory_metadata(&metadata)?;
            let receipt = read_restore_stage_receipt(&target)?;
            if receipt.job_id != job_id
                || receipt.archive_id != archive_id
                || receipt.archive_source != archive_source.as_str()
            {
                return Err(ApiError::internal(
                    "restore stage receipt does not match its durable job",
                ));
            }
            let Some(archive_sha256) = archive_sha256 else {
                return Err(ApiError::internal(
                    "published restore stage has no durable archive digest",
                ));
            };
            if receipt.archive_sha256 != archive_sha256 {
                return Err(ApiError::internal(
                    "restore stage receipt archive digest is invalid",
                ));
            }
            if !is_canonical_uuid(&receipt.generation) {
                return Err(ApiError::internal(
                    "restore stage receipt generation is invalid",
                ));
            }
            let database_path = target.join("atermius.db");
            validate_private_restore_database(&database_path)?;
            let stage_key = online_stage_database_key(&database_path, state)?;
            validate_sqlite_file(&database_path, stage_key).await?;
            let generation = sqlite_instance_generation(&database_path, stage_key).await?;
            if generation != receipt.generation {
                return Err(ApiError::internal(
                    "restore stage receipt generation does not match its database",
                ));
            }
            for file_name in ["auth-rate-limit.key", "instance-ed25519.key"] {
                let key_path = target.join(file_name);
                let metadata = fs::symlink_metadata(&key_path).map_err(ApiError::internal)?;
                validate_private_restore_file_metadata(&metadata)?;
                let _key = Zeroizing::new(secure_file::read_private_key(&key_path)?);
            }
            persist_admin_restore_stage_ready(
                state,
                &RestoreStageReceipt {
                    job_id: job_id.to_owned(),
                    archive_id: archive_id.to_owned(),
                    archive_source: archive_source.as_str().to_owned(),
                    archive_sha256: archive_sha256.to_owned(),
                    generation: generation.clone(),
                    runtime_policy_sha256: receipt.runtime_policy_sha256.clone(),
                },
            )
            .await?;
            cleanup_exact_restore_temporary(&temporary)?;
            Ok(true)
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            cleanup_exact_restore_temporary(&temporary)?;
            Ok(false)
        }
        Err(error) => Err(ApiError::internal(error)),
    }
}

/// Verifies an existing successful restore stage and records its lifecycle
/// without changing or cleaning any neighboring staging paths. Used only to
/// backfill lifecycle rows created after a stage was already published.
pub(crate) async fn backfill_admin_restore_stage_ready(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
) -> Result<(), ApiError> {
    let generation = validate_admin_restore_stage_for_discard(
        state,
        job_id,
        archive_id,
        archive_source,
        archive_sha256,
        None,
        false,
    )
    .await?;
    let settings = configured_backup_paths(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&settings.archive_dir)?
        .ok_or_else(|| ApiError::internal("restore staging directory is unavailable"))?;
    let stage_receipt =
        read_restore_stage_receipt(&staging_dir.join(format!("atermius-restore-{job_id}")))?;
    persist_admin_restore_stage_ready(
        state,
        &RestoreStageReceipt {
            job_id: job_id.to_owned(),
            archive_id: archive_id.to_owned(),
            archive_source: archive_source.as_str().to_owned(),
            archive_sha256: archive_sha256.to_owned(),
            generation,
            runtime_policy_sha256: stage_receipt.runtime_policy_sha256,
        },
    )
    .await
}

/// Validates a restore stage using its fixed job-derived path and returns the
/// generation recorded by the receipt. Partial contents are accepted only
/// after a durable discard marker has been written; the receipt is retained
/// until all three stage data files have been removed.
pub(crate) async fn validate_admin_restore_stage_for_discard(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
    expected_generation: Option<&str>,
    allow_partial: bool,
) -> Result<String, ApiError> {
    if !is_canonical_uuid(job_id) || !is_canonical_uuid(archive_id) {
        return Err(ApiError::internal("restore job identifiers are invalid"));
    }
    let settings = configured_backup_paths(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&settings.archive_dir)?
        .ok_or_else(|| ApiError::internal("restore staging directory is unavailable"))?;
    let target = staging_dir.join(format!("atermius-restore-{job_id}"));
    let metadata = match fs::symlink_metadata(&target) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => {
            let generation = expected_generation.ok_or_else(|| {
                ApiError::internal("restore stage generation is unavailable during discard")
            })?;
            return Ok(generation.to_owned());
        }
        Err(error) => return Err(ApiError::internal(error)),
    };
    validate_private_directory_metadata(&metadata)?;

    let mut present = HashSet::new();
    for entry in fs::read_dir(&target).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| ApiError::internal("restore stage contains an unknown entry"))?;
        if name != RESTORE_STAGE_RECEIPT_FILE && !RESTORE_STAGE_DATA_FILES.contains(&name.as_str())
        {
            return Err(ApiError::internal(
                "restore stage contains an unknown entry",
            ));
        }
        present.insert(name);
    }

    let receipt_present = present.contains(RESTORE_STAGE_RECEIPT_FILE);
    if !allow_partial
        && (!receipt_present
            || RESTORE_STAGE_DATA_FILES
                .iter()
                .any(|name| !present.contains(*name)))
    {
        return Err(ApiError::internal("restore stage contents are incomplete"));
    }

    let receipt = if receipt_present {
        let receipt = read_restore_stage_receipt(&target)?;
        if receipt.job_id != job_id
            || receipt.archive_id != archive_id
            || receipt.archive_source != archive_source.as_str()
            || receipt.archive_sha256 != archive_sha256
            || expected_generation.is_some_and(|generation| receipt.generation != generation)
        {
            return Err(ApiError::internal(
                "restore stage receipt does not match its durable job",
            ));
        }
        Some(receipt)
    } else {
        // Once the receipt is gone, only an empty exact target is a valid
        // interrupted final-removal state. Its generation is bound by the
        // durable `discarding` lifecycle row written after prior validation.
        if !allow_partial || !present.is_empty() {
            return Err(ApiError::internal("restore stage receipt is missing"));
        }
        None
    };

    for name in RESTORE_STAGE_DATA_FILES {
        let path = target.join(name);
        match fs::symlink_metadata(&path) {
            Ok(metadata) => {
                validate_private_restore_file_metadata(&metadata)?;
                if name == "atermius.db" {
                    validate_private_restore_database(&path)?;
                    let stage_key = online_stage_database_key(&path, state)?;
                    validate_sqlite_file(&path, stage_key).await?;
                    let generation = sqlite_instance_generation(&path, stage_key).await?;
                    let expected = receipt
                        .as_ref()
                        .map(|receipt| receipt.generation.as_str())
                        .or(expected_generation)
                        .ok_or_else(|| {
                            ApiError::internal("restore stage generation is unavailable")
                        })?;
                    if generation != expected {
                        return Err(ApiError::internal(
                            "restore stage generation does not match its receipt",
                        ));
                    }
                } else {
                    let _key = Zeroizing::new(secure_file::read_private_key(&path)?);
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => {}
            Err(error) => return Err(ApiError::internal(error)),
        }
    }

    receipt
        .map(|receipt| receipt.generation)
        .or_else(|| expected_generation.map(str::to_owned))
        .ok_or_else(|| ApiError::internal("restore stage generation is unavailable"))
}

/// Removes only the three fixed archive payload files and receipt under the
/// exact job-derived target. The lifecycle must already be `discarding`.
pub(crate) async fn discard_admin_restore_stage_files(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
    generation: &str,
) -> Result<(), ApiError> {
    validate_admin_restore_stage_for_discard(
        state,
        job_id,
        archive_id,
        archive_source,
        archive_sha256,
        Some(generation),
        true,
    )
    .await?;

    let settings = configured_backup_paths(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&settings.archive_dir)?
        .ok_or_else(|| ApiError::internal("restore staging directory is unavailable"))?;
    let target = staging_dir.join(format!("atermius-restore-{job_id}"));
    match fs::symlink_metadata(&target) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            sync_directory(&staging_dir).map_err(ApiError::internal)?;
            return Ok(());
        }
        Err(error) => return Err(ApiError::internal(error)),
        Ok(metadata) => validate_private_directory_metadata(&metadata)?,
    }

    for name in RESTORE_STAGE_DATA_FILES {
        remove_private_restore_stage_file(&target.join(name), true)?;
    }
    sync_directory(&target).map_err(ApiError::internal)?;
    remove_private_restore_stage_file(&target.join(RESTORE_STAGE_RECEIPT_FILE), true)?;
    sync_directory(&target).map_err(ApiError::internal)?;
    fs::remove_dir(&target).map_err(ApiError::internal)?;
    sync_directory(&staging_dir).map_err(ApiError::internal)?;
    Ok(())
}
