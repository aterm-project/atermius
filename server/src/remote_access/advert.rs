//! Signed adverts (protocol §7): schema, Ed25519 over JCS with a domain
//! prefix, `seq` monotonicity and clock skew, and persistence in
//! `remote_access_devices` together with the `advert_updated` audit event.

use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::{DateTime, Utc};
use ed25519_dalek::{Signature, VerifyingKey};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sqlx::Row;

use crate::{ApiError, AppState};

pub(crate) const ADVERT_FORMAT: &str = "atermius-remote-advert-v1";
/// `"atermius-remote-advert-v1\x00"`, prepended to the JCS bytes before signing.
pub(crate) const ADVERT_SIGNATURE_DOMAIN: &[u8] = b"atermius-remote-advert-v1\x00";
pub(crate) const MAX_ADVERT_JCS_BYTES: usize = 4096;
pub(crate) const MAX_ADVERT_SKEW_SECONDS: i64 = 600;
/// Largest integer every client (including dart2js) represents exactly.
const MAX_ADVERT_SEQ: i64 = 9_007_199_254_740_991;
const MAX_FEATURES: usize = 16;

pub(crate) const PLATFORMS: &[&str] = &[
    "windows", "macos", "linux", "android", "ios", "web", "unknown",
];

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Advert {
    pub format: String,
    pub account_id: String,
    pub device_id: String,
    pub seq: i64,
    pub issued_at: String,
    pub remote_access: bool,
    pub locked: bool,
    pub session_sync: bool,
    pub pin_required: bool,
    pub pin_locked: bool,
    pub features: Vec<String>,
    pub device_name: String,
    pub platform: String,
    pub app_version: String,
}

/// An advert whose schema and signature were checked. `jcs` is the exact
/// byte string that was verified and is what gets stored and served.
#[derive(Debug, Clone)]
pub(crate) struct VerifiedAdvert {
    pub advert: Advert,
    pub jcs: String,
    pub signature: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AdvertError {
    /// `BAD_ADVERT`: schema, size, socket mismatch or signature.
    Bad,
    /// `ADVERT_SKEW`: `issued_at` more than 600 s from server time.
    Skew,
}

impl AdvertError {
    pub(crate) fn code(self) -> &'static str {
        match self {
            Self::Bad => "BAD_ADVERT",
            Self::Skew => "ADVERT_SKEW",
        }
    }
}

pub(crate) fn is_canonical_uuid(value: &str) -> bool {
    crate::is_canonical_uuid(value)
}

/// `ts`: RFC 3339 UTC ending in `Z`. Fractional seconds are tolerated.
pub(crate) fn parse_ts(value: &str) -> Option<DateTime<Utc>> {
    if !value.ends_with('Z') || value.len() > 40 {
        return None;
    }
    DateTime::parse_from_rfc3339(value)
        .ok()
        .map(|time| time.with_timezone(&Utc))
}

pub(crate) fn plain_text(value: &str, max_chars: usize) -> bool {
    let count = value.chars().count();
    (1..=max_chars).contains(&count) && !value.chars().any(char::is_control)
}

fn feature_name(value: &str) -> bool {
    (1..=32).contains(&value.len())
        && value
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}

/// Schema and socket-binding checks plus canonicalization. The signature
/// and skew are checked separately so their error codes stay distinct.
pub(crate) fn parse(
    value: &Value,
    account_id: &str,
    device_id: &str,
) -> Result<(Advert, String), AdvertError> {
    let advert: Advert = serde_json::from_value(value.clone()).map_err(|_| AdvertError::Bad)?;
    let valid = advert.format == ADVERT_FORMAT
        && is_canonical_uuid(&advert.account_id)
        && is_canonical_uuid(&advert.device_id)
        && advert.account_id == account_id
        && advert.device_id == device_id
        && (1..=MAX_ADVERT_SEQ).contains(&advert.seq)
        && parse_ts(&advert.issued_at).is_some()
        && (advert.remote_access || !advert.session_sync)
        && advert.features.len() <= MAX_FEATURES
        && advert.features.iter().all(|feature| feature_name(feature))
        && advert.features.windows(2).all(|pair| pair[0] < pair[1])
        && plain_text(&advert.device_name, 64)
        && PLATFORMS.contains(&advert.platform.as_str())
        && plain_text(&advert.app_version, 64);
    if !valid {
        return Err(AdvertError::Bad);
    }
    let jcs = serde_jcs::to_string(&advert).map_err(|_| AdvertError::Bad)?;
    if jcs.len() > MAX_ADVERT_JCS_BYTES {
        return Err(AdvertError::Bad);
    }
    Ok((advert, jcs))
}

