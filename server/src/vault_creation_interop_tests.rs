//! The Linux MCP test regenerates the request with newVaultPayload. Check the
//! same bytes with the server's request decoder and both production validators.
use crate::{
    auth::{self, DeviceInput, InitialVault},
    control::CreateVaultRequest,
};
use axum::http::StatusCode;
use serde_json::{Value, json};
use std::collections::BTreeSet;

fn vector() -> Value {
    serde_json::from_str(include_str!(
        "../../protocol/test-vectors/vault-creation-v1.json"
    ))
    .unwrap()
}

fn creator(vector: &Value) -> DeviceInput {
    let mut device = vector["creator"].clone();
    // The authenticated device row has no registration proof.
    device["signature"] = json!("");
    serde_json::from_value(device).unwrap()
}

fn other_devices(vector: &Value) -> BTreeSet<String> {
    BTreeSet::from([vector["second_device"]["device_id"]
        .as_str()
        .unwrap()
        .to_owned()])
}

#[test]
fn linux_mcp_creation_signatures_match_the_server_contract() {
    let vector = vector();
    let device = creator(&vector);
    let request: CreateVaultRequest = serde_json::from_value(vector["request"].clone()).unwrap();
    let initial = InitialVault {
        vault_id: request.vault_id,
        name_envelope: request.name_envelope,
        key_epoch: request.key_epoch.unwrap(),
        membership_version: request.membership_version.unwrap(),
        key_envelope: request.key_envelope,
        membership: request.membership,
    };
    let (name, _, stored) =
        auth::validate_initial_vault(&initial, vector["account_id"].as_str().unwrap(), &device)
            .unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&name).unwrap(),
        initial.name_envelope
    );
    assert_eq!(
        initial.membership.manifest["display_name_envelope"],
        initial.name_envelope
    );
    let mut expected = vector["request"]["membership"].clone();
    expected["vault_id"] = json!(initial.vault_id);
    assert_eq!(serde_json::from_str::<Value>(&stored).unwrap(), expected);
    auth::validate_device_key_envelopes(
        &initial.vault_id,
        &device,
        &other_devices(&vector),
        &request.device_key_envelopes.unwrap(),
    )
    .unwrap();
}

#[test]
fn only_omission_selects_legacy_creation() {
    let vector = vector();
    let mut wire = vector["request"].clone();
    wire.as_object_mut().unwrap().remove("device_key_envelopes");
    let legacy: CreateVaultRequest = serde_json::from_value(wire.clone()).unwrap();
    assert!(legacy.device_key_envelopes.is_none());

    wire["device_key_envelopes"] = Value::Null;
    assert!(serde_json::from_value::<CreateVaultRequest>(wire.clone()).is_err());
    wire["device_key_envelopes"] = json!([]);
    let single: CreateVaultRequest = serde_json::from_value(wire).unwrap();
    let extras = single.device_key_envelopes.unwrap();
    assert!(extras.is_empty());
    let device = creator(&vector);
    auth::validate_device_key_envelopes(&single.vault_id, &device, &BTreeSet::new(), &extras)
        .unwrap();
    // Another device became active between listing the devices and creation.
    let error = auth::validate_device_key_envelopes(
        &single.vault_id,
        &device,
        &other_devices(&vector),
        &extras,
    )
    .unwrap_err();
    assert_eq!(error.status, StatusCode::CONFLICT);
    assert_eq!(error.body.code, "VAULT_DEVICE_SET_CHANGED");
}

#[test]
fn linux_mcp_extra_envelopes_must_be_unique_addressed_and_signed() {
    let vector = vector();
    let device = creator(&vector);
    let others = other_devices(&vector);
    let extra = &vector["request"]["device_key_envelopes"][0];
    let reject = |extras: Value, status: StatusCode, code: &str| {
        let mut wire = vector["request"].clone();
        wire["device_key_envelopes"] = extras;
        let request: CreateVaultRequest = serde_json::from_value(wire).unwrap();
        let error = auth::validate_device_key_envelopes(
            &request.vault_id,
            &device,
            &others,
            &request.device_key_envelopes.unwrap(),
        )
        .unwrap_err();
        assert_eq!(error.status, status);
        assert_eq!(error.body.code, code);
    };
    reject(
        json!([extra, extra]),
        StatusCode::UNPROCESSABLE_ENTITY,
        "INVALID_ENVELOPE",
    );
    reject(
        json!([vector["request"]["key_envelope"]]),
        StatusCode::CONFLICT,
        "VAULT_DEVICE_SET_CHANGED",
    );

    let mut wrong_signature = extra.clone();
    wrong_signature["signature"] = vector["request"]["key_envelope"]["signature"].clone();
    reject(
        json!([wrong_signature]),
        StatusCode::UNPROCESSABLE_ENTITY,
        "INVALID_ENVELOPE",
    );
    let mut wrong_epoch = extra.clone();
    wrong_epoch["key_epoch"] = json!(2);
    reject(
        json!([wrong_epoch]),
        StatusCode::UNPROCESSABLE_ENTITY,
        "INVALID_ENVELOPE",
    );
}
