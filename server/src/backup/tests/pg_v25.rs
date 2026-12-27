//! Shared schema-25 archive fixture for PostgreSQL restore and HTTP acceptance tests.

use std::{
    fs,
    path::{Path, PathBuf},
    process::Stdio,
};

use base64::Engine;
use sha2::{Digest, Sha256};
use sqlx::Row;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{Config, open_state, secure_file};

use super::super::files::{
    TempDirectory, TempFile, create_private_archive_temp, create_private_dir,
    create_private_temp_dir, sync_parent, write_private_file,
};
use super::super::pg_archive::{
    PgArchiveMetadata, PgArchiveObject, verify_postgres_archive_metadata,
};
use super::super::pg_migrations::MIN_SUPPORTED_PG_ARCHIVE_SCHEMA_VERSION;
use super::super::pg_stage::{
    PG_RESTORE_CONTROL_SCHEMA, PG_RESTORE_CONTROL_TABLE, PgRestoreStageReceipt,
    pg_restore_discard_lock_key,
};
use super::super::pg_tools::{
    postgres_restore_target_ready, run_pg_tool_version, valid_pg_schema_identifier,
    validate_pg_dump, write_pg_service_config,
};
use super::super::sqlite::sqlite_url;
use super::super::{
    PG_BACKUP_SCHEMA_VERSION, SourceFile, activate_pg_restore_stage, build_postgres_manifest,
    fence_pg_restore_stage_rollback, open_and_hash_generated_archive,
    prepare_pg_restore_stage_discard, read_encrypted_archive, write_encrypted_archive,
};
use super::ScopedEnvOverride;

