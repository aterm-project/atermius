//! Environment parsing, operator limits and their defaults.

use crate::{auth, relay, sync_policy};
use std::{ffi::OsStr, path::PathBuf};

#[cfg(test)]
mod relay_connection_limit_tests;
#[cfg(test)]
mod tests;

pub(crate) const DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP: i64 = 10_000;
pub(crate) const MAX_ACTIVE_RECOVERY_CHALLENGE_CAP: i64 = 100_000;

/// Instance-wide account and membership ceilings loaded once at startup.
/// Operators can raise the defaults within these hard bounds through the
/// corresponding `ATERMIUS_MAX_*` environment variables.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct VaultLimits {
    pub(crate) max_vaults_per_user: i64,
    pub(crate) max_members_per_vault: i64,
}

impl VaultLimits {
    pub(super) fn from_env() -> Self {
        Self::from_values(
            std::env::var("ATERMIUS_MAX_VAULTS_PER_USER").ok(),
            std::env::var("ATERMIUS_MAX_MEMBERS_PER_VAULT").ok(),
        )
    }

    fn from_values(
        max_vaults_per_user: Option<String>,
        max_members_per_vault: Option<String>,
    ) -> Self {
        Self {
            max_vaults_per_user: bounded_value(max_vaults_per_user, 50, 1, 4096),
            max_members_per_vault: bounded_value(max_members_per_vault, 100, 1, 1000),
        }
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    pub data_dir: PathBuf,
    /// Optional owner-configured destination for encrypted instance backups.
    /// Both backup settings are optional so existing deployments can start;
    /// the allowlisted admin action fails closed until both are valid.
    pub backup_archive_dir: Option<PathBuf>,
    pub backup_key_file: Option<PathBuf>,
    /// Raw optional settings for the server-only S3 backup replica. Raw OS
    /// strings are retained so explicitly empty/non-Unicode values fail
    /// closed during validation instead of silently disabling replication.
    pub backup_replication_env: BackupReplicationEnv,
    /// Optional external 32-byte owner-only key file for TOTP seed encryption.
    pub mfa_encryption_key_file: Option<PathBuf>,
    /// Optional external 32-byte owner-only SQLCipher key for the main
    /// SQLite database (`ATERMIUS_DATABASE_KEY_FILE`). It must live outside
    /// `data_dir`. Unset keeps a plaintext database and is reported to admins.
    pub database_key_file: Option<PathBuf>,
    /// The raw optional value is retained so malformed and non-Unicode values
    /// fail closed instead of silently disabling archive retention.
    pub backup_retention_count: Option<std::ffi::OsString>,
    pub registration_open: bool,
    pub relay_enabled: bool,
    pub guacd_address: Option<String>,
    pub terminal_collaboration_enabled: bool,
    pub relay_max_connections_per_user: usize,
    pub public_origin: Option<String>,
    pub web_dir: Option<PathBuf>,
    pub max_object_bytes: i64,
    pub max_request_bytes: usize,
    pub history_retention_days: i64,
    /// Number of days a tombstoned record may be restored before clients must
    /// create a new record ID. Defaults to the product's 30-day recycle bin.
    pub record_restore_retention_days: i64,
    pub vault_deletion_grace_seconds: i64,
    pub account_deletion_grace_seconds: i64,
    pub audit_retention_days: i64,
    pub object_gc_grace_seconds: i64,
    /// Deployment default for the number of revisions kept per record
    /// (`ATERMIUS_RECORD_HISTORY_LIMIT`). An administrator-selected sync
    /// policy overrides it.
    pub record_history_limit: i64,
    /// Normalized account usernames permitted to view instance administration data.
    pub admin_usernames: Vec<String>,
    pub auth_rate_limits: AuthRateLimits,
}

#[derive(Debug, Clone, Default)]
pub struct BackupReplicationEnv {
    pub bucket: Option<std::ffi::OsString>,
    pub region: Option<std::ffi::OsString>,
    pub credentials_file: Option<std::ffi::OsString>,
    pub endpoint_url: Option<std::ffi::OsString>,
    pub prefix: Option<std::ffi::OsString>,
}

impl BackupReplicationEnv {
    fn from_env() -> Self {
        Self {
            bucket: std::env::var_os("ATERMIUS_BACKUP_S3_BUCKET"),
            region: std::env::var_os("ATERMIUS_BACKUP_S3_REGION"),
            credentials_file: std::env::var_os("ATERMIUS_BACKUP_S3_CREDENTIALS_FILE"),
            endpoint_url: std::env::var_os("ATERMIUS_BACKUP_S3_ENDPOINT_URL"),
            prefix: std::env::var_os("ATERMIUS_BACKUP_S3_PREFIX"),
        }
    }
}

#[derive(Debug, Clone)]
pub struct AuthRateLimits {
    pub window_seconds: i64,
    pub login_user_limit: i64,
    pub login_pair_limit: i64,
    pub login_ip_limit: i64,
    pub prelogin_user_limit: i64,
    pub prelogin_pair_limit: i64,
    pub prelogin_ip_limit: i64,
    pub register_user_limit: i64,
    pub register_pair_limit: i64,
    pub register_ip_limit: i64,
    pub recovery_start_user_limit: i64,
    pub recovery_start_pair_limit: i64,
    pub recovery_start_ip_limit: i64,
    pub recovery_complete_user_limit: i64,
    pub recovery_complete_pair_limit: i64,
    pub recovery_complete_ip_limit: i64,
    pub max_active_recovery_challenges: i64,
}

impl Default for AuthRateLimits {
    fn default() -> Self {
        Self {
            window_seconds: 900,
            login_user_limit: 12,
            login_pair_limit: 8,
            login_ip_limit: 3000,
            prelogin_user_limit: 30,
            prelogin_pair_limit: 20,
            prelogin_ip_limit: 6000,
            register_user_limit: 3,
            register_pair_limit: 3,
            register_ip_limit: 60,
            recovery_start_user_limit: 6,
            recovery_start_pair_limit: 5,
            recovery_start_ip_limit: 300,
            recovery_complete_user_limit: 5,
            recovery_complete_pair_limit: 4,
            recovery_complete_ip_limit: 120,
            max_active_recovery_challenges: DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP,
        }
    }
}

impl AuthRateLimits {
    fn from_env() -> Self {
        let defaults = Self::default();
        Self {
            window_seconds: bounded_env(
                "ATERMIUS_AUTH_RATE_WINDOW_SECONDS",
                defaults.window_seconds,
                60,
                86_400,
            ),
            login_user_limit: bounded_env(
                "ATERMIUS_AUTH_LOGIN_USER_LIMIT",
                defaults.login_user_limit,
                1,
                1000,
            ),
            login_pair_limit: bounded_env(
                "ATERMIUS_AUTH_LOGIN_PAIR_LIMIT",
                defaults.login_pair_limit,
                1,
                1000,
            ),
            login_ip_limit: bounded_env(
                "ATERMIUS_AUTH_LOGIN_IP_LIMIT",
                defaults.login_ip_limit,
                100,
                100_000,
            ),
            prelogin_user_limit: bounded_env(
                "ATERMIUS_AUTH_PRELOGIN_USER_LIMIT",
                defaults.prelogin_user_limit,
                1,
                1000,
            ),
            prelogin_pair_limit: bounded_env(
                "ATERMIUS_AUTH_PRELOGIN_PAIR_LIMIT",
                defaults.prelogin_pair_limit,
                1,
                1000,
            ),
            prelogin_ip_limit: bounded_env(
                "ATERMIUS_AUTH_PRELOGIN_IP_LIMIT",
                defaults.prelogin_ip_limit,
                100,
                100_000,
            ),
            register_user_limit: bounded_env(
                "ATERMIUS_AUTH_REGISTER_USER_LIMIT",
                defaults.register_user_limit,
                1,
                1000,
            ),
            register_pair_limit: bounded_env(
                "ATERMIUS_AUTH_REGISTER_PAIR_LIMIT",
                defaults.register_pair_limit,
                1,
                1000,
            ),
            register_ip_limit: bounded_env(
                "ATERMIUS_AUTH_REGISTER_IP_LIMIT",
                defaults.register_ip_limit,
                10,
                100_000,
            ),
            recovery_start_user_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_START_USER_LIMIT",
                defaults.recovery_start_user_limit,
                1,
                1000,
            ),
            recovery_start_pair_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_START_PAIR_LIMIT",
                defaults.recovery_start_pair_limit,
                1,
                1000,
            ),
            recovery_start_ip_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_START_IP_LIMIT",
                defaults.recovery_start_ip_limit,
                100,
                100_000,
            ),
            recovery_complete_user_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_COMPLETE_USER_LIMIT",
                defaults.recovery_complete_user_limit,
                1,
                1000,
            ),
            recovery_complete_pair_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_COMPLETE_PAIR_LIMIT",
                defaults.recovery_complete_pair_limit,
                1,
                1000,
            ),
            recovery_complete_ip_limit: bounded_env(
                "ATERMIUS_AUTH_RECOVERY_COMPLETE_IP_LIMIT",
                defaults.recovery_complete_ip_limit,
                100,
                100_000,
            ),
            max_active_recovery_challenges: bounded_env(
                "ATERMIUS_MAX_ACTIVE_RECOVERY_CHALLENGES",
                defaults.max_active_recovery_challenges,
                1,
                MAX_ACTIVE_RECOVERY_CHALLENGE_CAP,
            ),
        }
    }
}

