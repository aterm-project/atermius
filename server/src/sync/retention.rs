use super::{PurgeRecordRequest, UpdateAutomaticPurgeRequest};
use crate::{ApiError, AppState, current_sync_user};
use axum::{
    Json,
    extract::{Path, State},
    http::HeaderMap,
};
use chrono::{Duration, Utc};
use serde_json::{Value, json};

pub(crate) fn record_restore_expired(
    restore_retention_days: i64,
    restore_expires_at: Option<&str>,
) -> ApiError {
    ApiError::conflict(
        "RECORD_RESTORE_EXPIRED",
        "the record restore window has expired; create a new record with a new ID",
    )
    .with_details(json!({
        "recovery": "create_new_record",
        "restore_retention_days": restore_retention_days,
        "restore_until": restore_expires_at,
        "restore_expires_at": restore_expires_at,
    }))
}

pub(crate) fn restore_deadline_elapsed(
    now: chrono::DateTime<chrono::Utc>,
    restore_until: chrono::DateTime<chrono::Utc>,
) -> bool {
    now >= restore_until
}

/// Permanently removes one expired tombstone from active server state. The
/// request names the exact tombstone revision and sequence so stale recycle
/// bin actions cannot purge a later delete/restore cycle.
pub async fn purge_record(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, record)): Path<(String, String)>,
    Json(request): Json<PurgeRecordRequest>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    if !user.declares_sync_redaction_v1 {
        return Err(ApiError::bad_request(
            "INVALID_REDACTION_MARKER",
            "exactly one X-Atermius-Redaction-Marker: v1 header is required",
        ));
    }
    if let Some(pool) = state.pg_sync_pool.as_ref() {
        let signer = crate::pg_record_redaction::PgRedactionProofSigner::new(
            (*state.instance).clone(),
            state.signing_key.clone(),
        );
        let repository = crate::pg_record_purge::PgRecordPurgeRepository::new(pool.clone(), signer);
        let response = repository
            .purge(
                &user,
                &vault,
                &record,
                &request.expected_deleted_revision_id,
                &request.expected_deleted_seq,
                state.config.object_gc_grace_seconds,
            )
            .await?;
        return Ok(Json(response));
    }
    let response = crate::record_purge::purge_record_sqlite(
        &state,
        &user,
        &vault,
        &record,
        &request.expected_deleted_revision_id,
        &request.expected_deleted_seq,
    )
    .await?;
    Ok(Json(response))
}

pub async fn update_automatic_purge_policy(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, record)): Path<(String, String)>,
    Json(request): Json<UpdateAutomaticPurgeRequest>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    let response = if let Some(pool) = state.pg_sync_pool.as_ref() {
        let signer = crate::pg_record_redaction::PgRedactionProofSigner::new(
            (*state.instance).clone(),
            state.signing_key.clone(),
        );
        crate::pg_record_purge::PgRecordPurgeRepository::new(pool.clone(), signer)
            .set_auto_purge_policy(
                &user,
                &vault,
                &record,
                &request.expected_deleted_revision_id,
                &request.expected_deleted_seq,
                &request.expected_policy_revision,
                request.enabled,
            )
            .await?
    } else {
        crate::record_purge::set_record_auto_purge_sqlite(
            &state,
            &user,
            &vault,
            &record,
            &request.expected_deleted_revision_id,
            &request.expected_deleted_seq,
            &request.expected_policy_revision,
            request.enabled,
        )
        .await?
    };
    Ok(Json(response))
}

/// Compacts a contiguous prefix of the ordered pull-event stream. Immutable
/// revisions, record heads, tombstones and the graveyard remain available for
/// snapshot rebuilds. The persisted sequence floor makes every cursor before
/// the retained prefix fail closed with CURSOR_EXPIRED.
pub async fn compact_expired_history(state: &AppState) -> Result<(), ApiError> {
    let now = Utc::now();
    crate::control::purge_due_vault_deletions(state, now.timestamp()).await?;
    crate::account::purge_due_account_deletions(state, now.timestamp()).await?;
    crate::presence::cleanup(state, now.timestamp()).await?;
    crate::host_activity::cleanup(state, now.timestamp()).await?;
    let now_text = now.to_rfc3339();
    let cutoff = (now - Duration::days(state.config.history_retention_days)).to_rfc3339();
    state
        .maintenance_repository
        .compact_history_events(cutoff)
        .await?;
    let now_epoch = now.timestamp();
    let audit_cutoff = now_epoch.saturating_sub(state.config.audit_retention_days * 86_400);
    state
        .maintenance_repository
        .compact_expired_payloads(crate::maintenance_repository::PayloadCleanupCommand {
            object_store: state.object_store.clone(),
            instance_id: state.instance.instance_id.clone(),
            now_text,
            now_epoch,
            audit_cutoff,
        })
        .await?;
    state
        .object_store
        .drain_delete_queue(&state.db, now_epoch, 100)
        .await?;
    crate::rate_limit::prune_expired(state, Utc::now().timestamp()).await?;
    Ok(())
}
