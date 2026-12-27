//! Job submission, idempotency, listing and archive selection.

mod restore;
#[cfg(test)]
mod restore_tests;

use super::{
    AdminJobAction, AdminJobAuditStage, MAX_ADMIN_PAGE_OFFSET, parse_page_number,
    precheck_instance_admin, require_instance_admin_read_tx, require_instance_admin_write_tx,
    worker::spawn_admin_job,
};
use crate::{ApiError, AppState, audit, auth, now_rfc3339};
use axum::{
    Json,
    extract::{Query, State, rejection::JsonRejection},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use uuid::Uuid;

pub use restore::{DiscardRestoreStageRequest, discard_restore_stage};
pub(crate) use restore::{recover_interrupted_jobs, validate_restore_job_id};

const DEFAULT_ADMIN_JOB_PAGE_SIZE: u32 = 50;
const MAX_ADMIN_JOB_PAGE_SIZE: u32 = 100;

#[derive(Debug, Deserialize)]
pub struct AdminJobListQuery {
    limit: Option<String>,
    offset: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CreateAdminJobRequest {
    request_id: String,
    action: AdminJobAction,
    #[serde(default, deserialize_with = "deserialize_archive_id_field")]
    archive_id: ArchiveIdField,
    #[serde(default, deserialize_with = "deserialize_archive_source_field")]
    archive_source: ArchiveSourceField,
}

#[derive(Debug, Default)]
enum ArchiveIdField {
    #[default]
    Missing,
    Present(Option<String>),
}

#[derive(Debug, Default)]
enum ArchiveSourceField {
    #[default]
    Missing,
    Present(Option<String>),
}

fn deserialize_archive_id_field<'de, D>(deserializer: D) -> Result<ArchiveIdField, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Option::<String>::deserialize(deserializer).map(ArchiveIdField::Present)
}

fn deserialize_archive_source_field<'de, D>(deserializer: D) -> Result<ArchiveSourceField, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Option::<String>::deserialize(deserializer).map(ArchiveSourceField::Present)
}

pub async fn list_jobs(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<AdminJobListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_ADMIN_JOB_PAGE_SIZE,
        1,
        MAX_ADMIN_JOB_PAGE_SIZE,
        "INVALID_LIMIT",
    )?;
    let offset = parse_page_number(
        query.offset.as_deref(),
        0,
        0,
        MAX_ADMIN_PAGE_OFFSET,
        "INVALID_OFFSET",
    )?;

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_jobs::list_jobs(
                &state,
                &user,
                &state.config.admin_usernames,
                i64::from(limit),
                i64::from(offset),
            )
            .await?,
        ));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM instance_admin_jobs")
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let rows = sqlx::query(
        "SELECT j.job_id,j.request_id,j.action,j.archive_id,j.archive_source,j.status, \
            j.requested_at,j.started_at,j.finished_at,j.result_code, \
            CASE WHEN j.requested_by_user_id=? AND j.action='restore' AND j.status='succeeded' \
                 THEN COALESCE(s.status,'unverified') ELSE NULL END AS restore_stage_status \
         FROM instance_admin_jobs j LEFT JOIN instance_admin_restore_stages s ON s.restore_job_id=j.job_id \
         ORDER BY j.requested_at DESC,j.job_id DESC LIMIT ? OFFSET ?",
    )
    .bind(&user.user_id)
    .bind(i64::from(limit))
    .bind(i64::from(offset))
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let jobs: Vec<Value> = rows.iter().map(admin_job_dto).collect();
    tx.commit().await.map_err(ApiError::internal)?;
    let mut supported_actions = vec![
        "maintenance",
        "backup",
        "restore",
        "backup_status",
        "backup_replication",
        "backup_schedule",
        "restore_stage_discard",
    ];
    if crate::backup_replication::settings_configured(&state.config) {
        supported_actions.push("restore_replica");
    }
    Ok(Json(json!({
        "jobs": jobs,
        "total": total,
        "supported_actions": supported_actions,
    })))
}

