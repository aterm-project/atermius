use super::{Envelope, MAX_SYNC_CURSOR_BYTES};
use crate::ApiError;
use axum::{
    middleware::Next,
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize};

// Room for an opaque cursor plus snapshot/limit query parameters. This is
// enforced in route middleware before Axum's Query extractor allocates any
// pagination string.
pub(super) const MAX_SYNC_QUERY_BYTES: usize = MAX_SYNC_CURSOR_BYTES + 64;

#[derive(Debug, Deserialize, Serialize)]
pub struct PushRequest {
    pub protocol_version: u32,
    pub server_generation: String,
    pub vault_id: String,
    pub device_id: String,
    pub batch_id: String,
    pub operations: Vec<Envelope>,
}

#[derive(Deserialize)]
pub struct ChangesQuery {
    pub cursor: Option<String>,
    pub limit: Option<u32>,
}

#[derive(Deserialize)]
pub struct HistoryQuery {
    pub snapshot_id: Option<String>,
    pub cursor: Option<String>,
    pub limit: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct ConflictChangesQuery {
    pub after_seq: Option<String>,
    pub limit: Option<String>,
    pub server_generation: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct SnapshotQuery {
    pub limit: Option<String>,
    pub page_cursor: Option<String>,
}

#[derive(Deserialize)]
pub struct ConflictRequest {
    pub envelope: Envelope,
}

#[derive(Deserialize)]
pub struct ResolveConflict {
    pub resolved_revision_id: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct PurgeRecordRequest {
    pub expected_deleted_revision_id: String,
    pub expected_deleted_seq: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct UpdateAutomaticPurgeRequest {
    pub expected_deleted_revision_id: String,
    pub expected_deleted_seq: String,
    pub expected_policy_revision: String,
    pub enabled: bool,
}

pub async fn guard_sync_query_length(request: axum::extract::Request, next: Next) -> Response {
    if request
        .uri()
        .query()
        .is_some_and(|query| query.len() > MAX_SYNC_QUERY_BYTES)
    {
        return ApiError::bad_request("INVALID_CURSOR", "cursor is invalid").into_response();
    }
    next.run(request).await
}

pub(super) fn parse_history_limit(limit: Option<&str>) -> Result<i64, ApiError> {
    let limit = match limit {
        Some(value) => value.parse::<i64>().map_err(|_| {
            ApiError::bad_request("INVALID_LIMIT", "history page limit must be from 1 to 500")
        })?,
        None => 500,
    };
    if !(1..=500).contains(&limit) {
        return Err(ApiError::bad_request(
            "INVALID_LIMIT",
            "history page limit must be from 1 to 500",
        ));
    }
    Ok(limit)
}

pub(super) fn required_history_snapshot_id(value: Option<&str>) -> Result<&str, ApiError> {
    value
        .filter(|snapshot_id| crate::is_canonical_uuid(snapshot_id))
        .ok_or_else(|| {
            ApiError::bad_request(
                "INVALID_SNAPSHOT_ID",
                "snapshot_id must be a lowercase canonical UUID",
            )
        })
}

#[derive(Debug)]
pub(super) struct ParsedConflictChangesQuery {
    pub(super) after_seq: i64,
    pub(super) after_seq_wire: String,
    pub(super) limit: i64,
    pub(super) server_generation: Option<String>,
}

pub(super) fn parse_conflict_changes_query(
    query: ConflictChangesQuery,
) -> Result<ParsedConflictChangesQuery, ApiError> {
    let has_after_seq = query.after_seq.is_some();
    let after_seq_wire = query.after_seq.unwrap_or_else(|| "0".to_owned());
    if after_seq_wire.is_empty()
        || !after_seq_wire.bytes().all(|byte| byte.is_ascii_digit())
        || (after_seq_wire.len() > 1 && after_seq_wire.starts_with('0'))
    {
        return Err(ApiError::bad_request(
            "INVALID_AFTER_SEQ",
            "after_seq must be a canonical non-negative decimal string",
        ));
    }
    let after_seq = after_seq_wire.parse::<i64>().map_err(|_| {
        ApiError::bad_request(
            "INVALID_AFTER_SEQ",
            "after_seq must be a canonical non-negative decimal string",
        )
    })?;
    let limit = match query.limit.as_deref() {
        Some(value) => parse_history_limit(Some(value))?,
        None => 100,
    };
    if has_after_seq && query.server_generation.is_none() {
        return Err(ApiError::bad_request(
            "SERVER_GENERATION_REQUIRED",
            "server_generation is required when continuing from an after_seq checkpoint",
        ));
    }
    if query
        .server_generation
        .as_deref()
        .is_some_and(|generation| !crate::is_canonical_uuid(generation))
    {
        return Err(ApiError::bad_request(
            "INVALID_SERVER_GENERATION",
            "server_generation must be a lowercase canonical UUID",
        ));
    }
    Ok(ParsedConflictChangesQuery {
        after_seq,
        after_seq_wire,
        limit,
        server_generation: query.server_generation,
    })
}
