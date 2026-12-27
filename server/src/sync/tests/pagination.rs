use super::*;

fn encode_test_cursor(key: &[u8], vault_id: &str, generation: &str, seq: i64) -> String {
    let data = crate::jcs(&json!({
        "v": 1,
        "vault_id": vault_id,
        "seq": seq,
        "generation": generation,
    }))
    .unwrap();
    let mut mac = HmacSha256::new_from_slice(key).unwrap();
    mac.update(&data);
    URL_SAFE_NO_PAD.encode([data, mac.finalize().into_bytes().to_vec()].concat())
}

#[tokio::test]
async fn foreign_generation_cursor_after_signing_key_rollback_requests_snapshot_only() {
    let (state, data_dir) = test_state("foreign-generation-cursor-rollback").await;
    let vault = Uuid::new_v4().to_string();
    let other_vault = Uuid::new_v4().to_string();
    let later_generation = Uuid::new_v4().to_string();
    let cursor_from_newer_signing_key =
        encode_test_cursor(&[0x5a; 32], &vault, &later_generation, 19);

    // After a physical backup restore, this MAC is from the newer
    // instance key and cannot be authenticated by the restored server.
    // Its strictly parsed generation claim can request recovery, but does
    // not authorize a cursor position or any database operation.
    let recovery = parse_cursor(&state, &vault, &cursor_from_newer_signing_key).unwrap_err();
    assert_eq!(recovery.status, StatusCode::GONE);
    assert_eq!(recovery.body.code, "CURSOR_EXPIRED");
    assert_eq!(
        recovery.body.details.unwrap(),
        json!({"recovery":"create_snapshot","preserve_local_outbox":true})
    );

    // A bad MAC claiming the current generation remains an invalid cursor.
    let same_generation_tampered =
        encode_test_cursor(&[0x5a; 32], &vault, &state.instance.generation, 19);
    let invalid = parse_cursor(&state, &vault, &same_generation_tampered).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    // A foreign-generation claim cannot cross Vault identity boundaries.
    let wrong_vault = encode_test_cursor(&[0x5a; 32], &other_vault, &later_generation, 19);
    let invalid = parse_cursor(&state, &vault, &wrong_vault).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    // A server-authenticated cursor from another Vault is a scope error,
    // not a snapshot-recovery signal for the requested Vault.
    let signed_wrong_vault = super::cursor(&state, &other_vault, 19).unwrap();
    let invalid = parse_cursor(&state, &vault, &signed_wrong_vault).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    let wrong_version_data = crate::jcs(&json!({
        "v": 2,
        "vault_id": vault,
        "seq": 19,
        "generation": state.instance.generation,
    }))
    .unwrap();
    let mut current_key_mac = HmacSha256::new_from_slice(state.cursor_key.as_ref()).unwrap();
    current_key_mac.update(&wrong_version_data);
    let signed_wrong_version = URL_SAFE_NO_PAD.encode(
        [
            wrong_version_data,
            current_key_mac.finalize().into_bytes().to_vec(),
        ]
        .concat(),
    );
    let invalid = parse_cursor(&state, &vault, &signed_wrong_version).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    // Non-canonical payloads do not enter the unauthenticated fallback.
    let noncanonical = format!(
        "{{\"seq\":19,\"v\":1,\"vault_id\":\"{vault}\",\"generation\":\"{later_generation}\"}}"
    );
    let mut mac = HmacSha256::new_from_slice(&[0x5a; 32]).unwrap();
    mac.update(noncanonical.as_bytes());
    let noncanonical = URL_SAFE_NO_PAD.encode(
        [
            noncanonical.as_bytes(),
            mac.finalize().into_bytes().as_slice(),
        ]
        .concat(),
    );
    let invalid = parse_cursor(&state, &vault, &noncanonical).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    let too_long = "A".repeat(MAX_SYNC_CURSOR_BYTES + 1);
    let invalid = parse_cursor(&state, &vault, &too_long).unwrap_err();
    assert_eq!(invalid.status, StatusCode::BAD_REQUEST);
    assert_eq!(invalid.body.code, "INVALID_CURSOR");

    // Valid same-generation cursors still verify normally.
    let valid = super::cursor(&state, &vault, 3).unwrap();
    assert_eq!(parse_cursor(&state, &vault, &valid).unwrap(), 3);

    // Mutating only a current cursor's generation makes its bad-MAC 410
    // a recovery hint, not proof that the original cursor was genuine.
    let raw = URL_SAFE_NO_PAD.decode(valid).unwrap();
    let split = raw.len() - 32;
    let (data, tag) = raw.split_at(split);
    let mut payload: serde_json::Value = serde_json::from_slice(data).unwrap();
    payload["generation"] = json!(later_generation);
    let changed_generation_data = crate::jcs(&payload).unwrap();
    let changed_generation_claim =
        URL_SAFE_NO_PAD.encode([changed_generation_data, tag.to_vec()].concat());
    let hint = parse_cursor(&state, &vault, &changed_generation_claim).unwrap_err();
    assert_eq!(hint.status, StatusCode::GONE);
    assert_eq!(hint.body.code, "CURSOR_EXPIRED");

    state.db.close().await;
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[tokio::test]
async fn sync_query_length_is_bounded_before_query_extraction() {
    let (state, data_dir) = test_state("sync-query-length-guard").await;
    let vault = Uuid::new_v4().to_string();
    let app = Router::new()
        .route(
            "/api/v1/vaults/{vault_id}/changes",
            axum::routing::get(super::changes)
                .route_layer(axum::middleware::from_fn(super::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/revisions",
            axum::routing::get(super::revision_history)
                .route_layer(axum::middleware::from_fn(super::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/conflicts",
            axum::routing::get(super::conflict_history)
                .route_layer(axum::middleware::from_fn(super::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/conflict-changes",
            axum::routing::get(super::conflict_changes)
                .route_layer(axum::middleware::from_fn(super::guard_sync_query_length)),
        )
        .with_state(state.clone());

    let snapshot_id = Uuid::new_v4();
    let generation = Uuid::new_v4();
    let route_queries = [
        (
            "changes",
            format!(
                "cursor={}&limit=500",
                "A".repeat(super::MAX_SYNC_CURSOR_BYTES)
            ),
        ),
        (
            "revisions",
            format!("snapshot_id={snapshot_id}&limit=1&cursor="),
        ),
        (
            "conflicts",
            format!("snapshot_id={snapshot_id}&limit=1&cursor="),
        ),
        (
            "conflict-changes",
            format!("after_seq=0&server_generation={generation}&limit=1"),
        ),
    ];
    for (route, base_query) in route_queries {
        let pad_prefix = "&pad=";
        assert!(base_query.len() + pad_prefix.len() < super::MAX_SYNC_QUERY_BYTES);
        let exact_query = format!(
            "{base_query}{pad_prefix}{}",
            "x".repeat(super::MAX_SYNC_QUERY_BYTES - base_query.len() - pad_prefix.len())
        );
        assert_eq!(exact_query.len(), super::MAX_SYNC_QUERY_BYTES);
        let accepted_size = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/v1/vaults/{vault}/{route}?{exact_query}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(
            accepted_size.status(),
            StatusCode::UNAUTHORIZED,
            "{route} must accept a {0}-byte query through the guard",
            super::MAX_SYNC_QUERY_BYTES
        );
        assert_eq!(
            response_json(accepted_size).await["error"]["code"],
            "AUTH_REQUIRED",
            "{route} did not proceed to the handler stage after the size check"
        );

        let oversized_query = format!("{exact_query}x");
        assert_eq!(oversized_query.len(), super::MAX_SYNC_QUERY_BYTES + 1);
        let rejected_size = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/v1/vaults/{vault}/{route}?{oversized_query}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(
            rejected_size.status(),
            StatusCode::BAD_REQUEST,
            "{route} must reject a {0}-byte query before extraction",
            super::MAX_SYNC_QUERY_BYTES + 1
        );
        assert_eq!(
            response_json(rejected_size).await["error"]["code"],
            "INVALID_CURSOR",
            "{route} did not use the fixed pre-extraction query error"
        );
    }

    state.db.close().await;
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[test]
fn serialized_sync_page_budget_keeps_a_prefix_and_reserves_wrapper_bytes() {
    assert_eq!(MAX_SYNC_PAGE_RESPONSE_BYTES, 4 * 1024 * 1024);
    let event_budget = MAX_SYNC_PAGE_RESPONSE_BYTES - SYNC_PAGE_METADATA_RESERVE_BYTES;
    let mut budget = SyncPageBudget::default();
    let first = json!({"seq":"1","payload":"small"});
    assert!(budget.try_add(&first).unwrap());
    let accepted_bytes = budget.event_bytes;
    let accepted_count = budget.event_count;

    // A rejected event leaves both counters untouched, so the page cursor
    // can remain at the last accepted sequence and the event is retried.
    let oversized = json!({
        "seq":"2",
        "payload":"x".repeat(MAX_SYNC_PAGE_RESPONSE_BYTES),
    });
    assert!(!budget.try_add(&oversized).unwrap());
    assert_eq!(budget.event_bytes, accepted_bytes);
    assert_eq!(budget.event_count, accepted_count);

    let empty_event = json!({"payload":""});
    let event_overhead = serde_json::to_vec(&empty_event).unwrap().len();
    let exact_budget_event = json!({"payload":"x".repeat(event_budget - event_overhead)});
    assert_eq!(
        serde_json::to_vec(&exact_budget_event).unwrap().len(),
        event_budget
    );
    let mut exact_budget = SyncPageBudget::default();
    assert!(exact_budget.try_add(&exact_budget_event).unwrap());

    let one_byte_over_budget_event = json!({
        "payload":"x".repeat(event_budget - event_overhead + 1),
    });
    let mut over_budget = SyncPageBudget::default();
    assert!(!over_budget.try_add(&one_byte_over_budget_event).unwrap());

    let first_event_too_large = json!({"seq":"1","payload":"x".repeat(event_budget)});
    let mut empty_budget = SyncPageBudget::default();
    assert!(!empty_budget.try_add(&first_event_too_large).unwrap());
    assert_eq!(empty_budget.event_count, 0);
    let too_large = sync_page_item_too_large();
    assert_eq!(too_large.status, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(too_large.body.code, "PAYLOAD_TOO_LARGE");
    assert_eq!(
        too_large.body.details.unwrap(),
        json!({
            "max_response_bytes": MAX_SYNC_PAGE_RESPONSE_BYTES,
            "recovery": "contact_server_operator",
        })
    );
}

#[test]
fn exact_sync_response_guard_checks_the_complete_json_wrapper() {
    let response = json!({"events": [], "has_more": false});
    ensure_sync_page_response_fits(&response).unwrap();
    let empty_body = json!({"payload":""});
    let body_overhead = serde_json::to_vec(&empty_body).unwrap().len();
    let exact_limit = json!({"payload":"x".repeat(MAX_SYNC_PAGE_RESPONSE_BYTES - body_overhead)});
    assert_eq!(
        serde_json::to_vec(&exact_limit).unwrap().len(),
        MAX_SYNC_PAGE_RESPONSE_BYTES
    );
    ensure_sync_page_response_fits(&exact_limit).unwrap();

    let one_byte_over_limit = json!({
        "payload":"x".repeat(MAX_SYNC_PAGE_RESPONSE_BYTES - body_overhead + 1),
    });
    assert_eq!(
        serde_json::to_vec(&one_byte_over_limit).unwrap().len(),
        MAX_SYNC_PAGE_RESPONSE_BYTES + 1
    );
    assert!(ensure_sync_page_response_fits(&one_byte_over_limit).is_err());

    let too_large = json!({
        "events": ["x".repeat(MAX_SYNC_PAGE_RESPONSE_BYTES)],
        "has_more": false,
    });
    assert!(ensure_sync_page_response_fits(&too_large).is_err());
}

#[test]
fn generated_sync_page_events_never_overrun_or_mutate_budget_on_rejection() {
    let event_budget = MAX_SYNC_PAGE_RESPONSE_BYTES - SYNC_PAGE_METADATA_RESERVE_BYTES;
    let mut budget = SyncPageBudget::default();
    let mut state = 0xe703_7ed1_a0b4_28db;
    for sample in 0..128 {
        let size = (next_test_value(&mut state) % 128_000) as usize;
        let event = json!({"seq": sample.to_string(), "payload": "x".repeat(size)});
        let serialized_len = serde_json::to_vec(&event).unwrap().len();
        let separator = usize::from(budget.event_count > 0);
        let should_fit = budget
            .event_bytes
            .saturating_add(separator)
            .saturating_add(serialized_len)
            <= event_budget;
        let before = (budget.event_bytes, budget.event_count);
        let accepted = budget.try_add(&event).unwrap();
        assert_eq!(accepted, should_fit, "sample {sample}");
        if accepted {
            assert!(budget.event_bytes <= event_budget, "sample {sample}");
            assert_eq!(budget.event_count, before.1 + 1, "sample {sample}");
        } else {
            assert_eq!(
                (budget.event_bytes, budget.event_count),
                before,
                "sample {sample}"
            );
        }
    }
}

#[test]
fn retained_cursor_floor_expires_only_positions_before_the_prefix() {
    assert!(!cursor_is_expired(0, 1));
    assert!(cursor_is_expired(0, 2));
    assert!(!cursor_is_expired(1, 2));
}

#[tokio::test]
async fn changes_page_snapshot_survives_concurrent_retention_compaction() {
    let (state, data_dir) = test_state("changes-page-retention-snapshot").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = format!("changes-read-{}", Uuid::new_v4());
    let created = now_rfc3339();
    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'reader','test-signing-key','test-encryption-key',?)")
            .bind(&device_id)
            .bind(&user_id)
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
    sqlx::query(
        "INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,2,0)",
    )
    .bind(&vault_id)
    .execute(&state.db)
    .await
    .unwrap();
    for (seq, event_created_at) in [
        (1_i64, "2000-01-01T00:00:00+00:00"),
        (2_i64, created.as_str()),
    ] {
        sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) VALUES(?,?,'create',?,?,?,?)")
                .bind(&vault_id)
                .bind(seq)
                .bind(format!("record-{seq}"))
                .bind(format!("revision-{seq}"))
                .bind(r#"{"ciphertext":"opaque"}"#)
                .bind(event_created_at)
                .execute(&state.db)
                .await
                .unwrap();
    }

    let user = crate::auth::AuthUser {
        user_id,
        device_id,
        session_id,
        access_hash: crate::sha256_hex(token.as_bytes()),
        declares_record_schema2: false,
        declares_sync_redaction_v1: true,
    };
    let pause = Arc::new(crate::recovery::TestPause::new());
    let _release_pause = crate::recovery::ReleasePauseOnDrop::new(pause.clone());
    let repository = state.sync_repository.clone();
    let command = crate::sync_repository::ChangesPageCommand {
        user: user.clone(),
        vault_id: vault_id.clone(),
        raw_cursor: None,
        limit: 1,
        cursor_key: *state.cursor_key,
        generation: state.instance.generation.clone(),
        test_pause: Some(pause.clone()),
    };
    let read = tokio::spawn(async move { repository.read_changes_page(command).await });
    if tokio::time::timeout(
        std::time::Duration::from_secs(5),
        pause.wait_until_reached(),
    )
    .await
    .is_err()
    {
        read.abort();
        match read.await {
            Ok(Ok(_)) => panic!("read finished without reaching its test pause"),
            Ok(Err(error)) => panic!("read failed before reaching its test pause: {error}"),
            Err(error) => panic!("read task failed before reaching its test pause: {error}"),
        }
    }

    compact_expired_history(&state).await.unwrap();
    let floor: i64 =
        sqlx::query_scalar("SELECT minimum_available_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(floor, 2, "compaction committed the newer retention floor");

    pause.release();
    let page = read.await.unwrap().unwrap();
    let events = page["events"].as_array().unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["commit_seq"], "1");
    assert_eq!(page["has_more"], true);
    let next_cursor = page["next_cursor"].as_str().unwrap();
    assert_eq!(parse_cursor(&state, &vault_id, next_cursor).unwrap(), 1);

    // The cursor records only the returned prefix. A new read sees the
    // committed retention floor and safely continues with sequence 2.
    let continued = state
        .sync_repository
        .read_changes_page(crate::sync_repository::ChangesPageCommand {
            user,
            vault_id: vault_id.clone(),
            raw_cursor: Some(next_cursor.to_owned()),
            limit: 1,
            cursor_key: *state.cursor_key,
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap();
    assert_eq!(continued["events"][0]["commit_seq"], "2");
    assert_eq!(continued["has_more"], false);

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
