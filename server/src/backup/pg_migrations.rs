//! Upgrade supported PostgreSQL archives using the bundled migrations in schema order.

use sqlx::PgPool;

use crate::ApiError;

use super::pg_tools::valid_pg_schema_identifier;
use super::reset_postgres_auto_purge_after_restore;

pub(crate) const PG_BACKUP_SCHEMA_VERSION: i64 = 45;
pub(super) const MIN_SUPPORTED_PG_ARCHIVE_SCHEMA_VERSION: i64 = 25;
const PG_BACKUP_SCHEDULE_MIGRATION: &str =
    include_str!("../../migrations/postgres/0026_instance_backup_schedule.sql");
const PG_SHARED_RELAY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0027_shared_ssh_relay.sql");
const PG_RESTORE_STAGE_DISCARD_MIGRATION: &str =
    include_str!("../../migrations/postgres/0028_restore_stage_discard.sql");
const PG_REDACTION_CAPABILITY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0029_redaction_capability_reports.sql");
const PG_RECORD_REDACTION_MIGRATION: &str =
    include_str!("../../migrations/postgres/0030_record_redactions.sql");
const PG_REDACTED_CONFLICT_RESOLUTION_MIGRATION: &str =
    include_str!("../../migrations/postgres/0031_redacted_conflict_resolution.sql");
const PG_RECORD_RESTORE_DEADLINES_MIGRATION: &str =
    include_str!("../../migrations/postgres/0032_record_restore_deadlines.sql");
const PG_RECORD_AUTO_PURGE_MIGRATION: &str =
    include_str!("../../migrations/postgres/0033_record_auto_purge_opt_in.sql");
const PG_RECORD_AUTO_PURGE_SCAN_MIGRATION: &str =
    include_str!("../../migrations/postgres/0034_record_auto_purge_scan.sql");
const PG_ADMIN_METRICS_CREDENTIAL_MIGRATION: &str =
    include_str!("../../migrations/postgres/0035_instance_metrics_credential.sql");
const PG_BACKUP_REPLICATION_MIGRATION: &str =
    include_str!("../../migrations/postgres/0036_instance_backup_replications.sql");
const PG_BACKUP_REPLICATION_LEASE_MIGRATION: &str =
    include_str!("../../migrations/postgres/0037_instance_backup_replication_leases.sql");
const PG_REPLICA_RESTORE_MIGRATION: &str =
    include_str!("../../migrations/postgres/0038_replica_restore_sources.sql");
const PG_PASSWORD_KEYRING_MIGRATION: &str =
    include_str!("../../migrations/postgres/0040_password_keyring.sql");
const PG_DEVICE_ACTIVITY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0041_device_activity.sql");
const PG_SYNC_POLICY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0042_instance_sync_policy.sql");
const PG_CLI_DEVICE_LOGIN_MIGRATION: &str =
    include_str!("../../migrations/postgres/0043_cli_device_login.sql");
const PG_INSTANCE_SECURITY_POLICY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0044_instance_security_policy.sql");
const PG_PUSH_DELIVERY_DAILY_MIGRATION: &str =
    include_str!("../../migrations/postgres/0039_mobile_push_delivery_daily.sql");
const PG_CLI_DEVICE_ACCESS_MIGRATION: &str =
    include_str!("../../migrations/postgres/0045_cli_device_access.sql");

pub(super) fn supported_pg_archive_schema_version(version: i64) -> bool {
    (MIN_SUPPORTED_PG_ARCHIVE_SCHEMA_VERSION..=PG_BACKUP_SCHEMA_VERSION).contains(&version)
}

