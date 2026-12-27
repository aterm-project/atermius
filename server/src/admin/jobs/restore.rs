//! Restore stage discard, interrupted job recovery and stage reconciliation.

use super::{backup_not_configured_error, validate_admin_job_request_id};
use crate::admin::{
    AdminJobAction, AdminJobAuditStage, precheck_instance_admin, require_instance_admin_write_tx,
};
use crate::{ApiError, AppState, audit, auth, now_rfc3339};
use axum::{
    Json,
    extract::{Path, State, rejection::JsonRejection},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use uuid::Uuid;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DiscardRestoreStageRequest {
    pub(crate) request_id: String,
}

pub async fn discard_restore_stage(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(restore_job_id): Path<String>,
    request: Result<Json<DiscardRestoreStageRequest>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    if state.pg_sync_only {
        return crate::pg_admin_jobs::discard_restore_stage(
            state,
            headers,
            restore_job_id,
            request,
        )
        .await;
    }
    let user = auth::authenticate(&state, &headers).await?;
    validate_restore_job_id(&restore_job_id)?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_RESTORE_STAGE_DISCARD_REQUEST",
            "request body must contain only a canonical request_id",
        )
    })?;
    let _request_id = validate_admin_job_request_id(&request.request_id)?;
    precheck_instance_admin(&state, &user.user_id).await?;

    let _maintenance_guard = crate::acquire_instance_maintenance_lock(&state).await?;
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut tx, &state, &user).await?;
    let Some(job) = sqlx::query(
        "SELECT requested_by_user_id,action,archive_id,archive_source,archive_sha256,status,result_code \
         FROM instance_admin_jobs WHERE job_id=?",
    )
    .bind(&restore_job_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    else {
        return Err(ApiError::not_found());
    };
    if job.get::<String, _>("requested_by_user_id") != user.user_id
        || job.get::<String, _>("action") != "restore"
    {
        return Err(ApiError::not_found());
    }
    if job.get::<String, _>("status") != "succeeded"
        || job.get::<Option<String>, _>("result_code").as_deref() != Some("completed")
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_NOT_READY",
            "the requested restore stage is not ready to discard",
        ));
    }
    let archive_id: String = job
        .get::<Option<String>, _>("archive_id")
        .ok_or_else(|| ApiError::internal("completed restore job has no archive id"))?;
    let archive_source = crate::backup_replication::ArchiveSource::parse(
        job.get::<String, _>("archive_source").as_str(),
    )?;
    let archive_sha256: String = job
        .get::<Option<String>, _>("archive_sha256")
        .ok_or_else(|| ApiError::internal("completed restore job has no archive digest"))?;

    let lifecycle = sqlx::query(
        "SELECT generation,status,discarded_at FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&restore_job_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if let Some(row) = lifecycle.as_ref()
        && row.get::<String, _>("status") == "discarded"
    {
        let discarded_at: String = row
            .get::<Option<String>, _>("discarded_at")
            .ok_or_else(|| ApiError::internal("discarded restore stage has no timestamp"))?;
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(Json(restore_stage_discard_receipt(
            &restore_job_id,
            &discarded_at,
        )));
    }

    crate::backup::configured_backup_paths(&state.config)
        .map_err(|_| backup_not_configured_error())?;
    let lifecycle_status = lifecycle.as_ref().map(|row| row.get::<String, _>("status"));
    let lifecycle_generation = lifecycle
        .as_ref()
        .map(|row| row.get::<String, _>("generation"));
    let is_resuming = lifecycle_status.as_deref() == Some("discarding");
    let generation = crate::backup::validate_admin_restore_stage_for_discard(
        &state,
        &restore_job_id,
        &archive_id,
        archive_source,
        &archive_sha256,
        lifecycle_generation.as_deref(),
        is_resuming,
    )
    .await
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the prepared restore copy cannot be safely discarded",
        )
    })?;
    if let Some(expected) = lifecycle_generation.as_deref()
        && generation != expected
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the prepared restore copy cannot be safely discarded",
        ));
    }

    match lifecycle_status.as_deref() {
        None => {
            sqlx::query(
                "INSERT INTO instance_admin_restore_stages(restore_job_id,generation,status,ready_at) \
                 VALUES(?,?,'ready',?)",
            )
            .bind(&restore_job_id)
            .bind(&generation)
            .bind(now_rfc3339())
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
            sqlx::query(
                "UPDATE instance_admin_restore_stages SET status='discarding', \
                    discard_requested_by_user_id=?,discard_requested_by_device_id=? \
                 WHERE restore_job_id=? AND status='ready'",
            )
            .bind(&user.user_id)
            .bind(&user.device_id)
            .bind(&restore_job_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        }
        Some("ready") => {
            sqlx::query(
                "UPDATE instance_admin_restore_stages SET status='discarding', \
                    discard_requested_by_user_id=?,discard_requested_by_device_id=? \
                 WHERE restore_job_id=? AND status='ready'",
            )
            .bind(&user.user_id)
            .bind(&user.device_id)
            .bind(&restore_job_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        }
        Some("discarding") => {}
        Some("discarded") => unreachable!("discarded stages returned above"),
        Some(_) => return Err(ApiError::internal("restore stage lifecycle is invalid")),
    }
    tx.commit().await.map_err(ApiError::internal)?;

    crate::backup::discard_admin_restore_stage_files(
        &state,
        &restore_job_id,
        &archive_id,
        archive_source,
        &archive_sha256,
        &generation,
    )
    .await
    .map_err(|_| {
        ApiError::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "RESTORE_STAGE_DISCARD_FAILED",
            "the prepared restore copy could not be discarded; retry the request",
        )
    })?;

    let committed_at = finish_restore_stage_discard(&state, &restore_job_id).await?;
    Ok(Json(restore_stage_discard_receipt(
        &restore_job_id,
        &committed_at,
    )))
}

