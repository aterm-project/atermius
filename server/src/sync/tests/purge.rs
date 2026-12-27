use super::*;

#[tokio::test]
async fn sqlite_owner_purge_scrubs_payloads_preserves_order_and_is_idempotent() {
    let (mut state, data_dir) = test_state("sqlite-record-purge").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let unsupported_device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let record_id = Uuid::new_v4().to_string();
    let live_record_id = Uuid::new_v4().to_string();
    let created_revision = Uuid::new_v4().to_string();
    let deleted_revision = Uuid::new_v4().to_string();
    let live_revision = Uuid::new_v4().to_string();
    let conflict_revision = Uuid::new_v4().to_string();
    let conflict_id = Uuid::new_v4().to_string();
    let old_snapshot_id = Uuid::new_v4().to_string();
    let shared_object_id = Uuid::new_v4().to_string();
    let collectible_object_id = Uuid::new_v4().to_string();
    let collectible_upload_id = Uuid::new_v4().to_string();
    let token = format!("record-purge-{}", Uuid::new_v4());
    let now = chrono::Utc::now();
    let created_at = now.to_rfc3339();
    let deleted_at = (now - chrono::Duration::days(40)).to_rfc3339();
    let owner_key = SigningKey::from_bytes(&[121; 32]);
    let unsupported_key = SigningKey::from_bytes(&[122; 32]);
    let signing_public = URL_SAFE_NO_PAD.encode(owner_key.verifying_key().as_bytes());
    let unsupported_public = URL_SAFE_NO_PAD.encode(unsupported_key.verifying_key().as_bytes());

    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();
    for (device, public) in [
        (&device_id, &signing_public),
        (&unsupported_device_id, &unsupported_public),
    ] {
        sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'purge-test',?,'encryption-key',?)")
                .bind(device)
                .bind(&user_id)
                .bind(public)
                .bind(&created_at)
                .execute(&state.db)
                .await
                .unwrap();
    }
    sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
            .bind(&session_id)
            .bind(&user_id)
            .bind(&device_id)
            .bind(Uuid::new_v4().to_string())
            .bind(crate::sha256_hex(token.as_bytes()))
            .bind(crate::sha256_hex(Uuid::new_v4().to_string().as_bytes()))
            .bind((now + chrono::Duration::hours(1)).to_rfc3339())
            .bind((now + chrono::Duration::days(1)).to_rfc3339())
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

    let capability_payload = |device: &str| {
        json!({
            "format":crate::redaction_capabilities::REPORT_FORMAT,
            "account_id":user_id.clone(),
            "device_id":device,
            "revision":1,
            "sync_redaction_version":1,
        })
    };
    let owner_report = capability_payload(&device_id);
    let owner_signature = URL_SAFE_NO_PAD.encode(
        owner_key
            .sign(&crate::jcs(&owner_report).unwrap())
            .to_bytes(),
    );
    sqlx::query("INSERT INTO device_redaction_capability_reports(device_id,user_id,revision,sync_redaction_version,signature,updated_at) VALUES(?,?,1,1,?,?)")
            .bind(&device_id)
            .bind(&user_id)
            .bind(&owner_signature)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();

    // Seed the current tombstone, one still-live record, and a resolved
    // conflict branch. The shared object must remain reachable; objects
    // referenced only by this record must receive the ordinary GC grace.
    for (id, object_id) in [
        (&created_revision, &shared_object_id),
        (&deleted_revision, &collectible_object_id),
        (&live_revision, &shared_object_id),
        (&conflict_revision, &collectible_object_id),
    ] {
        sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at) VALUES(?,?,x'01',1,?,?) ON CONFLICT(vault_id,object_id) DO NOTHING")
                .bind(&vault_id)
                .bind(object_id)
                .bind(format!("digest-{object_id}"))
                .bind(&created_at)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
            .bind(&vault_id)
            .bind(id)
            .bind(object_id)
            .execute(&state.db)
            .await
            .unwrap();
    }
    sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?,?,1,?,1048576,'completed',?,?)")
            .bind(&collectible_upload_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind(&collectible_object_id)
            .bind("a".repeat(64))
            .bind((now + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created_at)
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
    for (record, revision, seq, operation, time) in [
        (&record_id, &created_revision, 1_i64, "create", &created_at),
        (&record_id, &deleted_revision, 2_i64, "delete", &deleted_at),
        (
            &live_record_id,
            &live_revision,
            3_i64,
            "create",
            &created_at,
        ),
    ] {
        let restore_until = if operation == "delete" {
            Some(
                (chrono::DateTime::parse_from_rfc3339(time)
                    .unwrap()
                    .with_timezone(&chrono::Utc)
                    + chrono::Duration::days(30))
                .to_rfc3339(),
            )
        } else {
            None
        };
        let envelope = json!({
            "header":{"revision_id":revision},"nonce":"n","ciphertext":"secret","signature":"s"
        });
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq,device_id,operation,created_at,restore_until) VALUES(?,?,?,NULL,?,'digest',?,?,?,?,?)")
                .bind(&vault_id)
                .bind(record)
                .bind(revision)
                .bind(envelope.to_string())
                .bind(seq)
                .bind(&device_id)
                .bind(operation)
                .bind(time)
                .bind(restore_until)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) VALUES(?,?,?,?,?,?,?)")
                .bind(&vault_id)
                .bind(seq)
                .bind(operation)
                .bind(record)
                .bind(revision)
                .bind(envelope.to_string())
                .bind(time)
                .execute(&state.db)
                .await
                .unwrap();
    }
    sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,1,2)")
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,3)")
            .bind(&vault_id)
            .bind(&live_record_id)
            .bind(&live_revision)
            .execute(&state.db)
            .await
            .unwrap();
    let conflict_envelope = json!({
        "header":{"revision_id":conflict_revision,"op_id":Uuid::new_v4().to_string()},
        "nonce":"n","ciphertext":"conflict-secret","signature":"s"
    });
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,base_revision_id,envelope,digest,device_id,created_at,resolved_revision_id,conflict_seq,resolution_seq,resolution_at,op_id) VALUES(?,?,?,?,?,'digest',?,?,?,?,?,?,?)")
            .bind(&conflict_id)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&created_revision)
            .bind(conflict_envelope.to_string())
            .bind(&device_id)
            .bind(&created_at)
            .bind(&deleted_revision)
            .bind(1_i64)
            .bind(2_i64)
            .bind(&created_at)
            .bind(Uuid::new_v4().to_string())
            .execute(&state.db)
            .await
            .unwrap();

    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,conflict_high_watermark,manifest_json,snapshot_item_count,snapshot_manifest_format,expires_at,created_at,server_generation) VALUES(?,?,?,3,2,?,1,'paged',?,?,?)")
            .bind(&old_snapshot_id)
            .bind(&vault_id)
            .bind(&user_id)
            .bind(json!([{"kind":"head","record_id":record_id,"envelope":{"ciphertext":"snapshot-secret"}}]).to_string())
            .bind((now + chrono::Duration::hours(1)).to_rfc3339())
            .bind(&created_at)
            .bind(&state.instance.generation)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO snapshot_items(snapshot_id,record_id,item_json) VALUES(?,?,?)")
            .bind(&old_snapshot_id)
            .bind(&record_id)
            .bind(json!({"kind":"head","record_id":record_id,"envelope":{"ciphertext":"snapshot-secret"}}).to_string())
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO op_receipts(vault_id,op_id,device_id,device_seq,request_digest,record_id,revision_id,commit_seq) VALUES(?,?,?,'1','digest',?,?,2)")
            .bind(&vault_id)
            .bind(Uuid::new_v4().to_string())
            .bind(&device_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO batch_receipts(vault_id,device_id,batch_id,request_digest,response_json) VALUES(?,?,?,'digest','{}')")
            .bind(&vault_id)
            .bind(&device_id)
            .bind(Uuid::new_v4().to_string())
            .execute(&state.db)
            .await
            .unwrap();

    // Simulate an instance policy change after deletion. The test row
    // retains its original absolute deadline below.
    Arc::make_mut(&mut state.config).record_restore_retention_days = 1;
    let route = Router::new()
        .route(
            "/api/v1/vaults/{vault_id}/records/{record_id}/purge",
            post(super::purge_record),
        )
        .route(
            "/api/v1/vaults/{vault_id}/records/{record_id}/automatic-purge",
            put(super::update_automatic_purge_policy),
        )
        .with_state(state.clone());
    let send_purge = |router: Router, revision_id: String, deleted_seq: String| {
        let body = json!({
            "expected_deleted_revision_id":revision_id,
            "expected_deleted_seq":deleted_seq,
        })
        .to_string();
        let token = token.clone();
        let vault_id = vault_id.clone();
        let record_id = record_id.clone();
        async move {
            router
                .oneshot(
                    Request::builder()
                        .method("POST")
                        .uri(format!(
                            "/api/v1/vaults/{vault_id}/records/{record_id}/purge"
                        ))
                        .header(AUTHORIZATION, format!("Bearer {token}"))
                        .header("x-atermius-redaction-marker", "v1")
                        .header(CONTENT_TYPE, "application/json")
                        .body(Body::from(body))
                        .unwrap(),
                )
                .await
                .unwrap()
        }
    };

    let send_auto_purge = |router: Router, enabled: bool, policy_revision: String| {
        let token = token.clone();
        let vault_id = vault_id.clone();
        let record_id = record_id.clone();
        let deleted_revision = deleted_revision.clone();
        async move {
            router
                .oneshot(
                    Request::builder()
                        .method("PUT")
                        .uri(format!(
                            "/api/v1/vaults/{vault_id}/records/{record_id}/automatic-purge"
                        ))
                        .header(AUTHORIZATION, format!("Bearer {token}"))
                        .header("x-atermius-redaction-marker", "v1")
                        .header(CONTENT_TYPE, "application/json")
                        .body(Body::from(
                            json!({
                                "expected_deleted_revision_id":deleted_revision,
                                "expected_deleted_seq":"2",
                                "expected_policy_revision":policy_revision,
                                "enabled":enabled,
                            })
                            .to_string(),
                        ))
                        .unwrap(),
                )
                .await
                .unwrap()
        }
    };

    let enabled = send_auto_purge(route.clone(), true, "0".to_owned()).await;
    assert_eq!(enabled.status(), StatusCode::OK);
    let enabled_body = response_json(enabled).await;
    assert_eq!(enabled_body["enabled"], true);
    assert_eq!(enabled_body["policy_revision"], "1");
    let no_op = send_auto_purge(route.clone(), true, "1".to_owned()).await;
    assert_eq!(no_op.status(), StatusCode::OK);
    assert_eq!(response_json(no_op).await["policy_revision"], "1");
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE scope_type='vault' AND scope_id=? \
             AND action='vault.record_auto_purge_opt_in_changed' AND resource_id=?",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        audit_count, 1,
        "an unchanged policy must not duplicate audit"
    );
    let stale = send_auto_purge(route.clone(), false, "0".to_owned()).await;
    assert_eq!(stale.status(), StatusCode::CONFLICT);
    assert_eq!(
        response_json(stale).await["error"]["code"],
        "RECORD_AUTO_PURGE_POLICY_REVISION_CONFLICT"
    );
    let disabled = send_auto_purge(route.clone(), false, "1".to_owned()).await;
    assert_eq!(disabled.status(), StatusCode::OK);
    let disabled_body = response_json(disabled).await;
    assert_eq!(disabled_body["enabled"], false);
    assert_eq!(disabled_body["policy_revision"], "2");
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE scope_type='vault' AND scope_id=? \
             AND action='vault.record_auto_purge_opt_in_changed' AND resource_id=?",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 2, "both state transitions must be audited");

    // A currently active device without a verified report blocks purge.
    let incompatible = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(incompatible.status(), StatusCode::CONFLICT);
    assert_eq!(
        response_json(incompatible).await["error"]["code"],
        "VAULT_REDACTION_CAPABILITY_REQUIRED"
    );
    let unsupported_report = capability_payload(&unsupported_device_id);
    let unsupported_signature = URL_SAFE_NO_PAD.encode(
        unsupported_key
            .sign(&crate::jcs(&unsupported_report).unwrap())
            .to_bytes(),
    );
    sqlx::query("INSERT INTO device_redaction_capability_reports(device_id,user_id,revision,sync_redaction_version,signature,updated_at) VALUES(?,?,1,1,?,?)")
            .bind(&unsupported_device_id)
            .bind(&user_id)
            .bind(&unsupported_signature)
            .bind(&created_at)
            .execute(&state.db)
            .await
            .unwrap();

    sqlx::query("UPDATE vault_members SET role='editor' WHERE vault_id=? AND user_id=?")
        .bind(&vault_id)
        .bind(&user_id)
        .execute(&state.db)
        .await
        .unwrap();
    let non_owner = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(non_owner.status(), StatusCode::FORBIDDEN);
    assert_eq!(
        response_json(non_owner).await["error"]["code"],
        "VAULT_OWNER_REQUIRED"
    );
    sqlx::query("UPDATE vault_members SET role='owner' WHERE vault_id=? AND user_id=?")
        .bind(&vault_id)
        .bind(&user_id)
        .execute(&state.db)
        .await
        .unwrap();

    let wrong_tombstone =
        send_purge(route.clone(), Uuid::new_v4().to_string(), "2".to_owned()).await;
    assert_eq!(wrong_tombstone.status(), StatusCode::CONFLICT);
    assert_eq!(
        response_json(wrong_tombstone).await["error"]["code"],
        "RECORD_DELETE_CHANGED"
    );
    let sequence_after_wrong_tombstone: i64 =
        sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(sequence_after_wrong_tombstone, 3);

    // The persisted absolute deadline remains authoritative for purge
    // eligibility even though the current policy is now one day.
    let future_restore_until = (now + chrono::Duration::days(30)).to_rfc3339();
    sqlx::query("UPDATE record_versions SET created_at=?,restore_until=? WHERE vault_id=? AND record_id=? AND revision_id=?")
            .bind(&created_at)
            .bind(&future_restore_until)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .execute(&state.db)
            .await
            .unwrap();
    let too_early = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(too_early.status(), StatusCode::CONFLICT);
    let too_early_body = response_json(too_early).await;
    assert_eq!(too_early_body["error"]["code"], "RECORD_PURGE_NOT_DUE");
    assert!(too_early_body["error"]["details"]["restore_until"].is_string());
    let expired_restore_until = (now - chrono::Duration::days(10)).to_rfc3339();
    sqlx::query("UPDATE record_versions SET created_at=?,restore_until=? WHERE vault_id=? AND record_id=? AND revision_id=?")
            .bind(&deleted_at)
            .bind(&expired_restore_until)
            .bind(&vault_id)
            .bind(&record_id)
            .bind(&deleted_revision)
            .execute(&state.db)
            .await
            .unwrap();

    // A conflict branch remains user work even when the main head is a
    // tombstone. Resolve it explicitly before the purge is retried.
    sqlx::query("UPDATE conflicts SET resolved_revision_id=NULL,resolution_seq=NULL,resolution_at=NULL WHERE conflict_id=?")
            .bind(&conflict_id)
            .execute(&state.db)
            .await
            .unwrap();
    let unresolved = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(unresolved.status(), StatusCode::CONFLICT);
    assert_eq!(
        response_json(unresolved).await["error"]["code"],
        "RECORD_HAS_UNRESOLVED_CONFLICTS"
    );
    sqlx::query("UPDATE conflicts SET resolved_revision_id=?,resolution_seq=2,resolution_at=? WHERE conflict_id=?")
            .bind(&deleted_revision)
            .bind(&created_at)
            .bind(&conflict_id)
            .execute(&state.db)
            .await
            .unwrap();

    // Legacy object references are keyed by revision ID without a record
    // owner. A colliding ID on another retained record must fail closed
    // before the purge allocates a sequence or removes any reference.
    let foreign_record_id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO record_versions( \
                 vault_id,record_id,revision_id,base_revision_id,envelope,digest, \
                 commit_seq,device_id,operation,created_at \
             ) VALUES(?,?,?,NULL,'{}','foreign-digest',99,?,'create',?)",
    )
    .bind(&vault_id)
    .bind(&foreign_record_id)
    .bind(&created_revision)
    .bind(&device_id)
    .bind(&created_at)
    .execute(&state.db)
    .await
    .unwrap();
    let references_before_ambiguous: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM object_references WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let ambiguous = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(ambiguous.status(), StatusCode::CONFLICT);
    assert_eq!(
        response_json(ambiguous).await["error"]["code"],
        "REDACTION_REFERENCE_AMBIGUOUS"
    );
    let sequence_after_ambiguous: i64 =
        sqlx::query_scalar("SELECT last_committed_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(sequence_after_ambiguous, 3);
    let references_after_ambiguous: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM object_references WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(references_after_ambiguous, references_before_ambiguous);
    sqlx::query("DELETE FROM record_versions WHERE vault_id=? AND record_id=?")
        .bind(&vault_id)
        .bind(&foreign_record_id)
        .execute(&state.db)
        .await
        .unwrap();

    // Purge must wake other enrolled Vault devices through the durable
    // mobile push outbox, but must not enqueue a hint back to its source.
    for (endpoint_id, endpoint_device_id, token_hash) in [
        ("purge-source-endpoint", &device_id, "a".repeat(64)),
        (
            "purge-peer-endpoint",
            &unsupported_device_id,
            "b".repeat(64),
        ),
    ] {
        sqlx::query(
                "INSERT INTO notification_push_endpoints( \
                    endpoint_id,device_id,user_id,provider,token_hash,token_envelope,created_at,updated_at \
                 ) VALUES(?,?,?,'apns',?,?,?,?)",
            )
            .bind(endpoint_id)
            .bind(endpoint_device_id)
            .bind(&user_id)
            .bind(token_hash)
            .bind("x".repeat(80))
            .bind(now.timestamp())
            .bind(now.timestamp())
            .execute(&state.db)
            .await
            .unwrap();
    }

    let result = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(result.status(), StatusCode::OK);
    let result = response_json(result).await;
    assert_eq!(result["status"], "purged");
    assert_eq!(result["already_purged"], false);
    let proof = result["redaction"].clone();
    assert_eq!(proof["record_id"], record_id);
    assert_eq!(proof["deleted_revision_id"], deleted_revision);
    assert_eq!(proof["deleted_seq"], "2");
    assert_eq!(proof["redaction_seq"], "4");
    assert_redaction_proof_signature(&proof);

    let owner_purge_audit: (Option<String>, Option<String>, String, i64) = sqlx::query_as(
        "SELECT actor_user_id,actor_device_id,source,COUNT(*) \
             FROM audit_events WHERE scope_type='vault' AND scope_id=? \
               AND action='vault.record_purged' AND resource_id=? \
             GROUP BY actor_user_id,actor_device_id,source",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        owner_purge_audit,
        (
            Some(user_id.clone()),
            Some(device_id.clone()),
            "api".to_owned(),
            1,
        ),
        "Owner purge must write exactly one API audit row with the authenticated identity"
    );

    let source_push: Option<i64> = sqlx::query_scalar(
            "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-source-endpoint'",
        )
        .fetch_optional(&state.db)
        .await
        .unwrap();
    let peer_push: Option<i64> = sqlx::query_scalar(
            "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-peer-endpoint'",
        )
        .fetch_optional(&state.db)
        .await
        .unwrap();
    assert_eq!(source_push, None, "purge must exclude its source device");
    assert_eq!(
        peer_push,
        Some(1),
        "purge must durably wake the peer device"
    );

    let tombstone_head: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_heads WHERE vault_id=? AND record_id=?")
            .bind(&vault_id)
            .bind(&record_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(tombstone_head, 0);
    let graveyard: (String, i64) = sqlx::query_as(
            "SELECT deleted_revision,deleted_seq FROM record_graveyard WHERE vault_id=? AND record_id=?",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(graveyard, (deleted_revision.clone(), 2));
    let scrubbed_revisions: Vec<(String, String, String)> = sqlx::query_as(
            "SELECT envelope,digest,operation FROM record_versions WHERE vault_id=? AND record_id=? ORDER BY commit_seq",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .fetch_all(&state.db)
        .await
        .unwrap();
    assert_eq!(scrubbed_revisions.len(), 2);
    assert!(
        scrubbed_revisions
            .iter()
            .all(|row| row.0 == "{}" && row.1.is_empty())
    );
    assert_eq!(scrubbed_revisions[0].2, "create");
    assert_eq!(scrubbed_revisions[1].2, "delete");
    let scrubbed_events: Vec<(i64, String, String)> = sqlx::query_as(
            "SELECT commit_seq,event_type,envelope FROM change_events WHERE vault_id=? AND record_id=? ORDER BY commit_seq",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .fetch_all(&state.db)
        .await
        .unwrap();
    assert_eq!(scrubbed_events.len(), 3);
    assert!(
        scrubbed_events[..2]
            .iter()
            .all(|row| row.1 == "redacted" && row.2 == "{}")
    );
    assert_eq!(scrubbed_events[2].1, "record_redacted");
    assert_eq!(scrubbed_events[2].2, "{}");
    let scrubbed_conflict: (String, Option<String>, Option<String>, String, String, Option<String>) = sqlx::query_as(
            "SELECT envelope,base_revision_id,resolved_revision_id,digest,device_id,op_id FROM conflicts WHERE conflict_id=?",
        )
        .bind(&conflict_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        scrubbed_conflict,
        (
            "{}".to_owned(),
            None,
            None,
            String::new(),
            String::new(),
            None
        )
    );

    let indexed_ids: Vec<String> = sqlx::query_scalar(
            "SELECT revision_id FROM record_redacted_revisions WHERE vault_id=? AND record_id=? ORDER BY revision_id",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .fetch_all(&state.db)
        .await
        .unwrap();
    assert_eq!(indexed_ids.len(), 3);
    assert!(indexed_ids.contains(&created_revision));
    assert!(indexed_ids.contains(&deleted_revision));
    assert!(indexed_ids.contains(&conflict_revision));
    let preserved_receipts: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM op_receipts WHERE vault_id=?),\
                    (SELECT COUNT(*) FROM batch_receipts WHERE vault_id=?)",
    )
    .bind(&vault_id)
    .bind(&vault_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(preserved_receipts, (1, 1));
    let object_state: (Option<i64>, Option<i64>, i64) = sqlx::query_as(
            "SELECT collectible.gc_after,shared.gc_after, \
                    (SELECT COUNT(*) FROM object_references WHERE vault_id=? AND object_id=?) \
             FROM blob_objects collectible JOIN blob_objects shared ON shared.vault_id=collectible.vault_id \
             WHERE collectible.vault_id=? AND collectible.object_id=? AND shared.object_id=?",
        )
        .bind(&vault_id)
        .bind(&shared_object_id)
        .bind(&vault_id)
        .bind(&collectible_object_id)
        .bind(&shared_object_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert!(object_state.0.unwrap() > chrono::Utc::now().timestamp());
    assert_eq!(object_state.1, None);
    assert_eq!(object_state.2, 1);
    let revoked_upload_retries: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM uploads WHERE vault_id=? AND object_id=? AND state='collected'",
    )
    .bind(&vault_id)
    .bind(&collectible_object_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(revoked_upload_retries, 1);
    let old_snapshot: (String, i64, String, Option<String>) = sqlx::query_as(
            "SELECT manifest_json,snapshot_item_count,snapshot_manifest_format,redacted_at FROM snapshots WHERE snapshot_id=?",
        )
        .bind(&old_snapshot_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(old_snapshot.0, "[]");
    assert_eq!(old_snapshot.1, 0);
    assert_eq!(old_snapshot.2, "expired");
    assert!(old_snapshot.3.is_some());
    let old_snapshot_error = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: crate::auth::AuthUser {
                user_id: user_id.clone(),
                device_id: device_id.clone(),
                session_id: session_id.clone(),
                access_hash: crate::sha256_hex(token.as_bytes()),
                declares_record_schema2: false,
                declares_sync_redaction_v1: true,
            },
            snapshot_id: old_snapshot_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page: None,
        })
        .await
        .unwrap_err();
    assert_eq!(old_snapshot_error.status, StatusCode::GONE);
    assert_eq!(old_snapshot_error.body.code, "SNAPSHOT_REDACTED");

    let capable_user = crate::auth::AuthUser {
        user_id: user_id.clone(),
        device_id: device_id.clone(),
        session_id: session_id.clone(),
        access_hash: crate::sha256_hex(token.as_bytes()),
        declares_record_schema2: false,
        declares_sync_redaction_v1: true,
    };
    let unreferenced_object_error = crate::objects::get_object_for_user(
        &state,
        &capable_user,
        &vault_id,
        &collectible_object_id,
        &HeaderMap::new(),
    )
    .await
    .unwrap_err();
    assert_eq!(unreferenced_object_error.status, StatusCode::NOT_FOUND);
    let new_snapshot = state
        .sync_repository
        .create_snapshot(crate::sync_repository::CreateSnapshotCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    let new_snapshot_id = new_snapshot["snapshot_id"].as_str().unwrap().to_owned();
    let new_snapshot_view = state
        .sync_repository
        .read_snapshot(crate::sync_repository::ReadSnapshotCommand {
            user: capable_user.clone(),
            snapshot_id: new_snapshot_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
            page: None,
        })
        .await
        .unwrap();
    assert_eq!(new_snapshot_view["item_count"], 2);
    let graveyard = new_snapshot_view["manifest"]
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["record_id"] == record_id)
        .unwrap();
    assert_eq!(graveyard["kind"], "graveyard");
    assert!(graveyard.get("envelope").is_none());
    assert_eq!(
        graveyard["redaction"]["redaction_id"],
        proof["redaction_id"]
    );
    let revision_history = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: new_snapshot_id.clone(),
            kind: HistoryKind::Revisions,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    assert_eq!(revision_history["revisions"][0]["operation"], "redacted");
    assert_eq!(revision_history["revisions"][0]["deleted"], false);
    assert_eq!(revision_history["revisions"][1]["operation"], "redacted");
    assert_eq!(revision_history["revisions"][1]["deleted"], true);
    assert!(revision_history["revisions"][1]["envelope"].is_null());
    let conflict_history = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: new_snapshot_id,
            kind: HistoryKind::Conflicts,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    assert_eq!(conflict_history["conflicts"].as_array().unwrap().len(), 1);
    assert!(conflict_history["conflicts"][0]["envelope"].is_null());
    assert_eq!(
        conflict_history["conflicts"][0]["resolved_revision_id"],
        Value::Null
    );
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
    assert_eq!(changes["events"].as_array().unwrap().len(), 4);
    assert_eq!(changes["events"][0]["event_type"], "record_redacted");
    assert_eq!(changes["events"][0]["commit_seq"], "1");
    assert_eq!(changes["events"][1]["event_type"], "record_redacted");
    assert_eq!(changes["events"][2]["event_type"], "create");
    assert_eq!(changes["events"][3]["event_type"], "record_redacted");
    assert_redaction_proof_signature(&changes["events"][3]["redaction"]);

    let revision_error = state
        .sync_repository
        .read_revision(crate::sync_repository::ReadRevisionCommand {
            user: capable_user.clone(),
            vault_id: vault_id.clone(),
            revision_id: created_revision.clone(),
        })
        .await
        .unwrap_err();
    assert_eq!(revision_error.status, StatusCode::GONE);
    assert_eq!(revision_error.body.code, "RECORD_REDACTED");
    assert!(revision_error.body.details.unwrap()["redaction"].is_object());

    let retry = send_purge(route.clone(), deleted_revision.clone(), "2".to_owned()).await;
    assert_eq!(retry.status(), StatusCode::OK);
    let retry = response_json(retry).await;
    assert_eq!(retry["already_purged"], true);
    assert_eq!(retry["redaction"]["redaction_id"], proof["redaction_id"]);
    let peer_push_after_retry: i64 = sqlx::query_scalar(
            "SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-peer-endpoint'",
        )
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        peer_push_after_retry, 1,
        "idempotent purge retry must not enqueue a duplicate push"
    );

    // Purge itself requires the exact protocol marker, including an
    // idempotent lost-ACK retry. The missing marker also invalidates this
    // device's active support report at authentication time.
    let missing_marker = route
        .oneshot(
            Request::builder()
                .method("POST")
                .uri(format!(
                    "/api/v1/vaults/{vault_id}/records/{record_id}/purge"
                ))
                .header(AUTHORIZATION, format!("Bearer {token}"))
                .header(CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "expected_deleted_revision_id":deleted_revision,
                        "expected_deleted_seq":"2",
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(missing_marker.status(), StatusCode::BAD_REQUEST);
    assert_eq!(
        response_json(missing_marker).await["error"]["code"],
        "INVALID_REDACTION_MARKER"
    );

    // Move only the purge-created GC deadline into the past, then invoke
    // the production maintenance path. This proves the delayed collector
    // removes the now-unreferenced bytes without touching the shared
    // object or the durable redaction/tombstone evidence.
    let gc_now = chrono::Utc::now().timestamp();
    sqlx::query("UPDATE blob_objects SET gc_after=? WHERE vault_id=? AND object_id=?")
        .bind(gc_now.saturating_sub(1))
        .bind(&vault_id)
        .bind(&collectible_object_id)
        .execute(&state.db)
        .await
        .unwrap();
    compact_expired_history(&state).await.unwrap();

    let collected_bytes: Option<Vec<u8>> =
        sqlx::query_scalar("SELECT bytes FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault_id)
            .bind(&collectible_object_id)
            .fetch_optional(&state.db)
            .await
            .unwrap();
    assert!(
        collected_bytes.is_none(),
        "due purged object bytes must be collected"
    );
    let shared_bytes: Vec<u8> =
        sqlx::query_scalar("SELECT bytes FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault_id)
            .bind(&shared_object_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(shared_bytes, vec![1], "shared object bytes must remain");
    let references_after_gc: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM object_references WHERE vault_id=? AND object_id=?),\
                    (SELECT COUNT(*) FROM object_references WHERE vault_id=? AND object_id=?)",
    )
    .bind(&vault_id)
    .bind(&collectible_object_id)
    .bind(&vault_id)
    .bind(&shared_object_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(references_after_gc, (0, 1));
    let retry_grant_state: String =
        sqlx::query_scalar("SELECT state FROM uploads WHERE upload_id=?")
            .bind(&collectible_upload_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(retry_grant_state, "collected");
    let mut retry_headers = HeaderMap::new();
    retry_headers.insert(AUTHORIZATION, format!("Bearer {token}").parse().unwrap());
    retry_headers.insert("x-atermius-redaction-marker", "v1".parse().unwrap());
    let revoked_retry = crate::objects::complete_upload(
        State(state.clone()),
        retry_headers,
        Path(collectible_upload_id.clone()),
    )
    .await
    .unwrap_err();
    assert_eq!(revoked_retry.status, StatusCode::GONE);
    assert_eq!(revoked_retry.body.code, "OBJECT_COLLECTED");

    let retained_graveyard: (String, i64) = sqlx::query_as(
            "SELECT deleted_revision,deleted_seq FROM record_graveyard WHERE vault_id=? AND record_id=?",
        )
        .bind(&vault_id)
        .bind(&record_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(retained_graveyard, (deleted_revision.clone(), 2));
    let retained_redaction: (String, String, i64, i64) = sqlx::query_as(
        "SELECT redaction_id,deleted_revision_id,deleted_seq,redaction_seq \
             FROM record_redactions WHERE vault_id=? AND record_id=?",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        retained_redaction,
        (
            proof["redaction_id"].as_str().unwrap().to_owned(),
            deleted_revision.clone(),
            2,
            4,
        )
    );
    let receipts_after_gc: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM op_receipts WHERE vault_id=?),\
                    (SELECT COUNT(*) FROM batch_receipts WHERE vault_id=?)",
    )
    .bind(&vault_id)
    .bind(&vault_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(receipts_after_gc, (1, 1));
    let expired_snapshot_after_gc: (String, i64, String, Option<String>, i64) =
            sqlx::query_as(
                "SELECT manifest_json,snapshot_item_count,snapshot_manifest_format,redacted_at,\
                        (SELECT COUNT(*) FROM snapshot_items WHERE snapshot_id=snapshots.snapshot_id) \
                 FROM snapshots WHERE snapshot_id=?",
            )
            .bind(&old_snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(
        expired_snapshot_after_gc.0, "[]",
        "redacted snapshot manifest must remain erased after GC"
    );
    assert_eq!(expired_snapshot_after_gc.1, 0);
    assert_eq!(expired_snapshot_after_gc.2, "expired");
    assert!(expired_snapshot_after_gc.3.is_some());
    assert_eq!(expired_snapshot_after_gc.4, 0);

    let changes_after_gc = state
        .sync_repository
        .read_changes_page(crate::sync_repository::ChangesPageCommand {
            user: capable_user,
            vault_id: vault_id.clone(),
            raw_cursor: None,
            limit: 10,
            cursor_key: *state.cursor_key,
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap();
    let events_after_gc = changes_after_gc["events"].as_array().unwrap();
    assert_eq!(events_after_gc.len(), 4);
    assert_eq!(events_after_gc[3]["event_type"], "record_redacted");
    assert_eq!(
        events_after_gc[3]["redaction"]["redaction_id"],
        proof["redaction_id"]
    );
    assert_redaction_proof_signature(&events_after_gc[3]["redaction"]);

    // Exercise the guarded service actor against a second due tombstone.
    // It is deliberately not wired into run_maintenance; the stored
    // per-tombstone consent is still checked by the transaction itself.
    let maintenance_record_id = Uuid::new_v4().to_string();
    let maintenance_deleted_revision = Uuid::new_v4().to_string();
    let maintenance_deleted_seq: i64 =
        sqlx::query_scalar("SELECT last_committed_seq+1 FROM vault_counters WHERE vault_id=?")
            .bind(&vault_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let maintenance_deleted_at = (chrono::Utc::now() - chrono::Duration::days(40)).to_rfc3339();
    let maintenance_restore_until = (chrono::DateTime::parse_from_rfc3339(&maintenance_deleted_at)
        .unwrap()
        .with_timezone(&chrono::Utc)
        + chrono::Duration::days(30))
    .to_rfc3339();
    let maintenance_envelope = json!({
        "header":{"revision_id":maintenance_deleted_revision},
        "nonce":"maintenance-nonce",
        "ciphertext":"maintenance-secret",
        "signature":"maintenance-signature"
    });
    sqlx::query(
        "INSERT INTO record_versions( \
                 vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq, \
                 device_id,operation,created_at,restore_until \
             ) VALUES(?,?,?,NULL,?,'maintenance-digest',?,?,'delete',?,?)",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .bind(&maintenance_deleted_revision)
    .bind(maintenance_envelope.to_string())
    .bind(maintenance_deleted_seq)
    .bind(&device_id)
    .bind(&maintenance_deleted_at)
    .bind(&maintenance_restore_until)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) \
             VALUES(?,?,?,1,?)",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .bind(&maintenance_deleted_revision)
    .bind(maintenance_deleted_seq)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO record_graveyard(vault_id,record_id,deleted_revision,deleted_seq) \
             VALUES(?,?,?,?)",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .bind(&maintenance_deleted_revision)
    .bind(maintenance_deleted_seq)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
            "INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) \
             VALUES(?,?,'delete',?,?,?,?)",
        )
        .bind(&vault_id)
        .bind(maintenance_deleted_seq)
        .bind(&maintenance_record_id)
        .bind(&maintenance_deleted_revision)
        .bind(maintenance_envelope.to_string())
        .bind(&maintenance_deleted_at)
        .execute(&state.db)
        .await
        .unwrap();
    let maintenance_snapshot_id = Uuid::new_v4().to_string();
    let maintenance_snapshot_item = json!({
        "kind":"head",
        "record_id":maintenance_record_id,
        "envelope":maintenance_envelope
    });
    let maintenance_snapshot_manifest = json!([maintenance_snapshot_item]).to_string();
    let maintenance_snapshot_item_json = maintenance_snapshot_item.to_string();
    sqlx::query(
        "INSERT INTO snapshots( \
                 snapshot_id,vault_id,requested_by,high_watermark,conflict_high_watermark, \
                 manifest_json,snapshot_item_count,snapshot_manifest_format,expires_at,created_at, \
                 server_generation \
             ) VALUES(?,?,?,?,0,?,1,'paged',?,?,?)",
    )
    .bind(&maintenance_snapshot_id)
    .bind(&vault_id)
    .bind(&user_id)
    .bind(maintenance_deleted_seq)
    .bind(&maintenance_snapshot_manifest)
    .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
    .bind(now_rfc3339())
    .bind(&state.instance.generation)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO snapshot_items(snapshot_id,record_id,item_json) VALUES(?,?,?)")
        .bind(&maintenance_snapshot_id)
        .bind(&maintenance_record_id)
        .bind(&maintenance_snapshot_item_json)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("UPDATE vault_counters SET last_committed_seq=? WHERE vault_id=?")
        .bind(maintenance_deleted_seq)
        .bind(&vault_id)
        .execute(&state.db)
        .await
        .unwrap();

    let maintenance_guard = crate::acquire_instance_maintenance_lock(&state)
        .await
        .unwrap();
    let maintenance_deleted_seq_text = maintenance_deleted_seq.to_string();
    let mut mismatched_state = state.clone();
    let mut mismatched_config = (*state.config).clone();
    mismatched_config.data_dir = data_dir.join("other-instance");
    mismatched_state.config = Arc::new(mismatched_config);
    let mismatched_guard = crate::record_purge::purge_record_sqlite_maintenance(
        &mismatched_state,
        &maintenance_guard,
        &vault_id,
        &maintenance_record_id,
        &maintenance_deleted_revision,
        &maintenance_deleted_seq_text,
    )
    .await
    .unwrap_err();
    assert_eq!(
        mismatched_guard.status,
        StatusCode::INTERNAL_SERVER_ERROR,
        "maintenance guard from another instance must fail before purge"
    );

    let not_opted_in = crate::record_purge::purge_record_sqlite_maintenance(
        &state,
        &maintenance_guard,
        &vault_id,
        &maintenance_record_id,
        &maintenance_deleted_revision,
        &maintenance_deleted_seq_text,
    )
    .await
    .unwrap_err();
    assert_eq!(not_opted_in.status, StatusCode::CONFLICT);
    assert_eq!(not_opted_in.body.code, "RECORD_AUTO_PURGE_NOT_ENABLED");
    let untouched: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT last_committed_seq FROM vault_counters WHERE vault_id=?), \
                    (SELECT COUNT(*) FROM record_redactions WHERE vault_id=? AND record_id=?)",
    )
    .bind(&vault_id)
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(untouched, (maintenance_deleted_seq, 0));
    sqlx::query(
        "UPDATE record_graveyard SET auto_purge_enabled=1,auto_purge_revision=1 \
             WHERE vault_id=? AND record_id=? AND deleted_revision=? AND deleted_seq=?",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .bind(&maintenance_deleted_revision)
    .bind(maintenance_deleted_seq)
    .execute(&state.db)
    .await
    .unwrap();

    let missing_capability = crate::record_purge::purge_record_sqlite_maintenance(
        &state,
        &maintenance_guard,
        &vault_id,
        &maintenance_record_id,
        &maintenance_deleted_revision,
        &maintenance_deleted_seq_text,
    )
    .await
    .unwrap_err();
    assert_eq!(missing_capability.status, StatusCode::CONFLICT);
    assert_eq!(
        missing_capability.body.code, "VAULT_REDACTION_CAPABILITY_REQUIRED",
        "maintenance must enforce the same active-device capability gate"
    );

    // The Owner endpoint above intentionally invalidated its report when
    // a later retry omitted the redaction marker. Publish a newer signed
    // report for the successful Maintenance case; the service path still
    // rechecks the reports under its writer fence.
    let mut refreshed_owner_report = capability_payload(&device_id);
    refreshed_owner_report["revision"] = json!(2);
    let refreshed_owner_signature = URL_SAFE_NO_PAD.encode(
        owner_key
            .sign(&crate::jcs(&refreshed_owner_report).unwrap())
            .to_bytes(),
    );
    sqlx::query(
        "UPDATE device_redaction_capability_reports \
             SET revision=2,sync_redaction_version=1,signature=?,updated_at=?,invalidated_at=NULL \
             WHERE device_id=? AND user_id=?",
    )
    .bind(refreshed_owner_signature)
    .bind(now_rfc3339())
    .bind(&device_id)
    .bind(&user_id)
    .execute(&state.db)
    .await
    .unwrap();

    let maintenance_purge = || {
        crate::record_purge::purge_record_sqlite_maintenance(
            &state,
            &maintenance_guard,
            &vault_id,
            &maintenance_record_id,
            &maintenance_deleted_revision,
            &maintenance_deleted_seq_text,
        )
    };

    // Outbox failure occurs after all purge mutations in this transaction;
    // it must roll back the counter, redaction, and tombstone scrubbing.
    sqlx::query("CREATE TRIGGER reject_maintenance_purge_outbox BEFORE INSERT ON notification_push_outbox BEGIN SELECT RAISE(ABORT,'injected maintenance purge outbox failure'); END")
            .execute(&state.db)
            .await
            .unwrap();
    let outbox_error = maintenance_purge().await.unwrap_err();
    assert_eq!(outbox_error.status, StatusCode::INTERNAL_SERVER_ERROR);
    sqlx::query("DROP TRIGGER reject_maintenance_purge_outbox")
        .execute(&state.db)
        .await
        .unwrap();
    assert_failed_maintenance_purge_preserves_fixture(
        &state,
        &vault_id,
        &maintenance_record_id,
        &maintenance_deleted_revision,
        maintenance_deleted_seq,
        &maintenance_envelope.to_string(),
        &maintenance_snapshot_id,
        &maintenance_snapshot_manifest,
        &maintenance_snapshot_item_json,
    )
    .await;

    // Audit failure happens after outbox enqueue and must roll back both.
    sqlx::query("CREATE TRIGGER reject_maintenance_purge_audit BEFORE INSERT ON audit_events WHEN NEW.action='vault.record_purged' AND NEW.source='maintenance' BEGIN SELECT RAISE(ABORT,'injected maintenance purge audit failure'); END")
            .execute(&state.db)
            .await
            .unwrap();
    let audit_error = maintenance_purge().await.unwrap_err();
    assert_eq!(audit_error.status, StatusCode::INTERNAL_SERVER_ERROR);
    sqlx::query("DROP TRIGGER reject_maintenance_purge_audit")
        .execute(&state.db)
        .await
        .unwrap();
    assert_failed_maintenance_purge_preserves_fixture(
        &state,
        &vault_id,
        &maintenance_record_id,
        &maintenance_deleted_revision,
        maintenance_deleted_seq,
        &maintenance_envelope.to_string(),
        &maintenance_snapshot_id,
        &maintenance_snapshot_manifest,
        &maintenance_snapshot_item_json,
    )
    .await;

    let maintenance_result = maintenance_purge().await.unwrap();
    assert_eq!(maintenance_result["status"], "purged");
    assert_eq!(maintenance_result["already_purged"], false);
    let consumed_opt_in: (i64, i64) = sqlx::query_as(
        "SELECT auto_purge_enabled,auto_purge_revision FROM record_graveyard \
             WHERE vault_id=? AND record_id=?",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(consumed_opt_in, (0, 2));
    let maintenance_proof = maintenance_result["redaction"].clone();
    assert_eq!(
        maintenance_proof["redaction_seq"],
        (maintenance_deleted_seq + 1).to_string()
    );
    assert_redaction_proof_signature(&maintenance_proof);

    let maintenance_audit: (Option<String>, Option<String>, String, i64) = sqlx::query_as(
        "SELECT actor_user_id,actor_device_id,source,COUNT(*) \
                 FROM audit_events WHERE scope_type='vault' AND scope_id=? \
                   AND action='vault.record_purged' AND resource_id=? \
                 GROUP BY actor_user_id,actor_device_id,source",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(maintenance_audit, (None, None, "maintenance".to_owned(), 1));
    let maintenance_pushes: (Option<i64>, i64) = sqlx::query_as(
            "SELECT \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-source-endpoint'), \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-peer-endpoint')",
        )
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        maintenance_pushes,
        (Some(1), 2),
        "maintenance must wake both the source device endpoint and every peer endpoint"
    );

    let maintenance_retry = maintenance_purge().await.unwrap();
    assert_eq!(maintenance_retry["already_purged"], true);
    assert_eq!(
        maintenance_retry["redaction"]["redaction_id"],
        maintenance_proof["redaction_id"]
    );
    let retry_audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE scope_type='vault' AND scope_id=? \
             AND action='vault.record_purged' AND resource_id=? AND source='maintenance'",
    )
    .bind(&vault_id)
    .bind(&maintenance_record_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    let retry_pushes: (i64, i64) = sqlx::query_as(
            "SELECT \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-source-endpoint'), \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-peer-endpoint')",
        )
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        retry_audit_count, 1,
        "retry must not duplicate its audit row"
    );
    assert_eq!(retry_pushes, (1, 2), "retry must not duplicate push hints");
    drop(maintenance_guard);

    state.db.close().await;
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

async fn assert_failed_maintenance_purge_preserves_fixture(
    state: &crate::AppState,
    vault_id: &str,
    record_id: &str,
    deleted_revision_id: &str,
    deleted_seq: i64,
    envelope: &str,
    snapshot_id: &str,
    snapshot_manifest: &str,
    snapshot_item_json: &str,
) {
    let purge_state: (
            i64,
            i64,
            String,
            String,
            String,
            String,
            String,
            i64,
            String,
            i64,
            i64,
            i64,
        ) = sqlx::query_as(
            "SELECT c.last_committed_seq, \
                    (SELECT COUNT(*) FROM record_heads WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT envelope FROM record_versions \
                     WHERE vault_id=?1 AND record_id=?2 AND revision_id=?3), \
                    (SELECT event_type FROM change_events \
                     WHERE vault_id=?1 AND record_id=?2 AND commit_seq=?4), \
                    (SELECT revision_id FROM change_events \
                     WHERE vault_id=?1 AND record_id=?2 AND commit_seq=?4), \
                    (SELECT envelope FROM change_events \
                     WHERE vault_id=?1 AND record_id=?2 AND commit_seq=?4), \
                    (SELECT deleted_revision FROM record_graveyard \
                     WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT deleted_seq FROM record_graveyard \
                     WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT CAST(auto_purge_enabled AS TEXT)||':'||CAST(auto_purge_revision AS TEXT) \
                     FROM record_graveyard WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT COUNT(*) FROM record_redacted_revisions \
                     WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT COUNT(*) FROM record_redactions \
                     WHERE vault_id=?1 AND record_id=?2), \
                    (SELECT COUNT(*) FROM audit_events \
                     WHERE scope_type='vault' AND scope_id=?1 \
                       AND action='vault.record_purged' AND resource_id=?2 \
                       AND source='maintenance') \
             FROM vault_counters c WHERE c.vault_id=?1",
        )
        .bind(vault_id)
        .bind(record_id)
        .bind(deleted_revision_id)
        .bind(deleted_seq)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        purge_state,
        (
            deleted_seq,
            1,
            envelope.to_owned(),
            "delete".to_owned(),
            deleted_revision_id.to_owned(),
            envelope.to_owned(),
            deleted_revision_id.to_owned(),
            deleted_seq,
            "1:1".to_owned(),
            0,
            0,
            0,
        ),
        "failed purge must preserve the tombstone, payloads, redaction index, and audit"
    );

    let snapshot_state: (String, i64, String, Option<String>, i64, Option<String>) =
        sqlx::query_as(
            "SELECT manifest_json,snapshot_item_count,snapshot_manifest_format,redacted_at, \
                        (SELECT COUNT(*) FROM snapshot_items WHERE snapshot_id=?), \
                        (SELECT item_json FROM snapshot_items WHERE snapshot_id=?) \
                 FROM snapshots WHERE snapshot_id=?",
        )
        .bind(snapshot_id)
        .bind(snapshot_id)
        .bind(snapshot_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        snapshot_state,
        (
            snapshot_manifest.to_owned(),
            1,
            "paged".to_owned(),
            None,
            1,
            Some(snapshot_item_json.to_owned()),
        ),
        "failed purge must preserve the active snapshot manifest and item"
    );

    let push_state: (Option<i64>, Option<i64>) = sqlx::query_as(
            "SELECT \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-source-endpoint'), \
                (SELECT requested_seq FROM notification_push_outbox WHERE endpoint_id='purge-peer-endpoint')",
        )
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(push_state, (None, Some(1)));
}
