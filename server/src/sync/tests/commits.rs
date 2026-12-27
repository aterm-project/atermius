use super::*;

#[tokio::test]
async fn real_push_audits_only_new_commits_and_rolls_back_with_audit_failure() {
    let (state, data_dir) = test_state("push-audit-transaction").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = format!("push-audit-{}", Uuid::new_v4());
    let signing_key = SigningKey::from_bytes(&[54_u8; 32]);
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
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?, 'test',?,?,?)")
            .bind(&device_id)
            .bind(&user_id)
            .bind(URL_SAFE_NO_PAD.encode(signing_key.verifying_key().as_bytes()))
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

    // A second active member device receives durable generic sync hints.
    let recipient_device_id = Uuid::new_v4().to_string();
    let recipient_endpoint_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'notification-recipient','recipient-signing','recipient-encryption',?)")
            .bind(&recipient_device_id)
            .bind(&user_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO notification_push_endpoints(endpoint_id,device_id,user_id,provider,token_hash,token_envelope,created_at,updated_at) VALUES(?,?,?,'fcm_v1',?,?,?,?)")
            .bind(&recipient_endpoint_id)
            .bind(&recipient_device_id)
            .bind(&user_id)
            .bind("a".repeat(64))
            .bind(format!("npe1:{}", "opaque-test-envelope".repeat(8)))
            .bind(chrono::Utc::now().timestamp())
            .bind(chrono::Utc::now().timestamp())
            .execute(&state.db)
            .await
            .unwrap();

    let mut headers = HeaderMap::new();
    headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
    let first_body = signed_create_push(&state, &vault_id, &device_id, &signing_key);
    let first_request = serde_json::from_value(first_body.clone()).unwrap();
    let response = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        first_request,
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(response["results"][0]["already_committed"], false);
    let requested_after_first: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(requested_after_first, 1);

    let audit_page = crate::audit::list_audit(
        State(state.clone()),
        headers.clone(),
        Query(crate::audit::AuditQuery {
            cursor: None,
            limit: None,
            order: None,
        }),
    )
    .await
    .unwrap()
    .0;
    let events = audit_page["events"].as_array().unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["scope"], "vault");
    assert_eq!(events[0]["vault_id"], vault_id);
    assert_eq!(events[0]["actor_user_id"], user_id);
    assert_eq!(events[0]["actor_device_id"], device_id);
    assert_eq!(events[0]["action"], "vault.sync_batch_committed");
    assert_eq!(events[0]["resource_type"], "sync_batch");
    assert!(events[0]["resource_id"].is_null());
    assert_eq!(events[0]["result"], "success");
    assert_eq!(events[0]["source"], "api");
    let event_json = events[0].to_string();
    for forbidden in [
        "record_id",
        "op_id",
        "revision_id",
        "ciphertext",
        "operation_count",
    ] {
        assert!(!event_json.contains(forbidden));
    }

    let exact_retry = serde_json::from_value(first_body.clone()).unwrap();
    let retry = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        exact_retry,
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(retry["results"][0]["already_committed"], true);
    let requested_after_exact_retry: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(requested_after_exact_retry, 1);

    let mut operation_retry_body = first_body.clone();
    operation_retry_body["batch_id"] = json!(Uuid::new_v4().to_string());
    let operation_retry = serde_json::from_value(operation_retry_body).unwrap();
    let retry = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        operation_retry,
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(retry["results"][0]["already_committed"], true);
    let requested_after_operation_retry: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(requested_after_operation_retry, 1);

    let mut two_new_body =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "2");
    let second_new_operation =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "3");
    two_new_body["operations"]
        .as_array_mut()
        .unwrap()
        .push(second_new_operation["operations"][0].clone());
    let two_new_request = serde_json::from_value(two_new_body).unwrap();
    let two_new_response = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        two_new_request,
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(two_new_response["results"].as_array().unwrap().len(), 2);
    assert!(
        two_new_response["results"]
            .as_array()
            .unwrap()
            .iter()
            .all(|result| result["already_committed"] == false)
    );
    let requested_after_two_operations: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        requested_after_two_operations, 2,
        "one batch with two new records creates one coalesced hint"
    );
    let audit_count_after_two_new: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='vault.sync_batch_committed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        audit_count_after_two_new, 2,
        "a batch with two new operations gets exactly one event"
    );

    let mixed_new_operation =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "4");
    let mut mixed_body = mixed_new_operation;
    mixed_body["batch_id"] = json!(Uuid::new_v4().to_string());
    mixed_body["operations"] = json!([
        first_body["operations"][0].clone(),
        mixed_body["operations"][0].clone(),
    ]);
    let mixed = serde_json::from_value(mixed_body).unwrap();
    let mixed_response = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        mixed,
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(mixed_response["results"][0]["already_committed"], true);
    assert_eq!(mixed_response["results"][1]["already_committed"], false);
    let requested_after_mixed: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(requested_after_mixed, 3);
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='vault.sync_batch_committed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 3, "one mixed batch gets one event");

    // A real revision-key collision is a business conflict. This check
    // must remain distinct from the commit-sequence UNIQUE constraint.
    let duplicate_revision_body =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "5");
    let duplicate_revision_envelope = &duplicate_revision_body["operations"][0];
    let duplicate_revision_id = duplicate_revision_envelope["header"]["revision_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let duplicate_revision_batch_id = duplicate_revision_body["batch_id"]
        .as_str()
        .unwrap()
        .to_owned();
    sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,NULL,'{}',?,100,?,'create',?)")
            .bind(&vault_id)
            // A revision ID is fetched by Vault + revision ID, so even a
            // legacy row attached to another record must reserve that ID.
            .bind("legacy-other-record")
            .bind(&duplicate_revision_id)
            .bind("test-existing-revision")
            .bind(&device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    let duplicate_revision = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        serde_json::from_value(duplicate_revision_body).unwrap(),
        None,
    )
    .await
    .unwrap_err();
    assert_eq!(duplicate_revision.status, StatusCode::CONFLICT);
    assert_eq!(duplicate_revision.body.code, "REVISION_EXISTS");
    let duplicate_revision_receipt_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM batch_receipts WHERE vault_id=? AND device_id=? AND batch_id=?",
    )
    .bind(&vault_id)
    .bind(&device_id)
    .bind(&duplicate_revision_batch_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(duplicate_revision_receipt_count, 0);
    // Legacy duplicates may already exist. Revision reads must fail
    // closed instead of returning whichever record SQLite happens to
    // yield first.
    sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,NULL,'{}',?,101,?,'create',?)")
            .bind(&vault_id)
            .bind("legacy-duplicate-record")
            .bind(&duplicate_revision_id)
            .bind("test-duplicate-revision")
            .bind(&device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    let revision_reader = current_user(&state, &headers).await.unwrap();
    let ambiguous_read =
        get_revision_for_user(&state, &revision_reader, &vault_id, &duplicate_revision_id)
            .await
            .unwrap_err();
    assert_eq!(ambiguous_read.status, StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(ambiguous_read.body.code, "INTERNAL");
    sqlx::query("DELETE FROM record_versions WHERE vault_id=? AND revision_id=?")
        .bind(&vault_id)
        .bind(&duplicate_revision_id)
        .execute(&state.db)
        .await
        .unwrap();

    // A genuine UNIQUE(vault_id, commit_seq) failure signals a broken
    // sequence counter, so it must stay INTERNAL and roll back the batch.
    sqlx::query("UPDATE vault_counters SET last_committed_seq=3 WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&state.db)
        .await
        .unwrap();
    let duplicate_sequence_body =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "5");
    let duplicate_sequence_record_id =
        duplicate_sequence_body["operations"][0]["header"]["record_id"]
            .as_str()
            .unwrap()
            .to_owned();
    let duplicate_sequence_op_id = duplicate_sequence_body["operations"][0]["header"]["op_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let duplicate_sequence_batch_id = duplicate_sequence_body["batch_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let duplicate_sequence = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        serde_json::from_value(duplicate_sequence_body).unwrap(),
        None,
    )
    .await
    .unwrap_err();
    assert_eq!(duplicate_sequence.status, StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(duplicate_sequence.body.code, "INTERNAL");
    let rolled_back_sequence: i64 =
        sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(rolled_back_sequence, 3);
    let duplicate_sequence_heads: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_heads WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&duplicate_sequence_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let duplicate_sequence_versions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_versions WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&duplicate_sequence_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let duplicate_sequence_events: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM change_events WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&duplicate_sequence_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let duplicate_sequence_ops: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM op_receipts WHERE vault_id=? AND op_id=?")
            .bind(&vault_id)
            .bind(&duplicate_sequence_op_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let duplicate_sequence_batches: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM batch_receipts WHERE vault_id=? AND device_id=? AND batch_id=?",
    )
    .bind(&vault_id)
    .bind(&device_id)
    .bind(&duplicate_sequence_batch_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(duplicate_sequence_heads, 0);
    assert_eq!(duplicate_sequence_versions, 0);
    assert_eq!(duplicate_sequence_events, 0);
    assert_eq!(duplicate_sequence_ops, 0);
    assert_eq!(duplicate_sequence_batches, 0);
    sqlx::query("UPDATE vault_counters SET last_committed_seq=4 WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&state.db)
        .await
        .unwrap();

    // An outbox failure must roll back every durable sync write. In
    // particular, a sync commit may never succeed without its hint row.
    sqlx::query("CREATE TRIGGER reject_sync_push_hint BEFORE INSERT ON notification_push_outbox BEGIN SELECT RAISE(ABORT,'injected push hint failure'); END")
            .execute(&state.db)
            .await
            .unwrap();
    let rejected_by_outbox_body =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "5");
    let rejected_by_outbox_record_id =
        rejected_by_outbox_body["operations"][0]["header"]["record_id"]
            .as_str()
            .unwrap()
            .to_owned();
    let rejected_by_outbox_op_id = rejected_by_outbox_body["operations"][0]["header"]["op_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let rejected_by_outbox_batch_id = rejected_by_outbox_body["batch_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let rejected_by_outbox = serde_json::from_value(rejected_by_outbox_body).unwrap();
    let outbox_error = push_inner(
        state.clone(),
        headers.clone(),
        vault_id.clone(),
        rejected_by_outbox,
        None,
    )
    .await
    .unwrap_err();
    assert_eq!(outbox_error.status, StatusCode::INTERNAL_SERVER_ERROR);
    sqlx::query("DROP TRIGGER reject_sync_push_hint")
        .execute(&state.db)
        .await
        .unwrap();
    let outbox_requested_after_rejection: i64 = sqlx::query_scalar(
        "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id=?",
    )
    .bind(&recipient_endpoint_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(outbox_requested_after_rejection, 3);
    let failed_head_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_heads WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&rejected_by_outbox_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(failed_head_count, 0);
    let failed_version_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_versions WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&rejected_by_outbox_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(failed_version_count, 0);
    let failed_event_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM change_events WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&rejected_by_outbox_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(failed_event_count, 0);
    let failed_receipt_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM op_receipts WHERE vault_id=? AND op_id=?")
            .bind(&vault_id)
            .bind(&rejected_by_outbox_op_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(failed_receipt_count, 0);
    let failed_batch_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM batch_receipts WHERE vault_id=? AND device_id=? AND batch_id=?",
    )
    .bind(&vault_id)
    .bind(&device_id)
    .bind(&rejected_by_outbox_batch_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(failed_batch_count, 0);

    // A non-unique database failure at either uniqueness-sensitive insert
    // is an internal error, and every earlier write in the batch rolls
    // back with it. Only an actual unique violation maps to the API's
    // revision/idempotency conflict codes.
    for (trigger_name, trigger_sql) in [
        (
            "reject_sync_record_version",
            "CREATE TRIGGER reject_sync_record_version BEFORE INSERT ON record_versions BEGIN SELECT RAISE(ABORT,'injected record version failure'); END",
        ),
        (
            "reject_sync_operation_receipt",
            "CREATE TRIGGER reject_sync_operation_receipt BEFORE INSERT ON op_receipts BEGIN SELECT RAISE(ABORT,'injected operation receipt failure'); END",
        ),
    ] {
        sqlx::query(trigger_sql).execute(&state.db).await.unwrap();
        let failed_body =
            signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "5");
        let failed_record_id = failed_body["operations"][0]["header"]["record_id"]
            .as_str()
            .unwrap()
            .to_owned();
        let failed_op_id = failed_body["operations"][0]["header"]["op_id"]
            .as_str()
            .unwrap()
            .to_owned();
        let failed_batch_id = failed_body["batch_id"].as_str().unwrap().to_owned();
        let error = push_inner(
            state.clone(),
            headers.clone(),
            vault_id.clone(),
            serde_json::from_value(failed_body).unwrap(),
            None,
        )
        .await
        .unwrap_err();
        assert_eq!(
            error.status,
            StatusCode::INTERNAL_SERVER_ERROR,
            "{trigger_name}"
        );
        assert_eq!(error.body.code, "INTERNAL", "{trigger_name}");
        sqlx::query(&format!("DROP TRIGGER {trigger_name}"))
            .execute(&state.db)
            .await
            .unwrap();

        let committed_seq: i64 =
            sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
                .bind(&vault_id)
                .fetch_one(&state.db)
                .await
                .unwrap();
        assert_eq!(committed_seq, 4, "{trigger_name} consumed no sequence");
        let failed_head_count: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM record_heads WHERE vault_id=? AND record_id=?",
        )
        .bind(&vault_id)
        .bind(&failed_record_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
        let failed_version_count: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM record_versions WHERE vault_id=? AND record_id=?",
        )
        .bind(&vault_id)
        .bind(&failed_record_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
        let failed_event_count: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM change_events WHERE vault_id=? AND record_id=?",
        )
        .bind(&vault_id)
        .bind(&failed_record_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
        let failed_op_receipt_count: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM op_receipts WHERE vault_id=? AND op_id=?")
                .bind(&vault_id)
                .bind(&failed_op_id)
                .fetch_one(&state.db)
                .await
                .unwrap();
        let failed_batch_receipt_count: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM batch_receipts WHERE vault_id=? AND device_id=? AND batch_id=?",
        )
        .bind(&vault_id)
        .bind(&device_id)
        .bind(&failed_batch_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
        assert_eq!(failed_head_count, 0, "{trigger_name} left no head");
        assert_eq!(failed_version_count, 0, "{trigger_name} left no version");
        assert_eq!(failed_event_count, 0, "{trigger_name} left no event");
        assert_eq!(
            failed_op_receipt_count, 0,
            "{trigger_name} left no operation receipt"
        );
        assert_eq!(
            failed_batch_receipt_count, 0,
            "{trigger_name} left no batch receipt"
        );
    }

    sqlx::query("CREATE TRIGGER reject_sync_batch_audit BEFORE INSERT ON audit_events WHEN NEW.action='vault.sync_batch_committed' BEGIN SELECT RAISE(ABORT,'injected audit failure'); END")
            .execute(&state.db)
            .await
            .unwrap();
    let rejected_body =
        signed_create_push_with_seq(&state, &vault_id, &device_id, &signing_key, "5");
    let rejected_record_id = rejected_body["operations"][0]["header"]["record_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let rejected = serde_json::from_value(rejected_body).unwrap();
    let error = push_inner(state.clone(), headers, vault_id.clone(), rejected, None)
        .await
        .unwrap_err();
    assert_eq!(error.status, StatusCode::INTERNAL_SERVER_ERROR);
    let committed_seq: i64 =
        sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(
        committed_seq, 4,
        "audit failure rolled back sequence allocation"
    );
    let failed_record_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_heads WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&rejected_record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(failed_record_count, 0, "failed push left no new head");
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='vault.sync_batch_committed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 3, "failed push left no audit event");

    state.db.close().await;
    let _ = std::fs::remove_dir_all(data_dir);
}

#[tokio::test]
async fn concurrent_pushes_commit_contiguous_pages_replay_and_rollback_atomically() {
    let (state, data_dir) = test_state("concurrent-sync-prefix").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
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

    let device_a = Uuid::new_v4().to_string();
    let device_b = Uuid::new_v4().to_string();
    let session_a = Uuid::new_v4().to_string();
    let session_b = Uuid::new_v4().to_string();
    let token_a = format!("sync-a-{}", Uuid::new_v4());
    let token_b = format!("sync-b-{}", Uuid::new_v4());
    let key_a = SigningKey::from_bytes(&[61_u8; 32]);
    let key_b = SigningKey::from_bytes(&[62_u8; 32]);
    for (device, session, token, signing_key, name) in [
        (&device_a, &session_a, &token_a, &key_a, "sync-a"),
        (&device_b, &session_b, &token_b, &key_b, "sync-b"),
    ] {
        sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,?,?,?,?)")
                .bind(device)
                .bind(&user_id)
                .bind(name)
                .bind(URL_SAFE_NO_PAD.encode(signing_key.verifying_key().as_bytes()))
                .bind(URL_SAFE_NO_PAD.encode([63_u8; 32]))
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
                .bind(session)
                .bind(&user_id)
                .bind(device)
                .bind(Uuid::new_v4().to_string())
                .bind(crate::sha256_hex(token.as_bytes()))
                .bind(crate::sha256_hex(Uuid::new_v4().to_string().as_bytes()))
                .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
                .bind((chrono::Utc::now() + chrono::Duration::days(1)).to_rfc3339())
                .bind(&created)
                .execute(&state.db)
                .await
                .unwrap();
    }

    let authorization = |token: &str| {
        let mut headers = HeaderMap::new();
        headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
        headers
    };
    let headers_a = authorization(&token_a);
    let headers_b = authorization(&token_b);
    let request_a = signed_create_push_with_seq(&state, &vault_id, &device_a, &key_a, "1");
    let request_b = signed_create_push_with_seq(&state, &vault_id, &device_b, &key_b, "1");
    let retry_body_a = request_a.clone();
    let retry_body_b = request_b.clone();
    let gate_a = Arc::new(crate::recovery::TestPause::new());
    let gate_b = Arc::new(crate::recovery::TestPause::new());
    let push_a_state = state.clone();
    let push_a_vault = vault_id.clone();
    let push_a_gate = gate_a.clone();
    let push_a = tokio::spawn(async move {
        push_inner(
            push_a_state,
            headers_a,
            push_a_vault,
            serde_json::from_value(request_a).unwrap(),
            Some(push_a_gate),
        )
        .await
    });
    let push_b_state = state.clone();
    let push_b_vault = vault_id.clone();
    let push_b_gate = gate_b.clone();
    let push_b = tokio::spawn(async move {
        push_inner(
            push_b_state,
            headers_b,
            push_b_vault,
            serde_json::from_value(request_b).unwrap(),
            Some(push_b_gate),
        )
        .await
    });
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        tokio::join!(gate_a.wait_until_reached(), gate_b.wait_until_reached())
    })
    .await
    .expect("both pushes should complete preflight before writer reservation");
    gate_a.release();
    gate_b.release();
    let response_a = push_a.await.unwrap().unwrap().0;
    let response_b = push_b.await.unwrap().unwrap().0;
    let seq_a = response_a["results"][0]["commit_seq"]
        .as_str()
        .unwrap()
        .to_owned();
    let seq_b = response_b["results"][0]["commit_seq"]
        .as_str()
        .unwrap()
        .to_owned();
    let mut committed_sequences = [seq_a.as_str(), seq_b.as_str()];
    committed_sequences.sort_unstable();
    assert_eq!(committed_sequences, ["1", "2"]);

    let event_sequences: Vec<i64> = sqlx::query_scalar(
        "SELECT commit_seq FROM change_events WHERE vault_id=? ORDER BY commit_seq",
    )
    .bind(&vault_id)
    .fetch_all(&state.db)
    .await
    .unwrap();
    assert_eq!(event_sequences, [1, 2]);
    let committed_seq: i64 =
        sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(committed_seq, 2);

    let user = crate::auth::authenticate(&state, &authorization(&token_a))
        .await
        .unwrap();
    let first_page = changes_for_user(
        &state,
        &user,
        &vault_id,
        ChangesQuery {
            cursor: None,
            limit: Some(1),
        },
    )
    .await
    .unwrap()
    .0;
    assert_eq!(first_page["events"].as_array().unwrap().len(), 1);
    assert_eq!(first_page["events"][0]["commit_seq"], "1");
    assert_eq!(first_page["has_more"], true);
    let first_cursor = first_page["next_cursor"].as_str().unwrap();
    assert_eq!(
        super::parse_cursor(&state, &vault_id, first_cursor).unwrap(),
        1
    );

    let second_page = changes_for_user(
        &state,
        &user,
        &vault_id,
        ChangesQuery {
            cursor: Some(first_cursor.to_owned()),
            limit: Some(1),
        },
    )
    .await
    .unwrap()
    .0;
    assert_eq!(second_page["events"].as_array().unwrap().len(), 1);
    assert_eq!(second_page["events"][0]["commit_seq"], "2");
    assert_eq!(second_page["has_more"], false);
    let second_cursor = second_page["next_cursor"].as_str().unwrap();
    assert_eq!(
        super::parse_cursor(&state, &vault_id, second_cursor).unwrap(),
        2
    );

    let (mut replayed_body, replayed_token, original_seq) = if seq_a == "1" {
        (retry_body_a, &token_a, seq_a)
    } else {
        (retry_body_b, &token_b, seq_b)
    };
    replayed_body["batch_id"] = json!(Uuid::new_v4().to_string());
    let replayed = push_inner(
        state.clone(),
        authorization(replayed_token),
        vault_id.clone(),
        serde_json::from_value(replayed_body).unwrap(),
        None,
    )
    .await
    .unwrap()
    .0;
    assert_eq!(replayed["results"][0]["already_committed"], true);
    assert_eq!(replayed["results"][0]["commit_seq"], original_seq);
    let counts_after_replay = sync_write_state(&state, &vault_id).await;
    assert_eq!(counts_after_replay.0, 2, "replay adds no operation receipt");
    assert_eq!(
        counts_after_replay.1, 3,
        "replay records its new batch receipt"
    );
    assert_eq!(counts_after_replay.2, 2, "replay adds no head");
    assert_eq!(counts_after_replay.3, 2, "replay adds no change event");
    assert_eq!(
        counts_after_replay.5, 2,
        "replay does not advance the cursor high-watermark"
    );

    let mut atomic_body = signed_create_push_with_seq(&state, &vault_id, &device_a, &key_a, "2");
    let mut conflicting = signed_create_push_with_seq(&state, &vault_id, &device_a, &key_a, "3");
    let existing_record_id = sqlx::query_scalar::<_, String>(
        "SELECT record_id FROM record_heads WHERE vault_id=? ORDER BY record_id LIMIT 1",
    )
    .bind(&vault_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    conflicting["operations"][0]["header"]["record_id"] = json!(existing_record_id);
    resign_test_envelope(&mut conflicting["operations"][0], &key_a);
    atomic_body["operations"] = json!([
        atomic_body["operations"][0].clone(),
        conflicting["operations"][0].clone(),
    ]);
    let before_conflict = sync_write_state(&state, &vault_id).await;
    let versions_before: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_versions WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let audit_before: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='vault.sync_batch_committed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    let error = push_inner(
        state.clone(),
        authorization(&token_a),
        vault_id.clone(),
        serde_json::from_value(atomic_body).unwrap(),
        None,
    )
    .await
    .unwrap_err();
    assert_eq!(error.status, StatusCode::CONFLICT);
    assert_eq!(error.body.code, "REVISION_CONFLICT");
    assert_eq!(sync_write_state(&state, &vault_id).await, before_conflict);
    let versions_after: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_versions WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let audit_after: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='vault.sync_batch_committed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        versions_after, versions_before,
        "failed batch leaves no version"
    );
    assert_eq!(
        audit_after, audit_before,
        "failed batch leaves no commit audit"
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
