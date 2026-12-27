//! Backup and restore regression tests. Integration scripts select PostgreSQL tests by full name.

mod pg_v25;

use std::{
    fs::{self, File},
    io::{self, Write},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
};

use chacha20poly1305::{KeyInit, XChaCha20Poly1305, XNonce, aead::AeadInPlace};
use rand::RngCore;
use serde_json::json;
use sha2::{Digest, Sha256};
use sqlx::{Row, sqlite::SqlitePoolOptions};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    AppState, AuthRateLimits, Config, acquire_runtime_lock,
    database::{self, DatabaseFileFormat, DatabaseKey},
    open_state, secure_file,
};

use super::files::{
    create_private_dir, create_private_file, create_private_temp_dir, ensure_path_outside_data_dir,
    hash_file, open_private_archive, set_private_file_mode, write_private_file,
};
use super::install::{map_published_parent_sync, validate_installed_restore_payload};
use super::pg_migrations::{
    supported_pg_archive_schema_version, upgrade_restored_postgres_archive,
};
use super::pg_tools::write_pg_service_config;
use super::policy::{
    RUNTIME_POLICY_VERSION, RuntimePolicySummary, runtime_policy_drift_error,
    runtime_policy_drift_fields, runtime_policy_sha256, runtime_policy_summary,
};
use super::schedule::{claim_due_scheduled_backup, next_scheduled_backup_due};
use super::sqlite::{
    backup_instance_from_pool, backup_instance_from_pool_with_object_store,
    current_migration_version, sqlite_url,
};
use super::stage_files::{cleanup_exact_restore_source_file, ensure_restore_staging_dir};
use super::stage_store::{
    RESTORE_STAGE_DATA_FILES, RESTORE_STAGE_RECEIPT_FILE, read_restore_stage_receipt,
};
use super::{
    ALLOWED_FILES, BackupFile, BackupManifest, CHUNK_BYTES, ENCRYPTED_SQLITE_FILES, FORMAT_VERSION,
    MAGIC, MANIFEST_AAD, PG_BACKUP_SCHEMA_VERSION, backup_instance, backup_interval_seconds,
    configured_backup_paths, file_aad, generated_archive_path_for_id,
    install_configured_admin_restore_stage, list_server_generated_restore_sources_with_settings,
    nonce, open_and_hash_generated_archive, pg_backup_archive_bytes_for_status,
    read_encrypted_archive, read_encrypted_archive_with_database_key,
    restore_instance_to_new_directory, restore_instance_with_runtime_policy_drift,
    run_configured_admin_backup, run_configured_admin_backup_locked,
    run_configured_admin_restore_stage, run_due_scheduled_backup,
    server_generated_restore_source_exists, target_file_name,
    validate_admin_restore_stage_for_discard, validate_manifest, verify_instance_backup,
};
use pg_v25::run_postgres_encrypted_schema_25_archive;

#[test]
fn postgres_restore_accepts_only_current_and_explicitly_migratable_archive_versions() {
    assert!(supported_pg_archive_schema_version(25));
    assert!(supported_pg_archive_schema_version(26));
    assert!(supported_pg_archive_schema_version(27));
    assert!(supported_pg_archive_schema_version(28));
    assert!(supported_pg_archive_schema_version(29));
    assert!(supported_pg_archive_schema_version(30));
    assert!(supported_pg_archive_schema_version(31));
    assert!(supported_pg_archive_schema_version(32));
    assert!(supported_pg_archive_schema_version(33));
    assert!(supported_pg_archive_schema_version(34));
    assert!(supported_pg_archive_schema_version(35));
    assert!(supported_pg_archive_schema_version(36));
    assert!(supported_pg_archive_schema_version(37));
    assert!(supported_pg_archive_schema_version(38));
    assert!(supported_pg_archive_schema_version(39));
    assert!(!supported_pg_archive_schema_version(24));
    assert!(supported_pg_archive_schema_version(40));
    assert!(supported_pg_archive_schema_version(41));
    assert!(supported_pg_archive_schema_version(42));
    assert!(supported_pg_archive_schema_version(43));
    assert!(supported_pg_archive_schema_version(44));
    assert!(supported_pg_archive_schema_version(45));
    assert!(!supported_pg_archive_schema_version(46));
}

#[test]
fn postgres_dump_service_config_preserves_hostless_socket_defaults() {
    let root = temp_root();
    let service_path = root.join("service.conf");
    write_pg_service_config("postgresql:///atermius_test_socket", &service_path).unwrap();
    let service = fs::read_to_string(&service_path).unwrap();
    assert_eq!(service, "[atermius-backup]\ndbname=atermius_test_socket\n");
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
#[ignore = "requires ATERMIUS_TEST_PG_URL naming a disposable PostgreSQL database"]
async fn postgres_restore_upgrades_older_archives_with_bundled_migrations() {
    use std::str::FromStr;

    use sqlx::{Connection, PgConnection, postgres::PgConnectOptions, postgres::PgPoolOptions};

    let database_url = std::env::var("ATERMIUS_TEST_PG_URL")
        .expect("ATERMIUS_TEST_PG_URL is required for PostgreSQL restore acceptance");
    let parsed_url = url::Url::parse(&database_url).unwrap();
    let database_name = parsed_url.path().trim_start_matches('/');
    assert!(
        database_name.starts_with("atermius_test") || database_name.starts_with("atermius_pg_test"),
        "PostgreSQL restore test requires an explicitly disposable database"
    );

    let options = PgConnectOptions::from_str(&database_url).unwrap();
    let mut migration_connection = PgConnection::connect_with(&options).await.unwrap();
    let migration_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("migrations/postgres");
    for archive_version in [
        25_u32, 26_u32, 27_u32, 28_u32, 29_u32, 30_u32, 31_u32, 32_u32, 33_u32, 34_u32, 35_u32,
        36_u32, 37_u32, 38_u32, 39_u32, 40_u32,
    ] {
        let schema = format!(
            "atermius_restore_v{archive_version}_{}",
            Uuid::new_v4().simple()
        );
        let quoted_schema = format!("\"{schema}\"");
        sqlx::raw_sql(&format!("CREATE SCHEMA {quoted_schema}"))
            .execute(&mut migration_connection)
            .await
            .unwrap();
        sqlx::raw_sql(&format!("SET search_path TO {quoted_schema}"))
            .execute(&mut migration_connection)
            .await
            .unwrap();
        let pool = PgPoolOptions::new()
            .max_connections(1)
            .connect_with(
                options
                    .clone()
                    .options([("search_path", format!("\"{schema}\""))]),
            )
            .await
            .unwrap();

        let mut migrations: Vec<_> = fs::read_dir(&migration_dir)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| {
                path.extension().is_some_and(|extension| extension == "sql")
                    && path
                        .file_name()
                        .and_then(|name| name.to_str())
                        .and_then(|name| name.get(..4))
                        .and_then(|version| version.parse::<u32>().ok())
                        .is_some_and(|version| version <= archive_version)
            })
            .collect();
        migrations.sort();
        assert!(!migrations.is_empty());
        for migration in migrations {
            let sql = fs::read_to_string(migration).unwrap();
            sqlx::raw_sql(&sql)
                .execute(&mut migration_connection)
                .await
                .unwrap();
        }

        let marker_before: i64 = sqlx::query_scalar(
            "SELECT schema_version::BIGINT FROM atermius_instance_schema WHERE singleton=1",
        )
        .fetch_one(&mut migration_connection)
        .await
        .unwrap();
        assert_eq!(marker_before, archive_version as i64);

        let legacy_user = Uuid::new_v4().to_string();
        let legacy_vault = Uuid::new_v4().to_string();
        let legacy_record = Uuid::new_v4().to_string();
        let legacy_revision = Uuid::new_v4().to_string();
        let legacy_created_at = chrono::DateTime::parse_from_rfc3339("2025-01-02T03:04:05.123456Z")
            .unwrap()
            .with_timezone(&chrono::Utc);
        sqlx::query("INSERT INTO users(user_id,username) VALUES($1,$2)")
            .bind(&legacy_user)
            .bind(format!("{legacy_user}@example.test"))
            .execute(&pool)
            .await
            .unwrap();
        sqlx::query("INSERT INTO vaults(vault_id,owner_user_id) VALUES($1,$2)")
            .bind(&legacy_vault)
            .bind(&legacy_user)
            .execute(&pool)
            .await
            .unwrap();
        sqlx::query(
            "INSERT INTO record_versions( \
                 vault_id,record_id,revision_id,base_revision_id,envelope,digest, \
                 commit_seq,device_id,operation,created_at \
             ) VALUES($1,$2,$3,NULL,'{}','legacy-deadline',1,'legacy-device','delete',$4)",
        )
        .bind(&legacy_vault)
        .bind(&legacy_record)
        .bind(&legacy_revision)
        .bind(legacy_created_at)
        .execute(&pool)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO record_graveyard(vault_id,record_id,deleted_revision,deleted_seq) \
             VALUES($1,$2,$3,1)",
        )
        .bind(&legacy_vault)
        .bind(&legacy_record)
        .bind(&legacy_revision)
        .execute(&pool)
        .await
        .unwrap();
        if archive_version >= 33 {
            sqlx::query(
                "UPDATE record_graveyard SET auto_purge_enabled=TRUE,auto_purge_revision=7 \
                 WHERE vault_id=$1 AND record_id=$2",
            )
            .bind(&legacy_vault)
            .bind(&legacy_record)
            .execute(&pool)
            .await
            .unwrap();
        }
        if archive_version >= 34 {
            sqlx::query(
                "UPDATE record_auto_purge_scan_control SET \
                 after_vault_id=$1,server_generation=9,cursor_revision=41, \
                 lease_token='archived-stale-lease', \
                 lease_expires_at=clock_timestamp()+INTERVAL '1 hour', \
                 last_scan_status='failed',last_scan_started_at=clock_timestamp(), \
                 last_scan_finished_at=clock_timestamp(),last_scan_candidates=7, \
                 last_scan_purged=3,last_scan_not_due=2,last_scan_capability_blocked=1, \
                 last_scan_conflict_blocked=1,last_scan_reference_blocked=1, \
                 last_scan_stale_or_withdrawn=1 WHERE singleton=1",
            )
            .bind(&legacy_vault)
            .execute(&pool)
            .await
            .unwrap();
            sqlx::query(
                "INSERT INTO record_auto_purge_vault_cursors( \
                     vault_id,after_record_id,high_water_record_id,pending_record_id, \
                     pending_deleted_revision_id,pending_deleted_seq,server_generation \
                 ) VALUES($1,NULL,$2,$2,$3,1,9)",
            )
            .bind(&legacy_vault)
            .bind(&legacy_record)
            .bind(&legacy_revision)
            .execute(&pool)
            .await
            .unwrap();
        }
        let legacy_running_replication_id = Uuid::new_v4().to_string();
        if archive_version == 36 {
            sqlx::query(
                "INSERT INTO instance_backup_replications( \
                     archive_id,origin,created_at,status,attempt_count,started_at,last_attempt_at \
                 ) VALUES($1,'manual',clock_timestamp(),'running',3,clock_timestamp(),clock_timestamp())",
            )
            .bind(&legacy_running_replication_id)
            .execute(&pool)
            .await
            .unwrap();
        }

        upgrade_restored_postgres_archive(&pool, &schema, marker_before, 7)
            .await
            .unwrap();
        let deadline_matches_archived_policy: bool = sqlx::query_scalar(&format!(
            "SELECT restore_until=created_at + make_interval(days => 7) \
             FROM {quoted_schema}.record_versions \
             WHERE vault_id=$1 AND record_id=$2 AND revision_id=$3"
        ))
        .bind(&legacy_vault)
        .bind(&legacy_record)
        .bind(&legacy_revision)
        .fetch_one(&pool)
        .await
        .unwrap();
        let tombstone_purge_disabled_by_default: bool = sqlx::query_scalar(&format!(
            "SELECT auto_purge_enabled=FALSE AND auto_purge_revision=$3 \
             FROM {quoted_schema}.record_graveyard WHERE vault_id=$1 AND record_id=$2"
        ))
        .bind(&legacy_vault)
        .bind(&legacy_record)
        .bind(if archive_version >= 33 { 8_i64 } else { 0_i64 })
        .fetch_one(&pool)
        .await
        .unwrap();
        let scan_control_reset: bool = sqlx::query_scalar(
            "SELECT after_vault_id IS NULL AND server_generation=1 \
               AND cursor_revision=CASE WHEN $1>=34 THEN 42 ELSE 1 END \
               AND lease_token IS NULL AND lease_expires_at IS NULL \
               AND last_scan_status='never' AND last_scan_started_at IS NULL \
               AND last_scan_finished_at IS NULL AND last_scan_candidates=0 \
               AND last_scan_purged=0 AND last_scan_not_due=0 \
               AND last_scan_capability_blocked=0 AND last_scan_conflict_blocked=0 \
               AND last_scan_reference_blocked=0 AND last_scan_stale_or_withdrawn=0 \
             FROM record_auto_purge_scan_control WHERE singleton=1",
        )
        .bind(archive_version as i64)
        .fetch_one(&pool)
        .await
        .unwrap();
        let remaining_scan_cursors: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM record_auto_purge_vault_cursors")
                .fetch_one(&pool)
                .await
                .unwrap();
        let marker_after: i64 = sqlx::query_scalar(&format!(
            "SELECT schema_version::BIGINT FROM {quoted_schema}.atermius_instance_schema WHERE singleton=1"
        ))
        .fetch_one(&pool)
        .await
        .unwrap();
        let interval_hours: Option<i32> = sqlx::query_scalar(&format!(
            "SELECT interval_hours FROM {quoted_schema}.instance_backup_schedule WHERE schedule_id=1"
        ))
        .fetch_one(&pool)
        .await
        .unwrap();
        let relay_ticket_table: bool = sqlx::query_scalar("SELECT to_regclass($1) IS NOT NULL")
            .bind(format!("{schema}.relay_tickets"))
            .fetch_one(&pool)
            .await
            .unwrap();
        let relay_lease_table: bool = sqlx::query_scalar("SELECT to_regclass($1) IS NOT NULL")
            .bind(format!("{schema}.relay_connection_leases"))
            .fetch_one(&pool)
            .await
            .unwrap();
        let record_redaction_table: bool = sqlx::query_scalar("SELECT to_regclass($1) IS NOT NULL")
            .bind(format!("{schema}.record_redactions"))
            .fetch_one(&pool)
            .await
            .unwrap();
        let backup_replication_table: bool =
            sqlx::query_scalar("SELECT to_regclass($1) IS NOT NULL")
                .bind(format!("{schema}.instance_backup_replications"))
                .fetch_one(&pool)
                .await
                .unwrap();
        let legacy_replication_lease_recovered = if archive_version == 36 {
            sqlx::query_scalar::<_, bool>(
                "SELECT status='interrupted' AND next_attempt_at IS NOT NULL \
                       AND started_at IS NULL AND failure_category='remote_unavailable' \
                       AND attempt_count=3 AND lease_expires_at IS NULL \
                 FROM instance_backup_replications WHERE archive_id=$1",
            )
            .bind(&legacy_running_replication_id)
            .fetch_one(&pool)
            .await
            .unwrap()
        } else {
            true
        };
        let redacted_conflict_check: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM pg_constraint \
             WHERE conrelid=to_regclass($1) \
               AND conname='conflicts_redacted_resolution_check' \
               AND convalidated)",
        )
        .bind(format!("{schema}.conflicts"))
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!(marker_after, PG_BACKUP_SCHEMA_VERSION);
        assert!(deadline_matches_archived_policy);
        assert!(tombstone_purge_disabled_by_default);
        assert!(scan_control_reset);
        assert_eq!(remaining_scan_cursors, 0);
        assert_eq!(interval_hours, None);
        assert!(relay_ticket_table);
        assert!(relay_lease_table);
        assert!(record_redaction_table);
        assert!(backup_replication_table);
        assert!(legacy_replication_lease_recovered);
        assert!(redacted_conflict_check);

        sqlx::raw_sql(&format!("DROP SCHEMA IF EXISTS {quoted_schema} CASCADE"))
            .execute(&mut migration_connection)
            .await
            .unwrap();
        pool.close().await;
    }
    migration_connection.close().await.unwrap();
}

#[tokio::test]
#[ignore = "requires disposable PostgreSQL source, marker-25 archive, and isolated restore target URLs"]
async fn postgres_restore_full_encrypted_schema_25_archive() {
    run_postgres_encrypted_schema_25_archive(false).await;
}

#[tokio::test]
#[ignore = "requires disposable PostgreSQL source, marker-25 archive, and isolated restore target URLs"]
async fn postgres_publish_encrypted_schema_25_archive_for_http_acceptance() {
    run_postgres_encrypted_schema_25_archive(true).await;
}

fn test_config(data_dir: PathBuf) -> Config {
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
        vault_deletion_grace_seconds: 604800,
        account_deletion_grace_seconds: 604800,
        audit_retention_days: 365,
        object_gc_grace_seconds: 604800,
        record_history_limit: 20,
        admin_usernames: Vec::new(),
        auth_rate_limits: AuthRateLimits::default(),
    }
}

