//! Session state entries (protocol §8). The server keeps them in memory per
//! instance, never persists them, and passes `label_ct` through unopened.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::advert::{is_canonical_uuid, parse_ts};

pub(crate) const MAX_SESSIONS_PER_INSTANCE: usize = 64;
pub(crate) const MAX_SESSIONS_PER_DEVICE: usize = 128;
pub(crate) const MAX_STATE_FRAME_BYTES: usize = 32 * 1024;
pub(crate) const MAX_VIEWERS: u8 = 4;
const MAX_LABEL_CT_CHARS: usize = 400;
/// nonce (24) + tag (16): anything shorter cannot be a sealed label.
const MIN_LABEL_CT_BYTES: usize = 40;

const PROTOCOLS: &[&str] = &["ssh", "telnet", "rdp", "vnc", "console", "serial", "adb"];
const KINDS: &[&str] = &["host", "quick", "console"];
const STATES: &[&str] = &["connecting", "connected", "reconnecting", "disconnected"];
const VIAS: &[&str] = &["local", "server", "device"];

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct SessionEntry {
    pub session_id: String,
    pub protocol: String,
    pub kind: String,
    pub state: String,
    pub attachable: bool,
    pub via: String,
    pub started_at: String,
    #[serde(default)]
    pub vault_id: Option<String>,
    #[serde(default)]
    pub host_id: Option<String>,
    pub viewers: u8,
    pub remote_controller: bool,
    #[serde(default)]
    pub spawned_by: Option<String>,
    #[serde(default)]
    pub label_ct: Option<String>,
}

fn optional_uuid(value: &Option<String>) -> bool {
    value.as_deref().is_none_or(is_canonical_uuid)
}

fn label_ct(value: &Option<String>) -> bool {
    let Some(value) = value.as_deref() else {
        return true;
    };
    use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
    value.len() <= MAX_LABEL_CT_CHARS
        && URL_SAFE_NO_PAD
            .decode(value)
            .is_ok_and(|bytes| bytes.len() >= MIN_LABEL_CT_BYTES)
}

impl SessionEntry {
    pub(crate) fn is_valid(&self) -> bool {
        is_canonical_uuid(&self.session_id)
            && PROTOCOLS.contains(&self.protocol.as_str())
            && KINDS.contains(&self.kind.as_str())
            && STATES.contains(&self.state.as_str())
            && VIAS.contains(&self.via.as_str())
            && parse_ts(&self.started_at).is_some()
            && optional_uuid(&self.vault_id)
            && optional_uuid(&self.host_id)
            && optional_uuid(&self.spawned_by)
            && self.viewers <= MAX_VIEWERS
            && label_ct(&self.label_ct)
    }

    /// The served form (§4.1, §6.4): every field plus the reporting instance.
    pub(crate) fn served(&self, instance_id: &str) -> Value {
        let mut value = serde_json::to_value(self).unwrap_or(Value::Null);
        if let Some(object) = value.as_object_mut() {
            object.insert("instance_id".into(), Value::String(instance_id.to_owned()));
        }
        value
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum StateError {
    /// `PROTOCOL_ERROR`: an invalid entry, or a duplicate id in one frame.
    Invalid,
    /// `STATE_TOO_LARGE`: frame, instance or device limits.
    TooLarge,
}

impl StateError {
    pub(crate) fn code(self) -> &'static str {
        match self {
            Self::Invalid => "PROTOCOL_ERROR",
            Self::TooLarge => "STATE_TOO_LARGE",
        }
    }
}

pub(crate) enum StateOp {
    Snapshot(Vec<SessionEntry>),
    Update {
        upsert: Vec<SessionEntry>,
        remove: Vec<String>,
    },
    Clear,
}

impl StateOp {
    pub(crate) fn validate(&self) -> Result<(), StateError> {
        let entries = match self {
            Self::Snapshot(entries) => entries,
            Self::Update { upsert, remove } => {
                if !remove.iter().all(|id| is_canonical_uuid(id))
                    || remove.len() > MAX_SESSIONS_PER_DEVICE
                {
                    return Err(StateError::Invalid);
                }
                upsert
            }
            Self::Clear => return Ok(()),
        };
        if entries.len() > MAX_SESSIONS_PER_INSTANCE {
            return Err(StateError::TooLarge);
        }
        let mut seen = HashSet::new();
        for entry in entries {
            if !entry.is_valid() || !seen.insert(entry.session_id.as_str()) {
                return Err(StateError::Invalid);
            }
        }
        Ok(())
    }

