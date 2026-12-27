use super::*;

#[tokio::test]
async fn revoked_preflight_session_cannot_enter_sync_writer_transaction() {
    let (state, data_dir) = test_state("revoked-preflight-write").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let writer_device_id = Uuid::new_v4().to_string();
    let revoker_device_id = Uuid::new_v4().to_string();
    let writer_session_id = Uuid::new_v4().to_string();
    let revoker_session_id = Uuid::new_v4().to_string();
    let writer_token = "w".repeat(64);
    let revoker_token = "r".repeat(64);
    let writer_refresh_token = format!("refresh-{}", Uuid::new_v4());
    let revoker_refresh_token = format!("refresh-{}", Uuid::new_v4());
    let created = now_rfc3339();

    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(
        "INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,0,0)",
    )
    .bind(&vault_id)
    .execute(&state.db)
    .await
    .unwrap();
    let snapshot_id = Uuid::new_v4().to_string();
    let revision_id = Uuid::new_v4().to_string();
    let record_id = Uuid::new_v4().to_string();
    let object_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,manifest_json,expires_at,created_at,server_generation,conflict_high_watermark) VALUES(?,?,?,0,?,?,?, ?,0)")
            .bind(&snapshot_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind(r#"[{"record_id":"protected","envelope":{"ciphertext":"snapshot-secret"}}]"#)
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created)
            .bind(&state.instance.generation)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(r#"INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,'{"ciphertext":"revision-secret"}','digest',1,?,'create',?)"#)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&revision_id)
            .bind(&writer_device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after) VALUES(?,?,x'6f626a6563742d736563726574',13,'object-digest',?,NULL)")
            .bind(&vault_id)
            .bind(&object_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
        .bind(&vault_id)
        .bind(&revision_id)
        .bind(&object_id)
        .execute(&state.db)
        .await
        .unwrap();
    for (device_id, name) in [
        (&writer_device_id, "writer"),
        (&revoker_device_id, "revoker"),
    ] {
        sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,?,?,?,?)")
                .bind(device_id)
                .bind(&user_id)
                .bind(name)
                .bind("test-signing-key")
                .bind("test-encryption-key")
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
    }
    for (device_id, session_id, token, refresh_token) in [
        (
            &writer_device_id,
            &writer_session_id,
            &writer_token,
            &writer_refresh_token,
        ),
        (
            &revoker_device_id,
            &revoker_session_id,
            &revoker_token,
            &revoker_refresh_token,
        ),
    ] {
        sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
                .bind(session_id)
                .bind(&user_id)
                .bind(device_id)
                .bind(Uuid::new_v4().to_string())
                .bind(crate::sha256_hex(token.as_bytes()))
                .bind(crate::sha256_hex(refresh_token.as_bytes()))
                .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
                .bind((chrono::Utc::now() + chrono::Duration::days(1)).to_rfc3339())
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
    }

    sqlx::query("UPDATE vault_counters SET last_committed_seq=1,last_conflict_seq=1,minimum_available_seq=0 WHERE vault_id=?")
            .bind(&vault_id)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope) VALUES(?,1,'create',?,?,?)")
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&revision_id)
            .bind(r#"{"ciphertext":"changes-secret"}"#)
            .execute(&state.db)
            .await
            .unwrap();
    let conflict_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,base_revision_id,envelope,digest,device_id,created_at,resolved_revision_id,conflict_seq) VALUES(?,?,?,NULL,?,'digest',?,?,NULL,1)")
            .bind(&conflict_id)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(r#"{"ciphertext":"conflict-secret"}"#)
            .bind(&writer_device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();

    let authorization = |token: &str| {
        let mut headers = HeaderMap::new();
        headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
        headers
    };
    let writer_headers = authorization(&writer_token);
    // Model a request that passed its ordinary bearer, membership and
    // device preflight, then paused before acquiring its mutation lock.
    let writer = crate::auth::authenticate(&state, &writer_headers)
        .await
        .unwrap();
    crate::require_vault(&state, &user_id, &vault_id, true)
        .await
        .unwrap();
    crate::ensure_active_device(&state, &user_id, &writer_device_id)
        .await
        .unwrap();
    let before = sync_write_state(&state, &vault_id).await;

    let changes = changes_for_user(
        &state,
        &writer,
        &vault_id,
        ChangesQuery {
            cursor: None,
            limit: Some(500),
        },
    )
    .await
    .unwrap()
    .0;
    assert_eq!(
        changes["events"][0]["envelope"]["ciphertext"],
        "changes-secret"
    );
    let conflict_query = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: None,
        limit: None,
        server_generation: None,
    })
    .unwrap();
    let conflict_changes = conflict_changes_for_user(&state, &writer, &vault_id, conflict_query)
        .await
        .unwrap()
        .0;
    assert_eq!(
        conflict_changes["events"][0]["envelope"]["ciphertext"],
        "conflict-secret"
    );

    let snapshot = get_snapshot_for_user(
        &state,
        &writer,
        &snapshot_id,
        SnapshotQuery {
            limit: None,
            page_cursor: None,
        },
    )
    .await
    .unwrap()
    .0;
    assert_eq!(
        snapshot["manifest"][0]["envelope"]["ciphertext"],
        "snapshot-secret"
    );
    let revision = get_revision_for_user(&state, &writer, &vault_id, &revision_id)
        .await
        .unwrap()
        .0;
    assert_eq!(revision["envelope"]["ciphertext"], "revision-secret");
    let object_response = crate::objects::get_object_for_user(
        &state,
        &writer,
        &vault_id,
        &object_id,
        &HeaderMap::new(),
    )
    .await
    .unwrap();
    assert_eq!(object_response.status(), StatusCode::OK);

    // A refresh request can preserve session_id while replacing only the
    // bearer hash. The preflight principal must be bound to the old hash.
    let refresh_result = crate::auth::refresh(
        State(state.clone()),
        axum::Json(crate::auth::RefreshRequest {
            rotation_secret: None,
            refresh_token: writer_refresh_token,
        }),
    )
    .await
    .unwrap();
    let axum::Json(refresh_response) = refresh_result;
    let mut stale_write_tx = state.db.begin().await.unwrap();
    let stale_error =
        crate::require_authenticated_vault_write_tx(&mut stale_write_tx, &writer, &vault_id)
            .await
            .unwrap_err();
    assert_eq!(stale_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(stale_error.body.code, "AUTH_REQUIRED");
    drop(stale_write_tx);
    let mut stale_read_tx = state.db.begin().await.unwrap();
    let stale_read_error =
        crate::require_active_session_device_read_tx(&mut stale_read_tx, &writer)
            .await
            .unwrap_err();
    assert_eq!(stale_read_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(stale_read_error.body.code, "AUTH_REQUIRED");
    drop(stale_read_tx);
    assert_eq!(sync_write_state(&state, &vault_id).await, before);

    let refreshed_token = refresh_response["access_token"].as_str().unwrap();
    let refreshed_headers = authorization(refreshed_token);
    let refreshed_writer = crate::auth::authenticate(&state, &refreshed_headers)
        .await
        .unwrap();
    crate::require_vault(&state, &user_id, &vault_id, true)
        .await
        .unwrap();
    crate::ensure_active_device(&state, &user_id, &writer_device_id)
        .await
        .unwrap();

    // Commit the real device-revoke handler while the previously
    // authenticated writer is paused outside its transaction.
    let revoked = crate::auth::revoke_device(
        State(state.clone()),
        authorization(&revoker_token),
        Path(writer_device_id.clone()),
    )
    .await;
    assert!(revoked.is_ok());

    // Resume the paused write at the transaction authorization gate.
    let mut write_tx = state.db.begin().await.unwrap();
    let error =
        crate::require_authenticated_vault_write_tx(&mut write_tx, &refreshed_writer, &vault_id)
            .await
            .unwrap_err();
    assert_eq!(error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(error.body.code, "AUTH_REQUIRED");
    drop(write_tx);

    let after = sync_write_state(&state, &vault_id).await;
    assert_eq!(after, before);
    assert_eq!(after, (0, 0, 0, 1, 0, 1, 1));
    let revoked_device: String = sqlx::query_scalar("SELECT status FROM devices WHERE device_id=?")
        .bind(&writer_device_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(revoked_device, "revoked");

    // Both history list endpoints share this authorization boundary before
    // reading revision or conflict envelopes.
    let history_error = history_page_for_user(
        &state,
        &refreshed_writer,
        &vault_id,
        HistoryQuery {
            snapshot_id: Some(snapshot_id.clone()),
            cursor: None,
            limit: None,
        },
        HistoryKind::Revisions,
    )
    .await
    .unwrap_err();
    assert_eq!(history_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(history_error.body.code, "AUTH_REQUIRED");

    let parsed_conflict_query = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: None,
        limit: None,
        server_generation: None,
    })
    .unwrap();
    let conflict_error =
        conflict_changes_for_user(&state, &refreshed_writer, &vault_id, parsed_conflict_query)
            .await
            .unwrap_err();
    assert_eq!(conflict_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(conflict_error.body.code, "AUTH_REQUIRED");
    assert!(
        !serde_json::to_string(&conflict_error.body)
            .unwrap()
            .contains("conflict-secret")
    );

    let changes_error = changes_for_user(
        &state,
        &refreshed_writer,
        &vault_id,
        ChangesQuery {
            cursor: None,
            limit: Some(500),
        },
    )
    .await
    .unwrap_err();
    assert_eq!(changes_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(changes_error.body.code, "AUTH_REQUIRED");
    assert!(
        !serde_json::to_string(&changes_error.body)
            .unwrap()
            .contains("changes-secret")
    );

    // Exercise the post-authentication handler bodies with the principal
    // captured before revocation. These assertions prove the manifest,
    // revision envelope and object bytes are never returned after the
    // revocation transaction commits.
    let snapshot_error = get_snapshot_for_user(
        &state,
        &refreshed_writer,
        &snapshot_id,
        SnapshotQuery {
            limit: None,
            page_cursor: None,
        },
    )
    .await
    .unwrap_err();
    assert_eq!(snapshot_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(snapshot_error.body.code, "AUTH_REQUIRED");
    let snapshot_error_body = serde_json::to_string(&snapshot_error.body).unwrap();
    assert!(!snapshot_error_body.contains("snapshot-secret"));
    let revision_error = get_revision_for_user(&state, &refreshed_writer, &vault_id, &revision_id)
        .await
        .unwrap_err();
    assert_eq!(revision_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(revision_error.body.code, "AUTH_REQUIRED");
    let revision_error_body = serde_json::to_string(&revision_error.body).unwrap();
    assert!(!revision_error_body.contains("revision-secret"));
    let object_error = crate::objects::get_object_for_user(
        &state,
        &refreshed_writer,
        &vault_id,
        &object_id,
        &HeaderMap::new(),
    )
    .await
    .unwrap_err();
    assert_eq!(object_error.status, StatusCode::UNAUTHORIZED);
    assert_eq!(object_error.body.code, "AUTH_REQUIRED");
    let object_error_body = serde_json::to_string(&object_error.body).unwrap();
    assert!(!object_error_body.contains("object-secret"));

    state.db.close().await;
    let _ = std::fs::remove_dir_all(data_dir);
}

#[tokio::test]
async fn real_push_route_rejects_preflight_credentials_refreshed_and_revoked_before_writer_reservation()
 {
    let (state, data_dir) = test_state("route-push-refresh-revoke-race").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let writer_device_id = Uuid::new_v4().to_string();
    let revoker_device_id = Uuid::new_v4().to_string();
    let writer_session_id = Uuid::new_v4().to_string();
    let revoker_session_id = Uuid::new_v4().to_string();
    let writer_token = format!("writer-{}", Uuid::new_v4());
    let writer_refresh_token = format!("writer-refresh-{}", Uuid::new_v4());
    let revoker_token = format!("revoker-{}", Uuid::new_v4());
    let revoker_refresh_token = format!("revoker-refresh-{}", Uuid::new_v4());
    let writer_key = SigningKey::from_bytes(&[37_u8; 32]);
    let revoker_key = SigningKey::from_bytes(&[38_u8; 32]);
    let created = now_rfc3339();

    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(
        "INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,0,1)",
    )
    .bind(&vault_id)
    .execute(&state.db)
    .await
    .unwrap();

    for (device_id, name, key) in [
        (&writer_device_id, "writer", &writer_key),
        (&revoker_device_id, "revoker", &revoker_key),
    ] {
        sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,?,?,?,?)")
                .bind(device_id)
                .bind(&user_id)
                .bind(name)
                .bind(URL_SAFE_NO_PAD.encode(key.verifying_key().as_bytes()))
                .bind(URL_SAFE_NO_PAD.encode([41_u8; 32]))
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
    }

    let access_expires = (chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339();
    let refresh_expires = (chrono::Utc::now() + chrono::Duration::days(1)).to_rfc3339();
    for (device_id, session_id, token, refresh_token) in [
        (
            &writer_device_id,
            &writer_session_id,
            &writer_token,
            &writer_refresh_token,
        ),
        (
            &revoker_device_id,
            &revoker_session_id,
            &revoker_token,
            &revoker_refresh_token,
        ),
    ] {
        sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
                .bind(session_id)
                .bind(&user_id)
                .bind(device_id)
                .bind(Uuid::new_v4().to_string())
                .bind(crate::sha256_hex(token.as_bytes()))
                .bind(crate::sha256_hex(refresh_token.as_bytes()))
                .bind(&access_expires)
                .bind(&refresh_expires)
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
    }

    // Keep non-empty conflict and upload state in the baseline so the
    // denied route proves their counters and reservations stay untouched.
    let conflict_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,base_revision_id,envelope,digest,device_id,created_at,resolved_revision_id,conflict_seq) VALUES(?,?,?,NULL,'{\"ciphertext\":\"existing-conflict\"}','digest',?,?,NULL,1)")
            .bind(&conflict_id)
            .bind(&vault_id)
            .bind(Uuid::new_v4().to_string())
            .bind(&writer_device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    let upload_id = Uuid::new_v4().to_string();
    let upload_object_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?,?,3,'expected-hash',1048576,'open',?,?)")
            .bind(&upload_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&upload_object_id)
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO upload_chunks(upload_id,chunk_index,bytes,sha256) VALUES(?,0,x'010203','chunk-hash')")
            .bind(&upload_id)
            .execute(&state.db)
            .await
            .unwrap();

    let baseline = sync_write_state_for_route(&state, &vault_id).await;
    let refresh_gate = Arc::new(crate::recovery::TestPause::new());
    let _release_refresh_on_drop = crate::recovery::ReleasePauseOnDrop::new(refresh_gate.clone());
    let refresh_app = push_test_router(state.clone(), refresh_gate.clone());
    let refresh_race_request = json_post_request(
        &format!("/api/v1/vaults/{vault_id}/sync/push"),
        Some(&writer_token),
        signed_create_push(&state, &vault_id, &writer_device_id, &writer_key),
    );
    let refresh_race_app = refresh_app.clone();
    let refresh_race = tokio::spawn(async move {
        refresh_race_app
            .oneshot(refresh_race_request)
            .await
            .unwrap()
    });
    tokio::time::timeout(
        std::time::Duration::from_secs(5),
        refresh_gate.wait_until_reached(),
    )
    .await
    .expect("push route did not reach its post-preflight pause");

    // First prove rotation alone invalidates the bearer already captured
    // by the real push route.
    let refreshed = refresh_app
        .clone()
        .oneshot(json_post_request(
            "/api/v1/auth/refresh",
            None,
            json!({"refresh_token":writer_refresh_token}),
        ))
        .await
        .unwrap();
    assert_eq!(refreshed.status(), StatusCode::OK);
    let refreshed_body = response_json(refreshed).await;
    let refreshed_token = refreshed_body["access_token"]
        .as_str()
        .expect("refresh returned an access token")
        .to_owned();
    let rotated_hash: String =
        sqlx::query_scalar("SELECT access_hash FROM sessions WHERE session_id=? AND user_id=?")
            .bind(&writer_session_id)
            .bind(&user_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(rotated_hash, crate::sha256_hex(refreshed_token.as_bytes()));
    assert_ne!(rotated_hash, crate::sha256_hex(writer_token.as_bytes()));
    refresh_gate.release();
    let denied_after_refresh = refresh_race.await.unwrap();
    assert_eq!(denied_after_refresh.status(), StatusCode::UNAUTHORIZED);
    let denied_refresh_body = response_json(denied_after_refresh).await;
    assert_eq!(denied_refresh_body["error"]["code"], "AUTH_REQUIRED");
    assert_eq!(
        sync_write_state_for_route(&state, &vault_id).await,
        baseline
    );
    drop(refresh_app);

    // A second real push passes preflight using the rotated bearer. Device
    // revocation alone then invalidates it before the writer reservation.
    let revoke_gate = Arc::new(crate::recovery::TestPause::new());
    let _release_revoke_on_drop = crate::recovery::ReleasePauseOnDrop::new(revoke_gate.clone());
    let revoke_app = push_test_router(state.clone(), revoke_gate.clone());
    let revoke_race_request = json_post_request(
        &format!("/api/v1/vaults/{vault_id}/sync/push"),
        Some(&refreshed_token),
        signed_create_push(&state, &vault_id, &writer_device_id, &writer_key),
    );
    let revoke_race_app = revoke_app.clone();
    let revoke_race =
        tokio::spawn(async move { revoke_race_app.oneshot(revoke_race_request).await.unwrap() });
    tokio::time::timeout(
        std::time::Duration::from_secs(5),
        revoke_gate.wait_until_reached(),
    )
    .await
    .expect("refreshed push did not reach its post-preflight pause");

    let revoke = revoke_app
        .clone()
        .oneshot(json_post_request(
            &format!("/api/v1/devices/{writer_device_id}/revoke"),
            Some(&revoker_token),
            json!({}),
        ))
        .await
        .unwrap();
    assert_eq!(revoke.status(), StatusCode::OK);
    let revoke_body = response_json(revoke).await;
    assert_eq!(revoke_body["status"], "revoked");
    let writer_device_status: String =
        sqlx::query_scalar("SELECT status FROM devices WHERE device_id=?")
            .bind(&writer_device_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(writer_device_status, "revoked");

    revoke_gate.release();
    let denied_push = revoke_race.await.unwrap();
    assert_eq!(denied_push.status(), StatusCode::UNAUTHORIZED);
    let denied_body = response_json(denied_push).await;
    assert_eq!(denied_body["error"]["code"], "AUTH_REQUIRED");
    assert_eq!(
        sync_write_state_for_route(&state, &vault_id).await,
        baseline
    );

    drop(revoke_app);
    state.db.close().await;
    let _ = std::fs::remove_dir_all(data_dir);
}

fn push_test_router(state: crate::AppState, gate: Arc<crate::recovery::TestPause>) -> Router {
    Router::new()
        .route(
            "/api/v1/vaults/{vault_id}/sync/push",
            post(
                move |State(state): State<crate::AppState>,
                      headers: HeaderMap,
                      Path(vault): Path<String>,
                      Json(request): Json<super::PushRequest>| {
                    let gate = gate.clone();
                    async move { push_inner(state, headers, vault, request, Some(gate)).await }
                },
            ),
        )
        .route("/api/v1/auth/refresh", post(crate::auth::refresh))
        .route(
            "/api/v1/devices/{id}/revoke",
            post(crate::auth::revoke_device),
        )
        .with_state(state)
}

fn json_post_request(uri: &str, bearer: Option<&str>, body: serde_json::Value) -> Request<Body> {
    let mut builder = Request::builder()
        .method("POST")
        .uri(uri)
        .header(CONTENT_TYPE, "application/json");
    if let Some(token) = bearer {
        builder = builder.header(AUTHORIZATION, format!("Bearer {token}"));
    }
    builder
        .body(Body::from(serde_json::to_vec(&body).unwrap()))
        .unwrap()
}

async fn sync_write_state_for_route(state: &crate::AppState, vault_id: &str) -> serde_json::Value {
    macro_rules! ordered_rows {
        ($query:literal) => {{
            sqlx::query_scalar::<_, String>($query)
                .bind(vault_id)
                .fetch_all(&state.db)
                .await
                .unwrap()
                .into_iter()
                .map(|row| serde_json::from_str::<serde_json::Value>(&row).unwrap())
                .collect::<Vec<_>>()
        }};
    }

    let row = sqlx::query(
            "SELECT \
               (SELECT COUNT(*) FROM op_receipts WHERE vault_id=v.vault_id) AS op_receipts, \
               (SELECT COUNT(*) FROM batch_receipts WHERE vault_id=v.vault_id) AS batch_receipts, \
               (SELECT COUNT(*) FROM record_heads WHERE vault_id=v.vault_id) AS record_heads, \
               (SELECT COUNT(*) FROM record_versions WHERE vault_id=v.vault_id) AS record_versions, \
               (SELECT COUNT(*) FROM change_events WHERE vault_id=v.vault_id) AS change_events, \
               (SELECT COUNT(*) FROM uploads WHERE vault_id=v.vault_id) AS uploads, \
               (SELECT COUNT(*) FROM upload_chunks WHERE upload_id IN (SELECT upload_id FROM uploads WHERE vault_id=v.vault_id)) AS upload_chunks, \
               (SELECT COUNT(*) FROM conflicts WHERE vault_id=v.vault_id) AS conflicts, \
               (SELECT last_committed_seq FROM vault_counters WHERE vault_id=v.vault_id) AS last_committed_seq, \
               (SELECT last_conflict_seq FROM vault_counters WHERE vault_id=v.vault_id) AS last_conflict_seq, \
               v.active_epoch,v.membership_version \
             FROM vaults v WHERE v.vault_id=?",
        )
        .bind(vault_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    let op_receipt_rows = ordered_rows!(
        "SELECT json_array(vault_id,op_id,device_id,device_seq,request_digest,record_id,revision_id,commit_seq) FROM op_receipts WHERE vault_id=? ORDER BY op_id,device_id,device_seq"
    );
    let batch_receipt_rows = ordered_rows!(
        "SELECT json_array(vault_id,device_id,batch_id,request_digest,response_json) FROM batch_receipts WHERE vault_id=? ORDER BY device_id,batch_id"
    );
    let head_rows = ordered_rows!(
        "SELECT json_array(vault_id,record_id,revision_id,deleted,commit_seq) FROM record_heads WHERE vault_id=? ORDER BY record_id"
    );
    let version_rows = ordered_rows!(
        "SELECT json_array(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at) FROM record_versions WHERE vault_id=? ORDER BY record_id,revision_id"
    );
    let event_rows = ordered_rows!(
        "SELECT json_array(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) FROM change_events WHERE vault_id=? ORDER BY commit_seq"
    );
    let graveyard_rows = ordered_rows!(
        "SELECT json_array(vault_id,record_id,deleted_revision,deleted_seq) FROM record_graveyard WHERE vault_id=? ORDER BY record_id"
    );
    let object_reference_rows = ordered_rows!(
        "SELECT json_array(vault_id,revision_id,object_id) FROM object_references WHERE vault_id=? ORDER BY revision_id,object_id"
    );
    let blob_object_rows = ordered_rows!(
        "SELECT json_array(vault_id,object_id,hex(bytes),size,sha256,created_at,gc_after) FROM blob_objects WHERE vault_id=? ORDER BY object_id"
    );
    let upload_rows = sqlx::query(
            "SELECT upload_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at FROM uploads WHERE vault_id=? ORDER BY upload_id",
        )
        .bind(vault_id)
        .fetch_all(&state.db)
        .await
        .unwrap()
        .into_iter()
        .map(|row| {
            json!({
                "upload_id": row.get::<String, _>("upload_id"),
                "user_id": row.get::<String, _>("user_id"),
                "object_id": row.get::<String, _>("object_id"),
                "expected_size": row.get::<i64, _>("expected_size"),
                "expected_sha256": row.get::<String, _>("expected_sha256"),
                "chunk_size": row.get::<i64, _>("chunk_size"),
                "state": row.get::<String, _>("state"),
                "expires_at": row.get::<String, _>("expires_at"),
                "created_at": row.get::<String, _>("created_at"),
            })
        })
        .collect::<Vec<_>>();
    let upload_chunk_rows = sqlx::query(
            "SELECT c.upload_id,c.chunk_index,c.bytes,c.sha256 FROM upload_chunks c JOIN uploads u ON u.upload_id=c.upload_id WHERE u.vault_id=? ORDER BY c.upload_id,c.chunk_index",
        )
        .bind(vault_id)
        .fetch_all(&state.db)
        .await
        .unwrap()
        .into_iter()
        .map(|row| {
            json!({
                "upload_id": row.get::<String, _>("upload_id"),
                "chunk_index": row.get::<i64, _>("chunk_index"),
                "bytes": row.get::<Vec<u8>, _>("bytes"),
                "sha256": row.get::<String, _>("sha256"),
            })
        })
        .collect::<Vec<_>>();
    let conflict_rows = sqlx::query(
            "SELECT conflict_id,record_id,base_revision_id,envelope,digest,device_id,created_at,resolved_revision_id,conflict_seq FROM conflicts WHERE vault_id=? ORDER BY conflict_seq,conflict_id",
        )
        .bind(vault_id)
        .fetch_all(&state.db)
        .await
        .unwrap()
        .into_iter()
        .map(|row| {
            json!({
                "conflict_id": row.get::<String, _>("conflict_id"),
                "record_id": row.get::<String, _>("record_id"),
                "base_revision_id": row.get::<Option<String>, _>("base_revision_id"),
                "envelope": row.get::<String, _>("envelope"),
                "digest": row.get::<String, _>("digest"),
                "device_id": row.get::<String, _>("device_id"),
                "created_at": row.get::<String, _>("created_at"),
                "resolved_revision_id": row.get::<Option<String>, _>("resolved_revision_id"),
                "conflict_seq": row.get::<i64, _>("conflict_seq"),
            })
        })
        .collect::<Vec<_>>();
    json!({
        "op_receipts": row.get::<i64, _>("op_receipts"),
        "batch_receipts": row.get::<i64, _>("batch_receipts"),
        "record_heads": row.get::<i64, _>("record_heads"),
        "record_versions": row.get::<i64, _>("record_versions"),
        "change_events": row.get::<i64, _>("change_events"),
        "uploads": row.get::<i64, _>("uploads"),
        "upload_chunks": row.get::<i64, _>("upload_chunks"),
        "conflicts": row.get::<i64, _>("conflicts"),
        "last_committed_seq": row.get::<i64, _>("last_committed_seq"),
        "last_conflict_seq": row.get::<i64, _>("last_conflict_seq"),
        "active_epoch": row.get::<i64, _>("active_epoch"),
        "membership_version": row.get::<i64, _>("membership_version"),
        "op_receipt_rows": op_receipt_rows,
        "batch_receipt_rows": batch_receipt_rows,
        "head_rows": head_rows,
        "version_rows": version_rows,
        "event_rows": event_rows,
        "graveyard_rows": graveyard_rows,
        "object_reference_rows": object_reference_rows,
        "blob_object_rows": blob_object_rows,
        "upload_rows": upload_rows,
        "upload_chunk_rows": upload_chunk_rows,
        "conflict_rows": conflict_rows,
    })
}