pub async fn list_restore_sources(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<AdminJobListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_ADMIN_JOB_PAGE_SIZE,
        1,
        MAX_ADMIN_JOB_PAGE_SIZE,
        "INVALID_LIMIT",
    )?;
    let offset = parse_page_number(
        query.offset.as_deref(),
        0,
        0,
        MAX_ADMIN_PAGE_OFFSET,
        "INVALID_OFFSET",
    )?;
    if state.pg_sync_only {
        crate::pg_admin_jobs::ensure_instance_admin(&state, &user, &state.config.admin_usernames)
            .await?;
    } else {
        let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
        require_instance_admin_read_tx(&mut tx, &state, &user).await?;
        tx.commit().await.map_err(ApiError::internal)?;
    }

    let settings = crate::backup::configured_backup_paths(&state.config)
        .map_err(|_| backup_not_configured_error())?;
    let sources =
        crate::backup::list_server_generated_restore_sources_with_settings(&state, &settings)
            .await?;
    let total = sources.len();
    let sources = sources
        .into_iter()
        .skip(offset as usize)
        .take(limit as usize)
        .map(|source| {
            json!({
                "archive_id": source.archive_id,
                "created_at": source.created_at,
                "archive_bytes": source.archive_bytes,
                "origin": source.origin,
                "source": source.source,
            })
        })
        .collect::<Vec<_>>();
    Ok(Json(json!({"sources": sources, "total": total})))
}