    /// Applies the op to one instance's list. `others` is the number of
    /// sessions the device's other instances hold.
    pub(crate) fn apply(
        self,
        current: &[SessionEntry],
        others: usize,
    ) -> Result<Vec<SessionEntry>, StateError> {
        let next = match self {
            Self::Snapshot(entries) => entries,
            Self::Clear => Vec::new(),
            Self::Update { upsert, remove } => {
                let removed: HashSet<&str> = remove.iter().map(String::as_str).collect();
                let mut next: Vec<SessionEntry> = current
                    .iter()
                    .filter(|entry| !removed.contains(entry.session_id.as_str()))
                    .cloned()
                    .collect();
                for entry in upsert {
                    match next
                        .iter_mut()
                        .find(|existing| existing.session_id == entry.session_id)
                    {
                        Some(existing) => *existing = entry,
                        None => next.push(entry),
                    }
                }
                next
            }
        };
        if next.len() > MAX_SESSIONS_PER_INSTANCE || next.len() + others > MAX_SESSIONS_PER_DEVICE {
            return Err(StateError::TooLarge);
        }
        Ok(next)
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use serde_json::json;

    use super::*;

    pub(crate) fn entry(index: usize) -> SessionEntry {
        serde_json::from_value(json!({
            "session_id": format!("00000000-0000-4000-8000-{index:012}"),
            "protocol": "ssh",
            "kind": "host",
            "state": "connected",
            "attachable": true,
            "via": "local",
            "started_at": "2026-12-04T10:00:00Z",
            "vault_id": null,
            "host_id": "00000000-0000-4000-9000-000000000001",
            "viewers": 0,
            "remote_controller": false,
            "spawned_by": null,
            "label_ct": "A".repeat(64)
        }))
        .unwrap()
    }

    #[test]
    fn adb_session_reports_keep_the_protocol_and_route() {
        let mut android = entry(2);
        android.protocol = "adb".into();
        android.via = "device".into();
        assert!(android.is_valid());
        let served = android.served("AAAAAAAAAAAAAAAAAAAAAA");
        assert_eq!(served["protocol"], "adb");
        assert_eq!(served["via"], "device");
        assert!(served.get("address").is_none());
    }

    #[test]
    fn remote_access_state_entries_are_validated_and_label_ct_passes_through() {
        let valid = entry(1);
        assert!(valid.is_valid());
        let served = valid.served("AAAAAAAAAAAAAAAAAAAAAA");
        assert_eq!(served["label_ct"], json!("A".repeat(64)));
        assert_eq!(served["instance_id"], json!("AAAAAAAAAAAAAAAAAAAAAA"));
        assert_eq!(served["vault_id"], Value::Null);

        let mut value = serde_json::to_value(entry(1)).unwrap();
        value["address"] = json!("10.0.0.1");
        assert!(
            serde_json::from_value::<SessionEntry>(value).is_err(),
            "unknown fields are refused"
        );
        let mut value = serde_json::to_value(entry(1)).unwrap();
        value["instance_id"] = json!("AAAAAAAAAAAAAAAAAAAAAA");
        assert!(
            serde_json::from_value::<SessionEntry>(value).is_err(),
            "the server adds instance_id; clients never send it"
        );
        for change in [
            ("protocol", json!("ftp")),
            ("kind", json!("guest")),
            ("state", json!("open")),
            ("via", json!("relay")),
            ("started_at", json!("yesterday")),
            ("host_id", json!("not-a-uuid")),
            ("label_ct", json!("short")),
            ("label_ct", json!("A".repeat(401))),
            ("label_ct", json!("plain label with spaces")),
        ] {
            let mut value = serde_json::to_value(entry(1)).unwrap();
            value[change.0] = change.1.clone();
            let parsed = serde_json::from_value::<SessionEntry>(value);
            assert!(
                parsed.map(|entry| !entry.is_valid()).unwrap_or(true),
                "{change:?}"
            );
        }
        let mut value = serde_json::to_value(entry(1)).unwrap();
        value["viewers"] = json!(5);
        assert!(
            !serde_json::from_value::<SessionEntry>(value)
                .unwrap()
                .is_valid()
        );
    }

    #[test]
    fn remote_access_state_limits_hold_per_instance_and_per_device() {
        let full: Vec<_> = (0..MAX_SESSIONS_PER_INSTANCE).map(entry).collect();
        let op = StateOp::Snapshot(full.clone());
        assert_eq!(op.validate(), Ok(()));
        assert_eq!(op.apply(&[], 0).unwrap().len(), MAX_SESSIONS_PER_INSTANCE);
        let too_many: Vec<_> = (0..=MAX_SESSIONS_PER_INSTANCE).map(entry).collect();
        assert_eq!(
            StateOp::Snapshot(too_many).validate(),
            Err(StateError::TooLarge)
        );
        assert_eq!(
            StateOp::Snapshot(full.clone()).apply(&[], MAX_SESSIONS_PER_DEVICE - 63),
            Err(StateError::TooLarge),
            "the device-wide cap counts other instances"
        );
        let grow = StateOp::Update {
            upsert: vec![entry(1000)],
            remove: vec![],
        };
        assert_eq!(grow.apply(&full, 0), Err(StateError::TooLarge));
        let swap = StateOp::Update {
            upsert: vec![entry(1000)],
            remove: vec![entry(0).session_id],
        };
        assert_eq!(
            swap.apply(&full, 0).unwrap().len(),
            MAX_SESSIONS_PER_INSTANCE
        );
        let duplicate = StateOp::Snapshot(vec![entry(1), entry(1)]);
        assert_eq!(duplicate.validate(), Err(StateError::Invalid));
        assert!(StateOp::Clear.apply(&full, 0).unwrap().is_empty());
    }
}
