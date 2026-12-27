//! SQLite snapshots, database integrity checks and sidecar cleanup.

use std::{
    fs, io,
    path::{Path, PathBuf},
};

use sqlx::SqlitePool;
use zeroize::Zeroizing;

use crate::{
    ApiError, AppState, Config,
    database::{self, DatabaseFileFormat, DatabaseKey},
    secure_file,
};

use super::files::{
    create_private_archive_temp, create_private_temp_dir, ensure_path_outside_data_dir,
    set_private_file_mode, sync_directory, sync_parent, write_private_file,
};
use super::{
    ALLOWED_FILES, BackupSummary, DATABASE_KEY_ARCHIVE_FILE, MAX_BACKUP_ARCHIVE_BYTES, SourceFile,
    build_manifest, open_and_hash_generated_archive, write_encrypted_archive,
};

/// Writes a consistent, encrypted online SQLite backup without replacing an
/// existing archive. `ATERMIUS_DATA_DIR` must contain the service's default DB.
pub async fn backup_instance(
    config: &Config,
    database_url: &str,
    archive_path: &Path,
    backup_key_path: &Path,
) -> Result<BackupSummary, ApiError> {
    secure_file::secure_existing_data_dir(&config.data_dir)?;
    ensure_path_outside_data_dir(&config.data_dir, backup_key_path)?;
    ensure_path_outside_data_dir(&config.data_dir, archive_path)?;
    let expected_database_url = format!(
        "sqlite://{}/atermius.db?mode=rwc",
        config.data_dir.display()
    );
    if database_url != expected_database_url {
        return Err(ApiError::bad_request(
            "UNSUPPORTED_DATABASE_URL",
            "backup supports only ATERMIUS_DATA_DIR/atermius.db",
        ));
    }
    let db_path = config.data_dir.join("atermius.db");
    if !fs::symlink_metadata(&db_path)
        .map(|metadata| metadata.file_type().is_file())
        .unwrap_or(false)
    {
        return Err(ApiError::bad_request(
            "BACKUP_DATABASE_MISSING",
            "the configured instance database is missing or is not a regular file",
        ));
    }
    let database_key = DatabaseKey::configured(config)?;
    database::startup_database_encryption(
        database::detect_database_file(&db_path)?,
        database_key.as_ref(),
    )?;
    let options = database::main_sqlite_options(database_url, database_key.as_ref())?
        .create_if_missing(false)
        .foreign_keys(true)
        .busy_timeout(std::time::Duration::from_secs(10));
    let pool = database::connect_keyed_pool(options, database_key.as_ref(), 1).await?;
    drop(database_key);
    let result = backup_instance_from_pool(&pool, config, archive_path, backup_key_path).await;
    pool.close().await;
    result
}

pub(super) async fn backup_instance_from_pool(
    pool: &SqlitePool,
    config: &Config,
    archive_path: &Path,
    backup_key_path: &Path,
) -> Result<BackupSummary, ApiError> {
    let object_store = crate::object_store::ObjectStore::from_env(config)?;
    backup_instance_from_pool_with_object_store(
        pool,
        config,
        archive_path,
        backup_key_path,
        &object_store,
    )
    .await
}

