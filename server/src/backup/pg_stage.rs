//! Coordinate PostgreSQL activation, rollback fencing and discard under target session locks.

mod files;
mod validation;

use std::{fs, str::FromStr};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{Connection, PgConnection, Row, postgres::PgConnectOptions};
use uuid::Uuid;

use crate::{ApiError, AppState};

use super::PgRestoreStageBinding;
use super::catalog::{is_canonical_uuid, restore_stage_archive_dir};
use super::files::ensure_path_outside_data_dir;
use super::pg_tools::{pg_restore_target_fingerprint, valid_pg_schema_identifier};
use super::stage_files::{
    ensure_restore_staging_dir_if_present, validate_private_directory_metadata,
};
use files::{
    read_pg_restore_stage_receipt, remove_pg_restore_stage_files, validate_pg_restore_stage_files,
};
use validation::{
    pg_restore_schema_external_dependency_count, validate_pg_restore_control_schema,
    validate_pg_restore_stage_object_references, validate_pg_restored_application_schema,
};

pub(super) const PG_RESTORE_CONTROL_SCHEMA: &str = "atermius_restore_control";
pub(super) const PG_RESTORE_CONTROL_TABLE: &str = "stage_binding";

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct PgRestoreStageReceipt {
    pub(super) format_version: u16,
    pub(super) job_id: String,
    pub(super) archive_id: String,
    pub(super) archive_sha256: String,
    pub(super) generation: String,
    pub(super) schema: String,
    pub(super) object_store_id: String,
    pub(super) restored_objects: usize,
    pub(super) binding_id: String,
    pub(super) target_fingerprint: String,
    pub(super) target_database_oid: i64,
    pub(super) target_database_name: String,
}

