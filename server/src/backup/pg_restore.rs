//! Restore a PostgreSQL archive into an isolated target and bind it to the source job.

use std::fs;

use base64::Engine;
use sha2::{Digest, Sha256};
use sqlx::{PgPool, Row};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{ApiError, AppState, secure_file};

use super::catalog::{is_canonical_uuid, resolved_pg_server_generated_restore_sources};
use super::files::{
    TempDirectory, create_private_dir, ensure_path_outside_data_dir,
    publish_admin_restore_noreplace, sync_directory, write_private_file,
};
use super::pg_archive::{PgArchiveMetadata, PgArchiveObject, verify_postgres_archive_metadata};
use super::pg_migrations::{
    supported_pg_archive_schema_version, upgrade_restored_postgres_archive,
};
use super::pg_stage::{PG_RESTORE_CONTROL_SCHEMA, PG_RESTORE_CONTROL_TABLE, PgRestoreStageReceipt};
use super::pg_tools::{
    connect_postgres_target, pg_restore_target_fingerprint, postgres_restore_target_identity,
    postgres_restore_target_ready, run_pg_restore, valid_pg_schema_identifier,
    write_pg_service_config,
};
use super::stage_files::{
    ensure_restore_source_path_absent, ensure_restore_stage_paths_absent,
    ensure_restore_staging_dir,
};
use super::stage_store::{
    persist_admin_restore_archive_digest, persist_admin_restore_stage_binding,
    persist_pg_admin_restore_stage_ready,
};
use super::{
    PG_BACKUP_SCHEMA_VERSION, PgRestoreStageBinding, configured_backup_paths,
    is_pg_object_archive_name, open_and_hash_generated_archive, read_encrypted_archive,
};

pub(super) async fn run_configured_pg_admin_restore_stage(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
) -> Result<(), ApiError> {
    let mut phase = "validate_restore_source";
    let result = run_configured_pg_admin_restore_stage_inner(
        state,
        job_id,
        archive_id,
        archive_source,
        &mut phase,
    )
    .await;
    if let Err(error) = &result {
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            job_id = %job_id,
            restore_phase = phase,
            error_code = %error.body.code,
            "PostgreSQL restore stage operation failed"
        );
    }
    result
}

