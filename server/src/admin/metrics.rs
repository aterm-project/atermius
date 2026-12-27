//! Prometheus exposition and scrape credential management.

use super::{require_instance_admin_read_tx, require_instance_admin_write_tx};
use crate::{ApiError, AppState, audit, auth, now_rfc3339};
use axum::{
    Json,
    body::{Body, to_bytes},
    extract::State,
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use hmac::{Hmac, Mac};
use rand::RngCore;
use serde_json::{Value, json};
use sha2::Sha256;
use sqlx::Row;

pub(crate) const METRICS_CREDENTIAL_PREFIX: &str = "atm_";
pub(crate) const METRICS_CREDENTIAL_BYTES: usize = 32;
const METRICS_CREDENTIAL_DOMAIN: &[u8] = b"atermius/admin-metrics-credential/v1\0";

type HmacSha256 = Hmac<Sha256>;

#[derive(Clone, Copy)]
struct AdminMetricsValues {
    accounts_active: i64,
    accounts_deleting: i64,
    accounts_disabled: i64,
    devices_active: i64,
    vaults_active: i64,
    vaults_deleting: i64,
    stored_bytes: i64,
    reserved_upload_bytes: i64,
    object_delete_pending: i64,
    object_delete_retry_wait: i64,
    object_delete_quarantined: i64,
    vault_quota_bytes: i64,
    relay_enabled: bool,
    backup_last_success_timestamp_seconds: i64,
    /// Present only while remote access is enabled (SQLite runtime).
    remote_access: Option<RemoteAccessMetrics>,
}

/// In-process remote access gauges (design §19).
#[derive(Clone, Copy)]
struct RemoteAccessMetrics {
    control_connections: usize,
    online_devices: usize,
    accepting_devices: usize,
    active_links: usize,
    pending_links: usize,
    server_desktop_bridges: usize,
    link_bytes_total: u64,
}

fn remote_access_metrics(state: &AppState) -> Option<RemoteAccessMetrics> {
    if state.pg_sync_only
        || !crate::remote_contracts::TargetRouter::enabled(state.remote_access.as_ref())
    {
        return None;
    }
    let hub = state.remote_access.stats();
    let links = state.remote_links.stats();
    Some(RemoteAccessMetrics {
        control_connections: hub.control_connections,
        online_devices: hub.online_devices,
        accepting_devices: hub.accepting_devices,
        active_links: links.active_links,
        pending_links: links.pending_links,
        server_desktop_bridges: links.server_desktop_bridges,
        link_bytes_total: links.link_bytes_total,
    })
}

fn prometheus_metrics_response(values: AdminMetricsValues) -> Response {
    let metrics = format!(
        "# HELP atermius_accounts Current account rows by lifecycle status.\n\
    # TYPE atermius_accounts gauge\n\
    atermius_accounts{{status=\"active\"}} {}\n\
    atermius_accounts{{status=\"deleting\"}} {}\n\
    atermius_accounts{{status=\"disabled\"}} {}\n\
    # HELP atermius_devices_active Active devices belonging to active accounts.\n\
    # TYPE atermius_devices_active gauge\n\
    atermius_devices_active {}\n\
    # HELP atermius_vaults Current Vault rows by lifecycle state.\n\
    # TYPE atermius_vaults gauge\n\
    atermius_vaults{{state=\"active\"}} {}\n\
    atermius_vaults{{state=\"deleting\"}} {}\n\
    # HELP atermius_blob_stored_bytes Completed blob payload bytes retained by the instance.\n\
    # TYPE atermius_blob_stored_bytes gauge\n\
    atermius_blob_stored_bytes {}\n\
    # HELP atermius_upload_reserved_bytes Expected bytes in open unexpired upload reservations.\n\
    # TYPE atermius_upload_reserved_bytes gauge\n\
    atermius_upload_reserved_bytes {}\n\
    # HELP atermius_object_delete_queue Durable external object deletions by fixed queue state.\n\
    # TYPE atermius_object_delete_queue gauge\n\
    atermius_object_delete_queue{{state=\"pending\"}} {}\n\
    atermius_object_delete_queue{{state=\"retry_wait\"}} {}\n\
    atermius_object_delete_queue{{state=\"quarantined\"}} {}\n\
    # HELP atermius_vault_quota_bytes Configured quota bytes for active and deleting Vaults.\n\
    # TYPE atermius_vault_quota_bytes gauge\n\
    atermius_vault_quota_bytes {}\n\
    # HELP atermius_ssh_relay_enabled Whether SSH Relay is enabled by the deployment configuration.\n\
    # TYPE atermius_ssh_relay_enabled gauge\n\
    atermius_ssh_relay_enabled {}\n",
        values.accounts_active,
        values.accounts_deleting,
        values.accounts_disabled,
        values.devices_active,
        values.vaults_active,
        values.vaults_deleting,
        values.stored_bytes,
        values.reserved_upload_bytes,
        values.object_delete_pending,
        values.object_delete_retry_wait,
        values.object_delete_quarantined,
        values.vault_quota_bytes,
        if values.relay_enabled { 1 } else { 0 },
    );
    let push_result_counts = crate::mobile_push::push_send_result_metric_counts();
    let mut metrics = format!(
        "{metrics}# HELP atermius_mobile_push_send_results_total Provider adapter send results observed by this process. accepted means the adapter returned success, not device receipt or sync; counters are per-serving-node and reset on process restart.\n# TYPE atermius_mobile_push_send_results_total counter\n"
    );
    for (provider_index, provider) in ["apns", "fcm_v1"].into_iter().enumerate() {
        for (outcome_index, outcome) in ["accepted", "invalid_token", "retryable_failure"]
            .into_iter()
            .enumerate()
        {
            metrics.push_str(&format!(
                "atermius_mobile_push_send_results_total{{provider=\"{provider}\",outcome=\"{outcome}\"}} {}\n",
                push_result_counts[provider_index][outcome_index],
            ));
        }
    }
    let metrics = format!(
        "{metrics}# HELP atermius_backup_last_success_timestamp_seconds Unix timestamp of the most recently recorded successful encrypted backup creation; 0 means none is recorded. This does not indicate off-host replication or restore verification.\n# TYPE atermius_backup_last_success_timestamp_seconds gauge\natermius_backup_last_success_timestamp_seconds {}\n",
        values.backup_last_success_timestamp_seconds,
    );
    let metrics = match values.remote_access {
        None => metrics,
        Some(remote) => format!(
            "{metrics}# HELP atermius_remote_access_control_connections Remote access control sockets connected to this process.\n\
            # TYPE atermius_remote_access_control_connections gauge\n\
            atermius_remote_access_control_connections {}\n\
            # HELP atermius_remote_access_online_devices Devices with at least one remote access control socket.\n\
            # TYPE atermius_remote_access_online_devices gauge\n\
            atermius_remote_access_online_devices {}\n\
            # HELP atermius_remote_access_accepting_devices Devices whose primary instance accepts remote links.\n\
            # TYPE atermius_remote_access_accepting_devices gauge\n\
            atermius_remote_access_accepting_devices {}\n\
            # HELP atermius_remote_access_active_links Paired remote links.\n\
            # TYPE atermius_remote_access_active_links gauge\n\
            atermius_remote_access_active_links {}\n\
            # HELP atermius_remote_access_pending_links Remote links waiting for pairing.\n\
            # TYPE atermius_remote_access_pending_links gauge\n\
            atermius_remote_access_pending_links {}\n\
            # HELP atermius_remote_access_server_desktop_bridges Server desktop bridges, pending or open.\n\
            # TYPE atermius_remote_access_server_desktop_bridges gauge\n\
            atermius_remote_access_server_desktop_bridges {}\n\
            # HELP atermius_remote_access_link_bytes_total Bytes forwarded on remote links by this process; resets on restart.\n\
            # TYPE atermius_remote_access_link_bytes_total counter\n\
            atermius_remote_access_link_bytes_total {}\n",
            remote.control_connections,
            remote.online_devices,
            remote.accepting_devices,
            remote.active_links,
            remote.pending_links,
            remote.server_desktop_bridges,
            remote.link_bytes_total,
        ),
    };
    (
        StatusCode::OK,
        [
            (
                header::CONTENT_TYPE,
                "text/plain; version=0.0.4; charset=utf-8",
            ),
            (header::CACHE_CONTROL, "no-store"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        ],
        metrics,
    )
        .into_response()
}

fn pg_metrics_repository(
    state: &AppState,
) -> Result<crate::pg_admin_metrics::PgAdminMetricsRepository, ApiError> {
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL metrics repository is unavailable"))?;
    Ok(crate::pg_admin_metrics::PgAdminMetricsRepository::new(
        pool.clone(),
        state.auth_rate_key.clone(),
    ))
}

async fn postgres_metrics(state: &AppState, headers: &HeaderMap) -> Result<Response, ApiError> {
    let pool = state
        .pg_sync_pool
        .as_ref()
        .ok_or_else(|| ApiError::internal("PostgreSQL metrics pool is unavailable"))?;
    let repository = pg_metrics_repository(state)?;
    let mut tx = pool.begin().await.map_err(ApiError::internal)?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;

    let scrape_credential = headers
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .filter(|token| metrics_credential_token_is_valid(token));
    let scrape_authorized = if let Some(credential) = scrape_credential {
        repository.matches_tx(&mut tx, credential).await?
    } else {
        false
    };

    if !scrape_authorized {
        let user = auth::authenticate(state, headers).await?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
    }
    let snapshot = crate::pg_admin_metrics::snapshot_tx(state, &mut tx).await?;
    tx.commit().await.map_err(ApiError::internal)?;

    Ok(prometheus_metrics_response(AdminMetricsValues {
        accounts_active: snapshot.accounts_active,
        accounts_deleting: snapshot.accounts_deleting,
        accounts_disabled: snapshot.accounts_disabled,
        devices_active: snapshot.devices_active,
        vaults_active: snapshot.vaults_active,
        vaults_deleting: snapshot.vaults_deleting,
        stored_bytes: snapshot.stored_bytes,
        reserved_upload_bytes: snapshot.reserved_upload_bytes,
        object_delete_pending: snapshot.object_delete_pending,
        object_delete_retry_wait: snapshot.object_delete_retry_wait,
        object_delete_quarantined: snapshot.object_delete_quarantined,
        vault_quota_bytes: snapshot.vault_quota_bytes,
        relay_enabled: snapshot.relay_enabled,
        backup_last_success_timestamp_seconds: snapshot.backup_last_success_timestamp_seconds,
        remote_access: None,
    }))
}

/// Prometheus text exposition for operators. This is deliberately restricted
/// to fixed, low-cardinality aggregate series. Access requires either the
/// existing active administrator session or the route-specific scrape token.
pub async fn metrics(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    if state.pg_sync_only {
        return postgres_metrics(&state, &headers).await;
    }
    // Keep the existing interactive-admin session path and allowlist check.
    // The separate scrape credential is recognized only by this handler.
    let scrape_credential = metrics_credential_matches(&state, &headers).await?;
    let user = if scrape_credential {
        None
    } else {
        Some(auth::authenticate(&state, &headers).await?)
    };
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    if let Some(user) = user {
        require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    }
    let now = now_rfc3339();
    let counts = sqlx::query(
        "SELECT \
         (SELECT COUNT(*) FROM users) AS accounts_total, \
         (SELECT COUNT(*) FROM users WHERE status='active') AS accounts_active, \
         (SELECT COUNT(*) FROM users WHERE status='deleting') AS accounts_deleting, \
         (SELECT COUNT(*) FROM users WHERE status='disabled') AS accounts_disabled, \
         (SELECT COUNT(*) FROM devices d JOIN users u ON u.user_id=d.user_id \
          WHERE d.status='active' AND u.status='active') AS devices_active, \
         (SELECT COUNT(*) FROM vaults WHERE state='active') AS vaults_active, \
         (SELECT COUNT(*) FROM vaults WHERE state='deleting') AS vaults_deleting, \
         (SELECT COALESCE(SUM(size),0) FROM blob_objects) AS stored_bytes, \
         (SELECT COALESCE(SUM(expected_size),0) FROM uploads \
          WHERE state='open' AND expires_at>?) AS reserved_upload_bytes, \
         (SELECT COALESCE(SUM(quota_bytes),0) FROM vaults \
          WHERE state IN ('active','deleting')) AS vault_quota_bytes, \
         (SELECT COUNT(*) FROM object_delete_queue WHERE state='pending') AS object_delete_pending, \
         (SELECT COUNT(*) FROM object_delete_queue WHERE state='retry_wait') AS object_delete_retry_wait, \
         (SELECT COUNT(*) FROM object_delete_queue WHERE state='quarantined') AS object_delete_quarantined",
    )
    .bind(&now)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;

    let value = |name: &str| counts.get::<i64, _>(name);
    let backup_last_success =
        crate::backup_status::last_success_timestamp_seconds(&state.config.data_dir)?.unwrap_or(0);
    Ok(prometheus_metrics_response(AdminMetricsValues {
        accounts_active: value("accounts_active"),
        accounts_deleting: value("accounts_deleting"),
        accounts_disabled: value("accounts_disabled"),
        devices_active: value("devices_active"),
        vaults_active: value("vaults_active"),
        vaults_deleting: value("vaults_deleting"),
        stored_bytes: value("stored_bytes"),
        reserved_upload_bytes: value("reserved_upload_bytes"),
        object_delete_pending: value("object_delete_pending"),
        object_delete_retry_wait: value("object_delete_retry_wait"),
        object_delete_quarantined: value("object_delete_quarantined"),
        vault_quota_bytes: value("vault_quota_bytes"),
        relay_enabled: crate::relay::relay_available(&state),
        backup_last_success_timestamp_seconds: backup_last_success,
        remote_access: remote_access_metrics(&state),
    }))
}

/// Returns scrape credential state without exposing its secret or verifier.
pub async fn metrics_credential_status(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        let pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL metrics pool is unavailable"))?;
        let repository = pg_metrics_repository(&state)?;
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            &state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
        let updated_at = repository.status_tx(&mut tx).await?;
        tx.commit().await.map_err(ApiError::internal)?;
        let updated_at =
            updated_at.map(|value| value.to_rfc3339_opts(chrono::SecondsFormat::Millis, true));
        return Ok(Json(json!({
            "active": updated_at.is_some(),
            "updated_at": updated_at,
        })));
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    let row =
        sqlx::query("SELECT updated_at FROM instance_metrics_credential WHERE credential_id=1")
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    let updated_at = row.map(|row| row.get::<String, _>("updated_at"));
    Ok(Json(json!({
        "active": updated_at.is_some(),
        "updated_at": updated_at,
    })))
}

/// Creates or rotates the scrape credential. The plaintext secret is returned
/// only by this response and can subsequently be supplied as an HTTP bearer
/// credential to GET /api/v1/admin/metrics.
pub async fn rotate_metrics_credential(
    State(state): State<AppState>,
    headers: HeaderMap,
    body: Body,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    require_empty_metrics_credential_body(body).await?;
    if state.pg_sync_only {
        let pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL metrics pool is unavailable"))?;
        let repository = pg_metrics_repository(&state)?;
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            &state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
        let (credential, created_at) = repository.rotate_tx(&mut tx).await?;
        audit::record_instance_admin_event_pg_tx(
            &mut tx,
            &state,
            &user,
            "admin.metrics_credential_rotated",
            "metrics_credential",
            None,
        )
        .await?;
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(Json(json!({
            "credential": credential,
            "created_at": created_at
                .to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
        })));
    }
    let mut credential_bytes = [0_u8; METRICS_CREDENTIAL_BYTES];
    rand::rngs::OsRng.fill_bytes(&mut credential_bytes);
    let credential = format!(
        "{METRICS_CREDENTIAL_PREFIX}{}",
        URL_SAFE_NO_PAD.encode(credential_bytes)
    );
    credential_bytes.fill(0);
    let verifier = metrics_credential_verifier(&state, &credential)?;
    let now = now_rfc3339();

    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut tx, &state, &user).await?;
    sqlx::query(
        "INSERT INTO instance_metrics_credential(credential_id,verifier,created_at,updated_at) \
         VALUES(1,?,?,?) ON CONFLICT(credential_id) DO UPDATE SET \
         verifier=excluded.verifier,created_at=excluded.created_at,updated_at=excluded.updated_at",
    )
    .bind(verifier.as_slice())
    .bind(&now)
    .bind(&now)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "admin.metrics_credential_rotated",
        "metrics_credential",
        None,
        chrono::Utc::now().timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;

    Ok(Json(json!({
        "credential": credential,
        "created_at": now,
    })))
}

/// Revokes the current scrape credential. Repeating the operation is an
/// idempotent success and does not create duplicate audit events.
pub async fn revoke_metrics_credential(
    State(state): State<AppState>,
    headers: HeaderMap,
    body: Body,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    require_empty_metrics_credential_body(body).await?;
    if state.pg_sync_only {
        let pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL metrics pool is unavailable"))?;
        let repository = pg_metrics_repository(&state)?;
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        crate::pg_admin_jobs::require_instance_admin_tx(
            &mut tx,
            &state,
            &user,
            &state.config.admin_usernames,
        )
        .await?;
        let changed = repository.revoke_tx(&mut tx).await?;
        if changed {
            audit::record_instance_admin_event_pg_tx(
                &mut tx,
                &state,
                &user,
                "admin.metrics_credential_revoked",
                "metrics_credential",
                None,
            )
            .await?;
        }
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(Json(json!({ "revoked": true })));
    }
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    require_instance_admin_write_tx(&mut tx, &state, &user).await?;
    let changed = sqlx::query("DELETE FROM instance_metrics_credential WHERE credential_id=1")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .rows_affected();
    if changed > 0 {
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "admin.metrics_credential_revoked",
            "metrics_credential",
            None,
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({ "revoked": true })))
}