pub(crate) fn check_skew(advert: &Advert, now: DateTime<Utc>) -> Result<(), AdvertError> {
    let issued = parse_ts(&advert.issued_at).ok_or(AdvertError::Bad)?;
    if (issued - now).num_seconds().abs() > MAX_ADVERT_SKEW_SECONDS {
        return Err(AdvertError::Skew);
    }
    Ok(())
}

pub(crate) fn signing_message(jcs: &str) -> Vec<u8> {
    let mut message = Vec::with_capacity(ADVERT_SIGNATURE_DOMAIN.len() + jcs.len());
    message.extend_from_slice(ADVERT_SIGNATURE_DOMAIN);
    message.extend_from_slice(jcs.as_bytes());
    message
}

fn decode_exact(value: &str, expected: usize) -> Option<Vec<u8>> {
    URL_SAFE_NO_PAD
        .decode(value)
        .ok()
        .filter(|bytes| bytes.len() == expected)
}

/// Strict Ed25519 verification against the device's registered key.
pub(crate) fn verify_signature(public_key: &str, signature: &str, jcs: &str) -> bool {
    let Some(key) = decode_exact(public_key, 32)
        .and_then(|bytes| <[u8; 32]>::try_from(bytes).ok())
        .and_then(|bytes| VerifyingKey::from_bytes(&bytes).ok())
    else {
        return false;
    };
    let Some(signature) =
        decode_exact(signature, 64).and_then(|bytes| Signature::from_slice(&bytes).ok())
    else {
        return false;
    };
    key.verify_strict(&signing_message(jcs), &signature).is_ok()
}

/// Full check of one `advertise` frame body.
pub(crate) fn verify(
    value: &Value,
    signature: &str,
    account_id: &str,
    device_id: &str,
    public_key: &str,
    now: DateTime<Utc>,
) -> Result<VerifiedAdvert, AdvertError> {
    let (advert, jcs) = parse(value, account_id, device_id)?;
    check_skew(&advert, now)?;
    if !verify_signature(public_key, signature, &jcs) {
        return Err(AdvertError::Bad);
    }
    Ok(VerifiedAdvert {
        advert,
        jcs,
        signature: signature.to_owned(),
    })
}

