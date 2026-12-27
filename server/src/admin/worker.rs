//! Process-local worker leases and retryable job state transitions.

use super::{AdminJobAction, AdminJobAuditStage, AdminJobRequester, execute_admin_job_with_policy};
use crate::{ApiError, AppState, audit, now_rfc3339};
use sqlx::Row;
#[cfg(test)]
use std::{collections::HashMap, sync::Arc};
use std::{
    collections::HashSet,
    sync::{Mutex as StdMutex, OnceLock},
    time::Duration,
};

pub(super) fn spawn_admin_job(state: AppState, job_id: &str) {
    let Some(worker_lease) = AdminJobWorkerLease::claim(job_id) else {
        return;
    };
    let job_id = job_id.to_owned();
    tokio::spawn(async move {
        let _worker_lease = worker_lease;
        execute_admin_job(state, job_id).await;
    });
}

static ACTIVE_ADMIN_MAINTENANCE_JOBS: OnceLock<StdMutex<HashSet<String>>> = OnceLock::new();

struct AdminJobWorkerLease {
    job_id: String,
}

impl AdminJobWorkerLease {
    fn claim(job_id: &str) -> Option<Self> {
        let active = ACTIVE_ADMIN_MAINTENANCE_JOBS.get_or_init(Default::default);
        let mut active = active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if !active.insert(job_id.to_owned()) {
            return None;
        }
        Some(Self {
            job_id: job_id.to_owned(),
        })
    }
}

impl Drop for AdminJobWorkerLease {
    fn drop(&mut self) {
        let active = ACTIVE_ADMIN_MAINTENANCE_JOBS.get_or_init(Default::default);
        active
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&self.job_id);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum AdminJobFaultPoint {
    StartBegin,
    StartUpdate,
    StartAudit,
    StartCommitAck,
    TerminalBegin,
    TerminalUpdate,
    TerminalAudit,
    TerminalCommitAck,
}

#[derive(Clone, Default)]
pub(super) struct AdminJobFaultInjector {
    #[cfg(test)]
    remaining: Arc<StdMutex<HashMap<AdminJobFaultPoint, usize>>>,
}

impl AdminJobFaultInjector {
    fn check(&self, point: AdminJobFaultPoint) -> Result<(), ApiError> {
        #[cfg(test)]
        {
            let mut remaining = self
                .remaining
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if let Some(count) = remaining.get_mut(&point) {
                if *count > 0 {
                    *count -= 1;
                    return Err(ApiError::internal("injected admin job persistence failure"));
                }
            }
        }
        #[cfg(not(test))]
        let _ = point;
        Ok(())
    }

    #[cfg(test)]
    fn failing(points: &[(AdminJobFaultPoint, usize)]) -> Self {
        Self {
            remaining: Arc::new(StdMutex::new(points.iter().copied().collect())),
        }
    }

    #[cfg(test)]
    fn has_remaining_failures(&self) -> bool {
        self.remaining
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .values()
            .all(|count| *count == 0)
    }
}

#[derive(Clone, Copy)]
pub(super) struct AdminJobRetryPolicy {
    initial_delay: Duration,
    max_delay: Duration,
}

impl AdminJobRetryPolicy {
    const PRODUCTION: Self = Self {
        initial_delay: Duration::from_millis(250),
        max_delay: Duration::from_secs(30),
    };