async fn require_empty_metrics_credential_body(body: Body) -> Result<(), ApiError> {
    let bytes = to_bytes(body, 1).await.map_err(|_| {
        ApiError::new(
            StatusCode::BAD_REQUEST,
            "INVALID_REQUEST",
            "request body must be empty",
        )
    })?;
    if !bytes.is_empty() {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "INVALID_REQUEST",
            "request body must be empty",
        ));
    }
    Ok(())
}

async fn metrics_credential_matches(
    state: &AppState,
    headers: &HeaderMap,
) -> Result<bool, ApiError> {
    let Some(token) = headers
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
    else {
        return Ok(false);
    };
    if !metrics_credential_token_is_valid(token) {
        return Ok(false);
    }
    let row = sqlx::query("SELECT verifier FROM instance_metrics_credential WHERE credential_id=1")
        .fetch_optional(&state.db)
        .await
        .map_err(ApiError::internal)?;
    let Some(row) = row else {
        return Ok(false);
    };
    let expected: Vec<u8> = row.get("verifier");
    metrics_credential_verifier_matches(state.auth_rate_key.as_ref(), token, &expected)
}

fn metrics_credential_verifier(state: &AppState, credential: &str) -> Result<[u8; 32], ApiError> {
    metrics_credential_verifier_for_key(state.auth_rate_key.as_ref(), credential)
}

