use super::MAX_BATCH_BYTES;
use crate::{ApiError, AppState, jcs};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub(crate) const MAX_OBJECT_REFS: usize = 1024;

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Envelope {
    pub header: Value,
    pub nonce: String,
    pub ciphertext: String,
    pub signature: String,
}

#[derive(Clone)]
pub(crate) struct VerifiedOperation {
    pub(crate) record_id: String,
    pub(crate) revision_id: String,
    pub(crate) op_id: String,
    pub(crate) record_schema: i64,
    pub(crate) device_seq: String,
    pub(crate) key_epoch: i64,
    pub(crate) membership_version: i64,
    pub(crate) operation: String,
    pub(crate) base: Option<String>,
    pub(crate) object_refs: Vec<String>,
    pub(crate) env: Envelope,
}

pub(super) fn id_field(header: &Value, name: &str) -> Result<String, ApiError> {
    let s = header
        .get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| ApiError::invalid_envelope("record envelope header is incomplete"))?;
    if s.len() > 128 || s.is_empty() {
        return Err(ApiError::invalid_envelope(
            "record envelope header is invalid",
        ));
    }
    Ok(s.to_owned())
}

/// Returns whether `value` is in the same canonical decimal form required by
/// the clients. Keeping the textual form canonical matters for device_seq:
/// its uniqueness receipt is stored as text, so accepting aliases such as
/// `"01"` would let one device reuse the logical sequence `1`.
pub(super) fn is_canonical_decimal_counter(value: &str, allow_zero: bool) -> bool {
    !value.is_empty()
        && value.bytes().all(|byte| byte.is_ascii_digit())
        && (value == "0" || !value.starts_with('0'))
        && (allow_zero || value != "0")
}

pub(super) fn parse_object_refs(header: &Value) -> Result<Vec<String>, ApiError> {
    let Some(value) = header.get("object_refs") else {
        return Ok(Vec::new());
    };
    let refs = value
        .as_array()
        .ok_or_else(|| ApiError::invalid_envelope("object_refs must be an array"))?;
    if refs.len() > MAX_OBJECT_REFS {
        return Err(ApiError::invalid_envelope(
            "object_refs exceeds the per-revision limit",
        ));
    }
    let mut result = Vec::with_capacity(refs.len());
    let mut previous: Option<&str> = None;
    for item in refs {
        let object_id = item.as_str().ok_or_else(|| {
            ApiError::invalid_envelope("object_refs entries must be UUID strings")
        })?;
        if !crate::is_canonical_uuid(object_id) || previous.is_some_and(|prior| prior >= object_id)
        {
            return Err(ApiError::invalid_envelope(
                "object_refs must be unique, strictly sorted canonical lowercase UUIDs",
            ));
        }
        result.push(object_id.to_owned());
        previous = Some(object_id);
    }
    Ok(result)
}