struct PgRestoreStageDiscardMetadata {
    status: String,
    archive_id: String,
    archive_sha256: String,
    generation: String,
    binding: PgRestoreStageBinding,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct PgRestoreControlActivation {
    activation_supported: bool,
    rollback_fence_supported: bool,
    activated_at: Option<chrono::DateTime<chrono::Utc>>,
    rollback_started_at: Option<chrono::DateTime<chrono::Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgRestoreStageActivationResult {
    pub status: String,
    pub job_id: String,
    pub target_database_name: String,
    pub target_database_oid: i64,
    pub schema: String,
    pub generation: String,
    pub object_store_id: String,
    pub restored_objects: i64,
    pub activation_timestamp: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgRestoreStageRollbackFenceResult {
    pub status: String,
    pub job_id: String,
    pub target_database_name: String,
    pub target_database_oid: i64,
    pub schema: String,
    pub generation: String,
    pub object_store_id: String,
    pub restored_objects: i64,
    pub rollback_timestamp: Option<String>,
}

struct PgRestoreStageTargetGuard {
    connection: Option<PgConnection>,
    lock_key: i64,
    metadata: PgRestoreStageDiscardMetadata,
    control: PgRestoreControlActivation,
}

impl PgRestoreStageTargetGuard {
    async fn commit(mut self) -> Result<(), ApiError> {
        let mut connection = self.connection.take().ok_or_else(|| {
            ApiError::internal("PostgreSQL restore-stage target lock is unavailable")
        })?;
        sqlx::query("COMMIT")
            .execute(&mut connection)
            .await
            .map_err(ApiError::internal)?;
        let unlocked: bool = sqlx::query_scalar("SELECT pg_advisory_unlock($1)")
            .bind(self.lock_key)
            .fetch_one(&mut connection)
            .await
            .map_err(ApiError::internal)?;
        if !unlocked {
            return Err(ApiError::internal(
                "PostgreSQL restore-stage target lock could not be released",
            ));
        }
        connection.close().await.map_err(ApiError::internal)
    }
}

/// Owns a target session lock across application-schema cleanup, source-ledger
/// finalization, and final control-marker removal.
pub(crate) struct PgRestoreStageDiscardGuard {
    connection: Option<PgConnection>,
    lock_key: i64,
    schema: String,
    control_schema_present: bool,
    app_schema_present: bool,
}

impl PgRestoreStageDiscardGuard {
    pub(crate) async fn discard_stage_files(
        &mut self,
        state: &AppState,
        job_id: &str,
    ) -> Result<(), ApiError> {
        let Some(connection) = self.connection.as_mut() else {
            tracing::warn!(
                target: crate::backup::LOG_TARGET,
                job_id = %job_id,
                failure = "target_cleanup_connection_missing",
                "PostgreSQL restore target cleanup lost its locked connection"
            );
            return Err(ApiError::internal(
                "PostgreSQL restore discard lock is unavailable",
            ));
        };
        if self.app_schema_present {
            let quoted_schema = format!("\"{}\"", self.schema);
            // A non-empty schema requires CASCADE even when every contained
            // object belongs to this isolated stage. The preflight inventory
            // rejects dependencies whose objects live outside the schema.
            sqlx::query(&format!("DROP SCHEMA {quoted_schema} CASCADE"))
                .execute(&mut *connection)
                .await
                .map_err(|error| {
                    tracing::warn!(
                        target: crate::backup::LOG_TARGET,
                        job_id = %job_id,
                        failure = "drop_application_schema",
                        sqlstate = error
                            .as_database_error()
                            .and_then(|database_error| database_error.code())
                            .as_deref()
                            .unwrap_or("none"),
                        "PostgreSQL restore application schema cleanup failed"
                    );
                    ApiError::conflict(
                        "RESTORE_STAGE_UNAVAILABLE",
                        "the isolated PostgreSQL restore target contains dependent objects",
                    )
                })?;
            self.app_schema_present = false;
        }
        remove_pg_restore_stage_files(state, job_id).await
    }

    /// Commit removal of the restored application schema while retaining its
    /// target-side marker for crash recovery and target reservation.
    pub(crate) async fn commit_application_cleanup(&mut self) -> Result<(), ApiError> {
        let connection = self
            .connection
            .as_mut()
            .ok_or_else(|| ApiError::internal("PostgreSQL restore discard lock is unavailable"))?;
        sqlx::query("COMMIT")
            .execute(&mut *connection)
            .await
            .map_err(ApiError::internal)?;
        sqlx::query("BEGIN ISOLATION LEVEL SERIALIZABLE")
            .execute(&mut *connection)
            .await
            .map_err(ApiError::internal)?;
        Ok(())
    }

    pub(crate) async fn commit(mut self) -> Result<(), ApiError> {
        let mut connection = self
            .connection
            .take()
            .ok_or_else(|| ApiError::internal("PostgreSQL restore discard lock is unavailable"))?;
        if self.control_schema_present {
            sqlx::query(&format!(
                "DROP TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} RESTRICT"
            ))
            .execute(&mut connection)
            .await
            .map_err(|_| {
                ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "the isolated PostgreSQL restore target contains unexpected control dependencies",
                )
            })?;
            sqlx::query(&format!(
                "DROP SCHEMA {PG_RESTORE_CONTROL_SCHEMA} RESTRICT"
            ))
            .execute(&mut connection)
            .await
            .map_err(|_| {
                ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "the isolated PostgreSQL restore target contains unexpected control objects",
                )
            })?;
        }
        sqlx::query("COMMIT")
            .execute(&mut connection)
            .await
            .map_err(ApiError::internal)?;
        let unlocked: bool = sqlx::query_scalar("SELECT pg_advisory_unlock($1)")
            .bind(self.lock_key)
            .fetch_one(&mut connection)
            .await
            .map_err(ApiError::internal)?;
        if !unlocked {
            return Err(ApiError::internal(
                "PostgreSQL restore discard lock could not be released",
            ));
        }
        connection.close().await.map_err(ApiError::internal)
    }
}

/// Mark an already promoted PostgreSQL restore target as activated. This
/// command intentionally reads its job binding from the private stage receipt
/// so it remains usable after the coordinator switches the active PG URL to
/// the restored database and moves the staging URL elsewhere.
pub async fn activate_pg_restore_stage(
    state: &AppState,
    job_id: &str,
) -> Result<PgRestoreStageActivationResult, ApiError> {
    let mut target =
        prepare_pg_restore_stage_target(state, job_id, "RESTORE_STAGE_ACTIVATION_IN_PROGRESS")
            .await?;
    if !target.control.activation_supported || !target.control.rollback_fence_supported {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_ACTIVATION_UNSUPPORTED",
            "this legacy PostgreSQL restore marker cannot record activation safely",
        ));
    }
    if target.control.rollback_started_at.is_some() {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_ROLLBACK_FENCED",
            "the PostgreSQL restore stage has been fenced for rollback",
        ));
    }
    let already_activated = target.control.activated_at.is_some();
    let activated_at: chrono::DateTime<chrono::Utc> =
        sqlx::query_scalar(&format!(
            "UPDATE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} \
         SET activated_at=COALESCE(activated_at,clock_timestamp()) WHERE singleton=1 \
         RETURNING activated_at"
        ))
        .fetch_one(target.connection.as_mut().ok_or_else(|| {
            ApiError::internal("PostgreSQL restore-stage target lock is unavailable")
        })?)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the PostgreSQL restore target activation marker could not be persisted",
            )
        })?;
    let metadata = &target.metadata;
    let result = PgRestoreStageActivationResult {
        status: if already_activated {
            "already_activated".to_owned()
        } else {
            "activated".to_owned()
        },
        job_id: job_id.to_owned(),
        target_database_name: metadata.binding.target_database_name.clone(),
        target_database_oid: metadata.binding.target_database_oid,
        schema: metadata.binding.schema.clone(),
        generation: metadata.generation.clone(),
        object_store_id: metadata.binding.object_store_id.clone(),
        restored_objects: metadata.binding.restored_objects,
        activation_timestamp: activated_at.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
    };
    target.commit().await?;
    Ok(result)
}

