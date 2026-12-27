use super::{
    ChangesQuery, ConflictChangesQuery, Envelope, HistoryBounds, HistoryKind, HistoryQuery,
    MAX_OBJECT_REFS, MAX_SYNC_CURSOR_BYTES, MAX_SYNC_PAGE_RESPONSE_BYTES,
    MAX_SYNC_SNAPSHOT_RESPONSE_BYTES, PushRequest, SYNC_SNAPSHOT_METADATA_RESERVE_BYTES,
    SnapshotQuery, SyncPageBudget, VerifiedOperation,
    budget::SYNC_PAGE_METADATA_RESERVE_BYTES,
    changes,
    changes::{changes_for_user, conflict_changes_for_user},
    compact_expired_history, conflict_changes, conflict_history, conflict_idempotency_retry,
    conflict_resolution_retry, create_snapshot, cursor_is_expired,
    cursors::HmacSha256,
    encode_cursor_with_key, ensure_envelope_readable, ensure_sync_page_response_fits,
    envelope::{is_canonical_decimal_counter, parse_object_refs, verify_envelope},
    foreign_generation_history_cursor_claim, get_snapshot, guard_sync_query_length,
    history::{get_revision_for_user, history_page_for_user},
    history_cursor, parse_cursor_with_key, parse_history_cursor, persist_object_references_tx,
    purge_record,
    push::push_inner,
    requests::{
        MAX_SYNC_QUERY_BYTES, parse_conflict_changes_query, parse_history_limit,
        required_history_snapshot_id,
    },
    restore_deadline_elapsed, revision_history,
    snapshots::get_snapshot_for_user,
    sync_page_item_too_large, update_automatic_purge_policy,
};
use crate::{ApiError, AppState, Config, current_user, now_rfc3339, open_state};
use axum::{
    Json, Router,
    body::Body,
    extract::{Path, Query, State},
    http::{
        HeaderMap, Request, StatusCode,
        header::{AUTHORIZATION, CONTENT_TYPE},
    },
    routing::{post, put},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use hmac::Mac;
use serde_json::{Value, json};
use sqlx::Row;
use std::sync::Arc;
use tower::ServiceExt;
use uuid::Uuid;

mod commits;
mod conflicts;
mod envelopes;
mod history;
mod maintenance;
mod objects;
mod pagination;
mod purge;
mod redaction;
mod restore;
mod sessions;
mod snapshots;

fn cursor(state: &AppState, vault: &str, seq: i64) -> Result<String, ApiError> {
    encode_cursor_with_key(
        state.cursor_key.as_ref(),
        &state.instance.generation,
        vault,
        seq,
    )
}

fn parse_cursor(state: &AppState, vault: &str, value: &str) -> Result<i64, ApiError> {
    parse_cursor_with_key(
        state.cursor_key.as_ref(),
        &state.instance.generation,
        vault,
        value,
    )
}

fn test_config(data_dir: std::path::PathBuf) -> Config {
    Config {
        backup_archive_dir: None,
        backup_key_file: None,
        mfa_encryption_key_file: None,
        database_key_file: None,
        backup_retention_count: None,
        backup_replication_env: crate::BackupReplicationEnv::default(),
        data_dir,
        registration_open: false,
        guacd_address: None,
        relay_enabled: false,
        terminal_collaboration_enabled: false,
        relay_max_connections_per_user: 4,
        public_origin: None,
        web_dir: None,
        max_object_bytes: 64 * 1024 * 1024,
        max_request_bytes: 1024 * 1024,
        history_retention_days: 90,
        record_restore_retention_days: 30,
        vault_deletion_grace_seconds: 7 * 24 * 60 * 60,
        account_deletion_grace_seconds: 7 * 24 * 60 * 60,
        audit_retention_days: 365,
        object_gc_grace_seconds: 7 * 24 * 60 * 60,
        record_history_limit: 20,
        admin_usernames: Vec::new(),
        auth_rate_limits: crate::AuthRateLimits::default(),
    }
}

async fn test_state(label: &str) -> (crate::AppState, std::path::PathBuf) {
    let data_dir = std::env::temp_dir().join(format!("atermius-{label}-{}", Uuid::new_v4()));
    let database_url = format!("sqlite://{}/test.db?mode=rwc", data_dir.display());
    let state = open_state(&database_url, test_config(data_dir.clone()))
        .await
        .unwrap();
    (state, data_dir)
}

async fn insert_user_and_vault(state: &crate::AppState, user: &str, vault: &str) {
    let created = now_rfc3339();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(user)
        .bind(format!("{user}@example.test"))
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,created_at) VALUES(?,?,?)")
        .bind(vault)
        .bind(user)
        .bind(created)
        .execute(&state.db)
        .await
        .unwrap();
}

