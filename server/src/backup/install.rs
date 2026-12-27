//! Install a completed SQLite restore stage while keeping the source volume read-only.

use std::{
    fs::{self, File, OpenOptions},
    io,
    path::{Path, PathBuf},
};

use sqlx::Row;
use zeroize::Zeroizing;

use crate::{
    ApiError, Config,
    database::{self, DatabaseKey},
    secure_file,
};

use super::catalog::is_canonical_uuid;
use super::configured_backup_paths;
use super::files::{
    create_private_file, create_private_temp_dir, ensure_path_outside_data_dir, is_sha256_hex,
    open_regular_file, prepare_new_target_path, publish_admin_restore_noreplace, sync_directory,
    validate_private_restore_file_metadata,
};
use super::policy::runtime_policy_sha256;
use super::sqlite::{
    current_migration_version, open_immutable_read_only_database, sqlite_instance_generation,
    sqlite_schema_version, validate_sqlite_file,
};
use super::stage_files::{
    ensure_restore_staging_dir_if_present, validate_private_directory_metadata,
    validate_private_restore_database,
};
use super::stage_store::{
    RESTORE_STAGE_DATA_FILES, RESTORE_STAGE_RECEIPT_FILE, read_restore_stage_receipt,
};

/// Installs a completed Web-created restore stage into a new, offline data
/// directory. The active data directory is opened only read-only (including
/// its pre-existing runtime lock) and is never migrated or rewritten.
pub async fn install_configured_admin_restore_stage(
    config: Config,
    job_id: &str,
    target_data_dir: &Path,
) -> Result<String, ApiError> {
    if !cfg!(target_os = "linux") {
        return Err(ApiError::bad_request(
            "RESTORE_INSTALL_UNSUPPORTED",
            "restore stage installation requires Linux no-replace directory publication",
        ));
    }
    if !is_canonical_uuid(job_id) {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_JOB_ID",
            "restore job ID must be a canonical lowercase UUID",
        ));
    }

    secure_file::secure_existing_data_dir(&config.data_dir)?;
    let source_dir = fs::canonicalize(&config.data_dir).map_err(ApiError::internal)?;
    let _runtime_lock = acquire_existing_runtime_lock_read_only(&source_dir)?;
    // The active database, the Web-prepared stage, and the installed target
    // all use the deployment's configured database key.
    let database_key = DatabaseKey::configured(&config)?;
    reject_uncheckpointed_source_sidecars(&source_dir)?;
    let source_database = source_dir.join("atermius.db");
    validate_source_database_metadata(&source_database)?;
    // Classify the source file before SQLite opens it, so a key/format
    // mismatch reports DATABASE_KEY_REQUIRED / DATABASE_NOT_ENCRYPTED (the
    // same decision table as startup) instead of an opaque read failure.
    database::startup_database_encryption(
        database::detect_database_file(&source_database)?,
        database_key.as_ref(),
    )?;

    let settings = configured_backup_paths(&config)?;
    let staging_dir =
        ensure_restore_staging_dir_if_present(&settings.archive_dir)?.ok_or_else(|| {
            ApiError::conflict("RESTORE_STAGE_UNAVAILABLE", "restore stage is unavailable")
        })?;
    let stage_dir = staging_dir.join(format!("atermius-restore-{job_id}"));
    ensure_path_outside_data_dir(&source_dir, &stage_dir)?;

    // The source-volume database is inspected through SQLite's immutable,
    // read-only mode. Its sidecars are checked above so this view cannot omit
    // committed job state held only in a WAL file.
    validate_sqlite_file(&source_database, database_key.as_ref()).await?;
    if sqlite_schema_version(&source_database, database_key.as_ref()).await?
        != current_migration_version()
    {
        return Err(ApiError::conflict(
            "RESTORE_SOURCE_SCHEMA_UNSUPPORTED",
            "the active database schema is not compatible with this installer",
        ));
    }
    let source_pool =
        open_immutable_read_only_database(&source_database, database_key.as_ref()).await?;
    let job = sqlx::query(
        "SELECT j.archive_id,j.archive_source,j.archive_sha256,j.status,j.result_code, \
                s.generation,s.status AS stage_status \
         FROM instance_admin_jobs j \
         JOIN instance_admin_restore_stages s ON s.restore_job_id=j.job_id \
         WHERE j.job_id=? AND j.action='restore'",
    )
    .bind(job_id)
    .fetch_optional(&source_pool)
    .await
    .map_err(ApiError::internal)?;
    source_pool.close().await;
    let Some(job) = job else {
        return Err(ApiError::not_found());
    };
    if job.get::<String, _>("status") != "succeeded"
        || job.get::<Option<String>, _>("result_code").as_deref() != Some("completed")
        || job.get::<String, _>("stage_status") != "ready"
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_NOT_READY",
            "only a completed, ready restore stage can be installed",
        ));
    }
    let archive_id = job
        .get::<Option<String>, _>("archive_id")
        .ok_or_else(|| ApiError::internal("completed restore job has no archive ID"))?;
    let archive_source: String = job.get("archive_source");
    if !matches!(archive_source.as_str(), "local" | "replica") {
        return Err(ApiError::internal("restore job source is invalid"));
    }
    let archive_sha256 = job
        .get::<Option<String>, _>("archive_sha256")
        .ok_or_else(|| ApiError::internal("completed restore job has no archive digest"))?;
    let generation: String = job.get("generation");
    if !is_canonical_uuid(&archive_id)
        || !is_sha256_hex(&archive_sha256)
        || !is_canonical_uuid(&generation)
    {
        return Err(ApiError::internal("restore job binding is invalid"));
    }

    let policy_sha256 = runtime_policy_sha256(&config)?;
    validate_admin_restore_stage_for_install(
        &stage_dir,
        job_id,
        &archive_id,
        &archive_source,
        &archive_sha256,
        &generation,
        &policy_sha256,
        database_key.as_ref(),
    )
    .await?;

    let target = prepare_new_target_path(target_data_dir, &source_dir)?;
    let archive_dir = fs::canonicalize(&settings.archive_dir).map_err(ApiError::internal)?;
    if target.starts_with(&archive_dir) || archive_dir.starts_with(&target) {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_PATH",
            "restore destination must be separate from the backup volume",
        ));
    }
    let parent = target.parent().ok_or_else(|| {
        ApiError::bad_request("INVALID_RESTORE_PATH", "restore destination is invalid")
    })?;
    let temporary = create_private_temp_dir(parent, "atermius-restore-install")?;

    for name in RESTORE_STAGE_DATA_FILES {
        copy_private_restore_stage_file(&stage_dir.join(name), &temporary.0.join(name))?;
    }
    sync_directory(&temporary.0).map_err(ApiError::internal)?;
    validate_installed_restore_payload(&temporary.0, &generation, database_key.as_ref()).await?;

    // No-replace publication is the commit point. The temporary directory is
    // on the target volume, so publication does not cross filesystem/device
    // boundaries. Errors before this point remove only the new-volume temp.
    publish_admin_restore_noreplace(&temporary.0, &target).map_err(ApiError::internal)?;
    std::mem::forget(temporary);
    map_published_parent_sync(sync_directory(parent))?;
    Ok(generation)
}

