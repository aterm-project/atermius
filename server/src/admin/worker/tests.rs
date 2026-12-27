use crate::admin::test_support::{test_config, test_state};
use sqlx::{Row, SqlitePool, sqlite::SqlitePoolOptions};
use std::{fs, time::Duration};
use uuid::Uuid;

async fn insert_queued_job_action(
    pool: &SqlitePool,
    job_id: &str,
    request_id: &str,
    requested_at: &str,
    action: super::AdminJobAction,
) -> Result<super::AdminJobRequester, sqlx::Error> {
    let requester = super::AdminJobRequester {
        user_id: Uuid::new_v4().to_string(),
        device_id: Uuid::new_v4().to_string(),
        action,
        archive_id: (action == super::AdminJobAction::Restore).then(|| Uuid::new_v4().to_string()),
        archive_source: (action == super::AdminJobAction::Restore)
            .then_some(crate::backup_replication::ArchiveSource::Local),
    };
    sqlx::query(
        "INSERT INTO instance_admin_jobs(job_id,request_id,requested_by_user_id,requested_by_device_id,action,archive_id,archive_source,status,requested_at) \
         VALUES(?,?,?,?,?,?,?,'queued',?)",
    )
    .bind(job_id)
    .bind(request_id)
    .bind(&requester.user_id)
    .bind(&requester.device_id)
    .bind(action.as_str())
    .bind(&requester.archive_id)
    .bind(requester.archive_source.map(|source| source.as_str()).unwrap_or("local"))
    .bind(requested_at)
    .execute(pool)
    .await?;
    Ok(requester)
}

async fn insert_queued_job(
    pool: &SqlitePool,
    job_id: &str,
    request_id: &str,
    requested_at: &str,
) -> Result<super::AdminJobRequester, sqlx::Error> {
    insert_queued_job_action(
        pool,
        job_id,
        request_id,
        requested_at,
        super::AdminJobAction::Maintenance,
    )
    .await
}

fn fast_retry_policy() -> super::AdminJobRetryPolicy {
    super::AdminJobRetryPolicy {
        initial_delay: Duration::from_millis(1),
        max_delay: Duration::from_millis(4),
    }
}

#[tokio::test]
async fn migration_allows_only_one_active_job_across_actions() {
    let pool = SqlitePoolOptions::new()
        .max_connections(1)
        .connect("sqlite::memory:")
        .await
        .unwrap();
    sqlx::migrate!("./migrations").run(&pool).await.unwrap();

    let first_id = Uuid::new_v4().to_string();
    let first_request = Uuid::new_v4().to_string();
    let second_id = Uuid::new_v4().to_string();
    let second_request = Uuid::new_v4().to_string();
    let requested_at = crate::now_rfc3339();

    insert_queued_job(&pool, &first_id, &first_request, &requested_at)
        .await
        .unwrap();
    assert!(
        insert_queued_job_action(
            &pool,
            &second_id,
            &second_request,
            &requested_at,
            super::AdminJobAction::Backup,
        )
        .await
        .is_err()
    );
    sqlx::query(
        "UPDATE instance_admin_jobs SET status='succeeded',started_at=?,finished_at=?,result_code='completed' WHERE job_id=?",
    )
    .bind(&requested_at)
    .bind(&requested_at)
    .bind(&first_id)
    .execute(&pool)
    .await
    .unwrap();
    insert_queued_job_action(
        &pool,
        &second_id,
        &second_request,
        &requested_at,
        super::AdminJobAction::Backup,
    )
    .await
    .unwrap();
    pool.close().await;
}

