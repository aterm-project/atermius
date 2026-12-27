//! Account status, session inventory and revocation.

pub(crate) mod password_reset;

use super::{MAX_ADMIN_PAGE_OFFSET, parse_page_number};
use crate::instance_roles::{
    InstanceCapability as Capability, precheck_instance_capability,
    require_instance_capability_read_tx, require_instance_capability_write_tx,
};
use crate::{ApiError, AppState, audit, auth, now_rfc3339};
use axum::{
    Extension, Json,
    body::Bytes,
    extract::{ConnectInfo, Path, Query, State, rejection::JsonRejection},
    http::HeaderMap,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};
use std::net::SocketAddr;
use uuid::Uuid;

const DEFAULT_ADMIN_ACCOUNT_PAGE_SIZE: u32 = 50;
const MAX_ADMIN_ACCOUNT_PAGE_SIZE: u32 = 100;

#[derive(Debug, Deserialize)]
pub struct AdminAccountListQuery {
    limit: Option<String>,
    offset: Option<String>,
    /// Asks for `email`; sent only by clients that know the key.
    with_email: Option<bool>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UpdateAdminAccountStatusRequest {
    status: AdminAccountStatus,
    #[serde(default)]
    login_verifier: Option<String>,
}

#[derive(Debug, Deserialize)]
struct ReauthRequest {
    #[serde(default)]
    login_verifier: Option<String>,
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum AdminAccountStatus {
    Active,
    Disabled,
}

impl AdminAccountStatus {
    fn as_str(self) -> &'static str {
        match self {
            Self::Active => "active",
            Self::Disabled => "disabled",
        }
    }
}

pub async fn list_accounts(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<AdminAccountListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_ADMIN_ACCOUNT_PAGE_SIZE,
        1,
        MAX_ADMIN_ACCOUNT_PAGE_SIZE,
        "INVALID_LIMIT",
    )?;
    let offset = parse_page_number(
        query.offset.as_deref(),
        0,
        0,
        MAX_ADMIN_PAGE_OFFSET,
        "INVALID_OFFSET",
    )?;

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_accounts::list_accounts(
                &state,
                &user,
                &state.config.admin_usernames,
                i64::from(limit),
                i64::from(offset),
            )
            .await?,
        ));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, Capability::AccountsRead).await?;
    let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let now = now_rfc3339();
    let rows = sqlx::query(&format!(
        "SELECT u.user_id,u.username,u.email,u.status,u.created_at,u.credential_visibility,\
         ({}) AS escrow_status,\
         (SELECT COUNT(*) FROM devices d WHERE d.user_id=u.user_id AND d.status='active') AS active_device_count,\
         (SELECT COUNT(*) FROM sessions s WHERE s.user_id=u.user_id AND s.revoked_at IS NULL AND s.refresh_expires_at>? \
          AND u.status='active' AND EXISTS(SELECT 1 FROM devices sd WHERE sd.device_id=s.device_id AND sd.status='active')) AS active_session_count \
         FROM users u ORDER BY u.created_at DESC,u.user_id ASC LIMIT ? OFFSET ?",
        crate::credential_visibility::escrow_status_sql("u")
    ))
    .bind(&now)
    .bind(i64::from(limit))
    .bind(i64::from(offset))
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let accounts: Vec<Value> = rows
        .into_iter()
        .map(|row| {
            let mut account = json!({
                "user_id": row.get::<String, _>("user_id"),
                "username": row.get::<String, _>("username"),
                "status": row.get::<String, _>("status"),
                "created_at": row.get::<String, _>("created_at"),
                "active_device_count": row.get::<i64, _>("active_device_count"),
                "active_session_count": row.get::<i64, _>("active_session_count"),
                "credential_visibility": row.get::<String, _>("credential_visibility"),
                "escrow_status": row.get::<String, _>("escrow_status"),
            });
            if query.with_email == Some(true) {
                account["email"] = json!(row.get::<Option<String>, _>("email"));
            }
            account
        })
        .collect();
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "accounts": accounts,
        "total": total,
        "limit": limit,
        "offset": offset,
    })))
}

