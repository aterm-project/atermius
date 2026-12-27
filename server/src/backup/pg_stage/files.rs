//! Validate PostgreSQL stage receipts and object trees before cleanup.

use std::{
    collections::HashSet,
    fs,
    io::{self, Read},
    path::Path,
};

use zeroize::Zeroizing;

use crate::{ApiError, AppState, secure_file};

use super::super::catalog::{is_canonical_uuid, restore_stage_archive_dir};
use super::super::files::{
    open_regular_file, sync_directory, validate_private_restore_file_metadata,
};
use super::super::pg_tools::valid_pg_schema_identifier;
use super::super::stage_files::{
    ensure_restore_staging_dir_if_present, remove_private_restore_stage_file,
    validate_private_directory_metadata,
};
use super::{PgRestoreStageDiscardMetadata, PgRestoreStageReceipt};

pub(super) fn validate_pg_restore_stage_files(
    state: &AppState,
    job_id: &str,
    metadata: &PgRestoreStageDiscardMetadata,
    allow_partial: bool,
) -> Result<(), ApiError> {
    let archive_dir = restore_stage_archive_dir(&state.config)?;
    let Some(staging_dir) = ensure_restore_staging_dir_if_present(&archive_dir)? else {
        return if allow_partial {
            Ok(())
        } else {
            Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the PostgreSQL restore stage files are unavailable",
            ))
        };
    };
    let stage = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
    let stage_metadata = match fs::symlink_metadata(&stage) {
        Ok(value) => value,
        Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => return Ok(()),
        Err(error) => return Err(ApiError::internal(error)),
    };
    validate_private_directory_metadata(&stage_metadata)?;
    let mut present = HashSet::new();
    for entry in fs::read_dir(&stage).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let name = entry.file_name().into_string().map_err(|_| {
            ApiError::internal("PostgreSQL restore stage contains an unknown entry")
        })?;
        if !matches!(
            name.as_str(),
            "auth-rate-limit.key"
                | "instance-ed25519.key"
                | "object-store"
                | "postgres-restore-receipt.json"
        ) {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the PostgreSQL restore stage contains unexpected files",
            ));
        }
        present.insert(name);
    }
    if !allow_partial
        && [
            "auth-rate-limit.key",
            "instance-ed25519.key",
            "object-store",
            "postgres-restore-receipt.json",
        ]
        .iter()
        .any(|name| !present.contains(*name))
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage is incomplete",
        ));
    }
    let receipt_path = stage.join("postgres-restore-receipt.json");
    let receipt = match fs::symlink_metadata(&receipt_path) {
        Ok(_) => Some(read_pg_restore_stage_receipt(&receipt_path)?),
        Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => None,
        Err(error) => return Err(ApiError::internal(error)),
    };
    if let Some(receipt) = receipt.as_ref()
        && (receipt.format_version != 1
            || receipt.job_id != job_id
            || receipt.archive_id != metadata.archive_id
            || receipt.archive_sha256 != metadata.archive_sha256
            || receipt.generation != metadata.generation
            || receipt.schema != metadata.binding.schema
            || receipt.object_store_id != metadata.binding.object_store_id
            || receipt.restored_objects as i64 != metadata.binding.restored_objects
            || receipt.binding_id != metadata.binding.binding_id
            || receipt.target_fingerprint != metadata.binding.target_fingerprint
            || receipt.target_database_oid != metadata.binding.target_database_oid
            || receipt.target_database_name != metadata.binding.target_database_name)
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore receipt does not match its durable target binding",
        ));
    }
    for name in ["auth-rate-limit.key", "instance-ed25519.key"] {
        let path = stage.join(name);
        match fs::symlink_metadata(&path) {
            Ok(_) => {
                let key = Zeroizing::new(secure_file::read_private_key(&path)?);
                if key.len() != 32 {
                    return Err(ApiError::conflict(
                        "RESTORE_STAGE_UNAVAILABLE",
                        "the PostgreSQL restore stage service keys are invalid",
                    ));
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => {}
            Err(error) => return Err(ApiError::internal(error)),
        }
    }
    validate_pg_restore_object_store(
        &stage.join("object-store"),
        &metadata.binding.object_store_id,
        metadata.binding.restored_objects,
        allow_partial,
    )?;
    Ok(())
}

pub(super) fn read_pg_restore_stage_receipt(
    path: &Path,
) -> Result<PgRestoreStageReceipt, ApiError> {
    let mut file = open_regular_file(path, true).map_err(ApiError::internal)?;
    let metadata = file.metadata().map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&metadata)?;
    if metadata.len() > 4096 {
        return Err(ApiError::internal(
            "PostgreSQL restore stage receipt is invalid",
        ));
    }
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.read_to_end(&mut bytes).map_err(ApiError::internal)?;
    let receipt: PgRestoreStageReceipt =
        serde_json::from_slice(&bytes).map_err(ApiError::internal)?;
    if !is_canonical_uuid(&receipt.job_id)
        || !is_canonical_uuid(&receipt.archive_id)
        || !is_canonical_uuid(&receipt.generation)
        || !is_canonical_uuid(&receipt.binding_id)
        || !is_canonical_uuid(&receipt.object_store_id)
        || !valid_pg_schema_identifier(&receipt.schema)
        || receipt.archive_sha256.len() != 64
        || receipt.target_fingerprint.len() != 64
        || receipt.target_database_oid <= 0
        || receipt.target_database_name.is_empty()
        || receipt.target_database_name.len() > 63
    {
        return Err(ApiError::internal(
            "PostgreSQL restore stage receipt is invalid",
        ));
    }
    Ok(receipt)
}

