//! Who is using a Host, and the maintenance mark on one.
//!
//! Usage is a short lease like presence: a Host record id, how it is reached
//! and when it started. It never enters record history, logs or the audit log,
//! and holds no address, name or command. Maintenance is a reminder other
//! members see; it blocks nothing, and setting or clearing it is audited.

use std::collections::HashSet;

use axum::{
    Json,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
};
use chrono::{DateTime, Duration, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};

use crate::{ApiError, AppState, auth::AuthUser, cloud};

pub(crate) const TTL_SECONDS: i64 = 90;
/// Shared by the windows of one session, each of which reports every 30 seconds.
const MIN_PUT_INTERVAL_MILLIS: i64 = 1_000;
const MAX_CONNECTIONS: usize = 64;
const MAX_WINDOWS_PER_USER_VAULT: i64 = 16;
const MAX_LIVE_ROWS_INSTANCE_WIDE: i64 = 100_000;
const MAX_MAINTENANCE_SECONDS: i64 = 30 * 24 * 60 * 60;
const MAX_NOTE_BYTES: usize = 2 * 1024;

pub(crate) fn available(state: &AppState) -> bool {
    !state.pg_sync_only && state.cloud.config.host_activity_enabled
}
fn enabled(state: &AppState) -> Result<(), ApiError> {
    if available(state) {
        Ok(())
    } else {
        Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "HOST_ACTIVITY_DISABLED",
            "host activity is not enabled",
        ))
    }
}
fn invalid() -> ApiError {
    ApiError::bad_request("HOST_ACTIVITY_INVALID", "invalid host activity request")
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Report {
    /// One window of the app: windows of one login share its session.
    client_id: String,
    connections: Vec<Connection>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Connection {
    connection_id: String,
    host_id: String,
    via: String,
    started_at: String,
}

pub(crate) async fn get(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    enabled(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_read_tx(&mut tx, &user).await?;
    crate::require_vault_read_snapshot_tx(&mut tx, &user.user_id, &vault_id).await?;
    let body = snapshot_tx(&mut tx, &user, &vault_id, Utc::now()).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}

/// Replaces what this window of this session reported in this Vault.
pub(crate) async fn put(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    Json(report): Json<Report>,
) -> Result<Json<Value>, ApiError> {
    enabled(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if report.connections.len() > MAX_CONNECTIONS || !crate::is_canonical_uuid(&report.client_id) {
        return Err(invalid());
    }
    let now = Utc::now();
    let mut ids = HashSet::new();
    let mut connections = Vec::with_capacity(report.connections.len());
    for connection in report.connections {
        if !crate::is_canonical_uuid(&connection.connection_id)
            || !crate::is_canonical_uuid(&connection.host_id)
            || !matches!(connection.via.as_str(), "direct" | "server" | "device")
            || !ids.insert(connection.connection_id.clone())
        {
            return Err(invalid());
        }
        let started_at = DateTime::parse_from_rfc3339(&connection.started_at)
            .map_err(|_| invalid())?
            .with_timezone(&Utc)
            // A device whose clock runs ahead did not connect in the future.
            .min(now);
        connections.push((connection, started_at.to_rfc3339()));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    crate::require_vault_read_tx(&mut tx, &user.user_id, &vault_id).await?;

    // Clearing is never refused: a stale "in use" would outlast the connection.
    // It still closes the gate for the next report.
    let interval = if connections.is_empty() {
        0
    } else {
        MIN_PUT_INTERVAL_MILLIS
    };
    let gate = sqlx::query(
        "INSERT INTO host_activity_limits(vault_id,session_id,last_put_at) VALUES(?,?,?) \
         ON CONFLICT(vault_id,session_id) DO UPDATE SET last_put_at=excluded.last_put_at \
         WHERE host_activity_limits.last_put_at<=?",
    )
    .bind(&vault_id)
    .bind(&user.session_id)
    .bind(now.timestamp_millis())
    .bind(now.timestamp_millis() - interval)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if interval != 0 && gate.rows_affected() == 0 {
        return Err(ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "HOST_ACTIVITY_RATE_LIMITED",
            "host activity was reported too often",
        )
        .with_retry_after((MIN_PUT_INTERVAL_MILLIS / 1000) as u64));
    }

    sqlx::query("DELETE FROM host_activity WHERE vault_id=? AND session_id=? AND client_id=?")
        .bind(&vault_id)
        .bind(&user.session_id)
        .bind(&report.client_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if !connections.is_empty() {
        let windows: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM (SELECT DISTINCT a.session_id,a.client_id FROM host_activity a \
             JOIN sessions s ON s.session_id=a.session_id \
             WHERE a.vault_id=? AND a.user_id=? AND a.expires_at>? AND s.revoked_at IS NULL)",
        )
        .bind(&vault_id)
        .bind(&user.user_id)
        .bind(now.timestamp())
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        let rows: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM host_activity WHERE expires_at>?")
                .bind(now.timestamp())
                .fetch_one(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
        if windows >= MAX_WINDOWS_PER_USER_VAULT
            || rows + connections.len() as i64 > MAX_LIVE_ROWS_INSTANCE_WIDE
        {
            // Keep the rate gate, so overflow cannot be retried without bound.
            tx.commit().await.map_err(ApiError::internal)?;
            return Err(ApiError::conflict(
                "HOST_ACTIVITY_LIMIT",
                "temporary host activity capacity is full",
            ));
        }
    }
    let expires_at = (now + Duration::seconds(TTL_SECONDS)).timestamp();
    for (connection, started_at) in connections {
        sqlx::query(
            "INSERT INTO host_activity(vault_id,user_id,device_id,session_id,client_id,connection_id,host_id,via,started_at,expires_at) \
             VALUES(?,?,?,?,?,?,?,?,?,?)",
        )
        .bind(&vault_id)
        .bind(&user.user_id)
        .bind(&user.device_id)
        .bind(&user.session_id)
        .bind(&report.client_id)
        .bind(&connection.connection_id)
        .bind(&connection.host_id)
        .bind(&connection.via)
        .bind(started_at)
        .bind(expires_at)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    }
    let body = snapshot_tx(&mut tx, &user, &vault_id, now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Maintenance {
    until: String,
    #[serde(default)]
    note_envelope: Option<String>,
}

pub(crate) async fn set_maintenance(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, host_id)): Path<(String, String)>,
    Json(request): Json<Maintenance>,
) -> Result<Json<Value>, ApiError> {
    enabled(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = Utc::now();
    let until = DateTime::parse_from_rfc3339(&request.until)
        .map_err(|_| invalid())?
        .timestamp();
    if until <= now.timestamp()
        || until > now.timestamp() + MAX_MAINTENANCE_SECONDS
        || request
            .note_envelope
            .as_ref()
            .is_some_and(|note| note.is_empty() || note.len() > MAX_NOTE_BYTES)
    {
        return Err(invalid());
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    crate::require_vault_write_tx(&mut tx, &user.user_id, &vault_id).await?;
    let exists: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM record_heads WHERE vault_id=? AND record_id=? AND deleted=0)",
    )
    .bind(&vault_id)
    .bind(&host_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if !exists {
        return Err(ApiError::not_found());
    }
    sqlx::query(
        "INSERT INTO host_maintenance(vault_id,host_id,set_by_user_id,set_at,until_epoch,note_envelope) \
         VALUES(?,?,?,?,?,?) \
         ON CONFLICT(vault_id,host_id) DO UPDATE SET set_by_user_id=excluded.set_by_user_id, \
           set_at=excluded.set_at,until_epoch=excluded.until_epoch,note_envelope=excluded.note_envelope",
    )
    .bind(&vault_id)
    .bind(&host_id)
    .bind(&user.user_id)
    .bind(now.to_rfc3339())
    .bind(until)
    .bind(&request.note_envelope)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    audit_maintenance(&mut tx, &user, &vault_id, &host_id, "host.maintenance_set").await?;
    let body = snapshot_tx(&mut tx, &user, &vault_id, now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}

pub(crate) async fn clear_maintenance(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, host_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    enabled(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = Utc::now();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    crate::require_vault_write_tx(&mut tx, &user.user_id, &vault_id).await?;
    // Clearing a mark that already ran out changes nothing and says nothing.
    let cleared = sqlx::query(
        "DELETE FROM host_maintenance WHERE vault_id=? AND host_id=? AND until_epoch>?",
    )
    .bind(&vault_id)
    .bind(&host_id)
    .bind(now.timestamp())
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if cleared.rows_affected() > 0 {
        audit_maintenance(&mut tx, &user, &vault_id, &host_id, "host.maintenance_cleared").await?;
    }
    let body = snapshot_tx(&mut tx, &user, &vault_id, now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}

async fn audit_maintenance(
    tx: &mut Transaction<'_, Sqlite>,
    user: &AuthUser,
    vault_id: &str,
    host_id: &str,
    action: &'static str,
) -> Result<(), ApiError> {
    cloud::audit_tx(
        tx,
        cloud::AuditEntry::vault(vault_id, action)
            .actor(&user.user_id)
            .detail(format!("host_id={host_id}")),
        cloud::now_epoch(),
    )
    .await
}

/// What a member sees. Leases of anyone who lost membership, was disabled,
/// signed out or had the device revoked are left out at once.
async fn snapshot_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user: &AuthUser,
    vault_id: &str,
    now: DateTime<Utc>,
) -> Result<Value, ApiError> {
    let rows = sqlx::query(
        "SELECT a.host_id,a.user_id,a.device_id,a.via,a.started_at,u.username,d.name AS device_name,s.access_expires_at \
         FROM host_activity a \
         JOIN vault_members vm ON vm.vault_id=a.vault_id AND vm.user_id=a.user_id \
         JOIN users u ON u.user_id=a.user_id \
         JOIN devices d ON d.device_id=a.device_id AND d.user_id=a.user_id \
         JOIN sessions s ON s.session_id=a.session_id AND s.user_id=a.user_id AND s.device_id=a.device_id \
         WHERE a.vault_id=? AND a.expires_at>? AND vm.state='active' \
           AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none') \
           AND u.status='active' AND d.status='active' AND s.revoked_at IS NULL \
         ORDER BY a.started_at,a.user_id,a.device_id,a.connection_id",
    )
    .bind(vault_id)
    .bind(now.timestamp())
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let usage: Vec<Value> = rows
        .iter()
        .filter(|row| {
            DateTime::parse_from_rfc3339(&row.get::<String, _>("access_expires_at"))
                .is_ok_and(|expiry| expiry.with_timezone(&Utc) > now)
        })
        .map(|row| {
            let user_id: String = row.get("user_id");
            let this_device =
                user_id == user.user_id && row.get::<String, _>("device_id") == user.device_id;
            json!({
                "host_id": row.get::<String, _>("host_id"),
                "user_id": user_id,
                "username": row.get::<String, _>("username"),
                "device_name": row.get::<String, _>("device_name"),
                "via": row.get::<String, _>("via"),
                "started_at": row.get::<String, _>("started_at"),
                "this_device": this_device,
            })
        })
        .collect();
    let maintenance: Vec<Value> = sqlx::query(
        "SELECT m.host_id,u.username,m.set_at,m.until_epoch,m.note_envelope \
         FROM host_maintenance m JOIN users u ON u.user_id=m.set_by_user_id \
         WHERE m.vault_id=? AND m.until_epoch>? ORDER BY m.host_id",
    )
    .bind(vault_id)
    .bind(now.timestamp())
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?
    .iter()
    .map(|row| {
        json!({
            "host_id": row.get::<String, _>("host_id"),
            "set_by": row.get::<String, _>("username"),
            "set_at": row.get::<String, _>("set_at"),
            "until": cloud::epoch_rfc3339(row.get("until_epoch")),
            "note_envelope": row.get::<Option<String>, _>("note_envelope"),
        })
    })
    .collect();
    Ok(json!({"ttl_seconds": TTL_SECONDS, "usage": usage, "maintenance": maintenance}))
}

/// Physical removal, on the hourly maintenance pass. Reads filter on their own.
pub(crate) async fn cleanup(state: &AppState, now_epoch: i64) -> Result<(), ApiError> {
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    sqlx::query(
        "DELETE FROM host_activity AS a WHERE a.expires_at<=? \
            OR NOT EXISTS(SELECT 1 FROM sessions s WHERE s.session_id=a.session_id AND s.revoked_at IS NULL) \
            OR NOT EXISTS(SELECT 1 FROM devices d WHERE d.device_id=a.device_id AND d.status='active') \
            OR NOT EXISTS(SELECT 1 FROM users u WHERE u.user_id=a.user_id AND u.status='active') \
            OR NOT EXISTS(SELECT 1 FROM vault_members vm WHERE vm.vault_id=a.vault_id AND vm.user_id=a.user_id AND vm.state='active' \
                AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none'))",
    )
    .bind(now_epoch)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query("DELETE FROM host_activity_limits WHERE last_put_at<=?")
        .bind(now_epoch.saturating_mul(1_000) - MIN_PUT_INTERVAL_MILLIS)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query("DELETE FROM host_maintenance WHERE until_epoch<=?")
        .bind(now_epoch)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)
}

#[cfg(test)]
#[path = "host_activity_tests.rs"]
mod tests;