#[test]
fn stale_replica_restore_source_cleanup_accepts_only_private_regular_files() {
    let root = std::env::temp_dir().join(format!("atermius-restore-source-{}", Uuid::new_v4()));
    fs::create_dir_all(&root).unwrap();
    let source = root.join("job.source.atb");
    fs::write(&source, b"encrypted archive bytes").unwrap();
    fs::set_permissions(&source, fs::Permissions::from_mode(0o600)).unwrap();
    cleanup_exact_restore_source_file(&source).unwrap();
    assert!(!source.exists());

    let target = root.join("target.atb");
    fs::write(&target, b"encrypted archive bytes").unwrap();
    fs::set_permissions(&target, fs::Permissions::from_mode(0o600)).unwrap();
    let link = root.join("job.source.atb");
    std::os::unix::fs::symlink(&target, &link).unwrap();
    assert!(cleanup_exact_restore_source_file(&link).is_err());
    assert!(link.symlink_metadata().unwrap().file_type().is_symlink());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn backup_runtime_policy_records_config_and_accepts_legacy_summaries() {
    let mut config = test_config(PathBuf::new());
    config.admin_usernames = vec!["Admin@example.test".to_owned()];
    config.public_origin = Some("https://sync.example.test".to_owned());
    config.web_dir = Some(PathBuf::from("/srv/atermius/web"));
    let summary = runtime_policy_summary(&config);
    let value = serde_json::to_value(&summary).unwrap();
    assert_eq!(summary.policy_version, RUNTIME_POLICY_VERSION);
    assert_eq!(
        value["auth_rate_limits"]["max_active_recovery_challenges"],
        crate::DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP
    );
    // The retired Relay allowlists stay parseable by older servers: an
    // empty CIDR list is still written, the optional port list is not.
    assert_eq!(value["relay_allow_cidrs"], serde_json::json!([]));
    assert!(value.get("relay_allow_ports").is_none());
    assert_eq!(
        value["admin_usernames"],
        serde_json::json!(["Admin@example.test"])
    );
    assert_eq!(value["public_origin"], "https://sync.example.test");
    assert_eq!(value["web_dir"], "/srv/atermius/web");

    let mut legacy_compatible = serde_json::to_value(runtime_policy_summary(&config)).unwrap();
    let legacy_object = legacy_compatible.as_object_mut().unwrap();
    legacy_object.remove("policy_version");
    legacy_object.remove("public_origin");
    legacy_object.remove("web_dir");
    legacy_object.remove("admin_usernames");
    legacy_object.remove("record_restore_retention_days");
    let parsed: RuntimePolicySummary = serde_json::from_value(legacy_compatible).unwrap();
    assert_eq!(parsed.policy_version, 0);
    assert!(parsed.relay_allow_ports.is_empty());
    assert!(parsed.admin_usernames.is_empty());
    assert!(parsed.public_origin.is_none());
    assert!(parsed.web_dir.is_none());
    assert_eq!(parsed.record_restore_retention_days, 30);
    let drift = runtime_policy_drift_fields(&parsed, &config).unwrap();
    assert!(drift.iter().any(|field| field == "runtime_policy_version"));

    let mut unknown_field = serde_json::to_value(runtime_policy_summary(&config)).unwrap();
    unknown_field["unexpected_policy"] = serde_json::json!(true);
    assert!(serde_json::from_value::<RuntimePolicySummary>(unknown_field).is_err());
}

#[test]
fn runtime_policy_drift_lists_field_names_without_values() {
    let mut archived_config = test_config(PathBuf::new());
    archived_config.admin_usernames = vec!["secret-admin@example.test".to_owned()];
    archived_config.public_origin = Some("https://private-origin.example.test".to_owned());
    let archived = runtime_policy_summary(&archived_config);

    let mut target_config = archived_config.clone();
    target_config.registration_open = true;
    target_config.relay_enabled = true;
    target_config.relay_max_connections_per_user = 8;
    target_config.public_origin = Some("https://target-origin.example.test".to_owned());
    target_config.web_dir = Some(PathBuf::from("/srv/target-web"));
    target_config.max_object_bytes += 1;
    target_config.max_request_bytes += 1;
    target_config.history_retention_days += 1;
    target_config.record_restore_retention_days += 1;
    target_config.vault_deletion_grace_seconds += 1;
    target_config.account_deletion_grace_seconds += 1;
    target_config.audit_retention_days += 1;
    target_config.object_gc_grace_seconds += 1;
    target_config.admin_usernames = vec!["target-admin@example.test".to_owned()];
    target_config.auth_rate_limits.login_user_limit += 1;
    target_config
        .auth_rate_limits
        .max_active_recovery_challenges += 1;

    let fields = runtime_policy_drift_fields(&archived, &target_config).unwrap();
    for expected in [
        "registration_open",
        "relay_enabled",
        "relay_max_connections_per_user",
        "public_origin",
        "web_dir",
        "max_object_bytes",
        "max_request_bytes",
        "history_retention_days",
        "record_restore_retention_days",
        "vault_deletion_grace_seconds",
        "account_deletion_grace_seconds",
        "audit_retention_days",
        "object_gc_grace_seconds",
        "admin_usernames",
        "auth_rate_limits",
    ] {
        assert!(
            fields.iter().any(|field| field == expected),
            "missing {expected}"
        );
    }
    let error = runtime_policy_drift_error(&fields).to_string();
    assert!(error.contains("admin_usernames"));
    assert!(error.contains("public_origin"));
    assert!(!error.contains("secret-admin@example.test"));
    assert!(!error.contains("private-origin.example.test"));
    assert!(!error.contains("target-admin@example.test"));
    assert!(!error.contains("target-origin.example.test"));
}

#[test]
fn archives_with_retired_relay_allowlists_restore_without_relay_drift() {
    // A summary written while Relay still had deployment allowlists.
    let config = test_config(PathBuf::new());
    let mut archived = serde_json::to_value(runtime_policy_summary(&config)).unwrap();
    archived["relay_allow_cidrs"] = serde_json::json!(["10.0.0.0/8", "192.168.0.0/16"]);
    archived["relay_allow_ports"] = serde_json::json!([22, 2200]);
    let archived: RuntimePolicySummary = serde_json::from_value(archived).unwrap();
    assert_eq!(archived.relay_allow_cidrs, ["10.0.0.0/8", "192.168.0.0/16"]);
    assert_eq!(archived.relay_allow_ports, [22, 2200]);
    assert!(
        runtime_policy_drift_fields(&archived, &config)
            .unwrap()
            .is_empty()
    );

    // Summaries that predate the optional port list, or that omit the
    // CIDR list entirely, parse the same way.
    let mut minimal = serde_json::to_value(runtime_policy_summary(&config)).unwrap();
    let object = minimal.as_object_mut().unwrap();
    object.remove("relay_allow_cidrs");
    object.remove("relay_allow_ports");
    let minimal: RuntimePolicySummary = serde_json::from_value(minimal).unwrap();
    assert!(minimal.relay_allow_cidrs.is_empty());
    assert!(
        runtime_policy_drift_fields(&minimal, &config)
            .unwrap()
            .is_empty()
    );
}

#[test]
fn runtime_policy_drift_rejects_unknown_policy_versions() {
    let config = test_config(PathBuf::new());
    let mut archived = runtime_policy_summary(&config);
    archived.policy_version = RUNTIME_POLICY_VERSION + 1;
    let error = runtime_policy_drift_fields(&archived, &config).unwrap_err();
    assert_eq!(error.body.code, "BACKUP_POLICY_UNSUPPORTED");
}

async fn state_at(directory: &Path) -> AppState {
    secure_file::create_private_data_dir(directory).unwrap();
    open_state(
        &sqlite_url(&directory.join("atermius.db")),
        test_config(directory.to_owned()),
    )
    .await
    .unwrap()
}

#[tokio::test]
async fn sqlite_archive_policy_freezes_legacy_delete_deadlines_during_restore() {
    let data_dir = std::env::temp_dir().join(format!(
        "atermius-sqlite-archive-deadline-{}",
        Uuid::new_v4()
    ));
    let state = state_at(&data_dir).await;
    let user_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let record_id = Uuid::new_v4().to_string();
    let revision_id = Uuid::new_v4().to_string();
    let created_at = chrono::DateTime::parse_from_rfc3339("2025-01-02T03:04:05.123456Z")
        .unwrap()
        .with_timezone(&chrono::Utc);
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&user_id)
        .bind(format!("{user_id}@example.test"))
        .bind(created_at.to_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,created_at) VALUES(?,?,?)")
        .bind(&vault_id)
        .bind(&user_id)
        .bind(created_at.to_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO record_versions( \
             vault_id,record_id,revision_id,envelope,digest,commit_seq,device_id, \
             operation,created_at \
         ) VALUES(?,?,?,'{}','legacy',1,'legacy-device','delete',?)",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .bind(&revision_id)
    .bind(created_at.to_rfc3339())
    .execute(&state.db)
    .await
    .unwrap();
    state.db.close().await;

    // The restore target's current policy is deliberately much longer;
    // legacy rows must be frozen using the archive's policy summary.
    let mut target_config = test_config(data_dir.clone());
    target_config.record_restore_retention_days = 3650;
    let restored = crate::open_state_with_restore_policy(
        &sqlite_url(&data_dir.join("atermius.db")),
        target_config,
        7,
    )
    .await
    .unwrap();
    let restore_until: String = sqlx::query_scalar(
        "SELECT restore_until FROM record_versions WHERE vault_id=? AND record_id=? AND revision_id=?",
    )
    .bind(&vault_id)
    .bind(&record_id)
    .bind(&revision_id)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    let observed = chrono::DateTime::parse_from_rfc3339(&restore_until)
        .unwrap()
        .with_timezone(&chrono::Utc);
    assert_eq!(observed, created_at + chrono::Duration::days(7));

    restored.db.close().await;
    let _ = fs::remove_dir_all(&data_dir);
}

async fn sqlite_pool_readonly(path: &Path) -> sqlx::SqlitePool {
    // Plaintext fixture database, opened through the central helper.
    let options = database::sqlite_file_options(path, None)
        .read_only(true)
        .immutable(true)
        .foreign_keys(true);
    SqlitePoolOptions::new()
        .max_connections(1)
        .connect_with(options)
        .await
        .unwrap()
}

fn assert_exact_published_restore_stage_files(path: &Path) {
    let mut actual = fs::read_dir(path)
        .unwrap()
        .map(|entry| {
            entry
                .unwrap()
                .file_name()
                .into_string()
                .expect("restore stage entry name must be UTF-8")
        })
        .collect::<Vec<_>>();
    let mut expected = RESTORE_STAGE_DATA_FILES
        .into_iter()
        .map(str::to_owned)
        .collect::<Vec<_>>();
    expected.push(RESTORE_STAGE_RECEIPT_FILE.to_owned());
    actual.sort();
    expected.sort();
    assert_eq!(
        actual, expected,
        "published stage contains only fixed files"
    );
}

async fn state_with_backup_retention(
    data_dir: &Path,
    archive_dir: &Path,
    key_path: &Path,
    retention_count: Option<&str>,
) -> AppState {
    state_with_backup_retention_and_database_key(
        data_dir,
        archive_dir,
        key_path,
        retention_count,
        None,
    )
    .await
}

async fn state_with_backup_retention_and_database_key(
    data_dir: &Path,
    archive_dir: &Path,
    key_path: &Path,
    retention_count: Option<&str>,
    database_key_file: Option<&Path>,
) -> AppState {
    secure_file::create_private_data_dir(data_dir).unwrap();
    fs::create_dir(archive_dir).unwrap();
    fs::set_permissions(archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    write_backup_key(key_path);
    let mut config = test_config(data_dir.to_owned());
    config.backup_archive_dir = Some(archive_dir.to_owned());
    config.backup_key_file = Some(key_path.to_owned());
    config.backup_retention_count = retention_count.map(Into::into);
    config.database_key_file = database_key_file.map(Path::to_path_buf);
    open_state(&sqlite_url(&data_dir.join("atermius.db")), config)
        .await
        .unwrap()
}

#[tokio::test]
#[ignore = "requires ATERMIUS_TEST_PG_URL naming a disposable PostgreSQL database"]
async fn postgres_running_backup_archive_is_visible_only_to_replication_resolver() {
    use std::str::FromStr;

    use sqlx::{postgres::PgConnectOptions, postgres::PgPoolOptions};

    let database_url = std::env::var("ATERMIUS_TEST_PG_URL")
        .expect("ATERMIUS_TEST_PG_URL is required for the PostgreSQL archive resolver test");
    let options = PgConnectOptions::from_str(&database_url).unwrap();
    let database = options
        .get_database()
        .expect("PostgreSQL test URL names a database")
        .to_ascii_lowercase();
    assert!(
        database.starts_with("atermius_test") || database.starts_with("atermius_pg_test"),
        "archive resolver test requires an explicitly disposable PostgreSQL database"
    );
    let admin_pool = PgPoolOptions::new()
        .max_connections(2)
        .connect_with(options.clone())
        .await
        .unwrap();
    let schema = format!("atermius_pg_backup_resolver_{}", Uuid::new_v4().simple());
    sqlx::query(&format!("CREATE SCHEMA \"{schema}\""))
        .execute(&admin_pool)
        .await
        .unwrap();
    let pg_pool = PgPoolOptions::new()
        .max_connections(2)
        .connect_with(options.options([("search_path", format!("\"{schema}\""))]))
        .await
        .unwrap();

    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let mut state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;
    state.pg_sync_only = true;
    state.pg_sync_pool = Some(pg_pool.clone());

    let result = async {
        sqlx::raw_sql(
            "CREATE TABLE instance_admin_jobs ( \
               job_id TEXT PRIMARY KEY, action TEXT NOT NULL, status TEXT NOT NULL, \
               request_origin TEXT NOT NULL, requested_at TIMESTAMPTZ NOT NULL, \
               started_at TIMESTAMPTZ, finished_at TIMESTAMPTZ, \
               archive_timestamp TEXT, archive_bytes BIGINT \
             )",
        )
        .execute(&pg_pool)
        .await
        .map_err(|error| std::io::Error::other(error.to_string()))?;
        let archive_id = Uuid::new_v4().to_string();
        let timestamp = chrono::Utc::now().format("%Y%m%dT%H%M%S%.3fZ").to_string();
        let archive_path =
            archive_dir.join(format!("atermius-backup-{timestamp}-{archive_id}.atb"));
        fs::write(&archive_path, b"published encrypted archive bytes")?;
        fs::set_permissions(&archive_path, fs::Permissions::from_mode(0o600))?;
        let archive_bytes = fs::metadata(&archive_path)?.len() as i64;
        sqlx::query(
            "INSERT INTO instance_admin_jobs( \
                 job_id,action,status,request_origin,requested_at,started_at, \
                 archive_timestamp,archive_bytes \
             ) VALUES($1,'backup','running','manual',clock_timestamp(), \
                      clock_timestamp(),$2,$3)",
        )
        .bind(&archive_id)
        .bind(&timestamp)
        .bind(archive_bytes)
        .execute(&pg_pool)
        .await
        .map_err(|error| std::io::Error::other(error.to_string()))?;

        let settings = configured_backup_paths(&state.config).map_err(|error| {
            std::io::Error::other(format!("backup settings rejected: {}", error.body.code))
        })?;
        let internal_path = generated_archive_path_for_id(&state, &settings, &archive_id, "manual")
            .await
            .map_err(|error| {
                std::io::Error::other(format!(
                    "internal archive lookup failed: {}",
                    error.body.code
                ))
            })?;
        let public_sources = list_server_generated_restore_sources_with_settings(&state, &settings)
            .await
            .map_err(|error| {
                std::io::Error::other(format!(
                    "public archive listing failed: {}",
                    error.body.code
                ))
            })?;
        Ok::<_, std::io::Error>((archive_path, internal_path, public_sources))
    }
    .await;

    state.db.close().await;
    pg_pool.close().await;
    sqlx::query(&format!("DROP SCHEMA IF EXISTS \"{schema}\" CASCADE"))
        .execute(&admin_pool)
        .await
        .unwrap();
    admin_pool.close().await;
    let _ = fs::remove_dir_all(&root);
    let (archive_path, internal_path, public_sources) = result.unwrap();
    assert_eq!(internal_path.as_deref(), Some(archive_path.as_path()));
    assert!(
        public_sources.is_empty(),
        "a running producer archive must not appear in the public restore catalog"
    );
}

async fn create_registered_backup(
    state: &AppState,
    archive_dir: &Path,
    key_path: &Path,
    archive_id: &str,
    config: &Config,
) -> (PathBuf, String) {
    let timestamp = chrono::Utc::now().format("%Y%m%dT%H%M%S%.3fZ").to_string();
    let archive_path = archive_dir.join(format!("atermius-backup-{timestamp}-{archive_id}.atb"));
    backup_instance(
        config,
        &sqlite_url(&config.data_dir.join("atermius.db")),
        &archive_path,
        key_path,
    )
    .await
    .unwrap();
    let created_at = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
    sqlx::query(
        "INSERT INTO instance_admin_jobs(
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,
            archive_timestamp,status,requested_at,started_at,finished_at,result_code
         ) VALUES(?,?,?,?,? ,?,'succeeded',?, ?,?,'completed')",
    )
    .bind(archive_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind("backup")
    .bind(&timestamp)
    .bind(&created_at)
    .bind(&created_at)
    .bind(&created_at)
    .execute(&state.db)
    .await
    .unwrap();
    (archive_path, timestamp)
}

async fn insert_running_restore_job(state: &AppState, job_id: &str, archive_id: &str) {
    let now = crate::now_rfc3339();
    sqlx::query(
        "INSERT INTO instance_admin_jobs(
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,archive_id,
            status,requested_at,started_at
         ) VALUES(?,?,?,?, 'restore',?,'running',?,?)",
    )
    .bind(job_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(archive_id)
    .bind(&now)
    .bind(&now)
    .execute(&state.db)
    .await
    .unwrap();
}

struct ScopedEnvOverride {
    key: &'static str,
    original: Option<std::ffi::OsString>,
}

impl ScopedEnvOverride {
    fn set(key: &'static str, value: &str) -> Self {
        let original = std::env::var_os(key);
        // This opt-in acceptance is run with one Rust test thread because
        // it exercises multiple disposable database endpoints.
        unsafe { std::env::set_var(key, value) };
        Self { key, original }
    }
}

impl Drop for ScopedEnvOverride {
    fn drop(&mut self) {
        match self.original.as_ref() {
            Some(value) => unsafe { std::env::set_var(self.key, value) },
            None => unsafe { std::env::remove_var(self.key) },
        }
    }
}

struct ReadyRestoreInstallFixture {
    root: PathBuf,
    data_dir: PathBuf,
    archive_dir: PathBuf,
    config: Config,
    job_id: String,
    generation: String,
}

async fn ready_restore_install_fixture() -> ReadyRestoreInstallFixture {
    ready_restore_install_fixture_with_database_key(None).await
}

async fn ready_restore_install_fixture_with_database_key(
    database_key_byte: Option<u8>,
) -> ReadyRestoreInstallFixture {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let database_key_path = database_key_byte.map(|byte| {
        let path = root.join("database.key");
        write_private_file(&path, &[byte; 32]).unwrap();
        path
    });
    let state = state_with_backup_retention_and_database_key(
        &data_dir,
        &archive_dir,
        &key_path,
        None,
        database_key_path.as_deref(),
    )
    .await;
    let _server_lock = crate::acquire_runtime_lock(&data_dir).unwrap();

    let archive_id = Uuid::new_v4().to_string();
    create_registered_backup(&state, &archive_dir, &key_path, &archive_id, &state.config).await;
    let job_id = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &job_id, &archive_id).await;
    run_configured_admin_restore_stage(
        &state,
        &job_id,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();

    let stage_dir = archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{job_id}"));
    let generation = read_restore_stage_receipt(&stage_dir).unwrap().generation;
    let status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(status, "succeeded");
    let config = (*state.config).clone();
    // Model an operator stopping the source cleanly and checkpointing the
    // WAL before invoking the read-only installer. The installer itself
    // never checkpoints or otherwise writes to this source volume.
    drop(_server_lock);
    checkpoint_and_close(&state).await;
    for suffix in ["-wal", "-shm"] {
        let sidecar = PathBuf::from(format!(
            "{}{}",
            data_dir.join("atermius.db").display(),
            suffix
        ));
        match fs::symlink_metadata(&sidecar) {
            Ok(metadata)
                if metadata.file_type().is_file() && (suffix == "-shm" || metadata.len() == 0) =>
            {
                // A completed checkpoint plus a closed pool can leave an
                // empty WAL or stale shared-memory index. This fixture
                // models the operator's verified offline cleanup step.
                fs::remove_file(sidecar).unwrap();
            }
            Ok(metadata) => panic!(
                "fixture checkpoint left unsafe {suffix} sidecar ({} bytes)",
                metadata.len()
            ),
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => panic!("could not inspect fixture {suffix} sidecar: {error}"),
        }
    }
    for suffix in ["-wal", "-shm", "-journal"] {
        let sidecar = PathBuf::from(format!(
            "{}{}",
            data_dir.join("atermius.db").display(),
            suffix
        ));
        if let Ok(metadata) = fs::symlink_metadata(&sidecar) {
            panic!(
                "checkpointed, closed fixture still has SQLite sidecar {sidecar:?} ({})",
                metadata.len()
            );
        }
    }

    ReadyRestoreInstallFixture {
        root,
        data_dir,
        archive_dir,
        config,
        job_id,
        generation,
    }
}

#[cfg(unix)]
fn snapshot_directory(path: &Path) -> std::collections::BTreeMap<String, (Vec<u8>, u32)> {
    use std::os::unix::fs::PermissionsExt;

    fs::read_dir(path)
        .unwrap()
        .map(|entry| {
            let entry = entry.unwrap();
            let metadata = entry.metadata().unwrap();
            assert!(metadata.is_file());
            (
                entry.file_name().into_string().unwrap(),
                (
                    fs::read(entry.path()).unwrap(),
                    metadata.permissions().mode() & 0o7777,
                ),
            )
        })
        .collect()
}

async fn fail_restore_job(state: &AppState, job_id: &str) {
    sqlx::query(
        "UPDATE instance_admin_jobs SET status='failed',finished_at=?,result_code='restore_failed' \
         WHERE job_id=? AND action='restore' AND status='running'",
    )
    .bind(crate::now_rfc3339())
    .bind(job_id)
    .execute(&state.db)
    .await
    .unwrap();
}

async fn insert_backup_source_row(state: &AppState, archive_id: &str, timestamp: Option<&str>) {
    let created_at = "2026-01-02T03:04:05.000Z";
    sqlx::query(
        "INSERT INTO instance_admin_jobs(
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,
            archive_timestamp,status,requested_at,started_at,finished_at,result_code
         ) VALUES(?,?,?,?, 'backup',?,'succeeded',?, ?,?,'completed')",
    )
    .bind(archive_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(timestamp)
    .bind(created_at)
    .bind(created_at)
    .bind(created_at)
    .execute(&state.db)
    .await
    .unwrap();
}

async fn insert_backup_job(state: &AppState, job_id: &str) {
    sqlx::query(
        "INSERT INTO instance_admin_jobs(job_id,request_id,requested_by_user_id,requested_by_device_id,action,status,requested_at,started_at,finished_at,result_code) \
         VALUES(?,?,? ,?,'backup','succeeded','2026-01-01T00:00:00.000Z','2026-01-01T00:00:00.000Z','2026-01-01T00:00:01.000Z','completed')",
    )
    .bind(job_id)
    .bind(Uuid::new_v4().to_string())
    .bind("retention-test-user")
    .bind("retention-test-device")
    .execute(&state.db)
    .await
    .unwrap();
}

fn retention_archive_name(timestamp: &str, job_id: &str) -> String {
    format!("atermius-backup-{timestamp}-{job_id}.atb")
}

fn write_retention_archive(archive_dir: &Path, timestamp: &str, job_id: &str) -> PathBuf {
    let path = archive_dir.join(retention_archive_name(timestamp, job_id));
    write_private_file(&path, b"fixture archive bytes").unwrap();
    path
}

#[cfg(unix)]
#[tokio::test]
async fn backup_retention_is_disabled_when_count_is_unset() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;
    let old_id = Uuid::new_v4().to_string();
    let new_id = Uuid::new_v4().to_string();
    insert_backup_job(&state, &old_id).await;
    insert_backup_job(&state, &new_id).await;
    let old_archive = write_retention_archive(&archive_dir, "20260101T000000.000Z", &old_id);
    let new_archive = write_retention_archive(&archive_dir, "20260102T000000.000Z", &new_id);

    crate::run_maintenance(&state).await.unwrap();

    assert!(old_archive.is_file());
    assert!(new_archive.is_file());
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn restore_source_catalog_requires_durable_id_and_safe_exact_archive_file() {
    use std::os::unix::fs::symlink;

    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;

    let timestamp = "20260102T030405.000Z";
    let valid_id = Uuid::new_v4().to_string();
    let symlink_id = Uuid::new_v4().to_string();
    let hardlink_id = Uuid::new_v4().to_string();
    let scheduled_id = Uuid::new_v4().to_string();
    let unregistered_id = Uuid::new_v4().to_string();
    for archive_id in [&valid_id, &symlink_id, &hardlink_id] {
        insert_backup_source_row(&state, archive_id, Some(timestamp)).await;
    }
    let valid_path = archive_dir.join(format!("atermius-backup-{timestamp}-{valid_id}.atb"));
    write_private_file(&valid_path, b"private generated archive").unwrap();
    let scheduled_epoch = chrono::DateTime::parse_from_rfc3339("2026-01-02T03:04:05Z")
        .unwrap()
        .timestamp();
    let scheduled_path =
        archive_dir.join(format!("atermius-backup-{timestamp}-{scheduled_id}.atb"));
    write_private_file(&scheduled_path, b"scheduled archive").unwrap();
    sqlx::query(
        "INSERT INTO instance_scheduled_backup_runs(
            run_id,scheduled_for,started_at,finished_at,status,result_code,
            migration_version,archive_bytes
         ) VALUES(?,?,?,?,'succeeded','completed',?,?)",
    )
    .bind(&scheduled_id)
    .bind(scheduled_epoch)
    .bind(scheduled_epoch)
    .bind(scheduled_epoch + 1)
    .bind(current_migration_version())
    .bind(b"scheduled archive".len() as i64)
    .execute(&state.db)
    .await
    .unwrap();
    let symlink_path = archive_dir.join(format!("atermius-backup-{timestamp}-{symlink_id}.atb"));
    let symlink_target = root.join("symlink-target.atb");
    write_private_file(&symlink_target, b"not a catalog source").unwrap();
    symlink(&symlink_target, &symlink_path).unwrap();
    let hardlink_path = archive_dir.join(format!("atermius-backup-{timestamp}-{hardlink_id}.atb"));
    let hardlink_target = root.join("hardlink-target.atb");
    write_private_file(&hardlink_target, b"hard-linked archive").unwrap();
    fs::hard_link(&hardlink_target, &hardlink_path).unwrap();
    write_private_file(
        &archive_dir.join(format!("atermius-backup-{timestamp}-{unregistered_id}.atb")),
        b"unregistered file",
    )
    .unwrap();

    let settings = configured_backup_paths(&state.config).unwrap();
    let sources = list_server_generated_restore_sources_with_settings(&state, &settings)
        .await
        .unwrap();
    assert_eq!(sources.len(), 2);
    let manual_source = sources
        .iter()
        .find(|source| source.archive_id == valid_id)
        .unwrap();
    assert_eq!(manual_source.origin, "manual");
    assert_eq!(
        manual_source.archive_bytes,
        b"private generated archive".len() as u64
    );
    assert_eq!(manual_source.created_at, "2026-01-02T03:04:05.000Z");
    let scheduled_source = sources
        .iter()
        .find(|source| source.archive_id == scheduled_id)
        .unwrap();
    assert_eq!(scheduled_source.origin, "scheduled");
    assert_eq!(
        scheduled_source.archive_bytes,
        b"scheduled archive".len() as u64
    );
    assert!(
        !server_generated_restore_source_exists(
            &state,
            &symlink_id,
            crate::backup_replication::ArchiveSource::Local,
            &configured_backup_paths(&state.config).unwrap()
        )
        .await
        .unwrap()
    );

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn online_restore_stages_under_runtime_lock_preserves_live_data_and_recovers_once() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;
    let live_generation = state.instance.generation.clone();
    let user_id = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&user_id)
        .bind("preserved@example.test")
        .bind(crate::now_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
    let archive_id = Uuid::new_v4().to_string();
    let (archive_path, _) =
        create_registered_backup(&state, &archive_dir, &key_path, &archive_id, &state.config).await;
    let job_id = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &job_id, &archive_id).await;

    let _runtime_lock = crate::acquire_runtime_lock(&data_dir).unwrap();
    run_configured_admin_restore_stage(
        &state,
        &job_id,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap();

    let target = archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{job_id}"));
    assert!(target.is_dir());
    assert_exact_published_restore_stage_files(&target);
    let receipt = read_restore_stage_receipt(&target).unwrap();
    assert_eq!(receipt.job_id, job_id);
    assert_eq!(receipt.archive_id, archive_id);
    assert_eq!(receipt.archive_sha256, hash_file(&archive_path).unwrap().1);
    let expected_policy_sha256 = runtime_policy_sha256(&state.config).unwrap();
    assert_eq!(
        receipt.runtime_policy_sha256.as_deref(),
        Some(expected_policy_sha256.as_str())
    );
    assert_ne!(receipt.generation, live_generation);
    let durable_digest: String =
        sqlx::query_scalar("SELECT archive_sha256 FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(durable_digest, receipt.archive_sha256);
    let stage_pool = sqlite_pool_readonly(&target.join("atermius.db")).await;
    let staged_user_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&stage_pool)
        .await
        .unwrap();
    stage_pool.close().await;
    assert_exact_published_restore_stage_files(&target);
    assert_eq!(staged_user_count, 1);
    assert_eq!(state.instance.generation, live_generation);
    let live_user_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(live_user_count, 1);

    let duplicate = run_configured_admin_restore_stage(
        &state,
        &job_id,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap_err();
    assert_eq!(duplicate.body.code, "RESTORE_STAGE_EXISTS");
    assert_eq!(
        read_restore_stage_receipt(&target).unwrap().archive_sha256,
        durable_digest
    );

    // Retention can prune the source after the maintenance lock is
    // released but before the completion row/audit is committed.
    fs::remove_file(&archive_path).unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    assert_exact_published_restore_stage_files(&target);
    let status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(status, "succeeded");
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    let completed_audits: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_completed'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(completed_audits, 1);

    drop(_runtime_lock);
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn offline_install_copies_ready_stage_and_never_changes_source_volume() {
    use std::os::unix::fs::PermissionsExt;

    let fixture = ready_restore_install_fixture().await;
    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    fs::set_permissions(&target_parent, fs::Permissions::from_mode(0o700)).unwrap();
    let target = target_parent.join("data");
    let stage_dir = fixture
        .archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{}", fixture.job_id));
    let source_before = snapshot_directory(&fixture.data_dir);
    let stage_before = snapshot_directory(&stage_dir);

    let generation =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap();

    assert_eq!(generation, fixture.generation);
    assert_eq!(snapshot_directory(&fixture.data_dir), source_before);
    assert_eq!(snapshot_directory(&stage_dir), stage_before);
    let mut installed = fs::read_dir(&target)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect::<Vec<_>>();
    let mut expected = RESTORE_STAGE_DATA_FILES
        .into_iter()
        .map(str::to_owned)
        .collect::<Vec<_>>();
    installed.sort();
    expected.sort();
    assert_eq!(installed, expected, "only the fixed payload is installed");
    for name in RESTORE_STAGE_DATA_FILES {
        assert_eq!(
            fs::metadata(target.join(name))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
    }
    assert_eq!(
        fs::metadata(&target).unwrap().permissions().mode() & 0o777,
        0o700
    );
    validate_installed_restore_payload(&target, &fixture.generation, None)
        .await
        .unwrap();

    fs::remove_dir_all(fixture.root).unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn offline_install_rejects_policy_drift_and_legacy_receipts_without_publication() {
    let fixture = ready_restore_install_fixture().await;
    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    let target = target_parent.join("data");
    let source_before = snapshot_directory(&fixture.data_dir);
    let stage_dir = fixture
        .archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{}", fixture.job_id));
    let stage_before = snapshot_directory(&stage_dir);

    let receipt_path = stage_dir.join(RESTORE_STAGE_RECEIPT_FILE);
    let original_receipt = fs::read(&receipt_path).unwrap();
    let mut mismatched_receipt: serde_json::Value =
        serde_json::from_slice(&original_receipt).unwrap();
    mismatched_receipt["archive_sha256"] = serde_json::Value::String("0".repeat(64));
    fs::write(
        &receipt_path,
        serde_json::to_vec(&mismatched_receipt).unwrap(),
    )
    .unwrap();
    let binding_mismatch =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(binding_mismatch.body.code, "RESTORE_STAGE_UNAVAILABLE");
    assert!(!target.exists());
    fs::write(&receipt_path, &original_receipt).unwrap();

    let mut changed_policy = fixture.config.clone();
    changed_policy.relay_enabled = true;
    let drift = install_configured_admin_restore_stage(changed_policy, &fixture.job_id, &target)
        .await
        .unwrap_err();
    assert_eq!(drift.body.code, "RUNTIME_POLICY_DRIFT");
    assert!(!target.exists());
    assert_eq!(snapshot_directory(&fixture.data_dir), source_before);
    assert_eq!(snapshot_directory(&stage_dir), stage_before);

    let mut legacy: serde_json::Value =
        serde_json::from_slice(&fs::read(&receipt_path).unwrap()).unwrap();
    legacy
        .as_object_mut()
        .unwrap()
        .remove("runtime_policy_sha256");
    fs::write(&receipt_path, serde_json::to_vec(&legacy).unwrap()).unwrap();
    let legacy_receipt = read_restore_stage_receipt(&stage_dir).unwrap();
    assert!(legacy_receipt.runtime_policy_sha256.is_none());
    let legacy =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(legacy.body.code, "RESTORE_STAGE_POLICY_UNVERIFIABLE");
    assert!(!target.exists());
    assert_eq!(snapshot_directory(&fixture.data_dir), source_before);

    fs::remove_dir_all(fixture.root).unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn offline_install_requires_existing_private_unlocked_source_lock() {
    use std::os::unix::fs::PermissionsExt;

    let fixture = ready_restore_install_fixture().await;
    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    let target = target_parent.join("data");
    let lock_path = fixture.data_dir.join("server.lock");
    let source_before = snapshot_directory(&fixture.data_dir);

    for (suffix, contents) in [
        ("-wal", &b"uncheckpointed source database state"[..]),
        ("-shm", &b""[..]),
        ("-journal", &b"rollback journal"[..]),
    ] {
        let sidecar = PathBuf::from(format!(
            "{}{}",
            fixture.data_dir.join("atermius.db").display(),
            suffix
        ));
        fs::write(&sidecar, contents).unwrap();
        let source_with_sidecar = snapshot_directory(&fixture.data_dir);
        let rejected = install_configured_admin_restore_stage(
            fixture.config.clone(),
            &fixture.job_id,
            &target,
        )
        .await
        .unwrap_err();
        assert_eq!(rejected.body.code, "RESTORE_SOURCE_NOT_QUIESCENT");
        assert_eq!(snapshot_directory(&fixture.data_dir), source_with_sidecar);
        assert!(!target.exists());
        fs::remove_file(sidecar).unwrap();
    }

    fs::remove_file(&lock_path).unwrap();
    let source_without_lock = snapshot_directory(&fixture.data_dir);
    let absent =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(absent.body.code, "SERVER_LOCK_UNAVAILABLE");
    assert!(!lock_path.exists(), "installer must not create the lock");
    assert_eq!(snapshot_directory(&fixture.data_dir), source_without_lock);
    assert!(!target.exists());

    fs::write(&lock_path, b"").unwrap();
    fs::set_permissions(&lock_path, fs::Permissions::from_mode(0o644)).unwrap();
    let invalid_lock_mode =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(invalid_lock_mode.body.code, "INTERNAL");
    assert_eq!(
        fs::metadata(&lock_path).unwrap().permissions().mode() & 0o777,
        0o644,
        "installer must not chmod an unsafe pre-existing lock"
    );

    fs::remove_file(&lock_path).unwrap();
    let _held_lock = crate::acquire_runtime_lock(&fixture.data_dir).unwrap();
    let source_while_locked = snapshot_directory(&fixture.data_dir);
    let locked =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(locked.body.code, "SERVER_RUNNING");
    assert_eq!(snapshot_directory(&fixture.data_dir), source_while_locked);
    assert!(!target.exists());
    drop(_held_lock);
    assert_ne!(source_before, source_without_lock);

    fs::remove_dir_all(fixture.root).unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn offline_install_rejects_extra_stage_entries_and_existing_targets() {
    use std::os::unix::fs::PermissionsExt;

    let fixture = ready_restore_install_fixture().await;
    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    let target = target_parent.join("data");
    let stage_dir = fixture
        .archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{}", fixture.job_id));

    let wal = stage_dir.join("atermius.db-wal");
    fs::write(&wal, b"unexpected sidecar").unwrap();
    fs::set_permissions(&wal, fs::Permissions::from_mode(0o600)).unwrap();
    let extra =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(extra.body.code, "RESTORE_STAGE_UNAVAILABLE");
    assert!(!target.exists());
    fs::remove_file(&wal).unwrap();

    fs::create_dir(&target).unwrap();
    fs::set_permissions(&target, fs::Permissions::from_mode(0o700)).unwrap();
    fs::write(target.join("sentinel"), b"preserve existing target").unwrap();
    let existing =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(existing.body.code, "RESTORE_TARGET_EXISTS");
    assert_eq!(
        fs::read(target.join("sentinel")).unwrap(),
        b"preserve existing target"
    );

    fs::remove_dir_all(fixture.root).unwrap();
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn offline_install_rejects_corrupt_database_and_unsafe_key_permissions() {
    use std::os::unix::fs::PermissionsExt;

    let fixture = ready_restore_install_fixture().await;
    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    let target = target_parent.join("data");
    let stage_dir = fixture
        .archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{}", fixture.job_id));
    let source_before = snapshot_directory(&fixture.data_dir);

    let database = stage_dir.join("atermius.db");
    let database_bytes = fs::read(&database).unwrap();
    fs::write(&database, b"invalid sqlite database").unwrap();
    let corrupt =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(corrupt.body.code, "INTERNAL");
    assert!(!target.exists());
    fs::write(&database, &database_bytes).unwrap();

    let key = stage_dir.join("auth-rate-limit.key");
    fs::set_permissions(&key, fs::Permissions::from_mode(0o644)).unwrap();
    let unsafe_key =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap_err();
    assert_eq!(unsafe_key.body.code, "INTERNAL");
    assert!(!target.exists());
    assert_eq!(
        fs::metadata(&key).unwrap().permissions().mode() & 0o777,
        0o644,
        "installer must not repair permissions on the source stage"
    );
    assert_eq!(snapshot_directory(&fixture.data_dir), source_before);

    fs::remove_dir_all(fixture.root).unwrap();
}

#[test]
fn post_publish_sync_failure_reports_target_published_and_inspect_before_retry() {
    assert!(map_published_parent_sync(Ok(())).is_ok());

    let error =
        map_published_parent_sync(Err(io::Error::other("injected fsync failure"))).unwrap_err();
    assert_eq!(error.body.code, "RESTORE_PUBLISHED_DURABILITY_UNCERTAIN");
    assert!(error.body.message.contains("target was published"));
    assert!(error.body.message.contains("durability sync is uncertain"));
    assert!(
        error
            .body
            .message
            .contains("inspect the target before retrying")
    );
}

#[cfg(unix)]
#[tokio::test]
async fn online_restore_rejects_invalid_source_policy_drift_and_maintenance_lock_contention() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;

    let missing_job = Uuid::new_v4().to_string();
    let missing_archive = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &missing_job, &missing_archive).await;
    let missing = run_configured_admin_restore_stage(
        &state,
        &missing_job,
        &missing_archive,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap_err();
    assert_eq!(missing.body.code, "RESTORE_SOURCE_UNAVAILABLE");
    assert!(
        !archive_dir
            .join("restore-staging")
            .join(format!("atermius-restore-{missing_job}"))
            .exists()
    );
    fail_restore_job(&state, &missing_job).await;

    let archive_id = Uuid::new_v4().to_string();
    let mut drifted_config = (*state.config).clone();
    drifted_config.relay_enabled = true;
    create_registered_backup(
        &state,
        &archive_dir,
        &key_path,
        &archive_id,
        &drifted_config,
    )
    .await;
    let drift_job = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &drift_job, &archive_id).await;
    let drift = run_configured_admin_restore_stage(
        &state,
        &drift_job,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap_err();
    assert_eq!(drift.body.code, "RUNTIME_POLICY_DRIFT");
    let drift_target = archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{drift_job}"));
    let drift_temporary = archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{drift_job}.staging"));
    assert!(!drift_target.exists());
    assert!(!drift_temporary.exists());
    let drift_digest: Option<String> =
        sqlx::query_scalar("SELECT archive_sha256 FROM instance_admin_jobs WHERE job_id=?")
            .bind(&drift_job)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert!(drift_digest.is_none());
    fail_restore_job(&state, &drift_job).await;

    let lock_job = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &lock_job, &archive_id).await;
    let maintenance_lock = crate::acquire_maintenance_run_lock(&data_dir).unwrap();
    let contention = run_configured_admin_restore_stage(
        &state,
        &lock_job,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap_err();
    assert_eq!(contention.body.code, "MAINTENANCE_ALREADY_RUNNING");
    drop(maintenance_lock);
    assert!(
        !archive_dir
            .join("restore-staging")
            .join(format!("atermius-restore-{lock_job}"))
            .exists()
    );
    fail_restore_job(&state, &lock_job).await;

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn restore_recovery_interrupts_absent_and_invalid_targets_without_blocking_live_data() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;
    let staging_dir = ensure_restore_staging_dir(&archive_dir).unwrap();

    let absent_job = Uuid::new_v4().to_string();
    let absent_archive = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &absent_job, &absent_archive).await;
    let temporary = staging_dir.join(format!("atermius-restore-{absent_job}.staging"));
    create_private_dir(&temporary).unwrap();
    write_private_file(&temporary.join("partial"), b"partial staged restore").unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    assert!(!temporary.exists());
    let absent_status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&absent_job)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(absent_status, "interrupted");
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    let interrupted_events: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_interrupted'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(interrupted_events, 1);

    let invalid_job = Uuid::new_v4().to_string();
    let invalid_archive = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &invalid_job, &invalid_archive).await;
    let invalid_target = staging_dir.join(format!("atermius-restore-{invalid_job}"));
    create_private_dir(&invalid_target).unwrap();
    write_private_file(&invalid_target.join(RESTORE_STAGE_RECEIPT_FILE), b"{}").unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();
    let invalid_status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&invalid_job)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(invalid_status, "interrupted");
    assert_eq!(
        fs::read(invalid_target.join(RESTORE_STAGE_RECEIPT_FILE)).unwrap(),
        b"{}",
        "untrusted restore output must remain untouched"
    );

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn restore_recovery_does_not_block_startup_when_optional_backup_config_is_unavailable() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;

    let job_id = Uuid::new_v4().to_string();
    let archive_id = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &job_id, &archive_id).await;
    let mut unavailable_config = (*state.config).clone();
    unavailable_config.backup_archive_dir = None;
    unavailable_config.backup_key_file = None;
    let startup_state = AppState {
        config: std::sync::Arc::new(unavailable_config),
        ..state.clone()
    };

    crate::admin::recover_interrupted_jobs(&startup_state)
        .await
        .unwrap();
    let status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(status, "interrupted");
    let audits: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='admin.restore_interrupted'",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(audits, 1);
    assert!(
        !archive_dir
            .join("restore-staging")
            .join(format!("atermius-restore-{job_id}"))
            .exists()
    );

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn restore_recovery_requires_private_archived_key_files() {
    use std::os::unix::fs::PermissionsExt;

    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, None).await;
    let archive_id = Uuid::new_v4().to_string();
    let _ =
        create_registered_backup(&state, &archive_dir, &key_path, &archive_id, &state.config).await;
    let job_id = Uuid::new_v4().to_string();
    insert_running_restore_job(&state, &job_id, &archive_id).await;
    run_configured_admin_restore_stage(
        &state,
        &job_id,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
    )
    .await
    .unwrap();

    let target = archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{job_id}"));
    let auth_key = target.join("auth-rate-limit.key");
    let key_bytes = fs::read(&auth_key).unwrap();
    fs::set_permissions(&auth_key, fs::Permissions::from_mode(0o644)).unwrap();
    crate::admin::recover_interrupted_jobs(&state)
        .await
        .unwrap();

    let status: String =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(status, "interrupted");
    assert_eq!(fs::read(&auth_key).unwrap(), key_bytes);
    assert_eq!(
        fs::metadata(&auth_key).unwrap().permissions().mode() & 0o777,
        0o644,
        "untrusted staged key permissions must not be modified during recovery"
    );

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn backup_retention_keeps_newest_count_and_protects_cli_and_non_files() {
    use std::os::unix::fs::symlink;

    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, Some("2")).await;
    let old_id = Uuid::new_v4().to_string();
    let middle_id = Uuid::new_v4().to_string();
    let newest_id = Uuid::new_v4().to_string();
    for job_id in [&old_id, &middle_id, &newest_id] {
        insert_backup_job(&state, job_id).await;
    }

    let oldest = write_retention_archive(&archive_dir, "20260101T000000.000Z", &old_id);
    let middle = write_retention_archive(&archive_dir, "20260102T000000.000Z", &middle_id);
    let newest = write_retention_archive(&archive_dir, "20260103T000000.000Z", &newest_id);

    // A CLI archive can use the server naming shape, but without a
    // durable admin-job UUID it is outside the retention set.
    let cli_id = Uuid::new_v4().to_string();
    let cli_archive = write_retention_archive(&archive_dir, "20260104T000000.000Z", &cli_id);
    let unrelated = archive_dir.join("operator-kept.atb");
    write_private_file(&unrelated, b"operator archive").unwrap();

    // Matching names do not make links or directories eligible.
    let symlink_target = root.join("symlink-target.atb");
    fs::write(&symlink_target, b"keep target").unwrap();
    let symlink_archive = archive_dir.join(retention_archive_name("20260105T000000.000Z", &old_id));
    symlink(&symlink_target, &symlink_archive).unwrap();
    let directory_archive =
        archive_dir.join(retention_archive_name("20260106T000000.000Z", &middle_id));
    fs::create_dir(&directory_archive).unwrap();

    crate::run_maintenance(&state).await.unwrap();

    assert!(!oldest.exists(), "oldest server backup should be pruned");
    assert!(middle.is_file());
    assert!(newest.is_file());
    assert!(cli_archive.is_file(), "CLI archive must not be pruned");
    assert!(unrelated.is_file(), "unrelated archive name must be kept");
    assert!(
        fs::symlink_metadata(&symlink_archive)
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert_eq!(fs::read(&symlink_target).unwrap(), b"keep target");
    assert!(directory_archive.is_dir());

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn malformed_backup_retention_config_fails_without_deleting_archives() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, Some("0")).await;
    let first_id = Uuid::new_v4().to_string();
    let second_id = Uuid::new_v4().to_string();
    insert_backup_job(&state, &first_id).await;
    insert_backup_job(&state, &second_id).await;
    let first = write_retention_archive(&archive_dir, "20260101T000000.000Z", &first_id);
    let second = write_retention_archive(&archive_dir, "20260102T000000.000Z", &second_id);

    let error = crate::run_maintenance(&state).await.unwrap_err();

    assert_eq!(error.body.code, "INTERNAL");
    assert!(first.is_file());
    assert!(second.is_file());
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

async fn checkpoint_and_close(state: &AppState) {
    let (busy, _log_frames, _checkpointed_frames): (i64, i64, i64) =
        sqlx::query_as("PRAGMA wal_checkpoint(TRUNCATE)")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(busy, 0, "test fixture database checkpoint was busy");
    state.db.close().await;
}

fn temp_root() -> PathBuf {
    let path = std::env::temp_dir().join(format!("atermius-backup-{}", Uuid::new_v4()));
    fs::create_dir(&path).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
    path
}

fn write_backup_key(path: &Path) -> [u8; 32] {
    let key = [0x51; 32];
    write_private_file(path, &key).unwrap();
    key
}

async fn seed_instance(state: &AppState) -> (String, String, String) {
    let user = Uuid::new_v4().to_string();
    let device = Uuid::new_v4().to_string();
    let vault = Uuid::new_v4().to_string();
    let generation = state.instance.generation.clone();
    let now = chrono::Utc::now().to_rfc3339();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&user)
        .bind("backup@example.test")
        .bind(&now)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at) VALUES(?,?,?, ?, ?, ?)")
        .bind(&device)
        .bind(&user)
        .bind("backup device")
        .bind("signing-public")
        .bind("encryption-public")
        .bind(&now)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO sessions(session_id,user_id,device_id,family_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?)")
        .bind(Uuid::new_v4().to_string())
        .bind(&user)
        .bind(&device)
        .bind(Uuid::new_v4().to_string())
        .bind("access-hash")
        .bind("refresh-hash")
        .bind(&now)
        .bind(&now)
        .bind(&now)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id,state,active_epoch,membership_version,quota_bytes,created_at) VALUES(?,?,'active',1,1,1073741824,?)")
        .bind(&vault)
        .bind(&user)
        .bind(&now)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES(?,?,'owner','active',?)")
        .bind(&vault)
        .bind(&user)
        .bind(&now)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO blob_objects(vault_id,object_id,bytes,size,sha256,created_at) VALUES(?,?,X'01020304',4,'sha','2026-01-01T00:00:00Z')")
        .bind(&vault)
        .bind(Uuid::new_v4().to_string())
        .execute(&state.db)
        .await
        .unwrap();
    (generation, user, vault)
}