async fn run_configured_pg_admin_restore_stage_inner(
    state: &AppState,
    job_id: &str,
    archive_id: &str,
    archive_source: crate::backup_replication::ArchiveSource,
    phase: &mut &'static str,
) -> Result<(), ApiError> {
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
    let runtime = crate::pg_sync_runtime::PgSyncRuntimeConfig::from_env()?
        .ok_or_else(|| ApiError::internal("PostgreSQL restore runtime is unavailable"))?;
    if runtime.schema == "public"
        || runtime.schema == "information_schema"
        || runtime.schema == PG_RESTORE_CONTROL_SCHEMA
        || runtime.schema.starts_with("pg_")
    {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "PostgreSQL restore staging requires a dedicated application schema",
        ));
    }
    *phase = "validate_isolated_target";
    let settings = configured_backup_paths(&state.config)?;
    let target_url = std::env::var("ATERMIUS_PG_RESTORE_TARGET_URL")
        .ok()
        .filter(|value| !value.is_empty())
        .ok_or_else(|| {
            ApiError::conflict(
                "RESTORE_TARGET_UNAVAILABLE",
                "an isolated PostgreSQL restore target is not configured",
            )
        })?;
    if !postgres_restore_target_ready(pool, &target_url).await {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable or not empty",
        ));
    }
    let target_identity = postgres_restore_target_identity(&target_url).await?;
    *phase = "resolve_archive_source";
    let staging_dir = ensure_restore_staging_dir(&settings.archive_dir)?;
    let target = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
    let temporary = staging_dir.join(format!("atermius-pg-restore-{job_id}.staging"));
    ensure_restore_stage_paths_absent(&target, &temporary)?;
    ensure_path_outside_data_dir(&state.config.data_dir, &target)?;
    let (archive_path, _remote_archive_guard) = match archive_source {
        crate::backup_replication::ArchiveSource::Local => {
            let path = resolved_pg_server_generated_restore_sources(state, &settings)
                .await?
                .into_iter()
                .find(|(source, _)| source.archive_id == archive_id && source.source == "local")
                .map(|(_, path)| path)
                .ok_or_else(|| {
                    ApiError::conflict(
                        "RESTORE_SOURCE_UNAVAILABLE",
                        "the selected PostgreSQL backup is unavailable for restore",
                    )
                })?;
            (path, None)
        }
        crate::backup_replication::ArchiveSource::Replica => {
            let source_path = staging_dir.join(format!("atermius-pg-restore-{job_id}.source.atb"));
            ensure_restore_source_path_absent(&source_path)?;
            ensure_path_outside_data_dir(&state.config.data_dir, &source_path)?;
            let Some((expected_bytes, expected_sha256)) =
                crate::backup_replication::replica_archive_metadata(state, archive_id).await?
            else {
                return Err(ApiError::conflict(
                    "RESTORE_SOURCE_UNAVAILABLE",
                    "the selected PostgreSQL backup is unavailable for restore",
                ));
            };
            let (downloaded, _, _) = crate::backup_replication::download_replica_archive(
                state,
                archive_id,
                &source_path,
                expected_bytes,
                &expected_sha256,
            )
            .await?;
            (downloaded.0.clone(), Some(downloaded))
        }
    };
    *phase = "prepare_stage_directory";
    create_private_dir(&temporary).map_err(ApiError::internal)?;
    let stage_guard = TempDirectory(temporary.clone());

    *phase = "decrypt_and_validate_archive";
    let backup_key = Zeroizing::new(secure_file::read_private_key(&settings.key_file)?);
    let (archive, archive_sha256) = open_and_hash_generated_archive(&archive_path)?;
    let manifest =
        read_encrypted_archive(archive, &backup_key, &temporary).map_err(ApiError::internal)?;
    drop(_remote_archive_guard);
    verify_postgres_archive_metadata(&manifest, &temporary).await?;
    let metadata_bytes =
        fs::read(temporary.join("postgres-metadata.json")).map_err(ApiError::internal)?;
    let metadata: PgArchiveMetadata = serde_json::from_slice(&metadata_bytes)
        .map_err(|_| ApiError::internal("PostgreSQL backup metadata is invalid"))?;
    if !supported_pg_archive_schema_version(manifest.migration_version)
        || metadata.schema != runtime.schema
        || !valid_pg_schema_identifier(&metadata.schema)
    {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "PostgreSQL backup schema differs from the configured instance schema",
        ));
    }
    let signing_key_bytes = Zeroizing::new(secure_file::read_private_key(
        &temporary.join("instance-ed25519.key"),
    )?);
    let auth_rate_key = Zeroizing::new(secure_file::read_private_key(
        &temporary.join("auth-rate-limit.key"),
    )?);
    if signing_key_bytes.len() != 32 || auth_rate_key.len() != 32 {
        return Err(ApiError::conflict(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup service keys are invalid",
        ));
    }
    *phase = "persist_archive_digest";
    persist_admin_restore_archive_digest(
        state,
        job_id,
        archive_id,
        archive_source,
        &archive_sha256,
    )
    .await?;

    *phase = "prepare_restore_object_storage";
    let object_root = temporary.join("object-store");
    create_private_dir(&object_root).map_err(ApiError::internal)?;
    *phase = "initialize_restore_object_store";
    let restore_store = crate::object_store::ObjectStore::restore_target_filesystem(&object_root)?;
    let restored_store_id = restore_store
        .store_id()
        .ok_or_else(|| ApiError::internal("PostgreSQL restore object store is unavailable"))?
        .to_owned();
    if restored_store_id == metadata.object_store_id {
        return Err(ApiError::internal(
            "PostgreSQL restore object store identity is not isolated",
        ));
    }
    let binding = PgRestoreStageBinding {
        binding_id: Uuid::new_v4().to_string(),
        target_fingerprint: pg_restore_target_fingerprint(&target_url),
        target_database_oid: target_identity.0,
        target_database_name: target_identity.1,
        schema: metadata.schema.clone(),
        object_store_id: restored_store_id.clone(),
        restored_objects: i64::try_from(metadata.objects.len())
            .map_err(|_| ApiError::internal("PostgreSQL restore object count is invalid"))?,
    };
    *phase = "persist_target_binding";
    persist_admin_restore_stage_binding(
        state,
        job_id,
        archive_id,
        archive_source,
        &archive_sha256,
        &binding,
    )
    .await?;
    *phase = "restore_object_bytes";
    for object in &metadata.objects {
        let object_path = temporary.join(&object.archive_file);
        let bytes = Zeroizing::new(fs::read(&object_path).map_err(ApiError::internal)?);
        if bytes.len() as i64 != object.size || hex::encode(Sha256::digest(&bytes)) != object.sha256
        {
            return Err(ApiError::conflict(
                "BACKUP_MANIFEST_INVALID",
                "PostgreSQL backup object integrity check failed",
            ));
        }
        restore_store
            .put_immutable(
                &object.storage_key,
                bytes.as_slice(),
                object.size,
                &object.sha256,
            )
            .await
            .map_err(crate::object_store::storage_api_error)?;
    }

    *phase = "write_restore_target_service_config";
    let target_service_file = temporary.join("postgres-restore-service.conf");
    write_pg_service_config(&target_url, &target_service_file)?;
    *phase = "connect_restore_target";
    *phase = "reconnect_restore_target";
    let target_pool = connect_postgres_target(&target_url).await?;
    let target_server_version: i32 =
        sqlx::query_scalar("SELECT current_setting('server_version_num')::integer")
            .fetch_one(&target_pool)
            .await
            .map_err(|_| {
                ApiError::conflict(
                    "RESTORE_TARGET_UNAVAILABLE",
                    "the isolated PostgreSQL restore target is unavailable",
                )
            })?;
    target_pool.close().await;
    *phase = "run_pg_restore";
    run_pg_restore(
        &target_service_file,
        &temporary.join("postgres.dump"),
        target_server_version,
        &metadata.pg_dump_version,
    )
    .await?;

    let target_pool = connect_postgres_target(&target_url).await?;
    *phase = "upgrade_restored_schema";
    upgrade_restored_postgres_archive(
        &target_pool,
        &metadata.schema,
        manifest.migration_version,
        manifest.runtime_policy.record_restore_retention_days,
    )
    .await?;
    *phase = "finalize_restored_database";
    let generation = finish_postgres_restore(
        &target_pool,
        job_id,
        archive_id,
        &archive_sha256,
        &metadata.schema,
        &metadata.objects,
        &restored_store_id,
        &signing_key_bytes[..],
        &binding,
    )
    .await?;
    target_pool.close().await;

    *phase = "publish_restore_stage";
    for file in manifest.files.iter().filter(|file| {
        file.name == "postgres.dump"
            || file.name == "postgres-metadata.json"
            || is_pg_object_archive_name(&file.name)
    }) {
        fs::remove_file(temporary.join(&file.name)).map_err(ApiError::internal)?;
    }
    fs::remove_file(&target_service_file).map_err(ApiError::internal)?;
    let receipt = PgRestoreStageReceipt {
        format_version: 1,
        job_id: job_id.to_owned(),
        archive_id: archive_id.to_owned(),
        archive_sha256: archive_sha256.clone(),
        generation: generation.clone(),
        schema: metadata.schema,
        object_store_id: restored_store_id,
        restored_objects: metadata.objects.len(),
        binding_id: binding.binding_id.clone(),
        target_fingerprint: binding.target_fingerprint.clone(),
        target_database_oid: binding.target_database_oid,
        target_database_name: binding.target_database_name.clone(),
    };
    let receipt_bytes = serde_jcs::to_vec(&receipt).map_err(ApiError::internal)?;
    write_private_file(
        &temporary.join("postgres-restore-receipt.json"),
        &receipt_bytes,
    )?;
    sync_directory(&temporary).map_err(ApiError::internal)?;
    publish_admin_restore_noreplace(&temporary, &target).map_err(ApiError::internal)?;
    std::mem::forget(stage_guard);
    if sync_directory(&staging_dir).is_err() {
        tracing::warn!(target: crate::backup::LOG_TARGET, job_id = %job_id, "PostgreSQL restore stage published but staging directory sync failed");
    }
    *phase = "persist_ready_lifecycle";
    persist_pg_admin_restore_stage_ready(
        state,
        job_id,
        archive_id,
        archive_source,
        &receipt.archive_sha256,
        &generation,
        &binding,
    )
    .await
}

