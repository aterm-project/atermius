use super::{
    AdminJobListQuery, DiscardRestoreStageRequest, discard_restore_stage, list_jobs,
    validate_admin_job_request_id, validate_restore_job_id,
};
use crate::admin::test_support::{seed_admin_session, test_config, test_state};
use axum::{
    Json,
    extract::{Path, State},
    http::{HeaderMap, HeaderValue, header},
};
use serde_json::Value;
use sqlx::Row;
#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::{fs, io::Write, path::PathBuf, sync::Arc};
use uuid::Uuid;

struct RestoreDiscardFixture {
    state: crate::AppState,
    data_dir: PathBuf,
    archive_dir: PathBuf,
    archive_file: PathBuf,
    stage_dir: PathBuf,
    restore_job_id: String,
    archive_id: String,
    archive_sha256: String,
    owner_id: String,
    owner_device_id: String,
    owner_access: String,
    second_admin_access: String,
    member_access: String,
}

fn bearer_headers(access: &str) -> HeaderMap {
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {access}")).unwrap(),
    );
    headers
}

fn create_private_test_file(path: &PathBuf) -> fs::File {
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    options.mode(0o600);
    options.open(path).unwrap()
}

fn assert_exact_restore_stage_files(stage_dir: &PathBuf) {
    let mut actual = fs::read_dir(stage_dir)
        .unwrap()
        .map(|entry| {
            entry
                .unwrap()
                .file_name()
                .into_string()
                .expect("stage entry names must be UTF-8")
        })
        .collect::<Vec<_>>();
    let mut expected = vec![
        ".atermius-restore-receipt.json".to_owned(),
        "atermius.db".to_owned(),
        "auth-rate-limit.key".to_owned(),
        "instance-ed25519.key".to_owned(),
    ];
    actual.sort();
    expected.sort();
    assert_eq!(actual, expected);
}