fn bounded_env(name: &str, default: i64, minimum: i64, maximum: i64) -> i64 {
    bounded_value(std::env::var(name).ok(), default, minimum, maximum)
}

fn bounded_value(value: Option<String>, default: i64, minimum: i64, maximum: i64) -> i64 {
    value
        .and_then(|value| value.parse::<i64>().ok())
        .filter(|value| (minimum..=maximum).contains(value))
        .unwrap_or(default)
}

/// Simultaneous Relay connections one account may hold by default. Each
/// browser SSH, SFTP, Telnet or desktop session holds one, so this is the
/// number of such sessions a person can have open at once on the Web.
pub const DEFAULT_RELAY_MAX_CONNECTIONS_PER_USER: usize = 64;

/// `ATERMIUS_RELAY_MAX_CONNECTIONS_PER_USER`: 1 up to the instance-wide Relay
/// cap; anything else keeps [DEFAULT_RELAY_MAX_CONNECTIONS_PER_USER].
fn relay_max_connections_per_user(value: Option<String>) -> usize {
    bounded_value(
        value,
        DEFAULT_RELAY_MAX_CONNECTIONS_PER_USER as i64,
        1,
        relay::MAX_GLOBAL_RELAY_CONNECTIONS as i64,
    ) as usize
}

/// Deployment Relay allowlists retired together with the Relay policy. Relay
/// now dials any destination outside the fixed forbidden-address floor, so
/// these are ignored; existing deployments may still set them.
pub const RETIRED_RELAY_ENV_VARS: [&str; 2] =
    ["ATERMIUS_RELAY_ALLOW_CIDRS", "ATERMIUS_RELAY_ALLOW_PORTS"];