pub async fn list_account_sessions(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<String>,
    Query(query): Query<AdminAccountListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    validate_admin_user_id(&user_id)?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_ADMIN_ACCOUNT_PAGE_SIZE,
        1,
        MAX_ADMIN_ACCOUNT_PAGE_SIZE,
        "INVALID_LIMIT",
    )?;
    let offset = parse_page_number(
        query.offset.as_deref(),
        0,
        0,
        MAX_ADMIN_PAGE_OFFSET,
        "INVALID_OFFSET",
    )?;

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_accounts::list_account_sessions(
                &state,
                &user,
                &state.config.admin_usernames,
                &user_id,
                i64::from(limit),
                i64::from(offset),
            )
            .await?,
        ));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, Capability::AccountsRead).await?;
    let exists: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if exists == 0 {
        return Err(ApiError::not_found());
    }
    let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM sessions WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let now = now_rfc3339();
    let rows = sqlx::query(
        "SELECT s.session_id,s.device_id,d.name AS device_name,s.created_at,\
         s.access_expires_at,s.refresh_expires_at,s.revoked_at,d.status AS device_status,u.status AS account_status \
         FROM sessions s JOIN devices d ON d.device_id=s.device_id AND d.user_id=s.user_id \
         JOIN users u ON u.user_id=s.user_id WHERE s.user_id=? \
         ORDER BY s.created_at DESC,s.session_id ASC LIMIT ? OFFSET ?",
    )
    .bind(&user_id)
    .bind(i64::from(limit))
    .bind(i64::from(offset))
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let sessions: Vec<Value> = rows
        .into_iter()
        .map(|row| {
            let refresh_expires_at = row.get::<String, _>("refresh_expires_at");
            let revoked_at = row.get::<Option<String>, _>("revoked_at");
            let device_status = row.get::<String, _>("device_status");
            let account_status = row.get::<String, _>("account_status");
            let active = revoked_at.is_none()
                && refresh_expires_at > now
                && device_status == "active"
                && account_status == "active";
            json!({
                "session_id": row.get::<String, _>("session_id"),
                "device_id": row.get::<String, _>("device_id"),
                "device_name": row.get::<String, _>("device_name"),
                "created_at": row.get::<String, _>("created_at"),
                "access_expires_at": row.get::<String, _>("access_expires_at"),
                "refresh_expires_at": refresh_expires_at,
                "revoked_at": revoked_at,
                "active": active,
            })
        })
        .collect();
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "sessions": sessions,
        "total": total,
        "limit": limit,
        "offset": offset,
    })))
}

pub async fn update_account_status(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path(user_id): Path<String>,
    request: Result<Json<UpdateAdminAccountStatusRequest>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_ACCOUNT_STATUS",
            "request body must contain status 'active' or 'disabled'",
        )
    })?;
    validate_admin_user_id(&user_id)?;
    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_accounts::update_account_status(
                &state,
                &user,
                &state.config.admin_usernames,
                &user_id,
                request.status.as_str(),
            )
            .await?,
        ));
    }
    precheck_instance_capability(&state, &user.user_id, Capability::AccountsWrite).await?;
    let step = crate::instance_roles::step_up(
        &state,
        &user,
        request.login_verifier.as_deref(),
        crate::instance_roles::peer_address(peer),
    )
    .await?;

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, Capability::AccountsWrite)
            .await?;
    if request.status == AdminAccountStatus::Disabled {
        step.confirm_unless_root_tx(&mut tx, &user.user_id, actor)
            .await?;
    }
    reject_admin_self_target(&user.user_id, &user_id)?;

    let locked = sqlx::query("UPDATE users SET status=status WHERE user_id=?")
        .bind(&user_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    crate::instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &user_id).await?;
    let (current_status, target_username): (String, String) =
        sqlx::query_as("SELECT status,username FROM users WHERE user_id=?")
            .bind(&user_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    if current_status == "deleting" {
        return Err(ApiError::conflict(
            "ACCOUNT_DELETING",
            "a deleting account cannot be changed by instance administration",
        ));
    }
    if !matches!(current_status.as_str(), "active" | "disabled") {
        return Err(ApiError::conflict(
            "ACCOUNT_STATUS_UNSUPPORTED",
            "account status cannot be changed by instance administration",
        ));
    }

    let desired_status = request.status.as_str();
    let changed = current_status != desired_status;
    if changed
        && request.status == AdminAccountStatus::Disabled
        && state.config.is_instance_admin(&target_username)
    {
        ensure_not_last_active_instance_admin_tx(&mut tx, &state).await?;
    }
    let now = now_rfc3339();
    let revoked_sessions = if changed && request.status == AdminAccountStatus::Disabled {
        sqlx::query("UPDATE sessions SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL")
            .bind(&now)
            .bind(&user_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .rows_affected()
    } else {
        0
    };
    if changed {
        let updated = sqlx::query("UPDATE users SET status=? WHERE user_id=? AND status=?")
            .bind(desired_status)
            .bind(&user_id)
            .bind(&current_status)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        if updated.rows_affected() != 1 {
            return Err(ApiError::conflict(
                "ACCOUNT_STATUS_TRANSITION_CONFLICT",
                "account lifecycle changed; retry the request",
            ));
        }
        let action = match request.status {
            AdminAccountStatus::Active => "admin.account_enabled",
            AdminAccountStatus::Disabled => "admin.account_disabled",
        };
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            action,
            "account",
            Some(&user_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "account_id": user_id,
        "status": desired_status,
        "revoked_sessions": revoked_sessions,
        "changed": changed,
        "updated_at": now,
    })))
}

