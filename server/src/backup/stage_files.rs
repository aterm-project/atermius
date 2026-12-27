//! Private staging paths, offline stage locks and cleanup of interrupted restores.

use std::{
    fs::{self, File},
    io,
    path::{Path, PathBuf},
};

use uuid::Uuid;

use crate::ApiError;

use super::catalog::is_canonical_uuid;
use super::files::{create_private_dir, sync_directory, validate_private_restore_file_metadata};

/// Prefix and suffix of the private stage an offline `restore` extracts an
/// archive into, next to the new target directory.
const OFFLINE_RESTORE_STAGE_PREFIX: &str = ".atermius-restore-";
const OFFLINE_RESTORE_STAGE_SUFFIX: &str = ".staging";

pub(super) fn offline_restore_stage_name(id: Uuid) -> String {
    format!("{OFFLINE_RESTORE_STAGE_PREFIX}{id}{OFFLINE_RESTORE_STAGE_SUFFIX}")
}

fn is_offline_restore_stage_name(name: &str) -> bool {
    name.strip_prefix(OFFLINE_RESTORE_STAGE_PREFIX)
        .and_then(|rest| rest.strip_suffix(OFFLINE_RESTORE_STAGE_SUFFIX))
        .is_some_and(is_canonical_uuid)
}

/// Takes an exclusive advisory lock on a restore stage directory for the
/// lifetime of the returned handle.
pub(super) fn lock_offline_restore_stage(stage: &Path) -> Result<File, ApiError> {
    let handle = File::open(stage).map_err(ApiError::internal)?;
    handle
        .try_lock()
        .map_err(|_| ApiError::internal("restore stage is locked by another process"))?;
    Ok(handle)
}

/// Removes `.atermius-restore-<uuid>.staging` directories that an offline
/// `restore` killed before publishing (kill, OOM, power loss) left next to
/// its target. Such a stage can hold a complete extracted database, and for
/// a legacy plaintext archive restored into an encrypted target it is
/// plaintext until the stage was re-encrypted.
///
/// Only private directories owned by this service user are removed (what
/// `restore` creates), and only when their stage lock is free: a stage of a
/// restore that is still running in another process is locked and kept.
/// Returns how many stages were removed.
pub(crate) fn remove_stale_offline_restore_stages(parent: &Path) -> Result<usize, ApiError> {
    let mut removed = 0;
    for entry in fs::read_dir(parent).map_err(ApiError::internal)? {
        let entry = entry.map_err(ApiError::internal)?;
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if !is_offline_restore_stage_name(&name) {
            continue;
        }
        let path = entry.path();
        let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
        if !metadata.file_type().is_dir() {
            continue;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::{MetadataExt, PermissionsExt};
            if metadata.uid() != unsafe { libc::geteuid() }
                || metadata.permissions().mode() & 0o077 != 0
            {
                continue;
            }
        }
        let Ok(lock) = lock_offline_restore_stage(&path) else {
            continue;
        };
        // `remove_dir_all` never follows symlinks inside the tree.
        fs::remove_dir_all(&path).map_err(ApiError::internal)?;
        drop(lock);
        removed += 1;
    }
    if removed > 0 {
        sync_directory(parent).map_err(ApiError::internal)?;
    }
    Ok(removed)
}

pub(super) fn ensure_restore_staging_dir(archive_dir: &Path) -> Result<PathBuf, ApiError> {
    let path = archive_dir.join("restore-staging");
    match fs::symlink_metadata(&path) {
        Ok(metadata) => validate_private_directory_metadata(&metadata)?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            create_private_dir(&path).map_err(ApiError::internal)?;
            let metadata = fs::symlink_metadata(&path).map_err(ApiError::internal)?;
            validate_private_directory_metadata(&metadata)?;
            sync_directory(archive_dir).map_err(ApiError::internal)?;
        }
        Err(error) => return Err(ApiError::internal(error)),
    }
    Ok(path)
}

pub(super) fn ensure_restore_stage_paths_absent(
    target: &Path,
    temporary: &Path,
) -> Result<(), ApiError> {
    for path in [target, temporary] {
        match fs::symlink_metadata(path) {
            Ok(_) => {
                return Err(ApiError::conflict(
                    "RESTORE_STAGE_EXISTS",
                    "the restore staging target already exists",
                ));
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(ApiError::internal(error)),
        }
    }
    Ok(())
}

pub(super) fn ensure_restore_source_path_absent(path: &Path) -> Result<(), ApiError> {
    match fs::symlink_metadata(path) {
        Ok(_) => Err(ApiError::conflict(
            "RESTORE_STAGE_EXISTS",
            "the restore staging target already exists",
        )),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(ApiError::internal(error)),
    }
}

pub(super) fn ensure_restore_staging_dir_if_present(
    archive_dir: &Path,
) -> Result<Option<PathBuf>, ApiError> {
    let path = archive_dir.join("restore-staging");
    match fs::symlink_metadata(&path) {
        Ok(metadata) => {
            validate_private_directory_metadata(&metadata)?;
            Ok(Some(path))
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(ApiError::internal(error)),
    }
}

pub(super) fn validate_private_directory_metadata(metadata: &fs::Metadata) -> Result<(), ApiError> {
    if !metadata.file_type().is_dir() {
        return Err(ApiError::internal("restore staging directory is unsafe"));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        if metadata.uid() != unsafe { libc::geteuid() }
            || metadata.permissions().mode() & 0o7777 != 0o700
        {
            return Err(ApiError::internal("restore staging directory is unsafe"));
        }
    }
    Ok(())
}

pub(super) fn cleanup_exact_restore_temporary(path: &Path) -> Result<(), ApiError> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            validate_private_directory_metadata(&metadata)?;
            fs::remove_dir_all(path).map_err(ApiError::internal)?;
            if let Some(parent) = path.parent() {
                sync_directory(parent).map_err(ApiError::internal)?;
            }
            Ok(())
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(ApiError::internal(error)),
    }
}

pub(super) fn cleanup_exact_restore_source_file(path: &Path) -> Result<(), ApiError> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            validate_private_restore_file_metadata(&metadata)?;
            fs::remove_file(path).map_err(ApiError::internal)?;
            if let Some(parent) = path.parent() {
                sync_directory(parent).map_err(ApiError::internal)?;
            }
            Ok(())
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(ApiError::internal(error)),
    }
}

pub(super) fn remove_private_restore_stage_file(
    path: &Path,
    allow_missing: bool,
) -> Result<(), ApiError> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            validate_private_restore_file_metadata(&metadata)?;
            fs::remove_file(path).map_err(ApiError::internal)
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound && allow_missing => Ok(()),
        Err(error) => Err(ApiError::internal(error)),
    }
}

pub(super) fn validate_private_restore_database(path: &Path) -> Result<(), ApiError> {
    let metadata = fs::symlink_metadata(path).map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&metadata)
}