/// Returns the retired Relay variables that still carry a value, so `serve`
/// can warn once that they are ignored. Empty values (for example a Compose
/// pass-through of an unset variable) are not reported.
pub fn retired_relay_env_vars_in_use(
    lookup: impl Fn(&str) -> Option<std::ffi::OsString>,
) -> Vec<&'static str> {
    RETIRED_RELAY_ENV_VARS
        .into_iter()
        .filter(|name| lookup(name).is_some_and(|value| !value.to_string_lossy().trim().is_empty()))
        .collect()
}

pub(crate) const MAX_BACKUP_RETENTION_COUNT: usize = 1000;

fn parse_backup_retention_count(value: Option<&OsStr>) -> Result<Option<usize>, &'static str> {
    let Some(value) = value else {
        return Ok(None);
    };
    let value = value
        .to_str()
        .ok_or("ATERMIUS_BACKUP_RETENTION_COUNT must be a positive integer from 1 to 1000")?;
    if value.is_empty() || !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err("ATERMIUS_BACKUP_RETENTION_COUNT must be a positive integer from 1 to 1000");
    }
    let count = value
        .parse::<usize>()
        .map_err(|_| "ATERMIUS_BACKUP_RETENTION_COUNT must be a positive integer from 1 to 1000")?;
    if !(1..=MAX_BACKUP_RETENTION_COUNT).contains(&count) {
        return Err("ATERMIUS_BACKUP_RETENTION_COUNT must be a positive integer from 1 to 1000");
    }
    Ok(Some(count))
}

