//! Verify the control schema, application schema and object references on the locked target.

use std::{fs, io::Read};

use sha2::{Digest, Sha256};
use sqlx::{PgConnection, Row};

use crate::{ApiError, AppState};

use super::super::catalog::{is_canonical_uuid, restore_stage_archive_dir};
use super::super::files::{
    ensure_path_outside_data_dir, is_sha256_hex, open_regular_file,
    validate_private_restore_file_metadata,
};
use super::super::stage_files::{
    ensure_restore_staging_dir_if_present, validate_private_directory_metadata,
};
use super::super::{CHUNK_BYTES, MAX_FILE_BYTES, PG_BACKUP_SCHEMA_VERSION};
use super::{
    PG_RESTORE_CONTROL_SCHEMA, PG_RESTORE_CONTROL_TABLE, PgRestoreControlActivation,
    PgRestoreStageDiscardMetadata,
};

pub(super) async fn pg_restore_schema_external_dependency_count(
    connection: &mut PgConnection,
    schema: &str,
) -> Result<i64, ApiError> {
    let row = sqlx::query(
        "WITH namespace_objects AS ( \
             SELECT classid,objid,objsubid FROM pg_depend \
             WHERE refclassid='pg_namespace'::regclass \
               AND refobjid=(SELECT oid FROM pg_namespace WHERE nspname=$1) \
         ), dependent_objects AS ( \
             SELECT DISTINCT d.classid,d.objid,d.objsubid FROM pg_depend d \
             JOIN namespace_objects o ON d.refclassid=o.classid AND d.refobjid=o.objid \
         ), identified AS ( \
             SELECT d.classid,d.objid,d.objsubid, \
                 CASE \
                   WHEN d.classid='pg_class'::regclass AND EXISTS ( \
                       SELECT 1 FROM pg_class c WHERE c.oid=d.objid AND c.relkind='t' \
                   ) THEN (SELECT n.nspname FROM pg_class toast \
                           JOIN pg_class owner ON owner.reltoastrelid=toast.oid \
                           JOIN pg_namespace n ON n.oid=owner.relnamespace \
                           WHERE toast.oid=d.objid) \
                   WHEN d.classid='pg_trigger'::regclass THEN ( \
                       SELECT n.nspname FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid \
                       JOIN pg_namespace n ON n.oid=c.relnamespace WHERE t.oid=d.objid \
                   ) \
                   WHEN d.classid='pg_constraint'::regclass THEN ( \
                       SELECT COALESCE(nr.nspname,nc.nspname) FROM pg_constraint c \
                       LEFT JOIN pg_class r ON r.oid=c.conrelid \
                       LEFT JOIN pg_namespace nr ON nr.oid=r.relnamespace \
                       LEFT JOIN pg_namespace nc ON nc.oid=c.connamespace WHERE c.oid=d.objid \
                   ) \
                   WHEN d.classid='pg_rewrite'::regclass THEN ( \
                       SELECT n.nspname FROM pg_rewrite r JOIN pg_class c ON c.oid=r.ev_class \
                       JOIN pg_namespace n ON n.oid=c.relnamespace WHERE r.oid=d.objid \
                   ) \
                   WHEN d.classid='pg_attrdef'::regclass THEN ( \
                       SELECT n.nspname FROM pg_attrdef a JOIN pg_class c ON c.oid=a.adrelid \
                       JOIN pg_namespace n ON n.oid=c.relnamespace WHERE a.oid=d.objid \
                   ) \
                   WHEN d.classid='pg_policy'::regclass THEN ( \
                       SELECT n.nspname FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid \
                       JOIN pg_namespace n ON n.oid=c.relnamespace WHERE p.oid=d.objid \
                   ) \
                   ELSE x.schema \
                 END AS object_schema \
             FROM dependent_objects d \
             CROSS JOIN LATERAL pg_identify_object(d.classid,d.objid,d.objsubid) x \
         ) \
         SELECT COUNT(*) FILTER (WHERE object_schema IS DISTINCT FROM $1)::BIGINT AS external_count, \
                COALESCE(ARRAY_AGG(DISTINCT classid::regclass::TEXT || ':' || \
                    COALESCE(object_schema,'<unknown>')) \
                    FILTER (WHERE object_schema IS DISTINCT FROM $1),ARRAY[]::TEXT[]) AS external_classes \
         FROM identified",
    )
    .bind(schema)
    .fetch_one(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    let external_count: i64 = row.try_get("external_count").map_err(ApiError::internal)?;
    if external_count != 0 {
        let external_classes: Vec<String> = row
            .try_get("external_classes")
            .map_err(ApiError::internal)?;
        tracing::warn!(
            target: crate::backup::LOG_TARGET,
            external_count,
            external_classes = ?external_classes,
            "PostgreSQL restore schema has dependent objects outside the stage"
        );
    }
    Ok(external_count)
}

pub(super) async fn validate_pg_restore_control_schema(
    connection: &mut PgConnection,
    job_id: &str,
    metadata: &PgRestoreStageDiscardMetadata,
) -> Result<PgRestoreControlActivation, ApiError> {
    let relations = sqlx::query(
        "SELECT c.relname,c.relkind::TEXT AS relkind \
         FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace \
         WHERE n.nspname=$1 AND c.relkind IN ('r','p','v','m','S','f','i','I') \
         ORDER BY c.relname",
    )
    .bind(PG_RESTORE_CONTROL_SCHEMA)
    .fetch_all(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    let expected_relations = relations.len() == 2
        && relations.iter().any(|row| {
            row.try_get::<String, _>("relname").ok().as_deref() == Some(PG_RESTORE_CONTROL_TABLE)
                && row.try_get::<String, _>("relkind").ok().as_deref() == Some("r")
        })
        && relations.iter().any(|row| {
            row.try_get::<String, _>("relname").ok().as_deref() == Some("stage_binding_pkey")
                && row.try_get::<String, _>("relkind").ok().as_deref() == Some("i")
        });
    if !expected_relations {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore target control marker is invalid",
        ));
    }
    let marker = sqlx::query(&format!(
        "SELECT binding_id::TEXT AS binding_id,job_id::TEXT AS job_id,archive_id::TEXT AS archive_id, \
                archive_sha256,generation::TEXT AS generation,schema_name,object_store_id::TEXT AS object_store_id, \
                target_fingerprint,target_database_oid,target_database_name,restored_objects \
         FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} WHERE singleton=1"
    ))
    .fetch_optional(&mut *connection)
    .await
    .map_err(|_| ApiError::conflict(
        "RESTORE_STAGE_UNAVAILABLE",
        "the isolated PostgreSQL restore target control marker is invalid",
    ))?
    .ok_or_else(|| ApiError::conflict(
        "RESTORE_STAGE_UNAVAILABLE",
        "the isolated PostgreSQL restore target control marker is missing",
    ))?;
    let matches = marker
        .try_get::<String, _>("binding_id")
        .map_err(ApiError::internal)?
        == metadata.binding.binding_id
        && marker
            .try_get::<String, _>("job_id")
            .map_err(ApiError::internal)?
            == job_id
        && marker
            .try_get::<String, _>("archive_id")
            .map_err(ApiError::internal)?
            == metadata.archive_id
        && marker
            .try_get::<String, _>("archive_sha256")
            .map_err(ApiError::internal)?
            == metadata.archive_sha256
        && marker
            .try_get::<String, _>("generation")
            .map_err(ApiError::internal)?
            == metadata.generation
        && marker
            .try_get::<String, _>("schema_name")
            .map_err(ApiError::internal)?
            == metadata.binding.schema
        && marker
            .try_get::<String, _>("object_store_id")
            .map_err(ApiError::internal)?
            == metadata.binding.object_store_id
        && marker
            .try_get::<String, _>("target_fingerprint")
            .map_err(ApiError::internal)?
            == metadata.binding.target_fingerprint
        && marker
            .try_get::<i64, _>("target_database_oid")
            .map_err(ApiError::internal)?
            == metadata.binding.target_database_oid
        && marker
            .try_get::<String, _>("target_database_name")
            .map_err(ApiError::internal)?
            == metadata.binding.target_database_name
        && marker
            .try_get::<i64, _>("restored_objects")
            .map_err(ApiError::internal)?
            == metadata.binding.restored_objects;
    let marker_count: i64 = sqlx::query_scalar(&format!(
        "SELECT COUNT(*)::BIGINT FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE}"
    ))
    .fetch_one(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    if !matches || marker_count != 1 {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore target control marker does not match its durable stage",
        ));
    }
    let marker_columns = sqlx::query(
        "SELECT a.attname, a.atttypid='timestamptz'::regtype AS timestamp_type, a.attnotnull \
         FROM pg_attribute a \
         WHERE a.attrelid=$1::regclass AND a.attname IN ('activated_at','rollback_started_at') \
           AND a.attnum>0 AND NOT a.attisdropped",
    )
    .bind(format!(
        "{PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE}"
    ))
    .fetch_all(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    let mut activation_supported = false;
    let mut rollback_fence_supported = false;
    for column in marker_columns {
        let name: String = column.try_get("attname").map_err(ApiError::internal)?;
        let timestamp_type: bool = column
            .try_get("timestamp_type")
            .map_err(ApiError::internal)?;
        let not_null: bool = column.try_get("attnotnull").map_err(ApiError::internal)?;
        if !timestamp_type || not_null {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the isolated PostgreSQL restore target control timestamp marker is invalid",
            ));
        }
        match name.as_str() {
            "activated_at" => activation_supported = true,
            "rollback_started_at" => rollback_fence_supported = true,
            _ => unreachable!("column query is restricted to known marker fields"),
        }
    }
    // Schema-28 markers may lack either column. Discard remains safe because
    // it reads any activation timestamp that exists; activating or fencing an
    // incomplete legacy marker fails closed in the caller.
    let activated_at: Option<chrono::DateTime<chrono::Utc>> = if activation_supported {
        sqlx::query_scalar(&format!(
            "SELECT activated_at FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} WHERE singleton=1"
        ))
        .fetch_one(&mut *connection)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the isolated PostgreSQL restore target activation marker is invalid",
            )
        })?
    } else {
        None
    };
    let rollback_started_at: Option<chrono::DateTime<chrono::Utc>> = if rollback_fence_supported {
        sqlx::query_scalar(&format!(
            "SELECT rollback_started_at FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} WHERE singleton=1"
        ))
        .fetch_one(&mut *connection)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the isolated PostgreSQL restore target rollback marker is invalid",
            )
        })?
    } else {
        None
    };
    Ok(PgRestoreControlActivation {
        activation_supported,
        rollback_fence_supported,
        activated_at,
        rollback_started_at,
    })
}