pub async fn revoke_account_sessions(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path(user_id): Path<String>,
    body: Bytes,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    validate_admin_user_id(&user_id)?;
    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_accounts::revoke_account_sessions(
                &state,
                &user,
                &state.config.admin_usernames,
                &user_id,
            )
            .await?,
        ));
    }
    precheck_instance_capability(&state, &user.user_id, Capability::AccountsWrite).await?;
    // Older clients send no body.
    let verifier = if body.iter().all(u8::is_ascii_whitespace) {
        None
    } else {
        serde_json::from_slice::<ReauthRequest>(&body)
            .map_err(|_| ApiError::bad_request("INVALID_REQUEST", "request body is invalid"))?
            .login_verifier
    };
    let step = crate::instance_roles::step_up(
        &state,
        &user,
        verifier.as_deref(),
        crate::instance_roles::peer_address(peer),
    )
    .await?;

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, Capability::AccountsWrite)
            .await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor)
        .await?;
    reject_admin_self_target(&user.user_id, &user_id)?;

    let locked = sqlx::query("UPDATE users SET status=status WHERE user_id=?")
        .bind(&user_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    crate::instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &user_id).await?;
    let status: String = sqlx::query_scalar("SELECT status FROM users WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if status == "deleting" {
        return Err(ApiError::conflict(
            "ACCOUNT_DELETING",
            "sessions for a deleting account are already revoked",
        ));
    }

    let now = now_rfc3339();
    let revoked_sessions =
        sqlx::query("UPDATE sessions SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL")
            .bind(&now)
            .bind(&user_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .rows_affected();
    let revoked_cli_sessions =
        sqlx::query("DELETE FROM cli_device_logins WHERE user_id=? AND token_hash IS NOT NULL")
            .bind(&user_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .rows_affected();
    let revoked_sessions = revoked_sessions + revoked_cli_sessions;
    if revoked_sessions > 0 {
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "admin.account_sessions_revoked",
            "account",
            Some(&user_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "account_id": user_id,
        "revoked_sessions": revoked_sessions,
        "updated_at": now,
    })))
}

pub async fn revoke_account_session(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((user_id, session_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    validate_admin_user_id(&user_id)?;
    validate_admin_session_id(&session_id)?;
    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_accounts::revoke_account_session(
                &state,
                &user,
                &state.config.admin_usernames,
                &user_id,
                &session_id,
            )
            .await?,
        ));
    }
    precheck_instance_capability(&state, &user.user_id, Capability::AccountsWrite).await?;

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, Capability::AccountsWrite)
            .await?;
    reject_admin_self_target(&user.user_id, &user_id)?;
    let locked = sqlx::query("UPDATE users SET status=status WHERE user_id=?")
        .bind(&user_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    crate::instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &user_id).await?;
    let status: String = sqlx::query_scalar("SELECT status FROM users WHERE user_id=?")
        .bind(&user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if status == "deleting" {
        return Err(ApiError::conflict(
            "ACCOUNT_DELETING",
            "sessions for a deleting account are already revoked",
        ));
    }
    let session_exists: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM sessions WHERE session_id=? AND user_id=?")
            .bind(&session_id)
            .bind(&user_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    if session_exists == 0 {
        return Err(ApiError::not_found());
    }
    let now = now_rfc3339();
    let changed = sqlx::query(
        "UPDATE sessions SET revoked_at=? WHERE session_id=? AND user_id=? AND revoked_at IS NULL",
    )
    .bind(&now)
    .bind(&session_id)
    .bind(&user_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .rows_affected()
        == 1;
    if changed {
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "admin.account_session_revoked",
            "account",
            Some(&user_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "account_id": user_id,
        "session_id": session_id,
        "revoked": true,
        "changed": changed,
        "updated_at": now,
    })))
}

fn reject_admin_self_target(actor_user_id: &str, target_user_id: &str) -> Result<(), ApiError> {
    if actor_user_id == target_user_id {
        return Err(ApiError::conflict(
            "ADMIN_SELF_TARGET",
            "instance administrators cannot change their own account or sessions",
        ));
    }
    Ok(())
}

async fn ensure_not_last_active_instance_admin_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
) -> Result<(), ApiError> {
    let active_usernames: Vec<String> =
        sqlx::query_scalar("SELECT username FROM users WHERE status='active'")
            .fetch_all(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    let active_admin_count = active_usernames
        .iter()
        .filter(|username| state.config.is_instance_admin(username))
        .count();
    if active_admin_count <= 1 {
        return Err(ApiError::conflict(
            "LAST_INSTANCE_ADMIN",
            "the last active instance administrator cannot be disabled",
        ));
    }
    Ok(())
}

fn validate_admin_user_id(user_id: &str) -> Result<(), ApiError> {
    let parsed = Uuid::parse_str(user_id)
        .map_err(|_| ApiError::bad_request("INVALID_ACCOUNT_ID", "account id is invalid"))?;
    if parsed.to_string() != user_id {
        return Err(ApiError::bad_request(
            "INVALID_ACCOUNT_ID",
            "account id must use canonical lowercase UUID format",
        ));
    }
    Ok(())
}

fn validate_admin_session_id(session_id: &str) -> Result<(), ApiError> {
    let parsed = Uuid::parse_str(session_id)
        .map_err(|_| ApiError::bad_request("INVALID_SESSION_ID", "session id is invalid"))?;
    if parsed.to_string() != session_id {
        return Err(ApiError::bad_request(
            "INVALID_SESSION_ID",
            "session id must use canonical lowercase UUID format",
        ));
    }
    Ok(())
}