async fn finish_postgres_restore(
    pool: &PgPool,
    job_id: &str,
    archive_id: &str,
    archive_sha256: &str,
    schema: &str,
    objects: &[PgArchiveObject],
    target_store_id: &str,
    signing_key_bytes: &[u8],
    binding: &PgRestoreStageBinding,
) -> Result<String, ApiError> {
    if !valid_pg_schema_identifier(schema)
        || schema != binding.schema
        || signing_key_bytes.len() != 32
        || !is_canonical_uuid(job_id)
        || !is_canonical_uuid(archive_id)
        || !is_canonical_uuid(&binding.binding_id)
        || !is_canonical_uuid(target_store_id)
        || binding.object_store_id != target_store_id
        || binding.restored_objects < 0
        || binding.target_database_oid <= 0
        || binding.target_database_name.is_empty()
        || binding.target_fingerprint.len() != 64
    {
        return Err(ApiError::internal("PostgreSQL restore metadata is invalid"));
    }
    let key_bytes: [u8; 32] = signing_key_bytes
        .try_into()
        .map_err(|_| ApiError::internal("PostgreSQL signing key is invalid"))?;
    let signing_key = ed25519_dalek::SigningKey::from_bytes(&key_bytes);
    let expected_public_key = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .encode(signing_key.verifying_key().as_bytes());
    let schema = format!("\"{schema}\"");
    let mut tx = pool.begin().await.map_err(ApiError::internal)?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL SERIALIZABLE")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let schema_version: i64 = sqlx::query_scalar(&format!(
        "SELECT schema_version::BIGINT FROM {schema}.atermius_instance_schema WHERE singleton=1"
    ))
    .fetch_one(&mut *tx)
    .await
    .map_err(|_| {
        ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "restored PostgreSQL schema version is not supported",
        )
    })?;
    if schema_version != PG_BACKUP_SCHEMA_VERSION {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "restored PostgreSQL schema version is not supported",
        ));
    }
    let target_identity = sqlx::query(
        "SELECT current_database() AS database_name, \
                (SELECT oid::BIGINT FROM pg_database WHERE datname=current_database()) AS database_oid",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let target_database_name: String = target_identity
        .try_get("database_name")
        .map_err(ApiError::internal)?;
    let target_database_oid: i64 = target_identity
        .try_get("database_oid")
        .map_err(ApiError::internal)?;
    if target_database_name != binding.target_database_name
        || target_database_oid != binding.target_database_oid
    {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target identity changed",
        ));
    }
    let stored_public_key: String = sqlx::query_scalar(&format!(
        "SELECT signing_public_key FROM {schema}.instance_meta WHERE id=1"
    ))
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if stored_public_key != expected_public_key {
        return Err(ApiError::conflict(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup identity keys do not match",
        ));
    }
    let available_count: i64 = sqlx::query_scalar(&format!(
        "SELECT COUNT(*) FROM {schema}.blob_objects WHERE storage_state='available'"
    ))
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if available_count != objects.len() as i64 {
        return Err(ApiError::conflict(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup object manifest does not match the database",
        ));
    }
    for object in objects {
        let updated = sqlx::query(&format!(
            "UPDATE {schema}.blob_objects \
             SET storage_backend='filesystem',storage_store_id=$3 \
             WHERE vault_id=$1 AND object_id=$2 AND storage_state='available' \
               AND storage_key=$4 AND size=$5 AND sha256=$6"
        ))
        .bind(&object.vault_id)
        .bind(&object.object_id)
        .bind(target_store_id)
        .bind(&object.storage_key)
        .bind(object.size)
        .bind(&object.sha256)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if updated.rows_affected() != 1 {
            return Err(ApiError::conflict(
                "BACKUP_MANIFEST_INVALID",
                "PostgreSQL backup object manifest does not match the database",
            ));
        }
        sqlx::query(&format!(
            "UPDATE {schema}.uploads SET storage_backend='filesystem',storage_store_id=$3,storage_key=$4 \
             WHERE vault_id=$1 AND object_id=$2 AND state='completed'"
        ))
        .bind(&object.vault_id)
        .bind(&object.object_id)
        .bind(target_store_id)
        .bind(&object.storage_key)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    }

    let deleting_referenced: i64 = sqlx::query_scalar(&format!(
        "SELECT COUNT(*) FROM {schema}.blob_objects b WHERE b.storage_state='deleting' \
         AND EXISTS(SELECT 1 FROM {schema}.object_references r \
                    WHERE r.vault_id=b.vault_id AND r.object_id=b.object_id)"
    ))
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if deleting_referenced != 0 {
        return Err(ApiError::conflict(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup contains inconsistent object deletion state",
        ));
    }
    // Delete intents in a backup refer to the source object store. The
    // restore target is a fresh store and must never drain those old intents.
    sqlx::query(&format!("DELETE FROM {schema}.object_delete_queue"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "DELETE FROM {schema}.blob_objects WHERE storage_state='deleting'"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "DELETE FROM {schema}.uploads WHERE state IN ('open','completing')"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.uploads u SET state='collected' \
         WHERE state='completed' AND NOT EXISTS( \
             SELECT 1 FROM {schema}.blob_objects b \
             WHERE b.vault_id=u.vault_id AND b.object_id=u.object_id AND b.storage_state='available')"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;

    sqlx::query(&format!(
        "UPDATE {schema}.sessions SET revoked_at=COALESCE(revoked_at,clock_timestamp())"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!("DELETE FROM {schema}.notification_tickets"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(&format!("DELETE FROM {schema}.snapshots"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "DELETE FROM {schema}.vault_presence_heartbeat_limits"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!("DELETE FROM {schema}.vault_presence"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(&format!("DELETE FROM {schema}.notification_push_outbox"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;

    let now_epoch: i64 =
        sqlx::query_scalar("SELECT floor(extract(epoch FROM clock_timestamp()))::BIGINT")
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    sqlx::query(&format!("DELETE FROM {schema}.auth_mfa_login_challenges"))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "DELETE FROM {schema}.auth_mfa WHERE enabled_at IS NULL"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.auth_mfa SET last_totp_step=GREATEST(last_totp_step,$1), \
         pending_seed_envelope=NULL,pending_expires_at=NULL,pending_credential_version=NULL \
         WHERE enabled_at IS NOT NULL AND totp_seed_envelope IS NOT NULL"
    ))
    .bind(now_epoch.div_euclid(30))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.auth_mfa_recovery_codes SET consumed_at=$1 WHERE consumed_at IS NULL"
    ))
    .bind(now_epoch)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.account_recovery_challenges SET consumed_at=COALESCE(consumed_at,$1) \
         WHERE consumed_at IS NULL"
    ))
    .bind(now_epoch)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.account_invitations SET revoked_at=COALESCE(revoked_at,clock_timestamp()) \
         WHERE consumed_at IS NULL AND revoked_at IS NULL"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.invitations SET expires_at=GREATEST(created_at + INTERVAL '1 microsecond', \
         clock_timestamp() - INTERVAL '1 second') WHERE accepted_at IS NULL AND expires_at>clock_timestamp()"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.account_deletion_requests SET cancelled_at=COALESCE(cancelled_at,$1) \
         WHERE user_id IS NOT NULL AND cancelled_at IS NULL AND purged_at IS NULL"
    ))
    .bind(now_epoch)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.devices SET account_deletion_request_id=NULL WHERE account_deletion_request_id IS NOT NULL"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.vault_deletion_requests SET cancelled_at=COALESCE(cancelled_at,$1) \
         WHERE cancelled_at IS NULL AND purged_at IS NULL"
    ))
    .bind(now_epoch)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "UPDATE {schema}.instance_admin_jobs SET status='interrupted',finished_at=clock_timestamp(), \
         result_code='interrupted',worker_token=NULL,lease_expires_at=NULL WHERE status IN ('queued','running')"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;

    let generation = Uuid::new_v4().to_string();
    let updated = sqlx::query(&format!(
        "UPDATE {schema}.instance_meta SET generation=$1 WHERE id=1 AND signing_public_key=$2"
    ))
    .bind(&generation)
    .bind(&expected_public_key)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::internal(
            "restored PostgreSQL instance identity could not be rotated",
        ));
    }
    sqlx::query(&format!("CREATE SCHEMA {PG_RESTORE_CONTROL_SCHEMA}"))
        .execute(&mut *tx)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "RESTORE_TARGET_UNAVAILABLE",
                "the isolated PostgreSQL restore target contains unexpected objects",
            )
        })?;
    sqlx::query(&format!(
        "CREATE TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} ( \
             singleton SMALLINT PRIMARY KEY CHECK (singleton=1), \
             binding_id UUID NOT NULL,job_id UUID NOT NULL,archive_id UUID NOT NULL, \
             archive_sha256 TEXT NOT NULL,generation UUID NOT NULL,schema_name TEXT NOT NULL, \
             object_store_id UUID NOT NULL,target_fingerprint TEXT NOT NULL, \
             target_database_oid BIGINT NOT NULL,target_database_name TEXT NOT NULL, \
             restored_objects BIGINT NOT NULL CHECK (restored_objects >= 0), \
             activated_at TIMESTAMPTZ,rollback_started_at TIMESTAMPTZ)"
    ))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query(&format!(
        "INSERT INTO {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE}( \
             singleton,binding_id,job_id,archive_id,archive_sha256,generation,schema_name, \
             object_store_id,target_fingerprint,target_database_oid,target_database_name,restored_objects) \
         VALUES(1,$1::UUID,$2::UUID,$3::UUID,$4,$5::UUID,$6,$7::UUID,$8,$9,$10,$11)"
    ))
    .bind(&binding.binding_id)
    .bind(job_id)
    .bind(archive_id)
    .bind(archive_sha256)
    .bind(&generation)
    .bind(&binding.schema)
    .bind(&binding.object_store_id)
    .bind(&binding.target_fingerprint)
    .bind(binding.target_database_oid)
    .bind(&binding.target_database_name)
    .bind(binding.restored_objects)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(generation)
}