pub async fn fence_pg_restore_stage_rollback(
    state: &AppState,
    job_id: &str,
) -> Result<PgRestoreStageRollbackFenceResult, ApiError> {
    let mut target =
        prepare_pg_restore_stage_target(state, job_id, "RESTORE_STAGE_ROLLBACK_FENCE_IN_PROGRESS")
            .await?;
    if !target.control.activation_supported || !target.control.rollback_fence_supported {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_ROLLBACK_FENCE_UNSUPPORTED",
            "this legacy PostgreSQL restore marker cannot record a rollback fence safely",
        ));
    }
    let status = if target.control.activated_at.is_some() {
        "activated"
    } else if target.control.rollback_started_at.is_some() {
        "already_fenced"
    } else {
        "fenced"
    };
    let rollback_started_at = match status {
        "fenced" => Some(
            sqlx::query_scalar(&format!(
                "UPDATE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} \
                 SET rollback_started_at=COALESCE(rollback_started_at,clock_timestamp()) \
                 WHERE singleton=1 RETURNING rollback_started_at"
            ))
            .fetch_one(target.connection.as_mut().ok_or_else(|| {
                ApiError::internal("PostgreSQL restore-stage target lock is unavailable")
            })?)
            .await
            .map_err(|_| {
                ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "the PostgreSQL restore target rollback fence could not be persisted",
                )
            })?,
        ),
        "already_fenced" => target.control.rollback_started_at,
        // An activated target is terminal for this operation. Keep the
        // coordinator's `activated` result timestamp null by contract.
        "activated" => None,
        _ => unreachable!("rollback fence status is selected above"),
    };
    let metadata = &target.metadata;
    let rollback_timestamp = rollback_started_at
        .map(|timestamp| timestamp.to_rfc3339_opts(chrono::SecondsFormat::Millis, true));
    let result = PgRestoreStageRollbackFenceResult {
        status: status.to_owned(),
        job_id: job_id.to_owned(),
        target_database_name: metadata.binding.target_database_name.clone(),
        target_database_oid: metadata.binding.target_database_oid,
        schema: metadata.binding.schema.clone(),
        generation: metadata.generation.clone(),
        object_store_id: metadata.binding.object_store_id.clone(),
        restored_objects: metadata.binding.restored_objects,
        rollback_timestamp,
    };
    target.commit().await?;
    Ok(result)
}

