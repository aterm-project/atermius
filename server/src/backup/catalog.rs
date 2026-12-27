//! Resolve private backup locations and match generated archives to durable jobs for listing and retention.

use std::{
    collections::{HashMap, HashSet},
    fs::{self, File},
    io,
    path::{Path, PathBuf},
};

use sqlx::Row;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{ApiError, AppState, Config, secure_file};

use super::files::ensure_path_outside_data_dir;

#[derive(Debug, Clone)]
pub(crate) struct ConfiguredBackupPaths {
    pub archive_dir: PathBuf,
    pub key_file: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RestoreArchiveSource {
    pub archive_id: String,
    pub created_at: String,
    pub archive_bytes: u64,
    pub origin: &'static str,
    pub source: &'static str,
}

#[derive(Debug, Clone)]
struct RestoreArchiveCandidate {
    source: RestoreArchiveSource,
    expected_timestamp: Option<String>,
}

/// Resolves and validates the optional operator settings used by the
/// allowlisted backup job. All failures are returned as generic internal
/// errors; API callers map them to one fixed configuration response so paths
/// and filesystem details never cross the network boundary.
pub(crate) fn configured_backup_paths(config: &Config) -> Result<ConfiguredBackupPaths, ApiError> {
    config
        .validated_backup_retention_count()
        .map_err(ApiError::internal)?;
    let archive_dir = config
        .backup_archive_dir
        .as_deref()
        .ok_or_else(|| ApiError::internal("backup is not configured"))?;
    let key_file = config
        .backup_key_file
        .as_deref()
        .ok_or_else(|| ApiError::internal("backup is not configured"))?;

    secure_file::secure_existing_data_dir(&config.data_dir)?;
    let archive_dir = secure_owner_only_archive_dir(&config.data_dir, archive_dir)?;
    ensure_path_outside_data_dir(&config.data_dir, key_file)?;
    let _key = Zeroizing::new(secure_file::read_private_key(key_file)?);

    Ok(ConfiguredBackupPaths {
        archive_dir,
        key_file: key_file.to_path_buf(),
    })
}

pub(super) fn restore_stage_archive_dir(config: &Config) -> Result<PathBuf, ApiError> {
    let archive_dir = config.backup_archive_dir.as_deref().ok_or_else(|| {
        ApiError::conflict(
            "RESTORE_STAGE_UNAVAILABLE",
            "the PostgreSQL restore stage directory is not configured",
        )
    })?;
    secure_owner_only_archive_dir(&config.data_dir, archive_dir)
}

pub(crate) async fn list_server_generated_restore_sources_with_settings(
    state: &crate::AppState,
    settings: &ConfiguredBackupPaths,
) -> Result<Vec<RestoreArchiveSource>, ApiError> {
    let mut sources = resolved_server_generated_restore_sources_with_settings(state, settings)
        .await?
        .into_iter()
        .map(|(source, _)| source)
        .collect::<Vec<_>>();
    sources.extend(crate::backup_replication::list_replica_restore_sources(state).await?);
    sources.sort_by(|left, right| {
        restore_source_epoch(&right.created_at)
            .cmp(&restore_source_epoch(&left.created_at))
            .then_with(|| right.archive_id.cmp(&left.archive_id))
            .then_with(|| left.source.cmp(right.source))
    });
    Ok(sources)
}

pub(crate) async fn server_generated_restore_source_exists(
    state: &crate::AppState,
    archive_id: &str,
    source: crate::backup_replication::ArchiveSource,
    settings: &ConfiguredBackupPaths,
) -> Result<bool, ApiError> {
    match source {
        crate::backup_replication::ArchiveSource::Local => {
            let sources =
                resolved_server_generated_restore_sources_with_settings(state, settings).await?;
            Ok(sources
                .iter()
                .any(|(source, _)| source.archive_id == archive_id))
        }
        crate::backup_replication::ArchiveSource::Replica => Ok(
            crate::backup_replication::settings_configured(&state.config)
                && crate::backup_replication::replica_archive_metadata(state, archive_id)
                    .await?
                    .is_some(),
        ),
    }
}

pub(crate) async fn generated_archive_path_for_id(
    state: &crate::AppState,
    settings: &ConfiguredBackupPaths,
    archive_id: &str,
    origin: &str,
) -> Result<Option<PathBuf>, ApiError> {
    if !is_canonical_uuid(archive_id) || !matches!(origin, "manual" | "scheduled") {
        return Ok(None);
    }
    let sources = if state.pg_sync_only {
        // The replication outbox becomes claimable after the archive is
        // published but just before its parent admin job commits success.
        // Let that internal worker resolve the already-published file during
        // the narrow running-job handoff. User-facing restore catalogs keep
        // their succeeded-only filter below.
        resolved_pg_server_generated_restore_sources_with_active_job(state, settings, true).await?
    } else {
        resolved_server_generated_restore_sources_with_settings(state, settings).await?
    };
    Ok(sources
        .into_iter()
        .find(|(source, _)| source.archive_id == archive_id && source.origin == origin)
        .map(|(_, path)| path))
}

pub(super) async fn resolved_server_generated_restore_sources_with_settings(
    state: &crate::AppState,
    settings: &ConfiguredBackupPaths,
) -> Result<Vec<(RestoreArchiveSource, PathBuf)>, ApiError> {
    if state.pg_sync_only {
        return resolved_pg_server_generated_restore_sources(state, settings).await;
    }
    let mut candidates: HashMap<String, Vec<RestoreArchiveCandidate>> = HashMap::new();

    let manual_rows = sqlx::query(
        "SELECT job_id,COALESCE(finished_at,started_at,requested_at) AS created_at,archive_timestamp \
         FROM instance_admin_jobs WHERE action='backup'",
    )
    .fetch_all(&state.db)
    .await
    .map_err(ApiError::internal)?;
    for row in manual_rows {
        let archive_id: String = row.get("job_id");
        if !is_canonical_uuid(&archive_id) {
            continue;
        }
        candidates
            .entry(archive_id.clone())
            .or_default()
            .push(RestoreArchiveCandidate {
                source: RestoreArchiveSource {
                    archive_id,
                    created_at: row.get("created_at"),
                    archive_bytes: 0,
                    origin: "manual",
                    source: "local",
                },
                expected_timestamp: row.get("archive_timestamp"),
            });
    }

    let scheduled_rows = sqlx::query(
        "SELECT run_id,COALESCE(finished_at,started_at,scheduled_for) AS created_at, \
                scheduled_for,archive_bytes FROM instance_scheduled_backup_runs",
    )
    .fetch_all(&state.db)
    .await
    .map_err(ApiError::internal)?;
    for row in scheduled_rows {
        let archive_id: String = row.get("run_id");
        if !is_canonical_uuid(&archive_id) {
            continue;
        }
        let scheduled_for: i64 = row.get("scheduled_for");
        let expected_timestamp = backup_archive_timestamp(scheduled_for)?;
        let created_at_epoch: i64 = row.get("created_at");
        let created_at = chrono::DateTime::<chrono::Utc>::from_timestamp(created_at_epoch, 0)
            .ok_or_else(|| ApiError::internal("scheduled backup timestamp is invalid"))?
            .to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
        let persisted_bytes: Option<i64> = row.get("archive_bytes");
        candidates
            .entry(archive_id.clone())
            .or_default()
            .push(RestoreArchiveCandidate {
                source: RestoreArchiveSource {
                    archive_id,
                    created_at,
                    archive_bytes: persisted_bytes.unwrap_or_default().max(0) as u64,
                    origin: "scheduled",
                    source: "local",
                },
                expected_timestamp: Some(expected_timestamp),
            });
    }

    let mut matching_names: HashMap<String, Vec<(String, PathBuf, fs::Metadata)>> = HashMap::new();
    for entry in fs::read_dir(&settings.archive_dir).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let Some(file_name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        let Some((timestamp, archive_id)) = server_generated_backup_name(&file_name) else {
            continue;
        };
        if !candidates.contains_key(archive_id) {
            continue;
        }
        let path = entry.path();
        let metadata = match fs::symlink_metadata(&path) {
            Ok(metadata) if metadata.file_type().is_file() => metadata,
            _ => continue,
        };
        if validate_generated_archive_metadata(&metadata).is_err() || metadata.len() == 0 {
            continue;
        }
        matching_names
            .entry(archive_id.to_owned())
            .or_default()
            .push((timestamp.to_owned(), path, metadata));
    }

    let mut resolved = Vec::new();
    for (archive_id, candidates) in candidates {
        // A UUID collision across the two durable tables is ambiguous and is
        // deliberately excluded from the catalog.
        if candidates.len() != 1 {
            continue;
        }
        let candidate = &candidates[0];
        let names = matching_names.remove(&archive_id).unwrap_or_default();
        let name = if let Some(expected) = candidate.expected_timestamp.as_deref() {
            names
                .into_iter()
                .find(|(timestamp, _, _)| timestamp == expected)
        } else if names.len() == 1 {
            names.into_iter().next()
        } else {
            None
        };
        let Some((_, path, metadata)) = name else {
            continue;
        };
        let mut source = candidate.source.clone();
        if source.archive_bytes > 0 && source.archive_bytes != metadata.len() {
            continue;
        }
        source.archive_bytes = metadata.len();
        resolved.push((source, path));
    }
    resolved.sort_by(|left, right| {
        restore_source_epoch(&right.0.created_at)
            .cmp(&restore_source_epoch(&left.0.created_at))
            .then_with(|| right.0.archive_id.cmp(&left.0.archive_id))
    });
    Ok(resolved)
}

pub(super) async fn resolved_pg_server_generated_restore_sources(
    state: &crate::AppState,
    settings: &ConfiguredBackupPaths,
) -> Result<Vec<(RestoreArchiveSource, PathBuf)>, ApiError> {
    resolved_pg_server_generated_restore_sources_with_active_job(state, settings, false).await
}

async fn resolved_pg_server_generated_restore_sources_with_active_job(
    state: &crate::AppState,
    settings: &ConfiguredBackupPaths,
    include_running_job: bool,
) -> Result<Vec<(RestoreArchiveSource, PathBuf)>, ApiError> {
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL backup runtime is unavailable"))?;
    let rows = sqlx::query(
        "SELECT job_id,request_origin,COALESCE(finished_at,started_at,requested_at) AS created_at, \
                archive_timestamp,archive_bytes \
         FROM instance_admin_jobs WHERE action='backup' \
           AND (status='succeeded' OR ($1 AND status='running')) \
           AND archive_timestamp IS NOT NULL ORDER BY requested_at DESC,job_id DESC",
    )
    .bind(include_running_job)
    .fetch_all(pool)
    .await
    .map_err(ApiError::internal)?;
    let mut candidates: HashMap<String, RestoreArchiveCandidate> = HashMap::new();
    for row in rows {
        let archive_id: String = row.get("job_id");
        let request_origin: String = row.get("request_origin");
        let timestamp: Option<String> = row.get("archive_timestamp");
        let persisted_archive_bytes: Option<i64> = row.get("archive_bytes");
        if !is_canonical_uuid(&archive_id) || timestamp.is_none() {
            continue;
        }
        let created_at: chrono::DateTime<chrono::Utc> = row.get("created_at");
        candidates.insert(
            archive_id.clone(),
            RestoreArchiveCandidate {
                source: RestoreArchiveSource {
                    archive_id: archive_id.clone(),
                    created_at: created_at.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                    archive_bytes: persisted_archive_bytes.unwrap_or_default().max(0) as u64,
                    origin: if request_origin == "scheduled" {
                        "scheduled"
                    } else {
                        "manual"
                    },
                    source: "local",
                },
                expected_timestamp: timestamp,
            },
        );
    }

    let mut matches: HashMap<String, Vec<(String, PathBuf, fs::Metadata)>> = HashMap::new();
    for entry in fs::read_dir(&settings.archive_dir).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let Some(file_name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        let Some((timestamp, archive_id)) = server_generated_backup_name(&file_name) else {
            continue;
        };
        if !candidates.contains_key(archive_id) {
            continue;
        }
        let path = entry.path();
        let metadata = match fs::symlink_metadata(&path) {
            Ok(metadata) if metadata.file_type().is_file() => metadata,
            _ => continue,
        };
        if validate_generated_archive_metadata(&metadata).is_err() || metadata.len() == 0 {
            continue;
        }
        matches.entry(archive_id.to_owned()).or_default().push((
            timestamp.to_owned(),
            path,
            metadata,
        ));
    }

    let mut resolved = Vec::new();
    for (archive_id, candidate) in candidates {
        let names = matches.remove(&archive_id).unwrap_or_default();
        let Some((_, path, metadata)) = names.into_iter().find(|(timestamp, _, _)| {
            Some(timestamp.as_str()) == candidate.expected_timestamp.as_deref()
        }) else {
            continue;
        };
        let mut source = candidate.source;
        if source.archive_bytes > 0 && source.archive_bytes != metadata.len() {
            continue;
        }
        source.archive_bytes = metadata.len();
        resolved.push((source, path));
    }
    resolved.sort_by(|left, right| {
        restore_source_epoch(&right.0.created_at)
            .cmp(&restore_source_epoch(&left.0.created_at))
            .then_with(|| right.0.archive_id.cmp(&left.0.archive_id))
    });
    Ok(resolved)
}

pub(super) fn is_canonical_uuid(value: &str) -> bool {
    Uuid::parse_str(value).is_ok_and(|parsed| parsed.to_string() == value)
}

fn restore_source_epoch(value: &str) -> i64 {
    chrono::DateTime::parse_from_rfc3339(value)
        .map(|timestamp| timestamp.timestamp_millis())
        .unwrap_or(i64::MIN)
}

fn backup_archive_timestamp(timestamp: i64) -> Result<String, ApiError> {
    chrono::DateTime::<chrono::Utc>::from_timestamp(timestamp, 0)
        .map(|value| value.format("%Y%m%dT%H%M%S%.3fZ").to_string())
        .ok_or_else(|| ApiError::internal("backup archive timestamp is invalid"))
}

/// Validates an enabled retention policy before the server starts listening.
/// Retention cannot be enabled without the same private archive and key
/// configuration required by server-triggered backups.
pub(crate) fn validate_backup_retention_configuration(config: &Config) -> Result<(), ApiError> {
    let retention_count = config
        .validated_backup_retention_count()
        .map_err(ApiError::internal)?;
    if retention_count.is_some() {
        configured_backup_paths(config)?;
    }
    Ok(())
}

/// Prunes old server-triggered archives. The caller must hold the shared
/// maintenance lock; CLI-created archives are excluded by requiring the
/// archive UUID to match a durable admin-job or scheduled-run row.
pub(crate) async fn prune_configured_admin_backups(
    state: &AppState,
    retention_count: usize,
) -> Result<(), ApiError> {
    if !(1..=crate::MAX_BACKUP_RETENTION_COUNT).contains(&retention_count) {
        return Err(ApiError::internal("backup retention count is invalid"));
    }
    let settings = configured_backup_paths(&state.config)?;
    let job_ids: HashSet<String> = if state.pg_sync_only {
        let pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL backup runtime is unavailable"))?;
        sqlx::query_scalar("SELECT job_id FROM instance_admin_jobs WHERE action='backup'")
            .fetch_all(pool)
            .await
            .map_err(ApiError::internal)?
            .into_iter()
            .collect()
    } else {
        sqlx::query_scalar(
            "SELECT job_id FROM instance_admin_jobs WHERE action='backup' \
             UNION SELECT run_id FROM instance_scheduled_backup_runs \
             UNION SELECT archive_id FROM instance_backup_replications WHERE status!='succeeded'",
        )
        .fetch_all(&state.db)
        .await
        .map_err(ApiError::internal)?
        .into_iter()
        .collect()
    };
    prune_server_generated_backups(&settings.archive_dir, retention_count, &job_ids)?;
    Ok(())
}

fn prune_server_generated_backups(
    archive_dir: &Path,
    retention_count: usize,
    backup_job_ids: &HashSet<String>,
) -> Result<usize, ApiError> {
    if !(1..=crate::MAX_BACKUP_RETENTION_COUNT).contains(&retention_count) {
        return Err(ApiError::internal("backup retention count is invalid"));
    }

    let mut archives = Vec::new();
    for entry in fs::read_dir(archive_dir).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let Some(file_name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        let Some((timestamp, job_id)) = server_generated_backup_name(&file_name) else {
            continue;
        };
        if !backup_job_ids.contains(job_id) {
            continue;
        }

        let path = entry.path();
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        // A matching name is not enough: links and directories are never
        // candidates for deletion, even if an operator created them.
        if !metadata.file_type().is_file() {
            continue;
        }
        validate_generated_archive_metadata(&metadata).map_err(ApiError::internal)?;
        archives.push((timestamp.to_owned(), path));
    }

    // The archive name contains a fixed-width UTC timestamp, so lexical order
    // is chronological and independent of filesystem timestamp precision.
    archives.sort_by(|left, right| {
        right
            .0
            .cmp(&left.0)
            .then_with(|| right.1.file_name().cmp(&left.1.file_name()))
    });
    if archives.len() <= retention_count {
        return Ok(0);
    }

    let mut removed = 0;
    for (_, path) in archives.into_iter().skip(retention_count) {
        // Recheck immediately before unlinking so a replaced path is not
        // treated as the regular archive inspected during enumeration.
        let metadata = match fs::symlink_metadata(&path) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
            Err(error) => return Err(ApiError::internal(error)),
        };
        if !metadata.file_type().is_file() {
            continue;
        }
        validate_generated_archive_metadata(&metadata).map_err(ApiError::internal)?;
        fs::remove_file(&path).map_err(ApiError::internal)?;
        removed += 1;
    }
    if removed > 0 {
        File::open(archive_dir)
            .and_then(|directory| directory.sync_all())
            .map_err(ApiError::internal)?;
    }
    Ok(removed)
}

