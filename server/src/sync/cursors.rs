use super::MAX_SYNC_CURSOR_BYTES;
use crate::{ApiError, jcs};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use hmac::{Hmac, Mac};
use serde_json::{Value, json};
use sha2::Sha256;

pub(super) type HmacSha256 = Hmac<Sha256>;
const MAX_SYNC_SNAPSHOT_PAGE_CURSOR_BYTES: usize = 2048;

pub(crate) fn encode_cursor_with_key(
    cursor_key: &[u8; 32],
    generation: &str,
    vault: &str,
    seq: i64,
) -> Result<String, ApiError> {
    let data = jcs(&json!({"v":1,"vault_id":vault,"seq":seq,"generation":generation}))?;
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(&data);
    let tag = mac.finalize().into_bytes();
    Ok(URL_SAFE_NO_PAD.encode([data, tag.to_vec()].concat()))
}

pub(crate) fn cursor_is_expired(after: i64, minimum_available: i64) -> bool {
    after < minimum_available.saturating_sub(1)
}

/// A physical restore can roll `instance-ed25519.key` and SQLite back
/// together. A client may then present a cursor issued after that backup,
/// signed under the newer key that the restored server no longer has. Its
/// MAC cannot be authenticated, so the generation claim is used only to ask
/// the client for a snapshot; it never authorizes a page, cursor position, or
/// write. Keep this fallback strict and bounded: only canonical cursors for
/// this Vault with a different canonical generation receive recovery status.
fn foreign_generation_cursor_claim(data: &[u8], vault: &str, generation: &str) -> bool {
    let Ok(value) = serde_json::from_slice::<Value>(data) else {
        return false;
    };
    let Ok(canonical) = jcs(&value) else {
        return false;
    };
    if canonical != data {
        return false;
    }
    let Some(fields) = value.as_object() else {
        return false;
    };
    if fields.len() != 4
        || value.get("v").and_then(Value::as_u64) != Some(1)
        || value.get("vault_id").and_then(Value::as_str) != Some(vault)
        || !crate::is_canonical_uuid(vault)
    {
        return false;
    }
    let Some(cursor_generation) = value.get("generation").and_then(Value::as_str) else {
        return false;
    };
    if !crate::is_canonical_uuid(cursor_generation) || cursor_generation == generation {
        return false;
    }
    value
        .get("seq")
        .and_then(Value::as_i64)
        .is_some_and(|seq| seq >= 0)
}