async fn prepare_pg_restore_stage_target(
    state: &AppState,
    job_id: &str,
    lock_conflict_code: &'static str,
) -> Result<PgRestoreStageTargetGuard, ApiError> {
    if !state.pg_sync_only || !crate::is_canonical_uuid(job_id) {
        return Err(ApiError::not_found());
    }
    let metadata = load_pg_restore_stage_activation_metadata(state, job_id)?;
    let runtime = crate::pg_sync_runtime::PgSyncRuntimeConfig::from_env()?
        .ok_or_else(|| ApiError::not_found())?;
    if runtime.schema != metadata.binding.schema
        || pg_restore_target_fingerprint(&runtime.database_url)
            != metadata.binding.target_fingerprint
    {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the active PostgreSQL runtime does not match this restore stage",
        ));
    }

    let options = PgConnectOptions::from_str(&runtime.database_url)
        .map_err(|_| {
            ApiError::conflict(
                "RESTORE_TARGET_UNAVAILABLE",
                "the active PostgreSQL restore target is unavailable",
            )
        })?
        .options([("search_path", format!("\"{}\"", runtime.schema))]);
    let mut connection = tokio::time::timeout(
        std::time::Duration::from_secs(12),
        PgConnection::connect_with(&options),
    )
    .await
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the active PostgreSQL restore target is unavailable",
        )
    })?
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the active PostgreSQL restore target is unavailable",
        )
    })?;
    sqlx::query("BEGIN ISOLATION LEVEL SERIALIZABLE")
        .execute(&mut connection)
        .await
        .map_err(ApiError::internal)?;
    let lock_key = pg_restore_discard_lock_key(&metadata.binding.binding_id)?;
    let lock_acquired: bool = sqlx::query_scalar("SELECT pg_try_advisory_lock($1)")
        .bind(lock_key)
        .fetch_one(&mut connection)
        .await
        .map_err(ApiError::internal)?;
    if !lock_acquired {
        return Err(ApiError::conflict(
            lock_conflict_code,
            "another operation holds the PostgreSQL restore-stage target lock",
        ));
    }

    let target_identity = sqlx::query(
        "SELECT current_database() AS database_name, \
                (SELECT oid::BIGINT FROM pg_database WHERE datname=current_database()) AS database_oid",
    )
    .fetch_one(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    let database_name: String = target_identity
        .try_get("database_name")
        .map_err(ApiError::internal)?;
    let database_oid: i64 = target_identity
        .try_get("database_oid")
        .map_err(ApiError::internal)?;
    if database_name != metadata.binding.target_database_name
        || database_oid != metadata.binding.target_database_oid
    {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the active PostgreSQL restore database identity changed",
        ));
    }

    let custom_schemas: Vec<String> = sqlx::query_scalar(
        "SELECT nspname FROM pg_namespace \
         WHERE nspname NOT IN ('public','information_schema') AND nspname !~ '^pg_' \
         ORDER BY nspname",
    )
    .fetch_all(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    let app_schema_present = custom_schemas
        .iter()
        .any(|name| name == &metadata.binding.schema);
    let control_schema_present = custom_schemas
        .iter()
        .any(|name| name == PG_RESTORE_CONTROL_SCHEMA);
    if custom_schemas
        .iter()
        .any(|name| name != &metadata.binding.schema && name != PG_RESTORE_CONTROL_SCHEMA)
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the active PostgreSQL restore target contains unexpected schemas",
        ));
    }
    let public_relations: i64 = sqlx::query_scalar(
        "SELECT COUNT(*)::BIGINT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace \
         WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','S','f')",
    )
    .fetch_one(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    if public_relations != 0 || !app_schema_present || !control_schema_present {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the active PostgreSQL restore target does not match its durable stage",
        ));
    }

    let control = validate_pg_restore_control_schema(&mut connection, job_id, &metadata).await?;
    validate_pg_restored_application_schema(&mut connection, &metadata).await?;
    validate_pg_restore_stage_object_references(&mut connection, state, job_id, &metadata).await?;
    if pg_restore_schema_external_dependency_count(&mut connection, &metadata.binding.schema)
        .await?
        != 0
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the active PostgreSQL restore schema has dependent objects outside the stage",
        ));
    }
    validate_pg_restore_stage_files(state, job_id, &metadata, false)?;
    Ok(PgRestoreStageTargetGuard {
        connection: Some(connection),
        lock_key,
        metadata,
        control,
    })
}