pub async fn create_job(
    State(state): State<AppState>,
    headers: HeaderMap,
    request: Result<Json<CreateAdminJobRequest>, JsonRejection>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_JOB_REQUEST",
            "request body must contain a canonical request_id and supported action",
        )
    })?;
    let request_id = validate_admin_job_request_id(&request.request_id)?;
    let action = request.action.as_str();
    let (archive_id, archive_source) =
        validate_action_archive(request.action, &request.archive_id, &request.archive_source)?;
    let stored_archive_source = archive_source
        .map(crate::backup_replication::ArchiveSource::as_str)
        .unwrap_or("local");

    if state.pg_sync_only {
        if request.action == AdminJobAction::Maintenance {
            let (status, body) = crate::pg_admin_jobs::create_maintenance_job(
                &state,
                &user,
                &state.config.admin_usernames,
                &request_id,
            )
            .await?;
            return Ok((status, Json(body)));
        }
        let (status, body) = crate::pg_admin_jobs::create_action_job(
            &state,
            &user,
            &state.config.admin_usernames,
            &request_id,
            action,
            archive_id.as_deref(),
            archive_source,
        )
        .await?;
        return Ok((status, Json(body)));
    }

    // Avoid acquiring SQLite's global writer for ordinary authenticated users,
    // then recheck account, device, session and allowlist under the writer.
    precheck_instance_admin(&state, &user.user_id).await?;

    // Preserve idempotent retries even if retention has since removed a
    // completed source, while keeping filesystem catalog work outside the
    // global SQLite writer transaction.
    let mut preflight_tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut preflight_tx, &state, &user).await?;
    let existing = sqlx::query(
        "SELECT j.job_id,j.request_id,j.action,j.archive_id,j.archive_source,j.status,j.requested_at, \
            j.started_at,j.finished_at,j.result_code,j.requested_by_user_id, \
            CASE WHEN j.action='restore' AND j.status='succeeded' \
                 THEN COALESCE(s.status,'unverified') ELSE NULL END AS restore_stage_status \
         FROM instance_admin_jobs j LEFT JOIN instance_admin_restore_stages s ON s.restore_job_id=j.job_id \
         WHERE j.request_id=?",
    )
    .bind(&request_id)
    .fetch_optional(&mut *preflight_tx)
    .await
    .map_err(ApiError::internal)?;
    if let Some(existing) = existing {
        if existing.get::<String, _>("requested_by_user_id") != user.user_id
            || existing.get::<String, _>("action") != action
            || existing.get::<Option<String>, _>("archive_id") != archive_id
            || existing.get::<String, _>("archive_source") != stored_archive_source
        {
            return Err(ApiError::conflict(
                "JOB_REQUEST_ID_CONFLICT",
                "request_id is already associated with a different job request",
            ));
        }
        let job = admin_job_dto(&existing);
        let queued = existing.get::<String, _>("status") == "queued";
        preflight_tx.commit().await.map_err(ApiError::internal)?;
        if queued {
            spawn_admin_job(state, job["job_id"].as_str().unwrap_or_default());
        }
        return Ok((StatusCode::ACCEPTED, Json(json!({"job": job}))));
    }
    preflight_tx.commit().await.map_err(ApiError::internal)?;

    if request.action == AdminJobAction::Restore {
        let settings = crate::backup::configured_backup_paths(&state.config)
            .map_err(|_| backup_not_configured_error())?;
        let archive_id = archive_id.as_deref().unwrap_or_default();
        let source = archive_source.ok_or_else(invalid_admin_job_request)?;
        if !crate::backup::server_generated_restore_source_exists(
            &state, archive_id, source, &settings,
        )
        .await?
        {
            return Err(ApiError::conflict(
                "RESTORE_SOURCE_UNAVAILABLE",
                "the selected server backup is unavailable for restore",
            ));
        }
    }

    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut tx, &state, &user).await?;

    if let Some(existing) = sqlx::query(
        "SELECT j.job_id,j.request_id,j.action,j.archive_id,j.archive_source,j.status,j.requested_at, \
            j.started_at,j.finished_at,j.result_code,j.requested_by_user_id, \
            CASE WHEN j.action='restore' AND j.status='succeeded' \
                 THEN COALESCE(s.status,'unverified') ELSE NULL END AS restore_stage_status \
         FROM instance_admin_jobs j LEFT JOIN instance_admin_restore_stages s ON s.restore_job_id=j.job_id \
         WHERE j.request_id=?",
    )
    .bind(&request_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    {
        if existing.get::<String, _>("requested_by_user_id") != user.user_id
            || existing.get::<String, _>("action") != action
            || existing.get::<Option<String>, _>("archive_id") != archive_id
            || existing.get::<String, _>("archive_source") != stored_archive_source
        {
            return Err(ApiError::conflict(
                "JOB_REQUEST_ID_CONFLICT",
                "request_id is already associated with a different job request",
            ));
        }
        let job = admin_job_dto(&existing);
        let queued = existing.get::<String, _>("status") == "queued";
        tx.commit().await.map_err(ApiError::internal)?;
        if queued {
            spawn_admin_job(state, job["job_id"].as_str().unwrap_or_default());
        }
        return Ok((StatusCode::ACCEPTED, Json(json!({"job": job}))));
    }

    if request.action == AdminJobAction::Backup
        && crate::backup::configured_backup_paths(&state.config).is_err()
    {
        return Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "BACKUP_NOT_CONFIGURED",
            "server-side encrypted backup is not configured",
        ));
    }

    let already_active: Option<String> = sqlx::query_scalar(
        "SELECT job_id FROM instance_admin_jobs WHERE status IN ('queued','running') LIMIT 1",
    )
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if already_active.is_some() {
        return Err(ApiError::conflict(
            "MAINTENANCE_ALREADY_RUNNING",
            "an instance-admin job is already queued or running",
        ));
    }

    let job_id = Uuid::new_v4().to_string();
    let requested_at = now_rfc3339();
    let now_epoch = chrono::Utc::now().timestamp();
    sqlx::query(
        "INSERT INTO instance_admin_jobs(job_id,request_id,requested_by_user_id,requested_by_device_id,action,archive_id,archive_source,status,requested_at) \
         VALUES(?,?,?,?,?,?,?,'queued',?)",
    )
    .bind(&job_id)
    .bind(&request_id)
    .bind(&user.user_id)
    .bind(&user.device_id)
    .bind(action)
    .bind(&archive_id)
    .bind(stored_archive_source)
    .bind(&requested_at)
    .execute(&mut *tx)
    .await
    .map_err(|error| {
        if error
            .as_database_error()
            .is_some_and(|database_error| database_error.is_unique_violation())
        {
            ApiError::conflict(
                "MAINTENANCE_ALREADY_RUNNING",
                "an instance-admin job is already queued or running",
            )
        } else {
            ApiError::internal(error)
        }
    })?;
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        request.action.event(AdminJobAuditStage::Requested),
        "admin_job",
        Some(&job_id),
        now_epoch,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;

    let job = json!({
        "job_id": job_id,
        "request_id": request_id,
        "action": action,
        "status": "queued",
        "requested_at": requested_at,
        "started_at": Value::Null,
        "finished_at": Value::Null,
        "result_code": Value::Null,
        "archive_id": archive_id,
        "archive_source": archive_source.map(|source| source.as_str()),
        "restore_stage_status": Value::Null,
    });
    spawn_admin_job(state, &job_id);
    Ok((StatusCode::ACCEPTED, Json(json!({"job": job}))))
}

