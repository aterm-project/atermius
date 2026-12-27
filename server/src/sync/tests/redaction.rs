use super::*;

#[tokio::test]
async fn sqlite_redaction_read_projections_sign_proofs_and_fail_closed_for_old_snapshots() {
    let (state, data_dir) = test_state("sqlite-redaction-read-side").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let record_id = Uuid::new_v4().to_string();
    let first_revision = Uuid::new_v4().to_string();
    let deleted_revision = Uuid::new_v4().to_string();
    let redaction_id = Uuid::new_v4().to_string();
    let conflict_id = Uuid::new_v4().to_string();
    let old_snapshot_id = Uuid::new_v4().to_string();
    let invalidated_snapshot_id = Uuid::new_v4().to_string();
    let token = format!("sqlite-redaction-read-{}", Uuid::new_v4());
    let created_at = now_rfc3339();
    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'reader','test-signing-key','test-encryption-key',?)")
            .bind(&device_id)
            .bind(&user_id)
            .bind(&created_at)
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
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(
        "INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,3,2)",
    )
    .bind(&vault_id)
    .execute(&state.db)
    .await
    .unwrap();

    sqlx::query("INSERT INTO record_graveyard(vault_id,record_id,deleted_revision,deleted_seq) VALUES(?,?,?,2)")
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .execute(&state.db)
            .await
            .unwrap();
    for (revision_id, operation, seq) in [
        (first_revision.as_str(), "create", 1_i64),
        (deleted_revision.as_str(), "delete", 2_i64),
    ] {
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,NULL,'{\"ciphertext\":\"must-not-leak\"}','digest',?,?,?,?)")
                .bind(&vault_id)
                .bind(&record_id)
                .bind(revision_id)
                .bind(seq)
                .bind(&device_id)
                .bind(operation)
                .bind(&created_at)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope) VALUES(?,?,? ,?,?,'{\"ciphertext\":\"must-not-leak\"}')")
                .bind(&vault_id)
                .bind(seq)
                .bind(operation)
                .bind(&record_id)
                .bind(revision_id)
                .execute(&state.db)
                .await
                .unwrap();
    }
    sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope) VALUES(?,3,'record_redacted',?,?,'null')")
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&redaction_id)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,base_revision_id,envelope,digest,device_id,created_at,resolved_revision_id,conflict_seq,resolution_seq,resolution_at) VALUES(?,?,?,?, '{\"ciphertext\":\"conflict-must-not-leak\"}','digest',?,?,?,1,2,?)")
            .bind(&conflict_id)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&first_revision)
            .bind(&device_id)
            .bind(&created_at)
            .bind(&deleted_revision)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO record_redactions(redaction_id,vault_id,record_id,deleted_revision_id,deleted_seq,redaction_seq,created_at) VALUES(?,?,?,?,2,3,?)")
            .bind(&redaction_id)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();

    let invalid_record_id = Uuid::new_v4().to_string();
    let invalid_revision_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO record_graveyard(vault_id,record_id,deleted_revision,deleted_seq) VALUES(?,?,?,3)")
            .bind(&vault_id)
            .bind(&invalid_record_id)
            .bind(&invalid_revision_id)
            .execute(&state.db)
            .await
            .unwrap();
    let invalid_redaction = sqlx::query("INSERT INTO record_redactions(redaction_id,vault_id,record_id,deleted_revision_id,deleted_seq,redaction_seq,created_at) VALUES(?,?,?,?,3,3,?)")
            .bind(Uuid::new_v4().to_string())
            .bind(&vault_id)
            .bind(&invalid_record_id)
            .bind(&invalid_revision_id)
            .bind(&created_at)
            .execute(&state.db)
            .await;
    assert!(
        invalid_redaction.is_err(),
        "redaction sequence must follow its deleted revision sequence"
    );

    // A snapshot captured before redaction is denied even if a writer
    // failed to persist the explicit invalidation timestamp.
    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,conflict_high_watermark,manifest_json,snapshot_item_count,snapshot_manifest_format,expires_at,created_at,server_generation) VALUES(?,?,?,2,2,'[]',1,'paged',?,?,?)")
            .bind(&old_snapshot_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created_at)
            .bind(&state.instance.generation)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("UPDATE snapshots SET manifest_json='not-json' WHERE snapshot_id=?")
        .bind(&old_snapshot_id)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO snapshot_items(snapshot_id,record_id,item_json) VALUES(?,?,?)")
            .bind(&old_snapshot_id)
            .bind(&record_id)
            .bind(json!({"kind":"head","record_id":record_id,"revision_id":deleted_revision,"envelope":{"ciphertext":"must-not-leak"}}).to_string())
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,conflict_high_watermark,manifest_json,snapshot_item_count,snapshot_manifest_format,expires_at,created_at,server_generation,redacted_at) VALUES(?,?,?,3,2,'[]',0,'inline',?,?,?,?)")
            .bind(&invalidated_snapshot_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created_at)
            .bind(&state.instance.generation)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();

    let capable_user = crate::auth::AuthUser {
        user_id: user_id.clone(),
        device_id: device_id.clone(),
        session_id: session_id.clone(),
        access_hash: crate::sha256_hex(token.as_bytes()),
        declares_record_schema2: false,
        declares_sync_redaction_v1: true,
    };
    let old_snapshot_error = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: capable_user.clone(),
            snapshot_id: old_snapshot_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page: Some(crate::sync_repository::SnapshotPageRequest {
                limit: 10,
                page_cursor: None,
            }),
        })
        .await
        .unwrap_err();
    assert_eq!(old_snapshot_error.status, StatusCode::GONE);
    assert_eq!(old_snapshot_error.body.code, "SNAPSHOT_REDACTED");
    let old_history_error = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: old_snapshot_id,
            kind: HistoryKind::Revisions,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap_err();
    assert_eq!(old_history_error.status, StatusCode::GONE);
    assert_eq!(old_history_error.body.code, "SNAPSHOT_REDACTED");
    let invalidated_snapshot_error = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: capable_user.clone(),
            snapshot_id: invalidated_snapshot_id,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page: None,
        })
        .await
        .unwrap_err();
    assert_eq!(invalidated_snapshot_error.status, StatusCode::GONE);
    assert_eq!(invalidated_snapshot_error.body.code, "SNAPSHOT_REDACTED");

    let created_snapshot = state
        .sync_repository
        .create_snapshot(crate::sync_repository::CreateSnapshotCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    let snapshot_id = created_snapshot["snapshot_id"].as_str().unwrap().to_owned();
    let snapshot = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: capable_user.clone(),
            snapshot_id: snapshot_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page: None,
        })
        .await
        .unwrap();
    assert_eq!(snapshot["manifest"].as_array().unwrap().len(), 1);
    let graveyard = &snapshot["manifest"][0];
    assert_eq!(graveyard["kind"], "graveyard");
    assert_eq!(graveyard["record_id"], record_id);
    assert_eq!(graveyard["deleted_revision_id"], deleted_revision);
    assert_eq!(graveyard["deleted_seq"], "2");
    let proof = graveyard["redaction"].clone();
    assert_eq!(proof["redaction_id"], redaction_id);
    assert_redaction_proof_signature(&proof);

    let changes = state
        .sync_repository
        .read_changes_page(crate::sync_repository::ChangesPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            raw_cursor: None,
            limit: 10,
            cursor_key: *state.cursor_key,
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap();
    let events = changes["events"].as_array().unwrap();
    assert_eq!(events.len(), 3);
    for (index, event) in events.iter().enumerate() {
        assert_eq!(event["commit_seq"], (index + 1).to_string());
        assert_eq!(event["event_type"], "record_redacted");
        assert_eq!(event["record_id"], record_id);
        assert_eq!(event.as_object().unwrap().len(), 4);
        assert!(event.get("envelope").is_none());
        assert!(event.get("revision_id").is_none());
        assert_eq!(event["redaction"], proof);
    }

    let feed = state
        .sync_repository
        .read_conflict_changes_page(crate::sync_repository::ConflictChangesPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            after_seq: 0,
            after_seq_wire: "0".to_owned(),
            limit: 10,
            server_generation: None,
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap();
    let feed_events = feed["events"].as_array().unwrap();
    assert_eq!(feed_events.len(), 2);
    for (index, event) in feed_events.iter().enumerate() {
        assert_eq!(event["seq"], (index + 1).to_string());
        assert_eq!(event["type"], "redacted");
        assert_eq!(event["conflict_id"], conflict_id);
        assert_eq!(event["record_id"], record_id);
        assert_eq!(event.as_object().unwrap().len(), 5);
        assert!(event.get("envelope").is_none());
        assert!(event.get("resolved_revision_id").is_none());
        assert_eq!(event["redaction"], proof);
    }

    let revisions = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: snapshot_id.clone(),
            kind: HistoryKind::Revisions,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    for (index, revision) in revisions["revisions"]
        .as_array()
        .unwrap()
        .iter()
        .enumerate()
    {
        assert_eq!(revision["commit_seq"], (index + 1).to_string());
        assert_eq!(revision["operation"], "redacted");
        assert_eq!(revision["envelope"], Value::Null);
        assert_eq!(revision["restore_until"], Value::Null);
        assert_eq!(revision.as_object().unwrap().len(), 10);
        assert_eq!(revision["redaction"], proof);
    }

    let conflicts = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: snapshot_id.clone(),
            kind: HistoryKind::Conflicts,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    let conflict = &conflicts["conflicts"][0];
    assert_eq!(conflict["resolved_revision_id"], Value::Null);
    assert_eq!(conflict["envelope"], Value::Null);
    assert_eq!(conflict["redaction"], proof);
    assert_eq!(conflict.as_object().unwrap().len(), 9);

    let direct_revision_error = state
        .sync_repository
        .read_revision(crate::sync_repository::ReadRevisionCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            revision_id: first_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(direct_revision_error.status, StatusCode::GONE);
    assert_eq!(direct_revision_error.body.code, "RECORD_REDACTED");
    assert_eq!(
        direct_revision_error.body.details.unwrap()["redaction"],
        proof
    );

    let retained_mapping: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM record_redacted_revisions WHERE vault_id=? AND record_id=? AND revision_id=?",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .bind(&first_revision)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(retained_mapping, 1);
    sqlx::query("DELETE FROM record_versions WHERE vault_id=? AND record_id=? AND revision_id=?")
        .bind(&vault_id)
        .bind(&record_id)
        .bind(&first_revision)
        .execute(&state.db)
        .await
        .unwrap();
    let payloadless_revision_error = state
        .sync_repository
        .read_revision(crate::sync_repository::ReadRevisionCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            revision_id: first_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(payloadless_revision_error.status, StatusCode::GONE);
    assert_eq!(payloadless_revision_error.body.code, "RECORD_REDACTED");
    assert_eq!(
        payloadless_revision_error.body.details.unwrap()["redaction"],
        proof
    );

    // Legacy storage permits a live record and a scrubbed record to have
    // the same revision ID. The durable index must take precedence over
    // returning the other record's still-present envelope.
    let live_duplicate_record_id = Uuid::new_v4().to_string();
    let live_duplicate_envelope = "{\"ciphertext\":\"live-duplicate-must-not-leak\"}";
    sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,NULL,?,'digest',4,?,'create',?)")
            .bind(&vault_id)
            .bind(&live_duplicate_record_id)
            .bind(&first_revision)
            .bind(live_duplicate_envelope)
            .bind(&device_id)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();
    let ambiguous_redacted_revision_error = state
        .sync_repository
        .read_revision(crate::sync_repository::ReadRevisionCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            revision_id: first_revision,
        })
        .await
        .unwrap_err();
    assert_eq!(
        ambiguous_redacted_revision_error.status,
        StatusCode::INTERNAL_SERVER_ERROR
    );
    assert_eq!(ambiguous_redacted_revision_error.body.code, "INTERNAL");
    assert!(
        !ambiguous_redacted_revision_error
            .body
            .message
            .contains("live-duplicate-must-not-leak")
    );

    // Replays and all sync payload writes are rejected after redaction,
    // but the Vault-wide marker remains the first compatibility gate.
    let make_redacted_operation = |operation: &str| super::VerifiedOperation {
        record_id: record_id.clone(),
        revision_id: Uuid::new_v4().to_string(),
        op_id: Uuid::new_v4().to_string(),
        record_schema: 1,
        device_seq: "7".to_owned(),
        key_epoch: 1,
        membership_version: 1,
        operation: operation.to_owned(),
        base: (operation == "restore").then(|| deleted_revision.clone()),
        object_refs: Vec::new(),
        env: Envelope {
            header: json!({}),
            nonce: String::new(),
            ciphertext: String::new(),
            signature: String::new(),
        },
    };
    let replay_batch_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO batch_receipts(vault_id,device_id,batch_id,request_digest,response_json) VALUES(?,?,?,'redacted-replay','{\"results\":[]}')")
            .bind(&vault_id)
            .bind(&device_id)
            .bind(&replay_batch_id)
            .execute(&state.db)
            .await
            .unwrap();
    let markerless_push = state
        .sync_repository
        .commit_batch(crate::sync_repository::PushCommit {
            user: crate::auth::AuthUser {
                declares_sync_redaction_v1: false,
                ..capable_user.clone()
            },
            vault_id: vault_id.clone(),
            device_id: device_id.clone(),
            batch_id: replay_batch_id.clone(),
            request_digest: "redacted-replay".to_owned(),
            operations: vec![make_redacted_operation("create")],
            restore_retention_days: 30,
            default_record_history_limit: crate::sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
            object_gc_grace_seconds: 7 * 24 * 60 * 60,
        })
        .await
        .unwrap_err();
    assert_eq!(markerless_push.status, StatusCode::UPGRADE_REQUIRED);
    let markerless_push_create_error = state
        .sync_repository
        .commit_batch(crate::sync_repository::PushCommit {
            user: crate::auth::AuthUser {
                declares_sync_redaction_v1: false,
                ..capable_user.clone()
            },
            vault_id: vault_id.clone(),
            device_id: device_id.clone(),
            batch_id: Uuid::new_v4().to_string(),
            request_digest: "markerless-create".to_owned(),
            operations: vec![make_redacted_operation("create")],
            restore_retention_days: 30,
            default_record_history_limit: crate::sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
            object_gc_grace_seconds: 7 * 24 * 60 * 60,
        })
        .await
        .unwrap_err();
    assert_eq!(
        markerless_push_create_error.status,
        StatusCode::UPGRADE_REQUIRED
    );
    let capable_push_replay_error = state
        .sync_repository
        .commit_batch(crate::sync_repository::PushCommit {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            device_id: device_id.clone(),
            batch_id: replay_batch_id,
            request_digest: "redacted-replay".to_owned(),
            operations: vec![make_redacted_operation("create")],
            restore_retention_days: 30,
            default_record_history_limit: crate::sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
            object_gc_grace_seconds: 7 * 24 * 60 * 60,
        })
        .await
        .unwrap_err();
    assert_eq!(capable_push_replay_error.status, StatusCode::CONFLICT);
    assert_eq!(capable_push_replay_error.body.code, "RECORD_REDACTED");
    let capable_restore_error = state
        .sync_repository
        .commit_batch(crate::sync_repository::PushCommit {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            device_id: device_id.clone(),
            batch_id: Uuid::new_v4().to_string(),
            request_digest: "redacted-restore".to_owned(),
            operations: vec![make_redacted_operation("restore")],
            restore_retention_days: 30,
            default_record_history_limit: crate::sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
            object_gc_grace_seconds: 7 * 24 * 60 * 60,
        })
        .await
        .unwrap_err();
    assert_eq!(capable_restore_error.status, StatusCode::CONFLICT);
    assert_eq!(capable_restore_error.body.code, "RECORD_REDACTED");

    let replay_conflict_op = "redacted-conflict-op";
    sqlx::query("UPDATE conflicts SET op_id=?,digest='redacted-conflict-digest',device_id=? WHERE conflict_id=?")
            .bind(replay_conflict_op)
            .bind(&device_id)
            .bind(&conflict_id)
            .execute(&state.db)
            .await
            .unwrap();
    let make_redacted_conflict = |user| crate::sync_repository::CreateConflictCommand {
        user,
        vault_id: vault_id.clone(),
        device_id: device_id.clone(),
        conflict_id: Uuid::new_v4().to_string(),
        request_digest: "redacted-conflict-digest".to_owned(),
        envelope_json: "{\"ciphertext\":\"must-not-store\"}".to_owned(),
        operation: make_redacted_operation("create"),
    };
    let markerless_conflict_error = state
        .sync_repository
        .create_conflict(make_redacted_conflict(crate::auth::AuthUser {
            declares_sync_redaction_v1: false,
            ..capable_user.clone()
        }))
        .await
        .unwrap_err();
    assert_eq!(
        markerless_conflict_error.status,
        StatusCode::UPGRADE_REQUIRED
    );
    let conflict_replay_error = state
        .sync_repository
        .create_conflict(make_redacted_conflict(capable_user.clone()))
        .await
        .unwrap_err();
    assert_eq!(conflict_replay_error.status, StatusCode::CONFLICT);
    assert_eq!(conflict_replay_error.body.code, "RECORD_REDACTED");

    let markerless_resolve_error = state
        .sync_repository
        .resolve_conflict(crate::sync_repository::ResolveConflictCommand {
            user: crate::auth::AuthUser {
                declares_sync_redaction_v1: false,
                ..capable_user.clone()
            },
            vault_id: vault_id.clone(),
            conflict_id: conflict_id.clone(),
            resolved_revision_id: deleted_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(
        markerless_resolve_error.status,
        StatusCode::UPGRADE_REQUIRED
    );
    let resolve_replay_error = state
        .sync_repository
        .resolve_conflict(crate::sync_repository::ResolveConflictCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            conflict_id: conflict_id.clone(),
            resolved_revision_id: deleted_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(resolve_replay_error.status, StatusCode::CONFLICT);
    assert_eq!(resolve_replay_error.body.code, "RECORD_REDACTED");
    let unchanged_counters: (i64, i64) = sqlx::query_as(
        "SELECT last_committed_seq,last_conflict_seq FROM vault_counters WHERE vault_id=?",
    )
    .bind(&vault_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(unchanged_counters, (3, 2));
    let conflicts_after_redacted_writes: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM conflicts WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(conflicts_after_redacted_writes, 1);

    let legacy_user = crate::auth::AuthUser {
        declares_sync_redaction_v1: false,
        ..capable_user.clone()
    };
    let legacy_error = state
        .sync_repository
        .read_changes_page(crate::sync_repository::ChangesPageCommand {
            user: legacy_user,
            vault_id: vault_id.clone(),
            raw_cursor: None,
            limit: 10,
            cursor_key: *state.cursor_key,
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap_err();
    assert_eq!(legacy_error.status, StatusCode::UPGRADE_REQUIRED);
    assert_eq!(
        legacy_error.body.code,
        "CLIENT_REDACTION_CAPABILITY_REQUIRED"
    );

    let mut legacy_user = capable_user.clone();
    legacy_user.declares_sync_redaction_v1 = false;
    let conflicts_before: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM conflicts WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let create_conflict_error = state
        .sync_repository
        .create_conflict(crate::sync_repository::CreateConflictCommand {
            user: legacy_user.clone(),
            vault_id: vault_id.clone(),
            device_id: device_id.clone(),
            conflict_id: Uuid::new_v4().to_string(),
            request_digest: "digest-new-conflict".to_owned(),
            envelope_json: "{}".to_owned(),
            operation: super::VerifiedOperation {
                record_id: Uuid::new_v4().to_string(),
                revision_id: Uuid::new_v4().to_string(),
                op_id: Uuid::new_v4().to_string(),
                record_schema: 1,
                device_seq: "1".to_owned(),
                key_epoch: 1,
                membership_version: 1,
                operation: "create".to_owned(),
                base: None,
                object_refs: Vec::new(),
                env: Envelope {
                    header: json!({}),
                    nonce: String::new(),
                    ciphertext: String::new(),
                    signature: String::new(),
                },
            },
        })
        .await
        .unwrap_err();
    assert_eq!(create_conflict_error.status, StatusCode::UPGRADE_REQUIRED);
    let resolve_conflict_error = state
        .sync_repository
        .resolve_conflict(crate::sync_repository::ResolveConflictCommand {
            user: legacy_user.clone(),
            vault_id: vault_id.clone(),
            conflict_id: conflict_id.clone(),
            resolved_revision_id: deleted_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(resolve_conflict_error.status, StatusCode::UPGRADE_REQUIRED);
    let conflicts_after: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM conflicts WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(conflicts_after, conflicts_before);

    let app = Router::new()
        .route(
            "/api/v1/vaults/{vault_id}/changes",
            axum::routing::get(super::changes),
        )
        .with_state(state.clone());
    let http_error = app
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/vaults/{vault_id}/changes"))
                .header(AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(http_error.status(), StatusCode::UPGRADE_REQUIRED);
    let http_error_body: Value = serde_json::from_slice(
        &http_body_util::BodyExt::collect(http_error.into_body())
            .await
            .unwrap()
            .to_bytes(),
    )
    .unwrap();
    assert_eq!(
        http_error_body["error"]["code"],
        "CLIENT_REDACTION_CAPABILITY_REQUIRED"
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