pub(crate) async fn prepare_pg_restore_stage_discard(
    state: &AppState,
    job_id: &str,
    allow_partial: bool,
) -> Result<super::PgRestoreStageDiscardGuard, ApiError> {
    let metadata = load_pg_restore_stage_discard_metadata(state, job_id).await?;
    if !matches!(
        metadata.status.as_str(),
        "ready" | "discarding" | "discarded"
    ) || (!allow_partial && metadata.status != "ready")
        || (allow_partial && metadata.status == "ready")
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_NOT_READY",
            "the PostgreSQL restore stage is not ready to discard",
        ));
    }
    let target_url = std::env::var("ATERMIUS_PG_RESTORE_TARGET_URL")
        .ok()
        .filter(|value| !value.is_empty())
        .ok_or_else(|| {
            ApiError::conflict(
                "RESTORE_TARGET_UNAVAILABLE",
                "the isolated PostgreSQL restore target is not configured",
            )
        })?;
    if pg_restore_target_fingerprint(&target_url) != metadata.binding.target_fingerprint {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the configured PostgreSQL restore target does not match this stage",
        ));
    }
    let archive_dir = restore_stage_archive_dir(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&archive_dir)?;
    if let Some(staging_dir) = staging_dir.as_ref() {
        let stage_path = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
        ensure_path_outside_data_dir(&state.config.data_dir, &stage_path)?;
    }

    let options = PgConnectOptions::from_str(&target_url).map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })?;
    let mut connection = tokio::time::timeout(
        std::time::Duration::from_secs(12),
        PgConnection::connect_with(&options),
    )
    .await
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })?
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })?;
    sqlx::query("BEGIN ISOLATION LEVEL SERIALIZABLE")
        .execute(&mut connection)
        .await
        .map_err(ApiError::internal)?;
    let lock_key = pg_restore_discard_lock_key(&metadata.binding.binding_id)?;
    let lock_acquired: bool = sqlx::query_scalar("SELECT pg_try_advisory_lock($1)")
        .bind(lock_key)
        .fetch_one(&mut connection)
        .await
        .map_err(ApiError::internal)?;
    if !lock_acquired {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_DISCARD_IN_PROGRESS",
            "another server node is already discarding this PostgreSQL restore stage",
        ));
    }

    let target_identity = sqlx::query(
        "SELECT current_database() AS database_name, \
                (SELECT oid::BIGINT FROM pg_database WHERE datname=current_database()) AS database_oid",
    )
    .fetch_one(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    let database_name: String = target_identity
        .try_get("database_name")
        .map_err(ApiError::internal)?;
    let database_oid: i64 = target_identity
        .try_get("database_oid")
        .map_err(ApiError::internal)?;
    if database_name != metadata.binding.target_database_name
        || database_oid != metadata.binding.target_database_oid
    {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the configured PostgreSQL restore database identity changed",
        ));
    }

    let custom_schemas: Vec<String> = sqlx::query_scalar(
        "SELECT nspname FROM pg_namespace \
         WHERE nspname NOT IN ('public','information_schema') AND nspname !~ '^pg_' \
         ORDER BY nspname",
    )
    .fetch_all(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    let app_schema_present = custom_schemas
        .iter()
        .any(|name| name == &metadata.binding.schema);
    let control_schema_present = custom_schemas
        .iter()
        .any(|name| name == PG_RESTORE_CONTROL_SCHEMA);
    if custom_schemas
        .iter()
        .any(|name| name != &metadata.binding.schema && name != PG_RESTORE_CONTROL_SCHEMA)
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore target contains unexpected schemas",
        ));
    }
    let public_relations: i64 = sqlx::query_scalar(
        "SELECT COUNT(*)::BIGINT FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace \
         WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','S','f')",
    )
    .fetch_one(&mut connection)
    .await
    .map_err(ApiError::internal)?;
    if public_relations != 0 {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore target contains unexpected public objects",
        ));
    }

    if control_schema_present {
        let control =
            validate_pg_restore_control_schema(&mut connection, job_id, &metadata).await?;
        if control.activated_at.is_some() {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_ACTIVATED",
                "the PostgreSQL restore stage has been activated and cannot be discarded",
            ));
        }
    }
    if app_schema_present {
        if !control_schema_present {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the isolated PostgreSQL restore target binding marker is missing",
            ));
        }
        validate_pg_restored_application_schema(&mut connection, &metadata).await?;
        let external_dependents =
            pg_restore_schema_external_dependency_count(&mut connection, &metadata.binding.schema)
                .await?;
        if external_dependents != 0 {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the isolated PostgreSQL restore schema has dependent objects outside the stage",
            ));
        }
    } else if !allow_partial || !custom_schemas.is_empty() && !control_schema_present {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore target does not match its durable stage",
        ));
    }
    validate_pg_restore_stage_files(state, job_id, &metadata, allow_partial)?;

    Ok(PgRestoreStageDiscardGuard {
        connection: Some(connection),
        lock_key,
        schema: metadata.binding.schema,
        control_schema_present,
        app_schema_present,
    })
}