fn admin_job_dto(row: &sqlx::sqlite::SqliteRow) -> Value {
    json!({
        "job_id": row.get::<String, _>("job_id"),
        "request_id": row.get::<String, _>("request_id"),
        "action": row.get::<String, _>("action"),
        "archive_id": row.get::<Option<String>, _>("archive_id"),
        "archive_source": if row.get::<String, _>("action") == "restore" {
            Some(row.get::<String, _>("archive_source"))
        } else {
            None::<String>
        },
        "status": row.get::<String, _>("status"),
        "requested_at": row.get::<String, _>("requested_at"),
        "started_at": row.get::<Option<String>, _>("started_at"),
        "finished_at": row.get::<Option<String>, _>("finished_at"),
        "result_code": row.get::<Option<String>, _>("result_code"),
        "restore_stage_status": row
            .try_get::<Option<String>, _>("restore_stage_status")
            .unwrap_or(None),
    })
}

fn invalid_admin_job_request() -> ApiError {
    ApiError::bad_request(
        "INVALID_JOB_REQUEST",
        "request body does not match a supported administrator job action",
    )
}

fn backup_not_configured_error() -> ApiError {
    ApiError::new(
        StatusCode::SERVICE_UNAVAILABLE,
        "BACKUP_NOT_CONFIGURED",
        "server-side encrypted backup is not configured",
    )
}

fn validate_action_archive(
    action: AdminJobAction,
    archive_id: &ArchiveIdField,
    archive_source: &ArchiveSourceField,
) -> Result<
    (
        Option<String>,
        Option<crate::backup_replication::ArchiveSource>,
    ),
    ApiError,
> {
    match (action, archive_id, archive_source) {
        (
            AdminJobAction::Restore,
            ArchiveIdField::Present(Some(value)),
            ArchiveSourceField::Present(Some(source)),
        ) => Ok((
            Some(validate_admin_archive_id(value)?),
            Some(crate::backup_replication::ArchiveSource::parse(source)?),
        )),
        (AdminJobAction::Restore, ArchiveIdField::Missing | ArchiveIdField::Present(None), _)
        | (
            AdminJobAction::Restore,
            _,
            ArchiveSourceField::Missing | ArchiveSourceField::Present(None),
        ) => Err(invalid_admin_job_request()),
        (
            AdminJobAction::Maintenance | AdminJobAction::Backup,
            ArchiveIdField::Missing,
            ArchiveSourceField::Missing,
        ) => Ok((None, None)),
        _ => Err(invalid_admin_job_request()),
    }
}

pub(crate) fn validate_admin_job_request_id(request_id: &str) -> Result<String, ApiError> {
    let parsed = Uuid::parse_str(request_id).map_err(|_| {
        ApiError::bad_request(
            "INVALID_REQUEST_ID",
            "request_id must be a canonical lowercase UUID",
        )
    })?;
    if parsed.to_string() != request_id {
        return Err(ApiError::bad_request(
            "INVALID_REQUEST_ID",
            "request_id must be a canonical lowercase UUID",
        ));
    }
    Ok(request_id.to_owned())
}