pub(super) fn map_published_parent_sync(sync_result: io::Result<()>) -> Result<(), ApiError> {
    sync_result.map_err(|_| {
        ApiError::conflict(
            "RESTORE_PUBLISHED_DURABILITY_UNCERTAIN",
            "the restore target was published, but durability sync is uncertain; inspect the target before retrying",
        )
    })
}

fn acquire_existing_runtime_lock_read_only(data_dir: &Path) -> Result<File, ApiError> {
    let path = data_dir.join("server.lock");
    let before = fs::symlink_metadata(&path).map_err(|_| {
        ApiError::conflict(
            "SERVER_LOCK_UNAVAILABLE",
            "an existing server lock is required; the source volume was not changed",
        )
    })?;
    validate_private_restore_file_metadata(&before)?;
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK);
    }
    let file = options.open(&path).map_err(ApiError::internal)?;
    let opened = file.metadata().map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&opened)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if before.dev() != opened.dev() || before.ino() != opened.ino() {
            return Err(ApiError::conflict(
                "SERVER_LOCK_UNAVAILABLE",
                "the server lock changed while opening the source volume",
            ));
        }
    }
    file.try_lock().map_err(|_| {
        ApiError::conflict(
            "SERVER_RUNNING",
            "the source data directory is locked by a running server process",
        )
    })?;
    Ok(file)
}

