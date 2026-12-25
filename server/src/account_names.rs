//! The two names of an account: its username and, optionally, its email.
//! Either one signs in, so both share one namespace (migration 0067 enforces
//! it as well). Nobody verifies an email here, which is why only instance
//! administrators set these names: invitations and shares are addressed to
//! them. SQLite only; PostgreSQL keeps the username alone.

use crate::{
    AppState, auth,
    error::ApiError,
    instance_roles::{self, InstanceCapability, InstanceRole},
};
use axum::{
    Extension, Json, Router,
    extract::{ConnectInfo, Path, State, rejection::JsonRejection},
    http::HeaderMap,
    routing::put,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, SqliteConnection, Transaction};
use std::net::SocketAddr;

#[cfg(test)]
#[path = "account_names_tests.rs"]
mod tests;

pub(crate) const CAPABILITY: &str = "account_email_v1";

const MIN_USERNAME: usize = 2;
const MAX_USERNAME: usize = 64;
const MAX_EMAIL: usize = 320;

/// Letters, digits, dots, hyphens and underscores, beginning and ending with a
/// letter or digit. ASCII only, so that two names never look alike.
pub(crate) fn is_plain_username(name: &str) -> bool {
    let edge = |byte: Option<&u8>| byte.is_some_and(u8::is_ascii_alphanumeric);
    let bytes = name.as_bytes();
    (MIN_USERNAME..=MAX_USERNAME).contains(&bytes.len())
        && bytes
            .iter()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_'))
        && edge(bytes.first())
        && edge(bytes.last())
}