pub(super) async fn run_postgres_encrypted_schema_25_archive(publish_for_http: bool) {
    use std::str::FromStr;

    use sqlx::{
        Connection, PgConnection,
        postgres::{PgConnectOptions, PgPoolOptions},
    };

    fn disposable_database_name(database_url: &str, variable: &str) -> String {
        let parsed = url::Url::parse(database_url)
            .unwrap_or_else(|_| panic!("{variable} must be a PostgreSQL URL"));
        assert!(
            matches!(parsed.scheme(), "postgres" | "postgresql"),
            "{variable} must use PostgreSQL"
        );
        let name = parsed.path().trim_start_matches('/');
        assert!(
            name.starts_with("atermius_test") || name.starts_with("atermius_pg_test"),
            "{variable} must name an explicitly disposable database"
        );
        assert!(!name.is_empty(), "{variable} must include a database name");
        name.to_owned()
    }

    let source_url = std::env::var("ATERMIUS_TEST_PG_URL")
        .expect("ATERMIUS_TEST_PG_URL is required for PostgreSQL restore acceptance");
    let archive_url = std::env::var("ATERMIUS_TEST_PG_V25_ARCHIVE_URL")
        .expect("ATERMIUS_TEST_PG_V25_ARCHIVE_URL is required for PostgreSQL restore acceptance");
    let target_url = std::env::var("ATERMIUS_PG_RESTORE_TARGET_URL")
        .expect("ATERMIUS_PG_RESTORE_TARGET_URL is required for PostgreSQL restore acceptance");
    let schema = std::env::var("ATERMIUS_TEST_PG_SCHEMA")
        .expect("ATERMIUS_TEST_PG_SCHEMA is required for PostgreSQL restore acceptance");
    assert!(valid_pg_schema_identifier(&schema));
    let source_database = disposable_database_name(&source_url, "ATERMIUS_TEST_PG_URL");
    let archive_database =
        disposable_database_name(&archive_url, "ATERMIUS_TEST_PG_V25_ARCHIVE_URL");
    let target_database = disposable_database_name(&target_url, "ATERMIUS_PG_RESTORE_TARGET_URL");
    assert_ne!(source_database, archive_database);
    assert_ne!(source_database, target_database);
    assert_ne!(archive_database, target_database);

    let runtime = crate::pg_sync_runtime::PgSyncRuntimeConfig::from_env()
        .expect("PostgreSQL runtime configuration must be valid")
        .expect("PostgreSQL runtime configuration must be enabled");
    assert_eq!(runtime.schema, schema);
    assert_eq!(
        disposable_database_name(&runtime.database_url, "ATERMIUS_SYNC_PG_URL"),
        source_database,
        "the runtime must use the designated live source database"
    );

    let configured_archive_dir = std::env::var_os("ATERMIUS_BACKUP_ARCHIVE_DIR")
        .map(PathBuf::from)
        .expect("ATERMIUS_BACKUP_ARCHIVE_DIR is required");
    let configured_key_file = std::env::var_os("ATERMIUS_BACKUP_KEY_FILE")
        .map(PathBuf::from)
        .expect("ATERMIUS_BACKUP_KEY_FILE is required");
    let object_root = std::env::var_os("ATERMIUS_OBJECT_STORE_FILESYSTEM_ROOT")
        .map(PathBuf::from)
        .expect("ATERMIUS_OBJECT_STORE_FILESYSTEM_ROOT is required");
    assert_eq!(
        std::env::var("ATERMIUS_OBJECT_STORE_BACKEND").as_deref(),
        Ok("filesystem"),
        "the acceptance requires the filesystem object store"
    );
    assert!(configured_archive_dir.is_dir());
    assert!(configured_key_file.is_file());
    assert!(object_root.is_dir());

    // PostgreSQL runtime mode validates a fully migrated shared schema;
    // unlike SQLite, open_state deliberately does not create or upgrade
    // the serving PostgreSQL schema. Prepare the disposable live source
    // here so the acceptance can exercise the real runtime and worker.
    let mut source_connection =
        PgConnection::connect_with(&PgConnectOptions::from_str(&source_url).unwrap())
            .await
            .expect("disposable live source database must be reachable");
    let source_schema_exists: bool = sqlx::query_scalar("SELECT to_regnamespace($1) IS NOT NULL")
        .bind(&schema)
        .fetch_one(&mut source_connection)
        .await
        .unwrap();
    if publish_for_http || source_schema_exists {
        assert!(
            source_schema_exists,
            "the pre-provisioned PostgreSQL fixture must provide an already-migrated live source schema"
        );
        source_connection.close().await.unwrap();
    } else {
        assert!(
            !source_schema_exists,
            "the designated live source database must not already contain the test schema"
        );
        sqlx::raw_sql(&format!("CREATE SCHEMA \"{schema}\""))
            .execute(&mut source_connection)
            .await
            .unwrap();
        source_connection.close().await.unwrap();
        let source_options = PgConnectOptions::from_str(&source_url)
            .unwrap()
            .options([("search_path", format!("\"{schema}\""))]);
        let mut source_migration_connection =
            PgConnection::connect_with(&source_options).await.unwrap();
        let migration_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("migrations/postgres");
        let mut source_migrations: Vec<_> = fs::read_dir(&migration_dir)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| {
                path.extension().is_some_and(|extension| extension == "sql")
                    && path
                        .file_name()
                        .and_then(|name| name.to_str())
                        .and_then(|name| name.get(..4))
                        .and_then(|version| version.parse::<u32>().ok())
                        .is_some_and(|version| version <= PG_BACKUP_SCHEMA_VERSION as u32)
            })
            .collect();
        source_migrations.sort();
        assert!(!source_migrations.is_empty());
        for migration in source_migrations {
            let sql = fs::read_to_string(migration).unwrap();
            sqlx::raw_sql(&sql)
                .execute(&mut source_migration_connection)
                .await
                .unwrap();
        }
        source_migration_connection.close().await.unwrap();
    }

    let work = create_private_temp_dir(&std::env::temp_dir(), "atermius-pg-v25-restore-test")
        .expect("private PG restore test directory must be created");
    let data_dir = work.0.join("runtime-data");
    secure_file::create_private_data_dir(&data_dir).unwrap();
    let mut config = Config::from_env();
    config.data_dir = data_dir.clone();
    let config = config;
    let state = open_state(&sqlite_url(&data_dir.join("atermius.db")), config.clone())
        .await
        .expect("PG runtime state must open against the disposable source");
    assert!(state.pg_sync_only);
    assert_eq!(
        state.object_store.backend_name(),
        "filesystem",
        "the acceptance must use the configured filesystem object store"
    );
    let original_store_id = state
        .object_store
        .store_id()
        .expect("configured external object store must have an identity")
        .to_owned();
    let source_pool = state.pg_sync_pool.as_ref().unwrap();
    let source_marker: i64 = sqlx::query_scalar(
        "SELECT schema_version::BIGINT FROM atermius_instance_schema WHERE singleton=1",
    )
    .fetch_one(source_pool)
    .await
    .unwrap();
    assert_eq!(source_marker, PG_BACKUP_SCHEMA_VERSION);
    assert!(postgres_restore_target_ready(source_pool, &target_url).await);

    let source_baseline: (String, String, i64, i64) = sqlx::query_as(
        "SELECT m.generation,m.signing_public_key, \
                (SELECT COUNT(*) FROM sessions), \
                (SELECT COUNT(*) FROM blob_objects) \
         FROM instance_meta m WHERE m.id=1",
    )
    .fetch_one(source_pool)
    .await
    .unwrap();
    let pg_options = PgConnectOptions::from_str(&archive_url).unwrap();
    let mut archive_connection = PgConnection::connect_with(&pg_options)
        .await
        .expect("marker-25 archive database must be reachable");
    let archive_database_actual: String = sqlx::query_scalar("SELECT current_database()")
        .fetch_one(&mut archive_connection)
        .await
        .unwrap();
    assert_eq!(archive_database_actual, archive_database);
    let schema_exists: bool = sqlx::query_scalar("SELECT to_regnamespace($1) IS NOT NULL")
        .bind(&schema)
        .fetch_one(&mut archive_connection)
        .await
        .unwrap();
    assert!(
        !schema_exists,
        "the designated marker-25 archive database must not already contain the test schema"
    );
    sqlx::raw_sql(&format!("CREATE SCHEMA \"{schema}\""))
        .execute(&mut archive_connection)
        .await
        .unwrap();
    sqlx::raw_sql(&format!("SET search_path TO \"{schema}\""))
        .execute(&mut archive_connection)
        .await
        .unwrap();

    let migration_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("migrations/postgres");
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
                    .is_some_and(|version| version <= 25)
        })
        .collect();
    migrations.sort();
    assert!(!migrations.is_empty());
    for migration in migrations {
        let sql = fs::read_to_string(migration).unwrap();
        sqlx::raw_sql(&sql)
            .execute(&mut archive_connection)
            .await
            .unwrap();
    }

    let old_generation = Uuid::new_v4().to_string();
    let user_id = Uuid::new_v4().to_string();
    let device_id = Uuid::new_v4().to_string();
    let session_id = Uuid::new_v4().to_string();
    let vault_id = Uuid::new_v4().to_string();
    let object_id = Uuid::new_v4().to_string();
    let upload_id = Uuid::new_v4().to_string();
    let revision_id = Uuid::new_v4().to_string();
    let object_bytes = b"pg-schema-25-restore-object-bytes\0opaque";
    let object_sha256 = hex::encode(Sha256::digest(object_bytes));
    let object_key = format!(
        "atermius/objects/v1/{}/{vault_id}/{object_id}/{upload_id}",
        state.instance.instance_id
    );
    let archived_public_key = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .encode(state.signing_key.verifying_key().as_bytes());
    let archive_store_id = original_store_id.clone();
    sqlx::query(
        "INSERT INTO instance_meta( \
             id,instance_id,server_space_id,generation,signing_public_key \
         ) VALUES(1,$1,$2,$3,$4)",
    )
    .bind(&state.instance.instance_id)
    .bind(&state.instance.server_space_id)
    .bind(&old_generation)
    .bind(&archived_public_key)
    .execute(&mut archive_connection)
    .await
    .unwrap();
    sqlx::query("INSERT INTO users(user_id,username) VALUES($1,$2)")
        .bind(&user_id)
        .bind(format!("{user_id}@example.test"))
        .execute(&mut archive_connection)
        .await
        .unwrap();
    sqlx::query("INSERT INTO devices(device_id,user_id) VALUES($1,$2)")
        .bind(&device_id)
        .bind(&user_id)
        .execute(&mut archive_connection)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO sessions( \
             session_id,user_id,device_id,family_id,access_hash,refresh_hash, \
             access_expires_at,refresh_expires_at \
         ) VALUES($1,$2,$3,$4,$5,$6,clock_timestamp()+INTERVAL '1 day', \
                 clock_timestamp()+INTERVAL '30 days')",
    )
    .bind(&session_id)
    .bind(&user_id)
    .bind(&device_id)
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .bind(Uuid::new_v4().to_string())
    .execute(&mut archive_connection)
    .await
    .unwrap();
    sqlx::query("INSERT INTO vaults(vault_id,owner_user_id) VALUES($1,$2)")
        .bind(&vault_id)
        .bind(&user_id)
        .execute(&mut archive_connection)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO blob_objects( \
             vault_id,object_id,size,sha256,storage_backend,storage_key, \
             storage_store_id,storage_state \
         ) VALUES($1,$2,$3,$4,'filesystem',$5,$6,'available')",
    )
    .bind(&vault_id)
    .bind(&object_id)
    .bind(object_bytes.len() as i64)
    .bind(&object_sha256)
    .bind(&object_key)
    .bind(&archive_store_id)
    .execute(&mut archive_connection)
    .await
    .unwrap();
    sqlx::query("INSERT INTO object_references(vault_id,revision_id,object_id) VALUES($1,$2,$3)")
        .bind(&vault_id)
        .bind(&revision_id)
        .bind(&object_id)
        .execute(&mut archive_connection)
        .await
        .unwrap();

    let archive_marker: i64 = sqlx::query_scalar(
        "SELECT schema_version::BIGINT FROM atermius_instance_schema WHERE singleton=1",
    )
    .fetch_one(&mut archive_connection)
    .await
    .unwrap();
    assert_eq!(archive_marker, MIN_SUPPORTED_PG_ARCHIVE_SCHEMA_VERSION);
    let server_version_num: i32 =
        sqlx::query_scalar("SELECT current_setting('server_version_num')::integer")
            .fetch_one(&mut archive_connection)
            .await
            .unwrap();
    archive_connection.close().await.unwrap();

    let service_file = work.0.join("archive-source-service.conf");
    write_pg_service_config(&archive_url, &service_file).unwrap();
    let dump_path = work.0.join("postgres.dump");
    let dump_status = tokio::process::Command::new("pg_dump")
        .arg("--format=custom")
        .arg("--no-owner")
        .arg("--no-privileges")
        .arg("--schema")
        .arg(&schema)
        .arg("--file")
        .arg(&dump_path)
        .arg("--dbname=service=atermius-backup")
        .env("PGSERVICEFILE", &service_file)
        .env_remove("PGPASSWORD")
        .env_remove("PGPASSFILE")
        .env_remove("PGHOST")
        .env_remove("PGPORT")
        .env_remove("PGDATABASE")
        .env_remove("PGUSER")
        .env_remove("PGSERVICE")
        .env_remove("PGOPTIONS")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .await
        .expect("pg_dump must be installed");
    assert!(
        dump_status.success(),
        "pg_dump must create the v25 custom dump"
    );
    validate_pg_dump(&dump_path).await.unwrap();

    let signing_key_path = work.0.join("instance-ed25519.key");
    let rate_key_path = work.0.join("auth-rate-limit.key");
    write_private_file(&signing_key_path, &state.signing_key.to_bytes()).unwrap();
    let rate_key =
        Zeroizing::new(secure_file::read_private_key(&runtime.auth_rate_limit_key_file).unwrap());
    write_private_file(&rate_key_path, rate_key.as_ref()).unwrap();
    let object_path = work.0.join("object-00000000.blob");
    write_private_file(&object_path, object_bytes).unwrap();
    let pg_dump_version = run_pg_tool_version("pg_dump").await.unwrap();
    let metadata = PgArchiveMetadata {
        format_version: 1,
        schema: schema.clone(),
        pg_dump_version,
        server_version_num,
        object_store_id: archive_store_id.clone(),
        objects: vec![PgArchiveObject {
            vault_id: vault_id.clone(),
            object_id: object_id.clone(),
            storage_backend: "filesystem".to_owned(),
            storage_key: object_key.clone(),
            storage_store_id: archive_store_id,
            size: object_bytes.len() as i64,
            sha256: object_sha256.clone(),
            archive_file: "object-00000000.blob".to_owned(),
        }],
    };
    let metadata_path = work.0.join("postgres-metadata.json");
    write_private_file(&metadata_path, &serde_jcs::to_vec(&metadata).unwrap()).unwrap();
    let mut source_files = vec![
        SourceFile {
            name: "auth-rate-limit.key".to_owned(),
            path: rate_key_path,
            memory: None,
        },
        SourceFile {
            name: "postgres-metadata.json".to_owned(),
            path: metadata_path,
            memory: None,
        },
        SourceFile {
            name: "postgres.dump".to_owned(),
            path: dump_path,
            memory: None,
        },
        SourceFile {
            name: "instance-ed25519.key".to_owned(),
            path: signing_key_path,
            memory: None,
        },
        SourceFile {
            name: "object-00000000.blob".to_owned(),
            path: object_path,
            memory: None,
        },
    ];
    source_files.sort_by(|left, right| left.name.cmp(&right.name));
    let manifest = build_postgres_manifest(&source_files, archive_marker, &config).unwrap();
    let backup_key = Zeroizing::new(secure_file::read_private_key(&configured_key_file).unwrap());
    let backup_id = Uuid::new_v4().to_string();
    let archive_timestamp = chrono::Utc::now().format("%Y%m%dT%H%M%S%.3fZ").to_string();
    let archive_path = configured_archive_dir.join(format!(
        "atermius-backup-{archive_timestamp}-{backup_id}.atb"
    ));
    let archive_guard = TempFile(archive_path.clone());
    let (temporary_archive, mut archive_file) = create_private_archive_temp(&archive_path).unwrap();
    write_encrypted_archive(&mut archive_file, &backup_key, &manifest, &source_files).unwrap();
    archive_file.sync_all().unwrap();
    drop(archive_file);
    fs::hard_link(&temporary_archive.0, &archive_path).unwrap();
    drop(temporary_archive);
    sync_parent(&archive_path).unwrap();
    let (archive_file, archive_sha256) = open_and_hash_generated_archive(&archive_path).unwrap();
    let verify_dir = work.0.join("verify-archive");
    create_private_dir(&verify_dir).unwrap();
    let archive_manifest = read_encrypted_archive(archive_file, &backup_key, &verify_dir).unwrap();
    assert_eq!(archive_manifest.migration_version, 25);
    verify_postgres_archive_metadata(&archive_manifest, &verify_dir)
        .await
        .unwrap();

    let active_jobs: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM instance_admin_jobs WHERE status IN ('queued','running')",
    )
    .fetch_one(source_pool)
    .await
    .unwrap();
    assert_eq!(
        active_jobs, 0,
        "the source schema must have no active admin job"
    );
    let actor_user_id = Uuid::new_v4().to_string();
    let actor_device_id = Uuid::new_v4().to_string();
    let backup_request_id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO instance_admin_jobs( \
             job_id,request_id,requested_by_user_id,requested_by_device_id,action, \
             archive_id,archive_sha256,archive_timestamp,archive_bytes,status, \
             requested_at,started_at,finished_at,result_code,request_origin \
         ) VALUES($1,$2,$3,$4,'backup',$1,$5,$6,$7,'succeeded', \
                  clock_timestamp(),clock_timestamp(),clock_timestamp(),'completed','manual')",
    )
    .bind(&backup_id)
    .bind(backup_request_id)
    .bind(&actor_user_id)
    .bind(&actor_device_id)
    .bind(&archive_sha256)
    .bind(&archive_timestamp)
    .bind(fs::metadata(&archive_path).unwrap().len() as i64)
    .execute(source_pool)
    .await
    .unwrap();
    if publish_for_http {
        let source_after: (String, String, i64, i64) = sqlx::query_as(
            "SELECT m.generation,m.signing_public_key, \
                    (SELECT COUNT(*) FROM sessions), \
                    (SELECT COUNT(*) FROM blob_objects) \
             FROM instance_meta m WHERE m.id=1",
        )
        .fetch_one(source_pool)
        .await
        .unwrap();
        assert_eq!(
            source_after, source_baseline,
            "publishing the historical fixture must leave the live source unchanged"
        );
        assert!(archive_guard.0.exists());
        std::mem::forget(archive_guard);
        drop(state);
        println!("PG-V25-HTTP-FIXTURE archive_id={backup_id}");
        return;
    }
    let restore_job_id = Uuid::new_v4().to_string();
    let restore_request_id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO instance_admin_jobs( \
             job_id,request_id,requested_by_user_id,requested_by_device_id,action, \
             archive_id,archive_source,status,request_origin \
         ) VALUES($1,$2,$3,$4,'restore',$5,'local','queued','manual')",
    )
    .bind(&restore_job_id)
    .bind(&restore_request_id)
    .bind(&actor_user_id)
    .bind(&actor_device_id)
    .bind(&backup_id)
    .execute(source_pool)
    .await
    .unwrap();

    crate::pg_admin_jobs::run_one_available(&state)
        .await
        .expect("PostgreSQL admin worker must process the marker-25 restore job");

    let restore_row = sqlx::query(
        "SELECT status,result_code,archive_id,archive_source,archive_sha256, \
                restore_stage_status,restore_stage_generation \
         FROM instance_admin_jobs WHERE job_id=$1",
    )
    .bind(&restore_job_id)
    .fetch_one(source_pool)
    .await
    .unwrap();
    let status: String = restore_row.try_get("status").unwrap();
    let result_code: String = restore_row.try_get("result_code").unwrap();
    let restored_archive_id: String = restore_row.try_get("archive_id").unwrap();
    let restored_archive_source: String = restore_row.try_get("archive_source").unwrap();
    let restored_digest: String = restore_row.try_get("archive_sha256").unwrap();
    let stage_status: String = restore_row.try_get("restore_stage_status").unwrap();
    let stage_generation: String = restore_row.try_get("restore_stage_generation").unwrap();
    assert_eq!(status, "succeeded");
    assert_eq!(result_code, "completed");
    assert_eq!(restored_archive_id, backup_id);
    assert_eq!(restored_archive_source, "local");
    assert_eq!(restored_digest, archive_sha256);
    assert_eq!(stage_status, "ready");

    let stage_dir = configured_archive_dir
        .join("restore-staging")
        .join(format!("atermius-pg-restore-{restore_job_id}"));
    let stage_guard = TempDirectory(stage_dir.clone());
    assert!(
        stage_dir.is_dir(),
        "successful restore must publish its stage"
    );
    let receipt_bytes = fs::read(stage_dir.join("postgres-restore-receipt.json")).unwrap();
    let receipt: PgRestoreStageReceipt = serde_json::from_slice(&receipt_bytes).unwrap();
    assert_eq!(receipt.format_version, 1);
    assert_eq!(receipt.job_id, restore_job_id);
    assert_eq!(receipt.archive_id, backup_id);
    assert_eq!(receipt.archive_sha256, archive_sha256);
    assert_eq!(receipt.generation, stage_generation);
    assert_ne!(receipt.generation, old_generation);
    assert_eq!(receipt.schema, schema);
    assert_eq!(receipt.restored_objects, 1);
    assert_ne!(receipt.object_store_id, original_store_id);

    let target_options = PgConnectOptions::from_str(&target_url)
        .unwrap()
        .options([("search_path", format!("\"{schema}\""))]);
    let target_pool = PgPoolOptions::new()
        .max_connections(2)
        .connect_with(target_options)
        .await
        .expect("restored PostgreSQL target must be queryable");
    let target_marker: i64 = sqlx::query_scalar(
        "SELECT schema_version::BIGINT FROM atermius_instance_schema WHERE singleton=1",
    )
    .fetch_one(&target_pool)
    .await
    .unwrap();
    let target_schedule: (Option<i32>, Option<chrono::DateTime<chrono::Utc>>) = sqlx::query_as(
        "SELECT interval_hours,next_run_at FROM instance_backup_schedule WHERE schedule_id=1",
    )
    .fetch_one(&target_pool)
    .await
    .unwrap();
    let target_identity: (String, String, String) = sqlx::query_as(
        "SELECT instance_id,generation,signing_public_key FROM instance_meta WHERE id=1",
    )
    .fetch_one(&target_pool)
    .await
    .unwrap();
    let archived_active_sessions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM sessions WHERE revoked_at IS NULL")
            .fetch_one(&target_pool)
            .await
            .unwrap();
    let restored_object: (String, String, i64, String, String, String, String) = sqlx::query_as(
        "SELECT vault_id,object_id,size,sha256,storage_backend,storage_store_id,storage_key \
             FROM blob_objects WHERE storage_state='available'",
    )
    .fetch_one(&target_pool)
    .await
    .unwrap();
    let restored_references: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM object_references WHERE vault_id=$1 AND object_id=$2",
    )
    .bind(&vault_id)
    .bind(&object_id)
    .fetch_one(&target_pool)
    .await
    .unwrap();
    target_pool.close().await;

    assert_eq!(target_marker, PG_BACKUP_SCHEMA_VERSION);
    assert_eq!(target_schedule, (None, None));
    assert_eq!(target_identity.0, state.instance.instance_id);
    assert_eq!(target_identity.1, stage_generation);
    assert_eq!(target_identity.2, archived_public_key);
    assert_eq!(archived_active_sessions, 0);
    assert_eq!(restored_object.0, vault_id);
    assert_eq!(restored_object.1, object_id);
    assert_eq!(restored_object.2, object_bytes.len() as i64);
    assert_eq!(restored_object.3, object_sha256);
    assert_eq!(restored_object.4, "filesystem");
    assert_eq!(restored_object.5, receipt.object_store_id);
    assert_eq!(restored_object.6, object_key);
    assert_eq!(restored_references, 1);
    let restored_object_path = stage_dir
        .join("object-store")
        .join("atermius/objects/v1")
        .join(&state.instance.instance_id)
        .join(&vault_id)
        .join(&object_id)
        .join(&upload_id);
    assert_eq!(fs::read(&restored_object_path).unwrap(), object_bytes);
    for leftover in [
        "postgres.dump",
        "postgres-metadata.json",
        "object-00000000.blob",
    ] {
        assert!(
            !stage_dir.join(leftover).exists(),
            "published restore stage must remove extracted {leftover}"
        );
    }

    // Exercise the coordinator path after promotion: the active sync URL
    // points at the restored DB while the discard API's restore-target URL
    // remains independently configurable.
    let _active_sync_url = ScopedEnvOverride::set("ATERMIUS_SYNC_PG_URL", &target_url);
    let _restore_target_url = ScopedEnvOverride::set("ATERMIUS_PG_RESTORE_TARGET_URL", &target_url);
    let malformed = activate_pg_restore_stage(&state, "not-a-canonical-uuid")
        .await
        .unwrap_err();
    assert_eq!(malformed.body.code, "NOT_FOUND");
    let nonmatching_job = activate_pg_restore_stage(&state, &Uuid::new_v4().to_string())
        .await
        .unwrap_err();
    assert_eq!(nonmatching_job.body.code, "RESTORE_STAGE_UNAVAILABLE");
    let malformed_fence = fence_pg_restore_stage_rollback(&state, "not-a-canonical-uuid")
        .await
        .unwrap_err();
    assert_eq!(malformed_fence.body.code, "NOT_FOUND");
    let nonmatching_fence = fence_pg_restore_stage_rollback(&state, &Uuid::new_v4().to_string())
        .await
        .unwrap_err();
    assert_eq!(nonmatching_fence.body.code, "RESTORE_STAGE_UNAVAILABLE");

    let mut target_connection =
        PgConnection::connect_with(&PgConnectOptions::from_str(&target_url).unwrap())
            .await
            .unwrap();
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} DROP COLUMN activated_at"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} DROP COLUMN rollback_started_at"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    let legacy_discard_guard = prepare_pg_restore_stage_discard(&state, &restore_job_id, false)
        .await
        .unwrap();
    drop(legacy_discard_guard);
    let legacy_activation = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        legacy_activation.body.code,
        "RESTORE_STAGE_ACTIVATION_UNSUPPORTED"
    );
    let legacy_fence = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        legacy_fence.body.code,
        "RESTORE_STAGE_ROLLBACK_FENCE_UNSUPPORTED"
    );
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} ADD COLUMN activated_at TIMESTAMPTZ"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} ADD COLUMN rollback_started_at TIMESTAMPTZ"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} DROP COLUMN rollback_started_at"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    let missing_rollback_activation = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        missing_rollback_activation.body.code,
        "RESTORE_STAGE_ACTIVATION_UNSUPPORTED"
    );
    let missing_rollback_fence = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        missing_rollback_fence.body.code,
        "RESTORE_STAGE_ROLLBACK_FENCE_UNSUPPORTED"
    );
    let missing_rollback_discard = prepare_pg_restore_stage_discard(&state, &restore_job_id, false)
        .await
        .unwrap();
    drop(missing_rollback_discard);
    sqlx::query(&format!(
        "ALTER TABLE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} ADD COLUMN rollback_started_at TIMESTAMPTZ"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    let mismatched_job_id = Uuid::new_v4().to_string();
    sqlx::query(&format!(
        "UPDATE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} SET job_id=$1::UUID WHERE singleton=1"
    ))
    .bind(&mismatched_job_id)
    .execute(&mut target_connection)
    .await
    .unwrap();
    target_connection.close().await.unwrap();
    let mismatched_marker = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(mismatched_marker.body.code, "RESTORE_STAGE_UNAVAILABLE");

    let mut target_connection =
        PgConnection::connect_with(&PgConnectOptions::from_str(&target_url).unwrap())
            .await
            .unwrap();
    sqlx::query(&format!(
        "UPDATE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} SET job_id=$1::UUID WHERE singleton=1"
    ))
    .bind(&restore_job_id)
    .execute(&mut target_connection)
    .await
    .unwrap();
    let binding_lock_key = pg_restore_discard_lock_key(&receipt.binding_id).unwrap();
    sqlx::query("SELECT pg_advisory_lock($1)")
        .bind(binding_lock_key)
        .execute(&mut target_connection)
        .await
        .unwrap();
    let locked_activation = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        locked_activation.body.code,
        "RESTORE_STAGE_ACTIVATION_IN_PROGRESS"
    );
    let locked_fence = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(
        locked_fence.body.code,
        "RESTORE_STAGE_ROLLBACK_FENCE_IN_PROGRESS"
    );
    let _: bool = sqlx::query_scalar("SELECT pg_advisory_unlock($1)")
        .bind(binding_lock_key)
        .fetch_one(&mut target_connection)
        .await
        .unwrap();
    target_connection.close().await.unwrap();

    let fenced = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(fenced.status, "fenced");
    assert_eq!(fenced.rollback_timestamp.is_some(), true);
    assert_eq!(fenced.job_id, restore_job_id);
    assert_eq!(fenced.target_database_name, target_database);
    assert_eq!(fenced.target_database_oid, receipt.target_database_oid);
    assert_eq!(fenced.schema, schema);
    assert_eq!(fenced.generation, stage_generation);
    assert_eq!(fenced.object_store_id, receipt.object_store_id);
    assert_eq!(fenced.restored_objects, 1);
    let replayed_fence = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(replayed_fence.status, "already_fenced");
    assert_eq!(replayed_fence.rollback_timestamp, fenced.rollback_timestamp);
    let fenced_activation = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap_err();
    assert_eq!(fenced_activation.body.code, "RESTORE_STAGE_ROLLBACK_FENCED");

    // Test-only fixture reset: clear the durable rollback fence so this
    // same isolated target can continue testing activation semantics.
    let mut target_connection =
        PgConnection::connect_with(&PgConnectOptions::from_str(&target_url).unwrap())
            .await
            .unwrap();
    sqlx::query(&format!(
        "UPDATE {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} SET rollback_started_at=NULL WHERE singleton=1"
    ))
    .execute(&mut target_connection)
    .await
    .unwrap();
    target_connection.close().await.unwrap();

    let activated = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(activated.status, "activated");
    assert_eq!(activated.job_id, restore_job_id);
    assert_eq!(activated.target_database_name, target_database);
    assert_eq!(activated.target_database_oid, receipt.target_database_oid);
    assert_eq!(activated.schema, schema);
    assert_eq!(activated.generation, stage_generation);
    assert_eq!(activated.object_store_id, receipt.object_store_id);
    assert_eq!(activated.restored_objects, 1);
    let replayed = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(replayed.status, "already_activated");
    assert_eq!(
        replayed.activation_timestamp,
        activated.activation_timestamp
    );
    let activated_fence = fence_pg_restore_stage_rollback(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(activated_fence.status, "activated");
    assert_eq!(activated_fence.rollback_timestamp, None);

    let discard_error = prepare_pg_restore_stage_discard(&state, &restore_job_id, false)
        .await
        .err()
        .unwrap();
    assert_eq!(discard_error.body.code, "RESTORE_STAGE_ACTIVATED");
    let mut target_connection =
        PgConnection::connect_with(&PgConnectOptions::from_str(&target_url).unwrap())
            .await
            .unwrap();
    let marker_activation: chrono::DateTime<chrono::Utc> = sqlx::query_scalar(&format!(
        "SELECT activated_at FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} WHERE singleton=1"
    ))
    .fetch_one(&mut target_connection)
    .await
    .unwrap();
    let marker_rollback: Option<chrono::DateTime<chrono::Utc>> = sqlx::query_scalar(&format!(
        "SELECT rollback_started_at FROM {PG_RESTORE_CONTROL_SCHEMA}.{PG_RESTORE_CONTROL_TABLE} WHERE singleton=1"
    ))
    .fetch_one(&mut target_connection)
    .await
    .unwrap();
    let target_schema_exists: bool = sqlx::query_scalar("SELECT to_regnamespace($1) IS NOT NULL")
        .bind(&schema)
        .fetch_one(&mut target_connection)
        .await
        .unwrap();
    let quoted_schema = format!("\"{schema}\"");
    let target_objects_after_discard_rejection: i64 = sqlx::query_scalar(&format!(
        "SELECT COUNT(*)::BIGINT FROM {quoted_schema}.blob_objects WHERE storage_state='available'"
    ))
    .fetch_one(&mut target_connection)
    .await
    .unwrap();
    assert!(target_schema_exists);
    assert_eq!(target_objects_after_discard_rejection, 1);
    assert_eq!(marker_rollback, None);
    assert_eq!(
        marker_activation.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
        activated.activation_timestamp
    );
    target_connection.close().await.unwrap();
    assert_eq!(fs::read(&restored_object_path).unwrap(), object_bytes);
    assert!(stage_dir.is_dir());

    // Moving the staging URL to a third database after promotion does not
    // redirect activation away from the active runtime target.
    let _third_restore_target =
        ScopedEnvOverride::set("ATERMIUS_PG_RESTORE_TARGET_URL", &source_url);
    let replayed_after_target_url_move = activate_pg_restore_stage(&state, &restore_job_id)
        .await
        .unwrap();
    assert_eq!(replayed_after_target_url_move.status, "already_activated");
    assert_eq!(
        replayed_after_target_url_move.activation_timestamp,
        activated.activation_timestamp
    );

    let source_after: (String, String, i64, i64) = sqlx::query_as(
        "SELECT m.generation,m.signing_public_key, \
                (SELECT COUNT(*) FROM sessions), \
                (SELECT COUNT(*) FROM blob_objects) \
         FROM instance_meta m WHERE m.id=1",
    )
    .fetch_one(source_pool)
    .await
    .unwrap();
    assert_eq!(
        source_after, source_baseline,
        "restore must leave live source data unchanged"
    );
    assert!(archive_guard.0.exists());

    archive_connection = PgConnection::connect_with(&pg_options).await.unwrap();
    let quoted_schema = format!("\"{schema}\"");
    sqlx::raw_sql(&format!("DROP SCHEMA {quoted_schema} CASCADE"))
        .execute(&mut archive_connection)
        .await
        .unwrap();
    archive_connection.close().await.unwrap();
    drop(stage_guard);
    drop(archive_guard);
    drop(state);
    println!("PG-V25-RESTORE-01 passed");
}
