//! Claim due SQLite backup slots under the maintenance lock and persist their outcomes.

use sqlx::Row;
use uuid::Uuid;

use crate::ApiError;

use super::{BackupSummary, backup_instance, configured_backup_paths};

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct ScheduledBackupRunClaim {
    pub(super) run_id: String,
    pub(super) scheduled_for: i64,
    started_at: i64,
}

const MIN_BACKUP_INTERVAL_HOURS: i64 = 1;
const MAX_BACKUP_INTERVAL_HOURS: i64 = 720;
pub(crate) const SCHEDULED_BACKUP_POLL_SECONDS: u64 = 30;

pub(crate) fn backup_interval_seconds(interval_hours: i64) -> Result<i64, ApiError> {
    if !(MIN_BACKUP_INTERVAL_HOURS..=MAX_BACKUP_INTERVAL_HOURS).contains(&interval_hours) {
        return Err(ApiError::bad_request(
            "INVALID_BACKUP_INTERVAL",
            "interval_hours must be between 1 and 720",
        ));
    }
    interval_hours
        .checked_mul(60 * 60)
        .ok_or_else(|| ApiError::internal("backup schedule interval overflowed"))
}

pub(super) fn next_scheduled_backup_due(
    scheduled_for: i64,
    interval_seconds: i64,
    now: i64,
) -> Result<i64, ApiError> {
    if interval_seconds <= 0 || now < scheduled_for {
        return Err(ApiError::internal("backup schedule due time is invalid"));
    }
    let elapsed = now - scheduled_for;
    let elapsed_intervals = elapsed / interval_seconds + 1;
    let advance = elapsed_intervals
        .checked_mul(interval_seconds)
        .ok_or_else(|| ApiError::internal("backup schedule due time overflowed"))?;
    scheduled_for
        .checked_add(advance)
        .ok_or_else(|| ApiError::internal("backup schedule due time overflowed"))
}

/// Validates persistent scheduled-backup state before the server starts
/// listening. An enabled schedule without its private archive/key settings is
/// a startup error rather than a silently dormant schedule.
pub(crate) async fn validate_backup_schedule_configuration(
    state: &crate::AppState,
) -> Result<(), ApiError> {
    let schedule = sqlx::query(
        "SELECT interval_hours,next_run_at FROM instance_backup_schedule WHERE schedule_id=1",
    )
    .fetch_one(&state.db)
    .await
    .map_err(ApiError::internal)?;
    let interval_hours: Option<i64> = schedule.get("interval_hours");
    let next_run_at: Option<i64> = schedule.get("next_run_at");
    if interval_hours.is_some() != next_run_at.is_some() {
        return Err(ApiError::internal("backup schedule state is inconsistent"));
    }
    if let Some(interval_hours) = interval_hours {
        backup_interval_seconds(interval_hours).map_err(ApiError::internal)?;
        configured_backup_paths(&state.config)?;
    }
    Ok(())
}

/// Marks interrupted scheduled runs after a process restart. Scheduled runs
/// are deliberately never replayed: if the process stopped after publishing
/// an archive but before persisting its result, the claimed run ID remains
/// registered for retention and admin status stays explicitly interrupted
/// rather than creating another archive for the same slot.
pub(crate) async fn recover_interrupted_scheduled_backup_runs(
    state: &crate::AppState,
) -> Result<(), ApiError> {
    let now = chrono::Utc::now().timestamp();
    sqlx::query(
        "UPDATE instance_scheduled_backup_runs \
         SET status='interrupted',finished_at=?,result_code='interrupted' \
         WHERE status='running'",
    )
    .bind(now)
    .execute(&state.db)
    .await
    .map_err(ApiError::internal)?;
    Ok(())
}