fn validate_pg_restore_object_store(
    root: &Path,
    expected_store_id: &str,
    expected_objects: i64,
    allow_partial: bool,
) -> Result<(), ApiError> {
    let metadata = match fs::symlink_metadata(root) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == io::ErrorKind::NotFound && allow_partial => return Ok(()),
        Err(error) => return Err(ApiError::internal(error)),
    };
    validate_private_directory_metadata(&metadata)?;
    let mut marker_present = false;
    let mut object_count = 0_i64;
    for entry in fs::read_dir(root).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let name = entry.file_name().into_string().map_err(|_| {
            ApiError::internal("PostgreSQL restore object store contains an unknown entry")
        })?;
        let path = entry.path();
        match name.as_str() {
            ".atermius-store-id" => {
                let mut file = open_regular_file(&path, true).map_err(ApiError::internal)?;
                let file_metadata = file.metadata().map_err(ApiError::internal)?;
                validate_private_restore_file_metadata(&file_metadata)?;
                if file_metadata.len() > 64 {
                    return Err(ApiError::internal(
                        "PostgreSQL restore object store identity is invalid",
                    ));
                }
                let mut bytes = String::new();
                file.read_to_string(&mut bytes)
                    .map_err(ApiError::internal)?;
                let value = bytes.strip_suffix('\n').ok_or_else(|| {
                    ApiError::internal("PostgreSQL restore object store identity is invalid")
                })?;
                if !is_canonical_uuid(value) || value != expected_store_id {
                    return Err(ApiError::conflict(
                        "RESTORE_STAGE_UNAVAILABLE",
                        "the PostgreSQL restore object store identity changed",
                    ));
                }
                marker_present = true;
            }
            "atermius" => validate_pg_restore_object_tree(&path, 1, &mut object_count)?,
            _ => {
                return Err(ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "the PostgreSQL restore object store contains unexpected entries",
                ));
            }
        }
    }
    if (!allow_partial && !marker_present)
        || object_count > expected_objects
        || (!allow_partial && object_count != expected_objects)
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore object store is incomplete",
        ));
    }
    Ok(())
}