fn validate_admin_archive_id(archive_id: &str) -> Result<String, ApiError> {
    let parsed = Uuid::parse_str(archive_id).map_err(|_| {
        ApiError::bad_request(
            "INVALID_ARCHIVE_ID",
            "archive_id must be a canonical lowercase UUID",
        )
    })?;
    if parsed.to_string() != archive_id {
        return Err(ApiError::bad_request(
            "INVALID_ARCHIVE_ID",
            "archive_id must be a canonical lowercase UUID",
        ));
    }
    Ok(archive_id.to_owned())
}

#[cfg(test)]
mod tests {
    use super::{
        AdminJobAction, ArchiveIdField, ArchiveSourceField, CreateAdminJobRequest,
        validate_action_archive, validate_admin_job_request_id,
    };
    use uuid::Uuid;

    #[test]
    fn fixed_job_requests_are_exact_and_use_canonical_uuid() {
        let request_id = Uuid::new_v4().to_string();
        let parsed: CreateAdminJobRequest = serde_json::from_value(serde_json::json!({
            "request_id": request_id.clone(),
            "action": "maintenance"
        }))
        .unwrap();
        assert_eq!(parsed.action.as_str(), "maintenance");
        assert!(validate_admin_job_request_id(&parsed.request_id).is_ok());

        let backup: CreateAdminJobRequest = serde_json::from_value(serde_json::json!({
            "request_id": request_id.clone(),
            "action": "backup"
        }))
        .unwrap();
        assert_eq!(backup.action.as_str(), "backup");

        let archive_id = Uuid::new_v4().to_string();
        let restore: CreateAdminJobRequest = serde_json::from_value(serde_json::json!({
            "request_id": request_id.clone(),
            "action": "restore",
            "archive_id": archive_id,
            "archive_source": "local",
        }))
        .unwrap();
        assert_eq!(restore.action.as_str(), "restore");
        let super::ArchiveIdField::Present(Some(restore_archive_id)) = restore.archive_id else {
            panic!("restore archive id must be present");
        };
        assert!(super::validate_admin_archive_id(&restore_archive_id).is_ok());

        for malformed in [
            serde_json::json!({"request_id": request_id.clone(), "action": "maintenance", "path": "/tmp/out"}),
            serde_json::json!({"request_id": request_id.clone()}),
        ] {
            assert!(serde_json::from_value::<CreateAdminJobRequest>(malformed).is_err());
        }
        let restore_without_archive: CreateAdminJobRequest = serde_json::from_value(
            serde_json::json!({"request_id": request_id.clone(), "action": "restore"}),
        )
        .unwrap();
        assert!(
            validate_action_archive(
                restore_without_archive.action,
                &restore_without_archive.archive_id,
                &restore_without_archive.archive_source,
            )
            .is_err()
        );
        let restore_null_archive: CreateAdminJobRequest = serde_json::from_value(
            serde_json::json!({"request_id": request_id.clone(), "action": "restore", "archive_id": null, "archive_source": "local"}),
        )
        .unwrap();
        assert!(
            validate_action_archive(
                restore_null_archive.action,
                &restore_null_archive.archive_id,
                &restore_null_archive.archive_source,
            )
            .is_err()
        );
        assert!(
            validate_action_archive(
                AdminJobAction::Backup,
                &ArchiveIdField::Present(None),
                &ArchiveSourceField::Missing,
            )
            .is_err()
        );
        assert!(
            validate_action_archive(
                AdminJobAction::Restore,
                &ArchiveIdField::Present(Some(Uuid::new_v4().to_string())),
                &ArchiveSourceField::Missing,
            )
            .is_err()
        );
        let uppercase = request_id.to_uppercase();
        assert!(validate_admin_job_request_id(&uppercase).is_err());
    }
}