pub(super) fn pg_restore_discard_lock_key(binding_id: &str) -> Result<i64, ApiError> {
    let parsed = Uuid::parse_str(binding_id).map_err(ApiError::internal)?;
    if parsed.to_string() != binding_id {
        return Err(ApiError::internal(
            "PostgreSQL restore binding id is invalid",
        ));
    }
    let mut hasher = Sha256::new();
    hasher.update(b"atermius/pg-restore-stage-discard/v1\0");
    hasher.update(parsed.as_bytes());
    let digest = hasher.finalize();
    let bytes: [u8; 8] = digest[..8]
        .try_into()
        .map_err(|_| ApiError::internal("PostgreSQL restore lock key is invalid"))?;
    Ok(i64::from_be_bytes(bytes))
}

fn load_pg_restore_stage_activation_metadata(
    state: &AppState,
    job_id: &str,
) -> Result<PgRestoreStageDiscardMetadata, ApiError> {
    let archive_dir = restore_stage_archive_dir(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&archive_dir)?.ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage files are unavailable",
        )
    })?;
    let stage_dir = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
    ensure_path_outside_data_dir(&state.config.data_dir, &stage_dir)?;
    let stage_metadata = fs::symlink_metadata(&stage_dir).map_err(|_| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage files are unavailable",
        )
    })?;
    validate_private_directory_metadata(&stage_metadata)?;
    let receipt = read_pg_restore_stage_receipt(&stage_dir.join("postgres-restore-receipt.json"))?;
    if receipt.job_id != job_id {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore receipt does not match the requested job",
        ));
    }
    let restored_objects = i64::try_from(receipt.restored_objects).map_err(|_| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore receipt object count is invalid",
        )
    })?;
    let binding = PgRestoreStageBinding {
        binding_id: receipt.binding_id,
        target_fingerprint: receipt.target_fingerprint,
        target_database_oid: receipt.target_database_oid,
        target_database_name: receipt.target_database_name,
        schema: receipt.schema,
        object_store_id: receipt.object_store_id,
        restored_objects,
    };
    if receipt.format_version != 1
        || !is_canonical_uuid(&receipt.archive_id)
        || !is_canonical_uuid(&receipt.generation)
        || !is_canonical_uuid(&binding.binding_id)
        || !is_canonical_uuid(&binding.object_store_id)
        || !valid_pg_schema_identifier(&binding.schema)
        || binding.schema == PG_RESTORE_CONTROL_SCHEMA
        || binding.restored_objects < 0
        || binding.target_database_oid <= 0
        || binding.target_database_name.is_empty()
        || binding.target_database_name.len() > 63
        || binding.target_fingerprint.len() != 64
        || !binding
            .target_fingerprint
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        || receipt.archive_sha256.len() != 64
        || !receipt
            .archive_sha256
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore receipt is invalid",
        ));
    }
    Ok(PgRestoreStageDiscardMetadata {
        status: "ready".to_owned(),
        archive_id: receipt.archive_id,
        archive_sha256: receipt.archive_sha256,
        generation: receipt.generation,
        binding,
    })
}

