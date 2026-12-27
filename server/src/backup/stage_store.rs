//! Restore receipts and durable job transitions for SQLite and PostgreSQL.

use std::{
    io::{Read, Write},
    path::Path,
};

use serde::{Deserialize, Serialize};
use sqlx::Row;

use crate::{ApiError, AppState};

use super::PgRestoreStageBinding;
use super::catalog::is_canonical_uuid;
use super::files::{
    create_private_file, open_regular_file, validate_private_restore_file_metadata,
};
use super::pg_tools::valid_pg_schema_identifier;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RestoreStageReceipt {
    pub(super) job_id: String,
    pub(super) archive_id: String,
    pub(super) archive_source: String,
    pub(super) archive_sha256: String,
    pub(super) generation: String,
    /// Absent only on stages created before activation required a second
    /// runtime-policy check. Such stages remain readable for discard/recovery
    /// but cannot be installed by the offline activation CLI.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(super) runtime_policy_sha256: Option<String>,
}

pub(super) const RESTORE_STAGE_RECEIPT_FILE: &str = ".atermius-restore-receipt.json";
pub(super) const RESTORE_STAGE_DATA_FILES: [&str; 3] =
    ["atermius.db", "auth-rate-limit.key", "instance-ed25519.key"];

pub(super) fn write_restore_stage_receipt(
    stage_dir: &Path,
    receipt: &RestoreStageReceipt,
) -> Result<(), ApiError> {
    let path = stage_dir.join(RESTORE_STAGE_RECEIPT_FILE);
    let bytes = serde_json::to_vec(receipt).map_err(ApiError::internal)?;
    let mut file = create_private_file(&path).map_err(ApiError::internal)?;
    file.write_all(&bytes).map_err(ApiError::internal)?;
    file.sync_all().map_err(ApiError::internal)?;
    Ok(())
}

pub(super) fn read_restore_stage_receipt(
    stage_dir: &Path,
) -> Result<RestoreStageReceipt, ApiError> {
    let path = stage_dir.join(RESTORE_STAGE_RECEIPT_FILE);
    let mut file = open_regular_file(&path, true).map_err(ApiError::internal)?;
    let metadata = file.metadata().map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&metadata)?;
    if metadata.len() > 2048 {
        return Err(ApiError::internal("restore stage receipt is invalid"));
    }
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.read_to_end(&mut bytes).map_err(ApiError::internal)?;
    let receipt: RestoreStageReceipt =
        serde_json::from_slice(&bytes).map_err(ApiError::internal)?;
    if !is_canonical_uuid(&receipt.job_id)
        || !is_canonical_uuid(&receipt.archive_id)
        || !matches!(receipt.archive_source.as_str(), "local" | "replica")
        || !is_canonical_uuid(&receipt.generation)
        || receipt.archive_sha256.len() != 64
        || !receipt
            .archive_sha256
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        || receipt
            .runtime_policy_sha256
            .as_ref()
            .is_some_and(|digest| {
                digest.len() != 64
                    || !digest
                        .bytes()
                        .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
            })
    {
        return Err(ApiError::internal("restore stage receipt is invalid"));
    }
    Ok(receipt)
}

pub(super) async fn persist_admin_restore_archive_digest(
    state: &crate::AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
) -> Result<(), ApiError> {
    if state.pg_sync_only {
        let pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
        let changed = sqlx::query(
            "UPDATE instance_admin_jobs SET archive_sha256=$1 \
             WHERE job_id=$2 AND action='restore' AND archive_id=$3 AND archive_source=$4 \
               AND status='running' AND (archive_sha256 IS NULL OR archive_sha256=$1)",
        )
        .bind(archive_sha256)
        .bind(job_id)
        .bind(archive_id)
        .bind(archive_source.as_str())
        .execute(pool)
        .await
        .map_err(ApiError::internal)?;
        if changed.rows_affected() != 1 {
            return Err(ApiError::internal(
                "restore archive digest could not be recorded",
            ));
        }
        return Ok(());
    }
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET archive_sha256=? \
         WHERE job_id=? AND action='restore' AND archive_id=? AND archive_source=? AND status='running' \
           AND (archive_sha256 IS NULL OR archive_sha256=?)",
    )
    .bind(archive_sha256)
    .bind(job_id)
    .bind(archive_id)
    .bind(archive_source.as_str())
    .bind(archive_sha256)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "restore archive digest could not be recorded",
        ));
    }
    tx.commit().await.map_err(ApiError::internal)
}