#[tokio::test]
async fn migration_constrains_restore_source_and_private_digest_fields() {
    let pool = SqlitePoolOptions::new()
        .max_connections(1)
        .connect("sqlite::memory:")
        .await
        .unwrap();
    sqlx::migrate!("./migrations").run(&pool).await.unwrap();
    let requested_at = crate::now_rfc3339();
    let invalid_restore_id = Uuid::new_v4().to_string();
    let invalid_restore_request = Uuid::new_v4().to_string();
    assert!(
        sqlx::query(
            "INSERT INTO instance_admin_jobs(
                job_id,request_id,requested_by_user_id,requested_by_device_id,action,status,requested_at
             ) VALUES(?,?,?,?,'restore','queued',?)",
        )
        .bind(&invalid_restore_id)
        .bind(&invalid_restore_request)
        .bind(Uuid::new_v4().to_string())
        .bind(Uuid::new_v4().to_string())
        .bind(&requested_at)
        .execute(&pool)
        .await
        .is_err()
    );

    let restore_id = Uuid::new_v4().to_string();
    let restore_request = Uuid::new_v4().to_string();
    let archive_id = Uuid::new_v4().to_string();
    let requester = insert_queued_job_action(
        &pool,
        &restore_id,
        &restore_request,
        &requested_at,
        super::AdminJobAction::Restore,
    )
    .await
    .unwrap();
    sqlx::query("UPDATE instance_admin_jobs SET archive_id=? WHERE job_id=?")
        .bind(&archive_id)
        .bind(&restore_id)
        .execute(&pool)
        .await
        .unwrap();
    assert!(
        sqlx::query("UPDATE instance_admin_jobs SET archive_sha256='bad' WHERE job_id=?")
            .bind(&restore_id)
            .execute(&pool)
            .await
            .is_err()
    );

    let started_at = crate::now_rfc3339();
    sqlx::query(
        "UPDATE instance_admin_jobs SET status='running',started_at=?,archive_sha256=? WHERE job_id=?",
    )
    .bind(&started_at)
    .bind("a".repeat(64))
    .bind(&restore_id)
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query(
        "UPDATE instance_admin_jobs SET status='succeeded',finished_at=?,result_code='completed' WHERE job_id=?",
    )
    .bind(crate::now_rfc3339())
    .bind(&restore_id)
    .execute(&pool)
    .await
    .unwrap();
    assert_eq!(requester.action, super::AdminJobAction::Restore);
    pool.close().await;
}

#[tokio::test]
async fn maintenance_pass_waits_for_the_shared_app_state_mutex() {
    let data_dir =
        std::env::temp_dir().join(format!("atermius-maintenance-lock-{}", Uuid::new_v4()));
    crate::secure_file::create_private_data_dir(&data_dir).unwrap();
    let database_url = format!("sqlite://{}/atermius.db?mode=rwc", data_dir.display());
    let state = crate::open_state(&database_url, test_config(data_dir.clone()))
        .await
        .unwrap();
    let guard = state.maintenance_lock.lock().await;
    let task_state = state.clone();
    let mut task = tokio::spawn(async move { crate::run_maintenance(&task_state).await });
    assert!(
        tokio::time::timeout(Duration::from_millis(20), &mut task)
            .await
            .is_err(),
        "manual maintenance must wait while another process-local pass owns the lock"
    );
    drop(guard);
    task.await.unwrap().unwrap();
    state.db.close().await;
    fs::remove_dir_all(data_dir).unwrap();
}