/// Claims at most one due schedule slot and writes its `running` row in the
/// same transaction that advances `next_run_at`. The process and OS
/// maintenance locks are acquired before the claim; if either lock is busy,
/// the due time remains unchanged and the next poll retries it.
pub(crate) async fn run_due_scheduled_backup(state: &crate::AppState) -> Result<bool, ApiError> {
    let _guard = match crate::acquire_instance_maintenance_lock(state).await {
        Ok(guard) => guard,
        Err(error) if error.body.code == "MAINTENANCE_ALREADY_RUNNING" => return Ok(false),
        Err(error) => return Err(error),
    };
    let Some(claim) = claim_due_scheduled_backup(state).await? else {
        return Ok(false);
    };

    let registration = crate::backup_replication::register_archive_before_snapshot(
        state,
        &claim.run_id,
        "scheduled",
    )
    .await;
    let outbox_registered = registration.is_ok();
    let outcome = match registration {
        Ok(()) => create_scheduled_backup_archive(state, &claim).await,
        Err(error) => Err(error),
    };
    match &outcome {
        Ok(summary) if outbox_registered => {
            crate::backup_replication::archive_created(
                state,
                &claim.run_id,
                summary.archive_bytes,
                &summary.archive_sha256,
            )
            .await?;
        }
        Err(_) if outbox_registered => {
            crate::backup_replication::archive_creation_failed(state, &claim.run_id).await?;
        }
        _ => {}
    }
    persist_scheduled_backup_result(state, &claim, &outcome).await?;
    match &outcome {
        Ok(summary) => {
            if crate::backup_status::record_backup_success(
                &state.config.data_dir,
                summary.migration_version,
                summary.archive_bytes,
            )
            .is_err()
            {
                tracing::warn!(
                    target: crate::backup::LOG_TARGET,
                    run_id = %claim.run_id,
                    "scheduled backup completed but backup status metadata could not be updated"
                );
            }
        }
        Err(_) => {
            if crate::backup_status::record_backup_failure(&state.config.data_dir).is_err() {
                tracing::warn!(
                    target: crate::backup::LOG_TARGET,
                    run_id = %claim.run_id,
                    "scheduled backup failed and backup status metadata could not be updated"
                );
            }
        }
    }
    if let Err(error) = outcome {
        return Err(error);
    }
    Ok(true)
}

pub(super) async fn claim_due_scheduled_backup(
    state: &crate::AppState,
) -> Result<Option<ScheduledBackupRunClaim>, ApiError> {
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let schedule = sqlx::query(
        "SELECT interval_hours,next_run_at FROM instance_backup_schedule WHERE schedule_id=1",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let interval_hours: Option<i64> = schedule.get("interval_hours");
    let scheduled_for: Option<i64> = schedule.get("next_run_at");
    let (interval_hours, scheduled_for) = match (interval_hours, scheduled_for) {
        (None, None) => {
            tx.commit().await.map_err(ApiError::internal)?;
            return Ok(None);
        }
        (Some(interval_hours), Some(scheduled_for)) => (interval_hours, scheduled_for),
        _ => return Err(ApiError::internal("backup schedule state is inconsistent")),
    };
    let interval_seconds = backup_interval_seconds(interval_hours)?;
    let now = chrono::Utc::now().timestamp();
    if scheduled_for > now {
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(None);
    }

    // Manual maintenance and backup requests share the same physical lock,
    // but this database check also avoids consuming a schedule slot when an
    // administrator job was already durably queued before this claim.
    let admin_job_active: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM instance_admin_jobs WHERE status IN ('queued','running'))",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if admin_job_active {
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(None);
    }

    let run_active: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM instance_scheduled_backup_runs WHERE status='running')",
    )
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if run_active {
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(None);
    }

    let next_run_at = next_scheduled_backup_due(scheduled_for, interval_seconds, now)?;
    let run_id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO instance_scheduled_backup_runs(run_id,scheduled_for,started_at,status) \
         VALUES(?,?,?,'running')",
    )
    .bind(&run_id)
    .bind(scheduled_for)
    .bind(now)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let changed = sqlx::query(
        "UPDATE instance_backup_schedule SET next_run_at=? \
         WHERE schedule_id=1 AND interval_hours=? AND next_run_at=?",
    )
    .bind(next_run_at)
    .bind(interval_hours)
    .bind(scheduled_for)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if changed.rows_affected() != 1 {
        return Err(ApiError::internal(
            "scheduled backup due time changed during claim",
        ));
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Some(ScheduledBackupRunClaim {
        run_id,
        scheduled_for,
        started_at: now,
    }))
}

