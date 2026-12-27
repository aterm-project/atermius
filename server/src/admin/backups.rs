//! Backup status, replication preflight and scheduling.

use super::{
    precheck_instance_admin, require_instance_admin_read_tx, require_instance_admin_write_tx,
};
use crate::{ApiError, AppState, audit, auth};
use axum::{
    Json,
    extract::{State, rejection::JsonRejection},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};

const MIN_BACKUP_INTERVAL_HOURS: i64 = 1;
const MAX_BACKUP_INTERVAL_HOURS: i64 = 720;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct BackupReplicationPreflightRequest {}

pub async fn backup_status(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_jobs::backup_status(&state, &user, &state.config.admin_usernames)
                .await?,
        ));
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    let response = serde_json::to_value(crate::backup_status::read_status(&state.config.data_dir)?)
        .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(response))
}

pub async fn backup_replication_status(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        let pool = state.pg_sync_pool.as_ref().ok_or_else(|| {
            ApiError::internal("PostgreSQL backup replication pool is unavailable")
        })?;
        let repository =
            crate::pg_backup_replication::PgBackupReplicationRepository::new(pool.clone());
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            &state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
        let snapshot = repository.snapshot_tx(&mut tx).await?;
        let status = crate::backup_replication::status_from_pg(&state.config, snapshot);
        tx.commit().await.map_err(ApiError::internal)?;
        return serde_json::to_value(status)
            .map(Json)
            .map_err(ApiError::internal);
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    let status = crate::backup_replication::status(&state).await?;
    serde_json::to_value(status)
        .map(Json)
        .map_err(ApiError::internal)
}

pub(crate) async fn backup_replication_preflight(
    State(state): State<AppState>,
    headers: HeaderMap,
    request: Result<Json<BackupReplicationPreflightRequest>, JsonRejection>,
) -> Result<Json<crate::backup_replication::ReplicaPreflightStatus>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let Json(_request) = request.map_err(|_| {
        ApiError::new(
            StatusCode::BAD_REQUEST,
            "INVALID_BACKUP_REPLICATION_PREFLIGHT_REQUEST",
            "request body must be an empty JSON object",
        )
    })?;

    // Complete the instance-admin check before starting provider network I/O;
    // the bucket request must never hold a database transaction open.
    if state.pg_sync_only {
        let pool = state.pg_sync_pool.as_ref().ok_or_else(|| {
            ApiError::internal("PostgreSQL backup replication pool is unavailable")
        })?;
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            &state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
        tx.commit().await.map_err(ApiError::internal)?;
    } else {
        let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
        require_instance_admin_read_tx(&mut tx, &state, &user).await?;
        tx.commit().await.map_err(ApiError::internal)?;
    }

    crate::backup_replication::preflight_bucket_access(&state.config)
        .await
        .map(Json)
}

pub async fn get_backup_schedule(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_jobs::get_backup_schedule(&state, &user, &state.config.admin_usernames)
                .await?,
        ));
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    let response = backup_schedule_response(&state, &mut tx).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(response))
}