/// The device's registered signing key, if the device is still active.
pub(crate) async fn device_signing_key(
    state: &AppState,
    user_id: &str,
    device_id: &str,
) -> Result<Option<String>, ApiError> {
    sqlx::query_scalar(
        "SELECT signing_public_key FROM devices WHERE device_id=? AND user_id=? AND status='active'",
    )
    .bind(device_id)
    .bind(user_id)
    .fetch_optional(&state.db)
    .await
    .map_err(ApiError::internal)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum PersistOutcome {
    Stored,
    Stale {
        current_seq: i64,
    },
    /// The device was revoked meanwhile.
    DeviceInactive,
}

fn audited_flags(advert: &Advert) -> (bool, bool, bool) {
    (
        advert.remote_access,
        advert.session_sync,
        advert.pin_required,
    )
}

/// Stores the advert if its `seq` is greater than the stored one, and
/// records `remote_access.advert_updated` in the same transaction when
/// `remote_access`, `session_sync` or `pin_required` changed (or on the
/// first advert of the device).
pub(crate) async fn persist(
    state: &AppState,
    user_id: &str,
    device_id: &str,
    verified: &VerifiedAdvert,
    now: DateTime<Utc>,
) -> Result<PersistOutcome, ApiError> {
    let now_text = now.to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    // Writer fence: take SQLite's write reservation and require the device
    // to be active before reading the stored seq.
    let active = sqlx::query(
        "UPDATE devices SET status=status WHERE device_id=? AND user_id=? AND status='active'",
    )
    .bind(device_id)
    .bind(user_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .rows_affected();
    if active != 1 {
        return Ok(PersistOutcome::DeviceInactive);
    }
    let previous = sqlx::query(
        "SELECT advert_seq,advert_json FROM remote_access_devices WHERE device_id=? AND user_id=?",
    )
    .bind(device_id)
    .bind(user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let previous = match previous {
        Some(row) => {
            let seq: i64 = row.try_get("advert_seq").map_err(ApiError::internal)?;
            if seq >= verified.advert.seq {
                return Ok(PersistOutcome::Stale { current_seq: seq });
            }
            let json: String = row.try_get("advert_json").map_err(ApiError::internal)?;
            serde_json::from_str::<Advert>(&json).ok()
        }
        None => None,
    };
    if crate::business::access::enabled(state) {
        crate::business::access::advertise(&mut tx,user_id,device_id,verified.advert.remote_access).await?;
    }
    let written = sqlx::query(
        "INSERT INTO remote_access_devices(device_id,user_id,advert_json,advert_signature,advert_seq,remote_access_enabled,last_online_at,updated_at) \
         VALUES(?,?,?,?,?,?,?,?) \
         ON CONFLICT(device_id) DO UPDATE SET advert_json=excluded.advert_json,advert_signature=excluded.advert_signature,\
             advert_seq=excluded.advert_seq,remote_access_enabled=excluded.remote_access_enabled,updated_at=excluded.updated_at \
         WHERE excluded.advert_seq>remote_access_devices.advert_seq AND remote_access_devices.user_id=excluded.user_id",
    )
    .bind(device_id)
    .bind(user_id)
    .bind(&verified.jcs)
    .bind(&verified.signature)
    .bind(verified.advert.seq)
    .bind(i64::from(verified.advert.remote_access))
    .bind(&now_text)
    .bind(&now_text)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .rows_affected();
    if written != 1 {
        let current_seq: i64 =
            sqlx::query_scalar("SELECT advert_seq FROM remote_access_devices WHERE device_id=?")
                .bind(device_id)
                .fetch_one(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
        return Ok(PersistOutcome::Stale { current_seq });
    }
    if previous.as_ref().map(audited_flags) != Some(audited_flags(&verified.advert)) {
        super::audit::record_advert_updated_tx(&mut tx, state, user_id, device_id, now.timestamp())
            .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(PersistOutcome::Stored)
}

#[cfg(test)]
mod tests {
    use ed25519_dalek::{Signer, SigningKey};
    use serde_json::json;

    use super::*;

    const VECTOR_ACCOUNT: &str = "00000000-0000-4000-8000-000000000001";
    const VECTOR_DEVICE: &str = "00000000-0000-4000-8000-000000000002";
    /// Protocol §18 inputs: Ed25519 seed 0x00..0x1f and the §7 example advert.
    /// The expected JCS and signature were computed independently with the
    /// Python `cryptography` package from the same inputs.
    const VECTOR_JCS: &str = r#"{"account_id":"00000000-0000-4000-8000-000000000001","app_version":"1.0.6+7","device_id":"00000000-0000-4000-8000-000000000002","device_name":"Office PC","features":["attach_desktop","attach_terminal","console","egress","serial","server_desktop"],"format":"atermius-remote-advert-v1","issued_at":"2026-12-04T10:00:00Z","locked":false,"pin_locked":false,"pin_required":true,"platform":"windows","remote_access":true,"seq":17,"session_sync":false}"#;
    const VECTOR_PUBLIC_KEY: &str = "A6EHv_POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg";
    const VECTOR_SIGNATURE_HEX: &str = "f7aaba64a82712bf55561eec1af558d7b632a10306aa0d63bedcc348b1b2b0f539d086004f50fa666ff07e76354b4dfdcdfec1bcd44f24692b5ebd19a5df080e";

    fn vector_seed() -> [u8; 32] {
        let mut seed = [0_u8; 32];
        for (index, byte) in seed.iter_mut().enumerate() {
            *byte = index as u8;
        }
        seed
    }

    fn vector_advert() -> Value {
        json!({
            "format": "atermius-remote-advert-v1",
            "account_id": VECTOR_ACCOUNT,
            "device_id": VECTOR_DEVICE,
            "seq": 17,
            "issued_at": "2026-12-04T10:00:00Z",
            "remote_access": true,
            "locked": false,
            "session_sync": false,
            "pin_required": true,
            "pin_locked": false,
            "features": ["attach_desktop", "attach_terminal", "console", "egress", "serial", "server_desktop"],
            "device_name": "Office PC",
            "platform": "windows",
            "app_version": "1.0.6+7"
        })
    }

    fn vector_time() -> DateTime<Utc> {
        parse_ts("2026-12-04T10:00:00Z").unwrap()
    }

    fn sign(key: &SigningKey, jcs: &str) -> String {
        URL_SAFE_NO_PAD.encode(key.sign(&signing_message(jcs)).to_bytes())
    }

    #[test]
    fn remote_access_fixed_advert_vector_verifies() {
        let key = SigningKey::from_bytes(&vector_seed());
        assert_eq!(
            URL_SAFE_NO_PAD.encode(key.verifying_key().to_bytes()),
            VECTOR_PUBLIC_KEY
        );
        let (advert, jcs) = parse(&vector_advert(), VECTOR_ACCOUNT, VECTOR_DEVICE).unwrap();
        assert_eq!(jcs, VECTOR_JCS);
        assert_eq!(advert.seq, 17);
        let signature = key.sign(&signing_message(&jcs)).to_bytes();
        assert_eq!(hex::encode(signature), VECTOR_SIGNATURE_HEX);
        let signature = URL_SAFE_NO_PAD.encode(signature);
        let verified = verify(
            &vector_advert(),
            &signature,
            VECTOR_ACCOUNT,
            VECTOR_DEVICE,
            VECTOR_PUBLIC_KEY,
            vector_time(),
        )
        .unwrap();
        assert_eq!(verified.jcs, VECTOR_JCS);
    }

    /// Cross-checks the Rust vector against the shared JSON vectors
    /// (`protocol/test-vectors/remote-access-v1.json`, the `advert` section
    /// written by the client crypto slice), and runs the shared vector through
    /// the server's own verification.
    #[test]
    fn remote_access_advert_vector_matches_shared_json_vectors() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../protocol/test-vectors/remote-access-v1.json");
        let text = std::fs::read_to_string(&path).expect("shared remote access vectors exist");
        let vectors: Value = serde_json::from_str(&text).expect("shared vectors are JSON");
        let section = &vectors["advert"];
        let field = |name: &str| {
            section[name]
                .as_str()
                .unwrap_or_else(|| panic!("advert vector field {name}"))
                .to_owned()
        };
        assert_eq!(field("seed"), hex::encode(vector_seed()));
        assert_eq!(field("public_key"), VECTOR_PUBLIC_KEY);
        assert_eq!(field("jcs"), VECTOR_JCS);
        assert_eq!(field("jcs_hex"), hex::encode(VECTOR_JCS.as_bytes()));
        assert_eq!(
            field("signing_input_hex"),
            hex::encode(signing_message(VECTOR_JCS))
        );
        assert_eq!(field("signature_hex"), VECTOR_SIGNATURE_HEX);
        assert_eq!(
            field("signature"),
            URL_SAFE_NO_PAD.encode(hex::decode(VECTOR_SIGNATURE_HEX).unwrap())
        );
        assert_eq!(section["advert"], vector_advert());

        let verified = verify(
            &section["advert"],
            &field("signature"),
            VECTOR_ACCOUNT,
            VECTOR_DEVICE,
            &field("public_key"),
            vector_time(),
        )
        .expect("the shared advert vector verifies on the server");
        assert_eq!(verified.jcs, field("jcs"));
    }

    #[test]
    fn remote_access_adverts_with_bad_signature_skew_or_fields_are_rejected() {
        let key = SigningKey::from_bytes(&vector_seed());
        let (_, jcs) = parse(&vector_advert(), VECTOR_ACCOUNT, VECTOR_DEVICE).unwrap();
        let good = sign(&key, &jcs);
        let check = |value: &Value, signature: &str, now: DateTime<Utc>| {
            verify(
                value,
                signature,
                VECTOR_ACCOUNT,
                VECTOR_DEVICE,
                VECTOR_PUBLIC_KEY,
                now,
            )
            .map(|_| ())
        };
        assert_eq!(check(&vector_advert(), &good, vector_time()), Ok(()));

        // Signature by another key, a flipped bit, and a signature over a
        // different body are all BAD_ADVERT.
        let other = SigningKey::from_bytes(&[9; 32]);
        assert_eq!(
            check(&vector_advert(), &sign(&other, &jcs), vector_time()),
            Err(AdvertError::Bad)
        );
        let mut flipped = hex::decode(VECTOR_SIGNATURE_HEX).unwrap();
        flipped[3] ^= 1;
        assert_eq!(
            check(
                &vector_advert(),
                &URL_SAFE_NO_PAD.encode(flipped),
                vector_time()
            ),
            Err(AdvertError::Bad)
        );
        let mut changed = vector_advert();
        changed["pin_required"] = json!(false);
        assert_eq!(check(&changed, &good, vector_time()), Err(AdvertError::Bad));
        assert_eq!(
            check(&vector_advert(), "not-base64!", vector_time()),
            Err(AdvertError::Bad)
        );

        // Skew beyond ±600 s.
        let late = vector_time() + chrono::Duration::seconds(601);
        assert_eq!(check(&vector_advert(), &good, late), Err(AdvertError::Skew));
        let early = vector_time() - chrono::Duration::seconds(601);
        assert_eq!(
            check(&vector_advert(), &good, early),
            Err(AdvertError::Skew)
        );
        let edge = vector_time() + chrono::Duration::seconds(600);
        assert_eq!(check(&vector_advert(), &good, edge), Ok(()));

        // Socket binding and schema.
        assert_eq!(
            parse(
                &vector_advert(),
                "00000000-0000-4000-8000-000000000009",
                VECTOR_DEVICE
            )
            .unwrap_err(),
            AdvertError::Bad
        );
        assert_eq!(
            parse(
                &vector_advert(),
                VECTOR_ACCOUNT,
                "00000000-0000-4000-8000-000000000009"
            )
            .unwrap_err(),
            AdvertError::Bad
        );
        for (field, value) in [
            ("unknown_field", json!(true)),
            ("seq", json!(0)),
            ("seq", json!(17.5)),
            ("seq", json!("17")),
            ("format", json!("atermius-remote-advert-v2")),
            ("issued_at", json!("2026-12-04 10:00:00")),
            ("issued_at", json!("2026-12-04T10:00:00+01:00")),
            ("features", json!(["serial", "egress"])),
            ("features", json!(["egress", "egress"])),
            ("features", json!(["Egress"])),
            ("device_name", json!("")),
            ("device_name", json!("a\u{7}b")),
            ("device_name", json!("x".repeat(65))),
            ("platform", json!("beos")),
            ("app_version", json!("")),
            ("locked", json!("false")),
        ] {
            let mut value_with_change = vector_advert();
            value_with_change[field] = value.clone();
            assert_eq!(
                parse(&value_with_change, VECTOR_ACCOUNT, VECTOR_DEVICE).unwrap_err(),
                AdvertError::Bad,
                "{field} = {value} must be rejected"
            );
        }
        let mut missing = vector_advert();
        missing.as_object_mut().unwrap().remove("locked");
        assert_eq!(
            parse(&missing, VECTOR_ACCOUNT, VECTOR_DEVICE).unwrap_err(),
            AdvertError::Bad
        );
        let mut sync_without_access = vector_advert();
        sync_without_access["remote_access"] = json!(false);
        sync_without_access["session_sync"] = json!(true);
        assert_eq!(
            parse(&sync_without_access, VECTOR_ACCOUNT, VECTOR_DEVICE).unwrap_err(),
            AdvertError::Bad
        );
        // Unknown feature names are tolerated (readers ignore them).
        let mut future = vector_advert();
        future["features"] = json!(["egress", "zz_future"]);
        assert!(parse(&future, VECTOR_ACCOUNT, VECTOR_DEVICE).is_ok());
        // The field limits keep every valid advert under the 4 KiB JCS cap.
        let mut large = vector_advert();
        large["features"] = json!(
            (0..16)
                .map(|index| format!("f{index:02}_{}", "x".repeat(28)))
                .collect::<Vec<_>>()
        );
        large["app_version"] = json!("v".repeat(64));
        assert!(serde_jcs::to_string(&large).unwrap().len() < MAX_ADVERT_JCS_BYTES);
        assert!(parse(&large, VECTOR_ACCOUNT, VECTOR_DEVICE).is_ok());
    }
}