/// Validates the canonical text encoding without returning or logging the
/// decoded bearer bytes. Shared with the PostgreSQL credential repository.
pub(crate) fn metrics_credential_token_is_valid(token: &str) -> bool {
    token.starts_with(METRICS_CREDENTIAL_PREFIX)
        && token.len() == METRICS_CREDENTIAL_PREFIX.len() + 43
        && URL_SAFE_NO_PAD
            .decode(&token[METRICS_CREDENTIAL_PREFIX.len()..])
            .is_ok()
}

/// Computes the server-keyed verifier for the established scrape token
/// domain. Shared with the PostgreSQL credential repository.
pub(crate) fn metrics_credential_verifier_for_key(
    auth_rate_key: &[u8; 32],
    credential: &str,
) -> Result<[u8; 32], ApiError> {
    let mut mac =
        HmacSha256::new_from_slice(auth_rate_key.as_slice()).map_err(ApiError::internal)?;
    mac.update(METRICS_CREDENTIAL_DOMAIN);
    mac.update(credential.as_bytes());
    Ok(mac.finalize().into_bytes().into())
}

/// Checks a stored verifier using HMAC's constant-time tag comparison.
pub(crate) fn metrics_credential_verifier_matches(
    auth_rate_key: &[u8; 32],
    credential: &str,
    expected: &[u8],
) -> Result<bool, ApiError> {
    let mut mac =
        HmacSha256::new_from_slice(auth_rate_key.as_slice()).map_err(ApiError::internal)?;
    mac.update(METRICS_CREDENTIAL_DOMAIN);
    mac.update(credential.as_bytes());
    Ok(mac.verify_slice(expected).is_ok())
}

#[cfg(test)]
mod tests;