impl Config {
    pub fn from_env() -> Self {
        let data_dir = std::env::var_os("ATERMIUS_DATA_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("./data"));
        let backup_archive_dir = std::env::var_os("ATERMIUS_BACKUP_ARCHIVE_DIR")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from);
        let backup_key_file = std::env::var_os("ATERMIUS_BACKUP_KEY_FILE")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from);
        let mfa_encryption_key_file = std::env::var_os("ATERMIUS_MFA_ENCRYPTION_KEY_FILE")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from);
        let database_key_file = std::env::var_os("ATERMIUS_DATABASE_KEY_FILE")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from);
        let backup_retention_count = std::env::var_os("ATERMIUS_BACKUP_RETENTION_COUNT");
        let backup_replication_env = BackupReplicationEnv::from_env();
        let history_retention_days = std::env::var("ATERMIUS_HISTORY_RETENTION_DAYS")
            .ok()
            .and_then(|value| value.parse::<i64>().ok())
            .filter(|days| (1..=3650).contains(days))
            .unwrap_or(90);
        let record_restore_retention_days =
            bounded_env("ATERMIUS_RECORD_RESTORE_RETENTION_DAYS", 30, 1, 3650);
        let vault_deletion_grace_seconds = bounded_env(
            "ATERMIUS_VAULT_DELETION_GRACE_SECONDS",
            7 * 24 * 60 * 60,
            60,
            90 * 24 * 60 * 60,
        );
        let account_deletion_grace_seconds = bounded_env(
            "ATERMIUS_ACCOUNT_DELETION_GRACE_SECONDS",
            7 * 24 * 60 * 60,
            60,
            90 * 24 * 60 * 60,
        );
        let audit_retention_days = bounded_env("ATERMIUS_AUDIT_RETENTION_DAYS", 365, 1, 3650);
        let object_gc_grace_seconds = bounded_env(
            "ATERMIUS_OBJECT_GC_GRACE_SECONDS",
            7 * 24 * 60 * 60,
            60,
            90 * 24 * 60 * 60,
        );
        let record_history_limit = bounded_env(
            "ATERMIUS_RECORD_HISTORY_LIMIT",
            sync_policy::DEFAULT_RECORD_HISTORY_LIMIT,
            sync_policy::MIN_RECORD_HISTORY_LIMIT,
            sync_policy::MAX_RECORD_HISTORY_LIMIT,
        );
        let admin_usernames =
            parse_admin_usernames(std::env::var("ATERMIUS_ADMIN_USERNAMES").ok().as_deref());
        Self {
            data_dir,
            backup_archive_dir,
            backup_key_file,
            backup_replication_env,
            mfa_encryption_key_file,
            database_key_file,
            backup_retention_count,
            // Public signup stays disabled; an operator-issued one-time token is required.
            registration_open: false,
            guacd_address: std::env::var("ATERMIUS_GUACD_ADDRESS")
                .ok()
                .filter(|value| !value.trim().is_empty()),
            relay_enabled: std::env::var("ATERMIUS_RELAY_ENABLED").is_ok_and(|s| s == "true"),
            terminal_collaboration_enabled: terminal_collaboration_enabled(
                std::env::var("ATERMIUS_TERMINAL_COLLABORATION_ENABLED").ok(),
            ),
            relay_max_connections_per_user: relay_max_connections_per_user(
                std::env::var("ATERMIUS_RELAY_MAX_CONNECTIONS_PER_USER").ok(),
            ),
            public_origin: std::env::var("ATERMIUS_PUBLIC_ORIGIN").ok(),
            web_dir: std::env::var_os("ATERMIUS_WEB_DIR").map(PathBuf::from),
            max_object_bytes: 64 * 1024 * 1024,
            max_request_bytes: 1024 * 1024,
            history_retention_days,
            record_restore_retention_days,
            vault_deletion_grace_seconds,
            account_deletion_grace_seconds,
            audit_retention_days,
            object_gc_grace_seconds,
            record_history_limit,
            admin_usernames,
            auth_rate_limits: AuthRateLimits::from_env(),
        }
    }

    pub fn is_instance_admin(&self, username: &str) -> bool {
        self.admin_usernames
            .iter()
            .any(|configured| configured == username)
    }

    pub(crate) fn validated_backup_retention_count(&self) -> Result<Option<usize>, &'static str> {
        parse_backup_retention_count(self.backup_retention_count.as_deref())
    }
}

fn parse_admin_usernames(value: Option<&str>) -> Vec<String> {
    let Some(value) = value.map(str::trim).filter(|value| !value.is_empty()) else {
        return Vec::new();
    };
    let mut result = Vec::new();
    for username in value.split(',') {
        let Ok(normalized) = auth::normalized_username(username) else {
            // A malformed allowlist fails closed rather than activating a partial policy.
            return Vec::new();
        };
        if !result.contains(&normalized) {
            result.push(normalized);
        }
    }
    result
}

/// On unless the operator writes `false`; it still needs a public origin.
pub(super) fn terminal_collaboration_enabled(setting: Option<String>) -> bool {
    setting.as_deref() != Some("false")
}