pub(super) async fn validate_pg_restored_application_schema(
    connection: &mut PgConnection,
    metadata: &PgRestoreStageDiscardMetadata,
) -> Result<(), ApiError> {
    let schema = format!("\"{}\"", metadata.binding.schema);
    let schema_version: i64 = sqlx::query_scalar(&format!(
        "SELECT schema_version::BIGINT FROM {schema}.atermius_instance_schema WHERE singleton=1"
    ))
    .fetch_optional(&mut *connection)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore schema is unavailable",
        )
    })?;
    let generation: String = sqlx::query_scalar(&format!(
        "SELECT generation FROM {schema}.instance_meta WHERE id=1"
    ))
    .fetch_optional(&mut *connection)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore schema is unavailable",
        )
    })?;
    let object_stats = sqlx::query(&format!(
        "SELECT COUNT(*)::BIGINT AS total, \
                COUNT(*) FILTER (WHERE storage_state='available')::BIGINT AS available, \
                COUNT(DISTINCT storage_store_id) FILTER (WHERE storage_state='available')::BIGINT AS store_count, \
                MIN(storage_store_id) FILTER (WHERE storage_state='available') AS store_id \
         FROM {schema}.blob_objects"
    ))
    .fetch_one(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    let total: i64 = object_stats.try_get("total").map_err(ApiError::internal)?;
    let available: i64 = object_stats
        .try_get("available")
        .map_err(ApiError::internal)?;
    let store_count: i64 = object_stats
        .try_get("store_count")
        .map_err(ApiError::internal)?;
    let store_id: Option<String> = object_stats
        .try_get("store_id")
        .map_err(ApiError::internal)?;
    let objects_match = total == metadata.binding.restored_objects
        && available == metadata.binding.restored_objects
        && if metadata.binding.restored_objects == 0 {
            store_count == 0 && store_id.is_none()
        } else {
            store_count == 1 && store_id.as_deref() == Some(&metadata.binding.object_store_id)
        };
    if schema_version != PG_BACKUP_SCHEMA_VERSION
        || generation != metadata.generation
        || !objects_match
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the isolated PostgreSQL restore schema does not match its durable stage",
        ));
    }
    Ok(())
}