pub(super) fn verify_envelope(
    state: &AppState,
    public: &str,
    vault_id: &str,
    device_id: &str,
    env: &Envelope,
) -> Result<VerifiedOperation, ApiError> {
    if !env.header.is_object() || env.header.to_string().len() > 64 * 1024 {
        return Err(ApiError::invalid_envelope("record header is invalid"));
    }
    let object_refs = parse_object_refs(&env.header)?;
    let getnum = |name: &str| env.header.get(name).and_then(Value::as_u64);
    let Some(record_schema @ 1..=2) = getnum("record_schema") else {
        return Err(ApiError::invalid_envelope(
            "record wire version or schema is unsupported",
        ));
    };
    if getnum("wire_version") != Some(1) {
        return Err(ApiError::invalid_envelope(
            "record wire version is unsupported",
        ));
    }
    let header_vault = id_field(&env.header, "vault_id")?;
    let header_device = id_field(&env.header, "device_id")?;
    if header_vault != vault_id
        || header_device != device_id
        || id_field(&env.header, "server_space_id")? != state.instance.server_space_id
        || id_field(&env.header, "crypto_suite")? != "atermius-vault-v1"
    {
        return Err(ApiError::invalid_envelope(
            "record context does not match this request",
        ));
    }
    let record_id = id_field(&env.header, "record_id")?;
    let revision_id = id_field(&env.header, "revision_id")?;
    let op_id = id_field(&env.header, "op_id")?;
    for id in [&record_id, &revision_id, &op_id] {
        if !crate::is_canonical_uuid(id) {
            return Err(ApiError::invalid_envelope(
                "record identifiers must be lowercase canonical UUIDs",
            ));
        }
    }
    let device_seq = id_field(&env.header, "device_seq")?;
    if !is_canonical_decimal_counter(&device_seq, true) {
        return Err(ApiError::invalid_envelope(
            "device sequence must be a canonical decimal counter",
        ));
    }
    let _: u64 = device_seq
        .parse()
        .map_err(|_| ApiError::invalid_envelope("device sequence is out of range"))?;
    let key_epoch_text = id_field(&env.header, "key_epoch")?;
    if !is_canonical_decimal_counter(&key_epoch_text, false) {
        return Err(ApiError::invalid_envelope("key epoch is invalid"));
    }
    let key_epoch = key_epoch_text
        .parse::<i64>()
        .map_err(|_| ApiError::invalid_envelope("key epoch is invalid"))?;
    let membership_version_text = id_field(&env.header, "membership_version")?;
    if !is_canonical_decimal_counter(&membership_version_text, false) {
        return Err(ApiError::invalid_envelope("membership version is invalid"));
    }
    let membership_version = membership_version_text
        .parse::<i64>()
        .map_err(|_| ApiError::invalid_envelope("membership version is invalid"))?;
    let operation = id_field(&env.header, "operation")?;
    if !["create", "update", "delete", "restore"].contains(&operation.as_str()) {
        return Err(ApiError::invalid_envelope(
            "record operation is unsupported",
        ));
    }
    let base = env
        .header
        .get("base_revision_id")
        .and_then(Value::as_str)
        .map(str::to_owned);
    if env
        .header
        .get("base_revision_id")
        .is_some_and(|v| !v.is_null() && !v.is_string())
    {
        return Err(ApiError::invalid_envelope(
            "base revision identifier is invalid",
        ));
    }
    let nonce = URL_SAFE_NO_PAD
        .decode(&env.nonce)
        .map_err(|_| ApiError::invalid_envelope("record nonce is invalid"))?;
    let ciphertext = URL_SAFE_NO_PAD
        .decode(&env.ciphertext)
        .map_err(|_| ApiError::invalid_envelope("record ciphertext is invalid"))?;
    if nonce.len() != 24 || ciphertext.len() < 16 || ciphertext.len() > MAX_BATCH_BYTES {
        return Err(ApiError::invalid_envelope(
            "record nonce or ciphertext length is invalid",
        ));
    }
    let salt = id_field(&env.header, "kdf_salt")?;
    if URL_SAFE_NO_PAD.decode(salt).map_or(true, |b| b.len() != 32) {
        return Err(ApiError::invalid_envelope("record KDF salt is invalid"));
    }
    let signed = jcs(&json!({"header":env.header,"nonce":env.nonce,"ciphertext":env.ciphertext}))?;
    let pub_bytes = URL_SAFE_NO_PAD
        .decode(public)
        .map_err(|_| ApiError::invalid_envelope("device signing key is invalid"))?;
    let vk = VerifyingKey::from_bytes(
        pub_bytes
            .as_slice()
            .try_into()
            .map_err(|_| ApiError::invalid_envelope("device signing key is invalid"))?,
    )
    .map_err(|_| ApiError::invalid_envelope("device signing key is invalid"))?;
    let sig = URL_SAFE_NO_PAD
        .decode(&env.signature)
        .map_err(|_| ApiError::invalid_envelope("record signature is invalid"))?;
    let sig = Signature::from_slice(&sig)
        .map_err(|_| ApiError::invalid_envelope("record signature is invalid"))?;
    vk.verify(&signed, &sig)
        .map_err(|_| ApiError::invalid_envelope("record signature is invalid"))?;
    Ok(VerifiedOperation {
        record_id,
        revision_id,
        op_id,
        record_schema: record_schema as i64,
        device_seq,
        key_epoch,
        membership_version,
        operation,
        base,
        object_refs,
        env: env.clone(),
    })
}

pub(crate) fn ensure_envelope_readable(
    declares_record_schema2: bool,
    envelope: &Value,
) -> Result<(), ApiError> {
    let schema = envelope
        .get("header")
        .and_then(|header| header.get("record_schema"))
        .and_then(Value::as_i64);
    if !declares_record_schema2 && schema.is_some_and(|schema| schema >= 2) {
        return Err(ApiError::conflict(
            "VAULT_CLIENT_CAPABILITY_REQUIRED",
            "this client has not declared support for the stored record schema",
        ));
    }
    Ok(())
}
