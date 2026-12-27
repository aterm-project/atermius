use super::*;

#[test]
fn old_reader_is_blocked_from_schema_two_envelopes() {
    let schema_one = json!({"header":{"record_schema":1}});
    let schema_two = json!({"header":{"record_schema":2}});
    assert!(super::ensure_envelope_readable(false, &schema_one).is_ok());
    let error = super::ensure_envelope_readable(false, &schema_two).unwrap_err();
    assert_eq!(error.status, StatusCode::CONFLICT);
    assert_eq!(error.body.code, "VAULT_CLIENT_CAPABILITY_REQUIRED");
    assert!(super::ensure_envelope_readable(true, &schema_two).is_ok());
}

fn flip_first_base64url(value: &str) -> String {
    let mut bytes = URL_SAFE_NO_PAD.decode(value).unwrap();
    bytes[0] ^= 1;
    URL_SAFE_NO_PAD.encode(bytes)
}

#[tokio::test]
async fn shared_sync_vector_is_accepted_opaque_and_rejected_when_tampered() {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../protocol/sync-fixtures/record-envelope-v1.json"
    ))
    .unwrap();
    let context = &fixture["context"];
    let vault_id = context["vault_id"].as_str().unwrap().to_owned();
    let device_id = context["device_id"].as_str().unwrap().to_owned();
    let server_space_id = context["server_space_id"].as_str().unwrap();
    let envelope_json = fixture["envelope"].clone();
    let seed: [u8; 32] = URL_SAFE_NO_PAD
        .decode(
            fixture["test_only"]["signing_seed_base64url"]
                .as_str()
                .unwrap(),
        )
        .unwrap()
        .try_into()
        .unwrap();
    let signing_key = SigningKey::from_bytes(&seed);
    let public = URL_SAFE_NO_PAD.encode(signing_key.verifying_key().to_bytes());
    assert_eq!(
        public,
        fixture["test_only"]["signing_public_key_base64url"]
            .as_str()
            .unwrap()
    );
    let signed_payload = json!({
        "header": envelope_json["header"],
        "nonce": envelope_json["nonce"],
        "ciphertext": envelope_json["ciphertext"],
    });
    assert_eq!(
        crate::jcs(&signed_payload).unwrap(),
        fixture["signed_payload_jcs_utf8"]
            .as_str()
            .unwrap()
            .as_bytes()
    );

    let (mut state, data_dir) = test_state("shared-sync-record-vector").await;
    let mut instance = (*state.instance).clone();
    instance.server_space_id = server_space_id.to_owned();
    state.instance = Arc::new(instance);

    let verify = |candidate: &serde_json::Value| {
        let candidate: Envelope = serde_json::from_value(candidate.clone()).unwrap();
        verify_envelope(&state, &public, &vault_id, &device_id, &candidate)
    };
    let checked = verify(&envelope_json).expect("shared envelope should verify");
    assert_eq!(serde_json::to_value(checked.env).unwrap(), envelope_json);
    assert_eq!(
        crate::jcs(&envelope_json).unwrap(),
        fixture["envelope_jcs_utf8"].as_str().unwrap().as_bytes()
    );

    let mut tampered_header = envelope_json.clone();
    tampered_header["header"]["operation"] = json!("update");
    assert!(verify(&tampered_header).is_err());
    for field in ["nonce", "ciphertext", "signature"] {
        let mut tampered = envelope_json.clone();
        tampered[field] = json!(flip_first_base64url(tampered[field].as_str().unwrap()));
        assert!(verify(&tampered).is_err(), "tampered {field} was accepted");
    }

    let user_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = format!("sync-vector-{}", Uuid::new_v4());
    let created = now_rfc3339();
    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq) VALUES(?,0)")
        .bind(&vault_id)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'sync-vector',?,?,?)")
            .bind(&device_id)
            .bind(&user_id)
            .bind(&public)
            .bind(URL_SAFE_NO_PAD.encode([55_u8; 32]))
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
            .bind(&session_id)
            .bind(&user_id)
            .bind(&device_id)
            .bind(Uuid::new_v4().to_string())
            .bind(crate::sha256_hex(token.as_bytes()))
            .bind(crate::sha256_hex(Uuid::new_v4().to_string().as_bytes()))
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind((chrono::Utc::now() + chrono::Duration::days(1)).to_rfc3339())
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();

    let mut headers = HeaderMap::new();
    headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
    let request = serde_json::from_value(json!({
        "protocol_version": 1,
        "server_generation": state.instance.generation,
        "vault_id": vault_id,
        "device_id": device_id,
        "batch_id": Uuid::new_v4().to_string(),
        "operations": [envelope_json],
    }))
    .unwrap();
    let accepted = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        request,
        None,
    )
    .await
    .expect("server push should accept the shared vector")
    .0;
    assert_eq!(accepted["results"][0]["already_committed"], false);

    let user = crate::auth::authenticate(&state, &headers).await.unwrap();
    let pulled = changes_for_user(
        &state,
        &user,
        &vault_id,
        ChangesQuery {
            cursor: None,
            limit: Some(10),
        },
    )
    .await
    .unwrap()
    .0;
    let returned_envelope = &pulled["events"][0]["envelope"];
    assert_eq!(returned_envelope, &fixture["envelope"]);
    assert_eq!(
        crate::jcs(returned_envelope).unwrap(),
        fixture["envelope_jcs_utf8"].as_str().unwrap().as_bytes()
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[tokio::test]
async fn signed_record_counters_match_client_canonical_format_and_bounds() {
    let (state, data_dir) = test_state("sync-canonical-counters").await;
    let vault = Uuid::new_v4().to_string();
    let device = Uuid::new_v4().to_string();
    let signing_key = SigningKey::from_bytes(&[37_u8; 32]);
    let public = URL_SAFE_NO_PAD.encode(signing_key.verifying_key().to_bytes());
    let request = signed_create_push_with_seq(&state, &vault, &device, &signing_key, "1");
    let original = request["operations"][0].clone();
    let verify = |value: &serde_json::Value| {
        let envelope = serde_json::from_value(value.clone()).unwrap();
        verify_envelope(&state, &public, &vault, &device, &envelope)
    };

    assert!(
        verify(&original).is_ok(),
        "the existing signed wire fixture stays valid"
    );

    for (field, value) in [
        ("device_seq", "01"),
        ("device_seq", "+1"),
        ("device_seq", "-1"),
        ("device_seq", "18446744073709551616"),
        ("key_epoch", "01"),
        ("key_epoch", "0"),
        ("key_epoch", "9223372036854775808"),
        ("membership_version", "01"),
        ("membership_version", "0"),
        ("membership_version", "9223372036854775808"),
    ] {
        let mut malformed = original.clone();
        malformed["header"][field] = json!(value);
        resign_test_envelope(&mut malformed, &signing_key);
        let error = verify(&malformed)
            .err()
            .expect("noncanonical signed counters must be rejected");
        assert_eq!(
            error.status,
            StatusCode::UNPROCESSABLE_ENTITY,
            "{field}={value}"
        );
        assert_eq!(error.body.code, "INVALID_ENVELOPE", "{field}={value}");
    }

    for (field, value) in [
        ("device_seq", u64::MAX.to_string()),
        ("key_epoch", i64::MAX.to_string()),
        ("membership_version", i64::MAX.to_string()),
    ] {
        let mut maximum = original.clone();
        maximum["header"][field] = json!(value);
        resign_test_envelope(&mut maximum, &signing_key);
        assert!(
            verify(&maximum).is_ok(),
            "maximum canonical {field} remains accepted"
        );
    }

    let mut zero_sequence = original;
    zero_sequence["header"]["device_seq"] = json!("0");
    resign_test_envelope(&mut zero_sequence, &signing_key);
    assert!(
        verify(&zero_sequence).is_ok(),
        "the client wire parser permits canonical zero"
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[test]
fn generated_device_counters_accept_only_canonical_decimal_forms() {
    let mut state = 0xa076_1d64_78bd_642f;
    for counter in 0..10_000_u64 {
        let canonical = counter.to_string();
        assert!(is_canonical_decimal_counter(&canonical, true));
        assert_eq!(
            is_canonical_decimal_counter(&canonical, false),
            counter != 0
        );
        assert!(!is_canonical_decimal_counter(
            &format!("0{canonical}"),
            true
        ));
    }

    let alphabet = b"0123456789+- abcXYZ";
    for sample in 0..4096 {
        let length = (next_test_value(&mut state) % 48) as usize;
        let value = (0..length)
            .map(|_| alphabet[(next_test_value(&mut state) as usize) % alphabet.len()] as char)
            .collect::<String>();
        for allow_zero in [false, true] {
            if is_canonical_decimal_counter(&value, allow_zero) {
                assert!(!value.is_empty(), "sample {sample}");
                assert!(
                    value.bytes().all(|byte| byte.is_ascii_digit()),
                    "sample {sample}"
                );
                assert!(value == "0" || !value.starts_with('0'), "sample {sample}");
                assert!(allow_zero || value != "0", "sample {sample}");
            }
        }
    }
}
