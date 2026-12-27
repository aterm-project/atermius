//! Instance-wide administration APIs.
//!
//! These handlers expose bounded account/Vault metadata and administrative
//! controls only. Credentials, private keys, encrypted names, record envelopes,
//! session token hashes, and object payloads are never returned.

mod accounts;
mod backups;
mod health;
mod invitations;
mod jobs;
mod metrics;
#[cfg(test)]
mod test_support;
mod vaults;
mod worker;

use crate::{ApiError, AppState, auth};
use serde::Deserialize;
use sqlx::{Sqlite, Transaction};
use worker::{
    AdminJobFaultInjector, AdminJobRetryPolicy, persist_admin_job_started,
    persist_admin_job_terminal,
};

// Keep the original admin:: request paths even where Axum infers the types.
#[allow(unused_imports)]
pub use self::{
    accounts::{AdminAccountListQuery, UpdateAdminAccountStatusRequest},
    invitations::{AdminAccountInvitationListQuery, CreateAdminAccountInvitationRequest},
    jobs::{AdminJobListQuery, CreateAdminJobRequest},
    vaults::{UpdateVaultQuotaRequest, VaultListQuery},
};
#[allow(unused_imports)]
pub(crate) use backups::BackupReplicationPreflightRequest;

pub(crate) use accounts::password_reset;
pub use accounts::{
    list_account_sessions, list_accounts, revoke_account_session, revoke_account_sessions,
    update_account_status,
};
pub(crate) use backups::backup_replication_preflight;
pub use backups::{
    backup_replication_status, backup_status, get_backup_schedule, update_backup_schedule,
};
pub(crate) use health::{
    PushDeliveryCounts, PushHealthCounts, PushHealthWindow, push_health_response,
};
pub use health::{overview, push_health};
pub use invitations::{
    create_account_invitation, list_account_invitations, revoke_account_invitation,
};
pub use jobs::{
    DiscardRestoreStageRequest, create_job, discard_restore_stage, list_jobs, list_restore_sources,
};
pub(crate) use jobs::{
    recover_interrupted_jobs, validate_admin_job_request_id, validate_restore_job_id,
};
pub(crate) use metrics::{
    METRICS_CREDENTIAL_BYTES, METRICS_CREDENTIAL_PREFIX, metrics_credential_token_is_valid,
    metrics_credential_verifier_for_key, metrics_credential_verifier_matches,
};
pub use metrics::{
    metrics, metrics_credential_status, revoke_metrics_credential, rotate_metrics_credential,
};
pub use vaults::{list_vaults, update_vault_quota};

pub(crate) async fn require_instance_admin_read_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user: &auth::AuthUser,
) -> Result<(), ApiError> {
    crate::require_active_session_device_read_tx(tx, user).await?;
    require_allowlisted_admin_tx(tx, state, &user.user_id).await
}

pub(crate) async fn require_instance_admin_write_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user: &auth::AuthUser,
) -> Result<(), ApiError> {
    crate::require_active_session_device_tx(tx, user).await?;
    require_allowlisted_admin_tx(tx, state, &user.user_id).await
}

async fn require_allowlisted_admin_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user_id: &str,
) -> Result<(), ApiError> {
    let username: Option<String> = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    let Some(username) = username else {
        return Err(ApiError::unauthorized());
    };
    if !state.config.is_instance_admin(&username) {
        return Err(ApiError::forbidden(
            "INSTANCE_ADMIN_REQUIRED",
            "this account is not configured for instance administration",
        ));
    }
    Ok(())
}

async fn precheck_instance_admin(state: &AppState, user_id: &str) -> Result<(), ApiError> {
    let username: Option<String> = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(user_id)
        .fetch_optional(&state.db)
        .await
        .map_err(ApiError::internal)?;
    let Some(username) = username else {
        return Err(ApiError::unauthorized());
    };
    if !state.config.is_instance_admin(&username) {
        return Err(ApiError::forbidden(
            "INSTANCE_ADMIN_REQUIRED",
            "this account is not configured for instance administration",
        ));
    }
    Ok(())
}

// Keep the original tracing target for operators filtering admin job events.
const LOG_TARGET: &str = module_path!();

const MAX_ADMIN_PAGE_OFFSET: u32 = 1_000_000;