#[tokio::test]
async fn start_persistence_retries_db_audit_and_lost_commit_ack_without_duplicate_audit() {
    use super::{AdminJobFaultInjector, AdminJobFaultPoint, persist_admin_job_started};

    let (state, data_dir) = test_state().await;
    let job_id = Uuid::new_v4().to_string();
    let request_id = Uuid::new_v4().to_string();
    let requested_at = crate::now_rfc3339();
    let requester = insert_queued_job(&state.db, &job_id, &request_id, &requested_at)
        .await
        .unwrap();
    let faults = AdminJobFaultInjector::failing(&[
        (AdminJobFaultPoint::StartBegin, 1),
        (AdminJobFaultPoint::StartUpdate, 1),
        (AdminJobFaultPoint::StartAudit, 1),
        (AdminJobFaultPoint::StartCommitAck, 1),
    ]);

    let started = persist_admin_job_started(&state, &job_id, &faults, fast_retry_policy())
        .await
        .expect("transient storage errors must not abandon the queued job");
    assert_eq!(started.user_id, requester.user_id);
    assert!(faults.has_remaining_failures());
    let status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(status, "running");
    let started_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.maintenance_started'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(started_events, 1, "retry must not duplicate start audit");

    state.db.close().await;
    fs::remove_dir_all(data_dir).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn backup_archive_is_not_recreated_when_terminal_persistence_retries() {
    use super::{
        AdminJobAction, AdminJobFaultInjector, AdminJobFaultPoint, execute_admin_job_with_policy,
    };
    use std::os::unix::fs::PermissionsExt;

    let root = std::env::temp_dir().join(format!("atermius-admin-backup-retry-{}", Uuid::new_v4()));
    fs::create_dir(&root).unwrap();
    fs::set_permissions(&root, fs::Permissions::from_mode(0o700)).unwrap();
    let data_dir = root.join("data");
    let archive_dir = root.join("archives");
    crate::secure_file::create_private_data_dir(&data_dir).unwrap();
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    fs::write(&key_file, [0x37_u8; 32]).unwrap();
    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o600)).unwrap();
    let mut config = test_config(data_dir.clone());
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file);
    let database_url = format!("sqlite://{}/atermius.db?mode=rwc", data_dir.display());
    let state = crate::open_state(&database_url, config).await.unwrap();

    let job_id = Uuid::new_v4().to_string();
    let request_id = Uuid::new_v4().to_string();
    let requested_at = crate::now_rfc3339();
    insert_queued_job_action(
        &state.db,
        &job_id,
        &request_id,
        &requested_at,
        AdminJobAction::Backup,
    )
    .await
    .unwrap();
    let faults = AdminJobFaultInjector::failing(&[
        (AdminJobFaultPoint::TerminalBegin, 1),
        (AdminJobFaultPoint::TerminalUpdate, 1),
        (AdminJobFaultPoint::TerminalAudit, 1),
        (AdminJobFaultPoint::TerminalCommitAck, 1),
    ]);

    execute_admin_job_with_policy(&state, &job_id, &faults, fast_retry_policy()).await;

    assert!(faults.has_remaining_failures());
    let terminal = sqlx::query("SELECT status,result_code FROM instance_admin_jobs WHERE job_id=?")
        .bind(&job_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(terminal.get::<String, _>("status"), "succeeded");
    assert_eq!(terminal.get::<String, _>("result_code"), "completed");
    assert_eq!(fs::read_dir(&archive_dir).unwrap().count(), 1);
    let completed_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.backup_completed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(completed_events, 1);

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn terminal_persistence_retries_db_audit_and_commit_then_records_failure_result() {
    use super::{
        AdminJobFaultInjector, AdminJobFaultPoint, persist_admin_job_started,
        persist_admin_job_terminal,
    };

    let (state, data_dir) = test_state().await;
    let job_id = Uuid::new_v4().to_string();
    let request_id = Uuid::new_v4().to_string();
    let requested_at = crate::now_rfc3339();
    let requester = insert_queued_job(&state.db, &job_id, &request_id, &requested_at)
        .await
        .unwrap();
    let no_faults = AdminJobFaultInjector::default();
    persist_admin_job_started(&state, &job_id, &no_faults, fast_retry_policy())
        .await
        .unwrap();

    let faults = AdminJobFaultInjector::failing(&[
        (AdminJobFaultPoint::TerminalBegin, 1),
        (AdminJobFaultPoint::TerminalUpdate, 1),
        (AdminJobFaultPoint::TerminalAudit, 1),
        (AdminJobFaultPoint::TerminalCommitAck, 1),
    ]);
    persist_admin_job_terminal(
        &state,
        &job_id,
        &requester,
        false,
        &faults,
        fast_retry_policy(),
    )
    .await;

    assert!(faults.has_remaining_failures());
    let row = sqlx::query("SELECT status,result_code FROM instance_admin_jobs WHERE job_id=?")
        .bind(&job_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(row.get::<String, _>("status"), "failed");
    assert_eq!(row.get::<String, _>("result_code"), "maintenance_failed");
    let failed_result: String = sqlx::query_scalar(
        "SELECT result FROM audit_events WHERE action='admin.maintenance_failed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(failed_result, "failure");
    let failed_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.maintenance_failed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(failed_events, 1, "retry must not duplicate failure audit");

    let backup_job_id = Uuid::new_v4().to_string();
    let backup_request_id = Uuid::new_v4().to_string();
    let backup_requester = insert_queued_job_action(
        &state.db,
        &backup_job_id,
        &backup_request_id,
        &requested_at,
        super::AdminJobAction::Backup,
    )
    .await
    .unwrap();
    persist_admin_job_started(&state, &backup_job_id, &no_faults, fast_retry_policy())
        .await
        .unwrap();
    persist_admin_job_terminal(
        &state,
        &backup_job_id,
        &backup_requester,
        false,
        &no_faults,
        fast_retry_policy(),
    )
    .await;
    let backup_row =
        sqlx::query("SELECT status,result_code FROM instance_admin_jobs WHERE job_id=?")
            .bind(&backup_job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(backup_row.get::<String, _>("status"), "failed");
    assert_eq!(backup_row.get::<String, _>("result_code"), "backup_failed");
    let backup_failure: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.backup_failed' AND result='failure'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(backup_failure, 1);

    let interrupted_id = Uuid::new_v4().to_string();
    let interrupted_request = Uuid::new_v4().to_string();
    let _ = insert_queued_job(
        &state.db,
        &interrupted_id,
        &interrupted_request,
        &requested_at,
    )
    .await
    .unwrap();
    sqlx::query("UPDATE instance_admin_jobs SET status='running',started_at=? WHERE job_id=?")
        .bind(&requested_at)
        .bind(&interrupted_id)
        .execute(&state.db)
        .await
        .unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    let interrupted_result: String = sqlx::query_scalar(
        "SELECT result FROM audit_events WHERE action='admin.maintenance_interrupted'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(interrupted_result, "failure");

    state.db.close().await;
    fs::remove_dir_all(data_dir).unwrap();
}
