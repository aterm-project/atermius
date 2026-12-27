use super::SnapshotQuery;
use crate::{ApiError, AppState, current_sync_user};
use axum::{
    Json,
    extract::{Path, Query, State},
    http::HeaderMap,
};
use serde_json::Value;

pub async fn create_snapshot(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    let response = state
        .sync_repository
        .create_snapshot(crate::sync_repository::CreateSnapshotCommand {
            user,
            vault_id: vault,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await?;
    Ok(Json(response))
}

pub async fn get_snapshot(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Query(query): Query<SnapshotQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = current_sync_user(&state, &headers).await?;
    get_snapshot_for_user(&state, &user, &id, query).await
}

pub(super) async fn get_snapshot_for_user(
    state: &AppState,
    user: &crate::auth::AuthUser,
    id: &str,
    query: SnapshotQuery,
) -> Result<Json<Value>, ApiError> {
    let page = match (query.limit.as_deref(), query.page_cursor) {
        (None, None) => None,
        (limit, page_cursor) => {
            let limit = match limit {
                Some(value)
                    if !value.is_empty()
                        && value.bytes().all(|byte| byte.is_ascii_digit())
                        && !(value.len() > 1 && value.starts_with('0')) =>
                {
                    value.parse::<i64>().map_err(|_| {
                        ApiError::bad_request(
                            "INVALID_LIMIT",
                            "snapshot page limit must be from 1 to 500",
                        )
                    })?
                }
                Some(_) => {
                    return Err(ApiError::bad_request(
                        "INVALID_LIMIT",
                        "snapshot page limit must be from 1 to 500",
                    ));
                }
                None => 100,
            };
            if !(1..=500).contains(&limit) {
                return Err(ApiError::bad_request(
                    "INVALID_LIMIT",
                    "snapshot page limit must be from 1 to 500",
                ));
            }
            Some(crate::sync_repository::SnapshotPageRequest { limit, page_cursor })
        }
    };
    let response = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: user.clone(),
            snapshot_id: id.to_owned(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page,
        })
        .await?;
    Ok(Json(response))
}
