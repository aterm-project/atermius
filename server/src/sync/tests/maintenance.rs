use super::*;

#[tokio::test]
async fn maintenance_sweeps_only_due_unreferenced_objects() {
    let (state, data_dir) = test_state("object-gc").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;
    let now_epoch = chrono::Utc::now().timestamp();
    let past = now_epoch - 1;
    let future = now_epoch + 3600;
    let due = Uuid::new_v4().to_string();
    let future_object = Uuid::new_v4().to_string();
    let legacy = Uuid::new_v4().to_string();
    let referenced = Uuid::new_v4().to_string();
    let due_upload = Uuid::new_v4().to_string();
    let future_upload = Uuid::new_v4().to_string();

    for (object_id, gc_after) in [
        (due.as_str(), Some(past)),
        (future_object.as_str(), Some(future)),
        (legacy.as_str(), None),
        (referenced.as_str(), Some(past)),
    ] {
        sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at,gc_after) VALUES(?,?,x'010203',3,'hash',?,?)")
                .bind(&vault)
                .bind(object_id)
                .bind(now_rfc3339())
                .bind(gc_after)
                .execute(&state.db)
                .await
                .unwrap();
    }
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
        .bind(&vault)
        .bind(Uuid::new_v4().to_string())
        .bind(&referenced)
        .execute(&state.db)
        .await
        .unwrap();

    for (upload, object_id) in [(&due_upload, &due), (&future_upload, &future_object)] {
        sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?,?,3,'hash',1048576,'completed','2099-01-01T00:00:00+00:00',?)")
                .bind(upload)
                .bind(&vault)
                .bind(&user)
                .bind(object_id)
                .bind(now_rfc3339())
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO upload_chunks(upload_id,chunk_index,bytes,sha256) VALUES(?,0,x'010203','hash')")
                .bind(upload)
                .execute(&state.db)
                .await
                .unwrap();
    }

    compact_expired_history(&state).await.unwrap();

    let retained: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM blob_objects WHERE vault_id=? AND object_id IN (?,?,?)",
    )
    .bind(&vault)
    .bind(&future_object)
    .bind(&legacy)
    .bind(&referenced)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(
        retained, 3,
        "future, legacy NULL, and referenced objects remain"
    );
    let due_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM blob_objects WHERE vault_id=? AND object_id=?")
            .bind(&vault)
            .bind(&due)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(due_count, 0, "due unreferenced objects are collected");
    let upload_state: String = sqlx::query_scalar("SELECT state FROM uploads WHERE upload_id=?")
        .bind(&due_upload)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(upload_state, "collected");
    let due_chunks: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM upload_chunks WHERE upload_id=?")
            .bind(&due_upload)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(due_chunks, 0);
    let future_chunks: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM upload_chunks WHERE upload_id=?")
            .bind(&future_upload)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(
        future_chunks, 0,
        "terminal completed payloads are reclaimed"
    );
    let retained_quota: i64 =
        sqlx::query_scalar("SELECT COALESCE(SUM(size),0) FROM blob_objects WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(
        retained_quota, 9,
        "collected object bytes leave quota accounting"
    );

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[tokio::test]
async fn maintenance_prunes_contiguous_event_prefix_and_expired_payloads() {
    let data_dir = std::env::temp_dir().join(format!("atermius-history-test-{}", Uuid::new_v4()));
    let config = Config {
        backup_archive_dir: None,
        backup_key_file: None,
        mfa_encryption_key_file: None,
        database_key_file: None,
        backup_retention_count: None,
        backup_replication_env: crate::BackupReplicationEnv::default(),
        data_dir: data_dir.clone(),
        registration_open: false,
        guacd_address: None,
        relay_enabled: false,
        terminal_collaboration_enabled: false,
        relay_max_connections_per_user: 4,
        public_origin: None,
        web_dir: None,
        max_object_bytes: 64 * 1024 * 1024,
        max_request_bytes: 1024 * 1024,
        history_retention_days: 90,
        record_restore_retention_days: 30,
        vault_deletion_grace_seconds: 7 * 24 * 60 * 60,
        account_deletion_grace_seconds: 7 * 24 * 60 * 60,
        audit_retention_days: 365,
        object_gc_grace_seconds: 7 * 24 * 60 * 60,
        record_history_limit: 20,
        admin_usernames: Vec::new(),
        auth_rate_limits: crate::AuthRateLimits::default(),
    };
    let database_url = format!("sqlite://{}/test.db?mode=rwc", data_dir.display());
    let state = open_state(&database_url, config).await.unwrap();
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let created = now_rfc3339();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&user)
        .bind("history@example.test")
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,created_at) VALUES(?,?,?)")
        .bind(&vault)
        .bind(&user)
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq) VALUES(?,3)")
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();

    let timestamps = [
        "2000-01-01T00:00:00+00:00",
        "2099-01-01T00:00:00+00:00",
        "2000-01-01T00:00:00+00:00",
    ];
    for (index, created_at) in timestamps.iter().enumerate() {
        let seq = (index + 1) as i64;
        let record = Uuid::new_v4().to_string();
        let revision = Uuid::new_v4().to_string();
        sqlx::query("INSERT INTO record_versions(vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id,operation,created_at) VALUES(?,?,?,'{}','digest',?,'device','create',?)")
                .bind(&vault)
                .bind(&record)
                .bind(&revision)
                .bind(seq)
                .bind(created_at)
                .execute(&state.db)
                .await
                .unwrap();
        sqlx::query("INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) VALUES(?,?,'create',?,?,'{}',?)")
                .bind(&vault)
                .bind(seq)
                .bind(&record)
                .bind(&revision)
                .bind(created_at)
                .execute(&state.db)
                .await
                .unwrap();
    }
    sqlx::query("INSERT INTO record_graveyard(vault_id,record_id,deleted_revision,deleted_seq) VALUES(?,'graveyard-record','deleted-rev',3)")
            .bind(&vault)
            .execute(&state.db)
            .await
            .unwrap();

    let snapshot_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,manifest_json,expires_at,created_at,server_generation) VALUES(?,?,?,3,'[{\"encrypted\":true}]','2000-01-01T00:00:00+00:00',?,?)")
            .bind(&snapshot_id)
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .bind(&state.instance.generation)
            .execute(&state.db)
            .await
            .unwrap();
    let upload = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?,'object',1,'hash',1048576,'open','2000-01-01T00:00:00+00:00',?)")
            .bind(&upload)
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(
        "INSERT INTO upload_chunks(upload_id,chunk_index,bytes,sha256) VALUES(?,0,x'01','hash')",
    )
    .bind(&upload)
    .execute(&state.db)
    .await
    .unwrap();

    compact_expired_history(&state).await.unwrap();

    let rows =
        sqlx::query("SELECT commit_seq FROM change_events WHERE vault_id=? ORDER BY commit_seq")
            .bind(&vault)
            .fetch_all(&state.db)
            .await
            .unwrap();
    let sequences = rows
        .iter()
        .map(|row| row.get::<i64, _>("commit_seq"))
        .collect::<Vec<_>>();
    assert_eq!(sequences, vec![2, 3]);
    let floor: i64 =
        sqlx::query_scalar("SELECT minimum_available_seq FROM vault_counters WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(floor, 2);
    let revisions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_versions WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(revisions, 3, "immutable revision history remains available");
    let graveyard: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_graveyard WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(graveyard, 1);
    let manifest: String =
        sqlx::query_scalar("SELECT manifest_json FROM snapshots WHERE snapshot_id=?")
            .bind(&snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(manifest, "[]");
    let upload_state: String = sqlx::query_scalar("SELECT state FROM uploads WHERE upload_id=?")
        .bind(&upload)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(upload_state, "expired");
    let chunks: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM upload_chunks WHERE upload_id=?")
        .bind(&upload)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(chunks, 0);

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}

#[tokio::test]
async fn maintenance_payload_bookkeeping_rolls_back_as_one_transaction() {
    let (state, data_dir) = test_state("maintenance-bookkeeping-rollback").await;
    let user = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    insert_user_and_vault(&state, &user, &vault).await;
    let created = now_rfc3339();
    let snapshot_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO snapshots(snapshot_id,vault_id,requested_by,high_watermark,manifest_json,expires_at,created_at,server_generation) VALUES(?,?,?,0,'[{\"encrypted\":true}]','2000-01-01T00:00:00+00:00',?,?)")
            .bind(&snapshot_id)
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .bind(&state.instance.generation)
            .execute(&state.db)
            .await
            .unwrap();
    let upload_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO uploads(upload_id,vault_id,user_id,object_id,expected_size,expected_sha256,chunk_size,state,expires_at,created_at) VALUES(?,?,?,'rollback-object',1,'hash',1048576,'open','2000-01-01T00:00:00+00:00',?)")
            .bind(&upload_id)
            .bind(&vault)
            .bind(&user)
            .bind(&created)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query(
        "INSERT INTO upload_chunks(upload_id,chunk_index,bytes,sha256) VALUES(?,0,x'01','hash')",
    )
    .bind(&upload_id)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO audit_events(scope_type,scope_id,action,resource_type,result,occurred_at,source) VALUES('account',?,'maintenance.fixture','fixture','success',1,'maintenance')")
            .bind(&user)
            .execute(&state.db)
            .await
            .unwrap();
    sqlx::query("CREATE TRIGGER reject_audit_retention_cleanup BEFORE DELETE ON audit_events BEGIN SELECT RAISE(ABORT,'injected maintenance cleanup failure'); END")
            .execute(&state.db)
            .await
            .unwrap();

    assert!(compact_expired_history(&state).await.is_err());

    let manifest: String =
        sqlx::query_scalar("SELECT manifest_json FROM snapshots WHERE snapshot_id=?")
            .bind(&snapshot_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(manifest, "[{\"encrypted\":true}]");
    let upload_state: String = sqlx::query_scalar("SELECT state FROM uploads WHERE upload_id=?")
        .bind(&upload_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(upload_state, "open");
    let chunk_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM upload_chunks WHERE upload_id=?")
            .bind(&upload_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(chunk_count, 1);
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE scope_id=? AND action='maintenance.fixture'",
    )
    .bind(&user)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 1);

    drop(state);
    let _ = tokio::fs::remove_dir_all(data_dir).await;
}