/// Withdraw persisted automatic-purge consent and fence every scanner that
/// could have been running before an archive restore. This is shared with the
/// disposable PostgreSQL acceptance test so it exercises the production reset
/// transaction sequence against a live pending callback.
pub(crate) async fn reset_postgres_auto_purge_after_restore(
    pool: &PgPool,
    schema: &str,
) -> Result<(), ApiError> {
    if !valid_pg_schema_identifier(schema) {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "restored PostgreSQL schema name is not supported",
        ));
    }
    let quoted_schema = format!("\"{schema}\"");
    let qualified_scan_control = format!("{quoted_schema}.record_auto_purge_scan_control");
    let qualified_vault_cursors = format!("{quoted_schema}.record_auto_purge_vault_cursors");
    let mut tx = pool.begin().await.map_err(|_| {
        ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "automatic purge scan state could not be reset after archive restore",
        )
    })?;

    // Take the scanner's shared control row first, matching its checkpoint
    // lock order. Once this update commits, every previously claimed worker
    // fails token/revision fencing before it can write a Vault cursor.
    let reset_scan_control = sqlx::query(&format!(
        "UPDATE {qualified_scan_control} \
         SET after_vault_id=NULL,server_generation=1,cursor_revision=cursor_revision+1, \
             lease_token=NULL,lease_expires_at=NULL,last_scan_status='never', \
             last_scan_started_at=NULL,last_scan_finished_at=NULL, \
             last_scan_candidates=0,last_scan_purged=0,last_scan_not_due=0, \
             last_scan_capability_blocked=0,last_scan_conflict_blocked=0, \
             last_scan_reference_blocked=0,last_scan_stale_or_withdrawn=0 \
         WHERE singleton=1 AND cursor_revision < 9223372036854775807"
    ))
    .execute(&mut *tx)
    .await
    .map_err(|_| {
        ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "automatic purge scan state could not be reset after archive restore",
        )
    })?;
    if reset_scan_control.rows_affected() != 1 {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "automatic purge scan state could not be safely fenced after archive restore",
        ));
    }

    let auto_purge_opt_out = format!(
        "UPDATE {quoted_schema}.record_graveyard \
         SET auto_purge_enabled=FALSE,auto_purge_revision=CASE \
           WHEN auto_purge_revision < 9223372036854775807 THEN auto_purge_revision+1 \
           ELSE auto_purge_revision END \
         WHERE auto_purge_enabled=TRUE"
    );
    sqlx::query(&auto_purge_opt_out)
        .execute(&mut *tx)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "automatic purge consent could not be reset after archive restore",
            )
        })?;
    sqlx::query(&format!("DELETE FROM {qualified_vault_cursors}"))
        .execute(&mut *tx)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "automatic purge scan cursors could not be reset after archive restore",
            )
        })?;
    tx.commit().await.map_err(|_| {
        ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "automatic purge scan state could not be reset after archive restore",
        )
    })?;
    Ok(())
}