async fn restore_discard_fixture() -> RestoreDiscardFixture {
    let (mut state, data_dir) = test_state().await;
    let archive_dir = data_dir.with_file_name(format!(
        "{}-archives",
        data_dir.file_name().unwrap().to_string_lossy()
    ));
    crate::secure_file::create_private_data_dir(&archive_dir).unwrap();
    let key_file = archive_dir.join("backup.key");
    let _key = crate::secure_file::read_or_create_private_key(&key_file).unwrap();
    let source_root = "restore-discard-source-marker";
    let archive_id = Uuid::new_v4().to_string();
    let archive_file = archive_dir.join(format!("{archive_id}.atb"));
    let mut archive = create_private_test_file(&archive_file);
    archive.write_all(source_root.as_bytes()).unwrap();
    archive.sync_all().unwrap();
    drop(archive);
    {
        let config = Arc::make_mut(&mut state.config);
        config.backup_archive_dir = Some(archive_dir.clone());
        config.backup_key_file = Some(key_file);
        config.admin_usernames = vec![
            "restore-discard-owner@example.test".to_owned(),
            "restore-discard-second-admin@example.test".to_owned(),
        ];
    }
    let (owner_id, owner_device_id, owner_access) =
        seed_admin_session(&state, "restore-discard-owner@example.test").await;
    let (_, _, second_admin_access) =
        seed_admin_session(&state, "restore-discard-second-admin@example.test").await;
    let (_, _, member_access) =
        seed_admin_session(&state, "restore-discard-member@example.test").await;

    let restore_job_id = Uuid::new_v4().to_string();
    let request_id = Uuid::new_v4().to_string();
    let timestamp = crate::now_rfc3339();
    let archive_sha256 = "a".repeat(64);
    sqlx::query(
        "INSERT INTO instance_admin_jobs( \
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,archive_id, \
            archive_source,archive_sha256,status,requested_at,started_at,finished_at,result_code \
         ) VALUES(?,?,?,?,'restore',?, 'local',?,'succeeded',?,?,?,'completed')",
    )
    .bind(&restore_job_id)
    .bind(request_id)
    .bind(&owner_id)
    .bind(&owner_device_id)
    .bind(&archive_id)
    .bind(&archive_sha256)
    .bind(&timestamp)
    .bind(&timestamp)
    .bind(&timestamp)
    .execute(&state.db)
    .await
    .unwrap();

    let staging_root = archive_dir.join("restore-staging");
    crate::secure_file::create_private_data_dir(&staging_root).unwrap();
    let stage_dir = staging_root.join(format!("atermius-restore-{restore_job_id}"));
    crate::secure_file::create_private_data_dir(&stage_dir).unwrap();
    let stage_database = stage_dir.join("atermius.db");
    let mut stage_config = test_config(stage_dir.clone());
    stage_config.data_dir = stage_dir.clone();
    let stage_state = crate::open_state(
        &format!("sqlite://{}?mode=rwc", stage_database.display()),
        stage_config,
    )
    .await
    .unwrap();
    let generation = stage_state.instance.generation.clone();
    sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
        .fetch_all(&stage_state.db)
        .await
        .unwrap();
    stage_state.db.close().await;
    for sidecar in [
        stage_dir.join("atermius.db-wal"),
        stage_dir.join("atermius.db-shm"),
    ] {
        if sidecar.exists() {
            fs::remove_file(sidecar).unwrap();
        }
    }
    #[cfg(unix)]
    fs::set_permissions(&stage_database, fs::Permissions::from_mode(0o600)).unwrap();
    let receipt = serde_json::json!({
        "job_id": restore_job_id,
        "archive_id": archive_id,
        "archive_source": "local",
        "archive_sha256": archive_sha256,
        "generation": generation,
    });
    let mut receipt_file =
        create_private_test_file(&stage_dir.join(".atermius-restore-receipt.json"));
    receipt_file
        .write_all(&serde_json::to_vec(&receipt).unwrap())
        .unwrap();
    receipt_file.sync_all().unwrap();
    fs::File::open(&stage_dir).unwrap().sync_all().unwrap();
    sqlx::query(
        "INSERT INTO instance_admin_restore_stages(restore_job_id,generation,status,ready_at) \
         VALUES(?,?,'ready',?)",
    )
    .bind(&restore_job_id)
    .bind(generation)
    .bind(timestamp)
    .execute(&state.db)
    .await
    .unwrap();

    RestoreDiscardFixture {
        state,
        data_dir,
        archive_dir,
        archive_file,
        stage_dir,
        restore_job_id,
        archive_id,
        archive_sha256,
        owner_id,
        owner_device_id,
        owner_access,
        second_admin_access,
        member_access,
    }
}

async fn discard_as(
    fixture: &RestoreDiscardFixture,
    access: &str,
    restore_job_id: &str,
    request_id: &str,
) -> Result<Json<Value>, crate::ApiError> {
    discard_restore_stage(
        State(fixture.state.clone()),
        bearer_headers(access),
        Path(restore_job_id.to_owned()),
        Ok(Json(DiscardRestoreStageRequest {
            request_id: request_id.to_owned(),
        })),
    )
    .await
}

async fn close_restore_discard_fixture(fixture: RestoreDiscardFixture) {
    fixture.state.db.close().await;
    fs::remove_dir_all(fixture.data_dir).unwrap();
    fs::remove_dir_all(fixture.archive_dir).unwrap();
}

#[test]
fn restore_stage_discard_request_is_exact_and_uses_canonical_uuids() {
    let request_id = Uuid::new_v4().to_string();
    assert!(
        serde_json::from_value::<DiscardRestoreStageRequest>(serde_json::json!({
            "request_id": request_id,
        }))
        .is_ok()
    );
    assert!(
        serde_json::from_value::<DiscardRestoreStageRequest>(serde_json::json!({
            "request_id": Uuid::new_v4().to_string(),
            "path": "/tmp/anything",
        }))
        .is_err()
    );
    assert!(
        serde_json::from_value::<DiscardRestoreStageRequest>(serde_json::json!({
            "request_id": 7,
        }))
        .is_err()
    );
    assert!(validate_admin_job_request_id(&request_id).is_ok());
    assert!(validate_admin_job_request_id(&request_id.to_uppercase()).is_err());
    assert!(validate_restore_job_id(&Uuid::new_v4().to_string()).is_ok());
    assert!(validate_restore_job_id(&Uuid::new_v4().to_string().to_uppercase()).is_err());
}

