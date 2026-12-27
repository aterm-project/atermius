use super::*;

#[test]
fn restore_deadline_equality_is_expired_and_purgeable() {
    let deadline = chrono::DateTime::parse_from_rfc3339("2026-10-12T12:00:00Z")
        .unwrap()
        .with_timezone(&chrono::Utc);
    assert!(!super::restore_deadline_elapsed(
        deadline - chrono::Duration::nanoseconds(1),
        deadline
    ));
    assert!(super::restore_deadline_elapsed(deadline, deadline));
    assert!(super::restore_deadline_elapsed(
        deadline + chrono::Duration::nanoseconds(1),
        deadline
    ));
}

#[tokio::test]
async fn sqlite_restore_deadline_is_immutable_across_policy_changes_and_concurrent_writers() {
    let (state, data_dir) = test_state("sqlite-restore-deadline-immutable").await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let token = Uuid::new_v4().to_string();
    let created_at = now_rfc3339();
    let token_hash = crate::sha256_hex(token.as_bytes());
    insert_user_and_vault(&state, &user_id, &vault_id).await;
    sqlx::query(
        "INSERT INTO vault_members(vault_id,user_id,role,state,added_at) \
             VALUES(?,?,'owner','active',?)",
    )
    .bind(&vault_id)
    .bind(&user_id)
    .bind(&created_at)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
            "INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) \
             VALUES(?,?,'deadline-test','signing','encryption',?)",
        )
        .bind(&device_id)
        .bind(&user_id)
        .bind(&created_at)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query(
            "INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) \
             VALUES(?,?,?,?,?,?,?,?,?)",
        )
        .bind(&session_id)
        .bind(&user_id)
        .bind(&device_id)
        .bind(Uuid::new_v4().to_string())
        .bind(&token_hash)
        .bind(crate::sha256_hex(Uuid::new_v4().to_string().as_bytes()))
        .bind((chrono::Utc::now() + chrono::Duration::hours(1)).to_rfc3339())
        .bind((chrono::Utc::now() + chrono::Duration::days(30)).to_rfc3339())
        .bind(&created_at)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vault_counters(vault_id) VALUES(?)")
        .bind(&vault_id)
        .execute(&state.db)
        .await
        .unwrap();

    let user = crate::auth::AuthUser {
        user_id,
        device_id: device_id.clone(),
        session_id,
        access_hash: token_hash,
        declares_record_schema2: false,
        declares_sync_redaction_v1: false,
    };
    let make_operation = |record_id: &str,
                          revision_id: &str,
                          base: Option<&str>,
                          operation: &str,
                          sequence: &str| super::VerifiedOperation {
        record_id: record_id.to_owned(),
        revision_id: revision_id.to_owned(),
        op_id: Uuid::new_v4().to_string(),
        record_schema: 1,
        device_seq: sequence.to_owned(),
        key_epoch: 1,
        membership_version: 1,
        operation: operation.to_owned(),
        base: base.map(str::to_owned),
        object_refs: Vec::new(),
        env: Envelope {
            header: json!({"record_schema":1}),
            nonce: "n".to_owned(),
            ciphertext: "ciphertext".to_owned(),
            signature: "signature".to_owned(),
        },
    };
    let commit =
        |batch_id: &str, operation: super::VerifiedOperation, restore_retention_days: i64| {
            state
                .sync_repository
                .commit_batch(crate::sync_repository::PushCommit {
                    user: user.clone(),
                    vault_id: vault_id.clone(),
                    device_id: device_id.clone(),
                    batch_id: batch_id.to_owned(),
                    request_digest: format!("request-{batch_id}"),
                    operations: vec![operation],
                    restore_retention_days,
                    default_record_history_limit: crate::sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
                    object_gc_grace_seconds: 7 * 24 * 60 * 60,
                })
        };

    let restorable_record = Uuid::new_v4().to_string();
    let first_revision = Uuid::new_v4().to_string();
    let tombstone_revision = Uuid::new_v4().to_string();
    let restored_revision = Uuid::new_v4().to_string();
    commit(
        "deadline-create",
        make_operation(&restorable_record, &first_revision, None, "create", "1"),
        30,
    )
    .await
    .unwrap();
    commit(
        "deadline-delete",
        make_operation(
            &restorable_record,
            &tombstone_revision,
            Some(&first_revision),
            "delete",
            "2",
        ),
        30,
    )
    .await
    .unwrap();
    let (delete_created_at, stored_deadline): (String, Option<String>) = sqlx::query_as(
        "SELECT created_at,restore_until FROM record_versions \
             WHERE vault_id=? AND record_id=? AND revision_id=?",
    )
    .bind(&vault_id)
    .bind(&restorable_record)
    .bind(&tombstone_revision)
    .fetch_one(&state.db)
    .await
    .unwrap();
    let stored_deadline = chrono::DateTime::parse_from_rfc3339(
        stored_deadline
            .as_deref()
            .expect("delete deadline is stored"),
    )
    .unwrap()
    .with_timezone(&chrono::Utc);
    let expected_deadline = chrono::DateTime::parse_from_rfc3339(&delete_created_at)
        .unwrap()
        .with_timezone(&chrono::Utc)
        + chrono::Duration::days(30);
    assert_eq!(stored_deadline, expected_deadline);

    // Simulate a tombstone near the end of its original 30-day window.
    // The new one-day setting says this row would be expired under the
    // old created_at + current-policy calculation, but its stored deadline
    // remains one day in the future.
    let aged_delete_at = chrono::Utc::now() - chrono::Duration::days(29);
    let aged_restore_until = aged_delete_at + chrono::Duration::days(30);
    sqlx::query(
        "UPDATE record_versions SET created_at=?,restore_until=? \
             WHERE vault_id=? AND record_id=? AND revision_id=?",
    )
    .bind(aged_delete_at.to_rfc3339())
    .bind(aged_restore_until.to_rfc3339())
    .bind(&vault_id)
    .bind(&restorable_record)
    .bind(&tombstone_revision)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(aged_delete_at + chrono::Duration::days(1) < chrono::Utc::now());
    assert!(chrono::Utc::now() < aged_restore_until);

    let snapshot = state
        .sync_repository
        .create_snapshot(crate::sync_repository::CreateSnapshotCommand {
            user: user.clone(),
            vault_id: vault_id.clone(),
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    let history = state
        .sync_repository
        .read_history_page(crate::sync_repository::HistoryPageCommand {
            user: user.clone(),
            vault_id: vault_id.clone(),
            snapshot_id: snapshot["snapshot_id"].as_str().unwrap().to_owned(),
            kind: HistoryKind::Revisions,
            raw_cursor: None,
            limit: 10,
            generation: state.instance.generation.clone(),
            cursor_key: *state.cursor_key,
        })
        .await
        .unwrap();
    assert_eq!(
        history["revisions"][1]["restore_until"],
        aged_restore_until.to_rfc3339()
    );

    // A shorter setting after deletion must not shorten the already
    // advertised deadline. Restore and history use the same stored value.
    commit(
        "deadline-restore-shorter-policy",
        make_operation(
            &restorable_record,
            &restored_revision,
            Some(&tombstone_revision),
            "restore",
            "3",
        ),
        1,
    )
    .await
    .unwrap();

    let expired_record = Uuid::new_v4().to_string();
    let expired_live_revision = Uuid::new_v4().to_string();
    let expired_tombstone_revision = Uuid::new_v4().to_string();
    commit(
        "expired-deadline-create",
        make_operation(&expired_record, &expired_live_revision, None, "create", "4"),
        1,
    )
    .await
    .unwrap();
    commit(
        "expired-deadline-delete",
        make_operation(
            &expired_record,
            &expired_tombstone_revision,
            Some(&expired_live_revision),
            "delete",
            "5",
        ),
        1,
    )
    .await
    .unwrap();
    let past_deadline = (chrono::Utc::now() - chrono::Duration::seconds(1)).to_rfc3339();
    sqlx::query(
            "UPDATE record_versions SET restore_until=? WHERE vault_id=? AND record_id=? AND revision_id=?",
        )
        .bind(&past_deadline)
        .bind(&vault_id)
        .bind(&expired_record)
        .bind(&expired_tombstone_revision)
        .execute(&state.db)
        .await
        .unwrap();
    let expired_restore = commit(
        "expired-deadline-restore-longer-policy",
        make_operation(
            &expired_record,
            &Uuid::new_v4().to_string(),
            Some(&expired_tombstone_revision),
            "restore",
            "6",
        ),
        3650,
    )
    .await
    .unwrap_err();
    assert_eq!(expired_restore.body.code, "RECORD_RESTORE_EXPIRED");
    assert_eq!(
        expired_restore.body.details.as_ref().unwrap()["restore_until"],
        past_deadline
    );
    assert_eq!(
        expired_restore.body.details.as_ref().unwrap()["restore_expires_at"],
        past_deadline
    );

    // Two concurrent restores with different current policy values still
    // serialize on the Vault writer fence; exactly one exact CAS wins.
    let concurrent_record = Uuid::new_v4().to_string();
    let concurrent_live_revision = Uuid::new_v4().to_string();
    let concurrent_tombstone_revision = Uuid::new_v4().to_string();
    commit(
        "concurrent-deadline-create",
        make_operation(
            &concurrent_record,
            &concurrent_live_revision,
            None,
            "create",
            "7",
        ),
        30,
    )
    .await
    .unwrap();
    commit(
        "concurrent-deadline-delete",
        make_operation(
            &concurrent_record,
            &concurrent_tombstone_revision,
            Some(&concurrent_live_revision),
            "delete",
            "8",
        ),
        30,
    )
    .await
    .unwrap();
    let first_restore = commit(
        "concurrent-restore-short-policy",
        make_operation(
            &concurrent_record,
            &Uuid::new_v4().to_string(),
            Some(&concurrent_tombstone_revision),
            "restore",
            "9",
        ),
        1,
    );
    let second_restore = commit(
        "concurrent-restore-long-policy",
        make_operation(
            &concurrent_record,
            &Uuid::new_v4().to_string(),
            Some(&concurrent_tombstone_revision),
            "restore",
            "10",
        ),
        3650,
    );
    let (first, second) = tokio::join!(first_restore, second_restore);
    assert_ne!(first.is_ok(), second.is_ok());
    let losing_restore = first.err().or_else(|| second.err()).unwrap();
    assert_eq!(losing_restore.body.code, "RECORD_TOMBSTONED");

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
