use super::{
    HistoryKind, HistoryQuery,
    requests::{parse_history_limit, required_history_snapshot_id},
};
use crate::{ApiError, AppState, current_sync_user};
use axum::{
    Json,
    extract::{Path, Query, State},
    http::HeaderMap,
};
use serde_json::Value;

pub async fn revision_history(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Query(query): Query<HistoryQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    history_page_for_user(&state, &user, &vault, query, HistoryKind::Revisions).await
}

pub async fn conflict_history(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Query(query): Query<HistoryQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    history_page_for_user(&state, &user, &vault, query, HistoryKind::Conflicts).await
}

pub(super) async fn history_page_for_user(
    state: &AppState,
    user: &crate::auth::AuthUser,
    vault: &str,
    query: HistoryQuery,
    kind: HistoryKind,
) -> Result<Json<Value>, ApiError> {
    let snapshot_id = required_history_snapshot_id(query.snapshot_id.as_deref())?;
    let limit = parse_history_limit(query.limit.as_deref())?;
    let response = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: user.clone(),
            vault_id: vault.to_owned(),
            snapshot_id: snapshot_id.to_owned(),
            kind,
            raw_cursor: query.cursor,
            limit,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await?;
    Ok(Json(response))
}

pub async fn get_revision(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, revision)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    get_revision_for_user(&state, &user, &vault, &revision).await
}

pub(super) async fn get_revision_for_user(
    state: &AppState,
    user: &crate::auth::AuthUser,
    vault: &str,
    revision: &str,
) -> Result<Json<Value>, ApiError> {
    let response = state
        .sync_repository
        .read_revision(crate::sync_repository::ReadRevisionCommand {
            user: user.clone(),
            vault_id: vault.to_owned(),
            revision_id: revision.to_owned(),
        })
        .await?;
    Ok(Json(response))
}

/// Returns the retained revisions of one record, newest first, bounded by the
/// instance's per-record history limit and the sync page byte budget.
pub async fn record_revisions(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, record)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    let response = state
        .sync_repository
        .read_record_revisions(crate::sync_repository::ReadRecordRevisionsCommand {
            user,
            vault_id: vault,
            record_id: record,
            default_record_history_limit: state.config.record_history_limit,
        })
        .await?;
    Ok(Json(response))
}