pub(crate) fn parse_page_number(
    value: Option<&str>,
    default: u32,
    minimum: u32,
    maximum: u32,
    code: &str,
) -> Result<u32, ApiError> {
    let Some(value) = value else {
        return Ok(default);
    };
    let parsed = value
        .parse::<u32>()
        .map_err(|_| ApiError::bad_request(code, "pagination value is invalid"))?;
    if !(minimum..=maximum).contains(&parsed) {
        return Err(ApiError::bad_request(
            code,
            "pagination value is outside the supported range",
        ));
    }
    Ok(parsed)
}

// Shared by job submission, worker persistence and startup recovery.
#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum AdminJobAction {
    Maintenance,
    Backup,
    Restore,
}

impl AdminJobAction {
    fn as_str(self) -> &'static str {
        match self {
            Self::Maintenance => "maintenance",
            Self::Backup => "backup",
            Self::Restore => "restore",
        }
    }

    fn from_storage(value: &str) -> Result<Self, ApiError> {
        match value {
            "maintenance" => Ok(Self::Maintenance),
            "backup" => Ok(Self::Backup),
            "restore" => Ok(Self::Restore),
            _ => Err(ApiError::internal("stored admin job action is invalid")),
        }
    }

    fn event(self, stage: AdminJobAuditStage) -> &'static str {
        match (self, stage) {
            (Self::Maintenance, AdminJobAuditStage::Requested) => "admin.maintenance_requested",
            (Self::Maintenance, AdminJobAuditStage::Started) => "admin.maintenance_started",
            (Self::Maintenance, AdminJobAuditStage::Completed) => "admin.maintenance_completed",
            (Self::Maintenance, AdminJobAuditStage::Failed) => "admin.maintenance_failed",
            (Self::Maintenance, AdminJobAuditStage::Interrupted) => "admin.maintenance_interrupted",
            (Self::Backup, AdminJobAuditStage::Requested) => "admin.backup_requested",
            (Self::Backup, AdminJobAuditStage::Started) => "admin.backup_started",
            (Self::Backup, AdminJobAuditStage::Completed) => "admin.backup_completed",
            (Self::Backup, AdminJobAuditStage::Failed) => "admin.backup_failed",
            (Self::Backup, AdminJobAuditStage::Interrupted) => "admin.backup_interrupted",
            (Self::Restore, AdminJobAuditStage::Requested) => "admin.restore_requested",
            (Self::Restore, AdminJobAuditStage::Started) => "admin.restore_started",
            (Self::Restore, AdminJobAuditStage::Completed) => "admin.restore_completed",
            (Self::Restore, AdminJobAuditStage::Failed) => "admin.restore_failed",
            (Self::Restore, AdminJobAuditStage::Interrupted) => "admin.restore_interrupted",
        }
    }

    fn failed_result_code(self) -> &'static str {
        match self {
            Self::Maintenance => "maintenance_failed",
            Self::Backup => "backup_failed",
            Self::Restore => "restore_failed",
        }
    }
}

#[derive(Debug, Clone, Copy)]
enum AdminJobAuditStage {
    Requested,
    Started,
    Completed,
    Failed,
    Interrupted,
}

#[derive(Debug, Clone)]
struct AdminJobRequester {
    user_id: String,
    device_id: String,
    action: AdminJobAction,
    archive_id: Option<String>,
    archive_source: Option<crate::backup_replication::ArchiveSource>,
}

// integration/web/admin_jobs.cjs sets a breakpoint here after the start transaction commits.
async fn execute_admin_job_with_policy(
    state: &AppState,
    job_id: &str,
    faults: &AdminJobFaultInjector,
    policy: AdminJobRetryPolicy,
) {
    let Some(requester) = persist_admin_job_started(state, job_id, faults, policy).await else {
        return;
    };

    // Keep the operation result in memory while persistence is retried. A
    // completed maintenance or backup operation is never rerun merely because
    // its status/audit transaction had a transient failure.
    let succeeded = match requester.action {
        AdminJobAction::Maintenance => crate::run_maintenance(state).await.is_ok(),
        AdminJobAction::Backup => crate::backup::run_configured_admin_backup(state, job_id)
            .await
            .is_ok(),
        AdminJobAction::Restore => {
            match (requester.archive_id.as_deref(), requester.archive_source) {
                (Some(archive_id), Some(archive_source)) => {
                    crate::backup::run_configured_admin_restore_stage(
                        state,
                        job_id,
                        archive_id,
                        archive_source,
                    )
                    .await
                    .is_ok()
                }
                _ => false,
            }
        }
    };
    persist_admin_job_terminal(state, job_id, &requester, succeeded, faults, policy).await;
}
