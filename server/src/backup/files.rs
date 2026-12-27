//! Private file handles, temporary paths, hashing and no-replace publication.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
};

use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::ApiError;

use super::{CHUNK_BYTES, MAX_FILE_BYTES, invalid_data};

pub(super) struct TempDirectory(pub(super) PathBuf);

impl Drop for TempDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

pub(super) struct TempFile(pub(super) PathBuf);

impl Drop for TempFile {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

pub(super) fn is_sha256_hex(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
}

pub(super) fn validate_private_restore_file_metadata(
    metadata: &fs::Metadata,
) -> Result<(), ApiError> {
    if !metadata.file_type().is_file() {
        return Err(ApiError::internal("restore stage file is unsafe"));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        if metadata.uid() != unsafe { libc::geteuid() }
            || metadata.permissions().mode() & 0o7777 != 0o600
            || metadata.nlink() != 1
        {
            return Err(ApiError::internal("restore stage file is unsafe"));
        }
    }
    Ok(())
}

pub(crate) fn open_and_hash_generated_archive(path: &Path) -> Result<(File, String), ApiError> {
    let path_metadata = fs::symlink_metadata(path).map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&path_metadata)?;
    let file = open_private_archive(path).map_err(ApiError::internal)?;
    let opened_metadata = file.metadata().map_err(ApiError::internal)?;
    validate_private_restore_file_metadata(&opened_metadata)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if path_metadata.dev() != opened_metadata.dev()
            || path_metadata.ino() != opened_metadata.ino()
        {
            return Err(ApiError::internal("backup archive changed while opening"));
        }
    }
    let mut file = file;
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let read = file.read(&mut buffer).map_err(ApiError::internal)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    file.seek(SeekFrom::Start(0)).map_err(ApiError::internal)?;
    Ok((file, hex::encode(hasher.finalize())))
}

pub(super) fn open_private_archive(path: &Path) -> io::Result<File> {
    open_regular_file(path, true)
}

pub(super) fn open_regular_file(path: &Path, require_private: bool) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        // Do not let a FIFO supplied as the archive path block the operator
        // CLI before the post-open regular-file check can reject it.
        options.custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK);
    }
    let file = options.open(path)?;
    let metadata = file.metadata()?;
    if !metadata.file_type().is_file() {
        return Err(invalid_data("backup input must be a regular file"));
    }
    #[cfg(unix)]
    if require_private {
        use std::os::unix::fs::PermissionsExt;
        if metadata.permissions().mode() & 0o077 != 0 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "backup archive must have owner-only permissions",
            ));
        }
    }
    Ok(file)
}

pub(super) fn create_private_file(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true).write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    }
    let file = options.open(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(fs::Permissions::from_mode(0o600))?;
    }
    Ok(file)
}

pub(super) fn write_private_file(path: &Path, bytes: &[u8]) -> Result<(), ApiError> {
    let mut file = create_private_file(path).map_err(ApiError::internal)?;
    file.write_all(bytes).map_err(ApiError::internal)?;
    file.sync_all().map_err(ApiError::internal)?;
    Ok(())
}

pub(super) fn create_private_dir(path: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        let mut builder = fs::DirBuilder::new();
        builder.mode(0o700).create(path)?;
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o700))
    }
    #[cfg(not(unix))]
    {
        fs::create_dir(path)
    }
}

pub(super) fn create_private_temp_dir(
    parent: &Path,
    prefix: &str,
) -> Result<TempDirectory, ApiError> {
    for _ in 0..4 {
        let path = parent.join(format!(".{prefix}-{}", Uuid::new_v4()));
        match create_private_dir(&path) {
            Ok(()) => return Ok(TempDirectory(path)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(ApiError::internal(error)),
        }
    }
    Err(ApiError::internal(
        "could not allocate private backup staging directory",
    ))
}

/// Prevent recovery material from being stored under the instance volume.
/// Canonicalizing the existing parent closes relative-path and parent-symlink
/// escapes while leaving the final archive path free for atomic no-replace.
pub(super) fn ensure_path_outside_data_dir(data_dir: &Path, path: &Path) -> Result<(), ApiError> {
    let canonical_data_dir = fs::canonicalize(data_dir).map_err(ApiError::internal)?;
    let file_name = path
        .file_name()
        .ok_or_else(|| ApiError::bad_request("INVALID_BACKUP_PATH", "backup path is invalid"))?;
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let canonical_parent = fs::canonicalize(parent).map_err(ApiError::internal)?;
    let resolved = canonical_parent.join(file_name);
    if resolved.starts_with(&canonical_data_dir) {
        return Err(ApiError::bad_request(
            "INVALID_BACKUP_PATH",
            "backup key and archive paths must be outside the instance data directory",
        ));
    }
    Ok(())
}

pub(super) fn create_private_archive_temp(
    archive_path: &Path,
) -> Result<(TempFile, File), ApiError> {
    let parent = archive_path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    for _ in 0..4 {
        let name = archive_path
            .file_name()
            .and_then(|name| name.to_str())
            .ok_or_else(|| {
                ApiError::bad_request("INVALID_BACKUP_PATH", "archive path is invalid")
            })?;
        let temp = parent.join(format!(".{name}.{}.tmp", Uuid::new_v4()));
        match create_private_file(&temp) {
            Ok(file) => return Ok((TempFile(temp), file)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(ApiError::internal(error)),
        }
    }
    Err(ApiError::internal(
        "could not allocate backup archive staging file",
    ))
}

pub(super) fn set_private_file_mode(path: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o600))
    }
    #[cfg(not(unix))]
    {
        let _ = path;
        Ok(())
    }
}