pub async fn update_backup_schedule(
    State(state): State<AppState>,
    headers: HeaderMap,
    request: Result<Json<Value>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let Json(body) = request.map_err(|_| invalid_backup_schedule_request())?;
    let interval_hours = parse_backup_schedule_request(&body)?;

    if state.pg_sync_only {
        let response = crate::pg_admin_jobs::update_backup_schedule(
            &state,
            &user,
            &state.config.admin_usernames,
            interval_hours,
        )
        .await?;
        return Ok(Json(response));
    }

    precheck_instance_admin(&state, &user.user_id).await?;
    if interval_hours.is_some() && crate::backup::configured_backup_paths(&state.config).is_err() {
        return Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "BACKUP_NOT_CONFIGURED",
            "server-side encrypted backup is not configured",
        ));
    }

    // Do not await the process or OS lock while holding SQLite's writer. The
    // second authorization check below is performed after lock acquisition.
    let _maintenance_guard = crate::acquire_instance_maintenance_lock(&state).await?;
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut tx, &state, &user).await?;
    if interval_hours.is_some() && crate::backup::configured_backup_paths(&state.config).is_err() {
        return Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "BACKUP_NOT_CONFIGURED",
            "server-side encrypted backup is not configured",
        ));
    }
    let current: Option<i64> = sqlx::query_scalar(
        "SELECT interval_hours FROM instance_backup_schedule WHERE schedule_id=1",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if current != interval_hours {
        let next_run_at = match interval_hours {
            Some(hours) => {
                let seconds = crate::backup::backup_interval_seconds(hours)?;
                Some(
                    chrono::Utc::now()
                        .timestamp()
                        .checked_add(seconds)
                        .ok_or_else(|| ApiError::internal("backup schedule due time overflowed"))?,
                )
            }
            None => None,
        };
        sqlx::query(
            "UPDATE instance_backup_schedule SET interval_hours=?,next_run_at=? WHERE schedule_id=1",
        )
        .bind(interval_hours)
        .bind(next_run_at)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    }
    // This event always has a real authenticated administrator and device.
    // Scheduled run records themselves use no fabricated actor identity.
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "admin.backup_schedule_updated",
        "backup_schedule",
        None,
        chrono::Utc::now().timestamp(),
    )
    .await?;
    let response = backup_schedule_response(&state, &mut tx).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(response))
}

fn invalid_backup_schedule_request() -> ApiError {
    ApiError::bad_request(
        "INVALID_BACKUP_SCHEDULE_REQUEST",
        "body must contain only interval_hours as an integer or null",
    )
}

fn parse_backup_schedule_request(body: &Value) -> Result<Option<i64>, ApiError> {
    let Some(object) = body.as_object() else {
        return Err(invalid_backup_schedule_request());
    };
    if object.len() != 1 {
        return Err(invalid_backup_schedule_request());
    }
    let Some(value) = object.get("interval_hours") else {
        return Err(invalid_backup_schedule_request());
    };
    let interval_hours = if value.is_null() {
        None
    } else {
        let Some(hours) = value.as_i64() else {
            return Err(invalid_backup_schedule_request());
        };
        if !(MIN_BACKUP_INTERVAL_HOURS..=MAX_BACKUP_INTERVAL_HOURS).contains(&hours) {
            return Err(ApiError::bad_request(
                "INVALID_BACKUP_INTERVAL",
                "interval_hours must be between 1 and 720",
            ));
        }
        Some(hours)
    };
    Ok(interval_hours)
}

async fn backup_schedule_response(
    state: &AppState,
    tx: &mut Transaction<'_, Sqlite>,
) -> Result<Value, ApiError> {
    let schedule = sqlx::query(
        "SELECT interval_hours,next_run_at FROM instance_backup_schedule WHERE schedule_id=1",
    )
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let interval_hours: Option<i64> = schedule.get("interval_hours");
    let next_run_at: Option<i64> = schedule.get("next_run_at");
    if interval_hours.is_some() != next_run_at.is_some() {
        return Err(ApiError::internal("backup schedule state is inconsistent"));
    }
    let next_run_at = next_run_at.map(backup_schedule_timestamp).transpose()?;

    let last_run = sqlx::query(
        "SELECT run_id,scheduled_for,started_at,finished_at,status,result_code,\
         migration_version,archive_bytes FROM instance_scheduled_backup_runs \
         ORDER BY scheduled_for DESC,run_id DESC LIMIT 1",
    )
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?
    .map(|row| {
        let scheduled_for: i64 = row.get("scheduled_for");
        let started_at: i64 = row.get("started_at");
        let finished_at: Option<i64> = row.get("finished_at");
        Ok(json!({
            "run_id": row.get::<String, _>("run_id"),
            "scheduled_for": backup_schedule_timestamp(scheduled_for)?,
            "started_at": backup_schedule_timestamp(started_at)?,
            "finished_at": finished_at.map(backup_schedule_timestamp).transpose()?,
            "status": row.get::<String, _>("status"),
            "result_code": row.get::<Option<String>, _>("result_code"),
            "migration_version": row.get::<Option<i64>, _>("migration_version"),
            "archive_bytes": row.get::<Option<i64>, _>("archive_bytes"),
        }))
    })
    .transpose()?;

    Ok(json!({
        "operation": "backup_schedule",
        "backup_configured": crate::backup::configured_backup_paths(&state.config).is_ok(),
        "interval_hours": interval_hours,
        "next_run_at": next_run_at,
        "last_run": last_run,
    }))
}

