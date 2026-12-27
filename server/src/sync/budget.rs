use super::{MAX_SYNC_PAGE_RESPONSE_BYTES, MAX_SYNC_SNAPSHOT_RESPONSE_BYTES};
use crate::ApiError;
use serde_json::{Value, json};

pub(super) const SYNC_PAGE_METADATA_RESERVE_BYTES: usize = 4096;

pub(crate) fn sync_snapshot_payload_too_large() -> ApiError {
    ApiError::too_large("snapshot manifest exceeds the maximum serialized response size")
        .with_details(json!({
            "max_response_bytes": MAX_SYNC_SNAPSHOT_RESPONSE_BYTES,
            "recovery": "contact_server_operator",
        }))
}

pub(crate) fn ensure_sync_snapshot_response_fits(response: &Value) -> Result<(), ApiError> {
    let serialized_len = serde_json::to_vec(response)
        .map_err(ApiError::internal)?
        .len();
    if serialized_len > MAX_SYNC_SNAPSHOT_RESPONSE_BYTES {
        return Err(sync_snapshot_payload_too_large());
    }
    Ok(())
}

#[derive(Default)]
pub(crate) struct SyncPageBudget {
    pub(super) event_bytes: usize,
    pub(super) event_count: usize,
}

impl SyncPageBudget {
    /// Adds one serialized event if doing so leaves enough room for the fixed
    /// page wrapper. A rejected event does not change the budget, so callers
    /// can keep the cursor at the last event they actually returned.
    pub(crate) fn try_add(&mut self, event: &Value) -> Result<bool, ApiError> {
        let event_bytes = serde_json::to_vec(event).map_err(ApiError::internal)?.len();
        let separator_bytes = if self.event_count > 0 { 1 } else { 0 };
        let next = self
            .event_bytes
            .saturating_add(separator_bytes)
            .saturating_add(event_bytes);
        let event_budget =
            MAX_SYNC_PAGE_RESPONSE_BYTES.saturating_sub(SYNC_PAGE_METADATA_RESERVE_BYTES);
        if next > event_budget {
            return Ok(false);
        }
        self.event_bytes = next;
        self.event_count += 1;
        Ok(true)
    }
}

pub(crate) fn ensure_sync_page_response_fits(response: &Value) -> Result<(), ApiError> {
    let serialized_len = serde_json::to_vec(response)
        .map_err(ApiError::internal)?
        .len();
    if serialized_len > MAX_SYNC_PAGE_RESPONSE_BYTES {
        return Err(ApiError::internal(
            "sync page exceeded its reserved serialized response budget",
        ));
    }
    Ok(())
}

pub(crate) fn sync_page_item_too_large() -> ApiError {
    ApiError::too_large("one sync event exceeds the maximum serialized page size").with_details(
        json!({
            "max_response_bytes": MAX_SYNC_PAGE_RESPONSE_BYTES,
            "recovery": "contact_server_operator",
        }),
    )
}