pub(super) async fn persist_admin_restore_stage_binding(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
    binding: &PgRestoreStageBinding,
) -> Result<(), ApiError> {
    if !state.pg_sync_only
        || !is_canonical_uuid(job_id)
        || !is_canonical_uuid(archive_id)
        || !is_canonical_uuid(&binding.binding_id)
        || !valid_pg_schema_identifier(&binding.schema)
        || !is_canonical_uuid(&binding.object_store_id)
        || binding.restored_objects < 0
        || binding.target_database_oid <= 0
        || binding.target_database_name.is_empty()
        || binding.target_database_name.len() > 63
        || binding.target_fingerprint.len() != 64
        || !binding
            .target_fingerprint
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            job_id = %job_id,
            failure = "binding_validation",
            "PostgreSQL restore target binding metadata rejected"
        );
        return Err(ApiError::internal(
            "PostgreSQL restore target binding is invalid",
        ));
    }
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET restore_stage_binding_id=$1::UUID, \
             restore_stage_target_fingerprint=$2,restore_stage_target_database_oid=$3, \
         restore_stage_target_database_name=$4,restore_stage_schema=$5, \
             restore_stage_object_store_id=$6,restore_stage_object_count=$7 \
         WHERE job_id=$8 AND action='restore' AND archive_id=$9 AND archive_source=$11 \
           AND archive_sha256=$10 AND status='running' AND restore_stage_status IS NULL \
           AND (restore_stage_binding_id IS NULL OR restore_stage_binding_id=$1::UUID) \
           AND (restore_stage_target_fingerprint IS NULL OR restore_stage_target_fingerprint=$2) \
           AND (restore_stage_target_database_oid IS NULL OR restore_stage_target_database_oid=$3) \
           AND (restore_stage_target_database_name IS NULL OR restore_stage_target_database_name=$4) \
           AND (restore_stage_schema IS NULL OR restore_stage_schema=$5) \
           AND (restore_stage_object_store_id IS NULL OR restore_stage_object_store_id=$6) \
           AND (restore_stage_object_count IS NULL OR restore_stage_object_count=$7)",
    )
    .bind(&binding.binding_id)
    .bind(&binding.target_fingerprint)
    .bind(binding.target_database_oid)
    .bind(&binding.target_database_name)
    .bind(&binding.schema)
    .bind(&binding.object_store_id)
    .bind(binding.restored_objects)
    .bind(job_id)
    .bind(archive_id)
    .bind(archive_sha256)
    .bind(archive_source.as_str())
    .execute(pool)
    .await
    .map_err(|error| {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            job_id = %job_id,
            failure = "binding_update_sql",
            sqlstate = error
                .as_database_error()
                .and_then(|database_error| database_error.code())
                .as_deref()
                .unwrap_or("none"),
            "PostgreSQL restore target binding update failed"
        );
        ApiError::internal(error)
    })?;
    if changed.rows_affected() != 1 {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            job_id = %job_id,
            failure = "binding_update_row_count",
            rows_affected = changed.rows_affected(),
            "PostgreSQL restore target binding update did not match one running restore"
        );
        return Err(ApiError::internal(
            "PostgreSQL restore target binding could not be recorded",
        ));
    }
    Ok(())
}

pub(super) async fn persist_admin_restore_stage_ready(
    state: &AppState,
    receipt: &RestoreStageReceipt,
) -> Result<(), ApiError> {
    if state.pg_sync_only {
        return Err(ApiError::internal(
            "PostgreSQL restore stage requires a durable target binding",
        ));
    }
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let job_matches: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM instance_admin_jobs \
         WHERE job_id=? AND action='restore' AND archive_id=? AND archive_source=? \
           AND archive_sha256=? AND status IN ('running','succeeded')",
    )
    .bind(&receipt.job_id)
    .bind(&receipt.archive_id)
    .bind(&receipt.archive_source)
    .bind(&receipt.archive_sha256)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if job_matches != 1 {
        return Err(ApiError::internal(
            "restore stage receipt does not match its durable job",
        ));
    }

    sqlx::query(
        "INSERT OR IGNORE INTO instance_admin_restore_stages(restore_job_id,generation,status,ready_at) \
         VALUES(?,?,'ready',?)",
    )
    .bind(&receipt.job_id)
    .bind(&receipt.generation)
    .bind(crate::now_rfc3339())
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let row = sqlx::query(
        "SELECT generation,status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&receipt.job_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if row.get::<String, _>("generation") != receipt.generation
        || row.get::<String, _>("status") != "ready"
    {
        return Err(ApiError::internal(
            "restore stage lifecycle does not match its published receipt",
        ));
    }
    tx.commit().await.map_err(ApiError::internal)
}

pub(super) async fn persist_pg_admin_restore_stage_ready(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    archive_sha256: &str,
    generation: &str,
    binding: &PgRestoreStageBinding,
) -> Result<(), ApiError> {
    if !state.pg_sync_only || !is_canonical_uuid(generation) || binding.schema.is_empty() {
        return Err(ApiError::internal(
            "PostgreSQL restore stage metadata is invalid",
        ));
    }
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET restore_stage_status='ready', \
            restore_stage_ready_at=COALESCE(restore_stage_ready_at,clock_timestamp()), \
            restore_stage_generation=$1 \
         WHERE job_id=$2 AND action='restore' AND archive_id=$3 AND archive_source=$12 \
           AND archive_sha256=$4 AND status IN ('running','succeeded') \
           AND (restore_stage_status IS NULL OR restore_stage_status='ready') \
           AND (restore_stage_generation IS NULL OR restore_stage_generation=$1) \
           AND restore_stage_binding_id=$5::UUID \
           AND restore_stage_target_fingerprint=$6 \
           AND restore_stage_target_database_oid=$7 \
           AND restore_stage_target_database_name=$8 \
           AND restore_stage_schema=$9 \
           AND restore_stage_object_store_id=$10 \
           AND restore_stage_object_count=$11",
    )
    .bind(generation)
    .bind(job_id)
    .bind(archive_id)
    .bind(archive_sha256)
    .bind(&binding.binding_id)
    .bind(&binding.target_fingerprint)
    .bind(binding.target_database_oid)
    .bind(&binding.target_database_name)
    .bind(&binding.schema)
    .bind(&binding.object_store_id)
    .bind(binding.restored_objects)
    .bind(archive_source.as_str())
    .execute(pool)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "PostgreSQL restore stage does not match its durable job",
        ));
    }
    Ok(())
}