pub(super) async fn validate_pg_restore_stage_object_references(
    connection: &mut PgConnection,
    state: &AppState,
    job_id: &str,
    metadata: &PgRestoreStageDiscardMetadata,
) -> Result<(), ApiError> {
    use futures_util::TryStreamExt;

    let schema = format!("\"{}\"", metadata.binding.schema);
    let instance_id: String = sqlx::query_scalar(&format!(
        "SELECT instance_id FROM {schema}.instance_meta WHERE id=1"
    ))
    .fetch_one(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    if !is_canonical_uuid(&instance_id) {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore instance identity is invalid",
        ));
    }
    let archive_dir = restore_stage_archive_dir(&state.config)?;
    let staging_dir = ensure_restore_staging_dir_if_present(&archive_dir)?.ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage files are unavailable",
        )
    })?;
    let stage_dir = staging_dir.join(format!("atermius-pg-restore-{job_id}"));
    ensure_path_outside_data_dir(&state.config.data_dir, &stage_dir)?;
    validate_private_directory_metadata(&fs::symlink_metadata(&stage_dir).map_err(|_| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage files are unavailable",
        )
    })?)?;
    let object_store_root = stage_dir.join("object-store");
    let object_query = format!(
        "SELECT vault_id,object_id,size,sha256,storage_backend,storage_key,storage_store_id \
         FROM {schema}.blob_objects WHERE storage_state='available' ORDER BY vault_id,object_id"
    );
    let object_query = sqlx::query(&object_query);
    let mut object_rows = object_query.fetch(&mut *connection);
    let mut checked = 0_i64;
    while let Some(row) = object_rows.try_next().await.map_err(ApiError::internal)? {
        let vault_id: String = row.try_get("vault_id").map_err(ApiError::internal)?;
        let object_id: String = row.try_get("object_id").map_err(ApiError::internal)?;
        let size: i64 = row.try_get("size").map_err(ApiError::internal)?;
        let sha256: String = row.try_get("sha256").map_err(ApiError::internal)?;
        let backend: String = row.try_get("storage_backend").map_err(ApiError::internal)?;
        let storage_key: Option<String> = row.try_get("storage_key").map_err(ApiError::internal)?;
        let store_id: Option<String> = row
            .try_get("storage_store_id")
            .map_err(ApiError::internal)?;
        let Some(storage_key) = storage_key else {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object is missing its storage reference",
            ));
        };
        if !is_canonical_uuid(&vault_id)
            || !is_canonical_uuid(&object_id)
            || size < 0
            || !is_sha256_hex(&sha256)
            || backend != "filesystem"
            || store_id.as_deref() != Some(metadata.binding.object_store_id.as_str())
        {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object reference is invalid",
            ));
        }
        let key_parts: Vec<&str> = storage_key.split('/').collect();
        if key_parts.len() != 7
            || key_parts[0..3] != ["atermius", "objects", "v1"]
            || key_parts[3] != instance_id
            || key_parts[4] != vault_id
            || key_parts[5] != object_id
            || !is_canonical_uuid(key_parts[6])
        {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object path does not match its database reference",
            ));
        }
        let object_path = object_store_root.join(&storage_key);
        let mut object_file = open_regular_file(&object_path, true).map_err(|_| {
            ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object file is unavailable",
            )
        })?;
        let file_metadata = object_file.metadata().map_err(ApiError::internal)?;
        validate_private_restore_file_metadata(&file_metadata)?;
        if i64::try_from(file_metadata.len()).ok() != Some(size) {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object size does not match its database reference",
            ));
        }
        let mut hasher = Sha256::new();
        let mut total = 0_u64;
        let mut buffer = vec![0_u8; CHUNK_BYTES];
        loop {
            let bytes_read = object_file.read(&mut buffer).map_err(ApiError::internal)?;
            if bytes_read == 0 {
                break;
            }
            total = total.checked_add(bytes_read as u64).ok_or_else(|| {
                ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "a restored PostgreSQL object size is invalid",
                )
            })?;
            if total > MAX_FILE_BYTES {
                return Err(ApiError::conflict(
                    "RESTORE_STAGE_UNAVAILABLE",
                    "a restored PostgreSQL object exceeds the supported size",
                ));
            }
            hasher.update(&buffer[..bytes_read]);
        }
        if total != size as u64 || hex::encode(hasher.finalize()) != sha256 {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "a restored PostgreSQL object does not match its database digest",
            ));
        }
        checked = checked.checked_add(1).ok_or_else(|| {
            ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "the PostgreSQL restore object count is invalid",
            )
        })?;
    }
    drop(object_rows);
    let dangling_references: i64 = sqlx::query_scalar(&format!(
        "SELECT COUNT(*)::BIGINT FROM {schema}.object_references r \
         LEFT JOIN {schema}.blob_objects b ON b.vault_id=r.vault_id AND b.object_id=r.object_id \
         WHERE b.object_id IS NULL"
    ))
    .fetch_one(&mut *connection)
    .await
    .map_err(ApiError::internal)?;
    if checked != metadata.binding.restored_objects || dangling_references != 0 {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore object references do not match the staged files",
        ));
    }
    Ok(())
}
