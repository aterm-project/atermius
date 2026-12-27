//! Shared fixtures for admin endpoint and worker tests.

use crate::{AuthRateLimits, Config};
use std::path::PathBuf;
use uuid::Uuid;

pub(super) fn test_config(data_dir: PathBuf) -> Config {
    Config {
        backup_archive_dir: None,
        backup_key_file: None,
        mfa_encryption_key_file: None,
        database_key_file: None,
        backup_retention_count: None,
        backup_replication_env: crate::BackupReplicationEnv::default(),
        data_dir,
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
        auth_rate_limits: AuthRateLimits::default(),
    }
}

pub(super) async fn test_state() -> (crate::AppState, PathBuf) {
    let data_dir =
        std::env::temp_dir().join(format!("atermius-admin-job-worker-{}", Uuid::new_v4()));
    crate::secure_file::create_private_data_dir(&data_dir).unwrap();
    let database_url = format!("sqlite://{}/atermius.db?mode=rwc", data_dir.display());
    let state = crate::open_state(&database_url, test_config(data_dir.clone()))
        .await
        .unwrap();
    (state, data_dir)
}

pub(super) async fn seed_admin_session(
    state: &crate::AppState,
    username: &str,
) -> (String, String, String) {
    let user_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let access = format!("restore-discard-access-{}", Uuid::new_v4());
    let now = chrono::Utc::now();
    let created = now.to_rfc3339();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&user_id)
        .bind(username)
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,'restore-discard-test','sign','encrypt',?)")
        .bind(&device_id)
        .bind(&user_id)
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,'restore-discard-family',?,?,?, ?,?)")
        .bind(session_id)
        .bind(&user_id)
        .bind(&device_id)
        .bind(crate::sha256_hex(access.as_bytes()))
        .bind(format!("restore-discard-refresh-{}", Uuid::new_v4()))
        .bind((now + chrono::Duration::minutes(10)).to_rfc3339())
        .bind((now + chrono::Duration::days(30)).to_rfc3339())
        .bind(&created)
        .execute(&state.db)
        .await
        .unwrap();
    (user_id, device_id, access)
}