async fn finish_restore_stage_discard(
    state: &AppState,
    restore_job_id: &str,
) -> Result<String, ApiError> {
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let row = sqlx::query(
        "SELECT status,discard_requested_by_user_id,discard_requested_by_device_id,discarded_at \
         FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(restore_job_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(|| ApiError::internal("restore stage lifecycle is missing"))?;
    if row.get::<String, _>("status") == "discarded" {
        let discarded_at: String = row
            .get::<Option<String>, _>("discarded_at")
            .ok_or_else(|| ApiError::internal("discarded restore stage has no timestamp"))?;
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(discarded_at);
    }
    if row.get::<String, _>("status") != "discarding" {
        return Err(ApiError::internal("restore stage discard was not prepared"));
    }
    let actor_user_id: String = row
        .get::<Option<String>, _>("discard_requested_by_user_id")
        .ok_or_else(|| ApiError::internal("restore stage discard actor is missing"))?;
    let actor_device_id: String = row
        .get::<Option<String>, _>("discard_requested_by_device_id")
        .ok_or_else(|| ApiError::internal("restore stage discard device is missing"))?;
    let discarded_at = now_rfc3339();
    let changed = sqlx::query(
        "UPDATE instance_admin_restore_stages SET status='discarded',discarded_at=? \
         WHERE restore_job_id=? AND status='discarding'",
    )
    .bind(&discarded_at)
    .bind(restore_job_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .rows_affected();
    if changed == 1 {
        audit::record_instance_admin_event_tx(
            &mut tx,
            state,
            &actor_user_id,
            &actor_device_id,
            "admin.restore_stage_discarded",
            "admin_job",
            Some(restore_job_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(discarded_at)
}

fn restore_stage_discard_receipt(restore_job_id: &str, discarded_at: &str) -> Value {
    json!({
        "restore_stage": {
            "restore_job_id": restore_job_id,
            "status": "discarded",
            "discarded_at": discarded_at,
        }
    })
}

pub(crate) fn validate_restore_job_id(job_id: &str) -> Result<String, ApiError> {
    let parsed = Uuid::parse_str(job_id).map_err(|_| {
        ApiError::bad_request("INVALID_RESTORE_JOB_ID", "restore job id is invalid")
    })?;
    if parsed.to_string() != job_id {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_JOB_ID",
            "restore job id must use canonical lowercase UUID format",
        ));
    }
    Ok(parsed.to_string())
}

pub(crate) async fn recover_interrupted_jobs(state: &AppState) -> Result<(), ApiError> {
    let rows = sqlx::query(
        "SELECT job_id,requested_by_user_id,requested_by_device_id,action,archive_id,archive_source,archive_sha256 \
         FROM instance_admin_jobs WHERE status IN ('queued','running') ORDER BY requested_at,job_id",
    )
    .fetch_all(&state.db)
    .await
    .map_err(ApiError::internal)?;
    let mut recoveries = Vec::with_capacity(rows.len());
    for row in rows {
        let action = AdminJobAction::from_storage(row.get::<String, _>("action").as_str())?;
        let job_id: String = row.get("job_id");
        let recovered_restore = if action == AdminJobAction::Restore {
            let archive_id: Option<String> = row.get("archive_id");
            let archive_id = archive_id
                .ok_or_else(|| ApiError::internal("running restore job has no selected archive"))?;
            let archive_sha256: Option<String> = row.get("archive_sha256");
            let archive_source = crate::backup_replication::ArchiveSource::parse(
                row.get::<String, _>("archive_source").as_str(),
            )?;
            // Staging is isolated from the active data directory. A missing
            // backup mount or an invalid stage must interrupt this job without
            // preventing the live service from starting. Reconciliation never
            // replays work; on any failure it leaves untrusted stage paths
            // untouched and records the restore as interrupted.
            match crate::backup::reconcile_admin_restore_stage(
                state,
                &job_id,
                &archive_id,
                archive_source,
                archive_sha256.as_deref(),
            )
            .await
            {
                Ok(recovered) => Some(recovered),
                Err(error) => {
                    tracing::warn!(
                        target: crate::admin::LOG_TARGET,
                        job_id = %job_id,
                        error_code = %error.body.code,
                        "restore stage could not be reconciled safely; marking interrupted"
                    );
                    Some(false)
                }
            }
        } else {
            None
        };
        recoveries.push((row, action, recovered_restore));
    }

    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let finished_at = now_rfc3339();
    for (row, action, recovered_restore) in recoveries {
        let job_id: String = row.get("job_id");
        let recovered = recovered_restore == Some(true);
        let (status, result_code) = if recovered {
            ("succeeded", "completed")
        } else {
            ("interrupted", "interrupted")
        };
        let changed = sqlx::query(
            "UPDATE instance_admin_jobs SET status=?,finished_at=?,result_code=? \
             WHERE job_id=? AND status IN ('queued','running')",
        )
        .bind(status)
        .bind(&finished_at)
        .bind(result_code)
        .bind(&job_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if changed.rows_affected() == 1 {
            let user_id: String = row.get("requested_by_user_id");
            let device_id: String = row.get("requested_by_device_id");
            if recovered {
                audit::record_instance_admin_event_tx(
                    &mut tx,
                    state,
                    &user_id,
                    &device_id,
                    action.event(AdminJobAuditStage::Completed),
                    "admin_job",
                    Some(&job_id),
                    chrono::Utc::now().timestamp(),
                )
                .await?;
            } else {
                audit::record_instance_admin_failure_event_tx(
                    &mut tx,
                    state,
                    &user_id,
                    &device_id,
                    action.event(AdminJobAuditStage::Interrupted),
                    "admin_job",
                    Some(&job_id),
                    chrono::Utc::now().timestamp(),
                )
                .await?;
            }
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    recover_restore_stage_lifecycles(state).await
}

async fn recover_restore_stage_lifecycles(state: &AppState) -> Result<(), ApiError> {
    let pending = sqlx::query(
        "SELECT s.restore_job_id,s.generation,s.discard_requested_by_user_id, \
                s.discard_requested_by_device_id,j.requested_by_user_id,j.action, \
                j.archive_id,j.archive_source,j.archive_sha256,j.status,j.result_code \
         FROM instance_admin_restore_stages s \
         JOIN instance_admin_jobs j ON j.job_id=s.restore_job_id \
         WHERE s.status='discarding' ORDER BY s.ready_at,s.restore_job_id",
    )
    .fetch_all(&state.db)
    .await
    .map_err(ApiError::internal)?;
    let legacy_ready = sqlx::query(
        "SELECT j.job_id,j.archive_id,j.archive_source,j.archive_sha256 \
         FROM instance_admin_jobs j LEFT JOIN instance_admin_restore_stages s \
           ON s.restore_job_id=j.job_id \
         WHERE j.action='restore' AND j.status='succeeded' AND s.restore_job_id IS NULL \
         ORDER BY j.requested_at,j.job_id",
    )
    .fetch_all(&state.db)
    .await
    .map_err(ApiError::internal)?;
    if pending.is_empty() && legacy_ready.is_empty() {
        return Ok(());
    }
    if crate::backup::configured_backup_paths(&state.config).is_err() {
        return Ok(());
    }
    let _maintenance_guard = match crate::acquire_instance_maintenance_lock(state).await {
        Ok(guard) => guard,
        Err(error) => {
            tracing::warn!(
                target: crate::admin::LOG_TARGET,
                error_code = %error.body.code,
                "restore stage lifecycle reconciliation deferred because maintenance is locked"
            );
            return Ok(());
        }
    };

    for row in pending {
        let job_id: String = row.get("restore_job_id");
        let owner_id: String = row.get("requested_by_user_id");
        let discard_actor: Option<String> = row.get("discard_requested_by_user_id");
        let discard_device: Option<String> = row.get("discard_requested_by_device_id");
        let ready = row.get::<String, _>("action") == "restore"
            && row.get::<String, _>("status") == "succeeded"
            && row.get::<Option<String>, _>("result_code").as_deref() == Some("completed")
            && discard_actor.as_deref() == Some(owner_id.as_str())
            && discard_device.is_some();
        if !ready {
            tracing::warn!(
                target: crate::admin::LOG_TARGET,
                job_id = %job_id,
                "restore stage discard lifecycle did not match its durable job; leaving it pending"
            );
            continue;
        }
        let Some(archive_id) = row.get::<Option<String>, _>("archive_id") else {
            continue;
        };
        let Some(archive_sha256) = row.get::<Option<String>, _>("archive_sha256") else {
            continue;
        };
        let archive_source = match crate::backup_replication::ArchiveSource::parse(
            row.get::<String, _>("archive_source").as_str(),
        ) {
            Ok(source) => source,
            Err(_) => continue,
        };
        let generation: String = row.get("generation");
        if let Err(error) = crate::backup::discard_admin_restore_stage_files(
            state,
            &job_id,
            &archive_id,
            archive_source,
            &archive_sha256,
            &generation,
        )
        .await
        {
            tracing::warn!(
                target: crate::admin::LOG_TARGET,
                job_id = %job_id,
                error_code = %error.body.code,
                "restore stage discard recovery failed and remains retryable"
            );
            continue;
        }
        if let Err(error) = finish_restore_stage_discard(state, &job_id).await {
            tracing::warn!(
                target: crate::admin::LOG_TARGET,
                job_id = %job_id,
                error_code = %error.body.code,
                "restore stage discard finalization failed and remains retryable"
            );
        }
    }

    for row in legacy_ready {
        let job_id: String = row.get("job_id");
        let Some(archive_id) = row.get::<Option<String>, _>("archive_id") else {
            continue;
        };
        let Some(archive_sha256) = row.get::<Option<String>, _>("archive_sha256") else {
            continue;
        };
        let archive_source = match crate::backup_replication::ArchiveSource::parse(
            row.get::<String, _>("archive_source").as_str(),
        ) {
            Ok(source) => source,
            Err(_) => continue,
        };
        if let Err(error) = crate::backup::backfill_admin_restore_stage_ready(
            state,
            &job_id,
            &archive_id,
            archive_source,
            &archive_sha256,
        )
        .await
        {
            tracing::warn!(
                target: crate::admin::LOG_TARGET,
                job_id = %job_id,
                error_code = %error.body.code,
                "legacy restore stage could not be verified during lifecycle backfill"
            );
        }
    }
    Ok(())
}