fn server_generated_backup_name(file_name: &str) -> Option<(&str, &str)> {
    let body = file_name
        .strip_prefix("atermius-backup-")?
        .strip_suffix(".atb")?;
    let (timestamp, job_id) = body.split_once('-')?;
    if timestamp.len() != 20
        || chrono::NaiveDateTime::parse_from_str(timestamp, "%Y%m%dT%H%M%S%.3fZ").is_err()
    {
        return None;
    }
    let parsed_job_id = Uuid::parse_str(job_id).ok()?;
    if parsed_job_id.to_string() != job_id {
        return None;
    }
    Some((timestamp, job_id))
}

/// Returns the size of one exact server-generated PostgreSQL backup, when the
/// private archive directory is still configured and the archive remains a
/// regular owner-only file. Status reads deliberately degrade to an unknown
/// size when the archive was moved or the local node cannot see shared storage.
pub(crate) fn pg_backup_archive_bytes_for_status(
    config: &Config,
    timestamp: &str,
    job_id: &str,
) -> Option<u64> {
    if !is_canonical_uuid(job_id)
        || timestamp.len() != 20
        || chrono::NaiveDateTime::parse_from_str(timestamp, "%Y%m%dT%H%M%S%.3fZ").is_err()
    {
        return None;
    }
    let settings = configured_backup_paths(config).ok()?;
    let file_name = format!("atermius-backup-{timestamp}-{job_id}.atb");
    let (parsed_timestamp, parsed_job_id) = server_generated_backup_name(&file_name)?;
    if parsed_timestamp != timestamp || parsed_job_id != job_id {
        return None;
    }
    let path = settings.archive_dir.join(file_name);
    let metadata = fs::symlink_metadata(path).ok()?;
    if !metadata.file_type().is_file()
        || metadata.len() == 0
        || validate_generated_archive_metadata(&metadata).is_err()
    {
        return None;
    }
    Some(metadata.len())
}