pub(super) async fn backup_instance_from_pool_with_object_store(
    pool: &SqlitePool,
    config: &Config,
    archive_path: &Path,
    backup_key_path: &Path,
    object_store: &crate::object_store::ObjectStore,
) -> Result<BackupSummary, ApiError> {
    let data_dir = &config.data_dir;
    secure_file::secure_existing_data_dir(data_dir)?;
    ensure_path_outside_data_dir(data_dir, backup_key_path)?;
    ensure_path_outside_data_dir(data_dir, archive_path)?;
    let backup_key = Zeroizing::new(secure_file::read_private_key(backup_key_path)?);
    // The snapshot keeps the live database's SQLCipher key: the pool below
    // was opened with this configured key.
    let database_key = DatabaseKey::configured(config)?;
    let db_path = data_dir.join("atermius.db");
    if !fs::symlink_metadata(&db_path)
        .map(|metadata| metadata.file_type().is_file())
        .unwrap_or(false)
    {
        return Err(ApiError::internal(
            "the configured instance database is missing or is not a regular file",
        ));
    }

    let snapshot_dir = create_private_temp_dir(data_dir, BACKUP_SNAPSHOT_DIR_PREFIX)?;
    let snapshot = snapshot_dir.0.join("database.sqlite");
    let snapshot_name = snapshot.to_string_lossy().to_string();
    {
        // VACUUM INTO reads one SQLite snapshot. In WAL mode it includes all
        // committed WAL pages and does not copy a live .db file out of band.
        // Under SQLCipher the output is encrypted with the connection's key
        // (pinned by database::tests), so no plaintext snapshot is written.
        let mut connection = pool.acquire().await.map_err(ApiError::internal)?;
        sqlx::query("VACUUM INTO ?")
            .bind(snapshot_name)
            .execute(&mut *connection)
            .await
            .map_err(ApiError::internal)?;
    }
    set_private_file_mode(&snapshot).map_err(ApiError::internal)?;
    if database_key.is_some()
        && database::detect_database_file(&snapshot)? != DatabaseFileFormat::Encrypted
    {
        return Err(ApiError::internal(
            "encrypted instance produced a plaintext backup snapshot",
        ));
    }
    object_store.validate_catalogue(pool).await?;
    object_store
        .hydrate_for_backup(&sqlite_url(&snapshot), database_key.as_ref())
        .await?;
    validate_sqlite_file(&snapshot, database_key.as_ref()).await?;

    let signing_key = Zeroizing::new(secure_file::read_private_key(
        &data_dir.join("instance-ed25519.key"),
    )?);
    write_private_file(&snapshot_dir.0.join("instance-ed25519.key"), &*signing_key)?;
    let auth_rate_key = Zeroizing::new(secure_file::read_private_key(
        &data_dir.join("auth-rate-limit.key"),
    )?);
    write_private_file(&snapshot_dir.0.join("auth-rate-limit.key"), &*auth_rate_key)?;

    let migration_version: Option<i64> =
        sqlx::query_scalar("SELECT MAX(version) FROM _sqlx_migrations WHERE success=1")
            .fetch_one(pool)
            .await
            .map_err(ApiError::internal)?;
    let migration_version = migration_version
        .ok_or_else(|| ApiError::internal("instance migration version is missing"))?;

    let mut source_files = ALLOWED_FILES
        .iter()
        .map(|name| SourceFile {
            name: (*name).to_owned(),
            path: snapshot_dir.0.join(name),
            memory: None,
        })
        .collect::<Vec<_>>();
    if let Some(database_key) = database_key.as_ref() {
        // The archive stays self-contained: its encrypted payload carries the
        // snapshot's key, which is never written to the data directory.
        source_files.push(SourceFile {
            name: DATABASE_KEY_ARCHIVE_FILE.to_owned(),
            path: PathBuf::new(),
            memory: Some(Zeroizing::new(database_key.as_bytes().to_vec())),
        });
        source_files.sort_by(|left, right| left.name.cmp(&right.name));
    }
    let mut manifest = build_manifest(&source_files, migration_version, config)?;
    manifest.database_encryption = database_key
        .as_ref()
        .map(|_| database::SQLCIPHER_RAW_KEY_SCHEME.to_owned());
    let (output, mut archive_file) = create_private_archive_temp(archive_path)?;
    write_encrypted_archive(&mut archive_file, &backup_key, &manifest, &source_files)
        .map_err(ApiError::internal)?;
    archive_file.sync_all().map_err(ApiError::internal)?;
    drop(archive_file);
    fs::hard_link(&output.0, archive_path).map_err(ApiError::internal)?;
    drop(output);
    sync_parent(archive_path).map_err(ApiError::internal)?;
    let archive_bytes = fs::metadata(archive_path)
        .map_err(ApiError::internal)?
        .len();
    if archive_bytes == 0 || archive_bytes > MAX_BACKUP_ARCHIVE_BYTES {
        return Err(ApiError::internal(
            "generated backup archive size is invalid",
        ));
    }
    let (_, archive_sha256) = open_and_hash_generated_archive(archive_path)?;
    Ok(BackupSummary {
        migration_version,
        archive_bytes,
        archive_sha256,
    })
}

/// An archive's database must match its manifest: SQLCipher archives carry
/// an encrypted snapshot, legacy archives a plaintext one.
pub(super) fn validate_archived_database_format(
    database_path: &Path,
    archived_database_key: Option<&DatabaseKey>,
) -> Result<(), ApiError> {
    let format = database::detect_database_file(database_path)?;
    let expected = if archived_database_key.is_some() {
        DatabaseFileFormat::Encrypted
    } else {
        DatabaseFileFormat::Plaintext
    };
    if format != expected {
        return Err(ApiError::bad_request(
            "BACKUP_DATABASE_INVALID",
            "backup database encryption does not match its manifest",
        ));
    }
    Ok(())
}

pub(super) async fn open_immutable_read_only_database(
    path: &Path,
    key: Option<&DatabaseKey>,
) -> Result<SqlitePool, ApiError> {
    let options = database::sqlite_file_options(path, key)
        .read_only(true)
        .immutable(true)
        .foreign_keys(true);
    database::connect_keyed_pool(options, key, 1).await
}

pub(super) async fn sqlite_instance_generation(
    path: &Path,
    key: Option<&DatabaseKey>,
) -> Result<String, ApiError> {
    let pool = open_immutable_read_only_database(path, key).await?;
    let result = sqlx::query_scalar("SELECT generation FROM instance_meta WHERE id=1")
        .fetch_one(&pool)
        .await
        .map_err(ApiError::internal);
    pool.close().await;
    result
}