pub(super) async fn upgrade_restored_postgres_archive(
    pool: &PgPool,
    schema: &str,
    archive_schema_version: i64,
    archived_restore_retention_days: i64,
) -> Result<(), ApiError> {
    if !valid_pg_schema_identifier(schema)
        || !supported_pg_archive_schema_version(archive_schema_version)
        || !(1..=3650).contains(&archived_restore_retention_days)
    {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "restored PostgreSQL schema version is not supported",
        ));
    }
    let quoted_schema = format!("\"{schema}\"");
    let marker_sql = format!(
        "SELECT schema_version::BIGINT FROM {quoted_schema}.atermius_instance_schema WHERE singleton=1"
    );
    let source_marker: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "restored PostgreSQL schema version is not supported",
            )
        })?;
    if source_marker != archive_schema_version {
        return Err(ApiError::conflict(
            "BACKUP_MANIFEST_INVALID",
            "PostgreSQL backup manifest does not match its database schema",
        ));
    }
    if source_marker == MIN_SUPPORTED_PG_ARCHIVE_SCHEMA_VERSION {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_BACKUP_SCHEDULE_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_schedule: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "restored PostgreSQL schema version is not supported",
            )
        })?;
    if marker_after_schedule == 26 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_SHARED_RELAY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_relay: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_relay == 27 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_RESTORE_STAGE_DISCARD_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_discard: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_discard == 28 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_REDACTION_CAPABILITY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_capability: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_capability == 29 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_RECORD_REDACTION_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_redaction: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_redaction == 30 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_REDACTED_CONFLICT_RESOLUTION_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_conflict_resolution: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_conflict_resolution == 31 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_RECORD_RESTORE_DEADLINES_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_restore_deadlines: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_restore_deadlines == 32 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_RECORD_AUTO_PURGE_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_auto_purge: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_auto_purge == 33 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_RECORD_AUTO_PURGE_SCAN_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_auto_purge_scan: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_auto_purge_scan == 34 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_ADMIN_METRICS_CREDENTIAL_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_metrics_credential: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_metrics_credential == 35 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_BACKUP_REPLICATION_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_backup_replication: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_backup_replication == 36 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_BACKUP_REPLICATION_LEASE_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_replication_leases: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_replication_leases == 37 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_REPLICA_RESTORE_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_replica_restore: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_replica_restore == 38 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_PUSH_DELIVERY_DAILY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_push: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_push == 39 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_PASSWORD_KEYRING_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    }
    let marker_after_password_keyring: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_password_keyring == 40 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_DEVICE_ACTIVITY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    }
    let marker_after_device_activity: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_device_activity == 41 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_SYNC_POLICY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    }
    let marker_after_sync_policy: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_sync_policy == 42 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_CLI_DEVICE_LOGIN_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    }
    let marker_after_cli_login: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_cli_login == 43 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_INSTANCE_SECURITY_POLICY_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration).execute(pool).await.map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    }
    let marker_after_security: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if marker_after_security == 44 {
        let migration = format!(
            "BEGIN; SET LOCAL search_path TO {quoted_schema}; {PG_CLI_DEVICE_ACCESS_MIGRATION}; COMMIT;"
        );
        sqlx::raw_sql(&migration)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    }
    let upgraded_marker: i64 = sqlx::query_scalar(&marker_sql)
        .fetch_one(pool)
        .await
        .map_err(ApiError::internal)?;
    if upgraded_marker != PG_BACKUP_SCHEMA_VERSION {
        return Err(ApiError::conflict(
            "BACKUP_SCHEMA_UNSUPPORTED",
            "the restored PostgreSQL schema is not current",
        ));
    }
    let qualified_versions = format!("{quoted_schema}.record_versions");
    let backfill = format!(
        "UPDATE {qualified_versions} SET restore_until=created_at + make_interval(days => $1::INTEGER) \
         WHERE operation='delete' AND restore_until IS NULL"
    );
    sqlx::query(&backfill)
        .bind(archived_restore_retention_days as i32)
        .execute(pool)
        .await
        .map_err(|_| {
            ApiError::conflict(
                "BACKUP_SCHEMA_UNSUPPORTED",
                "the restored PostgreSQL archive could not be upgraded safely",
            )
        })?;
    reset_postgres_auto_purge_after_restore(pool, schema).await?;
    Ok(())
}
