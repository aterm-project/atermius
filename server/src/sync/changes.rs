use super::{
    ChangesQuery, ConflictChangesQuery,
    requests::{ParsedConflictChangesQuery, parse_conflict_changes_query},
};
use crate::{ApiError, AppState, current_sync_user};
use axum::{
    Json,
    extract::{Path, Query, State},
    http::HeaderMap,
};
use serde_json::Value;

pub async fn changes(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Query(q): Query<ChangesQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    changes_for_user(&state, &user, &vault, q).await
}

pub(super) async fn changes_for_user(
    state: &AppState,
    user: &crate::auth::AuthUser,
    vault: &str,
    q: ChangesQuery,
) -> Result<Json<Value>, ApiError> {
    let limit = q.limit.unwrap_or(500).clamp(1, 500) as i64;
    let response = state
        .sync_repository
        .read_changes_page(crate::sync_repository::ChangesPageCommand {
            user: user.clone(),
            vault_id: vault.to_owned(),
            raw_cursor: q.cursor,
            limit,
            cursor_key: *state.cursor_key,
            generation: state.instance.generation.clone(),
            #[cfg(test)]
            test_pause: None,
        })
        .await?;
    Ok(Json(response))
}

/// Returns the append-only per-vault stream of conflict creation and first
/// successful resolution events. The high watermark and rows share one read
/// transaction, so pages are always a prefix of one coherent database view.
pub async fn conflict_changes(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Query(query): Query<ConflictChangesQuery>,
) -> Result<Json<Value>, ApiError> {
    let parsed = parse_conflict_changes_query(query)?;
    let user = current_sync_user(&state, &headers).await?;
    conflict_changes_for_user(&state, &user, &vault, parsed).await
}

pub(super) async fn conflict_changes_for_user(
    state: &AppState,
    user: &crate::auth::AuthUser,
    vault: &str,
    parsed: ParsedConflictChangesQuery,
) -> Result<Json<Value>, ApiError> {
    let response = state
        .sync_repository
        .read_conflict_changes_page(crate::sync_repository::ConflictChangesPageCommand {
            user: user.clone(),
            vault_id: vault.to_owned(),
            after_seq: parsed.after_seq,
            after_seq_wire: parsed.after_seq_wire,
            limit: parsed.limit,
            server_generation: parsed.server_generation,
            generation: state.instance.generation.clone(),
            #[cfg(test)]
            test_pause: None,
        })
        .await?;
    Ok(Json(response))
}