fn validate_pg_restore_object_tree(
    directory: &Path,
    depth: usize,
    object_count: &mut i64,
) -> Result<(), ApiError> {
    validate_private_directory_metadata(
        &fs::symlink_metadata(directory).map_err(ApiError::internal)?,
    )?;
    for entry in fs::read_dir(directory).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let name = entry.file_name().into_string().map_err(|_| {
            ApiError::internal("PostgreSQL restore object store contains an unknown entry")
        })?;
        let path = entry.path();
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        if depth == 1 {
            if name != "objects" || !metadata.file_type().is_dir() {
                return Err(ApiError::internal(
                    "PostgreSQL restore object store path is invalid",
                ));
            }
            validate_pg_restore_object_tree(&path, depth + 1, object_count)?;
        } else if depth == 2 {
            if name != "v1" || !metadata.file_type().is_dir() {
                return Err(ApiError::internal(
                    "PostgreSQL restore object store path is invalid",
                ));
            }
            validate_pg_restore_object_tree(&path, depth + 1, object_count)?;
        } else if depth <= 5 {
            if !is_canonical_uuid(&name) || !metadata.file_type().is_dir() {
                return Err(ApiError::internal(
                    "PostgreSQL restore object store path is invalid",
                ));
            }
            validate_pg_restore_object_tree(&path, depth + 1, object_count)?;
        } else if depth == 6 {
            if !is_canonical_uuid(&name) {
                return Err(ApiError::internal(
                    "PostgreSQL restore object store path is invalid",
                ));
            }
            validate_private_restore_file_metadata(&metadata)?;
            *object_count = object_count
                .checked_add(1)
                .ok_or_else(|| ApiError::internal("PostgreSQL restore object count is invalid"))?;
        } else {
            return Err(ApiError::internal(
                "PostgreSQL restore object store path is invalid",
            ));
        }
    }
    Ok(())
}

pub(super) async fn remove_pg_restore_stage_files(
    state: &AppState,
    job_id: &str,
) -> Result<(), ApiError> {
    let mut cleanup_phase = "resolve_private_archive_directory";
    let result = remove_pg_restore_stage_files_inner(state, job_id, &mut cleanup_phase).await;
    if let Err(error) = &result {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            job_id = %job_id,
            cleanup_phase,
            error_code = %error.body.code,
            "PostgreSQL restore stage file cleanup failed"
        );
    }
    result
}

async fn remove_pg_restore_stage_files_inner(
    state: &AppState,
    job_id: &str,
    cleanup_phase: &mut &'static str,
) -> Result<(), ApiError> {
    let archive_dir = restore_stage_archive_dir(&state.config)?;
    let Some(staging_dir) = ensure_restore_staging_dir_if_present(&archive_dir)? else {
        return Ok(());
    };
    let stage = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
    *cleanup_phase = "validate_stage_directory";
    match fs::symlink_metadata(&stage) {
        Ok(metadata) => validate_private_directory_metadata(&metadata)?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            sync_directory(&staging_dir).map_err(ApiError::internal)?;
            return Ok(());
        }
        Err(error) => return Err(ApiError::internal(error)),
    }
    *cleanup_phase = "remove_stage_key_material";
    for name in ["auth-rate-limit.key", "instance-ed25519.key"] {
        remove_private_restore_stage_file(&stage.join(name), true)?;
    }
    *cleanup_phase = "remove_stage_object_store";
    let object_root = stage.join("object-store");
    match fs::symlink_metadata(&object_root) {
        Ok(metadata) => {
            validate_private_directory_metadata(&metadata)?;
            fs::remove_dir_all(&object_root).map_err(ApiError::internal)?;
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(ApiError::internal(error)),
    }
    *cleanup_phase = "sync_stage_after_object_removal";
    sync_directory(&stage).map_err(ApiError::internal)?;
    *cleanup_phase = "remove_stage_receipt";
    remove_private_restore_stage_file(&stage.join("postgres-restore-receipt.json"), true)?;
    *cleanup_phase = "sync_stage_after_receipt_removal";
    sync_directory(&stage).map_err(ApiError::internal)?;
    *cleanup_phase = "remove_stage_directory";
    fs::remove_dir(&stage).map_err(ApiError::internal)?;
    *cleanup_phase = "sync_staging_parent";
    sync_directory(&staging_dir).map_err(ApiError::internal)?;
    Ok(())
}
