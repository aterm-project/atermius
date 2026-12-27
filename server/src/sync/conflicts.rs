use super::{
    ConflictRequest, ResolveConflict,
    envelope::{id_field, verify_envelope},
};
use crate::{ApiError, AppState, current_sync_user, jcs, sha256_hex};
use axum::{
    Json,
    extract::{Path, State},
    http::HeaderMap,
};
use serde_json::Value;
use uuid::Uuid;

pub(crate) fn conflict_resolution_retry(
    existing_revision_id: Option<&str>,
    requested_revision_id: &str,
) -> Result<bool, ApiError> {
    match existing_revision_id {
        None => Ok(false),
        Some(existing) if existing == requested_revision_id => Ok(true),
        Some(_) => Err(ApiError::conflict(
            "CONFLICT_ALREADY_RESOLVED",
            "conflict was already resolved",
        )),
    }
}

pub(crate) fn conflict_idempotency_retry(
    existing: Option<(String, String)>,
    request_digest: &str,
) -> Result<Option<String>, ApiError> {
    match existing {
        None => Ok(None),
        Some((conflict_id, stored_digest)) if stored_digest == request_digest => {
            Ok(Some(conflict_id))
        }
        Some(_) => Err(ApiError::conflict(
            "IDEMPOTENCY_KEY_REUSED",
            "conflict operation id was already used for different content",
        )),
    }
}

pub async fn create_conflict(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Json(req): Json<ConflictRequest>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    let env = &req.envelope;
    let did = id_field(&env.header, "device_id")?;
    if did != user.device_id {
        return Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "request device does not match session device",
        ));
    }
    let public = state
        .sync_repository
        .active_device_signing_key(user.user_id.clone(), did.clone())
        .await?
        .ok_or_else(|| ApiError::forbidden("DEVICE_REVOKED", "device is not active"))?;
    let checked = verify_envelope(&state, &public, &vault, &did, env)?;
    let request_digest = sha256_hex(&jcs(env)?);
    let id = Uuid::new_v4().to_string();
    let text = serde_json::to_string(env).map_err(ApiError::internal)?;
    let response = state
        .sync_repository
        .create_conflict(crate::sync_repository::CreateConflictCommand {
            user,
            vault_id: vault,
            device_id: did,
            conflict_id: id,
            request_digest,
            envelope_json: text,
            operation: checked,
        })
        .await?;
    Ok(Json(response))
}

pub async fn resolve_conflict(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id)): Path<(String, String)>,
    Json(req): Json<ResolveConflict>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    let response = state
        .sync_repository
        .resolve_conflict(crate::sync_repository::ResolveConflictCommand {
            user,
            vault_id: vault,
            conflict_id: id,
            resolved_revision_id: req.resolved_revision_id,
        })
        .await?;
    Ok(Json(response))
}