pub(super) fn sync_parent(path: &Path) -> io::Result<()> {
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    File::open(parent)?.sync_all()
}

pub(super) fn sync_directory(path: &Path) -> io::Result<()> {
    File::open(path)?.sync_all()
}

pub(super) fn prepare_new_target_path(target: &Path, source: &Path) -> Result<PathBuf, ApiError> {
    let Some(file_name) = target.file_name() else {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_PATH",
            "restore destination must name a new data directory",
        ));
    };
    if file_name == "." || file_name == ".." {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_PATH",
            "restore destination must name a new data directory",
        ));
    }
    let parent = target
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    // Requiring an existing destination parent avoids creating any path under
    // the active data directory before containment checks have run.
    let parent = fs::canonicalize(parent).map_err(ApiError::internal)?;
    let target = parent.join(file_name);
    match fs::symlink_metadata(&target) {
        Ok(_) => {
            return Err(ApiError::conflict(
                "RESTORE_TARGET_EXISTS",
                "restore destination must not already exist",
            ));
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(ApiError::internal(error)),
    }
    if target.starts_with(source) {
        return Err(ApiError::bad_request(
            "INVALID_RESTORE_PATH",
            "restore destination must be outside the active data directory",
        ));
    }
    validate_restore_target_parent(&parent)?;
    Ok(target)
}

/// The restore stage is created next to the requested destination before an
/// atomic no-replace publish. Reject writable ancestors that would let a
/// different local user replace the stage or destination path. Sticky shared
/// directories such as `/tmp` remain usable because their owners cannot rename
/// entries belonging to another UID.
fn validate_restore_target_parent(parent: &Path) -> Result<(), ApiError> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;

        let mut ancestor = Some(parent);
        while let Some(directory) = ancestor {
            let metadata = fs::metadata(directory).map_err(ApiError::internal)?;
            if !metadata.is_dir() {
                return Err(ApiError::bad_request(
                    "INVALID_RESTORE_PATH",
                    "restore destination parent must be a directory",
                ));
            }
            let mode = metadata.permissions().mode();
            if mode & 0o022 != 0 && mode & 0o1000 == 0 {
                return Err(ApiError::bad_request(
                    "UNSAFE_RESTORE_PARENT",
                    "restore destination parent has a group/world-writable non-sticky ancestor",
                ));
            }
            ancestor = directory.parent();
        }
    }
    Ok(())
}

pub(super) fn publish_directory_noreplace(source: &Path, target: &Path) -> io::Result<()> {
    #[cfg(target_os = "linux")]
    {
        use std::{ffi::CString, os::unix::ffi::OsStrExt};
        let source = CString::new(source.as_os_str().as_bytes())
            .map_err(|_| invalid_data("staging path contains a NUL byte"))?;
        let target = CString::new(target.as_os_str().as_bytes())
            .map_err(|_| invalid_data("restore path contains a NUL byte"))?;
        // SAFETY: both strings are NUL-terminated and AT_FDCWD asks the kernel
        // to resolve them from the process working directory.
        let result = unsafe {
            libc::renameat2(
                libc::AT_FDCWD,
                source.as_ptr(),
                libc::AT_FDCWD,
                target.as_ptr(),
                libc::RENAME_NOREPLACE,
            )
        };
        if result == 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        if target.exists() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "restore destination already exists",
            ));
        }
        fs::rename(source, target)
    }
}

pub(super) fn publish_admin_restore_noreplace(source: &Path, target: &Path) -> io::Result<()> {
    #[cfg(target_os = "linux")]
    {
        publish_directory_noreplace(source, target)
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = (source, target);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "online restore staging requires an atomic no-replace directory rename",
        ))
    }
}

pub(super) fn hash_file(path: &Path) -> io::Result<(u64, String)> {
    let mut input = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut size = 0_u64;
    let mut buffer = vec![0_u8; CHUNK_BYTES];
    loop {
        let read = input.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        size = size
            .checked_add(read as u64)
            .ok_or_else(|| invalid_data("backup file size overflow"))?;
        if size > MAX_FILE_BYTES {
            return Err(invalid_data("backup file exceeds the size limit"));
        }
        hasher.update(&buffer[..read]);
    }
    Ok((size, hex::encode(hasher.finalize())))
}