fn validate_generated_archive_metadata(metadata: &fs::Metadata) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        if metadata.uid() != unsafe { libc::geteuid() }
            || metadata.permissions().mode() & 0o7777 != 0o600
            || metadata.nlink() != 1
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "server backup archive metadata is unsafe",
            ));
        }
    }
    Ok(())
}

fn secure_owner_only_archive_dir(data_dir: &Path, archive_dir: &Path) -> Result<PathBuf, ApiError> {
    let metadata = fs::symlink_metadata(archive_dir).map_err(ApiError::internal)?;
    if !metadata.file_type().is_dir() {
        return Err(ApiError::internal(
            "backup archive directory must be a real directory",
        ));
    }
    let canonical = fs::canonicalize(archive_dir).map_err(ApiError::internal)?;
    let canonical_data_dir = fs::canonicalize(data_dir).map_err(ApiError::internal)?;
    if canonical.starts_with(&canonical_data_dir) {
        return Err(ApiError::internal(
            "backup archive directory must be outside instance data",
        ));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        let canonical_metadata = fs::metadata(&canonical).map_err(ApiError::internal)?;
        if canonical_metadata.uid() != unsafe { libc::geteuid() }
            || canonical_metadata.permissions().mode() & 0o7777 != 0o700
        {
            return Err(ApiError::internal(
                "backup archive directory must be owned by the service user with mode 0700",
            ));
        }
        let mut ancestor = canonical.parent();
        while let Some(path) = ancestor {
            let metadata = fs::metadata(path).map_err(ApiError::internal)?;
            let mode = metadata.permissions().mode();
            if mode & 0o022 != 0 && mode & 0o1000 == 0 {
                return Err(ApiError::internal(
                    "backup archive directory has an unsafe writable ancestor",
                ));
            }
            ancestor = path.parent();
        }
    }
    Ok(canonical)
}
