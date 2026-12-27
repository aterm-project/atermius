use super::*;

async fn conflict_idempotency_tx(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    vault: &str,
    device: &str,
    op_id: &str,
    request_digest: &str,
) -> Result<Option<String>, ApiError> {
    let existing = sqlx::query(
        "SELECT conflict_id,digest FROM conflicts WHERE vault_id=? AND device_id=? AND op_id=?",
    )
    .bind(vault)
    .bind(device)
    .bind(op_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?
    .map(|row| {
        (
            row.get::<String, _>("conflict_id"),
            row.get::<String, _>("digest"),
        )
    });
    conflict_idempotency_retry(existing, request_digest)
}

#[test]
fn conflict_changes_query_requires_canonical_sequence_and_generation_checkpoint() {
    let initial = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: None,
        limit: None,
        server_generation: None,
    })
    .unwrap();
    assert_eq!(initial.after_seq, 0);
    assert_eq!(initial.after_seq_wire, "0");
    assert_eq!(initial.limit, 100);

    let checkpoint_generation = Uuid::new_v4().to_string();
    let continuation = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: Some("9007199254740993".to_owned()),
        limit: Some("500".to_owned()),
        server_generation: Some(checkpoint_generation.clone()),
    })
    .unwrap();
    assert_eq!(continuation.after_seq_wire, "9007199254740993");
    assert_eq!(continuation.limit, 500);
    assert_eq!(continuation.server_generation, Some(checkpoint_generation));

    for invalid in ["", "00", "+1", "-1", " 1", "1x", "9223372036854775808"] {
        let error = parse_conflict_changes_query(ConflictChangesQuery {
            after_seq: Some(invalid.to_owned()),
            limit: None,
            server_generation: None,
        })
        .unwrap_err();
        assert_eq!(error.status, StatusCode::BAD_REQUEST);
        assert_eq!(error.body.code, "INVALID_AFTER_SEQ");
    }

    let missing_generation = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: Some("1".to_owned()),
        limit: None,
        server_generation: None,
    })
    .unwrap_err();
    assert_eq!(missing_generation.body.code, "SERVER_GENERATION_REQUIRED");
    let zero_checkpoint_missing_generation = parse_conflict_changes_query(ConflictChangesQuery {
        after_seq: Some("0".to_owned()),
        limit: None,
        server_generation: None,
    })
    .unwrap_err();
    assert_eq!(
        zero_checkpoint_missing_generation.body.code,
        "SERVER_GENERATION_REQUIRED"
    );

    for invalid_limit in ["0", "501", "many"] {
        let error = parse_conflict_changes_query(ConflictChangesQuery {
            after_seq: None,
            limit: Some(invalid_limit.to_owned()),
            server_generation: None,
        })
        .unwrap_err();
        assert_eq!(error.body.code, "INVALID_LIMIT");
    }
}