    fn delay(self, attempt: u32) -> Duration {
        let initial_ms = self.initial_delay.as_millis().min(u64::MAX as u128) as u64;
        let max_ms = self.max_delay.as_millis().min(u64::MAX as u128) as u64;
        let multiplier = 1_u64 << attempt.saturating_sub(1).min(20);
        Duration::from_millis(initial_ms.saturating_mul(multiplier).min(max_ms))
    }
}

enum AdminJobStartState {
    Started(AdminJobRequester),
    NotQueued,
}

async fn execute_admin_job(state: AppState, job_id: String) {
    let faults = AdminJobFaultInjector::default();
    execute_admin_job_with_policy(&state, &job_id, &faults, AdminJobRetryPolicy::PRODUCTION).await;
}

pub(super) async fn persist_admin_job_started(
    state: &AppState,
    job_id: &str,
    faults: &AdminJobFaultInjector,
    policy: AdminJobRetryPolicy,
) -> Option<AdminJobRequester> {
    let mut attempt = 0_u32;
    loop {
        match mark_admin_job_running_once(state, job_id, faults).await {
            Ok(AdminJobStartState::Started(requester)) => return Some(requester),
            Ok(AdminJobStartState::NotQueued) => return None,
            Err(_) => {
                attempt = attempt.saturating_add(1);
                let delay = policy.delay(attempt);
                tracing::warn!(
                    target: crate::admin::LOG_TARGET,
                    job_id = %job_id,
                    stage = "start",
                    attempt,
                    retry_after_ms = delay.as_millis() as u64,
                    "instance-admin maintenance job persistence failed; retrying"
                );
                tokio::time::sleep(delay).await;
            }
        }
    }
}

async fn mark_admin_job_running_once(
    state: &AppState,
    job_id: &str,
    faults: &AdminJobFaultInjector,
) -> Result<AdminJobStartState, ApiError> {
    faults.check(AdminJobFaultPoint::StartBegin)?;
    let started_at = now_rfc3339();
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let existing = sqlx::query(
        "SELECT requested_by_user_id,requested_by_device_id,action,archive_id,archive_source,status FROM instance_admin_jobs WHERE job_id=?",
    )
    .bind(&job_id)
    .fetch_optional(&mut *tx)
    .await;
    let Some(existing) = existing.map_err(ApiError::internal)? else {
        return Ok(AdminJobStartState::NotQueued);
    };
    let action = AdminJobAction::from_storage(existing.get::<String, _>("action").as_str())?;
    let stored_archive_source: String = existing.get("archive_source");
    let archive_source = if action == AdminJobAction::Restore {
        Some(crate::backup_replication::ArchiveSource::parse(
            &stored_archive_source,
        )?)
    } else {
        None
    };
    let requester = AdminJobRequester {
        user_id: existing.get("requested_by_user_id"),
        device_id: existing.get("requested_by_device_id"),
        action,
        archive_id: existing.get("archive_id"),
        archive_source,
    };
    match existing.get::<String, _>("status").as_str() {
        // A prior commit may have succeeded even though the caller observed a
        // transient acknowledgement error. The worker lease ensures this
        // running row belongs to this in-process worker.
        "running" => return Ok(AdminJobStartState::Started(requester)),
        "queued" => {}
        _ => return Ok(AdminJobStartState::NotQueued),
    }
    faults.check(AdminJobFaultPoint::StartUpdate)?;
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET status='running',started_at=? WHERE job_id=? AND status='queued'",
    )
    .bind(&started_at)
    .bind(&job_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "admin job start transition was not applied",
        ));
    }
    faults.check(AdminJobFaultPoint::StartAudit)?;
    audit::record_instance_admin_event_tx(
        &mut tx,
        state,
        &requester.user_id,
        &requester.device_id,
        requester.action.event(AdminJobAuditStage::Started),
        "admin_job",
        Some(&job_id),
        chrono::Utc::now().timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    // Simulate a transient lost commit acknowledgement. Retrying must observe
    // running and must not add a duplicate start audit event.
    faults.check(AdminJobFaultPoint::StartCommitAck)?;
    Ok(AdminJobStartState::Started(requester))
}

pub(super) async fn persist_admin_job_terminal(
    state: &AppState,
    job_id: &str,
    requester: &AdminJobRequester,
    succeeded: bool,
    faults: &AdminJobFaultInjector,
    policy: AdminJobRetryPolicy,
) {
    let mut attempt = 0_u32;
    loop {
        match persist_admin_job_terminal_once(state, job_id, requester, succeeded, faults).await {
            Ok(()) => return,
            Err(_) => {
                attempt = attempt.saturating_add(1);
                let delay = policy.delay(attempt);
                tracing::error!(
                    target: crate::admin::LOG_TARGET,
                    job_id = %job_id,
                    stage = "terminal",
                    attempt,
                    retry_after_ms = delay.as_millis() as u64,
                    "instance-admin maintenance result is not yet durable; retrying"
                );
                tokio::time::sleep(delay).await;
            }
        }
    }
}

async fn persist_admin_job_terminal_once(
    state: &AppState,
    job_id: &str,
    requester: &AdminJobRequester,
    succeeded: bool,
    faults: &AdminJobFaultInjector,
) -> Result<(), ApiError> {
    faults.check(AdminJobFaultPoint::TerminalBegin)?;
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let status = if succeeded { "succeeded" } else { "failed" };
    let result_code = if succeeded {
        "completed"
    } else {
        requester.action.failed_result_code()
    };
    let current_status: Option<String> =
        sqlx::query_scalar("SELECT status FROM instance_admin_jobs WHERE job_id=?")
            .bind(job_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    match current_status.as_deref() {
        Some(current) if current == status => return Ok(()),
        Some("running") => {}
        Some("queued") => {
            return Err(ApiError::internal(
                "admin job returned to queued after cleanup started",
            ));
        }
        Some(_) => {
            return Err(ApiError::internal(
                "admin job reached a different terminal state than expected",
            ));
        }
        None => {
            return Err(ApiError::internal(
                "admin job row is missing at terminal persist",
            ));
        }
    }

    let finished_at = now_rfc3339();
    faults.check(AdminJobFaultPoint::TerminalUpdate)?;
    let changed = sqlx::query(
        "UPDATE instance_admin_jobs SET status=?,finished_at=?,result_code=? WHERE job_id=? AND status='running'",
    )
    .bind(status)
    .bind(&finished_at)
    .bind(result_code)
    .bind(&job_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "admin job terminal transition was not applied",
        ));
    }
    faults.check(AdminJobFaultPoint::TerminalAudit)?;
    if succeeded {
        audit::record_instance_admin_event_tx(
            &mut tx,
            state,
            &requester.user_id,
            &requester.device_id,
            requester.action.event(AdminJobAuditStage::Completed),
            "admin_job",
            Some(job_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    } else {
        audit::record_instance_admin_failure_event_tx(
            &mut tx,
            state,
            &requester.user_id,
            &requester.device_id,
            requester.action.event(AdminJobAuditStage::Failed),
            "admin_job",
            Some(job_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    // Retrying after a lost acknowledgement reads the already-terminal row
    // above and exits without duplicating its audit event.
    faults.check(AdminJobFaultPoint::TerminalCommitAck)?;
    Ok(())
}

#[cfg(test)]
mod tests;