pub(crate) fn parse_cursor_with_key(
    cursor_key: &[u8; 32],
    generation: &str,
    vault: &str,
    value: &str,
) -> Result<i64, ApiError> {
    if value.len() > MAX_SYNC_CURSOR_BYTES {
        return Err(ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"));
    }
    let all = URL_SAFE_NO_PAD
        .decode(value)
        .map_err(|_| ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"))?;
    if all.len() < 32 {
        return Err(ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"));
    }
    let split = all.len() - 32;
    let (data, tag) = all.split_at(split);
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(data);
    if mac.verify_slice(tag).is_err() {
        if foreign_generation_cursor_claim(data, vault, generation) {
            return Err(ApiError::gone(
                "CURSOR_EXPIRED",
                "cursor cannot be verified for the current server generation; create a fresh snapshot",
            )
            .with_details(json!({
                "recovery":"create_snapshot",
                "preserve_local_outbox":true
            })));
        }
        return Err(ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"));
    }
    let value: Value = serde_json::from_slice(data).map_err(ApiError::internal)?;
    if value.get("v").and_then(Value::as_u64) != Some(1)
        || value.get("vault_id").and_then(Value::as_str) != Some(vault)
    {
        return Err(ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"));
    }
    if value.get("generation").and_then(Value::as_str) != Some(generation) {
        return Err(ApiError::gone(
            "CURSOR_EXPIRED",
            "cursor belongs to an earlier server generation",
        )
        .with_details(json!({"recovery":"create_snapshot","preserve_local_outbox":true})));
    }
    value
        .get("seq")
        .and_then(Value::as_i64)
        .ok_or_else(|| ApiError::bad_request("INVALID_CURSOR", "cursor is invalid"))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum HistoryKind {
    Revisions,
    Conflicts,
}

impl HistoryKind {
    fn wire_name(self) -> &'static str {
        match self {
            Self::Revisions => "revisions",
            Self::Conflicts => "conflicts",
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct HistoryBounds {
    pub(crate) revisions: i64,
    pub(crate) conflicts: i64,
}

pub(crate) fn history_cursor(
    generation: &str,
    cursor_key: &[u8; 32],
    kind: HistoryKind,
    vault: &str,
    snapshot: &str,
    bounds: HistoryBounds,
    after: i64,
) -> Result<String, ApiError> {
    let data = jcs(&json!({
        "v": 1,
        "kind": kind.wire_name(),
        "vault_id": vault,
        "snapshot_id": snapshot,
        "generation": generation,
        "high_watermark": bounds.revisions.to_string(),
        "conflict_high_watermark": bounds.conflicts.to_string(),
        "after": after.to_string(),
    }))?;
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(b"atermius/history-cursor/v1\0");
    mac.update(&data);
    let tag = mac.finalize().into_bytes();
    Ok(URL_SAFE_NO_PAD.encode([data, tag.to_vec()].concat()))
}

/// A physical restore can remove a snapshot row together with the newer key
/// that signed its history cursor. After Vault access is checked, a strictly
/// typed foreign-generation claim may tell the client to create a new
/// snapshot. The claim is only a recovery hint: none of its watermarks or
/// position are used to read history.
pub(crate) fn foreign_generation_history_cursor_claim(
    encoded: &str,
    kind: HistoryKind,
    vault: &str,
    snapshot: &str,
    generation: &str,
) -> bool {
    if encoded.len() > MAX_SYNC_CURSOR_BYTES {
        return false;
    }
    let Ok(all) = URL_SAFE_NO_PAD.decode(encoded) else {
        return false;
    };
    if all.len() < 33 || URL_SAFE_NO_PAD.encode(&all) != encoded {
        return false;
    }
    let data = &all[..all.len() - 32];
    let Ok(value) = serde_json::from_slice::<Value>(data) else {
        return false;
    };
    let Ok(canonical) = jcs(&value) else {
        return false;
    };
    if canonical != data {
        return false;
    }
    let Some(fields) = value.as_object() else {
        return false;
    };
    let expected_fields = [
        "after",
        "conflict_high_watermark",
        "generation",
        "high_watermark",
        "kind",
        "snapshot_id",
        "v",
        "vault_id",
    ];
    if fields.len() != expected_fields.len()
        || expected_fields
            .iter()
            .any(|field| !fields.contains_key(*field))
        || value.get("v").and_then(Value::as_u64) != Some(1)
        || value.get("kind").and_then(Value::as_str) != Some(kind.wire_name())
        || value.get("vault_id").and_then(Value::as_str) != Some(vault)
        || !crate::is_canonical_uuid(vault)
        || value.get("snapshot_id").and_then(Value::as_str) != Some(snapshot)
        || !crate::is_canonical_uuid(snapshot)
    {
        return false;
    }
    let is_canonical_sequence = |field: &str| {
        value
            .get(field)
            .and_then(Value::as_str)
            .is_some_and(|sequence| {
                !sequence.is_empty()
                    && sequence.bytes().all(|byte| byte.is_ascii_digit())
                    && !(sequence.len() > 1 && sequence.starts_with('0'))
                    && sequence.parse::<i64>().is_ok()
            })
    };
    if !is_canonical_sequence("after")
        || !is_canonical_sequence("high_watermark")
        || !is_canonical_sequence("conflict_high_watermark")
    {
        return false;
    }
    let Some(cursor_generation) = value.get("generation").and_then(Value::as_str) else {
        return false;
    };
    crate::is_canonical_uuid(cursor_generation) && cursor_generation != generation
}

pub(crate) fn parse_history_cursor(
    cursor_key: &[u8; 32],
    generation: &str,
    kind: HistoryKind,
    vault: &str,
    snapshot: &str,
    bounds: HistoryBounds,
    value: &str,
) -> Result<i64, ApiError> {
    let invalid = || ApiError::bad_request("INVALID_CURSOR", "history cursor is invalid");
    let all = URL_SAFE_NO_PAD.decode(value).map_err(|_| invalid())?;
    if all.len() < 33 {
        return Err(invalid());
    }
    let split = all.len() - 32;
    let (data, tag) = all.split_at(split);
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(b"atermius/history-cursor/v1\0");
    mac.update(data);
    mac.verify_slice(tag).map_err(|_| invalid())?;
    let value: Value = serde_json::from_slice(data).map_err(|_| invalid())?;
    let revision_watermark = bounds.revisions.to_string();
    let conflict_watermark = bounds.conflicts.to_string();
    if value.get("v").and_then(Value::as_u64) != Some(1)
        || value.get("kind").and_then(Value::as_str) != Some(kind.wire_name())
        || value.get("vault_id").and_then(Value::as_str) != Some(vault)
        || value.get("snapshot_id").and_then(Value::as_str) != Some(snapshot)
        || value.get("high_watermark").and_then(Value::as_str) != Some(revision_watermark.as_str())
        || value.get("conflict_high_watermark").and_then(Value::as_str)
            != Some(conflict_watermark.as_str())
    {
        return Err(invalid());
    }
    if value.get("generation").and_then(Value::as_str) != Some(generation) {
        return Err(ApiError::gone(
            "HISTORY_CURSOR_EXPIRED",
            "history cursor belongs to a previous server generation",
        )
        .with_details(json!({"recovery":"create_new_snapshot"})));
    }
    let after = value
        .get("after")
        .and_then(Value::as_str)
        .and_then(|s| s.parse::<i64>().ok())
        .ok_or_else(invalid)?;
    let high = match kind {
        HistoryKind::Revisions => bounds.revisions,
        HistoryKind::Conflicts => bounds.conflicts,
    };
    if after < 0 || after > high {
        return Err(invalid());
    }
    Ok(after)
}

pub(crate) fn snapshot_page_cursor(
    generation: &str,
    cursor_key: &[u8; 32],
    vault: &str,
    snapshot: &str,
    after_record_id: &str,
) -> Result<String, ApiError> {
    let data = jcs(&json!({
        "v": 1,
        "vault_id": vault,
        "snapshot_id": snapshot,
        "generation": generation,
        "after_record_id": after_record_id,
    }))?;
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(b"atermius/snapshot-page-cursor/v1\0");
    mac.update(&data);
    let tag = mac.finalize().into_bytes();
    Ok(URL_SAFE_NO_PAD.encode([data, tag.to_vec()].concat()))
}

pub(crate) fn parse_snapshot_page_cursor(
    generation: &str,
    cursor_key: &[u8; 32],
    vault: &str,
    snapshot: &str,
    encoded: &str,
) -> Result<String, ApiError> {
    let invalid = || ApiError::bad_request("INVALID_CURSOR", "snapshot page cursor is invalid");
    if encoded.is_empty() || encoded.len() > MAX_SYNC_SNAPSHOT_PAGE_CURSOR_BYTES {
        return Err(invalid());
    }
    let all = URL_SAFE_NO_PAD.decode(encoded).map_err(|_| invalid())?;
    if all.len() < 33 || URL_SAFE_NO_PAD.encode(&all) != encoded {
        return Err(invalid());
    }
    let split = all.len() - 32;
    let (data, tag) = all.split_at(split);
    let mut mac = HmacSha256::new_from_slice(cursor_key).map_err(ApiError::internal)?;
    mac.update(b"atermius/snapshot-page-cursor/v1\0");
    mac.update(data);
    mac.verify_slice(tag).map_err(|_| invalid())?;
    let value: Value = serde_json::from_slice(data).map_err(|_| invalid())?;
    if jcs(&value).map_err(|_| invalid())? != data {
        return Err(invalid());
    }
    let Some(fields) = value.as_object() else {
        return Err(invalid());
    };
    if fields.len() != 5
        || ![
            "v",
            "vault_id",
            "snapshot_id",
            "generation",
            "after_record_id",
        ]
        .iter()
        .all(|field| fields.contains_key(*field))
        || value.get("v").and_then(Value::as_u64) != Some(1)
        || value.get("vault_id").and_then(Value::as_str) != Some(vault)
        || value.get("snapshot_id").and_then(Value::as_str) != Some(snapshot)
        || value.get("generation").and_then(Value::as_str) != Some(generation)
    {
        return Err(invalid());
    }
    let after = value
        .get("after_record_id")
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty() && value.len() <= 256)
        .ok_or_else(invalid)?;
    Ok(after.to_owned())
}