fn normalized_email(raw: &str) -> Result<String, ApiError> {
    let email = raw.trim().to_lowercase();
    let valid = email.len() <= MAX_EMAIL
        && !email.chars().any(|c| c.is_control() || c.is_whitespace())
        && email.split_once('@').is_some_and(|(local, domain)| {
            !local.is_empty() && !domain.is_empty() && !domain.contains('@')
        });
    if valid {
        Ok(email)
    } else {
        Err(ApiError::bad_request("INVALID_EMAIL", "email is invalid"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct AccountNames {
    pub(crate) username: String,
    pub(crate) email: Option<String>,
}

impl AccountNames {
    /// The names for a new account. A username that is an email address is the
    /// account's email too, so the two cannot differ.
    pub(crate) fn new(username: &str, email: Option<&str>) -> Result<Self, ApiError> {
        let username = auth::normalized_username(username)?;
        let email = email
            .filter(|value| !value.trim().is_empty())
            .map(normalized_email)
            .transpose()?;
        if !username.contains('@') {
            return Ok(Self { username, email });
        }
        let own = normalized_email(&username).map_err(|_| auth::invalid_username())?;
        if email.is_some_and(|email| email != own) {
            return Err(ApiError::bad_request(
                "INVALID_USERNAME",
                "a username that is an email address must be the account's own email",
            ));
        }
        Ok(Self {
            username,
            email: Some(own),
        })
    }

    /// The names an existing account gets. It may keep the username it has.
    fn changed(current: &str, username: &str, email: Option<&str>) -> Result<Self, ApiError> {
        if auth::normalized_username(username)? != current {
            return Self::new(username, email);
        }
        Ok(Self {
            username: current.to_owned(),
            email: email
                .filter(|value| !value.trim().is_empty())
                .map(normalized_email)
                .transpose()?,
        })
    }

    pub(crate) fn include_root(&self, state: &AppState) -> bool {
        state.config.is_instance_admin(&self.username)
            || self
                .email
                .as_deref()
                .is_some_and(|email| state.config.is_instance_admin(email))
    }

    /// Fails when another account already has one of these names.
    pub(crate) async fn require_free_tx(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        except_user_id: Option<&str>,
    ) -> Result<(), ApiError> {
        if belongs_to_another(tx, &self.username, except_user_id).await? {
            return Err(ApiError::conflict(
                "USERNAME_TAKEN",
                "an account with this username already exists",
            ));
        }
        if let Some(email) = self.email.as_deref()
            && belongs_to_another(tx, email, except_user_id).await?
        {
            return Err(ApiError::conflict(
                "EMAIL_TAKEN",
                "an account with this email already exists",
            ));
        }
        Ok(())
    }

    /// Replaces the pending invitations for either name, since only one of
    /// them could ever be used, and returns their ids.
    pub(crate) async fn supersede_invitations_tx(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        state: &AppState,
        now: &str,
        may_replace_root: bool,
    ) -> Result<Vec<String>, ApiError> {
        let rows = sqlx::query(
            "UPDATE account_invitations SET revoked_at=?1 \
             WHERE consumed_at IS NULL AND revoked_at IS NULL AND expires_at>?1 \
             AND (username IN (?2,?3) OR email IN (?2,?3)) RETURNING invitation_id,username",
        )
        .bind(now)
        .bind(&self.username)
        .bind(self.email.as_deref().unwrap_or(&self.username))
        .fetch_all(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
        let mut replaced = Vec::with_capacity(rows.len());
        for row in rows {
            if !may_replace_root
                && state
                    .config
                    .is_instance_admin(&row.get::<String, _>("username"))
            {
                return Err(instance_roles::role_protected());
            }
            replaced.push(row.get("invitation_id"));
        }
        Ok(replaced)
    }
}

async fn belongs_to_another(
    conn: &mut SqliteConnection,
    name: &str,
    except_user_id: Option<&str>,
) -> Result<bool, ApiError> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM users WHERE (username=?1 OR email=?1) AND user_id<>COALESCE(?2,''))",
    )
    .bind(name)
    .bind(except_user_id)
    .fetch_one(conn)
    .await
    .map_err(ApiError::internal)
}

/// The username of the account a typed name belongs to, or the normalized name
/// itself when no account has it. Everything after a sign-in form, including
/// its rate limits, works with this one name.
pub(crate) async fn username_for(state: &AppState, typed: &str) -> Result<String, ApiError> {
    let name = auth::normalized_username(typed)?;
    if state.pg_sync_pool.is_some() || !name.contains('@') {
        return Ok(name);
    }
    let username: Option<String> = sqlx::query_scalar("SELECT username FROM users WHERE email=?")
        .bind(&name)
        .fetch_optional(&state.db)
        .await
        .map_err(ApiError::internal)?;
    Ok(username.unwrap_or(name))
}

pub(crate) fn routes() -> Router<AppState> {
    Router::new().route("/api/v1/admin/accounts/{user_id}/names", put(update_names))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct UpdateNamesRequest {
    username: String,
    email: Option<String>,
    #[serde(default)]
    login_verifier: Option<String>,
}

async fn update_names(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path(user_id): Path<String>,
    request: Result<Json<UpdateNamesRequest>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_ACCOUNT_NAMES",
            "request body must contain username and email (null for none)",
        )
    })?;
    if state.pg_sync_pool.is_some() {
        return Err(unavailable());
    }
    if !crate::is_canonical_uuid(&user_id) {
        return Err(ApiError::not_found());
    }
    instance_roles::precheck_instance_capability(
        &state,
        &user.user_id,
        InstanceCapability::AccountsWrite,
    )
    .await?;
    let step = instance_roles::step_up(
        &state,
        &user,
        request.login_verifier.as_deref(),
        instance_roles::peer_address(peer),
    )
    .await?;

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor = instance_roles::require_instance_capability_write_tx(
        &mut tx,
        &state,
        &user,
        InstanceCapability::AccountsWrite,
    )
    .await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor)
        .await?;
    let target: Option<(String, Option<String>, String)> =
        sqlx::query_as("SELECT username,email,status FROM users WHERE user_id=?")
            .bind(&user_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    let (username, email, status) = target.ok_or_else(ApiError::not_found)?;
    instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &user_id).await?;
    if status == "deleting" {
        return Err(ApiError::conflict(
            "ACCOUNT_DELETING",
            "a deleting account cannot be changed by instance administration",
        ));
    }
    let names = AccountNames::changed(&username, &request.username, request.email.as_deref())?;
    // Root is whoever carries a configured name: only root hands one out, and
    // nobody loses the role by accident.
    if actor != InstanceRole::Root && names.include_root(&state) {
        return Err(instance_roles::role_protected());
    }
    if state.config.is_instance_admin(&username) && !state.config.is_instance_admin(&names.username)
    {
        return Err(ApiError::conflict(
            "ROOT_USERNAME_FIXED",
            "this username is configured on the server as a root administrator; add the new name to ATERMIUS_ADMIN_USERNAMES first",
        ));
    }
    let changed = names.username != username || names.email != email;
    if changed {
        names.require_free_tx(&mut tx, Some(&user_id)).await?;
        sqlx::query("UPDATE users SET username=?,email=? WHERE user_id=?")
            .bind(&names.username)
            .bind(&names.email)
            .bind(&user_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        crate::audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "admin.account_names_changed",
            "account",
            Some(&user_id),
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "account_id": user_id,
        "username": names.username,
        "email": names.email,
        "changed": changed,
    })))
}

pub(crate) fn unavailable() -> ApiError {
    ApiError::new(
        axum::http::StatusCode::SERVICE_UNAVAILABLE,
        "ACCOUNT_EMAIL_UNAVAILABLE",
        "account emails are not available on this server",
    )
}
