//! Sync HTTP routes and the shared interface used by the SQLite and PostgreSQL repositories.

mod budget;
mod changes;
mod conflicts;
mod cursors;
mod envelope;
mod history;
mod push;
mod requests;
mod retention;
mod snapshots;

#[cfg(test)]
mod tests;

pub use changes::{changes, conflict_changes};
pub use conflicts::{create_conflict, resolve_conflict};
pub use envelope::Envelope;
pub use history::{conflict_history, get_revision, record_revisions, revision_history};
pub use push::{CommitResult, push};
pub use requests::{
    ChangesQuery, ConflictChangesQuery, ConflictRequest, HistoryQuery, PushRequest,
    ResolveConflict, SnapshotQuery, guard_sync_query_length,
};
pub use retention::{compact_expired_history, purge_record, update_automatic_purge_policy};
pub use snapshots::{create_snapshot, get_snapshot};

pub(crate) use budget::{
    SyncPageBudget, ensure_sync_page_response_fits, ensure_sync_snapshot_response_fits,
    sync_page_item_too_large, sync_snapshot_payload_too_large,
};
pub(crate) use conflicts::{conflict_idempotency_retry, conflict_resolution_retry};
pub(crate) use cursors::{
    HistoryBounds, HistoryKind, cursor_is_expired, encode_cursor_with_key,
    foreign_generation_history_cursor_claim, history_cursor, parse_cursor_with_key,
    parse_history_cursor, parse_snapshot_page_cursor, snapshot_page_cursor,
};
pub(crate) use envelope::{MAX_OBJECT_REFS, VerifiedOperation, ensure_envelope_readable};
pub(crate) use requests::{PurgeRecordRequest, UpdateAutomaticPurgeRequest};
pub(crate) use retention::{record_restore_expired, restore_deadline_elapsed};

#[cfg(test)]
pub(crate) use crate::sync_repository::persist_object_references_tx;

const MAX_BATCH_BYTES: usize = 1024 * 1024;
const MAX_SYNC_CURSOR_BYTES: usize = 2048;

/// Maximum serialized response size for sync/event pages (including the JSON
/// wrapper). A small fixed reserve is left for cursors, IDs and page metadata.
pub(crate) const MAX_SYNC_PAGE_RESPONSE_BYTES: usize = 4 * 1024 * 1024;
/// Maximum serialized full snapshot response. The current API returns one
/// complete manifest, so it fails closed above the bounded response size.
pub(crate) const MAX_SYNC_SNAPSHOT_RESPONSE_BYTES: usize = MAX_SYNC_PAGE_RESPONSE_BYTES;
/// Space reserved for snapshot identifiers, watermarks, cursor and wrapper.
pub(crate) const SYNC_SNAPSHOT_METADATA_RESERVE_BYTES: usize = 4096;