async fn load_pg_restore_stage_discard_metadata(
    state: &AppState,
    job_id: &str,
) -> Result<PgRestoreStageDiscardMetadata, ApiError> {
    if !state.pg_sync_only || !is_canonical_uuid(job_id) {
        return Err(ApiError::not_found());
    }
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
    let row = sqlx::query(
        "SELECT action,status,result_code,archive_id,archive_source,archive_sha256, \
                restore_stage_status,restore_stage_generation,restore_stage_binding_id::TEXT AS binding_id, \
                restore_stage_target_fingerprint,restore_stage_target_database_oid, \
                restore_stage_target_database_name,restore_stage_schema,restore_stage_object_store_id, \
                restore_stage_object_count \
         FROM instance_admin_jobs WHERE job_id=$1",
    )
    .bind(job_id)
    .fetch_optional(pool)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::not_found)?;
    let job_status: String = row.try_get("status").map_err(ApiError::internal)?;
    let result_code: Option<String> = row.try_get("result_code").map_err(ApiError::internal)?;
    let stage_status: Option<String> = row
        .try_get("restore_stage_status")
        .map_err(ApiError::internal)?;
    let restore_job_ready = (job_status == "succeeded"
        && result_code.as_deref() == Some("completed"))
        || (job_status == "interrupted"
            && result_code.as_deref() == Some("interrupted")
            && matches!(
                stage_status.as_deref(),
                Some("ready" | "discarding" | "discarded")
            ));
    let archive_source: Option<String> =
        row.try_get("archive_source").map_err(ApiError::internal)?;
    if row
        .try_get::<String, _>("action")
        .map_err(ApiError::internal)?
        != "restore"
        || !restore_job_ready
        || !matches!(archive_source.as_deref(), Some("local" | "replica"))
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_NOT_READY",
            "the PostgreSQL restore stage is not ready to discard",
        ));
    }
    let status: String = stage_status.ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_NOT_READY",
            "the PostgreSQL restore stage is not ready to discard",
        )
    })?;
    let archive_id: String = row
        .try_get::<Option<String>, _>("archive_id")
        .map_err(ApiError::internal)?
        .ok_or_else(|| ApiError::internal("completed PostgreSQL restore job has no archive id"))?;
    let archive_sha256: String = row
        .try_get::<Option<String>, _>("archive_sha256")
        .map_err(ApiError::internal)?
        .ok_or_else(|| {
            ApiError::internal("completed PostgreSQL restore job has no archive digest")
        })?;
    let generation: String = row
        .try_get::<Option<String>, _>("restore_stage_generation")
        .map_err(ApiError::internal)?
        .ok_or_else(|| ApiError::internal("completed PostgreSQL restore job has no generation"))?;
    let binding = PgRestoreStageBinding {
        binding_id: row
            .try_get::<Option<String>, _>("binding_id")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "this PostgreSQL restore stage predates target binding and cannot be discarded safely",
            ))?,
        target_fingerprint: row
            .try_get::<Option<String>, _>("restore_stage_target_fingerprint")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
        target_database_oid: row
            .try_get::<Option<i64>, _>("restore_stage_target_database_oid")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
        target_database_name: row
            .try_get::<Option<String>, _>("restore_stage_target_database_name")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
        schema: row
            .try_get::<Option<String>, _>("restore_stage_schema")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
        object_store_id: row
            .try_get::<Option<String>, _>("restore_stage_object_store_id")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
        restored_objects: row
            .try_get::<Option<i64>, _>("restore_stage_object_count")
            .map_err(ApiError::internal)?
            .ok_or_else(|| ApiError::internal("PostgreSQL restore target binding is incomplete"))?,
    };
    if !is_canonical_uuid(&archive_id)
        || !is_canonical_uuid(&generation)
        || !is_canonical_uuid(&binding.binding_id)
        || !is_canonical_uuid(&binding.object_store_id)
        || !valid_pg_schema_identifier(&binding.schema)
        || binding.schema == PG_RESTORE_CONTROL_SCHEMA
        || binding.restored_objects < 0
        || binding.target_database_oid <= 0
        || binding.target_database_name.is_empty()
        || binding.target_database_name.len() > 63
        || binding.target_fingerprint.len() != 64
        || !binding
            .target_fingerprint
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        || archive_sha256.len() != 64
        || !archive_sha256
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    {
        return Err(ApiError::internal(
            "PostgreSQL restore stage metadata is invalid",
        ));
    }
    Ok(PgRestoreStageDiscardMetadata {
        status,
        archive_id,
        archive_sha256,
        generation,
        binding,
    })
}