async fn create_scheduled_backup_archive(
    state: &crate::AppState,
    claim: &ScheduledBackupRunClaim,
) -> Result<BackupSummary, ApiError> {
    let settings = configured_backup_paths(&state.config)?;
    let timestamp = chrono::DateTime::<chrono::Utc>::from_timestamp(claim.scheduled_for, 0)
        .ok_or_else(|| ApiError::internal("scheduled backup timestamp is invalid"))?
        .format("%Y%m%dT%H%M%S%.3fZ");
    let archive_path = settings
        .archive_dir
        .join(format!("atermius-backup-{timestamp}-{}.atb", claim.run_id));
    let database_url = format!(
        "sqlite://{}/atermius.db?mode=rwc",
        state.config.data_dir.display()
    );
    backup_instance(
        &state.config,
        &database_url,
        &archive_path,
        &settings.key_file,
    )
    .await
}

async fn persist_scheduled_backup_result(
    state: &crate::AppState,
    claim: &ScheduledBackupRunClaim,
    outcome: &Result<BackupSummary, ApiError>,
) -> Result<(), ApiError> {
    let mut delay = std::time::Duration::from_secs(1);
    loop {
        let result = persist_scheduled_backup_result_once(state, claim, outcome).await;
        match result {
            Ok(()) => return Ok(()),
            Err(error) => {
                tracing::error!(
                    target: crate::backup::LOG_TARGET,
                    run_id = %claim.run_id,
                    retry_after_seconds = delay.as_secs(),
                    "scheduled backup result is not durable; retrying"
                );
                tokio::time::sleep(delay).await;
                delay = (delay * 2).min(std::time::Duration::from_secs(30));
                let _ = error;
            }
        }
    }
}

async fn persist_scheduled_backup_result_once(
    state: &crate::AppState,
    claim: &ScheduledBackupRunClaim,
    outcome: &Result<BackupSummary, ApiError>,
) -> Result<(), ApiError> {
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let finished_at = chrono::Utc::now().timestamp();
    let changed = match outcome {
        Ok(summary) => sqlx::query(
            "UPDATE instance_scheduled_backup_runs \
             SET status='succeeded',finished_at=?,result_code='completed',migration_version=?,archive_bytes=? \
             WHERE run_id=? AND scheduled_for=? AND started_at=? AND status='running'",
        )
        .bind(finished_at)
        .bind(summary.migration_version)
        .bind(i64::try_from(summary.archive_bytes).map_err(ApiError::internal)?)
        .bind(&claim.run_id)
        .bind(claim.scheduled_for)
        .bind(claim.started_at)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?,
        Err(_) => sqlx::query(
            "UPDATE instance_scheduled_backup_runs \
             SET status='failed',finished_at=?,result_code='backup_failed' \
             WHERE run_id=? AND scheduled_for=? AND started_at=? AND status='running'",
        )
        .bind(finished_at)
        .bind(&claim.run_id)
        .bind(claim.scheduled_for)
        .bind(claim.started_at)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?,
    };
    if changed.rows_affected() != 1 {
        let existing: Option<String> =
            sqlx::query_scalar("SELECT status FROM instance_scheduled_backup_runs WHERE run_id=?")
                .bind(&claim.run_id)
                .fetch_optional(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
        let expected_status = if outcome.is_ok() {
            "succeeded"
        } else {
            "failed"
        };
        if existing.as_deref() == Some(expected_status) {
            tx.commit().await.map_err(ApiError::internal)?;
            return Ok(());
        }
        return Err(ApiError::internal(
            "scheduled backup result transition was not applied",
        ));
    }
    tx.commit().await.map_err(ApiError::internal)
}