fn reject_uncheckpointed_source_sidecars(data_dir: &Path) -> Result<(), ApiError> {
    let database = data_dir.join("atermius.db");
    for suffix in ["-wal", "-shm", "-journal"] {
        let path = PathBuf::from(format!("{}{suffix}", database.display()));
        match fs::symlink_metadata(&path) {
            Ok(_) => {
                return Err(ApiError::conflict(
                    "RESTORE_SOURCE_NOT_QUIESCENT",
                    "the source database still has a SQLite WAL, SHM, or rollback-journal sidecar; checkpoint and fully close it before installation",
                ));
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(ApiError::internal(error)),
        }
    }
    Ok(())
}

fn validate_source_database_metadata(path: &Path) -> Result<(), ApiError> {
    let metadata = fs::symlink_metadata(path).map_err(ApiError::internal)?;
    if !metadata.file_type().is_file() {
        return Err(ApiError::internal("source database is not a regular file"));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.uid() != unsafe { libc::geteuid() } || metadata.nlink() != 1 {
            return Err(ApiError::internal("source database file is unsafe"));
        }
    }
    Ok(())
}

async fn validate_admin_restore_stage_for_install(
    stage_dir: &Path,
    job_id: &str,
    archive_id: &str,
    archive_source: &str,
    archive_sha256: &str,
    expected_generation: &str,
    expected_policy_sha256: &str,
    database_key: Option<&DatabaseKey>,
) -> Result<(), ApiError> {
    let metadata = fs::symlink_metadata(stage_dir).map_err(ApiError::internal)?;
    validate_private_directory_metadata(&metadata)?;
    let mut actual = fs::read_dir(stage_dir)
        .map_err(ApiError::internal)?
        .map(|entry| {
            entry
                .map_err(ApiError::internal)?
                .file_name()
                .into_string()
                .map_err(|_| {
                    ApiError::conflict(
                        "RESTORE_STAGE_UNAVAILABLE",
                        "restore stage contains an unknown file",
                    )
                })
        })
        .collect::<Result<Vec<_>, ApiError>>()?;
    let mut expected = RESTORE_STAGE_DATA_FILES
        .into_iter()
        .map(str::to_owned)
        .collect::<Vec<_>>();
    expected.push(RESTORE_STAGE_RECEIPT_FILE.to_owned());
    actual.sort();
    expected.sort();
    if actual != expected {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "restore stage contains missing or unknown files, including SQLite sidecars",
        ));
    }

    let receipt = read_restore_stage_receipt(stage_dir)?;
    if receipt.job_id != job_id
        || receipt.archive_id != archive_id
        || receipt.archive_source != archive_source
        || receipt.archive_sha256 != archive_sha256
        || receipt.generation != expected_generation
    {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "restore stage receipt does not match its durable restore job",
        ));
    }
    let Some(receipt_policy_sha256) = receipt.runtime_policy_sha256.as_deref() else {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_POLICY_UNVERIFIABLE",
            "this stage predates runtime-policy binding; prepare a new restore stage",
        ));
    };
    if receipt_policy_sha256 != expected_policy_sha256 {
        return Err(ApiError::conflict(
            "RUNTIME_POLICY_DRIFT",
            "the current runtime policy differs from the policy used to prepare this stage",
        ));
    }

    for name in RESTORE_STAGE_DATA_FILES {
        let path = stage_dir.join(name);
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        validate_private_restore_file_metadata(&metadata)?;
        if name != "atermius.db" {
            let _key = Zeroizing::new(secure_file::read_private_key(&path)?);
        }
    }
    let database = stage_dir.join("atermius.db");
    validate_private_restore_database(&database)?;
    validate_sqlite_file(&database, database_key).await?;
    if sqlite_schema_version(&database, database_key).await? != current_migration_version() {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_SCHEMA_UNSUPPORTED",
            "restore stage schema differs from the installer schema; prepare a new stage",
        ));
    }
    if sqlite_instance_generation(&database, database_key).await? != expected_generation {
        return Err(ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "restore stage generation does not match its receipt",
        ));
    }
    Ok(())
}

fn copy_private_restore_stage_file(source: &Path, target: &Path) -> Result<(), ApiError> {
    let metadata = fs::symlink_metadata(source).map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&metadata)?;
    let mut input = open_regular_file(source, true).map_err(ApiError::internal)?;
    let opened_metadata = input.metadata().map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&opened_metadata)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.dev() != opened_metadata.dev() || metadata.ino() != opened_metadata.ino() {
            return Err(ApiError::conflict(
                "RESTORE_STAGE_UNAVAILABLE",
                "restore stage changed while opening a file",
            ));
        }
    }
    let mut output = create_private_file(target).map_err(ApiError::internal)?;
    io::copy(&mut input, &mut output).map_err(ApiError::internal)?;
    output.sync_all().map_err(ApiError::internal)?;
    Ok(())
}

pub(super) async fn validate_installed_restore_payload(
    target_dir: &Path,
    expected_generation: &str,
    database_key: Option<&DatabaseKey>,
) -> Result<(), ApiError> {
    validate_private_directory_metadata(
        &fs::symlink_metadata(target_dir).map_err(ApiError::internal)?,
    )?;
    let mut actual = fs::read_dir(target_dir)
        .map_err(ApiError::internal)?
        .map(|entry| {
            entry
                .map_err(ApiError::internal)?
                .file_name()
                .into_string()
                .map_err(|_| ApiError::internal("installed restore contains an unknown file"))
        })
        .collect::<Result<Vec<_>, ApiError>>()?;
    let mut expected = RESTORE_STAGE_DATA_FILES
        .into_iter()
        .map(str::to_owned)
        .collect::<Vec<_>>();
    actual.sort();
    expected.sort();
    if actual != expected {
        return Err(ApiError::internal("installed restore file set is invalid"));
    }
    for name in RESTORE_STAGE_DATA_FILES {
        let path = target_dir.join(name);
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        validate_private_restore_file_metadata(&metadata)?;
        if name != "atermius.db" {
            let _key = Zeroizing::new(secure_file::read_private_key(&path)?);
        }
    }
    let database = target_dir.join("atermius.db");
    validate_sqlite_file(&database, database_key).await?;
    if sqlite_schema_version(&database, database_key).await? != current_migration_version()
        || sqlite_instance_generation(&database, database_key).await? != expected_generation
    {
        return Err(ApiError::internal(
            "installed restore database does not match its stage",
        ));
    }
    Ok(())
}