#[tokio::test]
async fn legacy_restore_stage_backfill_verifies_without_touching_staging_siblings() {
    let fixture = restore_discard_fixture().await;
    let verified = crate::backup::validate_admin_restore_stage_for_discard(
        &fixture.state,
        &fixture.restore_job_id,
        &fixture.archive_id,
        crate::backup_replication::ArchiveSource::Local,
        &fixture.archive_sha256,
        None,
        false,
    )
    .await;
    assert!(
        verified.is_ok(),
        "the stage fixture must validate: {verified:?}"
    );
    assert_exact_restore_stage_files(&fixture.stage_dir);
    assert!(!fixture.stage_dir.join("atermius.db-wal").exists());
    assert!(!fixture.stage_dir.join("atermius.db-shm").exists());
    sqlx::query("DELETE FROM instance_admin_restore_stages WHERE restore_job_id=?")
        .bind(&fixture.restore_job_id)
        .execute(&fixture.state.db)
        .await
        .unwrap();

    let Json(before) = list_jobs(
        State(fixture.state.clone()),
        bearer_headers(&fixture.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(before["jobs"][0]["restore_stage_status"], "unverified");

    let staging_sibling = fixture.archive_dir.join("restore-staging").join(format!(
        "atermius-restore-{}.staging",
        fixture.restore_job_id
    ));
    crate::secure_file::create_private_data_dir(&staging_sibling).unwrap();
    let unknown_file = staging_sibling.join("operator-retained-file");
    fs::write(&unknown_file, b"keep untouched during legacy readback").unwrap();

    crate::admin::recover_interrupted_jobs(&fixture.state)
        .await
        .unwrap();

    let lifecycle_status: String = sqlx::query_scalar(
        "SELECT status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&fixture.restore_job_id)
    .fetch_one(&fixture.state.db)
    .await
    .unwrap();
    assert_eq!(lifecycle_status, "ready");
    assert_exact_restore_stage_files(&fixture.stage_dir);
    assert!(!fixture.stage_dir.join("atermius.db-wal").exists());
    assert!(!fixture.stage_dir.join("atermius.db-shm").exists());
    assert_eq!(
        fs::read(&unknown_file).unwrap(),
        b"keep untouched during legacy readback"
    );
    let Json(after) = list_jobs(
        State(fixture.state.clone()),
        bearer_headers(&fixture.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(after["jobs"][0]["restore_stage_status"], "ready");

    let Json(other_admin_view) = list_jobs(
        State(fixture.state.clone()),
        bearer_headers(&fixture.second_admin_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(
        other_admin_view["jobs"][0]["restore_stage_status"],
        Value::Null
    );
    close_restore_discard_fixture(fixture).await;

    let unverifiable = restore_discard_fixture().await;
    sqlx::query("DELETE FROM instance_admin_restore_stages WHERE restore_job_id=?")
        .bind(&unverifiable.restore_job_id)
        .execute(&unverifiable.state.db)
        .await
        .unwrap();
    fs::write(
        unverifiable
            .stage_dir
            .join(".atermius-restore-receipt.json"),
        b"{}",
    )
    .unwrap();
    crate::admin::recover_interrupted_jobs(&unverifiable.state)
        .await
        .unwrap();
    let lifecycle_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&unverifiable.restore_job_id)
    .fetch_one(&unverifiable.state.db)
    .await
    .unwrap();
    assert_eq!(lifecycle_count, 0);
    let Json(unverified_jobs) = list_jobs(
        State(unverifiable.state.clone()),
        bearer_headers(&unverifiable.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(
        unverified_jobs["jobs"][0]["restore_stage_status"],
        "unverified"
    );
    close_restore_discard_fixture(unverifiable).await;
}

#[tokio::test]
async fn restore_stage_discard_authorizes_admin_and_original_job_owner() {
    let fixture = restore_discard_fixture().await;
    let request_id = Uuid::new_v4().to_string();

    let unauthenticated = discard_restore_stage(
        State(fixture.state.clone()),
        HeaderMap::new(),
        Path(fixture.restore_job_id.clone()),
        Ok(Json(DiscardRestoreStageRequest {
            request_id: request_id.clone(),
        })),
    )
    .await
    .unwrap_err();
    assert_eq!(unauthenticated.body.code, "AUTH_REQUIRED");

    let member = discard_as(
        &fixture,
        &fixture.member_access,
        &fixture.restore_job_id,
        &request_id,
    )
    .await
    .unwrap_err();
    assert_eq!(member.body.code, "INSTANCE_ADMIN_REQUIRED");

    let other_admin = discard_as(
        &fixture,
        &fixture.second_admin_access,
        &fixture.restore_job_id,
        &request_id,
    )
    .await
    .unwrap_err();
    assert_eq!(other_admin.body.code, "NOT_FOUND");

    let uppercase_job = discard_as(
        &fixture,
        &fixture.owner_access,
        &fixture.restore_job_id.to_uppercase(),
        &request_id,
    )
    .await
    .unwrap_err();
    assert_eq!(uppercase_job.body.code, "INVALID_RESTORE_JOB_ID");

    let uppercase_request = discard_as(
        &fixture,
        &fixture.owner_access,
        &fixture.restore_job_id,
        &request_id.to_uppercase(),
    )
    .await
    .unwrap_err();
    assert_eq!(uppercase_request.body.code, "INVALID_REQUEST_ID");
    assert!(fixture.stage_dir.exists());
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_stage_discarded'",
    )
    .fetch_one(&fixture.state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 0);
    close_restore_discard_fixture(fixture).await;
}

#[tokio::test]
async fn restore_stage_discard_is_receipt_bound_atomic_and_idempotent() {
    let fixture = restore_discard_fixture().await;
    let live_generation = fixture.state.instance.generation.clone();
    let Json(before) = list_jobs(
        State(fixture.state.clone()),
        bearer_headers(&fixture.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(before["jobs"][0]["restore_stage_status"], "ready");
    assert_exact_restore_stage_files(&fixture.stage_dir);

    let first = discard_as(
        &fixture,
        &fixture.owner_access,
        &fixture.restore_job_id,
        &Uuid::new_v4().to_string(),
    )
    .await
    .unwrap()
    .0;
    assert_eq!(first.as_object().unwrap().len(), 1);
    assert_eq!(first["restore_stage"].as_object().unwrap().len(), 3);
    assert_eq!(
        first["restore_stage"]["restore_job_id"],
        fixture.restore_job_id
    );
    assert_eq!(first["restore_stage"]["status"], "discarded");
    let discarded_at = first["restore_stage"]["discarded_at"].as_str().unwrap();
    chrono::DateTime::parse_from_rfc3339(discarded_at).unwrap();
    assert!(!fixture.stage_dir.exists());
    assert!(fixture.archive_file.exists());
    assert_eq!(
        fs::read(&fixture.archive_file).unwrap(),
        b"restore-discard-source-marker"
    );
    assert_eq!(fixture.state.instance.generation, live_generation);

    let Json(after) = list_jobs(
        State(fixture.state.clone()),
        bearer_headers(&fixture.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(after["jobs"][0]["restore_stage_status"], "discarded");

    for _ in 0..2 {
        let replay = discard_as(
            &fixture,
            &fixture.owner_access,
            &fixture.restore_job_id,
            &Uuid::new_v4().to_string(),
        )
        .await
        .unwrap()
        .0;
        assert_eq!(replay["restore_stage"]["discarded_at"], discarded_at);
        assert!(!replay.to_string().contains("restore-staging"));
    }
    let events = sqlx::query(
        "SELECT actor_user_id,actor_device_id,action,resource_type,resource_id,result,source \
         FROM audit_events WHERE action='admin.restore_stage_discarded'",
    )
    .fetch_all(&fixture.state.db)
    .await
    .unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(
        events[0].get::<String, _>("actor_user_id"),
        fixture.owner_id
    );
    assert_eq!(
        events[0].get::<String, _>("actor_device_id"),
        fixture.owner_device_id
    );
    assert_eq!(events[0].get::<String, _>("resource_type"), "admin_job");
    assert_eq!(events[0].get::<String, _>("result"), "success");
    assert_eq!(events[0].get::<String, _>("source"), "api");
    let resource_id: String = events[0].get("resource_id");
    assert_ne!(resource_id, fixture.restore_job_id);
    assert_eq!(resource_id.len(), 64);
    assert!(resource_id.bytes().all(|byte| byte.is_ascii_hexdigit()));
    close_restore_discard_fixture(fixture).await;
}

#[tokio::test]
async fn restore_stage_discard_rejects_and_preserves_preexisting_sqlite_sidecars() {
    let fixture = restore_discard_fixture().await;
    let sidecar_path = fixture.stage_dir.join("atermius.db-wal");
    let mut sidecar = create_private_test_file(&sidecar_path);
    sidecar.write_all(b"untrusted preexisting sidecar").unwrap();
    sidecar.sync_all().unwrap();
    drop(sidecar);

    let error = discard_as(
        &fixture,
        &fixture.owner_access,
        &fixture.restore_job_id,
        &Uuid::new_v4().to_string(),
    )
    .await
    .unwrap_err();
    assert_eq!(error.body.code, "RESTORE_STAGE_UNAVAILABLE");
    assert_eq!(
        fs::read(&sidecar_path).unwrap(),
        b"untrusted preexisting sidecar"
    );
    assert!(fixture.stage_dir.is_dir());
    let lifecycle_status: String = sqlx::query_scalar(
        "SELECT status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&fixture.restore_job_id)
    .fetch_one(&fixture.state.db)
    .await
    .unwrap();
    assert_eq!(lifecycle_status, "ready");
    let audit_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_stage_discarded'",
    )
    .fetch_one(&fixture.state.db)
    .await
    .unwrap();
    assert_eq!(audit_count, 0);
    close_restore_discard_fixture(fixture).await;
}

#[tokio::test]
async fn restore_stage_discard_retries_partial_and_startup_crash_states() {
    let partial = restore_discard_fixture().await;
    sqlx::query(
        "UPDATE instance_admin_restore_stages SET status='discarding', \
            discard_requested_by_user_id=?,discard_requested_by_device_id=? \
         WHERE restore_job_id=?",
    )
    .bind(&partial.owner_id)
    .bind(&partial.owner_device_id)
    .bind(&partial.restore_job_id)
    .execute(&partial.state.db)
    .await
    .unwrap();
    let Json(discarding_jobs) = list_jobs(
        State(partial.state.clone()),
        bearer_headers(&partial.owner_access),
        axum::extract::Query(AdminJobListQuery {
            limit: None,
            offset: None,
        }),
    )
    .await
    .unwrap();
    assert_eq!(
        discarding_jobs["jobs"][0]["restore_stage_status"],
        "discarding"
    );
    fs::remove_file(partial.stage_dir.join("atermius.db")).unwrap();
    let partial_retry = discard_as(
        &partial,
        &partial.owner_access,
        &partial.restore_job_id,
        &Uuid::new_v4().to_string(),
    )
    .await
    .unwrap();
    assert_eq!(partial_retry.0["restore_stage"]["status"], "discarded");
    assert!(!partial.stage_dir.exists());
    let partial_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_stage_discarded'",
    )
    .fetch_one(&partial.state.db)
    .await
    .unwrap();
    assert_eq!(partial_events, 1);
    close_restore_discard_fixture(partial).await;

    let deferred = restore_discard_fixture().await;
    sqlx::query(
        "UPDATE instance_admin_restore_stages SET status='discarding', \
            discard_requested_by_user_id=?,discard_requested_by_device_id=? \
         WHERE restore_job_id=?",
    )
    .bind(&deferred.owner_id)
    .bind(&deferred.owner_device_id)
    .bind(&deferred.restore_job_id)
    .execute(&deferred.state.db)
    .await
    .unwrap();
    fs::write(
        deferred.stage_dir.join("unknown-retained-file"),
        b"must remain untouched",
    )
    .unwrap();
    crate::admin::recover_interrupted_jobs(&deferred.state)
        .await
        .unwrap();
    let pending_status: String = sqlx::query_scalar(
        "SELECT status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&deferred.restore_job_id)
    .fetch_one(&deferred.state.db)
    .await
    .unwrap();
    assert_eq!(pending_status, "discarding");
    assert_eq!(
        fs::read(deferred.stage_dir.join("unknown-retained-file")).unwrap(),
        b"must remain untouched"
    );

    let second_database_url = format!(
        "sqlite://{}/atermius.db?mode=rwc",
        deferred.data_dir.display()
    );
    let second_state = crate::open_state(&second_database_url, (*deferred.state.config).clone())
        .await
        .unwrap();
    let held_lock = crate::acquire_instance_maintenance_lock(&deferred.state)
        .await
        .unwrap();
    crate::admin::recover_interrupted_jobs(&second_state)
        .await
        .unwrap();
    let still_pending: String = sqlx::query_scalar(
        "SELECT status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&deferred.restore_job_id)
    .fetch_one(&second_state.db)
    .await
    .unwrap();
    assert_eq!(still_pending, "discarding");
    drop(held_lock);
    fs::remove_file(deferred.stage_dir.join("unknown-retained-file")).unwrap();
    crate::admin::recover_interrupted_jobs(&second_state)
        .await
        .unwrap();
    let completed: String = sqlx::query_scalar(
        "SELECT status FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&deferred.restore_job_id)
    .fetch_one(&second_state.db)
    .await
    .unwrap();
    assert_eq!(completed, "discarded");
    second_state.db.close().await;
    close_restore_discard_fixture(deferred).await;

    let crashed = restore_discard_fixture().await;
    sqlx::query(
        "UPDATE instance_admin_restore_stages SET status='discarding', \
            discard_requested_by_user_id=?,discard_requested_by_device_id=? \
         WHERE restore_job_id=?",
    )
    .bind(&crashed.owner_id)
    .bind(&crashed.owner_device_id)
    .bind(&crashed.restore_job_id)
    .execute(&crashed.state.db)
    .await
    .unwrap();
    // Models process death after the exact stage directory has been
    // removed and fsynced but before the final state/audit transaction.
    fs::remove_dir_all(&crashed.stage_dir).unwrap();
    crate::admin::recover_interrupted_jobs(&crashed.state)
        .await
        .unwrap();
    let state: (String, Option<String>) = sqlx::query_as(
        "SELECT status,discarded_at FROM instance_admin_restore_stages WHERE restore_job_id=?",
    )
    .bind(&crashed.restore_job_id)
    .fetch_one(&crashed.state.db)
    .await
    .unwrap();
    assert_eq!(state.0, "discarded");
    assert!(state.1.is_some());
    let crash_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_stage_discarded' \
         AND actor_user_id=? AND actor_device_id=?",
    )
    .bind(&crashed.owner_id)
    .bind(&crashed.owner_device_id)
    .fetch_one(&crashed.state.db)
    .await
    .unwrap();
    assert_eq!(crash_events, 1);
    crate::admin::recover_interrupted_jobs(&crashed.state)
        .await
        .unwrap();
    let repeated_crash_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_stage_discarded' \
         AND actor_user_id=? AND actor_device_id=?",
    )
    .bind(&crashed.owner_id)
    .bind(&crashed.owner_device_id)
    .fetch_one(&crashed.state.db)
    .await
    .unwrap();
    assert_eq!(repeated_crash_events, 1);
    close_restore_discard_fixture(crashed).await;
}
