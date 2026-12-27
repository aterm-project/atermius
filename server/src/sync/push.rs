use super::{MAX_BATCH_BYTES, PushRequest, envelope::verify_envelope};
use crate::{ApiError, AppState, current_sync_user, jcs, sha256_hex};
use axum::{
    Json,
    extract::{Path, State},
    http::HeaderMap,
};
use serde::Serialize;
use serde_json::Value;

const MAX_OPERATIONS: usize = 100;

#[derive(Serialize)]
pub struct CommitResult {
    pub op_id: String,
    pub revision_id: String,
    pub commit_seq: String,
    pub already_committed: bool,
}

pub async fn push(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(path_vault): Path<String>,
    Json(req): Json<PushRequest>,
) -> Result<Json<Value>, ApiError> {
    #[cfg(test)]
    {
        push_inner(state, headers, path_vault, req, None).await
    }
    #[cfg(not(test))]
    {
        push_inner(state, headers, path_vault, req).await
    }
}

pub(super) async fn push_inner(
    state: AppState,
    headers: HeaderMap,
    path_vault: String,
    req: PushRequest,
    #[cfg(test)] test_pause: Option<std::sync::Arc<crate::recovery::TestPause>>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    if req.vault_id != path_vault {
        return Err(ApiError::bad_request(
            "VAULT_MISMATCH",
            "vault id does not match route",
        ));
    }
    if req.device_id != user.device_id {
        return Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "request device does not match session device",
        ));
    }
    if req.protocol_version != 1 {
        return Err(ApiError::new(
            axum::http::StatusCode::UPGRADE_REQUIRED,
            "UPGRADE_REQUIRED",
            "protocol version is unsupported",
        ));
    }
    if req.server_generation != state.instance.generation {
        return Err(ApiError::gone(
            "SERVER_GENERATION_CHANGED",
            "server generation changed; create a fresh snapshot",
        ));
    }
    if !crate::is_canonical_uuid(&req.batch_id) {
        return Err(ApiError::bad_request(
            "INVALID_BATCH_ID",
            "batch_id must be a lowercase canonical UUID",
        ));
    }
    if req.operations.is_empty() || req.operations.len() > MAX_OPERATIONS {
        return Err(ApiError::bad_request(
            "INVALID_BATCH",
            "batch must contain 1 to 100 operations",
        ));
    }
    let digest = sha256_hex(&jcs(&req)?);
    if jcs(&req)?.len() > MAX_BATCH_BYTES {
        return Err(ApiError::too_large("sync batch exceeds 1 MiB"));
    }
    let public = state
        .sync_repository
        .active_device_signing_key(user.user_id.clone(), user.device_id.clone())
        .await?
        .ok_or_else(|| ApiError::forbidden("DEVICE_REVOKED", "device is not active"))?;
    let mut checked = Vec::with_capacity(req.operations.len());
    let mut opids = std::collections::HashSet::new();
    let mut recids = std::collections::HashSet::new();
    for env in &req.operations {
        let item = verify_envelope(&state, &public, &path_vault, &req.device_id, env)?;
        if !opids.insert(item.op_id.clone()) || !recids.insert(item.record_id.clone()) {
            return Err(ApiError::bad_request(
                "INVALID_BATCH",
                "batch may contain each operation and record only once",
            ));
        }
        checked.push(item);
    }
    // Reuse the Recovery/purge test gate to pause a real push request after
    // bearer, vault, device, generation, and signature preflight but before
    // it asks SQLite for the writer reservation. This seam is test-only and
    // normal router calls never install a gate.
    #[cfg(test)]
    if let Some(gate) = test_pause.as_ref() {
        gate.pause().await;
    }
    let response = state
        .sync_repository
        .commit_batch(crate::sync_repository::PushCommit {
            user,
            vault_id: path_vault,
            device_id: req.device_id,
            batch_id: req.batch_id,
            request_digest: digest,
            operations: checked,
            restore_retention_days: state.config.record_restore_retention_days,
            // Fallback only: the commit transaction reads the policy row.
            default_record_history_limit: state.config.record_history_limit,
            object_gc_grace_seconds: state.config.object_gc_grace_seconds,
        })
        .await?;
    Ok(Json(response))
}