fn backup_schedule_timestamp(epoch_seconds: i64) -> Result<String, ApiError> {
    chrono::DateTime::<chrono::Utc>::from_timestamp(epoch_seconds, 0)
        .map(|value| value.to_rfc3339_opts(chrono::SecondsFormat::Millis, true))
        .ok_or_else(|| ApiError::internal("backup schedule timestamp is invalid"))
}

#[cfg(test)]
mod tests {
    use crate::admin::test_support::test_state;
    use std::fs;
    use uuid::Uuid;

    #[test]
    fn backup_schedule_request_requires_one_nullable_bounded_interval() {
        assert_eq!(
            super::parse_backup_schedule_request(&serde_json::json!({"interval_hours": null}))
                .unwrap(),
            None
        );
        assert_eq!(
            super::parse_backup_schedule_request(&serde_json::json!({"interval_hours": 1}))
                .unwrap(),
            Some(1)
        );
        assert_eq!(
            super::parse_backup_schedule_request(&serde_json::json!({"interval_hours": 720}))
                .unwrap(),
            Some(720)
        );
        for body in [
            serde_json::json!({}),
            serde_json::json!({"interval_hours": 1, "unknown": true}),
            serde_json::json!({"interval_hours": "24"}),
            serde_json::json!({"interval_hours": 1.5}),
        ] {
            assert_eq!(
                super::parse_backup_schedule_request(&body)
                    .unwrap_err()
                    .body
                    .code,
                "INVALID_BACKUP_SCHEDULE_REQUEST"
            );
        }
        for hours in [0, 721, -1] {
            assert_eq!(
                super::parse_backup_schedule_request(&serde_json::json!({"interval_hours": hours}))
                    .unwrap_err()
                    .body
                    .code,
                "INVALID_BACKUP_INTERVAL"
            );
        }
    }

    #[tokio::test]
    async fn backup_schedule_response_exposes_private_config_boolean_and_durable_last_run() {
        let (state, data_dir) = test_state().await;
        let mut tx = state.db.begin().await.unwrap();
        let empty = super::backup_schedule_response(&state, &mut tx)
            .await
            .unwrap();
        assert_eq!(
            empty,
            serde_json::json!({
                "operation": "backup_schedule",
                "backup_configured": false,
                "interval_hours": null,
                "next_run_at": null,
                "last_run": null,
            })
        );
        tx.commit().await.unwrap();

        let run_id = Uuid::new_v4().to_string();
        let now = chrono::Utc::now().timestamp();
        sqlx::query(
            "UPDATE instance_backup_schedule SET interval_hours=24,next_run_at=? WHERE schedule_id=1",
        )
        .bind(now + 86_400)
        .execute(&state.db)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO instance_scheduled_backup_runs(\
             run_id,scheduled_for,started_at,finished_at,status,result_code,migration_version,archive_bytes\
             ) VALUES(?,?,?,?,'succeeded','completed',27,4096)",
        )
        .bind(&run_id)
        .bind(now - 1)
        .bind(now - 1)
        .bind(now)
        .execute(&state.db)
        .await
        .unwrap();
        let mut tx = state.db.begin().await.unwrap();
        let configured = super::backup_schedule_response(&state, &mut tx)
            .await
            .unwrap();
        assert_eq!(configured["backup_configured"], false);
        assert_eq!(configured["interval_hours"], 24);
        assert!(configured["next_run_at"].as_str().is_some());
        assert_eq!(configured["last_run"]["run_id"], run_id);
        assert_eq!(configured["last_run"]["status"], "succeeded");
        assert_eq!(configured["last_run"]["archive_bytes"], 4096);
        assert_eq!(
            configured["last_run"]["scheduled_for"],
            super::backup_schedule_timestamp(now - 1).unwrap()
        );
        tx.commit().await.unwrap();
        state.db.close().await;
        fs::remove_dir_all(data_dir).unwrap();
    }
}
