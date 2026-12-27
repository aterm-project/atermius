//! Runtime policy recorded in the manifest and compared before restore.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{ApiError, AuthRateLimits, Config};

pub(super) const RUNTIME_POLICY_VERSION: u16 = 5;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RuntimePolicySummary {
    /// Zero identifies pre-runtime-policy-version archives. Such archives do
    /// not contain the complete policy set and require an explicit override.
    #[serde(default)]
    pub(super) policy_version: u16,
    registration_open: bool,
    relay_enabled: bool,
    #[serde(default)]
    terminal_collaboration_enabled: bool,
    /// Retired deployment Relay allowlists. Archives made while Relay had a
    /// policy carry them; they are accepted and ignored by the drift check.
    /// New archives write an empty list so older servers can still parse the
    /// summary, which required this field.
    #[serde(default)]
    pub(super) relay_allow_cidrs: Vec<String>,
    /// Retired with `relay_allow_cidrs`; never written by new archives.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(super) relay_allow_ports: Vec<u16>,
    relay_max_connections_per_user: usize,
    #[serde(default)]
    pub(super) public_origin: Option<String>,
    #[serde(default)]
    pub(super) web_dir: Option<String>,
    max_object_bytes: i64,
    max_request_bytes: usize,
    history_retention_days: i64,
    #[serde(default = "default_record_restore_retention_days")]
    pub(super) record_restore_retention_days: i64,
    vault_deletion_grace_seconds: i64,
    account_deletion_grace_seconds: i64,
    audit_retention_days: i64,
    object_gc_grace_seconds: i64,
    #[serde(default)]
    pub(super) admin_usernames: Vec<String>,
    auth_rate_limits: AuthRateLimitsSummary,
}

fn default_record_restore_retention_days() -> i64 {
    30
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct AuthRateLimitsSummary {
    window_seconds: i64,
    login_user_limit: i64,
    login_pair_limit: i64,
    login_ip_limit: i64,
    prelogin_user_limit: i64,
    prelogin_pair_limit: i64,
    prelogin_ip_limit: i64,
    register_user_limit: i64,
    register_pair_limit: i64,
    register_ip_limit: i64,
    #[serde(default)]
    recovery_start_user_limit: i64,
    #[serde(default)]
    recovery_start_pair_limit: i64,
    #[serde(default)]
    recovery_start_ip_limit: i64,
    #[serde(default)]
    recovery_complete_user_limit: i64,
    #[serde(default)]
    recovery_complete_pair_limit: i64,
    #[serde(default)]
    recovery_complete_ip_limit: i64,
    #[serde(default = "default_max_active_recovery_challenges")]
    max_active_recovery_challenges: i64,
}

fn default_max_active_recovery_challenges() -> i64 {
    crate::DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP
}

pub(super) fn runtime_policy_summary(config: &Config) -> RuntimePolicySummary {
    let rates: &AuthRateLimits = &config.auth_rate_limits;
    let mut admin_usernames = config.admin_usernames.clone();
    admin_usernames.sort();
    admin_usernames.dedup();
    RuntimePolicySummary {
        policy_version: RUNTIME_POLICY_VERSION,
        registration_open: config.registration_open,
        relay_enabled: config.relay_enabled,
        terminal_collaboration_enabled: config.terminal_collaboration_enabled,
        relay_allow_cidrs: Vec::new(),
        relay_allow_ports: Vec::new(),
        relay_max_connections_per_user: config.relay_max_connections_per_user,
        public_origin: config.public_origin.clone(),
        web_dir: config
            .web_dir
            .as_ref()
            .map(|path| path.to_string_lossy().into_owned()),
        max_object_bytes: config.max_object_bytes,
        max_request_bytes: config.max_request_bytes,
        history_retention_days: config.history_retention_days,
        record_restore_retention_days: config.record_restore_retention_days,
        vault_deletion_grace_seconds: config.vault_deletion_grace_seconds,
        account_deletion_grace_seconds: config.account_deletion_grace_seconds,
        audit_retention_days: config.audit_retention_days,
        object_gc_grace_seconds: config.object_gc_grace_seconds,
        admin_usernames,
        auth_rate_limits: AuthRateLimitsSummary {
            window_seconds: rates.window_seconds,
            login_user_limit: rates.login_user_limit,
            login_pair_limit: rates.login_pair_limit,
            login_ip_limit: rates.login_ip_limit,
            prelogin_user_limit: rates.prelogin_user_limit,
            prelogin_pair_limit: rates.prelogin_pair_limit,
            prelogin_ip_limit: rates.prelogin_ip_limit,
            register_user_limit: rates.register_user_limit,
            register_pair_limit: rates.register_pair_limit,
            register_ip_limit: rates.register_ip_limit,
            recovery_start_user_limit: rates.recovery_start_user_limit,
            recovery_start_pair_limit: rates.recovery_start_pair_limit,
            recovery_start_ip_limit: rates.recovery_start_ip_limit,
            recovery_complete_user_limit: rates.recovery_complete_user_limit,
            recovery_complete_pair_limit: rates.recovery_complete_pair_limit,
            recovery_complete_ip_limit: rates.recovery_complete_ip_limit,
            max_active_recovery_challenges: rates.max_active_recovery_challenges,
        },
    }
}

pub(super) fn runtime_policy_sha256(config: &Config) -> Result<String, ApiError> {
    let canonical =
        serde_jcs::to_vec(&runtime_policy_summary(config)).map_err(ApiError::internal)?;
    Ok(hex::encode(Sha256::digest(canonical)))
}

pub(super) fn runtime_policy_drift_fields(
    archived: &RuntimePolicySummary,
    target: &Config,
) -> Result<Vec<String>, ApiError> {
    if archived.policy_version > RUNTIME_POLICY_VERSION {
        return Err(ApiError::bad_request(
            "BACKUP_POLICY_UNSUPPORTED",
            "backup runtime policy version is newer than this server",
        ));
    }
    let current = runtime_policy_summary(target);
    let mut fields = Vec::new();
    if archived.policy_version != RUNTIME_POLICY_VERSION {
        fields.push("runtime_policy_version".to_owned());
    }
    macro_rules! compare_policy_field {
        ($field:ident) => {
            if archived.$field != current.$field {
                fields.push(stringify!($field).to_owned());
            }
        };
    }
    compare_policy_field!(registration_open);
    compare_policy_field!(relay_enabled);
    compare_policy_field!(terminal_collaboration_enabled);
    // relay_allow_cidrs/relay_allow_ports are retired and never drift.
    compare_policy_field!(relay_max_connections_per_user);
    compare_policy_field!(public_origin);
    compare_policy_field!(web_dir);
    compare_policy_field!(max_object_bytes);
    compare_policy_field!(max_request_bytes);
    compare_policy_field!(history_retention_days);
    compare_policy_field!(record_restore_retention_days);
    compare_policy_field!(vault_deletion_grace_seconds);
    compare_policy_field!(account_deletion_grace_seconds);
    compare_policy_field!(audit_retention_days);
    compare_policy_field!(object_gc_grace_seconds);
    compare_policy_field!(admin_usernames);
    compare_policy_field!(auth_rate_limits);
    Ok(fields)
}

pub(super) fn runtime_policy_drift_error(fields: &[String]) -> ApiError {
    ApiError::conflict(
        "RUNTIME_POLICY_DRIFT",
        &format!(
            "backup policy differs from target configuration in fields: {}. Review the target policy or rerun restore with --accept-runtime-policy-drift",
            fields.join(", ")
        ),
    )
}
