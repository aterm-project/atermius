use super::*;

#[tokio::test]
async fn snapshot_manifest_contains_exact_committed_head_sequence() {
    let (state, data_dir) = test_state("snapshot-head-commit-seq").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let device = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = "a".repeat(64);
    let created = now_rfc3339();
    insert_user_and_vault(&state, &user, &vault).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq) VALUES(?,12)")
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?, 'test','signing','encryption',?)")
            .bind(&device)
            .bind(&user)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?, ?,?)")
            .bind(&session_id)
            .bind(&user)
            .bind(&device)
            .bind(Uuid::new_v4().to_string())
            .bind(crate::sha256_hex(token.as_bytes()))
            .bind(crate::sha256_hex(Uuid::new_v4().to_string().as_bytes()))
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind((chrono::Utc::now() + chrono::Duration::days(1)).to_rfc3339())
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();

    let record_id = Uuid::new_v4().to_string();
    let revision_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,'{\"ciphertext\":true}','digest',7,?,'create',?)")
            .bind(&vault)
            .bind(&record_id)
            .bind(&revision_id)
            .bind(&device)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,7)")
            .bind(&vault)
            .bind(&record_id)
            .bind(&revision_id)
            .execute(&state.db)
            .await
            .unwrap();

    let mut headers = HeaderMap::new();
    headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
    let created_snapshot =
        create_snapshot(State(state.clone()), headers.clone(), Path(vault.clone()))
            .await
            .unwrap()
            .0;
    let snapshot_id = created_snapshot["snapshot_id"].as_str().unwrap();
    let stored: (String, String, i64) = sqlx::query_as(
            "SELECT manifest_json,snapshot_manifest_format,snapshot_item_count FROM snapshots WHERE snapshot_id=?",
        )
        .bind(snapshot_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(stored, ("[]".into(), "paged".into(), 1));
    let snapshot = get_snapshot(
        State(state.clone()),
        headers.clone(),
        Path(snapshot_id.to_owned()),
        Query(SnapshotQuery {
            limit: None,
            page_cursor: None,
        }),
    )
    .await
    .unwrap()
    .0;
    assert_eq!(snapshot["high_watermark"], "12");
    assert_eq!(snapshot["manifest"][0]["record_id"], record_id);
    assert_eq!(snapshot["manifest"][0]["revision_id"], revision_id);
    assert_eq!(snapshot["manifest"][0]["commit_seq"], "7");

    // A multi-item manifest above the legacy full-response bound remains
    // bootstrappable through independently bounded, immutable pages.
    let page_envelope = json!({
        "ciphertext": "x".repeat(
            MAX_SYNC_SNAPSHOT_RESPONSE_BYTES / 2 + SYNC_SNAPSHOT_METADATA_RESERVE_BYTES,
        ),
    })
    .to_string();
    for (record_id, revision_id, sequence) in [
        ("large-page-a", "large-page-rev-a", 8i64),
        ("large-page-b", "large-page-rev-b", 10i64),
    ] {
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,?,?,?,?,'create',?)")
                .bind(&vault)
                .bind(record_id)
                .bind(revision_id)
                .bind(&page_envelope)
                .bind(crate::sha256_hex(page_envelope.as_bytes()))
                .bind(sequence)
                .bind(&device)
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,?)")
                .bind(&vault)
                .bind(record_id)
                .bind(revision_id)
                .bind(sequence)
                .execute(&state.db)
                .await
                .unwrap();
    }
    let paged_snapshot =
        create_snapshot(State(state.clone()), headers.clone(), Path(vault.clone()))
            .await
            .unwrap()
            .0;
    let paged_snapshot_id = paged_snapshot["snapshot_id"].as_str().unwrap();
    let stored_item_count: i64 =
        sqlx::query_scalar("SELECT snapshot_item_count FROM snapshots WHERE snapshot_id=?")
            .bind(paged_snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(stored_item_count, 3);
    let full_read = get_snapshot(
        State(state.clone()),
        headers.clone(),
        Path(paged_snapshot_id.to_owned()),
        Query(SnapshotQuery {
            limit: None,
            page_cursor: None,
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(full_read.status, StatusCode::PAYLOAD_TOO_LARGE);

    let mut page_cursor = None;
    let mut paged_records = Vec::new();
    for page_index in 0..3 {
        let page = get_snapshot(
            State(state.clone()),
            headers.clone(),
            Path(paged_snapshot_id.to_owned()),
            Query(SnapshotQuery {
                limit: Some("1".to_owned()),
                page_cursor: page_cursor.clone(),
            }),
        )
        .await
        .unwrap()
        .0;
        let body_bytes = serde_json::to_vec(&page).unwrap().len();
        assert!(body_bytes <= MAX_SYNC_SNAPSHOT_RESPONSE_BYTES);
        assert_eq!(
            page["server_generation"].as_str(),
            Some(state.instance.generation.as_str())
        );
        assert_eq!(page["manifest"].as_array().unwrap().len(), 1);
        paged_records.push(
            page["manifest"][0]["record_id"]
                .as_str()
                .unwrap()
                .to_owned(),
        );
        let has_more = page["has_more"].as_bool().unwrap();
        assert_eq!(has_more, page_index < 2);
        let next_page_cursor = page["next_page_cursor"].as_str().map(str::to_owned);
        if page_index == 0 {
            let token = next_page_cursor.as_deref().unwrap();
            let tampered = get_snapshot(
                State(state.clone()),
                headers.clone(),
                Path(paged_snapshot_id.to_owned()),
                Query(SnapshotQuery {
                    limit: Some("1".to_owned()),
                    page_cursor: Some(format!("{token}x")),
                }),
            )
            .await
            .unwrap_err();
            assert_eq!(tampered.body.code, "INVALID_CURSOR");
            let wrong_snapshot = get_snapshot(
                State(state.clone()),
                headers.clone(),
                Path(snapshot_id.to_owned()),
                Query(SnapshotQuery {
                    limit: Some("1".to_owned()),
                    page_cursor: Some(token.to_owned()),
                }),
            )
            .await
            .unwrap_err();
            assert_eq!(wrong_snapshot.body.code, "INVALID_CURSOR");
        }
        page_cursor = next_page_cursor;
        if has_more {
            assert!(page_cursor.is_some());
        } else {
            assert_eq!(page["next_page_cursor"], Value::Null);
        }
    }
    assert_eq!(paged_records.len(), 3);
    assert_ne!(paged_records[0], paged_records[1]);
    assert_ne!(paged_records[1], paged_records[2]);
    assert_ne!(paged_records[0], paged_records[2]);

    // Paged reads trust the immutable snapshot count until the terminal
    // page, then perform one integrity check rather than rescanning all
    // items on every page. A corrupt item set must therefore fail closed
    // before the client can complete its traversal.
    sqlx::query(
        "DELETE FROM snapshot_items WHERE snapshot_id=? AND record_id=(\
                SELECT MAX(record_id) FROM snapshot_items WHERE snapshot_id=?\
            )",
    )
    .bind(paged_snapshot_id)
    .bind(paged_snapshot_id)
    .execute(&state.db)
    .await
    .unwrap();
    let integrity_first = get_snapshot(
        State(state.clone()),
        headers.clone(),
        Path(paged_snapshot_id.to_owned()),
        Query(SnapshotQuery {
            limit: Some("1".to_owned()),
            page_cursor: None,
        }),
    )
    .await
    .unwrap()
    .0;
    assert_eq!(integrity_first["item_count"], 3);
    assert_eq!(integrity_first["has_more"], true);
    let integrity_terminal = get_snapshot(
        State(state.clone()),
        headers.clone(),
        Path(paged_snapshot_id.to_owned()),
        Query(SnapshotQuery {
            limit: Some("1".to_owned()),
            page_cursor: Some(
                integrity_first["next_page_cursor"]
                    .as_str()
                    .unwrap()
                    .to_owned(),
            ),
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(integrity_terminal.status, StatusCode::INTERNAL_SERVER_ERROR);

    // Snapshot reads retain the full-manifest API, with a hard serialized
    // response cap. A single oversized item cannot fit even one page.
    let large_record_id = Uuid::new_v4().to_string();
    let large_revision_id = Uuid::new_v4().to_string();
    let large_envelope = json!({
        "ciphertext": "x".repeat(MAX_SYNC_SNAPSHOT_RESPONSE_BYTES),
    })
    .to_string();
    sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,?,?,9,?,'create',?)")
            .bind(&vault)
            .bind(&large_record_id)
            .bind(&large_revision_id)
            .bind(&large_envelope)
            .bind(crate::sha256_hex(large_envelope.as_bytes()))
            .bind(&device)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,9)")
            .bind(&vault)
            .bind(&large_record_id)
            .bind(&large_revision_id)
            .execute(&state.db)
            .await
            .unwrap();
    let oversized_snapshot =
        create_snapshot(State(state.clone()), headers.clone(), Path(vault.clone()))
            .await
            .unwrap_err();
    assert_eq!(oversized_snapshot.status, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(oversized_snapshot.body.code, "PAYLOAD_TOO_LARGE");
    assert_eq!(
        oversized_snapshot.body.details.as_ref().unwrap()["max_response_bytes"],
        MAX_SYNC_SNAPSHOT_RESPONSE_BYTES
    );
    assert_eq!(
        oversized_snapshot.body.details.as_ref().unwrap()["recovery"],
        "contact_server_operator"
    );
    let snapshot_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM snapshots WHERE vault_id=?")
        .bind(&vault)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(snapshot_count, 2, "oversized snapshot is not persisted");
    let oversized_stored_item = json!({
        "kind": "head",
        "record_id": record_id,
        "revision_id": revision_id,
        "commit_seq": "7",
        "deleted": false,
        "envelope": {"ciphertext": "x".repeat(MAX_SYNC_SNAPSHOT_RESPONSE_BYTES)},
    })
    .to_string();
    sqlx::query("UPDATE snapshot_items SET item_json=? WHERE snapshot_id=? AND record_id=?")
        .bind(oversized_stored_item)
        .bind(snapshot_id)
        .bind(&record_id)
        .execute(&state.db)
        .await
        .unwrap();
    let oversized_snapshot_read = get_snapshot(
        State(state.clone()),
        headers.clone(),
        Path(snapshot_id.to_owned()),
        Query(SnapshotQuery {
            limit: None,
            page_cursor: None,
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(
        oversized_snapshot_read.status,
        StatusCode::PAYLOAD_TOO_LARGE
    );
    sqlx::query("UPDATE snapshots SET expires_at=? WHERE snapshot_id=?")
        .bind("2000-01-01T00:00:00Z")
        .bind(paged_snapshot_id)
        .execute(&state.db)
        .await
        .unwrap();
    compact_expired_history(&state).await.unwrap();
    let retained_snapshot: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM snapshots WHERE snapshot_id=?")
            .bind(paged_snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let retained_items: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM snapshot_items WHERE snapshot_id=?")
            .bind(paged_snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(retained_snapshot, 1, "expired metadata stays for 410");
    assert_eq!(retained_items, 0, "expiry removes stored encrypted pages");
    sqlx::query("DELETE FROM record_heads WHERE vault_id=? AND record_id=?")
        .bind(&vault)
        .bind(&large_record_id)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("DELETE FROM record_versions WHERE vault_id=? AND record_id=?")
        .bind(&vault)
        .bind(&large_record_id)
        .execute(&state.db)
        .await
        .unwrap();

    sqlx::query("UPDATE record_heads SET commit_seq=8 WHERE vault_id=? AND record_id=?")
        .bind(&vault)
        .bind(&record_id)
        .execute(&state.db)
        .await
        .unwrap();
    let error = create_snapshot(State(state.clone()), headers.clone(), Path(vault.clone()))
        .await
        .unwrap_err();
    assert_eq!(error.status, axum::http::StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(error.body.code, "INTERNAL");

    sqlx::query("UPDATE record_versions SET commit_seq=0 WHERE vault_id=? AND record_id=?")
        .bind(&vault)
        .bind(&record_id)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("UPDATE record_heads SET commit_seq=0 WHERE vault_id=? AND record_id=?")
        .bind(&vault)
        .bind(&record_id)
        .execute(&state.db)
        .await
        .unwrap();
    let error = create_snapshot(State(state.clone()), headers, Path(vault))
        .await
        .unwrap_err();
    assert_eq!(error.status, axum::http::StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(error.body.code, "INTERNAL");

    state.db.close().await;
    let _ = std::fs::remove_dir_all(data_dir);
}

#[tokio::test]
async fn an_unchanged_vault_keeps_its_snapshot() {
    let (state, data_dir) = test_state("snapshot-reuse").await;
    let created = now_rfc3339();
    let vault = Uuid::new_v4().to_string();
    let mut callers = Vec::new();
    for (role, token) in [("owner", "a".repeat(64)), ("viewer", "b".repeat(64))] {
        let user = Uuid::new_v4().to_string();
        let device = Uuid::new_v4().to_string();
        if role == "owner" {
            insert_user_and_vault(&state, &user, &vault).await;
        } else {
            insert_user_and_vault(&state, &user, &Uuid::new_v4().to_string()).await;
        }
        sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,?,'active',?)")
                .bind(&vault)
                .bind(&user)
                .bind(role)
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?, 'test','signing','encryption',?)")
                .bind(&device)
                .bind(&user)
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?, ?,?)")
                .bind(Uuid::new_v4().to_string())
                .bind(&user)
                .bind(&device)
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
        callers.push((device, headers));
    }
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq) VALUES(?,0)")
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();
    let commit = async |sequence: i64, envelope: &str| {
        let record = Uuid::new_v4().to_string();
        let revision = Uuid::new_v4().to_string();
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,?,'digest',?,?,'create',?)")
                .bind(&vault)
                .bind(&record)
                .bind(&revision)
                .bind(envelope)
                .bind(sequence)
                .bind(&callers[0].0)
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,?)")
                .bind(&vault)
                .bind(&record)
                .bind(&revision)
                .bind(sequence)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("UPDATE vault_counters SET last_committed_seq=? WHERE vault_id=?")
            .bind(sequence)
            .bind(&vault)
            .execute(&state.db)
            .await
            .unwrap();
    };
    let snapshot = async |caller: usize| {
        create_snapshot(
            State(state.clone()),
            callers[caller].1.clone(),
            Path(vault.clone()),
        )
        .await
        .map(|response| response.0)
    };

    commit(1, "{\"ciphertext\":true}").await;
    let first = snapshot(0).await.unwrap();
    assert_eq!(snapshot(0).await.unwrap(), first);
    // Deleting an account takes its snapshots along.
    let theirs = snapshot(1).await.unwrap();
    assert_ne!(theirs["snapshot_id"], first["snapshot_id"]);

    // A new conflict moves a watermark clients read history by.
    sqlx::query("UPDATE vault_counters SET last_conflict_seq=1 WHERE vault_id=?")
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();
    let conflicted = snapshot(0).await.unwrap();
    assert_ne!(conflicted["snapshot_id"], first["snapshot_id"]);
    assert_eq!(conflicted["conflict_high_watermark"], "1");

    commit(2, "{\"ciphertext\":true}").await;
    let changed = snapshot(0).await.unwrap();
    assert_ne!(changed["snapshot_id"], conflicted["snapshot_id"]);
    assert_eq!(changed["item_count"], 2);
    assert_eq!(changed["high_watermark"], "2");

    // One that expires soon could run out while it is read.
    sqlx::query("UPDATE snapshots SET expires_at=? WHERE snapshot_id=?")
        .bind((chrono::Utc::now() + chrono::Duration::hours(11)).to_rfc3339())
        .bind(changed["snapshot_id"].as_str())
        .execute(&state.db)
        .await
        .unwrap();
    let renewed = snapshot(0).await.unwrap();
    assert_ne!(renewed["snapshot_id"], changed["snapshot_id"]);
    assert_eq!(snapshot(0).await.unwrap(), renewed);
    sqlx::query("UPDATE snapshots SET redacted_at=? WHERE snapshot_id=?")
        .bind(&created)
        .bind(renewed["snapshot_id"].as_str())
        .execute(&state.db)
        .await
        .unwrap();
    assert_ne!(
        snapshot(0).await.unwrap()["snapshot_id"],
        renewed["snapshot_id"]
    );

    // A client that can't read the Vault is still told so.
    commit(3, "{\"header\":{\"record_schema\":2}}").await;
    assert_eq!(
        snapshot(0).await.unwrap_err().body.code,
        "VAULT_CLIENT_CAPABILITY_REQUIRED"
    );
    let mut newer = callers[0].1.clone();
    newer.insert("x-atermius-capability-marker", "v2".parse().unwrap());
    let readable = create_snapshot(State(state.clone()), newer, Path(vault.clone()))
        .await
        .unwrap()
        .0;
    assert_eq!(readable["item_count"], 3);
    assert_eq!(
        snapshot(0).await.unwrap_err().body.code,
        "VAULT_CLIENT_CAPABILITY_REQUIRED"
    );

    state.db.close().await;
    let _ = std::fs::remove_dir_all(data_dir);
}