fn signed_create_push(
    state: &crate::AppState,
    vault_id: &str,
    device_id: &str,
    signing_key: &SigningKey,
) -> serde_json::Value {
    signed_create_push_with_seq(state, vault_id, device_id, signing_key, "1")
}

fn signed_create_push_with_seq(
    state: &crate::AppState,
    vault_id: &str,
    device_id: &str,
    signing_key: &SigningKey,
    device_seq: &str,
) -> serde_json::Value {
    let header = json!({
        "wire_version": 1,
        "record_schema": 1,
        "vault_id": vault_id,
        "device_id": device_id,
        "server_space_id": state.instance.server_space_id,
        "crypto_suite": "atermius-vault-v1",
        "record_id": Uuid::new_v4().to_string(),
        "revision_id": Uuid::new_v4().to_string(),
        "op_id": Uuid::new_v4().to_string(),
        "device_seq": device_seq,
        "key_epoch": "1",
        "membership_version": "1",
        "operation": "create",
        "kdf_salt": URL_SAFE_NO_PAD.encode([42_u8; 32]),
    });
    let nonce = URL_SAFE_NO_PAD.encode([43_u8; 24]);
    let ciphertext = URL_SAFE_NO_PAD.encode([44_u8; 32]);
    let unsigned = json!({"header":header,"nonce":nonce,"ciphertext":ciphertext});
    let signature = signing_key.sign(&crate::jcs(&unsigned).unwrap());
    let mut envelope = unsigned;
    envelope["signature"] = json!(URL_SAFE_NO_PAD.encode(signature.to_bytes()));
    json!({
        "protocol_version": 1,
        "server_generation": state.instance.generation,
        "vault_id": vault_id,
        "device_id": device_id,
        "batch_id": Uuid::new_v4().to_string(),
        "operations": [envelope],
    })
}

fn resign_test_envelope(envelope: &mut serde_json::Value, signing_key: &SigningKey) {
    let unsigned = json!({
        "header": envelope["header"].clone(),
        "nonce": envelope["nonce"].clone(),
        "ciphertext": envelope["ciphertext"].clone(),
    });
    let signature = signing_key.sign(&crate::jcs(&unsigned).unwrap());
    envelope["signature"] = json!(URL_SAFE_NO_PAD.encode(signature.to_bytes()));
}

async fn response_json(response: axum::response::Response) -> serde_json::Value {
    let bytes = http_body_util::BodyExt::collect(response.into_body())
        .await
        .unwrap()
        .to_bytes();
    serde_json::from_slice(&bytes).unwrap()
}

async fn sync_write_state(
    state: &crate::AppState,
    vault_id: &str,
) -> (i64, i64, i64, i64, i64, i64, i64) {
    sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM op_receipts WHERE vault_id=?) AS op_receipts, (SELECT COUNT(*) FROM batch_receipts WHERE vault_id=?) AS batch_receipts, (SELECT COUNT(*) FROM record_heads WHERE vault_id=?) AS heads, (SELECT COUNT(*) FROM change_events WHERE vault_id=?) AS events, (SELECT COUNT(*) FROM uploads WHERE vault_id=?) AS uploads, (SELECT last_committed_seq FROM vault_counters WHERE vault_id=?) AS commit_seq, (SELECT membership_version FROM vaults WHERE vault_id=?) AS membership_version",
        )
        .bind(vault_id)
        .bind(vault_id)
        .bind(vault_id)
        .bind(vault_id)
        .bind(vault_id)
        .bind(vault_id)
        .bind(vault_id)
        .fetch_one(&state.db)
        .await
        .unwrap()
}

fn next_test_value(state: &mut u64) -> u64 {
    // Fixed-seed xorshift keeps this property-style test reproducible and
    // avoids adding a test-only random generator dependency.
    *state ^= *state << 13;
    *state ^= *state >> 7;
    *state ^= *state << 17;
    *state
}

fn assert_redaction_proof_signature(proof: &Value) {
    let public_key: [u8; 32] = URL_SAFE_NO_PAD
        .decode(proof["signing_public_key"].as_str().unwrap())
        .unwrap()
        .try_into()
        .unwrap();
    let key = VerifyingKey::from_bytes(&public_key).unwrap();
    let signature = Signature::from_slice(
        &URL_SAFE_NO_PAD
            .decode(proof["signature"].as_str().unwrap())
            .unwrap(),
    )
    .unwrap();
    let mut unsigned = proof.clone();
    unsigned.as_object_mut().unwrap().remove("signature");
    key.verify(&crate::jcs(&unsigned).unwrap(), &signature)
        .unwrap();
}