#[tokio::test]
async fn conflict_changes_page_keeps_high_watermark_and_rows_in_one_snapshot() {
    let (state, data_dir) = test_state("conflict-changes-page-snapshot").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = format!("conflict-read-{}", Uuid::new_v4());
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
        "INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,0,1)",
    )
    .bind(&vault_id)
    .execute(&state.db)
    .await
    .unwrap();
    let first_conflict_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,envelope,digest,device_id,created_at,conflict_seq) VALUES(?,?,?,'{\"ciphertext\":\"first\"}','digest',?,?,1)")
            .bind(&first_conflict_id)
            .bind(&vault_id)
            .bind(Uuid::new_v4().to_string())
            .bind(&device_id)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();

    let user = crate::auth::AuthUser {
        user_id,
        device_id: device_id.clone(),
        session_id,
        access_hash: crate::sha256_hex(token.as_bytes()),
        declares_record_schema2: false,
        declares_sync_redaction_v1: true,
    };
    let pause = Arc::new(crate::recovery::TestPause::new());
    let _release_pause = crate::recovery::ReleasePauseOnDrop::new(pause.clone());
    let repository = state.sync_repository.clone();
    let command = crate::sync_repository::ConflictChangesPageCommand {
        user: user.clone(),
        vault_id: vault_id.clone(),
        after_seq: 0,
        after_seq_wire: "0".to_owned(),
        limit: 10,
        server_generation: None,
        generation: state.instance.generation.clone(),
        test_pause: Some(pause.clone()),
    };
    let read = tokio::spawn(async move { repository.read_conflict_changes_page(command).await });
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

    let second_conflict_id = Uuid::new_v4().to_string();
    let mut write = state.db.begin().await.unwrap();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,envelope,digest,device_id,created_at,conflict_seq) VALUES(?,?,?,'{\"ciphertext\":\"second\"}','digest',?,?,2)")
            .bind(&second_conflict_id)
            .bind(&vault_id)
            .bind(Uuid::new_v4().to_string())
            .bind(&device_id)
            .bind(now_rfc3339())
            .execute(&mut *write)
            .await
            .unwrap();
    sqlx::query("UPDATE vault_counters SET last_conflict_seq=2 WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&mut *write)
        .await
        .unwrap();
    write.commit().await.unwrap();

    pause.release();
    let page = read.await.unwrap().unwrap();
    assert_eq!(page["high_watermark"], "1");
    assert_eq!(page["events"].as_array().unwrap().len(), 1);
    assert_eq!(page["events"][0]["conflict_id"], first_conflict_id);
    assert_eq!(page["next_after_seq"], "1");
    assert_eq!(page["has_more"], false);

    let continued = state
        .sync_repository
        .read_conflict_changes_page(crate::sync_repository::ConflictChangesPageCommand {
            user,
            vault_id: vault_id.clone(),
            after_seq: 1,
            after_seq_wire: "1".to_owned(),
            limit: 10,
            server_generation: Some(state.instance.generation.clone()),
            generation: state.instance.generation.clone(),
            test_pause: None,
        })
        .await
        .unwrap();
    assert_eq!(continued["high_watermark"], "2");
    assert_eq!(continued["events"].as_array().unwrap().len(), 1);
    assert_eq!(continued["events"][0]["seq"], "2");
    assert_eq!(continued["events"][0]["conflict_id"], second_conflict_id);

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[test]
fn conflict_resolution_retry_is_idempotent_only_for_same_revision() {
    assert!(!conflict_resolution_retry(None, "revision-a").unwrap());
    assert!(conflict_resolution_retry(Some("revision-a"), "revision-a").unwrap());
    let error = conflict_resolution_retry(Some("revision-a"), "revision-b").unwrap_err();
    assert_eq!(error.status, StatusCode::CONFLICT);
    assert_eq!(error.body.code, "CONFLICT_ALREADY_RESOLVED");
}

#[test]
fn conflict_idempotency_reuses_identical_jcs_digest_and_rejects_changed_content() {
    assert_eq!(conflict_idempotency_retry(None, "digest-a").unwrap(), None);
    assert_eq!(
        conflict_idempotency_retry(
            Some(("conflict-1".to_owned(), "digest-a".to_owned())),
            "digest-a",
        )
        .unwrap(),
        Some("conflict-1".to_owned())
    );
    let error = conflict_idempotency_retry(
        Some(("conflict-1".to_owned(), "digest-a".to_owned())),
        "digest-b",
    )
    .unwrap_err();
    assert_eq!(error.status, StatusCode::CONFLICT);
    assert_eq!(error.body.code, "IDEMPOTENCY_KEY_REUSED");
}

#[tokio::test]
async fn conflict_idempotency_lookup_is_scoped_and_has_no_write_side_effects() {
    let (state, data_dir) = test_state("conflict-idempotency").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let other_vault = Uuid::new_v4().to_string();
    let device = Uuid::new_v4().to_string();
    let op_id = Uuid::new_v4().to_string();
    let conflict_id = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,created_at) VALUES(?,?,?)")
        .bind(&other_vault)
        .bind(&user)
        .bind(now_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq,last_conflict_seq) VALUES(?,0,9),(?,0,0)")
            .bind(&vault)
            .bind(&other_vault)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO conflicts(conflict_id,vault_id,record_id,envelope,digest,device_id,created_at,conflict_seq,op_id) VALUES(?,?,?,'{}','digest-a',?,?,9,?)")
            .bind(&conflict_id)
            .bind(&vault)
            .bind(Uuid::new_v4().to_string())
            .bind(&device)
            .bind(now_rfc3339())
            .bind(&op_id)
            .execute(&state.db)
            .await
            .unwrap();

    let mut tx = state.db.begin().await.unwrap();
    let retry = conflict_idempotency_tx(&mut tx, &vault, &device, &op_id, "digest-a")
        .await
        .unwrap();
    assert_eq!(retry, Some(conflict_id.clone()));
    tx.commit().await.unwrap();

    let counter: i64 =
        sqlx::query_scalar("SELECT last_conflict_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(
        counter, 9,
        "an idempotent lookup must not allocate a sequence"
    );

    let mut tx = state.db.begin().await.unwrap();
    let error = conflict_idempotency_tx(&mut tx, &vault, &device, &op_id, "digest-b")
        .await
        .unwrap_err();
    assert_eq!(error.body.code, "IDEMPOTENCY_KEY_REUSED");
    tx.rollback().await.unwrap();

    let mut tx = state.db.begin().await.unwrap();
    assert_eq!(
        conflict_idempotency_tx(&mut tx, &other_vault, &device, &op_id, "digest-a")
            .await
            .unwrap(),
        None,
        "another vault must not see the existing receipt"
    );
    tx.rollback().await.unwrap();
    let refs: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM object_references WHERE vault_id=?")
        .bind(&vault)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(
        refs, 0,
        "an idempotent lookup must not duplicate references"
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