/// Name prefix (after the leading dot) of the private snapshot directory a
/// SQLite backup creates inside the data directory.
const BACKUP_SNAPSHOT_DIR_PREFIX: &str = "backup-snapshot";

/// Removes `.backup-snapshot-*` entries left in the data directory by a
/// backup process that was killed before its cleanup ran. Such a directory
/// can hold a complete database snapshot (plaintext if the backup ran before
/// encryption at rest was enabled) and copies of the instance keys.
///
/// Callers must hold the runtime lock and the maintenance lock: online
/// backups run only inside the server process (runtime lock) and the operator
/// backup command holds the maintenance lock, so no running backup can own
/// one of these entries. Returns how many entries were removed.
pub(crate) fn remove_stale_backup_snapshots(data_dir: &Path) -> Result<usize, ApiError> {
    let prefix = format!(".{BACKUP_SNAPSHOT_DIR_PREFIX}-");
    let mut removed = 0;
    for entry in fs::read_dir(data_dir).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if !name.starts_with(&prefix) {
            continue;
        }
        let path = entry.path();
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        if metadata.file_type().is_dir() {
            // `remove_dir_all` never follows symlinks inside the tree.
            fs::remove_dir_all(&path).map_err(ApiError::internal)?;
        } else {
            // Not created by a backup; unlink only the entry itself.
            fs::remove_file(&path).map_err(ApiError::internal)?;
        }
        removed += 1;
    }
    if removed > 0 {
        sync_directory(data_dir).map_err(ApiError::internal)?;
    }
    Ok(removed)
}

pub(super) async fn validate_pool(state: &AppState) -> Result<(), ApiError> {
    let integrity: String = sqlx::query_scalar("PRAGMA integrity_check")
        .fetch_one(&state.db)
        .await
        .map_err(ApiError::internal)?;
    if integrity != "ok" {
        return Err(ApiError::bad_request(
            "BACKUP_DATABASE_INVALID",
            "restored database failed SQLite integrity_check",
        ));
    }
    let foreign_keys = sqlx::query("PRAGMA foreign_key_check")
        .fetch_all(&state.db)
        .await
        .map_err(ApiError::internal)?;
    if !foreign_keys.is_empty() {
        return Err(ApiError::bad_request(
            "BACKUP_FOREIGN_KEY_FAILURE",
            "restored database has foreign-key violations",
        ));
    }
    Ok(())
}

pub(super) async fn validate_sqlite_file(
    path: &Path,
    key: Option<&DatabaseKey>,
) -> Result<(), ApiError> {
    let options = database::sqlite_file_options(path, key)
        .read_only(true)
        .immutable(true)
        .foreign_keys(true)
        .busy_timeout(std::time::Duration::from_secs(5));
    let pool = database::connect_keyed_pool(options, key, 1).await?;
    let result = async {
        let integrity: String = sqlx::query_scalar("PRAGMA integrity_check")
            .fetch_one(&pool)
            .await
            .map_err(ApiError::internal)?;
        if integrity != "ok" {
            return Err(ApiError::bad_request(
                "BACKUP_DATABASE_INVALID",
                "backup database failed SQLite integrity_check",
            ));
        }
        let violations = sqlx::query("PRAGMA foreign_key_check")
            .fetch_all(&pool)
            .await
            .map_err(ApiError::internal)?;
        if !violations.is_empty() {
            return Err(ApiError::bad_request(
                "BACKUP_FOREIGN_KEY_FAILURE",
                "backup database has foreign-key violations",
            ));
        }
        let migration_table: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='_sqlx_migrations'",
        )
        .fetch_one(&pool)
        .await
        .map_err(ApiError::internal)?;
        if migration_table != 1 {
            return Err(ApiError::bad_request(
                "BACKUP_DATABASE_INVALID",
                "backup database has no SQLx migration history",
            ));
        }
        Ok(())
    }
    .await;
    pool.close().await;
    result
}

pub(super) async fn sqlite_schema_version(
    path: &Path,
    key: Option<&DatabaseKey>,
) -> Result<i64, ApiError> {
    let pool = open_immutable_read_only_database(path, key).await?;
    let version = sqlx::query_scalar("SELECT MAX(version) FROM _sqlx_migrations WHERE success=1")
        .fetch_one(&pool)
        .await
        .map_err(ApiError::internal)?;
    pool.close().await;
    Ok(version)
}

pub(super) fn current_migration_version() -> i64 {
    sqlx::migrate!("./migrations")
        .iter()
        .map(|migration| migration.version)
        .max()
        .unwrap_or(0)
}

pub(super) fn sqlite_url(path: &Path) -> String {
    format!("sqlite://{}?mode=rwc", path.display())
}

pub(super) fn remove_sqlite_sidecars(path: &Path) -> io::Result<()> {
    let path = path.as_os_str().to_string_lossy();
    for suffix in ["-wal", "-shm"] {
        match fs::remove_file(format!("{path}{suffix}")) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
    }
    Ok(())
}