#[tokio::test]
async fn encrypted_backup_restore_preserves_objects_and_rotates_generation() {
    let root = temp_root();
    let source = root.join("active");
    let target = root.join("restored");
    let archive = root.join("instance.atb");
    let key_path = root.join("backup.key");
    write_backup_key(&key_path);
    let state = state_at(&source).await;
    let original_rate_key =
        Zeroizing::new(secure_file::read_private_key(&source.join("auth-rate-limit.key")).unwrap());
    let (old_generation, user, vault) = seed_instance(&state).await;
    let device_id: String = sqlx::query_scalar("SELECT device_id FROM devices WHERE user_id=?")
        .bind(&user)
        .fetch_one(&state.db)
        .await
        .unwrap();
    let old_totp_step = chrono::Utc::now().timestamp().div_euclid(30) - 10;
    let encrypted_seed = serde_json::json!({
        "version": 1,
        "nonce": "opaque-nonce",
        "ciphertext": "opaque-encrypted-seed",
    })
    .to_string();
    sqlx::query(
        "INSERT INTO auth_mfa(\
            user_id,totp_seed_envelope,enabled_at,last_totp_step,\
            pending_seed_envelope,pending_expires_at,pending_credential_version\
         ) VALUES(?,?,?,?,?,?,?)",
    )
    .bind(&user)
    .bind(&encrypted_seed)
    .bind(chrono::Utc::now().timestamp())
    .bind(old_totp_step)
    .bind("pending-encrypted-seed")
    .bind(chrono::Utc::now().timestamp() + 600)
    .bind(1_i64)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO auth_mfa_recovery_codes(code_id,user_id,salt,code_hash,created_at) \
         VALUES(?,?,?,?,?)",
    )
    .bind(Uuid::new_v4().to_string())
    .bind(&user)
    .bind("ab".repeat(11))
    .bind("cd".repeat(32))
    .bind(chrono::Utc::now().timestamp())
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO auth_mfa_login_challenges \
         (challenge_id_hash,user_id,device_id,credential_version,expires_at) \
         VALUES(?,?,?,?,?)",
    )
    .bind("ef".repeat(32))
    .bind(&user)
    .bind(&device_id)
    .bind(1_i64)
    .bind(chrono::Utc::now().timestamp() + 300)
    .execute(&state.db)
    .await
    .unwrap();

    let pending_user = Uuid::new_v4().to_string();
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(&pending_user)
        .bind("pending-mfa@example.test")
        .bind(crate::now_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO auth_mfa(user_id,pending_seed_envelope,pending_expires_at,pending_credential_version) \
         VALUES(?,?,?,?)",
    )
    .bind(&pending_user)
    .bind("pending-only-seed")
    .bind(chrono::Utc::now().timestamp() + 600)
    .bind(1_i64)
    .execute(&state.db)
    .await
    .unwrap();
    backup_instance_from_pool(&state.db, &state.config, &archive, &key_path)
        .await
        .unwrap();
    assert_eq!(
        fs::metadata(&archive).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let mut drifted_config = test_config(source.clone());
    drifted_config.admin_usernames = vec!["restore-drift@example.test".to_owned()];
    let rejected = restore_instance_with_runtime_policy_drift(
        drifted_config.clone(),
        &archive,
        &key_path,
        &target,
        false,
    )
    .await
    .unwrap_err();
    assert_eq!(rejected.body.code, "RUNTIME_POLICY_DRIFT");
    assert!(rejected.body.message.contains("admin_usernames"));
    assert!(!rejected.body.message.contains("restore-drift@example.test"));
    assert!(!target.exists());

    let result = restore_instance_with_runtime_policy_drift(
        drifted_config,
        &archive,
        &key_path,
        &target,
        true,
    )
    .await
    .unwrap();
    let generation = result.generation;
    assert_eq!(
        result.accepted_runtime_policy_drift_fields,
        vec!["admin_usernames".to_owned()]
    );
    assert_ne!(generation, old_generation);
    let source_generation: String =
        sqlx::query_scalar("SELECT generation FROM instance_meta WHERE id=1")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(source_generation, old_generation);
    let source_object: (Vec<u8>, i64) =
        sqlx::query_as("SELECT bytes,size FROM blob_objects WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(source_object, (vec![1, 2, 3, 4], 4));
    assert!(!target.join("database.sqlite").exists());
    assert_eq!(
        fs::metadata(&target).unwrap().permissions().mode() & 0o777,
        0o700
    );
    assert_eq!(
        secure_file::read_private_key(&target.join("instance-ed25519.key"))
            .unwrap()
            .len(),
        32
    );
    assert_eq!(
        secure_file::read_private_key(&target.join("auth-rate-limit.key")).unwrap(),
        *original_rate_key
    );

    let restored = state_at(&target).await;
    assert_eq!(restored.instance.generation, generation);
    let stored_generation: String =
        sqlx::query_scalar("SELECT generation FROM instance_meta WHERE id=1")
            .fetch_one(&restored.db)
            .await
            .unwrap();
    assert_eq!(stored_generation, generation);
    let object: (Vec<u8>, i64) =
        sqlx::query_as("SELECT bytes,size FROM blob_objects WHERE vault_id=?")
            .bind(vault)
            .fetch_one(&restored.db)
            .await
            .unwrap();
    assert_eq!(object, (vec![1, 2, 3, 4], 4));
    let revoked: Option<String> =
        sqlx::query_scalar("SELECT revoked_at FROM sessions WHERE user_id=?")
            .bind(&user)
            .fetch_one(&restored.db)
            .await
            .unwrap();
    assert!(revoked.is_some());
    let (
        restored_seed,
        enabled_at,
        last_totp_step,
        pending_seed,
        pending_expiry,
        pending_version,
    ): (
        String,
        Option<i64>,
        i64,
        Option<String>,
        Option<i64>,
        Option<i64>,
    ) = sqlx::query_as(
        "SELECT totp_seed_envelope,enabled_at,last_totp_step,pending_seed_envelope, \
             pending_expires_at,pending_credential_version FROM auth_mfa WHERE user_id=?",
    )
    .bind(&user)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(
        restored_seed, encrypted_seed,
        "keep the enrolled factor enabled"
    );
    assert!(enabled_at.is_some());
    assert!(last_totp_step > old_totp_step);
    assert!(
        last_totp_step >= chrono::Utc::now().timestamp().div_euclid(30) - 1,
        "restore advances the step marker to the current TOTP window"
    );
    assert_eq!(
        (pending_seed, pending_expiry, pending_version),
        (None, None, None)
    );
    let unused_codes: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM auth_mfa_recovery_codes WHERE user_id=? AND consumed_at IS NULL",
    )
    .bind(&user)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(
        unused_codes, 0,
        "saved recovery codes cannot be reactivated by rollback"
    );
    let remaining_challenges: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM auth_mfa_login_challenges WHERE user_id=?")
            .bind(&user)
            .fetch_one(&restored.db)
            .await
            .unwrap();
    assert_eq!(remaining_challenges, 0);
    let pending_rows: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM auth_mfa WHERE user_id=?")
        .bind(&pending_user)
        .fetch_one(&restored.db)
        .await
        .unwrap();
    assert_eq!(
        pending_rows, 0,
        "discard pending enrollment from the snapshot"
    );
    let reset_audits: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE action='auth.mfa_state_reset_by_restore'",
    )
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(reset_audits, 1);
    assert!(
        sqlx::query("PRAGMA foreign_key_check")
            .fetch_all(&restored.db)
            .await
            .unwrap()
            .is_empty()
    );
    restored.db.close().await;
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn s3_object_backup_hydrates_self_contained_archive_and_fails_closed_on_damage() {
    let root = temp_root();
    let source = root.join("s3-active");
    let target = root.join("s3-restored");
    let archive = root.join("s3-instance.atb");
    let broken_archive = root.join("s3-broken.atb");
    let key_path = root.join("s3-backup.key");
    write_backup_key(&key_path);
    let state = state_at(&source).await;
    let (_, _, vault) = seed_instance(&state).await;
    sqlx::query("INSERT INTO vault_counters(vault_id,last_committed_seq) VALUES(?,0)")
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();
    let auto_purge_record = Uuid::new_v4().to_string();
    let auto_purge_revision = Uuid::new_v4().to_string();
    let auto_purge_seq: i64 =
        sqlx::query_scalar("SELECT last_committed_seq+1 FROM vault_counters WHERE vault_id=?")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let auto_purge_created_at = chrono::Utc::now();
    let auto_purge_restore_until =
        (auto_purge_created_at + chrono::Duration::days(30)).to_rfc3339();
    let auto_purge_envelope = json!({"ciphertext":"archive-auto-purge-test"}).to_string();
    sqlx::query("UPDATE vault_counters SET last_committed_seq=? WHERE vault_id=?")
        .bind(auto_purge_seq)
        .bind(&vault)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO record_versions( \
             vault_id,record_id,revision_id,base_revision_id,envelope,digest,commit_seq, \
             device_id,operation,created_at,restore_until \
         ) VALUES(?,?,?,NULL,?,'archive-auto-purge',?,'archive-device','delete',?,?)",
    )
    .bind(&vault)
    .bind(&auto_purge_record)
    .bind(&auto_purge_revision)
    .bind(&auto_purge_envelope)
    .bind(auto_purge_seq)
    .bind(auto_purge_created_at.to_rfc3339())
    .bind(&auto_purge_restore_until)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO record_heads(vault_id,record_id,revision_id,deleted,commit_seq) \
         VALUES(?,?,?,1,?)",
    )
    .bind(&vault)
    .bind(&auto_purge_record)
    .bind(&auto_purge_revision)
    .bind(auto_purge_seq)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO record_graveyard( \
             vault_id,record_id,deleted_revision,deleted_seq,auto_purge_enabled,auto_purge_revision \
         ) VALUES(?,?,?, ?,1,7)",
    )
    .bind(&vault)
    .bind(&auto_purge_record)
    .bind(&auto_purge_revision)
    .bind(auto_purge_seq)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "UPDATE record_auto_purge_scan_control SET \
         after_vault_id=?,server_generation=9,cursor_revision=41, \
         lease_token='archived-stale-lease',lease_expires_at='2099-01-01T00:00:00Z', \
         last_scan_status='failed',last_scan_started_at='2025-01-01T00:00:00Z', \
         last_scan_finished_at='2025-01-01T00:01:00Z',last_scan_candidates=7, \
         last_scan_purged=3,last_scan_not_due=2,last_scan_capability_blocked=1, \
         last_scan_conflict_blocked=1,last_scan_reference_blocked=1, \
         last_scan_stale_or_withdrawn=1 WHERE singleton=1",
    )
    .bind(&vault)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO record_auto_purge_vault_cursors( \
             vault_id,after_record_id,high_water_record_id,pending_record_id, \
             pending_deleted_revision_id,pending_deleted_seq,server_generation,updated_at \
         ) VALUES(?,NULL,?,?,?,?,9,'2025-01-01T00:00:00Z')",
    )
    .bind(&vault)
    .bind(&auto_purge_record)
    .bind(&auto_purge_record)
    .bind(&auto_purge_revision)
    .bind(auto_purge_seq)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO change_events(vault_id,commit_seq,event_type,record_id,revision_id,envelope,created_at) \
         VALUES(?,?,'delete',?,?,?,?)",
    )
    .bind(&vault)
    .bind(auto_purge_seq)
    .bind(&auto_purge_record)
    .bind(&auto_purge_revision)
    .bind(&auto_purge_envelope)
    .bind(auto_purge_created_at.to_rfc3339())
    .execute(&state.db)
    .await
    .unwrap();
    let object_id: String =
        sqlx::query_scalar("SELECT object_id FROM blob_objects WHERE vault_id=? LIMIT 1")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let upload_id = Uuid::new_v4().to_string();
    let fixture = crate::object_store::test_support::S3Fixture::start().await;
    let store = fixture.store();
    let object_bytes = b"opaque encrypted user object";
    let digest = crate::sha256_hex(object_bytes);
    let (storage_key, store_id) = store
        .object_key(&state.instance.instance_id, &vault, &object_id, &upload_id)
        .unwrap();
    store
        .put_immutable(
            &storage_key,
            object_bytes,
            object_bytes.len() as i64,
            &digest,
        )
        .await
        .unwrap();
    sqlx::query(
        "UPDATE blob_objects SET bytes=X'',size=?,sha256=?,storage_backend='s3',storage_key=?,storage_store_id=? WHERE vault_id=? AND object_id=?",
    )
    .bind(object_bytes.len() as i64)
    .bind(&digest)
    .bind(&storage_key)
    .bind(&store_id)
    .bind(&vault)
    .bind(&object_id)
    .execute(&state.db)
    .await
    .unwrap();

    fixture
        .overwrite(&storage_key, b"tampered encrypted object".to_vec(), &digest)
        .await;
    let damaged = backup_instance_from_pool_with_object_store(
        &state.db,
        &state.config,
        &broken_archive,
        &key_path,
        &store,
    )
    .await
    .unwrap_err();
    assert_eq!(damaged.body.code, "OBJECT_INTEGRITY_MISMATCH");
    assert!(!broken_archive.exists());
    let live: (Vec<u8>, String) = sqlx::query_as(
        "SELECT bytes,storage_backend FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(live, (Vec::new(), "s3".to_owned()));

    fixture
        .overwrite(&storage_key, object_bytes.to_vec(), &digest)
        .await;
    backup_instance_from_pool_with_object_store(
        &state.db,
        &state.config,
        &archive,
        &key_path,
        &store,
    )
    .await
    .unwrap();
    restore_instance_to_new_directory(test_config(source.clone()), &archive, &key_path, &target)
        .await
        .unwrap();
    let restored = state_at(&target).await;
    let restored_object: (Vec<u8>, String, Option<String>) = sqlx::query_as(
        "SELECT bytes,storage_backend,storage_key FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object_id)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(
        restored_object,
        (object_bytes.to_vec(), "sqlite".to_owned(), None)
    );
    let restored_auto_purge_policy: (i64, i64) = sqlx::query_as(
        "SELECT auto_purge_enabled,auto_purge_revision FROM record_graveyard \
         WHERE vault_id=? AND record_id=?",
    )
    .bind(&vault)
    .bind(&auto_purge_record)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(restored_auto_purge_policy, (0, 8));
    let restored_scan_control_reset: bool = sqlx::query_scalar(
        "SELECT after_vault_id IS NULL AND server_generation=1 AND cursor_revision=42 \
           AND lease_token IS NULL AND lease_expires_at IS NULL \
           AND last_scan_status='never' AND last_scan_started_at IS NULL \
           AND last_scan_finished_at IS NULL AND last_scan_candidates=0 \
           AND last_scan_purged=0 AND last_scan_not_due=0 \
           AND last_scan_capability_blocked=0 AND last_scan_conflict_blocked=0 \
           AND last_scan_reference_blocked=0 AND last_scan_stale_or_withdrawn=0 \
         FROM record_auto_purge_scan_control WHERE singleton=1",
    )
    .fetch_one(&restored.db)
    .await
    .unwrap();
    let restored_cursor_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM record_auto_purge_vault_cursors")
            .fetch_one(&restored.db)
            .await
            .unwrap();
    assert!(restored_scan_control_reset);
    assert_eq!(restored_cursor_count, 0);

    sqlx::query(
        "UPDATE blob_objects SET storage_state='deleting' WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object_id)
    .execute(&state.db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES(?,?,?)")
        .bind(&vault)
        .bind("invalid-delete-state-revision")
        .bind(&object_id)
        .execute(&state.db)
        .await
        .unwrap();
    let invalid_delete_archive = root.join("s3-invalid-delete-state.atb");
    let invalid_delete = backup_instance_from_pool_with_object_store(
        &state.db,
        &state.config,
        &invalid_delete_archive,
        &key_path,
        &store,
    )
    .await
    .unwrap_err();
    assert_eq!(invalid_delete.body.code, "OBJECT_INTEGRITY_MISMATCH");
    assert!(!invalid_delete_archive.exists());
}

#[cfg(unix)]
#[tokio::test]
async fn filesystem_object_backup_hydrates_self_contained_archive_and_restores_offline() {
    use std::os::unix::fs::PermissionsExt;

    let root = temp_root();
    let source = root.join("filesystem-active");
    let target = root.join("filesystem-restored");
    let archive = root.join("filesystem-instance.atb");
    let damaged_archive = root.join("filesystem-damaged.atb");
    let key_path = root.join("filesystem-backup.key");
    let object_root = root.join("filesystem-objects");
    fs::create_dir(&object_root).unwrap();
    fs::set_permissions(&object_root, fs::Permissions::from_mode(0o700)).unwrap();
    write_backup_key(&key_path);
    let state = state_at(&source).await;
    let (_, _, vault) = seed_instance(&state).await;
    let object_id: String =
        sqlx::query_scalar("SELECT object_id FROM blob_objects WHERE vault_id=? LIMIT 1")
            .bind(&vault)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let upload_id = Uuid::new_v4().to_string();
    let store = crate::object_store::ObjectStore::filesystem_for_test(&object_root);
    let object_bytes = b"opaque encrypted filesystem object";
    let digest = crate::sha256_hex(object_bytes);
    let (storage_key, store_id) = store
        .object_key(&state.instance.instance_id, &vault, &object_id, &upload_id)
        .unwrap();
    store
        .put_immutable(
            &storage_key,
            object_bytes,
            object_bytes.len() as i64,
            &digest,
        )
        .await
        .unwrap();
    sqlx::query(
        "UPDATE blob_objects SET bytes=X'',size=?,sha256=?,storage_backend='filesystem',storage_key=?,storage_store_id=? WHERE vault_id=? AND object_id=?",
    )
    .bind(object_bytes.len() as i64)
    .bind(&digest)
    .bind(&storage_key)
    .bind(&store_id)
    .bind(&vault)
    .bind(&object_id)
    .execute(&state.db)
    .await
    .unwrap();

    fs::write(object_root.join(&storage_key), b"tampered object bytes").unwrap();
    let damaged = backup_instance_from_pool_with_object_store(
        &state.db,
        &state.config,
        &damaged_archive,
        &key_path,
        &store,
    )
    .await
    .unwrap_err();
    assert_eq!(damaged.body.code, "OBJECT_INTEGRITY_MISMATCH");
    assert!(!damaged_archive.exists());
    let live: (Vec<u8>, String) = sqlx::query_as(
        "SELECT bytes,storage_backend FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(live, (Vec::new(), "filesystem".to_owned()));

    fs::write(object_root.join(&storage_key), object_bytes).unwrap();
    backup_instance_from_pool_with_object_store(
        &state.db,
        &state.config,
        &archive,
        &key_path,
        &store,
    )
    .await
    .unwrap();
    restore_instance_to_new_directory(test_config(source.clone()), &archive, &key_path, &target)
        .await
        .unwrap();
    let restored = state_at(&target).await;
    let restored_object: (Vec<u8>, String, Option<String>) = sqlx::query_as(
        "SELECT bytes,storage_backend,storage_key FROM blob_objects WHERE vault_id=? AND object_id=?",
    )
    .bind(&vault)
    .bind(&object_id)
    .fetch_one(&restored.db)
    .await
    .unwrap();
    assert_eq!(
        restored_object,
        (object_bytes.to_vec(), "sqlite".to_owned(), None)
    );
    restored.db.close().await;
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

fn custom_archive(
    archive: &Path,
    key: &[u8; 32],
    files: Vec<(String, Vec<u8>)>,
    corrupt_first_digest: bool,
) {
    custom_archive_with_runtime_policy(
        archive,
        key,
        files,
        corrupt_first_digest,
        9,
        runtime_policy_summary(&test_config(PathBuf::new())),
    );
}

fn custom_archive_with_runtime_policy(
    archive: &Path,
    key: &[u8; 32],
    files: Vec<(String, Vec<u8>)>,
    corrupt_first_digest: bool,
    migration_version: i64,
    runtime_policy: RuntimePolicySummary,
) {
    let mut manifest_files = Vec::new();
    for (index, (name, bytes)) in files.iter().enumerate() {
        let digest = if corrupt_first_digest && index == 0 {
            "00".repeat(32)
        } else {
            hex::encode(Sha256::digest(bytes))
        };
        manifest_files.push(BackupFile {
            name: name.clone(),
            size: bytes.len() as u64,
            sha256: digest,
        });
    }
    let manifest = BackupManifest {
        format_version: FORMAT_VERSION,
        app_version: atermius_workspace_admin::APP_VERSION.to_owned(),
        created_at: "2026-01-01T00:00:00Z".to_owned(),
        database_engine: "sqlite".to_owned(),
        journal_mode: "wal".to_owned(),
        migration_version,
        runtime_policy,
        files: manifest_files,
        database_encryption: None,
    };
    let manifest_bytes = serde_jcs::to_vec(&manifest).unwrap();
    let manifest_hash: [u8; 32] = Sha256::digest(&manifest_bytes).into();
    let mut prefix = [0; 16];
    rand::thread_rng().fill_bytes(&mut prefix);
    let cipher = XChaCha20Poly1305::new_from_slice(key).unwrap();
    let mut encrypted_manifest = manifest_bytes;
    cipher
        .encrypt_in_place(
            XNonce::from_slice(&nonce(&prefix, 0)),
            MANIFEST_AAD,
            &mut encrypted_manifest,
        )
        .unwrap();
    let mut file = create_private_file(archive).unwrap();
    file.write_all(MAGIC).unwrap();
    file.write_all(&FORMAT_VERSION.to_be_bytes()).unwrap();
    file.write_all(&prefix).unwrap();
    file.write_all(&(encrypted_manifest.len() as u32).to_be_bytes())
        .unwrap();
    file.write_all(&encrypted_manifest).unwrap();
    let mut sequence = 1_u64;
    for (file_index, (_, file_bytes)) in files.iter().enumerate() {
        for (chunk_index, chunk) in file_bytes.chunks(CHUNK_BYTES).enumerate() {
            let mut ciphertext = chunk.to_vec();
            let aad = file_aad(
                &manifest_hash,
                file_index as u32,
                chunk_index as u64,
                chunk.len() as u32,
            );
            cipher
                .encrypt_in_place(
                    XNonce::from_slice(&nonce(&prefix, sequence)),
                    &aad,
                    &mut ciphertext,
                )
                .unwrap();
            file.write_all(&ciphertext).unwrap();
            sequence += 1;
        }
    }
    file.sync_all().unwrap();
}

#[tokio::test]
async fn invalid_archives_never_create_or_mutate_restore_target() {
    let root = temp_root();
    let source = root.join("active");
    let state = state_at(&source).await;
    seed_instance(&state).await;
    checkpoint_and_close(&state).await;
    drop(state);
    let source_db_hash = hash_file(&source.join("atermius.db")).unwrap().1;
    let key_path = root.join("backup.key");
    let key = write_backup_key(&key_path);

    for case in ["checksum", "truncated", "unknown-file"] {
        let archive = root.join(format!("{case}.atb"));
        let valid_files = vec![
            ("auth-rate-limit.key".to_owned(), vec![0x51; 32]),
            (
                "database.sqlite".to_owned(),
                fs::read(source.join("atermius.db")).unwrap(),
            ),
            (
                "instance-ed25519.key".to_owned(),
                fs::read(source.join("instance-ed25519.key")).unwrap(),
            ),
        ];
        match case {
            "unknown-file" => custom_archive(
                &archive,
                &key,
                vec![("unexpected.txt".to_owned(), b"no".to_vec())],
                false,
            ),
            "checksum" => custom_archive(&archive, &key, valid_files, true),
            _ => custom_archive(&archive, &key, valid_files, false),
        }
        if case == "truncated" {
            let mut bytes = fs::read(&archive).unwrap();
            bytes.pop();
            fs::write(&archive, bytes).unwrap();
            set_private_file_mode(&archive).unwrap();
        }
        let target = root.join(format!("restore-{case}"));
        assert!(
            restore_instance_to_new_directory(
                test_config(source.clone()),
                &archive,
                &key_path,
                &target,
            )
            .await
            .is_err(),
            "{case} archive unexpectedly restored"
        );
        assert!(!target.exists(), "{case} archive published a target");
        assert_eq!(
            hash_file(&source.join("atermius.db")).unwrap().1,
            source_db_hash
        );
    }

    let valid_archive = root.join("valid-for-boundary-checks.atb");
    custom_archive(
        &valid_archive,
        &key,
        vec![
            (
                "auth-rate-limit.key".to_owned(),
                fs::read(source.join("auth-rate-limit.key")).unwrap(),
            ),
            (
                "database.sqlite".to_owned(),
                fs::read(source.join("atermius.db")).unwrap(),
            ),
            (
                "instance-ed25519.key".to_owned(),
                fs::read(source.join("instance-ed25519.key")).unwrap(),
            ),
        ],
        false,
    );

    let archive_inside_source = source.join("archive-inside-active-data.atb");
    fs::copy(&valid_archive, &archive_inside_source).unwrap();
    let contained_archive_target = root.join("restore-from-contained-archive");
    assert!(
        restore_instance_to_new_directory(
            test_config(source.clone()),
            &archive_inside_source,
            &key_path,
            &contained_archive_target,
        )
        .await
        .is_err(),
        "restore must reject archives inside the active data directory"
    );
    assert!(!contained_archive_target.exists());
    fs::remove_file(&archive_inside_source).unwrap();

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;

        let unsafe_parent = root.join("unsafe-restore-parent");
        fs::create_dir(&unsafe_parent).unwrap();
        fs::set_permissions(&unsafe_parent, fs::Permissions::from_mode(0o777)).unwrap();
        let unsafe_target = unsafe_parent.join("restore-target");
        assert!(
            restore_instance_to_new_directory(
                test_config(source.clone()),
                &valid_archive,
                &key_path,
                &unsafe_target,
            )
            .await
            .is_err(),
            "restore must reject a group/world-writable non-sticky target parent"
        );
        assert!(!unsafe_target.exists());
        assert_eq!(fs::read_dir(&unsafe_parent).unwrap().count(), 0);
    }

    let running_lock = acquire_runtime_lock(&source).unwrap();
    let running_target = root.join("restore-while-running");
    assert!(
        restore_instance_to_new_directory(
            test_config(source.clone()),
            &valid_archive,
            &key_path,
            &running_target,
        )
        .await
        .is_err(),
        "restore must fail while the current instance lock is held"
    );
    assert!(!running_target.exists());
    drop(running_lock);

    let wrong_key_path = root.join("wrong.key");
    write_private_file(&wrong_key_path, &[0x52; 32]).unwrap();
    let wrong_key_target = root.join("restore-wrong-key");
    assert!(
        restore_instance_to_new_directory(
            test_config(source.clone()),
            &valid_archive,
            &wrong_key_path,
            &wrong_key_target,
        )
        .await
        .is_err()
    );
    assert!(!wrong_key_target.exists());

    let existing_target = root.join("already-present");
    fs::create_dir(&existing_target).unwrap();
    let marker = existing_target.join("operator-data.txt");
    fs::write(&marker, b"keep existing target unchanged").unwrap();
    assert!(
        restore_instance_to_new_directory(
            test_config(source.clone()),
            &valid_archive,
            &key_path,
            &existing_target,
        )
        .await
        .is_err()
    );
    assert_eq!(fs::read(marker).unwrap(), b"keep existing target unchanged");
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn legacy_runtime_policy_archive_requires_explicit_override() {
    let root = temp_root();
    let source = root.join("active");
    let target = root.join("restored-legacy");
    let archive = root.join("legacy-policy.atb");
    let key_path = root.join("backup.key");
    let key = write_backup_key(&key_path);
    let state = state_at(&source).await;
    seed_instance(&state).await;
    let migration_version: i64 =
        sqlx::query_scalar("SELECT MAX(version) FROM _sqlx_migrations WHERE success=1")
            .fetch_one(&state.db)
            .await
            .unwrap();
    let mut legacy_policy = runtime_policy_summary(&state.config);
    legacy_policy.policy_version = 0;
    legacy_policy.admin_usernames.clear();
    legacy_policy.public_origin = None;
    legacy_policy.web_dir = None;
    checkpoint_and_close(&state).await;

    custom_archive_with_runtime_policy(
        &archive,
        &key,
        vec![
            (
                "auth-rate-limit.key".to_owned(),
                fs::read(source.join("auth-rate-limit.key")).unwrap(),
            ),
            (
                "database.sqlite".to_owned(),
                fs::read(source.join("atermius.db")).unwrap(),
            ),
            (
                "instance-ed25519.key".to_owned(),
                fs::read(source.join("instance-ed25519.key")).unwrap(),
            ),
        ],
        false,
        migration_version,
        legacy_policy,
    );

    let mut target_config = test_config(source.clone());
    target_config.admin_usernames = vec!["legacy-policy-review@example.test".to_owned()];
    let rejected = restore_instance_with_runtime_policy_drift(
        target_config.clone(),
        &archive,
        &key_path,
        &target,
        false,
    )
    .await
    .unwrap_err();
    assert_eq!(rejected.body.code, "RUNTIME_POLICY_DRIFT");
    assert!(rejected.body.message.contains("runtime_policy_version"));
    assert!(rejected.body.message.contains("admin_usernames"));
    assert!(
        !rejected
            .body
            .message
            .contains("legacy-policy-review@example.test")
    );
    assert!(!target.exists());

    let accepted = restore_instance_with_runtime_policy_drift(
        target_config,
        &archive,
        &key_path,
        &target,
        true,
    )
    .await
    .unwrap();
    assert_eq!(accepted.generation.len(), 36);
    assert_eq!(
        accepted.accepted_runtime_policy_drift_fields,
        vec![
            "runtime_policy_version".to_owned(),
            "admin_usernames".to_owned()
        ]
    );
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn backup_key_and_archive_paths_cannot_escape_into_data_dir_aliases() {
    use std::os::unix::fs::symlink;

    let root = temp_root();
    let data_dir = root.join("instance");
    secure_file::create_private_data_dir(&data_dir).unwrap();
    assert!(ensure_path_outside_data_dir(&data_dir, &data_dir.join("backup.key")).is_err());
    assert!(ensure_path_outside_data_dir(&data_dir, &data_dir.join("backup.atb")).is_err());

    let alias = root.join("instance-alias");
    symlink(&data_dir, &alias).unwrap();
    assert!(ensure_path_outside_data_dir(&data_dir, &alias.join("backup.key")).is_err());
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn configured_admin_backup_requires_private_external_settings() {
    let root = temp_root();
    let data_dir = root.join("instance");
    let archive_dir = root.join("archives");
    secure_file::create_private_data_dir(&data_dir).unwrap();
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    write_backup_key(&key_file);
    let mut config = test_config(data_dir.clone());

    assert!(configured_backup_paths(&config).is_err());
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file.clone());
    let settings = configured_backup_paths(&config).unwrap();
    assert_eq!(settings.archive_dir, archive_dir.canonicalize().unwrap());
    assert_eq!(settings.key_file, key_file);

    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o755)).unwrap();
    assert!(configured_backup_paths(&config).is_err());
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();

    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(configured_backup_paths(&config).is_err());
    fs::set_permissions(&key_file, fs::Permissions::from_mode(0o600)).unwrap();

    let inside_dir = data_dir.join("inside");
    fs::create_dir(&inside_dir).unwrap();
    fs::set_permissions(&inside_dir, fs::Permissions::from_mode(0o700)).unwrap();
    config.backup_archive_dir = Some(inside_dir);
    assert!(configured_backup_paths(&config).is_err());
    config.backup_archive_dir = Some(archive_dir);

    let inside_key = data_dir.join("inside.key");
    write_backup_key(&inside_key);
    config.backup_key_file = Some(inside_key);
    assert!(configured_backup_paths(&config).is_err());
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn pg_backup_status_size_accepts_only_exact_private_regular_archive() {
    use std::os::unix::fs::symlink;

    let root = temp_root();
    let data_dir = root.join("instance");
    let archive_dir = root.join("archives");
    secure_file::create_private_data_dir(&data_dir).unwrap();
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    write_backup_key(&key_file);
    let mut config = test_config(data_dir);
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file);

    let timestamp = "20261010T050000.000Z";
    let job_id = Uuid::new_v4().to_string();
    let archive = archive_dir.join(format!("atermius-backup-{timestamp}-{job_id}.atb"));
    fs::write(&archive, b"safe archive bytes").unwrap();
    fs::set_permissions(&archive, fs::Permissions::from_mode(0o600)).unwrap();
    assert_eq!(
        pg_backup_archive_bytes_for_status(&config, timestamp, &job_id),
        Some(18)
    );
    assert_eq!(
        pg_backup_archive_bytes_for_status(&config, "../atermius.db", &job_id),
        None
    );
    assert_eq!(
        pg_backup_archive_bytes_for_status(&config, timestamp, &Uuid::new_v4().to_string()),
        None
    );

    let symlink_job_id = Uuid::new_v4().to_string();
    let symlink_path =
        archive_dir.join(format!("atermius-backup-{timestamp}-{symlink_job_id}.atb"));
    symlink(&archive, &symlink_path).unwrap();
    assert_eq!(
        pg_backup_archive_bytes_for_status(&config, timestamp, &symlink_job_id),
        None
    );
    fs::remove_file(archive).unwrap();
    fs::remove_file(symlink_path).unwrap();
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn configured_admin_backup_shares_maintenance_lock_and_records_failure() {
    let root = temp_root();
    let source = root.join("active");
    let archive_dir = root.join("archives");
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    write_backup_key(&key_file);
    secure_file::create_private_data_dir(&source).unwrap();
    let mut config = test_config(source.clone());
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file);
    let state = open_state(&sqlite_url(&source.join("atermius.db")), config)
        .await
        .unwrap();

    let _maintenance_lock = crate::acquire_maintenance_run_lock(&source).unwrap();
    let error = run_configured_admin_backup(&state, &Uuid::new_v4().to_string())
        .await
        .unwrap_err();
    assert_eq!(error.body.code, "MAINTENANCE_ALREADY_RUNNING");
    assert_eq!(fs::read_dir(&archive_dir).unwrap().count(), 0);
    let status: serde_json::Value =
        serde_json::from_slice(&fs::read(source.join("backup-status.json")).unwrap()).unwrap();
    assert_eq!(status["result"], "failed");
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn configured_admin_backup_success_is_archive_success_even_if_sidecar_write_fails() {
    let root = temp_root();
    let source = root.join("active");
    let archive_dir = root.join("archives");
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    write_backup_key(&key_file);
    secure_file::create_private_data_dir(&source).unwrap();
    let mut config = test_config(source.clone());
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file.clone());
    let state = open_state(&sqlite_url(&source.join("atermius.db")), config)
        .await
        .unwrap();
    // Make only the status-sidecar target unwritable as a file. The archive
    // is the durable backup result and must not be retried or reported as
    // failed just because this secondary metadata update was unavailable.
    fs::create_dir(source.join("backup-status.json")).unwrap();

    let job_id = Uuid::new_v4().to_string();
    let requested_at = crate::now_rfc3339();
    sqlx::query(
        "INSERT INTO instance_admin_jobs(
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,status,
            requested_at,started_at
         ) VALUES(?,?,?,?, 'backup','running',?,?)",
    )
    .bind(&job_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(&requested_at)
    .bind(&requested_at)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(run_configured_admin_backup(&state, &job_id).await.is_ok());
    let archives: Vec<PathBuf> = fs::read_dir(&archive_dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .collect();
    assert_eq!(archives.len(), 1);
    assert!(
        archives[0]
            .file_name()
            .unwrap()
            .to_string_lossy()
            .contains(&job_id)
    );
    assert!(
        verify_instance_backup(&source, &archives[0], &key_file)
            .await
            .is_ok()
    );
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn manual_backup_holds_replication_claim_until_archive_metadata_is_persisted() {
    let root = temp_root();
    let source = root.join("active");
    let archive_dir = root.join("archives");
    fs::create_dir(&archive_dir).unwrap();
    fs::set_permissions(&archive_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let key_file = root.join("operator.key");
    write_backup_key(&key_file);
    let credentials_file = root.join("replica-credentials.json");
    fs::write(
        &credentials_file,
        br#"{"access_key_id":"fixture-access","secret_access_key":"fixture-secret"}"#,
    )
    .unwrap();
    fs::set_permissions(&credentials_file, fs::Permissions::from_mode(0o600)).unwrap();

    secure_file::create_private_data_dir(&source).unwrap();
    let mut config = test_config(source.clone());
    config.backup_archive_dir = Some(archive_dir.clone());
    config.backup_key_file = Some(key_file.clone());
    config.backup_replication_env = crate::BackupReplicationEnv {
        bucket: Some("fixture-bucket".into()),
        region: Some("us-east-1".into()),
        credentials_file: Some(credentials_file.clone().into_os_string()),
        endpoint_url: Some("http://127.0.0.1:9".into()),
        prefix: Some("fixture".into()),
    };
    let state = open_state(&sqlite_url(&source.join("atermius.db")), config)
        .await
        .unwrap();
    let job_id = Uuid::new_v4().to_string();
    let now = crate::now_rfc3339();
    sqlx::query(
        "INSERT INTO instance_admin_jobs(
            job_id,request_id,requested_by_user_id,requested_by_device_id,action,status,
            requested_at,started_at
         ) VALUES(?,?,?,?, 'backup','running',?,?)",
    )
    .bind(&job_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(&now)
    .bind(&now)
    .execute(&state.db)
    .await
    .unwrap();

    let gate = std::sync::Arc::new(crate::recovery::TestPause::new());
    let _release_gate = crate::recovery::ReleasePauseOnDrop::new(gate.clone());
    let backup_state = state.clone();
    let backup_gate = gate.clone();
    let backup_job_id = job_id.clone();
    let backup_job = tokio::spawn(async move {
        run_configured_admin_backup_locked(&backup_state, &backup_job_id, Some(backup_gate)).await
    });
    gate.wait_until_reached().await;

    let registered_state: String =
        sqlx::query_scalar("SELECT status FROM instance_backup_replications WHERE archive_id=?")
            .bind(&job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(registered_state, "pending_archive");

    // A worker iteration started while the backup is deliberately paused
    // after registration must block on the same shared maintenance lock.
    // Remove the credentials before releasing it so its post-backup claim
    // fails safely without contacting any network endpoint.
    fs::remove_file(&credentials_file).unwrap();
    let worker_state = state.clone();
    let mut worker =
        tokio::spawn(async move { crate::backup_replication::run_one_due(&worker_state).await });
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(50), &mut worker)
            .await
            .is_err()
    );
    let attempts_while_paused: i64 = sqlx::query_scalar(
        "SELECT attempt_count FROM instance_backup_replications WHERE archive_id=?",
    )
    .bind(&job_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(attempts_while_paused, 0);

    gate.release();
    backup_job.await.unwrap().unwrap();
    assert!(
        tokio::time::timeout(std::time::Duration::from_secs(3), &mut worker)
            .await
            .expect("replication worker remained blocked after backup completion")
            .unwrap()
            .unwrap()
    );

    let (timestamp, status, attempts, recorded_bytes, recorded_sha256): (
        String,
        String,
        i64,
        i64,
        String,
    ) = sqlx::query_as(
        "SELECT j.archive_timestamp,r.status,r.attempt_count,r.archive_bytes,r.archive_sha256 \
         FROM instance_admin_jobs j JOIN instance_backup_replications r ON r.archive_id=j.job_id \
         WHERE j.job_id=?",
    )
    .bind(&job_id)
    .fetch_one(&state.db)
    .await
    .unwrap();
    let archive_path = archive_dir.join(format!("atermius-backup-{timestamp}-{job_id}.atb"));
    let (archive_file, actual_sha256) = open_and_hash_generated_archive(&archive_path).unwrap();
    assert_eq!(status, "retry_wait");
    assert_eq!(attempts, 1);
    assert_eq!(
        recorded_bytes as u64,
        archive_file.metadata().unwrap().len()
    );
    assert_eq!(recorded_sha256, actual_sha256);

    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn failed_backup_does_not_leave_archive_temporary_files() {
    let root = temp_root();
    let source = root.join("active");
    let state = state_at(&source).await;
    seed_instance(&state).await;
    let key_path = root.join("backup.key");
    write_backup_key(&key_path);
    let archive = root.join("already-exists.atb");
    fs::write(&archive, b"existing archive must not be overwritten").unwrap();

    assert!(
        backup_instance_from_pool(&state.db, &state.config, &archive, &key_path)
            .await
            .is_err()
    );
    let temporary_files = fs::read_dir(&root)
        .unwrap()
        .filter_map(Result::ok)
        .filter(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .starts_with(".already-exists.atb.")
        })
        .count();
    assert_eq!(temporary_files, 0);
    assert_eq!(
        fs::read(&archive).unwrap(),
        b"existing archive must not be overwritten"
    );
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn online_snapshot_does_not_copy_uncommitted_wal_transaction() {
    let root = temp_root();
    let source = root.join("active");
    let state = state_at(&source).await;
    let key_path = root.join("backup.key");
    write_backup_key(&key_path);
    sqlx::query("CREATE TABLE backup_atomicity_probe(a INTEGER PRIMARY KEY,b INTEGER)")
        .execute(&state.db)
        .await
        .unwrap();
    let mut tx = state.db.begin().await.unwrap();
    sqlx::query("INSERT INTO backup_atomicity_probe(a,b) VALUES(1,2)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let archive = root.join("during-wal-write.atb");
    backup_instance_from_pool(&state.db, &state.config, &archive, &key_path)
        .await
        .unwrap();
    tx.rollback().await.unwrap();

    let snapshot_dir = create_private_temp_dir(&root, "snapshot-test").unwrap();
    let manifest = read_encrypted_archive(
        open_private_archive(&archive).unwrap(),
        &[0x51; 32],
        &snapshot_dir.0,
    )
    .unwrap();
    assert_eq!(manifest.files.len(), ALLOWED_FILES.len());
    let snapshot = snapshot_dir.0.join("atermius.db");
    let options = database::sqlite_file_options(&snapshot, None).read_only(true);
    let pool = SqlitePoolOptions::new()
        .max_connections(1)
        .connect_with(options)
        .await
        .unwrap();
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM backup_atomicity_probe")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(count, 0);
    pool.close().await;
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn scheduled_backup_interval_is_strict_and_missed_slots_coalesce() {
    assert_eq!(backup_interval_seconds(1).unwrap(), 3_600);
    assert_eq!(backup_interval_seconds(720).unwrap(), 2_592_000);
    assert_eq!(
        backup_interval_seconds(0).unwrap_err().body.code,
        "INVALID_BACKUP_INTERVAL"
    );
    assert_eq!(
        backup_interval_seconds(721).unwrap_err().body.code,
        "INVALID_BACKUP_INTERVAL"
    );

    let interval = 3_600;
    let due = 1_000;
    assert_eq!(
        next_scheduled_backup_due(due, interval, due).unwrap(),
        4_600
    );
    // A long outage produces one immediate occurrence and advances to the
    // first future slot rather than replaying every missed period.
    assert_eq!(
        next_scheduled_backup_due(due, interval, 10_000).unwrap(),
        11_800
    );
}

#[tokio::test]
async fn scheduled_backup_migration_enforces_singleton_cadence_and_unique_active_slot() {
    let root = temp_root();
    let data_dir = root.join("active");
    let state = state_at(&data_dir).await;
    let default_schedule =
        sqlx::query("SELECT schedule_id,interval_hours,next_run_at FROM instance_backup_schedule")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(default_schedule.get::<i64, _>("schedule_id"), 1);
    assert_eq!(
        default_schedule.get::<Option<i64>, _>("interval_hours"),
        None
    );
    assert_eq!(default_schedule.get::<Option<i64>, _>("next_run_at"), None);
    assert!(sqlx::query(
        "UPDATE instance_backup_schedule SET interval_hours=0,next_run_at=1 WHERE schedule_id=1",
    )
    .execute(&state.db)
    .await
    .is_err());
    assert!(sqlx::query(
        "INSERT INTO instance_backup_schedule(schedule_id,interval_hours,next_run_at) VALUES(2,1,1)",
    )
    .execute(&state.db)
    .await
    .is_err());

    let first_id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO instance_scheduled_backup_runs(run_id,scheduled_for,started_at,status) \
         VALUES(?,100,100,'running')",
    )
    .bind(&first_id)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(
        sqlx::query(
            "INSERT INTO instance_scheduled_backup_runs(run_id,scheduled_for,started_at,status) \
         VALUES(?,200,200,'running')",
        )
        .bind(Uuid::new_v4().to_string())
        .execute(&state.db)
        .await
        .is_err()
    );
    sqlx::query(
        "UPDATE instance_scheduled_backup_runs SET status='interrupted',finished_at=101,result_code='interrupted' WHERE run_id=?",
    )
    .bind(&first_id)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(
        sqlx::query(
            "INSERT INTO instance_scheduled_backup_runs(run_id,scheduled_for,started_at,status) \
         VALUES(?,100,200,'running')",
        )
        .bind(Uuid::new_v4().to_string())
        .execute(&state.db)
        .await
        .is_err()
    );
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn scheduled_backup_claim_advances_once_and_does_not_consume_slot_while_admin_job_active() {
    let root = temp_root();
    let data_dir = root.join("active");
    let state = state_at(&data_dir).await;
    let now = chrono::Utc::now().timestamp();
    let due = now - 7_200;
    sqlx::query(
        "UPDATE instance_backup_schedule SET interval_hours=1,next_run_at=? WHERE schedule_id=1",
    )
    .bind(due)
    .execute(&state.db)
    .await
    .unwrap();

    let claim = claim_due_scheduled_backup(&state).await.unwrap().unwrap();
    assert_eq!(claim.scheduled_for, due);
    let next_due: i64 =
        sqlx::query_scalar("SELECT next_run_at FROM instance_backup_schedule WHERE schedule_id=1")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert!(next_due > now);
    assert!(claim_due_scheduled_backup(&state).await.unwrap().is_none());
    let run_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM instance_scheduled_backup_runs")
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(run_count, 1);
    sqlx::query(
        "UPDATE instance_scheduled_backup_runs \
         SET status='interrupted',finished_at=?,result_code='interrupted' WHERE run_id=?",
    )
    .bind(now)
    .bind(&claim.run_id)
    .execute(&state.db)
    .await
    .unwrap();

    // Rewind to another due slot and prove a queued manual admin job leaves
    // the schedule untouched until the shared operation slot is available.
    let blocked_due = now - 3_600;
    sqlx::query("UPDATE instance_backup_schedule SET next_run_at=? WHERE schedule_id=1")
        .bind(blocked_due)
        .execute(&state.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO instance_admin_jobs(job_id,request_id,requested_by_user_id,requested_by_device_id,action,status,requested_at) \
         VALUES(?,?,? ,?,'maintenance','queued','2026-01-01T00:00:00.000Z')",
    )
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind("scheduled-backup-test-user")
    .bind("scheduled-backup-test-device")
    .execute(&state.db)
    .await
    .unwrap();
    assert!(claim_due_scheduled_backup(&state).await.unwrap().is_none());
    let unchanged_due: i64 =
        sqlx::query_scalar("SELECT next_run_at FROM instance_backup_schedule WHERE schedule_id=1")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(unchanged_due, blocked_due);
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn scheduled_backup_is_durable_single_shot_visible_and_retention_eligible() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let state = state_with_backup_retention(&data_dir, &archive_dir, &key_path, Some("1")).await;
    seed_instance(&state).await;
    let now = chrono::Utc::now().timestamp();
    let scheduled_for = now - 1;
    sqlx::query(
        "UPDATE instance_backup_schedule SET interval_hours=1,next_run_at=? WHERE schedule_id=1",
    )
    .bind(scheduled_for)
    .execute(&state.db)
    .await
    .unwrap();

    assert!(run_due_scheduled_backup(&state).await.unwrap());
    assert!(!run_due_scheduled_backup(&state).await.unwrap());
    let run = sqlx::query(
        "SELECT run_id,scheduled_for,status,result_code,migration_version,archive_bytes \
         FROM instance_scheduled_backup_runs ORDER BY scheduled_for DESC LIMIT 1",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    let run_id: String = run.get("run_id");
    assert_eq!(run.get::<String, _>("status"), "succeeded");
    assert_eq!(run.get::<String, _>("result_code"), "completed");
    assert!(run.get::<i64, _>("migration_version") >= 0);
    assert!(run.get::<i64, _>("archive_bytes") > 0);
    let timestamp = chrono::DateTime::<chrono::Utc>::from_timestamp(scheduled_for, 0)
        .unwrap()
        .format("%Y%m%dT%H%M%S%.3fZ")
        .to_string();
    let scheduled_archive = archive_dir.join(retention_archive_name(&timestamp, &run_id));
    assert!(scheduled_archive.is_file());
    let verification = verify_instance_backup(&data_dir, &scheduled_archive, &key_path)
        .await
        .unwrap();
    assert!(verification.file_count > 0);
    let status = crate::backup_status::read_status(&data_dir).unwrap();
    assert_eq!(
        serde_json::to_value(status).unwrap()["last_attempt"]["result"],
        "succeeded"
    );

    // A scheduled run ID is an eligible server archive. A later scheduled
    // archive survives while an older manual admin archive is pruned.
    let old_manual_id = Uuid::new_v4().to_string();
    insert_backup_job(&state, &old_manual_id).await;
    let old_manual_archive =
        write_retention_archive(&archive_dir, "20260101T000000.000Z", &old_manual_id);
    crate::run_maintenance(&state).await.unwrap();
    assert!(scheduled_archive.is_file());
    assert!(!old_manual_archive.exists());

    // A running run at restart becomes interrupted and is never replayed.
    let interrupted_id = Uuid::new_v4().to_string();
    let interrupted_due = now - 3_600;
    sqlx::query(
        "INSERT INTO instance_scheduled_backup_runs(run_id,scheduled_for,started_at,status) \
         VALUES(?,?,?,'running')",
    )
    .bind(&interrupted_id)
    .bind(interrupted_due)
    .bind(now - 10)
    .execute(&state.db)
    .await
    .unwrap();
    crate::backup::recover_interrupted_scheduled_backup_runs(&state)
        .await
        .unwrap();
    let interrupted_status: String =
        sqlx::query_scalar("SELECT status FROM instance_scheduled_backup_runs WHERE run_id=?")
            .bind(&interrupted_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(interrupted_status, "interrupted");
    assert!(!run_due_scheduled_backup(&state).await.unwrap());
    let run_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM instance_scheduled_backup_runs")
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(run_count, 2);

    let sidecar = data_dir.join("backup-status.json");
    assert!(sidecar.is_file());
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn enabled_schedule_fails_closed_without_backup_paths_and_busy_lock_keeps_due_slot() {
    let root = temp_root();
    let data_dir = root.join("active");
    let state = state_at(&data_dir).await;
    let due = chrono::Utc::now().timestamp() - 1;
    sqlx::query(
        "UPDATE instance_backup_schedule SET interval_hours=1,next_run_at=? WHERE schedule_id=1",
    )
    .bind(due)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(
        crate::backup::validate_backup_schedule_configuration(&state)
            .await
            .is_err()
    );

    let _external_lock = crate::acquire_maintenance_run_lock(&data_dir).unwrap();
    assert!(!run_due_scheduled_backup(&state).await.unwrap());
    let unchanged_due: i64 =
        sqlx::query_scalar("SELECT next_run_at FROM instance_backup_schedule WHERE schedule_id=1")
            .fetch_one(&state.db)
            .await
            .unwrap();
    assert_eq!(unchanged_due, due);
    let runs: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM instance_scheduled_backup_runs")
        .fetch_one(&state.db)
        .await
        .unwrap();
    assert_eq!(runs, 0);
    drop(_external_lock);
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

// ---- SQLCipher encryption at rest: backup/restore matrix ----

const ENCRYPTION_CANARY: &str = "backup-canary-4b1d7e@example.test";

fn write_database_key(path: &Path, byte: u8) -> [u8; 32] {
    write_private_file(path, &[byte; 32]).unwrap();
    [byte; 32]
}

fn keyed_config(data_dir: &Path, database_key_file: Option<&Path>) -> Config {
    let mut config = test_config(data_dir.to_owned());
    config.database_key_file = database_key_file.map(Path::to_path_buf);
    config
}

async fn keyed_state_at(directory: &Path, database_key_file: Option<&Path>) -> AppState {
    secure_file::create_private_data_dir(directory).unwrap();
    open_state(
        &sqlite_url(&directory.join("atermius.db")),
        keyed_config(directory, database_key_file),
    )
    .await
    .unwrap()
}

async fn insert_canary(state: &AppState) {
    sqlx::query("INSERT INTO users(user_id,username,created_at) VALUES(?,?,?)")
        .bind(Uuid::new_v4().to_string())
        .bind(ENCRYPTION_CANARY)
        .bind(crate::now_rfc3339())
        .execute(&state.db)
        .await
        .unwrap();
}

async fn canary_present(state: &AppState) -> bool {
    sqlx::query_scalar::<_, i64>("SELECT COUNT(*) FROM users WHERE username=?")
        .bind(ENCRYPTION_CANARY)
        .fetch_one(&state.db)
        .await
        .unwrap()
        == 1
}

// SQLite may still remove a -wal/-shm/-journal file of a pool that is
// closing while the tree is walked; a file that is gone holds nothing.
fn tree_contains(path: &Path, needle: &[u8]) -> bool {
    fn gone<T>(result: std::io::Result<T>) -> Option<T> {
        match result {
            Ok(value) => Some(value),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
            Err(error) => panic!("tree walk: {error}"),
        }
    }
    let Some(metadata) = gone(fs::symlink_metadata(path)) else {
        return false;
    };
    if metadata.is_dir() {
        let Some(entries) = gone(fs::read_dir(path)) else {
            return false;
        };
        return entries
            .filter_map(|entry| gone(entry))
            .any(|entry| tree_contains(&entry.path(), needle));
    }
    metadata.is_file()
        && gone(fs::read(path))
            .is_some_and(|bytes| bytes.windows(needle.len()).any(|window| window == needle))
}

fn directory_names(path: &Path) -> Vec<String> {
    let mut names = fs::read_dir(path)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect::<Vec<_>>();
    names.sort();
    names
}

fn extract_archive(
    archive: &Path,
    backup_key: &[u8; 32],
    directory: &Path,
) -> (BackupManifest, Option<DatabaseKey>) {
    create_private_dir(directory).unwrap();
    read_encrypted_archive_with_database_key(
        open_private_archive(archive).unwrap(),
        backup_key,
        directory,
    )
    .unwrap()
}

#[tokio::test]
async fn encrypted_instance_backup_keeps_snapshot_encrypted_and_key_only_in_archive() {
    let root = temp_root();
    let source = root.join("active");
    let database_key_path = root.join("database.key");
    let database_key = write_database_key(&database_key_path, 0x3c);
    let backup_key_path = root.join("backup.key");
    let backup_key = write_backup_key(&backup_key_path);
    let state = keyed_state_at(&source, Some(&database_key_path)).await;
    seed_instance(&state).await;
    insert_canary(&state).await;

    let archive = root.join("instance.atb");
    backup_instance_from_pool(&state.db, &state.config, &archive, &backup_key_path)
        .await
        .unwrap();
    // The private snapshot directory inside the data directory is gone,
    // and nothing in the data directory or archive holds the canary or the
    // raw database key.
    assert!(
        directory_names(&source)
            .iter()
            .all(|name| !name.starts_with(".backup-snapshot"))
    );
    assert!(!tree_contains(&source, ENCRYPTION_CANARY.as_bytes()));
    assert!(!tree_contains(&source, &database_key));
    assert!(!tree_contains(&archive, ENCRYPTION_CANARY.as_bytes()));
    assert!(!tree_contains(&archive, &database_key));

    let extracted = root.join("extracted");
    let (manifest, archived_key) = extract_archive(&archive, &backup_key, &extracted);
    assert_eq!(
        manifest.database_encryption.as_deref(),
        Some(database::SQLCIPHER_RAW_KEY_SCHEME)
    );
    assert_eq!(
        manifest
            .files
            .iter()
            .map(|file| file.name.as_str())
            .collect::<Vec<_>>(),
        ENCRYPTED_SQLITE_FILES
    );
    assert_eq!(
        archived_key.unwrap(),
        DatabaseKey::from_slice(&database_key).unwrap()
    );
    // The archived key is returned in memory and never extracted.
    assert_eq!(
        directory_names(&extracted),
        vec![
            "atermius.db".to_owned(),
            "auth-rate-limit.key".to_owned(),
            "instance-ed25519.key".to_owned()
        ]
    );
    assert_eq!(
        database::detect_database_file(&extracted.join("atermius.db")).unwrap(),
        DatabaseFileFormat::Encrypted
    );
    assert!(!tree_contains(&extracted, ENCRYPTION_CANARY.as_bytes()));
    let verification = verify_instance_backup(&source, &archive, &backup_key_path)
        .await
        .unwrap();
    assert_eq!(verification.file_count, ENCRYPTED_SQLITE_FILES.len());

    // The CLI path opens the live database with the configured key.
    let cli_archive = root.join("cli.atb");
    backup_instance(
        &state.config,
        &sqlite_url(&source.join("atermius.db")),
        &cli_archive,
        &backup_key_path,
    )
    .await
    .unwrap();
    verify_instance_backup(&source, &cli_archive, &backup_key_path)
        .await
        .unwrap();
    // A key/format mismatch on the live database is reported explicitly.
    let mismatch = backup_instance(
        &keyed_config(&source, None),
        &sqlite_url(&source.join("atermius.db")),
        &root.join("mismatch.atb"),
        &backup_key_path,
    )
    .await
    .unwrap_err();
    assert_eq!(mismatch.body.code, "DATABASE_KEY_REQUIRED");
    assert!(!root.join("mismatch.atb").exists());

    // A legacy plaintext instance still writes the unchanged legacy format.
    let plain_source = root.join("plain");
    let plain = state_at(&plain_source).await;
    let plain_archive = root.join("plain.atb");
    backup_instance_from_pool(&plain.db, &plain.config, &plain_archive, &backup_key_path)
        .await
        .unwrap();
    let (plain_manifest, plain_key) =
        extract_archive(&plain_archive, &backup_key, &root.join("plain-extracted"));
    assert!(plain_manifest.database_encryption.is_none());
    assert!(plain_key.is_none());
    assert_eq!(
        plain_manifest
            .files
            .iter()
            .map(|file| file.name.as_str())
            .collect::<Vec<_>>(),
        ALLOWED_FILES
    );
    let plain_manifest_json = serde_json::to_value(&plain_manifest).unwrap();
    assert!(plain_manifest_json.get("database_encryption").is_none());

    plain.db.close().await;
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn encrypted_archive_manifest_requires_exact_files_and_a_32_byte_key_entry() {
    let file = |name: &str, size: u64| BackupFile {
        name: name.to_owned(),
        size,
        sha256: "00".repeat(32),
    };
    let mut manifest = BackupManifest {
        format_version: FORMAT_VERSION,
        app_version: "test".to_owned(),
        created_at: "2026-01-01T00:00:00Z".to_owned(),
        database_engine: "sqlite".to_owned(),
        journal_mode: "wal".to_owned(),
        migration_version: 1,
        runtime_policy: runtime_policy_summary(&test_config(PathBuf::new())),
        files: ENCRYPTED_SQLITE_FILES
            .iter()
            .map(|name| file(name, 32))
            .collect(),
        database_encryption: Some(database::SQLCIPHER_RAW_KEY_SCHEME.to_owned()),
    };
    assert!(validate_manifest(&manifest).is_ok());
    // Key entry of the wrong size.
    manifest.files[1].size = 33;
    assert!(validate_manifest(&manifest).is_err());
    manifest.files[1].size = 32;
    // Unknown scheme.
    manifest.database_encryption = Some("sqlcipher3".to_owned());
    assert!(validate_manifest(&manifest).is_err());
    // Encrypted file list without the scheme, or the scheme without a key.
    manifest.database_encryption = None;
    assert!(validate_manifest(&manifest).is_err());
    manifest.database_encryption = Some(database::SQLCIPHER_RAW_KEY_SCHEME.to_owned());
    manifest.files = ALLOWED_FILES.iter().map(|name| file(name, 32)).collect();
    assert!(validate_manifest(&manifest).is_err());
    // PostgreSQL archives never carry a SQLite database key.
    manifest.database_engine = "postgresql".to_owned();
    manifest.journal_mode = "consistent-snapshot".to_owned();
    manifest.files = [
        "auth-rate-limit.key",
        "instance-ed25519.key",
        "postgres-metadata.json",
        "postgres.dump",
    ]
    .iter()
    .map(|name| file(name, 32))
    .collect();
    assert!(validate_manifest(&manifest).is_err());
    manifest.database_encryption = None;
    assert!(validate_manifest(&manifest).is_ok());
    assert!(target_file_name("database.key").is_err());
}

async fn assert_restored_database(
    target: &Path,
    generation: &str,
    database_key_file: Option<&Path>,
) {
    assert_eq!(
        directory_names(target),
        RESTORE_STAGE_DATA_FILES
            .iter()
            .map(|name| (*name).to_owned())
            .collect::<Vec<_>>()
    );
    let expected_format = if database_key_file.is_some() {
        DatabaseFileFormat::Encrypted
    } else {
        DatabaseFileFormat::Plaintext
    };
    assert_eq!(
        database::detect_database_file(&target.join("atermius.db")).unwrap(),
        expected_format
    );
    assert_eq!(
        tree_contains(target, ENCRYPTION_CANARY.as_bytes()),
        database_key_file.is_none()
    );
    let restored = keyed_state_at(target, database_key_file).await;
    assert_eq!(restored.instance.generation, generation);
    assert!(canary_present(&restored).await);
    restored.db.close().await;
}

#[tokio::test]
async fn restore_matrix_rekeys_encrypts_and_keeps_plaintext() {
    let root = temp_root();
    let backup_key_path = root.join("backup.key");
    write_backup_key(&backup_key_path);
    let key_a = root.join("database-a.key");
    let key_b = root.join("database-b.key");
    let key_a_bytes = write_database_key(&key_a, 0x0a);
    write_database_key(&key_b, 0x0b);

    let encrypted_source = root.join("encrypted-source");
    let encrypted = keyed_state_at(&encrypted_source, Some(&key_a)).await;
    insert_canary(&encrypted).await;
    let encrypted_archive = root.join("encrypted.atb");
    backup_instance_from_pool(
        &encrypted.db,
        &encrypted.config,
        &encrypted_archive,
        &backup_key_path,
    )
    .await
    .unwrap();

    let plain_source = root.join("plain-source");
    let plain = state_at(&plain_source).await;
    insert_canary(&plain).await;
    let plain_archive = root.join("plain.atb");
    backup_instance_from_pool(&plain.db, &plain.config, &plain_archive, &backup_key_path)
        .await
        .unwrap();

    // (a) Encrypted archive into a target with a different key: the stage
    // copy is rekeyed; the archived key no longer opens the result.
    let rekeyed = root.join("restored-rekeyed");
    let result = restore_instance_with_runtime_policy_drift(
        keyed_config(&encrypted_source, Some(&key_b)),
        &encrypted_archive,
        &backup_key_path,
        &rekeyed,
        false,
    )
    .await
    .unwrap();
    assert!(result.accepted_runtime_policy_drift_fields.is_empty());
    assert_restored_database(&rekeyed, &result.generation, Some(&key_b)).await;
    assert!(!tree_contains(&rekeyed, &key_a_bytes));
    let old_key = open_state(
        &sqlite_url(&rekeyed.join("atermius.db")),
        keyed_config(&rekeyed, Some(&key_a)),
    )
    .await;
    assert_eq!(old_key.err().unwrap().body.code, "DATABASE_KEY_INVALID");

    // (a) Same key: restored as-is.
    let same_key = root.join("restored-same-key");
    let result = restore_instance_with_runtime_policy_drift(
        keyed_config(&encrypted_source, Some(&key_a)),
        &encrypted_archive,
        &backup_key_path,
        &same_key,
        false,
    )
    .await
    .unwrap();
    assert_restored_database(&same_key, &result.generation, Some(&key_a)).await;

    // (a) Encrypted archive into a target without a key fails closed and
    // publishes nothing.
    let keyless = root.join("restored-keyless");
    let error = restore_instance_with_runtime_policy_drift(
        keyed_config(&encrypted_source, None),
        &encrypted_archive,
        &backup_key_path,
        &keyless,
        false,
    )
    .await
    .unwrap_err();
    assert_eq!(error.body.code, "DATABASE_KEY_REQUIRED");
    assert!(!keyless.exists());
    assert!(
        directory_names(&root)
            .iter()
            .all(|name| !name.starts_with(".atermius-restore-"))
    );

    // (b) Legacy plaintext archive into an encrypted target: encrypted
    // during staging, no plaintext or staging leftovers.
    let encrypted_target = root.join("restored-encrypted");
    let result = restore_instance_with_runtime_policy_drift(
        keyed_config(&plain_source, Some(&key_b)),
        &plain_archive,
        &backup_key_path,
        &encrypted_target,
        false,
    )
    .await
    .unwrap();
    assert_restored_database(&encrypted_target, &result.generation, Some(&key_b)).await;

    // (c) Plaintext into plaintext is unchanged.
    let plain_target = root.join("restored-plain");
    let result = restore_instance_with_runtime_policy_drift(
        keyed_config(&plain_source, None),
        &plain_archive,
        &backup_key_path,
        &plain_target,
        false,
    )
    .await
    .unwrap();
    assert_restored_database(&plain_target, &result.generation, None).await;

    encrypted.db.close().await;
    plain.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

/// Review finding: an offline restore of a legacy plaintext archive into
/// an encrypted target that is killed before its stage was re-encrypted
/// leaves a complete plaintext database in
/// `<target parent>/.atermius-restore-<uuid>.staging`. The next restore
/// into that parent removes such stale stages; a stage another restore
/// still holds, and anything that is not a private stage directory of
/// this user, are left alone.
#[tokio::test]
async fn offline_restore_removes_stale_plaintext_stages_of_interrupted_runs() {
    let root = temp_root();
    let backup_key_path = root.join("backup.key");
    let backup_key = write_backup_key(&backup_key_path);
    let database_key = root.join("database.key");
    write_database_key(&database_key, 0x3c);
    let plain_source = root.join("plain-source");
    let plain = state_at(&plain_source).await;
    insert_canary(&plain).await;
    let plain_archive = root.join("plain.atb");
    backup_instance_from_pool(&plain.db, &plain.config, &plain_archive, &backup_key_path)
        .await
        .unwrap();
    plain.db.close().await;

    let targets = root.join("targets");
    fs::create_dir(&targets).unwrap();
    fs::set_permissions(&targets, fs::Permissions::from_mode(0o700)).unwrap();
    let stage = |id: Uuid| targets.join(format!(".atermius-restore-{id}.staging"));
    // What a killed run leaves: the plaintext extraction (and a partial
    // encrypted export) in a private stage.
    let stale = stage(Uuid::new_v4());
    extract_archive(&plain_archive, &backup_key, &stale);
    fs::write(stale.join(".atermius.db.encrypting"), b"partial").unwrap();
    assert!(tree_contains(&stale, ENCRYPTION_CANARY.as_bytes()));
    // A stage still locked by a concurrent restore.
    let busy = stage(Uuid::new_v4());
    create_private_dir(&busy).unwrap();
    fs::write(busy.join("atermius.db"), b"in use").unwrap();
    let busy_lock = File::open(&busy).unwrap();
    busy_lock.try_lock().unwrap();
    // Not something `restore` creates: wrong mode, a symlink, a
    // non-matching name.
    let shared = stage(Uuid::new_v4());
    fs::create_dir(&shared).unwrap();
    fs::set_permissions(&shared, fs::Permissions::from_mode(0o755)).unwrap();
    let outside = root.join("outside");
    create_private_dir(&outside).unwrap();
    fs::write(outside.join("keep"), b"keep").unwrap();
    let link = stage(Uuid::new_v4());
    std::os::unix::fs::symlink(&outside, &link).unwrap();
    let unrelated = targets.join(".atermius-restore-not-a-uuid.staging");
    create_private_dir(&unrelated).unwrap();

    let encrypted_target = targets.join("restored-encrypted");
    let result = restore_instance_with_runtime_policy_drift(
        keyed_config(&plain_source, Some(&database_key)),
        &plain_archive,
        &backup_key_path,
        &encrypted_target,
        false,
    )
    .await
    .unwrap();
    assert_restored_database(&encrypted_target, &result.generation, Some(&database_key)).await;
    assert_eq!(result.removed_stale_restore_stages, 1);
    assert!(!stale.exists(), "the stale plaintext stage is gone");
    assert!(busy.join("atermius.db").exists(), "a locked stage is kept");
    assert!(shared.exists());
    assert!(
        fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert!(outside.join("keep").exists(), "never followed");
    assert!(unrelated.exists());
    // Nothing under the targets' parent holds the plaintext canary now.
    drop(busy_lock);
    fs::remove_dir_all(&busy).unwrap();
    fs::remove_file(&link).unwrap();
    assert!(!tree_contains(&targets, ENCRYPTION_CANARY.as_bytes()));
    fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn scheduled_backup_of_encrypted_instance_archives_encrypted_snapshot() {
    let root = temp_root();
    let data_dir = root.join("active");
    let archive_dir = root.join("archives");
    let key_path = root.join("operator.key");
    let database_key_path = root.join("database.key");
    let database_key = write_database_key(&database_key_path, 0x5c);
    let state = state_with_backup_retention_and_database_key(
        &data_dir,
        &archive_dir,
        &key_path,
        None,
        Some(&database_key_path),
    )
    .await;
    insert_canary(&state).await;
    sqlx::query(
        "UPDATE instance_backup_schedule SET interval_hours=1,next_run_at=? WHERE schedule_id=1",
    )
    .bind(chrono::Utc::now().timestamp() - 1)
    .execute(&state.db)
    .await
    .unwrap();
    assert!(run_due_scheduled_backup(&state).await.unwrap());
    let archives = directory_names(&archive_dir)
        .into_iter()
        .filter(|name| name.starts_with("atermius-backup-") && name.ends_with(".atb"))
        .collect::<Vec<_>>();
    assert_eq!(archives.len(), 1);
    let archive = archive_dir.join(&archives[0]);
    assert!(!tree_contains(&archive, ENCRYPTION_CANARY.as_bytes()));
    assert!(!tree_contains(&archive, &database_key));
    let backup_key = Zeroizing::new(secure_file::read_private_key(&key_path).unwrap());
    let (manifest, archived_key) = extract_archive(&archive, &backup_key, &root.join("extracted"));
    assert_eq!(
        manifest.database_encryption.as_deref(),
        Some(database::SQLCIPHER_RAW_KEY_SCHEME)
    );
    assert!(archived_key.is_some());
    verify_instance_backup(&data_dir, &archive, &key_path)
        .await
        .unwrap();
    state.db.close().await;
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn web_restore_stage_and_offline_install_keep_the_database_encrypted() {
    let fixture = ready_restore_install_fixture_with_database_key(Some(0x6d)).await;
    let stage_dir = fixture
        .archive_dir
        .join("restore-staging")
        .join(format!("atermius-restore-{}", fixture.job_id));
    assert_eq!(
        database::detect_database_file(&stage_dir.join("atermius.db")).unwrap(),
        DatabaseFileFormat::Encrypted
    );
    assert!(!stage_dir.join("database.key").exists());
    assert!(!tree_contains(&fixture.archive_dir, &[0x6d; 32]));

    let target_parent = fixture.root.join("new-volume");
    fs::create_dir(&target_parent).unwrap();
    // Without the deployment key the installer cannot read the encrypted
    // source or stage and publishes nothing.
    let mut keyless = fixture.config.clone();
    keyless.database_key_file = None;
    let keyless_target = target_parent.join("keyless");
    let keyless_error =
        install_configured_admin_restore_stage(keyless, &fixture.job_id, &keyless_target)
            .await
            .err()
            .expect("keyless install of an encrypted deployment must fail");
    assert_eq!(keyless_error.body.code, "DATABASE_KEY_REQUIRED");
    assert!(!keyless_target.exists());

    let target = target_parent.join("data");
    let generation =
        install_configured_admin_restore_stage(fixture.config.clone(), &fixture.job_id, &target)
            .await
            .unwrap();
    assert_eq!(generation, fixture.generation);
    assert_eq!(
        database::detect_database_file(&target.join("atermius.db")).unwrap(),
        DatabaseFileFormat::Encrypted
    );
    assert!(!target.join("database.key").exists());
    let mut target_config = fixture.config.clone();
    target_config.data_dir = target.clone();
    let restored = open_state(&sqlite_url(&target.join("atermius.db")), target_config)
        .await
        .unwrap();
    assert_eq!(restored.instance.generation, fixture.generation);
    restored.db.close().await;
    fs::remove_dir_all(fixture.root).unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn plaintext_stage_from_before_encryption_stays_discardable_but_not_installable() {
    let fixture = ready_restore_install_fixture().await;
    let database_key_path = fixture.root.join("database.key");
    write_database_key(&database_key_path, 0x7e);
    let mut config = fixture.config.clone();
    config.database_key_file = Some(database_key_path.clone());
    crate::encrypt_database_offline(&config, &sqlite_url(&fixture.data_dir.join("atermius.db")))
        .await
        .unwrap();

    // Installing the old plaintext stage into the encrypted deployment
    // would produce a plaintext target; it is refused explicitly.
    let target = fixture.root.join("new-volume-data");
    let error = install_configured_admin_restore_stage(config.clone(), &fixture.job_id, &target)
        .await
        .unwrap_err();
    assert_eq!(error.body.code, "DATABASE_NOT_ENCRYPTED");
    assert!(!target.exists());

    // The encrypted server can still validate that stage for discard.
    let state = open_state(&sqlite_url(&fixture.data_dir.join("atermius.db")), config)
        .await
        .unwrap();
    let (archive_id, archive_sha256): (String, String) =
        sqlx::query_as("SELECT archive_id,archive_sha256 FROM instance_admin_jobs WHERE job_id=?")
            .bind(&fixture.job_id)
            .fetch_one(&state.db)
            .await
            .unwrap();
    let generation = validate_admin_restore_stage_for_discard(
        &state,
        &fixture.job_id,
        &archive_id,
        crate::backup_replication::ArchiveSource::Local,
        &archive_sha256,
        Some(&fixture.generation),
        false,
    )
    .await
    .unwrap();
    assert_eq!(generation, fixture.generation);
    state.db.close().await;
    fs::remove_dir_all(fixture.root).unwrap();
}
