use super::*;

#[tokio::test]
async fn reference_racing_external_gc_is_rejected_and_outbox_quarantines_inconsistent_ref() {
    let (mut state, data_dir) = test_state("object-s3-delete-reference-race").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let object = Uuid::new_v4().to_string();
    let upload = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;

    let fixture = crate::object_store::test_support::S3Fixture::start().await;
    let pause = Arc::new(crate::recovery::TestPause::new());
    let store = fixture.store_with_delete_pause(pause.clone());
    let (key, store_id) = store
        .object_key(&state.instance.instance_id, &vault, &object, &upload)
        .unwrap();
    let bytes = b"race-safe external object";
    let digest = crate::sha256_hex(bytes);
    store
        .put_immutable(&key, bytes, bytes.len() as i64, &digest)
        .await
        .unwrap();
    sqlx::query(
            "INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after,storage_backend,storage_key,storage_store_id,storage_state) \
             VALUES(?,?,X'',?,?,? ,?,'s3',?,?,'available')",
        )
        .bind(&vault)
        .bind(&object)
        .bind(bytes.len() as i64)
        .bind(&digest)
        .bind(now_rfc3339())
        .bind(chrono::Utc::now().timestamp() - 1)
        .bind(&key)
        .bind(&store_id)
        .execute(&state.db)
        .await
        .unwrap();
    state.object_store = store;

    let maintenance_state = state.clone();
    let maintenance =
        tokio::spawn(async move { compact_expired_history(&maintenance_state).await });
    pause.wait_until_reached().await;

    // The public sync helper takes the writer lock before checking state,
    // sees `deleting`, and never commits a new reference.
    let mut reference_tx = state.db.begin().await.unwrap();
    let result = persist_object_references_tx(
        &mut reference_tx,
        &vault,
        "race-revision",
        std::slice::from_ref(&object),
    )
    .await;
    assert_eq!(
        result.unwrap_err().body.code,
        "OBJECT_REFERENCE_UNAVAILABLE"
    );
    reference_tx.rollback().await.unwrap();

    // Simulate a legacy writer bypassing the availability check while
    // the provider DELETE has completed but catalogue finalization has
    // not. The worker must retain both row and tombstone in quarantine.
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
        .bind(&vault)
        .bind("legacy-racing-revision")
        .bind(&object)
        .execute(&state.db)
        .await
        .unwrap();
    pause.release();
    maintenance.await.unwrap().unwrap();

    let object_state: String = sqlx::query_scalar(
        "SELECT storage_state FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(object_state, "deleting");
    let queue_state: String = sqlx::query_scalar(
        "SELECT state FROM object_delete_queue WHERE storage_key=? AND storage_store_id=?",
    )
    .bind(&key)
    .bind(&store_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(queue_state, "quarantined");
    let _ = std::fs::remove_dir_all(data_dir);
}

#[tokio::test]
async fn reference_racing_filesystem_gc_is_rejected_and_outbox_quarantines_inconsistent_ref() {
    use std::os::unix::fs::PermissionsExt;

    let (mut state, data_dir) = test_state("object-filesystem-delete-reference-race").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let object = Uuid::new_v4().to_string();
    let upload = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;

    let object_root =
        std::env::temp_dir().join(format!("atermius-filesystem-race-{}", Uuid::new_v4()));
    std::fs::create_dir(&object_root).unwrap();
    std::fs::set_permissions(&object_root, std::fs::Permissions::from_mode(0o700)).unwrap();
    let pause = Arc::new(crate::recovery::TestPause::new());
    let store = crate::object_store::ObjectStore::filesystem_for_test_with_delete_pause(
        &object_root,
        pause.clone(),
    );
    let (key, store_id) = store
        .object_key(&state.instance.instance_id, &vault, &object, &upload)
        .unwrap();
    let bytes = b"race-safe filesystem object";
    let digest = crate::sha256_hex(bytes);
    store
        .put_immutable(&key, bytes, bytes.len() as i64, &digest)
        .await
        .unwrap();
    sqlx::query(
            "INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after,storage_backend,storage_key,storage_store_id,storage_state) \
             VALUES(?,?,X'',?,?,? ,?,'filesystem',?,?,'available')",
        )
        .bind(&vault)
        .bind(&object)
        .bind(bytes.len() as i64)
        .bind(&digest)
        .bind(now_rfc3339())
        .bind(chrono::Utc::now().timestamp() - 1)
        .bind(&key)
        .bind(&store_id)
        .execute(&state.db)
        .await
        .unwrap();
    state.object_store = store;

    let maintenance_state = state.clone();
    let maintenance =
        tokio::spawn(async move { compact_expired_history(&maintenance_state).await });
    pause.wait_until_reached().await;

    let mut reference_tx = state.db.begin().await.unwrap();
    let result = persist_object_references_tx(
        &mut reference_tx,
        &vault,
        "race-revision",
        std::slice::from_ref(&object),
    )
    .await;
    assert_eq!(
        result.unwrap_err().body.code,
        "OBJECT_REFERENCE_UNAVAILABLE"
    );
    reference_tx.rollback().await.unwrap();

    // Simulate a legacy writer bypassing the availability check after the
    // local unlink but before catalogue finalization; keep the outbox and
    // deleting catalogue row for operator repair.
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
        .bind(&vault)
        .bind("legacy-racing-revision")
        .bind(&object)
        .execute(&state.db)
        .await
        .unwrap();
    pause.release();
    maintenance.await.unwrap().unwrap();

    let object_state: String = sqlx::query_scalar(
        "SELECT storage_state FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(object_state, "deleting");
    let queue_state: String = sqlx::query_scalar(
        "SELECT state FROM object_delete_queue WHERE storage_key=? AND storage_store_id=?",
    )
    .bind(&key)
    .bind(&store_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(queue_state, "quarantined");
    let _ = std::fs::remove_dir_all(&object_root);
    let _ = std::fs::remove_dir_all(data_dir);
}

#[tokio::test]
async fn filesystem_delete_outbox_survives_transient_io_failure_and_retries() {
    use std::os::unix::fs::PermissionsExt;

    let (mut state, data_dir) = test_state("object-filesystem-delete-retry").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let object = Uuid::new_v4().to_string();
    let upload = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;

    let object_root =
        std::env::temp_dir().join(format!("atermius-filesystem-retry-{}", Uuid::new_v4()));
    std::fs::create_dir(&object_root).unwrap();
    std::fs::set_permissions(&object_root, std::fs::Permissions::from_mode(0o700)).unwrap();
    let store = crate::object_store::ObjectStore::filesystem_for_test_with_transient_delete_failure(
        &object_root,
    );
    let (key, store_id) = store
        .object_key(&state.instance.instance_id, &vault, &object, &upload)
        .unwrap();
    let bytes = b"retryable filesystem object";
    let digest = crate::sha256_hex(bytes);
    store
        .put_immutable(&key, bytes, bytes.len() as i64, &digest)
        .await
        .unwrap();
    sqlx::query(
            "INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after,storage_backend,storage_key,storage_store_id,storage_state) \
             VALUES(?,?,X'',?,?,? ,?,'filesystem',?,?,'available')",
        )
        .bind(&vault)
        .bind(&object)
        .bind(bytes.len() as i64)
        .bind(&digest)
        .bind(now_rfc3339())
        .bind(chrono::Utc::now().timestamp() - 1)
        .bind(&key)
        .bind(&store_id)
        .execute(&state.db)
        .await
        .unwrap();
    state.object_store = store;

    compact_expired_history(&state).await.unwrap();
    let retained: (String, String, i64) = sqlx::query_as(
            "SELECT b.storage_state,q.state,b.size FROM blob_objects b JOIN object_delete_queue q \
             ON q.storage_backend=b.storage_backend AND q.storage_key=b.storage_key AND q.storage_store_id=b.storage_store_id \
             WHERE b.vault_id=? AND b.object_id=?",
        )
        .bind(&vault)
        .bind(&object)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        retained,
        (
            "deleting".to_owned(),
            "retry_wait".to_owned(),
            bytes.len() as i64
        )
    );

    sqlx::query("UPDATE object_delete_queue SET next_attempt_at=0 WHERE storage_key=?")
        .bind(&key)
        .execute(&state.db)
        .await
        .unwrap();
    state
        .object_store
        .drain_delete_queue(&state.db, chrono::Utc::now().timestamp(), 100)
        .await
        .unwrap();
    let remaining: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault)
            .bind(&object)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let queued: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM object_delete_queue WHERE storage_key=? AND storage_store_id=?",
    )
    .bind(&key)
    .bind(&store_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(remaining, 0);
    assert_eq!(queued, 0);
    assert!(!object_root.join(key).exists());

    let _ = std::fs::remove_dir_all(&object_root);
    let _ = std::fs::remove_dir_all(data_dir);
}

#[test]
fn object_refs_must_be_optional_or_strictly_sorted_canonical_uuids() {
    assert!(parse_object_refs(&json!({})).unwrap().is_empty());
    assert!(
        parse_object_refs(&json!({"object_refs":[]}))
            .unwrap()
            .is_empty()
    );
    let sorted = vec![
        Uuid::from_u128(1).to_string(),
        Uuid::from_u128(2).to_string(),
    ];
    assert_eq!(
        parse_object_refs(&json!({"object_refs":sorted.clone()})).unwrap(),
        sorted
    );
    let exactly_max = (1..=1024)
        .map(|value| Uuid::from_u128(value).to_string())
        .collect::<Vec<_>>();
    let maximum_header = json!({"object_refs":exactly_max});
    assert!(maximum_header.to_string().len() < 64 * 1024);
    assert_eq!(parse_object_refs(&maximum_header).unwrap().len(), 1024);

    let invalid_headers = [
        json!({"object_refs":null}),
        json!({"object_refs":[1]}),
        json!({"object_refs":["not-a-uuid"]}),
        json!({"object_refs":["00000000-0000-0000-0000-000000000002","00000000-0000-0000-0000-000000000001"]}),
        json!({"object_refs":["00000000-0000-0000-0000-000000000001","00000000-0000-0000-0000-000000000001"]}),
        json!({"object_refs":["00000000-0000-0000-0000-00000000000A"]}),
    ];
    for header in invalid_headers {
        let error = parse_object_refs(&header).unwrap_err();
        assert_eq!(error.status, StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(error.body.code, "INVALID_ENVELOPE");
    }

    let too_many = (1..=1025)
        .map(|value| Uuid::from_u128(value).to_string())
        .collect::<Vec<_>>();
    let error = parse_object_refs(&json!({"object_refs":too_many})).unwrap_err();
    assert_eq!(error.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(error.body.code, "INVALID_ENVELOPE");
}

fn generated_object_refs_header(state: &mut u64) -> Value {
    match next_test_value(state) % 7 {
        0 => json!({"unrelated": next_test_value(state)}),
        1 => json!({"object_refs": null}),
        2 => json!({"object_refs": "not-an-array"}),
        kind @ 3..=5 => {
            let count = (next_test_value(state) % 12) as usize;
            let base = (next_test_value(state) as u128) & 0x0000_ffff_ffff_ffff;
            let mut ids = (0..count)
                .map(|offset| Uuid::from_u128(base + offset as u128).to_string())
                .collect::<Vec<_>>();
            match kind {
                4 => ids.reverse(),
                5 if !ids.is_empty() => ids.push(ids[0].clone()),
                _ => {}
            }
            json!({"object_refs": ids})
        }
        _ => {
            let count = (next_test_value(state) % 20) as usize;
            let entries = (0..count)
                .map(|_| match next_test_value(state) % 5 {
                    0 => json!(Uuid::from_u128(next_test_value(state) as u128).to_string()),
                    1 => json!(format!("not-a-uuid-{}", next_test_value(state))),
                    2 => json!(next_test_value(state)),
                    3 => Value::Null,
                    _ => json!(
                        Uuid::from_u128(next_test_value(state) as u128)
                            .to_string()
                            .to_uppercase()
                    ),
                })
                .collect::<Vec<_>>();
            json!({"object_refs": entries})
        }
    }
}

fn expected_object_refs(header: &Value) -> Option<Vec<String>> {
    let Some(value) = header.get("object_refs") else {
        return Some(Vec::new());
    };
    let refs = value.as_array()?;
    if refs.len() > MAX_OBJECT_REFS {
        return None;
    }
    let mut expected = Vec::with_capacity(refs.len());
    let mut previous: Option<&str> = None;
    for item in refs {
        let id = item.as_str()?;
        if !crate::is_canonical_uuid(id) || previous.is_some_and(|prior| prior >= id) {
            return None;
        }
        expected.push(id.to_owned());
        previous = Some(id);
    }
    Some(expected)
}

#[test]
fn generated_sync_object_refs_headers_preserve_canonical_order_and_bounds() {
    let mut state = 0x4d59_5df4_d0f3_3173;
    for sample in 0..4096 {
        let header = generated_object_refs_header(&mut state);
        let expected = expected_object_refs(&header);
        let actual = parse_object_refs(&header);
        match (expected, actual) {
            (Some(expected), Ok(actual)) => assert_eq!(actual, expected, "sample {sample}"),
            (None, Err(error)) => {
                assert_eq!(
                    error.status,
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "sample {sample}"
                );
                assert_eq!(error.body.code, "INVALID_ENVELOPE", "sample {sample}");
            }
            (expected, actual) => panic!(
                "sync object_refs parser disagreed with its generated invariant at sample {sample}: expected {expected:?}, actual {actual:?}"
            ),
        }
    }
}

#[tokio::test]
async fn object_refs_reject_missing_foreign_and_open_objects_atomically() {
    let (state, data_dir) = test_state("object-refs-atomic").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let other_vault = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,created_at) VALUES(?,?,?)")
        .bind(&other_vault)
        .bind(&user)
        .bind(now_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();

    let foreign_object = Uuid::new_v4().to_string();
    let open_object = Uuid::new_v4().to_string();
    let missing_object = Uuid::new_v4().to_string();
    let past = chrono::Utc::now().timestamp() - 100;
    sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after) VALUES(?,?,x'01',1,'hash',?,?)")
            .bind(&other_vault)
            .bind(&foreign_object)
            .bind(now_rfc3339())
            .bind(past)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?, ?,1,'hash',1048576,'open',?,?)")
            .bind(Uuid::new_v4().to_string())
            .bind(&vault)
            .bind(&user)
            .bind(&open_object)
            .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
            .bind(now_rfc3339())
            .execute(&state.db)
            .await
            .unwrap();

    for (commit_seq, unavailable) in [
        (1_i64, foreign_object),
        (2_i64, open_object),
        (3_i64, missing_object),
    ] {
        let record_id = Uuid::new_v4().to_string();
        let revision_id = Uuid::new_v4().to_string();
        let op_id = Uuid::new_v4().to_string();
        let mut tx = state.db.begin().await.unwrap();
        // Mimic the record/event/head/receipt writes which must be rolled
        // back as a unit if reference validation fails.
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,'{}','digest',?,'device','create',?)")
                .bind(&vault)
                .bind(&record_id)
                .bind(&revision_id)
                .bind(commit_seq)
                .bind(now_rfc3339())
                .execute(&mut *tx)
                .await
                .unwrap();
        sqlx::query("INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) VALUES(?,?,?,0,?)")
                .bind(&vault)
                .bind(&record_id)
                .bind(&revision_id)
                .bind(commit_seq)
                .execute(&mut *tx)
                .await
                .unwrap();
        sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) VALUES(?,?,'create',?,?,'{}',?)")
                .bind(&vault)
                .bind(commit_seq)
                .bind(&record_id)
                .bind(&revision_id)
                .bind(now_rfc3339())
                .execute(&mut *tx)
                .await
                .unwrap();
        sqlx::query("INSERT INTO op_receipts(vault_id,op_id,device_id,device_seq,request_digest,record_id,revision_id,commit_seq) VALUES(?,?,'device',?,'digest',?,?,?)")
                .bind(&vault)
                .bind(&op_id)
                .bind(commit_seq.to_string())
                .bind(&record_id)
                .bind(&revision_id)
                .bind(commit_seq)
                .execute(&mut *tx)
                .await
                .unwrap();
        sqlx::query("INSERT INTO batch_receipts(vault_id,device_id,batch_id,request_digest,response_json) VALUES(?,'device',?,'digest','{}')")
                .bind(&vault)
                .bind(Uuid::new_v4().to_string())
                .execute(&mut *tx)
                .await
                .unwrap();

        let error = persist_object_references_tx(&mut tx, &vault, &revision_id, &[unavailable])
            .await
            .unwrap_err();
        assert_eq!(error.status, StatusCode::CONFLICT);
        assert_eq!(error.body.code, "OBJECT_REFERENCE_UNAVAILABLE");
        tx.rollback().await.unwrap();

        for table in [
            "record_versions",
            "record_heads",
            "change_events",
            "op_receipts",
            "batch_receipts",
            "object_references",
        ] {
            let count: i64 =
                sqlx::query_scalar(&format!("SELECT COUNT(*) FROM {table} WHERE vault_id=?"))
                    .bind(&vault)
                    .fetch_one(&state.db)
                    .await
                    .unwrap();
            assert_eq!(count, 0, "failed object reference must roll back {table}");
        }
    }

    let available_object = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after) VALUES(?,?,x'01',1,'hash',?,?)")
            .bind(&vault)
            .bind(&available_object)
            .bind(now_rfc3339())
            .bind(past)
            .execute(&state.db)
            .await
            .unwrap();
    let conflict_id = Uuid::new_v4().to_string();
    let conflict_revision = Uuid::new_v4().to_string();
    let conflict_record = Uuid::new_v4().to_string();
    let mut tx = state.db.begin().await.unwrap();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,envelope,digest,device_id,created_at) VALUES(?,?,?,'{}','digest','device',?)")
            .bind(&conflict_id)
            .bind(&vault)
            .bind(&conflict_record)
            .bind(now_rfc3339())
            .execute(&mut *tx)
            .await
            .unwrap();
    let refs = vec![available_object.clone()];
    persist_object_references_tx(&mut tx, &vault, &conflict_revision, &refs)
        .await
        .unwrap();
    persist_object_references_tx(&mut tx, &vault, &conflict_revision, &refs)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let ref_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM object_references WHERE vault_id=? AND revision_id=?",
    )
    .bind(&vault)
    .bind(&conflict_revision)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(ref_count, 1, "reference insertion is idempotent");
    let gc_after: Option<i64> =
        sqlx::query_scalar("SELECT gc_after FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault)
            .bind(&available_object)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(gc_after, None, "a conflict reference cancels GC");

    compact_expired_history(&state).await.unwrap();
    let still_present: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault)
            .bind(&available_object)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(still_present, 1, "conflict-referenced objects are retained");

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
